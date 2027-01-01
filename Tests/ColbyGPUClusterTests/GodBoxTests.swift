import os
@testable import VoxelEngine
@testable import WorldSim
import XCTest
import simd
@testable import ColbyGPUCluster

/// TEST SCENARIO, NOT CLUSTER DATA. Every power of the God Box, used on a pretend copy and run through the city's own loop.
@MainActor final class GodBoxTests: XCTestCase {
    @MainActor private final class Box {
        let snapshot: ClusterSnapshot, scape: CityScape, paths: CitySceneStaticPaths, old = CityWorldSimulation(), start: Date, sample: CityPalette.Sample
        let clock = OSAllocatedUnfairLock(initialState: 0.0), feeder: EngineFeeder
        var t = 0.0, beats = 0, frame: CityFrameState!
        var life: SimDriver { feeder.life }
        var world: CrowdWorld { Mirror(reflecting: life).children.first { $0.label == "world" }!.value as! CrowdWorld }
        var c: Columns { world.store.columns }
        var state: WorldState { old.worldState }
        var now: Date { start + t }
        init(isBox: Bool = true) { snapshot = CityScenario.healthySnapshot((try? CityScenario.readSnapshot(URL(fileURLWithPath: "/tmp/cgc-live-snap.json"))) ?? CityScenario.fixture(.colby, date: SmallCity.now))
            scape = CityScape.build(snapshot: snapshot); paths = CitySceneStaticPaths(scape: scape); start = snapshot.generatedAt; sample = CityPalette.frame(date: start, demo: false, dayFraction: 0.5).sample
            feeder = EngineFeeder(clock: { [clock] in clock.withLock { $0 } }); if isBox { old.decree = .init() }
            old.reconcile(scape: scape, date: start, reduceMotion: false, observation: snapshot.fixtureObservation()); tell(); life.show(); life.catchUp() }
        func tell() { frame = old.frame(scape: scape, staticPaths: paths, date: now, band: .street, reduceMotion: false, sample: sample, demo: true)
            old.watch(life.road); feeder.step(.init(scape: scape, paths: paths, frame: frame, sample: sample, stages: old.stages, date: now, reduceMotion: false, density: 1, pulse: nil)) }
        func beat() { t += 1.0 / 30; beats += 1; let now = t; clock.withLock { $0 = now }; if beats % 5 == 0 || beats % 5 == 2 { tell() }
            // The cluster is asked again every fifteen seconds, and what a god wants outlives that.
            if beats % 450 == 0 { var again = snapshot; again.generatedAt = self.now; old.reconcile(scape: scape, date: self.now, reduceMotion: false, observation: again.fixtureObservation()) }
            life.catchUp() }
        /// Runs until it is so. Nil: it never was.
        @discardableResult func run(_ seconds: Double, until done: () -> Bool = { false }) -> Double? { let from = t; for _ in 0..<Int(seconds * 30) { beat(); if done() { return t - from } }; return nil }
        /// As a click in the app does it.
        @discardableResult func wield(_ power: CityPower, _ p: CGPoint = .zero) -> (place: SIMD3<Float>?, words: String) {
            let deed = old.wield(power, at: p, scape: scape, paths: paths, date: now); if let place = deed.place, let cue = power.cue(at: place) { life.play(cue) }; return deed }
        var people: [Int] { (0..<world.store.rows).filter { c.flags[$0].contains(.alive) && Life.isPerson(c.kind[$0]) } }
        var dead: [Int] { people.filter { c.posture[$0] == .dead } }
        var walkers: [Int] { people.filter { c.posture[$0] == .walking && !RoofView.isUp(c.goal[$0]) && c.home[$0] != Store.none && c.height[$0] < 2 } }
        func spot(_ i: Int) -> CGPoint { CGPoint(x: CGFloat(c.place[i].x), y: CGFloat(c.place[i].y)) }
        /// Where most people walk.
        var crowd: CGPoint { let all = walkers, c = c, best = stride(from: 0, to: all.count, by: max(1, all.count / 100)).map { all[$0] }.max { a, b in
            all.count { simd_distance_squared(c.place[$0], c.place[a]) < 64 } < all.count { simd_distance_squared(c.place[$0], c.place[b]) < 64 } }!; return spot(best) }
        func soldiers() -> Int { people.count { c.kind[$0] == .rifle || c.kind[$0] == .heavy } }
        /// Buildings at work, away from the rim.
        var atWork: [CityPlot] { scape.plots.filter { p in !p.isCivic && old.worldState.plots[p.id]?.locked == false && p.buildings.contains { _ in true } && p.mode == .lit } }
    }
    private func fires(_ b: Box) -> Int { b.state.field.active.count { b.state.field.fire[Int($0)] > 40 } }

    func testZombiesBiteAndSoldiersFightThem() { let b = Box(); b.run(5); let p = b.crowd; XCTAssertEqual(b.world.life.tally.horde, 0)
        XCTAssertNotNil(b.wield(.zombies, p).place); let up = b.run(20) { b.world.life.tally.horde > 20 }; XCTAssertNotNil(up)
        let bites = b.run(60) { b.world.life.tally.bites > 0 }; XCTAssertNotNil(bites, "nobody is bitten")
        XCTAssertNotNil(b.wield(.soldiers, p).place); let shots = b.run(60) { b.world.life.tally.hits > 0 }; XCTAssertNotNil(shots, "nobody shoots a zombie")
        print("GODBOX zombies up \(up ?? -1), bite \(bites ?? -1), soldiers \(b.soldiers()) hit \(shots ?? -1), \(b.world.life.tally)")
        b.run(25); b.wield(.peace); b.run(2); XCTAssertEqual(b.world.life.tally.horde, 0, "peace left some"); XCTAssertEqual(b.dead.count, 0) }

    func testHealingRaisesTheDeadAndCuresTheSick() { let b = Box(); b.run(5); let p = b.crowd, near = b.walkers.filter { hypot(b.spot($0).x - p.x, b.spot($0).y - p.y) < 5 }.prefix(12), w = b.world
        XCTAssertGreaterThan(near.count, 5); for i in near { w.life.hurt(w.frame, w, i, 400, push: .zero, .crush) }; b.run(1); let down = b.dead.count; XCTAssertGreaterThanOrEqual(down, near.count)
        b.run(1); XCTAssertGreaterThanOrEqual(b.life.toll.fallen, near.count); b.wield(.heal, p); b.run(3); print("GODBOX healed: dead \(down) -> \(b.dead.count), toll \(b.life.toll)")
        XCTAssertTrue(near.allSatisfy { b.c.posture[$0] != .dead && b.c.health[$0] == 255 }); XCTAssertGreaterThanOrEqual(b.life.toll.healed, near.count) }

    func testTheHandLiftsCarriesThrowsAndSetsDown() { let b = Box(); b.run(5); func pick() -> Int { let i = b.walkers.first { i in b.world.frame.ground.clearance(b.c.place[i], b.c.height[i]).d > 1.5 }!; return i }
        // Up, and gently down again.
        let i = pick(), from = SIMD3(b.c.place[i].x, b.c.place[i].y, b.c.height[i]), g = UInt8(truncatingIfNeeded: b.c.generation[i])
        b.life.hold(.init(row: i, generation: g, at: from + [0, 0, 2.5])); b.run(2); XCTAssertEqual(b.c.height[i], from.z + 2.5, accuracy: 0.4, "not lifted")
        b.life.hold(.init(row: i, generation: g, at: from + [0, 0, 0.2])); b.run(1); b.life.hold(nil); b.run(8); print("GODBOX set down: \(b.c.posture[i]) health \(b.c.health[i]) z \(b.c.height[i]) from \(from.z)")
        XCTAssertNotEqual(b.c.posture[i], .dead); XCTAssertNotEqual(b.c.posture[i], .grabbed); XCTAssertEqual(b.c.health[i], 255)
        // Dropped from high above.
        let j = pick(), at = SIMD3(b.c.place[j].x, b.c.place[j].y, b.c.height[j]), h = UInt8(truncatingIfNeeded: b.c.generation[j])
        b.life.hold(.init(row: j, generation: h, at: at + [0, 0, 14])); b.run(3); XCTAssertGreaterThan(b.c.height[j], at.z + 10); b.life.hold(nil); b.run(4)
        print("GODBOX dropped: \(b.c.posture[j]) z \(b.c.height[j])"); XCTAssertEqual(b.c.posture[j], .dead, "a deep fall does nothing"); XCTAssertLessThan(b.c.height[j], at.z + 2)
        // Someone who is not there any more.
        b.life.hold(.init(row: j, generation: h &+ 1, at: at + [0, 0, 5])); b.run(1); XCTAssertEqual(b.c.posture[j], .dead); b.life.hold(.init(row: 9_999_999, generation: 0, at: at)); b.run(1); b.life.hold(nil) }

    /// Wherever he is sent, he ends up at a building he can reach, and fires.
    func testGodzillaWalksUpAndFires() { for name in ["n1", "n10", "n16"] { let b = Box(); b.run(4); guard let p = b.atWork.first(where: { $0.node.name == name }) ?? b.atWork.first else { return XCTFail("nobody works") }
        XCTAssertNotNil(b.wield(.godzilla, p.footprint.cityCenter).place); var sent: [String] = []; let came = b.run(110) { if let h = b.old.decree?.godzilla?.host, sent.last != h { sent.append(h) }; return b.frame.kaiju.strike != nil }, shot = b.run(20) { b.frame.fantasy.kaiju.skyBeam > 0.5 }, burns = b.run(20) { fires(b) > 0 }
        print("GODBOX godzilla sent to \(p.node.name), stands after \(came ?? -1), fires after \(shot ?? -1), burns after \(burns ?? -1), by way of \(sent), \(b.world.life.tally)"); XCTAssertNotNil(shot, "he does not fire") } }

    func testMeteorFireCrashAndRebuilding() { let b = Box(); b.run(4); let plots = b.atWork.sorted { $0.id < $1.id }, m = plots[plots.count / 3], g = plots[plots.count * 2 / 3]
        XCTAssertNotNil(b.wield(.meteor, m.footprint.cityCenter).place); XCTAssertNotNil(b.run(12) { !b.frame.fantasy.meteors.isEmpty }, "nothing falls"); XCTAssertNotNil(b.run(12) { fires(b) > 0 }, "no fire where it fell")
        let was = fires(b), road = b.scape.plots.map { CGPoint(x: $0.footprint.minX - 2, y: $0.footprint.midY) }.first { b.old.wield(.crash, at: $0, scape: b.scape, paths: b.paths, date: b.now).place != nil }
        XCTAssertNotNil(road); XCTAssertNotNil(b.run(3) { b.state.wrecks.count > 0 }, "no wreck"); XCTAssertNotNil(b.wield(.fire, g.footprint.cityCenter).place); b.run(1); XCTAssertGreaterThan(fires(b), was)
        XCTAssertNotNil(b.wield(.rebuild, g.footprint.cityCenter).place); XCTAssertNil(b.wield(.rebuild, g.footprint.cityCenter).place, "twice at once"); XCTAssertEqual(b.state.plots[g.id]?.life, .swept)
        let done = b.run(400) { b.state.plots[g.id]?.life == .occupied }; print("GODBOX stands again after \(done ?? -1)"); XCTAssertNotNil(done, "never rebuilt")
        b.wield(.peace); b.run(1); XCTAssertEqual(fires(b), 0, "it still burns") }

    func testSaucerDragonAndOldGods() { let b = Box(); b.run(4); let p = b.atWork.sorted { $0.id < $1.id }[0].footprint.cityCenter
        XCTAssertNotNil(b.wield(.saucer, p).place); let came = b.run(45) { b.frame.ufo.visible && b.frame.ufo.beam > 0.5 }; XCTAssertNotNil(came, "no saucer"); XCTAssertNotNil(b.run(90) { !b.frame.ufo.visible }, "it never leaves")
        b.run(1); XCTAssertEqual(b.frame.fantasy.golem.ward, 0); b.wield(.golem); XCTAssertNotNil(b.run(2) { b.frame.fantasy.golem.ward > 0 }, "the golem sleeps on"); b.wield(.golem); XCTAssertNotNil(b.run(2) { b.frame.fantasy.golem.ward == 0 })
        b.wield(.dragon); let flew = b.run(5) { b.frame.fantasy.dragon != nil }; XCTAssertNotNil(flew, "no dragon"); XCTAssertNotNil(b.run(70) { b.frame.fantasy.dragon == nil }, "it flies for ever")
        b.wield(.cthulhu); let rose = b.run(60) { b.frame.fantasy.cthulhu != nil }; XCTAssertNotNil(rose, "no Cthulhu"); b.wield(.cthulhu); let sank = b.run(90) { b.frame.fantasy.cthulhu == nil }; XCTAssertNotNil(sank, "he stays")
        let court = b.scape.plots.first { b.wield(.king, $0.footprint.cityCenter).place != nil }; XCTAssertNotNil(court); let king = b.run(60) { b.frame.fantasy.yellowKing != nil }; XCTAssertNotNil(king, "no King")
        b.wield(.king); let left = b.run(90) { b.frame.fantasy.yellowKing == nil }; XCTAssertNotNil(left, "the King stays")
        print("GODBOX saucer \(came ?? -1), dragon \(flew ?? -1), Cthulhu \(rose ?? -1) sinks \(sank ?? -1), King \(king ?? -1) leaves \(left ?? -1)") }

    func testWeatherComesAndStays() { let b = Box(); b.run(2)
        for (power, wet, white) in [(.rain, true, false), (.snow, false, true), (.storm, true, false), (.sun, false, false)] as [(CityPower, Bool, Bool)] { b.wield(power); b.run(20)
            let a = b.frame.atmosphere; print("GODBOX \(power.rawValue): rain \(a.liquid) snow \(a.frozen) tier \(b.state.sky.tier)")
            XCTAssertEqual(a.liquid > 0.05, wet, power.rawValue); XCTAssertEqual(a.frozen > 0.05, white, power.rawValue) } }

    func testAFewPowersAtOnceAndPeaceAfterwards() { let b = Box(); b.run(4); let p = b.crowd, q = b.atWork[0].footprint.cityCenter
        for power in CityPower.kind + CityPower.cruel where power != .peace { b.wield(power, power.isAimed ? (power == .zombies || power == .soldiers ? p : q) : .zero) }
        b.run(45); print("GODBOX all at once: \(b.world.life.tally), fires \(fires(b)), beam \(b.frame.fantasy.kaiju.skyBeam)"); b.wield(.peace); b.run(3)
        XCTAssertEqual(b.world.life.tally.horde, 0); XCTAssertEqual(fires(b), 0); XCTAssertEqual(b.old.decree?.king == nil, true) }

    func testPowersThatHitNothingSayWhy() { let b = Box(); b.run(1); let far = CGPoint(x: 5_000, y: 5_000)
        for power in CityPower.allCases where power.isAimed && power != .hand && power != .godzilla { let deed = b.wield(power, far); XCTAssertNil(deed.place, power.rawValue); XCTAssertFalse(deed.words.isEmpty, power.rawValue) }
        XCTAssertNotNil(b.wield(.godzilla, far).place, "he finds a working building from anywhere"); b.wield(.peace)
        // On a roof, whoever has to stand somewhere is sent to the street beside it.
        let roof = b.atWork[0].footprint.cityCenter; if let place = b.wield(.zombies, roof).place { let i = b.state.field.index(CGPoint(x: CGFloat(place.x), y: CGFloat(place.y)))!; XCTAssertEqual(b.state.field.flags[i] & WorldField.building, 0) }
        if let water = b.state.field.flags.indices.first(where: { b.state.field.flags[$0] & WorldField.riverWater != 0 }), let deed = Optional(b.old.wield(.fire, at: b.state.field.center(water), scape: b.scape, paths: b.paths, date: b.now)), let place = deed.place {
            let i = b.state.field.index(CGPoint(x: CGFloat(place.x), y: CGFloat(place.y)))!; XCTAssertEqual(b.state.field.flags[i] & WorldField.riverWater, 0, "water burns") } }

    /// The city of the real cluster has no god.
    func testNothingHappensOutsideTheBox() { let b = Box(isBox: false); b.run(2); let p = b.atWork[0].footprint.cityCenter
        for power in CityPower.allCases { let deed = b.wield(power, p); XCTAssertNil(deed.place, power.rawValue); XCTAssertEqual(deed.words, "") }
        b.run(12); XCTAssertNil(b.old.decree); XCTAssertEqual(b.world.life.tally.horde, 0); XCTAssertNil(b.frame.kaiju.strike); XCTAssertTrue(b.frame.fantasy.meteors.isEmpty); XCTAssertEqual(b.state.wrecks.count, 0) }

    /// "Play with this city" is one click: the city as it is, with no page in front of it.
    func testPlayGoesStraightIntoThisCity() throws { let copy = CityScenario.fixture(.colby, date: SmallCity.now), paths = CitySceneStaticPaths(scape: CityScape.build(snapshot: copy))
        let s = CitySceneSelection(liveDirector: CitySceneDriver(CityWorldSimulation())); s.play(copying: copy); XCTAssertEqual(s.choice, .godBox)
        let box = try XCTUnwrap(s.preview?.box); box.prepareCapture(on: paths, clock: { 0 }) { _ in }
        XCTAssertNotNil(box.session); XCTAssertNil(box.session?.room); XCTAssertFalse(box.isWild); XCTAssertEqual(box.city?.nodes.map(\.name), copy.nodes.map(\.name))
        let greeted = GodBox(); greeted.prepareCapture(on: paths, clock: { 0 }) { _ in }
        XCTAssertEqual(greeted.plan.shape, .valley); XCTAssertTrue(greeted.isWild)
        XCTAssertNotNil(greeted.session); XCTAssertNil(greeted.session?.room)
    }

    func testTheSceneIsACopyAndOnlyItHasAGod() async throws { let copy = CityScenario.fixture(.colby, date: SmallCity.now), box = CityScenePreview(.godBox, copying: copy)
        func hasGod(_ d: CitySceneDriver) async -> Bool { await withCheckedContinuation { k in d.enqueue { k.resume(returning: $0.decree != nil) } } }
        let live = CitySceneDriver(CityWorldSimulation()), s = CitySceneSelection(liveDirector: live)
        var gods = [await hasGod(box.director), await hasGod(CityScenePreview(.zombies).director)]; XCTAssertEqual(gods, [true, false])
        s.select(.godBox, copying: copy); let first = s.preview; XCTAssertEqual(s.choice, .godBox); s.select(.godBox, copying: copy); XCTAssertFalse(s.preview === first, "it does not start over")
        s.select(.live); XCTAssertNil(s.preview); gods = [await hasGod(live)]; XCTAssertEqual(gods, [false]) }
}
