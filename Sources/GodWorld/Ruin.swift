import Foundation
import simd
import VoxelEngine
import WorldSim

/// Everything that breaks things: what falls, what lies in wait, what creeps, what blows and what the years bring by themselves.
/// It works through the ground's fields wherever it can, so that fire finds the parcel and rain finds the foundry without either knowing.
public final class RuinDomain: Domain {
    public static let name = "ruin"
    /// What is kept with the world.
    struct Kept: Codable { var falling: [Faller] = [], due: [Due] = [], whirls: [Whirl] = [], troubles: [Trouble] = [], sleighs: [Sleigh] = [], nests: [Ref: Nest] = [:], creep: [Int: Ref] = [:]
        var memories: [Ref: Memories] = [:], flock: [BodyID: Follower] = [:], next = 3.0, drawn: [String: Int] = [:], ratKing = -9.0, seen: [String] = []
        /// Disasters that are not over yet; and charges laid by hand, by tile, with the deed they belong to.
        var woes: [Woe]?, laid: [Int: Int]?
        /// When fire was last seen, by patch of eight tiles by eight: soot alone does not tell old burnt ground from ground that still smokes.
        var burnt: [Int: Double]? }
    var kept = Kept()
    /// Only for the eye: bursts that fade, and whether the models are known to the picture.
    struct Flash { var id: UInt64, at: SIMD3<Float>, radius: Float, born, lasts: Double, colour: UInt32, kind: Plume.Kind }
    var flashes: [Flash] = [], isModelled = false, nextFlash: UInt64 = 0
    /// Nests, irresistible things and fallen stars, so that nobody has to look through all houses for them.
    var ours: [Ref] = []
    /// Who is on the way to tear down which nest. Never saved: whoever sent them sends them again.
    var errands: [BodyID: (nest: Ref, until: Double)] = [:]
    public init() {}

    public func step(_ r: Realm) {
        now = r.seconds; listen(r); physics(r); scan(r); grow(r); tempt(r); remember(r)
        if r.years >= kept.next { draw(r) }; if r.steps % 30 == 7 { silent(r) }; if r.steps % 30 == 19 { attend(r) }
    }
    func physics(_ r: Realm) { now = r.seconds; fall(r); fuses(r); blow(r); shake(r); fly(r)
        flashes.removeAll { now - $0.born > $0.lasts } }

    /// What others told.
    private func listen(_ r: Realm) { for t in r.tidings { r.inYourName(t.deed) { hear(t, r) } } }
    private func hear(_ t: Tiding, _ r: Realm) { switch t.event {
        case .blast: explode(t, r)
        case .struck: if t.who == nil, let p = t.at { struck(p, r) }
        case .rite: if let p = t.at { rite(t.word, p, r) }
        case .ruined: lose(t, r); if case let .structure(s)? = t.subject { fell(s, by: t.who, r) }
        case .died: toll(t, r)
        case .hurt, .bitten: suffer(t, r)
        case .killed: rage(t, r)
        case .learned: if let w = t.who, let p = t.at, r.has(w, "unlucky") || r.has(status: "cursed", w), r.isLaw("ruin.other"), r.dice.roll() < 0.05 { call("reader", at: p, r) }
        case .born: if let w = t.who, let p = t.at { bornOnCreep(w, p, r) }
        default: break } }

    private var claimed: [Ref: Int] = [:]
    var rotSeen = false
    /// Every tile once a second, a thirtieth of them a step.
    private func scan(_ r: Realm) { let n = r.land.tiles.count; var i = Int(r.steps % 30); let isBaked = !bare(r) && r.age == .longNoon && r.isLaw("ruin.other")
        while i < n { let t = r.land[i]
            if t.cover.isCreep {
                tend(i, t, r)
                if let ref = kept.creep[i] {
                    if let nest = kept.nests[ref], NestKind.all[nest.kind]?.cover == t.cover { claimed[ref, default: 0] += 1 }
                    else { kept.creep[i] = nil }
                }
            } else {
                if !kept.creep.isEmpty, kept.creep[i] != nil { kept.creep[i] = nil }
                if t.cover.isCharge { watch(i, t, r) } else if t.cover == .bitrot { rotSeen = true; rot(i, t, r) }
            }
            if t.fire > 0 { if kept.burnt == nil { kept.burnt = [:] }; kept.burnt![patch(i, r)] = r.years }
            else if isBaked, t.char > 60, r.land.owner[i] == 0, r.dice.roll() < 0.0004 { ember(i, r) }
            i += 30 }
        // Rain and frost have washed the last of the black off by then.
        if r.steps % 1800 == 0, kept.burnt?.isEmpty == false { kept.burnt = kept.burnt!.filter { r.years - $0.value < 4 } }
        if r.steps % 30 == 0 {
            for ref in kept.nests.keys { kept.nests[ref]!.held = claimed[ref] ?? 0 }
            claimed.removeAll(keepingCapacity: true)
        } }

    public func save(_ r: Realm) throws -> Data { try PropertyListEncoder.binary.encode(kept) }
    public func load(_ d: Data, _ r: Realm) throws { kept = try PropertyListDecoder().decode(Kept.self, from: d); func now(_ x: BodyID?) -> BodyID? { x.flatMap { r.reborn[$0] } }
        for i in kept.falling.indices { kept.falling[i].stroke = 0; kept.falling[i].picture = 0; kept.falling[i].by = now(kept.falling[i].by) }; for i in kept.sleighs.indices { kept.sleighs[i].stroke = 0; kept.sleighs[i].picture = 0 }
        for i in kept.whirls.indices { kept.whirls[i].stroke = 0 }; for i in kept.troubles.indices { kept.troubles[i].stroke = 0 }
        flashes = []; claimed = [:]; rotSeen = false; indexStructures(r)
        for k in kept.nests.keys { kept.nests[k]!.brood = kept.nests[k]!.brood.compactMap(now); kept.nests[k]!.seen = kept.nests[k]!.seen?.compactMap(now) }; errands = [:]
        for k in kept.woes?.indices ?? 0..<0 { let w = kept.woes![k]; kept.woes![k].stroke = 0; kept.woes![k].there = w.there.compactMap(now); kept.woes![k].guests = w.guests.compactMap(now)
            kept.woes![k].helpers = Dictionary(uniqueKeysWithValues: w.helpers.compactMap { k, v in now(k).map { ($0, v) } }) }; kept.flock = Dictionary(uniqueKeysWithValues: kept.flock.compactMap { k, v in now(k).map { ($0, v) } }) }

    // MARK: Helpers of all its files
    /// Runs an entry's rules at a place where nobody stands: only what they do to the ground, or bring, comes true.
    static let nobody = BodyID(index: .max, generation: 0)
    func bare(_ r: Realm) -> Bool { r.isLaw("ruin.mercy") }
    /// Height of the ground, for things that fall on it.
    func floor(_ p: SIMD2<Float>, _ r: Realm) -> Float { r.people.footing(near: p)?.z ?? r.land.index(p).map { Float(r.land[$0].rise) * 0.25 } ?? 0 }
    /// Which of the god's strokes is at work; 0 outside them.
    var stroke = 0, strokes = 0, now = 0.0
    func flash(_ p: SIMD3<Float>, _ radius: Float, _ colour: UInt32 = 0, _ kind: Plume.Kind = .fire, lasts: Double = 0.8) { nextFlash += 1; flashes.append(Flash(id: nextFlash, at: p, radius: radius, born: now, lasts: lasts, colour: colour, kind: kind)); if flashes.count > 60 { flashes.removeFirst() } }
    func villages(_ r: Realm) -> [Group] { r.groups.values.filter { $0.kind == .village && $0.ended == nil && !(r.members[$0.id] ?? []).isEmpty }.sorted { $0.id < $1.id } }
    func isPlaceable(_ i: Int, _ r: Realm) -> Bool { let t = r.land[i]; return !t.soil.isSea && !t.isBuilt && !t.isBarred }
    func everybody(_ p: SIMD2<Float>, _ radius: Float, _ r: Realm, living: Bool = true) -> [Being] { var all: [Being] = []; r.people.near(p, radius) { if !living || !$0.isDead { all.append($0) }; return true }; return all }
    func inside(_ s: Structure, _ p: SIMD2<Float>, _ slack: Float = 0) -> Float { let q = simd_clamp(p, s.low, s.high); return simd_distance(q, p) - slack }
    func near(_ r: Realm, _ p: SIMD2<Float>) -> String { villages(r).min { simd_distance($0.middle, p) < simd_distance($1.middle, p) }.flatMap { simd_distance($0.middle, p) < 24 ? " near \($0.name)" : nil } ?? "" }
}
