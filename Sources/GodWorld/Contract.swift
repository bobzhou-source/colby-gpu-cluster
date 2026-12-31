import Foundation
import os
import simd
import VoxelEngine
import WorldSim

// The agreement between the parts of the god's world. One file per part implements a `Domain`; nobody edits another part's files.
// Everything runs on the simulation's queue, except `Desk`, which any thread may use. Nothing here is measured on a cluster.

// MARK: Powers

/// The tabs of the power bar, in order.
public enum PowerTab: String, CaseIterable, Sendable, Codable { case world = "World", shape = "Shape", peoples = "Peoples", creatures = "Creatures", nature = "Nature", ruin = "Ruin", gifts = "Gifts" }
public struct Power: Sendable, Identifiable, Equatable {
    public enum Use: Sendable, Equatable {
        /// Happens as soon as it is chosen. `toggle`: chosen again it ends.
        case instant, toggle
        /// One deed per click.
        case click
        /// Painted while the pointer is held down, over the brush.
        case brush
        /// First click picks one thing, the second another: two kingdoms, a body and a place.
        case pair }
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
/// One touch of the god. A drag sends one per tile it crosses.
public struct Stroke: Sendable { public var power: String, at: SIMD2<Float>, brush: Brush, isFirst: Bool
    /// For `pair`: what the first click met. `hit`: what this one did, if it was a body.
    public var from: Subject?, hit: Subject?
    public init(_ power: String, at: SIMD2<Float>, brush: Brush = .init(), isFirst: Bool = true, from: Subject? = nil, hit: Subject? = nil) { (self.power, self.at, self.brush, self.isFirst, self.from, self.hit) = (power, at, brush, isFirst, from, hit) } }
public struct Brush: Sendable, Equatable, Codable { public enum Shape: String, Sendable, CaseIterable, Codable { case round, square, diamond, spray }
    /// Half its width in tiles: 0 is one tile.
    public var radius = 2, shape = Shape.round
    public init(radius: Int = 2, shape: Shape = .round) { (self.radius, self.shape) = (radius, shape) } }

// MARK: Land

public enum Soil: UInt8, Sendable, CaseIterable, Codable { case deep, ocean, shallows, sand, soil, forest, hills, mountain, summit, solder, slag, etched, bitrot, mycelium, sparking, brassworks, charge, glider
    case wallStone, wallHedge, wallBrass, wallIce, wallGlass, wallLight
    public var isWall: Bool { rawValue >= Soil.wallStone.rawValue } }
public enum Biome: UInt8, Sendable, CaseIterable, Codable { case none, meadow, mosswood, blossom, reedmarsh, cableJungle, coolantFen, emberfield, fanDunes, toadstool, glasswood, frostrack, cloudbed, clockOrchard, lanternHollow, nightGarden, carcosa, abyssShore, rustland }
public enum Growth: UInt8, Sendable, CaseIterable, Codable { case none, grass, bush, fruit, flower, mushroom, tree, wheat, stone, copper, silicon, gold, cobalt, moonstone, bones, hive, steamVent, etchVent, solderVent }
/// One tile is one world unit square.
public struct Tile: Sendable, Equatable, Codable { public var soil = Soil.soil, biome = Biome.none, growth = Growth.none
    /// Age of the growth, or how much is left of an ore.
    public var stage: UInt8 = 0
    /// Water standing on it 0...255, fire, frost, char.
    public var water: UInt8 = 0, fire: UInt8 = 0, frost: UInt8 = 0, char: UInt8 = 0
    /// Degrees from the usual, -100...100.
    public var heat: Int8 = 0
    /// Steps of ground above or below the city's own, a quarter unit each.
    public var rise: Int8 = 0
    /// The city stands here: a building, a road or a bridge. The ground may change under it, but nothing grows and no wall is built.
    public var isBuilt = false
    /// The god or nature changed it, so the city's own paint no longer shows.
    public var isTouched = false }
/// The map. Change tiles only through `edit`, or the picture misses it.
public struct Land: Sendable {
    public let origin: SIMD2<Float>, width, depth: Int
    public private(set) var tiles: [Tile]
    /// Tiles changed since the land part last drew them, each once.
    public private(set) var changed: [Int32] = []; private var isListed: [Bool]
    public init(origin: SIMD2<Float>, width: Int, depth: Int, tiles: [Tile]? = nil) { (self.origin, self.width, self.depth) = (origin, width, depth); self.tiles = tiles ?? .init(repeating: Tile(), count: width * depth); isListed = .init(repeating: false, count: width * depth) }
    public subscript(_ i: Int) -> Tile { tiles[i] }
    public func index(_ p: SIMD2<Float>) -> Int? { let q = p - origin, x = Int(q.x.rounded(.down)), y = Int(q.y.rounded(.down)); return x >= 0 && y >= 0 && x < width && y < depth ? y * width + x : nil }
    public func middle(_ i: Int) -> SIMD2<Float> { origin + SIMD2(Float(i % width) + 0.5, Float(i / width) + 0.5) }
    /// The up to four neighbours, in a fixed order.
    @inline(__always) public func around(_ i: Int, _ visit: (Int) -> Void) { let x = i % width; if x > 0 { visit(i - 1) }; if x + 1 < width { visit(i + 1) }; if i >= width { visit(i - width) }; if i + width < tiles.count { visit(i + width) } }
    /// Everything under a brush, in a fixed order. A spray leaves gaps; `salt` says which.
    public func under(_ p: SIMD2<Float>, _ b: Brush, salt: UInt64 = 0) -> [Int] { guard let c = index(p) else { return [] }; let x = c % width, y = c / width, r = b.radius; var out: [Int] = []
        for dy in -r...r { for dx in -r...r where x + dx >= 0 && x + dx < width && y + dy >= 0 && y + dy < depth { let i = (y + dy) * width + x + dx
            let isIn = switch b.shape { case .square: true; case .round: dx * dx + dy * dy <= r * r + r / 2; case .diamond: abs(dx) + abs(dy) <= r; case .spray: dx * dx + dy * dy <= r * r + r / 2 && Dice.hash(UInt64(i), salt) % 5 == 0 }
            if isIn { out.append(i) } } }; return out }
    public mutating func edit(_ i: Int, _ change: (inout Tile) -> Void) { let was = tiles[i]; change(&tiles[i]); if tiles[i] != was, !isListed[i] { isListed[i] = true; changed.append(Int32(i)) } }
    public mutating func drain() -> [Int32] { for i in changed { isListed[Int(i)] = false }; defer { changed = [] }; return changed }
}

// MARK: The living

public typealias TraitID = String
public typealias StatusID = String
public enum Sex: UInt8, Sendable, Codable { case female, male, none }
/// Numbers of peoples' things. 0 is none.
public typealias Ref = UInt32
public struct Item: Sendable, Equatable, Codable { public enum Slot: String, Sendable, Codable, CaseIterable { case weapon, helmet, armour, boots, ring, amulet }
    public var slot: Slot, name, material: String, quality: UInt8, mods: [String], maker: String, damage, armour, pace: Float, kills = 0, isFavourite = false
    public init(slot: Slot, name: String, material: String, quality: UInt8 = 0, mods: [String] = [], maker: String = "", damage: Float = 0, armour: Float = 0, pace: Float = 0) { (self.slot, self.name, self.material, self.quality, self.mods, self.maker, self.damage, self.armour, self.pace) = (slot, name, material, quality, mods, maker, damage, armour, pace) } }
/// What one being is beyond its body. Everyone out in the open has one: city people, animals and monsters.
public struct Soul: Sendable, Codable {
    public var name = "", species = "human", subspecies: Ref = 0, sex = Sex.none, isEgg = false
    /// In years of the realm, see `Realm.year`.
    public var born = 0.0
    /// 0 starving ... 1 full; -1 miserable ... 1 happy.
    public var fed: Float = 1, mood: Float = 0
    public var level = 1, renown = 0, kills = 0, money = 0, children = 0; public var experience: Float = 0
    public var traits: Set<TraitID> = [], items: [Item] = []
    /// Until which second of `Realm.time`.
    public var statuses: [StatusID: Double] = [:]
    public var kingdom: Ref = 0, village: Ref = 0, clan: Ref = 0, family: Ref = 0, culture: Ref = 0, religion: Ref = 0, language: Ref = 0, army: Ref = 0
    public var mother: BodyID?, father: BodyID?, lover: BodyID?, isFavourite = false
    /// The one word for what it does now, for the window about it: "hunting", "plotting".
    public var task = ""
    public init(species: String = "human") { self.species = species } }
extension BodyID: Codable { public init(from d: any Decoder) throws { let c = try d.singleValueContainer().decode([UInt32].self); self.init(index: c[0], generation: c[1]) }
    public func encode(to e: any Encoder) throws { var c = e.singleValueContainer(); try c.encode([index, generation]) } }
/// Numbers of a being from everything it is and wears. The gifts part works them out; everyone reads them.
public struct Stats: Sendable, Equatable { public var health: Float = 100, damage: Float = 10, armour: Float = 0, pace: Float = 1, critical: Float = 0.05, lifespan: Float = 80, fertility: Float = 1
    public var diplomacy: Float = 0, warfare: Float = 0, stewardship: Float = 0, intelligence: Float = 0
    public init() {} }
public enum Diet: UInt8, Sendable { case none, plants, meat, all, minerals, current, dreams }
public enum Habitat: UInt8, Sendable { case land, water, both, air }
/// A kind of creature. The life part keeps the list; its picture is `BodyKind(species:)`.
public struct Species: Sendable, Identifiable { public let id, name: String, kind: BodyKind, diet: Diet, habitat: Habitat, stats: Stats
    /// Attacks others unasked; can found villages; lays eggs; keeps together.
    public var isWild = false, isSapient = false, laysEggs = false, isHerd = false, size: Float = 1, traits: [TraitID] = [], biomes: [Biome] = []
    public init(_ id: String, _ name: String, _ kind: BodyKind, _ diet: Diet, _ habitat: Habitat, _ stats: Stats) { (self.id, self.name, self.kind, self.diet, self.habitat, self.stats) = (id, name, kind, diet, habitat, stats) } }

// MARK: What can be looked at

public enum Subject: Hashable, Sendable { case being(BodyID), village(Ref), kingdom(Ref), alliance(Ref), war(Ref), clan(Ref), family(Ref), culture(Ref), religion(Ref), language(Ref), army(Ref), plot(Ref), subspecies(Ref), book(Ref), item(BodyID, Item.Slot), tile(Int) }
/// A window about something, worded by the part that owns it and drawn by the app without knowing what it is.
public struct Page: Sendable { public struct Line: Sendable { public var label, value: String, bar: Float?, colour: UInt32?, link: Subject?
        /// A control: chosen, it sends the power with this page's subject as `hit`. For editors of traits and items and for the switches of the laws.
        public var act: String?, isOn: Bool?
        public init(_ label: String, _ value: String = "", bar: Float? = nil, colour: UInt32? = nil, link: Subject? = nil, act: String? = nil, isOn: Bool? = nil) { (self.label, self.value, self.bar, self.colour, self.link, self.act, self.isOn) = (label, value, bar, colour, link, act, isOn) } }
    public struct Section: Sendable { public var title: String, lines: [Line]; public init(_ title: String, _ lines: [Line]) { (self.title, self.lines) = (title, lines) } }
    public var subject: Subject?, title, subtitle: String, sections: [Section]
    public init(_ subject: Subject?, _ title: String, _ subtitle: String = "", _ sections: [Section] = []) { (self.subject, self.title, self.subtitle, self.sections) = (subject, title, subtitle, sections) } }
/// Which borders the map shows, and lists of all there are.
public enum Layer: String, CaseIterable, Sendable, Codable { case none = "None", kingdoms = "Kingdoms", villages = "Villages", alliances = "Alliances", clans = "Clans", cultures = "Cultures", religions = "Religions", languages = "Languages", families = "Families", subspecies = "Subspecies", armies = "Armies" }
/// Something small above the world: a crown, a battle, a speech bubble, a name.
public struct Mark: Sendable { public enum Kind: String, Sendable { case name, king, leader, army, battle, boat, plot, favourite, mood, task, speech, coin, arrow, species, status }
    public var kind: Kind, at: SIMD3<Float>, text: String, icon: [String], colour: UInt32, to: SIMD3<Float>?
    public init(_ kind: Kind, at: SIMD3<Float>, text: String = "", icon: [String] = [], colour: UInt32 = 0xFFFFFF, to: SIMD3<Float>? = nil) { (self.kind, self.at, self.text, self.icon, self.colour, self.to) = (kind, at, text, icon, colour, to) } }

// MARK: Laws, ages, history

public struct Law: Sendable, Identifiable { public let id, group, name, hint: String, isOnAtFirst: Bool; public init(_ id: String, _ group: String, _ name: String, _ hint: String, _ on: Bool) { (self.id, self.group, self.name, self.hint, self.isOnAtFirst) = (id, group, name, hint, on) } }
public enum Age: String, CaseIterable, Sendable, Codable { case morning, longNoon, blackout, greatRain, twinMoons, overclock, strayMagic, deepFreeze, smog, yellowSign
    public var title: String { switch self { case .morning: "Morning"; case .longNoon: "Long Noon"; case .blackout: "Blackout"; case .greatRain: "Great Rain"; case .twinMoons: "Twin Moons"; case .overclock: "Overclock"; case .strayMagic: "Stray Magic"; case .deepFreeze: "Deep Freeze"; case .smog: "Smog"; case .yellowSign: "Yellow Sign" } } }
public struct Happening: Sendable, Codable { public var year: Double, text: String, colour: UInt32, place: SIMD2<Float>? }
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

/// What happens to everybody, told by one part to the others in the step after.
public enum Tiding: Sendable { case born(BodyID), died(BodyID, by: BodyID?, cause: Wound?), killed(BodyID, victim: BodyID), changed(BodyID), blast(SIMD2<Float>, radius: Float), struck(tile: Int), aged(Age), ruled(law: String) }
/// One part of the world. It keeps its own state and shares only what stands in `Realm`.
public protocol Domain: AnyObject {
    /// "land", "life", "peoples", "ruin", "gifts": the first half of its powers' names.
    static var name: String { get }
    static var powers: [Power] { get }
    static var laws: [Law] { get }
    init()
    /// Once, when there are people and ground.
    func begin(_ r: Realm)
    /// Thirty times a second of the city's time. Spread heavy work: all parts together may take 4 ms on an M1 with 5,000 souls and 40,000 tiles.
    func step(_ r: Realm)
    /// One stroke of one of its powers. The answer is what the god reads; nil: say nothing.
    func wield(_ s: Stroke, _ r: Realm) -> String?
    /// The lines it knows about a thing. The app shows all parts' sections together.
    func describe(_ s: Subject, _ r: Realm) -> [Page.Section]
    /// All there are of a layer, by rank, for lists; and one colour per tile, 0 for nobody's, for the map.
    func list(_ l: Layer, _ r: Realm) -> [Page.Line]
    func zones(_ l: Layer, _ r: Realm) -> [UInt32]?
    func marks(_ r: Realm) -> [Mark]
    /// Smoke, fire and lamps it wants shown now.
    func plumes(_ r: Realm) -> (plumes: [Plume], lights: [Light])
    func save(_ r: Realm) throws -> Data
    func load(_ d: Data, _ r: Realm) throws
}
public extension Domain {
    static var laws: [Law] { [] }
    func begin(_ r: Realm) {}
    func describe(_ s: Subject, _ r: Realm) -> [Page.Section] { [] }
    func list(_ l: Layer, _ r: Realm) -> [Page.Line] { [] }
    func zones(_ l: Layer, _ r: Realm) -> [UInt32]? { nil }
    func marks(_ r: Realm) -> [Mark] { [] }
    func plumes(_ r: Realm) -> (plumes: [Plume], lights: [Light]) { ([], []) }
    func save(_ r: Realm) throws -> Data { Data() }
    func load(_ d: Data, _ r: Realm) throws {}
}
