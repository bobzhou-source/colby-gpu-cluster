import simd
import VoxelEngine
import WorldSim

/// What single kinds are known for: stealing, digging, mending, singing, moving in.
extension LifeDomain {
    func body(_ r: Realm) -> BodyDomain { r.part(BodyDomain.self) }
    func good(_ g: Ref, _ r: Realm, where fits: (Good) -> Bool = { _ in true }) -> Good? { r.groups[g].flatMap { v in v.goods.filter { $0.value > 0 && fits($0.key) }.keys.min { $0.rawValue < $1.rawValue } } }
    func villages(_ r: Realm) -> [Group] { r.groups.values.filter { $0.kind == .village && $0.ended == nil }.sorted { $0.id < $1.id } }

    /// From a pocket or a larder; crows and monkeys care for the object, rats and raccoons for the food.
    func steal(_ v: Life, _ r: Realm) -> Pursuit { if let a = aims[v.id], a.urge == v.urge, a.phase == 1 { return r.time < a.until ? .going : finish(v.id) }
        guard let a = aim(v.id, v.urge, r, {
            if let x = nearest(v.id, 11, r, { x, s in !isBeast(s) && (s.money > 0 || s.loot > 0) && s.species != v.s.species && !v.c.friends.contains(s.species) }) { return Aim(urge: v.urge, until: r.time + 14, who: x) }
            return villages(r).filter { simd_distance($0.middle, v.p) < 25 && $0.id != v.s[.village] && good($0.id, r, where: \.isFood) != nil }.first.map { Aim(urge: v.urge, until: r.time + 20, at: $0.middle, tile: Int($0.id)) } }) else { return .failed }

        func away(_ q: SIMD2<Float>) -> Pursuit { aims[v.id]!.phase = 1; aims[v.id]!.until = r.time + 4; r.people.order(v.id, .flee(SIMD3(q, 0))); return .going }
        if let x = a.who { guard r.isAlive(x), let q = r.place(x) else { return finish(v.id, .failed) }; if simd_distance(q, v.p) > 1.2 { return go(v.id, q, run: true, r) ? .going : finish(v.id, .failed) }; let n = min(5, max(0, r.souls[x]!.money)); guard n > 0 || r.souls[x]!.loot > 0 else { return finish(v.id, .failed) }; r.souls[x]!.money -= n; r.souls[v.id]!.money += n; if n == 0 { r.souls[x]!.loot -= 1; r.souls[v.id]!.loot += 1 }
            r.feel(x, for: v.id, -0.4); r.tell(Tiding(.stole, x, by: v.id, at: q, amount: Float(n))); return away(q) }
        let g = Ref(a.tile); if simd_distance(a.at, v.p) > 2 { return go(v.id, a.at, r) ? .going : finish(v.id, .failed) }; guard let k = good(g, r, where: \.isFood) else { return finish(v.id, .failed) }; r.groups[g]!.goods[k]! -= 1; ate(v.id, 0.5, k, r); r.tell(Tiding(.stole, r.groups[g]!.leader, by: v.id, at: a.at, word: k.rawValue, subject: .group(g))); return away(a.at) }
    func visit(_ v: Life, _ r: Realm) -> Pursuit { guard let a = aim(v.id, v.urge, r, { nearest(v.id, 14, r) { x, s in !isBeast(s) && r.regard(x, v.id) > -0.2 }.map { Aim(urge: v.urge, until: r.time + 15, who: $0) } }), let x = a.who, let q = r.place(x), r.isAlive(x) else { return finish(v.id, .failed) }
        if simd_distance(q, v.p) > 1.5 { return go(v.id, q, r) ? .going : finish(v.id, .failed) }; r.cheer(x, 0.12, "The \(v.c.e.name.lowercased()) came to see me."); r.feel(x, for: v.id, 0.2); r.feel(v.id, for: x, 0.2); r.souls[x]?[.company] += 0.3; r.souls[v.id]?[.safety] += 0.3; befriend(v.id, x, r); return finish(v.id) }
    /// Turned soil grows sooner; sometimes something was down there.
    func dig(_ v: Life, _ r: Realm) -> Pursuit { guard let a = aim(v.id, v.urge, r, { tile(near: v.p, 5, r) { $0.isOpen && $0.growth == .none && $0.biome != .none ? 1 : 0 }.map { Aim(urge: v.urge, until: r.time + 8, at: r.land.middle($0), tile: $0) } }) else { return .failed }; if simd_distance(a.at, v.p) > 1 { return go(v.id, a.at, r) ? .going : finish(v.id, .failed) }
        if a.phase == 0 { aims[v.id]!.phase = 1; aims[v.id]!.next = r.time + 2; r.people.order(v.id, .stay); return .going }; if r.time < a.next { return .going }; let luck = r.dice.roll(), biome = r.land[a.tile].biome
        r.land.edit(a.tile) { t in if luck < 0.08 { t.growth = .bones; t.stage = 60 } else if luck < 0.3 { t.growth = .mushroom; t.stage = 30; t.strain = biome } else if luck < 0.8 { t.growth = .grass; t.stage = 20; t.strain = biome }; if t.char > 0 { t.char = t.char > 60 ? t.char - 60 : 0 } }
        if luck < 0.08 { r.tell(Tiding(.discovered, by: v.id, at: a.at, word: "bones")) }; return finish(v.id) }
    /// Seeds in droppings, pockets and beaks. What comes up is what grows where it was picked up.
    func sow(_ v: Life, _ r: Realm) -> Pursuit { guard let a = aim(v.id, v.urge, r, { tile(near: v.p, 6, r) { $0.isOpen && $0.growth == .none && $0.biome != .none ? 1 + $0[.char] : 0 }.map { Aim(urge: v.urge, until: r.time + 9, at: r.land.middle($0), tile: $0) } }) else { return .failed }; if simd_distance(a.at, v.p) > 1 { return go(v.id, a.at, r) ? .going : finish(v.id, .failed) }
        let kinds: [Growth] = v.c.e.tags.contains(.mage) || v.c.s.kind == .walkingTree ? [.tree, .tree, .bush, .flower] : v.c.s.kind == .fairy || v.c.s.kind == .turtle ? [.flower] : v.c.s.kind == .mossling ? [.mushroom, .grass, .tree] : [.bush, .fruit, .grass, .tree]; let k = r.dice.pick(kinds)!
        r.land.edit(a.tile) { $0.growth = k; $0.stage = 5; $0.strain = $0.biome }; r.tell(Tiding(.sprouted, by: v.id, at: a.at, subject: .tile(a.tile))); return finish(v.id) }
    static let ills = ["infected", "poisoned", "sick", "spored", "bleeding", "burning", "cursed", "mad", "frozen"]
    private func isPatient(_ x: BodyID, _ s: Soul, of v: Life, _ r: Realm) -> Bool { guard let k = Creature.of[s.species], !k.e.tags.contains(.undead) else { return false }
        guard (r.people.being(x)?.health ?? 1) < 0.75 || Self.ills.contains(where: { s.statuses[$0] != nil }) else { return false }; if liking(v.id, x, r) > -0.2 { return true }
        // A curse is not the fault of whoever has it.
        return s.statuses["cursed"] != nil && (v.s.feelings[x] ?? 0) > -0.3 }
    func heal(_ v: Life, _ r: Realm) -> Pursuit { guard let a = aim(v.id, v.urge, r, { nearest(v.id, 11, r) { [self] x, s in isPatient(x, s, of: v, r) }.map { Aim(urge: v.urge, until: r.time + 12, who: $0) } }), let x = a.who, let q = r.place(x), r.isAlive(x) else { return finish(v.id, .failed) }
        if simd_distance(q, v.p) > 2 { return go(v.id, q, run: true, r) ? .going : finish(v.id, .failed) }; r.mend(x, 30, by: v.id); for i in Self.ills { r.cure(x, i) }; r.feel(x, for: v.id, 0.3); if let b = r.people.being(x) { show(.glow, b.place, b.place + [0, 0, 1.2], 0.5, 0xF3E9A0, 0.8, r) }; return finish(v.id) }
    /// Goes to the worst tile nearby and changes it.
    func tend(_ v: Life, _ r: Realm, _ reach: Float, _ bad: (Tile) -> Float, _ change: (inout Tile) -> Void) -> Pursuit { guard let a = aim(v.id, v.urge, r, { tile(near: v.p, reach, r, tries: 18) { let n = bad($0); return n > 0.04 ? n : 0 }.map { Aim(urge: v.urge, until: r.time + 10, at: r.land.middle($0), tile: $0) } }) else { return .failed }; if simd_distance(a.at, v.p) > 1.6 { return go(v.id, a.at, r) ? .going : finish(v.id, .failed) }; r.land.edit(a.tile, change); r.cheer(v.id, 0.05, "Better."); return finish(v.id) }
    func gnaw(_ v: Life, _ r: Realm) -> Pursuit { guard let a = aim(v.id, v.urge, r, { r.structures.values.filter { $0.health > 0 && $0.done > 0.2 && $0.id != v.s.maker && simd_distance($0.middle, v.p) < 14 }.min { (simd_distance($0.middle, v.p), $0.id) < (simd_distance($1.middle, v.p), $1.id) }.map { Aim(urge: v.urge, until: r.time + 16, at: $0.middle, tile: Int($0.id)) } }), let b = r.structures[Ref(a.tile)] else { return finish(v.id, .failed) }
        let half = simd_length(b.high - b.low) / 2; if simd_distance(a.at, v.p) > half + 1.2 { return go(v.id, a.at + simd_normalize(v.p - a.at + [0.01, 0]) * (half + 0.6), r) ? .going : finish(v.id, .failed) }; r.batter(b.id, 0.03, by: v.id); ate(v.id, 0.3, .wood, r); return finish(v.id) }
    /// Stays within ten steps of what hatched it, unless out on an errand.
    func nest(_ v: Life, _ r: Realm) -> Pursuit { guard aims[v.id]?.urge != "life.raid", v.s.maker != 0, let n = r.structures[v.s.maker], n.health > 0 else { return .failed }; if simd_distance(n.middle, v.p) < 10 { aims[v.id] = nil; return .failed }; return go(v.id, about(n.middle, 5, r), run: true, r) ? .going : .failed }
    /// Eats ore until there is enough of it for two.
    func assemble(_ v: Life, _ r: Realm) -> Pursuit { guard census["assembler"] ?? 0 < v.c.s.limit, r.isLaw("life.births"), let i = tile(near: v.p, 4, r, worth: { $0.growth.isOre ? 1 : 0 }) else { return .failed }; r.land.edit(i) { $0.growth = .none; $0.stage = 0 }; r.part(RuinDomain.self).extend(v.s.maker, onto: i, r); r.souls[v.id]![.food] = 0.3
        if let twin = r.create("assembler", at: r.land.middle(i), shape: { $0.maker = v.s.maker; $0.generation = v.s.generation + 1 }) { r.tell(Tiding(.built, twin, by: v.id, at: v.p)) }; return .done }

    // MARK: Nuisances

    func pester(_ v: Life, _ r: Realm) -> Pursuit { guard let a = aim(v.id, v.urge, r, { nearest(v.id, 16, r) { _, s in !isBeast(s) }.map { Aim(urge: v.urge, until: r.time + 9, who: $0) } }), let x = a.who, let q = r.place(x), r.isAlive(x) else { return finish(v.id, .failed) }; if simd_distance(q, v.p) > 1.8 { return go(v.id, q, run: true, r) ? .going : finish(v.id, .failed) }
        r.cheer(x, -0.2, r.dice.pick(["It called my hat a cry for help.", "It said I walk like a loading bar.", "It rated my face, out of ten, twice."])!); r.feel(x, for: v.id, -0.2); r.tell(Tiding(.talked, x, by: v.id, at: q)); return finish(v.id) }
    /// Back to the old house or the place where it happened, and on with the old job.
    func haunt(_ v: Life, _ r: Realm) -> Pursuit { guard let a = aim(v.id, v.urge, r, { let q = r.structures[v.s.home]?.middle ?? r.groups[v.s[.village]]?.middle ?? v.s.lastTile.map { r.land.middle($0) }; return q.map { Aim(urge: v.urge, until: r.time + 15, at: $0) } }) else { return .failed }; if simd_distance(a.at, v.p) > 2 { return go(v.id, a.at, r) ? .going : finish(v.id, .failed) }
        if r.groups[v.s[.village]] != nil { r.groups[v.s[.village]]!.goods[.cloth, default: 0] += 1; r.cheer(v.id, 0.1, "Another day's work.") }; r.people.near(v.p, 3) { b in if let s = r.souls[b.id], !isBeast(s), b.id != v.id, !b.isDead { r.cheer(b.id, -0.1, "The kettle filled itself again."); r.souls[b.id]?[.safety] -= 0.2; r.tell(Tiding(.touched, b.id, by: v.id, at: v.p)) }; return true }; return finish(v.id) }
    func wail(_ v: Life, _ r: Realm) -> Pursuit { guard let a = aim(v.id, v.urge, r, { (nearest(v.id, 22, r) { x, s in !isBeast(s) && (r.people.being(x)?.health ?? 1) < 0.5 } ?? nearest(v.id, 14, r) { _, s in !isBeast(s) }).map { Aim(urge: v.urge, until: r.time + 14, who: $0) } }), let x = a.who, let q = r.place(x), r.isAlive(x) else { return finish(v.id, .failed) }; if simd_distance(q, v.p) > 3 { return go(v.id, q, r) ? .going : finish(v.id, .failed) }
        var heard: [BodyID] = []; r.people.near(v.p, 7) { b in if b.id != v.id, !b.isDead, r.souls[b.id] != nil { heard.append(b.id) }; return true }; // It says who is due and lays no hand on them. Somebody who can stand the sound goes to see whether it may be wrong.
        let isDue = (r.people.being(x)?.health ?? 1) < 0.5, helper = isDue ? nearest(x, 12, r) { y, s in y != v.id && !isBeast(s) && s.isGrown && s.statuses["asleep"] == nil && Lore.urge[s.urge]?.layer != .now && (r.people.being(y)?.health ?? 0) > 0.6 && r.people.being(y)?.isIndoors == false && r.regard(y, x) > -0.1 } : nil
        for h in heard { r.souls[h]?[.safety] -= 0.5; if h == x, isDue { r.cheer(h, -0.2, "It sang, and it was looking at me.") } else { r.cheer(h, -0.1, "I heard it sing. Not for me, I hope.") }; if h != helper, h != x || helper == nil { r.afflict(h, "afraid", for: 5) } }
        if let helper { aims[helper] = Aim(urge: "life.tend", until: r.time + 20, who: x); let chore = "Looking after \(r.say(x))"; r.souls[helper]?.urge = "life.tend"; r.souls[helper]?.task = chore }; return finish(v.id) }
    /// A bandage for whoever the banshee sang about.
    func bandage(_ v: Life, _ r: Realm) -> Pursuit { guard let a = aims[v.id], a.urge == v.urge, r.time < a.until, let x = a.who, r.isAlive(x), let q = r.place(x) else { return finish(v.id, .failed) }
        if simd_distance(q, v.p) > 1.4 { return go(v.id, q, run: true, r) ? .going : finish(v.id, .failed) }; return finish(v.id, r.part(GiftsDomain.self).treat(x, by: v.id, from: v.s[.village], r) ? .done : .failed) }
    func brew(_ v: Life, _ r: Realm) -> Pursuit { guard let a = aim(v.id, v.urge, r, { nearest(v.id, 9, r) { [self] x, s in s.species != "frog" && beasts[x] == nil && s.office.isEmpty && liking(v.id, x, r) < 0.2 }.map { Aim(urge: v.urge, until: r.time + 10, who: $0) } }), let x = a.who, let q = r.place(x), r.isAlive(x) else { return finish(v.id, .failed) }; if simd_distance(q, v.p) > 4 { return go(v.id, q, r) ? .going : finish(v.id, .failed) }
        r.send(.bottle, by: v.id, at: x, effect: .brew); return finish(v.id) }
    func lure(_ v: Life, _ r: Realm) -> Pursuit { if aims[v.id]?.urge == v.urge, let a = aims[v.id], let x = a.who { if r.time > a.until || !r.isAlive(x) { if !r.isAlive(x) { ate(v.id, 0.6, .meat, by: x, r) }; return finish(v.id) }; lures[x] = v.p; if let q = r.place(x), simd_distance(q, v.p) < 1.4 { r.cure(x, "lured"); strike(v, x, r, 1.5) }; return .going }
        guard !r.isLaw("life.peace"), let x = nearest(v.id, 12, r, { [self] x, s in !isBeast(s) && liking(v.id, x, r) < 0 && s[.safety] > 0.3 }) else { return .failed }; aims[v.id] = Aim(urge: v.urge, until: r.time + 14, who: x); lures[x] = v.p; r.afflict(x, "lured", for: 10); r.people.order(v.id, .stay); return .going }
    /// From one village's store to another's, with a receipt.
    func deliver(_ v: Life, _ r: Realm) -> Pursuit { guard var a = aim(v.id, v.urge, r, { r.dice.pick(villages(r).filter { good($0.id, r) != nil }).map { Aim(urge: v.urge, until: r.time + 40, at: $0.middle, tile: Int($0.id)) } }) else { return .failed }; if simd_distance(a.at, v.p) > 2 { return go(v.id, a.at, r) ? .going : finish(v.id, .failed) }; let g = Ref(a.tile), all = Good.allCases
        if a.phase == 0 { guard let k = good(g, r), let to = r.dice.pick(villages(r).filter { $0.id != g }) else { return finish(v.id, .failed) }; let n = min(3, r.groups[g]!.goods[k]!); r.groups[g]!.goods[k]! -= n; a.phase = 1 + all.firstIndex(of: k)! * 4 + n; (a.at, a.tile) = (to.middle, Int(to.id)); aims[v.id] = a; return .going }
        guard r.groups[g] != nil else { return finish(v.id, .failed) }; let k = all[(a.phase - 1) / 4], n = max(1, (a.phase - 1) % 4); r.groups[g]!.goods[k, default: 0] += n; r.tell(Tiding(.gave, r.groups[g]!.leader, by: v.id, at: a.at, amount: Float(n), word: k.rawValue)); return finish(v.id) }
    func root(_ v: Life, _ r: Realm) -> Pursuit { guard v.c.s.kind == .walkingTree, r.years - v.s.born > 1.5, let i = r.land.index(v.p), r.land[i].isOpen, r.land[i].growth == .none, r.land[i].biome != .none else { return .failed }; r.land.edit(i) { $0.growth = .tree; $0.stage = 200; $0.strain = $0.biome }; r.tell(Tiding(.sprouted, by: v.id, at: v.p, subject: .tile(i))); r.erase(v.id); return .done }
    /// Tend a wandering light. Another drawing can catch in the fading trail, even one's own.
    func pattern(_ v: Life, _ r: Realm) -> Pursuit {
        guard !r.isNight, v.s.isGrown else { return finish(v.id, .failed) }
        if let a = aims[v.id], a.urge == v.urge {
            let near = r.land.under(a.at, Brush(radius: 4))
            guard near.contains(where: { r.land[$0].wildLight }) else { return finish(v.id) }
            r.people.order(v.id, .stay)
            return .going
        }
        var cells: [Int] = []
        for q in [SIMD2<Float>(0, 1), SIMD2(1, 0), SIMD2(-1, -1), SIMD2(0, -1), SIMD2(1, -1)] {
            guard let i = r.land.index(v.p + q), r.land[i].cover == .none, r.land[i].sunnyGround, r.land.owner[i] == 0 else { return finish(v.id, .failed) }
            cells.append(i)
        }
        let land = r.part(LandDomain.self)
        var meeting = false
        for i in cells {
            if r.land[i].magic > 0 { meeting = true }
            r.land.around(i) { if r.land[$0].wildLight { meeting = true } }
        }
        for i in cells {
            r.land.edit(i) { $0.light(.gliderUp, byHand: false); $0.magic -= min(8, $0.magic) }
            land.cells.add(i)
        }
        aims[v.id] = Aim(urge: v.urge, until: r.time + Realm.month, at: v.p)
        r.souls[v.id]?[.current] -= 0.12
        if meeting, r.isLaw("life.births"), r.isLaw("body.littleones"), !r.has(status: "afterglow", v.id) {
            var neighbours = 0
            r.people.near(v.p, 5) { b in if r.isAlive(b.id), r.souls[b.id]?.species == v.s.species { neighbours += 1 }; return true }
            if r.dice.roll() < 0.45 / Float(max(1, neighbours)), body(r).child(v.id, nil, r) != nil {
                r.afflict(v.id, "afterglow", for: Realm.year)
            }
        }
        return .going
    }
}
