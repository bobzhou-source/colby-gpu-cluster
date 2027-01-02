import Foundation

/// Three months each. A year begins in May, and it is one day long: spring is its morning, winter its night.
public enum Season: Int, Codable, Sendable, CaseIterable { case spring, summer, autumn, winter
    public var title: String { switch self { case .spring: "Spring"; case .summer: "Summer"; case .autumn: "Autumn"; case .winter: "Winter" } }
    /// The month it begins with, 0 is May.
    var first: Int { [10, 1, 4, 7][rawValue] }
    public static func at(year: Double) -> Season { allCases[(Int((year * 12 + 1e-9).rounded(.down)) % 12 + 2) / 3 % 4] }
    /// How fast plants grow, 1 on the average of a year.
    var growth: Float { [1.5, 1.2, 0.9, 0.4][rawValue] }
    /// How willingly a bush bears. More than 1 on the average, because what nobody has picked falls in winter.
    var fruit: Float { [0.3, 3, 3, 0][rawValue] }
    /// How deep winter is, 0...1: it comes over three months and goes over two. The middle of spring to the middle of autumn knows nothing of it.
    static func depth(year: Double) -> Float { let f = Float(year - year.rounded(.down)); func rise(_ a: Float, _ b: Float) -> Float { let x = min(1, max(0, (f - a) / (b - a))); return x * x * (3 - 2 * x) }
        return rise(0.5, 0.66) * (1 - rise(0.76, 0.93)) }
    /// When the leaves of a tile turn: 0 as ever, 1 autumn, 2 winter. Each has its own day, and neighbours have similar ones.
    static func leaf(_ i: Int, width: Int, year: Double) -> UInt8 { let f = year - year.rounded(.down); guard f > 0.36 else { return 0 }
        func share(_ n: Int, _ salt: UInt64) -> Double { Double(Dice.hash(UInt64(n), salt) & 1023) / 1023 }
        let own = 0.6 * share(i, 171) + 0.4 * share(i / width / 6 * width + i % width / 6, 172)
        return f < 0.36 + 0.17 * own ? 0 : f < 0.56 + 0.15 * own ? 1 : f < 0.84 + 0.15 * own ? 2 : 0 } }

extension Season {
    /// Snow line, turning leaves and blossom. Quantise the light, not the calendar:
    /// even at high haste a change never asks for new terrain or models.
    static func colours(year: Double, enabled: Bool) -> SIMD3<Float> {
        guard enabled else { return .zero }
        let f = Float(year - year.rounded(.down))
        func rise(_ x: Float, _ a: Float, _ b: Float) -> Float { min(1, max(0, (x - a) / (b - a))) }
        let autumn = rise(f, 0.34, 0.51) * (1 - rise(f, 0.55, 0.66))
        let spring = f < 0.1 ? 1 - rise(f, 0, 1 / 12) : rise(f, 0.84, 0.93)
        return (SIMD3(depth(year: year), autumn, spring) * 32).rounded(.toNearestOrAwayFromZero) / 32
    }
}

public extension Desk.View {
    var calendarTint: SIMD3<Float> { Season.colours(year: year, enabled: laws["sky.seasons"] == true) }
}

public extension Realm {
    /// Whether the seasons do anything. Off, the calendar is only a calendar.
    var hasSeasons: Bool { isLaw("sky.seasons") }
    var season: Season { Season.at(year: years) }
    /// 0...1, how much of this season is over.
    var seasonSpent: Double { let m = (years * 12 - Double(season.first)).truncatingRemainder(dividingBy: 12); return min(1, max(0, (m < -1e-6 ? m + 12 : m) / 3)) }
    /// Calendar units until that season next begins, 0 while it lasts.
    func untilSeason(_ s: Season) -> Double { guard season != s else { return 0 }; let m = (Double(s.first) - years * 12).truncatingRemainder(dividingBy: 12); return (m < 0 ? m + 12 : m) * Self.month }
    /// How deep winter is now, 0...1, and 0 for good where there are no seasons.
    var winter: Float { hasSeasons ? Season.depth(year: years) : 0 }
    /// Whether snow lies on a tile now: what has fallen there, or the white of deep winter, from when the picture covers about half of such ground with it. High up it comes sooner and stays longer.
    func snowy(_ i: Int) -> Bool { let t = land[i]; return t.frost >= 64 || t.catchesSnow && t.heat <= 20 && winter > (t.soil == .summit || t.soil == .mountain ? 0.6 : 0.75) }
    /// How cold it is on a tile now, in degrees below a mild day: its country, its height, the age and the season. Whatever burns or glows there is not in it, see `warmth`.
    func chill(_ i: Int) -> Float { land[i].chill(age.climate.warmth, winter) } }

extension Tile {
    /// Open ground the picture paints white in winter: not water, nor sand, nor what is trodden or burning, nor a country too warm for it.
    var catchesSnow: Bool { !hasPool && fire == 0 && cover == .none && soil != .sand && !soil.isSea && biome.warmth < 10 && biome != .coolantFen }
    /// What its country and its height take off a mild day.
    @inline(__always) var bleak: Float { (soil == .summit ? 30 : soil == .mountain ? 14 : 0) - biome.warmth }
    /// What the depth of winter takes off besides: a lot where it is cold anyway, hardly anything in the desert. Hills feel it a little sooner.
    @inline(__always) var wintry: Float { min(14, max(3, 10 + 0.5 * bleak)) + (soil == .hills ? 2 : 0) }
    @inline(__always) func chill(_ air: Float, _ winter: Float) -> Float { bleak - air + (winter > 0 ? winter * wintry : 0) } }

extension Biome {
    /// How much the year matters to what grows here, 0.3...1.
    @inline(__always) var swing: Float { Self.swings[Int(rawValue)] }; private static let swings = allCases.map { min(1, max(0.3, 1 - 0.035 * $0.warmth)) }
    /// Countries whose leaves and grass turn in autumn.
    @inline(__always) var turns: Bool { Self.turning[Int(rawValue)] }; private static let turning = allCases.map { [Biome.meadow, .mosswood, .blossom, .reedmarsh, .clovehill, .luckyfield].contains($0) } }
