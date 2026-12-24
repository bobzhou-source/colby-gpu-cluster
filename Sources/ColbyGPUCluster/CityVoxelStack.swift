import CoreGraphics
import Foundation
import simd
import VoxelEngine

enum CityVoxelMaterial: UInt8, Hashable, Sendable { case matte, stone, wood, glass, metal, slate, foliage, meadow, hardscape }

/// Axis-aligned texel boxes in the asset's own axes. Only camera-facing surfaces are sliced
/// into screen rows; no work or storage is proportional to the enclosed voxel volume.
struct CityVoxelStack: Sendable {

    static let directions: [SIMD2<Float>] = (0..<16).map { i in
        let angle = Double(i) * .pi / 8, (x, y) = (cos(angle), sin(angle))
        return SIMD2(abs(x) < 1e-6 ? 0 : Float(x), abs(y) < 1e-6 ? 0 : Float(y)) }
    static func rotated(_ point: SIMD3<Float>, angle: Int) -> SIMD3<Float> { Projection(angle: angle, z: .zero).rotate(point) }
    func worldBox(at center: CGPoint, z: CGFloat = 0, angle: Int = 0, scale: CGFloat = 1) -> CityWorldBox {
        let rotation = Projection(angle: angle, z: .zero)
        var lo = SIMD3<Float>(repeating: .infinity), hi = -lo
        let x = rotation.rotate(SIMD3(1, 0, 0)), y = rotation.rotate(SIMD3(0, 1, 0))
        for box in boxes {
            let a = rotation.rotate(box.low), u = x * (box.high.x - box.low.x), v = y * (box.high.y - box.low.y)
            lo = simd_min(lo, a + simd_min(u, .zero) + simd_min(v, .zero))
            hi = simd_max(hi, a + simd_max(u, .zero) + simd_max(v, .zero)
                          + SIMD3(0, 0, box.high.z - box.low.z)) }
        if !lo.z.isFinite { lo = .zero; hi = .zero }
        let unit = CityScale.pitch(scale)
        return CityWorldBox(minX: center.x + CGFloat(lo.x) * unit, maxX: center.x + CGFloat(hi.x) * unit,
                            minY: center.y + CGFloat(lo.y) * unit, maxY: center.y + CGFloat(hi.y) * unit,
                            minZ: z + CGFloat(lo.z) * unit, maxZ: z + CGFloat(hi.z) * unit) }
    func silhouette(angle: Int, scale: CGFloat) -> CGRect {
        guard let rect = bounds(in: Projection(angle: angle), scale: 1) else { return .null }
        return IsoProjection.bounds(CGRect(x: rect.left, y: rect.top, width: rect.width, height: rect.height),
                                    at: .zero, scale: scale * CityScale.projectedTexel) }
    private struct Box: Sendable { var low, high: SIMD3<Float>
        var normal: SIMD3<Float>?
        var color: UInt32
        var material: CityVoxelMaterial, emission: UInt8, emissionGroup: UInt16
        let ao: UInt8
        func transformed(sign: SIMD3<Float>?, offset: SIMD3<Float> = .zero) -> Self { var box = self
            if let sign { let a = low * sign, b = high * sign
                (box.low, box.high, box.normal) = (simd_min(a, b), simd_max(a, b), normal.map { $0 * sign }) }
            box.low += offset; box.high += offset; return box } }
    private var boxes: [Box] = []
    private var bottom = Float.infinity, top = -Float.infinity
    var heightRange: ClosedRange<Float> { boxes.isEmpty ? 0...0 : bottom...top }
    // Dress the authored panes, not a second wall. This runs on a geometry
    // cache miss, before rasterization; the original masonry and supports stay.
    mutating func tenancy(_ economy: SiteState.Economy, ground: Bool = false) {
        typealias Paint = SiteState.Mill
        guard let units = economy.panes, !boxes.isEmpty else { return }
        let fade = economy.fade ?? 0
        if ground && fade == 0 { return }
        func working(_ b: Box) -> Bool {
            b.material == .glass && b.emissionGroup > 0 && b.emissionGroup < RoomEmissionMask.transom
        }
        func area(_ b: Box) -> Float {
            let size = b.high - b.low
            return max(size.x, size.y) * size.z
        }
        // One contiguous fill across the authored glazing. Only the boundary
        // pane can split. No per-room rounding, hashes or clock-driven lamps.
        var remaining: Float = units.allocated == 0 ? 0 : .infinity
        if !ground && units.allocated > 0 && units.allocated < units.total {
            remaining = boxes.reduce(Float.zero) { $0 + (working($1) ? area($1) : 0) } * Float(units.share)
        }
        for i in boxes.indices {
            var b = boxes[i]
            if !ground && working(b) {
                let size = area(b)
                b.emissionGroup = 0
                if remaining > 0 && remaining < size {
                    var closed = b
                    let axis = b.high.x - b.low.x >= b.high.y - b.low.y ? 0 : 1
                    b.high[axis] = b.low[axis] + (b.high[axis] - b.low[axis]) * remaining / size
                    closed.low[axis] = b.high[axis]
                    closed.color = Paint.unlit; closed.emission = 0
                    boxes.append(closed)
                }
                b.color = remaining > 0 ? Paint.amber : Paint.unlit
                b.emission = remaining > 0 ? Paint.shopGlow : 0
                remaining -= size
                boxes[i] = b
            } else if fade > 0 && b.emission == 0 && b.emissionGroup == 0 {
                switch b.material {
                case .stone, .slate, .wood, .hardscape: boxes[i].color = Paint.weather(b.color, by: fade)
                default: break
                }
            }
        }
    }
    func section(fromY start: Float, toY end: Float) -> Self {
        var slice = Self(baseZ: Int(baseZ), silhouetteInk: false)
        for var box in boxes where box.high.y > start && box.low.y < end {
            box.low.y = max(box.low.y, start); box.high.y = min(box.high.y, end)
            slice.boxes.append(box); slice.bottom = min(slice.bottom, box.low.z); slice.top = max(slice.top, box.high.z)
        }
        return slice
    }

    /// Native texel height of the supporting plane in model coordinates.
    private let baseZ: Float, silhouetteInk: Bool
    init(baseZ: Int = 0, silhouetteInk: Bool = true) { (self.baseZ, self.silhouetteInk) = (Float(baseZ), silhouetteInk) }
    mutating func box(_ x: Int, _ y: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int, _ color: UInt32,
                      material: CityVoxelMaterial = .matte, emission: UInt8 = 0, emissionGroup: UInt16 = 0,
                      normal: SIMD3<Float>? = nil, ao: UInt8 = 0) {
        guard w > 0, d > 0, h > 0 else { return }
        let low = SIMD3(Float(x), Float(y), Float(z)), high = low + SIMD3(Float(w), Float(d), Float(h))
        let unitNormal = normal.flatMap { value -> SIMD3<Float>? in
            let lengthSquared = simd_length_squared(value)
            return lengthSquared > 0 ? value / lengthSquared.squareRoot() : nil }
        (bottom, top) = (min(bottom, low.z), max(top, high.z))
        boxes.append(Box(low: low, high: high, normal: unitNormal, color: color,
                         material: material, emission: emission, emissionGroup: emissionGroup, ao: ao)) }

    /// Preserve measured coverage until rasterization, including shares smaller than one texel.
    mutating func strip(_ start: Float, _ end: Float, _ y: Int, _ z: Int, _ depth: Int, _ height: Int,
                        _ color: UInt32, _ material: CityVoxelMaterial, emission: UInt8 = 0) {
        guard end > start, height > 0 else { return }
        let low = SIMD3(start, Float(y), Float(z)), high = SIMD3(end, Float(y + depth), Float(z + height))
        bottom = min(bottom, low.z); top = max(top, high.z)
        boxes.append(.init(low: low, high: high, normal: nil, color: color, material: material,
                           emission: emission, emissionGroup: 0, ao: 0)) }

    struct Course { let z, width, depth, height: Int
        let color: UInt32, material: CityVoxelMaterial, emission: UInt8, group: UInt16
        init(_ z: Int, _ width: Int, _ depth: Int, _ height: Int, _ color: UInt32,
             _ material: CityVoxelMaterial = .matte, emission: UInt8 = 0, group: UInt16 = 0) {
            (self.z, self.width, self.depth, self.height) = (z, width, depth, height)
            (self.color, self.material, self.emission, self.group) = (color, material, emission, group) } }

    /// Lay a centered profile in authored order, including coats on coincident faces.
    mutating func courses(_ profile: [Course], x: Int = 0, y: Int = 0, z: Int = 0, lit: Bool = true) {
        for c in profile { box(x - c.width / 2, y - c.depth / 2, z + c.z, c.width, c.depth, c.height, c.color,
                               material: c.material, emission: lit ? c.emission : 0, emissionGroup: c.group) } }

    /// Visit the four corners in row order, with the far pair first.
    static func corners(x: (Int, Int), y: (Int, Int), _ visit: (Int, Int) -> Void) {
        visit(x.0, y.0); visit(x.1, y.0); visit(x.0, y.1); visit(x.1, y.1) }

    /// Draw a pair of full spans along the X and Y axes, in that order.
    mutating func cross(x: Int = 0, y: Int = 0, z: Int, span: Int, thickness: Int, height: Int,
                        color: UInt32, material: CityVoxelMaterial = .matte, emission: UInt8 = 0) {
        box(x - span / 2, y - thickness / 2, z, span, thickness, height, color, material: material, emission: emission)
        box(x - thickness / 2, y - span / 2, z, thickness, span, height, color, material: material, emission: emission) }

    /// Partition solids, including trim on coincident faces, in authored order. A char pass
    /// replaces only the intersected material; its fresh cut faces lose normals and room IDs.
    mutating func carve(x: Int, y: Int, z: Int, w: Int, d: Int, h: Int, char: UInt32? = nil, glow: UInt8 = 0) {
        guard w > 0, d > 0, h > 0, top > Float(z), bottom < Float(z + h) else { return }
        let low = XYZ(Float(x), Float(y), Float(z)), high = low + XYZ(Float(w), Float(d), Float(h))
        var carved: [Box] = []
        carved.reserveCapacity(boxes.count)
        bottom = .infinity; top = -.infinity
        func append(_ b: Box) { carved.append(b); bottom = min(bottom, b.low.z); top = max(top, b.high.z) }
        for var box in boxes { let a = simd_max(low, box.low), b = simd_min(high, box.high)
            guard a.x < b.x, a.y < b.y, a.z < b.z else { append(box); continue }
            for axis in 0..<3 {
                if box.low[axis] < a[axis] { var p = box; p.high[axis] = a[axis]; append(p); box.low[axis] = a[axis] }
                if box.high[axis] > b[axis] { var p = box; p.low[axis] = b[axis]; append(p); box.high[axis] = b[axis] } }
            if let char, box.material != .glass {
                append(.init(low: a, high: b, normal: nil, color: char, material: .slate, emission: glow, emissionGroup: 0, ao: 42)) } }
        boxes = carved }
    /// Resample vertical courses about an X-facing hinge without adding paper-thin faces.
    func bent(hinge: Float, angle: Float, flatten: Float = 1, axis: Int = 0) -> Self {
        guard angle != 0 || flatten != 1 else { return self }
        let c = cos(angle) * flatten, s = sin(angle)
        return .sculpt(.init(baseZ: Int(baseZ))) { output in
            for box in boxes {
                let base = box.low.z, top = box.high.z
                var low = base
                while low < top {
                    let high = min(top, low + 3), z = (low + high) * 0.5
                    var b = box
                    let shift = (z - hinge) * s
                    b.low[axis] += shift; b.high[axis] += shift
                    b.low.z = max(0, hinge + (low - hinge) * c); b.high.z = max(b.low.z + 1, hinge + (high - hinge) * c)
                    output.boxes.append(b); output.bottom = min(output.bottom, b.low.z); output.top = max(output.top, b.high.z)
                    low = high } } }
    }
    /// Rolled onto its left side, about its own long axis. `half`: how wide it is from there.
    func tipped(half: Float) -> Self { .sculpt(.init(baseZ: Int(baseZ))) { output in
        let middle = (heightRange.lowerBound + heightRange.upperBound) / 2
        for var b in boxes { let (a, c) = (b.low, b.high)
            b.low = SIMD3(a.x, middle - c.z, max(0, a.y + half)); b.high = SIMD3(c.x, middle - a.z, max(b.low.z + 0.5, c.y + half)); b.normal = b.normal.map { SIMD3($0.x, -$0.z, $0.y) }
            output.boxes.append(b); output.bottom = min(output.bottom, b.low.z); output.top = max(output.top, b.high.z) } } }
    func scorched(char: Float, top limit: Float, density: Float = 1, canopy: Float = .infinity, seed: UInt32 = 0) -> Self {
        guard char > 0 || density < 1 else { return self }
        return .sculpt(.init(baseZ: Int(baseZ))) { output in
            for (i, var box) in boxes.enumerated() {
                if box.low.z >= canopy && box.material != .wood {
                    let hash = SplitMix64.mix(UInt64(seed) ^ UInt64(i))
                    guard Float(hash & 65535) < 65536 * density else { continue }
                    let tint: UInt32 = char < 0.45 ? 0x7A6A34 : 0x4A4440
                    box.color = Self.weatherMix(box.color, tint, Curve.ss(0, 0.8, char))
                } else if box.low.z < limit, box.material != .glass {
                    box.color = Self.weatherMix(box.color, 0x1F1A1B, 0.85 * Curve.psi(1.2 * char)) }
                output.boxes.append(box); output.bottom = min(output.bottom, box.low.z); output.top = max(output.top, box.high.z)
            } }
    }
    private static func weatherMix(_ a: UInt32, _ b: UInt32, _ f: Float) -> UInt32 {
        func channel(_ s: Int) -> UInt32 {
            let x = Float((a >> s) & 255), y = Float((b >> s) & 255)
            return UInt32((x + (y - x) * f).rounded()) << s }
        return channel(16) | channel(8) | channel(0)
    }
    /// Cut each face into eight authored columns. A floor-line cut exposes the iron slab.
    mutating func jaggedSink(_ damage: StructuralDamage, integrity: Float, height: Int, storey: Int, glow: UInt8) {
        guard integrity < 0.45 else { return }
        let p = damage.span, cap = Int(ceil(top)) + 2, storey = max(1, storey)
        let planes = [(p.x, p.y, p.w, p.d / 2), (p.x, p.y, p.w / 2, p.d),
                      (p.x, p.y + p.d / 2, p.w, p.d - p.d / 2), (p.x + p.w / 2, p.y, p.w - p.w / 2, p.d)]
        // One core cut, and an independently carved silhouette on each of its four faces.
        let sink = Int(Float(height) * (0.25 + 0.75 * Curve.ss(-0.2, 0.15, integrity))) + damage.bottom
        carve(x: p.x - 24, y: p.y - 24, z: sink, w: p.w + 48, d: p.d + 48, h: cap - sink)
        for (side, plane) in planes.enumerated() {
            let alongX = side.isMultiple(of: 2), width = alongX ? plane.2 : plane.3
            for j in 0..<8 {
                let u = (Float(side) + (Float(j) + 0.5) / 8) / 4
                let z = damage.bottom + StructuralDamage.cutHeight(height: height, integrity: integrity, seed: damage.seed, u: u, storey: storey)
                guard z < sink else { continue }
                let a = j * width / 8, b = (j + 1) * width / 8
                let x = alongX ? plane.0 + a : plane.0, y = alongX ? plane.1 : plane.1 + a
                let w = alongX ? b - a : plane.2, d = alongX ? plane.3 : b - a
                carve(x: x, y: y, z: z, w: w, d: d, h: cap - z)
                if (z - damage.bottom).isMultiple(of: storey) {
                    carve(x: x, y: y, z: z - 2, w: w, d: d, h: 2, char: CityVoxelRuins.ironFlange, glow: glow / 3)
                } else { carve(x: x, y: y, z: z - 3, w: w, d: d, h: 3, char: CityVoxelRuins.cavity, glow: glow) }
            } }
    }
    func saggingBridge(_ spans: [Int], pitch: Float) -> Self {
        guard spans.contains(where: { $0 != 0 }) else { return self }
        return .sculpt(.init(baseZ: Int(baseZ))) { output in
            for var box in boxes {
                let y = (box.low.y + box.high.y) * 0.5
                let i = min(spans.count - 1, max(0, Int(floor(y / pitch + Float(spans.count) / 2))))
                let sag = Float(spans[i]) * 0.12 * Float(CityScale.density(CityScale.bridgeScale))
                box.high.z -= sag
                if box.high.z <= box.low.z { box.low.z = box.high.z - 1 }
                if sag > 1 { box.color = Self.weatherMix(box.color, 0x3C353B, 0.37) }
                output.boxes.append(box); output.bottom = min(output.bottom, box.low.z); output.top = max(output.top, box.high.z)
            } }
    }
    func reflectingY(_ reflect: Bool) -> Self {
        guard reflect else { return self }
        return .sculpt(self) { s in s.boxes = boxes.map { $0.transformed(sign: SIMD3(1, -1, 1)) } } }

    /// Turn the model's +x nose to +y, keeping every box axis-aligned.
    func quarterTurned() -> Self {
        .sculpt(self) { s in s.boxes = boxes.map { box in
            var turned = box
            turned.low = SIMD3(-box.high.y, box.low.x, box.low.z)
            turned.high = SIMD3(-box.low.y, box.high.x, box.high.z)
            turned.normal = box.normal.map { SIMD3(-$0.y, $0.x, $0.z) }
            return turned } } }

    /// Rebase coarse-authored geometry onto the native texel grid before
    /// composing it with an actor. Bounds can be rescaled in place.
    mutating func magnify(by factor: Float) {
        precondition(baseZ == 0 && factor > 0)
        bottom *= factor; top *= factor
        for i in boxes.indices { boxes[i].low *= factor; boxes[i].high *= factor } }

    /// Compose a native stamp in the same grid. A half-turn around Z keeps
    /// its boxes axis-aligned and lets interior objects correctly occlude it.
    mutating func add(_ other: Self, at offset: SIMD3<Float>, reversed: Bool) {
        (bottom, top) = (min(bottom, other.bottom + offset.z), max(top, other.top + offset.z))
        if !reversed && offset == .zero { boxes.append(contentsOf: other.boxes); return }
        let sign: SIMD3<Float>? = reversed ? SIMD3(-1, -1, 1) : nil
        for box in other.boxes { boxes.append(box.transformed(sign: sign, offset: offset)) } }

    private func bounds(in projection: Projection, scale: Float) -> Bounds? {
        boxes.reduce(into: ProjectedExtent()) { extent, box in projection.extend(&extent, low: box.low, high: box.high) }
            .rasterBounds(scale: scale) }

    struct Bounds { let left, top, right, bottom: Int
        var width: Int { right - left }
        var height: Int { bottom - top } }
    private struct ProjectedExtent {
        var low = SIMD2<Float>(repeating: .infinity), high = SIMD2<Float>(repeating: -.infinity)
        func rasterBounds(scale: Float) -> Bounds? {
            guard low.x.isFinite else { return nil }
            let lo = low * scale, hi = high * scale
            return Bounds(left: Int(lo.x.rounded(.down)), top: Int(lo.y.rounded(.down)),
                          right: Int(hi.x.rounded(.up)), bottom: Int(hi.y.rounded(.up))) } }
    private struct Projection { let x, y, z: SIMD2<Float>
        let cosine, sine: Float
        func extend(_ extent: inout ProjectedExtent, low: SIMD3<Float>, high: SIMD3<Float>) {
            let origin = x * low.x + y * low.y + z * low.z, u = x * (high.x - low.x), v = y * (high.y - low.y), w = z * (high.z - low.z)
            extent.low = simd_min(extent.low, origin + simd_min(u, .zero) + simd_min(v, .zero) + simd_min(w, .zero))
            extent.high = simd_max(extent.high, origin + simd_max(u, .zero) + simd_max(v, .zero) + simd_max(w, .zero)) }
        init(angle: Int, z: SIMD2<Float> = SIMD2(0, -Float(IsoProjection.fz / IsoProjection.s))) {
            let heading = CityVoxelStack.directions[angle & 15], cosine = heading.x, sine = heading.y
            let (x, y) = IsoProjection.axes(cosine, sine)
            (self.x, self.y, self.z) = (x, y, z)
            (self.cosine, self.sine) = (cosine, sine) }
        func rotate(_ normal: SIMD3<Float>) -> SIMD3<Float> {
            SIMD3(cosine * normal.x - sine * normal.y, sine * normal.x + cosine * normal.y, normal.z) } }

    }

/// A damage field in model texels, applied before either the color or shadow raster is built.
struct StructuralDamage { let span: Pavilion.RoofSpan, bottom: Int, seed: UInt32
    var entrance: Int? = nil
    func noise(_ n: Int) -> Int { let v = (seed ^ UInt32(truncatingIfNeeded: n)) &* 0x9e3779b9
        return Int(v ^ (v >> 16)) }
    func carve(_ s: inout Voxels, _ x: Int, _ y: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int, soot: Int = 0) {
        if soot > 0 { s.carve(x: x - soot, y: y - soot, z: z - soot, w: w + 2 * soot, d: d + 2 * soot, h: h + 2 * soot,
                             char: noise(x ^ y) % 3 == 0 ? 0x201C24 : CityVoxelRuins.char) }
        s.carve(x: x, y: y, z: z, w: w, d: d, h: h) } }

extension CityVoxelStack {
    /// Snaps a heading (radians, counter-clockwise from +X) to one of the
    /// 16 stamp angles `rasterize(angle:)` accepts.
    static func angleStep(heading: CGFloat) -> Int { Int((heading * 8 / .pi).rounded()) & 15 }

    /// The heading a stamp angle turns the asset's local +X onto.
    static func heading(angleStep: Int) -> CGFloat { CGFloat(angleStep & 15) * .pi / 8 }

    /// Screen offset (stamp pixels per texel, before scale) the rasterizer
    /// draws one texel along the local ground vector `local` at `angleStep`.
    static func screenDirection(local: CGVector, angleStep: Int) -> CGVector {
        let projection = Projection(angle: angleStep, z: .zero), offset = projection.x * Float(local.dx) + projection.y * Float(local.dy)
        return CGVector(dx: CGFloat(offset.x), dy: CGFloat(offset.y)) }

    /// Ground half extents about the stamp origin along the asset's own
    /// X/Y axes, and the top of the tallest box, in world units.
    var worldExtent: (halfX: CGFloat, halfY: CGFloat, height: CGFloat) {
        var halfX: Float = 0, halfY: Float = 0, top: Float = 0
        for box in boxes {
            halfX = max(halfX, abs(box.low.x), abs(box.high.x))
            halfY = max(halfY, abs(box.low.y), abs(box.high.y))
            top = max(top, box.high.z) }
        let unit = CityScale.groundTexelsPerWorldUnit
        return (CGFloat(halfX) / unit, CGFloat(halfY) / unit, CGFloat(top) / unit) }

    /// Largest half-extent, in world units, of the boxes standing on the
    /// ground plane: the part of the stack that actually touches the plate.
    var groundFootHalfExtent: CGFloat { var half: Float = 0
        for box in boxes where box.low.z == 0 { half = max(half, abs(box.low.x), abs(box.high.x), abs(box.low.y), abs(box.high.y)) }
        return CGFloat(half) / CityScale.groundTexelsPerWorldUnit } }

// MARK: - Export to VoxelEngine
extension CityVoxelStack {
    /// Lamp groups this model carries, ascending. Empty for almost every model.
    var emissionGroups: [UInt16] { Set(boxes.lazy.map(\.emissionGroup)).subtracting([0]).sorted() }
    /// The model as engine boxes, in authored order: where faces coincide the later box still wins.
    /// Lamps are settled here with the rule the stamp shader used. One building mixes several lamp colours and
    /// dims them in quarters, which an on/off bit per group cannot say.
    /// `sheet` is the height of water painted in glass: left out, or with `only` the one thing kept.
    func engineBoxes(lamps: RoomEmissionMask = .empty, sheet: ClosedRange<Float>? = nil, only: Bool = false) -> [VoxelEngine.Box] {
        let source = boxes.count > 20_000 ? joined().boxes : boxes
        var out: [VoxelEngine.Box] = []
        out.reserveCapacity(source.count)
        for b in source {
            if let sheet, (b.material == .glass && b.emission == 0 && sheet.contains(b.low.z) && sheet.contains(b.high.z)) != only { continue }
            let group = Int(b.emissionGroup)
            out.append(.init(low: b.low, high: b.high, normal: b.normal,
                             color: group == 0 ? b.color : lamps.color(group, reflective: b.color),
                             material: VoxelEngine.Material(rawValue: b.material.rawValue)!,
                             emission: group == 0 ? b.emission : lamps.emission(group, maximum: b.emission), ao: b.ao)) }
        return out }
    var drawsOutline: Bool { silhouetteInk }
    /// The same solid in fewer boxes: neighbours along x with one style become one. The crag island lays its strata cell by
    /// cell and has 354,000 boxes. An earlier box may be painted later only if nothing laid in between overlaps it.
    func joined() -> Self {
        struct Edge: Hashable { let at, y0, y1, z0, z1: Float, color: UInt32, kind: UInt64, normal: SIMD3<Float>? }
        func edge(_ b: Box, _ x: Float) -> Edge { .init(at: x, y0: b.low.y, y1: b.high.y, z0: b.low.z, z1: b.high.z, color: b.color,
            kind: UInt64(b.material.rawValue) << 32 | UInt64(b.emission) << 24 | UInt64(b.ao) << 16 | UInt64(b.emissionGroup), normal: b.normal) }
        var out: [Box] = [], gone: [Bool] = [], ends: [Edge: Int] = [:]
        out.reserveCapacity(boxes.count); gone.reserveCapacity(boxes.count)
        for var b in boxes {
            if let i = ends[edge(b, b.low.x)], !gone[i], out.count - i <= 256 { let a = out[i]
                if !(i + 1..<out.count).contains(where: { !gone[$0] && all(out[$0].low .< a.high) && all(out[$0].high .> a.low) }) { gone[i] = true; b.low.x = a.low.x } }
            ends[edge(b, b.high.x)] = out.count
            out.append(b); gone.append(false) }
        var result = self
        result.boxes = zip(out, gone).filter { !$0.1 }.map(\.0)
        return result }
    var boxCount: Int { boxes.count }
    /// Solids measured in fractions of a texel, which `box` cannot take.
    static func solids(_ all: [(low: SIMD3<Float>, high: SIMD3<Float>, color: UInt32, material: CityVoxelMaterial)]) -> Self {
        var s = Self(silhouetteInk: false)
        // The painter gave rock one flat tone on every side. Leaning the side faces toward the sky keeps walls from going black at night;
        // they stay just too steep to hold snow, and the thin caps on top keep their own.
        let lean = simd_normalize(SIMD3<Float>(1, 1, 0.52))
        s.boxes = all.map { .init(low: $0.low, high: $0.high, normal: $0.high.z - $0.low.z > 1.5 ? lean : nil, color: $0.color, material: $0.material, emission: 0, emissionGroup: 0, ao: 0) }
        for b in s.boxes { s.bottom = min(s.bottom, b.low.z); s.top = max(s.top, b.high.z) }
        return s }
}
