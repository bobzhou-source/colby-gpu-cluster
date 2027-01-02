import Foundation
import simd
import VoxelEngine
import WorldSim

/// Animals, monsters, giants and oddities: what they eat, whom they fear, how they keep together, and what becomes of them.
/// Tables: `LifeAnimals`, `LifePeoples`, `LifeMonsters`, `LifeOddities`, `LifeGiantsBook`. Hunger, sleep, birth and age are `BodyDomain`'s; the turned dead are `HorrorDomain`'s.
public final class LifeDomain: Domain {
    public static let name = "life"
    public static let species: [Species] = Creature.all.map(\.s)
    public static let entries: [Entry] = Creature.all.map(\.e) + oddLore
    /// What somebody is about, for as long as one urge lasts.
    struct Aim { var urge: UrgeID, until: Double, who: BodyID? = nil, at = SIMD2<Float>.zero, tile = -1, phase = 0, next = 0.0, near = Float.infinity }
    var aims: [BodyID: Aim] = [:], grudges: [BodyID: (who: BodyID, until: Double)] = [:], frights: [BodyID: SIMD2<Float>] = [:], lures: [BodyID: SIMD2<Float>] = [:], ready: [BodyID: Double] = [:]
    /// On which side somebody is going round a pond.
    private var banks: [BodyID: (side: Float, until: Double)] = [:]
    /// How many there are of each kind, and how many of each are something else for a while: their place is kept.
    var census: [String: Int] = [:], away: [String: Int] = [:], grounds: [Biome: [Int]] = [:], buried: Set<BodyID> = [], nectar: [Int: Int] = [:]
    var beasts: [BodyID: Beast] = [:], walks: [BodyID: Walk] = [:], glows: [(Plume, Double)] = [], month = 0
    /// Kinds with a pair left that can still have young; where the last few of a kind are; kinds that once did well here, and when the last of one died.
    var paired: Set<String> = [], few: [String: [BodyID]] = [:], thrived: Set<String> = [], lost: [String: Double] = [:]
    /// Kinds that are gone and not missed yet, and what will be said when they are.
    var quiet: [String: Quiet] = [:]
    struct Quiet: Codable { var text: String, at: SIMD2<Float>? }
    /// Each person's own animals and each village's herd, counted with the census.
    var pets: [BodyID: [BodyID]] = [:], flocks: [Ref: [BodyID]] = [:]
    /// Who is bringing an animal home that does not know the way yet.
    var led: [BodyID: Led] = [:]
    /// Who lies waiting for somebody that will not come back.
    var waits: [BodyID: Wait] = [:]
    public init() {}

    public func begin(_ r: Realm) { month = Int(r.time / Realm.month); survey(r); count(r); if r.plan.shape != .blank, r.souls.values.allSatisfy({ Lore.species[$0.species]?.isSapient == true }) { populate(r, r.plan.amounts["wildlife"] ?? 0.5) }; pairs(r) }
    public func step(_ r: Realm) {
        for t in r.tidings { hear(t, r); belongings(t, r) }
        if r.steps % 30 == 0 { count(r) }; if r.steps % 900 == 7 { survey(r); tidy(r) }
        let slot = Int(r.steps % 30), half = r.steps / 30 % 2; for id in r.rota[slot] where UInt64(id.index / 30) % 2 == half { feel(id, r) }
        if r.steps % 6 == 0 { walk(r) }; command(r); if r.steps % 5 == 0 { stir(r) }; advanceGiants(r); landmarks(r); reefs(r)
        let m = Int(r.time / Realm.month); if m != month { month = m; pairs(r); missed(r); arrivals(r); omens(r); belongingsByMonth(r) }
        if !glows.isEmpty { glows.removeAll { $0.1 < r.time } } }

    // MARK: Small questions

    func creature(_ id: BodyID, _ r: Realm) -> Creature? { r.souls[id].flatMap { Creature.of[$0.species] } }
    /// Its make may have got used to another food.
    func diet(_ id: BodyID, _ r: Realm) -> Diet { guard let s = r.souls[id] else { return [] }; return r.groups[s[.make]]?.make?.diet ?? Lore.species[s.species]?.diet ?? [] }
    func isWet(_ t: Tile) -> Bool { Self.isWet(t) }
    static func isWet(_ t: Tile) -> Bool { t.soil.isSea || t.water > 90 }
    func isBeast(_ s: Soul) -> Bool { Lore.species[s.species]?.isSapient != true && !s.traits.contains("awake") }
    /// Where this kind can be near `p`, nil: it cannot.
    func spot(_ p: SIMD2<Float>, _ id: BodyID, _ r: Realm) -> SIMD3<Float>? { guard let i = r.land.index(p), let k = creature(id, r)?.s.habitat else { return nil }; let t = r.land[i], z = r.people.being(id)?.place.z ?? 0
        switch k { case .water: return isWet(t) ? SIMD3(p, z) : nil; case .land: return isWet(t) || t.isBarred ? nil : r.people.footing(near: p); case .both: return isWet(t) ? SIMD3(p, z) : t.isBarred ? nil : r.people.footing(near: p); case .air: return r.people.footing(near: p) ?? SIMD3(p, z) } }
    /// Whether the straight way stays out of water deeper than `wades`. Whoever stands in it may get out, but not back in.
    func isDry(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ wades: Float, _ r: Realm) -> Bool { let n = Int(simd_distance(a, b) * 2) + 1, w = r.land.width; var isOut = false, last = -1
        for k in 0...n { guard let i = r.land.index(a + (b - a) * (Float(k) / Float(n))) else { return false }; if i == last { continue }
            // From one tile to the next but one across a corner: the line clips one of the two between them.
            if isOut, i % w != last % w, i / w != last / w, r.land[i / w * w + last % w][.water] > wades || r.land[last / w * w + i % w][.water] > wades { return false }
            last = i; if r.land[i][.water] <= wades { isOut = true } else if isOut { return false } }; return isOut }
    /// Where to head for to get to `p`. Whoever water hurts does not cross it, on foot or on the wing: it goes a few steps along the bank instead. Nil: water all round.
    private func way(_ id: BodyID, _ p: SIMD2<Float>, _ r: Realm) -> SIMD2<Float>? { guard let wades = creature(id, r)?.wades, wades < 1, let from = r.place(id), !isDry(from, p, wades, r) else { return p }
        let d = p - from, far = simd_length(d); guard far > 0.1 else { return nil }; let step = d * (min(6, far) / far)
        func bank(_ turn: Float) -> SIMD2<Float>? { let c = cos(turn), s = sin(turn), q = from + SIMD2(step.x * c - step.y * s, step.x * s + step.y * c); guard isDry(from, q, wades, r), spot(q, id, r) != nil else { return nil }; banks[id] = (turn < 0 ? -1 : 1, r.time + 6); return q }
        // Whoever has begun to go round on one side stays on it. Choosing anew at every step sends it up and down the same bank.
        if let b = banks[id], b.until > r.time { for side in [b.side, -b.side] { for turn: Float in [0.5, 1, 1.5, 2, 2.5] { if let q = bank(turn * side) { return q } } }; return nil }
        for turn: Float in [0.5, 1, 1.5, 2, 2.5] { if let q = bank(turn) ?? bank(-turn) { return q } }; return nil }
    @discardableResult func go(_ id: BodyID, _ p: SIMD2<Float>, run: Bool = false, _ r: Realm) -> Bool { guard !r.driven.contains(id), !(r.held.contains(id) || r.has(status: "ordered", id) || r.has(status: "follower", id)), let to = way(id, p, r), let q = spot(to, id, r) else { return false }; if !buried.isEmpty, buried.contains(id) { surface(id, r) }; r.people.order(id, .go(q, run: run)); return true }
    func far(_ id: BodyID, _ p: SIMD2<Float>, _ r: Realm) -> Float { r.place(id).map { simd_distance($0, p) } ?? .infinity }
    func about(_ p: SIMD2<Float>, _ d: Float, _ r: Realm) -> SIMD2<Float> { p + SIMD2(r.dice.roll() - 0.5, r.dice.roll() - 0.5) * 2 * d }
    /// The best of the tiles nearby by `worth`, its own first. Looks at a few, not at all. With `feet`: none that hurts them, and a tiring one only for want of better.
    func tile(near p: SIMD2<Float>, _ reach: Float, _ r: Realm, tries: Int = 14, beyond: Float = 0, feet: Feet? = nil, worth: (Tile) -> Float) -> Int? { var best: Int?, most: Float = 0
        for n in 0...tries { let q = n == 0 ? p : about(p, n < tries / 2 ? reach / 3 : reach, r); guard let i = r.land.index(q), beyond == 0 || simd_distance(r.land.middle(i), p) > beyond else { continue }; var w = worth(r.land[i]) * (1.4 - simd_distance(q, p) / (reach * 2)); if let feet, w > 0 { let ill = Self.ill(r.land[i], feet); w *= ill < Self.unbearable ? 1 - ill : 0 }; if w > most { most = w; best = i } }; return best }
    /// Nearest somebody who pleases, asleep or not.
    func nearest(_ id: BodyID, _ reach: Float, _ r: Realm, _ fits: (BodyID, Soul) -> Bool) -> BodyID? { guard let p = r.place(id) else { return nil }; var out: BodyID?, best = reach
        r.people.near(p, reach) { b in let d = simd_distance(SIMD2(b.place.x, b.place.y), p); if d < best, b.id != id, !b.isDead, let s = r.souls[b.id], fits(b.id, s) { best = d; out = b.id }; return true }; return out }
    /// What somebody is after, kept until its time is up. Time is for those who are stuck: whoever still gets nearer, on however short legs, is not.
    func aim(_ id: BodyID, _ urge: UrgeID, _ r: Realm, _ make: () -> Aim?) -> Aim? { if var a = aims[id], a.urge == urge { if a.who == nil, a.at != .zero, case let d = far(id, a.at, r), d < a.near - 0.05 { a.near = d; a.until = max(a.until, r.time + 3); aims[id] = a }; if r.time < a.until { return a }; aims[id] = nil; return nil }; aims[id] = make(); return aims[id] }
    func finish(_ id: BodyID, _ how: Pursuit = .done) -> Pursuit { aims[id] = nil; return how }
    /// Old quarrels and friendships by name, on top of what the shared words say.
    func liking(_ a: BodyID, _ b: BodyID, _ r: Realm) -> Float { guard let x = r.souls[a], let y = r.souls[b], let c = Creature.of[x.species] else { return 0 }; var n = r.regard(a, b); if x.species == y.species { n = max(n, 0.2) }; if c.friends.contains(y.species) { n += 0.6 }; if c.foes.contains(y.species) { n -= 0.7 }; return n }
    func count(_ r: Realm) { census.removeAll(keepingCapacity: true); away.removeAll(keepingCapacity: true); pets.removeAll(keepingCapacity: true); flocks.removeAll(keepingCapacity: true)
        for (id, s) in r.souls where !r.dead.contains(id) { census[s.species, default: 0] += 1; if s.turnsBack != nil, let was = s.was { away[was, default: 0] += 1 }; enrol(id, s, r); if let o = s.owner { pets[o, default: []].append(id) }; if let v = s.keeper { flocks[v, default: []].append(id) } }
        for o in pets.keys { pets[o]!.sort() }; for v in flocks.keys { flocks[v]!.sort() } }
    /// Where each biome lies: a few hundred tiles of each are enough.
    func survey(_ r: Realm) { grounds.removeAll(keepingCapacity: true); let n = r.land.tiles.count, by = max(1, n / 8000); for i in stride(from: Int(r.steps % UInt64(by)), to: n, by: by) { let t = r.land[i]; if t.biome != .none, !t.isBuilt { grounds[t.biome, default: []].append(i) } } }
    private func tidy(_ r: Realm) { func here(_ id: BodyID) -> Bool { r.souls[id] != nil }; aims = aims.filter { here($0.key) }; grudges = grudges.filter { here($0.key) && $0.value.until > r.time }; frights = frights.filter { here($0.key) }; lures = lures.filter { here($0.key) }; ready = ready.filter { $0.value > r.time }; banks = banks.filter { $0.value.until > r.time }; buried = buried.filter(here); walks = walks.filter { here($0.key) }; led = led.filter { here($0.key) }; if nectar.count > 2000 { nectar = [:] }
        for g in herds.sorted() {
            guard let x = r.groups[g] else { herds.remove(g); continue }
            if x.kind == .family && x.ended != nil && !x.isFavourite { r.groups[g] = nil; r.members[g] = nil; herds.remove(g) }
        } }
    var herds: Set<Ref> = []

    // MARK: Looks

    public func dress(_ id: BodyID, _ t: inout Tuning, _ r: Realm) { guard let s = r.souls[id], let c = Creature.of[s.species] else { return }
        if c.tinted > 0 { t.tint = c.tint; t.tinted = max(t.tinted, c.tinted) }; t.glow = max(t.glow, c.glow); if c.e.tags.contains(.flying) || c.s.habitat == .air { t.hover = max(t.hover, c.e.tags.contains(.giant) ? 4 : 0.8) }
        if let b = beasts[id] { if b.isAsleep { t.hover = 0; t.glow *= 0.3 }; if b.mode == .strafe { t.isShielded = true } }
        if let l = Self.strange.first(where: { s.traits.contains($0.0) }) { t.tint = l.1; t.tinted = max(t.tinted, 0.6); t.glow = max(t.glow, l.2) } }
    public func plumes(_ r: Realm) -> (plumes: [Plume], lights: [Light]) { (glows.map(\.0), []) }
    func show(_ kind: Plume.Kind, _ from: SIMD3<Float>, _ to: SIMD3<Float>, _ radius: Float, _ colour: UInt32, _ seconds: Double, _ r: Realm) { guard glows.count < 60 else { return }; glows.append((Plume(id: 0xC0DE_0000 + UInt64(r.steps % 100_000) * 64 + UInt64(glows.count), kind: kind, base: from, reach: to - from, radius: SIMD2(radius, radius), strength: 1, rate: 1, color: colour), r.time + Realm.duration(seconds))) }

    // MARK: Keeping

    struct Kept: Codable { var beasts: [Pair<Beast>] = [], walks: [Pair<Walk>] = [], herds: [Ref] = [], nectar: [Int: Int] = [:], lures: [Pair<SIMD2<Float>>]?, ready: [Pair<Double>]?, buried: [BodyID]?, thrived: [String]?, lost: [String: Double]?, quiet: [String: Quiet]?, waits: [Pair<Wait>]? }
    struct Pair<T: Codable>: Codable { var id: BodyID, it: T }
    public func save(_ r: Realm) throws -> Data { try PropertyListEncoder.binary.encode(Kept(beasts: beasts.keys.sorted().map { Pair(id: $0, it: beasts[$0]!) }, walks: walks.keys.sorted().map { Pair(id: $0, it: walks[$0]!) }, herds: herds.sorted(), nectar: nectar, lures: lures.keys.sorted().map { Pair(id: $0, it: lures[$0]!) }, ready: ready.keys.sorted().map { Pair(id: $0, it: ready[$0]!) }, buried: buried.sorted(), thrived: thrived.sorted(), lost: lost, quiet: quiet, waits: waits.keys.sorted().map { Pair(id: $0, it: waits[$0]!) })) }
    public func load(_ d: Data, _ r: Realm) throws { guard !d.isEmpty else { return }; let k = try PropertyListDecoder().decode(Kept.self, from: d); (beasts, walks, aims, grudges, frights, lures, ready, buried) = ([:], [:], [:], [:], [:], [:], [:], [])
        for p in k.beasts { if let id = r.reborn[p.id] { var b = p.it; b.prey = b.prey.flatMap { r.reborn[$0] }; b.away = []; b.due = []
            for (old, due) in zip(p.it.away, p.it.due) { guard let x = r.reborn[old] else { continue }; b.away.append(x); b.due.append(due); r.held.insert(x); r.people.hide(x, true) }; beasts[id] = b } }; for p in k.walks { if let id = r.reborn[p.id] { walks[id] = p.it } }
        for p in k.lures ?? [] { if let id = r.reborn[p.id] { lures[id] = p.it } }
        for p in k.ready ?? [] { if let id = r.reborn[p.id] { ready[id] = p.it } }
        for old in k.buried ?? [] { if let id = r.reborn[old] { buried.insert(id); r.people.hide(id, true) } }
        led = [:]; waits = [:]; for p in k.waits ?? [] { if let id = r.reborn[p.id] { var w = p.it; w.dead = r.reborn[w.dead] ?? w.dead; w.heirs = w.heirs.compactMap { r.reborn[$0] }; waits[id] = w } }
        glows = []; count(r); herds = Set(k.herds); nectar = k.nectar; thrived = Set(k.thrived ?? []); lost = k.lost ?? [:]; quiet = k.quiet ?? [:]; month = Int(r.time / Realm.month); survey(r); pairs(r) }
}
