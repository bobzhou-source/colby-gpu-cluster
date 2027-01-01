import XCTest
import simd
@testable import VoxelEngine
@testable import WorldSim

/// The crowd as the God Box knows it.
final class PopulaceTests: XCTestCase {
    /// Bare land 80 by 80 with a lake, x 50...70 and y 10...70, and a wall across the way at y 30, x 10...30. No streets.
    private final class Land { static let side = 80; let solids = SolidWorld(bake: nil), w: CrowdWorld; var events: [SimEvent] = [], input = SimInput(truth: Truth())
        static func ground(_ height: (Int, Int) -> Float = { _, _ in 0 }) -> SceneChange { let n = side; func at<T>(_ f: (Int, Int) -> T) -> [T] { (0..<n * n).map { f($0 % n, $0 / n) } }
            func isLake(_ x: Int, _ y: Int) -> Bool { x >= 50 && x < 70 && y >= 10 && y < 70 }
            return .terrain(origin: .zero, cell: 1, columns: n, heights: at { isLake($0, $1) ? -1.5 : height($0, $1) }, paint: .init(repeating: 7 << 24, count: n * n), water: at { isLake($0, $1) ? -0.2 : -9999 }) }
        static func wall(_ id: InstanceID, _ low: SIMD2<Float>, _ size: SIMD3<Float>) -> [SceneChange] { let m = "wall\(id)"; return [.define(m, [Box(low: .zero, high: size * 36, color: 0x808080, material: .stone)]), .put(id, Instance(model: m, position: SIMD3(low.x, low.y, 0)))] }
        init(seed: UInt64 = 5, capacity: Int = 2000, threads: Int = 1, walls: Bool = true) { solids.apply([Self.ground()] + (walls ? Self.wall(1, [10, 30], [20, 1, 2]) : [])); solids.tick()
            w = CrowdWorld(solids: solids, low: .zero, high: SIMD2(80, 80), streets: [], seed: seed, capacity: capacity, threads: threads) }
        /// What happened by hand between two steps counts too.
        private var counted = 0
        func run(_ n: Int, _ each: (Int) -> Void = { _ in }) { for k in 0..<n { events += w.events.dropFirst(counted); solids.tick(); w.step(input); events += w.events; counted = w.events.count; each(k) } }
        func add(_ k: BodyKind, _ x: Float, _ y: Float) -> BodyID { w.spawn(k, at: SIMD3(x, y, 0), look: 0)! }
        func at(_ id: BodyID) -> SIMD2<Float> { let p = w.being(id)!.place; return [p.x, p.y] }
        func fell(_ id: BodyID) -> Int { events.filter { $0 == .fell(id) }.count } }

    func testANewcomerIsThereAtOnceAndGoneAtOnce() {
        let l = Land(), id = l.add(.elf, 10, 10); var met: [BodyID] = []; l.w.near([10, 10], 1) { met.append($0.id); return true }
        XCTAssertEqual(met, [id], "met in the step it was made"); XCTAssertEqual(l.w.being(id)?.kind, .elf); XCTAssertEqual(l.w.being(id)?.health, 1)
        l.run(3); met = []; l.w.near([10, 10], 3) { met.append($0.id); return true }; XCTAssertEqual(met, [id], "and once only afterwards")
        l.w.remove(id); XCTAssertNil(l.w.being(id)); met = []; l.w.near([10, 10], 3) { met.append($0.id); return true }; XCTAssertEqual(met, [])
        XCTAssertNotNil(l.w.footing(near: [20, 20])); XCTAssertNil(l.w.footing(near: [60, 40]), "in the middle of a lake"); XCTAssertNil(l.w.footing(near: [200, 200]))
        XCTAssertTrue(l.w.isFree([18, 18], [22, 22])); XCTAssertFalse(l.w.isFree([18, 28], [22, 32]), "there is a wall"); XCTAssertFalse(l.w.isFree([48, 38], [54, 42]), "there is a lake")
    }

    func testEverybodyFindsTheWayRoundAWallAndRunningIsFaster() {
        let l = Land(), a = l.add(.dwarf, 20, 27), b = l.add(.civilian, 40, 5), c = l.add(.civilian, 42, 5)
        l.w.order(a, .go([20, 34, 0], run: true)); l.w.order(b, .go([40, 45, 0], run: false)); l.w.order(c, .go([42, 45, 0], run: true)); var inside = 0
        l.run(150) { _ in let p = l.at(a); if p.x > 10.1, p.x < 29.9, p.y > 30.1, p.y < 30.9 { inside += 1 } }
        XCTAssertGreaterThan(l.at(c).y - 5, 2 * (l.at(b).y - 5)); XCTAssertGreaterThan(l.at(b).y, 7)
        l.run(500) { _ in let p = l.at(a); if p.x > 10.1, p.x < 29.9, p.y > 30.1, p.y < 30.9 { inside += 1 } }
        XCTAssertLessThan(simd_distance(l.at(a), [20, 34]), 1); XCTAssertEqual(inside, 0, "through the wall")
    }

    func testEachKeepsToItsElement() {
        let l = Land(), deer = l.add(.deer, 45, 40), fish = l.add(.koi, 60, 40), frog = l.add(.frog, 46, 30), crow = l.add(.crow, 45, 20), boat = l.w.spawn(.fishingBoat, at: [60, 20, 0], look: 0)!
        for id in [deer, frog, crow] { l.w.order(id, .steer([2, 0])) }; l.w.order(fish, .steer([-2, 0])); l.w.order(boat, .steer([-2, 0]))
        l.run(240); XCTAssertLessThan(l.at(deer).x, 50.6, "a deer in deep water"); XCTAssertGreaterThan(l.at(frog).x, 52); XCTAssertGreaterThan(l.at(fish).x, 49.4, "a fish ashore"); XCTAssertGreaterThan(l.at(boat).x, 49.4)
        XCTAssertGreaterThan(l.at(crow).x, 55); XCTAssertGreaterThan(l.w.being(crow)!.place.z, 0.8, "a crow flies"); XCTAssertLessThan(l.w.being(boat)!.place.z, 0.1); XCTAssertGreaterThan(l.w.being(boat)!.place.z, -0.8, "a boat floats")
    }

    /// Every kind there is lives, moves when told, stands on something and is never lost.
    func testEveryKindCanMoveAndStrikeAndDie() {
        for kind in BodyKind.allCases where !kind.isThing { let l = Land(walls: false), n = Nature.of(kind), isWet = n.element == .water, x: Float = isWet ? 58 : 25, id = l.add(kind, x, 40), foe = l.add(isWet ? .koi : .civilian, x + 6, 40)
            let from = l.at(id); l.w.order(id, .steer([0, n.run])); l.run(60); let way = l.at(id).y - from.y
            XCTAssertGreaterThan(way, n.run * 0.8, "\(kind) does not get on"); XCTAssertLessThan(way, n.run * 2.4, "\(kind)")
            l.w.order(id, .attack(foe)); var t = Tuning(); t.strength = 8; l.w.tune(id, t); l.run(900)
            XCTAssertTrue(l.w.being(foe)!.isDead, "\(kind) cannot kill"); XCTAssertEqual(l.w.striker(of: foe), id, "\(kind)"); XCTAssertEqual(l.fell(foe), 1, "\(kind)")
            l.w.hurt(id, 2, push: [1, 0, 0.5], cause: .hand); XCTAssertTrue(l.w.being(id)!.isDead, "\(kind)"); l.run(90); XCTAssertEqual(l.fell(id), 1, "\(kind)")
            let z = l.w.being(id)!.place.z; XCTAssertLessThan(abs(z), 1.6, "\(kind) dead at \(z)") }
    }

    func testArmourLongLivesAndShieldsHoldBlowsOff() {
        func struck(_ change: (inout Tuning) -> Void) -> Float { let l = Land(), a = l.add(.orc, 20, 10), b = l.add(.orc, 21, 10); var t = Tuning(); change(&t); l.w.tune(b, t); l.w.order(b, .stay); l.w.order(a, .attack(b)); l.run(150); return 1 - l.w.being(b)!.health }
        let bare = struck { _ in }; XCTAssertGreaterThan(bare, 0.2); XCTAssertEqual(struck { $0.armour = 2 }, bare / 2, accuracy: 0.1); XCTAssertEqual(struck { $0.life = 4 }, bare / 4, accuracy: 0.06); XCTAssertEqual(struck { $0.isShielded = true }, 0)
    }

    func testHealingRaisesTheDeadAndDeathIsToldOnce() {
        let l = Land(), id = l.add(.rabbitfolk, 20, 10); l.w.hurt(id, 0.4, push: .zero, cause: .bite); XCTAssertEqual(l.w.being(id)!.health, 0.6, accuracy: 0.01)
        l.w.hurt(id, 1, push: [2, 0, 1], cause: .claw); XCTAssertTrue(l.w.being(id)!.isDead); l.w.hurt(id, 1, push: .zero, cause: .claw); l.run(400); XCTAssertEqual(l.fell(id), 1); XCTAssertTrue(l.w.being(id)!.isDead, "the dead of the realm stay dead")
        l.w.heal(id, 0.5); l.run(60); let b = l.w.being(id)!; XCTAssertFalse(b.isDead); XCTAssertEqual(b.health, 0.5, accuracy: 0.02); l.w.order(id, .go([30, 10, 0], run: true)); l.run(200); XCTAssertLessThan(simd_distance(l.at(id), [30, 10]), 1)
    }

    func testEveryShotFliesHurtsAndIsStoppedByAWall() {
        // Four high: a lobbed bottle may sail over two.
        for shot in Shot.allCases { let l = Land(walls: false); l.solids.apply(Land.wall(1, [10, 30], [20, 1, 4])); let a = l.add(.elf, 20, 26), b = l.add(.orc, 24, 26), behind = l.add(.orc, 20, 33); l.w.order(a, .stay); l.w.order(b, .stay); l.w.order(behind, .stay); l.run(2)
            l.w.shoot(shot, from: [20.3, 26, 0.4], to: [24, 26, 0.35], by: a, harm: 0.3); l.w.shoot(shot, from: [20, 26.4, 0.4], to: [20, 33, 0.4], by: a, harm: 0.3); XCTAssertEqual(l.w.being(b)!.health, 1, "it takes its time")
            l.run(120); XCTAssertLessThan(l.w.being(b)?.health ?? 0, 0.95, "\(shot) missed"); XCTAssertEqual(l.w.striker(of: b), a); XCTAssertEqual(l.w.being(behind)!.health, 1, "\(shot) went through the wall")
            XCTAssertGreaterThanOrEqual(l.events.filter { if case .impact = $0 { true } else { false } }.count, 2, "\(shot)"); XCTAssertEqual(l.w.store.live, 3, "\(shot) is still about") }
    }

    func testCampsAtWarFightAndCampsAtPeaceDoNot() {
        let l = Land(walls: false); var sides: [[BodyID]] = [[], []]; for k in 0..<12 { for s in 0..<2 { let id = l.add(s == 0 ? .orc : .elf, 20 + Float(s) * 5, 12 + Float(k)); l.w.enlist(id, camp: UInt16(s + 1)); sides[s].append(id) } }
        l.run(200); XCTAssertTrue(sides.joined().allSatisfy { l.w.being($0)!.health == 1 }, "a blow in peace")
        l.w.setWar(1, 2, true); l.run(300); XCTAssertGreaterThan(sides.joined().filter { l.w.being($0)!.isDead }.count, 3); let own = sides[0].contains { id in l.w.striker(of: id).map { sides[0].contains($0) } ?? false }; XCTAssertFalse(own, "struck by its own")
        l.w.setWar(1, 2, false); l.run(40); let hurt = sides.joined().map { l.w.being($0)!.health }; l.run(200); XCTAssertEqual(sides.joined().map { l.w.being($0)!.health }, hurt, "the war is over")
    }

    func testHiddenIsOutOfReachAndAFallHurts() {
        let l = Land(), a = l.add(.orc, 20, 10), b = l.add(.elf, 23, 10); l.w.hide(b, true); l.w.order(a, .attack(b)); l.run(120); XCTAssertEqual(l.w.being(b)?.health, 1); XCTAssertEqual(l.w.being(b)?.isIndoors, true)
        var bodies = [CrowdBody](repeating: CrowdBody(), count: 2000); let drawn = bodies.withUnsafeMutableBufferPointer { l.w.writeCrowd(into: $0) }; XCTAssertEqual(bodies.prefix(drawn).filter { $0.generation != 0 }.count, 1, "drawn though hidden")
        l.w.place(b, at: [40, 10, 0]); l.w.hide(b, false); XCTAssertEqual(l.at(b).x, 40, accuracy: 0.1); XCTAssertFalse(l.w.being(b)!.isIndoors)
        l.w.order(a, nil); l.w.launch(b, [3, 0, 2]); l.run(60); XCTAssertGreaterThan(l.at(b).x, 40.5); XCTAssertGreaterThan(l.w.being(b)!.health, 0.8, "a tumble")
        l.w.place(b, at: [40, 20, 12]); l.w.launch(b, [0.5, 0, 0.1]); l.run(120); XCTAssertLessThan(l.w.being(b)!.health, 0.8, "twelve floors"); XCTAssertEqual(l.w.being(b)!.place.z, 0, accuracy: 0.1)
    }

    func testPartsComeOffStayOffAndCanBeGivenBack() {
        let l = Land(), a = l.add(.wolffolk, 20, 10), b = l.add(.elf, 30, 10), start = l.w.store.live; l.w.sever(a, .leftArm, velocity: [1, 0, 2]); l.w.sever(a, .rightLeg, velocity: [1, 0, 2]); l.run(5)
        XCTAssertEqual(l.w.lost(a), Part.leftArm.mark | Part.rightLeg.mark); XCTAssertEqual(l.w.store.live, start + 2); XCTAssertEqual(l.events.filter { if case .severed(a, _, _, _) = $0 { true } else { false } }.count, 2)
        for r in 0..<l.w.store.rows where l.w.store.columns.kind[r] == .limb { XCTAssertEqual(l.w.store.columns.infection[r], BodyKind.wolffolk.rawValue, "whose arm it was") }
        l.w.restore(a, .leftArm); XCTAssertEqual(l.w.lost(a), Part.rightLeg.mark); l.w.setGore(0); l.w.sever(b, .head, velocity: [0, 0, 2]); l.run(5); XCTAssertEqual(l.w.store.live, start + 2, "no gore: nothing flies"); XCTAssertEqual(l.w.lost(b), Part.head.mark)
        l.w.withCrowd { XCTAssertTrue($0.allSatisfy { $0.blood == 0 }, "blood though none is wanted") }
    }

    func testFeedingAndDrinkingHoldTheirVictims() {
        let l = Land(), v = l.add(.vampire, 20, 10), m = l.add(.civilian, 23, 10), g = l.add(.ghoul, 30, 10), d = l.add(.civilian, 32, 10); l.w.hurt(d, 2, push: .zero, cause: .age); l.w.order(v, .drink(m)); l.w.order(g, .feed(d)); l.w.order(m, .go([23, 60, 0], run: true)); l.run(150)
        let away = l.at(m).y; l.run(30); XCTAssertEqual(l.at(m).y, away, accuracy: 0.2, "held"); XCTAssertEqual(l.w.being(m)!.posture, .grabbed); XCTAssertEqual(l.w.being(g)!.posture, .feeding)
        l.w.order(v, .stay); l.run(60); XCTAssertGreaterThan(l.at(m).y, away + 1, "let go")
    }

    /// New land rises, and a wall goes up, under and before people already on their way.
    func testTheGroundMayChangeUnderThem() {
        let l = Land(walls: false), a = l.add(.orc, 20, 20), b = l.add(.orc, 35, 20); l.w.order(a, .stay); l.run(5)
        l.solids.apply([Land.ground { x, y in x < 28 ? 3 : 0 }]); l.run(60); XCTAssertEqual(l.w.being(a)!.place.z, 3, accuracy: 0.2)
        l.w.order(b, .go([35, 40, 0], run: false)); l.solids.apply(Land.wall(9, [30, 30], [12, 1, 2])); var inside = 0; l.run(2400) { _ in let p = l.at(b); if p.x > 30.1, p.x < 41.9, p.y > 30.1, p.y < 30.9 { inside += 1 } }
        XCTAssertEqual(inside, 0); XCTAssertLessThan(simd_distance(l.at(b), [35, 40]), 1)
    }

    func testTheSameSeedIsTheSameHistoryOnAnyNumberOfThreads() {
        func history(_ threads: Int) -> [UInt64] { let l = Land(threads: threads), kinds = BodyKind.allCases.filter { !$0.isThing }; l.w.setWar(1, 2, true)
            for k in 0..<400 { guard let id = l.w.spawn(kinds[k % kinds.count], at: [5 + Float(k % 40), 5 + Float(k / 40) * 6, 0], look: UInt16(k)) else { continue } // no room for a giant there
                l.w.enlist(id, camp: UInt16(k % 3)); if k % 5 == 0 { l.w.order(id, .go([Float(75 - k % 60), 70, 0], run: k % 2 == 0)) } }
            return (0..<200).map { _ in l.run(1); return l.w.stateHash } }
        let one = history(1); XCTAssertEqual(one, history(4)); XCTAssertEqual(Set(one).count, 200)
    }

    // MARK: The city

    private func city(_ box: BoxWorld) -> CrowdWorld { CrowdWorld(solids: box, low: BoxWorld.low, high: BoxWorld.high, streets: [[40, 23, 0], [40, 230, 0]], seed: 41, capacity: 6000) }
    private func truth(_ box: BoxWorld) -> Truth { var t = Truth(); t.machines = box.plots.enumerated().map { k, p in .init(id: UInt32(k), site: .busy, load: 0.5, residents: 40, atWork: 0, low: p.low, high: p.high) }; return t }

    func testAResidentObeysAndGoesBackToItsDay() {
        let box = BoxWorld(), w = city(box); var input = SimInput(truth: truth(box)); for _ in 0..<60 { w.step(input) }
        let id = (0..<w.rows).lazy.compactMap { w.being($0) }.first { !$0.isIndoors && $0.home != nil && $0.posture == .walking }!.id, others = w.population
        let from = w.being(id)!.place, spot = w.footing(near: [from.x + 3, from.y])!; w.order(id, .go(spot, run: true)); for _ in 0..<200 { w.step(input) }
        XCTAssertLessThan(simd_distance(w.being(id)!.place, spot), 1.2); w.order(id, nil); XCTAssertFalse(w.folk.isOwn(Int(id.index), w.store.columns)); let there = w.being(id)!.place; var most: Float = 0
        for _ in 0..<900 { w.step(input); if let b = w.being(id) { most = max(most, simd_distance(b.place, there)) } }; XCTAssertGreaterThan(most, 2, "it stands about for ever"); XCTAssertEqual(w.population, others)
        // Whoever dies by the god's hand is not raised by the city; and a dead god takes nothing with it.
        w.hurt(id, 2, push: .zero, cause: .hand); input.cues = [.heal(at: w.being(id)!.place, reach: 5)]; for _ in 0..<120 { w.step(input); input.cues = [] }; XCTAssertTrue(w.being(id)!.isDead)
        let beast = w.spawn(.wolf, at: there, look: 0)!; w.disband(); XCTAssertNil(w.being(beast)); XCTAssertFalse(w.being(id)!.isDead); for _ in 0..<200 { w.step(input) }; XCTAssertEqual(w.population, others) }

    // MARK: The driver

    private final class Pal: Companion, @unchecked Sendable { var speed = 1.0, told: ((any Populace, [SimEvent], Double) -> CompanionNews)?, steps = 0; var haste: Double { speed }
        func step(_ people: any Populace, truth: Truth, events: [SimEvent], dt: Double) -> CompanionNews { steps += 1; return told?(people, events, dt) ?? CompanionNews() } }
    private final class Bench: @unchecked Sendable { let solids = SolidWorld(bake: nil); var time = 100.0, driver: SimDriver!, world: CrowdWorld?, hashes: [UInt64] = [], events: [SimEvent] = []
        init() { driver = SimDriver(.init(now: { [unowned self] in time }, calendar: { [unowned self] in time }, show: { [unowned self] w, _, _ in world = w as? CrowdWorld; hashes.append(world!.stateHash); events += w.events }), solids: solids, automatic: false) }
        func beat(_ n: Int) { for _ in 0..<n { driver.beat(); time += SimDriver.dt } } }

    /// A companion that only looks on changes nothing of the city: not a step, not a soul.
    func testTheCityIsTheSameWithSomebodyLookingOn() {
        func live(_ pal: Pal?) -> [UInt64] { let b = Bench(), n = 80, box = BoxWorld(); let scene: [SceneChange] = [.terrain(origin: .zero, cell: 1, columns: n, heights: .init(repeating: 0, count: n * n), paint: .init(repeating: 7 << 24, count: n * n), water: .init(repeating: -9999, count: n * n))] + Land.wall(1, [10, 10], [12, 12, 5]) + Land.wall(2, [40, 40], [15, 9, 7]); _ = box
            b.driver.post(scene, whole: true); b.driver.settle(on: .init(low: .zero, high: [80, 80], streets: [[5, 5, 0]])); if let pal { b.driver.join(pal) }
            var t = Truth(); t.machines = [.init(id: 1, site: .busy, load: 1, residents: 90, atWork: 0, low: [10, 10, 0], high: [22, 22, 5]), .init(id: 2, site: .busy, load: 0.4, residents: 120, atWork: 60, low: [40, 40, 0], high: [55, 49, 7])]; t.rain = 0.4
            b.driver.tell(t); b.driver.show(); b.beat(120); b.driver.play(.outbreak(at: [30, 30, 0], count: 60)); b.beat(300); return b.hashes }
        let pal = Pal(), alone = live(nil), watched = live(pal); XCTAssertEqual(alone.count, 420); XCTAssertEqual(alone, watched); XCTAssertEqual(pal.steps, 420); XCTAssertGreaterThan(Set(alone).count, 400)
        print("CITY \(alone[100]) \(alone[250]) \(alone[419])") }

    func testAWorldOfItsOwnRunsPausesHurriesAndIsTakenAway() {
        let b = Bench(), pal = Pal(), number = CompanionNews.numbers.lowerBound; var born: BodyID?, dts: [Double] = []
        pal.told = { people, events, dt in var news = CompanionNews(); dts.append(dt); if born == nil { born = people.spawn(.orc, at: [20, 20, 0], look: 0); people.order(born!, .steer([1, 0])); news.scene = Land.wall(number, [30, 10], [2, 20, 3]); news.lights = []; news.plumes = [] }; return news }
        b.driver.post([.sky(Sky())], whole: true); b.driver.join(pal); b.driver.settle(on: .init(low: .zero, high: [80, 80], streets: [])); b.driver.post([Land.ground()]); b.driver.show(); b.beat(31)
        guard let w = b.world, let born else { return XCTFail("no world without machines") }; let one = w.being(born)!.place.x - 20; XCTAssertEqual(one, 1, accuracy: 0.25); XCTAssertTrue(b.solids.isSolid([31, 15, 1]), "what it builds is solid")
        pal.speed = 0; let stood = w.being(born)!.place.x; b.beat(30); XCTAssertEqual(w.being(born)!.place.x, stood); XCTAssertEqual(dts.last, 0); pal.speed = 5; b.beat(30); XCTAssertEqual(w.being(born)!.place.x - stood, 5, accuracy: 0.6)
        // The app starts its scene over: the companion's stays.
        func puts() -> Int { b.driver.drain().filter { if case .put(number, _) = $0 { true } else { false } }.count }; XCTAssertEqual(puts(), 1); b.driver.post([Land.ground()], whole: true); XCTAssertEqual(puts(), 1); b.beat(2); XCTAssertTrue(b.solids.isSolid([31, 15, 1]))
        b.driver.join(nil); XCTAssertTrue(b.driver.drain().contains { if case .remove(number) = $0 { true } else { false } }); b.beat(3); XCTAssertFalse(b.solids.isSolid([31, 15, 1])); XCTAssertNil(w.being(born)) }

    // MARK: Cost

    func testFiveThousandSouls() {
        let l = Land(capacity: 8000, threads: 2, walls: false), kinds: [BodyKind] = [.civilian, .orc, .elf, .dwarf, .wolf, .deer, .crow, .sheep]; var ids: [BodyID] = []
        for k in 0..<5000 { let x = 2 + Float(k % 100) * 0.46, y = 2 + Float(k / 100) * 1.5; let id = l.w.spawn(kinds[k % 8], at: [x, y, 0], look: 0)!; l.w.enlist(id, camp: UInt16(k % 4 + 1)); ids.append(id); l.w.order(id, .go([Float((k * 37) % 46 + 2), Float((k * 53) % 76 + 2), 0], run: k % 3 == 0)) }
        func cost(_ what: String) { var t: [Double] = []; for _ in 0..<150 { let a = ContinuousClock.now; l.run(1); let d = ContinuousClock.now - a; t.append(Double(d.components.attoseconds) * 1e-15) }; t.sort(); print("COST \(what): median \(t[75]) ms, worst \(t[149]) ms") }
        l.run(5); cost("5000 walking"); l.w.setWar(1, 2, true); l.w.setWar(3, 4, true); cost("5000 at war"); XCTAssertEqual(ids.filter { l.w.being($0) != nil }.count, 5000) }
}
