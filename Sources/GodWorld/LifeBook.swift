import Foundation
import simd
import VoxelEngine
import WorldSim

/// One kind of creature as it is written down: body and habits (`s`), effects (`e`), and what only this part needs to know.
struct Creature: Sendable { var s: Species, e: Entry
    /// By name, where no shared word fits: old quarrels and old friendships.
    var foes: Set<String> = [], friends: Set<String> = []
    /// What it would walk into a village for, dearest first. Food only when hungry.
    var wants: [Good] = []
    /// Runs rather than fights; fights from afar; what its droppings leave; colour and light laid over it.
    var isTimid = false, shot: Shot?, leaves: Growth?, tint: UInt32 = 0xFFFFFF, tinted: Float = 0, glow: Float = 0
    /// Water on the ground deeper than this hurts it, and it knows. Read off its own rules.
    private(set) var wades = Float.infinity
    /// Health, damage and years are whole numbers, not changes.
    init(_ kind: BodyKind, _ name: String, _ line: String, rank: Int, _ diet: Diet, _ tags: Tags, _ biomes: [Biome] = [], id: String? = nil, health: Float, damage: Float, years: Float, pace: Float = 1, _ habitat: Habitat = .land, _ shape: (inout Creature) -> Void = { _ in }) {
        let id = id ?? "\(kind)"; s = Species(id, kind, diet, habitat); s.rank = rank; s.biomes = biomes; e = Entry(.species, id, name, line); e.tags = tags
        e.add = [.health: health - 100, .damage: damage - 10, .lifespan: years - 80]; if pace != 1 { e.times[.pace] = pace }; if habitat == .water || habitat == .both { e.tags.insert(.swimming) }; if habitat == .air { e.tags.insert(.flying) }
        shape(&self); settle() }
    /// The habits that follow from what it eats and how it lives.
    private mutating func settle() { var u: [UrgeID: Float] = [:]
        // Rain quenches bodies made of fire, not anybody carrying a hot tool or running a fever.
        if e.tags.contains(.hot) { e.rules.append(Rule(.always, if: [.age(.greatRain), .not(.indoors)], .health(-2, .drowning))); if !s.isSapient, !e.tags.contains(.giant) { u["life.shelter"] = 1 } }
        for x in e.rules where x.when == .always && x.ifs.count == 1 { guard case let .ground(.water, above: most) = x.ifs[0] else { continue }
            for then in x.thens { if case let .health(change, _) = then, change < 0 { wades = min(wades, most) } } }
        if diet.contains(.sunlight) { e.rules.append(Rule(.always, if: [.not(.night)], .need(.food, 0.03))) }
        if !s.isSapient, !Self.workers.contains(s.id) { for x in ["wander", "defend", "mad", "shun"] { u["life." + x] = 1 }; if e.tags.contains(.living) { u["life.rest"] = 1; u["life.warm"] = 1 }; if isTimid { u["life.flee"] = 1 }
            // An animal has its own rules for a fight and knows when one is over. The blind hitting back is for people.
            u["gifts.fight"] = 0
            if diet.meets(Self.browse) { u["life.graze"] = 1 }; if diet.meets([.meat, .fish, .insects, .ownKind]) { u["life.hunt"] = 1 }; if diet.contains(.fish) { u["life.fish"] = 1 }; if diet.contains(.carrion) { u["life.scavenge"] = 1 }
            if diet.contains(.current) { u["life.charge"] = 1 }; if diet.contains(.dreams) { u["life.dream"] = 1 }
            if [.live, .eggs, .budding, .division, .spores].contains(s.birth) { u["life.mate"] = 1 }; if s.isHerd { u["life.follow"] = 1 }; if !s.biomes.isEmpty { u["life.home"] = 1 }; if s.habitat == .water { u["life.gasp"] = 1 }
            // What it does for somebody it belongs to, should it ever belong to somebody.
            if s.livesWithPeople(e.tags) { u["life.heel"] = 1; if s.isHerd { u["life.flock"] = 1 }; if s.traits.contains("loyal") { u["life.bark"] = 1; u["life.roundup"] = 1 } } }
        else if s.isSapient, s.habitat == .land, e.tags.contains(.thief) || e.urges["life.raid"] != nil { u["life.rustle"] = 1 }
        e.urges.merge(u) { a, _ in a }; for x in foes.union(friends).sorted() { e.affects.append("species." + x) }; for x in [s.uplifted, s.reborn, s.undead] { if let x { e.affects.append("species." + x) } } }
    var diet: Diet { s.diet }
    static let browse: Diet = [.grass, .leaves, .fruit, .flowers, .grain, .mushrooms, .wood, .minerals, .algae, .solder]
    /// They follow a fixed rule and have no mind.
    static let workers: Set<String> = ["antBlue", "antGreen", "antBlack", "antRed", "sandSpider", "worm", "handOfGod"]
    mutating func suffers(_ f: Field, _ harm: Float, _ w: Wound, above: Float = 0.15) { e.rules.append(Rule(.always, if: [.ground(f, above: above)], .health(-harm, w))) }
    mutating func urge(_ all: UrgeID...) { for u in all { e.urges[u] = 1 } }
    mutating func onHit(_ status: StatusID, _ seconds: Float, chance: Float) { e.rules.append(Rule(.by(.hurt), if: [.chance(chance)], .other(.afflict(status, seconds)))) }
    static let all: [Creature] = animals + peoples + monsters + oddities + giants
    static let of: [String: Creature] = Dictionary(all.map { ($0.s.id, $0) }) { a, _ in a }
    /// Wild kinds by where they live, each once.
    static let wild: [Biome: [String]] = { var out: [Biome: [String]] = [:]; for c in animals + oddities where !c.s.isSapient { for b in c.s.biomes { out[b, default: []].append(c.s.id) } }; return out }()
}
extension Diet { func meets(_ o: Diet) -> Bool { !isDisjoint(with: o) } }
