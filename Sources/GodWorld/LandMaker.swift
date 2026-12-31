import Foundation
import simd

/// Chance that depends only on the place: the same seed makes the same ground, at any size of sketch.
struct Noise { let seed: UInt64
    func at(_ x: Int, _ y: Int, _ salt: UInt64 = 0) -> Float { Float(Dice.hash(UInt64(bitPattern: Int64(x)) &* 0x1F1F_1F1F &+ UInt64(bitPattern: Int64(y)), seed &+ salt &* 7919) >> 40) / Float(1 << 24) }
    /// Smooth, 0...1, one hill to a unit.
    func smooth(_ p: SIMD2<Float>, _ salt: UInt64 = 0) -> Float { let f = p.rounded(.down), q = p - f, s = q * q * (3 - 2 * q), x = Int(f.x), y = Int(f.y)
        let a = at(x, y, salt), b = at(x + 1, y, salt), c = at(x, y + 1, salt), d = at(x + 1, y + 1, salt); return (a + (b - a) * s.x) * (1 - s.y) + (c + (d - c) * s.x) * s.y }
    func hills(_ p: SIMD2<Float>, _ salt: UInt64 = 0, octaves: Int = 4) -> Float { var n: Float = 0, w: Float = 0.5, q = p, all: Float = 0; for k in 0..<octaves { n += smooth(q, salt &+ UInt64(k) &* 31) * w; all += w; w *= 0.5; q = q * 2.03 + 17.3 }; return n / all } }

extension LandDomain {
    /// Further keys of `WorldPlan.amounts` and `switches` beside those every maker offers. Amounts are 0...1 and 0.5 at first; these switches are off at first.
    public static let knobs: [(key: String, name: String)] = [("detail", "Fine detail"), ("shapes", "Odd lumps"), ("cell", "Size of rooms")]
    public static let switches: [(key: String, name: String)] = [("mountainEdge", "Mountains all round"), ("waterEdge", "Sea all round"), ("middleLake", "Lake in the middle"), ("middleLand", "Land in the middle"), ("treeRing", "Ring of trees"), ("lowGround", "Low ground"), ("highGround", "High ground"), ("noMountains", "No mountains"), ("anyBiomes", "Any country anywhere")]

    /// Turns a plan into ground. Built tiles and the city's own water stay as they are.
    public static func make(_ plan: WorldPlan, _ land: inout Land) { guard plan.shape != .blank else { return }
        let w = land.width, h = land.depth, noise = Noise(seed: plan.seed), scale = Float(max(plan.side, 32)) / Float(max(w, h)); func amount(_ k: String) -> Float { Float(max(0, min(1, plan.amounts[k] ?? 0.5))) }; func on(_ k: String, _ usual: Bool = false) -> Bool { plan.switches[k] ?? usual }
        let isCity = plan.shape == .city, toCity = isCity ? distances(land) : [], measure = isCity ? Float(1) : scale
        let rough = 0.16 + amount("roughness") * 0.5, wet = (amount("water") - 0.5) * 0.34, steep = 0.3 + amount("mountains") * 1.4, detail = Int(2 + amount("detail") * 4), lumps = amount("shapes")
        let lumpy: [(SIMD2<Float>, Float, Float)] = (0..<Int(lumps * 10)).map { k in (SIMD2(noise.at(k, 1, 90), noise.at(k, 2, 90)) * 2 - 1, 0.08 + noise.at(k, 3, 90) * 0.2, noise.at(k, 4, 90) < 0.5 ? -0.12 : 0.14) }
        let half = SIMD2(Float(w), Float(h)) / 2; var heights = [Float](repeating: 0, count: w * h)
        // Height: 0.36 is the shore, 0.64 where hills begin, 0.78 mountains.
        for i in 0..<w * h { let p = SIMD2(Float(i % w) + 0.5, Float(i / w) + 0.5), uv = (p - half) / half, q = p * measure
            var n = shape(plan, uv, q, noise, cell: 8 + Int(amount("cell") * 16)); let own = plan.shape == .maze || plan.shape == .rooms || plan.shape == .chessboard
            n += (noise.hills(q / 22, 1, octaves: detail) - 0.5) * rough * (own ? 0.35 : 1); for (c, s, up) in lumpy where simd_distance(c, uv) < s { n += up * (1 - simd_distance(c, uv) / s) }
            n -= wet * (own ? 0.3 : 1); if on("lowGround") { n -= 0.06 }; if on("highGround") { n += 0.09 }
            if on("middleLake") { n -= max(0, 0.4 - simd_length(uv)) * 3 }; if on("middleLand") { n += max(0, 0.36 - simd_length(uv)) * 0.9 }
            let edge = max(abs(uv.x), abs(uv.y)); if on("mountainEdge") { n += max(0, edge - 0.86) * 4.2 }; if on("waterEdge") { n -= max(0, edge - 0.78) * 2.6 }
            if n > 0.6, !own { n = 0.6 + (n - 0.6) * steep }; if on("noMountains") { n = min(n, 0.76) }
            if isCity { let d = Float(toCity[i]), k = min(1, max(0, (d - 4) / 10)); n = 0.5 + (n - 0.5) * k }
            heights[i] = n }
        if on("rivers", true), ![.chessboard, .maze, .rooms, .islands, .archipelago, .spiral, .city].contains(plan.shape) { rivers(&heights, w, h, noise, 1 + Int(Float(w * h) * scale * scale / 9000)) }
        var countries = Countries(plan, noise, anywhere: on("anyBiomes"), warmth: amount("warmth"))
        let forest = amount("forest") * 2, ore = amount("ores") * 2
        for i in 0..<w * h { let t = land[i]; if t.isBuilt || isCity && (toCity[i] <= 4 || t.soil.isSea) { continue }; let n = heights[i], p = SIMD2(Float(i % w) + 0.5, Float(i / w) + 0.5) * measure
            var soil: Soil = n < 0.2 ? .deep : n < 0.29 ? .ocean : n < 0.36 ? .shallows : n < 0.395 ? .sand : n < 0.64 ? .soil : n < 0.78 ? .hills : n < 0.95 ? .mountain : .summit, rise = soil.rise
            if soil == .soil { rise = n > 0.55 ? 1 : 0 }; if plan.shape == .plateau, n >= 0.395 { let step = max(0, min(5, Int((n - 0.42) / 0.075))); soil = step >= 5 ? .hills : .soil; rise = Int8(step) }
            let isGreen = soil.isFertile, b = isGreen ? countries.at(p, height: n, shape: plan.shape, heights: heights, width: w) : .none, x = Dice.hash(UInt64(i), plan.seed &+ 5), roll = Float(x >> 40) / Float(1 << 24), other = Float(x & 0xFFFF) / 65536
            // Groves with clearings between, rather than a uniform sprinkling around the city.
            let grove: Float = isCity && isGreen ? min(1.8, max(0.025, (noise.smooth(p / 9, 87) - 0.39) * 4.6)) : 1
            land.edit(i) { t in t = Tile(); t.soil = soil; t.rise = rise; t.isTouched = true; t.biome = b; if soil.isSea { t.water = UInt8(min(255, -Int(rise) * 85)) }; if soil == .summit || (b == .frostrack && soil == .hills) { t.frost = 200 }
                guard isGreen else { return }; let c = b.info
                if on("plants", true), roll < c.cover * 0.75 * forest * grove { let g = weighted(c.plants, other); t.growth = g; t.stage = g.isOre ? Tile.fullOre : UInt8(60 + x >> 20 % 150) } else if on("ores", true), roll > 1 - (soil == .hills ? 0.03 : 0.006) * ore { t.growth = weighted(c.ores, other); t.stage = t.growth == .bones ? 0 : Tile.fullOre } }
            if on("treeRing"), isGreen { let d = simd_length((SIMD2(Float(i % w) + 0.5, Float(i / w) + 0.5) - half) / half); if d > 0.6, d < 0.68 { land.edit(i) { $0.growth = .tree; $0.stage = 200 } } } }
        if !isCity { ruins(&land, noise, Int(Float(w * h) / 4096 * amount("ruins") * 3)) } }

    static func weighted(_ all: [(Growth, Float)], _ x: Float) -> Growth { var x = x * all.reduce(0) { $0 + $1.1 }; return all.first { x -= $0.1; return x < 0 }?.0 ?? all.last?.0 ?? .none }

    /// The large form, about 0.5 on plain ground. `uv` is -1...1 over the map, `q` in tiles.
    private static func shape(_ plan: WorldPlan, _ uv: SIMD2<Float>, _ q: SIMD2<Float>, _ noise: Noise, cell: Int) -> Float { let d = simd_length(uv), a = atan2(uv.y, uv.x), x = Int(q.x.rounded(.down)), y = Int(q.y.rounded(.down))
        switch plan.shape {
        case .blank: return 0.5
        case .city: return 0.5
        case .valley: let bend = sin(uv.y * 2.6 + noise.at(1, 1) * 6) * 0.22, off = abs(uv.x - bend); return 0.44 + pow(off, 2.2) * 0.42
        case .continent: return 0.66 - pow(d, 2.6) * 0.42
        case .islands: return 0.02 + noise.hills(q / 30, 11, octaves: 2) * 0.72
        case .ring: return d < 0.42 ? 0.12 + d * 0.62 : 0.62 - pow(abs(d - 0.7), 1.6) * 0.9
        case .crater: return d < 0.07 ? 0.7 : d < 0.34 ? 1.02 - d * 1.5 : 0.54 - max(0, d - 0.7) * 0.5
        case .plateau: return 0.4 + noise.hills(q / 34, 12, octaves: 2) * 0.62 - max(0, d - 0.9) * 0.6
        case .holes: var n: Float = 0.52; let g = 14; for dy in -1...1 { for dx in -1...1 { let cx = x.quotient(g) + dx, cy = y.quotient(g) + dy, c = SIMD2(Float(cx * g) + noise.at(cx, cy, 21) * Float(g), Float(cy * g) + noise.at(cx, cy, 22) * Float(g)), s = 2 + noise.at(cx, cy, 23) * 4.5, l = simd_distance(c, q); if l < s { n = min(n, 0.12 + l / s * 0.3) } } }; return n
        case .rooms: let g = cell, mx = x.remainder(g), my = y.remainder(g); guard mx == 0 || my == 0 else { return 0.5 }; let door = my == 0 ? mx : my, at = 2 + Int(noise.at(x.quotient(g) * 2 + (my == 0 ? 1 : 0), y.quotient(g), 31) * Float(g - 5)); return door >= at && door < at + 3 && door > 0 ? 0.5 : 0.86
        case .chessboard: let g = cell; return (x.quotient(g) + y.quotient(g)).remainder(2) == 0 ? 0.52 : 0.27
        case .maze: // Each cell opens to the north or the west: every room can be reached from every other.
            let g = max(4, cell / 3), cx = x.quotient(g), cy = y.quotient(g), north = noise.at(cx, cy, 41) < 0.5; if y.remainder(g) == 0, x.remainder(g) == 0 { return 0.86 }; if y.remainder(g) == 0 { return north && cy > 0 || cx == 0 && cy > 0 ? 0.5 : 0.86 }; if x.remainder(g) == 0 { return !(north && cy > 0) && cx > 0 ? 0.5 : 0.86 }; return 0.5
        case .clouds: return 0.16 + noise.hills(q / 16, 13, octaves: 2) * 0.5
        case .rivers: var n: Float = 0.54; for k in 0..<3 { let s = noise.at(k, 1, 51) * 6, off = (Float(k) - 1) * 0.6; let l = abs(uv.y - off - sin(uv.x * 3 + s) * 0.22); if l < 0.07 { n = min(n, 0.2 + l * 3) } }; return n
        case .spiral: let turn = (d * 2.6 - a / (2 * .pi)).truncatingRemainder(dividingBy: 1), k = abs((turn < 0 ? turn + 1 : turn) - 0.5) * 2; return d > 0.98 ? 0.2 : 0.62 - k * 0.42
        case .archipelago: return noise.hills(q / 11, 14, octaves: 2) * 0.74
        case .twins: let l = min(simd_distance(uv, SIMD2(-0.5, 0.1)), simd_distance(uv, SIMD2(0.5, -0.1))); return 0.66 - pow(l / 0.46, 2) * 0.3 } }

    /// Water runs down from high places to the nearest sea or low corner and cuts its bed.
    private static func rivers(_ n: inout [Float], _ w: Int, _ h: Int, _ noise: Noise, _ many: Int) { for k in 0..<min(12, many) { var best = 0, high: Float = -1; for s in 0..<24 { let i = Int(noise.at(k, s, 61) * Float(w * h - 1)); if n[i] > high { high = n[i]; best = i } }
        var i = best, seen = Set<Int>(); for _ in 0..<(w + h) { seen.insert(i); if n[i] < 0.34 { break }; var next = -1, low = Float.infinity; let x = i % w, y = i / w; for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] where x + dx >= 0 && y + dy >= 0 && x + dx < w && y + dy < h { let j = (y + dy) * w + x + dx; if !seen.contains(j), n[j] < low { low = n[j]; next = j } }
            n[i] = 0.33; if next < 0 { break }; if x + 1 < w, n[i + 1] > 0.34, noise.at(i, k, 62) < 0.45 { n[i + 1] = 0.345 }; i = next } } }

    /// Remains of whoever was here before.
    private static func ruins(_ land: inout Land, _ noise: Noise, _ many: Int) { for k in 0..<many { let x = 4 + Int(noise.at(k, 1, 71) * Float(land.width - 9)), y = 4 + Int(noise.at(k, 2, 71) * Float(land.depth - 9)), s = 2 + Int(noise.at(k, 3, 71) * 2); guard x > s, y > s else { continue }
        for dy in -s...s { for dx in -s...s where x + dx < land.width && y + dy < land.depth { let i = (y + dy) * land.width + x + dx, roll = noise.at(i, k, 72); guard !land[i].soil.isSea, land[i].soil.rawValue < Soil.mountain.rawValue, !land[i].isBuilt else { continue }
            if abs(dx) == s || abs(dy) == s { if roll < 0.55 { land.wall(i, .wallStone); land.edit(i) { $0.depth = UInt8(40 + roll * 200) } } } else if roll < 0.4 { land.edit(i) { $0.cover = .road; if $0.growth.isPlant { $0.growth = .none } } } else if roll > 0.93 { land.edit(i) { $0.growth = .bones; $0.stage = 0 } } } } } }

    /// Steps from the nearest built tile, up to 60.
    private static func distances(_ land: Land) -> [Int] { var d = [Int](repeating: 60, count: land.tiles.count), edge = land.tiles.indices.filter { land[$0].isBuilt }, k = 0; for i in edge { d[i] = 0 }
        while k < edge.count { let i = edge[k]; k += 1; if d[i] >= 59 { continue }; land.around(i) { if d[$0] > d[i] + 1 { d[$0] = d[i] + 1; edge.append($0) } } }; return d }

    /// A small picture of the world a plan would make, 0xRRGGBB, the lowest row first.
    public static func sketch(_ plan: WorldPlan, side: Int) -> [UInt32] { var l = Land(origin: .zero, width: side, depth: side); make(plan, &l); return l.tiles.map(colour) }
    /// One colour for a tile, for maps.
    public static func colour(_ t: Tile) -> UInt32 { if t.isBuilt { return 0x8A8F98 }; if t.cover.isWall { return 0x4F5561 }; if t.frost > 128 { return 0xE8F2F7 }; switch t.soil { case .deep: return 0x1F4E7A; case .ocean: return 0x2F6FA0; case .shallows: return 0x58A5C4; case .sand: return 0xE6D3A0; case .mountain: return 0x7D7A78; case .summit: return 0xF2F2F2
        case .hills, .soil: let b = t.biome.info; return t.growth == .tree ? b.second : t.soil == .hills && t.biome == .none ? 0x8C7F6A : b.colour } }
}
private extension Int { /// Rounded down, also below nothing.
    func quotient(_ n: Int) -> Int { (self >= 0 ? self : self - n + 1) / n }; func remainder(_ n: Int) -> Int { self - quotient(n) * n } }

/// Which country lies where: patches with ragged edges, warmer to one side.
private struct Countries { let noise: Noise, sites: [Biome], anywhere: Bool, warm: Float, size: Float
    private var regions: [SIMD2<Int>: Biome] = [:]
    init(_ plan: WorldPlan, _ noise: Noise, anywhere: Bool, warmth: Float) { (self.noise, self.anywhere, self.warm) = (noise, anywhere, warmth); sites = Biome.real.filter { $0.info.share > 0 }; size = plan.shape == .city ? 65 : 19 }
    mutating func at(_ p: SIMD2<Float>, height: Float, shape: WorldPlan.Shape, heights: [Float], width: Int) -> Biome {
        let warp: Float = shape == .city ? 26 : 9
        let q = p + (SIMD2(noise.hills(p / warp, 81, octaves: 2), noise.hills(p / warp, 82, octaves: 2)) - 0.5) * 14, g = (q / size).rounded(.down); var best = Float.infinity, site = SIMD2<Int>(0, 0)
        for dy in -1...1 { for dx in -1...1 { let x = Int(g.x) + dx, y = Int(g.y) + dy, c = (SIMD2(Float(x), Float(y)) + SIMD2(noise.at(x, y, 83), noise.at(x, y, 84))) * size, l = simd_distance(c, q); if l < best { best = l; site = SIMD2(x, y) } } }
        // On the city fringe, pick once per watershed. Judging the climate per tile
        // would re-roll the whole biome lottery at each step up a hillside.
        if shape == .city {
            if let region = regions[site] { return region }
            let centre = (SIMD2<Float>(site) + SIMD2(noise.at(site.x, site.y, 83), noise.at(site.x, site.y, 84))) * size
            let x = max(0, min(width - 1, Int(centre.x))), y = max(0, min(heights.count / width - 1, Int(centre.y)))
            let degrees = (noise.smooth(centre / 155, 85) - 0.5) * 90 + (warm - 0.5) * 90 - max(0, heights[y * width + x] - 0.6) * 60
            var coast = false
            for j in stride(from: max(0, y - 24), through: min(heights.count / width - 1, y + 24), by: 4) {
                for i in stride(from: max(0, x - 24), through: min(width - 1, x + 24), by: 4) where heights[j * width + i] < 0.36 { coast = true; break }
                if coast { break }
            }
            let weights = sites.map { b -> Float in
                if anywhere { return 1 }
                let info = b.info, delta = (info.warmth - degrees) / 15
                let water: Float = info.tags.contains(.wet) ? (coast ? 3 : 0.18) : 1
                return info.share * water * exp(-delta * delta)
            }
            var roll = weights.reduce(0, +) * noise.at(site.x, site.y, 86)
            let result = zip(sites, weights).first { roll -= $0.1; return roll < 0 }?.0 ?? .meadow
            regions[site] = result
            return result
        }
        // The warmth of the place, and of the whole world as the god asked for it.
        let degrees = (noise.smooth(SIMD2(Float(site.x), Float(site.y)) * 0.45, 85) - 0.5) * 90 + (warm - 0.5) * 90 - max(0, height - 0.6) * 60; var sum: Float = 0; let weights = sites.map { b -> Float in let x = b.info; var k = anywhere ? 1 : x.share * exp(-pow((x.warmth - degrees) / 32, 2)) + 0.004; if shape == .clouds, b == .cloudbed { k += 3 }; if b == .abyssShore, !anywhere { k *= height < 0.46 ? 2.5 : 0.2 }; if b == .oldServers, height > 0.6 { k *= 3 }; sum += k; return k }
        var x = noise.at(site.x, site.y, 86) * sum; for (b, k) in zip(sites, weights) { x -= k; if x < 0 { return b } }; return .meadow } }
