import os
@testable import VoxelEngine
@testable import WorldSim
import XCTest
import simd
@testable import ColbyGPUCluster

/// TEST SCENARIO, NOT CLUSTER DATA. Jobs that end here end only in this test: their meteors, the fires they leave and a staged saucer, over the people of the city.
@MainActor final class DisasterCityTests: XCTestCase {
    private final class City {
        var snapshot: ClusterSnapshot, scape: CityScape, paths: CitySceneStaticPaths, frame: CityFrameState!, t = 0.0, beats = 0, showcase: CityFantasyShowcase?, density: CGFloat = 1, isCalm = false
        let old = CityWorldSimulation(), start: Date, sample: CityPalette.Sample, clock = OSAllocatedUnfairLock(initialState: 0.0), feeder: EngineFeeder
        var life: SimDriver { feeder.life }
        /// What was seen falling, when each came down in the picture, and every blow the crowd got.
        var falling: Set<String> = [], landed: [(site: SIMD3<Float>, t: Double)] = [], blows: [(at: SIMD3<Float>, t: Double)] = []
        /// Another one when the land has changed.
        var world: CrowdWorld { Mirror(reflecting: life).children.first { $0.label == "world" }!.value as! CrowdWorld }
        @MainActor init() throws { snapshot = (try? CityScenario.readSnapshot(URL(fileURLWithPath: "/tmp/cgc-live-snap.json"))) ?? CityScenario.fixture(.colby, date: SmallCity.now)
            scape = CityScape.build(snapshot: snapshot); paths = CitySceneStaticPaths(scape: scape); start = snapshot.generatedAt; sample = CityPalette.frame(date: start, demo: false, dayFraction: 0.5).sample
            feeder = EngineFeeder(clock: { [clock] in clock.withLock { $0 } }); old.reconcile(scape: scape, date: start, reduceMotion: false, observation: snapshot.fixtureObservation())
            tell(); life.show(); life.catchUp() }
        @MainActor func input() -> CityEngineFeed.Input { frame = old.frame(scape: scape, staticPaths: paths, date: start + t, band: .street, reduceMotion: isCalm, sample: sample, fantasyShowcase: showcase, demo: true)
            return .init(scape: scape, paths: paths, frame: frame, sample: sample, stages: old.stages, date: start + t, reduceMotion: isCalm, density: density, pulse: nil) }
        @MainActor func tell() { old.watch(life.road); feeder.step(input())
            for m in frame.fantasy.meteors { let id = m.plotID ?? ""; if m.fall != nil { falling.insert(id) } else if falling.remove(id) != nil { landed.append((CityEngineFeed.at(m.site.x, m.site.y, m.z), t)) } } }
        @MainActor func beat() { let was = world; defer { if world !== was { print("DISASTER another world at \(t)") } }; t += 1.0 / 30; beats += 1; let now = t; clock.withLock { $0 = now }; if beats % 5 == 0 || beats % 5 == 2 { tell() }; life.catchUp()
            for case let .strike(at, Perils.force) in world.events { blows.append((at, t)) } }
        @MainActor func run(_ seconds: Double) { for _ in 0..<Int(seconds * 30) { beat() } }
        /// The machines whose jobs end now, all of them, and only their jobs.
        @MainActor func end(_ names: Set<String>) { snapshot.generatedAt = start + t; snapshot.terminalStates = snapshot.terminalStates ?? [:]
            for k in snapshot.nodes.indices where names.contains(snapshot.nodes[k].name) { for j in snapshot.nodes[k].jobs where j.holdsAllocation { snapshot.terminalStates![j.id] = "COMPLETED" }; snapshot.nodes[k].jobs = [] }
            // A job on several machines ends on all of them.
            let over = snapshot.terminalStates!; for k in snapshot.nodes.indices { snapshot.nodes[k].jobs.removeAll { over[$0.id] != nil } }
            scape = CityScape.build(snapshot: snapshot); paths = CitySceneStaticPaths(scape: scape); old.reconcile(scape: scape, date: start + t, reduceMotion: false, observation: snapshot.fixtureObservation()) }
        /// Machines at work, those with the most people about them first.
        @MainActor var busy: [String] { let c = world.store.columns, people = (0..<world.store.rows).filter { c.flags[$0].contains(.alive) && c.posture[$0] != .working }
            func about(_ p: CityPlot) -> Int { let at = SIMD2(Float(p.footprint.cityCenter.x), Float(p.footprint.cityCenter.y)); return people.reduce(0) { $0 + (simd_distance(c.place[$1], at) < 9 ? 1 : 0) } }
            var n: [String: Int] = [:]; for p in scape.plots where snapshot.nodes.contains(where: { $0.name == p.node.name && $0.jobs.contains { $0.holdsAllocation } }) { n[p.node.name] = max(n[p.node.name, default: 0], about(p)) }
            return n.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map(\.key) }
        /// Ends one machine's jobs after the other until something comes down.
        @MainActor func launch() -> Bool { for name in busy.prefix(8) { end([name]); for _ in 0..<45 { beat(); if !falling.isEmpty { print("DISASTER \(name) at \(t)"); return true } } }; return false }
        /// Everybody, by machine, wherever they are.
        @MainActor var residents: [Int] { world.residency().map(\.residents) }
        @MainActor func isTold() -> Bool { let c = world.truth; return c.machines.indices.allSatisfy { $0 < residents.count && residents[$0] == c.machines[$0].residents } } }

    func testAMeteorStrikesOnceWhereAndWhenItIsDrawnToLand() throws { let city = try City(); city.run(6); let before = city.life.report().population
        guard city.launch() else { return XCTFail("nothing falls") }
        let truth = city.world.truth.machines.map(\.residents); city.run(4)
        print("DISASTER landed \(city.landed), blows \(city.blows), \(city.world.life.tally)")
        XCTAssertGreaterThan(city.landed.count, 0); XCTAssertEqual(city.blows.count, city.landed.count)
        for (l, b) in zip(city.landed, city.blows) { XCTAssertLessThan(simd_distance(l.site, b.at), 0.01); XCTAssertEqual(l.t, b.t, accuracy: 0.07) }
        XCTAssertEqual(city.world.perils.count, CityEngineFeed.perils(city.input()).filter { if case .meteor = $0.kind { false } else { true } }.count)
        city.run(10); XCTAssertEqual(city.blows.count, city.landed.count, "it struck again")
        city.run(90); XCTAssertTrue(city.isTold()); XCTAssertEqual(city.world.truth.machines.map(\.residents), truth); print("DISASTER people \(before) -> \(city.life.report().population), \(city.world.life.tally)")
        XCTAssertEqual(city.world.life.tally.horde, 0); let c = city.world.store.columns; XCTAssertFalse((0..<city.world.store.rows).contains { c.flags[$0].contains(.alive) && c.posture[$0] == .dead }, "somebody never rose")
        // With reduced motion nobody is told of anything.
        city.isCalm = true; XCTAssertTrue(CityEngineFeed.perils(city.input()).isEmpty) }

    func testWhatLandsWhileNobodyLooksIsOver() throws { let city = try City(); city.run(6); guard city.launch() else { return XCTFail("nothing falls") }
        XCTAssertGreaterThan(city.world.perils.count, 0); city.life.hide(); for _ in 0..<120 { city.t += 1.0 / 30; let now = city.t; city.clock.withLock { $0 = now }; if Int(now * 30) % 3 == 0 { city.tell() } }
        XCTAssertGreaterThan(city.landed.count, 0); city.life.show(); city.run(10); XCTAssertEqual(city.blows.count, 0); XCTAssertEqual(city.world.life.tally.fallen, 0) }

    /// The city as it is drawn. Runs only when CGC_DISASTER_OUT names a folder.
    func testPicturesOfDisasters() throws {
        guard let folder = ProcessInfo.processInfo.environment["CGC_DISASTER_OUT"] else { throw XCTSkip("a scenario for pictures; set CGC_DISASTER_OUT") }
        let stage = try XCTUnwrap(CityEngine().flatMap { EngineStage($0) }, "needs an Apple GPU"), size = CGSize(width: 920, height: 600), scale: CGFloat = 2, city = try City()
        city.density = 14 * scale; city.feeder.populate(stage.world); city.run(6)
        func shoot(_ name: String, _ p: SIMD3<Float>) throws { for zoom in [CGFloat(6), 14] {
            stage.apply(city.feeder.take()); let flat = IsoProjection.project(p), camera = CityCamera(scale: zoom, translation: CGSize(width: size.width / 2 - flat.x * zoom, height: size.height / 2 - flat.y * zoom))
            let key = CityBaseRenderKey.make(geometrySignature: CityScape.geometrySignature(of: city.snapshot), viewport: size, displayScale: scale, paletteBucket: 0, camera: camera, band: ZoomBand(scale: zoom), content: CityBaseLayerPolicy.contentBounds(staticPaths: city.paths))
            var request = CityGroundPlateRequest(scape: city.scape, staticPaths: city.paths, sample: city.sample, key: key, cameraScale: zoom); request.unlit = true
            let scene = EngineScene(frame: city.frame, date: city.start + city.t, colors: .init(key: 0, sample: city.sample), skySample: city.sample, stages: city.old.stages, scape: city.scape, paths: city.paths, palette: AppTheme.graphite.palette, ground: try XCTUnwrap(CityGroundPlate.render(request)),
                                    camera: camera, band: ZoomBand(scale: zoom), viewport: size, scale: scale, selected: nil, tip: nil)
            var image: CGImage?; for _ in 0..<12 { image = stage.image(scene, time: city.t); usleep(40_000) }
            try CityRenderHarness.save(try XCTUnwrap(image), to: URL(fileURLWithPath: folder).appendingPathComponent("\(name)-\(Int(zoom)).png")) }
            let c = city.world.store.columns, near = (0..<city.world.store.rows).filter { c.flags[$0].contains(.alive) && c.posture[$0] != .working && simd_distance(c.place[$0], SIMD2(p.x, p.y)) < 14 }
            print("DISASTER \(name) at \(city.t): \(near.count) about, \(near.count { c.posture[$0] == .dead }) dead, \(near.count { c.posture[$0] == .running }) running, \(near.count { c.flags[$0].isDisjoint(with: [.airborne, .limp]) == false && c.posture[$0] != .dead }) in the air") }
        guard city.launch(), let id = city.falling.first, let m = city.frame.fantasy.meteors.first(where: { $0.plotID == id }) else { return XCTFail("nothing falls") }
        let site = CityEngineFeed.at(m.site.x, m.site.y, m.z); try shoot("0-before", site)
        city.run(1.3); try shoot("1-falling", site); while city.landed.isEmpty { city.beat() }; city.run(0.2); try shoot("2-impact", site)
        city.run(1.8); try shoot("3-two-seconds", site); city.run(18); try shoot("4-twenty-seconds", site)
        if let f = CityEngineFeed.perils(city.input()).first(where: { $0.kind == .fire }) { try shoot("5-fire", f.at) }
        city.showcase = .alien; city.run(0.5); if let s = CityEngineFeed.perils(city.input()).first(where: { if case .saucer = $0.kind { true } else { false } }) { try shoot("6-saucer", s.at); city.run(3); try shoot("7-saucer", s.at) } else { XCTFail("no saucer") }
    }
}
