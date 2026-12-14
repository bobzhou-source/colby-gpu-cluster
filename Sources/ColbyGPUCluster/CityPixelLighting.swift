import CoreGraphics
import Foundation
import simd
import SwiftUI

/// Deterministic, allocation-free lighting parameters shared by the retained
/// world and live overlay. It changes light response without changing the
/// authored CalmCityStyle material palette.
enum CityLighting {
    /// Offsets are world XY displacement per ten world units of elevation.
    static let maximumShadowLength = 16.0

    /// Projected margin that holds the longest cast shadow of a caster
    /// `height` world units tall, whatever the sun's azimuth.
    static func castShadowMargin(height: CGFloat) -> CGSize {
        let reach = CGFloat(maximumShadowLength) * max(0, height) / 10 * CGFloat(2).squareRoot()
        return CGSize(width: reach * IsoProjection.s, height: reach * IsoProjection.fy)
    }

    struct GeometryKey: Hashable, Sendable {
        let shadowXQuarterUnits: Int
        let shadowYQuarterUnits: Int
        let castAlpha: Int
        let contactAlpha: Int
    }

    struct Sample: Equatable, Sendable {
        let ambientIntensity: Double
        let directionalIntensity: Double
        let localLightIntensity: Double
        let topIntensity: Double
        let southwestIntensity: Double
        let southeastIntensity: Double
        let shadowOffset: CGSize
        let shadowLength: Double
        var shadowOpacity: Double
        let contactOpacity: Double
        let orbit: SIMD3<Float>
        /// Elevation of the light source above the horizon, 0...1.
        let altitude: Double
        /// Screen-horizontal component of the light: +1 lights from screen
        /// right (the +X face), negative values light from screen left.
        let screenSide: Double
        var geometryKey: GeometryKey {
            GeometryKey(shadowXQuarterUnits: Int((shadowOffset.width * 4).rounded()),
                        shadowYQuarterUnits: Int((shadowOffset.height * 4).rounded()),
                        castAlpha: Int((shadowOpacity * 255).rounded()),
                        contactAlpha: Int((contactOpacity * 255).rounded()))
        }

        func displacement(height: CGFloat) -> CGSize {
            CGSize(width: shadowOffset.width * height / 10, height: shadowOffset.height * height / 10)
        }
    }

    /// The visible light source: its altitude (0 at the horizon, 1 overhead)
    /// and its horizontal azimuth in world XY radians (0 = +X, π/2 = +Y).
    struct Celestial: Equatable, Sendable {
        let altitude: Double
        let azimuth: Double

        /// sin(45° − azimuth): the light's screen-horizontal share. The
        /// screen's vertical axis is the world x = y diagonal.
        var screenSide: Double { sin(.pi / 4 - azimuth) }
    }

    /// Azimuth along one horizon-to-horizon track (0 at rise, 1 at set). It
    /// swings from the +X side across to the +Y side, but crosses the
    /// screen-vertical x = y diagonal only late and low, where the long cast
    /// still clears the roofline; at every higher sun the shadow falls beside
    /// its silhouette instead of hiding behind it.
    static func azimuth(trackProgress p: Double) -> Double {
        // Continue the same tangent through the diagonal, accelerating
        // quadratically for the last part of the descent.
        let tail = max(0, p - diagonalCrossing) / (1 - diagonalCrossing)
        let slope = (45 - riseAzimuth) / diagonalCrossing
        let degrees = riseAzimuth + slope * p + (setAzimuth - riseAzimuth - slope) * tail * tail
        return degrees * .pi / 180
    }

    private static let riseAzimuth = -45.0
    private static let setAzimuth = 70.0
    private static let diagonalCrossing = 0.92

    /// The sun rides t 0.25 → 0.75; the moon rides t 0.75 → 0.25 and retraces
    /// the sun's azimuths backwards, so both handoffs are continuous.
    static func celestial(palette: CityPalette.Sample) -> Celestial {
        let p = palette.sunProgress
        return Celestial(altitude: sin(.pi * p), azimuth: azimuth(trackProgress: p))
    }

    /// Normalized screen-space position for the visible celestial body,
    /// placed on the side the light actually comes from.
    static func celestialPosition(palette: CityPalette.Sample) -> CGPoint {
        let body = celestial(palette: palette)
        return CGPoint(x: 0.48 + 0.30 * body.screenSide, y: 0.62 - 0.56 * body.altitude)
    }

    /// Anchor the phase at local noon so the terminator never flips during
    /// a visible night, even when the orbital track changes sides.
    static func waxing(at date: Date, calendar: Calendar = .current) -> Bool {
        let local = date.timeIntervalSince1970 + Double(calendar.timeZone.secondsFromGMT(for: date))
        let night = floor(local / 86_400 + 0.5)
        // 2000-01-06 new moon, mean synodic month.
        let cycle = (night - 10_962) / 29.53059
        return cycle - floor(cycle) < 0.5
    }

    /// Storm attenuation of the light; every shading path reads it from here.
    static let stormAmbient = 0.76
    static let stormDirectional = 0.22

    static func sample(palette: CityPalette.Sample, storm: Bool = false, rain: Bool = false) -> Sample {
        let daylight = max(0, min(1, palette.dayAmount))
        let rawAmbient = 0.32 + daylight * 0.22
        let local = 0.12 + palette.night * 0.88
        let body = celestial(palette: palette)
        let altitude = body.altitude
        let reach = 0.9 * (1 - 0.74 * altitude)
        let cosA = cos(body.azimuth), sinA = sin(body.azimuth)
        // +X and +Y are the near faces. Both shading paths use the same
        // world vector; the cast ray travels opposite its horizontal part.
        let orbit = simd_normalize(SIMD3(cosA * reach, sinA * reach, 0.14 + altitude))
        let length = maximumShadowLength - 7 * altitude
        let shadowX = -cosA * length, shadowY = -sinA * length

        // The two tracks meet at each horizon. Cross-fade through twilight
        // instead of switching off the directional source at the handoff.
        let t = min(1, daylight / 0.32)
        let sun = t * t * (3 - 2 * t)
        let rawDirectional = daylight + (1 - sun) * (0.09 + 0.41 * altitude)
        let clearDay = min(1, max(0, (0.3 - palette.night) / 0.3))
        // Fade the fractional-power daylight response through the same horizon
        // shoulder as the sun, then cut the cast completely as night takes over.
        let opacity = storm || rain ? 0 : 0.38 * pow(daylight, 0.7) * sun * clearDay * clearDay * (3 - 2 * clearDay)
        let contact = storm ? 0.18 : 0.18 + 0.05 * daylight
        let ambient = storm ? rawAmbient * stormAmbient : rawAmbient
        let directional = storm ? rawDirectional * stormDirectional : rawDirectional
        // The vector palette's three faces are the axial projections of the
        // same orbital light, not a second sun path.
        func face(_ cosine: Double, cap: Double) -> Double {
            // Round the Lambert terminator and highlight shoulder over 2%.
            func positive(_ x: Double) -> Double {
                if x <= -0.02 { return 0 }
                if x >= 0.02 { return x }
                return (x + 0.02) * (x + 0.02) / 0.08
            }
            return cap - positive(cap - ambient - directional * positive(cosine))
        }

        return Sample(
            ambientIntensity: ambient,
            directionalIntensity: directional,
            localLightIntensity: local,
            topIntensity: face(orbit.z, cap: 1.25),
            southwestIntensity: face(orbit.y, cap: 1.15),
            southeastIntensity: face(orbit.x, cap: 1.15),
            shadowOffset: CGSize(width: shadowX, height: shadowY),
            shadowLength: length,
            shadowOpacity: opacity,
            contactOpacity: contact,
            orbit: SIMD3<Float>(orbit),
            altitude: altitude,
            screenSide: body.screenSide
        )
    }
}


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
    static let beamDirections = CityVoxelStack.directions

    /// One aperture for reflected and ground light. The fan remains inside
    /// its lane even at full throw; rear lamps use the same cone at shorter radius.
    static func beamWidth(radius: Float, forward: Float) -> Float { radius * 0.045 + forward * 0.15 }

    static func beamFactor(_ beam: SIMD2<Float>, delta: SIMD3<Float>, radius: Float, filterWidth: Float = 0) -> Float {
        let forward = -(beam.x * delta.x + beam.y * delta.y)
        guard forward > 0 else { return 0 }
        let offset = abs(beam.x * delta.y - beam.y * delta.x)
        let width = beamWidth(radius: radius, forward: forward)
        let footprint = max(width, filterWidth)
        let aperture = unit(1 - offset * offset / (footprint * footprint))
        return aperture * aperture * (width / footprint) * unit(forward * 14 / radius)
    }

    static func localFalloff(_ distanceSquared: Float, inverseRadiusSquared: Float) -> Float {
        let amount = max(0, 1 - distanceSquared * inverseRadiusSquared)
        return amount * amount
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
        let radius: Float
        let beam: SIMD2<Float>?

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
            radius = light.radius
            beam = light.beamHeading.map { beamDirections[$0 & 15] }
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
        let output = UnsafeMutablePointer<UInt32>.allocate(capacity: count)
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

        return (bitmap(output, width: width, height: height), UnsafeRawPointer(output))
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
            var amount = localFalloff(distanceSquared, inverseRadiusSquared: light.inverseRadiusSquared)
                * incidence * light.strength
            if let beam = light.beam { amount *= beamFactor(beam, delta: delta, radius: light.radius) }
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

    static func poolImage(color: UInt32, width: Int, height: Int, strength: (Int, Int) -> Float) -> Image {
        let pixels = UnsafeMutablePointer<UInt32>.allocate(capacity: width * height)
        let tint = rgb(color)
        for y in 0..<height {
            for x in 0..<width {
                pixels[y * width + x] = premultipliedRGBA(tint, alpha: poolAlpha(strength(x, y), x: x, y: y))
            }
        }
        return Image(decorative: bitmap(pixels, width: width, height: height), scale: 1).interpolation(.none)
    }

    /// The provider takes the original pixel allocation without copying it.
    private static func bitmap(_ pixels: UnsafeMutablePointer<UInt32>, width: Int, height: Int) -> CGImage {
        let provider = CGDataProvider(dataInfo: nil, data: pixels, size: width * height * 4) { _, bytes, _ in
            UnsafeMutableRawPointer(mutating: bytes).assumingMemoryBound(to: UInt32.self).deallocate()
        }!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: colorSpace, bitmapInfo: rgba, provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    /// Exact paint geometry, projected once. Depth travels with every vertex
    /// so vertical risers and pitched ribbons need no approximate height mask.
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
        private struct Triangle: Sendable {
            let a, b, c: SIMD3<Float>
            let gradient: SIMD2<Float>
            let bounds: CGRect

            init?(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) {
                let n = simd_cross(b - a, c - a)
                guard abs(n.z) > 0.0001 else { return nil }
                self.a = a
                self.b = b
                self.c = c
                gradient = -SIMD2(n.x, n.y) / n.z
                let lo = simd_min(a, simd_min(b, c)), hi = simd_max(a, simd_max(b, c))
                bounds = CGRect(x: CGFloat(lo.x), y: CGFloat(lo.y),
                                width: CGFloat(hi.x - lo.x), height: CGFloat(hi.y - lo.y))
            }
        }

        let id = UUID()
        let bounds: CGRect
        private let faces: [Triangle]
        private let rows: [Int: [Int]]
        private static let rowHeight: CGFloat = 24

        init(_ surfaces: [Surface]) {
            var bounds = CGRect.null
            var faces: [Triangle] = []
            var rows: [Int: [Int]] = [:]
            for surface in surfaces where surface.vertices.count >= 3 {
                let p = surface.vertices
                for i in 1..<(p.count - 1) {
                    guard let face = Triangle(p[0], p[i], p[i + 1]) else { continue }
                    for row in Self.row(face.bounds.minY)...Self.row(face.bounds.maxY) {
                        rows[row, default: []].append(faces.count)
                    }
                    faces.append(face)
                    bounds = bounds.union(face.bounds)
                }
            }
            self.faces = faces
            self.rows = rows
            self.bounds = bounds
        }

        private static func row(_ y: CGFloat) -> Int { Int(floor(y / rowHeight)) }

        /// The greatest world Z along a projection ray is the visible face.
        /// Each scan band only visits the faces indexed into that band.
        func depths(in rect: CGRect, width: Int, height: Int) -> [Float] {
            let origin = SIMD2(Float(rect.minX), Float(rect.minY))
            let pitch = SIMD2(Float(rect.width) / Float(width), Float(rect.height) / Float(height))
            func screen(_ p: SIMD3<Float>) -> SIMD2<Float> { (SIMD2(p.x, p.y) - origin) / pitch }
            func rowAt(_ y: CGFloat) -> Int {
                max(0, min(height, Int(ceil((Float(y) - origin.y) / pitch.y - 0.5))))
            }
            var result = [Float](repeating: -.infinity, count: width * height)
            for row in Self.row(rect.minY)...Self.row(rect.maxY) {
                guard let indices = rows[row] else { continue }
                let top = CGFloat(row) * Self.rowHeight
                let clip = CityVoxelStack.Bounds(left: 0, top: rowAt(top), right: width,
                                                 bottom: rowAt(top + Self.rowHeight))
                for i in indices {
                    let face = faces[i]
                    guard face.bounds.intersects(rect) else { continue }
                    let a = screen(face.a), b = screen(face.b), c = screen(face.c)
                    let slope = face.gradient * pitch
                    CityVoxelStack.Quad(a, b, c, c).spans(in: clip) { y, start, end in
                        let baseZ = face.a.z + (Float(y) + 0.5 - a.y) * slope.y
                        for x in start..<end {
                            let j = y * width + x
                            result[j] = max(result[j], baseZ + (Float(x) + 0.5 - a.x) * slope.x)
                        }
                    }
                }
            }
            return result
        }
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
            let pitch = IsoProjection.s * CGFloat(stride) / CityVoxelStack.groundTexelsPerWorldUnit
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
/// Planar receivers use the caller's visible top-face clip; pitched roofs and
/// other voxel surfaces use their actual model height range in `lights`.
struct LightReceiver: Sendable {
    enum Material: Sendable { case pavement, podium, deck, water, bedrock }
    let footprint: CGRect
    let elevation: CGFloat
    let material: Material

    @MainActor var path: Path {
        CityRenderer.surfacePath(x: footprint.minX, y: footprint.minY,
                                 w: footprint.width, d: footprint.height, z: elevation)
    }

    func transmission(from light: CityPixelLight, center: CGPoint, slabTexels: Float) -> Float {
        switch material {
        case .podium where !footprint.contains(center):
            return CityPixelLighting.podiumTransmission(sourceZ: light.position.z, slabZ: slabTexels,
                                                        beam: light.beamHeading != nil)
        case .bedrock, .deck, .water:
            return light.position.z >= slabTexels ? 1 : 0
        default: return 1
        }
    }
}

/// World-space emitters live only for the duration of the depth pass. Keep their
/// coordinates in texels, and translate to the exact sprite pivot at lookup.
@MainActor
final class CityVoxelFrame {
    let cameraScale: CGFloat
    private let displayScale: CGFloat
    var viewport: CGRect?
    var worldTransform: CGAffineTransform = .identity
    private var resolvedStamps: [ObjectIdentifier: (CityVoxelCache.Stamp, GraphicsContext.ResolvedImage)] = [:]
    let sample: CityPalette.Sample
    let lighting: CityLighting.Sample
    let localIntensity: Double
    let mood: ClusterMood
    let policy: CityWorldPolicy
    let identity: ClusterIdentity
    let time: TimeInterval
    let flash: Bool
    /// Sample the same surfaces less densely when several native texels
    /// fall inside one display pixel. Zoom never changes the model itself.
    let rasterStride: Int

    nonisolated static func rasterStride(cameraScale: CGFloat, displayScale: CGFloat) -> Int {
        let pixels = cameraScale * max(1, displayScale)
        return pixels < 0.8 ? 6 : pixels < 1.6 ? 3 : pixels < 3 ? 2 : 1
    }

    /// A scaled-up model's texels already cover more pixels. Decimating
    /// them like unscaled masonry erases eyes, runes and wing ribs.
    func stride(for scale: CGFloat) -> Int {
        scale <= 1 ? rasterStride : max(1, Int((CGFloat(rasterStride) / scale).rounded()))
    }
    let interacting: Bool
    /// Visible runtime era and festival-light strength per plot id.
    let runtimeEras: [String: CityRuntimeEra]
    let festivalLights: [String: Double]
    let directives: CityWorldDirectives
    let construction: [String: CityWorldSimulation.DensityTransition]
    /// A visible rider paints the cradle and body in one depth-tested mesh.
    var occupiedHoists: [SIMD2<Int>: CityRenderer.ScaffoldLift] = [:]
    var pavilions: [CityRenderer.PavilionSlot: CityRenderer.VoxelPavilion] = [:]
    var pavilionRoofs: [CityRenderer.PavilionSlot: CityVoxelBuildings.RoofLayout] = [:]
    var storm: Bool { mood.tier == .storm }
    private static let density = Float(CityVoxelStack.groundTexelsPerWorldUnit)
    private static let cellSize = density * 8
    nonisolated static let maximumReceiverExtent: Float = 4
    private var cells: [SIMD2<Int>: [CityPixelLight]] = [:]
    var hasSurfaceLights: Bool { !cells.isEmpty }
    private struct LightCell {
        let sources: [CityPixelLight]
        let revision: UInt64
    }
    private final class LightCells {
        var queried: [SIMD2<Int>: LightCell] = [:]
    }
    private static var latestLightCells = LightCells()
    private static var nextLightRevision: UInt64 = 0
    private let priorLightCells: LightCells
    private let queriedLightCells: LightCells

    struct LightQuery {
        let pivot: SIMD3<Float>
        let center: SIMD2<Float>
        let revision: UInt64
        fileprivate let sources: [CityPixelLight]
    }
    private struct Pool {
        let light: CityPixelLight
        let bounds: CGRect
    }
    private var pools: [Pool] = []
    // Index each emitter once. A podium queries only its own rows plus
    // the largest pool radius, rather than scanning the entire city.
    private static let rowHeight: CGFloat = 32
    private var poolRows: [Int: [Int]] = [:]
    private var maxPoolRadius: CGFloat = 0

    init(sample: CityPalette.Sample, frame: CityFrameState, time: TimeInterval, flash: Double,
         cameraScale: CGFloat, interacting: Bool, displayScale: CGFloat = 1) {
        self.cameraScale = cameraScale
        self.displayScale = displayScale
        self.interacting = interacting
        priorLightCells = Self.latestLightCells
        let queried = LightCells()
        queriedLightCells = queried
        Self.latestLightCells = queried
        rasterStride = Self.rasterStride(cameraScale: cameraScale, displayScale: displayScale)
        self.sample = sample
        lighting = CityLighting.sample(palette: sample, storm: frame.mood.tier == .storm,
                                       rain: frame.policy.wet || frame.mood.tier >= .surge)
        mood = frame.mood
        policy = frame.policy
        localIntensity = CityPixelLighting.localIntensity(lighting, storm: frame.mood.tier == .storm)
        identity = frame.identity
        runtimeEras = frame.runtimeEras
        festivalLights = frame.festivalLights
        directives = frame.directives
        construction = frame.construction
        self.time = time
        self.flash = flash > 0.04
    }

    /// Keep context-bound images only for this overlay Canvas. Retain the
    /// stamps so an eviction cannot recycle an identity during the frame.
    func resolve(_ stamp: CityVoxelCache.Stamp, image: Image, in context: GraphicsContext) -> GraphicsContext.ResolvedImage {
        let key = ObjectIdentifier(stamp)
        if let hit = resolvedStamps[key] { return hit.1 }
        let image = context.resolve(image)
        resolvedStamps[key] = (stamp, image)
        return image
    }

    private func cell(_ v: Float) -> Int { Int(floor(v / Self.cellSize)) }

    func emit(_ position: SIMD3<Float>, _ color: UInt32, _ radius: Float, _ power: Float, castsPool: Bool = true) {
        add(CityPixelLight(position: position * Self.density, color: color,
                           radius: radius * Self.density, intensity: power), castsPool: castsPool)
    }

    func add(_ light: CityPixelLight, castsPool: Bool = true) {
        let p = light.position, r = light.radius
        // An unattenuated light below the surface rank cutoff cannot
        // affect any stamp; its ground pool has a separate cutoff.
        if light.intensity * Float(localIntensity) > 0.05 {
            let reach = r + Self.maximumReceiverExtent * Self.density
            let invalidateQueriedCells = !queriedLightCells.queried.isEmpty
            for y in cell(p.y - reach)...cell(p.y + reach) {
                for x in cell(p.x - reach)...cell(p.x + reach) {
                    let key = SIMD2(x, y)
                    cells[key, default: []].append(light)
                    if invalidateQueriedCells { queriedLightCells.queried.removeValue(forKey: key) }
                }
            }
        }
        if castsPool && Double(light.intensity) * localIntensity * 0.66 > 0.012 {
            let unit = CGFloat(Self.density)
            let bounds = CGRect(x: CGFloat(p.x - r) / unit, y: CGFloat(p.y - r) / unit,
                                width: CGFloat(2 * r) / unit, height: CGFloat(2 * r) / unit)
            let row = Int(floor(bounds.midY / Self.rowHeight))
            poolRows[row, default: []].append(pools.count)
            maxPoolRadius = max(maxPoolRadius, bounds.height / 2)
            pools.append(Pool(light: light, bounds: bounds))
        }
    }

    /// The revision changes whenever the ordered candidates change. Compare
    /// complete cells once per frame, not once for every placed stamp.
    func lightQuery(at point: CGPoint, surfaceZ: CGFloat, around groundCenter: CGPoint?) -> LightQuery? {
        guard !cells.isEmpty else { return nil }
        let w = IsoProjection.unproject(CGPoint(x: point.x, y: point.y + surfaceZ * IsoProjection.fz))
        let pivot = SIMD3(Float(w.x), Float(w.y), Float(surfaceZ)) * Self.density
        let center = groundCenter.map { point in
            let ground = IsoProjection.unproject(point)
            return SIMD2(Float(ground.x), Float(ground.y)) * Self.density
        } ?? SIMD2(pivot.x, pivot.y)
        let key = SIMD2(cell(center.x), cell(center.y))
        guard let sources = cells[key] else { return nil }
        let revision: UInt64
        if let current = queriedLightCells.queried[key] {
            revision = current.revision
        } else {
            if let old = priorLightCells.queried[key], old.sources == sources {
                revision = old.revision
            } else {
                Self.nextLightRevision &+= 1
                revision = Self.nextLightRevision
            }
            queriedLightCells.queried[key] = LightCell(sources: sources, revision: revision)
        }
        return LightQuery(pivot: pivot, center: center, revision: revision, sources: sources)
    }

    func lights(at point: CGPoint, surfaceZ: CGFloat = 0, around groundCenter: CGPoint? = nil,
                extent: Float = 1.8, zRange: ClosedRange<Float> = 0...0) -> [CityPixelLight] {
        guard let query = lightQuery(at: point, surfaceZ: surfaceZ, around: groundCenter) else { return [] }
        return lights(query, extent: extent, zRange: zRange)
    }

    /// Distance to the receiving volume, not to the z=0 projection. The model's
    /// height range is in world units relative to its actual 3D pivot.
    func lights(_ query: LightQuery, extent: Float, zRange: ClosedRange<Float>) -> [CityPixelLight] {
        let pivot = query.pivot
        let center = query.center
        var result: [CityPixelLight] = []
        var scores = SIMD4<Float>(repeating: 0)
        var weakest = 0
        let threshold = Float(localIntensity)
        let margin = extent * Self.density
        let marginSquared = margin * margin
        let bottom = pivot.z + zRange.lowerBound * Self.density
        let top = pivot.z + zRange.upperBound * Self.density
        for source in query.sources {
            let dz = max(0, bottom - source.position.z, source.position.z - top)
            guard dz < source.radius else { continue }
            let delta = SIMD2(source.position.x, source.position.y) - center
            let groundDistance = simd_length_squared(delta)
            let horizontal = groundDistance <= marginSquared ? 0 : max(0, sqrtf(groundDistance) - margin)
            let distance2 = horizontal * horizontal + dz * dz
            let radius2 = source.radius * source.radius
            guard distance2 < radius2 else { continue }
            if let heading = source.beamHeading {
                let beam = CityPixelLighting.beamDirections[heading & 15]
                let forward = -simd_dot(beam, delta)
                let offset = abs(beam.x * delta.y - beam.y * delta.x)
                let width = CityPixelLighting.beamWidth(radius: source.radius, forward: max(0, forward + margin))
                guard forward > -margin, offset < width + margin else { continue }
            }
            let score = source.intensity * (1 - distance2 / radius2)
            guard score * threshold > 0.05 else { continue }
            let slot = result.count < 4 ? result.count : weakest
            guard score > scores[slot] else { continue }
            scores[slot] = score
            let relative = CityPixelLight(position: source.position - pivot, color: source.color, radius: source.radius,
                                          intensity: source.intensity, beamHeading: source.beamHeading)
            if slot == result.count { result.append(relative) } else { result[slot] = relative }
            if result.count == 4 {
                let xy = scores.y < scores.x ? 1 : 0
                let zw = scores.w < scores.z ? 3 : 2
                weakest = scores[zw] < scores[xy] ? zw : xy
            }
        }
        return result
    }

    /// Resolved images are specific to a canvas. Lights remain world-space.
    func beginMovingLayer() { resolvedStamps.removeAll() }

    private struct PoolStamp {
        let rect: CGRect
        let image: Image
        let opacity: Double
    }

    private enum StampKey: Hashable {
        case plane(UInt32, Int?, Int, Int, Int)
        case terrain(UUID, SIMD4<Double>, SIMD3<Float>, Float, UInt32, Int?, Int, Int)
    }

    private static var stamps = CityVoxelCache.CostCache<StampKey, Image>(byteLimit: 16 << 20, countLimit: 384)

    private func stamp(_ key: StampKey, width: Int, height: Int, build: () -> Image) -> Image {
        if let hit = Self.stamps.value(for: key) { return hit }
        let image = build()
        Self.stamps.insert(image, for: key, cost: width * height * 4)
        return image
    }

    /// The same screen-aligned sample pitch and filter are used for all light
    /// sources and receivers, including every face of the recessed terrain.
    private func resolution(_ rect: CGRect) -> (Int, Int) {
        let pitch = max(1 / (cameraScale * displayScale), rect.width / 128, rect.height / 128)
        return (max(1, Int(ceil(rect.width / pitch))), max(1, Int(ceil(rect.height / pitch))))
    }

    private func planarStamp(_ pool: Pool, receiver: LightReceiver) -> PoolStamp? {
        let light = pool.light
        let z = receiver.elevation
        let slab = Float(z) * Self.density
        let center = CGPoint(x: pool.bounds.midX, y: pool.bounds.midY)
        let vertical = (light.position.z - slab) / light.radius
        let section = 1 - vertical * vertical
        guard section > 0 else { return nil }
        let transmission = receiver.transmission(from: light, center: center, slabTexels: slab)
        let opacity = Double(section * section * light.intensity * transmission) * localIntensity * 0.66
        guard opacity > 0.012 else { return nil }

        let radius = pool.bounds.width * CGFloat(sqrt(2 * section)) / 2
        let p = IsoProjection.project(center.x, center.y, z)
        let rx = radius * IsoProjection.s, ry = radius * IsoProjection.fy
        let rect = CGRect(x: p.x - rx, y: p.y - ry, width: 2 * rx, height: 2 * ry)
        guard viewport?.intersects(rect) != false else { return nil }
        let (width, height) = resolution(rect)
        let bucket = light.beamHeading == nil ? 64 : max(1, Int((sqrt(section) * 64).rounded()))
        let key = StampKey.plane(light.color, light.beamHeading, bucket, width, height)
        let image = stamp(key, width: width, height: height) {
            let beam = light.beamHeading.map { CityPixelLighting.beamDirections[$0 & 15] }
            let apertureScale = Float(bucket) / 64
            let filterWidth = apertureScale / Float(min(width, height))
            return CityPixelLighting.poolImage(color: light.color, width: width, height: height) { x, y in
                let dx = (2 * (Float(x) + 0.5) / Float(width) - 1) * 0.70710677
                let dy = (2 * (Float(y) + 0.5) / Float(height) - 1) * 0.70710677
                let delta = SIMD3(-(dy + dx), -(dy - dx), 0)
                let falloff = CityPixelLighting.localFalloff(simd_length_squared(delta), inverseRadiusSquared: 1)
                guard let beam else { return falloff }
                return falloff * CityPixelLighting.beamFactor(beam, delta: delta * apertureScale, radius: 1,
                                                               filterWidth: filterWidth)
            }
        }
        return PoolStamp(rect: rect, image: image, opacity: opacity)
    }

    private func terrainStamp(_ pool: Pool, field: CityPixelLighting.SurfaceField) -> PoolStamp? {
        let light = pool.light
        let unit = CGFloat(Self.density)
        let radius = CGFloat(light.radius) / unit
        let worldZ = CGFloat(light.position.z) / unit
        let p = IsoProjection.project(pool.bounds.midX, pool.bounds.midY, worldZ)
        let rx = radius * IsoProjection.s * CGFloat(2).squareRoot()
        let ry = radius * hypot(IsoProjection.fy * CGFloat(2).squareRoot(), IsoProjection.fz)
        var rect = CGRect(x: p.x - rx, y: p.y - ry, width: 2 * rx, height: 2 * ry).intersection(field.bounds)
        if let viewport { rect = rect.intersection(viewport) }
        guard !rect.isEmpty else { return nil }
        let opacity = Double(light.intensity) * localIntensity * 0.66
        let (width, height) = resolution(rect)
        let raster = SIMD4(Double(rect.minX), Double(rect.minY), Double(rect.width), Double(rect.height))
        let key = StampKey.terrain(field.id, raster, light.position, light.radius, light.color, light.beamHeading, width, height)
        let image = stamp(key, width: width, height: height) {
            let depths = field.depths(in: rect, width: width, height: height)
            let beam = light.beamHeading.map { CityPixelLighting.beamDirections[$0 & 15] }
            let invRadius = 1 / (light.radius * light.radius)
            let dx = Float(rect.width / CGFloat(width) / IsoProjection.s)
            let dy = Float(rect.height / CGFloat(height) / IsoProjection.fy)
            let x0 = Float((rect.minX - IsoProjection.ox) / IsoProjection.s) + dx * 0.5
            let y0 = Float((rect.minY - IsoProjection.oy) / IsoProjection.fy) + dy * 0.5
            let vertical = Float(IsoProjection.fz / IsoProjection.fy)
            let filterWidth = max(dx, dy) * Self.density * 0.70710677
            return CityPixelLighting.poolImage(color: light.color, width: width, height: height) { x, y in
                let z = depths[y * width + x]
                guard z.isFinite else { return 0 }
                let diff = x0 + Float(x) * dx, sum = y0 + Float(y) * dy + z * vertical
                let delta = light.position - SIMD3((sum + diff) * 0.5, (sum - diff) * 0.5, z) * Self.density
                let amount = CityPixelLighting.localFalloff(simd_length_squared(delta), inverseRadiusSquared: invRadius)
                guard let beam else { return amount }
                return amount * CityPixelLighting.beamFactor(beam, delta: delta, radius: light.radius, filterWidth: filterWidth)
            }
        }
        return PoolStamp(rect: rect, image: image, opacity: opacity)
    }

    private func planarStamps(_ receiver: LightReceiver) -> [PoolStamp] {
        if receiver.material == .pavement { return pools.compactMap { planarStamp($0, receiver: receiver) } }
        let pad = receiver.footprint
        let first = Int(floor((pad.minY - maxPoolRadius) / Self.rowHeight))
        let last = Int(floor((pad.maxY + maxPoolRadius) / Self.rowHeight))
        var result: [PoolStamp] = []
        for row in first...last {
            for i in poolRows[row] ?? [] where pools[i].bounds.intersects(pad) {
                if let stamp = planarStamp(pools[i], receiver: receiver) { result.append(stamp) }
            }
        }
        return result
    }

    private func illuminate(_ context: inout GraphicsContext, shadows: ((inout GraphicsContext) -> Void)?,
                            draw: (GraphicsContext, Bool) -> Void, hasLights: Bool) {
        if let shadows {
            if hasLights && lighting.shadowOpacity > 0 {
                context.drawLayer { layer in
                    shadows(&layer)
                    layer.blendMode = .destinationOut
                    draw(layer, true)
                }
            } else {
                shadows(&context)
            }
        }
        if hasLights {
            var light = context
            light.blendMode = .screen
            draw(light, false)
        }
    }

    private func paint(_ stamps: [PoolStamp], in context: GraphicsContext, mask: Bool) {
        var layer = context
        for stamp in stamps {
            layer.opacity = context.opacity * (mask ? min(1, stamp.opacity * 2.8) : CityPixelLighting.poolOpacity(stamp.opacity))
            layer.draw(stamp.image, in: stamp.rect)
        }
    }

    func drawGround(in context: inout GraphicsContext, footprint: CGRect, canyon: CanyonTerrain?,
                    shadows: ((inout GraphicsContext) -> Void)? = nil) {
        let flat = planarStamps(LightReceiver(footprint: footprint, elevation: 0, material: .pavement))
        let relief = canyon.map { canyon in pools.compactMap { terrainStamp($0, field: canyon.paint.lightTerrain) } } ?? []
        illuminate(&context, shadows: shadows, draw: { canvas, mask in
            var plateau = canvas
            if let canyon { plateau.clip(to: canyon.opening, options: .inverse) }
            paint(flat, in: plateau, mask: mask)
            if let canyon, !relief.isEmpty {
                var basin = canvas
                basin.clip(to: canyon.opening)
                paint(relief, in: basin, mask: mask)
            }
        }, hasLights: !flat.isEmpty || !relief.isEmpty)
    }

    func drawPools(context: inout GraphicsContext, receiver: LightReceiver,
                   shadows: ((inout GraphicsContext) -> Void)? = nil) {
        let stamps = planarStamps(receiver)
        illuminate(&context, shadows: shadows, draw: { paint(stamps, in: $0, mask: $1) }, hasLights: !stamps.isEmpty)
    }
}

extension CityRenderer {
    func gatherLights(into field: CityVoxelFrame, plan: CityRenderPlan, band: ZoomBand, chasm: CGRect?,
                      frame: CityFrameState, date: Date, stationary: Bool? = nil) {
        let density = Float(CityVoxelStack.groundTexelsPerWorldUnit)
        let visible = plan.visibleRect.insetBy(dx: -55, dy: -55)
        let headlightsOn = field.policy.vehicleHeadlightsOn
        func carLights(_ car: CityVehicle, hazard: Bool = false) {
            guard headlightsOn || hazard || car.braking, visible.contains(IsoProjection.project(car.x, car.y)) else { return }
            CityVoxelVehicles.forEachLight(for: car, headlightsOn: headlightsOn,
                                          hazardOn: hazard) { point, color, radius, power, beam in
                field.add(CityPixelLight(position: point * density, color: color, radius: radius * density,
                                         intensity: power, beamHeading: beam))
            }
        }
        if stationary != false {
            gatherStationaryLights(into: field, plan: plan, band: band, chasm: chasm, visible: visible, date: date)
            if stationary == true { return }
        }
        for agent in frame.agents where visible.contains(IsoProjection.project(agent.x, agent.y, agent.z)) {
            CityVoxelActors.forEachLight(for: agent, field: field, reduceMotion: reduceMotion) {
                field.emit($0, $1, $2, $3)
            }
        }
        for (index, car) in frame.vehicles.queue.enumerated() {
            carLights(car, hazard: CityVoxelVehicles.hazardIsOn(at: date, reduceMotion: reduceMotion, index: index))
        }
        if !frame.vehicles.commuteByPlotID.isEmpty {
            for cars in frame.vehicles.commuteByPlotID.values {
                for car in cars where chasm?.contains(car.worldPosition) != true { carLights(car) }
            }
        }
        if frame.campground.tentCount > 0 {
            let campKeepout = chasm?.insetBy(dx: -6, dy: -6)
            for (index, camp) in staticPaths.campgrounds.enumerated()
            where campKeepout?.contains(camp.center) != true && visible.contains(IsoProjection.project(camp.center.x, camp.center.y)) {
                let state = frame.campgroundState(index: index, center: camp.center, seed: camp.seed,
                                                  date: date, reduceMotion: reduceMotion)
                if let light = state.light { field.add(light) }
            }
        }
        let ferry = frame.vehicles.ferry
        if let light = CityVoxelVehicles.ferryLantern(for: ferry, night: field.sample.night) {
            let unit = CityVoxelStack.groundTexelsPerWorldUnit
            let lantern = IsoProjection.project(CGFloat(light.position.x) / unit, CGFloat(light.position.y) / unit,
                                                CGFloat(light.position.z) / unit)
            if visible.contains(lantern), !staticPaths.bridgeTop.contains(lantern) { field.add(light) }
        }
        for car in frame.vehicles.ambient where !isCivicRoadPoint((car.x, car.y), chasm: chasm) { carLights(car) }
        let kaiju = frame.kaiju
        if visible.insetBy(dx: -50, dy: -75).contains(IsoProjection.project(kaiju.x, kaiju.y)) {
            gatherKaijuLights(into: field, pose: kaiju)
        }
        let ufo = frame.ufo
        if visible.contains(IsoProjection.project(ufo.x, ufo.y)) {
            field.add(ufo.groundLight, castsPool: false)
            let phase = CityVoxelAerial.ufoFrame(at: date, reduceMotion: reduceMotion)
            if let beacon = CityVoxelAerial.ufoBeaconLight(for: ufo, frame: phase) { field.add(beacon) }
        }
        gatherLeisureLights(into: field, visible: visible)
        gatherShoreLights(into: field, visible: visible)
        gatherFantasyLights(into: field, frame: frame.fantasy, visible: visible)
    }

    private func gatherStationaryLights(into field: CityVoxelFrame, plan: CityRenderPlan, band: ZoomBand,
                                        chasm: CGRect?, visible: CGRect, date: Date) {
        let density = Float(CityVoxelStack.groundTexelsPerWorldUnit)
        let headlightsOn = field.policy.vehicleHeadlightsOn
        // Streets stay lit at every zoom. The full-map view thins the lamp
        // rows to every other post so its light count stays flat.
        let lampStride = band == .province ? 2 : 1
        for index in staticPaths.lampIndex.indices(intersecting: visible) where index % lampStride == 0 {
            let lamp = scape.lamps[index]
            let point = CGPoint(x: lamp.0, y: lamp.1)
            guard !isCivicRoadPoint(lamp, chasm: chasm), roadCondition?.permitsLamp(at: point) != false else { continue }
            let level = streetLampLevel(at: point)
            guard level > 0 else { continue }
            field.emit(SIMD3(Float(lamp.0), Float(lamp.1), CityVoxelProps.lanternLightHeight),
                       0xffad51, 6.6, Float(1.72 * level))
        }
        // Signal heads cast their aspect onto the arm and the asphalt after
        // dusk and in the wet, at the bands that draw the masts.
        if headlightsOn, band != .province {
            let control = scape.trafficControl
            for post in staticPaths.placement.trafficSignals {
                let head = post.headPoint
                guard visible.contains(IsoProjection.project(head.x, head.y)),
                      roadCondition?.permitsProp(post.footprint, attachedTo: control.approaches[post.approach].stopLine) != false,
                      !isCivicRoadPoint((post.position.x, post.position.y), chasm: chasm) else { continue }
                let aspect = control.aspect(forApproach: post.approach, at: date)
                field.emit(SIMD3(Float(head.x), Float(head.y), CityVoxelProps.signalLightHeight),
                           CityVoxelProps.signalColor(aspect), 2.6, 1.25)
            }
        }
        if field.sample.night > 0.02 || field.policy.scaffoldWorkLampsOn {
            for plot in plan.lightPlots where !plot.isCivic && !power.brownout(plot.id) {
                gatherRisingScaffoldLights(into: field, plot: plot, date: date)
                guard power.stage(for: plot.id) != .reclaimed else { continue }
                let stage = densityStage(for: plot)
                for building in plot.buildings where CityDensity.isRevealed(building.revealStage, at: stage) {
                    if band == .street {
                        let bounds = CityVoxelBuildings.worldBounds(plot: plot, building: building).projectedBounds
                        guard CityRenderPlan.lightBounds(for: bounds).intersects(plan.visibleRect) else { continue }
                    }
                    let lights = voxelBuildingLights(for: plot, building: building, sample: field.sample, date: date)
                    guard !lights.isEmpty else { continue }
                    let p = CityVoxelBuildings.origin(plot: plot, building: building)
                    let base = SIMD3(Float(p.x), Float(p.y), 0) * density
                    for light in lights {
                        field.add(CityPixelLight(position: base + light.position, color: light.color,
                                                 radius: light.radius, intensity: light.intensity))
                    }
                }
            }
        }
        gatherFestivalLights(into: field, plan: plan)
        gatherCivicLights(into: field, plan: plan)
    }
}
/// Shadow commands have receivers, not depth keys. The street is painted
/// before the world; each raised receiver consumes its commands immediately
/// after painting its top, before any of its occupants can be drawn.
@MainActor
final class CitySurfaceShadows {
    private var ground: [CityLiveDraw] = []
    private var receivers: [String: [CityLiveDraw]] = [:]
    var rising: [String: [BuildingSpec]] = [:]

    func isRising(_ building: BuildingSpec, on plot: CityPlot) -> Bool {
        rising[plot.id]?.contains(building) == true
    }

    nonisolated init() {}

    func add(on id: String? = nil, _ draw: @escaping CityLiveDraw) {
        if let id { receivers[id, default: []].append(draw) }
        else { ground.append(draw) }
    }

    func drawGround(in context: inout GraphicsContext) {
        for draw in ground { draw(&context) }
    }

    func drawPodium(_ plot: CityPlot, in context: inout GraphicsContext) {
        drawSurface(plot.id, in: &context)
    }

    func drawSurface(_ id: String, in context: inout GraphicsContext) {
        guard let commands = receivers[id] else { return }
        for draw in commands { draw(&context) }
    }
}

extension CityRenderer {
    /// Only the model and pose selection is shared between passes. Neither
    /// the depth queue nor the shaded sprite cache emits any ground ink.
    func shadowPainter(_ lighting: CityLighting.Sample) -> Self {
        var renderer = self
        renderer.shadowLighting = lighting
        return renderer
    }

    func receiver(x: CGFloat, y: CGFloat, z: CGFloat, plan: CityRenderPlan) -> String? {
        guard z >= CityScale.plotSlabHeight else { return nil }
        return plan.visiblePlots.first {
            !$0.isCivic && x >= $0.x && x < $0.x + $0.w && y >= $0.y && y < $0.y + $0.d
        }?.id
    }

    static func surfacePath(x: CGFloat, y: CGFloat, w: CGFloat, d: CGFloat, z: CGFloat) -> Path {
        var path = Path()
        path.move(to: IsoProjection.project(x, y, z))
        path.addLine(to: IsoProjection.project(x + w, y, z))
        path.addLine(to: IsoProjection.project(x + w, y + d, z))
        path.addLine(to: IsoProjection.project(x, y + d, z))
        path.closeSubpath()
        return path
    }

    func groundReceiver(_ context: GraphicsContext, chasm: CGRect?) -> GraphicsContext {
        var canvas = context
        canvas.clip(to: staticPaths.ground)
        if chasm != nil, let canyon = staticPaths.canyon { canvas.clip(to: canyon.opening, options: .inverse) }
        return canvas
    }

    /// A lower receiver sees the same parallel cast translated along the
    /// ray. Use the voxel raster's quantized direction so both stamps align.
    nonisolated static func pavementCastAnchor(_ origin: CGPoint, height: CGFloat,
                                               geometry: CityLighting.GeometryKey) -> CGPoint {
        let dx = CGFloat(geometry.shadowXQuarterUnits) * height / 40
        let dy = CGFloat(geometry.shadowYQuarterUnits) * height / 40
        return CGPoint(x: origin.x + (dx - dy) * IsoProjection.s,
                       y: origin.y + (dx + dy) * IsoProjection.fy)
    }

    static let shadowInk = Color(red: 16 / 255, green: 17 / 255, blue: 38 / 255)

}
