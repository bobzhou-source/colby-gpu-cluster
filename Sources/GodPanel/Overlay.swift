import GodWorld
import simd
import SwiftUI

/// The tiles the brush will touch, as one line around all of them.
enum Outline {
    static func brush(_ b: Brush, at p: SIMD2<Float>) -> Path { let r = b.radius, low = floor(p); var edge = Path()
        func isIn(_ x: Int, _ y: Int) -> Bool { switch b.shape { case .square: max(abs(x), abs(y)) <= r; case .round, .spray: x * x + y * y <= r * r + r / 2; case .diamond: abs(x) + abs(y) <= r } }
        func at(_ x: Int, _ y: Int) -> CGPoint { CGPoint(x: Double(low.x) + Double(x), y: Double(low.y) + Double(y)) }
        func line(_ a: CGPoint, _ z: CGPoint) { edge.move(to: a); edge.addLine(to: z) }
        for y in -r...r { for x in -r...r where isIn(x, y) {
            if !isIn(x - 1, y) { line(at(x, y), at(x, y + 1)) }; if !isIn(x + 1, y) { line(at(x + 1, y), at(x + 1, y + 1)) }
            if !isIn(x, y - 1) { line(at(x, y), at(x + 1, y)) }; if !isIn(x, y + 1) { line(at(x, y + 1), at(x + 1, y + 1)) } } }
        return edge }
}

/// Projected names and icons share one collision map.
struct MapLabels {
    let bounds: CGRect, tile: CGFloat
    private(set) var occupied: [CGRect] = []
    private var far: Bool { tile < 8 }
    private func priority(_ kind: Mark.Kind) -> Int {
        switch kind {
        case .king, .capture, .battle: 0
        case .name, .favourite: 1
        case .leader, .army, .fight: 2
        default: 3
        }
    }
    func ordered(_ visible: [(Mark, CGPoint)]) -> [(Mark, CGPoint)] {
        var villages: [Ref: String] = [:]
        for (m, _) in visible where m.kind == .name && m.village != 0 { villages[m.village] = m.text }
        var combined = Set<Ref>()
        var result: [(Mark, CGPoint)] = []
        for (m, p) in visible where m.kind == .king {
            var king = m
            if let name = villages[m.village], combined.insert(m.village).inserted { king.text = name + "\n" + m.text }
            result.append((king, p))
        }
        for (m, p) in visible where m.kind != .king {
            if m.kind == .name && combined.contains(m.village) || far && priority(m.kind) > 1 { continue }
            result.append((m, p))
        }
        func distance(_ p: CGPoint) -> CGFloat { let x = p.x - bounds.midX, y = p.y - bounds.midY; return x * x + y * y }
        result.sort { a, b in
            let x = priority(a.0.kind), y = priority(b.0.kind)
            return x != y ? x < y : distance(a.1) < distance(b.1)
        }
        return result
    }
    mutating func place(_ size: CGSize, near p: CGPoint) -> CGRect? {
        let x = max(bounds.minX, min(bounds.maxX - size.width, p.x - size.width / 2))
        let base = CGRect(x: x, y: p.y - size.height / 2, width: size.width, height: size.height)
        for step in 0...(far ? 0 : 2) {
            let dy = max(size.height, 36) + 4
            let rect = base.offsetBy(dx: 0, dy: step == 0 ? 0 : step == 1 ? -dy : dy)
            guard bounds.contains(rect), !occupied.contains(where: { $0.intersects(rect) }) else { continue }
            occupied.append(rect.insetBy(dx: far ? -46 : -4, dy: far ? -36 : -3))
            return rect
        }
        return nil
    }
}

public struct GodOverlay: View { let session: GodSession, theme: GodTheme
    public init(_ s: GodSession, theme: GodTheme) { (session, self.theme) = (s, theme) }
    private var isNeeded: Bool { !session.view.marks.isEmpty || session.pointer != nil || !session.loop.isEmpty || !session.view.chosen.isEmpty }
    public var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !isNeeded)) { _ in Canvas { c, size in draw(&c, size) } }
            .allowsHitTesting(false).accessibilityHidden(true) }
    private func draw(_ c: inout GraphicsContext, _ size: CGSize) { let host = session.host
        guard let o = host.project(.zero), let x = host.project(SIMD3(1, 0, 0)), let y = host.project(SIMD3(0, 1, 0)) else { return }
        // The view has no perspective, so three points tell where every tile lies.
        let flat = CGAffineTransform(a: x.x - o.x, b: x.y - o.y, c: y.x - o.x, d: y.y - o.y, tx: o.x, ty: o.y)
        let brass = Color(rgb: 0xF3CF55)
        for place in session.view.chosenPlaces {
            guard let p = host.project(place) else { continue }
            let ring = Path(ellipseIn: CGRect(x: p.x - 6, y: p.y - 3, width: 12, height: 6))
            c.stroke(ring, with: .color(.black.opacity(0.6)), lineWidth: 3)
            c.stroke(ring, with: .color(brass), lineWidth: 1.5)
        }
        if let p = session.pointer, let power = session.power, session.view.driven.isEmpty { switch power.use {
            case .brush, .basket, .hold: let ring = Outline.brush(session.brush, at: p).applying(flat); c.stroke(ring, with: .color(.black.opacity(0.45)), lineWidth: 3); c.stroke(ring, with: .color(brass), lineWidth: 1.5)
            default: let ring = Outline.brush(power.id == "hand.copy" ? session.brush : Brush(radius: 0), at: p).applying(flat); c.stroke(ring, with: .color(.black.opacity(0.45)), lineWidth: 3); c.stroke(ring, with: .color(brass), lineWidth: 1.5) } }
        if let a = session.first, let b = session.pointer { line(&c, [a, b], flat, brass, isDashed: true) }
        if session.loop.count > 1 { line(&c, session.loop + [session.loop[0]], flat, brass, isDashed: true) }
        if let (a, b) = session.pull { line(&c, [a, b], flat, brass); line(&c, [a, a + (a - b)], flat, Color(rgb: 0xF4F1E6), isDashed: true) }
        if session.held > 0, let p = session.pointerAt { let r = CGRect(x: p.x - 16, y: p.y - 16, width: 32, height: 32); c.stroke(Path(ellipseIn: r), with: .color(.black.opacity(0.4)), lineWidth: 5); c.stroke(Path { $0.addArc(center: p, radius: 16, startAngle: .degrees(-90), endAngle: .degrees(-90 + Double(min(1, session.held / 4)) * 360), clockwise: false) }, with: .color(brass), lineWidth: 3) }
        labels(&c, size)
    }
    private func labels(_ c: inout GraphicsContext, _ size: CGSize) {
        let host = session.host, bounds = CGRect(origin: .zero, size: size)
        guard !session.view.marks.isEmpty, let o = host.project(.zero), let x = host.project([1, 0, 0]) else { return }
        let tile = hypot(x.x - o.x, x.y - o.y)
        var visible: [(Mark, CGPoint)] = []
        for m in session.view.marks where session.displays(m) {
            guard let p = host.project(m.at), bounds.contains(p) else { continue }
            if let to = m.to.flatMap(host.project) { arrow(&c, p, to, Color(rgb: m.colour)) }
            if !m.text.isEmpty || !m.icon.isEmpty { visible.append((m, p)) }
        }
        var layout = MapLabels(bounds: bounds, tile: tile)
        for (m, p) in layout.ordered(visible) {
            let icon = Pictures.icon(m.icon), words = m.text.isEmpty ? nil : c.resolve(Text(m.text).font(.small.weight(.medium)).foregroundStyle(.white))
            let w = words?.measure(in: CGSize(width: 200, height: 60)) ?? .zero
            let width = (icon == nil ? 0 : 16) + (words == nil ? 0 : ceil(w.width) + (icon == nil ? 0 : 3))
            guard width > 0, let plate = layout.place(CGSize(width: width + 10, height: max(20, ceil(w.height) + 6)), near: p) else { continue }
            var x = plate.minX + 5
            if words != nil { c.fill(Path(roundedRect: plate, cornerRadius: 5), with: .color(.black.opacity(0.62))); c.fill(Path(CGRect(x: x, y: plate.maxY - 2, width: width, height: 2)), with: .color(Color(rgb: m.colour))) }
            if let icon { c.withCGContext { g in g.interpolationQuality = .none; g.saveGState(); g.translateBy(x: x, y: plate.midY + 8); g.scaleBy(x: 1, y: -1); g.draw(icon, in: CGRect(x: 0, y: 0, width: 16, height: 16)); g.restoreGState() }; x += 19 }
            if let words { c.draw(words, in: CGRect(x: x, y: plate.minY + 2, width: ceil(w.width) + 1, height: ceil(w.height))) }
        }
    }
    private func line(_ c: inout GraphicsContext, _ p: [SIMD2<Float>], _ t: CGAffineTransform, _ colour: Color, isDashed: Bool = false) { var path = Path(); path.addLines(p.map { CGPoint(x: Double($0.x), y: Double($0.y)).applying(t) }); c.stroke(path, with: .color(.black.opacity(0.4)), style: .init(lineWidth: 4, lineCap: .round, lineJoin: .round)); c.stroke(path, with: .color(colour), style: .init(lineWidth: 2, lineCap: .round, lineJoin: .round, dash: isDashed ? [6, 5] : [])) }
    private func arrow(_ c: inout GraphicsContext, _ a: CGPoint, _ b: CGPoint, _ colour: Color) { let d = CGVector(dx: b.x - a.x, dy: b.y - a.y), n = hypot(d.dx, d.dy); guard n > 8 else { return }; let u = CGVector(dx: d.dx / n, dy: d.dy / n)
        var p = Path(); p.move(to: a); p.addLine(to: b); p.move(to: CGPoint(x: b.x - u.dx * 8 - u.dy * 5, y: b.y - u.dy * 8 + u.dx * 5)); p.addLine(to: b); p.addLine(to: CGPoint(x: b.x - u.dx * 8 + u.dy * 5, y: b.y - u.dy * 8 - u.dx * 5)); c.stroke(p, with: .color(.black.opacity(0.35)), lineWidth: 4); c.stroke(p, with: .color(colour), lineWidth: 2) }
}

/// The whole land, small, lying as the scene lies; a click goes there.
struct MapView: View { let session: GodSession, width: CGFloat; @Environment(\.god) private var god; @State private var picture: CGImage?
    private var height: CGFloat { width * 0.62 }
    /// From tiles to the picture.
    private var flat: CGAffineTransform { let v = session.view, w = max(1, CGFloat(v.width)), d = max(1, CGFloat(v.ground.isEmpty ? v.zones.count : v.ground.count) / w), k = width / (w + d), l = height / (w + d); return CGAffineTransform(a: k, b: l, c: -k, d: l, tx: d * k, ty: 0) }
    var body: some View {
        Canvas { c, _ in
            guard let picture else { return }
            c.withCGContext { g in g.saveGState(); g.concatenate(flat); g.interpolationQuality = .none; g.translateBy(x: 0, y: CGFloat(picture.height)); g.scaleBy(x: 1, y: -1); g.draw(picture, in: CGRect(x: 0, y: 0, width: picture.width, height: picture.height)); g.restoreGState() }
            let o = session.view.origin
            for p in session.usher.dots(true) { let q = CGPoint(x: Double(p.x - o.x), y: Double(p.y - o.y)).applying(flat); c.fill(Path(CGRect(x: q.x - 0.75, y: q.y - 0.75, width: 1.5, height: 1.5)), with: .color(.white)) }
            if let m = session.host.middle() { let q = CGPoint(x: Double(m.x - o.x), y: Double(m.y - o.y)).applying(flat), r = CGRect(x: q.x - 11, y: q.y - 7, width: 22, height: 14); c.stroke(Path(r), with: .color(.black.opacity(0.5)), lineWidth: 3); c.stroke(Path(r), with: .color(Color(rgb: 0xF3CF55)), lineWidth: 1.5) } }
            .frame(width: width, height: height).contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in let p = g.location.applying(flat.inverted()), v = session.view; guard p.x >= 0, p.y >= 0, p.x < CGFloat(v.width), p.y < CGFloat(session.usher.land.depth) else { return }; session.go(to: v.origin + SIMD2(Float(p.x), Float(p.y))) })
            .onChange(of: session.view.ground, initial: true) { draw() }.onChange(of: session.view.zones) { draw() }
            .onDisappear { _ = session.usher.dots(false) }
            .accessibilityElement().accessibilityLabel("Map of the whole land") }
    private func draw() { let v = session.view; var p = v.ground.map { $0 | 0xFF00_0000 }
        if session.layer != .none, p.count == v.zones.count { for i in p.indices where v.zones[i] != 0 { let a = p[i], b = v.zones[i]; p[i] = 0xFF00_0000 | (a >> 2 & 0x3F3F3F) + (b >> 1 & 0x7F7F7F) + (b >> 2 & 0x3F3F3F) } }
        picture = Pictures.image(p, v.width) } }
