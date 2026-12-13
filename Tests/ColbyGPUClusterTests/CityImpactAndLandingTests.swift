import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityImpactAndLandingTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 720_090)
    private let landing = CityFantasySites.Landing(center: CGPoint(x: -6, y: 4), target: CGPoint(x: -2, y: 4),
                                                   kind: .queue, inspect: CGPoint(x: -3, y: 4))
    private let crater = CGPoint(x: 3, y: 9)

    private func frame(_ seconds: TimeInterval, signals: CityMythicSignals) -> CityFantasyFrame {
        let layout = CityFantasyLayout(sites: .init(crater: crater, landing: landing), zombieRoutes: [], studySpots: [],
                                       dragonPath: [], wardCenter: .zero, wardRadius: 0, hauntedPlotIDs: [],
                                       abyss: nil, abyssMonoliths: [], kingSites: [:], civicKeepOut: nil)
        let date = start.addingTimeInterval(seconds)
        let policy = CityWorldPolicy(night: 1, weatherTier: .calm, storm: false, wind: 0, dayFraction: 0)
        let sky = CityWorldDirector.Sky(policy: policy, signals: signals, date: date, showcase: nil, reduceMotion: false)
        return CityWorldDirector.vignettes(
            layout: layout, date: date, sky: sky, showcase: nil, reduceMotion: false,
            patrol: .init(x: 4, y: 12, altitude: 16, beam: 0),
            kaiju: .init(x: 0, y: 0, heading: -1, bob: 0)
        )
    }

    func testMeteorCrossesTheSkyDiagonallyToTheCrater() {
        let entry = CityWorldDirector.meteorPosition(site: crater, fall: 0)
        let impact = CityWorldDirector.meteorPosition(site: crater, fall: 1)
        let start = IsoProjection.project(entry.x, entry.y, entry.z)
        let end = IsoProjection.project(impact.x, impact.y, impact.z)
        XCTAssertEqual(end, IsoProjection.project(crater.x, crater.y, 0))
        XCTAssertGreaterThan(end.y, start.y)
        XCTAssertGreaterThan(end.x - start.x, (end.y - start.y) / 2)
    }

    func testMeteorSmokeOutlastsTheFallAndSteamOutlastsTheSmoke() throws {
        var signals = CityMythicSignals()
        signals.started = .init(jobID: "7", user: "op", gpus: 2, own: false, plotIDs: [], at: start)
        XCTAssertNil(frame(-1, signals: signals).meteor)
        let fall = try XCTUnwrap(frame(1, signals: signals).meteor)
        XCTAssertNotNil(fall.fall)
        XCTAssertGreaterThan(fall.reentrySmoke, 0)
        XCTAssertEqual(fall.crater, 0)
        XCTAssertEqual(fall.steam, 0)

        let impact = try XCTUnwrap(frame(3.5, signals: signals).meteor)
        XCTAssertNil(impact.fall)
        XCTAssertNotNil(impact.impact)
        XCTAssertGreaterThan(impact.reentrySmoke, 0)
        XCTAssertGreaterThan(impact.steam, 0)
        XCTAssertEqual(impact.crater, 1)

        let aftermath = try XCTUnwrap(frame(8, signals: signals).meteor)
        XCTAssertNil(aftermath.impact)
        XCTAssertGreaterThan(aftermath.reentrySmoke, 0)
        XCTAssertLessThan(aftermath.reentrySmoke, impact.reentrySmoke)

        let simmering = try XCTUnwrap(frame(25, signals: signals).meteor)
        XCTAssertEqual(simmering.reentrySmoke, 0)
        XCTAssertGreaterThan(simmering.steam, 0)
        let cooling = try XCTUnwrap(frame(170, signals: signals).meteor)
        XCTAssertEqual(cooling.steam, 0)
        XCTAssertGreaterThan(cooling.crater, 0)
        XCTAssertLessThan(cooling.crater, simmering.crater)
        XCTAssertNil(frame(CityWorldDirector.meteorLife, signals: signals).meteor)
    }

    func testScoutsInvestigateTheActualCraterAfterLaunchInspection() throws {
        var signals = CityMythicSignals()
        signals.started = .init(jobID: "7", user: "op", gpus: 2, own: false, plotIDs: [], at: start)
        // The lead scout signals first. Its partner joins after 18 seconds
        // on site, following the initial aerial inspection.
        let landed = CityWorldDirector.UFOInvestigation.duration
        let first = try XCTUnwrap(frame(landed + 17, signals: signals).alien)
        XCTAssertEqual(first.scouts.map(\.emote), [.question, nil])
        let visit = try XCTUnwrap(frame(landed + 19, signals: signals).alien)
        XCTAssertEqual(visit.landing.kind, .crater)
        XCTAssertEqual(visit.landing.target, crater)
        XCTAssertEqual(visit.ufo.worldCenter, visit.landing.center)
        XCTAssertEqual(visit.scouts.map(\.emote), [.question, .question])
    }

    func testPressedGrassStaysAtLandingAfterTheSaucerAndScoutsLeave() throws {
        var signals = CityMythicSignals()
        signals.queuedAt = start
        XCTAssertNil(frame(3, signals: signals).cropCircle, "The approach does not press the field")
        let hover = frame(18, signals: signals)
        let mark = try XCTUnwrap(hover.cropCircle)
        XCTAssertEqual(mark.center, try XCTUnwrap(hover.alien?.ufo.worldCenter))
        XCTAssertEqual(mark.center, landing.center)

        let departed = frame(41, signals: signals)
        XCTAssertNil(departed.alien)
        XCTAssertTrue(departed.startle.isEmpty)
        XCTAssertNil(departed.reasonText(for: .alien))
        XCTAssertEqual(departed.cropCircle, mark)
        XCTAssertFalse(departed.isQuiet)

        let recovering = try XCTUnwrap(frame(49, signals: signals).cropCircle)
        XCTAssertEqual(recovering.center, mark.center)
        XCTAssertGreaterThan(recovering.opacity, 0)
        XCTAssertLessThan(recovering.opacity, mark.opacity)
        let meadow = frame(60, signals: signals)
        XCTAssertNil(meadow.cropCircle)
        XCTAssertTrue(meadow.isQuiet)
    }

    func testBlastScarIsDarkFlatTurfAndEjectaRisesBeyondTheRim() {
        let scorch = CityVoxelFantasy.scorch().rasterize()
        let centerIndex = Int(scorch.anchor.y) * scorch.width + Int(scorch.anchor.x)
        XCTAssertEqual(scorch.pixels[centerIndex].alpha, 0, "The scar leaves room for the bowl")
        let turf = scorch.pixels.filter { $0.alpha > 0 }
        XCTAssertFalse(turf.isEmpty)
        XCTAssertTrue(turf.allSatisfy {
            $0.z <= 1.01 && $0.material == .foliage && $0.emission == 0 && (($0.color >> 8) & 255) < 96
        })

        let bowl = CityVoxelFantasy.crater(heat: 0).rasterize()
        var quadrants = 0
        for (i, pixel) in bowl.pixels.enumerated() where pixel.alpha > 0 && pixel.material == .stone && pixel.z >= 4 {
            // Invert the angle-zero raster projection, including rock height.
            let difference = CGFloat(i % bowl.width) + 0.5 - bowl.anchor.x
            let yOnGround = CGFloat(i / bowl.width) + 0.5 - bowl.anchor.y
                + CGFloat(pixel.z) * IsoProjection.fz / IsoProjection.s
            let sum = yOnGround * IsoProjection.s / IsoProjection.fy
            let x = (sum + difference) / 2, y = (sum - difference) / 2
            guard x * x + y * y > 58 * 58 else { continue }
            quadrants |= 1 << ((x < 0 ? 1 : 0) + (y < 0 ? 2 : 0))
        }
        XCTAssertEqual(quadrants, 0b1111, "Raised debris reaches outside the bowl on all sides")
    }
}
