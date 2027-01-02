import Foundation
import WorldSim

// What ties the world together. No part knows another's things by name: everything is an `Entry` with rules about the same few shared words,
// so whatever is added works with all there is. `Realm` runs the rules; `Lore.loners` finds what is tied to nothing.

// MARK: Shared words

public enum Tag: UInt8, CaseIterable, Sendable, Codable { case hot, cold, wet, dry, metal, wood, plant, meat, stone, glass, silicon, bloody, holy, cursed, undead, living, beast, person, monster, machine, magic, sweet, garlic, loud, bright, dark
    case filthy, venomous, infected, giant, tiny, flying, swimming, royal, thief, kind, cruel, mad, hidden, rotten, insect, fish, mage, spirit, child, elder, famous, cannibal, wolfish, mechanical, sour, lucky, sharp, blunt, explosive, wealthy, outcast }
/// A set of tags.
public struct Tags: Sendable, Hashable, Codable, ExpressibleByArrayLiteral { public var bits: UInt64 = 0
    public init() {}; public init(arrayLiteral all: Tag...) { for t in all { insert(t) } }
    public mutating func insert(_ t: Tag) { bits |= 1 << UInt64(t.rawValue) }
    public mutating func formUnion(_ o: Tags) { bits |= o.bits }
    public func contains(_ t: Tag) -> Bool { bits & 1 << UInt64(t.rawValue) != 0 }
    public func meets(_ o: Tags) -> Bool { bits & o.bits != 0 }
    public var all: [Tag] { Tag.allCases.filter(contains) } }
/// Each 0 (none left) ... 1 (all is well). A kind that has no such need keeps it at 1.
public enum Need: Int, CaseIterable, Sendable, Codable { case food, blood, warmth, sleep, safety, company, belief, current }
/// What a tile holds.
public enum Field: UInt8, CaseIterable, Sendable, Codable { case water, fire, frost, heat, char, blood, taint, magic }
public enum Good: String, CaseIterable, Sendable, Codable { case grain, fruit, berries, mushrooms, honey, fish, meat, bread, stew, sweets, tea, coffee, garlic, herbs, blood, bones, hide, scales, wood, stone, copper, brass, silicon, cobalt, gold, moonstone, starmetal, glass, cloth, manure, current, dreams, milk, eggs, wool
    public var isFood: Bool { switch self { case .milk, .eggs, .grain, .fruit, .berries, .mushrooms, .honey, .fish, .meat, .bread, .stew, .sweets, .tea, .coffee, .garlic, .herbs: true; default: false } } }
public enum Stat: Int, CaseIterable, Sendable, Codable { case health, damage, armour, pace, haste, reach, accuracy, critical, criticalHit, targets, puff, spark, lifespan, fertility, litter, mutation, hunger, size, mass, sight, loyalty, charm, diplomacy, warfare, stewardship, wits, armySize, villageLimit, push, healing, stealth, will }
/// Numbers of a being from everything it is, wears and belongs to.
public struct Stats: Sendable, Equatable { public var all: SIMD32<Float> = .zero
    public init(_ d: [Stat: Float] = [:]) { for (k, v) in d { all[k.rawValue] = v } }
    public subscript(_ s: Stat) -> Float { get { all[s.rawValue] } set { all[s.rawValue] = newValue } }
    /// Everybody's before anything is added.
    public static let plain = Stats([.health: 100, .damage: 10, .pace: 1, .haste: 1, .reach: 1, .accuracy: 1, .critical: 0.05, .criticalHit: 2, .targets: 1, .puff: 100, .spark: 20, .lifespan: 80, .fertility: 1, .litter: 1, .mutation: 0.05, .hunger: 1, .size: 1, .mass: 1, .sight: 8, .wits: 5, .villageLimit: 3, .armySize: 10, .healing: 1]) }

/// All that can happen to somebody or somewhere. `Tiding` carries it.
public enum Event: String, CaseIterable, Sendable, Codable { case born, hatched, grew, died, killed, hurt, bitten, drained, maimed, healed, ate, starved, slept, woke, talked, befriended, fellInLove, mated, betrayed, stole, gave, learned, levelled, converted, turned, evolved
    case crowned, dethroned, founded, joined, left, ended, warBegan, warEnded, battle, captured, rebelled, plotted, foiled, rite, spell, built, ruined, burnt, flooded, frozen, thawed, sprouted, blast, struck, disaster, aged, ruled, dawn, dusk, fullMoon, bloodMoon, month, year, possessed, touched, buried, feasted, hunted, discovered, harvested, made, claimed }

// MARK: Rules

/// When this happens, if all of that holds, do these. The one way in which things affect each other without knowing each other.
public struct Rule: Sendable {
    public enum When: Sendable, Equatable {
        /// Once a second for whoever has it or stands on it.
        case always
        /// It happened to me; I did it to somebody; I saw it happen.
        case to(Event), by(Event), seen(Event)
        public var event: Event? { switch self { case .always: nil; case let .to(e), let .by(e), let .seen(e): e } } }
    /// "Other" is who did it to me, whom I did it to, or whom I saw it happen to.
    public indirect enum If: Sendable { case me(Tag), other(Tag), trait(TraitID), status(StatusID), need(Need, below: Float), ground(Field, above: Float), biome(Biome), law(String), age(Age), night, indoors, stat(Stat, above: Float), healthBelow(Float), mood(below: Float), likesOther, hatesOther, sameGroup(GroupKind), belongs(GroupKind), chance(Float), not(If)
        /// Has nobody and does not mourn; has somebody, and nothing in the way of a child; cannot stand somebody, whether here or not.
        case single, paired, grudge
        /// It rains here, or is just about to.
        case rain
        /// Snow lies here, fallen or of the season.
        case snow
        /// An animal that belongs to somebody, or to a village's herd.
        case kept }
    public indirect enum Then: Sendable {
        case need(Need, Float), health(Float, Wound), afflict(StatusID, Float), cure(StatusID), gain(TraitID), lose(TraitID)
        /// Adds to a field of the ground here, within a radius in tiles.
        case ground(Field, Float, radius: Int), biome(Biome, radius: Int)
        /// A change of mood, with the thought that goes with it, in the being's own words.
        case mood(Float, String)
        /// What I feel for the other from now on, -1...1 added.
        case feel(Float)
        /// Becomes another kind; `forSeconds` more than 0: and turns back after that.
        case turn(String, forSeconds: Float), spawn(String), drop(Good, Int), tell(Event), renown(Int), money(Int)
        /// At most this many coins go from the other's purse into mine.
        case pocket(Int)
        /// The same done to the other, or to everybody near with that tag.
        case other(Then), near(Tag?, radius: Float, Then) }
    public var when: When, ifs: [If], thens: [Then]
    public init(_ when: When, if ifs: [If] = [], _ thens: Then...) { (self.when, self.ifs, self.thens) = (when, ifs, thens) } }

/// Anything that has an effect: a trait, a status, a quality of a sword, a biome, a faith's custom, a kind of creature.
public struct Entry: Sendable, Identifiable {
    public enum Kind: String, CaseIterable, Sendable, Codable { case species, trait, make, status, gene, urge, item, quality, material, biome, cover, growth, clan, culture, religion, language, kingdom, building, landmark, job, book, plot, spell, move, weather, age, disaster, power, food, illness, event
        /// Elements and bare soils: fire, deep water, ice, sand. The land part applies them to whoever stands there.
        case ground }
    public enum Rarity: Int, Sendable, Codable { case common, rare, epic, legendary }
    public let kind: Kind, id, name, line: String
    public var key: String { kind.rawValue + "." + id }
    public var rarity = Rarity.common, group = "", icon: [String] = []
    /// What it makes of its bearer: tags, and numbers added first and multiplied after.
    public var tags: Tags = [], add: [Stat: Float] = [:], times: [Stat: Float] = [:]
    /// How much likelier an urge becomes: 1 is as before, 0 never. An urge that is not common needs somebody to name it.
    public var urges: [UrgeID: Float] = [:]
    /// What its bearer thinks of anyone with such a tag, -1...1.
    public var regard: [Tag: Float] = [:]
    public var rules: [Rule] = []
    /// For a status, when it runs out; for a trait, at death: what happens then.
    public var ending: [Rule.Then] = []
    /// Never together with these of its own kind. The chance that a child gets it from a parent who has it, and that a newborn has it by itself.
    public var against: [String] = [], inherited: Float = 0, inborn: Float = 0
    /// Goods used up and made, for buildings, jobs, food and recipes.
    public var takes: [Good: Int] = [:], gives: [Good: Int] = [:]
    /// Keys of entries that affect it or that it affects in hand-written code, such as "species.wolf". Tests check that they exist.
    public var affectedBy: [String] = [], affects: [String] = []
    public init(_ kind: Kind, _ id: String, _ name: String, _ line: String, _ shape: (inout Entry) -> Void = { _ in }) { (self.kind, self.id, self.name, self.line) = (kind, id, name, line); shape(&self) } }

// MARK: Urges

public typealias UrgeID = String
/// Something a mind may want to do next. Its part carries it out in `Domain.pursue`.
public struct Urge: Sendable, Identifiable { public enum Layer: Int, Sendable, CaseIterable { case idle, daily, wish, pressing, now }
    /// "life.hunt": the part before the dot carries it out.
    public let id: UrgeID, name, line: String, layer: Layer, weight, rest: Float, isCommon: Bool, ifs: [Rule.If]
    /// `rest`: seconds before it may come again.
    public init(_ id: UrgeID, _ name: String, _ line: String, _ layer: Layer, weight: Float = 1, rest: Float = 5, common: Bool = true, if ifs: [Rule.If] = []) { (self.id, self.name, self.line, self.layer, self.weight, self.rest, self.isCommon, self.ifs) = (id, name, line, layer, weight, rest, common, ifs) } }
public enum Pursuit: Sendable { case going, done, failed }

// MARK: The book of everything

public enum Lore {
    public static let entries: [Entry] = Realm.kinds.flatMap { $0.entries }
    public static let byKey: [String: Entry] = Dictionary(entries.map { ($0.key, $0) }) { a, _ in a }
    public static func find(_ kind: Entry.Kind, _ id: String) -> Entry? { byKind[kind]?[id] }
    static let byKind: [Entry.Kind: [String: Entry]] = Dictionary(grouping: entries, by: \.kind).mapValues { Dictionary($0.map { ($0.id, $0) }) { a, _ in a } }
    public static func all(_ kind: Entry.Kind) -> [Entry] { entries.filter { $0.kind == kind } }
    public static let urges: [Urge] = Realm.kinds.flatMap { $0.urges }, urge = Dictionary(urges.map { ($0.id, $0) }) { a, _ in a }

    /// What an entry listens to and what it changes, as words two entries can share.
    static func ties(_ e: Entry) -> (reads: Set<String>, writes: Set<String>) { var i = Set<String>(), o = Set<String>()
        func see(_ c: Rule.If) { switch c { case let .me(t), let .other(t): i.insert("tag.\(t)"); case let .trait(t): i.insert("trait." + t); case let .status(s): i.insert("status." + s); case let .need(n, _): i.insert("need.\(n)"); case let .ground(f, _): i.insert("field.\(f)"); case let .biome(b): i.insert("biome.\(b)"); case let .age(a): i.insert("age." + a.rawValue); case .mood: i.insert("mood"); case .likesOther, .hatesOther: i.insert("feeling"); case let .stat(s, _): i.insert("stat.\(s)"); case .grudge: i.insert("feeling"); case .single: i.insert("status.mourning"); case .paired: i.formUnion(["status.afterglow", "status.pregnant"]); case .night: i.insert("event.dusk"); case .rain: i.formUnion(["weather.raincloud", "weather.thundercloud"]); case .snow: i.insert("field.frost"); case .kept: i.insert("feeling"); case let .not(x): see(x); default: break } }
        func act(_ t: Rule.Then) { switch t { case let .need(n, _): o.insert("need.\(n)"); case .health: o.insert("event.hurt"); case let .afflict(s, _): o.insert("status." + s); case let .cure(s): o.insert("status." + s); case let .gain(x), let .lose(x): o.insert("trait." + x); case let .ground(f, _, _): o.insert("field.\(f)"); case let .biome(b, _): o.insert("biome.\(b)"); case .mood: o.insert("mood"); case .feel: o.insert("feeling"); case let .turn(s, _), let .spawn(s): o.insert("species." + s); case let .drop(g, _): o.insert("good.\(g)"); case let .tell(e): o.insert("event.\(e)"); case .renown, .money: break; case .pocket: o.insert("event.stole"); case let .other(x): act(x); case let .near(t, _, x): if let t { i.insert("tag.\(t)") }; act(x) } }
        for r in e.rules { if let v = r.when.event { i.insert("event.\(v)") }; r.ifs.forEach(see); r.thens.forEach(act) }
        e.ending.forEach(act); for t in e.tags.all { o.insert("tag.\(t)") }; for t in e.regard.keys { i.insert("tag.\(t)") }; for u in e.urges.keys { o.insert("urge." + u) }
        for s in e.add.keys { o.insert("stat.\(s)") }; for s in e.times.keys { o.insert("stat.\(s)") }
        if !e.regard.isEmpty { o.insert("feeling") }
        if e.kind == .species, let s = species[e.id] { for g in s.drops.keys { o.insert("good.\(g)") } }
        if e.kind == .age { let slots = AgeClock().slots
            for (n, a) in slots.enumerated() where a.rawValue == e.id { o.insert("age." + slots[(n + 1) % slots.count].rawValue) }
        }
        for g in e.takes.keys { i.insert("good.\(g)") }; for g in e.gives.keys { o.insert("good.\(g)") }
        if let u = e.kind == .urge ? urge[e.id] : nil { u.ifs.forEach(see) }
        i.insert(e.key); i.formUnion(e.affectedBy.map { "to." + $0 }); return (i, o) }
    /// For every entry, how many others change something it listens to and how many listen to what it changes.
    public static func links(_ all: [Entry] = entries) -> [String: (from: Int, to: Int)] {
        var readers: [String: Set<String>] = [:], writers: [String: Set<String>] = [:]; let t = all.map { ($0, ties($0)) }
        for (e, x) in t { for w in x.reads { readers[w, default: []].insert(e.key) }; for w in x.writes { writers[w, default: []].insert(e.key) } }
        // Some executable pursuits have no separate book page. They still read the same signals.
        for u in urges where byKey["urge." + u.id] == nil {
            let e = Entry(.urge, u.id, u.name, u.line)
            for w in ties(e).reads { readers[w, default: []].insert(e.key) }
        }
        // The status basket and custom spawn both enumerate the entire status catalogue.
        for power in HandDomain.powers where power.id == "hand.statuses" || power.id == "hand.made" {
            for e in all where e.kind == .status { writers[e.key, default: []].insert("power." + power.id) }
        }
        var from: [String: Set<String>] = [:], to: [String: Set<String>] = [:]
        for (e, x) in t { for w in x.reads { from[e.key, default: []].formUnion(writers[w] ?? []) }; for w in x.writes { to[e.key, default: []].formUnion(readers[w] ?? []) }
            // A body with a tag feels whatever is aimed at that tag.
            for g in e.tags.all { from[e.key, default: []].formUnion(readers["tag.\(g)"] ?? []) }
            for k in e.affects { to[e.key, default: []].insert(k); from[k, default: []].insert(e.key) }; for k in e.affectedBy { from[e.key, default: []].insert(k); to[k, default: []].insert(e.key) } }
        return Dictionary(all.map { e in (e.key, (from[e.key, default: []].subtracting([e.key]).count, to[e.key, default: []].subtracting([e.key]).count)) }, uniquingKeysWith: { first, _ in first }) }
    /// Whatever fewer than two others affect, or that affects fewer than two others.
    public static func loners(_ all: [Entry] = entries) -> [String] { links(all).filter { $0.value.from < 2 || $0.value.to < 2 }.map { "\($0.key): \($0.value.from) in, \($0.value.to) out" }.sorted() }
}
