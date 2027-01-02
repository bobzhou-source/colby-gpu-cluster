import simd
import WorldSim

/// Games in the snow, and how whoever is cold gets warm again.
extension BodyDomain {
    /// Snowballs somebody throws before it is over, and slides across the ice.
    private static let throwing = 5, sliding = 3
    /// White ground, by the same measure the picture uses.
    private static let white: UInt8 = 64
    private static let fought = "We threw snowballs until nobody could feel their hands."

    static let snowEntries = [Entry(.landmark, "snowman", "Snowman", "Built by children, out of winter. Gone when it is.") { $0.tags = [.cold]; $0.affects = ["urge.body.snow", "urge.body.laugh"]; $0.affectedBy = ["urge.body.snow", "field.frost"] }]

    /// Ice that carries: shallow water, frozen over.
    private func isIce(_ t: Tile) -> Bool { t.frost > 128 && t.water > 0 && t.water <= 150 && t.fire == 0 && !t.isBuilt && !t.isBarred }
    /// Warm, fed, awake and safe enough to stay out and play.
    private func isFit(_ s: Soul, _ warmth: Float) -> Bool { s[.warmth] > warmth && s[.food] > 0.35 && s[.sleep] > 0.25 && s[.safety] > 0.5 }

    // MARK: Playing
    func startSnow(_ id: BodyID, _ s: Soul, _ p: SIMD2<Float>, _ a: inout BodyMind.Act, _ r: Realm) -> Bool {
        guard isFit(s, 0.5), r.people.being(id)?.isIndoors == false, yard(s, p, r) == p else { return false }
        func build() -> Bool { guard let i = site(s, p, r) else { return false }; let q = r.land.middle(i), d = p - q, far = simd_length(d)
            a.stage = 20; a.tile = i; a.goal = q + (far > 0.1 ? d / far : SIMD2(1, 0)) * 0.9; head(id, a.goal, r); return true }
        let roll = r.dice.roll()
        if roll < 0.35, let i = spot(p, 5, r, { t, _ in isIce(t) }) { a.stage = 10; a.goal = r.land.middle(i); head(id, a.goal, run: true, r); return true }
        if roll > 0.8, build() { return true }
        // Mostly children. Now and then somebody grown, in a good mood and with nothing to do, is asking for it.
        let mate = who(id, 8, r) { o, x in
            guard r.has(o, tag: .person), r.people.being(o)?.isIndoors == false, !isBusy(o, x, r), r.regard(id, o) > -0.2 else { return nil }
            if !x.isGrown { return 1 + r.dice.roll() }
            return x.mood > 0.2 && (Lore.urge[x.urge]?.layer ?? .idle) == .idle && r.dice.roll() < 0.15 ? r.dice.roll() : nil }
        guard let mate else { return build() }
        a.who = mate; r.people.order(id, .stay); return true }

    func goSnow(_ id: BodyID, _ s: Soul, _ p: SIMD2<Float>, _ a: inout BodyMind.Act, _ r: Realm) -> Pursuit { let now = r.time
        if a.stage >= 30 { return thaw(id, s, p, &a, "body.snow", r) }
        guard isFit(s, 0.4) else { return comeIn(id, s, p, &a, r) }
        switch a.stage {
        case 10: guard isAt(id, a.goal, 0.9, r) else { return now - a.began > 12 ? .failed : .going }; a.stage = 11; return .going
        case 11: if a.since != 0, now - a.since < 1.2 { return .going }
            guard a.tile < Self.sliding, let way = glide(p, r) else { guard a.tile > 0 else { return .failed }; r.people.order(id, .stay); muse(id, "slid", r); r.souls[id]![.company] += 0.1; return .done }
            r.people.order(id, .stay); r.people.launch(id, SIMD3(way * 5, 0.8)); a.tile += 1; a.since = now
            if r.dice.roll() < 0.3 { r.afflict(id, "laughing", for: 3) }
            return .going
        case 20: guard isAt(id, a.goal, 1, r) else { return now - a.began > 15 ? .failed : .going }
            if a.since == 0 { a.since = now; r.people.order(id, .stay) }
            guard now - a.since >= 6 else { return .going }; guard isSite(a.tile, s[.village], r) else { return .failed }
            let q = r.land.middle(a.tile), v = s[.village]; var x = Structure(id: r.ref(), kind: "snowman", low: q - 0.4, high: q + 0.4); x.group = v; x.name = "\(s.called)'s snowman"; r.structures[x.id] = x
            muse(id, "snowman", r); r.people.near(p, 4) { if $0.id != id, r.souls[$0.id]?.isGrown == false, r.has($0.id, tag: .person) { muse($0.id, "snowman", r) }; return true }
            r.record("\(s.called) built the first snowman of \(r.groups[v]?.name ?? "the village").", 0xDCEFF5, at: q, of: .being(id), as: .first("snowman.\(v)")); return .done
        default: return pelt(id, s, p, &a, r) } }

    /// One ball after the other at whoever it is, with a few quick steps in between.
    private func pelt(_ id: BodyID, _ s: Soul, _ p: SIMD2<Float>, _ a: inout BodyMind.Act, _ r: Realm) -> Pursuit { let now = r.time, since = now - a.since
        guard let o = a.who, r.isAlive(o), let q = r.place(o), r.people.being(o)?.isIndoors == false else { return a.tile > 0 ? .done : .failed }
        if a.tile > 0, since < 1.6 { if since > 0.4 { head(id, a.goal, run: true, r) }; return .going }
        guard a.tile < Self.throwing else {
            muse(id, "snowballs", r); r.souls[id]![.company] += 0.4; r.feel(id, for: o, 0.1); r.feel(o, for: id, 0.1); befriendIfClose(id, o, r)
            if !s.isGrown, r.can(id, .memory), !s.memories.contains(where: { $0.what == Self.fought }) { r.remember(id, Self.fought, about: o, at: p, weight: 0.5) }
            return .done }
        guard simd_distance(p, q) < 6.5 else { guard now - a.began < 25 else { return .done }; head(id, q, run: true, r); return .going }
        r.people.order(id, .stay); r.send(.snowball, by: id, at: o, effect: .play); a.tile += 1; a.since = now
        a.goal = p + SIMD2(r.dice.roll() - 0.5, r.dice.roll() - 0.5) * 3; return .going }

    /// A snowball thrown in fun has hit somebody: a laugh, never a wound, and often one thrown back.
    func snowed(_ id: BodyID, by other: BodyID, _ r: Realm) { guard id != other, r.isAlive(id), r.has(id, tag: .person), r.can(id, .feeling) else { return }
        r.afflict(id, "laughing", for: 3); muse(id, "snowhit", r)
        guard r.isAlive(other), let s = r.souls[id], let q = r.place(id), s.urge != "body.snow", !s.hushed.contains("body.snow"), isFit(s, 0.5), !isBusy(id, s, r), r.people.being(id)?.isIndoors == false else { return }
        let layer = Lore.urge[s.urge]?.layer ?? .idle
        guard s.isGrown ? layer == .idle && s.mood > 0.1 && r.dice.roll() < 0.5 : layer == .idle || layer == .daily else { return }
        setAside(acts[id], for: "body.snow", id, r)
        acts[id] = BodyMind.Act(urge: "body.snow", began: r.time, step: r.steps, goal: q, who: other, left: r.time)
        r.souls[id]!.urge = "body.snow"; r.souls[id]!.task = "Throwing one back"; r.note("urge.body.snow"); r.people.order(id, .stay) }

    /// Which way the ice goes on longest from here. Nil where there is no room to slide.
    private func glide(_ p: SIMD2<Float>, _ r: Realm) -> SIMD2<Float>? { var best: SIMD2<Float>?, most = 1
        for k in 0..<8 { let turn = Float(k) * .pi / 4, way = SIMD2(cos(turn), sin(turn)); var n = 0
            while n < 5, let i = r.land.index(p + way * Float(n + 1)), isIce(r.land[i]) { n += 1 }
            if n > most { (best, most) = (way, n) } }
        return best }

    // MARK: Snowmen
    private func isSite(_ i: Int, _ v: Ref, _ r: Realm) -> Bool { let t = r.land[i]; return t.frost >= Self.white && t.water == 0 && !t.soil.isSea && !t.isBuilt && !t.isBarred && t.cover == .none && (t.growth == .none || t.growth == .grass) && r.land.owner[i] == v }
    /// A free white tile of the village. One snowman is enough for a village.
    private func site(_ s: Soul, _ p: SIMD2<Float>, _ r: Realm) -> Int? { let v = s[.village]
        guard v != 0, !r.structures.values.contains(where: { $0.kind == "snowman" && $0.group == v }) else { return nil }; let here = r.land.index(p)
        return spot(p, 4, r) { _, i in i != here && isSite(i, v, r) } }
    /// Once a second: a snowman goes with the snow it stands on, and when somebody knocks it over.
    func melt(_ r: Realm) { let men = r.structures.values.filter { $0.kind == "snowman" }; guard !men.isEmpty else { return }
        for x in men.sorted(by: { $0.id < $1.id }) { let t = r.land.index(x.middle).map { r.land[$0] }
            if let t, !t.isBuilt, t.fire == 0, x.health > 0 { if t.frost >= 32 { continue }; if x.health > 0.05 { r.structures[x.id]!.health -= 0.05; continue } }
            r.heed(.structure(x.id)); r.structures[x.id] = nil; if x.picture != 0 { r.news.scene.append(.remove(x.picture)) } } }

    // MARK: Getting warm
    /// Where somebody warms up: behind its own door, otherwise at the fire of the village.
    private func hearth(_ s: Soul, _ p: SIMD2<Float>, _ r: Realm) -> (at: SIMD2<Float>, isHouse: Bool)? { let towns = r.part(TownsDomain.self)
        if towns.works(s.home, r), let h = r.structures[s.home], h.fire == 0, simd_distance(h.middle, p) < 30 { return (towns.door(s.home, r), true) }
        guard let t = towns.towns[s[.village]], let f = towns.find("fire", t, near: p, r), let m = r.structures[f]?.middle, simd_distance(m, p) < 30 else { return nil }
        let d = p - m, far = simd_length(d); return (m + (far > 0.1 ? d / far : SIMD2(1, 0)) * 1.5, false) }
    func startThaw(_ id: BodyID, _ s: Soul, _ p: SIMD2<Float>, _ a: inout BodyMind.Act, run: Bool = false, _ r: Realm) -> Bool { guard let h = hearth(s, p, r) else { return false }
        a.stage = h.isHouse ? 31 : 32; a.goal = h.at; a.since = 0; head(id, h.at, run: run, r); return true }
    func thaw(_ id: BodyID, _ s: Soul, _ p: SIMD2<Float>, _ a: inout BodyMind.Act, _ u: UrgeID, _ r: Realm) -> Pursuit { let now = r.time, towns = r.part(TownsDomain.self), isHouse = a.stage == 31
        if isHouse { guard towns.works(s.home, r), r.structures[s.home]?.fire == 0 else { return .failed } }
        if !isHouse || towns.inside[id]?.urge != u || a.since == 0 {
            guard isAt(id, a.goal, isHouse ? 1.6 : 1.8, r) else { a.since = 0; if r.steps % 60 < 15 { head(id, a.goal, r) }; return .going }
            if isHouse { towns.enter(id, s.home, u, r); a.since = now } else if a.since == 0 { a.since = now; r.people.order(id, .stay) } }
        guard now - a.since >= 5 else { return .going }
        r.souls[id]![.warmth] += 0.5; muse(id, "warmed", r); return .done }
    /// Enough for today. A child is called in, when somebody is near enough to call.
    private func comeIn(_ id: BodyID, _ s: Soul, _ p: SIMD2<Float>, _ a: inout BodyMind.Act, _ r: Realm) -> Pursuit {
        guard startThaw(id, s, p, &a, run: true, r) else { return .done }; a.began = r.time; r.souls[id]!.task = "Going in to get warm"
        let parent = s.isGrown ? nil : [s.mother, s.father].compactMap { $0 }.first { o in r.isAlive(o) && !r.has(status: "asleep", o) && r.place(o).map { simd_distance($0, p) < 15 } == true }
        if let parent { r.afflict(parent, "talking", for: 2); r.souls[id]!.task = "Being called in"; r.cheer(id, 0, "\(r.say(parent)) called me in. I was winning.") } else { r.cheer(id, 0, "My mittens are wet through.") }
        return .going }
}
