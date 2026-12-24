@testable import VoxelEngine
@testable import WorldSim
import XCTest
import simd

/// What the app shows coming down, burning or hovering reaches the people beneath it, on a day without any outbreak.
final class PerilTests: XCTestCase {
    private let box = BoxWorld()
    private lazy var w = CrowdWorld(solids: box, low: BoxWorld.low, high: BoxWorld.high, streets: [[40, 23, 0], [40, 230, 0]], seed: 91, capacity: 24_000, threads: 1)
    private lazy var input: SimInput = { var t = Truth()
        t.machines = box.plots.enumerated().map { k, p in .init(id: UInt32(k), site: .busy, load: 0.5, residents: 200, atWork: 60, low: p.low, high: p.high) }; return SimInput(truth: t) }()
    private var c: Columns { w.store.columns }
    private var living: [Int] { (0..<w.store.rows).filter { c.flags[$0].contains(.alive) } }
    private func run(_ steps: Int, _ told: [Peril] = [], each: () -> Void = {}) {
        for s in 0..<steps { if s % 2 == 0 { w.warn(told) }; w.step(input); for case let .edit(id, e) in w.events { box.apply(e, to: id) }; each() } }
    private func far(_ i: Int, _ p: SIMD3<Float>) -> Float { simd_distance(c.place[i], SIMD2(p.x, p.y)) }
    /// People out in the open within `r` of `p`, free to go where they like.
    private func about(_ p: SIMD3<Float>, _ r: Float) -> [BodyID] {
        living.filter { far($0, p) < r && c.posture[$0] != .working && c.posture[$0] != .dead && !RoofView.isUp(c.goal[$0]) && abs(c.height[$0] - p.z) < 1.5 }.map { w.store.id($0) } }
    /// Where most people stand about on the ground.
    private func crowded() -> SIMD3<Float> { run(300)
        let all = living.filter { c.posture[$0] != .working && !RoofView.isUp(c.goal[$0]) }
        let best = all.max { a, b in w.frame.density.around(c.place[a], without: .zero).value.x < w.frame.density.around(c.place[b], without: .zero).value.x }!
        return SIMD3(c.place[best].x, c.place[best].y, c.height[best]) }
    private func meteor(_ p: SIMD3<Float>, landed: Bool, core: Float = 0, id: UInt64 = 5) -> Peril { .init(id: id, kind: .meteor(landed: landed), at: p, reach: 6, clear: 14.4, core: core) }
    private func whole(file: StaticString = #filePath, line: UInt = #line) { let r = w.residency()
        XCTAssertTrue(r.allSatisfy { $0.residents == 200 && $0.inside + $0.outside == 200 }, "somebody is lost", file: file, line: line) }
    /// In the air, or already tumbling in it.
    private func isFlung(_ i: Int) -> Bool { c.posture[i] != .dead && c.posture[i] != .working && !c.flags[i].isDisjoint(with: [.airborne, .limp]) }
    private var dead: [Int] { living.filter { c.posture[$0] == .dead } }

    func testPeopleRunWhileItFallsAndItKillsWhereItLands() {
        let p = crowded(), near = about(p, 12).filter { far(Int($0.index), p) > 2 }, before = near.map { far(Int($0.index), p) }
        XCTAssertGreaterThan(near.count, 12); run(66, [meteor(p, landed: false)]) { self.whole() }
        let gained = zip(near, before).filter { a, _ in w.store.contains(a) }.map { far(Int($0.index), p) - $1 }
        print("PERIL falling: \(near.count) near, gained \(gained.reduce(0, +) / Float(gained.count))"); XCTAssertGreaterThan(gained.reduce(0, +) / Float(gained.count), 1.5, "they stay under it")
        XCTAssertTrue(dead.isEmpty, "killed before it landed")
        let ring = about(p, 10), under = about(p, 2.5), indoors = living.filter { c.posture[$0] == .working && far($0, p) < 6 }.map { w.store.id($0) }; var flew = Set<BodyID>(), killed = Set<BodyID>()
        run(1, [meteor(p, landed: true)]) { killed.formUnion(self.dead.map { self.w.store.id($0) }); for i in self.living where self.isFlung(i) { flew.insert(self.w.store.id(i)) } }
        let died = dead.count; print("PERIL landed: \(under.count) under it, \(ring.count) around, \(died) dead, \(flew.count) thrown")
        XCTAssertGreaterThan(died + flew.count, 0); XCTAssertTrue(under.allSatisfy { self.c.posture[Int($0.index)] == .dead }, "alive under it")
        XCTAssertTrue(indoors.allSatisfy { self.c.posture[Int($0.index)] == .working }); whole()
        // It lies there for a while, and that is all it does.
        run(300, [meteor(p, landed: true)]) { self.whole() }; XCTAssertLessThanOrEqual(dead.count, died, "it struck again")
        run(2700) { self.whole() }
        XCTAssertTrue(dead.isEmpty, "somebody never rose"); XCTAssertEqual(w.life.tally.horde, 0); XCTAssertEqual(w.life.tally.turned, 0)
        // Who died rises unhurt. Who was only wounded keeps the wound, as after any other blow, but is up and about.
        XCTAssertFalse(killed.isEmpty)
        let torn = living.filter { !Life.isPerson(c.kind[$0]) || Life.isArmed(c.kind[$0]) || c.infection[$0] != 0 || killed.contains(w.store.id($0)) && (c.health[$0] != 255 || w.life.minds[$0].marks & (Mind.shown | Mind.lame) != 0) || c.posture[$0] != .working && c.flags[$0].contains(.limp) }
        XCTAssertTrue(torn.isEmpty, "not whole again: \(torn.prefix(4).map { "\(c.kind[$0]) \(c.posture[$0]) health \(c.health[$0]) marks \(w.life.minds[$0].marks) sick \(c.infection[$0]) flags \(c.flags[$0].rawValue)" })")
    }

    /// Nobody has the time to run: those beneath die, those beyond are thrown.
    func testAnImpactInTheMiddleOfACrowd() { let p = crowded(), under = about(p, 2.5), ring = about(p, 10); XCTAssertGreaterThan(under.count, 0); var flew = Set<BodyID>()
        run(2, [meteor(p, landed: false)]); run(2, [meteor(p, landed: true)]) { for i in self.living where self.isFlung(i) { flew.insert(self.w.store.id(i)) } }
        print("PERIL crowd: \(under.count) under it, \(ring.count) around, \(dead.count) dead, \(flew.count) thrown")
        XCTAssertGreaterThanOrEqual(dead.count, under.count); XCTAssertGreaterThan(flew.count, 0); whole() }

    /// A roof ends somewhere: whoever can go no farther stands there instead of running on the spot, and nobody goes over.
    func testOnARoofPeopleRunToItsFarSideAndStandThere() { for k in input.truth.machines.indices { input.truth.machines[k].residents = 480 }; run(400)
        let up = living.filter { RoofView.isUp(c.goal[$0]) && c.posture[$0] != .working }, heights = up.map { c.height[$0] }; XCTAssertGreaterThan(up.count, 200)
        let p = up.reduce(SIMD2<Float>.zero) { $0 + c.place[$1] } / Float(up.count), m = Peril(id: 5, kind: .meteor(landed: false), at: [p.x, p.y, 0], reach: 6, clear: 60); var ran = Set<Int>()
        run(240, [m]) { for i in up where self.c.posture[i] == .running { ran.insert(i) } }; XCTAssertGreaterThan(ran.count, 20)
        var spot = [Int: Int](); for _ in 0..<30 { run(1, [m]); for i in up where c.posture[i] == .running && simd_length(c.velocity[i]) < 0.1 { spot[i, default: 0] += 1 } }
        let stuck = spot.values.count { $0 > 20 }; print("PERIL roofs: \(up.count) up, \(ran.count) ran, \(stuck) run on the spot"); XCTAssertLessThan(stuck, max(2, ran.count / 50))
        XCTAssertTrue(zip(up, heights).allSatisfy { !RoofView.isUp(c.goal[$0]) || c.height[$0] > $1 - 0.6 }, "over the edge"); XCTAssertTrue(w.residency().allSatisfy { $0.residents == 480 }) }

    /// Where a whole block goes, those on the pavement around it do not live either.
    func testWhoStandsBesideARazedBlockDies() { let p = crowded(), beside = about(p, 6); XCTAssertGreaterThan(beside.count, about(p, 2.5).count)
        run(2, [meteor(p, landed: false, core: 5)]); run(2, [meteor(p, landed: true, core: 5)]); XCTAssertTrue(beside.allSatisfy { c.posture[Int($0.index)] == .dead }); whole() }

    func testOnlyOneSeenFallingStrikesAndOnlyOnce() { let p = crowded(); var blows = 0
        let count = { for case .strike(_, Perils.force) in self.w.events { blows += 1 } }
        run(30, [meteor(p, landed: true)], each: count); XCTAssertEqual(blows, 0, "it lay there already")
        run(10, [meteor(p, landed: false, id: 6)], each: count); run(30, each: count); XCTAssertEqual(blows, 0, "it never came down")
        run(10, [meteor(p, landed: false, id: 7)], each: count); w.warn([meteor(p, landed: true, id: 7)]); w.wake(after: 3, input: input); count(); run(30, [meteor(p, landed: true, id: 7)], each: count)
        XCTAssertEqual(blows, 0, "it landed while nobody looked")
        run(10, [meteor(p, landed: false, id: 8)], each: count); run(60, [meteor(p, landed: true, id: 8)], each: count); XCTAssertEqual(blows, 1) }

    func testFlamesWoundWhoStandsInThemAndOthersKeepOff() { let p = crowded(), fire = Peril(id: 9, kind: .fire, at: p, reach: 0.9, clear: 2.7)
        let i = Int(about(p, 0.9)[0].index), id = w.store.id(i), beside = about(p, 6).first { far(Int($0.index), p) > 1.5 }!
        // Held where they are, one in the flames and one beside them.
        let places = [(id, c.place[i]), (beside, SIMD2(p.x, p.y) + 1.1 * w.frame.apart(3, 4))]; var first: Int?
        for s in 0..<240 { for (who, at) in places where w.store.contains(who) { c.place[Int(who.index)] = at; c.height[Int(who.index)] = p.z }; run(1, [fire]); whole()
            if first == nil, c.posture[i] == .dead { first = s } }
        XCTAssertGreaterThan(first ?? 0, 90, "at once, or never: \(first ?? -1)"); XCTAssertEqual(c.health[Int(beside.index)], 255, "burnt beside it")
        run(150, [fire]); let inside = living.filter { far($0, p) < 0.9 && c.posture[$0] != .dead && c.posture[$0] != .working && abs(c.height[$0] - p.z) < 1 }
        var visits = 0; run(900, [fire]) { visits += self.living.filter { self.far($0, p) < 0.9 && self.c.posture[$0] != .dead && self.c.posture[$0] != .working && abs(self.c.height[$0] - p.z) < 1 }.count }
        print("PERIL fire: first death after \(first ?? -1) steps, \(inside.count) still in it, \(visits) body steps in it"); XCTAssertLessThan(visits, 30, "they walk through it")
        run(2) ; XCTAssertEqual(w.dread.at(SIMD2(p.x, p.y), p.z).far, .infinity, "it is out") }

    func testTheSaucerScattersPeopleAndLiftsWhomItsLightReaches() { let p = crowded(), under = about(p, 1.6), near = about(p, 7).filter { far(Int($0.index), p) > 2 }; XCTAssertFalse(under.isEmpty)
        let before = near.map { far(Int($0.index), p) }; var flew = Set<BodyID>()
        run(120, [.init(id: 3, kind: .saucer(beam: true), at: p, reach: 1.6, clear: 9)]) { for i in self.living where self.isFlung(i) { flew.insert(self.w.store.id(i)) }; self.whole() }
        let gained = zip(near, before).map { far(Int($0.index), p) - $1 }.reduce(0, +) / Float(near.count); print("PERIL saucer: \(under.count) under it, \(flew.count) lifted, \(near.count) near gained \(gained)")
        XCTAssertTrue(flew.isSuperset(of: under)); XCTAssertGreaterThan(gained, 1.5); run(1200) { self.whole() }; XCTAssertTrue(dead.isEmpty)
        // One that hangs there all day is no longer news.
        run(1300, [.init(id: 3, kind: .saucer(beam: true), at: p, reach: 1.6, clear: 9)]); XCTAssertEqual(w.perils.count, 0) }

    /// A meteor and a fire in the middle of an outbreak, looked away from again and again.
    func testManyPerilsDuringAnOutbreak() { for seed in UInt64(1)...4 { let box = BoxWorld(), w = CrowdWorld(solids: box, low: BoxWorld.low, high: BoxWorld.high, streets: [[40, 23, 0], [40, 230, 0]], seed: seed, capacity: 24_000, threads: 2)
        for _ in 0..<60 { w.step(input) }
        var cue = input; let at = w.spots[w.staff[Int(seed) * 5].door].at; cue.cues = [.outbreak(at: at, count: 300)]; w.step(cue); var blows = 0
        for s in 0..<1500 { let k = UInt64(s / 200), p = at + SIMD3(Float(k) * 2 - 6, 0, 0), landed = s % 200 > 66
            if s % 2 == 0 { w.warn([.init(id: 100 + k, kind: .meteor(landed: landed), at: p, reach: 8, clear: 19), .init(id: 1, kind: .fire, at: at, reach: 1, clear: 3), .init(id: 2, kind: .saucer(beam: true), at: p + [5, 5, 0], reach: 1.6, clear: 10)]) }
            if s % 370 == 369 { w.wake(after: s % 740 == 739 ? 70 : 4, input: input) } else { w.step(input) }
            for e in w.events { if case let .edit(id, x) = e { box.apply(x, to: id) }; if case .strike(_, Perils.force) = e { blows += 1 } }
            XCTAssertTrue(w.residency().allSatisfy { $0.residents == 200 && $0.inside + $0.outside == 200 }) }
        print("PERIL outbreak \(seed): \(blows) blows, \(w.life.tally)"); XCTAssertGreaterThan(blows, 3); XCTAssertLessThanOrEqual(blows, 8) } }
}
