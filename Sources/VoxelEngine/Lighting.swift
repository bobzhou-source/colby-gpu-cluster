import Metal
import simd

/// The material response of one sky: what Shade.metal reads as SkyTable. Every number follows the app's CityPixelLighting.
struct SkyTable {
    /// Scale and lift for nine materials at seven brightness bands, then the fields named in Shade.metal, in order.
    let values: [SIMD4<Float>]
    static let bands = 7
    static let count = Material.allCases.count * bands * 2 + 13

    // Warmth of each material, in Material order.
    private static let warmth: [Float] = [0, 0.18, 0.48, -0.56, -0.30, -0.37, 0.15, 0.15, 0.24]
    private static let day: [SIMD3<Float>] = [
        SIMD3(0.32, 0.36, 0.50), SIMD3(0.45, 0.49, 0.63), SIMD3(0.59, 0.63, 0.75), SIMD3(0.73, 0.75, 0.84),
        SIMD3(0.86, 0.85, 0.87), SIMD3(0.97, 0.93, 0.90), SIMD3(1.06, 0.99, 0.92)]
    /// Index of the weather field. Its x is the lightning strength.
    static let flashField = Material.allCases.count * bands * 2 + 9
    /// Could any pixel change by more than about one level of 255? Small drifts are saved up until one could.
    func looksDifferent(from o: SkyTable) -> Bool { besidesFlash(from: o) || values[Self.flashField].x != o.values[Self.flashField].x }
    /// The same, ignoring lightning. A bolt is applied when the picture is shown, so it must not relight the city.
    func besidesFlash(from o: SkyTable) -> Bool { let ramps = Material.allCases.count * Self.bands * 2
        for i in values.indices { var d = simd_abs(values[i] - o.values[i]); if i == Self.flashField { d.x = 0 }
            let field = i - ramps, limit: Float = field < 0 ? (i & 1 == 0 ? 1.0 / 256 : 1) : [1, 2, 4, 5, 10].contains(field) ? 1 : 1.0 / 256
            if simd_reduce_max(field == 7 ? SIMD4(d.x / 256, d.y / 256, d.z / 256, d.w) : d) > limit { return true } }
        return false }
    static let plantSnow = SIMD3<Float>(208, 222, 245), blossom = SIMD3<Float>(226, 156, 152)

    init(_ sky: Sky) {
        func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> { a + (b - a) * t }
        let night = powf(sky.night, 1.18), o = sky.overcast, one = SIMD3<Float>(repeating: 1)
        let tone = (sky.horizon - SIMD3(198, 193, 196)) * (sky.tint / 255)
        let rain = mix(one, mix(SIMD3(0.58, 0.69, 0.81), SIMD3(0.78, 0.88, 0.98), night), o)
        let chill = mix(one, SIMD3(0.96, 0.99, 1.04), 0.6 * sky.chill)
        var out: [SIMD4<Float>] = []
        out.reserveCapacity(Self.count)
        for (kind, warm) in Self.warmth.enumerated() {
            let warmth = SIMD3<Float>(0.05, 0.016, -0.035) * warm
            for (i, ramp) in Self.day.enumerated() {
                let rank = Float(i) / 6, day = ramp + warmth + tone * (0.15 + 0.42 * rank)
                if kind == Int(Material.meadow.rawValue) {
                    let shade = 0.65 + 0.35 * rank
                    out.append(SIMD4(mix(day * rain, SIMD3(0.21, 0.24, 0.26) * shade, night), 0))
                    out.append(SIMD4(SIMD3(10, 16, 38) * (night * shade), 0))
                } else {
                    let scale = mix(day, SIMD3(0.23, 0.32, 0.47) * (0.66 + 0.92 * rank), night)
                    let moon = (SIMD3<Float>(4, 7, 17) + SIMD3(7, 12, 22) * rank) * night
                    let lift = mix(moon, SIMD3<Float>(3, 7, 17) + SIMD3(9, 16, 26) * rank, o)
                    let bounce = SIMD3<Float>(10, 12, 16) * (sky.snow * (1 - night) * (1 - rank))
                    out.append(SIMD4(scale * rain * chill, 0))
                    out.append(SIMD4(lift + bounce, 0))
                }
            }
        }
        let ink = mix(mix(mix(SIMD3(31, 29, 52), SIMD3(11, 16, 34), night), SIMD3(7, 15, 35), o), SIMD3(12, 30, 26), 0.3 * sky.dread)
        let edge = mix(SIMD3(255, 240, 202), SIMD3(128, 163, 226), night)
        let dusk = 1 - sky.altitude, warm = SIMD3<Float>(0.06 + 0.22 * dusk, 0.12 + 0.17 * dusk, -0.06 * dusk)
        let direct = mix(mix(warm, SIMD3(0.025, 0.12, 0.17), night), SIMD3(0.015, 0.085, 0.12), o)
        // Foliage: autumn and dormant colours by brightness, with blossom in spring.
        let autumn = sky.season.x, dormant = sky.season.y, spring = sky.season.z * 0.18 * (1 - dormant), fall = autumn * (1 - dormant)
        let retained = (1 - autumn) * (1 - dormant) - spring
        out += [SIMD4(simd_normalize(sky.sun), 0), SIMD4(ink, 0), SIMD4(edge, 0), SIMD4(direct, 0),
                SIMD4(mix(Self.plantSnow, SIMD3(64, 72, 81), night), 0), SIMD4(Self.plantSnow, 0),
                SIMD4(SIMD3<Float>(1.45, 0.88, 0.38) * fall + SIMD3<Float>(1.08, 1, 0.76) * dormant, retained),
                SIMD4(Self.blossom * spring, 1 - retained),
                SIMD4(sky.ambient, sky.direct, sky.local, sky.wet),
                SIMD4(sky.flash, sky.snow, sky.shroud ? 1 : 0, sky.pools),
                SIMD4(sky.mist, 0), SIMD4(sky.night, sky.overcast, 0, 0), SIMD4(sky.calendarTint, 0)]
        values = out
    }
}
extension Sky {
    /// The app reads the sun's height back out of its tilted orbit: z = (0.14 + altitude) / length, ground reach = 0.9 (1 - 0.74 altitude).
    var altitude: Float {
        let v = simd_normalize(sun), ground = simd_length(SIMD2(v.x, v.y))
        guard v.z > 0 else { return 0 }
        let k = ground / v.z
        return min(1, max(0, (0.9 - 0.14 * k) / (k + 0.666)))
    }
}
