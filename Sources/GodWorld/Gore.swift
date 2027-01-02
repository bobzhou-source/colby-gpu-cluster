import Foundation
import simd
import VoxelEngine
import WorldSim

/// How much of it the god wants to see. The world goes on in the same way with any of them.
public enum Gore: Int, Sendable { case off, some, full }
public extension Realm {
    var gore: Gore { isLaw("gore.off") ? .off : isLaw("gore.some") ? .some : .full }
    func level(_ f: Field, at i: Int) -> Float { land[i][f] }
}
extension Realm {
    /// Who is out of doors near here, nearest first, at most `most`. Collected before anything is asked of them: asking may renew a body.
    func around(_ p: SIMD2<Float>, _ r: Float, most: Int = 48) -> [(id: BodyID, far: Float)] { var all: [(id: BodyID, far: Float)] = []
        people.near(p, r) { all.append(($0.id, simd_distance(SIMD2($0.place.x, $0.place.y), p))); return all.count < 160 }
        all.sort { ($0.far, $0.id) < ($1.far, $1.id) }; if all.count > most { all.removeLast(all.count - most) }; return all }
    func far(_ a: BodyID, _ b: BodyID) -> Float { guard let p = place(a), let q = place(b) else { return .infinity }; return simd_distance(p, q) }
    func say(_ id: BodyID) -> String { souls[id]?.called ?? "somebody" }
    /// Takes goods from a store, if they are there.
    func take(_ g: Good, _ n: Int, from v: Ref) -> Bool { guard v != 0, let have = groups[v]?.goods[g], have >= n else { return false }; groups[v]!.goods[g] = have - n; return true }
}

/// Blood, wounds, lost limbs, remains, graves, and the dead who do not stay down.
public final class GoreDomain: Domain {
    public static let name = "gore"
    public static let powers: [Power] = [
        Power("gore.blood", .ruin, "Gore", "Blood", "Red paint with consequences: noses turn towards it.", .brush, icon: ["...r....", "...r....", "..rrr...", "..rrr...", ".rrrrr..", ".rwrrr..", ".rrrrr..", "..rrr..."]),
        Power("gore.wash", .nature, "Water", "Mop", "Takes up blood and smells. The mop has seen things.", .brush, icon: ["......n.", ".....n..", "....n...", "...n....", "..ww....", ".wwww...", "wwwwww..", "w.w.w.c."]),
        Power("gore.limb", .ruin, "Gore", "Loosen a screw", "One limb comes off. Again: another one.", .click, icon: ["........", ".ss.....", ".sss....", "..sssr..", "...ssr..", "....r.r.", "...r....", "........"]),
        Power("gore.brass", .gifts, "Body", "Brass limb", "What is missing is replaced, with a small oil can.", .click, icon: ["..yy....", "..yy....", ".yooy...", "..yy....", "..yy....", ".yooy...", ".yyyyy..", "..GGG..."]),
        Power("gore.mend", .gifts, "Body", "Patch up", "Stops the bleeding and grows back what is gone.", .click, icon: ["........", "...rr...", "...rr...", ".rrrrrr.", ".rrrrrr.", "...rr...", "...rr...", "........"]),
        Power("gore.bury", .life, "The dead", "Bury", "A decent hole for everybody under the brush.", .brush, icon: ["..ggg...", ".ggggg..", ".gGgGg..", ".ggggg..", ".gGGGg..", ".ggggg..", "eeeeeeee", "NNNNNNNN"]),
        Power("gore.raise", .life, "The dead", "Up you get", "The dead under the brush get up. They were nearly asleep.", .brush, icon: ["...ww...", "..www...", "..ww.w..", "..wwww..", "...ww...", "...ww...", "NNNNNNNN", "NNNNNNNN"])]
    public static let laws: [Law] = [
        Law("gore.off", "Gore", "No blood shown", "Nothing red, nothing loose. All else goes on as before.", false), Law("gore.some", "Gore", "Some blood", "Half the blood, and limbs only from the worst blows.", false), Law("gore.full", "Gore", "All of it", "Pools, trails, footprints, limbs and remains.", true),
        Law("gore.risen", "Gore", "The dead may rise", "Whoever is left lying too long gets up in a different mood.", true)]

    /// Something that lies dead. Once a body, then bones.
    struct Remain: Codable { var id: Int, body: BodyID?, at: SIMD2<Float>, species, name: String, died: Double, rot: Float = 0, meat: Float = 1, isPerson: Bool, cause: UInt8, killer: BodyID?, village: Ref, family: Ref, isTainted, isMonster: Bool, isJudged = false, isDust: Bool? = nil, born: Double? = nil }
    struct Grave: Codable { var name, species: String, born, died: Double, cause: UInt8, family: Ref, village: Ref, sealed: String?
        /// Who it was, as long as the grave is fresh, and whether somebody has already prayed for it back.
        var of: BodyID?, soul: Soul?, look: UInt16?, asked: Bool? }
    struct Stir: Codable { var body: BodyID, into: String, at: Double }
    /// What keeps a ghost here: a body without a grave, and whoever did it.
    struct Haunt: Codable { var body: BodyID?, killer: BodyID?, isBuried = false }
    struct Digging: Codable { var remain: Int, spot: SIMD2<Float>?, isCarried = false, work = 0 }
    struct Kept: Codable {
        let stains: [Int: Stain]?
        let soles: [BodyID: Sole]?
        // Present only in older saves.
        let scent: Data?
        let juice: Data?
        let remains: [Remain]
        let graves: [Ref: Grave]
        let stirs: [Stir]
        let next: Int
        let digs: [BodyID: Digging]?
        let noses: [BodyID: SIMD2<Float>]?
        let bites: [BodyID: Int]?
        let shown: Int?
        let haunts: [BodyID: Haunt]?
    }
    private var haunts: [BodyID: Haunt] = [:]
    var graves: [Ref: Grave] = [:]; private(set) var remains: [Remain] = [], stirs: [Stir] = []
    var stains: [Int: Stain] = [:], weather = [[Int]](repeating: [], count: 30)
    var soles: [BodyID: Sole] = [:]
    private var next = 1, digs: [BodyID: Digging] = [:], noses: [BodyID: SIMD2<Float>] = [:], bites: [BodyID: Int] = [:], shown = Gore.full
    /// Counts of the living by species, and of people, renewed every month.
    private(set) var census: [String: Int] = [:], persons = 0
    public init() {}
    private weak var world: Realm?
    public func begin(_ r: Realm) { world = r; indexTraces(r); count(r); shown = r.gore; r.people.setGore(UInt8(shown.rawValue)) }
    private func held(_ x: Remain) -> Bool { if let id = x.body { return world?.held.contains(id) == true }; return false }
    @inline(__always) func smell(_ i: Int) -> Float { world?.land[i][.blood] ?? 0 }
    private var countedAt: UInt64?
    func count(_ r: Realm) { guard countedAt != r.steps else { return }; countedAt = r.steps; census.removeAll(keepingCapacity: true); persons = 0; for (id, s) in r.souls where !r.dead.contains(id) { census[s.species, default: 0] += 1; if Lore.species[s.species]?.isSapient == true { persons += 1 } } }

    // MARK: Blood

    /// Every people bleeds its own way.
    public enum Juice: UInt8, Sendable, Codable { case red, sap, oil, wax, slime, black, none
        public var colour: UInt32 { switch self { case .red: 0xA3161C; case .sap: 0x9BB23A; case .oil: 0x2A2430; case .wax: 0xF2C66B; case .slime: 0x59B7A0; case .black: 0x17121C; case .none: 0 } } }
    static func juice(_ t: Tags) -> Juice { t.meets([.spirit, .stone, .glass]) ? .none : t.contains(.undead) ? .black : t.meets([.machine, .mechanical]) ? .oil : t.contains(.plant) ? .sap : t.meets([.insect, .fish]) ? .slime : t.contains(.bright) ? .wax : .red }
    /// The kind decides, and whether it still lives. A nose for ore or a sunny temper changes nobody's blood.
    private static func juice(_ id: BodyID, _ now: Tags, _ r: Realm) -> Juice { var t = r.souls[id].flatMap { Lore.find(.species, $0.species)?.tags } ?? []; if now.contains(.undead) { t.insert(.undead) }; return juice(t) }
    func juice(_ id: BodyID, _ r: Realm) -> Juice { Self.juice(id, r.build(id)?.tags ?? [], r) }
    public func colour(at i: Int) -> UInt32 { (stains[i]?.juice ?? .red).colour }
    private func trail(_ r: Realm, from p: SIMD2<Float>) -> SIMD2<Float>? { guard let c = r.land.index(p) else { return nil }; var best = Int(r.land[c].blood) + 12, at: Int?; for i in r.land.under(p, Brush(radius: 3)) where Int(r.land[i].blood) > best { best = Int(r.land[i].blood); at = i }; return at.map(r.land.middle) }
    /// Noses go up: whoever hungers for it, and whoever hunts those who do.
    func call(_ r: Realm, to p: SIMD2<Float>, from bleeding: BodyID? = nil) { var n = 0
        for (id, _) in r.around(p, 15) where id != bleeding && r.isAlive(id) { guard n < 3, let s = r.souls[id], !r.has(status: "scenting", id), let k = Lore.species[s.species] else { continue }
            let isHungry = k.kind == .fly || s[.food] < 0.7 && r.diet(id).meets([.meat, .carrion]) && !k.isSapient || s[.blood] < 0.8 && r.isNight || s.traits.contains("hunter") || s.traits.contains("cannibal") && s[.food] < 0.4
            guard isHungry else { continue }; noses[id] = p; r.afflict(id, "scenting", for: 18); n += 1 } }

    // MARK: Wounds
    private static let cutting: Set<Wound> = [.bullet, .bite, .claw, .blast, .crush], limbs: [Part] = [.leftArm, .rightArm, .leftLeg, .rightLeg]
    private func hurt(_ t: Tiding, _ r: Realm) { guard let id = t.who, let c = t.cause, Self.cutting.contains(c), t.amount >= 0.12, r.souls[id] != nil, let p = t.at ?? r.place(id) else { return }; let j = juice(id, r), much = min(1, t.amount * 1.5)
        spill(r, at: p, much, j); if j == .none { return }; if r.isAlive(id) { r.afflict(id, "bleeding", for: Double(8 + 60 * min(1, t.amount))); if t.amount > 0.2 { call(r, to: p, from: id) } }
        let need: Float = r.gore == .some ? 0.7 : 0.4; guard t.amount >= need, r.dice.roll() < 0.3 else { return }
        if !r.isAlive(id), r.dice.roll() < 0.4 { cut(id, c == .blast ? .waist : .head, by: t.other, r) } else if let part = r.dice.pick(Self.limbs.filter { r.souls[id]!.lost & $0.mark == 0 }) { cut(id, part, by: t.other, r) } }
    /// Record the loss now, even when the picture hides it or the hand immediately undoes it.
    func cut(_ id: BodyID, _ part: Part, by other: BodyID? = nil, _ r: Realm) { guard r.souls[id] != nil, r.souls[id]!.lost & part.mark == 0 else { return }
        r.heed(.being(id)); let velocity = SIMD3<Float>(r.dice.roll() - 0.5, r.dice.roll() - 0.5, 1.5)
        if r.gore != .off { r.people.sever(id, part, velocity: velocity) }



        r.souls[id]!.lost |= part.mark; r.souls[id]!.brass &= ~part.mark; limp(id, r); r.renew(id); r.tell(Tiding(.maimed, id, by: other, at: r.place(id), word: "\(part)")) }
    /// Grows it back, or puts brass in its place.
    func restore(_ id: BodyID, _ part: Part, brass: Bool, _ r: Realm) { guard r.souls[id] != nil else { return }; r.heed(.being(id)); r.people.restore(id, part); r.souls[id]!.lost &= ~part.mark; if brass { r.souls[id]!.brass |= part.mark } else { r.souls[id]!.brass &= ~part.mark }; limp(id, r) }
    /// What the missing and the brass parts come to.
    private func limp(_ id: BodyID, _ r: Realm) { guard let s = r.souls[id] else { return }; let arms = Part.leftArm.mark | Part.rightArm.mark, legs = Part.leftLeg.mark | Part.rightLeg.mark
        for (t, on) in [("onearm", s.lost & arms != 0), ("oneleg", s.lost & legs != 0), ("brassarm", s.brass & arms != 0), ("brassleg", s.brass & legs != 0)] where on != s.traits.contains(t) { if on { r.gain(id, t) } else { r.lose(id, t) } } }
    /// Once a second for each of the living.
    private static let limbTraits: Set<String> = ["onearm", "oneleg", "brassarm", "brassleg"]
    private func tend(_ id: BodyID, _ r: Realm) { guard let s = r.souls[id], let p = r.place(id) else { return }
        if s.lost != 0 || s.brass != 0 || !s.traits.isDisjoint(with: Self.limbTraits) { limp(id, r)
            if s.lost != 0, r.dice.roll() < 0.02 { if s.traits.contains("regenerates"), let part = Self.limbs.first(where: { s.lost & $0.mark != 0 }) { restore(id, part, brass: false, r); r.cheer(id, 0.3, "It grew back. Slightly pinker.") }
                else if let part = Self.limbs.first(where: { s.lost & $0.mark != 0 }), r.take(.brass, 2, from: s[.village]) { restore(id, part, brass: true, r); r.cheer(id, 0.3, "The new one ticks.") } } }
        if let i = s.lastTile, i == r.land.index(p) { track(id, i, s, r) }
        guard r.has(status: "bleeding", id) else { return }; spill(r, at: p, 0.07, juice(id, r)); if s.traits.contains("regenerates") { r.cure(id, "bleeding"); return }
        if s[.village] != 0, r.dice.roll() < 0.12, r.take(.cloth, 1, from: s[.village]) || r.take(.herbs, 1, from: s[.village]) { r.cure(id, "bleeding"); r.cheer(id, 0.03, "It is a neat bandage."); return }
        if r.dice.roll() < 0.15 { call(r, to: p, from: id) }; let much: Float = r.isBloodMoon ? 2.4 : 1.2, left = (r.people.being(id)?.health ?? 1) * r.stats(id)[.health]; if left < 40 { r.afflict(id, "pale", for: 40) }
        // Whoever struck the wound is told only when it kills: otherwise every drop would count as a new blow.
        let wound = r.lastBlow[id]
        r.harm(id, much, .drained, by: left <= much * 1.5 ? wound?.by : nil)
        if r.isAlive(id) { r.lastBlow[id] = wound } }

    // MARK: Remains
    private func fell(_ t: Tiding, _ r: Realm) { guard let id = t.who, !r.isAlive(id), let s = r.souls[id], let p = t.at ?? r.place(id), let b = r.build(id) else { return }
        if b.tags.meets([.spirit]) { r.erase(id); return }; let k = Lore.species[s.species]; var x = Remain(id: next, body: id, at: p, species: s.species, name: s.name, died: r.years, isPerson: b.tags.contains(.person) || k?.isSapient == true, cause: (t.cause ?? .age).rawValue, killer: t.other, village: s[.village], family: s[.family], isTainted: r.has(status: "infected", id) || r.has(status: "cursed", id) || r.has(status: "spored", id) || r.has(status: "sick", id), isMonster: b.tags.contains(.monster))
        if b.tags.meets([.machine, .mechanical, .plant, .stone, .undead]) { x.meat = 0 }; if s.traits.contains("vampirism") { x.isDust = true; x.meat = 0 }
        // The rider has the head, or has just ridden off with it. Its victims do not get up to look: one rider does not leave another behind.
        if let k = t.other, r.souls[k].map({ $0.species == "headlessRider" }) ?? (s.lost & Part.head.mark != 0) { x.isJudged = true }
        next += 1; remains.append(x); if juice(id, r) != .none, let c = t.cause, Self.cutting.contains(c) || c == .drained { spill(r, at: p, 0.5, juice(id, r)) }
        // In a crowded battle the oldest give way.
        if remains.count > 400, let i = remains.firstIndex(where: { !held($0) }) { crumble(i, r); remains.remove(at: i) }
        if x.isDust != true, let into = becomes(id, s, b, p, t.cause, t.other, r) { stirs.append(Stir(body: id, into: into, at: r.time + 2.5 + Double(r.dice.roll()) * 2)) } }
    /// What somebody carried decides what gets up.
    private func becomes(_ id: BodyID, _ s: Soul, _ b: Build, _ p: SIMD2<Float>, _ cause: Wound?, _ killer: BodyID?, _ r: Realm) -> String? { let k = Lore.species[s.species]; guard b.tags.contains(.living), !b.tags.contains(.undead) else { return nil }
        // Whoever comes back from old age as something new is the life part's.
        if cause == .age, k?.reborn != nil { return nil }
        guard r.isLaw("gore.risen"), !r.has(status: "blessed", id) else { return nil }
        if r.has(status: "spored", id), Lore.species["mycel"] != nil { for (o, _) in r.around(p, 3) where o != id && r.has(o, tag: .living) { r.afflict(o, "spored", for: 0); if r.dice.roll() < 0.34 { break } }
            // It takes a body to walk in, and ground a mushroom can stand on.
            if !b.tags.meets([.tiny, .insect]), r.land.index(p).map({ LifeDomain.isDank(r.land[$0]) }) == true { return "mycel" } }
        if r.has(status: "infected", id) { return k?.undead ?? "zombie" }
        if r.has(status: "cursed", id), b.tags.contains(.person) { return "skeleton" }
        if b.tags.contains(.person), r.has(status: "raging", id) { return "emberling" }
        if b.tags.contains(.person), let i = r.land.index(p), [.nightGarden, .carcosa].contains(r.land[i].biome) || r.land[i].magic > 100, r.dice.roll() < 0.5, room(r) { haunt(id, s, by: killer, at: p, r); return nil }
        // Died with the mourning unfinished. It goes on, louder.
        if b.tags.contains(.person), r.has(status: "mourning", id), Lore.species["banshee"] != nil, (census["banshee"] ?? 0) < max(1, persons / 60) { census["banshee", default: 0] += 1; haunt(id, s, by: killer, at: p, as: "banshee", r); r.record("\(r.say(id)) died before the mourning was over. At night somebody goes on with it.", 0xBFD8FF, at: p, in: .horrors, of: .being(id), as: .first("banshee")) }
        return nil }
    /// A ghost keeps the name, the job and the way home. The body stays where it is.
    private func haunt(_ id: BodyID, _ s: Soul, by killer: BodyID?, at p: SIMD2<Float>, as kind: String = "ghost", _ r: Realm) { if let g = r.create(kind, at: p, shape: { g in g.name = s.name; g.sex = s.sex; g.job = s.job; g.home = s.home; g.renown = s.renown; g.memories = s.memories; g.feelings = s.feelings }) { haunts[g] = Haunt(body: id, killer: killer) } }
    private func quiet(_ body: BodyID?) { guard let body, !haunts.isEmpty else { return }; for (g, h) in haunts where h.body == body { haunts[g]!.isBuried = true } }
    /// Once a month. In the ground and the killer gone: nothing to stay for. Without a grave, somebody who comes to listen will do.
    private func settle(_ r: Realm) { for g in haunts.keys.sorted() { guard r.isAlive(g), let s = r.souls[g], let p = r.place(g), var h = haunts[g] else { haunts[g] = nil; continue }; if let k = h.killer, !r.isAlive(k) { h.killer = nil; haunts[g] = h }; guard h.killer == nil else { continue }; let name = s.name.isEmpty ? "somebody" : s.name
            if h.isBuried { r.record("The ghost of \(name) looked over the arrangements, was satisfied and left.", 0xBFD8FF, at: p, in: .horrors, of: h.body.map { .being($0) }, as: .first("ghost.buried")) } else {
                guard !remains.contains(where: { $0.body == h.body }), let o = r.around(p, 4, most: 12).first(where: { $0.id != g && r.isAlive($0.id) && r.has($0.id, tag: .person) && (s.feelings[$0.id] ?? 0) > 0.3 })?.id else { continue }
                r.cheer(o, 0.2, "It said everything it had forgotten to say. It took a while."); r.record("\(r.say(o)) sat with the ghost of \(name) until everything had been said.", 0xBFD8FF, at: p, in: .horrors, of: .being(o), as: .first("ghost.heard")) }
            haunts[g] = nil; r.erase(g) } }
    /// Found long after: no flesh, but a name, and that is enough for a grave.
    func leave(_ x: HorrorDomain.Lost, _ r: Realm) { remains.append(Remain(id: next, body: nil, at: x.at, species: x.species, name: x.name, died: r.years - (r.time - x.since) / Realm.year, rot: 0.2, meat: 0, isPerson: true, cause: Wound.claw.rawValue, killer: x.by, village: x.village, family: x.family, isTainted: false, isMonster: false, born: x.born)); next += 1 }
    /// No more risen than the living can stand.
    private func room(_ r: Realm) -> Bool { ["zombie", "skeleton", "ghost", "mycel", "ghoul"].reduce(0) { $0 + (census[$1] ?? 0) } < 4 + persons / 5 }
    /// The dead gets up as something else, with its name and without its village.
    @discardableResult func raise(_ id: BodyID, into species: String, by other: BodyID? = nil, _ r: Realm) -> Bool { guard !r.held.contains(id), let kind = Lore.species[species], r.hasRoom(for: kind), let s = r.souls[id], !r.isAlive(id), let at = r.place(id) else { return false }
        r.souls[id]!.statuses = [:]; r.lastBlow[id] = nil; r.renew(id); r.mend(id, max(1, r.stats(id)[.health])); guard r.isAlive(id) else { return false }
        if s.species != species { r.turn(id, into: species, by: other); r.souls[id]!.was = nil }; r.souls[id]!.turnsBack = nil; r.souls[id]!.urge = ""; for k in [GroupKind.village, .kingdom, .army, .clan, .alliance] where s[k] != 0 { r.join(id, k, 0) }
        if HorrorDomain.lesser.contains(species) { r.part(HorrorDomain.self).rise(id, at, by: other, was: s, r) }
        r.souls[id]!.office = ""
        if Lore.find(.species, species)?.tags.contains(.undead) == true { for x in ["vampirism", "lycanthropy"] { r.lose(id, x) }; if !s.name.isEmpty { r.record("\(s.name) rose from the dead. New form: \(Words.species(species).lowercased()).", 0x9BD45A, at: at, in: .horrors, of: .being(id), as: HorrorDomain.lesser.contains(species) ? .first("rose." + species) : .world) } }
        stirs.removeAll { $0.body == id }; remains.removeAll { $0.body == id }; return true }
    func remap(_ old: BodyID, _ new: BodyID) {
        if let foot = soles.removeValue(forKey: old) { soles[new] = foot }
        if let h = haunts.removeValue(forKey: old) { haunts[new] = h }
        for (g, h) in haunts { if h.body == old { haunts[g]!.body = new }; if h.killer == old { haunts[g]!.killer = new } }
        for j in remains.indices { if remains[j].body == old { remains[j].body = new }; if remains[j].killer == old { remains[j].killer = new } }
        for j in stirs.indices where stirs[j].body == old { stirs[j].body = new }
        if let g = grave(of: old) { graves[g]!.of = new }
    }
    /// Gone but for the bones.
    private func crumble(_ k: Int, _ r: Realm) { let x = remains[k]; if let b = x.body, !r.isAlive(b), r.souls[b] != nil { r.erase(b) }; if let i = r.land.index(x.at), !r.land[i].isBuilt, !r.land[i].soil.isSea, r.land[i].cover == .none, [.none, .grass, .flower].contains(r.land[i].growth) { r.land.edit(i) { $0.growth = .bones; $0.stage = 0; $0.strain = $0.biome } } }
    /// Taken out of the world without leaving anything.
    func clear(_ n: Int, _ r: Realm) { guard let k = remains.firstIndex(where: { $0.id == n }), !held(remains[k]) else { return }; if let b = remains[k].body, !r.isAlive(b), r.souls[b] != nil { r.erase(b) }; remains.remove(at: k) }
    func nearest(_ p: SIMD2<Float>, within far: Float, _ ok: (Remain) -> Bool = { _ in true }) -> Remain? { var best = far, x: Remain?; for y in remains { let d = simd_distance(y.at, p); if d <= best, !held(y), ok(y) { best = d; x = y } }; return x }
    func lifted(_ body: BodyID, _ r: Realm) {
        guard let x = remains.first(where: { $0.body == body }) else { return }
        let stirring = stirs.first { $0.body == body }
        r.onUndo { [unowned self] _ in
            if let k = remains.firstIndex(where: { $0.id == x.id }) { remains[k] = x } else { remains.append(x) }
            if let stirring, !stirs.contains(where: { $0.body == body }) { stirs.append(stirring) }
        }
    }
    func landed(_ body: BodyID, at p: SIMD2<Float>, _ r: Realm) {
        guard let k = remains.firstIndex(where: { $0.body == body }), let i = r.land.index(p) else { return }
        remains[k].at = p
        let x = remains[k], t = r.land[i]
        if t.fire > 0 {
            r.land.edit(i) { $0.char = max($0.char, 160); $0.taint = 0 }
            clear(x.id, r); r.tell(Tiding(.burnt, body, at: p, word: "remains")); return
        }
        if !t.soil.isSea, !t.isBuilt, grave(near: p, within: 1.5, r) != nil {
            lay(x, at: p, by: nil, r); return
        }
        for (id, far) in r.around(p, 4) where r.isAlive(id) && !r.held.contains(id) {
            guard let s = r.souls[id] else { continue }
            if x.family != 0 && x.family == s[.family] || s.lover == body || s.friend == body {
                r.heed(.being(id)); r.afflict(id, "mourning", for: Realm.month * 2)
                r.cheer(id, -0.3, "I knew that face."); continue
            }
            if far <= 1.4, x.meat > 0, s[.food] < 0.55, r.diet(id).meets([.carrion, .meat]),
               !r.has(id, tag: .person) || r.has(id, tag: .undead) || s.traits.contains("cannibal") {
                r.heed(.being(id)); r.people.order(id, .feed(body)); r.souls[id]![.food] += x.meat
                r.tell(Tiding(.ate, id, by: body, at: p, word: "carrion")); devour(x.id, x.meat, r); return
            }
            if x.isPerson, r.has(id, tag: .person), !r.has(id, tag: .undead) {
                r.heed(.being(id)); r.cheer(id, -0.1, "A body fell from the sky.")
            }
        }
    }
    /// A mouthful, 0...1 of what is on it. False: nothing left but bones.
    /// Unlike devour, this answers whether the bite was possible, including the last bite.
    func eatBody(_ body: BodyID, _ much: Float, _ r: Realm) -> Bool {
        guard !r.isAlive(body), !r.held.contains(body), let x = remains.first(where: { $0.body == body }), x.meat > 0 else { return false }
        devour(x.id, much, r); return true
    }
    @discardableResult func devour(_ n: Int, _ much: Float, _ r: Realm) -> Bool { guard let k = remains.firstIndex(where: { $0.id == n }), !held(remains[k]) else { return false }; if let b = remains[k].body, r.isAlive(b) { return false }; remains[k].meat -= much; if remains[k].meat <= 0.01 { crumble(k, r); remains.remove(at: k); return false }; return true }

    private func rot(_ r: Realm) { let slot = Int(r.steps % 30); var gone: [Int] = []
        for k in stride(from: slot, to: remains.count, by: 30) where !held(remains[k]) { var x = remains[k]
            if let b = x.body { if r.isAlive(b) { gone.append(x.id); continue }; if let p = r.place(b) { x.at = p } else { x.body = nil; x.rot = 1 } }
            guard let i = r.land.index(x.at) else { crumble(k, r); gone.append(x.id); continue }; let t = r.land[i]
            if t.fire > 0 || t.cover == .solder {
                r.land.edit(i) { $0.blood = 0; $0.char = max($0.char, 160) }
                if let b = x.body { r.erase(b) }
                gone.append(x.id); continue
            }
            if x.isDust == true, r.years - x.died > 0.02 { r.land.edit(i) { $0.char = max($0.char, 90) }; if let b = x.body { r.erase(b) }; gone.append(x.id); continue }
            x.rot += (x.isPerson ? 1 / 75 : 1 / 50) * (t.frost > 60 || t.heat < -40 ? 0.1 : t.heat > 30 ? 2 : 1)
            if x.meat > 0, x.rot > 0.25, t.taint < 160 { r.land.edit(i) { $0.taint += 2 } }
            if x.rot > 0.15, r.dice.roll() < 0.12 { gather(x, r) }
            if x.rot > 0.4, x.meat > 0, r.dice.roll() < 0.1 { if r.dice.roll() < 0.3, (census["fly"] ?? 0) < 12, r.create("fly", at: x.at) != nil { census["fly", default: 0] += 1 }
                for (id, _) in r.around(x.at, 3, most: 6) where r.has(id, tag: .person) { r.cheer(id, -0.04, "Somebody should bury that."); if r.dice.roll() < 0.05 { r.afflict(id, "sick", for: 60) } } }
            // A wendigo is left lying until somebody has learnt better.
            if x.isPerson || x.species == "wendigo" && isKnown(x, r), digs.values.allSatisfy({ $0.remain != x.id }), x.rot > 0.06 { summon(x, r) }
            if x.rot > 0.35, !x.isJudged, r.isNight, x.isPerson, let b = x.body { x.isJudged = true; remains[k] = x; if let into = restless(x, t, r) { raise(b, into: into, r); break } }
            remains[k] = x; if x.rot >= 1 { crumble(k, r); gone.append(x.id) } }
        if !gone.isEmpty { remains.removeAll { gone.contains($0.id) } } }
    private func restless(_ x: Remain, _ t: Tile, _ r: Realm) -> String? { guard r.isLaw("gore.risen") else { return nil }; if let s = r.part(HorrorDomain.self).claims(x, r) { return s }; guard room(r), !x.isMonster else { return nil }
        let odds: Float = r.isBloodMoon ? 0.6 : t.biome == .nightGarden ? 0.8 : t.magic > 100 ? 0.4 : t.taint > 80 ? 0.25 : 0.08; return r.dice.roll() < odds ? (t.biome == .nightGarden ? "skeleton" : Lore.species[x.species]?.undead ?? "zombie") : nil }
    /// Ravens, rats and worse.
    private func gather(_ x: Remain, _ r: Realm) { guard x.meat > 0 else { return }; for (id, _) in r.around(x.at, 16) { guard r.isAlive(id), let s = r.souls[id], s[.food] < 0.75, r.diet(id).contains(.carrion), !r.has(status: "scenting", id) else { continue }; noses[id] = x.at; r.afflict(id, "scenting", for: 25); return } }

    // MARK: Burial
    /// The nearest who cared, or else the nearest of the village, takes a spade.
    private func summon(_ x: Remain, _ r: Realm) { var best: BodyID?, much: Float = 0
        for (id, far) in r.around(x.at, 20) { guard digs[id] == nil, r.isAlive(id), let s = r.souls[id], s.isGrown, let b = r.build(id), b.tags.contains(.person), !b.tags.meets([.undead, .monster]), !r.has(status: "onthehunt", id), !r.has(status: "held", id) else { continue }
            var n: Float = 0; if x.family != 0, s[.family] == x.family { n += 3 }; if x.village != 0, s[.village] == x.village { n += 1 } else if x.village == 0 { n += 0.5 }; if let b = x.body { if s.lover == b || s.friend == b { n += 3 }; n += max(0, s.feelings[b] ?? 0) }; if s.job == "priest" || s.office == "priest" { n += 2 }
            if x.isMonster || x.isTainted { n += s.traits.contains("hunter") ? 3 : 0.4 }
            guard n > 0 else { continue }; n -= far * 0.05; if best == nil || n > much { (best, much) = (id, n) } }
        if let id = best { digs[id] = Digging(remain: x.id, spot: nil); r.afflict(id, "gravebound", for: 45) } }
    private func isKnown(_ x: Remain, _ r: Realm) -> Bool { let night = r.part(HorrorDomain.self); return night.knows(r.owner(at: x.at), "night.fire", r) || x.killer.flatMap { r.souls[$0]?[.village] }.map { night.knows($0, "night.fire", r) } == true }
    func burn(_ x: Remain, by id: BodyID, _ r: Realm) { if let i = r.land.index(x.at), !r.land[i].soil.isSea { r.land.edit(i) { $0.char = 160; $0.heat = 60; $0.taint = 0; $0.fire = $0.isBuilt ? 0 : 60 } }; quiet(x.body); clear(x.id, r); r.tell(Tiding(.burnt, id, at: x.at, word: "remains")); r.cheer(id, -0.05, "Better ashes than visitors.") }
    /// Not everybody ought to have a grave.
    private func burns(_ x: Remain, _ r: Realm) -> Bool { x.isTainted || x.isMonster || x.body != nil && r.part(HorrorDomain.self).dread(of: x.village) >= 3 }
    private func bury(_ id: BodyID, _ r: Realm) -> Pursuit { guard r.has(status: "gravebound", id), var d = digs[id], let k = remains.firstIndex(where: { $0.id == d.remain }), let p = r.place(id) else { digs[id] = nil; r.cure(id, "gravebound"); return .failed }; let x = remains[k]; defer { if digs[id] != nil { digs[id] = d } }
        func ends() -> Pursuit { digs[id] = nil; r.cure(id, "gravebound"); return .done }
        if held(x) { return ends() }
        if let b = x.body, r.isAlive(b) { return ends() }; if !d.isCarried { let gap = simd_distance(p, x.at); guard gap < 28 else { return ends() }; if gap > 0.9 { r.people.order(id, .go(SIMD3(x.at, 0), run: false)); return .going }
            if burns(x, r) { r.people.order(id, .stay); d.work += 1; if d.work < 9 { return .going }; burn(x, by: id, r); return ends() }
            d.isCarried = true; d.spot = plot(for: x, r) }
        let spot = d.spot ?? x.at; if simd_distance(p, spot) > 0.9, d.work < 60 { d.work += 1; r.people.order(id, .go(SIMD3(spot, 0), run: false)); if let b = x.body, let z = r.people.being(id)?.place { r.people.place(b, at: z); remains[k].at = p }; return .going }
        r.people.order(id, .stay); d.work = max(60, d.work) + 1; if d.work < 72 { return .going }
        lay(x, at: d.isCarried && simd_distance(p, spot) <= 0.9 ? spot : p, by: id, r); return ends() }
    /// Beside the others of the village, in rows of six; the first one a little out of the way.
    private func plot(for x: Remain, _ r: Realm) -> SIMD2<Float>? { guard x.village != 0 else { return nil }; let mine = graves.keys.sorted().filter { graves[$0]!.village == x.village && r.structures[$0] != nil }; var from: SIMD2<Float>
        if let a = mine.first { from = r.structures[a]!.middle; let n = mine.count; from += SIMD2(Float(n % 6), Float(n / 6)) * SIMD2(1, 1.4) } else { let m = r.groups[x.village]?.middle ?? x.at, a = Float(Dice.hash(UInt64(x.village), 77) % 628) / 100; from = m + SIMD2(cos(a), sin(a)) * 7 }
        for ring in 0..<12 { let q = from + SIMD2(Float(ring % 4), Float(ring / 4)); if simd_distance(q, x.at) < 24, let i = r.land.index(q), !r.land[i].isBuilt, !r.land[i].soil.isSea, !r.land[i].isBarred, r.land[i].cover == .none, r.land[i].growth != .wheat { return q } }; return nil }
    /// Into the ground here, or into the nearest that can be dug. Without any, the body stays where it is.
    @discardableResult private func lay(_ x: Remain, at spot: SIMD2<Float>, by id: BodyID?, _ r: Realm) -> Bool { if held(x) { return false }; if let b = x.body, r.isAlive(b) { return false }; guard let here = r.land.index(spot) else { return false }; func canDig(_ i: Int) -> Bool { !r.land[i].isBuilt && !r.land[i].soil.isSea && r.land[i].growth != .wheat }
        var i = here, p = spot; if !canDig(here) { guard let other = r.land.under(spot, Brush(radius: 3)).filter(canDig).min(by: { (simd_distance(r.land.middle($0), spot), $0) < (simd_distance(r.land.middle($1), spot), $1) }) else { return false }; i = other; p = r.land.middle(other) }
        let s = x.body.flatMap { r.souls[$0] }, look = x.body.flatMap { r.people.being($0)?.look }; quiet(x.body); clear(x.id, r)
        let n = r.ref(); r.onUndo { [unowned self] _ in graves[n] = nil }; var g = Structure(id: n, kind: "grave", low: p - SIMD2(0.35, 0.25), high: p + SIMD2(0.35, 0.25)); g.group = x.village; g.name = x.name.isEmpty ? "A small grave" : "Here lies \(x.name)"; r.structures[n] = g; graves[n] = Grave(name: x.name, species: x.species, born: s?.born ?? x.born ?? x.died, died: x.died, cause: x.cause, family: x.family, village: x.village, sealed: s.flatMap { r.part(HorrorDomain.self).sealed($0, at: i, r) }, of: x.body, soul: s.flatMap(Self.kept), look: look)
        r.land.edit(i) { $0.taint = 0; $0.growth = .flower; $0.stage = 0; $0.strain = $0.biome }; r.tell(Tiding(.buried, x.body, by: id, at: p, word: x.name, subject: .structure(n)))
        if let id { r.cheer(id, 0.05, "It is a good spot, with a view.") }; if x.family != 0 { for k in r.members[x.family] ?? [] { r.cheer(k, 0.1, "At least there is a grave.") } }
        if graves.count > 300, let old = graves.keys.min() { fill(old, r) }; return true }
    /// What the ground keeps of a person for a year: the person, without its pockets, its office and its bed.
    private static func kept(_ s: Soul) -> Soul? {
        guard Lore.find(.species, s.species)?.tags.contains(.person) == true else { return nil }; var s = s
        (s.items, s.statuses, s.rests, s.nearly, s.urge, s.task, s.office) = ([:], [:], [:], [], "", "", ""); (s.home, s.lastTile, s.turnsBack, s.lost) = (0, nil, nil, 0)
        s.groups[GroupKind.army.rawValue] = 0; return s
    }
    func grave(of id: BodyID) -> Ref? { graves.first { $0.value.of == id }?.key }
    /// The graves under a stroke that still hold somebody who could get up.
    func fresh(_ s: Stroke, _ r: Realm) -> [Ref] {
        graves.keys.sorted().filter { g in graves[g]?.soul != nil && (s.hit == .structure(g) || s.chosen.isEmpty && r.structures[g].map { under($0.middle, s) } == true) }
    }
    /// They get up as who they were, to the people and the place they had.
    func exhume(_ s: Stroke, _ r: Realm) -> [BodyID] {
        var back: [BodyID] = []
        for g in fresh(s, r) {
            guard let x = graves[g], var soul = x.soul, let p = r.structures[g]?.middle else { continue }
            for k in GroupKind.allCases where soul[k] != 0 && (r.groups[soul[k]].map { $0.ended != nil } ?? true) { soul.groups[k.rawValue] = 0 }
            // Nobody waits for ever: whoever found somebody else stays with them.
            if let l = soul.lover, !r.isAlive(l) || r.souls[l]?.lover != nil { soul.lover = nil }
            if let f = soul.friend, !r.isAlive(f) || r.souls[f]?.friend != nil { soul.friend = nil }
            // Its parents come after it: nobody is born here.
            guard let id = r.create(soul.species, at: p, shape: { $0 = soul; $0.mother = nil; $0.father = nil }) else { continue }
            r.souls[id]!.mother = soul.mother; r.souls[id]!.father = soul.father
            if let look = x.look, let kind = r.people.being(id)?.kind { r.people.turn(id, into: kind, look: look) }
            if let old = x.of { r.rename(old, id) }
            if let l = soul.lover { r.heed(.being(l)); r.souls[l]!.lover = id }; if let f = soul.friend { r.heed(.being(f)); r.souls[f]!.friend = id }
            fill(g, r); r.renew(id); let hand = r.part(HandDomain.self); hand.returned(g, as: id, r); hand.welcome(id, r); back.append(id)
        }
        return back
    }
    private func fill(_ g: Ref, _ r: Realm) { r.heed(.structure(g)); if let original = graves.removeValue(forKey: g) { r.onUndo { [unowned self] _ in graves[g] = original } }; if let x = r.structures.removeValue(forKey: g), x.picture != 0 { r.news.scene.append(.remove(x.picture)) } }
    func grave(near p: SIMD2<Float>, within far: Float, _ r: Realm) -> Ref? { graves.keys.compactMap { g in r.structures[g].map { (g, simd_distance($0.middle, p)) } }.filter { $0.1 <= far }.min { ($0.1, $0.0) < ($1.1, $1.0) }?.0 }
    /// Somebody digs where nobody should. What it finds, it keeps.
    @discardableResult func rob(_ g: Ref, by id: BodyID?, _ r: Realm) -> Grave? { guard let x = graves[g], let s = r.structures[g] else { return nil }; fill(g, r); if let i = r.land.index(s.middle) { r.land.edit(i) { $0.growth = .none; $0.taint = UInt8(min(255, Int($0.taint) + 60)) } }
        r.tell(Tiding(.ruined, id, at: s.middle, word: "grave", subject: .structure(g))); for k in r.members[x.family] ?? [] where x.family != 0 { r.cheer(k, -0.2, "Somebody opened \(x.name.isEmpty ? "the" : x.name + "'s") grave.") }; return x }

    // MARK: Following a smell
    private func follow(_ id: BodyID, _ r: Realm) -> Pursuit { guard let p = r.place(id), let s = r.souls[id], let to = noses[id], let k = Lore.species[s.species] else { return .failed }; let n = bites[id] ?? 0
        func ends(_ x: Pursuit) -> Pursuit { noses[id] = nil; bites[id] = nil; r.cure(id, "scenting"); return x }
        let isEater = r.diet(id).meets([.meat, .carrion]) || s.traits.contains("cannibal"); bites[id] = n + 1; if n > 60 { return ends(.failed) }
        if isEater, let x = nearest(p, within: 2.5, { $0.meat > 0 && (k.isSapient == false || s.traits.contains("cannibal")) }) { if simd_distance(x.at, p) > 0.8 { r.people.order(id, .go(SIMD3(x.at, 0), run: false)); return .going }
            if let b = x.body { r.people.order(id, .feed(b)) }; guard n % 3 == 0 else { return .going }; r.souls[id]![.food] += 0.3; r.afflict(id, "bloodied", for: 20); r.tell(Tiding(.ate, id, by: x.body, at: p, word: "carrion")); if !devour(x.id, 0.25, r) || r.souls[id]![.food] >= 1 { return ends(.done) }; return .going }
        // A hunter follows blood to find who else followed it. Neighbours with a cut are not on the menu.
        if s.traits.contains("hunter"), k.isSapient, let v = r.around(p, 7, most: 16).first(where: { $0.id != id && r.isAlive($0.id) && r.has(status: "bleeding", $0.id) && r.part(HorrorDomain.self).isWanted($0.id, r) && r.regard(id, $0.id) <= 0.5 }) {
            r.people.order(id, .attack(v.id)); if v.far < 1.3, n % 3 == 0 { r.harm(v.id, r.stats(id)[.damage] * 0.7, .claw, by: id) }; return .going }
        if isEater && (!k.isSapient || s.traits.contains("cannibal")) || s[.blood] < 0.8, let rank = Optional(k.rank), let v = r.around(p, 7, most: 16).first(where: { $0.id != id && r.isAlive($0.id) && r.has(status: "bleeding", $0.id) && r.souls[$0.id]!.species != s.species && (Lore.species[r.souls[$0.id]!.species]?.rank ?? 99) <= rank }) {
            r.people.order(id, .attack(v.id)); if v.far < 1, n % 3 == 0 { r.harm(v.id, r.stats(id)[.damage] * 0.7, .bite, by: id) }; return .going }
        guard let i = r.land.index(to), r.land[i].blood > 0 else { return ends(.done) }
        if simd_distance(p, to) > 1.2 { r.people.order(id, .go(SIMD3(to, 0), run: true)); return .going }
        if let next = trail(r, from: p) { noses[id] = next; return .going }
        if s.traits.contains("hunter") { r.part(HorrorDomain.self).snare(at: p, by: id, r) }; return ends(.done) }
    public func pursue(_ urge: UrgeID, _ id: BodyID, _ r: Realm) -> Pursuit { switch urge { case "gore.bury": bury(id, r); case "gore.follow": follow(id, r); default: .failed } }

    // MARK: A step
    public func step(_ r: Realm) {
        for t in r.tidings { switch t.event { case .born: if countedAt != r.steps, let id = t.who, let k = r.souls[id]?.species { census[k, default: 0] += 1; if Lore.species[k]?.isSapient == true { persons += 1 } }
            case .hurt, .bitten: hurt(t, r); case .died: fell(t, r)
            case .ate where t.amount > 0 && (t.word == "meat" || t.word == "fish" || t.word == "raw"): if let prey = t.other { _ = eatBody(prey, t.amount, r) }
            case .healed: if let id = t.who, r.isAlive(id), !remains.isEmpty, remains.contains(where: { $0.body == id }) { remains.removeAll { $0.body == id }; stirs.removeAll { $0.body == id } }
            case .maimed: if let id = t.who, let s = r.souls[id], s.lost != 0, let p = t.at { r.souls[id]!.brass &= ~s.lost; limp(id, r); spill(r, at: p, 0.6, juice(id, r)); if r.isAlive(id), juice(id, r) != .none { r.afflict(id, "bleeding", for: 35); r.cheer(id, -0.4, "I am sure I had two of those.") } }
            case .month: count(r); settle(r); for g in graves.keys where graves[g]!.soul != nil && r.years - graves[g]!.died > 1 { graves[g]!.soul = nil; graves[g]!.of = nil }; for (id, _) in digs where r.souls[id] == nil || !r.has(status: "gravebound", id) { digs[id] = nil }; for id in noses.keys where r.souls[id] == nil { noses[id] = nil; bites[id] = nil }; for g in graves.keys.sorted() where (r.structures[g]?.health ?? 0) <= 0 { fill(g, r) }
                for id in soles.keys where !r.isAlive(id) || !r.has(status: "bloodied", id) { soles[id] = nil }
            case .ruled where t.word.hasPrefix("gore."): rule(t.word, r)
            case .struck: if let p = t.at, r.gore != .off, let x = nearest(p, within: 2), let b = x.body { r.people.launch(b, [0, 0, 3]) }
            default: break } }
        if shown != r.gore { display(r) }
        for i in stirs.indices where r.held.contains(stirs[i].body) { stirs[i].at += 1.0 / 30 }
        for s in stirs where s.at <= r.time && remains.contains(where: { $0.body == s.body && ($0.meat > 0.25 || s.into != "zombie" && s.into != "glitched") }) { raise(s.body, into: s.into, r) }
        stirs.removeAll { $0.at <= r.time && !r.held.contains($0.body) }
        for id in r.rota[Int(r.steps % 30)] where r.isAlive(id) { tend(id, r) }; soak(r); rot(r) }
    /// One of three, always.
    private func rule(_ id: String, _ r: Realm) { let three = ["gore.off", "gore.some", "gore.full"]; guard three.contains(id) else { return }; if r.isLaw(id) { for x in three where x != id { r.setLaw(x, false) } } else if !three.contains(where: r.isLaw) { r.setLaw(id == "gore.full" ? "gore.off" : "gore.full", true) } }
    private func display(_ r: Realm) {
        let now = r.gore; r.people.setGore(UInt8(now.rawValue)); guard now != shown else { return }
        for id in r.souls.keys.sorted() { guard let s = r.souls[id], s.lost != 0 || s.statuses["bloodied"] != nil || s.statuses["bleeding"] != nil else { continue }; for p in Part.allCases where s.lost & p.mark != 0 { if now == .off { r.people.restore(id, p) } else if shown == .off { r.people.sever(id, p, velocity: .zero) } }; r.renew(id) }; shown = now }

    // MARK: The god's hand
    private func note(_ s: Stroke, _ r: Realm) {
        guard ["gore.bury", "gore.raise", "gore.open", "gore.mend"].contains(s.power) else { return }
        let lying = remains.filter { under($0.at, s) || $0.body.map(s.beings.contains) == true }
        for x in lying { if let b = x.body { r.heed(.being(b)) } }
        r.onUndo { [unowned self] _ in for x in lying { remains.removeAll { $0.id == x.id }; remains.append(x) } } }
    public func wield(_ s: Stroke, _ r: Realm) -> String? { note(s, r); switch s.power {
        case "gore.blood": for i in r.land.under(s.at, s.brush, salt: s.salt) { pour(r, i, 0.6, .red) }; if s.isFirst { call(r, to: s.at) }; return nil
        case "gore.wash": for i in r.land.under(s.at, s.brush, salt: s.salt) { remember(i, r); r.land.edit(i) { $0.blood = 0; $0.taint = 0 } }; for (id, _) in r.around(s.at, Float(s.brush.radius) + 0.5) { r.cure(id, "bloodied") }; return nil
        case "gore.limb": var n = 0; for id in s.beings { if let part = r.dice.pick(Self.limbs.filter { (r.souls[id]?.lost ?? 0) & $0.mark == 0 }) { cut(id, part, r); n += 1 } }; return s.beings.isEmpty ? nil : n == 0 ? "There is nothing left to loosen." : nil
        case "gore.brass": for id in s.beings { for p in Self.limbs where (r.souls[id]?.lost ?? 0) & p.mark != 0 { restore(id, p, brass: true, r) }; touch(id, r) }; return nil
        case "gore.mend": for id in s.beings { for p in Self.limbs { restore(id, p, brass: false, r) }; for x in ["bleeding", "pale", "bloodied"] { r.cure(id, x) }; r.mend(id, r.stats(id)[.health]); touch(id, r) }; return nil
        case "gore.leftArm", "gore.rightArm", "gore.leftLeg", "gore.rightLeg": guard let part = Self.limbs.first(where: { "gore.\($0)" == s.power }), let want = s.value?.text ?? s.value?.list?.first else { return nil }; for id in s.beings { if want == "gone" { cut(id, part, r) } else { restore(id, part, brass: want == "brass", r) }; touch(id, r) }; return nil
        case "gore.bury", "gore.raise":
            let individual = s.isFirst && s.isLast && !s.chosen.isEmpty
            var n = 0
            for x in remains where individual ? x.body.map(s.chosen.contains) == true : under(x.at, s) {
                if s.power == "gore.bury" { if lay(x, at: x.at, by: nil, r) { n += 1 } }
                else if let b = x.body, raise(b, into: Lore.species[x.species]?.undead ?? "zombie", r) || raise(b, into: "ghoul", r) { n += 1 }
            }
            if s.power == "gore.bury" || individual { return n == 0 && s.isFirst ? "Nobody here is dead enough." : nil }
            for g in graves.keys.sorted() where r.structures[g].map({ under($0.middle, s) }) == true { let x = graves[g]!; guard let p = r.structures[g]?.middle else { continue }; rob(g, by: nil, r); if r.create("skeleton", at: p, shape: { $0.name = x.name }) != nil || r.create("ghoul", at: p, shape: { $0.name = x.name }) != nil { n += 1 } }; return n == 0 && s.isFirst ? "Nobody here is dead." : nil
        case "gore.open": if case let .structure(g)? = s.hit, let x = rob(g, by: nil, r) { return x.name.isEmpty ? "Bones." : "\(x.name) had hoped for some quiet." }; return nil
        default: return nil } }
    private func under(_ p: SIMD2<Float>, _ s: Stroke) -> Bool { simd_distance(p, s.at) <= Float(s.brush.radius) + 0.7 }
    private func touch(_ id: BodyID, _ r: Realm) { r.souls[id]?.isTouched = true }

    // MARK: Showing
    public func dress(_ id: BodyID, _ t: inout Tuning, _ r: Realm) { if r.gore != .off, r.has(status: "bloodied", id) || r.has(status: "bleeding", id), Self.juice(id, r.builds[id]?.tags ?? [], r) == .red { t.tint = 0xA3161C; t.tinted = max(t.tinted, r.gore == .full ? 0.3 : 0.15) } }
    static func word(_ c: UInt8) -> String { switch Wound(rawValue: c) { case .bullet: "of a bullet"; case .bite: "of teeth"; case .claw: "of claws"; case .blast: "in a blast"; case .crush: "under something heavy"; case .burn: "in a fire"; case .frost: "of cold"; case .etch: "in etchant"; case .shock: "of current"; case .sickness: "of an illness"; case .drowning: "in the water"; case .hunger: "of hunger"; case .drained: "of loss of blood"; case .curse: "of a curse"; case .hand: "by a hand from the sky"; case .age, nil: "of old age" } }
    public func describe(_ s: Subject, _ r: Realm) -> [Page.Section] { switch s {
        case let .being(id): guard let x = r.souls[id] else { return [] }; var out: [Page.Line] = []
            if let d = remains.first(where: { $0.body == id }) { out.append(Page.Line("Dead", Self.word(d.cause), link: d.killer.map { .being($0) })); out.append(Page.Line("How far gone", bar: d.rot, colour: 0x7A8A3A)) }
            for p in Self.limbs { let now = x.brass & p.mark != 0 ? "brass" : x.lost & p.mark != 0 ? "gone" : "own"; out.append(Page.Line(["leftArm": "Left arm", "rightArm": "Right arm", "leftLeg": "Left leg", "rightLeg": "Right leg"]["\(p)"]!, power: "gore.\(p)", control: .choice([("own", "Its own"), ("gone", "Gone"), ("brass", "Brass")], now: [now], many: false))) }
            if x.lost != 0 || r.has(status: "bleeding", id) || r.has(status: "pale", id) { out.append(Page.Line("Patch up", power: "gore.mend", control: .button)) }; return [Page.Section("Body parts", tab: "Body", out)]
        case let .structure(g): guard let x = graves[g] else { return [] }; return [Page.Section("Grave", [Page.Line("Who", x.name.isEmpty ? "Nobody knows" : x.name), Page.Line("Was", Lore.find(.species, x.species)?.name ?? x.species), Page.Line("Lived", "\(max(0, Int(x.died - x.born))) years"), Page.Line("Died", "in year \(Int(x.died)), " + Self.word(x.cause)), Page.Line("Open it", power: "gore.open", control: .button)])]
        case let .tile(i): guard r.land.tiles.indices.contains(i), r.land[i].blood > 0 else { return [] }; return [Page.Section("Traces", [Page.Line("Blood", bar: smell(i), colour: colour(at: i))])]
        case .world: return [Page.Section("The dead", [Page.Line("Lying about", "\(remains.count)"), Page.Line("In graves", "\(graves.count)")])]
        default: return [] } }
    /// What has lain too long can be seen from afar.
    public func plumes(_ r: Realm) -> (plumes: [Plume], lights: [Light]) { (remains.filter { $0.rot > 0.4 && $0.meat > 0.2 }.prefix(12).map { x in var p = Plume(id: 0x60_0000 + UInt64(x.id), kind: .dust, base: SIMD3(x.at, 0.2), reach: [0, 0, 0.7], radius: [0.15, 0.3], strength: 0.25, rate: 0.8); p.color = 0x3A3A22; return p }, []) }

    // MARK: Keeping
    public func save(_ r: Realm) throws -> Data { try PropertyListEncoder.binary.encode(Kept(stains: stains, soles: soles, scent: nil, juice: nil, remains: remains, graves: graves, stirs: stirs, next: next, digs: digs, noses: noses, bites: bites, shown: shown.rawValue, haunts: haunts)) }
    public func load(_ d: Data, _ r: Realm) throws { let k = try PropertyListDecoder().decode(Kept.self, from: d); func now(_ x: BodyID?) -> BodyID? { x.flatMap { r.reborn[$0] } }
        world = r
        (graves, next) = (k.graves, k.next)
        for g in graves.keys { graves[g]!.of = nil; guard var s = graves[g]!.soul else { continue }
            (s.mother, s.father, s.lover, s.friend, s.owner) = (now(s.mother), now(s.father), now(s.lover), now(s.friend), nil)
            s.feelings = Dictionary(uniqueKeysWithValues: s.feelings.compactMap { k, v in now(k).map { ($0, v) } }); s.bruises = nil
            for i in s.memories.indices { s.memories[i].other = now(s.memories[i].other) }; s.remapCivic(now); graves[g]!.soul = s }
        remains = k.remains.map { var x = $0; (x.body, x.killer) = (now(x.body), now(x.killer)); return x }; stirs = k.stirs.compactMap { x in now(x.body).map { Stir(body: $0, into: x.into, at: x.at) } }; digs = [:]; noses = [:]; bites = [:]; haunts = [:]; for (old, h) in k.haunts ?? [:] { if let g = now(old) { haunts[g] = Haunt(body: now(h.body), killer: now(h.killer), isBuried: h.isBuried) } }
        for (old, value) in k.digs ?? [:] { if let id = now(old) { digs[id] = value } }; for (old, value) in k.noses ?? [:] { if let id = now(old) { noses[id] = value; bites[id] = k.bites?[old] } }
        countedAt = nil; count(r)
        shown = k.shown.flatMap(Gore.init(rawValue:)) ?? r.gore
        indexTraces(r, kept: k)
        for (old, foot) in k.soles ?? [:] { if let id = now(old) { soles[id] = foot } }
        r.people.setGore(UInt8(r.gore.rawValue)) }
}
