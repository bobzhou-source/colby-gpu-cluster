import VoxelEngine
import WorldSim

/// What the pages of beings and makes show and change. Whoever draws them asks here; nothing in here knows how it looks.
public extension Realm {
    private var body: BodyDomain { part(BodyDomain.self) }
    // MARK: A make
    /// The gene ribbon, six across: colours of the edges by this world's seed, and what shines.
    func geneBoard(_ make: Ref, power: String? = nil) -> Page.Block? { guard let c = groups[make]?.make?.genes, !c.isEmpty else { return nil }
        return .board(c.indices.map { i in let g = c[i]; if g.isEmpty { return Page.Cell("", "Dead cell", "Nothing holds here.", colour: 0x2B2B30) }; let e = Lore.find(.gene, g), isBead = g == BodyGenes.bead, glow = Float(BodyGenes.glow(c, i, plan.seed)); let numbers = BodyGenes.gene[g]?.add.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key) \($0.value * BodyGenes.worth(Int(glow)) > 0 ? "+" : "")\(($0.value * BodyGenes.worth(Int(glow)) * 100).rounded() / 100)" }.joined(separator: ", ")
            return Page.Cell(g, e?.name ?? g, [e?.line, numbers].compactMap { $0 }.joined(separator: " "), colour: isBead ? 0xF4F1E6 : g == BodyGenes.spoiler ? 0x5F4030 : 0x8A8F98, edges: isBead || g == BodyGenes.jumper ? [] : (0..<4).map { BodyGenes.colours[BodyGenes.edge(g, $0, plan.seed)] }, glow: glow) }, across: BodyGenes.across, power: power) }
    var geneChoices: [(id: String, name: String)] { BodyGenes.choices.map { ($0, Lore.find(.gene, $0)?.name ?? $0) } }
    /// Nil: done. Otherwise why not.
    @discardableResult func setGene(_ make: Ref, _ cell: Int, _ gene: String) -> String? { guard let c = groups[make]?.make?.genes, c.indices.contains(cell) else { return "There is no such cell." }; if c[cell].isEmpty { return "Nothing holds in a dead cell." }; if c[cell] == BodyGenes.bead { return "The bead is woven in for good." }; guard BodyGenes.choices.contains(gene) else { return "That is not a gene." }
        heed(.group(make)); groups[make]!.make!.genes[cell] = gene; body.settle(make, self); return nil }
    /// The traits of a make, by group in the order of the book.
    func makeTraits(_ make: Ref) -> [Entry] { (groups[make]?.traits ?? []).compactMap { Lore.find(.make, $0) }.sorted { ($0.group, $0.id) < ($1.group, $1.id) } }
    /// What everybody of this make is born with from now on.
    func setNewborn(_ make: Ref, _ trait: TraitID, _ on: Bool) { guard groups[make]?.make != nil, let e = Lore.find(.trait, trait) else { return }; heed(.group(make)); if on { groups[make]!.make!.newborn = groups[make]!.make!.newborn.filter { !e.against.contains($0) }; groups[make]!.make!.newborn.insert(trait) } else { groups[make]!.make!.newborn.remove(trait) } }

    // MARK: A being
    private func cell(_ e: Entry, glow: Float = 0) -> Page.Cell { Page.Cell(e.id, e.name, e.line, colour: [0x8A8F98, 0x3E7BD1, 0xA35BC9, 0xE88A3A][e.rarity.rawValue], glow: glow, icon: e.icon) }
    func traitCells(_ id: BodyID) -> [Page.Cell] { (souls[id]?.traits ?? []).compactMap { Lore.find(.trait, $0) }.sorted { ($0.group, $0.id) < ($1.group, $1.id) }.map { e in var c = cell(e); if let why = traitReason(id, e.id) { c.line = e.line + " " + why + "." }; return c } }
    /// What in its life made it so. Nil: born with it, or given by you.
    func traitReason(_ id: BodyID, _ trait: TraitID) -> String? { guard has(id, trait) else { return nil }; return body.more[id]?.why?[trait] }
    /// Every trait there is, whoever wrote it, by group.
    var traitChoices: [(group: String, cells: [Page.Cell])] { Dictionary(grouping: Lore.all(.trait), by: \.group).sorted { $0.key < $1.key }.map { ($0.key, $0.value.map { cell($0) }) } }
    /// What it wants, what it nearly wanted, what the god switched off, and why it feels the way it does.
    func mindBoard(_ id: BodyID, power: String? = nil) -> [Page.Section] { guard let s = souls[id], let b = build(id) else { return [] }
        let cells = Lore.urges.filter { $0.isCommon || (b.urges[$0.id] ?? 0) > 0 }.map { u in Page.Cell(u.id, u.name, u.line, colour: s.hushed.contains(u.id) ? 0x2B2B30 : [0x8A8F98, 0x9BD45A, 0xF3CF55, 0xE88A3A, 0xD1493F][u.layer.rawValue], glow: s.hushed.contains(u.id) ? -1 : s.urge == u.id ? 1 : s.nearly.contains(u.id) ? 0.5 : 0) }
        let thoughts = s.thoughts.reversed().map { Page.Line($0.text, $0.change == 0 ? "" : $0.change > 0 ? "+\(Int($0.change * 100))" : "\(Int($0.change * 100))", colour: $0.change >= 0 ? 0x9BD45A : 0xD1493F) }
        var needs = Need.allCases.filter { s[$0] < 0.999 }.map { Page.Line("\($0)".capitalized, bar: s[$0], colour: s[$0] < 0.25 ? 0xD1493F : 0x9BD45A) }
        if let avoided = body.more[id]?.avoiding { needs.append(Page.Line("Learnt to avoid", Lore.find(.food, avoided)?.name ?? avoided)) }
        for (trade, years) in (body.more[id]?.trades ?? [:]).filter({ $0.value >= 1 }).sorted(by: { ($0.value, $1.key) > ($1.value, $0.key) }).prefix(2) { needs.append(Page.Line("Has worked as", "\((Lore.find(.job, trade)?.name ?? trade).lowercased()), \(Int(years)) \(Int(years) == 1 ? "year" : "years")")) }
        if let helper = body.more[id]?.waitingFor, isAlive(helper) { needs.append(Page.Line("Bringing supper", say(helper))) }
        if s.isGrown, s.lover == nil, can(id, .feeling), has(id, tag: .person) { let taste = body.preference(id); needs.append(Page.Line("Company", has(status: "mourning", id) ? "In mourning" : taste == 47 ? "Happiest alone" : taste % 12 == 0 ? "Seeks the same sex" : "Looking for a partner")) }
        return [Page.Section("Mood", tab: "Mind", [Page.Line("Mood", s.mood > 0.4 ? "Merry" : s.mood > 0.1 ? "Fine" : s.mood > -0.2 ? "So-so" : s.mood > -0.5 ? "Gloomy" : "Miserable", bar: (s.mood + 1) / 2)] + needs), Page.Section("Urges", tab: "Mind", blocks: [.board(cells, across: 8, power: power)]), Page.Section("Thoughts", tab: "Mind", thoughts)] }
    func hush(_ id: BodyID, _ urge: UrgeID, _ on: Bool) { guard souls[id] != nil else { return }; heed(.being(id)); if on { souls[id]!.hushed.insert(urge); if souls[id]!.urge == urge { souls[id]!.urge = "" } } else { souls[id]!.hushed.remove(urge) } }

    // MARK: Deeds of the god
    /// The make somebody new of this kind would join here.
    func makeNear(_ species: String, _ p: SIMD2<Float>) -> Ref? { body.make(of: species, near: p, within: 22, self) }
    /// Its young come now, whatever it was about to do. Nil: done.
    @discardableResult func giveBirth(_ id: BodyID) -> String? { guard isAlive(id), let s = souls[id], !s.isEgg else { return "That will not work." }; heed(.being(id)); if let m = body.more[id], m.due != nil { body.more[id]!.due = time; return nil }; return body.child(id, s.lover, self) == nil ? "There is no room." : nil }
    /// The same again: traits, look and line, but not the life so far.
    @discardableResult func clone(_ id: BodyID) -> BodyID? { guard let s = souls[id], let p = place(id), let look = people.being(id)?.look else { return nil }
        guard let c = create(s.species, at: p + SIMD2(0.8, 0), shape: { x in x.traits = s.traits.filter { $0 != "photocopy" && BodyDomain.fits($0, ["photocopy"]) }.union(["photocopy"]); x.sex = s.sex; x.born = s.born; x.isGrown = s.isGrown; x.isEgg = s.isEgg; x.skills = s.skills; x.favouriteFood = s.favouriteFood; x.generation = s.generation }) ?? nil else { return nil }
        if let k = people.being(c)?.kind { people.turn(c, into: k, look: look) }; for g in [GroupKind.make, .culture, .language, .religion] where s[g] != 0 { join(c, g, s[g]) }; return c }
    /// Nil: done. Otherwise why not.
    @discardableResult func fallInLove(_ a: BodyID, _ b: BodyID) -> String? { guard a != b, let s = souls[a], let x = souls[b], isAlive(a), isAlive(b) else { return "Love needs two." }; guard s.isGrown, x.isGrown, !s.isEgg, !x.isEgg else { return "They are children." }; guard !BodyDomain.isKin(a, b, self) else { return "They are family." }; heed(.being(a)); heed(.being(b)); body.pair(a, b, self); return nil }
    @discardableResult func befriend(_ a: BodyID, _ b: BodyID) -> String? { guard a != b, isAlive(a), isAlive(b) else { return "Friendship needs two." }; heed(.being(a)); heed(.being(b)); body.friends(a, b, self); return nil }
}
