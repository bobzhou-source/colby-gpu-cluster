import XCTest
@testable import ColbyGPUCluster

final class CityGolemRunestoneTests: XCTestCase {
    func testRunestonesRiseFromAnEmptyTerraceAndTourThroughStaggeredStages() {
        let stones = CityVoxelGolemTerrace.stones.indices
        XCTAssertEqual(stones.count, 5)
        let during = stones.map { CityVoxelGolemTerrace.stage(stone: $0, rise: 0.29) }
        XCTAssertGreaterThan(Set(during).count, 1, "the stones should not all jump up together")
        let settled = CityVoxelGolemTerrace.riseStages
        for stone in stones {
            let hidden = CityVoxelGolemTerrace.stage(stone: stone, rise: 0)
            let emerged = CityVoxelGolemTerrace.stage(stone: stone, rise: 1)
            XCTAssertEqual(hidden, 0)
            XCTAssertEqual(emerged, settled)
            XCTAssertTrue(CityVoxelGolemTerrace.runestone(stone: stone, stage: hidden).rasterize().pixels.allSatisfy { $0.alpha == 0 })
            let top = (1...settled).map { stage -> CGFloat in
                let stamp = CityVoxelGolemTerrace.runestone(stone: stone, stage: stage).rasterize()
                let row = (stamp.pixels.firstIndex { $0.alpha > 0 } ?? stamp.pixels.count) / stamp.width
                return CGFloat(row) - stamp.anchor.y
            }
            for (lower, higher) in zip(top, top.dropFirst()) {
                XCTAssertLessThan(higher, lower, "raising a stone must raise its visible cap")
            }
        }
    }

    func testOverviewStonesKeepCarvedMarksAndMoss() {
        let settled = CityVoxelGolemTerrace.riseStages
        var glyphs = Set<Set<SIMD2<Int>>>()
        for stone in CityVoxelGolemTerrace.stones.indices {
            let stamp = CityVoxelGolemTerrace.runestone(stone: stone, stage: settled).rasterize(stride: 6)
            let cuts = Set(stamp.pixels.indices.compactMap { index -> SIMD2<Int>? in
                let pixel = stamp.pixels[index]
                guard pixel.emission > 0 else { return nil }
                return SIMD2(index % stamp.width - Int(stamp.anchor.x), index / stamp.width - Int(stamp.anchor.y))
            })
            XCTAssertFalse(cuts.isEmpty, "a rune must remain readable at overview raster stride")
            XCTAssertTrue(stamp.pixels.contains { $0.alpha > 0 && $0.material == .foliage })
            XCTAssertTrue(stamp.pixels.contains { $0.alpha > 0 && $0.material == .stone && $0.emission == 0 })
            glyphs.insert(cuts)
        }
        XCTAssertGreaterThan(glyphs.count, 2)
    }

    @MainActor
    func testDeckReceivesHumanScaleFlowersAndSortsBeforeTheRaisedTitan() throws {
        let terrace = CityVoxelGolemTerrace.self
        let bloom = terrace.flowers(variant: 1, stage: 2)
        let height = bloom.worldExtent.height * terrace.flowerScale
        let metresPerUnit = 1.75 / CityScale.humanHeight
        XCTAssertTrue((0.6...0.9).contains(height * metresPerUnit))
        XCTAssertGreaterThanOrEqual(terrace.flowerHeight, height)
        XCTAssertEqual(bloom.worldBottom, 0)

        let center = CGPoint(x: 40, y: 80)
        let scape = CityDioramaFixture.scape
        let renderer = CityRenderer(scape: scape, staticPaths: CityDioramaFixture.paths, reduceMotion: true)
        let caster = renderer.shadowPainter(CityLighting.sample(palette: CityPalette.sample(t: 0.5)))
        var queue = CityLiveQueue()
        let awake = CityVoxelTitan(wake: 1, load: 0, winking: false, date: .distantPast, reduceMotion: true)
        let titan = awake.worldBox(at: center, surfaceZ: terrace.deckZ)
        let resting = CityVoxelTitan.resting.worldBox(at: center, surfaceZ: terrace.deckZ)
        queue.enqueue(CitySceneEntity(id: "titan", sortKey: 0, box: titan)) { _ in }
        renderer.enqueueGolemDeck(queue: &queue, caster: caster, center: center, visible: titan.projectedBounds)
        let order = queue.sortedItems()
        let deck = try XCTUnwrap(order.first)
        XCTAssertEqual(deck.id, terrace.receiverID)
        XCTAssertEqual(order.last?.id, "titan")
        XCTAssertEqual(deck.box.maxZ, titan.minZ)
        let apex = CGFloat(awake.stack().heightRange.upperBound) * CityVoxelTitan.scale / CityVoxelStack.groundTexelsPerWorldUnit
        XCTAssertEqual(titan.maxZ, terrace.deckZ + apex, accuracy: 1e-9, "Depth must include the raised canopy")
        XCTAssertGreaterThan(titan.maxZ, resting.maxZ, "Waking lifts the canopy above the resting silhouette")
        let mask = terrace.deckSurface(center: center)
        XCTAssertTrue(mask.contains(IsoProjection.project(center.x, center.y, titan.minZ)))
        XCTAssertFalse(mask.contains(IsoProjection.project(deck.box.maxX - 0.1, deck.box.maxY - 0.1, titan.minZ)))
    }

    @MainActor
    func testDefenseAnimationDoesNotRestartOnEveryFrameOrAnimateReducedMotion() {
        let history = CityCreaturePresentation()
        XCTAssertEqual(history.golem(ward: false, healthy: true, now: 100, still: false).rise, 0)
        XCTAssertEqual(history.golem(ward: true, healthy: false, now: 101, still: false).rise, 0)
        let mid = history.golem(ward: true, healthy: false, now: 101.35, still: false).rise
        XCTAssertGreaterThan(mid, 0)
        XCTAssertLessThan(mid, 1)
        XCTAssertEqual(history.golem(ward: true, healthy: false, now: 103, still: false).rise, 1)
        _ = history.golem(ward: false, healthy: true, now: 104, still: true)
        XCTAssertEqual(history.golem(ward: true, healthy: false, now: 105, still: true).rise, 1)
    }
}
