import Foundation
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class OrthogonalityTests: XCTestCase {
    /// This is a source of scheduler observations, not a second simulation. Even the
    /// time-compressed shots go through the normal fixed-step and placement paths.
    @MainActor private final class City {
        let start = Date(timeIntervalSince1970: 1_788_998_400)
        let sim = CityWorldSimulation()
        let paths: CitySceneStaticPaths
        var census: ClusterSnapshot
        var scape: CityScape
        var subject: CityPlot { scape.plots.first { $0.node.name == host }! }
        let host: String
        var date: Date, palette: CityPaletteFrame
        var day = 0.55
        init(colby: Bool = false, vacant: Bool = false, down: Bool = false) throws {
            date = start
            palette = CityPalette.frame(date: start, demo: false, dayFraction: 0.55)
            let host = colby ? "n7" : "n1"; self.host = host
            var prior: ClusterSnapshot?
            census = try colby ? CityRenderHarness.healthySnapshot(CityRenderHarness.fixture(.colby, date: start))
                : CityRenderHarness.replay(down ? "drained" : vacant ? "free" : "allocated", at: start, prior: &prior, ledger: sim.siteLedger)
            if !colby { census = .init(generatedAt: start, nodes: [census.nodes[0]], pending: []) }
            census.pending = []
            scape = CityScape.build(snapshot: census)
            paths = CitySceneStaticPaths(scape: scape, subjectPlots: Set(scape.plots.filter { $0.node.name == host }.map(\.id)))
        }
        func publish(_ time: Double, busy: Double = 0.55, heat: Double = 0.2, queue: Double = 0,
                     duty: Double? = 0.1, wear: Double? = 0, idle: Double? = nil, outage: Double? = nil) {
            date = start + time
            census.generatedAt = date
            census.queue10m = queue
            let i = census.nodes.firstIndex { $0.name == host }!
            census.nodes[i].trend = .init(duty30m: 0.52, duty3d: duty, wear24h: wear, thermal30m: heat,
                                           downSince: outage.map { date - $0 })
            census.nodes[i].lastJobEnd = idle.map { date - $0 }
            let sample = GPUDeviceTelemetry(index: 0, name: host, utilizationPercent: busy * 100,
                memoryUsedMiB: 0, memoryTotalMiB: 80_000, temperatureCelsius: 38)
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
        var site: PlotState { sim.worldState.plots[subject.id]! }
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
            let mask = RoomEmissionMask(plan: plan, powered: true, light: .night, busy: p.busy)
            lit = mask.litCount; rooms = plan?.rooms.count ?? 0
            outside = frame.agents.count { a in
                a.plotID == id && !a.shelteredIndoors && a.archetype != .corgi &&
                    [.picnic, .kite, .dogWalk, .ballGame, .gardening, .cafe, .lunchBreak].contains(a.activity)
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
            ["busy": "\(lit)/\(outside)", "thermal": "\(haze)/\(glow)/\(String(describing: plume))",
             "queue": "\(sky)", "duty": "\(floors)", "wear": "\(soot)", "green": "\(trees)", "downFor": "\(scorch)"]
        }
    }
    func testOneDriverPerChannel() throws {
        func run(_ driver: String, changed: Bool) throws -> Readout {
            let city = try City(vacant: driver == "green", down: driver == "downFor")
            let key = changed ? driver : ""
            for second in stride(from: 0, through: 600, by: 20) {
                city.publish(Double(second), busy: driver == "duty" ? 0 : key == "busy" ? 0.05 : 0.55,
                             heat: key == "thermal" ? 0.68 : 0.2, queue: key == "queue" ? 0.5 : 0,
                             duty: key == "duty" ? 0.9 : 0.1, wear: key == "wear" ? 1 : 0,
                             idle: driver == "green" ? (key == "green" ? 1_209_600 : 1800) + Double(second) : nil,
                             outage: driver == "downFor" ? (key == "downFor" ? 86_400 : 8_000) + Double(second) : nil)
                city.frame(Double(second))
            }
            return Readout(city, city.frame(600))
        }
        for driver in ["busy", "thermal", "queue", "duty", "wear", "green", "downFor"] {
            let a = try run(driver, changed: false).channels, b = try run(driver, changed: true).channels
            XCTAssertEqual(a.keys.filter { a[$0] != b[$0] }, [driver], "\(driver): \(a) vs \(b)")
        }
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
        XCTAssertLessThanOrEqual(row.lit, 1); XCTAssertEqual(row.floors, 0)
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
    static let weather: [(Double, Double, WeatherTier)] = [(0,0,.calm), (1,0.5,.active), (121,0.5,.surge),
        (241,0.35,.surge), (361,0.5,.surge), (481,0.28,.active)]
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
            if let first = code.range(of: "struct ClusterPressure:"), let end = code.range(of: "struct PlotState:") {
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
        let request = surface.request(at: camera, palette: palette, storm: frame.mood.tier == .storm, roads: frame.roadCondition)
        if ground?.key != request.key { ground = CityGroundPlate.render(request) }
        let sink = CitySceneHitSink(), band = ZoomBand(scale: scale)
        let (image, amount) = try CityRenderHarness.covered(renderer, frame, camera, size, subjects, subjects.isEmpty, sink) {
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
                let walking = f.agents.filter { $0.id.hasPrefix("activity-\(c.subject.id)-") || $0.id.hasPrefix("cafe-\(c.subject.id)-") }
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
                if busy > 0.5 { XCTAssertGreaterThanOrEqual(row.lit * 5, row.rooms * 4); XCTAssertEqual(row.outside, 0) }
                else { XCTAssertLessThanOrEqual(row.lit, 1); XCTAssertGreaterThanOrEqual(row.outside, 4) }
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
        print("A16 coverage=\(peakCoverage)")
        XCTAssertLessThanOrEqual(peakCoverage, 0.15)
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
        var base = CityRenderHarness.fixture(.colby, date: date)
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
            let graph = paths.pedestrianNetwork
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
                    graph.campSeats.lazy.filter { graph.nodes[$0].point.cityDistance(center) < 3 }.prefix(6).count == 6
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
            guard site.occupancy == .free, site.verifiedIdle == twoWeeks, site.abandonment == .reclaimed, trees == 7 else {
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
                    guard site.occupancy == .free, site.verifiedIdle == age, trees >= previousTrees,
                          index != 0 || trees == 0, index != count - 1 || trees == 7 else {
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
