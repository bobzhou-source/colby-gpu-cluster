import CoreGraphics
import Foundation
import XCTest

@testable import ColbyGPUCluster

@MainActor
final class CityTerrainVisibilityTests: XCTestCase {
    private let size = CGSize(width: 920, height: 720)

    func testProvinceFramingShowsNorthAndWestVoxelHighlands() {
        let scape = makeScape()
        let paths = CitySceneStaticPaths(scape: scape)
        let camera = CityCamera.fitting(worldScreenBounds: paths.framedWorldBounds, in: size, margin: 24, labelInset: 30)
        let viewport = CGRect(origin: .zero, size: size).insetBy(dx: 20, dy: 20)
        let ground = paths.groundWorldBounds
        let peaks = paths.terrain.chunks.filter { $0.box.maxZ >= 7 }
        XCTAssertTrue(peaks.contains { $0.box.maxX > ground.minX + 26 && $0.box.minY < ground.minY + 16 })
        XCTAssertTrue(peaks.contains { $0.box.maxY > ground.minY + 26 && $0.box.minX < ground.minX + 16 })
        for chunk in peaks {
            let b = chunk.screenBounds
            XCTAssertTrue(viewport.contains(camera.apply(b.origin)))
            XCTAssertTrue(viewport.contains(camera.apply(CGPoint(x: b.maxX, y: b.maxY))))
        }
    }

    func testWoodlandIsDenseAndContainsOneGiantClearingTree() {
        let paths = CitySceneStaticPaths(scape: makeScape())

        XCTAssertGreaterThan(paths.forest.count, 120)
        XCTAssertEqual(paths.forest.filter { $0.size >= 10 }.count, 1)
        XCTAssertEqual(paths.giantTree.size, 22)
        XCTAssertTrue(paths.forest.contains(paths.giantTree))
    }


    func testProvinceFramingShowsBraidedIslandAwayFromViewportEdge() {
        let scape = makeScape()
        let camera = provinceCamera(for: scape)
        let islandMid = (
            CityScape.riverIslandRange.lowerBound
                + CityScape.riverIslandRange.upperBound
        ) / 2
        let islandWorld = CityScape.riverPoint(
            islandMid,
            lateral: CityScape.riverIslandLateral
        )
        let island = camera.apply(IsoProjection.project(islandWorld.x, islandWorld.y))

        XCTAssertGreaterThan(island.x, 40)
        XCTAssertLessThan(island.x, size.width - 120)
        XCTAssertGreaterThan(island.y, 40)
        XCTAssertLessThan(island.y, size.height - 40)
    }

    func testBraidedIslandOccupiesOpenWaterBetweenBridgeAndLagoon() {
        XCTAssertGreaterThanOrEqual(CityScape.riverIslandRange.lowerBound, 0.66)
        XCTAssertLessThanOrEqual(
            CityScape.riverIslandRange.upperBound,
            CityScape.riverLagoonRange.lowerBound
        )
    }

    private func makeScape() -> CityScape {
        var nodes: [ClusterNode] = []
        for index in 0..<9 {
            let tier = GPUTier.allCases[index % GPUTier.allCases.count]
            let resource = GPUResource(
                gpuType: tier.shortLabel,
                profile: tier.rawValue,
                vramGB: 80,
                count: 1,
                used: 0
            )
            nodes.append(ClusterNode(
                name: "n\(index + 1)",
                gres: [resource],
                state: "up",
                status: .idle,
                stateLabel: "up",
                jobs: []
            ))
        }
        let snapshot = ClusterSnapshot(
            generatedAt: Date(timeIntervalSinceReferenceDate: 700_000_000),
            nodes: nodes,
            pending: []
        )
        return CityScape.build(snapshot: snapshot)
    }

    private func provinceCamera(for scape: CityScape) -> CityCamera {
        CityCamera.fitting(
            worldScreenBounds: scape.plots
                .map { $0.screenBounds() }
                .reduce(CGRect.null) { $0.union($1) },
            in: size,
            margin: 24,
            labelInset: 30
        )
    }
}
