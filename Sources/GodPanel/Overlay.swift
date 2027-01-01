import GodWorld
import simd
import SwiftUI

import VoxelEngine
import WorldSim

/// The same ray is used for the silhouette and for picking, in the figure's own texels.
@MainActor enum Silhouette {
    typealias Crowd = ((Int, CrowdBody, SIMD3<Float>) -> Void) -> Void
    struct Hit { var seat: Usher.Seat, body: CrowdBody, feet: SIMD3<Float> }
    struct Pose {
        var key: String, boxes: [Box], way: Int, cloth = SIMD2<UInt32>.zero, metal: UInt32 = 0
    }
    struct Sprite { let image: CGImage, offset: CGPoint }
    static var poses = Dictionary(Figures.costumes.map { (UInt16($0.kind) << 8 | UInt16($0.posture), $0) }, uniquingKeysWith: { a,_ in a })
    private static var cache: [String: Sprite] = [:]
    private static var cutJoints: [ModelID: SIMD3<Float>] = [:]
    static func scale(_ b: CrowdBody) -> Float { b.size == 0 ? 1 : Float(b.size) / 32 }
    static func pose(_ b: CrowdBody) -> Pose? {
        guard let kind = BodyKind(rawValue: b.kind) else { return nil }
        if kind == .limb {
            let part = Part(rawValue: b.health & 15)
            let half: SIMD3<Float> = part == .head ? [5,5,5] : part == .waist ? [10,7,5] : [7,3,3]
            let boxes = [Box(low: [-half.x,-half.y,0], high: [half.x,half.y,2*half.z], color: 0xb8856e, material: .matte),
                         Box(low: [-half.x-1,-half.y,0], high: [1-half.x,half.y,2*half.z], color: 0x8d2630, material: .matte)]
            return Pose(key: "part.\(b.health & 15).\(b.yaw >> 4)", boxes: boxes, way: Int(b.yaw >> 4))
        }
        let code = UInt16(b.kind) << 8 | UInt16(b.posture)
        guard let c = poses[code] ?? Pictures.costumes[b.kind], !c.frames.isEmpty else { return nil }
        let build = c.frames[Int(b.look >> 8) % c.frames.count]; guard !build.isEmpty else { return nil }
        let model = build[Int(b.phase) * build.count >> 8]
        if Pictures.models[model] == nil {
            Pictures.models.merge(Pictures.boxes(Ghost.clothes(kind, look: b.look))) { a,_ in a }
        }
        let id = b.size == 0 ? model : "cut.\(b.size).\(model)"
        if b.size != 0, Pictures.models[id] == nil, let base = Pictures.models[model] {
            let cut = FigureSize.cut(base, size: scale(b), joints: c.joints[model])
            Pictures.models[id] = cut.boxes
            cutJoints[id] = cut.joints
        }
        guard let boxes = Pictures.models[id] else { return nil }
        var cloth = c.cloth.isEmpty ? SIMD2<UInt32>(0x6e7f99, 0x3e4657) : c.cloth[Int(b.look & 255) % c.cloth.count]
        if b.coat != 0 { cloth.x = b.coat & 0xffffff }
        let way = ((Int(b.yaw) + 8) >> 4) & 15
        let lost = b.flags & 63
        let visible = lost == 0 ? boxes : carved(boxes, lost, cutJoints[id] ?? c.joints[model])
        return Pose(key: "\(id):\(way):\(cloth.x):\(cloth.y):\(b.metal):\(lost)", boxes: visible, way: way, cloth: cloth, metal: b.metal)
    }
    // Subtract the half-open regions used by TraceCrowd.partBox. A box may cross a
    // joint: retain the slabs outside the cut for clicks, loop selection and outlines.
    private static func carved(_ boxes: [Box], _ lost: UInt16, _ joints: SIMD3<Float>?) -> [Box] {
        var result = boxes
        func cut(_ low: SIMD3<Float>, _ high: SIMD3<Float>) {
            var kept = [Box]()
            for var box in result {
                let a = simd_max(low, box.low), b = simd_min(high, box.high)
                if (b - a).min() <= 0 { kept.append(box); continue }
                for axis in 0..<3 {
                    if box.low[axis] < a[axis] {
                        var slab = box; slab.high[axis] = a[axis]; kept.append(slab); box.low[axis] = a[axis]
                    }
                    if box.high[axis] > b[axis] {
                        var slab = box; slab.low[axis] = b[axis]; kept.append(slab); box.high[axis] = b[axis]
                    }
                }
            }
            result = kept
        }
        let height = joints == nil ? boxes.map(\.high.z).max() ?? 0 : 0
        let j = joints ?? SIMD3(height * 0.36, height * 0.72, 0)
        let n: Float = -1000, p: Float = 1000
        if j.x < 0 {
            if lost & 1 != 0 { cut([7,-4.5,n], [p,4.5,p]) }
            if lost & 32 != 0 { cut([-2,n,n], [p,p,p]) }
            if lost & 2 != 0 { cut([-2,n,n], [7,-3.5,p]); cut([7,n,n], [14,-4.5,p]) }
            if lost & 4 != 0 { cut([-2,3.5,n], [7,p,p]); cut([7,4.5,n], [14,p,p]) }
            if lost & 8 != 0 { cut([n,n,n], [-2,0,p]) }
            if lost & 16 != 0 { cut([n,0,n], [-2,p,p]) }
        } else {
            if lost & 1 != 0 { cut([n,n,j.y], [p,p,p]) }
            if lost & 32 != 0 { cut([n,n,j.x], [p,p,p]) }
            if lost & 2 != 0 { cut([n,n,j.x], [p,-3,j.y]); cut([j.z+4,n,j.x], [p,0,j.y]) }
            if lost & 4 != 0 { cut([n,3,j.x], [p,p,j.y]); cut([j.z+4,0,j.x], [p,p,j.y]) }
            if lost & 8 != 0 { cut([n,n,n], [p,0,j.x]) }
            if lost & 16 != 0 { cut([n,0,n], [p,p,j.x]) }
        }
        return result
    }
    struct Ray {
        static let slope: Float = 3.4 / 5.5
        let co, si: Float, inverse: SIMD3<Float>
        init(_ way: Int) {
            let angle = Float(way) * .pi / 8, c = cos(angle), s = sin(angle)
            co = c; si = s
            let d = SIMD3((c + s) / (2 * Self.slope), (c - s) / (2 * Self.slope), 1)
            inverse = SIMD3(abs(d.x) < 1e-6 ? 1e9 : 1/d.x, abs(d.y) < 1e-6 ? 1e9 : 1/d.y, 1)
        }
        func origin(_ x: Float, _ y: Float) -> SIMD3<Float> {
            let a = (y / Self.slope + x) * 0.5, b = a - x
            return [a*co + b*si, b*co - a*si, 0]
        }
        func project(_ p: SIMD3<Float>) -> SIMD2<Float> {
            let x = p.x*co - p.y*si, y = p.y*co + p.x*si
            return [x-y, (x+y)*Self.slope - p.z]
        }
        func hit(_ b: Box, _ origin: SIMD3<Float>) -> SIMD3<Float>? {
            let a = (b.low - origin) * inverse, z = (b.high - origin) * inverse, near = simd_max(a,z)
            return simd_min(a,z).max() <= near.min() ? near : nil
        }
    }
    static func pick(_ spot: Spot, _ crowd: Crowd) -> Hit? {
        var best = spot.height - 0.02, picked: Hit?
        crowd { row, b, feet in
            let size = scale(b), d = SIMD3(spot.ground, spot.height) - feet
            let x = d.x - d.y, y = (d.x + d.y) * Ray.slope - d.z
            guard abs(x) <= size * 5, y > -size * 8, y < size * 4, let pose = pose(b) else { return }
            let ray = Ray(pose.way), at = ray.origin(x * 36, y * 36)
            for box in pose.boxes {
                guard let hit = ray.hit(box, at) else { continue }
                let z = feet.z + hit.min() / 36
                if z > best { best = z; picked = Hit(seat: .init(row: row, generation: b.generation), body: b, feet: feet) }
            }
        }
        return picked
    }
    static func inside(_ points: [CGPoint], _ host: GodHost, _ crowd: Crowd) -> [Usher.Seat] {
        let polygon = CGMutablePath(); polygon.addLines(between: points); polygon.closeSubpath()
        let bounds = polygon.boundingBox.insetBy(dx: -2, dy: -2)
        guard let a = host.project(.zero), let b = host.project([1,0,0]) else { return [] }
        let unit = abs(a.x-b.x) / 36
        guard unit > 0 else { return [] }
        // A coarse depth buffer counts visible area, not boxes: a glove or an
        // obscured foot just inside the line should not select its owner.
        let pitch = unit * 3
        var front: [SIMD2<Int>: (Int, Float)] = [:], seats: [Usher.Seat] = []
        crowd { row, body, feet in
            guard body.kind != BodyKind.limb.rawValue else { return }
            let scale = unit
            guard let p = host.project(feet), bounds.insetBy(dx: -180*scale, dy: -288*scale).contains(p), let model = pose(body) else { return }
            let ray = Ray(model.way), index = seats.count
            seats.append(.init(row: row, generation: body.generation))
            let origin = SIMD2(Float(p.x / pitch), Float(p.y / pitch)), step = Float(scale / pitch)
            for box in model.boxes {
                let mid = origin + ray.project((box.low + box.high) * 0.5) * step
                let h = (box.high - box.low) * (0.5 * step)
                let a = abs(ray.co - ray.si), b = abs(ray.co + ray.si)
                let half = SIMD2(a*h.x + b*h.y, (b*h.x + a*h.y)*Ray.slope + h.z)
                let lo = mid - half, hi = mid + half
                for y in Int(ceil(lo.y))..<(Int(floor(hi.y))+1) {
                    for x in Int(ceil(lo.x))..<(Int(floor(hi.x))+1) {
                        let key = SIMD2(x,y), d = (SIMD2<Float>(key) - origin) / step
                        guard let hit = ray.hit(box, ray.origin(d.x,d.y)) else { continue }
                        let z = feet.z + hit.min() / 36
                        if z > (front[key]?.1 ?? -.infinity) { front[key] = (index,z) }
                    }
                }
            }
        }
        var votes = Array(repeating: 0, count: seats.count)
        for (pixel, winner) in front {
            let q = CGPoint(x: CGFloat(pixel.x)*pitch, y: CGFloat(pixel.y)*pitch)
            votes[winner.0] += bounds.contains(q) && polygon.contains(q) ? 1 : -1
        }
        seats = seats.indices.compactMap { votes[$0] > 0 ? seats[$0] : nil }
        if let rigs = host.rigs {
            seats += rigs { point in
                guard let q = host.project(point) else { return false }
                return bounds.contains(q) && polygon.contains(q)
            }
        }
        return seats
    }
    static func sprite(_ parcel: AimWorld.Parcel) -> Sprite? {
        let key = parcel.key
        return cache[key] ?? sprite(Pose(key: key, boxes: parcel.boxes(), way: 0))
    }
    static func sprite(_ g: Ghost) -> Sprite? {
        let way = Int((g.yaw * 8 / .pi).rounded()) & 15
        if let giant = g.giant {
            let key = g.key + ":\(way)"
            if let image = cache[key] { return image }
            guard let boxes = Pictures.giant?(giant) else { return nil }
            return sprite(Pose(key: key, boxes: boxes, way: way))
        }
        if let k = g.kind {
            var body = CrowdBody(yaw: UInt8(way * 16), kind: k.rawValue, look: g.look)
            body.size = FigureSize.code(g.size)
            return pose(body).flatMap { sprite($0) }
        }
        let key = g.key + ":\(way)"
        if let image = cache[key] { return image }
        return sprite(Pose(key: key, boxes: g.boxes(), way: way))
    }
    static func sprite(_ pose: Pose) -> Sprite? {
        if let image = cache[pose.key] { return image }
        guard !pose.boxes.isEmpty else { return nil }
        let ray = Ray(pose.way)
        func bounds(_ b: Box) -> (SIMD2<Float>, SIMD2<Float>) {
            let m = ray.project((b.low + b.high) / 2), half = (b.high - b.low) / 2
            let u = abs(ray.co - ray.si), v = abs(ray.co + ray.si)
            let r = SIMD2(half.x*u + half.y*v, (half.x*v + half.y*u)*Ray.slope + half.z)
            return (floor(m - r), ceil(m + r))
        }
        var lo = SIMD2<Float>.zero, hi = lo
        for b in pose.boxes { let (a,z) = bounds(b); lo = simd_min(lo,a); hi = simd_max(hi,z) }
        let w = Int(hi.x-lo.x), h = Int(hi.y-lo.y)
        var pixels = [UInt32](repeating: 0, count: w*h), depth = [Float](repeating: -.infinity, count: w*h)
        for b in pose.boxes {
            let (a,z) = bounds(b)
            let rgb = Pictures.colour(b.color, cloth: pose.cloth, metal: pose.metal)
            let top = rgb | 0xff000000, light = top - ((rgb >> 3) & 0x1f1f1f), dark = top - ((rgb >> 2) & 0x3f3f3f)
            for y in Int(a.y-lo.y)..<Int(z.y-lo.y) {
                for x in Int(a.x-lo.x)..<Int(z.x-lo.x) {
                    let i = y*w + x, origin = ray.origin(Float(x) + lo.x + 0.5, Float(y) + lo.y + 0.5)
                    guard let hit = ray.hit(b, origin), hit.min() > depth[i] else { continue }
                    depth[i] = hit.min(); pixels[i] = hit.z == depth[i] ? top : hit.y == depth[i] ? light : dark
                }
            }
        }
        guard let image = Pictures.image(pixels,w) else { return nil }
        let result = Sprite(image: image, offset: CGPoint(x: CGFloat(lo.x), y: CGFloat(lo.y)))
        if cache.count >= 384 { cache.removeAll(keepingCapacity: true) }
        cache[pose.key] = result
        return result
    }
}

struct AimFrame {
    var at: CGPoint, spot: Spot, world: AimWorld, style: AimStyle, footprint = Footprint()
    var label: String?, target: Silhouette.Sprite?, origin: SIMD3<Float>?, small = false
    var landing: Spot?
    var throwing = false
    func destination(for subject: Subject) -> SIMD3<Float>? {
        world.landings.first { $0.subject == subject }?.position(throwing: throwing)
    }
}
extension GodSession {
    func aimFrame() -> AimFrame? {
        guard let at = pointerAt, view.driven.isEmpty, trace.isEmpty, let spot = pointed(at) else { return nil }
        let world = desk.aim, style = power?.aim ?? .none
        var frame = AimFrame(at: at, spot: spot, world: world, style: style)
        if let grip { frame.landing = grip; frame.throwing = momentum != .zero; return frame }
        if case .tile? = spot.loose { frame.label = "Bones" }
        if power == nil || (power?.requiresPerson(second: first != nil) == true && pull == nil) {
            if let seat = spot.seat, let b = spot.body, let pose = Silhouette.pose(b) {
                frame.target = Silhouette.sprite(pose)
                frame.label = world.name(row: seat.row, generation: seat.generation)
            } else if let seat = spot.seat {
                frame.label = world.name(row: seat.row, generation: seat.generation)
            } else if power != nil { frame.label = "Point at somebody" }
        }
        if let power, style != .person {
            var s = stroke(power, spot); s.held = held
            if let (from,_) = pull { s.at = from; s.pull = from - spot.ground; frame.origin = world.point(from) }
            if let first { frame.origin = world.point(first) }
            if !power.requiresPerson(second: first != nil) || pull != nil || spot.seat != nil {
                frame.footprint = world.preview(s, style: style)
            }
            frame.small = style == .paint && brush.radius == 0 && frame.footprint.cells.count == 1
            if let why = frame.footprint.why { frame.label = why }
            else if frame.footprint.number > 12 { frame.label = "×\(frame.footprint.number)" }
        }
        return frame
    }
}

/// Projected names and icons share one collision map.
struct MapLabels {
    let bounds: CGRect, tile: CGFloat
    private(set) var occupied: [CGRect]
    init(bounds: CGRect, tile: CGFloat, avoiding panels: [CGRect] = []) {
        self.bounds = bounds; self.tile = tile; occupied = panels
    }
    private var far: Bool { tile < 8 }
    private func priority(_ kind: Mark.Kind) -> Int {
        switch kind {
        case .king, .capture, .battle: 0
        case .name, .favourite: 1
        case .leader, .army, .fight: 2
        default: 3
        }
    }
    func ordered(_ visible: [(Mark, CGPoint)], namesFirst: Bool = false) -> [(Mark, CGPoint)] {
        var villages: [Ref: String] = [:]
        for (m, _) in visible where m.kind == .name && m.village != 0 { villages[m.village] = m.text }
        var combined = Set<Ref>()
        var result: [(Mark, CGPoint)] = []
        for (m, p) in visible where m.kind == .king {
            var king = m
            if !namesFirst, let name = villages[m.village], combined.insert(m.village).inserted { king.text = name + "\n" + m.text }
            result.append((king, p))
        }
        for (m, p) in visible where m.kind != .king {
            if m.kind == .name && combined.contains(m.village) || far && priority(m.kind) > 1 { continue }
            result.append((m, p))
        }
        func distance(_ p: CGPoint) -> CGFloat { let x = p.x - bounds.midX, y = p.y - bounds.midY; return x * x + y * y }
        result.sort { a, b in
            if namesFirst {
                let lhs = a.0.kind == .name && a.0.village != 0, rhs = b.0.kind == .name && b.0.village != 0
                if lhs != rhs { return lhs }
            }
            let x = priority(a.0.kind), y = priority(b.0.kind)
            if x != y { return x < y }
            if a.0.population != b.0.population { return a.0.population > b.0.population }
            return distance(a.1) < distance(b.1)
        }
        return result
    }
    mutating func place(_ size: CGSize, near p: CGPoint, required: Bool = false) -> CGRect? {
        let x = max(bounds.minX, min(bounds.maxX - size.width, p.x - size.width / 2))
        let base = CGRect(x: x, y: p.y - size.height / 2, width: size.width, height: size.height)
        for step in 0...(required ? 6 : far ? 0 : 2) {
            let dy = max(size.height, 36) + 4
            let rect = base.offsetBy(dx: 0, dy: CGFloat((step + 1) / 2) * (step.isMultiple(of: 2) ? dy : -dy))
            guard bounds.contains(rect), !occupied.contains(where: { $0.intersects(rect) }) else { continue }
            occupied.append(rect.insetBy(dx: far ? -46 : -4, dy: far ? -36 : -3))
            return rect
        }
        return nil
    }
}

/// The canvas samples the last drawn camera every display frame. Motion is not a Desk message or an animated state transition.
public struct GodOverlay: View { let session: GodSession, theme: GodTheme
    public init(_ s: GodSession, theme: GodTheme) { (session, self.theme) = (s, theme) }

    private var isNeeded: Bool { session.room == .page || !session.view.marks.isEmpty || session.pointerAt != nil || !session.trace.isEmpty || !session.view.chosen.isEmpty || !session.desk.aim.flying.isEmpty }
    public var body: some View {
        let _ = session.deskPass?("overlay")
        TimelineView(.animation(paused: session.isHidden || !isNeeded)) { _ in
            let frame = session.hasWheel ? nil : session.aimFrame()
            if !session.isHidden { Canvas { c, size in draw(&c, size, frame) } }
        }.transaction { $0.disablesAnimations = true; $0.animation = nil }
            .allowsHitTesting(false).accessibilityHidden(true) }
    func draw(_ c: inout GraphicsContext, _ size: CGSize, _ frame: AimFrame?) { let host = session.host
        session.deskPass?("canvas")
        let brass = Color(rgb: 0xF3CF55)
        for place in session.view.chosenPlaces {
            guard let p = host.project(place) else { continue }
            let ring = Path(ellipseIn: CGRect(x: p.x - 6, y: p.y - 3, width: 12, height: 6))
            c.stroke(ring, with: .color(.black.opacity(0.6)), lineWidth: 3)
            c.stroke(ring, with: .color(brass), lineWidth: 1.5)
        }
        if let frame { Self.drawAim(frame, &c, size, host, theme) }
        else if !session.desk.aim.flying.isEmpty {
            Self.drawAim(AimFrame(at: .zero, spot: Spot(ground: .zero), world: session.desk.aim, style: .none), &c, size, host)
        }
        if session.trace.count > 1, let point = session.trace.last {
            var path = Path()
            for (i, p) in session.trace.enumerated() {
                let dot = CGPoint(x: (p.x / 2).rounded() * 2, y: (p.y / 2).rounded() * 2)
                if i == 0 { path.move(to: dot) } else { path.addLine(to: dot) }
            }
            path.closeSubpath(); c.stroke(path, with: .color(theme.brassHi), style: .init(lineWidth: 2, dash: [6, 4]))
            Self.caption("\(session.loopCount) chosen", at: point, in: size, &c, theme.ink, theme.ground)
        }
        if session.held > 0, let p = session.pointerAt {
            let fraction = min(1, session.held / (session.power?.needsHold == true ? 1 : 4))
            for i in 0..<60 {
                let theta = CGFloat(i) * .pi / 30
                let x = (p.x / 2 + 10 * sin(theta)).rounded() * 2, y = (p.y / 2 - 10 * cos(theta)).rounded() * 2
                c.fill(Path(CGRect(x: x, y: y, width: 2, height: 2)), with: .color(Float(i) < fraction * 60 ? theme.brassHi : theme.edge))
            }
        }
        if session.hasWheel { session.labelHits.removeAll(keepingCapacity: true); return }
        let selected = selection(&c, size)
        labels(&c, size, selection: selected)
    }
    private func selection(_ c: inout GraphicsContext, _ size: CGSize) -> CGRect? {
        guard session.room == .page, !session.browsing, let item = session.subject else { return nil }
        let bounds = CGRect(origin: .zero, size: size)
        func anchor(_ subject: Subject) -> CGPoint? {
            if case let .being(id) = subject, let face = session.desk.aim.face(id) {
                return face.indoors ? nil : session.host.project(face.place)
            }
            return session.place(of: subject).flatMap { session.host.project(session.desk.aim.point($0)) }
        }
        guard let p = anchor(item), bounds.contains(p) else { return nil }
        let actor: Bool = if case .being = item { true } else { false }
        let x = (p.x / 2).rounded() * 2, y = (p.y / 2).rounded() * 2 - (actor ? 12 : 0)
        let box = CGRect(x: x - 14, y: y - 18, width: 28, height: 36)
        if session.pageTab.isEmpty, let target = session.cardRelation, let q = anchor(target), bounds.contains(q),
           let kind = session.thread(to: target), session.marksShown.contains(kind),
           !session.panelRects.contains(where: { $0.insetBy(dx: -6, dy: -6).contains(q) }) {
            arrow(&c, CGPoint(x: x, y: y), q, theme.brassHi)
        }
        var corners = Path()
        for sx: CGFloat in [-1, 1] { for sy: CGFloat in [-1, 1] {
            let a = CGPoint(x: x + 14 * sx, y: y + 18 * sy)
            corners.move(to: CGPoint(x: a.x - 8 * sx, y: a.y)); corners.addLine(to: a)
            corners.addLine(to: CGPoint(x: a.x, y: a.y - 8 * sy))
        } }
        c.stroke(corners, with: .color(.black.opacity(0.85)), lineWidth: 6)
        c.stroke(corners, with: .color(.white), lineWidth: 2)
        return box.insetBy(dx: -6, dy: -6)
    }
    private func labels(_ c: inout GraphicsContext, _ size: CGSize, selection: CGRect?) {
        let host = session.host, bounds = CGRect(origin: .zero, size: size)
        session.labelHits.removeAll(keepingCapacity: true)
        guard !session.view.marks.isEmpty, let o = host.project(.zero), let x = host.project([1, 0, 0]) else { return }
        let tile = hypot(x.x - o.x, x.y - o.y)
        var visible: [(Mark, CGPoint)] = []
        for m in session.view.marks where session.displays(m) {
            guard let p = host.project(m.at), bounds.contains(p) else { continue }
            if let to = m.to.flatMap(host.project) { arrow(&c, p, to, Color(rgb: m.colour)) }
            if !m.text.isEmpty || !m.icon.isEmpty { visible.append((m, p)) }
        }
        var covered = session.panelRects
        if let selection { covered.append(selection) }
        var layout = MapLabels(bounds: bounds, tile: tile, avoiding: covered)
        let showKingdoms = session.layer == .kingdoms || (tile < 8 && session.layer != .villages)
        var named = Set<Ref>()
        let namesFirst = session.layer == .kingdoms || session.layer == .villages
        for (mark, p) in layout.ordered(visible, namesFirst: namesFirst) {
            var m = mark
            let realm = showKingdoms && mark.kind == .name && mark.kingdom != 0
            if realm {
                guard !named.contains(mark.kingdom) else { continue }
                m.text = mark.realmName
            }
            let letters = m.kind == .name ? PixelTitle.lettering(m.text) : nil
            let icon = Pictures.icon(m.icon), words = m.text.isEmpty || letters != nil ? nil : c.resolve(Text(m.text).font(.small.weight(.medium)).foregroundStyle(.white))
            let w = letters.map { CGSize(width: $0.1, height: 14) } ?? words?.measure(in: CGSize(width: 200, height: 60)) ?? .zero
            let width = (icon == nil ? 0 : 16) + (w.width == 0 ? 0 : ceil(w.width) + (icon == nil ? 0 : 3))
            let required = namesFirst && m.kind == .name && m.village != 0
            let labelAt = required ? CGPoint(x: p.x, y: p.y - 18) : p
            guard width > 0, let plate = layout.place(CGSize(width: width + 10, height: max(20, ceil(w.height) + 6)), near: labelAt, required: required) else { continue }
            if let wheel = session.wheel {
                let covered = required && abs(plate.midY - p.y) > 24 ? plate.union(CGRect(origin: p, size: CGSize(width: 2, height: 2))) : plate
                if wheel.obscures(covered, in: size) { continue }
            }
            if required, abs(plate.midY - p.y) > 24 {
                let start = plate.midY < p.y ? plate.maxY : plate.minY
                let stem = CGRect(x: p.x.rounded(), y: min(start, p.y), width: 2, height: abs(start - p.y))
                c.fill(Path(stem.insetBy(dx: -1, dy: -1)), with: .color(theme.edge))
                c.fill(Path(stem), with: .color(Color(rgb: m.colour)))
            }
            if realm { named.insert(m.kingdom) }
            if m.village != 0 && (m.kind == .name || m.kind == .king) {
                session.labelHits.append((plate, realm ? m.kingdom : m.village))
            }
            var x = plate.minX + 5
            if words != nil || letters != nil { c.fill(Path(plate), with: .color(.black.opacity(0.62))); c.fill(Path(CGRect(x: x, y: plate.maxY - 2, width: width, height: 2)), with: .color(Color(rgb: m.colour))) }
            if let icon { c.withCGContext { g in g.interpolationQuality = .none; g.saveGState(); g.translateBy(x: x, y: plate.midY + 8); g.scaleBy(x: 1, y: -1); g.draw(icon, in: CGRect(x: 0, y: 0, width: 16, height: 16)); g.restoreGState() }; x += 19 }
            if let (path, _) = letters {
                let offset = CGAffineTransform(translationX: x.rounded(), y: plate.minY.rounded() + 2)
                c.fill(path.applying(offset.translatedBy(x: 2, y: 2)), with: .color(theme.edge))
                c.fill(path.applying(offset), with: .color(.white))
            }
            if let words { c.draw(words, in: CGRect(x: x, y: plate.minY + 2, width: ceil(w.width) + 1, height: ceil(w.height))) }
        }
    }
    private static func caption(_ label: String, at p: CGPoint, in size: CGSize, _ c: inout GraphicsContext, _ ink: Color, _ paper: Color) {
        let text = c.resolve(Text(label).font(.small.weight(.semibold)).foregroundStyle(ink))
        let measure = text.measure(in: CGSize(width: min(size.width - 36, 260), height: 75))
        let w = ceil(measure.width) + 16, h = ceil(measure.height) + 10
        let x = p.x + 16 + w < size.width ? p.x + 16 : max(4, p.x - 16 - w)
        let y = p.y + 16 + h < size.height ? p.y + 16 : max(4, p.y - 16 - h)
        let box = CGRect(x: x.rounded(), y: y.rounded(), width: w, height: h)
        c.fill(Path(box), with: .color(paper)); c.draw(text, in: box.insetBy(dx: 8, dy: 5))
    }
    static func drawAim(_ f: AimFrame, _ c: inout GraphicsContext, _ size: CGSize, _ host: GodHost, _ theme: GodTheme = .walnut) {
        guard let o = host.project(.zero), let x = host.project([1,0,0]), let y = host.project([0,1,0]), let z = host.project([0,0,1]) else { return }
        let unit = abs(x.x - o.x), ax = x.x-o.x, ay = x.y-o.y, bx = y.x-o.x, by = y.y-o.y, up = z.y-o.y
        func project(_ p: SIMD3<Float>) -> CGPoint {
            CGPoint(x: o.x + CGFloat(p.x)*ax + CGFloat(p.y)*bx, y: o.y + CGFloat(p.x)*ay + CGFloat(p.y)*by + CGFloat(p.z)*up)
        }
        let plan = f.footprint, coral = Color(rgb: 0xff6857), white = Color.white, mint = Color(rgb: 0xadffda)
        func spot(_ p: CGPoint, _ color: Color) {
            let r = Path(ellipseIn: CGRect(x: p.x-3.5, y: p.y-3.5, width: 7, height: 7))
            c.fill(r, with: .color(color)); c.stroke(r, with: .color(.black.opacity(0.65)), lineWidth: 1)
        }
        if let origin = f.origin {
            var path = Path(); path.move(to: project(origin)); path.addLine(to: f.at)
            if let end = plan.impacts.first { path.addLine(to: project(end.0)) }
            c.stroke(path, with: .color(white), style: .init(lineWidth: 1.25, dash: [5,4]))
        }
        if f.small, let first = plan.cells.first { spot(f.at, Color(rgb: first.1)) }
        else if !plan.cells.isEmpty {
            let indices = Set(plan.cells.map(\.0)), land = f.world.land, w = land.width
            var edge = Path(), fill = Path()
            for (i, rgb) in plan.cells {
                let p = land.middle(i) - 0.5, h = f.world.heights(i)
                let a = project(SIMD3(p,h.x)), b = project(SIMD3(p.x+1,p.y,h.y)), d = project(SIMD3(p.x,p.y+1,h.z)), e = project(SIMD3(p+1,h.w))
                func line(_ p: CGPoint, _ q: CGPoint) { edge.move(to: p); edge.addLine(to: q) }
                if !indices.contains(i-w) { line(a,b) }; if !indices.contains(i+w) { line(d,e) }
                if i % w == 0 || !indices.contains(i-1) { line(a,d) }; if i % w == w-1 || !indices.contains(i+1) { line(b,e) }
                fill.move(to: a); fill.addLine(to: b); fill.addLine(to: e); fill.addLine(to: d); fill.closeSubpath()
                if f.style == .ghost { c.fill(fill, with: .color(Color(rgb: rgb).opacity(0.65))); fill = Path() }
            }
            if let tint = plan.cells.first?.1 { c.fill(fill, with: .color(Color(rgb: tint).opacity(0.27))) }
            c.stroke(edge, with: .color(plan.why == nil ? theme.brassHi : theme.bad), lineWidth: 2)
        }
        for (place,radius) in plan.impacts {
            let p = project(place), rx = CGFloat(radius)*hypot(ax,bx), ry = CGFloat(radius)*hypot(ay,by)
            if radius > 0 {
                let ring = Path(ellipseIn: CGRect(x: p.x-rx, y: p.y-ry, width: 2*rx, height: 2*ry))
                c.fill(ring, with: .color(coral.opacity(0.09))); c.stroke(ring, with: .color(white), lineWidth: 1.25)
            }
            spot(p, coral)
        }
        func drawSprite(_ image: Silhouette.Sprite, at feet: SIMD3<Float>, scale: Float, target: Bool, blocked: Bool, alpha: CGFloat = 0.60) {
            let p = project(feet), s = unit * CGFloat(scale) / 36
            let rect = CGRect(x: p.x + s*image.offset.x, y: p.y + s*image.offset.y, width: s*CGFloat(image.image.width), height: s*CGFloat(image.image.height))
            c.withCGContext { g in
                g.saveGState(); defer { g.restoreGState() }
                g.interpolationQuality = .none; g.translateBy(x: rect.minX, y: rect.maxY); g.scaleBy(x: 1, y: -1)
                let bounds = CGRect(origin: .zero, size: rect.size)
                func tint(_ r: CGRect) { g.saveGState(); g.clip(to: r, mask: image.image); g.fill(r); g.restoreGState() }
                if target {
                    g.beginTransparencyLayer(auxiliaryInfo: nil)
                    g.setFillColor(red: 0.77, green: 1, blue: 0.86, alpha: 1)
                    for i in 0..<8 { let a = CGFloat(i) * .pi / 4; tint(bounds.offsetBy(dx: 2*cos(a), dy: 2*sin(a))) }
                    g.setBlendMode(.clear); tint(bounds); g.endTransparencyLayer()
                } else {
                    g.setAlpha(alpha); g.draw(image.image, in: bounds)
                    if blocked { g.setFillColor(red: 1, green: 0.09, blue: 0.05, alpha: 1); tint(bounds) }
                }
            }
        }
        for parcel in f.world.flying {
            guard let image = Silhouette.sprite(parcel) else { continue }
            let p = project(parcel.at)
            let shade = CGRect(x: p.x-unit*0.32, y: p.y-unit*0.14, width: unit*0.64, height: unit*0.28)
            c.fill(Path(ellipseIn: shade), with: .color(.black.opacity(0.3)))
            if let target = f.destination(for: parcel.subject) { drawSprite(image, at: target, scale: parcel.scale, target: false, blocked: false) }
            drawSprite(image, at: parcel.at + [0,0,parcel.above], scale: parcel.scale, target: false, blocked: false, alpha: 1)
        }
        if let grip = f.landing {
            let target = f.world.landings.first { x in
                if case let .being(id) = x.subject, let seat = grip.seat { return Int(id.index) == seat.row }
                return x.subject == grip.loose
            } ?? f.world.landings.first
            let feet = target?.position(throwing: f.throwing) ?? SIMD3(f.spot.ground, f.spot.height), p = project(feet)
            let shadow = Path(ellipseIn: CGRect(x: p.x-unit*0.44, y: p.y-unit*0.19, width: unit*0.88, height: unit*0.38))
            c.fill(shadow, with: .color(.black.opacity(0.36)))
            c.stroke(shadow, with: .color(mint.opacity(0.85)), lineWidth: 1)
            if let b = grip.body, let pose = Silhouette.pose(b), let image = Silhouette.sprite(pose) {
                drawSprite(image, at: feet, scale: 1, target: false, blocked: false)
            }
        }
        for g in plan.ghosts { if let image = Silhouette.sprite(g) { drawSprite(image, at: g.place, scale: g.kind == nil ? g.size : 1, target: false, blocked: g.failure != nil) } }
        if let image = f.target, let feet = f.spot.feet, f.spot.body != nil { drawSprite(image, at: feet, scale: 1, target: true, blocked: false) }
        if let label = f.label, f.style != .none {
            caption(label, at: f.at, in: size, &c, plan.why == nil ? theme.ink : theme.bad, theme.ground)
        }
    }
    private func arrow(_ c: inout GraphicsContext, _ a: CGPoint, _ b: CGPoint, _ colour: Color) { let d = CGVector(dx: b.x - a.x, dy: b.y - a.y), n = hypot(d.dx, d.dy); guard n > 8 else { return }; let u = CGVector(dx: d.dx / n, dy: d.dy / n)
        var p = Path(); p.move(to: a); p.addLine(to: b); p.move(to: CGPoint(x: b.x - u.dx * 8 - u.dy * 5, y: b.y - u.dy * 8 + u.dx * 5)); p.addLine(to: b); p.addLine(to: CGPoint(x: b.x - u.dx * 8 + u.dy * 5, y: b.y - u.dy * 8 - u.dx * 5)); c.stroke(p, with: .color(.black.opacity(0.35)), lineWidth: 4); c.stroke(p, with: .color(colour), lineWidth: 2) }
}

