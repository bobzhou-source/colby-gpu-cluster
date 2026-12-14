import AppKit
import SwiftUI

/// Release frame-cost benchmark for one named scenario.
///
/// ```
/// Colby GPU Cluster --bench-city <scenario> --bench-out <dir> [--bench-frames 30] [--bench-warmup 5]
/// ```
///
/// Each scenario runs in its own process so the first frame is genuinely
/// cold (empty voxel, sprite and shade caches). A frame is the live app's
/// main-thread work: simulation tick, backdrop, retained plate blit and the
/// live overlay, rasterized through `ImageRenderer` like the scene's
/// canvases. The ground plate renders off-main in the app, so its cost is
/// reported separately. Writes `<dir>/<scenario>.png` (cold frame),
/// `<dir>/<scenario>-last.png` and `<dir>/<scenario>.json`.
@MainActor
enum CityRenderBenchmark {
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
        func value(_ key: String) -> String? {
            args.firstIndex(of: key).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
        }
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
        func percentile(_ p: Double) -> Double {
            sorted[min(count - 1, max(0, Int(ceil(Double(count) * p)) - 1))]
        }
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
        for (phase, ms) in phases where ms > 0 {
            result[phase.label] = ms / Double(max(1, frames))
        }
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

        var camera = CityCamera.fitting(
            worldScreenBounds: CitySceneView.framedWorldBounds(scape: scape, staticPaths: staticPaths),
            in: size, margin: 24, labelInset: 30
        )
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
                                    densityStages: stages, renderStyle: .voxel, isInteracting: scenario.interacting)
        let geometrySignature = CityScape.geometrySignature(of: snapshot)
        let content = CityBaseLayerPolicy.contentBounds(staticPaths: staticPaths)
        let storm = scenario.weather == .storm
        let roadCondition = director.roadCondition(scape: scape, staticPaths: staticPaths)

        func plateKey(_ camera: CityCamera) -> CityBaseRenderKey {
            CityBaseRenderKey.make(scape: scape, geometrySignature: geometrySignature, stages: [:], viewport: size,
                                   displayScale: displayScale, paletteBucket: paletteFrame.key, camera: camera,
                                   band: band, storm: storm, content: content, renderStyle: .voxel,
                                   roadConditionID: roadCondition?.id)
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
                                       moodOverride: moodOverride, sample: sample,
                                       fantasyShowcase: scenario.fantasy, sky: sky)
            CityFrameProfiler.stop(.sim, simStart)
            let view = ZStack {
                Canvas { context, size in
                    let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: size)
                    guard !CityBaseLayerPolicy.hidesBackdrop(plate: plate, visible: visible, paths: staticPaths) else { return }
                    let start = CityFrameProfiler.start()
                    renderer.drawBackdrop(
                        context: &context, size: size, sample: sample, date: frameDate,
                        tier: moodOverride.tier, wind: moodOverride.wind,
                        cloudTravel: state.cloudTravel,
                        shootingStars: sky.stars, omens: sky.omens
                    )
                    CityFrameProfiler.stop(.backdrop, start)
                }
                Canvas { context, _ in
                    guard let plate else { return }
                    let exact = CityBaseLayerPolicy.samplesOneToOne(
                        pixelScale: plate.pixelScale, cameraScale: camera.scale, displayScale: displayScale
                    )
                    let image = context.resolve(Image(decorative: plate.image, scale: 1).interpolation(exact ? .none : .medium))
                    context.draw(image, in: CityBaseLayerPolicy.destinationRect(tile: plate.projectedRect, camera: camera))
                }
                Canvas { context, size in
                    renderer.drawLiveOverlay(
                        context: &context, size: size, date: frameDate, sample: sample,
                        palette: AppTheme.graphite.palette, camera: camera, band: band, frame: state,
                        refreshState: .fresh, hoverPoint: nil, selectedPlotID: nil, bubble: nil
                    )
                }
            }
            .frame(width: size.width, height: size.height)
            .environment(\.displayScale, displayScale)
            let imageRenderer = ImageRenderer(content: view)
            imageRenderer.scale = displayScale
            let image = imageRenderer.cgImage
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
                if CityBaseLayerPolicy.needsRequest(displayed: displayedKey, desired: desired, visible: visible,
                                                    scale: panned.scale) {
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
@MainActor
enum CityFrameProfiler {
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

    @inline(__always)
    static func start() -> UInt64 {
        isEnabled ? clock_gettime_nsec_np(CLOCK_UPTIME_RAW) : 0
    }

    @inline(__always)
    static func stop(_ phase: Phase, _ start: UInt64) {
        guard isEnabled else { return }
        nanos[phase.rawValue] &+= clock_gettime_nsec_np(CLOCK_UPTIME_RAW) &- start
    }

    /// Milliseconds accumulated per phase since the last drain; resets them.
    static func drain() -> [Phase: Double] {
        var result: [Phase: Double] = [:]
        for phase in Phase.allCases {
            result[phase] = Double(nanos[phase.rawValue]) / 1_000_000
        }
        nanos = [UInt64](repeating: 0, count: Phase.allCases.count)
        return result
    }
}
