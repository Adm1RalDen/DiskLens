import Foundation

final class ScanProgress {
    private let lock = NSLock()
    private var files = 0
    private var bytes: Int64 = 0
    private var path = ""
    private var unreadable = 0
    private var cancelledFlag = false

    func add(files f: Int, bytes b: Int64, path p: String) {
        lock.lock(); files += f; bytes += b; path = p; lock.unlock()
    }
    func addUnreadable() { lock.lock(); unreadable += 1; lock.unlock() }
    func cancel() { lock.lock(); cancelledFlag = true; lock.unlock() }
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelledFlag }
    func snapshot() -> (files: Int, bytes: Int64, path: String, unreadable: Int) {
        lock.lock(); defer { lock.unlock() }
        return (files, bytes, path, unreadable)
    }
}

final class DiskScanner {
    /// Файли, менші за цей поріг, не зберігаються окремо, а зводяться в один рядок на папку.
    static let fileThreshold: Int64 = 100_000
    private static let dataless: UInt32 = 0x4000_0000 // SF_DATALESS: вміст лише в iCloud

    let rootPath: String
    let progress = ScanProgress()
    private var rootDev: dev_t = 0
    private var dataDev: dev_t = -1
    private var seenInodes = Set<UInt64>()
    private let inodeLock = NSLock()

    init(rootPath: String) { self.rootPath = rootPath }

    private var rootTime: Int64 = 0

    /// Запам'ятовує том кореня; потрібно перед скануванням і перед частковим оновленням.
    @discardableResult
    func prepare() -> Bool {
        var st = stat()
        guard stat(rootPath, &st) == 0 else { return false }
        rootDev = st.st_dev
        rootTime = Int64(st.st_mtimespec.tv_sec)
        if rootPath == "/" {
            var s2 = stat()
            if stat("/System/Volumes/Data", &s2) == 0 { dataDev = s2.st_dev }
        }
        return true
    }

    func scan() -> Node? {
        guard prepare() else { return nil }
        let root = Node(name: rootPath, isDir: true)
        root.time = rootTime
        scanDir(root, path: rootPath, depth: 0)
        return progress.cancelled ? nil : root
    }

    func shouldSkipDir(_ path: String, name: String, parent: String, dev: dev_t) -> Bool {
        shouldSkip(path, name: name, parent: parent, dev: dev)
    }

    /// Повне сканування піддерева (без паралельності) для папки, якої ще не було в дереві.
    func scanSubtree(_ node: Node, path: String) { scanDir(node, path: path, depth: 3) }

    private func shouldSkip(_ path: String, name: String, parent: String, dev: dev_t) -> Bool {
        if rootPath == "/" {
            if path == "/Volumes" || path == "/dev" || path == "/.vol" { return true }
            // Том Data вже видно через / (firmlinks); лишаємо тільки VM і Preboot.
            if parent == "/System/Volumes" { return !(name == "VM" || name == "Preboot") }
            if dev == rootDev || dev == dataDev { return false }
            return !path.hasPrefix("/System/Volumes/")
        }
        return dev != rootDev
    }

    private var seenClones = Set<UInt64>()

    private func firstClone(_ id: UInt64) -> Bool {
        inodeLock.lock(); defer { inodeLock.unlock() }
        return seenClones.insert(id).inserted
    }

    /// Якщо файл може ділити блоки з клонами, повертає номер «родини» клонів і розмір, що належить лише йому.
    private func cloneInfo(_ dirfd: Int32, _ name: UnsafePointer<CChar>) -> (id: UInt64, privateSize: Int64)? {
        var al = attrlist()
        al.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        al.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
        al.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE | ATTR_CMNEXT_CLONEID | ATTR_CMNEXT_EXT_FLAGS)
        var raw = [UInt8](repeating: 0, count: 64)
        guard getattrlistat(dirfd, name, &al, &raw, raw.count, UInt(FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW)) == 0 else { return nil }
        return raw.withUnsafeBytes { p -> (UInt64, Int64)? in
            // 4 байти довжини, 20 байтів «що повернуто», далі три поля по 8 байтів.
            guard p.load(as: UInt32.self) >= 48, p.load(fromByteOffset: 20, as: UInt32.self) & 0x308 == 0x308 else { return nil }
            let ext = p.loadUnaligned(fromByteOffset: 40, as: UInt64.self)
            guard ext & 1 != 0 else { return nil }
            return (p.loadUnaligned(fromByteOffset: 32, as: UInt64.self), p.loadUnaligned(fromByteOffset: 24, as: Int64.self))
        }
    }

    private func firstSeen(_ inode: UInt64) -> Bool {
        inodeLock.lock(); defer { inodeLock.unlock() }
        return seenInodes.insert(inode).inserted
    }

    private func scanDir(_ node: Node, path: String, depth: Int) {
        if progress.cancelled { return }
        guard let dir = opendir(path) else {
            node.unreadable = true
            progress.addUnreadable()
            return
        }
        let fd = dirfd(dir)
        var subdirs: [(Node, String)] = []
        var children: [Node] = []
        var total: Int64 = 0
        var count = 0
        var smallSize: Int64 = 0
        var smallCount = 0

        while let ent = readdir(dir) {
            let namePtr = UnsafeRawPointer(ent).advanced(by: MemoryLayout<dirent>.offset(of: \dirent.d_name)!)
                .assumingMemoryBound(to: CChar.self)
            if namePtr[0] == 46 && (namePtr[1] == 0 || (namePtr[1] == 46 && namePtr[2] == 0)) { continue }
            var st = stat()
            if fstatat(fd, namePtr, &st, AT_SYMLINK_NOFOLLOW) != 0 { continue }
            let type = st.st_mode & S_IFMT
            if type == S_IFDIR {
                let name = String(cString: namePtr)
                let childPath = path == "/" ? "/" + name : path + "/" + name
                if shouldSkip(childPath, name: name, parent: path, dev: st.st_dev) { continue }
                let n = Node(name: name, isDir: true)
                n.parent = node
                n.time = Int64(st.st_mtimespec.tv_sec)
                children.append(n)
                // Папки, що існують лише в iCloud, не відкриваємо, щоб не спричинити завантаження.
                if st.st_flags & DiskScanner.dataless == 0 { subdirs.append((n, childPath)) }
            } else {
                var sz = Int64(st.st_blocks) * 512
                if type == S_IFREG && st.st_nlink > 1 && !firstSeen(UInt64(st.st_ino)) { sz = 0 }
                // Копії-клони APFS ділять одні й ті самі блоки: повний розмір рахуємо лише для першої.
                else if type == S_IFREG && sz >= 1_000_000, let c = cloneInfo(fd, namePtr), !firstClone(c.id) { sz = c.privateSize }
                total += sz
                count += 1
                if sz >= DiskScanner.fileThreshold {
                    let n = Node(name: String(cString: namePtr), isDir: false)
                    n.parent = node
                    n.size = sz
                    n.fileCount = 1
                    n.time = Int64(max(st.st_atimespec.tv_sec, st.st_mtimespec.tv_sec))
                    children.append(n)
                } else {
                    smallSize += sz
                    smallCount += 1
                }
            }
        }
        closedir(dir)
        progress.add(files: count, bytes: total, path: path)

        if depth < 3 && subdirs.count > 1 {
            DispatchQueue.concurrentPerform(iterations: subdirs.count) { i in
                self.scanDir(subdirs[i].0, path: subdirs[i].1, depth: depth + 1)
            }
        } else {
            for (n, p) in subdirs { scanDir(n, path: p, depth: depth + 1) }
        }
        for (n, _) in subdirs {
            total += n.size
            count += n.fileCount
        }
        if smallCount > 0 && smallSize > 0 {
            let agg = Node(name: "Дрібні файли (\(smallCount))", isDir: false, isAggregate: true)
            agg.parent = node
            agg.size = smallSize
            agg.fileCount = smallCount
            children.append(agg)
        }
        children.sort { $0.size > $1.size }
        node.children = children
        node.size = total
        node.fileCount = count
    }

    /// Усі окремі файли від 1 МБ, від найбільшого; заодно визначає тип кожного.
    static func bigFiles(_ root: Node) -> [Node] {
        var all: [Node] = []
        var stack = [root]
        while let n = stack.popLast() {
            for c in n.children {
                if c.isDir { stack.append(c) } else if !c.isAggregate && c.size >= 1_000_000 {
                    c.kind = FileKind.of(c.name)
                    all.append(c)
                }
            }
        }
        all.sort { $0.size > $1.size }
        return all
    }

    /// Файли безпосередньо в папці, яких ще немає серед вузлів (ті, що були згорнуті в «Дрібні файли»).
    static func looseFiles(in path: String, excluding: Set<String>) -> [Node] {
        guard let dir = opendir(path) else { return [] }
        defer { closedir(dir) }
        let fd = dirfd(dir)
        var out: [Node] = []
        while let ent = readdir(dir) {
            let namePtr = UnsafeRawPointer(ent).advanced(by: MemoryLayout<dirent>.offset(of: \dirent.d_name)!)
                .assumingMemoryBound(to: CChar.self)
            if namePtr[0] == 46 && (namePtr[1] == 0 || (namePtr[1] == 46 && namePtr[2] == 0)) { continue }
            var st = stat()
            if fstatat(fd, namePtr, &st, AT_SYMLINK_NOFOLLOW) != 0 { continue }
            if st.st_mode & S_IFMT == S_IFDIR { continue }
            let name = String(cString: namePtr)
            if excluding.contains(name) { continue }
            let n = Node(name: name, isDir: false)
            n.size = Int64(st.st_blocks) * 512
            n.fileCount = 1
            n.time = Int64(max(st.st_atimespec.tv_sec, st.st_mtimespec.tv_sec))
            n.kind = FileKind.of(name)
            out.append(n)
        }
        return out
    }
}

// MARK: Збереження дерева у файл (для сканування з правами адміністратора)

struct ProjectJunk: Identifiable {
    let node: Node
    let title: String
    /// Коли востаннє змінювали папку проєкту (секунди від 1970).
    let projectTime: Int64
    var id: ObjectIdentifier { ObjectIdentifier(node) }
}

extension DiskScanner {
    /// Формат: рядок на вузол у порядку обходу — глибина, прапорці, розмір, кількість файлів, час, назва.
    static func dump(_ root: Node, to path: String) -> Bool {
        guard FileManager.default.createFile(atPath: path, contents: nil),
              let fh = FileHandle(forWritingAtPath: path) else { return false }
        defer { try? fh.close() }
        var buffer = ""
        var stack: [(Node, Int)] = [(root, 0)]
        while let (n, depth) = stack.popLast() {
            let flags = (n.isDir ? 1 : 0) | (n.isAggregate ? 2 : 0) | (n.unreadable ? 4 : 0)
            let name = n.name.replacingOccurrences(of: "\n", with: " ")
            buffer += "\(depth)\t\(flags)\t\(n.size)\t\(n.fileCount)\t\(n.time)\t\(name)\n"
            if buffer.utf8.count > 1 << 20 {
                fh.write(buffer.data(using: .utf8)!)
                buffer = ""
            }
            for c in n.children.reversed() { stack.append((c, depth + 1)) }
        }
        fh.write(buffer.data(using: .utf8)!)
        chmod(path, 0o644)
        return true
    }

    static func load(_ path: String) -> (root: Node, unreadable: Int)? {
        guard let data = FileManager.default.contents(atPath: path),
              let text = String(data: data, encoding: .utf8) else { return nil }
        var stack: [Node] = []
        var root: Node?
        var unreadable = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let p = line.split(separator: "\t", maxSplits: 5, omittingEmptySubsequences: false)
            guard p.count == 6, let depth = Int(p[0]), let flags = Int(p[1]) else { continue }
            let n = Node(name: String(p[5]), isDir: flags & 1 != 0, isAggregate: flags & 2 != 0)
            n.size = Int64(p[2]) ?? 0
            n.fileCount = Int(p[3]) ?? 0
            n.time = Int64(p[4]) ?? 0
            if flags & 4 != 0 { n.unreadable = true; unreadable += 1 }
            if depth == 0 { root = n; stack = [n]; continue }
            guard depth <= stack.count else { continue }
            let parent = stack[depth - 1]
            n.parent = parent
            parent.children.append(n)
            if depth < stack.count { stack[depth] = n; stack.removeSubrange((depth + 1)...) } else { stack.append(n) }
        }
        return root.map { ($0, unreadable) }
    }

    /// Важкі службові папки проєктів, які відновлюються однією командою.
    static func projectJunk(_ root: Node) -> [ProjectJunk] {
        let titles = ["node_modules": "node_modules (npm install)", "Pods": "Pods (pod install)",
                      ".venv": "Python venv", "venv": "Python venv", ".gradle": "Кеш Gradle проєкту",
                      ".dart_tool": "Кеш Dart/Flutter", ".next": "Збірка Next.js"]
        var out: [ProjectJunk] = []
        var stack = [root]
        while let n = stack.popLast() {
            for c in n.children where c.isDir {
                if c.name.hasSuffix(".app") || c.name == "Library" || c.name == "Applications" || c.name == "System" { continue }
                if let title = titles[c.name] {
                    guard c.size >= 20_000_000 else { continue }
                    var st = stat()
                    let t = lstat(n.path, &st) == 0 ? Int64(st.st_mtimespec.tv_sec) : 0
                    out.append(ProjectJunk(node: c, title: title, projectTime: t))
                } else {
                    stack.append(c)
                }
            }
        }
        out.sort { $0.node.size > $1.node.size }
        return out
    }
}

// MARK: Часткове оновлення однієї папки

/// Новий вміст однієї папки, порахований у фоні; застосовується до дерева окремо.
struct DirPatch {
    let dir: Node
    let children: [Node]
    let time: Int64
    let fileUpdates: [(node: Node, size: Int64, time: Int64)]
}

extension DiskScanner {
    /// Перечитує одну папку. Наявні підпапки лишає як є (якщо не deep), нові сканує повністю.
    /// Дерево тільки читає, нічого в ньому не змінює. nil — папки вже немає або вона недоступна.
    func computePatch(for dir: Node, path: String, deep: Bool) -> DirPatch? {
        var dst = stat()
        guard lstat(path, &dst) == 0, dst.st_mode & S_IFMT == S_IFDIR, let d = opendir(path) else { return nil }
        defer { closedir(d) }
        let fd = dirfd(d)
        var existing: [String: Node] = [:]
        for c in dir.children where !c.isAggregate { existing[c.name] = c }
        var children: [Node] = []
        var updates: [(node: Node, size: Int64, time: Int64)] = []
        var smallSize: Int64 = 0
        var smallCount = 0
        while let ent = readdir(d) {
            let namePtr = UnsafeRawPointer(ent).advanced(by: MemoryLayout<dirent>.offset(of: \dirent.d_name)!)
                .assumingMemoryBound(to: CChar.self)
            if namePtr[0] == 46 && (namePtr[1] == 0 || (namePtr[1] == 46 && namePtr[2] == 0)) { continue }
            var st = stat()
            if fstatat(fd, namePtr, &st, AT_SYMLINK_NOFOLLOW) != 0 { continue }
            let name = String(cString: namePtr)
            let childPath = path == "/" ? "/" + name : path + "/" + name
            if st.st_mode & S_IFMT == S_IFDIR {
                if shouldSkipDir(childPath, name: name, parent: path, dev: st.st_dev) { continue }
                if !deep, let e = existing[name], e.isDir { children.append(e); continue }
                let n = Node(name: name, isDir: true)
                n.time = Int64(st.st_mtimespec.tv_sec)
                if st.st_flags & 0x4000_0000 == 0 { scanSubtree(n, path: childPath) }
                children.append(n)
            } else {
                let sz = Int64(st.st_blocks) * 512
                let t = Int64(max(st.st_atimespec.tv_sec, st.st_mtimespec.tv_sec))
                if sz >= DiskScanner.fileThreshold {
                    if let e = existing[name], !e.isDir {
                        updates.append((e, sz, t))
                        children.append(e)
                    } else {
                        let n = Node(name: name, isDir: false)
                        n.size = sz; n.fileCount = 1; n.time = t
                        children.append(n)
                    }
                } else {
                    smallSize += sz
                    smallCount += 1
                }
            }
        }
        if smallCount > 0 && smallSize > 0 {
            let agg = Node(name: "Дрібні файли (\(smallCount))", isDir: false, isAggregate: true)
            agg.size = smallSize
            agg.fileCount = smallCount
            children.append(agg)
        }
        return DirPatch(dir: dir, children: children, time: Int64(dst.st_mtimespec.tv_sec), fileUpdates: updates)
    }
}
