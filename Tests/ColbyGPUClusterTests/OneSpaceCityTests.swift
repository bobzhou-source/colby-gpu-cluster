import AppKit
import os
@testable import VoxelEngine
@testable import WorldSim
import XCTest
import simd
@testable import ColbyGPUCluster

/// The real city with its traffic and its people in one space.
@MainActor final class OneSpaceCityTests: XCTestCase {
    /// The city as the app runs it, with a clock turned by hand: traffic hears where people stand, people hear where the cars are.
    private final class City { let scape: CityScape, paths: CitySceneStaticPaths, old = CityWorldSimulation(), start: Date, snapshot: ClusterSnapshot, isLive: Bool; var sample: CityPalette.Sample
        let feeder: EngineFeeder, clock = OSAllocatedUnfairLock(initialState: 0.0); var t = 0.0, beats = 0, showcase: CityFantasyShowcase?, density: CGFloat = 1, storm = false
        var life: SimDriver { feeder.life }
        @MainActor init(_ day: Double = 0.5) throws { let live = try? CityScenario.readSnapshot(URL(fileURLWithPath: "/tmp/cgc-live-snap.json")); snapshot = live ?? CityScenario.fixture(.colby, date: SmallCity.now); isLive = live != nil
            scape = CityScape.build(snapshot: snapshot); paths = CitySceneStaticPaths(scape: scape); start = snapshot.generatedAt + (Double(ProcessInfo.processInfo.environment["CGC_ONE_START"] ?? "") ?? 0); sample = CityPalette.frame(date: start, demo: false, dayFraction: day).sample
            feeder = EngineFeeder(clock: { [clock] in clock.withLock { $0 } }); old.reconcile(scape: scape, date: start, reduceMotion: false, observation: snapshot.fixtureObservation()) }
        @MainActor func frame() -> CityFrameState { old.frame(scape: scape, staticPaths: paths, date: start + t, band: .street, reduceMotion: false, moodOverride: storm ? old.mood.withWeatherTier(.storm) : nil, sample: sample, fantasyShowcase: showcase, demo: true) }
        @MainActor func tell() { old.watch(life.road); feeder.step(input()) }
        @MainActor func setDay(_ d: Double) { sample = CityPalette.frame(date: start, demo: false, dayFraction: d).sample }
        @MainActor func input() -> CityEngineFeed.Input { .init(scape: scape, paths: paths, frame: frame(), sample: sample, stages: old.stages, date: start + t, density: density, pulse: nil) }
        /// A thirtieth of a second. The traffic is told about twelve times a second.
        @MainActor func beat() { t += 1.0 / 30; beats += 1; let now = t; clock.withLock { $0 = now }; if beats % 5 == 0 || beats % 5 == 2 { tell() }; life.catchUp() }
        @MainActor func open() throws -> CrowdWorld { tell(); life.show(); life.catchUp()
            return try XCTUnwrap(Mirror(reflecting: life).children.first { $0.label == "world" }?.value as? CrowdWorld) } }

    /// On a straight a car goes where it points: five minutes of an ordinary day, and ten seconds after nobody looked for twenty, which is how the films begin.
    /// A bend and the second after it are left out.
    func testCarsPointWhereTheyGo() throws {
        for (name, rate, from, frames) in [("a day", 12, 0.0, 3600), ("after a pause", 30, 20.1, 300)] {
            let city = try City(); _ = city.frame(); var last: [String: CGPoint] = [:], ways: [String: [CGVector]] = [:], looks = 0, went: CGFloat = 0, wrong: [String: (looks: Int, worst: Double, text: String)] = [:], cars = Set<String>()
            for n in 0..<frames { city.t = from + Double(n) / Double(rate); let f = city.frame().vehicles
                for c in f.commuteByPlotID.values.joined() + f.ambient + f.queue { if case .ferry = c.kind { continue }
                    let p = CGPoint(x: c.x, y: c.y), was = last[c.id]; last[c.id] = p; guard let was else { continue }
                    let d = CGVector(dx: p.x - was.x, dy: p.y - was.y), far = hypot(d.dx, d.dy); if far >= 3 { ways[c.id] = nil }; guard far > 0.005, far < 3 else { continue }
                    went += far; cars.insert(c.id); let way = CGVector(dx: d.dx / far, dy: d.dy / far); ways[c.id, default: []].append(way); if ways[c.id]!.count > rate { ways[c.id]!.removeFirst() }
                    guard ways[c.id]!.count == rate, ways[c.id]!.allSatisfy({ $0.dx * way.dx + $0.dy * way.dy > 0.9998 }) else { continue }
                    // Backing out of a bay is straight too.
                    let h = c.voxelHeading.direction, off = acos(min(1, abs(h.dx * way.dx + h.dy * way.dy))) * 180 / .pi; looks += 1
                    if off > 20 { let w = wrong[c.id] ?? (0, 0, ""); wrong[c.id] = (w.looks + 1, max(w.worst, off), off > w.worst ? "at \(p) after \(city.t) s, going \(way), pointing \(h), at \(far * CGFloat(rate)) a second" : w.text) } } }
            print("ONE headings, \(name): \(cars.count) cars went \(Int(went)), \(looks) looks on straights, \(wrong.values.reduce(0) { $0 + $1.looks }) sideways by \(wrong.count) cars")
            for (id, w) in wrong.sorted(by: { $0.key < $1.key }) { print("ONE sideways \(id) \(w.looks) looks, \(w.worst) degrees \(w.text)") }
            XCTAssertGreaterThan(looks, 500, name); XCTAssertEqual(wrong.count, 0, "\(name): cars that do not point where they go: \(wrong.keys.sorted())") }
    }

    /// Ten minutes of an ordinary day.
    func testNobodyIsInsideACar() throws {
        let city = try City(), feed = CityEngineFeed(), solids = SolidWorld(), first = city.input(); solids.apply(feed.update(first)); let ground = CityEngineFeed.ground(first), truth = CityEngineFeed.truth(first)
        let w = CrowdWorld(solids: solids, low: ground.low, high: ground.high, streets: ground.streets, seed: ground.seed, threads: 2), c = w.store.columns; w.drive(feed.movers, over: 0); w.step(.init(truth: truth))
        // The same traffic with nobody about, for comparison.
        let alone = try City(), calm = CityEngineFeed(); var free: Float = 0, before: [InstanceID: SIMD3<Float>] = [:]
        func beat(_ n: Int) { alone.t = city.t + 1.0 / 30; if n % 5 == 0 { _ = calm.update(alone.input()) }
            city.t += 1.0 / 30; if n % 5 == 0 || n % 5 == 2 { let road = w.road; city.old.watch(road); feed.road = road; let changes = feed.update(city.input()); for u in solids.uncut(about: changes) { u.cut() }; solids.apply(changes); w.drive(feed.movers, over: 1.0 / 12) }
            solids.tick(); w.step(.init(truth: truth)) }
        var worst: Float = 0, inside = 0, looks = 0, met = 0, stood: [InstanceID: Int] = [:], longest = 0, found = "", went: Float = 0, waited = 0, causes: [String: Int] = [:], d0: [InstanceID: Bool] = [:], cars = Set<InstanceID>(), last: [InstanceID: SIMD3<Float>] = [:], who = ""
        // Of the cars on their way: how long each has stood with people in front of it, the longest of it, and how many such cars a look finds.
        var held: [InstanceID: Int] = [:], most: [InstanceID: (looks: Int, text: String)] = [:], stuck = 0, away = Set<InstanceID>(), idle = 0
        let people = w.population
        for n in 0..<18_000 { beat(n); if n == 60 { XCTAssertGreaterThan(w.movers.count, 0) }
            for case let .edit(id, e) in w.events { XCTFail("the quiet city was damaged at \(n): \(id) \(e)") }
            guard n % 10 == 0, n > 60 else { continue }; looks += 1
            for k in 0..<w.movers.count { let b = w.movers.bodies[k]; guard b.isCar, !b.isStill else { continue }
                cars.insert(b.id); if let was = last[b.id] { let d = simd_distance(was, b.at); if d < 3 { went += d }; d0[b.id] = d < 0.01; stood[b.id] = d < 0.01 ? stood[b.id, default: 0] + 1 : 0; if stood[b.id]! > longest { longest = stood[b.id]!; who = "\(b.at) blocked \(b.isBlocked)" } }; last[b.id] = b.at
                if d0[b.id] == false { away.insert(b.id) }
                held[b.id] = d0[b.id] == true && b.isBlocked && away.contains(b.id) ? held[b.id, default: 0] + 1 : 0; if held[b.id]! > 0 { stuck += 1 } else if d0[b.id] == true, b.isBlocked { idle += 1 }
                if held[b.id]! > most[b.id]?.looks ?? 0 { most[b.id] = (held[b.id]!, "\(b.kind) at \(Int(b.at.x)) \(Int(b.at.y)) until \(n / 30) wants \(b.wants) way \(b.way)") }
                if b.isBlocked { met += 1; waited = max(waited, Int(b.waited) / 30)
                    var i = -1, near: Float = 1; for j in 0..<w.store.rows where c.flags[j].contains(.alive) && c.posture[j] != .working { let l = simd_distance_squared(c.place[j], b.stop); if l < near { near = l; i = j } }
                    if i >= 0 { let s = simd_length(c.velocity[i]) < 0.1; causes["\(c.posture[i])\(c.flags[i].contains(.lingering) ? " lingering" : "")\(s ? " still" : "")\(d0[b.id] == true ? ", car stands" : "")\(held[b.id]! > 180 ? " over a minute at \(Int(b.at.x)) \(Int(b.at.y)), \(c.kind[i]), flags \(c.flags[i].rawValue)" : "")", default: 0] += 1 } } }
            for m in calm.movers where !m.isStill && (m.kind == .car || m.kind == .truck) { if let was = before[m.id] { let d = simd_distance(was, m.at); if d < 3 { free += d } }; before[m.id] = m.at }
            for i in 0..<w.store.rows where c.flags[i].contains(.alive) && c.posture[i] != .working && c.kind[i] != .debris { let p = c.place[i]
                w.movers.view.near(p) { k in let b = w.movers.bodies[k]; guard b.isCar, b.meets(c.height[i]) else { return }
                    let o = b.half - simd_abs(b.local(p)), deep = min(o.x, o.y); if deep > 0.02 { inside += 1; if deep > worst { worst = deep; found += ("\ninside by \(deep) at \(n): \(c.kind[i]) \(c.posture[i]) \(b.kind) still \(b.isStill) speed \(simd_length(b.velocity)) at \(p)") } } } } }
        let news = "ONE ten minutes: \(cars.count) cars went \(went), \(free) with nobody about, waited at most \(waited) s for people \(causes), longest stand \(longest / 3) s \(who), blocked \(met) of \(looks) looks, \(inside) times inside, worst \(worst); \(w.population) of \(people) people; \(w.movers.tally)"; print(news)
        let waits = most.values.sorted { ($0.looks, $0.text) > ($1.looks, $1.text) }; print("ONE held by people: \(stuck) stands in \(looks) looks of cars on their way, \(idle) of cars that never drove; over 60 s \(waits.filter { $0.looks > 180 }.count) cars; longest \(waits.prefix(8).map { "\($0.looks / 3) s \($0.text)" })")
        // Not a share of the free distance alone: that punishes traffic for flowing better with nobody about. So half of it, and a floor
        // 10 % below the 22007 that the cars of eb9d816 drove among the same people. That floor is a number of the fixture city: a live one has
        // other cars and other ways, and its cars drive less than the fixture's even with nobody about. On average no more than 18 cars may be held.
        XCTAssertGreaterThan(went, free * 0.5, news); if !city.isLive { XCTAssertGreaterThan(went, 22_007 * 0.9, news) }; XCTAssertLessThanOrEqual(Double(stuck) / Double(looks), 18, news); XCTAssertEqual(inside, 0, found); XCTAssertEqual(w.population, people)
        // What it costs: in turns of a second with everything that moves and without, first on an ordinary day, then with a horde about.
        for horde in [0, 300] { var ms: [[Double]] = [[], []]
            for k in 0..<horde { let s = ground.streets[k % ground.streets.count]; w.spawn(.zombie, near: s, spread: 8) }
            for n in 0..<3600 { let off = n / 30 & 1, cars = off == 1 ? [] : feed.movers; if n % 3 == 0 { w.drive(cars, over: 0.1) }; let t = ContinuousClock().measure { w.step(.init(truth: truth)) }; if n % 30 > 3 { ms[off].append(Double(t.components.attoseconds) * 1e-15) } }
            let m = ms.map { $0.sorted() }; func at(_ a: [Double], _ q: Double) -> String { String(format: "%.2f", a[Int(Double(a.count) * q)]) }
            print("ONE cost, \(w.life.tally.horde) of the horde, \(w.movers.count) movers or none: median \(at(m[0], 0.5)) or \(at(m[1], 0.5)) ms, p95 \(at(m[0], 0.95)) or \(at(m[1], 0.95)), mean \(m[0].reduce(0, +) / Double(m[0].count)) or \(m[1].reduce(0, +) / Double(m[1].count)); \(w.movers.tally)") }
    }

    /// TEST SCENARIO, NOT CLUSTER DATA. Pictures: a street of an ordinary day, a car that an outbreak invented here has caught, a giant called for the picture.
    func testPicturesOfOneSpace() throws {
        guard let folder = ProcessInfo.processInfo.environment["CGC_ONE_OUT"] else { throw XCTSkip("a scenario for pictures; set CGC_ONE_OUT") }
        setvbuf(stdout, nil, _IOLBF, 0)
        let out = URL(fileURLWithPath: folder), parts = Set((ProcessInfo.processInfo.environment["CGC_ONE_PARTS"] ?? "street,car,giant").split(separator: ",").map(String.init)), stage = try XCTUnwrap(CityEngine().flatMap { EngineStage($0) }, "needs an Apple GPU")
        let size = CGSize(width: 920, height: 620), scale: CGFloat = 2
        func shot(_ city: City, _ p: SIMD3<Float>, _ zoom: CGFloat, _ name: String, _ note: String, lift: CGFloat = 0) throws {
            city.density = zoom * scale; city.tell(); stage.apply(city.feeder.take())
            let flat = IsoProjection.project(CGFloat(p.x), CGFloat(p.y)), camera = CityCamera(scale: zoom, translation: CGSize(width: size.width / 2 - flat.x * zoom, height: size.height / 2 - flat.y * zoom - lift))
            let key = CityBaseRenderKey.make(geometrySignature: CityScape.geometrySignature(of: city.snapshot), viewport: size, displayScale: scale, paletteBucket: 0, camera: camera, band: ZoomBand(scale: zoom), content: CityBaseLayerPolicy.contentBounds(staticPaths: city.paths))
            var request = CityGroundPlateRequest(scape: city.scape, staticPaths: city.paths, sample: city.sample, key: key, cameraScale: zoom); request.unlit = true
            let scene = EngineScene(frame: city.frame(), date: city.start + city.t, colors: .init(key: 0, sample: city.sample), skySample: city.sample, stages: city.old.stages, scape: city.scape, paths: city.paths, palette: AppTheme.graphite.palette,
                                    ground: try XCTUnwrap(CityGroundPlate.render(request)), camera: camera, band: ZoomBand(scale: zoom), viewport: size, scale: scale, selected: nil, tip: nil)
            var image: CGImage?; for _ in 0..<12 { image = stage.image(scene, time: city.t); usleep(40_000) }
            let picture = try XCTUnwrap(image); try CityRenderHarness.save(note.isEmpty ? picture : BattleCityTests.stamped(picture, note), to: out.appendingPathComponent(name + ".png")) }

        let city = try City(); city.feeder.populate(stage.world); let w = try city.open(); for _ in 0..<300 { city.beat() }
        let c = w.store.columns
        /// How many people are near each car on its way.
        func crowded(_ k: Int, _ r: Float) -> Int { let b = w.movers.bodies[k]; return (0..<w.store.rows).reduce(0) { $0 + (c.flags[$1].contains(.alive) && c.posture[$1] != .working && simd_distance(c.place[$1], SIMD2(b.at.x, b.at.y)) < r ? 1 : 0) } }
        func moving() -> [Int] { (0..<w.movers.count).filter { w.movers.bodies[$0].kind == .car && !w.movers.bodies[$0].isStill } }
        // From where the camera looks, nothing may stand before a car: neither roof nor bridge.
        let eye = SIMD3<Float>(1, 1, Float(2 * IsoProjection.fy / IsoProjection.fz))
        func isSeen(_ b: Movers.Body) -> Bool { [SIMD2<Float>(0, 0), [0.8, 0], [-0.8, 0]].allSatisfy { m in let q = b.world(b.half * m), p = SIMD3(q.x, q.y, b.at.z + 0.5); return w.frame.solids.trace(from: p + eye * 0.2, to: p + eye * 60) == nil } }
        func pointSeen(_ x: Float, _ y: Float, _ z: Float) -> Bool { let p = SIMD3(x, y, z); return w.frame.solids.trace(from: p + eye * 0.2, to: p + eye * 60) == nil }
        // A car held by the horde should show it: someone at a window and several of the crowd in plain sight.
        func hordeSeen(_ b: Movers.Body) -> Bool {
            guard (0..<Windows.most).contains(where: { let s = w.windows.slots[$0]; return s.car == b.id && s.isBusy }) else { return false }
            var shown = 0
            for i in 0..<w.store.rows where c.flags[i].contains(.alive) && c.posture[i] != .working {
                if simd_distance(c.place[i], SIMD2(b.at.x, b.at.y)) < 9, pointSeen(c.place[i].x, c.place[i].y, c.height[i] + 0.35) { shown += 1; if shown >= 4 { return true } } }
            return false }
        // How many people and vehicles stand within `r` of a car: a road busy at this time of day.
        func busy(_ k: Int, _ r: Float) -> Int { let b = w.movers.bodies[k]; return crowded(k, r) + (0..<w.movers.count).reduce(0) { $0 + (w.movers.bodies[$1].kind == .car && simd_distance(SIMD2(w.movers.bodies[$1].at.x, w.movers.bodies[$1].at.y), SIMD2(b.at.x, b.at.y)) < r ? 1 : 0) } }
        if parts.contains("street") { var best = 0, seen = 0
            for n in 0..<2400 { city.beat(); guard n % 30 == 0 else { continue }
                for k in moving() { let b = w.movers.bodies[k], near = busy(k, 12); if near > best + 1, isSeen(b), seen < 8 { best = near; seen += 1; print("ONE street \(near) people and cars at \(b.at)"); try shot(city, b.at, 15, "street-\(seen)", ""); break } } } }
        if parts.contains("night") { city.setDay(0.93); var best = 0, seen = 0
            for n in 0..<1800 where seen < 3 { city.beat(); guard n % 30 == 0 else { continue }
                for k in moving() { let b = w.movers.bodies[k], near = busy(k, 12); if near > best + 1, isSeen(b) { best = near; seen += 1; print("ONE night street \(near) at \(b.at)"); try shot(city, b.at, 15, "night-\(seen)", ""); break } } } }
        if parts.contains("car") { let note = "TEST SCENARIO: this outbreak is invented"
            // Zombies on the road ahead of a few cars.
            let picked = moving().sorted { crowded($0, 14) > crowded($1, 14) }.prefix(5).map { w.movers.bodies[$0] }
            for b in picked { let p = b.world([b.half.x + 5, 0]); print("ONE outbreak ahead of a \(b.kind) at \(b.at)"); city.life.play(.outbreak(at: [p.x, p.y, b.at.z], count: 45)) }
            var taken: [String: Int] = [:], shown: [String: Set<InstanceID>] = [:]
            for n in 0..<4500 where taken["dragged", default: 0] < 3 || taken["held", default: 0] < 2 || taken["tipped"] == nil && n < 3000 { city.beat()
                func take(_ name: String, _ b: Movers.Body, _ zoom: CGFloat = 22) throws { guard taken[name, default: 0] < 3, isSeen(b), shown[name, default: []].insert(b.id).inserted else { return }
                    // Let what flew apart land before the picture is taken.
                    var live = b
                    if name == "held" || name == "ridden" { for _ in 0..<18 { city.beat(); guard let k = w.movers.index(b.id) else { break }; live = w.movers.bodies[k]; if name == "held" ? live.held <= 40 : !(live.riders.0.row >= 0 && live.riders.0.clock > 40) { break } } }
                    taken[name, default: 0] += 1; print("ONE \(name) at \(city.t)"); try shot(city, live.at, zoom, "\(name)-\(taken[name]!)", note) }
                for k in 0..<Windows.most { let s = w.windows.slots[k]; guard s.car != 0, let m = w.movers.index(s.car) else { continue }; let b = w.movers.bodies[m]
                    if s.stage == .hauling, s.fists > 0, s.out.x + s.out.y > 0, 84...100 ~= s.work { try take("dragged", b) } }
                if n % 20 == 0 { for m in 0..<w.movers.count { let b = w.movers.bodies[m]; if b.wear.isTipped { try take("tipped", b) } else if b.riders.0.row >= 0, b.riders.0.clock > 40 { let i = Int(b.riders.0.row); if n % 100 == 0 { print("ONE rider \(c.posture[i]) at \(c.place[i]) \(c.height[i]) on \(b.kind) at \(b.at)") }; try take("ridden", b) } else if b.held > 40, b.horde > 6, hordeSeen(b) { try take("held", b) } } }
                if n % 900 == 0 { print("ONE \(Int(city.t)) s: \(w.movers.tally) \(w.windows.tally), stops \(city.life.road.stops.count), worn \(city.life.road.cars.count)") } }
            print("ONE \(taken) \(w.movers.tally) \(w.windows.tally)"); XCTAssertGreaterThan(taken["dragged", default: 0], 0) }
        if parts.contains("giant") {
            // TEST SCENARIO: a hot machine's telemetry lures the real kaiju, who walks across the city to it.
            func heat(_ node: ClusterNode) { let now = city.start + city.t, d = GPUDeviceTelemetry(index: 0, name: "H200", utilizationPercent: 94, memoryUsedMiB: 8_000, memoryTotalMiB: 80_000, powerDrawWatts: 650, temperatureCelsius: 94, powerLimitWatts: 700)
                city.old.reconcile(scape: city.scape, date: now, reduceMotion: false, observation: WorldObservation(snapshot: city.snapshot, telemetry: GPUTelemetrySnapshot(sampledAt: now, nodes: [node.name: .init(name: node.name, devices: [d])]))) }
            func giantSeen(_ b: Movers.Body) -> Bool { [SIMD2<Float>(0, 0), [2, 0], [-2, 0], [0, 2], [0, -2]].allSatisfy { m in let q = SIMD2(b.at.x, b.at.y) + m, p = SIMD3(q.x, q.y, b.at.z + 1); return w.frame.solids.trace(from: p + eye * 0.2, to: p + eye * 90) == nil } }
            // The kaiju starts at home; lure him to the machine farthest from there, through the city.
            city.beat()
            guard let start = (0..<w.movers.count).first(where: { w.movers.bodies[$0].kind == .foot }).map({ w.movers.bodies[$0].at }) else { return XCTFail("no giant to follow") }
            let plots = Dictionary(city.scape.plots.map { ($0.node.name, $0.footprint) }, uniquingKeysWith: { a, _ in a })
            let nodes = city.snapshot.nodes.filter { $0.kind != .cpu }
            func reach(_ node: ClusterNode) -> Float { guard let f = plots[node.name] else { return 0 }; return simd_distance(SIMD2(Float(f.midX), Float(f.midY)), SIMD2(start.x, start.y)) }
            guard let node = nodes.max(by: { reach($0) < reach($1) }) ?? nodes.first ?? city.snapshot.nodes.first else { return XCTFail("no node for the lure") }
            heat(node); var seen = 0, was = w.movers.tally.crushed, last = start, lastBeat = 0, rainShot = false, fired = false
            for n in 0..<7200 where seen < 4 {
                if n % 240 == 0 { heat(node) }
                city.beat()
                guard let k = (0..<w.movers.count).first(where: { w.movers.bodies[$0].kind == .foot }) else { continue }
                let b = w.movers.bodies[k]
                if n % 120 == 60 { let p = b.world([8, 0]); city.life.play(.outbreak(at: [p.x, p.y, b.at.z], count: 50)) }
                if !fired, simd_length(b.velocity) > 0.5 { fired = true; city.life.play(.soldiers(at: b.at - SIMD3(b.heading.x, b.heading.y, 0) * 10, facing: b.heading, count: 16)) }
                let moved = simd_distance(b.at, last) > 0.6 || w.movers.tally.crushed > was || n - lastBeat >= 150
                if n - lastBeat < 8 || !moved { continue }
                var cars = 0, people = 0, aircraft = 0
                for j in 0..<w.movers.count { let o = w.movers.bodies[j], d = simd_distance(SIMD2(o.at.x, o.at.y), SIMD2(b.at.x, b.at.y)); if o.kind == .car, d < 22 { cars += 1 }; if o.kind == .aircraft, d < 8 { aircraft += 1 } }
                for j in 0..<w.store.rows where c.flags[j].contains(.alive) && c.posture[j] != .working { if simd_distance(c.place[j], SIMD2(b.at.x, b.at.y)) < 16 { people += 1 } }
                let seenNow = giantSeen(b), good = people >= 8 && aircraft == 0 && seenNow && (cars >= 1 || people >= 30)
                if n % 300 == 0 { print("ONE giant probe n \(n) at \(b.at) v \(simd_length(b.velocity)): cars \(cars) people \(people) aircraft \(aircraft) seen \(seenNow) good \(good), \(w.movers.tally)") }
                let clear = seen < 3 && good && (w.movers.tally.crushed > was || n - lastBeat >= 150)
                if clear || (!rainShot && seen == 3 && good) {
                    if seen == 3 { city.storm = true; rainShot = true }
                    seen += 1; was = w.movers.tally.crushed; last = b.at; lastBeat = n
                    print("ONE giant at \(b.at) speed \(simd_length(b.velocity)), cars \(cars) people \(people) aircraft \(aircraft), \(w.movers.tally), rain \(city.storm)")
                    try shot(city, b.at, 1.7, "giant-\(seen)", "TEST SCENARIO: this hot machine, giant and outbreak are called for the picture", lift: -220)
                    if seen == 3 { city.storm = false } } }
            print("ONE giant shots \(seen), \(w.movers.tally)"); XCTAssertGreaterThan(seen, 0); if parts.contains("car") { XCTAssertGreaterThan(w.movers.tally.mended, 0) } }
    }
}
