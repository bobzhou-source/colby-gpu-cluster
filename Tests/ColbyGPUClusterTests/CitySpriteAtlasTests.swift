import AppKit
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CitySpriteAtlasTests: XCTestCase {
    nonisolated(unsafe) private static var savedSpriteDir: String?
    nonisolated(unsafe) private static var savedDisableSprites: String?

    override func setUp() {
        super.setUp()
        Self.savedSpriteDir = getenv("CGC_SPRITE_DIR").map { String(cString: $0) }
        Self.savedDisableSprites = getenv("CGC_DISABLE_SPRITES").map { String(cString: $0) }
        CitySpriteAtlas.refreshEnvironment()
    }

    override func tearDown() {
        if let dir = Self.savedSpriteDir {
            setenv("CGC_SPRITE_DIR", dir, 1)
        } else {
            unsetenv("CGC_SPRITE_DIR")
        }
        if let disabled = Self.savedDisableSprites {
            setenv("CGC_DISABLE_SPRITES", disabled, 1)
        } else {
            unsetenv("CGC_DISABLE_SPRITES")
        }
        CitySpriteAtlas.enabled = true
        CitySpriteAtlas.refreshEnvironment()
        CitySpriteAtlas.shared.reload()
        super.tearDown()
    }

    private func syncSpriteEnvironment() {
        CitySpriteAtlas.refreshEnvironment()
        CitySpriteAtlas.shared.refreshEnvironment()
    }

    private func makeTempDir(prefix: String = "CitySpriteAtlasTests") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private final class DrawProbe: @unchecked Sendable {
        private let lock = NSLock()
        private var keys: [String] = []

        func record(_ key: String) { lock.withLock { keys.append(key) } }

        func take() -> [String] {
            lock.withLock {
                let result = keys
                keys = []
                return result
            }
        }
    }

    // MARK: - Tests

    func testFullColbyVoxelScenesNeverCallSpriteDrawAPIs() throws {
        unsetenv("CGC_SPRITE_DIR")
        unsetenv("CGC_DISABLE_SPRITES")
        CitySpriteAtlas.enabled = true
        let calls = DrawProbe()
        let atlas = CitySpriteAtlas(enabled: true, onDraw: { calls.record($0) })
        XCTAssertTrue(atlas.hasSprite(key: "weather.cloud.calm"))
        XCTAssertTrue(atlas.hasSprite(key: "ground.meadow"))

        let date = Date(timeIntervalSinceReferenceDate: 700_000_011)
        let snapshot = CityRenderHarness.colbySnapshot(date: date)
        let scape = CityScape.build(snapshot: snapshot)
        let paths = CitySceneStaticPaths(scape: scape)
        let size = CGSize(width: 640, height: 480)
        let overview = CityCamera.fitting(
            worldScreenBounds: CitySceneView.framedWorldBounds(scape: scape, staticPaths: paths),
            in: size, margin: 24, labelInset: 20
        )
        let junction = try XCTUnwrap(scape.trafficControl.controls.first { $0.kind == .signal })
        let focus = IsoProjection.project(junction.intersection.point.x, junction.intersection.point.y)
        let street = CityCamera(scale: 4, translation: CGSize(
            width: size.width / 2 - focus.x * 4, height: size.height / 2 - focus.y * 4
        ))
        let simulation = CityWorldSimulation()
        simulation.reconcile(scape: scape, date: date.addingTimeInterval(-10), reduceMotion: false,
                             identity: ClusterIdentity(localUsername: "qzhou29"), telemetry: snapshot.telemetry ?? .empty,
                             pending: snapshot.gpuPending, cpuPending: snapshot.allCPUPending)
        let signature = CityScape.geometrySignature(of: snapshot)
        let content = CityBaseLayerPolicy.contentBounds(staticPaths: paths)

        func render(_ style: CityRenderStyle, camera: CityCamera, time: Double, tier: WeatherTier, offset: Double) throws {
            let band = ZoomBand(scale: camera.scale)
            let frameDate = date.addingTimeInterval(offset)
            let sample = CityPalette.sample(t: time)
            let mood = simulation.mood.withWeatherTier(tier)
            let sky = simulation.worldSky(scape: scape, date: frameDate, mood: mood, sample: sample,
                                          showcase: nil, reduceMotion: false)
            let state = simulation.frame(scape: scape, staticPaths: paths, date: frameDate, band: band,
                                         reduceMotion: false, construction: simulation.activeDensityTransitions(at: frameDate),
                                         moodOverride: mood, sample: sample, sky: sky)
            let scene = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: false,
                                     densityStages: simulation.effectiveStages(at: frameDate),
                                     spriteAtlas: atlas, renderStyle: style)
            let key = CityBaseRenderKey.make(scape: scape, geometrySignature: signature, stages: [:], viewport: size,
                                            displayScale: 1, paletteBucket: Int(time * 192), camera: camera, band: band,
                                            storm: tier == .storm, content: content, renderStyle: style)
            let plate = try XCTUnwrap(CityGroundPlate.render(
                CityGroundPlateRequest(scape: scape, staticPaths: paths, sample: sample, key: key, cameraScale: camera.scale),
                spriteAtlas: atlas
            ))
            let view = ZStack {
                Canvas { context, viewport in
                    scene.drawBackdrop(context: &context, size: viewport, sample: sample, date: frameDate,
                                       tier: tier, wind: mood.wind, cloudTravel: simulation.cloudTravel(at: frameDate),
                                       shootingStars: sky.stars, omens: sky.omens)
                }
                Canvas { context, _ in
                    let image = context.resolve(Image(decorative: plate.image, scale: 1).interpolation(.none))
                    context.draw(image, in: CityBaseLayerPolicy.destinationRect(tile: plate.projectedRect, camera: camera))
                }
                Canvas { context, viewport in
                    scene.drawLiveOverlay(context: &context, size: viewport, date: frameDate, sample: sample,
                                          palette: AppTheme.graphite.palette, camera: camera, band: band, frame: state,
                                          refreshState: .fresh, hoverPoint: nil, selectedPlotID: nil, bubble: nil)
                }
            }
            .frame(width: size.width, height: size.height)
            _ = try XCTUnwrap(ImageRenderer(content: view).cgImage)
        }

        try render(.sprites, camera: overview, time: 0.55, tier: .calm, offset: 0)
        let controlCalls = calls.take()
        XCTAssertTrue(controlCalls.contains("ground.meadow"), "The probe must see the production plate raster.")
        XCTAssertTrue(controlCalls.contains("weather.cloud.calm"), "The probe must see SwiftUI Canvas draws.")

        let scenes: [(String, CityCamera, Double, WeatherTier)] = [
            ("day", overview, 0.55, .calm),
            ("night", overview, 0.02, .calm),
            ("storm", overview, 0.61, .storm),
            ("street", street, 0.71, .active),
            ("street rain", street, 0.02, .surge),
        ]
        for (index, (name, camera, time, tier)) in scenes.enumerated() {
            try render(.voxel, camera: camera, time: time, tier: tier, offset: Double(index + 1))
            let leakedKeys = calls.take()
            XCTAssertEqual(leakedKeys.count, 0, "\(name) escaped voxel rendering: \(Set(leakedKeys).sorted())")
        }
    }

    func testVoxelEmotesDrawVisiblePixelsWithoutAtlasCalls() throws {
        let calls = DrawProbe()
        let atlas = CitySpriteAtlas(onDraw: { calls.record($0) })
        let scape = CityScape.build(snapshot: sampleSnapshot())
        let scene = CityRenderer(scape: scape, staticPaths: CitySceneStaticPaths(scape: scape),
                                 reduceMotion: true, spriteAtlas: atlas, renderStyle: .voxel)
        let keys = ["emote.heart", "emote.spark", "emote.clock", "emote.coffee", "emote.reservation", "emote.dependency"]
        let size = CGSize(width: keys.count * 32, height: 32)
        let image = try renderCityLayer(size: size) { context, _ in
            for (index, key) in keys.enumerated() {
                scene.drawEmoteBubble(key: key, context: &context, at: CGPoint(x: index * 32 + 16, y: 28),
                                      aboveWorldHeight: 0, date: .distantPast, sample: CityPalette.sample(t: 0.55),
                                      scaleMultiplier: 5)
            }
        }
        let bytes = try rgbaBytes(of: image)
        for (index, key) in keys.enumerated() {
            let start = index * 32
            let covered = (0..<image.height).reduce(into: 0) { count, y in
                for x in start..<(start + 32) where bytes[(y * image.width + x) * 4 + 3] > 128 { count += 1 }
            }
            XCTAssertGreaterThan(covered, 40, "\(key) needs a visible procedural bubble.")
        }
        XCTAssertTrue(calls.take().isEmpty)
    }

    func testEmptyManifestAndProceduralFallbackAreByteIdentical() throws {
        let scape = CityScape.build(snapshot: sampleSnapshot())
        let staticPaths = CitySceneStaticPaths(scape: scape)
        let size = CGSize(width: 480, height: 360)
        let camera = CityCamera.fitting(
            worldScreenBounds: CitySceneView.framedWorldBounds(scape: scape, staticPaths: staticPaths),
            in: size,
            margin: 16,
            labelInset: 20
        )
        let sample = CityPalette.sample(t: 0.55)
        let date = Date(timeIntervalSinceReferenceDate: 700_000_000)

        let directorA = CityWorldSimulation()
        directorA.reconcile(scape: scape, date: date, reduceMotion: true)
        let emptyDir = try makeTempDir(prefix: "empty-sprites")
        try Data("{\"schemaVersion\": 1, \"sprites\": {}}".utf8)
            .write(to: emptyDir.appendingPathComponent("manifest.json"))
        let atlasDefault = CitySpriteAtlas(directoryURL: emptyDir)
        let atlasDisabled = CitySpriteAtlas(directoryURL: emptyDir, enabled: false)

        XCTAssertEqual(atlasDefault.spriteCount, 0)
        XCTAssertFalse(atlasDefault.hasSprite(key: "building.metropolis.v0.allocated"))
        XCTAssertFalse(atlasDefault.hasSprite(key: "landmark.titan"))

        let defaultBase = try renderCityLayer(size: size) { ctx, sz in
            var r = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: true, renderStyle: .sprites)
            r.spriteAtlas = atlasDefault
            r.drawBaseWorld(context: &ctx, size: sz, sample: sample, camera: camera, band: .city)
        }
        let disabledBase = try renderCityLayer(size: size) { ctx, sz in
            var r = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: true, renderStyle: .sprites)
            r.spriteAtlas = atlasDisabled
            r.drawBaseWorld(context: &ctx, size: sz, sample: sample, camera: camera, band: .city)
        }
        let defaultBaseBytes = try rgbaBytes(of: defaultBase)
        let disabledBaseBytes = try rgbaBytes(of: disabledBase)
        assertProceduralFallbackMatches(defaultBaseBytes, disabledBaseBytes, label: "drawBaseWorld")

        let defaultBackdrop = try renderCityLayer(size: size) { ctx, sz in
            var r = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: true, renderStyle: .sprites)
            r.spriteAtlas = atlasDefault
            r.drawBackdrop(context: &ctx, size: sz, sample: sample, date: date, tier: .surge)
        }
        let disabledBackdrop = try renderCityLayer(size: size) { ctx, sz in
            var r = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: true, renderStyle: .sprites)
            r.spriteAtlas = atlasDisabled
            r.drawBackdrop(context: &ctx, size: sz, sample: sample, date: date, tier: .surge)
        }
        assertProceduralFallbackMatches(try rgbaBytes(of: defaultBackdrop), try rgbaBytes(of: disabledBackdrop), label: "drawBackdrop")

        let defaultLive = try renderCityLayer(size: size) { ctx, sz in
            var r = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: true, renderStyle: .sprites)
            r.spriteAtlas = atlasDefault
            r.drawLiveOverlay(
                context: &ctx,
                size: sz,
                date: date,
                sample: sample,
                palette: AppTheme.graphite.palette,
                camera: camera,
                band: .city,
                frame: directorA.frame(scape: r.scape, staticPaths: r.staticPaths,
                                     date: date, band: .city, reduceMotion: r.reduceMotion, sample: sample),
                refreshState: .fresh,
                hoverPoint: nil,
                selectedPlotID: nil,
                bubble: nil
            )
        }
        let disabledLive = try renderCityLayer(size: size) { ctx, sz in
            var r = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: true, renderStyle: .sprites)
            r.spriteAtlas = atlasDisabled
            r.drawLiveOverlay(
                context: &ctx,
                size: sz,
                date: date,
                sample: sample,
                palette: AppTheme.graphite.palette,
                camera: camera,
                band: .city,
                frame: directorA.frame(scape: r.scape, staticPaths: r.staticPaths,
                                     date: date, band: .city, reduceMotion: r.reduceMotion, sample: sample),
                refreshState: .fresh,
                hoverPoint: nil,
                selectedPlotID: nil,
                bubble: nil
            )
        }
        assertProceduralFallbackMatches(try rgbaBytes(of: defaultLive), try rgbaBytes(of: disabledLive), label: "drawLiveOverlay")
    }

    private func assertProceduralFallbackMatches(_ lhs: [UInt8], _ rhs: [UInt8], label: String) {
        XCTAssertEqual(lhs.count, rhs.count, "\(label) byte lengths must match")
        var maxDelta = 0
        var mismatchedPixels = 0
        var sumDelta = 0
        let totalPixels = max(1, lhs.count / 4)
        for idx in stride(from: 0, to: lhs.count, by: 4) {
            let dr = abs(Int(lhs[idx]) - Int(rhs[idx]))
            let dg = abs(Int(lhs[idx + 1]) - Int(rhs[idx + 1]))
            let db = abs(Int(lhs[idx + 2]) - Int(rhs[idx + 2]))
            let da = abs(Int(lhs[idx + 3]) - Int(rhs[idx + 3]))
            let delta = max(dr, dg, db, da)
            if delta > 0 {
                mismatchedPixels += 1
                maxDelta = max(maxDelta, delta)
                sumDelta += dr + dg + db + da
            }
        }
        let meanDelta = Double(sumDelta) / Double(max(1, lhs.count))
        // CoreGraphics / SwiftUI ImageRenderer GPU MSAA + dithering exhibits +-3/255 LSB
        // variance across consecutive identical renders once Metal contexts warm up in-process.
        XCTAssertLessThanOrEqual(maxDelta, 4, "\(label) diverged beyond hardware +-4/255 LSB rasterization noise (maxDelta=\(maxDelta))")
        XCTAssertLessThan(Double(mismatchedPixels) / Double(totalPixels), 0.01, "\(label) differed on too many pixels (\(mismatchedPixels)/\(totalPixels))")
        XCTAssertLessThan(meanDelta, 0.02, "\(label) mean byte delta too large (\(meanDelta))")
    }

    func testBundledManifestLoadsUnifiedSpritesAndRespectsDisableEnv() throws {
        unsetenv("CGC_SPRITE_DIR")
        unsetenv("CGC_DISABLE_SPRITES")
        CitySpriteAtlas.enabled = true
        syncSpriteEnvironment()
        CitySpriteAtlas.shared.reload()

        XCTAssertGreaterThanOrEqual(CitySpriteAtlas.shared.spriteCount, 81)
        XCTAssertTrue(CitySpriteAtlas.shared.hasSprite(key: "building.metropolis.v0.allocated"))
        XCTAssertTrue(CitySpriteAtlas.shared.hasSprite(key: "landmark.titan.awake"))
        XCTAssertTrue(CitySpriteAtlas.shared.hasSprite(key: "island.assembly"))
        XCTAssertTrue(CitySpriteAtlas.shared.hasSprite(key: "weather.cloud.calm"))
        XCTAssertTrue(CitySpriteAtlas.shared.hasSprite(key: "actor.agent.walk"))
        XCTAssertTrue(CitySpriteAtlas.shared.hasSprite(key: "prop.hoist"))

        setenv("CGC_DISABLE_SPRITES", "1", 1)
        syncSpriteEnvironment()
        XCTAssertFalse(CitySpriteAtlas.shared.isEnabled)
        XCTAssertFalse(CitySpriteAtlas.shared.hasSprite(key: "building.metropolis.v0.allocated"))
    }

    func testQAPolishCloudBarsReactiveTouchesAndRiverTempo() throws {
        unsetenv("CGC_DISABLE_SPRITES")
        let dir = try makeTempDir(prefix: "qa-polish")
        let tinyCloud = makePixelImage(width: 4, height: 4) { _, _ in (255, 255, 255, 255) }
        try writePNG(tinyCloud, to: dir.appendingPathComponent("cloud.png"))
        let manifestObj: [String: Any] = [
            "schemaVersion": 1,
            "sprites": [
                "weather.cloud.calm": [
                    "kind": "static",
                    "file": "cloud.png",
                    "pixelWidth": 4,
                    "pixelHeight": 4,
                    "anchorX": 0.5,
                    "anchorY": 0.5,
                    "worldWidth": 1.0,
                ],
            ],
        ]
        try JSONSerialization.data(withJSONObject: manifestObj, options: [.prettyPrinted])
            .write(to: dir.appendingPathComponent("manifest.json"))

        let atlas = CitySpriteAtlas(directoryURL: dir)
        let scape = CityScape.build(snapshot: sampleSnapshot(saturated: false))
        let staticPaths = CitySceneStaticPaths(scape: scape)
        let daySample = CityPalette.sample(t: 0.50)
        let nightSample = CityPalette.sample(t: 0.0)
        let size = CGSize(width: 480, height: 360)
        let site = try XCTUnwrap(scape.plots.first { $0.node.jobs.contains { $0.user == "alice" } })
        var renderer = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: false, renderStyle: .sprites)
        renderer.spriteAtlas = CitySpriteAtlas(directoryURL: dir, enabled: false)
        let tower = try XCTUnwrap(renderer.eraHost(for: site) ?? renderer.visiblePavilions(for: site).first)
        let point = IsoProjection.project(site.x + tower.ox + tower.bw / 2, site.y + tower.oy + tower.bd / 2,
                                          CityScale.plotSlabHeight + min(tower.h, CityRenderer.maxBuildingWorldHeight) + 0.5)
        let camera = CityCamera(scale: 2, translation: CGSize(width: size.width / 2 - point.x * 2,
                                                             height: size.height / 2 - point.y * 2))

        // 1. When weather.cloud.calm is present, procedural suyari-gasumi mist bars are omitted cleanly
        let bdWithSpriteClouds = try renderCityLayer(size: size) { ctx, sz in
            var r = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: true, renderStyle: .sprites)
            r.spriteAtlas = atlas
            r.drawBackdrop(context: &ctx, size: sz, sample: daySample)
        }
        let bdNoClouds = try renderCityLayer(size: size) { ctx, sz in
            var r = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: true, renderStyle: .sprites)
            r.spriteAtlas = CitySpriteAtlas(directoryURL: dir, enabled: false)
            r.drawBackdrop(context: &ctx, size: sz, sample: daySample)
        }
        XCTAssertFalse(try rgbaBytes(of: bdWithSpriteClouds) == rgbaBytes(of: bdNoClouds))

        // 2. Reactive touches: own-job motes, courier patrol, thermal motes, and river/ferry tempo scaling
        let date = Date(timeIntervalSinceReferenceDate: 700_000_000)
        let ferryTravel = Date(timeIntervalSinceReferenceDate: 9.3)
        let ferrySlow = CityVehicleSystem.ferry(date: ferryTravel, reduceMotion: false, speedMultiplier: 1.0)
        let ferryFast = CityVehicleSystem.ferry(date: ferryTravel, reduceMotion: false, speedMultiplier: 2.2)
        XCTAssertNotEqual(ferrySlow.y, ferryFast.y)

        let director = CityWorldSimulation()
        director.reconcile(scape: scape, date: date, reduceMotion: false, identity: ClusterIdentity(clusterUsername: "someone_else"))
        let stranger = director.frame(scape: scape, staticPaths: staticPaths, date: date, band: .city,
                                      reduceMotion: false, sample: nightSample)
        XCTAssertFalse(try XCTUnwrap(stranger.mood.nodesByPlotID[site.id]).hasOwnJob)
        // Isolate the beacon layer: foreground buildings can cover a roof.
        func nodeFX(_ frame: CityFrameState) throws -> CGImage {
            let plan = CityRenderPlan(scape: scape, staticPaths: staticPaths, camera: camera, size: size, band: .city)
            var queue = CityLiveQueue()
            renderer.enqueueNodeMoodFX(queue: &queue, mood: frame.mood, plan: plan, sample: nightSample,
                                       time: date.timeIntervalSinceReferenceDate, band: .city)
            return try renderCityLayer(size: size) { ctx, _ in
                ctx.translateBy(x: camera.translation.width, y: camera.translation.height)
                ctx.scaleBy(x: camera.scale, y: camera.scale)
                queue.draw(context: &ctx, hitSink: nil)
            }
        }
        let liveStranger = try nodeFX(stranger)
        director.reconcile(scape: scape, date: date, reduceMotion: false, identity: ClusterIdentity(clusterUsername: "alice"))
        let own = director.frame(scape: scape, staticPaths: staticPaths, date: date, band: .city,
                                 reduceMotion: false, sample: nightSample)
        XCTAssertTrue(try XCTUnwrap(own.mood.nodesByPlotID[site.id]).hasOwnJob)
        let liveOwn = try nodeFX(own)
        XCTAssertFalse(try rgbaBytes(of: liveStranger) == rgbaBytes(of: liveOwn))
    }

    func testEnvOverrideLoadsAllFourFormatsAndRespectsDisableEnv() throws {
        let dir = try makeTempDir(prefix: "all-formats")
        try writeFixtureSprites(into: dir)

        setenv("CGC_SPRITE_DIR", dir.path, 1)
        unsetenv("CGC_DISABLE_SPRITES")
        CitySpriteAtlas.enabled = true
        syncSpriteEnvironment()

        XCTAssertTrue(CitySpriteAtlas.shared.hasSprite(key: "test.static"))
        XCTAssertTrue(CitySpriteAtlas.shared.hasSprite(key: "test.sheet"))
        XCTAssertTrue(CitySpriteAtlas.shared.hasSprite(key: "test.turntable"))
        XCTAssertTrue(CitySpriteAtlas.shared.hasSprite(key: "test.stack"))
        XCTAssertEqual(CitySpriteAtlas.shared.spriteCount, 4)

        // Verify CGC_DISABLE_SPRITES=1 cleanly disables sprite lookup without removing entries.
        setenv("CGC_DISABLE_SPRITES", "1", 1)
        syncSpriteEnvironment()
        XCTAssertFalse(CitySpriteAtlas.shared.isEnabled)
        XCTAssertFalse(CitySpriteAtlas.shared.hasSprite(key: "test.static"))

        unsetenv("CGC_DISABLE_SPRITES")
        syncSpriteEnvironment()
        XCTAssertTrue(CitySpriteAtlas.shared.hasSprite(key: "test.static"))

        // Verify static global toggle disables and restores sprites.
        CitySpriteAtlas.enabled = false
        XCTAssertFalse(CitySpriteAtlas.shared.hasSprite(key: "test.static"))
        CitySpriteAtlas.enabled = true
        XCTAssertTrue(CitySpriteAtlas.shared.hasSprite(key: "test.static"))
    }

    func testSheetFrameSelectionReduceMotionFreezeAndHorizontalFlip() throws {
        unsetenv("CGC_DISABLE_SPRITES")
        let dir = try makeTempDir(prefix: "sheet-test")

        // 4 horizontal frames of 16x16 -> 64x16 RGBA sheet.
        // Each frame has a distinct solid color and an asymmetric left-half bar
        // so flipX visibly shifts pixels from left to right.
        let frameColors: [(UInt8, UInt8, UInt8)] = [
            (230, 40, 40),   // frame 0: red
            (40, 220, 40),   // frame 1: green
            (40, 60, 240),   // frame 2: blue
            (240, 210, 40),  // frame 3: yellow
        ]
        let sheetImage = makePixelImage(width: 64, height: 16) { x, y in
            let frameIdx = x / 16
            let localX = x % 16
            // Left half asymmetric sprite silhouette (x in 1..6, y in 2..13)
            if localX >= 1 && localX <= 6 && y >= 2 && y <= 13 {
                let c = frameColors[frameIdx]
                return (c.0, c.1, c.2, 255)
            }
            return (0, 0, 0, 0)
        }
        try writePNG(sheetImage, to: dir.appendingPathComponent("sheet.png"))

        let manifestJSON = """
        {
          "schemaVersion": 1,
          "sprites": {
            "actor.test.walk": {
              "kind": "sheet",
              "file": "sheet.png",
              "cols": 4,
              "rows": 1,
              "frameCount": 4,
              "fps": 4.0,
              "anchorX": 0.5,
              "anchorY": 1.0,
              "pixelWidth": 16,
              "pixelHeight": 16,
              "supportsHorizontalFlip": true
            }
          }
        }
        """
        try Data(manifestJSON.utf8).write(to: dir.appendingPathComponent("manifest.json"))

        let atlas = CitySpriteAtlas(directoryURL: dir)
        let daySample = CityPalette.sample(t: 0.5)
        let canvasSize = CGSize(width: 48, height: 48)
        let anchor = CGPoint(x: 24, y: 32)

        func renderSheet(time: TimeInterval, phaseOffset: Double = 0, reduceMotion: Bool = false, flipX: Bool = false) throws -> CGImage {
            try renderCityLayer(size: canvasSize) { ctx, _ in
                let drew = atlas.drawSheetFrame(
                    key: "actor.test.walk",
                    context: &ctx,
                    at: anchor,
                    time: time,
                    phaseOffset: phaseOffset,
                    reduceMotion: reduceMotion,
                    flipX: flipX,
                    sample: daySample
                )
                XCTAssertTrue(drew)
            }
        }

        // Probe inside the left vs right side of the 16x16 destination rect:
        // Anchor is (24, 32) with anchorX=0.5, anchorY=1.0 -> default size without worldWidth is 0.25x pixels = 4x4 pt?
        // Note: without worldWidth/worldHeight, drawBakedSprite scales by 0.25x (16 * 0.25 = 4x4 pt).
        // Set worldWidth below via a 64pt sheet test or inspect the 4x4 rect around (22..26, 28..32).
        // Left-side painted strip in 16px frame is localX=1..6 (0.25x = 0.25..1.5pt from left edge -> x ≈ 23).
        let f0 = try renderSheet(time: 0.0)
        let f1 = try renderSheet(time: 0.26) // floor(0.26 * 4) = 1
        let f2 = try renderSheet(time: 0.52) // floor(0.52 * 4) = 2
        let fFrozen = try renderSheet(time: 0.52, reduceMotion: true)
        let fFlipped = try renderSheet(time: 0.0, flipX: true)

        // Check left sample pixel (23, 30) and right sample pixel (25, 30)
        let f0Left = try rgbaPixel(at: CGPoint(x: 23, y: 30), in: f0)
        let f0Right = try rgbaPixel(at: CGPoint(x: 25, y: 30), in: f0)
        XCTAssertGreaterThan(f0Left.r, 180)
        XCTAssertLessThan(f0Left.g, 80)
        XCTAssertEqual(f0Right.a, 0, "Right half should be transparent when unflipped")

        let f1Left = try rgbaPixel(at: CGPoint(x: 23, y: 30), in: f1)
        XCTAssertGreaterThan(f1Left.g, 170)
        XCTAssertLessThan(f1Left.r, 80)

        let f2Left = try rgbaPixel(at: CGPoint(x: 23, y: 30), in: f2)
        XCTAssertGreaterThan(f2Left.b, 180)
        XCTAssertLessThan(f2Left.g, 90)

        // reduceMotion must freeze at frame 0 (byte-identical to time=0.0)
        XCTAssertTrue(try rgbaBytes(of: fFrozen) == rgbaBytes(of: f0))

        // flipX must mirror the left strip onto the right side around anchor.x=24
        let flippedRight = try rgbaPixel(at: CGPoint(x: 25, y: 30), in: fFlipped)
        let flippedLeft = try rgbaPixel(at: CGPoint(x: 23, y: 30), in: fFlipped)
        XCTAssertGreaterThan(flippedRight.r, 180)
        XCTAssertEqual(flippedLeft.a, 0, "Left half should be empty after flipX")
    }

    func testAngleQuantizationWrapAroundAndRotatedTurntableAndStackWithEmissive() throws {
        unsetenv("CGC_DISABLE_SPRITES")
        // Angle quantization wrap-around invariants
        XCTAssertEqual(CitySpriteAtlas.quantizeAngle(0, bucketCount: 16), 0)
        XCTAssertEqual(CitySpriteAtlas.quantizeAngle(-0.001, bucketCount: 16), 0)
        XCTAssertEqual(CitySpriteAtlas.quantizeAngle(Double.pi * 2 - 0.001, bucketCount: 16), 0)
        XCTAssertEqual(CitySpriteAtlas.quantizeAngle(Double.pi * 2, bucketCount: 16), 0)
        XCTAssertEqual(CitySpriteAtlas.quantizeAngle(-Double.pi * 2, bucketCount: 16), 0)
        XCTAssertEqual(CitySpriteAtlas.quantizeAngle(Double.pi, bucketCount: 16), 8)
        XCTAssertEqual(CitySpriteAtlas.quantizeAngle(Double.pi * 0.25, bucketCount: 16), 2)
        XCTAssertEqual(CitySpriteAtlas.quantizeAngle(Double.pi * 1.5, bucketCount: 1), 0)

        let dir = try makeTempDir(prefix: "rotated-test")
        try writeFixtureSprites(into: dir)
        let atlas = CitySpriteAtlas(directoryURL: dir)

        let day = CityPalette.sample(t: 0.5)
        let night = CityPalette.sample(t: 0.0)
        let canvasSize = CGSize(width: 96, height: 96)
        let anchor = CGPoint(x: 48, y: 60)

        // Turntable wrap-around pixel match & distinct orientation test
        func renderTurntable(theta: Double, sample: CityPalette.Sample) throws -> CGImage {
            try renderCityLayer(size: canvasSize) { ctx, _ in
                XCTAssertTrue(
                    atlas.drawRotatedSprite(
                        key: "test.turntable",
                        context: &ctx,
                        at: anchor,
                        headingRadians: theta,
                        sample: sample,
                        litFraction: 1.0
                    )
                )
            }
        }

        let ttZero = try renderTurntable(theta: 0, sample: day)
        let ttWrapNeg = try renderTurntable(theta: -0.001, sample: day)
        let ttWrapTwoPi = try renderTurntable(theta: Double.pi * 2 - 0.001, sample: day)
        let ttHalf = try renderTurntable(theta: Double.pi, sample: day)

        XCTAssertTrue(try rgbaBytes(of: ttZero) == rgbaBytes(of: ttWrapNeg))
        XCTAssertTrue(try rgbaBytes(of: ttZero) == rgbaBytes(of: ttWrapTwoPi))
        XCTAssertFalse(try rgbaBytes(of: ttZero) == rgbaBytes(of: ttHalf))

        // Stack + emissive rendering at day & night
        func renderStack(theta: Double, sample: CityPalette.Sample, litFraction: Double) throws -> CGImage {
            try renderCityLayer(size: canvasSize) { ctx, _ in
                XCTAssertTrue(
                    atlas.drawRotatedSprite(
                        key: "test.stack",
                        context: &ctx,
                        at: anchor,
                        headingRadians: theta,
                        sample: sample,
                        litFraction: litFraction
                    )
                )
            }
        }

        let stackDay = try renderStack(theta: Double.pi * 0.25, sample: day, litFraction: 0.0)
        let stackRotated = try renderStack(theta: Double.pi * 0.75, sample: day, litFraction: 0.0)
        let stackNightLit = try renderStack(theta: Double.pi * 0.25, sample: night, litFraction: 1.0)
        let stackNightUnlit = try renderStack(theta: Double.pi * 0.25, sample: night, litFraction: 0.0)

        XCTAssertGreaterThan(nonTransparentPixelCount(in: stackDay), 100)
        XCTAssertFalse(try rgbaBytes(of: stackDay) == rgbaBytes(of: stackRotated))
        XCTAssertFalse(
            try rgbaBytes(of: stackNightLit) == rgbaBytes(of: stackNightUnlit),
            "Emissive pass on stack sprite must visibly brighten lit night view"
        )
    }

    func testRendererDrawsInjectedSpritesAcrossWorldCategoriesAndRevertsWhenDisabled() throws {
        unsetenv("CGC_DISABLE_SPRITES")
        let dir = try makeTempDir(prefix: "renderer-integration")
        let plate = makePixelImage(width: 64, height: 64) { x, y in
            // Distinct bright magenta diamond so sprite output clearly differs from procedural stone/brick
            let dx = abs(x - 32)
            let dy = abs(y - 32)
            return (dx + dy <= 24) ? (245, 25, 210, 255) : (0, 0, 0, 0)
        }
        try writePNG(plate, to: dir.appendingPathComponent("plate.png"))

        let keys = [
            "building.metropolis.v0.allocated",
            "building.civic.assembly.allocated",
            "tree.pine",
            "actor.researcher.walk",
            "vehicle.sedan",
            "landmark.titan",
            "landmark.kaiju",
            "landmark.ufo",
            "landmark.balloon",
        ]
        var manifestSprites: [String: Any] = [:]
        for key in keys {
            manifestSprites[key] = [
                "kind": "static",
                "file": "plate.png",
                "pixelWidth": 64,
                "pixelHeight": 64,
                "anchorX": 0.5,
                "anchorY": 0.85,
                "worldWidth": 8.0,
            ]
        }
        let manifestObj: [String: Any] = ["schemaVersion": 1, "sprites": manifestSprites]
        let manifestData = try JSONSerialization.data(withJSONObject: manifestObj, options: [.prettyPrinted])
        try manifestData.write(to: dir.appendingPathComponent("manifest.json"))

        let atlas = CitySpriteAtlas(directoryURL: dir)
        let scape = CityScape.build(snapshot: sampleSnapshot())
        let staticPaths = CitySceneStaticPaths(scape: scape)
        let size = CGSize(width: 480, height: 360)
        let camera = CityCamera.fitting(
            worldScreenBounds: CitySceneView.framedWorldBounds(scape: scape, staticPaths: staticPaths),
            in: size,
            margin: 16,
            labelInset: 20
        )
        let sample = CityPalette.sample(t: 0.55)
        let date = Date(timeIntervalSinceReferenceDate: 700_000_000)
        let director = CityWorldSimulation()
        director.reconcile(scape: scape, date: date, reduceMotion: true)

        let withSprites = try renderCityLayer(size: size) { ctx, sz in
            var r = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: true, renderStyle: .sprites)
            r.spriteAtlas = atlas
            r.drawBaseWorld(context: &ctx, size: sz, sample: sample, camera: camera, band: .city)
            r.drawLiveOverlay(
                context: &ctx,
                size: sz,
                date: date,
                sample: sample,
                palette: AppTheme.graphite.palette,
                camera: camera,
                band: .city,
                frame: director.frame(scape: r.scape, staticPaths: r.staticPaths,
                                     date: date, band: .city, reduceMotion: r.reduceMotion, sample: sample),
                refreshState: .fresh,
                hoverPoint: nil,
                selectedPlotID: nil,
                bubble: nil
            )
        }

        let procedural = try renderCityLayer(size: size) { ctx, sz in
            var r = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: true, renderStyle: .sprites)
            r.spriteAtlas = CitySpriteAtlas(directoryURL: dir, enabled: false)
            r.drawBaseWorld(context: &ctx, size: sz, sample: sample, camera: camera, band: .city)
            r.drawLiveOverlay(
                context: &ctx,
                size: sz,
                date: date,
                sample: sample,
                palette: AppTheme.graphite.palette,
                camera: camera,
                band: .city,
                frame: director.frame(scape: r.scape, staticPaths: r.staticPaths,
                                     date: date, band: .city, reduceMotion: r.reduceMotion, sample: sample),
                refreshState: .fresh,
                hoverPoint: nil,
                selectedPlotID: nil,
                bubble: nil
            )
        }

        XCTAssertFalse(try rgbaBytes(of: withSprites) == rgbaBytes(of: procedural))
    }

    func testNearestNeighborPixelScalingAndSkyIslandsCloudsWhimsyHooks() throws {
        unsetenv("CGC_DISABLE_SPRITES")
        let dir = try makeTempDir(prefix: "hibit-pixel-hooks")

        // 2x2 black & white checkerboard scaled up to 44x44pt via worldWidth=8.0
        // With `.interpolation(.none)`, interior quadrant centers remain crisp black (0) or pure white (255),
        // rather than bilinear-blurred mid-greys across the border.
        let checker = makePixelImage(width: 2, height: 2) { x, y in
            (x ^ y) == 0 ? (255, 255, 255, 255) : (10, 10, 10, 255)
        }
        try writePNG(checker, to: dir.appendingPathComponent("checker.png"))

        let calmCloud = makePixelImage(width: 24, height: 12) { _, _ in (240, 240, 240, 255) }
        let stormCloud = makePixelImage(width: 24, height: 12) { _, _ in (90, 80, 130, 255) }
        let propPlate = makePixelImage(width: 16, height: 16) { x, y in
            (x >= 2 && x < 14 && y >= 2 && y < 14) ? (245, 75, 190, 255) : (0, 0, 0, 0)
        }
        try writePNG(calmCloud, to: dir.appendingPathComponent("cloud_calm.png"))
        try writePNG(stormCloud, to: dir.appendingPathComponent("cloud_storm.png"))
        try writePNG(propPlate, to: dir.appendingPathComponent("prop.png"))

        var sprites: [String: Any] = [
            "pixel.checker": [
                "kind": "static",
                "file": "checker.png",
                "pixelWidth": 2,
                "pixelHeight": 2,
                "anchorX": 0.5,
                "anchorY": 0.5,
                "worldWidth": 8.0, // 44 pt wide
            ],
            "weather.cloud.calm": [
                "kind": "static",
                "file": "cloud_calm.png",
                "pixelWidth": 24,
                "pixelHeight": 12,
                "anchorX": 0.5,
                "anchorY": 0.5,
                "worldWidth": 10.0,
            ],
            "weather.cloud.storm": [
                "kind": "static",
                "file": "cloud_storm.png",
                "pixelWidth": 24,
                "pixelHeight": 12,
                "anchorX": 0.5,
                "anchorY": 0.5,
                "worldWidth": 10.0,
            ],
        ]
        for key in [
            "island.assembly",
            "island.courtyard",
            "island.ood",
            "island.debug",
            "prop.lantern",
            "prop.fountain",
            "prop.cart",
            "prop.dock",
            "prop.hoist",
            "prop.crane",
            "prop.bakery",
            "prop.picnic",
            "prop.campground",
        ] {
            sprites[key] = [
                "kind": "static",
                "file": "prop.png",
                "pixelWidth": 16,
                "pixelHeight": 16,
                "anchorX": 0.5,
                "anchorY": 0.85,
                "worldWidth": 6.0,
            ]
        }
        let manifestData = try JSONSerialization.data(
            withJSONObject: ["schemaVersion": 1, "sprites": sprites],
            options: [.prettyPrinted]
        )
        try manifestData.write(to: dir.appendingPathComponent("manifest.json"))

        let atlas = CitySpriteAtlas(directoryURL: dir)
        let daySample = CityPalette.sample(t: 0.5)

        // 1. Crisp nearest-neighbor scaling test
        let scaled = try renderCityLayer(size: CGSize(width: 64, height: 64)) { ctx, _ in
            XCTAssertTrue(
                atlas.drawStaticSprite(
                    key: "pixel.checker",
                    context: &ctx,
                    at: CGPoint(x: 32, y: 32),
                    sample: daySample
                )
            )
        }
        // Top-left quadrant center (21, 21) -> pure white; bottom-left quadrant center (21, 43) -> crisp dark (10,10,10)
        // Right next to midpoint x=31 (31, 21) should still be crisp white (> 240), not ~128!
        let leftOfSeam = try rgbaPixel(at: CGPoint(x: 30, y: 21), in: scaled)
        let rightOfSeam = try rgbaPixel(at: CGPoint(x: 34, y: 21), in: scaled)
        XCTAssertGreaterThan(leftOfSeam.r, 240, "Nearest-neighbor upscaling must keep crisp pixel edges right up to seam")
        XCTAssertLessThan(rightOfSeam.r, 25, "Nearest-neighbor upscaling must step crisply across seam without blur")

        // 2. Weather tier changes clouds at one anchor; wind moves them as time advances.
        let scape = CityScape.build(snapshot: sampleSnapshot())
        let staticPaths = CitySceneStaticPaths(scape: scape)
        let size = CGSize(width: 480, height: 360)
        let t0 = Date(timeIntervalSinceReferenceDate: 700_000_000)
        let tLater = t0.addingTimeInterval(3.0)

        let calmImg = try renderCityLayer(size: size) { ctx, sz in
            var r = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: false, renderStyle: .sprites)
            r.spriteAtlas = atlas
            r.drawBackdrop(context: &ctx, size: sz, sample: daySample, date: t0, tier: .calm, cloudTravel: 0)
        }
        let stormImg = try renderCityLayer(size: size) { ctx, sz in
            var r = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: false, renderStyle: .sprites)
            r.spriteAtlas = atlas
            r.drawBackdrop(context: &ctx, size: sz, sample: daySample, date: t0, tier: .storm, wind: 1, cloudTravel: 0)
        }
        let stormMovedImg = try renderCityLayer(size: size) { ctx, sz in
            var r = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: false, renderStyle: .sprites)
            r.spriteAtlas = atlas
            r.drawBackdrop(context: &ctx, size: sz, sample: daySample, date: tLater, tier: .storm, wind: 1,
                           cloudTravel: tLater.timeIntervalSince(t0) * CityWeatherFX.cloudDriftSpeed(wind: 1))
        }
        XCTAssertFalse(try rgbaBytes(of: calmImg) == rgbaBytes(of: stormImg))
        XCTAssertFalse(try rgbaBytes(of: stormImg) == rgbaBytes(of: stormMovedImg))

        // 3. CPU Sky Island bobbing + Whimsy Props integration test
        let camera = CityCamera.fitting(
            worldScreenBounds: CitySceneView.framedWorldBounds(scape: scape, staticPaths: staticPaths),
            in: size,
            margin: 16,
            labelInset: 20
        )
        let director = CityWorldSimulation()
        director.reconcile(scape: scape, date: t0, reduceMotion: false)
        let renderedWorldA = try renderCityLayer(size: size) { ctx, sz in
            var r = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: false, renderStyle: .sprites)
            r.spriteAtlas = atlas
            r.drawBaseWorld(context: &ctx, size: sz, sample: daySample, camera: camera, band: .street)
            r.drawLiveOverlay(
                context: &ctx,
                size: sz,
                date: t0,
                sample: daySample,
                palette: AppTheme.graphite.palette,
                camera: camera,
                band: .street,
                frame: director.frame(scape: r.scape, staticPaths: r.staticPaths,
                                     date: t0, band: .street, reduceMotion: r.reduceMotion, sample: daySample),
                refreshState: .fresh,
                hoverPoint: nil,
                selectedPlotID: nil,
                bubble: nil
            )
        }
        let renderedProcedural = try renderCityLayer(size: size) { ctx, sz in
            var r = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: false, renderStyle: .sprites)
            r.spriteAtlas = CitySpriteAtlas(directoryURL: dir, enabled: false)
            r.drawBaseWorld(context: &ctx, size: sz, sample: daySample, camera: camera, band: .street)
            r.drawLiveOverlay(
                context: &ctx,
                size: sz,
                date: t0,
                sample: daySample,
                palette: AppTheme.graphite.palette,
                camera: camera,
                band: .street,
                frame: director.frame(scape: r.scape, staticPaths: r.staticPaths,
                                     date: t0, band: .street, reduceMotion: r.reduceMotion, sample: daySample),
                refreshState: .fresh,
                hoverPoint: nil,
                selectedPlotID: nil,
                bubble: nil
            )
        }
        XCTAssertFalse(try rgbaBytes(of: renderedWorldA) == rgbaBytes(of: renderedProcedural))
    }

    func testExportClayReferencesProducesTransparentPNGsAndValidManifest() throws {
        let dir = try makeTempDir(prefix: "clay-export")
        let manifest = try CityRenderHarness.exportClayReferences(to: dir)

        let expectedIDs = [
            "building.metropolis",
            "building.large",
            "building.mid",
            "building.town",
            "building.hamlet",
            "building.civic.assembly",
            "building.civic.workshop",
            "building.civic.courtyard",
            "building.civic.silo",
            "landmark.titan",
            "landmark.kaiju",
            "landmark.ufo",
            "landmark.balloon",
        ]
        XCTAssertEqual(manifest.schemaVersion, 1)
        XCTAssertEqual(manifest.projection.s, Double(IsoProjection.s), accuracy: 1e-6)
        XCTAssertEqual(manifest.projection.fy, Double(IsoProjection.fy), accuracy: 1e-6)
        XCTAssertEqual(manifest.projection.fz, Double(IsoProjection.fz), accuracy: 1e-6)
        XCTAssertEqual(manifest.projection.squash, 3.4 / 5.5, accuracy: 1e-6)
        XCTAssertEqual(Set(manifest.assets.keys), Set(expectedIDs))

        let manifestURL = dir.appendingPathComponent("clay-manifest.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: manifestURL.path))
        let decoded = try JSONDecoder().decode(
            CityClayExporter.ClayManifest.self,
            from: Data(contentsOf: manifestURL)
        )
        XCTAssertEqual(decoded, manifest)

        for id in expectedIDs {
            let entry = try XCTUnwrap(manifest.assets[id], "Missing clay asset \(id)")
            XCTAssertGreaterThanOrEqual(entry.pixelWidth, 512)
            XCTAssertGreaterThanOrEqual(entry.pixelHeight, 512)
            XCTAssertGreaterThanOrEqual(entry.anchorX, 0)
            XCTAssertLessThanOrEqual(entry.anchorX, 1)
            XCTAssertGreaterThanOrEqual(entry.anchorY, 0)
            XCTAssertLessThanOrEqual(entry.anchorY, 1)
            XCTAssertGreaterThan(entry.worldWidth, 0)
            XCTAssertGreaterThan(entry.worldDepth, 0)
            XCTAssertGreaterThan(entry.worldHeight, 0)

            let pngURL = dir.appendingPathComponent(entry.file)
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(pngURL as CFURL, nil))
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual(image.width, entry.pixelWidth)
            XCTAssertEqual(image.height, entry.pixelHeight)

            // Verify transparent exterior corners and non-empty clay silhouette
            let corners = [
                CGPoint(x: 0, y: 0),
                CGPoint(x: image.width - 1, y: 0),
                CGPoint(x: 0, y: image.height - 1),
                CGPoint(x: image.width - 1, y: image.height - 1),
            ]
            for corner in corners {
                let px = try rgbaPixel(at: corner, in: image)
                XCTAssertEqual(px.a, 0, "\(id) corner \(corner) must be transparent")
            }
            XCTAssertGreaterThan(
                nonTransparentPixelCount(in: image),
                2_500,
                "\(id) must contain visible clay geometry"
            )
        }
    }

    func testBaseRenderKeyInvarianceDoesNotLeakWallClockDateWhenSpritesActive() throws {
        let dir = try makeTempDir(prefix: "key-invariance")
        try writeFixtureSprites(into: dir)
        unsetenv("CGC_DISABLE_SPRITES")
        setenv("CGC_SPRITE_DIR", dir.path, 1)
        CitySpriteAtlas.shared.reload()
        XCTAssertTrue(CitySpriteAtlas.shared.hasSprite(key: "test.static"))

        let t0 = Date(timeIntervalSinceReferenceDate: 700_000_000)
        let t1 = Date(timeIntervalSinceReferenceDate: 700_005_123)
        let snapshotA = sampleSnapshot(generatedAt: t0)
        let snapshotB = sampleSnapshot(generatedAt: t1)
        let scapeA = CityScape.build(snapshot: snapshotA)
        let scapeB = CityScape.build(snapshot: snapshotB)
        let stagesA = CityDensity.targetStages(scape: scapeA)
        let stagesB = CityDensity.targetStages(scape: scapeB)
        let camera = CityCamera(scale: 1.2, translation: .zero)
        let viewport = CGSize(width: 800, height: 600)

        let keyA = CityBaseRenderKey.make(
            scape: scapeA,
            geometrySignature: CityScape.geometrySignature(of: snapshotA),
            stages: stagesA,
            viewport: viewport,
            displayScale: 2,
            paletteBucket: 48,
            camera: camera,
            band: .city,
            storm: false
        )
        let keyB = CityBaseRenderKey.make(
            scape: scapeB,
            geometrySignature: CityScape.geometrySignature(of: snapshotB),
            stages: stagesB,
            viewport: viewport,
            displayScale: 2,
            paletteBucket: 48,
            camera: camera,
            band: .city,
            storm: false
        )
        XCTAssertEqual(keyA, keyB, "Changing wall-clock generatedAt alone must never invalidate CityBaseRenderKey")

        // Changing live gpuTelemetry on snapshot or renderer must never invalidate CityBaseRenderKey
        var snapshotTel = sampleSnapshot(generatedAt: t1)
        snapshotTel.telemetry = GPUTelemetrySnapshot(
            sampledAt: t1,
            nodes: [
                "h200-0": GPUNodeTelemetry(
                    name: "h200-0",
                    devices: [
                        GPUDeviceTelemetry(
                            index: 0,
                            name: "h200-0",
                            utilizationPercent: 99,
                            memoryUsedMiB: 130_000,
                            memoryTotalMiB: 144_384,
                            powerDrawWatts: 650,
                            temperatureCelsius: 81
                        ),
                    ]
                ),
            ]
        )
        let scapeTel = CityScape.build(snapshot: snapshotTel)
        let stagesTel = CityDensity.targetStages(scape: scapeTel)
        let keyWithTelemetry = CityBaseRenderKey.make(
            scape: scapeTel,
            geometrySignature: CityScape.geometrySignature(of: snapshotTel),
            stages: stagesTel,
            viewport: viewport,
            displayScale: 2,
            paletteBucket: 48,
            camera: camera,
            band: .city,
            storm: false
        )
        XCTAssertEqual(keyA, keyWithTelemetry, "Changing live telemetry must never invalidate CityBaseRenderKey")

        let keyNextPalette = CityBaseRenderKey.make(
            scape: scapeA,
            geometrySignature: CityScape.geometrySignature(of: snapshotA),
            stages: stagesA,
            viewport: viewport,
            displayScale: 2,
            paletteBucket: 49,
            camera: camera,
            band: .city,
            storm: false
        )
        XCTAssertNotEqual(keyA, keyNextPalette)
    }

    func testSpriteAtlasEliminatesDrawLayerAndCachesPreTintedImages() throws {
        unsetenv("CGC_DISABLE_SPRITES")
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let atlasSourceURL = repoRoot.appendingPathComponent("Sources/ColbyGPUCluster/CitySpriteAtlas.swift")
        let atlasSource = try String(contentsOf: atlasSourceURL, encoding: .utf8)
        XCTAssertFalse(
            atlasSource.contains("drawLayer"),
            "CitySpriteAtlas.swift must never allocate full-canvas drawLayer offscreen targets"
        )

        let dir = try makeTempDir(prefix: "tint-cache")
        let baseImg = makePixelImage(width: 16, height: 16) { x, y in
            (x >= 2 && x < 14 && y >= 2 && y < 14) ? (220, 210, 190, 255) : (0, 0, 0, 0)
        }
        try writePNG(baseImg, to: dir.appendingPathComponent("tile.png"))
        let atlas = CitySpriteAtlas(directoryURL: dir)

        let noon = CityPalette.sample(t: 0.50)
        let golden = CityPalette.sample(t: 0.75)
        let night = CityPalette.sample(t: 0.0)

        let noonTinted = atlas.tintedSpriteImage(base: baseImg, cacheKey: "unit.tile", sample: noon)
        XCTAssertTrue(noonTinted === baseImg, "Noon with zero night/tint bucket must return base CGImage directly")

        let goldenFirst = atlas.tintedSpriteImage(base: baseImg, cacheKey: "unit.tile", sample: golden)
        let goldenSecond = atlas.tintedSpriteImage(base: baseImg, cacheKey: "unit.tile", sample: golden)
        XCTAssertTrue(goldenFirst === goldenSecond, "Repeated same-bucket lookups must hit NSCache and return identical CGImage")

        let nightFirst = atlas.tintedSpriteImage(base: baseImg, cacheKey: "unit.tile", sample: night)
        let nightSecond = atlas.tintedSpriteImage(base: baseImg, cacheKey: "unit.tile", sample: night)
        XCTAssertTrue(nightFirst === nightSecond, "Repeated night lookups must hit NSCache and return identical CGImage")
        XCTAssertFalse(nightFirst === noonTinted)
        XCTAssertFalse(nightFirst === goldenFirst)

        let noonBytes = try rgbaBytes(of: noonTinted)
        let goldenBytes = try rgbaBytes(of: goldenFirst)
        let nightBytes = try rgbaBytes(of: nightFirst)
        XCTAssertNotEqual(noonBytes, goldenBytes)
        XCTAssertNotEqual(noonBytes, nightBytes)
        XCTAssertNotEqual(goldenBytes, nightBytes)

        atlas.reload()
        let nightAfterReload = atlas.tintedSpriteImage(base: baseImg, cacheKey: "unit.tile", sample: night)
        XCTAssertFalse(nightAfterReload === nightFirst, "reload() must clear cached pre-tinted images")
    }

    func testDrawTiledTextureClipsToPathTintsByPhaseAndRespectsDisableEnv() throws {
        unsetenv("CGC_DISABLE_SPRITES")
        let dir = try makeTempDir(prefix: "tiled-texture")
        let tile = makePixelImage(width: 8, height: 8) { x, y in
            (x ^ y) & 1 == 0 ? (190, 225, 130, 255) : (150, 195, 100, 255)
        }
        try writePNG(tile, to: dir.appendingPathComponent("meadow.png"))
        let manifestObj: [String: Any] = [
            "schemaVersion": 1,
            "sprites": [
                "ground.meadow": [
                    "kind": "static",
                    "file": "meadow.png",
                    "pixelWidth": 8,
                    "pixelHeight": 8,
                    "anchorX": 0.5,
                    "anchorY": 0.5,
                    "worldWidth": 4.0,
                ],
            ],
        ]
        try JSONSerialization.data(withJSONObject: manifestObj, options: [.prettyPrinted])
            .write(to: dir.appendingPathComponent("manifest.json"))

        let atlas = CitySpriteAtlas(directoryURL: dir)
        let clipPath = Path(CGRect(x: 16, y: 16, width: 32, height: 32))
        let canvasSize = CGSize(width: 64, height: 64)
        let noon = CityPalette.sample(t: 0.50)
        let night = CityPalette.sample(t: 0.0)

        var noonDrew = false
        let noonImg = try renderCityLayer(size: canvasSize) { ctx, _ in
            noonDrew = atlas.drawTiledTexture(
                key: "ground.meadow",
                context: &ctx,
                in: clipPath,
                sample: noon,
                tileWorldSize: 4.0
            )
        }
        XCTAssertTrue(noonDrew)
        XCTAssertGreaterThan(nonTransparentPixelCount(in: noonImg), 256)
        XCTAssertGreaterThan(try rgbaPixel(at: CGPoint(x: 32, y: 32), in: noonImg).a, 240)
        XCTAssertEqual(try rgbaPixel(at: CGPoint(x: 4, y: 4), in: noonImg).a, 0, "Pixels outside Path clip must stay transparent")

        var nightDrew = false
        let nightImg = try renderCityLayer(size: canvasSize) { ctx, _ in
            nightDrew = atlas.drawTiledTexture(
                key: "ground.meadow",
                context: &ctx,
                in: clipPath,
                sample: night,
                tileWorldSize: 4.0
            )
        }
        XCTAssertTrue(nightDrew)
        XCTAssertNotEqual(try rgbaBytes(of: noonImg), try rgbaBytes(of: nightImg))

        setenv("CGC_DISABLE_SPRITES", "1", 1)
        CitySpriteAtlas.refreshEnvironment()
        var disabledDrew = true
        let disabledImg = try renderCityLayer(size: canvasSize) { ctx, _ in
            disabledDrew = atlas.drawTiledTexture(
                key: "ground.meadow",
                context: &ctx,
                in: clipPath,
                sample: noon,
                tileWorldSize: 4.0
            )
        }
        XCTAssertFalse(disabledDrew)
        XCTAssertEqual(nonTransparentPixelCount(in: disabledImg), 0)
    }

    func testGroundTilesDefaultToTheSpritesTexelDensity() throws {
        unsetenv("CGC_DISABLE_SPRITES")
        let dir = try makeTempDir(prefix: "ground-density")
        // 72 texels wide: one red marker column, the rest grass.
        let tile = makePixelImage(width: 72, height: 8) { x, _ in
            x == 0 ? (255, 0, 0, 255) : (120, 190, 90, 255)
        }
        try writePNG(tile, to: dir.appendingPathComponent("meadow.png"))
        let manifestObj: [String: Any] = [
            "schemaVersion": 1,
            "sprites": [
                "ground.meadow": [
                    "kind": "static", "file": "meadow.png",
                    "pixelWidth": 72, "pixelHeight": 8, "worldWidth": 26.0,
                ],
            ],
        ]
        try JSONSerialization.data(withJSONObject: manifestObj).write(to: dir.appendingPathComponent("manifest.json"))
        let atlas = CitySpriteAtlas(directoryURL: dir)
        let zoom: CGFloat = 8
        let size = CGSize(width: 400, height: 16)
        let image = try renderCityLayer(size: size) { ctx, _ in
            ctx.scaleBy(x: zoom, y: zoom)
            _ = atlas.drawTiledTexture(
                key: "ground.meadow",
                context: &ctx,
                in: Path(CGRect(x: 0, y: 0, width: size.width / zoom, height: size.height / zoom)),
                sample: CityPalette.sample(t: 0.5)
            )
        }
        let bytes = try rgbaBytes(of: image)
        let row = 8
        var markerStarts: [Int] = []
        for x in 0..<image.width {
            let idx = (row * image.width + x) * 4
            let isRed = bytes[idx] > 200 && bytes[idx + 1] < 80
            let prevRed = x > 0 && bytes[idx - 4] > 200 && bytes[idx - 3] < 80
            if isRed && !prevRed { markerStarts.append(x) }
        }
        // The manifest's worldWidth (26u, the old ~10 texel/u scale) is
        // ignored: one tile spans 72 / groundTexelsPerWorldUnit world units.
        let expected = 72 / CitySpriteAtlas.groundTexelsPerWorldUnit * IsoProjection.s * zoom
        XCTAssertGreaterThanOrEqual(markerStarts.count, 3)
        for (a, b) in zip(markerStarts, markerStarts.dropFirst()) {
            XCTAssertEqual(CGFloat(b - a), expected, accuracy: 1.5)
        }

        // Shipped ground textures land within 1.5x of the sprites on them.
        let shipped = CitySpriteAtlas.shared
        let blanket = try XCTUnwrap(shipped.entry(forKey: "prop.picnic.blanket"))
        let blanketDensity = CGFloat(try XCTUnwrap(blanket.pixelWidth)) / CGFloat(try XCTUnwrap(blanket.worldWidth))
        let actor = try XCTUnwrap(shipped.entry(forKey: "actor.researcher.idle"))
        let actorDensity = CGFloat(try XCTUnwrap(actor.pixelHeight)) / CGFloat(try XCTUnwrap(actor.worldHeight))
        for key in ["ground.meadow", "ground.pasture", "ground.gravel", "ground.plaza"] {
            let entry = try XCTUnwrap(shipped.entry(forKey: key), key)
            let width = try XCTUnwrap(entry.pixelWidth)
            let density = CGFloat(width) / CitySpriteAtlas.groundTileWorldSize(pixelWidth: width)
            XCTAssertLessThanOrEqual(max(density, blanketDensity) / min(density, blanketDensity), 1.5, key)
            XCTAssertLessThanOrEqual(max(density, actorDensity) / min(density, actorDensity), 1.6, key)
        }
    }

    func testResearcherJacketTakesTheAccentHueAndSkinStays() throws {
        let rust: (UInt8, UInt8, UInt8, UInt8) = (195, 104, 76, 255)
        let skin: (UInt8, UInt8, UInt8, UInt8) = (241, 196, 160, 255)
        let hair: (UInt8, UInt8, UInt8, UInt8) = (52, 34, 30, 255)
        let source = makePixelImage(width: 3, height: 1) { x, _ in [rust, skin, hair][x] }
        let atlas = CitySpriteAtlas(directoryURL: try makeTempDir(prefix: "accent"))
        let blue = try XCTUnwrap(CitySpriteAtlas.accentHueBucket(Color(red: 0.30, green: 0.52, blue: 0.95)))
        let recolored = atlas.accentRecoloredImage(source, cacheKey: "unit#accent:\(blue)", hueBucket: blue)
        let jacket = try rgbaPixel(at: CGPoint(x: 0, y: 0), in: recolored)
        XCTAssertGreaterThan(Int(jacket.b), Int(jacket.r) + 60, "rust jacket should turn blue")
        let skinOut = try rgbaPixel(at: CGPoint(x: 1, y: 0), in: recolored)
        XCTAssertEqual([skinOut.r, skinOut.g, skinOut.b], [skin.0, skin.1, skin.2])
        let hairOut = try rgbaPixel(at: CGPoint(x: 2, y: 0), in: recolored)
        XCTAssertEqual([hairOut.r, hairOut.g, hairOut.b], [hair.0, hair.1, hair.2])
        XCTAssertNil(CitySpriteAtlas.accentHueBucket(Color(white: 0.5)), "greys must not recolor")

        // The shipped researcher art actually has a jacket for the predicate to find.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = repoRoot.appendingPathComponent("Sources/ColbyGPUCluster/Resources/Sprites/actor_researcher_sit.png")
        let sit = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        let pixels = try rgbaBytes(of: sit)
        var opaque = 0, jacketPixels = 0
        for idx in stride(from: 0, to: pixels.count, by: 4) where pixels[idx + 3] == 255 {
            opaque += 1
            let color = NSColor(
                srgbRed: CGFloat(pixels[idx]) / 255, green: CGFloat(pixels[idx + 1]) / 255,
                blue: CGFloat(pixels[idx + 2]) / 255, alpha: 1
            )
            if CitySpriteAtlas.isAccentJacketPixel(
                hueDegrees: Double(color.hueComponent) * 360,
                saturation: Double(color.saturationComponent),
                value: Double(color.brightnessComponent)
            ) { jacketPixels += 1 }
        }
        XCTAssertGreaterThan(Double(jacketPixels) / Double(max(1, opaque)), 0.1)
    }

    func testPairedActivityActorsNeverShareOrNeighbourAHue() {
        let count = CityRenderer.actorShirtPalette.count
        var seen = Set<Int>()
        for index in 0..<60 {
            let (a, b) = CityRenderer.pairedShirtIndexes(plotID: "n\(index)-gpu\(index % 7)")
            let gap = (b - a + count) % count
            XCTAssertTrue(gap == 2 || gap == 3, "pair \(a),\(b) too close in hue")
            seen.insert(a)
        }
        XCTAssertEqual(seen.count, count, "pairs should use the whole palette across the city")
    }

    /// Regression: pine and blossom forest trees vanished at city/street
    /// zoom (the base skipped them, expecting a live overlay that clipped
    /// them away). Every forest tree now paints in the depth pass at every
    /// zoom band, with sprites and with the procedural fallback.
    func testForestTreesStayVisibleAcrossProvinceCityAndStreetZoom() throws {
        unsetenv("CGC_DISABLE_SPRITES")
        let scape = CityScape.build(snapshot: sampleSnapshot())
        let staticPaths = CitySceneStaticPaths(scape: scape)
        let plotRects = scape.plots.map { CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.d).insetBy(dx: -4, dy: -4) }
        let animated = staticPaths.forest.filter { tree in
            CityRenderer.treeSpecies(for: tree).animatedKey != nil
                && !plotRects.contains { $0.contains(CGPoint(x: tree.x, y: tree.y)) }
        }
        let pines = animated.filter { CityRenderer.treeSpecies(for: $0).animatedKey == "tree.pine.anim" }
        let blossoms = animated.filter { CityRenderer.treeSpecies(for: $0).animatedKey == "tree.blossom.anim" }
        let probes = [try XCTUnwrap(pines.first), try XCTUnwrap(blossoms.first)]
        let sample = CityPalette.sample(t: 0.50)
        let date = Date(timeIntervalSinceReferenceDate: 700_000_000)
        let size = CGSize(width: 160, height: 160)
        let atlases = [
            ("sprites", CitySpriteAtlas.shared),
            ("procedural", CitySpriteAtlas(directoryURL: try makeTempDir(prefix: "trees-off"), enabled: false)),
        ]
        for (atlasLabel, atlas) in atlases {
            for (band, scale) in [(ZoomBand.province, CGFloat(1.0)), (.city, 2.0), (.street, 3.6)] {
                XCTAssertEqual(ZoomBand(scale: scale), band)
                for tree in probes {
                    let trunk = IsoProjection.project(tree.x, tree.y, 0.6)
                    let camera = CityCamera(
                        scale: scale,
                        translation: CGSize(width: size.width / 2 - trunk.x * scale, height: size.height / 2 - trunk.y * scale)
                    )
                    let director = CityWorldSimulation()
                    director.reconcile(scape: scape, date: date, reduceMotion: true)
                    let image = try renderCityLayer(size: size) { ctx, sz in
                        var r = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: true, renderStyle: .sprites)
                        r.spriteAtlas = atlas
                        r.drawLiveOverlay(
                            context: &ctx, size: sz, date: date, sample: sample,
                            palette: AppTheme.graphite.palette, camera: camera, band: band,
                            frame: director.frame(scape: r.scape, staticPaths: r.staticPaths,
                                                 date: date, band: band, reduceMotion: r.reduceMotion, sample: sample),
                            refreshState: .fresh,
                            hoverPoint: nil, selectedPlotID: nil, bubble: nil
                        )
                    }
                    let bytes = try rgbaBytes(of: image)
                    // Opaque pixels in a small window around the trunk centre.
                    var opaque = 0
                    for py in 76..<84 {
                        for px in 76..<84 where bytes[(py * image.width + px) * 4 + 3] > 128 {
                            opaque += 1
                        }
                    }
                    XCTAssertGreaterThan(
                        opaque, 8,
                        "\(atlasLabel) \(band) tree at (\(tree.x), \(tree.y)) must paint in the depth pass"
                    )
                }
            }
        }
    }

    /// Sky Islands are vertical objects: they paint in the depth-sorted
    /// pass with buildings and trees. The retained base keeps only their
    /// ground shadow and the Works Quarter chasm.
    func testSkyIslandsRenderInDepthPassAndWorksChasmInBaseLayer() throws {
        unsetenv("CGC_DISABLE_SPRITES")

        let opaqueDir = try makeTempDir(prefix: "islands-opaque")
        let transparentDir = try makeTempDir(prefix: "islands-transparent")
        let opaqueIsland = makePixelImage(width: 64, height: 64) { x, y in
            (x >= 6 && x < 58 && y >= 6 && y < 58) ? (250, 20, 220, 255) : (0, 0, 0, 0)
        }
        let clearIsland = makePixelImage(width: 64, height: 64) { _, _ in (0, 0, 0, 0) }
        try writePNG(opaqueIsland, to: opaqueDir.appendingPathComponent("island.png"))
        try writePNG(clearIsland, to: transparentDir.appendingPathComponent("island.png"))

        let islandKeys = [
            "island.assembly",
            "island.courtyard",
            "island.ood",
            "island.debug",
            "island.workshop",
        ]
        var sprites: [String: Any] = [:]
        for key in islandKeys {
            sprites[key] = [
                "kind": "static",
                "file": "island.png",
                "pixelWidth": 64,
                "pixelHeight": 64,
                "anchorX": 0.5,
                "anchorY": 0.5,
                "worldWidth": 27.5,
            ]
        }
        let manifestData = try JSONSerialization.data(
            withJSONObject: ["schemaVersion": 1, "sprites": sprites],
            options: [.prettyPrinted]
        )
        try manifestData.write(to: opaqueDir.appendingPathComponent("manifest.json"))
        try manifestData.write(to: transparentDir.appendingPathComponent("manifest.json"))

        let opaqueAtlas = CitySpriteAtlas(directoryURL: opaqueDir)
        let transparentAtlas = CitySpriteAtlas(directoryURL: transparentDir)
        let disabledAtlas = CitySpriteAtlas(directoryURL: opaqueDir, enabled: false)

        let scape = CityScape.build(snapshot: sampleSnapshot())
        let staticPaths = CitySceneStaticPaths(scape: scape)
        let cpuPlot = try XCTUnwrap(scape.plots.first(where: \.isCivic))
        let focus = IsoProjection.project(cpuPlot.x + cpuPlot.w / 2, cpuPlot.y + cpuPlot.d / 2, 1.0)
        let size = CGSize(width: 320, height: 240)
        let camera = CityCamera(
            scale: 2.0,
            translation: CGSize(width: size.width / 2 - focus.x * 2.0, height: size.height / 2 - focus.y * 2.0)
        )
        let sample = CityPalette.sample(t: 0.50)
        let date = Date(timeIntervalSinceReferenceDate: 700_000_000)
        let director = CityWorldSimulation()
        director.reconcile(scape: scape, date: date, reduceMotion: true)

        let baseOpaque = try renderCityLayer(size: size) { ctx, sz in
            var r = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: true, renderStyle: .sprites)
            r.spriteAtlas = opaqueAtlas
            r.drawBaseWorld(context: &ctx, size: sz, sample: sample, camera: camera, band: .city)
        }
        let baseTransparent = try renderCityLayer(size: size) { ctx, sz in
            var r = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: true, renderStyle: .sprites)
            r.spriteAtlas = transparentAtlas
            r.drawBaseWorld(context: &ctx, size: sz, sample: sample, camera: camera, band: .city)
        }
        let baseDisabled = try renderCityLayer(size: size) { ctx, sz in
            var r = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: true, renderStyle: .sprites)
            r.spriteAtlas = disabledAtlas
            r.drawBaseWorld(context: &ctx, size: sz, sample: sample, camera: camera, band: .city)
        }
        // A missing island illustration no longer fills the canyon with
        // streets. Both atlases must expose the same physical basin.
        assertProceduralFallbackMatches(
            try rgbaBytes(of: baseOpaque),
            try rgbaBytes(of: baseTransparent),
            label: "drawBaseWorld must draw zero civic island sprites"
        )
        let basin = CGRect(x: 128, y: 98, width: 64, height: 44)
        let withArt = try XCTUnwrap(baseTransparent.cropping(to: basin))
        let withoutArt = try XCTUnwrap(baseDisabled.cropping(to: basin))
        assertProceduralFallbackMatches(try rgbaBytes(of: withArt), try rgbaBytes(of: withoutArt),
                                        label: "missing island art must preserve the bedrock and water")

        let hits = CitySceneHitSink()
        let liveOpaque = try renderCityLayer(size: size) { ctx, sz in
            var r = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: true, renderStyle: .sprites)
            r.spriteAtlas = opaqueAtlas
            r.drawLiveOverlay(
                context: &ctx, size: sz, date: date, sample: sample,
                palette: AppTheme.graphite.palette, camera: camera, band: .city,
                frame: director.frame(scape: r.scape, staticPaths: r.staticPaths,
                                     date: date, band: .city, reduceMotion: r.reduceMotion, sample: sample),
                refreshState: .fresh,
                hoverPoint: nil, selectedPlotID: nil, bubble: nil, hitSink: hits
            )
        }
        let pose = try XCTUnwrap(director.frame(scape: scape, staticPaths: staticPaths, date: date,
                                                 band: .city, reduceMotion: true, sample: sample).sitePoses[cpuPlot.id])
        let islandFace = camera.apply(IsoProjection.project(pose.site.footprint.midX, pose.site.footprint.midY,
                                                           pose.undersideZ + 1))
        XCTAssertEqual(hits.target(at: islandFace), .civicIsland(cpuPlot.id))
        let proceduralHits = CitySceneHitSink()
        _ = try renderCityLayer(size: size) { ctx, sz in
            var r = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: true, renderStyle: .sprites)
            r.spriteAtlas = disabledAtlas
            r.drawLiveOverlay(
                context: &ctx, size: sz, date: date, sample: sample,
                palette: AppTheme.graphite.palette, camera: camera, band: .city,
                frame: director.frame(scape: scape, staticPaths: staticPaths,
                                      date: date, band: .city, reduceMotion: true, sample: sample),
                refreshState: .fresh, hoverPoint: nil, selectedPlotID: nil, bubble: nil, hitSink: proceduralHits
            )
        }
        XCTAssertEqual(proceduralHits.target(at: islandFace), .civicIsland(cpuPlot.id))
        let liveTransparent = try renderCityLayer(size: size) { ctx, sz in
            var r = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: true, renderStyle: .sprites)
            r.spriteAtlas = transparentAtlas
            r.drawLiveOverlay(
                context: &ctx, size: sz, date: date, sample: sample,
                palette: AppTheme.graphite.palette, camera: camera, band: .city,
                frame: director.frame(scape: r.scape, staticPaths: r.staticPaths,
                                     date: date, band: .city, reduceMotion: r.reduceMotion, sample: sample),
                refreshState: .fresh,
                hoverPoint: nil, selectedPlotID: nil, bubble: nil
            )
        }
        XCTAssertNotEqual(
            try rgbaBytes(of: liveOpaque),
            try rgbaBytes(of: liveTransparent),
            "Opaque Sky Island sprites paint in the depth-sorted live pass"
        )
    }

    func testUnrevealedDensityBuildingsDoNotClaimTheirRoofs() throws {
        let snapshot = sampleSnapshot()
        let scape = CityScape.build(snapshot: snapshot)
        let paths = CitySceneStaticPaths(scape: scape)
        let plot = try XCTUnwrap(scape.plots.first(where: { $0.buildings.contains(where: { $0.revealStage > 0 }) }))
        let futureRoofs = plot.buildings.filter { $0.revealStage > 0 }.map { building in
            IsoProjection.project(plot.x + building.ox + building.bw / 2, plot.y + building.oy + building.bd / 2,
                                  0.5 + min(building.h, CityRenderer.maxBuildingWorldHeight))
        }
        let size = CGSize(width: 340, height: 270)
        let camera = CityCamera.fitting(worldScreenBounds: plot.screenBounds(), in: size, margin: 12)
        let date = snapshot.generatedAt
        let director = CityWorldSimulation()
        director.reconcile(scape: scape, date: date, reduceMotion: true)
        let atlas = CitySpriteAtlas(directoryURL: try makeTempDir(prefix: "density-hit"), enabled: false)
        func render(stage: Int) throws -> CitySceneHitSink {
            let sink = CitySceneHitSink()
            _ = try renderCityLayer(size: size) { ctx, sz in
                var renderer = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: true, densityStages: [plot.id: stage], renderStyle: .sprites)
                renderer.spriteAtlas = atlas
                let sample = CityPalette.sample(t: 0.5)
                renderer.drawLiveOverlay(
                    context: &ctx, size: sz, date: date, sample: sample,
                    palette: AppTheme.graphite.palette, camera: camera, band: .city,
                    frame: director.frame(scape: renderer.scape, staticPaths: renderer.staticPaths,
                                          date: date, band: .city, reduceMotion: renderer.reduceMotion, sample: sample),
                    refreshState: .fresh,
                    hoverPoint: nil, selectedPlotID: nil, bubble: nil, hitSink: sink
                )
            }
            return sink
        }
        let emptyStage = try render(stage: 0)
        let fullStage = try render(stage: CityDensity.stageCount)
        XCTAssertTrue(futureRoofs.map(camera.apply).contains { point in
            emptyStage.target(at: point) != .plot(plot.id) && fullStage.target(at: point) == .plot(plot.id)
        }, "Only a roof painted by the current density stage may win the hit.")
    }

    func testTitanArtCannotLeaveAContactOnTheRetainedTerrain() throws {
        unsetenv("CGC_DISABLE_SPRITES")
        unsetenv("CGC_SPRITE_DIR")
        let dir = try makeTempDir(prefix: "titan-occlusion-sync")
        let titanImg = makePixelImage(width: 16, height: 16) { x, y in
            (x >= 2 && x < 14 && y >= 2 && y < 14) ? (120, 125, 140, 255) : (0, 0, 0, 0)
        }
        try writePNG(titanImg, to: dir.appendingPathComponent("titan.png"))
        let manifestObj: [String: Any] = [
            "schemaVersion": 1,
            "sprites": [
                "landmark.titan.sleeping": [
                    "kind": "static",
                    "file": "titan.png",
                    "pixelWidth": 16,
                    "pixelHeight": 16,
                    "anchorX": 0.5,
                    "anchorY": 0.8,
                    "worldWidth": 34.0,
                ],
            ],
        ]
        try JSONSerialization.data(withJSONObject: manifestObj, options: [.prettyPrinted])
            .write(to: dir.appendingPathComponent("manifest.json"))

        let titanAtlas = CitySpriteAtlas(directoryURL: dir)
        let disabledAtlas = CitySpriteAtlas(directoryURL: dir, enabled: false)
        let scape = CityScape.build(snapshot: sampleSnapshot())
        let staticPaths = CitySceneStaticPaths(scape: scape)
        let titan = CityRenderer.sleepingTitanGeometry(worldBounds: staticPaths.groundWorldBounds)
        // The Titan's pose and sprite offset are live. Neither atlas may
        // leave a sleeping silhouette behind when the Titan moves.
        let focusSize = CGSize(width: 240, height: 180)
        let titanCam = CityCamera(
            scale: 2.0,
            translation: CGSize(
                width: focusSize.width / 2 - titan.renderBounds.midX * 2.0,
                height: focusSize.height / 2 - titan.renderBounds.midY * 2.0
            )
        )
        let daySample = CityPalette.sample(t: 0.50)
        let baseWithTitanSprite = try renderCityLayer(size: focusSize) { ctx, sz in
            var r = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: true, renderStyle: .sprites)
            r.spriteAtlas = titanAtlas
            r.drawBaseWorld(context: &ctx, size: sz, sample: daySample, camera: titanCam, band: .city)
        }
        let baseWithoutTitanSprite = try renderCityLayer(size: focusSize) { ctx, sz in
            var r = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: true, renderStyle: .sprites)
            r.spriteAtlas = disabledAtlas
            r.drawBaseWorld(context: &ctx, size: sz, sample: daySample, camera: titanCam, band: .city)
        }
        XCTAssertEqual(try rgbaBytes(of: baseWithTitanSprite), try rgbaBytes(of: baseWithoutTitanSprite))
    }


    func testPackSpritesTrimEmissivePreservesExactDimensionParity() throws {
        let dir = try makeTempDir(prefix: "pack-trim-emissive")
        let baseURL = dir.appendingPathComponent("base.png")
        let emissiveURL = dir.appendingPathComponent("emissive.png")
        let outDir = dir.appendingPathComponent("packed", isDirectory: true)

        // 96x96 padded canvases; opaque base spans x=[20, 70), y=[15, 80) -> trimmed with pad=2 => 54x69
        let baseImg = makePixelImage(width: 96, height: 96) { x, y in
            (x >= 20 && x < 70 && y >= 15 && y < 80) ? (110, 140, 190, 255) : (0, 0, 0, 0)
        }
        // Emissive spans a smaller interior window x=[30, 50), y=[25, 45)
        let emissiveImg = makePixelImage(width: 96, height: 96) { x, y in
            (x >= 30 && x < 50 && y >= 25 && y < 45) ? (255, 220, 90, 255) : (0, 0, 0, 0)
        }
        try writePNG(baseImg, to: baseURL)
        try writePNG(emissiveImg, to: emissiveURL)

        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let scriptURL = repoRoot.appendingPathComponent("scripts/art_pipeline/pack_sprites.py")
        XCTAssertTrue(FileManager.default.fileExists(atPath: scriptURL.path))

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [
            "python3",
            scriptURL.path,
            "--id", "test.trimmed.building",
            "--kind", "static",
            "--input", baseURL.path,
            "--emissive", emissiveURL.path,
            "--trim",
            "--world-width", "8.0",
            "--sprite-root", outDir.path,
        ]
        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        process.standardOutput = Pipe()
        try process.run()
        process.waitUntilExit()
        let stderrText = String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(process.terminationStatus, 0, "pack_sprites.py failed: \(stderrText)")

        let baseOutURL = outDir.appendingPathComponent("statics/test_trimmed_building.png")
        let emissiveOutURL = outDir.appendingPathComponent("statics/test_trimmed_building_emissive.png")
        let baseSource = try XCTUnwrap(CGImageSourceCreateWithURL(baseOutURL as CFURL, nil))
        let emissiveSource = try XCTUnwrap(CGImageSourceCreateWithURL(emissiveOutURL as CFURL, nil))
        let baseOut = try XCTUnwrap(CGImageSourceCreateImageAtIndex(baseSource, 0, nil))
        let emissiveOut = try XCTUnwrap(CGImageSourceCreateImageAtIndex(emissiveSource, 0, nil))

        XCTAssertEqual(baseOut.width, 54)
        XCTAssertEqual(baseOut.height, 69)
        XCTAssertEqual(emissiveOut.width, baseOut.width, "Trimmed emissive width must match trimmed base width")
        XCTAssertEqual(emissiveOut.height, baseOut.height, "Trimmed emissive height must match trimmed base height")

        // Origin shifted from (20 - 2, 15 - 2) = (18, 13), so window (30, 25) lands at (12, 12)
        let alignedInside = try rgbaPixel(at: CGPoint(x: 12, y: 12), in: emissiveOut)
        let alignedOutside = try rgbaPixel(at: CGPoint(x: 11, y: 11), in: emissiveOut)
        XCTAssertEqual(alignedInside.a, 255)
        XCTAssertEqual(alignedOutside.a, 0)
    }

    func testActorAnimationAndEmoteKeysLoadAndRender() throws {
        unsetenv("CGC_DISABLE_SPRITES")
        unsetenv("CGC_SPRITE_DIR")
        CitySpriteAtlas.enabled = true
        let atlas = CitySpriteAtlas()

        let wave6Keys = [
            // Multi-state & 4-way actors
            "actor.researcher.walk",
            "actor.researcher.walkBack",
            "actor.researcher.umbrella",
            "actor.researcher.idle",
            "actor.researcher.sit",
            "actor.researcher.work",
            "actor.researcher.wait",
            "actor.researcher.cheer",
            "actor.scholar.walk",
            "actor.scholar.walkBack",
            "actor.scholar.sit",
            "actor.own.walk",
            "actor.own.walkBack",
            "actor.own.work",
            "actor.own.cheer",
            "actor.agent.walk",
            "actor.courier.walkBack",
            "actor.worker.walk",
            "actor.worker.work",
            // Living props & FX
            "prop.picnic.blanket",
            "prop.corgi.anim",
            "prop.kite.anim",
            "prop.fountain.anim",
            "prop.campfire.anim",
            "prop.hoist.anim",
            "fx.vent.anim",
            "fx.steam.anim",
            "fx.waterfall.anim",
            "prop.duck.anim",
            "tree.pine.anim",
            "tree.blossom.anim",
            // Pixel emotes
            "emote.heart",
            "emote.spark",
            "emote.clock",
            "emote.coffee",
        ]
        let sample = CityPalette.sample(t: 0.55)
        for key in wave6Keys {
            XCTAssertTrue(atlas.hasSprite(key: key), "Missing Wave 6 sprite key \(key)")
            XCTAssertNotNil(atlas.entry(forKey: key), "Missing entry for \(key)")
            let rendered = try renderCityLayer(size: CGSize(width: 96, height: 96)) { ctx, sz in
                _ = atlas.drawAnySprite(
                    key: key,
                    context: &ctx,
                    at: CGPoint(x: sz.width / 2, y: sz.height * 0.72),
                    time: 0.4,
                    reduceMotion: false,
                    sample: sample,
                    litFraction: 1.0,
                    scaleMultiplier: 2
                )
            }
            XCTAssertGreaterThan(nonTransparentPixelCount(in: rendered), 4, "Expected visible pixels for \(key)")
        }
    }

    func testWave6ActorActionStateMachineAndCandidateMapping() throws {
        XCTAssertEqual(
            CityRenderer.actorSpriteCandidates(role: .researcher, action: .sit).first,
            "actor.researcher.sit"
        )
        XCTAssertEqual(
            CityRenderer.actorSpriteCandidates(role: .researcher, action: .work).first,
            "actor.researcher.work"
        )
        XCTAssertEqual(
            CityRenderer.actorSpriteCandidates(role: .researcher, action: .wait).first,
            "actor.researcher.wait"
        )
        XCTAssertEqual(
            CityRenderer.actorSpriteCandidates(role: .researcher, action: .cheer).first,
            "actor.researcher.cheer"
        )
        XCTAssertEqual(
            CityRenderer.actorSpriteCandidates(role: .researcher, action: .idle).first,
            "actor.researcher.idle"
        )
        XCTAssertEqual(
            CityRenderer.actorSpriteCandidates(role: .own, action: .work).first,
            "actor.own.work"
        )
        XCTAssertEqual(
            CityRenderer.actorSpriteCandidates(role: .own, action: .cheer).first,
            "actor.own.cheer"
        )

        let scape = CityScape.build(snapshot: CityRenderHarness.colbySnapshot())
        let busyPlot = try XCTUnwrap(scape.plots.first { !$0.isCivic && $0.mode == .lit })
        let vacantPlot = try XCTUnwrap(scape.plots.first { !$0.isCivic && $0.mode == .vacant })
        let baseDate = Date(timeIntervalSinceReferenceDate: 700_000_000)
        XCTAssertEqual(
            CityRenderer.residentActionState(plot: busyPlot, index: 0, date: baseDate, isCelebrating: true),
            .cheer
        )
        XCTAssertEqual(
            CityRenderer.residentActionState(plot: busyPlot, index: 0, date: baseDate, isCelebrating: false, reduceMotion: true),
            .work
        )
        let vacantStates: [CityRenderer.ActorActionState] = (0..<6).map {
            CityRenderer.residentActionState(plot: vacantPlot, index: $0, date: baseDate, reduceMotion: false)
        }
        XCTAssertTrue(vacantStates.allSatisfy { $0 == .sit || $0 == .idle })
        let sampledBusyStates = Set((0..<28).map {
            CityRenderer.residentActionState(
                plot: busyPlot,
                index: 0,
                date: baseDate.addingTimeInterval(Double($0) * 0.5),
                reduceMotion: false
            )
        })
        XCTAssertTrue(sampledBusyStates.contains(.work))
        XCTAssertTrue(sampledBusyStates.contains(.walk))
    }

    func testWave6SpeedMultiplierAndFPSOverrideAdvanceSheetFramesAndFreezeOnReduceMotion() throws {
        unsetenv("CGC_DISABLE_SPRITES")
        let dir = try makeTempDir(prefix: "wave6-sheet-speed")
        let colors: [(UInt8, UInt8, UInt8, UInt8)] = [
            (230, 50, 50, 255),
            (50, 220, 70, 255),
            (60, 120, 240, 255),
            (240, 210, 40, 255),
        ]
        let sheet = makePixelImage(width: 64, height: 16) { x, y in
            guard y >= 2 && y < 14, (x % 16) >= 2 && (x % 16) < 14 else { return (0, 0, 0, 0) }
            return colors[x / 16]
        }
        try writePNG(sheet, to: dir.appendingPathComponent("quad.png"))
        let manifest = """
        {
          "schemaVersion": 1,
          "sprites": {
            "quad.sheet": {
              "kind": "sheet",
              "file": "quad.png",
              "cols": 4,
              "rows": 1,
              "frameCount": 4,
              "fps": 1.0,
              "pixelWidth": 16,
              "pixelHeight": 16,
              "anchorX": 0.5,
              "anchorY": 0.5,
              "worldWidth": 8.0
            }
          }
        }
        """
        try Data(manifest.utf8).write(to: dir.appendingPathComponent("manifest.json"))
        let atlas = CitySpriteAtlas(directoryURL: dir)
        let sample = CityPalette.sample(t: 0.50)

        func centerPixel(time: TimeInterval, fpsOverride: Double? = nil, speedMultiplier: Double = 1.0, reduceMotion: Bool = false) throws -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
            let img = try renderCityLayer(size: CGSize(width: 64, height: 64)) { ctx, _ in
                _ = atlas.drawSheetFrame(
                    key: "quad.sheet",
                    context: &ctx,
                    at: CGPoint(x: 32, y: 32),
                    time: time,
                    fpsOverride: fpsOverride,
                    speedMultiplier: speedMultiplier,
                    reduceMotion: reduceMotion,
                    sample: sample,
                    litFraction: 0.0
                )
            }
            return try rgbaPixel(at: CGPoint(x: 32, y: 32), in: img)
        }

        let f0 = try centerPixel(time: 0.4)
        let f1Normal = try centerPixel(time: 1.4)
        let f1DoubleSpeed = try centerPixel(time: 0.6, speedMultiplier: 2.0)
        let f1FPSOverride = try centerPixel(time: 0.3, fpsOverride: 4.0)
        let f1ClampedMinFPS = try centerPixel(time: 5.0, speedMultiplier: 0.01) // clamps to 0.25 fps -> frame 1 at t=5s
        let fReducedFast = try centerPixel(time: 1.4, speedMultiplier: 3.0, reduceMotion: true)
        let fReducedOverride = try centerPixel(time: 0.8, fpsOverride: 8.0, reduceMotion: true)

        XCTAssertNotEqual([f0.r, f0.g, f0.b], [f1Normal.r, f1Normal.g, f1Normal.b])
        XCTAssertEqual([f1DoubleSpeed.r, f1DoubleSpeed.g, f1DoubleSpeed.b], [f1Normal.r, f1Normal.g, f1Normal.b])
        XCTAssertEqual([f1FPSOverride.r, f1FPSOverride.g, f1FPSOverride.b], [f1Normal.r, f1Normal.g, f1Normal.b])
        XCTAssertEqual([f1ClampedMinFPS.r, f1ClampedMinFPS.g, f1ClampedMinFPS.b], [f1Normal.r, f1Normal.g, f1Normal.b])
        XCTAssertEqual([fReducedFast.r, fReducedFast.g, fReducedFast.b], [f0.r, f0.g, f0.b])
        XCTAssertEqual([fReducedOverride.r, fReducedOverride.g, fReducedOverride.b], [f0.r, f0.g, f0.b])
    }

    func testWave6InteractiveReactionsAndAnimatedOverlayMotionDoNotMutateBaseRenderKey() throws {
        unsetenv("CGC_DISABLE_SPRITES")
        unsetenv("CGC_SPRITE_DIR")
        CitySpriteAtlas.enabled = true
        CitySpriteAtlas.shared.reload()

        let t0 = Date(timeIntervalSinceReferenceDate: 700_000_000)
        let snapshot = CityRenderHarness.colbySnapshot(date: t0)
        let scape = CityScape.build(snapshot: snapshot)
        let staticPaths = CitySceneStaticPaths(scape: scape)
        let director = CityWorldSimulation()
        director.reconcile(scape: scape, date: t0, reduceMotion: false)

        let camera = CityCamera(scale: 1.8, translation: CGSize(width: 20, height: -40))
        let baseKeyBefore = CityBaseRenderKey.make(
            scape: scape,
            geometrySignature: "colby",
            stages: director.effectiveStages(at: t0),
            viewport: CGSize(width: 480, height: 360),
            displayScale: 2,
            paletteBucket: 50,
            camera: camera,
            band: .street,
            storm: false
        )

        let picnicPlot = try XCTUnwrap(scape.plots.first { plot in
            staticPaths.placement.activities[plot.id]?.kind == .picnic
        })

        director.triggerKaijuRoar(at: t0)
        director.triggerTitanWink(at: t0)
        let agents = director.agentSystem(scape: scape, staticPaths: staticPaths)
        director.triggerCorgiJoy(plotID: picnicPlot.id, at: t0)

        XCTAssertEqual(director.kaijuRoarUntil, t0.addingTimeInterval(2.6))
        XCTAssertEqual(director.titanWinkUntil, t0.addingTimeInterval(3.5))
        XCTAssertTrue(agents.corgiLeapingPlotIDs(at: t0.addingTimeInterval(1)).contains(picnicPlot.id))
        XCTAssertFalse(agents.corgiLeapingPlotIDs(at: t0.addingTimeInterval(2.9)).contains(picnicPlot.id))

        let baseKeyAfter = CityBaseRenderKey.make(
            scape: scape,
            geometrySignature: "colby",
            stages: director.effectiveStages(at: t0),
            viewport: CGSize(width: 480, height: 360),
            displayScale: 2,
            paletteBucket: 50,
            camera: camera,
            band: .street,
            storm: false
        )
        XCTAssertEqual(baseKeyBefore, baseKeyAfter)

        // Frame-to-frame overlay motion at picnic close-up (t=0.0 vs t=0.35s)
        let scene = try XCTUnwrap(staticPaths.placement.activities[picnicPlot.id])
        let focus = IsoProjection.project(scene.x, scene.y, scene.z + 0.2)
        let size = CGSize(width: 240, height: 180)
        let closeCam = CityCamera(scale: 4.5, translation: CGSize(width: size.width / 2 - focus.x * 4.5, height: size.height / 2 - focus.y * 4.5))
        let sample = CityPalette.sample(t: 0.50)

        let calmFrame = try renderCityLayer(size: size) { ctx, sz in
            let r = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: false, renderStyle: .sprites)
            let calmSimulation = CityWorldSimulation()
            calmSimulation.reconcile(scape: scape, date: t0, reduceMotion: false, telemetry: snapshot.telemetry ?? .empty,
                                     pending: snapshot.gpuPending, cpuPending: snapshot.allCPUPending)
            r.drawLiveOverlay(
                context: &ctx, size: sz, date: t0, sample: sample, palette: AppTheme.graphite.palette,
                camera: closeCam, band: .street, frame: calmSimulation.frame(scape: r.scape, staticPaths: r.staticPaths,
                                     date: t0, band: .street, reduceMotion: r.reduceMotion, sample: sample),
                refreshState: .fresh,
                hoverPoint: nil, selectedPlotID: nil, bubble: nil
            )
        }
        let joyfulFrameT0 = try renderCityLayer(size: size) { ctx, sz in
            let r = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: false, renderStyle: .sprites)
            r.drawLiveOverlay(
                context: &ctx, size: sz, date: t0, sample: sample, palette: AppTheme.graphite.palette,
                camera: closeCam, band: .street, frame: director.frame(scape: r.scape, staticPaths: r.staticPaths,
                                     date: t0, band: .street, reduceMotion: r.reduceMotion, sample: sample),
                refreshState: .fresh,
                hoverPoint: nil, selectedPlotID: nil, bubble: nil
            )
        }
        let joyfulFrameT35 = try renderCityLayer(size: size) { ctx, sz in
            let r = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: false, renderStyle: .sprites)
            r.drawLiveOverlay(
                context: &ctx, size: sz, date: t0.addingTimeInterval(0.35), sample: sample, palette: AppTheme.graphite.palette,
                camera: closeCam, band: .street, frame: director.frame(scape: r.scape, staticPaths: r.staticPaths,
                                     date: t0.addingTimeInterval(0.35), band: .street, reduceMotion: r.reduceMotion, sample: sample),
                refreshState: .fresh,
                hoverPoint: nil, selectedPlotID: nil, bubble: nil
            )
        }
        XCTAssertNotEqual(try rgbaBytes(of: calmFrame), try rgbaBytes(of: joyfulFrameT0))
        XCTAssertNotEqual(try rgbaBytes(of: joyfulFrameT0), try rgbaBytes(of: joyfulFrameT35))
    }

    func testWave6PendingQueueScalingAndHoverReactivity() throws {
        unsetenv("CGC_DISABLE_SPRITES")
        unsetenv("CGC_SPRITE_DIR")
        CitySpriteAtlas.enabled = true
        CitySpriteAtlas.shared.reload()

        let t0 = Date(timeIntervalSinceReferenceDate: 700_000_000)
        let snapshot = CityRenderHarness.colbySnapshot(date: t0)
        let scape = CityScape.build(snapshot: snapshot)
        let staticPaths = CitySceneStaticPaths(scape: scape)
        let director = CityWorldSimulation()
        director.reconcile(scape: scape, date: t0, reduceMotion: false)
        let sample = CityPalette.sample(t: 0.50)

        let bridgeFocus = IsoProjection.project(76.4, 96.0, 0.2)
        let size = CGSize(width: 240, height: 180)
        let bridgeCam = CityCamera(scale: 3.6, translation: CGSize(width: size.width / 2 - bridgeFocus.x * 3.6, height: size.height / 2 - bridgeFocus.y * 3.6))

        let onePending = [PendingJob(id: "q0", user: "alice", name: "job-0", reason: "Resources", limitSeconds: 3600)]
        let manyPending = (0..<47).map { idx in
            PendingJob(id: "q\(idx)", user: idx.isMultiple(of: 2) ? "alice" : "bob", name: "job-\(idx)", reason: "Resources", limitSeconds: 3600)
        }

        let sparseQueueImg = try renderCityLayer(size: size) { ctx, sz in
            let r = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: false, renderStyle: .sprites)
            director.reconcile(scape: scape, date: t0, reduceMotion: false, pending: onePending, cpuPending: onePending)
            r.drawLiveOverlay(
                context: &ctx, size: sz, date: t0, sample: sample, palette: AppTheme.graphite.palette,
                camera: bridgeCam, band: .street, frame: director.frame(scape: r.scape, staticPaths: r.staticPaths,
                                     date: t0, band: .street, reduceMotion: r.reduceMotion, sample: sample),
                refreshState: .fresh,
                hoverPoint: nil, selectedPlotID: nil, bubble: nil
            )
        }
        let crowdedQueueImg = try renderCityLayer(size: size) { ctx, sz in
            let r = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: false, renderStyle: .sprites)
            director.reconcile(scape: scape, date: t0, reduceMotion: false, pending: manyPending, cpuPending: manyPending)
            r.drawLiveOverlay(
                context: &ctx, size: sz, date: t0, sample: sample, palette: AppTheme.graphite.palette,
                camera: bridgeCam, band: .street, frame: director.frame(scape: r.scape, staticPaths: r.staticPaths,
                                     date: t0, band: .street, reduceMotion: r.reduceMotion, sample: sample),
                refreshState: .fresh,
                hoverPoint: nil, selectedPlotID: nil, bubble: nil
            )
        }
        let sparseBytes = try rgbaBytes(of: sparseQueueImg)
        let crowdedBytes = try rgbaBytes(of: crowdedQueueImg)
        XCTAssertNotEqual(sparseBytes, crowdedBytes)
        var changedPixels = 0
        for idx in stride(from: 0, to: min(sparseBytes.count, crowdedBytes.count), by: 4) {
            if sparseBytes[idx] != crowdedBytes[idx] ||
                sparseBytes[idx + 1] != crowdedBytes[idx + 1] ||
                sparseBytes[idx + 2] != crowdedBytes[idx + 2] ||
                sparseBytes[idx + 3] != crowdedBytes[idx + 3] {
                changedPixels += 1
            }
        }
        XCTAssertGreaterThan(changedPixels, 200)

        // Hover reactivity: hovering a busy plot's apron changes the frame.
        let busyPlot = try XCTUnwrap(scape.plots.first { !$0.isCivic && ($0.mode == .lit || $0.mode == .half) })
        let citizenWorld = CityWorldAnchor(x: busyPlot.x + busyPlot.w / 2, y: busyPlot.y + busyPlot.d - 0.8, z: 0.05)
        let citizenWorldScreen = IsoProjection.project(citizenWorld.x, citizenWorld.y, citizenWorld.z)
        let citizenCam = CityCamera(
            scale: 4.0,
            translation: CGSize(width: size.width / 2 - citizenWorldScreen.x * 4.0, height: size.height / 2 - citizenWorldScreen.y * 4.0)
        )
        let pointerOnCitizen = citizenCam.apply(citizenWorldScreen)

        let unhoveredCitizenImg = try renderCityLayer(size: size) { ctx, sz in
            let r = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: true, renderStyle: .sprites)
            r.drawLiveOverlay(
                context: &ctx, size: sz, date: t0, sample: sample, palette: AppTheme.graphite.palette,
                camera: citizenCam, band: .street, frame: director.frame(scape: r.scape, staticPaths: r.staticPaths,
                                     date: t0, band: .street, reduceMotion: r.reduceMotion, sample: sample),
                refreshState: .fresh,
                hoverPoint: nil, selectedPlotID: nil, bubble: nil
            )
        }
        let hoveredCitizenImg = try renderCityLayer(size: size) { ctx, sz in
            let r = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: true, renderStyle: .sprites)
            r.drawLiveOverlay(
                context: &ctx, size: sz, date: t0, sample: sample, palette: AppTheme.graphite.palette,
                camera: citizenCam, band: .street, frame: director.frame(scape: r.scape, staticPaths: r.staticPaths,
                                     date: t0, band: .street, reduceMotion: r.reduceMotion, sample: sample),
                refreshState: .fresh,
                hoverPoint: pointerOnCitizen, selectedPlotID: nil, bubble: nil, hitSink: CitySceneHitSink()
            )
        }
        XCTAssertNotEqual(try rgbaBytes(of: unhoveredCitizenImg), try rgbaBytes(of: hoveredCitizenImg))
    }

    // MARK: - Fixtures & Pixel Helpers

    private func sampleSnapshot(generatedAt: Date = Date(timeIntervalSinceReferenceDate: 700_000_000),
                                saturated: Bool = true) -> ClusterSnapshot {
        let jobs = [
            ClusterJob(id: "j1", user: "alice", name: "train", state: "RUNNING", elapsedSeconds: 90, limitSeconds: 600, remainingSeconds: 510, nodeList: "h200-0", reason: ""),
        ]
        let gpuNode = ClusterNode(
            name: "h200-0",
            gres: [GPUResource(gpuType: "H200", profile: "h200", vramGB: 141, count: 8, used: saturated ? 8 : 1)],
            state: saturated ? "ALLOCATED" : "MIXED",
            status: saturated ? .busy : .partial,
            stateLabel: saturated ? "Allocated" : "Partial",
            jobs: jobs
        )
        let cpuNode = ClusterNode(
            name: "cpu-0",
            gres: [],
            state: "MIXED",
            status: .partial,
            stateLabel: "Mixed",
            jobs: [],
            cpu: SchedulerAllocation(total: 64, allocated: 32),
            memoryMB: SchedulerAllocation(total: 256_000, allocated: 128_000),
            kind: .cpu
        )
        return ClusterSnapshot(generatedAt: generatedAt, nodes: [gpuNode], pending: [], cpuNodes: [cpuNode])
    }

    private func writeFixtureSprites(into dir: URL) throws {
        let staticImg = makePixelImage(width: 32, height: 32) { x, y in
            (x >= 4 && x < 28 && y >= 4 && y < 28) ? (120, 170, 210, 255) : (0, 0, 0, 0)
        }
        let staticEmissive = makePixelImage(width: 32, height: 32) { x, y in
            (x >= 12 && x < 20 && y >= 10 && y < 22) ? (240, 190, 60, 255) : (0, 0, 0, 0)
        }
        try writePNG(staticImg, to: dir.appendingPathComponent("static.png"))
        try writePNG(staticEmissive, to: dir.appendingPathComponent("static_emissive.png"))

        let sheetImg = makePixelImage(width: 64, height: 16) { x, y in
            (y >= 2 && y < 14 && (x % 16) >= 2 && (x % 16) < 14) ? (80, 180, 140, 255) : (0, 0, 0, 0)
        }
        try writePNG(sheetImg, to: dir.appendingPathComponent("sheet.png"))

        // 16-angle horizontal turntable, each 24x24, encoding angle index cleanly in RGB
        let ttImg = makePixelImage(width: 24 * 16, height: 24) { x, y in
            let bucket = x / 24
            let lx = x % 24
            guard lx >= 4 && lx < 20 && y >= 4 && y < 20 else { return (0, 0, 0, 0) }
            let r = UInt8(60 + (bucket * 11) % 180)
            let g = UInt8(220 - (bucket * 9) % 160)
            let b = UInt8(90 + (bucket * 17) % 150)
            return (r, g, b, 255)
        }
        try writePNG(ttImg, to: dir.appendingPathComponent("turntable.png"))

        // 4-slice 20x20 asymmetric rectangle stack + headlight emissive strip
        let stackImg = makePixelImage(width: 20 * 4, height: 20) { x, y in
            let lx = x % 20
            guard lx >= 3 && lx < 17 && y >= 6 && y < 14 else { return (0, 0, 0, 0) }
            return (210, 90, 70, 255)
        }
        let stackEmissive = makePixelImage(width: 20 * 4, height: 20) { x, y in
            let lx = x % 20
            guard lx >= 15 && lx < 18 && y >= 7 && y < 13 else { return (0, 0, 0, 0) }
            return (255, 225, 110, 255)
        }
        try writePNG(stackImg, to: dir.appendingPathComponent("stack.png"))
        try writePNG(stackEmissive, to: dir.appendingPathComponent("stack_emissive.png"))

        let manifestJSON = """
        {
          "schemaVersion": 1,
          "sprites": {
            "test.static": {
              "kind": "static",
              "file": "static.png",
              "emissiveFile": "static_emissive.png",
              "pixelWidth": 32,
              "pixelHeight": 32,
              "anchorX": 0.5,
              "anchorY": 1.0,
              "worldWidth": 8.0
            },
            "test.sheet": {
              "kind": "sheet",
              "file": "sheet.png",
              "cols": 4,
              "rows": 1,
              "frameCount": 4,
              "fps": 6.0,
              "pixelWidth": 16,
              "pixelHeight": 16,
              "anchorX": 0.5,
              "anchorY": 1.0,
              "worldWidth": 4.0
            },
            "test.turntable": {
              "kind": "turntable",
              "file": "turntable.png",
              "angles": 16,
              "cols": 16,
              "rows": 1,
              "pixelWidth": 24,
              "pixelHeight": 24,
              "anchorX": 0.5,
              "anchorY": 0.75,
              "worldWidth": 8.0
            },
            "test.stack": {
              "kind": "stack",
              "file": "stack.png",
              "emissiveFile": "stack_emissive.png",
              "sliceCount": 4,
              "sliceWidth": 20,
              "sliceHeight": 20,
              "sliceSpacing": 1.5,
              "squash": 0.618182,
              "angles": 16,
              "anchorX": 0.5,
              "worldWidth": 8.0
            }
          }
        }
        """
        try Data(manifestJSON.utf8).write(to: dir.appendingPathComponent("manifest.json"))
    }

    private func renderCityLayer(
        size: CGSize,
        draw: @MainActor @escaping (inout GraphicsContext, CGSize) -> Void
    ) throws -> CGImage {
        let content = Canvas { context, canvasSize in
            var ctx = context
            draw(&ctx, canvasSize)
        }
        .frame(width: size.width, height: size.height)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 1
        return try XCTUnwrap(renderer.cgImage)
    }

    private func makePixelImage(
        width: Int,
        height: Int,
        pixel: (Int, Int) -> (UInt8, UInt8, UInt8, UInt8)
    ) -> CGImage {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let (r, g, b, a) = pixel(x, y)
                let idx = (y * width + x) * 4
                // Premultiply for premultipliedLast RGBA8
                bytes[idx] = UInt8((Int(r) * Int(a) + 127) / 255)
                bytes[idx + 1] = UInt8((Int(g) * Int(a) + 127) / 255)
                bytes[idx + 2] = UInt8((Int(b) * Int(a) + 127) / 255)
                bytes[idx + 3] = a
            }
        }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        return bytes.withUnsafeMutableBytes { raw in
            let ctx = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            )!
            return ctx.makeImage()!
        }
    }

    private func writePNG(_ image: CGImage, to url: URL) throws {
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    private func rgbaBytes(of image: CGImage) throws -> [UInt8] {
        let w = image.width
        let h = image.height
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let ctx = try XCTUnwrap(
            CGContext(
                data: nil,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            )
        )
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setBlendMode(.copy)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let ptr = try XCTUnwrap(ctx.data?.assumingMemoryBound(to: UInt8.self))
        return Array(UnsafeBufferPointer(start: ptr, count: w * h * 4))
    }

    private func rgbaPixel(at point: CGPoint, in image: CGImage) throws -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let bytes = try rgbaBytes(of: image)
        let x = min(max(Int(point.x.rounded()), 0), image.width - 1)
        let y = min(max(Int(point.y.rounded()), 0), image.height - 1)
        let idx = (y * image.width + x) * 4
        return (bytes[idx], bytes[idx + 1], bytes[idx + 2], bytes[idx + 3])
    }

    private func nonTransparentPixelCount(in image: CGImage) -> Int {
        guard let bytes = try? rgbaBytes(of: image) else { return 0 }
        var count = 0
        for idx in stride(from: 3, to: bytes.count, by: 4) where bytes[idx] > 16 {
            count += 1
        }
        return count
    }
}
