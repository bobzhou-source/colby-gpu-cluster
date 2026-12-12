import CoreGraphics
import Foundation
import simd

enum CityVoxelMaterial: UInt8, Hashable, Sendable {
    case matte, stone, wood, glass, metal, slate, foliage
}

struct CityVoxelPixel: Sendable {
    let normal: SIMD3<Float>
    let color: UInt32
    var z: Float
    let alpha: UInt8
    let material: CityVoxelMaterial
    var ao: UInt8
    let emission: UInt8
    var rim: UInt8

    init(color: UInt32, alpha: UInt8, normal: SIMD3<Float>, z: Float, material: CityVoxelMaterial,
         ao: UInt8, emission: UInt8, rim: UInt8) {
        self.normal = normal
        self.color = color
        self.z = z
        self.alpha = alpha
        self.material = material
        self.ao = ao
        self.emission = emission
        self.rim = rim
    }

    fileprivate static let clear = CityVoxelPixel(
        color: 0, alpha: 0, normal: .zero, z: 0, material: .matte, ao: 0, emission: 0, rim: 0
    )
}

struct CityVoxelBuffer: Sendable {
    let width: Int
    let height: Int
    let anchor: CGPoint
    let pixels: [CityVoxelPixel]
}

/// Axis-aligned texel boxes in the asset's own axes. Only camera-facing surfaces are sliced
/// into screen rows; no work or storage is proportional to the enclosed voxel volume.
struct CityVoxelStack {
    private struct Box {
        let low: SIMD3<Float>
        let high: SIMD3<Float>
        let normal: SIMD3<Float>?
        let color: UInt32
        let material: CityVoxelMaterial
        let emission: UInt8
        let ao: UInt8
    }

    private var boxes: [Box] = []

    init() {}

    mutating func box(_ x: Int, _ y: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int, _ color: UInt32,
                      material: CityVoxelMaterial = .matte, emission: UInt8 = 0,
                      normal: SIMD3<Float>? = nil, ao: UInt8 = 0) {
        guard w > 0, d > 0, h > 0 else { return }
        let low = SIMD3(Float(x), Float(y), Float(z))
        let high = low + SIMD3(Float(w), Float(d), Float(h))
        let unitNormal = normal.flatMap { value -> SIMD3<Float>? in
            let lengthSquared = simd_length_squared(value)
            return lengthSquared > 0 ? value / lengthSquared.squareRoot() : nil
        }
        boxes.append(Box(low: low, high: high, normal: unitNormal, color: color,
                         material: material, emission: emission, ao: ao))
    }

    /// Texel-to-screen-pixel map matches IsoProjection after canceling the 36 texels per
    /// world unit and the horizontal scale. Pixel centers land at integer + 0.5.
    func rasterize(angle: Int = 0, stride: Int = 1) -> CityVoxelBuffer {
        let scale = 1 / Float(stride)
        let projection = Projection(angle: angle, z: SIMD2(0, -Float(IsoProjection.fz / IsoProjection.s)))
        guard let bounds = bounds(in: projection, scale: scale) else {
            return CityVoxelBuffer(width: 1, height: 1, anchor: .zero, pixels: [.clear])
        }
        var pixels = [CityVoxelPixel](repeating: .clear, count: bounds.width * bounds.height)
        pixels.withUnsafeMutableBufferPointer { pixels in
            for box in boxes {
                let customNormal = box.normal.map { projection.rotate($0) }
                projection.faces(low: box.low * scale, high: box.high * scale) { quad, face in
                    let normal = customNormal ?? projection.rotate(face.normal)
                    let plane = face.depth(in: projection)
                    var texel = CityVoxelPixel(color: box.color, alpha: 255, normal: normal, z: 0,
                                               material: box.material, ao: box.ao, emission: box.emission, rim: 0)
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
            Self.finish(pixels, width: bounds.width, height: bounds.height)
        }
        return CityVoxelBuffer(width: bounds.width, height: bounds.height, anchor: bounds.anchor, pixels: pixels)
    }

    /// Project the union of above-ground boxes onto the floor along the light rays. Each
    /// projected box is convex, so its three facing sides exactly cover its silhouette.
    /// Writing a single premultiplied value makes overlaps a union, not a darker shadow.
    func shadow(lighting: CityLighting.Sample, angle: Int = 0, stride: Int = 1) -> (image: CGImage, anchor: CGPoint)? {
        let scale = 1 / Float(stride)
        let alpha = UInt32((min(1, max(0, lighting.shadowOpacity)) * 255).rounded())
        guard alpha > 0 else { return nil }
        let heightReference: CGFloat = 10 // world units, as in the landscape shadow lighting
        let dx = lighting.shadowOffset.width
        let dy = lighting.shadowOffset.height
        // The lighting system stores its offset in ground X/Y. Project it before scaling
        // by height; it stays in world axes even when the asset turns.
        let ray = SIMD2(Float((dx - dy) / heightReference),
                        Float((dx + dy) * (IsoProjection.fy / IsoProjection.s) / heightReference))
        let projection = Projection(angle: angle, z: ray)
        guard let bounds = bounds(in: projection, scale: scale, aboveGround: true) else { return nil }
        let bytesPerRow = bounds.width * MemoryLayout<UInt32>.stride
        let ink = (alpha << 24) | ((29 * alpha / 255) << 16) | ((25 * alpha / 255) << 8) | (46 * alpha / 255)
        var bytes = Data(count: bytesPerRow * bounds.height)
        bytes.withUnsafeMutableBytes { raw in
            let pixels = raw.bindMemory(to: UInt32.self)
            for box in boxes where box.high.z > 0 {
                var low = box.low
                low.z = max(0, low.z)
                projection.faces(low: low * scale, high: box.high * scale) { quad, _ in
                    quad.spans(in: bounds) { y, startX, endX in
                        let row = (y - bounds.top) * bounds.width - bounds.left
                        for x in startX..<endX { pixels[row + x] = ink }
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

    private func bounds(in projection: Projection, scale: Float, aboveGround: Bool = false) -> Bounds? {
        var low = SIMD2<Float>(repeating: .infinity)
        var high = -low
        for box in boxes {
            if aboveGround && box.high.z <= 0 { continue }
            let z = aboveGround ? max(0, box.low.z) : box.low.z
            let origin = projection.x * box.low.x + projection.y * box.low.y + projection.z * z
            let u = projection.x * (box.high.x - box.low.x)
            let v = projection.y * (box.high.y - box.low.y)
            let w = projection.z * (box.high.z - z)
            low = simd_min(low, origin + simd_min(u, .zero) + simd_min(v, .zero) + simd_min(w, .zero))
            high = simd_max(high, origin + simd_max(u, .zero) + simd_max(v, .zero) + simd_max(w, .zero))
        }
        guard low.x.isFinite else { return nil }
        low *= scale
        high *= scale
        return Bounds(left: Int(low.x.rounded(.down)), top: Int(low.y.rounded(.down)),
                      right: Int(high.x.rounded(.up)), bottom: Int(high.y.rounded(.up)))
    }

    private static func finish(_ pixels: UnsafeMutableBufferPointer<CityVoxelPixel>, width: Int, height: Int) {
        for y in 0..<height {
            let row = y * width
            for x in 0..<width {
                let i = row + x
                guard pixels[i].alpha != 0 else { continue }
                let left = x > 0 && pixels[i - 1].alpha != 0
                let right = x < width - 1 && pixels[i + 1].alpha != 0
                let above = y > 0 && pixels[i - width].alpha != 0
                let below = y < height - 1 && pixels[i + width].alpha != 0
                let neighbors = (left ? 1 : 0) + (right ? 1 : 0) + (above ? 1 : 0) + (below ? 1 : 0)
                // One-texel inward ink. Silhouette tips have stronger coverage than a
                // straight edge; the light pass applies the dark, cool ink color.
                if neighbors < 4 { pixels[i].rim = UInt8(252 - neighbors * 16) }

                // A positive change of depth gradient marks a concave crease or an
                // overlap. Opposite samples cancel the gradient of a flat visible face
                // regardless of angle or the designer's shading-normal override.
                let z = pixels[i].z
                var crease: Float = 0
                if left && right { crease = max(crease, pixels[i - 1].z + pixels[i + 1].z - 2 * z) }
                if above && below { crease = max(crease, pixels[i - width].z + pixels[i + width].z - 2 * z) }
                let creaseAO: UInt8 = crease > 5 ? 88 : crease > 2.5 ? 65 : crease > 1.2 ? 42 : crease > 0.6 ? 24 : 0
                let groundAO: UInt8 = z >= 0 && z < 2 && pixels[i].normal.z < 0.5 ? (z < 1 ? 48 : 24) : 0
                pixels[i].ao = max(pixels[i].ao, max(creaseAO, groundAO))
            }
        }
    }

    private struct Bounds {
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

        init(angle: Int, z: SIMD2<Float>) {
            let radians = Double(angle & 15) * (.pi / 8)
            let c = Float(cos(radians))
            let s = Float(sin(radians))
            let cosine = abs(c) < 0.000001 ? 0 : c
            let sine = abs(s) < 0.000001 ? 0 : s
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

    private struct Quad {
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

    /// Ground half extents about the stamp origin along the asset's own
    /// X/Y axes, and the top of the tallest box, in world units.
    var worldExtent: (halfX: CGFloat, halfY: CGFloat, height: CGFloat) {
        var halfX: Float = 0, halfY: Float = 0, top: Float = 0
        for box in boxes {
            halfX = max(halfX, abs(box.low.x), abs(box.high.x))
            halfY = max(halfY, abs(box.low.y), abs(box.high.y))
            top = max(top, box.high.z)
        }
        let unit = CitySpriteAtlas.groundTexelsPerWorldUnit
        return (CGFloat(halfX) / unit, CGFloat(halfY) / unit, CGFloat(top) / unit)
    }

    /// Largest half-extent, in world units, of the boxes standing on the
    /// ground plane: the part of the stack that actually touches the plate.
    var groundFootHalfExtent: CGFloat {
        let half = boxes.filter { $0.low.z == 0 }
            .map { max(abs($0.low.x), abs($0.high.x), abs($0.low.y), abs($0.high.y)) }
            .max() ?? 0
        return CGFloat(half) / CitySpriteAtlas.groundTexelsPerWorldUnit
    }
}
