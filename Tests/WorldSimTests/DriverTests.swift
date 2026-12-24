import XCTest
import os
import simd
@testable import VoxelEngine
@testable import WorldSim

final class DriverTests: XCTestCase {
    /// A world that only counts, and takes as long as it is told to.
    private final class Dummy: Simulation {
        var steps = 0, woken: [Double] = [], cues = 0, takes = 0.0, blows: [SimEvent] = []
        var focus: (low: SIMD2<Float>, high: SIMD2<Float>)?, details: [BodyDetail] = [], events: [SimEvent] = [], stateHash: UInt64 = 0
        var told: ((SimInput) -> Void)?
        func step(_ input: SimInput) { steps += 1; cues += input.cues.count; told?(input); events = blows; blows = []; if takes > 0 { Thread.sleep(forTimeInterval: takes) } }
        func withCrowd<R>(_ body: (UnsafeBufferPointer<CrowdPose>) -> R) -> R { body(.init(start: nil, count: 0)) }
        func writeCrowd(into buffer: UnsafeMutableBufferPointer<CrowdBody>) -> Int { 0 }
        func wake(after seconds: Double, input: SimInput) { woken.append(seconds); step(input) }
    }
    private final class Bench: @unchecked Sendable { let world = Dummy(), solids = SolidWorld(); var time = 100.0, shown: [(time: Double, duration: Double)] = [], driver: SimDriver!, beat: (() -> Void)?
        init(automatic: Bool = false) { var h = SimDriver.Hooks(now: { [unowned self] in beat?(); return automatic ? ProcessInfo.processInfo.systemUptime : time }, calendar: { [unowned self] in time }, show: { [unowned self] _, t, d in shown.append((t, d)) })
            h.make = { [unowned self] _, _, _, _ in world }; driver = SimDriver(h, solids: solids, automatic: automatic)
            driver.post(Self.scene, whole: true); driver.settle(on: .init(low: .zero, high: SIMD2(8, 8), streets: [])) }
        static let scene: [SceneChange] = [.terrain(origin: .zero, cell: 1, columns: 8, heights: .init(repeating: 0, count: 64), paint: .init(repeating: 0, count: 64), water: .init(repeating: -9999, count: 64)),
            .define("block", [Box(low: .zero, high: SIMD3(72, 72, 72), color: 0, material: .stone)]), .put(1, Instance(model: "block", position: SIMD3(1, 1, 0))), .put(2, Instance(model: "block", position: SIMD3(5, 5, 0)))]
    }

    func testNothingStepsWhileNobodyLooks() {
        let b = Bench(); for _ in 0..<50 { b.time += 0.05; b.driver.beat() }; XCTAssertEqual(b.world.steps, 0)
        b.driver.play(.calm); b.driver.show(); b.driver.beat(); XCTAssertEqual(b.world.steps, 1); XCTAssertEqual(b.shown.last?.duration, 0, "the first picture is a cut")
        for _ in 0..<30 { b.time += SimDriver.dt; b.driver.beat() }; XCTAssertEqual(b.world.steps, 31); XCTAssertEqual(b.world.cues, 1, "a cue is played once")
        XCTAssertTrue(zip(b.shown, b.shown.dropFirst()).allSatisfy { abs($1.time - $0.time - SimDriver.dt) < 1e-6 && abs($1.duration - SimDriver.dt) < 1e-6 }, "even steps")
        b.driver.hide(); let n = b.world.steps; for _ in 0..<500 { b.time += 0.05; b.driver.beat() }; XCTAssertEqual(b.world.steps, n, "steps while hidden")
        b.driver.show(); b.driver.show(); b.driver.beat(); XCTAssertEqual(b.world.woken.count, 1); XCTAssertEqual(b.world.woken[0], 25, accuracy: 1e-6); XCTAssertEqual(b.shown.last?.duration, 0)
        b.time += SimDriver.dt; b.driver.beat(); XCTAssertEqual(b.world.woken.count, 1)
    }

    /// A beat that comes before the next step is due must not swallow what it was told.
    func testAnEarlyBeatKeepsACueForTheNextStep() {
        let b = Bench(); b.driver.show(); b.driver.beat(); b.driver.play(.calm); b.driver.beat(); XCTAssertEqual(b.world.steps, 1); XCTAssertEqual(b.world.cues, 0)
        b.time += SimDriver.dt; b.driver.beat(); XCTAssertEqual(b.world.steps, 2); XCTAssertEqual(b.world.cues, 1) }

    func testASlowMomentIsNotFollowedByARush() {
        let b = Bench(); b.driver.show(); b.driver.beat(); b.time += 3; b.driver.beat(); XCTAssertEqual(b.world.steps, 3)
        for _ in 0..<10 { b.time += SimDriver.dt; b.driver.beat() }; XCTAssertEqual(b.world.steps, 13); XCTAssertGreaterThan(b.driver.report().dropped, 80)
        XCTAssertTrue(zip(b.shown, b.shown.dropFirst()).allSatisfy { $1.time > $0.time })
    }

    /// The step that hears of a fight finds every brick around it cut: cutting them took 93 of the 94 ms of such a step.
    func testNewsOfAFightWaitsForTheBricksAroundIt() {
        for automatic in [false, true] {
            let b = Bench(automatic: automatic), near = [(low: SIMD2<Float>(1, 1), high: SIMD2<Float>(6, 6))], heard = OSAllocatedUnfairLock(initialState: (cues: [Int](), held: [Int]()))
            b.world.told = { [unowned b] input in let left = b.solids.uncut(near: near).count
                heard.withLock { if !input.cues.isEmpty { $0.cues.append(left) }; if !input.truth.held.isEmpty, $0.held.isEmpty { $0.held.append(left) } } }
            func wait(_ done: () -> Bool) { for _ in 0..<200 where !done() { if automatic { usleep(20_000) } else { b.time += SimDriver.dt; b.driver.beat() } } }
            // One quiet beat first; the bricks are given back when the world is made.
            b.driver.show(); wait { b.driver.report().steps > 0 }
            if !automatic { XCTAssertFalse(b.solids.uncut(near: near).isEmpty, "nothing to wait for: the test would prove nothing") }
            var t = Truth(); t.machines = [.init(id: 7, site: .busy, load: 1, residents: 9, atWork: 9, low: SIMD3(1, 1, 0), high: SIMD3(3, 3, 2))]; t.held = [.init(job: 1, machine: 7, gigabytes: 5, mine: true)]
            b.driver.tell(t); b.driver.play(.outbreak(at: SIMD3(2, 2, 0), count: 5)); wait { heard.withLock { !$0.cues.isEmpty && !$0.held.isEmpty } }
            b.driver.hide(); _ = b.driver.census // A step under way still uses the bench.
            heard.withLock { XCTAssertEqual($0.cues, [0], "each cue once, and nothing left to cut"); XCTAssertEqual($0.held, [0]) }
        }
    }

    func testReducedMotionStandsStill() {
        let b = Bench(); var t = Truth(); t.reduceMotion = true; b.driver.tell(t); b.driver.show(); for _ in 0..<60 { b.time += SimDriver.dt; b.driver.beat() }; XCTAssertEqual(b.world.steps, 1)
        t.night = 1; b.driver.tell(t); for _ in 0..<60 { b.time += SimDriver.dt; b.driver.beat() }; XCTAssertEqual(b.world.steps, 2); XCTAssertTrue(b.shown.allSatisfy { $0.duration == 0 })
    }

    /// The drawn world and the solid one read one list: the same blows, in the same order, each once.
    func testTheSimulationsBlowsReachBothWorldsInOrder() {
        let b = Bench(), hole = SIMD3<Float>(2, 2, 1); b.driver.show(); b.driver.beat(); XCTAssertEqual(b.driver.drain().count, 4); XCTAssertTrue(b.solids.isSolid(hole))
        b.world.blows = [.edit(1, .sphere(center: hole, radius: 0.5, char: true))]; b.time += SimDriver.dt; b.driver.beat()
        b.driver.post([.edit(1, .restore(fraction: 1)), .sky(Sky())]); b.time += SimDriver.dt; b.driver.beat()
        let drawn = b.driver.drain(); XCTAssertEqual(drawn.count, 3); if case .edit(1, .sphere) = drawn[0], case .edit(1, .restore) = drawn[1] {} else { XCTFail("\(drawn)") }
        XCTAssertTrue(b.solids.isSolid(hole), "blow, then repair")
        b.world.blows = [.edit(1, .sphere(center: hole, radius: 0.5, char: true))]; b.time += SimDriver.dt; b.driver.beat(); XCTAssertTrue(b.solids.isSolid(hole)); b.time += SimDriver.dt; b.driver.beat(); XCTAssertFalse(b.solids.isSolid(hole))
        XCTAssertEqual(b.driver.drain().count, 1); XCTAssertTrue(b.driver.drain().isEmpty)
    }

    /// Nothing comes down in a quiet city, however a sign seems to hang and whatever moves past it. A blow of the simulation's own still brings it down.
    func testOnlyTheSimulationsOwnBlowsBringAnythingDown() {
        final class Log: @unchecked Sendable { var time = 0.0; weak var world: CrowdWorld? }; let log = Log(), solids = SolidWorld(bake: nil)
        let d = SimDriver(.init(now: { log.time }, calendar: { log.time }, show: { w, _, _ in log.world = w as? CrowdWorld }), solids: solids, automatic: false)
        func b(_ x: Float, _ y: Float, _ z: Float, _ w: Float, _ dy: Float, _ h: Float) -> Box { Box(low: SIMD3(x, y, z), high: SIMD3(x + w, y + dy, z + h), color: 0, material: .wood) }
        let n = 40, city: [SceneChange] = [.terrain(origin: .zero, cell: 1, columns: n, heights: .init(repeating: 0, count: n * n), paint: .init(repeating: 7 << 24, count: n * n), water: .init(repeating: -9999, count: n * n)),
            .define("shop", [b(0, 0, 0, 108, 108, 108), b(0, 150, 54, 108, 36, 36)]), .define("cart", [b(0, 0, 0, 36, 36, 36)]), .put(1, Instance(model: "shop", position: SIMD3(18, 18, 0))), .put(2, Instance(model: "cart", position: SIMD3(19, 25, 0)))]
        d.post(city, whole: true); d.settle(on: .init(low: .zero, high: SIMD2(40, 40), streets: [[5, 5, 0]])); d.show()
        func run(_ steps: Int) -> Int { var edits = 0; for _ in 0..<steps { d.beat(); log.time += SimDriver.dt; edits += d.drain().filter { if case .edit = $0 { true } else { false } }.count }; return edits }
        _ = run(30); for k in 0..<8 { d.post([.move(2, to: SIMD3(19 + Float(k % 2), 23.5, 0), yaw: 0, duration: 0)]); XCTAssertEqual(run(40), 0, "a cart brought a sign down") }
        d.post([.edit(1, .sphere(center: SIMD3(18.2, 18.2, 2.8), radius: 0.4, char: true))]); XCTAssertEqual(run(90), 1, "damage the app shows brought something down")
        let blow = SceneChange.edit(1, .sphere(center: SIMD3(19.5, 22.6, 2), radius: 0.4, char: true)); solids.expect([blow]); d.post([blow]); XCTAssertGreaterThan(run(120), 1, "a sign that was shot loose stayed in the air")
    }

    /// The app forgets what it sent when the popover closes. What is gone since then must go from both worlds.
    func testAFreshStartLeavesNoGhosts() {
        let b = Bench(); b.driver.show(); b.driver.beat(); _ = b.driver.drain(); XCTAssertTrue(b.solids.isSolid(SIMD3(6, 6, 1)))
        b.driver.post(Bench.scene.dropLast(), whole: true); b.time += SimDriver.dt; b.driver.beat()
        XCTAssertFalse(b.solids.isSolid(SIMD3(6, 6, 1))); XCTAssertTrue(b.solids.isSolid(SIMD3(2, 2, 1))); XCTAssertEqual(b.driver.drain().filter { if case .remove(2) = $0 { true } else { false } }.count, 1)
    }

    /// The second opening of the same city reads its ground from disk, and a city changed meanwhile comes out as if surveyed afresh.
    func testTheGroundIsKeptForTheNextOpening() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ground-\(UUID().uuidString)"); defer { try? FileManager.default.removeItem(at: folder) }
        let box = BoxWorld(), city = BrickSolidsTests.city(box); var truth = Truth()
        truth.machines = box.plots.enumerated().map { k, p in .init(id: UInt32(k), site: .busy, load: 0.5, residents: 20, atWork: 5, low: p.low, high: p.high) }
        /// Hashes over four seconds, and whether the file served.
        func open(_ scene: [SceneChange], _ cache: URL?) -> (hashes: [UInt64], recalled: Bool) {
            final class Log: @unchecked Sendable { var time = 0.0, hashes: [UInt64] = [] }; let log = Log()
            var h = SimDriver.Hooks(now: { log.time }, calendar: { log.time }, show: { w, _, _ in log.hashes.append(w.stateHash) }); h.cache = cache
            let d = SimDriver(h, solids: SolidWorld(bake: nil), automatic: false); d.post(scene, whole: true); d.tell(truth)
            d.settle(on: .init(low: BoxWorld.low, high: BoxWorld.high, streets: [[40, 23, 0], [40, 230, 0]], seed: 41)); d.show()
            for _ in 0..<120 { d.beat(); log.time += SimDriver.dt }; d.save(); return (log.hashes, d.report().recalled) }
        let fresh = open(city, nil), first = open(city, folder), second = open(city, folder); XCTAssertFalse(first.recalled); XCTAssertTrue(second.recalled)
        XCTAssertTrue(fresh.hashes == first.hashes, "two fresh surveys differ"); XCTAssertTrue(fresh.hashes == second.hashes, "the kept ground is another ground")
        let changed = city + [.edit(BoxWorld.twoStoreyID, .sphere(center: [100, 25.2, 0.8], radius: 1.6, char: true)), .remove(12)], anew = open(changed, nil), again = open(changed, folder)
        XCTAssertTrue(again.recalled); XCTAssertTrue(again.hashes != fresh.hashes, "a change since the file was written was missed"); XCTAssertEqual(anew.hashes.count, again.hashes.count) // testAChangedCityFromTheFileIsTheFreshOne compares the ground.
        for f in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) { var d = try Data(contentsOf: f); d[d.count / 2] ^= 255; try d.write(to: f) }
        let torn = open(city, folder); XCTAssertFalse(torn.recalled); XCTAssertTrue(torn.hashes == fresh.hashes)
    }

    /// Another new model of another shape at every beat, whether it takes a step or not: what came before goes in all the same, and a fight begins.
    func testNewsWithoutEndHoldsNothingBack() {
        let b = Bench(automatic: true), solids = b.solids; var k: UInt64 = 0, before: Int?, first: Int?, played: Int?
        b.world.told = { [unowned b] input in let step = b.world.steps
            if before == nil { before = solids.count; b.driver.play(.fire(at: SIMD3(2, 2, 0))) }
            if first == nil, solids.count > before! { first = step }; if played == nil, !input.cues.isEmpty { played = step }
            if b.beat == nil { b.beat = { [unowned b] in k += 1; b.driver.post([.define("n\(k)", [Box(low: .zero, high: SIMD3(20, 20, 20 + Float(k)), color: 0, material: .stone)]), .put(100 + k, Instance(model: "n\(k)", position: SIMD3(1, 1, 3)))]) } } }
        b.driver.show(); usleep(2_000_000); b.driver.hide(); _ = b.driver.census
        print("driver: \(k) models, the first in at step \(first ?? -1), the fire at step \(played ?? -1)")
        XCTAssertGreaterThan(k, 5); XCTAssertNotNil(first, "no change ever arrived"); XCTAssertNotNil(played, "the fire never began")
    }

    /// A step that takes a tenth of a second must not hold up whoever draws.
    func testASlowStepNeverHoldsUpAFrame() {
        let b = Bench(automatic: true); b.world.takes = 0.1; b.driver.show(); let end = ProcessInfo.processInfo.systemUptime + 1.2; var worst = 0.0, frames = 0
        while ProcessInfo.processInfo.systemUptime < end { let t = ProcessInfo.processInfo.systemUptime; b.driver.post([.sky(Sky())]); _ = b.driver.drain(); b.driver.tell(Truth()); b.driver.look(at: nil); worst = max(worst, ProcessInfo.processInfo.systemUptime - t); frames += 1; usleep(2000) }
        b.driver.hide(); usleep(250_000); let n = b.world.steps; usleep(200_000)
        print("driver: \(n) slow steps, \(frames) frames, worst wait \(worst * 1000) ms"); XCTAssertGreaterThan(n, 4); XCTAssertEqual(b.world.steps, n); XCTAssertLessThan(worst, 0.05)
    }

    /// A host joins while its jobs change too: the new world stands on the new houses and never hears of the old list.
    func testANewGroundBeginsWithTheNewHousesAndTheNewList() {
        let log = OSAllocatedUnfairLock(initialState: (made: [Bool](), steps: 0, counts: [Int]())), solids = SolidWorld(), new = SIMD3<Float>(4, 2, 1)
        var h = SimDriver.Hooks(now: { ProcessInfo.processInfo.systemUptime }, show: { _, _, _ in })
        h.make = { s, _, _, _ in log.withLock { $0.made.append(s.isSolid(new)) }; let w = Dummy()
            w.told = { input in log.withLock { $0.steps += 1; if $0.made.count == 2 { $0.counts.append(input.truth.machines.count) } } }; return w }
        let d = SimDriver(h, solids: solids, automatic: true); func wait(_ done: () -> Bool) { for _ in 0..<400 where !done() { usleep(10_000) } }
        func truth(_ n: Int) -> Truth { var t = Truth(); t.machines = (0..<n).map { .init(id: UInt32($0), site: .busy, load: 1, residents: 9, atWork: 9, low: SIMD3(1, 1, 0), high: SIMD3(3, 3, 2)) }
            t.held = [.init(job: UInt64(n), machine: UInt32(n - 1), gigabytes: 5, mine: true)]; return t }
        d.post(Bench.scene, whole: true); d.tell(truth(1), on: .init(low: .zero, high: SIMD2(8, 8), streets: [])); d.show(); wait { log.withLock { $0.steps > 2 } }
        d.post([.define("other", [Box(low: .zero, high: SIMD3(72, 72, 72), color: 0, material: .wood)]), .put(3, Instance(model: "other", position: SIMD3(3, 1, 0)))])
        d.tell(truth(2), on: .init(low: .zero, high: SIMD2(8, 8), streets: [SIMD3(0, 0, 0)])); wait { log.withLock { $0.counts.count > 5 } }; d.hide()
        log.withLock { XCTAssertEqual($0.made, [false, true], "built on the old houses"); XCTAssertGreaterThan($0.counts.count, 5); XCTAssertEqual(Set($0.counts), [2], "the old list") }
    }
}
