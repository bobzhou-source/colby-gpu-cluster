import CoreGraphics
import Foundation
import simd

/// A low-relief reconstruction of one authored frame. Silhouettes stay on the
/// original pixel grid; distance to the alpha edge models the large forms and
/// a small luminance bevel models folds, stone seams and canopy clusters.
final class CityHeroRelief {
    enum Profile: Equatable {
        case kaiju, titan, actor, tree, picnic, blanket

        init?(cacheKey: String) {
            if cacheKey.hasPrefix("landmark.kaiju#") || cacheKey.hasPrefix("landmark.kaiju.") {
                self = .kaiju
            } else if cacheKey.hasPrefix("landmark.titan#") || cacheKey.hasPrefix("landmark.titan.") {
                self = .titan
            } else if cacheKey.hasPrefix("actor.") {
                self = .actor
            } else if cacheKey.hasPrefix("tree.") {
                self = .tree
            } else if cacheKey.hasPrefix("prop.picnic.blanket") {
                self = .blanket
            } else if cacheKey.hasPrefix("prop.picnic") {
                self = .picnic
            } else {
                return nil
            }
        }

        var bevelFraction: Float {
            switch self {
            case .kaiju, .tree: 0.13
            case .titan: 0.095
            case .actor: 0.17
            case .picnic, .blanket: 0.10
            }
        }

        var sculpt: Float {
            switch self {
            case .titan: 0.74
            case .kaiju, .tree: 0.62
            case .actor: 0.46
            case .picnic, .blanket: 0.44
            }
        }

        func platformTop(x: Float, y: Float, height: Float) -> (z: Float, upright: Float) {
            switch self {
            case .blanket:
                // The basket sits over the rhombus. Infer its height separately
                // so the gingham checks cannot become mountains under side light.
                let halfWidth = min(0.17, 0.09 + max(0, y - 0.07) * 0.45)
                let basket = (1 - smoothstep(0.82, 1.04, abs(x - 0.51) / halfWidth))
                    * (1 - smoothstep(0.47, 0.58, y))
                return (max(0, 0.55 - y) * height * 0.72 * basket, basket)
            case .picnic:
                let sheetBack = 0.41 + abs(x - 0.5) * 0.54
                let basket = (1 - smoothstep(0.12, 0.17, abs(x - 0.34)))
                    * (1 - smoothstep(0.68, 0.77, y))
                let corgi = (1 - smoothstep(0.09, 0.15, abs(x - 0.65)))
                    * smoothstep(0.48, 0.56, y) * (1 - smoothstep(0.77, 0.86, y))
                let aboveSheet = max(0, sheetBack - y)
                return ((aboveSheet + (basket + corgi) * 0.11) * height * 0.75,
                        max(max(basket, corgi), smoothstep(0, 0.09, aboveSheet)))
            default:
                return (0, 1)
            }
        }

        func material(y: Float, height: Float, upright: Float, color: UInt32) -> CityVoxelMaterial {
            switch self {
            case .titan:
                let r = (color >> 16) & 255, g = (color >> 8) & 255, b = color & 255
                return g > r + 5 && g > b + 8 ? .foliage : .stone
            case .tree:
                let r = (color >> 16) & 255, g = (color >> 8) & 255, b = color & 255
                return y > height * 0.73 && r > g && r > b ? .wood : .foliage
            case .picnic, .blanket:
                return upright > 0.7 ? .wood : .matte
            case .kaiju, .actor:
                return .matte
            }
        }
    }

    let source: CGImage
    /// A refresh can replace PNG contents without changing a manifest key.
    let cacheID = UUID().uuidString
    private let native: CityVoxelBuffer
    private let strayGlow: [Int]
    let emits: Bool

    var cost: Int { native.pixels.count * MemoryLayout<CityVoxelPixel>.stride }

    init?(source: CGImage, emissive: CGImage?, anchor: CGPoint, profile: Profile) {
        let w = source.width, h = source.height
        guard let canvas = Self.rgbaContext(source), let data = canvas.data else { return nil }
        let glowCanvas = emissive.flatMap { $0.width == w && $0.height == h ? Self.rgbaContext($0) : nil }
        let rgba = data.assumingMemoryBound(to: UInt8.self)
        let glow = glowCanvas?.data?.assumingMemoryBound(to: UInt8.self)
        defer {
            withExtendedLifetime(canvas) {}
            withExtendedLifetime(glowCanvas) {}
        }

        let count = w * h
        var distance = [UInt16](repeating: 0, count: count)
        var luminance = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let index = i * 4
            let alpha = rgba[index + 3]
            guard alpha > 0 else { continue }
            luminance[i] = (0.2126 * Float(rgba[index]) + 0.7152 * Float(rgba[index + 1])
                + 0.0722 * Float(rgba[index + 2])) / Float(alpha)
            if alpha >= 32 { distance[i] = 4096 }
        }
        Self.distanceToEdge(&distance, width: w, height: h)
        let radius = max(3, Float(min(w, h)) * profile.bevelFraction)
        let rise = radius * profile.sculpt
        var depth = [Float](repeating: 0, count: count)
        for i in 0..<count where distance[i] > 0 {
            let u = min(1, Float(distance[i]) / (3 * radius))
            depth[i] = rise * u * (2 - u)
        }

        // Projection rows are (1, -1, 0) and (k, k, -1). Use the
        // corresponding right/up axes and the view ray for world-space normals.
        let k = Float(IsoProjection.fy / IsoProjection.s)
        let right = simd_normalize(SIMD3<Float>(1, -1, 0))
        let up = simd_normalize(SIMD3<Float>(-k, -k, 1))
        let face = simd_normalize(SIMD3<Float>(1, 1, 2 * k))
        let top = SIMD3<Float>(0, 0, 1)
        let clear = CityVoxelPixel(color: 0, alpha: 0, normal: top, z: 0, material: .matte, ao: 0, emission: 0, rim: 0)
        var pixels = [CityVoxelPixel]()
        pixels.reserveCapacity(count)
        var strayGlow = [Int]()
        var emits = false
        let platform = profile == .picnic || profile == .blanket
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                let index = i * 4
                let alpha = rgba[index + 3]
                let glowValue = glow.map { max($0[index], $0[index + 1], $0[index + 2]) } ?? 0
                guard alpha > 0 || glowValue > 0 else { pixels.append(clear); continue }

                let l = x > 0 ? i - 1 : i
                let r = x + 1 < w ? i + 1 : i
                let t = y > 0 ? i - w : i
                let b = y + 1 < h ? i + w : i
                let center = luminance[i]
                // Substituting center luminance at transparent neighbors keeps
                // the true shape gradient separate from outline brightness.
                let ll = distance[l] > 0 ? luminance[l] : center
                let lr = distance[r] > 0 ? luminance[r] : center
                let lt = distance[t] > 0 ? luminance[t] : center
                let lb = distance[b] > 0 ? luminance[b] : center
                let dx = (depth[r] - depth[l]) * 0.5 + max(-0.32, min(0.32, (lr - ll) * 1.65))
                let dy = (depth[b] - depth[t]) * 0.5 + max(-0.32, min(0.32, (lb - lt) * 1.65))
                let curved = face - dx * right + dy * up
                let surface = platform
                    ? profile.platformTop(x: Float(x) / Float(w), y: Float(y) / Float(h), height: Float(h))
                    : (z: Float.zero, upright: Float(1))
                let vector = platform ? top + (curved - top) * surface.upright : curved
                let normal = simd_normalize(vector)
                let rise = (Float(anchor.y) - Float(y) - 0.5) * (profile == .titan ? 0.63 : 1)
                let z = platform ? max(0.4, surface.z) : max(0, rise + depth[i] * 0.45)

                let edge = max(0, 1 - Float(distance[i]) / 11)
                let crease = max(0, (ll + lr + lt + lb) * 0.25 - center)
                let ao = UInt8(min(72, max(0, (0.49 - center) * 66 * (1 - edge) + crease * 40)))
                let rim = UInt8(edge * 188 * (0.47 + center * 0.53))
                var color = alpha > 0 ? Self.color(rgba, index: index, alpha: alpha) : 0
                if let glow, glowValue > 0 {
                    emits = true
                    if alpha == 0 { strayGlow.append(i) }
                    let authored = Self.color(glow, index: index, alpha: glow[index + 3])
                    let sourceGlow: UInt32
                    if profile == .kaiju {
                        // Transfer the golden plate stencil to icy blue without
                        // washing blue into eyes, belly, or the ink silhouette.
                        let value = max(center, Float(authored >> 16) / 255 * 0.48)
                        sourceGlow = Self.pack(UInt8(30 + 105 * value), UInt8(83 + 125 * value), UInt8(169 + 86 * value))
                    } else {
                        sourceGlow = authored
                    }
                    let mix = alpha == 0 ? 1 : min(1, Float(glowValue) / Float(alpha) * (profile == .kaiju ? 1.38 : 0.45))
                    color = Self.mix(color, sourceGlow, amount: mix)
                }
                let coverage = alpha > 0 ? alpha : (glow?[index + 3] ?? 0)
                pixels.append(CityVoxelPixel(
                    color: color, alpha: coverage, normal: normal, z: z,
                    material: profile.material(y: Float(y), height: Float(h), upright: surface.upright, color: color),
                    ao: ao, emission: glowValue, rim: rim
                ))
            }
        }
        self.source = source
        self.emits = emits
        self.strayGlow = strayGlow
        native = CityVoxelBuffer(width: w, height: h, anchor: anchor, pixels: pixels)
    }

    /// Variants reuse the relief instead of reconstructing it for every jacket
    /// hue, animation charge level or facing. Mirroring swaps +X/+Y as well as
    /// the output columns, so shadows and nearby lights stay fixed in the city.
    func buffer(mirrored: Bool, accentImage: CGImage?, emissionStep: Int, modelScale: Float = 1) -> CityVoxelBuffer {
        let accent = accentImage.flatMap(Self.rgbaContext)
        let rgba = accent?.data?.assumingMemoryBound(to: UInt8.self)
        defer { withExtendedLifetime(accent) {} }
        let w = native.width, h = native.height
        if !mirrored && rgba == nil && (!emits || emissionStep == 8) {
            return CityVoxelBuffer(width: w, height: h, anchor: native.anchor, pixels: native.pixels,
                                   modelScale: modelScale)
        }

        var pixels = [CityVoxelPixel]()
        pixels.reserveCapacity(w * h)
        for y in 0..<h {
            let row = y * w
            for x in 0..<w {
                let i = row + (mirrored ? w - 1 - x : x)
                let pixel = native.pixels[i]
                guard pixel.alpha > 0 else { pixels.append(pixel); continue }
                let n = pixel.normal
                let index = i * 4
                let color = rgba.flatMap { source in
                    let a = source[index + 3]
                    return a > 0 ? Self.color(source, index: index, alpha: a) : nil
                } ?? pixel.color
                let emission = UInt8((Int(pixel.emission) * emissionStep + 4) / 8)
                pixels.append(CityVoxelPixel(
                    color: color, alpha: pixel.alpha, normal: mirrored ? SIMD3(n.y, n.x, n.z) : n, z: pixel.z,
                    material: pixel.material, ao: pixel.ao, emission: emission, rim: pixel.rim
                ))
            }
        }
        if emissionStep < 8 {
            for i in strayGlow {
                let row = i / w, column = i % w
                let j = mirrored ? row * w + w - 1 - column : i
                let pixel = pixels[j]
                pixels[j] = CityVoxelPixel(
                    color: pixel.color, alpha: UInt8((Int(pixel.alpha) * emissionStep + 4) / 8),
                    normal: pixel.normal, z: pixel.z, material: pixel.material,
                    ao: pixel.ao, emission: pixel.emission, rim: pixel.rim
                )
            }
        }
        let anchor = mirrored ? CGPoint(x: CGFloat(w) - native.anchor.x, y: native.anchor.y) : native.anchor
        return CityVoxelBuffer(width: w, height: h, anchor: anchor, pixels: pixels, modelScale: modelScale)
    }

    /// Two linear chamfer passes over the pixel grid (3/4 orthogonal/diagonal).
    /// The implicit border is transparent, including tightly cropped sheets.
    private static func distanceToEdge(_ d: inout [UInt16], width w: Int, height h: Int) {
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                guard d[i] > 0 else { continue }
                if x == 0 || y == 0 { d[i] = 3; continue }
                var best = min(d[i - 1] + 3, d[i - w] + 3, d[i - w - 1] + 4)
                if x + 1 < w { best = min(best, d[i - w + 1] + 4) }
                d[i] = best
            }
        }
        for y in (0..<h).reversed() {
            for x in (0..<w).reversed() {
                let i = y * w + x
                guard d[i] > 0 else { continue }
                if x + 1 == w || y + 1 == h { d[i] = min(d[i], 3); continue }
                var best = min(d[i], d[i + 1] + 3, d[i + w] + 3, d[i + w + 1] + 4)
                if x > 0 { best = min(best, d[i + w - 1] + 4) }
                d[i] = best
            }
        }
    }

    private static func rgbaContext(_ image: CGImage) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let canvas = CGContext(
                  data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                  bytesPerRow: image.width * 4, space: space,
                  bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        canvas.interpolationQuality = .none
        canvas.setBlendMode(.copy)
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return canvas
    }

    private static func color(_ rgba: UnsafePointer<UInt8>, index: Int, alpha: UInt8) -> UInt32 {
        guard alpha > 0 else { return 0 }
        let a = Int(alpha)
        func straight(_ value: UInt8) -> UInt8 { UInt8(min(255, (Int(value) * 255 + a / 2) / a)) }
        return pack(straight(rgba[index]), straight(rgba[index + 1]), straight(rgba[index + 2]))
    }

    private static func pack(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> UInt32 {
        UInt32(r) << 16 | UInt32(g) << 8 | UInt32(b)
    }

    private static func mix(_ a: UInt32, _ b: UInt32, amount: Float) -> UInt32 {
        func channel(_ shift: Int) -> UInt8 {
            let start = Float((a >> shift) & 255), end = Float((b >> shift) & 255)
            return UInt8((start + (end - start) * amount).rounded())
        }
        return pack(channel(16), channel(8), channel(0))
    }
}

private func smoothstep(_ lo: Float, _ hi: Float, _ x: Float) -> Float {
    let u = max(0, min(1, (x - lo) / (hi - lo)))
    return u * u * (3 - 2 * u)
}
