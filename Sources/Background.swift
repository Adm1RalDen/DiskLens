import AppKit
import ServiceManagement
import SwiftUI
import UserNotifications

enum Shell {
    @discardableResult
    static func run(_ exe: String, _ args: [String]) -> (ok: Bool, out: String, err: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        p.environment = env
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        do { try p.run() } catch { return (false, "", error.localizedDescription) }
        let o = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let e = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        p.waitUntilExit()
        return (p.terminationStatus == 0, o, e.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Виконує команду з правами адміністратора; macOS сама показує запит пароля.
    static func admin(_ command: String) -> (ok: Bool, err: String) {
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let r = run("/usr/bin/osascript", ["-e", "do shell script \"\(escaped)\" with administrator privileges"])
        return (r.ok, r.err)
    }

    static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// Просить Finder перемістити об'єкт у Кошик (Finder сам запитає пароль, якщо треба).
    static func finderTrash(_ path: String) -> Bool {
        let escaped = path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let r = run("/usr/bin/osascript", ["-e", "tell application \"Finder\" to delete (POSIX file \"\(escaped)\" as alias)"])
        return r.ok && !FileManager.default.fileExists(atPath: path)
    }
}

/// Стежить за вільним місцем на системному диску.
final class SpaceMonitor: ObservableObject {
    @Published private(set) var total: Int64 = 0
    @Published private(set) var free: Int64 = 0
    @Published private(set) var purgeable: Int64 = 0
    private var timer: Timer?

    var usedFraction: Double { total > 0 ? Double(total - free) / Double(total) : 0 }

    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func refresh() {
        let url = URL(fileURLWithPath: "/")
        guard let v = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                                         .volumeAvailableCapacityForImportantUsageKey]),
              let t = v.volumeTotalCapacity else { return }
        let important = v.volumeAvailableCapacityForImportantUsage ?? 0
        let plain = Int64(v.volumeAvailableCapacity ?? 0)
        if total != Int64(t) { total = Int64(t) }
        if free != important { free = important }
        let p = max(0, important - plain)
        if purgeable != p { purgeable = p }
    }
}

/// Автоматичне очищення за розкладом і попередження про брак місця.
final class AutoCleaner: ObservableObject {
    private let d = UserDefaults.standard
    @Published var caches: Bool { didSet { d.set(caches, forKey: "auto.caches") } }
    @Published var logs: Bool { didSet { d.set(logs, forKey: "auto.logs") } }
    @Published var trash: Bool { didSet { d.set(trash, forKey: "auto.trash") } }
    @Published var downloadsDays: Int { didSet { d.set(downloadsDays, forKey: "auto.downloadsDays") } }
    @Published var intervalHours: Int { didSet { d.set(intervalHours, forKey: "auto.intervalHours") } }
    @Published var lowSpaceGB: Int { didSet { d.set(lowSpaceGB, forKey: "auto.lowSpaceGB") } }
    @Published var launchAtLogin: Bool
    @Published private(set) var lastRunText: String
    @Published private(set) var running = false
    private var timer: Timer?
    private var lowNotified = false
    private weak var space: SpaceMonitor?

    init() {
        caches = d.bool(forKey: "auto.caches")
        logs = d.bool(forKey: "auto.logs")
        trash = d.bool(forKey: "auto.trash")
        downloadsDays = d.integer(forKey: "auto.downloadsDays")
        intervalHours = d.integer(forKey: "auto.intervalHours")
        lowSpaceGB = d.object(forKey: "auto.lowSpaceGB") as? Int ?? 20
        launchAtLogin = SMAppService.mainApp.status == .enabled
        lastRunText = d.string(forKey: "auto.lastRunText") ?? "Ще не запускалось"
    }

    var anythingEnabled: Bool { caches || logs || trash || downloadsDays > 0 }

    func start(space: SpaceMonitor) {
        self.space = space
        timer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in self?.tick() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.tick() }
    }

    func setLaunchAtLogin(_ on: Bool) -> String? {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            launchAtLogin = SMAppService.mainApp.status == .enabled
            return nil
        } catch {
            launchAtLogin = SMAppService.mainApp.status == .enabled
            return error.localizedDescription
        }
    }

    private func tick() {
        if let s = space, lowSpaceGB > 0 {
            let low = s.free < Int64(lowSpaceGB) * 1_000_000_000
            if low && !lowNotified {
                notify("На диску мало місця", "Вільно лише \(fmt(s.free)). Відкрийте DiskLens, щоб знайти, що прибрати.")
            }
            lowNotified = low
        }
        guard intervalHours > 0, anythingEnabled else { return }
        let last = d.double(forKey: "auto.lastRun")
        if Date().timeIntervalSince1970 - last >= Double(intervalHours) * 3600 { runNow(silent: false) }
    }

    private func notify(_ title: String, _ body: String) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let c = UNMutableNotificationContent()
            c.title = title
            c.body = body
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
        }
    }

    /// Саме очищення; домашню папку передаємо параметром, щоб це можна було перевірити на копії.
    static func clean(home: String, caches: Bool, logs: Bool, downloadsDays days: Int, trashDownloads: Bool = true, log: Bool = true) -> Int64 {
        let fm = FileManager.default
        var freed: Int64 = 0
        var logItems: [(path: String, size: Int64, permanent: Bool, trashPath: String?)] = []
        func wipe(_ dir: String) {
            for name in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
                if Protection.isSystemManaged(name, in: dir) || name.hasPrefix("com.apple.") || name == "local.disklens.app" { continue }
                let p = dir + "/" + name
                if Exclusions.shared.contains(p) { continue }
                let size = AppsModel.sizeOf(p)
                if (try? fm.removeItem(atPath: p)) != nil || (AppState.makeWritable(p) && (try? fm.removeItem(atPath: p)) != nil) {
                    freed += size
                    logItems.append((p, size, true, nil))
                }
            }
        }
        if caches { wipe(home + "/Library/Caches") }
        if logs { wipe(home + "/Library/Logs") }
        if days > 0 {
            let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
            let dir = URL(fileURLWithPath: home + "/Downloads")
            let keys: [URLResourceKey] = [.contentModificationDateKey, .addedToDirectoryDateKey, .contentAccessDateKey]
            for u in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? [] {
                guard !Exclusions.shared.contains(u.path), let v = try? u.resourceValues(forKeys: Set(keys)) else { continue }
                let latest = [v.contentModificationDate, v.addedToDirectoryDate, v.contentAccessDate].compactMap { $0 }.max()
                guard let l = latest, l < cutoff else { continue }
                let size = AppsModel.sizeOf(u.path)
                if trashDownloads {
                    var result: NSURL?
                    if (try? fm.trashItem(at: u, resultingItemURL: &result)) != nil {
                        freed += size
                        logItems.append((u.path, size, false, (result as URL?)?.path))
                    }
                } else if (try? fm.removeItem(at: u)) != nil { freed += size }
            }
        }
        if log && !logItems.isEmpty { DispatchQueue.main.async { DeletionLog.shared.add(logItems) } }
        return freed
    }

    func runNow(silent: Bool = true, completion: ((String) -> Void)? = nil) {
        guard !running, anythingEnabled else { completion?("Нічого не ввімкнено для очищення."); return }
        running = true
        let (doCaches, doLogs, doTrash, days) = (caches, logs, trash, downloadsDays)
        DispatchQueue.global(qos: .utility).async {
            let freed = AutoCleaner.clean(home: NSHomeDirectory(), caches: doCaches, logs: doLogs, downloadsDays: days)
            if doTrash { Shell.run("/usr/bin/osascript", ["-e", "tell application \"Finder\" to empty trash"]) }
            let f = DateFormatter()
            f.locale = Locale(identifier: "uk_UA")
            f.dateStyle = .medium
            f.timeStyle = .short
            let text = "Останній запуск: \(f.string(from: Date())) · прибрано \(fmt(freed))"
            DispatchQueue.main.async {
                self.d.set(Date().timeIntervalSince1970, forKey: "auto.lastRun")
                self.d.set(text, forKey: "auto.lastRunText")
                self.lastRunText = text
                self.running = false
                self.space?.refresh()
                if !silent, freed > 50_000_000 { self.notify("DiskLens прибрав зайве", "Звільнено \(fmt(freed)).") }
                completion?(text)
            }
        }
    }
}

// MARK: Налаштування

struct SettingsTab: View {
    @ObservedObject var state: AppState
    @ObservedObject var auto: AutoCleaner
    @ObservedObject private var exclusions = Exclusions.shared
    @AppStorage("showMenuBar") private var showMenuBar = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("DiskLens \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                        .font(.headline)
                    Spacer()
                    Button("Про програму") { NSApp.orderFrontStandardAboutPanel(nil); NSApp.activate(ignoringOtherApps: true) }
                        .controlSize(.small)
                }
                .padding(.horizontal, 4)
                UpdateRow(updater: state.updater).padding(.horizontal, 4)
                group("Рядок меню та запуск") {
                    Toggle("Показувати значок із вільним місцем у рядку меню", isOn: $showMenuBar)
                    Toggle("Запускати DiskLens під час входу в систему", isOn: Binding(
                        get: { auto.launchAtLogin },
                        set: { v in if let e = auto.setLaunchAtLogin(v) { state.errorMessage = "Не вдалося змінити автозапуск: \(e)" } }))
                    Picker("Попереджати, коли вільно менше", selection: $auto.lowSpaceGB) {
                        Text("Не попереджати").tag(0)
                        Text("10 ГБ").tag(10); Text("20 ГБ").tag(20); Text("50 ГБ").tag(50)
                    }
                }
                group("Винятки: що ніколи не чіпати") {
                    if exclusions.paths.isEmpty {
                        Text("Порожньо. Додайте папку тут або через праву кнопку миші на будь-якому рядку — DiskLens більше не пропонуватиме її видаляти й не дасть позначити.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(exclusions.paths, id: \.self) { p in
                        HStack {
                            Image(systemName: "shield.lefthalf.filled").foregroundStyle(.tint)
                            Text((p as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle).help(p)
                            Spacer()
                            Button { exclusions.remove(p); state.version += 1 } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.borderless).help("Прибрати з винятків")
                        }
                    }
                    Button("Додати папку…") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = true
                        panel.allowsMultipleSelection = true
                        panel.prompt = "Додати у винятки"
                        if panel.runModal() == .OK { for u in panel.urls { exclusions.add(u.path) }; state.version += 1 }
                    }
                }
                group("Клавіатура") {
                    Text("↑ ↓ — рух списком · Enter або → — зайти в папку · ← або ⌘↑ — на рівень вище · пробіл — швидкий перегляд · Delete — позначити · ⌘F — пошук · ⌘R — оновити · ⌘1…⌘9 — вкладки · ⌘[ ⌘] — назад і вперед")
                        .font(.caption).foregroundStyle(.secondary)
                }
                group("Автоматичне очищення") {
                    Picker("Як часто", selection: $auto.intervalHours) {
                        Text("Вимкнено").tag(0); Text("Щодня").tag(24); Text("Щотижня").tag(168)
                    }
                    Toggle("Кеші програм (видаляються назавжди)", isOn: $auto.caches)
                    Toggle("Журнали програм (видаляються назавжди)", isOn: $auto.logs)
                    Picker("Старі файли із «Завантажень» у Кошик", selection: $auto.downloadsDays) {
                        Text("Не чіпати").tag(0); Text("Старші за 30 днів").tag(30)
                        Text("Старші за 90 днів").tag(90); Text("Старші за 180 днів").tag(180)
                    }
                    Toggle("Спорожняти Кошик", isOn: $auto.trash)
                    Text("Працює, поки DiskLens запущено (достатньо значка в рядку меню). Кеші Apple не чіпаються.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Text(auto.lastRunText).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if auto.running { ProgressView().controlSize(.small) }
                        Button("Запустити зараз") { auto.runNow { state.notice = $0 } }
                            .disabled(auto.running || !auto.anythingEnabled)
                    }
                }
            }
            .padding(12)
        }
    }

    private func group<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: Рядок меню

struct RingGauge: View {
    let fraction: Double
    var lineWidth: CGFloat = 10
    @State private var shown: Double = 0

    var color: Color { fraction > 0.92 ? .red : (fraction > 0.8 ? .orange : .accentColor) }

    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.1), lineWidth: lineWidth)
            Circle().trim(from: 0, to: shown)
                .stroke(AngularGradient(colors: [color.opacity(0.55), color], center: .center),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .onAppear { withAnimation(.spring(duration: 0.9)) { shown = fraction } }
        .onChange(of: fraction) { _, v in withAnimation(.spring(duration: 0.6)) { shown = v } }
    }
}

struct MenuBarLabel: View {
    @ObservedObject var space: SpaceMonitor
    var body: some View {
        let low = space.total > 0 && space.usedFraction > 0.92
        HStack(spacing: 3) {
            Image(systemName: low ? "exclamationmark.triangle.fill" : "internaldrive")
            Text(ByteCountFormatter.string(fromByteCount: space.free, countStyle: .file))
        }
    }
}

struct MenuBarView: View {
    @ObservedObject var state: AppState
    @ObservedObject var space: SpaceMonitor
    @ObservedObject var auto: AutoCleaner
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 14) {
                RingGauge(fraction: space.usedFraction, lineWidth: 8)
                    .frame(width: 64, height: 64)
                    .overlay(Text("\(Int(space.usedFraction * 100))%").font(.callout.weight(.semibold)).monospacedDigit())
                VStack(alignment: .leading, spacing: 3) {
                    Text("Вільно \(fmt(space.free))").font(.headline)
                    Text("із \(fmt(space.total))").font(.caption).foregroundStyle(.secondary)
                    if space.purgeable > 500_000_000 {
                        Text("з них \(fmt(space.purgeable)) звільнить сама macOS").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
            Divider()
            VStack(spacing: 6) {
                button("Відкрити DiskLens", "macwindow") { show() }
                button("Сканувати весь диск", "chart.pie") { show(); if state.phase != .scanning { state.startScan("/") } }
                button("Спорожнити Кошик…", "trash") { show(); state.askEmptyTrash = true }
                if auto.anythingEnabled {
                    button(auto.running ? "Очищення…" : "Запустити автоочищення", "sparkles") { auto.runNow() }
                }
                Divider()
                button("Вийти з DiskLens", "power") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 290)
        .onAppear { space.refresh() }
    }

    private func show() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    private func button(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack { Image(systemName: icon).frame(width: 20); Text(title); Spacer() }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 3)
    }
}
