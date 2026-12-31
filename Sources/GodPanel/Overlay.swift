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

/// Everything drawn over the picture of the world itself: marks, the brush, the loop and the pull. Borders are the engine's veil.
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
        let around = CGRect(origin: .zero, size: size).insetBy(dx: -40, dy: -40)
        for m in session.view.marks where session.displays(m) { guard let p = host.project(m.at), around.contains(p) else { continue }
            if let to = m.to.flatMap(host.project) { arrow(&c, p, to, Color(rgb: m.colour)) }
            var x = p.x; let icon = Pictures.icon(m.icon), words = m.text.isEmpty ? nil : c.resolve(Text(m.text).font(.small.weight(.medium)).foregroundStyle(.white)), w = words?.measure(in: CGSize(width: 180, height: 40)) ?? .zero, whole = (icon == nil ? 0 : 16) + (words == nil ? 0 : w.width + (icon == nil ? 0 : 3))
            guard whole > 0 else { continue }; x -= whole / 2
            if words != nil { let plate = CGRect(x: x - 5, y: p.y - 10, width: whole + 10, height: max(20, w.height + 4)); c.fill(Path(roundedRect: plate, cornerRadius: 5), with: .color(.black.opacity(0.62))); c.fill(Path(CGRect(x: plate.minX + 5, y: plate.maxY - 2, width: plate.width - 10, height: 2)), with: .color(Color(rgb: m.colour))) }
            if let icon { c.withCGContext { g in g.interpolationQuality = .none; g.saveGState(); g.translateBy(x: x, y: p.y + 8); g.scaleBy(x: 1, y: -1); g.draw(icon, in: CGRect(x: 0, y: 0, width: 16, height: 16)); g.restoreGState() }; x += 19 }
            if let words { c.draw(words, in: CGRect(x: x, y: p.y - 8, width: w.width + 1, height: w.height)) } } }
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
            guard let picture = picture ?? draw() else { return }
            c.withCGContext { g in g.saveGState(); g.concatenate(flat); g.interpolationQuality = .none; g.translateBy(x: 0, y: CGFloat(picture.height)); g.scaleBy(x: 1, y: -1); g.draw(picture, in: CGRect(x: 0, y: 0, width: picture.width, height: picture.height)); g.restoreGState() }
            let o = session.view.origin
            for p in session.usher.dots(true) { let q = CGPoint(x: Double(p.x - o.x), y: Double(p.y - o.y)).applying(flat); c.fill(Path(CGRect(x: q.x - 0.75, y: q.y - 0.75, width: 1.5, height: 1.5)), with: .color(.white)) }
            if let m = session.host.middle() { let q = CGPoint(x: Double(m.x - o.x), y: Double(m.y - o.y)).applying(flat), r = CGRect(x: q.x - 11, y: q.y - 7, width: 22, height: 14); c.stroke(Path(r), with: .color(.black.opacity(0.5)), lineWidth: 3); c.stroke(Path(r), with: .color(Color(rgb: 0xF3CF55)), lineWidth: 1.5) } }
            .frame(width: width, height: height).contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in let p = g.location.applying(flat.inverted()), v = session.view; guard p.x >= 0, p.y >= 0, p.x < CGFloat(v.width), p.y < CGFloat(session.usher.land.depth) else { return }; session.go(to: v.origin + SIMD2(Float(p.x), Float(p.y))) })
            .onChange(of: session.view.ground, initial: true) { picture = draw() }
            .onChange(of: session.view.zones) { if session.layer != .none { picture = draw() } }
            .onChange(of: session.layer) { picture = draw() }
            .onDisappear { _ = session.usher.dots(false) }
            .accessibilityElement().accessibilityLabel("Map of the whole land") }
    private func draw() -> CGImage? { let v = session.view; var p = v.ground.map { $0 | 0xFF00_0000 }
        if session.layer != .none, p.count == v.zones.count { for i in p.indices where v.zones[i] != 0 { let a = p[i], b = v.zones[i]; p[i] = 0xFF00_0000 | (a >> 2 & 0x3F3F3F) + (b >> 1 & 0x7F7F7F) + (b >> 2 & 0x3F3F3F) } }
        return Pictures.image(p, v.width) } }
