import Foundation
@testable import ColbyGPUCluster
import XCTest
import Observation
import os

/// Router rankings in the hub's own wire shape, one per situation the race
/// plate has to explain. Shared by the model tests and the art-direction gallery.
struct RouterFixture: Sendable {
    let name: String
    let query: RouterQuery
    let json: String

    func state() throws -> RouterState {
        try JSONDecoder().decode(RouterState.self, from: Data(json.utf8))
    }

    func race() throws -> RouterRace {
        RouterRace(estimate: try state().estimate, query: query)
    }

    static let all = [race, shortBurst, backfill, congested, empty]

    /// A three-hour job: the fast tier queues for hours and still finishes
    /// ahead of the slow tier that could start at once. Hedged across the top two.
    static let race = RouterFixture(
        name: "race", query: RouterQuery(minVRAMGB: 24, durationMinutes: 180),
        json: """
        {"ok":true,"observed_at":"2026-12-06T23:52:42Z",
         "state":{"calibration":{"n":14,"mae_s":1260,"bias_s":-420,"within_5m_rate":0.36,"within_2x_rate":0.79},
                  "profiles":{"h200":{"n_obs":2210},"l4":{"n_obs":940},"rtxpro6000":{"n_obs":6240},"a100":{"n_obs":1561},"l40s":{"n_obs":3120}}},
         "estimate":{"ok":true,"role":"train","gpus":1,"recommended_hedge_k":2,"candidates":[
           {"gpu_profile":"h200","score":31782,"wait_s":26382,"live_wait_s":26382,"hist_wait_s":9120,"compute_s":5400,
            "uncertainty":0.55,"recommended_hedge_k":2,"free_gpus":0,"largest_free_node_gpus":0,"max_node_gpus":4,
            "own_pending":0,"other_pending":3,"n_obs":2210,"prior_weight":0.2},
           {"gpu_profile":"l4","score":36000,"wait_s":0,"live_wait_s":0,"hist_wait_s":95,"compute_s":36000,
            "uncertainty":0.1,"free_gpus":2,"largest_free_node_gpus":1,"max_node_gpus":1,"free_now":true,"immediate":true,
            "own_pending":0,"other_pending":0,"n_obs":940,"prior_weight":0.35},
           {"gpu_profile":"rtxpro6000","score":42227,"wait_s":28727,"live_wait_s":28727,"hist_wait_s":2054,"compute_s":7200,
            "peer_impact_penalty_s":6300,"uncertainty":0.79,"free_gpus":0,"largest_free_node_gpus":0,"max_node_gpus":4,
            "own_pending":0,"other_pending":2,"n_obs":6240,"prior_weight":0.1},
           {"gpu_profile":"a100","score":50050,"wait_s":32050,"live_wait_s":32050,"hist_wait_s":4410,"compute_s":10800,
            "peer_impact_penalty_s":7200,"uncertainty":0.6,"free_gpus":0,"max_node_gpus":2,"own_pending":1,"other_pending":2,
            "n_obs":1561,"prior_weight":0.25},
           {"gpu_profile":"l40s","score":75482,"wait_s":54782,"live_wait_s":54782,"hist_wait_s":7300,"compute_s":13500,
            "peer_impact_penalty_s":7200,"uncertainty":0.7,"free_gpus":0,"max_node_gpus":2,"own_pending":0,"other_pending":4,
            "n_obs":3120,"prior_weight":0.15}
         ]}}
        """
    )

    /// A ten-minute eval: nothing fast is worth queueing for.
    static let shortBurst = RouterFixture(
        name: "short", query: RouterQuery(minVRAMGB: 24, durationMinutes: 10, role: .eval),
        json: """
        {"ok":true,"observed_at":"2026-12-06T23:52:42Z",
         "estimate":{"ok":true,"role":"eval","gpus":1,"recommended_hedge_k":1,"candidates":[
           {"gpu_profile":"l4","score":2000,"wait_s":0,"live_wait_s":0,"hist_wait_s":95,"compute_s":2000,"uncertainty":0.1,
            "role_preferred":true,"free_gpus":2,"largest_free_node_gpus":1,"max_node_gpus":1,"free_now":true,"immediate":true,
            "own_pending":0,"other_pending":0,"n_obs":940,"prior_weight":0.35},
           {"gpu_profile":"h200","score":26682,"wait_s":26382,"live_wait_s":26382,"hist_wait_s":9120,"compute_s":300,
            "uncertainty":0.55,"free_gpus":0,"max_node_gpus":4,"other_pending":3,"n_obs":2210,"prior_weight":0.2},
           {"gpu_profile":"rtxpro6000","score":29727,"wait_s":28727,"live_wait_s":28727,"compute_s":400,
            "peer_impact_penalty_s":600,"uncertainty":0.79,"free_gpus":0,"max_node_gpus":4,"other_pending":2,"n_obs":6240},
           {"gpu_profile":"a100","score":32650,"wait_s":32050,"compute_s":600,"uncertainty":0.6,"free_gpus":0,
            "other_pending":2,"n_obs":1561},
           {"gpu_profile":"l40s","score":55532,"wait_s":54782,"compute_s":750,"uncertainty":0.7,"free_gpus":0,
            "other_pending":4,"n_obs":3120}
         ]}}
        """
    )

    /// A checkpointable hour: one tier has an idle gap that holds the whole
    /// job, another only a slice of it before a queued peer starts.
    static let backfill = RouterFixture(
        name: "backfill", query: RouterQuery(minVRAMGB: 40, durationMinutes: 60, checkpointable: true),
        json: """
        {"ok":true,"observed_at":"2026-12-06T23:52:42Z",
         "estimate":{"ok":true,"role":"train","gpus":1,"recommended_hedge_k":1,"candidates":[
           {"gpu_profile":"a100","score":3600,"wait_s":0,"live_wait_s":0,"hist_wait_s":4410,"compute_s":3600,"uncertainty":0.2,
            "free_gpus":1,"largest_free_node_gpus":1,"max_node_gpus":2,"free_now":true,"own_pending":0,"other_pending":1,
            "n_obs":1561,"prior_weight":0.25,
            "backfill_windows":[{"node":"n10","window_s":5400,"time_min_minutes":60,"fits_full":true,"slice_only":false}],
            "partial_backfill_windows":[{"node":"n10","window_s":5400,"time_min_minutes":20,"fits_full":false,"slice_only":true}]},
           {"gpu_profile":"rtxpro6000","score":11400,"wait_s":9000,"live_wait_s":9000,"hist_wait_s":2054,"compute_s":2400,
            "uncertainty":0.4,"free_gpus":1,"max_node_gpus":4,"other_pending":2,"n_obs":6240,"prior_weight":0.1,
            "partial_backfill_windows":[{"node":"n16","window_s":1800,"time_min_minutes":20,"fits_full":false,"slice_only":true}]},
           {"gpu_profile":"h200","score":16200,"wait_s":14400,"live_wait_s":14400,"hist_wait_s":9120,"compute_s":1800,
            "uncertainty":0.55,"free_gpus":0,"max_node_gpus":4,"other_pending":3,"n_obs":2210,"prior_weight":0.2},
           {"gpu_profile":"l40s","score":24500,"wait_s":20000,"live_wait_s":20000,"compute_s":4500,"uncertainty":0.7,
            "free_gpus":0,"max_node_gpus":2,"other_pending":4,"n_obs":3120}
         ]}}
        """
    )

    /// Two big GPUs for eight hours on a full cluster: every tier queues,
    /// the fastest is held by a quota, and the pick carries placement penalties.
    static let congested = RouterFixture(
        name: "congested", query: RouterQuery(minVRAMGB: 80, durationMinutes: 480, gpus: 2, hostMemoryGB: 64),
        json: """
        {"ok":true,"observed_at":"2026-12-06T23:52:42Z",
         "estimate":{"ok":true,"role":"train","gpus":2,"recommended_hedge_k":3,"candidates":[
           {"gpu_profile":"rtxpro6000","score":73200,"wait_s":43200,"live_wait_s":43200,"hist_wait_s":6100,"compute_s":19200,
            "fragmentation_penalty_s":3600,"peer_impact_penalty_s":7200,"uncertainty":0.7,"recommended_hedge_k":3,
            "free_gpus":1,"largest_free_node_gpus":1,"max_node_gpus":4,"own_pending":1,"other_pending":5,"n_obs":6240,
            "prior_weight":0.1,"soft_yield_recommended":true},
           {"gpu_profile":"a100","score":97200,"wait_s":61200,"live_wait_s":61200,"hist_wait_s":12400,"compute_s":28800,
            "peer_impact_penalty_s":7200,"uncertainty":0.6,"free_gpus":0,"max_node_gpus":2,"other_pending":4,"n_obs":1561,
            "prior_weight":0.25},
           {"gpu_profile":"h200","score":100800,"wait_s":86400,"live_wait_s":86400,"hist_wait_s":9120,"compute_s":14400,
            "uncertainty":0.9,"free_gpus":0,"max_node_gpus":4,"own_pending":2,"other_pending":3,"n_obs":2210,
            "prior_weight":0.2,"quota_throttled":true,"quota_reason":"QOSMaxGRESPerUser","quota_headroom_gpus":0}
         ]}}
        """
    )

    /// More VRAM than any qualified profile carries.
    static let empty = RouterFixture(
        name: "empty", query: RouterQuery(minVRAMGB: 120, durationMinutes: 60, gpus: 4),
        json: """
        {"ok":true,"observed_at":"2026-12-06T23:52:42Z",
         "estimate":{"ok":true,"role":"train","gpus":4,"candidates":[],
           "unqualified_gres":[{"gpu_profile":"t4","gres_kinds":["gpu:t4"],"reason":"unqualified_gpu_capability"}]}}
        """
    )
}

final class RouterModelsTests: XCTestCase {
    // MARK: Query

    func testQueryBuildsTheHubEndpointAndTheAcquireCommand() {
        let auto = RouterQuery()
        XCTAssertEqual(auto.endpoint, "/v1/router/state?min_vram_gb=40&duration_minutes=30&gpus=1&role=train")
        // Smart routing, one GPU, the train role and auto host memory are the CLI's defaults.
        XCTAssertEqual(auto.cliCommand, "ml-experiment lease acquire --min-vram-gb 40 --duration-minutes 30 --conda-env mleh")
        XCTAssertEqual(auto.brief, "40G · 30m")

        let sized = RouterQuery(
            minVRAMGB: 120, durationMinutes: 480, role: .eval, gpus: 4, hostMemoryGB: 10, checkpointable: true
        )
        XCTAssertEqual(
            sized.endpoint,
            "/v1/router/state?min_vram_gb=120&duration_minutes=480&gpus=4&role=eval&host_mem_mib=10240&min_slice_minutes=20"
        )
        XCTAssertEqual(
            sized.cliCommand,
            "ml-experiment lease acquire --min-vram-gb 120 --duration-minutes 480 --conda-env mleh"
                + " --gpus 4 --role eval --mem 10G --checkpointable"
        )
        XCTAssertEqual(sized.brief, "120G · 8h · ×4 · eval")
    }

    func testTheCommandBreaksOnlyBetweenFlagsAndEveryBreakIsAShellContinuation() {
        let short = RouterQuery()
        XCTAssertEqual(
            short.cliLines(width: 54),
            "ml-experiment lease acquire --min-vram-gb 40 \\\n  --duration-minutes 30 --conda-env mleh"
        )
        XCTAssertEqual(short.cliLines(width: 200), short.cliCommand)

        let long = RouterQuery(
            minVRAMGB: 120, durationMinutes: 480, role: .eval, gpus: 4, hostMemoryGB: 64, checkpointable: true
        )
        let lines = long.cliLines(width: 54).components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines.allSatisfy { $0.count <= 54 })
        // Pasted into a shell, the continuations fold back into the copied command.
        let pasted = long.cliLines(width: 54).replacingOccurrences(of: " \\\n  ", with: " ")
        XCTAssertEqual(pasted, long.cliCommand)
    }

    func testQueryNeverSendsSelectorsTheHubRejects() {
        let query = RouterQuery(minVRAMGB: 0, durationMinutes: -5, role: .train, gpus: 0, hostMemoryGB: 0)
        XCTAssertEqual(query, RouterQuery(minVRAMGB: 1, durationMinutes: 1, role: .train, gpus: 1, hostMemoryGB: nil))
        XCTAssertFalse(query.endpoint.contains("host_mem_mib"))
        XCTAssertFalse(query.cliCommand.contains("--mem"))
    }

    func testEveryOfferedChoiceIsAValidSelector() {
        for vram in RouterQuery.vramOptions { XCTAssertEqual(RouterQuery(minVRAMGB: vram).minVRAMGB, vram) }
        for minutes in RouterQuery.durationOptions {
            XCTAssertEqual(RouterQuery(durationMinutes: minutes).durationMinutes, minutes)
        }
        for gpus in RouterQuery.gpuOptions { XCTAssertEqual(RouterQuery(gpus: gpus).gpus, gpus) }
        XCTAssertEqual(RouterQuery.hostMemoryOptions.map { RouterQuery(hostMemoryGB: $0).hostMemoryGB }, [nil, 10, 32, 64])
    }

    // MARK: Router state

    func testWrappedRouterStateDecodesTheRankingInScoreOrder() throws {
        let state = try decode(RouterState.self, Self.wrappedState)

        XCTAssertEqual(state.observedAt, ISO8601Parsing.date("2026-12-06T23:52:42.293089Z"))
        XCTAssertEqual(state.profileObservations, ["a100": 1561, "rtxpro6000": 6240])
        XCTAssertEqual(state.observations, 7801)
        XCTAssertNil(state.calibration)
        XCTAssertEqual(state.estimate.role, "train")
        XCTAssertEqual(state.estimate.hedgeK, 3)
        XCTAssertEqual(state.estimate.unqualifiedGRES, [
            RouterUnqualifiedGRES(gpuProfile: "t4", gresKinds: ["gpu:t4", "gpu:tesla_t4"], reason: "unqualified_gpu_capability"),
        ])
        XCTAssertEqual(state.estimate.candidates.map(\.recommendedWalltimeSeconds), [1_800, nil, nil])
        // The fixture lists the slower profile first; the plate must still lead with the best score.
        XCTAssertEqual(state.estimate.candidates.map(\.gpuProfile), ["rtxpro6000", "a100", "h200"])
        XCTAssertEqual(state.estimate.candidates.last?.score, 44_287.5)

        let pick = try XCTUnwrap(state.estimate.recommended)
        XCTAssertEqual(pick.waitSeconds, 4_238.5)
        XCTAssertEqual(pick.computeSeconds, 1_200)
        XCTAssertEqual(pick.totalSeconds, 5_438.5)
        XCTAssertEqual(pick.penaltySeconds, 900)
        XCTAssertEqual(pick.score, 6_338.5)
        XCTAssertEqual(pick.liveWaitSeconds, 4_275.5)
        XCTAssertEqual(pick.histWaitSeconds, 2_054.9)
        XCTAssertEqual(pick.uncertainty, 0.8)
        XCTAssertEqual(pick.freeGPUs, 0)
        XCTAssertEqual(pick.ownPending, 0)
        XCTAssertEqual(pick.otherPending, 1)
        XCTAssertEqual(pick.observations, 6240)
        XCTAssertEqual(pick.status, .queued)

        let free = state.estimate.candidates[1]
        XCTAssertEqual(free.status, .freeNow)
        XCTAssertEqual(free.waitSeconds, 0, "An integer wait decodes like a fractional one.")
        XCTAssertEqual(free.backfillWindows, [RouterBackfillWindow(node: "n1", windowSeconds: 1_500, timeMinMinutes: 10)])
        XCTAssertEqual(free.backfillWindows.first?.fitsFull, true, "A window without flags is a whole-job gap.")
        XCTAssertEqual(free.partialBackfillWindows, [])

        let held = state.estimate.candidates[2]
        XCTAssertEqual(held.status, .quota)
        XCTAssertEqual(held.quotaReason, "QOSMaxGRESPerUser")
        XCTAssertEqual(held.quotaHeadroomGPUs, 0)
    }

    func testFlatEstimateFromAnEarlierHubDecodesWithEveryOptionalFieldMissing() throws {
        let state = try decode(RouterState.self, """
        {"ok":true,"role":"eval","gpus":2,"recommended_hedge_k":2,
         "calibration":{"l40s":{"n":3,"mae_s":30},"h200":null},
         "calibration_overall":{"n":5,"mae_s":42.5,"bias_s":-12,"within_5m_rate":1,"within_2x_rate":0.8},
         "candidates":[{"gpu_profile":"l40s"}]}
        """)

        XCTAssertNil(state.observedAt)
        XCTAssertNil(state.observations)
        XCTAssertEqual(state.estimate.gpus, 2)
        XCTAssertEqual(state.estimate.calibration, ["l40s": RouterCalibration(n: 3, maeSeconds: 30)])
        XCTAssertEqual(
            state.calibration,
            RouterCalibration(n: 5, maeSeconds: 42.5, biasSeconds: -12, within5mRate: 1, within2xRate: 0.8)
        )
        let bare = try XCTUnwrap(state.estimate.recommended)
        XCTAssertEqual(bare.gpuProfile, "l40s")
        XCTAssertEqual(bare.totalSeconds, 0)
        XCTAssertEqual(bare.score, 0)
        XCTAssertNil(bare.freeGPUs)
        XCTAssertNil(bare.uncertainty)
        XCTAssertEqual(bare.status, .queued)
    }

    func testUnqualifiedGRESDecodesRecordsBareNamesAndSkipsWhatIsNeither() throws {
        let state = try decode(RouterState.self, """
        {"estimate":{"candidates":[],"unqualified_gres":[
            {"gpu_profile":"t4","gres_kinds":["gpu:t4"],"reason":"unqualified_gpu_capability"},
            "gpu:p100",
            {"gres_kinds":["gpu:k80"]},
            {"gpu_profile":"v100","gres_kinds":"gpu:v100"},
            7
        ]}}
        """)
        XCTAssertEqual(state.estimate.unqualifiedGRES, [
            RouterUnqualifiedGRES(gpuProfile: "t4", gresKinds: ["gpu:t4"], reason: "unqualified_gpu_capability"),
            RouterUnqualifiedGRES(gpuProfile: "gpu:p100"),
            RouterUnqualifiedGRES(gpuProfile: "v100"),
        ])
    }

    func testStateLevelCalibrationBacksAnEstimateWithoutOne() throws {
        let state = try decode(RouterState.self, """
        {"observed_at":"2026-12-06T18:52:42-05:00",
         "state":{"calibration":{"n":0,"mae_s":null,"bias_s":null,"within_5m_rate":null,"within_2x_rate":null},"profiles":{}},
         "estimate":{"ok":true,"candidates":[],"calibration_overall":null}}
        """)
        XCTAssertEqual(state.calibration, RouterCalibration(n: 0))
        XCTAssertEqual(state.observedAt, ISO8601Parsing.date("2026-12-06T23:52:42Z"))
        XCTAssertNil(state.estimate.recommended)
        XCTAssertNil(state.estimate.hedgeK)
        XCTAssertEqual(state.estimate.candidates, [])
    }

    func testOneMalformedCandidateDoesNotCostTheRanking() throws {
        let state = try decode(RouterState.self, """
        {"estimate":{"candidates":[
            {"wait_s":10},
            "rtxpro6000",
            {"gpu_profile":"a100","wait_s":"soon","compute_s":600,"free_gpus":2.0,"immediate":1,"quota_throttled":0},
            {"gpu_profile":"l4","score":120,"wait_s":60,"compute_s":60}
        ]}}
        """)
        XCTAssertEqual(state.estimate.candidates.map(\.gpuProfile), ["l4", "a100"])
        let lenient = state.estimate.candidates[1]
        XCTAssertEqual(lenient.waitSeconds, 0)
        XCTAssertEqual(lenient.score, 600, "Without a reported score the rank is wait + compute + penalties.")
        XCTAssertEqual(lenient.freeGPUs, 2)
        XCTAssertEqual(lenient.status, .immediate)
    }

    func testRouterStateWithoutARankingIsRejected() {
        XCTAssertThrowsError(try decode(RouterState.self, #"{"ok":false,"error":"invalid lease route selector"}"#))
        XCTAssertThrowsError(try decode(RouterState.self, #"{"observed_at":"2026-12-06T23:52:42Z","state":{"profiles":{}}}"#))
    }

    func testStatusPrecedenceIsQuotaThenImmediateThenFreeThenBackfill() {
        var candidate = RouterCandidate(gpuProfile: "a100")
        XCTAssertEqual(candidate.status, .queued)
        candidate.partialBackfillWindows = [RouterBackfillWindow(node: "n1", fitsFull: false, sliceOnly: true)]
        XCTAssertEqual(candidate.status, .backfill, "A slice-only gap is still a way in.")
        candidate.backfillWindows = [RouterBackfillWindow(node: "n1")]
        XCTAssertEqual(candidate.status, .backfill)
        candidate.freeNow = true
        XCTAssertEqual(candidate.status, .freeNow)
        candidate.immediate = true
        XCTAssertEqual(candidate.status, .immediate)
        candidate.quotaThrottled = true
        XCTAssertEqual(candidate.status, .quota)
    }

    func testPartialBackfillWindowsDecodeAsSlicesWhateverTheirFlagsSay() throws {
        let state = try decode(RouterState.self, """
        {"estimate":{"candidates":[{"gpu_profile":"a100","wait_s":900,"compute_s":3600,
          "backfill_windows":[{"node":"n1","window_s":5400,"time_min_minutes":60,"fits_full":true,"slice_only":false},
                              {"node":"n3","window_s":1500,"slice_only":true}],
          "partial_backfill_windows":[{"node":"n10","window_s":1800,"time_min_minutes":20,"fits_full":false,"slice_only":true},
                                      {"node":"n2","window_s":1200},
                                      "n9"]}]}}
        """)
        let candidate = try XCTUnwrap(state.estimate.recommended)
        XCTAssertEqual(candidate.backfillWindows, [
            RouterBackfillWindow(node: "n1", windowSeconds: 5_400, timeMinMinutes: 60),
            RouterBackfillWindow(node: "n3", windowSeconds: 1_500, fitsFull: false, sliceOnly: true),
        ])
        XCTAssertEqual(candidate.partialBackfillWindows, [
            RouterBackfillWindow(node: "n10", windowSeconds: 1_800, timeMinMinutes: 20, fitsFull: false, sliceOnly: true),
            RouterBackfillWindow(node: "n2", windowSeconds: 1_200, fitsFull: false, sliceOnly: true),
        ])
        XCTAssertEqual(candidate.status, .backfill)
    }

    // MARK: Leases and board

    func testLeaseStatusDecodesRegistryRowsAndFoldsStaleOnesIn() throws {
        let status = try decode(HarnessLeaseStatus.self, Self.leaseStatus)

        XCTAssertEqual(status.leases.map(\.id), ["lease-a", "lease-b", "lease-c", "lease-d"])
        let acquiring = status.leases[0]
        XCTAssertEqual(acquiring.profile, "a100")
        XCTAssertEqual(acquiring.node, "n1")
        XCTAssertEqual(acquiring.state, "acquiring")
        XCTAssertEqual(acquiring.jobID, "87418")
        XCTAssertEqual(acquiring.jobLabel, "w43-sft-8h")
        XCTAssertEqual(acquiring.schedulerState, "PENDING")
        XCTAssertNil(acquiring.expiresAt)
        XCTAssertFalse(acquiring.isStale)

        let held = status.leases[1]
        XCTAssertEqual(held.jobID, "87420", "A bare integer job id reads as its digits.")
        XCTAssertEqual(held.expiresAt, ISO8601Parsing.date("2026-12-07T07:50:46Z"))
        XCTAssertTrue(held.isStale, "stale_lease_ids marks a listed lease.")
        XCTAssertTrue(status.leases[2].isStale, "The row's own stale flag is honoured.")
        XCTAssertTrue(status.leases[3].isStale, "A lease listed only under stale_leases still shows.")
        XCTAssertEqual(status.leases[3].profile, "l40s")
    }

    func testLeaseStatusFromAHubWithoutStaleListsStillDecodes() throws {
        let status = try decode(HarnessLeaseStatus.self, #"{"leases":[{"lease_id":"lease-a"},{"profile":"orphan"}]}"#)
        XCTAssertEqual(status.leases, [HarnessLease(id: "lease-a")])
        XCTAssertEqual(try decode(HarnessLeaseStatus.self, "{}").leases, [])
    }

    func testBoardBriefDecodesAgentsTasksAndGPURows() throws {
        let brief = try decode(BoardBrief.self, Self.boardBrief)

        XCTAssertEqual(brief.agents.map(\.id), ["factmask-sft"])
        XCTAssertEqual(brief.agents[0].client, "omp")
        XCTAssertEqual(brief.agents[0].status, "active")
        XCTAssertNil(brief.agents[0].summary, "An empty string is not a summary.")

        XCTAssertEqual(brief.claims.map(\.id), ["task-99b5"])
        XCTAssertEqual(brief.claims[0].title, "FACTMASK-SFT-12B")
        XCTAssertEqual(brief.claims[0].owner, "factmask-sft")
        XCTAssertEqual(brief.claims[0].leaseID, "lease-a")
        XCTAssertEqual(brief.claims[0].jobID, "87418")

        let gpu = try XCTUnwrap(brief.gpus.first)
        XCTAssertEqual(gpu.id, "lease-a")
        XCTAssertEqual(gpu.occupancy, "pending")
        XCTAssertEqual(gpu.owner, "factmask-sft")
        XCTAssertEqual(gpu.sharingPolicy, "exclusive")
        XCTAssertEqual(gpu.purpose, "12B fact-mask SFT")
        XCTAssertEqual(gpu.timeLeft, "8:00:00")
    }

    func testBoardBriefAcceptsTheFlatClaimShape() throws {
        let brief = try decode(BoardBrief.self, """
        {"agents":[{"agent_id":"wren","client":"codex","status":"idle"}],
         "claims":[{"task_id":"t1","owner":"wren","title":"Sweep"}],
         "gpus":[{"lease_id":"lease-z","profile":"h200","owner":"wren","sharing_policy":"borrowable","occupancy":"busy"}]}
        """)
        XCTAssertEqual(brief.agents[0].client, "codex")
        XCTAssertEqual(brief.claims[0].owner, "wren")
        XCTAssertEqual(brief.gpus[0].owner, "wren")
        XCTAssertEqual(brief.gpus[0].sharingPolicy, "borrowable")
        XCTAssertEqual(try decode(BoardBrief.self, #"{"ok":true,"initialized":false}"#), BoardBrief())
    }

    func testLeaseRowsJoinTheRegistryToTheBoardAndKeepBoardOnlyLeases() throws {
        let status = try decode(HarnessLeaseStatus.self, Self.leaseStatus)
        var brief = try decode(BoardBrief.self, Self.boardBrief)
        brief.gpus += try decode(BoardBrief.self, """
        {"gpus":[{"lease_id":"lease-board-only","profile":"h200","lease_state":"held","occupancy":"idle","node":"n15"}]}
        """).gpus

        let rows = HarnessLeaseRow.rows(leases: status, board: brief)
        XCTAssertEqual(rows.map(\.id), ["lease-a", "lease-b", "lease-c", "lease-d", "lease-board-only"])
        XCTAssertEqual(rows[0].state, "acquiring")
        XCTAssertEqual(rows[0].occupancy, "pending")
        XCTAssertEqual(rows[0].owner, "factmask-sft")
        XCTAssertEqual(rows[0].label, "12B fact-mask SFT")
        XCTAssertEqual(rows[0].timeLeft, "8:00:00")
        XCTAssertNil(rows[1].occupancy, "A lease the board does not list has no occupancy to show.")
        XCTAssertTrue(rows[1].isStale)
        XCTAssertEqual(rows[4].state, "held")
        XCTAssertEqual(rows[4].node, "n15")

        // A hub with no lease registry still shows what the board knows.
        XCTAssertEqual(HarnessLeaseRow.rows(leases: nil, board: brief).map(\.id), ["lease-a", "lease-board-only"])
        XCTAssertEqual(HarnessLeaseRow.rows(leases: nil, board: nil), [])
    }

    // MARK: Text

    func testDurationsStayMinuteExact() {
        XCTAssertEqual(DurationText.precise(0), "0s")
        XCTAssertEqual(DurationText.precise(42.4), "42s")
        XCTAssertEqual(DurationText.precise(600), "10m")
        XCTAssertEqual(DurationText.precise(3_600), "1h")
        XCTAssertEqual(DurationText.precise(5_438.5), "1h 31m")
        XCTAssertEqual(DurationText.precise(3_599), "1h", "59.98 minutes rounds up into the hour, not to 60m.")
        XCTAssertEqual(DurationText.precise(86_400), "1d")
        XCTAssertEqual(DurationText.precise(100_000), "1d 4h")
        XCTAssertEqual(DurationText.precise(-5), "0s")
        XCTAssertEqual(DurationText.signed(-12), "−12s")
        XCTAssertEqual(DurationText.signed(90), "+2m")
        XCTAssertEqual(RouterText.percent(0.8), "80%")
        XCTAssertEqual(RouterText.percent(1), "100%")
    }

    func testLeaseExpiryReadsAsTimeRemaining() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(DurationText.remaining(until: now.addingTimeInterval(5_400), now: now), "1h 30m left")
        XCTAssertEqual(DurationText.remaining(until: now.addingTimeInterval(-1), now: now), "expired")
    }

    // MARK: Fixtures

    private func decode<Value: Decodable>(_ type: Value.Type, _ json: String) throws -> Value {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    /// The shape mleh-hub answers a parameterized `/v1/router/state` with.
    static let wrappedState = """
    {"observed_at":"2026-12-06T23:52:42.293089Z","age_s":1.346,"complete":true,
     "constraints":{"min_vram_gb":40.0,"duration_minutes":30.0,"gpus":1,"role":"train","host_mem_mib":10240},
     "state":{"profiles":{
        "a100":{"hist_wait_s":43429.3,"forecast_error":1.13,"prior_weight":0.16,"n_obs":1561,"calibration":null},
        "rtxpro6000":{"hist_wait_s":2054.9,"forecast_error":0.8,"prior_weight":0.02,"n_obs":6240,"calibration":null}}},
     "estimate":{"ok":true,"role":"train","gpus":1,"recommended_hedge_k":3,
        "calibration":{"a100":null,"rtxpro6000":null},"calibration_overall":null,
        "unqualified_gres":[{"gpu_profile":"t4","gres_kinds":["gpu:t4","gpu:tesla_t4"],"reason":"unqualified_gpu_capability"}],
        "candidates":[
          {"gpu_profile":"a100","tier":3,"wait_s":0,"compute_s":2400.0,"live_wait_s":0,"hist_wait_s":43429.3,
           "free_gpus":1,"largest_free_node_gpus":1,"max_node_gpus":4,"free_now":true,"immediate":false,
           "own_pending":1,"other_pending":0,"quota_throttled":false,"quota_reason":null,
           "fragmentation_penalty_s":5800.25,"peer_impact_penalty_s":0.0,"uncertainty":1.13,"n_obs":1561,
           "backfill_windows":[{"node":"n1","window_s":1500,"time_min_minutes":10}],"score":8200.25},
          {"gpu_profile":"h200","tier":6,"wait_s":41887.5,"compute_s":900.0,"free_gpus":4,"free_now":true,
           "quota_throttled":true,"quota_reason":"QOSMaxGRESPerUser","quota_headroom_gpus":0,
           "peer_impact_penalty_s":1500.0,"backfill_windows":[],"score":44287.5},
          {"gpu_profile":"rtxpro6000","tier":5,"catalog_tier":5,"role_preferred":false,
           "wait_s":4238.5,"compute_s":1200.0,"recommended_walltime_s":1800.0,
           "live_wait_s":4275.5,"hist_wait_s":2054.9,"prior_weight":0.02,
           "forecast_error":0.8,"n_obs":6240,"uncertainty":0.8,"recommended_hedge_k":3,"free_gpus":0,
           "largest_free_node_gpus":0,"free_now":false,"own_pending":0,"other_pending":1,"immediate":false,
           "release_s":3661.0,"quota_throttled":false,"quota_reason":null,"quota_headroom_gpus":8,"max_node_gpus":4,
           "fragmentation_penalty_s":0.0,"peer_impact_penalty_s":900.0,"backfill_windows":[],
           "soft_yield_recommended":false,"score":6338.5}
        ]}}
    """

    /// `/v1/leases/status` rows as the lease registry (SQLite) publishes them.
    static let leaseStatus = """
    {"control_db":"/state/control.sqlite3","stale_lease_ids":["lease-b"],
     "leases":[
       {"lease_id":"lease-a","profile":"a100","node_constraint":"n1","current_job_id":"87418","walltime":"08:00:00",
        "submitted_at":"2026-12-06T18:50:46.074738-05:00","started_at":null,"expires_at":null,"state":"acquiring",
        "worker_suspect":0,"job_label":"w43-sft-8h","scheduler_state":"PENDING","scheduler_terminal":false,
        "stale":false,"runtime_json":"{}","exec_binding":{"state":"unbound"}},
       {"lease_id":"lease-b","profile":"h200","current_job_id":87420,"state":"held",
        "expires_at":"2026-12-07T02:50:46-05:00","worker_suspect":1,"scheduler_state":"RUNNING"},
       {"lease_id":"lease-c","profile":"l4","state":"held","stale":true}
     ],
     "stale_leases":[{"lease_id":"lease-c","profile":"l4"},{"lease_id":"lease-d","profile":"l40s","state":"held"}]}
    """

    /// `/v1/board/brief`, reduced to the sections the Router tab reads.
    static let boardBrief = """
    {"ok":true,"schema":"mleh-board-brief/v1","initialized":true,"observed_at":"2026-12-06T23:52:32.286827Z",
     "counts":{"active_agents":1,"active_tasks":1,"active_leases":1},
     "agents":[{"agent_id":"factmask-sft","client_kind":"omp","project":"","role":"","status":"active",
                "current_task_id":null,"expires_at":"2026-12-07T00:19:38Z","summary":""}],
     "tasks":[{"task_id":"task-99b5","project":"w43","owner_agent_id":"factmask-sft","claim_mode":"advisory",
               "status":"active","lease_id":"lease-a","slurm_job_id":"87418","title":"FACTMASK-SFT-12B",
               "collaborators":[],"scope_keys":["w43-sft"]}],
     "facts":[],"messages":[{"msg_id":7,"body":"ignored"}],
     "gpus":[{"lease_id":"lease-a","profile":"a100","lease_state":"acquiring","current_job_id":"87418",
              "job_label":"w43-sft-8h","slurm_state":"PENDING","node":null,"time_left":"8:00:00","expires_at":null,
              "occupancy":"pending","queued_count":0,"active_commands_count":0,"active_command":null,
              "board_meta":{"owner_agent_id":"factmask-sft","sharing_policy":"exclusive","max_borrow_s":null,
                            "purpose":"12B fact-mask SFT"}}],
     "standalone_slurm_jobs":[],"truncated_sections":[],"incomplete":false}
    """
}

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

@MainActor
final class RouterStoreTests: XCTestCase {
    private struct Offline: Error {}

    private nonisolated static let slow = RouterQuery(minVRAMGB: 24)
    private nonisolated static let fast = RouterQuery(minVRAMGB: 80)

    /// A ranking whose pick names the question it answers.
    private nonisolated static func answer(_ query: RouterQuery) -> RouterState {
        RouterState(estimate: RouterEstimate(candidates: [RouterCandidate(gpuProfile: "for-\(query.minVRAMGB)G")]))
    }

    private static func feeds(
        router: @escaping @Sendable (String, RouterQuery) async throws -> RouterState = { answer($1) },
        leases: @escaping @Sendable (String) async throws -> HarnessLeaseStatus? = { _ in nil },
        board: @escaping @Sendable (String) async throws -> BoardBrief? = { _ in nil }
    ) -> RouterStore.Feeds {
        RouterStore.Feeds(router: router, leases: leases, board: board)
    }

    func testIdenticalRouterAndLedgerPayloadsDoNotInvalidateTheirReaders() async {
        let leases = HarnessLeaseStatus(leases: [.init(id: "lease", profile: "a100", state: "held")])
        let store = RouterStore(feeds: Self.feeds(leases: { _ in leases }, board: { _ in BoardBrief() }))
        await store.route(Self.fast, socketPath: "hub")
        await store.refreshHarness(socketPath: "hub")
        XCTAssertEqual(store.routing, Self.answer(Self.fast))
        XCTAssertEqual(store.leases, leases)

        withObservationTracking {
            _ = (store.answersFrom("hub"), store.routing, store.routedQuery, store.routerError,
                 store.leases, store.board, store.harnessError, store.hasLoadedHarness)
        } onChange: {
            XCTFail("An identical Router or ledger response invalidated its readers")
        }
        await store.route(Self.fast, socketPath: "hub")
        await store.refreshHarness(socketPath: "hub")
    }

    func testManualRefreshSuppressesIntermediateRequestsAndResumesEvenIfNoSnapshotArrives() {
        var cycle = RouterRefreshCycle()
        let previous = cycle.readyRevision
        XCTAssertTrue(cycle.begin())
        XCTAssertNil(cycle.readyRevision, "A new cluster timestamp cannot ask Router while the refresh is running.")
        XCTAssertFalse(cycle.begin(), "A concurrent click must not start another refresh.")

        cycle.finish()
        XCTAssertNotNil(cycle.readyRevision)
        XCTAssertNotEqual(cycle.readyRevision, previous, "An unchanged snapshot or failure still allows Router to retry.")
    }

    func testALateAnswerToAnEarlierQuestionNeverReplacesTheCurrentOne() async {
        let (entered, signalEntered) = AsyncStream<Void>.makeStream()
        let (release, signalRelease) = AsyncStream<Void>.makeStream()
        let store = RouterStore(feeds: Self.feeds(router: { _, query in
            if query == Self.slow {
                signalEntered.yield()
                for await _ in release { break }
            }
            return Self.answer(query)
        }))

        let superseded = Task { await store.route(Self.slow, socketPath: "hub") }
        for await _ in entered { break }
        await store.route(Self.fast, socketPath: "hub")
        signalRelease.yield()
        await superseded.value

        XCTAssertEqual(store.routedQuery, Self.fast)
        XCTAssertEqual(store.routing, Self.answer(Self.fast))
        XCTAssertNil(store.routerError)
    }

    func testACancelledQuestionLeavesNoTrace() async {
        let (entered, signalEntered) = AsyncStream<Void>.makeStream()
        let (release, signalRelease) = AsyncStream<Void>.makeStream()
        // The feed ignores cancellation, as a socket read that already completed would.
        let store = RouterStore(feeds: Self.feeds(router: { _, query in
            signalEntered.yield()
            for await _ in release { break }
            return Self.answer(query)
        }))

        let abandoned = Task { await store.route(Self.slow, socketPath: "hub") }
        for await _ in entered { break }
        abandoned.cancel()
        signalRelease.yield()
        await abandoned.value

        XCTAssertNil(store.routing)
        XCTAssertNil(store.routedQuery)
        XCTAssertNil(store.routerError)
    }

    func testAFailureKeepsTheLastRankingOnlyForTheSameQuestion() async {
        let offline = OSAllocatedUnfairLock(initialState: false)
        let store = RouterStore(feeds: Self.feeds(router: { _, query in
            if offline.withLock({ $0 }) { throw Offline() }
            return Self.answer(query)
        }))

        await store.route(Self.fast, socketPath: "hub")
        offline.withLock { $0 = true }
        await store.route(Self.fast, socketPath: "hub")
        XCTAssertEqual(store.routing, Self.answer(Self.fast), "The same question keeps its last known ranking.")
        XCTAssertNotNil(store.routerError)

        await store.route(Self.slow, socketPath: "hub")
        XCTAssertNil(store.routing, "A ranking for another question must not stand in for this one.")
        XCTAssertNotNil(store.routerError)

        offline.withLock { $0 = false }
        await store.route(Self.slow, socketPath: "hub")
        XCTAssertEqual(store.routing, Self.answer(Self.slow))
        XCTAssertNil(store.routerError)
    }

    func testHarnessReadsAbsentSourcesAsAbsentAndKeepsTheLastReadingOnFailure() async {
        let offline = OSAllocatedUnfairLock(initialState: false)
        let store = RouterStore(feeds: Self.feeds(
            leases: { _ in nil },
            board: { _ in
                if offline.withLock({ $0 }) { throw Offline() }
                return BoardBrief()
            }
        ))
        XCTAssertFalse(store.hasLoadedHarness)

        await store.refreshHarness(socketPath: "hub")
        XCTAssertTrue(store.hasLoadedHarness)
        XCTAssertNil(store.leases, "A hub without a lease registry is not an error.")
        XCTAssertEqual(store.board, BoardBrief())
        XCTAssertNil(store.harnessError)

        offline.withLock { $0 = true }
        await store.refreshHarness(socketPath: "hub")
        XCTAssertEqual(store.board, BoardBrief(), "The last reading stays while the hub is out of reach.")
        XCTAssertNotNil(store.harnessError)
    }

    func testAnotherHubStartsFromNothing() async {
        let store = RouterStore(feeds: Self.feeds(
            router: { path, query in
                if path == "other" { throw Offline() }
                return Self.answer(query)
            },
            leases: { _ in HarnessLeaseStatus(leases: [HarnessLease(id: "lease-a")]) }
        ))
        await store.route(Self.fast, socketPath: "hub")
        await store.refreshHarness(socketPath: "hub")
        XCTAssertNotNil(store.routing)
        XCTAssertNotNil(store.leases)

        await store.route(Self.fast, socketPath: "other")
        XCTAssertNil(store.routing, "One hub's ranking says nothing about another's.")
        XCTAssertNil(store.leases)
        XCTAssertFalse(store.hasLoadedHarness)
    }

    func testFailuresAreExplainedInTheHubsTerms() {
        XCTAssertTrue(RouterStore.message(for: HubSocketError.systemCall("connect", ENOENT)).contains("not running"))
        XCTAssertTrue(RouterStore.message(for: HubSocketError.badStatus(404)).contains("predates"))
        XCTAssertTrue(RouterStore.message(for: HubSocketError.badStatus(503)).contains("no fresh cluster observation"))
        XCTAssertTrue(RouterStore.message(for: HubSocketError.badStatus(400)).contains("rejected"))
        let unreadable = DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "test"))
        XCTAssertTrue(RouterStore.message(for: unreadable).contains("cannot read"))
    }
}
