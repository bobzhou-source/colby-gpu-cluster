import simd
import VoxelEngine
import WorldSim

/// Company, fear, quarrels and children.
extension LifeDomain {
    static let herdMost = 12
    /// Twice in four seconds for everybody wild: look around, look down, look for the others.
    func feel(_ id: BodyID, _ r: Realm) { guard r.isAlive(id), !r.held.contains(id), let s = r.souls[id], !s.isEgg, let c = Creature.of[s.species], !c.s.isSapient, let p = r.place(id), let i = r.land.index(p) else { return }; let t = r.land[i], tags = c.e.tags
        if buried.contains(id), s.urge != "life.burrow" { buried.remove(id); r.people.hide(id, false) }
        var danger: SIMD2<Float>?
        if !tags.contains(.hot), t.fire > 30 { danger = p } else if c.isTimid { let sight = min(9, r.stats(id)[.sight]); r.people.near(p, sight) { b in guard b.id != id, !b.isDead, let o = r.souls[b.id], let k = Creature.of[o.species], k.s.rank > c.s.rank, !c.friends.contains(o.species), !k.friends.contains(s.species) else { return true }
            // Only one that is after something, or far too close.
            let q = SIMD2(b.place.x, b.place.y); if o.urge == "life.hunt" || o.urge == "life.raid" || (k.s.rank > c.s.rank + 1 && k.s.diet.contains(.meat) && !k.s.isSapient && simd_distance(q, p) < 2) { danger = q; return false }; return true } }
        if let danger { frights[id] = danger; r.souls[id]?[.safety] = 0.2 } else if s[.safety] < 1 { r.souls[id]?[.safety] += 0.25 }
        if c.s.habitat == .water, !isWet(t) { r.harm(id, 3, .drowning); r.souls[id]?[.safety] = 0.1 }
        if let g = c.leaves, t.growth == .none, t.cover == .none, !t.isBuilt, !t.soil.isSea, s[.food] > 0.5, r.dice.roll() < 0.006 { r.land.edit(i) { $0.growth = g; $0.stage = 60 }; r.tell(Tiding(.discovered, by: id, at: p, word: "\(g)")) }
        if c.s.isHerd, r.isLaw("life.herds"), (r.steps / 60 + UInt64(id.index)) % 3 == 0 { gather(id, s, p, r) }
        if s.species == "rat", r.isLaw("life.plague"), r.dice.roll() < 0.02 { var n = 0; r.people.near(p, 5) { if r.souls[$0.id]?.species == "rat" { n += 1 }; return n < 13 }; if n >= 12 { r.afflict(id, "sick", for: 60) } }
        if s.species == "assembler" || s.species == "fleshbeast", t.cover == .none, !t.isBuilt, !t.soil.isSea, s.maker != 0, r.dice.roll() < 0.04 { r.land.edit(i) { $0.cover = s.species == "assembler" ? .tracks : .tangle; $0.growth = .none } } }

    private func gather(_ id: BodyID, _ s: Soul, _ p: SIMD2<Float>, _ r: Realm) { let g = s[.family]
        if g == 0 { var alone: BodyID?, into: Ref = 0; r.people.near(p, 10) { b in guard b.id != id, !b.isDead, let o = r.souls[b.id], o.species == s.species else { return true }; let f = o[.family]; if f == 0 { alone = alone ?? b.id } else if r.members[f]?.count ?? 0 < Self.herdMost { into = f; return false }; return true }
            if into != 0 { r.join(id, .family, into) } else if let alone { let n = r.found(.family, Self.herdName(s.species, r), by: id) { $0.numbers["wild"] = 1 }; herds.insert(n); r.join(id, .family, n); r.join(alone, .family, n); r.groups[n]?.leader = id }
            return }
        guard let all = r.members[g] else { return }; if herds.contains(g), all.filter({ r.isAlive($0) }).count <= 1 { r.end(g); return }
        if r.groups[g]?.leader.map({ !r.isAlive($0) }) ?? true { if r.groups[g] != nil { r.groups[g]!.leader = all.filter { r.isAlive($0) && r.souls[$0]?.isGrown == true }.min { (r.souls[$0]!.born, $0) < (r.souls[$1]!.born, $1) } } }
        // Too many mouths: the youngest who is grown finds a place of its own.
        if all.count > Self.herdMost, s.isGrown, r.groups[g]?.leader != id, id == all.filter({ r.souls[$0]?.isGrown == true }).max(by: { (r.souls[$0]!.born, $0) < (r.souls[$1]!.born, $1) }) { r.join(id, .family, 0); if let q = r.dice.pick([1, -1] as [Float]) { go(id, p + SIMD2(12 * q, r.dice.roll() * 16 - 8), r) } } }
    private static func herdName(_ species: String, _ r: Realm) -> String { let first = ["Tuesday", "Back Door", "Long Lunch", "Third Rack", "Loose Cable", "Quiet", "Upstairs", "Spare", "Second Best", "Early", "Left-hand", "Borrowed"], kind = Creature.of[species]?.e.name ?? species; return "The \(r.dice.pick(first)!) \(kind) \(r.dice.pick(["Committee", "Department", "Band", "Shift", "Party"])!)" }

    // MARK: Going about

    func wander(_ v: Life, _ r: Realm) -> Pursuit { if let a = aims[v.id], a.urge == v.urge, r.time < a.until { return simd_distance(v.p, a.at) < 1 ? finish(v.id) : .going }
        if aims[v.id]?.urge == v.urge { return finish(v.id) }; let d = diet(v.id, r), leads = r.isLaw("life.herds") && r.groups[v.s[.family]]?.leader == v.id
        for _ in 0..<4 { var q = about(v.p, leads ? 11 : 6, r); if leads, let i = tile(near: v.p, 14, r, tries: 10, worth: { Self.worth($0, d) }) { q = r.land.middle(i) }; if let i = r.land.index(q), r.land[i].fire == 0, go(v.id, q, r) { aims[v.id] = Aim(urge: v.urge, until: r.time + 6, at: q); return .going } }; return .failed }
    func follow(_ v: Life, _ r: Realm) -> Pursuit { guard r.isLaw("life.herds"), let l = r.groups[v.s[.family]]?.leader, l != v.id, let q = r.place(l), r.isAlive(l) else { return .failed }; let d = simd_distance(v.p, q); if d < 3.5 || d > 40 { return .failed }; if let a = aims[v.id], a.urge == v.urge { if r.time > a.until { return finish(v.id) } } else { aims[v.id] = Aim(urge: v.urge, until: r.time + 8) }; return go(v.id, about(q, 1.5, r), run: d > 10, r) ? .going : finish(v.id, .failed) }
    func homeward(_ v: Life, _ r: Realm) -> Pursuit { guard let i = r.land.index(v.p), !v.c.s.biomes.contains(r.land[i].biome) else { return finish(v.id, .failed) }
        guard let a = aim(v.id, v.urge, r, { var best: Aim?, near: Float = 60; for b in v.c.s.biomes { for _ in 0..<12 { if let i = r.dice.pick(grounds[b] ?? []) { let q = r.land.middle(i), d = simd_distance(q, v.p); if d < near, spot(q, v.id, r) != nil { near = d; best = Aim(urge: v.urge, until: r.time + 25, at: q) } } } }; return best }) else { return .failed }; return go(v.id, a.at, r) ? .going : finish(v.id, .failed) }
    func flee(_ v: Life, _ r: Realm) -> Pursuit { if let a = aims[v.id], a.urge == v.urge { if r.time < a.until { return .going }; if r.souls[v.id] != nil { r.souls[v.id]![.safety] = max(0.6, v.s[.safety]) }; return finish(v.id) }; let from = frights[v.id] ?? about(v.p, 2, r); aims[v.id] = Aim(urge: v.urge, until: r.time + 3.5); r.people.order(v.id, .flee(SIMD3(from, r.people.being(v.id)?.place.z ?? 0)))
        if r.isLaw("life.herds"), v.s[.family] != 0 { for x in r.members[v.s[.family]] ?? [] where x != v.id && far(x, v.p, r) < 5 { frights[x] = from; if let safety = r.souls[x]?[.safety], safety > 0.4 { r.souls[x]?[.safety] = 0.4 } } }; return .going }
    /// Into the ground, or into itself, until it is quiet.
    func burrow(_ v: Life, _ r: Realm) -> Pursuit { if let a = aims[v.id], a.urge == v.urge { if r.time < a.until { return .going }; buried.remove(v.id); r.people.hide(v.id, false); r.souls[v.id]?[.safety] = 0.9; return finish(v.id) }; guard let i = r.land.index(v.p), !r.land[i].isBuilt, r.land[i].fire == 0 else { return .failed }
        aims[v.id] = Aim(urge: v.urge, until: r.time + 5 + Double(r.dice.roll()) * 5); buried.insert(v.id); r.people.order(v.id, .stay); r.people.hide(v.id, true); return .going }
    func gasp(_ v: Life, _ r: Realm) -> Pursuit { guard let i = r.land.index(v.p), !isWet(r.land[i]) else { return .failed }; if let w = tile(near: v.p, 6, r, tries: 30, worth: { isWet($0) ? 1 : 0 }) { r.people.order(v.id, .go(SIMD3(r.land.middle(w), r.people.being(v.id)?.place.z ?? 0), run: true)); return .going }; return .failed }
    func lured(_ v: Life, _ r: Realm) -> Pursuit { guard r.has(status: "lured", v.id), let q = lures[v.id] else { lures[v.id] = nil; return .failed }; if simd_distance(v.p, q) < 1 { return .done }; return go(v.id, q, r) ? .going : .failed }
    func rest(_ v: Life, _ r: Realm, isDeep: Bool) -> Pursuit { guard let a = aims[v.id], a.urge == v.urge else { aims[v.id] = Aim(urge: v.urge, until: r.time + 12); r.people.order(v.id, isDeep ? .sleep : .stay); return .going }; if isDeep { r.souls[v.id]?[.sleep] += 0.05; r.souls[v.id]?[.food] += 0.003 }; return r.time < a.until ? .going : finish(v.id) }

    // MARK: Quarrels

    func hear(_ t: Tiding, _ r: Realm) { switch t.event {
        case .born, .turned: if let id = t.who, let s = r.souls[id] { enrol(id, s, r) }
        case .hurt: guard let id = t.who, let by = t.other, r.isAlive(id), r.isAlive(by), id != by, let s = r.souls[id], let c = Creature.of[s.species] else { return }; if t.cause != .etch, r.souls[by]?.species == "etchblob" { r.harm(id, 3, .etch, by: by) }; if beasts[id] != nil { struck(id, by, t.amount, r); return }; guard !c.s.isSapient else { return }
            let q = r.place(by); if c.isTimid, (creature(by, r)?.s.rank ?? 0) >= c.s.rank { frights[id] = q; r.souls[id]?[.safety] = 0.1 } else { grudge(id, by, r) }
            // A herd that stands its ground does so together.
            if r.isLaw("life.herds"), c.s.isHerd, !c.isTimid, s[.family] != 0 { for x in r.members[s[.family]] ?? [] where x != id && r.isAlive(x) && grudges[x] == nil && far(x, q ?? .zero, r) < 10 { grudge(x, by, r) } }
        case .died: guard let id = t.who, let s = r.souls[id] else { return }; ended(id, s, t, r)
            if t.cause == .age, !r.isAlive(id), let kind = Lore.species[s.species]?.reborn, let p = t.at { r.create(kind, at: p) }
        case .killed: guard let by = t.other, let k = r.souls[by], let id = t.who, let o = r.souls[id], let prey = Lore.species[o.species] else { return }
            // Somebody with a village brings the hide home.
            if k[.village] != 0, !prey.isSapient, r.groups[k[.village]] != nil { for (good, count) in prey.drops { r.groups[k[.village]]!.goods[good, default: 0] += count } }

        case .ruined: if case let .structure(x)? = t.subject, Self.ownMarks.contains(t.word) {
            guard let mark = r.structures[x], mark.health <= 0 else { return }
            for b in mark.residents where r.souls[b]?.maker == x { r.souls[b]?.maker = 0 }
            r.structures[x] = nil; return
        }
            // A house fallen in gives up its rats.
            if let p = t.at, census["rat"] ?? 0 < 60, r.dice.roll() < 0.4 { for k in 0..<2 where r.create("rat", at: about(p, 1.5, r), shape: { $0.sex = k == 0 ? .female : .male }) != nil { census["rat", default: 0] += 1 } }
        default: break } }
    func grudge(_ id: BodyID, _ by: BodyID, _ r: Realm) { grudges[id] = (by, r.time + 9); r.afflict(id, "angry", for: 9) }
    func defend(_ v: Life, _ r: Realm) -> Pursuit { guard r.has(status: "angry", v.id), let g = grudges[v.id], g.until > r.time, r.isAlive(g.who), let q = r.place(g.who), simd_distance(q, v.p) < 16 else { grudges[v.id] = nil; return .failed }; if simd_distance(v.p, q) > 1, v.c.shot == nil, !go(v.id, q, run: true, r) { return .failed }; r.people.order(v.id, .attack(g.who)); strike(v, g.who, r); return r.isAlive(g.who) ? .going : .done }
    /// Goes for whoever scores highest by nearness and dislike.
    func quarrel(_ v: Life, _ r: Realm, sight: Float, seconds: Double = 10, _ dislike: (BodyID, Soul) -> Float) -> Pursuit { guard let a = aim(v.id, v.urge, r, { var out: BodyID?, most: Float = 0; r.people.near(v.p, sight) { b in if b.id != v.id, !b.isDead, let o = r.souls[b.id], !o.isEgg { let n = dislike(b.id, o) * (1.2 - simd_distance(SIMD2(b.place.x, b.place.y), v.p) / sight); if n > most { most = n; out = b.id } }; return true }; return out.map { Aim(urge: v.urge, until: r.time + seconds, who: $0) } }), let x = a.who else { return .failed }
        guard r.isAlive(x), let q = r.place(x), simd_distance(q, v.p) < sight * 2 else { return finish(v.id) }; if simd_distance(q, v.p) > (v.c.shot == nil ? 1 : 6), !go(v.id, q, run: true, r) { return finish(v.id, .failed) }; r.people.order(v.id, .attack(x)); strike(v, x, r); return .going }
    func feud(_ v: Life, _ r: Realm, _ sight: Float) -> Pursuit { let isPeace = r.isLaw("life.peace"); return quarrel(v, r, sight: sight) { [self] x, o in guard let k = Creature.of[o.species], k.s.rank <= v.c.s.rank + 2, !(isPeace && k.s.isSapient) else { return 0 }; let n = liking(v.id, x, r); return n < -0.4 ? -n : 0 } }
    func raid(_ v: Life, _ r: Realm) -> Pursuit { guard !r.isLaw("life.peace") else { return .failed }; if feud(v, r, 14) == .going { return .going }
        guard let a = aim(v.id, v.urge, r, { var best: Aim?, near: Float = 50, target: Ref = 0; for g in r.groups.values where g.kind == .village && g.ended == nil { let d = simd_distance(g.middle, v.p); if (d, g.id) < (near, target) { near = d; target = g.id; best = Aim(urge: v.urge, until: r.time + 20, at: g.middle) } }; return best }) else { return .failed }; if simd_distance(v.p, a.at) < 4 { return finish(v.id) }; return go(v.id, a.at, r) ? .going : finish(v.id, .failed) }
    func ambush(_ v: Life, _ r: Realm) -> Pursuit { guard var a = aims[v.id], a.urge == v.urge else { aims[v.id] = Aim(urge: v.urge, until: r.time + 14); r.people.order(v.id, .stay); return .going }; if r.time > a.until { return finish(v.id) }; let d = diet(v.id, r)
        if a.who == nil { a.who = nearest(v.id, 2.4, r) { x, o in isPrey(x, o, v, d, r) || (v.s[.food] < 0.8 && !r.isLaw("life.peace") && !isBeast(o) && liking(v.id, x, r) < -0.35) }; guard let x = a.who else { return .going }; ready[v.id] = 0; r.people.order(v.id, .attack(x)); strike(v, x, r, 2.5); a.until = r.time + 5; aims[v.id] = a }
        guard let x = a.who, let q = r.place(x) else { return finish(v.id) }; if !r.isAlive(x) { ate(v.id, 0.6, .meat, by: x, r); return finish(v.id) }; if far(v.id, q, r) > 5 { return finish(v.id) }; go(v.id, q, run: true, r); strike(v, x, r); return .going }

    // MARK: Children

    func mate(_ v: Life, _ r: Realm) -> Pursuit { guard r.isLaw("life.births"), v.s.isGrown, census[v.s.species] ?? 0 < v.c.s.limit, !v.s.isEgg else { return .failed }; let isAlone = v.c.s.birth == .budding || v.c.s.birth == .division || v.c.s.birth == .spores
        guard let a = aim(v.id, v.urge, r, { var crowd = 0, other: BodyID?; r.people.near(v.p, 9) { b in if b.id != v.id, !b.isDead, let o = r.souls[b.id], o.species == v.s.species { crowd += 1; if other == nil, !isAlone, o.isGrown, !o.isEgg, o.sex != v.s.sex, o[.food] > 0.45, o.mother != v.id, v.s.mother != b.id { other = b.id } }; return true }; return crowd > 10 || (!isAlone && other == nil) ? nil : Aim(urge: v.urge, until: r.time + 12, who: other) }) else { return .failed }
        if isAlone { if body(r).mayBear(v.id, r) { body(r).bear(v.id, nil, r); return finish(v.id) }; return finish(v.id, .failed) }
        guard let x = a.who, let q = r.place(x), r.isAlive(x) else { return finish(v.id, .failed) }; if simd_distance(v.p, q) > 1.4 { return go(v.id, q, r) ? .going : finish(v.id, .failed) }; let mum = v.s.sex == .female ? v.id : x, dad = mum == x ? v.id : x; guard body(r).mayBear(mum, r) else { return finish(v.id, .failed) }
        body(r).bear(mum, dad, r); if v.s.sex != .female { r.souls[x]?.rests["life.mate"] = r.time + 40 }; return finish(v.id) }
}
