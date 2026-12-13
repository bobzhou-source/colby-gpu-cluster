import CoreGraphics
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityRenderPlanTests: XCTestCase {
    func testVisiblePlotsComeFromStaticRenderBounds() throws {
        let scape = CityScape.build(snapshot: try snapshot(sinfo: """
        h200-01|idle|gpu:H200:1
        a100-01|idle|gpu:A100:1
        l40s-01|idle|gpu:L40S:1
        """))
        let staticPaths = CitySceneStaticPaths(scape: scape)
        let targetPlot = try XCTUnwrap(scape.sortedPlots.dropFirst().first)
        let targetBounds = try XCTUnwrap(staticPaths.renderBoundsByPlotID[targetPlot.id])
        let camera = CityCamera(
            scale: 2,
            translation: CGSize(
                width: -targetBounds.midX * 2 + 100,
                height: -targetBounds.midY * 2 + 100
            )
        )

        let plan = CityRenderPlan(
            scape: scape,
            staticPaths: staticPaths,
            camera: camera,
            size: CGSize(width: 200, height: 200),
            band: .city
        )
        let expectedVisiblePlotIDs = scape.sortedPlots
            .filter { staticPaths.renderBoundsByPlotID[$0.id, default: .null].intersects(plan.visibleRect) }
            .map(\.id)
        let expectedLightPlotIDs = scape.sortedPlots
            .filter { staticPaths.lightBoundsByPlotID[$0.id, default: .null].intersects(plan.visibleRect) }
            .map(\.id)

        XCTAssertEqual(plan.visiblePlots.map(\.id), expectedVisiblePlotIDs)
        XCTAssertEqual(plan.onscreenPlots.map(\.id), expectedVisiblePlotIDs)
        XCTAssertEqual(plan.lightPlots.map(\.id), expectedLightPlotIDs)
        XCTAssertTrue(Set(expectedVisiblePlotIDs).isSubset(of: expectedLightPlotIDs))
        XCTAssertEqual(plan.visibleRect, CGRect(x: targetBounds.midX - 50, y: targetBounds.midY - 50, width: 100, height: 100))
        XCTAssertTrue(plan.visiblePlots.contains { $0.id == targetPlot.id })
    }

    func testBandAndLifeScalePropagateFromOnePlanInput() throws {
        let scape = CityScape.build(snapshot: try snapshot(sinfo: "h200-01|idle|gpu:H200:1"))
        let staticPaths = CitySceneStaticPaths(scape: scape)

        let streetPlan = CityRenderPlan(
            scape: scape,
            staticPaths: staticPaths,
            camera: CityCamera(scale: 2.7, translation: .zero),
            size: CGSize(width: 320, height: 240),
            band: .street
        )
        let provincePlan = CityRenderPlan(
            scape: scape,
            staticPaths: staticPaths,
            camera: CityCamera(scale: 0.9, translation: .zero),
            size: CGSize(width: 320, height: 240),
            band: .province
        )

        XCTAssertEqual(streetPlan.band, .street)
        XCTAssertEqual(provincePlan.band, .province)
        XCTAssertLessThan(provincePlan.lifeScale.smokeRadius, streetPlan.lifeScale.smokeRadius)
        XCTAssertLessThan(provincePlan.lifeScale.fireworkRadius, streetPlan.lifeScale.fireworkRadius)
    }

    func testFramedWorldBoundsReturnsTheCachedBuildValue() throws {
        let scape = CityScape.build(snapshot: try snapshot(sinfo: "h200-01|idle|gpu:H200:1"))
        let staticPaths = CitySceneStaticPaths(scape: scape)
        XCTAssertEqual(
            CitySceneView.framedWorldBounds(scape: scape, staticPaths: staticPaths),
            staticPaths.framedWorldBounds
        )
    }

    func testForestCullKeepsTreesWhoseCanopyOverlapsTheViewport() throws {
        let scape = CityScape.build(snapshot: try snapshot(sinfo: """
        h200-01|idle|gpu:H200:1
        a100-01|idle|gpu:A100:1
        l40s-01|idle|gpu:L40S:1
        """))
        let staticPaths = CitySceneStaticPaths(scape: scape)
        let tree = try XCTUnwrap(staticPaths.forest.max(by: { $0.size < $1.size }))
        let bounds = CitySceneStaticPaths.forestTreeProjectedBounds(tree)
        XCTAssertGreaterThan(bounds.height, 40, "Padding must cover the tallest sprite crown.")
        let camera = CityCamera(
            scale: 3.5,
            translation: CGSize(
                width: -bounds.midX * 3.5 + 80,
                height: -bounds.minY * 3.5 + 20
            )
        )
        let plan = CityRenderPlan(
            scape: scape,
            staticPaths: staticPaths,
            camera: camera,
            size: CGSize(width: 160, height: 120),
            band: .street
        )
        XCTAssertTrue(
            plan.visibleForest.contains(tree),
            "A tree whose padded crown intersects the street viewport must survive culling."
        )
        XCTAssertEqual(plan.visibleForest, plan.visibleForest.sorted {
            ($0.x + $0.y) != ($1.x + $1.y) ? ($0.x + $0.y) < ($1.x + $1.y) : $0.x < $1.x
        })
    }

    private func snapshot(sinfo: String, squeue: String = "") throws -> ClusterSnapshot {
        try SlurmParser.parseSnapshot(
            """
            ===SINFO===
            \(sinfo)
            ===SQUEUE===
            \(squeue)
            ===RC=== 0 0
            """,
            now: Date(timeIntervalSince1970: 1_000)
        )
    }
}
