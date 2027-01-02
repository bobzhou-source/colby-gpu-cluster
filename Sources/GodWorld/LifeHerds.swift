import simd
import VoxelEngine
import WorldSim

/// Company, fear, quarrels and children.
extension LifeDomain {
    static let herdMost = 12
    /// Twice in four seconds for everybody wild: look around, look down, look for the others.
    func feel(_ id: BodyID, _ r: Realm) { guard r.isAlive(id), !r.held.contains(id), let s = r.souls[id], !s.isEgg, let c = Creature.of[s.species], !c.s.isSapient, let p = r.place(id), let i = r.land.index(p) else { return }; let t = r.land[i]
        if buried.contains(id), !s.urge.isEmpty, !Self.dens.contains(s.urge), !r.has(status: "asleep", id) { surface(id, r) }
        var danger: SIMD2<Float>?
        let isBad = c.s.habitat != .water && (c.wades < 1 && t[.water] > c.wades || Self.isRough(t, r)) && Self.ill(t, feet(s, c, r)) >= Self.unbearable
        if isBad { danger = p } else if c.isTimid { let sight = min(9, r.stats(id)[.sight]); r.people.near(p, sight) { b in guard b.id != id, !b.isDead, let o = r.souls[b.id], !c.friends.contains(o.species) else { return true }
            // What goes about at night is no animal. It need not be after anything: near is enough.
            guard let k = Creature.of[o.species] else { let q = SIMD2(b.place.x, b.place.y); guard simd_distance(q, p) < 5, !HorrorDomain.gentle.contains(o.species), !HorrorDomain.vermin.contains(o.species), r.has(b.id, tag: .monster) else { return true }; danger = q; return false }
            guard k.s.rank > c.s.rank, !k.friends.contains(s.species) else { return true }
            // Only one that is after something, or far too close.
            let q = SIMD2(b.place.x, b.place.y); if o.urge == "horror.dead" && (o.statuses["mindless"] != nil || o[.food] < 0.65) && k.e.tags.contains(.infected) || o.urge == "life.hunt" || o.urge == "life.raid" || (k.s.rank > c.s.rank + 1 && k.s.diet.contains(.meat) && !k.s.isSapient && simd_distance(q, p) < 2) { danger = q; return false }; return true } }
        if let danger { frights[id] = danger; r.souls[id]?[.safety] = isBad ? 0.2 : 0.3 } else if s[.safety] < 1 { r.souls[id]?[.safety] += 0.25 }
        if c.s.habitat == .water, !isWet(t) { r.harm(id, 3, .drowning); r.souls[id]?[.safety] = 0.1 }
        // A mushroom on legs lives on rot and uses it up. In the dry it withers.
        if c.s.birth == .spores { if t.taint > 40 { r.land.edit(i) { $0.taint -= 2 }; r.souls[id]?[.food] += 0.01 } else if !Self.isDank(t) { r.souls[id]?[.food] -= 0.03 } }
        if let g = c.leaves, t.growth == .none, t.cover == .none, !t.isBuilt, !t.soil.isSea, s[.food] > 0.5, r.dice.roll() < 0.006 { r.land.edit(i) { $0.growth = g; $0.stage = 60 }; r.tell(Tiding(.discovered, by: id, at: p, word: "\(g)")) }
        if s.owner != nil { listen(id, s, r) }
        if c.s.isHerd, !isHerded(s), r.isLaw("life.herds"), (r.steps / 60 + UInt64(id.index)) % 3 == 0 { gather(id, s, p, r) }
        if s.species == "rat", r.isLaw("life.plague"), r.dice.roll() < 0.02 { var n = 0; r.people.near(p, 5) { if r.souls[$0.id]?.species == "rat" { n += 1 }; return n < 13 }; if n >= 12 { r.afflict(id, "sick", for: 60) } }
        if s.species == "assembler" || s.species == "fleshbeast", t.cover == .none, s.maker != 0, r.dice.roll() < 0.04 { r.part(RuinDomain.self).extend(s.maker, onto: i, r) } }

    private func gather(_ id: BodyID, _ s: Soul, _ p: SIMD2<Float>, _ r: Realm) { let g = s[.family]
        if g == 0 { var alone: BodyID?, into: Ref = 0; r.people.near(p, 10) { b in guard b.id != id, !b.isDead, let o = r.souls[b.id], o.species == s.species, !self.isHerded(o) else { return true }; let f = o[.family]; if f == 0 { alone = alone ?? b.id } else if r.members[f]?.count ?? 0 < Self.herdMost { into = f; return false }; return true }
            if into != 0 { r.join(id, .family, into) } else if let alone { let n = r.found(.family, Self.herdName(s.species, r), by: id) { $0.numbers["wild"] = 1 }; herds.insert(n); r.join(id, .family, n); r.join(alone, .family, n); r.groups[n]?.leader = id }
            return }
        guard let all = r.members[g] else { return }; if herds.contains(g), all.filter({ r.isAlive($0) }).count <= 1 { r.end(g); return }
        if r.groups[g]?.leader.map({ !r.isAlive($0) }) ?? true { if r.groups[g] != nil { r.groups[g]!.leader = all.filter { r.isAlive($0) && r.souls[$0]?.isGrown == true }.min { (r.souls[$0]!.born, $0) < (r.souls[$1]!.born, $1) } } }
        // Too many mouths: the youngest who is grown finds a place of its own.
        if all.count > Self.herdMost, s.isGrown, r.groups[g]?.leader != id, id == all.filter({ r.souls[$0]?.isGrown == true }).max(by: { (r.souls[$0]!.born, $0) < (r.souls[$1]!.born, $1) }) { r.join(id, .family, 0); if let c = Creature.of[s.species] { let d = diet(id, r); if let i = tile(near: p, 18, r, tries: 20, beyond: 9, feet: feet(s, c, r), worth: { fits(c.s.habitat, $0) ? 0.1 + Self.worth($0, d) : 0 }) { go(id, r.land.middle(i), r) } } } }
    private static func herdName(_ species: String, _ r: Realm) -> String { let first = ["Tuesday", "Back Door", "Long Lunch", "Third Rack", "Loose Cable", "Quiet", "Upstairs", "Spare", "Second Best", "Early", "Left-hand", "Borrowed"], kind = Creature.of[species]?.e.name ?? species; return "The \(r.dice.pick(first)!) \(kind) \(r.dice.pick(["Committee", "Department", "Band", "Shift", "Party"])!)" }

    // MARK: Going about

    func wander(_ v: Life, _ r: Realm) -> Pursuit { if let a = aims[v.id], a.urge == v.urge, r.time < a.until { return simd_distance(v.p, a.at) < 1 ? finish(v.id) : .going }
        if aims[v.id]?.urge == v.urge { return finish(v.id) }; let d = diet(v.id, r), leads = r.isLaw("life.herds") && r.groups[v.s[.family]]?.leader == v.id, f = feet(v.s, v.c, r)
        for _ in 0..<4 { var q = about(v.p, leads ? 11 : 6, r); if leads, let i = tile(near: v.p, 14, r, tries: 10, feet: f, worth: { keepsOff(v, $0) ? 0 : Self.worth($0, d) }) { q = r.land.middle(i) }; if let i = r.land.index(q), case let ill = Self.ill(r.land[i], f), ill < Self.unbearable, ill == 0 || r.dice.roll() > ill, !shuns(v, i, r) || !isHerded(v.s) && r.land.index(v.p).map({ r.land.owner[$0] != 0 }) == true, !isHerded(v.s) || !strays(v, to: q, r), go(v.id, q, r) { aims[v.id] = Aim(urge: v.urge, until: r.time + 6, at: q); return .going } }; return .failed }
    func follow(_ v: Life, _ r: Realm) -> Pursuit { guard r.isLaw("life.herds"), let l = r.groups[v.s[.family]]?.leader, l != v.id, let q = r.place(l), r.isAlive(l) else { return .failed }; let d = simd_distance(v.p, q); if d > 60, herds.contains(v.s[.family]) { r.join(v.id, .family, 0) }; if d < 3.5 || d > 60 { return .failed }; if let a = aims[v.id], a.urge == v.urge { if r.time > a.until { return finish(v.id) } } else { aims[v.id] = Aim(urge: v.urge, until: r.time + 8) }; let to = about(q, 1.5, r); guard let i = r.land.index(to), Self.ill(r.land[i], feet(v.s, v.c, r)) < Self.unbearable else { return finish(v.id, .failed) }; return go(v.id, to, run: d > 10, r) ? .going : finish(v.id, .failed) }
    func homeward(_ v: Life, _ r: Realm) -> Pursuit { guard let i = r.land.index(v.p), !v.c.s.biomes.contains(r.land[i].biome) else { return finish(v.id, .failed) }
        guard let a = aim(v.id, v.urge, r, { let f = feet(v.s, v.c, r); var best: Aim?, near: Float = 90; for b in v.c.s.biomes { for _ in 0..<12 { if let i = r.dice.pick(grounds[b] ?? []), Self.ill(r.land[i], f) < Self.unbearable { let q = r.land.middle(i), d = simd_distance(q, v.p); if d < near, spot(q, v.id, r) != nil { near = d; best = Aim(urge: v.urge, until: r.time + 25, at: q) } } } }; return best }) else { return .failed }; if simd_distance(v.p, a.at) < 1 { return finish(v.id) }; return go(v.id, a.at, r) ? .going : finish(v.id, .failed) }
    func flee(_ v: Life, _ r: Realm) -> Pursuit { let mine = aims[v.id].flatMap { $0.urge == v.urge ? $0 : nil }
        // From the ground itself nobody runs in a circle: off it, by the shortest way.
        if mine?.phase == 1 || mine == nil && r.land.index(v.p).map({ Self.ill(r.land[$0], feet(v.s, v.c, r)) >= Self.unbearable }) == true, case let way = shun(v, r), way != .failed { return way }
        if let a = mine { if r.time < a.until { return .going }; if r.souls[v.id] != nil { r.souls[v.id]![.safety] = max(0.6, v.s[.safety]) }; return finish(v.id) }; let from = frights[v.id] ?? about(v.p, 2, r); aims[v.id] = Aim(urge: v.urge, until: r.time + 3.5); if let q = wayOut(v, from, r) { go(v.id, q, run: true, r) } else { r.people.order(v.id, .flee(SIMD3(from, r.people.being(v.id)?.place.z ?? 0))) }
        if r.isLaw("life.herds"), v.s[.family] != 0 { for x in r.members[v.s[.family]] ?? [] where x != v.id && far(x, v.p, r) < 5 { frights[x] = from; if let safety = r.souls[x]?[.safety], safety > 0.4 { r.souls[x]?[.safety] = 0.4 } } }; return .going }
    /// Away from the teeth, but not into the fire: of a few ways out the one that hurts least and leads furthest off. Nil: every way is as bad.
    private func wayOut(_ v: Life, _ from: SIMD2<Float>, _ r: Realm) -> SIMD2<Float>? { let f = feet(v.s, v.c, r), off = v.p - from, ahead = simd_length(off) > 0.1 ? atan2(off.y, off.x) : r.dice.roll() * 2 * .pi; var out: SIMD2<Float>?, most = -Float.infinity
        for k in 0..<7 { let turn = (Float(k) - 3) * 0.4, q = v.p + SIMD2(cos(ahead + turn), sin(ahead + turn)) * 12; guard let i = r.land.index(q), fits(v.c.s.habitat, r.land[i]), spot(q, v.id, r) != nil, f.wades >= 1 || isDry(v.p, q, f.wades, r) else { continue }
            var ill = Self.ill(r.land[i], f); if let half = r.land.index((v.p + q) / 2) { ill = max(ill, Self.ill(r.land[half], f)) }; guard ill < Self.unbearable else { continue }; let n = simd_distance(q, from) - ill * 8; if n > most { most = n; out = q } }; return out }

    // MARK: Ground

    /// What feet are made for. Whoever is at home somewhere knows how to walk there.
    struct Feet { var isStony = false, isFiery = false, isFurred = false, flies = false, isFilthy = false, isHighlander = false, isEmber = false, country: [Biome] = [], air: Float = 0, wades = Float.infinity }
    func feet(_ s: Soul, _ c: Creature, _ r: Realm) -> Feet { let t = c.e.tags; func knows(_ b: Biome) -> Bool { c.s.biomes.contains(b) || s.traits.contains(Self.bornIn[Int(b.rawValue)]) }
        let isFiery = t.contains(.hot) || s.traits.contains("fireproof")
        return Feet(isStony: t.contains(.stone) || t.contains(.giant), isFiery: isFiery, isFurred: t.contains(.cold) || s.traits.contains("frostproof"), flies: t.contains(.flying) || c.s.habitat == .air || s.traits.contains("flyer"), isFilthy: t.contains(.filthy), isHighlander: knows(.rustland) || knows(.frostrack), isEmber: isFiery || knows(.emberfield), country: c.s.biomes, air: r.age.climate.warmth, wades: c.wades) }
    /// Spelling these out anew for every step of every animal is what made walking dear.
    private static let bornIn: [TraitID] = Biome.allCases.map(\.bornTrait)
    /// From here on nobody stays who can leave.
    static let unbearable: Float = 0.6
    /// Whether ground could be unbearable to anybody at all. Most could not, and then nobody needs to look at feet.
    static func isRough(_ t: Tile, _ r: Realm) -> Bool { t.fire > 0 || t.cover == .solder || t.cover == .etchant || t.biome == .emberfield || Float(t.heat) + t.biome.warmth + r.age.climate.warmth > 16 }
    /// How badly ground treats these feet, as far as an animal can tell: 0 not at all, 1 get off.
    static func ill(_ t: Tile, _ f: Feet) -> Float { if t.fire > 0, !f.isFiery { return 1 }; if f.wades < 1, t[.water] > f.wades { return 1 }; var n: Float = 0
        if !f.flies { if t.cover == .solder, !f.isFiery { return 1 }; if t.cover == .etchant { n = 0.9 }; if !f.isStony, !f.isHighlander { if t.soil == .summit { n = max(n, 0.5) } else if t.soil == .mountain { n = max(n, 0.4) } } }
        if t.biome == .emberfield, !f.isEmber { n = max(n, 0.8) }; if t.taint > 60, !f.isFilthy { n = max(n, 0.3) }
        let air = Float(t.heat) + t.biome.warmth + f.air; if air > 38, !f.isFiery, !f.country.contains(t.biome) { n = max(n, 0.5) }; if f.isFurred { if air > 16 { n = max(n, 0.7) } } else if air < -28, !f.country.contains(t.biome) { n = max(n, 0.5) }
        return n }
    /// Off whatever hurts, by the shortest way.
    func shun(_ v: Life, _ r: Realm) -> Pursuit { guard let i = r.land.index(v.p) else { return .failed }; let f = feet(v.s, v.c, r)
        guard Self.ill(r.land[i], f) >= Self.unbearable else { if let a = aims[v.id], a.urge == v.urge, a.phase == 1 { r.souls[v.id]?[.safety] = max(0.6, v.s[.safety]); return finish(v.id) }; return v.c.isTimid && frights[v.id] != nil ? flee(v, r) : .failed }
        func suits(_ t: Tile) -> Float { fits(v.c.s.habitat, t) ? 1 : 0 }
        guard let a = aim(v.id, v.urge, r, { (tile(near: v.p, 6, r, tries: 20, feet: f, worth: suits) ?? tile(near: v.p, 24, r, tries: 30, feet: f, worth: suits)).map { Aim(urge: v.urge, until: r.time + 10, at: r.land.middle($0), phase: 1) } }) else { return .failed }; return go(v.id, a.at, run: true, r) ? .going : finish(v.id, .failed) }

    // MARK: Lying up

    /// Urges that end in a hole in the ground.
    static let dens: Set<UrgeID> = ["life.burrow", "life.wintersleep", "life.warm", "life.shelter"]
    func surface(_ id: BodyID, _ r: Realm) { buried.remove(id); r.people.hide(id, false) }
    /// Under a tree or a bush if there is one within reach, else where it stands; then it sleeps, dug in or in plain sight.
    func den(_ v: Life, _ r: Realm, for seconds: Double, isHidden: Bool) -> Pursuit { if let a = aims[v.id], a.urge == v.urge, a.phase == 1, a.until <= r.time { aims[v.id] = nil }
        guard var a = aim(v.id, v.urge, r, { let i = buried.contains(v.id) ? nil : tile(near: v.p, 8, r, feet: feet(v.s, v.c, r)) { t in !fits(v.c.s.habitat, t) || t.isBuilt ? 0 : t.growth == .tree ? 1 : t.growth == .bush || t.growth == .fruit ? 0.8 : 0.2 }; return Aim(urge: v.urge, until: r.time + 10, at: i.map { r.land.middle($0) } ?? v.p) }) else { return .failed }
        if a.phase == 0 { if simd_distance(v.p, a.at) > 1.2, go(v.id, a.at, r) { return .going }; a.phase = 1; a.until = r.time + seconds; aims[v.id] = a; r.people.order(v.id, .sleep); if isHidden { buried.insert(v.id); r.people.hide(v.id, true) }; r.afflict(v.id, "asleep", for: seconds) }
        return .going }
    /// Whatever rain puts out: under a tree and into a hole. It stays in there between two naps, and comes out when it is hungry or the rain is over.
    /// A shower leaves no time to look for a tree: down where it stands.
    func shelter(_ v: Life, _ r: Realm) -> Pursuit { guard r.isRaining(over: v.p) else { surface(v.id, r); return finish(v.id) }; let isLong = r.age == .greatRain
        if let a = aims[v.id], a.urge == v.urge, a.phase == 1, a.until <= r.time { return finish(v.id) }
        if !isLong, aims[v.id]?.urge != v.urge { aims[v.id] = Aim(urge: v.urge, until: r.time + 10, at: v.p) }; return den(v, r, for: isLong ? 20 : 4, isHidden: true) }
    /// Cold right through: to a warmer patch near by, to warmer country while the legs still work, and else into a hole.
    func warm(_ v: Life, _ r: Realm) -> Pursuit { func cosy(_ t: Tile) -> Float { fits(v.c.s.habitat, t) ? max(0, 0.15 + Float(t.heat) / 100 - Float(t.frost) / 255) : 0 }
        if let a = aims[v.id], a.urge == v.urge, a.phase < 2 { return den(v, r, for: 14, isHidden: true) }
        guard let a = aim(v.id, v.urge, r, { let f = feet(v.s, v.c, r); guard let i = tile(near: v.p, 14, r, tries: 20, feet: f, worth: cosy) ?? (v.s[.warmth] > 0.25 ? tile(near: v.p, 45, r, tries: 30, beyond: 14, feet: f, worth: cosy) : nil) else { return nil }
            let q = r.land.middle(i); return Aim(urge: v.urge, until: r.time + 10 + Double(simd_distance(v.p, q)), at: q, phase: 2) }) else { return den(v, r, for: 14, isHidden: true) }
        if simd_distance(v.p, a.at) < 1.2 { r.people.order(v.id, .stay); return v.s[.warmth] > 0.8 ? finish(v.id) : .going }; return go(v.id, a.at, r) ? .going : finish(v.id, .failed) }
    /// Into the ground, or into itself, until it is quiet.
    func burrow(_ v: Life, _ r: Realm) -> Pursuit { if let a = aims[v.id], a.urge == v.urge { if r.time < a.until { return .going }; surface(v.id, r); r.souls[v.id]?[.safety] = 0.9; return finish(v.id) }; guard let i = r.land.index(v.p), !r.land[i].isBuilt, r.land[i].fire == 0 else { return .failed }
        aims[v.id] = Aim(urge: v.urge, until: r.time + 5 + Double(r.dice.roll()) * 5); buried.insert(v.id); r.people.order(v.id, .stay); r.people.hide(v.id, true); return .going }
    func gasp(_ v: Life, _ r: Realm) -> Pursuit { guard let i = r.land.index(v.p), !isWet(r.land[i]) else { return .failed }; if let w = tile(near: v.p, 6, r, tries: 30, worth: { isWet($0) ? 1 : 0 }) { r.people.order(v.id, .go(SIMD3(r.land.middle(w), r.people.being(v.id)?.place.z ?? 0), run: true)); return .going }; return .failed }
    func lured(_ v: Life, _ r: Realm) -> Pursuit { guard r.has(status: "lured", v.id), let q = lures[v.id] else { lures[v.id] = nil; return .failed }; if simd_distance(v.p, q) < 1 { return .done }; return go(v.id, q, r) ? .going : .failed }
    func rest(_ v: Life, _ r: Realm, isDeep: Bool) -> Pursuit { guard let a = aims[v.id], a.urge == v.urge else { aims[v.id] = Aim(urge: v.urge, until: r.time + 12); r.people.order(v.id, isDeep ? .sleep : .stay); return .going }; if isDeep { r.souls[v.id]?[.sleep] += 0.05; r.souls[v.id]?[.food] += 0.003 }; return r.time < a.until ? .going : finish(v.id) }

    // MARK: Quarrels

    func hear(_ t: Tiding, _ r: Realm) { switch t.event {
        case .born, .turned: if let id = t.who, let s = r.souls[id] { enrol(id, s, r) }
        case .hurt: guard let id = t.who, let by = t.other, r.isAlive(id), r.isAlive(by), id != by, let s = r.souls[id], let c = Creature.of[s.species] else { return }; if t.cause != .etch, r.souls[by]?.species == "etchblob" { r.harm(id, 3, .etch, by: by) }; if beasts[id] != nil { struck(id, by, t.amount, r); return }
            // Whoever can do the sum does not stay for the second bite.
            if c.s.isSapient { if !body(r).takesOn(id, by, r) { let safety = min(0.3, r.souls[id]?[.safety] ?? 1); r.souls[id]?[.safety] = safety }; return }
            let q = r.place(by); if c.isTimid, (creature(by, r)?.s.rank ?? 0) >= c.s.rank { frights[id] = q; r.souls[id]?[.safety] = min(0.3, s[.safety]) } else { grudge(id, by, r) }
            // A herd that stands its ground does so together.
            if r.isLaw("life.herds"), c.s.isHerd, !c.isTimid, s[.family] != 0 { for x in r.members[s[.family]] ?? [] where x != id && r.isAlive(x) && grudges[x] == nil && far(x, q ?? .zero, r) < 10 { grudge(x, by, r) } }
        case .died: guard let id = t.who, let s = r.souls[id] else { return }; ended(id, s, t, r); last(s, t, r)
            if t.cause == .age, !r.isAlive(id), let kind = Lore.species[s.species]?.reborn, let p = t.at { r.create(kind, at: p) }
        case .killed: guard let by = t.other, let k = r.souls[by], let id = t.who, let o = r.souls[id], let prey = Lore.species[o.species] else { return }
            // Somebody with a village brings the hide home.
            if k[.village] != 0, !prey.isSapient, r.groups[k[.village]] != nil { for (good, count) in prey.drops { r.groups[k[.village]]!.goods[good, default: 0] += count } }
            // Its own kind saw who it was, and knows where that one lives.
            if k[.village] != 0, k.species != o.species, let c = Creature.of[o.species], c.e.urges["life.raid"] ?? 0 > 0, let p = t.at { r.people.near(p, 14) { b in if b.id != id, !b.isDead, r.souls[b.id]?.species == o.species { r.feel(b.id, for: by, -0.6) }; return true } }

        case .ruined: if case let .structure(x)? = t.subject, Self.ownMarks.contains(t.word) {
            guard let mark = r.structures[x], mark.health <= 0 else { return }
            r.vanish(x); return
        }
            // What hatched from it knows who pulled it down.
            if case let .structure(x)? = t.subject, let by = t.who, r.souls[by]?[.village] ?? 0 != 0 { for b in r.souls.keys where b != by && r.souls[b]?.maker == x { r.feel(b, for: by, -0.7) } }
            // A house fallen in gives up its rats.
            if let p = t.at, census["rat"] ?? 0 < 60, r.dice.roll() < 0.4 { for k in 0..<2 { r.create("rat", at: about(p, 1.5, r), shape: { $0.sex = k == 0 ? .female : .male }) } }
        default: break } }
    /// Below this whoever can lose heart has had enough, and whoever only wanted to be right has been.
    private static let beaten: Float = 0.35, flights: Set<UrgeID> = ["body.flee", "gifts.flee", "life.flee", "life.burrow"]
    private func health(_ id: BodyID, _ r: Realm) -> Float { r.people.being(id)?.health ?? 0 }
    /// The dead and the raving neither tire nor take a hint.
    private func hasHeart(_ v: Life) -> Bool { !v.c.e.tags.contains(.undead) && v.s.statuses["mindless"] == nil && v.s.statuses["mad"] == nil }
    private func isRunning(_ id: BodyID, _ r: Realm) -> Bool { r.souls[id].map { $0.statuses["afraid"] != nil || Self.flights.contains($0.urge) } ?? false }
    /// On the ground, and who put it there is satisfied.
    private func isDown(_ x: BodyID, by id: BodyID, _ r: Realm) -> Bool { r.lastBlow[x]?.by == id && r.has(status: "stunned", x) }
    private func heals(_ v: Life) -> Bool { v.c.e.urges["life.heal"] != nil }
    private func isFoul(_ x: BodyID, _ r: Realm) -> Bool { r.has(x, tag: .undead) || r.has(x, tag: .monster) }
    private func calm(_ id: BodyID, _ r: Realm) { grudges[id] = nil; r.part(GiftsDomain.self).fights[id] = nil; r.cure(id, "angry"); r.cure(id, "fighting") }
    /// Had enough: away from there, and nobody is followed.
    private func retreat(_ v: Life, from q: SIMD2<Float>, _ r: Realm) -> Pursuit { calm(v.id, r); frights[v.id] = q; aims[v.id] = Aim(urge: v.urge, until: r.time + 5, phase: 2)
        if let out = wayOut(v, q, r) { go(v.id, out, run: true, r) } else { r.people.order(v.id, .flee(SIMD3(q, r.people.being(v.id)?.place.z ?? 0))) }; return .going }
    func grudge(_ id: BodyID, _ by: BodyID, _ r: Realm) { grudges[id] = (by, r.time + 9); r.afflict(id, "angry", for: 9) }
    func defend(_ v: Life, _ r: Realm) -> Pursuit { if let a = aims[v.id], a.urge == v.urge, a.phase == 2 { return r.time < a.until ? .going : finish(v.id) }
        guard r.has(status: "angry", v.id), beasts[v.id] == nil else { grudges[v.id] = nil; return .failed }
        // Angry at nobody in particular: whoever it likes least will do, until that one has felt it.
        guard let g = grudges[v.id] else { let isPeace = r.isLaw("life.peace"); return quarrel(v, r, sight: 9, isPetty: true) { [self] x, o in isPeace && Lore.species[o.species]?.isSapient == true ? 0 : max(0, -0.2 - liking(v.id, x, r)) } }
        // The one it was angry at is dead or gone, and the anger with it.
        guard g.until > r.time, r.isAlive(g.who), let q = r.place(g.who), simd_distance(q, v.p) < 16 else { calm(v.id, r); return .done }
        // Whoever mends people does not break them: it takes itself elsewhere.
        if hasHeart(v) { if health(v.id, r) < Self.beaten || heals(v) && !isFoul(g.who, r) { return retreat(v, from: q, r) }
            // Whoever runs has understood. And those who were not hit themselves only came to show that there are many of them.
            if isRunning(g.who, r) || isDown(g.who, by: v.id, r) || health(g.who, r) < 0.4 && r.lastBlow[v.id]?.by != g.who { calm(v.id, r); return .done } }
        if simd_distance(v.p, q) > 1, v.c.shot == nil, !go(v.id, q, run: true, r) { return .failed }; r.people.order(v.id, .attack(g.who)); strike(v, g.who, r); return r.isAlive(g.who) ? .going : .done }
    /// Goes for whoever scores highest by nearness and dislike, until that one runs or it has had enough itself. A petty one is settled once the other has felt it, unless it hates; whoever would not survive being hit is only charged at.
    func quarrel(_ v: Life, _ r: Realm, sight: Float, seconds: Double = 10, isPetty: Bool = false, _ dislike: (BodyID, Soul) -> Float) -> Pursuit { let heart = hasHeart(v); if let a = aims[v.id], a.urge == v.urge, a.phase == 2 { return r.time < a.until ? .going : finish(v.id) }
        guard let a = aim(v.id, v.urge, r, { var out: BodyID?, most: Float = 0; r.people.near(v.p, sight) { b in if b.id != v.id, !b.isDead, let o = r.souls[b.id], !o.isEgg { let n = dislike(b.id, o) * (1.2 - simd_distance(SIMD2(b.place.x, b.place.y), v.p) / sight); if n > most, !(heart && isRunning(b.id, r)) { most = n; out = b.id } }; return true }; return out.map { Aim(urge: v.urge, until: r.time + seconds, who: $0) } }), let x = a.who else { return .failed }
        guard r.isAlive(x), let q = r.place(x), simd_distance(q, v.p) < sight * 2 else { return finish(v.id) }
        if heart { if health(v.id, r) < Self.beaten { return retreat(v, from: q, r) }; let like = isPetty ? liking(v.id, x, r) : 0
            // The blows of the quarrel itself are no reason to hate.
            let isMild = isPetty && like + (v.s.bruises?[x] ?? 0) > -0.6
            // It knows its own weight, and that is no less on an empty stomach.
            let blow = max(r.stats(v.id)[.damage], Stats.plain[.damage] + (v.c.e.add[.damage] ?? 0))
            // Two rounds, and in each the jaws and the body both hit.
            let isFrail = isMild && health(x, r) * r.stats(x)[.health] <= blow * 4, hasFelt = isMild && r.lastBlow[x]?.by == v.id && (isFrail || health(x, r) < 0.7 || isDown(x, by: v.id, r)), isBluff = isFrail && !hasFelt && simd_distance(q, v.p) < 2
            if isBluff { r.afflict(x, "afraid", for: 4); if r.has(x, tag: .person) { r.cheer(x, -0.05, "It stopped right in front of me. I have understood.") } }
            if isRunning(x, r) || hasFelt || isBluff { calm(v.id, r)
                // That settles it between these two, until one of them starts again.
                if isPetty, like < -0.2 { r.feel(v.id, for: x, -0.2 - like) }; return finish(v.id) }
            // Up to there it only runs at it. The body would hit as soon as it is told to attack.
            if isFrail { return go(v.id, q, run: true, r) ? .going : finish(v.id, .failed) } }
        if simd_distance(q, v.p) > (v.c.shot == nil ? 1 : 6), !go(v.id, q, run: true, r) { return finish(v.id, .failed) }; r.people.order(v.id, .attack(x)); strike(v, x, r); return .going }
    func feud(_ v: Life, _ r: Realm, _ sight: Float) -> Pursuit { let isPeace = r.isLaw("life.peace"), isWhole = isFit(v, r), isHealer = heals(v)
        // Whoever lives on grass wants room, not a fight: only what comes close. And nobody big minds what it could step on, unless the two are old enemies.
        let reach = v.c.s.diet.contains(.grass) && !v.c.s.diet.contains(.meat) ? min(sight, 5) : sight
        return quarrel(v, r, sight: reach, isPetty: true) { [self] x, o in guard isWhole, let k = Creature.of[o.species], k.s.rank <= v.c.s.rank + 2, k.s.rank + 4 > v.c.s.rank || v.c.foes.contains(o.species), !(isPeace && k.s.isSapient) else { return 0 }
        // Whoever mends people frowns at some of them, and fights only what cannot be mended.
        if isHealer, !k.e.tags.contains(.undead), !k.e.tags.contains(.monster) { return 0 }; let n = liking(v.id, x, r); guard n < -0.4 else { return 0 }
        // Not liking the look of somebody is no reason to go into a village full of them.
        if n + (v.s.bruises?[x] ?? 0) > -0.6, let i = r.place(x).flatMap(r.land.index), r.land.owner[i] != 0, r.land.owner[i] != v.s[.village] { return 0 }
        return -n } }
    /// Nobody starts anything with a leg missing.
    private func isFit(_ v: Life, _ r: Realm) -> Bool { !hasHeart(v) || health(v.id, r) > 0.5 }
    /// Into a village, for somebody it has a score to settle with or for something that lies there, and out again. Without either it has no business there.
    func raid(_ v: Life, _ r: Realm) -> Pursuit { guard !r.isLaw("life.peace") else { return finish(v.id, .failed) }
        // Done or beaten: on the way out.
        if let a = aims[v.id], a.urge == v.urge, a.phase >= 2 { return r.time < a.until && !(a.phase == 3 && simd_distance(v.p, a.at) < 3) ? .going : finish(v.id) }
        guard let a = aim(v.id, v.urge, r, { isFit(v, r) ? grievance(v, r) ?? errand(v, r) : nil }) else { return .failed }
        if let x = a.who { guard r.isAlive(x), let q = r.place(x) else { return finish(v.id) }; if !isFit(v, r) || isOutdone(v, r) { return retreat(v, from: q, r) }
            if simd_distance(q, v.p) > 9 { return go(v.id, q, run: true, r) ? .going : finish(v.id, .failed) }; return quarrel(v, r, sight: 14, isPetty: true) { _, _ in 0 } }
        if !isFit(v, r) || isOutdone(v, r) { return retreat(v, from: a.at, r) }
        let g = Ref(a.tile); guard let town = r.groups[g], town.ended == nil, let good = wanted(v, town) else { return leave(v, a.at, r) }
        if simd_distance(a.at, v.p) > 2 { return go(v.id, a.at, r) ? .going : finish(v.id, .failed) }
        if a.phase == 0 { aims[v.id]!.phase = 1; aims[v.id]!.next = r.time + 2; r.people.order(v.id, .stay); return .going }; if r.time < a.next { return .going }
        let n = min(3, town.goods[good] ?? 0); if n > 0 { r.groups[g]!.goods[good]! -= n; if good.isFood { ate(v.id, 0.5, good, r) } else { r.souls[v.id]!.loot += n } } else { let coins = min(10, town.money); r.groups[g]!.money -= coins; r.souls[v.id]!.money += coins; r.souls[v.id]!.loot += 1 }
        r.tell(Tiding(.stole, town.leader, by: v.id, at: a.at, amount: Float(max(1, n)), word: good.rawValue, subject: .group(g))); return leave(v, a.at, r) }
    /// Whoever hurt it, its own kind or its nest.
    private func grievance(_ v: Life, _ r: Realm) -> Aim? { guard hasHeart(v) else { return nil }; var who: BodyID?, near: Float = 50
        for (x, n) in v.s.feelings where n <= -0.5 && r.isAlive(x) && r.souls[x]?[.village] ?? 0 != 0 { let d = far(x, v.p, r); if d < near || d == near && who.map({ x < $0 }) ?? false { near = d; who = x } }
        return who.map { Aim(urge: v.urge, until: r.time + 20 + Double(near), who: $0) } }
    private func errand(_ v: Life, _ r: Realm) -> Aim? { guard !v.c.wants.isEmpty else { return nil }; var best: Group?, near: Float = 50
        for g in r.groups.values where g.kind == .village && g.ended == nil && g.id != v.s[.village] { let d = simd_distance(g.middle, v.p); if d < near || d == near && best.map({ g.id < $0.id }) ?? false, wanted(v, g) != nil { near = d; best = g } }
        return best.map { Aim(urge: v.urge, until: r.time + 20 + Double(near), at: $0.middle, tile: Int($0.id)) } }
    /// What of this it would carry off now. Whoever eats it must be hungry; of the rest there is such a thing as enough.
    private func wanted(_ v: Life, _ g: Group) -> Good? { v.c.wants.first { k in guard k.isFood ? v.s[.food] < 0.5 : v.s.loot < 6 else { return false }; return g.goods[k] ?? 0 > 0 || k == .gold && g.money >= 5 } }
    /// An animal somebody else feeds, led off while nobody of theirs looks.
    func rustle(_ v: Life, _ r: Realm) -> Pursuit { guard !r.isLaw("life.peace"), isFit(v, r) else { return finish(v.id, .failed) }
        if let a = aims[v.id], a.urge == v.urge, a.phase >= 2 { return r.time < a.until && simd_distance(v.p, a.at) > 3 && go(v.id, a.at, r) ? .going : finish(v.id) }
        guard let a = aim(v.id, v.urge, r, { nearest(v.id, 30, r) { x, o in o.keeper != nil && o.keeper != v.s[.village] && o.owner != v.id && r.regard(v.id, x) > -0.5 }.map { Aim(urge: v.urge, until: r.time + 30, who: $0) } }), let x = a.who, r.isAlive(x), let q = r.place(x), let village = r.souls[x]?.keeper, village != v.s[.village] else { return finish(v.id, .failed) }
        if isOutdone(v, r) { return retreat(v, from: q, r) }; let d = simd_distance(q, v.p)
        // Nobody leads a sheep past its shepherd.
        if d < 9 { var isWatched = false; r.people.near(q, 6) { b in if b.id != v.id, !b.isDead, let o = r.souls[b.id], o[.village] == village, o.isGrown, o.statuses["asleep"] == nil, r.has(b.id, tag: .person) { isWatched = true }; return !isWatched }; if isWatched { return finish(v.id, .failed) } }
        if d > 1.5 { return go(v.id, q, r) ? .going : finish(v.id, .failed) }; rustled(x, by: v, r)
        let off: SIMD2<Float> = v.p - (r.groups[village]?.middle ?? q), l = simd_length(off), way: SIMD2<Float> = l > 0.1 ? off / l : [1, 0], away: SIMD2<Float> = v.p + way * 25, home: SIMD2<Float>? = v.s[.village] != 0 ? r.part(TownsDomain.self).fold(of: v.s[.village], r) : r.structures[v.s.maker]?.middle
        aims[v.id] = Aim(urge: v.urge, until: r.time + 60, at: home ?? away, phase: 3); return go(v.id, home ?? away, r) ? .going : finish(v.id) }
    /// More guards about than it can take on.
    private func isOutdone(_ v: Life, _ r: Realm) -> Bool { guard hasHeart(v) else { return false }; var might: Float = 0
        func isGuard(_ o: Soul) -> Bool { if o.statuses["sentry"] != nil || o.job == "soldier" || o.office == "captain" || o.owner != nil && Lore.species[o.species]?.isFaithful == true { return true }; return (Creature.of[o.species]?.e.urges["life.guard"] ?? 0) > 0 }
        r.people.near(v.p, 7) { b in guard b.id != v.id, !b.isDead, let o = r.souls[b.id], o.statuses["asleep"] == nil, o[.village] != v.s[.village], isGuard(o) else { return true }; might += r.stats(b.id)[.health] * b.health; return true }
        return might > r.stats(v.id)[.health] * health(v.id, r) }
    private func leave(_ v: Life, _ q: SIMD2<Float>, _ r: Realm) -> Pursuit { let home = r.structures[v.s.maker]?.middle, d = v.p - q, out = home ?? q + (simd_length(d) > 0.1 ? simd_normalize(d) : SIMD2(1, 0)) * 20
        aims[v.id] = Aim(urge: v.urge, until: r.time + 12, at: out, phase: 3); if !go(v.id, out, run: true, r) { r.people.order(v.id, .flee(SIMD3(q, r.people.being(v.id)?.place.z ?? 0))) }; return .going }
    /// Goes after what burns: dry grass, woods, standing corn nobody owns. What it lights it lives on.
    func kindle(_ v: Life, _ r: Realm) -> Pursuit { guard r.age != .greatRain, let a = aim(v.id, v.urge, r, { let f = feet(v.s, v.c, r)
            return tile(near: v.p, 24, r, tries: 24, feet: f) { t in guard t.fire == 0, t.water < 30, t.frost < 60, !t.isBuilt else { return 0 }; switch t.growth { case .tree: return 1; case .bush, .wheat: return 0.7; case .grass: return 0.4; default: return 0 } }.flatMap { r.land.owner[$0] == 0 ? Aim(urge: v.urge, until: r.time + 20, at: r.land.middle($0), tile: $0) : nil } }) else { return .failed }
        if simd_distance(a.at, v.p) > 1.6 { return go(v.id, a.at, r) ? .going : finish(v.id, .failed) }; r.land.edit(a.tile) { $0[.fire] = max($0[.fire], 0.6); $0.isTouched = true }; ate(v.id, 0.5, .wood, r); return finish(v.id) }
    func ambush(_ v: Life, _ r: Realm) -> Pursuit { guard var a = aims[v.id], a.urge == v.urge else { aims[v.id] = Aim(urge: v.urge, until: r.time + 14); r.people.order(v.id, .stay); return .going }; if r.time > a.until { return finish(v.id) }; if a.phase == 2 { return .going }; let d = diet(v.id, r)
        // Whoever is too big to swallow and treads on it is bitten once. Then it is time to be somewhere else. Only a monster stays to finish.
        if a.who == nil, !v.c.e.tags.contains(.monster), !r.isLaw("life.peace"), let x = nearest(v.id, 1.1, r, { [self] x, o in !isBeast(o) && !isPrey(x, o, v, d, r) && liking(v.id, x, r) < -0.35 }), let q = r.place(x), strike(v, x, r, 2.5) {
            let like = liking(v.id, x, r); if like < -0.2 { r.feel(v.id, for: x, -0.2 - like) }; return retreat(v, from: q, r) }
        if a.who == nil { a.who = nearest(v.id, 2.4, r) { x, o in isPrey(x, o, v, d, r) || (v.c.e.tags.contains(.monster) && v.s[.food] < 0.8 && !r.isLaw("life.peace") && !isBeast(o) && liking(v.id, x, r) < -0.35) }; guard let x = a.who else { return .going }; ready[v.id] = 0; r.people.order(v.id, .attack(x)); strike(v, x, r, 2.5); a.until = r.time + 5; aims[v.id] = a }
        guard let x = a.who, let q = r.place(x) else { return finish(v.id) }; if !r.isAlive(x) { ate(v.id, 0.6, .meat, by: x, r); return finish(v.id) }; if far(v.id, q, r) > 5 { return finish(v.id) }; go(v.id, q, run: true, r); strike(v, x, r); return .going }

    // MARK: Children

    /// Somebody of the other sex who is no relation: one of those here, one further off, or the last of its kind wherever it is.
    func mate(_ v: Life, _ r: Realm) -> Pursuit { guard r.isLaw("life.births"), v.s.isGrown, census[v.s.species] ?? 0 < v.c.s.limit, !v.s.isEgg else { return .failed }; let isAlone = v.c.s.birth == .budding || v.c.s.birth == .division || v.c.s.birth == .spores, isMother = v.s.sex == .female
        guard let a = aim(v.id, v.urge, r, { guard isAlone || !isMother || body(r).mayBear(v.id, r), isHerded(v.s) ? mayHaveYoung(v, r) : feeds(v, r) else { return nil }; if isAlone { return Aim(urge: v.urge, until: r.time + 12) }
            func suits(_ x: BodyID, _ o: Soul) -> Bool { o.species == v.s.species && o.isGrown && !o.isEgg && o.sex != v.s.sex && o[.food] > 0.45 && !BodyDomain.isKin(v.id, x, r) && (isMother || body(r).mayBear(x, r)) }
            let close = nearest(v.id, 9, r, suits) ?? nearest(v.id, 25, r, suits), other = close != nil || isHerded(v.s) ? close : few[v.s.species]?.filter { x in x != v.id && r.isAlive(x) && r.souls[x].map { suits(x, $0) } ?? false }.min { (far($0, v.p, r), $0) < (far($1, v.p, r), $1) }
            return other.map { Aim(urge: v.urge, until: r.time + 12 + Double(min(200, far($0, v.p, r))), who: $0) } }) else { return .failed }
        if isAlone { if body(r).mayBear(v.id, r) { body(r).bear(v.id, nil, r); return finish(v.id) }; return finish(v.id, .failed) }
        guard let x = a.who, let q = r.place(x), r.isAlive(x) else { return finish(v.id, .failed) }; if simd_distance(v.p, q) > 1.4 { return go(v.id, q, r) ? .going : finish(v.id, .failed) }; let mum = isMother ? v.id : x, dad = mum == x ? v.id : x; guard body(r).mayBear(mum, r) else { return finish(v.id, .failed) }
        body(r).bear(mum, dad, r); if !isMother { r.souls[x]?.rests["life.mate"] = r.time + 40 }; return finish(v.id) }
    /// Whether this place has enough for one more of them: what stands here would last everybody who eats it a year, or there is a head of game for every hunter.
    func feeds(_ v: Life, _ r: Realm) -> Bool { let d = diet(v.id, r), green = d.intersection(Creature.browse), hunts = d.meets([.meat, .insects]), reach: Float = 12; var food: Float = 0, mouths: Float = 0, rivals = 0, game = 0
        if !green.isEmpty { for _ in 0..<16 { if let i = r.land.index(about(v.p, reach, r)) { food += Self.worth(r.land[i], d) } } }
        r.people.near(v.p, reach) { b in guard !b.isDead, let o = r.souls[b.id], !o.isEgg, let k = Creature.of[o.species] else { return true }; if o.species == v.s.species { rivals += 1 } else if hunts, isPrey(b.id, o, v, d, r) { game += 1 }; if k.s.diet.meets(green) { mouths += Self.appetite(r.stats(b.id)[.mass]) }; return true }
        if !green.isEmpty, food / 16 * (2 * reach) * (2 * reach) >= mouths / 2 { return true }; if hunts, game >= rivals { return true }
        if d.contains(.fish), let i = tile(near: v.p, reach, r, tries: 20, worth: { isWet($0) ? 1 : 0 }) { return r.part(TownsDomain.self).hasFish(at: r.land.middle(i)) }
        // What the rest live on cannot be counted; they need elbow room.
        return green.isEmpty && !hunts && rivals <= 11 }
}
