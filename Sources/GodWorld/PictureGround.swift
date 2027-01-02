import Foundation
import simd
import VoxelEngine

/// How a kind of ground looks. All colours of the land are here.
struct GroundLook {
    var pattern: GroundSkin.Pattern, base, accent, second: UInt32, lush: Float, side: UInt32 = 0, material = Material.matte, crisp = false
    init(_ p: GroundSkin.Pattern, _ base: UInt32, _ accent: UInt32, _ second: UInt32, _ lush: Float = 0.5, side: UInt32 = 0, crisp: Bool = false) { (pattern, self.base, self.accent, self.second, self.lush, self.side, self.crisp) = (p, base, accent, second, lush, side, crisp) }

    static func biome(_ b: Biome) -> GroundLook { switch b {
        case .none: GroundLook(.turf, 0x86B565, 0x9CC872, 0xF3EBC6, 0.2)
        case .meadow: GroundLook(.turf, 0x7DBB58, 0x9CD064, 0xFFF0F4, 0.7)
        case .mosswood: GroundLook(.moss, 0x4C8A58, 0x78B667, 0xDDEB8E, 0.6, side: 0x6E5B48)
        case .blossom: GroundLook(.litter, 0x8FC47C, 0xF6A9C6, 0xFFDDE8, 0.62, side: 0x9A6E66)
        case .reedmarsh: GroundLook(.marsh, 0x769350, 0xB2BE62, 0x3C7C86, 0.7, side: 0x6A5A44)
        case .cableJungle: GroundLook(.cables, 0x2C6A4C, 0x43A364, 0xE58D3E, 0.6, side: 0x3F4A46)
        case .coolantFen: GroundLook(.marsh, 0x57A59A, 0x9BE3CC, 0x2FD3DE, 0.6, side: 0x5B7480)
        case .emberfield: GroundLook(.ember, 0x4D3C43, 0x73575A, 0xFF7A2A, 0.62, side: 0x43343C)
        case .fanDunes: GroundLook(.dune, 0xEBCB87, 0xF9E4AC, 0xC7965A, 0.5, side: 0xC79A62)
        case .toadstool: GroundLook(.rings, 0x71907A, 0xA6BE92, 0xE4513F, 0.7, side: 0x6D5A66)
        case .glasswood: GroundLook(.facet, 0x9ADFD6, 0xDAFAF0, 0x6DB3DC, 0.5, side: 0x7FB2C4)
        case .frostrack: GroundLook(.snow, 0xE9F2FB, 0xB7D0EA, 0x9CC2E8, 0.5, side: 0x8FA6C2)
        case .cloudbed: GroundLook(.puff, 0xEDF2FF, 0xBFD0F4, 0xF7C6DE, 0.5, side: 0xD6DEF6)
        case .clockOrchard: GroundLook(.litter, 0xA9AE5C, 0xDDB24A, 0xF8E08A, 0.35, side: 0x9A7A48)
        case .lanternHollow: GroundLook(.night, 0x3F6062, 0x5C8480, 0xFFC25E, 0.55, side: 0x4A4656)
        case .nightGarden: GroundLook(.night, 0x4C4888, 0x716AB4, 0x8FE6FF, 0.95, side: 0x3E3A62)
        case .carcosa: GroundLook(.flags, 0xB9A258, 0x9A8648, 0xFFE24A, 0.6, side: 0x6F6038)
        case .abyssShore: GroundLook(.reef, 0x2E3F4C, 0x52707A, 0x46E8C4, 0.7, side: 0x26323E)
        case .rustland: GroundLook(.plates, 0x9F6E50, 0x7F5645, 0xD98240, 0.7, side: 0x74503E)
        case .drywire: GroundLook(.cracked, 0xD0A779, 0xE3C28F, 0x7D9A8E, 0.5, side: 0xA87B52)
        case .copperleaf: GroundLook(.circuit, 0x2E8060, 0xE79F5C, 0xFFD98A, 0.6, side: 0x3F5F54)
        case .sweetworks: GroundLook(.candy, 0xFFDCE6, 0xF8A3C0, 0xFF5B7C, 0.7, side: 0xB9785E)
        case .clovehill: GroundLook(.clover, 0x5DB05E, 0x8BD672, 0xFFE67E, 0.9, side: 0x7E6448)
        case .brightgrove: GroundLook(.turf, 0xCDE36E, 0xEEF592, 0xFFFFFF, 1, side: 0xC7A566)
        case .oldServers: GroundLook(.plates, 0x76828E, 0x5E6B78, 0x669A6C, 0.75, side: 0x4C5864)
        case .portfield: GroundLook(.tiles, 0x6488B0, 0x587CA4, 0x3E5A80, 0.4, side: 0x46607F)
        case .luckyfield: GroundLook(.rings, 0x62BE74, 0x9BE07E, 0xFFD43A, 1, side: 0x7E6A44) } }

    /// The colours of its water: over the shallows, over the deep.
    static func water(_ b: Biome) -> (UInt32, UInt32) { switch b {
        case .mosswood, .reedmarsh, .cableJungle: (0x7FC9B0, 0x23707A)
        case .coolantFen: (0x9CFBF0, 0x12B4CC)
        case .emberfield, .rustland: (0xC99B80, 0x5A4654)
        case .frostrack, .glasswood, .cloudbed: (0xC4EDFA, 0x4E9CD0)
        case .nightGarden, .lanternHollow: (0x7E92E0, 0x282E7C)
        case .carcosa: (0xD6C266, 0x3E3A2C)
        case .abyssShore: (0x4F9C98, 0x0C2434)
        case .sweetworks, .blossom: (0xFFCBDF, 0xDE76B2)
        case .toadstool: (0xA6D8B8, 0x49628E)
        default: (0x8EE0D4, 0x1C6EB0) } }

    static func rock(_ b: Biome) -> GroundLook { switch b {
        case .emberfield: GroundLook(.rock, 0x564650, 0x8A4A3E, 0x2E2530, 0.4)
        case .fanDunes, .drywire: GroundLook(.rock, 0xC98F5E, 0xE8BC80, 0x8E5E40, 0.5)
        case .rustland, .clockOrchard: GroundLook(.rock, 0xA0735A, 0xD08E50, 0x5E4238, 0.5)
        case .glasswood, .frostrack, .cloudbed: GroundLook(.rock, 0xA8BCD6, 0xE4F1FC, 0x6F84A6, 0.6)
        case .nightGarden, .abyssShore, .lanternHollow: GroundLook(.rock, 0x5A5880, 0x5FB3B8, 0x34325A, 0.3)
        case .carcosa: GroundLook(.rock, 0x8E7E4C, 0xD9C25E, 0x4C4428, 0.3)
        case .sweetworks: GroundLook(.rock, 0x9A6248, 0xF8DCE6, 0x64382E, 0.8)
        case .oldServers, .portfield: GroundLook(.rock, 0x6E7C8C, 0x7FA68C, 0x414C5A, 0.4)
        default: GroundLook(.rock, 0x9493A0, 0x86AE68, 0x5C5A68, 0.6) } }

    static func cover(_ t: Tile) -> GroundLook? { switch t.cover {
        case .solder: GroundLook(.molten, 0x54363E, 0xFFB43C, 0xFF6420, 0.35 + min(0.65, Float(t.depth) * 0.14), side: 0x3E2C34)
        case .slag: GroundLook(.rock, 0x504A58, 0x6C6676, 0x2A2630, 0.4, side: 0x3E3844)
        case .etchant: GroundLook(.ooze, 0x86CE3E, 0xC4F55E, 0xF4FFB4, 0.7, side: 0x5E7A34)
        case .etched: GroundLook(.cracked, 0x8C9468, 0xACB676, 0xD2F56C, 0.6)
        case .bitrot: GroundLook(.rot, 0x3C305E, 0x6E4196, 0xFF3FA4, 0.6, side: 0x2A2244)
        case .saltsand: GroundLook(.snow, 0xF4E9EE, 0xDDBFD0, 0xE7A9C4, 0.8)
        case .road: GroundLook(.cobble, 0xC2B59A, 0xA99B82, 0x857460, 0.5, side: 0x8E7C64, crisp: true)
        case .field: GroundLook(.furrow, 0x8E6040, 0x9ACB52, 0, t.growth == .wheat ? 0.05 : 0.5, side: 0x7E5A40, crisp: true)
        case .tangle: GroundLook(.cables, 0x3E2630, 0xB44A4C, 0xF0A24A, 0.7)
        case .slumber: GroundLook(.eyes, 0x5A8E52, 0x86BA68, 0xF0B936, 0.35)
        case .vines: GroundLook(.moss, 0x2F6C40, 0x54A44E, 0xC46AE0, 0.8)
        case .tracks: GroundLook(.gravel, 0x8F8A86, 0xAAA49C, 0x6E6862, 0.5, crisp: true)
        default: nil } }

    /// The ground of one tile, whatever lies loose on it left aside.
    static func ground(_ t: Tile, fresh: Bool) -> GroundLook { if t.isIce { return GroundLook(.ice, 0xBFE3F4, 0xFFFFFF, 0x78B4DC, 0.5, side: 0x8CB8D4) }; if let c = cover(t) { return c }
        switch t.soil {
        case .deep, .ocean, .shallows: var g = t.biome == .abyssShore ? biome(.abyssShore) : GroundLook(.dune, 0xD9CB9A, 0xE9DFB6, 0xB59E76, 0.3, side: 0xB99E72); let w = water(t.biome); if t.hasPool { g.accent = w.0; g.second = w.1 }; return g
        case .sand: return t.biome == .none || t.biome == .meadow ? GroundLook(.dune, 0xF1DDA4, 0xFFF0C6, 0xD6B47A, 0.4, side: 0xCDAE78) : tinted(GroundLook(.dune, 0xEAD6A2, 0xF7E8C0, 0xC9A875, 0.4, side: 0xC4A574), by: biome(t.biome).base)
        case .mountain, .summit: var g = rock(t.biome); if t.soil == .summit { g.base = lighter(g.base, 0.22); g.accent = 0xF6FAFF; g.lush = 1 }; return g
        case .hills: var g = biome(t.biome); if g.pattern == .turf || g.pattern == .clover { g.base = darker(g.base, 0.05) }; g.lush *= 0.8; return g
        case .soil: if t.biome == .none { return t.growth == .none && !fresh ? GroundLook(.soil, 0xA57C56, 0xB98F66, 0x7E5C42, 0.5) : biome(.none) }
            var g = biome(t.biome); if t.growth == .none { g.lush *= 0.45 } else if t.growth == .flower { g.lush = min(1, g.lush * 1.3 + 0.2) }; return g } }

    static func lighter(_ c: UInt32, _ k: Float) -> UInt32 { mix(c, 0xFFFFFF, k) }
    static func darker(_ c: UInt32, _ k: Float) -> UInt32 { mix(c, 0, k) }
    static func mix(_ a: UInt32, _ b: UInt32, _ k: Float) -> UInt32 { var o: UInt32 = 0; for s in [UInt32(0), 8, 16] { let x = Float(a >> s & 255), y = Float(b >> s & 255); o |= UInt32(max(0, min(255, x + (y - x) * k))) << s }; return o }
    private static func tinted(_ g: GroundLook, by c: UInt32) -> GroundLook { var g = g; g.base = mix(g.base, c, 0.14); g.accent = mix(g.accent, c, 0.1); return g }
}

/// Everything a tile shows on the ground: four cells of height, one paint, one skin.
struct GroundCells: Equatable { var heights = SIMD4<Float>.zero, paint: UInt32 = 0, water: Float = -9999, skin = GroundSkin() }
extension GroundCells {
    // NaN means to keep the city's height. Two such patches have the same height.
    func sameHeight(as other: Self) -> Bool { heights == other.heights || heights.x.isNaN && other.heights.x.isNaN }
    static func == (a: Self, b: Self) -> Bool { a.paint == b.paint && a.water == b.water && a.skin == b.skin && a.sameHeight(as: b) }
    /// `rise` of the eight neighbours, or nil where water stands or the map ends: a slope climbs over the half tiles along its foot, so whoever walks there takes two small steps and not one big one.
    init(_ t: Tile, fresh: Bool, verge: Float? = nil, leaf: Int = 0, rises: (Int, Int) -> Int?) { let own = Float(t.rise) * 0.25, solder: Float = t.cover == .solder || t.cover == .etchant ? min(0.5, Float(max(1, t.depth & 0x7F)) * 0.1) : 0
        var look = GroundLook.ground(t, fresh: fresh)
        if t.growth == .grass, t.stage >= 160, t.soil.isFertile, !t.hasPool, t.cover == .none {
            look.base = GroundLook.mix(look.base, 0x58A240, 0.16)
        }
        if leaf > 0, t.biome.turns, t.soil == .soil || t.soil == .hills, t.cover == .none, !t.hasPool {
            let tone: UInt32 = leaf == 1 ? 0xC8A24A : 0x9C9468
            look.base = GroundLook.mix(look.base, tone, 0.18); look.accent = GroundLook.mix(look.accent, tone, 0.3); look.second = GroundLook.mix(look.second, look.base, 0.5)
        }
        if let verge, t.soil == .soil, t.cover == .none, !t.hasPool {
            let base = GroundLook.mix(look.base, 0x6E994D, verge)
            if verge > 0.5 { look = GroundLook(.turf, base, 0x84AE58, 0xEEDDAA, (1 - verge) * 0.35) }
            else { look.base = base }
        }
        let wet = t.hasPool, ice = t.isIce, surface = own + Float(t.water) / 255 * 0.75
        heights = SIMD4(repeating: ice ? surface : own + solder); if wet, !ice { water = surface }
        if !wet, t.soil != .summit { for k in 0..<4 { let dx = k & 1 == 0 ? -1 : 1, dy = k < 2 ? -1 : 1; func at(_ x: Int, _ y: Int) -> Float { guard let r = rises(x, y) else { return own }; let z = Float(r) * 0.25; return abs(z - own) > 1.6 ? own : z }
            heights[k] += (own * 9 + at(dx, 0) * 3 + at(0, dy) * 3 + at(dx, dy)) / 16 - own } }
        paint = UInt32(look.material.rawValue) << 24 | look.base
        skin = GroundSkin(look.pattern, accent: look.accent, second: look.second, side: look.side, lush: look.lush, crisp: look.crisp); lay(t) }
    /// Only what lies on ground that is somebody else's.
    init(loose t: Tile) { heights = SIMD4(repeating: .nan); lay(t) }
    private mutating func lay(_ t: Tile) { func force(_ v: UInt8) -> Int { v < 8 ? 0 : max(1, Int(v) >> 4) }
        skin[.char] = force(t.char); skin[.taint] = force(t.taint); skin[.magic] = force(t.magic); skin[.fire] = force(t.fire)
        skin[.frost] = t.snowDepth; skin[.wet] = !t.hasPool && t.water > 1 ? 4 + Int(t.water) : 0 }
}
