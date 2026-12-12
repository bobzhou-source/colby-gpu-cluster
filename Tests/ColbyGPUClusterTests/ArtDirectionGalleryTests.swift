import AppKit
import SwiftUI
import XCTest
@testable import ColbyGPUCluster

/// Art-direction gallery: renders the production diorama and the real
/// `MenuBarPanel` against Colby's 7 GPU + 21 CPU topology. Skipped unless
/// `CGC_GALLERY_DIR` names an output directory.
@MainActor
final class ArtDirectionGalleryTests: XCTestCase {
    private let date = Date(timeIntervalSinceReferenceDate: 700_000_000)
    private let dayparts: [(Double, String)] = [(0.50, "noon"), (0.75, "golden"), (0.0, "night")]

    private func galleryDirectory() throws -> URL {
        guard let directory = ProcessInfo.processInfo.environment["CGC_GALLERY_DIR"] else {
            throw XCTSkip("Set CGC_GALLERY_DIR to write the art-direction gallery.")
        }
        let url = URL(fileURLWithPath: directory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func test_dioramaGallery() throws {
        let directory = try galleryDirectory()
        let snapshot = CityRenderHarness.colbySnapshot(date: date)
        let scape = CityScape.build(snapshot: snapshot)
        let staticPaths = CitySceneStaticPaths(scape: scape)
        let size = CGSize(width: 920, height: 720)
        let province = CityCamera.fitting(
            worldScreenBounds: CitySceneView.framedWorldBounds(scape: scape, staticPaths: staticPaths),
            in: size, margin: 24, labelInset: 30
        )
        func centered(on name: String, scale: CGFloat) throws -> CityCamera {
            let plot = try XCTUnwrap(scape.plots.first { $0.node.name == name })
            let center = IsoProjection.project(plot.x + plot.w / 2, plot.y + plot.d / 2)
            return CityCamera(scale: scale, translation: CGSize(
                width: size.width / 2 - center.x * scale, height: size.height / 2 - center.y * scale
            ))
        }
        let cameras: [(String, CityCamera)] = [
            ("province", province),
            ("city-gpu", try centered(on: "n15", scale: 1.8)),
            ("city-works", try centered(on: "n12", scale: 1.8)),
            ("street-gpu", try centered(on: "n16", scale: 4)),
            ("street-works", try centered(on: "n4", scale: 4)),
        ]
        for (name, camera) in cameras {
            let band = ZoomBand(scale: camera.scale)
            let director = CityWorldSimulation()
            director.reconcile(scape: scape, date: date.addingTimeInterval(-10), reduceMotion: false, telemetry: snapshot.telemetry ?? .empty, pending: snapshot.gpuPending, cpuPending: snapshot.allCPUPending)
            var renderer = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: false)
            renderer.densityStages = director.effectiveStages(at: date)
            let load = ClusterVitals.build(scape: scape, pendingCount: snapshot.gpuPending.count).allocationFraction
            for (time, label) in dayparts {
                let sample = CityPalette.sample(t: time)
                let frameDate = Calendar.current.startOfDay(for: date).addingTimeInterval(time * 86_400)
                let scene = renderer
                let content = ZStack {
                    Canvas { context, canvasSize in
                        scene.drawBackdrop(
                            context: &context,
                            size: canvasSize,
                            sample: sample,
                            date: frameDate,
                            allocationFraction: load
                        )
                    }
                    Canvas { context, canvasSize in
                        scene.drawBaseWorld(context: &context, size: canvasSize, sample: sample, camera: camera, band: band)
                    }
                    Canvas { context, canvasSize in
                        scene.drawLiveOverlay(
                            context: &context, size: canvasSize, date: frameDate, sample: sample,
                            palette: AppTheme.graphite.palette, camera: camera, band: band, frame: director.frame(scape: scene.scape, staticPaths: scene.staticPaths,
                                                 date: frameDate, band: band, reduceMotion: scene.reduceMotion),
                            refreshState: .fresh,
                            hoverPoint: nil, hoveredPlotID: nil, selectedPlotID: nil, bubble: nil
                        )
                    }
                }
                let imageRenderer = ImageRenderer(content: content.frame(width: size.width, height: size.height))
                imageRenderer.scale = 2
                let image = try XCTUnwrap(imageRenderer.cgImage)
                let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                try data.write(to: directory.appending(path: "diorama-\(name)-\(label).png"))
            }
        }

        // Zoomed-in close-up animation pairs (t=0.0s and t=0.35s) for Wave 6 verification
        let noonSample = CityPalette.sample(t: 0.50)
        let baseNoon = Calendar.current.startOfDay(for: date).addingTimeInterval(0.50 * 86_400)
        let load = ClusterVitals.build(scape: scape, pendingCount: snapshot.gpuPending.count).allocationFraction
        func renderCloseup(name: String, camera: CityCamera, director: CityWorldSimulation) throws {
            let band = ZoomBand(scale: camera.scale)
            var closeRenderer = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: false)
            closeRenderer.densityStages = director.effectiveStages(at: baseNoon)
            for (dt, tag) in [(0.0, "t000"), (0.35, "t035")] {
                let frameDate = baseNoon.addingTimeInterval(dt)
                let scene = closeRenderer
                let content = ZStack {
                    Canvas { context, canvasSize in
                        scene.drawBackdrop(context: &context, size: canvasSize, sample: noonSample, date: frameDate, allocationFraction: load)
                    }
                    Canvas { context, canvasSize in
                        scene.drawBaseWorld(context: &context, size: canvasSize, sample: noonSample, camera: camera, band: band)
                    }
                    Canvas { context, canvasSize in
                        scene.drawLiveOverlay(
                            context: &context, size: canvasSize, date: frameDate, sample: noonSample,
                            palette: AppTheme.graphite.palette, camera: camera, band: band, frame: director.frame(scape: scene.scape, staticPaths: scene.staticPaths,
                                                 date: frameDate, band: band, reduceMotion: scene.reduceMotion),
                            refreshState: .fresh,
                            hoverPoint: nil, hoveredPlotID: nil, selectedPlotID: nil, bubble: nil
                        )
                    }
                }
                let imageRenderer = ImageRenderer(content: content.frame(width: size.width, height: size.height))
                imageRenderer.scale = 2
                let image = try XCTUnwrap(imageRenderer.cgImage)
                let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                try data.write(to: directory.appending(path: "closeup-\(name)-\(tag).png"))
            }
        }

        if let picnicPlot = scape.plots.first(where: { plot in
            plot.mode != .closed && staticPaths.placement.activities[plot.id]?.kind == .picnic
        }) {
            let scene = try XCTUnwrap(staticPaths.placement.activities[picnicPlot.id])
            let center = IsoProjection.project(scene.x, scene.y, scene.z + 0.3)
            let cam = CityCamera(scale: 4.8, translation: CGSize(width: size.width / 2 - center.x * 4.8, height: size.height / 2 - center.y * 4.8))
            let closeDir = CityWorldSimulation()
            closeDir.reconcile(scape: scape, date: baseNoon.addingTimeInterval(-5), reduceMotion: false, telemetry: snapshot.telemetry ?? .empty, pending: snapshot.gpuPending, cpuPending: snapshot.allCPUPending)
            _ = closeDir.agentSystem(scape: scape, staticPaths: staticPaths)
            closeDir.triggerCorgiJoy(plotID: picnicPlot.id, at: baseNoon)
            try renderCloseup(name: "picnic", camera: cam, director: closeDir)
        }
        if let plaza = scape.plazas.first {
            let center = IsoProjection.project(plaza.x, plaza.y, 0.4)
            let cam = CityCamera(scale: 4.5, translation: CGSize(width: size.width / 2 - center.x * 4.5, height: size.height / 2 - center.y * 4.5))
            let closeDir = CityWorldSimulation()
            closeDir.reconcile(scape: scape, date: baseNoon.addingTimeInterval(-5), reduceMotion: false, telemetry: snapshot.telemetry ?? .empty, pending: snapshot.gpuPending, cpuPending: snapshot.allCPUPending)
            try renderCloseup(name: "plaza", camera: cam, director: closeDir)
        }
        if let assemblyIsland = scape.plots.first(where: {
            CityRenderer.civicIslandSpriteKey(for: $0, spriteAtlas: .shared) == "island.assembly"
        }) {
            let center = IsoProjection.project(assemblyIsland.x + assemblyIsland.w * 0.55, assemblyIsland.y + assemblyIsland.d * 0.55, 0.8)
            let cam = CityCamera(scale: 3.6, translation: CGSize(width: size.width / 2 - center.x * 3.6, height: size.height / 2 - center.y * 3.6))
            let closeDir = CityWorldSimulation()
            closeDir.reconcile(scape: scape, date: baseNoon.addingTimeInterval(-5), reduceMotion: false, telemetry: snapshot.telemetry ?? .empty, pending: snapshot.gpuPending, cpuPending: snapshot.allCPUPending)
            try renderCloseup(name: "waterfall", camera: cam, director: closeDir)
        }
    }

    func test_panelGallery() async throws {
        let directory = try galleryDirectory()
        let defaults = UserDefaults.standard
        let keys = [
            "panelViewMode", "dataSourceKind", "queueLaneScope", ClusterIdentity.preferenceKey, "hubSocketPath",
            "dioramaShowsRoute",
        ]
        let saved = keys.map { ($0, defaults.object(forKey: $0)) }
        let previousPin = CityPalette.pinnedDayFraction
        WindowVisibilityState.captureOverride = true
        defer {
            for (key, value) in saved { defaults.set(value, forKey: key) }
            CityPalette.pinnedDayFraction = previousPin
            WindowVisibilityState.captureOverride = nil
        }
        defaults.set(ClusterSourceKind.hubSocket.rawValue, forKey: "dataSourceKind")
        defaults.set(ClusterSourceDefaults.hubSocketPath, forKey: "hubSocketPath")
        defaults.set("qzhou29", forKey: ClusterIdentity.preferenceKey)
        // These plates show the diorama by itself; `test_routerGallery` shows it with a route staked out.
        defaults.set(false, forKey: "dioramaShowsRoute")

        let snapshot = CityRenderHarness.colbySnapshot(date: .now)
        let store = ClusterStore(
            fetchSnapshot: { _ in snapshot },
            streamSnapshots: { _ in AsyncThrowingStream { _ in } }
        )
        await store.refresh(source: .hubSocket(path: ClusterSourceDefaults.hubSocketPath))
        XCTAssertNil(store.errorMessage)
        let scape = CityScape.build(snapshot: snapshot)
        func plotID(_ node: String) -> String? {
            let id = scape.plots.first(where: { $0.node.name == node })?.id
            XCTAssertNotNil(id, "fixture is missing \(node)")
            return id
        }

        struct Shot {
            let name: String
            let mode: String
            var scope = "gpu"
            var selection: String?
            var theme = AppTheme.graphite
            var dayFraction = 0.5
            var source = ClusterSourceKind.hubSocket
        }
        // The Router tab reads a fixed ranking, never the developer's live hub.
        let routing = try JSONDecoder().decode(RouterState.self, from: Data(RouterModelsTests.wrappedState.utf8))
        let leases = try JSONDecoder().decode(HarnessLeaseStatus.self, from: Data(RouterModelsTests.leaseStatus.utf8))
        let board = try JSONDecoder().decode(BoardBrief.self, from: Data(RouterModelsTests.boardBrief.utf8))
        let routerFeeds = RouterStore.Feeds(router: { _, _ in routing }, leases: { _ in leases }, board: { _ in board })
        var shots = [
            Shot(name: "panel-diorama-noon", mode: "diorama"),
            Shot(name: "panel-diorama-golden", mode: "diorama", dayFraction: 0.75),
            Shot(name: "panel-diorama-night", mode: "diorama", dayFraction: 0),
            Shot(name: "panel-inspector-gpu", mode: "diorama", selection: plotID("n16")),
            Shot(name: "panel-inspector-gpu-own", mode: "diorama", selection: plotID("n15"), dayFraction: 0.75),
            Shot(name: "panel-inspector-cpu", mode: "diorama", selection: plotID("n12"), dayFraction: 0),
            Shot(name: "panel-nodes", mode: "nodes"),
            Shot(name: "panel-queue-gpu", mode: "queue"),
            Shot(name: "panel-queue-cpu", mode: "queue", scope: "cpu"),
            Shot(name: "panel-router", mode: "router"),
            Shot(name: "panel-router-off-hub", mode: "router", source: .statusPage),
        ]
        for theme in AppTheme.allCases where theme != .graphite {
            shots.append(Shot(name: "panel-diorama-\(theme.rawValue)", mode: "diorama", theme: theme))
            shots.append(Shot(name: "panel-nodes-\(theme.rawValue)", mode: "nodes", theme: theme))
            shots.append(Shot(name: "panel-inspector-\(theme.rawValue)", mode: "diorama", selection: plotID("n16"), theme: theme))
            shots.append(Shot(name: "panel-router-\(theme.rawValue)", mode: "router", theme: theme))
        }

        for shot in shots {
            defaults.set(shot.mode, forKey: "panelViewMode")
            defaults.set(shot.source.rawValue, forKey: "dataSourceKind")
            defaults.set(shot.scope, forKey: "queueLaneScope")
            CityPalette.pinnedDayFraction = shot.dayFraction
            let window = NSWindow(
                contentRect: NSRect(x: 80, y: 80, width: 460, height: 600),
                styleMask: .borderless, backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: shot.theme == .system ? .aqua : .darkAqua)
            let view = NSHostingView(rootView: MenuBarPanel(
                store: store, themeOverride: shot.theme, initialSelection: shot.selection,
                routerStore: RouterStore(feeds: routerFeeds)
            ))
            window.contentView = view
            window.orderFrontRegardless()
            try await Task.sleep(for: .seconds(shot.mode == "diorama" ? 4 : 2))
            view.layoutSubtreeIfNeeded()
            window.display()
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: directory.appending(path: "\(shot.name).png"))
            window.close()
        }
    }

    /// The Router as a picture: one race plate per situation it has to
    /// explain, and the same answer staked out on the diorama.
    func test_routerGallery() async throws {
        let directory = try galleryDirectory()
        let defaults = UserDefaults.standard
        let keys = [
            "panelViewMode", "dataSourceKind", "hubSocketPath", ClusterIdentity.preferenceKey, "dioramaShowsRoute",
            "routerShowsLedger", "routerMinVRAMGB", "routerDurationMinutes", "routerRole", "routerGPUs",
            "routerHostMemoryGB", "routerCheckpointable",
        ]
        let saved = keys.map { ($0, defaults.object(forKey: $0)) }
        let previousPin = CityPalette.pinnedDayFraction
        WindowVisibilityState.captureOverride = true
        defer {
            for (key, value) in saved { defaults.set(value, forKey: key) }
            CityPalette.pinnedDayFraction = previousPin
            WindowVisibilityState.captureOverride = nil
        }
        defaults.set(ClusterSourceKind.hubSocket.rawValue, forKey: "dataSourceKind")
        defaults.set(ClusterSourceDefaults.hubSocketPath, forKey: "hubSocketPath")
        defaults.set("qzhou29", forKey: ClusterIdentity.preferenceKey)
        defaults.set(true, forKey: "dioramaShowsRoute")
        CityPalette.pinnedDayFraction = 0.5

        let snapshot = CityRenderHarness.colbySnapshot(date: .now)
        let store = ClusterStore(
            fetchSnapshot: { _ in snapshot },
            streamSnapshots: { _ in AsyncThrowingStream { _ in } }
        )
        await store.refresh(source: .hubSocket(path: ClusterSourceDefaults.hubSocketPath))
        XCTAssertNil(store.errorMessage)
        let leases = try JSONDecoder().decode(HarnessLeaseStatus.self, from: Data(RouterModelsTests.leaseStatus.utf8))
        let board = try JSONDecoder().decode(BoardBrief.self, from: Data(RouterModelsTests.boardBrief.utf8))

        struct Shot {
            let name: String
            let fixture: RouterFixture
            var mode = "router"
            var ledger = false
        }
        var shots = RouterFixture.all.map { Shot(name: "router-\($0.name)", fixture: $0) }
        shots.append(Shot(name: "router-congested-ledger", fixture: .congested, ledger: true))
        shots.append(Shot(name: "route-diorama-race", fixture: .race, mode: "diorama"))
        shots.append(Shot(name: "route-diorama-backfill", fixture: .backfill, mode: "diorama"))

        for (theme, label) in [(AppTheme.graphite, "graphite"), (AppTheme.system, "paper")] {
            for shot in shots {
                let query = shot.fixture.query
                let routing = try shot.fixture.state()
                defaults.set(shot.mode, forKey: "panelViewMode")
                defaults.set(shot.ledger, forKey: "routerShowsLedger")
                defaults.set(query.minVRAMGB, forKey: "routerMinVRAMGB")
                defaults.set(query.durationMinutes, forKey: "routerDurationMinutes")
                defaults.set(query.role.rawValue, forKey: "routerRole")
                defaults.set(query.gpus, forKey: "routerGPUs")
                defaults.set(query.hostMemoryGB ?? 0, forKey: "routerHostMemoryGB")
                defaults.set(query.checkpointable, forKey: "routerCheckpointable")
                let window = NSWindow(
                    contentRect: NSRect(x: 80, y: 80, width: 460, height: 600),
                    styleMask: .borderless, backing: .buffered, defer: false
                )
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: theme == .system ? .aqua : .darkAqua)
                let view = NSHostingView(rootView: MenuBarPanel(
                    store: store, themeOverride: theme,
                    routerStore: RouterStore(feeds: RouterStore.Feeds(
                        router: { _, _ in routing }, leases: { _ in leases }, board: { _ in board }
                    ))
                ))
                window.contentView = view
                window.orderFrontRegardless()
                try await Task.sleep(for: .seconds(shot.mode == "diorama" ? 4 : 2))
                view.layoutSubtreeIfNeeded()
                window.display()
                let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try data.write(to: directory.appending(path: "\(shot.name)-\(label).png"))
                window.close()
            }
        }

        // The route at drafting size, free of the panel's chrome.
        let scape = CityScape.build(snapshot: snapshot)
        let staticPaths = CitySceneStaticPaths(scape: scape)
        let size = CGSize(width: 920, height: 720)
        let camera = CityCamera.fitting(
            worldScreenBounds: CitySceneView.framedWorldBounds(scape: scape, staticPaths: staticPaths),
            in: size, margin: 24, labelInset: 30
        )
        let band = ZoomBand(scale: camera.scale)
        let director = CityWorldSimulation()
        director.reconcile(scape: scape, date: date.addingTimeInterval(-10), reduceMotion: false, telemetry: snapshot.telemetry ?? .empty, pending: snapshot.gpuPending, cpuPending: snapshot.allCPUPending)
        var renderer = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: false)
        renderer.densityStages = director.effectiveStages(at: date)
        let sample = CityPalette.sample(t: 0.5)
        let frameDate = Calendar.current.startOfDay(for: date).addingTimeInterval(0.5 * 86_400)
        for fixture in [RouterFixture.race, .backfill] {
            let route = try XCTUnwrap(CityRoute(race: try fixture.race(), query: fixture.query))
            let scene = renderer
            let content = ZStack {
                Canvas { context, canvasSize in
                    scene.drawBackdrop(context: &context, size: canvasSize, sample: sample)
                }
                Canvas { context, canvasSize in
                    scene.drawBaseWorld(context: &context, size: canvasSize, sample: sample, camera: camera, band: band)
                }
                Canvas { context, canvasSize in
                    scene.drawLiveOverlay(
                        context: &context, size: canvasSize, date: frameDate, sample: sample,
                        palette: AppTheme.graphite.palette, camera: camera, band: band, frame: director.frame(scape: scene.scape, staticPaths: scene.staticPaths,
                                             date: frameDate, band: band, reduceMotion: scene.reduceMotion),
                        refreshState: .fresh,
                        hoverPoint: nil, hoveredPlotID: nil, selectedPlotID: nil, bubble: nil, route: route
                    )
                }
            }
            let imageRenderer = ImageRenderer(content: content.frame(width: size.width, height: size.height))
            imageRenderer.scale = 2
            let image = try XCTUnwrap(imageRenderer.cgImage)
            let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            try data.write(to: directory.appending(path: "diorama-route-\(fixture.name).png"))
        }
    }
}
