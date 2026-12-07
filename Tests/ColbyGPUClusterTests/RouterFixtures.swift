import Foundation
@testable import ColbyGPUCluster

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
