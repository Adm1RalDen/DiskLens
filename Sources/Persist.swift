import AppKit
import CoreServices

enum AppDirs {
    static let support: URL = {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DiskLens")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
}

// MARK: Збережене сканування

struct SavedScanMeta: Codable {
    var root: String
    var date: Double
    /// Номер події файлової системи на початок сканування: усе, що змінилось пізніше, можна дочитати.
    var eventID: UInt64
    var unreadable: Int
    var admin: Bool
}

enum SavedScan {
    static var treePath: String { AppDirs.support.appendingPathComponent("last.tree").path }
    static var metaURL: URL { AppDirs.support.appendingPathComponent("last.json") }

    static func save(root: Node, meta: SavedScanMeta) {
        guard DiskScanner.dump(root, to: treePath), let data = try? JSONEncoder().encode(meta) else { return }
        try? data.write(to: metaURL)
    }

    static func loadMeta() -> SavedScanMeta? {
        guard FileManager.default.fileExists(atPath: treePath), let data = try? Data(contentsOf: metaURL) else { return nil }
        return try? JSONDecoder().decode(SavedScanMeta.self, from: data)
    }

    static func clear() {
        try? FileManager.default.removeItem(atPath: treePath)
        try? FileManager.default.removeItem(at: metaURL)
    }
}

// MARK: Які папки змінились від певного моменту (журнал FSEvents)

private final class FeedBox {
    var dirs: [String: Bool] = [:]
    var failed = false
    let done = DispatchSemaphore(value: 0)
}

enum ChangeFeed {
    /// Повертає папки, в яких щось змінилось після події `since`. Значення true означає,
    /// що треба перечитати й усі вкладені папки. nil — журнал неповний, потрібне повне сканування.
    static func changedDirs(root: String, since: UInt64, timeout: TimeInterval = 90) -> [String: Bool]? {
        let box = FeedBox()
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(box).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info = info else { return }
            let box = Unmanaged<FeedBox>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self)
            for i in 0..<count {
                let f = Int(flags[i])
                if f & kFSEventStreamEventFlagHistoryDone != 0 { box.done.signal(); continue }
                if f & (kFSEventStreamEventFlagEventIdsWrapped | kFSEventStreamEventFlagRootChanged) != 0 { box.failed = true }
                guard var p = list[i] as? String else { continue }
                if p.hasPrefix("/System/Volumes/Data/") { p = String(p.dropFirst("/System/Volumes/Data".count)) }
                while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
                let deep = f & (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
                                | kFSEventStreamEventFlagKernelDropped) != 0
                box.dirs[p] = (box.dirs[p] ?? false) || deep
            }
        }
        guard let stream = FSEventStreamCreate(nil, callback, &context, [root] as CFArray, since, 0.05,
                                               UInt32(kFSEventStreamCreateFlagUseCFTypes)) else { return nil }
        let queue = DispatchQueue(label: "disklens.fsevents")
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
        let finished = box.done.wait(timeout: .now() + timeout) == .success
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        queue.sync {}
        guard finished, !box.failed, box.dirs[root] != true else { return nil }
        return box.dirs
    }
}

// MARK: Журнал видалень

struct DeletionEntry: Codable, Identifiable {
    var id = UUID()
    var date: Double
    var path: String
    var size: Int64
    var permanent: Bool
    /// Де об'єкт лежить у Кошику (якщо його туди перемістили).
    var trashPath: String?
    var restored = false
}

final class DeletionLog: ObservableObject {
    static let shared = DeletionLog()
    @Published private(set) var entries: [DeletionEntry] = []
    private let url = AppDirs.support.appendingPathComponent("deletions.json")

    private init() {
        if let data = try? Data(contentsOf: url), let list = try? JSONDecoder().decode([DeletionEntry].self, from: data) {
            entries = list
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(Array(entries.prefix(3000))) { try? data.write(to: url) }
    }

    /// Викликати з головного потоку.
    func add(_ items: [(path: String, size: Int64, permanent: Bool, trashPath: String?)]) {
        guard !items.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        entries.insert(contentsOf: items.map {
            DeletionEntry(date: now, path: $0.path, size: $0.size, permanent: $0.permanent, trashPath: $0.trashPath)
        }, at: 0)
        save()
    }

    var totalFreed: Int64 { entries.filter { !$0.restored }.reduce(0) { $0 + $1.size } }

    func canRestore(_ e: DeletionEntry) -> Bool {
        guard !e.restored, !e.permanent, let t = e.trashPath else { return false }
        return FileManager.default.fileExists(atPath: t) && !FileManager.default.fileExists(atPath: e.path)
    }

    func restore(_ e: DeletionEntry) -> Bool {
        guard canRestore(e), let t = e.trashPath else { return false }
        do { try FileManager.default.moveItem(atPath: t, toPath: e.path) } catch { return false }
        if let i = entries.firstIndex(where: { $0.id == e.id }) { entries[i].restored = true }
        save()
        return true
    }

    func clear() { entries = []; save() }
}

// MARK: Винятки: що ніколи не пропонувати й не видаляти

final class Exclusions: ObservableObject {
    static let shared = Exclusions()
    @Published private(set) var paths: [String]
    private var set: Set<String>

    private init() {
        let saved = (UserDefaults.standard.stringArray(forKey: "exclusions") ?? []).sorted()
        paths = saved
        set = Set(saved)
    }

    /// Чи лежить шлях у винятках (сам або всередині виключеної папки).
    func contains(_ path: String) -> Bool {
        if set.isEmpty { return false }
        if set.contains(path) { return true }
        for p in paths where path.hasPrefix(p + "/") { return true }
        return false
    }

    func isListed(_ path: String) -> Bool { set.contains(path) }

    func add(_ path: String) {
        guard !set.contains(path) else { return }
        set.insert(path)
        commit()
    }

    func remove(_ path: String) {
        set.remove(path)
        commit()
    }

    private func commit() {
        paths = set.sorted()
        UserDefaults.standard.set(paths, forKey: "exclusions")
    }
}
