import AppKit
import AVFoundation
import SwiftUI

private struct ArgumentError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message } }
private let captureDate = Date(timeIntervalSince1970: 1_788_998_400)
private let fantasyWarmup = [-110.0, -75, -40, -20, -8]

private func captureTime<T>(_ work: () -> T) -> (value: T, ms: Double) {
    let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    let value = work()
    return (value, Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) / 1_000_000) }
private func p95(_ sorted: [Double]) -> Double {
    sorted[Int(ceil(Double(sorted.count) * 0.95)) - 1] }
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
    private struct Options {
        let flags: Set<String>, values: [String: String], outputPath: String
        let dayFraction, duration, preRoll, speed: Double, endFraction: Double?
        let date: Date, weather: Weather, nightWeather: Weather?, theme: AppTheme
        let size: CGSize, zoom, renderScale: CGFloat, cameraScale: CGFloat?, cameraCenter, hover: CGPoint?
        let fantasy: CityFantasyShowcase?, hoverFantasy: CityFantasyKind?
        let fps: Int32, jobElapsedSeconds: Int?, benchFrames: Int
        var scenario: String { values["--city-scenario"] ?? "default" }
        var arrivals: String? { values["--city-arrivals"] }
        func focuses(_ subject: String) -> Bool { flags.contains("--city-focus-" + subject) }
        func weather(at sample: CityPalette.Sample) -> Weather { sample.night >= 0.3 ? nightWeather ?? weather : weather }
        @MainActor var identity: ClusterIdentity { .init(clusterUsername: values["--city-identity"] ?? "", localUsername: "") }
        init(_ args: [String], command: String) throws {
            let switches = Set(["titan", "camp", "port", "kaiju", "ufo", "balloon", "fantasy"]
                .map { "--city-focus-" + $0 } + ["--city-healthy"])
            var params = [String: String]()
            var iterator = args.makeIterator()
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
            dayFraction = try number("--city-t") ?? 0.55
            endFraction = try number("--city-t-end")
            duration = try number("--duration", positive: true) ?? 4
            speed = try number("--city-speed", positive: true) ?? 1
            guard speed <= 12 else { throw ArgumentError("Simulation speed is limited to 12×") }
            preRoll = try number("--city-preroll", positive: true) ?? 0
            guard preRoll <= 120 else { throw ArgumentError("Pre-roll is limited to 120 seconds") }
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
            weather = try parse("--city-weather", Weather.init(rawValue:)) ?? .auto
            nightWeather = try parse("--city-night-weather", Weather.init(rawValue:))
            theme = try parse("--theme", AppTheme.init(rawValue:)) ?? .graphite
            fantasy = try parse("--city-fantasy", CityFantasyShowcase.init(rawValue:))
            hoverFantasy = try parse("--city-hover-fantasy", CityFantasyKind.init(rawValue:))
            jobElapsedSeconds = try count("--city-job-elapsed-seconds")
            benchFrames = try count("--bench-frames") ?? 0 } }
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
                    violation("\(tag) at \(rect) vs \(shape.tag)") }
            } }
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
                    violation("Carcosa pose \(beat) leaves its grounded courtyard on \(king.plotID)") }
            } }
        }
        errors += CityVoxelCivic.auditPlacement(scape: scape) + CityVoxelTerrain.auditHills(staticPaths: staticPaths)
        errors += CanyonTerrain.auditPlacement(plots: scape.plots, terrain: staticPaths.canyon)
        print("placement-audit: \(plan.props.count) props, total violations=\(errors)")
        return errors }
    private static func shamblerFocus(_ agents: [CityAgentFrame]) -> CGPoint? {
        agents.first { $0.state == .shambleZombie || $0.state == .mutateBurst }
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
                fantasy.yellowKing.map { IsoProjection.project($0.x, $0.y, $0.z) },
                IsoProjection.project(kaiju.x, kaiju.y, 10),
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
        case .fairyRing: return fantasy.fairy.map { IsoProjection.project($0.center.x, $0.center.y, 0.15) } }
    }
    // Captured scheduler data round-trips through the same model as live snapshots.
    private static func fixture(_ name: String, _ date: Date) -> ClusterSnapshot {
        let bundle = Bundle.main.url(forResource: "ColbyGPUCluster_ColbyGPUCluster", withExtension: "bundle")
            .flatMap(Bundle.init(url:)) ?? Bundle.module
        guard let url = bundle.url(forResource: name, withExtension: "json", subdirectory: "Scenarios"),
              let data = try? Data(contentsOf: url),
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
            let count = node.gpuCount, large = count >= 4
            let used = node.allocatedGPUCount / (large ? 2 : 1)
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
    private static func render(options: Options, video: Bool) throws {
        let previousPin = CityPalette.pinnedDayFraction
        CityPalette.pinnedDayFraction = options.dayFraction
        defer { CityPalette.pinnedDayFraction = previousPin }
        let paletteFrame = CityPalette.frame(date: options.date, demo: false)
        let sample = paletteFrame.sample

        var prior: ClusterSnapshot?
        let scenario = options.scenario, finish = ["handoff", "outbreak", "meteor"].contains(scenario)
        let replay = try scenario == "tour" ? CityRenderBenchmark.incident(touring: true, date: options.date - options.preRoll) : nil
        var snapshot = try replay?.0 ?? captureSnapshot(options, prior: &prior)
        if options.flags.contains("--city-healthy") { snapshot = healthySnapshot(snapshot) }
        if let node = options.values["--city-drain"] ?? (options.fantasy == .zombies ? snapshot.nodes.first?.name : nil) {
            snapshot = try drainedSnapshot(snapshot, node: node) }
        if let seconds = options.jobElapsedSeconds { snapshot = withRunningElapsed(snapshot, seconds: seconds) }
        var scape = replay?.1 ?? CityScape.build(snapshot: snapshot)
        let staticPaths = replay?.2 ?? CitySceneStaticPaths(scape: scape)

        let accelerated = options.scenario == "decay" || options.scenario == "canyon"
        let director = replay?.3 ?? CityWorldSimulation(durations: accelerated
            ? .init(weathered: 1, overgrown: 2, derelict: 3, reclaimed: 4)
            : finish && scenario != "handoff" ? .init(weathered: 4, overgrown: 9, derelict: 14, reclaimed: 20) : .standard)
        let leadTime = options.preRoll > 0 ? options.preRoll : (options.arrivals == nil ? 10 : 3.5)
        let observedAt = options.date.addingTimeInterval(scenario == "shroud" ? -190 : -leadTime)
        // The first poll precedes the capture. Future-dated samples are
        // correctly rejected by the live lifecycle ledger, even in a replay.
        stamp(&snapshot, at: observedAt)
        func observe(_ input: ClusterSnapshot, in world: CityScape, settled: Bool) {
            director.reconcile(scape: world, date: input.generatedAt, reduceMotion: settled, identity: options.identity,
                observation: .init(snapshot: input, telemetry: input.telemetry ?? .empty)) }
        if var prior {
            stamp(&prior, at: observedAt.addingTimeInterval(-12))
            let before = scape.updatingActivity(from: prior)
            observe(prior, in: before, settled: true)
            _ = director.frame(scape: before, staticPaths: staticPaths, date: prior.generatedAt, band: .city, reduceMotion: true) }
        if scenario == "shift" || scenario == "stalled" {
            for delay in [32.0, 16.0] {
                let instant = observedAt.addingTimeInterval(-delay)
                var poll = scenario == "shift" ? shiftSnapshot(date: instant) : snapshot
                stamp(&poll, at: instant)
                observe(poll, in: scape, settled: true) }
        } else if accelerated {
            for seconds in (1...4).reversed() {
                let instant = observedAt.addingTimeInterval(-Double(seconds))
                let prior = options.scenario == "decay" ? decaySnapshot(date: instant, used: seconds + 1, count: 8)
                    : colbySnapshot(date: instant)
                observe(prior, in: CityScape.build(snapshot: prior), settled: true) } }
        if let name = options.arrivals {
            var before = snapshot
            stamp(&before, at: observedAt.addingTimeInterval(-6.5))
            guard let index = before.nodes.firstIndex(where: { $0.name == name && !$0.jobs.isEmpty }) else {
                throw ArgumentError("No jobs to replay on \(name)") }
            before.nodes[index].jobs = []
            observe(before, in: CityScape.build(snapshot: before), settled: false) }
        if replay == nil { observe(snapshot, in: scape, settled: false) }
        let initialWeather = options.weather(at: sample)
        let moodOverride = initialWeather.tier.map { director.mood.withWeatherTier($0) }
        if options.fantasy == .eldritch { director.triggerUFOInvestigate(at: options.date.addingTimeInterval(-6)) }
        var nextPoll = 1.0
        func advance(_ date: Date) {
            let elapsed = date.timeIntervalSince(observedAt)
            guard finish, elapsed >= nextPoll else { return }
            nextPoll = floor(elapsed) + 1
            if elapsed >= CityWorldDirector.handoffDelay, let prior, promoteHandoff(&snapshot, prior: prior) {
                scape = scape.updatingActivity(from: snapshot) }
            stamp(&snapshot, at: date)
            observe(snapshot, in: scape, settled: false) }
        func tick(_ time: Date, _ band: ZoomBand) -> CityFrameState {
            advance(time)
            return director.frame(scape: scape, staticPaths: staticPaths, date: time, band: band,
                reduceMotion: false, moodOverride: moodOverride, sample: sample, fantasyShowcase: options.fantasy) }
        if options.preRoll > 0 || options.arrivals != nil {
            for i in 0..<Int(ceil(leadTime * 12)) { _ = tick(observedAt.addingTimeInterval(Double(i) / 12), .city) }
        } else if options.fantasy != nil && replay == nil {
            for offset in fantasyWarmup { _ = tick(options.date.addingTimeInterval(offset), .province) }
        } else if scenario == "incidents" {
            for i in -16..<0 { _ = tick(options.date.addingTimeInterval(Double(i) / 8), .city) } }
        var camera = Self.fittedCamera(scape, staticPaths, in: options.size)
        let viewportCenter = CGPoint(x: options.size.width / 2, y: options.size.height / 2)
        func centerCamera(on point: CGPoint) { Self.center(&camera, on: point, in: options.size) }
        if let fixedScale = options.cameraScale {
            let fittedCenter = camera.invert(viewportCenter)
            camera.scale = fixedScale.clamped(to: CityCamera.minimumScale...CityCamera.scaleRange.upperBound)
            centerCamera(on: fittedCenter)
        } else if options.zoom != 1 { camera.zoom(by: options.zoom, anchor: viewportCenter) }
        if let focusNode = options.values["--city-focus"] {
            guard let plot = scape.plots.first(where: { $0.id == focusNode || $0.node.name == focusNode }) else {
                throw ArgumentError("No plot matches --city-focus \(focusNode)") }
            let deck = plot.isCivic ? tick(options.date, ZoomBand(scale: camera.scale)).sitePoses[plot.id]?.deckZ : nil
            centerCamera(on: IsoProjection.project(plot.footprint.midX, plot.footprint.midY, deck ?? 0)) }
        if options.focuses("port") {
            let pier = CityVoxelWaterfront.pivot, berth = CityVehicleSystem.ferryDock.mooring
            centerCamera(on: IsoProjection.project((pier.x + berth.x) / 2, (pier.y + berth.y) / 2)) }
        if options.focuses("camp"), let camp = staticPaths.campgrounds.first {
            centerCamera(on: IsoProjection.project(camp.center.x, camp.center.y)) }
        if options.focuses("titan") {
            let center = tick(options.date, .province).fantasy.golem.center
            let bounds = CityVoxelTitan.resting.projectedBounds(at: IsoProjection.project(center.x, center.y, CityVoxelGolemMeadow.floorZ))
            centerCamera(on: bounds.cityCenter) }
        if ["balloon", "kaiju", "ufo", "fantasy"].contains(where: options.focuses) {
            let frame = tick(options.date, .province)
            if options.focuses("fantasy"), let point = fantasyFocus(frame.fantasy, kaiju: frame.kaiju, agents: frame.agents, showcase: options.fantasy) {
                centerCamera(on: point)
            } else if options.focuses("ufo") {
                let ufo = frame.ufo
                centerCamera(on: IsoProjection.project(ufo.x, ufo.y, ufo.altitude * 0.45))
            } else if options.focuses("kaiju") {
                centerCamera(on: IsoProjection.project(frame.kaiju.x, frame.kaiju.y, 8))
            } else if options.focuses("balloon") {
                let a = CityRenderer.balloonAnchor(model: frame.balloon, bounds: staticPaths.groundWorldBounds)
                centerCamera(on: IsoProjection.project(a.x, a.y, a.z)) } }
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
                let matches = scape.plots.compactMap { staticPaths.placement.activities[$0.id] }
                    .filter { "\($0.kind)" == kind }
                if matches.indices.contains(index) {
                    let scene = matches[index]
                    return IsoProjection.project(scene.x, scene.y, scene.z + 0.7) } }
            throw ArgumentError("No matching focus target: \(query)") }
        if let query = options.values["--city-focus-activity"] { centerCamera(on: try target(query, traffic: false)) }
        if let query = options.values["--city-focus-traffic"] { centerCamera(on: try target(query, traffic: true)) }
        let band = ZoomBand(scale: camera.scale)
        var stages = director.effectiveStages(at: options.date)
        // State-comparison fixtures hold massing constant: only architectural
        // treatment changes, not job-progress-driven construction density.
        if ["allocated", "free", "drained", "unknown"].contains(options.scenario) {
            stages = Dictionary(uniqueKeysWithValues: scape.plots.map { ($0.id, 10) }) }
        var renderer = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: false, densityStages: stages)

        let frame = director.frame(scape: scape, staticPaths: staticPaths, date: options.date,
                                   band: band, reduceMotion: false,
                                   moodOverride: moodOverride, lightningFlashOverride: initialWeather.lightningFlash,
                                   sample: sample, fantasyShowcase: options.fantasy)
        if ProcessInfo.processInfo.environment["CITY_PLACEMENT_AUDIT"] != nil {
            auditPlacement(scape: scape, staticPaths: staticPaths, vehicles: frame.vehicles,
                           fantasy: director.fantasyLayout(scape: scape, staticPaths: staticPaths),
                           carcosa: frame.fantasy.yellowKing, ruinTiers: frame.directives.ruinTiers) }
        if let id = options.values["--city-focus-agent"] {
            let parts = id.split(separator: "#", maxSplits: 1)
            let ordinal = parts.count > 1 ? Int(parts[1]) ?? 0 : 1
            let pose = parts.first.map(String.init) ?? id
            let matches = frame.agents.filter {
                $0.opacity > 0.5 && (pose == "hoist" ? $0.scaffoldLift != nil : $0.state.rawValue == pose) }
            guard let agent = frame.agents.first(where: { $0.id == id })
                ?? (ordinal > 0 && ordinal <= matches.count ? matches[ordinal - 1] : nil) else {
                let choices = frame.agents.map { "\($0.id):\($0.state.rawValue)" }
                throw ArgumentError("No agent \(id). Available: \(choices.joined(separator: ", "))") }
            centerCamera(on: IsoProjection.project(agent.x, agent.y, agent.z + 0.75)) }
        let track = try options.values["--city-focus-live"].map { try liveFocus($0, frame, scape, staticPaths) }
        if let point = track?(frame) { centerCamera(on: point) }
        if let center = options.cameraCenter { centerCamera(on: center) }
        let cameraSnapshot = camera
        var hoverPoint = options.hover
        if let kind = options.hoverFantasy {
            guard let point = fantasyHoverPoint(frame.fantasy, agents: frame.agents, kind: kind) else {
                throw ArgumentError("No \(kind.rawValue) in this frame to hover over") }
            hoverPoint = cameraSnapshot.apply(point) }
        let hitSink = hoverPoint == nil ? nil : CitySceneHitSink()
        let queuePlot = options.values["--city-queue-hud"].flatMap { name in scape.plots.first { $0.node.name == name } }
        let surface = Surface(renderer, snapshot: snapshot, size: options.size, scale: options.renderScale)
        var plate: CityBaseFrame?
        func image(_ index: Int, _ count: Int) throws -> CGImage {
            let date = options.date.addingTimeInterval(options.speed * Double(index) / Double(options.fps))
            let old = scape.observationID
            advance(date)
            if scape.observationID != old { renderer = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: false) }
            if finish || prior != nil { renderer.densityStages = director.effectiveStages(at: date) }
            if let end = options.endFraction {
                CityPalette.pinnedDayFraction = options.dayFraction + (end - options.dayFraction) * Double(index) / Double(max(1, count - 1)) }
            let palette = CityPalette.frame(date: date, demo: false)
            let weather = options.weather(at: palette.sample)
            let state = index == 0 ? frame : director.frame(scape: scape, staticPaths: staticPaths, date: date,
                band: band, reduceMotion: false,
                moodOverride: weather.tier.map { director.mood.withWeatherTier($0) },
                lightningFlashOverride: weather.lightningFlash, sample: palette.sample, fantasyShowcase: options.fantasy)
            if options.cameraCenter == nil {
                if let point = track?(state) { centerCamera(on: point) }
                else if options.focuses("titan"), let foot = state.fantasy.golem.location {
                    centerCamera(on: IsoProjection.project(foot.x, foot.y, 5)) } }
            let request = surface.request(at: camera, palette: palette,
                                          storm: state.mood.tier == .storm, roads: state.roadCondition)
            let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: options.size)
            if plate.map({ CityBaseLayerPolicy.covers($0.key, desired: request.key, visible: visible, scale: camera.scale) }) != true {
                plate = CityGroundPlate.render(request) }
            guard let plate, let output = composite(renderer, date: date, frame: state, sample: palette.sample,
                camera: camera, band: band, plate: plate, size: options.size, scale: options.renderScale,
                theme: options.theme, hover: hoverPoint, hitSink: hitSink, queuePlot: queuePlot) else {
                throw ArgumentError("Could not render frame \(index)") }
            return output }
        if video { return try record(options, image: image) }
        try save(image(0, 1), to: URL(fileURLWithPath: options.outputPath))
        print("render-city: weather=\(options.weather.rawValue) scale=\(cameraSnapshot.scale) band=\(band)")
        if ProcessInfo.processInfo.environment["CITY_CAPTURE_MAP"] != nil {
            for p in scape.plots { print("\(p.id): \(p.footprint.cityCenter) \(frame.activityText(for: p.id))") }
            for car in frame.vehicles.queue { print("\(car.reasonText): \(car.worldPosition)") }
            for car in frame.vehicles.ambient where car.response != nil {
                let hose = car.hoseTarget.map { " hose=\($0)" } ?? ""
                print("response \(car.id) \(car.reasonText) \(car.incidentPlot ?? "") parked=\(car.parked) \(car.worldPosition)\(hose)") }
            let world = frame.directives.world
            for event in world.log.events { print("world \(event)") }
            for stop in CityRenderBenchmark.stops(frame, scape, staticPaths) { print("stop \(stop.kind) \(stop.id) \(IsoProjection.unproject(stop.focus))") }
            for fire in world.fires { print("fire \(fire.plotID) \(fire.point) intensity=\(fire.intensity) mass=\(fire.mass)") }
            for call in frame.directives.services { print("service \(call.kind) \(call.plotID) \(call.point) age=\(call.age)") }
            print("construction \(world.plots.filter { $0.value.life == .foundations }.keys.sorted()) occupied rooms \(frame.occupiedRooms.count)")
            let f = frame.fantasy
            print("kaiju \(frame.kaiju.x),\(frame.kaiju.y) beam \(f.kaiju.skyBeam) target \(String(describing: f.kaiju.target)) z \(frame.kaiju.targetZ) \(String(describing: frame.kaiju.strike))")
            print("UFO \(frame.ufo.x),\(frame.ufo.y) z=\(frame.ufo.altitude) golem \(f.golem.center)")
            print("rim \(String(describing: f.cthulhu?.site)) king \(String(describing: f.yellowKing)) meteor \(String(describing: f.meteor))") }
        if options.benchFrames > 0 {
            benchmarkFrames(options: options, renderer: CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: false,
                                       densityStages: stages, isInteracting: true),
                camera: cameraSnapshot, band: band, paletteFrame: paletteFrame, director: director,
                moodOverride: moodOverride, surface: surface) } }
    fileprivate static func fittedCamera(_ scape: CityScape, _ paths: CitySceneStaticPaths, in size: CGSize) -> CityCamera {
        CityCamera.fitting(worldScreenBounds: CitySceneView.framedWorldBounds(scape: scape, staticPaths: paths),
            in: size, margin: 24, labelInset: 30) }
    static func center(_ camera: inout CityCamera, on point: CGPoint, in size: CGSize) {
        camera.translation = CGSize(width: size.width / 2 - point.x * camera.scale, height: size.height / 2 - point.y * camera.scale) }
    /// Frame actual actors and response geometry without changing their simulation.
    private static func liveFocus(_ query: String, _ frame: CityFrameState, _ scape: CityScape, _ paths: CitySceneStaticPaths) throws -> (CityFrameState) -> CGPoint? {
        let parts = query.split(separator: ":", maxSplits: 1), scope = parts.dropFirst().first.map(String.init)
        let shot = parts.first.map(String.init) ?? ""
        let plots = scope.map { key in scape.plots.filter { $0.id == key || $0.node.name == key } } ?? scape.plots
        func match(_ id: String?) -> Bool { scope == nil || plots.contains { $0.id == id } }
        func vehicle(_ car: CityVehicle) -> CGPoint { IsoProjection.project(car.x, car.y, car.surfaceZ + 0.7) }
        switch shot {
        case "thermal":
            if let strike = frame.kaiju.strike, match(strike.plotID) { return { _ in frame.kaiju.strikeFocus } }
        case "meteor":
            if let m = frame.fantasy.meteors.first(where: { match($0.plotID) }) {
                let entry = CityWorldDirector.meteorPosition(site: m.site, fall: 0)
                let sky = IsoProjection.project(entry.x, entry.y, entry.z), land = IsoProjection.project(m.site.x, m.site.y, 2)
                return { state in
                    let fall = state.fantasy.meteors.first { $0.plotID == m.plotID }?.fall ?? 1
                    let u = 0.53 * (1 - CityWorldPolicy.smoothstep(0.05, 1, fall))
                    return CGPoint(x: land.x + (sky.x - land.x) * u, y: land.y + (sky.y - land.y) * u) } }
        case "wreck", "wall", "boat", "crater", "closure":
            if let stop = CityRenderBenchmark.stops(frame, scape, paths).first(where: { $0.kind == shot && (scope == nil || $0.id == scope || match($0.id)) }) {
                return { _ in stop.focus } }
        case "fire", "utility", "supply", "tow":
            if let car = frame.vehicles.ambient.first(where: { $0.response?.rawValue == shot && match($0.incidentPlot) }) {
                let street = vehicle(car)
                let target: CGPoint?
                if let a = car.hoseTarget { target = IsoProjection.project(a.x, a.y, a.z) }
                else if car.response == .fire, let fire = frame.directives.world.fires.first(where: { $0.plotID == car.incidentPlot }) {
                    target = IsoProjection.project(fire.point.x, fire.point.y, fire.z)
                } else {
                    target = frame.directives.services.first { $0.plotID == car.incidentPlot && $0.kind == car.response }
                        .map { IsoProjection.project($0.point.x, $0.point.y, frame.sitePoses[$0.plotID]?.deckZ ?? 0) } }
                let scene = target ?? frame.agents.first { $0.plotID == car.incidentPlot && ($0.state == .repair || $0.duty == car.response) }
                    .map { IsoProjection.project($0.x, $0.y, $0.z + 0.7) } ?? street
                return { _ in CGPoint(x: (street.x + scene.x) / 2, y: (street.y + scene.y) / 2) } }
        case "commute":
            if let plot = plots.first(where: { frame.vehicles.commuteByPlotID[$0.id]?.contains(where: { !$0.parked }) == true }),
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
    @MainActor struct Surface {
        let renderer: CityRenderer, signature: String
        let size: CGSize, displayScale: CGFloat, bounds: CGRect

        init(_ renderer: CityRenderer, snapshot: ClusterSnapshot, size: CGSize, scale: CGFloat) {
            self.renderer = renderer
            signature = CityScape.geometrySignature(of: snapshot)
            self.size = size
            displayScale = scale
            bounds = CityBaseLayerPolicy.contentBounds(staticPaths: renderer.staticPaths) }
        func request(at camera: CityCamera, palette: CityPaletteFrame, storm: Bool,
                     roads: CityRoadCondition?) -> CityGroundPlateRequest {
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
                renderer.drawBackdrop(context: &context, size: size, sample: sample, date: date,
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
                    throw writer.error ?? ArgumentError("Failed to encode video frame \(index)") }
            } }
        writer.endSession(atSourceTime: time(count))
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else { throw writer.error ?? ArgumentError("Incomplete video") }
        let files = FileManager.default
        if files.fileExists(atPath: destination.path) { _ = try files.replaceItemAt(destination, withItemAt: temp) }
        else { try files.moveItem(at: temp, to: destination) } }
    private static func benchmarkFrames(options: Options, renderer: CityRenderer, camera: CityCamera, band: ZoomBand,
        paletteFrame: CityPaletteFrame, director: CityWorldSimulation,
        moodOverride: ClusterMood?, surface: Surface) {
        func printStats(_ label: String, _ samples: [Double]) {
            let stats = CityRenderBenchmark.stats(samples)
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
            let date = options.date.addingTimeInterval(Double(frame) / 60)
            let state = director.frame(scape: renderer.scape, staticPaths: renderer.staticPaths, date: date,
                                       band: band, reduceMotion: renderer.reduceMotion,
                                       moodOverride: moodOverride, lightningFlashOverride: options.weather.lightningFlash,
                                       sample: paletteFrame.sample)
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
            print(String(format: "bench-plate: %dx%d pixelScale=%.4f %.1fMB",
                plate.image.width, plate.image.height, plate.pixelScale,
                Double(plate.image.bytesPerRow * plate.image.height) / 1_048_576)) } }
    private static func captureSnapshot(_ options: Options, prior: inout ClusterSnapshot?) throws -> ClusterSnapshot {
        let date = options.date, scenario = options.scenario
        switch scenario {
        case "lease", "backlog", "thermal", "stalled", "leisure", "avenue", "stage", "rebirth", "restoration", "handoff", "outbreak", "meteor", "shroud":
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
        } else if let node = comparisonNode(scenario) {
            snapshot.nodes[0] = node
            snapshot.pending = [] }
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
    static func vacantSnapshot(date: Date) -> ClusterSnapshot {
        var s = colbySnapshot(date: date)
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
        case "outbreak", "handoff", "meteor":
            if scenario != "outbreak" { s.pending = [ticket("n7", 1, 1)] }
            prior = s
            s.staleLeases = []
            for host in scenario == "meteor" ? ["n7", "n10"] : ["n7"] {
                let i = index(host), node = s.nodes[i], gpu = node.gres[0], job = node.jobs[0]
                s.staleLeases?.append(.init(id: "complete-\(host)", profile: gpu.profile, state: "closed", jobID: job.id,
                    jobState: "COMPLETED", node: host, expiresAt: date))
                s.nodes[i] = .init(name: host, gres: [usage(gpu, 0)], state: "IDLE", status: .idle, stateLabel: "Idle", jobs: [])
                s.telemetry?.nodes[host] = .init(name: host, devices: (0..<gpu.count).map {
                    .init(index: $0, name: gpu.gpuType, utilizationPercent: 0, memoryUsedMiB: 0, memoryTotalMiB: gpu.vramGB * 1024)
                })
            }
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
    case noTeleport = "A7 noTeleport", perf = "A8 perf"

    @MainActor final class Audit {
        private var previous: [String: CGPoint] = [:]
        private(set) var violations = Set<String>()
        func fail(_ check: TourCheck, _ detail: String) { violations.insert("\(check.rawValue): \(detail)") }
        func motion(_ frame: CityFrameState, _ camera: CityCamera) {
            var current: [String: CGPoint] = [:]
            func track(_ id: String, _ x: CGFloat, _ y: CGFloat, _ z: CGFloat) {
                let p = IsoProjection.project(x, y, z)
                if let q = previous[id], hypot(p.x - q.x, p.y - q.y) * camera.scale > 6 { fail(.noTeleport, id) }
                current[id] = p }
            func car(_ v: CityVehicle) { track("vehicle:" + v.id, v.x, v.y, v.surfaceZ) }
            for a in frame.agents where a.opacity > 0 && !a.shelteredIndoors { track(a.id, a.x, a.y, a.z) }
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
            let image = render(sink)
            let view = CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: size)
            for boat in d.telemetry.ledger.moorings(canyon: paths.canyon, time: world.simTime, identity: frame.identity) {
                let id = boat.entry.job.id, foot = boat.foot
                if frame.sitePoses.values.contains(where: { boat.hull.intersects($0.site.sweptFootprint) }) { fail(.boatClear, id) }
                if view.contains(IsoProjection.project(foot.x, foot.y, foot.z)),
                   !entities.contains(where: { $0.id == "supply-\(id)" && $0.layer == .world }) { fail(.boatClear, "layer \(id)") } }
            for e in entities where e.id.hasPrefix("supply-") && e.layer != .world { fail(.boatClear, e.id) }
            for (id, pose) in frame.sitePoses {
                let deck = pose.deckZ
                guard let island = entities.first(where: { $0.id == "island.\(id)" }) else { continue }
                for e in entities where e.layer == .aerial && e.box.maxZ < deck && e.projectedVisualBounds.intersects(island.projectedVisualBounds) {
                    fail(.aerialOverIsland, "\(e.id) over \(id)") }
                if let k = world.field.plotIDs.firstIndex(of: id), world.field.decals[UInt16(k + 1)] != nil, !decks.contains(id) { fail(.surfaceZ, id) }
                if let center = world.craters[id], let plot = scape.plots.first(where: { $0.id == id }), let state = world.plots[id] {
                    if plot.civicArchetype == .courtyard, view.contains(IsoProjection.project(center.x, center.y, deck)), !courts.contains(id) { fail(.craterRazes, id) }
                    for e in sink.entities where e.id.hasPrefix("island.\(id).tree.") {
                        if case let .tree(x, y, _, _) = e.hitTarget, hypot(x - center.x, y - center.y) < state.craterRadius { fail(.craterRazes, e.id) } } }
            }
            for fire in world.fires {
                guard let deck = frame.sitePoses[fire.plotID]?.deckZ else { continue }
                if abs(fire.z - deck) >= 0.25 || abs(world.anchor(fire.cell).z - deck) >= 0.25 { fail(.surfaceZ, fire.plotID) } }
            for (id, center) in world.craters {
                let point = IsoProjection.project(center.x, center.y, frame.sitePoses[id]?.deckZ ?? CityScale.plotSlabHeight)
                guard view.contains(point) else { continue }
                guard let target = sink.entities.first(where: { $0.hitTarget == .meteor(id) })?.hitTarget,
                      let impact = world.impactText(id), CityWhyText.text(for: target, frame: frame, scape: scape,
                          band: ZoomBand(scale: camera.scale)) == "Meteor · " + impact else { fail(.tooltipCoherent, id); continue } }
            return image } }
}

@MainActor enum CityRenderBenchmark {
    enum Map { case colby, demo }
    struct Scenario {
        let name: String, map: Map
        var dayFraction: Double = 0.55, weather: WeatherTier = .calm, fantasy: CityFantasyShowcase?
        /// Street close-up on the first signalled junction at this camera scale.
        var streetScale: CGFloat?
        /// Screen points the camera drags per frame.
        var pan: CGSize = .zero
        var interacting = false }
    static let scenarios: [Scenario] = [
        Scenario(name: "colby-full-day", map: .colby),
        Scenario(name: "colby-full-night", map: .colby, dayFraction: 0.95, fantasy: .dragon),
        Scenario(name: "demo-full-day", map: .demo),
        Scenario(name: "street-day", map: .colby, streetScale: 3.2),
        Scenario(name: "street-night", map: .colby, dayFraction: 0.95, streetScale: 3.2),
        Scenario(name: "street-storm", map: .colby, weather: .storm, streetScale: 3.2),
        Scenario(name: "street-incident", map: .colby, streetScale: 3.2),
        Scenario(name: "tour", map: .colby),
        Scenario(name: "pan-sweep-night", map: .colby, dayFraction: 0.95, streetScale: 1.8,
                 pan: CGSize(width: -14, height: -7), interacting: true),
    ]

    static let size = CGSize(width: 1600, height: 1000)
    static let displayScale: CGFloat = 2
    static let date = captureDate

    /// Returns an exit status if the process was launched for a benchmark.
    static func runIfRequested() -> Int32? {
        let args = ProcessInfo.processInfo.arguments
        guard let flag = args.firstIndex(of: "--bench-city") else { return nil }
        func value(_ key: String) -> String? { args.firstIndex(of: key).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        do {
            guard flag + 1 < args.count else { throw ArgumentError("--bench-city requires a scenario") }
            let name = args[flag + 1]
            guard let outDir = value("--bench-out") else { throw ArgumentError("--bench-out <dir> is required") }
            let frames = value("--bench-frames").flatMap(Int.init) ?? 30
            let warmup = value("--bench-warmup").flatMap(Int.init) ?? 5
            let directory = URL(fileURLWithPath: outDir, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // Headless captures have no foreground window or display link to keep the process interactive.
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "City frame profiling")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            CityFrameProfiler.isEnabled = true
            let report: [String: Any]
            if name == "tour" { report = try tour(directory: directory) }
            else if name == "sim-tick" {
                report = simTick(ticks: max(frames, 120))
            } else if let scenario = scenarios.first(where: { $0.name == name }) {
                report = try run(scenario, frames: max(1, frames), warmup: max(0, warmup), directory: directory)
            } else {
                throw ArgumentError("Unknown scenario \(name); expected sim-tick or \(scenarios.map(\.name))") }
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
    fileprivate static func stats(_ samples: [Double]) -> [String: Double] {
        let sorted = samples.sorted()
        let count = sorted.count
        guard count > 0 else { return [:] }
        return [
            "mean": sorted.reduce(0, +) / Double(count),
            "p50": (sorted[(count - 1) / 2] + sorted[count / 2]) / 2,
            "p95": p95(sorted),
            "max": sorted[count - 1],
            "n": Double(count),
        ] }
    private static func phaseDictionary(_ phases: [CityFrameProfiler.Phase: Double], wall: Double, frames: Int) -> [String: Double] {
        let profiled = [CityFrameProfiler.Phase.sim, .backdrop, .overlay].reduce(0) { $0 + (phases[$1] ?? 0) }
        var result = ["raster+compose": max(0, wall - profiled) / Double(frames)]
        for (phase, ms) in phases where ms > 0 || phase == .world { result[phase.label] = ms / Double(frames) }
        return result }
    private static func gridSize(_ frame: CityFrameState) -> String {
        let field = frame.directives.world.field
        return "\(field.w)×\(field.h)" }
    fileprivate static func incident(touring: Bool, audit: TourCheck.Audit? = nil, date: Date = captureDate) throws -> (ClusterSnapshot, CityScape, CitySceneStaticPaths, CityWorldSimulation) {
        var prior: ClusterSnapshot?
        let start = date - (touring ? 36.5 : 4)
        var s = try CityRenderHarness.replay("meteor", at: start, prior: &prior)
        let director = CityWorldSimulation()
        var scape = CityScape.build(snapshot: prior!)
        let paths = CitySceneStaticPaths(scape: scape)
        func receive(_ value: ClusterSnapshot, _ t: Date, crashes: [Crash] = []) {
            var poll = value
            poll.generatedAt = t; poll.telemetry?.sampledAt = t
            scape = scape.updatingActivity(from: poll)
            director.reconcile(scape: scape, date: t, reduceMotion: false, observation: .init(snapshot: poll, telemetry: poll.telemetry ?? .empty, crashes: crashes))
        }
        func tick(_ t: Date) -> CityFrameState { director.frame(scape: scape, staticPaths: paths, date: t, band: .city, reduceMotion: false) }
        receive(prior!, start - 12); var observed = tick(start - 12)
        for step in 0...Int(date.timeIntervalSince(start) * 4) {
            let t = start + Double(step) / 4
            if touring && step % 24 == 0 {
                func finish(_ host: String, cpu: Bool) {
                    var node = (cpu ? s.cpuNodes : s.nodes).first { $0.name == host }!
                    let job = node.jobs.removeLast()
                    s.staleLeases?.append(.init(id: "end-\(job.id)", profile: node.profile, state: "closed", jobID: job.id, jobState: "COMPLETED", node: host, expiresAt: t))
                    if cpu { node.cpu = .init(total: node.cpu!.total, allocated: node.jobs.reduce(0) { $0 + ($1.cpus ?? 0) }) }
                    else { node.gres = node.gres.map { .init(gpuType: $0.gpuType, profile: $0.profile, vramGB: $0.vramGB, count: $0.count, used: node.jobs.count) } }
                    if node.jobs.isEmpty { node = .init(name: host, gres: node.gres, state: "IDLE", status: .idle, stateLabel: "Idle", jobs: [], cpu: node.cpu, kind: node.kind, partitions: node.partitions) }
                    if cpu { s.cpuNodes[s.cpuNodes.firstIndex { $0.name == host }!] = node }
                    else { s.nodes[s.nodes.firstIndex { $0.name == host }!] = node } }
                var crashes: [Crash] = []
                switch step / 24 {
                case 0: finish("n3", cpu: true)
                case 1: finish("n25", cpu: true)
                case 2: finish("n2", cpu: false)
                case 3: finish("n1", cpu: false)
                case 4: s.cpuPending = (1...4).map { .init(id: "tour\($0)", user: "visitor", name: "analysis", reason: "Resources", limitSeconds: 3600, partition: "normal", cpus: 8, reqNodes: ["n25"]) }
                case 5: CityRenderHarness.promoteHandoff(&s, prior: prior!)
                case 6:
                    let world = observed.directives.world, field = world.field
                    var closest = CGFloat.infinity
                    for car in observed.vehicles.ambient where car.response == nil {
                        let p = car.worldPosition
                        guard let i = field.index(p), field.flags[i] & WorldField.road != 0, !field.blocksDriving(i),
                              let distance = world.craters.values.map({ $0.cityDistance(p) }).min(), distance < closest else { continue }
                        closest = distance; crashes = [.init(cell: i, id: car.id)] }
                    guard !crashes.isEmpty else { throw ArgumentError("tour: no civilian on an open road") }
                default: break }
                receive(s, t, crashes: crashes)
            } else if step == 0 { receive(s, t) }
            observed = tick(t)
            if touring && (step == 20 || step == 92) {
                let world = observed.directives.world, host = step == 20 ? "n3" : "n1"
                for p in scape.plots where p.node.name == host {
                    if world.craters[p.id] != nil || world.plots[p.id]?.buildings.allSatisfy({ $0.integrity == 1 }) != true { audit?.fail(.partialNoImpact, p.id) } } }
        }
        return (s, scape, paths, director) }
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
            if ledger.reserved(plot.id) { add("reservation", plot.id, plot.footprint.cityCenter, CityScale.plotSlabHeight) } }
        for fire in world.fires { add("fire", "\(fire.id)", fire.point, fire.z) }
        for boat in ledger.moorings(canyon: paths.canyon, time: world.simTime, identity: .init()) {
            add("boat", boat.entry.job.id, .init(x: boat.foot.x, y: boat.foot.y), boat.foot.z) }
        for i in world.wrecks.keys.sorted() { add("wreck", "\(i)", world.field.center(i), 0) }
        for id in world.containments.keys.sorted() {
            guard let c = world.containments[id], let i = c.towers.first ?? c.walls.first else { continue }
            add("wall", id, world.field.center(i), world.surfaceZ(ordinal: world.field.plot[i])) }
        // A lane can contain many consecutive sealed cells. Visit each connected closure once.
        var patches = world.field.closures.footprints
        while let start = patches.popLast() {
            var region = start, count = 0
            repeat {
                count = patches.count
                patches.removeAll { r in
                    guard r.intersects(region.insetBy(dx: -0.01, dy: -0.01)) else { return false }
                    region = region.union(r); return true }
            } while count > patches.count
            add("closure", "\(patches.count)", start.cityCenter, 0) }
        return result }
    static func tour(directory: URL, limit: Int = .max, frames: Int = 20) throws -> [String: Any] {
        let old = CityPalette.pinnedDayFraction
        CityPalette.pinnedDayFraction = 0.55
        defer { CityPalette.pinnedDayFraction = old }
        let audit = TourCheck.Audit()
        let (s, scape, paths, director) = try incident(touring: true, audit: audit), palette = CityPalette.frame(date: date, demo: false)
        let renderer = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: false, densityStages: director.effectiveStages(at: date))
        let surface = CityRenderHarness.Surface(renderer, snapshot: s, size: size, scale: displayScale)
        var camera = CityRenderHarness.fittedCamera(scape, paths, in: size), index = 0, now = date, plate: CityBaseFrame?
        var times: [Double] = [], ticks: [Double] = [], rows: [[String: Any]] = [], pans = 0
        func state() -> CityFrameState { director.frame(scape: scape, staticPaths: paths, date: now, band: ZoomBand(scale: camera.scale), reduceMotion: false, sample: palette.sample) }
        let initial = state()
        let route = stops(initial, scape, paths)
        if !scape.plots.contains(where: { $0.node.name == "n25" && initial.directives.world.craters[$0.id] != nil }) { audit.fail(.craterRazes, "n25 missing") }
        if initial.directives.world.wrecks.isEmpty { throw ArgumentError("tour: panic crash was not accepted") }
        func move(_ target: CityCamera) {
            camera.zoom(by: target.scale / camera.scale, anchor: .init(x: size.width / 2, y: size.height / 2))
            repeat {
                let x = target.translation.width - camera.translation.width, y = target.translation.height - camera.translation.height
                let length = hypot(x, y)
                if length <= 14 { camera = target }
                else { camera.translation.width += x * 14 / length; camera.translation.height += y * 14 / length; pans += 1 }
                let request = surface.request(at: camera, palette: palette, storm: false, roads: director.roadCondition(scape: scape, staticPaths: paths))
                if CityBaseLayerPolicy.needsRequest(displayed: plate?.key, desired: request.key, visible: CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: size), scale: camera.scale) {
                    plate = autoreleasepool { CityGroundPlate.render(request) } }
            } while camera != target
        }
        outer: for stop in route {
            for scale in scales {
                if index >= limit { break outer }
                var target = camera; target.scale = scale
                CityRenderHarness.center(&target, on: stop.focus, in: size)
                move(target)
                var image: CGImage?, phases: [CityFrameProfiler.Phase: Double] = [:]
                let band = ZoomBand(scale: scale)
                for i in -5..<frames {
                    now += 1.0 / 60
                    _ = CityFrameProfiler.drain()
                    let sample = captureTime { state() }
                    func draw(_ sink: CitySceneHitSink?) -> CGImage? {
                        CityRenderHarness.composite(renderer, date: now, frame: sample.value, sample: palette.sample,
                            camera: camera, band: band, plate: plate, size: size, scale: displayScale, hitSink: sink) }
                    audit.motion(sample.value, camera)
                    if i == -1 { _ = audit.inspect(sample.value, scape, paths, camera, size, draw); continue }
                    let result = captureTime { autoreleasepool { draw(nil) } }
                    if i >= 0 { times.append(sample.ms + result.ms); ticks.append(CityFrameProfiler.take(.world)); image = result.value
                        phases[.sim, default: 0] += sample.ms
                        phases.merge(CityFrameProfiler.drain(), uniquingKeysWith: +) } }
                let name = String(format: "tour-%02d-", index) + "\(stop.kind)-\(stop.id)"
                try CityRenderHarness.save(image, to: directory.appendingPathComponent(name + ".png"))
                let cost = p95(times.suffix(frames).sorted()), world = p95(ticks.suffix(frames).sorted())
                phases[.world] = ticks.suffix(frames).reduce(0, +)
                rows.append(["name": name, "scale": scale, "p95": cost, "worldP95Ms": world,
                             "phasesPerFrameMs": phaseDictionary(phases, wall: times.suffix(frames).reduce(0, +), frames: frames)])
                if CityFrameProfiler.isEnabled, cost >= (band == .street ? 8 : 12) || world > 0.6 { audit.fail(.perf, name) }
                index += 1 } }
        return ["scenario": "tour", "frames": stats(times), "worldP95Ms": p95(ticks.sorted()), "stops": rows, "panFrames": pans,
                "violations": audit.violations.sorted(), "checks": TourCheck.allCases.map(\.rawValue), "worldGrid": gridSize(initial)] }
    private static func run(_ scenario: Scenario, frames: Int, warmup: Int, directory: URL) throws -> [String: Any] {
        let previousPin = CityPalette.pinnedDayFraction
        CityPalette.pinnedDayFraction = scenario.dayFraction
        defer { CityPalette.pinnedDayFraction = previousPin }
        let paletteFrame = CityPalette.frame(date: date, demo: false)
        let sample = paletteFrame.sample

        let incidentScene = scenario.name == "street-incident"
        let (snapshot, scape, staticPaths, director) = try incidentScene ? incident(touring: false) : scene(for: scenario.map)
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
        let band = ZoomBand(scale: camera.scale)
        let stages = director.effectiveStages(at: date)
        let renderer = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: false,
                                    densityStages: stages, isInteracting: scenario.interacting)
        let surface = CityRenderHarness.Surface(renderer, snapshot: snapshot, size: size, scale: displayScale)
        let roads = director.roadCondition(scape: scape, staticPaths: staticPaths)
        func request(_ camera: CityCamera) -> CityGroundPlateRequest {
            surface.request(at: camera, palette: paletteFrame, storm: scenario.weather == .storm, roads: roads) }
        func renderPlate(_ request: CityGroundPlateRequest) -> (value: CityBaseFrame?, ms: Double) {
            captureTime { CityGroundPlate.render(request) } }
        // Live-app frame: backdrop, plate blit and overlay canvases composited
        // by one ImageRenderer pass. Returns wall milliseconds and the image.
        var grid = ""
        func frame(at frameDate: Date, camera: CityCamera, plate: CityBaseFrame?) -> (ms: Double, image: CGImage?) {
            let started = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            let simStart = CityFrameProfiler.start()
            let sky = director.worldSky(scape: scape, date: frameDate, mood: moodOverride, sample: sample,
                                        showcase: scenario.fantasy, reduceMotion: false)
            let state = director.frame(scape: scape, staticPaths: staticPaths, date: frameDate, band: band,
                                       reduceMotion: false,
                                       moodOverride: moodOverride, sample: sample, fantasyShowcase: scenario.fantasy, sky: sky)
            CityFrameProfiler.stop(.sim, simStart)
            let image = autoreleasepool { CityRenderHarness.composite(renderer, date: frameDate, frame: state, sample: sample,
                camera: camera, band: band, plate: plate, size: size, scale: displayScale) }
            let ms = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - started) / 1_000_000
            if grid.isEmpty { grid = gridSize(state) }
            return (ms, image) }
        _ = CityFrameProfiler.drain()
        var (plate, plateColdMs) = renderPlate(request(camera))
        let cold = frame(at: date, camera: camera, plate: plate)
        let coldPhases = CityFrameProfiler.drain()
        try CityRenderHarness.save(cold.image, to: directory.appendingPathComponent("\(scenario.name).png"))

        var displayedKey = plate?.key
        var plateMs: [Double] = [], frameMs: [Double] = [], worldMs: [Double] = []
        frameMs.reserveCapacity(frames)
        worldMs.reserveCapacity(frames)
        var lastImage: CGImage?
        var panned = camera
        var missesAtStart = CityRenderer.voxelCacheMisses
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
                let desired = request(panned)
                let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: panned, viewport: size)
                if CityBaseLayerPolicy.needsRequest(displayed: displayedKey, desired: desired.key, visible: visible, scale: panned.scale) {
                    let rendered = renderPlate(desired)
                    plate = rendered.value
                    displayedKey = plate?.key
                    if measuring { plateMs.append(rendered.ms) } }
            }
            let result = frame(at: date.addingTimeInterval(Double(index) / 60), camera: panned, plate: plate)
            if measuring {
                frameMs.append(result.ms)
                worldMs.append(CityFrameProfiler.take(.world))
                lastImage = result.image } }
        var steadyPhases = CityFrameProfiler.drain()
        steadyPhases[.world] = worldMs.reduce(0, +)
        let steadyMisses = CityRenderer.voxelCacheMisses.mapValues(Double.init).merging(
            missesAtStart.mapValues { -Double($0) }, uniquingKeysWith: +
        ).mapValues { $0 / Double(frames) }
        try CityRenderHarness.save(lastImage, to: directory.appendingPathComponent("\(scenario.name)-last.png"))

        return [
            "scenario": scenario.name,
            "cameraScale": Double(camera.scale),
            "band": "\(band)",
            "coldFrameMs": cold.ms,
            "coldPlateMs": plateColdMs,
            "frames": stats(frameMs),
            "framesMs": frameMs,
            "phasesPerFrameMs": phaseDictionary(steadyPhases, wall: frameMs.reduce(0, +), frames: frames),
            "coldPhasesMs": phaseDictionary(coldPhases, wall: cold.ms, frames: 1),
            "worldGrid": grid,
            "worldP95Ms": p95(worldMs.sorted()),
            "cacheMissesPerFrame": steadyMisses,
            "panPlateRenders": plateMs.count,
            "panPlateMs": stats(plateMs),
        ] }
    /// `CityWorldSimulation.frame` alone, 120 consecutive 60 Hz ticks per map.
    private static func simTick(ticks: Int) -> [String: Any] {
        var report: [String: Any] = ["scenario": "sim-tick"]
        for map in [Map.colby, .demo] {
            let (_, scape, staticPaths, director) = scene(for: map)
            let sample = CityPalette.frame(date: date, demo: false).sample
            func tick(_ offset: Double) -> CityFrameState {
                director.frame(scape: scape, staticPaths: staticPaths, date: date.addingTimeInterval(offset),
                    band: .province, reduceMotion: false, sample: sample) }
            var samples: [Double] = [], worldMs: [Double] = []
            samples.reserveCapacity(ticks)
            worldMs.reserveCapacity(ticks)
            var cold = 0.0, grid = ""
            _ = CityFrameProfiler.drain()
            for i in 0...ticks {
                let (frame, ms) = captureTime { tick(Double(i) / 60) }
                let world = CityFrameProfiler.take(.world)
                if i == 0 { (cold, grid) = (ms, gridSize(frame)) }
                else { samples.append(ms); worldMs.append(world) } }
            let resume = captureTime { _ = tick(1_800) }.ms
            report[map == .colby ? "colby" : "demo"] = [
                "coldTickMs": cold, "ticks": stats(samples), "resumeTickMs": resume,
                "worldGrid": grid, "worldP95Ms": p95(worldMs.sorted()),
            ] }
        return report } }
@MainActor enum CityFrameProfiler {
    enum Phase: Int, CaseIterable {
        case sim, backdrop, overlay, lights, staticWorld, depthSort, depthDraw, groundShadows, skyFX, labels
        case voxelBuild, voxelShade, traffic, population, world, worldSnapshot, worldInputs

        var label: String {
            switch self {
            case .sim: "sim.frame"
            case .traffic: "sim.traffic"
            case .population: "sim.population"
            case .world: "sim.world"
            case .worldSnapshot: "sim.world.snapshot"
            case .worldInputs: "sim.world.inputs"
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
            case .voxelShade: "voxel.shade (miss)" } }
    }
    static var isEnabled = false
    private static var nanos = [UInt64](repeating: 0, count: Phase.allCases.count)

    @inline(__always) static func start() -> UInt64 { isEnabled ? clock_gettime_nsec_np(CLOCK_UPTIME_RAW) : 0 }
    @inline(__always) static func stop(_ phase: Phase, _ start: UInt64) {
        guard isEnabled else { return }
        nanos[phase.rawValue] &+= clock_gettime_nsec_np(CLOCK_UPTIME_RAW) &- start }
    @inline(__always) fileprivate static func take(_ phase: Phase) -> Double {
        let i = phase.rawValue, elapsed = nanos[i]
        nanos[i] = 0
        return Double(elapsed) / 1_000_000 }
    /// Milliseconds accumulated per phase since the last drain; resets them.
    static func drain() -> [Phase: Double] {
        var result: [Phase: Double] = [:]
        for phase in Phase.allCases { result[phase] = take(phase) }
        return result } }
