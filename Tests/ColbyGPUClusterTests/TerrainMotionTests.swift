import CoreGraphics
import Foundation
import XCTest
@testable import ColbyGPUCluster

@MainActor final class TerrainMotionTests: XCTestCase {
    func testAbyssHoldsFerryHeadingAndPositionUntilTheSurgeClears() {
        var vehicles = CityVehicleSystem()
        func ferry(_ seconds: Double, speed: Double = 1, halted: Bool = false) -> CityVehicle {
            vehicles.sampleFerry(date: Date(timeIntervalSinceReferenceDate: seconds), reduceMotion: false,
                                 speedMultiplier: speed, halted: halted)
        }
        let sailing = ferry(12)
        XCTAssertEqual(sailing.portCall, .crossing)
        let halted = ferry(12, halted: true)
        XCTAssertEqual(halted.worldPosition, sailing.worldPosition)
        XCTAssertEqual(halted.kind, sailing.kind)
        XCTAssertEqual(halted.portCall, .halted(berthed: false))
        XCTAssertEqual(ferry(52, speed: 2, halted: true), halted)
        let resumed = ferry(70)
        XCTAssertEqual(resumed, sailing)
        XCTAssertNotEqual(ferry(71).worldPosition, sailing.worldPosition)
    }

    func testWindFieldPushesOutwardAndTurnsTheGrassOnlyInsideItsFootprint() {
        let force = CityGrassForce(center: .zero, radius: 10, strength: 1, spin: 1.2)
        let grass = CGPoint(x: 3, y: 0), v = force.velocity(at: grass, time: 1)
        XCTAssertGreaterThan(v.dx, 0)
        XCTAssertGreaterThan(v.dy, v.dx)
        XCTAssertNotEqual(v, force.velocity(at: grass, time: 0))
        XCTAssertEqual(force.velocity(at: CGPoint(x: 10.2, y: 0), time: 1), .zero)
    }

    func testWetRippleMaskLeavesTheRaisedIslandAndBeachDry() {
        let s = CityShoreline.islandMid, water = CityShoreline.wetSurface
        func surface(_ lateral: CGFloat) -> CGPoint {
            let p = CityScape.riverPoint(s, lateral: lateral)
            return IsoProjection.project(p.x, p.y, CityWaterline.surfaceZ)
        }
        XCTAssertTrue(water.contains(surface(-3), eoFill: true))
        XCTAssertFalse(water.contains(surface(CityScape.riverIslandLateral), eoFill: true))
        XCTAssertFalse(water.contains(surface(CityScape.riverEastBank(s) - 0.2), eoFill: true))
    }
}
