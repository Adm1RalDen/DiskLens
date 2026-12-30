import Foundation

/// Вузол дерева: папка, великий файл або агрегат дрібних файлів.
final class Node {
    let name: String
    let isDir: Bool
    let isAggregate: Bool
    weak var parent: Node?
    var size: Int64 = 0
    var fileCount: Int = 0
    var children: [Node] = []
    var unreadable = false
    /// Останнє використання чи зміна файлу (секунди від 1970); 0 — невідомо.
    var time: Int64 = 0
    var kind: FileKind = .other

    init(name: String, isDir: Bool, isAggregate: Bool = false) {
        self.name = name
        self.isDir = isDir
        self.isAggregate = isAggregate
    }

    /// Повний шлях. Для агрегату — шлях папки, в якій лежать дрібні файли.
    var path: String {
        guard let p = parent else { return name }
        let pp = p.path
        if isAggregate { return pp }
        return pp == "/" ? "/" + name : pp + "/" + name
    }

    var parentPath: String { parent?.path ?? "" }
}

enum FileKind: Int, CaseIterable, Identifiable {
    case other, video, audio, image, archive, diskImage, document
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .other: return "Інше"
        case .video: return "Відео"
        case .audio: return "Аудіо"
        case .image: return "Зображення"
        case .archive: return "Архіви та інсталятори"
        case .diskImage: return "Образи дисків"
        case .document: return "Документи"
        }
    }

    private static let map: [String: FileKind] = {
        var m: [String: FileKind] = [:]
        func add(_ k: FileKind, _ exts: String) { for e in exts.split(separator: " ") { m[String(e)] = k } }
        add(.video, "mp4 mov mkv avi m4v wmv webm flv mpg mpeg ts mts")
        add(.audio, "mp3 wav flac aac m4a ogg aiff aif alac")
        add(.image, "jpg jpeg png heic gif tiff tif raw cr2 cr3 nef arw dng psd bmp webp")
        add(.archive, "zip rar 7z tar gz tgz bz2 xz zst pkg xip jar ipa apk")
        add(.diskImage, "dmg iso img sparseimage vmdk vdi qcow2 vhd")
        add(.document, "pdf doc docx xls xlsx ppt pptx key pages numbers epub txt rtf csv")
        return m
    }()

    static func of(_ name: String) -> FileKind {
        guard let dot = name.lastIndex(of: ".") else { return .other }
        return map[name[name.index(after: dot)...].lowercased()] ?? .other
    }
}

enum AgeFilter: Int, CaseIterable, Identifiable {
    case any = 0, halfYear = 182, year = 365, twoYears = 730
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .any: return "Будь-який вік"
        case .halfYear: return "Не чіпали понад 6 міс."
        case .year: return "Не чіпали понад рік"
        case .twoYears: return "Не чіпали понад 2 роки"
        }
    }
}

private let monthFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "uk_UA")
    f.dateFormat = "LLL yyyy"
    return f
}()

func fmtMonth(_ time: Int64) -> String {
    time > 0 ? monthFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(time))) : ""
}

func fmt(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

/// Шляхи, які застосунок не дозволяє видаляти.
enum Protection {
    static func isProtected(_ path: String) -> Bool {
        let home = NSHomeDirectory()
        let exact: Set<String> = [
            "/", "/Applications", "/Library", "/Users", "/Users/Shared", "/private", "/private/var",
            "/private/tmp", "/opt", "/usr/local", "/Library/Application Support",
            home, home + "/Library", home + "/Desktop", home + "/Documents", home + "/Downloads",
            home + "/Pictures", home + "/Music", home + "/Movies", home + "/Public",
            home + "/Library/Application Support", home + "/Library/Caches",
            home + "/Library/Preferences", home + "/Library/Mobile Documents",
            home + "/Library/Containers", home + "/Library/Group Containers",
            home + "/Library/Developer", home + "/.Trash",
        ]
        if exact.contains(path) { return true }
        if path == "/usr/local" || path.hasPrefix("/usr/local/") { return false }
        let prefixes = ["/System", "/usr", "/bin", "/sbin", "/private/etc", "/private/var/db",
                        "/Library/Apple", "/dev"]
        for p in prefixes where path == p || path.hasPrefix(p + "/") { return true }
        return false
    }
}

extension Protection {
    /// Службові кеші та журнали самої macOS: система захищає їх і не дає видалити,
    /// тож «позначити все» їх пропускає.
    static func isSystemManaged(_ name: String, in folder: String) -> Bool {
        let lib = NSHomeDirectory() + "/Library/"
        guard folder == lib + "Caches" || folder == lib + "Logs" || folder == lib + "HTTPStorages"
                || folder == lib + "WebKit" else { return false }
        if name.hasPrefix("com.apple.") || name.hasPrefix("group.com.apple.") { return true }
        let known: Set<String> = ["CloudKit", "familycircled", "FamilyCircle", "GeoServices", "PassKit", "Apple",
                                  "askpermissiond", "ckkeyrolld", "storeassetd", "storedownloadd", "DiagnosticReports",
                                  "CrashReporter", "Metadata", "GameKit", "knowledge-agent", "chrome_crashpad_handler"]
        return known.contains(name)
    }
}

/// Відомі місця, де зазвичай накопичується непотріб.
struct Suggestion: Identifiable {
    let title: String
    let detail: String
    let relPath: String
    let cleanContents: Bool
    let icon: String
    var id: String { relPath }
    var path: String { NSHomeDirectory() + "/" + relPath }

    static let all: [Suggestion] = [
        .init(title: "Кеш застосунків", detail: "Тимчасові дані програм, створюються заново за потреби",
              relPath: "Library/Caches", cleanContents: true, icon: "internaldrive"),
        .init(title: "Кошик", detail: "Вміст кошика видаляється назавжди",
              relPath: ".Trash", cleanContents: true, icon: "trash"),
        .init(title: "Журнали", detail: "Логи програм і системи користувача",
              relPath: "Library/Logs", cleanContents: true, icon: "doc.text"),
        .init(title: "Xcode DerivedData", detail: "Проміжні результати збірок, Xcode створить їх знову",
              relPath: "Library/Developer/Xcode/DerivedData", cleanContents: true, icon: "hammer"),
        .init(title: "Xcode iOS DeviceSupport", detail: "Символи для старих версій iOS",
              relPath: "Library/Developer/Xcode/iOS DeviceSupport", cleanContents: true, icon: "iphone"),
        .init(title: "Кеш симуляторів", detail: "Кеш CoreSimulator",
              relPath: "Library/Developer/CoreSimulator/Caches", cleanContents: true, icon: "ipad"),
        .init(title: "Кеш npm", detail: "Завантажені пакети npm",
              relPath: ".npm/_cacache", cleanContents: true, icon: "shippingbox"),
        .init(title: "Кеш Gradle", detail: "Завантажені залежності Gradle",
              relPath: ".gradle/caches", cleanContents: true, icon: "shippingbox"),
        .init(title: "Кеш ~/.cache", detail: "Кеш інструментів командного рядка",
              relPath: ".cache", cleanContents: true, icon: "terminal"),
        .init(title: "Архіви Xcode", detail: "Старі архіви збірок — перегляньте перед видаленням",
              relPath: "Library/Developer/Xcode/Archives", cleanContents: false, icon: "archivebox"),
        .init(title: "Симулятори iOS", detail: "Дані пристроїв симулятора — перегляньте вручну",
              relPath: "Library/Developer/CoreSimulator/Devices", cleanContents: false, icon: "ipad.and.iphone"),
        .init(title: "Docker", detail: "Образи та томи Docker — чистіть через сам Docker",
              relPath: "Library/Containers/com.docker.docker", cleanContents: false, icon: "cube.box"),
        .init(title: "Резервні копії iPhone", detail: "Локальні бекапи пристроїв — перегляньте вручну",
              relPath: "Library/Application Support/MobileSync/Backup", cleanContents: false, icon: "externaldrive"),
        .init(title: "Кеш Homebrew", detail: "Завантажені пакети brew; те саме робить brew cleanup",
              relPath: "Library/Caches/Homebrew", cleanContents: true, icon: "mug"),
        .init(title: "Кеш pip", detail: "Завантажені пакети Python",
              relPath: "Library/Caches/pip", cleanContents: true, icon: "shippingbox"),
        .init(title: "Кеш CocoaPods", detail: "Завантажені бібліотеки CocoaPods",
              relPath: "Library/Caches/CocoaPods", cleanContents: true, icon: "shippingbox"),
        .init(title: "Кеш Yarn", detail: "Завантажені пакети Yarn",
              relPath: "Library/Caches/Yarn", cleanContents: true, icon: "shippingbox"),
        .init(title: "Сховище pnpm", detail: "Спільне сховище пакетів pnpm",
              relPath: "Library/pnpm/store", cleanContents: true, icon: "shippingbox"),
        .init(title: "Кеш Flutter/Dart", detail: "Завантажені пакети pub",
              relPath: ".pub-cache", cleanContents: true, icon: "shippingbox"),
        .init(title: "Модулі Go", detail: "Кеш завантажених модулів Go",
              relPath: "go/pkg/mod", cleanContents: true, icon: "shippingbox"),
        .init(title: "Реєстр Cargo", detail: "Завантажені пакети Rust",
              relPath: ".cargo/registry", cleanContents: true, icon: "shippingbox"),
        .init(title: "Образи Android-емулятора", detail: "Системні образи Android SDK — зайві версії видаляйте в Android Studio",
              relPath: "Library/Android/sdk/system-images", cleanContents: false, icon: "candybarphone"),
        .init(title: "Android-емулятори", detail: "Віртуальні пристрої (AVD) з їхніми даними",
              relPath: ".android/avd", cleanContents: false, icon: "candybarphone"),
        .init(title: "Завантаження з Пошти", detail: "Вкладення, які ви відкривали з листів",
              relPath: "Library/Containers/com.apple.mail/Data/Library/Mail Downloads", cleanContents: true, icon: "paperclip"),
        .init(title: "Пошта", detail: "Локальні копії листів і вкладень — керуйте через програму «Пошта»",
              relPath: "Library/Mail", cleanContents: false, icon: "envelope"),
        .init(title: "Вкладення Повідомлень", detail: "Фото й відео з листувань — перегляньте перед видаленням",
              relPath: "Library/Messages/Attachments", cleanContents: false, icon: "message"),
        .init(title: "Завантаження", detail: "Часто тут лежать давно непотрібні файли",
              relPath: "Downloads", cleanContents: false, icon: "arrow.down.circle"),
    ]
}
