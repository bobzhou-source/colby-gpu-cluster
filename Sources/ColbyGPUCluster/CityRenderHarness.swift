import AppKit
import AVFoundation
import SwiftUI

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
            case .storm, .lightning: .storm
            }
        }

        var lightningFlash: Double? {
            switch self {
            case .auto: nil
            case .lightning: 1
            default: 0
            }
        }
    }

    private struct ArgumentError: LocalizedError {
        let message: String
        var errorDescription: String? { message }

        init(_ message: String) { self.message = message }
    }

    private struct Options {
        let flags: Set<String>
        let values: [String: String]
        let outputPath: String
        let dayFraction, duration, preRoll, speed: Double
        let endFraction: Double?
        let zoom, renderScale: CGFloat
        let cameraScale: CGFloat?
        let size: CGSize
        let cameraCenter, hover: CGPoint?
        let fps: Int32
        let date: Date
        let weather: Weather
        let nightWeather: Weather?
        let theme: AppTheme
        let fantasy: CityFantasyShowcase?
        let hoverFantasy: CityFantasyKind?
        let jobElapsedSeconds: Int?
        let benchFrames: Int
        var scenario: String { values["--city-scenario"] ?? "default" }
        var arrivals: String? { values["--city-arrivals"] }
        @MainActor var identity: ClusterIdentity {
            ClusterIdentity(clusterUsername: values["--city-identity"] ?? "", localUsername: "")
        }
        init(_ args: [String], command: String) throws {
            let switches = Set(["titan", "camp", "port", "kaiju", "ufo", "balloon", "fantasy"]
                .map { "--city-focus-" + $0 } + ["--city-healthy"])
            var params = [String: String]()
            var iterator = args.makeIterator()
            while let key = iterator.next() {
                guard key.hasPrefix("--"), !switches.contains(key) else { continue }
                guard let value = iterator.next(), !value.hasPrefix("--") else {
                    throw ArgumentError("\(key) requires a value")
                }
                params[key] = value
            }
            flags = switches.intersection(args)
            values = params
            func parse<T>(_ key: String, _ convert: (String) -> T?) throws -> T? {
                guard let value = params[key] else { return nil }
                guard let result = convert(value) else { throw ArgumentError("Invalid \(key): \(value)") }
                return result
            }
            func number(_ key: String, positive: Bool = false) throws -> Double? {
                try parse(key) { Double($0).flatMap { $0.isFinite && (!positive || $0 > 0) ? $0 : nil } }
            }
            func count(_ key: String) throws -> Int? {
                try parse(key) { Int($0).flatMap { $0 >= 0 ? $0 : nil } }
            }
            func coordinates(_ string: String, separator: Character = ",") -> [Double] {
                string.split(separator: separator, omittingEmptySubsequences: false)
                    .map { Double($0.trimmingCharacters(in: .whitespaces)) ?? .nan }
            }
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
            date = Date(timeIntervalSince1970: try number("--city-date") ?? 1_788_998_400)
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
                return IsoProjection.project(p[0], p[1], p.count == 3 ? p[2] : 0)
            }
            hover = try parse("--city-hover") { value -> CGPoint? in
                let p = coordinates(value)
                return p.count == 2 && p.allSatisfy(\.isFinite) ? CGPoint(x: p[0], y: p[1]) : nil
            }
            weather = try parse("--city-weather", Weather.init(rawValue:)) ?? .auto
            nightWeather = try parse("--city-night-weather", Weather.init(rawValue:))
            theme = try parse("--theme", AppTheme.init(rawValue:)) ?? .graphite
            fantasy = try parse("--city-fantasy", CityFantasyShowcase.init(rawValue:))
            hoverFantasy = try parse("--city-hover-fantasy", CityFantasyKind.init(rawValue:))
            jobElapsedSeconds = try count("--city-job-elapsed-seconds")
            benchFrames = try count("--bench-frames") ?? 0
        }
    }

    static func runIfRequested(_ args: [String] = CommandLine.arguments) -> Int32? {
        guard let command = ["--record-video", "--render-city"].first(where: args.contains) else { return nil }
        do {
            let options = try Options(args, command: command)
            try render(options: options, video: command == "--record-video")
            print("\(command.dropFirst(2)): wrote \(options.outputPath)")
            return 0
        } catch {
            FileHandle.standardError.write(Data("\(command): \(error.localizedDescription)\n".utf8))
            return 1
        }
    }
    @discardableResult static func auditPlacement(scape: CityScape, staticPaths: CitySceneStaticPaths,
        vehicles: CityVehicleFrame? = nil, fantasy: CityFantasyLayout? = nil, carcosa: CityFantasyFrame.YellowKing? = nil,
        ruinTiers: [String: RuinTier]? = nil) -> Int {
        let occupancy = staticPaths.occupancy, plan = staticPaths.placement
        var errors = 0
        func violation(_ message: String) {
            errors += 1
            print("placement-audit VIOLATION: \(message)")
        }
        func check(_ rect: CGRect, _ tag: CityOccupancy.Tag, _ limits: [CityOccupancy.Tag: CGFloat]) {
            for item in occupancy.footprints {
                guard let clearance = limits[item.tag], tag != item.tag || item.rect != rect else { continue }
                let dx = max(item.rect.minX - rect.maxX, 0, rect.minX - item.rect.maxX)
                let dy = max(item.rect.minY - rect.maxY, 0, rect.minY - item.rect.maxY)
                if hypot(dx, dy) < clearance - 0.001 || (clearance == 0 && rect.intersects(item.rect)) {
                    violation("\(tag) at \(rect) vs \(item.tag) at \(item.rect)")
                }
            }
            for shape in occupancy.polygons {
                guard let gap = limits[shape.tag] else { continue }
                if shape.intersects(rect: rect.insetBy(dx: 0.001 - gap, dy: 0.001 - gap)) {
                    violation("\(tag) at \(rect) vs \(shape.tag)")
                }
            }
        }
        func surface(_ rect: CGRect, _ z: CGFloat) {
            if CityPlacementResolver.surfaceZ(of: rect, scape: scape, occupancy: occupancy) != z {
                violation("Wrong elevation \(z) at \(rect)")
            }
        }
        for prop in plan.props {
            check(prop.rotatedFootprintRect, .prop, CityOccupancy.propBlockers)
            surface(prop.rotatedFootprintRect, prop.z)
        }
        let control = scape.trafficControl
        let signals = control.controls.filter { $0.kind == .signal }.flatMap(\.approaches)
        if plan.trafficSignals.map(\.approach).sorted() != signals.sorted() ||
            plan.stopSigns.count != control.stopApproachCount { violation("Missing traffic poles") }
        for rect in plan.trafficSignals.map(\.footprint) + plan.stopSigns.map(\.footprint) {
            check(rect, .lamp, CityPlacementResolver.trafficPostBlockers)
            surface(rect, 0)
        }
        let slabs = occupancy.footprints.filter { $0.tag == .plot }
        func street(_ rect: CGRect, _ z: CGFloat, parked: Bool) {
            if parked { check(rect, .parkedCar, CityOccupancy.parkedCarBlockers) }
            if z != 0 || slabs.contains(where: { $0.rect.intersects(rect) }) { violation("Off street: \(rect)") }
        }
        for spot in plan.fleetSpots.values { street(spot.footprint, spot.surfaceZ, parked: true) }
        for spot in plan.commuteSpots.values.joined() { street(spot.footprint, spot.surfaceZ, parked: true) }
        if let vehicles {
            for car in vehicles.commuteByPlotID.values.joined() {
                street(car.groundFootprint, car.surfaceZ - CityBridge.shared.surfaceZ(at: car.worldPosition), parked: false)
            }
            for unit in vehicles.ambient where unit.response != nil {
                let body = unit.groundFootprint
                street(body, unit.surfaceZ, parked: false)
                func checkOverlap(_ other: CityVehicle) {
                    if other.id != unit.id && body.intersects(other.groundFootprint) { violation("Response vehicle \(unit.id) overlaps \(other.id)") }
                }
                vehicles.ambient.forEach(checkOverlap)
                vehicles.queue.forEach(checkOverlap)
                vehicles.commuteByPlotID.values.joined().forEach(checkOverlap)
            }
        }
        let gaps = Dictionary(uniqueKeysWithValues: CityWorldDirector.meadowActivityBlockers.map {
            ($0, CityFantasySites.siteGap)
        })
        for site in plan.fantasy.footprints { check(site.rect, .activity, gaps) }
        fantasy?.eldritchViolations(bounds: staticPaths.groundWorldBounds).forEach(violation)
        if let king = carcosa {
            if let plot = scape.plots.first(where: { $0.id == king.plotID }),
               (ruinTiers?[plot.id] ?? RuinTier.tier(for: plot))?.dark == true,
               CityCarcosaCourt(plot: plot, world: staticPaths.worldLayout, occupancy: occupancy) == king.court {
                for beat in 0..<4 {
                    let stage = CityVoxelEldritch.theaterModel(beat).worldBox(at: king.court.center, z: king.floor)
                    let body = CityVoxelEldritch.yellowKingModel(beat).worldBox(at: king.court.throne, z: king.z)
                    if stage.minZ != king.floor || !king.footprint.cityInset(-0.001).contains(stage.footprint)
                        || !king.footprint.contains(body.footprint) || body.minZ <= king.court.paving {
                        violation("Carcosa pose \(beat) leaves its grounded courtyard on \(plot.id)")
                    }
                }
            } else { violation("Carcosa has no dry drained courtyard on \(king.plotID)") }
        }
        errors += CityVoxelCivic.auditPlacement(scape: scape) + CityVoxelTerrain.auditHills(staticPaths: staticPaths)
        errors += CanyonTerrain.auditPlacement(plots: scape.plots, terrain: staticPaths.canyon)
        print("placement-audit: \(plan.props.count) props, total violations=\(errors)")
        return errors
    }
    private static func shamblerFocus(_ agents: [CityAgentFrame]) -> CGPoint? {
        agents.first { $0.state == .shambleZombie || $0.state == .mutateBurst }
            .map { IsoProjection.project($0.x, $0.y, $0.z + 0.5) }
    }

    private static func fantasyFocus(_ fantasy: CityFantasyFrame, kaiju: CityWorldDirector.KaijuPose,
                                     agents: [CityAgentFrame], showcase: CityFantasyShowcase?) -> CGPoint? {
        switch showcase {
        case .alien:
            return fantasy.alien.map { IsoProjection.project($0.landing.center.x, $0.landing.center.y, 3) }
        case .meteor: return fantasy.meteor.map { IsoProjection.project($0.site.x, $0.site.y, 3) }
        case .zombies: return shamblerFocus(agents)
        case .kaijuBeam: return kaiju.strikeFocus
        case .golemWard: return IsoProjection.project(fantasy.golem.center.x, fantasy.golem.center.y, 4)
        case .dragon: return fantasy.dragon.map { IsoProjection.project($0.x, $0.y, $0.z * 0.7) }
        case .cthulhu: return fantasy.cthulhu.map { IsoProjection.project($0.site.x, $0.site.y, 10) }
        case .yellowKing: return fantasy.yellowKing.map { IsoProjection.project($0.x, $0.y, $0.z + CityVoxelEldritch.yellowKingHeight / 2) }
        case .eldritch: let points = [
                fantasy.cthulhu.map { IsoProjection.project($0.site.x, $0.site.y, 5) },
                fantasy.yellowKing.map { IsoProjection.project($0.x, $0.y, $0.z) },
                IsoProjection.project(kaiju.x, kaiju.y, 10),
                IsoProjection.project(fantasy.golem.center.x, fantasy.golem.center.y, 3),
            ].compactMap { $0 }
            let xs = points.map(\.x), ys = points.map(\.y)
            return CGPoint(x: (xs.min()! + xs.max()!) / 2, y: (ys.min()! + ys.max()!) / 2)
        case nil:
            if let king = fantasy.yellowKing { return IsoProjection.project(king.x, king.y, king.z + CityVoxelEldritch.yellowKingHeight / 2) }
            if let beast = fantasy.cthulhu { return IsoProjection.project(beast.site.x, beast.site.y, 10) }
            if let meteor = fantasy.meteor { return IsoProjection.project(meteor.site.x, meteor.site.y, 4) }
            return nil
        }
    }

    /// Projected point over a mythic entity for `--city-hover-fantasy`.
    private static func fantasyHoverPoint(_ fantasy: CityFantasyFrame, agents: [CityAgentFrame], kind: CityFantasyKind) -> CGPoint? {
        switch kind {
        case .cthulhu:
            return fantasy.cthulhu.map {
                IsoProjection.project($0.site.x, $0.site.y, CityVoxelEldritch.abyssBaseZ
                    + ($0.stage == .risen ? CityVoxelEldritch.cthulhuHeight * 0.5 : 0.8))
            }
        case .yellowKing:
            return fantasy.yellowKing.map { IsoProjection.project($0.x, $0.y, $0.z + CityVoxelEldritch.yellowKingHeight * 0.5) }
        case .meteor: return fantasy.meteor.map { IsoProjection.project($0.site.x, $0.site.y, 0.3) }
        case .dragon: return fantasy.dragon.map { IsoProjection.project($0.x, $0.y, $0.z) }
        case .alien: return fantasy.alien?.scouts.first.map { IsoProjection.project($0.x, $0.y, $0.z + 0.3) }
        case .zombie: return shamblerFocus(agents)
        case .fairyRing: return fantasy.fairy.map { IsoProjection.project($0.center.x, $0.center.y, 0.15) }
        }
    }
    // Captured scheduler data round-trips through the same model as live snapshots.
    private static func fixture(_ name: String, _ date: Date) -> ClusterSnapshot {
        let bundle = Bundle.main.url(forResource: "ColbyGPUCluster_ColbyGPUCluster", withExtension: "bundle")
            .flatMap(Bundle.init(url:)) ?? Bundle.module
        guard let url = bundle.url(forResource: name, withExtension: "json", subdirectory: "Scenarios"),
              let data = try? Data(contentsOf: url),
              var snapshot = try? JSONDecoder().decode(ClusterSnapshot.self, from: data) else {
            preconditionFailure("Missing or invalid bundled scenario: \(name)")
        }
        let shift = date.timeIntervalSince(snapshot.generatedAt)
        snapshot.generatedAt = date
        snapshot.telemetry?.sampledAt?.addTimeInterval(shift)
        return snapshot
    }
    static func demoSnapshot(date: Date = .now) -> ClusterSnapshot { fixture("demo", date) }
    static func civicSnapshot(date: Date = .now) -> ClusterSnapshot { fixture("civic", date) }
    static func colbySnapshot(date: Date = .now) -> ClusterSnapshot { fixture("colby", date) }
    static func healthySnapshot(_ snapshot: ClusterSnapshot) -> ClusterSnapshot {
        func heal(_ node: ClusterNode) -> ClusterNode {
            let count = node.gpuCount
            let used = count >= 4 ? node.allocatedGPUCount / 2 : node.allocatedGPUCount
            let gres = node.gres.map {
                GPUResource(gpuType: $0.gpuType, profile: $0.profile, vramGB: $0.vramGB, count: $0.count,
                            used: count >= 4 ? used : $0.used)
            }
            let jobs = count >= 4 ? Array(node.jobs.prefix(used)) : node.jobs
            var status = node.status
            if count > 0 {
                status = used == 0 ? .idle : used == count ? .busy : .partial
            } else if status == .drain || status == .unknown { status = .idle }
            let (state, label) = switch status {
            case .idle: ("IDLE", "Idle")
            case .busy: ("ALLOCATED", "Allocated")
            default: ("MIXED", "Mixed")
            }
            var healed = ClusterNode(name: node.name, gres: gres, state: state, status: status, stateLabel: label,
                                     jobs: jobs, cpu: node.cpu, memoryMB: node.memoryMB)
            healed.kind = node.kind
            healed.partitions = node.partitions
            return healed
        }
        var snapshot = snapshot
        snapshot.nodes = snapshot.nodes.map(heal)
        snapshot.cpuNodes = snapshot.cpuNodes.map(heal)
        snapshot.pending = []
        // Cool every GPU below the hot threshold: a healthy city stirs nothing.
        if var telemetry = snapshot.telemetry {
            for (name, var node) in telemetry.nodes {
                for index in node.devices.indices {
                    node.devices[index].temperatureCelsius = node.devices[index].temperatureCelsius
                        .map { min($0, ClusterMood.hotTemperatureCelsius - 12) }
                    node.devices[index].utilizationPercent = node.devices[index].utilizationPercent.map { min($0, 70) }
                }
                telemetry.nodes[name] = node
            }
            snapshot.telemetry = telemetry
        }
        return snapshot
    }

    /// `--city-drain <node>`: that node drains with its work evicted.
    static func drainedSnapshot(_ snapshot: ClusterSnapshot, node name: String) throws -> ClusterSnapshot {
        func drain(_ node: ClusterNode) -> ClusterNode {
            guard node.name == name else { return node }
            let gres = node.gres.map {
                GPUResource(gpuType: $0.gpuType, profile: $0.profile, vramGB: $0.vramGB, count: $0.count, used: 0)
            }
            var drained = ClusterNode(name: node.name, gres: gres, state: "DRAIN", status: .drain, stateLabel: "Draining",
                                      jobs: [], cpu: node.cpu.map { SchedulerAllocation(total: $0.total, allocated: 0) },
                                      memoryMB: node.memoryMB)
            drained.kind = node.kind
            drained.partitions = node.partitions
            return drained
        }
        guard (snapshot.nodes + snapshot.cpuNodes).contains(where: { $0.name == name }) else {
            throw ArgumentError("No node \(name) to drain")
        }
        var snapshot = snapshot
        snapshot.nodes = snapshot.nodes.map(drain)
        snapshot.cpuNodes = snapshot.cpuNodes.map(drain)
        return snapshot
    }

    private static func render(options: Options, video: Bool) throws {
        let previousPin = CityPalette.pinnedDayFraction
        CityPalette.pinnedDayFraction = options.dayFraction
        defer { CityPalette.pinnedDayFraction = previousPin }
        let paletteFrame = CityPalette.frame(date: options.date, demo: false)
        let sample = paletteFrame.sample

        var snapshot: ClusterSnapshot, prior: ClusterSnapshot?
        let scenario = options.scenario, finish = ["handoff", "outbreak", "meteor"].contains(scenario)
        switch scenario {
        case "lease", "backlog", "thermal", "stalled", "leisure", "avenue", "stage", "rebirth", "restoration", "handoff", "outbreak", "meteor", "shroud":
            snapshot = try replay(scenario, at: options.date, prior: &prior)
        case "civic": snapshot = civicSnapshot(date: options.date)
        case "colby", "canyon": snapshot = colbySnapshot(date: options.date)
        case "vacant": snapshot = vacantSnapshot(date: options.date)
        case "shift": snapshot = shiftSnapshot(date: options.date)
        case "decay": snapshot = decaySnapshot(date: options.date, used: 1, count: 8)
        case "incidents": snapshot = try incidentSnapshot(date: options.date)
        default: snapshot = demoSnapshot(date: options.date)
            switch options.scenario {
            case "idle", "full": let idle = options.scenario == "idle"
                for i in snapshot.nodes.indices where idle || snapshot.nodes[i].status != .drain {
                    snapshot.nodes[i].gres = snapshot.nodes[i].gres.map {
                        GPUResource(gpuType: $0.gpuType, profile: $0.profile, vramGB: $0.vramGB, count: $0.count, used: idle ? 0 : $0.count)
                    }
                    if idle { snapshot.nodes[i].jobs = [] }
                }
                if idle { snapshot.pending = [] }
            default:
                if let node = comparisonNode(options.scenario) {
                    snapshot.nodes[0] = node
                    snapshot.pending = []
                }
            }
        }
        if options.flags.contains("--city-healthy") { snapshot = healthySnapshot(snapshot) }
        if let node = options.values["--city-drain"] ?? (options.fantasy == .zombies ? snapshot.nodes.first?.name : nil) {
            snapshot = try drainedSnapshot(snapshot, node: node)
        }
        if let seconds = options.jobElapsedSeconds { snapshot = withRunningElapsed(snapshot, seconds: seconds) }
        var scape = CityScape.build(snapshot: snapshot)
        let staticPaths = CitySceneStaticPaths(scape: scape)

        let accelerated = options.scenario == "decay" || options.scenario == "canyon"
        let director = CityWorldSimulation(durations: accelerated
            ? .init(weathered: 1, overgrown: 2, derelict: 3, reclaimed: 4)
            : finish && scenario != "handoff" ? .init(weathered: 4, overgrown: 9, derelict: 14, reclaimed: 20) : .standard)
        let leadTime = options.preRoll > 0 ? options.preRoll : (options.arrivals == nil ? 10 : 3.5)
        let observedAt = options.date.addingTimeInterval(scenario == "shroud" ? -190 : -leadTime)
        // The first poll precedes the capture. Future-dated samples are
        // correctly rejected by the live lifecycle ledger, even in a replay.
        snapshot.generatedAt = observedAt
        snapshot.telemetry?.sampledAt = observedAt
        func observe(_ input: ClusterSnapshot, in world: CityScape, settled: Bool) {
            director.reconcile(scape: world, date: input.generatedAt, reduceMotion: settled, identity: options.identity,
                observation: .init(snapshot: input, telemetry: input.telemetry ?? .empty))
        }
        if var prior {
            prior.generatedAt = observedAt.addingTimeInterval(-12)
            prior.telemetry?.sampledAt = prior.generatedAt
            let before = scape.updatingActivity(from: prior)
            observe(prior, in: before, settled: true)
            _ = director.frame(scape: before, staticPaths: staticPaths, date: prior.generatedAt, band: .city, reduceMotion: true)
        }
        if scenario == "shift" || scenario == "stalled" {
            for delay in [32.0, 16.0] {
                let instant = observedAt.addingTimeInterval(-delay)
                var poll = scenario == "shift" ? shiftSnapshot(date: instant) : snapshot
                poll.generatedAt = instant
                poll.telemetry?.sampledAt = instant
                observe(poll, in: scape, settled: true)
            }
        } else if accelerated {
            for seconds in (1...4).reversed() {
                let instant = observedAt.addingTimeInterval(-Double(seconds))
                let prior = options.scenario == "decay" ? decaySnapshot(date: instant, used: seconds + 1, count: 8)
                    : colbySnapshot(date: instant)
                observe(prior, in: CityScape.build(snapshot: prior), settled: true)
            }
        }
        if let name = options.arrivals {
            var before = snapshot
            before.generatedAt = observedAt.addingTimeInterval(-6.5)
            before.telemetry?.sampledAt = before.generatedAt
            guard let index = before.nodes.firstIndex(where: { $0.name == name && !$0.jobs.isEmpty }) else {
                throw ArgumentError("No jobs to replay on \(name)")
            }
            before.nodes[index].jobs = []
            observe(before, in: CityScape.build(snapshot: before), settled: false)
        }
        observe(snapshot, in: scape, settled: false)
        let initialWeather = sample.night >= 0.3 ? options.nightWeather ?? options.weather : options.weather
        let moodOverride = initialWeather.tier.map { director.mood.withWeatherTier($0) }
        if options.fantasy == .eldritch { director.triggerUFOInvestigate(at: options.date.addingTimeInterval(-6)) }
        var nextPoll = 1.0
        func advance(_ date: Date) {
            let elapsed = date.timeIntervalSince(observedAt)
            guard finish, elapsed >= nextPoll else { return }
            nextPoll = floor(elapsed) + 1
            if elapsed >= CityWorldDirector.handoffDelay, let prior, promoteHandoff(&snapshot, prior: prior) {
                scape = scape.updatingActivity(from: snapshot)
            }
            snapshot.generatedAt = date
            snapshot.telemetry?.sampledAt = date
            observe(snapshot, in: scape, settled: false)
        }
        func tick(_ time: Date, _ band: ZoomBand) -> CityFrameState {
            advance(time)
            return director.frame(scape: scape, staticPaths: staticPaths, date: time, band: band,
                reduceMotion: false, moodOverride: moodOverride, sample: sample, fantasyShowcase: options.fantasy)
        }
        if options.preRoll > 0 || options.arrivals != nil {
            for i in 0..<Int(ceil(leadTime * 12)) { _ = tick(observedAt.addingTimeInterval(Double(i) / 12), .city) }
        } else if options.fantasy != nil {
            for offset in [-110.0, -75, -40, -20, -8] { _ = tick(options.date.addingTimeInterval(offset), .province) }
        } else if options.scenario == "incidents" {
            for i in -16..<0 { _ = tick(options.date.addingTimeInterval(Double(i) / 8), .city) }
        }
        var camera = CityCamera.fitting(worldScreenBounds: CitySceneView.framedWorldBounds(scape: scape, staticPaths: staticPaths),
            in: options.size, margin: 24, labelInset: 30)
        let viewportCenter = CGPoint(x: options.size.width / 2, y: options.size.height / 2)
        func centerCamera(on projected: CGPoint) {
            camera.translation = CGSize(width: viewportCenter.x - projected.x * camera.scale,
                height: viewportCenter.y - projected.y * camera.scale)
        }
        if let fixedScale = options.cameraScale {
            let fittedCenter = camera.invert(viewportCenter)
            camera.scale = fixedScale.clamped(to: CityCamera.minimumScale...CityCamera.scaleRange.upperBound)
            centerCamera(on: fittedCenter)
        } else if options.zoom != 1 { camera.zoom(by: options.zoom, anchor: viewportCenter) }
        if let focusNode = options.values["--city-focus"] {
            guard let plot = scape.plots.first(where: { $0.id == focusNode || $0.node.name == focusNode }) else {
                throw ArgumentError("No plot matches --city-focus \(focusNode)")
            }
            let deck = plot.isCivic ? tick(options.date, ZoomBand(scale: camera.scale)).sitePoses[plot.id]?.deckZ : nil
            centerCamera(on: IsoProjection.project(plot.footprint.midX, plot.footprint.midY, deck ?? 0))
        }
        if options.flags.contains("--city-focus-port") {
            let pier = CityVoxelWaterfront.pivot
            let berth = CityVehicleSystem.ferryDock.mooring
            centerCamera(on: IsoProjection.project((pier.x + berth.x) / 2, (pier.y + berth.y) / 2))
        }
        if options.flags.contains("--city-focus-camp"), let camp = staticPaths.campgrounds.first {
            centerCamera(on: IsoProjection.project(camp.center.x, camp.center.y, 0))
        }
        if options.flags.contains("--city-focus-titan") {
            let center = tick(options.date, .province).fantasy.golem.center
            let bounds = CityVoxelTitan.resting.projectedBounds(at: IsoProjection.project(center.x, center.y, CityVoxelGolemMeadow.floorZ))
            centerCamera(on: CGPoint(x: bounds.midX, y: bounds.midY))
        }
        let moving = ["--city-focus-balloon", "--city-focus-kaiju", "--city-focus-ufo", "--city-focus-fantasy"]
        if !options.flags.isDisjoint(with: moving) {
            let frame = tick(options.date, .province)
            if options.flags.contains("--city-focus-balloon") {
                let geometry = CityRenderer.balloonAnchor(model: frame.balloon, bounds: staticPaths.groundWorldBounds)
                centerCamera(on: IsoProjection.project(geometry.x, geometry.y, geometry.z))
            }
            if options.flags.contains("--city-focus-kaiju") { centerCamera(on: IsoProjection.project(frame.kaiju.x, frame.kaiju.y, 8)) }
            if options.flags.contains("--city-focus-ufo") {
                let event = frame.ufo
                centerCamera(on: IsoProjection.project(event.x, event.y, event.altitude * 0.45))
            }
            if options.flags.contains("--city-focus-fantasy"), let point = fantasyFocus(frame.fantasy, kaiju: frame.kaiju, agents: frame.agents,
                                                              showcase: options.fantasy) {
                centerCamera(on: point)
            }
        }
        func target(_ query: String, traffic: Bool) throws -> CGPoint {
            let parts = query.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            let kind = String(parts[0]), index = parts.count == 2 ? Int(parts[1]) ?? 0 : 0
            if traffic {
                let points: [CGPoint] = switch kind {
                case "signal": scape.trafficControl.controls.filter { $0.kind == .signal }.map(\.intersection.point)
                case "bridge": [CGPoint(x: CityBridge.deck.midX, y: CityBridge.deck.midY)]
                case "stop": staticPaths.placement.stopSigns.map(\.position)
                default: []
                }
                if points.indices.contains(index) { return IsoProjection.project(points[index].x, points[index].y, 0.6) }
            } else {
                let matches = scape.plots.compactMap { staticPaths.placement.activities[$0.id] }
                    .filter { "\($0.kind)" == kind }
                if matches.indices.contains(index) {
                    let scene = matches[index]
                    return IsoProjection.project(scene.x, scene.y, scene.z + 0.7)
                }
            }
            throw ArgumentError("No matching focus target: \(query)")
        }
        if let query = options.values["--city-focus-activity"] { centerCamera(on: try target(query, traffic: false)) }
        if let query = options.values["--city-focus-traffic"] { centerCamera(on: try target(query, traffic: true)) }
        let band = ZoomBand(scale: camera.scale)
        var stages = director.effectiveStages(at: options.date)
        // State-comparison fixtures hold massing constant: only architectural
        // treatment changes, not job-progress-driven construction density.
        if ["allocated", "free", "drained", "unknown"].contains(options.scenario) {
            stages = Dictionary(uniqueKeysWithValues: scape.plots.map { ($0.id, 10) })
        }
        let scripted = constructionTransitions(options: options, stages: stages, scape: scape)
        func transitions(_ date: Date) -> [String: CityWorldSimulation.DensityTransition] {
            scripted.isEmpty ? director.activeDensityTransitions(at: date) : scripted
        }
        let construction = transitions(options.date)
        // The settled base renders the FROM stage while a transition runs;
        // the overlay owns the rising shells until it expires.
        for (plotID, transition) in construction { stages[plotID] = transition.fromStage }
        var renderer = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: false, densityStages: stages)

        let frame = director.frame(scape: scape, staticPaths: staticPaths, date: options.date,
                                   band: band, reduceMotion: false, construction: construction,
                                   moodOverride: moodOverride, lightningFlashOverride: initialWeather.lightningFlash,
                                   sample: sample, fantasyShowcase: options.fantasy)
        if ProcessInfo.processInfo.environment["CITY_PLACEMENT_AUDIT"] != nil {
            auditPlacement(scape: scape, staticPaths: staticPaths, vehicles: frame.vehicles,
                           fantasy: director.fantasyLayout(scape: scape, staticPaths: staticPaths),
                           carcosa: frame.fantasy.yellowKing, ruinTiers: frame.directives.ruinTiers)
        }
        if let id = options.values["--city-focus-agent"] {
            let parts = id.split(separator: "#", maxSplits: 1)
            let ordinal = parts.count > 1 ? Int(parts[1]) ?? 0 : 1
            let pose = parts.first.map(String.init) ?? id
            let matches = frame.agents.filter {
                $0.opacity > 0.5 && (pose == "hoist" ? $0.scaffoldLift != nil : $0.state.rawValue == pose)
            }
            guard let agent = frame.agents.first(where: { $0.id == id })
                ?? (ordinal > 0 && ordinal <= matches.count ? matches[ordinal - 1] : nil) else {
                let choices = frame.agents.map { "\($0.id):\($0.state.rawValue)" }
                throw ArgumentError("No agent \(id). Available: \(choices.joined(separator: ", "))")
            }
            centerCamera(on: IsoProjection.project(agent.x, agent.y, agent.z + 0.75))
        }
        let track = try options.values["--city-focus-live"].map { try liveFocus($0, frame, scape) }
        if let point = track?(frame) { centerCamera(on: point) }
        if let center = options.cameraCenter { centerCamera(on: center) }
        let cameraSnapshot = camera
        var hoverPoint = options.hover
        if let kind = options.hoverFantasy {
            guard let point = fantasyHoverPoint(frame.fantasy, agents: frame.agents, kind: kind) else {
                throw ArgumentError("No \(kind.rawValue) in this frame to hover over")
            }
            hoverPoint = cameraSnapshot.apply(point)
        }
        let hitSink = hoverPoint == nil ? nil : CitySceneHitSink()
        let queuePlot = options.values["--city-queue-hud"].flatMap { name in scape.plots.first { $0.node.name == name } }
        let surface = Surface(renderer, snapshot: snapshot, size: options.size, scale: options.renderScale)
        var plate: CityBaseFrame?
        func image(_ index: Int, _ count: Int) throws -> CGImage {
            let date = options.date.addingTimeInterval(options.speed * Double(index) / Double(options.fps))
            let old = scape.observationID
            advance(date)
            if scape.observationID != old { renderer = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: false) }
            if scripted.isEmpty && (finish || prior != nil) { renderer.densityStages = director.effectiveStages(at: date) }
            if let end = options.endFraction {
                CityPalette.pinnedDayFraction = options.dayFraction + (end - options.dayFraction) * Double(index) / Double(max(1, count - 1))
            }
            let palette = CityPalette.frame(date: date, demo: false)
            let weather = palette.sample.night >= 0.3 ? options.nightWeather ?? options.weather : options.weather
            let state = index == 0 ? frame : director.frame(scape: scape, staticPaths: staticPaths, date: date,
                band: band, reduceMotion: false, construction: transitions(date),
                moodOverride: weather.tier.map { director.mood.withWeatherTier($0) },
                lightningFlashOverride: weather.lightningFlash, sample: palette.sample, fantasyShowcase: options.fantasy)
            if options.cameraCenter == nil {
                if let point = track?(state) { centerCamera(on: point) }
                else if options.flags.contains("--city-focus-titan"), let foot = state.fantasy.golem.location {
                    centerCamera(on: IsoProjection.project(foot.x, foot.y, 5))
                }
            }
            let request = surface.request(at: camera, palette: palette,
                                          storm: state.mood.tier == .storm, roads: state.roadCondition)
            let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: options.size)
            if plate.map({ CityBaseLayerPolicy.covers($0.key, desired: request.key, visible: visible, scale: camera.scale) }) != true {
                plate = CityGroundPlate.render(request)
            }
            guard let plate, let output = composite(renderer, date: date, frame: state, sample: palette.sample,
                camera: camera, band: band, plate: plate, size: options.size, scale: options.renderScale,
                theme: options.theme, hover: hoverPoint, hitSink: hitSink, queuePlot: queuePlot) else {
                throw ArgumentError("Could not render frame \(index)")
            }
            return output
        }
        if video {
            try record(options, image: image)
            return
        }
        try save(image(0, 1), to: URL(fileURLWithPath: options.outputPath))
        print("render-city: weather=\(options.weather.rawValue) scale=\(cameraSnapshot.scale) band=\(band)")
        if ProcessInfo.processInfo.environment["CITY_CAPTURE_MAP"] != nil {
            for p in scape.plots { print("\(p.id): \(p.footprint.cityCenter) \(frame.activityText(for: p.id))") }
            for car in frame.vehicles.queue { print("\(car.reasonText): \(car.worldPosition)") }
            for car in frame.vehicles.ambient where car.response != nil {
                print("response \(car.id) \(car.reasonText) \(car.incidentPlot ?? "") parked=\(car.parked) \(car.worldPosition)")
            }
            for e in frame.directives.incidents.events { print("incident \(e.kind) \(e.plotID) \(e.phase) age=\(e.elapsed)") }
            print("construction \(frame.construction.keys.sorted()) occupied rooms \(frame.occupiedRooms.count)")
            let f = frame.fantasy
            print("kaiju \(frame.kaiju.x),\(frame.kaiju.y) beam \(f.kaiju.skyBeam) target \(String(describing: f.kaiju.target)) z \(frame.kaiju.targetZ) \(String(describing: frame.kaiju.strike))")
            print("UFO \(frame.ufo.x),\(frame.ufo.y) z=\(frame.ufo.altitude) golem \(f.golem.center)")
            print("rim \(String(describing: f.cthulhu?.site)) king \(String(describing: f.yellowKing)) meteor \(String(describing: f.meteor))")
        }
        if options.benchFrames > 0 {
            benchmarkFrames(options: options, renderer: CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: false,
                                       densityStages: stages, isInteracting: true),
                camera: cameraSnapshot, band: band, paletteFrame: paletteFrame, director: director, construction: construction,
                moodOverride: moodOverride, surface: surface)
        }
    }

    /// Frame actual actors and incident geometry without changing their simulation.
    private static func liveFocus(_ query: String, _ frame: CityFrameState, _ scape: CityScape) throws -> (CityFrameState) -> CGPoint? {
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
                    return CGPoint(x: land.x + (sky.x - land.x) * u, y: land.y + (sky.y - land.y) * u)
                }
            }
        case "fire", "utility", "supply":
            if let car = frame.vehicles.ambient.first(where: { $0.response?.rawValue == shot && match($0.incidentPlot) }) {
                let street = vehicle(car)
                let kind: CityIncidentField.Kind = car.response == .fire ? .activeFire : car.response == .utility ? .quarantineOutbreak : .meteorHandoff
                let scene = frame.directives.incidents.events.first { $0.plotID == car.incidentPlot && $0.kind == kind }
                    .map { IsoProjection.project($0.point.x, $0.point.y, $0.z) }
                    ?? frame.agents.first { $0.plotID == car.incidentPlot && ($0.state == .repair || $0.duty == car.response) }
                    .map { IsoProjection.project($0.x, $0.y, $0.z + 0.7) } ?? street
                return { _ in CGPoint(x: (street.x + scene.x) / 2, y: (street.y + scene.y) / 2) }
            }
        case "commute":
            if let plot = plots.first(where: { frame.vehicles.commuteByPlotID[$0.id]?.contains(where: { !$0.parked }) == true }),
               let car = frame.vehicles.commuteByPlotID[plot.id]?.first(where: { !$0.parked }) {
                return { $0.vehicles.commuteByPlotID[plot.id]?.first { $0.id == car.id }.map(vehicle) }
            }
        case "cafe", "corgi":
            let cafe = shot == "cafe"
            if let a = frame.agents.first(where: { $0.opacity > 0.5 && match($0.plotID)
                && (cafe ? $0.activity == .cafe : $0.archetype == .corgi && $0.activity == .dogWalk) }) {
                let p = IsoProjection.project(a.x, a.y, a.z + 0.7)
                return { _ in p }
            }
        default: break
        }
        throw ArgumentError("No live focus target: \(query)")
    }

    /// Use the same tile, scale and road revision in every capture mode.
    @MainActor struct Surface {
        let renderer: CityRenderer
        let signature: String
        let size: CGSize
        let displayScale: CGFloat
        let bounds: CGRect

        init(_ renderer: CityRenderer, snapshot: ClusterSnapshot, size: CGSize, scale: CGFloat) {
            self.renderer = renderer
            signature = CityScape.geometrySignature(of: snapshot)
            self.size = size
            displayScale = scale
            bounds = CityBaseLayerPolicy.contentBounds(staticPaths: renderer.staticPaths)
        }

        func request(at camera: CityCamera, palette: CityPaletteFrame, storm: Bool,
                     roads: CityRoadCondition?) -> CityGroundPlateRequest {
            let key = CityBaseRenderKey.make(geometrySignature: signature, viewport: size,
                displayScale: displayScale, paletteBucket: palette.key, camera: camera,
                band: ZoomBand(scale: camera.scale), storm: storm, content: bounds, roadConditionID: roads?.id)
            return .init(scape: renderer.scape, staticPaths: renderer.staticPaths, sample: palette.sample,
                         key: key, cameraScale: camera.scale, roadCondition: roads)
        }
    }

    static func save(_ image: CGImage?, to url: URL) throws {
        guard let image, let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw ArgumentError("PNG encoding failed: \(url.lastPathComponent)") }
        try data.write(to: url, options: .atomic)
    }

    static func composite(_ renderer: CityRenderer, date: Date, frame: CityFrameState, sample: CityPalette.Sample,
                          camera: CityCamera, band: ZoomBand, plate: CityBaseFrame?, size: CGSize, scale: CGFloat,
                          theme: AppTheme = .graphite, hover: CGPoint? = nil, hitSink: CitySceneHitSink? = nil,
                          queuePlot: CityPlot? = nil) -> CGImage? {
        let displayCamera = CityRenderer.impactCamera(camera, size: size, band: band, incidents: frame.directives.incidents,
            reduceMotion: renderer.reduceMotion, interacting: renderer.isInteracting)
        let content = ZStack {
            Canvas { context, size in
                let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: size)
                guard !CityBaseLayerPolicy.hidesBackdrop(plate: plate, visible: visible, paths: renderer.staticPaths) else { return }
                let start = CityFrameProfiler.start()
                renderer.drawBackdrop(context: &context, size: size, sample: sample, date: date,
                    tier: frame.mood.tier, wind: frame.mood.wind, cloudTravel: frame.cloudTravel,
                    shootingStars: frame.fantasy.stars, omens: CitySkyOmens(frame: frame.fantasy))
                CityFrameProfiler.stop(.backdrop, start)
            }
            Canvas { context, _ in
                guard let plate else { return }
                let exact = CityBaseLayerPolicy.samplesOneToOne(pixelScale: plate.pixelScale, cameraScale: camera.scale, displayScale: scale)
                let image = context.resolve(Image(decorative: plate.image, scale: 1).interpolation(exact ? .none : .medium))
                context.draw(image, in: CityBaseLayerPolicy.destinationRect(tile: plate.projectedRect, camera: displayCamera))
            }
            Canvas { context, size in
                renderer.drawLiveOverlay(context: &context, size: size, date: date, sample: sample,
                    palette: theme.palette, camera: camera, band: band, frame: frame, refreshState: .fresh,
                    hoverPoint: hover, selectedPlotID: nil, bubble: nil, hitSink: hitSink)
            }
            if let queuePlot, let blocker = frame.directives.telemetry.ledger.fullNodeBlocker(for: queuePlot) {
                QueueBlockerReadout(blocker: blocker, palette: theme.palette)
                    .padding(10).background(theme.palette.surface, in: RoundedRectangle(cornerRadius: 8))
                    .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(width: size.width, height: size.height).environment(\.displayScale, scale)
        let output = ImageRenderer(content: content)
        output.scale = scale
        return output.cgImage
    }

    private static func record(_ options: Options, image: (Int, Int) throws -> CGImage) throws {
        guard let count = Int(exactly: (options.duration * Double(options.fps)).rounded()), count > 0,
              let w = Int(exactly: options.size.width * options.renderScale),
              let h = Int(exactly: options.size.height * options.renderScale), w.isMultiple(of: 2), h.isMultiple(of: 2) else {
            throw ArgumentError("Video requires at least one frame and even pixel dimensions")
        }
        let destination = URL(fileURLWithPath: options.outputPath)
        let temp = destination.deletingLastPathComponent().appendingPathComponent("\(UUID()).mp4")
        let writer = try AVAssetWriter(outputURL: temp, fileType: .mp4)
        defer {
            if writer.status == .writing { writer.cancelWriting() }
            try? FileManager.default.removeItem(at: temp)
        }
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
                    Thread.sleep(forTimeInterval: 0.001)
                }
                var pixelBuffer: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer) == kCVReturnSuccess,
                      let pixelBuffer, CVPixelBufferLockBaseAddress(pixelBuffer, []) == kCVReturnSuccess else {
                    throw ArgumentError("Cannot allocate video frame")
                }
                do {
                    defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
                    guard let context = CGContext(data: CVPixelBufferGetBaseAddress(pixelBuffer), width: w, height: h,
                        bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer), space: space,
                        bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue)
                    else { throw ArgumentError("Cannot draw video frame") }
                    context.draw(frame, in: CGRect(x: 0, y: 0, width: w, height: h))
                }
                guard adaptor.append(pixelBuffer, withPresentationTime: time(index)) else {
                    throw writer.error ?? ArgumentError("Failed to encode video frame \(index)")
                }
            }
        }
        writer.endSession(atSourceTime: time(count))
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else { throw writer.error ?? ArgumentError("Incomplete video") }
        let files = FileManager.default
        if files.fileExists(atPath: destination.path) {
            _ = try files.replaceItemAt(destination, withItemAt: temp)
        } else { try files.moveItem(at: temp, to: destination) }
    }
    private static func benchmarkFrames(options: Options, renderer: CityRenderer, camera: CityCamera, band: ZoomBand,
        paletteFrame: CityPaletteFrame, director: CityWorldSimulation, construction: [String: CityWorldSimulation.DensityTransition],
        moodOverride: ClusterMood?, surface: Surface) {
        func stats(_ label: String, _ samples: [Double]) {
            let sorted = samples.sorted()
            let count = sorted.count
            let median = (sorted[(count - 1) / 2] + sorted[count / 2]) / 2
            let p95 = sorted[Int(ceil(Double(count) * 0.95)) - 1]
            print(String(format: "bench-frames: %@ n=%d median=%.2fms p95=%.2fms max=%.2fms", label, count, median, p95, sorted[count - 1]))
        }
        func time(_ body: () -> Void) -> Double {
            let start = DispatchTime.now().uptimeNanoseconds
            body()
            return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        }
        var overlay: [Double] = []
        var base: [Double] = []
        overlay.reserveCapacity(options.benchFrames)
        base.reserveCapacity(options.benchFrames)
        var plate: CityBaseFrame?
        for frame in 1...options.benchFrames {
            // Sweep over the same neighborhood instead of eventually panning
            // the entire city offscreen on a longer benchmark.
            let phase = frame % 24
            let steps = CGFloat(min(phase, 24 - phase))
            var panned = camera
            panned.translation.width += steps * 3
            panned.translation.height += steps * 1.5
            let date = options.date.addingTimeInterval(Double(frame) / 60)
            let state = director.frame(scape: renderer.scape, staticPaths: renderer.staticPaths, date: date,
                                       band: band, reduceMotion: renderer.reduceMotion, construction: construction,
                                       moodOverride: moodOverride, lightningFlashOverride: options.weather.lightningFlash,
                                       sample: paletteFrame.sample)
            let overlayContent = Canvas { context, size in
                renderer.drawLiveOverlay(context: &context, size: size, date: date, sample: paletteFrame.sample,
                    palette: options.theme.palette, camera: panned, band: band, frame: state, refreshState: .fresh, hoverPoint: nil,
                    selectedPlotID: nil, bubble: nil)
            }
            .frame(width: options.size.width, height: options.size.height)
            let overlayRenderer = ImageRenderer(content: overlayContent.environment(\.displayScale, options.renderScale))
            overlayRenderer.scale = options.renderScale
            overlay.append(time { _ = overlayRenderer.cgImage })

            base.append(time {
                plate = CityGroundPlate.render(surface.request(at: panned, palette: paletteFrame,
                    storm: state.mood.tier == .storm, roads: state.roadCondition))
            })
        }
        stats("liveOverlay", overlay)
        stats("baseWorld", base)
        if let plate {
            print(String(format: "bench-plate: %dx%d pixelScale=%.4f %.1fMB",
                plate.image.width, plate.image.height, plate.pixelScale,
                Double(plate.image.bytesPerRow * plate.image.height) / 1_048_576
            ))
        }
    }
    private static func constructionTransitions(options: Options, stages: [String: Int], scape: CityScape) -> [String: CityWorldSimulation.DensityTransition] {
        guard let spec = options.values["--city-construct"] else { return [:] }
        var query = spec
        var fromOverride, toOverride: Int?
        var progress = 0.55
        if let atIndex = spec.lastIndex(of: "@"), let parsed = Double(spec[spec.index(after: atIndex)...]) {
            progress = min(max(parsed, 0), 1)
            query = String(spec[spec.startIndex..<atIndex])
        }
        let parts = query.split(separator: ":")
        if parts.count == 3, let from = Int(parts[1]), let to = Int(parts[2]) {
            query = String(parts[0])
            fromOverride = from
            toOverride = to
        }
        let plotID = scape.plots.first(where: { $0.id == query || $0.node.name == query })?.id ?? query
        let settled = stages[plotID] ?? CityDensity.stageCount
        let toStage = toOverride ?? settled
        let fromStage = fromOverride ?? max(0, toStage - 2)
        guard toStage > fromStage else { return [:] }
        print("render-city: construct plot=\(plotID) from=\(fromStage) to=\(toStage) progress=\(progress)")
        return [
            plotID: CityWorldSimulation.DensityTransition(fromStage: fromStage, toStage: toStage,
                start: options.date.addingTimeInterval(-CityWorldSimulation.densityTransitionDuration * progress))
        ]
    }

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
            GPUDeviceTelemetry(index: index, name: "H200", utilizationPercent: index < used ? 92 : 0)
        }
        var snapshot = ClusterSnapshot(generatedAt: date, nodes: [host, drained], pending: [])
        snapshot.telemetry = .init(sampledAt: date, nodes: ["n1": .init(name: "n1", devices: devices)])
        return snapshot
    }

    /// A first poll with accounting history, without accelerated aging or prior observations.
    static func vacantSnapshot(date: Date) -> ClusterSnapshot {
        var s = colbySnapshot(date: date)
        let hours = ["n8": 1.0, "n2": 2.5, "n10": 7, "n16": 26]
        for i in s.nodes.indices {
            let host = s.nodes[i]
            guard let age = hours[host.name] else { continue }
            let resources = host.gres.map { GPUResource(gpuType: $0.gpuType, profile: $0.profile, vramGB: $0.vramGB, count: $0.count, used: 0) }
            var idle = ClusterNode(name: host.name, gres: resources, state: "IDLE", status: .idle, stateLabel: "Idle", jobs: [],
                cpu: host.cpu.map { .init(total: $0.total, allocated: 0) }, partitions: host.partitions)
            idle.lastJobEnd = date.addingTimeInterval(-age * 3600)
            s.nodes[i] = idle
            s.telemetry?.nodes.removeValue(forKey: host.name)
        }
        s.pending = []
        return s
    }

    @discardableResult
    static func promoteHandoff(_ snapshot: inout ClusterSnapshot, prior: ClusterSnapshot) -> Bool {
        guard let next = snapshot.pending.first, let host = snapshot.nodes.firstIndex(where: { $0.name == "n7" }) else { return false }
        snapshot.nodes[host] = prior.nodes[host]
        snapshot.telemetry?.nodes["n7"] = prior.telemetry?.nodes["n7"]
        snapshot.nodes[host].jobs = [ClusterJob(id: next.id, user: next.user, name: next.name, state: "RUNNING",
            elapsedSeconds: 1, limitSeconds: next.limitSeconds, remainingSeconds: next.limitSeconds,
            nodeList: "n7", reason: "", gpuRequests: next.gpuRequests)]
        snapshot.pending.removeFirst()
        return true
    }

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
            return job
        }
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
                s.nodes[i] = .init(name: host, gres: [.init(gpuType: gpu.gpuType, profile: gpu.profile,
                    vramGB: gpu.vramGB, count: gpu.count, used: 0)], state: "IDLE", status: .idle, stateLabel: "Idle", jobs: [])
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
                s.telemetry?.nodes["n7"]?.devices[0] = device
            }
        case "backlog":
            for i in s.nodes.indices {
                s.nodes[i].gres = s.nodes[i].gres.map { .init(gpuType: $0.gpuType, profile: $0.profile,
                    vramGB: $0.vramGB, count: $0.count, used: $0.count) }
            }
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
                for slot in 1...(i + 1) { s.pending.append(ticket(host, slot, slot == 1 ? i + 1 : 1)) }
            }
            s.reservations = [.init(name: "inspection", nodes: ["n15"], start: date.addingTimeInterval(2400), end: date.addingTimeInterval(9600)),
                              .init(name: "service", nodes: ["n7", "n8"], start: date.addingTimeInterval(-600), end: date.addingTimeInterval(18000))]
            s.telemetry?.nodes["n15"]?.devices[0].memoryUsedMiB = 10 * 1024
            s.telemetry?.nodes["n15"]?.devices[1].memoryUsedMiB = 110 * 1024
            prior = s
            s.telemetry?.nodes["n15"]?.devices[0].memoryUsedMiB = 110 * 1024
            s.telemetry?.nodes["n15"]?.devices[1].memoryUsedMiB = 40 * 1024
        default: break
        }
        return s
    }

    /// Hold hardware, job age and capacity constant across four different loads.
    static func shiftSnapshot(date: Date) -> ClusterSnapshot {
        var snapshot = colbySnapshot(date: date)
        let host = snapshot.nodes.firstIndex { $0.name == "n15" }!
        let devices = [2.0, 18, 72, 99].enumerated().map { index, load in
            GPUDeviceTelemetry(index: index, name: "H200", utilizationPercent: load,
                               memoryUsedMiB: index == 0 ? 133_120 : 1_400 * load, memoryTotalMiB: 144_384)
        }
        snapshot.nodes[host].jobs[0].allocatedGPUs = ["n15": devices.indices.map { AllocatedGPU(index: $0, type: "h200") }]
        snapshot.telemetry?.nodes["n15"] = .init(name: "n15", devices: devices)
        snapshot.telemetry?.sampledAt = date
        return snapshot
    }

    /// One queue observation with a distributed lease winding down while
    /// three other nodes finish work, stand empty, and lose contact.
    private static func incidentSnapshot(date: Date) throws -> ClusterSnapshot {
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
            default: break
            }
        }
        return snapshot
    }

    /// Every RUNNING job reports `seconds` elapsed, with its wall limit
    /// widened past it so progress stays below one.
    static func withRunningElapsed(_ snapshot: ClusterSnapshot, seconds: Int) -> ClusterSnapshot {
        func retime(_ node: ClusterNode) -> ClusterNode {
            var node = node
            node.jobs = node.jobs.map { job in
                guard job.state == "RUNNING" else { return job }
                let limit = max(job.limitSeconds ?? 0, seconds + 1)
                return ClusterJob(id: job.id, user: job.user, name: job.name, state: job.state,
                                  elapsedSeconds: seconds, limitSeconds: limit, remainingSeconds: limit - seconds,
                                  nodeList: job.nodeList, reason: job.reason, gpuRequests: job.gpuRequests,
                                  partition: job.partition, cpus: job.cpus, memoryMB: job.memoryMB)
            }
            return node
        }
        var snapshot = snapshot
        snapshot.nodes = snapshot.nodes.map(retime)
        snapshot.cpuNodes = snapshot.cpuNodes.map(retime)
        return snapshot
    }
    /// Hold the same one-GPU A100 plot in the surrounding demo city.
    private static func comparisonNode(_ scenario: String) -> ClusterNode? {
        let status: NodeStatus, state: String, label: String
        switch scenario {
        case "allocated": (status, state, label) = (.busy, "ALLOCATED", "Allocated")
        case "free": (status, state, label) = (.idle, "IDLE", "Idle")
        case "drained": (status, state, label) = (.drain, "DRAIN", "Draining")
        case "unknown": (status, state, label) = (.unknown, "UNKNOWN", "Unknown")
        default: return nil
        }
        let gpu = GPUResource(gpuType: "A100", profile: "a100", vramGB: 80, count: 1, used: status == .busy ? 1 : 0)
        let jobs = status == .busy ? [ClusterJob(id: "4821900", user: "avery", name: "forecast-rl", state: "RUNNING",
            elapsedSeconds: 3_600, limitSeconds: 7_200, remainingSeconds: 3_600, nodeList: "n1", reason: "")] : []
        return ClusterNode(name: "n1", gres: [gpu], state: state, status: status, stateLabel: label, jobs: jobs)
    }
}
@MainActor enum CityRenderBenchmark {
    enum Map { case colby, demo }

    struct Scenario {
        let name: String
        let map: Map
        var dayFraction: Double = 0.55
        var weather: WeatherTier = .calm
        var fantasy: CityFantasyShowcase?
        /// Street close-up on the first signalled junction at this camera scale.
        var streetScale: CGFloat?
        /// Screen points the camera drags per frame.
        var pan: CGSize = .zero
        var interacting = false
    }

    static let scenarios: [Scenario] = [
        Scenario(name: "colby-full-day", map: .colby),
        Scenario(name: "colby-full-night", map: .colby, dayFraction: 0.95, fantasy: .dragon),
        Scenario(name: "demo-full-day", map: .demo),
        Scenario(name: "street-day", map: .colby, streetScale: 3.2),
        Scenario(name: "street-night", map: .colby, dayFraction: 0.95, streetScale: 3.2),
        Scenario(name: "street-storm", map: .colby, weather: .storm, streetScale: 3.2),
        Scenario(name: "pan-sweep-night", map: .colby, dayFraction: 0.95, streetScale: 1.8,
                 pan: CGSize(width: -14, height: -7), interacting: true),
    ]

    static let size = CGSize(width: 1600, height: 1000)
    static let displayScale: CGFloat = 2
    static let date = Date(timeIntervalSince1970: 1_788_998_400)

    private struct ArgumentError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Returns an exit status if the process was launched for a benchmark.
    static func runIfRequested() -> Int32? {
        let args = ProcessInfo.processInfo.arguments
        guard let flag = args.firstIndex(of: "--bench-city") else { return nil }
        func value(_ key: String) -> String? { args.firstIndex(of: key).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        do {
            guard flag + 1 < args.count else { throw ArgumentError(message: "--bench-city requires a scenario") }
            let name = args[flag + 1]
            guard let outDir = value("--bench-out") else { throw ArgumentError(message: "--bench-out <dir> is required") }
            let frames = value("--bench-frames").flatMap(Int.init) ?? 30
            let warmup = value("--bench-warmup").flatMap(Int.init) ?? 5
            let directory = URL(fileURLWithPath: outDir, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            CityFrameProfiler.isEnabled = true
            let report: [String: Any]
            if name == "sim-tick" {
                report = simTick(ticks: max(frames, 120))
            } else if let scenario = scenarios.first(where: { $0.name == name }) {
                report = try run(scenario, frames: max(1, frames), warmup: max(0, warmup), directory: directory)
            } else {
                throw ArgumentError(message: "Unknown scenario \(name); expected sim-tick or \(scenarios.map(\.name))")
            }
            let json = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            try json.write(to: directory.appendingPathComponent("\(name).json"), options: .atomic)
            print(String(decoding: json, as: UTF8.self))
            return 0
        } catch {
            FileHandle.standardError.write(Data("bench-city: failed — \(error.localizedDescription)\n".utf8))
            return 1
        }
    }

    private static func snapshot(for map: Map) -> ClusterSnapshot {
        switch map {
        case .colby: CityRenderHarness.colbySnapshot(date: date)
        case .demo: CityRenderHarness.demoSnapshot(date: date)
        }
    }

    private static func stats(_ samples: [Double]) -> [String: Double] {
        let sorted = samples.sorted()
        let count = sorted.count
        guard count > 0 else { return [:] }
        func percentile(_ p: Double) -> Double { sorted[min(count - 1, max(0, Int(ceil(Double(count) * p)) - 1))] }
        return [
            "mean": sorted.reduce(0, +) / Double(count),
            "p50": (sorted[(count - 1) / 2] + sorted[count / 2]) / 2,
            "p95": percentile(0.95),
            "max": sorted[count - 1],
            "n": Double(count),
        ]
    }

    private static func phaseDictionary(_ phases: [CityFrameProfiler.Phase: Double], frames: Int) -> [String: Double] {
        var result: [String: Double] = [:]
        for (phase, ms) in phases where ms > 0 { result[phase.label] = ms / Double(max(1, frames)) }
        return result
    }

    private static func run(_ scenario: Scenario, frames: Int, warmup: Int, directory: URL) throws -> [String: Any] {
        let previousPin = CityPalette.pinnedDayFraction
        CityPalette.pinnedDayFraction = scenario.dayFraction
        defer { CityPalette.pinnedDayFraction = previousPin }
        let paletteFrame = CityPalette.frame(date: date, demo: false)
        let sample = paletteFrame.sample

        let snapshot = snapshot(for: scenario.map)
        let scape = CityScape.build(snapshot: snapshot)
        let staticPaths = CitySceneStaticPaths(scape: scape)
        let director = CityWorldSimulation()
        director.reconcile(scape: scape, date: date.addingTimeInterval(-10), reduceMotion: false,
                           identity: ClusterIdentity(localUsername: ""), telemetry: snapshot.telemetry ?? .empty,
                           pending: snapshot.gpuPending, cpuPending: snapshot.allCPUPending)
        let moodOverride = director.mood.withWeatherTier(scenario.weather)
        if scenario.fantasy != nil {
            for lead in [-110.0, -75.0, -40.0, -20.0, -8.0] {
                _ = director.frame(scape: scape, staticPaths: staticPaths, date: date.addingTimeInterval(lead),
                                   band: .province, reduceMotion: false, moodOverride: moodOverride, sample: sample,
                                   fantasyShowcase: scenario.fantasy)
            }
        }

        var camera = CityCamera.fitting(worldScreenBounds: CitySceneView.framedWorldBounds(scape: scape, staticPaths: staticPaths),
            in: size, margin: 24, labelInset: 30)
        if let scale = scenario.streetScale {
            guard let junction = scape.trafficControl.controls.first(where: { $0.kind == .signal }) else {
                throw ArgumentError(message: "\(scenario.name): no signalled junction")
            }
            let point = IsoProjection.project(junction.intersection.point.x, junction.intersection.point.y, 0.6)
            camera.scale = scale
            camera.translation = CGSize(width: size.width / 2 - point.x * scale, height: size.height / 2 - point.y * scale)
        }
        let band = ZoomBand(scale: camera.scale)
        let stages = director.effectiveStages(at: date)
        let renderer = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: false,
                                    densityStages: stages, isInteracting: scenario.interacting)
        let surface = CityRenderHarness.Surface(renderer, snapshot: snapshot, size: size, scale: displayScale)
        let roads = director.roadCondition(scape: scape, staticPaths: staticPaths)
        func request(_ camera: CityCamera) -> CityGroundPlateRequest {
            surface.request(at: camera, palette: paletteFrame, storm: scenario.weather == .storm, roads: roads)
        }
        func renderPlate(_ request: CityGroundPlateRequest) -> (CityBaseFrame?, Double) {
            let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            let plate = CityGroundPlate.render(request)
            return (plate, Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) / 1_000_000)
        }

        // Live-app frame: backdrop, plate blit and overlay canvases composited
        // by one ImageRenderer pass. Returns wall milliseconds and the image.
        func frame(at frameDate: Date, camera: CityCamera, plate: CityBaseFrame?) -> (ms: Double, image: CGImage?) {
            let started = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            let simStart = CityFrameProfiler.start()
            let sky = director.worldSky(scape: scape, date: frameDate, mood: moodOverride, sample: sample,
                                        showcase: scenario.fantasy, reduceMotion: false)
            let state = director.frame(scape: scape, staticPaths: staticPaths, date: frameDate, band: band,
                                       reduceMotion: false, construction: director.activeDensityTransitions(at: frameDate),
                                       moodOverride: moodOverride, sample: sample, fantasyShowcase: scenario.fantasy, sky: sky)
            CityFrameProfiler.stop(.sim, simStart)
            let image = CityRenderHarness.composite(renderer, date: frameDate, frame: state, sample: sample,
                camera: camera, band: band, plate: plate, size: size, scale: displayScale)
            return (Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - started) / 1_000_000, image)
        }

        _ = CityFrameProfiler.drain()
        var (plate, plateColdMs) = renderPlate(request(camera))
        let cold = frame(at: date, camera: camera, plate: plate)
        let coldPhases = CityFrameProfiler.drain()
        try CityRenderHarness.save(cold.image, to: directory.appendingPathComponent("\(scenario.name).png"))

        var displayedKey = plate?.key
        var plateRenders = 0
        var plateMs: [Double] = []
        var frameMs: [Double] = []
        var lastImage: CGImage?
        var panned = camera
        var missesAtStart = CityRenderer.voxelCacheMisses
        for index in 1...(warmup + frames) {
            let measuring = index > warmup
            if index == warmup + 1 {
                _ = CityFrameProfiler.drain()
                missesAtStart = CityRenderer.voxelCacheMisses
            }
            if scenario.pan != .zero {
                panned.translation.width += scenario.pan.width
                panned.translation.height += scenario.pan.height
                // The scene re-requests a plate only once the drag leaves the
                // cached tile's keep margin; it rasterizes off-main.
                let desired = request(panned)
                let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: panned, viewport: size)
                if CityBaseLayerPolicy.needsRequest(displayed: displayedKey, desired: desired.key, visible: visible, scale: panned.scale) {
                    let rendered = renderPlate(desired)
                    plate = rendered.0
                    displayedKey = plate?.key
                    if measuring {
                        plateRenders += 1
                        plateMs.append(rendered.1)
                    }
                }
            }
            let result = frame(at: date.addingTimeInterval(Double(index) / 60), camera: panned, plate: plate)
            if measuring {
                frameMs.append(result.ms)
                lastImage = result.image
            }
        }
        let steadyPhases = CityFrameProfiler.drain()
        let steadyMisses = CityRenderer.voxelCacheMisses.mapValues(Double.init).merging(
            missesAtStart.mapValues { -Double($0) }, uniquingKeysWith: +
        ).mapValues { $0 / Double(frames) }
        try CityRenderHarness.save(lastImage, to: directory.appendingPathComponent("\(scenario.name)-last.png"))

        let coldProfiled = (coldPhases[.sim] ?? 0) + (coldPhases[.backdrop] ?? 0) + (coldPhases[.overlay] ?? 0)
        let steadyProfiled = (steadyPhases[.sim] ?? 0) + (steadyPhases[.backdrop] ?? 0) + (steadyPhases[.overlay] ?? 0)
        var steady = phaseDictionary(steadyPhases, frames: frames)
        steady["raster+compose"] = max(0, frameMs.reduce(0, +) - steadyProfiled) / Double(frames)
        var coldBreakdown = phaseDictionary(coldPhases, frames: 1)
        coldBreakdown["raster+compose"] = max(0, cold.ms - coldProfiled)
        return [
            "scenario": scenario.name,
            "cameraScale": Double(camera.scale),
            "band": "\(band)",
            "coldFrameMs": cold.ms,
            "coldPlateMs": plateColdMs,
            "frames": stats(frameMs),
            "framesMs": frameMs,
            "phasesPerFrameMs": steady,
            "coldPhasesMs": coldBreakdown,
            "cacheMissesPerFrame": steadyMisses,
            "panPlateRenders": plateRenders,
            "panPlateMs": stats(plateMs),
        ]
    }

    /// `CityWorldSimulation.frame` alone, 120 consecutive 60 Hz ticks per map.
    private static func simTick(ticks: Int) -> [String: Any] {
        var report: [String: Any] = ["scenario": "sim-tick"]
        for map in [Map.colby, .demo] {
            let snapshot = snapshot(for: map)
            let scape = CityScape.build(snapshot: snapshot)
            let staticPaths = CitySceneStaticPaths(scape: scape)
            let director = CityWorldSimulation()
            director.reconcile(scape: scape, date: date.addingTimeInterval(-10), reduceMotion: false,
                               identity: ClusterIdentity(localUsername: ""), telemetry: snapshot.telemetry ?? .empty,
                               pending: snapshot.gpuPending, cpuPending: snapshot.allCPUPending)
            let sample = CityPalette.frame(date: date, demo: false).sample
            var samples: [Double] = []
            var cold = 0.0
            for tick in 0...ticks {
                let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                _ = director.frame(scape: scape, staticPaths: staticPaths, date: date.addingTimeInterval(Double(tick) / 60),
                                   band: .province, reduceMotion: false, sample: sample)
                let ms = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) / 1_000_000
                if tick == 0 { cold = ms } else { samples.append(ms) }
            }
            let name = map == .colby ? "colby" : "demo"
            let resumeStart = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            _ = director.frame(scape: scape, staticPaths: staticPaths, date: date.addingTimeInterval(1_800),
                               band: .province, reduceMotion: false, sample: sample)
            let resume = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - resumeStart) / 1_000_000
            report[name] = ["coldTickMs": cold, "ticks": stats(samples), "resumeTickMs": resume]
        }
        return report
    }
}

@MainActor enum CityFrameProfiler {
    enum Phase: Int, CaseIterable {
        case sim, backdrop, overlay, lights, staticWorld, depthSort, depthDraw, groundShadows, skyFX, labels
        case voxelBuild, voxelShade, traffic, population

        var label: String {
            switch self {
            case .sim: "sim.frame"
            case .traffic: "sim.traffic"
            case .population: "sim.population"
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
            case .voxelShade: "voxel.shade (miss)"
            }
        }
    }

    static var isEnabled = false
    private static var nanos = [UInt64](repeating: 0, count: Phase.allCases.count)

    @inline(__always) static func start() -> UInt64 { isEnabled ? clock_gettime_nsec_np(CLOCK_UPTIME_RAW) : 0 }

    @inline(__always) static func stop(_ phase: Phase, _ start: UInt64) {
        guard isEnabled else { return }
        nanos[phase.rawValue] &+= clock_gettime_nsec_np(CLOCK_UPTIME_RAW) &- start
    }

    /// Milliseconds accumulated per phase since the last drain; resets them.
    static func drain() -> [Phase: Double] {
        var result: [Phase: Double] = [:]
        for phase in Phase.allCases { result[phase] = Double(nanos[phase.rawValue]) / 1_000_000 }
        nanos = [UInt64](repeating: 0, count: Phase.allCases.count)
        return result
    }
}
