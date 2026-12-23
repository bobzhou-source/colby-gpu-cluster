@testable import VoxelEngine
@testable import WorldSim
import XCTest
import simd

/// Roofs while there is a fight: people hide on them, soldiers fire from them.
final class RefugeTests: XCTestCase {
    private func world(_ box: BoxWorld, threads: Int = 1) -> CrowdWorld {
        CrowdWorld(solids: box, low: BoxWorld.low, high: BoxWorld.high, streets: [[40, 23, 0], [40, 230, 0]], seed: 52, capacity: 12_000, threads: threads) }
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

    func testSoldiersFireDownFromRoofsAndComeDownWhenItIsOver() {
        let box = BoxWorld(), w = world(box); var t = town(box); let c = w.store.columns; step(w, box, SimInput(truth: t))
        t.held = [6, 12].map { .init(job: UInt64($0), machine: UInt32($0), gigabytes: 80, mine: false) }; t.waiting = [.init(job: 3, gigabytes: 240, mine: true)]
        var fromAbove = 0, struck = 0, wrong = 0, most = 0
        func up() -> Int { (0..<w.store.rows).filter { c.flags[$0].contains(.alive) && w.sides.group($0, c.generation[$0]) != nil && RoofView.isUp(c.goal[$0]) }.count }
        for k in 0..<900 { step(w, box, SimInput(truth: t)); most = max(most, up())
            for case let .shot(a, _, hit) in w.events where a.z > 2.2 { fromAbove += 1; if hit { struck += 1 } }
            let m = w.muster(); if k > 60, m.soldiers.shown != 240 || m.zombies.shown != 160 { wrong += 1 } }
        print("LOOKOUT \(w.sides.lookouts.count) places, \(most) soldiers on roofs, \(fromAbove) shots from there, \(struck) hits, \(w.life.tally)")
        XCTAssertGreaterThan(most, 5); XCTAssertGreaterThan(fromAbove, 20); XCTAssertGreaterThan(struck, 5); XCTAssertEqual(wrong, 0)
        XCTAssertLessThan(w.life.tally.friendly * 25, w.life.tally.hits, "a friend is hit too often")
        t.held = []; for _ in 0..<60 { step(w, box, SimInput(truth: t)) }
        XCTAssertEqual(up(), 0); XCTAssertEqual(w.muster().soldiers.shown, 240)
    }

    func testTheSameRefugeOnAnyNumberOfThreads() {
        let boxes = (0..<3).map { _ in BoxWorld() }, worlds = zip(boxes, [1, 2, 4]).map { world($0, threads: $1) }; var t = town(boxes[0])
        t.held = [.init(job: 1, machine: 6, gigabytes: 80, mine: false)]; t.waiting = [.init(job: 3, gigabytes: 160, mine: true)]
        for k in 0..<450 { for (b, w) in zip(boxes, worlds) { step(w, b, SimInput(truth: t)) }; if k % 15 == 0 { XCTAssertEqual(Set(worlds.map(\.stateHash)).count, 1, "step \(k)") } }
    }
}
