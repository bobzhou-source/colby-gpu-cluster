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
        // A shot event only knows the first 3.5 units. Rounds from a roof land later, so follow those.
        struct Bolt { var owner: Int32; var x, y, z, vx, vy, vz, born: Float }
        var aloft: [Bolt] = []
        func up() -> Int { (0..<w.store.rows).filter { c.flags[$0].contains(.alive) && w.sides.group($0, c.generation[$0]) != nil && RoofView.isUp(c.goal[$0]) }.count }
        for k in 0..<900 {
            let before = (0..<w.store.rows).map { c.health[$0] }
            step(w, box, SimInput(truth: t)); most = max(most, up())
            for case let .shot(a, _, hit) in w.events where a.z > 2.2 { fromAbove += 1; if hit { struck += 1 } }
            var taken = [Bool](repeating: false, count: w.life.roundCount); var next: [Bolt] = []
            for bolt in aloft {
                let n = (0..<w.life.roundCount).first { i in !taken[i] && w.life.rounds[i].owner == bolt.owner
                    && abs(w.life.rounds[i].vx - bolt.vx) < 0.02 && abs(w.life.rounds[i].vy - bolt.vy) < 0.02 && abs(w.life.rounds[i].vz - bolt.vz) < 0.02 }
                if let n {
                    taken[n] = true; let r = w.life.rounds[n]
                    next.append(Bolt(owner: r.owner, x: r.x, y: r.y, z: r.z, vx: r.vx, vy: r.vy, vz: r.vz, born: bolt.born))
                } else if bolt.born > 2.2 {
                    let a = SIMD3(bolt.x, bolt.y, bolt.z), b = a + SIMD3(bolt.vx, bolt.vy, bolt.vz) * Frame.dt
                    let ab = b - a, den = max(simd_length_squared(ab), 1e-4)
                    for i in 0..<w.store.rows where c.health[i] < before[i] {
                        let p = SIMD3(c.place[i].x, c.place[i].y, c.height[i] + 0.4), t = min(1, max(0, simd_dot(p - a, ab) / den))
                        if simd_distance(p, a + ab * t) < 0.55 { struck += 1; break }
                    }
                }
            }
            for n in 0..<w.life.roundCount where !taken[n] {
                let r = w.life.rounds[n], born = r.z - r.vz * Frame.dt
                if born > 2.2 { next.append(Bolt(owner: r.owner, x: r.x, y: r.y, z: r.z, vx: r.vx, vy: r.vy, vz: r.vz, born: born)) }
            }
            aloft = next
            let m = w.muster(); if k > 60, m.soldiers.shown != 240 || m.zombies.shown != 160 { wrong += 1 } }
        print("LOOKOUT \(w.sides.lookouts.count) places, \(most) soldiers on roofs, \(fromAbove) shots from there, \(struck) hits, \(w.life.tally)")
        XCTAssertGreaterThan(most, 5); XCTAssertGreaterThan(fromAbove, 20); XCTAssertGreaterThan(struck, 5); XCTAssertEqual(wrong, 0)
        XCTAssertLessThan(w.life.tally.friendly * 25, w.life.tally.hits, "a friend is hit too often")
        t.held = []; for _ in 0..<60 { step(w, box, SimInput(truth: t)) }
        XCTAssertEqual(up(), 0); XCTAssertEqual(w.muster().soldiers.shown, 240)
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
}
