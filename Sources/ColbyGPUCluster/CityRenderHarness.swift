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
        var outputPath: String
        var dayFraction: Double = 0.55
        var zoom: CGFloat = 1
        var cameraScale: CGFloat?
        /// Projected point corresponding to an explicit world-space center.
        var cameraCenter: CGPoint?
        var theme: AppTheme = .graphite
        var video = false
        var fps: Int32 = 30
        var duration = 4.0
        var endFraction: Double?
        var weather: Weather = .auto, nightWeather: Weather?
        var size = CGSize(width: 1600, height: 1000)
        var renderScale: CGFloat = 2
        var date = Date(timeIntervalSince1970: 1_788_998_400)
        var focusNode: String?
        var focusTitan = false, focusCamp = false, focusBalloon = false, focusKaiju = false, focusUFO = false
        var focusActivity: String?, focusTraffic: String?, focusAgent: String?, arrivals: String?
        var focusPort = false, focusFantasy = false, healthy = false
        var preRoll: TimeInterval = 0
        var scenario = "default"
        var constructPlot: String?, drainNode: String?
        var benchFrames = 0
        var identity = ClusterIdentity(localUsername: "")
        var jobElapsedSeconds: Int?
        var fantasy: CityFantasyShowcase?
        var hover: CGPoint?
        var hoverFantasy: CityFantasyKind?
    }

    static func runIfRequested() -> Int32? {
        let args = ProcessInfo.processInfo.arguments
        guard let flag = args.firstIndex(of: "--record-video") ?? args.firstIndex(of: "--render-city") else { return nil }
        let command = args[flag]
        do {
            guard flag + 1 < args.count, !args[flag + 1].hasPrefix("--") else {
                throw ArgumentError("\(command) requires an output path")
            }
            let path = args[flag + 1]
            var arguments = args.dropFirst()
            arguments.removeSubrange(flag...flag + 1)
            var options = try renderOptions(outputPath: path, arguments: arguments)
            options.video = command == "--record-video"
            try render(options: options)
            print("\(command.dropFirst(2)): wrote \(path)")
            return 0
        } catch {
            FileHandle.standardError.write(Data("\(command.dropFirst(2)): failed — \(error.localizedDescription)\n".utf8))
            return 1
        }
    }

    private static func renderOptions(outputPath: String, arguments: ArraySlice<String>) throws -> Options {
        var options = Options(outputPath: outputPath)
        var args = arguments.makeIterator()

        func readValue(_ key: String) throws -> String {
            guard let value = args.next(), !value.hasPrefix("--") else { throw ArgumentError("\(key) requires a value") }
            return value
        }

        func number(_ key: String, positive: Bool = false) throws -> Double {
            let value = try readValue(key)
            guard let result = Double(value), result.isFinite, !positive || result > 0 else {
                throw ArgumentError("Invalid \(key) value: \(value)")
            }
            return result
        }

        while let key = args.next() {
            switch key {
            case "--city-preroll": options.preRoll = try number(key, positive: true)
                guard options.preRoll <= 120 else { throw ArgumentError("Pre-roll is limited to 120 seconds") }
            case "--city-t": options.dayFraction = try number(key)
            case "--city-zoom": options.zoom = CGFloat(try number(key, positive: true))
            case "--city-camera-scale": options.cameraScale = CGFloat(try number(key, positive: true))
            case "--city-center": let value = try readValue(key)
                let parts = value.split(separator: ",", omittingEmptySubsequences: false)
                let coordinates = parts.compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                guard (2...3).contains(parts.count), coordinates.count == parts.count,
                      coordinates.allSatisfy(\.isFinite) else {
                    throw ArgumentError("\(key) expects x,y or x,y,z in world coordinates")
                }
                options.cameraCenter = IsoProjection.project(
                    CGFloat(coordinates[0]), CGFloat(coordinates[1]), CGFloat(coordinates.count == 3 ? coordinates[2] : 0))
            case "--theme": let value = try readValue(key)
                guard let theme = AppTheme(rawValue: value) else { throw ArgumentError("Unknown theme: \(value)") }
                options.theme = theme
            case "--duration": options.duration = try number(key, positive: true)
            case "--fps":
                guard let fps = Int32(try readValue(key)), fps > 0 else { throw ArgumentError("Expected positive integer fps") }
                options.fps = fps
            case "--city-t-end": options.endFraction = try number(key)
            case "--city-weather", "--city-night-weather": let value = try readValue(key)
                guard let weather = Weather(rawValue: value) else {
                    throw ArgumentError("\(key) expects auto, clear, active, rain, storm, or lightning, got \(value)")
                }
                if key == "--city-night-weather" { options.nightWeather = weather }
                else { options.weather = weather }
            case "--city-scale": options.renderScale = CGFloat(try number(key, positive: true))
            case "--city-size": let value = try readValue(key)
                let parts = value.lowercased().split(separator: "x", omittingEmptySubsequences: false)
                guard parts.count == 2, let w = Double(parts[0]), let h = Double(parts[1]),
                      w.isFinite, h.isFinite, w > 0, h > 0 else {
                    throw ArgumentError("\(key) expects positive width x height, got \(value)")
                }
                options.size = CGSize(width: w, height: h)
            case "--city-date": options.date = Date(timeIntervalSince1970: try number(key))
            case "--city-focus": options.focusNode = try readValue(key)
            case "--city-focus-titan": options.focusTitan = true
            case "--city-focus-camp": options.focusCamp = true
            case "--city-focus-balloon": options.focusBalloon = true
            case "--city-focus-kaiju": options.focusKaiju = true
            case "--city-focus-ufo": options.focusUFO = true
            case "--city-focus-activity": options.focusActivity = try readValue(key)
            case "--city-focus-port": options.focusPort = true
            case "--city-arrivals": options.arrivals = try readValue(key)
            case "--city-focus-traffic": options.focusTraffic = try readValue(key)
            case "--city-focus-agent": options.focusAgent = try readValue(key)
            case "--city-scenario": options.scenario = try readValue(key)
            case "--city-construct": options.constructPlot = try readValue(key)
            case "--city-job-elapsed-seconds": let value = try readValue(key)
                guard let seconds = Int(value), seconds >= 0 else {
                    throw ArgumentError("\(key) expects a nonnegative integer, got \(value)")
                }
                options.jobElapsedSeconds = seconds
            case "--bench-frames": let value = try readValue(key)
                guard let count = Int(value), count >= 0 else {
                    throw ArgumentError("\(key) expects a nonnegative integer, got \(value)")
                }
                options.benchFrames = count
            case "--city-fantasy": let value = try readValue(key)
                guard let showcase = CityFantasyShowcase(rawValue: value) else {
                    throw ArgumentError("\(key) expects one of \(CityFantasyShowcase.allCases.map(\.rawValue)), got \(value)")
                }
                options.fantasy = showcase
            case "--city-focus-fantasy": options.focusFantasy = true
            case "--city-healthy": options.healthy = true
            case "--city-drain": options.drainNode = try readValue(key)
            case "--city-hover": let value = try readValue(key)
                let parts = value.split(separator: ",").compactMap { Double($0) }
                guard parts.count == 2 else { throw ArgumentError("\(key) expects x,y, got \(value)") }
                options.hover = CGPoint(x: parts[0], y: parts[1])
            case "--city-hover-fantasy": let value = try readValue(key)
                guard let kind = CityFantasyKind(rawValue: value) else {
                    throw ArgumentError("\(key) expects one of \(CityFantasyKind.allCases.map(\.rawValue)), got \(value)")
                }
                options.hoverFantasy = kind
            case "--city-identity": options.identity = ClusterIdentity(clusterUsername: try readValue(key), localUsername: "")
            default: break
            }
        }
        return options
    }

    /// Deterministic placement audit (CITY_PLACEMENT_AUDIT=1): verifies every
    /// prop and parking footprint clears its registered obstacles, and that
    /// props and cars stand on their intended surfaces.
    @discardableResult static func auditPlacement(scape: CityScape, staticPaths: CitySceneStaticPaths,
        vehicles: CityVehicleFrame? = nil, fantasy: CityFantasyLayout? = nil) -> Int {
        let plan = staticPaths.placement
        let footprints = staticPaths.occupancy.footprints
        func distance(_ a: CGRect, _ b: CGRect) -> CGFloat {
            let dx = max(b.minX - a.maxX, 0, a.minX - b.maxX)
            let dy = max(b.minY - a.maxY, 0, a.minY - b.maxY)
            return hypot(dx, dy)
        }
        func audit(_ items: [(rect: CGRect, label: String)], clearances: [CityOccupancy.Tag: CGFloat], ownTag: CityOccupancy.Tag,
                   name: String? = nil) -> Int {
            var violations = 0
            var worst: (margin: CGFloat, label: String)?
            for item in items {
                for footprint in footprints {
                    guard let clearance = clearances[footprint.tag] else { continue }
                    if footprint.tag == ownTag, footprint.rect == item.rect { continue }
                    let margin = distance(item.rect, footprint.rect) - clearance
                    if margin < -0.001 || (clearance == 0 && footprint.rect.intersects(item.rect)) {
                        violations += 1
                        print("placement-audit VIOLATION: \(item.label) vs \(footprint.tag.rawValue) rect \(footprint.rect) — margin \(margin)")
                    }
                    if worst == nil || margin < worst!.margin { worst = (margin, item.label) }
                }
                for polygon in staticPaths.occupancy.polygons {
                    guard let clearance = clearances[polygon.tag],
                          polygon.intersects(rect: item.rect.insetBy(dx: -clearance + 0.001, dy: -clearance + 0.001)) else { continue }
                    violations += 1
                    print("placement-audit VIOLATION: \(item.label) within \(clearance) of the \(polygon.tag.rawValue) polygon")
                }
            }
            print("placement-audit: \(items.count) \(name ?? "\(ownTag.rawValue)s"), violations=\(violations), tightest margin \(worst.map { String(format: "%.2f", $0.margin) } ?? "—")")
            return violations
        }
        let propViolations = audit(plan.props.map { (rect: $0.rotatedFootprintRect, label: "prop@\($0.x),\($0.y),\($0.z)") },
            clearances: CityOccupancy.propBlockers, ownTag: .prop)
        let offSurface = plan.props.filter {
            CityPlacementResolver.surfaceZ(of: $0.rotatedFootprintRect, scape: scape, occupancy: staticPaths.occupancy) != $0.z
        }
        for prop in offSurface { print("placement-audit SURFACE: prop@\(prop.x),\(prop.y) z=\(prop.z) \(prop.kind)") }
        print("placement-audit: \(offSurface.count) props off their surface")
        let control = scape.trafficControl
        let signalApproaches = control.controls.filter { $0.kind == .signal }.reduce(0) { $0 + $1.approaches.count }
        print("placement-audit: \(plan.trafficSignals.count) trafficSignals / \(signalApproaches) signal approaches, "
              + "\(plan.stopSigns.count) stopSigns / \(control.stopApproachCount) stop approaches")
        let poles = plan.trafficSignals.map { (rect: $0.footprint, label: "signal@approach\($0.approach)") }
            + plan.stopSigns.map { (rect: $0.footprint, label: "stop@approach\($0.approach)") }
        let poleViolations = audit(poles, clearances: CityPlacementResolver.trafficPostBlockers, ownTag: .lamp, name: "traffic poles")
        var poleSurface = 0
        for pole in poles where CityPlacementResolver.surfaceZ(of: pole.rect, scape: scape, occupancy: staticPaths.occupancy) != 0 {
            poleSurface += 1
            print("placement-audit SURFACE: \(pole.label) is not on open ground at \(pole.rect)")
        }
        let missingPoles = signalApproaches - plan.trafficSignals.count + control.stopApproachCount - plan.stopSigns.count
        if missingPoles > 0 {
            let placed = Set(plan.trafficSignals.map(\.approach))
            for junction in control.controls where junction.kind == .signal {
                for index in junction.approaches where !placed.contains(index) {
                    print("placement-audit: missing signal \(index) at \(junction.intersection.point) \(control.approaches[index])")
                }
            }
        }
        if missingPoles != 0 { print("placement-audit MISSING: \(missingPoles) traffic poles found no sidewalk spot") }
        let cars = plan.fleetSpots.map { (rect: $0.value.footprint, label: "fleet@\($0.key)", z: $0.value.surfaceZ) }
        let seats = plan.commuteSpots.keys.sorted().flatMap { plotID in
            (plan.commuteSpots[plotID] ?? []).enumerated().map { index, spot in
                (rect: spot.footprint, label: "commute@\(plotID)[\(index)]", z: spot.surfaceZ)
            }
        }
        let parking = cars + seats
        let carViolations = audit(parking.map { (rect: $0.rect, label: $0.label) },
                                  clearances: CityOccupancy.parkedCarBlockers, ownTag: .parkedCar)
        let slabs = footprints.filter { $0.tag == .plot }
        var offStreet = 0
        func checkStreetSurface(rect: CGRect, z: CGFloat, label: String) {
            if z != 0 || slabs.contains(where: { $0.rect.intersects(rect) }) {
                offStreet += 1
                print("placement-audit SURFACE: \(label) is off street level at \(rect), z=\(z)")
            }
        }
        for vehicle in parking { checkStreetSurface(rect: vehicle.rect, z: vehicle.z, label: vehicle.label) }
        if let vehicles {
            for plotID in vehicles.commuteByPlotID.keys.sorted() {
                for car in vehicles.commuteByPlotID[plotID] ?? [] {
                    let elevation = CityBridge.shared.surfaceZ(at: car.worldPosition)
                    checkStreetSurface(rect: car.groundFootprint, z: car.surfaceZ - elevation, label: car.id)
                }
            }
        }
        print("placement-audit: \(offStreet) vehicles or parking spots off street level")
        let civicViolations = CityVoxelCivic.auditPlacement(scape: scape)
        let fantasySites = plan.fantasy.footprints
        for site in fantasySites {
            print(String(format: "placement-audit: fantasy site %@ at %.1f,%.1f", site.name, site.rect.midX, site.rect.midY))
        }
        let fantasyClearances = Dictionary(uniqueKeysWithValues: CityWorldDirector.meadowActivityBlockers.map {
            ($0, CityFantasySites.siteGap)
        })
        var fantasyViolations = audit(fantasySites.map { (rect: $0.rect, label: "fantasy:\($0.name)") },
                                      clearances: fantasyClearances, ownTag: .activity, name: "fantasy sites")
        if let fantasy {
            if let abyss = fantasy.abyss { print(String(format: "placement-audit: cthulhu abyss at %.1f,%.1f", abyss.x, abyss.y)) }
            for rock in fantasy.abyssMonoliths {
                print(String(format: "placement-audit: R'lyeh basalt at %.1f,%.1f", rock.footprint.midX, rock.footprint.midY))
            }
            for (id, site) in fantasy.kingSites.sorted(by: { $0.key < $1.key }) {
                print(String(format: "placement-audit: yellow-king site for %@ at %.1f,%.1f", id, site.x, site.y))
            }
            let eldritch = fantasy.eldritchViolations(occupancy: staticPaths.occupancy, bounds: staticPaths.groundWorldBounds)
            for line in eldritch { print("placement-audit ELDRITCH: \(line)") }
            print("placement-audit: \(eldritch.count) eldritch site violations")
            fantasyViolations += eldritch.count
        }
        let total = propViolations + offSurface.count + carViolations + offStreet + civicViolations + fantasyViolations
            + poleViolations + poleSurface + missingPoles
            + CityVoxelTerrain.auditHills(staticPaths: staticPaths)
            + CanyonTerrain.auditPlacement(plots: scape.plots, terrain: staticPaths.canyon)
        print("placement-audit: total violations=\(total)")
        return total
    }

    private static func shamblerFocus(_ agents: [CityAgentFrame]) -> CGPoint? {
        agents.first { $0.state == .shambleZombie || $0.state == .mutateBurst }
            .map { IsoProjection.project($0.x, $0.y, $0.z + 0.5) }
    }

    private static func fantasyFocus(_ fantasy: CityFantasyFrame, kaiju: CityWorldDirector.KaijuPose,
                                     agents: [CityAgentFrame], showcase: CityFantasyShowcase?) -> CGPoint? {
        switch showcase {
        case .alien:
            if let landing = fantasy.alien?.landing {
                print("render-city: fantasy alien landing \(landing.center) inspecting \(landing.kind) at \(landing.target)")
            }
            return fantasy.alien.map { IsoProjection.project($0.landing.center.x, $0.landing.center.y, 3) }
        case .meteor:
            return fantasy.meteor.map {
                let trail = CityWorldDirector.meteorPosition(site: $0.site, fall: 0.88)
                return IsoProjection.project(trail.x, trail.y, trail.z)
            }
        case .zombies: return shamblerFocus(agents)
        case .kaijuBeam: return IsoProjection.project(kaiju.x, kaiju.y, 16)
        case .golemWard: return IsoProjection.project(fantasy.golem.center.x, fantasy.golem.center.y, 4)
        case .dragon: return fantasy.dragon.map { IsoProjection.project($0.x, $0.y, $0.z * 0.7) }
        case .cthulhu: return fantasy.cthulhu.map { IsoProjection.project($0.site.x, $0.site.y, 5) }
        case .yellowKing: return fantasy.yellowKing.map { IsoProjection.project($0.x, $0.y, CityVoxelEldritch.yellowSignLift * 0.6) }
        case .eldritch: let points = [
                fantasy.cthulhu.map { IsoProjection.project($0.site.x, $0.site.y, 5) },
                fantasy.yellowKing.map { IsoProjection.project($0.x, $0.y, 1.2) },
                IsoProjection.project(kaiju.x, kaiju.y, 10),
                IsoProjection.project(fantasy.golem.center.x, fantasy.golem.center.y, 3),
            ].compactMap { $0 }
            print("render-city: eldritch cast at \(points.map { "\(Int($0.x)),\(Int($0.y))" }.joined(separator: " "))")
            let xs = points.map(\.x), ys = points.map(\.y)
            return CGPoint(x: (xs.min()! + xs.max()!) / 2, y: (ys.min()! + ys.max()!) / 2)
        case nil: return nil
        }
    }

    /// Projected point over a mythic entity for `--city-hover-fantasy`.
    private static func fantasyHoverPoint(_ fantasy: CityFantasyFrame, agents: [CityAgentFrame], kind: CityFantasyKind) -> CGPoint? {
        switch kind {
        case .cthulhu:
            return fantasy.cthulhu.map {
                IsoProjection.project($0.site.x, $0.site.y, CityWaterline.surfaceZ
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

    /// `--city-healthy`: drained/unknown nodes return to service, the big
    /// GPU nodes run at half allocation, and the GPU queue is empty.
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

    private static func render(options: Options) throws {
        let previousPin = CityPalette.pinnedDayFraction
        CityPalette.pinnedDayFraction = options.dayFraction
        defer { CityPalette.pinnedDayFraction = previousPin }
        let paletteFrame = CityPalette.frame(date: options.date, demo: false)
        let sample = paletteFrame.sample

        var snapshot: ClusterSnapshot
        switch options.scenario {
        case "civic": snapshot = civicSnapshot(date: options.date)
        case "colby", "canyon": snapshot = colbySnapshot(date: options.date)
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
        if options.healthy { snapshot = healthySnapshot(snapshot) }
        if let node = options.drainNode ?? (options.fantasy == .zombies ? snapshot.nodes.first?.name : nil) {
            snapshot = try drainedSnapshot(snapshot, node: node)
        }
        if let seconds = options.jobElapsedSeconds { snapshot = withRunningElapsed(snapshot, seconds: seconds) }
        let scape = CityScape.build(snapshot: snapshot)
        let staticPaths = CitySceneStaticPaths(scape: scape)

        let accelerated = options.scenario == "decay" || options.scenario == "canyon"
        let director = CityWorldSimulation(durations: accelerated
            ? .init(weathered: 1, overgrown: 2, derelict: 3, reclaimed: 4) : .standard)
        let leadTime = options.preRoll > 0 ? options.preRoll : (options.arrivals == nil ? 10 : 3.5)
        let observedAt = options.date.addingTimeInterval(-leadTime)
        // The first poll precedes the capture. Future-dated samples are
        // correctly rejected by the live lifecycle ledger, even in a replay.
        snapshot.generatedAt = observedAt
        snapshot.telemetry?.sampledAt = observedAt
        if options.scenario == "shift" {
            // Stall detection requires three distinct, fresh device readings.
            for delay in [32.0, 16.0] {
                let instant = observedAt.addingTimeInterval(-delay)
                let earlier = shiftSnapshot(date: instant)
                director.reconcile(scape: scape, date: instant, reduceMotion: true, identity: options.identity,
                                   observation: .init(snapshot: earlier, telemetry: earlier.telemetry ?? .empty))
            }
        }
        if accelerated {
            for seconds in stride(from: 4, through: 1, by: -1) {
                let instant = observedAt.addingTimeInterval(-Double(seconds))
                let earlier = options.scenario == "decay" ? decaySnapshot(date: instant, used: seconds + 1, count: 8)
                    : colbySnapshot(date: instant)
                director.reconcile(scape: CityScape.build(snapshot: earlier), date: instant, reduceMotion: true,
                                   identity: options.identity,
                                   observation: .init(snapshot: earlier, telemetry: earlier.telemetry ?? .empty))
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
            director.reconcile(scape: CityScape.build(snapshot: before), date: before.generatedAt,
                               reduceMotion: false, identity: options.identity,
                               observation: WorldObservation(snapshot: before, telemetry: before.telemetry ?? .empty))
        }
        director.reconcile(scape: scape, date: observedAt, reduceMotion: false, identity: options.identity,
                           observation: WorldObservation(snapshot: snapshot, telemetry: snapshot.telemetry ?? .empty))
        let initialWeather = sample.night >= 0.3 ? options.nightWeather ?? options.weather : options.weather
        let moodOverride = initialWeather.tier.map { director.mood.withWeatherTier($0) }
        if options.fantasy == .eldritch { director.triggerUFOInvestigate(at: options.date.addingTimeInterval(-6)) }
        if options.preRoll > 0 || options.arrivals != nil {
            // Sample actual traffic ticks offline. Live wake never replays this interval.
            for tick in 0..<Int(ceil(leadTime * 12)) {
                _ = director.frame(scape: scape, staticPaths: staticPaths, date: observedAt.addingTimeInterval(Double(tick) / 12),
                                   band: .city, reduceMotion: false, moodOverride: moodOverride,
                                   sample: sample, fantasyShowcase: options.fantasy)
            }
        } else if options.scenario == "incidents" && options.fantasy == nil {
            // Sample the same simulation clock as the live view, including
            // the transition from the first alarm to the evacuation.
            for tick in 0..<16 {
                _ = director.frame(scape: scape, staticPaths: staticPaths, date: options.date.addingTimeInterval(Double(tick - 16) / 8),
                                   band: .city, reduceMotion: false, moodOverride: moodOverride, sample: sample)
            }
        } else if options.fantasy != nil {
            // Pre-roll the pinned vignette so walkers it startles or summons
            // are already hurrying away or gathered at the render moment.
            for lead in [-110.0, -75.0, -40.0, -20.0, -8.0] {
                _ = director.frame(scape: scape, staticPaths: staticPaths, date: options.date.addingTimeInterval(lead),
                                   band: .province, reduceMotion: false, moodOverride: moodOverride, sample: sample,
                                   fantasyShowcase: options.fantasy)
            }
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
        if let focusNode = options.focusNode {
            guard let plot = scape.plots.first(where: { $0.id == focusNode || $0.node.name == focusNode }) else {
                throw ArgumentError("No plot matches --city-focus \(focusNode)")
            }
            centerCamera(on: IsoProjection.project(plot.x + plot.w / 2, plot.y + plot.d / 2))
        }
        if options.focusPort {
            let pier = CityVoxelWaterfront.pivot
            let berth = CityVehicleSystem.ferryDock.mooring
            centerCamera(on: IsoProjection.project((pier.x + berth.x) / 2, (pier.y + berth.y) / 2))
        }
        if options.focusCamp, let camp = staticPaths.campgrounds.first {
            centerCamera(on: IsoProjection.project(camp.center.x, camp.center.y, 0))
        }
        if options.focusTitan {
            let center = CityVoxelTitan.center(in: staticPaths.groundWorldBounds, civicPlots: scape.plots.filter(\.isCivic))
            let bounds = CityVoxelTitan.resting.projectedBounds(at: IsoProjection.project(center.x, center.y, CityVoxelGolemTerrace.deckZ))
            centerCamera(on: CGPoint(x: bounds.midX, y: bounds.midY))
        }
        if options.focusBalloon || options.focusKaiju || options.focusUFO || options.focusFantasy {
            let frame = director.frame(scape: scape, staticPaths: staticPaths, date: options.date,
                                       band: .province, reduceMotion: false, moodOverride: moodOverride, sample: sample,
                                       fantasyShowcase: options.fantasy)
            if options.focusBalloon {
                let geometry = CityRenderer.balloonAnchor(model: frame.balloon, bounds: staticPaths.groundWorldBounds)
                centerCamera(on: IsoProjection.project(geometry.x, geometry.y, geometry.z))
            }
            if options.focusKaiju { centerCamera(on: IsoProjection.project(frame.kaiju.x, frame.kaiju.y, 8)) }
            if options.focusUFO {
                let event = frame.ufo
                centerCamera(on: IsoProjection.project(event.x, event.y, event.altitude * 0.45))
            }
            if options.focusFantasy, let point = fantasyFocus(frame.fantasy, kaiju: frame.kaiju, agents: frame.agents,
                                                              showcase: options.fantasy) {
                centerCamera(on: point)
            }
        }
        if let focus = options.focusActivity {
            // `kind` picks the first scene of that kind, `kind#n` the n-th (0-based).
            let parts = focus.split(separator: "#", maxSplits: 1)
            let kind = String(parts[0])
            let index = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
            let matches = scape.plots.compactMap { plot -> CityWorldDirector.ActivityScene? in
                guard let scene = staticPaths.placement.activities[plot.id],
                      "\(scene.kind)" == kind else { return nil }
                return scene
            }
            guard matches.indices.contains(index) else {
                throw ArgumentError("No scene matches --city-focus-activity \(focus) (\(matches.count) \(kind) scenes)")
            }
            let match = matches[index]
            centerCamera(on: IsoProjection.project(match.x, match.y, match.z + 0.7))
            print("render-city: focus-activity \(kind) at world(\(match.x), \(match.y))")
        }
        if let focus = options.focusTraffic {
            // `signal#n` centres the n-th signalled junction, `stop#n` the
            // n-th placed STOP post (0-based; `#n` defaults to 0).
            let parts = focus.split(separator: "#", maxSplits: 1)
            let kind = String(parts[0])
            let index = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
            let points: [CGPoint] = switch kind {
            case "signal": scape.trafficControl.controls.filter { $0.kind == .signal }.map(\.intersection.point)
            case "bridge": [CGPoint(x: CityBridge.deck.midX, y: CityBridge.deck.midY)]
            case "stop": staticPaths.placement.stopSigns.map(\.position)
            default: []
            }
            guard points.indices.contains(index) else {
                throw ArgumentError("Nothing matches --city-focus-traffic \(focus) (\(points.count) \(kind) targets)")
            }
            let point = points[index]
            centerCamera(on: IsoProjection.project(point.x, point.y, 0.6))
            var detail = ""
            if kind == "stop" { detail = " facing \(staticPaths.placement.stopSigns[index].facing)" }
            print("render-city: focus-traffic \(kind)#\(index) at world(\(point.x), \(point.y))\(detail)")
        }
        let band = ZoomBand(scale: camera.scale)
        var stages = director.effectiveStages(at: options.date)
        // State-comparison fixtures hold massing constant: only architectural
        // treatment changes, not job-progress-driven construction density.
        if ["allocated", "free", "drained", "unknown"].contains(options.scenario) {
            stages = Dictionary(uniqueKeysWithValues: scape.plots.map { ($0.id, 10) })
        }
        let construction = constructionTransitions(options: options, stages: stages, scape: scape)
        // The settled base renders the FROM stage while a transition runs;
        // the overlay owns the rising shells until it expires.
        for (plotID, transition) in construction { stages[plotID] = transition.fromStage }
        print(String(format: "render-city: titanWakeTarget=%.3f wakeAtRender=%.3f", director.titanWakeTarget, director.titanWake(at: options.date)))

        let renderer = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: false, densityStages: stages)

        let frame = director.frame(scape: scape, staticPaths: staticPaths, date: options.date,
                                   band: band, reduceMotion: false, construction: construction,
                                   moodOverride: moodOverride, lightningFlashOverride: initialWeather.lightningFlash,
                                   sample: sample, fantasyShowcase: options.fantasy)
        if ProcessInfo.processInfo.environment["CITY_PLACEMENT_AUDIT"] != nil {
            let haunted = director.mythicSignals(scape: scape, date: options.date, mood: moodOverride).hauntedPlotIDs
            auditPlacement(scape: scape, staticPaths: staticPaths, vehicles: frame.vehicles,
                           fantasy: director.fantasyLayout(scape: scape, staticPaths: staticPaths, haunted: haunted))
        }
        for kind in CityFantasyKind.allCases {
            if let text = frame.fantasy.reasonText(for: kind) { print("render-city: fantasy \(kind.rawValue) · \(text)") }
        }
        print("render-city: occupied rooms=\(frame.occupiedRooms.count) buildings=\(frame.buildingPlans.count)")
        if options.scenario == "shift" {
            for plot in scape.plots where plot.node.name == "n15" {
                let occupied = frame.occupiedRooms.count { $0.building.plotID == plot.id }
                let capacity = frame.buildingPlans.filter { $0.key.plotID == plot.id }
                    .values.reduce(0) { $0 + $1.operationalRooms.count }
                let stalled = frame.directives.telemetry[plot.id]?.isStalled == true
                print("render-city: \(plot.id) occupied=\(occupied)/\(capacity) stalled=\(stalled) center=\(plot.x + plot.w/2),\(plot.y + plot.d/2)")
            }
        }
        if accelerated {
            for plot in scape.plots {
                guard let site = director.sites[plot.id] else { continue }
                print("render-city: \(plot.id) \(site.abandonment) center=\(plot.x + plot.w/2),\(plot.y + plot.d/2),\(frame.sitePoses[plot.id]?.deckZ ?? 0)")
            }
        }
        if let id = options.focusAgent {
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
            print("render-city: \(agent.id) \(agent.state) at world(\(agent.x), \(agent.y), \(agent.z))")
        }
        if options.focusPort {
            print("render-city: port \(CityVoxelWaterfront.pivot) docked=\(frame.vehicles.ferry.isDocked) tempo=\(frame.riverTempo)")
            print("render-city: ferry \(frame.vehicles.ferry.worldPosition) rowboat anchor \(CityRenderer.rowboatWorldAnchor)")
            let seconds = options.date.timeIntervalSinceReferenceDate * frame.riverTempo
            for i in 0..<CityRenderer.riverDuckCount {
                let station = CityRenderer.duckStation(i, seconds: seconds, avoidance: frame.riverAvoidance)
                let p = CityRenderer.duckPosition(i, station: station, avoidance: frame.riverAvoidance)
                if !CityRiverLife.isNearBridge(x: p.x, y: p.y) { print("render-city: duck \(i) \(p)") }
            }
            if let leader = CityWorldDirector.birds(date: options.date, reduceMotion: false, active: frame.policy.birdsActive).first {
                print("render-city: flock \(leader.origin(in: staticPaths.groundWorldBounds)) z=\(leader.z)")
            }
        }
        if options.scenario == "incidents" {
            let residents = Dictionary(grouping: frame.agents, by: \.state)
            for state in AgentState.allCases {
                guard let agents = residents[state], let first = agents.first else { continue }
                print("render-city: \(state.rawValue) × \(agents.count), \(first.id) at \(first.x),\(first.y),\(first.z)")
            }
            for plot in scape.plots {
                if let tier = frame.directives.ruinTiers[plot.id] {
                    print("render-city: \(plot.id) \(tier) at (\(plot.x),\(plot.y)) size \(plot.w)x\(plot.d)")
                }
                if frame.directives.telemetry[plot.id]?.freeingSoonSeconds != nil,
                   let frontage = staticPaths.placement.telemetryFrontages[plot.id] {
                    print("render-city: \(plot.id) packing at \(frontage.staging)")
                }
            }
        }
        if let name = options.arrivals {
            for plot in scape.plots where plot.node.name == name {
                for car in frame.vehicles.commuteByPlotID[plot.id] ?? [] { print("render-city: \(car.id) at \(car.worldPosition)") }
            }
        }
        if let center = options.cameraCenter { centerCamera(on: center) }
        let cameraSnapshot = camera
        var hoverPoint = options.hover
        if let kind = options.hoverFantasy {
            guard let point = fantasyHoverPoint(frame.fantasy, agents: frame.agents, kind: kind) else {
                throw ArgumentError("No \(kind.rawValue) in this frame to hover over")
            }
            hoverPoint = cameraSnapshot.apply(point)
            print("render-city: hovering \(kind.rawValue) at \(hoverPoint!)")
        }
        let hitSink = hoverPoint == nil ? nil : CitySceneHitSink()
        let geometrySignature = CityScape.geometrySignature(of: snapshot)
        let plateBounds = CityBaseLayerPolicy.contentBounds(staticPaths: staticPaths)
        var plate: CityBaseFrame?
        func image(_ index: Int, _ count: Int) throws -> CGImage {
            let date = options.date.addingTimeInterval(Double(index) / Double(options.fps))
            if let end = options.endFraction {
                CityPalette.pinnedDayFraction = options.dayFraction + (end - options.dayFraction) * Double(index) / Double(max(1, count - 1))
            }
            let palette = CityPalette.frame(date: date, demo: false)
            let weather = palette.sample.night >= 0.3 ? options.nightWeather ?? options.weather : options.weather
            let state = index == 0 ? frame : director.frame(scape: scape, staticPaths: staticPaths, date: date,
                band: band, reduceMotion: false, construction: construction,
                moodOverride: weather.tier.map { director.mood.withWeatherTier($0) },
                lightningFlashOverride: weather.lightningFlash, sample: palette.sample, fantasyShowcase: options.fantasy)
            let key = CityBaseRenderKey.make(geometrySignature: geometrySignature, viewport: options.size,
                displayScale: options.renderScale, paletteBucket: palette.key, camera: cameraSnapshot, band: band,
                storm: state.mood.tier == .storm, content: plateBounds, roadConditionID: state.roadCondition?.id)
            if plate?.key != key {
                plate = CityGroundPlate.render(.init(scape: scape, staticPaths: staticPaths, sample: palette.sample,
                    key: key, cameraScale: cameraSnapshot.scale, roadCondition: state.roadCondition))
            }
            guard let plate, let output = composite(renderer, date: date, frame: state, sample: palette.sample,
                camera: cameraSnapshot, band: band, plate: plate, size: options.size, scale: options.renderScale,
                theme: options.theme, hover: hoverPoint, hitSink: hitSink) else {
                throw ArgumentError("Could not render frame \(index)")
            }
            return output
        }
        if options.video {
            try record(options, image: image)
            return
        }
        let bitmap = NSBitmapImageRep(cgImage: try image(0, 1))
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "CityRenderHarness", code: 2, userInfo: [NSLocalizedDescriptionKey: "PNG encoding failed"])
        }
        try data.write(to: URL(fileURLWithPath: options.outputPath), options: Data.WritingOptions.atomic)
        print("render-city: weather=\(options.weather.rawValue) scale=\(cameraSnapshot.scale) band=\(band)")
        if options.benchFrames > 0 {
            benchmarkFrames(options: options, renderer: CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: false,
                                       densityStages: stages, isInteracting: true),
                camera: cameraSnapshot, band: band, paletteFrame: paletteFrame, director: director, construction: construction,
                moodOverride: moodOverride, geometrySignature: geometrySignature, plateBounds: plateBounds)
        }
    }

    static func composite(_ renderer: CityRenderer, date: Date, frame: CityFrameState, sample: CityPalette.Sample,
                          camera: CityCamera, band: ZoomBand, plate: CityBaseFrame?, size: CGSize, scale: CGFloat,
                          theme: AppTheme = .graphite, hover: CGPoint? = nil, hitSink: CitySceneHitSink? = nil) -> CGImage? {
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
                context.draw(image, in: CityBaseLayerPolicy.destinationRect(tile: plate.projectedRect, camera: camera))
            }
            Canvas { context, size in
                renderer.drawLiveOverlay(context: &context, size: size, date: date, sample: sample,
                    palette: theme.palette, camera: camera, band: band, frame: frame, refreshState: .fresh,
                    hoverPoint: hover, selectedPlotID: nil, bubble: nil, hitSink: hitSink)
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

    /// Frame-cost benchmark (`--bench-frames N`): rasterizes N consecutive
    /// 60 Hz live-overlay frames while the camera pans like a drag, then N
    /// panned base-world frames, and prints median / p95 / max milliseconds.
    private static func benchmarkFrames(options: Options, renderer: CityRenderer, camera: CityCamera, band: ZoomBand,
        paletteFrame: CityPaletteFrame, director: CityWorldSimulation, construction: [String: CityWorldSimulation.DensityTransition],
        moodOverride: ClusterMood?, geometrySignature: String, plateBounds: CGRect) {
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
                let plateKey = CityBaseRenderKey.make(geometrySignature: geometrySignature, viewport: options.size,
                    displayScale: options.renderScale, paletteBucket: paletteFrame.key, camera: panned, band: band,
                    storm: (moodOverride ?? director.mood).tier == .storm, content: plateBounds,
                    roadConditionID: state.roadCondition?.id)
                plate = CityGroundPlate.render(CityGroundPlateRequest(scape: renderer.scape, staticPaths: renderer.staticPaths,
                        sample: paletteFrame.sample, key: plateKey, cameraScale: panned.scale, roadCondition: state.roadCondition))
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

    /// Builds the synthetic construction-transition map for
    /// `--city-construct <node|plot>[:from:to[@progress]]`: the named node
    /// or plot rises between the given stages, frozen at `progress`
    /// (default 0.55) through the transition animation.
    private static func constructionTransitions(options: Options, stages: [String: Int], scape: CityScape) -> [String: CityWorldSimulation.DensityTransition] {
        guard let spec = options.constructPlot else { return [:] }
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

    /// Sixteen-node stand-in for the live Colby atlas, exercising every tier,
    /// occupancy mode, job state, and the pending queue.
    static func demoSnapshot(reservingCivicNames: Bool = false, date: Date = .now) -> ClusterSnapshot {
        func gpuName(_ name: String) -> String {
            if reservingCivicNames, ["n3", "n4", "n9", "n12"].contains(name) { return "gpu-\(name)" }
            return name
        }

        func job(_ id: String, _ user: String, _ name: String, _ node: String, elapsed: Int, limit: Int) -> ClusterJob {
            ClusterJob(id: id, user: user, name: name, state: "RUNNING", elapsedSeconds: elapsed, limitSeconds: limit,
                remainingSeconds: limit - elapsed, nodeList: gpuName(node), reason: "")
        }
        func node(_ name: String, _ profile: String, _ gpuType: String, _ vram: Double, _ count: Int, _ used: Int, _ status: NodeStatus, _ state: String, _ label: String, _ jobs: [ClusterJob] = []) -> ClusterNode {
            ClusterNode(name: gpuName(name),
                gres: [GPUResource(gpuType: gpuType, profile: profile, vramGB: vram, count: count, used: used)], state: state,
                status: status, stateLabel: label, jobs: jobs)
        }

        let nodes: [ClusterNode] = [
            node("n1", "h200", "H200", 141, 8, 8, .busy, "ALLOCATED", "Allocated", [
                job("4821137", "avery", "forecast-rl", "n1", elapsed: 52_400, limit: 86_400),
                job("4821140", "akim12", "gpt2-sft", "n1", elapsed: 18_200, limit: 43_200),
                job("4821155", "mgarcia", "sweep-7b", "n1", elapsed: 71_000, limit: 86_400),
                job("4821161", "tchen", "eval-suite", "n1", elapsed: 3_600, limit: 7_200),
            ]),
            node("n2", "h200", "H200", 141, 8, 5, .partial, "MIXED", "Mixed", [
                job("4821201", "slee9", "pretrain-13b", "n2", elapsed: 61_300, limit: 172_800),
                job("4821202", "avery", "kalshi-ppo", "n2", elapsed: 9_100, limit: 28_800),
            ]),
            node("n3", "rtxpro6000", "RTX PRO 6000", 96, 4, 4, .busy, "ALLOCATED", "Allocated", [
                job("4821310", "jpatel", "sdxl-lora", "n3", elapsed: 12_900, limit: 21_600),
                job("4821311", "mgarcia", "whisper-ft", "n3", elapsed: 30_100, limit: 43_200),
            ]),
            node("n4", "rtxpro6000", "RTX PRO 6000", 96, 4, 0, .idle, "IDLE", "Idle"),
            node("n5", "a100", "A100", 80, 4, 4, .busy, "ALLOCATED", "Allocated", [
                job("4821407", "nguyen", "llama-dpo", "n5", elapsed: 78_800, limit: 86_400),
                job("4821408", "akim12", "reward-model", "n5", elapsed: 5_400, limit: 10_800),
                job("4821412", "fbaker", "rm-bench", "n5", elapsed: 45_000, limit: 64_800),
            ]),
            node("n6", "a100", "A100", 80, 4, 2, .partial, "MIXED", "Mixed", [
                job("4821450", "tchen", "vit-train", "n6", elapsed: 25_200, limit: 50_400),
            ]),
            node("n7", "a100", "A100", 80, 4, 0, .idle, "IDLE", "Idle"),
            node("n8", "a100", "A100", 80, 4, 0, .drain, "DRAIN", "Draining"),
            node("n9", "l40s", "L40S", 48, 6, 6, .busy, "ALLOCATED", "Allocated", [
                job("4821518", "jpatel", "video-diff", "n9", elapsed: 14_700, limit: 36_000),
                job("4821519", "slee9", "clip-finetune", "n9", elapsed: 8_200, limit: 14_400),
            ]),
            node("n10", "l40s", "L40S", 48, 6, 3, .partial, "MIXED", "Mixed", [
                job("4821555", "mgarcia", "tts-train", "n10", elapsed: 19_900, limit: 28_800),
            ]),
            node("n11", "l40s", "L40S", 48, 6, 0, .idle, "IDLE", "Idle"),
            node("n12", "l4", "L4", 24, 4, 1, .partial, "MIXED", "Mixed", [
                job("4821602", "nguyen", "onnx-export", "n12", elapsed: 2_700, limit: 7_200),
            ]),
            node("n13", "l4", "L4", 24, 4, 0, .idle, "IDLE", "Idle"),
            node("n14", "mig", "MIG 1g.20gb", 20, 7, 5, .partial, "MIXED", "Mixed", [
                job("4821651", "fbaker", "infer-batch", "n14", elapsed: 11_300, limit: 21_600),
                job("4821652", "akim12", "emb-index", "n14", elapsed: 6_100, limit: 10_800),
            ]),
            node("n15", "mig", "MIG 1g.20gb", 20, 7, 0, .idle, "IDLE", "Idle"),
            node("n16", "h200", "H200", 141, 8, 8, .busy, "ALLOCATED", "Allocated", [
                job("4821701", "avery", "forecast-rl-2", "n16", elapsed: 80_300, limit: 86_400),
                job("4821704", "jpatel", "grpo-large", "n16", elapsed: 33_900, limit: 57_600),
            ]),
        ]
        let pending = [
            PendingJob(id: "4821801", user: "tchen", name: "optuna-sweep", reason: "Resources", limitSeconds: 57_600),
            PendingJob(id: "4821802", user: "mgarcia", name: "data-parallel", reason: "Resources", limitSeconds: 86_400),
            PendingJob(id: "4821803", user: "slee9", name: "rl-tune", reason: "Priority", limitSeconds: 43_200),
            PendingJob(id: "4821804", user: "nguyen", name: "eval-hold", reason: "Dependency", limitSeconds: 14_400),
        ]
        return ClusterSnapshot(generatedAt: date, nodes: nodes, pending: pending)
    }

    /// Colby's production topology: seven GPU nodes (16 GPUs) and 21 CPU-only
    /// nodes, with a believable mid-afternoon load. Art-direction renders use
    /// this so composition is judged against the real cluster's proportions,
    /// not the 16-node demo city.
    static func colbySnapshot(date: Date = .now) -> ClusterSnapshot {
        func job(_ id: Int, _ user: String, _ name: String, _ node: String, elapsed: Int, limit: Int,
            gpus: Int? = nil, cpus: Int, memGB: Int, partition: String? = nil) -> ClusterJob {
            ClusterJob(id: String(id), user: user, name: name, state: "RUNNING",
                elapsedSeconds: elapsed, limitSeconds: limit, remainingSeconds: limit - elapsed, nodeList: node, reason: "",
                gpuRequests: gpus.map { [JobGPURequest(type: nil, count: $0)] },
                partition: partition, cpus: cpus, memoryMB: memGB * 1_024)
        }
        func gpu(_ name: String, _ tier: GPUTier, _ vram: Double, _ count: Int, _ used: Int,
            cores: (Int, Int), memMB: (Int, Int), _ jobs: [ClusterJob] = []) -> ClusterNode {
            let status: NodeStatus = used == 0 ? .idle : (used == count && cores.0 == cores.1 ? .busy : .partial)
            return ClusterNode(name: name,
                gres: [GPUResource(gpuType: tier.shortLabel, profile: tier.rawValue, vramGB: vram, count: count, used: used)],
                state: used == 0 ? "IDLE" : "MIXED", status: status, stateLabel: used == 0 ? "Idle" : "Mixed", jobs: jobs,
                cpu: SchedulerAllocation(total: cores.1, allocated: cores.0),
                memoryMB: SchedulerAllocation(total: memMB.1, allocated: memMB.0))
        }
        let nodes = [
            gpu("n1", .a100, 80, 2, 2, cores: (20, 64), memMB: (237_568, 1_000_000), [
                job(87_102, "tmoran28", "esm-fold", "n1", elapsed: 41_200, limit: 86_400, gpus: 1, cpus: 12, memGB: 128),
                job(87_161, "akim27", "ppo-atari", "n1", elapsed: 9_700, limit: 43_200, gpus: 1, cpus: 8, memGB: 104),
            ]),
            gpu("n2", .l40s, 48, 2, 2, cores: (16, 64), memMB: (184_320, 1_000_000), [
                job(87_090, "jdiaz27", "sdxl-lora", "n2", elapsed: 61_300, limit: 172_800, gpus: 2, cpus: 16, memGB: 180),
            ]),
            gpu("n7", .l4, 24, 1, 1, cores: (4, 64), memMB: (32_768, 360_000), [
                job(87_230, "slsang29", "lc_p1", "n7", elapsed: 2_100, limit: 21_600, gpus: 1, cpus: 4, memGB: 32),
            ]),
            gpu("n8", .l4, 24, 1, 0, cores: (0, 64), memMB: (0, 360_000)),
            gpu("n10", .a100, 80, 2, 1, cores: (12, 32), memMB: (49_152, 62_000), [
                job(87_234, "slsang29", "lc_p1", "n10", elapsed: 794, limit: 21_600, gpus: 1, cpus: 12, memGB: 48),
            ]),
            gpu("n15", .h200, 141, 4, 4, cores: (24, 64), memMB: (262_144, 750_000), [
                job(86_847, "qzhou29", "n15_lrb_dmg", "n15", elapsed: 17_900, limit: 28_800, gpus: 4, cpus: 24, memGB: 256),
            ]),
            gpu("n16", .rtxpro6000, 96, 4, 4, cores: (48, 64), memMB: (262_144, 375_000), [
                job(87_011, "qzhou29", "h3-worker-a", "n16", elapsed: 52_400, limit: 86_400, gpus: 1, cpus: 12, memGB: 64),
                job(87_012, "qzhou29", "h3-worker-b", "n16", elapsed: 52_380, limit: 86_400, gpus: 1, cpus: 12, memGB: 64),
                job(87_140, "mweiss26", "nerf-campus", "n16", elapsed: 23_000, limit: 57_600, gpus: 1, cpus: 12, memGB: 64),
                job(87_188, "akim27", "vit-probe", "n16", elapsed: 6_100, limit: 14_400, gpus: 1, cpus: 12, memGB: 64),
            ]),
        ]

        // (name, cores, RAM GiB, allocated cores, allocated RAM GiB, status)
        let cpuTable: [(String, Int, Int, Int, Int, NodeStatus)] = [
            ("n3", 128, 512, 128, 430, .busy), ("n4", 128, 512, 96, 388, .partial),
            ("n5", 128, 512, 40, 120, .partial), ("n6", 128, 512, 0, 0, .idle),
            ("n9", 64, 256, 64, 249, .busy), ("n11", 64, 256, 32, 96, .partial),
            ("n12", 64, 256, 48, 180, .partial), ("n13", 64, 256, 0, 0, .idle),
            ("n14", 64, 256, 8, 16, .partial), ("n17", 64, 256, 0, 0, .drain),
            ("n18", 64, 256, 64, 200, .busy), ("n19", 64, 256, 20, 64, .partial),
            ("n20", 32, 128, 32, 110, .busy), ("n21", 32, 128, 0, 0, .idle),
            ("n22", 32, 128, 16, 48, .partial), ("n23", 32, 128, 0, 0, .idle),
            ("n24", 32, 128, 28, 96, .partial), ("n25", 32, 128, 4, 8, .partial),
            ("n26", 32, 128, 0, 0, .idle), ("n27", 32, 128, 12, 30, .partial),
            ("n28", 32, 128, 0, 0, .unknown),
        ]
        let cpuUsers = ["dlopez27", "rpatel26", "hnguyen28", "cbrooks27", "qzhou29", "eokafor26"]
        let cpuNames = ["blast-nr", "gromacs-md", "bootstrap", "align-reads", "corpus-clean", "mcmc-chain"]
        var jobID = 87_300
        let cpuNodes = cpuTable.enumerated().map { index, row -> ClusterNode in
            let (name, cores, ram, usedCores, usedRAM, status) = row
            var jobs: [ClusterJob] = []
            if usedCores > 0 {
                let parts = usedCores >= 48 ? 3 : (usedCores >= 16 ? 2 : 1)
                for part in 0..<parts {
                    jobID += 1
                    let pick = (index * 3 + part * 5) % cpuUsers.count
                    let limit = [14_400, 43_200, 86_400, 172_800][(index + part) % 4]
                    jobs.append(job(jobID, cpuUsers[pick], cpuNames[(index + part * 2) % cpuNames.count], name,
                        elapsed: limit * (2 + (index + part) % 7) / 10, limit: limit,
                        cpus: max(1, usedCores / parts), memGB: max(1, usedRAM / parts), partition: "normal"
                    ))
                }
            }
            let known = status != .unknown
            let label: String
            switch status {
            case .idle: label = "Idle"
            case .partial: label = "Mixed"
            case .busy: label = "Allocated"
            case .drain: label = "Draining"
            case .unknown: label = "Unknown"
            }
            return ClusterNode(name: name, gres: [], state: label.uppercased(), status: status, stateLabel: label, jobs: jobs,
                cpu: known ? SchedulerAllocation(total: cores, allocated: usedCores) : nil,
                memoryMB: known ? SchedulerAllocation(total: ram * 1_024, allocated: usedRAM * 1_024) : nil,
                kind: .cpu, partitions: ["normal"])
        }

        func waiting(_ id: Int, _ user: String, _ name: String, _ reason: String, _ limit: Int,
            gpus: Int? = nil, cpus: Int? = nil, memGB: Int? = nil) -> PendingJob {
            PendingJob(id: String(id), user: user, name: name, reason: reason, limitSeconds: limit,
                gpuRequests: gpus.map { [JobGPURequest(type: nil, count: $0)] },
                partition: gpus == nil ? "normal" : "gpu", cpus: cpus, memoryMB: memGB.map { $0 * 1_024 })
        }
        let pending = [
            waiting(84_976, "qzhou29", "p3_i3_intra", "Dependency", 100_800, gpus: 2, cpus: 16),
            waiting(84_977, "qzhou29", "p3_i3_merl", "Dependency", 100_800, gpus: 2, cpus: 16),
            waiting(86_848, "qzhou29", "n15_lrb_cage", "Dependency", 28_800, gpus: 4, cpus: 24),
            waiting(86_857, "slsang29", "lc_p1", "Resources", 21_600, gpus: 1, cpus: 4),
            waiting(86_858, "slsang29", "lc_p1", "Resources", 21_600, gpus: 1, cpus: 4),
            waiting(86_859, "slsang29", "lc_p2", "Priority", 21_600, gpus: 1, cpus: 4),
            waiting(87_240, "tmoran28", "esm-fold-xl", "Resources", 86_400, gpus: 2, cpus: 16),
            waiting(87_251, "mweiss26", "nerf-quad", "Priority", 57_600, gpus: 1, cpus: 8),
            waiting(87_260, "jdiaz27", "flux-ft", "Priority", 172_800, gpus: 2, cpus: 16),
        ]
        let cpuPending = [
            waiting(87_401, "dlopez27", "blast-nt", "ReqNodeNotAvail", 72_000, cpus: 64, memGB: 240),
            waiting(87_402, "qzhou29", "decode-records", "Priority", 7_200, cpus: 12, memGB: 32),
            waiting(87_407, "hnguyen28", "bootstrap-2k", "Resources", 43_200, cpus: 128, memGB: 400),
        ]

        func devices(_ name: String, _ count: Int, util: [Double], memory: Double, total: Double, watts: Double, temp: Double) -> GPUNodeTelemetry {
            GPUNodeTelemetry(name: name, devices: (0..<count).map { index in
                GPUDeviceTelemetry(index: index, name: name, utilizationPercent: util[index % util.count],
                    memoryUsedMiB: memory, memoryTotalMiB: total, powerDrawWatts: watts, temperatureCelsius: temp + Double(index))
            })
        }
        var snapshot = ClusterSnapshot(generatedAt: date, nodes: nodes, pending: pending)
        snapshot.cpuNodes = cpuNodes
        snapshot.cpuPending = cpuPending
        snapshot.jobsScope = "cluster_queue"
        snapshot.telemetry = GPUTelemetrySnapshot(sampledAt: date.addingTimeInterval(-12), nodes: [
            "n15": devices("n15", 4, util: [97, 94, 99, 91], memory: 118_400, total: 144_384, watts: 512, temp: 71),
            "n16": devices("n16", 4, util: [88, 86, 62, 41], memory: 61_200, total: 98_304, watts: 268, temp: 64),
            "n1": devices("n1", 2, util: [93, 77], memory: 52_900, total: 81_920, watts: 244, temp: 66),
            "n2": devices("n2", 2, util: [84, 81], memory: 39_800, total: 46_068, watts: 231, temp: 68),
            "n10": devices("n10", 2, util: [72, 0], memory: 24_600, total: 81_920, watts: 131, temp: 52),
            "n7": devices("n7", 1, util: [55], memory: 9_800, total: 23_034, watts: 48, temp: 49),
            "n8": devices("n8", 1, util: [0], memory: 310, total: 23_034, watts: 16, temp: 33),
        ])
        return snapshot
    }

    /// Hold hardware, job age and capacity constant across four different loads.
    static func shiftSnapshot(date: Date) -> ClusterSnapshot {
        var snapshot = colbySnapshot(date: date)
        let host = snapshot.nodes.firstIndex { $0.name == "n15" }!
        let devices = [2.0, 18, 72, 99].enumerated().map { index, load in
            GPUDeviceTelemetry(index: index, name: "H200", utilizationPercent: load,
                               memoryUsedMiB: 1_400 * load, memoryTotalMiB: 144_384)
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

    static func civicSnapshot(date: Date = .now) -> ClusterSnapshot {
        var snapshot = demoSnapshot(reservingCivicNames: true, date: date)
        let jobs = [
            ClusterJob(id: "4821971", user: "qzhou29", name: "structure-index", state: "RUNNING",
                       elapsedSeconds: 600, limitSeconds: 3_600, remainingSeconds: 3_000, nodeList: "n4", reason: "",
                       partition: "normal", cpus: 24, memoryMB: 131_072),
            ClusterJob(id: "4821972", user: "akim12", name: "merge-shards", state: "RUNNING",
                       elapsedSeconds: 1_900, limitSeconds: 7_200, remainingSeconds: 5_300, nodeList: "n4", reason: "",
                       partition: "normal", cpus: 8, memoryMB: 65_536),
        ]
        snapshot.cpuNodes = [
            ClusterNode(name: "n3", gres: [], state: "IDLE", status: .idle, stateLabel: "Idle", jobs: [],
                        cpu: SchedulerAllocation(total: 128, allocated: 0),
                        memoryMB: SchedulerAllocation(total: 524_288, allocated: 0), kind: .cpu, partitions: ["normal"]),
            ClusterNode(name: "n4", gres: [], state: "MIXED", status: .partial, stateLabel: "Mixed", jobs: jobs,
                        cpu: SchedulerAllocation(total: 64, allocated: 32),
                        memoryMB: SchedulerAllocation(total: 262_144, allocated: 249_037), kind: .cpu, partitions: ["normal"]),
            ClusterNode(name: "n9", gres: [], state: "DRAIN", status: .drain, stateLabel: "Draining", jobs: [],
                        cpu: SchedulerAllocation(total: 32, allocated: 0),
                        memoryMB: SchedulerAllocation(total: 131_072, allocated: 0), kind: .cpu, partitions: ["normal"]),
            ClusterNode(name: "n12", gres: [], state: "UNKNOWN", status: .unknown, stateLabel: "Unknown", jobs: [],
                        kind: .cpu, partitions: ["debug"]),
        ]
        snapshot.cpuPending = [
            PendingJob(id: "4821973", user: "dlopez27", name: "batch-index", reason: "ReqNodeNotAvail",
                       limitSeconds: 72_000, partition: "normal", cpus: 24, memoryMB: 65_536),
            PendingJob(id: "4821974", user: "qzhou29", name: "decode-records", reason: "Priority",
                       limitSeconds: 7_200, partition: "debug", cpus: 12),
        ]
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

/// Release frame-cost benchmark for one named scenario.
///
/// ```
/// Colby GPU Cluster --bench-city <scenario> --bench-out <dir> [--bench-frames 30] [--bench-warmup 5]
/// ```
///
/// Each scenario runs in its own process so the first frame is genuinely
/// cold (empty voxel and shade caches). A frame is the live app's
/// main-thread work: simulation tick, backdrop, retained plate blit and the
/// live overlay, rasterized through `ImageRenderer` like the scene's
/// canvases. The ground plate renders off-main in the app, so its cost is
/// reported separately. Writes `<dir>/<scenario>.png` (cold frame),
/// `<dir>/<scenario>-last.png` and `<dir>/<scenario>.json`.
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
        let geometrySignature = CityScape.geometrySignature(of: snapshot)
        let content = CityBaseLayerPolicy.contentBounds(staticPaths: staticPaths)
        let storm = scenario.weather == .storm
        let roadCondition = director.roadCondition(scape: scape, staticPaths: staticPaths)

        func plateKey(_ camera: CityCamera) -> CityBaseRenderKey {
            CityBaseRenderKey.make(geometrySignature: geometrySignature, viewport: size,
                                   displayScale: displayScale, paletteBucket: paletteFrame.key, camera: camera,
                                   band: band, storm: storm, content: content, roadConditionID: roadCondition?.id)
        }
        func renderPlate(_ camera: CityCamera) -> (CityBaseFrame?, Double) {
            let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            let plate = CityGroundPlate.render(CityGroundPlateRequest(
                scape: scape, staticPaths: staticPaths, sample: sample, key: plateKey(camera), cameraScale: camera.scale,
                roadCondition: roadCondition
            ))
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

        func writePNG(_ image: CGImage?, _ name: String) throws {
            guard let image, let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                throw ArgumentError(message: "\(name): no image")
            }
            try data.write(to: directory.appendingPathComponent(name), options: .atomic)
        }

        // Cold: the plate raster (off-main in the app), then the first frame.
        _ = CityFrameProfiler.drain()
        var (plate, plateColdMs) = renderPlate(camera)
        let cold = frame(at: date, camera: camera, plate: plate)
        let coldPhases = CityFrameProfiler.drain()
        try writePNG(cold.image, "\(scenario.name).png")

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
                let desired = plateKey(panned)
                let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: panned, viewport: size)
                if CityBaseLayerPolicy.needsRequest(displayed: displayedKey, desired: desired, visible: visible, scale: panned.scale) {
                    let rendered = renderPlate(panned)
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
        try writePNG(lastImage, "\(scenario.name)-last.png")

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

// MARK: - Phase timing

/// Opt-in per-phase wall-clock accounting for the offline frame benchmark
/// (`--bench-city`). Disabled in the app, where every probe is one branch.
/// Phases may nest (voxel shading runs inside the depth draw); each one is
/// reported inclusively.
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
