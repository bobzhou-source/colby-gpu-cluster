import CoreGraphics
import Foundation
import os
import simd
import SwiftUI

enum CityBayer {
    static func rank(_ x: Int, _ y: Int) -> Int {
        Int((UInt64(0x5D7F_91B3_6E4C_A280) >> (((y & 3) * 4 + (x & 3)) * 4)) & 15) } }

/// Both bodies follow this world-space orbit; the moon retraces it after dusk.
enum CityLighting {
    private static let maximumReach = 16.0
    struct GeometryKey: Hashable, Sendable { let shadowXQuarterUnits, shadowYQuarterUnits, castAlpha, contactAlpha: Int }
    struct Sample: Equatable, Sendable {
        let orbit: SIMD3<Float>, ambientIntensity, directionalIntensity, localLightIntensity: Double
        let altitude, screenSide: Double, shadowOffset: CGSize, shadowOpacity, contactOpacity: Double
        var geometryKey: GeometryKey {
            GeometryKey(shadowXQuarterUnits: Int((shadowOffset.width * 4).rounded()), shadowYQuarterUnits: Int((shadowOffset.height * 4).rounded()),
                        castAlpha: Int((shadowOpacity * 255).rounded()), contactAlpha: Int((contactOpacity * 255).rounded())) }
        func displacement(height: CGFloat) -> CGSize { CGSize(width: shadowOffset.width * height / 10, height: shadowOffset.height * height / 10) }
    }
    static func castShadowMargin(height: CGFloat) -> CGSize {
        let reach = maximumReach * max(0, height) / 10 * CGFloat(2).squareRoot()
        return CGSize(width: reach * IsoProjection.s, height: reach * IsoProjection.fy) }
    private static func track(_ p: Double) -> (altitude: Double, azimuth: Double, side: Double) {
        // Cross the isometric diagonal only late and low, when the cast clears the roof.
        let tail = max(0, p - 0.92) / (1 - 0.92), slope = 90 / 0.92
        let azimuth = (-45 + slope * p + (115 - slope) * tail * tail) * .pi / 180
        return (sin(.pi * p), azimuth, sin(.pi / 4 - azimuth)) }
    static func celestialPosition(palette: CityPalette.Sample) -> CGPoint {
        let body = track(palette.sunProgress)
        return CGPoint(x: 0.48 + 0.30 * body.side, y: 0.62 - 0.56 * body.altitude) }
    static func waxing(at date: Date, calendar: Calendar? = nil) -> Bool {
        let local = WorldSky.localSeconds(at: date, in: calendar?.timeZone ?? WorldSky.campusZone)
        // Local noon keeps the terminator fixed across midnight. Epoch: 2000-01-06 new moon.
        let cycle = (floor(local / 86_400 + 0.5) - 10_962) / 29.53059
        return cycle - floor(cycle) < 0.5 }
    static func sample(palette: CityPalette.Sample, grade: Grade = .clear, sunPeak: Double = 1, smoke: Double = 0) -> Sample {
        let day = palette.dayAmount, body = track(palette.sunProgress), altitude = body.altitude * sunPeak
        let open = 1 - grade.overcast
        let x = cos(body.azimuth), y = sin(body.azimuth), reach = 0.9 * (1 - 0.74 * altitude)
        let orbit = simd_normalize(SIMD3(x * reach, y * reach, 0.14 + altitude))
        let length = maximumReach - 7 * altitude, t = min(1, day / 0.32), sun = t * t * (3 - 2 * t)
        let clear = min(1, max(0, (0.3 - palette.night) / 0.3))
        let cast = 0.38 * pow(day, 0.7) * sun * clear * clear * (3 - 2 * clear) * open * open
        let direct = day + (1 - sun) * (0.09 + 0.41 * altitude), transmission = 1 / (1 + max(0, smoke) * 0.85)
        let bounce = 1 + 0.06 * grade.snow * day
        return Sample(orbit: SIMD3<Float>(orbit), ambientIntensity: (0.32 + day * 0.22) * (1 - 0.24 * grade.overcast) * bounce * (0.82 + 0.18 * transmission),
                      directionalIntensity: direct * (1 - 0.78 * grade.overcast) * transmission, localLightIntensity: 0.12 + palette.night * 0.88,
                      altitude: altitude, screenSide: body.side, shadowOffset: CGSize(width: -x * length, height: -y * length),
                      shadowOpacity: cast * transmission, contactOpacity: 0.18 + 0.05 * day * open) } }

struct CityPixelLight: Hashable, Sendable {
    let position: SIMD3<Float>, color: UInt32, radius, intensity: Float
    /// Beam yaw in 1/256 turns (≈1.4°), so a lamp follows the vehicle's true heading instead of a 16-step compass.
    var beamHeading: Int? = nil
    var coneSlope: Float = CityPixelLighting.coneSlope
    // Model sockets are already in texels. All world emitters, including local
    // bridge and waterfront stamps, enter through this conversion exactly once.
    static func world(_ point: SIMD3<Float>, _ color: UInt32, _ radius: Float, _ intensity: Float,
                      beam: Int? = nil, scale: CGFloat = 1) -> Self {
        let density = Float(CityScale.density(scale))
        return .init(position: point * density, color: color, radius: radius * density, intensity: intensity, beamHeading: beam) }
    struct Lamp {
        let head: SIMD3<Float>, direction: SIMD2<Float>, integrity: Float, level: Double, abyssal: Bool, arcing: Bool
        static func charged(at p: CGPoint, rim: CGPoint?) -> Bool {
            guard let edge = rim else { return false }
            let across = (p.x - edge.x) / 38, inland = (edge.y - p.y) / 26
            return inland >= 0 && across * across + inland * inland <= 1 }
        func source(relativeTo pivot: SIMD3<Float> = .zero, scale: CGFloat = 1) -> CityPixelLight? {
            guard level > 0 else { return nil }
            let color = abyssal ? CityVoxelProps.abyssLampColor : CityBridge.lampLightColor
            let power = abyssal ? 2.15 : Double(CityBridge.lampLightPower)
            return .world(head - pivot, color, Float(CityBridge.lampLightRadius), Float(power * level), scale: scale) } }
    static let beamSteps = 256
    static func beamHeading(yaw: Double) -> Int { Int((yaw / (2 * .pi) * Double(beamSteps)).rounded()) & (beamSteps - 1) }
    static func direction(beam: Int) -> SIMD2<Float> { let yaw = Float(beam & (beamSteps - 1)) * (2 * .pi / Float(beamSteps))
        return SIMD2(cos(yaw), sin(yaw)) }
    fileprivate var direction: SIMD2<Float>? { beamHeading.map(Self.direction(beam:)) }
    func offset(_ delta: SIMD3<Float>) -> Self {
        Self(position: position + delta, color: color, radius: radius, intensity: intensity, beamHeading: beamHeading, coneSlope: coneSlope) } }

/// W44 emitters use world-space input and feed the same voxel and surface light path as existing emitters.
enum CityMedicalLights {
    static let white: UInt32 = 0xF5F1E6, red: UInt32 = 0xFF3B30, blue: UInt32 = 0x3A7BFF, amber: UInt32 = 0xFFB020
    static let floodlightHeight: Float = 3.6
    static func lantern(at p: SIMD3<Float>, night: Double, overload: Double, time: Double, reduceMotion: Bool) -> CityPixelLight {
        let blend = Curve.ss(0, 1, overload), phase = 2 * Double.pi * time
        let pulse = reduceMotion ? 0 : 0.08 * sin(phase / 1.6) * (1 - blend) + 0.15 * sin(phase) * blend
        return CityPixelLight.world(p, CityVoxelCivic.Hospital.crossRed, 6, Float((0.25 + 0.75 * night) * (1 + pulse)))
    }

    static func canopy(at p: SIMD3<Float>, night: Double) -> CityPixelLight { CityPixelLight.world(p, white, 3, Float(night)) }

    static func floodlight(at mast: CGPoint, toward target: CGPoint, groundZ: Float = 0, level: Double, night: Double) -> CityPixelLight {
        let p = SIMD3(Float(mast.x), Float(mast.y), groundZ + floodlightHeight)
        var beam = CityPixelLight.world(p, white, hypotf(4, floodlightHeight), Float(level * Curve.ss(0.2, 0.8, night)))
        beam.beamHeading = CityPixelLight.beamHeading(yaw: atan2(Double(target.y - mast.y), Double(target.x - mast.x)))
        beam.coneSlope = tanf(19 * .pi / 180)
        return beam
    }

    static func forEachTriageStrobe(at p: SIMD3<Float>, level: Double, overload: Double,
                                   time: Double, night: Double, reduceMotion: Bool, _ emit: (CityPixelLight) -> Void) {
        let gain = level * Curve.ss(1, 2, overload) * night
        guard gain > 0 else { return }
        let blueShare = reduceMotion ? 0.5 : Curve.ss(-0.18, 0.18, cos(2 * .pi * time))
        emit(CityPixelLight.world(p, blue, 1.5, Float(blueShare * gain)))
        emit(CityPixelLight.world(p, white, 1.5, Float((1 - blueShare) * gain)))
    }

    static func burnoutBeacon(at p: SIMD3<Float>, beta: Double, scale: Double, time: Double,
                              night: Double, reduceMotion: Bool) -> CityPixelLight {
        let color = CityVoxelCivic.mix(amber, red, Curve.ss(1.5, 3.5, beta))
        // Interpolate neighboring rate lanes so a slowly changing depth never sweeps a
        // long-running clock's phase by whole cycles in one frame.
        let lane = max(0, beta) * 8, lower = floor(lane)
        func beat(_ i: Double) -> Double { sin(2 * .pi * time * (1 + 0.3 * i / 8) / 1.2) }
        let blend = Curve.ss(0, 1, lane - lower)
        let pulse = reduceMotion ? 1 : 1 + 0.35 * ((1 - blend) * beat(lower) + blend * beat(lower + 1))
        return CityPixelLight.world(p, color, Float(1 + 0.5 * scale), Float(pulse * Curve.ss(0, 1, beta) * night))
    }

    static func vending(at p: SIMD3<Float>, level: Double, night: Double) -> CityPixelLight {
        CityPixelLight.world(p, 0x9FD6FF, 1.6, Float(0.55 * level * night))
    }

    static func hearth(at p: SIMD3<Float>, flame: Double, time: Double, night: Double, reduceMotion: Bool) -> CityPixelLight {
        let flicker = reduceMotion ? 1 : 1 + 0.18 * sin(12 * .pi * time)
        return CityPixelLight.world(p, 0xFF9A3C, 2, Float(flame * flicker * night))
    }
}


private func rgb(_ c: UInt32) -> SIMD3<Float> { SIMD3(Float((c >> 16) & 255), Float((c >> 8) & 255), Float(c & 255)) }
private func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> { a + (b - a) * t }

enum CityRGBABitmap {
    static let format = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue).union(.byteOrder32Little)
    static let deviceRGB = CGColorSpaceCreateDeviceRGB()
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    static func image(owning pixels: UnsafeMutablePointer<UInt32>, width: Int, height: Int, space: CGColorSpace) -> CGImage {
        let bytesPerRow = width * 4
        let provider = CGDataProvider(dataInfo: nil, data: pixels, size: bytesPerRow * height) { _, bytes, _ in
            UnsafeMutableRawPointer(mutating: bytes).assumingMemoryBound(to: UInt32.self).deallocate()
        }!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
                       space: space, bitmapInfo: format, provider: provider, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)!
    }
}
enum CityPixelLighting {
    fileprivate static let floorY = Float(IsoProjection.fy / IsoProjection.s), heightY = Float(IsoProjection.fz / IsoProjection.s)
    private static let projectedRadiusY = sqrtf(2 * floorY * floorY + heightY * heightY)
    private static let flashDirection = simd_normalize(SIMD3<Float>(0.38, -0.47, 0.80))
    private static let flashTint = SIMD3<Float>(220, 241, 255), wetEdge = SIMD3<Float>(139, 204, 246)
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    /// Headlamp cone: ~28° half-angle with a soft bell across it, so paired lamps fan out and overlap on the road.
    fileprivate static let coneSlope: Float = 0.53
    fileprivate static func falloff(_ distance2: Float, _ inverseRadius2: Float) -> Float {
        let amount = max(0, 1 - distance2 * inverseRadius2)
        return amount * amount }
    static func aperture(_ beam: SIMD2<Float>, _ d: SIMD3<Float>, _ radius: Float, filter: Float = 0, slope: Float = coneSlope) -> Float {
        let forward = -(beam.x * d.x + beam.y * d.y)
        guard forward > 0 else { return 0 }
        let offset = abs(beam.x * d.y - beam.y * d.x), width = forward * slope, span = width + filter
        let amount = Curve.unit(1 - offset * offset / (span * span))
        return amount * amount * (width / span) * Curve.unit(forward * 14 / radius) }
    fileprivate static func localIntensity(_ lighting: CityLighting.Sample, grade: Grade) -> Double {
        let local = lighting.localLightIntensity, clear = min(1, local * (1.36 - 0.36 * local))
        return clear + grade.overcast * (0.47 + 0.53 * local - clear) }
    // Diffuse, glint, dither and warmth, in CityVoxelMaterial order.
    private static let materials: [(diffuse: Float, glint: Float, dither: Float, warmth: Float)] = [
        (1.00, 0.08, 0.065, 0.00), (0.93, 0.09, 0.085, 0.18), (0.96, 0.07, 0.060, 0.48), (1.10, 0.28, 0.035, -0.56),
        (1.18, 0.24, 0.040, -0.30), (0.99, 0.16, 0.065, -0.37), (1.05, 0.05, 0.090, 0.15), (1.05, 0.025, 0, 0.15), (0.93, 0.07, 0, 0.24), ]
    private static let dayRamp: [SIMD3<Float>] = [
        SIMD3(0.32, 0.36, 0.50), SIMD3(0.45, 0.49, 0.63), SIMD3(0.59, 0.63, 0.75), SIMD3(0.73, 0.75, 0.84),
        SIMD3(0.86, 0.85, 0.87), SIMD3(0.97, 0.93, 0.90), SIMD3(1.06, 0.99, 0.92), ]
    /// One material response for voxel runs, cached relief and world-space ink.
    struct Sky: Sendable {
        let light: CityLighting.Sample, grade: Grade
        static let ticks = 192
        static func epoch(_ sample: CityPalette.Sample) -> Int { Int((sample.t * Double(ticks)).rounded()) % ticks }
        static func peak(_ altitude: Double) -> UInt8 { UInt8(clamping: Int((16 * altitude).rounded())) }
        init(_ sample: CityPalette.Sample, grade: Grade, peak: UInt8) {
            self.init(epoch: Self.epoch(sample), grade: grade, peak: peak)
        }
        let palette: CityPalette.Sample, orbit, ink, edge, directTint: SIMD3<Float>, ambient, directional: Double, local: Float
        static let plantSnow: SIMD3<Float> = {
            let frost = CityPalette.snowAlbedo
            return SIMD3(Float(frost.r), Float(frost.g), Float(frost.b))
        }()
        /// Snow slides off a crown. Leave enough foliage showing for its silhouette to read against white ground.
        static let crownSnow: Float = 0.42
        let snowAlbedo: SIMD3<Float>, vegetation: CityPalette.Vegetation
        let ramps: [(scale: SIMD3<Float>, lift: SIMD3<Float>)]
        init(epoch: Int, grade: Grade, peak: UInt8) {
            let sample = CityPalette.sample(t: Double(epoch) / Double(Self.ticks))
            self.grade = grade
            light = CityLighting.sample(palette: sample, grade: grade, sunPeak: Double(peak) / 16)
            let night = powf(Float(sample.night), 1.18)
            let o = Float(grade.overcast), snow = Float(grade.snow)
            (palette, orbit) = (sample, light.orbit)
            (ambient, directional, local) = (light.ambientIntensity, light.directionalIntensity, Float(localIntensity(light, grade: grade)))
            vegetation = grade.vegetationTint
            snowAlbedo = mix(Self.plantSnow, SIMD3(64, 72, 81), night)
            ink = mix(mix(mix(SIMD3(31, 29, 52), SIMD3(11, 16, 34), night), SIMD3(7, 15, 35), o),
                      SIMD3(12, 30, 26), 0.3 * Float(grade.dread))
            edge = mix(SIMD3(255, 240, 202), SIMD3(128, 163, 226), night)
            let dusk = 1 - Float(light.altitude), sun = SIMD3<Float>(0.06 + 0.22 * dusk, 0.12 + 0.17 * dusk, -0.06 * dusk)
            directTint = mix(mix(sun, SIMD3(0.025, 0.12, 0.17), night), SIMD3(0.015, 0.085, 0.12), o)
            let tint = SIMD3(Float(sample.skyHorizon.r), Float(sample.skyHorizon.g), Float(sample.skyHorizon.b))
            let tone = (tint - SIMD3(198, 193, 196)) * (Float(sample.tintAmount) / 255)
            let rain = mix(.one, mix(SIMD3(0.58, 0.69, 0.81), SIMD3(0.78, 0.88, 0.98), night), o)
            let chill = mix(.one, SIMD3(0.96, 0.99, 1.04), 0.6 * Float(grade.chill))
            var pigments: [(SIMD3<Float>, SIMD3<Float>)] = []
            pigments.reserveCapacity(materials.count * dayRamp.count)
            for (kind, material) in materials.enumerated() {
                let warmth = SIMD3<Float>(0.05, 0.016, -0.035) * material.warmth
                for (i, ramp) in dayRamp.enumerated() {
                    let rank = Float(i) / 6, day = ramp + warmth + tone * (0.15 + 0.42 * rank)
                    if kind == Int(CityVoxelMaterial.meadow.rawValue) {
                        let shade = 0.65 + 0.35 * rank, turf = SIMD3<Float>(0.21, 0.24, 0.26) * shade
                        pigments.append((mix(day * rain, turf, night), SIMD3(10, 16, 38) * (night * shade)))
                    } else { let scale = mix(day, SIMD3(0.23, 0.32, 0.47) * (0.66 + 0.92 * rank), night)
                        let moon = (SIMD3<Float>(4, 7, 17) + SIMD3(7, 12, 22) * rank) * night
                        let lift = mix(moon, SIMD3<Float>(3, 7, 17) + SIMD3(9, 16, 26) * rank, o)
                        let bounce = SIMD3<Float>(10, 12, 16) * (snow * (1 - night) * (1 - rank))
                        pigments.append((scale * rain * chill, lift + bounce)) } } }
            ramps = pigments
        }
        @inline(__always) func response(_ base: SIMD3<Float>, kind: Int, rank: Float, direct: Float) -> SIMD3<Float> {
            let band = Int(rank), ramp = ramps[kind * 7 + band]
            var c = base * ramp.scale + ramp.lift
            if materials[kind].dither == 0, band < 6 {
                let next = ramps[kind * 7 + band + 1]
                c = mix(c, base * next.scale + next.lift, rank - Float(band))
            }
            return c + c * directTint * direct
        }
        // An unoccluded pixel on a smooth upward-facing receiver. Authored
        // reflective inks can return a fraction of their pigment at night.
        func surface(_ pigment: RGB, _ absorption: Double = 1, material: CityVoxelMaterial = .hardscape) -> RGB {
            let kind = Int(material.rawValue), m = materials[kind]
            let direct = max(0, orbit.z) * Float(directional) * m.diffuse
            let rank = min(6, max(0, (Float(ambient) + direct) * 6 + (m.dither == 0 ? 0 : 0.5)))
            let base = SIMD3(Float(pigment.r), Float(pigment.g), Float(pigment.b))
            var lit = response(base, kind: kind, rank: rank, direct: direct)
            if grade.wet > 0 { lit += simd_max(.zero, wetEdge - lit) * (Float(grade.wet) * m.glint * 0.32) }
            let c = mix(lit, base, Float((1 - absorption) * palette.night))
            return RGB(r: Double(c.x), g: Double(c.y), b: Double(c.z))
        }
        var mist: RGB { surface(cityRGB(0xB9C9C6), 0.96) }
    }
    private typealias Emitter = (point: SIMD3<Float>, spectrum: SIMD3<Float>, radius: Float, radius2: Float,
                                 inverseRadius2: Float, strength: Float, beam: SIMD2<Float>?, coneSlope: Float, screen: SIMD4<Float>)
    fileprivate static func shade(_ b: CityVoxelBuffer, sky: Sky, lights: [CityPixelLight], grade: Grade,
                                  flash: UInt8, snow: UInt8, scale: Float, emission: RoomEmissionMask, smoke: UInt8,
                                  fog: (elevation: Float, pitch: Float, tint: SIMD3<Float>)?) -> (CGImage, UnsafeRawPointer) {
        let transmission = 1 / (1 + Double(smoke) / 4 * 0.85)
        let ambient = Float(sky.ambient * (0.82 + 0.18 * transmission)), directional = Float(sky.directional * transmission)
        let pitch = Float(b.stride) * scale, width = b.width, height = b.height
        let ox = Float(b.anchor.x), oy = Float(b.anchor.y), invFloor = 1 / floorY
        let phaseX = Int(b.anchor.x.rounded(.down)) & 1, phaseY = Int(b.anchor.y.rounded(.down)) & 1
        let rimScale = 1 / (255 * max(1, scale)), legacy = 0.28 + 0.72 * sky.local
        let wet = Float(grade.wet), flashGain = Float(flash) / 2, snowRank = Float(snow) * (16 / 15)
        // Local roof dithering covers a fraction of the crown. Fill only the remaining
        // shortfall to the terrain cover, rather than applying both snow layers in full.
        let localSnow = Float(snow) / 15
        let vegetationSnow = localSnow < 1 ? max(0, (Float(grade.snow) - localSnow) / (1 - localSnow)) : 0
        let emitters = lights.compactMap { light -> Emitter? in
            let p = light.position, r = light.radius, xx = (p.x - p.y) / pitch + ox
            let yy = ((p.x + p.y) * floorY - p.z * heightY) / pitch + oy, sx = r * 1.4142136 / pitch + 1, sy = r * projectedRadiusY / pitch + 1
            let screen = SIMD4(xx - sx, xx + sx, yy - sy, yy + sy)
            guard screen.y >= 0, screen.x <= Float(width), screen.w >= 0, screen.z <= Float(height) else { return nil }
            return (p, rgb(light.color), r, r * r, 1 / (r * r), light.intensity * sky.local, light.direction, light.coneSlope, screen) }
        func directInk(_ p: CityVoxelPixel, _ base: SIMD3<Float>, _ bayer: Int, roofRank: Int, alternates: Bool) -> (SIMD3<Float>, SIMD3<Float>?) {
            let kind = Int(p.material.rawValue), n = p.normal, m = materials[kind], ao = Float(p.ao) * (1 / 255), rim = Float(p.rim) * rimScale
            let angle = max(0, simd_dot(n, sky.orbit)), direct = angle * directional * m.diffuse
            let tone = ambient * (0.15 + 0.85 * ((1 + n.z) * 0.5)) + direct - 0.28 * ao
            func rank(_ bayer: Int) -> Float {
                let grain = (Float(bayer) - 1.5) * m.dither * (0.7 + 0.3 * ao)
                return min(6, max(0, tone * 6 + (m.dither == 0 ? 0 : 0.5 + grain))) }
            func pigment(_ rank: Float) -> SIMD3<Float> {
                var color = sky.response(base, kind: kind, rank: rank, direct: direct)
                if rim > 0 {
                    color = mix(color, sky.ink, rim * (0.64 - 0.23 * angle))
                    color += simd_max(.zero, sky.edge - color) * (rim * angle * directional * m.glint) }
                if wet > 0 { color += simd_max(.zero, wetEdge - color) * (wet * max(0, n.z) * (1 - ao) * m.glint * (0.32 + 1.85 * rim)) }
                return color }
            if snowRank > 0, Float(roofRank) < snowRank * Curve.ss(0.35, 0.75, n.z) * (p.material == .foliage ? Sky.crownSnow : 1) {
                let ramp = sky.ramps[kind * 7 + Int(rank(bayer))]
                let albedo = p.material == .meadow || p.material == .foliage ? Sky.plantSnow : sky.snowAlbedo
                return (albedo * ramp.scale + ramp.lift, nil) }
            let a = rank(bayer), first = pigment(a)
            guard alternates, m.dither != 0 else { return (first, nil) }
            let b = rank(bayer ^ 2)
            return (first, Int(a) == Int(b) ? nil : pigment(b)) }
        let runs = b.styleRuns
        return b.pixels.withUnsafeBufferPointer { source in
            bitmap(width, height) { y, pixels in
                let row = y * width, yy = Float(y) + 0.5, sy = yy - oy, bayerRow = ((y & 1) ^ phaseY) * 3
                var left = Float.infinity, right = -Float.infinity
                for light in emitters where yy >= light.screen.z && yy <= light.screen.w {
                    left = min(left, light.screen.x); right = max(right, light.screen.y) }
                var start = 0
                for i in Int(runs[y])..<Int(runs[y + 1]) { let end = Int(runs[i]), p = source[row + start], x0 = start
                    start = end
                    guard p.alpha != 0 else { (pixels + x0).initialize(repeating: 0, count: end - x0); continue }
                    let group = Int(p.emissionGroup), lens = p.material == .glass && p.emission == 255
                    var base = rgb(group == 0 ? p.color : emission.color(group, reflective: p.color))
                    if p.material == .meadow || p.material == .foliage {
                        base = sky.vegetation.tint(base)
                        if vegetationSnow > 0 {
                            base = mix(base, Sky.plantSnow, vegetationSnow * Curve.ss(0.35, 0.75, p.normal.z) * (p.material == .foliage ? Sky.crownSnow : 1))
                        }
                    }
                    let pulse = p.emission == 0 ? 0 : group == 0 ? Float(p.emission) * (1 / 255) * (lens ? 1 : legacy)
                        : Float(emission.emission(group, maximum: p.emission)) * (1 / 255)
                    let glow = pulse > 0 ? base * 1.04 + SIMD3(51, 46, 37) : .zero
                    let angle = flash == 0 ? 0 : max(0, simd_dot(p.normal, flashDirection))
                    let flashWeight = flashGain * (0.045 + 0.32 * angle + Float(p.rim) * rimScale * (0.30 + 0.41 * angle))
                    func finish(_ color: SIMD3<Float>) -> SIMD3<Float> {
                        let lit = flashWeight > 0 ? color + simd_max(.zero, flashTint - color) * flashWeight : color
                        return pulse > 0 ? lit + simd_max(.zero, glow - lit) * pulse : lit }
                    func tone(_ color: SIMD3<Float>) -> (incident: SIMD3<Float>, finished: SIMD3<Float>, rgba: UInt32) { let lit = finish(color)
                        return (color, lit, fog == nil ? pack(lit, p.alpha) : 0) }
                    let (a, b) = directInk(p, base, bayerRow ^ (((x0 & 1) ^ phaseX) * 2),
                                          roofRank: CityBayer.rank(x0 - Int(ox), y - Int(oy)), alternates: end - x0 > 1)
                    let first = tone(a), second = b.map(tone) ?? first
                    if fog == nil, Float(end) - 0.5 < left || Float(x0) + 0.5 > right {
                        if first.rgba == second.rgba { (pixels + x0).initialize(repeating: first.rgba, count: end - x0) }
                        else { for x in x0..<end { pixels[x] = (x ^ x0) & 1 == 0 ? first.rgba : second.rgba } }
                        continue }
                    for x in x0..<end { let tone = (x ^ x0) & 1 == 0 ? first : second, z = source[row + x].z, xx = Float(x) + 0.5
                        var bounce = SIMD3<Float>.zero
                        if xx >= left, xx <= right { let diff = xx - ox, sum = (sy + z * heightY) * invFloor
                            let surface = SIMD3((sum + diff) * 0.5, (sum - diff) * 0.5, z) * pitch
                            bounce = reflected(at: surface, normal: p.normal, pigment: base, emitters: emitters) }
                        if bounce == .zero, fog == nil { pixels[x] = tone.rgba; continue }
                        var color = bounce == .zero ? tone.finished : finish(tone.incident + bounce)
                        if let fog { let height = fog.elevation.addingProduct(z, fog.pitch)
                            color = mix(color, fog.tint, CityWeatherFX.shroudDensity(at: height, rank: CityBayer.rank(x, y))) }
                        pixels[x] = pack(color, p.alpha) } } } } }
    private static func reflected(at p: SIMD3<Float>, normal: SIMD3<Float>, pigment: SIMD3<Float>, emitters: [Emitter]) -> SIMD3<Float> {
        var total: Float = 0, spectrum = SIMD3<Float>.zero
        for light in emitters { let delta = light.point - p, distance2 = simd_length_squared(delta)
            guard distance2 < light.radius2 else { continue }
            let cosine = simd_dot(normal, delta)
            guard cosine > 0 else { continue }
            var amount = falloff(distance2, light.inverseRadius2) * min(1, cosine / sqrtf(distance2)) * light.strength
            if let beam = light.beam { amount *= aperture(beam, delta, light.radius, slope: light.coneSlope) }
            total += amount; spectrum += light.spectrum * amount }
        guard total >= 1 / 32 else { return .zero }
        let band = min(1, (total * 16).rounded() * (1 / 16))
        return spectrum * (band / total) * (pigment * (0.41 / 255) + SIMD3(repeating: 0.51)) }
    private static func pack(_ color: SIMD3<Float>, _ alpha: UInt8) -> UInt32 {
        var c = simd_min(SIMD3(repeating: 255), simd_max(.zero, color))
        if alpha < 255 { c *= Float(alpha) * (1 / 255) }
        return (UInt32(c.z + 0.5) | UInt32(c.y + 0.5) << 8 | UInt32(c.x + 0.5) << 16 | UInt32(alpha) << 24).littleEndian }
    fileprivate static func poolImage(_ color: UInt32, _ width: Int, _ height: Int, strength: (Int, Int) -> Float) -> CGImage {
        let tint = rgb(color), bands = (0...16).map { pack(tint, UInt8(($0 * 255 + 8) / 16)) }
        return bitmap(width, height) { y, pixels in
            for x in 0..<width { let power = strength(x, y), toe = min(1, power * 8)
                // Dither between adjacent ink bands on the cached bitmap's texel lattice.
                let cutoff = (Float(CityBayer.rank(x, y)) + 0.5) / 16
                let band = Int(power * toe * (2 - toe) * 16 + 1 - cutoff)
                pixels[x] = bands[band] } }.0 }
    private static func bitmap(_ w: Int, _ h: Int, row: (Int, UnsafeMutablePointer<UInt32>) -> Void) -> (CGImage, UnsafeRawPointer) {
        let pixels = UnsafeMutablePointer<UInt32>.allocate(capacity: w * h)
        if w * h >= 65536 {
            // Large voxel misses shade independent rows. The synchronous join keeps both
            // the borrowed geometry and the disjoint destination strips alive.
            nonisolated(unsafe) let base = pixels
            withoutActuallyEscaping(row) { work in
                nonisolated(unsafe) let run = work
                DispatchQueue.concurrentPerform(iterations: 4) { i in
                    for y in (i * h / 4)..<((i + 1) * h / 4) { run(y, base + y * w) } } }
        } else { for y in 0..<h { row(y, pixels + y * w) } }
        return (CityRGBABitmap.image(owning: pixels, width: w, height: h, space: colorSpace), UnsafeRawPointer(pixels)) }
    struct Surface: Sendable {
        fileprivate let vertices: [SIMD3<Float>]
        init(_ points: [CityWorldAnchor]) {
            vertices = points.map { let p = $0.cityProjected; return SIMD3(Float(p.x), Float(p.y), Float($0.z)) } } }
    struct SurfaceField: Sendable {
        private typealias Face = (a: SIMD3<Float>, b: SIMD3<Float>, c: SIMD3<Float>, slope: SIMD2<Float>, bounds: CGRect)
        let id = UUID()
        private(set) var bounds = CGRect.null
        private var faces: [Face] = []
        private var rows: [Int: [Int]] = [:]
        private static let rowHeight: CGFloat = 24
        private static func row(_ y: CGFloat) -> Int { Int(floor(y / rowHeight)) }
        init(_ surfaces: [Surface]) {
            for surface in surfaces where surface.vertices.count >= 3 { let p = surface.vertices, a = p[0]
                for i in 1..<(p.count - 1) { let b = p[i], c = p[i + 1], n = simd_cross(b - a, c - a)
                    guard abs(n.z) > 0.0001 else { continue }
                    let lo = simd_min(a, simd_min(b, c)), hi = simd_max(a, simd_max(b, c))
                    let box = CGRect(x: CGFloat(lo.x), y: CGFloat(lo.y), width: CGFloat(hi.x - lo.x), height: CGFloat(hi.y - lo.y))
                    for row in Self.row(box.minY)...Self.row(box.maxY) { rows[row, default: []].append(faces.count) }
                    faces.append((a, b, c, -SIMD2(n.x, n.y) / n.z, box))
                    bounds = bounds.union(box) } } }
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
                        for x in start..<end { let i = y * width + x
                            result[i] = max(result[i], z + (Float(x) + 0.5 - a.x) * slope.x) } } } }
            return result } } }

final class CityVoxelCache {
    private static let _shared = CityRasterLocal<CityVoxelCache> { CityVoxelCache() }
    static var shared: CityVoxelCache { _shared.value }
    final class Stamp { let image: CGImage
        var byteCost: Int { image.bytesPerRow * image.height }
        fileprivate var slot: Int?
        private static let serial = OSAllocatedUnfairLock(initialState: UInt64(0))
        let id = serial.withLock { $0 += 1; return $0 }
        let silhouette: CGRect
        private let rgba: UnsafeRawPointer? // Owned by the image's provider.
        init(image: CGImage, anchor: CGPoint, stride: Int, rgba: UnsafeRawPointer? = nil) {
            (self.image, self.rgba) = (image, rgba)
            let rect = CGRect(x: -anchor.x, y: -anchor.y, width: CGFloat(image.width), height: CGFloat(image.height))
            silhouette = IsoProjection.bounds(rect, at: .zero, scale: CGFloat(stride) * CityScale.projectedTexel)
        }
        // Only immutable image bytes leave the paint lane, not LRU metadata.
        struct Coverage: @unchecked Sendable {
            let image: CGImage, rgba: UnsafeRawPointer?
            func paints(_ p: CGPoint, in rect: CGRect) -> Bool {
                guard rect.contains(p) else { return false }
                guard let rgba else { return true }
                let x = min(image.width - 1, Int((p.x - rect.minX) / rect.width * CGFloat(image.width)))
                let y = min(image.height - 1, Int((p.y - rect.minY) / rect.height * CGFloat(image.height)))
                return withExtendedLifetime(image) { rgba.load(fromByteOffset: y * image.bytesPerRow + x * 4 + 3, as: UInt8.self) != 0 } }
        }
        var coverage: Coverage { Coverage(image: image, rgba: rgba) }
        func paints(_ p: CGPoint, in rect: CGRect) -> Bool { coverage.paints(p, in: rect) }
        func draw(in context: CityInk, at p: CGPoint, scale: CGFloat, frame: CityVoxelFrame?, visibleRect: CGRect? = nil) {
            let rect = IsoProjection.bounds(silhouette, at: p, scale: scale)
            let visible = visibleRect ?? (context.transform == frame?.worldTransform ? frame?.viewport : nil)
            guard visible?.intersects(rect) != false else { return }
            draw(in: context, rect: rect) }
        fileprivate func draw(in context: CityInk, rect: CGRect) {
            // Models are sampled finer than the screen. Average those samples; dropping them turns windows into speckle.
            let pixels = rect.width * hypot(context.transform.a, context.transform.b) * context.displayScale
            context.draw(image, source: id, in: rect, interpolation: CGFloat(image.width) > pixels * 1.1 ? .medium : .none) } }
    private struct GeometryKey: Hashable { let name: String, angle, stride: Int, scale: Float }
    private struct ImageKey: Hashable {
        let geometry: GeometryKey, time: Int, lights: [CityPixelLight], scale: Float
        let grade: Grade, peak, flash, snow: UInt8, emission: RoomEmissionMask, fogDatum: Int?, fogScale: Float, smoke: UInt8 }
    private var geometry = CostCache<GeometryKey, CityVoxelBuffer>(byteLimit: 192 << 20, countLimit: 1024)
    private var shaded = CostCache<ImageKey, Stamp>(byteLimit: 64 << 20, countLimit: 6144, pinnedByteLimit: 320 << 20)
    private var lastSky: (time: Int, grade: Grade, peak: UInt8, value: CityPixelLighting.Sky)?
    func sky(time: Int, grade: Grade, peak: UInt8) -> CityPixelLighting.Sky {
        if let lastSky, lastSky.time == time, lastSky.grade == grade, lastSky.peak == peak { return lastSky.value }
        let value = CityPixelLighting.Sky(epoch: time, grade: grade, peak: peak)
        lastSky = (time, grade, peak, value)
        return value
    }
    var shadedMisses: Int { shaded.misses }
    private var preparing: [GeometryKey: @Sendable () -> CityVoxelBuffer] = [:]
    // Known geometry can keep drawing its resident stamp until the next lighting pass lands.
    var relightsAsync = false
    private struct Lit { let key: ImageKey; weak var stamp: Stamp? }
    private struct Relit: @unchecked Sendable { let image: CGImage, rgba: UnsafeRawPointer, anchor: CGPoint, stride: Int }
    private var lit = CostCache<GeometryKey, Lit>(byteLimit: 4 << 20, countLimit: 6144)
    // A few full-resolution buildings can evict an entire province of small
    // sprites. Retain just the last distant pose per model across that zoom.
    private var overview = CostCache<GeometryKey, (ImageKey, Stamp)>(byteLimit: 24 << 20, countLimit: 3072)
    private var relighting: [GeometryKey: (key: ImageKey, done: OSAllocatedUnfairLock<Relit?>)] = [:]
    func beginFrame() { shaded.beginFrame()
        for (key, finish) in preparing { store(finish(), key) }
        preparing.removeAll(keepingCapacity: true)
        for (model, job) in relighting {
            guard let r = job.done.withLock({ $0 }) else { continue }
            relighting[model] = nil
            let stamp = Stamp(image: r.image, anchor: r.anchor, stride: r.stride, rgba: r.rgba)
            remember(stamp, job.key) } }
    private func remember(_ stamp: Stamp, _ key: ImageKey) {
        stamp.slot = shaded.insert(stamp, for: key, cost: stamp.byteCost + key.lights.count * MemoryLayout<CityPixelLight>.stride)
        guard relightsAsync else { return }
        let model = key.geometry, cost = MemoryLayout<ImageKey>.stride + key.lights.count * MemoryLayout<CityPixelLight>.stride
        lit.insert(Lit(key: key, stamp: stamp), for: model, cost: cost)
        if model.stride >= 3 { overview.insert((key, stamp), for: model, cost: stamp.byteCost + cost) } }
    struct Bake: Sendable {
        fileprivate let name: String, stride: Int, scale: Float, snow: UInt8, emission: RoomEmissionMask
        fileprivate let grade: Grade, peak, flash: UInt8, time: Int
        fileprivate let sculpt: @Sendable () -> CityVoxelStack
        fileprivate let raster: CityVoxelBuffer?
    }
    func schedule(_ jobs: inout [Bake], key: String, frame: CityVoxelFrame, snow: UInt8,
                  emission: RoomEmissionMask, scale: CGFloat = 1, build: @escaping @Sendable () -> CityVoxelStack) {
        let stride = frame.stride(for: scale), id = GeometryKey(name: key, angle: 0, stride: stride, scale: max(1, Float(scale)))
        if let stamp = lit.value(for: id)?.stamp, keepAlive(stamp) { return }
        if relighting[id] != nil { return }
        jobs.append(.init(name: key, stride: stride, scale: id.scale, snow: snow, emission: emission, grade: frame.grade,
                          peak: frame.peak, flash: frame.flash, time: CityPixelLighting.Sky.epoch(frame.sample),
                          sculpt: build, raster: geometry.value(for: id)))
    }
    // One immutable recipe per budget check. Pending frames take priority.
    func bake(_ job: Bake) {
        let id = GeometryKey(name: job.name, angle: 0, stride: job.stride, scale: job.scale)
        if let stamp = lit.value(for: id)?.stamp, keepAlive(stamp) { return }
        let sky = sky(time: job.time, grade: job.grade, peak: job.peak)
        let raster = job.raster ?? job.sculpt().rasterize(angle: 0, stride: job.stride, modelScale: job.scale)
        if job.raster == nil { store(raster, id) }
        let (image, data) = CityPixelLighting.shade(raster, sky: sky, lights: [], grade: job.grade,
            flash: job.flash, snow: job.snow, scale: job.scale, emission: job.emission, smoke: 0, fog: nil)
        let key = ImageKey(geometry: id, time: job.time, lights: [], scale: job.scale, grade: job.grade,
            peak: job.peak, flash: job.flash, snow: job.snow, emission: job.emission, fogDatum: nil, fogScale: 0, smoke: 0)
        remember(Stamp(image: image, anchor: raster.anchor, stride: raster.stride, rgba: data), key)
    }
    // Overlap visible pose misses with scene submission. Only immutable geometry leaves the main actor.
    func prepare(_ part: CityVoxelTitan.Part, stride: Int) {
        let actor = part.model, key = GeometryKey(name: part.key, angle: actor.angle, stride: stride, scale: max(1, Float(actor.scale)))
        guard geometry.value(for: key) == nil, preparing[key] == nil else { return }
        let result = OSAllocatedUnfairLock(initialState: CityVoxelBuffer?.none)
        let raster: @Sendable () -> CityVoxelBuffer = { result.withLock { buffer in
            if let buffer { return buffer }
            let value = actor.stack.rasterize(angle: key.angle, stride: stride, modelScale: key.scale)
            buffer = value; return value } }
        preparing[key] = raster
        DispatchQueue.global(qos: .userInitiated).async { _ = raster() } }
    private func store(_ buffer: CityVoxelBuffer, _ key: GeometryKey) {
        geometry.insert(buffer, for: key, cost: buffer.pixels.count * MemoryLayout<CityVoxelPixel>.stride + buffer.styleRuns.count * MemoryLayout<Int32>.stride) }
    func keepAlive(_ stamp: Stamp) -> Bool { stamp.slot.map { shaded.touch(at: $0) { $0 === stamp } } ?? false }
    func sprite(key: String, angle: Int, sample: CityPalette.Sample, lights: [CityPixelLight], grade: Grade,
                flash: UInt8, snow: UInt8 = 0, peak: UInt8 = 16, modelScale: Float = 1, stride: Int = 1, emission: RoomEmissionMask = .empty,
                fogDatum: Int? = nil, smoke: UInt8 = 0, extraLights: [CityPixelLight] = [],
                stack: () -> CityVoxelStack? = { nil }, onProxy: () -> Void = {}, build: () -> CityVoxelBuffer) -> Stamp {
        let crease = max(1, modelScale), time = CityPixelLighting.Sky.epoch(sample), lights = Self.snapped(lights, extraLights, modelScale)
        let model = GeometryKey(name: key, angle: angle & 15, stride: stride, scale: crease)
        let scale = lights.isEmpty ? crease : modelScale
        let key = ImageKey(geometry: model, time: time, lights: lights, scale: scale, grade: grade, peak: peak, flash: flash, snow: snow,
                           emission: emission, fogDatum: fogDatum, fogScale: fogDatum == nil ? 0 : modelScale, smoke: smoke)
        // A moving actor often presents the very same lit pose at a new origin.
        // Probe the compact model index first, but never reuse a stale LRU slot
        // or skip a change in receiver lights, rooms, smoke or weather.
        let last = relightsAsync ? lit.value(for: model) : nil
        if let last, last.key == key, let stamp = last.stamp, keepAlive(stamp) {
            if CityFrameProfiler.isEnabled { CityFrameProfiler.work.directStampHits += 1 }
            return stamp
        }
        if let hit = shaded.value(for: key) { return hit }
        if relightsAsync, stride >= 3, let (old, stamp) = overview.value(for: model), old == key {
            stamp.slot = shaded.insert(stamp, for: key, cost: stamp.byteCost + key.lights.count * MemoryLayout<CityPixelLight>.stride)
            return stamp
        }
        let sky = sky(time: time, grade: grade, peak: peak)
        let fog = Self.haze(fogDatum, sky, stride, modelScale)
        let buffer: CityVoxelBuffer
        if let hit = geometry.value(for: model) { buffer = hit }
        else {
            // A zoom changes sampling pitch, not the model or its world bounds.
            // Reproject a resident pose, then refine from immutable voxels off-main.
            if relightsAsync, let proxy = last?.stamp ?? residentLOD(model) {
                if relighting[model] != nil { onProxy(); return proxy }
                if let source = stack() {
                    let done = OSAllocatedUnfairLock(initialState: Relit?.none)
                    relighting[model] = (key, done)
                    Self.refinements.async {
                        let raster = source.rasterize(angle: model.angle, stride: stride, modelScale: crease)
                        let (image, rgba) = CityPixelLighting.shade(raster, sky: sky, lights: lights, grade: grade,
                            flash: flash, snow: snow, scale: scale, emission: emission, smoke: smoke, fog: fog)
                        let result = Relit(image: image, rgba: rgba, anchor: raster.anchor, stride: stride)
                        done.withLock { $0 = result }
                    }
                    onProxy()
                    return proxy
                }
            }
            let start = CityFrameProfiler.start()
            buffer = preparing.removeValue(forKey: model)?() ?? build()
            CityFrameProfiler.stop(.voxelBuild, start)
            if start != 0 { let ms = Double(CityFrameProfiler.start() - start) / 1_000_000
                if ms > CityFrameProfiler.slowestBuild.1 { CityFrameProfiler.slowestBuild = (model.name, ms) } }
            store(buffer, model)
        }
        if let last, last.key.flash >= flash,
           let stamp = last.stamp, keepAlive(stamp) {
            if relighting[model] == nil {
                let done = OSAllocatedUnfairLock(initialState: Relit?.none)
                relighting[model] = (key, done)
                DispatchQueue.global(qos: .userInitiated).async {
                    let (image, rgba) = CityPixelLighting.shade(buffer, sky: sky, lights: lights, grade: grade, flash: flash, snow: snow,
                                                               scale: scale, emission: emission, smoke: smoke, fog: fog)
                    let result = Relit(image: image, rgba: rgba, anchor: buffer.anchor, stride: buffer.stride)
                    done.withLock { $0 = result } } }
            return stamp }
        let start = CityFrameProfiler.start()
        let (image, bytes) = CityPixelLighting.shade(buffer, sky: sky, lights: lights, grade: grade, flash: flash, snow: snow,
                                                     scale: scale, emission: emission, smoke: smoke, fog: fog)
        CityFrameProfiler.stop(.voxelShade, start)
        let stamp = Stamp(image: image, anchor: buffer.anchor, stride: buffer.stride, rgba: bytes)
        remember(stamp, key)
        return stamp }
    // Limit peak scratch space during a province-to-street transition.
    private static let refinements = DispatchQueue(label: "city.voxel.refine", qos: .userInitiated)
    private func residentLOD(_ model: GeometryKey) -> Stamp? {
        for pitch in [1, 2, 3, 6] where pitch != model.stride {
            let alt = GeometryKey(name: model.name, angle: model.angle, stride: pitch, scale: model.scale)
            if let stamp = lit.value(for: alt)?.stamp { return stamp }
            if pitch >= 3, let (_, stamp) = overview.value(for: alt) { return stamp }
        }
        return nil
    }
    // The island, not the viewport, is the tile. A lift or a camera pan only
    // moves its anchor. Cast and surface have different invalidation keys.
    struct Deck { let surface: Stamp, cast: Stamp? }
    private struct WaterKey: Hashable { let geometry: GeometryKey, sun: CityLighting.GeometryKey, rise: Int }
    private var decks = CostCache<String, CityVoxelStack>(byteLimit: 32 << 20, countLimit: 128)
    private var deckHeights = CostCache<String, ClosedRange<Float>>(byteLimit: 1 << 20, countLimit: 1024)
    private var water = CostCache<WaterKey, Stamp>(byteLimit: 16 << 20, countLimit: 256)
    private static func haze(_ datum: Int?, _ sky: CityPixelLighting.Sky, _ stride: Int, _ scale: Float) -> (Float, Float, SIMD3<Float>)? {
        datum.map { value in
            let tint = sky.mist
            return (Float(value) * 0.5, Float(stride) * scale / Float(CityScale.groundTexelsPerWorldUnit),
                    SIMD3(Float(tint.r), Float(tint.g), Float(tint.b)))
        }
    }
    func prepareDeck(name: String, build: @escaping @Sendable () -> CityVoxelStack, frame: CityVoxelFrame,
                     at origin: CGPoint, z: CGFloat, spill: [CityPixelLight], cast: Bool) -> Deck {
        let pitch = CityScale.islandScale, stride = frame.stride(for: pitch), scale = Float(pitch)
        let model = GeometryKey(name: name, angle: 0, stride: stride, scale: scale)
        // A whole bay of sculpted islands outgrows this cache. Only a missing raster or cast may ask for the voxels.
        var sculpted: CityVoxelStack?
        func sculpt() -> CityVoxelStack {
            if let sculpted { return sculpted }
            let stack = decks.value(for: name) ?? build()
            decks.insert(stack, for: name, cost: stack.byteCost)
            sculpted = stack
            return stack }
        func heights() -> ClosedRange<Float> {
            if let hit = deckHeights.value(for: name) { return hit }
            let range = sculpt().heightRange
            deckHeights.insert(range, for: name, cost: 128)
            return range }
        let offset = CityVoxelStack.heroLightOffset, elevation = z + offset.worldZ
        let pivot = CGPoint(x: origin.x + offset.projected.x, y: origin.y + offset.projected.y - offset.worldZ * IsoProjection.fz)
        let local: [CityPixelLight] = frame.lightQuery(at: pivot, surfaceZ: elevation, around: nil).map {
            let h = heights(), unit = scale / Float(CityScale.groundTexelsPerWorldUnit)
            return frame.lights($0, extent: min(CityVoxelFrame.maximumReceiverExtent, 1.8 * scale),
                                zRange: (h.lowerBound * unit)...(h.upperBound * unit))
        } ?? []
        let lights = Self.snapped(local, spill, scale), sky = frame.sky, sun = frame.lighting
        let fog = frame.directives.shroud ? Int((elevation * 2).rounded()) : nil
        let key = ImageKey(geometry: model, time: CityPixelLighting.Sky.epoch(frame.sample), lights: lights,
                           scale: scale, grade: frame.grade, peak: frame.peak, flash: frame.flash, snow: 0,
                           emission: .empty, fogDatum: fog, fogScale: fog == nil ? 0 : scale, smoke: frame.smoke(at: pivot, surfaceZ: elevation))
        let rise = CityScale.texels((z - CanyonTerrain.waterZ) / pitch)
        let shadowKey = WaterKey(geometry: model, sun: sun.geometryKey, rise: rise)
        let surface: Stamp
        if let tile = shaded.value(for: key) { surface = tile }
        else {
            let tile: CityVoxelBuffer
            if let hit = geometry.value(for: model) { tile = hit }
            else { tile = sculpt().rasterize(angle: 0, stride: stride, modelScale: scale); store(tile, model) }
            let (image, rgba) = CityPixelLighting.shade(tile, sky: sky, lights: lights, grade: key.grade,
                flash: key.flash, snow: 0, scale: scale, emission: .empty, smoke: key.smoke, fog: Self.haze(fog, sky, stride, scale))
            surface = Stamp(image: image, anchor: tile.anchor, stride: stride, rgba: rgba)
            remember(surface, key)
        }
        var shadow = cast ? water.value(for: shadowKey) : nil
        if cast, shadow == nil, let (image, anchor) = sculpt().shadow(lighting: sun, stride: stride, elevation: rise, layer: .waterCast) {
            let tile = Stamp(image: image, anchor: anchor, stride: stride)
            water.insert(tile, for: shadowKey, cost: tile.byteCost)
            shadow = tile
        }
        return Deck(surface: surface, cast: shadow)
    }
    private static func snapped(_ lights: [CityPixelLight], _ local: [CityPixelLight], _ scale: Float) -> [CityPixelLight] {
        guard !lights.isEmpty || !local.isEmpty else { return [] }
        var result: [CityPixelLight] = []
        result.reserveCapacity(lights.count + local.count)
        func add(_ light: CityPixelLight, _ factor: Float) { let r = light.radius * factor, rate = (light.intensity * 16).rounded() / 16
            guard r > 0, rate > 0 else { return }
            let step: Float = r < 8 ? 0.5 : max(2, exp2f(floorf(log2f(r))) / 8)
            let radius = max(step, (r / step).rounded() * step), spacing = max(step, radius * 0.10), p = light.position * factor / spacing
            // A beam keeps its exact lens position; snapping would detach it from the lamp that casts it.
            let at = light.beamHeading == nil ? SIMD3(p.x.rounded(), p.y.rounded(), p.z.rounded()) * spacing : light.position * factor
            result.append(.init(position: at, color: light.color, radius: radius, intensity: rate, beamHeading: light.beamHeading, coneSlope: light.coneSlope)) }
        for light in lights { add(light, 1) }
        for light in local { add(light, scale) }
        func order(_ l: CityPixelLight) -> (Float, Float, Float, Float, UInt32, Float) {
            (l.position.x, l.position.y, l.position.z, l.radius, l.color, l.intensity) }
        if result.count > 1 { result.sort { a, b in
            let x = order(a), y = order(b)
            return x == y ? (a.beamHeading ?? -1, a.coneSlope) < (b.beamHeading ?? -1, b.coneSlope) : x < y } }
        return result }
    /// Epochs increase along the LRU, so two pinned frames are always a suffix.
    struct CostCache<Key: Hashable, Value> {
        // Relinking a hit must not copy optional entries (including light arrays
        // and room masks) just to update their neighbours' slot numbers.
        private typealias Entry = (key: Key, value: Value, cost: Int)
        private struct Link { var prev = -1, next = -1, epoch: UInt64 = 0 }
        private var links: [Link] = []
        private let soft, hard, limit: Int
        private var epoch: UInt64 = 2
        private var slots: [Entry?] = [], free: [Int] = [], indices: [Key: Int] = [:]
        private var oldest = -1, newest = -1, bytes = 0
        private(set) var misses = 0
        init(byteLimit: Int, countLimit: Int, pinnedByteLimit: Int? = nil) {
            (soft, hard, limit) = (byteLimit, max(byteLimit, pinnedByteLimit ?? byteLimit), countLimit) }
        mutating func beginFrame() { epoch &+= 1; trim(soft) }
        mutating func value(for key: Key) -> Value? {
            guard let i = indices[key] else { misses += 1; return nil }
            touch(i)
            return slots[i]!.value }
        fileprivate mutating func touch(at i: Int, matching: (Value) -> Bool) -> Bool {
            guard let value = slots[i]?.value, matching(value) else { return false }
            touch(i)
            return true }
        @discardableResult mutating func insert(_ value: Value, for key: Key, cost: Int) -> Int? {
            if let i = indices[key] { remove(i) }
            guard cost <= hard else { return nil }
            trim(soft - cost)
            while bytes > hard - cost || indices.count >= limit { remove(oldest) }
            let i = free.popLast() ?? slots.count, entry: Entry = (key, value, cost)
            if i == slots.count { slots.append(entry); links.append(Link()) } else { slots[i] = entry }
            (indices[key], bytes) = (i, bytes + cost)
            append(i)
            return i }
        private mutating func trim(_ target: Int) {
            while bytes > target, oldest >= 0, links[oldest].epoch < epoch &- 1 { remove(oldest) } }
        private mutating func touch(_ i: Int) {
            if i != newest { unlink(i); append(i) }
            else if hard > soft { links[i].epoch = epoch } }
        private mutating func remove(_ i: Int) {
            unlink(i)
            indices.removeValue(forKey: slots[i]!.key)
            bytes -= slots[i]!.cost
            slots[i] = nil
            free.append(i) }
        private mutating func unlink(_ i: Int) { let p = links[i].prev, n = links[i].next
            if p >= 0 { links[p].next = n } else { oldest = n }
            if n >= 0 { links[n].prev = p } else { newest = p } }
        private mutating func append(_ i: Int) {
            links[i] = Link(prev: newest, epoch: hard > soft ? epoch : 0)
            if newest >= 0 { links[newest].next = i } else { oldest = i }
            newest = i } } }

struct LightReceiver: Sendable {
    enum Material: Sendable { case pavement, podium, deck, water, bedrock }
    let footprint: CGRect, elevation: CGFloat, material: Material
    var path: Path { footprint.citySurface(at: elevation) }
    fileprivate func transmission(_ light: CityPixelLight, at center: CGPoint, slab: Float) -> Float {
        switch material {
        case .podium where !footprint.contains(center):
            let beam = light.beamHeading != nil, leak: Float = beam ? 0.06 : 0.16, x = Curve.unit((light.position.z - slab) / slab / (beam ? 2.5 : 1.5))
            return leak + (1 - leak) * x * x * (3 - 2 * x)
        case .bedrock, .deck, .water: return light.position.z >= slab ? 1 : 0
        default: return 1 } } }

// Camera resolution is sampled at the output device, not at a survey's
// oversampled backing store. No policy here changes the simulation roster.
struct CityDetail: Equatable, Sendable {
    enum Style: Equatable, Sendable { case hidden, mark, full }
    static let minimum: CGFloat = 2, articulated: CGFloat = 6
    let density: CGFloat
    init(scale: CGFloat, display: CGFloat) { density = scale * display }
    // Content is sampled on the final display, not the backing texture of
    // an oversampled atlas. Physical roles share a ruler, not zoom bands.
    static let cacheStep: CGFloat = 1.4, maxMagnification: CGFloat = 1.5
    private static let fitting = CityScale.world(CityScale.humanHeightTexels / 4)
    private static let paving = CityScale.world(CityScale.humanShoulderTexels)
    var texel: CGFloat { CityScale.projectedTexel * density }
    var person: Style { style(height: CityScale.humanHeight) }
    struct Terrain: Equatable, Sendable {
        let ground: Style
        let overview: Bool
    }
    var ground: Style { style(height: Self.paving) }
    var terrain: Terrain { .init(ground: ground, overview: overview) }
    var overview: Bool { pixels(height: Self.fitting) < Self.minimum }
    var fittings: Double { opacity(height: Self.fitting) }
    private static let finePitch: CGFloat = 0.9
    var fineFX: Bool { texel >= Self.finePitch }
    var isCoarsest: Bool { rasterStride == 6 }
    func motionFloor(height: CGFloat) -> CGFloat { isCoarsest ? 0.25 / pixels(height: height) : 0 }
    var rasterStride: Int { texel < 0.125 ? 6 : texel < 0.25 ? 3 : texel < 0.45 ? 2 : 1 }
    func stride(modelScale: CGFloat) -> Int {
        let model = max(1, modelScale), face = texel * model
        let ground = face * IsoProjection.fy / IsoProjection.s
        let coarse = min(16, Int(0.36 / max(ground, 0.001)))
        let silhouette = face >= Self.finePitch ? 1 : 2
        return max(silhouette, coarse, Int((CGFloat(rasterStride) / model).rounded()))
    }
    var pitch: CGFloat { 1 / density }
    func pixels(height: CGFloat) -> CGFloat { height * IsoProjection.fz * density }
    func visible(_ projectedExtent: CGFloat) -> Bool { projectedExtent * density >= Self.minimum }
    func style(height: CGFloat, seed: Int = 0) -> Style {
        let h = pixels(height: height)
        guard h >= Self.minimum else { return .hidden }
        return h < Self.articulated + CGFloat(seed & 15) / 20 ? .mark : .full
    }
    // Each cohort enters over a small range. At the low edge an individual
    // is already fully transparent by the time its pose can be discarded.
    func opacity(height: CGFloat, seed: Int = 0) -> Double {
        let start = Self.minimum + CGFloat(seed & 15) / 42
        return Curve.ss(start, start + 0.5, pixels(height: height))
    }
    final class History {
        private var scale: CGFloat = 0
        func settle(_ proposed: CGFloat, tracking: Bool) -> CGFloat {
            if scale == 0 || !tracking || proposed > scale * 1.04 || proposed < scale * 0.96 { scale = proposed }
            return scale
        }
    }
}
final class CityVoxelFrame {
    let detail: CityDetail
    private typealias Shader = CityPixelLighting
    let cameraScale: CGFloat
    private let displayScale: CGFloat
    let sample: CityPalette.Sample, lighting: CityLighting.Sample, localIntensity: Double, mood: ClusterMood
    let policy: CityWorldPolicy, time: TimeInterval, flash: UInt8, interacting: Bool, rasterStride: Int
    let atmosphere: CityAtmosphere, peak: UInt8
    let sky: CityPixelLighting.Sky
    nonisolated static func flashLevel(_ value: Double) -> UInt8 { UInt8(clamping: Int((2 * value).rounded())) }
    let festivalLights: [String: Double]
    let directives: CityWorldDirectives
    private let poolGain: Double
    nonisolated static let floodlightHeight: CGFloat = 3.5, floodlightColor: UInt32 = 0xE3F5FF
    var viewport: CGRect?
    var worldTransform = CGAffineTransform.identity
    var occupiedHoists: [SIMD2<Int>: CityRenderer.ScaffoldLift] = [:]
    var decks: [String: CityVoxelCache.Deck] = [:]
    var pavilions: [CityRenderer.PavilionSlot: CityRenderer.VoxelPavilion] = [:]
    var pavilionRoofs: [CityRenderer.PavilionSlot: CityVoxelBuildings.RoofLayout] = [:]
    var grade: Grade { atmosphere.grade }
    init(sample: CityPalette.Sample, frame: CityFrameState, time: TimeInterval, flash: Double,
         cameraScale: CGFloat, interacting: Bool, displayScale: CGFloat = 1, preparing: Bool = false,
         outputScale: CGFloat? = nil) {
        detail = .init(scale: outputScale ?? cameraScale, display: displayScale)
        (self.cameraScale, self.displayScale, self.interacting) = (cameraScale, displayScale, interacting)
        (self.sample, self.time, self.flash) = (sample, time, Self.flashLevel(flash))
        atmosphere = frame.atmosphere
        peak = CityPixelLighting.Sky.peak(frame.atmosphere.sunPeak)
        sky = CityVoxelCache.shared.sky(time: CityPixelLighting.Sky.epoch(sample), grade: frame.atmosphere.grade, peak: peak)
        (mood, policy) = (frame.mood, frame.policy)
        (festivalLights, directives) = (frame.festivalLights, frame.directives)
        // Pools fade in continuously with darkness (W37 §9.3); rain adds a little sheen, never a switch.
        let darkness = min(1, sample.night + 0.25 * frame.atmosphere.overcast)
        poolGain = 0.66 * (Curve.ss(0.15, 0.55, darkness) + 0.10 * frame.atmosphere.grade.wet)
        lighting = sky.light
        localIntensity = Double(sky.local)
        rasterStride = detail.rasterStride
        prior = Self.latest
        if !preparing { Self.latest = queried } }
    func stride(for scale: CGFloat) -> Int { detail.stride(modelScale: scale) }
    struct LightQuery { let pivot: SIMD3<Float>, center: SIMD2<Float>, revision: UInt64
        fileprivate let sources: [CityPixelLight], indices: [Int] }
    private final class LightCells {
        // Insert one span per row. Only materialize columns that actually contain
        // a receiver, preserving emission order (including tied top-four lights).
        struct Span { let columns: ClosedRange<Int>, index: Int }
        var sources: [CityPixelLight] = [], rows: [Int: [Span]] = [:]
        var cells: [SIMD2<Int>: [Int]] = [:], revisions: [SIMD2<Int>: UInt64] = [:]
        func append(_ light: CityPixelLight, columns: ClosedRange<Int>, lines: ClosedRange<Int>) {
            let span = Span(columns: columns, index: sources.count)
            sources.append(light)
            for y in lines { rows[y, default: []].append(span) }
            // A retained plate can query stationary emitters before vehicle lights arrive.
            if !cells.isEmpty {
                for y in lines { for x in columns {
                    let key = SIMD2(x, y)
                    if cells.removeValue(forKey: key) != nil { revisions.removeValue(forKey: key) }
                } }
            }
        }
        func indices(at key: SIMD2<Int>) -> [Int]? {
            if let cached = cells[key] { return cached.isEmpty ? nil : cached }
            guard let row = rows[key.y] else { return nil }
            var found: [Int] = []
            for span in row where span.columns.contains(key.x) { found.append(span.index) }
            cells[key] = found
            return found.isEmpty ? nil : found
        }
    }
    private static let _latest = CityRasterLocal<LightCells> { LightCells() }
    private static var latest: LightCells { get { _latest.value } _modify { yield &_latest.value } }
    private static let _revision = CityRasterLocal<UInt64> { 0 }
    private static var revision: UInt64 { get { _revision.value } _modify { yield &_revision.value } }
    private let prior: LightCells, queried = LightCells()
    var hasSurfaceLights: Bool { !queried.sources.isEmpty }
    private static let density = Float(CityScale.groundTexelsPerWorldUnit)
    nonisolated static let maximumReceiverExtent: Float = 4
    private func cell(_ value: Float) -> Int { Int(floor(value / (Self.density * 8))) }
    func add(_ light: CityPixelLight, castsPool: Bool = true) {
        let p = light.position, r = light.radius, opacity = Double(light.intensity) * poolGain
        if light.intensity * Float(localIntensity) > 0.05 {
            let reach = r + Self.maximumReceiverExtent * Self.density
            let columns = cell(p.x - reach)...cell(p.x + reach), lines = cell(p.y - reach)...cell(p.y + reach)
            if CityFrameProfiler.isEnabled {
                CityFrameProfiler.work.lightSpans += lines.count
                CityFrameProfiler.work.lightCellCoverage += lines.count * columns.count
            }
            queried.append(light, columns: columns, lines: lines) }
        guard castsPool, opacity > 0.012 else { return }
        let u = CGFloat(Self.density), diameter = CGFloat(2 * r) / u
        let box = CGRect(x: CGFloat(p.x - r) / u, y: CGFloat(p.y - r) / u, width: diameter, height: diameter)
        poolRows[Self.row(box.midY), default: []].append(pools.count)
        maxPoolRadius = max(maxPoolRadius, diameter / 2)
        pools.append((light, box, opacity)) }
    func smoke(at point: CGPoint, surfaceZ: CGFloat) -> UInt8 {
        guard !directives.world.fires.isEmpty, surfaceZ < 17 else { return 0 }
        let grid = directives.world.field, p = IsoProjection.unproject(point, z: surfaceZ)
        guard let i = grid.index(CGPoint(city: p)) else { return 0 }
        var mass = Int(grid.fire[i])
        grid.neighbors(i) { mass += Int(grid.fire[$0]) / 4 }
        let height = min(1, (17 - surfaceZ) / 13)
        return UInt8((CGFloat(mass) * height / 64).rounded()) }
    func lightQuery(at point: CGPoint, surfaceZ: CGFloat, around groundCenter: CGPoint?) -> LightQuery? {
        guard hasSurfaceLights else { return nil }
        func xy(_ p: CGPoint, z: CGFloat = 0) -> SIMD2<Float> { let w = IsoProjection.unproject(p, z: z)
            return SIMD2(Float(w.x), Float(w.y)) * Self.density }
        let base = xy(point, z: surfaceZ), pivot = SIMD3(base, Float(surfaceZ) * Self.density)
        let center = groundCenter.map { xy($0) } ?? base, key = SIMD2(cell(center.x), cell(center.y))
        guard let indices = queried.indices(at: key) else { return nil }
        let revision = queried.revisions[key] ?? revise(key, indices)
        return LightQuery(pivot: pivot, center: center, revision: revision, sources: queried.sources, indices: indices) }
    private func revise(_ key: SIMD2<Int>, _ indices: [Int]) -> UInt64 { let revision: UInt64
        if let old = prior.revisions[key], prior.cells[key]!.elementsEqual(indices, by: { prior.sources[$0] == queried.sources[$1] }) { revision = old }
        else { Self.revision &+= 1; revision = Self.revision }
        queried.revisions[key] = revision
        return revision }
    func lights(_ query: LightQuery, extent: Float, zRange: ClosedRange<Float>) -> [CityPixelLight] {
        var winners = SIMD4<Int>.zero, scores = SIMD4<Float>.zero, count = 0, weakest = 0
        let power = Float(localIntensity), margin = extent * Self.density, margin2 = margin * margin
        let low = query.pivot.z + zRange.lowerBound * Self.density, high = query.pivot.z + zRange.upperBound * Self.density
        for index in query.indices {
            let s = query.sources[index], z = max(0, low - s.position.z, s.position.z - high)
            guard z < s.radius else { continue }
            let d = SIMD2(s.position.x, s.position.y) - query.center, ground = simd_length_squared(d)
            let r = ground <= margin2 ? 0 : max(0, sqrtf(ground) - margin), d2 = r * r + z * z, r2 = s.radius * s.radius
            guard d2 < r2 else { continue }
            let score = s.intensity * power * Shader.falloff(d2, 1 / r2), slot = count < 4 ? count : weakest
            guard score > 0.05, score > scores[slot] else { continue }
            if let beam = s.direction {
                let forward = -simd_dot(beam, d), offset = abs(beam.x * d.y - beam.y * d.x)
                guard forward > -margin, offset < max(0, forward + margin) * s.coneSlope + margin else { continue } }
            (scores[slot], winners[slot], count) = (score, index, max(count, slot + 1))
            if count == 4 { let xy = scores.y < scores.x ? 1 : 0, zw = scores.w < scores.z ? 3 : 2
                weakest = scores[zw] < scores[xy] ? zw : xy } }
        return (0..<count).map { query.sources[winners[$0]].offset(-query.pivot) } }
    private typealias Pool = (light: CityPixelLight, bounds: CGRect, opacity: Double)
    private typealias PoolStamp = (rect: CGRect, image: CityVoxelCache.Stamp, opacity: Double)
    private enum StampKey: Hashable {
        case plane(UInt32, Int?, Float, Int, Int, Int)
        case terrain(UUID, SIMD4<Double>, SIMD3<Float>, Float, UInt32, Int?, Float, Int, Int) }
    private static let _stamps = CityRasterLocal<CityVoxelCache.CostCache<StampKey, CityVoxelCache.Stamp>> { .init(byteLimit: 16 << 20, countLimit: 384) }
    private static var stamps: CityVoxelCache.CostCache<StampKey, CityVoxelCache.Stamp> { get { _stamps.value } _modify { yield &_stamps.value } }
    private var pools: [Pool] = [], poolRows: [Int: [Int]] = [:]
    private var maxPoolRadius: CGFloat = 0
    private static func row(_ y: CGFloat) -> Int { Int(floor(y / 32)) }
    private func stamp(_ key: StampKey, build: () -> CGImage) -> CityVoxelCache.Stamp {
        if let hit = Self.stamps.value(for: key) { return hit }
        let image = CityVoxelCache.Stamp(image: build(), anchor: .zero, stride: 1)
        Self.stamps.insert(image, for: key, cost: image.byteCost)
        return image }
    private func resolution(_ rect: CGRect, samples cap: CGFloat = 128) -> (Int, Int) {
        let pitch = max(CityPixelGrid.detail.pitch, 1 / (cameraScale * displayScale), rect.width / cap, rect.height / cap)
        func samples(_ span: CGFloat) -> Int { max(1, Int(ceil(span / pitch))) }
        return (samples(rect.width), samples(rect.height)) }
    private func planar(_ pool: Pool, _ receiver: LightReceiver) -> PoolStamp? {
        let light = pool.light, z = receiver.elevation, slab = Float(z) * Self.density
        let center = CGPoint(x: pool.bounds.midX, y: pool.bounds.midY), dz = (light.position.z - slab) / light.radius
        let section = 1 - dz * dz
        guard section > 0 else { return nil }
        let opacity = pool.opacity * Double(section * section * receiver.transmission(light, at: center, slab: slab))
        guard opacity > 0.012 else { return nil }
        let p = IsoProjection.project(center.x, center.y, z), radius = pool.bounds.width * CGFloat(sqrt(2 * section)) / 2
        let rx = radius * IsoProjection.s, ry = radius * IsoProjection.fy
        let rect = CGRect(x: p.x - rx, y: p.y - ry, width: 2 * rx, height: 2 * ry)
        guard viewport?.intersects(rect) != false else { return nil }
        // Beam pools resolve at up to 256 samples so the cone edge stays as crisp as the voxel car beside it.
        let (w, h) = resolution(rect, samples: light.beamHeading == nil ? 128 : 256), bucket = light.beamHeading == nil ? 64 : max(1, Int((sqrt(section) * 64).rounded()))
        let image = stamp(.plane(light.color, light.beamHeading, light.coneSlope, bucket, w, h)) {
            let beam = light.direction, scale = Float(bucket) / 64, filter = scale / Float(min(w, h))
            return Shader.poolImage(light.color, w, h) { x, y in
                let dx = (2 * (Float(x) + 0.5) / Float(w) - 1) * 0.70710677, dy = (2 * (Float(y) + 0.5) / Float(h) - 1) * 0.70710677
                let d = SIMD3(-(dy + dx), -(dy - dx), 0), amount = Shader.falloff(simd_length_squared(d), 1)
                return beam.map { amount * Shader.aperture($0, d * scale, 1, filter: filter, slope: light.coneSlope) } ?? amount } }
        return (rect, image, opacity) }
    private func terrain(_ pool: Pool, _ field: Shader.SurfaceField) -> PoolStamp? {
        let light = pool.light, u = CGFloat(Self.density), radius = CGFloat(light.radius) / u
        let p = IsoProjection.project(pool.bounds.midX, pool.bounds.midY, CGFloat(light.position.z) / u)
        let rx = radius * IsoProjection.s * CGFloat(2).squareRoot(), ry = radius * hypot(IsoProjection.fy * CGFloat(2).squareRoot(), IsoProjection.fz)
        let box = CGRect(x: p.x - rx, y: p.y - ry, width: 2 * rx, height: 2 * ry).intersection(field.bounds)
        guard !box.isEmpty, viewport?.intersects(box) != false else { return nil }
        let nativeCap = max(CityPixelGrid.detail.pitch, 1 / (cameraScale * displayScale)) * 128
        // Keep the stamp stationary while panning unless clipping is needed to preserve close-up detail.
        let rect = max(box.width, box.height) <= nativeCap ? box : viewport.map { box.intersection($0) } ?? box
        let (w, h) = resolution(rect), raster = SIMD4(Double(rect.minX), Double(rect.minY), Double(rect.width), Double(rect.height))
        let image = stamp(.terrain(field.id, raster, light.position, light.radius, light.color, light.beamHeading, light.coneSlope, w, h)) {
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
                return beam.map { amount * Shader.aperture($0, d, light.radius, filter: filter, slope: light.coneSlope) } ?? amount } }
        return (rect, image, pool.opacity) }
    private func illuminate(_ context: inout CityInk, _ shadows: CityLiveDraw?, plane: [PoolStamp], relief: [PoolStamp] = [], opening: Path? = nil) {
        guard !plane.isEmpty || !relief.isEmpty else { shadows?(&context); return }
        func paint(_ canvas: CityInk, mask: Bool) {
            func draw(_ stamps: [PoolStamp], inverse: Bool) {
                guard !stamps.isEmpty else { return }
                var layer = canvas
                layer.blendMode = mask ? .destinationOut : .screen
                if let opening { layer.clip(to: opening, style: FillStyle(antialiased: false), options: inverse ? .inverse : []) }
                for stamp in stamps { let power = stamp.opacity, excess = power - 0.58
                    let coverage = mask ? min(1, power * 2.8) : excess > 0 ? 0.58 + 0.30 * excess / (0.30 + excess) : power
                    layer.opacity = canvas.opacity * coverage
                    stamp.image.draw(in: layer, rect: stamp.rect) } }
            draw(plane, inverse: true)
            draw(relief, inverse: false) }
        if let shadows, sample.night > 0.25, lighting.shadowOpacity > 0 {
            context.drawLayer { layer in shadows(&layer); paint(layer, mask: true) }
        } else { shadows?(&context) }
        paint(context, mask: false) }
    func drawGround(in context: inout CityInk, footprint: CGRect, canyon: CanyonTerrain?, shadows: CityLiveDraw? = nil) {
        let receiver = LightReceiver(footprint: footprint, elevation: 0, material: .pavement)
        let relief = canyon.map { canyon in pools.compactMap { terrain($0, canyon.paint.lightTerrain) } } ?? []
        illuminate(&context, shadows, plane: pools.compactMap { planar($0, receiver) }, relief: relief, opening: canyon?.opening) }
    func drawPools(context: inout CityInk, receiver: LightReceiver, shadows: CityLiveDraw? = nil) {
        guard !pools.isEmpty else { shadows?(&context); return }
        let pad = receiver.footprint
        var result: [PoolStamp] = []
        for row in Self.row(pad.minY - maxPoolRadius)...Self.row(pad.maxY + maxPoolRadius) {
            for i in poolRows[row] ?? [] where pools[i].bounds.intersects(pad) {
                if let stamp = planar(pools[i], receiver) { result.append(stamp) } } }
        illuminate(&context, shadows, plane: result) } }

extension CityRenderer {
    func gatherHospitalLights(into field: CityVoxelFrame, site: CityHospitalSite, depth: Double, overload: Double,
                              density: Double, groundZ: CGFloat = 0, visible: CGRect) {
        let night = field.sample.night, time = field.time, z = Float(groundZ), still = reduceMotion
        let zOffset = SIMD3<Float>(0, 0, z), reach = visible.cityInset(-72)
        if reach.contains(site.buildingCenter.cityProjection) {
            field.add(CityMedicalLights.lantern(at: site.lantern + zOffset, night: night, overload: overload, time: time, reduceMotion: still))
            field.add(CityMedicalLights.canopy(at: site.canopyLight + zOffset, night: night))
        }
        guard night > 0, density > 0 else { return }
        let masts = (1 + 2 * depth) * Curve.ss(0, 1, density)
        for i in 0..<Int(masts.rounded(.up)) {
            let p = site.mast(i)
            if reach.contains(p.cityProjection) {
                field.add(CityMedicalLights.floodlight(at: p, toward: site.lawn.cityCenter, groundZ: z,
                                                      level: min(1, masts - Double(i)), night: night))
            }
        }
        guard overload > 1 else { return }
        for i in 0..<Int((density / 4).rounded(.up)) {
            let p = site.cell(i * 4)
            guard reach.contains(p.cityProjection) else { continue }
            CityMedicalLights.forEachTriageStrobe(at: SIMD3(Float(p.x), Float(p.y), z + 2), level: min(1, density / 4 - Double(i)),
                                                 overload: overload, time: time, night: night, reduceMotion: still) { field.add($0) }
        }
    }
    func gatherLights(into field: CityVoxelFrame, plan: CityRenderPlan, frame: CityFrameState, date: Date, stationary: Bool? = nil) {
        let visible = plan.visibleRect.cityInset(-55), chasm = staticPaths.canyon?.bay
        if stationary != false { gatherStationaryLights(into: field, plan: plan, chasm: chasm, visible: visible, date: date) }
        guard stationary != true else { return }
        gatherCivicLights(into: field, plan: plan)
        let world = field.directives.world, vehicleClock = Motion.date(frame.beat)
        for (site, h) in zip(staticPaths.hospitalSites, world.medicine.hospitals) {
            gatherHospitalLights(into: field, site: site, depth: h.triageDepth, overload: h.omega, density: h.tents, visible: visible)
        }
        gatherDistrictLights(into: field, plan: plan, visible: visible)
        func carLights(_ car: CityVehicle) {
            guard visible.contains(IsoProjection.project(car.x, car.y, car.surfaceZ)), car.roadDetail(field.detail) == .full else { return }
            let lights = car.queueLights(night: field.policy.headlightLamp > 0, at: vehicleClock, still: reduceMotion)
            CityVoxelVehicles.forEachLight(for: car, headlightsOn: lights.headlights, hazardOn: lights.hazards, lamp: Float(field.policy.headlightLamp)) {
                field.add(.world($0, $1, $2, $3, beam: $4)) }
        }
        for i in world.field.barrierTowers.keys where world.field.sealed[i] > 0 {
            let p = world.field.center(i), z = world.field.barrierZ(i) + CityVoxelFrame.floodlightHeight
            if visible.contains(IsoProjection.project(p.x, p.y, z)) {
                field.add(.world(SIMD3(Float(p.x), Float(p.y), Float(z)), CityVoxelFrame.floodlightColor, 7, 2.2)) } }
        gatherTransientLights(into: field, visible: plan.visibleRect)
        if let mil = world.crews.first(where: { $0.role == .military && $0.air != nil }) {
            for event in world.motion.events.reversed() where event.body == mil.body.id && (event.kind == .rifle || event.kind == .miss) {
                let age = (Double(world.step - event.step) + world.alpha) * WorldClock.dt
                if age < 0.15 { field.add(.world(event.from, 0xFFD05A, 2.4, Float(1.6 * exp(-age / 0.04)))) }
                break
            }
        }
        if let pads = world.field.routes?.pads {
            for p in pads where visible.contains(IsoProjection.project(p.x, p.y)) {
                field.add(.world(.init(Float(p.x), Float(p.y), 0.1), 0x7CFF9E, 3.2, 0.6))
            }
        }
        for agent in frame.agents where visible.contains(IsoProjection.project(agent.x, agent.y, agent.z)) {
            CityVoxelActors.forEachLight(for: agent, field: field, reduceMotion: reduceMotion) { field.add(.world($0, $1, $2, $3)) } }
        for car in frame.vehicles.queue { carLights(car) }
        for cars in frame.vehicles.commuteByPlotID.values {
            for car in cars where chasm?.contains(car.worldPosition) != true { carLights(car) } }
        visitCamps(in: visible) { i, camp in
            if let light = campState(i, camp, frame, date).light { field.add(light) } }
        if let light = CityVoxelVehicles.ferryLantern(for: frame.vehicles.ferry, night: field.sample.night) {
            let p = light.position, u = CityScale.groundTexelsPerWorldUnit
            let lantern = IsoProjection.project(CGFloat(p.x) / u, CGFloat(p.y) / u, CGFloat(p.z) / u)
            if visible.contains(lantern), !staticPaths.bridgeTop.contains(lantern) { field.add(light) } }
        for car in frame.vehicles.ambient where !isCivicRoadPoint((car.x, car.y), chasm: chasm) { carLights(car) }
        let kaiju = frame.kaiju, ufo = frame.ufo
        if visible.insetBy(dx: -50, dy: -75).contains(IsoProjection.project(kaiju.x, kaiju.y)) { gatherKaijuLights(into: field, pose: kaiju) }
        if visible.contains(IsoProjection.project(ufo.x, ufo.y)) {
            field.add(ufo.groundLight, castsPool: false)
            let phase = CityVoxelAerial.ufoFrame(at: frame.beat, reduceMotion: reduceMotion)
            field.add(CityVoxelAerial.ufoBeaconLight(for: ufo, frame: phase)) }
        gatherLeisureLights(into: field, visible: visible, plan: plan)
        gatherShoreLights(into: field, visible: visible)
        gatherFantasyLights(into: field, frame: frame.fantasy, visible: visible) }
    private func gatherTransientLights(into field: CityVoxelFrame, visible: CGRect) { var budget = 8
        func lamp(_ p: CGPoint, _ z: CGFloat, _ color: UInt32, _ radius: Float, _ power: Float) {
            let reach = CGFloat(radius) * IsoProjection.s * CGFloat(2).squareRoot()
            guard budget > 0, power > 0.075, visible.cityInset(-reach).contains(IsoProjection.project(p.x, p.y, z)) else { return }
            field.add(.world(SIMD3(Float(p.x), Float(p.y), Float(z)), color, radius, power))
            budget -= 1 }
        for fire in field.directives.world.fires {
            // Per-tick fire churn must not re-key every nearby shaded stamp at 4 Hz.
            let radius = 7 + 2 * (min(6, Float(fire.mass)) / 2).rounded(.up), level = (Float(fire.intensity) * 4).rounded(.up) / 4
            lamp(fire.point, fire.z + 1.1, 0xFF822F, radius, 1.55 * level)
            if budget == 0 { return } }
        let fantasy = field.directives.fantasy, kaiju = fantasy.kaiju
        if let p = kaiju.target { lamp(p, kaiju.targetZ + 1.7, 0x5CDFFF, 19, Float(0.62 * kaiju.charge + 1.34 * Double(kaiju.skyBeam))) }
        if let king = fantasy.yellowKing {
            let p = king.court.center.cityShift(.init(dx: 1, dy: 1), 1.8)
            lamp(p, king.floor(at: p) + 1.6, 0xFFD16C, 5.2, Float(1.18 * king.intensity)) }
        for meteor in fantasy.meteors {
            if let fall = meteor.fall {
                let head = CityWorldDirector.meteorPosition(site: meteor.site, fall: fall)
                lamp(CGPoint(x: head.x, y: head.y), meteor.z + head.z, 0xFFB663, 14, Float(0.97 + 0.68 * fall))
            } else if meteor.impact != nil {
                let fade = Curve.unit(1 - Float(meteor.elapsed - CityWorldDirector.meteorFallDuration) / 2.4)
                lamp(meteor.site, meteor.z + 1, 0xFFCB85, 20, 1.8 * fade * fade) }
            if budget == 0 { break } } }
    private func gatherStationaryLights(into field: CityVoxelFrame, plan: CityRenderPlan, chasm: CityBay?, visible: CGRect, date: Date) {
        let detail = field.detail, stride = detail.overview ? 2 : 1
        for i in staticPaths.lampIndex.indices(intersecting: visible) where i % stride == 0 {
            let lamp = scape.lamps[i], p = CGPoint(x: lamp.0, y: lamp.1)
            guard !isCivicRoadPoint(lamp, chasm: chasm) else { continue }
            if let source = lampFixture(at: p)?.source() { field.add(source) } }
        let destruction = field.directives.world
        if !detail.overview, !reduceMotion {
            for arc in destruction.fixtures.arcs {
                let entry = destruction.fixtures.entries[arc.fixture]
                guard visible.contains(entry.point.cityProjection), let lamp = lampFixture(at: entry.point, baseZ: Float(entry.z)) else { continue }
                field.add(.world(lamp.head, 0xCFE8FF, 2.5, 1.2 * Float(1 - destruction.alpha))) } }
        if !destruction.fires.isEmpty {
            for plot in plan.lightPlots {
                for spec in plot.buildings {
                    let p = voxelPavilion(plot, spec, field.sample)
                    let glow = Float(p.activity.embers) / 255
                    guard glow > 0 else { continue }
                    let center = spec.footprint(at: plot.footprint.origin).cityCenter
                    let z = Float(CityScale.world(p.height)) * (0.25 + 0.75 * Curve.ss(-0.2, 0.15, p.activity.integrity))
                    field.add(.world(.init(Float(center.x), Float(center.y), z * 0.45), 0xFF8A3D, 3.6, 1.6 * glow)) } } }
        if field.policy.headlightLamp > 0, !detail.overview { let control = scape.trafficControl
            for post in staticPaths.placement.trafficSignals { let head = post.headPoint
                guard visible.contains(IsoProjection.project(head.x, head.y)),
                      roadCondition?.permitsProp(post.footprint, attachedTo: control.approaches[post.approach].stopLine) != false,
                      !isCivicRoadPoint((post.position.x, post.position.y), chasm: chasm) else { continue }
                let aspect = control.aspect(forApproach: post.approach, at: date)
                field.add(.world(SIMD3(Float(head.x), Float(head.y), CityVoxelProps.signalLightHeight), CityVoxelProps.signalColor(aspect), 2.6, 1.25 * Float(field.policy.headlightLamp))) } }
        let night = field.sample.night, workLamps = field.policy.scaffoldWorkLampsOn
        if night > 0 || workLamps {
            let density = Float(CityScale.groundTexelsPerWorldUnit)
            for plot in plan.lightPlots {
                let thermal = field.directives.world.plots[plot.id]?.thermal ?? 0
                if night > 0, thermal >= 0.55 {
                    let z = plot.isCivic ? sitePose(for: plot).deckZ : CityScale.plotSlabHeight
                    let p = plot.footprint.cityCenter
                    if let light = CityWeatherFX.warmGlow(thermal: thermal, night: night, at: .init(x: p.x, y: p.y, z: z + 1.8)) { field.add(light) }
                }
                guard night > 0.02 || workLamps, !plot.isCivic, !power.brownout(plot.id), vacantLot(for: plot) == nil else { continue }
                for building in visiblePavilions(for: plot) {
                    if detail.ground == .full {
                        let box = CityVoxelBuildings.worldBounds(plot: plot, building: building).projectedBounds
                        guard CityRenderPlan.lightBounds(for: box).intersects(plan.visibleRect) else { continue } }
                    let lights = voxelBuildingLights(for: plot, building: building, sample: field.sample)
                    guard !lights.isEmpty else { continue }
                    let p = CityVoxelBuildings.origin(plot: plot, building: building), base = SIMD3(Float(p.x), Float(p.y), 0) * density
                    for light in lights { field.add(light.offset(base)) } } } }
        gatherFestivalLights(into: field, plan: plan) } }

final class CitySurfaceShadows {
    private var ground: [CityLiveDraw] = [], surfaces: [String: [CityLiveDraw]] = [:]
    nonisolated init() {}
    func add(on id: String? = nil, _ draw: @escaping CityLiveDraw) {
        if let id { surfaces[id, default: []].append(draw) } else { ground.append(draw) } }
    func drawGround(in context: inout CityInk) { for draw in ground { draw(&context) } }
    func drawSurface(_ id: String, in context: inout CityInk) { for draw in surfaces[id] ?? [] { draw(&context) } } }

extension CityRenderer {
    func shadowPainter(_ lighting: CityLighting.Sample) -> Self { var renderer = self
        renderer.shadowLighting = lighting
        return renderer }
    func receiver(x: CGFloat, y: CGFloat, z: CGFloat, plan: CityRenderPlan) -> String? { receivingPlot(x: x, y: y, z: z, plan: plan)?.id }
    func receivingPlot(x: CGFloat, y: CGFloat, z: CGFloat, plan: CityRenderPlan) -> CityPlot? {
        guard z >= CityScale.plotSlabHeight else { return nil }
        return plan.visiblePlots.first { !$0.isCivic && x >= $0.x && x < $0.x + $0.w && y >= $0.y && y < $0.y + $0.d } }
    func groundReceiver(_ context: CityInk, chasm: CityBay?) -> CityInk { var canvas = context
        let hardEdge = FillStyle(antialiased: false)
        canvas.clip(to: staticPaths.groundCG.cg, style: hardEdge)
        if chasm != nil, let canyon = staticPaths.canyon { canvas.clip(to: canyon.openingNormCG.cg, style: FillStyle(eoFill: true, antialiased: false), options: .inverse) }
        return canvas }
    nonisolated static func pavementCastAnchor(_ p: CGPoint, height: CGFloat, geometry: CityLighting.GeometryKey) -> CGPoint {
        let dx = CGFloat(geometry.shadowXQuarterUnits) * height / 40, dy = CGFloat(geometry.shadowYQuarterUnits) * height / 40
        return CGPoint(x: p.x + (dx - dy) * IsoProjection.s, y: p.y + (dx + dy) * IsoProjection.fy) }
    static let shadowInk = Color(red: 16 / 255, green: 17 / 255, blue: 38 / 255) }
// One-line doors for CityEngineFeed: every lamp gathered so far, and how strongly lamps pool on flat ground.
extension CityVoxelFrame { var engineLamps: [CityPixelLight] { queried.sources }; var enginePools: Double { poolGain } }
