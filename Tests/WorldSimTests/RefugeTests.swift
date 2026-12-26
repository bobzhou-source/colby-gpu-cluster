@testable import VoxelEngine
@testable import WorldSim
import XCTest
import simd

/// Roofs while there is a fight: people hide on them, soldiers fire from them.
final class RefugeTests: XCTestCase {
    private func world(_ box: BoxWorld, threads: Int = 1, seed: UInt64 = 52) -> CrowdWorld {
        CrowdWorld(solids: box, low: BoxWorld.low, high: BoxWorld.high, streets: [[40, 23, 0], [40, 230, 0]], seed: seed, capacity: 12_000, threads: threads) }
    private func town(_ box: BoxWorld, each: Int = 40) -> Truth { var t = Truth()
        t.machines = box.plots.enumerated().map { k, p in .init(id: UInt32(k), site: .busy, load: 0.5, residents: each, atWork: 5, low: p.low, high: p.high) }; return t }
    private func step(_ w: CrowdWorld, _ box: BoxWorld, _ input: SimInput) { w.step(input); for case let .edit(id, e) in w.events { box.apply(e, to: id) } }

    /// Some live on their own roof on a quiet day; in a fight more go up, also on other people's, and those come down again.
    func testPeopleNearAFightHideOnRoofsAndComeDownAfterwards() {
        let box = BoxWorld(), w = world(box), t = town(box), input = SimInput(truth: t), c = w.store.columns, calm = BoxWorld(), quiet = world(calm)
        for _ in 0..<60 { step(w, box, input); step(quiet, calm, input) }
        func up() -> [Int] { (0..<w.store.rows).filter { c.flags[$0].contains(.alive) && c.home[$0] != Store.none && RoofView.isUp(c.goal[$0]) } }
        func guests() -> Int { up().filter { RoofView.roof(c.goal[$0]) != Int(c.home[$0]) }.count }
        XCTAssertEqual(guests(), 0); let before = up().count, door = w.spots[w.staff[6].door].at; var most = 0, wrong = 0, crouched = 0, visiting = 0
        // Everyone who came up counts, also those the horde has caught up there since.
        struct Arrivals { var up: Set<Int> = [], count = 0
            mutating func look(_ w: CrowdWorld) { let c = w.store.columns, now = Set((0..<w.store.rows).filter { c.flags[$0].contains(.alive) && c.home[$0] != Store.none && RoofView.isUp(c.goal[$0]) }); count += now.subtracting(up).count; up = now } }
        var there = Arrivals(), same = Arrivals(); there.look(w); same.look(quiet); there.count = 0; same.count = 0
        for k in 0..<900 { step(w, box, k == 0 ? SimInput(truth: t, cues: [.outbreak(at: door, count: 60)]) : input); let now = up(); most = max(most, now.count)
            step(quiet, calm, input); there.look(w); same.look(quiet); visiting = max(visiting, guests())
            var places = Set<UInt32>(); for i in now where c.seat[i] <= Seat.last { if !places.insert(UInt32(c.goal[i]) << 16 | UInt32(c.seat[i])).inserted { wrong += 1 } }
            crouched = max(crouched, now.filter { c.posture[$0] == .seated }.count)
            if w.residency().contains(where: { $0.residents != 40 || $0.inside + $0.outside != 40 }) { wrong += 1 } }
        print("REFUGE \(before) up before, \(most) at most, \(there.count) came up, \(same.count) without the fight, \(visiting) on others' roofs, \(crouched) down low, \(w.life.tally)")
        XCTAssertGreaterThan(there.count, same.count + 10, "\(there.count) came up in the fight, \(same.count) without"); XCTAssertGreaterThan(visiting, 3); XCTAssertGreaterThan(crouched, 3); XCTAssertEqual(wrong, 0)
        step(w, box, SimInput(truth: t, cues: [.calm])); for _ in 0..<3600 { step(w, box, input) }
        XCTAssertEqual(guests(), 0, "still hiding two minutes after: \(up().filter { RoofView.roof(c.goal[$0]) != Int(c.home[$0]) }.prefix(4).map { "\(c.posture[$0]) flags \(c.flags[$0].rawValue) infection \(c.infection[$0]) seat \(c.seat[$0]) timer \(c.timer[$0]) act \(w.life.minds[$0].act) fear \(c.fear[$0]) height \(c.height[$0])" })"); XCTAssertEqual(w.residency().reduce(0) { $0 + $1.residents }, 1600)
    }

    /// One friendly hit in twenty-five at most, over the first ten seeds together, and no single fight above 6 %. One seed says little:
    /// friendly hits of all hits over 14 seeds, before the soldiers' posts were searched over several steps and after:
    /// 52: 20/656 13/644, 1: 26/566 7/597, 2: 8/690 22/610, 3: 24/653 15/665, 5: 14/673 9/623, 8: 17/752 36/761, 13: 19/703 20/685,
    /// 21: 16/743 36/806, 34: 21/694 34/758, 55: 16/633 24/711, 89: 26/799 30/753, 144: 22/626 17/596, 233: 22/709 13/698,
    /// 377: 16/502 20/553; together 2.8 % and 3.1 %.
    func testSoldiersFireDownFromRoofsAndComeDownWhenItIsOver() {
        var friendly = 0, hits = 0, shots = 0, above = 0
        for seed in 0..<10 as Range<UInt64> {
            let box = BoxWorld(), w = world(box, seed: seed); var t = town(box); let c = w.store.columns; step(w, box, SimInput(truth: t))
            t.held = [6, 12].map { .init(job: UInt64($0), machine: UInt32($0), gigabytes: 80, mine: false) }; t.waiting = [.init(job: 3, gigabytes: 240, mine: true)]
            var fromAbove = 0, wrong = 0, most = 0
            func up() -> Int { (0..<w.store.rows).filter { c.flags[$0].contains(.alive) && c.posture[$0] != .dead && w.sides.group($0, c.generation[$0]) != nil && RoofView.isUp(c.goal[$0]) }.count }
            for k in 0..<900 { step(w, box, SimInput(truth: t)); most = max(most, up())
                for case let .shot(a, _, _) in w.events where a.z > 2.2 { fromAbove += 1 }
                let m = w.muster(); if k > 60, m.soldiers.shown != 240 || m.zombies.shown != 160 { wrong += 1 } }
            print("LOOKOUT seed \(seed): \(w.sides.lookouts.count) places, \(most) soldiers on roofs, \(fromAbove) shots from there, \(w.life.tally.above) hits, \(w.life.tally)")
            XCTAssertGreaterThan(most, 5); XCTAssertEqual(wrong, 0)
            shots += fromAbove; above += w.life.tally.above; friendly += w.life.tally.friendly; hits += w.life.tally.hits
            XCTAssertLessThan(Double(w.life.tally.friendly), 0.06 * Double(w.life.tally.hits), "seed \(seed)")
            t.held = []; for _ in 0..<60 { step(w, box, SimInput(truth: t)) }
            XCTAssertEqual(up(), 0); XCTAssertEqual(w.muster().soldiers.shown, 240)
        }
        print("LOOKOUT friendly \(friendly) of \(hits) hits over ten seeds")
        // Not every fight has a roof with a view of it, so what comes from up there is counted together too.
        XCTAssertGreaterThan(shots, 200); XCTAssertGreaterThan(above, 50)
        XCTAssertLessThan(friendly * 25, hits, "a friend is hit too often")
    }

    /// A horde in the street under a low roof does not make the people up there run.
    func testAHordeInTheStreetDoesNotSendALowRoofRunning() {
        let box = BoxWorld(), w = world(box), t = town(box), c = w.store.columns, input = SimInput(truth: t)
        for _ in 0..<60 { step(w, box, input) }
        func on(_ k: Int) -> [Int] { (0..<w.store.rows).filter { c.flags[$0].contains(.alive) && RoofView.isUp(c.goal[$0]) && RoofView.roof(c.goal[$0]) == k } }
        let roofs = (0..<w.staff.count).filter { w.roofs.view.count[$0] > 0 && !on($0).isEmpty }
        let k = roofs.min { w.roofs.view.place(UInt16($0), 0)!.z < w.roofs.view.place(UInt16($1), 0)!.z }!
        let floor = w.roofs.view.place(UInt16(k), 0)!.z
        XCTAssertLessThan(floor, 3.2, "the lowest occupied roof is not the low one")
        step(w, box, SimInput(truth: t, cues: [.outbreak(at: w.spots[w.staff[k].door].at, count: 40)]))
        var running = 0, watched = 0
        for _ in 0..<180 {
            step(w, box, input)
            let close = (0..<w.store.rows).contains { c.flags[$0].contains(.alive) && w.traits[Int(c.kind[$0].rawValue)].infected && abs(c.height[$0] - floor) < Dread.onTheRoof }
            if close { break }
            watched += 1
            running += on(k).filter { c.posture[$0] == .running }.count
        }
        XCTAssertGreaterThan(watched, 30, "the horde was on the roof at once")
        XCTAssertEqual(running, 0, "\(running) steps of running from a horde still in the street")
    }

    /// Cornered on a roof, a resident runs along the edge or is caught. Nobody goes over it by choice.
    func testCorneredPeopleStayOnTheRoofUnlessPulled() {
        let box = BoxWorld(), w = world(box), t = town(box, each: 80), c = w.store.columns, input = SimInput(truth: t)
        for _ in 0..<60 { step(w, box, input) }
        let roofs = (0..<w.staff.count).filter { w.roofs.view.count[$0] > 4 }
        let k = roofs.max { w.roofs.view.count[$0] < w.roofs.view.count[$1] }!
        step(w, box, SimInput(truth: t, cues: [.outbreak(at: w.spots[w.staff[k].door].at, count: 80)]))
        var jumped = 0, cornered = 0, onRoof = 0, was = Set<Int>()
        for _ in 0..<900 {
            step(w, box, input); var here = 0
            for i in 0..<w.store.rows where c.flags[i].contains(.alive) && c.home[i] != Store.none && !w.traits[Int(c.kind[i].rawValue)].infected {
                if RoofView.isUp(c.goal[i]), RoofView.roof(c.goal[i]) == k {
                    was.insert(i); here += 1
                    if w.frame.ground.clearance(c.place[i], c.height[i]).d < 0.9, w.roofs.view.horde[k] > 0 { cornered += 1 }
                }
                // A jump clears the roof goal in the same step, so remember who was up there.
                // Nothing in this scene may throw a resident: no giant, and only a climber loses his hold.
                if was.contains(i), c.flags[i].contains(.airborne) { jumped += 1 }
            }
            onRoof = max(onRoof, here)
        }
        print("STAY \(onRoof) on the roof, \(cornered) cornered steps, \(jumped) went over")
        XCTAssertGreaterThan(onRoof, 4); XCTAssertGreaterThan(cornered, 20, "nobody was cornered at the edge"); XCTAssertEqual(jumped, 0)
    }

    func testTheSameRefugeOnAnyNumberOfThreads() {
        let boxes = (0..<3).map { _ in BoxWorld() }, worlds = zip(boxes, [1, 2, 4]).map { world($0, threads: $1) }; var t = town(boxes[0])
        t.held = [.init(job: 1, machine: 6, gigabytes: 80, mine: false)]; t.waiting = [.init(job: 3, gigabytes: 160, mine: true)]
        for k in 0..<450 { for (b, w) in zip(boxes, worlds) { step(w, b, SimInput(truth: t)) }; if k % 15 == 0 { XCTAssertEqual(Set(worlds.map(\.stateHash)).count, 1, "step \(k)") } }
    }

    /// A building may have a roof and no way in. Nobody is posted there, and whoever is there stays up when the others are called down.
    func testASoldierOnTheRoofOfABuildingWithoutADoor() throws {
        let box = BoxWorld(), w = world(box), t = town(box), c = w.store.columns; step(w, box, SimInput(truth: t))
        var doors: [SIMD3<Float>] = [], k = -1
        for h in 0..<40 where k < 0 { doors = [w.spots[w.staff[h].door].at]; w.sides.lookOut(w, doors); if let l = w.sides.lookouts.first(where: { Int($0.x) != h }) { k = Int(l.x) } }
        XCTAssertGreaterThanOrEqual(k, 0); w.staff[k].door = -1
        w.sides.lookOut(w, doors); XCTAssertFalse(w.sides.lookouts.contains { Int($0.x) == k })
        let p = try XCTUnwrap(w.roofs.view.place(UInt16(k), 0)), i = Int(try XCTUnwrap(w.dress(w.store.spawn(.rifle, at: p.at, height: p.z))).index)
        c.goal[i] = RoofView.goal(k); c.seat[i] = 0
        w.sides.comeDown(w); XCTAssertTrue(c.flags[i].contains(.alive)); XCTAssertEqual(c.height[i], p.z, accuracy: 0.01)
    }
}
