import simd
import VoxelEngine
import WorldSim

// Makes, love's consequences, growing up and the end of it.
extension BodyDomain {
    // MARK: Makes
    /// Works out a make whenever its genes or traits are not what they were.
    func settle(_ g: Ref, _ r: Realm) { guard let x = r.groups[g], var m = x.make, x.ended == nil, let k = Lore.species[m.species] else { return }
        if m.genes.isEmpty { m.genes = BodyGenes.weave(k, &r.dice, isScrambled: r.isLaw("body.scramble")); r.groups[g]!.make = m }
        if let w = settled[g], w.traits == x.traits, w.genes == m.genes { return }
        // The land may have left its mark on it before it had a nature; the mark stays, the nature comes first.
        if settled[g] == nil, Self.isHollow(x.traits) { var t = Self.nature(k, r.land.index(x.middle).map { r.land[$0].biome } ?? .none, r); for mark in x.traits.sorted() { Self.add(mark, to: &t) }; r.groups[g]!.traits = t }
        let traits = r.groups[g]!.traits, now = BodyGenes.sum(m.genes, r.plan.seed); var base = Stats(); for n in BodyGenes.natural(k) { for (s, v) in BodyGenes.gene[n]!.add { base[s] += v } }
        func only(_ s: Stats) -> [Stat: Float] { var d: [Stat: Float] = [:]; for k in Stat.allCases where abs(s[k]) > 1e-4 { d[k] = s[k] }; return d }
        var plus = now.all; plus.all -= base.all; m.add = only(plus); m.his = only(now.his); m.hers = only(now.hers)
        let changed = settled[g]?.traits.symmetricDifference(traits)
        if changed?.contains(where: { BodyMakes.diet[$0] != nil }) ?? true {
            let eats = traits.compactMap { BodyMakes.diet[$0] }; if !eats.isEmpty || changed != nil { m.diet = eats.reduce(k.diet.intersection([.souls])) { $0.union($1) } }
        }
        if changed?.contains(where: { BodyMakes.cap[$0] != nil }) ?? true { m.limit = traits.compactMap { BodyMakes.cap[$0] }.max() ?? k.limit }
        r.groups[g]!.make = m; settled[g] = (traits, m.genes); for id in r.members[g] ?? [] { r.renew(id) } }

    /// At most a mark or two from the land, and nothing about how many there are: nobody ever worked out what these are.
    static func isHollow(_ t: Set<String>) -> Bool { t.count <= 3 && t.allSatisfy { BodyMakes.cap[$0] == nil } }
    /// What a kind's first make is like on this ground.
    static func nature(_ k: Species, _ ground: Biome, _ r: Realm) -> Set<String> { var t = Set<String>()
        t.insert(BodyMakes.caps.min { abs($0.most - k.limit) < abs($1.most - k.limit) }!.id); var left = k.diet; if left.isSuperset(of: .all) { t.insert("eatsall"); left.subtract(.all) }; if left.isSuperset(of: .plants) { t.insert("eatsplants"); left.subtract(.plants) }
        for d in BodyMakes.diets where !["eatsall", "eatsplants"].contains(d.id) && !left.isDisjoint(with: d.diet) { t.insert(d.id) }
        if !k.diet.subtracting([.sunlight, .current, .dreams, .souls]).isEmpty { t.insert("stomach") }; if k.isSapient { t.formUnion(["reason", "memory", "feeling", "speech"]) } else if k.rank > 1 { t.formUnion(["memory", "feeling"]) }
        switch k.birth { case .live: t.formUnion(["pairs", "carries", k.isSapient ? "carry3" : k.rank < 3 ? "carry1" : "carry2"]); case .eggs: t.formUnion(["pairs", "lays", k.habitat == .water ? "eggroe" : BodyMakes.eggs[Int(Dice.hash(r.plan.seed, UInt64(k.kind.rawValue)) % UInt64(BodyMakes.eggs.count))].id]); case .spores: t.insert("spores"); case .budding: t.insert("budding"); case .division: t.insert("division"); case .made, .none, .pattern: break }
        if k.habitat == .water { t.insert("aquatic") }; if let h = BodyMakes.homely.first(where: { $0.biome == ground || k.biomes == [$0.biome] }) { t.insert(h.id) }
        if k.isSapient || r.dice.roll() < 0.35, let c = r.dice.pick(BodyMakes.coats.filter { $0.biome == ground }) { t.insert(c.id) }
        if r.isLaw("body.oddmakes") {
            let options = Lore.all(.make).filter { ["Strange body", "Talents", "Trouble", "Ways", "Ground", "How it is born"].contains($0.group) }
            for _ in 0..<2 { if let e = r.dice.pick(options), Float(e.rarity.rawValue) <= r.dice.roll() * 4 { add(e.id, to: &t) } }
        }
        for c in k.customs[.make] ?? [] { add(c, to: &t) }; return t }
    private static func add(_ id: String, to t: inout Set<String>) { t.subtract(Lore.find(.make, id)?.against ?? []); t.insert(id) }

    func newMake(_ species: String, by id: BodyID?, at p: SIMD2<Float>, _ r: Realm) -> Ref { let k = Lore.species[species]!, n = r.groups.values.reduce(0) { $0 + ($1.make?.species == species ? 1 : 0) }, order = ["First", "Second", "Third", "Fourth", "Fifth", "Sixth", "Seventh", "Eighth", "Ninth", "Tenth"], title = Lore.find(.species, species)?.name ?? species
        let traits = Self.nature(k, r.land.index(p).map { r.land[$0].biome } ?? .none, r), genes = BodyGenes.weave(k, &r.dice, isScrambled: r.isLaw("body.scramble")), colour = UInt32(r.dice.below(0xFFFFFF)) | 0x404040
        let g = r.found(.make, "\(title), \(n < order.count ? order[n].lowercased() : "\(n + 1)th") pressing", by: id) { $0.middle = p; $0.traits = traits; $0.banner.colour = colour; $0.make = Make(species: species, diet: k.diet); $0.make!.genes = genes }; settle(g, r); return g }
    /// The living make of its kind whose people are nearest.
    func make(of species: String, near p: SIMD2<Float>, within d: Float, _ r: Realm) -> Ref? { var best: (Ref, Float)?; for (g, x) in r.groups where x.ended == nil && x.make?.species == species {
            for m in (r.members[g] ?? []).prefix(60) { if let q = r.place(m) { let gap = simd_distance_squared(p, q); if gap < d * d, gap < (best?.1 ?? .infinity) || gap == best?.1 && g < (best?.0 ?? .max) { best = (g, gap) } } } }; return best?.0 }
    /// Somebody without a line of descent joins their kin or begins one.
    func welcome(_ id: BodyID, _ r: Realm) { guard let s = r.souls[id], let p = r.place(id), Lore.species[s.species] != nil else { return }
        let kin = r.groups.values.filter { $0.ended == nil && $0.make?.species == s.species }.map(\.id), g = make(of: s.species, near: p, within: 22, r) ?? (kin.count >= 6 ? make(of: s.species, near: p, within: .infinity, r) : nil) ?? kin.sorted().first { r.members[$0]?.isEmpty ?? true } ?? newMake(s.species, by: id, at: p, r)
        r.join(id, .make, g); let x = r.groups[g]!; for t in x.make?.newborn.sorted() ?? [] { r.gain(id, t) }
        if s.mother == nil { r.souls[id]!.traits = drawn(from: r.souls[id]!.traits, 1, r); if r.souls[id]!.favouriteFood == nil { r.souls[id]!.favouriteFood = favourite(id, r) } }; r.renew(id) }
    private func favourite(_ id: BodyID, _ r: Realm) -> Good? { let d = r.diet(id); return r.dice.pick(Good.allCases.filter { BodyFoods.worth[$0.rawValue] != nil && $0 != .manure && BodyFoods.suits($0, d) }) }

    // MARK: Traits of somebody new
    private static let inborn = Lore.all(.trait).filter { $0.inborn > 0 }
    /// Whether a trait goes with these, whichever of the two names the other as its opposite.
    static func fits(_ t: TraitID, _ all: Set<TraitID>) -> Bool { guard !all.contains(t), let e = Lore.find(.trait, t) else { return false }; return !e.against.contains { all.contains($0) } && !all.contains { Lore.find(.trait, $0)?.against.contains(t) ?? false } }
    private func drawn(from: Set<TraitID>, _ much: Float, _ r: Realm) -> Set<TraitID> { var t = from; for e in Self.inborn where r.dice.roll() < e.inborn * much && Self.fits(e.id, t) { t.insert(e.id) }; return t }

    // MARK: Having children
    static func most(_ id: BodyID, _ r: Realm) -> Int { max(0, Int(r.stats(id)[.fertility] * 5 + 0.5)) }
    /// People go by what the past year put on the table, as long as they are not hungry this minute. An animal goes by today.
    private func isFed(_ s: Soul, _ k: Species) -> Bool { k.isSapient ? s[.food] >= 0.35 && (s.nutrition ?? s[.food]) >= 0.4 : s[.food] >= 0.5 }
    /// Whether somebody could have a child now.
    public func mayBear(_ id: BodyID, _ r: Realm) -> Bool { guard r.isAlive(id), let s = r.souls[id], s.isGrown, !s.isEgg, let k = Lore.species[s.species], k.birth != .made, k.birth != .none, k.birth != .pattern, isFed(s, k), r.isLaw(k.isSapient ? "body.births" : "body.littleones"), !["afterglow", "pregnant", "budding", "rooting"].contains(where: { r.has(status: $0, id) }), more[id]?.due == nil else { return false }
        // A full belly is not enough while the village starves: that child would eat what the others lack.
        if k.isSapient, r.groups[s[.village]]?.numbers["famine"] != nil { return false }
        guard s.turnsBack == nil, s.children - (more[id]?.buried ?? 0) < Self.most(id, r), r.years - s.born < Double(r.stats(id)[.lifespan]) * 0.75, crowd[s.species, default: 0] < k.limit, r.souls.count < 23_000 else { return false }
        if let m = r.groups[s[.make]], let x = m.make, (r.members[m.id] ?? []).count >= x.limit { return false }
        return true }
    /// Two have got together, or one alone has. Some makes need time: then nothing comes back and the young arrive by themselves.
    @discardableResult public func bear(_ mother: BodyID, _ father: BodyID?, _ r: Realm) -> [BodyID] { guard mayBear(mother, r), let s = r.souls[mother], let k = Lore.species[s.species] else { return [] }; let make = r.groups[s[.make]]?.traits ?? [], full = Float(crowd[s.species, default: 0]) / Float(max(1, k.limit))
        if let f = father { guard f != mother, r.isAlive(f), let x = r.souls[f], x.isGrown, !x.isEgg, x.turnsBack == nil, r.stats(f)[.fertility] > 0, !Self.isKin(mother, f, r) else { return [] } }
        // The fuller the world, the longer they wait before the next.
        let rest = Self.grownAt(Double(r.stats(mother)[.lifespan])) * 0.12 * Double(1 + 3 * full) * Realm.year; if !make.contains("carries") || make.contains("lays") { r.afflict(mother, "afterglow", for: rest) }; if let f = father { r.afflict(f, "afterglow", for: 20) }
        r.souls[mother]![.food] -= 0.15; r.tell(Tiding(.mated, mother, by: father, at: r.place(mother)))
        // The due date, not a second expiry racing the rota, ends gestation. Pregnancy excludes afterglow.
        let n = brood(mother, r); func wait(_ kind: Due, _ status: StatusID, _ months: Double) { crowd[s.species, default: 0] += 1; more[mother, default: More()].due = r.time + months * Realm.month; more[mother]!.kind = kind; more[mother]!.sire = father; more[mother]!.lastBirth = r.time + rest; r.afflict(mother, status, for: 0) }
        if father == nil { if make.contains("spores") { return young(mother, nil, n + 1, r) }; if make.contains("budding") { wait(.bud, "budding", 6); return [] }; if make.contains("rooting") { wait(.root, "rooting", 3); return [] }
            if make.contains("division") { r.harm(mother, r.stats(mother)[.health] * (r.people.being(mother)?.health ?? 1) * 0.4, .hand); r.souls[mother]?[.food] *= 0.5; return young(mother, nil, 1, r) } }
        if make.contains("lays") { let eggs = young(mother, father, n, r, isEgg: true); if !eggs.isEmpty { r.afflict(mother, "brooding", for: 15) }; return eggs }
        if make.contains("carries") { wait(.belly, "pregnant", make.compactMap { BodyMakes.months[$0] }.max() ?? 6); return [] }
        return young(mother, father, n, r) }
    private func brood(_ id: BodyID, _ r: Realm) -> Int { let l = r.stats(id)[.litter]; return max(1, Int(l) + (r.dice.roll() < l - Float(Int(l)) ? 1 : 0) + (r.dice.roll() < 0.02 ? 1 : 0)) }
    /// Whether carried to term or not, release the one reserved place and keep the original rest date.
    @discardableResult func finishPregnancy(_ id: BodyID, _ r: Realm) -> Bool {
        more[id]?.due = nil; more[id]?.sire = nil; more[id]?.carriedOn = nil
        if let species = r.souls[id]?.species { crowd[species] = max(0, (crowd[species] ?? 0) - 1) }
        guard r.has(status: "pregnant", id) else { return false }
        r.cure(id, "pregnant")
        if let until = more[id]?.lastBirth, until > r.time { r.afflict(id, "afterglow", for: until - r.time) }
        return true
    }
    /// The time has come.
    func arrive(_ id: BodyID, _ kind: Due, _ sire: BodyID?, _ r: Realm) { if kind == .bud || kind == .root, let species = r.souls[id]?.species { crowd[species] = max(0, (crowd[species] ?? 0) - 1) }; switch kind {
        case .egg: hatch(id, r)
        case .belly:
            let promised = more[id]?.carriedOn == true
            guard finishPregnancy(id, r) else { return }
            let born = young(id, sire, brood(id, r), r)
            if let child = born.first { atCradle(child, mother: id, father: sire, promised: promised, r) }
            r.harm(id, r.stats(id)[.health] * 0.05, .hand)
            if born.contains(where: r.isAlive) { muse(id, "birth", r); if let sire, sire != id { muse(sire, "birth", r) } }
        case .bud: guard r.has(status: "budding", id) else { return }; r.cure(id, "budding"); young(id, nil, 1, r); muse(id, "birth", r)
        case .root: guard r.has(status: "rooting", id) else { return }; r.cure(id, "rooting"); young(id, nil, brood(id, r) + 1, r); muse(id, "birth", r)
        case .marked, .swapped: guard let s = sire.flatMap({ r.souls[$0] }), let was = r.souls[id]?.species, was != s.species, let k = Lore.species[s.species], r.hasRoom(for: k) else { return }; let g = s[.make]; r.turn(id, into: s.species, by: sire); r.join(id, .make, r.groups[g]?.ended == nil ? g : 0); r.gain(id, "changed"); if kind == .swapped { for p in [r.souls[id]?.mother, r.souls[id]?.father] { if let p { muse(p, "changeling", r) } } } } }
    @discardableResult func young(_ mother: BodyID, _ father: BodyID?, _ n: Int, _ r: Realm, isEgg: Bool = false) -> [BodyID] { (0..<n).compactMap { _ in child(mother, father, r, isEgg: isEgg) } }
    @discardableResult func child(_ mother: BodyID, _ father: BodyID?, _ r: Realm, isEgg: Bool = false, sex: Sex? = nil) -> BodyID? { guard let m = r.souls[mother], let p = r.place(mother), let k = Lore.species[m.species], crowd[m.species, default: 0] < k.limit else { return nil }; let f = father.flatMap { r.souls[$0] }, change = r.stats(mother)[.mutation]
        // It takes after one of the two. If only mothers handed a make on, every new one that begins with a son would end with him.
        let hers = m[.make], his = f?[.make] ?? 0, isHis = hers == 0 || his != 0 && his != hers && r.groups[his]?.ended == nil && r.groups[his]?.make?.species == m.species && r.dice.roll() < 0.5
        let line = isHis ? his : hers, model = isHis ? f ?? m : m
        let g = splitOff(line, change, mother, r) ?? line, make = r.groups[g], isTwin = make?.traits.contains("mirror") ?? false
        // First what its make gives everybody, then what the parents hand down, then chance.
        var t = Set(k.traits); for x in make?.make?.newborn.sorted() ?? [] where Self.fits(x, t) { t.insert(x) }
        for x in m.traits.union(f?.traits ?? []).sorted() { let e = Lore.find(.trait, x)?.inherited ?? 0, both = m.traits.contains(x) && f?.traits.contains(x) == true; if isTwin ? model.traits.contains(x) && e > 0 : r.dice.roll() < (both ? min(0.95, e * 1.8) : e), Self.fits(x, t) { t.insert(x) } }
        if !isTwin { t = drawn(from: t, max(0, change / 0.05) * 0.6, r) }
        if father == nil, make?.traits.contains("alone") == true, Self.fits("photocopy", t) { t.insert("photocopy") }
        let q = p + SIMD2(r.dice.roll() - 0.5, r.dice.roll() - 0.5) * 1.6, look = r.dice.roll() < 0.5 || father == nil ? r.people.being(mother)?.look : father.flatMap { r.people.being($0)?.look }, dad = father
        let at: SIMD2<Float>
        // Nor is anybody born into water that would kill it.
        if let i = r.land.index(q), !r.land[i].isBarred, r.land[i][.water] <= Creature.of[m.species]?.wades ?? .infinity {
            let wet = r.part(LifeDomain.self).isWet(r.land[i])
            switch k.habitat { case .water: at = wet ? q : p; case .land: at = !wet && r.people.footing(near: q) != nil ? q : p; default: at = q }
        } else { at = p }
        let maternal = r.immunityGene(mother), paternal = dad.map { r.immunityGene($0) } ?? maternal
        let gene = min(1, max(0, (maternal + paternal) / 2 + (r.dice.roll() - 0.5) * 0.1))
        guard let id = r.create(m.species, at: at, shape: { s in s.immunityGene = gene; s.traits = t; s.mother = mother; s.father = dad; s.isGrown = false; s.isEgg = isEgg; s.generation = max(m.generation, f?.generation ?? 0) + 1; if let sex { s.sex = sex }; s.needs[Need.food.rawValue] = 0.8 }) else { return nil }
        if let look, let kind = r.people.being(id)?.kind { r.people.turn(id, into: kind, look: look) }
        r.join(id, .make, g); if g == 0 { welcome(id, r) }; for x in [GroupKind.village, .kingdom] where m[x] != 0 { r.join(id, x, m[x]) }
        r.souls[id]!.favouriteFood = r.dice.roll() < 0.4 ? m.favouriteFood : favourite(id, r); r.souls[mother]!.children += 1; if let father { r.souls[father]?.children += 1 }; more[id] = More(); crowd[m.species, default: 0] += 1
        if isEgg { let e = make?.traits.sorted().lazy.compactMap { BodyMakes.egg[$0] }.first; more[id]!.due = r.time + (e?.months ?? 3) * Realm.month; more[id]!.kind = .egg; r.people.order(id, .stay) } else { bless(id, r) }
        r.feel(mother, for: id, 0.8); r.feel(id, for: mother, 0.8); if let father { r.feel(father, for: id, 0.7); r.feel(id, for: father, 0.7) }
        for parent in [mother, father] { if let parent, r.has(parent, tag: .person), r.can(parent, .memory) { r.remember(parent, r.souls[id]!.name.isEmpty ? "Had a child" : "Had a child, \(r.souls[id]!.name)", about: id, at: p, weight: 0.8) } }
        return id }
    /// What comes with the first breath.
    private func bless(_ id: BodyID, _ r: Realm) { guard let make = r.souls[id].flatMap({ r.groups[$0[.make]] })?.traits else { return }; if make.contains("parentalcare") { r.afflict(id, "shielded", for: 12) }; if make.contains("hotbirths") { r.afflict(id, "burning", for: 3) } }
    func hatch(_ id: BodyID, _ r: Realm) { guard r.souls[id]?.isEgg == true else { return }; r.souls[id]!.isEgg = false; more[id]?.due = nil; r.renew(id); r.people.order(id, nil); let p = r.place(id); r.tell(Tiding(.hatched, id, at: p)); bless(id, r)
        if let e = r.groups[r.souls[id]![.make]]?.traits.sorted().lazy.compactMap({ BodyMakes.egg[$0] }).first, let i = p.flatMap(r.land.index) { switch e.tag { case .hot?: r.land.edit(i) { $0[.heat] += 0.5 }; case .cold?: r.land.edit(i) { $0[.frost] += 0.4 }; case .magic?: r.land.edit(i) { $0[.magic] += 0.4 }; case .wet?: r.land.edit(i) { $0[.water] += 0.1 }; case .sweet?, .metal?: r.souls[id]![.food] = 1; default: break } }
        if let m = r.souls[id]?.mother { muse(m, "hatched", r) } }

    /// Now and then a child begins a make of its own: the parents' cloth with a few pieces changed, and a habit or two.
    private func splitOff(_ g: Ref, _ change: Float, _ mother: BodyID, _ r: Realm) -> Ref? { guard r.isLaw("body.splits"), let was = r.groups[g], let m = was.make, (r.members[g] ?? []).count >= 8, r.dice.roll() < change * 0.12, r.groups.values.filter({ $0.ended == nil && $0.make?.species == m.species }).count < 8 else { return nil }
        let changes = (was.traits.contains("restless") ? 3 : 1) + r.dice.below(3)
        let genes = BodyGenes.reshuffled(m.genes, changes, &r.dice); var traits = was.traits
        let candidates = Lore.all(.make).filter { !["Mind", "How many"].contains($0.group) && $0.id != "tinkeredmake" && $0.id != "uplifted" && !traits.contains($0.id) && Float($0.rarity.rawValue) <= r.dice.roll() * 4 }
        if let e = r.dice.pick(candidates) { Self.add(e.id, to: &traits) }
        if r.dice.roll() < 0.3, let d = r.dice.pick(traits.sorted().filter { x in ["Ways", "Body", "Trouble", "Talents", "Coat", "Strange body", "What becomes of it"].contains(Lore.find(.make, x)?.group ?? "") && x != "stomach" }) { traits.remove(d) }
        let n = r.groups.values.reduce(0) { $0 + ($1.make?.species == m.species ? 1 : 0) }, colour = UInt32(r.dice.below(0xFFFFFF)) | 0x404040, title = Lore.find(.species, m.species)?.name ?? m.species, twist = traits.subtracting(was.traits).sorted().first.flatMap { Lore.find(.make, $0)?.name }
        let new = r.found(.make, twist.map { "\(title), “\($0)”" } ?? "\(title), \(n + 1)th pressing", by: mother) { $0.parent = g; $0.traits = traits; $0.banner = was.banner; $0.banner.colour = colour; $0.make = m; $0.make!.line = m.line == 0 ? g : m.line; $0.make!.genes = genes }
        settle(new, r); r.tell(Tiding(.evolved, mother, at: r.place(mother), word: "make", subject: .group(new))); if r.has(mother, tag: .person) || was.isFavourite { r.record("A child of \(was.name) was born with a new bloodline: \(r.groups[new]!.name).", colour, at: r.place(mother), of: .group(new)) }; return new }

    // MARK: Growing up, and the end
    func growUp(_ id: BodyID, _ r: Realm) { r.souls[id]!.isGrown = true; r.renew(id); r.tell(Tiding(.grew, id, at: r.place(id)))
        let past = more[id]?.past ?? Past(); more[id]?.past = nil
        guard r.has(id, tag: .person) else { return }; muse(id, "grownup", r)
        guard r.can(id, .feeling) || r.can(id, .reason), let s = r.souls[id] else { return }
        // Who somebody becomes is what their childhood was: the two things that weighed most. An ordinary one leaves them as they were born.
        let lived: [(weight: Float, traits: [TraitID], why: String)] = [
            (past.hungry / 20, ["secondhelpings", "greedy", "generous"], "Went hungry as a child"),
            (past.lost, ["gloomy", "strongminded", "kindhearted"], "Lost somebody as a child"),
            (past.scared / 10, ["coward", "brave", "suspicious"], "Was often afraid as a child"),
            (past.played / Float(max(1, (r.years - s.born) * Realm.year / 3)), ["sunny", "quickhands", "trusting"], "Played a whole childhood long"),
            (past.lonely / 60, ["shy", "bookish"], "Was alone a lot as a child")]
        for x in lived.filter({ $0.weight >= 1 }).sorted(by: { $0.weight > $1.weight }).prefix(2) { if leave(id, x.traits, x.why, r) != nil, r.can(id, .memory) { r.remember(id, x.why, about: nil, at: nil, weight: 0.8) } }
        // Years of handing over the hammer.
        let trades = [s.mother, s.father].compactMap { $0.flatMap(calling) }
        if let trade = r.dice.pick(trades) { practise(id, trade, 1, r); if r.dice.roll() < 0.5, let t = Self.stamps[trade] { leave(id, [t], "Grew up with a \(Self.title(trade))", r) } } }
    /// Old age. A few makes have other plans for it.
    func expire(_ id: BodyID, _ r: Realm) { guard let s = r.souls[id] else { return }; let make = r.groups[s[.make]]?.traits ?? []
        if let x = make.sorted().first(where: { BodyMakes.reborn[$0] != nil }), let into = BodyMakes.reborn[x], into.isEmpty || into == s.species || Lore.species[into].map({ r.hasRoom(for: $0) }) == true { r.souls[id]!.born = r.years; r.souls[id]!.isGrown = !into.isEmpty; r.souls[id]!.children = 0
            // What it knew and liked stays with it. A spouse and an office do not go with a child.
            var fresh = More(); fresh.trades = more[id]?.trades; fresh.preference = more[id]?.preference; more[id] = fresh; acts[id] = nil; paused[id] = nil
            if into.isEmpty {
                if let l = s.lover { if r.souls[l]?.lover == id { r.souls[l]!.lover = nil; r.cure(l, "inlove"); r.cheer(l, -0.3, "I was married. Now I am a babysitter."); r.remember(l, "Saw \(r.say(id)) start over", about: id, at: r.place(id), weight: 0.9) }; r.souls[id]!.lover = nil; r.cure(id, "inlove") }
                if s[.army] != 0 { r.join(id, .army, 0) }; r.part(StatesDomain.self).demob(id, r)
                if !(r.souls[id]?.office ?? "").isEmpty { _ = r.part(HandDomain.self).abdicate(id, r) }
                r.part(TownsDomain.self).leave(id, r); r.souls[id]!.job = ""; r.souls[id]!.urge = ""
            }
            if !into.isEmpty { r.turn(id, into: into); r.souls[id]!.born = r.years - 1; r.gain(id, "changed") }; r.renew(id); r.mend(id, 1e4); r.record("\(s.called) was reborn instead of dying of old age.", 0x9BD45A, at: r.place(id), in: .horrors, of: .being(id), as: .own); return }
        if s.level >= 3 || s.renown > 20 { r.counts["elders", default: 0] += 1 }; r.harm(id, max(1, r.stats(id)[.health]) * 1000, .age) }

    /// Close family, who do not court each other.
    static func isKin(_ a: BodyID, _ b: BodyID, _ r: Realm) -> Bool {
        guard let x = r.souls[a], let y = r.souls[b] else { return false }
        if a == b || x.mother == b || x.father == b || y.mother == a || y.father == a { return true }
        func siblings(_ u: Soul, _ v: Soul) -> Bool {
            (u.mother != nil && (u.mother == v.mother || u.mother == v.father)) ||
            (u.father != nil && (u.father == v.mother || u.father == v.father))
        }
        if siblings(x, y) { return true }
        // Grandparents and a parent's siblings are close kin too. Look up only
        // known parents; a clan or surname alone is not proof of kinship.
        func through(_ parent: BodyID?, _ other: BodyID, _ soul: Soul) -> Bool {
            guard let parent, let p = r.souls[parent] else { return false }
            return p.mother == other || p.father == other || siblings(p, soul)
        }
        return through(x.mother, b, y) || through(x.father, b, y) || through(y.mother, a, x) || through(y.father, a, x)
    }
}
