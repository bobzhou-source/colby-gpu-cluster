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
    struct Sample: Equatable, Sendable {
        let orbit: SIMD3<Float>, ambientIntensity, directionalIntensity, localLightIntensity: Double
        let altitude: Double, shadowOffset: CGSize, shadowOpacity: Double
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
                      altitude: altitude, shadowOffset: CGSize(width: -x * length, height: -y * length),
                      shadowOpacity: cast * transmission) } }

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
        let head: SIMD3<Float>, direction: SIMD2<Float>, integrity: Float, level: Double, abyssal: Bool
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

private func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> { a + (b - a) * t }

enum CityRGBABitmap {
    static let format = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue).union(.byteOrder32Little)

}
enum CityPixelLighting {
    private static let wetEdge = SIMD3<Float>(139, 204, 246)
    /// Headlamp cone: ~28° half-angle with a soft bell across it, so paired lamps fan out and overlap on the road.
    fileprivate static let coneSlope: Float = 0.53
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
        let palette: CityPalette.Sample, orbit, ink, edge, directTint: SIMD3<Float>, ambient, directional: Double, local: Float
        let ramps: [(scale: SIMD3<Float>, lift: SIMD3<Float>)]
        init(epoch: Int, grade: Grade, peak: UInt8) {
            let sample = CityPalette.sample(t: Double(epoch) / Double(Self.ticks))
            self.grade = grade
            light = CityLighting.sample(palette: sample, grade: grade, sunPeak: Double(peak) / 16)
            let night = powf(Float(sample.night), 1.18)
            let o = Float(grade.overcast), snow = Float(grade.snow)
            (palette, orbit) = (sample, light.orbit)
            (ambient, directional, local) = (light.ambientIntensity, light.directionalIntensity, Float(localIntensity(light, grade: grade)))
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
}

final class CityVoxelCache {
    private static let _shared = CityRasterLocal<CityVoxelCache> { CityVoxelCache() }
    static var shared: CityVoxelCache { _shared.value }
    private var lastSky: (time: Int, grade: Grade, peak: UInt8, value: CityPixelLighting.Sky)?
    func sky(time: Int, grade: Grade, peak: UInt8) -> CityPixelLighting.Sky {
        if let lastSky, lastSky.time == time, lastSky.grade == grade, lastSky.peak == peak { return lastSky.value }
        let value = CityPixelLighting.Sky(epoch: time, grade: grade, peak: peak)
        lastSky = (time, grade, peak, value)
        return value
    }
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
        mutating func value(for key: Key) -> Value? {
            guard let i = indices[key] else { misses += 1; return nil }
            touch(i)
            return slots[i]!.value }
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
    var isCoarsest: Bool { rasterStride == 6 }
    var rasterStride: Int { texel < 0.125 ? 6 : texel < 0.25 ? 3 : texel < 0.45 ? 2 : 1 }
    func pixels(height: CGFloat) -> CGFloat { height * IsoProjection.fz * density }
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
}
final class CityVoxelFrame {
    let detail: CityDetail
    let sample: CityPalette.Sample, lighting: CityLighting.Sample, localIntensity: Double, mood: ClusterMood
    let policy: CityWorldPolicy, time: TimeInterval, flash: UInt8, rasterStride: Int
    let atmosphere: CityAtmosphere, peak: UInt8
    let sky: CityPixelLighting.Sky
    nonisolated static func flashLevel(_ value: Double) -> UInt8 { UInt8(clamping: Int((2 * value).rounded())) }
    let festivalLights: [String: Double]
    let directives: CityWorldDirectives
    let poolGain: Double
    nonisolated static let floodlightHeight: CGFloat = 3.5, floodlightColor: UInt32 = 0xE3F5FF
    var pavilions: [CityRenderer.PavilionSlot: CityRenderer.VoxelPavilion] = [:]
    var pavilionRoofs: [CityRenderer.PavilionSlot: CityVoxelBuildings.RoofLayout] = [:]
    init(sample: CityPalette.Sample, frame: CityFrameState, time: TimeInterval, flash: Double,
         cameraScale: CGFloat, displayScale: CGFloat = 1,
         outputScale: CGFloat? = nil) {
        detail = .init(scale: outputScale ?? cameraScale, display: displayScale)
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
        rasterStride = detail.rasterStride }
    nonisolated static let maximumReceiverExtent: Float = 4
    private(set) var lamps: [CityPixelLight] = []
    func add(_ light: CityPixelLight) { if light.intensity * Float(localIntensity) > 0.05 { lamps.append(light) } } }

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
            field.add(ufo.groundLight)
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

