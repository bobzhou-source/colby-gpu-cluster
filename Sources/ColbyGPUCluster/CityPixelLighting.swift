import CoreGraphics
import Foundation
import simd

struct CityPixelLight: Hashable, Sendable {
    /// Anchor-relative world axes, in the same texels as the raster's depth.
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

    fileprivate struct Pigment {
        let scale: SIMD3<Float>
        let lift: SIMD3<Float>

        func at(_ base: SIMD3<Float>) -> SIMD3<Float> { base * scale + lift }
    }

    // Indigo ink → intact midtone → warm cream. A shadow keeps the material's
    // native hue instead of simply multiplying its channels toward black.
    private static let daylightRamp: [Pigment] = [
        Pigment(scale: SIMD3(0.35, 0.39, 0.49), lift: SIMD3(24, 25, 48)),
        Pigment(scale: SIMD3(0.47, 0.49, 0.56), lift: SIMD3(22, 24, 43)),
        Pigment(scale: SIMD3(0.60, 0.61, 0.65), lift: SIMD3(19, 20, 36)),
        Pigment(scale: SIMD3(0.74, 0.73, 0.73), lift: SIMD3(16, 17, 27)),
        Pigment(scale: SIMD3(0.85, 0.82, 0.79), lift: SIMD3(18, 17, 21)),
        Pigment(scale: SIMD3(0.90, 0.87, 0.81), lift: SIMD3(31, 27, 24)),
        Pigment(scale: SIMD3(0.89, 0.88, 0.83), lift: SIMD3(51, 45, 34)),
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
        case .foliage: Material(diffuse: 1.05, glint: 0.05, dither: 0.090, warmth:  0.15)
        }
    }

    static func skyDirection(sample: CityPalette.Sample) -> SIMD3<Float> {
        CityLighting.sample(palette: sample).orbit
    }

    struct Sky {
        let orbit: SIMD3<Float>
        let ambient: Float
        let face: SIMD3<Float>
        let directional: Float
        let local: Float
        let ink: SIMD3<Float>
        let edge: SIMD3<Float>
        fileprivate let ramps: [Pigment]
        let rake: Float
        let sunset: Float

        /// Intensities come straight from the shared lighting sample, storm
        /// attenuation included; only the pixel color grading lives here.
        init(sample: CityPalette.Sample, storm: Bool) {
            let lighting = CityLighting.sample(palette: sample, storm: storm)
            // Grazing light still separates the walls when the direct sun
            // has fallen below one cel step. Reverse the split at dawn.
            sunset = (1 - Float(lighting.altitude)) * (storm ? 0.28 : 1) * (1 - Float(sample.night))
            rake = Float(lighting.screenSide) * (0.17 * sunset + 0.045)
            orbit = lighting.orbit
            let night = powf(Float(sample.night), 1.18)
            ambient = Float(lighting.ambientIntensity)
            directional = Float(lighting.directionalIntensity)
            local = Float(localIntensity(lighting, storm: storm))
            face = SIMD3<Float>(
                Float(lighting.southeastIntensity), Float(lighting.southwestIntensity), Float(lighting.topIntensity)
            ) - SIMD3(repeating: ambient)
            ink = storm ? SIMD3(7, 15, 35) : mix(SIMD3(41, 35, 62), SIMD3(15, 19, 41), night)
            edge = mix(SIMD3(255, 240, 202), SIMD3(128, 163, 226), night)

            // Daylight color follows the same paper/apricot/coral keyframes
            // as the sky, leaving cool shadows in the low end of the ramp.
            let tint = SIMD3<Float>(Float(sample.tint.r), Float(sample.tint.g), Float(sample.tint.b))
            let tintAmount = Float(sample.tintAmount)
            // Keep the darkest cel steps close to navy ink. Let the upper
            // bands open out into skylight instead of applying a gray veil.
            let rainScale = mix(SIMD3<Float>(0.42, 0.55, 0.70), SIMD3(0.76, 0.86, 0.96), night)
            let materials: [CityVoxelMaterial] = [.matte, .stone, .wood, .glass, .metal, .slate, .foliage]
            var table: [Pigment] = []
            table.reserveCapacity(materials.count * bandCount)
            for kind in materials {
                let warmth = material(kind).warmth
                for i in 0..<bandCount {
                    let rank = Float(i) / Float(bandCount - 1)
                    let day = daylightRamp[i]
                    let dayLift = day.lift + SIMD3<Float>(14, 4, -10) * warmth
                        + (tint - SIMD3(198, 193, 196)) * (tintAmount * (0.23 + 0.57 * rank))
                    let moonScale = SIMD3<Float>(0.24, 0.32, 0.46) * (0.55 + 1.08 * rank)
                    let moonLift = SIMD3<Float>(8, 11, 28) + SIMD3<Float>(12, 22, 35) * rank
                    let scale = mix(day.scale, moonScale, night)
                    if storm {
                        let lift = SIMD3<Float>(5, 12, 29) + SIMD3<Float>(23, 41, 59) * (rank * rank)
                        table.append(Pigment(scale: scale * rainScale, lift: lift))
                    } else {
                        table.append(Pigment(scale: scale, lift: mix(dayLift, moonLift, night)))
                    }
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

        init?(_ light: CityPixelLight, anchor: CGPoint, width: Int, height: Int, local: Float) {
            guard light.radius > 0, light.intensity > 0 else { return nil }
            let p = light.position
            let x = p.x - p.y + Float(anchor.x)
            let y = (p.x + p.y) * floorY - p.z * heightY + Float(anchor.y)
            let spanX = light.radius * 1.415
            // Projected extent of the light's three-dimensional sphere.
            let spanY = light.radius * projectedRadiusY
            guard x + spanX >= 0, x - spanX <= Float(width),
                  y + spanY >= 0, y - spanY <= Float(height) else { return nil }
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
        modelScale: Float = 1
    ) -> CGImage {
        let sky = Sky(sample: sample, storm: storm)
        // A silhouette texel expands with the model. Hold its effective
        // coverage at one ground texel without erasing the edge altogether.
        let rimCoverage = 1 / (255 * max(1, modelScale))
        let nearby = lights.compactMap {
            NearbyLight($0, anchor: buffer.anchor, width: buffer.width, height: buffer.height, local: sky.local)
        }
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
                    let base = rgb(px.color)
                    let ao = Float(px.ao) * (1 / 255)
                    let rim = Float(px.rim) * rimCoverage
                    let direction = max(0, simd_dot(n, sky.orbit))
                    let axes = simd_max(n, .zero)
                    let faceFill = simd_dot(axes * axes, sky.face)
                    let tone = sky.ambient * 0.72 + 0.14 * axes.z
                        + (0.044 + sky.rake) * (n.x - n.y) + 0.35 * faceFill
                        + 0.35 * direction * sky.directional * response.diffuse - 0.23 * ao
                    // Only a narrow window near a band threshold is dithered.
                    // Anchor phase keeps the 2×2 matrix fixed to the object.
                    let bayer = bayerRow ^ (((x & 1) ^ phaseX) * 2)
                    let grain = (Float(bayer) - 1.5) * response.dither * (0.7 + 0.3 * ao)
                    let band = min(bandCount - 1, max(0, Int(tone * Float(bandCount - 1) + 0.5 + grain)))
                    var color = sky.ramps[Int(px.material.rawValue) * bandCount + band].at(base)

                    if sky.sunset > 0 {
                        let warm = max(0, (direction - 0.22) * 1.28)
                        let split = mix(SIMD3<Float>(-6, -9, 13), SIMD3<Float>(43, 14, -14), warm)
                        color += split * sky.sunset
                    }
                    if rim > 0 {
                        color = mix(color, sky.ink, rim * (0.64 - 0.23 * direction))
                        let glint = rim * direction * sky.directional * response.glint
                        color += simd_max(.zero, sky.edge - color) * glint
                    }
                    if storm {
                        // Rain beads on exposed bevels, not on recessed seams.
                        let wet = axes.z * (1 - ao) * response.glint
                        let sparkle = wet * (0.32 + 1.85 * rim) + rim * axes.x * 0.11
                        color += simd_max(.zero, wetEdge - color) * sparkle
                    }
                    if !nearby.isEmpty {
                        let sx = Float(x) + 0.5 - originX
                        let sum = (sy + px.z * heightY) * inverseFloorY
                        let surface = SIMD3((sum + sx) * 0.5, (sum - sx) * 0.5, px.z)
                        color += reflectedLight(at: surface, normal: n, pigment: base, lights: nearby)
                    }
                    if flash {
                        let catchLight = max(0, simd_dot(n, flashDirection))
                        let exposure = 0.045 + 0.32 * catchLight + rim * (0.30 + 0.41 * catchLight)
                        color += simd_max(.zero, flashTint - color) * exposure
                    }
                    if px.emission != 0 {
                        let pulse = Float(px.emission) * (1 / 255) * (0.28 + 0.72 * sky.local)
                        let filament = base * 1.04 + SIMD3<Float>(51, 46, 37)
                        color += simd_max(.zero, filament - color) * pulse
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
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: colorSpace, bitmapInfo: rgba,
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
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
            let incidence = distanceSquared > 0.0001
                ? unit(simd_dot(normal, delta) / sqrtf(distanceSquared)) : 1
            let falloff = 1 - distanceSquared * light.inverseRadiusSquared
            var amount = falloff * falloff * (0.12 + 0.88 * incidence) * light.strength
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

    private struct GeometryKey: Hashable {
        let name: String
        let angle: Int
        let modelScale: Float
    }

    private struct ImageKey: Hashable {
        let geometry: GeometryKey
        let time: Int
        let lights: [CityPixelLight]
        let storm: Bool
        let flash: Bool
    }

    private struct Sprite {
        let image: CGImage
        let anchor: CGPoint
    }

    private var geometry = CostCache<GeometryKey, CityVoxelBuffer>(byteLimit: 112 * 1024 * 1024, countLimit: 768)
    // A street-zoom frame can show more shaded sprites than the soft budget
    // holds (about 63 MB for a 1600x1000 point window at 2x). Entries the
    // current frame already drew may overflow it, so the next frame hits
    // instead of re-rasterizing every building and tree.
    private var shaded = CostCache<ImageKey, Sprite>(byteLimit: 64 * 1024 * 1024, countLimit: 1536,
                                                     pinnedByteLimit: 320 * 1024 * 1024)

    /// Marks a new overlay frame: sprites drawn in this or the previous frame
    /// stay pinned against eviction up to the shaded ceiling.
    func beginFrame() {
        shaded.beginFrame()
    }

    /// Shaded sprites rendered since launch: every miss shades a sprite.
    var shadedMisses: Int { shaded.misses }

    func sprite(
        key: String,
        angle: Int,
        sample: CityPalette.Sample,
        lights: [CityPixelLight],
        storm: Bool,
        flash: Bool,
        modelScale: Float = 1,
        build: () -> CityVoxelBuffer
    ) -> (image: CGImage, anchor: CGPoint) {
        let geometryKey = GeometryKey(name: key, angle: angle & 15, modelScale: modelScale)
        // Preserve every regular 15-minute city frame while grouping close
        // render pins. Render from the bucket, not its first visitor.
        let ticks = 192
        let time = Int((sample.t * Double(ticks)).rounded()) % ticks
        let imageKey = ImageKey(
            geometry: geometryKey, time: time, lights: Self.quantize(lights), storm: storm, flash: flash
        )
        if let sprite = shaded.value(for: imageKey) { return (sprite.image, sprite.anchor) }

        let buffer: CityVoxelBuffer
        if let cached = geometry.value(for: geometryKey) {
            buffer = cached
        } else {
            let buildStart = CityFrameProfiler.start()
            buffer = build()
            CityFrameProfiler.stop(.voxelBuild, buildStart)
            geometry.insert(buffer, for: geometryKey, cost: buffer.pixels.count * MemoryLayout<CityVoxelPixel>.stride)
        }
        let palette = CityPalette.sample(t: Double(time) / Double(ticks))
        let shadeStart = CityFrameProfiler.start()
        let image = CityPixelLighting.shade(buffer, sample: palette, lights: imageKey.lights,
                                           storm: storm, flash: flash, modelScale: modelScale)
        CityFrameProfiler.stop(.voxelShade, shadeStart)
        let sprite = Sprite(image: image, anchor: buffer.anchor)
        shaded.insert(sprite, for: imageKey, cost: image.bytesPerRow * image.height
            + imageKey.lights.count * MemoryLayout<CityPixelLight>.stride)
        return (image, sprite.anchor)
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
        snapped.sort {
            ($0.position.x, $0.position.y, $0.position.z, $0.radius, $0.color, $0.intensity)
                < ($1.position.x, $1.position.y, $1.position.z, $1.radius, $1.color, $1.intensity)
        }
        return snapped
    }

    /// Least-recently-used cache bounded by bytes and entry count.
    ///
    /// Strict LRU misses on every lookup once a frame cycles through more
    /// entries than fit: each miss evicts the entry the same frame needs
    /// next. With `pinnedByteLimit` above `byteLimit`, entries used in the
    /// current or previous frame (see `beginFrame()`) are evicted only
    /// beyond that ceiling or 7/8 of the count limit, so a large visible set
    /// overflows instead of thrashing. Without `beginFrame()` calls every
    /// entry counts as recent and the ceiling is the hard bound.
    struct CostCache<Key: Hashable, Value> {
        private struct Entry {
            let value: Value
            let cost: Int
            var used: UInt64
        }

        let byteLimit: Int
        let countLimit: Int
        let pinnedByteLimit: Int
        private var tick: UInt64 = 0
        private var frameStart: UInt64 = 0
        private var pinnedSince: UInt64 = 0
        private var bytes = 0
        private var entries: [Key: Entry] = [:]
        /// Lookups that found nothing, for benchmarks and cache tests.
        private(set) var misses = 0

        init(byteLimit: Int, countLimit: Int, pinnedByteLimit: Int? = nil) {
            self.byteLimit = byteLimit
            self.countLimit = countLimit
            self.pinnedByteLimit = max(byteLimit, pinnedByteLimit ?? byteLimit)
        }

        var byteCount: Int { bytes }
        var count: Int { entries.count }

        mutating func beginFrame() {
            pinnedSince = frameStart
            frameStart = tick
        }

        mutating func value(for key: Key) -> Value? {
            guard let index = entries.index(forKey: key) else {
                misses += 1
                return nil
            }
            entries.values[index].used = tick
            tick &+= 1
            return entries.values[index].value
        }

        mutating func insert(_ value: Value, for key: Key, cost: Int) {
            guard cost <= byteLimit else { return }
            if bytes + cost > byteLimit || entries.count >= countLimit {
                evict(toFit: cost)
            }
            if let replaced = entries.updateValue(Entry(value: value, cost: cost, used: tick), forKey: key) {
                bytes -= replaced.cost
            }
            bytes += cost
            tick &+= 1
        }

        /// Evicts least recently used entries down to 7/8 of both limits in
        /// one sorted pass, so a full cache does not rescan every entry on
        /// each insert. Entries pinned by the current or previous frame stay
        /// while the pinned ceiling and count limit allow.
        private mutating func evict(toFit cost: Int) {
            let byteTarget = byteLimit - byteLimit / 8
            let countTarget = countLimit - countLimit / 8
            for (key, entry) in entries.sorted(by: { $0.value.used < $1.value.used }) {
                guard bytes + cost > byteTarget || entries.count >= countTarget else { break }
                if pinnedByteLimit > byteLimit, entry.used >= pinnedSince,
                   bytes + cost <= pinnedByteLimit, entries.count < countTarget {
                    break
                }
                bytes -= entry.cost
                entries.removeValue(forKey: key)
            }
        }
    }
}
