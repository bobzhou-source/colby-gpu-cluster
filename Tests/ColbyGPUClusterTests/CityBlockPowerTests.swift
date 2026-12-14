import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityBlockPowerTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 700_000_000)

    func testCoolingUsesInclusiveDeviceThresholdsNotSchedulerLoad() {
        XCTAssertFalse(CityBlockPower.cooling(temperature: nil, utilization: nil))
        XCTAssertFalse(CityBlockPower.cooling(temperature: 71.9, utilization: 84.9))
        XCTAssertTrue(CityBlockPower.cooling(temperature: 72, utilization: nil))
        XCTAssertTrue(CityBlockPower.cooling(temperature: nil, utilization: 85))
        let roof = CityRenderer.coolingStack().rasterize(stride: 3)
        let hot = roof.pixels.filter { $0.emission > 200 }
        XCTAssertGreaterThan(hot.count, 4, "Orange louvers survive overview sampling")
        XCTAssertTrue(hot.allSatisfy { $0.color >> 16 > ($0.color & 255) })
    }

    func testMultiPlotServiceBeaconsNeverCauseAnOutage() throws {
        let snapshot = CityRenderHarness.colbySnapshot(date: now)
        let job = try XCTUnwrap(snapshot.nodes.first?.jobs.first)
        let event = StampedWorldEvent(event: .jobFailedOrCancelled(job: job, plotIDs: ["a", "b"], state: "FAILED"), date: now)
        func frame(_ seconds: Double, still: Bool = false) -> CityBlockPower {
            CityBlockPower(plots: [], ruinTiers: [:], events: [event], date: now.addingTimeInterval(seconds),
                           notice: nil, reduceMotion: still)
        }
        XCTAssertNil(frame(-1).failure("a"))
        XCTAssertNil(frame(0).failure("c"))
        XCTAssertTrue(try XCTUnwrap(frame(0.1).failure("a")).arc)
        XCTAssertFalse(try XCTUnwrap(frame(0.1, still: true).failure("a")).arc)
        XCTAssertFalse(frame(0.38).brownout("a"))
        XCTAssertFalse(frame(0.5).brownout("a"))
        XCTAssertFalse(frame(1).brownout("b"))
        XCTAssertFalse(frame(1, still: true).brownout("a"))
        let late = try XCTUnwrap(frame(15).failure("b"))
        XCTAssertFalse(late.arc)
        XCTAssertEqual(late.strength, 0.5, accuracy: 0.001)
        let still = CityVoxelRuins.serviceBeacon(arc: false).rasterize(stride: 3)
        let spark = CityVoxelRuins.serviceBeacon(arc: true).rasterize(stride: 3)
        XCTAssertTrue(still.pixels.contains { $0.emission > 0 })
        XCTAssertGreaterThan(spark.height, still.height)
        XCTAssertTrue(spark.pixels.contains { $0.emission == 255 })
        XCTAssertNil(frame(18).failure("b"))
    }

    func testLampCircuitDistinguishesPermanentDamageFromLocalInterference() throws {
        let snapshot = try CityRenderHarness.drainedSnapshot(CityRenderHarness.colbySnapshot(date: now), node: "n8")
        let plots = CityScape.build(snapshot: snapshot).plots
        let ruin = try XCTUnwrap(plots.first { $0.node.name == "n8" })
        let curb = CGPoint(x: ruin.x - 1, y: ruin.y + 1)
        let landing = CGPoint(x: ruin.x + 60, y: ruin.y)
        let notice = CityUFOGroundNotice(ufo: .init(x: landing.x, y: landing.y, altitude: 10, beam: 1))
        var states = Set<Bool>()
        for i in 0..<16 {
            let grid = CityBlockPower(plots: plots, ruinTiers: [ruin.id: .abandoned], events: [],
                                      date: now.addingTimeInterval(Double(i) * 0.21),
                                      notice: notice, reduceMotion: false)
            XCTAssertTrue(grid.lampOut(curb))
            XCTAssertFalse(grid.lampOut(CGPoint(x: landing.x + 20, y: landing.y)))
            states.insert(grid.lampOut(landing))
        }
        XCTAssertEqual(states, [false, true])
        let collapse = CityBlockPower(plots: plots, ruinTiers: [ruin.id: .collapsed], events: [],
                                      date: now, notice: nil, reduceMotion: false)
        XCTAssertTrue(collapse.lampFallen(curb))
        XCTAssertFalse(collapse.lampFallen(landing))
    }

    func testCassildasNightSkyFollowsFaultEvenUnderStormClouds() {
        var signals = CityMythicSignals(tier: .storm)
        XCTAssertEqual(CitySkyOmens(signals: signals, showcase: nil).blackStarVisibility(night: 1), 0)
        signals.faults = [.init(kind: .down, plotID: "n8", label: "n8 down")]
        signals.ruinTiers["n8"] = .collapsed
        let sky = CitySkyOmens(signals: signals, showcase: nil)
        XCTAssertEqual(sky.abyss, .risen)
        XCTAssertTrue(sky.doomsday)
        XCTAssertEqual(sky.blackStarVisibility(night: 0), 1)
        signals.tier = .calm
        XCTAssertEqual(CitySkyOmens(signals: signals, showcase: nil).blackStarVisibility(night: 0), 0)
        XCTAssertEqual(sky.blackStarVisibility(night: 1), 1)
        XCTAssertEqual(CitySkyOmens.moons.count, 2)
        for star in CitySkyOmens.blackStars {
            XCTAssertTrue(star.y < 0.25 && (star.x < 0.35 || star.x > 0.65), "Keep the sky clear of the far ridge")
            XCTAssertFalse(CitySkyOmens.moons.contains { hypot($0.x - star.x, $0.y - star.y) < 0.04 })
        }
        XCTAssertFalse(CitySkyOmens(signals: signals, showcase: .dragon).carcosa)
    }
}
