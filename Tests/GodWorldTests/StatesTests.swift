import XCTest
import simd
import WorldSim
@testable import GodWorld

/// Villages with people and land, but without farms or houses: births, deaths, wages and new villages are pretended here. TEST DATA.
final class Vale { let t: Trial, r: Realm, s: StatesDomain; var d: Dice, spots: [Ref: SIMD2<Float>] = [:]
    init(side: Int = 96, seed: UInt64 = 1) { t = Trial(side: side, seed: seed); r = t.r; s = r.part(StatesDomain.self); d = Dice(seed: seed &+ 99)
        // Vale.live owns births, deaths and provisioning. Don't run a second ecosystem on top of it.
        for part in Realm.kinds where part.name != "states" { r.laws["hand.run." + part.name] = false }
        r.ages.isHeld = true
    }
    @discardableResult func person(_ p: SIMD2<Float>, _ v: Ref = 0, age: Double = 25, name: String = "") -> BodyID { let id = r.create("human", at: p) { $0.name = name; $0.born = self.r.years - age }!; if v != 0 { r.join(id, .village, v) }; return id }
    /// A village with land round it; `under`: the kingdom it belongs to.
    @discardableResult func village(_ n: Int, _ x: Float, _ y: Float, under k: Ref = 0, wide: Float = 9) -> Ref { let first = person([x, y]); let v = r.found(.village, "", by: first) { $0.middle = [x, y]; $0.parent = k }; r.join(first, .village, v); if k != 0 { r.join(first, .kingdom, k) }; for i in 1..<n { person([x + Float(i % 5) - 2, y + Float(i / 5 % 5) - 2], v, age: Double(18 + i % 30)) }; claim(v, [x, y], wide); r.groups[v]!.goods[.bread] = n * 6; return v }
    func claim(_ v: Ref, _ p: SIMD2<Float>, _ w: Float) { for i in r.land.owner.indices where r.land.owner[i] == 0 && simd_distance(r.land.middle(i), p) < w { r.land.owner[i] = v } }
    func fast(_ years: Double, _ dt: Double = 0.2, each: (() -> Void)? = nil) { let end = r.time + years * Realm.year; var next = r.time; while r.time < end { t.hamlet.walk(Float(dt)); r.step(dt); if r.time >= next { next += Realm.year / 4; each?() } } }
    /// Four times a year: some die, some are born, everybody earns; crowded villages send settlers.
    func live() {
        // Reap last quarter's dead after the domains have heard their death and the heirs have had a turn.
        for (i, b) in t.hamlet.bodies.enumerated() where b.isThere && b.b.isDead { r.erase(BodyID(index: UInt32(i), generation: 1)) }
        for v in s.all(.village) { let m = s.folk(v, r); guard !m.isEmpty else { r.end(v); for i in r.land.owner.indices where r.land.owner[i] == v { r.land.owner[i] = 0 }; continue }; r.groups[v]!.money = 50; r.groups[v]!.goods[.bread] = m.count * 6
            for id in m { let x = r.souls[id]!; r.souls[id]!.loot += 2; r.souls[id]!.isGrown = r.years - x.born > 16; if r.years - x.born > 45 + Double(id.index % 30) { r.harm(id, 99_999, .age) } else { r.mend(id, 30) } }
            let g = s.adults(v, r), women = g.filter { r.souls[$0]!.sex == .female }, men = g.filter { r.souls[$0]!.sex == .male }; if m.count < 45 { for w in women where d.roll() < 0.05 { guard let p = r.place(w), let f = d.pick(men) else { continue }; r.create("human", at: p) { $0.born = self.r.years; $0.mother = w; $0.father = f; $0.isGrown = false } } }
            // Room for one more: settlers go out, as towns would have it.
            let k = r.groups[v]!.parent; if m.count > 32, s.all(.village).count < 14, d.roll() < 0.1, s.lives(k, r), s.villages(of: k, r).count < s.villageLimit(k, r) + 1 { let a = d.roll() * 6.283, p = s.middle(v, r) + SIMD2(cos(a), sin(a)) * 17; if all(p .> 8), all(p .< Float(r.land.width - 8)), !s.all(.village).contains(where: { simd_distance(s.middle($0, r), p) < 14 }), let first = g.first(where: { r.souls[$0]!.office.isEmpty }) { let n = r.found(.village, "", by: first) { $0.middle = p; $0.parent = k }; for id in [first] + g.filter({ $0 != first && r.souls[$0]!.office.isEmpty }).prefix(8) { r.join(id, .village, n); t.hamlet.place(id, at: SIMD3(p, 0)) }; claim(n, p, 9) } } }
    }
    func said(_ x: String) -> Bool { r.history.contains { $0.text.contains(x) } } }

final class StatesTests: XCTestCase {
    func testNewNamesKeepWordBoundariesAndLimitRepeatedLetters() {
        var d = Dice(seed: 4)
        let sounds = Sounds.sets[0]
        XCTAssertEqual(Naming.make(["Treswall", "*mirror"], sounds, &d), "Treswall Llawsert")
        XCTAssertEqual(Naming.make(["Haaaall", "*space", "Fennnn"], sounds, &d), "Haall Fenn")
        XCTAssertEqual(Naming.make(["Maple", "Hollow"], sounds, &d), "Maple Hollow")
        XCTAssertEqual(Naming.make(["<word>", "<word>"], sounds, &d).split(separator: " ").count, 2)
    }
    func testAVillageBecomesAKingdomWithKingWordsAndWays() { let w = Vale(), v = w.village(12, 30, 30); w.t.run(2); let k = w.r.groups[v]!.parent; XCTAssertNotEqual(k, 0); guard let king = w.s.ruler(k, w.r) else { return XCTFail("no king") }
        XCTAssertEqual(w.r.souls[king]!.office, "king"); XCTAssertFalse(w.r.souls[king]!.name.isEmpty); for x in [GroupKind.culture, .language, .clan] { XCTAssertNotEqual(w.r.souls[king]![x], 0, "\(x)") }; for g in [v, k] { XCTAssertFalse(w.r.groups[g]!.name.isEmpty); XCTAssertFalse(w.r.groups[g]!.motto.isEmpty); XCTAssertNotEqual(w.r.groups[g]!.banner, Banner()) }; w.t.run(1); XCTAssertEqual(w.r.members[k]!.count, 12) }

    /// Two hundred years on three small worlds: peace can last, a mortal ruler cannot.
    func testTwoHundredYears() { for seed in [1, 2, 3] as [UInt64] { let w = Vale(side: 110, seed: seed); for (x, y) in [(20, 20), (55, 20), (90, 25), (25, 80), (70, 75)] as [(Float, Float)] { w.village(26, x, y) }; var counts: [Int] = []; w.fast(200) { w.live(); counts.append(w.s.all(.kingdom).count) }
            func n(_ x: String) -> Int { w.r.history.filter { $0.text.contains(x) }.count }; let r = w.r
            // History is a rolling log. Count wars and reigns from the records, not headline wording.
            let wars = r.groups.values.filter { $0.kind == .war }, reigns = w.s.rulers.values.reduce(0) { $0 + $1.count }
            print("SEED \(seed): kingdoms \(counts.enumerated().filter { $0.offset % 40 == 39 }.map(\.element)), villages \(w.s.all(.village).count), people \(r.souls.count), wars \(wars.count), taken \(n("has taken")), rebelled \(n("rebelled against")), walked out \(n("stopped answering")), fell \(n("is no more")), kings \(reigns), plots \(r.counts["plots"] ?? 0), read \(r.counts["read"] ?? 0), rites \(r.counts["rites"] ?? 0), faiths \(w.s.all(.religion).count), cultures \(w.s.all(.culture).count), tongues \(w.s.all(.language).count), books \(w.s.all(.book).count), leagues \(n("formed an alliance:"))"); for h in r.history.suffix(12) { print("  \(Int(h.year)): \(h.text)") }
            XCTAssertFalse(w.s.all(.village).isEmpty, "no villages in the provisioned valley, seed \(seed)")
            XCTAssertFalse(w.s.all(.kingdom).isEmpty, "no kingdoms, seed \(seed)")
            for k in w.s.all(.kingdom) where !w.s.adults(k, r).isEmpty && !w.s.villages(of: k, r).isEmpty {
                if let king = w.s.ruler(k, r) {
                    XCTAssertEqual(r.souls[king]?[.kingdom], k)
                    XCTAssertEqual(r.souls[king]?.office, "king")
                    XCTAssertLessThanOrEqual(r.years - (r.groups[k]?.numbers["crowned"] ?? 0), 75, "a king outlasted every lifetime in Vale")
                } else {
                    XCTAssertLessThan(r.years - (r.groups[k]?.numbers["vacant"] ?? r.years), 1, "succession stalled despite living adults")
                }
            }
            for war in wars {
                XCTAssertFalse(war.regard.isEmpty, "war without recorded reasons")
                if war.ended != nil { XCTAssertFalse(war.motto.isEmpty, "war without an outcome") }
            }
            XCTAssertGreaterThan(r.counts["plots"] ?? 0, 10) } }

    func testNeighboursGoToWarForReasonsAVillageFallsAndPeaceComes() { let w = Vale(seed: 5), a = w.village(40, 25, 40), b = w.village(12, 43, 40); w.t.run(2); let c = w.village(12, 62, 40, under: w.r.groups[b]!.parent); w.t.run(2); let r = w.r, ka = r.groups[a]!.parent, kb = r.groups[b]!.parent; XCTAssertEqual(r.groups[c]!.parent, kb)
        w.fast(1.5); w.s.grudge(ka, against: kb, "killed our king", r); w.fast(0.3); XCTAssertLessThan(w.s.feeling(ka, kb, r), 0); XCTAssertGreaterThan(w.s.soldiers(ka, r), 3); let king = w.s.ruler(ka, r)!; r.souls[king]!.money = 99; if let g = r.souls[king]?[.plot], g != 0 { w.s.drop(g, "", r) }; let f = w.s.fits(Schemes.plan["war"]!, king, r); XCTAssertNil(f.why); w.s.plot(king, Schemes.plan["war"]!, f.target, r); let end = r.time + 1.5 * Realm.year
        while r.time < end && !r.isAtWar(ka, kb) { w.fast(0.2 / Realm.year) }
        guard let warID = w.s.wars(of: ka, r).first(where: { w.s.enemies(of: ka, in: $0, r).contains(kb) }), let war = r.groups[warID] else { return XCTFail("no war between the neighbours") }
        XCTAssertTrue(war.regard[kb, default: [:]].contains { $0.key == "They killed our king" && $0.value < 0 }, "The declaration lost the grievance");
        XCTAssertTrue(w.s.lines(war.id, r).contains { $0.label == "They killed our king" }, "The war page lost the grievance");
        XCTAssertTrue(r.isAtWar(ka, kb)); w.fast(8) { for v in [a, b, c] { for id in w.s.folk(v, r) { r.mend(id, 10) } } }; XCTAssertTrue(w.said("has taken"), "nothing was captured")
        if w.s.lives(war.id, r) { XCTAssertNil(w.s.peace(war.id, r)) }; w.fast(0.2); XCTAssertFalse(r.isAtWar(ka, kb)); XCTAssertNotNil(r.groups[war.id]!.ended); XCTAssertFalse(r.groups[war.id]!.motto.isEmpty) }

    func testAnOversizedEmpireSplits() { let w = Vale(side: 120, seed: 3), a = w.village(20, 60, 60); w.t.run(2); let k = w.r.groups[a]!.parent; for i in 0..<8 { let g = Float(i) * 0.785; w.village(16, 60 + cos(g) * 40, 60 + sin(g) * 40, under: k) }; w.t.run(2); XCTAssertEqual(w.s.villages(of: k, w.r).count, 9); w.fast(45) { w.live() }; let one = w.s.all(.kingdom).map { w.s.villages(of: $0, w.r).count }.max() ?? 0; XCTAssertGreaterThan(w.s.all(.kingdom).count, 1); XCTAssertLessThan(one, 9) }

    func testResurrectionDoesNotUndoTheSuccession() throws {
        let w = Vale(), v = w.village(14, 30, 30), r = w.r
        w.t.run(2)
        let k = try XCTUnwrap(r.groups[v]?.parent), king = try XCTUnwrap(w.s.ruler(k, r))
        r.harm(king, 99_999, .age); r.mend(king, 30); w.t.run(1)
        XCTAssertTrue(r.isAlive(king))
        XCTAssertNil(w.s.ruler(k, r))
        XCTAssertNotEqual(r.souls[king]?.office, "king")
        w.t.run(24)
        XCTAssertNotNil(w.s.ruler(k, r))
        XCTAssertEqual(w.s.rulers[k]?.count, 2)
    }

    func testAnHeirFollowsADeadKing() { let w = Vale(), v = w.village(14, 30, 30); w.t.run(2); let r = w.r, k = r.groups[v]!.parent, king = w.s.ruler(k, r)!, kids = (0..<3).map { i in r.create("human", at: [30, 31]) { $0.mother = king; $0.born = r.years - 20 - Double(i) }! }; w.t.run(1); for c in kids { XCTAssertEqual(r.souls[c]![.clan], r.souls[king]![.clan]) }; let heir = w.s.heir(of: k, r)!; XCTAssertTrue(kids.contains(heir)); r.harm(king, 99_999, .age); w.t.run(25); XCTAssertEqual(r.groups[k]!.leader, heir); XCTAssertEqual(r.souls[heir]!.office, "king"); XCTAssertEqual(w.s.rulers[k]!.count, 2) }

    func testAFaithSpreadsByTalkAndByBook() { let w = Vale(), v = w.village(24, 30, 30); w.t.run(2); let r = w.r, m = r.members[v]!, a = m[3]; for id in m { r.join(id, .religion, 0) }; XCTAssertNil(w.s.found(.religion, by: a, r)); let g = r.souls[a]![.religion]; for id in m where id != a { r.join(id, .religion, 0) }; for x in [v, r.groups[v]!.parent] { r.groups[x]!.numbers["religion"] = 0 }; for t in r.groups[g]!.traits { r.setTrait(g, t, false) }; for _ in 0..<1500 { let x = m[r.dice.below(24)], y = m[r.dice.below(24)]; if x != y { r.tell(Tiding(.talked, x, by: y, at: [30, 30])) }; r.step(1.0 / 30) }; XCTAssertGreaterThan(r.members[g]!.count, 6)
        let far = w.village(10, 70, 70), b = w.s.write(a, far, genre: "fable", r); var n = 0; for id in r.members[far]! { for _ in 0..<30 { w.s.read(id, b, r) }; if r.souls[id]?[.religion] == g { n += 1 } }; XCTAssertGreaterThan(n, 2) }

    /// Whatever a member feels, can or suffers, or whatever politics counts: with the custom something is different.
    func testEveryCustomChangesSomething() { let codeReads: Set<String> = ["culture.sons", "culture.daughters", "culture.youngest", "culture.splitbrain", "culture.womenarms", "culture.menarms", "culture.joinus"]
        for (e, ways) in Customs.all { let w = Vale(side: 24), r = w.r, a = w.person([9, 9], name: "A"), b = w.person([10, 9], name: "B"), kind = GroupKind.allCases.first { $0.traits == e.kind }!, g = r.found(kind, "G", by: a); for x in [a, b] { for u in Lore.urges { r.souls[x]!.hushed.insert(u.id) }; r.join(x, kind, g) }; r.setLaw("states.yellowmark", true); func face() -> String { let s = r.stats(a), i = r.land.index(r.place(a) ?? [9, 9])!; return "\(Stat.allCases.map { s[$0] }) \(Tag.allCases.filter { r.has(a, tag: $0) }) \([a, b].map { "\(r.souls[$0]?.needs as Any) \(r.souls[$0]?.mood as Any) \(r.souls[$0]?.money as Any) \(r.souls[$0]?.renown as Any) \((r.souls[$0]?.statuses.keys.sorted()) as Any) \(r.isAlive($0)) \(r.souls[$0]?.feelings[$0 == a ? b : a] as Any)" }) \(r.land[i])" }
            let plain = face(); r.setTrait(g, e.id, true); let isInBuild = face() != plain || !e.regard.isEmpty; var isInRule = false; for x in [a, b] { r.souls[x]!.needs = .init(repeating: 0.5) }; for rule in e.rules where !isInBuild && !isInRule { let was = face(), n = r.told.count; for then in rule.thens { r.act(then, Moment(me: a, other: b, at: [9, 9], key: e.key)) }; isInRule = face() != was || r.told.count != n }
            let k = ways.contains { way, _ in Customs.way(way, kind, [e.id]) != Customs.way(way, kind, []) }; XCTAssertTrue(isInBuild || isInRule || k || codeReads.contains(e.key), "\(e.key) does nothing") } }
    func testCustomsOfTheCrown() { let w = Vale(), v = w.village(6, 30, 30); w.t.run(1); let r = w.r, c = w.s.official(.culture, of: v, r), m = r.members[v]!; for t in r.groups[c]!.traits { r.setTrait(c, t, false) }; for (i, id) in m.enumerated() { r.souls[id]!.sex = i % 2 == 0 ? .female : .male; r.souls[id]!.born = -Double(20 + i); r.souls[id]!.renown = i == 2 ? 500 : 0; r.souls[id]!.money = i == 3 ? 500 : 0 }
        func best(_ t: String) -> Int { r.setTrait(c, t, true); defer { r.setTrait(c, t, false) }; return m.firstIndex(of: w.s.best(m, by: c, r)!)! }; XCTAssertEqual(best("sons"), 5); XCTAssertEqual(best("daughters"), 4); XCTAssertEqual(best("youngest"), 0); XCTAssertEqual(best("famous"), 2); XCTAssertEqual(best("richest"), 3) }
    func testCustomsOfWar() { let w = Vale(), v = w.village(40, 30, 30); w.t.run(1); let r = w.r, c = w.s.official(.culture, of: v, r); for t in r.groups[c]!.traits { r.setTrait(c, t, false) }; r.setTrait(c, "womenarms", true); w.fast(3); let army = w.s.armyOf[v] ?? 0, men = r.members[army] ?? []; XCTAssertGreaterThan(men.count, 2); XCTAssertTrue(men.allSatisfy { r.souls[$0]!.sex == .female }); r.setTrait(c, "peaceable", true); XCTAssertEqual(w.s.way(.warlust, v, r), 0) }

    /// Every plot, put into the right head by the god, runs to its end and leaves something behind.
    func testEveryPlotRunsToItsEnd() { for p in Schemes.plans { let w = Vale(seed: 7), a = w.village(24, 25, 40), b = w.village(20, 60, 40); w.t.run(2); let r = w.r, ka = r.groups[a]!.parent, kb = r.groups[b]!.parent, a2 = w.village(12, 25, 70, under: ka), b2 = w.village(12, 60, 70, under: kb); w.t.run(3); w.fast(0.8); if [ka, kb].contains(where: { !w.s.lives($0, r) }) || r.groups[a2]!.parent != ka || r.groups[b2]!.parent != kb { XCTFail("the stage fell over: \(p.id)"); continue }
            let who = p.by.contains("king") ? w.s.ruler(ka, r) : w.s.ruler(a2, r); guard let who else { XCTFail("nobody for \(p.id)"); continue }; if p.id == "usurp" { r.souls[who]!.feelings[w.s.ruler(ka, r)!] = -1 }
            if p.needsWar || p.id == "peace" { XCTAssertNil(w.s.declare(ka, on: kb, r)) }; if p.id == "endleague" { XCTAssertNil(w.s.ally(ka, kb, r)) }; if p.id == "joinleague" { let c = w.village(10, 85, 15); w.t.run(2); XCTAssertNil(w.s.ally(kb, r.groups[c]!.parent, r)) }; let of: [String: GroupKind] = ["culture": .culture, "language": .language, "religion": .religion, "culturesplit": .culture, "languagesplit": .language, "schism": .religion]; if let k = of[p.id] { if p.id.hasSuffix("split") || p.id == "schism" { if r.souls[who]![k] == 0 { _ = w.s.found(k, by: who, r) } } else { r.join(who, k, 0) } }
            if ["league", "joinleague"].contains(p.id) { for (x, y) in [(ka, kb), (kb, ka)] { r.groups[x]!.numbers["tea"] = r.years + 9; r.groups[x]!.regard[y] = ["Tea": 90] } }; if let g = r.souls[who]?[.plot], g != 0 { w.s.drop(g, "", r) }; let why = w.s.scheme(who, p.id, at: nil, r); XCTAssertNil(why, p.id); let g = r.souls[who]![.plot]; guard g != 0 else { continue }; let before = r.groups.count; for m in 0..<Int(p.months * 3) where w.s.lives(g, r) { _ = m; r.groups[g]!.numbers["progress"] = 1; w.s.brew(g, r) }; r.step(1.0 / 30); r.step(1.0 / 30)
            XCTAssertNotNil(r.groups[g]!.ended, p.id); if !["usurp", "rebellion", "lies"].contains(p.id) { XCTAssertEqual(r.groups[g]!.motto, "It worked", p.id) } else if r.groups[g]!.motto != "It worked" { continue }
            switch p.id { case "league", "joinleague": XCTAssertNotEqual(r.groups[ka]!.parent, 0); case "endleague": XCTAssertEqual(r.groups[ka]!.parent, 0); case "war": XCTAssertTrue(r.isAtWar(ka, kb)); case "peace": XCTAssertFalse(r.isAtWar(ka, kb)); case "rebellion": XCTAssertNotEqual(r.groups[a2]!.parent, ka); XCTAssertTrue(r.isAtWar(ka, r.groups[a2]!.parent)); case "lies": XCTAssertNotEqual(r.groups[b2]!.parent, kb)
                case "usurp": XCTAssertNotNil(r.groups[ka]); case "culture", "language", "religion", "culturesplit", "languagesplit", "schism", "book": XCTAssertGreaterThan(r.groups.count, before, p.id); case "ascend": XCTAssertTrue(r.groups[r.souls[who]![.clan]]!.traits.contains("ascended")); default: XCTAssertTrue(r.counts["rites", default: 0] > 0, p.id) } } }

    func testPowersAndEditsAndTakingThemBack() throws { let w = Vale(), a = w.village(14, 25, 40), b = w.village(14, 60, 40), r = w.r; w.t.run(2); let ka = r.groups[a]!.parent, kb = r.groups[b]!.parent
        XCTAssertNotNil(w.t.wield("states.war", 60, 40, from: .group(ka), hit: .group(kb))); XCTAssertTrue(r.isAtWar(ka, kb)); _ = r.undo(); XCTAssertFalse(r.isAtWar(ka, kb)); w.t.run(0.2); w.t.wield("states.war", 60, 40, from: .group(ka), hit: .group(kb)); w.t.run(0.2); w.t.wield("states.peace", 25, 40, hit: .group(ka)); XCTAssertFalse(r.isAtWar(ka, kb)); w.t.wield("states.ally", 60, 40, from: .group(ka), hit: .group(kb)); XCTAssertEqual(r.groups[ka]!.parent, r.groups[kb]!.parent); XCTAssertNotEqual(r.groups[ka]!.parent, 0); w.t.wield("states.discord", 25, 40, hit: .group(ka)); XCTAssertEqual(r.groups[ka]!.parent, 0); w.t.wield("states.spite", 25, 40, hit: .group(ka)); XCTAssertTrue(r.isAtWar(ka, kb)); w.t.wield("states.peace", 25, 40, hit: .group(ka))
        let x = r.members[a]!.last!; w.t.wield("states.crown", 25, 40, hit: .being(x)); XCTAssertEqual(r.groups[ka]!.leader, x); w.t.wield("states.paint", 25, 40, hit: .group(a)); w.t.wield("states.scissors", 25, 40); XCTAssertEqual(r.owner(at: [25, 40]), 0); w.t.wield("states.dust.all", 25, 40, hit: .being(x)); XCTAssertEqual(r.souls[x]![.kingdom], 0); XCTAssertEqual(r.souls[x]!.office, "")
        XCTAssertNil(w.s.move(village: b, to: ka, r)); XCTAssertEqual(w.s.villages(of: ka, r).count, 2); XCTAssertFalse(w.s.lives(kb, r)); w.t.wield("states.breakaway", 60, 40, hit: .group(b)); XCTAssertNotEqual(r.groups[b]!.parent, ka); XCTAssertNil(w.s.merge(r.groups[b]!.parent, into: ka, r)); XCTAssertNil(w.s.split(ka, by: nil, r)); XCTAssertNil(w.s.setTax(ka, 0.9, r)); XCTAssertEqual(w.s.tax(ka, r), 0.9, accuracy: 0.001); let c = w.s.official(.culture, of: a, r); XCTAssertNil(w.s.setNaming(c, .village, ["*double", "-on-", "ford"], r)); XCTAssertEqual(w.s.samples(c, .village, r).count, 6); for l in Layer.allCases { _ = w.s.zones(l, r) }; for g in r.groups.keys { _ = w.s.lines(g, r) }; XCTAssertFalse(w.s.marks(r).isEmpty)
        let (s, l) = try Realm.read(r.saved()); let t = Trial(side: 96); try t.r.open(s, l); XCTAssertEqual(t.r.part(StatesDomain.self).tongues.count, w.s.tongues.count); XCTAssertEqual(t.r.part(StatesDomain.self).rulers, w.s.rulers); t.run(1) }

    // MARK: Causes and what follows from them
    /// Two kingdoms of two villages each, a's second village next to b's.
    private func stage(seed: UInt64 = 1) -> (w: Vale, a: Ref, a2: Ref, b: Ref, b2: Ref, ka: Ref, kb: Ref) {
        let w = Vale(seed: seed), a = w.village(20, 20, 30), b = w.village(20, 80, 30); w.t.run(2)
        let ka = w.r.groups[a]!.parent, kb = w.r.groups[b]!.parent, a2 = w.village(14, 38, 30, under: ka), b2 = w.village(14, 56, 30, under: kb); w.t.run(3)
        return (w, a, a2, b, b2, ka, kb)
    }
    private func reason(_ text: String, _ why: [Reason]) -> Float? { why.first { $0.text == text }?.weight }

    func testSoldiersGoHomeWhenThePotIsEmpty() {
        let w = Vale(), v = w.village(40, 30, 30), r = w.r; w.t.run(2); w.fast(3)
        let k = r.groups[v]!.parent; XCTAssertGreaterThan(w.s.soldiers(k, r), 2)
        r.groups[v]!.goods = [:]; for (key, n) in [("famine", r.years), ("reaped", 1), ("reapers", 1)] { r.groups[v]!.numbers[key] = n }
        w.fast(1); XCTAssertEqual(w.s.soldiers(k, r), 0, "they guard an empty pot")
    }
    func testAConqueredVillageResentsItAndForgetsInTheEnd() throws {
        let (w, _, _, _, b2, ka, kb) = stage(), r = w.r
        XCTAssertFalse(w.s.occupy(b2, to: ka, r)); XCTAssertLessThan(try XCTUnwrap(reason("We remember being taken", w.s.loyalty(b2, r))), -20)
        XCTAssertTrue(w.s.occupy(b2, to: kb, r), "it came home"); XCTAssertNil(reason("We remember being taken", w.s.loyalty(b2, r)))
        w.s.occupy(b2, to: ka, r); for _ in 0..<36 { w.s.mend(b2, ka, r) }; XCTAssertGreaterThan(w.s.soreness(b2, r), 0.3)
        for _ in 0..<480 { w.s.mend(b2, ka, r) }; XCTAssertEqual(w.s.soreness(b2, r), 0); XCTAssertTrue(w.said("has stopped counting the years"))
    }
    func testRebelsAndTheirOldLordRememberUntilSomebodyMarries() throws {
        let (w, _, a2, _, _, ka, _) = stage(), r = w.r, lead = try XCTUnwrap(w.s.ruler(a2, r)); if let g = r.souls[lead]?[.plot], g != 0 { w.s.drop(g, "", r) }
        XCTAssertNil(w.s.scheme(lead, "rebellion", at: nil, r)); let g = r.souls[lead]![.plot]; w.s.finish(g, Schemes.plan["rebellion"]!, lead, r)
        let n = r.groups[a2]!.parent; XCTAssertNotEqual(n, ka)
        XCTAssertLessThan(try XCTUnwrap(reason("They walked out on us", w.s.opinion(of: ka, about: n, r))), 0); XCTAssertLessThan(try XCTUnwrap(reason("They never listened to us", w.s.opinion(of: n, about: ka, r))), 0)
        XCTAssertTrue(w.s.lines(n, r).contains { $0.label == "Broke away from" })
        let was = try XCTUnwrap(reason("They walked out on us", w.s.opinion(of: ka, about: n, r))); w.s.across(w.s.ruler(ka, r)!, w.s.ruler(n, r)!, .fellInLove, r)
        XCTAssertGreaterThan(reason("They walked out on us", w.s.opinion(of: ka, about: n, r)) ?? 0, was); XCTAssertTrue(w.said("cannot be kept apart"))
    }
    func testTheLoserPaysForWhatTheWarWasAbout() throws {
        let (w, _, _, b, b2, ka, kb) = stage(), r = w.r
        let first = try XCTUnwrap(w.s.attack(ka, on: kb, "conquest", r)); w.s.endWar(first, "The attackers have won", winner: 0, r)
        XCTAssertEqual(r.groups[b2]!.parent, ka); XCTAssertEqual(r.groups[b]!.parent, kb); XCTAssertLessThan(try XCTUnwrap(reason("The king lost the war", w.s.loyalty(b, r))), 0)
        let second = try XCTUnwrap(w.s.attack(kb, on: ka, "conquest", r)); w.s.endWar(second, "The attackers gave up", winner: 1, r); XCTAssertTrue(w.s.owes(kb, r)); XCTAssertTrue(w.s.lines(second, r).contains { $0.label == "Won by" })
    }
    func testAGreedyKingCollectsAndAKindOneSendsFood() throws {
        for isGreedy in [true, false] { let (w, a, a2, _, _, ka, _) = stage(), r = w.r, king = try XCTUnwrap(w.s.ruler(ka, r)); r.souls[king]!.traits = [isGreedy ? "greedy" : "generous"]; r.souls[king]!.isGrown = true; r.renew(king)
            r.groups[a]!.goods[.bread] = 200; r.groups[a2]!.goods = [:]; r.groups[a2]!.numbers["famine"] = r.years; for x in ["helped", "unheard", "levy"] { r.groups[a2]!.numbers[x] = nil }; w.s.reign(ka, [a, a2], r); let food = r.part(TownsDomain.self).food(a2, r), why = w.s.loyalty(a2, r)
            if isGreedy { XCTAssertGreaterThan(w.s.num(ka, "levy", r), 0); XCTAssertEqual(food, 0); XCTAssertLessThan(try XCTUnwrap(reason("We asked for help and nobody came", why)), 0) }
            else { XCTAssertLessThan(w.s.num(ka, "levy", r), 0); XCTAssertGreaterThan(food, 0); XCTAssertGreaterThan(try XCTUnwrap(reason("The king sent help when we needed it", why)), 0) } }
    }
    func testWhoeverIsCaughtAtTreasonIsShownOutAndNotLetInAgain() throws {
        let (w, a, a2, _, _, ka, _) = stage(), r = w.r, lead = try XCTUnwrap(w.s.ruler(a2, r)); if let g = r.souls[lead]?[.plot], g != 0 { w.s.drop(g, "", r) }
        XCTAssertNil(w.s.scheme(lead, "rebellion", at: nil, r)); w.s.caught(r.souls[lead]![.plot], by: w.s.ruler(ka, r), r)
        XCTAssertEqual(r.souls[lead]![.kingdom], 0); XCTAssertEqual(r.souls[lead]!.office, ""); XCTAssertNil(r.groups[ka]!.numbers["shame"]); r.groups[w.s.official(.culture, of: a, r)]?.traits = ["openhouse"]
        let towns = r.part(TownsDomain.self), soul = r.souls[lead]!; XCTAssertFalse(towns.welcomes(soul, to: a, among: w.s.folk(a, r), r, id: lead)); XCTAssertTrue(towns.welcomes(soul, to: a, among: w.s.folk(a, r), r))
    }
    func testAPoisonerIsFoundOut() throws {
        let (w, a, a2, _, _, ka, _) = stage(), r = w.r, lead = try XCTUnwrap(w.s.ruler(a2, r)), king = try XCTUnwrap(w.s.ruler(ka, r)); if let g = r.souls[lead]?[.plot], g != 0 { w.s.drop(g, "", r) }; r.souls[lead]!.feelings[king] = -1
        XCTAssertNil(w.s.scheme(lead, "usurp", at: nil, r)); w.s.finish(r.souls[lead]![.plot], Schemes.plan["usurp"]!, lead, r); XCTAssertFalse(r.isAlive(king)); w.s.unmask(ka, r)
        if w.s.ruler(ka, r) == lead { XCTAssertLessThan(try XCTUnwrap(reason("Everybody knows who cooked that soup", w.s.loyalty(a, r))), 0) } else { XCTAssertTrue(w.s.isDisgraced(lead, in: ka, r)); XCTAssertEqual(r.souls[lead]![.kingdom], 0) }
    }
    func testAChildInheritsAndSomebodyHoldsThePen() throws {
        let w = Vale(), v = w.village(14, 30, 30), r = w.r; w.t.run(2); let k = r.groups[v]!.parent, king = try XCTUnwrap(w.s.ruler(k, r)), house = r.souls[king]![.clan]
        for id in r.members[v]!.prefix(4) where id != king { r.join(id, .clan, house) }
        let child = try XCTUnwrap(r.create("human", at: [30, 31]) { $0.mother = king; $0.born = r.years - 6; $0.isGrown = false }); w.t.run(1); XCTAssertEqual(w.s.heir(of: k, r), child, "an uncle came first")
        r.harm(king, 99_999, .age); w.t.run(25); XCTAssertEqual(r.groups[k]!.leader, child); let boss = try XCTUnwrap(w.s.regent(of: k, r)); XCTAssertNotEqual(boss, child); XCTAssertTrue(w.s.lines(k, r).contains { $0.label == "Regent" })
        r.souls[child]!.isGrown = true; w.t.run(6); XCTAssertEqual(w.s.boss(k, r), child); XCTAssertTrue(w.said("asked for the pen back"))
    }
    func testAWarIsCalledAfterItsReason() {
        let (w, _, _, _, _, ka, kb) = stage(), r = w.r; XCTAssertEqual(w.s.quarrel(ka, kb, [("They are stronger than we are", -12)], r).kind, "conquest")
        w.s.grudge(ka, against: kb, "killed our king", r); XCTAssertEqual(w.s.quarrel(ka, kb, w.s.opinion(of: ka, about: kb, r), r).kind, "revenge")
        let own = w.s.villages(of: ka, r); r.groups[own[1]]!.numbers["famine"] = r.years; let why = w.s.opinion(of: ka, about: kb, r).filter { $0.text == StatesDomain.envy }; XCTAssertEqual(why.count, 1); XCTAssertEqual(w.s.quarrel(ka, kb, why, r).kind, "hunger")
    }
    func testAKingWithoutAVillageFindsATable() throws {
        let w = Vale(), a = w.village(14, 20, 30), b = w.village(14, 60, 30), r = w.r; w.t.run(2); let ka = r.groups[a]!.parent, kb = r.groups[b]!.parent, king = try XCTUnwrap(w.s.ruler(kb, r))
        w.s.occupy(b, to: ka, r); if w.s.ruler(kb, r) != king { w.s.crown(king, kb, r) }; r.join(king, .village, 0); r.groups[ka]!.regard[kb] = ["Tea": 90]; w.s.exile(kb, r)
        XCTAssertEqual(r.souls[king]![.village], a); XCTAssertEqual(r.souls[king]!.office, "king"); XCTAssertTrue(w.said("no pyjamas"))
    }
    func testAHandfulOfPeopleIsACampUntilSomebodyWantsACrown() throws {
        let w = Vale(), v = w.village(4, 30, 30), r = w.r; w.t.run(12); XCTAssertEqual(r.groups[v]!.parent, 0, "four people and a throne"); let lead = try XCTUnwrap(w.s.ruler(v, r)); XCTAssertEqual(r.souls[lead]!.office, "leader")
        XCTAssertNil(w.s.found(.kingdom, by: lead, r)); let k = r.groups[v]!.parent; XCTAssertNotEqual(k, 0); XCTAssertEqual(w.s.ruler(k, r), lead)
        let u = w.village(4, 70, 30); w.t.run(1); for i in 0..<4 { w.person([70 + Float(i), 31], u) }; w.t.run(12); XCTAssertNotEqual(r.groups[u]!.parent, 0, "eight people and still no crown")
    }
    func testADisasterMakesPeoplePray() {
        let w = Vale(), v = w.village(12, 30, 30), r = w.r; w.t.run(2); let m = r.members[v]!; XCTAssertNil(w.s.found(.religion, by: m[1], r)); let g = r.souls[m[1]]![.religion]; for id in m { r.join(id, .religion, g); r.souls[id]![.belief] = 0.8 }
        r.tell(Tiding(.disaster, at: [30, 30], word: "quake")); w.t.run(1.5); XCTAssertLessThan(r.souls[m[2]]![.belief], 0.4); XCTAssertTrue(w.said("hummed it wrong"))
        let low = r.souls[m[2]]![.belief]; for _ in 0..<60 { if w.s.pray(m[2], r) == .done { break }; w.t.run(0.2) }; XCTAssertGreaterThan(r.souls[m[2]]![.belief], low + 0.2)
    }

    /// Two kingdoms at war; the king of the first hears a hum that knows the quake, and so do his people. B has the soldiers.
    private func war() throws -> (w: Vale, a: Ref, b2: Ref, ka: Ref, kb: Ref, king: BodyID, other: BodyID) {
        let (w, a, _, _, b2, ka, kb) = stage(), r = w.r, king = try XCTUnwrap(w.s.ruler(ka, r)), other = try XCTUnwrap(w.s.ruler(kb, r))
        for id in [king, other] { r.souls[id]!.traits = []; r.souls[id]!.isGrown = true; r.renew(id); let g = r.souls[id]![.plot]; if g != 0 { w.s.drop(g, "", r) } }
        for v in [ka, kb].flatMap({ w.s.villages(of: $0, r) }) { r.groups[v]!.numbers["famine"] = nil; for id in w.s.folk(v, r) where r.souls[id]!.office == "priest" { w.s.office(id, "", r) } }
        for k in [ka, kb] { for g in w.s.armies(of: k, r) { for id in w.s.folk(g, r) { r.join(id, .army, 0) } } }
        r.join(king, .religion, 0); XCTAssertNil(w.s.found(.religion, by: king, r)); let faith = r.souls[king]![.religion]; r.groups[faith]!.traits = ["rite.quake"]
        for id in w.s.folk(ka, r) { r.join(id, .religion, faith); r.souls[id]!.traits = []; r.souls[id]!.feelings = [:]; r.souls[id]![.belief] = 0.9; r.renew(id) }
        for id in w.s.folk(kb, r) { r.join(id, .religion, 0) }
        for g in [kb, b2, r.groups[kb]!.seat] { r.groups[g]!.numbers["religion"] = 0 }
        r.souls[king]!.money = 99; r.souls[king]!.level = 20; XCTAssertNotNil(w.s.attack(ka, on: kb, "conquest", r)); enlist(4, in: b2, of: kb, w)
        return (w, a, b2, ka, kb, king, other)
    }
    private func enlist(_ n: Int, in v: Ref, of k: Ref, _ w: Vale) {
        let r = w.r, army = w.s.armyOf[v].flatMap { w.s.lives($0, r) ? $0 : nil } ?? r.found(.army, "Watch", by: nil) { $0.seat = v; $0.parent = k }
        w.s.list(r); for id in w.s.adults(v, r).filter({ r.souls[$0]!.office.isEmpty }).prefix(n) { r.join(id, .army, army) }
    }
    private var quake: Plan { Schemes.plan["quake"]! }

    func testNobodyCallsTheSkyDownWithoutAReason() throws {
        let (w, a, b2, ka, kb, king, _) = try war(), r = w.r; let f = w.s.fits(quake, king, r); XCTAssertNil(f.why); XCTAssertEqual(f.target, .group(b2))
        enlist(8, in: a, of: ka, w); XCTAssertEqual(w.s.fits(quake, king, r).why, "Has no reason to go that far", "they are the weaker side")
        r.groups[ka]!.numbers["score.\(kb)"] = 1; XCTAssertNil(w.s.fits(quake, king, r).why, "an answer")
        r.souls[king]!.traits = ["generous"]; r.renew(king); XCTAssertNotNil(w.s.fits(quake, king, r).why, "a kind king answers in kind")
        r.groups[a]!.numbers["capture"] = 0.3; r.groups[a]!.numbers["captor"] = Double(kb); XCTAssertNil(w.s.fits(quake, king, r).why, "they are at the gate")
    }
    func testNobodyBringsAStormOverHungryPeople() throws {
        let (w, a, b2, ka, kb, king, _) = try war(), r = w.r, g = w.s.plot(king, quake, .group(b2), r); enlist(8, in: a, of: ka, w); r.groups[ka]!.numbers["score.\(kb)"] = 1
        for v in w.s.villages(of: kb, r) { r.groups[v]!.numbers["famine"] = r.years }
        XCTAssertNil(w.s.cause(king, for: b2, r)); r.groups[g]!.numbers["progress"] = 1; w.s.brew(g, r)
        XCTAssertNotNil(r.groups[g]!.ended); XCTAssertNotEqual(r.groups[g]!.motto, "It worked"); XCTAssertTrue(w.said("blew out the candles")); XCTAssertNotNil(w.s.fits(quake, king, r).why)
        XCTAssertNil(w.s.fits(Schemes.plan["peace"]!, king, r).why, "there is nothing left to win")
    }
    func testARiteTakesWhatPeopleBelieveInAndWhatTheyThinkOfTheirKing() throws {
        let (w, a, b2, ka, kb, king, _) = try war(), r = w.r, g = w.s.plot(king, quake, .group(b2), r), neighbour = try XCTUnwrap(w.s.adults(a, r).first { $0 != king }), victim = try XCTUnwrap(w.s.adults(b2, r).first)
        r.groups[a]!.goods[.moonstone] = nil; w.s.finish(g, quake, king, r)
        XCTAssertTrue(w.said("They have more spears than we do")); XCTAssertLessThan(r.souls[neighbour]![.belief], 0.4); XCTAssertLessThan(r.souls[neighbour]!.feelings[king] ?? 0, 0); XCTAssertLessThan(r.souls[victim]!.feelings[king] ?? 0, 0)
        XCTAssertNotNil(reason("The king called the sky down on people in their beds", w.s.loyalty(a, r))); XCTAssertNotNil(reason("They called the sky down on us", w.s.opinion(of: kb, about: ka, r)))
        for id in w.s.folk(ka, r) { r.souls[id]![.belief] = 0.9 }
        XCTAssertEqual(w.s.fits(quake, king, r).why, "Has no reason to go that far", "once was enough")
        w.s.aftermath(quake, king, on: b2, r); r.groups[ka]!.numbers["blow.\(kb)"] = r.years + 0.1; XCTAssertNotNil(w.s.cause(king, for: b2, r)); XCTAssertTrue(w.s.objection(king, to: b2, r)?.contains("would hold a candle") == true, "his own people let him do it again")
    }
    func testWhoeverIsStruckMayAnswerOnce() throws {
        let (w, a, b2, ka, kb, king, other) = try war(), r = w.r; w.s.finish(w.s.plot(king, quake, .group(b2), r), quake, king, r)
        XCTAssertEqual(w.s.cause(other, for: a, r)?.text, "They did it to us first"); w.s.finish(w.s.plot(other, quake, .group(a), r), quake, other, r)
        XCTAssertEqual(w.s.num(ka, "score.\(kb)", r), 0); XCTAssertNil(w.s.cause(other, for: a, r), "they are even")
    }
    func testTheBeatenAskForTerms() throws {
        for isCruel in [false, true] { let (w, a, _, ka, kb, king, other) = try war(), r = w.r; enlist(8, in: a, of: ka, w); for v in w.s.villages(of: kb, r) { r.groups[v]!.numbers["famine"] = r.years }
            if isCruel { r.souls[king]!.traits = ["wicked"]; r.renew(king) }; r.groups[ka]!.numbers["blow.\(kb)"] = r.years; w.s.sue(kb, other, r)
            XCTAssertEqual(r.isAtWar(ka, kb), isCruel); XCTAssertTrue(w.said(isCruel ? "folded the letter into a boat" : "asked for terms")); if !isCruel { XCTAssertNil(r.groups[ka]!.numbers["blow.\(kb)"]) } }
    }

    func testTheCarefulLeaveAVillageTheSkyFellOn() throws {
        let (w, a, b2, ka, kb, _, _) = try war(), r = w.r, b = r.groups[kb]!.seat; enlist(8, in: a, of: ka, w)
        let id = try XCTUnwrap(w.s.adults(b2, r).first { r.souls[$0]!.office.isEmpty && r.souls[$0]!.job != "soldier" }), host = try XCTUnwrap(w.s.folk(b, r).first)
        let species = r.souls[host]!.species, culture = r.souls[host]![.culture]; r.souls[id]!.species = species; r.join(id, .culture, culture)
        for x in w.s.adults(b2, r) { r.souls[x]!.traits = x == id ? ["coward"] : ["brave"]; r.renew(x) }
        r.groups[b]!.numbers["room"] = 5; r.groups[b2]!.numbers["struck"] = r.years
        w.s.packUp(b2, kb, [ka], r); XCTAssertEqual(r.souls[id]![.village], b2, "the village still stands on its own feet")
        r.groups[b2]!.numbers["famine"] = r.years; w.s.packUp(b2, kb, [ka], r)
        XCTAssertEqual(r.souls[id]![.village], b); XCTAssertTrue(w.said("The sky stays up there"))
    }

    func testWhatAKingAlwaysDoesBecomesTheCustom() throws {
        let (w, a, a2, _, _, ka, _) = stage(), r = w.r, king = try XCTUnwrap(w.s.boss(ka, r))
        func years(of temper: String) { r.souls[king]!.traits = [temper]; r.renew(king); w.s.reign(ka, [a, a2], r); r.groups[ka]!.numbers["habit"] = r.years - 5; w.s.reign(ka, [a, a2], r) }
        years(of: "greedy"); XCTAssertEqual(r.groups[ka]!.traits, ["hightribute"]); years(of: "greedy"); XCTAssertEqual(r.groups[ka]!.traits, ["hightribute", "hightax"])
        XCTAssertEqual(w.s.tax(ka, r), 0.8, accuracy: 0.001, "the whim and the custom are the same coin")
        years(of: "generous"); XCTAssertEqual(r.groups[ka]!.traits, ["hightax"]); XCTAssertTrue(w.said("out of an old custom"))
        years(of: "generous"); years(of: "generous"); XCTAssertEqual(r.groups[ka]!.traits, ["lowtribute"])
        r.groups[ka]!.traits = ["hightax"]; years(of: "generous"); XCTAssertEqual(r.groups[ka]!.traits, ["hightax"], "a king undid what you ordered")
    }
    func testALanguageReadBackToLifeIsWrittenByNobody() throws {
        let w = Vale(), v = w.village(12, 30, 30), r = w.r; w.t.run(2); let m = w.s.folk(v, r), l = r.souls[m[1]]![.language]; XCTAssertNotEqual(l, 0)
        w.s.write(m[1], v, r); for id in r.members[l] ?? [] { r.join(id, .language, 0) }
        w.s.believe(l, r); XCTAssertTrue(w.said("survives only in books")); XCTAssertFalse(r.groups[l]!.traits.contains("ghostwords"))
        r.join(m[2], .language, l); w.s.believe(l, r); XCTAssertTrue(r.groups[l]!.traits.contains("ghostwords")); XCTAssertTrue(w.said("New chapters keep arriving"))
    }
    func testACopyOfACopyOfACopyInfectsTheLanguage() throws {
        let (w, a, _, _, _, _, _) = stage(), r = w.r, author = w.s.folk(a, r)[1], l = r.souls[author]![.language]; var b = w.s.write(author, a, r)
        for n in 2...4 {
            XCTAssertFalse(r.groups[l]!.traits.contains("copywords")); let had = Set(w.s.all(.book))
            for _ in 0..<200 where w.s.all(.book).count == had.count { r.groups[b]!.numbers["readers"] = 5; w.s.gatherDust(b, r) }
            b = try XCTUnwrap(w.s.all(.book).first { !had.contains($0) }); XCTAssertEqual(w.s.num(b, "copies", r), Double(n))
        }
        XCTAssertTrue(r.groups[l]!.traits.contains("copywords")); XCTAssertTrue(w.said("is a copy of a copy of a copy"))
    }
    func testWordsFoundUnderAFallenStarComeDownHard() {
        let w = Vale(), near = w.village(12, 25, 25), far = w.village(12, 70, 70), r = w.r; w.t.run(2)
        r.tell(Tiding(.blast, at: [26, 25], word: "meteor")); w.t.run(1)
        let hit = w.s.think(up: .language, by: w.s.folk(near, r)[1], r), calm = w.s.think(up: .language, by: w.s.folk(far, r)[1], r)
        XCTAssertTrue(r.groups[hit]!.traits.contains("skyfall")); XCTAssertFalse(r.groups[calm]!.traits.contains("skyfall")); XCTAssertTrue(w.said("the full stop arrives from above"))
    }
    func testAHouseTakesAfterItsOwnPeople() {
        let w = Vale(), v = w.village(12, 30, 30), r = w.r; w.t.run(2); let m = w.s.folk(v, r).filter { r.souls[$0]!.office.isEmpty }, head = m[0], other = m[1]
        for id in m { r.join(id, .clan, 0) }
        r.souls[head]!.traits = ["shortcircuit"]; r.renew(head); w.s.newClan(head, r); let c = r.souls[head]![.clan]; XCTAssertTrue(r.groups[c]!.traits.contains("starblood"))
        r.groups[c]!.traits = []; r.souls[head]!.traits = ["spellbreaker"]; r.souls[other]!.traits = []; r.join(other, .clan, c); w.s.gather(c, r); XCTAssertEqual(r.groups[c]!.traits, [], "one wizard-breaker is no family trait")
        r.souls[other]!.traits = ["spellbreaker", "longlived"]; r.souls[other]!.children = 1; w.s.gather(c, r); XCTAssertEqual(r.groups[c]!.traits, ["nospark"])
        r.souls[other]!.born = r.years - r.lifespan("human") - 1; w.s.gather(c, r); XCTAssertEqual(r.groups[c]!.traits, ["nospark", "longlived"])
        r.setTrait(c, "longlived", false); w.s.gather(c, r); XCTAssertEqual(r.groups[c]!.traits, ["nospark"], "it came back after you took it away")
    }
    func testWhoeverIsUsedToSplitCrownsShrugsWhenTheHeirsDivideOne() throws {
        let (w, a, _, _, _, ka, _) = stage(), r = w.r, king = try XCTUnwrap(w.s.ruler(ka, r)), c = w.s.official(.culture, of: ka, r); r.setTrait(c, "splitbrain", true)
        for i in 0..<2 { r.create("human", at: w.s.middle(a, r)) { $0.mother = king; $0.born = w.r.years - 20 - Double(i) } }
        w.t.run(1); r.harm(king, 99_999, .age); w.t.run(25); XCTAssertTrue(w.said("divided the kingdom"))
        XCTAssertTrue(w.s.folk(a, r).contains { id in r.souls[id]!.thoughts.contains { $0.text == "Well, that is how we got ours." } })
    }

    func testNamesReadLikeNames() { var d = Dice(seed: 4), seen = Set<String>(); for species in Naming.peoples.keys.sorted() { let r = Naming.recipes(for: species, &d); for k in [GroupKind.make, .village, .kingdom, .clan] { let n = Naming.make(r[k.rawValue]!, Sounds.sets[Naming.people(species).sounds], &d); XCTAssertTrue((2...40).contains(n.count), "\(species) \(k): \(n)"); seen.insert(n) }; }; XCTAssertGreaterThan(seen.count, 120); print("NAMES", seen.sorted().enumerated().filter { $0.offset % 6 == 0 }.map(\.element).joined(separator: ", ")) }
    func testTies() { let own = StatesDomain.entries; let l = Set(Lore.loners(Lore.entries).map { String($0.prefix { $0 != ":" }) }); print("LONERS", Lore.loners(Lore.entries).filter { x in own.contains { x.hasPrefix($0.key + ":") } }); XCTAssertTrue(l.isDisjoint(with: own.map(\.key))); XCTAssertEqual(own.filter { $0.kind == .culture }.count, 78); XCTAssertEqual(own.filter { $0.kind == .clan }.count, 29); XCTAssertEqual(own.filter { $0.kind == .language }.count, 26); XCTAssertEqual(own.filter { $0.kind == .religion }.count, 40); XCTAssertEqual(own.filter { $0.kind == .kingdom }.count, 5)
        for e in own { for x in e.against { XCTAssertNotNil(Lore.find(e.kind, x), "\(e.key) against \(x)") } } }
    func testCost() { let w = Vale(side: 200, seed: 2); for i in 0..<25 { w.village(100, Float(i % 5) * 38 + 20, Float(i / 5) * 38 + 20, wide: 18) }; w.t.run(3); var top = 0.0, sum = 0.0, n = 0
        w.r.measure = { part, ns in if part == "states" { let c = Double(ns) / 1e6; top = max(top, c); sum += c; n += 1 } }
        w.t.run(11); w.r.measure = nil; XCTAssertEqual(n, 330); print("COST ms a step: mean \(sum / Double(n)), worst \(top)"); XCTAssertLessThan(sum / Double(n), 1.5) }
}
