import AppKit
import SwiftUI

struct DeviceBackup: Identifiable {
    let path: String
    let device: String
    let date: Date?
    let version: String
    let size: Int64
    var id: String { path }
}

struct StartupItem: Identifiable {
    enum Scope { case user, allUsers, daemon
        var title: String {
            switch self {
            case .user: return "Ваш агент"
            case .allUsers: return "Агент для всіх користувачів"
            case .daemon: return "Системна служба"
            }
        }
    }
    let path: String
    let label: String
    let program: String
    let scope: Scope
    var id: String { path }
}

struct LooseFile: Identifiable {
    let path: String
    let size: Int64
    var id: String { path }
}

/// Знімки Time Machine, резервні копії пристроїв, оновлення iOS і автозапуск.
final class SystemModel: ObservableObject {
    @Published private(set) var snapshots: [String] = []
    @Published private(set) var backups: [DeviceBackup] = []
    @Published private(set) var backupsUnreadable = false
    @Published private(set) var updates: [LooseFile] = []
    @Published private(set) var startup: [StartupItem] = []
    @Published private(set) var loading = false
    private var loaded = false

    func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        reload()
    }

    func reload() {
        guard !loading else { return }
        loading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            let home = NSHomeDirectory()

            let snaps = Shell.run("/usr/bin/tmutil", ["listlocalsnapshotdates", "/"]).out
                .split(separator: "\n").map(String.init).filter { $0.first?.isNumber == true }

            var backups: [DeviceBackup] = []
            var unreadable = false
            let bdir = home + "/Library/Application Support/MobileSync/Backup"
            if fm.fileExists(atPath: bdir) {
                if let names = try? fm.contentsOfDirectory(atPath: bdir) {
                    for name in names where !name.hasPrefix(".") {
                        let p = bdir + "/" + name
                        let info = NSDictionary(contentsOfFile: p + "/Info.plist")
                        backups.append(DeviceBackup(path: p, device: info?["Device Name"] as? String ?? name,
                                                    date: info?["Last Backup Date"] as? Date,
                                                    version: info?["Product Version"] as? String ?? "",
                                                    size: AppsModel.sizeOf(p)))
                    }
                } else { unreadable = true }
            }
            backups.sort { $0.size > $1.size }

            var updates: [LooseFile] = []
            for sub in ["iPhone Software Updates", "iPad Software Updates", "iPod Software Updates"] {
                let dir = home + "/Library/iTunes/" + sub
                for name in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where name.hasSuffix(".ipsw") {
                    updates.append(LooseFile(path: dir + "/" + name, size: AppsModel.sizeOf(dir + "/" + name)))
                }
            }

            var startup: [StartupItem] = []
            let places: [(String, StartupItem.Scope)] = [(home + "/Library/LaunchAgents", .user),
                                                         ("/Library/LaunchAgents", .allUsers),
                                                         ("/Library/LaunchDaemons", .daemon)]
            for (dir, scope) in places {
                for name in ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).sorted() where name.hasSuffix(".plist") {
                    let p = dir + "/" + name
                    let plist = NSDictionary(contentsOfFile: p)
                    let program = plist?["Program"] as? String ?? (plist?["ProgramArguments"] as? [String])?.first ?? ""
                    startup.append(StartupItem(path: p, label: plist?["Label"] as? String ?? String(name.dropLast(6)),
                                               program: program, scope: scope))
                }
            }
            DispatchQueue.main.async {
                self.snapshots = snaps
                self.backups = backups
                self.backupsUnreadable = unreadable
                self.updates = updates
                self.startup = startup
                self.loading = false
            }
        }
    }

    private func perform(_ state: AppState, _ busy: String, _ work: @escaping () -> String?, done: String) {
        guard state.busyText == nil else { return }
        state.busyText = busy
        DispatchQueue.global(qos: .userInitiated).async {
            let error = work()
            DispatchQueue.main.async {
                state.busyText = nil
                if let e = error { state.errorMessage = e } else { state.notice = done }
                state.space.refresh()
                self.reload()
            }
        }
    }

    func deleteSnapshots(_ state: AppState) {
        let dates = snapshots
        perform(state, "Видалення знімків Time Machine…", {
            var failed: [String] = []
            for d in dates where !Shell.run("/usr/bin/tmutil", ["deletelocalsnapshots", d]).ok { failed.append(d) }
            if failed.isEmpty { return nil }
            let cmd = failed.map { "/usr/bin/tmutil deletelocalsnapshots " + Shell.quote($0) }.joined(separator: "; ")
            let r = Shell.admin(cmd)
            return r.ok || r.err.contains("-128") ? nil : "Не вдалося видалити знімки: \(r.err)"
        }, done: "Локальні знімки Time Machine видалено.")
    }

    func trash(_ path: String, _ state: AppState, done: String) {
        perform(state, "Видалення…", {
            if (try? FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)) != nil { return nil }
            return Shell.finderTrash(path) ? nil : "Не вдалося перемістити в Кошик: \((path as NSString).lastPathComponent)"
        }, done: done)
        state.forget(path: path)
    }

    func removeStartup(_ item: StartupItem, _ state: AppState) {
        perform(state, "Вимкнення автозапуску…", {
            let domain = item.scope == .daemon ? "system" : "gui/\(getuid())"
            if item.scope == .user { Shell.run("/bin/launchctl", ["bootout", "\(domain)/\(item.label)"]) }
            if (try? FileManager.default.trashItem(at: URL(fileURLWithPath: item.path), resultingItemURL: nil)) != nil { return nil }
            return Shell.finderTrash(item.path) ? nil : "Не вдалося прибрати «\(item.label)»."
        }, done: "«\(item.label)» прибрано з автозапуску. Остаточно зникне після перезавантаження.")
    }
}

struct SystemTab: View {
    @ObservedObject var state: AppState
    @ObservedObject var model: SystemModel
    @ObservedObject var space: SpaceMonitor
    @State private var pending: Pending?

    struct Pending: Identifiable {
        let id = UUID()
        let title: String
        let message: String
        let action: () -> Void
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "uk_UA")
        f.dateStyle = .medium
        return f
    }()

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                card("Знімки Time Machine та очищуване місце", "clock.arrow.circlepath") {
                    row("Очищуване місце", "macOS звільнить його сама, коли знадобиться", fmt(space.purgeable))
                    if model.snapshots.isEmpty {
                        Text("Локальних знімків немає.").font(.callout).foregroundStyle(.secondary)
                    } else {
                        Text("Локальних знімків: \(model.snapshots.count). Вони займають частину очищуваного місця.")
                            .font(.callout)
                        Text(model.snapshots.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                        Button("Видалити всі знімки…") {
                            pending = Pending(title: "Видалити локальні знімки Time Machine?",
                                              message: "Ви не зможете відновити файли з цих знімків. Копії на зовнішньому диску Time Machine не зачіпаються.") {
                                model.deleteSnapshots(state)
                            }
                        }
                    }
                }
                card("Резервні копії iPhone та iPad", "iphone") {
                    if model.backupsUnreadable {
                        Text("Немає доступу до папки резервних копій. Надайте DiskLens «Повний доступ до диска».")
                            .font(.callout).foregroundStyle(.secondary)
                    } else if model.backups.isEmpty && model.updates.isEmpty {
                        Text("Резервних копій і файлів оновлень не знайдено.").font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(model.backups) { b in
                        HStack {
                            row(b.device, [b.version.isEmpty ? nil : "iOS " + b.version,
                                           b.date.map { Self.dateFormatter.string(from: $0) }].compactMap { $0 }.joined(separator: " · "),
                                fmt(b.size))
                            Button { pending = Pending(title: "Видалити резервну копію «\(b.device)»?",
                                                       message: "Копія потрапить у Кошик. Переконайтеся, що є свіжіша.") {
                                model.trash(b.path, state, done: "Резервну копію «\(b.device)» переміщено в Кошик.") }
                            } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                        }
                    }
                    ForEach(model.updates) { u in
                        HStack {
                            row((u.path as NSString).lastPathComponent, "Файл оновлення iOS, після встановлення не потрібен", fmt(u.size))
                            Button { model.trash(u.path, state, done: "Файл оновлення переміщено в Кошик.") }
                                label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                        }
                    }
                }
                card("Автозапуск і фонові служби", "bolt.badge.clock") {
                    Text("Те, що програми запускають самі під час входу або у фоні. Прибирайте лише те, що впізнаєте.")
                        .font(.caption).foregroundStyle(.secondary)
                    if model.startup.isEmpty {
                        Text("Нічого не знайдено.").font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(model.startup) { item in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.label).lineLimit(1).truncationMode(.middle)
                                Text(item.scope.title + (item.program.isEmpty ? "" : " · " + item.program))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer(minLength: 4)
                            Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)]) }
                                label: { Image(systemName: "magnifyingglass") }.buttonStyle(.borderless).help("Показати у Finder")
                            Button { pending = Pending(title: "Прибрати «\(item.label)» з автозапуску?",
                                                       message: "Файл налаштування потрапить у Кошик. Програма, якій він належить, може створити його знову або втратити фонові функції (наприклад, оновлення).") {
                                model.removeStartup(item, state) }
                            } label: { Image(systemName: "trash") }.buttonStyle(.borderless).help("Прибрати з автозапуску")
                        }
                    }
                    Button("Відкрити «Елементи входу» в Системних параметрах") {
                        if let u = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") { NSWorkspace.shared.open(u) }
                    }.buttonStyle(.link).font(.callout)
                }
                ToolsCards(state: state, tools: state.tools)
                HStack {
                    Spacer()
                    if model.loading { ProgressView().controlSize(.small) }
                    Button { model.reload(); state.tools.reload() } label: { Label("Оновити", systemImage: "arrow.clockwise") }.disabled(model.loading)
                }
            }
            .padding(12)
        }
        .onAppear { model.loadIfNeeded(); space.refresh() }
        .confirmationDialog(pending?.title ?? "", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            presenting: pending) { p in
            Button("Видалити", role: .destructive) { p.action() }
            Button("Скасувати", role: .cancel) {}
        } message: { p in Text(p.message) }
    }

    private func card<C: View>(_ title: String, _ icon: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon).font(.headline)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
    }

    private func row(_ title: String, _ detail: String, _ value: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(1).truncationMode(.middle)
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 4)
            Text(value).font(.callout.weight(.medium)).monospacedDigit()
        }
    }
}
