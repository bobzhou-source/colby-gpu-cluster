import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityRuntimeEraTests: XCTestCase {
    func testFestivalLightsAreSuspendedEmissiveGlassOnAContinuousMetalCable() throws {
        let span = CityRenderer.festivalSpan(length: 144, closes: true, phase: 0, amber: 2, gold: 4)
        for angle in [0, 4] {
            let buffer = span.rasterize(angle: angle)
            let pixels = buffer.pixels.filter { $0.alpha != 0 }
            let cable = Set(buffer.pixels.indices.compactMap { index in
                buffer.pixels[index].color == 0x41363A ? index % buffer.width : nil
            })
            let first = try XCTUnwrap(cable.min()), last = try XCTUnwrap(cable.max())
            XCTAssertGreaterThan(last - first, 130, "the cable must cross the full span")
            XCTAssertTrue((first...last).allSatisfy { cable.contains($0) }, "each stair must meet the next")
            let glass = pixels.filter { $0.material == .glass }
            XCTAssertTrue(glass.contains { $0.emission == 255 })
            XCTAssertTrue(glass.contains { $0.emission == 127 })
            let low = try XCTUnwrap(glass.map(\.z).min())
            let high = try XCTUnwrap(glass.map(\.z).max())
            XCTAssertGreaterThan(high - low, 6, "a hanging string must sag")
            XCTAssertTrue(pixels.contains { $0.material == .wood && $0.z < low })
            XCTAssertTrue(pixels.contains { $0.material == .metal && $0.z > high })
            XCTAssertTrue(pixels.allSatisfy { $0.emission == 0 || $0.material == .glass })
        }
    }

    private func job(_ id: String, elapsed: Int?, limit: Int? = 100_000, state: String = "RUNNING") -> ClusterJob {
        ClusterJob(id: id, user: "user-\(id)", name: "train-\(id)", state: state, elapsedSeconds: elapsed,
                   limitSeconds: limit, remainingSeconds: nil, nodeList: "n1", reason: "None")
    }

    private func gpuNode(_ jobs: [ClusterJob]) -> ClusterNode {
        ClusterNode(
            name: "n1",
            gres: [GPUResource(gpuType: "h200", profile: "h200", vramGB: 141, count: 1, used: jobs.isEmpty ? 0 : 1)],
            state: "up", status: jobs.isEmpty ? .idle : .busy, stateLabel: jobs.isEmpty ? "idle" : "allocated", jobs: jobs
        )
    }

    func testEraThresholds() {
        let cases: [(Int?, CityRuntimeEra)] = [
            (nil, .idle), (0, .idle), (180, .kickoff), (599, .kickoff), (600, .settling), (1_800, .settling),
            (3_600, .campus), (7_200, .campus), (14_400, .thriving), (28_800, .thriving),
            (43_200, .citadel), (64_800, .citadel),
        ]
        for (elapsed, era) in cases {
            XCTAssertEqual(CityRuntimeEra(elapsedSeconds: elapsed), era, "elapsed \(String(describing: elapsed))")
        }
        XCTAssertEqual(CityRuntimeEra.citadel.rawValue, 5)
    }

    func testNodeEraUsesLongestRunningJobAndTooltipLabel() {
        let node = gpuNode([job("a", elapsed: 900), job("b", elapsed: 64_800), job("c", elapsed: 90_000, state: "PENDING")])
        XCTAssertEqual(CityRuntimeEra(node: node), .citadel)
        XCTAssertEqual(CityRuntimeEra.label(for: node), "18.0h · Citadel")
        XCTAssertNil(CityRuntimeEra.label(for: gpuNode([])))
        // A running job whose elapsed time is not reported yet has just started.
        XCTAssertEqual(CityRuntimeEra(node: gpuNode([job("a", elapsed: nil)])), .kickoff)
    }

    func testCPUNodeHasRuntimeEraAndDensity() throws {
        let cpu = ClusterNode(name: "c1", gres: [], state: "up", status: .busy, stateLabel: "mixed",
                              jobs: [job("a", elapsed: 7_200, limit: 14_400)], kind: .cpu)
        XCTAssertEqual(CityRuntimeEra(node: cpu), .campus)
        XCTAssertGreaterThan(CityDensity.stage(for: cpu), 0)

        // End to end: the civic island's plot carries its CPU node's era.
        let snapshot = CityRenderHarness.civicSnapshot()
        let scape = CityScape.build(snapshot: snapshot)
        let island = try XCTUnwrap(scape.plots.first { $0.isCivic && !$0.node.jobs.isEmpty })
        let director = CityWorldSimulation()
        let date = snapshot.generatedAt
        director.reconcile(scape: scape, date: date, reduceMotion: false)
        let era = try XCTUnwrap(director.effectiveEras(at: date)[island.id])
        XCTAssertGreaterThan(era, .idle)
        XCTAssertEqual(era, CityRuntimeEra(node: island.node))
    }

    func testMatureJobCompletionWindsDownOverFortyFiveSeconds() throws {
        let running = CityScape.build(snapshot: ClusterSnapshot(
            generatedAt: Date(timeIntervalSince1970: 1_000), nodes: [gpuNode([job("a", elapsed: 64_800)])], pending: []))
        let finished = CityScape.build(snapshot: ClusterSnapshot(
            generatedAt: Date(timeIntervalSince1970: 1_060), nodes: [gpuNode([])], pending: []))
        let plot = try XCTUnwrap(running.plots.first { !$0.isCivic })
        let director = CityWorldSimulation()
        let start = Date(timeIntervalSince1970: 1_000)
        director.reconcile(scape: running, date: start, reduceMotion: false)
        XCTAssertEqual(director.effectiveEras(at: start)[plot.id], .citadel)
        XCTAssertEqual(director.festivalLights(at: start)[plot.id], 1)
        let matureStage = try XCTUnwrap(director.effectiveStages(at: start)[plot.id])
        XCTAssertGreaterThan(matureStage, 0)

        let done = start.addingTimeInterval(60)
        var completed = gpuNode([])
        completed.jobs = [job("a", elapsed: 64_860, state: "COMPLETED")]
        director.reconcile(scape: finished, date: done, reduceMotion: false,
                           observation: .init(snapshot: .init(generatedAt: done, nodes: [completed], pending: [])))
        XCTAssertEqual(director.settledEras[plot.id], .idle)
        XCTAssertNotNil(director.windDownByPlot[plot.id])
        XCTAssertEqual(director.effectiveEras(at: done)[plot.id], .citadel)

        let midway = done.addingTimeInterval(20)
        let midEra = try XCTUnwrap(director.effectiveEras(at: midway)[plot.id])
        XCTAssertLessThan(midEra, .citadel)
        XCTAssertGreaterThan(midEra, .idle)
        let midLights = try XCTUnwrap(director.festivalLights(at: midway)[plot.id])
        XCTAssertGreaterThan(midLights, 0.3)
        XCTAssertLessThan(midLights, 0.7)
        XCTAssertGreaterThan(director.effectiveStages(at: midway)[plot.id] ?? 0, 0)

        let after = done.addingTimeInterval(46)
        XCTAssertEqual(director.effectiveEras(at: after)[plot.id], .idle)
        XCTAssertNil(director.festivalLights(at: after)[plot.id])
        XCTAssertEqual(director.effectiveStages(at: after)[plot.id], 0)
    }

    func testCampgroundClearingKeepsTreesOffTheCampButFramesIt() {
        let paths = CityDioramaFixture.paths
        XCTAssertFalse(paths.campgrounds.isEmpty)
        for camp in paths.campgrounds {
            var framing = 0
            for tree in paths.forest {
                let distance = hypot(tree.x - camp.center.x, tree.y - camp.center.y)
                let canopy = CitySceneStaticPaths.treeCanopyRadius(tree)
                XCTAssertGreaterThan(distance - canopy, CitySceneStaticPaths.campRingRadius,
                                     "tree at (\(tree.x), \(tree.y)) overlaps camp at \(camp.center)")
                if distance < CitySceneStaticPaths.campClearingRadius + 3 { framing += 1 }
            }
            XCTAssertGreaterThanOrEqual(framing, 3, "camp at \(camp.center) lost its framing ring")
        }
    }

    func testEraLayersPaintDistinctPixelsAndShareTheCache() throws {
        let scape = CityScape.build(snapshot: CityRenderHarness.demoSnapshot())
        let plot = try XCTUnwrap(scape.plots.first { !$0.isCivic && !$0.buildings.isEmpty })
        let building = try XCTUnwrap(plot.buildings.first)
        let design = CityVoxelBuildings.Design(plot: plot, building: building, slot: 0)
        let activity = CityVoxelBuildings.Activity(state: .allocated, heat: 2, owner: false)
        func stack(_ era: CityRuntimeEra) -> CityVoxelStack {
            CityVoxelBuildings.stack(design: design, building: building, activity: activity, height: design.height,
                                     complete: true, era: CityVoxelBuildings.layerEra(era, host: true))
        }
        let night = CityPalette.sample(t: 0.96)
        func shaded(_ era: CityRuntimeEra) throws -> Data {
            let buffer = stack(era).rasterize()
            let lights = CityVoxelBuildings.lights(design, building: building, activity: activity, night: 1, era: era)
            let image = CityPixelLighting.shade(buffer, sample: night, lights: lights, storm: false, flash: false)
            let data = try XCTUnwrap(image.dataProvider?.data as Data?)
            XCTAssertTrue(data.contains { $0 != 0 })
            return data
        }
        let kickoff = try shaded(.kickoff), campus = try shaded(.campus), citadel = try shaded(.citadel)
        XCTAssertNotEqual(kickoff, campus)
        XCTAssertNotEqual(campus, citadel)
        XCTAssertNotEqual(kickoff, citadel)
        // The citadel spire carries a lit beacon and its own night light.
        XCTAssertGreaterThan(stack(.citadel).rasterize().pixels.count { $0.emission >= 250 },
                             stack(.thriving).rasterize().pixels.count { $0.emission >= 250 })
        let beacon = CityVoxelBuildings.lights(design, building: building, activity: activity, night: 1, era: .citadel)
        XCTAssertGreaterThan(beacon.count,
                             CityVoxelBuildings.lights(design, building: building, activity: activity, night: 1, era: .thriving).count)
        // Non-host pavilions never carry crowns or scaffolds.
        XCTAssertEqual(CityVoxelBuildings.layerEra(.citadel, host: false), .campus)
        XCTAssertEqual(CityVoxelBuildings.layerEra(.kickoff, host: false), .idle)

        // One cached sprite per era: repeat frames reuse it, eras never alias.
        let cache = CityVoxelCache()
        var builds = 0
        func sprite(_ era: CityRuntimeEra) -> CGImage {
            cache.sprite(key: "pavilion:e\(era.rawValue)", angle: 0, sample: night, lights: [], storm: false, flash: false) {
                builds += 1
                return stack(era).rasterize()
            }.image
        }
        let images = [CityRuntimeEra.kickoff, .campus, .citadel].map(sprite)
        XCTAssertEqual(builds, 3)
        for (era, image) in zip([CityRuntimeEra.kickoff, .campus, .citadel], images) {
            XCTAssertTrue(sprite(era) === image)
        }
        XCTAssertEqual(builds, 3)
        XCTAssertFalse(images[0] === images[2])
    }
}
