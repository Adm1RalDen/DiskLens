import AppKit
import SwiftUI

struct XcodeItem: Identifiable {
    enum Action {
        case folder(String)      // вміст папки → у Кошик
        case device(String)      // xcrun simctl delete <udid>
        case runtime(String)     // xcrun simctl runtime delete <id>
    }
    enum Section: Int, CaseIterable {
        case junk, devices, runtimes
        var title: String {
            switch self {
            case .junk: return "Сміття Xcode"
            case .devices: return "Симулятори"
            case .runtimes: return "Середовища симуляторів (версії iOS)"
            }
        }
        var note: String {
            switch self {
            case .junk: return "Вміст цих папок потрапляє в Кошик; Xcode створить потрібне знову."
            case .devices: return "Симулятор видаляється одразу й назавжди разом з усіма встановленими в ньому застосунками."
            case .runtimes: return "Видаляється назавжди. Щоб повернути версію iOS, її доведеться знову завантажити в Xcode (кілька ГБ)."
            }
        }
    }

    let id: String
    let section: Section
    let title: String
    let detail: String
    let action: Action
    var size: Int64
    var checked: Bool
}

final class XcodeModel: ObservableObject {
    @Published var items: [XcodeItem] = []
    @Published private(set) var loading = false
    @Published private(set) var toolsMissing = false
    @Published var confirm = false
    private var loaded = false

    var checkedCount: Int { items.filter { $0.checked }.count }
    var checkedSize: Int64 { items.filter { $0.checked }.reduce(0) { $0 + $1.size } }
    var checkedPermanent: Int {
        items.filter { if case .folder = $0.action { return false }; return $0.checked }.count
    }

    func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        reload()
    }

    func reload() {
        guard !loading else { return }
        loading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let (found, missing) = XcodeModel.collect()
            DispatchQueue.main.async {
                self.items = found
                self.toolsMissing = missing
                self.loading = false
            }
        }
    }

    /// Галочка за ідентифікатором: не падає, якщо список змінився під час перемальовування.
    func checkedBinding(_ id: String) -> Binding<Bool> {
        Binding(get: { self.items.first { $0.id == id }?.checked ?? false },
                set: { v in if let i = self.items.firstIndex(where: { $0.id == id }) { self.items[i].checked = v } })
    }

    func setAll(_ section: XcodeItem.Section, _ on: Bool) {
        for i in items.indices where items[i].section == section { items[i].checked = on }
    }

    @discardableResult
    static func run(_ args: [String]) -> (ok: Bool, out: Data, err: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        do { try p.run() } catch { return (false, Data(), error.localizedDescription) }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errText = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        p.waitUntilExit()
        return (p.terminationStatus == 0, data, errText.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// "com.apple.CoreSimulator.SimRuntime.iOS-18-2" → "iOS 18.2"
    private static func pretty(_ runtime: String) -> String {
        let last = runtime.split(separator: ".").last.map(String.init) ?? runtime
        let parts = last.split(separator: "-")
        guard parts.count > 1 else { return last }
        return parts[0] + " " + parts.dropFirst().joined(separator: ".")
    }

    private static func collect() -> ([XcodeItem], Bool) {
        let fm = FileManager.default
        let dev = NSHomeDirectory() + "/Library/Developer"
        var items: [XcodeItem] = []

        // 1. Папки зі сміттям
        let folders: [(String, String, String, Bool)] = [
            ("DerivedData", "Проміжні файли збірок та індекси проєктів", dev + "/Xcode/DerivedData", true),
            ("iOS DeviceSupport", "Символи налагодження для версій iOS на пристроях", dev + "/Xcode/iOS DeviceSupport", true),
            ("watchOS DeviceSupport", "Символи налагодження для watchOS", dev + "/Xcode/watchOS DeviceSupport", true),
            ("tvOS DeviceSupport", "Символи налагодження для tvOS", dev + "/Xcode/tvOS DeviceSupport", true),
            ("Кеш симуляторів", "Кеш CoreSimulator (dyld тощо)", dev + "/CoreSimulator/Caches", true),
            ("Симулятори для Previews", "Пристрої, створені для SwiftUI Previews", dev + "/Xcode/UserData/Previews/Simulator Devices", true),
            ("Кеш Xcode", "Кеш самого Xcode", NSHomeDirectory() + "/Library/Caches/com.apple.dt.Xcode", true),
            ("Журнали симуляторів", "Логи CoreSimulator", NSHomeDirectory() + "/Library/Logs/CoreSimulator", true),
            ("Кеш документації", "Завантажена документація розробника", dev + "/Xcode/DocumentationCache", false),
            ("Архіви збірок", "Потрібні для повторної відправки збірок і розбору збоїв", dev + "/Xcode/Archives", false),
        ]
        for (title, detail, path, checked) in folders {
            guard let children = try? fm.contentsOfDirectory(atPath: path), !children.isEmpty else { continue }
            let size = AppsModel.sizeOf(path)
            guard size > 0 else { continue }
            items.append(XcodeItem(id: path, section: .junk, title: title, detail: detail,
                                   action: .folder(path), size: size, checked: checked))
        }

        // 2. Симулятори
        let devices = run(["simctl", "list", "devices", "--json"])
        var missing = !devices.ok
        if devices.ok, let json = try? JSONSerialization.jsonObject(with: devices.out) as? [String: Any],
           let byRuntime = json["devices"] as? [String: [[String: Any]]] {
            for (runtime, list) in byRuntime {
                for d in list {
                    guard let udid = d["udid"] as? String, let name = d["name"] as? String else { continue }
                    let available = d["isAvailable"] as? Bool ?? true
                    let booted = (d["state"] as? String) == "Booted"
                    let dir = dev + "/CoreSimulator/Devices/" + udid
                    var detail = pretty(runtime)
                    if !available { detail += " · недоступний (немає середовища)" }
                    if booted { detail += " · запущено" }
                    items.append(XcodeItem(id: udid, section: .devices, title: name, detail: detail,
                                           action: .device(udid), size: AppsModel.sizeOf(dir), checked: !available))
                }
            }
        }

        // 3. Середовища
        let runtimes = run(["simctl", "runtime", "list", "--json"])
        if runtimes.ok, let json = try? JSONSerialization.jsonObject(with: runtimes.out) as? [String: [String: Any]] {
            missing = false
            for (key, r) in json where (r["deletable"] as? Bool) ?? true {
                let id = r["identifier"] as? String ?? key
                var title = (r["runtimeIdentifier"] as? String).map(pretty) ?? (r["kind"] as? String ?? "Середовище")
                if let v = r["version"] as? String, !title.contains(v) { title += " " + v }
                var size = (r["sizeBytes"] as? NSNumber)?.int64Value ?? 0
                if size == 0 {
                    // "path" лежить усередині змонтованого parentImagePath, тож рахуємо лише один файл.
                    for k in ["parentImagePath", "path"] where size == 0 {
                        var st = stat()
                        if let p = r[k] as? String, stat(p, &st) == 0 { size = Int64(st.st_blocks) * 512 }
                    }
                }
                var detail = [r["build"] as? String, r["state"] as? String].compactMap { $0 }.joined(separator: " · ")
                if detail.isEmpty { detail = id }
                items.append(XcodeItem(id: id, section: .runtimes, title: title, detail: detail,
                                       action: .runtime(id), size: size, checked: false))
            }
        }
        items.sort { ($0.section.rawValue, -$0.size) < ($1.section.rawValue, -$1.size) }
        return (items, missing)
    }

    func deleteChecked(state: AppState) {
        let targets = items.filter { $0.checked }
        guard !targets.isEmpty, state.busyText == nil else { return }
        state.busyText = "Очищення Xcode…"
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            var freed: Int64 = 0
            var errors: [String] = []
            var removedPaths: [String] = []
            var trashed = false
            for t in targets {
                switch t.action {
                case .folder(let path):
                    var failed = 0
                    for child in (try? fm.contentsOfDirectory(atPath: path)) ?? [] {
                        let p = path + "/" + child
                        do {
                            try fm.trashItem(at: URL(fileURLWithPath: p), resultingItemURL: nil)
                            removedPaths.append(p)
                            trashed = true
                        } catch { failed += 1 }
                    }
                    if failed > 0 { errors.append("\(t.title): не вдалося прибрати \(failed) об'єктів") } else { freed += t.size }
                case .device(let udid):
                    let r = XcodeModel.run(["simctl", "delete", udid])
                    if r.ok {
                        freed += t.size
                        removedPaths.append(NSHomeDirectory() + "/Library/Developer/CoreSimulator/Devices/" + udid)
                    } else { errors.append("\(t.title): \(r.err)") }
                case .runtime(let id):
                    let r = XcodeModel.run(["simctl", "runtime", "delete", id])
                    if r.ok { freed += t.size } else { errors.append("\(t.title): \(r.err)") }
                }
            }
            DispatchQueue.main.async {
                state.busyText = nil
                for p in removedPaths { state.forget(path: p) }
                if freed > 0 {
                    state.notice = "Xcode: прибрано \(fmt(freed))." + (trashed ? " Спорожніть Кошик, щоб звільнити місце від папок." : "")
                }
                if !errors.isEmpty {
                    state.errorMessage = "Не все вдалося видалити (\(errors.count)):\n" + errors.prefix(8).joined(separator: "\n")
                }
                self.reload()
            }
        }
    }
}

struct XcodeTab: View {
    @ObservedObject var state: AppState
    @ObservedObject var model: XcodeModel

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(spacing: 0) {
                    if model.loading && model.items.isEmpty {
                        ProgressView("Пошук симуляторів і сміття Xcode…").padding(30)
                    } else if model.items.isEmpty {
                        Text(model.toolsMissing ? "Xcode або його інструменти командного рядка не знайдено."
                                                : "Сміття Xcode і симуляторів не знайдено.")
                            .foregroundStyle(.secondary).multilineTextAlignment(.center).padding(30)
                    }
                    ForEach(XcodeItem.Section.allCases, id: \.rawValue) { section in
                        let rows = model.items.filter { $0.section == section }
                        if !rows.isEmpty {
                            sectionHeader(section, total: rows.reduce(Int64(0)) { $0 + $1.size })
                            ForEach(rows) { item in
                                row(item)
                                Divider()
                            }
                        }
                    }
                }
            }
            Divider()
            HStack {
                Text("Вибрано: \(model.checkedCount) · \(fmt(model.checkedSize))").font(.callout).monospacedDigit()
                Spacer()
                Button { model.reload() } label: { Image(systemName: "arrow.clockwise") }.help("Оновити").disabled(model.loading)
                Button { model.confirm = true } label: { Label("Видалити вибране…", systemImage: "trash") }
                    .buttonStyle(.borderedProminent).tint(.red).disabled(model.checkedCount == 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
        }
        .onAppear { model.loadIfNeeded() }
        .confirmationDialog("Видалити вибране (\(fmt(model.checkedSize)))?", isPresented: $model.confirm) {
            Button("Видалити", role: .destructive) { model.deleteChecked(state: state) }
            Button("Скасувати", role: .cancel) {}
        } message: {
            Text(model.checkedPermanent > 0
                 ? "Симулятори та середовища (\(model.checkedPermanent)) видаляються назавжди, скасувати це неможливо. Вміст папок потрапить у Кошик."
                 : "Вміст вибраних папок потрапить у Кошик, звідки його можна відновити.")
        }
    }

    private func sectionHeader(_ section: XcodeItem.Section, total: Int64) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(section.title).font(.subheadline.weight(.semibold))
                Text(fmt(total)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button("Виділити все") { model.setAll(section, true) }.controlSize(.small)
                Button("Зняти виділення") { model.setAll(section, false) }.controlSize(.small)
            }
            Text(section.note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.06))
    }

    private func row(_ item: XcodeItem) -> some View {
        HStack(spacing: 8) {
            Toggle("", isOn: model.checkedBinding(item.id)).labelsHidden()
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).lineLimit(1)
                Text(item.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(fmt(item.size)).font(.callout).monospacedDigit().fixedSize()
            if case .folder(let path) = item.action {
                Button { NSWorkspace.shared.open(URL(fileURLWithPath: path)) } label: { Image(systemName: "magnifyingglass") }
                    .buttonStyle(.borderless).help("Відкрити у Finder")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
    }
}
