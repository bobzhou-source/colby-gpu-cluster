import CoreGraphics
import Foundation
import XCTest
@testable import ColbyGPUCluster

final class CityReactivityEnvTests: XCTestCase {
    func testLightningMovesBetweenBucketsWithoutJitterWithinOneFlash() {
        let width: CGFloat = 640
        for bolt in 0..<2 {
            let before = CityWeatherFX.lightningX(time: 65.1, bolt: bolt, width: width)
            XCTAssertEqual(before, CityWeatherFX.lightningX(time: 65.25, bolt: bolt, width: width))
            XCTAssertGreaterThan(abs(before - CityWeatherFX.lightningX(time: 71.6, bolt: bolt, width: width)), 1)
        }
        let target: CGFloat = 124
        let strike = CityWeatherFX.lightningX(time: 71.6, bolt: 0, width: width, targetX: target)
        XCTAssertLessThanOrEqual(abs(strike - target), 0.1 * width)
    }

    func testCloudsOnlyDriftDownwindAndWrapOffscreen() {
        let padding = 0.2
        func x(_ time: Double, wind: Double) -> Double {
            CityWeatherFX.wrappedCloudX(seed: 0.24, travel: time * CityWeatherFX.cloudDriftSpeed(wind: wind), padding: padding)
        }
        for wind in [0.0, 0.3, 1.0] {
            XCTAssertGreaterThan(x(2, wind: wind), x(1, wind: wind))
            XCTAssertGreaterThan(x(3, wind: wind), x(2, wind: wind))
        }
        XCTAssertGreaterThan(x(3, wind: 1), x(3, wind: 0.3))
        XCTAssertEqual(CityWeatherFX.wrappedCloudX(seed: 0.95, travel: 0.30, padding: padding), -0.15, accuracy: 0.0001)
    }

    @MainActor
    func testWindChangeSpeedsUpExistingCloudsWithoutResettingThem() {
        let simulation = CityWorldSimulation()
        let start = Date(timeIntervalSinceReferenceDate: 100)
        let change = start.addingTimeInterval(10)
        let scape = CityScape.build(snapshot: .empty)
        simulation.reconcile(scape: scape, date: start, reduceMotion: false)
        let calmTravel = simulation.cloudTravel(at: change)
        let pending = (1...6).map {
            PendingJob(id: "\($0)", user: "worker", name: "batch", reason: "Resources", limitSeconds: 3600)
        }
        simulation.reconcile(scape: scape, date: change, reduceMotion: false, pending: pending)
        XCTAssertEqual(simulation.mood.tier, .storm)
        XCTAssertGreaterThan(calmTravel, 0)
        XCTAssertEqual(simulation.cloudTravel(at: change), calmTravel, accuracy: 0.0001)
        XCTAssertGreaterThan(simulation.cloudTravel(at: change.addingTimeInterval(10)) - calmTravel, calmTravel)
    }

    func testNightSkyTwinklesGentlyAndFadesUnderOvercast() throws {
        let samples = [0.0, 0.75, 1.5, 2.25, 3].map { CityWeatherFX.starTwinkle(index: 7, time: $0) }
        let amplitude = try XCTUnwrap(samples.max()) - XCTUnwrap(samples.min())
        XCTAssertGreaterThan(amplitude, 0.02)
        XCTAssertLessThan(amplitude, 0.35)
        XCTAssertLessThan(CityWeatherFX.celestialVisibility(tier: .storm), CityWeatherFX.celestialVisibility(tier: .surge))
        XCTAssertLessThan(CityWeatherFX.celestialVisibility(tier: .surge), CityWeatherFX.celestialVisibility(tier: .active))
    }

    @MainActor
    func testOnlyBloomingCherryBurstsUsePetalPigmentRegardlessOfOrder() throws {
        let candidates = (0..<80).map { Tree(x: CGFloat($0) / 2, y: 23, size: 0.8) }
        let cherry = try XCTUnwrap(candidates.first { CityRenderer.treeSpecies(for: $0).blooming })
        let nonBlooming = try XCTUnwrap(candidates.first {
            let species = CityRenderer.treeSpecies(for: $0)
            return species.speciesKey > 10 && !species.blooming
        })
        let pine = try XCTUnwrap(candidates.first { CityRenderer.treeSpecies(for: $0).speciesKey <= 4 })
        let simulation = CityWorldSimulation()
        let time = Date(timeIntervalSinceReferenceDate: 100)
        for tree in [pine, cherry, nonBlooming, cherry] {
            simulation.triggerLeafBurst(x: tree.x, y: tree.y, z: 1,
                                        bloomingCherry: CityRenderer.treeSpecies(for: tree).blooming,
                                        at: time.addingTimeInterval(Double(simulation.leafBursts.count) * 0.1))
        }
        XCTAssertEqual(simulation.leafBursts.map { CityWeatherFX.leafBurstPigment(bloomingCherry: $0.bloomingCherry) },
                       [CalmCityStyle.leaf, CalmCityStyle.blossom, CalmCityStyle.leaf, CalmCityStyle.blossom])
    }
}
