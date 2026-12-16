import AppKit
import AVFoundation
import SwiftUI

private struct ArgumentError: LocalizedError { let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message } }
private let captureDate = Date(timeIntervalSince1970: 1_788_998_400), fantasyWarmup = [-110.0, -75, -40, -20, -8]

private func captureTime<T>(_ work: () -> T) -> (value: T, ms: Double) {
    let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW), value = work()
    return (value, Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) / 1_000_000) }
private func p95(_ sorted: [Double]) -> Double { sorted.isEmpty ? 0 : sorted[Int(ceil(Double(sorted.count) * 0.95)) - 1] }
/// Deterministic PNG, video and benchmark captures of the live simulation.
@MainActor enum CityRenderHarness {
    private enum Weather: String {
        case auto, clear, active, rain, storm, lightning
        var tier: WeatherTier? {
            switch self {
            case .auto: nil
            case .clear: .calm
            case .active: .active
            case .rain: .surge
            case .storm, .lightning: .storm } }
        var lightningFlash: Double? { self == .auto ? nil : self == .lightning ? 1 : 0 } }
    private struct Options { let flags: Set<String>, values: [String: String], outputPath: String
        let dayFraction, duration, preRoll, speed: Double, endFraction: Double?
        let date: Date, weather: Weather, nightWeather: Weather?, theme: AppTheme
        let size: CGSize, zoom, renderScale: CGFloat, cameraScale: CGFloat?, cameraCenter, hover: CGPoint?
        let fantasy: CityFantasyShowcase?, hoverFantasy: CityFantasyKind?, fps: Int32, jobElapsedSeconds: Int?, benchFrames: Int
        var scenario: String { values["--city-scenario"] ?? "default" }
        var isCycle: Bool { scenario == "demo-cycle" || scenario == "tour" }
        var arrivals: String? { values["--city-arrivals"] }
        func focuses(_ subject: String) -> Bool { flags.contains("--city-focus-" + subject) }
        func weather(at sample: CityPalette.Sample) -> Weather { sample.night >= 0.3 ? nightWeather ?? weather : weather }
        @MainActor var identity: ClusterIdentity { .init(clusterUsername: values["--city-identity"] ?? "", localUsername: "") }
        init(_ args: [String], command: String) throws {
            let switches = Set(["titan", "camp", "port", "kaiju", "ufo", "balloon", "fantasy"]
                .map { "--city-focus-" + $0 } + ["--city-healthy"])
            var params = [String: String](), iterator = args.makeIterator()
            while let key = iterator.next() {
                guard key.hasPrefix("--"), !switches.contains(key) else { continue }
                guard let value = iterator.next(), !value.hasPrefix("--") else { throw ArgumentError("\(key) requires a value") }
                params[key] = value }
            flags = switches.intersection(args)
            values = params
            func parse<T>(_ key: String, _ convert: (String) -> T?) throws -> T? {
                guard let value = params[key] else { return nil }
                guard let result = convert(value) else { throw ArgumentError("Invalid \(key): \(value)") }
                return result }
            func number(_ key: String, positive: Bool = false) throws -> Double? {
                try parse(key) { Double($0).flatMap { $0.isFinite && (!positive || $0 > 0) ? $0 : nil } } }
            func count(_ key: String) throws -> Int? { try parse(key) { Int($0).flatMap { $0 >= 0 ? $0 : nil } } }
            func coordinates(_ string: String, separator: Character = ",") -> [Double] {
                string.split(separator: separator, omittingEmptySubsequences: false)
                    .map { Double($0.trimmingCharacters(in: .whitespaces)) ?? .nan } }
            guard let path = params[command] else { throw ArgumentError("Missing output path") }
            outputPath = path
            (dayFraction, endFraction) = try (number("--city-t") ?? 0.55, number("--city-t-end"))
            duration = try number("--duration", positive: true) ?? 4
            speed = try number("--city-speed", positive: true) ?? 1
            guard speed <= 12 else { throw ArgumentError("Simulation speed is limited to 12×") }
            preRoll = try number("--city-preroll") ?? 0
            fps = try parse("--fps") { Int32($0).flatMap { $0 > 0 ? $0 : nil } } ?? 30
            date = try number("--city-date").map(Date.init(timeIntervalSince1970:)) ?? captureDate
            zoom = try number("--city-zoom", positive: true) ?? 1
            renderScale = try number("--city-scale", positive: true) ?? 2
            cameraScale = try number("--city-camera-scale", positive: true).map { CGFloat($0) }
            size = try parse("--city-size") { value -> CGSize? in
                let p = coordinates(value.lowercased(), separator: "x")
                guard p.count == 2, p.allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }
                return CGSize(width: p[0], height: p[1])
            } ?? CGSize(width: 1600, height: 1000)
            cameraCenter = try parse("--city-center") { value -> CGPoint? in
                let p = coordinates(value)
                guard (2...3).contains(p.count), p.allSatisfy(\.isFinite) else { return nil }
                return IsoProjection.project(p[0], p[1], p.count == 3 ? p[2] : 0) }
            hover = try parse("--city-hover") { value -> CGPoint? in
                let p = coordinates(value)
                return p.count == 2 && p.allSatisfy(\.isFinite) ? CGPoint(x: p[0], y: p[1]) : nil }
            (weather, nightWeather) = try (parse("--city-weather", Weather.init(rawValue:)) ?? .auto, parse("--city-night-weather", Weather.init(rawValue:)))
            theme = try parse("--theme", AppTheme.init(rawValue:)) ?? .graphite
            fantasy = try parse("--city-fantasy", CityFantasyShowcase.init(rawValue:))
            hoverFantasy = try parse("--city-hover-fantasy", CityFantasyKind.init(rawValue:))
            (jobElapsedSeconds, benchFrames) = try (count("--city-job-elapsed-seconds"), count("--bench-frames") ?? 0)
            let maxPreRoll = isCycle ? 360 : 120
            guard (0...Double(maxPreRoll)).contains(preRoll) else { throw ArgumentError("Pre-roll must be between 0 and \(maxPreRoll) seconds") } } }
    static func runIfRequested(_ args: [String] = CommandLine.arguments) -> Int32? {
        guard let command = ["--record-video", "--render-city"].first(where: args.contains) else { return nil }
        do {
            let options = try Options(args, command: command)
            try render(options: options, video: command == "--record-video")
            print("\(command.dropFirst(2)): wrote \(options.outputPath)")
            return 0
        } catch {
            FileHandle.standardError.write(Data("\(command): \(error.localizedDescription)\n".utf8))
            return 1 } }
    @discardableResult static func auditPlacement(scape: CityScape, staticPaths: CitySceneStaticPaths,
        vehicles: CityVehicleFrame? = nil, fantasy: CityFantasyLayout? = nil, carcosa: CityFantasyFrame.YellowKing? = nil,
        ruinTiers: [String: RuinTier]? = nil) -> Int {
        let occupancy = staticPaths.occupancy, plan = staticPaths.placement
        var errors = 0
        func violation(_ message: String) {
            errors += 1
            print("placement-audit VIOLATION: \(message)") }
        func check(_ rect: CGRect, _ tag: CityOccupancy.Tag, _ limits: [CityOccupancy.Tag: CGFloat]) {
            for item in occupancy.footprints {
                guard let clearance = limits[item.tag], tag != item.tag || item.rect != rect else { continue }
                let dx = max(item.rect.minX - rect.maxX, 0, rect.minX - item.rect.maxX)
                let dy = max(item.rect.minY - rect.maxY, 0, rect.minY - item.rect.maxY)
                if hypot(dx, dy) < clearance - 0.001 || (clearance == 0 && rect.intersects(item.rect)) {
                    violation("\(tag) at \(rect) vs \(item.tag) at \(item.rect)") } }
            for shape in occupancy.polygons {
                guard let gap = limits[shape.tag] else { continue }
                if shape.intersects(rect: rect.insetBy(dx: 0.001 - gap, dy: 0.001 - gap)) {
                    violation("\(tag) at \(rect) vs \(shape.tag)") } } }
        func surface(_ rect: CGRect, _ z: CGFloat) {
            if CityPlacementResolver.surfaceZ(of: rect, scape: scape, occupancy: occupancy) != z {
                violation("Wrong elevation \(z) at \(rect)") } }
        for prop in plan.props {
            let rect = prop.rotatedFootprintRect
            check(rect, .prop, CityOccupancy.propBlockers)
            surface(rect, prop.z) }
        let control = scape.trafficControl
        let signals = control.controls.filter { $0.kind == .signal }.flatMap(\.approaches)
        if plan.trafficSignals.map(\.approach).sorted() != signals.sorted() ||
            plan.stopSigns.count != control.stopApproachCount { violation("Missing traffic poles") }
        for rect in plan.trafficSignals.map(\.footprint) + plan.stopSigns.map(\.footprint) {
            check(rect, .lamp, CityPlacementResolver.trafficPostBlockers)
            surface(rect, 0) }
        let slabs = occupancy.footprints.filter { $0.tag == .plot }
        func street(_ rect: CGRect, _ z: CGFloat, parked: Bool) {
            if parked { check(rect, .parkedCar, CityOccupancy.parkedCarBlockers) }
            if z != 0 || slabs.contains(where: { $0.rect.intersects(rect) }) { violation("Off street: \(rect)") } }
        for spot in plan.fleetSpots.values { street(spot.footprint, spot.surfaceZ, parked: true) }
        for spot in plan.commuteSpots.values.joined() { street(spot.footprint, spot.surfaceZ, parked: true) }
        if let vehicles {
            for car in vehicles.commuteByPlotID.values.joined() {
                street(car.groundFootprint, car.surfaceZ - CityBridge.shared.surfaceZ(at: car.worldPosition), parked: false) }
            for unit in vehicles.ambient where unit.response != nil {
                let body = unit.groundFootprint
                street(body, unit.surfaceZ, parked: false)
                func checkOverlap(_ other: CityVehicle) {
                    if other.id != unit.id && body.intersects(other.groundFootprint) { violation("Response vehicle \(unit.id) overlaps \(other.id)") } }
                vehicles.ambient.forEach(checkOverlap)
                vehicles.queue.forEach(checkOverlap)
                vehicles.commuteByPlotID.values.joined().forEach(checkOverlap) } }
        let gaps = Dictionary(uniqueKeysWithValues: CityWorldDirector.meadowActivityBlockers.map { ($0, CityFantasySites.siteGap) })
        for site in plan.fantasy.footprints { check(site.rect, .activity, gaps) }
        fantasy?.eldritchViolations(bounds: staticPaths.groundWorldBounds).forEach(violation)
        if let king = carcosa {
            let court = scape.plots.first { $0.id == king.plotID }.flatMap { plot in
                (ruinTiers?[plot.id] ?? RuinTier.tier(for: plot))?.dark == true
                    ? CityCarcosaCourt(plot: plot, world: staticPaths.worldLayout, occupancy: occupancy) : nil }
            if court != king.court { violation("Carcosa has no dry drained courtyard on \(king.plotID)") }
            else { for beat in 0..<4 {
                let stage = CityVoxelEldritch.theaterModel(beat).worldBox(at: king.court.center, z: king.floor)
                let body = CityVoxelEldritch.yellowKingModel(beat).worldBox(at: king.court.throne, z: king.z)
                if stage.minZ != king.floor || !king.footprint.cityInset(-0.001).contains(stage.footprint)
                    || !king.footprint.contains(body.footprint) || body.minZ <= king.court.paving {
                    violation("Carcosa pose \(beat) leaves its grounded courtyard on \(king.plotID)") } } } }
        errors += CityVoxelCivic.auditPlacement(scape: scape) + CityVoxelTerrain.auditHills(staticPaths: staticPaths)
        errors += CanyonTerrain.auditPlacement(plots: scape.plots, terrain: staticPaths.canyon)
        print("placement-audit: \(plan.props.count) props, total violations=\(errors)")
        return errors }
    private static func shamblerFocus(_ agents: [CityAgentFrame]) -> CGPoint? {
        agents.first { $0.state == .shambleZombie || $0.state == .mutateBurst || $0.state == .climb }
            .map { IsoProjection.project($0.x, $0.y, $0.z + 0.5) } }
    private static func fantasyFocus(_ fantasy: CityFantasyFrame, kaiju: CityWorldDirector.KaijuPose,
                                     agents: [CityAgentFrame], showcase: CityFantasyShowcase?) -> CGPoint? {
        switch showcase {
        case .alien: return fantasy.alien.map { IsoProjection.project($0.landing.center.x, $0.landing.center.y, 3) }
        case .meteor: return fantasy.meteor.map { IsoProjection.project($0.site.x, $0.site.y, 3) }
        case .zombies: return shamblerFocus(agents)
        case .kaijuBeam: return kaiju.strikeFocus
        case .golemWard: return IsoProjection.project(fantasy.golem.center.x, fantasy.golem.center.y, 4)
        case .dragon: return fantasy.dragon.map { IsoProjection.project($0.x, $0.y, $0.z * 0.7) }
        case .cthulhu: return fantasy.cthulhu.map { IsoProjection.project($0.site.x, $0.site.y, 10) }
        case .yellowKing: return fantasy.yellowKing.map { IsoProjection.project($0.x, $0.y, $0.z + CityVoxelEldritch.yellowKingHeight / 2) }
        case .eldritch:
            return [
                fantasy.cthulhu.map { IsoProjection.project($0.site.x, $0.site.y, 5) },
                fantasy.yellowKing.map { IsoProjection.project($0.x, $0.y, $0.z) }, IsoProjection.project(kaiju.x, kaiju.y, 10),
                IsoProjection.project(fantasy.golem.center.x, fantasy.golem.center.y, 3),
            ].reduce(CGRect.null) { bounds, p in p.map { bounds.union(CGRect(origin: $0, size: .zero)) } ?? bounds }.cityCenter
        case nil:
            if let king = fantasy.yellowKing { return IsoProjection.project(king.x, king.y, king.z + CityVoxelEldritch.yellowKingHeight / 2) }
            if let beast = fantasy.cthulhu { return IsoProjection.project(beast.site.x, beast.site.y, 10) }
            if let meteor = fantasy.meteor { return IsoProjection.project(meteor.site.x, meteor.site.y, 4) }
            return nil } }
    /// Projected point over a mythic entity for `--city-hover-fantasy`.
    private static func fantasyHoverPoint(_ fantasy: CityFantasyFrame, agents: [CityAgentFrame], kind: CityFantasyKind) -> CGPoint? {
        switch kind {
        case .cthulhu:
            return fantasy.cthulhu.map {
                IsoProjection.project($0.site.x, $0.site.y, CityVoxelEldritch.abyssBaseZ
                    + ($0.stage == .risen ? CityVoxelEldritch.cthulhuHeight * 0.5 : 0.8)) }
        case .yellowKing:
            return fantasy.yellowKing.map { IsoProjection.project($0.x, $0.y, $0.z + CityVoxelEldritch.yellowKingHeight * 0.5) }
        case .meteor: return fantasy.meteor.map { IsoProjection.project($0.site.x, $0.site.y, 0.3) }
        case .dragon: return fantasy.dragon.map { IsoProjection.project($0.x, $0.y, $0.z) }
        case .alien: return fantasy.alien?.scouts.first.map { IsoProjection.project($0.x, $0.y, $0.z + 0.3) }
        case .zombie: return shamblerFocus(agents)
        case .fairyRing: return fantasy.fairy.map { IsoProjection.project($0.center.x, $0.center.y, 0.15) } } }
    // Captured scheduler data round-trips through the same model as live snapshots.
    private static func fixture(_ name: String, _ date: Date) -> ClusterSnapshot {
        let bundle = Bundle.main.url(forResource: "ColbyGPUCluster_ColbyGPUCluster", withExtension: "bundle")
            .flatMap(Bundle.init(url:)) ?? Bundle.module
        guard let url = bundle.url(forResource: name, withExtension: "json", subdirectory: "Scenarios"), let data = try? Data(contentsOf: url),
              var snapshot = try? JSONDecoder().decode(ClusterSnapshot.self, from: data) else {
            preconditionFailure("Missing or invalid bundled scenario: \(name)") }
        let shift = date.timeIntervalSince(snapshot.generatedAt)
        snapshot.generatedAt = date
        snapshot.telemetry?.sampledAt?.addTimeInterval(shift)
        return snapshot }
    static func demoSnapshot(date: Date = .now) -> ClusterSnapshot { fixture("demo", date) }
    static func civicSnapshot(date: Date = .now) -> ClusterSnapshot { fixture("civic", date) }
    static func colbySnapshot(date: Date = .now) -> ClusterSnapshot { fixture("colby", date) }
    private static func usage(_ gpu: GPUResource, _ used: Int?) -> GPUResource {
        .init(gpuType: gpu.gpuType, profile: gpu.profile, vramGB: gpu.vramGB, count: gpu.count, used: used) }
    private static func mapNodes(_ input: ClusterSnapshot, _ transform: (ClusterNode) -> ClusterNode) -> ClusterSnapshot {
        var snapshot = input
        snapshot.nodes = input.nodes.map(transform)
        snapshot.cpuNodes = input.cpuNodes.map(transform)
        return snapshot }
    private static func stamp(_ snapshot: inout ClusterSnapshot, at date: Date) {
        snapshot.generatedAt = date
        snapshot.telemetry?.sampledAt = date }
    static func healthySnapshot(_ snapshot: ClusterSnapshot) -> ClusterSnapshot {
        var snapshot = mapNodes(snapshot) { node in
            let count = node.gpuCount, large = count >= 4, used = node.allocatedGPUCount / (large ? 2 : 1)
            let status: NodeStatus = count > 0 ? (used == 0 ? .idle : used == count ? .busy : .partial)
                : node.acceptsAllocations ? node.status : .idle
            let (state, label) = switch status {
            case .idle: ("IDLE", "Idle")
            case .busy: ("ALLOCATED", "Allocated")
            default: ("MIXED", "Mixed") }
            return ClusterNode(name: node.name, gres: large ? node.gres.map { usage($0, used) } : node.gres,
                state: state, status: status, stateLabel: label, jobs: large ? Array(node.jobs.prefix(used)) : node.jobs,
                cpu: node.cpu, memoryMB: node.memoryMB, kind: node.kind, partitions: node.partitions) }
        snapshot.pending = []
        // Cool every GPU below the hot threshold: a healthy city stirs nothing.
        if var telemetry = snapshot.telemetry {
            for (name, var node) in telemetry.nodes {
                for index in node.devices.indices {
                    node.devices[index].temperatureCelsius = node.devices[index].temperatureCelsius
                        .map { min($0, ClusterMood.hotTemperatureCelsius - 12) }
                    node.devices[index].utilizationPercent = node.devices[index].utilizationPercent.map { min($0, 70) } }
                telemetry.nodes[name] = node }
            snapshot.telemetry = telemetry }
        return snapshot }
    /// `--city-drain <node>`: that node drains with its work evicted.
    static func drainedSnapshot(_ snapshot: ClusterSnapshot, node name: String) throws -> ClusterSnapshot {
        guard snapshot.nodes.contains(where: { $0.name == name }) || snapshot.cpuNodes.contains(where: { $0.name == name }) else {
            throw ArgumentError("No node \(name) to drain") }
        return mapNodes(snapshot) { node in
            guard node.name == name else { return node }
            return .init(name: node.name, gres: node.gres.map { usage($0, 0) }, state: "DRAIN", status: .drain,
                stateLabel: "Draining", jobs: [], cpu: node.cpu.map { .init(total: $0.total, allocated: 0) },
                memoryMB: node.memoryMB, kind: node.kind, partitions: node.partitions) } }
    private static func render(options: Options, video: Bool) throws { let previousPin = CityPalette.pinnedDayFraction
        CityPalette.pinnedDayFraction = options.dayFraction
        defer { CityPalette.pinnedDayFraction = previousPin }
        let paletteFrame = CityPalette.frame(date: options.date, demo: false)
        let scenario = options.scenario, finish = ["handoff", "outbreak", "meteor", "lifecycle"].contains(scenario)
        let cycle = options.isCycle ? CityRenderBenchmark.Cycle(start: options.date - options.preRoll) : nil
        var prior: ClusterSnapshot?
        var snapshot = try cycle?.snapshot ?? captureSnapshot(options, prior: &prior)
        if cycle == nil {
            if options.flags.contains("--city-healthy") { snapshot = healthySnapshot(snapshot) }
            if let node = options.values["--city-drain"] ?? (options.fantasy == .zombies ? snapshot.nodes.first?.name : nil) {
                snapshot = try drainedSnapshot(snapshot, node: node) }
            if let seconds = options.jobElapsedSeconds { snapshot = withRunningElapsed(snapshot, seconds: seconds) } }
        var scape = cycle?.scape ?? CityScape.build(snapshot: snapshot)
        let staticPaths = cycle?.paths ?? CitySceneStaticPaths(scape: scape), accelerated = scenario == "decay" || scenario == "canyon"
        let director = cycle?.director ?? CityWorldSimulation(durations: accelerated
            ? .init(weathered: 1, overgrown: 2, derelict: 3, reclaimed: 4)
            : scenario == "lifecycle" ? .init(weathered: 18, overgrown: 23, derelict: 29, reclaimed: 35)
            : finish && scenario != "handoff" ? .init(weathered: 4, overgrown: 9, derelict: 14, reclaimed: 20) : .standard)
        let leadTime = options.preRoll > 0 ? options.preRoll : (options.arrivals == nil ? 10 : 3.5)
        let observedAt = options.date - (scenario == "shroud" ? 190 : leadTime)
        func observe(_ input: ClusterSnapshot, in world: CityScape, settled: Bool, crashes: [Crash] = []) {
            director.reconcile(scape: world, date: input.generatedAt, reduceMotion: settled, identity: options.identity,
                observation: .init(snapshot: input, telemetry: input.telemetry ?? .empty,
                    crashes: crashes, kaijuStrike: scenario == "w29-fire" && input.generatedAt >= observedAt,
                    islandDrill: ["outbreak", "w29-fire"].contains(scenario) && input.generatedAt >= observedAt)) }
        var nextPoll = 1.0
        func fixtureFrame(_ date: Date, _ band: ZoomBand, _ palette: CityPaletteFrame) -> CityFrameState {
            let elapsed = date.timeIntervalSince(observedAt)
            if scenario == "w29-fire", elapsed >= 3, nextPoll == 1, let state = director.worldState,
               let firefighter = state.combat.bodies.first(where: { $0.kind == .fireman }) {
                let f = state.field, p = CGPoint(x: CGFloat(firefighter.p.x), y: CGFloat(firefighter.p.y))
                if let cell = f.cells(in: p.citySquare(6)).filter({ f.flags[$0] & WorldField.road != 0 })
                    .min(by: { f.center($0).cityDistance(p) < f.center($1).cityDistance(p) }) {
                    nextPoll = .infinity; stamp(&snapshot, at: date)
                    observe(snapshot, in: scape, settled: false, crashes: [.init(cell: cell, id: "drill-wreck", ignites: true)]) } }
            if finish, elapsed >= nextPoll {
                nextPoll = floor(elapsed) + 1
                if elapsed >= CityWorldDirector.handoffDelay, let prior, promoteHandoff(&snapshot, prior: prior) {
                    scape = scape.updatingActivity(from: snapshot) }
                stamp(&snapshot, at: date)
                observe(snapshot, in: scape, settled: false) }
            let weather = options.weather(at: palette.sample)
            return director.frame(scape: scape, staticPaths: staticPaths, date: date, band: band, reduceMotion: false,
                moodOverride: weather.tier.map { director.mood.withWeatherTier($0) }, lightningFlashOverride: weather.lightningFlash,
                sample: palette.sample, fantasyShowcase: scenario == "w29-gpu" ? .zombies : options.fantasy) }
        if cycle == nil {
            stamp(&snapshot, at: observedAt)
            if var prior {
                stamp(&prior, at: observedAt - 12)
                let before = scape.updatingActivity(from: prior)
                observe(prior, in: before, settled: true)
                _ = director.frame(scape: before, staticPaths: staticPaths, date: prior.generatedAt, band: .city, reduceMotion: true) }
            if scenario == "shift" || scenario == "stalled" {
                for delay in [32.0, 16.0] {
                    let instant = observedAt - delay
                    var poll = scenario == "shift" ? shiftSnapshot(date: instant) : snapshot
                    stamp(&poll, at: instant)
                    observe(poll, in: scape, settled: true) }
            } else if accelerated {
                for seconds in (1...4).reversed() {
                    let instant = observedAt - Double(seconds)
                    let earlier = scenario == "decay" ? decaySnapshot(date: instant, used: seconds + 1, count: 8) : colbySnapshot(date: instant)
                    observe(earlier, in: CityScape.build(snapshot: earlier), settled: true) } }
            if let name = options.arrivals {
                var before = snapshot
                stamp(&before, at: observedAt - 6.5)
                guard let index = before.nodes.firstIndex(where: { $0.name == name && !$0.jobs.isEmpty }) else {
                    throw ArgumentError("No jobs to replay on \(name)") }
                before.nodes[index].jobs = []
                observe(before, in: CityScape.build(snapshot: before), settled: false) }
            observe(snapshot, in: scape, settled: false)
            if options.fantasy == .eldritch { director.triggerUFOInvestigate(at: options.date - 6) }
            if options.preRoll > 0 || options.arrivals != nil {
                for i in 0..<Int(ceil(leadTime * 12)) { _ = fixtureFrame(observedAt + Double(i) / 12, .city, paletteFrame) }
            } else if options.fantasy != nil {
                for offset in fantasyWarmup { _ = fixtureFrame(options.date + offset, .province, paletteFrame) }
            } else if scenario == "incidents" {
                for i in -16..<0 { _ = fixtureFrame(options.date + Double(i) / 8, .city, paletteFrame) } } }
        func tick(_ elapsed: Double, _ band: ZoomBand, _ palette: CityPaletteFrame) -> CityFrameState {
            guard let cycle else { return fixtureFrame(options.date + elapsed, band, palette) }
            let frame = cycle.frame(options.preRoll + elapsed, band: band)
            (scape, snapshot) = (cycle.scape, cycle.snapshot)
            return frame }
        var camera = Self.fittedCamera(scape, staticPaths, in: options.size)
        let viewportCenter = CGPoint(x: options.size.width / 2, y: options.size.height / 2)
        func centerCamera(on point: CGPoint) { Self.center(&camera, on: point, in: options.size) }
        if let fixedScale = options.cameraScale {
            let fittedCenter = camera.invert(viewportCenter)
            camera.scale = fixedScale.clamped(to: CityCamera.minimumScale...CityCamera.scaleRange.upperBound)
            centerCamera(on: fittedCenter)
        } else if options.zoom != 1 { camera.zoom(by: options.zoom, anchor: viewportCenter) }
        let overview = camera, band = ZoomBand(scale: camera.scale), frame = tick(0, band, paletteFrame)
        if let focusNode = options.values["--city-focus"] {
            guard let plot = scape.plots.first(where: { $0.id == focusNode || $0.node.name == focusNode }) else {
                throw ArgumentError("No plot matches --city-focus \(focusNode)") }
            let deck = plot.isCivic ? frame.sitePoses[plot.id]?.deckZ : nil
            centerCamera(on: IsoProjection.project(plot.footprint.midX, plot.footprint.midY, deck ?? 0)) }
        if options.focuses("port") {
            let pier = CityVoxelWaterfront.pivot, berth = CityVehicleSystem.ferryDock.mooring
            centerCamera(on: IsoProjection.project((pier.x + berth.x) / 2, (pier.y + berth.y) / 2)) }
        if options.focuses("camp"), let camp = staticPaths.campgrounds.first {
            centerCamera(on: IsoProjection.project(camp.center.x, camp.center.y)) }
        if options.focuses("titan") {
            let center = frame.fantasy.golem.center
            let bounds = CityVoxelTitan.resting.projectedBounds(at: IsoProjection.project(center.x, center.y, CityVoxelGolemMeadow.floorZ))
            centerCamera(on: bounds.cityCenter) }
        if options.focuses("fantasy"), let point = fantasyFocus(frame.fantasy, kaiju: frame.kaiju, agents: frame.agents, showcase: options.fantasy) { centerCamera(on: point) }
        else if options.focuses("ufo") { centerCamera(on: IsoProjection.project(frame.ufo.x, frame.ufo.y, frame.ufo.altitude * 0.45)) }
        else if options.focuses("kaiju") { centerCamera(on: IsoProjection.project(frame.kaiju.x, frame.kaiju.y, 8)) }
        else if options.focuses("balloon") {
            let a = CityRenderer.balloonAnchor(model: frame.balloon, bounds: staticPaths.groundWorldBounds)
            centerCamera(on: IsoProjection.project(a.x, a.y, a.z)) }
        func target(_ query: String, traffic: Bool) throws -> CGPoint {
            let parts = query.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            let kind = String(parts[0]), index = parts.count == 2 ? Int(parts[1]) ?? 0 : 0
            if traffic {
                let points: [CGPoint] = switch kind {
                case "signal": scape.trafficControl.controls.filter { $0.kind == .signal }.map(\.intersection.point)
                case "bridge": [CGPoint(x: CityBridge.deck.midX, y: CityBridge.deck.midY)]
                case "stop": staticPaths.placement.stopSigns.map(\.position)
                default: [] }
                if points.indices.contains(index) { return IsoProjection.project(points[index].x, points[index].y, 0.6) }
            } else {
                let matches = scape.plots.compactMap { staticPaths.placement.activities[$0.id] }.filter { "\($0.kind)" == kind }
                if matches.indices.contains(index) { let a = matches[index]; return IsoProjection.project(a.x, a.y, a.z + 0.7) } }
            throw ArgumentError("No matching focus target: \(query)") }
        if let query = options.values["--city-focus-activity"] { centerCamera(on: try target(query, traffic: false)) }
        if let query = options.values["--city-focus-traffic"] { centerCamera(on: try target(query, traffic: true)) }
        var stages = director.effectiveStages(at: options.date)
        // State-comparison fixtures hold massing constant: only architectural
        // treatment changes, not job-progress-driven construction density.
        if ["allocated", "free", "drained", "unknown"].contains(options.scenario) {
            stages = Dictionary(uniqueKeysWithValues: scape.plots.map { ($0.id, 10) }) }
        var renderer = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: false, densityStages: stages)
        if ProcessInfo.processInfo.environment["CITY_PLACEMENT_AUDIT"] != nil {
            auditPlacement(scape: scape, staticPaths: staticPaths, vehicles: frame.vehicles,
                           fantasy: director.fantasyLayout(scape: scape, staticPaths: staticPaths),
                           carcosa: frame.fantasy.yellowKing, ruinTiers: frame.directives.ruinTiers) }
        if let id = options.values["--city-focus-agent"] {
            let parts = id.split(separator: "#", maxSplits: 1), ordinal = parts.count > 1 ? Int(parts[1]) ?? 0 : 1
            let pose = parts.first.map(String.init) ?? id
            let matches = frame.agents.filter {
                $0.opacity > 0.5 && (pose == "hoist" ? $0.scaffoldLift != nil : $0.state.rawValue == pose) }
            guard let agent = frame.agents.first(where: { $0.id == id })
                ?? (ordinal > 0 && ordinal <= matches.count ? matches[ordinal - 1] : nil) else {
                let choices = frame.agents.map { "\($0.id):\($0.state.rawValue)" }
                throw ArgumentError("No agent \(id). Available: \(choices.joined(separator: ", "))") }
            centerCamera(on: IsoProjection.project(agent.x, agent.y, agent.z + 0.75)) }
        let focus = options.values["--city-focus-live"]
        let track = try focus.flatMap { $0 == "overview" ? nil : try liveFocus($0, frame, scape, staticPaths) }
        if focus == "overview" { camera = overview }
        if let point = track?(frame) { centerCamera(on: point) }
        if let center = options.cameraCenter { centerCamera(on: center) }
        let sweep = options.values["--city-sweep-to"]
        let endFocus = try sweep.map { try liveFocus($0, frame, scape, staticPaths) }
        let cameraSnapshot = camera
        var hoverPoint = options.hover
        if let kind = options.hoverFantasy {
            guard let point = fantasyHoverPoint(frame.fantasy, agents: frame.agents, kind: kind) else {
                throw ArgumentError("No \(kind.rawValue) in this frame to hover over") }
            hoverPoint = cameraSnapshot.apply(point) }
        let hitSink = hoverPoint == nil ? nil : CitySceneHitSink()
        let queuePlot = options.values["--city-queue-hud"].flatMap { name in scape.plots.first { $0.node.name == name } }
        var surface = Surface(renderer, snapshot: snapshot, size: options.size, scale: options.renderScale)
        func refreshRenderer(at date: Date, interacting: Bool = false) {
            if cycle != nil || finish || prior != nil { stages = director.effectiveStages(at: date) }
            if renderer.scape.observationID != scape.observationID || renderer.isInteracting != interacting {
                renderer = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: false,
                    densityStages: stages, isInteracting: interacting)
                surface = Surface(renderer, snapshot: snapshot, size: options.size, scale: options.renderScale)
            } else { renderer.densityStages = stages } }
        var plate: CityBaseFrame?, trace = Data(), loggedWorld: WorldSnapshot?
        let logCombat = video && ProcessInfo.processInfo.environment["CITY_CAPTURE_MAP"] == "1"
        func image(_ index: Int, _ count: Int) throws -> CGImage {
            let elapsed = options.speed * Double(index) / Double(options.fps), date = options.date + elapsed
            if let end = options.endFraction {
                CityPalette.pinnedDayFraction = options.dayFraction + (end - options.dayFraction) * Double(index) / Double(max(1, count - 1)) }
            if let endFocus, let goal = endFocus(frame) {
                let u = Double(index) / Double(max(1, count - 1)), pan = cityEase((u - 0.12) / 0.76)
                let start = cameraSnapshot.invert(viewportCenter), wide = min(1.04, cameraSnapshot.scale)
                camera.scale = wide + (cameraSnapshot.scale - wide) * cityEase(abs(2 * u - 1))
                centerCamera(on: CGPoint(x: start.x + (goal.x - start.x) * pan, y: start.y + (goal.y - start.y) * pan)) }
            let band = ZoomBand(scale: camera.scale)
            let palette = CityPalette.frame(date: date, demo: false), state = index == 0 ? frame : tick(elapsed, band, palette)
            let w = state.directives.world
            if logCombat, w.step != loggedWorld?.step {
                func coords(_ p: SIMD3<Float>) -> [Float] { [p.x, p.y, p.z] }
                func xy(_ p: CGPoint) -> [CGFloat] { [p.x, p.y] }
                let bodies: [[String: Any]] = w.combat.bodies.map { b in
                    ["id": b.id, "kind": "\(b.kind)", "plot": b.plot == 0 ? "" : w.field.plotIDs[Int(b.plot) - 1],
                     "p": coords(b.p), "v": coords(b.v), "hp": b.hp, "tactic": "\(b.tactic)", "surface": "\(b.surface)",
                     "since": b.since, "floor": b.floor, "target": b.target, "aim": b.aim.map(coords) ?? []] }
                let events: [[String: Any]] = (w.combat.events + w.combat.retirements.values.sorted { $0.body < $1.body })
                    .filter { $0.step > (loggedWorld?.step ?? -1) }.map {
                        ["kind": "\($0.kind)", "step": $0.step, "body": $0.body, "from": coords($0.from), "to": coords($0.to)] }
                let crews: [[String: Any]] = w.crews.filter { [.golem, .utility, .tow].contains($0.role) }.map { c in
                    ["role": c.role.rawValue, "slot": c.slot, "phase": "\(c.phase)", "plot": c.plot, "p": xy(c.position(w.alpha))] }
                let haul: [[String: Any]] = w.wrecks.values.sorted { $0.cell < $1.cell }.map { crash in
                    ["id": crash.id, "cell": crash.cell, "tow": crash.tow, "p": xy(CityRenderer.wreckPose(crash, in: w).point)] }
                let repairs = w.plots.compactMapValues { plot -> [String: Any]? in
                    guard plot.repairing || plot.buildings.contains(where: {
                        $0.integrity < 1 || (loggedWorld?.building($0.id)?.integrity ?? $0.integrity) != $0.integrity
                    }) else { return nil }
                    return ["repairing": plot.repairing, "integrity": plot.buildings.map(\.integrity), "breaches": plot.buildings.map { $0.breaches.count }] }
                let cleared = loggedWorld.map { old in w.field.rubble.indices.compactMap { i -> [String: Any]? in
                    let before = old.field.rubble[i], after = w.field.rubble[i]
                    return before > after ? ["cell": i, "p": xy(w.field.center(i)), "from": before, "to": after] : nil } } ?? []
                let k = state.kaiju
                let row: [String: Any] = ["step": w.step, "time": w.simTime, "frame": index, "bodies": bodies, "events": events,
                    "drop": w.crews.compactMap { $0.air?.drop }.map { [$0.x, $0.y, $0.z] }, "impulseSites": w.combat.sites.map(xy),
                    "wrecks": w.wrecks.keys.sorted(), "wreckPoses": haul, "crews": crews, "repairs": repairs, "rubbleDrops": cleared,
                    "craters": w.craters.keys.sorted(), "zones": w.containments.mapValues { "\($0.phase)" },
                    "abyss": state.fantasy.cthulhu.map { ["stage": "\($0.stage)", "site": xy($0.site)] as [String: Any] } ?? [:],
                    "kaiju": ["p": [k.x, k.y], "stride": k.stride, "phase": k.step, "feet": w.combat.feet.map(xy)] as [String: Any],
                    "thermal": k.target.map { [$0.x, $0.y, k.targetZ] } ?? []]
                trace.append(try JSONSerialization.data(withJSONObject: row, options: .sortedKeys)); trace.append(10)
                loggedWorld = w }
            if index > 0 { refreshRenderer(at: date, interacting: sweep != nil && index + 1 < count) }
            if options.cameraCenter == nil && sweep == nil {
                if let point = track?(state) { centerCamera(on: point) }
                else if focus == nil, options.focuses("titan"), let foot = state.fantasy.golem.location {
                    centerCamera(on: IsoProjection.project(foot.x, foot.y, 5)) } }
            let request = surface.request(at: camera, palette: palette, storm: state.mood.tier == .storm, roads: state.roadCondition)
            let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: options.size)
            if plate.map({ CityBaseLayerPolicy.covers($0.key, desired: request.key, visible: visible, scale: camera.scale) }) != true {
                plate = CityGroundPlate.render(request) }
            guard let plate, let output = composite(renderer, date: date, frame: state, sample: palette.sample,
                camera: camera, band: band, plate: plate, size: options.size, scale: options.renderScale,
                theme: options.theme, hover: hoverPoint, hitSink: hitSink, queuePlot: queuePlot) else {
                throw ArgumentError("Could not render frame \(index)") }
            return output }
        if video {
            try record(options, image: image)
            if logCombat { try trace.write(to: URL(fileURLWithPath: options.outputPath).deletingPathExtension().appendingPathExtension("combat.jsonl"), options: .atomic) }
            return }
        try save(image(0, 1), to: URL(fileURLWithPath: options.outputPath))
        print("render-city: weather=\(frame.mood.tier) scale=\(cameraSnapshot.scale) band=\(band)")
        if ProcessInfo.processInfo.environment["CITY_CAPTURE_MAP"] != nil {
            for p in scape.plots { print("\(p.id): \(p.footprint.cityCenter) \(frame.activityText(for: p.id))") }
            for car in frame.vehicles.queue { print("\(car.reasonText): \(car.worldPosition)") }
            for car in frame.vehicles.ambient where car.response != nil {
                print("response \(car.id) \(car.reasonText) \(car.incidentPlot ?? "") parked=\(car.parked) \(car.worldPosition)") }
            let world = frame.directives.world
            for a in frame.agents where !a.shelteredIndoors && a.opacity > 0 {
                print("agent \(a.id) \(a.state) \(a.infectionOrigin ?? a.plotID ?? "-") \(a.x),\(a.y),\(a.z) \(a.reasonText)") }
            for c in world.crews where c.air != nil { print("\(c.id) \(c.phase) \(c.plot) \(c.position(world.alpha)) \(c.air!)") }
            for (id, zone) in world.containments { print("cordon \(id) \(zone.phase) walls=\(zone.walls.count) cells=\(zone.cells.count)") }
            for event in world.log.events { print("world \(event)") }
            for stop in CityRenderBenchmark.stops(frame, scape, staticPaths) { print("stop \(stop.kind) \(stop.id) \(IsoProjection.unproject(stop.focus))") }
            for fire in world.fires { print("fire \(fire.plotID) \(fire.point) intensity=\(fire.intensity) mass=\(fire.mass)") }
            print("construction \(world.plots.filter { $0.value.life == .foundations }.keys.sorted()) occupied rooms \(frame.occupiedRooms.count)")
            let f = frame.fantasy
            print("kaiju \(frame.kaiju.x),\(frame.kaiju.y) beam \(f.kaiju.skyBeam) target \(String(describing: f.kaiju.target)) z \(frame.kaiju.targetZ) \(String(describing: frame.kaiju.strike))")
            print("UFO \(frame.ufo.x),\(frame.ufo.y) z=\(frame.ufo.altitude) golem \(f.golem.center)")
            print("rim \(String(describing: f.cthulhu?.site)) king \(String(describing: f.yellowKing)) meteor \(String(describing: f.meteor))") }
        if options.benchFrames > 0 {
            benchmarkFrames(options: options, camera: cameraSnapshot, band: band, paletteFrame: paletteFrame) { elapsed in
                let state = tick(elapsed, band, paletteFrame)
                refreshRenderer(at: options.date + elapsed, interacting: true)
                return (state, renderer, surface) } } }
    fileprivate static func fittedCamera(_ scape: CityScape, _ paths: CitySceneStaticPaths, in size: CGSize) -> CityCamera {
        CityCamera.fitting(worldScreenBounds: CitySceneView.framedWorldBounds(scape: scape, staticPaths: paths),
            in: size, margin: 24, labelInset: 30) }
    static func center(_ camera: inout CityCamera, on point: CGPoint, in size: CGSize) {
        camera.translation = CGSize(width: size.width / 2 - point.x * camera.scale, height: size.height / 2 - point.y * camera.scale) }
    /// Frame actual actors and response geometry without changing their simulation.
    private static func liveFocus(_ query: String, _ frame: CityFrameState, _ scape: CityScape, _ paths: CitySceneStaticPaths) throws -> (CityFrameState) -> CGPoint? {
        let parts = query.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let shot = parts.first.map(String.init) ?? "", scope = parts.dropFirst().first.map(String.init), world = frame.directives.world
        func match(_ id: String?) -> Bool {
            guard let scope else { return true }
            return scope == id || scape.plots.contains { $0.id == id && $0.node.name == scope } }
        func vehicle(_ car: CityVehicle) -> CGPoint { IsoProjection.project(car.x, car.y, car.surfaceZ + 0.7) }
        switch shot {
        case "fireHeli", "milHeli":
            if let c = world.crews.first(where: { $0.id == shot && $0.phase != .idle && match($0.plot) }),
               let ordinal = world.field.ordinal[c.plot] {
                let p = c.lane.end, deck = world.surfaceZ(ordinal: ordinal)
                let focus = IsoProjection.project(p.x, p.y, deck + (c.role == .fire ? 5 : 7))
                return { _ in focus } }
        case "thermal":
            if let strike = frame.kaiju.strike, match(strike.plotID) {
                let point = frame.kaiju.strikeFocus
                return { _ in point } }
        case "meteor":
            if let m = frame.fantasy.meteors.first(where: { match($0.plotID) }) {
                let entry = CityWorldDirector.meteorPosition(site: m.site, fall: 0)
                let sky = IsoProjection.project(entry.x, entry.y, entry.z), land = IsoProjection.project(m.site.x, m.site.y, 2)
                return { state in
                    let fall = state.fantasy.meteors.first { $0.plotID == m.plotID }?.fall ?? 1
                    let u = 0.53 * (1 - CityWorldPolicy.smoothstep(0.05, 1, fall))
                    return CGPoint(x: land.x + (sky.x - land.x) * u, y: land.y + (sky.y - land.y) * u) } }
        case "wreck", "wall", "boat", "crater", "closure", "foundations", "reservation":
            if let stop = CityRenderBenchmark.stops(frame, scape, paths).first(where: { $0.kind == shot && match($0.id) }) {
                return { _ in stop.focus } }
        case "depot":
            if !world.field.depot.isNull {
                let point = world.field.depot.cityCenter.cityProjection
                return { _ in point } }
        case "fire":
            if let id = world.fires.first(where: { match($0.plotID) || scope == String($0.id) })?.id {
                return { $0.directives.world.fires.first { $0.id == id }.map { IsoProjection.project($0.point.x, $0.point.y, $0.z) } } }
        case "crew", "utility", "military", "tow":
            if let role = CityResponse(rawValue: (shot == "crew" ? scope : shot) ?? ""),
               let id = frame.vehicles.ambient.first(where: { $0.response == role && (shot == "crew" || match($0.incidentPlot)) })?.id {
                return { $0.vehicles.ambient.first { $0.id == id }.map(vehicle) } }
        case "commute":
            if let plot = scape.plots.first(where: { match($0.id) && frame.vehicles.commuteByPlotID[$0.id]?.contains(where: { !$0.parked }) == true }),
               let car = frame.vehicles.commuteByPlotID[plot.id]?.first(where: { !$0.parked }) {
                return { $0.vehicles.commuteByPlotID[plot.id]?.first { $0.id == car.id }.map(vehicle) } }
        case "cafe", "corgi":
            let cafe = shot == "cafe"
            if let a = frame.agents.first(where: { $0.opacity > 0.5 && match($0.plotID)
                && (cafe ? $0.activity == .cafe : $0.archetype == .corgi && $0.activity == .dogWalk) }) {
                let p = IsoProjection.project(a.x, a.y, a.z + 0.7)
                return { _ in p } }
        default: break }
        throw ArgumentError("No live focus target: \(query)") }
    /// Use the same tile, scale and road revision in every capture mode.
    @MainActor struct Surface { let renderer: CityRenderer, signature: String
        let size: CGSize, displayScale: CGFloat, bounds: CGRect
        init(_ renderer: CityRenderer, snapshot: ClusterSnapshot, size: CGSize, scale: CGFloat) {
            self.renderer = renderer
            signature = CityScape.geometrySignature(of: snapshot)
            self.size = size
            displayScale = scale
            bounds = CityBaseLayerPolicy.contentBounds(staticPaths: renderer.staticPaths) }
        func request(at camera: CityCamera, palette: CityPaletteFrame, storm: Bool, roads: CityRoadCondition?) -> CityGroundPlateRequest {
            let key = CityBaseRenderKey.make(geometrySignature: signature, viewport: size,
                displayScale: displayScale, paletteBucket: palette.key, camera: camera,
                band: ZoomBand(scale: camera.scale), storm: storm, content: bounds, roadConditionID: roads?.id)
            return .init(scape: renderer.scape, staticPaths: renderer.staticPaths, sample: palette.sample,
                         key: key, cameraScale: camera.scale, roadCondition: roads) } }
    static func save(_ image: CGImage?, to url: URL) throws {
        guard let image, let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw ArgumentError("PNG encoding failed: \(url.lastPathComponent)") }
        try data.write(to: url, options: .atomic) }
    static func composite(_ renderer: CityRenderer, date: Date, frame: CityFrameState, sample: CityPalette.Sample,
                          camera: CityCamera, band: ZoomBand, plate: CityBaseFrame?, size: CGSize, scale: CGFloat,
                          theme: AppTheme = .graphite, hover: CGPoint? = nil, hitSink: CitySceneHitSink? = nil,
                          queuePlot: CityPlot? = nil) -> CGImage? {
        let displayCamera = CityRenderer.impactCamera(camera, size: size, band: band, fantasy: frame.fantasy,
            reduceMotion: renderer.reduceMotion, interacting: renderer.isInteracting)
        let content = ZStack {
            Canvas { context, size in
                let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: size)
                guard !CityBaseLayerPolicy.hidesBackdrop(plate: plate, visible: visible, paths: renderer.staticPaths) else { return }
                let start = CityFrameProfiler.start()
                renderer.drawBackdrop(context: &context, size: size, sample: sample, beat: frame.beat, date: date,
                    tier: frame.mood.tier, wind: frame.mood.wind, cloudTravel: frame.cloudTravel,
                    shootingStars: frame.fantasy.stars, omens: CitySkyOmens(frame: frame.fantasy))
                CityFrameProfiler.stop(.backdrop, start) }
            Canvas { context, _ in
                guard let plate else { return }
                let exact = CityBaseLayerPolicy.samplesOneToOne(pixelScale: plate.pixelScale, cameraScale: camera.scale, displayScale: scale)
                let image = context.resolve(Image(decorative: plate.image, scale: 1).interpolation(exact ? .none : .medium))
                context.draw(image, in: CityBaseLayerPolicy.destinationRect(tile: plate.projectedRect, camera: displayCamera)) }
            Canvas { context, size in
                renderer.drawLiveOverlay(context: &context, size: size, date: date, sample: sample,
                    palette: theme.palette, camera: camera, band: band, frame: frame, refreshState: .fresh,
                    hoverPoint: hover, selectedPlotID: nil, bubble: nil, hitSink: hitSink) }
            if let queuePlot, let blocker = frame.directives.telemetry.ledger.fullNodeBlocker(for: queuePlot) {
                QueueBlockerReadout(blocker: blocker, palette: theme.palette)
                    .padding(10).background(theme.palette.surface, in: RoundedRectangle(cornerRadius: 8))
                    .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading) } }
        .frame(width: size.width, height: size.height).environment(\.displayScale, scale)
        let output = ImageRenderer(content: content)
        output.scale = scale
        return output.cgImage }
    private static func record(_ options: Options, image: (Int, Int) throws -> CGImage) throws {
        guard let count = Int(exactly: (options.duration * Double(options.fps)).rounded()), count > 0,
              let w = Int(exactly: options.size.width * options.renderScale),
              let h = Int(exactly: options.size.height * options.renderScale), w.isMultiple(of: 2), h.isMultiple(of: 2) else {
            throw ArgumentError("Video requires at least one frame and even pixel dimensions") }
        let destination = URL(fileURLWithPath: options.outputPath)
        let temp = destination.deletingLastPathComponent().appendingPathComponent("\(UUID()).mp4")
        let writer = try AVAssetWriter(outputURL: temp, fileType: .mp4)
        defer {
            if writer.status == .writing { writer.cancelWriting() }
            try? FileManager.default.removeItem(at: temp) }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [AVVideoExpectedSourceFrameRateKey: options.fps,
                                              AVVideoAverageBitRateKey: max(2_000_000, w * h * 6)] as [String: Any]
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ])
        guard writer.canAdd(input) else { throw ArgumentError("Unsupported H.264 output settings") }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? ArgumentError("Cannot start video") }
        func time(_ i: Int) -> CMTime { CMTime(value: Int64(i), timescale: options.fps) }
        writer.startSession(atSourceTime: .zero)
        guard let pool = adaptor.pixelBufferPool else { throw ArgumentError("No video buffer pool") }
        let space = CGColorSpaceCreateDeviceRGB()
        for index in 0..<count {
            try autoreleasepool {
                let frame = try image(index, count)
                while !input.isReadyForMoreMediaData {
                    guard writer.status == .writing else { throw writer.error ?? ArgumentError("Video encoder stopped") }
                    Thread.sleep(forTimeInterval: 0.001) }
                var pixelBuffer: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer) == kCVReturnSuccess,
                      let pixelBuffer, CVPixelBufferLockBaseAddress(pixelBuffer, []) == kCVReturnSuccess else {
                    throw ArgumentError("Cannot allocate video frame") }
                do {
                    defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
                    guard let context = CGContext(data: CVPixelBufferGetBaseAddress(pixelBuffer), width: w, height: h,
                        bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer), space: space,
                        bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue)
                    else { throw ArgumentError("Cannot draw video frame") }
                    context.draw(frame, in: CGRect(x: 0, y: 0, width: w, height: h)) }
                guard adaptor.append(pixelBuffer, withPresentationTime: time(index)) else {
                    throw writer.error ?? ArgumentError("Failed to encode video frame \(index)") } } }
        writer.endSession(atSourceTime: time(count))
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else { throw writer.error ?? ArgumentError("Incomplete video") }
        let files = FileManager.default
        if files.fileExists(atPath: destination.path) { _ = try files.replaceItemAt(destination, withItemAt: temp) }
        else { try files.moveItem(at: temp, to: destination) } }
    private static func benchmarkFrames(options: Options, camera: CityCamera, band: ZoomBand, paletteFrame: CityPaletteFrame,
        sample: (Double) -> (CityFrameState, CityRenderer, Surface)) {
        func printStats(_ label: String, _ samples: [Double]) { let stats = CityRenderBenchmark.stats(samples)
            print(String(format: "bench-frames: %@ n=%d median=%.2fms p95=%.2fms max=%.2fms",
                label, samples.count, stats["p50"]!, stats["p95"]!, stats["max"]!)) }
        var overlay: [Double] = [], base: [Double] = []
        overlay.reserveCapacity(options.benchFrames)
        base.reserveCapacity(options.benchFrames)
        var plate: CityBaseFrame?
        for frame in 1...options.benchFrames {
            // Sweep over the same neighborhood instead of eventually panning
            // the entire city offscreen on a longer benchmark.
            let phase = frame % 24, steps = CGFloat(min(phase, 24 - phase))
            var panned = camera
            panned.translation.width += steps * 3
            panned.translation.height += steps * 1.5
            let elapsed = Double(frame) / 60, date = options.date + elapsed
            let (state, renderer, surface) = sample(elapsed)
            let overlayContent = Canvas { context, size in
                renderer.drawLiveOverlay(context: &context, size: size, date: date, sample: paletteFrame.sample,
                    palette: options.theme.palette, camera: panned, band: band, frame: state, refreshState: .fresh, hoverPoint: nil,
                    selectedPlotID: nil, bubble: nil) }
            .frame(width: options.size.width, height: options.size.height)
            let overlayRenderer = ImageRenderer(content: overlayContent.environment(\.displayScale, options.renderScale))
            overlayRenderer.scale = options.renderScale
            overlay.append(captureTime { _ = overlayRenderer.cgImage }.ms)
            let rendered = captureTime { CityGroundPlate.render(surface.request(at: panned, palette: paletteFrame,
                storm: state.mood.tier == .storm, roads: state.roadCondition)) }
            plate = rendered.value
            base.append(rendered.ms) }
        printStats("liveOverlay", overlay)
        printStats("baseWorld", base)
        if let plate {
            print(String(format: "bench-plate: %dx%d pixelScale=%.4f %.1fMB", plate.image.width, plate.image.height, plate.pixelScale,
                Double(plate.image.bytesPerRow * plate.image.height) / 1_048_576)) } }
    private static func captureSnapshot(_ options: Options, prior: inout ClusterSnapshot?) throws -> ClusterSnapshot {
        let date = options.date, scenario = options.scenario
        switch scenario {
        case "lease", "backlog", "thermal", "stalled", "leisure", "avenue", "stage", "rebirth", "restoration", "handoff", "outbreak", "meteor", "shroud", "lifecycle", "maintenance",
             "w29-gpu", "w29-fire":
            return try replay(scenario, at: date, prior: &prior)
        case "civic": return civicSnapshot(date: date)
        case "colby", "canyon": return colbySnapshot(date: date)
        case "vacant": return vacantSnapshot(date: date)
        case "shift": return shiftSnapshot(date: date)
        case "decay": return decaySnapshot(date: date, used: 1, count: 8)
        case "incidents": return try disruptionSnapshot(date: date)
        default: break }
        var snapshot = demoSnapshot(date: date)
        let idle = scenario == "idle"
        if idle || scenario == "full" {
            for i in snapshot.nodes.indices where idle || snapshot.nodes[i].status != .drain {
                snapshot.nodes[i].gres = snapshot.nodes[i].gres.map { usage($0, idle ? 0 : $0.count) }
                if idle { snapshot.nodes[i].jobs = [] } }
        } else if let node = comparisonNode(scenario) { snapshot.nodes[0] = node; snapshot.pending = [] }
        if idle { snapshot.pending = [] }
        return snapshot }
    /// Release one device per observation. Extra adjacent idle devices
    /// share the oldest history, so their access lanes can disappear.
    static func decaySnapshot(date: Date, used: Int, count: Int = 6) -> ClusterSnapshot {
        let resource = GPUResource(gpuType: "H200", profile: "h200", vramGB: 141, count: count, used: used)
        let job = ClusterJob(id: "4100", user: "avery", name: "forecast", state: "RUNNING",
                             elapsedSeconds: 4_000, limitSeconds: 7_200, remainingSeconds: 3_200,
                             nodeList: "n1", reason: "", gpuRequests: [.init(type: "h200", count: used)],
                             allocatedGPUs: ["n1": (0..<used).map { AllocatedGPU(index: $0, type: "h200") }])
        let host = ClusterNode(name: "n1", gres: [resource], state: "MIXED", status: .partial, stateLabel: "Mixed", jobs: [job])
        let drained = ClusterNode(name: "n2", gres: [.init(gpuType: "H200", profile: "h200", vramGB: 141, count: 1, used: 0)],
                                  state: "DRAINED", status: .drain, stateLabel: "Drained", jobs: [])
        let devices = (0..<count).map { index in
            GPUDeviceTelemetry(index: index, name: "H200", utilizationPercent: index < used ? 92 : 0) }
        var snapshot = ClusterSnapshot(generatedAt: date, nodes: [host, drained], pending: [])
        snapshot.telemetry = .init(sampledAt: date, nodes: ["n1": .init(name: "n1", devices: devices)])
        return snapshot }
    /// A first poll with accounting history, without accelerated aging or prior observations.
    static func vacantSnapshot(date: Date) -> ClusterSnapshot { var s = colbySnapshot(date: date)
        let hours = ["n8": 1.0, "n2": 2.5, "n10": 7, "n16": 26]
        for i in s.nodes.indices {
            let host = s.nodes[i]
            guard let age = hours[host.name] else { continue }
            let resources = host.gres.map { usage($0, 0) }
            var idle = ClusterNode(name: host.name, gres: resources, state: "IDLE", status: .idle, stateLabel: "Idle", jobs: [],
                cpu: host.cpu.map { .init(total: $0.total, allocated: 0) }, partitions: host.partitions)
            idle.lastJobEnd = date.addingTimeInterval(-age * 3600)
            s.nodes[i] = idle
            s.telemetry?.nodes.removeValue(forKey: host.name) }
        s.pending = []
        return s }
    @discardableResult
    static func promoteHandoff(_ snapshot: inout ClusterSnapshot, prior: ClusterSnapshot) -> Bool {
        guard let next = snapshot.pending.first, let host = snapshot.nodes.firstIndex(where: { $0.name == "n7" }) else { return false }
        snapshot.nodes[host] = prior.nodes[host]
        snapshot.telemetry?.nodes["n7"] = prior.telemetry?.nodes["n7"]
        snapshot.nodes[host].jobs = [ClusterJob(id: next.id, user: next.user, name: next.name, state: "RUNNING",
            elapsedSeconds: 1, limitSeconds: next.limitSeconds, remainingSeconds: next.limitSeconds,
            nodeList: "n7", reason: "", gpuRequests: next.gpuRequests)]
        snapshot.pending.removeFirst()
        return true }
    // Offline replays only change scheduler observations, never renderer flags or actor poses.
    static func replay(_ scenario: String, at date: Date, prior: inout ClusterSnapshot?) throws -> ClusterSnapshot {
        var s = healthySnapshot(colbySnapshot(date: date))
        func index(_ host: String) -> Int { s.nodes.firstIndex { $0.name == host }! }
        func ticket(_ host: String, _ slot: Int, _ count: Int) -> PendingJob {
            var job = PendingJob(id: "98\(host.dropFirst())0\(slot)", user: slot == 3 ? "qzhou29" : "vjain",
                name: "forecast", reason: slot == 1 ? "Priority" : "Resources", limitSeconds: 43_200,
                gpuRequests: [.init(type: nil, count: count)])
            job.reqNodes = [host]
            job.submittedAt = date.addingTimeInterval(-Double(5 - slot) * 570)
            return job }
        let h = index("n15")
        switch scenario {
        case "stage", "rebirth", "restoration":
            if scenario == "restoration" { s = try drainedSnapshot(s, node: "n8") }
            let dead = try drainedSnapshot(s, node: "n7")
            if scenario == "stage" { return dead }
            prior = dead
        case "maintenance", "w29-gpu", "w29-fire":
            let resource = GPUResource(gpuType: "A100", profile: "a100", vramGB: 40, count: 1, used: 1)
            func busy(_ host: String, _ left: Int) -> ClusterNode {
                let job = ClusterJob(id: "run-\(host)", user: "avery", name: "forecast", state: "RUNNING", elapsedSeconds: 7200 - left,
                    limitSeconds: 7200, remainingSeconds: left, nodeList: host, reason: "", gpuRequests: [.init(type: "a100", count: 1)])
                return .init(name: host, gres: [resource], state: "ALLOCATED", status: .busy, stateLabel: "Allocated", jobs: [job]) }
            let service = ClusterNode(name: "n3", gres: [usage(resource, 0)], state: "MAINT", status: .drain, stateLabel: "Maintenance", jobs: [])
            func island(_ host: String, _ left: Int, _ memory: Int) -> ClusterNode {
                let job = ClusterJob(id: "run-\(host)", user: "riley", name: "analysis", state: "RUNNING", elapsedSeconds: 7200 - left,
                    limitSeconds: 7200, remainingSeconds: left, nodeList: host, reason: "")
                return .init(name: host, gres: [], state: "ALLOCATED", status: .busy, stateLabel: "Allocated", jobs: [job],
                    cpu: .init(total: 64, allocated: 64), memoryMB: .init(total: 128000, allocated: memory), kind: .cpu, partitions: ["normal"]) }
            if scenario != "maintenance" {
                return .init(generatedAt: date, nodes: [busy("n1", 5400), busy("n2", 600)], pending: [],
                             cpuNodes: scenario == "w29-gpu" ? [] : [island("c1", 720, 119000), island("c2", 3600, 36000)]) }
            let queue = (1...4).map { n in PendingJob(id: "gpu-\(n)", user: "visitor", name: "forecast", reason: "Resources",
                limitSeconds: 3600, gpuRequests: [.init(type: "a100", count: 1)], startEstimate: date + 600, submittedAt: date - 9000) }
            // Keep the tier queued without triggering the independent cluster-wide abyssal crisis.
            let spare = ClusterNode(name: "n4", gres: [.init(gpuType: "H200", profile: "h200", vramGB: 141, count: 1, used: 0)],
                                    state: "IDLE", status: .idle, stateLabel: "Idle", jobs: [])
            return .init(generatedAt: date, nodes: [busy("n1", 5400), busy("n2", 600), service, spare], pending: queue,
                cpuNodes: [island("c1", 720, 119000), island("c2", 3600, 36000)],
                cpuPending: (1...12).map { .init(id: "cpu-\($0)", user: "visitor", name: "analysis", reason: "Priority", limitSeconds: 3600, partition: "normal") },
                reservations: [.init(name: "MAINT", nodes: ["n3"], start: date - 600, end: date + 2700)])
        case "outbreak", "handoff", "meteor", "lifecycle":
            if scenario == "handoff" || scenario == "meteor" { s.pending = [ticket("n7", 1, 1)] }
            prior = s
            s.terminalStates = [:]
            for host in scenario == "meteor" ? ["n7", "n10"] : ["n7"] {
                let i = index(host), node = s.nodes[i], gpu = node.gres[0], job = node.jobs[0]
                s.terminalStates?[job.id] = scenario == "outbreak" || host == "n10" ? "FAILED" : "COMPLETED"
                s.nodes[i] = .init(name: host, gres: [usage(gpu, 0)], state: "IDLE", status: .idle, stateLabel: "Idle", jobs: [])
                s.telemetry?.nodes[host] = .init(name: host, devices: (0..<gpu.count).map {
                    .init(index: $0, name: gpu.gpuType, utilizationPercent: 0, memoryUsedMiB: 0, memoryTotalMiB: gpu.vramGB * 1024)
                }) }
        case "lease":
            s.leases = [.init(id: "train", profile: nil, state: "active", jobID: s.nodes[h].jobs.first?.id,
                              jobState: "RUNNING", node: "n15", expiresAt: date.addingTimeInterval(7200))]
        case "leisure":
            s = colbySnapshot(date: date)
            s.pending = []
            prior = s
        case "thermal":
            prior = s
            s.telemetry?.nodes["n2"]?.devices[1].temperatureCelsius = 84
        case "stalled":
            if var device = s.telemetry?.nodes["n7"]?.devices.first, let total = device.memoryTotalMiB {
                device.utilizationPercent = 4
                device.memoryUsedMiB = total * 0.95
                s.telemetry?.nodes["n7"]?.devices[0] = device }
        case "backlog":
            for i in s.nodes.indices { s.nodes[i].gres = s.nodes[i].gres.map { usage($0, $0.count) } }
            s.pending = (1...4).map { ticket("n15", $0, 1) }
            s.telemetry?.nodes["n15"]?.devices[0].temperatureCelsius = 84
        case "avenue":
            // The two allocated hosts across the local street share one distributed allocation.
            let a = index("n1"), b = index("n10")
            let distributed = ClusterJob(id: "97251", user: "avery", name: "ocean", state: "RUNNING",
                elapsedSeconds: 42_300, limitSeconds: 43_200, remainingSeconds: 900, nodeList: "n1,n10",
                reason: "", gpuRequests: [.init(type: nil, count: 2)],
                allocatedGPUs: ["n1": [.init(index: 1, type: s.nodes[a].gres[0].gpuType)], "n10": [.init(index: 0, type: s.nodes[b].gres[0].gpuType)]])
            s.nodes[a].jobs[s.nodes[a].jobs.count - 1] = distributed
            s.nodes[b].jobs[0] = distributed
            for (i, host) in ["n2", "n10", "n1", "n15"].enumerated() {
                for slot in 1...(i + 1) { s.pending.append(ticket(host, slot, slot == 1 ? i + 1 : 1)) } }
            s.reservations = [.init(name: "inspection", nodes: ["n15"], start: date.addingTimeInterval(2400), end: date.addingTimeInterval(9600)),
                              .init(name: "service", nodes: ["n7", "n8"], start: date.addingTimeInterval(-600), end: date.addingTimeInterval(18000))]
            s.telemetry?.nodes["n15"]?.devices[0].memoryUsedMiB = 10 * 1024
            s.telemetry?.nodes["n15"]?.devices[1].memoryUsedMiB = 110 * 1024
            prior = s
            s.telemetry?.nodes["n15"]?.devices[0].memoryUsedMiB = 110 * 1024
            s.telemetry?.nodes["n15"]?.devices[1].memoryUsedMiB = 40 * 1024
        default: break }
        return s }
    /// Hold hardware, job age and capacity constant across four different loads.
    static func shiftSnapshot(date: Date) -> ClusterSnapshot {
        var snapshot = colbySnapshot(date: date)
        let host = snapshot.nodes.firstIndex { $0.name == "n15" }!
        let devices = [2.0, 18, 72, 99].enumerated().map { index, load in
            GPUDeviceTelemetry(index: index, name: "H200", utilizationPercent: load,
                               memoryUsedMiB: index == 0 ? 133_120 : 1_400 * load, memoryTotalMiB: 144_384) }
        snapshot.nodes[host].jobs[0].allocatedGPUs = ["n15": devices.indices.map { AllocatedGPU(index: $0, type: "h200") }]
        snapshot.telemetry?.nodes["n15"] = .init(name: "n15", devices: devices)
        snapshot.telemetry?.sampledAt = date
        return snapshot }
    /// One queue observation with a distributed lease winding down while
    /// three other nodes finish work, stand empty, and lose contact.
    private static func disruptionSnapshot(date: Date) throws -> ClusterSnapshot {
        var snapshot = try drainedSnapshot(colbySnapshot(date: date), node: "n8")
        snapshot = try drainedSnapshot(snapshot, node: "n2")
        let lease = ClusterJob(id: "88001", user: "qzhou29", name: "distributed-train", state: "RUNNING",
                               elapsedSeconds: 42_300, limitSeconds: 43_200, remainingSeconds: 900,
                               nodeList: "n1,n10", reason: "", gpuRequests: [JobGPURequest(type: nil, count: 2)])
        for i in snapshot.nodes.indices {
            let node = snapshot.nodes[i]
            switch node.name {
            case "n1", "n10": snapshot.nodes[i].jobs[0] = lease
            case "n7", "n2": let state = node.name == "n7" ? "DRAINING" : "DOWN"
                snapshot.nodes[i] = ClusterNode(name: node.name, gres: node.gres, state: state, status: .drain,
                                                stateLabel: state.capitalized, jobs: node.jobs, cpu: node.cpu, memoryMB: node.memoryMB)
            default: break } }
        return snapshot }
    /// Every RUNNING job reports `seconds` elapsed, with its wall limit
    /// widened past it so progress stays below one.
    static func withRunningElapsed(_ snapshot: ClusterSnapshot, seconds: Int) -> ClusterSnapshot {
        mapNodes(snapshot) { node in
            var node = node
            node.jobs = node.jobs.map { job in
                guard job.state == "RUNNING" else { return job }
                let limit = max(job.limitSeconds ?? 0, seconds + 1)
                return ClusterJob(id: job.id, user: job.user, name: job.name, state: job.state,
                                  elapsedSeconds: seconds, limitSeconds: limit, remainingSeconds: limit - seconds,
                                  nodeList: job.nodeList, reason: job.reason, gpuRequests: job.gpuRequests,
                                  partition: job.partition, cpus: job.cpus, memoryMB: job.memoryMB) }
            return node } }
    /// Hold the same one-GPU A100 plot in the surrounding demo city.
    private static func comparisonNode(_ scenario: String) -> ClusterNode? {
        let status: NodeStatus, state: String, label: String
        switch scenario {
        case "allocated": (status, state, label) = (.busy, "ALLOCATED", "Allocated")
        case "free": (status, state, label) = (.idle, "IDLE", "Idle")
        case "drained": (status, state, label) = (.drain, "DRAIN", "Draining")
        case "unknown": (status, state, label) = (.unknown, "UNKNOWN", "Unknown")
        default: return nil }
        let gpu = GPUResource(gpuType: "A100", profile: "a100", vramGB: 80, count: 1, used: status == .busy ? 1 : 0)
        let jobs = status == .busy ? [ClusterJob(id: "4821900", user: "avery", name: "forecast-rl", state: "RUNNING",
            elapsedSeconds: 3_600, limitSeconds: 7_200, remainingSeconds: 3_600, nodeList: "n1", reason: "")] : []
        return ClusterNode(name: "n1", gres: [gpu], state: state, status: status, stateLabel: label, jobs: jobs) } }
enum TourCheck: String, CaseIterable {
    case boatClear = "A1 boatClear", aerialOverIsland = "A2 aerialOverIsland", partialNoImpact = "A3 partialNoImpact"
    case craterRazes = "A4 craterRazes", surfaceZ = "A5 surfaceZ", tooltipCoherent = "A6 tooltipCoherent"
    case noTeleport = "A7 noTeleport", perf = "A8 perf", crewBudget = "A9 crewBudget"
    case containmentSealed = "A10 containmentSealed", cycleDeterminism = "A11 cycleDeterminism", ballistic = "A12 ballistic"
    case noPop = "A13 noPop"

    @MainActor final class Audit {
        private var previous: [String: CGPoint] = [:], previousCrew: [CityAgentFrame] = []
        private var start: Double?, previousStep: Int?, airborne: [UInt32: Double] = [:], before: WorldSnapshot?
        private(set) var violations = Set<String>(), comparedSteps = 0
        func fail(_ check: TourCheck, _ detail: String) { violations.insert("\(check.rawValue): \(detail)") }
        func resetMotion() { previous.removeAll(keepingCapacity: true) }
        func resetLifecycle() { before = nil }
        func finish(_ frame: CityFrameState) { checkDepot(frame.directives.world, "finish") }
        private func home(_ c: Crew, _ w: WorldSnapshot) -> Bool {
            c.phase == .idle && (c.role == .golem ? c.position(1) == c.lane.end || c.position(1) == c.lane.start : w.field.depot.contains(c.position(1))) }
        private func checkDepot(_ w: WorldSnapshot, _ endpoint: String) {
            if w.crews.count != 9 { fail(.crewBudget, "\(endpoint): expected seven ground and two air slots") }
            for c in w.crews where !home(c, w) { fail(.crewBudget, "\(c.id) not home at \(endpoint)") } }
        func lifecycle(_ w: WorldSnapshot) {
            guard before?.step != w.step else { return }
            let old = before
            before = w
            func pop(_ detail: String) { fail(.noPop, "step \(w.step): \(detail)") }
            for b in w.combat.bodies where b.kind.crew && b.surface == .water { pop("crew \(b.id) in water") }
            guard let old else { return }
            guard w.step == old.step + 1 else { pop("missed steps after \(old.step)"); return }
            comparedSteps += 1
            let f = w.field
            let workers = w.combat.bodies.filter { $0.kind == .worker && $0.surface == .ground && $0.hp > 0 }
            let golem = w.crews.first { $0.role == .golem && $0.phase == .working }?.position(1)
            for (i, rubble) in old.field.rubble.enumerated() where rubble > f.rubble[i] && (w.wrecks[i]?.tow ?? -1) < 0 {
                let p = f.center(i)
                if golem.map({ p.cityDistance($0) <= 3 }) != true && !workers.contains(where: {
                    hypot(p.x - CGFloat($0.p.x), p.y - CGFloat($0.p.y)) <= 1.2
                }) { pop("rubble dropped at \(i) without a clearing crew") } }
            for (id, plot) in w.plots where !w.damagePlots.contains(id) {
                for b in plot.buildings where b.integrity < (old.building(b.id)?.integrity ?? b.integrity) { pop("\(b.id) lost integrity without damage") } }
            for (i, wreck) in old.wrecks {
                if let next = w.wrecks[i], next.id == wreck.id {
                    if wreck.tow >= 0 && next.tow != wreck.tow { pop("wreck \(wreck.id) changed its tow assignment") }
                    continue }
                let slot = Int(wreck.tow)
                if !w.crews.indices.contains(slot) || w.crews[slot].role != .tow || !home(w.crews[slot], w) {
                    pop("wreck \(wreck.id) disappeared before its tow returned") } }
            for b in old.combat.bodies where !w.combat.bodies.contains(where: { $0.id == b.id }) {
                let exit = w.combat.retirements[b.id]
                switch exit?.step == w.step ? exit?.kind : nil {
                case .board where b.kind.crew, .evacuate where b.kind == .runner: break
                case .expire where !b.kind.crew && (b.surface == .dead || b.surface == .water): break
                case _ where !b.kind.crew && w.combat.events.contains(where: { $0.body == b.id && $0.step == w.step && $0.kind == .splash }): break
                default: pop("body \(b.id) disappeared without a retirement") } }
            for (id, zone) in old.containments where zone.phase == .holding && zone.strength == 0 {
                if w.containments[id]?.phase == .holding && w.containments[id]?.strength == 0,
                   let ord = f.ordinal[id], old.combat.alive(ord) == 0 { fail(.containmentSealed, "\(id): empty strength-0 cordon at step \(w.step)") } } }
        private func winching(_ b: Combat.Body, _ w: WorldSnapshot) -> Bool {
            w.crews.indices.contains(b.slot) && w.crews[b.slot].phase == .onScene && w.crews[b.slot].air?.extracting == true }
        func observe(_ frame: CityFrameState, _ scape: CityScape) { let w = frame.directives.world, f = w.field, elapsed = w.beat - (start ?? w.beat)
            if start == nil { start = w.beat; checkDepot(w, "start") }
            lifecycle(w)
            // Both hosts lose one job at 42s, before the cycle introduces building damage.
            for (host, finished) in [("n1", "87161"), ("n3", "87303")] {
                guard let block = scape.blocks.first(where: { $0.node.name == host }) else { fail(.partialNoImpact, "\(host) missing"); continue }
                if elapsed == 0 || (43...55).contains(elapsed) {
                    let jobs = block.node.jobs
                    if jobs.contains(where: { $0.id == finished }) != (elapsed == 0)
                        || !jobs.contains(where: { $0.id != finished && $0.holdsAllocation }) { fail(.partialNoImpact, "\(host) roster") } }
                for id in block.plotIDs {
                    if w.pendingImpacts[id] != nil || w.log.impacts[id] != nil || w.craters[id] != nil
                        || ((42...55).contains(elapsed) && w.plots[id]?.buildings.allSatisfy({ $0.integrity == 1 }) != true) {
                        fail(.partialNoImpact, id) } } }
            var roles: [String: Int] = [:], aircraft = Set<String>()
            for c in w.crews {
                if let air = c.air {
                    if !aircraft.insert(c.id).inserted || c.s < c.prevS || c.lane.reversing { fail(.crewBudget, c.id) }
                    if c.deployed, let site = frame.sitePoses[c.plot], let plot = scape.plots.first(where: { $0.id == c.plot }),
                       air.altitude(w.alpha) <= site.deckZ + plot.civicArchetype.maxHeight { fail(.aerialOverIsland, c.id) }
                    continue }
                roles[c.role.rawValue, default: 0] += 1
                if roles[c.role.rawValue, default: 0] > 2 { fail(.crewBudget, c.role.rawValue) }
                if c.lane.reversing || c.s < c.prevS { fail(.crewBudget, "\(c.id) reversing") }
                if c.s != c.prevS, c.role != .golem {
                    let p = c.lane.point(c.prevS), q = c.lane.point(c.s)
                    if frame.vehicles.ambient.first(where: { $0.id == c.id }).map({ car in
                        let h = car.voxelHeading.direction; return h.dx * (q.x - p.x) + h.dy * (q.y - p.y) > 0
                    }) != true { fail(.crewBudget, "\(c.id) movement disagrees with heading") } } }
            if aircraft != ["fireHeli", "milHeli"] || w.crews.count != 9 || roles["golem"] != 1 { fail(.crewBudget, "invalid fleet") }
            var members = Set<Int>(), flights: [UInt32: Double] = [:]
            for b in w.combat.bodies {
                let id = "combat-\(b.id)", p = CGPoint(x: CGFloat(b.p.x), y: CGFloat(b.p.y))
                let support = w.combat.support(b.p, f, interior: b.kind == .worker), plot = b.plot == 0 ? "" : f.plotIDs[Int(b.plot) - 1]
                if b.kind == .zombie, b.surface == .ground, b.hp > 0, f.perimeters[plot]?.contains(p) != true { fail(.containmentSealed, "\(plot): \(id) escaped") }
                if b.slot >= 0 || b.kind.crew {
                    let role: CityResponse = b.kind == .worker ? .utility : b.kind == .fireman ? .fire : .military
                    let expected: Combat.Kind = role != .military ? (role == .utility ? .worker : .fireman)
                        : b.member < 3 ? .rifle : b.member == 3 ? .heavy : .hazmat
                    if b.kind != expected || !(0..<(role == .utility ? 2 : role == .fire ? 3 : 5)).contains(b.member)
                        || !w.crews.indices.contains(b.slot) || !members.insert(b.slot * 5 + b.member).inserted
                        || w.crews[b.slot].role != role { fail(.crewBudget, "\(id) invalid squad slot") } }
                if b.surface == .ground, support.surface != .ground || abs(b.p.z - support.z) > 0.05 { fail(.surfaceZ, id) }
                if b.surface == .wall || b.surface == .roof {
                    if w.combat.boxes.indices.contains(Int(b.box)) {
                        let box = w.combat.boxes[Int(b.box)]
                        if b.surface == .roof ? !box.footprint.contains(p) || abs(CGFloat(b.p.z) - box.maxZ) > 0.05
                            : !box.footprint.cityInset(-0.21).contains(p) || abs((b.face == 0 ? p.x - box.maxX : p.y - box.maxY) - 0.15) > 0.05
                                || !(box.minZ - 0.05...box.maxZ + 0.05).contains(CGFloat(b.p.z)) { fail(.surfaceZ, id) }
                    } else { fail(.surfaceZ, id) } }
                if b.surface == .air {
                    let since = airborne[b.id] ?? b.since
                    flights[b.id] = since
                    if w.simTime - since > 3 { fail(.ballistic, "\(id) airborne over 3s") } }
                let arc = b.surface == .air || b.impactTime > 0
                if !winching(b, w) && (arc || b.surface == .ground || b.surface == .wall || b.surface == .roof) {
                    let t = min(b.flight, max(0, b.flight - b.impactTime) + Float(w.alpha * WorldClock.dt))
                    let z = arc ? max(b.floor, b.launch.z + b.launchV.z * t - 14 * t * t) : b.prev.z + (b.p.z - b.prev.z) * Float(w.alpha)
                    if frame.agents.first(where: { $0.id == id }).map({ abs($0.z - CGFloat(z)) <= 0.05 }) != true {
                        fail(arc ? .ballistic : .surfaceZ, "\(id) wrong rendered height") } }
                if let since = airborne[b.id], b.surface != .air {
                    if w.combat.boxes.contains(where: { $0.footprint.cityInset(0.001).contains(p) && CGFloat(b.p.z) > $0.minZ && CGFloat(b.p.z) < $0.maxZ }) {
                        fail(.ballistic, "\(id) landed inside box") }
                    if w.simTime - WorldClock.dt + Double(b.impactTime) - since > 3 { fail(.ballistic, "\(id) landed after 3s") } } }
            guard w.step != previousStep else { return }
            for id in airborne.keys where !w.combat.bodies.contains(where: { $0.id == id })
                && !w.combat.events.contains(where: { $0.body == id && $0.kind == .splash }) { fail(.ballistic, "combat-\(id) disappeared in flight") }
            (previousStep, airborne) = (w.step, flights)
            for (id, zone) in w.containments where zone.phase == .holding {
                guard let bounds = f.perimeters[id] else { fail(.containmentSealed, "\(id): no perimeter"); continue }
                let inner = bounds.cityInset(f.cell), core = inner.isEmpty ? bounds : inner
                func open(_ i: Int) -> Bool { f.flags[i] & (WorldField.walkable | WorldField.barrier) == WorldField.walkable }
                var queue = f.cells(in: core).filter { open($0) && core.contains(f.center($0)) }, seen = Set(queue)
                for i in zone.cells where open(i) && seen.insert(i).inserted { queue.append(i) }
                while let i = queue.popLast() {
                    guard bounds.contains(f.center(i)) else { fail(.containmentSealed, "\(id): cordon leaks at \(i)"); break }
                    f.neighbors(i) { if open($0), seen.insert($0).inserted { queue.append($0) } } } }
            // Exercise the same interpolation at 60 Hz between unrendered 4 Hz samples.
            guard w.crews.contains(where: \.deployed) || w.combat.bodies.contains(where: { $0.kind.crew }) else { previousCrew.removeAll(); return }
            let maxScale = CityRenderBenchmark.scales.max()!, airborne = fallingIDs(w)
            for i in 0..<15 {
                let sampled = combatFigures(world: w, alpha: Double(i) / 15).filter { $0.duty != nil && !airborne.contains($0.id) }
                for a in sampled {
                    if let b = previousCrew.first(where: { $0.id == a.id }),
                       projected(a).cityDistance(projected(b)) * maxScale > 6 { fail(.crewBudget, a.id) } }
                previousCrew = sampled } }
        private func projected(_ a: CityAgentFrame) -> CGPoint { IsoProjection.project(a.x, a.y, a.z) }
        private func fallingIDs(_ w: WorldSnapshot) -> Set<String> {
            Set(w.combat.bodies.lazy.filter { $0.surface == .air || $0.impactTime > 0 || $0.surface == .water || self.winching($0, w) }.map { "combat-\($0.id)" }) }
        func motion(_ frame: CityFrameState, _ camera: CityCamera) { var current: [String: CGPoint] = [:]
            func track(_ id: String, _ p: CGPoint, crew: Bool = false) {
                if let q = previous[id], p.cityDistance(q) * camera.scale > 6 {
                    fail(.noTeleport, id); if crew { fail(.crewBudget, id) } }
                current[id] = p }
            func car(_ v: CityVehicle) { track("vehicle:" + v.id, IsoProjection.project(v.x, v.y, v.surfaceZ)) }
            let falling = fallingIDs(frame.directives.world)
            for a in frame.agents where a.opacity > 0 && !a.shelteredIndoors && !falling.contains(a.id) { track(a.id, projected(a), crew: a.duty != nil) }
            let v = frame.vehicles
            for list in v.commuteByPlotID.values { for vehicle in list { car(vehicle) } }
            for vehicle in v.ambient { car(vehicle) }
            for vehicle in v.queue { car(vehicle) }
            car(v.ferry)
            previous = current }
        func inspect(_ frame: CityFrameState, _ scape: CityScape, _ paths: CitySceneStaticPaths, _ camera: CityCamera,
                     _ size: CGSize, _ render: (CitySceneHitSink) -> CGImage?) -> CGImage? {
            let sink = CitySceneHitSink(), d = frame.directives, world = d.world
            var entities: [CitySceneEntity] = [], courts = Set<String>(), decks = Set<String>()
            CityLiveQueue.audit = { entities.append($0) }
            CityLiveQueue.courtAudit = { id, collapsed, key, lamps in
                if collapsed && key.hasPrefix("civic.fountain.broken") && lamps == 0 { courts.insert(id) } }
            CityLiveQueue.decalAudit = { [self] id, ordinal in
                if entities.last?.id != "island.\(id)" || world.field.plotIDs[Int(ordinal) - 1] != id { fail(.surfaceZ, "decal \(id)") }
                decks.insert(id) }
            defer { CityLiveQueue.audit = nil; CityLiveQueue.courtAudit = nil; CityLiveQueue.decalAudit = nil }
            let image = render(sink), view = CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: size)
            let boats = entities.indices.filter { entities[$0].id.hasPrefix("supply-") }
            for boat in d.telemetry.ledger.moorings(canyon: paths.canyon, time: world.beat, identity: frame.identity, avoidance: frame.riverAvoidance) {
                let id = "supply-\(boat.entry.job.id)", foot = boat.foot
                if view.contains(IsoProjection.project(foot.x, foot.y, foot.z)),
                   !boats.contains(where: { entities[$0].id == id }) { fail(.boatClear, "\(id) not drawn") } }
            for i in boats where entities[i].layer != .world { fail(.boatClear, "\(entities[i].id) wrong layer") }
            for (id, pose) in frame.sitePoses {
                let deck = pose.deckZ
                guard let j = entities.firstIndex(where: { $0.id == "island.\(id)" }) else { continue }
                let island = entities[j]
                for i in boats {
                    let boat = entities[i]
                    guard boat.projectedVisualBounds.intersects(island.projectedVisualBounds) else { continue }
                    if boat.box.footprint.intersects(island.box.footprint)
                        || CityWorldBox.isBehind(boat.box, island.box).map({ $0 != (i < j) }) == true {
                        fail(.boatClear, "\(boat.id) overlap/order against \(island.id)") } }
                for e in entities where e.layer == .aerial && e.box.maxZ < deck && e.projectedVisualBounds.intersects(island.projectedVisualBounds) {
                    fail(.aerialOverIsland, "\(e.id) over \(id)") }
                if let k = world.field.plotIDs.firstIndex(of: id), world.field.decals[UInt16(k + 1)] != nil, !decks.contains(id) { fail(.surfaceZ, id) }
                if let center = world.craters[id], let plot = scape.plots.first(where: { $0.id == id }), let state = world.plots[id] {
                    if plot.civicArchetype == .courtyard, view.contains(IsoProjection.project(center.x, center.y, deck)), !courts.contains(id) { fail(.craterRazes, id) }
                    for e in sink.entities where e.id.hasPrefix("island.\(id).tree.") {
                        if case let .tree(x, y, _, _) = e.hitTarget, hypot(x - center.x, y - center.y) < state.craterRadius { fail(.craterRazes, e.id) } } }
            }
            for entity in sink.entities {
                guard case let .telemetryProp(.reservationStanchions, id)? = entity.hitTarget,
                      let reservation = d.telemetry.ledger.reservations[id] else { continue }
                if CityWhyText.text(for: .telemetryProp(.reservationStanchions, plotID: id), frame: frame, scape: scape,
                    band: ZoomBand(scale: camera.scale))?.contains(reservation.name) != true { fail(.tooltipCoherent, "reservation \(id)") } }
            for fire in world.fires {
                guard let deck = frame.sitePoses[fire.plotID]?.deckZ else { continue }
                if abs(fire.z - deck) >= 0.25 || abs(world.anchor(fire.cell).z - deck) >= 0.25 { fail(.surfaceZ, fire.plotID) } }
            for (id, center) in world.craters {
                let point = IsoProjection.project(center.x, center.y, frame.sitePoses[id]?.deckZ ?? CityScale.plotSlabHeight)
                guard view.contains(point) else { continue }
                guard let target = sink.entities.first(where: { $0.hitTarget == .meteor(id) })?.hitTarget,
                      let impact = world.impactText(id), CityWhyText.text(for: target, frame: frame, scape: scape,
                          band: ZoomBand(scale: camera.scale)) == "Meteor · " + impact else { fail(.tooltipCoherent, id); continue } }
            return image } } }

@MainActor enum CityRenderBenchmark {
    enum Map { case colby, demo }
    struct Scenario { let name: String, map: Map
        var dayFraction: Double = 0.55, weather: WeatherTier = .calm, fantasy: CityFantasyShowcase?
        /// Street close-up on the first signalled junction at this camera scale.
        var streetScale: CGFloat?
        /// Screen points the camera drags per frame.
        var pan: CGSize = .zero, interacting = false }
    static let scenarios: [Scenario] = [
        Scenario(name: "colby-full-day", map: .colby), Scenario(name: "colby-full-night", map: .colby, dayFraction: 0.95, fantasy: .dragon),
        Scenario(name: "demo-full-day", map: .demo), Scenario(name: "street-day", map: .colby, streetScale: 3.2),
        Scenario(name: "street-night", map: .colby, dayFraction: 0.95, streetScale: 3.2),
        Scenario(name: "street-storm", map: .colby, weather: .storm, streetScale: 3.2),
        Scenario(name: "street-incident", map: .colby, streetScale: 3.2),
        Scenario(name: "pan-sweep-night", map: .colby, dayFraction: 0.95, streetScale: 1.8,
                 pan: CGSize(width: -14, height: -7), interacting: true),
    ]
    static let size = CGSize(width: 1600, height: 1000), displayScale: CGFloat = 2, date = captureDate

    /// Returns an exit status if the process was launched for a benchmark.
    static func runIfRequested() -> Int32? { let args = ProcessInfo.processInfo.arguments
        guard let flag = args.firstIndex(of: "--bench-city") else { return nil }
        func value(_ key: String) -> String? { args.firstIndex(of: key).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        do {
            guard flag + 1 < args.count else { throw ArgumentError("--bench-city requires a scenario") }
            let name = args[flag + 1]
            guard let outDir = value("--bench-out") else { throw ArgumentError("--bench-out <dir> is required") }
            let frames = value("--bench-frames").flatMap(Int.init) ?? 30, warmup = value("--bench-warmup").flatMap(Int.init) ?? 5
            let directory = URL(fileURLWithPath: outDir, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // Headless captures have no foreground window or display link to keep the process interactive.
            Thread.current.qualityOfService = .userInteractive
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "City frame profiling")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            CityFrameProfiler.isEnabled = true
            let report: [String: Any]
            if name == "tour" { report = try tour(directory: directory) }
            else if name == "demo-cycle" { report = demoCycle() }
            else if name == "sim-tick" || name == "sim-tick-outbreak" {
                report = simTick(ticks: max(frames, 120), outbreak: name == "sim-tick-outbreak")
            } else if let scenario = scenarios.first(where: { $0.name == name }) {
                report = try run(scenario, frames: max(1, frames), warmup: max(0, warmup), directory: directory)
            } else {
                throw ArgumentError("Unknown scenario \(name); expected demo-cycle, sim-tick, sim-tick-outbreak or \(scenarios.map(\.name))") }
            let json = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            try json.write(to: directory.appendingPathComponent("\(name).json"), options: .atomic)
            print(String(decoding: json, as: UTF8.self))
            return (report["violations"] as? [String])?.isEmpty == false ? 2 : 0
        } catch {
            FileHandle.standardError.write(Data("bench-city: failed — \(error.localizedDescription)\n".utf8))
            return 1 } }
    private static func scene(for map: Map) -> (ClusterSnapshot, CityScape, CitySceneStaticPaths, CityWorldSimulation) {
        let snapshot = map == .colby ? CityRenderHarness.colbySnapshot(date: date) : CityRenderHarness.demoSnapshot(date: date)
        let scape = CityScape.build(snapshot: snapshot), director = CityWorldSimulation()
        let staticPaths = CitySceneStaticPaths(scape: scape)
        director.reconcile(scape: scape, date: date.addingTimeInterval(-10), reduceMotion: false,
            identity: ClusterIdentity(localUsername: ""), telemetry: snapshot.telemetry ?? .empty,
            pending: snapshot.gpuPending, cpuPending: snapshot.allCPUPending)
        return (snapshot, scape, staticPaths, director) }
    fileprivate static func stats(_ samples: [Double]) -> [String: Double] { let sorted = samples.sorted(), count = sorted.count
        guard count > 0 else { return [:] }
        return ["mean": sorted.reduce(0, +) / Double(count), "p50": (sorted[(count - 1) / 2] + sorted[count / 2]) / 2,
                "p95": p95(sorted), "max": sorted[count - 1], "n": Double(count)] }
    private static func phaseDictionary(_ phases: [CityFrameProfiler.Phase: Double], wall: Double, frames: Int) -> [String: Double] {
        let profiled = [CityFrameProfiler.Phase.sim, .backdrop, .overlay].reduce(0) { $0 + (phases[$1] ?? 0) }
        var result = ["raster+compose": max(0, wall - profiled) / Double(frames)]
        for (phase, ms) in phases where ms > 0 || phase == .world { result[phase.label] = ms / Double(frames) }
        return result }
    private static func gridSize(_ frame: CityFrameState) -> String { let field = frame.directives.world.field
        return "\(field.w)×\(field.h)" }
    private static func incident() throws -> (ClusterSnapshot, CityScape, CitySceneStaticPaths, CityWorldSimulation) {
        var prior: ClusterSnapshot?
        let s = try CityRenderHarness.replay("meteor", at: date - 4, prior: &prior), sim = CityWorldSimulation()
        let before = CityScape.build(snapshot: prior!), paths = CitySceneStaticPaths(scape: before), scape = before.updatingActivity(from: s)
        for (map, snapshot, offset) in [(before, prior!, 16.0), (scape, s, 4.0)] {
            var poll = snapshot
            poll.generatedAt = date - offset; poll.telemetry?.sampledAt = date - offset
            sim.reconcile(scape: map, date: date - offset, reduceMotion: false, observation: .init(snapshot: poll, telemetry: poll.telemetry ?? .empty))
            _ = sim.frame(scape: map, staticPaths: paths, date: date - offset, band: .city, reduceMotion: false) }
        for i in 1...16 { _ = sim.frame(scape: scape, staticPaths: paths, date: date - 4 + Double(i) / 4, band: .city, reduceMotion: false) }
        return (s, scape, paths, sim) }
    @MainActor final class Cycle { let director = CityWorldSimulation(), start: Date, paths: CitySceneStaticPaths
        private var timeline: Timeline, next = 0.0
        private(set) var scape: CityScape
        var snapshot: ClusterSnapshot { timeline.snapshot }
        init(start: Date = captureDate) {
            self.start = start; timeline = Timeline(date: start)
            scape = CityScape.build(snapshot: timeline.snapshot); paths = .init(scape: scape) }
        func frame(_ elapsed: Double, band: ZoomBand = .street) -> CityFrameState {
            func sample(_ offset: Double) -> CityFrameState {
                CityScenePublication(director: director, scape: scape, paths: paths, date: start + offset, band: band, reduceMotion: false, preview: .demoCycle).frame }
            while next <= elapsed {
                let t = start + next, poll = timeline.observation(at: t, world: director.worldState?.snapshot())
                scape = scape.updatingActivity(from: poll.snapshot)
                director.reconcile(scape: scape, date: t, reduceMotion: false, observation: poll)
                if next < elapsed { _ = sample(next) }
                next += timeline.pollingInterval }
            return sample(elapsed) } }
    static let scales: [CGFloat] = [2.4, 3.2, 4.2]
    static let liveDirectory: URL? = CommandLine.arguments.firstIndex(of: "--city-tour").flatMap { i in
        CommandLine.arguments.dropFirst(i + 1).first.map { URL(fileURLWithPath: $0, isDirectory: true) } }
    static func capture(_ stop: Stop, _ pub: CityScenePublication, _ scape: CityScape, _ paths: CitySceneStaticPaths, _ camera: CityCamera,
                        _ size: CGSize, _ scale: CGFloat, _ snapshot: ClusterSnapshot, _ dir: URL) throws {
        let renderer = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: false, densityStages: pub.densityStages)
        let surface = CityRenderHarness.Surface(renderer, snapshot: snapshot, size: size, scale: scale)
        let plate = CityGroundPlate.render(surface.request(at: camera, palette: pub.palette, storm: pub.frame.mood.tier == .storm, roads: pub.frame.roadCondition))
        let audit = TourCheck.Audit(), band = ZoomBand(scale: camera.scale), time = pub.date.timeIntervalSince1970
        let image = audit.inspect(pub.frame, scape, paths, camera, size) { sink in
            CityRenderHarness.composite(renderer, date: pub.date, frame: pub.frame, sample: pub.palette.sample, camera: camera,
                band: band, plate: plate, size: size, scale: scale, hitSink: sink) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = "tour-\(Int(time * 1000))-\(stop.kind).png", log = dir.appendingPathComponent("tour.jsonl")
        try CityRenderHarness.save(image, to: dir.appendingPathComponent(name))
        let record: [String: Any] = ["time": time, "png": name, "id": stop.id, "scale": camera.scale, "violations": audit.violations.sorted()]
        if !FileManager.default.fileExists(atPath: log.path) { try Data().write(to: log, options: .withoutOverwriting) }
        let file = try FileHandle(forWritingTo: log)
        defer { try? file.close() }
        try file.seekToEnd(); try file.write(contentsOf: JSONSerialization.data(withJSONObject: record) + [10]) }
    struct Stop { let kind, id: String, focus: CGPoint }
    static func stops(_ frame: CityFrameState, _ scape: CityScape, _ paths: CitySceneStaticPaths) -> [Stop] {
        let d = frame.directives, world = d.world, ledger = d.telemetry.ledger
        var result: [Stop] = []
        func add(_ kind: String, _ id: String, _ point: CGPoint, _ z: CGFloat) {
            result.append(.init(kind: kind, id: id, focus: IsoProjection.project(point.x, point.y, z))) }
        for plot in scape.plots {
            if let point = world.craters[plot.id] { add("crater", plot.id, point, frame.sitePoses[plot.id]?.deckZ ?? CityScale.plotSlabHeight) }
            if world.plots[plot.id]?.life == .foundations { add("foundations", plot.id, plot.footprint.cityCenter, frame.sitePoses[plot.id]?.deckZ ?? CityScale.plotSlabHeight) }
            if ledger.reserved(plot.id) { add("reservation", plot.id, plot.footprint.cityCenter, CityScale.plotSlabHeight) } }
        for c in world.crews where c.air != nil && c.phase == .working && !c.plot.isEmpty {
            let deck = frame.sitePoses[c.plot]?.deckZ ?? 0
            add(c.id, c.plot, c.position(world.alpha), (deck + c.air!.altitude(world.alpha)) / 2) }
        // Follow a moving flame front or advancing road closure once per street frontage.
        func street(_ p: CGPoint) -> String { let spans = paths.roadFrontages.spans
            func distance(_ i: Int) -> CGFloat { let s = spans[i].segment; return cityPointSegmentDistance(p, s.a, s.b) }
            return spans.indices.min { distance($0) < distance($1) }.map { "road-\($0)" } ?? "off-grid" }
        var burning = Set<String>()
        for fire in world.fires {
            let id = fire.plotID.isEmpty ? street(fire.point) : fire.plotID
            if burning.insert(id).inserted { add("fire", id, fire.point, fire.z) } }
        for boat in ledger.moorings(canyon: paths.canyon, time: world.beat, identity: frame.identity, avoidance: frame.riverAvoidance) {
            add("boat", boat.entry.job.id, boat.foot.cityFoot, boat.foot.z) }
        for crash in world.wrecks.values.sorted(by: { $0.cell < $1.cell }) {
            add("wreck", "\(crash.cell)", CityRenderer.wreckPose(crash, in: world).point, 0) }
        for id in world.containments.keys.sorted() {
            guard let c = world.containments[id], c.phase == .holding, let r = world.field.perimeters[id] else { continue }
            add("wall", id, r.cityCenter, frame.sitePoses[id]?.deckZ ?? CityScale.plotSlabHeight) }
        var closed = Set<String>()
        for r in world.field.closures.footprints {
            let id = street(r.cityCenter)
            if closed.insert(id).inserted { add("closure", id, r.cityCenter, 0) } }
        return result }
    static func tour(directory: URL, limit: Int = .max, frames: Int = 20) throws -> [String: Any] { let old = CityPalette.pinnedDayFraction
        CityPalette.pinnedDayFraction = 0.55
        defer { CityPalette.pinnedDayFraction = old }
        let audit = TourCheck.Audit(), cycle = Cycle(), paths = cycle.paths, director = cycle.director
        let palette = CityPalette.frame(date: date, demo: false)
        var camera = CityRenderHarness.fittedCamera(cycle.scape, paths, in: size), index = 0, plate: CityBaseFrame?
        var times: [Double] = [], ticks: [Double] = [], rows: [[String: Any]] = [], pans = 0
        var seen = Set<String>(), kinds = Set<String>(), elapsed = 0.0, grid = ""
        while elapsed <= 360 && index < limit {
            let current = cycle.frame(elapsed), scape = cycle.scape
            audit.observe(current, scape)
            if grid.isEmpty { grid = gridSize(current) }
            if elapsed == 360 { audit.finish(current); break }
            var route = stops(current, scape, paths)
            if elapsed >= 150, let r = scape.plots.first(where: { $0.isCivic && $0.node.name == "n3" })?.footprint {
                route.append(.init(kind: "island", id: "n3-rim", focus: IsoProjection.project(r.midX, r.maxY + 3, CanyonTerrain.waterZ / 2))) }
            let unseen = route.filter { !seen.contains($0.kind + ":" + $0.id) }
            guard elapsed <= 358.5, let stop = unseen.first(where: { !kinds.contains($0.kind) }) ?? unseen.first else { elapsed += 0.25; continue }
            seen.insert(stop.kind + ":" + stop.id); kinds.insert(stop.kind); audit.resetMotion()
            let renderer = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: false, densityStages: director.effectiveStages(at: date + elapsed))
            let surface = CityRenderHarness.Surface(renderer, snapshot: cycle.snapshot, size: size, scale: displayScale)
            var subframe = 0
            for scale in scales where index < limit {
                var target = camera; target.scale = scale
                CityRenderHarness.center(&target, on: stop.focus, in: size)
                camera.zoom(by: target.scale / camera.scale, anchor: .init(x: size.width / 2, y: size.height / 2))
                repeat {
                    let x = target.translation.width - camera.translation.width, y = target.translation.height - camera.translation.height, length = hypot(x, y)
                    if length <= 14 { camera = target }
                    else { camera.translation.width += x * 14 / length; camera.translation.height += y * 14 / length; pans += 1 }
                    let request = surface.request(at: camera, palette: palette, storm: current.mood.tier == .storm, roads: current.roadCondition)
                    if CityBaseLayerPolicy.needsRequest(displayed: plate?.key, desired: request.key, visible: CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: size), scale: camera.scale) {
                        plate = autoreleasepool { CityGroundPlate.render(request) } }
                } while camera != target
                var image: CGImage?, phases: [CityFrameProfiler.Phase: Double] = [:], firePhases: [[String: Double]] = []
                let firstStep = ticks.count, firstFrame = times.count
                let band = ZoomBand(scale: scale)
                for i in -5..<frames {
                    subframe += 1
                    let t = elapsed + Double(subframe) / 60, now = date + t
                    _ = CityFrameProfiler.drain()
                    let step = director.worldState?.clock.step, sample = captureTime { cycle.frame(t, band: band) }
                    audit.observe(sample.value, cycle.scape)
                    func draw(_ sink: CitySceneHitSink?) -> CGImage? {
                        CityRenderHarness.composite(renderer, date: now, frame: sample.value, sample: palette.sample,
                            camera: camera, band: band, plate: plate, size: size, scale: displayScale, hitSink: sink) }
                    audit.motion(sample.value, camera)
                    if i == -1 { _ = audit.inspect(sample.value, scape, paths, camera, size, draw); continue }
                    let result = captureTime { autoreleasepool { draw(nil) } }
                    if i >= 0 {
                        let wall = sample.ms + result.ms
                        times.append(wall); image = result.value
                        var sampled = CityFrameProfiler.drain()
                        sampled[.sim, default: 0] += sample.ms
                        if step != sample.value.directives.world.step { ticks.append(sampled[.world] ?? 0) }
                        phases.merge(sampled, uniquingKeysWith: +)
                        if stop.kind == "fire" { firePhases.append(phaseDictionary(sampled, wall: wall, frames: 1)) } } }
                let name = String(format: "tour-%02d-", index) + "\(stop.kind)-\(stop.id)"
                try CityRenderHarness.save(image, to: directory.appendingPathComponent(name + ".png"))
                let cost = p95(times[firstFrame...].sorted()), world = p95(ticks[firstStep...].sorted())
                let mean = phaseDictionary(phases, wall: times[firstFrame...].reduce(0, +), frames: frames)
                var row: [String: Any] = ["name": name, "at": elapsed + Double(subframe) / 60, "scale": scale, "p95": cost,
                    "worldStepP95Ms": world, "worldSteps": ticks.count - firstStep, "phasesPerFrameMs": mean]
                if !firePhases.isEmpty {
                    row["phaseP95Ms"] = Dictionary(uniqueKeysWithValues: mean.keys.map { key in
                        (key, key == CityFrameProfiler.Phase.world.label ? world : p95(firePhases.map { $0[key] ?? 0 }.sorted())) }) }
                rows.append(row)
                if CityFrameProfiler.isEnabled, cost >= (band == .street ? 8 : 12) || world > 0.6 { audit.fail(.perf, name) }
                index += 1 }
            elapsed += ceil(Double(subframe) / 15) / 4 }
        if limit == .max { for kind in ["fire", "wreck", "wall", "boat", "crater", "reservation", "foundations", "island"] where !kinds.contains(kind) {
            audit.fail(.tooltipCoherent, "missing \(kind) stop") } }
        return ["scenario": "tour", "frames": stats(times), "worldStepP95Ms": p95(ticks.sorted()), "stops": rows, "panFrames": pans,
                "auditedSteps": audit.comparedSteps, "violations": audit.violations.sorted(),
                "checks": TourCheck.allCases.filter { $0 != .cycleDeterminism }.map(\.rawValue), "worldGrid": grid] }
    static func demoCycle() -> [String: Any] {
        func digest(_ world: WorldSnapshot) -> String { var hash: UInt64 = 0xcbf29ce484222325
            func mix<T>(_ value: T) { for byte in String(reflecting: value).utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 } }
            mix(world.log.events); mix(world.log.inputs.sorted { $0.key < $1.key }); mix(world.log.impacts.sorted { $0.key < $1.key })
            mix(world.crews.sorted { $0.slot < $1.slot }); mix(world.plots.sorted { $0.key < $1.key })
            mix(world.containments.sorted { $0.key < $1.key }); mix(world.combat.bodies); mix(world.combat.events)
            mix(world.wrecks.sorted { $0.key < $1.key }); mix(world.combat.feet)
            for rubble in world.field.rubble { hash = (hash ^ UInt64(rubble)) &* 0x100000001b3 }
            mix(world.combat.retirements.sorted { $0.key < $1.key }); mix(world.abyssSince); mix(world.wardSince)
            for i in world.field.islandCells { hash = (hash ^ UInt64(world.field.infection[i]) ^ (UInt64(world.field.water[i]) << 8)) &* 0x100000001b3 }
            return String(hash, radix: 16) }
        let audit = TourCheck.Audit(), lives = PlotLife.allCases, phases = Containment.Phase.allCases
        var hashes: [String] = [], intervals: [String: [[Double]]] = [:], clearAt350: [[String: Int]] = [], pauseAt = 0.0
        for run in 0..<2 {
            let cycle = Cycle()
            audit.resetLifecycle()
            var lastKaiju: CGPoint?
            for i in 0...1440 {
                let time = Double(i) * WorldClock.dt, frame = cycle.frame(time), world = frame.directives.world
                audit.lifecycle(world)
                if i % 120 == 0 {
                    let hash = digest(world)
                    if run == 0 { hashes.append(hash) }
                    else if hashes[i / 120] != hash { audit.fail(.cycleDeterminism, "hash mismatch at \(time)s") } }
                if i == 1400 {
                    let remaining = ["fire": world.fires.count, "wreck": world.wrecks.count, "containment": world.containments.count]
                    clearAt350.append(remaining)
                    if remaining.values.contains(where: { $0 != 0 }) { audit.fail(.cycleDeterminism, "run \(run + 1) not clear at 350s") } }
                guard run == 0 else { continue }
                func note(_ key: String) {
                    if let last = intervals[key]?.indices.last, intervals[key]![last][1] >= time - WorldClock.dt { intervals[key]![last][1] = time }
                    else { intervals[key, default: []].append([time, time]) } }
                for life in lives where world.plots.values.contains(where: { $0.life == life }) { note("\(life)") }
                for phase in phases where world.containments.values.contains(where: { $0.phase == phase }) { note("\(phase)") }
                if !world.fires.isEmpty { note("fire") }
                if !world.wrecks.isEmpty { note("wreck") }
                if !world.craters.isEmpty { note("crater") }
                for (id, zone) in world.containments where zone.phase == .holding { note("holding:\(id)") }
                if world.plots.values.contains(where: \.repairing) { note("repairing") }
                if world.crews.contains(where: { $0.role == .golem && $0.phase != .idle }) { note("golem") }
                if world.wrecks.values.contains(where: { $0.tow >= 0 }) { note("towHaul") }
                let k = CGPoint(x: frame.kaiju.x, y: frame.kaiju.y)
                if let lastKaiju, lastKaiju != k { note("kaijuWalk") }
                lastKaiju = k
                for c in world.crews where c.deployed {
                    if let air = c.air { if air.drop != nil || c.phase == .working && !air.stations.isEmpty { note(c.id) } }
                    else if c.role == .tow || c.role == .military { note(c.role.rawValue) } }
                if pauseAt == 0, !world.fires.isEmpty || !world.wrecks.isEmpty || i == 1440 {
                    pauseAt = time
                    var copy = cycle.director.worldState!, ticks = 0
                    let clock = copy.clock, before = digest(copy.snapshot())
                    copy.advance(to: cycle.start + time + 10, paused: true) { _, _ in ticks += 1; return .init() }
                    if ticks != 0 || copy.clock.step != clock.step || copy.clock.beat(at: cycle.start + time + 10) != clock.beat(at: cycle.start + time)
                        || digest(copy.snapshot()) != before { audit.fail(.cycleDeterminism, "world changed during 10s pause at \(time)s") } } } }
        for key in lives.map({ "\($0)" }) + phases.map({ "\($0)" })
            + ["fire", "wreck", "tow", "military", "fireHeli", "milHeli", "repairing", "golem", "towHaul", "kaijuWalk"] where intervals[key] == nil {
            audit.fail(.cycleDeterminism, "missing \(key)") }
        return ["scenario": "demo-cycle", "hashes": hashes, "hashPeriodSeconds": 30, "intervals": intervals,
                "clearAt350": clearAt350, "pauseAt": pauseAt, "pauseSeconds": 10, "auditedSteps": audit.comparedSteps,
                "violations": audit.violations.sorted(), "checks": [TourCheck.containmentSealed, .cycleDeterminism, .noPop].map(\.rawValue)] }
    private static func run(_ scenario: Scenario, frames: Int, warmup: Int, directory: URL) throws -> [String: Any] {
        let previousPin = CityPalette.pinnedDayFraction
        CityPalette.pinnedDayFraction = scenario.dayFraction
        defer { CityPalette.pinnedDayFraction = previousPin }
        let paletteFrame = CityPalette.frame(date: date, demo: false), sample = paletteFrame.sample
        let incidentScene = scenario.name == "street-incident"
        let (snapshot, scape, staticPaths, director) = try incidentScene ? incident() : scene(for: scenario.map)
        let moodOverride = director.mood.withWeatherTier(scenario.weather)
        if scenario.fantasy != nil {
            for lead in fantasyWarmup {
                _ = director.frame(scape: scape, staticPaths: staticPaths, date: date.addingTimeInterval(lead),
                                   band: .province, reduceMotion: false, moodOverride: moodOverride, sample: sample,
                                   fantasyShowcase: scenario.fantasy) } }
        var camera = CityRenderHarness.fittedCamera(scape, staticPaths, in: size)
        if let scale = scenario.streetScale {
            guard let junction = scape.trafficControl.controls.first(where: { $0.kind == .signal }) else {
                throw ArgumentError("\(scenario.name): no signalled junction") }
            let focus = incidentScene ? scape.plots.first { $0.node.name == "n10" }!.footprint.cityCenter : junction.intersection.point
            let point = IsoProjection.project(focus.x, focus.y, 0.6)
            camera.scale = scale
            CityRenderHarness.center(&camera, on: point, in: size) }
        let band = ZoomBand(scale: camera.scale), stages = director.effectiveStages(at: date)
        let renderer = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: false,
                                    densityStages: stages, isInteracting: scenario.interacting)
        let surface = CityRenderHarness.Surface(renderer, snapshot: snapshot, size: size, scale: displayScale)
        let roads = director.roadCondition(scape: scape, staticPaths: staticPaths)
        func request(_ camera: CityCamera) -> CityGroundPlateRequest {
            surface.request(at: camera, palette: paletteFrame, storm: scenario.weather == .storm, roads: roads) }
        var grid = ""
        func frame(at frameDate: Date, camera: CityCamera, plate: CityBaseFrame?) -> (ms: Double, image: CGImage?, stepped: Bool) {
            let started = clock_gettime_nsec_np(CLOCK_UPTIME_RAW), simStart = CityFrameProfiler.start(), step = director.worldState?.clock.step
            let sky = director.worldSky(scape: scape, date: frameDate, mood: moodOverride, sample: sample,
                                        showcase: scenario.fantasy, reduceMotion: false)
            let state = director.frame(scape: scape, staticPaths: staticPaths, date: frameDate, band: band, reduceMotion: false,
                                       moodOverride: moodOverride, sample: sample, fantasyShowcase: scenario.fantasy, sky: sky)
            CityFrameProfiler.stop(.sim, simStart)
            let image = autoreleasepool { CityRenderHarness.composite(renderer, date: frameDate, frame: state, sample: sample,
                camera: camera, band: band, plate: plate, size: size, scale: displayScale) }
            let ms = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - started) / 1_000_000
            if grid.isEmpty { grid = gridSize(state) }
            return (ms, image, step != state.directives.world.step) }
        _ = CityFrameProfiler.drain()
        let requestAtStart = request(camera), coldPlate = captureTime { CityGroundPlate.render(requestAtStart) }
        var plate = coldPlate.value
        let cold = frame(at: date, camera: camera, plate: plate), coldPhases = CityFrameProfiler.drain()
        try CityRenderHarness.save(cold.image, to: directory.appendingPathComponent("\(scenario.name).png"))
        var plateMs: [Double] = [], frameMs: [Double] = [], worldSteps: [Double] = [], worldTotal = 0.0
        frameMs.reserveCapacity(frames)
        var lastImage: CGImage?, panned = camera, missesAtStart = CityRenderer.voxelCacheMisses
        for index in 1...(warmup + frames) {
            let measuring = index > warmup
            if index == warmup + 1 {
                _ = CityFrameProfiler.drain()
                missesAtStart = CityRenderer.voxelCacheMisses }
            if scenario.pan != .zero {
                panned.translation.width += scenario.pan.width
                panned.translation.height += scenario.pan.height
                // The scene re-requests a plate only once the drag leaves the
                // cached tile's keep margin; it rasterizes off-main.
                let desired = request(panned), visible = CityBaseLayerPolicy.visibleProjectedRect(camera: panned, viewport: size)
                if CityBaseLayerPolicy.needsRequest(displayed: plate?.key, desired: desired.key, visible: visible, scale: panned.scale) {
                    let rendered = captureTime { CityGroundPlate.render(desired) }
                    plate = rendered.value
                    if measuring { plateMs.append(rendered.ms) } } }
            let result = frame(at: date.addingTimeInterval(Double(index) / 60), camera: panned, plate: plate)
            if measuring {
                frameMs.append(result.ms)
                let worldMs = CityFrameProfiler.take(.world); worldTotal += worldMs
                if result.stepped { worldSteps.append(worldMs) }
                lastImage = result.image } }
        var steadyPhases = CityFrameProfiler.drain()
        steadyPhases[.world] = worldTotal
        let steadyMisses = CityRenderer.voxelCacheMisses.mapValues(Double.init).merging(
            missesAtStart.mapValues { -Double($0) }, uniquingKeysWith: +
        ).mapValues { $0 / Double(frames) }
        try CityRenderHarness.save(lastImage, to: directory.appendingPathComponent("\(scenario.name)-last.png"))

        return [
            "scenario": scenario.name,
            "cameraScale": Double(camera.scale),
            "band": "\(band)",
            "coldFrameMs": cold.ms,
            "coldPlateMs": coldPlate.ms,
            "frames": stats(frameMs),
            "framesMs": frameMs,
            "phasesPerFrameMs": phaseDictionary(steadyPhases, wall: frameMs.reduce(0, +), frames: frames),
            "coldPhasesMs": phaseDictionary(coldPhases, wall: cold.ms, frames: 1),
            "worldGrid": grid,
            "worldStepP95Ms": p95(worldSteps.sorted()),
            "cacheMissesPerFrame": steadyMisses,
            "panPlateRenders": plateMs.count,
            "panPlateMs": stats(plateMs),
        ] }
    /// `CityWorldSimulation.frame` alone, 120 consecutive 60 Hz ticks per map.
    private static func simTick(ticks: Int, outbreak: Bool) -> [String: Any] {
        var report: [String: Any] = ["scenario": outbreak ? "sim-tick-outbreak" : "sim-tick"], violations: [String] = []
        for map in [Map.colby, .demo] {
            let name = map == .colby ? "colby" : "demo"
            let (_, scape, staticPaths, director) = scene(for: map), sample = CityPalette.frame(date: date, demo: false).sample
            func tick(_ offset: Double) -> CityFrameState {
                director.frame(scape: scape, staticPaths: staticPaths, date: date + offset, band: .province,
                    reduceMotion: false, sample: sample) }
            let cold = captureTime { gridSize(tick(0)) }
            var warm = 0.0, shots = 0, peak = 0
            if outbreak {
                // One full-strength GPU incident on each map, independent of the showcase's extra CPU fire and outbreak.
                if let plot = scape.plots.first(where: { !$0.isCivic && director.worldState.plots[$0.id]?.pressure.fortified != true }) {
                    director.worldState.seedZone(plot.id, plot.footprint.cityCenter, strength: 1) }
                for i in 1...240 {
                    warm = Double(i) * WorldClock.dt
                    let combat = tick(warm).directives.world.combat
                    if combat.bodies.contains(where: { $0.kind == .zombie && $0.hp > 0 }) {
                        shots = combat.events.count { $0.kind == .rifle || $0.kind == .blast || $0.kind == .miss }
                        if shots > 0 { break } } }
                if shots == 0 { violations.append("\(name) outbreak never engaged") } }
            var samples: [Double] = [], stepped: [Double] = [], worldSteps: [Double] = []
            samples.reserveCapacity(ticks)
            var lastStep = director.worldState.clock.step
            var decisions: [Double] = [], physics: [Double] = [], traffic: [Double] = [], population: [Double] = []
            director.worldState.combatTiming = .init()
            _ = CityFrameProfiler.drain()
            for i in 1...ticks {
                let (frame, ms) = captureTime { tick(warm + Double(i) / 60) }
                let w = frame.directives.world, worldMs = CityFrameProfiler.take(.world)
                samples.append(ms)
                traffic.append(CityFrameProfiler.take(.traffic)); population.append(CityFrameProfiler.take(.population))
                if w.step != lastStep, let timing = director.worldState.combatTiming {
                    decisions.append(timing.decisions); physics.append(timing.physics)
                    stepped.append(ms); worldSteps.append(worldMs); lastStep = w.step }
                peak = max(peak, w.combat.bodies.count) }
            let resume = captureTime { _ = tick(1_800) }.ms, sampleStats = stats(samples)
            let limit = outbreak ? 0.50 : 0.60, worldP95 = p95(worldSteps.sorted())
            if sampleStats["p95"]! > limit { violations.append("\(name) tick p95 exceeds \(limit) ms") }
            if worldP95 > limit { violations.append("\(name) world-step p95 exceeds \(limit) ms") }
            if worldSteps.count != ticks / Int(60 * WorldClock.dt) { violations.append("\(name) unexpected world-step sample count \(worldSteps.count)") }
            report[name] = ["coldTickMs": cold.ms, "ticks": sampleStats, "resumeTickMs": resume,
                "worldGrid": cold.value, "worldStepP95Ms": worldP95, "warmupSeconds": warm,
                "phasesMs": ["combat.decisions": stats(decisions), "combat.physics": stats(physics), "traffic": stats(traffic), "population": stats(population)],
                "openingShots": shots, "peakCombatBodies": peak, "fixedStepFramesMs": stepped] }
        report["violations"] = violations
        return report } }
@MainActor enum CityFrameProfiler {
    struct CombatTiming: Sendable {
        private var stamp: UInt64 = 0
        private(set) var decisions = 0.0, physics = 0.0
        mutating func begin() { stamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
        mutating func decided() { let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); decisions = Double(now - stamp) / 1e6; stamp = now }
        mutating func resolved() { physics = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - stamp) / 1e6 }
    }
    enum Phase: Int, CaseIterable {
        case sim, backdrop, overlay, lights, staticWorld, depthSort, depthDraw, groundShadows, skyFX, labels
        case voxelBuild, voxelShade, traffic, population, world
        var label: String {
            switch self {
            case .sim: "sim.frame"
            case .traffic: "sim.traffic"
            case .population: "sim.population"
            case .world: "sim.world"
            case .backdrop: "backdrop"
            case .overlay: "overlay (total)"
            case .lights: "overlay.lights"
            case .staticWorld: "overlay.staticWorld"
            case .depthSort: "overlay.depthSort"
            case .depthDraw: "overlay.depthDraw"
            case .groundShadows: "overlay.groundShadows"
            case .skyFX: "overlay.weatherSkyFX"
            case .labels: "overlay.labels+ui"
            case .voxelBuild: "voxel.build (miss)"
            case .voxelShade: "voxel.shade (miss)" } } }
    static var isEnabled = false
    private static var nanos = [UInt64](repeating: 0, count: Phase.allCases.count)

    @inline(__always) static func start() -> UInt64 { isEnabled ? clock_gettime_nsec_np(CLOCK_UPTIME_RAW) : 0 }
    @inline(__always) static func stop(_ phase: Phase, _ start: UInt64) {
        guard isEnabled else { return }
        nanos[phase.rawValue] &+= clock_gettime_nsec_np(CLOCK_UPTIME_RAW) &- start }
    @inline(__always) fileprivate static func take(_ phase: Phase) -> Double { let i = phase.rawValue, elapsed = nanos[i]
        nanos[i] = 0
        return Double(elapsed) / 1_000_000 }
    /// Milliseconds accumulated per phase since the last drain; resets them.
    static func drain() -> [Phase: Double] { var result: [Phase: Double] = [:]
        for phase in Phase.allCases { result[phase] = take(phase) }
        return result } }
