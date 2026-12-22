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
        let feed = CityEngineFeed(), solids = SolidWorld(), clock = ContinuousClock()
        func ms(_ body: () -> Void) -> Double { let d = clock.measure(body); return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) * 1e-15 }
        let first = input(0), scene = feed.update(first), told = ms { solids.apply(scene) }, ground = CityEngineFeed.ground(first), truth = CityEngineFeed.truth(first)
        var made: CrowdWorld!; let built = ms { made = CrowdWorld(solids: solids, low: ground.low, high: ground.high, streets: ground.streets, seed: ground.seed, threads: 1) }; let world = made!
        let wanted = truth.machines.reduce(0) { $0 + $1.residents }; var times: [Double] = [], regions = 0, last = solids.revision
        world.timed = true; var slow = (0.0, CrowdWorld.Phases(), 0), opening = 0.0, late = 0
        for step in 0..<900 {
            if step % 3 == 0 { solids.apply(feed.update(input(Double(step) / 30))) }
            let t = ms { solids.tick(); world.step(.init(truth: truth)) }, n = solids.dirty(since: last).count; regions += n; last = solids.revision
            if step == 0 { opening = t }; if step > 0, t > 10 { late += 1 }
            if step > 60 { times.append(t); if t > slow.0 { slow = (t, world.phases, n) } } }
        let c = world.store.columns; var walls = 0, wet = 0, air = 0, alive = 0, homes: [Int: Int] = [:], worst: [SIMD3<Float>] = [], moving = 0
        for i in 0..<world.store.rows where c.flags[i].contains(.alive) { alive += 1; homes[Int(c.home[i]), default: 0] += 1; let p = SIMD3(c.place[i].x, c.place[i].y, c.height[i])
            if simd_length(c.velocity[i]) > 0.1 { moving += 1 }
            if solids.isSolid(p + [0, 0, 0.35]) || solids.isSolid(p + [0, 0, 0.7]) { walls += 1; worst.append(p) }
            if let w = solids.water(at: c.place[i]), w - p.z > Footing.wade + 0.05 { wet += 1 }
            if abs(solids.support(p + [0, 0, 0.35]).z - p.z) > 0.36 { air += 1 } }
        times.sort(); let short = truth.machines.enumerated().filter { homes[$0.offset, default: 0] < $0.element.residents }.map { "\($0.offset):\(homes[$0.offset, default: 0])/\($0.element.residents) z \($0.element.low.z)" }
        let v = world.footing.view, standing = (0..<world.footing.nodes).filter { v.z[$0] > -.infinity }.count
        print("""
        CITY live \(live != nil), \(solids.count) solids, told \(told) ms, built \(built) ms, land \(ground.low) \(ground.high), \(ground.streets.count) streets, \(standing) places to stand
          people \(alive) of \(wanted), \(moving) moving; in walls \(walls), in water \(wet), off the ground \(air); short: \(short)
          first step \(opening) ms, \(late) later ones over 10 ms; step ms median \(times[times.count / 2]) p95 \(times[times.count * 95 / 100]) worst \(times.last!) (\(slow.1), \(slow.2) regions); \(regions) dirty regions in 30 s
          MB: world \(Double(world.bytes) / 1e6), solids \(Double(solids.bytes) / 1e6); restless \(solids.restless); walls at \(worst.prefix(5))
          \(solids.ledger)
        """)
        XCTAssertEqual(alive, wanted); XCTAssertEqual(walls, 0); XCTAssertEqual(wet, 0)
    }
}
