import CoreGraphics
import Foundation
import XCTest
@testable import ColbyGPUCluster
import SwiftUI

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

    func testFittingCameraContainsEveryPlotScreenBoundsInsideViewportMargin() throws {
        let snapshot = try SlurmParser.parseSnapshot(
            """
            ===SINFO===
            h200-01|idle|gpu:H200:1
            rtx-01|idle|gpu:RTX:1
            a100-01|alloc|gpu:A100:2
            l4-01|drain*|gpu:L4:1
            mig-01|idle|gpu:1g.20gb:1
            ===SQUEUE===
            ===RC=== 0 0
            """,
            now: Date(timeIntervalSince1970: 1_000)
        )
        let plots = CityScape.build(snapshot: snapshot).plots
        let worldBounds = plots.map { $0.screenBounds() }.reduce(CGRect.null) { $0.union($1) }
        let viewport = CGSize(width: 500, height: 680)
        let margin: CGFloat = 24
        let camera = CityCamera.fitting(worldScreenBounds: worldBounds, in: viewport, margin: margin)
        XCTAssertLessThan(
            camera.scale,
            CityCamera.scaleRange.lowerBound,
            "fitting must reduce below the interactive minimum when enlarged world bounds require it"
        )
        let allowed = CGRect(origin: .zero, size: viewport).insetBy(dx: margin, dy: margin)

        for plot in plots {
            XCTAssertTrue(allowed.contains(plot.screenBounds(camera: camera)), "\(plot.id) must fit the camera viewport")
        }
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
        let building = try XCTUnwrap(plot.buildings.only)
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

    func testCameraAwareBoundsContainCameraAppliedProjectedLotCenter() throws {
        let snapshot = try SlurmParser.parseSnapshot(
            """
            ===SINFO===
            a100-01|alloc|gpu:A100:1
            ===SQUEUE===
            ===RC=== 0 0
            """,
            now: Date(timeIntervalSince1970: 1_000)
        )
        let plot = try XCTUnwrap(CityScape.build(snapshot: snapshot).plots.only)
        let camera = CityCamera(scale: 2.25, translation: CGSize(width: -71, height: 38))
        let projectedCenter = IsoProjection.project(plot.x + plot.w / 2, plot.y + plot.d / 2)
        let screenCenter = camera.apply(projectedCenter)
        let unprojected = IsoProjection.unproject(camera.invert(screenCenter))

        XCTAssertTrue(plot.screenBounds(camera: camera).contains(screenCenter))
        XCTAssertEqual(unprojected.x, plot.x + plot.w / 2, accuracy: 1e-9)
        XCTAssertEqual(unprojected.y, plot.y + plot.d / 2, accuracy: 1e-9)
    }
    func testAnchorInvariantZoomRemainsTrueWhenScaleIsClamped() {
        var camera = CityCamera(scale: 7.9, translation: CGSize(width: 24, height: -51))
        let anchor = CGPoint(x: 212, y: 144)
        let worldAtAnchor = camera.invert(anchor)

        camera.zoom(by: 3, anchor: anchor)

        XCTAssertEqual(camera.scale, 8, accuracy: 1e-9)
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

    func testRepeatedBelowFloorZoomOutKeepsScaleAndAnchorOperationsFinite() {
        var camera = CityCamera(scale: 0.1, translation: CGSize(width: 34, height: -51))
        let anchor = CGPoint(x: 212, y: 144)

        for _ in 0..<500 {
            let worldAtAnchor = camera.invert(anchor)
            camera.zoom(by: 0.1, anchor: anchor)

            XCTAssertTrue(camera.scale.isFinite)
            XCTAssertGreaterThan(camera.scale, 0)
            XCTAssertTrue(camera.translation.width.isFinite)
            XCTAssertTrue(camera.translation.height.isFinite)
            XCTAssertTrue(camera.invert(anchor).x.isFinite)
            XCTAssertTrue(camera.invert(anchor).y.isFinite)
            XCTAssertTrue(camera.apply(worldAtAnchor).x.isFinite)
            XCTAssertTrue(camera.apply(worldAtAnchor).y.isFinite)
        }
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

    private func transformedRect(_ rect: CGRect, by camera: CityCamera) -> CGRect {
        let corners = [camera.apply(rect.origin), camera.apply(CGPoint(x: rect.maxX, y: rect.minY)), camera.apply(CGPoint(x: rect.minX, y: rect.maxY)), camera.apply(CGPoint(x: rect.maxX, y: rect.maxY))]
        let xs = corners.map(\.x)
        let ys = corners.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }
}

private extension Array {
    var only: Element? {
        count == 1 ? first : nil
    }
}

@MainActor
final class CityReactivityHitTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let zoomTransitions: [(CGFloat, ZoomBand)] = [(1.19, .province), (1.2, .city), (2.59, .city), (2.6, .street)]

    func testCityPickerDefaultsToLiveAndRestoresItsUntouchedObservation() throws {
        let (_, _, simulation) = fixture()
        let live = CitySceneDriver(simulation)
        let original = try XCTUnwrap(live.previousObservation?.snapshot)
        let selection = CitySceneSelection(liveDirector: live)
        XCTAssertEqual(selection.choice, .live)
        XCTAssertNil(selection.preview)
        selection.select(.demoCycle)
        XCTAssertEqual(selection.choice, .demoCycle)
        let preview = try XCTUnwrap(selection.preview)
        let sample = preview.observation(at: now)
        selection.director.reconcile(scape: CityScape.build(snapshot: sample.snapshot), date: now, reduceMotion: true, observation: sample)
        XCTAssertNotEqual(selection.director.previousObservation?.snapshot, original)
        selection.select(.live)
        XCTAssertEqual(selection.choice, .live)
        XCTAssertNil(selection.preview)
        XCTAssertTrue(selection.director === live)
        XCTAssertEqual(selection.director.previousObservation?.snapshot, original)
    }

    func testPresentationRejectsOldWorldAndCoalescesQueuedTicks() async {
        let (scape, paths, simulation) = fixture()
        let live = CitySceneDriver(simulation), start = now
        let published = expectation(description: "Latest world delivered after suspension")
        var dates: [Date] = []
        for i in 0...3 {
            if i == 1 { live.endPresentation() }
            let date = start + Double(i)
            live.submit { world in
                CityScenePublication(director: world, scape: scape, paths: paths, date: date,
                                     band: .city, reduceMotion: true, preview: nil)
            } deliver: { frame in
                dates.append(frame.date)
                if frame.date == start + 3 { published.fulfill() }
            }
        }
        await fulfillment(of: [published], timeout: 5)
        XCTAssertEqual(dates, [start + 3])
    }

    func testPlotTooltipUsesTheHoveredSlotAndIncludesSchedulerContext() throws {
        let (scape, paths, director) = fixture()
        let frame = director.frame(scape: scape, staticPaths: paths, date: now, band: .city, reduceMotion: true)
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
    }

    func testFullGPUCardFitsBesideTheScenePicker() throws {
        let history = AllocationHistory(resource: .gpu, asOf: now, coveredFrom: now - 604_800,
            lastAllocStartAt: now - 1_080, lastAllocEndAt: now - 3_600,
            day: .init(status: .complete, coveredSeconds: 86_400, jobs: 11, users: 3, allocatedUnitSeconds: 129_240, idleSeconds: 6_480),
            week: .init(status: .complete, coveredSeconds: 604_800, jobs: 105, users: 3, allocatedUnitSeconds: 756_000, idleSeconds: 16_560))
        let (scape, paths, world) = fixture(history: history)
        let frame = world.frame(scape: scape, staticPaths: paths, date: now, band: .city, reduceMotion: true)
        let text = try XCTUnwrap(CityWhyText.text(for: .plot("n1-gpu1"), frame: frame, scape: scape, band: .city))
        let rows = text.components(separatedBy: "\n")
        XCTAssertLessThanOrEqual(rows.count, 8)
        XCTAssertTrue(text.hasPrefix("n1 · GPU 1/2 · Allocated"), text)
        XCTAssertTrue(rows.contains("17% util · 52°C · 10/141 GB VRAM · 57/700 W"), text)
        XCTAssertTrue(rows.contains("24h · 11 jobs · 3u · 35.9h · 1.8h idle"), text)
        XCTAssertTrue(rows.contains("7d · 105 jobs · 3u · 210.0h · 4.6h idle"), text)
        XCTAssertTrue(rows.contains { $0.hasPrefix("Queue · ") }, text)
        XCTAssertTrue(rows.last?.hasPrefix("Last · ") == true, text)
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

    func testProvinceHoverUsesThePaintedPlotAndDrawsItsTooltip() throws {
        let (scape, paths, director) = fixture()
        let date = now
        let sample = CityPalette.sample(t: 0.5)
        let frame = director.frame(scape: scape, staticPaths: paths, date: date, band: .province,
                                   reduceMotion: true, sample: sample)
        let plot = try XCTUnwrap(scape.plots.first { $0.id == "n1-gpu1" })
        let viewport = CGSize(width: 240, height: 155)
        let focus = IsoProjection.project(plot.x + plot.w / 2, plot.y + plot.d / 2, 1)
        let scale: CGFloat = 0.52
        let camera = CityCamera(scale: scale, translation: CGSize(width: 120 - scale * focus.x, height: 78 - scale * focus.y))
        let renderer = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: true)
        let hits = CitySceneHitSink()
        func render(hover: CGPoint?, avoiding hud: [CGRect] = []) throws -> Data {
            let size = viewport
            let picture = CityInk.image(size: size, scale: 1) { context in
                renderer.drawLiveOverlay(context: &context, size: size, date: date, sample: sample,
                                         palette: AppTheme.graphite.palette, camera: camera, band: .province,
                                         frame: frame, refreshState: .fresh, hoverPoint: hover, selectedPlotID: nil,
                                         bubble: nil, hitSink: hits, tooltipHUD: hud)
            }
            let image = try XCTUnwrap(picture)
            return try XCTUnwrap(image.dataProvider?.data) as Data
        }
        let unhovered = try render(hover: nil)
        let scan = stride(from: -14, through: 14, by: 2)
        let pointer = try XCTUnwrap(scan.lazy.flatMap { dy in
            scan.lazy.map { dx in CGPoint(x: 120 + dx, y: 78 + dy) }
        }.first { hits.target(at: $0) == .plot(plot.id) })
        let tooltip = try XCTUnwrap(CityWhyText.text(for: .plot(plot.id), frame: frame, scape: scape, band: .province))
        XCTAssertTrue(tooltip.contains("1 job · 1u"), tooltip)
        let hovered = try render(hover: pointer)
        let overlaidControl = CGRect(x: pointer.x - 4, y: pointer.y - 4, width: 8, height: 8)
        let blocked = try render(hover: pointer, avoiding: [overlaidControl])
        func changedBytes(_ image: Data) -> Int {
            zip(unhovered, image).reduce(into: 0) { if $1.0 != $1.1 { $0 += 1 } }
        }
        let visibleDelta = changedBytes(hovered)
        XCTAssertGreaterThan(visibleDelta, 500, "The tooltip must paint an opaque plate, not a cursor-sized change")
        XCTAssertLessThan(changedBytes(blocked) * 5, visibleDelta,
                          "Hovering a HUD control must not paint the plot tooltip")
    }

    func testQueueAndStreetTargetsExplainTheirOwnActivity() throws {
        let (scape, paths, director) = fixture()
        let date = now.addingTimeInterval(4)
        // Test the open queue, not the fully booked fixture's evacuation.
        let frame = director.frame(scape: scape, staticPaths: paths, date: date, band: .city, reduceMotion: true,
                                   moodOverride: director.mood.withWeatherTier(.calm), fantasyShowcase: .golemWard)
        func reason(_ target: CityHitTarget) throws -> String {
            try XCTUnwrap(CityWhyText.text(for: target, frame: frame, scape: scape, band: .city), "\(target)")
        }
        XCTAssertFalse(frame.agents.contains { $0.pendingJobID == "q1" && $0.seatedCamper })
        XCTAssertTrue(frame.vehicles.queue.contains { $0.id == "commuter-q1" })
        let plot = try XCTUnwrap(scape.plots.first { $0.node.name == "n1" })
        let text = try reason(.plot(plot.id))
        XCTAssertTrue(text.contains("2/2 GPUs"), text)
        XCTAssertTrue(text.contains("1 job · 1u"), text)
        XCTAssertTrue(text.contains("No accounting history"), text)
        XCTAssertEqual(frame.directives.sites.values.flatMap(\.customers).map(\.jobID), ["94883"])
        XCTAssertFalse(frame.vehicles.commuteByPlotID.values.joined().contains { $0.parked && $0.kind != .pickup })
        let queueText = try reason(.queuedCar("commuter-q1"))
        XCTAssertTrue(queueText.contains("q1") && queueText.contains("Resources"), queueText)
        XCTAssertEqual(try reason(.campground(0)), "No crews laid off", "Queued jobs wait on the highway, not in the parks")
        XCTAssertEqual(try reason(.worksGate), "1 CPU job queued · Priority")
        XCTAssertEqual(try reason(.duck(0)), "Duck · drifting downriver")
        XCTAssertEqual(try reason(.activity(.kite)), "Kite · catching the breeze")
        XCTAssertEqual(try reason(.activity(.ballGame)), "Ball game · playing catch")
        XCTAssertEqual(try reason(.activity(.gardening)), "Gardening · tending the sprouts")
    }


    func testLandmarkReasonsReflectClickReactionsAndLiveCoreLoad() throws {
        let (scape, paths, director) = fixture()
        director.triggerKaijuRoar(at: now)
        director.triggerUFOInvestigate(at: now)
        director.triggerBalloonBurner(at: now)
        let frame = director.frame(scape: scape, staticPaths: paths, date: now.addingTimeInterval(0.3), band: .province, reduceMotion: true)
        func reason(_ target: CityHitTarget) -> String? {
            CityWhyText.text(for: target, frame: frame, scape: scape, band: .province)
        }
        XCTAssertEqual(reason(.kaiju), "Saluting a visitor")
        XCTAssertEqual(reason(.titan), "Moss Golem · warding the town", "Local thermal hazard activates the sanctuary")
        XCTAssertFalse(frame.ufo.visible, "Visitor clicks cannot summon a saucer without a lease")
        XCTAssertNil(frame.directives.hazards.notice, "An absent saucer cannot interfere with traffic or pedestrians")
        XCTAssertEqual(reason(.balloon), "Balloon · firing the burner")
        XCTAssertTrue(["Moored at the dock", "Crossing the river"].contains(try XCTUnwrap(reason(.ferry))))
    }

    func testTelemetryFurniturePeopleAndPickupCanBePickedFromThePaintedPass() throws {
        let running = ClusterJob(id: "42", user: "alice", name: "render sweep", state: "RUNNING", elapsedSeconds: 3_000,
                                 limitSeconds: 3_600, remainingSeconds: 600, nodeList: "n[1-2]", reason: "",
                                 allocatedGPUs: ["n1": [.init(index: 0, type: "h200")], "n2": [.init(index: 0, type: "h200")]])
        func gpu(_ name: String, used: Bool) -> ClusterNode {
            .init(name: name, gres: [.init(gpuType: "H200", profile: "h200", vramGB: 141, count: 1, used: used ? 1 : 0)],
                  state: used ? "ALLOCATED" : "IDLE", status: used ? .busy : .idle,
                  stateLabel: used ? "Allocated" : "Idle", jobs: used ? [running] : [],
                  memoryMB: .init(total: 131_072, allocated: used ? 65_536 : 0))
        }
        let pending = [
            PendingJob(id: "43", user: "bob", name: "merge", reason: "Dependency", limitSeconds: nil,
                       dependency: "afterok:42"),
            PendingJob(id: "44", user: "carol", name: "workshop", reason: "Reservation", limitSeconds: nil,
                       reservation: "workshop", reqNodes: ["n3"]),
        ]
        let snapshot = ClusterSnapshot(generatedAt: now, nodes: [gpu("n1", used: true), gpu("n2", used: true), gpu("n3", used: false)],
                                       pending: pending, reservationNodes: ["workshop": ["n3"]])
        let scape = CityScape.build(snapshot: snapshot)
        let paths = CitySceneStaticPaths(scape: scape)
        let world = CityWorldSimulation()
        let identity = ClusterIdentity(clusterUsername: "alice", localUsername: "local-test")
        let device = GPUDeviceTelemetry(index: 0, name: "H200", utilizationPercent: 4, memoryUsedMiB: 95,
                                        memoryTotalMiB: 100, powerDrawWatts: 210, temperatureCelsius: 54)
        for offset in [0.0, 15, 30] {
            let date = now.addingTimeInterval(offset)
            let telemetry = GPUTelemetrySnapshot(sampledAt: date, nodes: ["n1": .init(name: "n1", devices: [device])])
            world.reconcile(scape: scape, date: date, reduceMotion: true, identity: identity,
                            observation: WorldObservation(snapshot: snapshot, telemetry: telemetry))
        }
        let date = now.addingTimeInterval(30)
        let band = ZoomBand.city
        let sample = CityPalette.sample(t: 0.5)
        let frame = world.frame(scape: scape, staticPaths: paths, date: date, band: band, reduceMotion: true,
                                moodOverride: world.mood.withWeatherTier(.calm), sample: sample,
                                fantasyShowcase: .golemWard)
        let source = try XCTUnwrap(scape.plots.first { $0.node.name == "n1" })
        let reserved = try XCTUnwrap(scape.plots.first { $0.node.name == "n3" })
        let trucks = frame.vehicles.commuteByPlotID[source.id] ?? []
        let truck = try XCTUnwrap(trucks.first { $0.kind == .pickup })
        XCTAssertEqual(frame.directives.telemetry[source.id]?.isStalled, true, "The three indexed samples establish a stall")
        let worker = try XCTUnwrap(frame.agents.first {
            $0.plotID == source.id && $0.activity == .telemetry && $0.archetype == .worker && $0.state == .repair
        }, "A shift handover is not the repair worker")
        let courier = try XCTUnwrap(frame.agents.first {
            $0.plotID == source.id && $0.activity == .telemetry && $0.archetype == .courier && $0.state == .wait
        }, "The waiting dependency courier is distinct from the distributed job's walking data courier")
        let front = try XCTUnwrap(paths.placement.telemetryFrontages[source.id])
        let reservation = try XCTUnwrap(paths.placement.telemetryFrontages[reserved.id])
        XCTAssertEqual(frame.directives.telemetry.queue["44"]?.targetPlotIDs, [reserved.id])
        let stage = reservation.stanchions ?? reservation.staging
        XCTAssertGreaterThan(hypot(worker.x - courier.x, worker.y - courier.y), 0.40)
        XCTAssertEqual(worker.state, .repair)

        // Frame the roof as well as the sidewalk; a fixed offset above the
        // frontage can cut the tall H200 roof entirely out of the canvas.
        let destination = try XCTUnwrap(scape.plots.first { $0.node.name == "n2" })
        let sourceBounds = try XCTUnwrap(paths.renderBoundsByPlotID[source.id])
        let destinationBounds = try XCTUnwrap(paths.renderBoundsByPlotID[destination.id])
        let foot = IsoProjection.project(front.staging.x, front.staging.y, front.staging.z)
        let pickup = IsoProjection.project(truck.x, truck.y, truck.surfaceZ)
        let bounds = sourceBounds.union(destinationBounds)
            .union(CGRect(x: foot.x - 1, y: foot.y - 1, width: 2, height: 2))
            .union(CGRect(x: pickup.x - 1, y: pickup.y - 1, width: 2, height: 2))
            .insetBy(dx: -24, dy: -45)
        let scale: CGFloat = 1.5
        let size = CGSize(width: ceil(bounds.width * scale), height: ceil(bounds.height * scale))
        let focus = CGPoint(x: bounds.midX, y: bounds.midY)
        let camera = centeredCamera(at: focus, size: size, scale: scale)
        let hits = try renderHits(scape: scape, paths: paths, frame: frame, camera: camera,
                                  size: size, date: date, sample: sample, band: band)
        let expected: [(CityHitTarget, [String])] = [
            (.telemetryProp(.dispatchCrates, plotID: source.id), ["Dispatch crates", "n1", "10m"]),
            (.telemetryProp(.releaseBeacon, plotID: source.id), ["Release beacon", "10m"]),
            (.telemetryProp(.ownPennant, plotID: source.id), ["Own job pennant", "n1"]),
            (.agent(worker.id), ["Stalled worker", "n1", "Sustained low GPU utilization"]),
            (.agent(courier.id), ["Dependency courier", "n1", "Job 43"]),
        ]
        for (target, parts) in expected {
            XCTAssertNoThrow(try assertPaintedHit(target, containing: parts, hits: hits, scape: scape, frame: frame,
                                                 size: size, band: band), "\(target)")
        }

        // Even when the pavement under a worker is below the frame, the painted body survives both transitions.
        let workerFoot = IsoProjection.project(worker.x, worker.y, worker.z), crop = CGSize(width: 56, height: 36)
        for (scale, band) in zoomTransitions {
            let focus = CGPoint(x: workerFoot.x, y: workerFoot.y - crop.height / (2 * scale) - 0.5)
            let edge = try renderHits(scape: scape, paths: paths, frame: frame, camera: centeredCamera(at: focus, size: crop, scale: scale),
                                      size: crop, date: date, sample: sample, band: band)
            XCTAssertTrue(edge.entities.contains { $0.hitTarget == .agent(worker.id) && $0.visualBounds.intersects(CGRect(origin: .zero, size: crop)) },
                          "Worker stamp lost at viewport edge: \(band), \(scale)")
        }

        XCTAssertTrue(truck.parked)
        // The final depth pass can legitimately omit fully covered vehicles.
        // Pick the actual parked truck in the road pass, then assert that the
        // composed scene leaves the foreground pickable wherever it hides it.
        let roads = CitySceneHitSink(), roadRenderer = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: true)
        roads.beginFrame(camera: camera)
        var bodies = CityLiveQueue()
        roadRenderer.enqueueCommuteCars(queue: &bodies,
            plan: CityRenderPlan(scape: scape, staticPaths: paths, camera: camera, size: size, band: band),
            chasm: nil, frame: frame, sample: sample, date: date, hitSink: roads)
        _ = try XCTUnwrap(CityInk.image(size: size, scale: 1) { ink in
            bodies.draw(context: &ink, hitSink: roads, drawGroundShadows: false)
        })
        let pickupBody = try XCTUnwrap(roads.entities.first { $0.hitTarget == .commuteCar(truck.id) })
        let center = CGPoint(x: pickupBody.visualBounds.midX, y: pickupBody.visualBounds.midY)
        try assertPaintedHit(.commuteCar(truck.id), id: pickupBody.id,
                             containing: ["Dispatch pickup", "n1", "10m"], hits: roads,
                             scape: scape, frame: frame, size: size, band: band)
        func exposed(_ body: CitySceneEntity, in pass: CitySceneHitSink) -> Bool {
            (0..<5).contains { row in (0..<5).contains { column in
                let bounds = body.visualBounds
                let p = CGPoint(x: bounds.minX + bounds.width * (CGFloat(column) + 0.5) / 5,
                                y: bounds.minY + bounds.height * (CGFloat(row) + 0.5) / 5)
                return pass.entity(at: p)?.id == body.id
            } }
        }
        let bodyIsExposed = exposed(pickupBody, in: hits)
        if !bodyIsExposed {
            XCTAssertEqual(hits.target(at: center), .plot(source.id), "A hidden pickup leaves the facade pickable")
        }
        if bodyIsExposed {
            try assertPaintedHit(.commuteCar(truck.id), id: pickupBody.id,
                                 containing: ["Dispatch pickup", "n1", "10m"], hits: hits,
                                 scape: scape, frame: frame, size: size, band: band)
        }

        let reservedFocus = IsoProjection.project(stage.x, stage.y, stage.z)
        let reservedSize = CGSize(width: 180, height: 140)
        let reservedCamera = centeredCamera(at: reservedFocus, size: reservedSize, scale: 1.5)
        let reservedHits = try renderHits(scape: scape, paths: paths, frame: frame, camera: reservedCamera,
                                          size: reservedSize, date: date, sample: sample, band: band)
        // The guardian can cross this berth. Its painted pixels must win over the fence.
        let bodyID = "telemetry-\(reserved.id)-reserved"
        let stanchions = try XCTUnwrap(reservedHits.entities.first { $0.id == bodyID })
        if !exposed(stanchions, in: reservedHits) {
            let art = stanchions.visualBounds
            XCTAssertEqual(reservedHits.target(at: CGPoint(x: art.midX, y: art.midY)), .titan)
        } else {
            try assertPaintedHit(.telemetryProp(.reservationStanchions, plotID: reserved.id), id: bodyID,
                                 containing: ["Reservation stanchions", "n3", "Job 44"], hits: reservedHits,
                                 scape: scape, frame: frame, size: reservedSize, band: band)
        }
        let viewport = CGRect(origin: .zero, size: size)
        let bridge = try XCTUnwrap(hits.entities.first { $0.hitTarget == .telemetryLink("42") })
        let midpoint = try XCTUnwrap(hits.bubbleAnchor(for: .telemetryLink("42"), entityID: bridge.id, viewport: viewport))
        XCTAssertEqual(hits.target(at: midpoint), .telemetryLink("42"))
        XCTAssertNotEqual(hits.target(at: CGPoint(x: midpoint.x, y: bridge.visualBounds.minY + 1)), .telemetryLink("42"),
                          "Open air above the bridge is not part of its hit target")
        XCTAssertEqual(CityWhyText.text(for: .telemetryLink("42"), frame: frame, scape: scape, band: band),
                       "Skybridge · Distributed job 42")
    }

    func testPierTicketBoothAndEveryExposedAbyssMonolithHaveDistinctHits() throws {
        let snapshot = CityScenario.fixture(.demo, date: now)
        let scape = CityScape.build(snapshot: snapshot)
        let paths = CitySceneStaticPaths(scape: scape)
        let world = CityWorldSimulation()
        world.reconcile(scape: scape, date: now, reduceMotion: true)
        let sample = CityPalette.sample(t: 0.5)
        let frame = world.frame(scape: scape, staticPaths: paths, date: now, band: .city, reduceMotion: true,
                                sample: sample, fantasyShowcase: .cthulhu)
        let cthulhu = try XCTUnwrap(frame.fantasy.cthulhu)
        XCTAssertGreaterThanOrEqual(cthulhu.monoliths.count, 3)

        let size = CGSize(width: 520, height: 380)
        let port = CityVoxelWaterfront.pivot
        let portCamera = centeredCamera(at: IsoProjection.project(port.x, port.y), size: size, scale: 1.8)
        let portHits = try renderHits(scape: scape, paths: paths, frame: frame, camera: portCamera,
                                      size: size, date: now, sample: sample, band: .city)
        let status = switch frame.vehicles.ferry.portCall {
        case .docked: "boarding"
        case .crossing: "crossing"
        case .halted: "halted"
        }
        try assertPaintedHit(.ferryPier, id: "ferry-port", containing: ["Ferry pier", status], hits: portHits,
                             scape: scape, frame: frame, size: size, band: .city)
        try assertPaintedHit(.ferryTicketBooth, containing: ["Ferry ticket booth", status], hits: portHits,
                             scape: scape, frame: frame, size: size, band: .city)

        let rockBounds = cthulhu.monoliths.reduce(CGRect.null) { union, rock in
            let rect = rock.footprint
            let base = CityVoxelEldritch.abyssBaseZ
            return union.union(CityWorldBox(x: rect.minX, y: rect.minY, w: rect.width, d: rect.height,
                                           z0: base, z1: base + rock.height).projectedBounds)
        }.insetBy(dx: -16, dy: -16)
        let focus = CGPoint(x: rockBounds.midX, y: rockBounds.midY)
        let scale = min(1.5, size.width / rockBounds.width, size.height / rockBounds.height)
        let camera = centeredCamera(at: focus, size: size, scale: scale)
        let hits = try renderHits(scape: scape, paths: paths, frame: frame, camera: camera,
                                  size: size, date: now, sample: sample, band: .city)
        let allocation = "\(frame.vitals.usedGPUs)/\(frame.vitals.totalGPUs) GPUs"
        for index in cthulhu.monoliths.indices {
            let id = "abyss-monolith-\(index)"
            if index == 1 {
                // The giant's painted silhouette covers the inner-left monolith.
                // The rock is still in the pass, but clicks in the overlap belong to Cthulhu.
                let rock = try XCTUnwrap(hits.entities.first { $0.id == id && $0.hitTarget == .abyssMonolith })
                try assertPaintedHit(.fantasy(.cthulhu), id: "fantasy-cthulhu", containing: ["Cthulhu", allocation],
                                     hits: hits, scape: scape, frame: frame, size: size, band: .city,
                                     within: rock.visualBounds)
            } else {
                try assertPaintedHit(.abyssMonolith, id: id, containing: ["Abyss monolith", "Cthulhu", allocation],
                                     hits: hits, scape: scape, frame: frame, size: size, band: .city)
            }
        }
    }

    func testCrashedCPUIslandHasColdFracturedGeometryAndDryCourt() {
        let props = CityVoxelProps.self, scale = CityScale.islandScale
        let fresh = props.crashedIsland(width: 288, depth: 216, variant: 2, archetype: .courtyard, wear: 0, waterZ: -9)
        let reclaimed = props.crashedIsland(width: 288, depth: 216, variant: 2, archetype: .courtyard, wear: 1, waterZ: -9)
        let hull = fresh.rasterize(stride: 2, modelScale: Float(scale)), sunken = reclaimed.rasterize(stride: 2, modelScale: Float(scale))
        let waterTones: Set<UInt32> = [0x426561, 0x496C69, 0x537573]
        func floodArea(_ b: CityVoxelBuffer) -> Int {
            b.pixels.count { $0.alpha > 0 && $0.normal.z == 1 && $0.z == -4.5 && waterTones.contains($0.color) } }
        XCTAssertGreaterThan(floodArea(hull), 30, "The corner is flooded at the actual canyon waterline")
        XCTAssertGreaterThan(floodArea(sunken), floodArea(hull), "Idle decay floods more of the outer deck")
        XCTAssertTrue(hull.pixels.contains { $0.alpha > 0 && $0.material == .slate && $0.normal.z == 0 && $0.z < -1 })
        XCTAssertTrue(hull.pixels.contains { $0.alpha > 0 && $0.material == .wood }, "Fallen trunks survive the impact")
        XCTAssertTrue(hull.pixels.contains { $0.color == 0x645F73 && $0.emission == 0 }, "Dead crystal facets remain visible")
        XCTAssertFalse(hull.pixels.contains { $0.emission > 0 })
        let extents = fresh.worldBox(at: .zero, scale: scale)
        XCTAssertGreaterThan(extents.maxX, 12.5, "Detached boulders sit outside the hull")
        XCTAssertGreaterThan(extents.maxY, 9.5)

        for slab in [hull, sunken] {
            let r = Int(props.crashedIslandCourtRadius * CityScale.density(CityScale.islandScale))
            for y in stride(from: -r + 2, to: r, by: 4) { for x in stride(from: -r + 2, to: r, by: 4) {
                let u = Int(slab.anchor.x + CGFloat(x - y) / 2)
                let v = Int(slab.anchor.y + CGFloat(x + y) * IsoProjection.fy / (2 * IsoProjection.s))
                let top = slab.pixels[v * slab.width + u]
                XCTAssertEqual(top.material, .stone)
                XCTAssertEqual(top.z, 0, "The central stage has level solid support") } }
        }
        let powered = CityVoxelCivic.Look(state: .allocated, entrance: .open)
        let wreck = CityVoxelCivic.Look(state: .free, crashed: true)
        for type in CivicArchetype.allCases {
            let hall = CityVoxelCivic.hall(type, look: wreck)
            XCTAssertLessThan(hall.heightRange.upperBound, CityVoxelCivic.hall(type, look: powered).heightRange.upperBound)
            let exposed = hall.rasterize(stride: 3).pixels
            XCTAssertTrue(exposed.contains { $0.color == 0x33343C && $0.alpha > 0 }, "Missing roof reveals the dark interior")
            XCTAssertTrue(exposed.contains { $0.material == .wood && $0.alpha > 0 }, "Timber debris is inside and outside the hall")
            XCTAssertFalse(exposed.contains { $0.emission > 0 })
        }
        let basin = props.brokenIslandFountain(wear: 0).rasterize()
        XCTAssertTrue(basin.pixels.contains { $0.alpha > 0 && $0.material == .stone })
        XCTAssertFalse(basin.pixels.contains { $0.alpha > 0 && ($0.material == .glass || $0.emission > 0) })
    }

    func testCPUHitMovesFromFloatingDeckToCrashedSite() throws {
        let size = CGSize(width: 420, height: 320)
        let sample = CityPalette.sample(t: 0.5)
        let band = ZoomBand.city
        var activeBubble: CGPoint?
        var activeCamera: CityCamera?
        for (status, state, site) in [(NodeStatus.partial, "MIXED", "Floating CPU site"),
                                      (.idle, "IDLE", "Docked CPU site"),
                                      (.drain, "DOWN", "Crashed CPU site")] {
            let floating = status == .partial
            let cpu = ClusterNode(name: "c1", gres: [], state: state,
                                  status: status, stateLabel: state.capitalized,
                                  jobs: [], cpu: .init(total: 64, allocated: floating ? 32 : 0),
                                  memoryMB: .init(total: 65_536, allocated: floating ? 65_536 : 0), kind: .cpu)
            let snapshot = ClusterSnapshot(generatedAt: now, nodes: [], pending: [], cpuNodes: [cpu])
            let scape = CityScape.build(snapshot: snapshot)
            let paths = CitySceneStaticPaths(scape: scape)
            let plot = try XCTUnwrap(scape.plots.first(where: \.isCivic))
            let world = CityWorldSimulation()
            world.reconcile(scape: scape, date: now, reduceMotion: true)
            let frame = world.frame(scape: scape, staticPaths: paths, date: now, band: band, reduceMotion: true,
                                    sample: sample, fantasyShowcase: .golemWard)
            let pose = try XCTUnwrap(frame.sitePoses[plot.id])
            XCTAssertEqual(pose.powered, floating)
            XCTAssertEqual(pose.wreck, status == .drain ? 1 : 0, accuracy: 0.0001)
            XCTAssertEqual(pose.deckZ, floating ? pose.site.activeDeckZ : pose.site.restingDeckZ, accuracy: 0.0001)
            let footprint = pose.site.footprint
            let deck = IsoProjection.project(footprint.midX, footprint.midY, pose.deckZ)
            let camera = activeCamera ?? centeredCamera(at: deck, size: size, scale: 1.5)
            let hits = try renderHits(scape: scape, paths: paths, frame: frame, camera: camera,
                                      size: size, date: now, sample: sample, band: band)
            try assertPaintedHit(.civicIsland(plot.id), id: "island.\(plot.id)",
                                 containing: [site, "/64 CPUs"],
                                 hits: hits, scape: scape, frame: frame, size: size, band: band)
            let bubble = try XCTUnwrap(hits.bubbleAnchor(for: .civicIsland(plot.id), entityID: "island.\(plot.id)",
                                                        viewport: CGRect(origin: .zero, size: size)))
            if let activeBubble {
                XCTAssertGreaterThan(bubble.y, activeBubble.y + 20, "The click bubble follows the dropped hull")
            } else {
                activeBubble = bubble
                activeCamera = camera
            }
        }
    }

    func testWorkshopRackHallAndExhaustSurviveBothZoomTransitions() throws {
        let (scape, paths, director) = fixture(), sample = CityPalette.sample(t: 0.5), size = CGSize(width: 400, height: 280)
        let plot = try XCTUnwrap(scape.plots.first { $0.civicArchetype == .workshop && $0.isCivic })
        let frame = director.frame(scape: scape, staticPaths: paths, date: now, band: .city, reduceMotion: true,
                                   moodOverride: director.mood.withWeatherTier(.calm), sample: sample, fantasyShowcase: .golemWard)
        let pose = try XCTUnwrap(frame.sitePoses[plot.id]), rack = CityVoxelCivic.workshopRackSpot
        XCTAssertTrue(pose.powered)
        let focus = IsoProjection.project(plot.x + rack.x, plot.y + rack.y - 3, pose.deckZ + 1)
        var painted = Set<String>()
        CityLiveQueue.audit = { _ = painted.insert($0.id) }
        defer { CityLiveQueue.audit = nil }
        for (scale, band) in zoomTransitions {
            painted.removeAll(keepingCapacity: true)
            let hits = try renderHits(scape: scape, paths: paths, frame: frame, camera: centeredCamera(at: focus, size: size, scale: scale),
                                      size: size, date: now, sample: sample, band: band)
            for id in ["island.\(plot.id).rack", "island.\(plot.id).hall.0", "smoke-\(plot.id)"] {
                XCTAssertTrue(painted.contains(id), "\(id) disappeared at \(band), \(scale)")
            }
            try assertPaintedHit(.civicIsland(plot.id), id: "island.\(plot.id).hall.0", containing: ["Floating CPU site"],
                                 hits: hits, scape: scape, frame: frame, size: size, band: band)
        }
    }

    private func centeredCamera(at focus: CGPoint, size: CGSize, scale: CGFloat) -> CityCamera {
        CityCamera(scale: scale, translation: CGSize(width: size.width / 2 - scale * focus.x,
                                                      height: size.height / 2 - scale * focus.y))
    }

    private func renderHits(scape: CityScape, paths: CitySceneStaticPaths, frame: CityFrameState,
                            camera: CityCamera, size: CGSize, date: Date, sample: CityPalette.Sample,
                            band: ZoomBand) throws -> CitySceneHitSink {
        let hits = CitySceneHitSink()
        let stages = Dictionary(uniqueKeysWithValues: scape.plots.map { ($0.id, CityDensity.stageCount) })
        let renderer = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: true, densityStages: stages)
        let picture = CityInk.image(size: size, scale: 1) { context in
            renderer.drawLiveOverlay(context: &context, size: size, date: date, sample: sample,
                                     palette: AppTheme.graphite.palette, camera: camera, band: band, frame: frame,
                                     refreshState: .fresh, hoverPoint: nil, selectedPlotID: nil, bubble: nil, hitSink: hits)
        }
        _ = try XCTUnwrap(picture)
        return hits
    }

    @discardableResult
    private func assertPaintedHit(_ target: CityHitTarget, id: String? = nil, containing parts: [String],
                                  hits: CitySceneHitSink, scape: CityScape, frame: CityFrameState, size: CGSize,
                                  band: ZoomBand, within region: CGRect? = nil,
                                  file: StaticString = #filePath, line: UInt = #line) throws -> CGPoint {
        let viewport = CGRect(origin: .zero, size: size)
        let probe = region.map { viewport.intersection($0) } ?? viewport
        // Probe the art itself, not a minimum-hit-radius halo, through the
        // final ordered sink; a foreground item can make a recorded box unpickable.
        var winningPoint: CGPoint?
        let candidates = hits.entities.filter { $0.hitTarget == target && (id == nil || $0.id == id) }
        var blockers = Set<String>()
        search: for entity in candidates {
            let bounds = entity.visualBounds.intersection(probe)
            guard !bounds.isEmpty else { continue }
            for y in [0.5, 0.3, 0.7, 0.1, 0.9, 0.15, 0.85] {
                for x in [0.5, 0.3, 0.7, 0.1, 0.9, 0.15, 0.85] {
                    let point = CGPoint(x: bounds.minX + bounds.width * x, y: bounds.minY + bounds.height * y)
                    if let hit = hits.entity(at: point) {
                        if hit.hitTarget == target, id == nil || hit.id == id {
                            winningPoint = point
                            break search
                        }
                        blockers.insert("\(hit.id) \(String(describing: hit.hitTarget))")
                    }
                }
            }
        }
        let point = try XCTUnwrap(winningPoint,
                                  "No exposed painted hit for \(target) \(id ?? ""); bounds \(candidates.map(\.visualBounds)); blockers \(blockers.sorted())",
                                  file: file, line: line)
        let hit = try XCTUnwrap(hits.target(at: point), file: file, line: line)
        let text = try XCTUnwrap(CityWhyText.text(for: hit, frame: frame, scape: scape, band: band), file: file, line: line)
        for part in parts { XCTAssertTrue(text.contains(part), text, file: file, line: line) }
        return point
    }

    private func fixture(history: AllocationHistory? = nil) -> (CityScape, CitySceneStaticPaths, CityWorldSimulation) {
        let running = ClusterJob(id: "94883", user: "alice", name: "train-cats", state: "RUNNING", elapsedSeconds: 1_080,
                                 limitSeconds: 3_600, remainingSeconds: 2_520, nodeList: "n1", reason: "")
        let gpu = ClusterNode(name: "n1", gres: [.init(gpuType: "H200", profile: "h200", vramGB: 141, count: 2, used: 2)],
                              state: "ALLOCATED", status: .busy, stateLabel: "Allocated", jobs: [running], allocationHistory: history)
        let cpu = ClusterNode(name: "c1", gres: [], state: "MIXED", status: .partial, stateLabel: "Mixed", jobs: [],
                              cpu: .init(total: 64, allocated: 32), kind: .cpu)
        let gpuPending = PendingJob(id: "q1", user: "carol", name: "embed", reason: "Resources", limitSeconds: 3_600)
        let cpuPending = PendingJob(id: "q2", user: "dave", name: "preprocess", reason: "Priority", limitSeconds: 3_600)
        let snapshot = ClusterSnapshot(generatedAt: now, nodes: [gpu], pending: [gpuPending], cpuNodes: [cpu], cpuPending: [cpuPending])
        let devices = [
            GPUDeviceTelemetry(index: 0, name: "H200", utilizationPercent: 17, memoryUsedMiB: 10_240, memoryTotalMiB: 144_384,
                               powerDrawWatts: 57, temperatureCelsius: 52, powerLimitWatts: 700),
            GPUDeviceTelemetry(index: 1, name: "H200", utilizationPercent: 91, memoryUsedMiB: 11_264, memoryTotalMiB: 144_384,
                               powerDrawWatts: 300, temperatureCelsius: 78),
        ]
        let telemetry = GPUTelemetrySnapshot(sampledAt: now, nodes: ["n1": .init(name: "n1", devices: devices)])
        let scape = CityScape.build(snapshot: snapshot)
        let director = CityWorldSimulation()
        director.reconcile(scape: scape, date: now, reduceMotion: true,
                           identity: ClusterIdentity(clusterUsername: "alice", localUsername: "local-test"),
                           observation: WorldObservation(snapshot: snapshot, telemetry: telemetry))
        return (scape, CitySceneStaticPaths(scape: scape), director)
    }
}

final class CityShopsTests: XCTestCase {
    func testShopGenerationIsDeterministic() {
        let input = snapshot([
            node(name: "commerce-a", tier: .h200, state: "alloc", gpuCount: 2),
            node(name: "commerce-b", tier: .a100, state: "mix", gpuCount: 1),
        ])

        let first = CityScape.build(snapshot: input)
        let second = CityScape.build(snapshot: input)

        XCTAssertEqual(first.plots.map(\.shops), second.plots.map(\.shops))
    }

    func testShopsAreLimitedToEligibleBuildingsAndStreetFacingEdges() {
        let scape = CityScape.build(snapshot: snapshot([
            node(name: "lit", tier: .h200, state: "alloc", gpuCount: 2),
            node(name: "half", tier: .a100, state: "mix", gpuCount: 2),
            node(name: "vacant", tier: .l4, state: "idle", gpuCount: 2),
            node(name: "closed", tier: .mig, state: "drain*", gpuCount: 2),
        ]))

        for plot in scape.plots {
            XCTAssertLessThanOrEqual(plot.shops.count, 2, plot.id)
            for shop in plot.shops {
                let building = try! XCTUnwrap(plot.buildings.first { building in
                    guard building.h <= 6 else { return false }
                    let x = plot.x + building.ox
                    let y = plot.y + building.oy
                    if shop.facingX {
                        return abs(shop.x - (x + building.bw)) < 1e-9 && shop.y >= y && shop.y <= y + building.bd
                    }
                    return abs(shop.y - (y + building.bd)) < 1e-9 && shop.x >= x && shop.x <= x + building.bw
                }, "\(plot.id) shop must be on an eligible building's street-facing edge")
                XCTAssertLessThanOrEqual(building.h, 6)
            }
        }
    }

    func testPlazasAreDeterministicAndKeepClearingsFreeOfBuildings() {
        let input = snapshot([
            node(name: "plaza-a", tier: .h200, state: "alloc", gpuCount: 4),
            node(name: "plaza-b", tier: .a100, state: "alloc", gpuCount: 2),
        ])
        let first = CityScape.build(snapshot: input)
        let second = CityScape.build(snapshot: input)

        XCTAssertEqual(first.plazas, second.plazas)
        XCTAssertEqual(first.plazas.map(\.blockID), Set(first.plazas.map(\.blockID)).sorted())
        XCTAssertFalse(first.plazas.isEmpty, "fixture blocks are large enough to host a courtyard plaza")
        for plaza in first.plazas {
            let clearArea = CGRect(x: plaza.x - 1.5, y: plaza.y - 1.5, width: 3, height: 3)
            let block = try! XCTUnwrap(first.blocks.first { $0.id == plaza.blockID })
            let host = first.plots.first { plot in
                block.plotIDs.contains(plot.id)
                    && CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d).contains(CGPoint(x: plaza.x, y: plaza.y))
            }
            XCTAssertNotNil(host, "\(plaza.blockID) plaza must sit inside one of its block's plots")
            if let host {
                XCTAssertFalse(host.buildings.contains { building in
                    clearArea.intersects(CGRect(
                        x: host.x + building.ox,
                        y: host.y + building.oy,
                        width: building.bw,
                        height: building.bd
                    ))
                }, "\(plaza.blockID) plaza clearing overlaps a building")
            }
        }
    }

    private func snapshot(_ nodes: [ClusterNode]) -> ClusterSnapshot {
        ClusterSnapshot(generatedAt: .distantPast, nodes: nodes, pending: [])
    }

    private func node(name: String, tier: GPUTier, state: String, gpuCount: Int) -> ClusterNode {
        ClusterNode(name: name, gpuType: tier.shortLabel, profile: tier.rawValue, vramGB: 80, gpuCount: gpuCount, state: state, status: .idle, stateLabel: state, jobs: [])
    }
}

final class CityVoxelWaterfrontTests: XCTestCase {
    private typealias Port = CityVoxelWaterfront
    private typealias Craft = CityVoxelWatercraft

    func testFerryHullNeverCutsTheLandingStageOnEitherLegAtAnyTempo() {
        let deck = Port.deckSpans.map { Port.corners(x: $0.x, y: Port.quayLandY..<$0.edge) }
        let localHull = Self.quad(Craft.ferryBox(center: .zero, angle: 0).footprint)
        for speed in [1.0, 1.6, 2.2] {
            let cycle = 2 * (20 / speed + 3.5)
            for step in 0..<Int(cycle * 20) {
                let date = Date(timeIntervalSinceReferenceDate: Double(step) / 20)
                let ferry = CityVehicleSystem.ferry(date: date, reduceMotion: false, speedMultiplier: speed)
                let axis = Voxels.directions[Craft.ferryAngle(ferry)]
                let c = CGFloat(axis.x), s = CGFloat(axis.y)
                let hull = localHull.map {
                    CGPoint(x: ferry.x + $0.x * c - $0.y * s, y: ferry.y + $0.x * s + $0.y * c)
                }
                for quad in deck where Self.intersects(hull, quad) {
                    XCTFail("ferry at \(ferry.worldPosition) speed \(speed) cuts the landing stage")
                    return
                }
            }
        }
    }

    func testMooredFerryLiesAlongsideTheStage() {
        var angles: Set<Int> = []
        for step in 0..<1000 {
            let date = Date(timeIntervalSinceReferenceDate: Double(step) / 20)
            let ferry = CityVehicleSystem.ferry(date: date, reduceMotion: false)
            guard ferry.isDocked else { continue }
            XCTAssertEqual(ferry.x, CityVehicleSystem.ferryDock.mooring.x, accuracy: 0.05)
            XCTAssertEqual(ferry.y, CityVehicleSystem.ferryDock.mooring.y, accuracy: 0.05)
            angles.insert(Craft.ferryAngle(ferry))
        }
        // Parallel to the stage on both legs: bow downstream or upstream.
        XCTAssertEqual(angles, [Port.angle, (Port.angle + 8) & 15])
    }

    @MainActor
    func testBothCitiesCanReachTheWaterfrontStopsWithoutWalkingOnOpenWater() throws {
        let colby = CityScape.build(snapshot: CityScenario.fixture(.colby, date: CityDioramaFixture.snapshot.generatedAt))
        let colbyPaths = CitySceneStaticPaths(scape: colby)
        let colbyGraph = CityPathGraph(scape: colby, occupancy: colbyPaths.occupancy,
                                      groundBounds: colbyPaths.groundWorldBounds)
        for graph in [CityDioramaFixture.graph, colbyGraph] {
            let hub = try XCTUnwrap(graph.transitHub)
            for role in Port.Stop.allCases {
                let stop = try XCTUnwrap(graph.waterfront[role], "Missing waterfront stop \(role)")
                let path = try XCTUnwrap(graph.path(from: hub, to: stop))
                XCTAssertEqual(graph.nodes[stop].kind, .waterfront)
                for (a, b) in zip(path, path.dropFirst()) {
                    let from = graph.nodes[a], to = graph.nodes[b]
                    XCTAssertTrue(graph.isClear(segmentFrom: CGPoint(x: from.x, y: from.y),
                                                to: CGPoint(x: to.x, y: to.y)))
                }
            }
            let pier = graph.nodes[try XCTUnwrap(graph.waterfront[.pier])]
            XCTAssertEqual(pier.z, try XCTUnwrap(Port.walkingSurface(at: CGPoint(x: pier.x, y: pier.y))))
            XCTAssertFalse(graph.isClear(point: CityVehicleSystem.ferryDock.mooring),
                           "The gangway is not permanent walkable space")
        }
    }

    @MainActor
    func testVisitorsUseTheBenchAndPierAndACommuterDisembarksOnlyWhenMoored() throws {
        let fixture = CityDioramaFixture.self
        let crowd = CityAgentSystem(scape: fixture.scape, graph: fixture.graph, placement: fixture.paths.placement)
        let drivers = CityAgentDrivers()
        func step(_ seconds: TimeInterval) {
            let date = Date(timeIntervalSinceReferenceDate: seconds)
            let ferry = CityVehicleSystem.ferry(date: date, reduceMotion: false)
            crowd.advance(to: date, drivers: drivers, ferry: ferry.portCall)
        }
        step(0)
        let seated = try XCTUnwrap(crowd.frames.first { $0.reasonText == "Sitting on the quay bench" })
        let waiting = try XCTUnwrap(crowd.frames.first { $0.reasonText == "Waiting for the ferry" })
        let graph = fixture.graph
        let bench = graph.nodes[try XCTUnwrap(graph.waterfront[.bench])]
        let landing = graph.nodes[try XCTUnwrap(graph.waterfront[.waiting])]
        XCTAssertEqual(seated.state, .sit)
        XCTAssertEqual(CGPoint(x: seated.x, y: seated.y), CGPoint(x: bench.x, y: bench.y))
        XCTAssertEqual(waiting.state, .wait)
        XCTAssertEqual(CGPoint(x: waiting.x, y: waiting.y), CGPoint(x: landing.x, y: landing.y))
        XCTAssertFalse(crowd.frames.contains { $0.id == "commuter-ferry" })

        step(5.1)
        let passenger = try XCTUnwrap(crowd.frames.first { $0.id == "commuter-ferry" })
        XCTAssertEqual(passenger.reasonText, "Disembarking from the ferry")
        XCTAssertEqual(passenger.x, Port.boardingPoint.x, accuracy: 0.00002)
        XCTAssertEqual(passenger.y, Port.boardingPoint.y, accuracy: 0.00002)
        XCTAssertEqual(passenger.z, Port.boardingZ, accuracy: 0.000001)
        XCTAssertEqual(crowd.frames.first { $0.id == waiting.id }?.reasonText, "Watching the ferry unload")
        for t in stride(from: 5.6, through: 9.0, by: 0.25) {
            step(t)
            let ashore = try XCTUnwrap(crowd.frames.first { $0.id == passenger.id })
            XCTAssertTrue(graph.isClear(point: CGPoint(x: ashore.x, y: ashore.y)))
        }
        let inland = try XCTUnwrap(crowd.frames.first { $0.id == passenger.id })
        XCTAssertGreaterThan(hypot(inland.x - passenger.x, inland.y - passenger.y), 1)
    }

    private static func quad(_ rect: CGRect) -> [CGPoint] {
        [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
         CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)]
    }

    /// Separating-axis test for two convex polygons.
    private static func intersects(_ a: [CGPoint], _ b: [CGPoint]) -> Bool {
        for polygon in [a, b] {
            for i in polygon.indices {
                let p = polygon[i], q = polygon[(i + 1) % polygon.count]
                let axis = CGPoint(x: q.y - p.y, y: p.x - q.x)
                let pa = a.map { $0.x * axis.x + $0.y * axis.y }, pb = b.map { $0.x * axis.x + $0.y * axis.y }
                if (pa.max() ?? 0) <= (pb.min() ?? 0) || (pb.max() ?? 0) <= (pa.min() ?? 0) { return false }
            }
        }
        return true
    }

}
