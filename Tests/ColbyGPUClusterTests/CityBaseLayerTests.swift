import CoreGraphics
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityBaseLayerTests: XCTestCase {
    func testScreenTransformMapsRenderedCameraIntoDisplayedCamera() {
        let rendered = CityCamera(scale: 2, translation: CGSize(width: 13, height: -7))
        let displayed = CityCamera(scale: 3, translation: CGSize(width: 31, height: 17))
        let transformed = CGPoint(x: 40, y: 20).applying(
            CityBaseLayerPolicy.screenTransform(from: rendered, to: displayed)
        )

        XCTAssertEqual(transformed.x, 71.5, accuracy: 0.000_001)
        XCTAssertEqual(transformed.y, 57.5, accuracy: 0.000_001)
    }

    func testScreenTransformIsIdentityForInvalidScales() {
        let valid = CityCamera(scale: 1, translation: .zero)
        let invalid = CityCamera(scale: .nan, translation: .zero)

        XCTAssertEqual(
            CityBaseLayerPolicy.screenTransform(from: valid, to: invalid),
            .identity
        )
    }

    func testKeyExcludesCameraOccupancyAndDensity() {
        let date = Date(timeIntervalSinceReferenceDate: 700_000_000)
        let node = ClusterNode(
            name: "n4", gres: [], state: "MIXED", status: .partial, stateLabel: "Mixed",
            jobs: [], cpu: SchedulerAllocation(total: 64, allocated: 8),
            memoryMB: SchedulerAllocation(total: 100, allocated: 20), kind: .cpu
        )
        let snapshot = ClusterSnapshot(generatedAt: date, nodes: [], pending: [], cpuNodes: [node])
        let scape = CityScape.build(snapshot: snapshot)
        let busyNode = ClusterNode(
            name: "n4", gres: [], state: "MIXED", status: .busy, stateLabel: "Busy",
            jobs: [],
            cpu: SchedulerAllocation(total: 64, allocated: 40),
            memoryMB: SchedulerAllocation(total: 100, allocated: 90), kind: .cpu
        )
        let busy = ClusterSnapshot(generatedAt: date, nodes: [], pending: [], cpuNodes: [busyNode])
        let busyScape = CityScape.build(snapshot: busy)
        let viewport = CGSize(width: 800, height: 600)
        let camera = CityCamera(scale: 1.1, translation: CGSize(width: 12, height: -4))
        let moved = CityCamera(scale: 1.15, translation: CGSize(width: 40, height: 18))

        let idleKey = CityBaseRenderKey.make(
            scape: scape, geometrySignature: CityScape.geometrySignature(of: snapshot),
            stages: ["n4": 1], viewport: viewport, displayScale: 2, paletteBucket: 40,
            camera: camera, band: .province, storm: false
        )
        let jobKey = CityBaseRenderKey.make(
            scape: busyScape, geometrySignature: CityScape.geometrySignature(of: busy),
            stages: ["n4": 9], viewport: viewport, displayScale: 2, paletteBucket: 40,
            camera: moved, band: .province, storm: false
        )
        XCTAssertEqual(idleKey.geometrySignature, jobKey.geometrySignature)
        XCTAssertFalse(idleKey.geometrySignature.contains("occupancy"))
        // A small camera nudge that stays inside the same scale bucket and
        // snapped tile must not change the plate key. Job/density changes never do.
        if idleKey.scaleBucket == jobKey.scaleBucket, idleKey.tile == jobKey.tile {
            XCTAssertEqual(idleKey, jobKey)
        } else {
            XCTAssertEqual(idleKey.geometrySignature, jobKey.geometrySignature)
            XCTAssertEqual(idleKey.paletteBucket, jobKey.paletteBucket)
        }

        let jobOnly = CityBaseRenderKey.make(
            scape: busyScape, geometrySignature: CityScape.geometrySignature(of: snapshot),
            stages: ["n4": 9], viewport: viewport, displayScale: 2, paletteBucket: 40,
            camera: camera, band: .province, storm: false
        )
        XCTAssertEqual(idleKey, jobOnly, "job-only snapshot change must keep the plate key")
    }

    func testKeyTracksBandAndStormAtTheSameScaleBucket() {
        let viewport = CGSize(width: 800, height: 600)
        // 1.15 sits inside the city→province hysteresis window, so either
        // band may be displayed at the very same scale bucket.
        let camera = CityCamera(scale: 1.15, translation: .zero)
        func key(_ band: ZoomBand, storm: Bool) -> CityBaseRenderKey {
            CityBaseRenderKey.make(
                scape: CityDioramaFixture.scape, geometrySignature: "fixture", stages: [:], viewport: viewport,
                displayScale: 2, paletteBucket: 40, camera: camera, band: band, storm: storm
            )
        }
        let province = key(.province, storm: false)
        let city = key(.city, storm: false)
        let stormy = key(.province, storm: true)
        XCTAssertEqual(province.scaleBucket, city.scaleBucket)
        XCTAssertEqual(province.scaleBucket, stormy.scaleBucket)
        XCTAssertEqual(province.tile, city.tile)
        XCTAssertNotEqual(province, city)
        XCTAssertNotEqual(province, stormy)
        let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: viewport)
        XCTAssertTrue(CityBaseLayerPolicy.needsRequest(displayed: province, desired: city, visible: visible, scale: 1.15))
        XCTAssertTrue(CityBaseLayerPolicy.needsRequest(displayed: province, desired: stormy, visible: visible, scale: 1.15))
        XCTAssertFalse(CityBaseLayerPolicy.needsRequest(displayed: stormy, desired: stormy, visible: visible, scale: 1.15))
    }

    func testRequestOnlyOnTileExitOrScaleDivergence() {
        let camera = CityCamera(scale: 1, translation: .zero)
        let viewport = CGSize(width: 800, height: 600)
        let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: viewport)
        let key = CityBaseRenderKey(
            geometrySignature: "campus",
            paletteBucket: 12,
            displayScale: 2,
            scaleBucket: CityBaseLayerPolicy.scaleBucket(for: 1),
            tile: CityBaseLayerPolicy.tileRect(visible: visible, content: .infinite),
            content: .infinite, band: .city, storm: false
        )
        XCTAssertFalse(
            CityBaseLayerPolicy.needsRequest(displayed: key, desired: key, visible: visible, scale: 1)
        )

        let ribbon = CGSize(width: 800, height: 640)
        let ribbonVisible = CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: ribbon)
        XCTAssertFalse(
            CityBaseLayerPolicy.needsRequest(displayed: key, desired: key, visible: ribbonVisible, scale: 1),
            "ribbon-sized viewport growth must stay inside the cached tile margin"
        )

        let panned = CityCamera(scale: 1, translation: CGSize(width: 900, height: 0))
        let pannedVisible = CityBaseLayerPolicy.visibleProjectedRect(camera: panned, viewport: viewport)
        XCTAssertTrue(
            CityBaseLayerPolicy.needsRequest(displayed: key, desired: key, visible: pannedVisible, scale: 1)
        )

        XCTAssertFalse(CityBaseLayerPolicy.scaleDiverges(1, from: 1.3))
        XCTAssertTrue(CityBaseLayerPolicy.scaleDiverges(1, from: 1.5))
        XCTAssertTrue(
            CityBaseLayerPolicy.needsRequest(displayed: key, desired: key, visible: visible, scale: 1.5)
        )
    }

    func testUncoveredTileEdgesAndChangedTopologyNeverReachTheScreen() {
        let landed = key(scale: 1)
        let visible = CGRect(x: 100, y: 20, width: 300, height: 260)
        XCTAssertTrue(CityBaseLayerPolicy.canDisplay(landed, for: landed, visible: visible))
        XCTAssertFalse(CityBaseLayerPolicy.canDisplay(landed, for: landed, visible: visible.offsetBy(dx: 0.1, dy: 0)))
        var changed = landed
        changed.renderStyle = .sprites
        XCTAssertFalse(CityBaseLayerPolicy.canDisplay(landed, for: changed, visible: visible))
        for (topology, content) in [("different", CGRect.infinite), ("campus", landed.tile)] {
            let incompatible = CityBaseRenderKey(geometrySignature: topology, paletteBucket: 42, displayScale: 2,
                                                 scaleBucket: 1, tile: landed.tile, content: content, band: .city, storm: false)
            XCTAssertFalse(CityBaseLayerPolicy.canDisplay(landed, for: incompatible, visible: visible))
        }
    }

    func testSameRungZoomRefinesToDeviceScaleAndBandStyleAndCoverageBypassSettleDelay() {
        let original = key(scale: 1.4)
        let landed = CityBaseFrame(key: original, image: Self.image(color: 1), pixelScale: 2.2)
        let visible = CGRect(x: 80, y: 80, width: 160, height: 140)
        func delay(_ key: CityBaseRenderKey, _ scale: CGFloat, _ moving: Bool = true, dx: CGFloat = 0) -> Duration? {
            CityBaseLayerPolicy.requestDelay(displayed: landed, desired: key, visible: visible.offsetBy(dx: dx, dy: 0),
                                             scale: scale, interacting: moving)
        }
        XCTAssertNil(delay(original, 1.1))
        XCTAssertEqual(delay(original, 1.16), .milliseconds(100))
        XCTAssertEqual(delay(original, 1.16, false), .zero)
        XCTAssertEqual(delay(original, 1.1, dx: 161), .zero)
        var style = original
        style.renderStyle = .sprites
        XCTAssertEqual(delay(style, 1.1), .zero)
        let band = CityBaseRenderKey(geometrySignature: "campus", paletteBucket: 42, displayScale: 2,
                                     scaleBucket: 1.4, tile: original.tile, content: .infinite, band: .province, storm: false)
        XCTAssertEqual(delay(band, 1.1), .zero)
        XCTAssertEqual(CityVoxelFrame.rasterStride(cameraScale: 0.9, displayScale: 1), 3)
        XCTAssertEqual(CityVoxelFrame.rasterStride(cameraScale: 0.9, displayScale: 2), 2)
        XCTAssertEqual(CityVoxelFrame.rasterStride(cameraScale: 1.5, displayScale: 2), 1)
    }

    func testRasterPaddingDoesNotStretchPixelsAtFractionalZoom() throws {
        let tile = CGRect(x: -13, y: -18, width: 31.21, height: 17.067)
        let key = CityBaseRenderKey(geometrySignature: "fixture", paletteBucket: 48, displayScale: 2,
                                    scaleBucket: 1.4, tile: tile, content: .infinite, band: .city, storm: false)
        let camera = CityCamera(scale: 1.13, translation: .zero)
        let plate = try XCTUnwrap(CityGroundPlate.render(.init(scape: CityDioramaFixture.scape,
            staticPaths: CityDioramaFixture.paths, sample: CityPalette.sample(t: 0.5), key: key, cameraScale: camera.scale)))
        let destination = CityBaseLayerPolicy.destinationRect(tile: plate.projectedRect, camera: camera)
        XCTAssertEqual(destination.width * 2, CGFloat(plate.image.width), accuracy: 1e-9)
        XCTAssertEqual(destination.height * 2, CGFloat(plate.image.height), accuracy: 1e-9)
        XCTAssertEqual(plate.projectedRect.origin, tile.origin)
        XCTAssertTrue(plate.projectedRect.contains(tile))
    }

    func testFastPanUsesOneWholeCompatibleOverviewUntilDetailLands() async throws {
        let coordinator = CityBaseRenderCoordinator()
        let content = CGRect(x: -800, y: -200, width: 1600, height: 600)
        let detail = CityBaseRenderKey(geometrySignature: "campus", paletteBucket: 42, displayScale: 2,
                                       scaleBucket: 4, tile: CGRect(x: 0, y: 0, width: 400, height: 300),
                                       content: content, band: .street, storm: false)
        let startup = try XCTUnwrap(CityBaseDemand(desired: detail, visible: detail.tile, scale: 4,
                                                  displayed: nil, interacting: false, fit: 0.5))
        XCTAssertEqual(startup.key.tile, content)
        let overview = startup.key
        coordinator.request(key: overview, delay: .zero) { Self.plate(key: overview, color: 1) }
        for _ in 0..<40 where coordinator.frame == nil { try await Task.sleep(for: .milliseconds(5)) }
        coordinator.request(key: detail, delay: .zero) { Self.plate(key: detail, color: 2) }
        for _ in 0..<40 where coordinator.frame?.key != detail { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(coordinator.displayFrame(for: detail, visible: detail.tile)?.key, detail)
        let panned = detail.tile.offsetBy(dx: 24, dy: 0)
        XCTAssertEqual(coordinator.displayFrame(for: detail, visible: panned)?.key, overview)
    }

    func testStaleFrameKeepsDisplayingWhileReplacementIsPending() async {
        let coordinator = CityBaseRenderCoordinator()
        let first = key(scale: 1)
        coordinator.request(key: first, delay: .zero) { Self.plate(key: first, color: 1) }
        for _ in 0..<40 where coordinator.frame == nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(coordinator.frame?.key, first)

        let second = key(scale: 2)
        coordinator.request(key: second, delay: .milliseconds(80)) {
            Thread.sleep(forTimeInterval: 0.05)
            return Self.plate(key: second, color: 2)
        }
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(coordinator.frame?.key, first, "stale plate stays visible while the next plate is pending")
        XCTAssertTrue(CityBaseLayerPolicy.canDisplay(first, for: second, visible: first.tile))

        for _ in 0..<40 where coordinator.frame?.key != second {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(coordinator.frame?.key, second)
    }

    func testCancelledRasterRetainsItsSlotAndOnlyLatestPendingCropRuns() async throws {
        let coordinator = CityBaseRenderCoordinator()
        let probe = RenderProbe()
        let release = DispatchSemaphore(value: 0)
        let first = key(scale: 1)
        coordinator.request(key: first, delay: .zero) {
            probe.record(tileX: 0, onMain: Thread.isMainThread)
            _ = release.wait(timeout: .now() + 2)
            return Self.plate(key: first, color: 1)
        }
        for _ in 0..<40 where probe.renderCount == 0 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(probe.renderCount, 1)
        coordinator.cancel()
        for index in 1...3 {
            let crop = key(scale: 2, tileShift: CGFloat(index))
            coordinator.request(key: crop, delay: .zero) {
                probe.record(tileX: crop.tile.minX, onMain: Thread.isMainThread)
                return Self.plate(key: crop, color: 2)
            }
        }
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(probe.renderCount, 1, "Cancellation must not let a second raster run alongside the first")
        XCTAssertNil(coordinator.frame)
        release.signal()
        for _ in 0..<40 where coordinator.frame == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(probe.renderCount, 2)
        XCTAssertEqual(coordinator.frame?.key.tile.minX, 3)
    }

    func testDebounceCoalescesBurstsAndRenderRunsOffMainThread() async {
        let coordinator = CityBaseRenderCoordinator()
        let probe = RenderProbe()

        for index in 0..<12 {
            let requested = key(scale: 1, tileShift: CGFloat(index))
            coordinator.request(key: requested, delay: .milliseconds(80)) {
                probe.record(tileX: requested.tile.minX, onMain: Thread.isMainThread)
                return Self.plate(key: requested, color: UInt8(index))
            }
        }
        try? await Task.sleep(for: .milliseconds(220))

        XCTAssertEqual(probe.renderCount, 1, "debounce must coalesce a burst into the final request")
        XCTAssertEqual(coordinator.frame?.key.tile.minX, 11)
        XCTAssertFalse(probe.sawMainThread, "plate render work must run off the main thread")
    }

    func testReferenceViewsRasterizeOneToOneWithinTextureAndMemoryBudget() {
        let scape = CityDioramaFixture.scape
        let paths = CityDioramaFixture.paths
        let content = CityBaseLayerPolicy.contentBounds(staticPaths: paths)
        func camera(_ size: CGSize, scale: CGFloat?, focus: String? = nil, titan: Bool = false) -> CityCamera {
            var camera = CityCamera.fitting(
                worldScreenBounds: CitySceneView.framedWorldBounds(scape: scape, staticPaths: paths),
                in: size,
                margin: 24,
                labelInset: 30
            )
            camera.zoom(by: (scale ?? camera.scale) / camera.scale, anchor: CGPoint(x: size.width / 2, y: size.height / 2))
            var center: CGPoint?
            if let focus, let plot = scape.plots.first(where: { $0.node.name == focus }) {
                center = IsoProjection.project(plot.x + plot.w / 2, plot.y + plot.d / 2)
            }
            if titan {
                let bounds = CityRenderer.sleepingTitanGeometry(worldBounds: paths.groundWorldBounds, wake: 0, breath: 0).renderBounds
                center = CGPoint(x: bounds.midX, y: bounds.midY)
            }
            if let center {
                camera.translation = CGSize(
                    width: size.width / 2 - center.x * camera.scale,
                    height: size.height / 2 - center.y * camera.scale
                )
            }
            return camera
        }
        let cases: [(name: String, size: CGSize, camera: CityCamera)] = [
            ("default", CGSize(width: 1600, height: 1000), camera(CGSize(width: 1600, height: 1000), scale: nil)),
            ("panel", CGSize(width: 460, height: 420), camera(CGSize(width: 460, height: 420), scale: nil)),
            ("street-n5", CGSize(width: 1200, height: 800), camera(CGSize(width: 1200, height: 800), scale: 3.5, focus: "n5")),
            ("drained-n10", CGSize(width: 1200, height: 800), camera(CGSize(width: 1200, height: 800), scale: 3, focus: "n10")),
            ("titan", CGSize(width: 1200, height: 800), camera(CGSize(width: 1200, height: 800), scale: 2.5, titan: true)),
        ]
        for (name, size, camera) in cases {
            let key = CityBaseRenderKey.make(
                scape: scape, geometrySignature: "fixture", stages: [:], viewport: size,
                displayScale: 2, paletteBucket: 0, camera: camera, band: ZoomBand(scale: camera.scale), storm: false,
                content: content
            )
            let raster = CityBaseLayerPolicy.rasterSize(tile: key.tile, scaleBucket: camera.scale, displayScale: 2)
            XCTAssertEqual(raster.pixelScale, camera.scale * 2, accuracy: 0.000_1, "\(name) must stay 1:1")
            XCTAssertLessThanOrEqual(max(raster.width, raster.height), CityBaseLayerPolicy.maxTextureSide, name)
            if name == "default" {
                XCTAssertLessThanOrEqual(raster.width * raster.height * 4, 40 << 20, "default-fit plate must stay under 40 MB")
            }
            let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: size)
            XCTAssertFalse(
                CityBaseLayerPolicy.needsRequest(displayed: key, desired: key, visible: visible, scale: camera.scale),
                "\(name): a freshly keyed plate must cover its own view"
            )
        }
    }

    func testRetinaStreetZoomSacrificesPanSlackBeforeVisibleResolution() {
        let viewport = CGSize(width: 1920, height: 1080)
        let camera = CityCamera(scale: 4, translation: CGSize(width: -431, height: -135))
        let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: viewport)
        let key = CityBaseRenderKey.make(scape: CityDioramaFixture.scape, geometrySignature: "large", stages: [:],
                                         viewport: viewport, displayScale: 2, paletteBucket: 48, camera: camera,
                                         band: .street, storm: false)
        XCTAssertTrue(key.tile.contains(visible))
        let raster = CityBaseLayerPolicy.rasterSize(tile: key.tile, scaleBucket: camera.scale, displayScale: key.displayScale)
        XCTAssertEqual(raster.pixelScale, 8, accuracy: 0.0001)
        XCTAssertLessThanOrEqual(raster.width, CityBaseLayerPolicy.maxTextureSide)
        XCTAssertTrue(CityBaseLayerPolicy.covers(key, desired: key, visible: visible, scale: camera.scale))
    }

    func testOversizedTileDropsDensityInsteadOfExceedingTextureCap() {
        let tile = CGRect(x: 0, y: 0, width: 3000, height: 1500)
        let raster = CityBaseLayerPolicy.rasterSize(tile: tile, scaleBucket: 1, displayScale: 2)
        XCTAssertEqual(raster.width, 4096)
        XCTAssertLessThanOrEqual(raster.height, 4096)
        XCTAssertEqual(raster.pixelScale, 4096.0 / 3000.0, accuracy: 0.001)
    }

    func testTileSidesClampedToContentAlwaysCover() {
        let content = CGRect(x: 0, y: 0, width: 4000, height: 3000)
        let viewport = CGSize(width: 800, height: 600)
        let nearLeft = CityCamera(scale: 1, translation: CGSize(width: 100, height: -1000))
        let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: nearLeft, viewport: viewport)
        let key = CityBaseRenderKey(
            geometrySignature: "campus", paletteBucket: 0, displayScale: 2, scaleBucket: 1,
            tile: CityBaseLayerPolicy.tileRect(visible: visible, content: content),
            content: content, band: .city, storm: false
        )
        XCTAssertEqual(key.tile.minX, content.minX, "tile must clamp to the content edge instead of rasterizing sky")
        XCTAssertTrue(content.contains(key.tile))

        // Panning far past the clamped left edge reveals only empty sky there.
        let pastEdge = CityCamera(scale: 1, translation: CGSize(width: 450, height: -1000))
        let pastVisible = CityBaseLayerPolicy.visibleProjectedRect(camera: pastEdge, viewport: viewport)
        XCTAssertFalse(CityBaseLayerPolicy.needsRequest(displayed: key, desired: key, visible: pastVisible, scale: 1))
        let unclamped = CityBaseRenderKey(
            geometrySignature: "campus", paletteBucket: 0, displayScale: 2, scaleBucket: 1,
            tile: key.tile, content: .infinite, band: .city, storm: false
        )
        XCTAssertTrue(CityBaseLayerPolicy.needsRequest(displayed: unclamped, desired: unclamped, visible: pastVisible, scale: 1))

        // A non-clamped side still re-requests once the view nears it.
        let pannedRight = CityCamera(scale: 1, translation: CGSize(width: -200, height: -1000))
        let rightVisible = CityBaseLayerPolicy.visibleProjectedRect(camera: pannedRight, viewport: viewport)
        XCTAssertTrue(CityBaseLayerPolicy.needsRequest(displayed: key, desired: key, visible: rightVisible, scale: 1))

        // A view entirely off the content needs no plate pixels at all.
        let offWorld = CityCamera(scale: 1, translation: CGSize(width: 5000, height: -1000))
        let offVisible = CityBaseLayerPolicy.visibleProjectedRect(camera: offWorld, viewport: viewport)
        XCTAssertFalse(CityBaseLayerPolicy.needsRequest(displayed: key, desired: key, visible: offVisible, scale: 1))
    }

    func testKeepMarginLeavesPanSlackBeforeRerequest() {
        let viewport = CGSize(width: 800, height: 600)
        let camera = CityCamera(scale: 1, translation: .zero)
        let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: viewport)
        let key = CityBaseRenderKey(
            geometrySignature: "campus", paletteBucket: 0, displayScale: 2, scaleBucket: 1,
            tile: CityBaseLayerPolicy.tileRect(visible: visible, content: .infinite), content: .infinite, band: .city, storm: false
        )
        let slack = (CityBaseLayerPolicy.panMarginFraction - CityBaseLayerPolicy.keepMarginFraction) * 800
        for direction in [CGSize(width: 1, height: 0), CGSize(width: -1, height: 0), CGSize(width: 0, height: 1), CGSize(width: 0, height: -1)] {
            let small = CityCamera(scale: 1, translation: CGSize(width: direction.width * slack * 0.9, height: direction.height * slack * 0.9))
            XCTAssertFalse(CityBaseLayerPolicy.needsRequest(
                displayed: key, desired: key,
                visible: CityBaseLayerPolicy.visibleProjectedRect(camera: small, viewport: viewport), scale: 1
            ), "pan of 90% of the slack toward \(direction) must reuse the plate")
            let large = CityCamera(scale: 1, translation: CGSize(width: direction.width * 800 * 0.3, height: direction.height * 800 * 0.3))
            XCTAssertTrue(CityBaseLayerPolicy.needsRequest(
                displayed: key, desired: key,
                visible: CityBaseLayerPolicy.visibleProjectedRect(camera: large, viewport: viewport), scale: 1
            ), "pan past the pan margin toward \(direction) must re-request")
        }
    }

    func testNearestSamplingOnlyWhenPlateMapsOneToOne() {
        XCTAssertTrue(CityBaseLayerPolicy.samplesOneToOne(pixelScale: 0.5253376803078758, cameraScale: 0.2626688401539379, displayScale: 2))
        XCTAssertFalse(CityBaseLayerPolicy.samplesOneToOne(pixelScale: 2, cameraScale: 1.3, displayScale: 2))
        XCTAssertFalse(CityBaseLayerPolicy.samplesOneToOne(pixelScale: 2, cameraScale: 0.75, displayScale: 2))
    }

    func testPlatePaintsNothingOutsideContentBounds() throws {
        let scape = CityDioramaFixture.scape
        let paths = CityDioramaFixture.paths
        let content = CityBaseLayerPolicy.contentBounds(staticPaths: paths)
        let outer = content.insetBy(dx: -content.width * 0.1, dy: -content.height * 0.1)
        let key = CityBaseRenderKey(
            geometrySignature: "fixture", paletteBucket: 0, displayScale: 1, scaleBucket: 0.1,
            tile: outer, content: .infinite, band: .province, storm: false
        )
        let sample = CityPalette.frame(date: Date(timeIntervalSince1970: 1_765_400_000), demo: false).sample
        let plate = try XCTUnwrap(CityGroundPlate.render(CityGroundPlateRequest(
            scape: scape, staticPaths: paths, sample: sample, key: key, cameraScale: 0.1
        )))
        let image = plate.image
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        // Content rect in plate pixels (row 0 = top), padded by one pixel.
        let minX = Int(floor((content.minX - outer.minX) * plate.pixelScale)) - 1
        let maxX = Int(ceil((content.maxX - outer.minX) * plate.pixelScale)) + 1
        let minY = Int(floor((content.minY - outer.minY) * plate.pixelScale)) - 1
        let maxY = Int(ceil((content.maxY - outer.minY) * plate.pixelScale)) + 1
        var painted = 0, outside = 0
        for y in 0..<height {
            for x in 0..<width where pixels[(y * width + x) * 4 + 3] > 0 {
                painted += 1
                if x < minX || x > maxX || y < minY || y > maxY { outside += 1 }
            }
        }
        XCTAssertGreaterThan(painted, 0)
        XCTAssertEqual(outside, 0, "content bounds must enclose every painted plate pixel")
    }

    func testStormGradesExposedBedrockAndChasmStone() throws {
        let scape = CityScape.build(snapshot: CityRenderHarness.colbySnapshot())
        let paths = CitySceneStaticPaths(scape: scape)
        let bounds = paths.groundWorldBounds
        let chasm = try XCTUnwrap(CityRenderer.worksChasmBounds(
            plots: scape.plots.filter(\.isCivic), groundWorldBounds: bounds, gate: scape.worksGate
        ))
        let sample = CityPalette.sample(t: 0.5)

        func reds(at points: [CGPoint], storm: Bool) throws -> [UInt8] {
            let tile = points.reduce(CGRect.null) { $0.union(CGRect(x: $1.x - 1, y: $1.y - 1, width: 2, height: 2)) }
            let key = CityBaseRenderKey(
                geometrySignature: "fixture", paletteBucket: 48, displayScale: 1, scaleBucket: 2,
                tile: tile, content: .infinite, band: .city, storm: storm
            )
            let plate = try XCTUnwrap(CityGroundPlate.render(CityGroundPlateRequest(
                scape: scape, staticPaths: paths, sample: sample, key: key, cameraScale: 2
            )))
            let data = try XCTUnwrap(plate.image.dataProvider?.data) as Data
            return points.map { point in
                let x = Int((point.x - tile.minX) * plate.pixelScale)
                let y = Int((point.y - tile.minY) * plate.pixelScale)
                return data[y * plate.image.bytesPerRow + 4 * x]
            }
        }

        let cutTop = IsoProjection.project(bounds.midX + 0.75, bounds.maxY)
        let northRim = IsoProjection.project(chasm.midX, chasm.minY)
        let gate = try XCTUnwrap(scape.worksGate)
        let landingTop = gate.y - 2
        let landing = IsoProjection.project(chasm.minX + 2, landingTop + 0.5 * max(1.8, chasm.minY - landingTop), 0.04)
        let samples = [
            [CGFloat(3), 11, 23, 36, 47].map { CGPoint(x: cutTop.x, y: cutTop.y + $0) },
            [CGFloat(0), 6, 17, 24].map { CGPoint(x: northRim.x, y: northRim.y + $0) },
            [landing],
        ]
        for points in samples {
            let dry = try reds(at: points, storm: false)
            let wet = try reds(at: points, storm: true)
            for (clear, overcast) in zip(dry, wet) {
                XCTAssertGreaterThan(Int(clear) - Int(overcast), 10, "Exposed stone should cool in daytime storms")
            }
        }
    }

    func testCancellationBeforeDelayDoesNotRender() async {
        let coordinator = CityBaseRenderCoordinator()
        let probe = RenderProbe()
        let requestedKey = key(scale: 1)
        coordinator.request(key: requestedKey, delay: .milliseconds(80)) {
            probe.record(tileX: 0, onMain: Thread.isMainThread)
            return Self.plate(key: requestedKey, color: 1)
        }
        coordinator.cancel()
        try? await Task.sleep(for: .milliseconds(140))
        XCTAssertEqual(probe.renderCount, 0)
        XCTAssertNil(coordinator.frame)
    }

    private func key(scale: CGFloat, tileShift: CGFloat = 0) -> CityBaseRenderKey {
        CityBaseRenderKey(
            geometrySignature: "campus",
            paletteBucket: 42,
            displayScale: 2,
            scaleBucket: scale,
            tile: CGRect(x: tileShift, y: 0, width: 400, height: 300),
            content: .infinite, band: .city, storm: false
        )
    }

    private nonisolated final class RenderProbe: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        private var main = false
        var renderCount: Int { lock.withLock { count } }
        var sawMainThread: Bool { lock.withLock { main } }

        func record(tileX: CGFloat, onMain: Bool) {
            lock.lock()
            count += 1
            main = main || onMain
            lock.unlock()
            _ = tileX
        }
    }

    nonisolated private static func plate(key: CityBaseRenderKey, color: UInt8) -> CityBaseFrame {
        CityBaseFrame(key: key, image: image(color: color), pixelScale: 2)
    }

    nonisolated private static func image(color: UInt8) -> CGImage {
        let data = Data([color, color, color, 255])
        let provider = CGDataProvider(data: data as CFData)!
        return CGImage(
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )!
    }
}
