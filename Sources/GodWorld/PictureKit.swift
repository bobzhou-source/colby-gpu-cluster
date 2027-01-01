import Foundation
import simd
import VoxelEngine
import WorldSim

/// Builds small models out of blocks, in texels, 36 to a tile, standing at the middle of their footprint. The sides one sees are +x (right) and +y (left).
struct Kit {
    var boxes: [Box] = []
    var scale: Float = 1
    /// Which lamps: 0 always shine, 1 only while somebody is awake in there.
    static let awake: UInt16 = 1
    typealias C = UInt32
    static func up(_ c: C, _ k: Float = 0.14) -> C { GroundLook.lighter(c, k) }
    static func down(_ c: C, _ k: Float = 0.16) -> C { GroundLook.darker(c, k) }
    static func chance(_ a: Int, _ b: Int, _ salt: Int = 0) -> Float { Float(Dice.hash(UInt64(bitPattern: Int64(a &* 7919 &+ b &* 104729)), UInt64(bitPattern: Int64(salt))) % 1000) / 1000 }

    mutating func box(_ x0: Int, _ y0: Int, _ z0: Int, _ x1: Int, _ y1: Int, _ z1: Int, _ c: C, _ m: Material = .matte, glow: UInt8 = 0, group: UInt16 = 0) {
        guard x1 > x0, y1 > y0, z1 > z0 else { return }
        boxes.append(Box(low: SIMD3(Float(x0), Float(y0), Float(z0)), high: SIMD3(Float(x1), Float(y1), Float(z1)), color: c, material: m, emission: glow, emissionGroup: group)) }
    /// Width, depth and height round a middle.
    mutating func block(_ x: Int, _ y: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int, _ c: C, _ m: Material = .matte, glow: UInt8 = 0, group: UInt16 = 0) { box(x - w / 2, y - d / 2, z, x - w / 2 + w, y - d / 2 + d, z + h, c, m, glow: glow, group: group) }
    /// An upright drum.
    mutating func disc(_ x: Int, _ y: Int, _ z: Int, _ r: Float, _ h: Int, _ c: C, _ m: Material = .matte, flat: Float = 1, glow: UInt8 = 0, group: UInt16 = 0) { guard r > 0.6 else { return }; var from = 0, last = -1; let n = Int(r.rounded())
        func half(_ i: Int) -> Int { let v = (Float(i) + 0.5) / flat; return Int(max(0, r * r - v * v).squareRoot().rounded()) }
        for i in 0...n { let w = i < n ? half(i) : -2; if w != last { if last > 0 { box(x - last, y + from, z, x + last, y + i, z + h, c, m, glow: glow, group: group); box(x - last, y - i, z, x + last, y - from, z + h, c, m, glow: glow, group: group) }; from = i; last = w } } }
    /// A round thing, darker below, brighter towards the top, with a few bright specks. `high`: its height as a share of its width.
    mutating func ball(_ x: Int, _ y: Int, _ z: Int, _ r: Float, _ c: C, _ m: Material = .foliage, high: Float = 1, step: Int = 3, specks: C? = nil, seed: Int = 0, glow: UInt8 = 0) { let t = Int((r * high).rounded()); var k = -t
        while k < t { let u = (Float(k) + Float(step) / 2) / Float(t), w = r * max(0.05, 1 - u * u).squareRoot(); disc(x, y, z + t + k, w, step, u > 0.45 ? Kit.up(c, 0.16) : u > -0.25 ? c : Kit.down(c, 0.18), m, glow: glow); k += step }
        guard let s = specks else { return }; for i in 0..<max(4, Int(r)) { let a = Float(i) * 2.399 + Float(seed), v = Kit.chance(i, seed, 5) * 1.5 - 0.6, w = r * max(0, 1 - v * v).squareRoot() * 0.98; block(x + Int(cos(a) * w), y + Int(sin(a) * w), z + t + Int(v * Float(t)), 3, 3, 3, s, m, glow: glow) } }
    /// Narrower towards the top.
    mutating func cone(_ x: Int, _ y: Int, _ z: Int, _ r: Float, _ h: Int, _ c: C, _ m: Material = .foliage, step: Int = 4, curve: Float = 1, top: C? = nil) { var k = 0; while k < h { let u = Float(k) / Float(h), w = r * pow(1 - u, curve); disc(x, y, z + k, max(1, w), min(step, h - k), u > 0.8 ? top ?? Kit.up(c) : (k / step) % 2 == 0 ? c : Kit.up(c, 0.08), m); k += step } }
    /// Points on a line, as cubes: branches, cables, ropes.
    mutating func line(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ w: Int, _ c: C, _ m: Material = .wood, sag: Float = 0, glow: UInt8 = 0) { let n = max(1, Int(simd_length(b - a) / max(1, Float(w) * 0.8))); for i in 0...n { let u = Float(i) / Float(n), p = a + (b - a) * u - SIMD3(0, 0, sag * 4 * u * (1 - u)); block(Int(p.x.rounded()), Int(p.y.rounded()), Int(p.z.rounded()), w, w, w, c, m, glow: glow) } }

    // MARK: Parts of houses
    /// Four walls with a stone foot, beams at the corners and courses in the plaster.
    mutating func walls(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, _ z: Int, _ h: Int, _ s: Style, foot: Bool = true) { let c = s.wall
        if let art = s.art { boxes += art.walls([x0, y0, z], [x1, y1, z + h], facade: c); return }
        box(x0, y0, z, x1, y1, z + h, c, s.wallStuff)
        for k in stride(from: z + 7, to: z + h - 2, by: 7) { let i = k / 7; for (j, at) in stride(from: x0 + 5, to: x1 - 7, by: 12).enumerated() where Kit.chance(i, j, x1) < 0.45 { box(at, y1, k, at + 6, y1 + 1, k + 2, Kit.down(c, 0.09), s.wallStuff) }
            for (j, at) in stride(from: y0 + 5, to: y1 - 7, by: 12).enumerated() where Kit.chance(i, j, y1 + 3) < 0.45 { box(x1, at, k, x1 + 1, at + 6, k + 2, Kit.down(c, 0.09), s.wallStuff) } }
        if foot { box(x0 - 1, y0 - 1, z, x1 + 2, y1 + 2, z + 4, s.stone, .stone); box(x0 - 1, y0 - 1, z + 4, x1 + 1, y1 + 1, z + 5, Kit.up(s.stone), .stone) }
        for (x, y) in [(x0, y1), (x1, y0), (x1, y1)] { box(x - 2, y - 2, z + (foot ? 5 : 0), x + 2, y + 2, z + h, s.trim, s.trimStuff) }
        box(x0, y1, z + h - 3, x1, y1 + 1, z + h, s.trim, s.trimStuff); box(x1, y0, z + h - 3, x1 + 1, y1, z + h, s.trim, s.trimStuff) }
    /// `right`: on the +x side, else on +y. `at` runs along that side.
    mutating func window(_ right: Bool, _ face: Int, _ at: Int, _ z: Int, _ w: Int, _ h: Int, _ s: Style) { func b(_ a0: Int, _ a1: Int, _ z0: Int, _ z1: Int, _ out: Int, _ c: C, _ m: Material, _ g: UInt8 = 0) { right ? box(face - 1, a0, z0, face + out, a1, z1, c, m, glow: g, group: g > 0 ? Kit.awake : 0) : box(a0, face - 1, z0, a1, face + out, z1, c, m, glow: g, group: g > 0 ? Kit.awake : 0) }
        b(at - w / 2 - 1, at + w - w / 2 + 1, z - 1, z + h + 1, 1, s.trim, s.trimStuff); b(at - w / 2, at + w - w / 2, z, z + h, 2, s.pane, .glass, 190); if w > 4 { b(at, at + 1, z, z + h, 3, s.trim, s.trimStuff) }; b(at - w / 2 - 2, at + w - w / 2 + 2, z - 3, z - 1, 3, Kit.up(s.trim), s.trimStuff) }
    mutating func door(_ right: Bool, _ face: Int, _ at: Int, _ w: Int, _ h: Int, _ s: Style, z: Int = 0) { func b(_ a0: Int, _ a1: Int, _ z0: Int, _ z1: Int, _ out: Int, _ c: C, _ m: Material, _ g: UInt8 = 0) { right ? box(face - 1, a0, z + z0, face + out, a1, z + z1, c, m, glow: g) : box(a0, face - 1, z + z0, a1, face + out, z + z1, c, m, glow: g) }
        b(at - w / 2 - 2, at + w - w / 2 + 2, 0, h + 2, 2, s.trim, s.trimStuff); b(at - w / 2, at + w - w / 2, 1, h, 3, s.door, .wood); b(at, at + 1, 1, h, 4, Kit.down(s.door, 0.25), .wood); b(at + w / 2 - 3, at + w / 2 - 1, h / 2, h / 2 + 2, 4, 0xF2C75A, .metal); b(at - w / 2 - 1, at + w - w / 2 + 1, 0, 1, 6, s.stone, .stone) }
    /// A roof with its ridge along x or y, in courses of tiles, `over` hanging out. Its ends are closed with wall.
    mutating func gable(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, _ z: Int, _ h: Int, _ s: Style, alongX: Bool, over: Int = 5) { let half = (alongX ? y1 - y0 : x1 - x0) / 2 + over, n = max(1, h / 3)
        for i in 0..<n { let w = half - half * i / n, k = z + i * 3, c = i % 2 == 0 ? s.roof : s.roof2
            if alongX { let m = (y0 + y1) / 2; box(x0 - over + 2, m - w, k, x1 + over - 2, m + w, k + 3, c, s.roofStuff); if w > over + 3 { box(x1 - 1, m - w + 5, k, x1 + 1, m + w - 5, k + 3, i < 2 ? s.trim : s.wall, s.wallStuff) }
                box(x1 + over - 3, m - w, k, x1 + over - 1, m + w, k + 3, s.trim, s.trimStuff); if w > over + 3 { box(x1 + over - 3, m - w + 4, k, x1 + over - 1, m + w - 4, k + 3, s.gable ?? s.wall, s.wallStuff) }
                for (j, at) in stride(from: x0 - over + 4 + (i % 2) * 5, to: x1 + over - 8, by: 10).enumerated() where Kit.chance(i, j, z) < 0.5 { box(at, m + w - 1, k, at + 4, m + w + 1, k + 3, Kit.up(c, 0.1), s.roofStuff) } }
            else { let m = (x0 + x1) / 2; box(m - w, y0 - over + 2, k, m + w, y1 + over - 2, k + 3, c, s.roofStuff)
                box(m - w, y1 + over - 3, k, m + w, y1 + over - 1, k + 3, s.trim, s.trimStuff); if w > over + 3 { box(m - w + 4, y1 + over - 3, k, m + w - 4, y1 + over - 1, k + 3, s.gable ?? s.wall, s.wallStuff) }
                for (j, at) in stride(from: y0 - over + 4 + (i % 2) * 5, to: y1 + over - 8, by: 10).enumerated() where Kit.chance(i, j, z) < 0.5 { box(m + w - 1, at, k, m + w + 1, at + 4, k + 3, Kit.up(c, 0.1), s.roofStuff) } } }
        let k = z + n * 3; if alongX { let m = (y0 + y1) / 2; box(x0 - over + 1, m - 2, k - 1, x1 + over - 1, m + 2, k + 2, Kit.down(s.roof, 0.2), s.roofStuff) } else { let m = (x0 + x1) / 2; box(m - 2, y0 - over + 1, k - 1, m + 2, y1 + over - 1, k + 2, Kit.down(s.roof, 0.2), s.roofStuff) } }
    /// Four sides leaning in; `curve` > 1 sweeps them up like a tent or a pagoda.
    mutating func hip(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, _ z: Int, _ h: Int, _ s: Style, over: Int = 5, curve: Float = 1) { let n = max(2, h / 3), mx = (x0 + x1) / 2, my = (y0 + y1) / 2, a = Float(x1 - x0) / 2 + Float(over), b = Float(y1 - y0) / 2 + Float(over)
        for i in 0..<n { let u = pow(1 - Float(i) / Float(n), curve), w = max(2, Int(a * u)), d = max(2, Int(b * u)); box(mx - w, my - d, z + i * 3, mx + w, my + d, z + i * 3 + 3, i % 2 == 0 ? s.roof : s.roof2, s.roofStuff) }
        block(mx, my, z + n * 3, 4, 4, 5, s.metal, .metal) }
    mutating func chimney(_ x: Int, _ y: Int, _ z: Int, _ h: Int, _ s: Style) { block(x, y, z, 9, 9, h, s.stone, .stone); block(x, y, z + h, 11, 11, 3, Kit.down(s.stone), .stone); block(x, y, z + h + 3, 5, 5, 1, 0x2A2428) }
    /// A cloth on a pole.
    mutating func flag(_ x: Int, _ y: Int, _ z: Int, _ h: Int, _ c: C) { block(x, y, z, 2, 2, h, 0x7A6248, .wood); box(x + 1, y - 1, z + h - 12, x + 15, y + 1, z + h - 1, c); box(x + 15, y - 1, z + h - 11, x + 18, y + 1, z + h - 7, Kit.down(c)); box(x + 1, y + 1, z + h - 8, x + 15, y + 2, z + h - 5, Kit.up(c, 0.4)) }
    mutating func lantern(_ x: Int, _ y: Int, _ z: Int, _ c: C = 0xFFC45C) { block(x, y, z, 7, 7, 8, c, .glass, glow: 230); block(x, y, z + 8, 9, 9, 2, 0x4A3A34, .wood); block(x, y, z - 2, 5, 5, 2, 0x4A3A34, .wood) }
    mutating func post(_ x: Int, _ y: Int, _ z: Int, _ h: Int, _ c: C = 0x7D5B40, _ w: Int = 3) { block(x, y, z, w, w, h, c, .wood) }
    mutating func pebbles(_ n: Int, _ r: Float, _ seed: Int, _ c: C, _ m: Material = .stone, size: Int = 5) { for i in 0..<n { let a = Kit.chance(i, seed, 1) * 6.28, d = r * Kit.chance(i, seed, 2).squareRoot(), w = size - 2 + Int(Kit.chance(i, seed, 3) * 4); block(Int(cos(a) * d), Int(sin(a) * d), 0, w, w, max(2, w / 2), i % 2 == 0 ? c : Kit.up(c), m) } }

    // MARK: How far along
    /// Only what has been built so far, inside a scaffold.
    func rising(_ f: Float) -> Kit { var top: Float = 0, low = SIMD2<Float>(repeating: .infinity), high = SIMD2<Float>(repeating: -.infinity); for b in boxes { top = max(top, b.high.z); low = simd_min(low, SIMD2(b.low.x, b.low.y)); high = simd_max(high, SIMD2(b.high.x, b.high.y)) }
        let z = max(3, (top * f).rounded()); var k = Kit(); for b in boxes where b.low.z < z { var b = b; b.high.z = min(b.high.z, z); b.emission = 0; k.boxes.append(b) }
        let x0 = Int(low.x) - 1, x1 = Int(high.x) + 1, y0 = Int(low.y) - 1, y1 = Int(high.y) + 1, h = min(Int(top) + 4, Int(z) + 16), wood: C = 0xC79A62
        for (x, y) in [(x0, y1), ((x0 + x1) / 2, y1), (x1, y1), (x1, (y0 + y1) / 2), (x1, y0)] { k.block(x, y, 0, 2, 2, h, wood, .wood) }
        for p in stride(from: 14, to: h, by: 18) { k.box(x0, y1 - 2, p, x1, y1 + 2, p + 2, Kit.up(wood), .wood); k.box(x1 - 2, y0, p, x1 + 2, y1, p + 2, Kit.up(wood), .wood) }; k.line(SIMD3(Float(x0), Float(y1) + 1, 0), SIMD3(Float(x0) + 14, Float(y1) + 1, 16), 2, Kit.down(wood), .wood); return k }
    /// What is left of it: jagged stumps of wall, black where it burnt, and rubble.
    func ruined(_ seed: Int) -> Kit { var top: Float = 0, r: Float = 0; for b in boxes { top = max(top, b.high.z); r = max(r, b.high.x) }; var k = Kit()
        for (i, b) in boxes.enumerated() where b.low.z < top * 0.42 { var b = b; let wide = b.high.x - b.low.x > 12 || b.high.y - b.low.y > 12; b.color = GroundLook.mix(b.color, 0x3A3438, 0.45); b.emission = 0; b.high.z = min(b.high.z, max(b.low.z + 1, top * (0.12 + 0.2 * Kit.chance(i, seed))))
            if !wide || b.high.z < 7 { k.boxes.append(b); continue }
            let n = 4; for x in 0..<n { for y in 0..<n where x == 0 || y == 0 || x == n - 1 || y == n - 1 { var c = b; let w = (b.high - b.low) / Float(n); c.low.x = (b.low.x + w.x * Float(x)).rounded(); c.high.x = (b.low.x + w.x * Float(x + 1)).rounded(); c.low.y = (b.low.y + w.y * Float(y)).rounded(); c.high.y = (b.low.y + w.y * Float(y + 1)).rounded(); c.high.z = b.low.z + max(3, (b.high.z - b.low.z) * (0.35 + 1.3 * Kit.chance(x * 5 + y, i, seed))).rounded(); k.boxes.append(c) } } }
        k.pebbles(14, r * 0.95, seed, 0x6E666A, size: 8); for i in 0..<3 { let a = Float(i) * 2.1 + Float(seed % 7); k.line(SIMD3(cos(a) * r * 0.6, sin(a) * r * 0.6, 1), SIMD3(cos(a) * r * 0.1, sin(a) * r * 0.1, 15), 4, 0x3C3030, .wood) }; return k }
    /// Holes, patches and soot. `force` 0...1.
    func battered(_ force: Float, _ seed: Int) -> Kit { var k = self; for (i, b) in boxes.enumerated() where b.high.z - b.low.z > 9 && b.high.y - b.low.y > 14 && b.high.x - b.low.x > 9 && b.emission == 0 { for j in 0..<Int(2 + 5 * force) { let y = b.low.y + 4 + (b.high.y - b.low.y - 12) * Kit.chance(i, j, seed), z = b.low.z + 2 + (b.high.z - b.low.z - 8) * Kit.chance(i, j, seed + 1), x = b.low.x + 4 + (b.high.x - b.low.x - 12) * Kit.chance(i, j, seed + 2)
        k.box(Int(b.high.x), Int(y), Int(z), Int(b.high.x) + 1, Int(y) + 3 + j % 3 * 2, Int(z) + 4, 0x352D32); k.box(Int(x), Int(b.high.y), Int(z), Int(x) + 4 + j % 2 * 3, Int(b.high.y) + 1, Int(z) + 3, 0x352D32) } }; return k }
}

/// How a people builds.
struct Style {
    var art: (any PlaceArt)?
    enum Roof { case gable, hip, dome, mound, spire, pagoda, tent, shell }
    enum Charm { case none, vines, gears, lanterns, crystals, shells, bones, sweets, flowers, fish, wool, bells, feathers }
    var wall, trim, roof, roof2, door, stone: UInt32, pane: UInt32 = 0xFFD98C, metal: UInt32 = 0xE8B84C, gable: UInt32?, shape = Roof.gable, charm = Charm.none, flag: UInt32 = 0xD9483B
    var wallStuff = Material.matte, trimStuff = Material.wood, roofStuff = Material.slate
    init(_ wall: UInt32, _ trim: UInt32, _ roof: UInt32, _ door: UInt32, _ shape: Roof, _ charm: Charm = .none, flag: UInt32 = 0xD9483B, stone: UInt32 = 0xA39C98) { (self.wall, self.trim, self.roof, self.door, self.shape, self.charm, self.flag, self.stone) = (wall, trim, roof, door, shape, charm, flag, stone); roof2 = GroundLook.darker(roof, 0.12) }
    static func of(_ k: BodyKind?) -> Style { func with(_ s: Style, _ change: (inout Style) -> Void) -> Style { var s = s; change(&s); return s }
        switch k {
        case .orc: return with(Style(0xB48A5E, 0x5E4030, 0x8C4A34, 0x4A3028, .tent, .bones, flag: 0x3E8A3A, stone: 0x7E726A)) { $0.wallStuff = .wood; $0.roofStuff = .matte }
        case .elf: return with(Style(0xEFF4EA, 0xB9D8B0, 0x5FB59A, 0x7A5A88, .spire, .vines, flag: 0x4FB38A, stone: 0xC9D3C6)) { $0.pane = 0xBFFFE0 }
        case .dwarf: return with(Style(0x9A8F88, 0x6A4A34, 0x5D6470, 0x8A5A34, .gable, .none, flag: 0xD98A2E, stone: 0x77706E)) { $0.wallStuff = .stone }
        case .mossfolk: return with(Style(0x8A7552, 0x5E7A3E, 0x69A24E, 0x6B4A30, .mound, .flowers, flag: 0xA8D85A, stone: 0x7F8A6E)) { $0.roofStuff = .foliage; $0.wallStuff = .wood }
        case .tidefolk, .piranhafolk, .sealfolk: return with(Style(0xF3E6D6, 0x4E8FA6, 0x54C2BE, 0x2F6A86, .shell, .shells, flag: 0x2C9CC4, stone: 0xA9B7B4)) { $0.pane = 0xB6F5FF }
        case .brassfolk: return with(Style(0xC98F4A, 0x7C5430, 0xE0B050, 0x5A4238, .dome, .gears, flag: 0x7A4AA8, stone: 0x86786C)) { $0.wallStuff = .metal; $0.trimStuff = .metal; $0.roofStuff = .metal; $0.metal = 0xF4CE6A }
        case .lanternfolk: return with(Style(0x5C4668, 0x2F2438, 0x3E3A5E, 0x8A3A44, .pagoda, .lanterns, flag: 0xFFB23E, stone: 0x5A5264)) { $0.pane = 0xFFB650 }
        case .ravenfolk: return with(Style(0x4B4858, 0x2B2834, 0x34324A, 0x6A2F3C, .spire, .feathers, flag: 0x8A2FB4, stone: 0x56525E)) { $0.pane = 0xC58CFF }
        case .corgifolk: return with(Style(0xF6E8D0, 0xC9783A, 0xE89A4E, 0x3E7AA8, .mound, .bones, flag: 0x3E8AD8, stone: 0xC2A98C)) { $0.roof2 = 0xFFF3DC }
        case .catfolk, .foxfolk: return with(Style(0xF9E3C4, 0x8A4B3A, 0xE07A48, 0x5A3A5E, .pagoda, .bells, flag: 0xE0486A, stone: 0xA8988C)) { $0.metal = 0xFFD45A }
        case .wolffolk, .bearfolk, .hyenafolk: return with(Style(0x9C7450, 0x5A3E2C, 0x6E6A5E, 0x3E2C24, .gable, .bones, flag: 0x5A6E8A, stone: 0x857E78)) { $0.wallStuff = .wood }
        case .sheepfolk, .alpacafolk, .goatfolk, .capybarafolk: return with(Style(0xF4EFE6, 0x9A7A5A, 0xC9B8E0, 0x6A8A5A, .dome, .wool, flag: 0x8AC4E8, stone: 0xB4A898)) { $0.roofStuff = .matte }
        case .henfolk, .rabbitfolk, .cowfolk, .ratfolk: return with(Style(0xF8EBD2, 0xA8542E, 0xE6BC58, 0xB8402E, .gable, .flowers, flag: 0xE8B83E, stone: 0xB2A290)) { $0.roofStuff = .wood }
        case .monkeyfolk, .frogfolk, .crocodilefolk, .snakefolk: return with(Style(0xC9A062, 0x6A7A38, 0x7FA648, 0x7A4A2E, .tent, .vines, flag: 0x3EAA5A, stone: 0x8E927A)) { $0.wallStuff = .wood; $0.roofStuff = .foliage }
        case .unicornfolk, .petalfolk: return with(Style(0xFFF3FA, 0xE8A8D8, 0xC79AF0, 0x8A6AC8, .spire, .flowers, flag: 0xFF7ABE, stone: 0xDCCCE4)) { $0.pane = 0xFFE4FF }
        case .rhinofolk, .buffalofolk, .armadillofolk, .turtlefolk, .beetlefolk: return with(Style(0xBFA888, 0x6E5A48, 0x7A8A78, 0x5A4434, .dome, .none, flag: 0xC85A32, stone: 0x8C847A)) { $0.wallStuff = .stone; $0.roofStuff = .stone }
        case .penguinfolk: return with(Style(0xE4F2FC, 0x3A4A66, 0xF4FAFF, 0xF2983A, .dome, .fish, flag: 0x2E5A9A, stone: 0xA8C0D6)) { $0.roof2 = 0xD2E6F6 }
        case .crabfolk, .scorpionfolk: return with(Style(0xE8C48E, 0xA8482E, 0xD8623E, 0x6E3426, .shell, .shells, flag: 0xE84A2E, stone: 0xB89878))  { $0.wallStuff = .stone }
        case .candyfolk: return with(Style(0xFFE9D2, 0x9A5A38, 0xF77FA8, 0x7AD0E0, .gable, .sweets, flag: 0xFF5A8A, stone: 0xC98A5E)) { $0.roof2 = 0xFFC2D6; $0.trimStuff = .matte }
        case .garlicfolk: return with(Style(0xF7F2EC, 0xC8A8D0, 0xEDE4F2, 0x7A9A5A, .dome, .none, flag: 0xB890D0, stone: 0xC8BEC0)) { $0.roof2 = 0xDCC8E4; $0.roofStuff = .matte }
        case .lemonfolk: return with(Style(0xFFF7D0, 0x7A9A3A, 0xF8D838, 0x4E8A4A, .dome, .vines, flag: 0xFFE24A, stone: 0xC2BC9A)) { $0.roofStuff = .matte }
        case .etchfolk: return with(Style(0x5E8A5A, 0x3A4A34, 0xB4E84A, 0x2E3A2E, .dome, .gears, flag: 0xC8FF5A, stone: 0x6E7A66)) { $0.pane = 0xD8FF7A }
        case .crystalfolk: return with(Style(0xD2ECF8, 0x7AA8D8, 0x9AD4F4, 0x4A6AA8, .spire, .crystals, flag: 0x6AC8F8, stone: 0x9AB4CC)) { $0.wallStuff = .glass; $0.roofStuff = .glass; $0.pane = 0xE8FCFF }
        default: return Style(0xF3E2C2, 0x8A5A3A, 0xCF5A42, 0x3E6F8C, .gable, .none, flag: 0x3B7DD8) } }
}
