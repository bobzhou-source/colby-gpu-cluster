import Foundation
import XCTest
@testable import ColbyGPUCluster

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
