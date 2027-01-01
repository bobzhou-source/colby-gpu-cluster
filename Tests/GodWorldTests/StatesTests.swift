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
    @discardableResult func village(_ n: Int, _ x: Float, _ y: Float, under k: Ref = 0, wide: Float = 9) -> Ref { let first = person([x, y]); let v = r.found(.village, "", by: first) { $0.middle = [x, y]; $0.parent = k }; r.join(first, .village, v); if k != 0 { r.join(first, .kingdom, k) }; for i in 1..<n { person([x + Float(i % 5) - 2, y + Float(i / 5 % 5) - 2], v, age: Double(18 + i % 30)) }; claim(v, [x, y], wide); return v }
    func claim(_ v: Ref, _ p: SIMD2<Float>, _ w: Float) { for i in r.land.owner.indices where r.land.owner[i] == 0 && simd_distance(r.land.middle(i), p) < w { r.land.owner[i] = v } }
    func fast(_ years: Double, _ dt: Double = 0.2, each: (() -> Void)? = nil) { let end = r.time + years * Realm.year; var next = r.time; while r.time < end { t.hamlet.walk(Float(dt)); r.step(dt); if r.time >= next { next += Realm.year / 4; each?() } } }
    /// Four times a year: some die, some are born, everybody earns; crowded villages send settlers.
    func live() {
        // Reap last quarter's dead after the domains have heard their death and the heirs have had a turn.
        for (i, b) in t.hamlet.bodies.enumerated() where b.isThere && b.b.isDead { r.erase(BodyID(index: UInt32(i), generation: 1)) }
        for v in s.all(.village) { let m = s.folk(v, r); guard !m.isEmpty else { r.end(v); for i in r.land.owner.indices where r.land.owner[i] == v { r.land.owner[i] = 0 }; continue }; r.groups[v]!.money = 50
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

    func testNamesReadLikeNames() { var d = Dice(seed: 4), seen = Set<String>(); for species in Naming.peoples.keys.sorted() { let r = Naming.recipes(for: species, &d); for k in [GroupKind.make, .village, .kingdom, .clan] { let n = Naming.make(r[k.rawValue]!, Sounds.sets[Naming.people(species).sounds], &d); XCTAssertTrue((2...40).contains(n.count), "\(species) \(k): \(n)"); seen.insert(n) }; }; XCTAssertGreaterThan(seen.count, 120); print("NAMES", seen.sorted().enumerated().filter { $0.offset % 6 == 0 }.map(\.element).joined(separator: ", ")) }
    func testTies() { let own = StatesDomain.entries; let l = Set(Lore.loners(Lore.entries).map { String($0.prefix { $0 != ":" }) }); print("LONERS", Lore.loners(Lore.entries).filter { x in own.contains { x.hasPrefix($0.key + ":") } }); XCTAssertTrue(l.isDisjoint(with: own.map(\.key))); XCTAssertEqual(own.filter { $0.kind == .culture }.count, 78); XCTAssertEqual(own.filter { $0.kind == .clan }.count, 29); XCTAssertEqual(own.filter { $0.kind == .language }.count, 26); XCTAssertEqual(own.filter { $0.kind == .religion }.count, 40); XCTAssertEqual(own.filter { $0.kind == .kingdom }.count, 5)
        for e in own { for x in e.against { XCTAssertNotNil(Lore.find(e.kind, x), "\(e.key) against \(x)") } } }
    func testCost() { let w = Vale(side: 200, seed: 2); for i in 0..<25 { w.village(100, Float(i % 5) * 38 + 20, Float(i / 5) * 38 + 20, wide: 18) }; w.t.run(3); var top = 0.0, sum = 0.0, n = 0
        w.r.measure = { part, ns in if part == "states" { let c = Double(ns) / 1e6; top = max(top, c); sum += c; n += 1 } }
        w.t.run(11); w.r.measure = nil; XCTAssertEqual(n, 330); print("COST ms a step: mean \(sum / Double(n)), worst \(top)"); XCTAssertLessThan(sum / Double(n), 1.5) }
}
