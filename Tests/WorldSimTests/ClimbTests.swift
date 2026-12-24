@testable import VoxelEngine
@testable import WorldSim
import XCTest
import simd

/// The horde goes up the walls to people on a roof, falls off when it is hit, and catches whom it reaches.
final class ClimbTests: XCTestCase {
    private func world(_ box: BoxWorld, threads: Int = 1) -> CrowdWorld {
        CrowdWorld(solids: box, low: BoxWorld.low, high: BoxWorld.high, streets: [[40, 23, 0], [40, 230, 0]], seed: 91, capacity: 24_000, threads: threads) }
    /// Full streets, so that the roofs are full too.
    private func town(_ box: BoxWorld) -> Truth { var t = Truth()
        t.machines = box.plots.enumerated().map { k, p in .init(id: UInt32(k), site: .busy, load: 0.5, residents: 400, atWork: 60, low: p.low, high: p.high) }; return t }
    private func step(_ w: CrowdWorld, _ box: BoxWorld, _ input: SimInput) { w.step(input); for case let .edit(id, e) in w.events { box.apply(e, to: id) } }
    private func climbers(_ w: CrowdWorld) -> [Int] { let c = w.store.columns; return (0..<w.store.rows).filter { c.flags[$0].contains(.alive) && w.life.minds[$0].act == .climb && RoofView.isUp(c.goal[$0]) } }
    /// A machine with a roof full of people, and the outbreak at its door.
    private func siege(_ w: CrowdWorld, _ box: BoxWorld, _ t: Truth, _ count: Int) -> Int {
        for _ in 0..<60 { step(w, box, SimInput(truth: t)) }
        let r = w.residency(), k = r.indices.filter { r[$0].roof > 60 }.min { w.roofs.view.place(UInt16($0), 0)!.z < w.roofs.view.place(UInt16($1), 0)!.z }!
        step(w, box, SimInput(truth: t, cues: [.outbreak(at: w.spots[w.staff[k].door].at, count: count)])); return k
    }

    func testTheHordeClimbsHandOverHandAndReachesTheRoof() {
        let box = BoxWorld(), w = world(box), t = town(box), c = w.store.columns, input = SimInput(truth: t); _ = siege(w, box, t, 250)
        var last: [Int: (generation: UInt32, z: Float)] = [:], fastest: Float = 0, slowest: Float = 9, tallest: Float = 0, atOnce = 0, climbed = Set<Int>(), arrived = 0, wrong = 0, fast = 0, steady = 0, held = 0, loose = 0
        for _ in 0..<2700 { step(w, box, input); let now = climbers(w); climbed.formUnion(now); atOnce = max(atOnce, now.count); var next: [Int: (UInt32, Float)] = [:]
            for i in now { if let l = last[i], l.generation == c.generation[i] { let v = (c.height[i] - l.z) * 30; fastest = max(fastest, v); if v > 0.01 { slowest = min(slowest, v); if v > 1 { fast += 1 } else { steady += 1 } } }
                next[i] = (c.generation[i], c.height[i]); tallest = max(tallest, w.life.minds[i].post.x - w.life.minds[i].post.y)
                // Off the ground the wall is within arm's reach, not half a street away.
                if c.height[i] > w.life.minds[i].post.y + 0.7 { let at = SIMD3(c.place[i].x, c.place[i].y, c.height[i] + 0.45), into = w.frame.facing(i); held += 1
                    if box.trace(from: at, to: at + SIMD3(into.x, into.y, 0) * 0.3) == nil, c.height[i] + 0.45 < w.life.minds[i].post.x { loose += 1 } }
                if box.isSolid([c.place[i].x, c.place[i].y, c.height[i] + 0.35]) { wrong += 1 } }
            last = next; arrived = max(arrived, (0..<w.roofs.area.count).reduce(0) { $0 + Int(w.roofs.view.horde[$1]) })
            if w.residency().contains(where: { $0.residents != 400 || $0.inside + $0.outside != 400 }) { wrong += 1 } }
        print("CLIMB \(climbed.count) climbed, \(atOnce) at once, \(arrived) on roofs at once, \(slowest)...\(fastest) units/s, \(steady) steady and \(fast) quick steps, up to \(tallest) units, \(loose) of \(held) off the wall, \(w.life.tally)")
        XCTAssertGreaterThan(held, 1000); XCTAssertLessThan(loose * 20, held, "\(loose) of \(held) hang in front of the wall"); XCTAssertGreaterThan(climbed.count, 10); XCTAssertGreaterThan(atOnce, 15, "one after another"); XCTAssertGreaterThan(arrived, 0); XCTAssertEqual(wrong, 0); XCTAssertGreaterThan(w.life.tally.bites, 0)
        XCTAssertEqual(slowest, 0.9, accuracy: 0.05); XCTAssertLessThan(fastest, 1.7); XCTAssertLessThan(tallest, 14)
    }

    func testWhoIsHitOnTheWallFallsAndLandsOnTheGround() {
        let box = BoxWorld(), w = world(box), t = town(box), c = w.store.columns, input = SimInput(truth: t); _ = siege(w, box, t, 250); var struck: Set<BodyID> = [], killed: Set<BodyID> = []
        for _ in 0..<2700 where struck.count < 4 || killed.count < 4 { step(w, box, input)
            for i in climbers(w) where c.height[i] > w.life.minds[i].post.y + 1.5 { let id = w.store.id(i)
                if struck.count <= killed.count { struck.insert(id); w.life.hurt(w.frame, w, i, 10, push: .zero, .bullet); XCTAssertFalse(w.life.minds[i].act == .climb) }
                else { killed.insert(id); w.life.hurt(w.frame, w, i, 255, push: .zero, .bullet); XCTAssertEqual(c.posture[i], .dead) }; break } }
        XCTAssertEqual(struck.count, 4); XCTAssertEqual(killed.count, 4)
        for _ in 0..<150 { step(w, box, input) }
        for id in struck.union(killed) where w.store.contains(id) { let i = Int(id.index); guard w.life.minds[i].act != .climb else { continue }
            XCTAssertLessThan(c.height[i] - box.support([c.place[i].x, c.place[i].y, c.height[i] + 0.3]).z, 0.4, "hangs in the air") }
    }

    /// One of the residents who has turned is up on his own house while it is short of people at work, climbing a step in its roof.
    func testNobodyWhoHasTurnedIsCalledToWork() throws {
        let box = BoxWorld(), w = world(box), c = w.store.columns; var t = town(box); let k = siege(w, box, t, 250); var found: Int?
        for _ in 0..<2700 where found == nil { step(w, box, SimInput(truth: t)); found = (0..<w.store.rows).first { c.flags[$0].contains(.alive) && c.kind[$0] == .zombie && c.posture[$0] != .dead && c.goal[$0] == RoofView.goal(k) && w.life.minds[$0].act == .none && w.isOnRoof($0) } }
        let i = try XCTUnwrap(found, "nobody came up"), id = w.store.id(i)
        c.home[i] = UInt16(k); t.machines[k].atWork = 400
        w.life.minds[i].act = .climb; w.life.minds[i].clock = 0; w.life.minds[i].target = -1; w.life.minds[i].post = [c.height[i] + 0.4, c.height[i]]; c.flags[i].insert(.limp)
        for _ in 0..<30 { step(w, box, SimInput(truth: t)); guard w.store.contains(id) else { break }
            XCTAssertNotEqual(c.posture[i], .working); if c.posture[i] == .working { return } }
    }

    /// The city was out of sight for a few seconds while the horde hung on the walls, one of the residents among them.
    func testNobodyHangsOnTheWallAfterTimeIsSkipped() {
        let box = BoxWorld(), w = world(box), t = town(box), c = w.store.columns, input = SimInput(truth: t), k = siege(w, box, t, 250); var up: [Int] = []
        for _ in 0..<2700 where up.count < 4 { step(w, box, input); up = climbers(w).filter { c.height[$0] > w.life.minds[$0].post.y + 1.5 } }
        XCTAssertGreaterThanOrEqual(up.count, 4); guard let first = up.first else { return }; c.home[first] = UInt16(k)
        let ids = up.map { w.store.id($0) }; w.wake(after: 5, input: input)
        for id in ids where w.store.contains(id) { let i = Int(id.index); XCTAssertNotEqual(c.posture[i], .working)
            XCTAssertLessThan(c.height[i] - box.support([c.place[i].x, c.place[i].y, c.height[i] + 0.3]).z, 0.4, "hangs in the air") }
        for _ in 0..<90 { step(w, box, input) }
    }

    func testTheSameClimbOnAnyNumberOfThreads() {
        let boxes = (0..<3).map { _ in BoxWorld() }, worlds = zip(boxes, [1, 2, 4]).map { world($0, threads: $1) }, t = town(boxes[0]); var seen = 0
        for (b, w) in zip(boxes, worlds) { _ = siege(w, b, t, 150) }
        for k in 0..<900 { for (b, w) in zip(boxes, worlds) { step(w, b, SimInput(truth: t)) }; seen = max(seen, climbers(worlds[0]).count)
            if k % 30 == 0 { XCTAssertEqual(Set(worlds.map(\.stateHash)).count, 1, "step \(k)") } }
        XCTAssertGreaterThan(seen, 0)
    }

    /// The machine under siege leaves the list, together with whoever is on its roof, and comes back later.
    func testAMachineThatIsGoneTakesItsPeopleFromTheRoof() {
        let box = BoxWorld(), w = world(box), t = town(box), c = w.store.columns; for _ in 0..<60 { step(w, box, SimInput(truth: t)) }
        let r = w.residency(), k = r.indices.last { r[$0].roof > 60 }!, door = w.spots[w.staff[k].door].at; var fewer = t; fewer.machines.removeLast(40 - k)
        step(w, box, SimInput(truth: fewer, cues: [.outbreak(at: door, count: 100)])); for _ in 0..<60 { step(w, box, SimInput(truth: fewer)) }
        XCTAssertFalse((0..<w.store.rows).contains { c.flags[$0].contains(.alive) && c.home[$0] != Store.none && Int(c.home[$0]) >= k }, "people of a machine that is gone")
        XCTAssertTrue(w.residency().allSatisfy { $0.residents == 400 }); step(w, box, SimInput(truth: t))
        XCTAssertEqual(w.residency().count, 40); XCTAssertTrue(w.residency().allSatisfy { $0.residents == 400 })
    }

    /// Over a low wall one climbs with no roof and no window in mind. A round takes him off it all the same.
    func testWhoIsHitOnALowWallFallsToo() {
        let a = Arena(), z = a.put(.zombie, 60, 50); a.step()
        a.life.minds[z].act = .climb; a.life.minds[z].target = -1; a.life.minds[z].post = [0.9, 0]; a.c.flags[z].insert(.limp); a.c.height[z] = 0.6
        a.life.hurt(a.w.frame, a.w, z, 34, push: [0.1, 0], .bullet); XCTAssertFalse(a.c.flags[z].contains(.limp))
        // He tumbles, lies a while and is up again.
        var up: Int?; for n in 1...600 where up == nil { a.step(); if a.c.flags[z].isDisjoint(with: [.limp, .airborne]), a.c.posture[z] != .rising { up = n } }
        XCTAssertNotNil(up, "froze: \(a.life.minds[z].act), \(a.c.posture[z])"); print("climb: on his feet after \(up ?? -1) steps"); XCTAssertLessThan(a.c.height[z], 0.1); XCTAssertNotEqual(a.c.posture[z], .dead)
        XCTAssertNotEqual(a.life.minds[z].act, .climb)
    }
}
