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
        /// The machine that is leased: a saucer hovers over it.
        var leased: String?
        var observation: WorldObservation { var o = snapshot.fixtureObservation(); if let leased { o.harness = .init(leases: [.init(id: "test", node: leased, state: "active")]) }; return o }
        /// What was seen falling, when each came down in the picture, and every blow the crowd got.
        var falling: Set<String> = [], landed: [(site: SIMD3<Float>, t: Double)] = [], blows: [(at: SIMD3<Float>, t: Double)] = []
        var world: CrowdWorld { Mirror(reflecting: life).children.first { $0.label == "world" }!.value as! CrowdWorld }
        @MainActor init() throws { snapshot = (try? CityScenario.readSnapshot(URL(fileURLWithPath: "/tmp/cgc-live-snap.json"))) ?? CityScenario.fixture(.colby, date: SmallCity.now)
            scape = CityScape.build(snapshot: snapshot); paths = CitySceneStaticPaths(scape: scape); start = snapshot.generatedAt; sample = CityPalette.frame(date: start, demo: false, dayFraction: 0.5).sample
            feeder = EngineFeeder(clock: { [clock] in clock.withLock { $0 } }); old.reconcile(scape: scape, date: start, reduceMotion: false, observation: observation)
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
            scape = scape.updatingActivity(from: snapshot); old.reconcile(scape: scape, date: start + t, reduceMotion: false, observation: observation) }
        /// Machines at work, those with the most people about them first.
        @MainActor var busy: [String] { let c = world.store.columns, people = (0..<world.store.rows).filter { c.flags[$0].contains(.alive) && c.posture[$0] != .working }
            func about(_ p: CityPlot) -> Int { let at = SIMD2(Float(p.footprint.cityCenter.x), Float(p.footprint.cityCenter.y)); return people.reduce(0) { $0 + (simd_distance(c.place[$1], at) < 16 ? 1 : 0) } }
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
        // Parked aircraft have a heading too. Without one they drew everybody who touched them into one point.
        let hulls = UnsafeBufferPointer(start: city.world.movers.bodies, count: city.world.movers.count); XCTAssertTrue(hulls.contains { $0.kind == .aircraft && $0.isStill }); XCTAssertTrue(hulls.allSatisfy { abs(simd_length($0.heading) - 1) < 0.01 }, "a hull without a heading")
        print("DISASTER landed \(city.landed), blows \(city.blows), \(city.world.life.tally)")
        XCTAssertGreaterThan(city.landed.count, 0); XCTAssertEqual(city.blows.count, city.landed.count); XCTAssertGreaterThan(city.world.life.tally.fallen + city.world.life.tally.recovered, 0, "it kills nobody")
        for (l, b) in zip(city.landed, city.blows) { XCTAssertLessThan(simd_distance(l.site, b.at), 0.01); XCTAssertEqual(l.t, b.t, accuracy: 0.07) }
        XCTAssertEqual(city.world.perils.count, CityEngineFeed.perils(city.input()).filter { if case .meteor = $0.kind { false } else { true } }.count)
        city.run(10); XCTAssertEqual(city.blows.count, city.landed.count, "it struck again")
        city.run(90); XCTAssertTrue(city.isTold()); XCTAssertEqual(city.world.truth.machines.map(\.residents), truth); print("DISASTER people \(before) -> \(city.life.report().population), \(city.world.life.tally)")
        XCTAssertEqual(city.world.life.tally.horde, 0); let c = city.world.store.columns; XCTAssertFalse((0..<city.world.store.rows).contains { c.flags[$0].contains(.alive) && c.posture[$0] == .dead }, "somebody never rose")
        // With reduced motion nobody is told of anything.
        city.isCalm = true; XCTAssertTrue(CityEngineFeed.perils(city.input()).isEmpty) }

    private func fires(_ city: City) -> [Peril] { let v = city.world.perils.view; return UnsafeBufferPointer(start: v.list, count: v.count).filter { $0.kind == .fire } }
    func testWhatLandsWhileNobodyLooksIsOver() throws { let city = try City(); city.run(6); guard city.launch() else { return XCTFail("nothing falls") }
        city.run(1); XCTAssertGreaterThan(city.world.perils.count, 0); XCTAssertEqual(city.landed.count, 0); city.life.hide(); for _ in 0..<120 { city.t += 1.0 / 30; let now = city.t; city.clock.withLock { $0 = now }; if Int(now * 30) % 3 == 0 { city.tell() } }
        XCTAssertGreaterThan(city.landed.count, 0); city.life.show()
        // What came down is over. The fires it left still burn, and only they may hurt anybody now.
        var lying = Set<Int>(), burnt = 0, trodden = 0, far: [Float] = []; for _ in 0..<300 { city.beat(); let c = city.world.store.columns, burning = fires(city)
            for i in 0..<city.world.store.rows where c.posture[i] == .dead && c.kind[i] != .limb && lying.insert(i).inserted { let d = burning.map { simd_distance(SIMD2($0.at.x, $0.at.y), c.place[i]) - $0.reach }.min() ?? .infinity; if d < 1.5 { burnt += 1; continue }
                // A giant that sets its foot down beside people is drawn doing so, and is no leftover of the pause.
                let m = city.world.movers, near = (0..<m.count).map { (kind: m.bodies[$0].kind, isFoot: m.bodies[$0].isFoot, far: simd_distance(SIMD2(m.bodies[$0].at.x, m.bodies[$0].at.y), c.place[i])) }.min { $0.far < $1.far }
                print("DISASTER fell at \(c.place[i]) \(city.t), nearest \(near.map { "\($0)" } ?? "nothing")"); if let near, near.isFoot, near.far < 7 { trodden += 1 } else { far.append(d) } } }
        print("DISASTER after coming back: blows \(city.blows.count), lying \(lying.count), burnt \(burnt), trodden on \(trodden), elsewhere \(far), fires \(fires(city).count), \(city.world.life.tally)")
        XCTAssertEqual(city.blows.count, 0, "it struck late"); XCTAssertEqual(far.count, 0, "somebody fell away from any fire or giant") }

    /// Hundreds of dead in one place, some torn and some eaten, near and far. Runs only when CGC_CORPSE_OUT names a folder.
    func testPicturesOfManyDead() throws { for (name, gap, torn) in [("many", 0.5, true), ("apart", 0.95, false)] as [(String, Float, Bool)] { try lay(name, gap, torn) } }
    private func lay(_ name: String, _ gap: Float, _ torn: Bool) throws {
        guard let folder = ProcessInfo.processInfo.environment["CGC_CORPSE_OUT"] else { throw XCTSkip("a scenario for pictures; set CGC_CORPSE_OUT") }
        let stage = try XCTUnwrap(CityEngine().flatMap { EngineStage($0) }, "needs an Apple GPU"), size = CGSize(width: 920, height: 600), scale: CGFloat = 2, city = try City()
        city.density = 14 * scale; city.feeder.populate(stage.world); city.run(6)
        let w = city.world, c = w.store.columns, g = w.frame.ground, people = (0..<w.store.rows).filter { c.flags[$0].contains(.alive) && c.posture[$0] == .walking && Life.isPerson(c.kind[$0]) && c.home[$0] != Store.none && !RoofView.isUp(c.goal[$0]) }
        // The openest spot anybody walks on.
        func room(_ q: SIMD2<Float>, _ z: Float) -> [SIMD3<Float>] { var out: [SIMD3<Float>] = []; for n in 0..<(torn ? 420 : 60) { let a = Float(n) * 2.39996, p = q + SIMD2(cos(a), sin(a)) * (gap * Float(n).squareRoot()), k = g.node(g.cellOf(p), z)
            if k >= 0, abs(Float(g.z[k]) - z) < 0.6, g.clearance(p, Float(g.z[k])).d > 0.2 { out.append(SIMD3(p.x, p.y, Float(g.z[k]))) } }; return out }
        let best = try XCTUnwrap(stride(from: 0, to: people.count, by: max(1, people.count / 150)).map { people[$0] }.max { room(c.place[$0], c.height[$0]).count < room(c.place[$1], c.height[$1]).count }), centre = SIMD3(c.place[best].x, c.place[best].y, c.height[best]), spots = room(c.place[best], c.height[best])
        let put = Array(zip(people, spots)), away = put.map { (c.place[$0.0], c.height[$0.0]) }.filter { simd_distance($0.0, SIMD2(centre.x, centre.y)) > 30 }, laid = Set(put.map(\.0))
        // The living go where the dead came from, so that nobody stands in the picture.
        for i in 0..<w.store.rows where c.flags[i].contains(.alive) && c.posture[i] != .working && !laid.contains(i) && simd_distance(c.place[i], SIMD2(centre.x, centre.y)) < 25 && !away.isEmpty { (c.place[i], c.height[i]) = away[i % away.count] }
        for (i, p) in put { c.place[i] = SIMD2(p.x, p.y); c.height[i] = p.z }; if !torn { for (n, (i, _)) in put.enumerated() { c.kind[i] = [.civilian, .worker, .civilian, .firefighter, .medic, .rifle, .civilian, .hazmat][n % 8] } }; city.run(0.04)
        for (n, (i, p)) in put.enumerated() where c.posture[i] != .dead { let d = SIMD2(p.x - centre.x, p.y - centre.y); w.life.hurt(w.frame, w, i, 400, push: n % 3 == 0 ? .zero : d / max(0.2, simd_length(d)) * (n % 3 == 1 ? 0.6 : 1.6), torn && n % 5 == 0 ? .blast : .bullet) }
        if torn { city.run(3) } else { city.run(1.5); for (i, _) in put { w.life.minds[i].marks = 0 }; city.run(0.2) }
        print("DISASTER \(name): \(put.count) placed, \(put.count { c.posture[$0.0] == .dead }) dead at \(centre)")
        for zoom in [1.2, 2.5, 4, 6, 14] as [CGFloat] { stage.apply(city.feeder.take()); let flat = IsoProjection.project(centre), camera = CityCamera(scale: zoom, translation: CGSize(width: size.width / 2 - flat.x * zoom, height: size.height / 2 - flat.y * zoom))
            let key = CityBaseRenderKey.make(geometrySignature: CityScape.geometrySignature(of: city.snapshot), viewport: size, displayScale: scale, paletteBucket: 0, camera: camera, band: ZoomBand(scale: zoom), content: CityBaseLayerPolicy.contentBounds(staticPaths: city.paths))
            var request = CityGroundPlateRequest(scape: city.scape, staticPaths: city.paths, sample: city.sample, key: key, cameraScale: zoom); request.unlit = true
            let scene = EngineScene(frame: city.frame, date: city.start + city.t, colors: .init(key: 0, sample: city.sample), skySample: city.sample, stages: city.old.stages, scape: city.scape, paths: city.paths, palette: AppTheme.graphite.palette, ground: try XCTUnwrap(CityGroundPlate.render(request)),
                                    camera: camera, band: ZoomBand(scale: zoom), viewport: size, scale: scale, selected: nil, tip: nil)
            var image: CGImage?; for _ in 0..<12 { image = stage.image(scene, time: city.t); usleep(40_000) }
            try CityRenderHarness.save(try XCTUnwrap(image), to: URL(fileURLWithPath: folder).appendingPathComponent("\(name)-dead-\(zoom).png")) }
    }

    /// The city as it is drawn. Runs only when CGC_DISASTER_OUT names a folder.
    func testPicturesOfDisasters() throws {
        guard let folder = ProcessInfo.processInfo.environment["CGC_DISASTER_OUT"] else { throw XCTSkip("a scenario for pictures; set CGC_DISASTER_OUT") }
        let stage = try XCTUnwrap(CityEngine().flatMap { EngineStage($0) }, "needs an Apple GPU"), size = CGSize(width: 920, height: 600), scale: CGFloat = 2, city = try City()
        city.density = 14 * scale; city.feeder.populate(stage.world); city.run(6)
        func shoot(_ name: String, _ p: SIMD3<Float>, _ zooms: [CGFloat] = [6, 14]) throws { for zoom in zooms {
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
        let site = CityEngineFeed.at(m.site.x, m.site.y, m.z), c = city.world.store.columns, reach = CityEngineFeed.perils(city.input()).first { if case .meteor = $0.kind { true } else { false } }.map { $0.core + $0.reach } ?? 0
        let about = (0..<city.world.store.rows).filter { c.flags[$0].contains(.alive) && c.posture[$0] != .working && simd_distance(c.place[$0], SIMD2(site.x, site.y)) < reach * 1.5 }.map { city.world.store.id($0) }
        func far(_ i: Int) -> Float { simd_distance(c.place[i], SIMD2(site.x, site.y)) }
        func trace(_ when: String) { print("DISASTER \(when), reach \(reach): " + about.map { let i = Int($0.index); return "\(i) \(c.posture[i]) \(city.world.life.minds[i].act) \(c.health[i]) at \(Int(far(i))) up \(Int(c.height[i]))" }.joined(separator: "; ")) }
        /// Where most lie, or the place itself.
        func fallen() -> SIMD3<Float> { let down = (0..<city.world.store.rows).filter { c.flags[$0].contains(.alive) && [.dead, .down].contains(c.posture[$0]) && far($0) < reach * 2 && c.height[$0] < site.z + 1 }
            func beside(_ i: Int) -> Int { down.reduce(0) { $0 + (simd_distance(c.place[i], c.place[$1]) < 4 ? 1 : 0) } }
            return down.max { beside($0) < beside($1) }.map { SIMD3(c.place[$0].x, c.place[$0].y, c.height[$0]) } ?? site }
        /// How many of those out of doors within 30 units really get away from it, over a third of a second.
        func flight(_ when: String) { let near = (0..<city.world.store.rows).filter { c.flags[$0].contains(.alive) && c.posture[$0] != .working && far($0) < 30 }, was = near.map { far($0) }, from = near.map { c.place[$0] }; city.run(0.34)
            let on = near.filter { ![.dead, .down, .rising].contains(c.posture[$0]) }, gone = zip(near, was).count { on.contains($0) && far($0) > $1 + 0.3 }, moved = zip(near, from).count { on.contains($0) && simd_distance(c.place[$0], $1) > 0.5 }, still = zip(near, from).filter { c.posture[$0.0] == .running && simd_distance(c.place[$0.0], $0.1) < 0.1 }.map(\.0)
            print("DISASTER flight \(when): \(near.count) within 30, \(near.count { c.posture[$0] == .dead }) dead, \(near.count { [.down, .rising].contains(c.posture[$0]) }) down, \(on.count) on their feet, \(gone) of them farther off, \(moved) at a run, \(still.count) running on the spot (\(still.prefix(1).map { "\($0) \(c.place[$0])" })), \(on.count { c.posture[$0] == .running }) in the running pose") }
        /// How far those lying are above what is under them.
        func lying(_ when: String) { let up = (0..<city.world.store.rows).filter { c.flags[$0].contains(.alive) && [.dead, .down].contains(c.posture[$0]) && far($0) < 40 }.map { c.height[$0] - city.world.frame.solids.support([c.place[$0].x, c.place[$0].y, c.height[$0] + 0.3]).z }
            print("DISASTER lying \(when): \(up.count), \(up.count { $0 > 0.15 }) more than 0.15 above the ground, highest \(up.max() ?? 0)") }
        trace("before"); flight("before anybody looks up"); city.run(0.6); flight("a second before"); trace("falling")
        while (city.frame.fantasy.meteors.first { $0.plotID == id }?.fall ?? 1) < 0.85 { city.beat() }
        let ball = city.frame.fantasy.meteors.first { $0.plotID == id }.map { CityWorldDirector.meteorPosition(site: $0.site, fall: $0.fall ?? 1) }!, runner = (0..<city.world.store.rows).filter { c.flags[$0].contains(.alive) && c.posture[$0] == .running }.min { far($0) < far($1) }.map { SIMD3(c.place[$0].x, c.place[$0].y, c.height[$0]) } ?? site
        try shoot("1-falling", (SIMD3(Float(ball.x), Float(ball.y), Float(ball.z) + site.z) + runner) / 2, [4, 6]); try shoot("1-falling-people", runner)
        while city.landed.isEmpty { city.beat() }; city.run(0.2); trace("impact"); lying("0.2 s after"); let spot = fallen(); try shoot("2-impact", site); try shoot("2-impact-people", spot)
        city.run(0.3); lying("0.5 s after"); try shoot("2-impact-people-later", spot); city.run(1.2); flight("two seconds after"); lying("two seconds after"); trace("two seconds"); try shoot("3-two-seconds", site); try shoot("3-two-seconds-people", fallen())
        // The flames it leaves, at their largest within the next seconds.
        var burnt = false; for k in 0..<18 { let fires = CityEngineFeed.perils(city.input()).filter { $0.kind == .fire }; print("DISASTER \(fires.count) fires at \(city.t), \(city.frame.directives.world.fires.count) in the world, \(fires.map(\.reach).max() ?? 0)")
            func warm(_ p: Peril) -> Int { (0..<city.world.store.rows).count { c.flags[$0].contains(.alive) && c.posture[$0] != .working && simd_distance(c.place[$0], SIMD2(p.at.x, p.at.y)) < 8 } }
            if !burnt, k > 2, let f = fires.max(by: { warm($0) < warm($1) }) { burnt = true; try shoot("5-fire", f.at) }; city.run(1) }
        trace("twenty seconds"); try shoot("4-twenty-seconds", fallen())
        for k in 0..<60 { if k == 20 { city.leased = city.busy.first; city.end([]) }
            let told = CityEngineFeed.perils(city.input()); guard let s = told.first(where: { if case .saucer = $0.kind { true } else { false } }) else { city.run(1); continue }
            var hull = s, was = s; repeat { was = hull; city.run(0.5); hull = CityEngineFeed.perils(city.input()).first { if case .saucer = $0.kind { true } else { false } } ?? hull } while simd_distance(hull.at, was.at) > 0.05
            // Passers-by are put beneath it, before its light goes on.
            let spot = SIMD2(hull.at.x, hull.at.y), all = (0..<city.world.store.rows).filter { c.flags[$0].contains(.alive) && c.posture[$0] == .walking && !RoofView.isUp(c.goal[$0]) && c.home[$0] != Store.none }.sorted { simd_distance(c.place[$0], spot) < simd_distance(c.place[$1], spot) }.prefix(16)
            var open: [SIMD3<Float>] = []; for n in 0..<200 where open.count < all.count { let a = Float(n) * 2.4, q = spot + SIMD2(cos(a), sin(a)) * (0.3 + Float(n) * 0.014), g = city.world.frame.ground, k = g.node(g.cellOf(q), hull.at.z)
                if k >= 0, g.clearance(q, Float(g.z[k])).d > 0.2, open.allSatisfy({ simd_distance(SIMD2($0.x, $0.y), q) > 0.4 }) { open.append(SIMD3(q.x, q.y, Float(g.z[k]))) } }
            for (i, q) in zip(all, open) { c.place[i] = SIMD2(q.x, q.y); c.height[i] = q.z }
            func say() { print("DISASTER saucer at \(city.t), \(hull.kind): " + all.map { "\(c.posture[$0]) \(simd_distance(c.place[$0], spot)) up \(c.height[$0] - hull.at.z) health \(c.health[$0])" }.joined(separator: "; ")) }
            city.run(0.1); say(); try shoot("6-saucer", hull.at); for _ in 0..<60 { if hull.kind == .saucer(beam: true) { break }; city.run(0.1); hull = CityEngineFeed.perils(city.input()).first { if case .saucer = $0.kind { true } else { false } } ?? hull }
            city.run(0.4); say(); try shoot("7-saucer-light", hull.at); city.run(1); say(); try shoot("7-saucer-later", hull.at); city.run(3); say(); try shoot("7-saucer-4", hull.at)
            return }
        XCTFail("no saucer")
    }
}
