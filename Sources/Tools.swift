import AppKit
import AVFoundation
import SwiftUI

/// Звільнення місця без видалення ваших файлів: iCloud, Docker, Homebrew.
final class ToolsModel: ObservableObject {
    @Published private(set) var dockerPath: String?
    @Published private(set) var dockerSummary: [String] = []
    @Published private(set) var dockerRunning = false
    @Published private(set) var brewPath: String?
    @Published private(set) var loading = false
    private var loaded = false

    private static func find(_ names: [String]) -> String? {
        names.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        reload()
    }

    func reload() {
        guard !loading else { return }
        loading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let docker = ToolsModel.find(["/usr/local/bin/docker", "/opt/homebrew/bin/docker",
                                          NSHomeDirectory() + "/.docker/bin/docker"])
            let brew = ToolsModel.find(["/opt/homebrew/bin/brew", "/usr/local/bin/brew"])
            var summary: [String] = []
            var running = false
            if let d = docker {
                let r = Shell.run(d, ["system", "df", "--format", "{{.Type}}: {{.Size}}, можна звільнити {{.Reclaimable}}"])
                running = r.ok
                summary = r.out.split(separator: "\n").map(String.init)
            }
            DispatchQueue.main.async {
                self.dockerPath = docker
                self.brewPath = brew
                self.dockerSummary = summary
                self.dockerRunning = running
                self.loading = false
            }
        }
    }

    private func run(_ state: AppState, busy: String, _ exe: String, _ args: [String], pick: @escaping (String) -> String) {
        guard state.busyText == nil else { return }
        state.busyText = busy
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Shell.run(exe, args)
            DispatchQueue.main.async {
                state.busyText = nil
                if r.ok { state.notice = pick(r.out) } else {
                    state.errorMessage = "Команда не вдалася:\n" + String((r.err.isEmpty ? r.out : r.err).suffix(600))
                }
                state.space.refresh()
                self.reload()
            }
        }
    }

    func dockerPrune(_ state: AppState, all: Bool) {
        guard let d = dockerPath else { return }
        run(state, busy: "Docker прибирає непотрібне…", d, ["system", "prune", "-f"] + (all ? ["-a"] : [])) { out in
            let line = out.split(separator: "\n").last { $0.contains("reclaimed") }.map(String.init) ?? ""
            return "Docker: " + (line.isEmpty ? "готово." : line.replacingOccurrences(of: "Total reclaimed space", with: "звільнено"))
        }
    }

    func brewCleanup(_ state: AppState) {
        guard let b = brewPath else { return }
        run(state, busy: "Homebrew прибирає старі версії й кеш…", b, ["cleanup", "--prune=all", "-s"]) { out in
            let line = out.split(separator: "\n").last { $0.contains("freed") }.map(String.init) ?? ""
            return "Homebrew: " + (line.isEmpty ? "зайвого не знайдено." : line)
        }
    }

    /// Прибирає локальні копії файлів iCloud; самі файли лишаються в хмарі.
    func evict(_ nodes: [Node], _ state: AppState) {
        guard state.busyText == nil, !nodes.isEmpty else { return }
        let items = nodes.map { ($0, $0.path) }
        state.busyText = "Вивантаження в iCloud…"
        DispatchQueue.global(qos: .userInitiated).async {
            var done: [(Node, String)] = []
            var failed = 0
            for (n, p) in items {
                do {
                    try FileManager.default.evictUbiquitousItem(at: URL(fileURLWithPath: p))
                    done.append((n, p))
                } catch { failed += 1 }
            }
            DispatchQueue.main.async {
                state.busyText = nil
                let freed = done.reduce(Int64(0)) { $0 + $1.0.size }
                for (_, p) in done { state.forget(path: p) }
                state.notice = "Вивантажено в iCloud: \(fmt(freed)). Файли лишились у хмарі й завантажаться знову, коли їх відкриєте."
                    + (failed > 0 ? " Не вдалося: \(failed) (ще не синхронізовані або не з iCloud Drive)." : "")
                state.space.refresh()
            }
        }
    }
}

struct ToolsCards: View {
    @ObservedObject var state: AppState
    @ObservedObject var tools: ToolsModel
    @State private var confirmDockerAll = false

    var body: some View {
        let cloud = state.iCloudFiles
        VStack(alignment: .leading, spacing: 12) {
            card("iCloud Drive: локальні копії", "icloud") {
                if cloud.isEmpty {
                    Text("Великих файлів iCloud Drive, завантажених на цей Mac, у сканованій області немає.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("Ці файли є і в хмарі, і на диску. «Вивантажити» прибирає лише копію з диска — файл лишається в iCloud.")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(cloud.prefix(8), id: \.id) { n in
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(n.name).lineLimit(1).truncationMode(.middle)
                                Text((n.parentPath as NSString).abbreviatingWithTildeInPath).font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.head)
                            }
                            Spacer(minLength: 4)
                            Text(fmt(n.size)).font(.callout).monospacedDigit()
                            Button("Вивантажити") { tools.evict([n], state) }.controlSize(.small)
                        }
                    }
                    Button("Вивантажити всі \(cloud.count) · \(fmt(cloud.reduce(Int64(0)) { $0 + $1.size }))") { tools.evict(cloud, state) }
                }
            }
            card("Docker", "shippingbox") {
                if tools.dockerPath == nil {
                    Text("Docker на цьому Mac не знайдено.").font(.callout).foregroundStyle(.secondary)
                } else if !tools.dockerRunning {
                    Text("Docker встановлено, але не запущено. Запустіть Docker Desktop і натисніть «Оновити» внизу.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(tools.dockerSummary, id: \.self) { Text($0).font(.callout).monospacedDigit() }
                    HStack {
                        Button("Прибрати непотрібне") { tools.dockerPrune(state, all: false) }
                            .help("Зупинені контейнери, невикористані мережі, образи без назви та кеш збірки")
                        Button("…і всі невикористані образи") { confirmDockerAll = true }
                    }
                }
            }
            card("Homebrew", "mug") {
                if tools.brewPath == nil {
                    Text("Homebrew на цьому Mac не знайдено.").font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("Прибирає старі версії встановлених пакетів і завантажені архіви. Самі пакети лишаються.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Запустити brew cleanup") { tools.brewCleanup(state) }
                }
            }
        }
        .onAppear { tools.loadIfNeeded() }
        .confirmationDialog("Прибрати всі невикористані образи Docker?", isPresented: $confirmDockerAll) {
            Button("Прибрати", role: .destructive) { tools.dockerPrune(state, all: true) }
            Button("Скасувати", role: .cancel) {}
        } message: {
            Text("Зникнуть усі образи, якими зараз не користується жоден контейнер. Потрібні доведеться завантажити знову. Томи з даними не зачіпаються.")
        }
    }

    private func card<C: View>(_ title: String, _ icon: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon).font(.headline)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: Схожі відео

extension SimilarFinder {
    /// Відео вважаються схожими, якщо збігається тривалість (до 2%) і кадр із початку ролика.
    static func findVideos(_ videos: [(Node, String)], cancel: CancelFlag, progress: @escaping (String) -> Void) -> [[Node]] {
        var info: [(Node, Double, UInt64)] = []
        for (i, item) in videos.enumerated() {
            if cancel.cancelled { return [] }
            progress("Аналіз відео: \(i) з \(videos.count)")
            autoreleasepool {
                let asset = AVURLAsset(url: URL(fileURLWithPath: item.1))
                let seconds = CMTimeGetSeconds(asset.duration)
                guard seconds.isFinite, seconds > 1 else { return }
                let gen = AVAssetImageGenerator(asset: asset)
                gen.appliesPreferredTrackTransform = true
                gen.maximumSize = CGSize(width: 64, height: 64)
                let at = CMTime(seconds: min(seconds * 0.1, 10), preferredTimescale: 600)
                guard let frame = try? gen.copyCGImage(at: at, actualTime: nil), let h = dhash(image: frame) else { return }
                info.append((item.0, seconds, h))
            }
        }
        var used = [Bool](repeating: false, count: info.count)
        var groups: [[Node]] = []
        for i in info.indices where !used[i] {
            var group = [info[i].0]
            for j in (i + 1)..<info.count where !used[j] {
                let close = abs(info[i].1 - info[j].1) <= max(1, info[i].1 * 0.02)
                if close && (info[i].2 ^ info[j].2).nonzeroBitCount <= 6 {
                    group.append(info[j].0)
                    used[j] = true
                }
            }
            if group.count > 1 { used[i] = true; groups.append(group.sorted { $0.size > $1.size }) }
        }
        groups.sort { $0.dropFirst().reduce(Int64(0)) { $0 + $1.size } > $1.dropFirst().reduce(Int64(0)) { $0 + $1.size } }
        return groups
    }
}
