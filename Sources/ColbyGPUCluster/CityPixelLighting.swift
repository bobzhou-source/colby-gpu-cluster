import CoreGraphics
import Foundation
import simd
import SwiftUI

enum CityBayer {
    static let castCoverage = 10
    static let castGain = 16.0 / Double(castCoverage)
    static func rank(_ x: Int, _ y: Int) -> Int {
        Int((UInt64(0x5D7F_91B3_6E4C_A280) >> (((y & 3) * 4 + (x & 3)) * 4)) & 15)
    }
}

/// Both bodies follow this world-space orbit; the moon retraces it after dusk.
enum CityLighting {
    private static let maximumReach = 16.0
    struct GeometryKey: Hashable, Sendable { let shadowXQuarterUnits, shadowYQuarterUnits, castAlpha, contactAlpha: Int }
    struct Sample: Equatable, Sendable {
        let orbit: SIMD3<Float>, ambientIntensity, directionalIntensity, localLightIntensity: Double
        let altitude, screenSide: Double, shadowOffset: CGSize
        let shadowOpacity, contactOpacity: Double
        var castInkOpacity: Double { shadowOpacity * CityBayer.castGain }
        var geometryKey: GeometryKey {
            GeometryKey(shadowXQuarterUnits: Int((shadowOffset.width * 4).rounded()), shadowYQuarterUnits: Int((shadowOffset.height * 4).rounded()),
                        castAlpha: Int((shadowOpacity * 255).rounded()), contactAlpha: Int((contactOpacity * 255).rounded()))
        }
        func displacement(height: CGFloat) -> CGSize { CGSize(width: shadowOffset.width * height / 10, height: shadowOffset.height * height / 10) }
    }
    static func castShadowMargin(height: CGFloat) -> CGSize {
        let reach = maximumReach * max(0, height) / 10 * CGFloat(2).squareRoot()
        return CGSize(width: reach * IsoProjection.s, height: reach * IsoProjection.fy)
    }
    private static func track(_ p: Double) -> (altitude: Double, azimuth: Double, side: Double) {
        // Cross the isometric diagonal only late and low, when the cast clears the roof.
        let tail = max(0, p - 0.92) / (1 - 0.92), slope = 90 / 0.92
        let azimuth = (-45 + slope * p + (115 - slope) * tail * tail) * .pi / 180
        return (sin(.pi * p), azimuth, sin(.pi / 4 - azimuth))
    }
    static func celestialPosition(palette: CityPalette.Sample) -> CGPoint {
        let body = track(palette.sunProgress)
        return CGPoint(x: 0.48 + 0.30 * body.side, y: 0.62 - 0.56 * body.altitude)
    }
    static func waxing(at date: Date, calendar: Calendar = .current) -> Bool {
        let local = date.timeIntervalSince1970 + Double(calendar.timeZone.secondsFromGMT(for: date))
        // Local noon keeps the terminator fixed across midnight. Epoch: 2000-01-06 new moon.
        let cycle = (floor(local / 86_400 + 0.5) - 10_962) / 29.53059
        return cycle - floor(cycle) < 0.5
    }
    static func sample(palette: CityPalette.Sample, storm: Bool = false, rain: Bool = false) -> Sample {
        let day = palette.dayAmount, body = track(palette.sunProgress), altitude = body.altitude
        let x = cos(body.azimuth), y = sin(body.azimuth), reach = 0.9 * (1 - 0.74 * altitude)
        let orbit = simd_normalize(SIMD3(x * reach, y * reach, 0.14 + altitude))
        let length = maximumReach - 7 * altitude, t = min(1, day / 0.32), sun = t * t * (3 - 2 * t)
        let clear = min(1, max(0, (0.3 - palette.night) / 0.3))
        let cast = storm || rain ? 0 : 0.38 * pow(day, 0.7) * sun * clear * clear * (3 - 2 * clear)
        let direct = day + (1 - sun) * (0.09 + 0.41 * altitude)
        return Sample(orbit: SIMD3<Float>(orbit), ambientIntensity: (0.32 + day * 0.22) * (storm ? 0.76 : 1),
                      directionalIntensity: direct * (storm ? 0.22 : 1), localLightIntensity: 0.12 + palette.night * 0.88,
                      altitude: altitude, screenSide: body.side, shadowOffset: CGSize(width: -x * length, height: -y * length),
                      shadowOpacity: cast, contactOpacity: 0.18 + (storm ? 0 : 0.05 * day))
    }
}

struct CityPixelLight: Hashable, Sendable {
    let position: SIMD3<Float>, color: UInt32, radius, intensity: Float
    var beamHeading: Int? = nil, daylightVisible = false
    fileprivate var direction: SIMD2<Float>? { beamHeading.map { CityVoxelStack.directions[$0 & 15] } }
    fileprivate func strength(_ local: Float) -> Float { intensity * (daylightVisible ? max(0.68, local) : local) }
    fileprivate func at(_ point: SIMD3<Float>) -> Self {
        Self(position: point, color: color, radius: radius, intensity: intensity, beamHeading: beamHeading, daylightVisible: daylightVisible)
    }
}

private func unit(_ x: Float) -> Float { min(1, max(0, x)) }
private func rgb(_ c: UInt32) -> SIMD3<Float> { SIMD3(Float((c >> 16) & 255), Float((c >> 8) & 255), Float(c & 255)) }
private func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> { a + (b - a) * t }

enum CityPixelLighting {
    fileprivate static let floorY = Float(IsoProjection.fy / IsoProjection.s), heightY = Float(IsoProjection.fz / IsoProjection.s)
    private static let projectedRadiusY = sqrtf(2 * floorY * floorY + heightY * heightY)
    private static let flashDirection = simd_normalize(SIMD3<Float>(0.38, -0.47, 0.80))
    private static let flashTint = SIMD3<Float>(220, 241, 255), wetEdge = SIMD3<Float>(139, 204, 246)
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let rgba = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue).union(.byteOrder32Big)
    fileprivate static func beamWidth(_ radius: Float, _ forward: Float) -> Float { radius * 0.045 + forward * 0.15 }
    fileprivate static func falloff(_ distance2: Float, _ inverseRadius2: Float) -> Float {
        let amount = max(0, 1 - distance2 * inverseRadius2)
        return amount * amount
    }
    static func aperture(_ beam: SIMD2<Float>, _ d: SIMD3<Float>, _ radius: Float, filter: Float = 0) -> Float {
        let forward = -(beam.x * d.x + beam.y * d.y)
        guard forward > 0 else { return 0 }
        let offset = abs(beam.x * d.y - beam.y * d.x), width = beamWidth(radius, forward), span = max(width, filter)
        let amount = unit(1 - offset * offset / (span * span))
        return amount * amount * (width / span) * unit(forward * 14 / radius)
    }
    fileprivate static func localIntensity(_ lighting: CityLighting.Sample, storm: Bool) -> Double {
        let local = lighting.localLightIntensity
        return storm ? 0.47 + 0.53 * local : min(1, local * (1.36 - 0.36 * local))
    }
    // Diffuse, glint, dither and warmth, in CityVoxelMaterial order.
    private static let materials: [(diffuse: Float, glint: Float, dither: Float, warmth: Float)] = [
        (1.00, 0.08, 0.065, 0.00), (0.93, 0.09, 0.085, 0.18), (0.96, 0.07, 0.060, 0.48), (1.10, 0.28, 0.035, -0.56),
        (1.18, 0.24, 0.040, -0.30), (0.99, 0.16, 0.065, -0.37), (1.05, 0.05, 0.090, 0.15), (1.05, 0.025, 0, 0.15), (0.93, 0.07, 0, 0.24), ]
    private static let dayRamp: [SIMD3<Float>] = [
        SIMD3(0.32, 0.36, 0.50), SIMD3(0.45, 0.49, 0.63), SIMD3(0.59, 0.63, 0.75), SIMD3(0.73, 0.75, 0.84),
        SIMD3(0.86, 0.85, 0.87), SIMD3(0.97, 0.93, 0.90), SIMD3(1.06, 0.99, 0.92), ]
    fileprivate struct Sky {
        let orbit, ink, edge, directTint: SIMD3<Float>, ambient, directional, local: Float
        let ramps: [(scale: SIMD3<Float>, lift: SIMD3<Float>)]
        init(_ sample: CityPalette.Sample, storm: Bool) {
            let light = CityLighting.sample(palette: sample, storm: storm), night = powf(Float(sample.night), 1.18)
            orbit = light.orbit
            (ambient, directional, local) = (Float(light.ambientIntensity), Float(light.directionalIntensity), Float(localIntensity(light, storm: storm)))
            ink = storm ? SIMD3(7, 15, 35) : mix(SIMD3(31, 29, 52), SIMD3(11, 16, 34), night)
            edge = mix(SIMD3(255, 240, 202), SIMD3(128, 163, 226), night)
            let dusk = 1 - Float(light.altitude), sun = SIMD3<Float>(0.06 + 0.22 * dusk, 0.12 + 0.17 * dusk, -0.06 * dusk)
            directTint = storm ? SIMD3(0.015, 0.085, 0.12) : mix(sun, SIMD3(0.025, 0.12, 0.17), night)
            let tint = SIMD3(Float(sample.tint.r), Float(sample.tint.g), Float(sample.tint.b))
            let grade = (tint - SIMD3(198, 193, 196)) * (Float(sample.tintAmount) / 255)
            let rain = mix(SIMD3(0.58, 0.69, 0.81), SIMD3(0.78, 0.88, 0.98), night)
            var pigments: [(SIMD3<Float>, SIMD3<Float>)] = []
            pigments.reserveCapacity(materials.count * dayRamp.count)
            for (kind, material) in materials.enumerated() {
                let warmth = SIMD3<Float>(0.05, 0.016, -0.035) * material.warmth
                for (i, ramp) in dayRamp.enumerated() {
                    let rank = Float(i) / 6, day = ramp + warmth + grade * (0.15 + 0.42 * rank)
                    if kind == Int(CityVoxelMaterial.meadow.rawValue) {
                        let shade = 0.65 + 0.35 * rank, turf = SIMD3<Float>(0.21, 0.24, 0.26) * shade
                        pigments.append((mix(storm ? day * rain : day, turf, night), SIMD3(10, 16, 38) * (night * shade)))
                    } else {
                        let scale = mix(day, SIMD3(0.23, 0.32, 0.47) * (0.66 + 0.92 * rank), night)
                        let moon = (SIMD3<Float>(4, 7, 17) + SIMD3(7, 12, 22) * rank) * night
                        let lift = storm ? SIMD3<Float>(3, 7, 17) + SIMD3(9, 16, 26) * rank : moon
                        pigments.append((storm ? scale * rain : scale, lift))
                    }
                }
            }
            ramps = pigments
        }
    }
    private typealias Emitter = (point: SIMD3<Float>, spectrum: SIMD3<Float>, radius: Float,
                                 radius2: Float, inverseRadius2: Float, strength: Float, beam: SIMD2<Float>?)
    fileprivate static func shade(_ b: CityVoxelBuffer, sky: Sky, lights: [CityPixelLight], storm: Bool,
                                  flash: Bool, scale: Float, emission: RoomEmissionMask,
                                  fog: (elevation: Float, pitch: Float, tint: SIMD3<Float>)?) -> (CGImage, UnsafeRawPointer) {
        let pitch = Float(b.stride) * scale, width = b.width, height = b.height
        let ox = Float(b.anchor.x), oy = Float(b.anchor.y), invFloor = 1 / floorY
        let phaseX = Int(b.anchor.x.rounded(.down)) & 1, phaseY = Int(b.anchor.y.rounded(.down)) & 1
        let rimScale = 1 / (255 * max(1, scale)), legacy = 0.28 + 0.72 * sky.local
        let compressHighlights = lights.contains(where: \.daylightVisible)
        let emitters = lights.compactMap { light -> Emitter? in
            let p = light.position, r = light.radius, xx = p.x - p.y + ox * pitch
            let yy = (p.x + p.y) * floorY - p.z * heightY + oy * pitch, sx = r * 1.4142136, sy = r * projectedRadiusY
            guard xx + sx >= 0, xx - sx <= Float(width) * pitch, yy + sy >= 0, yy - sy <= Float(height) * pitch else { return nil }
            return (p, rgb(light.color), r, r * r, 1 / (r * r), light.strength(sky.local), light.direction)
        }
        return b.pixels.withUnsafeBufferPointer { source in
            bitmap(width, height) { y, pixels in
                let row = y * width, sy = Float(y) + 0.5 - oy, bayerRow = ((y & 1) ^ phaseY) * 3
                for x in 0..<width {
                    let index = row + x, p = source[index]
                    guard p.alpha != 0 else { pixels[x] = 0; continue }
                    let kind = Int(p.material.rawValue), n = p.normal, m = materials[kind], group = Int(p.emissionGroup)
                    let base = rgb(group == 0 ? p.color : emission.color(group, reflective: p.color))
                    let ao = Float(p.ao) * (1 / 255), rim = Float(p.rim) * rimScale
                    let angle = max(0, simd_dot(n, sky.orbit)), direct = angle * sky.directional * m.diffuse
                    let tone = sky.ambient * (0.15 + 0.85 * ((1 + n.z) * 0.5)) + direct - 0.28 * ao
                    let bayer = bayerRow ^ (((x & 1) ^ phaseX) * 2)
                    let grain = (Float(bayer) - 1.5) * m.dither * (0.7 + 0.3 * ao)
                    // Broad terrain materials blend neighboring tones instead of projecting the Bayer lattice.
                    let rank = min(6, max(0, tone * 6 + (m.dither == 0 ? 0 : 0.5 + grain))), band = Int(rank), ramp = sky.ramps[kind * 7 + band]
                    var color = base * ramp.scale + ramp.lift
                    if m.dither == 0, band < 6 { let next = sky.ramps[kind * 7 + band + 1]
                        color = mix(color, base * next.scale + next.lift, rank - Float(band)) }
                    color += color * sky.directTint * direct
                    if rim > 0 {
                        color = mix(color, sky.ink, rim * (0.64 - 0.23 * angle))
                        color += simd_max(.zero, sky.edge - color) * (rim * angle * sky.directional * m.glint)
                    }
                    if storm {
                        let wet = max(0, n.z) * (1 - ao) * m.glint * (0.32 + 1.85 * rim)
                        color += simd_max(.zero, wetEdge - color) * wet
                    }
                    if !emitters.isEmpty {
                        let diff = Float(x) + 0.5 - ox, sum = (sy + p.z * heightY) * invFloor
                        let surface = SIMD3((sum + diff) * 0.5, (sum - diff) * 0.5, p.z) * pitch
                        let glow = reflected(at: surface, normal: n, pigment: base, emitters: emitters)
                        if compressHighlights {
                            let room = simd_max(.zero, SIMD3(repeating: 255) - color)
                            color += room * glow / simd_max(SIMD3(repeating: 1), room + glow)
                        } else { color += glow }
                    }
                    if flash {
                        let angle = max(0, simd_dot(n, flashDirection))
                        color += simd_max(.zero, flashTint - color) * (0.045 + 0.32 * angle + rim * (0.30 + 0.41 * angle))
                    }
                    if p.emission != 0 {
                        let pulse = group == 0 ? Float(p.emission) * (1 / 255) * legacy : Float(emission.emission(group, maximum: p.emission)) * (1 / 255)
                        if pulse > 0 { color += simd_max(.zero, base * 1.04 + SIMD3(51, 46, 37) - color) * pulse }
                    }
                    if let fog {
                        let height = fog.elevation.addingProduct(p.z, fog.pitch)
                        color = mix(color, fog.tint, CityWeatherFX.shroudDensity(at: height, rank: CityBayer.rank(x, y)))
                    }
                    pixels[x] = pack(color, p.alpha)
                }
            }
        }
    }
    private static func reflected(at p: SIMD3<Float>, normal: SIMD3<Float>, pigment: SIMD3<Float>, emitters: [Emitter]) -> SIMD3<Float> {
        var total: Float = 0, spectrum = SIMD3<Float>.zero
        for light in emitters {
            let delta = light.point - p, distance2 = simd_length_squared(delta), cosine = simd_dot(normal, delta)
            guard distance2 < light.radius2, cosine > 0 else { continue }
            var amount = falloff(distance2, light.inverseRadius2) * min(1, cosine / sqrtf(distance2)) * light.strength
            if let beam = light.beam { amount *= aperture(beam, delta, light.radius) }
            total += amount
            spectrum += light.spectrum * amount
        }
        guard total > 0 else { return .zero }
        let band = min(1, (total * 16).rounded() * (1 / 16))
        return spectrum * (band / total) * (pigment * (0.41 / 255) + SIMD3(repeating: 0.51))
    }
    private static func pack(_ color: SIMD3<Float>, _ alpha: UInt8) -> UInt32 {
        var c = simd_min(SIMD3(repeating: 255), simd_max(.zero, color))
        if alpha < 255 { c *= Float(alpha) * (1 / 255) }
        return (UInt32(c.x + 0.5) | UInt32(c.y + 0.5) << 8 | UInt32(c.z + 0.5) << 16 | UInt32(alpha) << 24).littleEndian
    }
    fileprivate static func poolImage(_ color: UInt32, _ width: Int, _ height: Int, strength: (Int, Int) -> Float) -> Image {
        let tint = rgb(color)
        let (image, _) = bitmap(width, height) { y, pixels in
            for x in 0..<width {
                let power = strength(x, y), toe = min(1, power * 8), threshold = ((x ^ y) & 1) * 2 + (y & 1)
                let level = min(63, Int(power * toe * (2 - toe) * 63 + (Float(threshold) + 0.5) * 0.25))
                pixels[x] = pack(tint, UInt8((level * 255 + 31) / 63))
            }
        }
        return Image(decorative: image, scale: 1).interpolation(.none)
    }
    private static func bitmap(_ w: Int, _ h: Int, row: (Int, UnsafeMutablePointer<UInt32>) -> Void) -> (CGImage, UnsafeRawPointer) {
        let pixels = UnsafeMutablePointer<UInt32>.allocate(capacity: w * h)
        for y in 0..<h { row(y, pixels + y * w) }
        let provider = CGDataProvider(dataInfo: nil, data: pixels, size: w * h * 4) { _, bytes, _ in
            UnsafeMutableRawPointer(mutating: bytes).assumingMemoryBound(to: UInt32.self).deallocate()
        }!
        let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                            space: colorSpace, bitmapInfo: rgba, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return (image, UnsafeRawPointer(pixels))
    }
    struct Surface: Sendable {
        fileprivate let vertices: [SIMD3<Float>]
        init(_ points: [CityWorldAnchor]) {
            vertices = points.map {
                let p = IsoProjection.project($0.x, $0.y, $0.z)
                return SIMD3(Float(p.x), Float(p.y), Float($0.z))
            }
        }
    }
    struct SurfaceField: Sendable {
        private typealias Face = (a: SIMD3<Float>, b: SIMD3<Float>, c: SIMD3<Float>, slope: SIMD2<Float>, bounds: CGRect)
        let id = UUID()
        private(set) var bounds = CGRect.null
        private var faces: [Face] = []
        private var rows: [Int: [Int]] = [:]
        private static let rowHeight: CGFloat = 24
        private static func row(_ y: CGFloat) -> Int { Int(floor(y / rowHeight)) }
        init(_ surfaces: [Surface]) {
            for surface in surfaces where surface.vertices.count >= 3 {
                let p = surface.vertices, a = p[0]
                for i in 1..<(p.count - 1) {
                    let b = p[i], c = p[i + 1], n = simd_cross(b - a, c - a)
                    guard abs(n.z) > 0.0001 else { continue }
                    let lo = simd_min(a, simd_min(b, c)), hi = simd_max(a, simd_max(b, c))
                    let box = CGRect(x: CGFloat(lo.x), y: CGFloat(lo.y), width: CGFloat(hi.x - lo.x), height: CGFloat(hi.y - lo.y))
                    for row in Self.row(box.minY)...Self.row(box.maxY) { rows[row, default: []].append(faces.count) }
                    faces.append((a, b, c, -SIMD2(n.x, n.y) / n.z, box))
                    bounds = bounds.union(box)
                }
            }
        }
        fileprivate func depths(in rect: CGRect, _ width: Int, _ height: Int) -> [Float] {
            let origin = SIMD2(Float(rect.minX), Float(rect.minY))
            let pitch = SIMD2(Float(rect.width) / Float(width), Float(rect.height) / Float(height))
            func screen(_ p: SIMD3<Float>) -> SIMD2<Float> { (SIMD2(p.x, p.y) - origin) / pitch }
            func rowAt(_ y: CGFloat) -> Int { max(0, min(height, Int(ceil((Float(y) - origin.y) / pitch.y - 0.5)))) }
            var result = [Float](repeating: -.infinity, count: width * height)
            for row in Self.row(rect.minY)...Self.row(rect.maxY) {
                guard let indices = rows[row] else { continue }
                let top = CGFloat(row) * Self.rowHeight
                let clip = CityVoxelStack.Bounds(left: 0, top: rowAt(top), right: width, bottom: rowAt(top + Self.rowHeight))
                for i in indices where faces[i].bounds.intersects(rect) {
                    let f = faces[i], a = screen(f.a), c = screen(f.c), slope = f.slope * pitch
                    CityVoxelStack.Quad(a, screen(f.b), c, c).spans(in: clip) { y, start, end in
                        let z = f.a.z + (Float(y) + 0.5 - a.y) * slope.y
                        for x in start..<end {
                            let i = y * width + x
                            result[i] = max(result[i], z + (Float(x) + 0.5 - a.x) * slope.x)
                        }
                    }
                }
            }
            return result
        }
    }
}

@MainActor final class CityVoxelCache {
    static let shared = CityVoxelCache()
    final class Stamp {
        let image: CGImage
        var byteCost: Int { image.bytesPerRow * image.height }
        fileprivate var slot: Int?
        private let bounds: CGRect
        private let rgba: UnsafeRawPointer? // Owned by the image's provider.
        private lazy var drawable = Image(decorative: image, scale: 1).interpolation(.none)
        init(image: CGImage, anchor: CGPoint, stride: Int, rgba: UnsafeRawPointer? = nil) {
            (self.image, self.rgba) = (image, rgba)
            let pitch = IsoProjection.s * CGFloat(stride) / CityVoxelStack.groundTexelsPerWorldUnit
            bounds = CGRect(x: -anchor.x * pitch, y: -anchor.y * pitch, width: CGFloat(image.width) * pitch, height: CGFloat(image.height) * pitch)
        }
        func projectedBounds(at p: CGPoint, scale: CGFloat) -> CGRect {
            CGRect(x: p.x + bounds.minX * scale, y: p.y + bounds.minY * scale, width: bounds.width * scale, height: bounds.height * scale)
        }
        func paints(_ p: CGPoint, in rect: CGRect) -> Bool {
            guard rect.contains(p) else { return false }
            guard let rgba else { return true }
            let x = min(image.width - 1, Int((p.x - rect.minX) / rect.width * CGFloat(image.width)))
            let y = min(image.height - 1, Int((p.y - rect.minY) / rect.height * CGFloat(image.height)))
            return withExtendedLifetime(image) { rgba.load(fromByteOffset: y * image.bytesPerRow + x * 4 + 3, as: UInt8.self) != 0 }
        }
        @MainActor func draw(in context: GraphicsContext, at p: CGPoint, scale: CGFloat, frame: CityVoxelFrame?, visibleRect: CGRect? = nil) {
            let rect = projectedBounds(at: p, scale: scale)
            let visible = visibleRect ?? (context.transform == frame?.worldTransform ? frame?.viewport : nil)
            guard visible?.intersects(rect) != false else { return }
            if let frame, frame.rasterStride == 6 { context.draw(frame.resolve(self, image: drawable, in: context), in: rect) }
            else { context.draw(drawable, in: rect) }
        }
    }
    private struct GeometryKey: Hashable { let name: String, angle, stride: Int, scale: Float }
    private struct ImageKey: Hashable {
        let geometry: GeometryKey, time: Int, lights: [CityPixelLight], scale: Float
        let storm, flash: Bool, emission: RoomEmissionMask, fogDatum: Int?, fogScale: Float
    }
    private var geometry = CostCache<GeometryKey, CityVoxelBuffer>(byteLimit: 112 << 20, countLimit: 768)
    private var shaded = CostCache<ImageKey, Stamp>(byteLimit: 64 << 20, countLimit: 6144, pinnedByteLimit: 320 << 20)
    private var lastSky: (time: Int, storm: Bool, value: CityPixelLighting.Sky)?
    private static let ticks = 192
    var shadedMisses: Int { shaded.misses }
    func beginFrame() { shaded.beginFrame() }
    func keepAlive(_ stamp: Stamp) -> Bool { stamp.slot.map { shaded.touch(at: $0) { $0 === stamp } } ?? false }
    static func illuminationEpoch(_ sample: CityPalette.Sample) -> Int { Int((sample.t * Double(ticks)).rounded()) % ticks }
    func sprite(key: String, angle: Int, sample: CityPalette.Sample, lights: [CityPixelLight], storm: Bool,
                flash: Bool, modelScale: Float = 1, stride: Int = 1, emission: RoomEmissionMask = .empty,
                fogDatum: Int? = nil, build: () -> CityVoxelBuffer) -> Stamp {
        let crease = max(1, modelScale), time = Self.illuminationEpoch(sample), lights = Self.snapped(lights)
        let model = GeometryKey(name: key, angle: angle & 15, stride: stride, scale: crease)
        let scale = lights.isEmpty ? crease : modelScale
        let key = ImageKey(geometry: model, time: time, lights: lights, scale: scale, storm: storm, flash: flash,
                           emission: emission, fogDatum: fogDatum, fogScale: fogDatum == nil ? 0 : modelScale)
        if let hit = shaded.value(for: key) { return hit }
        let buffer: CityVoxelBuffer
        if let hit = geometry.value(for: model) { buffer = hit } else {
            let start = CityFrameProfiler.start()
            buffer = build()
            CityFrameProfiler.stop(.voxelBuild, start)
            geometry.insert(buffer, for: model, cost: buffer.pixels.count * MemoryLayout<CityVoxelPixel>.stride)
        }
        let start = CityFrameProfiler.start()
        if lastSky?.time != time || lastSky?.storm != storm {
            lastSky = (time, storm, .init(CityPalette.sample(t: Double(time) / Double(Self.ticks)), storm: storm))
        }
        let fog = fogDatum.map { datum in
            let tint = CityWeatherFX.shroudPigment(night: CityPalette.sample(t: Double(time) / Double(Self.ticks)).night)
            return (Float(datum) * 0.5, Float(stride) * modelScale / Float(CityScale.groundTexelsPerWorldUnit),
                    SIMD3(Float(tint.r), Float(tint.g), Float(tint.b)))
        }
        let (image, bytes) = CityPixelLighting.shade(buffer, sky: lastSky!.value, lights: lights, storm: storm, flash: flash,
                                                     scale: scale, emission: emission, fog: fog)
        CityFrameProfiler.stop(.voxelShade, start)
        let stamp = Stamp(image: image, anchor: buffer.anchor, stride: buffer.stride, rgba: bytes)
        stamp.slot = shaded.insert(stamp, for: key, cost: stamp.byteCost + lights.count * MemoryLayout<CityPixelLight>.stride)
        return stamp
    }
    private static func snapped(_ lights: [CityPixelLight]) -> [CityPixelLight] {
        var result: [CityPixelLight] = []
        result.reserveCapacity(lights.count)
        for light in lights where light.radius > 0 {
            let rate = (light.intensity * 32).rounded() * (1 / 32)
            guard rate > 0 else { continue }
            let step: Float = light.radius < 8 ? 0.5 : 2, spacing = max(step, light.radius * 0.10), p = light.position / spacing
            result.append(CityPixelLight(position: SIMD3(p.x.rounded(), p.y.rounded(), p.z.rounded()) * spacing, color: light.color,
                                         radius: max(step, (light.radius / step).rounded() * step), intensity: rate,
                                         beamHeading: light.beamHeading, daylightVisible: light.daylightVisible))
        }
        if result.count > 1 {
            func order(_ l: CityPixelLight) -> (Float, Float, Float, Float, UInt32, Float) {
                (l.position.x, l.position.y, l.position.z, l.radius, l.color, l.intensity)
            }
            result.sort { a, b in
                let x = order(a), y = order(b)
                if x != y { return x < y }
                if a.beamHeading != b.beamHeading { return (a.beamHeading ?? -1) < (b.beamHeading ?? -1) }
                return !a.daylightVisible && b.daylightVisible
            }
        }
        return result
    }
    /// Epochs increase along the LRU, so two pinned frames are always a suffix.
    struct CostCache<Key: Hashable, Value> {
        private typealias Entry = (key: Key, value: Value, cost: Int, epoch: UInt64, prev: Int, next: Int)
        private let soft, hard, limit: Int
        private var epoch: UInt64 = 2
        private var slots: [Entry?] = [], free: [Int] = [], indices: [Key: Int] = [:]
        private var oldest = -1, newest = -1, bytes = 0
        private(set) var misses = 0
        init(byteLimit: Int, countLimit: Int, pinnedByteLimit: Int? = nil) {
            (soft, hard, limit) = (byteLimit, max(byteLimit, pinnedByteLimit ?? byteLimit), countLimit)
        }
        mutating func beginFrame() {
            epoch &+= 1
            trim(soft)
        }
        mutating func value(for key: Key) -> Value? {
            guard let i = indices[key] else {
                misses += 1
                return nil
            }
            touch(i)
            return slots[i]!.value
        }
        fileprivate mutating func touch(at i: Int, matching: (Value) -> Bool) -> Bool {
            guard let value = slots[i]?.value, matching(value) else { return false }
            touch(i)
            return true
        }
        @discardableResult mutating func insert(_ value: Value, for key: Key, cost: Int) -> Int? {
            if let i = indices[key] { remove(i) }
            guard cost <= hard else { return nil }
            trim(soft - cost)
            while bytes > hard - cost || indices.count >= limit { remove(oldest) }
            let i = free.popLast() ?? slots.count, entry: Entry = (key, value, cost, 0, -1, -1)
            if i == slots.count { slots.append(entry) } else { slots[i] = entry }
            (indices[key], bytes) = (i, bytes + cost)
            append(i)
            return i
        }
        private mutating func trim(_ target: Int) {
            while bytes > target, oldest >= 0, slots[oldest]!.epoch < epoch &- 1 { remove(oldest) }
        }
        private mutating func touch(_ i: Int) {
            if i != newest {
                unlink(i)
                append(i)
            } else if hard > soft {
                slots[i]!.epoch = epoch
            }
        }
        private mutating func remove(_ i: Int) {
            unlink(i)
            indices.removeValue(forKey: slots[i]!.key)
            bytes -= slots[i]!.cost
            slots[i] = nil
            free.append(i)
        }
        private mutating func unlink(_ i: Int) {
            let p = slots[i]!.prev, n = slots[i]!.next
            if p >= 0 { slots[p]!.next = n } else { oldest = n }
            if n >= 0 { slots[n]!.prev = p } else { newest = p }
        }
        private mutating func append(_ i: Int) {
            (slots[i]!.prev, slots[i]!.next, slots[i]!.epoch) = (newest, -1, hard > soft ? epoch : 0)
            if newest >= 0 { slots[newest]!.next = i } else { oldest = i }
            newest = i
        }
    }
}

struct LightReceiver: Sendable {
    enum Material: Sendable { case pavement, podium, deck, water, bedrock }
    let footprint: CGRect, elevation: CGFloat, material: Material
    @MainActor var path: Path { CityRenderer.surfacePath(x: footprint.minX, y: footprint.minY, w: footprint.width, d: footprint.height, z: elevation) }
    fileprivate func transmission(_ light: CityPixelLight, at center: CGPoint, slab: Float) -> Float {
        switch material {
        case .podium where !footprint.contains(center):
            let beam = light.beamHeading != nil, x = unit((light.position.z - slab) / slab / (beam ? 2.5 : 1.5))
            let leak: Float = beam ? 0.06 : 0.16
            return leak + (1 - leak) * x * x * (3 - 2 * x)
        case .bedrock, .deck, .water: return light.position.z >= slab ? 1 : 0
        default: return 1
        }
    }
}

@MainActor final class CityVoxelFrame {
    private typealias Shader = CityPixelLighting
    let cameraScale: CGFloat
    private let displayScale: CGFloat
    let sample: CityPalette.Sample, lighting: CityLighting.Sample, localIntensity: Double, mood: ClusterMood
    let policy: CityWorldPolicy, time: TimeInterval, flash, interacting: Bool, rasterStride: Int
    let runtimeEras: [String: CityRuntimeEra], festivalLights: [String: Double]
    let directives: CityWorldDirectives, construction: [String: CityWorldSimulation.DensityTransition]
    var viewport: CGRect?
    var worldTransform = CGAffineTransform.identity
    var occupiedHoists: [SIMD2<Int>: CityRenderer.ScaffoldLift] = [:]
    var pavilions: [CityRenderer.PavilionSlot: CityRenderer.VoxelPavilion] = [:]
    var pavilionRoofs: [CityRenderer.PavilionSlot: CityVoxelBuildings.RoofLayout] = [:]
    var storm: Bool { mood.tier == .storm }
    init(sample: CityPalette.Sample, frame: CityFrameState, time: TimeInterval, flash: Double,
         cameraScale: CGFloat, interacting: Bool, displayScale: CGFloat = 1) {
        (self.cameraScale, self.displayScale, self.interacting) = (cameraScale, displayScale, interacting)
        (self.sample, self.time, self.flash) = (sample, time, flash > 0.04)
        (mood, policy) = (frame.mood, frame.policy)
        (runtimeEras, festivalLights, directives, construction) = (frame.runtimeEras, frame.festivalLights, frame.directives, frame.construction)
        lighting = CityLighting.sample(palette: sample, storm: frame.mood.tier == .storm, rain: frame.policy.wet || frame.mood.tier >= .surge)
        localIntensity = Shader.localIntensity(lighting, storm: frame.mood.tier == .storm)
        rasterStride = Self.rasterStride(cameraScale: cameraScale, displayScale: displayScale)
        prior = Self.latest
        Self.latest = queried
    }
    nonisolated static func rasterStride(cameraScale: CGFloat, displayScale: CGFloat) -> Int {
        let pixels = cameraScale * max(1, displayScale)
        return pixels < 0.8 ? 6 : pixels < 1.6 ? 3 : pixels < 3 ? 2 : 1
    }
    func stride(for scale: CGFloat) -> Int { scale <= 1 ? rasterStride : max(1, Int((CGFloat(rasterStride) / scale).rounded())) }
    private var resolved: [ObjectIdentifier: (CityVoxelCache.Stamp, GraphicsContext.ResolvedImage)] = [:]
    func beginMovingLayer() { resolved.removeAll() }
    func resolve(_ stamp: CityVoxelCache.Stamp, image: Image, in context: GraphicsContext) -> GraphicsContext.ResolvedImage {
        let key = ObjectIdentifier(stamp)
        if let hit = resolved[key] { return hit.1 }
        let image = context.resolve(image)
        resolved[key] = (stamp, image)
        return image
    }
    struct LightQuery {
        let pivot: SIMD3<Float>, center: SIMD2<Float>, revision: UInt64
        fileprivate let sources: [CityPixelLight]
    }
    private final class LightCells { var revisions: [SIMD2<Int>: (lights: [CityPixelLight], revision: UInt64)] = [:] }
    private static var latest = LightCells(), revision: UInt64 = 0
    private let prior: LightCells, queried = LightCells()
    private var cells: [SIMD2<Int>: [CityPixelLight]] = [:]
    var hasSurfaceLights: Bool { !cells.isEmpty }
    private static let density = Float(CityVoxelStack.groundTexelsPerWorldUnit)
    nonisolated static let maximumReceiverExtent: Float = 4
    private func cell(_ value: Float) -> Int { Int(floor(value / (Self.density * 8))) }
    func emit(_ p: SIMD3<Float>, _ color: UInt32, _ radius: Float, _ power: Float, beam: Int? = nil,
              castsPool: Bool = true, daylightVisible: Bool = false) {
        add(CityPixelLight(position: p * Self.density, color: color, radius: radius * Self.density,
                           intensity: power, beamHeading: beam, daylightVisible: daylightVisible), castsPool: castsPool)
    }
    func add(_ light: CityPixelLight, castsPool: Bool = true) {
        let p = light.position, r = light.radius, strength = light.strength(Float(localIntensity))
        if strength > 0.05 {
            let reach = r + Self.maximumReceiverExtent * Self.density, invalidate = !queried.revisions.isEmpty
            for y in cell(p.y - reach)...cell(p.y + reach) {
                for x in cell(p.x - reach)...cell(p.x + reach) {
                    let key = SIMD2(x, y)
                    cells[key, default: []].append(light)
                    if invalidate { queried.revisions.removeValue(forKey: key) }
                }
            }
        }
        if castsPool && strength * 0.66 > 0.012 {
            let u = CGFloat(Self.density), diameter = CGFloat(2 * r) / u
            let box = CGRect(x: CGFloat(p.x - r) / u, y: CGFloat(p.y - r) / u, width: diameter, height: diameter)
            poolRows[Self.row(box.midY), default: []].append(pools.count)
            maxPoolRadius = max(maxPoolRadius, diameter / 2)
            pools.append((light, box))
        }
    }
    func lightQuery(at point: CGPoint, surfaceZ: CGFloat, around groundCenter: CGPoint?) -> LightQuery? {
        guard hasSurfaceLights else { return nil }
        let w = IsoProjection.unproject(CGPoint(x: point.x, y: point.y + surfaceZ * IsoProjection.fz))
        let pivot = SIMD3(Float(w.x), Float(w.y), Float(surfaceZ)) * Self.density
        let center = groundCenter.map { p in
            let w = IsoProjection.unproject(p)
            return SIMD2(Float(w.x), Float(w.y)) * Self.density
        } ?? SIMD2(pivot.x, pivot.y)
        let key = SIMD2(cell(center.x), cell(center.y))
        guard let sources = cells[key] else { return nil }
        let revision = queried.revisions[key]?.revision ?? revise(key, sources)
        return LightQuery(pivot: pivot, center: center, revision: revision, sources: sources)
    }
    private func revise(_ key: SIMD2<Int>, _ sources: [CityPixelLight]) -> UInt64 {
        let old = prior.revisions[key], unchanged = old?.lights == sources
        if !unchanged { Self.revision &+= 1 }
        let revision = unchanged ? old!.revision : Self.revision
        queried.revisions[key] = (sources, revision)
        return revision
    }
    func lights(_ query: LightQuery, extent: Float, zRange: ClosedRange<Float>) -> [CityPixelLight] {
        var result: [CityPixelLight] = [], scores = SIMD4<Float>.zero
        var weakest = 0
        let power = Float(localIntensity), margin = extent * Self.density, margin2 = margin * margin
        let low = query.pivot.z + zRange.lowerBound * Self.density, high = query.pivot.z + zRange.upperBound * Self.density
        for s in query.sources {
            let z = max(0, low - s.position.z, s.position.z - high)
            guard z < s.radius else { continue }
            let d = SIMD2(s.position.x, s.position.y) - query.center, ground = simd_length_squared(d)
            let r = ground <= margin2 ? 0 : max(0, sqrtf(ground) - margin)
            let d2 = r * r + z * z, r2 = s.radius * s.radius
            guard d2 < r2 else { continue }
            if let beam = s.direction {
                let forward = -simd_dot(beam, d), offset = abs(beam.x * d.y - beam.y * d.x)
                guard forward > -margin, offset < Shader.beamWidth(s.radius, max(0, forward + margin)) + margin else { continue }
            }
            let score = s.strength(power) * (1 - d2 / r2), slot = result.count < 4 ? result.count : weakest
            guard score > 0.05, score > scores[slot] else { continue }
            scores[slot] = score
            let local = s.at(s.position - query.pivot)
            if slot == result.count { result.append(local) } else { result[slot] = local }
            if result.count == 4 {
                let xy = scores.y < scores.x ? 1 : 0, zw = scores.w < scores.z ? 3 : 2
                weakest = scores[zw] < scores[xy] ? zw : xy
            }
        }
        return result
    }
    private typealias Pool = (light: CityPixelLight, bounds: CGRect)
    private typealias PoolStamp = (rect: CGRect, image: Image, opacity: Double)
    private enum StampKey: Hashable {
        case plane(UInt32, Int?, Int, Int, Int)
        case terrain(UUID, SIMD4<Double>, SIMD3<Float>, Float, UInt32, Int?, Int, Int)
    }
    private static var stamps = CityVoxelCache.CostCache<StampKey, Image>(byteLimit: 16 << 20, countLimit: 384)
    private var pools: [Pool] = [], poolRows: [Int: [Int]] = [:]
    private var maxPoolRadius: CGFloat = 0
    private static func row(_ y: CGFloat) -> Int { Int(floor(y / 32)) }
    private func stamp(_ key: StampKey, _ w: Int, _ h: Int, build: () -> Image) -> Image {
        if let hit = Self.stamps.value(for: key) { return hit }
        let image = build()
        Self.stamps.insert(image, for: key, cost: w * h * 4)
        return image
    }
    private func resolution(_ rect: CGRect) -> (Int, Int) {
        let pitch = max(1 / (cameraScale * displayScale), rect.width / 128, rect.height / 128)
        func samples(_ span: CGFloat) -> Int { max(1, Int(ceil(span / pitch))) }
        return (samples(rect.width), samples(rect.height))
    }
    private func planar(_ pool: Pool, _ receiver: LightReceiver) -> PoolStamp? {
        let light = pool.light, z = receiver.elevation, slab = Float(z) * Self.density
        let center = CGPoint(x: pool.bounds.midX, y: pool.bounds.midY), dz = (light.position.z - slab) / light.radius
        let section = 1 - dz * dz
        guard section > 0 else { return nil }
        let opacity = Double(section * section * light.strength(Float(localIntensity)) * receiver.transmission(light, at: center, slab: slab)) * 0.66
        guard opacity > 0.012 else { return nil }
        let p = IsoProjection.project(center.x, center.y, z), radius = pool.bounds.width * CGFloat(sqrt(2 * section)) / 2
        let rx = radius * IsoProjection.s, ry = radius * IsoProjection.fy
        let rect = CGRect(x: p.x - rx, y: p.y - ry, width: 2 * rx, height: 2 * ry)
        guard viewport?.intersects(rect) != false else { return nil }
        let (w, h) = resolution(rect), bucket = light.beamHeading == nil ? 64 : max(1, Int((sqrt(section) * 64).rounded()))
        let image = stamp(.plane(light.color, light.beamHeading, bucket, w, h), w, h) {
            let beam = light.direction, scale = Float(bucket) / 64, filter = scale / Float(min(w, h))
            return Shader.poolImage(light.color, w, h) { x, y in
                let dx = (2 * (Float(x) + 0.5) / Float(w) - 1) * 0.70710677
                let dy = (2 * (Float(y) + 0.5) / Float(h) - 1) * 0.70710677
                let d = SIMD3(-(dy + dx), -(dy - dx), 0), amount = Shader.falloff(simd_length_squared(d), 1)
                return beam.map { amount * Shader.aperture($0, d * scale, 1, filter: filter) } ?? amount
            }
        }
        return (rect, image, opacity)
    }
    private func terrain(_ pool: Pool, _ field: Shader.SurfaceField) -> PoolStamp? {
        let light = pool.light, u = CGFloat(Self.density), radius = CGFloat(light.radius) / u
        let p = IsoProjection.project(pool.bounds.midX, pool.bounds.midY, CGFloat(light.position.z) / u)
        let rx = radius * IsoProjection.s * CGFloat(2).squareRoot(), ry = radius * hypot(IsoProjection.fy * CGFloat(2).squareRoot(), IsoProjection.fz)
        let box = CGRect(x: p.x - rx, y: p.y - ry, width: 2 * rx, height: 2 * ry).intersection(field.bounds)
        let rect = viewport.map { box.intersection($0) } ?? box
        guard !rect.isEmpty else { return nil }
        let (w, h) = resolution(rect), raster = SIMD4(Double(rect.minX), Double(rect.minY), Double(rect.width), Double(rect.height))
        let key = StampKey.terrain(field.id, raster, light.position, light.radius, light.color, light.beamHeading, w, h)
        let image = stamp(key, w, h) {
            let depths = field.depths(in: rect, w, h), beam = light.direction, inverse = 1 / (light.radius * light.radius)
            let dx = Float(rect.width / CGFloat(w) / IsoProjection.s), dy = Float(rect.height / CGFloat(h) / IsoProjection.fy)
            let x0 = Float((rect.minX - IsoProjection.ox) / IsoProjection.s) + dx * 0.5
            let y0 = Float((rect.minY - IsoProjection.oy) / IsoProjection.fy) + dy * 0.5
            let vertical = Float(IsoProjection.fz / IsoProjection.fy), filter = max(dx, dy) * Self.density * 0.70710677
            return Shader.poolImage(light.color, w, h) { x, y in
                let z = depths[y * w + x]
                guard z.isFinite else { return 0 }
                let diff = x0 + Float(x) * dx, sum = y0 + Float(y) * dy + z * vertical
                let d = light.position - SIMD3((sum + diff) * 0.5, (sum - diff) * 0.5, z) * Self.density
                let amount = Shader.falloff(simd_length_squared(d), inverse)
                return beam.map { amount * Shader.aperture($0, d, light.radius, filter: filter) } ?? amount
            }
        }
        return (rect, image, Double(light.strength(Float(localIntensity))) * 0.66)
    }
    private func illuminate(_ context: inout GraphicsContext, _ shadows: CityLiveDraw?, plane: [PoolStamp], relief: [PoolStamp] = [], opening: Path? = nil) {
        guard !plane.isEmpty || !relief.isEmpty else { shadows?(&context); return }
        func paint(_ canvas: GraphicsContext, _ mask: Bool) {
            var layer = canvas
            if let opening { layer.clip(to: opening, options: .inverse) }
            Self.paint(plane, &layer, opacity: canvas.opacity, mask: mask)
            if let opening, !relief.isEmpty {
                layer = canvas
                layer.clip(to: opening)
                Self.paint(relief, &layer, opacity: canvas.opacity, mask: mask)
            }
        }
        if let shadows, lighting.shadowOpacity > 0 {
            context.drawLayer { layer in
                shadows(&layer)
                layer.blendMode = .destinationOut
                paint(layer, true)
            }
        } else { shadows?(&context) }
        var layer = context
        layer.blendMode = .screen
        paint(layer, false)
    }
    private static func paint(_ stamps: [PoolStamp], _ layer: inout GraphicsContext, opacity: Double, mask: Bool) {
        for stamp in stamps {
            let power = stamp.opacity, excess = power - 0.58
            let coverage = mask ? min(1, power * 2.8) : excess > 0 ? 0.58 + 0.30 * excess / (0.30 + excess) : power
            layer.opacity = opacity * coverage
            layer.draw(stamp.image, in: stamp.rect)
        }
    }
    func drawGround(in context: inout GraphicsContext, footprint: CGRect, canyon: CanyonTerrain?, shadows: CityLiveDraw? = nil) {
        let receiver = LightReceiver(footprint: footprint, elevation: 0, material: .pavement)
        let plane = pools.compactMap { planar($0, receiver) }
        let relief = canyon.map { canyon in pools.compactMap { terrain($0, canyon.paint.lightTerrain) } } ?? []
        illuminate(&context, shadows, plane: plane, relief: relief, opening: canyon?.opening)
    }
    func drawPools(context: inout GraphicsContext, receiver: LightReceiver, shadows: CityLiveDraw? = nil) {
        let pad = receiver.footprint
        var result: [PoolStamp] = []
        for row in Self.row(pad.minY - maxPoolRadius)...Self.row(pad.maxY + maxPoolRadius) {
            for i in poolRows[row] ?? [] where pools[i].bounds.intersects(pad) {
                if let stamp = planar(pools[i], receiver) { result.append(stamp) }
            }
        }
        illuminate(&context, shadows, plane: result)
    }
}

extension CityRenderer {
    func gatherLights(into field: CityVoxelFrame, plan: CityRenderPlan, band: ZoomBand, chasm: CGRect?,
                      frame: CityFrameState, date: Date, stationary: Bool? = nil) {
        let visible = plan.visibleRect.insetBy(dx: -55, dy: -55), headlights = field.policy.vehicleHeadlightsOn
        func carLights(_ car: CityVehicle) {
            guard visible.contains(IsoProjection.project(car.x, car.y, car.surfaceZ)) else { return }
            let lights = car.queueLights(night: headlights, at: date, still: reduceMotion)
            CityVoxelVehicles.forEachLight(for: car, headlightsOn: lights.headlights, hazardOn: lights.hazards) { p, color, radius, power, beam in
                field.emit(p, color, radius, power, beam: beam, daylightVisible: car.response != nil || car.yieldingToResponse)
            }
        }
        if stationary != false {
            gatherStationaryLights(into: field, plan: plan, band: band, chasm: chasm, visible: visible, date: date)
        }
        guard stationary != true else { return }
        // Keep pulses out of the retained province plate. At closer zooms the
        // same moving lights also shade the facades drawn later in this pass.
        gatherIncidentLights(into: field, visible: plan.visibleRect)
        for agent in frame.agents where visible.contains(IsoProjection.project(agent.x, agent.y, agent.z)) {
            CityVoxelActors.forEachLight(for: agent, field: field, reduceMotion: reduceMotion) { field.emit($0, $1, $2, $3, daylightVisible: agent.duty != nil) }
        }
        for car in frame.vehicles.queue { carLights(car) }
        for cars in frame.vehicles.commuteByPlotID.values {
            for car in cars where chasm?.contains(car.worldPosition) != true { carLights(car) }
        }
        if frame.campground.tentCount > 0 {
            let keepout = chasm?.insetBy(dx: -6, dy: -6)
            for (i, camp) in staticPaths.campgrounds.enumerated() where keepout?.contains(camp.center) != true {
                guard visible.contains(IsoProjection.project(camp.center.x, camp.center.y)) else { continue }
                let state = frame.campgroundState(index: i, center: camp.center, seed: camp.seed, date: date, reduceMotion: reduceMotion)
                if let light = state.light { field.add(light) }
            }
        }
        if let light = CityVoxelVehicles.ferryLantern(for: frame.vehicles.ferry, night: field.sample.night) {
            let p = light.position, u = CityVoxelStack.groundTexelsPerWorldUnit
            let lantern = IsoProjection.project(CGFloat(p.x) / u, CGFloat(p.y) / u, CGFloat(p.z) / u)
            if visible.contains(lantern), !staticPaths.bridgeTop.contains(lantern) { field.add(light) }
        }
        for car in frame.vehicles.ambient where !isCivicRoadPoint((car.x, car.y), chasm: chasm) { carLights(car) }
        let kaiju = frame.kaiju, ufo = frame.ufo
        if visible.insetBy(dx: -50, dy: -75).contains(IsoProjection.project(kaiju.x, kaiju.y)) { gatherKaijuLights(into: field, pose: kaiju) }
        if visible.contains(IsoProjection.project(ufo.x, ufo.y)) {
            field.add(ufo.groundLight, castsPool: false)
            let phase = CityVoxelAerial.ufoFrame(at: date, reduceMotion: reduceMotion)
            if let beacon = CityVoxelAerial.ufoBeaconLight(for: ufo, frame: phase) { field.add(beacon) }
        }
        gatherLeisureLights(into: field, visible: visible, plan: plan)
        gatherShoreLights(into: field, visible: visible)
        gatherFantasyLights(into: field, frame: frame.fantasy, visible: visible)
    }
    private func gatherIncidentLights(into field: CityVoxelFrame, visible: CGRect) {
        var budget = 8
        func ease(_ x: Float) -> Float { let t = unit(x); return t * t * (3 - 2 * t) }
        func lamp(_ p: SIMD3<Float>, _ color: UInt32, _ radius: Float, _ power: Float) {
            let reach = CGFloat(radius) * IsoProjection.s * CGFloat(2).squareRoot()
            guard budget > 0, power > 0.075,
                  visible.insetBy(dx: -reach, dy: -reach).contains(IsoProjection.project(CGFloat(p.x), CGFloat(p.y), CGFloat(p.z))) else { return }
            field.emit(p, color, radius, power, daylightVisible: true)
            budget -= 1
        }
        let attack: Float = reduceMotion ? 0.65 : 0.13
        for event in field.directives.incidents.events {
            guard budget > 0 else { break }
            let p = SIMD3(Float(event.point.x), Float(event.point.y), Float(event.z)), t = Float(event.elapsed), heat = unit(Float(event.intensity))
            switch event.kind {
            case .thermalStrike:
                let halo = SIMD3(p.x, p.y, min(10, p.z + 1.7))
                if event.phase == .charge {
                    lamp(halo, 0x40D7FF, 19, 0.92 * heat * ease(1 + t / 2))
                } else if event.phase == .blast {
                    let flash = ease(t / attack) * (1 - ease(t / 2.4))
                    lamp(halo, 0x5CDFFF, 24, (0.92 + 1.16 * flash) * (1 - ease(t / 3.5)))
                    lamp(p + SIMD3(0, 0, 0.8), 0xFFBB6A, 14, 1.34 * flash)
                    lamp(SIMD3(p.x, p.y, 2.5), 0x64DEFF, 16, 1.95 * flash)
                }
            case .activeFire:
                let flutter: Float = reduceMotion ? 1 : 0.96 + 0.04 * sinf(t * 17)
                lamp(p + SIMD3(0, 0, 1.1), 0xFF822F, 10, 1.55 * heat * flutter * ease(t / attack) * (1 - ease((t - 6) / 4)))
            case .carcosaBlight:
                lamp(p + SIMD3(1.8, 1.8, 1.6), 0xFFD16C, 5.2, 1.18 * heat)
            case .meteorHandoff:
                if event.phase == .charge {
                    let fall = unit(1 + t / Float(CityWorldDirector.meteorFallDuration))
                    let head = CityWorldDirector.meteorPosition(site: event.point, fall: Double(fall))
                    lamp(SIMD3(Float(head.x), Float(head.y), p.z + Float(head.z)), 0xFFB663, 14, (0.97 + 0.68 * fall) * heat)
                } else if event.phase == .blast {
                    let flash = (0.82 + 1.53 * ease(t / attack)) * (1 - ease(t / 2.4))
                    lamp(p + SIMD3(0, 0, 1), 0xFFCB85, 20, flash)
                }
            default: break
            }
        }
    }
    private func gatherStationaryLights(into field: CityVoxelFrame, plan: CityRenderPlan, band: ZoomBand, chasm: CGRect?, visible: CGRect, date: Date) {
        let stride = band == .province ? 2 : 1
        for i in staticPaths.lampIndex.indices(intersecting: visible) where i % stride == 0 {
            let lamp = scape.lamps[i], p = CGPoint(x: lamp.0, y: lamp.1)
            guard !isCivicRoadPoint(lamp, chasm: chasm), roadCondition?.permitsLamp(at: p) != false else { continue }
            let level = streetLampLevel(at: p)
            if level > 0 {
                let abyssal = abyssalStreetLamp(at: p)
                field.emit(SIMD3(Float(p.x), Float(p.y), CityVoxelProps.lanternLightHeight),
                           abyssal ? CityVoxelProps.abyssLampColor : 0xffad51, 6.6, Float((abyssal ? 2.15 : 1.72) * level))
            }
        }
        if field.policy.vehicleHeadlightsOn, band != .province {
            let control = scape.trafficControl
            for post in staticPaths.placement.trafficSignals {
                let head = post.headPoint
                guard visible.contains(IsoProjection.project(head.x, head.y)),
                      roadCondition?.permitsProp(post.footprint, attachedTo: control.approaches[post.approach].stopLine) != false,
                      !isCivicRoadPoint((post.position.x, post.position.y), chasm: chasm) else { continue }
                let aspect = control.aspect(forApproach: post.approach, at: date)
                field.emit(SIMD3(Float(head.x), Float(head.y), CityVoxelProps.signalLightHeight), CityVoxelProps.signalColor(aspect), 2.6, 1.25)
            }
        }
        if field.sample.night > 0.02 || field.policy.scaffoldWorkLampsOn {
            let density = Float(CityVoxelStack.groundTexelsPerWorldUnit)
            for plot in plan.lightPlots where !plot.isCivic && !power.brownout(plot.id) && vacantLot(for: plot) == nil {
                gatherRisingScaffoldLights(into: field, plot: plot, date: date)
                guard power.stage(for: plot.id) != .reclaimed else { continue }
                let stage = densityStage(for: plot)
                for building in plot.buildings where CityDensity.isRevealed(building.revealStage, at: stage) {
                    if band == .street {
                        let box = CityVoxelBuildings.worldBounds(plot: plot, building: building).projectedBounds
                        guard CityRenderPlan.lightBounds(for: box).intersects(plan.visibleRect) else { continue }
                    }
                    let lights = voxelBuildingLights(for: plot, building: building, sample: field.sample, date: date)
                    guard !lights.isEmpty else { continue }
                    let p = CityVoxelBuildings.origin(plot: plot, building: building), base = SIMD3(Float(p.x), Float(p.y), 0) * density
                    for l in lights { field.add(CityPixelLight(position: base + l.position, color: l.color, radius: l.radius, intensity: l.intensity)) }
                }
            }
        }
        gatherFestivalLights(into: field, plan: plan)
        gatherCivicLights(into: field, plan: plan)
    }
}

@MainActor final class CitySurfaceShadows {
    private var ground: [CityLiveDraw] = [], surfaces: [String: [CityLiveDraw]] = [:]
    var rising: [String: [BuildingSpec]] = [:]
    nonisolated init() {}
    func isRising(_ building: BuildingSpec, on plot: CityPlot) -> Bool { rising[plot.id]?.contains(building) == true }
    func add(on id: String? = nil, _ draw: @escaping CityLiveDraw) {
        if let id { surfaces[id, default: []].append(draw) } else { ground.append(draw) }
    }
    func drawGround(in context: inout GraphicsContext) { for draw in ground { draw(&context) } }
    func drawPodium(_ plot: CityPlot, in context: inout GraphicsContext) { drawSurface(plot.id, in: &context) }
    func drawSurface(_ id: String, in context: inout GraphicsContext) { for draw in surfaces[id] ?? [] { draw(&context) } }
}

extension CityRenderer {
    func shadowPainter(_ lighting: CityLighting.Sample) -> Self {
        var renderer = self
        renderer.shadowLighting = lighting
        return renderer
    }
    func receiver(x: CGFloat, y: CGFloat, z: CGFloat, plan: CityRenderPlan) -> String? {
        receivingPlot(x: x, y: y, z: z, plan: plan)?.id }
    func receivingPlot(x: CGFloat, y: CGFloat, z: CGFloat, plan: CityRenderPlan) -> CityPlot? {
        guard z >= CityScale.plotSlabHeight else { return nil }
        return plan.visiblePlots.first { !$0.isCivic && x >= $0.x && x < $0.x + $0.w && y >= $0.y && y < $0.y + $0.d }
    }
    static func surfacePath(x: CGFloat, y: CGFloat, w: CGFloat, d: CGFloat, z: CGFloat) -> Path {
        Path { path in
            path.move(to: IsoProjection.project(x, y, z))
            path.addLine(to: IsoProjection.project(x + w, y, z))
            path.addLine(to: IsoProjection.project(x + w, y + d, z))
            path.addLine(to: IsoProjection.project(x, y + d, z))
            path.closeSubpath()
        }
    }
    func groundReceiver(_ context: GraphicsContext, chasm: CGRect?) -> GraphicsContext {
        var canvas = context
        canvas.clip(to: staticPaths.ground)
        if chasm != nil, let canyon = staticPaths.canyon { canvas.clip(to: canyon.opening, options: .inverse) }
        return canvas
    }
    nonisolated static func pavementCastAnchor(_ p: CGPoint, height: CGFloat, geometry: CityLighting.GeometryKey) -> CGPoint {
        let dx = CGFloat(geometry.shadowXQuarterUnits) * height / 40, dy = CGFloat(geometry.shadowYQuarterUnits) * height / 40
        return CGPoint(x: p.x + (dx - dy) * IsoProjection.s, y: p.y + (dx + dy) * IsoProjection.fy)
    }
    static let shadowInk = Color(red: 16 / 255, green: 17 / 255, blue: 38 / 255)
}
