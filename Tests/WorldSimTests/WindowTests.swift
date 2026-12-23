import XCTest
import simd
@testable import VoxelEngine
@testable import WorldSim

final class WindowTests: XCTestCase {
    /// Windows along the south front of every hall but where its doors are, as high above the street as the city's.
    private func panes(_ box: BoxWorld, sill: Float = 0.4) -> [Pane] { box.plots.enumerated().flatMap { k, p in
        stride(from: p.low.x + 2, to: p.high.x - 2, by: 2.2).compactMap { x -> Pane? in
            guard (0..<5).allSatisfy({ box.isSolid([x - 0.4 + Float($0) * 0.2, p.low.y + 0.2, 0.8]) }) else { return nil }
            return Pane(instance: InstanceID(k), at: [x, p.low.y, sill], out: [0, -1], wide: 0.6, tall: 0.9) } } }
    private func town(_ box: BoxWorld, _ people: Int, atWork: Int) -> Truth { var t = Truth()
        t.machines = box.plots.enumerated().map { k, p in .init(id: UInt32(k), site: .busy, load: 0.5, residents: people / 40, atWork: atWork, low: p.low, high: p.high) }; return t }
    private struct Scene { let box: BoxWorld, w: CrowdWorld; var t: Truth, glass: [Pane] = []
        func step(_ n: Int, _ cues: [Cue] = [], _ each: (Int) -> Void = { _ in }) { for k in 0..<n { w.step(SimInput(truth: t, cues: k == 0 ? cues : [])); for case let .edit(id, e) in w.events { box.apply(e, to: id) }; each(k) } } }
    /// A town whose two first machines have let their jobs out into the street.
    private func fight(threads: Int = 1, people: Int = 1200, atWork: Int = 18, gigabytes: Int = 160, glazed: Bool = true, sill: Float = 0.4) -> Scene {
        let box = BoxWorld(), w = CrowdWorld(solids: box, low: BoxWorld.low, high: BoxWorld.high, streets: [[40, 23, 0], [40, 230, 0]], seed: 41, capacity: 8000, threads: threads)
        var s = Scene(box: box, w: w, t: town(box, people, atWork: atWork)); s.step(1)
        let doors = w.staff.indices.filter { w.staff[$0].door >= 0 }
        s.glass = panes(box, sill: sill); if glazed { w.windows.open(WindowBook(s.glass, s.t.machines)) }
        s.t.held = [.init(job: 1, machine: UInt32(doors[0]), gigabytes: gigabytes, mine: false), .init(job: 2, machine: UInt32(doors[1]), gigabytes: gigabytes, mine: true)]
        return s
    }
    private func residents(_ w: CrowdWorld) -> [Int] { let c = w.store.columns; var out = Array(repeating: 0, count: 40)
        for i in 0..<w.store.rows where c.flags[i].contains(.alive) && c.home[i] != Store.none { out[Int(c.home[i])] += 1 }; return out }
    private func isWhole(_ s: Scene, _ p: Pane) -> Bool { s.box.isSolid(Site(pane: p, machine: 0).point(-0.2, 0, 0.3)) }

    /// Every ending happens in a long fight, everybody is still there afterwards, nobody is ever inside a wall, and all of it is mended.
    func testPeopleArePulledOutAndNobodyIsLost() {
        let s = fight(), w = s.w, c = w.store.columns; let want = Array(repeating: 30, count: 40)
        var most = 0, stuck = 0, lying = 0, wounded = Set<Int>(), out = Set<Int>()
        s.step(5400) { k in
            most = max(most, w.windows.broken)
            for i in 0..<w.store.rows where w.life.minds[i].act == .hauled && c.flags[i].contains(.alive) && c.posture[i] != .working {
                if s.box.isSolid([c.place[i].x, c.place[i].y, c.height[i] + 0.12]) { stuck += 1 }
                if c.home[i] != Store.none { out.insert(i); if c.posture[i] == .crawling { lying += 1 } } }
            for i in out where c.health[i] < 255 || c.infection[i] > 0 { wounded.insert(i) }
            if k % 30 == 0 { XCTAssertEqual(residents(w), want, "step \(k)") }
        }
        let t = w.windows.tally; print("windows: \(t), at most \(most) broken, \(out.count) at a window, \(wounded.count) of them hurt")
        XCTAssertGreaterThan(t.hauled, 0); XCTAssertGreaterThan(t.entered, 0); XCTAssertGreaterThan(t.boarded, 0); XCTAssertGreaterThan(t.saved, 0)
        XCTAssertGreaterThan(wounded.count, 0, "nobody pulled out was ever bitten"); XCTAssertGreaterThan(lying, 0)
        XCTAssertGreaterThan(most, 0); XCTAssertLessThanOrEqual(most, 40); XCTAssertEqual(stuck, 0)
        XCTAssertEqual(w.muster().zombies.shown, 320 / w.sides.hordeScale, "one that climbed in was lost")
        var after = s; after.t.held = []; after.step(9000)
        XCTAssertEqual(w.windows.used, 0); XCTAssertEqual(residents(w), want); XCTAssertTrue(s.glass.allSatisfy { isWhole(s, $0) }, "a window stayed broken")
        XCTAssertFalse((0..<w.store.rows).contains { c.flags[$0].contains(.alive) && w.life.minds[$0].act == .hauled })
    }

    /// Up at the first floor one climbs, and whoever is pulled out up there really falls: seen in the air, hurt on the ground, still one of the town.
    func testWhoeverIsPulledOutUpstairsFallsAndIsHurt() {
        let s = fight(sill: 2.1), w = s.w, c = w.store.columns; let want = Array(repeating: 30, count: 40); var hung = 0, stuck = 0, together = 0, flying = Set<Int>(), down: [(row: Int, step: Int)] = [], landed = 0, unhurt = 0, low: Float = 9
        s.step(5400) { k in
            for n in 0..<Windows.most { together = max(together, Int(w.windows.slots[n].fists)) }
            for n in 0..<Windows.most where w.windows.slots[n].stage == .falling { let i = Int(w.windows.slots[n].victim.index); if c.height[i] > 0.5 { flying.insert(i) } }
            for i in flying where c.height[i] < 0.4 && c.flags[i].isDisjoint(with: [.airborne, .limp]) { flying.remove(i); landed += 1; down.append((i, k)) }
            // The step after it hit the ground.
            for d in down where d.step == k - 1 && c.health[d.row] == 255 { unhurt += 1 }
            for i in 0..<w.store.rows where c.flags[i].contains(.alive) && c.height[i] > -500 && c.kind[i] != .limb {
                if w.life.minds[i].act == .hauled || w.life.isOnWall(w.frame, i) { if c.height[i] > 1 { hung += 1 }; if s.box.isSolid([c.place[i].x, c.place[i].y, c.height[i] + 0.12]) { stuck += 1 } } else if c.home[i] != Store.none { low = min(low, c.height[i] - BoxWorld.ground(c.place[i].x, c.place[i].y)) } }
            if k % 30 == 0 { XCTAssertEqual(residents(w), want, "step \(k)") }
        }
        let t = w.windows.tally; print("windows upstairs: \(t), \(landed) landed, \(together) together")
        XCTAssertEqual(together, 3, "one alone at every window")
        XCTAssertGreaterThan(t.climbed, 0); XCTAssertGreaterThan(t.fallen, 0); XCTAssertGreaterThan(t.entered, 0); XCTAssertGreaterThan(landed, 0); XCTAssertGreaterThan(hung, 0)
        XCTAssertEqual(unhurt, 0); XCTAssertEqual(stuck, 0); XCTAssertGreaterThan(low, -0.5)
        var after = s; after.t.held = []; after.step(9000)
        XCTAssertEqual(w.windows.used, 0); XCTAssertEqual(residents(w), want); XCTAssertTrue(s.glass.allSatisfy { isWhole(s, $0) })
        for i in 0..<w.store.rows where c.flags[i].contains(.alive) && c.posture[i] != .working && c.kind[i] != .limb && c.posture[i] != .dead { XCTAssertFalse(c.flags[i].contains(.limp), "row \(i) still hangs at \(c.height[i])") }
    }

    /// One wall for both: of those on the way up to a roof some turn aside to a window with people behind it, the others get to the roof,
    /// and nobody is lost, stuck in a wall, or left hanging.
    func testOnTheWayToTheRoofSomeGoForAWindow() {
        let all = [1, 4].map { threads -> Scene in
            let box = BoxWorld(), w = CrowdWorld(solids: box, low: BoxWorld.low, high: BoxWorld.high, streets: [[40, 23, 0], [40, 230, 0]], seed: 91, capacity: 24_000, threads: threads); var t = town(box, 16_000, atWork: 60); t.held = []
            var s = Scene(box: box, w: w, t: t); s.step(60)
            for sill: Float in [1.9, 3.5, 5.1] { for (k, p) in box.plots.enumerated() { for out: SIMD2<Float> in [[0, -1], [0, 1], [-1, 0], [1, 0]] {
                let across = out.x == 0, from = across ? p.low.x : p.low.y, to = across ? p.high.x : p.high.y
                for a in stride(from: from + 1.5, to: to - 1.5, by: 1.6) { let at = across ? SIMD3(a, out.y < 0 ? p.low.y : p.high.y, sill) : SIMD3(out.x < 0 ? p.low.x : p.high.x, a, sill)
                    let site = Site(pane: Pane(instance: InstanceID(k), at: at, out: out, wide: 0.6, tall: 0.9), machine: Int32(k))
                    if box.isSolid(site.point(-0.2, -0.3, 0.45)), box.isSolid(site.point(-0.2, 0.3, 0.45)), !box.isSolid(site.point(0.1, 0, 0.45)) { s.glass.append(site.pane) } } } } }
            w.windows.open(WindowBook(s.glass, t.machines)); let r = w.residency(), k = r.indices.filter { r[$0].roof > 60 }.min { w.roofs.view.place(UInt16($0), 0)!.z < w.roofs.view.place(UInt16($1), 0)!.z }!
            s.step(1, [.outbreak(at: w.spots[w.staff[k].door].at, count: 400)]); return s }
        let s = all[0], w = s.w, c = w.store.columns; var stuck = 0, wrong = 0, most = 0, arrived = 0
        for k in 0..<60 { s.step(50) { _ in most = max(most, w.life.onWalls)
                for i in 0..<w.store.rows where c.flags[i].contains(.alive) && c.posture[i] != .dead && w.life.isOnWall(w.frame, i) { if s.box.isSolid([c.place[i].x, c.place[i].y, c.height[i] + 0.35]) { stuck += 1 } }
                arrived = max(arrived, (0..<w.roofs.area.count).reduce(0) { $0 + Int(w.roofs.view.horde[$1]) })
                if w.residency().contains(where: { $0.residents != 400 || $0.inside + $0.outside != 400 }) { wrong += 1 } }
            if k < 24 { all[1].step(50); XCTAssertEqual(all[1].w.stateHash, w.stateHash, "step \(k * 50)") } }
        print("windows and roofs: \(w.windows.tally), \(s.glass.count) windows, \(most) on walls at once, \(arrived) on roofs at once")
        XCTAssertGreaterThan(w.windows.tally.turned, 0); XCTAssertGreaterThan(w.windows.tally.burst, 0); XCTAssertGreaterThan(arrived, 0, "nobody got to a roof any more")
        XCTAssertEqual(stuck, 0); XCTAssertEqual(wrong, 0); XCTAssertLessThanOrEqual(most, Life.mostOnWalls)
        s.step(1, [.calm]); s.step(120); XCTAssertEqual(w.windows.used, 0)
        XCTAssertFalse((0..<w.store.rows).contains { c.flags[$0].contains(.alive) && w.life.minds[$0].act == .climb && c.posture[$0] != .dead }, "somebody still hangs on a wall")
    }

    /// Without the infected, and where nobody is inside, glass stays whole.
    func testNothingBreaksInQuietTimesOrInEmptyHouses() {
        var calm = fight(); calm.t.held = []; var told = 0
        calm.step(600) { _ in for case .pane in calm.w.events { told += 1 } }
        let empty = fight(people: 0, atWork: 0); empty.step(1200, [.outbreak(at: [40, 23, 0], count: 200)]) { _ in for case .pane in empty.w.events { told += 1 } }
        XCTAssertGreaterThan(empty.w.life.tally.horde, 0); XCTAssertEqual(told, 0)
    }

    func testTheSameWindowsBreakOnAnyNumberOfThreads() {
        let all = [1, 2, 4].map { fight(threads: $0) }
        for _ in 0..<12 { for s in all { s.step(100) }; let h = all.map { $0.w.stateHash }; XCTAssertEqual(h[1], h[0]); XCTAssertEqual(h[2], h[0]) }
        XCTAssertGreaterThan(all[0].w.windows.tally.burst, 0)
    }

    /// Stopped in the middle of it, by the end of the theatre or a closed lid, nobody hangs in a window.
    func testStoppingHalfwayLeavesNobodyInAWindow() {
        for asleep in [false, true] {
            let s = fight(), w = s.w, c = w.store.columns; var n = 0
            func hauled() -> Bool { (0..<w.store.rows).contains { c.flags[$0].contains(.alive) && w.life.minds[$0].act == .hauled } }
            while n < 4000, !hauled() { s.step(1); n += 1 }
            XCTAssertTrue(hauled())
            if asleep { w.wake(after: 5, input: SimInput(truth: s.t)); XCTAssertFalse(hauled()) } else {
                var quiet = s, told = Set<Int>(); quiet.t.held = []; for k in 0..<Windows.most where w.windows.slots[k].told != .whole { told.insert(k) }
                quiet.step(60, [.calm]) { _ in for case let .pane(k, _, look) in w.events where look == .whole { told.remove(k) } }; XCTAssertEqual(told, [], "still drawn broken"); XCTAssertFalse(hauled()); XCTAssertEqual(w.windows.used, 0); XCTAssertTrue(s.glass.allSatisfy { isWhole(s, $0) }) }
            XCTAssertEqual(residents(w), Array(repeating: 30, count: 40)) }
    }

    /// Glass is found in the model itself, whichever way the house is turned; a glint, a door light and a pane inside a wall are not windows.
    func testWindowsAreReadFromTheModel() {
        func box(_ low: SIMD3<Float>, _ high: SIMD3<Float>, _ m: Material) -> Box { Box(low: low, high: high, color: 0x808080, material: m) }
        let house = [box([-60, -40, 0], [60, 40, 90], .stone), box([10, 40, 16], [32, 41, 46], .glass), box([10, 41, 30], [32, 42, 32], .wood), box([-40, 40, 40], [-20, 41, 46], .glass),
                     box([60, -10, 16], [61, 12, 46], .glass), box([-10, 0, 16], [12, 1, 46], .glass)]
        for (yaw, front, right): (UInt8, SIMD2<Float>, SIMD2<Float>) in [(0, [0, 1], [1, 0]), (4, [-1, 0], [0, 1]), (8, [0, -1], [-1, 0]), (12, [1, 0], [0, -1])] {
            let s = SolidWorld(); s.apply([.define("house", house), .put(5, Instance(model: "house", position: [20, 30, 0], yaw: yaw))])
            let found = s.glazing().panes(); XCTAssertEqual(found.count, 2)
            for (out, along) in [(front, Float(21)), (right, 1)] { guard let p = found.first(where: { $0.out == out }) else { XCTFail("none faces \(out)"); continue }
                XCTAssertEqual(p.instance, 5); XCTAssertEqual(p.wide, 22 / 36, accuracy: 1e-4); XCTAssertEqual(p.tall, 30 / 36, accuracy: 1e-4); XCTAssertEqual(p.at.z, 16 / 36, accuracy: 1e-4)
                // Glass is at the point, and nothing just beyond it.
                let e = SIMD3(out.x, out.y, 0); XCTAssertTrue(s.isSolid(p.at - e * 0.01 + [0, 0, 0.1])); XCTAssertFalse(s.isSolid(p.at + e * 0.04 + [0, 0, 0.1]))
                let q = SIMD2(p.at.x - 20, p.at.y - 30), side = out == front ? SIMD2(out.y, -out.x) : SIMD2(-out.y, out.x); XCTAssertEqual(simd_dot(q, side) * 36, along, accuracy: 0.01) } }
    }

    /// Through the driver, on bricks: what is drawn at a window is the last thing told about it, survives the app sending the whole city again,
    /// and is gone when the glass is whole.
    func testTheDriverDrawsWhatHappenedAtTheWindows() throws {
        final class Log: @unchecked Sendable { var time = 0.0; weak var world: CrowdWorld? }; let log = Log(), box = BoxWorld()
        var hooks = SimDriver.Hooks(now: { log.time }, calendar: { log.time }, show: { w, _, _ in log.world = w as? CrowdWorld }); hooks.dress = { p, look in ("\(look)", [Box(low: .zero, high: [1, 1, 1], color: 0, material: .wood)]) }
        let d = SimDriver(hooks, solids: SolidWorld(bake: nil), automatic: false), glass = panes(box); var drawn: [InstanceID: ModelID] = [:], seen = Set<ModelID>()
        func look() { for c in d.drain() { switch c { case let .put(id, i) where id >= SimDriver.panes: drawn[id] = i.model; seen.insert(i.model); case let .remove(id): drawn[id] = nil; default: break } } }
        func beat(_ n: Int) { for _ in 0..<n { log.time += SimDriver.dt; d.beat(); look() } }
        // The halls as they are, with glass let into their own models.
        let city = BrickSolidsTests.city(box).map { c -> SceneChange in
            guard case let .define(m, boxes) = c, let id = InstanceID(m.dropFirst()), id < 40 else { return c }; let o = box.boxes.filter { $0.instance == id }.reduce(SIMD3<Float>(repeating: 999)) { simd_min($0, $1.low) }
            return .define(m, boxes + glass.filter { $0.instance == id }.map { p in let a = ((p.at - o) * 36).rounded(.toNearestOrEven); return Box(low: a - [11, 1, 0], high: a + [11, 0, 32], color: 0x88AACC, material: .glass) }) }
        d.post(city, whole: true); var t = town(box, 1200, atWork: 18); d.tell(t)
        d.settle(on: .init(low: BoxWorld.low, high: BoxWorld.high, streets: [[40, 23, 0], [40, 230, 0]], seed: 41)); d.show(); beat(5)
        let w = try XCTUnwrap(log.world), doors = w.staff.indices.filter { w.staff[$0].door >= 0 }
        t.held = doors.prefix(2).map { .init(job: UInt64($0), machine: UInt32($0), gigabytes: 160, mine: false) }; d.tell(t); var n = 0
        while n < 6000, w.windows.tally.burst < 4 { beat(1); n += 1 }
        XCTAssertGreaterThanOrEqual(w.windows.tally.burst, 4); XCTAssertEqual(w.windows.book.sites.count, glass.count)
        func want() -> [InstanceID: ModelID] { Dictionary(uniqueKeysWithValues: (0..<Windows.most).filter { w.windows.slots[$0].told != .whole }.map { (SimDriver.panes + UInt64($0), "\(w.windows.slots[$0].told)") }) }
        XCTAssertEqual(drawn, want()); XCTAssertTrue(seen.isSuperset(of: ["cracked", "broken"]))
        // The source of the scene starts over: the renderer loses everything it had.
        drawn = [:]; d.post(city, whole: true); look(); XCTAssertEqual(drawn, want()); XCTAssertFalse(drawn.isEmpty)
        t.held = []; d.tell(t); beat(9000); XCTAssertEqual(drawn, [:]); XCTAssertEqual(w.windows.used, 0)
    }

    /// Steps of a fight at the windows ask for no memory.
    func testAStepAtTheWindowsTakesNoMemory() throws {
        let s = fight(); s.step(900); let w = s.w; var n = 0, input = SimInput(truth: s.t); input.cues = []
        XCTAssertGreaterThan(w.windows.used, 0); let f = w.frame
        n = try Allocations.count { for _ in 0..<30 { w.windows.step(f, w) } }
        XCTAssertEqual(n, 0)
    }

    /// What it costs: the same fight with windows and without.
    func testTheCostOfWindows() {
        for glazed in [false, true] {
            let s = fight(people: 2400, atWork: 30, gigabytes: 1000, glazed: glazed), w = s.w; s.step(900); var ms: [Double] = [], own = 0.0; let clock = ContinuousClock()
            func took(_ body: () -> Void) -> Double { let d = clock.measure(body); return Double(d.components.attoseconds) * 1e-15 }
            for _ in 0..<600 { ms.append(took { s.step(1) }) }
            let f = w.frame; own = took { for _ in 0..<50 { w.windows.step(f, w) } } / 50
            ms.sort(); print(String(format: "windows %@: step median %.3f ms, 95%% %.3f ms, of which windows %.4f ms; %d infected, %d in use", glazed ? "on" : "off", ms[300], ms[570], own, w.life.tally.horde, w.windows.used)) }
    }
}
