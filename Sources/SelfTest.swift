import Foundation
import CoreServices

/// Перевірка логіки без інтерфейсу: DiskLens --selftest. Працює лише у власній тимчасовій папці.
enum SelfTest {
    static func run() -> Bool {
        let fm = FileManager.default
        let base = NSTemporaryDirectory() + "disklens-selftest-\(UUID().uuidString)"
        defer { _ = AppState.makeWritable(base); try? fm.removeItem(atPath: base) }
        var failed = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print((ok ? "PASS  " : "FAIL  ") + name + (detail.isEmpty ? "" : "  [\(detail)]"))
            if !ok { failed += 1 }
        }
        func write(_ rel: String, _ bytes: Int) {
            let p = base + "/" + rel
            try? fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            fm.createFile(atPath: p, contents: Data(count: bytes).map { _ in UInt8.random(in: 0...255) }.withUnsafeBytes { Data($0) })
        }
        func scan(_ rel: String = "") -> Node? { DiskScanner(rootPath: rel.isEmpty ? base : base + "/" + rel).scan() }
        func count(_ n: Node) -> Int { 1 + n.children.reduce(0) { $0 + count($1) } }

        // 1. Сканування, збереження у файл і читання назад.
        write("tree/a/big.bin", 3_000_000); write("tree/a/b/mid.bin", 400_000); write("tree/small.txt", 2_000)
        guard let t = scan("tree") else { check("сканування", false); return false }
        check("сканування бачить файли", t.fileCount == 3 && t.size > 3_300_000, "\(t.fileCount) файлів, \(t.size) байтів")
        let dumpFile = base + "/dump.tree"
        check("збереження дерева", DiskScanner.dump(t, to: dumpFile))
        if let l = DiskScanner.load(dumpFile) {
            check("читання дерева", l.root.size == t.size && l.root.fileCount == t.fileCount && count(l.root) == count(t),
                  "\(count(l.root)) вузлів")
        } else { check("читання дерева", false) }

        // 2. Часткове оновлення папки.
        write("tree/a/new/fresh.bin", 900_000)
        try? fm.removeItem(atPath: base + "/tree/a/big.bin")
        let sc = DiskScanner(rootPath: base + "/tree"); sc.prepare()
        if let a = t.children.first(where: { $0.name == "a" }), let p = sc.computePatch(for: a, path: base + "/tree/a", deep: false) {
            let names = Set(p.children.map { $0.name })
            check("оновлення: новий і видалений файл", names.contains("new") && !names.contains("big.bin") && names.contains("b"),
                  names.sorted().joined(separator: ","))
            let kept = p.children.first { $0.name == "b" }
            check("оновлення: наявна підпапка не пересканована", kept === a.children.first { $0.name == "b" })
        } else { check("оновлення папки", false) }

        // 3. Журнал змін файлової системи.
        let watch = base + "/watch"
        try? fm.createDirectory(atPath: watch + "/sub", withIntermediateDirectories: true)
        Thread.sleep(forTimeInterval: 1.0)
        let since = FSEventsGetCurrentEventId()
        write("watch/sub/x.bin", 10_000)
        Thread.sleep(forTimeInterval: 2.0)
        let real = (try? fm.destinationOfSymbolicLink(atPath: "/tmp")) != nil ? URL(fileURLWithPath: watch).resolvingSymlinksInPath().path : watch
        if let dirs = ChangeFeed.changedDirs(root: real, since: since, timeout: 20) {
            check("журнал змін бачить змінену папку", dirs.keys.contains { $0.hasSuffix("/watch/sub") }, "\(dirs.count) папок")
        } else { check("журнал змін відповів", false) }

        // 4. Порівняння сканувань («Зміни»).
        write("hist/grow/a.bin", 1_000_000)
        if let h1 = scan("hist") {
            _ = History.compareAndSave(root: h1, minAge: 0)
            write("hist/grow/b.bin", 60_000_000)
            Thread.sleep(forTimeInterval: 0.05)
            if let h2 = scan("hist") {
                let r = History.compareAndSave(root: h2, minAge: 0)
                check("зміни: знайдено папку, що виросла", r.changes.contains { $0.path.hasSuffix("/hist/grow") && $0.delta > 50_000_000 },
                      r.changes.map { ($0.path as NSString).lastPathComponent + " \($0.delta)" }.joined(separator: ", "))
            }
        }
        let histDir = AppDirs.support.appendingPathComponent("history")
        for d in (try? fm.contentsOfDirectory(atPath: histDir.path)) ?? [] where d.contains("disklens-selftest") {
            try? fm.removeItem(at: histDir.appendingPathComponent(d))
        }

        // 5. Автоочищення на несправжній домашній папці.
        let home = base + "/home"
        write("home/Library/Caches/com.vendor.app/c.bin", 500_000)
        write("home/Library/Caches/com.apple.Safari/keep.bin", 500_000)
        write("home/Library/Logs/app/l.log", 200_000)
        write("home/Downloads/old.zip", 300_000); write("home/Downloads/new.zip", 300_000)
        let old = Date().addingTimeInterval(-100 * 86_400)
        try? fm.setAttributes([.modificationDate: old, .creationDate: old], ofItemAtPath: home + "/Downloads/old.zip")
        var times = [timeval(tv_sec: Int(old.timeIntervalSince1970), tv_usec: 0), timeval(tv_sec: Int(old.timeIntervalSince1970), tv_usec: 0)]
        utimes(home + "/Downloads/old.zip", &times)
        let freed = AutoCleaner.clean(home: home, caches: true, logs: true, downloadsDays: 30, trashDownloads: false, log: false)
        check("автоочищення: кеш програми видалено", !fm.fileExists(atPath: home + "/Library/Caches/com.vendor.app"))
        check("автоочищення: кеш Apple не зачеплено", fm.fileExists(atPath: home + "/Library/Caches/com.apple.Safari/keep.bin"))
        check("автоочищення: журнали видалено", !fm.fileExists(atPath: home + "/Library/Logs/app"))
        check("автоочищення: нове завантаження лишилось", fm.fileExists(atPath: home + "/Downloads/new.zip"), "звільнено \(freed)")
        // Дата додавання в папку завжди свіжа для щойно створеного файлу, тому старий файл тут теж лишається.
        check("автоочищення: файл, щойно доданий у папку, не чіпається", fm.fileExists(atPath: home + "/Downloads/old.zip"))

        // 6. Папки «лише для читання».
        write("ro/mod/sub/f.bin", 10_000)
        chmod(base + "/ro/mod/sub", 0o555); chmod(base + "/ro/mod", 0o555)
        check("лише для читання: спершу не видаляється", (try? fm.removeItem(atPath: base + "/ro/mod")) == nil)
        check("лише для читання: право запису повернуто", AppState.makeWritable(base + "/ro/mod"))
        check("лише для читання: тепер видаляється", (try? fm.removeItem(atPath: base + "/ro/mod")) != nil)

        // 7. Процес, що працює в папці проєкту.
        write("proj/node_modules/x.js", 100)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["30"]
        p.currentDirectoryURL = URL(fileURLWithPath: base + "/proj")
        try? p.run()
        Thread.sleep(forTimeInterval: 0.5)
        let nm = URL(fileURLWithPath: base + "/proj/node_modules").resolvingSymlinksInPath().path
        let busy = AppState.processesUsing([nm])
        check("попередження: знайдено процес у папці проєкту", busy.contains { $0.pid == p.processIdentifier },
              busy.map { $0.name }.joined(separator: ","))
        p.terminate()

        // 8. Клони APFS не рахуються двічі.
        write("clone/a.bin", 4_000_000)
        let cp = Process()
        cp.executableURL = URL(fileURLWithPath: "/bin/cp")
        cp.arguments = ["-c", base + "/clone/a.bin", base + "/clone/b.bin"]
        try? cp.run(); cp.waitUntilExit()
        if let c = scan("clone") {
            check("клони: дві копії рахуються як одна", c.size < 6_000_000 && c.size >= 4_000_000, "\(c.size) байтів")
        }

        // 9. Формат часу.
        check("порівняння версій", Updater.isNewer("1.10", than: "1.9") && Updater.isNewer("1.2", than: "1.1.9")
              && !Updater.isNewer("1.2", than: "1.2") && !Updater.isNewer("1.1", than: "1.2"))
        check("формат тривалості", AppState.duration(5) == "5 с" && AppState.duration(130) == "2 хв 10 с")

        print(failed == 0 ? "\nУСЕ ГАРАЗД" : "\nПОМИЛОК: \(failed)")
        return failed == 0
    }
}
