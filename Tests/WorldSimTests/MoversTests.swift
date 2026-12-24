import XCTest
import simd
import VoxelEngine
@testable import WorldSim

/// Cars, trucks and feet share the ground with everybody.
final class MoversTests: XCTestCase {
    private static let step: Float = 1 / 30
    private func car(_ id: InstanceID, _ at: SIMD3<Float>, _ way: SIMD2<Float> = [1, 0], _ kind: Mover.Kind = .car, still: Bool = false) -> Mover {
        Mover(id: id, kind: kind, at: at, heading: way, half: kind == .truck ? [2, 0.65] : [1.3, 0.55], tall: kind == .truck ? 1.3 : 0.83, isStill: still) }
    private func car(_ at: SIMD3<Float>) -> Mover { car(900, at) }
    private func town(threads: Int = 1, people: Int = 1200) -> (BoxWorld, CrowdWorld, Truth) {
        let box = BoxWorld(), w = CrowdWorld(solids: box, low: BoxWorld.low, high: BoxWorld.high, streets: [[40, 23, 0], [40, 230, 0]], seed: 41, capacity: 8000, threads: threads); var t = Truth()
        t.machines = box.plots.enumerated().map { k, p in .init(id: UInt32(k), site: .busy, load: 0.5, residents: people / 40, atWork: people / 80, low: p.low, high: p.high) }
        w.step(SimInput(truth: t)); return (box, w, t) }
    private func field(_ threads: Int = 1) -> CrowdWorld { CrowdWorld(solids: BoxWorld(open: true), low: BoxWorld.low, high: BoxWorld.high, streets: [[40, 23, 0]], seed: 7, capacity: 2000, threads: threads) }
    private func residents(_ w: CrowdWorld) -> Int { let c = w.store.columns; return (0..<w.store.rows).filter { c.flags[$0].contains(.alive) && c.home[$0] != Store.none }.count }
    /// People whose middle is inside a hull, other than those on top of it or being pulled out.
    private func inside(_ w: CrowdWorld) -> Int { let c = w.store.columns; var n = 0
        for i in 0..<w.store.rows where c.flags[i].contains(.alive) && c.flags[i].isDisjoint(with: [.limp, .airborne, .stray]) && c.posture[i] != .working {
            for k in 0..<w.movers.count { let b = w.movers.bodies[k]; guard b.isThere, b.meets(c.height[i]) else { continue }
                let o = simd_abs(b.local(c.place[i])) - b.half; if o.x < -0.01, o.y < -0.01 { n += 1 } } }
        return n }

    /// Ten minutes of an ordinary day with cars going up and down the streets and others standing at the curb.
    func testNobodyIsEverInsideACar() {
        let (_, w, t) = town(); var list = (0..<8).map { car(900 + UInt64($0), SIMD3(20, 23, 0)) } + (0..<4).map { car(950 + UInt64($0), SIMD3(15 + Float($0) * 40, 24.2, 0), still: true) }
        var found = 0, seen = 0
        for n in 0..<18_000 {
            if n % 3 == 0 { for k in 0..<8 { let s = Float(n) * Self.step * 2 + Float(k) * 25, x = s.truncatingRemainder(dividingBy: 180) + 10
                list[k] = k & 1 == 0 ? car(900 + UInt64(k), [x, 22.6, 0]) : car(900 + UInt64(k), [40, 8 + x * 0.45, 0], [0, 1]) }
                w.drive(list, over: 0.1) }
            w.step(SimInput(truth: t)); if n % 5 == 0 { found += inside(w); seen += 1 }
        }
        XCTAssertEqual(found, 0, "in \(seen) looks"); XCTAssertEqual(w.life.tally.fallen, 0); XCTAssertEqual(residents(w), 1200); XCTAssertEqual(w.movers.tally.ranOver, 0)
    }

    /// Somebody comes out of the door, or appears in the street, just as a truck passes there.
    func testNobodyStepsOutIntoATruck() {
        let (_, w, t) = town(), c = w.store.columns, doors = w.staff.indices.filter { w.staff[$0].door >= 0 && w.staff[$0].first >= 0 }.prefix(12)
        w.drive(doors.enumerated().map { n, k in car(900 + UInt64(n), w.spots[w.staff[k].door].at, [1, 0], .truck) }, over: 0); w.step(SimInput(truth: t))
        XCTAssertEqual(inside(w), 0); XCTAssertGreaterThan(doors.count, 5); var out = 0
        for k in doors { let at = w.spots[w.staff[k].door].at
            guard let i = (0..<w.store.rows).first(where: { Int(c.home[$0]) == k && c.flags[$0].contains(.alive) && c.posture[$0] == .working }) else { continue }
            out += 1; w.stepOut(i, at: [at.x, at.y], at.z) }
        XCTAssertGreaterThan(out, 5); XCTAssertEqual(inside(w), 0)
        let b = w.movers.bodies[0]; for _ in 0..<20 { XCTAssertNotNil(w.spawn(.civilian, near: b.at, spread: 0.5)) }
        XCTAssertEqual(inside(w), 0)
    }

    func testADriverIsToldOfWhoeverStandsInFront() {
        let w = field(), t = Truth(); w.spawn(.civilian, near: [44, 23, 0], spread: 0.1); w.drive([car([40, 23, 0]), car(901, [40, 60, 0])], over: 0.1)
        for _ in 0..<8 { w.step(SimInput(truth: t)) }
        XCTAssertEqual(w.road.stops.count, 1); XCTAssertEqual(w.road.stops.first?.x ?? 0, 44, accuracy: 1)
        XCTAssertTrue(w.road.cars.isEmpty)
    }

    /// People keep standing about in front of a car. It waits a few seconds, then they step aside and it gets through, over nobody.
    func testPeopleMakeWayForACarThatHasWaited() {
        let w = field(), t = Truth(); var x: Float = 36, most = 0, free = 0
        for n in 0..<900 { if n % 60 == 0 { w.spawn(.civilian, near: [44.5, 23, 0], spread: 1) }
            if n % 3 == 0 { if n < 60 || !w.movers.bodies[0].isBlocked { x = min(n < 60 ? 41 : 60, x + 0.25) }; w.drive([car([x, 23, 0])], over: 0.1) }
            w.step(SimInput(truth: t)); most = max(most, inside(w)); if x >= 60, free == 0 { free = n } }
        print("way made: at \(x), through after \(free) steps, waited \(w.movers.bodies[0].waited)")
        XCTAssertGreaterThan(x, 50); XCTAssertEqual(most, 0)
    }

    /// Somebody stands beside the nose of a truck and cannot get further away, as between it and a wall: 0.2 from its side, as seen on the live city. The driver waits, then creeps past.
    func testATruckThatHasWaitedCreepsPastSomebodyBesideIt() {
        let w = field(), t = Truth(), c = w.store.columns; var x: Float = 36, most = 0; w.spawn(.civilian, near: [44, 23.85, 0], spread: 0.05)
        let i = (0..<w.store.rows).first { c.flags[$0].contains(.alive) }!
        for n in 0..<900 { c.place[i] = [44, 23.85]; c.velocity[i] = .zero
            if n % 3 == 0 { if !w.movers.bodies[0].isBlocked { x = min(60, x + 0.25) }; w.drive([car(1, [x, 23, 0], [1, 0], .truck)], over: 0.1) }
            w.step(SimInput(truth: t)); most = max(most, inside(w)) }
        XCTAssertGreaterThan(x, 50); XCTAssertEqual(most, 0)
    }

    /// A car has been standing for a while, at a light, when people begin to pass in front and do not stop. They let it go as well.
    func testPeopleMakeWayForACarThatHadBeenStanding() {
        let w = field(), t = Truth(); var x: Float = 36, most = 0
        for n in 0..<2700 { if n >= 240, n % 60 == 0 { w.spawn(.civilian, near: [44.5, 23, 0], spread: 1) }
            if n % 3 == 0 { if n < 60 || n >= 300 && !w.movers.bodies[0].isBlocked { x = min(n < 60 ? 41 : 60, x + 0.25) }; w.drive([car([x, 23, 0])], over: 0.1) }
            w.step(SimInput(truth: t)); most = max(most, inside(w)) }
        XCTAssertGreaterThan(x, 50); XCTAssertEqual(most, 0)
    }

    func testARoundStopsAtATruckAndGoesThroughAWindow() {
        let w = field(), t = Truth(); w.spawn(.zombie, near: [44, 23, 0], spread: 0.05); w.drive([car(1, [42, 23, 0], [0, 1], .truck, still: true)], over: 0.1); w.step(SimInput(truth: t))
        func shoot(_ z: Float) { w.life.rounds[w.life.roundCount] = Round(x: 40, y: 23, z: z, vx: Arm.speed, vy: 0, vz: 0, owner: 1999, generation: 99, force: 1, life: 14, damage: 100, side: 0, fresh: 1); w.life.roundCount += 1 }
        w.life.tally.hits = 0; shoot(0.4); for _ in 0..<6 { w.step(SimInput(truth: t)) }
        XCTAssertEqual(w.life.roundCount, 0); XCTAssertEqual(w.life.tally.hits, 0); XCTAssertGreaterThan(w.movers.bodies[0].blows, 0)
        XCTAssertTrue(w.movers.view.hides([40, 23, 0.4], [44, 23, 0.4])); XCTAssertFalse(w.movers.view.hides([40, 27, 0.4], [44, 27, 0.4]))
        w.drive([car(1, [42, 23, 0], [0, 1], still: true)], over: 0.1); w.step(SimInput(truth: t))
        XCTAssertTrue(w.movers.view.hides([40, 23, 0.3], [44, 23, 0.3])); XCTAssertFalse(w.movers.view.hides([40, 23, 0.7], [44, 23, 0.7]))
    }

    func testAFootCrushesWhoeverIsUnderItAndThePawSparesTheCity() {
        for kind in [Mover.Kind.foot, .paw] {
            let w = field(), t = Truth(); func foot(_ still: Bool) -> Mover { Mover(id: 5, kind: kind, at: [60, 40, 0], heading: [1, 0], half: [1, 1], tall: 3, isStill: still) }
            for k in 0..<6 { w.spawn(k < 4 ? .zombie : .civilian, near: [60, 40, 0], spread: 0.6) }
            w.drive([foot(false)], over: 0.1); w.step(SimInput(truth: t)); XCTAssertEqual(w.movers.tally.crushed, 0)
            w.drive([foot(true)], over: 0.1); w.step(SimInput(truth: t))
            XCTAssertGreaterThanOrEqual(w.movers.tally.crushed, 3); if kind == .paw { XCTAssertLessThanOrEqual(w.movers.tally.crushed, 4) }
            for _ in 0..<60 { w.step(SimInput(truth: t)) }
            XCTAssertEqual(inside(w), 0)
        }
    }

    func testAFastCarRunsTheInfectedOver() {
        let w = field(), t = Truth(); w.spawn(.zombie, near: [44, 23, 0], spread: 0.1); w.spawn(.civilian, near: [48, 23, 0], spread: 0.1)
        for n in 0..<60 { if n % 3 == 0 { w.drive([car([40 + Float(n) * 0.2, 23, 0])], over: 0.1) }; w.step(SimInput(truth: t)) }
        XCTAssertEqual(w.movers.tally.ranOver, 1); XCTAssertEqual(w.life.tally.fallen, 1)
    }

    /// A car that is held up in the horde: its windows break, someone is pulled out, nobody is lost, and afterwards it is whole again.
    private func siege(_ threads: Int = 1) -> (CrowdWorld, ([Cue]) -> Void) {
        let (box, w, t) = town(threads: threads); var first = true
        w.drive([car([40, 23, 0])], over: 0.1)
        return (w, { more in w.step(SimInput(truth: t, cues: first ? [.outbreak(at: [44, 23, 0], count: 60), .outbreak(at: [36, 23, 0], count: 40)] : more)); first = false
            for case let .edit(id, e) in w.events { box.apply(e, to: id) } }) }
    func testTheHordeDragsPeopleOutOfACar() {
        let (w, step) = siege(), c = w.store.columns; var pulled = 0, rode = 0, up = 0, off = 0, worst = CarWear(), bad = 0
        for n in 0..<3600 { step([]); bad += n % 5 == 0 ? inside(w) : 0; if let k = w.road.cars[900] { if k.dents >= worst.dents { worst = k } }
            for i in 0..<w.store.rows where c.flags[i].contains(.alive) { if w.life.minds[i].act == .hauled { pulled += 1 }; if w.life.minds[i].act == .mount { rode += 1 } }
            for k in 0..<w.movers.count { let b = w.movers.bodies[k]; for r in [b.riders.0, b.riders.1] where r.row >= 0 && r.clock > 30 { let i = Int(r.row), l = simd_abs(b.local(c.place[i])); up += 1; if l.x > b.half.x || l.y > b.half.y || c.height[i] < b.at.z + 0.3 || w.life.minds[i].act != .mount { off += 1 } } }
            if n % 60 == 0 { XCTAssertEqual(residents(w), 1200, "step \(n)") } }
        print("car: \(w.movers.tally) \(w.windows.tally) \(worst), \(rode) steps on it, \(pulled) in the window")
        XCTAssertGreaterThan(w.windows.tally.hauled, 0); XCTAssertGreaterThan(pulled, 0); XCTAssertGreaterThan(rode, 0); XCTAssertGreaterThan(worst.dents, 0); XCTAssertEqual(bad, 0); XCTAssertEqual(off, 0, "of \(up) steps up there")
        XCTAssertTrue(worst.left == .broken || worst.right == .broken)
        step([.calm]); for _ in 0..<120 { step([]) }
        XCTAssertTrue(w.road.cars.isEmpty); XCTAssertEqual(residents(w), 1200); XCTAssertEqual(w.windows.used, 0)
        XCTAssertFalse((0..<w.store.rows).contains { c.flags[$0].contains(.alive) && (w.life.minds[$0].act == .mount || w.life.minds[$0].act == .hauled) })
    }
    func testTheSameCarBreaksOnAnyNumberOfThreads() {
        let all = [1, 2, 4].map { siege($0) }
        for _ in 0..<12 { for s in all { for _ in 0..<100 { s.1([]) } }; let h = all.map { $0.0.stateHash }; XCTAssertEqual(h[1], h[0]); XCTAssertEqual(h[2], h[0]) }
        XCTAssertGreaterThan(all[0].0.movers.tally.held, 0)
    }
    /// A car that disappears, or drives off, takes nobody with it and leaves nobody in the air.
    func testACarThatIsGoneLetsGo() {
        let (w, step) = siege(), c = w.store.columns; var n = 0
        while n < 3600, !(0..<w.store.rows).contains(where: { c.flags[$0].contains(.alive) && w.life.minds[$0].act == .hauled }) { step([]); n += 1 }
        XCTAssertLessThan(n, 3600); w.drive([], over: 0.1); for _ in 0..<60 { step([]) }
        XCTAssertEqual(w.windows.used, 0); XCTAssertEqual(residents(w), 1200)
        XCTAssertFalse((0..<w.store.rows).contains { c.flags[$0].contains(.alive) && (w.life.minds[$0].act == .mount || w.life.minds[$0].act == .hauled) })
    }

    func testWhoeverHidesInAParkedCarIsPulledOutOrComesOutAgain() {
        for danger in [true, false] { let (_, w, t) = town(people: 400), c = w.store.columns, at = SIMD3<Float>(42, 23, 0)
            func go(_ n: Int) { for _ in 0..<n { w.drive([car(900, at, still: true)], over: 0.1); w.step(.init(truth: t)) } }
            go(30); let all = w.population
            guard let i = (0..<w.store.rows).first(where: { c.flags[$0].contains(.alive) && c.posture[$0] != .working && c.home[$0] != Store.none }) else { return XCTFail("nobody is out") }
            // Next to the car, frightened out of their wits, with the horde coming.
            c.flags[i] = .alive; c.place[i] = [42, 23.8]; c.height[i] = 0
            var came = 0; for k in 0..<(danger ? 8 : 1) { if w.spawn(.zombie, near: danger ? [44.5, 22 + Float(k) * 0.3, 0] : [40, 200, 0], spread: 1) != nil { came += 1 } }
            for _ in 0..<60 where w.movers.tally.hid == 0 { c.place[i] = [42, 23.8]; c.fear[i] = 255; c.posture[i] = .running; go(1) }
            XCTAssertEqual(w.movers.tally.hid, 1); let guest = Int(w.movers.bodies[0].guest); XCTAssertGreaterThanOrEqual(guest, 0); guard guest >= 0 else { continue }
            XCTAssertEqual(c.posture[guest], .working)
            go(danger ? 1500 : 200)
            if danger { XCTAssertGreaterThan(w.windows.tally.hauled + w.windows.tally.saved, 0) } else { XCTAssertEqual(w.movers.bodies[0].guest, -1); XCTAssertNotEqual(c.posture[guest], .working) }
            XCTAssertEqual(w.population, all + came) }
    }

    func testRainWashesBloodAwayAndDarknessShortensSight() {
        let w = field(); var t = Truth(); let id = w.spawn(.civilian, near: [60, 40, 0], spread: 1)!, i = Int(id.index)
        w.step(.init(truth: t)); w.life.minds[i].generation = id.generation; w.life.minds[i].bleed(6); let far = w.frame.sight
        for _ in 0..<600 { w.step(.init(truth: t)) }; XCTAssertEqual(w.life.minds[i].marks >> 8 & 15, 6)
        (t.rain, t.snow, t.night) = (0.5, 0.5, 1); for _ in 0..<2400 { w.step(.init(truth: t)) }
        XCTAssertEqual(w.life.minds[i].marks >> 8 & 15, 0); XCTAssertLessThan(w.frame.sight, far * 0.7)
    }

    func testSoldiersFireAtTheKaijuButNotAtTheGolem() {
        for kind in [Mover.Kind.foot, .paw] { let w = field(); for k in 0..<4 { w.spawn(.rifle, near: [50, 38 + Float(k), 0], spread: 0.2) }
            for _ in 0..<240 { w.drive([Mover(id: 5, kind: kind, at: [60, 40, 0], heading: [1, 0], half: [1, 1], tall: 3, isStill: true)], over: 0.1); w.step(.init(truth: Truth())) }
            if kind == .foot { XCTAssertGreaterThan(w.life.tally.shots, 5) } else { XCTAssertEqual(w.life.tally.shots, 0) } }
    }

    func testABlastBreaksTheGlassAndLaterItIsWholeAgain() {
        let w = field(), t = Truth(), near = car(900, [60, 40, 0], still: true), far = car(901, [80, 40, 0], still: true); w.drive([near, far], over: 0); w.step(.init(truth: t))
        w.life.blast(w, at: [60, 41, 0], radius: 7, strength: 8); w.step(.init(truth: t)); w.step(.init(truth: t))
        XCTAssertEqual(Array(w.road.cars.keys), [900]); XCTAssertEqual(w.road.cars[900]?[0], .broken); XCTAssertEqual(w.road.cars[900]?.isFlat, false)
        for _ in 0..<(Int(Movers.mended) + 10) { w.step(.init(truth: t)) }; XCTAssertTrue(w.road.cars.isEmpty)
    }

    func testADriverHonksAtPeopleWhoStandInTheRoad() {
        let w = field(); var honked = false, waited = 0
        for k in 0..<6 { let id = w.spawn(.rifle, near: [63, 39 + Float(k) * 0.35, 0], spread: 0.1)!; w.store.columns.flags[Int(id.index)].insert(.holding) }
        for n in 0..<400 { w.drive([car(900, [min(60, 57 + Float(n) * 0.1), 40, 0])], over: 0.1); w.step(.init(truth: Truth())); if !w.road.honks.isEmpty, !honked { honked = true; waited = n } }
        XCTAssertTrue(honked); XCTAssertGreaterThan(waited, 90)
    }
}
