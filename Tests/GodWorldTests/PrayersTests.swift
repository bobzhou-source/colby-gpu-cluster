import XCTest
import simd
import VoxelEngine
import WorldSim
@testable import GodWorld

/// People in trouble kneel and ask, and every way it can end leaves a mark. The ground and the trouble are stand-ins: TEST DATA.
final class PrayersTests: XCTestCase {
    /// A village of six with fields, where nothing happens by itself unless a part is named.
    private func village(running: Set<String> = [], seed: UInt64 = 1, side: Int = 64) throws -> (t: Trial, v: Ref, folk: [BodyID]) {
        let t = Trial(side: side, seed: seed), r = t.r
        for part in Realm.kinds where part.name != "hand" && !running.contains(part.name) { r.laws["hand.run." + part.name] = false }
        r.ages.isHeld = true
        let folk = (0..<6).map { k in r.create("human", at: [28 + Float(k % 3) * 1.5, 30 + Float(k / 3) * 1.5]) { s in s.name = ["Ann", "Bo", "Cy", "Dee", "Eve", "Fay"][k]; s.traits = []; s.born = -25; s.isGrown = true; s.awe = 0.4 }! }
        let towns = r.part(TownsDomain.self), v = try XCTUnwrap(towns.settle(folk[0], at: [30.5, 30.5], r))
        for id in folk.dropFirst() { r.join(id, .village, v) }
        let faith = r.found(.religion, "The Long Nap", by: folk[0])
        for id in folk { r.join(id, .religion, faith); r.souls[id]![.belief] = 0.6; r.souls[id]![.food] = 1 }
        towns.towns[v]!.fields = (34..<40).compactMap { r.land.index([Float($0) + 0.5, 30.5]) }; r.groups[v]!.goods = [:]
        soak(t, 255); return (t, v, folk)
    }
    private func soak(_ t: Trial, _ much: UInt8) { let land = t.r.part(LandDomain.self); land.moist = [UInt8](repeating: much, count: t.r.land.tiles.count) }
    private func hand(_ t: Trial) -> HandDomain { t.r.part(HandDomain.self) }
    private func god(_ t: Trial) -> [String] { t.r.history.filter { $0.section == .god }.map(\.text) }
    /// Runs until somebody asks for that, and says who.
    private func wait(_ t: Trial, for k: Prayer.Kind, atMost seconds: Int = 20) throws -> Prayer {
        for _ in 0..<seconds { if let x = hand(t).prayers.first(where: { $0.kind == k }) { return x }; t.run(1) }
        return try XCTUnwrap(hand(t).prayers.first { $0.kind == k }, "nobody asked for it")
    }

    func testAPlaceWithWetFieldsAsksForNothing() throws { let (t, _, _) = try village(); t.run(25); XCTAssertEqual(hand(t).prayers.map(\.words), []) }

    func testDroughtIsOnePrayerOfManyAndRainAnswersIt() throws {
        let (t, v, folk) = try village(), r = t.r; soak(t, 0)
        let x = try wait(t, for: .drought); XCTAssertEqual(x.village, v); XCTAssertTrue(folk.contains(x.asker))
        t.run(14); XCTAssertEqual(hand(t).prayers.count, 1); XCTAssertGreaterThan(hand(t).prayers[0].others, 0)
        XCTAssertEqual(Set(hand(t).prayers[0].with).count, hand(t).prayers[0].with.count); XCTAssertFalse(hand(t).prayers[0].with.contains(x.asker))
        XCTAssertEqual(hand(t).sights(r).count, 1)
        let awe = r.souls[x.asker]?.awe ?? 0
        t.wield("sky.rain", 36, 30); XCTAssertNotNil(hand(t).prayers.first?.helped)
        soak(t, 255); t.run(1.5)
        XCTAssertEqual(hand(t).prayers.count, 0); XCTAssertTrue(god(t).contains { $0.contains("prayed for rain. You sent it.") }, "\(god(t))")
        XCTAssertGreaterThan(r.souls[x.asker]?.awe ?? 0, awe)
        XCTAssertTrue(r.souls[x.asker]!.memories.contains { ($0.what ?? "").contains("the sky heard me") })
        soak(t, 0); t.run(20); XCTAssertEqual(hand(t).prayers.count, 0, "asked again at once")
    }

    func testRainThatCameByItselfIsNotYourDeed() throws {
        let (t, _, _) = try village(); soak(t, 0); let x = try wait(t, for: .drought); hand(t).saw([x.id]); soak(t, 255); t.run(1.5)
        XCTAssertEqual(hand(t).prayers.count, 0); XCTAssertTrue(god(t).contains { $0.contains("It came by itself.") }, "\(god(t))"); XCTAssertFalse(god(t).contains { $0.contains("You sent it") })
    }

    func testAnotherPowerFarAwayDoesNotCount() throws {
        let (t, _, _) = try village(side: 96); soak(t, 0); _ = try wait(t, for: .drought)
        t.wield("sky.rain", 90, 90); XCTAssertNil(hand(t).prayers.first?.helped)
        t.wield("land.water", 36, 33, radius: 0); XCTAssertNotNil(hand(t).prayers.first?.helped, "water is water, however it gets there")
    }

    func testStrikingThoseWhoAskMakesThemFearYou() throws {
        let (t, _, folk) = try village(), r = t.r; soak(t, 0); _ = try wait(t, for: .drought); t.run(14)
        let x = try XCTUnwrap(hand(t).prayers.first), other = try XCTUnwrap(x.with.first), awe = r.souls[x.asker]?.awe ?? 0
        t.wield("hand.kill", 0, 0, radius: 0, hit: .being(other)); t.run(1.5)
        XCTAssertEqual(hand(t).prayers.count, 0); XCTAssertTrue(god(t).contains { $0.contains("You hurt them instead.") }, "\(god(t))")
        XCTAssertLessThan(r.souls[x.asker]?.awe ?? 0, awe); XCTAssertTrue(folk.contains { r.souls[$0]!.memories.contains { ($0.what ?? "").contains("the sky hurt us") } })
    }

    func testAnUnheardPrayerCostsFaith() throws {
        let (t, _, _) = try village(), r = t.r; soak(t, 0); let x = try wait(t, for: .drought), before = r.souls[x.asker]![.belief]
        hand(t).saw([x.id]); t.run(Realm.year + 4)
        XCTAssertEqual(hand(t).prayers.count, 0); XCTAssertLessThan(r.souls[x.asker]![.belief], before)
        XCTAssertTrue(r.souls[x.asker]!.memories.contains { ($0.what ?? "").contains("Nobody answered") }); XCTAssertTrue(god(t).contains { $0.contains("Nothing came.") }, "\(god(t))")
        XCTAssertNil(hand(t).tasks[x.asker])
    }

    func testNobodyStaysOnItsKneesBesideAFire() throws {
        let (t, _, _) = try village(), r = t.r; soak(t, 0); let x = try wait(t, for: .drought)
        for _ in 0..<20 where !hand(t).isPraying(x.asker) { t.run(1) }
        XCTAssertTrue(hand(t).isPraying(x.asker))
        for i in r.land.under(try XCTUnwrap(r.place(x.asker)), Brush(radius: 2)) { r.land.edit(i) { $0.fire = 200 } }
        t.run(1.1); XCTAssertFalse(hand(t).isPraying(x.asker))
    }

    func testAGhoulAtTheDoorIsPrayedAwayWithAnyWeapon() throws {
        let (t, v, folk) = try village(), r = t.r
        let ghoul = try XCTUnwrap(r.create("ghoul", at: [30, 41])); r.part(TownsDomain.self).towns[v]!.hasFoes = true
        let x = try wait(t, for: .foes, atMost: 5); XCTAssertTrue(folk.contains(x.asker)); XCTAssertEqual(x.about, ghoul)
        t.wield("hand.kill", 30, 41, radius: 0, hit: .being(ghoul)); t.run(1.5)
        XCTAssertFalse(hand(t).prayers.contains { $0.kind == .foes }); XCTAssertTrue(god(t).contains { $0.contains("You saw to that.") }, "\(god(t))"); XCTAssertFalse(god(t).contains { $0.contains("instead") })
    }

    func testAnEmptyCradleIsFilledByTheStork() throws {
        let (t, _, folk) = try village(), r = t.r, a = folk[0], b = folk[1]
        r.souls[a]!.sex = .female; r.souls[b]!.sex = .male; r.souls[a]!.lover = b; r.souls[b]!.lover = a
        for id in [a, b] { var m = r.part(BodyDomain.self).more[id] ?? BodyDomain.More(); m.wed = r.years - 4; r.part(BodyDomain.self).more[id] = m }
        let x = try wait(t, for: .child, atMost: 250), p = try XCTUnwrap(r.place(a)), before = r.souls.count
        t.wield("hand.stork", p.x, p.y, radius: 1, hit: .being(a)); XCTAssertGreaterThan(r.souls.count, before); t.run(1.5)
        XCTAssertFalse(hand(t).prayers.contains { $0.id == x.id }); XCTAssertTrue(god(t).contains { $0.contains("prayed for a child. You sent one.") }, "\(god(t))")
    }

    func testAChildGetsTheAnimalItAskedForAndKeepsIt() throws {
        let (t, v, folk) = try village(), r = t.r, child = folk[3]; r.souls[child]!.isGrown = false; r.souls[child]!.born = r.years - 7; r.groups[v]!.goods = [.grain: 60]
        let x = try wait(t, for: .small, atMost: 1500); XCTAssertEqual(x.asker, child)
        let p = try XCTUnwrap(r.place(child)); t.wield(try XCTUnwrap(x.power), p.x + 4, p.y, radius: 0); t.run(1.5)
        let pet = try XCTUnwrap(r.animals(of: child).first, "it belongs to nobody"); XCTAssertEqual("hand.spawn." + r.souls[pet]!.species, x.power); XCTAssertFalse(r.souls[pet]!.name.isEmpty)
        XCTAssertFalse(hand(t).prayers.contains { $0.id == x.id }); XCTAssertTrue(god(t).contains { $0.contains("You sent one.") }, "\(god(t))")
    }

    func testTakingTheHelpBackTakesItBack() throws {
        let (t, _, _) = try village(); soak(t, 0); _ = try wait(t, for: .drought)
        t.wield("sky.rain", 36, 30); XCTAssertNotNil(hand(t).prayers.first?.helped); _ = t.r.undo(); XCTAssertNil(hand(t).prayers.first?.helped)
    }

    func testIgnoringOnlyPutsThePlateAway() throws {
        let (t, _, _) = try village(); soak(t, 0); let x = try wait(t, for: .drought)
        hand(t).ignore([x.id], t.r); t.run(1); XCTAssertEqual(hand(t).prayers.first?.isIgnored, true); XCTAssertEqual(hand(t).sights(t.r).count, 1)
    }

    /// Somebody of the village asks for that, without the trouble having to come about first.
    @discardableResult private func ask(_ t: Trial, _ k: Prayer.Kind, _ id: BodyID, _ v: Ref, about: BodyID? = nil) -> Ref {
        var x = Prayer(id: t.r.ref(), kind: k, asker: id, village: v, words: "Please.", power: nil, place: [30, 30], since: t.r.time); x.about = about
        hand(t).prayers.append(x); return x.id
    }
    private func calling(_ t: Trial) -> [Ref] { hand(t).sights(t.r).filter { $0.isCalling && !$0.isIgnored }.map(\.id) }

    func testAWishWaitsForItsPlateAndTheNextForAYearOfQuiet() throws {
        let (t, v, folk) = try village(), r = t.r
        let first = ask(t, .child, folk[0], v, about: folk[1]); t.run(3); XCTAssertEqual(calling(t), [], "it has not waited at all")
        t.run(12); XCTAssertEqual(calling(t), [first]); let second = ask(t, .child, folk[2], v, about: folk[3]); t.run(15)
        XCTAssertEqual(calling(t), [first], "two at once"); XCTAssertEqual(hand(t).sights(r).count, 2, "and yet both are asked")
        hand(t).ignore([first], r); t.run(Realm.year * 0.5); XCTAssertEqual(calling(t), [], "no quiet at all")
        let third = ask(t, .child, folk[4], v, about: folk[5]); t.run(Realm.year * 0.5 + 3)
        XCTAssertEqual(calling(t).count, 1); XCTAssertTrue([second, third].contains(calling(t)[0]))
    }

    func testAnEmptyStoreDoesNotWaitButNeverInterruptsYou() throws {
        let (t, v, folk) = try village(), r = t.r; r.groups[v]!.numbers["famine"] = r.years
        hand(t).isHandFull = true; let x = ask(t, .hunger, folk[0], v); t.run(4); XCTAssertEqual(calling(t), [], "you had your hands full")
        hand(t).isHandFull = false; t.run(2); XCTAssertEqual(calling(t), [x])
        // Somewhere else, just after you said later.
        hand(t).ignore([x], r); hand(t).prayers.removeAll(); let y = ask(t, .hunger, folk[1], v); hand(t).prayed = [:]; t.run(4); XCTAssertEqual(calling(t), [], "you had just put one away")
        t.run(Realm.year / 4); XCTAssertEqual(calling(t), [y], "a year is too long for the hungry")
    }

    func testWhatYouNeverSawIsNoNewsAndCostsLittle() throws {
        func faith(seen: Bool) throws -> (lost: Float, lines: [String], remembers: Bool) {
            let (t, _, _) = try village(), r = t.r; soak(t, 0); let x = try wait(t, for: .drought), before = r.souls[x.asker]![.belief]
            if seen { hand(t).saw([x.id]) }
            for _ in 0..<50 where hand(t).prayers.contains(where: { $0.id == x.id }) { t.run(1) }
            XCTAssertFalse(hand(t).prayers.contains { $0.id == x.id })
            return (before - r.souls[x.asker]![.belief], god(t), r.souls[x.asker]!.memories.contains { ($0.what ?? "").hasPrefix("Prayed for rain.") })
        }
        let hidden = try faith(seen: false), shown = try faith(seen: true)
        XCTAssertEqual(hidden.lines, []); XCTAssertTrue(hidden.remembers, "the one who asked knows"); XCTAssertEqual(shown.lines.count, 1)
        XCTAssertGreaterThan(hidden.lost, 0); XCTAssertLessThan(hidden.lost, shown.lost)
    }

    func testAPlaceDoesNotRepeatWhatItAskedForInVain() throws {
        let (t, v, folk) = try village(), r = t.r; soak(t, 0); let x = try wait(t, for: .drought)
        for _ in 0..<50 where hand(t).prayers.contains(where: { $0.id == x.id }) { t.run(1) }
        t.run(Realm.year * 2); XCTAssertFalse(hand(t).prayers.contains { $0.kind == .drought }, "asked again")
        // Those who knelt are gone, and their children know nothing of it.
        for id in folk { r.souls[id]!.born = r.years - 15 }; hand(t).unheard["\(v).drought"] = r.years - 10; hand(t).prayed = [:]
        _ = try wait(t, for: .drought, atMost: 80)
    }

    /// Ann's child, or her grown friend, dies of this and is buried.
    private func bury(_ t: Trial, _ id: BodyID, _ cause: Wound, mourner: BodyID) throws -> Ref {
        let r = t.r, p = try XCTUnwrap(r.place(id)); r.souls[mourner]!.feelings[id] = 0.9; r.souls[id]!.friend = mourner; r.souls[mourner]!.friend = id
        r.harm(id, 1e6, cause); t.run(0.5); t.wield("gore.bury", p.x, p.y, radius: 1); t.run(0.5)
        return try XCTUnwrap(r.part(GoreDomain.self).grave(of: id), "no grave")
    }
    /// Not comforted yet, whatever else the day brings.
    private func grieve(_ t: Trial, _ id: BodyID, for dead: BodyID) {
        let body = t.r.part(BodyDomain.self); t.r.afflict(id, "mourning", for: 20); var m = body.more[id] ?? BodyDomain.More(); m.graveOf = dead; body.more[id] = m; t.run(1)
    }
    private func asksForTheDead(_ cause: Wound, born: Double, isGrown: Bool = true) throws -> Bool {
        let (t, _, folk) = try village(running: ["gore", "body"]), r = t.r
        r.souls[folk[1]]!.born = r.years - born; r.souls[folk[1]]!.isGrown = isGrown; _ = try bury(t, folk[1], cause, mourner: folk[0])
        for _ in 0..<20 { if hand(t).prayers.contains(where: { $0.kind == .death }) { return true }; grieve(t, folk[0], for: folk[1]) }
        return false
    }

    func testOnlyAChildOrAViolentEarlyDeathIsPrayedOver() throws {
        XCTAssertTrue(try asksForTheDead(.claw, born: 20)); XCTAssertTrue(try asksForTheDead(.sickness, born: 6, isGrown: false))
        XCTAssertFalse(try asksForTheDead(.sickness, born: 20)); XCTAssertFalse(try asksForTheDead(.claw, born: 70)); XCTAssertFalse(try asksForTheDead(.age, born: 70))
    }

    func testTheBuriedComeBackAsWhoTheyWereAndGoDownAgain() throws {
        let (t, v, folk) = try village(running: ["gore", "body"]), r = t.r, ann = folk[0], gore = r.part(GoreDomain.self)
        r.souls[folk[1]]!.born = r.years - 20; let g = try bury(t, folk[1], .claw, mourner: ann)
        for _ in 0..<20 where !hand(t).prayers.contains(where: { $0.kind == .death }) { grieve(t, ann, for: folk[1]) }
        let x = try XCTUnwrap(hand(t).prayers.first { $0.kind == .death }), sight = try XCTUnwrap(hand(t).sights(r).first { $0.id == x.id }), spot = try XCTUnwrap(r.structures[g]?.middle)
        XCTAssertEqual(sight.place, spot, "the plate leads to the grave"); XCTAssertEqual(sight.power, "hand.revive"); XCTAssertEqual(sight.hint?.contains("Bo"), true)
        t.wield("hand.revive", spot.x, spot.y, radius: 0)
        let bo = try XCTUnwrap(r.souls.first { $0.value.name == "Bo" }?.key); XCTAssertTrue(r.isAlive(bo)); XCTAssertEqual(r.souls[bo]![.village], v); XCTAssertTrue(r.souls[ann]!.memories.contains { $0.other == bo }, "a stranger to her own friend"); XCTAssertNil(gore.graves[g])
        XCTAssertEqual(hand(t).prayers.first { $0.id == x.id }?.about, bo)
        _ = r.undo(); XCTAssertNotNil(gore.graves[g]); XCTAssertFalse(r.souls.values.contains { $0.name == "Bo" }); XCTAssertNil(hand(t).prayers.first { $0.id == x.id }?.helped)
        t.wield("hand.revive", spot.x, spot.y, radius: 0); t.run(1.5)
        XCTAssertFalse(hand(t).prayers.contains { $0.id == x.id }); XCTAssertTrue(god(t).contains { $0.contains("prayed for Bo. You gave") }, "\(god(t))")
        XCTAssertEqual(r.souls.values.filter { $0.name == "Bo" }.count, 1)
    }

    func testTheLawSilencesThem() throws {
        let (t, _, _) = try village(); soak(t, 0); let x = try wait(t, for: .drought); t.r.setLaw("hand.prayers", false); t.run(20)
        XCTAssertEqual(hand(t).prayers.count, 0); XCTAssertFalse(hand(t).isPraying(x.asker))
    }

    func testSameSeedSamePrayers() throws {
        func words() throws -> [String] { let (t, _, _) = try village(seed: 9); soak(t, 0); t.run(25); return hand(t).prayers.flatMap { x in [x.words] + ([x.asker] + x.with).map(\.key) } }
        let a = try words(), b = try words(); XCTAssertFalse(a.isEmpty); XCTAssertEqual(a, b)
    }

    func testAPrayerOutlivesASavedWorld() throws {
        let (t, _, _) = try village(); soak(t, 0); let x = try wait(t, for: .drought), name = t.r.souls[x.asker]!.name
        let (s, l) = try Realm.read(t.r.saved()), h = Hamlet(side: 64), world = Realm(land: l, people: h, plan: s.plan); try world.open(s, l)
        let y = try XCTUnwrap(world.part(HandDomain.self).prayers.first)
        XCTAssertEqual(y.words, x.words); XCTAssertEqual(world.souls[y.asker]?.name, name)
    }
}
