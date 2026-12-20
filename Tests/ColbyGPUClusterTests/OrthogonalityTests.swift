import Foundation
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class OrthogonalityTests: XCTestCase {
    func testW43PresenceLipschitz() {
        let node = ClusterNode(name: "n1", gres: [], state: "ALLOC", status: .busy, stateLabel: "Running", jobs: [])
        var prior = SlotEvidence()
        for i in 0...100 {
            let x = Double(i) / 100
            let device = GPUDeviceTelemetry(index: 0, name: "A100", utilizationPercent: 100 * x, clockMHz: 700,
                clockMaxMHz: 1000, throttleMask: 4, nvlinkTxBps: 25e9 * x, pcieRxBps: 12e9 * x,
                apps: [.init(archetype: .serve, usedMiB: 100 * x), .init(archetype: .eval, usedMiB: 100 * (1 - x))])
            let e = SlotEvidence(device: device, host: nil, node: node, job: nil, lease: nil, successor: false,
                                 multiHost: false, slots: 1, stale: false, since: { _ in 0 })
            XCTAssertNil(e.vault); XCTAssertEqual(e.serve!, x, accuracy: 1e-9)
            XCTAssertLessThanOrEqual(abs(e.sync! - (prior.sync ?? 0)), 0.05)
            XCTAssertLessThanOrEqual(abs(e.throttle! - (prior.throttle ?? 0)), 0.05)
            prior = e
        }
        XCTAssertGreaterThan(prior.throttle!, 0.9)
    }
    /// This is a source of scheduler observations, not a second simulation. Even the
    /// time-compressed shots go through the normal fixed-step and placement paths.
    @MainActor private final class City {
        let start: Date, slot: Int
        let sim = CityWorldSimulation()
        let paths: CitySceneStaticPaths
        var census: ClusterSnapshot
        var scape: CityScape
        var subject: CityPlot { scape.plots.first { $0.node.name == host && $0.gpuIndex == slot }! }
        let host: String
        var date: Date, palette: CityPaletteFrame
        var day: Double? = 0.55
        init(colby: Bool = false, vacant: Bool = false, down: Bool = false, rtx: Bool = false,
             start: Date = Date(timeIntervalSince1970: 1_788_998_400)) throws {
            self.start = start
            slot = rtx ? 3 : 1
            date = start
            palette = CityPalette.frame(date: start, demo: false, dayFraction: 0.55)
            let host = rtx ? "n16" : colby ? "n7" : "n1"; self.host = host
            var prior: ClusterSnapshot?
            census = try colby ? CityScenario.healthySnapshot(CityScenario.fixture(.colby, date: start))
                : CityScenario.replay(down ? "drained" : vacant ? "free" : "allocated", at: start, prior: &prior, ledger: sim.siteLedger)
            if rtx { census = CityScenario.fixture(.colby, date: start) }
            else if !colby { census = .init(generatedAt: start, nodes: [census.nodes[0]], pending: []) }
            census.pending = []
            scape = CityScape.build(snapshot: census)
            paths = CitySceneStaticPaths(scape: scape, subjectPlots: Set(scape.plots.filter { $0.node.name == host }.map(\.id)))
        }
        func publish(_ time: Double, busy: Double = 0.55, heat: Double? = 0.2, watts: Double? = nil, queue: Double = 0,
                     memory: Double = 0, temperature: Double = 38,
                     duty: Double? = 0.1, wear: Double? = 0, idle: Double? = nil, outage: Double? = nil) {
            date = start + time
            census.generatedAt = date
            census.queue10m = queue
            let i = census.nodes.firstIndex { $0.name == host }!
            census.nodes[i].trend = .init(duty30m: 0.52, duty3d: duty, wear24h: wear, thermal30m: heat,
                                           downSince: outage.map { date - $0 })
            census.nodes[i].lastJobEnd = idle.map { date - $0 }
            let sample = GPUDeviceTelemetry(index: slot - 1, name: host, utilizationPercent: busy * 100,
                memoryUsedMiB: (memory * 98_304).rounded(), memoryTotalMiB: 98_304, powerDrawWatts: watts, temperatureCelsius: temperature)
            let readings = GPUTelemetrySnapshot(sampledAt: date, nodes: [host: .init(name: host, devices: [sample])])
            census.telemetry = readings
            scape = scape.updatingActivity(from: census)
            sim.reconcile(scape: scape, date: date, reduceMotion: false, observation: .init(snapshot: census, telemetry: readings))
        }
        @discardableResult func frame(_ time: Double) -> CityFrameState {
            date = start + time
            palette = CityPalette.frame(date: date, demo: false, dayFraction: day)
            return sim.frame(scape: scape, staticPaths: paths, date: date, band: .street, reduceMotion: false, sample: palette.sample)
        }
        var site: SiteState { sim.worldState.plots[subject.id]! }
        func hold(until t: Int, duty: Double? = 0.1, wear: Double = 0, heat: Double = 0.2, busy: Double = 0.55) {
            for k in stride(from: 0, through: t, by: 20) {
                publish(Double(k), busy: busy, heat: heat, duty: duty, wear: wear)
                frame(Double(k))
            }
        }
    }

    private struct Readout {
        let lit, rooms, outside, trees, soot, floors, scorch: Int
        let haze: Double, glow: Float, sky: WeatherTier, plume: CityWeatherFX.ExhaustHeat?
        @MainActor init(_ city: City, _ frame: CityFrameState) {
            let id = city.subject.id, state = city.site, p = state.pressure
            let plan = frame.buildingPlans[.init(plotID: id, slot: 0)]
            let fill = frame.directives.sites[id]?.economy.panes?.share ?? 0
            let mask = RoomEmissionMask(plan: plan, powered: true, light: .night, busy: Float(fill))
            lit = mask.litCount; rooms = plan?.rooms.count ?? 0
            // A visitor remains outside while walking to their activity. The
            // activity pose itself is published only after they reach the seat.
            outside = frame.agents.count { a in
                a.plotID == id && a.leisureVisit && !a.shelteredIndoors && a.archetype != .corgi && a.opacity > 0
            }
            haze = CityWeatherFX.Exhaust(thermal: p.thermal)?.shimmer ?? 0
            glow = CityWeatherFX.warmGlow(thermal: p.thermal, night: 1, at: .init(x: 0, y: 0, z: 0))?.intensity ?? 0
            plume = CityWeatherFX.Exhaust(thermal: p.thermal)?.heat
            sky = frame.directives.world.sky.tier
            floors = Int(state.massing); soot = Int(state.soot)
            trees = CitySiteSuccession.trees(for: city.subject, green: city.sim.sites[id]?.green ?? 0).count
            let field = frame.directives.world.field
            scorch = field.cells(in: city.subject.footprint).reduce(0) { max($0, Int(field.scorch[$1])) }
        }
        var channels: [String: String] {
            // Duty changes the number of physical rooms. Allocation controls
            // their lit share; compute demand controls outdoor leisure.
            ["allocation": lit == 0 ? "dark" : String(Double(lit) / Double(rooms)),
             "busy": "\(outside)", "thermal": "\(haze)/\(glow)/\(String(describing: plume))",
             "queue": "\(sky)", "duty": "\(floors)", "wear": "\(soot)", "green": "\(trees)", "downFor": "\(scorch)"]
        }
    }
    /// Curb bustle is the labor pool's break relief: residents the crew ledger has walking
    /// out of their own district, drawn on the street rather than seated in an activity.
    private func curb(_ city: City, _ frame: CityFrameState, plot: String? = nil) -> Int {
        let posts = city.sim.crewLedger.locations
        return frame.agents.count { a in
            guard case let .walking(district)? = posts[a.id], plot == nil || (district == plot && a.plotID == plot) else { return false }
            return a.activity == nil && !a.shelteredIndoors && a.opacity > 0
        }
    }

    func testCurbBustleScalesWithLife() throws {
        func samples(busy: Double, memory: Double, heat: Double) throws -> [Int] {
            let c = try City()
            var seen = [Int](), outside = 0
            // Let the crew reach steady-state traffic before sampling.
            for second in 0..<108 {
                if second.isMultiple(of: 30) { c.publish(Double(second), busy: busy, heat: heat, memory: memory) }
                let f = c.frame(Double(second))
                if second >= 36 {
                    seen.append(curb(c, f, plot: c.subject.id))
                    outside = max(outside, Readout(c, f).outside)
                }
            }
            if busy < 0.2 { XCTAssertGreaterThanOrEqual(outside, 4) }
            return seen
        }
        let busy = try samples(busy: 1, memory: 0.84, heat: 0.2)
        XCTAssertGreaterThanOrEqual(busy.count { $0 >= 2 }, 65, "\(busy)")
        XCTAssertEqual(try samples(busy: 1, memory: 0.84, heat: 0.6), busy)
        XCTAssertEqual(try samples(busy: 0.15, memory: 0.13, heat: 0.2), Array(repeating: 0, count: 72))
        let city = try City()
        city.publish(0, busy: 1, memory: 0.84)
        _ = city.frame(0)
        let district = try XCTUnwrap(city.sim.crewLedger.districts[city.subject.id])
        XCTAssertEqual(district.curb, Census.curb(district.workers, 1))
        XCTAssertGreaterThan(district.curb, 0)
        let levels = (0...100).map { Census.District(residents: 44, memory: Double($0) / 100, busy: 1).curb }
        XCTAssertEqual(levels, levels.sorted())
        for second in 0..<72 { XCTAssertLessThanOrEqual(curb(city, city.frame(Double(second))), 18) }
    }

    func testOneDriverPerChannel() throws {
        func run(_ driver: String, changed: Bool) throws -> Readout {
            let city = try City(vacant: driver == "green", down: driver == "downFor")
            let key = changed ? driver : ""
            for second in stride(from: 0, through: 600, by: 20) {
                let watts: Double? = driver == "power" ? (changed ? 300 : 60) : driver == "utilFixedPower" ? 300 : nil
                let busy = driver == "utilFixedPower" ? (changed ? 1.0 : 0.05) : driver == "duty" ? 0 : key == "busy" ? 0.05 : 0.55
                city.publish(Double(second), busy: busy, heat: watts != nil ? nil : key == "thermal" ? 0.68 : 0.2,
                             watts: watts, queue: key == "queue" ? 0.5 : 0,
                             duty: key == "duty" ? 0.9 : 0.1, wear: key == "wear" ? 1 : 0,
                             idle: driver == "green" ? (key == "green" ? 1_209_600 : 1800) + Double(second) : nil,
                             outage: driver == "downFor" ? (key == "downFor" ? 86_400 : 8_000) + Double(second) : nil)
                city.frame(Double(second))
            }
            return Readout(city, city.frame(600))
        }
        for driver in ["busy", "thermal", "queue", "duty", "wear", "green", "downFor", "power", "utilFixedPower"] {
            let a = try run(driver, changed: false).channels, b = try run(driver, changed: true).channels
            let channel = driver == "power" ? "thermal" : driver == "utilFixedPower" ? "busy" : driver
            XCTAssertEqual(a.keys.filter { a[$0] != b[$0] }, driver == "green" ? [] : [channel], "\(driver): \(a) vs \(b)")
        }
    }
    func testBoardPowerAndTemperatureRespectThermalHistory() throws {
        var node = try XCTUnwrap(CityScenario.fixture(.colby).nodes.first { $0.name == "n16" })
        node.trend = nil
        XCTAssertEqual(SiteActivity.thermal(node, 48, watts: 322).heat, 0.50983, accuracy: 0.0001)
        XCTAssertEqual(SiteActivity.thermal(node, 75, watts: 90).heat, 0.8)
        let overdrive = SiteActivity.thermal(node, nil, watts: 800).heat
        XCTAssertGreaterThan(overdrive, 1, "θ keeps rising past the old ceiling")
        XCTAssertLessThan(overdrive, 3)
        XCTAssertEqual(SiteActivity.thermal(node, 38, watts: .nan).heat, 0.06)
        node.trend = .init(thermal30m: 0.2)
        XCTAssertEqual(SiteActivity.thermal(node, 85, watts: 550).heat, 0.2)
        node.gres = []
        node.trend = nil
        XCTAssertEqual(SiteActivity.thermal(node, 38, watts: 560).heat, 0.06)
    }
    func testAllocatedLeisureIsNeverRewilded() throws {
        let c = try City(); c.publish(0, busy: 0.05); c.frame(0)
        // Two weeks of verified scheduler history, not a two-week physics catch-up.
        let date = c.date + 1_209_600
        c.census.generatedAt = date
        c.sim.reconcile(scape: c.scape, date: date, reduceMotion: false, observation: .init(snapshot: c.census))
        XCTAssertEqual(c.sim.sites[c.subject.id]?.green, 0)
        let other = try City(); other.hold(until: 600, busy: 0.05)
        let row = Readout(other, other.frame(600))
        XCTAssertGreaterThan(row.outside, 0); XCTAssertGreaterThan(row.rooms, 0)
        XCTAssertEqual(row.lit, row.rooms); XCTAssertEqual(row.floors, 0)
    }
    func testHysteresis() throws {
        let c = try City()
        for (second, q, expected) in Self.weather {
            c.publish(second, queue: q)
            XCTAssertEqual(c.frame(second).directives.world.sky.tier, expected, "at \(second)")
        }
        let m = try City()
        for (k, item) in [(0.10,0), (0.35,1), (0.70,2), (0.55,2), (0.69,2), (0.54,1), (0.2,1), (0.19,0)].enumerated() {
            m.publish(Double(k), duty: item.0); m.frame(Double(k))
            XCTAssertEqual(Int(m.site.massingTarget), item.1, "duty=\(item.0)")
        }
    }
    // Queue observations change the target, not the current storm. Use a target above
    // the surge boundary, then verify that the slower decay holds surge before cooling off.
    static let weather: [(Double, Double, WeatherTier)] = [
        (0, 0, .calm), (1, 0.68, .calm), (121, 0.68, .surge),
        (241, 0.35, .surge), (361, 0.28, .surge), (481, 0.28, .active)
    ]
    func testWorkersOwnTheEnvelope() throws {
        let c = try City(); c.publish(0); c.frame(0); c.publish(1, duty: 0.9); c.frame(1)
        XCTAssertEqual(c.site.massing, 0)
        var f = c.frame(61)
        XCTAssertTrue(f.agents.contains { $0.activity == .scaffold && $0.plotID == c.subject.id && $0.opacity > 0 })
        let progress = c.site.massingProgress
        XCTAssertGreaterThan(progress, 0); XCTAssertLessThan(progress, 1)
        c.day = 0.01; f = c.frame(121)
        XCTAssertFalse(f.policy.permitsScaffoldWork(brownout: false))
        XCTAssertEqual(c.site.massingProgress, progress)
        c.day = 0.55; c.frame(290); XCTAssertEqual(c.site.massing, 0)
        c.frame(310); XCTAssertEqual(c.site.massing, 2)
        c.publish(311, duty: nil); c.frame(312); XCTAssertEqual(c.site.massingTarget, 2)
        c.publish(313, duty: 0.1); c.frame(400); XCTAssertEqual(c.site.massing, 2)
        c.frame(560); XCTAssertEqual(c.site.massing, 0)
    }
    func testDigestReplaysAllLayers() throws {
        func run() throws -> String {
            let c = try City(); c.hold(until: 600, duty: 0.85, wear: 0.8, heat: 0.66, busy: 0.85)
            return CityRenderBenchmark.digest(c.sim.worldState)
        }
        XCTAssertEqual(try run(), try run())
    }
    func testTrendSourcePurity() throws {
        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/ColbyGPUCluster")
        for file in try FileManager.default.contentsOfDirectory(at: src, includingPropertiesForKeys: nil) where file.pathExtension == "swift" {
            var code = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(code.contains("ClusterMood.tier(load:"), file.lastPathComponent)
            if ["ClusterSource.swift", "ClusterModels.swift"].contains(file.lastPathComponent) { continue }
            if let first = code.range(of: "struct ClusterPressure:"), let end = code.range(of: "struct SiteState:") {
                code.removeSubrange(first.lowerBound..<end.lowerBound)
            }
            XCTAssertNil(code.range(of: #"\.trend\b"#, options: .regularExpression), file.lastPathComponent)
        }
    }

    // Opt in with CITY_TREND_CAPTURE=<directory> on a Release test run. The same controller
    // and audited CoreGraphics compositor drive stills and every frame of each sequence.
    private var root: URL { URL(fileURLWithPath: ProcessInfo.processInfo.environment["CITY_TREND_CAPTURE"]!, isDirectory: true) }
    private var ground: CityBaseFrame?
    private var peakCoverage: CGFloat = 0
    private func paint(_ sim: CityWorldSimulation, _ scape: CityScape, _ paths: CitySceneStaticPaths,
                       _ frame: CityFrameState, _ date: Date, _ palette: CityPaletteFrame,
                       _ focus: CGPoint, _ scale: CGFloat, _ subjects: Set<String>, to url: URL) throws {
        let size = CGSize(width: 1024, height: 672), camera = CityCamera.centered(on: focus, scale: scale, in: size)
        let renderer = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: false, densityStages: sim.stages)
        let surface = CityRenderHarness.Surface(renderer, snapshot: sim.previousObservation!.snapshot, size: size, scale: 2)
        let request = surface.request(at: camera, palette: palette, state: frame)
        if ground?.key != request.key { ground = CityGroundPlate.render(request) }
        let sink = CitySceneHitSink(), band = ZoomBand(scale: scale)
        let (image, amount) = try CityRenderHarness.covered(renderer, frame, camera, size, surface.displayScale, subjects, subjects.isEmpty, sink) {
            CityRenderHarness.composite(renderer, date: date, frame: frame, sample: palette.sample, camera: camera,
                band: band, plate: ground, size: size, scale: 2, hitSink: sink)
        }
        peakCoverage = max(peakCoverage, amount)
        try CityRenderHarness.save(image, to: url)
    }
    private func take(_ c: City, _ f: CityFrameState, _ name: String, _ zoom: CGFloat = 7.8, _ z: CGFloat = 4) throws {
        let p = c.subject, center = p.footprint.cityCenter
        try paint(c.sim, c.scape, c.paths, f, c.date, c.palette, IsoProjection.project(center.x, center.y, z),
                  zoom, [p.id], to: root.appendingPathComponent(name + ".png"))
    }
    func testNativeEvidence() throws {
        guard let path = ProcessInfo.processInfo.environment["CITY_TREND_CAPTURE"], !path.isEmpty else { return }
        let wanted = ProcessInfo.processInfo.environment["CITY_TREND_SHOT"]?.split(separator: ",").map(String.init)
        func capture(_ part: String) -> Bool { wanted?.contains(part) ?? true }
        for folder in ["tiles", "frames/green", "frames/life", "frames/air", "frames/wear", "frames/form", "frames/sky"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        for (i, value) in [0.2, 0.6, 0.95].enumerated() where capture("air") {
            let c = try City(); c.day = 0.01
            c.publish(0, heat: value); c.frame(0)
            let f = c.frame(1), v = Readout(c, f)
            print("A16 air thermal=\(value) haze=\(v.haze) glow=\(v.glow) exhaust=\(String(describing: v.plume))")
            try take(c, f, "frames/air/\(i)", 5, 9)
        }
        for (i, value) in [0.0, 0.5, 1.0].enumerated() where capture("wear") {
            let c = try City(); c.hold(until: 400, wear: value)
            let f = c.frame(400), q = Int(c.site.soot) / 32
            print("A16 wear=\(value) soot=\(c.site.soot) bucket=\(q)")
            XCTAssertEqual(q, [0, 4, 7][i]); try take(c, f, "frames/wear/\(i)", 10.2)
        }
        if capture("life") {
            let survey = try City(); survey.publish(0, busy: 0.05); survey.frame(0)
            let seats = survey.frame(12).agents.filter { $0.plotID == survey.subject.id && !$0.shelteredIndoors && $0.activity != nil }
            let focus = try XCTUnwrap(seats.first { $0.activity == .lunchBreak || $0.activity == .picnic } ?? seats.first)
            let anchor = CGPoint(x: focus.x, y: focus.y)
            let c = try City(); c.publish(0, busy: 0.90); c.frame(0)
            var outward = 0, returned = false, k = 0
            for i in 0..<421 {
                let t = Double(i) * 0.25
                if i == 8 || i == 212 { c.publish(t, busy: i == 8 ? 0.05 : 0.90) }
                let f = c.frame(t), count = Readout(c, f).outside
                if i < 212 { outward = max(outward, count) }
                let walking = f.agents.filter { $0.leisureVisit && $0.plotID == c.subject.id }
                if i >= 212 && walking.isEmpty { returned = true }
                if i.isMultiple(of: 35) || i == 211 { print("A16 break \(i) busy=\(c.site.pressure.busy) outside=\(count) cast=\(walking.count) peak=\(outward)") }
                guard i < 212 ? i < 64 || i >= 204 || (outward < 4 && i.isMultiple(of: 2)) : !returned || i < 226 else { continue }
                try paint(c.sim, c.scape, c.paths, f, c.date, c.palette, anchor.cityProjection, 5.8, [c.subject.id],
                          to: root.appendingPathComponent(String(format: "frames/life/%03d.png", k)))
                k += 1
            }
            print("A16 break frames=\(k) outside=\(outward) returned=\(returned)")
            XCTAssertGreaterThanOrEqual(outward, 4); XCTAssertTrue(returned)
            for (name, busy) in [("hot", 0.95), ("leisure", 0.05)] {
                let c = try City(); c.publish(0, busy: busy); c.frame(0)
                let f = c.frame(12), row = Readout(c, f)
                print("A16 life busy=\(busy) lit=\(row.lit)/\(row.rooms) outdoor=\(row.outside)")
                XCTAssertGreaterThan(row.rooms, 0)
                XCTAssertEqual(row.lit, row.rooms)
                if busy > 0.5 { XCTAssertEqual(row.outside, 0) }
                else { XCTAssertGreaterThanOrEqual(row.outside, 4) }
                try paint(c.sim, c.scape, c.paths, f, c.date, c.palette, anchor.cityProjection, 6.5, [c.subject.id],
                          to: root.appendingPathComponent(name + ".png"))
                c.day = 0.01
                try take(c, c.frame(12.5), name + "-night", 6, 6)
            }
        }
        if capture("form") {
            let c = try City(); c.publish(0); c.frame(0)
            // Four quarter-speed close-ups near construction milestones. Advance every
            // intervening fixed step, including the unfilmed sections of the four-minute shift.
            for (k, start) in [0.0, 41, 121, 241].enumerated() {
                if k == 1 { c.publish(1, duty: 0.9); c.frame(1) }
                if k > 1 { c.publish(start, duty: 0.9) }
                for j in 0..<24 {
                    let f = c.frame(start + Double(j) / 60)
                    if j == 0 { print("A16 form t=\(start) massing=\(c.site.massing) progress=\(c.site.massingProgress) course=\(c.site.course) workers=\(f.agents.count { $0.activity == .scaffold && $0.opacity > 0 })") }
                    try take(c, f, String(format: "frames/form/%03d", k * 24 + j), 4.5, 7)
                }
            }
            XCTAssertEqual(c.site.massing, 2)
        }
        if capture("sky") {
            let c = try City(colby: true); c.day = 0.49
            let viewport = CGSize(width: 1024, height: 672)
            let bounds = CityBaseLayerPolicy.contentBounds(staticPaths: c.paths)
            let scale = min(viewport.width / bounds.width, viewport.height / bounds.height) * 1.42
            let focus = CGPoint(x: bounds.midX, y: bounds.minY + viewport.height * 0.27 / scale)
            func sky(_ f: CityFrameState, _ path: String) throws {
                try paint(c.sim, c.scape, c.paths, f, c.date, c.palette, focus, scale, [c.subject.id], to: root.appendingPathComponent(path))
            }
            for (k, item) in Self.weather.enumerated() {
                let (t, q, target) = item
                c.publish(t, queue: q)
                for j in 0..<12 {
                    let f = c.frame(t + Double(j) / 15)
                    if j == 0 {
                        print("A16 sky t=\(t) queue=\(q) tier=\(f.mood.tier)")
                        XCTAssertEqual(f.mood.tier, target)
                        if k == 3 { try sky(f, "tiles/surge.png") }
                    }
                    try sky(f, String(format: "frames/sky/%03d.png", k * 12 + j))
                }
            }
        }
        if capture("colby") {
            for high in [true, false] {
                let c = try City(colby: true), use = high ? 0.95 : 0.05, duty = high ? 0.85 : 0.15
                c.hold(until: 260, duty: duty, busy: use)
                c.day = high ? 0.77 : 0.55
                c.publish(261, busy: use, heat: high ? 0.80 : 0.2, duty: duty)
                let f = c.frame(261), v = Readout(c, f)
                print("A16 colby id=\(c.subject.id) busy=\(c.site.pressure.busy) thermal=\(c.site.pressure.thermal) massing=\(v.floors) lit=\(v.lit)/\(v.rooms) outdoor=\(v.outside)")
                XCTAssertEqual(v.floors, high ? 2 : 0)
                if high { try take(c, f, "tiles/tower", 4, 9) }
                else {
                    let worker = try XCTUnwrap(f.agents.first { $0.plotID == c.subject.id && !$0.shelteredIndoors && $0.activity != nil })
                    try paint(c.sim, c.scape, c.paths, f, c.date, c.palette, CGPoint(x: worker.x, y: worker.y).cityProjection,
                              6.4, [c.subject.id], to: root.appendingPathComponent("tiles/campus.png"))
                }
            }
        }
        if capture("ground") { try groundTiles() }
        if capture("w34") {
            let dir = root.appendingPathComponent("w34", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try leaseProofs(dir)
            try lifeProofs(dir)
            try campProof(dir)
        }
        print("A16 coverage=\(peakCoverage)")
        XCTAssertLessThanOrEqual(peakCoverage, 0.15)
    }
}

extension ClusterSnapshot {
    /// Bind a single real scheduler allocation to a specific physical slot, even on shared hosts.
    func leasing(_ plot: CityPlot) -> Self {
        var s = self
        let host = plot.node.name, i = s.nodes.firstIndex { $0.name == host }!
        let job = ClusterJob(id: "34001", user: "observer", name: "test-lease", state: "RUNNING", elapsedSeconds: 120,
                             limitSeconds: 7200, remainingSeconds: 7080, nodeList: host, reason: "",
                             allocatedGPUs: [host: [.init(index: plot.gpuIndex - 1, type: nil)]])
        s.nodes[i].jobs = [job]
        s.leases = [.init(id: "proof", profile: nil, state: "active", jobID: job.id, jobState: job.state, node: host, expiresAt: nil)]
        return s
    }
}

extension CityWorldSimulation {
    @MainActor func leaseProofFrame(_ scape: CityScape, _ paths: CitySceneStaticPaths, plotID: String, at start: Date,
                                    sample: CityPalette.Sample? = nil) throws -> (CityFrameState, Date) {
        for second in 0...24 {
            let date = start + Double(second)
            let frame = self.frame(scape: scape, staticPaths: paths, date: date, band: .street, reduceMotion: false, sample: sample)
            if frame.directives.world.crews.contains(where: { $0.role == .ufo && $0.plot == plotID && $0.phase == .working }), frame.ufo.beam >= 0.75 {
                return (frame, date)
            }
        }
        throw NSError(domain: "Lease visual proof did not reach a working UFO", code: 1)
    }
}

extension OrthogonalityTests {
    private struct Shot {
        let image: CGImage, camera: CityCamera, order: [CitySceneEntity]
        let hits: CitySceneHitSink
        func pixels() throws -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
            try bytes.withUnsafeMutableBytes { ptr in
                let ctx = try XCTUnwrap(CGContext(data: ptr.baseAddress, width: image.width, height: image.height,
                    bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            return bytes
        }
    }
    private func shot(_ sim: CityWorldSimulation, _ city: CityScape, _ paths: CitySceneStaticPaths, _ frame: CityFrameState,
                      _ date: Date, _ palette: CityPaletteFrame, focus: CGPoint, zoom: CGFloat, height: CGFloat = 672) throws -> Shot {
        let size = CGSize(width: 1024, height: height), camera = CityCamera.centered(on: focus, scale: zoom, in: size)
        let renderer = CityRenderer(scape: city, staticPaths: paths, reduceMotion: false, densityStages: sim.stages)
        let surface = CityRenderHarness.Surface(renderer, snapshot: sim.previousObservation!.snapshot, size: size, scale: 1)
        let request = surface.request(at: camera, palette: palette, state: frame)
        let plate = try XCTUnwrap(CityGroundPlate.render(request))
        var order: [CitySceneEntity] = []
        let previous = CityLiveQueue.audit
        CityLiveQueue.audit = { order.append($0) }
        defer { CityLiveQueue.audit = previous }
        let hits = CitySceneHitSink()
        let image = try XCTUnwrap(CityRenderHarness.composite(renderer, date: date, frame: frame, sample: palette.sample,
            camera: camera, band: ZoomBand(scale: zoom), plate: plate, size: size, scale: 1, hitSink: hits))
        return Shot(image: image, camera: camera, order: order, hits: hits)
    }
    private func campProof(_ dir: URL) throws {
        let date = Date(timeIntervalSince1970: 1_788_998_400), palette = CityPalette.frame(date: date, demo: false, dayFraction: 0.796)
        var snapshot = CityScenario.fixture(.colby, date: date)
        snapshot.pending = []
        snapshot.leases = []
        let city = CityScape.build(snapshot: snapshot), paths = CitySceneStaticPaths(scape: city, subjectCamp: true)
        XCTAssertEqual(paths.campgrounds.count, 2)
        let camp = try XCTUnwrap(paths.campgrounds.first), other = try XCTUnwrap(paths.campgrounds.last)
        let plots = city.plots.filter { p in
            let center = p.footprint.cityCenter
            return !p.isCivic && p.node.gres.count == 1 && p.gres?.profile != "mig" && center.cityDistance(camp.center) < center.cityDistance(other.center)
        }.prefix(7)
        XCTAssertEqual(plots.count, 7)
        // Two censuses with seven precise device bindings. Only those slots change occupancy.
        let sim = CityWorldSimulation()
        func census(released: Bool) -> CityScape {
            snapshot.generatedAt = released ? date - 2 : date - 3
            var telemetry = GPUTelemetrySnapshot(sampledAt: snapshot.generatedAt, nodes: [:])
            var terminal = [String: String]()
            for i in snapshot.nodes.indices {
                let n = snapshot.nodes[i], host = n.name
                guard n.gres.count == 1, let gpu = n.gres.first else { continue }
                let assigned = plots.filter { $0.node.name == host }
                let jobs: [ClusterJob] = assigned.map { p in
                    let id = "34-\(p.id)"
                    terminal[id] = "CANCELLED"
                    return .init(id: id, user: "observer", name: "batch", state: "RUNNING", elapsedSeconds: 3600,
                                 limitSeconds: 7200, remainingSeconds: 3600, nodeList: host, reason: "",
                                 allocatedGPUs: [host: [.init(index: p.gpuIndex - 1, type: gpu.profile)]])
                }
                let used = released ? 0 : jobs.count
                let resource = GPUResource(gpuType: gpu.gpuType, profile: gpu.profile, vramGB: gpu.vramGB, count: gpu.count, used: used)
                snapshot.nodes[i] = .init(name: host, gres: [resource], state: used == 0 ? "IDLE" : "MIXED",
                    status: used == 0 ? .idle : .partial, stateLabel: used == 0 ? "Idle" : "Mixed", jobs: released ? [] : jobs)
                telemetry.nodes[host] = .init(name: host, devices: (0..<gpu.count).map { j in
                    .init(index: j, name: gpu.profile, utilizationPercent: !released && assigned.contains { $0.gpuIndex == j + 1 } ? 90 : 0)
                })
            }
            snapshot.telemetry = telemetry
            if released { snapshot.terminalStates = terminal }
            let scape = city.updatingActivity(from: snapshot)
            sim.reconcile(scape: scape, date: snapshot.generatedAt, reduceMotion: false, observation: .init(snapshot: snapshot, telemetry: telemetry))
            return scape
        }
        let before = census(released: false)
        _ = sim.frame(scape: before, staticPaths: paths, date: date - 3, band: .street, reduceMotion: false, sample: palette.sample)
        let after = census(released: true)
        let frame = sim.frame(scape: after, staticPaths: paths, date: date, band: .street, reduceMotion: false, sample: palette.sample)
        let first = frame.campground.tents(0), spill = frame.campground.tents(1)
        XCTAssertEqual(first.count, 6); XCTAssertEqual(spill.count, 1)
        XCTAssertEqual(Set((first + spill).map(\.plot)), Set(plots.map(\.id)))
        let clearance = try XCTUnwrap(CityCampgroundLayout.tents.map {
            camp.tentHearthClearance(camp.worldRect($0).cityInset(-CityCampgroundLayout.guyRopePadding))
        }.min())
        XCTAssertGreaterThanOrEqual(clearance, 1)
        let view = try shot(sim, after, paths, frame, date, palette, focus: camp.center.cityProjection, zoom: 8)
        XCTAssertEqual(view.order.count { $0.id.hasPrefix("campground-0-tent-") }, 6)
        print("W34 camp0 tents=\(first.count) camp1 tents=\(spill.count) clearance=\(clearance)")
        try CityRenderHarness.save(view.image, to: dir.appendingPathComponent("camp-overflow.png"))
    }

    private func lifeProofs(_ dir: URL) throws {
        func scene(high: Bool, dusk: Bool) throws -> CGImage {
            let date = Date(timeIntervalSince1970: dusk ? 1_765_924_860 : 1_788_998_400)
            let c = try City(rtx: true, start: date - 48)
            if dusk { c.day = nil }
            let plot = c.subject, id = plot.id
            XCTAssertEqual(plot.gres?.profile, "rtxpro6000")
            for i in 0...48 {
                if i.isMultiple(of: 24) {
                    c.publish(Double(i), busy: high ? 1 : 0.15, heat: nil, watts: high ? 322 : 96,
                              memory: high ? 1 : 0.15, temperature: high ? 48 : 38)
                }
                if i < 48 { c.frame(Double(i)) }
            }
            let f = c.frame(48), light = CityWindowLight(darkness: c.palette.sample.night)
            let plans = f.buildingPlans.values.filter { $0.id.plotID == id && $0.operational && !$0.rooms.isEmpty }
            let pressure = c.site.pressure, walkers = curb(c, f, plot: id)
            let fill = Float(f.directives.sites[id]?.economy.panes?.share ?? 0)
            let lit = plans.reduce(0) { $0 + RoomEmissionMask(plan: $1, powered: true, light: light, busy: fill).litCount }
            let rooms = plans.reduce(0) { $0 + $1.rooms.count }, exhaust = CityWeatherFX.Exhaust(thermal: pressure.thermal)?.heat
            print("W34 \(dusk ? "dusk" : "day") \(id) lit=\(lit)/\(rooms) curb=\(walkers) thermal=\(pressure.thermal) exhaust=\(String(describing: exhaust))")
            XCTAssertGreaterThan(rooms, 0)
            for plan in plans {
                let count = RoomEmissionMask(plan: plan, powered: true, light: light, busy: fill).litCount
                XCTAssertEqual(count, plot.facts.occupied ? plan.rooms.count : 0)
                if plan.id.slot == 0 { print("W34 primary pavilion lit=\(count)/\(plan.rooms.count)") }
            }
            XCTAssertEqual(pressure.thermal, high ? 0.51 : 0.15, accuracy: 0.005)
            XCTAssertEqual(exhaust, high ? .warm : nil)
            if dusk {
                let t = CityPalette.solarDayFraction(date)
                print("W34 solar t=\(t) key=\(c.palette.key) night=\(c.palette.sample.night) bucket=\(light.bucket)")
                XCTAssertEqual(t, 0.815, accuracy: 0.004)
                XCTAssertEqual(c.palette.key, 78)
                XCTAssertGreaterThanOrEqual(c.palette.sample.night, 0.70)
                XCTAssertEqual(light.bucket, 3)
            } else if high { XCTAssertGreaterThanOrEqual(walkers, 2) }
            else { XCTAssertEqual(walkers, 0) }
            let center = plot.footprint.cityCenter
            let view = try shot(c.sim, c.scape, c.paths, f, date, c.palette,
                                focus: IsoProjection.project(center.x, center.y, dusk ? 6 : 0), zoom: dusk ? 5 : 7.8)
            XCTAssertTrue(view.order.contains { $0.id.hasPrefix("pavilion.\(id).") })
            return view.image
        }
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 2048, height: 672, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for (index, high) in [true, false].enumerated() {
            ctx.draw(try scene(high: high, dusk: false), in: CGRect(x: index * 1024, y: 0, width: 1024, height: 672))
        }
        try CityRenderHarness.save(ctx.makeImage(), to: dir.appendingPathComponent("day-side-by-side.png"))
        try CityRenderHarness.save(scene(high: true, dusk: true), to: dir.appendingPathComponent("colby-dusk-1741.png"))
    }

    private func leaseProofs(_ dir: URL) throws {
        let date = Date(timeIntervalSince1970: 1_788_998_400), palette = CityPalette.frame(date: date, demo: false, dayFraction: 0.55)
        let base = CityScenario.fixture(.colby, date: date), city = CityScape.build(snapshot: base)
        let boxes = city.plots.flatMap { plot in plot.buildings.map { CityVoxelBuildings.worldBounds(plot: plot, building: $0) } }
        let plots = city.plots.filter { !$0.isCivic && $0.mode == .lit }
        func render(_ plot: CityPlot, lease: Bool, focus: CGPoint, height: CGFloat) throws -> (Shot, CityWorldDirector.UFOEvent) {
            var census = base.leasing(plot)
            if !lease { census.leases = [] }
            let scape = city.updatingActivity(from: census), paths = CitySceneStaticPaths(scape: scape, subjectPlots: [plot.id])
            let sim = CityWorldSimulation()
            sim.reconcile(scape: scape, date: date, reduceMotion: false, observation: .init(snapshot: census, telemetry: census.telemetry ?? .empty))
            let (frame, at) = try lease ? sim.leaseProofFrame(scape, paths, plotID: plot.id, at: date, sample: palette.sample)
                : (sim.frame(scape: scape, staticPaths: paths, date: date, band: .street, reduceMotion: false, sample: palette.sample), date)
            XCTAssertEqual(frame.ufo.visible, lease)
            if lease { XCTAssertEqual(frame.ufo.worldCenter, plot.leaseCourt) }
            return (try shot(sim, scape, paths, frame, at, palette, focus: focus, zoom: 10.4, height: height), frame.ufo)
        }
        func score(_ plot: CityPlot) -> (Int, CGFloat, CGFloat) {
            let court = plot.leaseCourt
            let beam = CityWorldBox.around(x: court.x, y: court.y, radius: 1.6, z1: 12)
            let fronts = boxes.count { $0.projectedBounds.intersects(beam.projectedBounds) && CityWorldBox.isBehind(beam, $0) == true }
            let height = boxes.filter { $0.footprint.intersects(court.citySquare(4.1)) }.map(\.maxZ).max() ?? 0
            return (fronts, height, -court.y)
        }
        let open = try XCTUnwrap(plots.min { score($0) < score($1) })
        let p = open.leaseCourt, focus = IsoProjection.project(p.x, p.y, 11)
        let (beam, ufo) = try render(open, lease: true, focus: focus, height: 1728)
        let (ref, _) = try render(open, lease: false, focus: focus, height: 1728)
        let a = try beam.pixels(), b = try ref.pixels(), box = CityVoxelAerial.ufoBox(ufo)
        let crown = beam.camera.apply(IsoProjection.project(ufo.x, ufo.y, box.minZ))
        let foot = beam.camera.apply(IsoProjection.project(ufo.x, ufo.y, city.groundZ(x: ufo.x, y: ufo.y) + 0.04))
        let span = foot.y - crown.y
        func delta(_ x: Int, _ y: Int) -> Double {
            let i = 4 * (y * beam.image.width + x)
            func channel(_ j: Int) -> Double { Double(a[i+j]) - Double(b[i+j]) }
            return 0.2126 * channel(0) + 0.7152 * channel(1) + 0.0722 * channel(2)
        }
        let rows = Int(crown.y + 0.1 * span)..<Int(foot.y - 0.1 * span)
        let axis = rows.map { y in (-6...6).reduce(0.0) { $0 + delta(Int(crown.x) + $1, y) } / 13 }
        let mean = axis.reduce(0, +) / Double(axis.count)
        let cv = sqrt(axis.reduce(0) { $0 + pow($1 - mean, 2) } / Double(axis.count)) / abs(mean)
        print("W34 beam \(open.id) y=\(crown.y)...\(foot.y) mean=\(mean) CV=\(cv)")
        try CityRenderHarness.save(beam.image, to: dir.appendingPathComponent("beam-continuity.png"))
        // Track the mint helix, not a fixed x through differently shaded roofs. Measure
        // green excess over the reference in a 13-pixel aperture within one shaft radius,
        // dividing out the local lighting envelope (± one projected half world unit).
        let center = Int(crown.x), radius = Int(1.6 * 1.414 * IsoProjection.s * beam.camera.scale)
        let ridge = rows.map { y -> Double in
            func signal(_ x: Int) -> Int {
                let i = 4 * (y * beam.image.width + x)
                return Int(a[i+1]) - Int(b[i+1]) - Int(a[i]) + Int(b[i])
            }
            var sum = (center-radius..<center-radius+13).reduce(0) { $0 + signal($1) }, peak = sum
            for x in center-radius+13..<center+radius {
                sum += signal(x) - signal(x-13)
                peak = max(peak, sum)
            }
            return Double(peak) / 13
        }
        let half = Int(0.5 * IsoProjection.s * beam.camera.scale)
        XCTAssertGreaterThan(ridge.min() ?? 0, 0)
        let normalized = ridge.indices.map { i -> Double in
            let envelope = (-half...half).reduce(0.0) { $0 + ridge[min(max(i+$1, 0), ridge.count-1)] }
            return ridge[i] * Double(2*half+1) / envelope
        }
        let avg = normalized.reduce(0, +) / Double(normalized.count)
        let ripple = sqrt(normalized.reduce(0.0) { $0 + pow($1 - avg, 2) } / Double(normalized.count)) / avg
        print("W34 helix min=\(ridge.min()!) normalized CV=\(ripple) pre-W34 raw CV=1.381 normalized CV=0.132")
        XCTAssertLessThanOrEqual(ripple, 0.10)
        // Find a real foreground roof crossing the shaft, using revealed, occupied
        // pavilions only. The elevated hull itself may be entirely above the roofline.
        var best: (plot: CityPlot, id: String, area: CGFloat, center: CGPoint)?
        let probe = CityWorldSimulation(), paths = CitySceneStaticPaths(scape: city)
        var arrival = date
        for plot in plots {
            var s = base.leasing(plot); s.generatedAt = arrival
            let scape = city.updatingActivity(from: s)
            probe.reconcile(scape: scape, date: arrival, reduceMotion: false, observation: .init(snapshot: s))
            let (frame, settled) = try probe.leaseProofFrame(scape, paths, plotID: plot.id, at: arrival, sample: palette.sample)
            arrival = settled + WorldClock.dt
            let e = frame.ufo
            let beam = CityWorldBox.around(x: e.x, y: e.y, radius: CityVoxelAerial.beamRadius, z1: CityVoxelAerial.ufoBox(e).minZ)
            let bounds = beam.projectedBounds
            for p in scape.plots where p.mode == .lit || p.mode == .half {
                for (i, building) in p.buildings.enumerated() where building.revealStage == 0 {
                    let b = CityVoxelBuildings.worldBounds(plot: p, building: building)
                    guard b.centroidKey > beam.centroidKey, CityWorldBox.isBehind(beam, b) == true,
                          b.projectedBounds.intersects(bounds), !b.footprint.intersects(plot.leaseCourt.citySquare(2.5)) else { continue }
                    let overlap = bounds.intersection(b.projectedBounds), area = overlap.width * overlap.height
                    let id = "pavilion.\(p.id).\(i)"
                    if area > best?.area ?? 0 { best = (plot, id, area, IsoProjection.project(e.x, e.y, e.altitude / 2)) }
                }
            }
        }
        let candidate = try XCTUnwrap(best)
        let (leased, _) = try render(candidate.plot, lease: true, focus: candidate.center, height: 2048)
        let (bare, _) = try render(candidate.plot, lease: false, focus: candidate.center, height: 2048)
        try CityRenderHarness.save(leased.image, to: dir.appendingPathComponent("ufo-occlusion.png"))
        try CityRenderHarness.save(bare.image, to: dir.appendingPathComponent("ufo-occlusion-ref.png"))
        func index(_ id: String) throws -> Int { try XCTUnwrap(leased.order.firstIndex { $0.id == id }, id) }
        let hullIndex = try index("ufo-hull"), beamIndex = try index("ufo-beam"), towerIndex = try index(candidate.id)
        XCTAssertLessThan(beamIndex, towerIndex)
        let tower = leased.order[towerIndex], shaft = leased.order[beamIndex]
        let screen = CGRect(x: 0, y: 0, width: leased.image.width, height: leased.image.height)
        let clipped = leased.camera.placing(tower.projectedVisualBounds).intersection(screen)
        let region = leased.camera.placing(shaft.projectedVisualBounds).intersection(clipped)
        XCTAssertFalse(region.isNull)
        guard !region.isNull else { return }
        let on = try leased.pixels(), off = try bare.pixels()
        let front = String(candidate.id.split(separator: ".")[1])
        var matched = 0, total = 0
        for y in Int(region.minY)..<Int(region.maxY) {
            for x in Int(region.minX)..<Int(region.maxX) {
                // Test the actual painted silhouette, not the transparent corners of its
                // box. Use only the no-lease hit mask to avoid selecting by outcome.
                guard let hit = bare.hits.entity(at: CGPoint(x: Double(x)+0.5, y: Double(y)+0.5)),
                      hit.hitTarget == .plot(front), !hit.id.isEmpty, !hit.hitsProjectedBox else { continue }
                let i = 4 * (y * leased.image.width + x)
                if (i..<i+3).allSatisfy({ abs(Int(on[$0]) - Int(off[$0])) <= 2 }) { matched += 1 }
                total += 1
            }
        }
        XCTAssertGreaterThan(total, 1000)
        let fraction = Double(matched) / Double(total)
        print("W34 occlusion \(candidate.plot.id) hull=\(hullIndex) beam=\(beamIndex) tower=\(towerIndex) \(candidate.id) same=\(matched)/\(total) ratio=\(fraction)")
        XCTAssertGreaterThanOrEqual(fraction, 0.98)
    }
}

extension OrthogonalityTests {
    @MainActor func groundTiles() throws {
        let tiles = root.appendingPathComponent("tiles", isDirectory: true)
        let greenFrames = root.appendingPathComponent("frames/green", isDirectory: true)
        let date = Date(timeIntervalSince1970: 1_788_998_400)
        let twoWeeks: TimeInterval = 14 * 86_400
        let scale: CGFloat = 8
        let band = ZoomBand(scale: scale)
        var base = CityScenario.fixture(.colby, date: date)
        base.stamp(at: date)
        base.queue10m = 0.10
        for i in base.nodes.indices {
            let node = base.nodes[i]
            let duty = Double(node.allocatedGPUCount) / Double(max(1, node.totalGPUCount))
            base.nodes[i].trend = .init(duty30m: duty, duty3d: min(0.65, duty), wear24h: duty * 0.25,
                                        thermal30m: duty * 0.20, downSince: nil)
        }
        let city = CityScape.build(snapshot: base)

        func observe(_ sim: CityWorldSimulation, _ scape: CityScape, _ snapshot: ClusterSnapshot) {
            sim.reconcile(scape: scape, date: snapshot.generatedAt, reduceMotion: false,
                          observation: .init(snapshot: snapshot, telemetry: snapshot.telemetry ?? .empty))
        }
        func sample(_ sim: CityWorldSimulation, _ scape: CityScape, _ paths: CitySceneStaticPaths,
                    _ at: Date, _ palette: CityPaletteFrame) -> CityFrameState {
            sim.frame(scape: scape, staticPaths: paths, date: at, band: band, reduceMotion: false, sample: palette.sample)
        }

        func campTile() throws {
            let paths = CitySceneStaticPaths(scape: city, subjectCamp: true)
            let graph = paths.pathGraph
            let candidates = city.plots.filter { plot in
                guard !plot.isCivic, plot.mode == .lit, plot.node.gres.count == 1,
                      let job = plot.node.jobs.first, plot.node.jobs.count == 1 else { return false }
                return city.allocations.byJobID[job.id]?.flatMap(\.plotIDs) == [plot.id]
            }
            var byCamp: [Int: [CityPlot]] = [:]
            for plot in candidates {
                let p = plot.footprint.cityCenter
                if let camp = paths.campgrounds.indices.min(by: {
                    p.cityDistance(paths.campgrounds[$0].center) < p.cityDistance(paths.campgrounds[$1].center)
                }) { byCamp[camp, default: []].append(plot) }
            }
            let index = try XCTUnwrap(paths.campgrounds.indices.first(where: { i in
                let center = paths.campgrounds[i].center
                return (byCamp[i]?.count ?? 0) >= 3 && paths.canyon?.rim.cityInset(-6).contains(center) != true &&
                    graph.campSeats.lazy.filter { graph.nodes[$0].point.cityDistance(center) < 4.5 }.prefix(6).count == 6
            }), "Colby needs three releasable plots by one reachable campground")
            let camp = paths.campgrounds[index]
            let plots = Array(byCamp[index, default: []].sorted { $0.id < $1.id }.prefix(3))
            let subjects = Set(plots.map(\.id))
            let jobs = Set(plots.flatMap { $0.node.jobs.map(\.id) })
            let released = date - 2
            var prior = base, after = base
            prior.stamp(at: released - 1)
            after.stamp(at: released)
            // Ordinary scheduler cancellations free devices without triggering incident scenery.
            after.terminalStates = Dictionary(uniqueKeysWithValues: jobs.map { ($0, "CANCELLED") })
            for (host, freed) in Dictionary(grouping: plots, by: { $0.node.name }) {
                let i = try XCTUnwrap(after.nodes.firstIndex { $0.name == host })
                let node = prior.nodes[i]
                let gpu = try XCTUnwrap(node.gres.first)
                let used = node.allocatedGPUCount - freed.count
                let retained = node.jobs.filter { !jobs.contains($0.id) }.map { input in
                    var job = input
                    let slots = city.allocations.byJobID[job.id]?.first(where: { $0.host == host })?.plotIDs ?? []
                    job.allocatedGPUs = [host: city.plots.compactMap { p in
                        slots.contains(p.id) ? .init(index: p.gpuIndex - 1, type: gpu.profile) : nil
                    }]
                    return job
                }
                let ended = node.jobs.filter { jobs.contains($0.id) }
                func remaining(_ allocation: SchedulerAllocation?, _ key: KeyPath<ClusterJob, Int?>) -> SchedulerAllocation? {
                    allocation.map {
                        .init(total: $0.total, allocated: used == 0 ? 0 : max(0, ($0.allocated ?? 0) - ended.reduce(0) { $0 + ($1[keyPath: key] ?? 0) }))
                    }
                }
                var trend = node.trend
                trend?.duty30m = Double(used) / Double(gpu.count)
                after.nodes[i] = .init(name: host,
                    gres: [.init(gpuType: gpu.gpuType, profile: gpu.profile, vramGB: gpu.vramGB, count: gpu.count, used: used)],
                    state: used == 0 ? "IDLE" : "MIXED", status: used == 0 ? .idle : .partial,
                    stateLabel: used == 0 ? "Idle" : "Mixed", jobs: retained,
                    cpu: remaining(node.cpu, \.cpus), memoryMB: remaining(node.memoryMB, \.memoryMB),
                    kind: node.kind, partitions: node.partitions, lastBusyAt: released, lastJobEnd: released, trend: trend)
                let indices = Set(freed.map { $0.gpuIndex - 1 })
                if var reading = after.telemetry?.nodes[host] {
                    for j in reading.devices.indices where reading.devices[j].index.map(indices.contains) == true {
                        reading.devices[j].utilizationPercent = 0
                        reading.devices[j].memoryUsedMiB = 0
                    }
                    after.telemetry?.nodes[host] = reading
                }
            }
            let sim = CityWorldSimulation()
            let palette = CityPalette.frame(date: date, demo: false, dayFraction: 0.796)
            observe(sim, city, prior)
            _ = sample(sim, city, paths, prior.generatedAt, palette)
            let scape = city.updatingActivity(from: after)
            observe(sim, scape, after)
            let frame = sample(sim, scape, paths, date, palette)
            let entries = frame.campground.tents(index).filter { $0.pack == nil }
            let campers = frame.agents.filter { a in
                a.id.hasPrefix("camper-") && a.plotID.map(subjects.contains) == true && !a.shelteredIndoors && a.opacity > 0 &&
                    CGPoint(x: a.x, y: a.y).cityDistance(camp.center) < 3
            }
            let fire = CityCampgroundState(roster: frame.campground, camp: index, center: camp.center, seed: camp.seed,
                                          policy: frame.policy, beat: frame.beat, date: date)
            let clearance = CityCampgroundLayout.tents.map {
                camp.tentHearthClearance(camp.worldRect($0).cityInset(-CityCampgroundLayout.guyRopePadding))
            }.min() ?? 0
            guard entries.count == 3, Set(entries.map(\.plot)) == subjects, Set(entries.map(\.slot)).count == 3,
                  frame.campground.count(index) == 6, Set(campers.map(\.id)).count == 6,
                  fire.light != nil, fire.fireIntensity >= CityVoxelProps.campfireCoalsThreshold,
                  clearance >= CityCampgroundLayout.hearthClearance else {
                throw GroundCaptureError("camp \(index): tents=\(entries.count), laid-off=\(frame.campground.count(index)), visible=\(campers.count), clearance=\(clearance), fire=\(fire.fireIntensity)")
            }
            print("ground camp --city-focus-camp index=\(index) tents=3 crew=6 clearance=\(clearance) plots=\(subjects.sorted())")
            try paint(sim, scape, paths, frame, date, palette, camp.center.cityProjection, scale, [],
                      to: tiles.appendingPathComponent("camp.png"))
        }

        func groveAndFrames() throws {
            let i = try XCTUnwrap(base.nodes.firstIndex { $0.name == "n8" && $0.status == .idle && $0.jobs.isEmpty })
            let plot = try XCTUnwrap(city.plots.first { $0.node.name == base.nodes[i].name && $0.mode == .vacant })
            let subjects: Set<String> = [plot.id]
            let focus = plot.footprint.cityCenter.cityProjection
            let paths = CitySceneStaticPaths(scape: city, subjectPlots: subjects)
            let palette = CityPalette.frame(date: date, demo: false, dayFraction: 0.55)
            var census = base
            census.nodes[i].lastJobEnd = date - twoWeeks
            let scape = city.updatingActivity(from: census)
            let grove = CityWorldSimulation()
            observe(grove, scape, census)
            let mature = sample(grove, scape, paths, date, palette)
            let site = try XCTUnwrap(mature.directives.sites[plot.id])
            let trees = CitySiteSuccession.trees(for: plot, green: site.green).count
            guard site.occupancy == .free, site.verifiedIdle == twoWeeks, site.wear.band == .maintained, trees == 0 else {
                throw GroundCaptureError("grove \(plot.id): idle=\(site.verifiedIdle), state=\(site.occupancy), trees=\(trees)")
            }
            print("ground grove --city-focus \(plot.id) idle=\(site.verifiedIdle) trees=\(trees)")
            try paint(grove, scape, paths, mature, date, palette, focus, scale, subjects,
                      to: tiles.appendingPathComponent("grove.png"))

            census.nodes[i].lastJobEnd = date
            let fresh = city.updatingActivity(from: census)
            let sim = CityWorldSimulation(), fps = 15, count = 60
            // Sweep verified idle on the log-age curve; movement and wind stay on one continuous 15 fps timeline.
            let firstHalfHour = 1_800.0
            let span = log1p(twoWeeks / firstHalfHour)
            var previousTrees = 0
            for index in 0..<count {
                try autoreleasepool {
                    let at = date + Double(index) / Double(fps)
                    let age = index == count - 1 ? twoWeeks : firstHalfHour * expm1(span * Double(index) / Double(count - 1))
                    census.generatedAt = at
                    if index != 0 { sim.siteLedger.inject(plot.id, idle: age) }
                    observe(sim, fresh, census)
                    let frame = sample(sim, fresh, paths, at, palette)
                    let site = try XCTUnwrap(frame.directives.sites[plot.id])
                    let trees = CitySiteSuccession.trees(for: plot, green: site.green).count
                    guard site.occupancy == .free, site.verifiedIdle == age, trees == previousTrees, trees == 0 else {
                        throw GroundCaptureError("green \(index) \(plot.id): expected idle=\(age), got \(site.verifiedIdle), trees=\(trees)")
                    }
                    previousTrees = trees
                    try paint(sim, fresh, paths, frame, at, palette, focus, scale, subjects,
                              to: greenFrames.appendingPathComponent(String(format: "%03d.png", index)))
                }
            }
            print("ground green --city-focus \(plot.id) frames=\(count) fps=\(fps) trees=0→\(previousTrees)")
        }

        func downTile() throws {
            let i = try XCTUnwrap(base.nodes.firstIndex { $0.name == "n7" && $0.gpuCount == 1 })
            let h = base.nodes[i], downAge: TimeInterval = 86_400
            let plot = try XCTUnwrap(city.plots.first { $0.node.name == h.name })
            let subjects: Set<String> = [plot.id]
            let paths = CitySceneStaticPaths(scape: city, subjectPlots: subjects)
            let expected = try XCTUnwrap(CityCarcosaCourt(plot: plot, world: paths.worldLayout, occupancy: paths.occupancy))
            var snapshot = base
            snapshot.nodes[i] = .init(name: h.name, gres: h.gres.map {
                .init(gpuType: $0.gpuType, profile: $0.profile, vramGB: $0.vramGB, count: $0.count, used: 0)
            }, state: "DOWN", status: .drain, stateLabel: "Down", jobs: [],
               cpu: h.cpu.map { .init(total: $0.total, allocated: 0) }, memoryMB: h.memoryMB.map { .init(total: $0.total, allocated: 0) },
               kind: h.kind, partitions: h.partitions,
               trend: .init(duty30m: 0, duty3d: 0, wear24h: nil, thermal30m: 0, downSince: date - downAge))
            snapshot.telemetry?.nodes.removeValue(forKey: h.name)
            // The cell rule services one plot per tick; give the whole district time to char.
            let settle = 15 * Double(city.plots.count) * WorldClock.dt
            snapshot.stamp(at: date - settle)
            let sim = CityWorldSimulation(), scape = city.updatingActivity(from: snapshot)
            let palette = CityPalette.frame(date: date, demo: false, dayFraction: 0.794)
            observe(sim, scape, snapshot)
            _ = sample(sim, scape, paths, snapshot.generatedAt, palette)
            snapshot.stamp(at: date)
            observe(sim, scape, snapshot)
            let frame = sample(sim, scape, paths, date, palette)
            let site = try XCTUnwrap(frame.directives.sites[plot.id])
            let field = frame.directives.world.field, ordinal = try XCTUnwrap(field.ordinal[plot.id])
            let scorched = field.cells(in: plot.footprint).count { field.plot[$0] == ordinal && field.scorch[$0] >= site.scorchTarget }
            guard site.occupancy == .unavailable, site.health == .collapsed, site.downFor == downAge,
                  site.green == 0, site.scorchTarget == 200, scorched > 0, !frame.fantasy.doomsday,
                  frame.fantasy.yellowKing?.court == expected else {
                throw GroundCaptureError("down \(plot.id): age=\(site.downFor), scorch=\(site.scorchTarget)/\(scorched) cells, court=\(String(describing: frame.fantasy.yellowKing?.plotID))")
            }
            print("ground down --city-focus \(plot.id) down_since=\(ISO8601DateFormatter().string(from: date - downAge)) downFor=\(site.downFor) court=\(expected.plotID) scorchedCells=\(scorched)")
            try paint(sim, scape, paths, frame, date, palette, plot.footprint.cityCenter.cityProjection, scale, subjects,
                      to: tiles.appendingPathComponent("down.png"))
        }

        try campTile()
        try downTile()
        try groveAndFrames()
    }

    private struct GroundCaptureError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}
