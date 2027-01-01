import simd
import VoxelEngine
import WorldSim

/// Hives, hills, cabinets, towers and lamps; who thinks afterwards; who turns up from nowhere.
extension LifeDomain {
    /// Bodies the cabinet hands out when it has no better idea.
    static let strange: [(id: String, tint: UInt32, glow: Float)] = [("glassbody", 0xBFE9F2, 0.2), ("mossbody", 0x6FA04A, 0), ("paperbody", 0xF4F1E6, 0), ("cloudbody", 0xDCE6F0, 0.1), ("lampbody", 0xF9D97A, 0.8), ("clockbody", 0xB98B45, 0.1), ("shadowbody", 0x2A2A3C, 0), ("soapbody", 0xC9B8F2, 0.2), ("woolbody", 0xE58FA8, 0), ("toastbody", 0xB87A45, 0)]
    private static func odd(_ id: String, _ name: String, _ line: String, _ tags: Tags, _ add: [Stat: Float], _ rules: Rule...) -> Entry { Entry(.trait, id, name, line) { $0.tags = tags; $0.add = add; $0.rules = rules; $0.group = "Strange bodies"; $0.rarity = .epic; $0.inherited = 0.6; $0.against = strange.map(\.id).filter { $0 != id }; $0.affectedBy = ["landmark.cabinet"] } }
    private static func mark(_ id: String, _ name: String, _ line: String, _ shape: @escaping (inout Entry) -> Void) -> Entry { Entry(.landmark, id, name, line, shape) }
    static let oddLore: [Entry] = [
        Entry(.trait, "awake", "Awake", "Asks about the rent, and who is in charge.") { $0.tags = [.person]; $0.add = [.wits: 4, .lifespan: 20]; $0.group = "Strange bodies"; $0.rarity = .legendary; $0.inherited = 0.9; $0.affectedBy = ["landmark.cabinet"]; $0.rules = [Rule(.always, if: [.chance(0.05)], .near(.person, radius: 4, .mood(0.05, "It said good evening. In a full sentence.")), .need(.company, -0.05))] },
        odd("glassbody", "Glass body", "Can be read from both sides.", [.glass, .bright], [.armour: 10, .health: -10], Rule(.to(.blast), .health(-30, .crush)), Rule(.always, if: [.not(.night)], .near(.dark, radius: 2, .mood(-0.03, "It dazzles.")))),
        odd("mossbody", "Moss body", "Soft to sit on; asks you not to.", [.plant, .wet], [.healing: 0.3], Rule(.always, if: [.ground(.water, above: 0.05)], .health(1, .age)), Rule(.always, if: [.ground(.fire, above: 0.05)], .health(-5, .burn))),
        odd("paperbody", "Paper body", "Creases when it thinks.", [.dry], [.pace: 0.15, .health: -20], Rule(.always, if: [.ground(.fire, above: 0.02)], .afflict("burning", 6)), Rule(.by(.talked), if: [.chance(0.2)], .tell(.learned))),
        odd("cloudbody", "Cloud body", "Partly here, with a chance of leaving.", [.flying, .wet], [.mass: -0.5, .stealth: 3], Rule(.always, if: [.chance(0.05)], .ground(.water, 0.1, radius: 1)), Rule(.to(.struck), .mood(0.4, "That was one of mine."))),
        odd("lampbody", "Lamp body", "Has to be asked to dim.", [.bright, .holy], [.sight: 3, .stealth: -5], Rule(.always, if: [.night], .near(.person, radius: 4, .need(.safety, 0.08)))),
        odd("clockbody", "Clockwork body", "On time, all of the time, about everything.", [.mechanical, .metal], [.armour: 15, .stewardship: 2], Rule(.to(.month), .mood(0.05, "Tick.")), Rule(.always, if: [.ground(.water, above: 0.3)], .health(-1, .shock))),
        odd("shadowbody", "Folded shadow", "Is where it was a moment ago.", [.dark, .hidden], [.stealth: 8, .health: -5], Rule(.always, if: [.night], .afflict("invisible", 2)), Rule(.always, if: [.not(.night), .chance(0.1)], .mood(-0.03, "Too much noon."))),
        odd("soapbody", "Soap body", "Slips out of conversations.", [.wet, .bright], [.pace: 0.1], Rule(.always, if: [.ground(.taint, above: 0.02)], .ground(.taint, -0.3, radius: 1)), Rule(.to(.bitten), .other(.mood(-0.2, "Tastes of lavender.")))),
        odd("woolbody", "Knitted body", "Has one loose end and guards it.", [.dry, .kind], [.armour: 6, .charm: 5], Rule(.always, if: [.chance(0.1)], .near(.living, radius: 2, .need(.warmth, 0.1))), Rule(.to(.maimed), .health(20, .hand))),
        odd("toastbody", "Toast body", "Falls buttered side down.", [.hot, .sweet, .dry], [.health: 10], Rule(.always, if: [.chance(0.05)], .near(.living, radius: 3, .need(.food, -0.03))), Rule(.always, if: [.ground(.water, above: 0.2)], .health(-3, .drowning))),
        mark("beehive", "Hive", "Open-plan office, six walls to a desk.") { $0.tags = [.sweet, .insect]; $0.gives = [.honey: 1]; $0.affects = ["species.bee", "species.bear", "growth.flower"]; $0.affectedBy = ["species.bee", "species.bear", "event.ruined"] },
        mark("anthill", "Anthill", "Built from crumbs of other buildings.") { $0.tags = [.insect]; $0.affects = ["species.beetle", "field.char", "event.sprouted"]; $0.affectedBy = ["species.beetle", "species.armadillo", "event.ruined"] },
        mark("cabinet", "Humming Cabinet", "Nobody installed it. Once a year its fans start.") { $0.tags = [.magic, .machine, .loud]; $0.affects = ["trait.awake", "species.wolffolk", "species.corgifolk", "status.stunned"] + strange.map { "trait." + $0.id }; $0.affectedBy = ["species.wolf", "species.dog", "event.month", "event.ruined"] },
        mark("freezer", "Freezer Tower", "The light inside stays on. Something keeps checking.") { $0.tags = [.cold, .machine]; $0.affects = ["species.frostling", "field.frost"]; $0.affectedBy = ["field.heat", "event.ruined", "event.hurt"] },
        mark("kiln", "Kiln Tower", "Fires pots, and at people.") { $0.tags = [.hot, .stone]; $0.affects = ["species.emberling", "field.fire", "status.burning"]; $0.affectedBy = ["field.water", "event.ruined", "event.hurt"] },
        mark("sundial", "Sundial Tower", "Always right, twice as smug.") { $0.tags = [.holy, .stone, .bright]; $0.affects = ["species.edgeling", "need.safety", "status.shielded"]; $0.affectedBy = ["event.ruined", "event.dawn", "event.hurt"] },
        mark("hummingLamp", "Humming Lamp", "Everything with wings, teeth or doubts comes to look.") { $0.tags = [.bright, .machine]; $0.affects = ["status.lured", "event.hurt", "species.butterfly"]; $0.affectedBy = ["event.dusk", "event.ruined"] },
        mark("mutteringLamp", "Muttering Lamp", "Says your name, and then something else about you.") { $0.tags = [.mad, .machine]; $0.affects = ["status.mad", "status.confused"]; $0.affectedBy = ["event.dusk", "event.ruined"] }]

    static let towers: [String: (guests: String, most: Int)] = ["freezer": ("frostling", 4), "kiln": ("emberling", 3), "sundial": ("edgeling", 3), "beehive": ("bee", 5), "anthill": ("beetle", 5)]
    static let ownMarks: Set<String> = ["beehive", "anthill", "cabinet", "freezer", "kiln", "sundial", "hummingLamp", "mutteringLamp"]
    /// Each landmark once a second, spread over the steps.
    func landmarks(_ r: Realm) { for b in r.structures.values.filter({ UInt64($0.id) % 30 == r.steps % 30 && Self.ownMarks.contains($0.kind) && $0.health > 0 }).sorted(by: { $0.id < $1.id }) { mind(b, r) } }
    private func mind(_ b: Structure, _ r: Realm) { let p = b.middle; func near(_ d: Float, _ fits: (BodyID, Soul) -> Bool) -> [BodyID] { var out: [BodyID] = []; r.people.near(p, d) { x in if !x.isDead, let s = r.souls[x.id], fits(x.id, s) { out.append(x.id) }; return true }; return out.sorted() }
        if let t = Self.towers[b.kind] { let mine = b.residents.filter { r.isAlive($0) && r.souls[$0]?.maker == b.id }; r.structures[b.id]!.residents = mine; r.structures[b.id]!.numbers["wait", default: 8] -= 1
            if mine.count < t.most, r.structures[b.id]!.numbers["wait"]! <= 0, census[t.guests] ?? 0 < (Lore.species[t.guests]?.limit ?? 40) { r.structures[b.id]!.numbers["wait"] = b.kind == "beehive" ? 15 : 25; if let x = r.create(t.guests, at: about(p, 1.6, r), shape: { $0.maker = b.id }) { r.structures[b.id]!.residents.append(x); r.tell(Tiding(.hatched, x, at: p, subject: .structure(b.id))) } } }
        switch b.kind {
        case "beehive": let n = b.numbers["nectar"] ?? 0; if n >= 4, b.goods[.honey] ?? 0 < 12 { r.structures[b.id]!.numbers["nectar"] = n - 4; r.structures[b.id]!.goods[.honey, default: 0] += 1 }; if let i = r.land.index(p), r.land.owner[i] != 0, b.goods[.honey] ?? 0 >= 3, r.groups[r.land.owner[i]] != nil { r.structures[b.id]!.goods[.honey]! -= 2; r.groups[r.land.owner[i]]!.goods[.honey, default: 0] += 2 }
            if let i = r.land.index(p), r.land[i].fire > 40 || r.land[i].heat < -45 { r.batter(b.id, 0.05) }
        // Workers bring in whatever lies about; the hill grows and the ground around it is better for it.
        case "anthill": if let i = tile(near: p, 5, r, worth: { max($0[.char], $0[.blood], $0.growth == .bones ? 1 : 0) }) { r.land.edit(i) { $0.char = 0; $0.blood = 0; if $0.growth == .bones { $0.growth = .grass; $0.stage = 20 } }; r.structures[b.id]!.numbers["built"] = min(1, (b.numbers["built"] ?? 0.2) + 0.02); r.tell(Tiding(.sprouted, at: r.land.middle(i), subject: .tile(i))) }
        case "cabinet": let isOn = r.isLaw("life.uplift") && Int(r.time / Realm.month) % 12 == 3; r.structures[b.id]!.isAwake = isOn; guard isOn else { return }
            // Curious animals gather while it hums; near the end it lets go.
            for x in near(14, { isBeast($1) && beasts[$0] == nil && walks[$0] == nil }).prefix(8) { go(x, about(p, 3, r), r) }
            let year = Double(Int(r.years)); if b.numbers["last"] != year, r.time.truncatingRemainder(dividingBy: Realm.month) > 3 { r.structures[b.id]!.numbers["last"] = year; r.structures[b.id]!.tier += 1; let some = near(10) { x, s in isBeast(s) && beasts[x] == nil && walks[x] == nil && !(Creature.of[s.species]?.e.tags.contains(.undead) ?? true) }; let q = SIMD3(p, r.people.footing(near: p)?.z ?? 0); show(.light, q + [0, 0, 1], q + [0, 0, 8], 2, 0x5FC9D6, 2, r)
                for x in some { if let y = r.place(x) { r.people.launch(x, SIMD3(simd_normalize(y - p + [0.01, 0.01]) * 2, 2)) }; r.afflict(x, "stunned", for: 3) }; var left = some; var risen: [BodyID] = []; for _ in 0..<3 where !left.isEmpty { let x = left.remove(at: r.dice.below(left.count)); ascend(x, r); if !isBeast(r.souls[x]!) { risen.append(x) } }
                // Whoever woke up together has at least that to talk about.
                for (a, b) in zip(risen, risen.dropFirst()) where r.isAlive(a) && r.isAlive(b) { body(r).friends(a, b, r) } }
        case "freezer": chill(p, 4) { $0.frost = UInt8(min(200, Int($0.frost) + 25)); $0.heat = max(-56, $0.heat) - 4 }; shootAt(b, .ice, 7, 14, "frozen", 2, r)
        case "kiln": chill(p, 2) { $0.heat = min(57, max(0, $0.heat)) + 3 }; if let i = r.land.index(p), r.land[i].water > 120 { r.batter(b.id, 0.04) }; shootAt(b, .fireball, 11, 22, "burning", 5, r)
        case "sundial": for x in near(9, { !isBeast($1) }) { r.souls[x]?[.safety] += 0.1 }; shootAt(b, .beam, 9, 20, nil, 0, r)
        case "hummingLamp": guard r.isNight || b.isGodmade else { return }; for x in near(16, { x, s in (Creature.of[s.species]?.e.tags).map { $0.contains(.insect) || $0.contains(.monster) || $0.contains(.mad) } ?? false && beasts[x] == nil }) { lures[x] = p; r.afflict(x, "lured", for: 3); go(x, about(p, 1, r), r) }; for x in near(1.6, { _, s in (Creature.of[s.species]?.e.tags).map { $0.contains(.insect) || $0.contains(.monster) } ?? false }) { r.harm(x, 25, .shock) }
        case "mutteringLamp": for x in near(8, { x, s in beasts[x] == nil && walks[x] == nil && !(Creature.of[s.species]?.e.tags.contains(.machine) ?? false) }) where r.dice.roll() < 0.06 { r.afflict(x, r.dice.roll() < 0.5 ? "mad" : "confused", for: 14) }
        default: break }
        func chill(_ p: SIMD2<Float>, _ d: Int, _ f: (inout Tile) -> Void) { for i in r.land.under(p, Brush(radius: d, shape: .spray), salt: r.steps) { r.land.edit(i, f) } } }
    /// A tower's shot at the nearest its guests cannot stand.
    private func shootAt(_ b: Structure, _ s: Shot, _ reach: Float, _ harm: Float, _ status: String?, _ seconds: Double, _ r: Realm) { guard r.steps / 30 % 3 == 0, let c = Creature.of[Self.towers[b.kind]!.guests] else { return }; let p = b.middle; var out: BodyID?, best = reach
        r.people.near(p, reach) { x in guard !x.isDead, let o = r.souls[x.id], o.maker != b.id, let k = Creature.of[o.species], o.species != c.s.id, !c.friends.contains(o.species) else { return true }; let n = k.e.tags.all.reduce(Float(c.foes.contains(o.species) ? -0.7 : 0)) { $0 + (c.e.regard[$1] ?? 0) }; let d = simd_distance(SIMD2(x.place.x, x.place.y), p); if n < -0.45, !(o.isGrown == false), d < best { best = d; out = x.id }; return true }
        guard let x = out, let q = r.people.being(x)?.place else { return }
        let top = SIMD3(p, (r.people.footing(near: p)?.z ?? q.z) + 3)
        r.send(s, by: nil, at: x, from: top, camp: r.groups[b.group]?.parent ?? 0, effect: .tower(harm, status, seconds)) }

    // MARK: Rising

    /// Up on two feet, or into some other body that thinks.
    func ascend(_ id: BodyID, _ r: Realm) { guard r.isAlive(id), let s = r.souls[id], isBeast(s), beasts[id] == nil, walks[id] == nil else { return }; r.heed(.being(id)); if let k = Lore.species[s.species]?.uplifted, let to = Lore.species[k], r.hasRoom(for: to), r.dice.roll() < 0.6 { r.turn(id, into: k) } else { r.gain(id, r.dice.pick(Self.strange)!.id); r.gain(id, "awake"); mind(id, r); if r.souls[id]!.name.isEmpty { r.souls[id]!.name = "Subject \(r.dice.below(900) + 100)" } }
        // A herd is no place for somebody with questions.
        if s[.family] != 0 { r.join(id, .family, 0) }; r.cheer(id, 0.6, "I should like to discuss the rent."); r.tell(Tiding(.evolved, id, at: r.place(id))); r.record("\(s.called) learned to think and asked who was in charge.", 0x5FC9D6, at: r.place(id), in: .places, of: .being(id)) }
    /// A beast's make has no reason in it, and without that nobody asks for a place at a fire. All who wake among one kind share a make that has.
    private func mind(_ id: BodyID, _ r: Realm) { guard let s = r.souls[id], let p = r.place(id), !r.can(id, .reason) else { return }
        let old = r.groups.values.filter { $0.kind == .make && $0.ended == nil && $0.make?.species == s.species && $0.traits.contains("uplifted") }.map(\.id).min()
        let g = old ?? { let n = body(r).newMake(s.species, by: id, at: p, r); r.groups[n]!.traits.subtract(Lore.find(.make, "uplifted")?.against ?? []); r.groups[n]!.traits.formUnion(["uplifted", "reason", "memory", "feeling", "speech"]); body(r).settle(n, r); return n }(); r.join(id, .make, g); r.renew(id) }
    /// What it leaves behind here once it is dead.
    func ended(_ id: BodyID, _ s: Soul, _ t: Tiding, _ r: Realm) { if beasts[id] != nil { fell(id, s, t, r) }; aims[id] = nil; lures[id] = nil; ready[id] = nil; walks[id] = nil; grudges[id] = nil; frights[id] = nil; if buried.remove(id) != nil { r.people.hide(id, false) } }

    // MARK: Turning up

    func room(_ k: Species, _ r: Realm) -> Int { min(k.limit, max(4, k.limit * r.land.tiles.count / 16_384)) }
    /// Wildlife for a new world, each where it feels at home, in companies if it keeps any.
    public func populate(_ r: Realm, _ much: Double) { guard much > 0 else { return }; survey(r); var tiles: [String: Int] = [:]; for (b, all) in Creature.wild { let n = (grounds[b]?.count ?? 0) * max(1, r.land.tiles.count / 8000); if n > 0 { for k in all { tiles[k, default: 0] += n } } }
        for k in tiles.keys.sorted() { guard let c = Creature.of[k], c.s.birth != .made else { continue }; let want = min(Int(Double(room(c.s, r)) * much), max(4, tiles[k]! / (c.s.rank >= 5 ? 220 : 70))); var n = 0, tries = 0; while n < want, tries < 40 { tries += 1; n += arrive(c, r, min(want - n, c.s.isHerd ? 5 : 2)) } }
        for b in [Biome.blossom, .luckyfield, .clockOrchard] { for _ in 0..<min(4, (grounds[b]?.count ?? 0) / 60) { if let i = r.dice.pick(grounds[b] ?? []) { set("beehive", at: r.land.middle(i), r) } } }; for _ in 0..<min(3, (grounds[.mosswood]?.count ?? 0) / 150) { if let i = r.dice.pick(grounds[.mosswood] ?? []) { set("anthill", at: r.land.middle(i), r) } }; count(r) }
    /// People for a new world: one band who came together, on dry ground with water and something to eat near by. Couples, a few with a child, each friends with the next. How many goes by the size of the land.
    @discardableResult public func settlers(_ kind: String, _ r: Realm) -> [BodyID] { guard let c = Creature.of[kind], c.s.isSapient else { return [] }; let f = feet(c, r), d = c.s.diet, mind = body(r); var camp: SIMD2<Float>?, most: Float = 0
        for _ in 0..<300 { let i = r.dice.below(r.land.tiles.count), t = r.land[i]; guard fits(c.s.habitat, t), !isWet(t), !t.isBuilt, r.land.owner[i] == 0, Self.ill(t, f) < 0.3 else { continue }; let p = r.land.middle(i); var food: Float = 0, firm = 0, hasWater = false
            for _ in 0..<16 { if let k = r.land.index(about(p, 8, r)) { food += Self.worth(r.land[k], d); if fits(.land, r.land[k]) { firm += 1 } }; if let k = r.land.index(about(p, 10, r)), isWet(r.land[k]) { hasWater = true } }
            let worth = (0.2 + food) * Float(firm) * (hasWater ? 1 : 0.2); if worth > most { most = worth; camp = p } }
        guard let camp else { return [] }; let couples = min(12, max(2, 4 * r.land.tiles.count / 16_384)); var band: [BodyID] = [], before: BodyID?
        func place() -> SIMD2<Float> { for _ in 0..<6 { let q = about(camp, 3, r); if let i = r.land.index(q), fits(.land, r.land[i]) { return q } }; return camp }
        for n in 0..<couples { guard let a = r.create(kind, at: place(), shape: { $0.sex = .female; $0[.food] = 0.9 }), let b = r.create(kind, at: place(), shape: { $0.sex = .male; $0[.food] = 0.9 }) else { continue }
            // Young enough to start something.
            let span = r.lifespan(kind), age = BodyDomain.grownAt(span) + span * (0.06 + 0.12 * Double(r.dice.roll())); for x in [a, b] { r.souls[x]!.born = r.years - age; if r.souls[x]![.make] == 0 { mind.welcome(x, r) } }
            mind.pair(a, b, r); band += [a, b]; if n % 2 == 0, let x = mind.child(a, b, r) { r.souls[x]!.born = r.years - BodyDomain.grownAt(span) * (0.2 + 0.5 * Double(r.dice.roll())); band.append(x) }
            if let before { mind.friends(before, a, r) }; before = b }
        for x in band { for y in band where x != y && (r.souls[x]!.feelings[y] ?? 0) < 0.35 { r.souls[x]!.feelings[y] = 0.35 } }; return band }
    func fits(_ habitat: Habitat, _ tile: Tile) -> Bool { Self.fits(habitat, tile) }
    static func fits(_ habitat: Habitat, _ tile: Tile) -> Bool { switch habitat {
        case .land: !isWet(tile) && !tile.isBarred
        case .water: isWet(tile)
        case .both: isWet(tile) || !tile.isBarred
        case .air: true
    } }
    /// How the land feels to one of a kind, before there is one.
    private func feet(_ c: Creature, _ r: Realm) -> Feet { var s = Soul(); s.traits = Set(c.s.traits); return feet(s, c, r) }
    /// Where a fire can stand up that was lit at `p`: there, or on the nearest ground that does not put it out again. Nil: nothing catches there.
    func hearth(_ p: SIMD2<Float>, _ r: Realm) -> SIMD2<Float>? { guard let c = Creature.of["fireElemental"], let i = r.land.index(p), !r.isRaining(over: p) else { return nil }; let f = feet(c, r)
        func burns(_ i: Int) -> Bool { let t = r.land[i]; return fits(c.s.habitat, t) && t[.water] <= c.wades && Self.ill(t, f) < Self.unbearable }
        if burns(i) { return p }; return r.land.under(p, Brush(radius: 6)).filter(burns).map(r.land.middle).min { simd_distance($0, p) < simd_distance($1, p) } }
    /// Where newcomers of a kind set foot in the world on their way to `home`: a port for those who use ports, the nearest edge they can walk from, or the beach where the sea left them. Those of the water and those somebody made are simply there.
    private func gate(_ c: Creature, to home: SIMD2<Float>, _ r: Realm) -> SIMD2<Float> { if c.s.biomes.contains(.portfield), let i = r.dice.pick(grounds[.portfield] ?? []), fits(c.s.habitat, r.land[i]) { return r.land.middle(i) }
        guard c.s.habitat != .water, c.s.birth != .made else { return home }; let f = feet(c, r), w = r.land.width, h = r.land.depth, shores = r.part(TownsDomain.self).charted(r).land, part = r.land.index(home).map { shores[$0] }; var out: SIMD2<Float>?, near = Float.infinity
        func look(_ i: Int) { let q = r.land.middle(i), d = simd_distance(q, home); if d < near, fits(c.s.habitat, r.land[i]), c.s.habitat == .air || shores[i] == part || (c.s.habitat == .both && r.land[i].soil.isSea), Self.ill(r.land[i], f) < Self.unbearable { near = d; out = q } }
        guard w > 2, h > 2 else { return home }; for _ in 0..<80 { let k = r.dice.below(2 * (w + h)); look(k < w ? w + k : k < 2 * w ? (h - 2) * w + k - w : k < 2 * w + h ? (k - 2 * w) * w + 1 : (k - 2 * w - h) * w + w - 2) }; if let out { return out }
        for _ in 0..<300 { let i = r.dice.below(r.land.tiles.count); guard !r.land[i].soil.isSea else { continue }; var isBeach = false; r.land.around(i) { if r.land[$0].soil.isSea { isBeach = true } }; if isBeach { look(i) } }; return out ?? home }
    /// A company of one kind somewhere in one of its homes, or on its way there from outside; how many found room.
    @discardableResult func arrive(_ c: Creature, _ r: Realm, _ n: Int, isNew: Bool = false) -> Int { let f = feet(c, r); guard n > 0, let b = r.dice.pick(c.s.biomes.filter { grounds[$0]?.isEmpty == false }) else { return 0 }; var spot: SIMD2<Float>?
        for _ in 0..<12 { guard let i = r.dice.pick(grounds[b]!) else { break }; if fits(c.s.habitat, r.land[i]), Self.ill(r.land[i], f) < Self.unbearable { spot = r.land.middle(i); break }
            if c.s.habitat == .water, let w = tile(near: r.land.middle(i), 14, r, tries: 30, worth: { isWet($0) ? 1 : 0 }) { spot = r.land.middle(w); break } }
        guard let home = spot else { return 0 }; let at = isNew ? gate(c, to: home, r) : home, isWalking = simd_distance(at, home) > 3; var done = 0, herd: Ref = 0
        for k in 0..<n { var q = k == 0 ? at : about(at, 2.5, r); if r.land.index(q).map({ fits(c.s.habitat, r.land[$0]) && Self.ill(r.land[$0], f) < Self.unbearable }) != true { q = at }; guard let id = r.create(c.s.id, at: q, shape: { $0.sex = c.s.birth == .live || c.s.birth == .eggs ? (done % 2 == 0 ? .female : .male) : .none; $0[.food] = 0.7 }) else { continue }; done += 1
            r.souls[id]!.born = r.years - Double(r.stats(id)[.lifespan] * (0.15 + r.dice.roll() * 0.3)); if c.s.isHerd, r.isLaw("life.herds") { if herd == 0 { herd = r.found(.family, "The Newly Arrived \(c.e.name)s", by: id) { $0.leader = id; $0.numbers["wild"] = 1 }; herds.insert(herd) }; r.join(id, .family, herd) }
            // It knows where it is going, and was born to that ground and not to the edge of the map.
            if isWalking { if b.info.adaptation != nil { r.gain(id, b.bornTrait) }; r.souls[id]!.needs[Need.food.rawValue] = 0.9; let q = k == 0 ? home : about(home, 2, r); r.souls[id]!.urge = "life.home"; r.souls[id]!.task = "Heading home"; aims[id] = Aim(urge: "life.home", until: r.time + 20 + Double(simd_distance(at, home)) * 1.5, at: r.land.index(q).map { fits(c.s.habitat, r.land[$0]) } == true ? q : home) } }; return done }
    /// Once a month: of which wild kinds a pair is left that can have young together, where the last few of a kind are, and which kinds do well.
    func pairs(_ r: Realm) { paired.removeAll(keepingCapacity: true); few.removeAll(keepingCapacity: true); var some: [String: [BodyID]] = [:]
        for (k, n) in census where n > 0 { guard let c = Creature.of[k], !c.s.isSapient else { continue }; if n > 40 { paired.insert(k) } else { some[k] = [] }; if n >= 6, c.s.rank >= 2, !c.s.biomes.isEmpty { thrived.insert(k) } }
        for (id, s) in r.souls where some[s.species] != nil && r.isAlive(id) && s.turnsBack == nil { some[s.species]!.append(id) }
        for (k, ids) in some { let c = Creature.of[k]!; guard c.s.birth == .live || c.s.birth == .eggs else { if ids.count > 1 || c.s.birth != .made && !ids.isEmpty { paired.insert(k) }; continue }
            // Too old is as good as gone; the young and the unhatched still count.
            let able = ids.sorted().filter { r.years - r.souls[$0]!.born < Double(r.stats($0)[.lifespan]) }, mothers = able.filter { r.souls[$0]!.sex == .female }, fathers = able.filter { r.souls[$0]!.sex == .male }
            if mothers.contains(where: { a in fathers.contains { !BodyDomain.isKin(a, $0, r) } }) { paired.insert(k) }; if ids.count <= 12 { few[k] = able.filter { r.souls[$0]!.isGrown && !r.souls[$0]!.isEgg } } } }
    /// Whether killing one more could be the end of its kind here.
    public func isScarce(_ species: String) -> Bool { guard let c = Creature.of[species], !c.s.isSapient, !c.s.biomes.isEmpty else { return false }; let n = census[species] ?? 0; return n > 0 && (n < 5 || n <= 40 && !paired.contains(species)) }
    /// The last of a kind that once did well here. Somebody notices, and whoever did it has to live with the quiet.
    func last(_ s: Soul, _ t: Tiding, _ r: Realm) { let k = s.species; guard census[k] ?? 0 <= 0, let c = Creature.of[k], thrived.remove(k) != nil else { return }; lost[k] = r.years; let name = c.e.name.lowercased()
        guard let killer = t.other, let o = r.souls[killer] else { quiet[k] = Quiet(text: "The last \(name) died" + (t.cause.map { " " + GoreDomain.word($0.rawValue) } ?? "") + ". Nobody noticed for a year.", at: t.at); return }
        guard r.has(killer, tag: .person) else { quiet[k] = Quiet(text: "Nobody has seen \(TalesDomain.article(name)) for a year. The last one was eaten, or near enough. \(Creature.of[o.species]?.e.name ?? "Something") did it and was hungry again by supper.", at: t.at); return }
        quiet[k] = nil
        r.record("\(o.called)" + (r.groups[o[.village]].map { " of \($0.name)" } ?? "") + " killed the last \(name). Supper was eaten in silence.", 0xB98B45, at: t.at, in: .places, of: .being(killer)); r.remember(killer, "Killed the last \(name)", about: nil, at: t.at, weight: 0.9)
        if o[.village] != 0 { for x in (r.members[o[.village]] ?? []).sorted() where r.isAlive(x) { r.cheer(x, -0.08, "That was the last \(name). It is quiet out there.") } } }
    /// Once a month: most kinds that are gone walk back in before anybody has missed them. One that stays away for a year is missed.
    func missed(_ r: Realm) { for k in quiet.keys.sorted() {
        if census[k] ?? 0 > 0 { quiet[k] = nil; lost[k] = nil } else if r.years - (lost[k] ?? r.years) >= 1, let q = quiet.removeValue(forKey: k) { r.record(q.text, 0xB98B45, at: q.at, in: .places) } } }
    /// Once a month: a kind with no pair left gets company from beyond the edge, and rarely somebody odd turns up.
    func arrivals(_ r: Realm) { guard r.isLaw("life.arrivals"), r.plan.shape != .blank else { return }; for b in Biome.allCases { guard let all = Creature.wild[b], grounds[b]?.count ?? 0 >= 8, r.dice.roll() < 0.35, let k = r.dice.pick(all), let c = Creature.of[k], c.s.birth != .made || k == "sweeper" || k == "drone" || k == "courtier" else { continue }
            let had = census[k] ?? 0; guard !paired.contains(k), had < room(c.s, r), arrive(c, r, c.s.isHerd ? 4 : 2, isNew: true) > 0 else { continue }; paired.insert(k)
            if had <= 0, let since = lost.removeValue(forKey: k), quiet.removeValue(forKey: k) == nil { let gone = Int(r.years - since); r.record(gone < 2 ? "Back already: the \(c.e.name.lowercased())." : "Seen again after \(gone) years: the \(c.e.name.lowercased()).", 0x8FB36A, at: r.souls.filter { $0.value.species == k && r.isAlive($0.key) }.map(\.key).min().flatMap { r.place($0) }, in: .places) } } }
    /// Big things are drawn by what the ground has become.
    func omens(_ r: Realm) { guard r.isLaw("life.giants"), r.plan.shape != .blank, beasts.count < 3 else { return }; let area = max(1, grounds.values.reduce(0) { $0 + $1.count }); func share(_ b: Biome) -> Float { Float(grounds[b]?.count ?? 0) / Float(area) }
        var hot = 0, n = 0, metal = false; for i in stride(from: Int(r.steps % 37), to: r.land.tiles.count, by: 37) { n += 1; let t = r.land[i]; if t.heat > 30 || t.fire > 0 || t.cover == .solder { hot += 1 }; if t.isBuilt { metal = true } }
        // The louder the ground calls, the sooner somebody comes: from nothing at the edge of hearing to one month in eight.
        var calls: [(kind: String, force: Float)] = []; func call(_ k: String, _ much: Float, over least: Float) { if much > least { calls.append((k, min(1, much / least - 1))) } }
        let heat = Float(hot) / Float(max(1, n)); call("kaiju", heat, over: 0.04); call("wyrm", heat, over: 0.04); call("golem", share(.mosswood), over: 0.2); if r.isNight { call("deepOne", share(.abyssShore), over: 0.03) }; if r.age == .yellowSign { calls.append(("yellowKing", 1)) } else { call("yellowKing", share(.carcosa), over: 0.05) }; if metal, r.age == .twinMoons { calls.append(("saucer", 1)) }
        if let k = r.dice.pick(calls), r.dice.roll() < 0.12 * k.force, census[k.kind] ?? 0 == 0 { summon(k.kind, r) } }

    // MARK: Powers

    private static let shapes: [(id: String, name: String, hint: String, icon: [String])] = [
        ("beehive", "Hive", "Bees move in and see to the flowers", ["...yy...", "..yoyy..", ".yyyyoy.", ".oyyyyy.", ".yykkyy.", ".yokkyo.", "..yyyy..", "...oo..."]),
        ("anthill", "Anthill", "Beetles and ants tidy the ground around it", ["........", "...n....", "..nNn...", "..nnnn..", ".nNkkn..", ".nnkknn.", "nnNnnnNn", "........"]),
        ("cabinet", "Humming cabinet", "Once a year it changes whoever stands close", [".GGGGGG.", ".GccccG.", ".GkkkkG.", ".GcrccG.", ".GkkkkG.", ".GcclcG.", ".GkkkkG.", ".GGGGGG."]),
        ("freezer", "Freezer tower", "Frostlings guard it, and it shoots ice", ["..kkkk..", ".kwccbk.", ".kwcbck.", ".kGGGGk.", ".kwccbk.", ".kwkcbk.", ".kwccbk.", ".kkkkkk."]),
        ("kiln", "Kiln tower", "Emberlings guard it, and it throws fire", ["...oo...", "..royr..", "..RrrR..", "..RkkR..", ".RroyrR.", ".RryorR.", ".RRRRRR.", "RRRRRRRR"]),
        ("sundial", "Sundial tower", "Edgelings guard it and people sleep better", ["...k....", "...kyk..", ".kkwyok.", ".kyyyyk.", "..kwwk..", "..kwgk..", ".kwwggk.", ".kkkkkk."]),
        ("hummingLamp", "Humming lamp", "Calls insects and monsters, and stings them", ["..kkkk..", ".kyyyyk.", ".ywyywy.", ".yyyyyy.", "..kyyk..", "...kk...", "...kk...", "..kkkk.."]),
        ("mutteringLamp", "Muttering lamp", "Whoever stays near loses the thread", ["..kkkk..", ".kppppk.", ".pwppwp.", ".ppkkpp.", "..kppk..", "...kk...", "..k.k...", "..kkkk.."])]
    public static let powers: [Power] = shapes.map { Power("life.place." + $0.id, .life, "Hives and towers", $0.name, $0.hint, .click, icon: $0.icon) } + [
        Power("life.rise", .life, "Strange things", "Wake its mind", "An animal stands up and starts asking questions", .brush, icon: ["..cccc..", ".c....c.", "c..yy..c", "c.yyyy.c", "c.yyyy.c", ".c.yy.c.", "..cggc..", "...gg..."]),
        Power("life.stock", .life, "Strange things", "Stock the wild", "Animals that belong to this ground arrive", .click, icon: ["........", ".n...n..", ".nn.nn..", ".nnnnn..", ".nknkn..", ".nnnnn..", "..nmn...", "...n...."]),
        Power("life.coral", .life, "Strange things", "Coral", "Grows in shallow water until it is an island", .brush, icon: [".m...m..", ".m.m.m.o", ".mmm.m.o", "...m.mmo", "..om..m.", "..oo.mm.", "...ommo.", "..mmmmo."])]
    /// Builds one of the landmarks, if there is room; its number.
    @discardableResult func set(_ kind: String, at p: SIMD2<Float>, _ r: Realm, byGod: Bool = false) -> Ref? { guard let c = r.land.index(p), !isWet(r.land[c]), !r.land[c].isBarred else { return nil }; let m = r.land.middle(c), half: Float = kind == "beehive" || kind.hasSuffix("Lamp") ? 0.5 : 1, low = m - half, high = m + half; guard r.people.isFree(low, high), !r.structures.values.contains(where: { $0.low.x < high.x && $0.high.x > low.x && $0.low.y < high.y && $0.high.y > low.y }) else { return nil }
        let n = r.ref(); var b = Structure(id: n, kind: kind, low: low, high: high); b.isGodmade = byGod; b.isAwake = kind != "cabinet"; if kind == "anthill" { b.numbers["built"] = 0.2 }; b.numbers["wait"] = 2; r.structures[n] = b; r.tell(Tiding(.built, at: m, subject: .structure(n)))
        r.onUndo { r in for id in r.souls.keys where r.souls[id]?.maker == n { r.souls[id]?.maker = 0 } }
        return n }
    public func wield(_ s: Stroke, _ r: Realm) -> String? { switch s.power {
        case "life.leave": guard let id = s.beings.first else { return "Choose a giant." }; return sendAway(id, r)
        case _ where s.power.hasPrefix("life.place."): return set(String(s.power.dropFirst(11)), at: s.at, r, byGod: true) == nil ? "It needs dry, empty ground." : nil
        case "life.rise": var all = s.beings; if all.isEmpty { r.people.near(s.at, Float(s.brush.radius) + 0.7) { if !$0.isDead { all.append($0.id) }; return true } }; let some = all.sorted().filter { r.souls[$0].map(isBeast) ?? false && beasts[$0] == nil && walks[$0] == nil }; for id in some { ascend(id, r) }; return some.isEmpty ? (s.isFirst ? "Nobody here is an animal, or not any more." : nil) : nil
        // The same seeded choice the pointer showed, so what was pictured is what arrives.
        case "life.stock":
            guard let (c, plans) = s.stocking(on: SpawnGround(r)) else { return "Nothing wild belongs to this ground." }
            var n = 0
            for (k, plan) in plans.enumerated() where plan.failure == nil {
                let p = SIMD2(plan.place.x, plan.place.y)
                if r.create(c.s.id, at: p, arrival: plan, shape: { $0.sex = $0.sex == .none ? .none : k % 2 == 0 ? .female : .male }) != nil { n += 1 }
            }
            r.counts["stocked", default: 0] += n
            return n == 0 ? "No room to stand." : "\(c.e.name), \(n) of them."
        case "life.coral": var n = 0; for i in r.land.under(s.at, s.brush, salt: s.salt) where (r.land[i].soil == .shallows || r.land[i].soil == .ocean) && !r.land[i].isBuilt && r.land[i].growth != .coral { r.land.edit(i) { $0.growth = .coral; $0.stage = 40 }; n += 1 }; return n == 0 && s.isFirst ? "Coral wants shallow water." : nil
        default: return nil } }
    public func foretell(_ s: Stroke, _ r: Realm) -> String? { guard let i = r.land.index(s.at) else { return nil }; if s.power.hasPrefix("life.place."), isWet(r.land[i]) || r.land[i].isBarred { return "no room here" }; if s.power == "life.stock" { return Creature.wild[r.land[i].biome].map { "\($0.count) kinds belong here" } ?? "nothing wild belongs here" }; if s.power == "life.rise", let id = s.beings.first, let k = r.souls[id] { return Lore.species[k.species]?.uplifted.flatMap { Creature.of[$0]?.e.name }.map { "may join the \($0)" } ?? "a strange body" }; return nil }

    // MARK: Told in windows

    static let foods: [(Diet, String)] = [(.grass, "grass"), (.leaves, "leaves"), (.fruit, "fruit"), (.flowers, "flowers"), (.grain, "grain"), (.mushrooms, "mushrooms"), (.meat, "meat"), (.carrion, "carrion"), (.blood, "blood"), (.fish, "fish"), (.insects, "insects"), (.algae, "algae"), (.wood, "wood"), (.minerals, "ore"), (.current, "current"), (.dreams, "dreams"), (.sunlight, "sunlight"), (.solder, "hot solder"), (.ownKind, "its own kind, at a pinch"), (.souls, "souls")]
    public func describe(_ s: Subject, _ r: Realm) -> [Page.Section] { switch s {
        case let .being(id): guard let k = r.souls[id], let c = Creature.of[k.species] else { return [] }; let d = diet(id, r); var l = [Page.Line("Lives on", d.isEmpty ? "nothing at all" : Self.foods.filter { d.contains($0.0) }.map(\.1).joined(separator: ", ")), Page.Line("Of its kind", "\(census[k.species] ?? 0)")]
            if !c.s.biomes.isEmpty { l.append(Page.Line("At home in", c.s.biomes.compactMap { Lore.find(.biome, "\($0)")?.name.lowercased() }.joined(separator: ", "))) }; if let g = r.groups[k[.family]], herds.contains(g.id) { l.append(Page.Line("Runs with", g.name, link: .group(g.id))); if let a = g.leader { l.append(Page.Line("Leader", a == id ? "itself" : r.souls[a]?.displayName ?? "", link: .being(a))) } }
            if let h = r.structures[k.maker] { l.append(Page.Line("Came from", Lore.find(.landmark, h.kind)?.name ?? h.kind, link: .structure(h.id))) }; if let u = c.s.uplifted, let e = Creature.of[u]?.e { l.append(Page.Line("Could become", e.name)) }; if let g = grudges[id], g.until > r.time { l.append(Page.Line("Cross with", r.souls[g.who]?.displayName ?? "", link: .being(g.who))) }; if let b = beasts[id] { l += b.told(r) }; return [Page.Section("Nature", l)]
        case let .structure(x): guard let b = r.structures[x], Self.ownMarks.contains(b.kind) else { return [] }; var l: [Page.Line] = []; if let t = Self.towers[b.kind] { l.append(Page.Line(Words.species(t.guests), "\(b.residents.filter { r.isAlive($0) }.count) of \(t.most)")) }; if b.kind == "beehive" { l.append(Page.Line("Honey", "\(b.goods[.honey] ?? 0)")) }; if b.kind == "cabinet" { l.append(Page.Line("Hums", b.isAwake ? "now" : "in month four")); l.append(Page.Line("Pulses so far", "\(b.tier)")) }; if b.kind == "anthill" { l.append(Page.Line("Built", bar: Float(b.numbers["built"] ?? 0))) }; return l.isEmpty ? [] : [Page.Section("Inside", l)]
        case let .tile(i): guard r.land.tiles.indices.contains(i), let all = Creature.wild[r.land[i].biome], !all.isEmpty else { return [] }; return [Page.Section("Wild here", all.sorted().compactMap { k in Creature.of[k].map { Page.Line($0.e.name, "\(census[k] ?? 0)") } })]
        default: return [] } }
}
