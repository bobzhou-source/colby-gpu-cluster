import GodWorld
import simd
import SwiftUI

/// Tiles as one line around all of them, in places on the ground.
enum Outline {
    /// `width`: tiles to a row. Zero stands for nothing.
    static func zones(_ z: [UInt32], width: Int, origin: SIMD2<Float>) -> [(colour: UInt32, area: Path, edge: Path)] {
        guard width > 0, z.count % width == 0 else { return [] }; let depth = z.count / width; var areas: [UInt32: (Path, Path)] = [:]
        func at(_ x: Int, _ y: Int) -> UInt32 { x < 0 || y < 0 || x >= width || y >= depth ? 0 : z[y * width + x] }
        func p(_ x: Int, _ y: Int) -> CGPoint { CGPoint(x: Double(origin.x) + Double(x), y: Double(origin.y) + Double(y)) }
        for y in 0..<depth { var x = 0
            while x < width { let c = at(x, y); var e = x + 1; while e < width, at(e, y) == c { e += 1 }; defer { x = e }; guard c != 0 else { continue }
                var (area, edge) = areas[c] ?? (Path(), Path()); areas[c] = nil
                area.addRect(CGRect(x: p(x, y).x, y: p(x, y).y, width: Double(e - x), height: 1))
                edge.move(to: p(x, y)); edge.addLine(to: p(x, y + 1)); edge.move(to: p(e, y)); edge.addLine(to: p(e, y + 1))
                for side in [y, y + 1] { let other = side == y ? y - 1 : y + 1; var i = x; while i < e { guard at(i, other) != c else { i += 1; continue }; var j = i; while j < e, at(j, other) != c { j += 1 }; edge.move(to: p(i, side)); edge.addLine(to: p(j, side)); i = j } }
                areas[c] = (area, edge) } }
        return areas.map { ($0.key, $0.value.0, $0.value.1) }.sorted { $0.0 < $1.0 } }
    /// What the brush will touch.
    static func brush(_ b: Brush, at p: SIMD2<Float>) -> Path { let r = b.radius, n = 2 * r + 1, low = floor(p) - Float(r); var z = [UInt32](repeating: 0, count: n * n)
        for y in 0..<n { for x in 0..<n { let dx = x - r, dy = y - r, isIn = switch b.shape { case .square: true; case .round, .spray: dx * dx + dy * dy <= r * r + r / 2; case .diamond: abs(dx) + abs(dy) <= r }; if isIn { z[y * n + x] = 1 } } }
        return zones(z, width: n, origin: low).first?.edge ?? Path() }
}

/// Everything drawn over the picture of the world itself: borders, marks, the brush, the loop and the pull.
public struct GodOverlay: View { let session: GodSession, theme: GodTheme; @State private var zones: [(colour: UInt32, area: Path, edge: Path)] = []
    public init(_ s: GodSession, theme: GodTheme) { (session, self.theme) = (s, theme) }
    private var isNeeded: Bool { !session.view.zones.isEmpty || !session.view.marks.isEmpty || session.pointer != nil || !session.loop.isEmpty || !session.view.chosen.isEmpty }
    public var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !isNeeded)) { _ in Canvas { c, size in draw(&c, size) } }
            .onChange(of: session.view.zones, initial: true) { _, z in zones = session.layer == .none ? [] : Outline.zones(z, width: session.view.width, origin: session.view.origin) }
            .allowsHitTesting(false).accessibilityHidden(true) }
    private func draw(_ c: inout GraphicsContext, _ size: CGSize) { let host = session.host
        guard let o = host.project(.zero), let x = host.project(SIMD3(1, 0, 0)), let y = host.project(SIMD3(0, 1, 0)) else { return }
        // The view has no perspective, so three points tell where every tile lies.
        let flat = CGAffineTransform(a: x.x - o.x, b: x.y - o.y, c: y.x - o.x, d: y.y - o.y, tx: o.x, ty: o.y)
        if session.layer != .none { for z in zones { c.fill(z.area.applying(flat), with: .color(Color(rgb: z.colour).opacity(0.22))); c.stroke(z.edge.applying(flat), with: .color(Color(rgb: z.colour)), lineWidth: 1.5) } }
        let brass = Color(rgb: 0xF3CF55)
        for place in session.view.chosenPlaces {
            guard let p = host.project(place) else { continue }
            let ring = Path(ellipseIn: CGRect(x: p.x - 6, y: p.y - 3, width: 12, height: 6))
            c.stroke(ring, with: .color(.black.opacity(0.6)), lineWidth: 3)
            c.stroke(ring, with: .color(brass), lineWidth: 1.5)
        }
        if let p = session.pointer, let power = session.power, session.view.driven.isEmpty { switch power.use {
            case .brush, .basket, .hold: let ring = Outline.brush(session.brush, at: p).applying(flat); c.stroke(ring, with: .color(.black.opacity(0.45)), lineWidth: 3); c.stroke(ring, with: .color(brass), lineWidth: 1.5)
            default: let ring = Outline.brush(Brush(radius: 0), at: p).applying(flat); c.stroke(ring, with: .color(.black.opacity(0.45)), lineWidth: 3); c.stroke(ring, with: .color(brass), lineWidth: 1.5) } }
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
