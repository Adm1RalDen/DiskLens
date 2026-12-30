import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Під час автозапуску при вході лишаємо тільки значок у рядку меню.
        let event = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        guard !atLogin else { return }
        // Буває, що macOS не відкриває вікно сама; тоді просимо «відкрити програму ще раз».
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            if !NSApp.windows.contains(where: { $0.isVisible && $0.styleMask.contains(.titled) }) {
                NSWorkspace.shared.open(Bundle.main.bundleURL)
            }
        }
    }
}

struct DiskLensApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var state = AppState()
    @AppStorage("showMenuBar") private var showMenuBar = true

    var body: some Scene {
        Window("DiskLens", id: "main") {
            ContentView(state: state)
        }
        .defaultSize(width: 1320, height: 820)
        .commands { CommandGroup(replacing: .newItem) {} }

        MenuBarExtra(isInserted: $showMenuBar) {
            MenuBarView(state: state, space: state.space, auto: state.auto)
        } label: {
            MenuBarLabel(space: state.space)
        }
        .menuBarExtraStyle(.window)
    }
}

@main
enum Main {
    static func main() {
        let args = CommandLine.arguments
        // Перевірка сканера без інтерфейсу: DiskLens --scan <шлях>
        if let i = args.firstIndex(of: "--scan"), i + 1 < args.count {
            let sc = DiskScanner(rootPath: args[i + 1])
            let t = Date()
            guard let root = sc.scan() else { print("scan failed"); exit(1) }
            let s = sc.progress.snapshot()
            print("total \(root.size) bytes (\(fmt(root.size))), files \(root.fileCount), unreadable \(s.unreadable), \(String(format: "%.2f", Date().timeIntervalSince(t))) s")
            for c in root.children.prefix(15) { print("  \(c.size)\t\(c.name)") }
            return
        }
        // Сканування з правами адміністратора: DiskLens --dump <шлях> <файл>
        if let i = args.firstIndex(of: "--dump"), i + 2 < args.count {
            let sc = DiskScanner(rootPath: args[i + 1])
            guard let root = sc.scan(), DiskScanner.dump(root, to: args[i + 2]) else { exit(1) }
            return
        }
        if args.contains("--selftest") { exit(SelfTest.run() ? 0 : 1) }
        DiskLensApp.main()
    }
}
