import SwiftUI
import VoxelEngine
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityReactivityHitTests: XCTestCase {
    func testDeviceCardsShowOnlyTheirOwnJobsAndFitBesideThePicker() throws {
        let scape = SmallCity.scape, frame = SmallCity.frame
        let first = try XCTUnwrap(CityWhyText.text(for: .plot("n1-gpu1"), frame: frame, scape: scape, band: .city))
        let second = try XCTUnwrap(CityWhyText.text(for: .plot("n1-gpu2"), frame: frame, scape: scape, band: .city))
        for part in ["train-cats", "alice", "42m left", "17% util", "52°C"] {
            XCTAssertTrue(first.contains(part), first)
        }
        XCTAssertTrue(second.contains("91% util"), second)
        XCTAssertTrue(second.contains("78°C"), second)
        XCTAssertFalse(second.contains("52°C"), second)
        XCTAssertTrue(first.contains("Estimated placement"), first)
        XCTAssertTrue(second.contains("Host only"), second)
        XCTAssertFalse(second.contains("train-cats"), second)
        XCTAssertFalse(second.contains("alice"), second)
        XCTAssertNil(CityWhyText.text(for: .plot("missing"), frame: frame, scape: scape, band: .city))
        let text = first
        let rows = text.components(separatedBy: "\n")
        XCTAssertLessThanOrEqual(rows.count, 9)
        XCTAssertTrue(text.hasPrefix("n1 · GPU 1/2 · Allocated"), text)
        XCTAssertTrue(rows.contains("17% util · 52°C · 10/141 GB VRAM · 57/700 W"), text)
        XCTAssertTrue(rows.contains("24h · 11 jobs · 3 users · 35.9h · 1.8h idle"), text)
        XCTAssertTrue(rows.contains("7d · 105 jobs · 3 users · 210.0h · 4.6h idle"), text)
        XCTAssertTrue(rows.contains { $0.hasPrefix("Queue · ") }, text)
        XCTAssertTrue(rows.last?.hasPrefix("Last job · ") == true, text)
        XCTAssertFalse(text.contains("not collected"))
        XCTAssertFalse(text.contains("% VRAM"))
        let picker = CGRect(x: 526, y: 340, width: 104, height: 26)
        let plate = try XCTUnwrap(CityTooltipLayout.plate(anchoredAt: .init(x: 620, y: 385),
            canvasSize: .init(width: 640, height: 400), avoiding: [picker]) { width in
                XCTAssertLessThanOrEqual(width, 300)
                return CGSize(width: width, height: 140)
            })
        XCTAssertFalse(plate.intersects(picker))
    }

    func testOverviewFitsEveryPlotAndTheGolemWithoutTheTerrainApron() {
        let paths = SmallCity.paths, scape = SmallCity.scape
        let size = CGSize(width: 1200, height: 800)
        let camera = CitySceneView.fitCamera(to: paths.framedWorldBounds, in: size)
        let viewport = CGRect(origin: .zero, size: size)
        for plot in scape.plots {
            for corner in IsoProjection.corners(plot.footprint) {
                XCTAssertTrue(viewport.contains(camera.apply(corner)), plot.id)
            }
        }
        let titan = CityVoxelTitan.center(in: paths.groundWorldBounds, civicPlots: scape.plots.filter(\.isCivic))
        for corner in IsoProjection.corners(CityVoxelTitan.resting.worldBox(at: titan).footprint) {
            XCTAssertTrue(viewport.contains(camera.apply(corner)))
        }
        XCTAssertLessThan(paths.framedWorldBounds.width, paths.projectedGroundBounds.width)
    }

    func testLeaseNamePrefersTheOperatorLabelThenRunningWorkThenAShortIdentifier() throws {
        let node = try XCTUnwrap(SmallCity.observation.snapshot.nodes.first)
        let idle = ClusterNode(name: "n1", gres: node.gres, state: "IDLE", status: .idle, stateLabel: "Idle", jobs: [])
        let id = "lease-c2d9fb069f1549f2b2ee7dd9016a3d91"
        func line(_ host: ClusterNode, label: String? = nil) -> String {
            CityWhyText.leaseLine(.init(id: id, jobLabel: label, purpose: nil, owner: "alice", state: "held"), node: host)
        }
        for (title, expected) in [(line(node, label: "fine-tune"), "fine-tune"), (line(node), "train-cats"), (line(idle), "Lease c2d9fb06")] {
            XCTAssertTrue(title.contains(expected), title)
            XCTAssertTrue(title.contains("alice") && title.contains("held"), title)
            XCTAssertFalse(title.contains("9f1549f2"), title)
        }
    }

    func testIdleH200sKeepTheirHardwareSkylineAndOnlyReconstructionCutsItBack() throws {
        let host = ClusterNode(name: "n15", gpuType: "H200", profile: "h200", vramGB: 141, gpuCount: 4,
                               state: "IDLE", status: .idle, stateLabel: "Idle", jobs: [])
        let city = CityScape.build(snapshot: .init(generatedAt: SmallCity.now, nodes: [host], pending: []))
        XCTAssertEqual(city.plots.count, 4)
        for plot in city.plots {
            let standing = BuildingPlan.plans(for: plot, ruin: nil)
            XCTAssertEqual(standing.count, 10, plot.id)
            XCTAssertTrue(standing.allSatisfy { $0.pavilion?.complete == true && $0.look.state == .free })
            let rebuilding = BuildingPlan.plans(for: plot, ruin: nil, reusing: standing, condition: .init(progress: 2))
            let roof = try XCTUnwrap(standing.compactMap { $0.pavilion?.height }.max())
            XCTAssertLessThan(try XCTUnwrap(rebuilding.compactMap { $0.pavilion?.height }.max()), roof)
            XCTAssertTrue(rebuilding.allSatisfy { $0.pavilion?.complete != true })
        }
    }

    func testWinterSnowSettlesOnColdPodiumsAndMeadowButMeltsInHotCells() throws {
        let scape = SmallCity.scape, paths = SmallCity.paths
        var state = WorldState(field: WorldField(scape: scape, paths: paths))
        let cold = try XCTUnwrap(state.field.ordinal["n1-gpu1"])
        let hot = try XCTUnwrap(state.field.ordinal["n1-gpu2"])
        for i in state.field.plot.indices where state.field.plot[i] == hot { state.field.heat[i] = 255 }
        state.sky.atmosphere.dayOfYear = 354
        state.sky.atmosphere.tempC = -8
        state.settleSnow()
        XCTAssertGreaterThan(state.field.plotSnow[Int(cold)], 10)
        XCTAssertEqual(state.field.plotSnow[Int(hot)], 0)
        let titan = CityVoxelTitan.center(in: paths.groundWorldBounds, civicPlots: scape.plots.filter(\.isCivic))
        let meadow = CityVoxelTitan.resting.worldBox(at: titan).footprint.cityCenter
        let index = try XCTUnwrap(state.field.index(meadow))
        XCTAssertGreaterThan(Double(state.field.surfaceSnow(at: meadow, grade: .clear)), 0.8)
        state.field.snow[index] = 0
        XCTAssertEqual(state.field.surfaceSnow(at: meadow, grade: state.sky.atmosphere.grade), 0)
    }
}

@MainActor
final class CityLightingTests: XCTestCase {
    func testFrameTargetAndCampusHourAreIndependentOfHostClockZone() throws {
        let wall = try XCTUnwrap(ISO8601Parsing.date("2026-03-08T06:59:59Z"))
        let frame = FrameTime(target: 201, mediaNow: 200, wallNow: wall)
        XCTAssertEqual(frame.date, wall + 1)
        XCTAssertEqual(WorldSky.hour(at: wall), 2 - 1.0 / 3600, accuracy: 1e-8)
        XCTAssertEqual(WorldSky.hour(at: frame.date), 3, accuracy: 1e-8)
        var clock = WorldClock(), elapsed = 0.0
        clock.advance(to: wall, paused: false) { _, _ in XCTFail("No prior frame") }
        clock.advance(to: wall + 90, paused: false, coalescingWake: true) { step, _ in elapsed += step.tickDuration }
        XCTAssertEqual(elapsed, 90)
        let blend = Curve.lag(0.5 as Double, 6)
        XCTAssertEqual(Curve.lag(1 as Double, 6), 1 - (1 - blend) * (1 - blend), accuracy: 1e-12)
    }
    func testDepthPreservesExplicitOverridesAndPhysicalSupports() {
        let box = CityWorldBox(x: 3, y: 4, w: 6, d: 8, z1: 20)
        let support = CGPoint(x: 5, y: 5)
        let ground = CitySceneEntity(box: box, support: support)
        let smoke = IsoProjection.sortKey(x: support.x, y: support.y, z: 20)
        XCTAssertEqual(ground.sortKey, 10)
        XCTAssertGreaterThan(smoke, box.centroidKey)
        XCTAssertEqual(CitySceneEntity(sortKey: smoke, box: box, support: support).sortKey, smoke)
        XCTAssertEqual(CitySceneEntity(box: box).sortKey, 14)
        let lifted = box.offsetBy(dx: 0, dy: 0, dz: 7)
        XCTAssertEqual(CitySceneEntity(box: lifted).sortKey, IsoProjection.sortKey(x: 6, y: 8, z: 7))
        XCTAssertEqual(CitySceneEntity(box: lifted, support: support).sortKey, IsoProjection.sortKey(support, z: 7))
        XCTAssertEqual(lifted.projectedBounds.minY, box.projectedBounds.minY - 7 * IsoProjection.fz, accuracy: 1e-8)
        XCTAssertEqual(IsoProjection.socket(.zero, scale: 1, at: support), support)
    }
    func testNightKeepsAmbientAndLocalLightUnderTheMoon() {
        let lighting = CityLighting.sample(palette: CityPalette.sample(t: 0))

        XCTAssertGreaterThan(lighting.directionalIntensity, 0)
        XCTAssertEqual(lighting.shadowOpacity, 0)
        XCTAssertGreaterThan(lighting.contactOpacity, 0)
        XCTAssertGreaterThan(lighting.ambientIntensity, 0)
        XCTAssertGreaterThan(lighting.localLightIntensity, 0.9)
    }

    func testMiddayCastsAShorterButStrongerShadowThanLowSun() {
        let noon = CityLighting.sample(palette: CityPalette.sample(t: 0.5))
        let lowSun = CityLighting.sample(palette: CityPalette.sample(t: 0.72))
        let middayCast = noon.displacement(height: 10)
        let eveningCast = lowSun.displacement(height: 10)

        XCTAssertGreaterThan(hypot(middayCast.width, middayCast.height), 0)
        XCTAssertLessThan(hypot(middayCast.width, middayCast.height), hypot(eveningCast.width, eveningCast.height))
        XCTAssertGreaterThan(noon.shadowOpacity, lowSun.shadowOpacity)
        XCTAssertGreaterThan(lowSun.shadowOpacity, 0)
    }

    func testMorningAndAfternoonCastTowardOppositeSidesOfTheScreen() {
        let morning = CityLighting.sample(palette: CityPalette.sample(t: 0.34))
        let afternoon = CityLighting.sample(palette: CityPalette.sample(t: 0.73))

        let origin = IsoProjection.project(0, 0)
        let morningTip = IsoProjection.project(
            CGFloat(morning.shadowOffset.width),
            CGFloat(morning.shadowOffset.height)
        )
        let afternoonTip = IsoProjection.project(
            CGFloat(afternoon.shadowOffset.width),
            CGFloat(afternoon.shadowOffset.height)
        )
        XCTAssertLessThan(morningTip.x - origin.x, 0)
        XCTAssertGreaterThan(afternoonTip.x - origin.x, 0)
        XCTAssertLessThan(morningTip.y - origin.y, 0)
        XCTAssertLessThan(afternoonTip.y - origin.y, 0)
    }

    func testStormDimsAmbientAndDirectLightWithoutMovingItsSource() {
        for t in [0.0, 0.25, 0.3, 0.5, 0.7, 0.75, 0.9] {
            let palette = CityPalette.sample(t: t)
            let clear = CityLighting.sample(palette: palette)
            let storm = CityLighting.sample(palette: palette, grade: Grade(o: 11, w: 3, s: 0, k: 0, d: 0, f: 0))
            XCTAssertEqual(storm.orbit, clear.orbit, "t=\(t)")
            XCTAssertLessThan(storm.ambientIntensity, clear.ambientIntensity, "t=\(t)")
            XCTAssertLessThan(storm.directionalIntensity, clear.directionalIntensity, "t=\(t)")
        }
    }
}

final class CityCameraTests: XCTestCase {
    func testApplyAndInvertRoundTripPoints() {
        let camera = CityCamera(scale: 2.75, translation: CGSize(width: -48.5, height: 93.25))
        let points = [CGPoint(x: 0, y: 0), CGPoint(x: -40, y: 8.5), CGPoint(x: 312.75, y: -17.25)]
        for point in points {
            let roundTripped = camera.invert(camera.apply(point))
            XCTAssertEqual(roundTripped.x, point.x, accuracy: 1e-9)
            XCTAssertEqual(roundTripped.y, point.y, accuracy: 1e-9)
        }
    }

    func testZoomKeepsWorldPointUnderAnchorFixed() {
        var camera = CityCamera(scale: 1.25, translation: CGSize(width: 34, height: -12))
        let anchor = CGPoint(x: 180, y: 270)
        let worldPoint = camera.invert(anchor)
        camera.zoom(by: 2.4, anchor: anchor)
        XCTAssertEqual(camera.apply(worldPoint).x, anchor.x, accuracy: 1e-9)
        XCTAssertEqual(camera.apply(worldPoint).y, anchor.y, accuracy: 1e-9)
        XCTAssertEqual(camera.scale, 3, accuracy: 1e-9)
    }

    func testZoomClampsScaleToDeclaredRange() {
        var camera = CityCamera(scale: 1, translation: .zero)
        let anchor = CGPoint(x: 150, y: 200)
        camera.zoom(by: 100, anchor: anchor)
        XCTAssertEqual(camera.scale, CityCamera.scaleRange.upperBound, accuracy: 1e-9)
        camera.zoom(by: 0.0001, anchor: anchor)
        XCTAssertEqual(camera.scale, CityCamera.scaleRange.lowerBound, accuracy: 1e-9)
    }

    func testClampTranslationLeavesAtLeastOneFifthOfWorldBoundsVisible() {
        var camera = CityCamera(scale: 1, translation: CGSize(width: -10_000, height: 10_000))
        let worldBounds = CGRect(x: 100, y: 80, width: 300, height: 200)
        let viewport = CGSize(width: 500, height: 400)
        camera.clampTranslation(worldScreenBounds: worldBounds, viewport: viewport)
        let transformed = transformedRect(worldBounds, by: camera)
        let visible = transformed.intersection(CGRect(origin: .zero, size: viewport))
        XCTAssertGreaterThanOrEqual(visible.width, worldBounds.width * 0.2 - 1e-4)
        XCTAssertGreaterThanOrEqual(visible.height, worldBounds.height * 0.2 - 1e-4)
    }

    func testZoomBandUsesExactProvinceCityAndStreetBoundaries() {
        XCTAssertEqual(ZoomBand(scale: 0.6), .province)
        XCTAssertEqual(ZoomBand(scale: 1.199_999), .province)
        XCTAssertEqual(ZoomBand(scale: 1.2), .city)
        XCTAssertEqual(ZoomBand(scale: 2.599_999), .city)
        XCTAssertEqual(ZoomBand(scale: 2.6), .street)
        XCTAssertEqual(ZoomBand(scale: 8), .street)
    }

    func testZoomBandNextUsesProvinceCityHysteresis() {
        XCTAssertEqual(ZoomBand.next(from: .province, scale: 1.2), .city)
        XCTAssertEqual(ZoomBand.next(from: .city, scale: 1.15), .city)
        XCTAssertEqual(ZoomBand.next(from: .city, scale: 1.079_999), .province)
    }

    func testZoomBandNextUsesCityStreetHysteresis() {
        XCTAssertEqual(ZoomBand.next(from: .city, scale: 2.6), .street)
        XCTAssertEqual(ZoomBand.next(from: .street, scale: 2.45), .street)
        XCTAssertEqual(ZoomBand.next(from: .street, scale: 2.349_999), .city)
    }

    func testFittingCameraContainsMetropolisHighRiseRoofInsideViewportMargin() throws {
        let plot = CityPlot(
            node: ClusterNode(
                name: "metropolis-highrise",
                gpuType: "H200",
                profile: "h200",
                vramGB: 141,
                gpuCount: 1,
                state: "idle",
                status: .idle,
                stateLabel: "idle",
                jobs: []
            ),
            gpuIndex: 0,
            gpuCount: 1,
            x: 0,
            y: 0,
            w: 30,
            d: 20,
            mode: .lit,
            buildings: [
                BuildingSpec(ox: 0, oy: 0, bw: 4, bd: 4, h: 14, crackSeed: false, facade: RGB(r: 100, g: 100, b: 100)),
            ],
            hasCrane: false
        )
        let building = try XCTUnwrap(plot.buildings.first)
        XCTAssertGreaterThan(building.h, 10, "fixture must model a metropolis high-rise roof")
        let roof = CityVoxelBuildings.worldBounds(plot: plot, building: building)
        let roofCorners = [
            IsoProjection.project(roof.minX, roof.minY, roof.maxZ),
            IsoProjection.project(roof.maxX, roof.minY, roof.maxZ),
            IsoProjection.project(roof.minX, roof.maxY, roof.maxZ),
            IsoProjection.project(roof.maxX, roof.maxY, roof.maxZ),
        ]
        let worldBounds = plot.screenBounds()
        XCTAssertTrue(
            roofCorners.allSatisfy(worldBounds.contains),
            "screen bounds must contain the generated building roof"
        )

        let viewport = CGSize(width: 500, height: 680)
        let margin: CGFloat = 24
        let camera = CityCamera.fitting(worldScreenBounds: worldBounds, in: viewport, margin: margin)
        let allowed = CGRect(origin: .zero, size: viewport).insetBy(dx: margin, dy: margin)
        XCTAssertTrue(
            roofCorners.map(camera.apply).allSatisfy(allowed.contains),
            "fitting camera must keep the generated building roof inside the viewport margin"
        )
    }

    func testAnchorInvariantZoomRemainsTrueWhenScaleIsClamped() {
        var camera = CityCamera(scale: 13.9, translation: CGSize(width: 24, height: -51))
        let anchor = CGPoint(x: 212, y: 144)
        let worldAtAnchor = camera.invert(anchor)

        camera.zoom(by: 3, anchor: anchor)

        XCTAssertEqual(camera.scale, 14, accuracy: 1e-9)
        XCTAssertEqual(camera.apply(worldAtAnchor).x, anchor.x, accuracy: 1e-9)
        XCTAssertEqual(camera.apply(worldAtAnchor).y, anchor.y, accuracy: 1e-9)
    }

    func testFirstZoomInFromBelowFloorUsesFittedScaleBeforeEnteringControlRange() {
        let viewport = CGSize(width: 500, height: 680)
        let fitted = CityCamera.fitting(
            worldScreenBounds: CGRect(x: 0, y: 0, width: 1_000, height: 1_000),
            in: viewport,
            margin: 24
        )
        XCTAssertLessThan(fitted.scale, CityCamera.scaleRange.lowerBound)
        var camera = fitted
        let anchor = CGPoint(x: viewport.width / 2, y: viewport.height / 2)
        let worldAtAnchor = camera.invert(anchor)

        camera.zoom(by: 1.1, anchor: anchor)

        XCTAssertEqual(camera.scale, fitted.scale * 1.1, accuracy: 1e-9)
        XCTAssertLessThan(camera.scale, CityCamera.scaleRange.lowerBound)
        XCTAssertEqual(camera.apply(worldAtAnchor).x, anchor.x, accuracy: 1e-9)
        XCTAssertEqual(camera.apply(worldAtAnchor).y, anchor.y, accuracy: 1e-9)
    }

    func testFittingWithNoUsableSpanRetainsFinitePositiveScaleAndTranslation() {
        let camera = CityCamera.fitting(
            worldScreenBounds: CGRect(x: -40, y: 20, width: 120, height: 80),
            in: CGSize(width: 100, height: 80),
            margin: 60
        )

        XCTAssertTrue(camera.scale.isFinite)
        XCTAssertGreaterThan(camera.scale, 0)
        XCTAssertTrue(camera.translation.width.isFinite)
        XCTAssertTrue(camera.translation.height.isFinite)
    }

    func testFittingWithLabelInsetReservesScreenRoomBelowTheContent() {
        let viewport = CGSize(width: 920, height: 720)
        let bounds = CGRect(x: 0, y: 0, width: 1_000, height: 1_000)
        let margin: CGFloat = 24
        let labelInset: CGFloat = 30
        let plain = CityCamera.fitting(worldScreenBounds: bounds, in: viewport, margin: margin)
        let biased = CityCamera.fitting(worldScreenBounds: bounds, in: viewport, margin: margin, labelInset: labelInset)

        let biasedBottom = biased.apply(CGPoint(x: bounds.midX, y: bounds.maxY)).y
        XCTAssertLessThanOrEqual(
            biasedBottom,
            viewport.height - margin - labelInset + 1e-9,
            "The fit must reserve room for the label stacks hanging below the lowest plots."
        )
        XCTAssertLessThan(
            biasedBottom,
            plain.apply(CGPoint(x: bounds.midX, y: bounds.maxY)).y,
            "Label-aware fitting must lift the chain toward frame center relative to the plain fit."
        )
        let biasedTop = biased.apply(CGPoint(x: bounds.midX, y: bounds.minY)).y
        XCTAssertGreaterThanOrEqual(biasedTop, margin - 1e-9)
    }

    func testZoomOutStopsAtFitEvenAfterZoomingIntoStreetView() {
        let viewport = CGSize(width: 500, height: 680)
        let fitted = CityCamera.fitting(
            worldScreenBounds: CGRect(x: 0, y: 0, width: 1_000, height: 1_000),
            in: viewport,
            margin: 24
        )
        XCTAssertLessThan(fitted.scale, CityCamera.scaleRange.lowerBound)
        var camera = fitted
        let anchor = CGPoint(x: viewport.width / 2, y: viewport.height / 2)
        let worldAtAnchor = camera.invert(anchor)

        camera.zoom(by: 0.8, anchor: anchor, fittedScale: fitted.scale)
        XCTAssertEqual(camera.scale, fitted.scale)
        camera.zoom(by: 10, anchor: anchor, fittedScale: fitted.scale)
        XCTAssertGreaterThan(camera.scale, 3)
        camera.zoom(by: 0.01, anchor: anchor, fittedScale: fitted.scale)
        XCTAssertEqual(camera.scale, fitted.scale)
        XCTAssertEqual(camera.apply(worldAtAnchor).x, anchor.x, accuracy: 1e-9)
        XCTAssertEqual(camera.apply(worldAtAnchor).y, anchor.y, accuracy: 1e-9)
    }

    /// The engine draws the sky and the tags with the very calls Quartz gets. Nothing a reader could notice may differ.
    @MainActor func testEngineInkMatchesQuartzForSkyTagsAndTooltip() throws {
        let engine = try XCTUnwrap(CityEngine(), "needs an Apple GPU"), ink = try InkRenderer(queue: engine.queue, library: engine.ink)
        let scape = SmallCity.scape, paths = CitySceneStaticPaths(scape: scape), size = CGSize(width: 460, height: 440), scale: CGFloat = 2
        let fit = CitySceneView.fitCamera(to: CitySceneView.framedWorldBounds(scape: scape, staticPaths: paths), in: size)
        var close = fit; close.zoom(by: 9, anchor: CGPoint(x: 230, y: 220))
        for (hour, camera) in [(0.5, fit), (0.95, fit), (0.5, close)] {
            let sample = CityPalette.sample(t: hour)
            let scene = EngineScene(frame: SmallCity.frame, date: SmallCity.now, colors: .init(key: Int(hour * 96), sample: sample), skySample: sample, stages: [:], scape: scape, paths: paths,
                                    palette: AppTheme.graphite.palette, camera: camera, band: ZoomBand(scale: camera.scale), viewport: size, scale: scale, selected: scape.plots.first?.id,
                                    tip: .init(text: "n1 · GPU 1/2 · Allocated\n17% util · 52°C", at: CGPoint(x: 210, y: 180), opacity: 1, pointer: true, avoiding: []))
            for (name, draw) in [("sky", scene.drawSky), ("tags", scene.drawTags)] as [(String, (inout CityInk) -> Void)] {
                let quartz = try XCTUnwrap(CityInk.layer(size: size, scale: scale, pool: .init(), draw)?.snapshot()?.dataProvider?.data as Data?)
                let layer = InkLayer(), w = Int(size.width * scale), h = Int(size.height * scale)
                try ink.redraw(layer, width: w, height: h, scale: scale) { CityInk.engine($0, display: scale, draw) }
                let picture = try XCTUnwrap(CityLayerImage(width: w, height: h, pool: .init())), commands = try XCTUnwrap(engine.queue.makeCommandBuffer())
                ink.composite(layer, in: CGRect(x: 0, y: 0, width: w, height: h), into: try XCTUnwrap(picture.texture(engine.queue.device)), commands,
                              clearing: .init(red: 0, green: 0, blue: 0, alpha: 0))
                commands.commit(); commands.waitUntilCompleted()
                let metal = try XCTUnwrap(picture.snapshot()?.dataProvider?.data as Data?)
                XCTAssertEqual(metal.count, quartz.count)
                var worst = 0, painted = 0
                for i in quartz.indices { worst = max(worst, abs(Int(quartz[i]) - Int(metal[i]))); if quartz[i] != 0 { painted += 1 } }
                XCTAssertGreaterThan(painted, 1_000, "\(name) at \(hour) drew nothing")
                XCTAssertLessThanOrEqual(worst, 6, "\(name) at \(hour), scale \(camera.scale)") } }
    }

    /// Ground paint for the engine carries no light of its own, and light never repaints it.
    @MainActor func testUnlitGroundIsTheSameAtNoonAndMidnight() throws {
        let scape = SmallCity.scape, paths = CitySceneStaticPaths(scape: scape), size = CGSize(width: 300, height: 280)
        let camera = CitySceneView.fitCamera(to: CitySceneView.framedWorldBounds(scape: scape, staticPaths: paths), in: size)
        func plate(_ hour: Double, unlit: Bool) throws -> Data {
            let key = CityBaseRenderKey.make(geometrySignature: "small", viewport: size, displayScale: 2, paletteBucket: 0, camera: camera, band: ZoomBand(scale: camera.scale),
                                             content: CityBaseLayerPolicy.contentBounds(staticPaths: paths))
            var request = CityGroundPlateRequest(scape: scape, staticPaths: paths, sample: CityPalette.sample(t: hour), key: key, cameraScale: camera.scale)
            request.unlit = unlit
            let made = try XCTUnwrap(CityGroundPlate.render(request))
            XCTAssertEqual(made.display != nil, unlit, "the engine needs a surface it can read without a copy")
            return try XCTUnwrap(made.image.dataProvider?.data as Data?) }
        XCTAssertEqual(try plate(0.5, unlit: true), try plate(0.0, unlit: true))
        XCTAssertNotEqual(try plate(0.5, unlit: false), try plate(0.0, unlit: false))
    }

    private func transformedRect(_ rect: CGRect, by camera: CityCamera) -> CGRect {
        let corners = [camera.apply(rect.origin), camera.apply(CGPoint(x: rect.maxX, y: rect.minY)), camera.apply(CGPoint(x: rect.minX, y: rect.maxY)), camera.apply(CGPoint(x: rect.maxX, y: rect.maxY))]
        let xs = corners.map(\.x)
        let ys = corners.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }
}
