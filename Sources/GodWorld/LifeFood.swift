import simd
import VoxelEngine
import WorldSim

/// Eating: everything comes off a real tile, a real body or a real flower.
extension LifeDomain {
    /// What a full mouthful of something growing is worth to somebody.
    static func taste(_ g: Growth, _ d: Diet) -> Float { switch g { case .none: 0; case .grass: d.contains(.grass) ? 0.25 : 0; case .bush: d.contains(.leaves) ? 0.3 : 0; case .fruit: d.contains(.fruit) ? 0.5 : d.contains(.leaves) ? 0.2 : 0
        case .flower: d.contains(.flowers) ? 0.3 : 0; case .mushroom: d.contains(.mushrooms) ? 0.4 : 0; case .tree: d.contains(.wood) ? 0.4 : d.contains(.leaves) ? 0.25 : 0; case .wheat: d.meets([.grain, .grass]) ? 0.45 : 0
        case .stone, .copper, .silicon, .gold, .cobalt, .moonstone: d.contains(.minerals) ? 0.5 : 0; case .bones: d.contains(.carrion) ? 0.25 : 0; case .coral: d.contains(.algae) ? 0.3 : 0 } }
    /// How much stands in a mouthful, and how many of them a body of this weight wants at a sitting.
    static let mouthful: Float = 60
    static func appetite(_ mass: Float) -> Float { pow(max(0.2, mass), 0.75) }
    /// What this tile has to offer as it is: a sprout is less than a mouthful, a root is none, and under snow half of it is snow.
    static func worth(_ t: Tile, _ d: Diet) -> Float { var n = taste(t.growth, d); if n > 0, t.growth.isPlant { n = t.stage <= 10 ? 0 : n * min(1, Float(t.stage) / mouthful) * (t.frost > 100 ? 0.5 : 1) }
        if d.contains(.solder), t.cover == .solder { n = max(n, 0.5) }; if d.contains(.solder), t.heat > 30 { n = max(n, 0.15) }; if d.contains(.algae), t.soil == .shallows || t.soil == .ocean || t.water > 60 || t.biome == .reedmarsh || t.biome == .coolantFen || t.biome == .abyssShore { n = max(n, 0.2) }
        // Grit remains in bare soil. Grazers and mushroom walkers must move on until the ground sprouts again.
        if n == 0, d.contains(.minerals), t.growth == .none, t.biome != .none, t.cover == .none, t.char < 80 { n = 0.1 }
        return n }
    static func good(_ t: Tile, _ d: Diet) -> Good { switch t.growth { case .fruit: .fruit; case .mushroom: .mushrooms; case .wheat: .grain; case .tree: d.contains(.wood) ? .wood : .herbs; case .stone: .stone; case .bones: .bones; default: d.contains(.minerals) ? .stone : .herbs } }
    func ate(_ id: BodyID, _ much: Float, _ what: Good, by other: BodyID? = nil, _ r: Realm) { r.souls[id]?[.food] += much; r.tell(Tiding(.ate, id, by: other, at: r.place(id), amount: much, word: what.rawValue)) }

    func graze(_ v: Life, _ r: Realm) -> Pursuit { let d = diet(v.id, r)
        guard var a = aim(v.id, v.urge, r, { let f = feet(v.s, v.c, r); return tile(near: v.p, 9, r, feet: f) { keepsOff(v, $0) ? 0 : Self.worth($0, d) }.map { i in Aim(urge: v.urge, until: r.time + 9, at: r.land.middle(i), tile: i) } ?? onward(v, d, f, r) }) else { return .failed }
        // On the way to better grass it stops at the first it comes across.
        if a.phase == 9, let i = r.land.index(v.p), fits(v.c.s.habitat, r.land[i]), Self.worth(r.land[i], d) > 0, !keepsOff(v, r.land[i]), !shuns(v, i, r) { a = Aim(urge: v.urge, until: r.time + 9, at: r.land.middle(i), tile: i); aims[v.id] = a }
        if a.phase == 9 { return simd_distance(v.p, a.at) < 3 ? finish(v.id) : go(v.id, a.at, r) ? .going : finish(v.id, .failed) }
        if a.phase == 0 { if simd_distance(v.p, a.at) > 1.1 { return go(v.id, a.at, r) ? .going : finish(v.id, .failed) }; a.phase = 1; a.next = r.time + 1; aims[v.id] = a; r.people.order(v.id, .stay); return .going }
        if r.time < a.next { return .going }; let t = r.land[a.tile]; var n = Self.worth(t, d); guard n > 0 else { return finish(v.id, .failed) }
        if Self.taste(t.growth, d) > 0, t.growth.isPlant { n = crop(a.tile, v, d, r) } else { r.land.edit(a.tile) { t in switch t.growth { case .none: if t.cover == .solder, d.contains(.solder) { if t.depth > 1 { t.depth -= 1 } else { t.cover = .none; t.depth = 0 } }
            case .stone, .copper, .silicon, .gold, .cobalt, .moonstone, .bones: if d.meets([.minerals, .carrion]) { if t.stage > 24 { t.stage -= 24 } else { t.growth = .none; t.stage = 0 } }
            default: break } } }
        ate(v.id, n, Self.good(t, d), r)
        // What goes in comes out, and the next plant along is glad of it. The big ones, left to themselves, carry grass to bare ground that way.
        let isDroppings = v.s[.village] == 0 && v.c.s.rank >= 3; if r.dice.roll() < (isDroppings ? 0.3 : 0.12) { var next: Int?, bare: Int?; r.land.around(a.tile) { let t = r.land[$0]; if t.growth == .none { if bare == nil, t.cover == .none, t.biome != .none, !t.soil.isSea, !t.isBuilt { bare = $0 } } else if next == nil, t.growth.rawValue <= Growth.wheat.rawValue { next = $0 } }
            if let next { r.land.edit(next) { $0.stage = UInt8(min(200, Int($0.stage) + 40)) } } else if isDroppings, let bare { r.land.edit(bare) { $0.growth = .grass; $0.stage = 10 } } }
        return finish(v.id) }
    /// Bites off what stands on a tile, and for a big mouth on those around it. The roots stay. What the meal was worth.
    private func crop(_ tile: Int, _ v: Life, _ d: Diet, _ r: Realm) -> Float { let appetite = Self.appetite(r.stats(v.id)[.mass]); var left = Self.mouthful * appetite, got: Float = 0
        func bite(_ i: Int) { let t = r.land[i], stands = Float(t.stage); guard left >= 1, t.fire == 0, t.growth.isPlant, Self.taste(t.growth, d) > 0, i == tile || !keepsOff(v, t) else { return }; let n = Self.worth(t, d), much = min(left, stands); guard n > 0 else { return }; got += n * much / min(Self.mouthful, stands); left -= much; r.land.edit(i) { $0.stage -= UInt8(much) } }
        bite(tile); if left >= 1 { var others: [Int] = []; others.reserveCapacity(4); r.land.around(tile) { others.append($0) }; for i in others { bite(i) } }; return got / appetite }
    /// Nothing left to eat here. Whoever leads, or has nobody, or is too hungry to wait, goes looking further off; the others go where the leader goes.
    private func onward(_ v: Life, _ d: Diet, _ f: Feet, _ r: Realm) -> Aim? { let g = v.s[.family], l = r.isLaw("life.herds") && herds.contains(g) ? r.groups[g]?.leader : nil
        if let l, l != v.id, r.isAlive(l), let a = aims[l], a.urge == v.urge, a.phase == 9, a.until > r.time { return Aim(urge: v.urge, until: a.until, at: about(a.at, 2, r), phase: 9) }
        guard v.s[.food] < (l == nil || l == v.id ? 0.6 : 0.3), let i = pasture(v, d, f, r) else { return nil }; let q = r.land.middle(i)
        if l == v.id { leftBare(v, d, g, r) }
        return Aim(urge: v.urge, until: r.time + 10 + Double(simd_distance(v.p, q)), at: q, phase: 9) }

    /// The best of the food further off for the way it costs to get there: whoever walks on an empty stomach goes for the near edge of a meadow. Looks at a few places, ever further out.
    private func pasture(_ v: Life, _ d: Diet, _ f: Feet, _ r: Realm) -> Int? { var best: Int?, most: Float = 0
        for n in 0..<40 { let reach: Float = n < 14 ? 18 : n < 26 ? 30 : 45
            guard let i = r.land.index(about(v.p, reach, r)), case let far = simd_distance(r.land.middle(i), v.p), far > 9, case let t = r.land[i], fits(v.c.s.habitat, t) else { continue }
            let good = Self.worth(t, d) / far; guard good > most, case let ill = Self.ill(t, f), ill < Self.unbearable, good * (1 - ill) > most, !keepsOff(v, t), !shuns(v, i, r) else { continue }
            most = good * (1 - ill); best = i }
        return best }

    /// Herds come and go all year and nobody writes that down. It is news when what they leave behind is somebody's village.
    private func leftBare(_ v: Life, _ d: Diet, _ herd: Ref, _ r: Realm) {
        let owner = r.owner(at: v.p)
        guard owner != 0, owner != v.s[.village], let village = r.groups[owner], village.ended == nil, r.years - (r.groups[herd]?.numbers["moved"] ?? -9) > 4, r.members[herd]?.count ?? 0 >= 6 else { return }
        var eaten = 0, all = 0
        for i in r.land.under(v.p, Brush(radius: 4)) { let t = r.land[i]; if t.growth.isPlant, Self.taste(t.growth, d) > 0 { all += 1; if t.stage <= 10 { eaten += 1 } } }
        guard eaten * 2 > all else { return }
        r.groups[herd]!.numbers["moved"] = r.years; let who = TalesDomain.article("\(v.c.e.name.lowercased()) herd")
        r.record("\(who.prefix(1).uppercased())\(who.dropFirst()) ate \(village.name) bare and moved on. No forwarding address.", 0x8FB36A, at: v.p, in: .places, of: .group(owner))
    }

    /// Somebody sowed this and is not far away. Wild or kept, nobody grazes there until hunger is worse than people.
    func keepsOff(_ v: Life, _ t: Tile) -> Bool { t.cover == .field && t.growth == .wheat && v.s[.food] >= 0.25 }
    /// The big ones keep out of villages, until hunger is worse than people. So does whoever only grazes, whatever it is made of.
    func shuns(_ v: Life, _ i: Int, _ r: Realm) -> Bool { if v.s.keeper != nil { return strays(v, to: r.land.middle(i), r) }; return r.land.owner[i] != 0 && v.s.owner == nil && v.c.s.rank >= 5 && v.s[.food] >= 0.25 && v.s[.village] == 0 && (v.c.e.tags.contains(.beast) || !v.c.s.isSapient && v.c.s.diet.meets(Creature.browse) && !v.c.s.diet.contains(.meat)) }
    /// Shade or damp: where a mushroom can stand. Rot feeds it, but says nothing about the ground: whoever dies of spores leaves some anywhere.
    static func isDank(_ t: Tile) -> Bool { t.biome == .toadstool || t.growth == .tree || t.growth == .mushroom || t.water > 24 }

    /// Smaller, edible, and not a friend.
    func isPrey(_ x: BodyID, _ o: Soul, _ v: Life, _ d: Diet, _ r: Realm) -> Bool { guard !r.held.contains(x), !buried.contains(x), let k = Creature.of[o.species] else { return false }; let isOwn = o.species == v.s.species, hunger = v.s[.food]
        if isHerded(v.s), isOurs(x, o, to: v.id, v.s, r) { return false }
        if isOwn { return hunger < 0.12 && d.contains(.ownKind) && !(o[.family] != 0 && o[.family] == v.s[.family]) }
        guard (o.isEgg ? 0 : k.s.rank) < v.c.s.rank, !v.c.friends.contains(o.species) else { return false }; let tags = k.e.tags
        if k.s.isSapient { guard hunger < 0.25, !r.isLaw("life.peace"), d.contains(.meat), !tags.contains(.outcast) || v.c.s.rank > 5, (r.people.being(v.id)?.health ?? 1) > 0.5 else { return false }; return true } // People hit back: not with a bad leg.
        if tags.contains(.insect) { guard d.contains(.insects) else { return false } } else if tags.contains(.fish) { guard d.contains(.fish) else { return false } } else { guard d.contains(.meat), tags.contains(.living) else { return false } }
        // The last few of a kind know every hiding place.
        if !o.isEgg, census[o.species] ?? 9 < 5 { return Dice.hash(UInt64(x.index), UInt64(r.time / 20)) % 8 == 0 }; return true }

    func hunt(_ v: Life, _ r: Realm) -> Pursuit { let d = diet(v.id, r)
        guard let a = aim(v.id, v.urge, r, { let f = feet(v.s, v.c, r); func isOpen(_ x: BodyID) -> Bool { r.place(x).flatMap(r.land.index).map { Self.ill(r.land[$0], f) < 0.9 && !shuns(v, $0, r) } ?? false }
            func game(_ people: Bool) -> BodyID? { nearest(v.id, r.stats(v.id)[.sight], r) { (Lore.species[$1.species]?.isSapient == true) == people && isPrey($0, $1, v, d, r) && isOpen($0) } }
            // People are the last thing anybody hunts: they come back with friends.
            if let x = game(false) ?? (v.s[.food] < 0.25 ? game(true) : nil) { r.tell(Tiding(.hunted, x, by: v.id, at: v.p)); return Aim(urge: v.urge, until: r.time + 14, who: x) }
            // Nothing in sight: it follows the tracks to where the game went.
            guard v.s[.food] < 0.4, let x = nearest(v.id, 40, r, { x, o in Lore.species[o.species]?.isSapient == false && isPrey(x, o, v, d, r) && isOpen(x) }), let q = r.place(x) else { return nil }; return Aim(urge: v.urge, until: r.time + 10, at: q, phase: 9) }) else { return .failed }
        if a.phase == 9 { return simd_distance(v.p, a.at) < 5 ? finish(v.id) : go(v.id, a.at, r) ? .going : finish(v.id, .failed) }
        guard let prey = a.who, let q = r.place(prey) else { return finish(v.id, .failed) }
        if a.phase == 1 { if r.time < a.next { r.people.order(v.id, .feed(prey)); return .going }; return finish(v.id) }
        // Its body bites by itself as well. What that kills is its meal too.
        guard r.isAlive(prey) || r.lastBlow[prey]?.by == v.id else { return finish(v.id, .failed) }; let rank = Float(creature(prey, r)?.s.rank ?? 1)
        if r.isAlive(prey) { if simd_distance(v.p, q) > 1 && !go(v.id, q, run: true, r) { return finish(v.id, .failed) }; r.people.order(v.id, .attack(prey))
            guard strike(v, prey, r) else { return .going }; if r.isAlive(prey) { r.souls[v.id]?[.food] += 0.04; return .going } }
        ate(v.id, 0.35 + rank * 0.15, creature(prey, r)?.e.tags.contains(.fish) == true ? .fish : .meat, by: prey, r)
        // The pack eats with whoever caught it.
        if r.isLaw("life.herds"), v.s[.family] != 0 { for x in r.members[v.s[.family]] ?? [] where x != v.id && r.isAlive(x) && far(x, q, r) < 7 && r.diet(x).contains(.meat) { ate(x, 0.15 + rank * 0.08, .meat, r) } }
        aims[v.id]?.phase = 1; aims[v.id]?.next = r.time + 2.5; aims[v.id]?.until = r.time + 5; return .going }

    /// One blow, if it is close enough and has got its breath back; true when it landed. From afar if it can.
    @discardableResult func strike(_ v: Life, _ prey: BodyID, _ r: Realm, _ times: Float = 1, _ w: Wound? = nil) -> Bool { guard (ready[v.id] ?? 0) <= r.time, let a = r.people.being(v.id), let b = r.people.being(prey) else { return false }; let d = simd_distance(SIMD2(a.place.x, a.place.y), SIMD2(b.place.x, b.place.y)), x = r.stats(v.id), size = r.build(v.id)?.stature ?? 1; let isNear = d < 1.1 * size
        let start = a.place + [0, 0, 0.6 * size], end = b.place + [0, 0, 0.4]
        guard isNear ? (r.people as? CrowdWorld)?.clearShot(from: start, to: end) != false : (v.c.shot != nil && d < 8 + x[.reach]) else { return false }
        ready[v.id] = r.time + Realm.duration(0.8) / Double(max(0.3, 1 + x[.haste]))
        let how = w ?? (isNear ? v.c.e.tags.contains(.beast) || v.c.e.tags.contains(.undead) ? .bite : v.c.e.tags.contains(.blunt) ? .crush : .claw : v.c.shot == .fireball ? .burn : v.c.shot == .acid ? .etch : v.c.shot == .ice || v.c.shot == .snowball ? .frost : .bullet)
        if !isNear, let shot = v.c.shot {
            let id = v.id, damage = x[.damage] * times * 0.6
            r.send(shot, by: id, at: prey, effect: .hunt(damage, how)); return false
        }
        r.harm(prey, x[.damage] * times, how, by: v.id); if how == .bite { r.tell(Tiding(.bitten, prey, by: v.id, at: SIMD2(b.place.x, b.place.y), cause: .bite)) }; return true }
    /// What a shot does besides hurting.
    func hit(_ s: Shot, _ id: BodyID, _ r: Realm) { switch s { case .fireball: r.afflict(id, "burning", for: 4); if let q = r.place(id), let i = r.land.index(q) { r.land.edit(i) { $0.fire = max($0.fire, 60) } }
        case .ice, .snowball: r.afflict(id, "slowed", for: 4); case .acid: r.afflict(id, "poisoned", for: 6); case .web, .bubble: r.afflict(id, "slowed", for: 5); default: break } }

    /// Those that wait at the water's edge; what they catch comes out of the shoal that everybody fishes, and when that is gone they try other water.
    func fish(_ v: Life, _ r: Realm) -> Pursuit { let shoals = r.part(TownsDomain.self); func holds(_ t: Tile) -> Float { (t.soil.isSea || t.water > 150) && t.taint < 60 ? 1 : 0 }
        guard r.diet(v.id).contains(.fish), var a = aim(v.id, v.urge, r, { let f = feet(v.s, v.c, r); func water(_ reach: Float, _ beyond: Float) -> Int? { tile(near: v.p, reach, r, tries: 20, beyond: beyond, feet: f, worth: holds).flatMap { shoals.hasFish(at: r.land.middle($0)) ? $0 : nil } }
            return (water(12, 0) ?? water(40, 12)).map { let q = r.land.middle($0); return Aim(urge: v.urge, until: r.time + 12 + Double(simd_distance(v.p, q)), at: q, tile: $0) } }) else { return .failed }
        if a.phase == 0 { if simd_distance(v.p, a.at) > 1.6 { if go(v.id, a.at, r) { return .going }; var bank: SIMD2<Float>?; r.land.around(a.tile) { if bank == nil, !isWet(r.land[$0]), !r.land[$0].isBarred { bank = r.land.middle($0) } }; guard let bank else { return finish(v.id, .failed) }; if simd_distance(v.p, bank) > 0.8 { return go(v.id, bank, r) ? .going : finish(v.id, .failed) } }; a.phase = 1; a.next = r.time + 2.5; aims[v.id] = a; r.people.order(v.id, .stay) }
        if r.time < a.next { return .going }; if r.dice.roll() < 0.6, shoals.fish(at: a.at, 0.05) { ate(v.id, 0.45, .fish, r) }; return finish(v.id) }
    func scavenge(_ v: Life, _ r: Realm) -> Pursuit { guard r.diet(v.id).contains(.carrion) else { return .failed }; let gore = r.part(GoreDomain.self)
        guard var a = aim(v.id, v.urge, r, { if let x = gore.nearest(v.p, within: r.stats(v.id)[.sight] + 5, { $0.meat > 0 && $0.species != v.s.species && $0.body != nil }), let b = x.body { return Aim(urge: v.urge, until: r.time + 14, who: b, at: x.at) }
            return tile(near: v.p, 10, r) { $0.growth == .bones ? 1 : 0 }.map { Aim(urge: v.urge, until: r.time + 10, at: r.land.middle($0), tile: $0) } }) else { return .failed }
        if simd_distance(v.p, a.at) > 1.1 { return go(v.id, a.at, r) ? .going : finish(v.id, .failed) }; if a.phase == 0 { a.phase = 1; a.next = r.time + 2; aims[v.id] = a }
        if let x = a.who { r.people.order(v.id, .feed(x)) }; if r.time < a.next { return .going }
        if let x = a.who { guard gore.eatBody(x, 0.35, r) else { return finish(v.id, .failed) }; ate(v.id, 0.35, .meat, r); if let i = r.land.index(a.at) { r.land.edit(i) { $0.blood = $0.blood > 40 ? $0.blood - 40 : 0 } } } else { guard r.land[a.tile].growth == .bones else { return finish(v.id, .failed) }; r.land.edit(a.tile) { $0.growth = .none; $0.stage = 0 }; ate(v.id, 0.3, .bones, r) }
        return finish(v.id) }
    /// Flower to flower to hive. Every third visit to a flower sets a new one beside it.
    func sip(_ v: Life, _ r: Realm) -> Pursuit { guard r.diet(v.id).contains(.flowers), var a = aim(v.id, v.urge, r, { tile(near: v.p, 10, r, tries: 20) { $0.growth == .flower ? 1 : $0.growth == .fruit ? 0.4 : 0 }.map { Aim(urge: v.urge, until: r.time + 14, at: r.land.middle($0), tile: $0) } }) else { return .failed }
        if a.phase == 0 { if simd_distance(v.p, a.at) > 0.9 { return go(v.id, a.at, r) ? .going : finish(v.id, .failed) }; let t = r.land[a.tile]; guard t.growth == .flower || t.growth == .fruit else { return finish(v.id, .failed) }; ate(v.id, 0.25, .honey, r)
            nectar[a.tile, default: 0] += 1; if nectar[a.tile]! >= 3 { nectar[a.tile] = nil; var free: [Int] = []; r.land.around(a.tile) { i in let n = r.land[i]; if n.growth == .none, n.cover == .none, !n.soil.isSea, !n.isBuilt, n.biome != .none { free.append(i) } }; if let i = r.dice.pick(free) { r.land.edit(i) { $0.growth = .flower; $0.stage = 20; $0.strain = t.strain }; r.tell(Tiding(.sprouted, by: v.id, at: r.land.middle(i), subject: .tile(i))) } }
            guard v.s.maker != 0, let h = r.structures[v.s.maker], h.kind == "beehive" else { return finish(v.id) }; a.phase = 1; a.at = h.middle; a.until = r.time + 14; aims[v.id] = a; return .going }
        if simd_distance(v.p, a.at) > 1.5 { return go(v.id, a.at, r) ? .going : finish(v.id, .failed) }; r.structures[v.s.maker]?.numbers["nectar", default: 0] += 1; return finish(v.id) }
    /// Sockets, tracks, magic: wherever a current leaks.
    func charge(_ v: Life, _ r: Realm) -> Pursuit { guard r.diet(v.id).contains(.current), let a = aim(v.id, v.urge, r, { tile(near: v.p, 12, r, tries: 18) { t in t.isBuilt || t.cover == .tracks || t.cover == .tangle ? 1 : t.magic > 25 ? 0.8 : [.cableJungle, .drywire, .portfield, .oldServers, .clockOrchard].contains(t.biome) ? 0.5 : 0 }.map { Aim(urge: v.urge, until: r.time + 10, at: r.land.middle($0), tile: $0) } }) else { return .failed }
        if simd_distance(v.p, a.at) > 1.5 { return go(v.id, a.at, r) ? .going : finish(v.id, .failed) }; r.souls[v.id]?[.food] += 0.35; r.souls[v.id]?[.current] += 0.6; if r.dice.roll() < 0.2 { r.land.edit(a.tile) { $0.magic = $0.magic > 20 ? $0.magic - 20 : 0 } }; return finish(v.id) }
    func dream(_ v: Life, _ r: Realm) -> Pursuit { guard r.diet(v.id).contains(.dreams), let a = aim(v.id, v.urge, r, { (nearest(v.id, 14, r) { x, s in !isBeast(s) && (r.has(status: "asleep", x) || r.has(status: "dreaming", x) || s[.sleep] < 0.35) && s.species != v.s.species }).map { Aim(urge: v.urge, until: r.time + 12, who: $0) } }) else {
            // With nobody asleep it makes do with stray magic.
            if let i = r.land.index(v.p), r.land[i].magic > 10 || [.carcosa, .lanternHollow, .oldServers, .nightGarden, .abyssShore].contains(r.land[i].biome) { r.souls[v.id]?[.food] += 0.08 }; return .failed }
        guard let x = a.who, let q = r.place(x), r.isAlive(x) else { return finish(v.id, .failed) }; if simd_distance(v.p, q) > 1.3 { return go(v.id, q, r) ? .going : finish(v.id, .failed) }
        r.souls[v.id]?[.food] += 0.5; r.cheer(x, -0.15, "I was dreaming of something. It is gone."); r.tell(Tiding(.stole, x, by: v.id, at: q, word: "dream")); return finish(v.id) }
    func honey(_ v: Life, _ r: Realm) -> Pursuit { guard r.diet(v.id).contains(.fruit), let a = aim(v.id, v.urge, r, { hive(near: v.p, 18, r) { $0.goods[.honey] ?? 0 > 0 }.map { Aim(urge: v.urge, until: r.time + 14, at: $0.middle, tile: Int($0.id)) } }), let h = r.structures[Ref(a.tile)] else { return finish(v.id, .failed) }
        if simd_distance(v.p, a.at) > 1.8 { return go(v.id, a.at, r) ? .going : finish(v.id, .failed) }; let n = h.goods[.honey] ?? 0; r.structures[h.id]?.goods[.honey] = 0; r.batter(h.id, 0.15, by: v.id); ate(v.id, 0.2 * Float(n), .honey, r); for b in h.residents where r.isAlive(b) { r.afflict(b, "angry", for: 10); grudges[b] = (v.id, r.time + 10) }; return finish(v.id) }
    func hive(near p: SIMD2<Float>, _ reach: Float, _ r: Realm, _ fits: (Structure) -> Bool) -> Structure? { r.structures.values.filter { $0.kind == "beehive" && simd_distance($0.middle, p) < reach && fits($0) }.min { (simd_distance($0.middle, p), $0.id) < (simd_distance($1.middle, p), $1.id) } }
}
