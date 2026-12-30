import SwiftUI

/// Пояснення, що це за файл чи папка і наскільки безпечно це видаляти.
struct FileHint {
    enum Level {
        case safe, personal, careful, system

        var label: String {
            switch self {
            case .safe: return "Можна видаляти"
            case .personal: return "Ваш файл"
            case .careful: return "Обережно"
            case .system: return "Не чіпати"
            }
        }
        var color: Color {
            switch self {
            case .safe: return .green
            case .personal: return .blue
            case .careful: return .orange
            case .system: return .red
            }
        }
    }

    let level: Level
    let text: String

    static func of(_ node: Node) -> FileHint {
        if node.isAggregate {
            return FileHint(level: .personal, text: "Багато дрібних файлів у цій папці. Натисніть «Розгорнути», щоб побачити їх окремо.")
        }
        return explain(node.path, isDir: node.isDir)
    }

    /// Перший компонент шляху після префікса: "/a/b/c/d", "/a/b" → "c".
    private static func part(_ path: String, after prefix: String) -> String? {
        guard path.hasPrefix(prefix + "/") else { return nil }
        let rest = path.dropFirst(prefix.count + 1)
        return rest.split(separator: "/").first.map(String.init)
    }

    private static func under(_ path: String, _ prefix: String) -> Bool {
        path == prefix || path.hasPrefix(prefix + "/")
    }

    private static func typeNote(_ path: String, isDir: Bool) -> String {
        if isDir { return "Папка." }
        switch (path as NSString).pathExtension.lowercased() {
        case "dmg", "pkg", "xip": return "Інсталятор або образ диска: після встановлення програми зазвичай більше не потрібен."
        case "iso", "img": return "Образ диска."
        case "zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "zst":
            return "Архів: якщо вміст уже розпаковано, сам архів можна прибрати."
        case "mp4", "mov", "mkv", "avi", "m4v", "webm": return "Відео."
        case "mp3", "wav", "flac", "m4a", "aac": return "Аудіо."
        case "jpg", "jpeg", "png", "heic", "gif", "tiff", "raw", "psd": return "Зображення."
        case "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key": return "Документ."
        case "ipa", "apk": return "Пакет мобільного застосунку."
        case "vmdk", "vdi", "qcow2", "vhd": return "Диск віртуальної машини."
        case "sql", "db", "sqlite": return "База даних."
        case "log": return "Журнал (лог)."
        default: return ""
        }
    }

    static func explain(_ path: String, isDir: Bool) -> FileHint {
        let home = NSHomeDirectory()
        let lib = home + "/Library"
        let name = (path as NSString).lastPathComponent
        func hint(_ l: Level, _ t: String) -> FileHint { FileHint(level: l, text: t) }

        // Система
        if under(path, "/System/Volumes/VM") || under(path, "/private/var/vm") {
            return hint(.system, "Файл підкачки або режиму сну macOS. Система керує ним сама; розмір зменшується після перезавантаження.")
        }
        if under(path, "/System/Volumes/Preboot") {
            return hint(.system, "Завантажувальні файли macOS. Без них Mac не запуститься.")
        }
        if path.contains("MobileAsset_iOSSimulatorRuntime") || under(path, "/Library/Developer/CoreSimulator") {
            return hint(.careful, "Середовище симулятора iOS для Xcode. Видаляйте у вкладці «Xcode», а не вручну.")
        }
        if under(path, "/System/Library/AssetsV2") {
            return hint(.system, "Ресурс, який macOS завантажила сама (шрифти, голоси, моделі, документація). Система керує ним сама.")
        }
        for p in ["/System", "/usr/bin", "/usr/lib", "/usr/libexec", "/usr/sbin", "/usr/share", "/bin", "/sbin",
                  "/private/var/db", "/private/etc", "/Library/Apple"] where under(path, p) {
            return hint(.system, "Частина macOS. Видалення може зламати систему.")
        }
        if under(path, "/opt/homebrew") || under(path, "/usr/local") {
            return hint(.careful, "Встановлено через Homebrew або вручну з термінала. Видаляйте командою brew uninstall, а не окремими файлами.")
        }
        if under(path, "/private/var/folders") || under(path, "/private/tmp") {
            return hint(.careful, "Тимчасові файли системи та програм. macOS очищає їх сама, зокрема після перезавантаження.")
        }
        if under(path, "/private/var/log") { return hint(.safe, "Системні журнали. Можна видаляти, створяться знову.") }
        if under(path, "/private") { return hint(.system, "Службові дані macOS.") }

        // Кошик і кеші
        if under(path, home + "/.Trash") { return hint(.safe, "Уже лежить у Кошику. Місце звільниться після його спорожнення.") }
        if path.contains("/node_modules") {
            return hint(.safe, "Залежності проєкту (node_modules). Відновлюються командою npm install.")
        }
        if path.contains("/DerivedData") {
            return hint(.safe, "Проміжні файли збірки Xcode. Створяться знову при наступній збірці; зручно чистити у вкладці «Xcode».")
        }
        if let app = part(path, after: lib + "/Caches") {
            return hint(.safe, "Кеш «\(app)». Програма створить його знову, якщо знадобиться.")
        }
        if under(path, lib + "/Caches") { return hint(.careful, "Папка кешів усіх програм. Видаляйте її вміст, а не саму папку.") }
        if under(path, lib + "/Logs") { return hint(.safe, "Журнали програм. Можна видаляти.") }
        for p in [home + "/.npm", home + "/.cache", home + "/.gradle/caches", home + "/.cocoapods", home + "/.pub-cache"]
        where under(path, p) {
            return hint(.safe, "Кеш інструментів розробки. Завантажиться знову за потреби.")
        }

        // Розробка
        if under(path, lib + "/Developer/Xcode/iOS DeviceSupport") {
            return hint(.safe, "Символи для налагодження на пристроях з певною версією iOS. Xcode завантажить їх знову.")
        }
        if under(path, lib + "/Developer/Xcode/Archives") {
            return hint(.careful, "Архіви збірок Xcode. Потрібні, якщо ви ще плануєте відправляти ці збірки чи розбирати їхні збої.")
        }
        if under(path, lib + "/Developer/CoreSimulator/Devices") {
            return hint(.careful, "Дані пристроїв симулятора iOS. Видаляйте симулятори у вкладці «Xcode».")
        }
        if under(path, lib + "/Developer") { return hint(.careful, "Службові дані Xcode та інструментів розробки.") }
        if under(path, home + "/.ollama") { return hint(.careful, "Моделі Ollama. Видаляйте командою ollama rm, щоб не лишилося сміття.") }
        if under(path, home + "/.docker") || path.contains("com.docker.docker") {
            return hint(.careful, "Дані Docker (образи, контейнери, томи). Чистіть через Docker: docker system prune.")
        }

        // Програми
        if let r = path.range(of: ".app/") {
            let app = ((String(path[..<r.lowerBound]) as NSString).lastPathComponent)
            return hint(.careful, "Внутрішній файл програми «\(app)». Окремо не видаляйте — приберіть усю програму у вкладці «Програми».")
        }
        if path.hasSuffix(".app") {
            return hint(.careful, "Програма. Видаляйте у вкладці «Програми» — там видно і її залишки.")
        }
        if let folder = part(path, after: "/Applications"), path != "/Applications/" + folder {
            return hint(.careful, "Файл програми чи гри «\(folder)». Окремі файли не видаляйте — приберіть усю програму.")
        }
        if under(path, "/Applications") { return hint(.careful, "Папка програми чи гри. Видаляйте цілком, якщо вона більше не потрібна.") }

        // Бібліотека користувача
        if under(path, lib + "/Mobile Documents") || under(path, lib + "/CloudStorage") {
            return hint(.personal, "Файл у хмарі (iCloud Drive чи інше сховище). Видалення зітре його на всіх пристроях.")
        }
        if under(path, lib + "/Application Support/MobileSync") {
            return hint(.careful, "Локальна резервна копія iPhone чи iPad. Видаляйте, лише якщо є свіжіша копія.")
        }
        if let app = part(path, after: lib + "/Application Support") {
            return hint(.careful, "Дані програми «\(app)». Тут можуть бути налаштування, сейви чи завантажений вміст.")
        }
        if let app = part(path, after: lib + "/Containers") {
            return hint(.careful, "Дані програми «\(app)» (її ізольована папка). Можуть містити документи й налаштування.")
        }
        if let app = part(path, after: lib + "/Group Containers") {
            return hint(.careful, "Спільні дані програм «\(app)». Можуть містити документи й налаштування.")
        }
        if under(path, lib + "/Messages") { return hint(.personal, "Історія та вкладення програми «Повідомлення».") }
        if under(path, lib + "/Mail") { return hint(.personal, "Локальна пошта та вкладення програми «Пошта».") }
        if under(path, lib + "/Preferences") { return hint(.careful, "Налаштування програми.") }
        if under(path, lib) { return hint(.careful, "Службові дані програм у вашій Бібліотеці.") }
        if under(path, "/Library") { return hint(.careful, "Спільні дані програм для всіх користувачів Mac.") }

        // Особисті файли
        if path.contains(".photoslibrary") {
            return hint(.personal, "Медіатека програми «Фото». Керуйте знімками через саму програму, не видаляйте файли вручну.")
        }
        let note = typeNote(path, isDir: isDir)
        if under(path, home + "/Downloads") {
            return hint(.safe, ("Завантажений файл. " + note + " Якщо він вам більше не потрібен, можна видаляти.")
                .replacingOccurrences(of: "  ", with: " "))
        }
        if under(path, home) {
            if name.hasPrefix(".") && (path as NSString).deletingLastPathComponent == home {
                return hint(.careful, "Прихована службова папка чи файл у домашній теці (налаштування або дані інструментів).")
            }
            return hint(.personal, (note + " Ваш особистий файл — macOS і програми його не відновлять.")
                .trimmingCharacters(in: .whitespaces))
        }
        if under(path, "/Users") { return hint(.careful, "Файл іншого користувача або спільної папки цього Mac.") }
        return hint(.careful, note.isEmpty ? "Призначення невідоме. Перевірте у Finder перед видаленням." : note)
    }
}

/// Кольорова позначка рівня безпеки з текстом пояснення.
struct HintLine: View {
    let hint: FileHint
    var lines = 2

    var body: some View {
        (Text("● \(hint.level.label)").foregroundColor(hint.level.color).fontWeight(.medium)
            + Text("  " + hint.text).foregroundColor(.secondary))
            .font(.caption)
            .lineLimit(lines)
            .fixedSize(horizontal: false, vertical: true)
    }
}
