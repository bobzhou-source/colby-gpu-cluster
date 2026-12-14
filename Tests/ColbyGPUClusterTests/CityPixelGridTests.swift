import SwiftUI
import XCTest
@testable import ColbyGPUCluster

final class CityPixelGridTests: XCTestCase {
    func testSlantedCordKeepsAllColumnsConnectedAcrossOrigin() {
        var cord = Path()
        CityPixelGrid.screen.addLine(&cord, from: CGPoint(x: -4.5, y: -2.5), to: CGPoint(x: 5.5, y: 2.5))
        for column in 0...10 {
            let x = -4.5 + CGFloat(column), y = -2.5 + CGFloat((column + 1) / 2)
            XCTAssertTrue(cord.contains(CGPoint(x: x, y: y)), "missing cord cell in column \(column)")
            XCTAssertFalse(cord.contains(CGPoint(x: x, y: y + 1)))
        }
    }

    func testDashContinuesAcrossRingCornerRatherThanRestarting() {
        var ring = Path()
        CityPixelGrid.screen.addPolyline(&ring, [CGPoint(x: 0.5, y: 0.5), CGPoint(x: 4.5, y: 0.5),
                                                  CGPoint(x: 4.5, y: 6.5)], dash: 3, gap: 2)
        XCTAssertTrue(ring.contains(CGPoint(x: 2.5, y: 0.5)))
        XCTAssertFalse(ring.contains(CGPoint(x: 4.5, y: 0.5)))
        XCTAssertTrue(ring.contains(CGPoint(x: 4.5, y: 1.5)))
        XCTAssertFalse(ring.contains(CGPoint(x: 4.5, y: 4.5)))
    }

    func testTaperAndDitherStayOnWholeCells() {
        let grid = CityPixelGrid.screen
        var wedge = Path()
        grid.addWedge(&wedge, CGPoint(x: 0.9, y: 0.2), CGPoint(x: 5.4, y: 0.2),
                      CGPoint(x: 4.2, y: 5.8), CGPoint(x: 2.5, y: 5.8))
        XCTAssertTrue(wedge.contains(CGPoint(x: 1.5, y: 0.5)))
        XCTAssertFalse(wedge.contains(CGPoint(x: 1.5, y: 5.5)))
        XCTAssertTrue(wedge.contains(CGPoint(x: 3.5, y: 5.5)))
        XCTAssertEqual(wedge.boundingRect.minY, 0)
        XCTAssertEqual(wedge.boundingRect.maxY, 6)

        var hard = Path(), dithered = Path()
        grid.addDisc(&hard, at: .zero, rx: 4, ry: 3)
        grid.addDisc(&dithered, at: .zero, rx: 4, ry: 3, fringe: true)
        XCTAssertFalse(hard.contains(CGPoint(x: -4.5, y: 0.5)))
        XCTAssertTrue(dithered.contains(CGPoint(x: -4.5, y: 0.5)))
        XCTAssertFalse(dithered.contains(CGPoint(x: -4.5, y: -0.5)))
        XCTAssertTrue(dithered.contains(CGPoint(x: 4.5, y: -0.5)))
    }

    func testLightningLandsAtTwoDifferentRoofHeightsWithoutCrossingTheStreet() {
        let westRoof = CGPoint(x: 180, y: 187), eastRoof = CGPoint(x: 600, y: 373)
        let paths = CityWeatherFX.lightningPaths(size: CGSize(width: 760, height: 540), time: 65.1,
                                                targets: (westRoof, eastRoof))
        XCTAssertTrue(paths.bolt.contains(westRoof))
        XCTAssertTrue(paths.bolt.contains(eastRoof))
        XCTAssertFalse(paths.bolt.contains(CGPoint(x: westRoof.x, y: westRoof.y + 14)))
        XCTAssertLessThanOrEqual(paths.bolt.boundingRect.maxY, eastRoof.y + 3)
    }

    func testSlabJointsPaintTheSurfaceWithoutChangingItsHeightOrOutline() {
        let detailed = CityVoxelProps.plotPodium(width: 236, depth: 162, height: 20, ruined: false, detailed: true)
            .rasterize(stride: 3)
        let plain = CityVoxelProps.plotPodium(width: 236, depth: 162, height: 20, ruined: false, detailed: false)
            .rasterize(stride: 3)
        let changed = zip(detailed.pixels, plain.pixels).filter { $0.0.color != $0.1.color }
        XCTAssertGreaterThan(changed.count, 20)
        for (joint, stone) in changed {
            XCTAssertEqual(joint.alpha, stone.alpha)
            XCTAssertEqual(joint.z, stone.z, accuracy: 0.0005)
            XCTAssertEqual(joint.normal, stone.normal)
            XCTAssertEqual(joint.normal.z, 1)
        }
    }
}
