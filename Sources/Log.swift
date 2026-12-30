import SwiftUI

/// Журнал: що, коли й скільки було видалено через DiskLens.
struct LogTab: View {
    @ObservedObject var state: AppState
    @ObservedObject var log: DeletionLog
    @State private var confirmClear = false

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "uk_UA")
        f.dateStyle = .long
        return f
    }()
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "uk_UA")
        f.dateFormat = "HH:mm"
        return f
    }()

    private var days: [(String, [DeletionEntry])] {
        var out: [(String, [DeletionEntry])] = []
        for e in log.entries.prefix(1500) {
            let day = Self.dayFormatter.string(from: Date(timeIntervalSince1970: e.date))
            if out.last?.0 == day { out[out.count - 1].1.append(e) } else { out.append((day, [e])) }
        }
        return out
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Усього прибрано: \(fmt(log.totalFreed)) · записів: \(log.entries.count)")
                    .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                Button("Очистити журнал") { confirmClear = true }.controlSize(.small).disabled(log.entries.isEmpty)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if log.entries.isEmpty {
                        Text("Тут з'являтиметься все, що ви видалите через DiskLens. Те, що потрапило в Кошик, можна повернути звідси, доки Кошик не спорожнено.")
                            .foregroundStyle(.secondary).multilineTextAlignment(.center).padding(30).frame(maxWidth: .infinity)
                    }
                    ForEach(days, id: \.0) { day, entries in
                        HStack {
                            Text(day).font(.subheadline.weight(.semibold))
                            Spacer()
                            Text(fmt(entries.filter { !$0.restored }.reduce(Int64(0)) { $0 + $1.size }))
                                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                        .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 4)
                        ForEach(entries) { e in row(e) }
                    }
                }
            }
        }
        .confirmationDialog("Очистити журнал видалень?", isPresented: $confirmClear) {
            Button("Очистити", role: .destructive) { log.clear() }
            Button("Скасувати", role: .cancel) {}
        } message: {
            Text("Зникнуть лише записи. Файли в Кошику лишаться на місці.")
        }
    }

    private func row(_ e: DeletionEntry) -> some View {
        HStack(spacing: 8) {
            Image(systemName: e.restored ? "arrow.uturn.backward.circle" : (e.permanent ? "xmark.bin.fill" : "trash"))
                .foregroundStyle(e.restored ? Color.green : (e.permanent ? Color.red : Color.secondary)).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text((e.path as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                    .strikethrough(e.restored)
                Text(Self.timeFormatter.string(from: Date(timeIntervalSince1970: e.date)) + " · "
                     + (e.restored ? "повернуто" : (e.permanent ? "видалено назавжди" : "у Кошик")) + " · "
                     + ((e.path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            .help(e.path)
            Spacer(minLength: 4)
            Text(fmt(e.size)).font(.callout).monospacedDigit().fixedSize()
            if log.canRestore(e) {
                Button("Повернути") {
                    if log.restore(e) {
                        state.clearUndo()
                        state.notice = "Повернуто з Кошика: \((e.path as NSString).lastPathComponent). Оновіть сканування, щоб побачити його на діаграмі."
                    } else {
                        state.errorMessage = "Не вдалося повернути «\((e.path as NSString).lastPathComponent)»."
                    }
                }.controlSize(.small)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 5)
    }
}
