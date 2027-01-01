import Foundation
import simd

// What the ground is made of: one table for each kind of soil, cover, plant and biome. Every part may read it.

public extension Soil {
    /// The height it has when the ground is made of it: `Tile.rise` is the only real height, the soil is its class.
    var rise: Int8 { switch self { case .deep: -3; case .ocean: -2; case .shallows: -1; case .sand, .soil: 0; case .hills: 2; case .mountain: 5; case .summit: 8 } }
    var title: String { switch self { case .deep: "Deep water"; case .ocean: "Water"; case .shallows: "Shallows"; case .sand: "Sand"; case .soil: "Soil"; case .hills: "Hills"; case .mountain: "Mountain"; case .summit: "Summit" } }
    /// Biomes and plants need something to hold on to.
    var isFertile: Bool { self == .soil || self == .hills } }

public extension Cover {
    /// Full `depth`: how much harm a wall takes before it falls, how many levels of something molten, or 0 where depth says nothing.
    var strength: UInt8 { switch self { case .wallIce: 60; case .wallGlass: 50; case .wallPlank: 80; case .wallHedge: 90; case .wallBrass: 140; case .wallGrumbling: 180; case .wallStone: 200; case .wallLight: 255; case .solder, .etchant: 4; default: 0 } }
    /// 0 never burns ... 1 like paper.
    var burns: Float { switch self { case .wallPlank: 0.6; case .wallHedge: 0.5; case .field: 0.7; case .tangle: 0.9; case .vines: 0.55; case .slumber: 0.5; case .wick: 1; case .parcel, .clock, .squeaker, .bath, .rockets: 0.8; case .road: 0.04; default: 0 } }
    /// Covers that keep plants, biomes and frost off the soil below.
    var isSealed: Bool { self != .none && self != .field && self != .slumber && self != .vines } }

public extension Growth {
    var isOre: Bool { switch self { case .stone, .copper, .silicon, .gold, .cobalt, .moonstone: true; default: false } }
    var isFungus: Bool { self == .mushroom }
    var isPlant: Bool { switch self { case .none, .bones, .coral: false; default: !isOre } }
    /// 0 never burns ... 1 like paper.
    var burns: Float { switch self { case .wheat: 0.8; case .tree: 0.55; case .grass: 0.5; case .bush, .fruit: 0.45; case .flower: 0.35; case .mushroom: 0.15; default: 0 } } }

public extension Tile {
    internal mutating func plant(_ g: Growth, stage: UInt8, strain: Biome = .none) {
        guard !isBuilt else { return }
        growth = g; self.stage = g.isOre ? Tile.fullOre : stage
        self.strain = strain == biome ? .none : strain; isTouched = true
    }
    /// A plant is a seedling at 0 and full grown at 200; beyond that it grows old. An ore starts with 240.
    static let ripe: UInt8 = 200, fullOre: UInt8 = 240
    /// Levels of the ground in measures of water: 85 to a step of height, so that 255 fills the deep to the brim of the shore.
    @inline(__always) var floor: Int { max(-3, Int(rise)) * 85 }
    @inline(__always) var surface: Int { floor + Int(water) }
    /// A damp trace has no surface of its own. A pool need not be deep enough to swim in.
    internal static let poolDepth: UInt8 = 8
    internal var hasPool: Bool { water >= Self.poolDepth }
    internal var isFrozen: Bool { frost > 128 }
    internal var snowDepth: Int { hasPool || frost < 8 ? 0 : max(1, Int(frost) >> 4) }
    var isIce: Bool { hasPool && isFrozen }
    var isSwum: Bool { water >= 60 && !isFrozen }
    /// Free ground on which something can grow.
    @inline(__always) var isOpen: Bool { !isBuilt && !soil.isSea && water < 40 && !cover.isSealed }
    var isRipe: Bool { growth.isPlant && stage >= Self.ripe }
    /// What there is to gather here, by what grows and whose plant it is.
    var gives: [Good: Int] { let b = (strain == .none ? biome : strain).info; switch growth {
        case .none: return [:]
        case .grass: return [:]
        case .bush: return [.wood: 1]
        case .fruit: return [b.fruit: 3]
        case .flower: return b.flowerGood.map { [$0: 1] } ?? [.herbs: 1]
        case .mushroom: return [.mushrooms: 2]
        case .tree: return stage < 100 ? [.wood: 1] : b.timber
        case .wheat: return stage >= Self.ripe ? [.grain: 3] : [:]
        case .stone: return [.stone: 1]; case .copper: return [.copper: 1]; case .silicon: return [.silicon: 1]; case .gold: return [.gold: 1]; case .cobalt: return [.cobalt: 1]; case .moonstone: return [.moonstone: 1]
        case .bones: return [.bones: 1]; case .coral: return [.stone: 1] } } }

public extension Land {
    /// Makes the ground of this soil, with its height. Water stays, and finds its new level.
    mutating func shape(_ i: Int, _ s: Soil) { edit(i) { t in t.soil = s; t.rise = s.rise; t.isTouched = true; if !s.isFertile { t.biome = .none; if t.growth.isPlant { t.growth = .none } } } }
    /// Raises or digs by steps of a quarter unit, and the soil becomes what lies at that height.
    mutating func lift(_ i: Int, _ steps: Int) { edit(i) { t in let was = t.rise; t.rise = Int8(max(-3, min(12, Int(was) + steps))); guard t.rise != was else { return }; t.isTouched = true; Self.settle(&t, raised: steps > 0) } }
    /// The soil that belongs to a height. Terraces keep their meadows: ground that was soil stays soil up to a mountain's height.
    static func settle(_ t: inout Tile, raised: Bool) { let r = t.rise
        let s: Soil = if r <= -3 { .deep } else if r == -2 { .ocean } else if r == -1 { .shallows } else if r >= 8 { .summit } else if r >= 5 { .mountain } else if r >= 2 { .hills } else if (t.soil.isSea || t.soil == .sand) && (!raised || r == 0) { .sand } else { .soil }
        guard s != t.soil else { return }; t.soil = s; if !s.isFertile { t.biome = .none; if t.growth != .none { t.growth = .none; t.stage = 0 } } }
    /// Sows a plant or lays an ore; `strain` tells a stranger's kind.
    mutating func plant(_ i: Int, _ g: Growth, stage: UInt8 = 0, strain: Biome = .none) { edit(i) { $0.plant(g, stage: stage, strain: strain) } }
    mutating func wall(_ i: Int, _ c: Cover) { edit(i) { t in guard !t.isBuilt else { return }; t.cover = c; t.depth = c.strength; if t.growth.isPlant { t.growth = .none }; t.isTouched = true } }
    /// Takes a cover away; the ground below is as it was.
    mutating func bare(_ i: Int) { edit(i) { $0.cover = .none; $0.depth = 0; $0.isTouched = true } } }

/// Everything about a kind of country. The one table that all parts read.
public struct BiomeInfo: Sendable {
    public var title, line, prefix: String
    /// For maps and for the picture's palette: main and second colour.
    public var colour, second: UInt32
    public var tags: Tags
    /// Degrees it is warmer than elsewhere. Below about -20 it freezes by itself.
    public var warmth: Float = 0
    /// How readily it burns, 0...1; how strongly it takes over others; how much of a new world it may cover.
    public var burns: Float = 0.3, strength: Float = 1, share: Float = 1
    /// What makes it creep faster; nil: nothing needed.
    public enum Stimulus: Sendable { case water, fire, magic, taint, current }
    public var stimulus: Stimulus? = .water
    public var age: Age?
    /// Plants by weight; how much of the ground they cover at most.
    public var plants: [(Growth, Float)] = [], cover: Float = 0.3
    /// Ores by weight; none: nothing surfaces here.
    public var ores: [(Growth, Float)] = [(.stone, 1)]
    public var tree = "Tree", plant = "Grass", fruit = Good.berries, flowerGood: Good? = nil, timber: [Good: Int] = [.wood: 3]
    /// Others whose plants can live here.
    public var guests: [Biome] = []
    /// The trait without which nobody can settle here, see the entry's rules.
    public var adaptation: TraitID?
    /// What houses here earn, 1 is usual.
    public var wealth: Float = 1
    /// Traits that beings and groups that begin here may take.
    public var gifts: [GroupKind: [String]] = [:], born: [TraitID] = [] }

public extension Biome {
    var info: BiomeInfo { Self.table[Int(rawValue)] }
    /// "emberborn": the mark of whoever comes from here.
    var bornTrait: TraitID { "born.\(self)" }
    var customID: String { "way.\(self)" }
    static let real: [Biome] = allCases.filter { $0 != .none }
    private static let table: [BiomeInfo] = allCases.map(make)
    private static func make(_ b: Biome) -> BiomeInfo {
        func i(_ title: String, _ line: String, _ prefix: String, _ c: UInt32, _ d: UInt32, _ tags: Tags, _ shape: (inout BiomeInfo) -> Void) -> BiomeInfo { var x = BiomeInfo(title: title, line: line, prefix: prefix, colour: c, second: d, tags: tags); shape(&x); return x }
        return switch b {
        case .none: i("Bare ground", "Nothing has moved in yet.", "", 0x8E7A5C, 0x77654B, []) { $0.burns = 0; $0.cover = 0; $0.share = 0 }
        case .meadow: i("Meadow", "Soft grass over patch panels nobody dares to open.", "Meadow", 0x7CC35A, 0x5FA84B, [.plant]) { $0.burns = 0.4; $0.strength = 0.6; $0.share = 3; $0.age = .morning; $0.plants = [(.grass, 6), (.flower, 2), (.bush, 1), (.fruit, 1), (.tree, 1.5)]; $0.cover = 0.34; $0.ores = [(.stone, 2), (.copper, 1)]; $0.tree = "Oak"; $0.flowerGood = .herbs; $0.guests = [.mosswood, .blossom, .luckyfield, .clovehill]; $0.born = ["wanderer"] }
        case .mosswood: i("Mosswood", "The moss remembers whoever was kind to it. So does the golem.", "Moss", 0x4F8F4A, 0x356E3D, [.plant, .wet]) { $0.burns = 0.3; $0.strength = 0.6; $0.share = 2; $0.warmth = -3; $0.plants = [(.tree, 6), (.mushroom, 1), (.bush, 1), (.grass, 2)]; $0.cover = 0.45; $0.ores = [(.stone, 1), (.copper, 1)]; $0.tree = "Moss oak"; $0.plant = "Fern"; $0.guests = [.meadow, .copperleaf, .toadstool]; $0.born = ["strong"] }
        case .blossom: i("Blossom", "Petals drift after people in love and get in the soup.", "Bloom", 0xF0A9C6, 0xD77FA6, [.plant, .sweet]) { $0.burns = 0.3; $0.strength = 0.6; $0.plants = [(.flower, 6), (.tree, 3), (.fruit, 1)]; $0.cover = 0.42; $0.tree = "Cherry"; $0.plant = "Peony"; $0.fruit = .fruit; $0.flowerGood = .tea; $0.guests = [.meadow, .luckyfield]; $0.age = .morning; $0.born = ["fertile"] }
        case .reedmarsh: i("Reed Marsh", "It croaks in time with the fans and takes one boot as toll.", "Marsh", 0x6C8A54, 0x47603F, [.wet, .filthy]) { $0.burns = 0; $0.strength = 1.4; $0.share = 0.8; $0.age = .greatRain; $0.plants = [(.grass, 4), (.mushroom, 1), (.tree, 1), (.flower, 1)]; $0.cover = 0.4; $0.tree = "Willow"; $0.plant = "Reed"; $0.ores = [(.copper, 1)]; $0.guests = [.mosswood, .cableJungle]; $0.adaptation = Biome.reedmarsh.bornTrait; $0.wealth = 0.9; $0.born = ["regenerates", "swimmer"] }
        case .cableJungle: i("Cable Jungle", "Somebody meant to tidy this up. The vines have a mild current now.", "Vine", 0x2F8B57, 0x1E6248, [.plant, .wet]) { $0.burns = 0.4; $0.strength = 1.4; $0.warmth = 10; $0.age = .greatRain; $0.stimulus = .water; $0.plants = [(.tree, 6), (.bush, 2), (.fruit, 2), (.flower, 1)]; $0.cover = 0.55; $0.tree = "Cable palm"; $0.plant = "Patch vine"; $0.fruit = .fruit; $0.timber = [.wood: 3, .copper: 1]; $0.ores = [(.copper, 3), (.silicon, 1)]; $0.guests = [.reedmarsh, .toadstool]; $0.born = ["tiny"] }
        case .coolantFen: i("Coolant Fen", "Blue pools under a lid of mist. Fires come here to give up.", "Fen", 0x5EB7C4, 0x3C8796, [.wet, .cold]) { $0.burns = 0; $0.warmth = -12; $0.share = 0.7; $0.plants = [(.grass, 3), (.flower, 2), (.mushroom, 1)]; $0.plant = "Drip lily"; $0.tree = "Pipe willow"; $0.ores = [(.cobalt, 1)]; $0.guests = [.frostrack, .reedmarsh]; $0.born = ["frostproof"] }
        case .emberfield: i("Emberfield", "The ground never quite cooled. The kaiju thinks of it as a bed.", "Ember", 0xB5492F, 0x702A28, [.hot, .dry]) { $0.burns = 0.12; $0.strength = 1.4; $0.share = 0.45; $0.warmth = 45; $0.stimulus = .fire; $0.age = .overclock; $0.plants = [(.flower, 2), (.bush, 1), (.fruit, 1), (.tree, 1)]; $0.cover = 0.2; $0.tree = "Cinder tree"; $0.plant = "Flame flower"; $0.fruit = .berries; $0.ores = [(.starmetalSource, 1), (.copper, 2), (.stone, 1)]; $0.adaptation = Biome.emberfield.bornTrait; $0.born = ["fireproof"] }
        case .fanDunes: i("Fan Dunes", "Sand combed by exhaust fans. It moves house every night.", "Dune", 0xE4C274, 0xC79C55, [.dry, .hot]) { $0.burns = 0.03; $0.strength = 1.4; $0.share = 0.8; $0.warmth = 28; $0.age = .longNoon; $0.stimulus = nil; $0.plants = [(.bush, 3), (.fruit, 1), (.tree, 1)]; $0.cover = 0.12; $0.tree = "Cactus"; $0.plant = "Thorn"; $0.fruit = .berries; $0.timber = [.wood: 1]; $0.ores = [(.silicon, 3), (.gold, 1)]; $0.guests = [.drywire]; $0.adaptation = Biome.fanDunes.bornTrait; $0.born = ["clever"] }
        case .toadstool: i("Toadstool Hollow", "The caps light up when you pass and gossip once you have.", "Cap", 0xA85C7F, 0x6D3E63, [.wet, .dark]) { $0.burns = 0.15; $0.strength = 1.4; $0.stimulus = .water; $0.age = .greatRain; $0.plants = [(.mushroom, 8), (.grass, 1), (.tree, 1)]; $0.cover = 0.42; $0.tree = "Giant cap"; $0.plant = "Glow cap"; $0.timber = [.wood: 2, .mushrooms: 2]; $0.ores = [(.moonstone, 1), (.copper, 1)]; $0.guests = [.mosswood, .reedmarsh]; $0.born = ["regenerates"] }
        case .glasswood: i("Glasswood", "Every tree rings when struck, each a little flat.", "Glass", 0xA6E3E9, 0x6FB3CC, [.glass, .sharp, .bright]) { $0.burns = 0; $0.strength = 1.4; $0.share = 0.5; $0.stimulus = nil; $0.age = .twinMoons; $0.plants = [(.tree, 5), (.flower, 1)]; $0.cover = 0.3; $0.tree = "Glass tree"; $0.plant = "Prism flower"; $0.flowerGood = .glass; $0.timber = [.glass: 2, .silicon: 1]; $0.ores = [(.silicon, 3), (.moonstone, 1)]; $0.wealth = 1.3; $0.born = ["strong"] }
        case .frostrack: i("Frostrack", "The one aisle where the cooling won. Nobody has found the thermostat.", "Frost", 0xDCEFF5, 0xA7CADB, [.cold]) { $0.burns = 0; $0.strength = 1.4; $0.share = 0.8; $0.warmth = -45; $0.stimulus = nil; $0.age = .deepFreeze; $0.plants = [(.tree, 4), (.fruit, 1), (.bush, 1)]; $0.cover = 0.26; $0.tree = "Rime pine"; $0.plant = "Snowbell"; $0.fruit = .berries; $0.ores = [(.cobalt, 2), (.stone, 1)]; $0.guests = [.coolantFen, .cloudbed]; $0.adaptation = Biome.frostrack.bornTrait; $0.born = ["frostproof"] }
        case .cloudbed: i("Cloudbed", "Bouncy, faintly smug, and one never hurts oneself falling here.", "Cloud", 0xF3F0FF, 0xC9C6F2, [.bright, .holy]) { $0.burns = 0.1; $0.strength = 0.6; $0.share = 0.3; $0.stimulus = .magic; $0.plants = [(.tree, 3), (.flower, 2), (.fruit, 1)]; $0.cover = 0.28; $0.tree = "Down tree"; $0.plant = "Fleece"; $0.fruit = .fruit; $0.timber = [.wood: 2, .cloth: 2]; $0.ores = [(.moonstone, 2)]; $0.guests = [.frostrack, .brightgrove]; $0.born = ["lucky"] }
        case .clockOrchard: i("Clock Orchard", "Pick a plum, lose a Tuesday.", "Clock", 0xC9A24B, 0x8D6B35, [.metal, .magic]) { $0.burns = 0.25; $0.strength = 0.6; $0.share = 0.3; $0.stimulus = nil; $0.plants = [(.tree, 5), (.fruit, 2), (.grass, 1)]; $0.cover = 0.34; $0.tree = "Clock tree"; $0.plant = "Minute moss"; $0.fruit = .fruit; $0.timber = [.wood: 2, .brass: 1]; $0.ores = [(.gold, 1), (.moonstone, 1)]; $0.wealth = 1.1; $0.born = ["immortal"] }
        case .lanternHollow: i("Lantern Hollow", "The lamps see you home, then stand outside for a while.", "Lantern", 0x8E7BD6, 0x5A4C9E, [.magic, .bright]) { $0.burns = 0.2; $0.strength = 1.4; $0.share = 0.5; $0.stimulus = .magic; $0.age = .strayMagic; $0.plants = [(.tree, 4), (.flower, 3), (.mushroom, 1)]; $0.cover = 0.36; $0.tree = "Lantern tree"; $0.plant = "Wisp bell"; $0.flowerGood = .dreams; $0.ores = [(.moonstone, 1), (.gold, 1)]; $0.guests = [.toadstool, .blossom]; $0.wealth = 1.2; $0.born = ["nightowl"] }
        case .nightGarden: i("Night Garden", "Whatever is buried here has second thoughts.", "Night", 0x4C3B62, 0x2C2340, [.dark, .cursed]) { $0.burns = 0.2; $0.strength = 1.4; $0.share = 0.35; $0.warmth = -8; $0.stimulus = .taint; $0.age = .blackout; $0.plants = [(.tree, 3), (.flower, 2), (.mushroom, 1), (.fruit, 1)]; $0.cover = 0.32; $0.tree = "Crooked yew"; $0.plant = "Moonflower"; $0.fruit = .berries; $0.ores = [(.bones, 2), (.silicon, 1)]; $0.adaptation = Biome.nightGarden.bornTrait; $0.wealth = 0.8; $0.born = ["bloodthirsty", "nightowl"] }
        case .carcosa: i("Carcosa", "Yellow streets by a lake that is not on the map. Do not read the posters.", "Yellow", 0xD9B437, 0x8F7422, [.cursed, .magic, .mad]) { $0.burns = 0.15; $0.strength = 1; $0.share = 0; $0.stimulus = .magic; $0.age = .yellowSign; $0.plants = [(.flower, 2), (.tree, 1)]; $0.cover = 0.2; $0.tree = "Black star tree"; $0.plant = "Yellow poppy"; $0.flowerGood = .dreams; $0.ores = [(.gold, 1)]; $0.wealth = 0.9; $0.born = ["strongminded"] }
        case .abyssShore: i("Abyss Shore", "The tide leaves gifts, and now and then an eye.", "Tide", 0x3F7F93, 0x23495F, [.wet, .dark]) { $0.burns = 0; $0.share = 0.6; $0.stimulus = .water; $0.age = .greatRain; $0.plants = [(.tree, 2), (.fruit, 1), (.grass, 2)]; $0.cover = 0.2; $0.tree = "Drift palm"; $0.plant = "Sea grass"; $0.fruit = .fruit; $0.ores = [(.cobalt, 1), (.silicon, 1)]; $0.guests = [.reedmarsh]; $0.born = ["swimmer"] }
        case .rustland: i("Rustland", "Where old hardware goes to be right about everything.", "Rust", 0x9C5B3A, 0x6C4433, [.metal, .filthy]) { $0.burns = 0; $0.strength = 1.4; $0.share = 0; $0.warmth = 6; $0.stimulus = .taint; $0.age = .smog; $0.plants = [(.bush, 2), (.flower, 1), (.tree, 1)]; $0.cover = 0.16; $0.tree = "Antenna stump"; $0.plant = "Swarf"; $0.timber = [.wood: 1, .copper: 1]; $0.ores = [(.copper, 3), (.cobalt, 1)]; $0.adaptation = Biome.rustland.bornTrait; $0.wealth = 0.7; $0.born = ["contagious", "tough"] }
        case .drywire: i("Drywire", "Golden wire grass. One spark and it is gone by lunch.", "Wire", 0xDDBB4E, 0xB98F38, [.dry, .metal]) { $0.burns = 0.85; $0.strength = 1.4; $0.share = 1.2; $0.warmth = 14; $0.age = .longNoon; $0.stimulus = .current; $0.plants = [(.grass, 7), (.wheat, 1), (.tree, 0.7)]; $0.cover = 0.42; $0.tree = "Umbrella thorn"; $0.plant = "Wire grass"; $0.ores = [(.copper, 2), (.stone, 1)]; $0.guests = [.fanDunes, .meadow]; $0.born = ["wanderer"] }
        case .copperleaf: i("Copperleaf", "Autumn all year. The fallen leaves conduct, so step lightly in storms.", "Copper", 0xCE6F3B, 0x93482C, [.plant, .metal]) { $0.burns = 0.3; $0.strength = 0.6; $0.share = 1.2; $0.plants = [(.tree, 6), (.bush, 1), (.grass, 1)]; $0.cover = 0.42; $0.tree = "Copper maple"; $0.plant = "Leaf litter"; $0.timber = [.wood: 3, .copper: 1]; $0.ores = [(.copper, 3), (.stone, 1)]; $0.guests = [.mosswood, .meadow]; $0.born = ["peaceful"] }
        case .sweetworks: i("Sweetworks", "A vending machine leaked here, generations ago.", "Sugar", 0xF4B6D8, 0xE58AA0, [.sweet]) { $0.burns = 0.45; $0.strength = 1.4; $0.share = 0.5; $0.age = .strayMagic; $0.plants = [(.tree, 3), (.fruit, 3), (.flower, 2)]; $0.cover = 0.36; $0.tree = "Toffee tree"; $0.plant = "Jelly tuft"; $0.fruit = .sweets; $0.flowerGood = .sweets; $0.timber = [.wood: 2, .sweets: 2]; $0.guests = [.blossom]; $0.born = ["greedy", "generous"] }
        case .clovehill: i("Clovehill", "You smell it before you see it. Vampires see it and leave.", "Clove", 0xE6E3C0, 0xA3B26B, [.garlic, .plant]) { $0.burns = 0.25; $0.strength = 0.6; $0.share = 0.7; $0.plants = [(.fruit, 4), (.grass, 2), (.tree, 1)]; $0.cover = 0.36; $0.tree = "Clove tree"; $0.plant = "Garlic"; $0.fruit = .garlic; $0.flowerGood = .garlic; $0.guests = [.meadow, .luckyfield]; $0.born = ["tough"] }
        case .brightgrove: i("Brightgrove", "Sour fruit, wide-awake people, excellent batteries.", "Bright", 0xF2E14C, 0xA9B93A, [.sour, .bright]) { $0.burns = 0.4; $0.strength = 1.4; $0.share = 0.6; $0.warmth = 8; $0.age = .longNoon; $0.stimulus = .current; $0.plants = [(.tree, 4), (.fruit, 3), (.grass, 1)]; $0.cover = 0.38; $0.tree = "Lemon tree"; $0.plant = "Sorrel"; $0.fruit = .fruit; $0.guests = [.meadow, .cloudbed]; $0.born = ["clever"] }
        case .oldServers: i("Old Servers", "Standing stones with ventilation slots. A few are still thinking.", "Stone", 0x8C9584, 0x636C63, [.stone, .mechanical]) { $0.burns = 0.12; $0.strength = 1.4; $0.share = 0.8; $0.stimulus = nil; $0.age = .smog; $0.plants = [(.stone, 1.5), (.grass, 2), (.bush, 1), (.tree, 1)]; $0.cover = 0.26; $0.tree = "Cabinet stone"; $0.plant = "Slot moss"; $0.timber = [.stone: 2, .silicon: 1]; $0.ores = [(.stone, 4), (.silicon, 2), (.cobalt, 1)]; $0.guests = [.mosswood]; $0.born = ["giantblood"] }
        case .portfield: i("Portfield", "Step into one port and out of another. Complaints arrive before you do.", "Port", 0x5B6BD8, 0x34397E, [.magic, .dark]) { $0.burns = 0.2; $0.strength = 0.6; $0.share = 0; $0.stimulus = .magic; $0.age = .strayMagic; $0.plants = [(.flower, 2), (.tree, 1), (.grass, 1)]; $0.cover = 0.2; $0.tree = "Socket tree"; $0.plant = "Plug weed"; $0.ores = [(.moonstone, 1), (.cobalt, 1)]; $0.wealth = 1.4; $0.born = ["tiny"] }
        case .luckyfield: i("Luckyfield", "Every fourth roll of the dice goes your way. The dice have noticed.", "Lucky", 0x57C26E, 0x2F9A55, [.lucky, .plant]) { $0.burns = 0.3; $0.strength = 0.6; $0.share = 0.5; $0.plants = [(.grass, 5), (.flower, 2), (.tree, 1)]; $0.cover = 0.36; $0.tree = "Rowan"; $0.plant = "Clover"; $0.flowerGood = .honey; $0.ores = [(.gold, 2), (.stone, 1)]; $0.guests = [.meadow, .blossom]; $0.wealth = 1.5; $0.born = ["lucky"] } } } }
private extension Growth { /// Star metal has no vein of its own; hot ground hides cobalt instead.
    static let starmetalSource = Growth.cobalt }

/// How a tile feels: its country, the age and the height together, in degrees.
extension Realm {
    public func warmth(_ i: Int) -> Float { warmth(land[i]) }
    @inline(__always) func warmth(_ t: Tile) -> Float { Float(t.heat) + t.biome.warmth + age.climate.warmth - (t.soil == .summit ? 30 : t.soil == .mountain ? 14 : 0) } }
extension Biome { @inline(__always) var warmth: Float { Self.warmths[Int(rawValue)] }
    private static let warmths = allCases.map(\.info.warmth) }
