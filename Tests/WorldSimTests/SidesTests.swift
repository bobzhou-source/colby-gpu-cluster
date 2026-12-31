import XCTest
import simd
@testable import VoxelEngine
@testable import WorldSim

/// The two sides the scheduler puts on the field: as many as were measured, whatever the fight does to them.
final class SidesTests: XCTestCase {
    private func world(_ box: BoxWorld, threads: Int = 1, capacity: Int = 8000) -> CrowdWorld {
        CrowdWorld(solids: box, low: BoxWorld.low, high: BoxWorld.high, streets: [[40, 23, 0], [40, 230, 0]], seed: 41, capacity: capacity, threads: threads)
    }
    private func town(_ box: BoxWorld, _ people: Int = 1200) -> Truth { var t = Truth()
        t.machines = box.plots.enumerated().map { k, p in .init(id: UInt32(k), site: .busy, load: 0.5, residents: people / 40, atWork: 5, low: p.low, high: p.high) }; return t }
    private func residents(_ w: CrowdWorld) -> [Int] { let c = w.store.columns; var out = Array(repeating: 0, count: 40)
        for i in 0..<w.store.rows where c.flags[i].contains(.alive) && c.home[i] != Store.none { out[Int(c.home[i])] += 1 }; return out }
    private func infected(_ w: CrowdWorld) -> Int { let c = w.store.columns; return (0..<w.store.rows).filter { c.flags[$0].contains(.alive) && [.zombie, .runner].contains(c.kind[$0]) && c.posture[$0] != .dead }.count }
    /// Steps with the simulation's blows landing in the boxes, as in the app.
    private func run(_ w: CrowdWorld, _ box: BoxWorld, _ input: SimInput, _ n: Int, _ each: (Int) -> Void = { _ in }) {
        for k in 0..<n { w.step(input); for case let .edit(id, e) in w.events { box.apply(e, to: id) }; each(k) } }
    /// The doors of the machines a zombie can come out of, nearest to the camp first.
    private func open(_ w: CrowdWorld, _ box: BoxWorld, _ t: Truth) -> [UInt32] {
        w.step(SimInput(truth: t)); return w.staff.indices.filter { w.staff[$0].door >= 0 }.map { UInt32($0) } }

    /// Held jobs and nobody waiting: without soldiers nobody falls, and every one of them stands.
    func testWithoutSoldiersEveryZombieStands() {
        let box = BoxWorld(), w = world(box); var t = town(box); let doors = open(w, box, t)
        t.held = [.init(job: 1, machine: doors[0], gigabytes: 160, mine: false), .init(job: 2, machine: doors[1], gigabytes: 40, mine: true)]
        run(w, box, SimInput(truth: t), 60)
        XCTAssertEqual(w.muster().zombies, .init(gigabytes: 200, perBody: 1, shown: 200, lying: 0, coming: 0)); XCTAssertEqual(w.muster().soldiers.shown, 0)
        let other = BoxWorld(), v = world(other); var u = town(other); let gates = open(v, other, u)
        u.held = [.init(job: 1, machine: gates[2], gigabytes: 80, mine: false)]
        run(v, other, SimInput(truth: u), 300); XCTAssertEqual(infected(v), 80)
    }

    func testTheNumbersHoldThroughEveryKillAndEveryRise() {
        let box = BoxWorld(), w = world(box); var t = town(box); let doors = open(w, box, t), before = residents(w)
        t.held = [.init(job: 1, machine: doors[0], gigabytes: 160, mine: false), .init(job: 2, machine: doors[1], gigabytes: 40, mine: true)]
        t.waiting = [.init(job: 3, gigabytes: 120, mine: true)]
        let c = w.store.columns; var fallen: [UInt64: Int] = [:], lain: [Int] = [], short = 0, kills = 0, wrongPlace = 0
        run(w, box, SimInput(truth: t), 60)
        // With both sides there somebody may lie already; whoever lies counts.
        let early = w.muster(); XCTAssertEqual(early.zombies, .init(gigabytes: 200, perBody: 1, shown: 200, lying: early.zombies.lying, coming: 0))
        XCTAssertEqual(early.soldiers, .init(gigabytes: 120, perBody: 1, shown: 120, lying: early.soldiers.lying, coming: 0))
        run(w, box, SimInput(truth: t), 5400) { k in
            // Somebody falls every second, whether or not the fight has got going.
            if k % 30 == 0, k < 4500, let i = (0..<w.store.rows).first(where: { i in w.sides.group(i, c.generation[i]) != nil && c.flags[i].contains(.alive) && c.posture[i] != .dead && (i &* 7 &+ k / 30) % 5 == 0 }) { w.life.fell(w.frame, w, i, push: .zero); kills += 1 }
            let m = w.muster(); if m.zombies.shown != 200 || m.soldiers.shown != 120 || m.zombies.coming != 0 || m.soldiers.coming != 0 { short += 1 }
            var now: [UInt64: Int] = [:]
            for i in 0..<w.store.rows where c.flags[i].contains(.alive) && c.posture[i] == .dead && w.sides.group(i, c.generation[i]) != nil { let key = UInt64(i) << 32 | UInt64(c.generation[i]); now[key] = fallen[key] ?? k }
            for (key, since) in fallen where now[key] == nil { lain.append(k - since) }
            fallen = now
            if k % 100 == 0, residents(w) != before { wrongPlace += 1 }
        }
        XCTAssertEqual(short, 0, "steps on which a side was not what was measured"); XCTAssertGreaterThan(kills, 100); XCTAssertGreaterThan(lain.count, 100)
        XCTAssertGreaterThanOrEqual(lain.min() ?? 0, 449); XCTAssertLessThanOrEqual(lain.max() ?? 0, 905)
        XCTAssertEqual(wrongPlace, 0, "a resident went missing"); XCTAssertEqual(w.truth.machines.map(\.atWork), t.machines.map(\.atWork))
        print("SIDES: \(kills) felled by hand, \(lain.count) rose after \(Double(lain.min() ?? 0) / 30) to \(Double(lain.max() ?? 0) / 30) s, tally \(w.life.tally)")
    }

    func testWithoutHeldJobsTheSoldiersStayInCamp() throws {
        let box = BoxWorld(), w = world(box); var t = town(box); t.waiting = [.init(job: 3, gigabytes: 90, mine: false)]
        t.ended = [.init(job: 8, machine: 3, kind: .crash)]
        run(w, box, SimInput(truth: t), 1800)
        let c = w.store.columns, camp = try XCTUnwrap(w.sides.camp), rows = (0..<w.store.rows).filter { w.sides.group($0, c.generation[$0]) != nil && c.flags[$0].contains(.alive) }
        XCTAssertEqual(rows.count, 90); XCTAssertEqual(infected(w), 0, "a zombie nobody measured"); XCTAssertEqual(w.muster().zombies, .init())
        let far = rows.map { simd_distance(c.place[$0], [camp.x, camp.y]) }.max()!; XCTAssertLessThan(far, 25, "strayed from the camp")
    }

    /// While jobs are held the soldiers come up around the horde, in the open and on its side of the water, and the fight is on at once.
    func testSoldiersGatherAroundTheHeldMachinesAndFightAtOnce() {
        let box = BoxWorld(), w = world(box); var t = town(box); let doors = open(w, box, t), c = w.store.columns
        t.held = [.init(job: 1, machine: doors[6], gigabytes: 200, mine: false)]; t.waiting = [.init(job: 3, gigabytes: 160, mine: true)]
        let door = w.spots[w.staff[Int(doors[6])].door].at; var first = -1, busy = Set<Int>(), places: [Int: SIMD2<Float>] = [:]
        run(w, box, SimInput(truth: t), 600) { k in
            for i in 0..<w.store.rows where w.sides.group(i, c.generation[i]) != nil && Life.isArmed(c.kind[i]) {
                if places[i] == nil { places[i] = c.place[i] }
                if w.life.minds[i].cover != 0 || w.life.minds[i].magazine < Arm.of(c.kind[i]).magazine { busy.insert(i) } }
            if first < 0, w.events.contains(where: { if case .shot = $0 { true } else { false } }) { first = k }
        }
        XCTAssertEqual(w.muster().soldiers.shown, 160); XCTAssertEqual(w.muster().zombies.shown, 200)
        XCTAssertGreaterThanOrEqual(w.sides.posts.count, 3); XCTAssertLessThan(first, 240); XCTAssertGreaterThanOrEqual(first, 0); XCTAssertGreaterThanOrEqual(busy.count, 40)
        for p in w.sides.posts { XCTAssertGreaterThanOrEqual(simd_distance(p, door), 25); XCTAssertLessThanOrEqual(simd_distance(p, door), 40.5); XCTAssertNil(box.water(at: [p.x, p.y]))
            XCTAssertNil(box.trace(from: p + SIMD3(0, 0, 0.6), to: p + SIMD3(0, 0, 20)), "under a roof"); XCTAssertEqual(p.y < 125, door.y < 125, "across the water") }
        XCTAssertTrue(places.values.allSatisfy { p in w.sides.posts.contains { simd_distance(SIMD2($0.x, $0.y), p) < 13 } })
        print("POSTS \(w.sides.posts.count), first shot after \(Double(first) / 30) s, \(busy.count) of 160 fired or took cover within 20 s, \(w.life.tally)")
    }

    /// Jobs were held while nobody looked: the soldiers are there when the city is seen again. Seen going on, they walk.
    func testWhoeverLooksAgainFindsTheFight() {
        for away in [20.0, 0] {
            let box = BoxWorld(), w = world(box); var t = town(box); let doors = open(w, box, t), c = w.store.columns
            t.waiting = [.init(job: 3, gigabytes: 90, mine: true)]; run(w, box, SimInput(truth: t), 200)
            t.held = [.init(job: 1, machine: doors[6], gigabytes: 60, mine: false)]
            let door = w.spots[w.staff[Int(doors[6])].door].at; if away > 0 { w.wake(after: away, input: SimInput(truth: t)) }
            run(w, box, SimInput(truth: t), 60)
            let near = (0..<w.store.rows).filter { w.sides.group($0, c.generation[$0]) != nil && Life.isArmed(c.kind[$0]) && simd_distance(c.place[$0], [door.x, door.y]) < 50 }.count
            XCTAssertEqual(w.muster().soldiers.shown, 90); XCTAssertEqual(near, away > 0 ? 90 : 0)
        }
    }

    /// The hub fell silent: nothing is known, so nobody stands for anything. The people of the town stay.
    func testNothingMeasuredEmptiesBothSides() {
        let box = BoxWorld(), w = world(box); var t = town(box); let doors = open(w, box, t), before = residents(w), quiet = t
        t.held = [.init(job: 1, machine: doors[2], gigabytes: 80, mine: false)]; t.waiting = [.init(job: 3, gigabytes: 50, mine: true)]
        var short = 0; run(w, box, SimInput(truth: t), 60)
        run(w, box, SimInput(truth: t), 240) { _ in let m = w.muster()
            if m.zombies.shown != 80 || m.soldiers.shown != 50 || m.zombies.coming != 0 || m.soldiers.coming != 0 || self.infected(w) + m.zombies.lying != 80 { short += 1 } }
        XCTAssertEqual(short, 0, "steps on which a side was not what was measured")
        w.step(SimInput(truth: quiet)); XCTAssertEqual(infected(w), 0); XCTAssertEqual(w.muster().zombies.shown, 0); XCTAssertEqual(w.muster().soldiers.shown, 0)
        var risen = 0; run(w, box, SimInput(truth: quiet), 1800) { _ in risen = max(risen, self.infected(w)) }
        XCTAssertEqual(risen, 0, "one of them got up again"); XCTAssertEqual(residents(w), before); XCTAssertEqual(w.population, before.reduce(0, +), "bodies left lying for ever")
    }

    /// A job that works again takes its zombies away and no others.
    func testOnlyTheEndedJobsZombiesFallForGood() {
        let box = BoxWorld(), w = world(box); var t = town(box); let doors = open(w, box, t)
        t.held = [.init(job: 1, machine: doors[0], gigabytes: 60, mine: false), .init(job: 2, machine: doors[0], gigabytes: 30, mine: true)]
        run(w, box, SimInput(truth: t), 120); t.held.removeFirst(); w.step(SimInput(truth: t))
        XCTAssertEqual(infected(w), 30); XCTAssertEqual(w.claims().filter { $0.gigabytes > 0 }, [.init(job: 2, machine: Int(doors[0]), gigabytes: 30, perBody: 1, mine: true)])
        t.held[0].gigabytes = 45; run(w, box, SimInput(truth: t), 60); XCTAssertEqual(infected(w), 45)
    }

    func testAboveSixThousandOneBodyStandsForSeveralGigabytes() {
        let box = BoxWorld(), w = world(box, capacity: 16_000); var t = town(box, 40); let doors = open(w, box, t)
        t.held = [.init(job: 1, machine: doors[0], gigabytes: 7001, mine: false), .init(job: 2, machine: doors[1], gigabytes: 7002, mine: false)]
        w.step(SimInput(truth: t)); let m = w.muster().zombies
        XCTAssertEqual(m.gigabytes, 14_003); XCTAssertEqual(m.perBody, 3); XCTAssertEqual(m.shown + m.coming, 14_003 / 3)
        XCTAssertEqual(w.claims().map(\.gigabytes), [7001, 7002])
    }

    /// Each bad end is a bang once, a hole that is made whole again, and nobody's number changed.
    func testABadEndHappensOnceAndTheWallIsMended() {
        let box = BoxWorld(), w = world(box); var t = town(box, 200); let doors = open(w, box, t); var bangs = 0, holes = 0, mended = 0
        t.ended = [.init(job: 9, machine: doors[3], kind: .outOfMemory), .init(job: 10, machine: doors[4], kind: .timeout)]
        let people = w.population
        run(w, box, SimInput(truth: t), 2400) { _ in for e in w.events { switch e { case .strike: bangs += 1; case .edit(_, .restore): mended += 1; case .edit: holes += 1; default: break } } }
        XCTAssertEqual(bangs, 2); XCTAssertGreaterThan(holes, 0); XCTAssertGreaterThan(mended, 0); XCTAssertEqual(w.sides.openWounds, 0)
        XCTAssertEqual(w.population, people); XCTAssertEqual(infected(w), 0)
    }

    func testTheSameNumbersGiveTheSameFightOnAnyNumberOfThreads() {
        func play(_ threads: Int) -> [UInt64] {
            let box = BoxWorld(), w = world(box, threads: threads); var t = town(box), out: [UInt64] = []; let doors = open(w, box, t)
            t.held = [.init(job: 1, machine: doors[0], gigabytes: 300, mine: false)]; t.waiting = [.init(job: 3, gigabytes: 200, mine: true)]; t.ended = [.init(job: 9, machine: doors[3], kind: .crash)]
            run(w, box, SimInput(truth: t), 1500) { _ in out.append(w.stateHash) }
            t.held = []; run(w, box, SimInput(truth: t), 600) { _ in out.append(w.stateHash) }; return out
        }
        let one = play(1); XCTAssertTrue(one == play(2)); XCTAssertTrue(one == play(4)); XCTAssertTrue(one == play(1))
    }

    func testAWarmStepWithBothSidesAllocatesNothing() throws {
        // Several doors: what grows does so only in some fights.
        for (one, other) in [(0, 5), (2, 7), (6, 1), (11, 3)] {
            // The fixture reindexes the whole town after every hit. Use fewer buckets, not fewer hits.
            let box = BoxWorld(bucket: 2), w = world(box); var t = town(box); let doors = open(w, box, t)
            t.held = [.init(job: 1, machine: doors[one % doors.count], gigabytes: 300, mine: false), .init(job: 2, machine: doors[other % doors.count], gigabytes: 60, mine: true)]; t.waiting = [.init(job: 3, gigabytes: 200, mine: true)]
            let input = SimInput(truth: t); run(w, box, input, 1500)
            // Takes in the last hole, over some steps; the test's own town allocates when asked what changed.
            repeat { w.step(input) } while w.isTakingIn
            XCTAssertEqual(try Allocations.count { for _ in 0..<600 { w.step(input) } }, 0, "doors \(one) and \(other)")
        }
    }

    /// Through the driver, on bricks: the fight's hole is mended, the hole the app shows stays, and a click finds the job.
    func testTheDriverMendsOnlyTheFightsHolesAndKnowsWhoIsWho() throws {
        final class Log: @unchecked Sendable { var time = 0.0; weak var world: CrowdWorld? }; let log = Log(), box = BoxWorld(), solids = SolidWorld(bake: nil)
        let d = SimDriver(.init(now: { log.time }, calendar: { log.time }, show: { w, _, _ in log.world = w as? CrowdWorld }), solids: solids, automatic: false)
        func beat(_ n: Int) { for _ in 0..<n { log.time += SimDriver.dt; d.beat() } }
        d.post(BrickSolidsTests.city(box), whole: true); var t = town(box, 200); d.tell(t)
        d.settle(on: .init(low: BoxWorld.low, high: BoxWorld.high, streets: [[40, 23, 0], [40, 230, 0]], seed: 41)); d.show(); beat(5)
        let w = try XCTUnwrap(log.world), k = try XCTUnwrap(w.staff.indices.first { w.staff[$0].door >= 0 })
        t.held = [.init(job: 77, machine: UInt32(k), gigabytes: 25, mine: true)]; t.waiting = [.init(job: 78, gigabytes: 10, mine: false)]; d.tell(t); beat(30)
        let c = w.store.columns; var seen: [UInt64: Int] = [:]
        for i in 0..<w.store.rows { if let q = d.claim(row: i, generation: UInt8(truncatingIfNeeded: c.generation[i])) { seen[q.job, default: 0] += 1; XCTAssertEqual(q.mine, q.job == 77); XCTAssertEqual(q.machine, q.job == 77 ? k : nil) } }
        XCTAssertEqual(seen, [77: 25, 78: 10])
        let plot = box.plots[0], mine = SIMD3(plot.low.x + 4, plot.low.y + 0.2, 1.5), theirs = SIMD3(plot.high.x - 4, plot.low.y + 0.2, 1.5)
        XCTAssertTrue(solids.isSolid(mine)); XCTAssertTrue(solids.isSolid(theirs))
        d.post([.edit(0, .sphere(center: mine, radius: 0.6, char: true))]); beat(3); w.life.cut(0, .sphere(center: theirs, radius: 0.6, char: true)); beat(3)
        XCTAssertFalse(solids.isSolid(mine)); XCTAssertFalse(solids.isSolid(theirs)); beat(2400)
        XCTAssertFalse(solids.isSolid(mine), "the app's own damage was mended"); XCTAssertTrue(solids.isSolid(theirs), "the fight's hole stayed")
        XCTAssertEqual(d.muster?.zombies.shown, 25); XCTAssertEqual(d.muster?.soldiers.shown, 10)
    }
}
