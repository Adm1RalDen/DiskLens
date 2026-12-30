import SwiftUI
import UniformTypeIdentifiers

// MARK: Оформлення

struct AppBackground: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            LinearGradient(colors: scheme == .dark
                           ? [Color(red: 0.09, green: 0.10, blue: 0.16), Color(red: 0.04, green: 0.05, blue: 0.08)]
                           : [Color(red: 0.96, green: 0.97, blue: 0.99), Color(red: 0.90, green: 0.92, blue: 0.96)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(Color.accentColor.opacity(scheme == .dark ? 0.16 : 0.10))
                .frame(width: 520, height: 520).blur(radius: 140).offset(x: -360, y: -260)
            Circle().fill(Color.purple.opacity(scheme == .dark ? 0.14 : 0.08))
                .frame(width: 460, height: 460).blur(radius: 150).offset(x: 420, y: 300)
        }
        .ignoresSafeArea()
    }
}

extension View {
    func panel(_ radius: CGFloat = 16) -> some View {
        background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).stroke(Color.primary.opacity(0.08), lineWidth: 1))
    }
}

/// Кнопка-картка, що трохи піднімається під курсором.
struct LiftButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        LiftBody(configuration: configuration, prominent: prominent)
    }

    private struct LiftBody: View {
        let configuration: Configuration
        let prominent: Bool
        @State private var hovering = false

        var body: some View {
            configuration.label
                .padding(.horizontal, 16).padding(.vertical, 11)
                .background(prominent ? AnyShapeStyle(Color.accentColor.gradient) : AnyShapeStyle(.ultraThinMaterial),
                            in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(prominent ? 0 : 0.10), lineWidth: 1))
                .foregroundStyle(prominent ? Color.white : Color.primary)
                .scaleEffect(configuration.isPressed ? 0.97 : (hovering ? 1.03 : 1))
                .shadow(color: .black.opacity(hovering ? 0.25 : 0.10), radius: hovering ? 12 : 5, y: hovering ? 6 : 2)
                .animation(.spring(duration: 0.25), value: hovering)
                .animation(.spring(duration: 0.15), value: configuration.isPressed)
                .onHover { hovering = $0 }
        }
    }
}

struct CircleIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        CircleBody(configuration: configuration)
    }

    private struct CircleBody: View {
        let configuration: Configuration
        @State private var hovering = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 28)
                .background(Color.primary.opacity(hovering && enabled ? 0.14 : 0.07), in: Circle())
                .opacity(enabled ? 1 : 0.35)
                .scaleEffect(configuration.isPressed ? 0.9 : 1)
                .animation(.easeOut(duration: 0.12), value: hovering)
                .onHover { hovering = $0 }
        }
    }
}

// MARK: Корінь

struct ContentView: View {
    @ObservedObject var state: AppState

    var body: some View {
        ZStack {
            AppBackground()
            switch state.phase {
            case .idle: StartView(state: state, space: state.space).transition(.opacity.combined(with: .scale(scale: 0.97)))
            case .scanning: ScanningView(state: state).transition(.opacity)
            case .done: MainView(state: state).transition(.opacity.combined(with: .scale(scale: 1.02)))
            }
        }
        .animation(.easeInOut(duration: 0.35), value: state.phase)
        .frame(minWidth: 1220, minHeight: 700)
        .onAppear {
            state.installMouseNavigation()
            state.installKeyboard()
            let args = CommandLine.arguments
            if let i = args.firstIndex(of: "--open"), i + 1 < args.count, state.phase == .idle {
                state.startScan(args[i + 1])
            }
        }
        .alert("Не все вдалося", isPresented: Binding(get: { state.errorMessage != nil },
                                                       set: { if !$0 { state.errorMessage = nil } })) {
            if state.errorMessage?.contains("Повного доступу") == true {
                Button("Відкрити параметри доступу") { state.openFullDiskAccessSettings() }
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text(state.errorMessage ?? "")
        }
        .confirmationDialog("Спорожнити Кошик?", isPresented: $state.askEmptyTrash) {
            Button("Спорожнити Кошик", role: .destructive) { state.emptyTrash() }
            Button("Скасувати", role: .cancel) {}
        } message: {
            Text("Усі файли з Кошика буде видалено назавжди. Скасувати це неможливо.")
        }
    }
}

// MARK: Початковий екран

struct StartView: View {
    @ObservedObject var state: AppState
    @ObservedObject var space: SpaceMonitor
    @State private var appeared = false

    var body: some View {
        VStack(spacing: 26) {
            ZStack {
                RingGauge(fraction: space.usedFraction, lineWidth: 16).frame(width: 190, height: 190)
                VStack(spacing: 2) {
                    Text(fmt(space.free)).font(.system(size: 28, weight: .bold, design: .rounded)).monospacedDigit()
                    Text("вільно").font(.callout).foregroundStyle(.secondary)
                    Text("із \(fmt(space.total))").font(.caption).foregroundStyle(.tertiary)
                }
            }
            .scaleEffect(appeared ? 1 : 0.85).opacity(appeared ? 1 : 0)

            VStack(spacing: 6) {
                Text("DiskLens").font(.system(size: 40, weight: .heavy, design: .rounded))
                    .foregroundStyle(LinearGradient(colors: [.accentColor, .purple], startPoint: .leading, endPoint: .trailing))
                Text("Знайдіть, що займає місце на диску, і швидко приберіть зайве.").foregroundStyle(.secondary)
            }
            .offset(y: appeared ? 0 : 12).opacity(appeared ? 1 : 0)

            HStack(spacing: 12) {
                Button { state.startScan("/") } label: { Label("Весь диск", systemImage: "internaldrive.fill") }
                    .buttonStyle(LiftButtonStyle(prominent: true))
                Button { state.startScan("/", admin: true) } label: { Label("Весь диск як адміністратор", systemImage: "lock.shield") }
                    .buttonStyle(LiftButtonStyle())
                    .help("macOS запитає пароль. Видно більше системних папок, але без відсотка виконання.")
                Button { state.startScan(NSHomeDirectory()) } label: { Label("Домашня папка", systemImage: "house.fill") }
                    .buttonStyle(LiftButtonStyle())
                Button { state.chooseFolder() } label: { Label("Вибрати папку…", systemImage: "folder.fill") }
                    .buttonStyle(LiftButtonStyle())
            }
            .offset(y: appeared ? 0 : 16).opacity(appeared ? 1 : 0)

            let volumes = state.volumes
            if !volumes.isEmpty {
                VStack(spacing: 8) {
                    Text("Інші диски").font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        ForEach(volumes.prefix(5)) { v in
                            Button { state.startScan(v.path) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: v.external ? "externaldrive.fill" : "internaldrive").font(.title3)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(v.name).lineLimit(1)
                                        ProgressView(value: Double(v.total - v.free), total: Double(max(v.total, 1))).frame(width: 110)
                                        Text("вільно \(fmt(v.free)) з \(fmt(v.total))").font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .buttonStyle(LiftButtonStyle())
                        }
                    }
                }
                .opacity(appeared ? 1 : 0)
            }

            VStack(spacing: 4) {
                Text("Щоб бачити всі папки, надайте DiskLens «Повний доступ до диска» і запустіть його знову.")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("Відкрити параметри доступу") { state.openFullDiskAccessSettings() }.buttonStyle(.link).font(.caption)
            }
            .frame(maxWidth: 480)
            .opacity(appeared ? 1 : 0)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            space.refresh()
            withAnimation(.spring(duration: 0.7, bounce: 0.2)) { appeared = true }
        }
    }
}

struct ScanningView: View {
    @ObservedObject var state: AppState
    @State private var spin = false
    @State private var pulse = false

    var body: some View {
        VStack(spacing: 22) {
            ZStack {
                Circle().stroke(Color.accentColor.opacity(0.18), lineWidth: 2)
                    .frame(width: 170, height: 170)
                    .scaleEffect(pulse ? 1.25 : 0.95).opacity(pulse ? 0 : 0.9)
                Circle().stroke(Color.primary.opacity(0.08), lineWidth: 12).frame(width: 130, height: 130)
                Circle().trim(from: 0, to: 0.32)
                    .stroke(AngularGradient(colors: [.accentColor.opacity(0), .accentColor], center: .center,
                                            startAngle: .degrees(0), endAngle: .degrees(115)),
                            style: StrokeStyle(lineWidth: 12, lineCap: .round))
                    .frame(width: 130, height: 130)
                    .rotationEffect(.degrees(spin ? 360 : 0))
                Image(systemName: state.adminScan ? "lock.shield.fill" : "magnifyingglass")
                    .font(.system(size: 34, weight: .semibold)).foregroundStyle(.tint)
            }
            Text(state.loadingSaved ? "Відкриваю останнє сканування…"
                 : (state.adminScan ? "Сканування з правами адміністратора…" : "Сканування…"))
                .font(.title2.bold())
            if state.loadingSaved {
                Text("Після цього дочитаю лише те, що змінилось на диску.").font(.callout).foregroundStyle(.secondary)
            } else if state.adminScan {
                Text("Це триває близько хвилини. Відсоток виконання в цьому режимі недоступний.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 18) {
                    stat(fmt(state.progBytes), "знайдено")
                    stat("\(state.progFiles)", "файлів")
                }
                Text(state.progPath).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).frame(maxWidth: 640)
                Button("Скасувати") { state.cancelScan() }.buttonStyle(LiftButtonStyle())
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            withAnimation(.linear(duration: 1.1).repeatForever(autoreverses: false)) { spin = true }
            withAnimation(.easeOut(duration: 1.8).repeatForever(autoreverses: false)) { pulse = true }
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
                .contentTransition(.numericText())
                .animation(.easeOut(duration: 0.2), value: value)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(minWidth: 130)
    }
}

// MARK: Основний екран

struct TabInfo {
    let tab: AppState.Tab
    let title: String
    let icon: String

    static let main: [TabInfo] = [
        .init(tab: .folder, title: "Вміст", icon: "chart.pie.fill"),
        .init(tab: .top, title: "Файли", icon: "doc.text.magnifyingglass"),
        .init(tab: .dupes, title: "Дублікати", icon: "square.on.square"),
        .init(tab: .changes, title: "Зміни", icon: "chart.line.uptrend.xyaxis"),
        .init(tab: .apps, title: "Програми", icon: "square.grid.2x2.fill"),
        .init(tab: .xcode, title: "Xcode", icon: "hammer.fill"),
        .init(tab: .quick, title: "Очищення", icon: "sparkles"),
        .init(tab: .system, title: "Система", icon: "gearshape.2.fill"),
    ]
    static let bottom: [TabInfo] = [
        .init(tab: .basket, title: "Позначене", icon: "trash.fill"),
        .init(tab: .log, title: "Журнал", icon: "clock.arrow.circlepath"),
        .init(tab: .settings, title: "Параметри", icon: "slider.horizontal.3"),
    ]
    static func title(_ tab: AppState.Tab) -> String {
        (main + bottom).first { $0.tab == tab }?.title ?? ""
    }
}

struct Rail: View {
    @ObservedObject var state: AppState
    @Namespace private var ns

    var body: some View {
        VStack(spacing: 4) {
            ForEach(TabInfo.main, id: \.tab) { item($0) }
            Spacer(minLength: 8)
            ForEach(TabInfo.bottom, id: \.tab) { item($0) }
        }
        .padding(.vertical, 10).padding(.horizontal, 6)
        .frame(width: 84)
        .panel(18)
    }

    private func item(_ info: TabInfo) -> some View {
        let selected = state.tab == info.tab
        return Button {
            withAnimation(.spring(duration: 0.32, bounce: 0.2)) { state.tab = info.tab }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: info.icon).font(.system(size: 17, weight: .medium))
                    .symbolEffect(.bounce, value: selected)
                    .overlay(alignment: .topTrailing) {
                        if info.tab == .basket && !state.basket.isEmpty {
                            Text("\(state.basket.count)").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                                .padding(.horizontal, 4).padding(.vertical, 1)
                                .background(Color.red, in: Capsule()).offset(x: 12, y: -7)
                                .transition(.scale)
                        }
                    }
                Text(info.title).font(.system(size: 10, weight: selected ? .semibold : .regular)).lineLimit(1)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 8)
            .foregroundStyle(selected ? Color.white : Color.primary.opacity(0.75))
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 11).fill(Color.accentColor.gradient)
                        .matchedGeometryEffect(id: "sel", in: ns)
                        .shadow(color: Color.accentColor.opacity(0.45), radius: 8, y: 3)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct MainView: View {
    @ObservedObject var state: AppState
    @State private var dropping = false

    var body: some View {
        HStack(spacing: 12) {
            Rail(state: state)
            VStack(spacing: 10) {
                header
                if state.unreadable > 0 { accessBanner }
                SunburstView(state: state)
                    .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .bottomLeading) { hintCard }
                bottomBar
            }
            SidePanel(state: state).frame(width: 560)
        }
        .padding(12)
        .overlay {
            if let busy = state.busyText {
                ZStack {
                    Color.black.opacity(0.3).ignoresSafeArea()
                    VStack(spacing: 10) {
                        if let f = state.progressFraction {
                            HStack {
                                Text(busy).font(.headline)
                                Spacer()
                                Text("\(Int(f * 100))%").font(.title3.weight(.semibold)).monospacedDigit()
                                    .contentTransition(.numericText())
                            }
                            ProgressView(value: f)
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(Array(state.progressLines.enumerated()), id: \.offset) { i, line in
                                    Text(line).font(i == 0 ? .callout : .caption)
                                        .foregroundStyle(i == 0 ? .primary : .secondary)
                                        .monospacedDigit().lineLimit(1)
                                        .truncationMode(i == state.progressLines.count - 1 ? .head : .tail)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            HStack { Spacer(); Button("Зупинити") { state.cancelDelete() } }
                        } else {
                            ProgressView()
                            Text(busy)
                        }
                    }
                    .padding(22).frame(width: state.progressFraction == nil ? nil : 460).panel(14)
                }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: state.busyText)
        .alert("Ці файли зараз використовуються", isPresented: Binding(get: { !state.inUse.isEmpty },
                                                                       set: { if !$0 { state.inUse = [] } })) {
            Button("Зупинити процеси й видалити", role: .destructive) { state.stopBusyAndDelete() }
            Button("Видалити, не зупиняючи") { state.performDelete(permanent: state.pendingPermanent, force: true) }
            Button("Скасувати", role: .cancel) {}
        } message: {
            Text("Запущені процеси працюють із тим, що ви видаляєте. Якщо не зупинити їх, вони можуть впасти або зіпсувати дані.\n\n"
                 + state.inUse.prefix(8).map { "• \($0.name) (PID \($0.pid)) — \(($0.what as NSString).abbreviatingWithTildeInPath)" }
                    .joined(separator: "\n")
                 + (state.inUse.count > 8 ? "\n…і ще \(state.inUse.count - 8)" : ""))
        }
        .confirmationDialog("Очистити позначене: \(fmt(state.basketSize))?", isPresented: $state.askDelete) {
            Button("Перемістити в Кошик") { state.performDelete(permanent: false) }
            Button("Видалити назавжди", role: .destructive) { state.performDelete(permanent: true) }
            Button("Скасувати", role: .cancel) {}
        } message: {
            Text("Об'єктів: \(state.basket.count). З Кошика файли можна відновити; видалення назавжди скасувати неможливо.")
        }
    }

    @ViewBuilder private var hintCard: some View {
        if let n = state.hoverNode {
            VStack(alignment: .leading, spacing: 3) {
                Text(n.isAggregate ? n.name : n.path).font(.caption.weight(.medium)).lineLimit(1).truncationMode(.middle)
                HintLine(hint: FileHint.of(n), lines: 3)
            }
            .padding(10)
            .frame(maxWidth: 460, alignment: .leading)
            .panel(12)
            .padding(6)
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button { state.goBack() } label: { Image(systemName: "chevron.left") }
                .buttonStyle(CircleIconButtonStyle()).disabled(state.backStack.isEmpty).help("Назад (⌘[)")
                .keyboardShortcut("[", modifiers: .command)
            Button { state.goForward() } label: { Image(systemName: "chevron.right") }
                .buttonStyle(CircleIconButtonStyle()).disabled(state.forwardStack.isEmpty).help("Вперед (⌘])")
                .keyboardShortcut("]", modifiers: .command)
            Button { state.goUp() } label: { Image(systemName: "arrow.up") }
                .buttonStyle(CircleIconButtonStyle()).disabled(state.focus?.parent == nil).help("На рівень вище")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(Array(crumbs.enumerated()), id: \.offset) { i, n in
                        if i > 0 { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary) }
                        Button(i == 0 && n.name == "/" ? "Диск" : (n.name as NSString).lastPathComponent) { state.setFocus(n) }
                            .buttonStyle(.plain)
                            .fontWeight(n === state.focus ? .semibold : .regular)
                            .foregroundStyle(n === state.focus ? .primary : .secondary)
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(n === state.focus ? Color.primary.opacity(0.08) : Color.clear, in: Capsule())
                    }
                }
            }
            Spacer(minLength: 8)
            if let d = state.scanDate {
                Text("станом на " + MainView.stampFormatter.string(from: d)).font(.caption).foregroundStyle(.secondary).fixedSize()
            }
            Button { state.refreshChanges() } label: { Image(systemName: "arrow.triangle.2.circlepath") }
                .help("Оновити: дочитати лише папки, що змінились (⌘R)")
                .keyboardShortcut("r", modifiers: .command)
            Button { state.reset() } label: { Label("Нове сканування", systemImage: "arrow.clockwise") }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .panel(14)
    }

    static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "uk_UA")
        f.doesRelativeDateFormatting = true
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    private var crumbs: [Node] {
        var list: [Node] = []
        var n = state.focus
        while let c = n { list.append(c); n = c.parent }
        return list.reversed()
    }

    private var accessBanner: some View {
        HStack {
            Image(systemName: "lock.fill").foregroundStyle(.orange)
            Text("Недоступних папок: \(state.unreadable). Їхній розмір не враховано — надайте «Повний доступ до диска» і перескануйте.")
                .font(.callout).lineLimit(2)
            Spacer()
            Button("Відкрити параметри") { state.openFullDiskAccessSettings() }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            if state.basket.isEmpty {
                Image(systemName: dropping ? "tray.and.arrow.down.fill" : "info.circle").foregroundStyle(.secondary)
                Text(state.notice ?? "⌘-клік або кошик — позначити; можна перетягувати сюди.")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                if state.canUndo {
                    Button { state.undoDelete() } label: { Label("Скасувати видалення", systemImage: "arrow.uturn.backward") }
                        .fixedSize()
                        .transition(.scale.combined(with: .opacity))
                }
                if !state.canUndo && state.notice == nil {
                    Text(String(format: "Файлів: %d · %.0f с", state.progFiles, state.scanSeconds))
                        .font(.caption).foregroundStyle(.tertiary).fixedSize()
                }
                Button { state.askEmptyTrash = true } label: { Label("Спорожнити Кошик…", systemImage: "trash.slash") }
                    .fixedSize()
            } else {
                Image(systemName: "trash.fill").foregroundStyle(.red).symbolEffect(.bounce, value: state.basket.count)
                Text("Позначено: \(state.basket.count) · \(fmt(state.basketSize))").font(.headline).monospacedDigit()
                    .contentTransition(.numericText())
                Spacer()
                Button("Переглянути") { withAnimation(.spring(duration: 0.3)) { state.tab = .basket } }
                Button("Скинути") { state.clearBasket() }
                Button { state.askDelete = true } label: { Label("Очистити \(fmt(state.basketSize))…", systemImage: "trash") }
                    .buttonStyle(.borderedProminent).tint(.red).keyboardShortcut(.delete, modifiers: .command)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .panel(14)
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.red.opacity(dropping ? 0.8 : 0), lineWidth: 2))
        .animation(.spring(duration: 0.3), value: state.basket.count)
        .animation(.easeOut(duration: 0.15), value: dropping)
        .onDrop(of: [UTType.fileURL], isTargeted: $dropping) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let u = url { DispatchQueue.main.async { state.mark(path: u.path) } }
                }
            }
            return true
        }
    }
}

// MARK: Бічна панель

struct SidePanel: View {
    @ObservedObject var state: AppState
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(TabInfo.title(state.tab)).font(.title3.weight(.semibold))
                Spacer()
                if state.tab == .folder, let f = state.focus {
                    Text("\(f.children.count) об'єктів · \(fmt(f.size))").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            Divider()
            Group {
                switch state.tab {
                case .folder: folderList
                case .top: filesList
                case .dupes: dupList
                case .changes: changesList
                case .apps: AppsTab(state: state, model: state.apps)
                case .xcode: XcodeTab(state: state, model: state.xcode)
                case .quick: quickList
                case .system: SystemTab(state: state, model: state.system, space: state.space)
                case .basket: basketList
                case .log: LogTab(state: state, log: DeletionLog.shared)
                case .settings: SettingsTab(state: state, auto: state.auto)
                }
            }
            .id(state.tab)
            .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 10)), removal: .opacity))
        }
        .panel(18)
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }

    private var hoverTop: Node? {
        guard let f = state.focus else { return nil }
        var n = state.hoverNode
        while let c = n {
            if c.parent === f { return c }
            n = c.parent
        }
        return nil
    }

    /// Рядок «Виділити все / Зняти виділення» над списком.
    private func selectBar(_ caption: String = "", all: (() -> Void)?, none: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 4)
            if let all = all { Button("Виділити все", action: all).controlSize(.small) }
            Button("Зняти виділення", action: none).controlSize(.small)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
    }

    private func empty(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(30).frame(maxWidth: .infinity)
    }

    private var folderList: some View {
        let focus = state.focus
        let top = hoverTop
        return VStack(spacing: 0) {
            selectBar("Позначення для видалення", all: { if let f = focus { state.mark(all: f.children) } },
                      none: { if let f = focus { state.unmark(all: f.children) } })
            Divider()
            ScrollViewReader { proxy in
            ScrollView {
            LazyVStack(spacing: 2) {
                if let f = focus {
                    if f.children.isEmpty { empty(f.unreadable ? "Немає доступу до цієї папки" : "Папка порожня") }
                    ForEach(f.children, id: \.id) { n in
                        NodeRow(state: state, node: n, total: f.size, hue: state.hues[ObjectIdentifier(n)],
                                highlighted: top === n) {
                            if n.isDir { state.setFocus(n) } else if n.isAggregate { state.expand(n) }
                        }
                    }
                }
            }
            .padding(6)
        }
        .id(focus.map { ObjectIdentifier($0) })
        .onChange(of: state.selectedNode.map { ObjectIdentifier($0) }) { _, id in
            if let id = id { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) } }
        }
            }
        }
    }

    private var filesList: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Пошук за назвою по всьому диску (Enter)", text: $state.searchText)
                        .textFieldStyle(.plain)
                        .focused($searchFocused)
                        .onSubmit { state.submitSearch(); searchFocused = false }
                        .onChange(of: state.focusSearch) { _, _ in
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { searchFocused = true }
                        }
                        .onAppear { if state.focusSearch > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { searchFocused = true } } }
                    if !state.appliedSearch.isEmpty || !state.searchText.isEmpty {
                        Button { state.searchText = ""; state.submitSearch() } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.borderless)
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
                HStack(spacing: 6) {
                    Picker("", selection: $state.filterKind) {
                        Text("Усі типи").tag(FileKind?.none)
                        ForEach(FileKind.allCases.filter { $0 != .other }) { k in Text(k.title).tag(FileKind?.some(k)) }
                        Text(FileKind.other.title).tag(FileKind?.some(.other))
                    }.labelsHidden().fixedSize()
                    Picker("", selection: $state.filterAge) {
                        ForEach(AgeFilter.allCases) { a in Text(a.title).tag(a) }
                    }.labelsHidden().fixedSize()
                    Picker("", selection: $state.sortMode) {
                        Text("За розміром").tag(AppState.SortMode.size)
                        Text("Спершу нові").tag(AppState.SortMode.newest)
                        Text("Спершу старі").tag(AppState.SortMode.oldest)
                        Text("За назвою").tag(AppState.SortMode.name)
                    }.labelsHidden().fixedSize()
                    Spacer()
                }
                HStack {
                    Text(state.appliedSearch.isEmpty ? "Файли від 1 МБ" : "Знайдено за «\(state.appliedSearch)»")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text("\(state.shownCount) · \(fmt(state.shownTotal))").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    Button("Виділити все") { state.mark(all: state.shownFiles) }.controlSize(.small)
                        .help("Позначає всі файли, показані у списку нижче")
                    Button("Зняти виділення") { state.unmark(all: state.shownFiles) }.controlSize(.small)
                }
            }
            .padding(10)
            Divider()
            ScrollView {
                LazyVStack(spacing: 2) {
                    if state.shownFiles.isEmpty { empty("За цим запитом нічого не знайдено") }
                    ForEach(state.shownFiles, id: \.id) { n in
                        NodeRow(state: state, node: n, total: state.shownFiles.first?.size ?? 0,
                                showPath: true, showDate: true) { state.showInDiagram(n) }
                    }
                    if state.shownCount > state.shownFiles.count {
                        Text("Показано \(state.shownFiles.count) із \(state.shownCount)").font(.caption)
                            .foregroundStyle(.secondary).padding(10)
                    }
                }
                .padding(6)
            }
        }
    }

    private var dupList: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                Picker("", selection: $state.dupMode) {
                    Text("Точні копії").tag(AppState.DupMode.exact)
                    Text("Схожі фото").tag(AppState.DupMode.similar)
                    Text("Схожі відео").tag(AppState.DupMode.videos)
                }
                .pickerStyle(.segmented).labelsHidden()
                HStack(spacing: 8) {
                    switch state.dupPhase {
                    case .idle:
                        Text(state.dupMode == .exact ? "Однакові файли від 1 МБ"
                             : (state.dupMode == .similar ? "Майже однакові знімки від 1 МБ" : "Те саме відео в різній якості чи форматі"))
                            .font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Button("Знайти") { state.findDuplicates() }.buttonStyle(.borderedProminent)
                    case .running:
                        ProgressView().controlSize(.small)
                        Text(state.dupProgress).font(.callout).monospacedDigit().lineLimit(1)
                        Spacer()
                        Button("Скасувати") { state.cancelDuplicates() }
                    case .done:
                        Text("Груп: \(state.dupGroups.count) · зайве: \(fmt(state.dupWasted))").font(.callout).monospacedDigit()
                        Spacer()
                        Button { state.findDuplicates() } label: { Image(systemName: "arrow.clockwise") }.help("Шукати знову")
                        Button("Виділити всі копії") { state.markAllCopies() }.disabled(state.dupGroups.isEmpty)
                            .help("У кожній групі лишається перший файл, решта позначається для видалення")
                        Button("Зняти виділення") { state.unmark(all: state.dupGroups.flatMap { $0 }) }
                            .disabled(state.dupGroups.isEmpty)
                    }
                }
            }
            .padding(10)
            Divider()
            ScrollView {
                LazyVStack(spacing: 2) {
                    if state.dupPhase == .done && state.dupGroups.isEmpty { empty("Нічого не знайдено") }
                    if state.dupPhase == .idle {
                        empty(state.dupMode == .exact
                              ? "Файли порівнюються за повним вмістом, тож збіг точний. На великому диску це може тривати кілька хвилин."
                              : state.dupMode == .videos
                              ? "Відео вважаються схожими, якщо збігаються тривалість і кадр із початку ролика. Знаходить той самий ролик у різній якості чи форматі. Перегляньте групи оком перед видаленням."
                              : "Знімки порівнюються за зменшеним зображенням: знаходить серії майже однакових кадрів і ту саму картинку в різній якості. Перегляньте групи оком перед видаленням. Медіатека «Фото» не перевіряється.")
                    }
                    ForEach(Array(state.dupGroups.enumerated()), id: \.offset) { _, g in
                        HStack {
                            Text("\(g.count) × \(fmt(g[0].size))").font(.caption.weight(.semibold)).monospacedDigit()
                            Text("зайве \(fmt(g.dropFirst().reduce(Int64(0)) { $0 + $1.size }))").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Позначити копії") { state.markCopies(g) }.controlSize(.small)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                        ForEach(g, id: \.id) { n in
                            NodeRow(state: state, node: n, total: 0, showPath: true) { state.showInDiagram(n) }
                        }
                    }
                }
                .padding(6)
            }
        }
    }

    private static let sinceFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "uk_UA")
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    private var changesList: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                if let since = state.changesSince {
                    Text("Порівняно зі скануванням від \(Self.sinceFormatter.string(from: since))")
                        .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(8)
                    if state.changes.isEmpty { empty("Помітних змін (від 50 МБ) немає") }
                    ForEach(state.changes) { c in
                        HStack(spacing: 8) {
                            Image(systemName: c.delta > 0 ? "arrow.up.right.circle.fill" : "arrow.down.right.circle.fill")
                                .foregroundStyle(c.delta > 0 ? Color.red : Color.green)
                            VStack(alignment: .leading, spacing: 1) {
                                Text((c.path as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                                Text((c.path as NSString).deletingLastPathComponent).font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.head)
                            }
                            Spacer(minLength: 4)
                            VStack(alignment: .trailing, spacing: 1) {
                                Text((c.delta > 0 ? "+" : "−") + fmt(abs(c.delta))).font(.callout.weight(.semibold)).monospacedDigit()
                                    .foregroundStyle(c.delta > 0 ? Color.red : Color.green)
                                Text("тепер \(fmt(c.new))").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .contentShape(Rectangle())
                        .onTapGesture { if let n = state.node(at: c.path) { state.showInDiagram(n) } }
                    }
                } else {
                    empty("Тут з'явиться, які папки виросли чи зменшились. Потрібне ще одне сканування цієї ж області щонайменше через пів години після попереднього.")
                }
            }
            .padding(6)
        }
    }

    private var basketList: some View {
        VStack(spacing: 0) {
            selectBar(state.basket.isEmpty ? "" : "Позначено: \(state.basket.count) · \(fmt(state.basketSize))",
                      all: nil, none: { state.clearBasket() })
            Divider()
            ScrollView {
            LazyVStack(spacing: 2) {
                if state.basket.isEmpty {
                    empty("Нічого не позначено. Натисніть кошик біля файлу чи папки або перетягніть їх на нижню панель.")
                }
                ForEach(state.basket, id: \.id) { n in
                    NodeRow(state: state, node: n, total: state.basket.first?.size ?? 0, showPath: true) {
                        state.showInDiagram(n)
                    }
                }
            }
            .padding(6)
        }
        }
    }

    private var quickList: some View {
        let found = Suggestion.all.compactMap { s -> (Suggestion, Node)? in
            guard let n = state.node(at: s.path), n.size > 0 else { return nil }
            return (s, n)
        }.sorted { $0.1.size > $1.1.size }
        let safe = found.filter { $0.0.cleanContents }
        let review = found.filter { !$0.0.cleanContents }
        let now = Int64(Date().timeIntervalSince1970)
        return VStack(spacing: 0) {
            if let inside = state.cleanupPath.last {
                cleanupBrowser(inside)
            } else if state.cleanupGroupOpen {
                nodeModulesList(now: now)
            } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Text("Поставте галочки біля всього, що хочете прибрати, і натисніть «Очистити» внизу. Натисніть на рядок, щоб зайти всередину й вибрати окремі об'єкти.")
                        .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.top, 10)

                    HStack {
                        sectionTitle("Можна прибирати")
                        Spacer()
                        Button("Виділити все") { for (_, n) in safe { state.markContents(of: n) } }
                            .controlSize(.small).disabled(safe.isEmpty)
                        Button("Зняти виділення") { for (_, n) in safe { state.unmarkContents(of: n) } }
                            .controlSize(.small).disabled(safe.isEmpty).padding(.trailing, 10)
                    }
                    if safe.isEmpty { empty("У просканованій області кешів і тимчасових файлів не знайдено.") }
                    ForEach(safe, id: \.0.id) { s, n in
                        cleanupRow(icon: s.icon, title: s.title, detail: s.detail, size: n.size, node: n,
                                   checked: Binding(get: { state.isContentsMarked(n) },
                                                    set: { $0 ? state.markContents(of: n) : state.unmarkContents(of: n) }))
                    }

                    let modules = state.nodeModules
                    if !modules.isEmpty {
                        sectionTitle("node_modules")
                        let nodes = modules.map { $0.node }
                        let allOn = nodes.allSatisfy { state.isMarked($0) }
                        let total = nodes.reduce(Int64(0)) { $0 + $1.size }
                        HStack(spacing: 10) {
                            Toggle("", isOn: Binding(get: { allOn },
                                                     set: { on in if on { state.mark(all: nodes) } else { for n in nodes { state.setMarked(n, false) } } }))
                                .labelsHidden()
                            Image(systemName: "shippingbox.fill").frame(width: 22).foregroundStyle(allOn ? Color.red : Color.accentColor)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Усі node_modules · проєктів: \(modules.count)").fontWeight(.medium)
                                Text("Залежності Node.js; відновлюються командою npm install у папці проєкту")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer(minLength: 4)
                            Text(fmt(total)).font(.callout.weight(.semibold)).monospacedDigit().fixedSize()
                                .foregroundStyle(allOn ? Color.red : Color.primary)
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(allOn ? Color.red.opacity(0.10) : Color.clear)
                        .contentShape(Rectangle())
                        .onTapGesture { state.cleanupOpenGroup() }
                        .help("Натисніть, щоб побачити список проєктів")
                    }

                    let otherJunk = state.visibleJunk.filter { $0.node.name != "node_modules" }
                    if !otherJunk.isEmpty {
                        HStack {
                            sectionTitle("Інші службові папки проєктів")
                            Spacer()
                            Button("Позначити старші за 3 міс.") {
                                state.mark(all: otherJunk.filter { $0.projectTime > 0 && now - $0.projectTime > 90 * 86_400 }.map { $0.node })
                            }.controlSize(.small).padding(.trailing, 10)
                        }
                        ForEach(otherJunk.prefix(200)) { j in
                            cleanupRow(icon: "shippingbox",
                                       title: (j.node.parentPath as NSString).lastPathComponent + " · " + j.title,
                                       detail: ageText(now - j.projectTime, known: j.projectTime > 0) + " · " + j.node.parentPath,
                                       size: j.node.size, node: j.node,
                                       checked: Binding(get: { state.isMarked(j.node) },
                                                        set: { $0 ? state.mark(j.node) : state.unmark(j.node) }))
                        }
                    }

                    if !review.isEmpty {
                        sectionTitle("Перегляньте вручну")
                        Text("Тут можуть бути потрібні речі, тому галочки «все одразу» немає. Відкрийте папку оком і позначайте окремі об'єкти у вкладці «Вміст».")
                            .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.bottom, 4)
                        ForEach(review, id: \.0.id) { s, n in
                            cleanupRow(icon: s.icon, title: s.title, detail: s.detail, size: n.size, node: n, checked: nil)
                        }
                    }

                    sectionTitle("Мовні файли програм")
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Переклади програм мовами, якими ви не користуєтесь. Програми Apple та з App Store пропускаються. Обережно: після цього деякі програми можуть вимагати перевстановлення, а macOS може спитати дозвіл на зміну програм.")
                            .font(.caption).foregroundStyle(.secondary)
                        HStack {
                            if let l = state.languageJunk {
                                Text("Знайдено папок: \(l.count) · \(fmt(l.reduce(Int64(0)) { $0 + $1.size }))").font(.callout).monospacedDigit()
                                Spacer()
                                Button("Позначити") { state.mark(all: l) }.disabled(l.isEmpty)
                            } else {
                                Spacer()
                            }
                            Button(state.languageJunk == nil ? "Знайти" : "Шукати знову") { state.findLanguageJunk() }
                        }
                    }
                    .padding(.horizontal, 12).padding(.bottom, 12)
                }
            }
            }
            Divider()
            HStack(spacing: 8) {
                Text(state.basket.isEmpty ? "Нічого не позначено" : "Позначено: \(state.basket.count) · \(fmt(state.basketSize))")
                    .font(.callout.weight(.medium)).monospacedDigit().contentTransition(.numericText())
                Spacer()
                Button("Кошик macOS…") { state.askEmptyTrash = true }.help("Спорожнити Кошик")
                Button { state.askDelete = true } label: { Label("Очистити…", systemImage: "trash") }
                    .buttonStyle(.borderedProminent).tint(.red).disabled(state.basket.isEmpty)
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .animation(.spring(duration: 0.3), value: state.basket.count)
        }
    }

    /// Рядок очищення: галочка (якщо можна позначити цілком), назва, розмір і «око» для перегляду на діаграмі.
    private func cleanupRow(icon: String, title: String, detail: String, size: Int64, node: Node,
                            checked: Binding<Bool>?) -> some View {
        let on = checked?.wrappedValue ?? false
        let showing = state.focus === node
        return HStack(spacing: 10) {
            if let c = checked {
                Toggle("", isOn: c).labelsHidden()
            } else {
                Image(systemName: "hand.raised").foregroundStyle(.secondary).frame(width: 16)
            }
            Image(systemName: icon).frame(width: 22).foregroundStyle(on ? Color.red : Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.head)
            }
            Spacer(minLength: 4)
            Text(fmt(size)).font(.callout.weight(.semibold)).monospacedDigit().fixedSize()
                .foregroundStyle(on ? Color.red : Color.primary)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(on ? Color.red.opacity(0.10) : (showing ? Color.primary.opacity(0.07) : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture { state.cleanupEnter(node) }
        .help("Натисніть, щоб зайти всередину")
        .animation(.easeOut(duration: 0.15), value: on)
    }

    /// Список усіх node_modules: галочка на кожен проєкт, можна зайти всередину.
    private func nodeModulesList(now: Int64) -> some View {
        let modules = state.nodeModules
        let nodes = modules.map { $0.node }
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button { state.cleanupBack() } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(CircleIconButtonStyle()).help("Назад")
                Button("Очищення") { state.cleanupHome() }.buttonStyle(.plain).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                Text("node_modules").fontWeight(.semibold)
                Spacer(minLength: 4)
                Text(fmt(nodes.reduce(Int64(0)) { $0 + $1.size })).font(.caption).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                Button("Старші за 3 міс.") {
                    state.mark(all: modules.filter { $0.projectTime > 0 && now - $0.projectTime > 90 * 86_400 }.map { $0.node })
                }.controlSize(.small).help("Позначити node_modules у проєктах, які не змінювали понад 3 місяці")
                Button("Виділити все") { state.mark(all: nodes) }.controlSize(.small)
                Button("Зняти виділення") { state.unmark(all: nodes) }.controlSize(.small)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    if modules.isEmpty { empty("Папок node_modules не лишилося") }
                    ForEach(modules) { j in
                        cleanupRow(icon: "shippingbox",
                                   title: (j.node.parentPath as NSString).lastPathComponent,
                                   detail: ageText(now - j.projectTime, known: j.projectTime > 0) + " · " + j.node.parentPath,
                                   size: j.node.size, node: j.node,
                                   checked: Binding(get: { state.isMarked(j.node) },
                                                    set: { state.setMarked(j.node, $0) }))
                            .help(j.node.path)
                    }
                }
            }
        }
    }

    /// Вміст папки всередині «Очищення»: окрема галочка на кожен об'єкт, можна заходити глибше.
    private func cleanupBrowser(_ folder: Node) -> some View {
        let items = folder.children
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button { state.cleanupBack() } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(CircleIconButtonStyle()).help("Назад")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        Button("Очищення") { state.cleanupHome() }.buttonStyle(.plain).foregroundStyle(.secondary)
                        if state.cleanupGroupOpen {
                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                            Button("node_modules") { state.cleanupOpenGroup() }.buttonStyle(.plain).foregroundStyle(.secondary)
                        }
                        ForEach(Array(state.cleanupPath.enumerated()), id: \.offset) { i, n in
                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                            Button((n.name as NSString).lastPathComponent) { state.cleanupJump(to: i) }.buttonStyle(.plain)
                                .fontWeight(n === folder ? .semibold : .regular)
                                .foregroundStyle(n === folder ? .primary : .secondary)
                        }
                    }
                }
                Spacer(minLength: 4)
                Text(fmt(folder.size)).font(.caption).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                Button("Виділити все") { state.mark(all: items) }.controlSize(.small)
                Button("Зняти виділення") { state.unmark(all: items) }.controlSize(.small)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    if items.isEmpty { empty(folder.unreadable ? "Немає доступу до цієї папки" : "Папка порожня") }
                    ForEach(items, id: \.id) { n in browserRow(n) }
                }
            }
            .id(ObjectIdentifier(folder))
        }
    }

    private func browserRow(_ n: Node) -> some View {
        let on = state.isMarked(n)
        let can = state.canDelete(n)
        return HStack(spacing: 10) {
            if n.isAggregate {
                Image(systemName: "doc.on.doc").foregroundStyle(.secondary).frame(width: 16)
            } else {
                Toggle("", isOn: Binding(get: { state.isMarked(n) }, set: { state.setMarked(n, $0) }))
                    .labelsHidden().disabled(!can)
            }
            Image(systemName: n.isDir ? "folder.fill" : "doc.fill").frame(width: 20)
                .foregroundStyle(on ? Color.red : (n.isDir ? Color.accentColor : Color.secondary))
            VStack(alignment: .leading, spacing: 1) {
                Text(n.name).lineLimit(1).truncationMode(.middle)
                if n.isAggregate {
                    Text("Багато дрібних файлів — розгорніть, щоб вибирати окремо").font(.caption).foregroundStyle(.secondary)
                } else {
                    let hint = FileHint.of(n)
                    HStack(spacing: 6) {
                        Text("● \(hint.level.label)").foregroundStyle(hint.level.color).fontWeight(.medium).fixedSize()
                        Text(n.parentPath).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    .font(.caption)
                    .help(n.path + "\n\n" + hint.text)
                }
            }
            Spacer(minLength: 4)
            Text(fmt(n.size)).font(.callout).monospacedDigit().fixedSize().foregroundStyle(on ? Color.red : Color.primary)
            if n.isAggregate {
                Button("Розгорнути") { state.expand(n) }.controlSize(.small)
            } else if n.isDir {
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            } else {
                Button { state.quickLook(n) } label: { Image(systemName: "eye") }.buttonStyle(.borderless).help("Швидкий перегляд")
            }
            Button { state.reveal(n) } label: { Image(systemName: "magnifyingglass") }.buttonStyle(.borderless).help("Показати у Finder")
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(on ? Color.red.opacity(0.10) : Color.clear)
        .overlay(Rectangle().stroke(Color.accentColor, lineWidth: state.selectedNode === n ? 2 : 0))
        .contentShape(Rectangle())
        .contextMenu {
            Button("Показати у Finder") { state.reveal(n) }
            if !n.isAggregate { Button("Ніколи не пропонувати видаляти") { state.exclude(n) } }
        }
        .onTapGesture {
            state.selectedNode = n
            if n.isDir { state.cleanupEnter(n) } else if !n.isAggregate && can { state.setMarked(n, !on) }
        }
        .onHover { inside in
            if inside { state.hoverNode = n } else if state.hoverNode === n { state.hoverNode = nil }
        }
        .animation(.easeOut(duration: 0.15), value: on)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.subheadline.weight(.semibold)).padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 4)
    }

    private func ageText(_ seconds: Int64, known: Bool) -> String {
        guard known else { return "вік невідомий" }
        let days = seconds / 86_400
        if days < 30 { return "проєкт змінювали нещодавно" }
        if days < 365 { return "проєкт не чіпали \(days / 30) міс." }
        return "проєкт не чіпали \(days / 365) р."
    }
}

extension Node {
    var id: ObjectIdentifier { ObjectIdentifier(self) }
}

struct NodeRow: View {
    @ObservedObject var state: AppState
    let node: Node
    let total: Int64
    var hue: Double? = nil
    var showPath = false
    var showDate = false
    var highlighted = false
    var onTap: () -> Void = {}
    @State private var hovering = false
    @State private var grown = false

    var body: some View {
        let marked = state.isMarked(node)
        let frac = total > 0 ? min(1, Double(node.size) / Double(total)) : 0
        let color: Color = marked ? .red : (hue.map { Color(hue: $0 * 0.92, saturation: 0.72, brightness: 0.85) } ?? .gray)
        HStack(spacing: 8) {
            Image(systemName: node.isDir ? "folder.fill" : (node.isAggregate ? "doc.on.doc" : "doc.fill"))
                .foregroundStyle(color).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(node.name).lineLimit(1).truncationMode(.middle).strikethrough(marked, color: .red)
                if showPath {
                    Text(showDate && node.time > 0 ? fmtMonth(node.time) + " · " + node.parentPath : node.parentPath)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    HintLine(hint: FileHint.of(node))
                }
            }
            Spacer(minLength: 4)
            Text(fmt(node.size)).font(.callout).monospacedDigit().fixedSize()
            if !showPath {
                Text(String(format: "%.1f%%", frac * 100)).font(.caption).foregroundStyle(.secondary)
                    .monospacedDigit().frame(width: 46, alignment: .trailing)
            }
            if node.isAggregate {
                Button("Розгорнути") { state.expand(node) }.controlSize(.small)
                    .help("Показати ці файли окремо, щоб їх можна було видаляти")
            } else if !node.isDir {
                Button { state.quickLook(node) } label: { Image(systemName: "eye") }
                    .buttonStyle(.borderless).help("Швидкий перегляд")
            }
            Button { state.reveal(node) } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(.borderless).help("Показати у Finder")
            Button { withAnimation(.spring(duration: 0.25)) { state.toggleMark(node) } } label: {
                Image(systemName: marked ? "trash.fill" : "trash").foregroundStyle(marked ? Color.red : Color.secondary)
                    .symbolEffect(.bounce, value: marked)
            }
            .buttonStyle(.borderless)
            .disabled(!state.canDelete(node) || (marked && !state.basket.contains { $0 === node }))
            .help(state.canDelete(node) ? (marked ? "Зняти позначку" : "Позначити для видалення")
                  : "Цей об'єкт захищено: системна папка або ваш виняток")
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(alignment: .leading) {
            GeometryReader { g in
                RoundedRectangle(cornerRadius: 8).fill(color.opacity(0.18))
                    .frame(width: max(0, g.size.width * (grown ? frac : 0)))
            }
        }
        .background((highlighted || hovering) ? Color.primary.opacity(highlighted ? 0.12 : 0.07) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor, lineWidth: state.selectedNode === node ? 2 : 0))
        .contentShape(Rectangle())
        .onTapGesture {
            if NSEvent.modifierFlags.contains(.command) {
                if state.canDelete(node) { state.toggleMark(node) }
            } else { state.selectedNode = node; onTap() }
        }
        .onHover { inside in
            hovering = inside
            if inside { state.hoverNode = node } else if state.hoverNode === node { state.hoverNode = nil }
        }
        .onAppear { withAnimation(.easeOut(duration: 0.45)) { grown = true } }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .onDrag {
            node.isAggregate ? NSItemProvider() : NSItemProvider(object: URL(fileURLWithPath: node.path) as NSURL)
        }
        .contextMenu {
            Button("Показати у Finder") { state.reveal(node) }
            if !node.isDir && !node.isAggregate { Button("Швидкий перегляд") { state.quickLook(node) } }
            if !node.isAggregate { Button("Показати на діаграмі") { state.showInDiagram(node) } }
            if state.canDelete(node) {
                Button(marked ? "Зняти позначку" : "Позначити для видалення") { state.toggleMark(node) }
            }
            Button("Скопіювати шлях") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(node.path, forType: .string)
            }
            if !node.isAggregate {
                Divider()
                if Exclusions.shared.isListed(node.path) {
                    Button("Прибрати з винятків") { Exclusions.shared.remove(node.path); state.version += 1 }
                } else {
                    Button("Ніколи не пропонувати видаляти") { state.exclude(node) }
                }
            }
        }
    }
}
