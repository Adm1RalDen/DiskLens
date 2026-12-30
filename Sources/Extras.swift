import AppKit
import CryptoKit
import Quartz

final class CancelFlag {
    private let lock = NSLock()
    private var flag = false
    func cancel() { lock.lock(); flag = true; lock.unlock() }
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return flag }
}

/// Шукає файли з однаковим вмістом: розмір → хеш трьох фрагментів → повний SHA-256.
enum DuplicateFinder {
    static func find(_ candidates: [[(Node, String)]], cancel: CancelFlag,
                     progress: @escaping (String) -> Void) -> [[Node]] {
        // 1. Точний розмір у байтах.
        var stage1: [[(Node, String)]] = []
        for group in candidates {
            var byLen: [Int64: [(Node, String)]] = [:]
            for item in group {
                var st = stat()
                if lstat(item.1, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size > 0 {
                    byLen[Int64(st.st_size), default: []].append(item)
                }
            }
            stage1.append(contentsOf: byLen.values.filter { $0.count > 1 })
        }
        // 2. Швидкий хеш початку, середини й кінця.
        var stage2: [[(Node, String)]] = []
        var done = 0
        let total1 = stage1.reduce(0) { $0 + $1.count }
        for group in stage1 {
            var byHash: [String: [(Node, String)]] = [:]
            for item in group {
                if cancel.cancelled { return [] }
                done += 1
                if done % 50 == 0 { progress("Швидка перевірка: \(done) з \(total1)") }
                if let h = hash(item.1, full: false, cancel: cancel) { byHash[h, default: []].append(item) }
            }
            stage2.append(contentsOf: byHash.values.filter { $0.count > 1 })
        }
        // 3. Повний хеш, щоб збіг був гарантований.
        var result: [[Node]] = []
        let totalBytes = stage2.reduce(Int64(0)) { $0 + $1.reduce(Int64(0)) { $0 + $1.0.size } }
        var doneBytes: Int64 = 0
        for group in stage2 {
            var byHash: [String: [(Node, String)]] = [:]
            for item in group {
                if cancel.cancelled { return [] }
                progress("Порівняння вмісту: \(fmt(doneBytes)) з \(fmt(totalBytes))")
                if let h = hash(item.1, full: true, cancel: cancel) { byHash[h, default: []].append(item) }
                doneBytes += item.0.size
            }
            for g in byHash.values where g.count > 1 {
                result.append(g.sorted { $0.1 < $1.1 }.map { $0.0 })
            }
        }
        result.sort { ($0[0].size * Int64($0.count - 1)) > ($1[0].size * Int64($1.count - 1)) }
        return result
    }

    private static func hash(_ path: String, full: Bool, cancel: CancelFlag) -> String? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        var sha = SHA256()
        do {
            if full {
                while true {
                    if cancel.cancelled { return nil }
                    let n: Int = try autoreleasepool {
                        let d = try fh.read(upToCount: 4 << 20) ?? Data()
                        sha.update(data: d)
                        return d.count
                    }
                    if n == 0 { break }
                }
            } else {
                let len = try fh.seekToEnd()
                let chunk: UInt64 = 64 << 10
                for off in [0, len / 2, len > chunk ? len - chunk : 0] {
                    try fh.seek(toOffset: off)
                    sha.update(data: try fh.read(upToCount: Int(chunk)) ?? Data())
                }
            }
        } catch { return nil }
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Стандартне вікно попереднього перегляду macOS для одного файлу.
final class QuickLook: NSObject, QLPreviewPanelDataSource {
    static let shared = QuickLook()
    private var url: URL?

    func show(_ url: URL) {
        self.url = url
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { url == nil ? 0 : 1 }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        url as NSURL?
    }
}
