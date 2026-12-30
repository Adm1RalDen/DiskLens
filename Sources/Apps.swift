import AppKit
import SwiftUI

enum AppItemCategory {
    case app, junk, config, data

    var title: String {
        switch self {
        case .app: return "Програма чи гра"
        case .junk: return "Кеш і тимчасове"
        case .config: return "Налаштування"
        case .data: return "Дані та сейви"
        }
    }
    var color: Color {
        switch self {
        case .app: return .blue
        case .junk: return .orange
        case .config: return .purple
        case .data: return .green
        }
    }
    /// Налаштування та дані (де можуть бути сейви) за замовчуванням не видаляються.
    var defaultChecked: Bool { self == .app || self == .junk }
}

struct AppInfo: Identifiable {
    let path: String
    let name: String
    let bundleID: String?
    let icon: NSImage
    var size: Int64?
    /// Номер гри в Steam; nil для звичайних програм.
    var steamID: String? = nil
    /// Назва лаунчера, через який встановлено гру.
    var launcher: String? = nil
    /// Ідентифікатор лаунчера: поки він запущений, гру видаляти не варто.
    var launcherBundle: String? = nil
    /// Готовий перелік файлів гри (для Epic і Battle.net).
    var fixedItems: [(String, AppItemCategory)]? = nil
    var id: String { path }
}

struct AppItem: Identifiable {
    let path: String
    let category: AppItemCategory
    var size: Int64
    var checked: Bool
    var id: String { path }
}

struct Orphan: Identifiable {
    let path: String
    let owner: String
    let place: String
    let size: Int64
    var checked = false
    var id: String { path }
}

final class AppsModel: ObservableObject {
    enum Mode: Hashable { case installed, steam, orphans }
    @Published private(set) var games: [AppInfo] = []
    private var gamesLoaded = false
    @Published private(set) var gamesLoading = false

    static let steamRoot = NSHomeDirectory() + "/Library/Application Support/Steam"

    /// Значення поля з файлу Steam (.acf/.vdf): рядки вигляду  "key"  "value".
    private static func vdfValues(_ text: String, key: String) -> [String] {
        var out: [String] = []
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\"", omittingEmptySubsequences: false)
            if parts.count >= 5, parts[1] == key { out.append(String(parts[3]).replacingOccurrences(of: "\\\\", with: "\\")) }
        }
        return out
    }

    func loadGamesIfNeeded() {
        guard !gamesLoaded else { return }
        gamesLoaded = true
        reloadGames()
    }

    /// Читає бібліотеки Steam і список встановлених ігор з файлів appmanifest.
    func reloadGames() {
        guard !gamesLoading else { return }
        gamesLoading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            var libraries: [String] = [AppsModel.steamRoot]
            if let text = try? String(contentsOfFile: AppsModel.steamRoot + "/steamapps/libraryfolders.vdf", encoding: .utf8) {
                for p in AppsModel.vdfValues(text, key: "path") where !libraries.contains(p) { libraries.append(p) }
            }
            var list: [AppInfo] = []
            for lib in libraries {
                let apps = lib + "/steamapps"
                for file in (try? fm.contentsOfDirectory(atPath: apps)) ?? [] where file.hasPrefix("appmanifest_") && file.hasSuffix(".acf") {
                    guard let text = try? String(contentsOfFile: apps + "/" + file, encoding: .utf8),
                          let id = AppsModel.vdfValues(text, key: "appid").first,
                          let dir = AppsModel.vdfValues(text, key: "installdir").first else { continue }
                    let name = AppsModel.vdfValues(text, key: "name").first ?? dir
                    let path = apps + "/common/" + dir
                    // Для іконки беремо першу програму всередині папки гри, якщо вона є.
                    let inner = ((try? fm.contentsOfDirectory(atPath: path)) ?? []).first { $0.hasSuffix(".app") }
                    let icon = NSWorkspace.shared.icon(forFile: inner.map { path + "/" + $0 } ?? path)
                    list.append(AppInfo(path: path, name: name, bundleID: nil, icon: icon,
                                        size: AppsModel.sizeOf(path), steamID: id, launcher: "Steam",
                                        launcherBundle: "com.valvesoftware.steam"))
                }
            }
            list += AppsModel.epicGames() + AppsModel.blizzardGames()
            list.sort { ($0.size ?? 0) > ($1.size ?? 0) }
            DispatchQueue.main.async { self.games = list; self.gamesLoading = false }
        }
    }

    private static func gameIcon(_ path: String) -> NSImage {
        let inner = ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).first { $0.hasSuffix(".app") }
        return NSWorkspace.shared.icon(forFile: path.hasSuffix(".app") ? path : (inner.map { path + "/" + $0 } ?? path))
    }

    /// Ігри Epic Games: кожна має файл-маніфест із назвою та місцем встановлення.
    static func epicGames() -> [AppInfo] {
        let fm = FileManager.default
        let dir = NSHomeDirectory() + "/Library/Application Support/Epic/EpicGamesLauncher/Data/Manifests"
        var out: [AppInfo] = []
        for file in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where file.hasSuffix(".item") {
            guard let data = fm.contents(atPath: dir + "/" + file),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let location = json["InstallLocation"] as? String, fm.fileExists(atPath: location) else { continue }
            let name = json["DisplayName"] as? String ?? (location as NSString).lastPathComponent
            var items: [(String, AppItemCategory)] = [(location, .app), (dir + "/" + file, .app)]
            items += nameMatchedData(name)
            out.append(AppInfo(path: location, name: name, bundleID: nil, icon: gameIcon(location), size: sizeOf(location),
                               launcher: "Epic Games", launcherBundle: "com.epicgames.EpicGamesLauncher", fixedItems: items))
        }
        return out
    }

    /// Ігри Battle.net: папки в «Програмах» зі службовими файлами Blizzard усередині.
    static func blizzardGames() -> [AppInfo] {
        let fm = FileManager.default
        var out: [AppInfo] = []
        for name in (try? fm.contentsOfDirectory(atPath: "/Applications")) ?? [] where !name.hasSuffix(".app") && !name.hasPrefix(".") {
            let path = "/Applications/" + name
            guard fm.fileExists(atPath: path + "/.build.info") || fm.fileExists(atPath: path + "/.product.db") else { continue }
            var items: [(String, AppItemCategory)] = [(path, .app)]
            for extra in [NSHomeDirectory() + "/Library/Application Support/Blizzard/" + name, "/Users/Shared/Blizzard/" + name]
            where fm.fileExists(atPath: extra) { items.append((extra, .data)) }
            items += nameMatchedData(name)
            out.append(AppInfo(path: path, name: name, bundleID: nil, icon: gameIcon(path), size: sizeOf(path),
                               launcher: "Battle.net", launcherBundle: "net.battle.app", fixedItems: items))
        }
        return out
    }

    /// Дані, які гра пише поза своєю папкою, — шукаємо за точною назвою.
    static func nameMatchedData(_ name: String) -> [(String, AppItemCategory)] {
        guard name.count >= 4 else { return [] }
        let fm = FileManager.default
        let home = NSHomeDirectory()
        var out: [(String, AppItemCategory)] = []
        for dir in ["Library/Application Support", "Library/Preferences", "Library/Saved Application State",
                    "Library/Caches", "Library/Logs", "Documents", "Documents/My Games"] {
            let cat: AppItemCategory = dir.hasSuffix("Caches") || dir.hasSuffix("Logs") ? .junk : .data
            for entry in (try? fm.contentsOfDirectory(atPath: home + "/" + dir)) ?? [] {
                let base = (entry as NSString).deletingPathExtension
                if entry.caseInsensitiveCompare(name) == .orderedSame || base.caseInsensitiveCompare(name) == .orderedSame {
                    out.append((home + "/" + dir + "/" + entry, cat))
                }
            }
        }
        return out
    }

    /// Усі місця, де Steam і сама гра тримають файли цієї гри.
    static func steamLeftovers(of game: AppInfo) -> [(String, AppItemCategory)] {
        guard let id = game.steamID else { return [] }
        let fm = FileManager.default
        // …/steamapps/common/<гра> → …/steamapps
        let apps = ((game.path as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
        var out: [(String, AppItemCategory)] = []
        func add(_ p: String, _ c: AppItemCategory) { if fm.fileExists(atPath: p) { out.append((p, c)) } }
        add(game.path, .app)
        add(apps + "/appmanifest_\(id).acf", .app)
        for sub in ["downloading/\(id)", "temp/\(id)", "shadercache/\(id)", "compatdata/\(id)",
                    "workshop/content/\(id)", "workshop/appworkshop_\(id).acf"] {
            add(apps + "/" + sub, .junk)
        }
        let userdata = steamRoot + "/userdata"
        for user in (try? fm.contentsOfDirectory(atPath: userdata)) ?? [] { add(userdata + "/" + user + "/" + id, .data) }
        // Дані, які гра пише поза Steam, — шукаємо за точною назвою.
        let home = NSHomeDirectory()
        for dir in ["Library/Application Support", "Library/Preferences", "Library/Saved Application State",
                    "Library/Caches", "Library/Logs", "Documents", "Documents/My Games"] {
            let cat: AppItemCategory = dir.hasSuffix("Caches") || dir.hasSuffix("Logs") ? .junk : .data
            for entry in (try? fm.contentsOfDirectory(atPath: home + "/" + dir)) ?? [] {
                let base = (entry as NSString).deletingPathExtension
                if game.name.count >= 4, entry.caseInsensitiveCompare(game.name) == .orderedSame
                    || base.caseInsensitiveCompare(game.name) == .orderedSame {
                    add(home + "/" + dir + "/" + entry, cat)
                }
            }
        }
        return out
    }
    @Published var mode: Mode = .installed
    @Published var orphans: [Orphan] = []
    @Published private(set) var orphansLoading = false
    @Published private(set) var orphansSearched = false
    @Published var confirmOrphans = false

    var orphanCheckedSize: Int64 { orphans.filter { $0.checked }.reduce(0) { $0 + $1.size } }
    var orphanCheckedCount: Int { orphans.filter { $0.checked }.count }

    func orphanBinding(_ id: String) -> Binding<Bool> {
        Binding(get: { self.orphans.first { $0.id == id }?.checked ?? false },
                set: { v in if let i = self.orphans.firstIndex(where: { $0.id == id }) { self.orphans[i].checked = v } })
    }

    /// Шукає в ~/Library папки з ідентифікаторами програм, виробника яких на Mac уже немає.
    func findOrphans() {
        guard !orphansLoading else { return }
        orphansLoading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            func vendor(_ id: String) -> String {
                id.lowercased().split(separator: ".").prefix(2).joined(separator: ".")
            }
            // Усі встановлені програми, де б вони не лежали (через Spotlight), плюс запущені.
            var vendors: Set<String> = ["com.apple", "group.com", "systemgroup.com"]
            let found = Shell.run("/usr/bin/mdfind", ["kMDItemContentType == 'com.apple.application-bundle'"]).out
            var appPaths = found.split(separator: "\n").map(String.init)
            for dir in ["/Applications", NSHomeDirectory() + "/Applications", "/Applications/Utilities"] {
                appPaths += ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".app") }.map { dir + "/" + $0 }
            }
            for p in appPaths { if let b = Bundle(path: p)?.bundleIdentifier { vendors.insert(vendor(b)) } }
            for a in NSWorkspace.shared.runningApplications { if let b = a.bundleIdentifier { vendors.insert(vendor(b)) } }

            let lib = NSHomeDirectory() + "/Library"
            let places = ["Application Support", "Caches", "Containers", "Group Containers", "Application Scripts",
                          "Saved Application State", "HTTPStorages", "WebKit", "Logs", "Preferences"]
            var out: [Orphan] = []
            for place in places {
                for entry in (try? fm.contentsOfDirectory(atPath: lib + "/" + place)) ?? [] {
                    var id = entry
                    for suffix in [".savedState", ".plist", ".binarycookies"] where id.hasSuffix(suffix) { id = String(id.dropLast(suffix.count)) }
                    if id.hasPrefix("group.") { id = String(id.dropFirst(6)) }
                    var parts = id.split(separator: ".").map(String.init)
                    // Префікс команди розробника в Group Containers: 10 великих літер і цифр.
                    if let f = parts.first, f.count == 10, f == f.uppercased(), parts.count > 3 { parts.removeFirst() }
                    guard parts.count >= 3, let tld = parts.first, (2...6).contains(tld.count),
                          tld.allSatisfy({ $0.isLetter }), tld == tld.lowercased() else { continue }
                    let owner = parts.joined(separator: ".")
                    if vendors.contains(vendor(owner)) { continue }
                    let p = lib + "/" + place + "/" + entry
                    let size = AppsModel.sizeOf(p)
                    if size >= 500_000 { out.append(Orphan(path: p, owner: owner, place: place, size: size)) }
                }
            }
            out.sort { $0.size > $1.size }
            DispatchQueue.main.async {
                self.orphans = out
                self.orphansLoading = false
                self.orphansSearched = true
            }
        }
    }

    func deleteOrphans(state: AppState) {
        let targets = orphans.filter { $0.checked }
        guard !targets.isEmpty, state.busyText == nil else { return }
        state.busyText = "Видалення залишків…"
        DispatchQueue.global(qos: .userInitiated).async {
            var done: [Orphan] = []
            for t in targets where (try? FileManager.default.trashItem(at: URL(fileURLWithPath: t.path), resultingItemURL: nil)) != nil {
                done.append(t)
            }
            DispatchQueue.main.async {
                state.busyText = nil
                for d in done { state.forget(path: d.path) }
                DeletionLog.shared.add(done.map { ($0.path, $0.size, false, nil) })
                self.orphans.removeAll { o in done.contains { $0.path == o.path } }
                let freed = done.reduce(Int64(0)) { $0 + $1.size }
                state.notice = "Залишки програм: переміщено в Кошик \(fmt(freed))."
                if done.count < targets.count { state.errorMessage = "Не вдалося видалити об'єктів: \(targets.count - done.count)." }
                state.space.refresh()
            }
        }
    }

    @Published private(set) var apps: [AppInfo] = []
    @Published private(set) var selected: AppInfo?
    @Published var items: [AppItem] = []
    @Published private(set) var loadingItems = false
    @Published var search = ""
    @Published var confirm = false
    private var loaded = false
    private var generation = 0

    var checkedSize: Int64 { items.filter { $0.checked }.reduce(0) { $0 + $1.size } }
    var checkedCount: Int { items.filter { $0.checked }.count }

    static func sizeOf(_ path: String) -> Int64 {
        var st = stat()
        guard lstat(path, &st) == 0 else { return 0 }
        if st.st_mode & S_IFMT == S_IFDIR { return DiskScanner(rootPath: path).scan()?.size ?? 0 }
        return Int64(st.st_blocks) * 512
    }

    func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        reload()
    }

    func reload() {
        let fm = FileManager.default
        var list: [AppInfo] = []
        let own = Bundle.main.bundlePath
        for dir in ["/Applications", NSHomeDirectory() + "/Applications"] {
            for name in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where name.hasSuffix(".app") {
                let path = dir + "/" + name
                if path == own { continue }
                let bid = Bundle(path: path)?.bundleIdentifier
                if let b = bid, b.hasPrefix("com.apple.") || b == Bundle.main.bundleIdentifier { continue }
                list.append(AppInfo(path: path, name: String(name.dropLast(4)), bundleID: bid,
                                    icon: NSWorkspace.shared.icon(forFile: path), size: nil))
            }
        }
        list.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        apps = list
        let paths = list.map { $0.path }
        DispatchQueue.global(qos: .utility).async {
            for p in paths {
                let s = AppsModel.sizeOf(p)
                DispatchQueue.main.async {
                    if let i = self.apps.firstIndex(where: { $0.path == p }) { self.apps[i].size = s }
                }
            }
            DispatchQueue.main.async { self.apps.sort { ($0.size ?? 0) > ($1.size ?? 0) } }
        }
    }

    func back() { selected = nil; items = [] }

    func setAllItems(_ on: Bool) { for i in items.indices { items[i].checked = on } }
    func setAllOrphans(_ on: Bool) { for i in orphans.indices { orphans[i].checked = on } }

    /// Галочка за шляхом: не падає, якщо список змінився під час перемальовування.
    func checkedBinding(_ id: String) -> Binding<Bool> {
        Binding(get: { self.items.first { $0.id == id }?.checked ?? false },
                set: { v in if let i = self.items.firstIndex(where: { $0.id == id }) { self.items[i].checked = v } })
    }

    /// Програми в тому порядку, як їх показано у списку (з урахуванням пошуку).
    var visibleApps: [AppInfo] {
        let q = search.lowercased()
        let source = mode == .steam ? games : apps
        return q.isEmpty ? source : source.filter { $0.name.lowercased().contains(q) }
    }

    private func neighbor(_ delta: Int) -> AppInfo? {
        let list = visibleApps
        guard let s = selected, let i = list.firstIndex(where: { $0.path == s.path }) else { return nil }
        let j = i + delta
        return list.indices.contains(j) ? list[j] : nil
    }

    func canStep(_ delta: Int) -> Bool { neighbor(delta) != nil }
    func step(_ delta: Int) { if let a = neighbor(delta) { select(a) } }

    func select(_ app: AppInfo) {
        selected = app
        items = []
        loadingItems = true
        generation += 1
        let gen = generation
        DispatchQueue.global(qos: .userInitiated).async {
            var found = (app.fixedItems ?? (app.steamID != nil ? AppsModel.steamLeftovers(of: app) : AppsModel.leftovers(of: app))).map {
                AppItem(path: $0.0, category: $0.1, size: AppsModel.sizeOf($0.0), checked: $0.1.defaultChecked)
            }
            found.sort { ($0.category == .app ? Int64.max : $0.size) > ($1.category == .app ? Int64.max : $1.size) }
            DispatchQueue.main.async {
                guard self.generation == gen else { return }
                self.items = found
                self.loadingItems = false
            }
        }
    }

    /// Шукає в ~/Library усе, що названо іменем програми або її ідентифікатором.
    static func leftovers(of app: AppInfo) -> [(String, AppItemCategory)] {
        let fm = FileManager.default
        let lib = NSHomeDirectory() + "/Library"
        let name = app.name.lowercased()
        let bid = app.bundleID?.lowercased()
        var out: [(String, AppItemCategory)] = [(app.path, .app)]
        var seen: Set<String> = [app.path]

        func matches(_ entry: String, loose: Bool = false) -> Bool {
            let e = entry.lowercased()
            if let b = bid {
                if e == b || e.hasPrefix(b + ".") { return true }
                if loose && (e.hasSuffix("." + b) || e.contains("." + b + ".")) { return true }
            }
            let base = (e as NSString).deletingPathExtension
            return name.count >= 3 && (e == name || base == name)
        }
        func scan(_ sub: String, _ cat: AppItemCategory, loose: Bool = false) {
            let dir = lib + "/" + sub
            for entry in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where matches(entry, loose: loose) {
                let p = dir + "/" + entry
                if seen.insert(p).inserted { out.append((p, cat)) }
            }
        }
        scan("Caches", .junk)
        scan("Logs", .junk)
        scan("HTTPStorages", .junk)
        scan("WebKit", .junk)
        scan("Saved Application State", .junk)
        scan("Cookies", .junk)
        scan("Application Support/CrashReporter", .junk)
        scan("LaunchAgents", .junk)
        scan("Preferences", .config)
        scan("Preferences/ByHost", .config)
        scan("Application Support", .data)
        scan("Containers", .data)
        scan("Group Containers", .data, loose: true)
        scan("Application Scripts", .data, loose: true)
        return out
    }

    func deleteChecked(state: AppState) {
        guard let app = selected else { return }
        let targets = items.filter { $0.checked }
        guard !targets.isEmpty, state.busyText == nil else { return }
        if let lb = app.launcherBundle, !NSRunningApplication.runningApplications(withBundleIdentifier: lb).isEmpty {
            let l = app.launcher ?? "Лаунчер"
            state.errorMessage = "\(l) зараз запущено. Закрийте його повністю і спробуйте ще раз, інакше він може відновити видалене."
            return
        }
        if targets.contains(where: { $0.category == .app }), let b = app.bundleID,
           !NSRunningApplication.runningApplications(withBundleIdentifier: b).isEmpty {
            state.errorMessage = "«\(app.name)» зараз запущено. Закрийте програму і спробуйте ще раз."
            return
        }
        state.busyText = "Видалення «\(app.name)»…"
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            var done: [AppItem] = []
            var errors: [String] = []
            for t in targets {
                if Protection.isProtected(t.path) { errors.append("\(t.path): захищений шлях"); continue }
                do {
                    try fm.trashItem(at: URL(fileURLWithPath: t.path), resultingItemURL: nil)
                    done.append(t)
                } catch {
                    // Програми, встановлені з правами адміністратора: Finder сам запитає пароль.
                    if !fm.fileExists(atPath: t.path) || Shell.finderTrash(t.path) { done.append(t) } else {
                        errors.append("\((t.path as NSString).lastPathComponent): \(error.localizedDescription)")
                    }
                }
            }
            DispatchQueue.main.async {
                state.busyText = nil
                let freed = done.reduce(Int64(0)) { $0 + $1.size }
                for d in done { state.forget(path: d.path) }
                DeletionLog.shared.add(done.map { ($0.path, $0.size, false, nil) })
                self.items.removeAll { i in done.contains { $0.path == i.path } }
                if done.contains(where: { $0.category == .app }) {
                    self.apps.removeAll { $0.path == app.path }
                    if !FileManager.default.fileExists(atPath: app.path) { self.games.removeAll { $0.path == app.path } }
                    if self.items.isEmpty { self.back() }
                }
                if !done.isEmpty {
                    state.notice = "«\(app.name)»: переміщено в Кошик \(fmt(freed)). Спорожніть Кошик, щоб звільнити місце."
                }
                if !errors.isEmpty {
                    state.errorMessage = "Не вдалося видалити (\(errors.count)):\n" + errors.prefix(8).joined(separator: "\n")
                }
            }
        }
    }

    private static func finderTrash(_ path: String) -> Bool {
        let escaped = path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "tell application \"Finder\" to delete (POSIX file \"\(escaped)\" as alias)"]
        p.standardError = Pipe()
        p.standardOutput = Pipe()
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0 && !FileManager.default.fileExists(atPath: path)
    }
}

struct AppsTab: View {
    @ObservedObject var state: AppState
    @ObservedObject var model: AppsModel

    var body: some View {
        VStack(spacing: 0) {
            if model.selected == nil {
                Picker("", selection: $model.mode) {
                    Text("Встановлені").tag(AppsModel.Mode.installed)
                    Text("Ігри").tag(AppsModel.Mode.steam)
                    Text("Залишки видалених").tag(AppsModel.Mode.orphans)
                }
                .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 10).padding(.vertical, 8)
            }
            if let app = model.selected { detail(app) } else if model.mode == .orphans { orphanList } else { list }
        }
        .onAppear { model.loadIfNeeded(); if model.mode == .steam { model.loadGamesIfNeeded() } }
        .onChange(of: model.mode) { _, m in if m == .steam { model.loadGamesIfNeeded() } }
        .confirmationDialog("Видалити залишки (\(fmt(model.orphanCheckedSize)))?", isPresented: $model.confirmOrphans) {
            Button("Перемістити в Кошик", role: .destructive) { model.deleteOrphans(state: state) }
            Button("Скасувати", role: .cancel) {}
        } message: {
            Text("Об'єктів: \(model.orphanCheckedCount). Якщо щось виявиться потрібним, поверніть його з Кошика.")
        }
        .confirmationDialog("Видалити вибране (\(fmt(model.checkedSize)))?", isPresented: $model.confirm) {
            Button("Перемістити в Кошик", role: .destructive) { model.deleteChecked(state: state) }
            Button("Скасувати", role: .cancel) {}
        } message: {
            Text("Об'єктів: \(model.checkedCount). Усе потрапить у Кошик, звідки його можна відновити.")
        }
    }

    private var orphanList: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(spacing: 0) {
                    if model.orphansLoading {
                        ProgressView("Пошук залишків…").padding(30)
                    } else if !model.orphansSearched {
                        VStack(spacing: 10) {
                            Text("Знайде в Бібліотеці дані програм, яких на цьому Mac уже немає.")
                                .foregroundStyle(.secondary).multilineTextAlignment(.center)
                            Button("Знайти залишки") { model.findOrphans() }.buttonStyle(.borderedProminent)
                        }.padding(30)
                    } else if model.orphans.isEmpty {
                        Text("Залишків не знайдено.").foregroundStyle(.secondary).padding(30)
                    }
                    ForEach(model.orphans) { o in
                        HStack(spacing: 8) {
                            Toggle("", isOn: model.orphanBinding(o.id)).labelsHidden()
                            VStack(alignment: .leading, spacing: 1) {
                                Text(o.owner).lineLimit(1).truncationMode(.middle)
                                Text("~/Library/" + o.place).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            Text(fmt(o.size)).font(.callout).monospacedDigit().fixedSize()
                            Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: o.path)]) }
                                label: { Image(systemName: "magnifyingglass") }.buttonStyle(.borderless).help("Показати у Finder")
                        }
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        Divider()
                    }
                    if model.orphansSearched && !model.orphans.isEmpty {
                        Text("Програма вважається видаленою, якщо на Mac немає жодної програми того самого виробника. Інструменти командного рядка сюди теж можуть потрапити — перевіряйте перед видаленням.")
                            .font(.caption).foregroundStyle(.secondary).padding(10)
                    }
                }
            }
            if model.orphansSearched {
                Divider()
                HStack {
                    Text("Вибрано: \(model.orphanCheckedCount) · \(fmt(model.orphanCheckedSize))").font(.callout).monospacedDigit()
                    Spacer()
                    Button("Виділити все") { model.setAllOrphans(true) }.controlSize(.small).disabled(model.orphans.isEmpty)
                    Button("Зняти виділення") { model.setAllOrphans(false) }.controlSize(.small).disabled(model.orphans.isEmpty)
                    Button { model.findOrphans() } label: { Image(systemName: "arrow.clockwise") }.disabled(model.orphansLoading)
                    Button { model.confirmOrphans = true } label: { Label("Видалити вибране…", systemImage: "trash") }
                        .buttonStyle(.borderedProminent).tint(.red).disabled(model.orphanCheckedCount == 0)
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
            }
        }
    }

    private var list: some View {
        let apps = model.visibleApps
        return VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Пошук програми", text: $model.search).textFieldStyle(.plain)
                Button { if model.mode == .steam { model.reloadGames() } else { model.reload() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help("Оновити список")
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    if model.mode == .steam && model.gamesLoading {
                        ProgressView("Пошук ігор Steam, Epic і Battle.net…").padding(30)
                    } else if apps.isEmpty {
                        Text(model.mode == .steam ? "Ігор Steam, Epic чи Battle.net не знайдено" : "Програм не знайдено")
                            .foregroundStyle(.secondary).padding(30)
                    }
                    ForEach(apps) { app in
                        HStack(spacing: 10) {
                            Image(nsImage: app.icon).resizable().frame(width: 28, height: 28)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(app.name).lineLimit(1)
                                if let l = app.launcher { Text(l).font(.caption2).foregroundStyle(.secondary) }
                            }
                            Spacer(minLength: 4)
                            if let s = app.size {
                                Text(fmt(s)).font(.callout).monospacedDigit()
                            } else {
                                ProgressView().controlSize(.small)
                            }
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .contentShape(Rectangle())
                        .onTapGesture { model.select(app) }
                    }
                }
            }
        }
    }

    private func detail(_ app: AppInfo) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { model.back() } label: { Image(systemName: "list.bullet") }.help("До списку програм")
                Button { model.step(-1) } label: { Image(systemName: "chevron.left") }
                    .disabled(!model.canStep(-1)).help("Попередня програма")
                Button { model.step(1) } label: { Image(systemName: "chevron.right") }
                    .disabled(!model.canStep(1)).help("Наступна програма")
                Image(nsImage: app.icon).resizable().frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(app.name).font(.headline).lineLimit(1)
                    Text(app.bundleID ?? app.path).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button("Виділити все") { model.setAllItems(true) }.controlSize(.small)
                    .help("Позначає все, включно з налаштуваннями та сейвами")
                Button("Зняти виділення") { model.setAllItems(false) }.controlSize(.small)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    if model.loadingItems {
                        ProgressView("Пошук файлів програми…").padding(30)
                    }
                    ForEach(model.items) { item in
                        HStack(spacing: 8) {
                            Toggle("", isOn: model.checkedBinding(item.id)).labelsHidden()
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text((item.path as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                                    Text(item.category.title).font(.caption2)
                                        .padding(.horizontal, 5).padding(.vertical, 1)
                                        .background(item.category.color.opacity(0.22), in: Capsule())
                                        .fixedSize()
                                }
                                Text((item.path as NSString).deletingLastPathComponent)
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                            }
                            Spacer(minLength: 4)
                            Text(fmt(item.size)).font(.callout).monospacedDigit().fixedSize()
                            Button {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
                            } label: { Image(systemName: "magnifyingglass") }
                                .buttonStyle(.borderless).help("Показати у Finder")
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        Divider()
                    }
                    if !model.loadingItems {
                        Text("Налаштування та дані (де можуть бути сейви) за замовчуванням не позначені — поставте галочку, якщо хочете видалити і їх.")
                            .font(.caption).foregroundStyle(.secondary).padding(10)
                    }
                }
            }
            Divider()
            HStack {
                Text("Вибрано: \(model.checkedCount) · \(fmt(model.checkedSize))").font(.callout).monospacedDigit()
                Spacer()
                Button { model.confirm = true } label: { Label("Видалити вибране…", systemImage: "trash") }
                    .buttonStyle(.borderedProminent).tint(.red).disabled(model.checkedCount == 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
        }
    }
}
