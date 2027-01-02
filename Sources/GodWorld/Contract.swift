import Foundation
import os
import simd
import VoxelEngine
import WorldSim

// The agreement between the parts of the god's world. One file per part implements a `Domain`; nobody edits another part's files.
// Everything runs on the simulation's queue, except `Desk`, which any thread may use. Nothing here is measured on a cluster.

// MARK: Powers

/// The tabs of the power bar, in order.
public enum PowerTab: String, CaseIterable, Sendable, Codable { case land = "Land", nature = "Nature", life = "Life", peoples = "Peoples", ruin = "Ruin", gifts = "Gifts", world = "World"
    /// Appears while somebody is chosen.
    case chosen = "Chosen" }
public struct Power: Sendable, Identifiable, Equatable {
    public enum Use: Sendable, Equatable {
        /// Happens as soon as it is chosen. `toggle`: chosen again it ends.
        case instant, toggle
        /// One deed per click.
        case click
        /// Painted while the pointer is held down, over the brush.
        case brush
        /// First click picks one thing, the second another: two kingdoms, a body and a place.
        case pair
        /// Grows while held, `Stroke.held`; pulled back and let go, `Stroke.pull`.
        case hold, sling
        /// Set up in a window first, then painted: a basket of traits, a being made to measure.
        case basket }
    /// Unique, as "land.solder". The part before the dot is its domain's `name`.
    public let id: String, tab: PowerTab, name, hint: String, use: Use
    /// Headline inside its tab, such as "Water" or "Bombs".
    public let group: String
    /// 8 by 8 picture: rows of palette letters, see `Icon.palette`. Empty: the first letters of the name.
    public let icon: [String]
    public init(_ id: String, _ tab: PowerTab, _ group: String, _ name: String, _ hint: String, _ use: Use, icon: [String] = []) { (self.id, self.tab, self.group, self.name, self.hint, self.use, self.icon) = (id, tab, group, name, hint, use, icon) }
}
public enum Icon { /// '.' is clear.
    public static let palette: [Character: UInt32] = [".": 0, "k": 0x1B1F2A, "w": 0xF4F1E6, "g": 0x8A8F98, "G": 0x4F5561, "r": 0xD1493F, "R": 0x8A2A2C, "o": 0xE88A3A, "y": 0xF3CF55, "l": 0x9BD45A, "e": 0x4E9A45, "E": 0x2C6140, "c": 0x5FC9D6, "b": 0x3E7BD1, "B": 0x263F80, "p": 0xA35BC9, "P": 0x5D3387, "m": 0xE889B5, "n": 0x9A6A43, "N": 0x5F4030, "s": 0xE8C79A] }
/// Whatever the god types, picks or drags in a window.
public indirect enum Value: Sendable, Equatable, Codable { case text(String), number(Double), colour(UInt32), switched(Bool), list([String]), cell(Int, String), fields([String: Value])
    public var text: String? { if case let .text(x) = self { x } else { nil } }
    public var number: Double? { if case let .number(x) = self { x } else { nil } }
    public var isOn: Bool? { if case let .switched(x) = self { x } else { nil } }
    public var list: [String]? { if case let .list(x) = self { x } else { nil } }
    public subscript(_ k: String) -> Value? { if case let .fields(x) = self { x[k] } else { nil } } }
/// One touch of the god. A drag sends one per tile it crosses, `isFirst` on the first and `isLast` when the button is let go.
public struct Stroke: Sendable { public var power: String, at: SIMD2<Float>, brush: Brush, isFirst: Bool, isLast = false
    /// For `pair`: what the first click met. `hit`: what this one did.
    public var from: Subject?, hit: Subject?
    /// Everybody in the god's loop, if any: a power that works on one works on all of them.
    public var chosen: [BodyID] = [], value: Value?, amount = 1, held: Float = 0, pull = SIMD2<Float>.zero
    /// Who is meant: those in the loop, or else the one under the pointer.
    public var beings: [BodyID] { if !chosen.isEmpty { return chosen }; if case let .being(id)? = hit { return [id] }; return [] }
    public init(_ power: String, at: SIMD2<Float> = .zero, brush: Brush = .init(), isFirst: Bool = true, from: Subject? = nil, hit: Subject? = nil, value: Value? = nil) { (self.power, self.at, self.brush, self.isFirst, self.from, self.hit, self.value) = (power, at, brush, isFirst, from, hit, value) } }
public struct Brush: Sendable, Equatable, Codable { public enum Shape: String, Sendable, CaseIterable, Codable { case round, square, diamond, spray }
    /// Half its width in tiles: 0 is one tile.
    public var radius = 2, shape = Shape.round
    public init(radius: Int = 2, shape: Shape = .round) { (self.radius, self.shape) = (radius, shape) } }

// MARK: Land

/// The height and substance of the ground itself, which stays below whatever covers it.
public enum Soil: UInt8, Sendable, CaseIterable, Codable { case deep, ocean, shallows, sand, soil, hills, mountain, summit
    public var isSea: Bool { rawValue <= Soil.shallows.rawValue } }
/// What lies on the ground. When it goes, the ground is as before. `Tile.depth` is how much of it there is: levels of molten solder, strength of a wall, time on a fuse.
public enum Cover: UInt8, Sendable, CaseIterable, Codable { case none, solder, slag, etchant, etched, bitrot, saltsand, road, field
    /// The four creeping nests' ground: warm cable, slumber moss, gourd vines, the foundry's tracks.
    case tangle, slumber, vines, tracks
    /// Goes off by blast or fire, by itself, when stepped on, when wet; burns along; rockets.
    case parcel, clock, squeaker, bath, wick, rockets
    /// Life that raises the land and life that lowers it.
    case gliderUp, gliderDown
    case wallStone, wallPlank, wallHedge, wallBrass, wallIce, wallGlass, wallLight, wallGrumbling
    public var isWall: Bool { rawValue >= Cover.wallStone.rawValue }
    public var isCreep: Bool { (Cover.tangle.rawValue...Cover.tracks.rawValue).contains(rawValue) }
    public var isCharge: Bool { (Cover.parcel.rawValue...Cover.rockets.rawValue).contains(rawValue) } }
public enum Biome: UInt8, Sendable, CaseIterable, Codable { case none, meadow, mosswood, blossom, reedmarsh, cableJungle, coolantFen, emberfield, fanDunes, toadstool, glasswood, frostrack, cloudbed, clockOrchard, lanternHollow, nightGarden, carcosa, abyssShore, rustland
    case drywire, copperleaf, sweetworks, clovehill, brightgrove, oldServers, portfield, luckyfield }
public enum Growth: UInt8, Sendable, CaseIterable, Codable { case none, grass, bush, fruit, flower, mushroom, tree, wheat, stone, copper, silicon, gold, cobalt, moonstone, bones, coral }
/// One tile is one world unit square. Plain bytes: worlds are saved as they lie in memory, so add at the end and raise `Realm.format`.
public struct Tile: Sendable, Equatable { public var soil = Soil.soil, cover = Cover.none, depth: UInt8 = 0, biome = Biome.none, growth = Growth.none
    /// Age of the growth, or how much is left of an ore; and which biome's plant it is, for strangers in a foreign land.
    public var stage: UInt8 = 0, strain = Biome.none
    /// Water standing on it 0...255, fire, frost, char, blood, sickness, stray magic.
    public var water: UInt8 = 0, fire: UInt8 = 0, frost: UInt8 = 0, char: UInt8 = 0, blood: UInt8 = 0, taint: UInt8 = 0, magic: UInt8 = 0
    /// Degrees from the usual, -100...100.
    public var heat: Int8 = 0
    /// Steps of ground above or below the city's own, a quarter unit each.
    public var rise: Int8 = 0
    /// The city stands here: a building, a road or a bridge. The ground may change under it, but nothing grows and no wall is built.
    public var isBuilt = false
    /// The god or nature changed it, so the city's own paint no longer shows.
    public var isTouched = false
    public init() {}
    /// A field from 0 to 1; heat from -1 to 1.
    public subscript(_ f: Field) -> Float { get { switch f { case .water: Float(water) / 255; case .fire: Float(fire) / 255; case .frost: Float(frost) / 255; case .char: Float(char) / 255; case .blood: Float(blood) / 255; case .taint: Float(taint) / 255; case .magic: Float(magic) / 255; case .heat: Float(heat) / 100 } }
        set { let b = UInt8(max(0, min(1, newValue)) * 255 + 0.5); switch f { case .water: water = b; case .fire: fire = b; case .frost: frost = b; case .char: char = b; case .blood: blood = b; case .taint: taint = b; case .magic: magic = b; case .heat: heat = Int8(max(-1, min(1, newValue)) * 100) } } }
    /// Nobody can stand or build here.
    public var isBarred: Bool { cover.isWall || soil == .summit } }
/// The map. Change tiles only through `edit`, or the picture misses it.
public struct Land: Sendable {
    public let origin: SIMD2<Float>, width, depth: Int
    public private(set) var tiles: [Tile]
    /// Tiles changed since the land part last drew them, each once.
    public private(set) var changed: [Int32] = []; private var isListed: [Bool]
    /// Whose zone a tile is: a village, or 0. Kept apart from the tile because a border is no change of the ground.
    public var owner: [Ref]
    /// While the god's hand is on it: tiles as they were before.
    var before: [Int: Tile]?
    /// New traces for the next weather beat, including stamps, brush strokes and undo.
    var deposits: [Int] = []
    public init(origin: SIMD2<Float>, width: Int, depth: Int, tiles: [Tile]? = nil) { (self.origin, self.width, self.depth) = (origin, width, depth); self.tiles = tiles ?? .init(repeating: Tile(), count: width * depth); isListed = .init(repeating: false, count: width * depth); owner = .init(repeating: 0, count: width * depth) }
    public subscript(_ i: Int) -> Tile { tiles[i] }
    public func index(_ p: SIMD2<Float>) -> Int? { let q = p - origin; guard q.x >= 0, q.y >= 0, q.x < Float(width), q.y < Float(depth) else { return nil }; return Int(q.y) * width + Int(q.x) }
    public func middle(_ i: Int) -> SIMD2<Float> { origin + SIMD2(Float(i % width) + 0.5, Float(i / width) + 0.5) }
    /// The up to four neighbours, in a fixed order.
    @inline(__always) public func around(_ i: Int, _ visit: (Int) -> Void) { let x = i % width; if x > 0 { visit(i - 1) }; if x + 1 < width { visit(i + 1) }; if i >= width { visit(i - width) }; if i + width < tiles.count { visit(i + width) } }
    /// Everything under a brush, in a fixed order. A spray leaves gaps; `salt` says which.
    public func under(_ p: SIMD2<Float>, _ b: Brush, salt: UInt64 = 0) -> [Int] { guard let c = index(p) else { return [] }; let x = c % width, y = c / width, r = b.radius; var out: [Int] = []
        for dy in -r...r { for dx in -r...r where x + dx >= 0 && x + dx < width && y + dy >= 0 && y + dy < depth { let i = (y + dy) * width + x + dx
            let isIn = switch b.shape { case .square: true; case .round: dx * dx + dy * dy <= r * r + r / 2; case .diamond: abs(dx) + abs(dy) <= r; case .spray: dx * dx + dy * dy <= r * r + r / 2 && Dice.hash(UInt64(i), salt) % 5 == 0 }
            if isIn { out.append(i) } } }; return out }
    public mutating func edit(_ i: Int, _ change: (inout Tile) -> Void) {
        let was = tiles[i]; change(&tiles[i]); guard tiles[i] != was else { return }
        if was.blood == 0 && tiles[i].blood > 0 || was.growth != .bones && tiles[i].growth == .bones { deposits.append(i) }
        if before != nil, before![i] == nil { before![i] = was }
        redraw(i)
    }
    /// Draw it again although nothing changed.
    mutating func redraw(_ i: Int) { if !isListed[i] { isListed[i] = true; changed.append(Int32(i)) } }
    public mutating func drain() -> [Int32] { for i in changed { isListed[Int(i)] = false }; defer { changed = [] }; return changed }
}

// MARK: The living

public typealias TraitID = String
public typealias StatusID = String
public enum Sex: UInt8, Sendable, Codable { case female, male, none }
/// Numbers of peoples' things. 0 is none.
public typealias Ref = UInt32
public struct Item: Sendable, Equatable, Codable { public enum Slot: String, Sendable, Codable, CaseIterable { case weapon, helmet, armour, boots, ring, amulet }
    /// `kind` and `material` are entries of those kinds; `qualities` are entries with their level, 1...5.
    public var id: Ref, kind: String, slot: Slot, name, material: String, qualities: [String: Int] = [:]
    /// 1 is new, 0 is broken.
    public var wear: Float = 1, maker = "", made = 0.0, worth = 0, kills = 0
    /// Everybody who had it, the last at the end.
    public var past: [String] = []
    /// A being's, a village's, or lying on the ground.
    public enum Holder: Sendable, Equatable, Codable { case being(BodyID), group(Ref), ground(Int) }
    public var holder: Holder, isEverlasting = false, isClingy = false, isTouched = false, isFavourite = false
    public init(id: Ref, kind: String, slot: Slot, name: String, material: String, holder: Holder) { (self.id, self.kind, self.slot, self.name, self.material, self.holder) = (id, kind, slot, name, material, holder) } }
/// Something somebody lived through or saw.
public struct Memory: Sendable, Codable, Equatable { public var event: Event, other: BodyID?, name = "", year: Double, weight: Float
    /// In its own words, where it happened, and, if it was you, which of your deeds and how far it moved `Soul.awe`.
    public var what: String?, at: SIMD2<Float>?, deed: Int?, awe: Double?
    var civicTrust: Float?
    public var isYours: Bool { deed != nil || awe != nil }
}
public struct Thought: Sendable, Codable, Equatable { public var text: String, change: Float, year: Double }
/// What one being is beyond its body. Everyone out in the open has one: city people, animals and monsters.
public struct Soul: Sendable, Codable {
    public var name = "", species = "human", sex = Sex.none
    /// What it was before it was turned, and when it turns back, in calendar units of `Realm.time`.
    public var was: String?, turnsBack: Double?
    /// Animal growth stages also use the outfit byte. Keep the old outfit through a temporary shape.
    var wasLook: UInt16?
    /// In years of the realm, see `Realm.year`.
    public var born = 0.0, generation = 0, isEgg = false, isGrown = true
    /// It was there when the world was made; nil for everybody who came later.
    var isFounder: Bool?
    /// By `Need`.
    public var needs = SIMD8<Float>(repeating: 1)
    /// Inherited resistance and recent nourishment, each 0...1 once known.
    public var immunityGene: Float?, nutrition: Float?
    /// -1 miserable ... 1 happy.
    public var mood: Float = 0, puff: Float = 1, spark: Float = 1
    public var level = 1, renown = 0, kills = 0, money = 0, loot = 0, children = 0; public var experience: Float = 0
    /// Diplomacy, warfare, stewardship and wits learned in life, see `BodyDomain.teach`.
    public var skills = SIMD4<Float>.zero
    public var traits: Set<TraitID> = [], items: [Item.Slot: Ref] = [:], spells: Set<String> = []
    /// Until which instant of `Realm.time`.
    public var statuses: [StatusID: Double] = [:]
    /// By `GroupKind`; use the subscript to read and `Realm.join` to change.
    var groups = SIMD16<UInt32>.zero
    public subscript(_ k: GroupKind) -> Ref { groups[k.rawValue] }
    /// "smith", "hunter"; and "king", "leader", "captain", "chief", "heir", "priest".
    public var job = "", office = ""
    /// Where it last stood on the ground.
    public var lastTile: Int?
    public var home: Ref = 0, maker: Ref = 0, mother: BodyID?, father: BodyID?, lover: BodyID?, friend: BodyID?
    public var favouriteFood: Good?, isFavourite = false, isTouched = false
    /// Parts of the body that are gone, by `Part.mark`, and those that brass replaced.
    public var lost: UInt16 = 0, brass: UInt16 = 0
    /// What it feels about you, -1 terror ... +1 devotion; nil: never met you. Moved by `Realm.witness` and `Realm.retell`, and fades.
    public var awe: Double?
    /// At most a dozen each, the weakest forgotten first.
    public var memories: [Memory] = [], thoughts: [Thought] = [], feelings: [BodyID: Float] = [:]
    /// How much of a bad feeling is only the blows of a quarrel, and not something done to it or its own.
    public var bruises: [BodyID: Float]?
    /// What it does now and why: the urge that won, those that nearly did, and those the god switched off.
    public var urge: UrgeID = "", nearly: [UrgeID] = [], hushed: Set<UrgeID> = [], rests: [UrgeID: Double] = [:]
    /// The one word for what it does now, for the window about it: "hunting", "plotting".
    public var task = ""
    /// Whose own animal it is, and which village's herd it goes with. Only for animals, see `LifeKept`.
    public var owner: BodyID?, keeper: Ref?
    var bondage: CivicRecord<Bond>?, pattern: CivicRecord<MurderPattern>?, hearing: CivicRecord<TrialCase>?
    var levied: Bool?, tableYear: Double?
    public init(species: String = "human") { self.species = species }
    public subscript(_ n: Need) -> Float { get { needs[n.rawValue] } set { needs[n.rawValue] = min(1, max(0, newValue)) } } }
extension BodyID: Codable { public init(from d: any Decoder) throws { let c = try d.singleValueContainer().decode([UInt32].self); guard c.count == 2 else { throw CocoaError(.fileReadCorruptFile) }; self.init(index: c[0], generation: c[1]) }
    public func encode(to e: any Encoder) throws { var c = e.singleValueContainer(); try c.encode([index, generation]) } }
/// What somebody can live on; any mix. Empty: needs nothing.
public struct Diet: OptionSet, Sendable, Hashable, Codable { public let rawValue: UInt32; public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let grass = Diet(rawValue: 1), leaves = Diet(rawValue: 2), fruit = Diet(rawValue: 4), flowers = Diet(rawValue: 8), grain = Diet(rawValue: 16), mushrooms = Diet(rawValue: 32), meat = Diet(rawValue: 64), carrion = Diet(rawValue: 128), blood = Diet(rawValue: 256), fish = Diet(rawValue: 512), insects = Diet(rawValue: 1024), algae = Diet(rawValue: 2048)
    public static let wood = Diet(rawValue: 4096), minerals = Diet(rawValue: 8192), current = Diet(rawValue: 1 << 14), dreams = Diet(rawValue: 1 << 15), sunlight = Diet(rawValue: 1 << 16), solder = Diet(rawValue: 1 << 17), ownKind = Diet(rawValue: 1 << 18), souls = Diet(rawValue: 1 << 19)
    public static let plants: Diet = [.grass, .leaves, .fruit, .flowers], all: Diet = [.fruit, .grain, .mushrooms, .meat, .fish] }
public enum Habitat: UInt8, Sendable { case land, water, both, air }
/// A kind of creature. Its body is `BodyKind`; its tags, numbers, urges, likes and rules are its `Entry` of kind `.species` with the same id.
public struct Species: Sendable, Identifiable { public let id: String, kind: BodyKind, diet: Diet, habitat: Habitat
    public enum Birth: UInt8, Sendable { case live, eggs, spores, budding, division, made, none, pattern }
    /// Can found villages; keeps together; how it multiplies; most of them alive in the world by themselves.
    public var isSapient = false, isHerd = false, birth = Birth.live, limit = 200
    /// Hunts whoever stands lower, 0 (mouse) ... 10 (kaiju).
    public var rank = 3, biomes: [Biome] = [], traits: [TraitID] = [], drops: [Good: Int] = [:]
    /// What the humming cabinet makes of it, what it comes back as, what the infection makes of it.
    public var uplifted: String?, reborn: String?, undead: String?
    /// Traits its first village, clan, culture, faith and language start with.
    public var customs: [GroupKind: [String]] = [:]
    public init(_ id: String, _ kind: BodyKind, _ diet: Diet, _ habitat: Habitat = .land, _ shape: (inout Species) -> Void = { _ in }) { (self.id, self.kind, self.diet, self.habitat) = (id, kind, diet, habitat); shape(&self) } }

// MARK: Named things: peoples' groups, buildings, clouds

public enum GroupKind: Int, Sendable, Codable, CaseIterable { case village, kingdom, clan, family, culture, religion, language, army, make, alliance, war, plot, book
    /// A court of vampires, a pack of werewolves, a watch of hunters: `Group.text` says which.
    case circle
    /// The entries that can be its traits.
    public var traits: Entry.Kind? { switch self { case .clan: .clan; case .culture: .culture; case .religion: .religion; case .language: .language; case .kingdom: .kingdom; case .make: .make; default: nil } } }
public struct Banner: Sendable, Codable, Equatable { public var pattern = 0, badge = 0, colour: UInt32 = 0x3E7BD1, second: UInt32 = 0xF4F1E6; public init() {} }
/// Everything with a name that beings belong to or make. One shape, so that the god can rename, dress, favour and change any of them alike.
public struct Group: Sendable, Codable { public var id: Ref, kind: GroupKind, name = "", motto = "", banner = Banner(), traits: Set<String> = []
    public var founded = 0.0, founder = "", ended: Double?, leader: BodyID?, heir: BodyID?
    /// A village can lose its final resident years before its land disappears.
    var finalLoss: String?
    /// A village's kingdom, a kingdom's alliance, an army's kingdom, a clan's culture. And a kingdom's capital, a plot's target.
    public var parent: Ref = 0, seat: Ref = 0, target: Subject?, sides: [[Ref]] = []
    public var middle = SIMD2<Float>.zero, goods: [Good: Int] = [:], money = 0
    /// What it thinks of other groups, with reasons: the sum is its regard.
    public var regard: [Ref: [String: Float]] = [:]
    /// Free numbers of the part that owns it: "loyalty", "progress".
    public var numbers: [String: Double] = [:], text = ""
    var precedents: [CivicCustom: [CivicVoice]]?, grievance: String?
    public var make: Make?
    /// A sample a year of people, land, money and kills, for graphs.
    public var years: [String: [Float]] = [:], milestones: [Happening] = []
    public var isFavourite = false, isTouched = false
    public init(id: Ref, kind: GroupKind) { (self.id, self.kind) = (id, kind) } }
/// A line of descent within a species: its genes, looks and ways. A group of kind `make` carries one.
public struct Make: Sendable, Codable { public var species: String, line: Ref = 0
    /// Six cells to a row; empty: a dead cell.
    public var genes: [String] = [], newborn: Set<TraitID> = [], look: UInt16 = 0, diet: Diet, limit = 0
    /// What its genes come to, by sex: kept by the body part, read by `Realm`.
    public var add: [Stat: Float] = [:], times: [Stat: Float] = [:]
    /// What the twin genes give to one sex on top.
    public var his: [Stat: Float] = [:], hers: [Stat: Float] = [:]
    public init(species: String, diet: Diet) { (self.species, self.diet) = (species, diet) } }
/// A house, tower, nest, monument, vent or boat. `kind` is the id of an entry of kind `.building` or `.landmark`.
public struct Structure: Sendable, Codable { public var id: Ref, kind: String, low, high: SIMD2<Float>, group: Ref = 0, tier = 0
    /// 0...1 each; `done`: how far it is built.
    public var health: Float = 1, done: Float = 1, fire: Float = 0, isAwake = true, isGodmade = false, isFavourite = false
    public var name = "", residents: [BodyID] = [], brood = 0, goods: [Good: Int] = [:], numbers: [String: Double] = [:]
    /// The picture: an instance in the scene, owned by whoever built it.
    public var picture: InstanceID = 0
    public var middle: SIMD2<Float> { (low + high) / 2 }
    public init(id: Ref, kind: String, low: SIMD2<Float>, high: SIMD2<Float>) { (self.id, self.kind, self.low, self.high) = (id, kind, low, high) } }
public struct Cloud: Sendable, Codable { public var id: Ref, kind: String, at: SIMD3<Float>, drift: SIMD2<Float>, size: Float, left: Float
    /// Calendar time for the picture only. Clouds in older saves are already formed.
    var born: Double?
    public init(id: Ref, kind: String, at: SIMD3<Float>, drift: SIMD2<Float>, size: Float, left: Float) { (self.id, self.kind, self.at, self.drift, self.size, self.left) = (id, kind, at, drift, size, left) } }

// MARK: What can be looked at

public enum Subject: Hashable, Sendable, Codable { case being(BodyID), group(Ref), item(Ref), structure(Ref), cloud(Ref), tile(Int), world }
/// A window about something, worded by the parts that know it and drawn by the app without knowing what it is.
public struct Page: Sendable {
    /// What the god can do with a line. Used, it sends `power` with the page's subject as `hit` and what was entered as `value`.
    public enum Control: Sendable { case button, toggle(Bool), text(String), number(Double, ClosedRange<Double>), colour(UInt32), choice([(id: String, name: String)], now: [String], many: Bool) }
    public struct Cell: Sendable { public var id, name, line: String, colour: UInt32, edges: [UInt32], glow: Float, icon: [String]
        /// `edges`: up to four colours, clockwise from the top. `glow`: -1 spoiled, 0 plain, 1 shining.
        public init(_ id: String, _ name: String, _ line: String = "", colour: UInt32 = 0x8A8F98, edges: [UInt32] = [], glow: Float = 0, icon: [String] = []) { (self.id, self.name, self.line, self.colour, self.edges, self.glow, self.icon) = (id, name, line, colour, edges, glow, icon) } }
    public struct Line: Sendable { public var label, value: String, bar: Float?, colour: UInt32?, link: Subject?, power: String?, control: Control?
        /// Why it cannot be used now; nil: it can.
        public var why: String?
        public enum Picture: Sendable {
            case banner(Banner)
            case being(BodyKind, look: UInt16, person: Bool, born: Double)
        }
        public var picture: Picture?
        public init(_ label: String, _ value: String = "", bar: Float? = nil, colour: UInt32? = nil, link: Subject? = nil, power: String? = nil, control: Control? = nil, why: String? = nil) { (self.label, self.value, self.bar, self.colour, self.link, self.power, self.control, self.why) = (label, value, bar, colour, link, power, control, why) } }
    public enum Block: Sendable { case lines([Line])
        /// Tiles in rows of `across`: genes, traits, urges. Chosen, one sends `power` with `Value.cell(its place, its id)`.
        case board([Cell], across: Int, power: String?)
        case graph([(name: String, colour: UInt32, points: [Float])]) }
    /// Sections with the same `tab` stand together.
    public struct Section: Sendable { public var title, tab: String, blocks: [Block]
        public init(_ title: String, tab: String = "", _ lines: [Line]) { (self.title, self.tab, self.blocks) = (title, tab, [.lines(lines)]) }
        public init(_ title: String, tab: String = "", blocks: [Block]) { (self.title, self.tab, self.blocks) = (title, tab, blocks) } }
    public var subject: Subject?, title, subtitle: String, sections: [Section], portrait: BodyKind?, banner: Banner?, isFavourite = false, isTouched = false
    public struct Summary: Sendable {
        public var kind = "", age: Int?, home: Line?, now = "", wants = "", meters: [Line] = [], links: [Line] = [], traits: [Cell] = []
        public var isDead = false, isGone = false
        public var stage: String?, objectKind: String?
        public init() {}
    }
    public var summary = Summary()
    /// Where it is, for whoever wants to go and look.
    public var place: SIMD2<Float>?, look: UInt16 = 0
    public var coat: UInt32 = 0, metal: UInt32 = 0
    public init(_ subject: Subject?, _ title: String, _ subtitle: String = "", _ sections: [Section] = []) { (self.subject, self.title, self.subtitle, self.sections) = (subject, title, subtitle, sections) } }
/// Which borders the map shows, and lists of all there are.
public enum Layer: String, CaseIterable, Sendable, Codable { case none = "None", biomes = "Biomes", warmth = "Warmth", sickness = "Sickness", crowds = "Crowds", kingdoms = "Kingdoms", villages = "Villages", alliances = "Alliances", clans = "Clans", cultures = "Cultures", religions = "Religions", languages = "Languages", families = "Families", makes = "Makes", armies = "Armies", wars = "Wars", plots = "Plots", books = "Books", items = "Famous things", favourites = "Favourites", beings = "Everyone" }
/// Something small above the world: a crown, a battle, a speech bubble, a name.
public struct Mark: Sendable { public enum Kind: String, Sendable, CaseIterable, Codable { case name, king, leader, army, battle, boat, plot, favourite, mood, task, speech, coin, arrow, species, status, capture, love, family, fight }
    public var kind: Kind, at: SIMD3<Float>, text: String, icon: [String], colour: UInt32, to: SIMD3<Float>?, village: Ref
    public var kingdom: Ref = 0, realmName = "", population = 0
    public init(_ kind: Kind, at: SIMD3<Float>, text: String = "", icon: [String] = [], colour: UInt32 = 0xFFFFFF, to: SIMD3<Float>? = nil, village: Ref = 0) { self.village = village; (self.kind, self.at, self.text, self.icon, self.colour, self.to) = (kind, at, text, icon, colour, to) } }

// MARK: Laws, ages, history

public struct Law: Sendable, Identifiable { public let id, group, name, hint: String, isOnAtFirst: Bool; public init(_ id: String, _ group: String, _ name: String, _ hint: String, _ on: Bool) { (self.id, self.group, self.name, self.hint, self.isOnAtFirst) = (id, group, name, hint, on) } }
public enum Age: String, CaseIterable, Sendable, Codable { case morning, longNoon, blackout, greatRain, twinMoons, overclock, strayMagic, deepFreeze, smog, yellowSign
    public var title: String { switch self { case .morning: "Morning"; case .longNoon: "Long Noon"; case .blackout: "Blackout"; case .greatRain: "Great Rain"; case .twinMoons: "Twin Moons"; case .overclock: "Overclock"; case .strayMagic: "Stray Magic"; case .deepFreeze: "Deep Freeze"; case .smog: "Smog"; case .yellowSign: "Yellow Sign" } } }
public struct Happening: Sendable, Codable { public enum Section: String, Sendable, Codable, CaseIterable { case rulers = "Rulers", favourites = "Favourites", places = "Places", wars = "Wars", houses = "Houses", beliefs = "Beliefs", horrors = "Horrors", disasters = "Disasters", god = "You" }
    public var year: Double, text: String, colour: UInt32, place: SIMD2<Float>?, section = Section.places, subject: Subject?
    /// Keep the clothes or flag from that day. Older stories have no picture.
    public var portrait: UInt8?, look: UInt16?, coat: UInt32?, metal: UInt32?, banner: Banner?
    /// Which of your deeds it tells of, so that it goes when you take the deed back.
    public var deed: Int?
    /// Written down with whoever it concerns, and not told to the whole world.
    public var isAside: Bool?
    public var isNews: Bool { isAside != true }
    /// Who hears of it. `.own`: only the page of whoever it concerns, unless that is a favourite of yours.
    /// `.first`: the whole world the first time anything of this kind happens in it, and after that like `.own`.
    public enum Reach: Sendable { case world, own, first(String) }
}
/// The sky's order of ages.
public struct AgeClock: Sendable, Codable { public var slots: [Age] = [.morning, .longNoon, .greatRain, .strayMagic, .morning, .deepFreeze, .twinMoons, .smog], now = 0, left = 20.0, isHeld = false; public init() {} }
/// How to make a world. The land part turns it into ground.
public struct WorldPlan: Sendable, Codable, Equatable { public enum Shape: String, Sendable, Codable, CaseIterable { case city = "Your city", valley = "Valley", continent = "Continent", islands = "Islands", ring = "Ring lake", crater = "Sleeping vent", plateau = "Terraces", holes = "Holes", rooms = "Rooms", chessboard = "Chessboard", maze = "Maze", clouds = "Cloudbed", rivers = "Rivers", spiral = "Spiral", archipelago = "Crumbs", twins = "Twin lands", blank = "Blank sheet" }
    public var name = "New world", seed: UInt64 = 1, shape = Shape.valley, side = 128
    /// 0...1 each: "water", "mountains", "forest", "wildlife", "ores", "roughness"...
    public var amounts: [String: Double] = [:], switches: [String: Bool] = [:]
    public init() {} }
/// Repeatable chance: equal seeds and equal strokes give equal worlds.
public struct Dice: Sendable, Codable { var state: UInt64
    public init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    public static func hash(_ a: UInt64, _ b: UInt64) -> UInt64 { var z = a &* 0x9E37_79B9_7F4A_7C15 &+ b &+ 0x632B_E59B_D9B4_E019; z = (z ^ z >> 30) &* 0xBF58_476D_1CE4_E5B9; z = (z ^ z >> 27) &* 0x94D0_49BB_1331_11EB; return z ^ z >> 31 }
    public mutating func next() -> UInt64 { state &+= 0x9E37_79B9_7F4A_7C15; return Self.hash(state, 0) }
    /// 0..<1
    public mutating func roll() -> Float { Float(next() >> 40) / Float(1 << 24) }
    public mutating func below(_ n: Int) -> Int { n < 1 ? 0 : Int(next() % UInt64(n)) }
    public mutating func pick<T>(_ a: [T]) -> T? { a.isEmpty ? nil : a[below(a.count)] } }

// MARK: Parts

/// What happened, told to everyone in the step after. `who` it happened to, `other` who did it. The rules listen to these, the witnesses remember them.
extension Wound: Codable {}
public struct Tiding: Sendable, Codable { public var event: Event, who: BodyID?, other: BodyID?, at: SIMD2<Float>?, amount: Float = 0, radius: Float = 0, word = "", subject: Subject?, cause: Wound?
    /// For a blast: does it harm the living, break ground, set fire, leave filth, leave nothing at all.
    public enum Force: UInt8, Sendable, Codable { case harm, ground, fire, waste, erase }
    public var force: Set<Force> = [.harm, .ground]
    var isReaction = false
    /// What `who` still was before it, when the deed itself can take that away: no longer rich once robbed. Nil: as it is now.
    var was: Tags?
    /// Which of your deeds this came of, see `Realm.deed`. Nil: the world did it by itself.
    public var deed: Int?
    public var isYours: Bool { deed != nil }
    public init(_ event: Event, _ who: BodyID? = nil, by other: BodyID? = nil, at: SIMD2<Float>? = nil, amount: Float = 0, radius: Float = 0, word: String = "", subject: Subject? = nil, cause: Wound? = nil) { (self.event, self.who, self.other, self.at, self.amount, self.radius, self.word, self.subject, self.cause) = (event, who, other, at, amount, radius, word, subject, cause) } }
/// One part of the world. It keeps its own state and shares only what stands in `Realm`.
public protocol Domain: AnyObject {
    /// The first half of its powers' and urges' names.
    static var name: String { get }
    static var powers: [Power] { get }
    static var laws: [Law] { get }
    /// Its share of everything that has an effect, see `Entry`; its kinds of creatures; what minds may want of it.
    static var entries: [Entry] { get }
    static var species: [Species] { get }
    static var urges: [Urge] { get }
    /// The window in which a `basket` power is filled before it is used, drawn anew for what has been entered so far; its controls name the fields.
    static func setUp(_ power: String, _ now: Value?) -> Page?
    /// What the world maker offers beyond its own sliders and switches, and a small coloured map of what a plan would give, row 0 the lowest y.
    static var knobs: [(key: String, name: String)] { get }
    static var switches: [(key: String, name: String)] { get }
    static func sketch(_ plan: WorldPlan, side: Int) -> [UInt32]
    init()
    /// Once, when there are people and ground.
    func begin(_ r: Realm)
    /// Thirty times per unit of the realm calendar. Spread heavy work: all parts together have a goal of 4 ms on an M1 with 5,000 souls and 40,000 tiles.
    func step(_ r: Realm)
    /// One stroke of one of its powers. The answer is what the god reads; nil: say nothing.
    func wield(_ s: Stroke, _ r: Realm) -> String?
    /// Somebody follows one of its urges: three times per calendar unit, or per physical second in combat.
    func pursue(_ urge: UrgeID, _ id: BodyID, _ r: Realm) -> Pursuit
    /// Colours, light, shots and size it adds to somebody's looks, whenever its numbers are renewed.
    func dress(_ id: BodyID, _ t: inout Tuning, _ r: Realm)
    /// A short answer before a click: "joins this make", "cannot stand here".
    func foretell(_ s: Stroke, _ r: Realm) -> String?
    /// The lines it knows about a thing. The app shows all parts' sections together.
    func describe(_ s: Subject, _ r: Realm) -> [Page.Section]
    /// All there are of a layer, by rank, for lists; and one colour per tile, 0 for nobody's, for the map.
    func list(_ l: Layer, _ r: Realm) -> [Page.Line]
    func zones(_ l: Layer, _ r: Realm) -> [UInt32]?
    func marks(_ r: Realm) -> [Mark]
    /// Smoke, fire and lamps it wants shown now.
    func plumes(_ r: Realm) -> (plumes: [Plume], lights: [Light])
    /// Spells and moves it lets somebody use. Asked while its numbers are worked out: do not read its tags, numbers or regard here.
    func arts(of id: BodyID, _ r: Realm) -> [String]
    /// What the smiths of a village like to make, as "forge.sword", and how many more tries for a quality they get.
    func smithing(in village: Ref, _ r: Realm) -> (ways: Set<String>, extra: Int)
    func save(_ r: Realm) throws -> Data
    func load(_ d: Data, _ r: Realm) throws
}
public extension Domain {
    static var laws: [Law] { [] }
    static var entries: [Entry] { [] }
    static var species: [Species] { [] }
    static var urges: [Urge] { [] }
    static func setUp(_ power: String, _ now: Value?) -> Page? { nil }
    static var knobs: [(key: String, name: String)] { [] }
    static var switches: [(key: String, name: String)] { [] }
    static func sketch(_ plan: WorldPlan, side: Int) -> [UInt32] { [] }
    func pursue(_ urge: UrgeID, _ id: BodyID, _ r: Realm) -> Pursuit { .failed }
    func dress(_ id: BodyID, _ t: inout Tuning, _ r: Realm) {}
    func foretell(_ s: Stroke, _ r: Realm) -> String? { nil }
    func begin(_ r: Realm) {}
    func describe(_ s: Subject, _ r: Realm) -> [Page.Section] { [] }
    func list(_ l: Layer, _ r: Realm) -> [Page.Line] { [] }
    func zones(_ l: Layer, _ r: Realm) -> [UInt32]? { nil }
    func marks(_ r: Realm) -> [Mark] { [] }
    func plumes(_ r: Realm) -> (plumes: [Plume], lights: [Light]) { ([], []) }
    func arts(of id: BodyID, _ r: Realm) -> [String] { [] }
    func smithing(in village: Ref, _ r: Realm) -> (ways: Set<String>, extra: Int) { ([], 0) }
    func save(_ r: Realm) throws -> Data { Data() }
    func load(_ d: Data, _ r: Realm) throws {}
}
