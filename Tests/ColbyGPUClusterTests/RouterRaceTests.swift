import Foundation
import XCTest
@testable import ColbyGPUCluster

final class RouterRaceTests: XCTestCase {
    // MARK: Time rule

    func testTheRuleTakesTheShortestHorizonThatLeavesTheLastFinishRoomForItsLabel() {
        XCTAssertEqual(RouterTimeRule(covering: 0).horizon, 1_800)
        XCTAssertEqual(RouterTimeRule(covering: 1_300).horizon, 1_800)
        XCTAssertEqual(RouterTimeRule(covering: 1_400).horizon, 2_700, "A finish too near the edge moves to the next rule.")
        XCTAssertEqual(RouterTimeRule(covering: 75_482).horizon, 108_000)
        XCTAssertEqual(RouterTimeRule(covering: 100_800).horizon, 172_800)
        // Past the last ruled horizon the axis grows by whole days.
        XCTAssertEqual(RouterTimeRule(covering: 1_000_000).horizon, 16 * 86_400)
        for seconds in [60.0, 1_400, 9_999, 75_482, 2_000_000] {
            XCTAssertLessThanOrEqual(RouterTimeRule(covering: seconds).position(seconds), 0.861)
        }
    }

    func testPositionsFollowTheSquareRootOfTimeAndStayOnThePlate() {
        let rule = RouterTimeRule(covering: 10_000)
        XCTAssertEqual(rule.horizon, 14_400)
        XCTAssertEqual(rule.position(0), 0)
        XCTAssertEqual(rule.position(3_600), 0.5, accuracy: 1e-9, "An hour of four sits halfway: short jobs keep their width.")
        XCTAssertEqual(rule.position(14_400), 1)
        XCTAssertEqual(rule.position(-50), 0)
        XCTAssertEqual(rule.position(99_999), 1)
    }

    func testTicksNameTheMajorsAndRuleTheMinorsBetweenThem() {
        let rule = RouterTimeRule(covering: 30_000)
        XCTAssertEqual(rule.horizon, 43_200)
        XCTAssertEqual(rule.ticks.compactMap(\.label), ["NOW", "+10m", "+30m", "+1h", "+2h", "+4h", "+8h"])
        XCTAssertEqual(rule.ticks.map(\.seconds), rule.ticks.map(\.seconds).sorted())
        XCTAssertEqual(Set(rule.ticks.map(\.seconds)).count, rule.ticks.count, "No graduation is ruled twice.")
        XCTAssertEqual(rule.ticks.last?.seconds, 43_200)
        // Ten-minute graduations in the first hour, half hours to four, whole hours after.
        let minors = rule.ticks.filter { $0.label == nil }.map(\.seconds)
        XCTAssertEqual(minors.prefix(5), [1_200, 2_400, 3_000, 5_400, 9_000])
        XCTAssertTrue(minors.contains(18_000))
        XCTAssertFalse(minors.contains(16_200))

        let longRule = RouterTimeRule(covering: 2_880 * 60)
        let labels = longRule.ticks.compactMap(\.label)
        XCTAssertTrue(labels.contains("+2d"))
        XCTAssertTrue(labels.contains("+36h"))
    }

    // MARK: Lanes

    func testAFastTierThatQueuesStillFinishesAheadOfASlowTierThatStartsNow() throws {
        let race = try RouterFixture.race.race()

        XCTAssertEqual(race.lanes.map(\.name), ["H200", "L4", "RTX", "A100", "L40S"])
        XCTAssertEqual(race.lanes.map(\.rank), [1, 2, 3, 4, 5])
        XCTAssertEqual(race.lanes.map { $0.speed.map(RouterText.speed) }, ["2×", "0.3×", "1.5×", "1×", "0.8×"])
        XCTAssertEqual(race.rule.horizon, 108_000)

        let pick = try XCTUnwrap(race.winner)
        XCTAssertEqual(pick.start, 26_382)
        XCTAssertEqual(pick.finish, 31_782)
        XCTAssertFalse(pick.startsNow)
        // The start may slip 55% either way, but the whisker is not drawn past the lane's own finish.
        let whisker = try XCTUnwrap(pick.whisker)
        XCTAssertEqual(whisker.lowerBound, 26_382 * 0.45, accuracy: 1e-6)
        XCTAssertEqual(whisker.upperBound, 31_782)
        XCTAssertTrue(pick.whiskerIsOpen)

        var steady = RouterCandidate(gpuProfile: "a100")
        steady.waitSeconds = 1_000
        steady.computeSeconds = 5_000
        steady.uncertainty = 0.5
        let whole = RouterRace(estimate: RouterEstimate(candidates: [steady]), query: RouterQuery()).lanes[0]
        XCTAssertEqual(whole.whisker, 500...1_500, "A spread that ends inside the run is drawn whole.")
        XCTAssertFalse(whole.whiskerIsOpen)

        let open = race.lanes[1]
        XCTAssertTrue(open.startsNow)
        XCTAssertNil(open.whisker, "A start that is not waited for has no spread to draw.")
        XCTAssertGreaterThan(open.finish, pick.finish)

        // Penalties push the ranked position past the finish without moving the finish.
        XCTAssertEqual(race.lanes[2].finish, 35_927)
        XCTAssertEqual(race.lanes[2].scoredEnd, 42_227)

        XCTAssertEqual(race.verdict, "Done 1h 10m before L4, but L4 starts first and keeps the lease.")
    }

    func testTheHedgeRacesTheLeadingLanesAndFiresWhenTheFirstOfThemStarts() throws {
        let race = try RouterFixture.race.race()
        XCTAssertEqual(race.raceK, 2)
        XCTAssertEqual(race.lanes.map(\.isRacer), [true, true, false, false, false])
        XCTAssertEqual(race.gunSeconds, 0, "L4 starts first, so it keeps the lease and H200 is cancelled.")
        XCTAssertEqual(race.starter?.name, "L4")

        // H200 is on the shortlist of three but held by quota: it cannot start, so it is not in the race.
        let congested = try RouterFixture.congested.race()
        XCTAssertEqual(congested.raceK, 2)
        XCTAssertEqual(congested.lanes.map(\.isRacer), [true, true, false])
        XCTAssertEqual(congested.gunSeconds, 43_200)
        XCTAssertEqual(congested.starter?.rank, 1)

        let single = try RouterFixture.shortBurst.race()
        XCTAssertEqual(single.raceK, 1)
        XCTAssertEqual(single.lanes.map(\.isRacer), [true, false, false, false, false])
        XCTAssertNil(single.gunSeconds, "One submission is not a race.")

        // A hedge wider than the field races the whole field, and never fewer than one lane.
        let narrow = RouterRace(
            estimate: RouterEstimate(candidates: [RouterCandidate(gpuProfile: "a100")], recommendedHedgeK: 4),
            query: RouterQuery()
        )
        XCTAssertEqual(narrow.raceK, 1)
        XCTAssertEqual(RouterRace(estimate: RouterEstimate(recommendedHedgeK: 0), query: RouterQuery()).raceK, 1)

        var held = RouterCandidate(gpuProfile: "h200")
        held.quotaThrottled = true
        var alsoHeld = RouterCandidate(gpuProfile: "a100")
        alsoHeld.quotaThrottled = true
        let heldPick = RouterRace(
            estimate: RouterEstimate(
                candidates: [held, RouterCandidate(gpuProfile: "l4"), RouterCandidate(gpuProfile: "l40s")], recommendedHedgeK: 3
            ),
            query: RouterQuery()
        )
        XCTAssertEqual(heldPick.lanes.map(\.isRacer), [false, true, true], "A held pick stands outside its own race.")
        XCTAssertEqual(heldPick.raceK, 2)
        let allHeld = RouterRace(estimate: RouterEstimate(candidates: [held, alsoHeld], recommendedHedgeK: 2), query: RouterQuery())
        XCTAssertEqual(allHeld.lanes.map(\.isRacer), [true, false], "With the whole shortlist held, the pick is submitted alone.")
        XCTAssertNil(allHeld.gunSeconds)
        let lone = RouterRace(estimate: RouterEstimate(candidates: [held], recommendedHedgeK: 1), query: RouterQuery())
        XCTAssertEqual(lone.lanes.map(\.isRacer), [true], "An unhedged pick is the submission, held or not.")
    }

    func testAShortJobIsNotWorthQueueingFor() throws {
        let race = try RouterFixture.shortBurst.race()
        XCTAssertEqual(race.winner?.name, "L4")
        XCTAssertEqual(race.winner?.startsNow, true)
        XCTAssertEqual(race.verdict, "Starts now. H200 runs 2× but finishes 6h 51m later.")
    }

    func testGapsKeepOnePerNodeAndPreferTheOneThatHoldsTheWholeJob() throws {
        let race = try RouterFixture.backfill.race()
        let pick = try XCTUnwrap(race.winner)
        // n10 is listed as a whole-job window and again as a slice.
        XCTAssertEqual(pick.gaps, [RouterRace.Gap(node: "n10", seconds: 5_400, sliceOnly: false)])
        XCTAssertEqual(race.lanes[1].gaps, [RouterRace.Gap(node: "n16", seconds: 1_800, sliceOnly: true)])
        XCTAssertEqual(race.lanes[2].gaps, [])
        XCTAssertEqual(race.verdict, "Starts now in a 1h 30m idle gap on n10, before a queued peer starts.")

        var candidate = RouterCandidate(gpuProfile: "a100")
        candidate.waitSeconds = 7_200
        candidate.computeSeconds = 3_600
        candidate.backfillWindows = [RouterBackfillWindow(node: "n1", windowSeconds: 0), RouterBackfillWindow(node: nil)]
        candidate.partialBackfillWindows = [
            RouterBackfillWindow(node: "n2", windowSeconds: 1_200, fitsFull: false, sliceOnly: true),
            RouterBackfillWindow(node: "n2", windowSeconds: 2_400, fitsFull: false, sliceOnly: true),
            RouterBackfillWindow(node: "n3", windowSeconds: 1_500, fitsFull: false, sliceOnly: true),
        ]
        let sliced = RouterRace(estimate: RouterEstimate(candidates: [candidate]), query: RouterQuery(durationMinutes: 60))
        XCTAssertEqual(sliced.lanes[0].gaps, [
            RouterRace.Gap(node: "n2", seconds: 2_400, sliceOnly: true),
            RouterRace.Gap(node: "n3", seconds: 1_500, sliceOnly: true),
        ], "Empty windows are dropped, the longer slice of a node wins, longest first.")
        XCTAssertEqual(sliced.verdict, "Waits 2h, runs 1h at 1×; a 40m slice is open on n2 now.")
    }

    func testACongestedFieldNamesTheRunnerUp() throws {
        let race = try RouterFixture.congested.race()
        XCTAssertEqual(race.lanes.map(\.name), ["RTX", "A100", "H200"])
        XCTAssertEqual(race.lanes[2].candidate.status, .quota)
        XCTAssertEqual(race.rule.horizon, 172_800)
        XCTAssertEqual(race.verdict, "Waits 12h, runs 5h 20m at 1.5×: 7h 40m ahead of A100.")
    }

    func testAnEmptyRankingHasNoRaceToDraw() throws {
        let race = try RouterFixture.empty.race()
        XCTAssertNil(race.winner)
        XCTAssertEqual(race.verdict, "")
        XCTAssertEqual(race.raceK, 1)
        XCTAssertNil(CityRoute(race: race, query: RouterFixture.empty.query))
    }

    // MARK: Diorama route

    func testTheCityRouteStakesTheTopThreeProfilesAndTheGapNodes() throws {
        let fixture = RouterFixture.race
        let route = try XCTUnwrap(CityRoute(race: try fixture.race(), query: fixture.query))
        XCTAssertEqual(route.question, "24G · 3h")
        XCTAssertEqual(route.pick, "H200")
        XCTAssertEqual(route.finish, "8h 50m")
        XCTAssertEqual(route.stop(profile: "h200"), CityRoute.Stop(rank: 1, isRacer: true, name: "H200"))
        XCTAssertEqual(
            route.stop(profile: "L4"), CityRoute.Stop(rank: 2, isRacer: true, name: "L4"), "Profiles match whatever their case."
        )
        XCTAssertEqual(route.stop(profile: "rtxpro6000"), CityRoute.Stop(rank: 3, isRacer: false, name: "RTX"))
        XCTAssertNil(route.stop(profile: "a100"), "The fourth lane stays off the map.")
        XCTAssertNil(route.stop(profile: nil))
        XCTAssertEqual(route.gapNodes, [])

        let backfill = RouterFixture.backfill
        let gapped = try XCTUnwrap(CityRoute(race: try backfill.race(), query: backfill.query))
        XCTAssertEqual(gapped.gapNodes, ["n10"], "Only the pick's own gaps are marked.")
        XCTAssertEqual(gapped.question, "40G · 1h")
    }
}
