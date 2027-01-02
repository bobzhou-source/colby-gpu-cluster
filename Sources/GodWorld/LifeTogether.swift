import simd
import VoxelEngine
import WorldSim

/// People against what is no person: who is a match for it, alone or with the neighbours.
extension BodyDomain {
    /// What somebody is worth in such a fight. Nothing: too young, too hurt, or not the kind.
    func force(_ id: BodyID, _ r: Realm) -> Float { guard let s = r.souls[id], s.isGrown, !s.traits.contains("peaceful"), !s.traits.contains("dove"), !s.traits.contains("coward"), let me = r.people.being(id), me.health > 0.3 else { return 0 }
        let a = r.stats(id); return me.health * a[.health] * max(1, a[.damage]) * (1 + a[.warfare] / 20) }
    /// The same measure by which one alone dares.
    func isMatch(_ force: Float, for foe: BodyID, _ r: Realm) -> Bool { guard force > 0, let it = r.people.being(foe) else { return false }; let b = r.stats(foe); return force > it.health * b[.health] * max(1, b[.damage]) * 0.6 }
    /// Whether those of the same village who are at the same beast right now make up for what one lacks.
    func together(_ id: BodyID, _ foe: BodyID, _ r: Realm) -> Bool { guard let v = r.souls[id]?[.village], v != 0, !r.has(foe, tag: .person), let p = r.place(foe), case let mine = force(id, r), mine > 0, !r.part(GiftsDomain.self).isTooHot(foe, for: id, r) else { return false }
        var others: [BodyID] = []
        r.people.near(p, Self.cry) { b in if b.id != id, !b.isDead, let m = more[b.id], m.foe == foe, m.foeUntil > r.time { others.append(b.id) }; return true }
        var all = mine; for x in others { if let s = r.souls[x], s[.village] == v, s.statuses["asleep"] == nil { all += force(x, r) } }
        return !others.isEmpty && isMatch(all, for: foe, r) }
    /// Whether somebody in his right mind starts or goes on with this one. Between people other things count than strength.
    func takesOn(_ id: BodyID, _ foe: BodyID, _ r: Realm) -> Bool { guard r.has(id, tag: .person), !r.has(foe, tag: .person), !["mad", "raging", "tantrum"].contains(where: { r.has(status: $0, id) }) else { return true }
        return dares(id, foe, r) || together(id, foe, r) }

    // MARK: Whoever goes off at the end

    /// How far a hollow heart reaches; how much further off is far enough; how long before the end old age is felt.
    static let hollow: Float = 6, margin: Float = 1.5, notice = Realm.year / 2
    /// How far the traits that end with a bang reach.
    private static let charges: [TraitID: Float] = { var all: [TraitID: Float] = [:]
        for e in Lore.all(.trait) { for x in e.ending { switch x {
            case let .near(_, radius: far, .health(much, .blast)) where much < 0: all[e.id] = max(all[e.id] ?? 0, far)
            case .tell(.blast): all[e.id] = max(all[e.id] ?? 0, 2)
            default: break } } }
        return all }()
    /// How far the death of this one reaches; 0: it harms nobody. In a village that is no secret. A few fireworks do not count.
    func fuse(_ s: Soul, _ r: Realm) -> Float {
        var far = r.part(StatesDomain.self).spill(s[.clan], r)?.reach ?? 0
        for t in s.traits { if let x = Self.charges[t] { far = max(far, x) } }
        return r.groups[s[.make]]?.traits.contains("hollowheart") == true ? max(far, Self.hollow) : far }
    private static let wasting: Set<StatusID> = ["bleeding", "poisoned", "starving"], carers: Set<UrgeID> = ["body.nurse", "gifts.nurse", "towns.healer"]
    /// Once a second for each grown person: does it feel its end coming, and would that be the end of others too? A fight leaves no time for it.
    func brink(_ id: BodyID, _ s: Soul, at p: SIMD2<Float>, _ r: Realm) { let was = r.has(status: "brimming", id), m = more[id]
        if m?.last == nil {
            guard m?.foe == nil || (m?.foeUntil ?? 0) <= r.time, let health = r.people.being(id)?.health, health < (was ? 0.5 : 0.3),
                  s[.warmth] <= 0 || s.statuses.contains(where: { $0.value > r.time && Self.wasting.contains($0.key) }) || r.part(GiftsDomain.self).needsCare(id, r) else { return } }
        let reach = fuse(s, r); guard reach > 0 else { return }
        r.afflict(id, "brimming", for: 3)
        if !was { more[id]?.hasParted = nil; r.cure(id, "asleep")
            if let x = r.souls[id], let u = Lore.urge["body.lastwalk"], !r.held.contains(id), !r.driven.contains(id), !x.hushed.contains(u.id), x.statuses["stunned"] == nil, x.urge.isEmpty || (Lore.urge[x.urge]?.layer.rawValue ?? 0) <= u.layer.rawValue {
                r.part(TownsDomain.self).leave(id, r); r.souls[id]!.urge = u.id; r.souls[id]!.task = u.name; r.note("urge.body.lastwalk") } }
        stepBack(from: id, s, at: p, reach, r) }
    /// Everybody who knows makes room, and takes the children along. Whoever nurses it stays.
    func stepBack(from id: BodyID, _ s: Soul, at p: SIMD2<Float>, _ reach: Float, _ r: Realm) { let keep = reach + Self.margin, near = r.around(p, keep).map(\.id).filter { $0 != id }; guard !near.isEmpty else { return }
        for isGrown in [true, false] { for o in near { guard let x = r.souls[o], x.isGrown == isGrown, !x.isEgg, r.isAlive(o), r.has(o, tag: .person), x.urge != "body.standback", x.urge != "body.lastwalk", !Self.carers.contains(x.urge), !x.hushed.contains("body.standback"),
                  !r.held.contains(o), !r.driven.contains(o), x.statuses["stunned"] == nil, x.statuses["frozen"] == nil,
                  s[.village] != 0 && x[.village] == s[.village] || s.lover == o || s.friend == o || Self.isKin(id, o, r), let q = r.place(o) else { continue }
            let parent = isGrown ? nil : [x.mother, x.father].compactMap { $0 }.first { acts[$0]?.urge == "body.standback" && acts[$0]?.who == id }
            if r.has(status: "asleep", o) { guard parent != nil else { continue }; r.cure(o, "asleep") }
            else if Lore.urge[x.urge]?.layer == .now { continue }
            guard let goal = parent.flatMap({ acts[$0]?.goal }) ?? aside(q, from: p, keep, r), let at = r.people.footing(near: goal) else { continue }
            setAside(acts[o], for: "body.standback", o, r)
            acts[o] = BodyMind.Act(urge: "body.standback", began: r.time, step: r.steps, goal: goal, who: id, left: r.time)
            let name = r.say(id); r.souls[o]!.urge = "body.standback"; r.souls[o]!.task = "Giving \(name) some room"; r.note("urge.body.standback"); r.people.order(o, .go(at, run: true)) } } }
    /// Straight away from there, or as straight as the ground allows.
    private func aside(_ q: SIMD2<Float>, from p: SIMD2<Float>, _ keep: Float, _ r: Realm) -> SIMD2<Float>? { let d = q - p, way = simd_length(d) > 0.05 ? simd_normalize(d) : SIMD2<Float>(1, 0)
        for turn: Float in [0, 0.6, -0.6, 1.2, -1.2, 1.9, -1.9, 2.6, -2.6] { let c = cos(turn), n = sin(turn), g = p + SIMD2<Float>(way.x * c - way.y * n, way.x * n + way.y * c) * (keep + 1)
            if isOpen(g, r) { return g } }
        return nil }
    private func isOpen(_ p: SIMD2<Float>, _ r: Realm) -> Bool { guard let i = r.land.index(p) else { return false }; let t = r.land[i]; return !t.isBarred && !t.soil.isSea && t.water < 100 && t.fire == 0 }
    /// The nearest open ground where its end would reach neither people nor houses.
    func clearing(_ id: BodyID, _ s: Soul, _ p: SIMD2<Float>, _ r: Realm) -> SIMD2<Float>? { let reach = fuse(s, r); guard reach > 0 else { return nil }
        let keep = reach + Self.margin, far: Float = 36, houses = r.structures.values.filter { simd_distance(p, simd_clamp(p, $0.low, $0.high)) < far + keep }.map { (low: $0.low, high: $0.high) }
        for d in stride(from: Float(0), through: far, by: 3) { for k in 0..<(d == 0 ? 1 : 12) { let turn = (Float(k) + Float(id.index % 7) / 7) * .pi / 6, g = p + SIMD2<Float>(cos(turn), sin(turn)) * d
            guard isOpen(g, r), houses.allSatisfy({ simd_distance(g, simd_clamp(g, $0.low, $0.high)) > keep }) else { continue }
            if !r.around(g, keep).contains(where: { $0.id != id && r.isAlive($0.id) && r.has($0.id, tag: .person) }) { return g } } }
        return nil }
    /// The goodbyes: whoever belongs to it and is at home or within earshot.
    func farewell(_ id: BodyID, _ s: Soul, at p: SIMD2<Float>, _ r: Realm) { var all = Set(r.around(p, 12).map(\.id)); if s.home != 0 { all.formUnion(r.part(TownsDomain.self).occupants[s.home] ?? []) }
        let name = r.say(id)
        for o in all.sorted() where o != id && r.isAlive(o) && r.has(o, tag: .person) && !r.has(status: "asleep", o) && (s.lover == o || s.friend == o || Self.isKin(id, o, r)) {
            if r.can(o, .memory) { r.remember(o, "Said goodbye to \(name), who went for a last walk", about: id, at: p, weight: 0.85) }; muse(o, "goodbye", r) } }

    /// How far a child's scream carries, and from how far they come running for it.
    static let cry: Float = 14
    /// The small ones who see it do not wait until they are bitten too.
    func callIn(near p: SIMD2<Float>, from foe: BodyID, of village: Ref, _ r: Realm) {
        for (id, _) in r.around(p, 9) { guard id != foe, let s = r.souls[id], !s.isGrown, !s.isEgg, s[.village] == village, r.isAlive(id), r.has(id, tag: .person), !r.driven.contains(id), !r.held.contains(id), r.people.being(id)?.isIndoors == false else { continue }
            if let m = more[id], let f = m.foe, m.foeUntil > r.time, r.isAlive(f) { continue }
            more[id, default: More()].foe = foe; more[id]!.foeUntil = r.time + 12; r.souls[id]![.safety] = min(s[.safety], 0.3) } }
    /// Where somebody runs who is no match for it: the nearest door of the village, a child also to its parents. Never past the beast. Nil: nowhere but away.
    func shelter(_ id: BodyID, _ s: Soul, _ p: SIMD2<Float>, from foe: SIMD2<Float>, _ r: Realm) -> (at: SIMD2<Float>, house: Ref?)? {
        guard s[.village] != 0, r.has(id, tag: .person), !r.has(id, tag: .monster) else { return nil }
        let towns = r.part(TownsDomain.self), far = simd_distance(foe, p); var best: (at: SIMD2<Float>, house: Ref?)?, least: Float = 25
        func weigh(_ q: SIMD2<Float>, _ house: Ref?) { let way = q - p, d = simd_length(way); guard d < least, d < 1.5 || simd_dot(way / d, foe - p) < 0.5 * far else { return }; best = (q, house); least = d }
        for h in towns.towns[s[.village]]?.builds ?? [] { guard let x = r.structures[h], x.kind == "house" || x.kind == "hall", x.fire == 0, towns.works(h, r) else { continue }; weigh(towns.door(h, r), h) }
        if !s.isGrown { for m in [s.mother, s.father].compactMap({ $0 }) where r.isAlive(m) && r.souls[m]?.urge != "body.flee" { if let q = r.place(m) { weigh(q, nil) } } }
        return best }
    /// Where a child plays: where it is, as long as the fire or its own door is in sight, otherwise on the way back there.
    func yard(_ s: Soul, _ p: SIMD2<Float>, _ r: Realm) -> SIMD2<Float> { guard !s.isGrown, let fire = r.groups[s[.village]]?.middle else { return p }
        let home = r.structures[s.home]?.middle ?? fire, far = min(simd_distance(fire, p), simd_distance(home, p)); return far > 8 && far < 45 ? home : p }
    /// Nobody takes a child along to the hunt or into the woods: it follows its parents about the village, and those without a village anywhere.
    func mayTrail(_ s: Soul, _ parent: BodyID, _ r: Realm) -> Bool { guard let q = r.place(parent) else { return false }; return s[.village] == 0 || r.land.index(q).map { r.land.owner[$0] == s[.village] } ?? false }
    /// A couple, or two who could become one.
    func mightPair(_ a: BodyID, _ b: BodyID, _ r: Realm) -> Bool { guard let s = r.souls[a], let x = r.souls[b] else { return false }; return s.lover == b || s.species == x.species && s.isGrown && x.isGrown && !Self.isKin(a, b, r) && suits(a, s, b, x, r) }
}
