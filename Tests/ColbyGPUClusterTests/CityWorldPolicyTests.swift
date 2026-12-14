import XCTest
@testable import ColbyGPUCluster

final class CityWorldPolicyTests: XCTestCase {
    func testDaylightAndWeatherMatrix() {
        let scenarios: [(name: String, night: Double, tier: WeatherTier, storm: Bool,
                         lawn: Double, cafe: Double, fire: Double, birds: Bool, headlamps: Bool, pace: Double)] = [
            ("Clear day", 0, .calm, false, 1, 1, 0.55, true, false, 1),
            ("Early dusk", 0.30, .calm, false, 1, 1, 2.0 / 3, true, true, 1),
            ("Late dusk", 0.60, .calm, false, 0.648, 1, 1, false, true, 1),
            ("Midnight", 1, .calm, false, 0, 0.25, 1, false, true, 1),
            ("Day rain", 0, .surge, false, 0, 0, 0.22, false, true, 1.35),
            ("Day storm flag", 0, .calm, true, 0, 0, 0.22, false, true, 1.6),
            ("Night storm", 1, .storm, true, 0, 0, 0.22, false, true, 1.6),
        ]
        for scenario in scenarios {
            let p = CityWorldPolicy(night: scenario.night, weatherTier: scenario.tier, storm: scenario.storm, wind: 0.3)
            let wet = scenario.pace > 1
            XCTAssertEqual(p.night, scenario.night, scenario.name)
            XCTAssertEqual(p.wet, wet, scenario.name)
            XCTAssertEqual(p.lawnLeisureOpacity, scenario.lawn, accuracy: 1e-9, scenario.name)
            XCTAssertEqual(p.cafePatronOpacity, scenario.cafe, accuracy: 1e-9, scenario.name)
            XCTAssertEqual(p.campfireIntensity, scenario.fire, accuracy: 1e-9, scenario.name)
            XCTAssertEqual(p.campersOutside, !wet, scenario.name)
            XCTAssertEqual(p.balloonsFlying, !wet, scenario.name)
            XCTAssertEqual(p.kitesFlying, scenario.lawn > 0, scenario.name)
            XCTAssertEqual(p.birdsActive, scenario.birds, scenario.name)
            XCTAssertEqual(p.rowboatActive, !wet, scenario.name)
            XCTAssertEqual(p.vehicleHeadlightsOn, scenario.headlamps, scenario.name)
            XCTAssertEqual(p.pedestrianUmbrellas, wet, scenario.name)
            XCTAssertEqual(p.pedestrianHurryFactor, scenario.pace, accuracy: 1e-9, scenario.name)
            XCTAssertEqual(p.permitsScaffoldWork(brownout: false), !scenario.storm, scenario.name)
            XCTAssertFalse(p.permitsScaffoldWork(brownout: true), scenario.name)
            XCTAssertEqual(p.scaffoldWorkLampsOn, scenario.night >= 0.25 || scenario.storm, scenario.name)
        }
    }

    func testStormTierSuspendsWorkEvenWithoutAFlashFlag() {
        let storm = CityWorldPolicy(night: 0, weatherTier: .storm, storm: false, wind: 0.6)
        XCTAssertFalse(storm.kitesFlying, "Storm weather grounds kites even between flashes.")
        XCTAssertFalse(storm.permitsScaffoldWork(brownout: false))
        XCTAssertTrue(storm.scaffoldWorkLampsOn)
    }

    func testHighWindGroundsBalloonsWithoutMakingTheCityWet() {
        func policy(at wind: Double) -> CityWorldPolicy {
            CityWorldPolicy(night: 0, weatherTier: .active, storm: false, wind: wind)
        }
        XCTAssertTrue(policy(at: 0.85).balloonsFlying)
        XCTAssertTrue(policy(at: 0.85).kitesFlying)
        let gust = policy(at: 0.86)
        XCTAssertFalse(gust.balloonsFlying)
        XCTAssertFalse(gust.kitesFlying)
        XCTAssertTrue(gust.birdsActive)
        XCTAssertTrue(gust.rowboatActive)
        XCTAssertEqual(gust.lawnLeisureOpacity, 1)
    }

    func testLawnLeisureFadeIsStrictlyMonotonicBetweenDuskEndpoints() {
        let fade = (52...72).map { night in
            CityWorldPolicy(night: Double(night) / 100, weatherTier: .calm, storm: false, wind: 0).lawnLeisureOpacity
        }
        XCTAssertEqual(fade[0], 1)
        XCTAssertEqual(fade[20], 0)
        XCTAssertEqual(fade[10], 0.5, accuracy: 1e-9)
        for (earlier, later) in zip(fade, fade.dropFirst()) {
            XCTAssertGreaterThan(earlier, later)
        }
    }

    func testRoadHeadlightsStartAtQuarterNightWhileHazardsRemainIndependent() {
        let car = CityVehicle(id: "queued", x: 0, y: 0, kind: .queued(RGB(r: 180, g: 85, b: 42)))
        func beams(night: Double, tier: WeatherTier) -> [Int?] {
            let policy = CityWorldPolicy(night: night, weatherTier: tier, storm: false, wind: 0)
            var beams: [Int?] = []
            CityVoxelVehicles.forEachLight(for: car, headlightsOn: policy.vehicleHeadlightsOn, hazardOn: true) {
                _, _, _, _, beam in beams.append(beam)
            }
            return beams
        }
        XCTAssertEqual(beams(night: 0.249, tier: .calm), [nil, nil])
        XCTAssertEqual(beams(night: 0.25, tier: .calm), [0, nil, nil, nil])
        XCTAssertEqual(beams(night: 0, tier: .surge), [0, nil, nil, nil])
    }
}
