import CoreGraphics
import SwiftUI

struct RGB: Equatable, Sendable {
    let r, g, b: Double
    static func mix(_ a: RGB, _ b: RGB, _ t: Double) -> RGB { RGB(r: a.r + (b.r - a.r) * t, g: a.g + (b.g - a.g) * t, b: a.b + (b.b - a.b) * t) }
    var color: Color { Color(red: unit(r / 255), green: unit(g / 255), blue: unit(b / 255)) } }

struct CityPaletteFrame: Equatable, Sendable { let key: Int, sample: CityPalette.Sample }

/// W38 quantized weather render key (§3.3): the only way cached renderers see weather.
struct Grade: Hashable, Sendable {
    let bits: UInt16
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
    /// Plate-relevant mask (`o`, `w`, `f`).
    var plate: UInt16 { bits & 0x303F }
    /// Schmitt-quantized commit toward raw [0,1] inputs: a field moves only once its value clears the level by ±0.65 step.
    func approach(_ o: Double, _ w: Double, _ s: Double, _ k: Double, _ d: Double, _ f: Double) -> Grade {
        func step(_ n: Int, _ x: Double) -> UInt16 {
            let v = min(max(x, 0), 1) * Double(Self.levels[n] - 1), cur = level(n)
            return UInt16(abs(v - Double(cur)) > 0.65 ? Int(v.rounded()) : cur) << Self.shifts[n] }
        return Grade(bits: step(0, o) | step(1, w) | step(2, s) | step(3, k) | step(4, d) | step(5, f)) }
    /// Legacy binary fixtures: storm → full overcast and full wet glint.
    static func legacy(storm: Bool, rain: Bool) -> Grade { storm ? Grade(o: 11, w: 3, s: 0, k: 0, d: 0, f: 0) : rain ? Grade(o: 11, w: 2, s: 0, k: 0, d: 0, f: 0) : .clear } }

/// W38 one climate/atmosphere value driving every weather-facing system (§5.1).
struct CityAtmosphere: Equatable, Sendable {
    var dayOfYear = CityPalette.midsummer, sunPeak = 1.0, tempC = 22.0, coldness = 0.0, overcast = 0.0, cloud = 0.12, storm = 0.0
    var precip = 0.0, ash = 0.0, wetness = 0.0, snowCover = 0.0, dread = 0.0, strikeRate = 0.0, autumn = 0.0, dormant = 0.0
    var wind = SIMD2<Double>(0.6, 0.25), grade = Grade.clear
    var liquid: Double { precip * (1 - coldness) }
    var frozen: Double { precip * coldness }
    var frost: Double { let x = max(0, -tempC) / 8; return x / (1 + x) }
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
    static let inks = [0x8FA9B4, 0x8FA9B4, 0x8FA9B4, 0xC3D0D8, 0xF4F7FB, 0x2A2630, 0xFF8A3D]
    static let alpha = [0.55, 0.40, 0.25, 0.70, 0.92, 0.80, 0.95]
    var bins = Array(repeating: Path(), count: 7)
}
enum PrecipKernel {
    static let tile = 12.0, column = 18.0, maxParticles = 1_200
    private static let seeds: [SIMD4<Double>] = (0..<maxParticles).map { j in
        var rng = SplitMix64(state: 0x5EED ^ UInt64(j))
        func unit() -> Double { Double(rng.next() >> 11) * 0x1p-53 }
        return SIMD4(unit(), unit(), unit(), unit()) }
    static func drift(h: Double, t: Double, wind: SIMD2<Double>, carry: Double, sway: Double) -> SIMD2<Double> {
        let f = 0.35 + 0.45 * h, s = sway * sin(2 * .pi * (f * t + h))
        return wind * (carry * t) + SIMD2(s, -0.5 * s) }
    static func visible(_ p: CGPoint, z: CGFloat, field: WorldField) -> Bool {
        field.roofHeight(p.x + 1, p.y + 1) <= z + 1.236 &&
        field.roofHeight(p.x + 2.5, p.y + 2.5) <= z + 3.09 &&
        field.roofHeight(p.x + 4.5, p.y + 4.5) <= z + 5.562 }
    static func morph(_ seed: Double, _ coldness: Double) -> Double {
        Curve.ss(0.6 * seed - 0.05, 0.6 * seed + 0.35, coldness) }
    static func emit(time: TimeInterval, atmosphere a: CityAtmosphere, window: CGRect, field: WorldField,
                     _ emit: (CGPoint, CGFloat, CGFloat, Double, Bool, Bool, Double, Double) -> Void) {
        let density = 1.6 * a.precip + 0.5 * a.ash
        guard density > 0, !window.isNull, !window.isEmpty, window.width.isFinite, window.height.isFinite else { return }
        let x0 = Int(floor(window.minX / tile)), x1 = Int(ceil(window.maxX / tile))
        let y0 = Int(floor(window.minY / tile)), y1 = Int(ceil(window.maxY / tile))
        let rows = y1 - y0, cols = x1 - x0, tiles = rows * cols
        guard tiles > 0 else { return }
        let stride = max(1, (tiles + maxParticles - 1) / maxParticles)
        let tileCount = (tiles + stride - 1) / stride
        let count = min(maxParticles / tileCount, Int(min(Double(maxParticles), density * tile * tile).rounded()))
        guard count > 0 else { return }
        let ashShare = 0.5 * a.ash / density
        for slot in Swift.stride(from: 0, to: tiles, by: stride) {
            let x = Double(x0 + slot % cols) * tile, y = Double(y0 + slot / cols) * tile
            for j in 0..<count {
                let seed = seeds[j], h = seed.w, ash = h >= 1 - ashShare
                let m = morph(h, a.coldness), carry = ash ? 5 : 2 + 4 * m
                let velocity = ash ? 0.7 : (m < 0.5 ? 9 - 8 * m : 5 - 7.8 * (m - 0.5))
                let d = drift(h: h, t: time, wind: a.wind, carry: carry, sway: ash ? 0.2 : 0.35 * m)
                let p = CGPoint(x: x + Motion.cycle(seed.x * tile + d.x, period: tile),
                                y: y + Motion.cycle(seed.y * tile + d.y, period: tile))
                let floor = field.roofHeight(p.x, p.y), cell = field.index(p)
                let ember = ash && h > 0.985 - 0.05 * Double(Curve.phi(cell.map { LogByte.decode(field.fire[$0]) } ?? 0))
                let fall = ember && cell.map({ field.fire[$0] > 0 }) == true ? -0.4 : velocity
                let z = floor + max(0, column - floor) * (1 - Motion.cycle(seed.z + fall * time / column, period: 1))
                guard visible(p, z: z, field: field) else { continue }
                let heat = cell.map { Double(field.columnHeat($0)) } ?? 0
                let cold = CityAtmosphere.coldness(tempC: a.tempC + 16 * heat * Curve.ss(6, 0, Double(z - floor)))
                let local = morph(h, cold)
                emit(p, z, floor, local, ash, ember, h, 9 - 7.9 * local)
            } } }
}
enum CityPalette {
    struct Sample: Equatable, Sendable {
        let t: Double, skyTop, skyHorizon: RGB
        let tintAmount, night, dayAmount, sunProgress, sunOpacity: Double
        var moonOpacity: Double { 1 - sunOpacity } }
    nonisolated(unsafe) static var pinnedDayFraction: Double?
    static let surfaceDaylightLift = 0.82
    /// USNO low-precision sun from UTC: sunrise 0.25, noon 0.5, sunset 0.75, independent of the Mac's zone and DST.
    static func solarDayFraction(_ date: Date, latitude: Double = 44.563, longitude: Double = -69.662) -> Double { solarGeometry(date, latitude: latitude, longitude: longitude).t }
    /// W38 season pin; pinned fixtures and demo mode default to June 21 (doy 172) so W37 lighting is reproduced exactly.
    nonisolated(unsafe) static var pinnedDayOfYear: Double?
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
    static func nightify(_ c: RGB, night: Double) -> RGB {
        let dark = RGB(r: c.r * 0.17 + 10, g: c.g * 0.20 + 16, b: c.b * 0.25 + 38)
        return .mix(c, dark, pow(unit(night), 1.35) * 0.98) }
    static func surface(day: RGB, night: RGB, sample: Sample, nightAttenuation: Double = 1, daylightLift: Double = surfaceDaylightLift) -> RGB {
        let base = RGB.mix(.mix(night, day, daylightLift), night, sample.night)
        let tint = RGB.mix(base, sample.skyHorizon, sample.tintAmount * 0.25 * (1 - sample.night))
        return nightify(tint, night: sample.night * sample.night * 0.65 * nightAttenuation) } }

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
        if plot.node.status == .unknown { return .unknown }
        if slot == 0, plot.mode != .closed, plot.mode != .unknown, plot.node.jobs.contains(where: { $0.state == "CONFIGURING" || $0.state == "STARTING" }) { return .building }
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
    static func drawCloudShadows(_ shadows: [CloudShadow], in context: inout GraphicsContext, sample: CityPalette.Sample, visible: CGRect) {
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
            shade.fill(path, with: .color(cityRGB(0x101126).color)) } }
    static func shroudPigment(night: Double) -> RGB {
        RGB.mix(.init(r: 185, g: 201, b: 198), .init(r: 55, g: 73, b: 99), night) }
    // This is absolute world height, not the vertical position on screen:
    // a distant road is still buried; a lifted island is not.
    static func shroudDensity(at height: Float, rank: Int) -> Float {
        let depth = min(1, max(0, (7.2 - height) / 5.4)), step = (depth * 8 + Float(rank) / 16).rounded(.down) / 8
        return step * (0.87 + Float(rank & 3) * 0.025) }
    // Tile seams are periodic along both axes. The Bayer pattern is authored
    // into the moving banks once, rather than redrawn as thousands of paths.
    private static let shroudBank = atmosphereTile(96, 56) { x, y in
        let u = Double(x) / 96 * 2 * .pi, v = Double(y) / 56 * 2 * .pi
        let swell = 0.5 + 0.5 * cos(v + 0.7 * sin(u) + 0.54 * cos(2 * u))
        return Double(CityBayer.rank(x, y)) < 16 * swell * swell ? 0x5C5C5C5C : 0 }
    private static func atmosphereTile(_ w: Int, _ h: Int, texel: (Int, Int) -> UInt32) -> Image {
        let pixels = UnsafeMutablePointer<UInt32>.allocate(capacity: w * h)
        for y in 0..<h { for x in 0..<w { (pixels + y * w + x).initialize(to: texel(x, y).littleEndian) } }
        return Image(decorative: CityRGBABitmap.image(owning: pixels, width: w, height: h, space: CityRGBABitmap.deviceRGB), scale: 1).interpolation(.none) }
    static func drawShroud(in context: GraphicsContext, ground: Path, visible: CGRect, sample: CityPalette.Sample, time: TimeInterval) {
        var mist = context
        mist.clip(to: ground)
        let area = Path(visible)
        mist.fill(area, with: .color(shroudPigment(night: sample.night).color.opacity(0.90)))
        for (pace, height, scale) in [(3.4, -24.0, 3.0), (7.1, 30.0, 2.0)] {
            let travel = (time * pace / scale).rounded(.down) * scale
            let origin = CGPoint(x: Motion.cycle(travel, period: 96 * scale), y: height + Motion.cycle((travel / 6).rounded(.down) * scale, period: 56 * scale))
            mist.opacity = (scale == 3 ? 0.63 : 0.47) * (1 - 0.48 * sample.night)
            mist.fill(area, with: .tiledImage(shroudBank, origin: origin, scale: scale)) } }
    static func precipitation(time: TimeInterval, atmosphere: CityAtmosphere, window: CGRect, field: WorldField,
                              scale: CGFloat, reduceMotion: Bool, into batch: inout PrecipBatch) {
        PrecipKernel.emit(time: reduceMotion ? 0 : time, atmosphere: atmosphere, window: window, field: field) { p, z, floor, m, ash, ember, h, speed in
            let at = IsoProjection.project(p.x, p.y, z), pixel = max(fxTexel, 1 / scale)
            if ash {
                let size = ember ? 1.5 * pixel : pixel
                batch.bins[ember ? 6 : 5].addRect(CGRect(x: at.x - size / 2, y: at.y - size / 2, width: size, height: size))
            } else if m >= 0.75 {
                let size = scale > 1.6 && h >= 0.7 ? 2 * pixel : pixel
                batch.bins[4].addRect(CGRect(x: at.x - size / 2, y: at.y - size / 2, width: size, height: size))
            } else {
                let bin = m >= 0.25 ? 3 : min(2, Int(3 * h))
                let length = scale < 0.8 || bin == 3 ? 2 : max(2, Int(speed * 0.055 * IsoProjection.fz / pixel))
                let dx = (atmosphere.wind.x - atmosphere.wind.y) * 0.45 * pixel
                for k in 0..<length {
                    let step = CGFloat(k)
                    batch.bins[bin].addRect(grid.rect(at.x - step * dx, at.y - step * pixel, pixel, pixel)) }
                if !reduceMotion, bin == 0, h < 0.1, z - floor < speed * 0.04 {
                    batch.bins[bin].addRect(grid.rect(at.x - pixel, at.y, 3 * pixel, pixel)) }
            } } }
    static func drawPrecipitation(_ batch: PrecipBatch, in context: inout GraphicsContext, atmosphere: CityAtmosphere, night: Double, reduceMotion: Bool) {
        let precipitation = Curve.ss(0, 0.3, atmosphere.precip), still = reduceMotion ? 0.6 : 1.0
        for (i, path) in batch.bins.enumerated() where !path.isEmpty {
            let amount = i < 5 ? precipitation : (atmosphere.ash > 0 ? 1 : 0)
            guard amount > 0 else { continue }
            let ink = CityPalette.nightify(cityRGB(PrecipBatch.inks[i]), night: night * (i == 6 ? 0 : 0.60))
            fill(&context, path, ink, PrecipBatch.alpha[i] * still * amount) } }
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
    static func drawPuddles(_ decals: [PuddleInk], visible: [Int], in context: inout GraphicsContext, sample: CityPalette.Sample, intensity: Double) {
        var surface = Path(), glints = Path()
        for i in visible {
            surface.addPath(decals[i].surface)
            glints.addPath(decals[i].glints) }
        context.fill(surface, with: .color(Color(red: 0.065, green: 0.083, blue: 0.115).opacity(0.63 * intensity)))
        let sheen = Color(red: 0.44, green: 0.52, blue: 0.59)
        context.fill(glints, with: .color(sheen.opacity(0.24 * intensity * (1 - 0.55 * sample.night)))) }
    static func drawPuddleRipples(_ ripples: [Ripple], in context: inout GraphicsContext, sample: CityPalette.Sample) {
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
            guard d >= 0 else { return 0 }
            return exp(-d / 0.07) + (d >= 0.16 ? 0.45 * exp(-(d - 0.16) / 0.09) : 0) }
        return max(pulse(slot), pulse(slot - 1)) }
    static func drawLightningScreen(context: inout GraphicsContext, size: CGSize, flash: Double,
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
    static func drawDomeArcs(context: inout GraphicsContext, center: CGPoint, radius: CGFloat, time: TimeInterval) {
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
        let heat: ExhaustHeat, rise, strength, rate, shimmer: Double
        init?(thermal: Float) {
            guard thermal >= 0.40 else { return nil }
            let level = Double((thermal - 0.40) / 0.60)
            heat = .init(thermal: thermal)
            (rise, strength, rate) = (1.65 + 1.25 * level, 0.22 + 0.54 * level, 1.5 + 1.32 * level)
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
    static func drawIslandCrystalGlow(context: inout GraphicsContext, at p: CGPoint, load: Double,
                                      time: TimeInterval, era: CityRuntimeEra, crystalBlue: Bool) {
        let maturity = Double(era.rawValue) / 5, pulse = 0.85 + 0.15 * Motion.wave(time, hz: 2.2 / (2 * .pi))
        let glow = min(1, (0.16 + 0.62 * unit(load) + 0.24 * maturity) * pulse)
        let hue = crystalBlue ? RGB(r: 172, g: 223, b: 227) : RGB(r: 212, g: 197, b: 247)
        CityPixelGrid.wash(&context, at: p, rx: 5 + 2 * maturity, ry: 7 + 4 * maturity, color: hue.color.opacity(0.42 * glow)) }
    static func drawArrivalDust(context: inout GraphicsContext, at p: CGPoint, progress: Double) {
        let alpha = 1 - unit(progress)
        guard alpha > 0.02 else { return }
        let path = Path { for i in 0..<22 {
            let angle = Double(i) * 2.399963, radius = (1.5 + progress * 7) * (0.35 + noise(i, 2) * 0.75)
            let size = i.isMultiple(of: 3) ? block : fxTexel
            $0.addRect(grid.rect(p.x + cos(angle) * radius, p.y + sin(angle) * radius * squash, size, size)) } }
        fill(&context, path, .mix(Ink.road, Ink.paper, 0.4), alpha * 0.65) }
    static func drawEntranceFlare(context: inout GraphicsContext, at p: CGPoint, progress: Double) {
        let alpha = 1 - unit(progress), height = max(fxTexel, grid.snap(8 + unit(progress) * 18))
        guard alpha > 0.02 else { return }
        let pigment = RGB.mix(Ink.paper, Ink.marigold, 0.3)
        rect(&context, p.x, p.y - height, fxTexel, height, pigment, alpha * 0.9)
        rect(&context, p.x - fxTexel, p.y - 4 * fxTexel, 3 * fxTexel, 4 * fxTexel, pigment, alpha)
        if alpha * 0.4 > 0.02 { CityPixelGrid.wash(&context, at: p, rx: 6 + progress * 4, ry: 3, color: Ink.marigold.color.opacity(alpha * 0.4)) }
    }
    static func drawHeartBurst(context: inout GraphicsContext, at p: CGPoint, progress: Double) {
        let alpha = 1 - unit(progress)
        guard alpha > 0.02 else { return }
        for i in 0..<3 {
            let x = p.x + CGFloat(i - 1) * (4 + progress * 6), y = p.y - (progress * 14 + CGFloat(i) * 2)
            let path = Path { for (dx, dy, width): (CGFloat, CGFloat, CGFloat) in [(0, 0, 2), (3, 0, 2), (0, 1, 5), (1, 2, 3), (2, 3, 1)] {
                $0.addRect(grid.rect(x + dx * block, y + dy * block, width * block, block)) } }
            fill(&context, path, Ink.coral, alpha * (1 - Double(i) * 0.15)) } }
    static func drawHornSpark(context: inout GraphicsContext, at p: CGPoint, progress: Double) {
        let alpha = 1 - unit(progress), radius = 2 + unit(progress) * 8
        guard alpha > 0.02 else { return }
        for i in 0..<6 {
            let angle = Double(i) / 6 * Double.pi * 2, dx = cos(angle), dy = sin(angle)
            let x = p.x + dx * radius, y = p.y + dy * radius, tint = i.isMultiple(of: 2) ? Ink.sun : Ink.marigold
            rect(&context, x, y, block, block, tint, alpha)
            rect(&context, x - dx * block, y - dy * block, fxTexel, fxTexel, tint, alpha * 0.75) } }
    private static func fill(_ context: inout GraphicsContext, _ path: Path, _ color: RGB, _ alpha: Double) {
        context.fill(path, with: .color(color.color.opacity(alpha))) }
    private static func rect(_ context: inout GraphicsContext, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: RGB, _ alpha: Double) {
        if alpha > 0.02 { fill(&context, Path(grid.rect(x, y, w, h)), color, min(1, alpha)) } } }

extension Parcels {
    private typealias Ink = CalmCityStyle
    private static let grid = CityPixelGrid.native, texel = CityPixelGrid.texel
    fileprivate static func ambient<S: Sequence>(time: Double, atmosphere a: CityAtmosphere, sample: CityPalette.Sample,
                                                anchors: S, every step: Int = 1, emit: (AmbientParticle) -> Void) where S.Element == CGPoint {
        let butterflies = Curve.ss(12, 18, a.tempC) * (1 - Curve.ss(0.02, 0.2, a.precip)) * sample.dayAmount
        let fireflies = Curve.ss(16, 21, a.tempC) * Curve.ss(0.45, 0.7, sample.night)
        let debris = 1 - Curve.ss(0.05, 0.4, a.liquid)
        let petals = debris * Curve.ss(115, 130, a.dayOfYear) * (1 - Curve.ss(155, 170, a.dayOfYear))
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
            let tint = leaf ? RGB.mix(Ink.leaf, cityRGB(autumn), a.autumn) : Ink.blossom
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
    static func drawAmbient<S: Sequence>(_ context: inout GraphicsContext, time: Double, atmosphere: CityAtmosphere,
                                         sample: CityPalette.Sample, anchors: S) where S.Element == CGPoint {
        let daylight = 1 - sample.night * 0.5
        var slots: [InkBand: Int] = [:], bins: [(InkBand, Path)] = []
        func add(_ rect: CGRect, _ tint: Color, _ alpha: Double, _ cross: CGRect? = nil) {
            let key = InkBand(tint: tint, alpha: Int((32 * alpha).rounded()))
            let i = slots[key] ?? bins.count
            if i == bins.count { slots[key] = i; bins.append((key, Path())) }
            bins[i].1.addRect(rect)
            if let cross { bins[i].1.addRect(cross) } }
        ambient(time: time, atmosphere: atmosphere, sample: sample, anchors: anchors) { p in
            let at = IsoProjection.project(p.x, p.y, p.z), size = CGFloat(p.sizeTexels) * texel
            let alpha = p.alpha * daylight
            switch p.kind {
            case .firefly: firefly(at, p.tint.color, p.alpha, add)
            case .butterfly:
                let wing = size + texel
                add(grid.rect(at.x - wing, at.y, wing, size), p.tint.color, alpha)
                add(grid.rect(at.x + texel, at.y, wing, size), RGB.mix(p.tint, Ink.paper, 0.25).color, alpha)
                add(grid.rect(at.x, at.y, texel, wing), Ink.ink.color, alpha * 0.8)
            case .petal, .leaf: add(grid.rect(at.x, at.y, size, size + texel), p.tint.color, alpha) } }
        for (ink, path) in bins { context.fill(path, with: .color(ink.tint.opacity(Double(ink.alpha) / 32))) } }
    private static func firefly(_ at: CGPoint, _ tint: Color, _ alpha: Double, _ emit: (CGRect, Color, Double, CGRect?) -> Void) {
        let block = 2 * texel, core = grid.rect(at.x - block, at.y - block, 2 * block, 2 * block)
        emit(core.insetBy(dx: -block, dy: 0), tint, alpha * 0.22, core.insetBy(dx: 0, dy: -block))
        emit(core, tint, alpha * 0.72, nil)
        emit(grid.rect(at.x - texel, at.y - texel, block, block), Ink.paper.color, alpha, nil) }
    static func drawFirefly(_ context: inout GraphicsContext, at: CGPoint, tint: Color, alpha: Double) {
        guard alpha > 0.02 else { return }
        firefly(at, tint, alpha) { rect, color, opacity, cross in
            let path = Path { $0.addRect(rect); if let cross { $0.addRect(cross) } }
            context.fill(path, with: .color(color.opacity(opacity))) } }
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
    static let texel = IsoProjection.s / CityScale.groundTexelsPerWorldUnit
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
    func addDisc(_ path: inout Path, at center: CGPoint, rx: CGFloat, ry: CGFloat, fringe: Bool = false) {
        let x = snap(center.x), y = snap(center.y), vertical = max(pitch * 0.5, ry), rows = Int(ceil(vertical / pitch))
        for row in -rows..<rows {
            let t = (CGFloat(row) + 0.5) * pitch / vertical
            guard abs(t) <= 1 else { continue }
            let half = max(pitch * 0.5, snap(rx * sqrt(1 - t * t)))
            let left = snap(x - half), right = max(left + pitch, snap(x + half)), py = y + CGFloat(row) * pitch
            path.addRect(CGRect(x: left, y: py, width: right - left, height: pitch))
            if fringe { path.addRect(CGRect(x: row.isMultiple(of: 2) ? left - pitch : right, y: py, width: pitch, height: pitch)) } } }
    static func wash(_ context: inout GraphicsContext, at p: CGPoint, rx: CGFloat, ry: CGFloat, color: Color) {
        guard rx > 0, ry > 0 else { return }
        let grid = rx > 55 || ry > 29 ? Self(pitch: 16 * texel) : rx > 8 ? effect : detail
        for (x, y, alpha) in [(1.0, 1.0, 0.18), (0.73, 0.71, 0.31), (0.45, 0.45, 0.43)] {
            context.fill(Path { grid.addDisc(&$0, at: p, rx: rx * x, ry: ry * y, fringe: x == 1) }, with: .color(color.opacity(alpha))) } }
    // Depth slices share one continuous light field. Only internal cuts use hard
    // half-open edges; the outer silhouette remains antialiased at device resolution.
    func fillShaft(_ context: inout GraphicsContext, from start: CGPoint, to end: CGPoint, near: CGVector, far: CGVector,
                   color: Color, bands: [Double], slice: ClosedRange<CGFloat> = 0...1) {
        let dx = end.x - start.x, dy = end.y - start.y, length = hypot(dx, dy)
        guard length > 0.001 else { return }
        var ink = context
        if slice != 0...1 {
            let extent = max(hypot(near.dx, near.dy), hypot(far.dx, far.dy)) + 2
            func edge(_ t: CGFloat, _ sign: CGFloat) -> CGPoint {
                .init(x: start.x + dx * t - dy * sign * extent / length, y: start.y + dy * t + dx * sign * extent / length) }
            let a = slice.lowerBound, b = slice.upperBound
            ink.clip(to: cityClosedPath([edge(a, -1), edge(a, 1), edge(b, 1), edge(b, -1)]), style: FillStyle(antialiased: false))
        }
        let gradient = Gradient(colors: bands.map { color.opacity($0 * 0.24) })
        let light = GraphicsContext.Shading.linearGradient(gradient, startPoint: start, endPoint: end)
        for width: CGFloat in [1, 0.82, 0.6, 0.36] {
            ink.fill(cityClosedPath([start.cityShift(near, -width), start.cityShift(near, width),
                                     end.cityShift(far, width), end.cityShift(far, -width)]), with: light)
        }
    }
}
