import AppKit
import SwiftUI
import Combine

/// Сегмент кругової діаграми. node == nil означає «інше» (надто дрібні об'єкти).
struct Seg {
    let node: Node?
    let size: Int64
    let a0: Double
    let a1: Double
    let depth: Int
    let hue: Double
}

enum Sunburst {
    static let maxDepth = 5
    static let minAngle = 0.012

    static func build(_ focus: Node) -> [Seg] {
        var segs: [Seg] = []
        guard focus.size > 0 else { return segs }
        func add(_ parent: Node, a0: Double, a1: Double, depth: Int, hue: Double?) {
            guard parent.size > 0 else { return }
            let span = a1 - a0
            var a = a0
            for c in parent.children {
                let s = span * Double(c.size) / Double(parent.size)
                if s < minAngle { break }
                let h = hue ?? ((a + s / 2) / (2 * Double.pi))
                segs.append(Seg(node: c, size: c.size, a0: a, a1: a + s, depth: depth, hue: h))
                if c.isDir && depth < maxDepth { add(c, a0: a, a1: a + s, depth: depth + 1, hue: h) }
                a += s
            }
            if a1 - a > 0.004 {
                let rest = Int64(Double(parent.size) * (a1 - a) / span)
                segs.append(Seg(node: nil, size: rest, a0: a, a1: a1, depth: depth, hue: -1))
            }
        }
        add(focus, a0: 0, a1: 2 * Double.pi, depth: 1, hue: nil)
        return segs
    }

    static func color(_ seg: Seg) -> Color {
        guard let n = seg.node, !n.isAggregate, seg.hue >= 0 else { return Color.gray.opacity(0.35) }
        let d = Double(seg.depth - 1)
        var sat = max(0.30, 0.72 - 0.08 * d)
        if !n.isDir { sat *= 0.7 }
        return Color(hue: seg.hue * 0.92, saturation: sat, brightness: min(0.96, 0.80 + 0.035 * d))
    }
}

final class AppState: ObservableObject {
    enum Phase { case idle, scanning, done }
    enum Tab: Hashable { case folder, top, dupes, changes, apps, xcode, quick, system, basket, log, settings }
    enum DupMode: Hashable { case exact, similar, videos }
    enum SortMode: Hashable { case size, newest, oldest, name }
    struct TrashRecord { let node: Node; let parent: Node; let trashURL: URL; let origPath: String }
    struct Volume: Identifiable { let path: String; let name: String; let total: Int64; let free: Int64; let external: Bool
        var id: String { path } }
    enum DupPhase { case idle, running, done }

    @Published var phase: Phase = .idle
    @Published var root: Node?
    @Published private(set) var focus: Node?
    @Published private(set) var segs: [Seg] = []
    @Published private(set) var hues: [ObjectIdentifier: Double] = [:]
    @Published var hoverNode: Node?
    @Published var hoverOther: Int64?
    @Published var menuTarget: Node?
    @Published var tab: Tab = .folder
    @Published private(set) var basket: [Node] = []
    /// Усі файли від 1 МБ, від найбільшого.
    private var bigFiles: [Node] = []
    @Published private(set) var shownFiles: [Node] = []
    @Published private(set) var shownCount = 0
    @Published private(set) var shownTotal: Int64 = 0
    @Published var filterKind: FileKind? { didSet { applyFilter() } }
    @Published var filterAge: AgeFilter = .any { didSet { applyFilter() } }
    @Published var sortMode: SortMode = .size { didSet { applyFilter() } }
    @Published var searchText = ""
    @Published private(set) var appliedSearch = ""
    @Published var dupMode: DupMode = .exact { didSet { if dupMode != oldValue { resetDuplicates() } } }
    @Published private(set) var changes: [Change] = []
    @Published private(set) var changesSince: Date?
    private var deltas: [String: Int64] = [:]
    @Published private(set) var projectJunk: [ProjectJunk] = []
    @Published private(set) var languageJunk: [Node]?
    @Published private(set) var canUndo = false
    private var lastTrashed: [TrashRecord] = []
    @Published private(set) var adminScan = false
    /// Показуємо збережене сканування, а не щойно зроблене.
    @Published private(set) var loadingSaved = false
    @Published private(set) var scanDate: Date?
    private var savedMeta: SavedScanMeta?
    /// Рядок, вибраний клавіатурою.
    @Published var selectedNode: Node?
    @Published var focusSearch = 0
    private var keyMonitor: Any?
    let space = SpaceMonitor()
    let system = SystemModel()
    let auto = AutoCleaner()
    let tools = ToolsModel()
    let updater = Updater()

    /// Великі файли iCloud Drive, які зараз займають місце на диску.
    var iCloudFiles: [Node] {
        let prefix = NSHomeDirectory() + "/Library/Mobile Documents/"
        return bigFiles.lazy.filter { $0.size >= 20_000_000 && $0.parent != nil }
            .filter { $0.path.hasPrefix(prefix) }.prefix(200).map { $0 }
    }
    @Published private(set) var dupGroups: [[Node]] = []
    @Published private(set) var dupPhase: DupPhase = .idle
    @Published private(set) var dupProgress = ""
    @Published var askEmptyTrash = false
    @Published var askDelete = false
    /// Процеси, які використовують позначені файли; непорожній список показує попередження.
    @Published var inUse: [BusyProcess] = []
    private(set) var pendingPermanent = false
    /// Частка виконаного під час видалення (nil — смуга не показується).
    @Published private(set) var progressFraction: Double?
    @Published private(set) var progressDetail = ""
    /// Докладні рядки під смугою: обсяг і файли, швидкість і час, поточний шлях.
    @Published private(set) var progressLines: [String] = []
    private var deleteCancel: CancelFlag?
    /// Шлях провалювання всередину на вкладці «Очищення»; порожній — загальний список.
    @Published private(set) var cleanupPath: [Node] = []
    /// Відкрита збірна категорія на вкладці «Очищення» (наразі лише node_modules).
    @Published private(set) var cleanupGroupOpen = false
    @Published var busyText: String?
    let apps = AppsModel()
    let xcode = XcodeModel()
    private var dupCancel: CancelFlag?
    @Published var version = 0
    @Published var progFiles = 0
    @Published var progBytes: Int64 = 0
    @Published var progPath = ""
    @Published var unreadable = 0
    @Published var scanSeconds: Double = 0
    @Published var deleting = false
    @Published var notice: String?
    @Published var errorMessage: String?

    /// Історія переходів: папка на діаграмі разом із вкладкою, з якої перейшли.
    @Published private(set) var backStack: [(node: Node, tab: Tab)] = []
    @Published private(set) var forwardStack: [(node: Node, tab: Tab)] = []
    private var basketSet = Set<ObjectIdentifier>()
    private var scanner: DiskScanner?
    private var timer: Timer?

    init() {
        auto.start(space: space)
        updater.onFound = { [weak self] v in
            self?.notice = "Доступна версія \(v). Відкрийте «Параметри», щоб оновити."
        }
        updater.start()
        if !CommandLine.arguments.contains("--open"), SavedScan.loadMeta() != nil {
            DispatchQueue.main.async { self.loadSaved() }
        }
    }

    /// Відкриває останнє сканування з диска і дочитує, що змінилося відтоді.
    func loadSaved() {
        guard phase == .idle, let meta = SavedScan.loadMeta() else { return }
        phase = .scanning
        loadingSaved = true
        adminScan = false
        progPath = meta.root
        DispatchQueue.global(qos: .userInitiated).async {
            let loaded = DiskScanner.load(SavedScan.treePath)
            let top = loaded.map { DiskScanner.bigFiles($0.root) } ?? []
            let junk = loaded.map { DiskScanner.projectJunk($0.root) } ?? []
            DispatchQueue.main.async {
                self.loadingSaved = false
                guard let loaded = loaded, loaded.root.name == meta.root else {
                    SavedScan.clear()
                    self.phase = .idle
                    return
                }
                self.root = loaded.root
                self.progFiles = loaded.root.fileCount
                self.unreadable = meta.unreadable
                self.scanSeconds = 0
                self.scanDate = Date(timeIntervalSince1970: meta.date)
                self.savedMeta = meta
                self.bigFiles = top
                self.projectJunk = junk
                self.applyFilter()
                self.tab = .folder
                self.setFocus(loaded.root)
                withAnimation(.easeInOut(duration: 0.35)) { self.phase = .done }
                self.refreshChanges(quiet: true)
            }
        }
    }

    /// Дочитує лише ті папки, що змінились після останнього сканування чи оновлення.
    func refreshChanges(quiet: Bool = false) {
        guard let root = root, busyText == nil, phase == .done, let meta = savedMeta else {
            if !quiet { notice = "Оновлення доступне після звичайного сканування." }
            return
        }
        busyText = "Оновлення змін на диску…"
        let newEventID = FSEventsGetCurrentEventId()
        DispatchQueue.global(qos: .userInitiated).async {
            guard let dirs = ChangeFeed.changedDirs(root: root.name, since: meta.eventID), dirs.count <= 40_000 else {
                DispatchQueue.main.async {
                    self.busyText = nil
                    self.notice = "Змін надто багато або журнал системи неповний — зробіть нове сканування."
                }
                return
            }
            let sc = DiskScanner(rootPath: root.name)
            sc.prepare()
            var patches: [DirPatch] = []
            for (path, deep) in dirs.sorted(by: { $0.key.count < $1.key.count }) {
                guard let node = self.node(at: path), node.isDir else { continue }
                if let p = sc.computePatch(for: node, path: path, deep: deep) { patches.append(p) }
            }
            DispatchQueue.main.async {
                var changed = 0
                for p in patches where self.isAttached(p.dir) { if self.apply(p) { changed += 1 } }
                self.bigFiles = DiskScanner.bigFiles(root)
                self.projectJunk = DiskScanner.projectJunk(root)
                self.basket.removeAll { !self.isAttached($0) }
                self.basketSet = Set(self.basket.map { ObjectIdentifier($0) })
                self.pruneDerived()
                if let f = self.focus, !self.isAttached(f) { self.focus = root }
                self.hoverNode = nil; self.menuTarget = nil; self.selectedNode = nil
                self.rebuild()
                self.version += 1
                self.progFiles = root.fileCount
                var m = meta
                m.eventID = newEventID
                m.date = Date().timeIntervalSince1970
                self.savedMeta = m
                self.scanDate = Date()
                self.space.refresh()
                // Зберігаємо у фоні, поки вікно ще заблоковане: дерево в цей час ніхто не змінює.
                DispatchQueue.global(qos: .utility).async {
                    SavedScan.save(root: root, meta: m)
                    DispatchQueue.main.async {
                        self.busyText = nil
                        if !quiet || changed > 0 { self.notice = "Оновлено папок: \(changed)." }
                    }
                }
            }
        }
    }

    /// Застосовує перечитаний вміст папки до дерева. Повертає true, якщо щось змінилось.
    private func apply(_ p: DirPatch) -> Bool {
        for u in p.fileUpdates { u.node.size = u.size; u.node.time = u.time }
        let kept = Set(p.children.map { ObjectIdentifier($0) })
        for old in p.dir.children where !kept.contains(ObjectIdentifier(old)) { old.parent = nil }
        for c in p.children { c.parent = p.dir }
        let newSize = p.children.reduce(Int64(0)) { $0 + $1.size }
        let newCount = p.children.reduce(0) { $0 + $1.fileCount }
        let dSize = newSize - p.dir.size
        let dCount = newCount - p.dir.fileCount
        let same = dSize == 0 && dCount == 0 && p.dir.children.count == p.children.count
        p.dir.children = p.children.sorted { $0.size > $1.size }
        p.dir.time = p.time
        var n: Node? = p.dir
        while let c = n {
            c.size += dSize
            c.fileCount += dCount
            if dSize != 0, let gp = c.parent { gp.children.sort { $0.size > $1.size } }
            n = c.parent
        }
        return !same
    }

    // MARK: Сканування

    func startScan(_ path: String, admin: Bool = false) {
        phase = .scanning
        adminScan = admin
        root = nil; focus = nil; segs = []; basket = []; basketSet = []; clearDerived()
        notice = nil; progFiles = 0; progBytes = 0; progPath = path; unreadable = 0
        let sc = DiskScanner(rootPath: path)
        scanner = sc
        let started = Date()
        let eventID = FSEventsGetCurrentEventId()
        timer?.invalidate()
        if !admin {
            timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                let s = sc.progress.snapshot()
                self?.progFiles = s.files; self?.progBytes = s.bytes; self?.progPath = s.path
            }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            var r: Node?
            var unreadable = 0
            var failure: String?
            if admin {
                switch AppState.runAdminScan(path) {
                case .success(let loaded): r = loaded.root; unreadable = loaded.unreadable
                case .failure(let e): failure = e.message
                }
            } else {
                r = sc.scan()
                unreadable = sc.progress.snapshot().unreadable
            }
            let top = r.map { DiskScanner.bigFiles($0) } ?? []
            let junk = r.map { DiskScanner.projectJunk($0) } ?? []
            let hist = r.map { History.compareAndSave(root: $0) }
            let meta = SavedScanMeta(root: path, date: Date().timeIntervalSince1970, eventID: eventID,
                                     unreadable: unreadable, admin: admin)
            if let r = r, !sc.progress.cancelled { SavedScan.save(root: r, meta: meta) }
            DispatchQueue.main.async {
                guard self.scanner === sc else { return }
                self.timer?.invalidate(); self.timer = nil
                self.scanner = nil
                guard let r = r else {
                    self.phase = .idle
                    if let f = failure, !f.isEmpty { self.errorMessage = f }
                    else if !admin && !sc.progress.cancelled { self.errorMessage = "Не вдалося прочитати \(path)" }
                    return
                }
                self.progFiles = r.fileCount
                self.unreadable = unreadable
                self.scanSeconds = Date().timeIntervalSince(started)
                self.root = r
                self.savedMeta = meta
                self.scanDate = Date()
                self.bigFiles = top
                self.projectJunk = junk
                self.changes = hist?.changes ?? []
                self.deltas = hist?.deltas ?? [:]
                self.changesSince = hist?.since
                self.applyFilter()
                self.tab = .folder
                self.setFocus(r)
                withAnimation(.easeInOut(duration: 0.35)) { self.phase = .done }
                self.space.refresh()
            }
        }
    }

    struct ScanFailure: Error { let message: String }

    /// Запускає цей самий застосунок як сканер від імені адміністратора (macOS сама запитає пароль).
    private static func runAdminScan(_ path: String) -> Result<(root: Node, unreadable: Int), ScanFailure> {
        func sh(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        guard let exe = Bundle.main.executablePath else { return .failure(ScanFailure(message: "Не знайдено виконуваний файл.")) }
        let out = NSTemporaryDirectory() + "disklens-\(UUID().uuidString).tree"
        defer { try? FileManager.default.removeItem(atPath: out) }
        let cmd = "\(sh(exe)) --dump \(sh(path)) \(sh(out))"
        let script = "do shell script \"" + cmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            + "\" with administrator privileges"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script]
        let err = Pipe()
        p.standardError = err
        p.standardOutput = Pipe()
        do { try p.run() } catch { return .failure(ScanFailure(message: error.localizedDescription)) }
        let text = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            // -128: користувач скасував запит пароля.
            return .failure(ScanFailure(message: text.contains("-128") ? "" : "Сканування з правами адміністратора не вдалося.\n\(text)"))
        }
        guard let loaded = DiskScanner.load(out) else { return .failure(ScanFailure(message: "Не вдалося прочитати результат сканування.")) }
        return .success(loaded)
    }

    var volumes: [Volume] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                      .volumeIsInternalKey, .volumeIsBrowsableKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { u in
            guard let v = try? u.resourceValues(forKeys: Set(keys)), let total = v.volumeTotalCapacity, total > 0,
                  u.path != "/" else { return nil }
            return Volume(path: u.path, name: v.volumeName ?? u.lastPathComponent, total: Int64(total),
                          free: Int64(v.volumeAvailableCapacity ?? 0), external: !(v.volumeIsInternal ?? false))
        }
    }

    func cancelScan() {
        scanner?.progress.cancel()
    }

    func reset() {
        withAnimation(.easeInOut(duration: 0.3)) { phase = .idle }
        root = nil; focus = nil; segs = []; basket = []; basketSet = []; clearDerived()
    }

    // MARK: Навігація

    func setFocus(_ node: Node, record: Bool = true) {
        guard node.isDir else { return }
        if record, let f = focus, f !== node {
            backStack.append((f, tab))
            forwardStack = []
        }
        focus = node
        hoverNode = nil; hoverOther = nil; selectedNode = nil
        rebuild()
    }

    private var mouseMonitor: Any?

    /// Список, яким зараз керує клавіатура.
    private var keyboardList: [Node] {
        switch tab {
        case .folder: return focus?.children ?? []
        case .top: return shownFiles
        case .basket: return basket
        case .quick: return cleanupPath.last?.children ?? []
        default: return []
        }
    }

    static let tabOrder: [Tab] = [.folder, .top, .dupes, .changes, .apps, .xcode, .quick, .system, .basket]

    /// Стрілки, Enter, пробіл, Delete, ⌘F, ⌘1…9 — коли курсор не в текстовому полі.
    func installKeyboard() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, self.phase == .done, self.busyText == nil,
                  let window = NSApp.keyWindow, window.attachedSheet == nil,
                  window.styleMask.contains(.titled), !(window is NSPanel) else { return event }
            let typing = window.firstResponder is NSText
            let cmd = event.modifierFlags.contains(.command)
            if cmd, let ch = event.charactersIgnoringModifiers {
                if ch == "f" { self.tab = .top; self.focusSearch += 1; return nil }
                if let n = Int(ch), n >= 1, n <= AppState.tabOrder.count {
                    withAnimation(.spring(duration: 0.3)) { self.tab = AppState.tabOrder[n - 1] }
                    return nil
                }
                if event.keyCode == 126 { self.keyUp(); return nil }
                return event
            }
            if typing { return event }
            let list = self.keyboardList
            let index = self.selectedNode.flatMap { s in list.firstIndex { $0 === s } }
            switch event.keyCode {
            case 125: // вниз
                guard !list.isEmpty else { return event }
                self.selectedNode = list[min(list.count - 1, (index ?? -1) + 1)]
            case 126: // вгору
                guard !list.isEmpty else { return event }
                self.selectedNode = list[max(0, (index ?? 1) - 1)]
            case 36, 76, 124: // Enter, стрілка вправо
                guard let n = self.selectedNode else { return event }
                if n.isAggregate { self.expand(n) }
                else if self.tab == .quick { if n.isDir { self.cleanupEnter(n) } }
                else if n.isDir && self.tab == .folder { self.setFocus(n) }
                else if event.keyCode != 124 { self.showInDiagram(n) }
            case 123: self.keyUp() // стрілка вліво
            case 49: // пробіл
                guard let n = self.selectedNode, !n.isDir, !n.isAggregate else { return event }
                self.quickLook(n)
            case 51, 117: // Delete
                guard let n = self.selectedNode, self.canDelete(n) else { return event }
                self.setMarked(n, !self.isMarked(n))
            case 53: // Esc
                if self.tab == .quick, self.cleanupInside { self.cleanupBack() } else { return event }
            default: return event
            }
            return nil
        }
    }

    private func keyUp() {
        if tab == .quick, cleanupInside { cleanupBack() } else { goUp() }
    }

    /// Бокові кнопки миші: 3 — назад, 4 — вперед, як у браузері.
    func installMouseNavigation() {
        guard mouseMonitor == nil else { return }
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .otherMouseDown) { [weak self] event in
            guard let self = self, self.phase == .done, self.busyText == nil,
                  event.buttonNumber == 3 || event.buttonNumber == 4 else { return event }
            self.navigate(event.buttonNumber == 3 ? -1 : 1)
            return nil
        }
    }

    /// У відкритій програмі на вкладці «Програми» перемикає програми, інакше ходить по історії папок.
    func navigate(_ delta: Int) {
        if tab == .quick, cleanupInside, delta < 0 {
            cleanupBack()
        } else if tab == .apps, apps.selected != nil {
            if apps.canStep(delta) { apps.step(delta) } else if delta < 0 { apps.back() }
        } else if delta < 0 { goBack() } else { goForward() }
    }

    func goBack() {
        while let e = backStack.popLast() {
            guard isAttached(e.node) else { continue }
            if let f = focus { forwardStack.append((f, tab)) }
            setFocus(e.node, record: false)
            withAnimation(.spring(duration: 0.3)) { tab = e.tab }
            return
        }
    }

    func goForward() {
        while let e = forwardStack.popLast() {
            guard isAttached(e.node) else { continue }
            if let f = focus { backStack.append((f, tab)) }
            setFocus(e.node, record: false)
            withAnimation(.spring(duration: 0.3)) { tab = e.tab }
            return
        }
    }

    func goUp() {
        if let p = focus?.parent { setFocus(p) }
    }

    func showInDiagram(_ node: Node) {
        if let target = node.isDir ? node : node.parent {
            setFocus(target)
            tab = .folder
        }
    }

    private func rebuild() {
        guard let f = focus else { segs = []; hues = [:]; return }
        let s = Sunburst.build(f)
        var h: [ObjectIdentifier: Double] = [:]
        for seg in s where seg.depth == 1 {
            if let n = seg.node, !n.isAggregate { h[ObjectIdentifier(n)] = seg.hue }
        }
        segs = s
        hues = h
    }

    func node(at path: String) -> Node? {
        guard let root = root else { return nil }
        let rp = root.name
        if path == rp { return root }
        let prefix = rp == "/" ? "/" : rp + "/"
        guard path.hasPrefix(prefix) else { return nil }
        var cur = root
        for comp in path.dropFirst(prefix.count).split(separator: "/") {
            guard let next = cur.children.first(where: { !$0.isAggregate && $0.name == comp }) else { return nil }
            cur = next
        }
        return cur
    }

    private func isAttached(_ node: Node) -> Bool {
        var n: Node? = node
        while let c = n {
            if c === root { return true }
            n = c.parent
        }
        return false
    }

    // MARK: Позначення для видалення

    var basketSize: Int64 { basket.reduce(0) { $0 + $1.size } }

    func canDelete(_ node: Node) -> Bool {
        guard !node.isAggregate, node.parent != nil else { return false }
        let path = node.path
        return !Protection.isProtected(path) && !Exclusions.shared.contains(path)
    }

    func isMarked(_ node: Node) -> Bool {
        if basketSet.isEmpty { return false }
        var n: Node? = node
        while let c = n {
            if basketSet.contains(ObjectIdentifier(c)) { return true }
            n = c.parent
        }
        return false
    }

    private func hasAncestor(_ node: Node, _ anc: Node) -> Bool {
        var n = node.parent
        while let c = n {
            if c === anc { return true }
            n = c.parent
        }
        return false
    }

    func mark(_ node: Node) {
        guard canDelete(node), !isMarked(node) else { return }
        basket.removeAll { hasAncestor($0, node) }
        basket.append(node)
        basket.sort { $0.size > $1.size }
        basketSet = Set(basket.map { ObjectIdentifier($0) })
    }

    /// Позначає багато об'єктів за один прохід.
    func mark(all nodes: [Node]) {
        var added = false
        for n in nodes where canDelete(n) && !isMarked(n) {
            basket.append(n)
            basketSet.insert(ObjectIdentifier(n))
            added = true
        }
        guard added else { return }
        basket = basket.filter { n in !basket.contains { hasAncestor(n, $0) } }
        basket.sort { $0.size > $1.size }
        basketSet = Set(basket.map { ObjectIdentifier($0) })
    }

    /// Знімає позначку з усіх переданих об'єктів (також якщо позначено папку вище).
    func unmark(all nodes: [Node]) {
        for n in nodes where isMarked(n) { setMarked(n, false) }
    }

    /// Позначає об'єкт за шляхом (для перетягування).
    func mark(path: String) {
        if let n = node(at: path) { mark(n) }
    }

    func unmark(_ node: Node) {
        basket.removeAll { $0 === node }
        basketSet = Set(basket.map { ObjectIdentifier($0) })
    }

    func toggleMark(_ node: Node) {
        if basketSet.contains(ObjectIdentifier(node)) { unmark(node) } else { mark(node) }
    }

    /// Вміст папки, який має сенс позначати разом: без службових даних macOS.
    private func cleanable(_ node: Node) -> [Node] {
        let folder = node.path
        return node.children.filter { !$0.isAggregate && !Protection.isSystemManaged($0.name, in: folder) }
    }

    func markContents(of node: Node) {
        mark(all: cleanable(node))
    }

    func unmarkContents(of node: Node) {
        let ids = Set(node.children.map { ObjectIdentifier($0) })
        basket.removeAll { ids.contains(ObjectIdentifier($0)) }
        basketSet = Set(basket.map { ObjectIdentifier($0) })
    }

    /// Чи позначено весь вміст папки, який узагалі можна видаляти.
    func isContentsMarked(_ node: Node) -> Bool {
        if basketSet.isEmpty { return false }
        let deletable = cleanable(node)
        return !deletable.isEmpty && deletable.allSatisfy { isMarked($0) }
    }

    // MARK: Провалювання всередину на вкладці «Очищення»

    func cleanupEnter(_ node: Node) {
        guard node.isDir else { return }
        cleanupPath.append(node)
        peek(node)
    }

    func cleanupBack() {
        guard !cleanupPath.isEmpty else { cleanupGroupOpen = false; return }
        cleanupPath.removeLast()
        if let n = cleanupPath.last { peek(n) }
    }

    func cleanupHome() { cleanupPath = []; cleanupGroupOpen = false }

    func cleanupOpenGroup() { cleanupPath = []; cleanupGroupOpen = true }

    var cleanupInside: Bool { !cleanupPath.isEmpty || cleanupGroupOpen }

    /// Усі папки node_modules, знайдені під час сканування.
    var nodeModules: [ProjectJunk] { visibleJunk.filter { $0.node.name == "node_modules" } }

    /// Службові папки проєктів без тих, що у винятках.
    var visibleJunk: [ProjectJunk] {
        Exclusions.shared.paths.isEmpty ? projectJunk : projectJunk.filter { !Exclusions.shared.contains($0.node.path) }
    }

    func exclude(_ node: Node) {
        guard !node.isAggregate else { return }
        Exclusions.shared.add(node.path)
        basket.removeAll { Exclusions.shared.contains($0.path) }
        basketSet = Set(basket.map { ObjectIdentifier($0) })
        version += 1
    }

    func cleanupJump(to index: Int) {
        guard index < cleanupPath.count else { return }
        cleanupPath = Array(cleanupPath.prefix(index + 1))
        if let n = cleanupPath.last { peek(n) }
    }

    /// Ставить або знімає позначку з одного об'єкта. Якщо позначено всю папку вище,
    /// розбиває її позначку на окремі об'єкти, щоб зняти лише з цього.
    func setMarked(_ node: Node, _ on: Bool) {
        if on { mark(node); return }
        if basketSet.contains(ObjectIdentifier(node)) { unmark(node); return }
        var chain: [Node] = [node]
        var p = node.parent
        while let c = p {
            chain.append(c)
            if basketSet.contains(ObjectIdentifier(c)) { break }
            p = c.parent
        }
        guard let anc = chain.last, basketSet.contains(ObjectIdentifier(anc)) else { return }
        unmark(anc)
        var keep: [Node] = []
        for i in stride(from: chain.count - 1, to: 0, by: -1) {
            let onPath = chain[i - 1]
            keep += chain[i].children.filter { $0 !== onPath }
        }
        mark(all: keep)
    }

    /// Показує папку на діаграмі, не перемикаючи вкладку.
    func peek(_ node: Node) {
        if let target = node.isDir ? node : node.parent { setFocus(target) }
    }

    func clearBasket() {
        basket = []; basketSet = []
    }

    // MARK: Видалення

    struct BusyProcess: Identifiable {
        let pid: Int32
        let name: String
        /// Що саме з позначеного цей процес використовує.
        let what: String
        var id: Int32 { pid }
    }
    private struct Stopped: Error {}

    /// Шукає запущені процеси, які тримають відкритими файли з переданих шляхів
    /// або працюють у папці проєкту, чию службову папку (node_modules тощо) збираються видалити.
    static func processesUsing(_ rawPaths: [String]) -> [BusyProcess] {
        // Система показує справжні шляхи: /private/var замість /var тощо.
        let paths = rawPaths.map { p -> String in
            for short in ["/var/", "/tmp/", "/etc/"] where p.hasPrefix(short) { return "/private" + p }
            return p
        }
        let targets = Set(paths)
        let junkNames: Set<String> = ["node_modules", ".venv", "venv", "Pods", ".next", ".gradle", ".dart_tool"]
        var projects: [String: String] = [:]
        for p in paths where junkNames.contains((p as NSString).lastPathComponent) {
            projects[(p as NSString).deletingLastPathComponent] = p
        }
        let out = Shell.run("/usr/sbin/lsof", ["-w", "-n", "-P", "-Fpcfn", "-u", "\(getuid())"]).out
        let me = getpid()
        var found: [Int32: BusyProcess] = [:]
        var pid: Int32 = 0
        var cmd = ""
        var fd = ""
        for line in out.split(separator: "\n") {
            guard let tag = line.first else { continue }
            let value = String(line.dropFirst())
            switch tag {
            case "p": pid = Int32(value) ?? 0; cmd = ""
            case "c": cmd = value
            case "f": fd = value
            case "n":
                guard pid != me, pid != 0, found[pid] == nil, value.hasPrefix("/"), cmd != "lsof" else { continue }
                var cur = value
                while cur.count > 1 {
                    if targets.contains(cur) { found[pid] = BusyProcess(pid: pid, name: cmd, what: cur); break }
                    if fd == "cwd", let t = projects[cur] { found[pid] = BusyProcess(pid: pid, name: cmd, what: t); break }
                    cur = (cur as NSString).deletingLastPathComponent
                }
            default: break
            }
        }
        return found.values.sorted { $0.name < $1.name }
    }

    /// Зупиняє процеси з попередження і продовжує видалення.
    func stopBusyAndDelete() {
        let list = inUse
        inUse = []
        busyText = "Зупинка процесів…"
        DispatchQueue.global(qos: .userInitiated).async {
            for p in list { kill(p.pid, SIGTERM) }
            Thread.sleep(forTimeInterval: 1.5)
            DispatchQueue.main.async {
                self.busyText = nil
                self.performDelete(permanent: self.pendingPermanent, force: true)
            }
        }
    }

    func cancelDelete() { deleteCancel?.cancel() }

    /// Після повернення файлу з журналу кнопка «Скасувати видалення» вже не має сенсу.
    func clearUndo() { lastTrashed = []; canUndo = false }

    /// «5 с», «2 хв 10 с», «1 год 4 хв».
    static func duration(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        if s < 60 { return "\(s) с" }
        if s < 3600 { return "\(s / 60) хв \(s % 60) с" }
        return "\(s / 3600) год \((s % 3600) / 60) хв"
    }

    func performDelete(permanent: Bool, force: Bool = false) {
        let items = basket.map { ($0, $0.path) }
        guard !items.isEmpty, !deleting else { return }
        if !force {
            guard busyText == nil else { return }
            busyText = "Перевірка, чи файли не використовуються…"
            let paths = items.map { $0.1 }
            DispatchQueue.global(qos: .userInitiated).async {
                let found = AppState.processesUsing(paths)
                DispatchQueue.main.async {
                    self.busyText = nil
                    if found.isEmpty { self.performDelete(permanent: permanent, force: true) }
                    else { self.pendingPermanent = permanent; self.inUse = found }
                }
            }
            return
        }
        inUse = []
        deleting = true
        busyText = permanent ? "Видалення…" : "Переміщення в Кошик…"
        notice = nil
        progressFraction = 0
        progressDetail = ""
        progressLines = []
        let cancel = CancelFlag()
        deleteCancel = cancel
        let totalBytes = max(1, items.reduce(Int64(0)) { $0 + $1.0.size })
        let totalFiles = items.reduce(0) { $0 + max(1, $1.0.fileCount) }
        let startedAt = Date()
        let trashPrefix = NSHomeDirectory() + "/.Trash/"
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            var done: [Node] = []
            var logItems: [(path: String, size: Int64, permanent: Bool, trashPath: String?)] = []
            var errors: [String] = []
            var denied: [String] = []
            var anyTrashed = false
            var records: [TrashRecord] = []
            var doneBytes: Int64 = 0
            var doneFiles = 0
            var lastReport = Date.distantPast
            var index = 0
            func report(_ path: String) {
                let now = Date()
                guard now.timeIntervalSince(lastReport) > 0.08 else { return }
                lastReport = now
                let fraction = min(1, Double(doneBytes) / Double(totalBytes))
                let elapsed = max(0.001, now.timeIntervalSince(startedAt))
                let speed = Double(doneBytes) / elapsed
                var timing = "Минуло \(AppState.duration(elapsed))"
                if doneBytes > 0 && elapsed > 0.5 {
                    timing = "Швидкість \(fmt(Int64(speed)))/с · минуло \(AppState.duration(elapsed))"
                        + " · лишилось ≈ \(AppState.duration(Double(totalBytes - doneBytes) / max(speed, 1)))"
                }
                let lines = [
                    "Об'єкт \(index) з \(items.count) · \(fmt(doneBytes)) з \(fmt(totalBytes))",
                    "Файлів: \(doneFiles) з \(totalFiles)",
                    timing,
                    (path as NSString).abbreviatingWithTildeInPath,
                ]
                DispatchQueue.main.async {
                    guard self.deleteCancel === cancel else { return }
                    self.progressFraction = fraction
                    self.progressLines = lines
                }
            }
            // Великі папки видаляємо частинами, щоб смуга рухалась, а «Зупинити» спрацьовувало швидко.
            func removeTree(_ node: Node, _ path: String) throws {
                if cancel.cancelled { throw Stopped() }
                guard fm.fileExists(atPath: path) || (try? fm.attributesOfItem(atPath: path)) != nil else { return }
                if node.isDir && node.size > 100_000_000 && !node.children.isEmpty {
                    for c in node.children where !c.isAggregate {
                        try removeTree(c, path + "/" + c.name)
                    }
                    try fm.removeItem(atPath: path)
                } else {
                    report(path)
                    try fm.removeItem(atPath: path)
                    doneBytes += node.size
                    doneFiles += max(1, node.fileCount)
                    lastReport = .distantPast
                    report(path)
                }
            }
            for (node, path) in items {
                if cancel.cancelled { break }
                index += 1
                report(path)
                let url = URL(fileURLWithPath: path)
                if Protection.isProtected(path) { errors.append("\(path): захищений шлях"); continue }
                func attempt() throws {
                    if permanent || path.hasPrefix(trashPrefix) {
                        try removeTree(node, path)
                    } else {
                        var result: NSURL?
                        try fm.trashItem(at: url, resultingItemURL: &result)
                        anyTrashed = true
                        doneBytes += node.size
                        doneFiles += max(1, node.fileCount)
                        if let t = result as URL?, let parent = node.parent {
                            records.append(TrashRecord(node: node, parent: parent, trashURL: t, origPath: path))
                        }
                    }
                }
                do {
                    do { try attempt() } catch {
                        if error is Stopped { throw error }
                        // Деякі інструменти (Go, Nix) роблять свої папки «лише для читання».
                        // Повертаємо собі право запису і пробуємо ще раз.
                        guard fm.fileExists(atPath: path), AppState.makeWritable(path) else { throw error }
                        try attempt()
                    }
                    done.append(node)
                    let trashed = records.last.flatMap { $0.origPath == path ? $0.trashURL.path : nil }
                    logItems.append((path, node.size, trashed == nil, trashed))
                } catch {
                    if error is Stopped { break }
                    if !fm.fileExists(atPath: path) { done.append(node) } else {
                        let e = error as NSError
                        let posix = (e.userInfo[NSUnderlyingErrorKey] as? NSError)?.code
                        let noAccess = e.domain == NSCocoaErrorDomain && (e.code == NSFileWriteNoPermissionError || e.code == NSFileReadNoPermissionError)
                            || posix == Int(EPERM) || posix == Int(EACCES)
                        if noAccess { denied.append(node.name) } else { errors.append("\(node.name): \(error.localizedDescription)") }
                    }
                }
            }
            DispatchQueue.main.async {
                var freed: Int64 = 0
                for n in done { freed += n.size; self.detach(n) }
                self.lastTrashed = records
                self.canUndo = !records.isEmpty
                DeletionLog.shared.add(logItems)
                self.space.refresh()
                self.basket.removeAll { n in done.contains { $0 === n } }
                self.basketSet = Set(self.basket.map { ObjectIdentifier($0) })
                self.pruneDerived()
                if let f = self.focus, !self.isAttached(f) { self.focus = self.root }
                self.hoverNode = nil; self.menuTarget = nil
                self.rebuild()
                self.version += 1
                self.deleting = false
                self.busyText = nil
                self.progressFraction = nil
                self.deleteCancel = nil
                if cancel.cancelled {
                    self.notice = "Зупинено. Встигло видалитись близько \(fmt(doneBytes)); перескануйте, щоб побачити точні розміри."
                } else if !done.isEmpty {
                    self.notice = anyTrashed
                        ? "Переміщено в Кошик: \(fmt(freed)). Спорожніть Кошик, щоб звільнити місце."
                        : "Видалено назавжди: \(fmt(freed))."
                }
                var message = ""
                if !denied.isEmpty {
                    message = "macOS не дозволила видалити об'єктів: \(denied.count). Решту видалено.\n\n"
                        + "Зазвичай причина одна з двох:\n"
                        + "• DiskLens не має «Повного доступу до диска» (Системні параметри → Приватність і безпека). Надайте його й повторіть.\n"
                        + "• Це службові дані macOS чи програми, яка зараз працює; система захищає їх завжди, і це нормально.\n\n"
                        + "Пропущено: " + denied.prefix(10).joined(separator: ", ") + (denied.count > 10 ? " та ще \(denied.count - 10)" : "") + "."
                }
                if !errors.isEmpty {
                    if !message.isEmpty { message += "\n\n" }
                    message += "Інші помилки (\(errors.count)):\n" + errors.prefix(6).joined(separator: "\n")
                }
                if !message.isEmpty { self.errorMessage = message }
                if self.basket.isEmpty && self.tab == .basket { self.tab = .folder }
            }
        }
    }

    /// Додає власникові право запису на всі вкладені папки. Чужі файли не чіпає.
    /// Повертає true, якщо хоч щось змінилося (тобто є сенс пробувати видалити ще раз).
    static func makeWritable(_ path: String) -> Bool {
        let me = getuid()
        var changed = false
        func fix(_ p: String) {
            var st = stat()
            guard lstat(p, &st) == 0, st.st_uid == me, st.st_mode & S_IFMT == S_IFDIR else { return }
            if st.st_mode & 0o700 != 0o700, chmod(p, (st.st_mode & 0o7777) | 0o700) == 0 { changed = true }
        }
        fix(path)
        if let e = FileManager.default.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: [.isDirectoryKey],
                                                  options: [], errorHandler: { _, _ in true }) {
            for case let u as URL in e {
                if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { fix(u.path) }
            }
        }
        return changed
    }

    /// Повертає з Кошика те, що видалили останнім разом, і відновлює дерево.
    func undoDelete() {
        let records = lastTrashed
        guard !records.isEmpty, busyText == nil else { return }
        lastTrashed = []; canUndo = false
        let fm = FileManager.default
        var restored: Int64 = 0
        var failed = 0
        for r in records {
            do {
                try fm.moveItem(at: r.trashURL, to: URL(fileURLWithPath: r.origPath))
            } catch { failed += 1; continue }
            guard isAttached(r.parent) else { continue }
            r.node.parent = r.parent
            r.parent.children.append(r.node)
            var p: Node? = r.parent
            while let c = p {
                c.size += r.node.size
                c.fileCount += r.node.fileCount
                c.children.sort { $0.size > $1.size }
                p = c.parent
            }
            restored += r.node.size
        }
        if let root = root { bigFiles = DiskScanner.bigFiles(root) }
        applyFilter()
        rebuild()
        version += 1
        space.refresh()
        notice = "Відновлено з Кошика: \(fmt(restored))." + (failed > 0 ? " Не вдалося повернути: \(failed)." : "")
    }

    private func detach(_ node: Node) {
        guard let parent = node.parent else { return }
        parent.children.removeAll { $0 === node }
        node.parent = nil
        var p: Node? = parent
        while let c = p {
            c.size -= node.size
            c.fileCount -= node.fileCount
            if let gp = c.parent { gp.children.sort { $0.size > $1.size } }
            p = c.parent
        }
    }

    // MARK: Файли: фільтри за типом і віком

    private func clearDerived() {
        backStack = []; forwardStack = []
        bigFiles = []; shownFiles = []; shownCount = 0; shownTotal = 0
        dupCancel?.cancel(); dupCancel = nil
        dupGroups = []; dupPhase = .idle; dupProgress = ""
        changes = []; deltas = [:]; changesSince = nil; projectJunk = []; languageJunk = nil
        lastTrashed = []; canUndo = false; appliedSearch = ""; searchText = ""; cleanupPath = []; cleanupGroupOpen = false
    }

    func resetDuplicates() {
        dupCancel?.cancel(); dupCancel = nil
        dupGroups = []; dupPhase = .idle; dupProgress = ""
    }

    func delta(for node: Node) -> Int64? {
        guard !deltas.isEmpty, node.isDir else { return nil }
        return deltas[node.path]
    }

    private func pruneDerived() {
        bigFiles = bigFiles.filter { isAttached($0) }
        applyFilter()
        dupGroups = dupGroups.map { $0.filter { isAttached($0) } }.filter { $0.count > 1 }
        projectJunk = projectJunk.filter { isAttached($0.node) }
        languageJunk = languageJunk?.filter { isAttached($0) }
        if let i = cleanupPath.firstIndex(where: { !isAttached($0) }) { cleanupPath = Array(cleanupPath.prefix(i)) }
    }

    func submitSearch() {
        appliedSearch = searchText.trimmingCharacters(in: .whitespaces)
        applyFilter()
    }

    private func applyFilter() {
        let cutoff: Int64 = filterAge == .any ? Int64.max
            : Int64(Date().timeIntervalSince1970) - Int64(filterAge.rawValue) * 86_400
        var source = bigFiles
        if !appliedSearch.isEmpty, let root = root {
            // Пошук за назвою йде по всьому дереву: і папки, і файли будь-якого розміру.
            source = []
            var stack = [root]
            while let n = stack.popLast() {
                for c in n.children where !c.isAggregate {
                    if c.name.range(of: appliedSearch, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                        if !c.isDir { c.kind = FileKind.of(c.name) }
                        source.append(c)
                    }
                    if c.isDir { stack.append(c) }
                }
            }
            source.sort { $0.size > $1.size }
        }
        var list: [Node] = []
        var total: Int64 = 0
        for n in source {
            if let k = filterKind, n.isDir || n.kind != k { continue }
            if filterAge != .any && (n.isDir || n.time == 0 || n.time > cutoff) { continue }
            total += n.size
            list.append(n)
        }
        switch sortMode {
        case .size: break
        case .newest: list.sort { $0.time > $1.time }
        case .oldest: list.sort { ($0.time == 0 ? Int64.max : $0.time) < ($1.time == 0 ? Int64.max : $1.time) }
        case .name: list.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
        shownCount = list.count
        shownTotal = total
        shownFiles = Array(list.prefix(500))
    }

    /// Замінює рядок «Дрібні файли» на окремі файли, щоб їх можна було переглядати й видаляти.
    func expand(_ agg: Node) {
        guard agg.isAggregate, let parent = agg.parent else { return }
        let existing = Set(parent.children.filter { !$0.isAggregate && !$0.isDir }.map { $0.name })
        let files = DiskScanner.looseFiles(in: parent.path, excluding: existing)
        guard !files.isEmpty else { return }
        for f in files { f.parent = parent }
        parent.children.removeAll { $0 === agg }
        agg.parent = nil
        parent.children.append(contentsOf: files)
        parent.children.sort { $0.size > $1.size }
        hoverNode = nil
        rebuild()
        version += 1
    }

    // MARK: Дублікати

    var dupWasted: Int64 {
        dupGroups.reduce(0) { $0 + ($1.first?.size ?? 0) * Int64($1.count - 1) }
    }

    func findDuplicates() {
        guard dupPhase != .running else { return }
        let mode = dupMode
        var candidates: [[(Node, String)]] = []
        var images: [(Node, String)] = []
        if mode == .exact {
            var bySize: [Int64: [Node]] = [:]
            for n in bigFiles { bySize[n.size, default: []].append(n) }
            candidates = bySize.values.filter { $0.count > 1 }.map { $0.map { ($0, $0.path) } }
        } else {
            // Медіатеку «Фото» та вміст програм не чіпаємо: там файли не можна видаляти вручну.
            images = bigFiles.filter { $0.kind == (mode == .videos ? .video : .image) }.map { ($0, $0.path) }
                .filter { !$0.1.contains(".photoslibrary/") && !$0.1.contains(".app/") }
        }
        let flag = CancelFlag()
        dupCancel = flag
        dupPhase = .running
        dupProgress = "Підготовка…"
        dupGroups = []
        DispatchQueue.global(qos: .userInitiated).async {
            let report: (String) -> Void = { text in
                DispatchQueue.main.async { if self.dupCancel === flag { self.dupProgress = text } }
            }
            let groups: [[Node]]
            switch mode {
            case .exact: groups = DuplicateFinder.find(candidates, cancel: flag, progress: report)
            case .similar: groups = SimilarFinder.find(images, cancel: flag, progress: report)
            case .videos: groups = SimilarFinder.findVideos(images, cancel: flag, progress: report)
            }
            DispatchQueue.main.async {
                guard self.dupCancel === flag else { return }
                self.dupCancel = nil
                self.dupGroups = flag.cancelled ? [] : groups.map { $0.filter { self.isAttached($0) } }.filter { $0.count > 1 }
                self.dupPhase = flag.cancelled ? .idle : .done
            }
        }
    }

    func cancelDuplicates() { dupCancel?.cancel() }

    /// Позначає всі копії в групі, крім першої.
    func markCopies(_ group: [Node]) {
        for n in group.dropFirst() { mark(n) }
    }

    func markAllCopies() {
        mark(all: dupGroups.flatMap { $0.dropFirst() })
    }

    // MARK: Мовні файли програм

    /// Шукає в /Applications переклади мовами, яких немає серед мов системи.
    func findLanguageJunk() {
        guard let apps = node(at: "/Applications") else { languageJunk = []; return }
        var keep: Set<String> = ["en", "base", "english"]
        for l in Locale.preferredLanguages { keep.insert(String(l.prefix(2)).lowercased()) }
        var found: [Node] = []
        func collect(_ n: Node) {
            for c in n.children where c.isDir {
                if c.name.hasSuffix(".lproj") {
                    let code = c.name.dropLast(6).lowercased()
                    if !keep.contains(code) && !keep.contains(String(code.prefix(2))) && c.size > 0 { found.append(c) }
                } else { collect(c) }
            }
        }
        func visitApp(_ app: Node) {
            // Програми Apple та з App Store не чіпаємо: зміна їхнього вмісту ламає підпис.
            if app.children.contains(where: { $0.name == "Contents" && $0.children.contains { $0.name == "_MASReceipt" } }) { return }
            if let b = Bundle(path: app.path)?.bundleIdentifier, b.hasPrefix("com.apple.") { return }
            collect(app)
        }
        for c in apps.children where c.isDir {
            if c.name.hasSuffix(".app") { visitApp(c) } else {
                for d in c.children where d.isDir && d.name.hasSuffix(".app") { visitApp(d) }
            }
        }
        languageJunk = found
    }

    // MARK: Кошик і перегляд

    func emptyTrash() {
        guard busyText == nil else { return }
        busyText = "Спорожнення Кошика…"
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", "tell application \"Finder\" to empty trash"]
            let err = Pipe()
            p.standardError = err
            p.standardOutput = Pipe()
            var message: String?
            do {
                try p.run()
                let data = err.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                if p.terminationStatus != 0 {
                    let text = String(data: data, encoding: .utf8) ?? ""
                    // -1728: Кошик уже порожній — це не помилка.
                    if !text.contains("-1728") { message = text.trimmingCharacters(in: .whitespacesAndNewlines) }
                }
            } catch { message = error.localizedDescription }
            DispatchQueue.main.async {
                self.busyText = nil
                if let m = message {
                    self.errorMessage = "Не вдалося спорожнити Кошик. Дозвольте DiskLens керувати Finder у Системних параметрах → Приватність і безпека → Автоматизація.\n\n\(m)"
                    return
                }
                if let trash = self.node(at: NSHomeDirectory() + "/.Trash") {
                    for c in trash.children { self.detach(c) }
                    self.basket.removeAll { !self.isAttached($0) }
                    self.basketSet = Set(self.basket.map { ObjectIdentifier($0) })
                    self.pruneDerived()
                    if let f = self.focus, !self.isAttached(f) { self.focus = trash }
                    self.rebuild()
                    self.version += 1
                }
                self.notice = "Кошик спорожнено."
                self.lastTrashed = []; self.canUndo = false
                self.space.refresh()
            }
        }
    }

    /// Прибирає з дерева об'єкт, який видалили поза основним списком.
    func forget(path: String) {
        guard let n = node(at: path), n.parent != nil else { return }
        detach(n)
        basket.removeAll { !isAttached($0) }
        basketSet = Set(basket.map { ObjectIdentifier($0) })
        pruneDerived()
        if let f = focus, !isAttached(f) { focus = root }
        hoverNode = nil; menuTarget = nil
        rebuild()
        version += 1
    }

    func quickLook(_ node: Node) {
        guard !node.isAggregate else { return }
        QuickLook.shared.show(URL(fileURLWithPath: node.path))
    }

    // MARK: Системні дії

    func reveal(_ node: Node) {
        let url = URL(fileURLWithPath: node.path)
        if node.isAggregate { NSWorkspace.shared.open(url) } else {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Сканувати"
        if panel.runModal() == .OK, let url = panel.url { startScan(url.path) }
    }

    var volumeInfo: (total: Int64, free: Int64)? {
        let url = URL(fileURLWithPath: "/")
        guard let v = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
              let t = v.volumeTotalCapacity, let f = v.volumeAvailableCapacityForImportantUsage else { return nil }
        return (Int64(t), f)
    }
}
