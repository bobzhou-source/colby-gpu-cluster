import XCTest
import simd
import VoxelEngine
import WorldSim
@testable import GodWorld

final class TalesTests: XCTestCase {
    /// Two small kingdoms with one of everything a window can be about.
    struct Rich { let t: Trial, folk: [BodyID], subjects: [(String, Subject)] }
    /// Whatever can stand in the world can be clicked.
    func testEveryCreatureHasACardThatOpens() {
        let t = Trial(side: 96), r = t.r
        for k in Lore.species.keys.sorted() {
            for p in [SIMD2<Float>(48, 48), SIMD2(2, 2)] { guard let id = r.create(k, at: p) else { continue }
                XCTAssertFalse(r.page(.being(id)).sections.isEmpty, k); r.erase(id); break }
        }
    }
    /// A house taken back after somebody has moved in leaves nobody living nowhere.
    func testTakingBackAHouseTurnsOutWhoeverMovedIn() throws {
        let t = Trial(side: 96), r = t.r, ids = (0..<4).compactMap { r.create("human", at: [48 + Float($0), 48]) }
        _ = try XCTUnwrap(r.part(TownsDomain.self).settle(nil, at: [48, 48], r)); let had = Set(r.structures.keys)
        for q in [SIMD2<Float>(54, 48), SIMD2(48, 54), SIMD2(42, 48), SIMD2(54, 54)] where Set(r.structures.keys) == had { var s = Stroke("towns.raise.house", at: q); s.isLast = true; _ = r.wield(s) }
        let house = try XCTUnwrap(r.structures.keys.first { !had.contains($0) }); r.souls[ids[0]]!.home = house; r.souls[ids[1]]!.maker = house; r.structures[house]!.residents = [ids[0]]
        _ = r.undo(); XCTAssertNil(r.structures[house]); XCTAssertEqual(r.souls[ids[0]]?.home, 0); XCTAssertEqual(r.souls[ids[1]]?.maker, 0); XCTAssertEqual(r.faults(), [])
    }
    func rich() throws -> Rich { let t = Trial(side: 96), r = t.r; var folk: [BodyID] = []; for i in 0..<24 { let a = i < 12, p = SIMD2<Float>(a ? 20 : 70, a ? 20 : 70) + SIMD2(Float(i % 4), Float(i % 12 / 4)); folk.append(r.create("human", at: p) { $0.name = "Person \(i)"; $0.born = -25; $0.isGrown = true; $0.sex = i % 2 == 0 ? .female : .male }!) }
        let st = r.part(StatesDomain.self), hand = r.part(HandDomain.self); func own(_ v: Ref, _ p: SIMD2<Float>) { for i in r.land.under(p, Brush(radius: 6)) { r.land.owner[i] = v } }
        var towns: [Ref] = []; for (n, a) in [folk.prefix(6), folk[6..<12], folk.suffix(12)].enumerated() { let v = r.found(.village, "Town \(n)", by: a.first!); for id in a { r.join(id, .village, v) }; r.groups[v]!.leader = a.first!; r.souls[a.first!]!.office = "leader"; own(v, n == 0 ? [20, 20] : n == 1 ? [34, 20] : [70, 70]); towns.append(v) }
        XCTAssertNil(st.found(.kingdom, by: folk[0], r)); XCTAssertNil(st.found(.kingdom, by: folk[12], r)); let k = r.groups[towns[0]]!.parent, l = r.groups[towns[2]]!.parent; XCTAssertNotEqual(k, 0); XCTAssertNotEqual(l, 0); XCTAssertNil(st.move(village: towns[1], to: k, r))
        for g in [GroupKind.clan, .culture, .religion, .language, .family] { for f in [0, 12] { if r.souls[folk[f]]![g] == 0 { _ = st.found(g, by: folk[f], r) } } }
        for id in folk.prefix(12) { for g in [GroupKind.clan, .culture, .religion, .language] { r.join(id, g, r.souls[folk[0]]![g]) } }
        _ = hand.establish(.army, Array(folk[2..<5]), r); XCTAssertNil(st.declare(k, on: l, r)); let book = r.found(.book, "On Ladders", by: folk[1]) { $0.text = Lore.all(.book).first?.id ?? "" }, plot = r.found(.plot, "A plan", by: folk[3]) { $0.text = Schemes.plans[0].id }; r.join(folk[3], .plot, plot)
        let house = r.ref(); r.structures[house] = Structure(id: house, kind: "house", low: [18, 24], high: [20, 26]); r.structures[house]!.group = towns[0]; r.structures[house]!.residents = [folk[1]]; r.souls[folk[1]]!.home = house; r.structures[house]!.done = 1
        let cloud = r.ref(); r.clouds[cloud] = Cloud(id: cloud, kind: Lore.all(.weather).first!.id, at: [30, 30, 8], drift: [0.1, 0], size: 4, left: 60); r.afflict(folk[1], Lore.all(.status).first!.id, for: 60); r.souls[folk[1]]!.lover = nil
        r.land.edit(20 * 96 + 21) { $0.biome = .meadow }
        let lineage = r.part(BodyDomain.self).newMake("human", by: folk[0], at: [20, 20], r)
        for id in folk.prefix(12) { r.join(id, .make, lineage) }
        hand.keep(try XCTUnwrap(hand.mould(of: folk[1], r)), r); t.run(0.1)
        var out: [(String, Subject)] = [("being", .being(folk[1])), ("king", .being(folk[0])), ("structure", .structure(house)), ("cloud", .cloud(cloud)), ("tile", .tile(20 * 96 + 21)), ("world", .world), ("village", .group(towns[0])), ("kingdom", .group(k)), ("war", .group(try XCTUnwrap(st.wars(of: k, r).first))), ("book", .group(book)), ("plot", .group(plot))]
        for g in [GroupKind.clan, .culture, .religion, .language, .family, .army, .make] { let x = r.souls[g == .army ? folk[2] : folk[0]]![g]; XCTAssertNotEqual(x, 0, "\(g)"); if x != 0 { out.append(("\(g)", .group(x))) } }
        return Rich(t: t, folk: folk, subjects: out) }
    struct Use { var power: String, value: Value?, isButton = false }
    /// All a reader sees, without numbers that only name a thing.
    func text(_ p: Page) -> String { var o = "\(p.title)|\(p.subtitle)|\(p.isFavourite)\(p.banner.map { "\($0)" } ?? "")\n"; for s in p.sections { o += "[\(s.tab)/\(s.title)]\n"; for b in s.blocks { switch b { case let .lines(l): for x in l { o += "\(x.label)=\(x.value)=\(x.bar ?? -1)=\(x.why ?? "")"; switch x.control { case let .toggle(v)?: o += "\(v)"; case let .text(v)?: o += v; case let .number(v, _)?: o += "\(v)"; case let .colour(v)?: o += "\(v)"; case let .choice(all, now, _)?: o += now.map { n in all.first { $0.id == n }?.name ?? "" }.joined(); default: break }; o += "\n" }
        case let .board(c, _, _): o += c.map { "\($0.id)\($0.glow)" }.joined(separator: ",") + "\n"; case let .graph(g): o += "\(g.map(\.points))\n" } } }; return o }
    func uses(_ p: Page, selectedGene: Int?) -> [Use] { p.sections.flatMap(\.blocks).flatMap { b -> [Use] in switch b {
        case let .lines(l): return l.compactMap { x in guard let k = x.power, x.why == nil, let c = x.control else { return nil }; switch c { case .button: return Use(power: k, value: nil, isButton: true); case let .toggle(v): return Use(power: k, value: .switched(!v)); case let .text(v): return Use(power: k, value: .text(v.isEmpty ? "Marmalade" : v + "x")); case let .colour(v): return Use(power: k, value: .colour(v ^ 0x0F0F0F))
            case let .number(v, r): let w = r.upperBound - r.lowerBound; return Use(power: k, value: .number((v > r.lowerBound + w / 2 ? r.lowerBound + w / 4 : r.upperBound - w / 4).rounded())); case let .choice(all, now, many): guard let o = all.first(where: { !now.contains($0.id) && !["", "0", "new"].contains($0.id) }) ?? all.first(where: { !now.contains($0.id) }) else { return nil }; return Use(power: k, value: many ? .list(now + [o.id]) : .text(o.id)) } }
        case let .board(c, _, k): guard let k else { return [] }; let selected = k == "hand.group.gene" ? selectedGene : nil; let off = c.indices.first { $0 != selected && c[$0].glow == 0 }, on = c.indices.first { $0 != selected && c[$0].glow == 1 }; return [off, on].compactMap { $0 }.map { Use(power: k, value: .cell($0, c[$0].id)) }
        case .graph: return [] } } }

    func testEveryControlOnEveryPageChangesWhatItSaysAndCanBeTakenBack() throws { let w = try rich(), r = w.t.r; var tried = 0
        // Said aloud, or shown in the world and not in the window.
        let silent: Set<String> = ["hand.be.poke", "hand.be.heal", "hand.be.goHome", "hand.be.cleanse", "hand.thing.awake"]
        for (name, initial) in w.subjects { var s = initial; r.watched = s; let selected: Int? = if case let .group(g) = s { r.groups[g]?.selectedGene } else { nil }; let list = uses(r.page(s), selectedGene: selected); XCTAssertGreaterThan(list.count, 1, name); let at: SIMD2<Float> = if case let .being(id) = s { r.place(id)! } else { [20, 20] }
            for u in list where u.power.hasPrefix("hand.") { let hand = r.part(HandDomain.self), setups = hand.kept.map(\.value), active = hand.keptIndex, before = text(r.page(s)); let said = r.wield(Stroke(u.power, at: at, hit: s, value: u.value)), after = text(r.page(s)); tried += 1
                if u.power == "hand.be.keep" {
                    XCTAssertEqual(hand.kept.count, setups.count + 1)
                    guard case let .being(id) = s else { return XCTFail("A set-up must come from a being") }
                    XCTAssertEqual(hand.keptNow?.value, hand.mould(of: id, r))
                } else if after == before, !silent.contains(u.power) { XCTFail("\(name): \(u.power) \(u.value.map { "\($0)" } ?? "") changed nothing: \(said ?? "-")") }
                if u.power == "hand.be.erase", case let .being(id) = s { XCTAssertNil(r.souls[id]); XCTAssertNil(r.people.being(id)) }
                _ = r.undo(); s = try XCTUnwrap(r.watched)
                XCTAssertEqual(hand.kept.map(\.value), setups); XCTAssertEqual(hand.keptIndex, active)
                let back = text(r.page(s)); if back != before { let a = before.split(separator: "\n"), b = back.split(separator: "\n"); let d = zip(a, b).first { $0 != $1 }; XCTFail("\(name): \(u.power) not taken back: \(d.map { "\($0.0.prefix(200)) -> \($0.1.prefix(200))" } ?? "\(a.count) lines, now \(b.count)")") }
                if case let .being(id) = s, r.souls[id] == nil { XCTFail("\(name): \(u.power) lost it"); break } } }; XCTAssertGreaterThan(tried, 300) }
    func testAHealthyFounderNeedsVaccinationForSpecificProtection() throws {
        let t = Trial(), r = t.r, p: SIMD2<Float> = [12, 12]
        let id = try XCTUnwrap(r.create("human", at: p) { $0.immunityGene = 0.5; $0.born = -25 })
        XCTAssertTrue((0.4...0.7).contains(r.resistance(id)))
        XCTAssertFalse(text(r.page(.being(id))).contains("Protected against="))
        r.souls[id]!.immunityGene = 1
        let strong = r.resistance(id)
        XCTAssertGreaterThan(strong, 0.85); XCTAssertLessThan(strong, 1)
        XCTAssertFalse(text(r.page(.being(id))).contains("Protected against="))
        _ = r.wield(Stroke("gifts.vaccinate", at: p))
        XCTAssertEqual(r.resistance(id), strong)
        let page = text(r.page(.being(id)))
        let protection = try XCTUnwrap(page.split(separator: "\n").first { $0.hasPrefix("Protected against=") })
        for illness in Illnesses.all { XCTAssertTrue(protection.contains(illness.entry.name)) }
    }
    func testInheritedResistanceCanBeEditedWithoutChangingRecentMeals() throws {
        let t = Trial(), r = t.r
        let id = try XCTUnwrap(r.create("human", at: [12, 12]) { $0.immunityGene = 0.25; $0.nutrition = 0.5; $0.born = -25; $0.traits.insert("immune-coughing") })
        let before = text(r.page(.being(id)))
        XCTAssertTrue(before.contains("Inherited resistance=25%"))
        let cough = try XCTUnwrap(Illnesses.byStatus["coughing"])
        XCTAssertTrue(before.contains("Protected against=\(cough.entry.name)"))
        let reasons = r.immunity(id).reasons
        XCTAssertFalse(reasons.isEmpty)
        for (reason, _) in reasons { XCTAssertTrue(before.contains("\(reason)="), reason) }
        _ = r.wield(Stroke("hand.be.immunityGene", at: [12, 12], hit: .being(id), value: .number(80)))
        XCTAssertEqual(r.immunityGene(id), 0.8); XCTAssertEqual(r.souls[id]?.nutrition, 0.5)
        XCTAssertTrue(text(r.page(.being(id))).contains("Inherited resistance=80%"))
        _ = r.undo(); XCTAssertEqual(text(r.page(.being(id))), before)
    }
    func testEveryUrgeStatAndTraitHasItsReason() throws { let w = try rich(), r = w.t.r, id = w.folk[1]; let strong = try XCTUnwrap(Lore.all(.trait).first { $0.add[.damage] ?? 0 > 0 }); r.gain(id, strong.id); r.souls[id]!.urge = Lore.urges.first { !$0.ifs.isEmpty }!.id; let t = text(r.page(.being(id))); XCTAssertTrue(t.contains("\(strong.name)")); XCTAssertTrue(t.contains("Because=")) ; XCTAssertTrue(t.contains("to begin with")) }
    func testListsZonesMarksAndGraphsFollowTheWorld() throws { let w = try rich(), r = w.t.r, d = r.part(TalesDomain.self)
        for l in [Layer.beings, .biomes, .warmth, .crowds, .kingdoms, .villages, .clans, .cultures, .religions, .languages, .families, .makes, .armies, .wars, .plots, .books] { XCTAssertFalse(d.list(l, r).isEmpty, l.rawValue); XCTAssertTrue(d.list(l, r).allSatisfy { $0.link != nil && $0.value != "" }, l.rawValue) }
        for l in [Layer.biomes, .warmth, .sickness, .crowds, .makes, .favourites] { XCTAssertEqual(d.zones(l, r)?.count, r.land.tiles.count) }; XCTAssertTrue(d.zones(.crowds, r)!.contains { $0 != 0 })
        XCTAssertTrue(d.list(.favourites, r).isEmpty); _ = r.wield(Stroke("hand.favourite", at: [20, 20], hit: .being(w.folk[4]))); XCTAssertEqual(d.list(.favourites, r).first?.link, .being(w.folk[4])); XCTAssertTrue(d.marks(r).contains { $0.kind == .favourite })
        XCTAssertFalse(d.marks(r).contains { $0.kind == .name }); _ = r.wield(Stroke("tales.names", at: .zero)); XCTAssertTrue(d.marks(r).contains { $0.kind == .name }); _ = r.undo(); XCTAssertFalse(d.marks(r).contains { $0.kind == .name })
        w.t.run(61); XCTAssertGreaterThan(d.world["people"]?.count ?? 0, 10); XCTAssertTrue(r.groups.values.contains { !($0.years["people"] ?? []).isEmpty }) }
    func testLookingFillsTheAlbumAndDeedsAreKept() throws { let w = try rich(), r = w.t.r, d = r.part(TalesDomain.self), id = w.folk[4]; let trait = Lore.all(.trait).first!.id; r.gain(id, trait); XCTAssertFalse(d.found.contains("trait.\(trait)")); r.watched = .being(id); w.t.run(0.2); XCTAssertTrue(d.found.contains("trait.\(trait)")); XCTAssertTrue(d.found.contains("species.human"))
        w.t.run(6); XCTAssertNotNil(d.earned["village"]); XCTAssertNotNil(d.earned["kingdom"]); let other = TalesDomain(); try other.load(d.save(r), r); XCTAssertEqual(other.found, d.found); XCTAssertEqual(other.earned, d.earned); XCTAssertEqual(Set(TalesDomain.deeds.map(\.id)).count, TalesDomain.deeds.count) }
    func testWhatAWorldBeginsWithIsNoAchievement() throws {
        var plan = WorldPlan(); plan.side = 128; plan.seed = 3; plan.switches["peoples"] = false
        let hamlet = Hamlet(side: 128), r = Realm(land: Land(origin: .zero, width: 128, depth: 128), people: hamlet, plan: plan), d = r.part(TalesDomain.self)
        r.begin(); let first = r.souls.count; XCTAssertGreaterThan(first, 100)
        for _ in 0..<80 { hamlet.walk(1 / 30); r.step(1.0 / 30) }
        XCTAssertTrue(d.given.isSuperset(of: ["souls100", "kinds10"]), "\(d.given)")
        XCTAssertTrue(Set(d.earned.keys).isDisjoint(with: ["souls100", "kinds10", "biomes10", "makes12", "born1000", "found50", "old100", "old300"]), "\(d.earned)")
        XCTAssertLessThan(r.counts["event.born"] ?? 0, first / 2, "Nobody the world began with was born in it")
        let other = TalesDomain(); try other.load(d.save(r), r); XCTAssertEqual(other.given, d.given); XCTAssertEqual(other.atStart, d.atStart)
    }
    func testAnAchievementLostAndWonBackCounts() {
        let t = Trial(), r = t.r, d = r.part(TalesDomain.self), ids = (0..<10).compactMap { r.create(["hen", "cow", "sheep", "goat", "dog", "cat", "pig", "deer", "fox", "rabbit", "wolf", "bear"].filter { Lore.species[$0] != nil }[$0], at: [Float(10 + $0 * 4), 30]) }
        XCTAssertEqual(ids.count, 10); d.given = ["kinds10"]; d.award(r); XCTAssertNil(d.earned["kinds10"])
        let gone = r.souls[ids[0]]!.species; r.erase(ids[0]); d.award(r); XCTAssertNil(d.earned["kinds10"]); _ = r.create(gone, at: [10, 30]); d.award(r); XCTAssertNotNil(d.earned["kinds10"])
    }
    func testOnlyBirthsAreCountedAsBirths() throws {
        let t = Trial(), r = t.r, body = r.part(BodyDomain.self); func born() -> Int { r.counts["event.born"] ?? 0 }
        let ann = try XCTUnwrap(r.create("human", at: [20, 20]) { $0.sex = .female; $0.born = -25 }), bo = try XCTUnwrap(r.create("human", at: [21, 20]) { $0.sex = .male; $0.born = -25 })
        t.run(1.1); XCTAssertEqual(born(), 0, "They walked in")
        _ = try XCTUnwrap(body.child(ann, bo, r)); t.run(1.1); XCTAssertEqual(born(), 1)
        let egg = try XCTUnwrap(body.child(ann, bo, r, isEgg: true)); t.run(1.1); XCTAssertEqual(born(), 1, "An egg is only a promise")
        body.hatch(egg, r); t.run(1.1); XCTAssertEqual(born(), 2)
    }
    func testAnEmptyHandTellsWhoIsThere() throws { let w = try rich(), r = w.t.r; func look(_ s: Subject?, _ on: Bool) -> String? { r.parts.lazy.compactMap { $0.foretell(Stroke("look", at: [20, 20], hit: s, value: .switched(on)), r) }.first }; XCTAssertTrue(look(.being(w.folk[2]), false)?.contains("Person 2, townsfolk") ?? false); XCTAssertTrue(look(.being(w.folk[2]), true)?.contains("Town 0") ?? false); XCTAssertNotNil(look(nil, false)) }
}
