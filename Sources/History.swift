import AppKit
import ImageIO

struct Change: Identifiable {
    let path: String
    let old: Int64
    let new: Int64
    var delta: Int64 { new - old }
    var id: String { path }
}

/// Зберігає розміри папок після кожного сканування і порівнює з попереднім.
enum History {
    private static let minSize: Int64 = 20_000_000
    private static let maxDepth = 6

    private static func folder(for root: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DiskLens/history")
        let key = root == "/" ? "_root" : root.replacingOccurrences(of: "/", with: "_")
        return base.appendingPathComponent(key)
    }

    static func snapshot(of root: Node) -> [String: Int64] {
        var out: [String: Int64] = [:]
        func walk(_ n: Node, _ path: String, _ depth: Int) {
            out[path] = n.size
            guard depth < maxDepth else { return }
            for c in n.children where c.isDir && c.size >= minSize {
                walk(c, path == "/" ? "/" + c.name : path + "/" + c.name, depth + 1)
            }
        }
        walk(root, root.name, 0)
        return out
    }

    /// Повертає зміни відносно останнього сканування, якому щонайменше пів години, і зберігає нове.
    static func compareAndSave(root: Node, minAge: Double = 1800) -> (changes: [Change], deltas: [String: Int64], since: Date?) {
        let fm = FileManager.default
        let dir = folder(for: root.name)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let now = Date()
        let current = snapshot(of: root)
        let files = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".json") }.sorted()

        var previous: [String: Int64]?
        var since: Date?
        for f in files.reversed() {
            guard let stamp = Double(f.dropLast(5)), now.timeIntervalSince1970 - stamp >= minAge,
                  let data = fm.contents(atPath: dir.appendingPathComponent(f).path),
                  let map = try? JSONDecoder().decode([String: Int64].self, from: data) else { continue }
            previous = map
            since = Date(timeIntervalSince1970: stamp)
            break
        }
        if let data = try? JSONEncoder().encode(current) {
            try? data.write(to: dir.appendingPathComponent(String(format: "%.3f", now.timeIntervalSince1970) + ".json"))
        }
        for old in files.dropLast(7) { try? fm.removeItem(at: dir.appendingPathComponent(old)) }

        guard let prev = previous else { return ([], [:], nil) }
        var deltas: [String: Int64] = [:]
        var all: [Change] = []
        for path in Set(prev.keys).union(current.keys) {
            let o = prev[path] ?? 0, n = current[path] ?? 0
            let d = n - o
            if abs(d) >= 10_000_000 { deltas[path] = d }
            if abs(d) >= 50_000_000 { all.append(Change(path: path, old: o, new: n)) }
        }
        all.sort { abs($0.delta) > abs($1.delta) }
        all = Array(all.prefix(400))
        // Лишаємо найглибшу папку, яка пояснює зміну, а не всіх її предків.
        let leaf = all.filter { c in
            !all.contains { d in
                d.path.hasPrefix(c.path == "/" ? "/" : c.path + "/") && d.path != c.path
                    && (d.delta > 0) == (c.delta > 0) && abs(d.delta) * 10 >= abs(c.delta) * 8
            }
        }
        return (leaf, deltas, since)
    }
}

/// Схожі зображення: порівняння за «відбитком» зменшеної картинки (dHash).
enum SimilarFinder {
    static func find(_ images: [(Node, String)], cancel: CancelFlag, progress: @escaping (String) -> Void) -> [[Node]] {
        var hashes: [(Node, String, UInt64)] = []
        for (i, item) in images.enumerated() {
            if cancel.cancelled { return [] }
            if i % 25 == 0 { progress("Аналіз зображень: \(i) з \(images.count)") }
            if let h = autoreleasepool(invoking: { dhash(item.1) }) { hashes.append((item.0, item.1, h)) }
        }
        var used = [Bool](repeating: false, count: hashes.count)
        var groups: [[Node]] = []
        for i in hashes.indices where !used[i] {
            if cancel.cancelled { return [] }
            var group = [hashes[i]]
            for j in (i + 1)..<hashes.count where !used[j] {
                if (hashes[i].2 ^ hashes[j].2).nonzeroBitCount <= 5 {
                    group.append(hashes[j])
                    used[j] = true
                }
            }
            if group.count > 1 {
                used[i] = true
                groups.append(group.sorted { $0.0.size > $1.0.size }.map { $0.0 })
            }
        }
        groups.sort { g1, g2 in
            g1.dropFirst().reduce(Int64(0)) { $0 + $1.size } > g2.dropFirst().reduce(Int64(0)) { $0 + $1.size }
        }
        return groups
    }

    static func dhash(_ path: String) -> UInt64? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceThumbnailMaxPixelSize: 64,
                                     kCGImageSourceCreateThumbnailWithTransform: true]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return dhash(image: thumb)
    }

    static func dhash(image thumb: CGImage) -> UInt64? {
        let w = 9, h = 8
        var pixels = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(thumb, in: CGRect(x: 0, y: 0, width: w, height: h))
        var hash: UInt64 = 0
        for y in 0..<h {
            for x in 0..<(w - 1) {
                hash <<= 1
                if pixels[y * w + x] > pixels[y * w + x + 1] { hash |= 1 }
            }
        }
        // Однотонні картинки (усе 0 або майже) дають хибні збіги.
        return hash.nonzeroBitCount < 4 || hash.nonzeroBitCount > 60 ? nil : hash
    }
}
