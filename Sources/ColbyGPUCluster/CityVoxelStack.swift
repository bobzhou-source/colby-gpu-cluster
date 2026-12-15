import CoreGraphics
import Foundation
import simd

enum CityVoxelMaterial: UInt8, Hashable, Sendable {
    case matte, stone, wood, glass, metal, slate, foliage, meadow, hardscape
}

struct CityVoxelPixel: Sendable {
    let normal: SIMD3<Float>
    let color: UInt32
    /// Depth along the model's vertical axis, in the raster's strided texels.
    var z: Float
    let alpha: UInt8
    let material: CityVoxelMaterial
    var ao: UInt8
    let emission: UInt8
    /// Zero is an ordinary baked material. Other groups resolve at shade time.
    let emissionGroup: UInt16
    var rim: UInt8

    init(color: UInt32, alpha: UInt8, normal: SIMD3<Float>, z: Float, material: CityVoxelMaterial,
         ao: UInt8, emission: UInt8, rim: UInt8, emissionGroup: UInt16 = 0) {
        self.normal = normal
        self.color = color
        self.z = z
        self.alpha = alpha
        self.material = material
        self.ao = ao
        self.emission = emission
        self.emissionGroup = emissionGroup
        self.rim = rim
    }

    fileprivate static let clear = CityVoxelPixel(
        color: 0, alpha: 0, normal: .zero, z: 0, material: .matte, ao: 0, emission: 0, rim: 0
    )
}

struct CityVoxelBuffer: Sendable {
    let width: Int
    let height: Int
    /// Screen position of the model pivot in strided raster pixels.
    let anchor: CGPoint
    let pixels: [CityVoxelPixel]
    let stride: Int
    let modelScale: Float

    init(width: Int, height: Int, anchor: CGPoint, pixels: [CityVoxelPixel],
         stride: Int = 1, modelScale: Float = 1) {
        self.width = width
        self.height = height
        self.anchor = anchor
        self.pixels = pixels
        self.stride = stride
        self.modelScale = modelScale
    }
}

/// Axis-aligned texel boxes in the asset's own axes. Only camera-facing surfaces are sliced
/// into screen rows; no work or storage is proportional to the enclosed voxel volume.
struct CityVoxelStack: Sendable {
    static let groundTexelsPerWorldUnit: CGFloat = 36
    static let directions: [SIMD2<Float>] = (0..<16).map { i in
        let angle = Double(i) * .pi / 8
        let (x, y) = (cos(angle), sin(angle))
        return SIMD2(abs(x) < 1e-6 ? 0 : Float(x), abs(y) < 1e-6 ? 0 : Float(y))
    }
    @MainActor private(set) static var heroLightOffset: (projected: CGPoint, worldZ: CGFloat) = (.zero, 0)

    @MainActor
    static func withHeroLightOriginOffset<Result>(_ projected: CGPoint, worldZ: CGFloat,
                                                  _ draw: () throws -> Result) rethrows -> Result {
        let previous = heroLightOffset
        heroLightOffset = (CGPoint(x: previous.projected.x + projected.x, y: previous.projected.y + projected.y),
                           previous.worldZ + worldZ)
        defer { heroLightOffset = previous }
        return try draw()
    }

    static func rotated(_ point: SIMD3<Float>, angle: Int) -> SIMD3<Float> {
        Projection(angle: angle, z: .zero).rotate(point)
    }

    func worldBox(at center: CGPoint, z: CGFloat = 0, angle: Int = 0, scale: CGFloat = 1) -> CityWorldBox {
        let rotation = Projection(angle: angle, z: .zero)
        var lo = SIMD3<Float>(repeating: .infinity), hi = -lo
        let x = rotation.rotate(SIMD3(1, 0, 0)), y = rotation.rotate(SIMD3(0, 1, 0))
        for box in boxes {
            let a = rotation.rotate(box.low)
            let u = x * (box.high.x - box.low.x), v = y * (box.high.y - box.low.y)
            lo = simd_min(lo, a + simd_min(u, .zero) + simd_min(v, .zero))
            hi = simd_max(hi, a + simd_max(u, .zero) + simd_max(v, .zero)
                          + SIMD3(0, 0, box.high.z - box.low.z))
        }
        if !lo.z.isFinite { lo = .zero; hi = .zero }
        let unit = scale / Self.groundTexelsPerWorldUnit
        return CityWorldBox(x: center.x + CGFloat(lo.x) * unit, y: center.y + CGFloat(lo.y) * unit,
                            w: CGFloat(hi.x - lo.x) * unit, d: CGFloat(hi.y - lo.y) * unit,
                            z0: z + CGFloat(lo.z) * unit, z1: z + CGFloat(hi.z) * unit)
    }

    func projectedBounds(at anchor: CGPoint, angle: Int = 0, scale: CGFloat = 1) -> CGRect {
        guard let rect = bounds(in: Projection.view(angle), scale: 1) else { return .null }
        let unit = scale * IsoProjection.s / Self.groundTexelsPerWorldUnit
        return CGRect(x: anchor.x + CGFloat(rect.left) * unit, y: anchor.y + CGFloat(rect.top) * unit,
                      width: CGFloat(rect.width) * unit, height: CGFloat(rect.height) * unit)
    }

    private struct Box: Sendable {
        var low: SIMD3<Float>
        var high: SIMD3<Float>
        var normal: SIMD3<Float>?
        let color: UInt32
        let material: CityVoxelMaterial
        let emission: UInt8
        let emissionGroup: UInt16
        let ao: UInt8

        func transformed(sign: SIMD3<Float>?, offset: SIMD3<Float> = .zero) -> Self {
            var box = self
            if let sign {
                let a = low * sign, b = high * sign
                box.low = simd_min(a, b)
                box.high = simd_max(a, b)
                box.normal = normal.map { $0 * sign }
            }
            box.low += offset
            box.high += offset
            return box
        }
    }

    private var boxes: [Box] = []
    private var bottom = Float.infinity
    private var top = -Float.infinity

    var heightRange: ClosedRange<Float> { boxes.isEmpty ? 0...0 : bottom...top }

    /// Native texel height of the supporting plane in model coordinates.
    private let baseZ: Float
    private let silhouetteInk: Bool

    init(baseZ: Int = 0, silhouetteInk: Bool = true) {
        self.baseZ = Float(baseZ)
        self.silhouetteInk = silhouetteInk
    }

    mutating func box(_ x: Int, _ y: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int, _ color: UInt32,
                      material: CityVoxelMaterial = .matte, emission: UInt8 = 0, emissionGroup: UInt16 = 0,
                      normal: SIMD3<Float>? = nil, ao: UInt8 = 0) {
        guard w > 0, d > 0, h > 0 else { return }
        let low = SIMD3(Float(x), Float(y), Float(z))
        let high = low + SIMD3(Float(w), Float(d), Float(h))
        let unitNormal = normal.flatMap { value -> SIMD3<Float>? in
            let lengthSquared = simd_length_squared(value)
            return lengthSquared > 0 ? value / lengthSquared.squareRoot() : nil
        }
        bottom = min(bottom, low.z)
        top = max(top, high.z)
        boxes.append(Box(low: low, high: high, normal: unitNormal, color: color,
                         material: material, emission: emission, emissionGroup: emissionGroup, ao: ao))
    }

    struct Course {
        let z, width, depth, height: Int
        let color: UInt32
        let material: CityVoxelMaterial
        let emission, ao: UInt8
        let group: UInt16

        init(_ z: Int, _ width: Int, _ depth: Int, _ height: Int, _ color: UInt32,
             _ material: CityVoxelMaterial = .matte, emission: UInt8 = 0, ao: UInt8 = 0, group: UInt16 = 0) {
            (self.z, self.width, self.depth, self.height) = (z, width, depth, height)
            (self.color, self.material, self.emission, self.ao, self.group) = (color, material, emission, ao, group)
        }
    }

    /// Lay a centered profile in authored order, including coats on coincident faces.
    mutating func courses(_ profile: [Course], x: Int = 0, y: Int = 0, z: Int = 0, lit: Bool = true) {
        for course in profile {
            box(x - course.width / 2, y - course.depth / 2, z + course.z,
                course.width, course.depth, course.height, course.color, material: course.material,
                emission: lit ? course.emission : 0, emissionGroup: course.group, ao: course.ao)
        }
    }

    /// Visit the four corners in row order, with the far pair first.
    static func corners(x: (Int, Int), y: (Int, Int), _ visit: (Int, Int) -> Void) {
        visit(x.0, y.0)
        visit(x.1, y.0)
        visit(x.0, y.1)
        visit(x.1, y.1)
    }

    /// Draw a pair of full spans along the X and Y axes, in that order.
    mutating func cross(x: Int = 0, y: Int = 0, z: Int, span: Int, thickness: Int, height: Int,
                        color: UInt32, material: CityVoxelMaterial = .matte, emission: UInt8 = 0) {
        box(x - span / 2, y - thickness / 2, z, span, thickness, height, color, material: material, emission: emission)
        box(x - thickness / 2, y - span / 2, z, thickness, span, height, color, material: material, emission: emission)
    }

    /// Partition solids, including trim on coincident faces, in authored order. A char pass
    /// replaces only the intersected material; its fresh cut faces lose normals and room IDs.
    mutating func carve(x: Int, y: Int, z: Int, w: Int, d: Int, h: Int, char: UInt32? = nil, glow: UInt8 = 0) {
        guard w > 0, d > 0, h > 0, top > Float(z), bottom < Float(z + h) else { return }
        let low = XYZ(Float(x), Float(y), Float(z)), high = low + XYZ(Float(w), Float(d), Float(h))
        var carved: [Box] = []
        carved.reserveCapacity(boxes.count)
        bottom = .infinity; top = -.infinity
        func append(_ b: Box) { carved.append(b); bottom = min(bottom, b.low.z); top = max(top, b.high.z) }
        for var box in boxes {
            let a = simd_max(low, box.low), b = simd_min(high, box.high)
            guard a.x < b.x, a.y < b.y, a.z < b.z else { append(box); continue }
            for axis in 0..<3 {
                if box.low[axis] < a[axis] { var p = box; p.high[axis] = a[axis]; append(p); box.low[axis] = a[axis] }
                if box.high[axis] > b[axis] { var p = box; p.low[axis] = b[axis]; append(p); box.high[axis] = b[axis] }
            }
            if let char, box.material != .glass {
                append(.init(low: a, high: b, normal: nil, color: char, material: .slate, emission: glow, emissionGroup: 0, ao: 42)) }
        }
        boxes = carved
    }

    func reflectingY(_ reflect: Bool) -> Self {
        guard reflect else { return self }
        var result = self
        result.boxes = boxes.map { $0.transformed(sign: SIMD3(1, -1, 1)) }
        return result
    }

    /// Rebase coarse-authored geometry onto the native texel grid before
    /// composing it with an actor. Bounds can be rescaled in place.
    mutating func magnify(by factor: Float) {
        precondition(baseZ == 0 && factor > 0)
        bottom *= factor
        top *= factor
        for i in boxes.indices {
            boxes[i].low *= factor
            boxes[i].high *= factor
        }
    }

    /// Compose a native stamp in the same grid. A half-turn around Z keeps
    /// its boxes axis-aligned and lets interior objects correctly occlude it.
    mutating func add(_ other: Self, at offset: SIMD3<Float>, reversed: Bool) {
        bottom = min(bottom, other.bottom + offset.z)
        top = max(top, other.top + offset.z)
        if !reversed && offset == .zero { boxes.append(contentsOf: other.boxes); return }
        let sign: SIMD3<Float>? = reversed ? SIMD3(-1, -1, 1) : nil
        for box in other.boxes { boxes.append(box.transformed(sign: sign, offset: offset)) }
    }

    /// Texel-to-screen-pixel map matches IsoProjection after canceling the 36 texels per
    /// world unit and the horizontal scale. Pixel centers land at integer + 0.5.
    func rasterize(angle: Int = 0, stride: Int = 1, modelScale: Float = 1) -> CityVoxelBuffer {
        let scale = 1 / Float(stride)
        let projection = Projection.view(angle)
        guard let bounds = bounds(in: projection, scale: scale) else {
            return CityVoxelBuffer(width: 1, height: 1, anchor: .zero, pixels: [.clear],
                                   stride: stride, modelScale: modelScale)
        }
        var pixels = [CityVoxelPixel](repeating: .clear, count: bounds.width * bounds.height)
        pixels.withUnsafeMutableBufferPointer { pixels in
            for box in boxes {
                let customNormal = box.normal.map { projection.rotate($0) }
                projection.faces(low: box.low * scale, high: box.high * scale) { quad, face in
                    let normal = customNormal ?? projection.rotate(face.normal)
                    let plane = face.depth(in: projection)
                    var texel = CityVoxelPixel(color: box.color, alpha: 255, normal: normal, z: 0,
                                               material: box.material, ao: box.ao, emission: box.emission, rim: 0,
                                               emissionGroup: box.emissionGroup)
                    quad.spans(in: bounds) { y, startX, endX in
                        let row = (y - bounds.top) * bounds.width - bounds.left
                        let baseZ = plane.bias.addingProduct(plane.dy, Float(y) + 0.5)
                        for x in startX..<endX {
                            let i = row + x
                            let z = baseZ.addingProduct(plane.dx, Float(x) + 0.5)
                            // Along an isometric view ray, greater world Z is nearer. Let
                            // later boxes paint coplanar trim without fighting rounding noise.
                            if pixels[i].alpha == 0 || z + 0.0005 >= pixels[i].z {
                                texel.z = z
                                pixels[i] = texel
                            }
                        }
                    }
                }
            }
            Self.finish(pixels, width: bounds.width, height: bounds.height,
                        pitch: Float(stride), baseZ: baseZ, modelScale: modelScale, silhouetteInk: silhouetteInk)
        }
        return CityVoxelBuffer(width: bounds.width, height: bounds.height, anchor: bounds.anchor, pixels: pixels,
                               stride: stride, modelScale: modelScale)
    }

    enum ShadowLayer: Int { case combined, opaqueCast, contact }

    /// The cast and widened sole prints are separate unions. Combine their
    /// coverage only once, even where many boxes share a face. A jump can
    /// live in the pose itself or in the elevation of the entire sprite.
    func shadow(lighting: CityLighting.Sample, angle: Int = 0, stride: Int = 1,
                elevation: Int = 0, layer: ShadowLayer = .combined) -> (image: CGImage, anchor: CGPoint)? {
        let scale = 1 / Float(stride)
        // Rasterize the cache bucket itself, not the exact pose of the
        // first visitor. Offsets are quarter units for a ten-unit height.
        let key = lighting.geometryKey
        guard layer != .opaqueCast || key.castAlpha > 0 else { return nil }
        let cast = layer == .opaqueCast ? 1 : layer == .contact ? 0 : Double(key.castAlpha) * CityBayer.castGain / 255
        let dx = Float(key.shadowXQuarterUnits) / 40, dy = Float(key.shadowYQuarterUnits) / 40
        let ray = SIMD2(dx - dy, (dx + dy) * Float(IsoProjection.fy / IsoProjection.s))
        let projection = Projection(angle: angle, z: ray)
        let floor = Projection(angle: angle, z: .zero)
        let rise = Float(elevation) - baseZ
        var lowest = Float.infinity
        var lower = SIMD2<Float>(repeating: .infinity), upper = -lower
        for box in boxes where box.high.z > baseZ {
            lowest = min(lowest, max(baseZ, box.low.z))
            guard cast > 0 else { continue }
            let (lo, hi) = projection.extrema(low: SIMD3(box.low.x, box.low.y, max(baseZ, box.low.z) + rise),
                                              high: SIMD3(box.high.x, box.high.y, box.high.z + rise))
            lower = simd_min(lower, lo)
            upper = simd_max(upper, hi)
        }
        let weight = layer == .opaqueCast ? 0 : max(0, 1 - (lowest + rise) / 24)
        let contact = Double(key.contactAlpha) / 255 * Double(weight)
        let pad = SIMD3<Float>(2, 2, 0) * weight
        let shrink = 0.65 + weight * 0.35
        let sole = lowest + 6
        if contact > 0 {
            for box in boxes where box.high.z > baseZ && box.low.z <= sole {
                let (lo, hi) = floor.extrema(low: box.low * shrink - pad, high: box.high * shrink + pad)
                lower = simd_min(lower, lo)
                upper = simd_max(upper, hi)
            }
        }
        guard lower.x.isFinite else { return nil }
        let bounds = Bounds(left: Int((lower.x * scale).rounded(.down)), top: Int((lower.y * scale).rounded(.down)),
                            right: Int((upper.x * scale).rounded(.up)), bottom: Int((upper.y * scale).rounded(.up)))
        let bytesPerRow = bounds.width * MemoryLayout<UInt32>.stride
        func ink(_ opacity: Double) -> UInt32 {
            let alpha = UInt32((min(1, max(0, opacity)) * 255).rounded())
            return (alpha << 24) | ((16 * alpha / 255) << 16) | ((17 * alpha / 255) << 8) | (38 * alpha / 255)
        }
        let castInk = ink(cast), both = ink(cast + contact * (1 - cast))
        // A blue-channel LSB distinguishes equal-quantized alpha values
        // while unioning overlapping sole spans in the output buffer.
        var soleInk = ink(contact)
        if soleInk != 0 && soleInk == castInk { soleInk ^= 1 }
        var bytes = Data(count: bytesPerRow * bounds.height)
        bytes.withUnsafeMutableBytes { raw in
            let pixels = raw.bindMemory(to: UInt32.self)
            if cast > 0 {
                for box in boxes where box.high.z > baseZ {
                    var low = box.low, high = box.high
                    low.z = max(baseZ, low.z) + rise
                    high.z += rise
                    projection.faces(low: low * scale, high: high * scale) { quad, _ in
                        quad.spans(in: bounds) { y, startX, endX in
                            let row = (y - bounds.top) * bounds.width - bounds.left
                            for x in startX..<endX where CityBayer.rank(x, y) < CityBayer.castCoverage {
                                pixels[row + x] = castInk
                            }
                        }
                    }
                }
            }
            if contact > 0 {
                for box in boxes where box.high.z > baseZ && box.low.z <= sole {
                    floor.faces(low: (box.low * shrink - pad) * scale, high: (box.high * shrink + pad) * scale) { quad, _ in
                        quad.spans(in: bounds) { y, startX, endX in
                            let row = (y - bounds.top) * bounds.width - bounds.left
                            for x in startX..<endX {
                                let p = pixels[row + x]
                                pixels[row + x] = p == 0 ? soleInk : p == castInk ? both : p
                            }
                        }
                    }
                }
            }
        }
        guard let provider = CGDataProvider(data: bytes as CFData),
              let image = CGImage(width: bounds.width, height: bounds.height,
                                  bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)
                                      .union(.byteOrder32Little),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return nil }
        return (image, bounds.anchor)
    }

    private func bounds(in projection: Projection, scale: Float) -> Bounds? {
        var low = SIMD2<Float>(repeating: .infinity)
        var high = -low
        for box in boxes {
            let (lo, hi) = projection.extrema(low: box.low, high: box.high)
            low = simd_min(low, lo)
            high = simd_max(high, hi)
        }
        guard low.x.isFinite else { return nil }
        low *= scale
        high *= scale
        return Bounds(left: Int(low.x.rounded(.down)), top: Int(low.y.rounded(.down)),
                      right: Int(high.x.rounded(.up)), bottom: Int(high.y.rounded(.up)))
    }

    private static func finish(_ pixels: UnsafeMutableBufferPointer<CityVoxelPixel>, width: Int, height: Int,
                               pitch: Float, baseZ: Float, modelScale: Float, silhouetteInk: Bool) {
        // Each crease sample covers a wider world-space strip on enlarged stamps.
        // Reduce its ink, not the authored occlusion or ground contact.
        let creaseCoverage = 1 / max(1, modelScale)
        for y in 0..<height {
            let row = y * width
            for x in 0..<width {
                let i = row + x
                guard pixels[i].alpha != 0 else { continue }
                let left = x > 0 && pixels[i - 1].alpha != 0
                let right = x < width - 1 && pixels[i + 1].alpha != 0
                let above = y > 0 && pixels[i - width].alpha != 0
                let below = y < height - 1 && pixels[i + width].alpha != 0
                if silhouetteInk {
                    let neighbors = (left ? 1 : 0) + (right ? 1 : 0) + (above ? 1 : 0) + (below ? 1 : 0)
                    // One-texel inward ink; opaque silhouette tips have
                    // stronger coverage than a straight edge.
                    if neighbors < 4 { pixels[i].rim = UInt8(252 - neighbors * 16) }
                }

                // A positive change of depth gradient marks a concave crease or an
                // overlap. Opposite samples cancel the gradient of a flat visible face
                // regardless of angle or the designer's shading-normal override.
                let z = pixels[i].z
                var crease: Float = 0
                if left && right { crease = max(crease, pixels[i - 1].z + pixels[i + 1].z - 2 * z) }
                if above && below { crease = max(crease, pixels[i - width].z + pixels[i + width].z - 2 * z) }
                crease *= pitch
                let height = z * pitch - baseZ
                let creaseAO: Float = crease > 5 ? 88 : crease > 2.5 ? 65 : crease > 1.2 ? 42 : crease > 0.6 ? 24 : 0
                let groundAO: UInt8 = height >= 0 && height < 2 && pixels[i].normal.z < 0.5 ? (height < 1 ? 48 : 24) : 0
                pixels[i].ao = max(pixels[i].ao, max(UInt8((creaseAO * creaseCoverage).rounded()), groundAO))
            }
        }
    }

    struct Bounds {
        let left: Int
        let top: Int
        let right: Int
        let bottom: Int

        var width: Int { right - left }
        var height: Int { bottom - top }
        var anchor: CGPoint { CGPoint(x: -left, y: -top) }
    }

    private struct Projection {
        let x: SIMD2<Float>
        let y: SIMD2<Float>
        let z: SIMD2<Float>
        let cosine: Float
        let sine: Float
        let xSide: Float
        let ySide: Float

        static func view(_ angle: Int) -> Self {
            Self(angle: angle, z: SIMD2(0, -Float(IsoProjection.fz / IsoProjection.s)))
        }

        func extrema(low: SIMD3<Float>, high: SIMD3<Float>) -> (SIMD2<Float>, SIMD2<Float>) {
            let origin = x * low.x + y * low.y + z * low.z
            let u = x * (high.x - low.x), v = y * (high.y - low.y), w = z * (high.z - low.z)
            return (origin + simd_min(u, .zero) + simd_min(v, .zero) + simd_min(w, .zero),
                    origin + simd_max(u, .zero) + simd_max(v, .zero) + simd_max(w, .zero))
        }

        init(angle: Int, z: SIMD2<Float>) {
            let heading = CityVoxelStack.directions[angle & 15]
            let cosine = heading.x, sine = heading.y
            let pitch = Float(IsoProjection.fy / IsoProjection.s)
            let x = SIMD2(cosine - sine, pitch * (cosine + sine))
            let y = SIMD2(-sine - cosine, pitch * (cosine - sine))
            self.x = x
            self.y = y
            self.z = z
            self.cosine = cosine
            self.sine = sine
            // Cross products of the screen-map rows are the view ray components.
            // Its Z component is positive, so the top and these two sides face it.
            self.xSide = Self.side(y.x * z.y - y.y * z.x)
            self.ySide = Self.side(z.x * x.y - z.y * x.x)
        }

        private static func side(_ determinant: Float) -> Float {
            determinant > 0.000001 ? 1 : determinant < -0.000001 ? -1 : 0
        }

        func rotate(_ normal: SIMD3<Float>) -> SIMD3<Float> {
            SIMD3(cosine * normal.x - sine * normal.y,
                  sine * normal.x + cosine * normal.y, normal.z)
        }

        func faces(low: SIMD3<Float>, high: SIMD3<Float>, _ draw: (Quad, Face) -> Void) {
            let x0 = x * low.x, x1 = x * high.x
            let y0 = y * low.y, y1 = y * high.y
            let z0 = z * low.z, z1 = z * high.z
            let ll = x0 + y0, hl = x1 + y0, hh = x1 + y1, lh = x0 + y1
            let a = ll + z1, b = hl + z1, c = hh + z1, d = lh + z1
            draw(Quad(a, b, c, d), .top(high.z))
            if xSide > 0 {
                draw(Quad(hl + z0, hh + z0, c, b), .x(high.x, xSide))
            } else if xSide < 0 {
                draw(Quad(ll + z0, lh + z0, d, a), .x(low.x, xSide))
            }
            if ySide > 0 {
                draw(Quad(lh + z0, hh + z0, c, d), .y(high.y, ySide))
            } else if ySide < 0 {
                draw(Quad(ll + z0, hl + z0, b, a), .y(low.y, ySide))
            }
        }
    }

    private struct DepthPlane {
        let dx: Float
        let dy: Float
        let bias: Float
    }

    private enum Face {
        case top(Float)
        case x(Float, Float)
        case y(Float, Float)

        var normal: SIMD3<Float> {
            switch self {
            case .top: SIMD3(0, 0, 1)
            case .x(_, let sign): SIMD3(sign, 0, 0)
            case .y(_, let sign): SIMD3(0, sign, 0)
            }
        }

        func depth(in projection: Projection) -> DepthPlane {
            switch self {
            case .top(let z):
                return DepthPlane(dx: 0, dy: 0, bias: z)
            case .x(let x, _):
                return Self.wallDepth(fixed: projection.x * x, tangent: projection.y, zPitch: projection.z.y)
            case .y(let y, _):
                return Self.wallDepth(fixed: projection.y * y, tangent: projection.x, zPitch: projection.z.y)
            }
        }

        private static func wallDepth(fixed: SIMD2<Float>, tangent: SIMD2<Float>, zPitch: Float) -> DepthPlane {
            let slope = tangent.y / tangent.x
            let reciprocal = 1 / zPitch
            return DepthPlane(dx: -slope * reciprocal, dy: reciprocal,
                              bias: (slope * fixed.x - fixed.y) * reciprocal)
        }
    }

    private struct Edge {
        let low: SIMD2<Float>
        let highY: Float
        let dxPerY: Float

        init(_ a: SIMD2<Float>, _ b: SIMD2<Float>) {
            let (low, high) = a.y <= b.y ? (a, b) : (b, a)
            self.low = low
            highY = high.y
            dxPerY = high.y == low.y ? 0 : (high.x - low.x) / (high.y - low.y)
        }

        func extend(at y: Float, left: inout Float, right: inout Float) {
            if low.y <= y && y < highY {
                let x = low.x.addingProduct(y - low.y, dxPerY)
                left = min(left, x)
                right = max(right, x)
            }
        }
    }

    struct Quad {
        let a: SIMD2<Float>
        let b: SIMD2<Float>
        let c: SIMD2<Float>
        let d: SIMD2<Float>

        init(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>, _ d: SIMD2<Float>) {
            self.a = a
            self.b = b
            self.c = c
            self.d = d
        }

        func spans(in bounds: Bounds, _ draw: (_ y: Int, _ startX: Int, _ endX: Int) -> Void) {
            let startY = max(bounds.top, Self.sampleStart(min(min(a.y, b.y), min(c.y, d.y))))
            let endY = min(bounds.bottom, Self.sampleStart(max(max(a.y, b.y), max(c.y, d.y))))
            guard startY < endY else { return }
            let ab = Edge(a, b), bc = Edge(b, c), cd = Edge(c, d), da = Edge(d, a)
            for y in startY..<endY {
                let sampleY = Float(y) + 0.5
                var left: Float = .infinity
                var right: Float = -.infinity
                ab.extend(at: sampleY, left: &left, right: &right)
                bc.extend(at: sampleY, left: &left, right: &right)
                cd.extend(at: sampleY, left: &left, right: &right)
                da.extend(at: sampleY, left: &left, right: &right)
                guard left < right else { continue }
                let startX = max(bounds.left, Self.sampleStart(left))
                let endX = min(bounds.right, Self.sampleStart(right))
                if startX < endX { draw(y, startX, endX) }
            }
        }

        // Half-open center coverage gives a common edge to exactly one adjacent face.
        private static func sampleStart(_ edge: Float) -> Int { Int((edge - 0.5).rounded(.up)) }
    }
}

/// A damage field in model texels, applied before either the color or shadow raster is built.
struct StructuralDamage {
    let span: Pavilion.RoofSpan, bottom: Int, seed: UInt32
    var entrance: Int? = nil
    func noise(_ n: Int) -> Int { let v = (seed ^ UInt32(truncatingIfNeeded: n)) &* 0x9e3779b9
        return Int(v ^ (v >> 16)) }
    func carve(_ s: inout Voxels, _ x: Int, _ y: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int, soot: Int = 0) {
        if soot > 0 { s.carve(x: x - soot, y: y - soot, z: z - soot, w: w + 2 * soot, d: d + 2 * soot, h: h + 2 * soot,
                             char: noise(x ^ y) % 3 == 0 ? 0x201C24 : CityVoxelRuins.char) }
        s.carve(x: x, y: y, z: z, w: w, d: d, h: h) }
    /// Stepped bowl, excavated from the full lip down to the bed, not a dark decal.
    func crater(_ s: inout Voxels) {
        let r = span.w / 2, depth = span.z - bottom
        for i in -6...6 {
            let x = span.x + (i + 6) * span.w / 13, w = span.x + (i + 7) * span.w / 13 - x
            let reach = Int(Float(r * r * (45 - i * i) / 45).squareRoot()), chip = noise(i) % max(2, r / 6)
            for shelf in 0...2 {
                let d = reach * (10 - 3 * shelf) / 10, floor = bottom + depth * (i * i + (2 - shelf) * 18) / 90
                carve(&s, x, span.y + r - d + chip, floor, w, 2 * d - chip, span.z - floor, soot: 1) } } }
}

extension CityVoxelStack {
    /// Snaps a heading (radians, counter-clockwise from +X) to one of the
    /// 16 stamp angles `rasterize(angle:)` accepts.
    static func angleStep(heading: CGFloat) -> Int {
        Int((heading * 8 / .pi).rounded()) & 15
    }

    /// The heading a stamp angle turns the asset's local +X onto.
    static func heading(angleStep: Int) -> CGFloat {
        CGFloat(angleStep & 15) * .pi / 8
    }

    /// Screen offset (stamp pixels per texel, before scale) the rasterizer
    /// draws one texel along the local ground vector `local` at `angleStep`.
    static func screenDirection(local: CGVector, angleStep: Int) -> CGVector {
        let projection = Projection(angle: angleStep, z: .zero)
        let offset = projection.x * Float(local.dx) + projection.y * Float(local.dy)
        return CGVector(dx: CGFloat(offset.x), dy: CGFloat(offset.y))
    }

    var isEmpty: Bool { boxes.isEmpty }

    /// Lowest box floor in world units (negative for masonry hung below the pivot).
    var worldBottom: CGFloat {
        CGFloat(heightRange.lowerBound) / Self.groundTexelsPerWorldUnit
    }

    /// Ground half extents about the stamp origin along the asset's own
    /// X/Y axes, and the top of the tallest box, in world units.
    var worldExtent: (halfX: CGFloat, halfY: CGFloat, height: CGFloat) {
        var halfX: Float = 0, halfY: Float = 0, top: Float = 0
        for box in boxes {
            halfX = max(halfX, abs(box.low.x), abs(box.high.x))
            halfY = max(halfY, abs(box.low.y), abs(box.high.y))
            top = max(top, box.high.z)
        }
        let unit = Self.groundTexelsPerWorldUnit
        return (CGFloat(halfX) / unit, CGFloat(halfY) / unit, CGFloat(top) / unit)
    }

    /// Largest half-extent, in world units, of the boxes standing on the
    /// ground plane: the part of the stack that actually touches the plate.
    var groundFootHalfExtent: CGFloat {
        var half: Float = 0
        for box in boxes where box.low.z == 0 {
            half = max(half, abs(box.low.x), abs(box.high.x), abs(box.low.y), abs(box.high.y))
        }
        return CGFloat(half) / Self.groundTexelsPerWorldUnit
    }
}
