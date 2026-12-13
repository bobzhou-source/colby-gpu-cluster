import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityShorelineTests: XCTestCase {
    func testShorelineScatterHasEveryKindAndBuildsVoxels() {
        let features = CityShoreline.features
        XCTAssertGreaterThan(features.filter { $0.kind == .boulder }.count, 3)
        XCTAssertGreaterThan(features.filter { $0.kind == .reeds }.count, 3)
        XCTAssertEqual(features.filter { $0.kind == .lantern }, [CityShoreline.islandLantern])
        for feature in features {
            switch feature.kind {
            case .boulder: XCTAssertFalse(CityShoreline.boulder(variant: feature.variant).isEmpty)
            case .reeds: XCTAssertFalse(CityShoreline.reeds(variant: feature.variant).isEmpty)
            case .lantern: XCTAssertFalse(CityShoreline.picnicLantern(emission: 0).isEmpty)
            }
        }
    }

    func testShorelineFeaturesStayInTheChannelAtOrBelowTheBank() {
        let channel = CGMutablePath()
        channel.addLines(between: CityScape.riverPolygon().map { CGPoint(x: $0.0, y: $0.1) })
        channel.closeSubpath()
        for feature in CityShoreline.features {
            XCTAssertTrue(channel.contains(CGPoint(x: feature.x, y: feature.y)), "\(feature) left the river")
            XCTAssertGreaterThanOrEqual(feature.z, CityWaterline.surfaceZ)
            XCTAssertLessThanOrEqual(feature.z, 0)
        }
    }

    func testShorelineFeaturesClearTheBridgeAndFerryDock() {
        let dock = CityVehicleSystem.ferryDock
        for feature in CityShoreline.features {
            let footprint = CGRect(x: feature.x - feature.radius, y: feature.y - feature.radius,
                                   width: 2 * feature.radius, height: 2 * feature.radius)
            XCTAssertFalse(footprint.intersects(CityBridge.deck), "\(feature) touches the bridge deck")
            XCTAssertFalse(footprint.intersects(CityBridge.natureClearance), "\(feature) crowds the bridge")
            for point in [dock.anchor, dock.mooring] {
                XCTAssertGreaterThanOrEqual(hypot(point.x - feature.x, point.y - feature.y),
                                            CityShoreline.ferryDockClearance, "\(feature) crowds the ferry dock")
            }
        }
    }
}
