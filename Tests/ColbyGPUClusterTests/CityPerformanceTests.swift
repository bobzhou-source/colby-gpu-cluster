import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import XCTest
@testable import ColbyGPUCluster

/// Guards for the frame-cost work: culling must never change visible
/// pixels, and caches must keep their working set across pan frames.
@MainActor
final class CityPerformanceTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_788_998_400)

    // MARK: - Culling parity

    /// The live overlay culls plots, trees, props, actors and ground tiles
    /// against the viewport. Culled frames must paint exactly the pixels of
    /// the same frame with every object issued, so nothing near an edge
    /// pops (tall buildings, canopies, cast shadows, walkers, plaza tiles).
    func testCulledOverlayMatchesTheUnculledOverlay() throws {
        let size = CGSize(width: 320, height: 220)
        // Off-centre, so the viewport edges cut through buildings and streets.
        let offCentre: (World, CGFloat) -> CityCamera = { world, scale in
            var camera = world.streetCamera(scale: scale, size: size)
            camera.translation.width += 61
            camera.translation.height -= 37
            return camera
        }
        // A street lamp's foot just below the bottom edge: only its pole
        // and lantern reach into view.
        let lampBelowEdge: (World, CGFloat) -> CityCamera = { world, scale in
            let junction = world.scape.trafficControl.controls.first { $0.kind == .signal }?.intersection.point ?? .zero
            let lamp = world.scape.lamps.min { a, b in
                hypot(a.0 - junction.x, a.1 - junction.y) < hypot(b.0 - junction.x, b.1 - junction.y)
            }!
            let foot = IsoProjection.project(lamp.0, lamp.1, 0)
            return CityCamera(scale: scale, translation: CGSize(width: size.width / 2 - foot.x * scale,
                                                                height: size.height + 20 - foot.y * scale))
        }
        for (dayFraction, scale, cameraFor) in [(0.55, 1.2, offCentre), (0.95, 2.4, offCentre), (0.95, 2.8, lampBelowEdge)] {
            let world = try World(date: date, dayFraction: dayFraction)
            let band = ZoomBand(scale: scale)
            let state = world.state(band: band)
            let camera = cameraFor(world, scale)

            // SwiftUI's rasterizer adapts to recent frame workload: after an
            // unculled frame, antialiased edges and label glyphs of the next
            // frame can shift by a level. Every compared culled frame follows
            // an unculled one, and the renderer warms until frames repeat.
            var culled = try world.overlay(camera: camera, size: size, band: band, state: state)
            for attempt in 0..<8 {
                _ = try withoutCulling { try world.overlay(camera: camera, size: size, band: band, state: state) }
                let next = try world.overlay(camera: camera, size: size, band: band, state: state)
                defer { culled = next }
                if attempt >= 3, try differingPixels(culled, next) == 0 { break }
            }
            let unculled = try withoutCulling { try world.overlay(camera: camera, size: size, band: band, state: state) }
            let culledAgain = try world.overlay(camera: camera, size: size, band: band, state: state)
            XCTAssertGreaterThan(try opaquePixels(culled), Int(size.width * size.height) / 8, "Fixture must paint the world")
            XCTAssertEqual(try differingPixels(culled, culledAgain), 0, "Warm frames must repeat at scale \(scale)")
            let differing = try differingPixels(culledAgain, unculled)
            XCTAssertEqual(differing, 0, "Culling changed \(differing) visible pixels at scale \(scale)")
        }
    }

    /// Ground textures issue only the tiles inside the clip. Each window
    /// onto a textured lot must match the same window with every tile
    /// issued, under a zoomed transform with a fractional tile size.
    func testTiledTextureCullingMatchesTheUnculledFill() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CityPerformanceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        // Every texel differs, so a misplaced tile cannot match by accident.
        try writePNG(pixelImage(width: 12, height: 7) { x, y in
            (UInt8(40 + x * 17), UInt8(30 + y * 29), UInt8((x * 7 + y * 13) % 255), 255)
        }, to: dir.appendingPathComponent("ground.png"))
        let manifest: [String: Any] = [
            "schemaVersion": 1,
            "sprites": ["ground.test": ["kind": "static", "file": "ground.png", "pixelWidth": 12, "pixelHeight": 7]],
        ]
        try JSONSerialization.data(withJSONObject: manifest).write(to: dir.appendingPathComponent("manifest.json"))
        let atlas = CitySpriteAtlas(directoryURL: dir)
        let sample = CityPalette.sample(t: 0.5)
        var lot = Path()
        lot.move(to: CGPoint(x: 80, y: 4))
        lot.addLine(to: CGPoint(x: 156, y: 60))
        lot.addLine(to: CGPoint(x: 80, y: 116))
        lot.addLine(to: CGPoint(x: 4, y: 60))
        lot.closeSubpath()

        func render(window: CGRect) throws -> CGImage {
            let content = Canvas { context, _ in
                context.translateBy(x: -window.minX, y: -window.minY)
                context.scaleBy(x: 2.5, y: 2.5)
                XCTAssertTrue(atlas.drawTiledTexture(key: "ground.test", context: &context, in: lot,
                                                     sample: sample, tileWorldSize: 1.3))
            }
            .frame(width: window.width, height: window.height)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 1
            return try XCTUnwrap(renderer.cgImage)
        }

        for window in [CGRect(x: 130, y: 90, width: 140, height: 100), CGRect(x: 0, y: 110, width: 90, height: 70),
                       CGRect(x: 310, y: 120, width: 90, height: 60), CGRect(x: 157, y: 3, width: 33, height: 41)] {
            let culled = try render(window: window)
            let unculled = try withoutCulling { try render(window: window) }
            XCTAssertGreaterThan(try opaquePixels(culled), 0, "Window \(window) must show the lot")
            XCTAssertEqual(try differingPixels(culled, unculled), 0, "Tile culling changed pixels in \(window)")
        }
    }

    private func withoutCulling<T>(_ body: () throws -> T) rethrows -> T {
        CityRenderPolicies.viewportCulling = false
        defer { CityRenderPolicies.viewportCulling = true }
        return try body()
    }

    // MARK: - Cache stability

    /// Strict LRU under a cyclic working set larger than the budget misses
    /// on every lookup. Entries pinned by the current or previous frame
    /// must survive, so every frame after the first hits.
    func testPinnedCostCacheKeepsAnOversizedWorkingSetAcrossFrames() {
        var pinned = CityVoxelCache.CostCache<Int, Int>(byteLimit: 100, countLimit: 64, pinnedByteLimit: 1_000)
        var strict = CityVoxelCache.CostCache<Int, Int>(byteLimit: 100, countLimit: 64)
        let workingSet = Array(0..<24) // 240 bytes against a 100-byte budget

        func runFrame(_ cache: inout CityVoxelCache.CostCache<Int, Int>, keys: [Int]) -> Int {
            cache.beginFrame()
            let before = cache.misses
            for key in keys where cache.value(for: key) == nil {
                cache.insert(key, for: key, cost: 10)
            }
            return cache.misses - before
        }

        XCTAssertEqual(runFrame(&pinned, keys: workingSet), workingSet.count)
        XCTAssertEqual(runFrame(&strict, keys: workingSet), workingSet.count)
        for frame in 2...6 {
            XCTAssertEqual(runFrame(&pinned, keys: workingSet), 0, "Pinned cache missed in pan frame \(frame)")
            XCTAssertEqual(runFrame(&strict, keys: workingSet), workingSet.count, "Strict LRU should thrash")
        }
        XCTAssertEqual(pinned.byteCount, 240)

        // Once the view moves on, the old set is no longer pinned: the next
        // inserts shrink the cache back under its soft budget.
        let moved = Array(1_000..<1_005)
        XCTAssertEqual(runFrame(&pinned, keys: moved), moved.count)
        XCTAssertEqual(runFrame(&pinned, keys: moved), 0)
        _ = runFrame(&pinned, keys: [2_000])
        XCTAssertLessThanOrEqual(pinned.byteCount, pinned.byteLimit)
        XCTAssertNotNil(pinned.value(for: 1_000), "The current view's entries stay cached")
    }

    /// The pinned ceiling stays a hard bound even when one frame touches
    /// more than it holds.
    func testPinnedCostCacheNeverExceedsItsCeiling() {
        var cache = CityVoxelCache.CostCache<Int, Int>(byteLimit: 100, countLimit: 1_000, pinnedByteLimit: 300)
        cache.beginFrame()
        for key in 0..<80 {
            cache.insert(key, for: key, cost: 10)
            XCTAssertLessThanOrEqual(cache.byteCount, 300)
        }
        XCTAssertNil(cache.value(for: 49))
        XCTAssertEqual(cache.value(for: 50), 50)
        XCTAssertEqual(cache.value(for: 79), 79)

        // One visible stamp can be larger than the soft budget, but not
        // larger than the hard ceiling. It ages out like any other stamp.
        cache.insert(80, for: 80, cost: 300)
        cache.insert(81, for: 81, cost: 301)
        XCTAssertEqual(cache.count, 1)
        XCTAssertEqual(cache.byteCount, 300)
        XCTAssertEqual(cache.value(for: 80), 80)
        XCTAssertNil(cache.value(for: 81))
        cache.beginFrame()
        cache.beginFrame()
        XCTAssertNil(cache.value(for: 80))
        XCTAssertEqual(cache.byteCount, 0)
    }

    func testCostCachePromotesHitsAndEvictsExpiredEntriesBeforePinnedEntries() {
        var cache = CityVoxelCache.CostCache<Int, Int>(byteLimit: 60, countLimit: 8, pinnedByteLimit: 140)
        cache.beginFrame()
        for key in 0..<3 { cache.insert(key, for: key, cost: 10) }
        cache.beginFrame()
        for key in 3..<5 { cache.insert(key, for: key, cost: 10) }
        XCTAssertEqual(cache.value(for: 0), 0)  // previous to current
        cache.beginFrame()
        XCTAssertEqual(cache.value(for: 2), 2)  // evictable to current
        cache.insert(5, for: 5, cost: 30)

        XCTAssertNil(cache.value(for: 1))
        XCTAssertEqual(cache.byteCount, 70)  // only pinned entries remain
        cache.beginFrame()
        XCTAssertNil(cache.value(for: 3), "the oldest of the newly expired entries is removed first")
        XCTAssertEqual(cache.value(for: 4), 4)
        XCTAssertEqual(cache.value(for: 0), 0)
        XCTAssertEqual(cache.value(for: 2), 2)
        XCTAssertEqual(cache.value(for: 5), 5)
        XCTAssertEqual(cache.byteCount, 60)
    }

    func testCostCacheHardCountEvictsLeastRecentPinnedEntry() {
        var cache = CityVoxelCache.CostCache<Int, Int>(byteLimit: 12, countLimit: 3, pinnedByteLimit: 100)
        for key in 0..<3 { cache.insert(key, for: key, cost: 4) }
        cache.beginFrame()
        XCTAssertEqual(cache.value(for: 0), 0)
        cache.insert(3, for: 3, cost: 4)
        XCTAssertEqual(cache.count, 3)
        XCTAssertNil(cache.value(for: 1))
        XCTAssertEqual(cache.value(for: 2), 2)
        XCTAssertEqual(cache.value(for: 0), 0)
        XCTAssertEqual(cache.value(for: 3), 3)
    }

    func testPlacementAliasCannotPromoteARecycledCacheSlot() throws {
        var cache = CityVoxelCache.CostCache<Int, String>(byteLimit: 10, countLimit: 2, pinnedByteLimit: 20)
        let slot = try XCTUnwrap(cache.insert("first", for: 1, cost: 10))
        cache.insert("second", for: 2, cost: 10)
        cache.beginFrame()
        XCTAssertTrue(cache.touch(at: slot) { $0 == "first" })
        cache.insert("third", for: 3, cost: 10)
        XCTAssertEqual(cache.value(for: 1), "first")
        XCTAssertNil(cache.value(for: 2))
        XCTAssertEqual(cache.value(for: 3), "third")
        cache.insert("fourth", for: 4, cost: 10)
        XCTAssertFalse(cache.touch(at: slot) { $0 == "first" })
        XCTAssertEqual(cache.value(for: 4), "fourth")
    }

    func testCostCacheReplacesWithoutChargingTheOldCostOrDroppingOtherKeys() {
        var cache = CityVoxelCache.CostCache<Int, String>(byteLimit: 20, countLimit: 2)
        cache.insert("first", for: 1, cost: 10)
        cache.insert("old", for: 2, cost: 10)
        cache.insert("new", for: 2, cost: 8)
        XCTAssertEqual(cache.count, 2)
        XCTAssertEqual(cache.byteCount, 18)
        XCTAssertEqual(cache.value(for: 1), "first")
        XCTAssertEqual(cache.value(for: 2), "new")

        cache.insert("larger", for: 2, cost: 20)
        XCTAssertEqual(cache.byteCount, 20)
        XCTAssertEqual(cache.count, 1)
        XCTAssertNil(cache.value(for: 1))
        XCTAssertEqual(cache.value(for: 2), "larger")
        cache.insert("too large", for: 2, cost: 21)
        XCTAssertNil(cache.value(for: 2))
        XCTAssertEqual(cache.byteCount, 0)
    }

    /// Voxel sprites are keyed in world space: panning back and forth over
    /// the same streets reshades nothing once both views have been drawn.
    func testPanningReusesShadedVoxelSprites() throws {
        let world = try World(date: date, dayFraction: 0.95)
        let size = CGSize(width: 320, height: 220)
        let start = world.streetCamera(scale: 1.8, size: size)
        var panned = start
        panned.translation.width -= 57
        panned.translation.height += 23
        let state = world.state(band: .city)

        _ = try world.overlay(camera: start, size: size, band: .city, state: state)
        _ = try world.overlay(camera: panned, size: size, band: .city, state: state)
        let warmed = CityRenderer.voxelCacheMisses
        for camera in [start, panned, start, panned] {
            _ = try world.overlay(camera: camera, size: size, band: .city, state: state)
        }
        XCTAssertEqual(CityRenderer.voxelCacheMisses["shaded"], warmed["shaded"], "Panning reshaded voxel sprites")
        XCTAssertEqual(CityRenderer.voxelCacheMisses["shadow"], warmed["shadow"], "Panning recast voxel shadows")
    }

    /// Placement queries index per-tag tables by ordinal; the ordinals must
    /// be dense and unique.
    func testOccupancyTagOrdinalsAreDense() {
        XCTAssertEqual(CityOccupancy.Tag.allCases.map(\.ordinal), Array(CityOccupancy.Tag.allCases.indices))
    }

    // MARK: - Fixture

    private struct World {
        let scape: CityScape
        let staticPaths: CitySceneStaticPaths
        let director: CityWorldSimulation
        let renderer: CityRenderer
        let sample: CityPalette.Sample
        let date: Date

        @MainActor
        init(date: Date, dayFraction: Double) throws {
            self.date = date
            scape = CityScape.build(snapshot: CityRenderHarness.colbySnapshot(date: date))
            staticPaths = CitySceneStaticPaths(scape: scape)
            director = CityWorldSimulation()
            director.reconcile(scape: scape, date: date, reduceMotion: false)
            renderer = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: false, renderStyle: .voxel)
            sample = CityPalette.sample(t: dayFraction)
        }

        @MainActor
        func streetCamera(scale: CGFloat, size: CGSize) -> CityCamera {
            let junction = scape.trafficControl.controls.first { $0.kind == .signal }?.intersection.point ?? .zero
            let point = IsoProjection.project(junction.x, junction.y, 0)
            return CityCamera(scale: scale, translation: CGSize(width: size.width / 2 - point.x * scale,
                                                                height: size.height / 2 - point.y * scale))
        }

        @MainActor
        func state(band: ZoomBand) -> CityFrameState {
            director.frame(scape: scape, staticPaths: staticPaths, date: date, band: band,
                           reduceMotion: false, sample: sample)
        }

        @MainActor
        func overlay(camera: CityCamera, size: CGSize, band: ZoomBand, state: CityFrameState) throws -> CGImage {
            let content = Canvas { context, canvasSize in
                renderer.drawLiveOverlay(
                    context: &context, size: canvasSize, date: date, sample: sample,
                    palette: AppTheme.graphite.palette, camera: camera, band: band, frame: state,
                    refreshState: .fresh, hoverPoint: nil, selectedPlotID: nil, bubble: nil
                )
            }
            .frame(width: size.width, height: size.height)
            let imageRenderer = ImageRenderer(content: content)
            imageRenderer.scale = 1
            return try XCTUnwrap(imageRenderer.cgImage)
        }
    }

    // MARK: - Pixels

    private func rgba(_ image: CGImage) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        XCTAssertTrue(drawn)
        return bytes
    }

    private func differingPixels(_ a: CGImage, _ b: CGImage) throws -> Int {
        XCTAssertEqual(a.width, b.width)
        XCTAssertEqual(a.height, b.height)
        let lhs = try rgba(a), rhs = try rgba(b)
        guard lhs.count == rhs.count else { return max(lhs.count, rhs.count) / 4 }
        var count = 0
        for pixel in stride(from: 0, to: lhs.count, by: 4)
            where lhs[pixel] != rhs[pixel] || lhs[pixel + 1] != rhs[pixel + 1]
            || lhs[pixel + 2] != rhs[pixel + 2] || lhs[pixel + 3] != rhs[pixel + 3] {
            count += 1
        }
        return count
    }

    private func opaquePixels(_ image: CGImage) throws -> Int {
        try rgba(image).enumerated().filter { $0.offset % 4 == 3 && $0.element > 200 }.count
    }

    private func pixelImage(width: Int, height: Int, pixel: (Int, Int) -> (UInt8, UInt8, UInt8, UInt8)) -> CGImage {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let (r, g, b, a) = pixel(x, y)
                let index = (y * width + x) * 4
                bytes[index] = r; bytes[index + 1] = g; bytes[index + 2] = b; bytes[index + 3] = a
            }
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    private func writePNG(_ image: CGImage, to url: URL) throws {
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }
}
