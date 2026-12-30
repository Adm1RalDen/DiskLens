import AppKit
import SwiftUI

/// Оновлення з випусків GitHub: перевіряє останній випуск, завантажує .dmg і замінює програму собою.
final class Updater: ObservableObject {
    static let repo = "Adm1RalDen/DiskLens"

    enum Status: Equatable {
        case idle, checking, upToDate, downloading, installing
        case available(String)
        case failed(String)
    }

    @Published private(set) var status: Status = .idle
    private var assetURL: URL?
    private var timer: Timer?
    /// Викликається, коли фонова перевірка знайшла нову версію.
    var onFound: ((String) -> Void)?

    var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    func start() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.check(silent: true) }
        timer = Timer.scheduledTimer(withTimeInterval: 24 * 3600, repeats: true) { [weak self] _ in self?.check(silent: true) }
    }

    /// "1.10" новіша за "1.9": порівнюємо числа по частинах.
    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    func check(silent: Bool) {
        if case .downloading = status { return }
        if case .installing = status { return }
        if !silent { status = .checking }
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(Updater.repo)/releases/latest")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("DiskLens-Updater", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15
        URLSession.shared.dataTask(with: req) { data, response, error in
            var result: Status = .failed("Не вдалося з'єднатися з GitHub.")
            var asset: URL?
            if let data = data, (response as? HTTPURLResponse)?.statusCode == 200,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let tag = json["tag_name"] as? String {
                let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
                let assets = json["assets"] as? [[String: Any]] ?? []
                asset = assets.first { ($0["name"] as? String)?.hasSuffix(".dmg") == true }
                    .flatMap { $0["browser_download_url"] as? String }.flatMap(URL.init(string:))
                if Updater.isNewer(version, than: self.current) {
                    result = asset == nil ? .failed("У випуску \(version) немає файлу .dmg.") : .available(version)
                } else { result = .upToDate }
            } else if (response as? HTTPURLResponse)?.statusCode == 404 {
                result = .failed("Випусків ще немає.")
            }
            DispatchQueue.main.async {
                if silent {
                    // Тиха перевірка показує лише знахідку, помилки не турбують.
                    if case .available(let v) = result { self.assetURL = asset; self.status = result; self.onFound?(v) }
                } else {
                    self.assetURL = asset
                    self.status = result
                }
            }
        }.resume()
    }

    private static func teamID(_ appPath: String) -> String? {
        let text = Shell.run("/usr/bin/codesign", ["-dv", "--verbose=2", appPath]).err
        return text.split(separator: "\n").first { $0.hasPrefix("TeamIdentifier=") }.map { String($0.dropFirst(15)) }
    }

    /// Завантажує образ, перевіряє підпис і після виходу програми ставить нову версію на її місце.
    func install() {
        guard case .available = status, let url = assetURL else { return }
        status = .downloading
        let dest = Bundle.main.bundlePath
        let pid = ProcessInfo.processInfo.processIdentifier
        URLSession.shared.downloadTask(with: url) { file, response, _ in
            func fail(_ text: String) { DispatchQueue.main.async { self.status = .failed(text) } }
            guard let file = file, (response as? HTTPURLResponse)?.statusCode == 200 else { return fail("Не вдалося завантажити оновлення.") }
            DispatchQueue.main.async { self.status = .installing }
            let fm = FileManager.default
            let work = NSTemporaryDirectory() + "disklens-update-\(UUID().uuidString)"
            let dmg = work + "/update.dmg", mount = work + "/mnt", stage = work + "/DiskLens.app"
            try? fm.createDirectory(atPath: mount, withIntermediateDirectories: true)
            guard (try? fm.moveItem(at: file, to: URL(fileURLWithPath: dmg))) != nil else { return fail("Не вдалося зберегти оновлення.") }
            guard Shell.run("/usr/bin/hdiutil", ["attach", dmg, "-nobrowse", "-readonly", "-mountpoint", mount]).ok else {
                return fail("Не вдалося відкрити образ оновлення.")
            }
            let source = mount + "/DiskLens.app"
            let copied = fm.fileExists(atPath: source) && Shell.run("/usr/bin/ditto", [source, stage]).ok
            Shell.run("/usr/bin/hdiutil", ["detach", mount, "-force"])
            guard copied else { return fail("В образі немає DiskLens.app.") }
            // Нова версія має бути цілою і підписаною тим самим розробником, що й ця.
            guard Shell.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", stage]).ok else {
                return fail("Підпис оновлення пошкоджений — встановлення скасовано.")
            }
            if let mine = Updater.teamID(dest), mine != "not set", Updater.teamID(stage) != mine {
                return fail("Оновлення підписане іншим розробником — встановлення скасовано.")
            }
            guard fm.isWritableFile(atPath: dest), fm.isWritableFile(atPath: (dest as NSString).deletingLastPathComponent) else {
                NSWorkspace.shared.open(URL(fileURLWithPath: dmg))
                return fail("Немає права замінити програму в цій папці. Образ відкрито — перетягніть DiskLens у «Програми» вручну.")
            }
            let q = Shell.quote
            let script = "while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done; "
                + "rm -rf \(q(dest + ".old")); mv \(q(dest)) \(q(dest + ".old")) && /usr/bin/ditto \(q(stage)) \(q(dest)) "
                + "&& rm -rf \(q(dest + ".old")) \(q(work)); /usr/bin/open \(q(dest))"
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", "(\(script)) >/dev/null 2>&1 &"]
            guard (try? p.run()) != nil else { return fail("Не вдалося запустити встановлення.") }
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }.resume()
    }
}

/// Рядок оновлень у «Параметрах».
struct UpdateRow: View {
    @ObservedObject var updater: Updater

    var body: some View {
        HStack(spacing: 8) {
            switch updater.status {
            case .idle:
                Text("Оновлення перевіряються автоматично раз на добу.").font(.caption).foregroundStyle(.secondary)
            case .checking:
                ProgressView().controlSize(.small); Text("Перевіряю…").font(.caption)
            case .upToDate:
                Label("У вас найновіша версія.", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
            case .available(let v):
                Label("Доступна версія \(v)", systemImage: "arrow.down.circle.fill").font(.callout.weight(.medium)).foregroundStyle(.tint)
            case .downloading:
                ProgressView().controlSize(.small); Text("Завантажую оновлення…").font(.caption)
            case .installing:
                ProgressView().controlSize(.small); Text("Встановлюю, програма зараз перезапуститься…").font(.caption)
            case .failed(let text):
                Label(text, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
            }
            Spacer()
            if case .available = updater.status {
                Button("Оновити й перезапустити") { updater.install() }.buttonStyle(.borderedProminent).controlSize(.small)
            } else {
                Button("Перевірити оновлення") { updater.check(silent: false) }.controlSize(.small)
                    .disabled(updater.status == .checking || updater.status == .downloading || updater.status == .installing)
            }
        }
    }
}
