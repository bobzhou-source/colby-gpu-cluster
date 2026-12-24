import Foundation
@testable import VoxelEngine
@testable import WorldSim
import XCTest
import simd
@testable import ColbyGPUCluster

/// The simulation on the real city's bricks, told only what the engine host tells it.
@MainActor final class SimulationCityTests: XCTestCase {
    func testPeopleLiveOnTheRealGround() throws {
        let url = URL(fileURLWithPath: "/tmp/cgc-live-snap.json"), live = try? CityScenario.readSnapshot(url), snapshot = live ?? CityScenario.fixture(.colby, date: SmallCity.now)
        let scape = CityScape.build(snapshot: snapshot), paths = CitySceneStaticPaths(scape: scape), old = CityWorldSimulation(), start = snapshot.generatedAt
        old.reconcile(scape: scape, date: start, reduceMotion: false, observation: snapshot.fixtureObservation())
        func input(_ t: Double) -> CityEngineFeed.Input { let date = start + t, sample = CityPalette.frame(date: date, demo: false, dayFraction: 0.5).sample
            return .init(scape: scape, paths: paths, frame: old.frame(scape: scape, staticPaths: paths, date: date, band: .street, reduceMotion: false, sample: sample, fantasyShowcase: nil, demo: true), sample: sample, stages: old.stages, date: date) }
        let feed = CityEngineFeed(), before = SolidWorld(), clock = ContinuousClock()
        func ms(_ body: () -> Void) -> Double { let d = clock.measure(body); return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) * 1e-15 }
        let first = input(0), scene = feed.update(first), told = ms { before.apply(scene) }, ground = CityEngineFeed.ground(first), truth = CityEngineFeed.truth(first)
        var made: CrowdWorld!; let built = ms { made = CrowdWorld(solids: before, low: ground.low, high: ground.high, streets: ground.streets, seed: ground.seed, threads: 2) }; let surveyed = made!
        // The second opening of the same city: scene, fingerprints, and the ground from memory instead of from the bricks.
        var recalled: CrowdWorld!; let kept = surveyed.survey(), twin = SolidWorld(), retold = ms { twin.apply(scene) }; var alike = false; let compared = ms { alike = twin.fingerprints() == before.fingerprints() }
        let rebuilt = ms { recalled = CrowdWorld(solids: twin, low: ground.low, high: ground.high, streets: ground.streets, seed: ground.seed, threads: 2, survey: kept, changed: []) }, restarted = ms { recalled.step(.init(truth: truth)) }
        print("OPENING scene \(told) ms, ground \(built) ms \(surveyed.opening); again: scene \(retold) ms, fingerprints alike \(alike) in \(compared) ms, ground \(rebuilt) ms recalled \(recalled.recalled), first step \(restarted) ms; survey \(Double(kept.count) / 1e6) MB")
        XCTAssertTrue(alike); XCTAssertTrue(recalled.recalled)
        // From here on as in the app: the world that opened from its file, on bricks that nobody has asked about yet.
        let world = recalled!, solids = twin; var cutting: [Double] = []
        func take(_ changes: [SceneChange]) { cutting.append(ms { for u in solids.uncut(about: changes) { u.cut() } }); solids.apply(changes) }
        let wanted = truth.machines.reduce(0) { $0 + $1.residents }; var times: [Double] = [], regions = 0, last = solids.revision
        world.timed = true; var slow = (0.0, CrowdWorld.Phases(), 0), opening = 0.0, late = 0, over = 0, log: [(ms: Double, step: Int, phases: CrowdWorld.Phases, areas: String)] = [], stirred: [String: Int] = [:]
        for step in 0..<900 {
            if step % 3 == 0 { let changes = feed.update(input(Double(step) / 30)); take(changes)
                if step > 0 { for c in changes { switch c { case let .put(id, i) where i.solid: stirred["\(feed.kind(of: id).map { "\($0)" } ?? "?") put", default: 0] += 1; case let .move(id, _, _, _): stirred["\(feed.kind(of: id).map { "\($0)" } ?? "?") move", default: 0] += 1; default: break } } } }
            let t = ms { solids.tick(); world.step(.init(truth: truth)) }, changed = solids.dirty(since: last), n = changed.count; regions += n; last = solids.revision
            for case let .edit(id, e) in world.events { XCTFail("the quiet city was damaged at step \(step): \(id) \(e)") }
            log.append((t, step, world.phases, changed.map { let d = $0.high - $0.low; return String(format: "%.0fx%.0f", d.x, d.y) }.joined(separator: " ")))
            if step == 0 { opening = t }; if step > 0, t > 10 { late += 1 }; if step > 30, t > 10 { over += 1 }
            if step > 60 { times.append(t); if t > slow.0 { slow = (t, world.phases, n) } } }
        let c = world.store.columns; var walls = 0, wet = 0, air = 0, alive = 0, small: [SIMD2<Int32>: Int] = [:], large = Set<SIMD2<Int32>>(), worst: [SIMD3<Float>] = [], moving = 0
        for i in 0..<world.store.rows where c.flags[i].contains(.alive) { alive += 1; guard c.posture[i] != .working else { continue } // In the building.
            small[simd_int(c.place[i] / 8), default: 0] += 1; large.insert(simd_int(c.place[i] / 16)); let p = SIMD3(c.place[i].x, c.place[i].y, c.height[i])
            if simd_length(c.velocity[i]) > 0.1 { moving += 1 }
            if solids.isSolid(p + [0, 0, 0.35]) || solids.isSolid(p + [0, 0, 0.7]) { walls += 1; worst.append(p) }
            if let w = solids.water(at: c.place[i]), w - p.z > Footing.wade + 0.05 { wet += 1 }
            if abs(solids.support(p + [0, 0, 0.35]).z - p.z) > 0.36 { air += 1 } }
        times.sort(); let homes = world.residency(), short = zip(truth.machines, homes).enumerated().filter { $0.element.1.waiting > 0 || $0.element.1.residents < $0.element.0.residents }.map { "\($0.offset): \($0.element.1.outside) out, \($0.element.1.inside) in, \($0.element.1.waiting) waiting of \($0.element.0.residents), z \($0.element.0.low.z)" }
        let v = world.footing.view, standing = (0..<world.footing.nodes).filter { v.z[$0] > -.infinity }.count
        var streets: [SIMD2<Int32>: Int] = [:]; for n in 0..<v.base where v.z[n] > -.infinity { streets[simd_int(v.center(n) / 16), default: 0] += 1 }
        let walked = streets.filter { $0.value >= 64 }.keys, near = walked.filter { t in (-1...1).contains { y in (-1...1).contains { x in large.contains(t &+ [Int32(x), Int32(y)]) } } }
        let lively = Double(near.count) / Double(max(1, walked.count)), full = small.sorted { ($0.value, $1.key.x) > ($1.value, $0.key.x) }.prefix(6).map { "\($0.value) about \($0.key.x * 8 + 4),\($0.key.y * 8 + 4)" }
        print("""
        CITY live \(live != nil), \(solids.count) solids, told \(told) ms, built \(built) ms, land \(ground.low) \(ground.high), \(ground.streets.count) streets, \(standing) places to stand
          people \(alive) of \(wanted): \(homes.reduce(0) { $0 + $1.outside }) outside, \(homes.reduce(0) { $0 + $1.inside }) inside, \(homes.reduce(0) { $0 + $1.waiting }) of them for want of room; \(moving) moving; \(Int(lively * 100))% of the streets alive; fullest \(full); in walls \(walls), in water \(wet), off the ground \(air); short: \(short)
          first step \(opening) ms, \(late) later ones over 10 ms, \(over) after the first second; bricks cut beforehand worst \(cutting.max() ?? 0) ms; step ms median \(times[times.count / 2]) p95 \(times[times.count * 95 / 100]) worst \(times.last!) (\(slow.1), \(slow.2) regions); \(regions) dirty regions in 30 s
          MB: world \(Double(world.bytes) / 1e6), solids \(Double(solids.bytes) / 1e6); restless \(solids.restless); walls at \(worst.prefix(5))
          \(solids.ledger)
          stirred in 30 s: \(stirred.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(12).map { "\($0.key) \($0.value)" })
        """)
        for l in log.dropFirst().sorted(by: { $0.ms > $1.ms }).prefix(10) { print("  slow \(String(format: "%.1f", l.ms)) ms, step \(l.step), regions [\(l.areas)]: \(l.phases)") }
        for l in world.fullest(8) { print("  full \(l)") }
        for k in [2, 6, 12] where k < world.staff.count && world.staff[k].door >= 0 { let row = world.travel + world.staff[k].door * CrowdWorld.spotLimit, near = (0..<world.spotCount).filter { row[$0] < CrowdWorld.noWay && $0 != world.staff[k].door }
            print("  REACH machine \(k): door \(world.staff[k].door) at \(world.spots[world.staff[k].door].at), \(near.count) of \(world.spotCount) places in reach, room \(near.reduce(0) { $0 + Int(world.spots[$1].room) }), taken \(near.reduce(0) { $0 + Int(world.spots[$1].taken) })") }
        // Five quiet minutes: nothing in the telemetry asks for damage, so not one block may go and nothing may lie about.
        let busiest = small.max { ($0.value, $1.key.x, $1.key.y) < ($1.value, $0.key.x, $0.key.y) }!.key, crowd = (0..<world.store.rows).filter { c.flags[$0].contains(.alive) && c.posture[$0] != .working && simd_int(c.place[$0] / 8) == busiest }.map { (row: $0, generation: c.generation[$0], at: c.place[$0]) }; var stuck = 0
        var wounds = 0, debris = 0; let quiet = ms { for step in 900..<9000 { if step % 3 == 0 { take(feed.update(input(Double(step) / 30))) }; solids.tick(); world.step(.init(truth: truth))
            if step == 2699 { stuck = crowd.filter { c.flags[$0.row].contains(.alive) && c.generation[$0.row] == $0.generation && c.posture[$0.row] != .working && !c.flags[$0.row].contains(.lingering) && simd_distance(c.place[$0.row], $0.at) < 1 }.count }
            for case .edit in world.events { wounds += 1 }; if step % 30 == 0 { for i in 0..<world.store.rows where c.flags[i].contains(.alive) && c.kind[i] == .debris { debris += 1 } } } }
        print("QUIET five minutes in \(quiet) ms: \(wounds) edits, \(debris) debris seen, \(world.population) people, \(world.residency().reduce(0) { $0 + $1.outside }) outside, \(Double(world.bytes) / 1e6) + \(Double(solids.bytes) / 1e6) MB")
        print("BUSIEST \(crowd.count) about \(busiest &* 8 &+ 4), \(stuck) of them on foot and within a unit of it a minute later")
        XCTAssertEqual(wounds, 0); XCTAssertEqual(debris, 0)
        // A few brush the edge of a low ledge, some hundredths of a unit deep at the knee: mostly one, 0 to 4 at any moment of five minutes.
        // The survey's round probe takes a rise of 0.35 to 0.7 for further away than it is. Nobody goes through a wall. And 110 in one area:
        // the live city has a full resting place of 315 seats right beside a busy door, and 102 to 107 people were counted there after these 30 s, walking
        // through to their seats. A jam is something else, so of the people in the fullest area no more than 5 may still stand on the same spot a minute later.
        XCTAssertEqual(alive, wanted); XCTAssertLessThanOrEqual(walls, 4); XCTAssertEqual(wet, 0); XCTAssertLessThan(times.last!, 40, "the goal is 10 ms; a changed region of a hundred square units still takes about 20, off the main thread"); XCTAssertGreaterThanOrEqual(lively, 0.7); XCTAssertLessThanOrEqual(small.values.max() ?? 0, 110); XCTAssertLessThanOrEqual(stuck, 5)
    }
}
