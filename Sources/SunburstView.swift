import SwiftUI

struct SunburstGeo {
    let center: CGPoint
    let r0: CGFloat
    let ringW: CGFloat
    init(_ size: CGSize) {
        center = CGPoint(x: size.width / 2, y: size.height / 2)
        let R = max(80, min(size.width, size.height) / 2 - 22)
        r0 = R * 0.27
        ringW = (R - r0) / CGFloat(Sunburst.maxDepth)
    }
}

/// Саме малювання кілець; progress 0…1 анімує «розкриття» діаграми.
struct SunburstCanvas: View, Animatable {
    var progress: Double
    let segs: [Seg]
    let hover: Node?
    let isMarked: (Node) -> Bool
    let background: Color

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Canvas { ctx, size in
            let g = SunburstGeo(size)
            let start = -Double.pi / 2
            let sweep = min(1, progress * 1.12)
            for seg in segs {
                let ringP = max(0, min(1, progress * 1.6 - Double(seg.depth - 1) * 0.14))
                guard ringP > 0.01 else { continue }
                let eased = 1 - pow(1 - ringP, 3)
                let isHover = seg.node != nil && seg.node === hover
                let rIn = g.r0 + CGFloat(seg.depth - 1) * g.ringW
                let rOut = rIn + g.ringW * CGFloat(eased) + (isHover ? 6 : 0)
                let a0 = start + seg.a0 * sweep, a1 = start + seg.a1 * sweep
                var path = Path()
                path.addArc(center: g.center, radius: rOut, startAngle: .radians(a0), endAngle: .radians(a1), clockwise: false)
                path.addArc(center: g.center, radius: rIn, startAngle: .radians(a1), endAngle: .radians(a0), clockwise: true)
                path.closeSubpath()
                ctx.opacity = eased
                ctx.fill(path, with: .color(Sunburst.color(seg)))
                if let n = seg.node {
                    if isMarked(n) { ctx.fill(path, with: .color(Color.red.opacity(0.62))) }
                    if let h = hover, h === n || isAncestor(h, of: n) {
                        ctx.fill(path, with: .color(Color.white.opacity(h === n ? 0.32 : 0.16)))
                    }
                }
                ctx.stroke(path, with: .color(background), lineWidth: 1.2)
            }
            ctx.opacity = max(0, progress * 2 - 1)
            for seg in segs where seg.depth <= 3 {
                guard let n = seg.node, !n.isAggregate, g.ringW >= 16 else { continue }
                let rMid = g.r0 + (CGFloat(seg.depth) - 0.5) * g.ringW
                let span = seg.a1 - seg.a0
                let avail = span >= Double.pi ? Double(rMid) * 1.6 : 2 * Double(rMid) * sin(span / 2) * 0.82
                let maxChars = Int(avail / 6.4)
                guard maxChars >= 4 else { continue }
                let name = n.name.count > maxChars ? String(n.name.prefix(maxChars - 1)) + "…" : n.name
                let mid = start + (seg.a0 + seg.a1) / 2
                let pt = CGPoint(x: g.center.x + rMid * CGFloat(cos(mid)), y: g.center.y + rMid * CGFloat(sin(mid)))
                ctx.draw(Text(name).font(.system(size: 10.5, weight: .semibold)).foregroundColor(Color.black.opacity(0.72)), at: pt)
            }
        }
    }

    private func isAncestor(_ a: Node, of n: Node) -> Bool {
        var p = n.parent
        var count = 0
        while let c = p, count < Sunburst.maxDepth {
            if c === a { return true }
            p = c.parent
            count += 1
        }
        return false
    }
}

struct SunburstView: View {
    @ObservedObject var state: AppState
    @State private var progress: Double = 0
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { proxy in
            let g = SunburstGeo(proxy.size)
            ZStack {
                SunburstCanvas(progress: progress, segs: state.segs, hover: state.hoverNode,
                               isMarked: { state.isMarked($0) },
                               background: scheme == .dark ? Color(red: 0.07, green: 0.08, blue: 0.12) : Color.white)
                    .shadow(color: .black.opacity(scheme == .dark ? 0.45 : 0.18), radius: 18, y: 8)
                Circle()
                    .fill(.ultraThinMaterial)
                    .overlay(Circle().stroke(Color.primary.opacity(0.12), lineWidth: 1))
                    .frame(width: g.r0 * 2 - 8, height: g.r0 * 2 - 8)
                    .scaleEffect(0.6 + 0.4 * min(1, progress * 1.5))
                    .position(g.center)
                    .allowsHitTesting(false)
                centerLabel
                    .frame(width: g.r0 * 1.6, height: g.r0 * 1.4)
                    .position(g.center)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p):
                    let seg = hit(p, g)
                    let n = seg?.node
                    if state.hoverNode !== n { state.hoverNode = n }
                    let other = (seg != nil && n == nil) ? seg?.size : nil
                    if state.hoverOther != other { state.hoverOther = other }
                    if let n = n, state.menuTarget !== n { state.menuTarget = n }
                case .ended:
                    if state.hoverNode != nil { state.hoverNode = nil }
                    if state.hoverOther != nil { state.hoverOther = nil }
                }
            }
            .onTapGesture { p in
                let d = hypot(p.x - g.center.x, p.y - g.center.y)
                if d < g.r0 { state.goUp(); return }
                guard let n = hit(p, g)?.node else { return }
                if NSEvent.modifierFlags.contains(.command) {
                    if state.canDelete(n) { state.toggleMark(n) }
                } else if n.isDir { state.setFocus(n) } else if state.canDelete(n) { state.toggleMark(n) }
            }
            .onDrag {
                guard let n = state.menuTarget, !n.isAggregate else { return NSItemProvider() }
                return NSItemProvider(object: URL(fileURLWithPath: n.path) as NSURL)
            }
            .contextMenu {
                if let n = state.menuTarget {
                    Text(n.name)
                    if n.isDir { Button("Відкрити на діаграмі") { state.setFocus(n) } }
                    Button("Показати у Finder") { state.reveal(n) }
                    if !n.isDir && !n.isAggregate { Button("Швидкий перегляд") { state.quickLook(n) } }
                    if state.canDelete(n) {
                        Button(state.isMarked(n) ? "Зняти позначку" : "Позначити для видалення") { state.toggleMark(n) }
                    }
                }
            }
        }
        .onAppear { replay() }
        .onChange(of: state.focus.map { ObjectIdentifier($0) }) { _, _ in replay() }
    }

    private func replay() {
        progress = 0
        withAnimation(.spring(duration: 0.75, bounce: 0.12)) { progress = 1 }
    }

    private var centerLabel: some View {
        VStack(spacing: 3) {
            if let n = state.hoverNode, let f = state.focus {
                Text(n.name).font(.headline).lineLimit(2).multilineTextAlignment(.center)
                Text(fmt(n.size)).font(.title3.weight(.semibold)).monospacedDigit()
                if f.size > 0 {
                    Text(String(format: "%.1f%%", Double(n.size) / Double(f.size) * 100))
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else if let o = state.hoverOther {
                Text("Інше").font(.headline)
                Text(fmt(o)).font(.title3.weight(.semibold)).monospacedDigit()
                Text("дрібні об'єкти").font(.caption).foregroundStyle(.secondary)
            } else if let f = state.focus {
                Text(f.parent == nil && f.name == "/" ? "Весь диск" : (f.name as NSString).lastPathComponent)
                    .font(.headline).lineLimit(2).multilineTextAlignment(.center)
                Text(fmt(f.size)).font(.title2.weight(.bold)).monospacedDigit()
                    .contentTransition(.numericText())
                if f.parent != nil {
                    Label("вгору", systemImage: "arrow.up").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("файлів: \(f.fileCount)").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .minimumScaleFactor(0.6)
        .animation(.easeOut(duration: 0.15), value: state.hoverNode.map { ObjectIdentifier($0) })
    }

    private func hit(_ p: CGPoint, _ g: SunburstGeo) -> Seg? {
        let dx = Double(p.x - g.center.x), dy = Double(p.y - g.center.y)
        let r = CGFloat((dx * dx + dy * dy).squareRoot())
        guard r >= g.r0 else { return nil }
        let depth = Int((r - g.r0) / g.ringW) + 1
        guard depth <= Sunburst.maxDepth else { return nil }
        var ang = atan2(dy, dx) + Double.pi / 2
        if ang < 0 { ang += 2 * Double.pi }
        return state.segs.first { $0.depth == depth && $0.a0 <= ang && ang < $0.a1 }
    }
}
