import AVFoundation
import CoreGraphics
import CryptoKit
import SwiftUI
import Synchronization

struct RGB: Equatable, Sendable {
    let r, g, b: Double
    static func mix(_ a: RGB, _ b: RGB, _ t: Double) -> RGB { RGB(r: a.r + (b.r - a.r) * t, g: a.g + (b.g - a.g) * t, b: a.b + (b.b - a.b) * t) }
    var color: Color { Color(red: unit(r / 255), green: unit(g / 255), blue: unit(b / 255)) } }

struct CityPaletteFrame: Equatable, Sendable { let key: Int, sample: CityPalette.Sample }

/// W38 quantized weather render key (§3.3): the only way cached renderers see weather.
struct Grade: Hashable, Sendable {
    let bits: UInt16
    // The weather field's overall foliage level alone cannot distinguish fall from dormancy.
    private var season = SIMD3<UInt8>.zero
    static let clear = Grade(o: 0, w: 0, s: 0, k: 0, d: 0, f: 0)
    static let levels: [UInt16] = [12, 4, 4, 4, 4, 4], shifts: [UInt16] = [0, 4, 6, 8, 10, 12]
    init(bits: UInt16) { self.bits = bits }
    init(o: Int, w: Int, s: Int, k: Int, d: Int, f: Int) {
        var b: UInt16 = 0
        for (n, v) in [o, w, s, k, d, f].enumerated() { b |= UInt16(min(max(v, 0), Int(Self.levels[n]) - 1)) << Self.shifts[n] }
        bits = b }
    func level(_ n: Int) -> Int { Int((bits >> Self.shifts[n]) & (n == 0 ? 15 : 3)) }
    var overcast: Double { Double(level(0)) / 11 }
    var wet: Double { Double(level(1)) / 3 }
    var snow: Double { Double(level(2)) / 3 }
    var chill: Double { Double(level(3)) / 3 }
    var dread: Double { Double(level(4)) / 3 }
    var foliage: Double { Double(level(5)) / 3 }
    /// The plate also paints snow on elevated vegetation outside the flat snow raster.
    var plate: Grade {
        // Chill changes all reflective materials; only the dread rim is absent on a flat receiver.
        var result = Grade(bits: bits & 0x33FF)
        result.season = season
        return result
    }
    var vegetationTint: CityPalette.Vegetation { .init(season) }
    func vegetation(_ color: RGB, top: Bool = false) -> RGB {
        let base = vegetationTint.tint(SIMD3(Float(color.r), Float(color.g), Float(color.b)))
        let pigment = RGB(r: Double(base.x), g: Double(base.y), b: Double(base.z))
        return top ? .mix(pigment, CityPalette.snowAlbedo, snow) : pigment
    }
    /// Schmitt-quantized commit toward raw [0,1] inputs: a field moves only once its value clears the level by ±0.65 step.
    func approach(_ o: Double, _ w: Double, _ s: Double, _ k: Double, _ d: Double, _ f: Double, dayOfYear: Double) -> Grade {
        func step(_ n: Int, _ x: Double) -> UInt16 {
            let v = min(max(x, 0), 1) * Double(Self.levels[n] - 1), cur = level(n)
            return UInt16(abs(v - Double(cur)) > 0.65 ? Int(v.rounded()) : cur) << Self.shifts[n] }
        var result = Grade(bits: step(0, o) | step(1, w) | step(2, s) | step(3, k) | step(4, d) | step(5, f))
        let leaves = CityPalette.foliage(dayOfYear: dayOfYear)
        func bucket(_ value: Double) -> UInt8 { UInt8((value * 15).rounded()) }
        result.season = SIMD3(bucket(leaves.autumn), bucket(leaves.dormant), bucket(CityPalette.blossom(dayOfYear: dayOfYear)))
        return result
    }
}

/// W38 one climate/atmosphere value driving every weather-facing system (§5.1).
struct CityAtmosphere: Equatable, Sendable {
    var dayOfYear = CityPalette.midsummer, sunPeak = 1.0, tempC = 22.0, coldness = 0.0, overcast = 0.0, cloud = 0.12, storm = 0.0
    var precip = 0.0, ash = 0.0, wetness = 0.0, snowCover = 0.0, dread = 0.0, strikeRate = 0.0, autumn = 0.0, dormant = 0.0
    var wind = SIMD2<Double>(0.6, 0.25), grade = Grade.clear
    var liquid: Double { precip * (1 - coldness) }
    var frozen: Double { precip * coldness }
    var chill: Double { Curve.ss(5, -10, tempC) }
    var huddle: Double { max(Curve.ss(6, -8, tempC), Curve.ss(0.05, 0.5, frozen)) }
    static let june = CityAtmosphere()
    static func precipitation(storm: Double) -> Double { Curve.ss(0.35, 0.9, storm) + 0.25 * phi(max(0, storm - 0.9)) }
    static func cloud(storm: Double) -> Double { 0.12 + 0.88 * (1 - exp(-2.2 * storm)) }
    static func coldness(tempC: Double) -> Double { 1 - Curve.ss(-2, 3, tempC) }
    static func phi(_ x: Double) -> Double { x / (1 + x) }
    /// Narration/fixture tier → equivalent storm scalar (inverse of the 0.25/0.5/0.75 label boundaries).
    static func storm(tier: WeatherTier) -> Double { [0, 0.42, 0.7, 1.2][tier.rawValue] }
    /// Storm veil α (§3.6) and the blizzard whiteout α.
    var veil: Double { 0.07 * Curve.ss(0.3, 0.9, overcast) * (1 - 0.5 * coldness) }
    var whiteout: Double { 0.22 * (1 - exp(-max(0, frozen - 0.6))) }
    /// Strike rate λ (s⁻¹): storm strikes plus abyss lightning; thundersnow ×0.4.
    static func strikeRate(storm: Double, coldness: Double, dread: Double) -> Double {
        0.1 * phi(max(0, storm - 0.8) / 0.4) * (1 - 0.6 * coldness) + dread * (1 + 3 * dread) / 13.7 } }

struct PrecipBatch {
    static let inks = [0xC3D9E9, 0xA9C9E0, 0x93B2C7, 0xD3E0E8, 0xF4F7FB, 0x2A2630, 0xFF8A3D]
    static let alpha = [0.76, 0.62, 0.50, 0.75, 0.96, 0.80, 0.95]
    static let bands = 4
    var bins = Array(repeating: Path(), count: inks.count * bands)
    mutating func clear() { for i in bins.indices where !bins[i].isEmpty { bins[i] = Path() } }
}
enum PrecipKernel {
    // The pool is immutable: age, wind travel and impact are analytic. No
    // mutable drop array is rebuilt or advanced when the camera moves.
    static let column = CityRenderer.maxBuildingWorldHeight + 10, side = 128, maxParticles = side * side
    private static let seeds: [SIMD4<Double>] = (0..<maxParticles).map { j in
        var rng = SplitMix64(state: 0x5EED ^ UInt64(j))
        func unit() -> Double { Double(rng.next() >> 11) * 0x1p-53 }
        return SIMD4(unit(), unit(), unit(), unit()) }
    static func drift(h: Double, t: Double, wind: SIMD2<Double>, carry: Double, sway: Double) -> SIMD2<Double> {
        let f = 0.35 + 0.45 * h, s = sway * sin(2 * .pi * (f * t + h))
        return wind * (carry * t) + SIMD2(s, -0.5 * s) }
    // One representative per dyadic world cell. Refinement adds three
    // siblings without moving the parent's particle or changing its phase.
    private static func index(_ x: Int, _ y: Int, _ step: Int) -> (Int, Int) {
        var i = x, j = y, k = step
        while k > 1 {
            let h = CityWeatherFX.hash(i, j) &* 0x45D9F3B
            k >>= 1
            i += ((h >> 15) & 1) * k
            j += ((h >> 22) & 1) * k
        }
        return (i, j)
    }
    private static func visible(_ p: CGPoint, z: CGFloat, top: CGFloat, motion: Locomotion, canopy: CityWorldBox?) -> Bool {
        // Travel toward the eye along the isometric projection's null axis.
        let slope = 2 * IsoProjection.fy / IsoProjection.fz, length = (top - z) / slope
        func blocks(_ b: CityWorldBox) -> Bool {
            let enter = max(0, b.minX - p.x, b.minY - p.y, (b.minZ - z) / slope)
            return enter < min(b.maxX - p.x, b.maxY - p.y, (b.maxZ - z) / slope)
        }
        if let canopy, blocks(canopy) { return false }
        if z < CityBridge.deckCrownZ, blocks(CityBridge.deck.cityBox(0, CityBridge.deckCrownZ)) {
            let t = max(0, CityBridge.deck.minX - p.x, CityBridge.deck.minY - p.y)
            if CityBridge.shared.surfaceZ(alongY: p.y + t) > z + slope * t { return false }
        }
        var clear = true
        motion.nearby(CGRect(x: p.x, y: p.y, width: length, height: length)) { _, box in
            if clear && blocks(box) { clear = false }
        }
        return clear
    }
    static func morph(_ seed: Double, _ coldness: Double) -> Double {
        Curve.ss(0.6 * seed - 0.05, 0.6 * seed + 0.35, coldness) }
    static func emit(time: TimeInterval, atmosphere a: CityAtmosphere, window: CGRect, field: WorldField,
                     world: WorldSnapshot?, terrain: CityTerrainField?, viewport: CGRect?, detail: CityDetail? = nil,
                     _ emit: (CGPoint, CGFloat, CGFloat, Double, Bool, Bool, Double, Double, Bool) -> Void) {
        let density = 1.6 * a.precip + 0.5 * a.ash
        guard density > 0, !window.isNull, !window.isEmpty, window.width.isFinite, window.height.isFinite else { return }
        let ashShare = 0.5 * a.ash / density, canopy = field.routes?.canopy.box
        let drift = a.wind * (0.18 + 0.2 * a.coldness)
        let span = window.insetBy(dx: column * abs(drift.x) * -1 - 1, dy: column * abs(drift.y) * -1 - 1)
        let pitch = max(1, max(span.width, span.height) / Double(side - 1))
        let step = 1 << Int(ceil(log2(pitch))), spacing = Double(step)
        let x0 = Int(floor(span.minX / spacing)), x1 = Int(ceil(span.maxX / spacing))
        let y0 = Int(floor(span.minY / spacing)), y1 = Int(ceil(span.maxY / spacing))
        let depth = column - CanyonTerrain.waterZ
        for row in y0..<y1 { for col in x0..<x1 {
            let (x, y) = index(col * step, row * step, step)
            let hash = CityWeatherFX.hash(x, y) &* 0x45D9F3B
            let seed = seeds[(hash ^ (hash >> 16)) & (maxParticles - 1)]
            guard Double((hash >> 23) & 1023) < 1024 * density else { continue }
            let h = seed.w, ash = h >= 1 - ashShare
            let snow = morph(seed.y, a.coldness), speed = ash ? 0.7 : 9 - 7.9 * snow
            // A heat plume can change the local phase, but not the seed's
            // terminal velocity. Use the larger possible impact silhouette.
            if let detail, !detail.visible(4 * CityWeatherFX.fxTexel),
               ash || !detail.visible(speed * 0.065 * IsoProjection.fz) { continue }
            let sway = (ash ? 0.20 : 0.35 * snow) * sin(2 * .pi * ((0.35 + 0.45 * h) * time + h))
            var z = column - depth * Motion.cycle(seed.z + speed * time / depth, period: 1)
            let anchor = SIMD2(Double(x) + seed.x + sway, Double(y) + seed.y - 0.5 * sway)
            var xy = anchor - drift * z
            var p = CGPoint(x: xy.x, y: xy.y)
            let cell = field.index(p)
            let fire = ash ? cell.map { field.fire[$0] } ?? 0 : 0
            let ember = ash && h > 0.985 - 0.05 * Double(Curve.phi(LogByte.decode(fire)))
            if ember && fire > 0 {
                z = column - depth * Motion.cycle(seed.z - 0.4 * time / depth, period: 1)
                xy = anchor - drift * z
                p = CGPoint(x: xy.x, y: xy.y)
            }
            if let viewport, !viewport.contains(IsoProjection.project(p.x, p.y, z)) { continue }
            if let terrain, !terrain.bounds.contains(p) { continue }
            var floor: CGFloat
            if let world {
                let support = world.motion.support(.init(Float(p.x), Float(p.y), .infinity), field)
                floor = CGFloat(support.z)
                if let terrain, support.surface == .air || support.surface == .ground && support.box != -2 && floor == 0 {
                    floor = terrain.elevation(p.x, p.y)
                }
                if let canopy, canopy.footprint.contains(p) { floor = max(floor, canopy.maxZ) }
                if z < floor {
                    guard !ash, snow < 0.75, floor - z <= speed * 0.14 else { continue }
                    let contact = anchor - drift * floor
                    p = CGPoint(x: contact.x, y: contact.y)
                }
                guard visible(p, z: max(z, floor) + 0.0001, top: column, motion: world.motion, canopy: canopy) else { continue }
            } else {
                floor = field.roofHeight(p.x, p.y)
                guard z >= floor else { continue }
            }
            let heat = z - floor < 6 ? cell.map { Double(field.columnHeat($0)) } ?? 0 : 0
            let local = heat == 0 ? snow : morph(seed.y, CityAtmosphere.coldness(tempC: a.tempC + 16 * heat * Curve.ss(6, 0, z - floor)))
            emit(p, z, floor, local, ash, ember, h, speed, floor == CityWaterline.surfaceZ || floor == CanyonTerrain.waterZ)
        } }
    }
}
enum CityPalette {
    struct Sample: Equatable, Sendable {
        let t: Double, skyTop, skyHorizon: RGB
        let tintAmount, night, dayAmount, sunProgress, sunOpacity: Double
        var moonOpacity: Double { 1 - sunOpacity } }
    @TaskLocal static var pinnedDayFraction: Double?
    /// USNO low-precision sun from UTC: sunrise 0.25, noon 0.5, sunset 0.75, independent of the Mac's zone and DST.
    static func solarDayFraction(_ date: Date, latitude: Double = 44.563, longitude: Double = -69.662) -> Double { solarGeometry(date, latitude: latitude, longitude: longitude).t }
    /// W38 season pin; pinned fixtures and demo mode default to June 21 (doy 172) so W37 lighting is reproduced exactly.
    @TaskLocal static var pinnedDayOfYear: Double?
    static let midsummer = 172.0, latitude = 44.563
    /// One ecliptic/declination computation shared by the day clock and the season (W38 §3.1).
    static func solarGeometry(_ date: Date, latitude: Double = 44.563, longitude: Double = -69.662) -> (t: Double, dayOfYear: Double, dec: Double) {
        let rad = Double.pi / 180, days = date.timeIntervalSince1970 / 86_400, d = days - 10_957.5, g = (357.529 + 0.98560028 * d) * rad, q = 280.459 + 0.98564736 * d
        let ecliptic = (q + 1.915 * sin(g) + 0.020 * sin(2 * g)) * rad, obliquity = (23.439 - 3.6e-7 * d) * rad, dec = asin(sin(obliquity) * sin(ecliptic)), phi = latitude * rad, h0 = -0.833 * rad
        let eqt = remainder(q - atan2(cos(obliquity) * sin(ecliptic), cos(ecliptic)) / rad, 360), hour = Motion.cycle(days + (longitude + eqt) / 360, period: 1) * 2 * .pi - .pi
        let arc = acos(min(1, max(-1, (sin(h0) - sin(phi) * sin(dec)) / (cos(phi) * cos(dec))))), alt = asin(sin(phi) * sin(dec) + cos(phi) * cos(dec) * cos(hour))
        let doy = Motion.cycle(d + 0.5, period: 365.2422)
        if abs(hour) <= arc { return (0.5 + 0.25 * hour / arc, doy, dec / rad) }
        let deep = max((abs(hour) - arc) / (.pi - arc), (acos(min(1, max(-1, sin(alt - h0) / cos(phi)))) - .pi / 2) / (.pi / 2))
        return (hour > 0 ? 0.75 + 0.25 * deep : 0.25 - 0.25 * deep, doy, dec / rad) }
    static func dayOfYear(date: Date, demo: Bool) -> Double { pinnedDayOfYear ?? (demo || pinnedDayFraction != nil ? midsummer : solarGeometry(date).dayOfYear) }
    static func declination(dayOfYear doy: Double) -> Double { asin(sin(23.44 * .pi / 180) * sin(2 * .pi * (doy - 80) / 365.2422)) * 180 / .pi }
    /// Real noon sun height relative to the solstice: exactly 1 on doy 172, 0.403 on Dec 17.
    static func sunPeak(dayOfYear doy: Double) -> Double {
        func noon(_ d: Double) -> Double { sin((90 - abs(latitude - declination(dayOfYear: d))) * .pi / 180) }
        return noon(doy) / noon(midsummer) }
    /// Waterville air temperature (°C): seasonal normal plus a C¹ diurnal swing flattened by cloud.
    static func climate(dayOfYear doy: Double, t: Double, overcast: Double) -> Double {
        let c = cos(2 * .pi * (doy - 20) / 365.2422), mean = 6.5 - 14.5 * c, amplitude = 5.75 - 0.75 * c
        let u = t < 0.25 ? t + 1 : t
        let shape = u <= 0.62 ? -cos(.pi * (u - 0.25) / 0.37) : cos(.pi * (u - 0.62) / 0.63)
        return mean + amplitude * shape * (1 - 0.5 * overcast) }
    /// Seasonal ground snowpack floor `S_clim` (cm).
    static func snowFloor(dayOfYear doy: Double) -> Double {
        let d = doy >= 182 ? doy - 365.24 : doy
        return 34 * Curve.ss(-40, 20, d) * (1 - Curve.ss(60, 105, d)) }
    static func foliage(dayOfYear doy: Double) -> (autumn: Double, dormant: Double) {
        return (Curve.ss(255, 290, doy) * (1 - Curve.ss(300, 320, doy)),
                1 - Curve.ss(105, 140, doy) + Curve.ss(305, 335, doy)) }
    static func blossom(dayOfYear doy: Double) -> Double { Curve.ss(115, 130, doy) * (1 - Curve.ss(155, 170, doy)) }
    static let snowAlbedo = cityRGB(0xEEF4FD)
    /// Apply the same pigment transform to plate inks and voxel style runs, before lighting.
    /// Keep the original value contrast in leaf clusters, even on dormant or charred plants.
    struct Vegetation: Sendable {
        private let retained: Float, hue, bloom: SIMD3<Float>
        init(_ season: SIMD3<UInt8>) {
            let autumn = Float(season.x) / 15, dormant = Float(season.y) / 15
            let spring = Float(season.z) / 15 * 0.18 * (1 - dormant)
            let fall = autumn * (1 - dormant)
            retained = (1 - autumn) * (1 - dormant) - spring
            hue = SIMD3<Float>(1.45, 0.88, 0.38) * fall + SIMD3<Float>(1.08, 1, 0.76) * dormant
            let flower = CalmCityStyle.blossom
            bloom = SIMD3(Float(flower.r), Float(flower.g), Float(flower.b)) * spring
        }
        func tint(_ pigment: SIMD3<Float>) -> SIMD3<Float> {
            let value = (pigment.x + 2 * pigment.y + pigment.z) * 0.25
            return pigment * retained + hue * value + bloom
        }
    }
    static func frame(date: Date, demo: Bool, beat: Double = 0, dayFraction: Double? = nil) -> CityPaletteFrame {
        let key: Int
        if let pin = dayFraction ?? pinnedDayFraction { key = 2_000 + Int(Motion.cycle(pin, period: 1) * 10_000) } else if demo {
            key = 1_000 + Int(Motion.cycle(beat, period: 90))
        } else { key = Int(solarDayFraction(date) * 96) % 96 }
        return CityPaletteFrame(key: key, sample: sample(for: key)) }
    static func skySample(date: Date, demo: Bool, beat: Double) -> Sample {
        sample(t: pinnedDayFraction ?? (demo ? beat / 90 : solarDayFraction(date))) }
    static func sample(for key: Int) -> Sample {
        if key >= 2_000 { return sample(t: Double(key - 2_000) / 10_000) }
        if key >= 1_000 { return sample(t: Double(key - 1_000) / 90) }
        return sample(t: Double(key) / 96) }
    private static let colors: [(top: RGB, horizon: RGB)] = [
        (.init(r: 19, g: 25, b: 52), .init(r: 40, g: 54, b: 92)), (.init(r: 112, g: 132, b: 168), .init(r: 238, g: 178, b: 140)),
        (.init(r: 147, g: 184, b: 204), CalmCityStyle.paper), (.init(r: 132, g: 150, b: 176), .init(r: 238, g: 192, b: 134)),
        (.init(r: 70, g: 80, b: 124), .init(r: 214, g: 128, b: 102)), ]
    private static let stops: [(time: Double, colors: Int, tint: Double, night: Double)] = [
        (0, 0, 0.18, 1), (0.18, 0, 0.15, 0.82), (0.24, 1, 0.22, 0.50), (0.285, 2, 0.16, 0.18), (0.34, 2, 0.06, 0.03), (0.50, 2, 0, 0),
        (0.66, 2, 0.04, 0.02), (0.735, 3, 0.20, 0.10), (0.775, 4, 0.20, 0.42), (0.82, 0, 0.16, 0.78), (0.88, 0, 0.18, 1), (1, 0, 0.18, 1), ]
    static func sample(t: Double) -> Sample {
        let t = Motion.cycle(t, period: 1), i = stops.dropFirst().firstIndex { t <= $0.time } ?? stops.count - 1
        let a = stops[i - 1], b = stops[i], lower = colors[a.colors], upper = colors[b.colors]
        let f = smooth((t - a.time) / (b.time - a.time))
        // Ease the reversal at either horizon; keep the center of the track unchanged.
        let p = 1 - abs(1 - abs(2 * t - 0.5)), phase = 0.5 - abs(t - 0.5), edge = min(p, 1 - p), u = min(1, edge / 0.04)
        let shoulder = edge * u * (2 - u), sun = p < 0.5 ? shoulder : 1 - shoulder
        let horizon = RGB.mix(lower.horizon, upper.horizon, f)
        return Sample(t: t, skyTop: .mix(lower.top, upper.top, f), skyHorizon: horizon, tintAmount: a.tint + (b.tint - a.tint) * f,
                      night: a.night + (b.night - a.night) * f, dayAmount: phase > 0.25 ? sin(.pi * sun) : 0,
                      sunProgress: sun, sunOpacity: smooth(unit((phase - 0.23) / 0.04))) }
}

enum CalmCityStyle {
    static let ground = RGB(r: 180, g: 187, b: 149), water = RGB(r: 70, g: 121, b: 152)
    static let ink = RGB(r: 40, g: 44, b: 62), road = RGB(r: 211, g: 200, b: 177)
    static let paper = RGB(r: 244, g: 236, b: 219), coral = RGB(r: 208, g: 86, b: 62)
    static let marigold = RGB(r: 228, g: 170, b: 70), spruce = RGB(r: 84, g: 140, b: 116)
    static let lavender = RGB(r: 150, g: 144, b: 176), blossom = RGB(r: 226, g: 156, b: 152)
    static let sun = RGB(r: 240, g: 196, b: 104), moon = RGB(r: 240, g: 234, b: 210)
    static let leaf = RGB(r: 116, g: 152, b: 98), leafDeep = RGB(r: 70, g: 112, b: 92)
    static func buildingState(for plot: CityPlot, slot: Int? = nil) -> CityVoxelBuildings.State {
        if plot.node.cityOutage { return .drained }
        if plot.facts.status == .unknown { return .unknown }
        if slot == 0, plot.mode != .closed, plot.mode != .unknown, plot.facts.jobs.contains(where: { $0.state == "CONFIGURING" || $0.state == "STARTING" }) { return .building }
        return switch plot.mode { case .closed: .drained; case .unknown: .unknown; case .vacant: .free; case .lit, .half: .allocated } }
    static func pavilionBase(facade: RGB) -> RGB { RGB.mix(paper, facade, 0.7) } }

private func unit(_ x: Double) -> Double { x.isFinite ? min(1, max(0, x)) : 0 }
private func smooth(_ x: Double) -> Double { x * x * (3 - 2 * x) }
typealias CloudShadow = (x: CGFloat, y: CGFloat, radiusX: CGFloat, radiusY: CGFloat, alpha: Double, darkness: Double)

enum AmbientKind: Int, Sendable { case butterfly, firefly, petal, leaf }
typealias AmbientParticle = (x: CGFloat, y: CGFloat, z: CGFloat, kind: AmbientKind, alpha: Double, sizeTexels: Int, tint: RGB)

enum CityWeatherFX {
    private typealias Ink = CalmCityStyle
    private static let grid = CityPixelGrid.native
    static let fxTexel = CityPixelGrid.texel
    private static let block = 2 * fxTexel, squash = IsoProjection.fy / IsoProjection.s
    fileprivate static func hash(_ a: Int, _ b: Int) -> Int { (((2_166_136_261 ^ a) &* 16_777_619) ^ b) &* 16_777_619 }
    fileprivate static func noise(_ a: Int, _ b: Int) -> Double {
        let h = hash(a, b)
        return Double((h == .min ? 0 : abs(h)) % 10_000) / 9_999 }
    static func cloudDriftSpeed(wind: Double) -> Double { 0.004 + 0.016 * unit(wind) }
    static func wrappedCloudX(seed: Double, travel: Double, padding: Double) -> Double { Motion.cycle(seed + travel + padding, period: 1 + 2 * padding) - padding }
    static func celestialVisibility(overcast: Double) -> Double { 1 - 0.8 * overcast }
    static func starTwinkle(index: Int, time: TimeInterval) -> Double {
        0.83 + 0.17 * Motion.wave(time, hz: (0.65 + 0.6 * noise(index, 77)) / (2 * .pi), phase: noise(index, 31) * 2 * .pi) }
    static func cloudShadows(time: TimeInterval, cloud: Double, wind: Double, worldBounds: CGRect) -> [CloudShadow] {
        let w = Double(worldBounds.width), h = Double(worldBounds.height)
        guard w > 1, h > 1, w.isFinite, h.isFinite else { return [] }
        let dark = 0.22 + 0.2 * cloud, fade = (1 - Curve.ss(0.6, 0.95, cloud)) * (0.14 + 0.08 * cloud)
        let speed = time * (0.35 + unit(wind) * 2.2)
        return (0..<12).compactMap { i in
            let alpha = fade * Curve.ss(Double(i) / 12, Double(i + 1) / 12, 1.4 * cloud)
            guard alpha >= 0.02 else { return nil }
            let drift = speed * (0.6 + noise(i, 3) * 0.55), radius = 3.4 + noise(i, 4) * 4.2
            return (worldBounds.minX + Motion.cycle(noise(i, 1) * w + drift, period: w), worldBounds.minY + Motion.cycle(noise(i, 2) * h + drift * 0.32, period: h),
                    radius, radius * (0.52 + noise(i, 5) * 0.22), alpha * (0.8 + 0.2 * noise(i, 6)), dark) } }
    static func drawCloudShadows(_ shadows: [CloudShadow], in context: inout CityInk, sample: CityPalette.Sample, visible: CGRect) {
        let visibility = smooth(unit(1 - sample.night / 0.30))
        for s in shadows where s.alpha * visibility > 0.02 && min(s.radiusX, s.radiusY) > 0.2 {
            let p = IsoProjection.project(s.x, s.y), span = hypot(s.radiusX, s.radiusY)
            let ry = IsoProjection.fy * span, rx = 2 * IsoProjection.s * s.radiusX * s.radiusY / span
            let slant = IsoProjection.s * (s.radiusX * s.radiusX - s.radiusY * s.radiusY) / span
            let halfWidth = rx + abs(slant) + block
            guard visible.intersects(CGRect(x: p.x - halfWidth, y: p.y - ry, width: 2 * halfWidth, height: 2 * ry + block)) else { continue }
            let rows = Int(ry / block)
            let path = Path { for row in -rows...rows {
                let y = CGFloat(row) * block, t = y / ry, half = rx * sqrt(max(0, 1 - t * t)), middle = p.x + t * slant
                let left = grid.snap(middle - half), right = grid.snap(middle + half)
                if right > left { $0.addRect(grid.rect(left, p.y + y, right - left, block)) } } }
            var shade = context
            shade.opacity *= s.alpha * visibility * (0.42 + 0.23 * s.darkness)
            shade.fill(path, with: .color(cityRGB(0x101126).color), style: FillStyle(antialiased: false)) } }
    // This is absolute world height, not the vertical position on screen:
    // a distant road is still buried; a lifted island is not.
    static func shroudDensity(at height: Float, rank: Int) -> Float {
        let depth = min(1, max(0, (7.2 - height) / 5.4)), step = (depth * 8 + Float(rank) / 16).rounded(.down) / 8
        return step * (0.87 + Float(rank & 3) * 0.025) }
    // Tile seams are periodic along both axes. The Bayer pattern is authored
    // into the moving banks once, rather than redrawn as thousands of paths.
    private static let bankWidth = 96, bankHeight = 56, bankDetail = 8
    private static let shroudBank = atmosphereTile(bankWidth * bankDetail, bankHeight * bankDetail) { x, y in
        let u = Double(x) / Double(bankWidth * bankDetail) * 2 * .pi
        let v = Double(y) / Double(bankHeight * bankDetail) * 2 * .pi
        let swell = 0.5 + 0.5 * cos(v + 0.7 * sin(u) + 0.54 * cos(2 * u))
        // Dither one opacity step, not the entire cloud. The old binary
        // coverage turned into 21-device-pixel checks at maximum street zoom.
        let level = floor(23 * swell * swell + Double(CityBayer.rank(x, y)) / 16)
        return UInt32(level) * 0x04040404 }
    private static func atmosphereTile(_ w: Int, _ h: Int, texel: (Int, Int) -> UInt32) -> CGImage {
        let pixels = UnsafeMutablePointer<UInt32>.allocate(capacity: w * h)
        for y in 0..<h { for x in 0..<w { (pixels + y * w + x).initialize(to: texel(x, y).littleEndian) } }
        return CityRGBABitmap.image(owning: pixels, width: w, height: h, space: CityRGBABitmap.deviceRGB) }
    static func drawShroud(in context: CityInk, ground: Path, visible: CGRect, sky: CityPixelLighting.Sky, time: TimeInterval) {
        var mist = context
        mist.clip(to: ground, style: FillStyle(antialiased: false))
        let area = Path(visible)
        let hardEdge = FillStyle(antialiased: false)
        mist.fill(area, with: .color(sky.mist.color.opacity(0.90)), style: hardEdge)
        for (pace, height, scale) in [(3.4, -24.0, 3.0), (7.1, 30.0, 2.0)] {
            let pitch = scale / Double(bankDetail), travel = time * pace
            func snap(_ x: Double) -> Double { (x / pitch).rounded(.down) * pitch }
            let origin = CGPoint(x: Motion.cycle(snap(travel), period: Double(bankWidth) * scale),
                                 y: height + Motion.cycle(snap(travel * scale / 6), period: Double(bankHeight) * scale))
            mist.opacity = (scale == 3 ? 0.63 : 0.47) * (1 - 0.48 * sky.palette.night)
            mist.fill(area, with: .tiledImage(shroudBank, origin: origin, scale: pitch), style: hardEdge) } }
    static func showsParticles(_ air: CityAtmosphere, _ detail: CityDetail) -> Bool {
        guard air.precip + air.ash > 0 else { return false }
        if detail.visible(4 * fxTexel) { return true }
        // The fastest member of the distribution sets the upper bound on
        // the projected rain streak, including snow melted near a hot roof.
        let fastest = 9 - 7.9 * PrecipKernel.morph(1, air.coldness)
        return air.precip > 0 && detail.visible(fastest * 0.065 * IsoProjection.fz)
    }
    static func precipitation(time: TimeInterval, atmosphere: CityAtmosphere, window: CGRect, field: WorldField,
                              scale: CGFloat, reduceMotion: Bool, world: WorldSnapshot? = nil, terrain: CityTerrainField? = nil,
                              viewport: CGRect? = nil, detail: CityDetail? = nil, into batch: inout PrecipBatch) {
        batch.clear()
        let pixel = max(fxTexel * 2, 1 / scale), grid = CityPixelGrid(pitch: pixel)
        let wind = atmosphere.wind * (0.18 + 0.2 * atmosphere.coldness)
        PrecipKernel.emit(time: reduceMotion ? 0 : time, atmosphere: atmosphere, window: window, field: field,
                          world: world, terrain: terrain, viewport: viewport?.cityInset(-max(5, pixel * 3)), detail: detail) { p, z, floor, m, ash, ember, h, speed, water in
            let cells = ember || (!ash && m >= 0.75 && h >= 0.7) ? 2 : 1
            if let detail, !detail.visible(ash || m >= 0.75 ? CGFloat(cells) * 2 * fxTexel : speed * 0.065 * IsoProjection.fz) { return }
            let at = IsoProjection.project(p.x, p.y, z)
            let band = Int(Curve.ss(0, PrecipKernel.column, z) * Double(PrecipBatch.bands - 1) + 0.5)
            let offset = band * PrecipBatch.inks.count
            if ash {
                grid.addCell(&batch.bins[offset + (ember ? 6 : 5)], at: at, cells: ember ? 2 : 1)
            } else if m >= 0.75 {
                grid.addCell(&batch.bins[offset + 4], at: at, cells: cells)
            } else {
                let bin = m >= 0.25 ? 3 : min(2, Int(3 * h))
                if z >= floor {
                    let length = min(PrecipKernel.column - z, max(pixel / IsoProjection.fz, speed * 0.065))
                    let tail = IsoProjection.project(p.x - wind.x * length, p.y - wind.y * length, z + length)
                    grid.addLine(&batch.bins[offset + bin], from: at, to: tail)
                } else if !reduceMotion {
                    let impact = IsoProjection.project(p.x, p.y, floor)
                    if water {
                        let r = max(pixel, 2.6 * (floor - z) / (speed * 0.14))
                        grid.addRing(&batch.bins[1], at: impact, rx: r, ry: r * squash, width: pixel)
                    } else {
                        grid.addCell(&batch.bins[3], at: .init(x: impact.x - pixel, y: impact.y - pixel))
                        grid.addCell(&batch.bins[3], at: .init(x: impact.x + pixel, y: impact.y))
                    }
                }
            }
        }
    }
    static func drawPrecipitation(_ batch: PrecipBatch, in context: inout CityInk, atmosphere: CityAtmosphere, sky: CityPixelLighting.Sky, reduceMotion: Bool) {
        let precipitation = Curve.ss(0, 0.3, atmosphere.precip), still = reduceMotion ? 0.6 : 1.0
        for (index, path) in batch.bins.enumerated() where !path.isEmpty {
            let i = index % PrecipBatch.inks.count, band = index / PrecipBatch.inks.count
            let depth = 1 - 0.7 * Double(band) / Double(PrecipBatch.bands - 1)
            let amount = i < 5 ? precipitation : (atmosphere.ash > 0 ? 1 : 0)
            guard amount > 0 else { continue }
            let pigment = cityRGB(PrecipBatch.inks[i])
            let ink = i == 6 ? pigment : sky.surface(pigment, 0.30)
            fill(&context, path, ink, PrecipBatch.alpha[i] * still * amount * depth) } }
    typealias Ripple = (center: CGPoint, radius: CGFloat, z: CGFloat, alpha: Double)
    struct PuddleInk { let surface, glints: Path }
    static func puddleRipples(time: TimeInterval, anchors: [CityRoadNetwork.Puddle], intensity: Double) -> [Ripple] {
        guard intensity > 0.001, intensity.isFinite else { return [] }
        let step = max(1, (anchors.count + 23) / 24), rings = intensity > 0.55 ? 2 : 1
        var result: [Ripple] = []
        result.reserveCapacity(min(anchors.count, 24) * rings)
        for i in stride(from: 0, to: anchors.count, by: step) {
            let a = anchors[i], seed = hash(CityScale.texels(a.center.x), CityScale.texels(a.center.y))
            for ring in 0..<rings {
                let phase = Motion.cycle(time / (0.86 + Double(ring) * 0.23) + noise(seed, ring + 2), period: 1)
                let dx = a.radius * (ring == 0 ? -0.22 : 0.22)
                result.append((CGPoint(x: a.center.x + dx, y: a.center.y - dx),
                               min(0.34, a.radius * 0.48) * (0.24 + 0.76 * phase), a.z, (1 - phase) * min(0.8, intensity))) } }
        return result }
    static func puddleInk(_ anchor: CityRoadNetwork.Puddle) -> PuddleInk {
        var surface = Path(), glints = Path()
        let p = anchor.projected, rx = anchor.radius * IsoProjection.s * sqrt(2)
        let step = max(fxTexel, grid.snap(rx * squash * 0.10))
        let mirror: CGFloat = CityScale.texels(anchor.center.x).isMultiple(of: 2) ? 1 : -1
        for row in -2...2 {
            let reach = grid.snap(rx * (0.81 - CGFloat(abs(row)) * 0.17)), dy = CGFloat(row) * step
            let strip = grid.rect(p.x + mirror * dy - reach, p.y + dy, 2 * reach, step)
            surface.addRect(strip)
            if row == -1 || row == 2 { glints.addRect(grid.rect(strip.minX + reach * 0.35, p.y + dy, reach, fxTexel)) } }
        return PuddleInk(surface: surface, glints: glints) }
    static func drawPuddles(_ decals: [PuddleInk], visible: [Int], in context: inout CityInk, sample: CityPalette.Sample, intensity: Double) {
        var surface = Path(), glints = Path()
        for i in visible {
            surface.addPath(decals[i].surface)
            glints.addPath(decals[i].glints) }
        let hardEdge = FillStyle(antialiased: false)
        context.fill(surface, with: .color(Color(red: 0.065, green: 0.083, blue: 0.115).opacity(0.63 * intensity)), style: hardEdge)
        let sheen = Color(red: 0.44, green: 0.52, blue: 0.59)
        context.fill(glints, with: .color(sheen.opacity(0.24 * intensity * (1 - 0.55 * sample.night))), style: hardEdge) }
    static func drawPuddleRipples(_ ripples: [Ripple], in context: inout CityInk, sample: CityPalette.Sample) {
        let pigment = RGB.mix(Ink.water, Ink.paper, 0.25 + sample.night * 0.2)
        for r in ripples {
            let alpha = r.alpha * (0.45 + 0.55 * (1 - sample.night)) * 0.7
            guard alpha > 0.02 else { continue }
            let p = IsoProjection.project(r.center.x, r.center.y, r.z)
            let rx = r.radius * IsoProjection.s * sqrt(2), columns = Int(rx * 0.72 / fxTexel)
            let wave = Path { for column in -columns...columns {
                let x = CGFloat(column) * fxTexel, y = rx * squash * sqrt(max(0, 1 - x * x / (rx * rx)))
                $0.addRect(grid.rect(p.x + x, p.y + y, fxTexel, fxTexel))
                if column <= 0 { $0.addRect(grid.rect(p.x + x, p.y - y, fxTexel, fxTexel)) } } }
            fill(&context, wave, pigment, alpha) } }
    private static func lightningSlot(_ time: TimeInterval) -> Int { Int(floor(time * 2)) }
    static func lightningPrefersTitan(time: TimeInterval) -> Bool { (lightningSlot(time) / 8).isMultiple(of: 2) }
    private static func strikeNoise(_ slot: Int, _ salt: UInt64) -> Double {
        var rng = SplitMix64(state: UInt64(bitPattern: Int64(slot)) ^ salt &* 0x9E3779B97F4A7C15)
        return Double(rng.next() >> 11) * 0x1p-53 }
    static func lightningFlash(time: TimeInterval, rate: Double, reduceMotion: Bool) -> Double {
        guard rate > 0, !reduceMotion, time.isFinite else { return 0 }
        let slot = lightningSlot(time)
        func pulse(_ s: Int) -> Double {
            guard strikeNoise(s, 91) < rate * 0.5 else { return 0 }
            let d = time - 0.5 * (Double(s) + strikeNoise(s, 17))
            guard d >= 0, d < 0.4 else { return 0 }
            let intensity = exp(-d / 0.07) + (d >= 0.16 ? 0.45 * exp(-(d - 0.16) / 0.09) : 0)
            return intensity * Curve.ss(0.4, 0.3, d) }
        return max(pulse(slot), pulse(slot - 1)) }
    static func drawLightningScreen(context: inout CityInk, size: CGSize, flash: Double,
                                    time: TimeInterval = 0, targets: (CGPoint?, CGPoint?) = (nil, nil), eldritch: Double = 0) {
        guard flash > 0.02, flash.isFinite, size.width > 2, size.height > 2 else { return }
        let wash = min(1, flash), screen = CityPixelGrid.screen
        fill(&context, Path(CGRect(origin: .zero, size: size)), RGB.mix(cityRGB(0xDCF1FF), cityRGB(0x97FFDA), eldritch), wash * 0.16)
        var corona = Path(), ray = Path()
        for bolt in 0..<2 {
            let target = bolt == 0 ? targets.0 : targets.1, seed = hash(lightningSlot(time), bolt)
            let w = size.width, placement = noise(seed, 3)
            let x = target.map { min(w * 0.97, max(w * 0.03, $0.x + w * (placement - 0.5) * 0.20)) } ?? w * (0.12 + 0.76 * placement)
            let end = target ?? CGPoint(x: x, y: size.height * (bolt == 0 ? 0.80 : 0.66))
            var previous = CGPoint(x: x, y: 0)
            for segment in 1...9 {
                let t = CGFloat(segment) / 9, jag = (noise(seed, segment + 8) - 0.5) * 33 * (1 - t * t)
                let next = CGPoint(x: min(w, max(0, x + (end.x - x) * t + jag)), y: end.y * t)
                screen.addLine(&corona, from: previous, to: next, cells: 4)
                screen.addLine(&ray, from: previous, to: next, cells: 2)
                if segment == 3 || segment == 5 {
                    let side: CGFloat = (bolt + segment / 2).isMultiple(of: 2) ? 1 : -1
                    let fork = CGPoint(x: next.x + side * 10, y: next.y + 11)
                    screen.addLine(&corona, from: next, to: fork)
                    screen.addLine(&corona, from: fork, to: CGPoint(x: fork.x + side * 13, y: fork.y + 15)) }
                previous = next
            }
            if let target {
                screen.addCell(&ray, at: target, cells: 4)
                screen.addCell(&corona, at: target, cells: 8) } }
        fill(&context, corona, Ink.water, wash * 0.49)
        fill(&context, ray, .mix(Ink.paper, Ink.water, 0.18), wash * 0.95) }
    static func ambientParticles(time: TimeInterval, atmosphere: CityAtmosphere,
                                 sample: CityPalette.Sample, anchors: [CGPoint]) -> [AmbientParticle] {
        var result: [AmbientParticle] = []
        Parcels.ambient(time: time, atmosphere: atmosphere, sample: sample, anchors: anchors, every: max(1, anchors.count / 40)) { result.append($0) }
        return result }
    static func drawDomeArcs(context: inout CityInk, center: CGPoint, radius: CGFloat, time: TimeInterval) {
        guard radius > 1, radius.isFinite else { return }
        let core = RGB.mix(Ink.paper, Ink.water, 0.25), reach = min(radius, 80) / 7
        for arc in 0..<3 {
            let a = Double(arc) / 3 * Double.pi * 2 + time * 0.35
            var p = center
            for segment in 0..<7 {
                let jag = noise(arc, segment + Int(time * 4)) - 0.5
                let q = CGPoint(x: p.x + cos(a) * reach + jag * 3, y: p.y + sin(a) * reach * squash)
                fill(&context, Path { CityPixelGrid.detail.addLine(&$0, from: p, to: q, dash: 4, gap: 2, phase: segment * 3) }, core, 0.76 - Double(segment) * 0.08)
                p = q
            } } }
    enum ExhaustHeat: Equatable { case cool, warm, ember
        init(thermal: Float) { self = thermal >= 0.75 ? .ember : thermal >= 0.45 ? .warm : .cool } }
    struct Exhaust {
        let heat: ExhaustHeat, rise, strength, rate, shimmer, warmMix, emberMix: Double
        init?(thermal: Float) {
            guard thermal >= 0.40 else { return nil }
            let level = Double((thermal - 0.40) / 0.60)
            heat = .init(thermal: thermal)
            let load = Double(thermal)
            warmMix = Curve.ss(0.40, 0.50, load)
            emberMix = Curve.ss(0.70, 0.80, load)
            (rise, strength, rate) = (1.65 + 1.25 * level, (0.22 + 0.54 * level) * Curve.ss(0.40, 0.45, load), 1.5 + 1.32 * level)
            shimmer = 0.35 * smooth(unit(Double((thermal - 0.45) / 0.45)))
        }
    }
    static func warmGlow(thermal: Float, night: Double, at point: CityWorldAnchor) -> CityPixelLight? {
        guard thermal >= 0.55, night > 0 else { return nil }
        let density = Float(CityScale.groundTexelsPerWorldUnit)
        return .init(position: SIMD3(Float(point.x), Float(point.y), Float(point.z)) * density,
                     color: 0xFF9A5A, radius: 5 * density, intensity: (thermal - 0.55) / 0.45 * Float(night))
    }
    static func hazardBeaconOn(at p: CGPoint, time: TimeInterval, reduceMotion: Bool) -> Bool {
        reduceMotion || Motion.wave(time, hz: 6.2 / (2 * .pi), phase: noise(hash(Int(p.x * 4), Int(p.y * 4)), 9) * 2 * .pi) > 0
    }
    static func drawIslandCrystalGlow(context: inout CityInk, at p: CGPoint, load: Double,
                                      time: TimeInterval, era: CityRuntimeEra, crystalBlue: Bool) {
        let maturity = Double(era.rawValue) / 5, pulse = 0.85 + 0.15 * Motion.wave(time, hz: 2.2 / (2 * .pi))
        let glow = min(1, (0.16 + 0.62 * unit(load) + 0.24 * maturity) * pulse)
        let hue = crystalBlue ? RGB(r: 172, g: 223, b: 227) : RGB(r: 212, g: 197, b: 247)
        CityPixelGrid.wash(&context, at: p, rx: 5 + 2 * maturity, ry: 7 + 4 * maturity, color: hue.color.opacity(0.42 * glow)) }
    static func drawArrivalDust(context: inout CityInk, at p: CGPoint, progress: Double) {
        let alpha = 1 - unit(progress)
        guard alpha > 0.02 else { return }
        let path = Path { for i in 0..<22 {
            let angle = Double(i) * 2.399963, radius = (1.5 + progress * 7) * (0.35 + noise(i, 2) * 0.75)
            let size = i.isMultiple(of: 3) ? block : fxTexel
            $0.addRect(grid.rect(p.x + cos(angle) * radius, p.y + sin(angle) * radius * squash, size, size)) } }
        fill(&context, path, .mix(Ink.road, Ink.paper, 0.4), alpha * 0.65) }
    static func drawEntranceFlare(context: inout CityInk, at p: CGPoint, progress: Double) {
        let alpha = 1 - unit(progress), height = max(fxTexel, grid.snap(8 + unit(progress) * 18))
        guard alpha > 0.02 else { return }
        let pigment = RGB.mix(Ink.paper, Ink.marigold, 0.3)
        rect(&context, p.x, p.y - height, fxTexel, height, pigment, alpha * 0.9)
        rect(&context, p.x - fxTexel, p.y - 4 * fxTexel, 3 * fxTexel, 4 * fxTexel, pigment, alpha)
        if alpha * 0.4 > 0.02 { CityPixelGrid.wash(&context, at: p, rx: 6 + progress * 4, ry: 3, color: Ink.marigold.color.opacity(alpha * 0.4)) }
    }
    static func drawHeartBurst(context: inout CityInk, at p: CGPoint, progress: Double) {
        let alpha = 1 - unit(progress)
        guard alpha > 0.02 else { return }
        for i in 0..<3 {
            let x = p.x + CGFloat(i - 1) * (4 + progress * 6), y = p.y - (progress * 14 + CGFloat(i) * 2)
            let path = Path { for (dx, dy, width): (CGFloat, CGFloat, CGFloat) in [(0, 0, 2), (3, 0, 2), (0, 1, 5), (1, 2, 3), (2, 3, 1)] {
                $0.addRect(grid.rect(x + dx * block, y + dy * block, width * block, block)) } }
            fill(&context, path, Ink.coral, alpha * (1 - Double(i) * 0.15)) } }
    static func drawHornSpark(context: inout CityInk, at p: CGPoint, progress: Double) {
        let alpha = 1 - unit(progress), radius = 2 + unit(progress) * 8
        guard alpha > 0.02 else { return }
        for i in 0..<6 {
            let angle = Double(i) / 6 * Double.pi * 2, dx = cos(angle), dy = sin(angle)
            let x = p.x + dx * radius, y = p.y + dy * radius, tint = i.isMultiple(of: 2) ? Ink.sun : Ink.marigold
            rect(&context, x, y, block, block, tint, alpha)
            rect(&context, x - dx * block, y - dy * block, fxTexel, fxTexel, tint, alpha * 0.75) } }
    private static func fill(_ context: inout CityInk, _ path: Path, _ color: RGB, _ alpha: Double) {
        context.fill(path, with: .color(color.color.opacity(alpha)), style: FillStyle(antialiased: false)) }
    private static func rect(_ context: inout CityInk, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: RGB, _ alpha: Double) {
        if alpha > 0.02 { fill(&context, Path(grid.rect(x, y, w, h)), color, min(1, alpha)) } } }

extension Parcels {
    private typealias Ink = CalmCityStyle
    private static let grid = CityPixelGrid.native, texel = CityPixelGrid.texel
    fileprivate static func ambient<S: Sequence>(time: Double, atmosphere a: CityAtmosphere, sample: CityPalette.Sample,
                                                anchors: S, every step: Int = 1, emit: (AmbientParticle) -> Void) where S.Element == CGPoint {
        let butterflies = Curve.ss(12, 18, a.tempC) * (1 - Curve.ss(0.02, 0.2, a.precip)) * sample.dayAmount
        let fireflies = Curve.ss(16, 21, a.tempC) * Curve.ss(0.45, 0.7, sample.night)
        let debris = 1 - Curve.ss(0.05, 0.4, a.liquid)
        let petals = debris * CityPalette.blossom(dayOfYear: a.dayOfYear)
        let leaves = debris * Curve.ss(0.05, 0.8, hypot(a.wind.x, a.wind.y)) * (0.3 + 0.6 * a.autumn)
        guard max(butterflies, fireflies, petals, leaves) > 0 else { return }
        let density = SIMD4(butterflies, fireflies, petals, leaves)
        var count = 0
        for (i, anchor) in anchors.enumerated() where i.isMultiple(of: step) && anchor.x.isFinite && anchor.y.isFinite {
            let seed = CityWeatherFX.hash(Int((anchor.x * 10).rounded()), Int((anchor.y * 10).rounded()))
            for (slot, kind) in species.enumerated() where CityWeatherFX.noise(seed, slot) < density[kind.rawValue] {
                emit(particle(kind, seed: seed, index: i, slot: slot, anchor: anchor, time: time, atmosphere: a))
                count += 1
                if count == 120 { return } } } }
    private static let species: [AmbientKind] = [.butterfly, .firefly, .firefly, .petal, .leaf, .leaf, .leaf]
    private static func particle(_ kind: AmbientKind, seed: Int, index: Int, slot: Int,
                                 anchor: CGPoint, time: Double, atmosphere a: CityAtmosphere) -> AmbientParticle {
        let x = anchor.x, y = anchor.y
        if kind == .petal || kind == .leaf {
            let leaf = kind == .leaf, h = CityWeatherFX.noise(seed, index * 5 + slot), age = Motion.cycle(h * 4 + time, period: 4)
            let offset = PrecipKernel.drift(h: h, t: age, wind: a.wind, carry: leaf ? 4 : 2, sway: 0.35)
            let autumn = h < 0.33 ? 0xD8823A : h < 0.67 ? 0xB9472F : 0xE2B04A
            let tint = leaf ? RGB.mix(a.grade.vegetation(Ink.leaf), cityRGB(autumn), a.autumn) : Ink.blossom
            return (x + offset.x, y + offset.y, 2.4 - 0.6 * age, kind, 0.78, leaf ? 2 : 1, tint)
        }
        let butterfly = kind == .butterfly, h = CityWeatherFX.noise(seed, butterfly ? index : index * 3 + slot)
        let a = butterfly ? time * 0.8 + h * Double.pi * 2 : time * (0.45 + h * 0.35) + h * 7
        let alpha = butterfly ? 0.82 : 0.35 + 0.65 * pow(0.5 + 0.5 * Motion.wave(time, hz: (2.1 + h) / (2 * .pi), phase: h * 6), 2)
        let tint = butterfly ? RGB.mix(Ink.marigold, Ink.blossom, h) : RGB(r: 199, g: 246, b: 133)
        return (x + cos(a) * (butterfly ? 1.1 + h : 1 + h * 1.4), y + sin(a * 1.3) * (butterfly ? 0.8 : 0.7 + h),
                butterfly ? 1.35 + sin(a * 2) * 0.28 : 0.85 + (0.45 + 0.4 * sin(a * 2)), kind, alpha, 2, tint) }
    // One path per ink/opacity band, in first-use order. Quantizing the twinkle
    // opacity lets the fireflies share draws without making them pulse in sync.
    private struct InkBand: Hashable { let tint: Color, alpha: Int }
    static func drawAmbient<S: Sequence>(_ context: inout CityInk, time: Double, atmosphere: CityAtmosphere,
                                         sky: CityPixelLighting.Sky, anchors: S) where S.Element == CGPoint {
        var slots: [InkBand: Int] = [:], bins: [(InkBand, Path)] = []
        func add(_ rect: CGRect, _ tint: Color, _ alpha: Double, _ cross: CGRect? = nil) {
            let key = InkBand(tint: tint, alpha: Int((32 * alpha).rounded()))
            let i = slots[key] ?? bins.count
            if i == bins.count { slots[key] = i; bins.append((key, Path())) }
            bins[i].1.addRect(rect)
            if let cross { bins[i].1.addRect(cross) } }
        ambient(time: time, atmosphere: atmosphere, sample: sky.palette, anchors: anchors) { p in
            let at = IsoProjection.project(p.x, p.y, p.z), size = CGFloat(p.sizeTexels) * texel
            let alpha = p.alpha
            switch p.kind {
            case .firefly: firefly(at, p.tint.color, p.alpha, add)
            case .butterfly:
                let wing = size + texel
                add(grid.rect(at.x - wing, at.y, wing, size), sky.surface(p.tint).color, alpha)
                add(grid.rect(at.x + texel, at.y, wing, size), sky.surface(RGB.mix(p.tint, Ink.paper, 0.25)).color, alpha)
                add(grid.rect(at.x, at.y, texel, wing), sky.surface(Ink.ink).color, alpha * 0.8)
            case .petal, .leaf: add(grid.rect(at.x, at.y, size, size + texel), sky.surface(p.tint, material: .foliage).color, alpha) } }
        let hardEdge = FillStyle(antialiased: false)
        for (ink, path) in bins { context.fill(path, with: .color(ink.tint.opacity(Double(ink.alpha) / 32)), style: hardEdge) } }
    private static func firefly(_ at: CGPoint, _ tint: Color, _ alpha: Double, _ emit: (CGRect, Color, Double, CGRect?) -> Void) {
        let block = 2 * texel, core = grid.rect(at.x - block, at.y - block, 2 * block, 2 * block)
        emit(core.insetBy(dx: -block, dy: 0), tint, alpha * 0.22, core.insetBy(dx: 0, dy: -block))
        emit(core, tint, alpha * 0.72, nil)
        emit(grid.rect(at.x - texel, at.y - texel, block, block), Ink.paper.color, alpha, nil) }
    static func drawFirefly(_ context: inout CityInk, at: CGPoint, tint: Color, alpha: Double) {
        guard alpha > 0.02 else { return }
        firefly(at, tint, alpha) { rect, color, opacity, cross in
            let path = Path { $0.addRect(rect); if let cross { $0.addRect(cross) } }
            context.fill(path, with: .color(color.opacity(opacity)), style: FillStyle(antialiased: false)) } }
}

extension CityRenderer {
    func enqueueHazardBarricade(queue: inout CityLiveQueue, x: CGFloat, y: CGFloat, sample: CityPalette.Sample, time: TimeInterval) {
        let z = scape.groundZ(x: x, y: y), point = IsoProjection.project(x, y, z)
        let lit = CityWeatherFX.hazardBeaconOn(at: point, time: time, reduceMotion: reduceMotion)
        let half = CityVoxelProps.barricadeLength / 2, back = CityVoxelProps.barricadeDepth / 2
        let right = CityVoxelProps.barricadeConeX + 6, front = max(back, CityVoxelProps.barricadeConeY + 6)
        let bounds = CityWorldBox(x: x - CityScale.world(half), y: y - CityScale.world(back),
                                  w: CityScale.world(half + right), d: CityScale.world(back + front),
                                  z0: z, z1: z + CityScale.world(CityVoxelProps.barricadeHeight))
        let light = voxelFrame?.lighting ?? CityLighting.sample(palette: sample, grade: atmosphere.grade, sunPeak: atmosphere.sunPeak)
        let receiver = z < CityScale.plotSlabHeight ? nil : scape.plots.first {
            !$0.isCivic && CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.d).contains(CGPoint(x: x, y: y))
        }?.id
        queue.shadows.add(on: receiver) { [self] ctx in
            shadowPainter(light).drawVoxelShadow(context: &ctx, key: "prop.barricade", at: point) { CityVoxelProps.hazardBarricade(beaconOn: false) }
        }
        queue.enqueue(.init(id: "hazard-barricade-\(x)-\(y)", box: bounds)) { [self] ctx in
            drawVoxel(context: &ctx, key: lit ? "prop.barricade:lit" : "prop.barricade:dim", at: point, surfaceZ: z) {
                CityVoxelProps.hazardBarricade(beaconOn: lit) } } } }

/// One projected lattice, with run-length scan conversion for large marks.
struct CityPixelGrid {
    static let texel = CityScale.projectedTexel
    static let native = Self(pitch: texel), detail = Self(pitch: 4 * texel), effect = Self(pitch: 8 * texel), screen = Self(pitch: 1)
    let pitch: CGFloat
    func snap(_ value: CGFloat) -> CGFloat { (value / pitch).rounded() * pitch }
    func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect { CGRect(x: snap(x), y: snap(y), width: width, height: height) }
    func addCell(_ path: inout Path, at p: CGPoint, cells: Int = 1) {
        let side = CGFloat(cells) * pitch
        path.addRect(rect(p.x - side / 2, p.y - side / 2, side, side)) }
    @discardableResult
    func addLine(_ path: inout Path, from a: CGPoint, to b: CGPoint, cells: Int = 1, dash: Int = 0, gap: Int = 0, phase: Int = 0) -> Int {
        let half = CGFloat(cells) * 0.5
        func pixel(_ x: CGFloat) -> Int { Int((x / pitch - half).rounded()) }
        let ax = pixel(a.x), ay = pixel(a.y), bx = pixel(b.x), by = pixel(b.y)
        let steep = abs(by - ay) > abs(bx - ax), start = steep ? ay : ax, end = steep ? by : bx
        let other = steep ? ax : ay, rise = (steep ? bx : by) - other
        let length = abs(end - start), step = start <= end ? 1 : -1, period = dash + gap
        let width = CGFloat(cells) * pitch, rounding = rise < 0 ? -length / 2 : length / 2
        runs(0..<(length + 1), sample: { i -> Int? in
            if dash > 0 && (i + phase) % period >= dash { return nil }
            return length == 0 ? other : other + (rise * i + rounding) / length
        }) { range, lane in
            let first = start + range.lowerBound * step, last = start + (range.upperBound - 1) * step
            let begin = min(first, last), span = CGFloat(range.count - 1 + cells) * pitch
            path.addRect(CGRect(x: CGFloat(steep ? lane : begin) * pitch, y: CGFloat(steep ? begin : lane) * pitch,
                                width: steep ? width : span, height: steep ? span : width)) }
        return length }
    func addPolyline(_ path: inout Path, _ points: [CGPoint], closed: Bool = false, cells: Int = 1, dash: Int = 0, gap: Int = 0) {
        guard points.count > 1 else { return }
        var phase = 0
        for i in 0..<(points.count - (closed ? 0 : 1)) {
            phase += addLine(&path, from: points[i], to: points[(i + 1) % points.count], cells: cells, dash: dash, gap: gap, phase: phase)
        } }
    @inline(__always) private func runs<T: Equatable>(_ rows: Range<Int>, sample: (Int) -> T?, draw: (Range<Int>, T) -> Void) {
        var start = rows.lowerBound, value: T?
        for row in rows {
            let next = sample(row)
            guard next != value else { continue }
            if let value { draw(start..<row, value) }
            (start, value) = (row, next) }
        if let value { draw(start..<rows.upperBound, value) } }
    func addWedge(_ path: inout Path, _ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) {
        let low = Int(floor(min(a.y, b.y, c.y, d.y) / pitch)), high = Int(ceil(max(a.y, b.y, c.y, d.y) / pitch))
        runs(low..<high, sample: { row -> SIMD2<Double>? in
            let y = (CGFloat(row) + 0.5) * pitch
            var lo = CGFloat.infinity, hi = -CGFloat.infinity
            func cross(_ p: CGPoint, _ q: CGPoint) {
                guard (p.y > y) != (q.y > y) else { return }
                let x = p.x + (y - p.y) * (q.x - p.x) / (q.y - p.y)
                (lo, hi) = (min(lo, x), max(hi, x)) }
            cross(a, b)
            cross(b, c)
            cross(c, d)
            cross(d, a)
            guard lo < hi else { return nil }
            let left = snap(lo), right = snap(hi)
            return left < right ? SIMD2(Double(left), Double(right - left)) : nil
        }) { rows, span in
            path.addRect(CGRect(x: span.x, y: CGFloat(rows.lowerBound) * pitch, width: span.y, height: CGFloat(rows.count) * pitch)) }
    }
    func addPolygon(_ path: inout Path, _ points: [CGPoint]) {
        guard let last = points.last, points.count >= 3 else { return }
        var low = last.y, high = low
        for p in points { (low, high) = (min(low, p.y), max(high, p.y)) }
        var crossings: [CGFloat] = []
        crossings.reserveCapacity(points.count)
        for row in Int(floor(low / pitch))..<Int(ceil(high / pitch)) {
            let top = CGFloat(row) * pitch, y = top + pitch / 2
            crossings.removeAll(keepingCapacity: true)
            var p = last
            for q in points {
                if (p.y > y) != (q.y > y) { crossings.append(p.x + (y - p.y) / (q.y - p.y) * (q.x - p.x)) }
                p = q
            }
            crossings.sort()
            for i in stride(from: 0, to: crossings.count - crossings.count % 2, by: 2) {
                let left = snap(crossings[i]), right = snap(crossings[i + 1])
                if right > left { path.addRect(CGRect(x: left, y: top, width: right - left, height: pitch)) } } } }
    private static let circle = (0...16).map { i in
        let a = CGFloat(i % 16) * .pi / 8
        return CGPoint(x: cos(a), y: sin(a)) }
    func addRing(_ path: inout Path, at center: CGPoint, rx: CGFloat, ry: CGFloat, phase: Int = 0) {
        func point(_ i: Int) -> CGPoint { CGPoint(x: center.x + rx * Self.circle[i].x, y: center.y + ry * Self.circle[i].y) }
        for i in 0..<16 where ((i + phase) & 3) != 3 { addLine(&path, from: point(i), to: point(i + 1)) } }
    private func discSpan(_ row: Int, x: CGFloat, rx: CGFloat, ry: CGFloat) -> (left: CGFloat, right: CGFloat)? {
        let t = (CGFloat(row) + 0.5) * pitch / ry
        guard abs(t) <= 1 else { return nil }
        let half = max(pitch * 0.5, snap(rx * sqrt(1 - t * t))), left = snap(x - half)
        return (left, max(left + pitch, snap(x + half))) }
    func discSpans(at center: CGPoint, rx: CGFloat, ry: CGFloat, fringe: Bool = false, emit: (CGRect) -> Void) {
        let x = snap(center.x), y = snap(center.y), vertical = max(pitch * 0.5, ry), rows = Int(ceil(vertical / pitch))
        for row in -rows..<rows {
            guard let (left, right) = discSpan(row, x: x, rx: rx, ry: vertical) else { continue }
            let py = y + CGFloat(row) * pitch
            emit(CGRect(x: left, y: py, width: right - left, height: pitch))
            if fringe { emit(CGRect(x: row.isMultiple(of: 2) ? left - pitch : right, y: py, width: pitch, height: pitch)) } } }
    func addDisc(_ path: inout Path, at center: CGPoint, rx: CGFloat, ry: CGFloat, fringe: Bool = false) {
        discSpans(at: center, rx: rx, ry: ry, fringe: fringe) { path.addRect($0) } }
    /// Solid pixel annulus on the same lattice as `addDisc`: `width` is the band
    /// thickness in points along x (scaled by ry/rx vertically, like an iso ring).
    /// A row keeps its hole only where the rows above and below are hole too, so
    /// the band never breaks at the flat top and bottom of a thin ellipse.
    func addRing(_ path: inout Path, at center: CGPoint, rx: CGFloat, ry: CGFloat, width: CGFloat) {
        guard rx > 0, ry > 0 else { return }
        let x = snap(center.x), y = snap(center.y), vertical = max(pitch * 0.5, ry), rows = Int(ceil(vertical / pitch))
        let band = max(pitch, width), innerX = rx - band, innerY = ry - band * ry / rx
        guard innerX > 0, innerY > 0 else { addDisc(&path, at: center, rx: rx, ry: ry); return }
        for row in -rows..<rows {
            guard let outer = discSpan(row, x: x, rx: rx, ry: vertical) else { continue }
            let py = y + CGFloat(row) * pitch
            // Of the three adjacent rows, the one farthest from y has the narrowest hole.
            let neighbour = row + (row < 0 ? -1 : 1)
            let inner = discSpan(neighbour, x: x, rx: innerX, ry: innerY)
            let holeLeft = max(outer.left + pitch, inner?.left ?? outer.right)
            let holeRight = min(outer.right - pitch, inner?.right ?? outer.left)
            if holeRight > holeLeft {
                path.addRect(CGRect(x: outer.left, y: py, width: holeLeft - outer.left, height: pitch))
                path.addRect(CGRect(x: holeRight, y: py, width: outer.right - holeRight, height: pitch))
            } else {
                path.addRect(CGRect(x: outer.left, y: py, width: outer.right - outer.left, height: pitch)) } } }
    static func wash(_ context: inout CityInk, at p: CGPoint, rx: CGFloat, ry: CGFloat, color: Color) {
        guard rx > 0, ry > 0 else { return }
        let grid = rx > 55 || ry > 29 ? Self(pitch: 16 * texel) : rx > 8 ? effect : detail
        for (x, y, alpha) in [(1.0, 1.0, 0.18), (0.73, 0.71, 0.31), (0.45, 0.45, 0.43)] {
            context.fill(Path { grid.addDisc(&$0, at: p, rx: rx * x, ry: ry * y, fringe: x == 1) },
                         with: .color(color.opacity(alpha)), style: FillStyle(antialiased: false)) } }
    // All depth slices share the same flat bands. Adjacent inks meet at the same
    // stop (no interpolation) so each nested width still needs only one draw.
    func fillShaft(_ context: inout CityInk, from start: CGPoint, to end: CGPoint, near: CGVector, far: CGVector,
                   color: Color, bands: [Double], slice: ClosedRange<CGFloat> = 0...1) {
        let dx = end.x - start.x, dy = end.y - start.y, length = hypot(dx, dy)
        guard length > 0.001, let first = bands.first else { return }
        var ink = context
        if slice != 0...1 {
            let extent = max(hypot(near.dx, near.dy), hypot(far.dx, far.dy)) + 2
            func edge(_ t: CGFloat, _ sign: CGFloat) -> CGPoint {
                .init(x: start.x + dx * t - dy * sign * extent / length, y: start.y + dy * t + dx * sign * extent / length) }
            let a = slice.lowerBound, b = slice.upperBound
            ink.clip(to: cityClosedPath([edge(a, -1), edge(a, 1), edge(b, 1), edge(b, -1)]), style: FillStyle(antialiased: false))
        }
        let light: CityInk.Shading
        if bands.count == 1 { light = .color(color.opacity(first * 0.24)) }
        else {
            let steps = 2 * bands.count
            var stops: [Gradient.Stop] = []
            stops.reserveCapacity(steps * 2)
            for step in 0..<steps {
                let t0 = CGFloat(step) / CGFloat(steps), t1 = CGFloat(step + 1) / CGFloat(steps)
                let u = (Double(step) + 0.5) / Double(steps) * Double(bands.count - 1), i = Int(u)
                let tint = color.opacity((bands[i] + (bands[i + 1] - bands[i]) * (u - Double(i))) * 0.24)
                stops.append(.init(color: tint, location: t0))
                stops.append(.init(color: tint, location: t1))
            }
            light = .linearGradient(Gradient(stops: stops), startPoint: start, endPoint: end)
        }
        for width: CGFloat in [1, 0.82, 0.6, 0.36] {
            let shaft = Path { addWedge(&$0, start.cityShift(near, -width), start.cityShift(near, width),
                                       end.cityShift(far, width), end.cityShift(far, -width)) }
            ink.fill(shaft, with: light, style: FillStyle(antialiased: false))
        }
    }
}

enum CitySoundscape {
    static let sampleRate = 48_000
    static let ceiling: Float = 0.8810

    enum EmitterKind: UInt8, Sendable {
        case none, ambulance, fire, mythic, vehicle, rotor, hum, walker
        // These are the actual oscillator pools in DSP.ingest. Hundreds of
        // inaudible spare cars must not squeeze out all the other buses.
        var bus: (rank: Int, capacity: Int) {
            switch self {
            case .ambulance, .fire: (0, 4)
            case .vehicle, .rotor: (1, 6)
            case .hum: (2, 4)
            case .walker: (3, 10)
            case .none, .mythic: (4, 0)
            }
        }
    }
    enum EventKind: UInt8, Sendable, CaseIterable {
        case none, step, clink, brake, horn, ferry, shuttle, thunder, link, rifle, kaijuStep, roar, golem
    }
    struct Emitter: Sendable {
        var kind: EmitterKind = .none
        var pan: Float = 0, dist: Float = 0, speed: Float = 0, radial: Float = 0, level: Float = 0
        var seed: UInt32 = 0
        var thermal: Float = 0, power: Float = 0
        var source: SIMD2<Float>?
    }
    struct Event: Sendable {
        var id: UInt32 = 0
        var kind: EventKind = .none
        var pan: Float = 0, dist: Float = 0, level: Float = 0, parameter: Float = 0
        var simTime: Double = 0
        var source: SIMD2<Float>?
    }
    struct Scene: Sendable {
        var simTime = 0.0, seed: UInt64 = 0x4347_4353
        var zoom: Float = 0, halfW: Float = 1, volume: Float = 0
        var center = SIMD2<Float>.zero, radius: Float = .infinity
        var cafe, link: SIMD2<Float>?
        var crowdPan: Float = 0, trafficPan: Float = 0, hospitalPan: Float = 0, firePan: Float = 0
        var tidePan: Float = 0, humPan: Float = 0, groanPan: Float = 0

        func locate(_ point: SIMD2<Float>) -> (pan: Float, dist: Float, gain: Float) {
            let delta = point - center, r2 = delta.x * delta.x + delta.y * delta.y
            guard r2 < radius * radius else { return (0, radius, 0) }
            let d = sqrtf(r2)
            return (min(1, max(-1, delta.x / halfW)), d, attenuation(d, halfW, radius))
        }
        var fadeID: UInt32 = 0
        var fadeFrames = 144_000
        var rain: Float = 0, snow: Float = 0, wetness: Float = 0, wind: Float = 0, storm: Float = 0
        var night: Float = 0, dread: Float = 0, tide: Float = 0, ballast: Float = 0, lantern: Float = 0
        var river: Float = 0, riverPan: Float = 0, cafes: Float = 0, barrels: Float = 0
        var density: Float = 0, stepRate: Float = 0, crowdFar: Float = 0, trafficFar: Float = 0, humFar: Float = 0
        var sync: Float = 0, throttle: Float = 0, fault: Float = 0, pulseRate: Float = 0
        var emitters = 0, events = 0

        /// The supplied tracker belongs to one stream; keep it across camera and simulation updates.
        @MainActor static func make(frame: CityFrameState, scape: CityScape, camera: CityCamera, viewport: CGSize,
                                   night: Double, prefs: Preferences, tracker: inout Tracker) -> Slot {
            var build = Builder(frame: frame, scape: scape, camera: camera, viewport: viewport, night: night, prefs: prefs)
            tracker.update(&build, frame: frame)
            return tracker.finish(&build.slot)
        }
    }
    struct Slot: Sendable {
        typealias Emitters = (
            Emitter, Emitter, Emitter, Emitter, Emitter, Emitter, Emitter, Emitter,
            Emitter, Emitter, Emitter, Emitter, Emitter, Emitter, Emitter, Emitter,
            Emitter, Emitter, Emitter, Emitter, Emitter, Emitter, Emitter, Emitter
        )
        typealias Events = (
            Event, Event, Event, Event, Event, Event, Event, Event,
            Event, Event, Event, Event, Event, Event, Event, Event
        )
        var checksum: UInt64 = 0
        var scene = Scene()
        var emitters: Emitters = (
            .init(), .init(), .init(), .init(), .init(), .init(), .init(), .init(),
            .init(), .init(), .init(), .init(), .init(), .init(), .init(), .init(),
            .init(), .init(), .init(), .init(), .init(), .init(), .init(), .init()
        )
        var events: Events = (
            .init(), .init(), .init(), .init(), .init(), .init(), .init(), .init(),
            .init(), .init(), .init(), .init(), .init(), .init(), .init(), .init()
        )
        fileprivate static let emitterOffset = MemoryLayout<Self>.offset(of: \.emitters)!
        fileprivate static let eventOffset = MemoryLayout<Self>.offset(of: \.events)!

        mutating func add(_ emitter: Emitter) {
            let count = scene.emitters
            withUnsafeMutableBytes(of: &emitters) { raw in
                let base = raw.baseAddress!.assumingMemoryBound(to: Emitter.self)
                let bus = emitter.kind.bus
                var end = count
                while end > 0, base[end - 1].kind.bus.rank > bus.rank { end -= 1 }
                var start = end
                while start > 0, base[start - 1].kind.bus.rank == bus.rank { start -= 1 }
                var i = end
                while i > start, base[i - 1].dist > emitter.dist { i -= 1 }
                let full = end - start == bus.capacity
                guard !full || i < end else { return }
                var j = full ? end - 1 : count
                while j > i {
                    base.advanced(by: j).pointee = base.advanced(by: j - 1).pointee
                    j -= 1
                }
                base.advanced(by: i).pointee = emitter
                if !full { scene.emitters += 1 }
            }
        }
        mutating func add(_ event: Event) {
            guard scene.events < 16 else { return }
            let index = scene.events
            withUnsafeMutableBytes(of: &events) {
                $0.baseAddress!.assumingMemoryBound(to: Event.self).advanced(by: index).pointee = event
            }
            scene.events += 1
        }
        fileprivate static func digest(_ slot: UnsafePointer<Self>) -> UInt64 {
            // Hash in place, including padding, rather than hashing a re-materialized copy.
            let bytes = UnsafeRawPointer(slot), end = MemoryLayout<Self>.size
            var hash: UInt64 = 0xcbf2_9ce4_8422_2325, i = 8
            while i + 8 <= end {
                hash = (hash ^ bytes.load(fromByteOffset: i, as: UInt64.self)) &* 0x100_0000_01b3
                i += 8
            }
            while i < end {
                hash = (hash ^ UInt64(bytes.load(fromByteOffset: i, as: UInt8.self))) &* 0x100_0000_01b3
                i += 1
            }
            return hash
        }
    }

    /// SPSC: writer owns `back`, reader owns `front`; the exchange transfers the middle slot.
    final class Bridge: @unchecked Sendable {
        fileprivate let slots = UnsafeMutablePointer<Slot>.allocate(capacity: 3)
        fileprivate let state = UnsafeMutablePointer<Atomic<UInt32>>.allocate(capacity: 1)
        private var back: UInt32 = 1
        init() {
            slots.initialize(repeating: .init(), count: 3)
            state.initialize(to: Atomic(0))
        }
        deinit {
            slots.deinitialize(count: 3); slots.deallocate()
            state.deinitialize(count: 1); state.deallocate()
        }
        func publish(_ fill: (inout Slot) -> Void) {
            let target = slots.advanced(by: Int(back))
            fill(&target.pointee)
            target.pointee.checksum = Slot.digest(UnsafePointer(target))
            back = state.pointee.exchange(back | 4, ordering: .acquiringAndReleasing) & 3
        }
        func publish(_ slot: Slot) { publish { $0 = slot } }

        struct Reader { fileprivate var front: UInt32 = 2 }
        /// For non-audio consumers. The borrowed slot remains valid only until the next consume.
        func consume(_ reader: inout Reader, _ inspect: (UnsafePointer<Slot>) -> Void) -> Bool {
            let next = DSP.acquire(state, reader.front)
            guard next != reader.front else { return false }
            reader.front = next
            inspect(UnsafePointer(slots.advanced(by: Int(next))))
            return true
        }
        static func verifies(_ slot: UnsafePointer<Slot>) -> Bool { slot.pointee.checksum == Slot.digest(slot) }
    }

    struct Preferences: Equatable, Sendable {
        var enabled = true, volume = 0.70
        var gain: Float { enabled ? Float(volume * volume) : 0 }
    }
    static func volumeLabel(_ volume: Double) -> String {
        guard volume > 0 else { return "Off" }
        let dB = Int((40 * log10(volume)).rounded())
        return dB < 0 ? "−\(-dB) dB" : "\(dB) dB"
    }

    // Main-actor scene extraction. Distances are in projected space, including at non-street zoom.
    fileprivate struct Builder {
        var slot = Slot()
        let center: CGPoint, halfW: Float
        private static func point(_ p: CGPoint) -> SIMD2<Float> { .init(Float(p.x), Float(p.y)) }

        mutating func emitter(_ kind: EmitterKind, at p: CGPoint, speed: Float = 0, yaw: Double = 0,
                              level: Float = 1, seed: UInt32, thermal: Float = 0, power: Float = 0) {
            let point = Self.point(p), pos = slot.scene.locate(point)
            guard pos.gain > 0 else { return }
            let d = point - slot.scene.center
            let vx = Float(IsoProjection.s) * Float(cos(yaw) - sin(yaw))
            let vy = Float(IsoProjection.fy) * Float(cos(yaw) + sin(yaw))
            let radial = (d.x * vx + d.y * vy) * speed / max(1, pos.dist)
            // Diffuse mixes come only from the audible population. A distant
            // traffic jam or crowd must not leak back through the wash bus.
            switch kind {
            case .walker:
                slot.scene.density += pos.gain
                slot.scene.crowdPan += pos.pan * pos.gain
                slot.scene.stepRate += speed * pos.gain / 0.7
            case .hum:
                slot.scene.humFar += power * pos.gain
                slot.scene.humPan += pos.pan * power * pos.gain
            case .vehicle, .ambulance, .fire, .rotor:
                slot.scene.trafficFar += level * pos.gain
                slot.scene.trafficPan += pos.pan * level * pos.gain
            default: break
            }
            slot.add(Emitter(kind: kind, pan: pos.pan, dist: pos.dist, speed: speed, radial: radial,
                             level: level, seed: seed, thermal: thermal, power: power, source: point))
        }
        func event(_ kind: EventKind, at p: CGPoint, level: Float) -> Event {
            let point = Self.point(p), pos = slot.scene.locate(point)
            return .init(kind: kind, pan: pos.pan, dist: pos.dist, level: level, simTime: slot.scene.simTime, source: point)
        }
        private static let river = (0...16).map { i in
            let p = CGPoint(city: CityScape.riverPoint(CGFloat(i) / 16, lateral: 0))
            return IsoProjection.project(p.x, p.y)
        }
        @MainActor init(frame: CityFrameState, scape: CityScape, camera: CityCamera, viewport: CGSize,
                        night: Double, prefs: Preferences) {
            center = camera.invert(.init(x: viewport.width / 2, y: viewport.height / 2))
            halfW = max(1, Float(viewport.width / (2 * camera.scale)))
            let halfH = max(1, Float(viewport.height / (2 * camera.scale)))
            slot.scene.center = Self.point(center)
            slot.scene.radius = hypotf(halfW, halfH) + min(halfW, halfH) * 0.12
            slot.scene.halfW = halfW
            slot.scene.simTime = frame.beat
            slot.scene.zoom = min(1, max(0, Float(log(Double(max(0.6, camera.scale)) / 0.6) / log(8 / 0.6))))
            slot.scene.volume = prefs.gain
            let a = frame.atmosphere
            slot.scene.rain = Float(a.liquid)
            slot.scene.snow = Float(max(a.grade.snow, a.snowCover, a.frozen))
            slot.scene.wetness = Float(a.wetness)
            slot.scene.wind = Float(hypot(a.wind.x, a.wind.y))
            slot.scene.storm = Float(max(a.storm, frame.directives.skyOmens.storm))
            slot.scene.night = Float(night)
            slot.scene.dread = Float(frame.fantasy.dread)
            if let monster = frame.fantasy.cthulhu {
                let pos = slot.scene.locate(Self.point(IsoProjection.project(monster.site.x, monster.site.y)))
                slot.scene.tide = Float(monster.rise) * pos.gain
                slot.scene.tidePan = pos.pan
            }
            var nearest = CGPoint.zero, best = CGFloat.infinity
            for (p, q) in zip(Self.river, Self.river.dropFirst()) {
                let dx = q.x - p.x, dy = q.y - p.y
                let t = min(1, max(0, ((center.x - p.x) * dx + (center.y - p.y) * dy) / max(1, dx * dx + dy * dy)))
                let candidate = CGPoint(x: p.x + dx * t, y: p.y + dy * t)
                let d = hypot(candidate.x - center.x, candidate.y - center.y)
                if d < best { best = d; nearest = candidate }
            }
            let r = slot.scene.locate(Self.point(nearest))
            slot.scene.river = r.gain
            slot.scene.riverPan = r.pan

            var cafeGain: Float = 0
            for agent in frame.agents where !agent.shelteredIndoors && agent.opacity > 0 && agent.remains == nil {
                let p = IsoProjection.project(agent.x, agent.y, agent.z)
                if agent.leisureVisit || agent.seatedCamper {
                    let point = Self.point(p), pos = slot.scene.locate(point)
                    if agent.leisureVisit {
                        slot.scene.cafes += 0.3 * pos.gain
                        if pos.gain > cafeGain { slot.scene.cafe = point; cafeGain = pos.gain }
                    }
                    if agent.seatedCamper {
                        slot.scene.barrels += 0.15 * pos.gain
                        slot.scene.firePan += pos.pan * 0.15 * pos.gain
                    }
                }
                if agent.speed > 0 && !agent.afloat {
                    emitter(.walker, at: p, speed: Float(agent.speed), seed: UInt32(truncatingIfNeeded: agent.appearanceSeed))
                }
            }
            func road(_ v: CityVehicle) -> (EmitterKind, Float) {
                // Mutual aid on the ambient routes is traffic. Only a responding medical trip gets a wail.
                if !v.parked, v.response == .fire { return (.fire, 1) }
                return (.vehicle, v.parked ? 0.08 : 0.6)
            }
            for v in frame.vehicles.ambient {
                let (kind, level) = road(v)
                emitter(kind, at: IsoProjection.project(v.x, v.y), speed: v.braking ? 0.8 : 3,
                        yaw: v.beamYaw, level: level, seed: UInt32(truncatingIfNeeded: cityStableByteHash(v.id)))
            }
            for v in frame.vehicles.queue {
                let (kind, level) = road(v)
                emitter(kind, at: IsoProjection.project(v.x, v.y), speed: v.parked ? 0 : 1.5,
                        yaw: v.beamYaw, level: level, seed: UInt32(truncatingIfNeeded: cityStableByteHash(v.id)))
            }
            // Iterate in plot order, not dictionary hash order: nearest-distance ties are deterministic.
            let world = frame.directives.world
            for crew in world.crews where crew.role.rawValue != "ambulance" && crew.phase != .idle {
                let p = crew.position(world.alpha), at = IsoProjection.project(p.x, p.y, crew.height(world.alpha))
                let heading = crew.air?.bearing ?? crew.lane.heading
                let speed = Float(hypot(p.x - crew.position(0).x, p.y - crew.position(0).y) / WorldClock.dt)
                let yaw = atan2(Double(heading.dy), Double(heading.dx))
                let id = UInt32(truncatingIfNeeded: crew.slot) ^ 0x4000_0000
                if crew.air != nil, crew.role != .ufo {
                    emitter(.rotor, at: at, speed: max(0.5, speed), yaw: yaw, seed: id)
                } else if crew.role == .fire && crew.phase == .rolling {
                    emitter(.fire, at: at, speed: speed, yaw: yaw, seed: id)
                } else if crew.role.isVehicle {
                    emitter(.vehicle, at: at, speed: speed, yaw: yaw, seed: id)
                }
            }
            for (i, ambulance) in world.medicine.ambulances.enumerated() where ambulance.responding > 0 {
                let p = ambulance.p
                emitter(.ambulance, at: IsoProjection.project(p.x, p.y), level: Float(ambulance.responding),
                        seed: UInt32(truncatingIfNeeded: i) ^ 0x5000_0000)
            }
            for fire in world.fires {
                let pos = slot.scene.locate(Self.point(IsoProjection.project(fire.point.x, fire.point.y, fire.z)))
                let gain = pos.gain * Float(fire.intensity)
                slot.scene.barrels += gain
                slot.scene.firePan += pos.pan * gain
            }
            for hospital in world.medicine.hospitals {
                let p = hospital.site.door, pos = slot.scene.locate(Self.point(IsoProjection.project(p.x, p.y)))
                slot.scene.lantern += pos.gain
                slot.scene.hospitalPan += pos.pan * pos.gain
                slot.scene.ballast += pos.gain * Float(hospital.floodlights * Curve.ss(0.2, 0.8, night))
            }
            for plot in scape.plots where !plot.isCivic {
                for v in frame.vehicles.commuteByPlotID[plot.id] ?? [] where !v.parked {
                    let (kind, level) = road(v)
                    emitter(kind, at: IsoProjection.project(v.x, v.y), speed: 2.6, yaw: v.beamYaw,
                            level: level, seed: UInt32(truncatingIfNeeded: cityStableByteHash(v.id)))
                }
                let p = plot.footprint.cityCenter
                let reading = frame.telemetry.nodes[plot.node.name]?.reading(for: plot)
                let activity = plot.mode == .lit ? 0.72 : plot.mode == .half ? 0.4 : 0.06
                let util = Float((reading?.utilizationPercent ?? activity * 100) / 100)
                let thermal = Float(max(0, ((reading?.temperatureCelsius ?? 48) - 40) / 50))
                let power = Float((reading?.powerWattsPerDevice ?? activity * 400) / 400)
                emitter(.hum, at: IsoProjection.project(p.x, p.y), speed: util, seed: UInt32(truncatingIfNeeded: cityStableByteHash(plot.id)),
                        thermal: thermal, power: power)
                if let site = frame.directives.sites[plot.id] {
                    let pos = slot.scene.locate(Self.point(IsoProjection.project(p.x, p.y)))
                    let throttle = pos.gain * Float(Curve.ss(0, 2, site.depth(.throttle)))
                    let fault = pos.gain * Float(Curve.ss(0, 2, site.depth(.fault)))
                    if throttle + fault > slot.scene.throttle + slot.scene.fault {
                        slot.scene.throttle = throttle; slot.scene.fault = fault; slot.scene.groanPan = pos.pan
                    }
                }
            }
            slot.scene.crowdPan /= max(0.0001, slot.scene.density)
            slot.scene.humPan /= max(0.0001, slot.scene.humFar)
            slot.scene.trafficPan /= max(0.0001, slot.scene.trafficFar)
            slot.scene.hospitalPan /= max(0.0001, slot.scene.lantern)
            slot.scene.firePan /= max(0.0001, slot.scene.barrels)
            slot.scene.density *= 800 / max(800, halfW * halfW)
            for link in world.field.conduits {
                let a = Self.point(scape.plots[link.a].footprint.cityCenter.cityProjection)
                let ab = Self.point(scape.plots[link.b].footprint.cityCenter.cityProjection) - a
                let d = slot.scene.center - a
                let u = (d.x * ab.x + d.y * ab.y) / max(1, ab.x * ab.x + ab.y * ab.y)
                let point = a + ab * min(1, max(0, u))
                let gain = slot.scene.locate(point).gain * Float(link.conductance * (1 - link.sag))
                if gain > slot.scene.sync {
                    slot.scene.link = point; slot.scene.sync = gain; slot.scene.pulseRate = Float(link.speed)
                }
            }
        }
    }

    struct Tracker {
        private var history: Slot.Events = Slot().events
        private var head = 0, count = 0, next: UInt32 = 0
        private var lastBeat: Double?, lastFlash = false, lastRoar = false
        private var kaijuPhase: CGFloat?, golemStep: Int?, horn: Date?
        private var lastRifleTime = -Double.infinity
        private var activeShuttleSlots = Set<Int>()
        private var brakeIDs = Set<String>()
        private var fade: UInt32 = 0, fadeLength = 144_000

        mutating func restartFade(seconds: Double) {
            fade &+= 1
            fadeLength = max(1, Int(seconds * 48_000))
        }
        mutating func record(_ value: Event) {
            next &+= 1
            var value = value
            value.id = next
            let index = head
            withUnsafeMutableBytes(of: &history) {
                $0.baseAddress!.assumingMemoryBound(to: Event.self).advanced(by: index).pointee = value
            }
            head = (head + 1) & 15
            count = min(16, count + 1)
        }
        fileprivate mutating func update(_ build: inout Builder, frame: CityFrameState) {
            let time = frame.beat
            guard time != lastBeat else { return }
            if let lastBeat, time < lastBeat {
                count = 0; kaijuPhase = nil; golemStep = nil; lastFlash = false; lastRoar = false; horn = nil
                lastRifleTime = -.infinity; brakeIDs.removeAll(keepingCapacity: true)
                activeShuttleSlots.removeAll(keepingCapacity: true)
            }
            let near = IsoProjection.project(frame.kaiju.x, frame.kaiju.y)
            let moving = frame.kaiju.state == .heatPatrol
            if moving, let old = kaijuPhase, frame.kaiju.step < old - 0.25 { record(build.event(.kaijuStep, at: near, level: 1)) }
            kaijuPhase = moving ? frame.kaiju.step : nil
            let roar = frame.kaiju.roar > 0.2
            if roar && !lastRoar { record(build.event(.roar, at: near, level: 1)) }
            lastRoar = roar
            let golem = frame.fantasy.golem
            if let p = golem.location, let step = golemStep, step != golem.strideStep, golem.strideStep != 0 {
                record(build.event(.golem, at: IsoProjection.project(p.x, p.y), level: 1))
            }
            golemStep = golem.location == nil ? nil : golem.strideStep
            let flash = frame.lightningFlash(reduceMotion: false) > 0.05
            if flash && !lastFlash { record(build.event(.thunder, at: near, level: max(0.4, build.slot.scene.storm))) }
            lastFlash = flash
            if let change = frame.ferryHorn, change != horn {
                let v = frame.vehicles.ferry
                if horn != nil || lastBeat != nil { record(build.event(.ferry, at: IsoProjection.project(v.x, v.y), level: 1)) }
                horn = change
            }
            var braking = Set<String>()
            for v in frame.vehicles.ambient where v.braking && braking.insert(v.id).inserted {
                if !brakeIDs.contains(v.id) {
                    let event = build.event(.brake, at: IsoProjection.project(v.x, v.y), level: 0.7)
                    record(event)
                }
            }
            brakeIDs = braking
            let world = frame.directives.world
            if let shot = world.motion.events.last(where: { $0.kind == .rifle }) {
                let fired = world.simTime - Double(world.step - shot.step) * WorldClock.dt
                if time - fired <= 0.25, fired - lastRifleTime >= 1.0 / 6 {
                    var event = build.event(.rifle, at: IsoProjection.project(CGFloat(shot.from.x), CGFloat(shot.from.y), CGFloat(shot.from.z)), level: 1)
                    event.simTime = fired
                    record(event)
                    lastRifleTime = fired
                }
            }
            var shuttles = Set<Int>()
            for crew in world.crews where crew.role == .shuttle && crew.phase != .idle {
                shuttles.insert(crew.slot)
                if !activeShuttleSlots.contains(crew.slot) {
                    let p = crew.position(world.alpha)
                    record(build.event(.shuttle, at: IsoProjection.project(p.x, p.y, crew.height(world.alpha)), level: 1))
                }
            }
            activeShuttleSlots = shuttles
            lastBeat = time
        }
        mutating func finish(_ slot: inout Slot) -> Slot {
            slot.scene.fadeID = fade
            slot.scene.fadeFrames = fadeLength
            let start = (head - count) & 15, length = count, time = slot.scene.simTime
            withUnsafeBytes(of: &history) { raw in
                let base = raw.baseAddress!.assumingMemoryBound(to: Event.self)
                for i in 0..<length {
                    var event = base.advanced(by: (start + i) & 15).pointee
                    guard event.simTime >= time - 0.25 else { continue }
                    if let point = event.source {
                        let pos = slot.scene.locate(point)
                        guard pos.gain > 0 else { continue }
                        event.pan = pos.pan; event.dist = pos.dist
                    }
                    slot.add(event)
                }
            }
            return slot
        }
    }
}

extension CitySoundscape {
    fileprivate struct Noise {
        var seed: UInt64
    }
    fileprivate struct Filter {
        var b0: Float = 0, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0
        var z1: Float = 0, z2: Float = 0
    }
    fileprivate struct Voice {
        var kind: EmitterKind = .none
        var id: UInt32 = 0
        var noise = Noise(seed: 0), filter = Filter()
        var phase: Float = 0, phase2: Float = 0, slow: Float = 0, tone: Float = 0, hiss: Float = 0
        var gain: Float = 0, pitch: Float = 0, speed: Float = 0, thermal: Float = 0
        var pan = SIMD2<Float>(repeating: 0)
        var target = Emitter()
    }
    fileprivate struct Shot {
        var kind: EventKind = .none
        var delay = 0, age = 0, length = 1
        var noise = Noise(seed: 0), filter = Filter(), second = Filter()
        var p: Float = 0, q: Float = 0, r: Float = 0, low: Float = 0, brown: Float = 0
        var gain: Float = 0, env: Float = 0, delta: Float = 0, pitch: Float = 0
        var snow: Float = 0, wet: Float = 0
        var source: SIMD2<Float>?, nominal: Float = 0
        var pan = SIMD2<Float>(repeating: 0)
    }
    fileprivate struct Delay {
        let data: UnsafeMutablePointer<SIMD2<Float>>
        let count: Int
        var index = 0, damp = SIMD2<Float>(repeating: 0)
        init(_ count: Int) {
            self.count = count
            data = .allocate(capacity: count)
            data.initialize(repeating: .zero, count: count)
        }
        func release() { data.deallocate() }
    }

    /// Pointer-only state, allocated entirely by the host before the first callback.
    struct DSP {
        fileprivate let emitterOffset = Slot.emitterOffset, eventOffset = Slot.eventOffset
        fileprivate let voices = UnsafeMutablePointer<Voice>.allocate(capacity: 14) // 4 sirens, 6 traffic, 4 plots
        fileprivate let shots = UnsafeMutablePointer<Shot>.allocate(capacity: 44)
        fileprivate let walkers = UnsafeMutablePointer<Emitter>.allocate(capacity: 24)
        fileprivate var walkerCount = 0
        fileprivate var voiceMask: UInt32 = 0
        fileprivate var shotMask: UInt64 = 0
        fileprivate var comb0 = Delay(1557), comb1 = Delay(1617), comb2 = Delay(1491), comb3 = Delay(1422)
        fileprivate var pass0 = Delay(225), pass1 = Delay(556), chorus = Delay(2048)
        fileprivate var airL = Filter(), airR = Filter(), windL = Filter(), windR = Filter()
        fileprivate var mur0 = Filter(), mur1 = Filter(), mur2 = Filter(), mur3 = Filter(), crackle = Filter()
        fileprivate var groanL = Filter(), groanR = Filter()
        fileprivate var noiseL = Noise(seed: 0), noiseR = Noise(seed: 1), scheduler = Noise(seed: 2)
        fileprivate var murNoise = Noise(seed: 3), rainNoise = Noise(seed: 4), barrelNoise = Noise(seed: 5)
        fileprivate var scene = Scene(), front: UInt32 = 2, lastEvent: UInt32 = 0, fade: UInt32 = 0
        fileprivate var first = true, tick = 0, fadeAt = 0, fadeFrames: Int
        fileprivate var zoom: Float = 0, width: Float = 0.25, master: Float = 0, gate: Float = 0
        fileprivate var air: Float = 0, wash: Float = 0, street: Float = 0, cutoff: Float = 0.21, reverb: Float = 0.25
        fileprivate var weather = SIMD4<Float>(repeating: 0) // rain, snow, wetness, wind
        fileprivate var washActivity = SIMD4<Float>(repeating: 0) // murmur, traffic, cafés, barrels
        fileprivate var river = SIMD2<Float>(repeating: 0), myth = SIMD2<Float>(repeating: 0)
        fileprivate var crowdLR = SIMD2<Float>(repeating: 1), trafficLR = SIMD2<Float>(repeating: 1)
        fileprivate var fireLR = SIMD2<Float>(repeating: 1), cafeLR = SIMD2<Float>(repeating: 1)
        fileprivate var tideLR = SIMD2<Float>(repeating: 1), humLR = SIMD2<Float>(repeating: 1)
        fileprivate var hospitalLR = SIMD2<Float>(repeating: 1), groanLR = SIMD2<Float>(repeating: 1)
        fileprivate var mains: Float = 0, lantern: Float = 0, humWash: Float = 0
        fileprivate var pink = SIMD2<Float>(repeating: 0), brown = SIMD2<Float>(repeating: 0)
        fileprivate var rainLP = SIMD2<Float>(repeating: 0), dropLP = SIMD2<Float>(repeating: 0), drops = SIMD2<Float>(repeating: 0)
        fileprivate var riverLP = SIMD2<Float>(repeating: 0), fireLP = SIMD2<Float>(repeating: 0)
        fileprivate var low = SIMD2<Float>(repeating: 0), shelf = SIMD2<Float>(repeating: 0)
        fileprivate var dc = SIMD2<Float>(repeating: 0), dcInput = SIMD2<Float>(repeating: 0)
        fileprivate var talk = SIMD4<Float>(repeating: 0.5), talkTarget = SIMD4<Float>(repeating: 0.5)
        fileprivate var airPhase: Float = 0, gustPhase: Float = 0, riverPhase: Float = 0, tidePhase: Float = 0
        fileprivate var drone: Float = 0, stormPhase: Float = 0, stormHz: Float = 32, stormGain: Float = 0
        fileprivate var ballastPhase: Float = 0, music0: Float = 0, music1: Float = 0, musicLP: Float = 0
        fileprivate var note0: Float = 0, note1: Float = 0, scoreFrame = 0, samples = 0
        fileprivate var rms2: Float = 0, comp: Float = 1
        fileprivate var level2 = SIMD3<Float>(0.008, 0.025, 0.06)
        fileprivate var busEnergy = SIMD3<Float>(repeating: 0)
        fileprivate var blockEnergy = SIMD3<Float>(repeating: 0), blockPower: Float = 0
        fileprivate var norms = SIMD3<Float>(1, 1, 1), fadeGain: Float = 0, fadeStep: Float = 0
        fileprivate var airGain: Float = 0, riverGain: Float = 0, tideGain: Float = 0, highGain: Float = 1
        fileprivate var groanGain: Float = 0
        fileprivate var duck: Float = 0
        fileprivate var duckZ1 = SIMD2<Float>(repeating: 0), duckZ2 = SIMD2<Float>(repeating: 0)
        fileprivate var chorus0 = 551, chorus1 = 809, chorus2 = 1229
        fileprivate let metering: Bool

        init(fadeFrames: Int, metering: Bool) {
            self.fadeFrames = max(1, fadeFrames)
            self.metering = metering
            voices.initialize(repeating: .init(), count: 14)
            shots.initialize(repeating: .init(), count: 44)
            walkers.initialize(repeating: .init(), count: 24)
            airL.band(350, 0.7); airR.band(420, 0.7)
            mur0.band(300, 2); mur1.band(550, 2); mur2.band(900, 2); mur3.band(1400, 2)
            crackle.band(3000, 3)
            groanL.band(217, 115); groanR.band(349, 170)
        }
        func release() {
            voices.deallocate(); shots.deallocate(); walkers.deallocate()
            comb0.release(); comb1.release(); comb2.release(); comb3.release()
            pass0.release(); pass1.release(); chorus.release()
        }

        // MARK: audio-thread
        @inline(never) static func render(_ dsp: UnsafeMutablePointer<DSP>, _ slots: UnsafeMutablePointer<Slot>,
                                          _ state: UnsafeMutablePointer<Atomic<UInt32>>, _ frames: Int,
                                          _ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>) {
            let next = acquire(state, dsp.pointee.front)
            if next != dsp.pointee.front {
                dsp.pointee.front = next
                dsp.pointee.ingest(slots.advanced(by: Int(next)), frames)
            }
            var offset = 0
            while offset < frames {
                if dsp.pointee.tick == 0 { dsp.pointee.control() }
                let n = min(frames - offset, 32 - dsp.pointee.tick)
                dsp.pointee.mix(n, left.advanced(by: offset), right.advanced(by: offset))
                offset += n
                dsp.pointee.tick = (dsp.pointee.tick + n) & 31
            }
        }

        @inline(__always) static func acquire(_ state: UnsafeMutablePointer<Atomic<UInt32>>, _ front: UInt32) -> UInt32 {
            if state.pointee.load(ordering: .relaxed) & 4 == 0 { return front }
            return state.pointee.exchange(front, ordering: .acquiringAndReleasing) & 3
        }
        @inline(__always) fileprivate mutating func ingest(_ slot: UnsafeMutablePointer<Slot>, _ frames: Int) {
            scene = slot.pointee.scene
            if first {
                first = false
                zoom = scene.zoom
                master = scene.volume
                weather = SIMD4(scene.rain, scene.snow, scene.wetness, scene.wind)
                let seed = scene.seed
                noiseL.seed = seed; noiseR.seed = seed ^ 1; scheduler.seed = seed ^ 2
                murNoise.seed = seed ^ 3; rainNoise.seed = seed ^ 4; barrelNoise.seed = seed ^ 5
            }
            if scene.fadeID != fade {
                fade = scene.fadeID; fadeAt = 0; fadeFrames = max(1, scene.fadeFrames)
            }
            let raw = UnsafeRawPointer(slot)
            let emitters = raw.advanced(by: emitterOffset).assumingMemoryBound(to: Emitter.self)
            let events = raw.advanced(by: eventOffset).assumingMemoryBound(to: Event.self)
            for i in 0..<14 { voices.advanced(by: i).pointee.target = Emitter() }
            var car = 4, siren = 0, plot = 10
            walkerCount = 0
            for i in 0..<min(24, scene.emitters) {
                let e = emitters.advanced(by: i).pointee
                switch e.kind {
                case .ambulance, .fire:
                    if siren < 4 { voices.advanced(by: siren).pointee.target = e; siren += 1 }
                case .vehicle, .rotor:
                    if car < 10 { voices.advanced(by: car).pointee.target = e; car += 1 }
                case .hum:
                    if plot < 14 { voices.advanced(by: plot).pointee.target = e; plot += 1 }
                case .walker:
                    walkers.advanced(by: walkerCount).pointee = e; walkerCount += 1
                default: break
                }
            }
            for i in 0..<min(16, scene.events) {
                let e = events.advanced(by: i).pointee
                guard e.id > lastEvent else { continue }
                lastEvent = e.id
                let lag = min(Double(max(0, frames - 1)), max(0, (e.simTime - scene.simTime + 0.083) * 48_000))
                spawn(e.kind, e.pan, e.dist, e.level, e.parameter, Int(lag), e.source)
            }
        }

        @inline(__always) fileprivate mutating func control() {
            zoom = glide(zoom, clip01(scene.zoom), 0.01324)
            // Duck the ambient bed only as the near field actually fills
            // in. An empty view has no distant crowd to bridge the crossfade.
            let presence = ss(0.01, 0.08, sqrtf(max(0, level2.z)))
            let airDB = -42 + 10 * ss(0, 0.267, zoom) - (8 + 6 * presence) * ss(0.42, 0.88, zoom)
            let cityDB = -70 + 40 * ss(0.15, 0.50, zoom) + 4 * ss(0.45, 0.82, zoom) - 10 * presence * ss(0.66, 1, zoom)
            let streetDB = -80 + 62 * ss(0.45, 0.80, zoom)
            air = exp2f(airDB * 0.1660964); wash = exp2f(cityDB * 0.1660964); street = exp2f(streetDB * 0.1660964)
            width = 0.25 + 0.75 * ss(0.30, 0.85, zoom)
            cutoff = coefficient(1800 * exp2f(3.3 * ss(0.20, 0.80, zoom)))
            reverb = 0.25 - 0.13 * ss(0.5, 0.9, zoom)
            weather += 0.01324 * (SIMD4(clip01(scene.rain), clip01(scene.snow), clip01(scene.wetness), clip01(scene.wind)) - weather)
            let crowd = log1pf(max(0, scene.density + 0.04 * scene.crowdFar) / 8)
            washActivity += 0.01324 * (SIMD4(min(2, crowd), min(2, log1pf(max(0, scene.trafficFar)) * 0.25),
                                                 min(2, scene.cafes), min(4, scene.barrels)) - washActivity)
            let riverTarget = stereo(scene.riverPan, width) * clip01(scene.river)
            river += 0.00830 * (riverTarget - river)
            // Preserve unity at the centre of stereo beds. Interpolate
            // channel gains over the same control windows as moving voices.
            func bed(_ current: SIMD2<Float>, _ pan: Float) -> SIMD2<Float> {
                current + 0.01324 * (stereo(pan, width) * 1.41421356 - current)
            }
            crowdLR = bed(crowdLR, scene.crowdPan)
            trafficLR = bed(trafficLR, scene.trafficPan)
            fireLR = bed(fireLR, scene.firePan)
            cafeLR = bed(cafeLR, scene.cafe.map { scene.locate($0).pan } ?? 0)
            tideLR = bed(tideLR, scene.tidePan)
            humLR = bed(humLR, scene.humPan)
            hospitalLR = bed(hospitalLR, scene.hospitalPan)
            groanLR = bed(groanLR, scene.groanPan)
            // The thunder bed fills out the low end between strikes, but leaves ordinary rain alone.
            let storm = ss(0.65, 1.05, scene.storm)
            myth += 0.01324 * (SIMD2(clip01(scene.tide), storm) - myth)
            lantern = glide(lantern, 0.3 * clip01(scene.night) * clip01(scene.lantern) + clip01(scene.ballast), 0.01324)
            humWash = glide(humWash, min(1, scene.humFar * 0.04), 0.01324)
            groanGain = glide(groanGain, min(1, max(0, scene.throttle + scene.fault)), 0.01324)
            master = glide(master, clip01(scene.volume), 0.002663)

            advance(&airPhase, 0.07 * 32); advance(&gustPhase, (0.1 + 0.3 * weather.w) * 32)
            advance(&riverPhase, 0.15 * 32); advance(&tidePhase, 0.07 * 32)
            airGain = 0.95 + 0.16 * wave(airPhase) + 0.1 * weather.w
            riverGain = 0.42 + 0.1 * wave(riverPhase)
            tideGain = 0.7 + 0.3 * wave(tidePhase)
            stormHz = 32 + 3.5 * wave(tidePhase)
            stormGain = 0.157 * myth.y * (0.82 + 0.18 * wave(gustPhase))
            highGain = 1 - 0.6452 * weather.y
            chorus0 = 551 + Int(58 * wave(tidePhase))
            chorus1 = 809 + Int(71 * wave(tidePhase + 0.33))
            chorus2 = 1229 + Int(88 * wave(tidePhase + 0.66))

            let gust = (0.8 + 0.2 * wave(gustPhase)) * weather.w
            // Filter coefficients are updated at the control rate, never per sample.
            if samples & 127 == 0 {
                windL.band(250 + 650 * gust, 0.8); windR.band(280 + 650 * gust, 0.8)
            }
            if samples & 4095 == 0 {
                talkTarget = SIMD4(scheduler.unit(), scheduler.unit(), scheduler.unit(), scheduler.unit())
            }
            talk += (talkTarget - talk) * SIMD4(0.0013, 0.0024, 0.0039, 0.0065)
            if scoreFrame == 0 {
                switch (samples / 131_657) & 3 {
                case 0: note0 = 130.81; note1 = 196
                case 1: note0 = 110; note1 = 164.81
                case 2: note0 = 87.31; note1 = 130.81
                default: note0 = 98; note1 = 146.83
                }
                if (samples / 32_914) & 3 == 2 { note1 *= 1.122462 }
                scoreFrame = 32_896
            }
            scoreFrame -= 32

            // Resolve individual heels up close; the far crowd already feeds
            // the diffuse bed. Dense footfalls mask each other, not the street.
            let audibleSteps = 14 * log1pf(max(0, scene.stepRate) / 14)
            if scheduler.unit() < audibleSteps / 1500, walkerCount > 0 {
                let i = min(walkerCount - 1, Int(scheduler.unit() * Float(walkerCount)))
                let w = walkers.advanced(by: i).pointee
                spawn(.step, w.pan, w.dist, 0.82, 0, Int(scheduler.unit() * 32), w.source)
            }
            if scheduler.unit() < 0.3 * washActivity.z / 1500, let cafe = scene.cafe {
                let pos = scene.locate(cafe)
                spawn(.clink, pos.pan, pos.dist, 1, 0, 0, cafe)
            }
            if scheduler.unit() < scene.pulseRate * scene.sync / 1500, let link = scene.link {
                let choice = scheduler.unit(), pos = scene.locate(link)
                spawn(.link, pos.pan, pos.dist, 1, choice < 0.33 ? 660 : choice < 0.67 ? 880 : 1320, 0, link)
            }

            voiceMask = 0
            var responding: Float = 0
            let tune = samples & 127 == 0
            for i in 0..<14 {
                let v = voices.advanced(by: i)
                if v.pointee.kind == .none && v.pointee.target.kind == .none { continue }
                v.pointee.steer(width, scene.halfW, scene.radius, scene.seed, i, tune)
                if v.pointee.kind != .none { voiceMask |= 1 << i }
                if v.pointee.kind == .ambulance { responding = max(responding, v.pointee.gain) }
            }
            let focused = ss(0.035, 0.33, responding) * ss(0.30, 0.69, zoom)
            duck = glide(duck, focused, focused > duck ? 0.0220 : 0.00266)
            var active = shotMask
            while active != 0 {
                let index = active.trailingZeroBitCount, shot = shots.advanced(by: index)
                if let source = shot.pointee.source {
                    let pos = scene.locate(source)
                    shot.pointee.gain = glide(shot.pointee.gain, shot.pointee.nominal * pos.gain, 0.045)
                    shot.pointee.pan += 0.01324 * (stereo(pos.pan, width) - shot.pointee.pan)
                    if pos.gain == 0 && (shot.pointee.delay > 0 || shot.pointee.gain < 0.00001) {
                        shot.pointee.kind = .none
                        shotMask &= ~(UInt64(1) << index)
                    }
                }
                if shot.pointee.kind != .none { shot.pointee.steer() }
                active &= active &- 1
            }

            if samples > 0 {
                level2 += 0.00148 * (blockEnergy * (1 / 32) - level2)
                rms2 = glide(rms2, blockPower / 32, 0.00222)
            }
            comp = 1 / (1 + 2 * max(0, sqrtf(max(0, rms2)) - 0.25))
            norms = SIMD3(
                min(32, 1.20 / sqrtf(max(0.00001, level2.x))),
                min(22, 1.16 / sqrtf(max(0.00001, level2.y))),
                min(16, 1.17 / sqrtf(max(0.00001, level2.z)))
            )
            blockEnergy = .zero; blockPower = 0
            fadeGain = fadeCurve(fadeAt, fadeFrames)
            fadeStep = (fadeCurve(fadeAt + 32, fadeFrames) - fadeGain) / 32
            fadeAt = min(fadeFrames, fadeAt + 32)
        }

        @inline(__always) fileprivate mutating func spawn(_ kind: EventKind, _ pan: Float, _ dist: Float,
                                                          _ level: Float, _ parameter: Float, _ delay: Int, _ source: SIMD2<Float>?) {
            guard dist < scene.radius else { return }
            let start: Int, end: Int, length: Int, ref: Float
            switch kind {
            case .step: (start, end, length, ref) = (0, 12, 4320, 0.20)
            case .brake: (start, end, length, ref) = (12, 15, 12_000, 0.0398)
            case .horn: (start, end, length, ref) = (12, 15, 14_400, 0.0501)
            case .clink: (start, end, length, ref) = (15, 23, 5760, 0.0631)
            case .thunder: (start, end, length, ref) = (23, 25, 240_000, 0.42)
            case .kaijuStep: (start, end, length, ref) = (25, 28, 38_400, 0.30)
            case .roar: (start, end, length, ref) = (25, 28, 120_000, 0.25)
            case .golem: (start, end, length, ref) = (25, 28, 28_800, 0.158)
            case .link: (start, end, length, ref) = (28, 34, 1200, 0.0316)
            case .rifle: (start, end, length, ref) = (34, 40, 2880, 0.0501)
            case .ferry: (start, end, length, ref) = (40, 42, 76_800, 0.126)
            case .shuttle: (start, end, length, ref) = (42, 44, 72_000, 0.1)
            case .none: return
            }
            var best = start
            for i in start..<end {
                let candidate = shots.advanced(by: i)
                if candidate.pointee.kind == .none { best = i; break }
                if candidate.pointee.age > shots.advanced(by: best).pointee.age { best = i }
            }
            let distance = attenuation(dist, scene.halfW, scene.radius), v = shots.advanced(by: best)
            let nominal = ref * min(2, max(0, level))
            var shot = Shot(kind: kind, delay: delay, length: length, noise: Noise(seed: scene.seed ^ scheduler.next() ^ UInt64(best)),
                            gain: nominal * distance, pitch: parameter, snow: weather.y, wet: weather.z,
                            source: source, nominal: nominal, pan: stereo(pan, width))
            switch kind {
            case .step: shot.filter.band(1800, 1.2); shot.second.band(850, 1)
            case .thunder: shot.delay += Int(min(4, max(0, dist / 120)) * 48_000)
            case .rifle: shot.pitch = coefficient(1200 * (0.4 + 0.6 * distance))
            case .roar: shot.filter.band(400, 2); shot.second.band(900, 2)
            case .shuttle: shot.filter.band(400, 1.4)
            default: break
            }
            shot.steer()
            v.pointee = shot
            shotMask |= 1 << best
        }

        @inline(__always) fileprivate mutating func mix(_ count: Int, _ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>) {
            // Wet and dry keep separate normalization. Pre-dynamics meters measure the zoom buses.
            var energy = SIMD3<Float>(repeating: 0), power: Float = 0
            // Loudness-match the bright wet pavement to the drier street bed.
            let gains = SIMD3(air, wash, street * (1 - 0.26 * weather.x)) * norms
            let nearFX = min(1, (street + wash * 0.7) * 7.5)
            let midSide = 0.30 + 0.20 * width, duckDry = 1 - 0.29 * duck
            let rainRate = (40 + 560 * weather.x) * (1 / 48_000)
            let windScale = 0.95 * weather.w
            let rumble = trafficLR * (0.20 * washActivity.y) + 0.65, babble = crowdLR * (0.5 * washActivity.x)
            let riverScale = river * riverGain
            let riverOn = abs(riverScale.x) + abs(riverScale.y) > 0.00001
            let cafeLevel = washActivity.z, barrelLevel = washActivity.w
            let barrelRate = 8 * barrelLevel * (1 / 48_000)
            let fxBase = lantern * 0.02
            let gateStep: Float = scene.volume > 0 ? 0.00008333333 : -0.00008333333
            let outputGain = comp * master
            let sirens = voiceMask & 15, dryVoices = voiceMask & ~15
            var playing = shotMask
            for i in 0..<count {
                let w = SIMD2(noiseL.bipolar(), noiseR.bipolar())
                let anti: Float = (samples & 1 == 0) ? 1e-20 : -1e-20
                pink += 0.11 * (w - pink) + anti
                brown = 0.997 * brown + 0.022 * w + anti
                let a = SIMD2(airL.run(pink.x), airR.run(pink.y)) * airGain

                let talkNoise = murNoise.bipolar()
                let m0 = mur0.run(talkNoise) * (0.45 + talk.x), m1 = mur1.run(talkNoise) * (0.45 + talk.y)
                let m2 = mur2.run(talkNoise) * (0.45 + talk.z), m3 = mur3.run(talkNoise) * (0.45 + talk.w)
                let murmur = SIMD2(m0 + m2 + 0.55 * (m1 + m3), m1 + m3 + 0.55 * (m0 + m2))
                advance(&ballastPhase, 60)
                let grid = wave(ballastPhase) * humWash * 0.04
                let c = brown * rumble + murmur * babble + humLR * grid

                var s = murmur * crowdLR * (0.25 * washActivity.x)
                if windScale > 0.00001 { s += SIMD2(windL.run(pink.x), windR.run(pink.y)) * windScale }
                if weather.x > 0.00001 {
                    rainLP += 0.544 * (w - rainLP) + anti
                    dropLP += 0.408 * (w - dropLP) + anti
                    if rainNoise.unit() < rainRate {
                        let rain = rainNoise.bipolar()
                        if rain > 0 { drops.x = rain } else { drops.y = -rain }
                    }
                    // Only droplets carry the 4 kHz high pass. Keep the continuous
                    // curtain pink and soft so it doesn't mask the spatial transients.
                    let curtain = pink * 0.60 + rainLP * 0.45
                    let splash = (w - dropLP) * (drops * 1.65)
                    s += (splash + curtain * weather.x) * weather.x
                    drops *= 0.976
                }
                if riverOn {
                    riverLP += 0.076 * (pink - riverLP) + anti
                    s += riverScale * (brown + (pink - riverLP))
                }
                if cafeLevel > 0.00001 {
                    advance(&music0, note0 * 0.99769); advance(&music1, note1 * 1.00231)
                    musicLP += 0.111 * ((triangle(music0) + triangle(music1)) * 0.5 - musicLP) + anti
                    s += cafeLR * (murmur * 0.08 + musicLP * 0.07) * cafeLevel
                }
                if barrelLevel > 0.00001 {
                    let impulse: Float = barrelNoise.unit() < barrelRate ? barrelNoise.bipolar() * 5 : 0
                    fireLP += 0.026 * (brown - fireLP) + anti
                    s += fireLR * (SIMD2(crackle.run(impulse), -0.35 * impulse) + fireLP * (0.10 * barrelLevel))
                }

                var fx = hospitalLR * (fxBase > 0.00001 ? wave(2 * ballastPhase) * fxBase : 0)
                var active = dryVoices
                while active != 0 {
                    s += voices.advanced(by: active.trailingZeroBitCount).pointee.sample(weather.z)
                    active &= active &- 1
                }
                active = sirens
                while active != 0 {
                    fx += voices.advanced(by: active.trailingZeroBitCount).pointee.sample(weather.z)
                    active &= active &- 1
                }
                var tails = playing
                while tails != 0 {
                    let index = tails.trailingZeroBitCount, v = shots.advanced(by: index)
                    let signal = v.pointee.sample()
                    if index < 23 { s += signal } else { fx += signal }
                    if v.pointee.kind == .none { playing &= ~(UInt64(1) << index) }
                    tails &= tails &- 1
                }
                if myth.x > 0.00001 {
                    advance(&drone, 41)
                    let tide = (brown * 0.17 + 0.085 * wave(drone)) * myth.x
                    fx += tideLR * chorus.taps(tide * tideGain, chorus0, chorus1, chorus2)
                }
                if stormGain > 0.00001 {
                    advance(&stormPhase, stormHz)
                    fx += stormGain * wave(stormPhase)
                }
                if groanGain > 0.00001 {
                    let metallic = groanL.run(w.x) + groanR.run(w.y)
                    fx += groanLR * (metallic * groanGain * (0.3 + 0.12 * wave(2 * riverPhase)))
                }

                energy += SIMD3(norm2(a), norm2(c), norm2(s))
                var bed = a * gains.x + c * gains.y + s * gains.z
                if duck > 0.00001 {
                    // Broad 1 kHz cut lets the wail read without making the siren itself louder.
                    // Constant-peak biquad at 1,025 Hz / Q 0.60; its output is subtracted only from the bed.
                    let mids = bed * 0.10026562 + duckZ1
                    duckZ1 = 1.7832955 * mids + duckZ2 + anti
                    duckZ2 = -0.10026562 * bed - 0.79946876 * mids - anti
                    bed = bed * duckDry - mids * (0.61 * duck)
                }
                let combined = bed + fx * nearFX
                let mid = (combined.x + combined.y) * 0.5, side = (combined.x - combined.y) * midSide
                let stereoMix = SIMD2(mid + side, mid - side)
                low += cutoff * (stereoMix - low) + anti
                shelf += 0.325 * (low - shelf) + anti
                let dry = shelf + (low - shelf) * highGain
                let send = dry * 0.21 + SIMD2(dry.y, dry.x) * 0.05
                var wet = (comb0.comb(send, 0.79) + comb1.comb(send, 0.77) + comb2.comb(send, 0.80) + comb3.comb(send, 0.81)) * 0.25
                wet = pass1.pass(pass0.pass(wet))
                let input = dry + wet * reverb
                dc = input - dcInput + dc * 0.99895 + anti
                dcInput = input
                power += norm2(dc)
                gate = clip01(gate + gateStep)
                let output = dc * (outputGain * gate * fadeGain)
                left.advanced(by: i).pointee = limit(output.x)
                right.advanced(by: i).pointee = limit(output.y)
                fadeGain += fadeStep
                samples &+= 1
            }
            shotMask = playing
            blockEnergy += energy; blockPower += power
            if metering { busEnergy += energy * gains * gains }
        }
    }
}

private extension CitySoundscape {
    @inline(__always) static func clip01(_ x: Float) -> Float { min(1, max(0, x)) }
    @inline(__always) static func glide(_ from: Float, _ to: Float, _ k: Float) -> Float { from + k * (to - from) }
    @inline(__always) static func ss(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let x = clip01((x - a) / (b - a)); return x * x * (3 - 2 * x)
    }
    @inline(__always) static func coefficient(_ hz: Float) -> Float { 1 - expf(-hz * 0.0001308997) }
    @inline(__always) static func norm2(_ v: SIMD2<Float>) -> Float { (v.x * v.x + v.y * v.y) * 0.5 }
    @inline(__always) static func limit(_ x: Float) -> Float {
        guard x.isFinite else { return 0 }
        let t = x * (1 / 0.8810)
        if abs(t) < 0.3 {
            // tanh's odd polynomial is within 0.02 PCM16 LSB here; keep exact tanh for louder peaks.
            let t2 = t * t
            return x * (1 + t2 * (-0.33333333 + t2 * (0.13333333 - t2 * 0.05396825)))
        }
        return 0.8810 * tanhf(t)
    }
    @inline(__always) static func attenuation(_ d: Float, _ halfW: Float, _ radius: Float = .infinity) -> Float {
        guard d < radius else { return 0 }
        let r = d / max(1, halfW * 0.35)
        return (1 - ss(0.70, 1, d / radius)) / sqrtf(1 + r * r)
    }
    @inline(__always) static func stereo(_ pan: Float, _ width: Float) -> SIMD2<Float> {
        let p = (min(1, max(-1, pan)) * width + 1) * 0.78539816
        return SIMD2(cosf(p), sinf(p))
    }
    @inline(__always) static func advance(_ phase: inout Float, _ hz: Float) {
        phase += hz * (1 / 48_000)
        if phase >= 1 { phase -= 1 }
    }
    @inline(__always) static func wave(_ phase: Float) -> Float {
        // Parabolic sine with a correction term; harmonics are quiet and no library call is needed.
        let t = phase - floorf(phase + 0.5), y = t * (8 - 16 * abs(t))
        return y * (0.775 + 0.225 * abs(y))
    }
    @inline(__always) static func triangle(_ phase: Float) -> Float { 1 - 4 * abs(phase - 0.5) }
    @inline(__always) static func saw(_ phase: Float, _ hz: Float) -> Float {
        let period = max(0.00001, hz / 48_000)
        if phase < period { let x = phase / period - 1; return 2 * phase - 1 + x * x }
        if phase > 1 - period { let x = (phase - 1) / period + 1; return 2 * phase - 1 - x * x }
        return 2 * phase - 1
    }
    @inline(__always) static func fadeCurve(_ frame: Int, _ end: Int) -> Float {
        let x = sinf(1.5707963 * min(1, Float(frame) / Float(end)))
        return x * x
    }
}

extension CitySoundscape.Noise {
    @inline(__always) fileprivate mutating func next() -> UInt64 {
        seed &+= 0x9e37_79b9_7f4a_7c15
        var z = seed
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }
    @inline(__always) fileprivate mutating func unit() -> Float { Float(next() >> 40) * (1 / 16_777_216) }
    @inline(__always) fileprivate mutating func bipolar() -> Float { 2 * unit() - 1 }
}

extension CitySoundscape.Filter {
    @inline(__always) fileprivate mutating func band(_ hz: Float, _ q: Float) {
        let angle = hz * 0.0001308997, alpha = sinf(angle) / (2 * q), a0 = 1 / (1 + alpha)
        b0 = alpha * a0; b1 = 0; b2 = -b0; a1 = -2 * cosf(angle) * a0; a2 = (1 - alpha) * a0
    }
    @inline(__always) fileprivate mutating func run(_ inSample: Float) -> Float {
        let y = b0 * inSample + z1
        guard y.isFinite else { z1 = 0; z2 = 0; return 0 }
        let anti: Float = z1 >= 0 ? -1e-20 : 1e-20
        z1 = b1 * inSample - a1 * y + z2 + anti; z2 = b2 * inSample - a2 * y - anti
        return y
    }
}

extension CitySoundscape.Voice {
    @inline(__always) fileprivate mutating func steer(_ width: Float, _ halfW: Float, _ radius: Float, _ seed: UInt64,
                                                       _ index: Int, _ tune: Bool) {
        let e = target
        if e.kind != .none {
            if kind != e.kind || id != e.seed {
                kind = e.kind; id = e.seed; noise.seed = seed ^ UInt64(e.seed) ^ (UInt64(index) << 32)
            }
            let dist = CitySoundscape.attenuation(e.dist, halfW, radius)
            let doppler = min(1.06, max(0.94, 1 / max(0.1, 1 + e.radial / 80)))
            let freq: Float
            switch kind {
            case .ambulance, .fire: freq = doppler
            case .rotor: freq = 18 * doppler
            case .hum: freq = 90 + 140 * CitySoundscape.clip01(e.speed)
            default: freq = (28 + 6 * min(12, max(0, e.speed))) * doppler
            }
            pitch = pitch == 0 ? freq : CitySoundscape.glide(pitch, freq, 0.00554)
            speed = CitySoundscape.glide(speed, min(12, max(0, e.speed)), 0.01324)
            thermal = CitySoundscape.glide(thermal, CitySoundscape.clip01(e.thermal), 0.01324)
            let nominal = e.kind == .hum ? max(0.03, e.power) : e.level
            gain = CitySoundscape.glide(gain, dist * CitySoundscape.clip01(nominal), 0.01324)
            pan += 0.00830 * (CitySoundscape.stereo(e.pan, width) - pan)
            if tune {
                if kind == .hum { filter.band(1200 + 2800 * CitySoundscape.clip01(e.speed), 1.5) }
                if kind == .vehicle { filter.band(950, 1.2) }
                hiss = CitySoundscape.coefficient(2200 * (0.4 + 0.6 * dist))
            }
        } else {
            gain *= 0.98675
            if gain < 0.00001 { kind = .none; pitch = 0 }
        }
    }
    @inline(__always) fileprivate mutating func sample(_ wet: Float) -> SIMD2<Float> {
        let y: Float
        switch kind {
        case .ambulance, .fire:
            CitySoundscape.advance(&slow, kind == .ambulance ? 0.25 : 1.111111)
            let f = kind == .ambulance ? 1000 + 350 * CitySoundscape.triangle(slow) : (slow < 0.5 ? 960 : 770)
            CitySoundscape.advance(&phase, f * pitch)
            let v = CitySoundscape.wave(phase) + 0.33 * CitySoundscape.wave(3 * phase)
            tone += hiss * (v - tone) + 1e-20
            let reference: Float = kind == .ambulance ? 0.128 : 0.07943
            let siren = min(0.07943, max(-0.07943, reference * tone * gain))
            return siren.isFinite ? pan * siren : .zero
        case .rotor:
            CitySoundscape.advance(&phase, pitch); CitySoundscape.advance(&phase2, 1400 * pitch / 18)
            tone += 0.0322 * (noise.bipolar() - tone) + 1e-20
            y = (tone * (phase < 0.24 ? 0.65 : 0.07) + 0.01 * CitySoundscape.wave(phase2)) * 0.1
        case .hum:
            CitySoundscape.advance(&phase, 60); CitySoundscape.advance(&phase2, pitch)
            let mains = CitySoundscape.wave(phase) + 0.50 * CitySoundscape.wave(2 * phase) + 0.25 * CitySoundscape.wave(3 * phase)
            y = 0.0501 * mains + (0.0631 * filter.run(noise.bipolar()) + 0.0158 * CitySoundscape.wave(phase2)) * thermal
        case .vehicle:
            CitySoundscape.advance(&phase, pitch)
            tone += 0.051 * (CitySoundscape.saw(phase, pitch) - tone) + 1e-20
            let n = noise.bipolar()
            slow += 0.325 * (n - slow) + 1e-20
            y = 0.1585 * tone + min(1, speed * 0.18) * (0.10 * filter.run(n) + 0.05 * wet * (n - slow))
        default: y = 0
        }
        return y.isFinite ? pan * (y * gain) : .zero
    }
}

extension CitySoundscape.Shot {
    @inline(__always) fileprivate mutating func steer() {
        let t = Float(age) / Float(length), next = min(1, Float(age + 32) / Float(length))
        let dst: Float
        switch kind {
        case .thunder:
            pitch = CitySoundscape.coefficient(800 - 680 * t)
            dst = min(1, next * 14) * (1 - next) * (1 - next)
        case .kaijuStep:
            pitch = 32 - 8 * t
            dst = expf(-4.8 * next) * (1 - next)
        case .roar, .shuttle:
            if kind == .shuttle { filter.band(400 + 2000 * t, 1.4) }
            dst = min(1, next * 15) * (1 - next)
        case .golem: dst = expf(-4.8 * next) * (1 - next)
        case .ferry:
            dst = min(1, next / 0.09375) * (1 - 0.25 * CitySoundscape.ss(0.094, 0.219, next)) * (1 - CitySoundscape.ss(0.625, 1, next))
        case .link: dst = 0.5 - 0.5 * cosf(6.2831853 * next)
        case .horn, .brake: dst = min(1, next * 48) * (1 - CitySoundscape.ss(0.45, 1, next))
        case .step:
            second.band(900 - 500 * t, 1)
            dst = expf(-4.0 * next) * (1 - next)
        default: dst = expf(-5.0 * next) * (1 - next)
        }
        delta = (dst - env) / 32
    }
    @inline(__always) fileprivate mutating func sample() -> SIMD2<Float> {
        if delay > 0 { delay -= 1; return .zero }
        let n = noise.bipolar()
        let y: Float
        switch kind {
        case .step:
            CitySoundscape.advance(&p, 120)
            let attack = min(1, Float(age) / 96)
            let asphalt = attack * ((age < 480 ? filter.run(n) * Float(480 - age) * (2.2 / 480) : 0)
                + (age < 1440 ? CitySoundscape.wave(p) * (0.56 - Float(age) * (0.56 / 1440)) : 0))
            let grain = age < 2880 && age % 206 < 48 ? Float(48 - age % 206) * (1 / 48) : 0
            low += 0.279 * (n - low) + 1e-20
            let snowCrunch = (n - low) * grain * 1.8, splash = second.run(n) * 3
            y = CitySoundscape.glide(CitySoundscape.glide(asphalt, splash, wet), snowCrunch, snow)
        case .clink:
            CitySoundscape.advance(&p, 2100); CitySoundscape.advance(&q, 3400); CitySoundscape.advance(&r, 5200)
            y = CitySoundscape.wave(p) * 0.5 + CitySoundscape.wave(q) * 0.28 + CitySoundscape.wave(r) * 0.22
        case .brake:
            CitySoundscape.advance(&q, 7)
            CitySoundscape.advance(&p, 3100 + 300 * CitySoundscape.wave(q))
            y = CitySoundscape.wave(p)
        case .horn, .ferry:
            let ferry = kind == .ferry
            let f0: Float = ferry ? 98 : 415, f1: Float = ferry ? 147 : 440
            CitySoundscape.advance(&p, f0); CitySoundscape.advance(&q, f1)
            let signal: Float = ferry ? CitySoundscape.saw(p, f0) + CitySoundscape.saw(q, f1)
                : (p < 0.5 ? 1 : -1) + (q < 0.5 ? 1 : -1)
            low += (ferry ? 0.0875 : 0.189) * (0.5 * signal - low) + 1e-20
            y = low
        case .shuttle: y = filter.run(n) * 3
        case .thunder:
            brown = 0.997 * brown + 0.04 * n + 1e-20
            low += pitch * (brown - low) + 1e-20
            y = min(1.18, max(-1.18, low * 2.4))
        case .link:
            CitySoundscape.advance(&p, pitch); y = CitySoundscape.wave(p)
        case .rifle:
            CitySoundscape.advance(&p, 90)
            low += pitch * ((age < 384 ? n : 0) - low) + 1e-20
            y = 1.8 * low + 0.64 * CitySoundscape.wave(p)
        case .kaijuStep:
            CitySoundscape.advance(&p, pitch)
            low += 0.01945 * (n - low) + 1e-20
            y = 0.9 * CitySoundscape.wave(p) + 0.75 * low
        case .roar:
            CitySoundscape.advance(&p, 70)
            let x = CitySoundscape.saw(p, 70) + 0.3 * n
            y = 1.5 * filter.run(x) + second.run(x) + 0.15 * x
        case .golem:
            CitySoundscape.advance(&p, 140); CitySoundscape.advance(&q, 260); CitySoundscape.advance(&r, 410)
            y = 0.50 * CitySoundscape.wave(p) + 0.28 * CitySoundscape.wave(q) + 0.22 * CitySoundscape.wave(r)
                + (age % 601 < 46 ? 0.24 * n : 0)
        case .none: return .zero
        }
        age += 1
        if age >= length { kind = .none }
        env = max(0, env + delta)
        return y.isFinite ? pan * (y * gain * env) : .zero
    }
}

extension CitySoundscape.Delay {
    @inline(__always) fileprivate mutating func comb(_ input: SIMD2<Float>, _ feedback: Float) -> SIMD2<Float> {
        let ptr = data.advanced(by: index), y = ptr.pointee
        damp += 0.62 * (y - damp)
        let anti: Float = index & 1 == 0 ? 1e-20 : -1e-20
        ptr.pointee = input + damp * feedback + anti
        index += 1; if index == count { index = 0 }
        return y
    }
    @inline(__always) fileprivate mutating func pass(_ input: SIMD2<Float>) -> SIMD2<Float> {
        let ptr = data.advanced(by: index), y = ptr.pointee
        let anti: Float = index & 1 == 0 ? 1e-20 : -1e-20
        ptr.pointee = input + 0.5 * y + anti
        index += 1; if index == count { index = 0 }
        return y - input
    }
    @inline(__always) fileprivate mutating func taps(_ input: SIMD2<Float>, _ a: Int, _ b: Int, _ c: Int) -> SIMD2<Float> {
        let x = data.advanced(by: (index - a) & 2047).pointee
        let y = data.advanced(by: (index - b) & 2047).pointee
        let z = data.advanced(by: (index - c) & 2047).pointee
        data.advanced(by: index).pointee = input
        index = (index + 1) & 2047
        return input * 0.68 + SIMD2(x.x + y.y, y.x + x.y) * 0.10 + z * 0.12
    }
}
// MARK: end audio-thread

extension CitySoundscape {
    enum Regime: String, CaseIterable, Sendable, Codable {
        case province, city
        case streetBusyDay = "street-busy-day"
        case winterNightRain = "winter-night-rain"
        case winterNightSnow = "winter-night-snow"
        case outbreakHospital = "outbreak-hospital"
        case kaijuStorm = "kaiju-storm"
        case zoomSweep = "zoom-sweep"

        var duration: Double { self == .zoomSweep ? 6 : 5 }
        var arguments: [String] {
            switch self {
            case .province: ["--city-camera-scale", "0.7", "--city-t", "0.55", "--city-weather", "clear"]
            case .city: ["--city-camera-scale", "1.8", "--city-t", "0.45", "--city-weather", "clear"]
            case .streetBusyDay: ["--city-camera-scale", "5.5", "--city-t", "0.36", "--city-scenario", "leisure", "--city-focus-live", "cafe"]
            case .winterNightRain: ["--city-day-of-year", "330", "--city-t", "0.93", "--city-weather", "rain", "--city-air-celsius", "5", "--city-camera-scale", "4.5"]
            case .winterNightSnow: ["--city-day-of-year", "20", "--city-t", "0.93", "--city-weather", "clear", "--city-camera-scale", "4.5"]
            case .outbreakHospital: ["--city-fantasy", "zombies", "--city-focus-live", "hospital", "--city-camera-scale", "4.5"]
            case .kaijuStorm: ["--city-fantasy", "kaiju-beam", "--city-weather", "storm", "--city-camera-scale", "3"]
            case .zoomSweep: ["--city-t", "0.55", "--city-weather", "clear"]
            }
        }
        func scale(at time: Double, duration: Double) -> CGFloat {
            switch self {
            case .province: 0.7
            case .city: 1.8
            case .streetBusyDay: 5.5
            case .winterNightRain, .winterNightSnow, .outbreakHospital: 4.5
            case .kaijuStorm: 3
            case .zoomSweep: 0.6 * pow(8 / 0.6, min(1, max(0, time / max(duration, 1.0 / 12))))
            }
        }

        var gate: Gate {
            switch self {
            case .province: Gate(rms: -42 ... -34, centroidBelow: 1500)
            case .city: Gate(rms: -32 ... -26)
            case .streetBusyDay: Gate(rms: -23 ... -17, crestAtLeast: 10, correlationAtMost: 0.85)
            case .winterNightRain: Gate(rainAtLeast: 0.6, snowAtMost: 0.1, highAirAtLeast: 0.40)
            case .winterNightSnow: Gate(snowAtLeast: 0.66, highAirAtMostFractionOfRain: 0.5)
            case .outbreakHospital: Gate(respondingAbove: 0.5, wail: 0.20...0.30)
            case .kaijuStorm: Gate(subAtLeast: 0.20)
            case .zoomSweep: Gate(firstWindowAtMost: -34, sweepToleranceDB: 1.5)
            }
        }
    }

    struct Gate: Sendable, Codable {
        var peakAtMost = -1.0, absoluteDCBelow = 1e-3, realtimeAtLeast = 50.0
        var rms: ClosedRange<Double>?
        var centroidBelow: Double?, crestAtLeast: Double?, correlationAtMost: Double?
        var rainAtLeast: Double?, snowAtMost: Double?, snowAtLeast: Double?
        var highAirAtLeast: Double?, highAirAtMostFractionOfRain: Double?
        var respondingAbove: Double?, wail: ClosedRange<Double>?, subAtLeast: Double?
        var firstWindowAtMost: Double?, sweepToleranceDB: Double?

        func failures(_ m: Metrics, rain: Metrics? = nil) -> [String] {
            var failures: [String] = []
            if m.peakDBFS > peakAtMost { failures.append("peakDBFS > \(peakAtMost)") }
            if abs(m.dcOffset) >= absoluteDCBelow { failures.append("abs(dcOffset) >= \(absoluteDCBelow)") }
            if m.realtimeFactor < realtimeAtLeast { failures.append("realtimeFactor < \(realtimeAtLeast)") }
            if let rms, !rms.contains(m.rmsDBFS) { failures.append("rmsDBFS outside \(rms)") }
            if let centroidBelow, m.spectralCentroidHz >= centroidBelow { failures.append("spectralCentroidHz >= \(centroidBelow)") }
            if let crestAtLeast, m.crestDB < crestAtLeast { failures.append("crestDB < \(crestAtLeast)") }
            if let correlationAtMost, m.stereoCorrelation > correlationAtMost { failures.append("stereoCorrelation > \(correlationAtMost)") }
            if let rainAtLeast, m.scene.rain < rainAtLeast { failures.append("scene.rain < \(rainAtLeast)") }
            if let snowAtMost, m.scene.snow > snowAtMost { failures.append("scene.snow > \(snowAtMost)") }
            if let snowAtLeast, m.scene.snow < snowAtLeast { failures.append("scene.snow < \(snowAtLeast)") }
            if let highAirAtLeast, m.bandEnergyShares.highAir < highAirAtLeast { failures.append("high + air share < \(highAirAtLeast)") }
            if let fraction = highAirAtMostFractionOfRain, let rain, m.bandEnergyShares.highAir > fraction * rain.bandEnergyShares.highAir {
                failures.append("high + air share > \(fraction) × rain")
            }
            if let respondingAbove, m.scene.ambulanceResponding <= respondingAbove { failures.append("ambulance responding <= \(respondingAbove)") }
            if let wail, !wail.contains(m.wailModulationHz) || m.wailModulationDepthHz < 35 {
                failures.append("600–1400 Hz wail modulation missing or outside \(wail)")
            }
            if let subAtLeast, m.bandEnergyShares.sub < subAtLeast { failures.append("sub share < \(subAtLeast)") }
            if let firstWindowAtMost, (m.rmsSeries.first ?? 0) > firstWindowAtMost {
                failures.append("first rmsSeries window > \(firstWindowAtMost)")
            }
            if let sweepToleranceDB, let dip = CitySoundscape.sweepDip(m.rmsSeries), dip > sweepToleranceDB {
                failures.append("rmsSeries falls \(dip) dB below an earlier window")
            }
            return failures
        }
    }

    struct Metrics: Codable, Sendable {
        struct Bands: Codable, Sendable {
            var sub = 0.0, low = 0.0, mid = 0.0, high = 0.0, air = 0.0
            var highAir: Double { high + air }
        }
        struct SceneStats: Codable, Sendable {
            var rain = 0.0, snow = 0.0, ambulanceResponding = 0.0
        }
        var peakDBFS = -200.0, rmsDBFS = -200.0, crestDB = 0.0, dcOffset = 0.0, stereoCorrelation = 0.0
        var bandEnergyShares = Bands(), spectralCentroidHz = 0.0, rmsSeries: [Double] = []
        var realtimeFactor = 0.0, sha256 = ""
        var wailModulationHz = 0.0, wailModulationDepthHz = 0.0
        var scene = SceneStats()
    }
    struct Rendered: Sendable {
        let wav: Data
        let metrics: Metrics
        /// Linear RMS before the shared low-pass, reverb and master; air, city and street respectively.
        let busRMS: SIMD3<Double>
    }
    struct QAEntry: Codable, Sendable {
        let regime: Regime, wav: String, json: String
        let metrics: Metrics, gate: Gate, failures: [String]
    }

    private struct AudioPointers: @unchecked Sendable {
        let dsp: UnsafeMutablePointer<DSP>
        let slots: UnsafeMutablePointer<Slot>
        let state: UnsafeMutablePointer<Atomic<UInt32>>
    }

    /// A single consumer shared by the AVAudioSourceNode and offline renderer.
    final class Offline {
        private let bridge = Bridge()
        private let dsp = UnsafeMutablePointer<DSP>.allocate(capacity: 1)
        private let left = UnsafeMutablePointer<Float>.allocate(capacity: 512)
        private let right = UnsafeMutablePointer<Float>.allocate(capacity: 512)
        init(fadeFrames: Int = 1) { dsp.initialize(to: DSP(fadeFrames: fadeFrames, metering: true)) }
        deinit {
            dsp.pointee.release(); dsp.deinitialize(count: 1); dsp.deallocate()
            left.deallocate(); right.deallocate()
        }
        func publish(_ slot: Slot) { bridge.publish(slot) }
        func resetMeters() { dsp.pointee.busEnergy = .zero }
        func busRMS(frames: Int) -> SIMD3<Double> {
            let e = dsp.pointee.busEnergy / Float(max(1, frames))
            return SIMD3(sqrt(Double(e.x)), sqrt(Double(e.y)), sqrt(Double(e.z)))
        }
        func render(frames: Int, _ consume: (UnsafePointer<Float>, UnsafePointer<Float>, Int) -> Void) {
            var remaining = frames
            while remaining > 0 {
                let n = min(512, remaining)
                DSP.render(dsp, bridge.slots, bridge.state, n, left, right)
                consume(UnsafePointer(left), UnsafePointer(right), n)
                remaining -= n
            }
        }
    }

    /// Calls the world source in chronological order, once per 4,000 samples (12 Hz).
    /// Negative times are minimum preroll. The hospital take starts on dispatch:
    /// the crew must walk to the bay before there is a siren to record.
    static func renderOffline(regime: Regime, duration: Double? = nil, preroll: Double = 4,
                              sceneAt: (Double) throws -> Slot) rethrows -> Rendered {
        let requested = duration ?? regime.duration
        let frames = Int(max(1, min(48_000 * 600, (requested.isFinite ? requested : regime.duration) * 48_000)).rounded())
        let preFrames = min(7200, max(0, Int(preroll * 12))) * 4000
        let offline = Offline(fadeFrames: preFrames > 0 ? 144_000 : 1)
        let clock = ContinuousClock()
        var renderTime = Duration.zero, stats = Metrics.SceneStats()
        var pcm = [Int16](); pcm.reserveCapacity(frames * 2)
        var dither = Noise(seed: 0x4347_4357_4156)
        var i = -preFrames, source = i
        while i < frames {
            var slot = try sceneAt(Double(source) / 48_000)
            slot.scene.fadeID = 0
            // Slot.add sorts responders first. Continue the same simulation and
            // DSP through turnout, bounded by one take so a missing response
            // still reaches the ordinary QA gates rather than waiting forever.
            if i == 0, regime == .outbreakHospital, source < frames,
               slot.scene.emitters == 0 || slot.emitters.0.kind != .ambulance {
                i -= 4000
            }
            let count = i < 0 ? min(4000, -i) : min(4000, frames - i)
            if i == 0 { offline.resetMeters() }
            if i >= 0 {
                stats.rain += Double(slot.scene.rain) * Double(count) / Double(frames)
                stats.snow += Double(slot.scene.snow) * Double(count) / Double(frames)
                let emitters = slot.scene.emitters
                withUnsafeBytes(of: &slot.emitters) { raw in
                    let base = raw.baseAddress!.assumingMemoryBound(to: Emitter.self)
                    for j in 0..<emitters {
                        let e = base.advanced(by: j).pointee
                        if e.kind == .ambulance { stats.ambulanceResponding = max(stats.ambulanceResponding, Double(e.level)) }
                    }
                }
            }
            offline.publish(slot)
            let start = clock.now
            var copyTime = Duration.zero
            offline.render(frames: count) { l, r, n in
                if i >= 0 {
                    let copying = clock.now
                    for j in 0..<n {
                        pcm.append(WAVWriter.quantize(l.advanced(by: j).pointee, &dither))
                        pcm.append(WAVWriter.quantize(r.advanced(by: j).pointee, &dither))
                    }
                    copyTime += copying.duration(to: clock.now)
                }
            }
            if i >= 0 { renderTime += start.duration(to: clock.now) - copyTime }
            source += count
            i += count
        }
        let wav = WAVWriter.encode(pcm)
        let timing = renderTime.components
        let seconds = Double(timing.seconds) + Double(timing.attoseconds) * 1e-18
        var metrics = measure(pcm, wail: regime == .outbreakHospital)
        metrics.scene = stats
        metrics.realtimeFactor = Double(frames) / 48_000 / max(1e-9, seconds)
        metrics.sha256 = SHA256.hash(data: wav).map { String(format: "%02x", $0) }.joined()
        return Rendered(wav: wav, metrics: metrics, busRMS: offline.busRMS(frames: frames))
    }

    @discardableResult
    static func writeQA(_ runs: [(Regime, Rendered)], to directory: URL) throws -> [QAEntry] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let rain = runs.first { $0.0 == .winterNightRain }?.1.metrics
        var index = [QAEntry]()
        for (regime, run) in runs {
            let wav = "\(regime.rawValue).wav", json = "\(regime.rawValue).json", gate = regime.gate
            try run.wav.write(to: directory.appendingPathComponent(wav), options: .atomic)
            try encoder.encode(run.metrics).write(to: directory.appendingPathComponent(json), options: .atomic)
            index.append(QAEntry(regime: regime, wav: wav, json: json, metrics: run.metrics, gate: gate,
                                 failures: gate.failures(run.metrics, rain: rain)))
        }
        try encoder.encode(index).write(to: directory.appendingPathComponent("index.json"), options: .atomic)
        return index
    }

    enum WAVWriter {
        fileprivate static func quantize(_ x: Float, _ noise: inout Noise) -> Int16 {
            // Two independent uniforms produce ±1 LSB TPDF. The soft ceiling leaves >0.1 dB of headroom.
            let sample = x * 32_768 + noise.unit() - noise.unit()
            return Int16(clamping: Int(sample.rounded()))
        }
        static func encode(_ pcm: [Int16]) -> Data {
            let bytes = UInt32(pcm.count * 2)
            var wav = Data()
            wav.reserveCapacity(44 + Int(bytes))
            func word<T: FixedWidthInteger>(_ x: T) {
                var little = x.littleEndian
                withUnsafeBytes(of: &little) { wav.append(contentsOf: $0) }
            }
            wav.append(contentsOf: "RIFF".utf8); word(UInt32(36) + bytes)
            wav.append(contentsOf: "WAVEfmt ".utf8); word(UInt32(16))
            word(UInt16(1)); word(UInt16(2)); word(UInt32(48_000)); word(UInt32(192_000))
            word(UInt16(4)); word(UInt16(16))
            wav.append(contentsOf: "data".utf8); word(bytes)
            #if _endian(little)
            pcm.withUnsafeBytes { wav.append(contentsOf: $0) }
            #else
            for sample in pcm { word(sample) }
            #endif
            return wav
        }
    }

    static func sweepDip(_ values: [Double]) -> Double? {
        guard var high = values.first else { return nil }
        var dip = 0.0
        for x in values { high = max(high, x); dip = max(dip, high - x) }
        return dip
    }

    private static func measure(_ pcm: [Int16], wail: Bool) -> Metrics {
        var m = Metrics()
        let n = pcm.count / 2, window = 24_000
        guard n > 0 else { return m }
        var p = 0.0, ll = 0.0, rr = 0.0, lr = 0.0, sumL = 0.0, sumR = 0.0, block = 0.0, count = 0
        for i in 0..<n {
            let l = Double(pcm[2 * i]) / 32_768, r = Double(pcm[2 * i + 1]) / 32_768
            let energy = l * l + r * r
            p = max(p, abs(l), abs(r))
            ll += l * l; rr += r * r; lr += l * r; sumL += l; sumR += r
            block += energy; count += 1
            if count == window || i == n - 1 {
                m.rmsSeries.append(10 * log10(max(1e-20, block / (2 * Double(count)))))
                count = 0; block = 0
            }
        }
        let frames = Double(n)
        m.peakDBFS = 20 * log10(max(1e-10, p))
        m.rmsDBFS = 10 * log10(max(1e-20, (ll + rr) / (2 * frames)))
        m.crestDB = m.peakDBFS - m.rmsDBFS
        m.dcOffset = (abs(sumL) >= abs(sumR) ? sumL : sumR) / frames
        let acL = max(0, ll - sumL * sumL / frames), acR = max(0, rr - sumR * sumR / frames)
        m.stereoCorrelation = (lr - sumL * sumR / frames) / sqrt(max(1e-20, acL * acR))
        measureSpectrum(pcm, wail: wail, result: &m)
        return m
    }

    /// Welch estimate of stereo power (not the mono sum, which can cancel spatialized sound).
    private static func measureSpectrum(_ pcm: [Int16], wail: Bool, result: inout Metrics) {
        let n = 4096, hop = 2048, frames = pcm.count / 2
        let binHz = 48_000 / Double(n), tau = 2 * Double.pi / Double(n)
        let window = (0..<n).map { (0.5 - 0.5 * cos(tau * Double($0))) / 32_768 }
        let rot = (0..<(n / 2)).map { SIMD2(cos(tau * Double($0)), -sin(tau * Double($0))) }
        var bins = [SIMD2<Double>](repeating: .zero, count: n)
        var reversal = [Int](repeating: 0, count: n)
        for i in 1..<n { reversal[i] = (reversal[i >> 1] >> 1) | ((i & 1) * (n / 2)) }
        var bands = Metrics.Bands(), total = 0.0, weighted = 0.0, centroids = [Double]()
        for start in stride(from: 0, to: max(1, frames - n + 1), by: hop) {
            for i in 0..<n {
                let frame = start + i
                bins[reversal[i]] = frame < frames
                    ? SIMD2(Double(pcm[2 * frame]), Double(pcm[2 * frame + 1])) * window[i] : .zero
            }
            var size = 2
            while size <= n {
                let half = size / 2
                for i in stride(from: 0, to: n, by: size) {
                    for j in 0..<half {
                        let a = bins[i + j], b = bins[i + j + half], w = rot[j * (n / size)]
                        let v = SIMD2(b.x * w.x - b.y * w.y, b.x * w.y + b.y * w.x)
                        bins[i + j] = a + v; bins[i + j + half] = a - v
                    }
                }
                size *= 2
            }
            var siren = 0.0, sirenWeighted = 0.0
            for k in 1..<(n / 2) {
                let a = bins[k], b = bins[n - k]
                let e = (a.x * a.x + a.y * a.y + b.x * b.x + b.y * b.y) * 0.5, f = Double(k) * binHz
                total += e; weighted += e * f
                switch f {
                case ..<60: bands.sub += e
                case ..<250: bands.low += e
                case ..<2000: bands.mid += e
                case ..<8000: bands.high += e
                default: bands.air += e
                }
                if wail, f >= 600, f <= 1400 { siren += e; sirenWeighted += e * f }
            }
            if wail { centroids.append(sirenWeighted / max(1e-20, siren)) }
        }
        if total > 0 {
            result.bandEnergyShares = .init(sub: bands.sub / total, low: bands.low / total, mid: bands.mid / total,
                                            high: bands.high / total, air: bands.air / total)
            result.spectralCentroidHz = weighted / total
        }
        if wail, centroids.count > 16 {
            // Least-squares sinusoid with an intercept, so clips shorter than integer
            // multiples of the siren period do not bias the peak frequency.
            let count = Double(centroids.count), mean = centroids.reduce(0, +) / count
            var best = 0.0
            for hundredths in 12...48 {
                let freq = Double(hundredths) / 100, dt = Double(hop) / 48_000
                var c = 0.0, s = 0.0, cc = 0.0, ss = 0.0, cs = 0.0, cy = 0.0, sy = 0.0
                for (i, y) in centroids.enumerated() {
                    let angle = 2 * Double.pi * freq * Double(i) * dt, a = cos(angle), b = sin(angle)
                    c += a; s += b; cc += a * a; ss += b * b; cs += a * b
                    cy += a * (y - mean); sy += b * (y - mean)
                }
                cc -= c * c / count; ss -= s * s / count; cs -= c * s / count
                let determinant = max(1e-9, cc * ss - cs * cs)
                let a = (ss * cy - cs * sy) / determinant, b = (cc * sy - cs * cy) / determinant
                let explained = a * cy + b * sy
                if explained > best {
                    best = explained
                    result.wailModulationHz = freq
                    result.wailModulationDepthHz = hypot(a, b)
                }
            }
        }
    }

    @MainActor final class Engine {
        static let shared = Engine()
        private let bridge = Bridge()
        private let audio = AVAudioEngine()
        private let dsp = UnsafeMutablePointer<DSP>.allocate(capacity: 1)
        private let source: AVAudioSourceNode
        private var tracker = Tracker()
        private var lastSlot = Slot()
        private var owner: UUID?
        private var pause: Task<Void, Never>?
        private var settings = Preferences(enabled: false)
        private var requested = false, started = false
        private var observer: NSObjectProtocol?

        private init() {
            let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
            dsp.initialize(to: DSP(fadeFrames: 144_000, metering: false))
            source = Self.makeSource(format, AudioPointers(dsp: dsp, slots: bridge.slots, state: bridge.state))
            audio.attach(source)
            audio.connect(source, to: audio.mainMixerNode, format: format)
            observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: audio, queue: nil) {
                [weak self] _ in Task { @MainActor in self?.configurationChanged() }
            }
        }
        // The process-wide engine deliberately retains the callback pointers for its whole lifetime.
        private nonisolated static func makeSource(_ format: AVAudioFormat, _ p: AudioPointers) -> AVAudioSourceNode {
            AVAudioSourceNode(format: format) { silence, _, frames, output in
                let buffers = UnsafeMutableAudioBufferListPointer(output)
                guard buffers.count == 2,
                      let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                      let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) else {
                    silence.pointee = true
                    return kAudio_ParamError
                }
                DSP.render(p.dsp, p.slots, p.state, Int(frames), left, right)
                return noErr
            }
        }

        func update(owner id: UUID, live: Bool, prefs: Preferences) {
            if live { owner = id } else if owner != id { return }
            settings = prefs
            let wanted = live && prefs.enabled && prefs.volume > 0
            if wanted && !requested {
                pause?.cancel(); pause = nil
                tracker.restartFade(seconds: started ? 1 : 3)
                applyFadeToken()
            }
            requested = wanted
            lastSlot.scene.volume = wanted ? prefs.gain : 0
            bridge.publish(lastSlot)
            if wanted {
                start()
            } else if audio.isRunning && pause == nil {
                pause = Task { @MainActor [weak self] in
                    // 250 ms ramp, then one full second of silence before releasing the device.
                    do { try await Task.sleep(for: .milliseconds(1250)) } catch { return }
                    guard let self, !self.requested else { return }
                    self.audio.pause()
                    self.pause = nil
                }
            }
            if !live { owner = nil }
        }
        func publish(owner: UUID, frame: CityFrameState, scape: CityScape, camera: CityCamera,
                     viewport: CGSize, night: Double) {
            guard self.owner == owner, requested else { return }
            lastSlot = Scene.make(frame: frame, scape: scape, camera: camera, viewport: viewport,
                                  night: night, prefs: settings, tracker: &tracker)
            bridge.publish(lastSlot)
        }
        private func applyFadeToken() {
            lastSlot.scene.events = 0
            let slot = tracker.finish(&lastSlot)
            lastSlot = slot
        }
        private func configurationChanged() {
            guard requested else { return }
            tracker.restartFade(seconds: 1)
            applyFadeToken()
            bridge.publish(lastSlot)
            start()
        }
        private func start() {
            guard requested, !audio.isRunning else { return }
            audio.prepare()
            do { try audio.start(); started = true }
            catch { NSLog("City sound output unavailable: %@", error.localizedDescription) }
        }
    }
}
