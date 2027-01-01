import Foundation
import simd
import VoxelEngine
import WorldSim

/// Everything that grows, lies about or stands loose on one tile.
enum Plants {
    typealias C = UInt32
    enum Crown { case round, tall, cone, blossom, willow, cable, reed, ember, palm, toadstool, crystal, puff, gear, lantern, moon, crooked, coral, scrap, cactus, copper, sweet, clove, bright, rack, port, lucky }
    static func crown(_ b: Biome) -> (Crown, leaf: C, speck: C, trunk: C) { switch b {
        case .none, .meadow: (.round, 0x5FA84E, 0x9BD468, 0x7D5B40)
        case .mosswood: (.tall, 0x3E8256, 0x8CCB74, 0x5F4C3A)
        case .blossom: (.blossom, 0xF59CC0, 0xFFE0EC, 0x6E4A48)
        case .reedmarsh: (.willow, 0x86A84E, 0xBFD078, 0x6A5840)
        case .cableJungle: (.cable, 0x2F9256, 0xF2A04A, 0x3E4A4C)
        case .coolantFen: (.willow, 0x4FC4B4, 0xC2FFF0, 0x5C7886)
        case .emberfield: (.ember, 0xE8602E, 0xFFC04A, 0x3A2C32)
        case .fanDunes: (.palm, 0x6FB050, 0xE8A24A, 0xB08050)
        case .toadstool: (.toadstool, 0xE24A3C, 0xFFF4E2, 0xF3E3CC)
        case .glasswood: (.crystal, 0x8FE0E4, 0xF2FFFF, 0x7FB4C8)
        case .frostrack: (.cone, 0x4F8E94, 0xF4FAFF, 0x5E4E48)
        case .cloudbed: (.puff, 0xF6F4FF, 0xFFD0E4, 0xB8A4C8)
        case .clockOrchard: (.gear, 0xD9A63E, 0xFFE690, 0x7E5636)
        case .lanternHollow: (.lantern, 0x3E6A66, 0xFFB84E, 0x3C3244)
        case .nightGarden: (.moon, 0x5A54B0, 0xA2F0FF, 0x342E58)
        case .carcosa: (.crooked, 0xE8C83A, 0xFFF08A, 0x4A3E2E)
        case .abyssShore: (.coral, 0xD85A7E, 0x5CF0CC, 0x7A3E6A)
        case .rustland: (.scrap, 0xB56A3C, 0xE8A85A, 0x6E5248)
        case .drywire: (.cactus, 0x5E9A62, 0xFF7E9A, 0x4A7E54)
        case .copperleaf: (.copper, 0xE08A4C, 0xFFD48A, 0x8A5238)
        case .sweetworks: (.sweet, 0xFF6E9C, 0xFFF2F6, 0xFFF4E8)
        case .clovehill: (.clove, 0xF6F0EA, 0xC9A4DA, 0x7FB060)
        case .brightgrove: (.bright, 0xF8E45A, 0xFFFFFF, 0xEDE2C8)
        case .oldServers: (.rack, 0x4C5866, 0x6AF09A, 0x3E4854)
        case .portfield: (.port, 0x4E88C8, 0xFFD45A, 0x5A6A80)
        case .luckyfield: (.lucky, 0x4CB85E, 0xFFD43A, 0x8A6238) } }

    static func tree(_ b: Biome, _ v: Int) -> Kit { var k = Kit(); let (how, leaf, speck, bark) = crown(b), t = v * 5, r = Float(15 + v * 2 % 5)
        func trunk(_ h: Int, _ w: Int = 6) { k.block(0, 0, 0, w + 4, w + 2, 3, Kit.down(bark), .wood); k.block(0, 0, 3, w, w, h - 3, bark, .wood); k.box(w / 2, -w / 2 + 1, 5, w / 2 + 1, w / 2 - 2, h - 2, Kit.up(bark), .wood) }
        func drop(_ x: Int, _ y: Int, _ z: Int, _ n: Int, _ c: C, _ tip: C, glow: UInt8 = 0) { k.box(x, y, z - n, x + 2, y + 2, z, c, .foliage); k.box(x - 1, y - 1, z - n - 3, x + 2, y + 2, z - n, tip, .foliage, glow: glow) }
        switch how {
        case .round: trunk(20 + t); k.ball(0, 0, 14 + t, r, leaf, high: 0.86, specks: speck, seed: v); k.ball(v == 1 ? -11 : 11, 7, 12 + t, r * 0.6, leaf, high: 0.9, specks: speck, seed: v + 3); k.ball(3, v == 2 ? 11 : -10, 24 + t, r * 0.58, Kit.up(leaf, 0.08), specks: speck, seed: v + 5)
        case .tall: trunk(34 + t, 8); for i in 0..<3 { k.line(SIMD3(0, 0, 14 + Float(i) * 6), SIMD3(Float([13, -4, 8][i]), Float([4, 13, 11][i]), 20 + Float(i) * 7), 3, bark) }; k.ball(0, 0, 26 + t, r + 1, leaf, high: 0.6, specks: speck, seed: v); k.ball(2, 1, 40 + t, r * 0.72, Kit.up(leaf, 0.06), high: 0.75, specks: speck, seed: v + 2); k.ball(8, 9, 20 + t, 8, leaf, specks: speck, seed: 4); drop(12, 8, 32 + t, 14, Kit.up(leaf), speck); drop(4, 14, 30 + t, 10, Kit.up(leaf), speck)
        case .cone: trunk(12); k.cone(0, 0, 9, r + 1, 18, leaf); k.cone(0, 0, 21, r * 0.82, 18, leaf); k.cone(0, 0, 33 + t, r * 0.6, 18, leaf, top: speck); if t > 0 { k.disc(0, 0, 30, 6, t + 4, leaf, .foliage) }; for i in 0..<9 { let a = Float(i) * 2.4; k.block(Int(cos(a) * r * 0.8), Int(sin(a) * r * 0.8), 12 + i * 4, 5, 5, 2, speck) }
        case .blossom: trunk(16 + t, 6); k.line(SIMD3(0, 0, 14 + Float(t)), SIMD3(11, 5, 27 + Float(t)), 4, bark); k.line(SIMD3(0, 0, 14 + Float(t)), SIMD3(-10, 6, 26 + Float(t)), 4, bark); k.ball(0, -2, 20 + t, r, leaf, .foliage, high: 0.66, specks: speck, seed: v); k.ball(12, 5, 20 + t, r * 0.62, Kit.up(leaf, 0.12), specks: speck, seed: v + 1); k.ball(-10, 8, 18 + t, r * 0.58, leaf, specks: speck, seed: v + 2); for i in 0..<6 { let a = Float(i) * 1.9 + Float(v); k.block(Int(cos(a) * 15), Int(sin(a) * 15), 0, 3, 3, 1, speck) }
        case .willow: trunk(28 + t, 7); k.ball(0, 0, 22 + t, r, leaf, high: 0.55, specks: speck, seed: v); for i in 0..<12 { let a = Float(i) * 0.5236, n = 10 + (i * 7 + v * 3) % 12; drop(Int(cos(a) * r * 0.92), Int(sin(a) * r * 0.92), 31 + t, n, i % 2 == 0 ? leaf : Kit.up(leaf), speck, glow: b == .coolantFen ? 120 : 0) }
        case .cable: trunk(36 + t, 8); for i in 0..<3 { k.block(0, 0, 8 + i * 11, 10, 10, 2, speck, .metal) }; k.ball(0, 0, 30 + t, r + 1, leaf, high: 0.5, specks: Kit.up(leaf, 0.3), seed: v)
            for i in 0..<7 { let a = Float(i) * 0.9, x = cos(a) * (r + 1), y = sin(a) * (r + 1); k.line(SIMD3(x * 0.7, y * 0.7, 38 + Float(t)), SIMD3(x * 1.05, y * 1.05, 10 + Float(i * 5 % 13)), 2, [0x3A3F4A, 0xE0583E, 0x3E78C8, speck][i % 4], .matte); k.block(Int(x * 1.05), Int(y * 1.05), 6 + i * 5 % 13, 5, 5, 4, speck, .metal) }
        case .reed: break
        case .ember: trunk(18 + t, 7); k.line(SIMD3(0, 0, 14 + Float(t)), SIMD3(12, 3, 32 + Float(t)), 4, bark); k.line(SIMD3(0, 0, 12 + Float(t)), SIMD3(-9, 9, 28 + Float(t)), 4, bark); k.line(SIMD3(0, 0, 16 + Float(t)), SIMD3(1, -4, 40 + Float(t)), 4, bark); for (i, p) in [(12, 3, 30), (-9, 9, 26), (1, -4, 36)].enumerated() { k.ball(p.0, p.1, p.2 + t, 9 - Float(i), leaf, high: 0.8, specks: speck, seed: v + i, glow: 70) }; k.box(4, -1, 6, 5, 1, 16, speck, glow: 220); k.box(-1, 4, 4, 1, 5, 12, speck, glow: 220)
        case .palm: for i in 0..<9 + v { k.block(i * i / 9, 0, i * 4, 6 - i / 5, 6 - i / 5, 4, i % 2 == 0 ? bark : Kit.up(bark), .wood) }; let x = (8 + v) * (8 + v) / 9, z = Float(37 + v * 4); for i in 0..<8 { let a = Float(i) * 0.785 + 0.3, p = SIMD3(Float(x), 0, z), q = p + SIMD3(cos(a) * 10, sin(a) * 10, 5), e = p + SIMD3(cos(a) * 20, sin(a) * 20, -7); k.line(p, q, 4, i % 2 == 0 ? leaf : Kit.up(leaf), .foliage); k.line(q, e, 3, i % 2 == 0 ? Kit.up(leaf) : leaf, .foliage) }; for (a, c) in [(4, 3), (-3, 4), (4, -4)] { k.block(x + a, c, Int(z) - 4, 5, 5, 5, speck) }
        case .toadstool: k.disc(0, 0, 0, 6, 26 + t, bark); k.disc(0, 0, 0, 8, 4, Kit.down(bark)); k.disc(0, 0, 18 + t, 9, 2, Kit.up(bark)); let z = 24 + t; k.disc(0, 0, z, r + 1, 3, Kit.down(bark, 0.1)); for (i, w) in [Float(1.12), 1.08, 0.94, 0.7, 0.36].enumerated() { k.disc(0, 0, z + 3 + i * 4, (r + 1) * w, 4, i > 2 ? Kit.up(leaf, 0.1) : leaf) }; for i in 0..<8 { let a = Float(i) * 2.4 + Float(v), u = [Float(1.1), 0.98, 0.8, 0.5][i % 4]; k.block(Int(cos(a) * r * u), Int(sin(a) * r * u), z + 4 + i % 4 * 4, 6, 6, 4, speck) }
        case .crystal: for (i, p) in [(0, 0, 50 + t, 9), (10, 3, 30, 7), (-9, 5, 34, 7), (2, 11, 22, 6), (4, -10, 38, 6)].enumerated() { k.block(p.0, p.1, 0, p.3, p.3, p.2 * 2 / 3, i % 2 == 0 ? leaf : bark, .glass, glow: 26); k.block(p.0, p.1, p.2 * 2 / 3, p.3 - 3, p.3 - 3, p.2 / 4, Kit.up(leaf, 0.3), .glass, glow: 60); k.block(p.0, p.1, p.2 * 11 / 12, 2, 2, p.2 / 12 + 2, speck, .glass, glow: 120) }
        case .puff: trunk(22 + t, 5); k.ball(0, 0, 18 + t, r, leaf, .matte, high: 0.7, specks: speck, seed: v); k.ball(10, 7, 22 + t, r * 0.65, speck, .matte, high: 0.8); k.ball(-9, 4, 28 + t, r * 0.6, leaf, .matte, high: 0.8); k.ball(2, -5, 34 + t, r * 0.55, Kit.up(speck), .matte)
        case .gear: trunk(24 + t, 6); func cog(_ x: Int, _ y: Int, _ z: Int, _ w: Float, _ c: C) { k.disc(x, y, z, w, 4, c, .metal); for i in 0..<8 { let a = Float(i) * 0.785; k.block(x + Int(cos(a) * (w + 1)), y + Int(sin(a) * (w + 1)), z, 5, 5, 4, c, .metal) }; k.disc(x, y, z + 4, w * 0.4, 2, 0x6A4630, .metal) }
            cog(0, 0, 22 + t, r, leaf); cog(4, 2, 30 + t, r * 0.7, Kit.up(leaf)); cog(-2, 1, 38 + t, r * 0.45, speck); for i in 0..<5 { let a = Float(i) * 1.3; k.block(Int(cos(a) * r * 0.85), Int(sin(a) * r * 0.85), 16 + t, 4, 4, 5, [0xE0523E, 0xF6EBD0][i % 2]) }
        case .lantern: trunk(32 + t, 6); k.line(SIMD3(0, 0, 24 + Float(t)), SIMD3(15, 2, 33 + Float(t)), 3, bark); k.line(SIMD3(0, 0, 20 + Float(t)), SIMD3(-3, 15, 30 + Float(t)), 3, bark); k.ball(0, -2, 28 + t, r * 0.95, leaf, high: 0.55, specks: Kit.up(leaf), seed: v); for (x, y, z) in [(15, 2, 20), (-3, 15, 16), (11, 11, 25)] { k.box(x, y, z + t + 8, x + 1, y + 1, z + t + 14, bark, .wood); k.lantern(x, y, z + t, speck) }
        case .moon: trunk(26 + t, 5); k.line(SIMD3(0, 0, 18 + Float(t)), SIMD3(9, 9, 30 + Float(t)), 3, bark); k.ball(0, 0, 24 + t, r, leaf, high: 0.72, specks: speck, seed: v, glow: 24); k.ball(10, 9, 28 + t, r * 0.5, Kit.up(leaf, 0.14), specks: speck, seed: v + 1, glow: 50); for i in 0..<5 { let a = Float(i) * 1.4 + 0.4; k.block(Int(cos(a) * r), Int(sin(a) * r), 22 + t + i * 3, 4, 4, 4, speck, glow: 230) }
        case .crooked: k.block(0, 0, 0, 9, 9, 4, bark, .wood); k.line(SIMD3(0, 0, 0), SIMD3(-7, 3, 16), 6, bark); k.line(SIMD3(-7, 3, 16), SIMD3(4, 0, 32 + Float(t)), 5, bark); k.line(SIMD3(4, 0, 32 + Float(t)), SIMD3(-4, 2, 46 + Float(t)), 4, bark); k.line(SIMD3(4, 0, 30 + Float(t)), SIMD3(17, 4, 40 + Float(t)), 3, bark); k.line(SIMD3(-6, 3, 18), SIMD3(-3, 17, 28), 3, bark); for (i, p) in [(17, 4, 38), (-4, 2, 44), (-3, 17, 26)].enumerated() { for j in 0..<4 { k.block(p.0 + [0, 4, -4, 1][j], p.1 + [0, 2, 3, -4][j], p.2 + t + [2, -3, 0, -6][j], 5, 5, 6 + i, j == 0 ? speck : leaf, .foliage) } }
        case .coral: for (i, e) in [SIMD3<Float>(0, 0, 40), [14, 2, 32], [-12, 6, 30], [2, 14, 26], [6, -12, 36]].enumerated() { let m = SIMD3(e.x * 0.7, e.y * 0.7, e.z * 0.45); k.line(SIMD3(0, 0, 0), m, 6, bark, .matte); k.line(m, e + SIMD3(0, 0, Float(t)), 4, i % 2 == 0 ? leaf : Kit.up(leaf), .matte); k.block(Int(e.x), Int(e.y), Int(e.z) + t, 6, 6, 5, speck, glow: 170) }
        case .scrap: trunk(30 + t, 6); for (i, p) in [(9, 2, 18), (-6, 8, 24), (3, 10, 32), (5, -6, 36), (-2, 0, 42)].enumerated() { k.block(p.0, p.1, p.2 + t, 18 - i * 2, 14 - i, 2, i % 2 == 0 ? leaf : Kit.down(leaf), .metal); k.block(p.0 + 2, p.1 + 1, p.2 + t + 2, 8, 6, 1, speck, .metal) }; k.block(4, 4, 8, 8, 8, 7, 0x7E8C98, .metal); k.block(9, 4, 10, 2, 4, 3, 0xF0583A, glow: 200)
        case .cactus: k.disc(0, 0, 0, 7, 36 + t, bark, .foliage); k.disc(0, 0, 36 + t, 5, 3, Kit.up(bark), .foliage); k.box(2, 7, 2, 4, 8, 34 + t, Kit.up(bark, 0.25), .foliage); k.box(7, -3, 2, 8, -1, 34 + t, Kit.up(bark, 0.25), .foliage); k.box(5, -3, 14, 16, 3, 20, leaf, .foliage); k.box(11, -3, 20, 17, 3, 32, leaf, .foliage); k.box(-3, 5, 20, 3, 15, 26, leaf, .foliage); k.box(-3, 10, 26, 3, 16, 36, leaf, .foliage); for (x, y, z) in [(0, 0, 39 + t), (14, 0, 32), (0, 13, 36)] { k.block(x, y, z, 6, 6, 3, speck); k.block(x, y, z + 3, 2, 2, 2, 0xFFE27A) }
        case .copper: trunk(20 + t, 5); for i in 0..<4 { let w = r * [1, 0.86, 0.66, 0.4][i]; k.disc(0, 0, 16 + t + i * 8, w, 3, i % 2 == 0 ? leaf : Kit.up(leaf), .metal); k.disc(0, 0, 19 + t + i * 8, w * 0.6, 5, 0x3E9C74, .foliage) }; for i in 0..<6 { let a = Float(i) * 1.047; k.block(Int(cos(a) * r), Int(sin(a) * r), 13 + t, 3, 3, 4, speck, .metal, glow: 60) }
        case .sweet: if v == 0 { k.block(0, 0, 0, 4, 4, 30, bark); for z in stride(from: 2, to: 28, by: 8) { k.block(0, 0, z, 5, 5, 3, leaf) }; for (i, w) in [Float(0.75), 0.95, 1, 0.95, 0.75].enumerated() { k.disc(0, 0, 26 + i * 5, r * w, 5, i % 2 == 0 ? leaf : speck) } } else { for z in 0..<9 { k.block(0, 0, z * 4, 6, 6, 4, z % 2 == 0 ? bark : leaf) }; for i in 0..<4 { k.block(i * 4 + 3, 0, 36 + [2, 4, 3, -2][i], 6, 6, 5, i % 2 == 0 ? leaf : bark) }; k.block(15, 0, 28, 6, 6, 7, bark); k.ball(-2, 4, 0, 7, v == 1 ? 0x7AD8E0 : 0xB88AF0, .matte, high: 0.8, specks: speck) }
        case .clove: k.block(0, 0, 0, 5, 5, 24 + t, bark, .foliage); k.line(SIMD3(0, 0, 8), SIMD3(12, 3, 20), 3, bark, .foliage); k.line(SIMD3(0, 0, 6), SIMD3(2, 12, 18), 3, bark, .foliage); for (i, w) in [Float(0.5), 0.85, 0.95, 0.9, 0.7, 0.42, 0.2].enumerated() { k.disc(0, 0, 20 + t + i * 4, r * w, 4, i % 2 == 0 ? leaf : Kit.down(leaf, 0.05)) }; for i in 0..<6 { let a = Float(i) * 1.047; k.box(Int(cos(a) * r * 0.86) - 1, Int(sin(a) * r * 0.86) - 1, 25 + t, Int(cos(a) * r * 0.86) + 2, Int(sin(a) * r * 0.86) + 2, 38 + t, speck) }; k.block(0, 0, 47 + t, 3, 3, 8, bark, .foliage)
        case .bright: trunk(30 + t, 5); k.ball(0, 0, 24 + t, r, leaf, high: 0.95, specks: speck, seed: v, glow: 40); k.ball(9, 8, 20 + t, r * 0.5, Kit.up(leaf, 0.25), specks: speck, seed: v + 1, glow: 60); k.disc(0, 0, 56 + t, r * 0.62, 2, 0xFFF6B8, glow: 200)
        case .rack: let h = 38 + t * 2; k.box(-9, -8, 0, 9, 8, h, leaf, .metal); k.box(-10, -9, 0, 10, 9, 2, Kit.down(leaf), .metal); for z in stride(from: 6, to: h - 4, by: 6) { k.box(9, -6, z, 10, 6, z + 4, 0x2A323C, .metal); k.box(10, 3, z + 1, 11, 5, z + 3, z % 4 == 0 ? speck : 0xFFB84E, glow: 230); k.box(-7, 8, z, 7, 9, z + 3, Kit.up(leaf, 0.12), .metal) }; k.ball(-4, 2, h - 3, 9, 0x6EAE5E, high: 0.5, specks: 0xB4DE7A, seed: v); k.box(-9, 9, h - 16, -4, 11, h, 0x6EAE5E, .foliage); k.box(9, -8, h - 11, 11, -4, h, 0x7FBF68, .foliage)
        case .port: trunk(24 + t, 5); for i in 0..<3 { let w = 24 - i * 7, z = 22 + t + i * 10; k.block(0, 0, z, w, w, 9, i % 2 == 0 ? leaf : Kit.up(leaf), .metal); for j in stride(from: -w / 2 + 3, to: w / 2 - 4, by: 7) { k.box(w / 2, j, z + 2, w / 2 + 1, j + 4, z + 6, 0x1E2A3C); k.box(j, w / 2, z + 2, j + 4, w / 2 + 1, z + 6, 0x1E2A3C); k.box(w / 2, j, z + 6, w / 2 + 1, j + 2, z + 7, speck, glow: 220) } }
        case .lucky: trunk(22 + t, 6); for (x, y) in [(9, 9), (-9, 9), (9, -9), (-9, -9)] { k.ball(x, y, 20 + t, 11, leaf, high: 0.8, specks: speck, seed: x + v) }; k.ball(0, 0, 30 + t, 11, Kit.up(leaf), high: 0.8, specks: speck, seed: v, glow: 0); for i in 0..<5 { let a = Float(i) * 1.26; k.block(Int(cos(a) * 17), Int(sin(a) * 17), 21 + t, 4, 4, 4, speck, .metal, glow: 80) } }
        return k }

    static func bush(_ b: Biome, _ v: Int, fruit: Bool) -> Kit { var k = Kit(); let (how, leaf, speck, bark) = crown(b)
        switch how {
        case .crystal: for (x, y, h, w) in [(0, 0, 16, 6), (7, 2, 10, 5), (-6, 5, 12, 5), (2, 8, 7, 4)] { k.block(x, y, 0, w, w, h, leaf, .glass, glow: 24); k.block(x, y, h, w - 2, w - 2, 3, speck, .glass, glow: 90) }
        case .rack, .port, .scrap: k.block(0, 0, 0, 16, 14, 10, leaf, .metal); k.block(3, 2, 10, 9, 8, 6, Kit.up(leaf), .metal); k.box(8, -4, 3, 9, 3, 7, 0x222A34); k.box(9, 0, 4, 10, 2, 6, speck, glow: 200); k.ball(-6, 5, 0, 7, 0x6EAE5E, specks: 0xA8D878)
        case .cactus: k.ball(0, 0, 0, 9, leaf, high: 0.8, specks: 0xE8F0C0, seed: v); k.block(0, 0, 14, 5, 5, 3, speck)
        case .palm, .reed, .willow: for i in 0..<9 { let a = Float(i) * 0.7; k.line(SIMD3(0, 0, 0), SIMD3(cos(a) * 11, sin(a) * 11, 9 + Float(i % 3) * 4), 2, i % 2 == 0 ? leaf : Kit.up(leaf), .foliage) }
        case .coral: for i in 0..<6 { let a = Float(i) * 1.05; k.line(SIMD3(0, 0, 0), SIMD3(cos(a) * 8, sin(a) * 8, 10 + Float(i % 3) * 3), 3, i % 2 == 0 ? leaf : bark, .matte); k.block(Int(cos(a) * 8), Int(sin(a) * 8), 11 + i % 3 * 3, 4, 4, 3, speck, glow: 160) }
        default: let m: Material = how == .puff || how == .sweet ? .matte : .foliage, g: UInt8 = how == .moon || how == .ember ? 40 : 0; k.ball(0, 0, 0, 10, leaf, m, high: 0.75, specks: speck, seed: v, glow: g); k.ball(8, 4, 0, 7, Kit.up(leaf, 0.06), m, high: 0.8, specks: speck, seed: v + 1, glow: g); k.ball(-6, 7, 0, 6, leaf, m, high: 0.8, glow: g) }
        if fruit { let c: C = switch how { case .sweet: 0x7AD8E8; case .moon: 0xB6F4FF; case .gear: 0xF8E27A; case .ember: 0xFFD04A; case .rack, .port: 0xFF6A5A; case .cone: 0x5A7AE8; case .clove: 0x9A5AC8; default: 0xE8403E }, lit: UInt8 = how == .moon || how == .ember ? 200 : 0
            for i in 0..<9 { let a = Float(i) * 2.4; k.block(Int(cos(a) * 10) + 2, Int(sin(a) * 9) + 3, 4 + i * 7 % 10, 4, 4, 4, c, glow: lit); k.block(Int(cos(a) * 10) + 2, Int(sin(a) * 9) + 3, 8 + i * 7 % 10, 2, 2, 1, Kit.up(c, 0.5)) } }
        return k }

    static func flower(_ b: Biome, _ v: Int) -> Kit { var k = Kit(); let (_, leaf, speck, _) = crown(b); let lit: UInt8 = b == .nightGarden || b == .lanternHollow ? 210 : b == .emberfield || b == .abyssShore ? 140 : 0
        let colours: [C] = switch b { case .none, .meadow: [0xFF8FB4, 0xFFFFFF, 0xF7D348]; case .fanDunes, .drywire: [0xFF7A5A, 0xFFC24A, 0xF2569A]; case .frostrack, .glasswood: [0x8FC8FF, 0xFFFFFF, 0xB8A4FF]; case .nightGarden: [0x8FF0FF, 0xD8A4FF, 0x6AFFD0]; default: [speck, Kit.up(leaf, 0.4), 0xFFFFFF] }
        for i in 0..<4 { let x = [-9, 8, 1, 5][i], y = [3, 7, -8, -1][i], h = 7 + (i * 5 + v * 3) % 7, c = colours[(i + v) % 3]; k.block(x, y, 0, 2, 2, h, 0x4E8A46, .foliage); k.block(x + 2, y, 2, 3, 2, 2, 0x67A854, .foliage); k.block(x, y, h, 7, 3, 3, c, glow: lit); k.block(x, y, h, 3, 7, 3, c, glow: lit); k.block(x, y, h + 3, 3, 3, 1, 0xFFD94E, glow: lit) }; return k }
    static func grass(_ b: Biome, _ v: Int) -> Kit { var k = Kit(); let (how, leaf, speck, _) = crown(b), g = how == .reed || how == .willow; for i in 0..<9 { let x = Int(Kit.chance(i, v, 1) * 26) - 13, y = Int(Kit.chance(i, v, 2) * 26) - 13, h = (g ? 14 : 6) + Int(Kit.chance(i, v, 3) * 7); k.block(x, y, 0, 2, 2, h, i % 3 == 0 ? Kit.up(leaf, 0.2) : leaf, .foliage); if i % 3 == 0 { k.block(x, y, h, 3, 3, g ? 6 : 2, g ? 0x9A6238 : speck) } }; return k }
    static func mushroom(_ b: Biome, _ v: Int) -> Kit { var k = Kit(); let c: C = switch b { case .nightGarden: 0x58E0E8; case .abyssShore: 0x7A5AE0; case .emberfield: 0xFF8A3A; case .frostrack: 0x8AB8F0; case .carcosa: 0xF0D040; default: [0xE24A3C, 0xD98A3E, 0xB05AC8][v % 3] }, g: UInt8 = b == .nightGarden || b == .abyssShore ? 170 : 0
        for (x, y, h, r) in [(0, 0, 13, Float(8)), (9, 6, 7, 5), (-8, 7, 5, 4)] { k.disc(x, y, 0, r * 0.35 + 0.6, h, 0xF6E8D2); k.disc(x, y, h, r, 3, c, glow: g); k.disc(x, y, h + 3, r * 0.75, 3, Kit.up(c, 0.1), glow: g); k.disc(x, y, h + 6, r * 0.36, 2, Kit.up(c, 0.2), glow: g); k.block(x + Int(r * 0.6), y + 1, h + 3, 3, 3, 2, 0xFFF6E6); k.block(x, y + Int(r * 0.6), h + 2, 3, 3, 3, 0xFFF6E6) }; return k }
    static func wheat(_ stage: Int, _ v: Int) -> Kit { var k = Kit(); let h = [5, 11, 17][stage], stalk: C = [0x7FC04E, 0xA8C850, 0xE2B648][stage], ear: C = [0x9AD45E, 0xCBD660, 0xF8D872][stage]
        for y in stride(from: -14, through: 13, by: 7) { for x in stride(from: -15, through: 14, by: 5) { let j = Int(Kit.chance(x, y, v) * 4); k.block(x, y + j / 2, 0, 2, 2, h - j, j % 2 == 0 ? stalk : Kit.up(stalk, 0.12), .foliage); if stage > 0 { k.block(x + j % 2, y + j / 2, h - j, 3, 3, stage * 3, j > 2 ? Kit.up(ear) : ear, .foliage) } } }; return k }
    static func ore(_ g: Growth, _ b: Biome, _ v: Int) -> Kit { var k = Kit(); let rock = GroundLook.rock(b).base, (c, m, glow): (C, Material, UInt8) = switch g { case .copper: (0xF08A4C, .metal, 0); case .silicon: (0x7E9AD8, .glass, 40); case .gold: (0xFFD23E, .metal, 60); case .cobalt: (0x3E6AF0, .glass, 90); case .moonstone: (0xD8F0FF, .glass, 190); default: (Kit.up(rock, 0.2), .stone, 0) }
        k.ball(0, 0, -5, 12 + Float(v), rock, .stone, high: 0.8, step: 4); k.ball(9, 5, -3, 8, Kit.up(rock, 0.07), .stone, high: 0.8, step: 4); k.ball(-8, 7, -3, 6, Kit.down(rock, 0.06), .stone, high: 0.8, step: 3)
        if g == .stone { k.block(4, 4, 12, 7, 5, 2, 0x86AE68, .foliage); return k }
        for (i, p) in [(8, 1, 9), (2, 10, 8), (-2, -1, 13), (13, 8, 4), (5, 7, 11), (-8, 12, 3)].enumerated() { let w = 4 + (i + v) % 3; if m == .glass { k.block(p.0, p.1, p.2, w, w, w + 6, c, m, glow: glow); k.block(p.0, p.1, p.2 + w + 6, w - 2, w - 2, 3, Kit.up(c, 0.4), m, glow: glow) } else { k.block(p.0, p.1, p.2, w + 1, w + 1, w, c, m, glow: glow); k.block(p.0 + 1, p.1 + 1, p.2 + w, 2, 2, 1, Kit.up(c, 0.5), m, glow: glow) } }; return k }
    static func bones(_ v: Int) -> Kit { var k = Kit(); let c: C = 0xF0E8D2; if v == 0 { k.block(8, 4, 0, 11, 10, 9, c); k.box(13, 1, 3, 14, 4, 6, 0x2E2630); k.box(13, 6, 3, 14, 9, 6, 0x2E2630); k.box(12, 2, 0, 15, 8, 2, Kit.up(c)); k.line(SIMD3(0, 2, 1), SIMD3(-14, -2, 1), 3, c, .matte); for i in 0..<4 { k.box(-3 - i * 3, -8, 0, -2 - i * 3, 9, 5 - i % 2, Kit.up(c)) } } else { for i in 0..<5 { let x = i * 6 - 12; k.box(x, -9, 0, x + 2, -7, 11 - abs(i - 2) * 2, c); k.box(x, 7, 0, x + 2, 9, 11 - abs(i - 2) * 2, c); k.box(x, -8, 10 - abs(i - 2) * 2, x + 2, 8, 12 - abs(i - 2) * 2, Kit.up(c)) }; k.box(-15, -2, 0, 14, 1, 3, Kit.down(c, 0.08)) }; return k }

    enum Condition: UInt8, CaseIterable {
        case healthy, tainted, charred, smouldering
        init(_ t: Tile) {
            if t.growth == .tree && (t.char >= 32 || t.fire >= 40) { self = t.fire > 0 ? .smouldering : .charred }
            else { self = t.taint >= 32 ? .tainted : .healthy }
        }
    }
    static func model(_ g: Growth, _ b: Biome, _ v: Int, _ stage: Int, _ condition: Condition = .healthy) -> Kit {
        if g == .tree, condition == .charred || condition == .smouldering {
            var k = Kit()
            let h = 25 + 4 * v, bark = GroundLook.mix(crown(b).trunk, 0x56443F, 0.8)
            k.block(0, 0, 0, 8, 8, 6, Kit.down(bark), .wood)
            k.block(0, 0, 5, 6, 6, h - 5, bark, .wood)
            k.block(0, 0, h, 5, 5, 2, 0xAD9581, .wood)
            for i in 0..<3 {
                let a = 2.1 * Float(i) + Float(v), z = Float(h - 14 + 4 * i)
                let fork = SIMD3(10 * cos(a), 10 * sin(a), z + 5)
                k.line([0, 0, z], fork, 3, Kit.up(bark), .wood)
                k.line(fork, fork + [cos(a), sin(a), 7], 2, bark, .wood)
                k.line(fork, fork + [5 * cos(a), 5 * sin(a), 2], 2, 0x978070, .wood)
            }
            if condition == .smouldering {
                k.box(3, -1, 6, 4, 1, 13, 0xEB642F, glow: 175)
                k.box(-1, 3, 12, 1, 4, 16, 0xFFAE48, glow: 200)
                k.block(0, 0, h + 2, 3, 3, 1, 0xF57738, glow: 185)
            }
            return k
        }
        var k: Kit = switch g {
        case .none: Kit()
        case .grass: grass(b, v)
        case .bush: bush(b, v, fruit: false)
        case .fruit: bush(b, v, fruit: true)
        case .flower: flower(b, v)
        case .mushroom: mushroom(b, v)
        case .tree: tree(b, v)
        case .wheat: wheat(stage, v)
        case .stone, .copper, .silicon, .gold, .cobalt, .moonstone: ore(g, b, v)
        case .bones: bones(v % 2)
        case .coral: coral(v) }
        if condition == .tainted {
            // Dry tips and patches of rot, without losing the underlying species' palette.
            for i in k.boxes.indices where k.boxes[i].material != .wood {
                let patch = Kit.chance(i, v), colour = k.boxes[i].color
                k.boxes[i].color = GroundLook.mix(colour, patch < 0.14 ? 0x874676 : 0xBC9948, patch < 0.14 ? 0.78 : 0.48)
                k.boxes[i].emission /= 3
            }
        }
        return k
    }
    /// Grows from the sea floor; only the tips look out of the water.
    static func coral(_ v: Int) -> Kit { var k = Kit(); let c: [C] = [[0xFF7A8E, 0xFFB45E, 0xB46AE0], [0xFF9A5A, 0xF06AB0, 0x58D8C8], [0xE85A9E, 0x6AC8F0, 0xFFD46A]][v]
        k.ball(0, 0, -4, 11, 0xC8A898, .stone, high: 0.7, step: 3)
        for i in 0..<7 { let a = Float(i) * 0.9 + Float(v), h = 14 + Float((i * 5 + v) % 4) * 4, m = SIMD3(cos(a) * 6, sin(a) * 6, h * 0.55), e = SIMD3(cos(a) * 12, sin(a) * 12, h), hue = c[i % 3]; k.line(SIMD3(cos(a) * 2, sin(a) * 2, 2), m, 4, Kit.down(hue), .matte); k.line(m, e, 3, hue, .matte); k.block(Int(e.x), Int(e.y), Int(h), 4, 4, 3, Kit.up(hue, 0.4), glow: 50) }
        k.disc(-9, 9, 0, 4, 9, c[2], .matte); k.disc(-9, 9, 9, 6, 3, Kit.up(c[2], 0.2), .matte); return k }

    /// Walls run on into walls beside them: bit 1 +x, 2 -x, 4 +y, 8 -y.
    static func wall(_ c: Cover, _ links: Int) -> Kit { var k = Kit(); let (a, b, m, glow): (C, C, Material, UInt8) = switch c { case .wallPlank: (0xB98352, 0x8A5C3A, .wood, 0); case .wallHedge: (0x4F9850, 0x8CCB62, .foliage, 0); case .wallBrass: (0xD6A046, 0x8E5E34, .metal, 0); case .wallIce: (0xBFE6F8, 0xF2FCFF, .glass, 30); case .wallGlass: (0xA8E4DC, 0xE6FFF8, .glass, 20); case .wallLight: (0xFFF0A0, 0xFFFFFF, .glass, 200); case .wallGrumbling: (0x7E7488, 0x5C5468, .stone, 0); default: (0xA9A4A6, 0x86808A, .stone, 0) }
        let x0 = links & 2 != 0 ? -18 : -11, x1 = links & 1 != 0 ? 18 : 11, y0 = links & 8 != 0 ? -18 : -11, y1 = links & 4 != 0 ? 18 : 11, h = 30
        let runs = links == 0 ? [(-12, -12, 12, 12)] : (links & 3 != 0 ? [(x0, -9, x1, 9)] : []) + (links & 12 != 0 ? [(-9, y0, 9, y1)] : [])
        for (i, r) in runs.enumerated() { let l = (r.0, r.1, r.2, r.3), z = i; k.box(l.0, l.1, 0, l.2, l.3, h - z, a, m, glow: glow); if c == .wallHedge { for j in 0..<10 { k.box(l.2 - 1, l.1 + j * 5 % max(1, l.3 - l.1 - 4), 3 + j * 11 % 24, l.2 + 1, l.1 + j * 5 % max(1, l.3 - l.1 - 4) + 4, 6 + j * 11 % 24, j % 2 == 0 ? b : 0xFF9AC0, m); k.box(l.0 + j * 7 % max(1, l.2 - l.0 - 4), l.3 - 1, 4 + j * 7 % 23, l.0 + j * 7 % max(1, l.2 - l.0 - 4) + 4, l.3 + 1, 7 + j * 7 % 23, b, m) }; continue }
            let course = c == .wallPlank ? 30 : 8; for q in stride(from: 0, to: h - 3, by: course) { for (j, y) in stride(from: l.1 + (q / course % 2) * 5, to: l.3 - 3, by: 10).enumerated() where Kit.chance(j, q, 1) < 0.7 { k.box(l.2, y, q + 1, l.2 + 1, min(l.3, y + (c == .wallPlank ? 5 : 8)), min(h - 2, q + course - 1), j % 2 == 0 ? b : Kit.up(a, 0.1), m, glow: glow) }; for (j, x) in stride(from: l.0 + (q / course % 2) * 5, to: l.2 - 3, by: 10).enumerated() where Kit.chance(j, q, 2) < 0.7 { k.box(x, l.3, q + 1, min(l.2, x + (c == .wallPlank ? 5 : 8)), l.3 + 1, min(h - 2, q + course - 1), j % 2 == 0 ? b : Kit.up(a, 0.1), m, glow: glow) } }
            let long = l.2 - l.0 > l.3 - l.1; for q in stride(from: long ? l.0 : l.1, to: (long ? l.2 : l.3) - 4, by: 9) { long ? k.box(q + 1, l.1 - 1, h - z, q + 7, l.3 + 1, h + 5, Kit.up(a, 0.08), m, glow: glow) : k.box(l.0 - 1, q + 1, h - z, l.2 + 1, q + 7, h + 5, Kit.up(a, 0.08), m, glow: glow) } }
        if c == .wallGrumbling, let r = runs.first { k.box(r.2, -7, 18, r.2 + 2, -2, 22, 0xFFE27A, glow: 210); k.box(r.2, 2, 18, r.2 + 2, 7, 22, 0xFFE27A, glow: 210); k.box(r.2 + 2, -5, 18, r.2 + 3, -3, 20, 0x201820); k.box(r.2 + 2, 4, 18, r.2 + 3, 6, 20, 0x201820); k.box(r.2, -6, 8, r.2 + 2, 6, 11, 0x2A202E); k.box(r.2, -8, 23, r.2 + 3, -1, 25, b, m); k.box(r.2, 1, 22, r.2 + 3, 8, 24, b, m)
            k.box(-7, r.3, 18, -2, r.3 + 2, 22, 0xFFE27A, glow: 210); k.box(2, r.3, 18, 7, r.3 + 2, 22, 0xFFE27A, glow: 210); k.box(-6, r.3, 8, 6, r.3 + 2, 11, 0x2A202E) }
        return k }
    /// The small things the god leaves on a tile.
    static func loose(_ c: Cover, _ links: Int) -> Kit? { var k = Kit(); switch c {
        case .vines: for i in 0..<5 { let a = Float(i) * 1.26, p = SIMD3(cos(a) * 14, sin(a) * 14, Float(0)); k.line(p, p * 0.3 + SIMD3(0, 0, 9 + Float(i)), 3, i % 2 == 0 ? 0x3E8A44 : 0x5FAE4E, .foliage); k.block(Int(p.x * 0.6), Int(p.y * 0.6), 6, 7, 5, 2, 0x7ACB5C, .foliage) }; k.block(3, 3, 10, 5, 5, 4, 0xC46AE0)
        case .tangle: for i in 0..<4 { let a = Float(i) * 1.7; k.line(SIMD3(cos(a) * 15, sin(a) * 15, 0), SIMD3(-cos(a + 0.8) * 13, -sin(a + 0.8) * 13, 1), 4, [0xB44A4C, 0x5A3440, 0xD0683E, 0x7E3A48][i], .matte, sag: -5) }; k.block(5, 4, 5, 5, 5, 3, 0xFFB04A, glow: 170)
        case .slumber: k.ball(3, 2, -2, 9, 0x7AAE5C, high: 0.7, specks: 0xBEE07E); k.box(10, -1, 6, 12, 4, 8, 0x3A5A3A); k.block(-7, 7, 0, 3, 3, 7, 0xF6E8D2); k.disc(-7, 7, 7, 4, 3, 0xF0B936)
        case .tracks: let y = links & 12 != 0 && links & 3 == 0; for i in stride(from: -15, through: 13, by: 7) { y ? k.box(-11, i, 0, 11, i + 4, 2, 0x7A5638, .wood) : k.box(i, -11, 0, i + 4, 11, 2, 0x7A5638, .wood) }; for s in [-8, 6] { y ? k.box(s, -18, 2, s + 2, 18, 5, 0xB8C0C8, .metal) : k.box(-18, s, 2, 18, s + 2, 5, 0xB8C0C8, .metal) }
        case .parcel: k.block(0, 0, 0, 16, 14, 11, 0xD9A766); k.block(0, 0, 0, 17, 4, 12, 0xE8483E); k.block(0, 0, 0, 4, 15, 12, 0xE8483E); k.block(-3, 0, 12, 6, 4, 4, 0xFF6A5A); k.block(4, 0, 12, 6, 4, 4, 0xFF6A5A)
        case .clock: k.disc(0, 0, 3, 9, 14, 0xD84A42, .metal); k.disc(0, 0, 17, 7, 3, 0xF0C65A, .metal); k.block(9, 0, 5, 2, 10, 10, 0xFFF8E6); k.block(10, 0, 9, 2, 2, 5, 0x2A2430); k.block(10, 2, 9, 2, 4, 2, 0x2A2430); k.disc(-5, 0, 19, 4, 5, 0xF0C65A, .metal); k.disc(5, 0, 19, 4, 5, 0xF0C65A, .metal); k.block(5, 7, 0, 3, 3, 4, 0x8A5A3A, .wood); k.block(5, -6, 0, 3, 3, 4, 0x8A5A3A, .wood)
        case .squeaker: k.ball(0, 0, 0, 8, 0xFFD43E, .matte, high: 0.8); k.ball(5, 0, 9, 6, 0xFFDE5A, .matte); k.block(12, 0, 13, 5, 6, 3, 0xFF8A3A); k.block(10, 4, 17, 2, 2, 2, 0x20202A); k.block(-8, 0, 7, 5, 6, 4, 0xF2C02E)
        case .bath: k.disc(0, 0, 0, 13, 10, 0xF6F2F0, .stone); k.disc(0, 0, 9, 11, 2, 0x8FE4F4, .glass); for (x, y, s) in [(4, 3, 7), (-4, 5, 6), (1, -5, 6), (-6, -2, 5)] { k.block(x, y, 11, s, s, s - 2, 0xFFFFFF) }; k.block(-12, 0, 10, 3, 3, 8, 0xE8B84C, .metal)
        case .wick: k.line(SIMD3(-15, -6, 1), SIMD3(0, 6, 1), 3, 0xE8DCC0, .matte); k.line(SIMD3(0, 6, 1), SIMD3(15, -3, 1), 3, 0xD8483E, .matte); k.block(0, 6, 2, 5, 5, 3, 0xFFB83E, glow: 200)
        case .rockets: for (i, c) in [C(0xE8483E), 0x3E8AE0, 0xF6C83E].enumerated() { let x = i * 9 - 9, y = i % 2 * 7 - 2; k.block(x, y, 5, 6, 6, 14, c); k.block(x, y, 10, 7, 7, 3, 0xFFFFFF); k.block(x, y, 19, 4, 4, 4, Kit.up(c)); k.block(x, y, 23, 2, 2, 3, Kit.up(c, 0.4)); k.block(x + 4, y, 0, 2, 2, 12, 0xB98A5A, .wood) }; k.block(0, 0, 0, 28, 18, 3, 0x8A5C3A, .wood)
        case .gliderUp, .gliderDown: let up = c == .gliderUp, c: C = up ? 0x7AF0B8 : 0xC48AFF; k.disc(0, 0, 0, 15, 2, 0x3A4058, .metal); k.disc(0, 0, 2, 12, 1, c, .glass, glow: 150); for (x, y) in up ? [(0, 6), (6, 0), (6, 6), (6, -6), (-6, 6)] : [(0, -6), (-6, 0), (-6, -6), (-6, 6), (6, -6)] { k.block(x, y, 3, 6, 6, 3, Kit.up(c, 0.3), glow: 230) }
        default: return c.isWall ? wall(c, links) : nil }; return k }
}
