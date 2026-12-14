import CoreGraphics
import Foundation
import simd
import SwiftUI

struct CityPixelLight: Hashable, Sendable {
    /// The field stores absolute ground texels; the shader receives them
    /// relative to the stamp pivot. Authored lights convert from model texels
    /// at placement, before reaching either world-space path.
    let position: SIMD3<Float>
    let color: UInt32
    let radius: Float
    let intensity: Float
    /// Sixteen world-space vehicle headings. Other light sources are omnidirectional.
    var beamHeading: Int? = nil
}

/// Relights the visible surface rather than tinting an already shaded sprite.
/// The pigment ramps are affine RGB transforms, baked once per image so the
/// inner loop needs neither a color dictionary nor a color-space conversion.
enum CityPixelLighting {
    private static let bandCount = 7
    private static let floorY = Float(IsoProjection.fy / IsoProjection.s)
    private static let heightY = Float(IsoProjection.fz / IsoProjection.s)
    private static let projectedRadiusY = sqrtf(2 * floorY * floorY + heightY * heightY)
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let rgba = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        .union(.byteOrder32Big)
    private static let flashDirection = simd_normalize(SIMD3<Float>(0.38, -0.47, 0.80))
    private static let flashTint = SIMD3<Float>(220, 241, 255)
    private static let wetEdge = SIMD3<Float>(139, 204, 246)
    static let beamDirections: [SIMD2<Float>] = (0..<16).map {
        let angle = Float($0) * .pi / 8
        return SIMD2(cosf(angle), sinf(angle))
    }

    static func localIntensity(_ lighting: CityLighting.Sample, storm: Bool) -> Double {
        let local = lighting.localLightIntensity
        return storm ? 0.47 + 0.53 * local : min(1, local * (1.36 - 0.36 * local))
    }

    /// Oblique road light must clear the raised coping to reach the plaza.
    /// Use a soft horizon around the lip, not a step at the source's height.
    static func podiumTransmission(sourceZ: Float, slabZ: Float, beam: Bool) -> Float {
        let height = (sourceZ - slabZ) / slabZ
        let clearance = unit(height / (beam ? 2.5 : 1.5))
        let leak: Float = beam ? 0.06 : 0.16
        return leak + (1 - leak) * clearance * clearance * (3 - 2 * clearance)
    }

    static func poolOpacity(_ strength: Double) -> Double {
        let knee = 0.58
        let excess = strength - knee
        return excess > 0 ? knee + 0.30 * excess / (0.30 + excess) : strength
    }

    /// A small ordered perturbation at six-bit coverage, fading out before
    /// the edge so there is no checkerboard fringe around a lamp.
    static func poolAlpha(_ strength: Float, x: Int, y: Int) -> UInt8 {
        let toe = min(1, strength * 8)
        let coverage = strength * toe * (2 - toe)
        // 2×2 Bayer thresholds: 0, 2 / 3, 1.
        let threshold = ((x ^ y) & 1) * 2 + (y & 1)
        let level = min(63, Int(coverage * 63 + (Float(threshold) + 0.5) * 0.25))
        return UInt8((level * 255 + 31) / 63)
    }

    fileprivate struct Pigment {
        let scale: SIMD3<Float>
        let lift: SIMD3<Float>

        func at(_ base: SIMD3<Float>) -> SIMD3<Float> { base * scale + lift }
    }

    // Near-black crevices, indigo half-tones, then warm direct light. Grade
    // the authored pigment instead of painting a beige layer over it.
    private static let daylightRamp: [SIMD3<Float>] = [
        SIMD3(0.32, 0.36, 0.50), SIMD3(0.45, 0.49, 0.63),
        SIMD3(0.59, 0.63, 0.75), SIMD3(0.73, 0.75, 0.84),
        SIMD3(0.86, 0.85, 0.87), SIMD3(0.97, 0.93, 0.90),
        SIMD3(1.06, 0.99, 0.92),
    ]

    private struct Material {
        let diffuse: Float
        let glint: Float
        let dither: Float
        let warmth: Float
    }

    private static func material(_ kind: CityVoxelMaterial) -> Material {
        switch kind {
        case .matte:   Material(diffuse: 1.00, glint: 0.08, dither: 0.065, warmth:  0.00)
        case .stone:   Material(diffuse: 0.93, glint: 0.09, dither: 0.085, warmth:  0.18)
        case .wood:    Material(diffuse: 0.96, glint: 0.07, dither: 0.060, warmth:  0.48)
        case .glass:   Material(diffuse: 1.10, glint: 0.28, dither: 0.035, warmth: -0.56)
        case .metal:   Material(diffuse: 1.18, glint: 0.24, dither: 0.040, warmth: -0.30)
        case .slate:   Material(diffuse: 0.99, glint: 0.16, dither: 0.065, warmth: -0.37)
        case .foliage, .meadow: Material(diffuse: 1.05, glint: 0.05, dither: 0.090, warmth:  0.15)
        }
    }

    struct Sky {
        let orbit: SIMD3<Float>
        let ambient: Float
        let directional: Float
        let local: Float
        let ink: SIMD3<Float>
        let edge: SIMD3<Float>
        let directTint: SIMD3<Float>
        fileprivate let ramps: [Pigment]

        /// Intensities come straight from the shared lighting sample, storm
        /// attenuation included; only the pixel color grading lives here.
        init(sample: CityPalette.Sample, storm: Bool) {
            let lighting = CityLighting.sample(palette: sample, storm: storm)
            orbit = lighting.orbit
            let night = powf(Float(sample.night), 1.18)
            ambient = Float(lighting.ambientIntensity)
            directional = Float(lighting.directionalIntensity)
            local = Float(localIntensity(lighting, storm: storm))
            ink = storm ? SIMD3(7, 15, 35) : mix(SIMD3(31, 29, 52), SIMD3(11, 16, 34), night)
            edge = mix(SIMD3(255, 240, 202), SIMD3(128, 163, 226), night)
            // A modest continuous chroma shift between cel thresholds keeps
            // grazing sun or moonlight legible without unquantizing the ramp.
            let dusk = 1 - Float(lighting.altitude)
            // At grazing angles both vertical faces can occupy one cel band.
            // Preserve their luminance ordering through 8-bit quantization.
            let sunTint = SIMD3<Float>(0.06 + 0.22 * dusk, 0.12 + 0.17 * dusk, -0.06 * dusk)
            directTint = storm ? SIMD3(0.015, 0.085, 0.12) : mix(sunTint, SIMD3(0.025, 0.12, 0.17), night)

            let tint = SIMD3<Float>(Float(sample.tint.r), Float(sample.tint.g), Float(sample.tint.b))
            let skyGrade = (tint - SIMD3(198, 193, 196)) * (Float(sample.tintAmount) / 255)
            let rainScale = mix(SIMD3<Float>(0.58, 0.69, 0.81), SIMD3(0.78, 0.88, 0.98), night)
            let materials: [CityVoxelMaterial] = [.matte, .stone, .wood, .glass, .metal, .slate, .foliage, .meadow]
            var table: [Pigment] = []
            table.reserveCapacity(materials.count * bandCount)
            for kind in materials {
                let warmth = material(kind).warmth
                for i in 0..<bandCount {
                    let rank = Float(i) / Float(bandCount - 1)
                    let day = daylightRamp[i] + SIMD3<Float>(0.05, 0.016, -0.035) * warmth
                        + skyGrade * (0.15 + 0.42 * rank)
                    let moon = SIMD3<Float>(0.23, 0.32, 0.47) * (0.66 + 0.92 * rank)
                    let moonInk = SIMD3<Float>(4, 7, 17) + SIMD3<Float>(7, 12, 22) * rank
                    // The lowest contour adjoins the flat ground plate. Give
                    // turf its night response rather than the canopy's blue rim.
                    if kind == .meadow {
                        let shade = 0.65 + 0.35 * rank
                        let turf = SIMD3<Float>(0.21, 0.24, 0.26) * shade
                        let daylight = storm ? day * rainScale : day
                        table.append(Pigment(scale: mix(daylight, turf, night),
                                             lift: SIMD3<Float>(10, 16, 38) * (night * shade)))
                        continue
                    }
                    let scale = mix(day, moon, night)
                    let ink = storm ? SIMD3<Float>(3, 7, 17) + SIMD3<Float>(9, 16, 26) * rank : moonInk * night
                    table.append(Pigment(scale: storm ? scale * rainScale : scale, lift: ink))
                }
            }
            ramps = table
        }
    }

    private struct NearbyLight {
        let position: SIMD3<Float>
        let color: SIMD3<Float>
        let radiusSquared: Float
        let inverseRadiusSquared: Float
        let strength: Float
        let beam: SIMD3<Float>?

        init?(_ light: CityPixelLight, buffer: CityVoxelBuffer, local: Float, pitch: Float) {
            guard light.radius > 0, light.intensity > 0 else { return nil }
            let p = light.position
            // Compare the projected world-space sphere with the sprite's
            // bounds in ground texels, not with the coarser raster bounds.
            let x = p.x - p.y + Float(buffer.anchor.x) * pitch
            let y = (p.x + p.y) * floorY - p.z * heightY + Float(buffer.anchor.y) * pitch
            let spanX = light.radius * 1.4142136
            let spanY = light.radius * projectedRadiusY
            guard x + spanX >= 0, x - spanX <= Float(buffer.width) * pitch,
                  y + spanY >= 0, y - spanY <= Float(buffer.height) * pitch else { return nil }
            position = p
            color = rgb(light.color)
            radiusSquared = light.radius * light.radius
            inverseRadiusSquared = 1 / radiusSquared
            strength = light.intensity * local
            beam = light.beamHeading.map { SIMD3(beamDirections[$0], light.radius * 0.12) }
        }
    }

    static func shade(
        _ buffer: CityVoxelBuffer,
        sample: CityPalette.Sample,
        lights: [CityPixelLight],
        storm: Bool,
        flash: Bool,
        emission: RoomEmissionMask = .empty
    ) -> CGImage {
        shade(buffer, sky: Sky(sample: sample, storm: storm), lights: lights, storm: storm, flash: flash,
              modelScale: buffer.modelScale, emission: emission).image
    }

    fileprivate static func shade(
        _ buffer: CityVoxelBuffer, sky: Sky, lights: [CityPixelLight], storm: Bool, flash: Bool,
        modelScale: Float, emission: RoomEmissionMask
    ) -> (image: CGImage, rgba: UnsafeRawPointer) {
        // Preserve the silhouette at lower resolution without drawing a
        // proportionally heavier outline on scaled-up models.
        let rimCoverage = 1 / (255 * max(1, modelScale))
        let legacyEmission = 0.28 + 0.72 * sky.local
        let pitch = Float(buffer.stride) * modelScale
        let nearby = lights.compactMap { NearbyLight($0, buffer: buffer, local: sky.local, pitch: pitch) }
        let width = buffer.width
        let height = buffer.height
        let count = width * height
        let byteCount = count * MemoryLayout<UInt32>.stride
        let bytes = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 16)
        let output = bytes.bindMemory(to: UInt32.self, capacity: count)
        let originX = Float(buffer.anchor.x)
        let originY = Float(buffer.anchor.y)
        let phaseX = Int(buffer.anchor.x.rounded(.down)) & 1
        let phaseY = Int(buffer.anchor.y.rounded(.down)) & 1
        let inverseFloorY = 1 / floorY

        buffer.pixels.withUnsafeBufferPointer { pixels in
            for y in 0..<height {
                let row = y * width
                let sy = Float(y) + 0.5 - originY
                let bayerRow = ((y & 1) ^ phaseY) * 3
                for x in 0..<width {
                    let index = row + x
                    let px = pixels[index]
                    guard px.alpha != 0 else {
                        output[index] = 0
                        continue
                    }
                    let n = px.normal
                    let response = material(px.material)
                    let group = Int(px.emissionGroup)
                    let base = rgb(group == 0 ? px.color : emission.color(group, reflective: px.color))
                    let ao = Float(px.ao) * (1 / 255)
                    let rim = Float(px.rim) * rimCoverage
                    let direction = max(0, simd_dot(n, sky.orbit))
                    let direct = direction * sky.directional * response.diffuse
                    // A horizontal sky hemisphere covers (1 + n.z) / 2
                    // of the cosine-weighted view. The underside sees only
                    // the weaker ground bounce. AO cuts both in crevices.
                    let skyView = (1 + n.z) * 0.5
                    let tone = sky.ambient * (0.15 + 0.85 * skyView) + direct - 0.28 * ao
                    // Only a narrow window near a band threshold is dithered.
                    // Anchor phase keeps the 2×2 matrix fixed to the object.
                    let bayer = bayerRow ^ (((x & 1) ^ phaseX) * 2)
                    let grain = (Float(bayer) - 1.5) * response.dither * (0.7 + 0.3 * ao)
                    let band = min(bandCount - 1, max(0, Int(tone * Float(bandCount - 1) + 0.5 + grain)))
                    var color = sky.ramps[Int(px.material.rawValue) * bandCount + band].at(base)

                    color += color * sky.directTint * direct
                    if rim > 0 {
                        color = mix(color, sky.ink, rim * (0.64 - 0.23 * direction))
                        let glint = rim * direction * sky.directional * response.glint
                        color += simd_max(.zero, sky.edge - color) * glint
                    }
                    if storm {
                        // Rain beads on exposed bevels, not on recessed seams.
                        let wet = max(0, n.z) * (1 - ao) * response.glint
                        let sparkle = wet * (0.32 + 1.85 * rim)
                        color += simd_max(.zero, wetEdge - color) * sparkle
                    }
                    if !nearby.isEmpty {
                        let sx = Float(x) + 0.5 - originX
                        let sum = (sy + px.z * heightY) * inverseFloorY
                        // Each raster axis and depth have the same pitch.
                        // Invert the isometric map, then compare world distances.
                        let surface = SIMD3((sum + sx) * 0.5, (sum - sx) * 0.5, px.z) * pitch
                        color += reflectedLight(at: surface, normal: n, pigment: base, lights: nearby)
                    }
                    if flash {
                        let catchLight = max(0, simd_dot(n, flashDirection))
                        let exposure = 0.045 + 0.32 * catchLight + rim * (0.30 + 0.41 * catchLight)
                        color += simd_max(.zero, flashTint - color) * exposure
                    }
                    if px.emission != 0 {
                        // Room sockets already resolve power and illumination
                        // in the emission layer. Legacy authored lamps retain
                        // their existing local-sky grading.
                        let pulse = group == 0
                            ? Float(px.emission) * (1 / 255) * legacyEmission
                            : Float(emission.emission(group, maximum: px.emission)) * (1 / 255)
                        if pulse > 0 {
                            let filament = base * 1.04 + SIMD3<Float>(51, 46, 37)
                            color += simd_max(.zero, filament - color) * pulse
                        }
                    }
                    output[index] = premultipliedRGBA(color, alpha: px.alpha)
                }
            }
        }

        // The immutable provider owns the only pixel allocation. No bitmap
        // context, Swift array or NSData bridge copies the shaded pixels.
        let provider = CGDataProvider(dataInfo: nil, data: bytes, size: byteCount) { _, pixels, _ in
            UnsafeMutableRawPointer(mutating: pixels).deallocate()
        }!
        let image = CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: colorSpace, bitmapInfo: rgba,
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
        return (image, UnsafeRawPointer(bytes))
    }

    private static func reflectedLight(
        at surface: SIMD3<Float>, normal: SIMD3<Float>, pigment: SIMD3<Float>, lights: [NearbyLight]
    ) -> SIMD3<Float> {
        var total: Float = 0
        var spectrum = SIMD3<Float>.zero
        for light in lights {
            let delta = light.position - surface
            let distanceSquared = simd_length_squared(delta)
            guard distanceSquared < light.radiusSquared else { continue }
            let cosine = simd_dot(normal, delta)
            guard cosine > 0 else { continue }
            let incidence = min(1, cosine / sqrtf(distanceSquared))
            let falloff = 1 - distanceSquared * light.inverseRadiusSquared
            var amount = falloff * falloff * incidence * light.strength
            if let beam = light.beam {
                let forward = -(beam.x * delta.x + beam.y * delta.y)
                guard forward > 0 else { continue }
                let offset = abs(beam.x * delta.y - beam.y * delta.x)
                // The pair of lamps projects one widening fan onto facades.
                let width = beam.z + 0.42 * forward
                let aperture = unit(1 - (offset + abs(delta.z) * 0.72) / width)
                amount *= aperture * (2 - aperture)
            }
            total += amount
            spectrum += light.color * amount
        }
        guard total > 0 else { return .zero }
        // A few soft rings on the ramp, not a blurred halo baked into texels.
        let band = min(1, (total * 16).rounded() * (1 / 16))
        return spectrum * (band / total) * (pigment * (0.41 / 255) + SIMD3(repeating: 0.51))
    }

    private static func rgb(_ color: UInt32) -> SIMD3<Float> {
        SIMD3(Float((color >> 16) & 255), Float((color >> 8) & 255), Float(color & 255))
    }

    private static func premultipliedRGBA(_ color: SIMD3<Float>, alpha: UInt8) -> UInt32 {
        let limit = SIMD3<Float>(repeating: 255)
        var channels = simd_min(limit, simd_max(.zero, color))
        if alpha < 255 { channels *= Float(alpha) * (1 / 255) }
        let packed = UInt32(channels.x + 0.5) | (UInt32(channels.y + 0.5) << 8)
            | (UInt32(channels.z + 0.5) << 16) | (UInt32(alpha) << 24)
        return packed.littleEndian
    }

    private static func unit(_ value: Float) -> Float { min(1, max(0, value)) }

    private static func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> {
        a + (b - a) * t
    }
}

/// Independent cost budgets let compact image variants survive eviction of
/// much larger surface buffers. An image hit never invokes the builder.
@MainActor final class CityVoxelCache {
    static let shared = CityVoxelCache()

    final class Stamp {
        let image: CGImage
        let byteCost: Int
        fileprivate var shadedSlot: Int?
        private let bounds: CGRect
        // The image's data provider owns these bytes. Retaining the stamp
        // for picking neither copies the image nor allocates a hit mask.
        private let rgba: UnsafeRawPointer?
        private lazy var drawable = Image(decorative: image, scale: 1).interpolation(.none)

        init(image: CGImage, anchor: CGPoint, stride: Int, rgba: UnsafeRawPointer? = nil) {
            self.image = image
            self.rgba = rgba
            byteCost = image.bytesPerRow * image.height
            let pitch = IsoProjection.s * CGFloat(stride) / CityScale.groundTexelsPerWorldUnit
            bounds = CGRect(x: -anchor.x * pitch, y: -anchor.y * pitch,
                            width: CGFloat(image.width) * pitch, height: CGFloat(image.height) * pitch)
        }

        func projectedBounds(at origin: CGPoint, scale: CGFloat) -> CGRect {
            CGRect(x: origin.x + bounds.minX * scale, y: origin.y + bounds.minY * scale,
                   width: bounds.width * scale, height: bounds.height * scale)
        }

        func paints(_ point: CGPoint, in rect: CGRect) -> Bool {
            guard rect.contains(point) else { return false }
            guard let rgba else { return true }
            let x = min(image.width - 1, Int((point.x - rect.minX) / rect.width * CGFloat(image.width)))
            let y = min(image.height - 1, Int((point.y - rect.minY) / rect.height * CGFloat(image.height)))
            return withExtendedLifetime(image) {
                rgba.load(fromByteOffset: y * image.bytesPerRow + x * 4 + 3, as: UInt8.self) != 0
            }
        }

        @MainActor
        func draw(in context: GraphicsContext, at origin: CGPoint, scale: CGFloat, frame: CityVoxelFrame?,
                  visibleRect: CGRect? = nil) {
            let rect = projectedBounds(at: origin, scale: scale)
            if let visibleRect {
                guard rect.intersects(visibleRect) else { return }
            } else if let frame, let visible = frame.viewport, !rect.intersects(visible),
                      context.transform == frame.worldTransform {
                // Island-local halls and shadows are translated by the deck.
                // Their parent already culled them in world coordinates.
                return
            }
            if let frame, frame.rasterStride == 6 {
                context.draw(frame.resolve(self, image: drawable, in: context), in: rect)
            } else {
                context.draw(drawable, in: rect)
            }
        }
    }

    private struct GeometryKey: Hashable {
        let name: String
        let angle: Int
        let stride: Int
        let creaseScale: Float
    }

    private struct IlluminationKey: Hashable {
        let time: Int
        let lights: [CityPixelLight]
        let modelScale: Float
        let storm: Bool
        let flash: Bool
    }

    private struct ImageKey: Hashable {
        let geometry: GeometryKey
        let illumination: IlluminationKey
        let emission: RoomEmissionMask
    }

    private var geometry = CostCache<GeometryKey, CityVoxelBuffer>(byteLimit: 112 * 1024 * 1024, countLimit: 768)
    // A street-zoom frame can show more shaded sprites than the soft budget
    // holds (about 63 MB for a 1600x1000 point window at 2x). Entries the
    // current frame already drew may overflow it, so the next frame hits
    // instead of re-rasterizing every building and tree.
    // A province can show thousands of small terrain stamps. Bound their
    // memory by the same byte budget without cycling the entire visible set.
    private var shaded = CostCache<ImageKey, Stamp>(byteLimit: 64 * 1024 * 1024, countLimit: 6144,
                                                     pinnedByteLimit: 320 * 1024 * 1024)
    private var lastSky: (time: Int, storm: Bool, value: CityPixelLighting.Sky)?

    /// Marks a new overlay frame: sprites drawn in this or the previous frame
    /// stay pinned against eviction up to the shaded ceiling.
    func beginFrame() {
        shaded.beginFrame()
    }

    /// Shaded sprites rendered since launch: every miss shades a sprite.
    var shadedMisses: Int { shaded.misses }

    /// Placement aliases are weak. Re-pin through the slot only if it
    /// still holds this exact image; an eviction may have reused the slot.
    func keepAlive(_ stamp: Stamp) -> Bool {
        guard let slot = stamp.shadedSlot else { return false }
        return shaded.touch(at: slot) { $0 === stamp }
    }

    private static let illuminationTicks = 192

    /// Preserve every regular 15-minute city frame while grouping close
    /// render pins. Render from the bucket, not its first visitor.
    static func illuminationEpoch(_ sample: CityPalette.Sample) -> Int {
        Int((sample.t * Double(illuminationTicks)).rounded()) % illuminationTicks
    }

    func sprite(
        key: String,
        angle: Int,
        sample: CityPalette.Sample,
        lights: [CityPixelLight],
        storm: Bool,
        flash: Bool,
        modelScale: Float = 1,
        stride: Int = 1,
        emission: RoomEmissionMask = .empty,
        build: () -> CityVoxelBuffer
    ) -> Stamp {
        let creaseScale = max(1, modelScale)
        let geometryKey = GeometryKey(name: key, angle: angle & 15, stride: stride, creaseScale: creaseScale)
        let time = Self.illuminationEpoch(sample)
        let snapped = Self.quantize(lights)
        // Sub-native scaling changes world-space lighting distances, not
        // the raster shape or crease coverage. Only a lit image needs it.
        let shadeScale = snapped.isEmpty ? creaseScale : modelScale
        let illumination = IlluminationKey(time: time, lights: snapped, modelScale: shadeScale, storm: storm, flash: flash)
        let imageKey = ImageKey(geometry: geometryKey, illumination: illumination, emission: emission)
        if let sprite = shaded.value(for: imageKey) { return sprite }

        let buffer: CityVoxelBuffer
        if let cached = geometry.value(for: geometryKey) {
            buffer = cached
        } else {
            let buildStart = CityFrameProfiler.start()
            buffer = build()
            CityFrameProfiler.stop(.voxelBuild, buildStart)
            geometry.insert(buffer, for: geometryKey, cost: buffer.pixels.count * MemoryLayout<CityVoxelPixel>.stride)
        }
        let shadeStart = CityFrameProfiler.start()
        let sky: CityPixelLighting.Sky
        if let lastSky, lastSky.time == time, lastSky.storm == storm {
            sky = lastSky.value
        } else {
            sky = CityPixelLighting.Sky(
                sample: CityPalette.sample(t: Double(time) / Double(Self.illuminationTicks)), storm: storm
            )
            lastSky = (time, storm, sky)
        }
        let bitmap = CityPixelLighting.shade(buffer, sky: sky, lights: snapped, storm: storm, flash: flash,
                                            modelScale: shadeScale, emission: emission)
        CityFrameProfiler.stop(.voxelShade, shadeStart)
        let sprite = Stamp(image: bitmap.image, anchor: buffer.anchor, stride: buffer.stride, rgba: bitmap.rgba)
        sprite.shadedSlot = shaded.insert(sprite, for: imageKey,
                                          cost: sprite.byteCost + snapped.count * MemoryLayout<CityPixelLight>.stride)
        return sprite
    }

    private static func quantize(_ lights: [CityPixelLight]) -> [CityPixelLight] {
        guard !lights.isEmpty else { return [] }
        var snapped: [CityPixelLight] = []
        snapped.reserveCapacity(lights.count)
        for light in lights where light.radius > 0 {
            let intensity = (light.intensity * 32).rounded() * (1 / 32)
            guard intensity > 0 else { continue }
            // Bucket by a fraction of the falloff radius, independent of
            // zoom. Continuous ground pools still track each moving socket.
            let step: Float = light.radius < 8 ? 0.5 : 2
            let spacing = max(step, light.radius * 0.10)
            let p = light.position / spacing
            snapped.append(CityPixelLight(
                position: SIMD3(p.x.rounded(), p.y.rounded(), p.z.rounded()) * spacing,
                color: light.color, radius: max(step, (light.radius / step).rounded() * step), intensity: intensity,
                beamHeading: light.beamHeading
            ))
        }
        if snapped.count > 1 {
            snapped.sort {
                let a = ($0.position.x, $0.position.y, $0.position.z, $0.radius, $0.color, $0.intensity)
                let b = ($1.position.x, $1.position.y, $1.position.z, $1.radius, $1.color, $1.intensity)
                return a == b ? ($0.beamHeading ?? -1) < ($1.beamHeading ?? -1) : a < b
            }
        }
        return snapped
    }

    /// An intrusive LRU: a hit relinks one slot, and eviction walks only
    /// the entries it actually removes. Two pinned generations can exceed
    /// the soft byte budget but never the hard byte or entry limit.
    struct CostCache<Key: Hashable, Value> {
        private struct Entry {
            let key: Key
            var value: Value
            let cost: Int
            var generation: UInt64
            var previous = -1
            var next = -1
        }

        private struct List {
            var head = -1
            var tail = -1
        }

        let byteLimit: Int
        let countLimit: Int
        let pinnedByteLimit: Int
        private let usesPinning: Bool
        private var generation: UInt64 = 2
        // Oldest to newest within each list. Lists 1 and 2 are the previous
        // and current frames; list 0 is the entire evictable partition.
        private var lists = [List(), List(), List()]
        private var slots: [Entry?] = []
        private var freeSlots: [Int] = []
        private var indices: [Key: Int] = [:]
        /// Lookups that found nothing, for benchmarks and cache tests.
        private(set) var misses = 0
        private(set) var byteCount = 0

        init(byteLimit: Int, countLimit: Int, pinnedByteLimit: Int? = nil) {
            precondition(byteLimit >= 0 && countLimit >= 0)
            self.byteLimit = byteLimit
            self.countLimit = countLimit
            self.pinnedByteLimit = max(byteLimit, pinnedByteLimit ?? byteLimit)
            usesPinning = self.pinnedByteLimit > byteLimit
        }

        var count: Int { indices.count }

        mutating func beginFrame() {
            guard usesPinning else { return }
            // Expire the entire old generation by splicing its list onto
            // the evictable tail. No per-entry retagging is needed.
            let aged = lists[1]
            if aged.head >= 0 {
                let tail = lists[0].tail
                if tail >= 0 {
                    slots[tail]!.next = aged.head
                    slots[aged.head]!.previous = tail
                } else {
                    lists[0].head = aged.head
                }
                lists[0].tail = aged.tail
            }
            lists[1] = lists[2]
            lists[2] = List()
            generation &+= 1
            trimEvictable(to: byteLimit)
        }

        mutating func value(for key: Key) -> Value? {
            guard let index = indices[key] else {
                misses += 1
                return nil
            }
            touch(index)
            return slots[index]!.value
        }

        mutating func touch(at index: Int, matching: (Value) -> Bool) -> Bool {
            guard let value = slots[index]?.value, matching(value) else { return false }
            touch(index)
            return true
        }

        @discardableResult
        mutating func insert(_ value: Value, for key: Key, cost: Int) -> Int? {
            precondition(cost >= 0)
            guard countLimit > 0 else { return nil }
            if let index = indices[key] {
                if slots[index]!.cost == cost {
                    slots[index]!.value = value
                    touch(index)
                    return index
                }
                remove(index, from: list(for: slots[index]!.generation))
            }
            guard cost <= pinnedByteLimit else { return nil }

            trimEvictable(to: byteLimit - cost)
            let hardTarget = pinnedByteLimit - cost
            while byteCount > hardTarget || count >= countLimit {
                let oldest = lists[0].head >= 0 ? 0 : lists[1].head >= 0 ? 1 : 2
                remove(lists[oldest].head, from: oldest)
            }

            let entry = Entry(key: key, value: value, cost: cost, generation: usesPinning ? generation : 0)
            let index: Int
            if let available = freeSlots.popLast() {
                index = available
                slots[index] = entry
            } else {
                index = slots.count
                slots.append(entry)
            }
            indices[key] = index
            byteCount += cost
            append(index, to: usesPinning ? 2 : 0)
            return index
        }

        private func list(for stamp: UInt64) -> Int {
            if stamp == generation { return 2 }
            if stamp == generation &- 1 { return 1 }
            return 0
        }

        private mutating func touch(_ index: Int) {
            let source = list(for: slots[index]!.generation)
            let destination = usesPinning ? 2 : 0
            guard source != destination || slots[index]!.next >= 0 else { return }
            unlink(index, from: source)
            slots[index]!.generation = usesPinning ? generation : 0
            append(index, to: destination)
        }

        private mutating func trimEvictable(to target: Int) {
            while byteCount > target, lists[0].head >= 0 {
                remove(lists[0].head, from: 0)
            }
        }

        private mutating func remove(_ index: Int, from list: Int) {
            unlink(index, from: list)
            indices.removeValue(forKey: slots[index]!.key)
            byteCount -= slots[index]!.cost
            slots[index] = nil
            freeSlots.append(index)
        }

        private mutating func unlink(_ index: Int, from list: Int) {
            let previous = slots[index]!.previous
            let next = slots[index]!.next
            if previous >= 0 { slots[previous]!.next = next }
            else { lists[list].head = next }
            if next >= 0 { slots[next]!.previous = previous }
            else { lists[list].tail = previous }
        }

        private mutating func append(_ index: Int, to list: Int) {
            let tail = lists[list].tail
            slots[index]!.previous = tail
            slots[index]!.next = -1
            if tail >= 0 { slots[tail]!.next = index }
            else { lists[list].head = index }
            lists[list].tail = index
        }
    }
}
