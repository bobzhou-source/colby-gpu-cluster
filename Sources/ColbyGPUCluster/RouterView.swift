import Foundation
import Observation
import SwiftUI
import AppKit

// MARK: - Query

/// One Smart Router question: where would a job of this shape start soonest?
struct RouterQuery: Hashable, Sendable {
    enum Role: String, CaseIterable, Sendable {
        case train, eval

        var title: String { rawValue.capitalized }
    }

    static let vramOptions = [24, 40, 80, 120]
    static let durationOptions = [10, 30, 60, 180, 480]
    static let gpuOptions = [1, 2, 4]
    /// `nil` lets the router size host memory from each profile's default.
    static let hostMemoryOptions: [Int?] = [nil, 10, 32, 64]
    /// The shortest slice a checkpointable job is worth starting for.
    static let sliceMinutes = 20

    var minVRAMGB = 40
    var durationMinutes = 30
    var role = Role.train
    var gpus = 1
    var hostMemoryGB: Int?
    /// A job that can stop and resume may run in idle gaps shorter than its whole duration.
    var checkpointable = false

    /// Stored preferences can hold anything; the hub rejects non-positive selectors.
    init(
        minVRAMGB: Int = 40, durationMinutes: Int = 30, role: Role = .train, gpus: Int = 1,
        hostMemoryGB: Int? = nil, checkpointable: Bool = false
    ) {
        self.minVRAMGB = max(1, minVRAMGB)
        self.durationMinutes = max(1, durationMinutes)
        self.role = role
        self.gpus = max(1, gpus)
        self.hostMemoryGB = hostMemoryGB.flatMap { $0 > 0 ? $0 : nil }
        self.checkpointable = checkpointable
    }

    /// Every selector is a positive integer or a fixed word, so nothing needs escaping.
    var endpoint: String {
        var endpoint = "/v1/router/state?min_vram_gb=\(minVRAMGB)&duration_minutes=\(durationMinutes)&gpus=\(gpus)&role=\(role.rawValue)"
        if let hostMemoryGB { endpoint += "&host_mem_mib=\(hostMemoryGB * 1_024)" }
        if checkpointable { endpoint += "&min_slice_minutes=\(Self.sliceMinutes)" }
        return endpoint
    }

    /// The acquire that asks the same question, as words that stay together:
    /// the verb, then each flag with its value. Smart routing is the CLI's default.
    private var cliParts: [String] {
        var parts = [
            "ml-experiment lease acquire", "--min-vram-gb \(minVRAMGB)", "--duration-minutes \(durationMinutes)",
            "--conda-env mleh",
        ]
        if gpus > 1 { parts.append("--gpus \(gpus)") }
        if role == .eval { parts.append("--role eval") }
        if let hostMemoryGB { parts.append("--mem \(hostMemoryGB)G") }
        if checkpointable { parts.append("--checkpointable") }
        return parts
    }

    var cliCommand: String { cliParts.joined(separator: " ") }

    /// The command set in a column `width` characters wide. Every break is a
    /// shell continuation, so lines selected by hand still paste as one command.
    func cliLines(width: Int) -> String {
        var lines: [String] = []
        for part in cliParts {
            if let last = lines.last, last.count + part.count + 3 <= width {
                lines[lines.count - 1] = "\(last) \(part)"
            } else {
                lines.append(lines.isEmpty ? part : "  \(part)")
            }
        }
        return lines.joined(separator: " \\\n")
    }

    /// The question in a breath, for the diorama's route chip: "24G · 3h".
    var brief: String {
        var parts = ["\(minVRAMGB)G", DurationText.precise(Double(durationMinutes) * 60)]
        if gpus > 1 { parts.append("×\(gpus)") }
        if role == .eval { parts.append("eval") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Tolerant decoding

/// Hub payloads grow fields between releases. Every field below is read by
/// name and a missing, null or mistyped value degrades to "not reported".
struct HubKey: CodingKey, ExpressibleByStringLiteral {
    let stringValue: String
    var intValue: Int? { nil }

    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
    init(stringLiteral value: String) { stringValue = value }
}

private struct Lossy<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) { value = try? Value(from: decoder) }
}

extension KeyedDecodingContainer where Key == HubKey {
    func number(_ key: HubKey) -> Double? {
        guard let value = try? decodeIfPresent(Double.self, forKey: key), value.isFinite else { return nil }
        return value
    }

    func integer(_ key: HubKey) -> Int? {
        if let value = try? decodeIfPresent(Int.self, forKey: key) { return value }
        return number(key).flatMap { Int(exactly: $0.rounded()) }
    }

    /// SQLite-backed rows publish booleans as 0/1.
    func flag(_ key: HubKey) -> Bool {
        if let value = try? decodeIfPresent(Bool.self, forKey: key) { return value }
        return integer(key).map { $0 != 0 } ?? false
    }

    /// Job ids arrive as strings or bare integers.
    func text(_ key: HubKey) -> String? {
        if let value = try? decodeIfPresent(String.self, forKey: key) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return integer(key).map(String.init)
    }

    func requiredText(_ key: HubKey, for record: String) throws -> String {
        guard let value = text(key) else {
            throw DecodingError.keyNotFound(key, .init(codingPath: codingPath, debugDescription: "\(record) needs \(key.stringValue)."))
        }
        return value
    }

    func date(_ key: HubKey) -> Date? { ISO8601Parsing.date(text(key)) }

    func value<Value: Decodable>(_ key: HubKey, as type: Value.Type = Value.self) -> Value? {
        try? decodeIfPresent(type, forKey: key)
    }

    /// One malformed row never costs the rest of the list.
    func list<Value: Decodable>(_ key: HubKey, of type: Value.Type = Value.self) -> [Value] {
        ((try? decodeIfPresent([Lossy<Value>].self, forKey: key)) ?? []).compactMap(\.value)
    }

    func child(_ key: HubKey) -> KeyedDecodingContainer<HubKey>? {
        try? nestedContainer(keyedBy: HubKey.self, forKey: key)
    }
}

// MARK: - Router state

/// How the router's past forecasts compared with what `sacct` later recorded.
struct RouterCalibration: Decodable, Equatable, Sendable {
    let n: Int
    let maeSeconds: Double?
    let biasSeconds: Double?
    let within5mRate: Double?
    let within2xRate: Double?

    init(n: Int, maeSeconds: Double? = nil, biasSeconds: Double? = nil, within5mRate: Double? = nil, within2xRate: Double? = nil) {
        self.n = n
        self.maeSeconds = maeSeconds
        self.biasSeconds = biasSeconds
        self.within5mRate = within5mRate
        self.within2xRate = within2xRate
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: HubKey.self)
        n = values.integer("n") ?? 0
        maeSeconds = values.number("mae_s")
        biasSeconds = values.number("bias_s")
        within5mRate = values.number("within_5m_rate")
        within2xRate = values.number("within_2x_rate")
    }
}

/// An idle gap on one node: free from now until a pending peer's scheduled start.
struct RouterBackfillWindow: Decodable, Equatable, Sendable {
    let node: String?
    let windowSeconds: Double?
    let timeMinMinutes: Double?
    /// The whole job fits before the peer starts; hubs that predate slices list only such gaps.
    var fitsFull = true
    /// Only a checkpointed slice of the job fits.
    var sliceOnly = false

    init(
        node: String? = nil, windowSeconds: Double? = nil, timeMinMinutes: Double? = nil,
        fitsFull: Bool = true, sliceOnly: Bool = false
    ) {
        self.node = node
        self.windowSeconds = windowSeconds
        self.timeMinMinutes = timeMinMinutes
        self.fitsFull = fitsFull
        self.sliceOnly = sliceOnly
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: HubKey.self)
        node = values.text("node")
        windowSeconds = values.number("window_s")
        timeMinMinutes = values.number("time_min_minutes")
        sliceOnly = values.flag("slice_only")
        fitsFull = values.contains("fits_full") ? values.flag("fits_full") : !sliceOnly
    }
}

enum RouterCandidateStatus: String, Sendable {
    case immediate = "IMMEDIATE"
    case freeNow = "FREE NOW"
    case backfill = "BACKFILL"
    case quota = "QUOTA"
    case queued = "QUEUED"
}

struct RouterCandidate: Decodable, Equatable, Identifiable, Sendable {
    let gpuProfile: String
    var tier: Int?
    var rolePreferred = false
    var waitSeconds: Double = 0
    var liveWaitSeconds: Double?
    var histWaitSeconds: Double?
    var computeSeconds: Double = 0
    /// The walltime an acquire would request on this tier: the scaled runtime, floored by the scheduler's minimum.
    var recommendedWalltimeSeconds: Double?
    var fragmentationPenaltySeconds: Double = 0
    var peerImpactPenaltySeconds: Double = 0
    /// The hub's own ranking key; absent on hubs that predate it.
    var reportedScore: Double?
    var uncertainty: Double?
    var recommendedHedgeK: Int?
    var freeGPUs: Int?
    var largestFreeNodeGPUs: Int?
    var maxNodeGPUs: Int?
    var freeNow = false
    var immediate = false
    var ownPending: Int?
    var otherPending: Int?
    var releaseSeconds: Double?
    var quotaThrottled = false
    var quotaReason: String?
    var quotaHeadroomGPUs: Int?
    var observations: Int?
    var priorWeight: Double?
    var forecastError: Double?
    var backfillWindows: [RouterBackfillWindow] = []
    /// Gaps long enough for a slice but not the whole job; only a checkpointable question gets any.
    var partialBackfillWindows: [RouterBackfillWindow] = []
    var softYieldRecommended = false

    var id: String { gpuProfile }

    init(gpuProfile: String) { self.gpuProfile = gpuProfile }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: HubKey.self)
        gpuProfile = try values.requiredText("gpu_profile", for: "A Router candidate")
        tier = values.integer("tier") ?? values.integer("catalog_tier")
        rolePreferred = values.flag("role_preferred")
        waitSeconds = max(0, values.number("wait_s") ?? 0)
        liveWaitSeconds = values.number("live_wait_s")
        histWaitSeconds = values.number("hist_wait_s")
        computeSeconds = max(0, values.number("compute_s") ?? 0)
        recommendedWalltimeSeconds = values.number("recommended_walltime_s")
        fragmentationPenaltySeconds = max(0, values.number("fragmentation_penalty_s") ?? 0)
        peerImpactPenaltySeconds = max(0, values.number("peer_impact_penalty_s") ?? 0)
        reportedScore = values.number("score")
        uncertainty = values.number("uncertainty")
        recommendedHedgeK = values.integer("recommended_hedge_k")
        freeGPUs = values.integer("free_gpus")
        largestFreeNodeGPUs = values.integer("largest_free_node_gpus")
        maxNodeGPUs = values.integer("max_node_gpus")
        freeNow = values.flag("free_now")
        immediate = values.flag("immediate")
        ownPending = values.integer("own_pending")
        otherPending = values.integer("other_pending")
        releaseSeconds = values.number("release_s")
        quotaReason = values.text("quota_reason")
        quotaThrottled = values.flag("quota_throttled") || quotaReason != nil
        quotaHeadroomGPUs = values.integer("quota_headroom_gpus")
        observations = values.integer("n_obs")
        priorWeight = values.number("prior_weight")
        forecastError = values.number("forecast_error")
        backfillWindows = values.list("backfill_windows")
        partialBackfillWindows = values.list("partial_backfill_windows", of: RouterBackfillWindow.self).map {
            // A partial window is a slice by definition, whatever flags an older hub omitted.
            var window = $0
            window.fitsFull = false
            window.sliceOnly = true
            return window
        }
        softYieldRecommended = values.flag("soft_yield_recommended")
    }

    var penaltySeconds: Double { fragmentationPenaltySeconds + peerImpactPenaltySeconds }
    /// Modeled time until the job is done: queue wait plus its own runtime.
    var totalSeconds: Double { waitSeconds + computeSeconds }
    /// What the router ranks by: total time plus placement penalties.
    var score: Double { reportedScore ?? totalSeconds + penaltySeconds }

    /// A quota hold outranks free capacity: the scheduler will not start the job.
    var status: RouterCandidateStatus {
        if quotaThrottled { return .quota }
        if immediate { return .immediate }
        if freeNow { return .freeNow }
        if !backfillWindows.isEmpty || !partialBackfillWindows.isEmpty { return .backfill }
        return .queued
    }
}

/// A GPU kind the cluster carries but the router has not qualified, so it is never ranked.
struct RouterUnqualifiedGRES: Decodable, Equatable, Sendable {
    let gpuProfile: String
    var gresKinds: [String] = []
    var reason: String?

    init(gpuProfile: String, gresKinds: [String] = [], reason: String? = nil) {
        self.gpuProfile = gpuProfile
        self.gresKinds = gresKinds
        self.reason = reason
    }

    init(from decoder: Decoder) throws {
        // An earlier hub listed bare names where this one sends a record per profile.
        if let name = try? decoder.singleValueContainer().decode(String.self) {
            self.init(gpuProfile: name)
            return
        }
        let values = try decoder.container(keyedBy: HubKey.self)
        let profile = try values.requiredText("gpu_profile", for: "An unqualified GRES record")
        self.init(gpuProfile: profile, gresKinds: values.list("gres_kinds"), reason: values.text("reason"))
    }
}

struct RouterEstimate: Decodable, Equatable, Sendable {
    var role: String?
    var gpus: Int?
    var recommendedHedgeK: Int?
    var calibrationOverall: RouterCalibration?
    /// Per-profile calibration; profiles the router has not scored yet are omitted.
    var calibration: [String: RouterCalibration] = [:]
    /// Ascending by score: the first candidate is the router's pick.
    var candidates: [RouterCandidate] = []
    var unqualifiedGRES: [RouterUnqualifiedGRES] = []

    init(candidates: [RouterCandidate] = [], recommendedHedgeK: Int? = nil, calibrationOverall: RouterCalibration? = nil) {
        self.candidates = candidates
        self.recommendedHedgeK = recommendedHedgeK
        self.calibrationOverall = calibrationOverall
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: HubKey.self)
        role = values.text("role")
        gpus = values.integer("gpus")
        recommendedHedgeK = values.integer("recommended_hedge_k")
        calibrationOverall = values.value("calibration_overall")
        calibration = (values.value("calibration", as: [String: Lossy<RouterCalibration>].self) ?? [:])
            .compactMapValues(\.value)
        // The hub ranks before publishing; re-sorting keeps the plate honest if it ever does not.
        candidates = values.list("candidates", of: RouterCandidate.self).enumerated()
            .sorted { ($0.element.score, $0.offset) < ($1.element.score, $1.offset) }
            .map(\.element)
        unqualifiedGRES = values.list("unqualified_gres")
    }

    var recommended: RouterCandidate? { candidates.first }
    var hedgeK: Int? { recommendedHedgeK ?? recommended?.recommendedHedgeK }
}

/// `/v1/router/state`, with or without a query.
struct RouterState: Decodable, Equatable, Sendable {
    var observedAt: Date?
    /// `sacct` samples behind each profile's wait prior.
    var profileObservations: [String: Int] = [:]
    var stateCalibration: RouterCalibration?
    var estimate: RouterEstimate

    init(estimate: RouterEstimate, observedAt: Date? = nil, profileObservations: [String: Int] = [:]) {
        self.estimate = estimate
        self.observedAt = observedAt
        self.profileObservations = profileObservations
    }

    init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: HubKey.self)
        observedAt = root.date("observed_at")
        if let state = root.child("state") {
            stateCalibration = state.value("calibration")
            if let profiles = state.child("profiles") {
                for key in profiles.allKeys {
                    if let samples = profiles.child(key)?.integer("n_obs") { profileObservations[key.stringValue] = samples }
                }
            }
        }
        // Current hubs wrap the ranking in `estimate`; earlier ones answered a query with the ranking itself.
        if root.contains("estimate") {
            estimate = try root.decode(RouterEstimate.self, forKey: "estimate")
        } else if root.contains("candidates") {
            estimate = try RouterEstimate(from: decoder)
        } else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath, debugDescription: "The hub's router state carries no ranking."
            ))
        }
    }

    var calibration: RouterCalibration? { estimate.calibrationOverall ?? stateCalibration }

    /// Total `sacct` samples behind the wait priors; `nil` when the hub reports none.
    var observations: Int? {
        let counts = profileObservations.isEmpty
            ? estimate.candidates.compactMap(\.observations) : Array(profileObservations.values)
        return counts.isEmpty ? nil : counts.reduce(0, +)
    }
}

// MARK: - Harness leases

struct HarnessLease: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    var profile: String?
    var node: String?
    var state: String?
    var jobID: String?
    var jobLabel: String?
    var schedulerState: String?
    var expiresAt: Date?
    var successorJobID: String?
    var isStale = false

    init(id: String, profile: String? = nil, state: String? = nil) {
        self.id = id
        self.profile = profile
        self.state = state
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: HubKey.self)
        id = try values.requiredText("lease_id", for: "A lease")
        profile = values.text("profile")
        node = values.text("current_node") ?? values.text("node_constraint")
        state = values.text("state")
        jobID = values.text("current_job_id")
        jobLabel = values.text("job_label")
        schedulerState = values.text("scheduler_state") ?? values.text("current_job_state")
        expiresAt = values.date("expires_at")
        successorJobID = values.text("successor_job_id")
        isStale = values.flag("stale")
    }
}

/// `/v1/leases/status`. Stale rows are folded into `leases` and flagged.
struct HarnessLeaseStatus: Decodable, Equatable, Sendable {
    var leases: [HarnessLease]

    init(leases: [HarnessLease]) { self.leases = leases }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: HubKey.self)
        var leases = values.list("leases", of: HarnessLease.self)
        let staleRows = values.list("stale_leases", of: HarnessLease.self)
        let staleIDs = Set(values.list("stale_lease_ids", of: String.self) + staleRows.map(\.id))
        for index in leases.indices where staleIDs.contains(leases[index].id) { leases[index].isStale = true }
        let listed = Set(leases.map(\.id))
        for var row in staleRows where !listed.contains(row.id) {
            row.isStale = true
            leases.append(row)
        }
        self.leases = leases
    }
}

// MARK: - Coordination board

struct BoardAgent: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    var client: String?
    var project: String?
    var status: String?
    var summary: String?

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: HubKey.self)
        id = try values.requiredText("agent_id", for: "A board agent")
        client = values.text("client") ?? values.text("client_kind")
        project = values.text("project")
        status = values.text("status")
        summary = values.text("summary")
    }
}

struct BoardClaim: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    var project: String?
    var title: String?
    var owner: String?
    var status: String?
    var leaseID: String?
    var jobID: String?

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: HubKey.self)
        id = try values.requiredText("task_id", for: "A board claim")
        project = values.text("project")
        title = values.text("title")
        owner = values.text("owner") ?? values.text("owner_agent_id")
        status = values.text("status")
        leaseID = values.text("lease_id")
        jobID = values.text("slurm_job_id")
    }
}

/// A retained lease as the board sees it: who holds it and whether it is working.
struct BoardGPU: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    var profile: String?
    var leaseState: String?
    var occupancy: String?
    var owner: String?
    var sharingPolicy: String?
    var purpose: String?
    var node: String?
    var jobID: String?
    var jobLabel: String?
    var slurmState: String?
    var timeLeft: String?
    var expiresAt: Date?

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: HubKey.self)
        id = try values.requiredText("lease_id", for: "A board GPU row")
        let meta = values.child("board_meta")
        profile = values.text("profile")
        leaseState = values.text("lease_state")
        occupancy = values.text("occupancy")
        owner = values.text("owner") ?? meta?.text("owner_agent_id")
        sharingPolicy = values.text("sharing_policy") ?? meta?.text("sharing_policy")
        purpose = values.text("purpose") ?? meta?.text("purpose")
        node = values.text("node")
        jobID = values.text("current_job_id")
        jobLabel = values.text("job_label")
        slurmState = values.text("slurm_state")
        timeLeft = values.text("time_left")
        expiresAt = values.date("expires_at")
    }
}

/// `/v1/board/brief`, reduced to who is working on what.
struct BoardBrief: Decodable, Equatable, Sendable {
    var agents: [BoardAgent] = []
    var claims: [BoardClaim] = []
    var gpus: [BoardGPU] = []

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: HubKey.self)
        agents = values.list("agents")
        // The brief has published active claims under both names.
        claims = values.contains("claims") ? values.list("claims") : values.list("tasks")
        gpus = values.list("gpus")
    }
}

// MARK: - Presentation

/// One row of the leases strip: the registry's lease joined to the board's view of it.
struct HarnessLeaseRow: Equatable, Identifiable, Sendable {
    let id: String
    var profile: String?
    var node: String?
    var state: String?
    var occupancy: String?
    var jobID: String?
    var label: String?
    var jobLabel: String?
    var purpose: String?
    var owner: String?
    var timeLeft: String?
    var expiresAt: Date?
    var isStale = false

    /// Registry rows lead; a board row fills what the registry omits, and stands
    /// alone when the hub has no lease registry to report.
    static func rows(leases: HarnessLeaseStatus?, board: BoardBrief?) -> [HarnessLeaseRow] {
        var boardRows = Dictionary((board?.gpus ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var rows = (leases?.leases ?? []).map { lease in
            let seen = boardRows.removeValue(forKey: lease.id)
            return HarnessLeaseRow(
                id: lease.id, profile: lease.profile ?? seen?.profile, node: seen?.node ?? lease.node,
                state: lease.state ?? seen?.leaseState, occupancy: seen?.occupancy,
                jobID: lease.jobID ?? seen?.jobID, label: seen?.purpose ?? lease.jobLabel ?? seen?.jobLabel,
                jobLabel: lease.jobLabel ?? seen?.jobLabel, purpose: seen?.purpose,
                owner: seen?.owner, timeLeft: seen?.timeLeft, expiresAt: lease.expiresAt ?? seen?.expiresAt,
                isStale: lease.isStale
            )
        }
        for seen in board?.gpus ?? [] where boardRows[seen.id] != nil {
            rows.append(HarnessLeaseRow(
                id: seen.id, profile: seen.profile, node: seen.node, state: seen.leaseState,
                occupancy: seen.occupancy, jobID: seen.jobID, label: seen.purpose ?? seen.jobLabel,
                jobLabel: seen.jobLabel, purpose: seen.purpose,
                owner: seen.owner, timeLeft: seen.timeLeft, expiresAt: seen.expiresAt
            ))
        }
        return rows
    }
}

enum RouterText {
    static func percent(_ fraction: Double) -> String {
        "\(Int((min(max(fraction, 0), 9.99) * 100).rounded()))%"
    }

    /// A runtime multiple: "2×", "1.5×", "0.3×".
    static func speed(_ multiple: Double) -> String {
        let tenths = (max(0, multiple) * 10).rounded() / 10
        return tenths == tenths.rounded() ? "\(Int(tenths))×" : "\(tenths)×"
    }

    /// The catalog name where the app knows the profile, the hub's own word otherwise.
    static func profile(_ profile: String, short: Bool = false) -> String {
        guard let tier = GPUTier(rawValue: profile), tier != .other else { return profile.uppercased() }
        return short ? tier.shortLabel : tier.displayName
    }
}

/// During a manual refresh, the panel waits for the cluster attempt to finish
/// instead of racing a Router request against the snapshot's new timestamp.
struct RouterRefreshCycle {
    private var revision = 0
    private var inFlight = false

    var readyRevision: Int? { inFlight ? nil : revision }

    mutating func begin() -> Bool {
        guard !inFlight else { return false }
        inFlight = true
        return true
    }

    mutating func finish() {
        revision &+= 1
        inFlight = false
    }
}


/// Smart Router and harness state for the Router tab. Nothing here polls: the
/// tab asks while it is on screen, so a closed panel costs no I/O at all.
@MainActor
@Observable
final class RouterStore {
    struct Feeds: Sendable {
        var router: @Sendable (_ socketPath: String, _ query: RouterQuery) async throws -> RouterState
        var leases: @Sendable (_ socketPath: String) async throws -> HarnessLeaseStatus?
        var board: @Sendable (_ socketPath: String) async throws -> BoardBrief?

        static let hub = Feeds(
            router: { try await HubSocketClient().routerState(socketPath: $0, query: $1) },
            leases: { try await HubSocketClient().leaseStatus(socketPath: $0) },
            board: { try await HubSocketClient().boardBrief(socketPath: $0) }
        )
    }

    private(set) var routing: RouterState?
    /// The question `routing` answers; it trails the pills by one round trip.
    private(set) var routedQuery: RouterQuery?
    private(set) var routerError: String?
    private(set) var leases: HarnessLeaseStatus?
    private(set) var board: BoardBrief?
    private(set) var harnessError: String?
    private(set) var hasLoadedHarness = false

    @ObservationIgnored private let feeds: Feeds
    private var socketPath: String?
    @ObservationIgnored private var routeGeneration = 0
    @ObservationIgnored private var harnessGeneration = 0

    init(feeds: Feeds = .hub) {
        self.feeds = feeds
    }

    func answersFrom(_ path: String) -> Bool { socketPath == path }

    /// Latest call wins: an answer to a superseded or cancelled question is dropped.
    func route(_ query: RouterQuery, socketPath: String) async {
        guard !Task.isCancelled else { return }
        select(socketPath)
        routeGeneration &+= 1
        let generation = routeGeneration
        do {
            let next = try await feeds.router(socketPath, query)
            guard generation == routeGeneration, !Task.isCancelled else { return }
            if routing != next { routing = next }
            if routedQuery != query { routedQuery = query }
            if routerError != nil { routerError = nil }
        } catch is CancellationError {
        } catch {
            guard generation == routeGeneration, !Task.isCancelled else { return }
            // A ranking for a different question would mislead; the same question's stays as last known.
            if routedQuery != query {
                if routing != nil { routing = nil }
                if routedQuery != nil { routedQuery = nil }
            }
            let message = Self.message(for: error)
            if routerError != message { routerError = message }
        }
    }

    func refreshHarness(socketPath: String) async {
        guard !Task.isCancelled else { return }
        select(socketPath)
        harnessGeneration &+= 1
        let generation = harnessGeneration
        let feeds = feeds
        do {
            async let leaseStatus = feeds.leases(socketPath)
            async let brief = feeds.board(socketPath)
            let next = try await (leaseStatus, brief)
            guard generation == harnessGeneration, !Task.isCancelled else { return }
            if leases != next.0 { leases = next.0 }
            if board != next.1 { board = next.1 }
            if harnessError != nil { harnessError = nil }
            if !hasLoadedHarness { hasLoadedHarness = true }
        } catch is CancellationError {
        } catch {
            guard generation == harnessGeneration, !Task.isCancelled else { return }
            let message = Self.message(for: error)
            if harnessError != message { harnessError = message }
            if !hasLoadedHarness { hasLoadedHarness = true }
        }
    }

    /// State read from one hub says nothing about another.
    private func select(_ path: String) {
        guard path != socketPath else { return }
        socketPath = path
        routeGeneration &+= 1
        harnessGeneration &+= 1
        if routing != nil { routing = nil }
        if routedQuery != nil { routedQuery = nil }
        if routerError != nil { routerError = nil }
        if leases != nil { leases = nil }
        if board != nil { board = nil }
        if harnessError != nil { harnessError = nil }
        if hasLoadedHarness { hasLoadedHarness = false }
    }

    nonisolated static func message(for error: Error) -> String {
        switch error {
        case HubSocketError.systemCall("connect", _):
            "mleh-hub is not running: nothing is listening on its socket."
        case HubSocketError.badStatus(404):
            "This mleh-hub predates the Smart Router endpoint."
        case HubSocketError.badStatus(503):
            "mleh-hub has no fresh cluster observation yet."
        case HubSocketError.badStatus(400):
            "mleh-hub rejected this routing question."
        case is DecodingError:
            "mleh-hub sent a router state this app cannot read."
        default:
            error.localizedDescription
        }
    }
}

/// The race plate's time axis. Spacing follows the square root of time, like a
/// slide rule: a ten-minute job stays legible while a day of queueing still fits.
struct RouterTimeRule: Equatable, Sendable {
    struct Tick: Equatable, Sendable {
        let seconds: Double
        /// Minor ticks carry none.
        let label: String?
    }

    let horizon: Double

    private static let horizons = [0.5, 0.75, 1, 1.5, 2, 3, 4, 6, 8, 12, 16, 20, 24, 30, 36, 48, 60, 72, 96, 120, 168]
        .map { $0 * 3_600.0 }
    private static let majors = [10, 30, 60, 120, 240, 480, 960, 1_440, 2_160, 2_880, 4_320, 5_760, 10_080].map { $0 * 60.0 }
    /// Minor graduations coarsen with distance: (step, last second ruled at that step).
    private static let graduations: [(step: Double, until: Double)] = [
        (600, 3_600), (1_800, 14_400), (3_600, 57_600), (14_400, 172_800), (43_200, .infinity),
    ]

    /// The shortest ruled horizon that holds `seconds` and leaves the last
    /// finish room for its label: nothing ends past 86% of the plate.
    init(covering seconds: Double) {
        let reach = max(0, seconds) / 0.74
        horizon = Self.horizons.first { $0 >= reach } ?? (reach / 86_400).rounded(.up) * 86_400
    }

    /// 0 at now, 1 at the horizon.
    func position(_ seconds: Double) -> Double {
        (min(max(0, seconds), horizon) / horizon).squareRoot()
    }

    var ticks: [Tick] {
        let majors = Self.majors.filter { $0 <= horizon }
        var ticks = [Tick(seconds: 0, label: "NOW")] + majors.map { Tick(seconds: $0, label: DurationText.axisOffset($0)) }
        var from = 0.0
        for graduation in Self.graduations where from < horizon {
            var seconds = from + graduation.step
            while seconds <= min(graduation.until, horizon) {
                if !majors.contains(seconds) { ticks.append(Tick(seconds: seconds, label: nil)) }
                seconds += graduation.step
            }
            from = graduation.until
        }
        return ticks.sorted { $0.seconds < $1.seconds }
    }
}

/// The router's ranking laid out as a race: every profile waits, starts and
/// runs along one time axis, so the order of the finishes is the ranking.
struct RouterRace: Equatable, Sendable {
    /// An idle stretch on one node, open from now until a queued peer starts.
    struct Gap: Equatable, Sendable {
        let node: String?
        let seconds: Double
        /// Too short for the whole job: only a checkpointed slice fits.
        let sliceOnly: Bool
    }

    struct Lane: Equatable, Identifiable, Sendable {
        let candidate: RouterCandidate
        /// 1 is the router's pick.
        let rank: Int
        /// Submitted to start when the route is acquired; the rest of the field is context.
        let isRacer: Bool
        /// Runtime against the baseline the duration was quoted for: 2 halves it.
        let speed: Double?
        /// Where the start may really fall: the wait give or take its uncertainty,
        /// drawn no further than the lane's own finish.
        let whisker: ClosedRange<Double>?
        /// The uncertainty reaches past the finish, where the whisker is cut.
        let whiskerIsOpen: Bool
        /// Longest first.
        let gaps: [Gap]

        var id: String { candidate.id }
        var start: Double { candidate.waitSeconds }
        var finish: Double { candidate.totalSeconds }
        /// Finish plus the modeled penalties: the position the router ranks by.
        var scoredEnd: Double { max(finish, candidate.score) }
        var startsNow: Bool { start < 60 }
        var name: String { RouterText.profile(candidate.gpuProfile, short: true) }
    }

    let lanes: [Lane]
    /// How many lanes race for the lease; 1 is no hedge.
    let raceK: Int
    let rule: RouterTimeRule
    /// One line on why the pick wins, or on what the race does to it.
    let verdict: String

    init(estimate: RouterEstimate, query: RouterQuery) {
        let hedge = min(max(1, estimate.hedgeK ?? 1), max(1, estimate.candidates.count))
        // A tier held by quota cannot start, so it is no racer; a shortlist held whole leaves the pick alone.
        let open = estimate.candidates.prefix(hedge).indices.filter { !estimate.candidates[$0].quotaThrottled }
        let racers = hedge > 1 && !open.isEmpty ? open : [0]
        let baseline = Double(query.durationMinutes) * 60
        let lanes = estimate.candidates.enumerated().map { index, candidate in
            let spread = min(max(0, candidate.uncertainty ?? 0), 1)
            let wait = candidate.waitSeconds
            let reach = wait * (1 + spread)
            let hasWhisker = wait >= 60 && spread > 0
            return Lane(
                candidate: candidate, rank: index + 1, isRacer: racers.contains(index),
                speed: candidate.computeSeconds > 0 ? baseline / candidate.computeSeconds : nil,
                whisker: hasWhisker ? (wait * (1 - spread))...min(reach, candidate.totalSeconds) : nil,
                whiskerIsOpen: hasWhisker && reach > candidate.totalSeconds,
                gaps: Self.gaps(candidate)
            )
        }
        self.lanes = lanes
        raceK = racers.count
        rule = RouterTimeRule(covering: lanes.map(\.scoredEnd).max() ?? 0)
        verdict = Self.verdict(lanes: lanes, starter: racers.count > 1 ? Self.starter(lanes: lanes) : nil)
    }

    var winner: Lane? { lanes.first }

    /// The racer that starts first keeps the lease; every other racer is cancelled at that moment.
    var starter: Lane? {
        raceK > 1 ? Self.starter(lanes: lanes) : nil
    }

    var gunSeconds: Double? { starter?.start }

    private static func starter(lanes: [Lane]) -> Lane? {
        lanes.filter(\.isRacer).min { $0.start < $1.start }
    }

    /// One gap per node: a window that fits the whole job outranks a slice of the same node.
    private static func gaps(_ candidate: RouterCandidate) -> [Gap] {
        var gaps: [Gap] = []
        for window in candidate.backfillWindows + candidate.partialBackfillWindows {
            guard let seconds = window.windowSeconds, seconds > 0 else { continue }
            let gap = Gap(node: window.node, seconds: seconds, sliceOnly: window.sliceOnly || !window.fitsFull)
            if let node = gap.node, let seen = gaps.firstIndex(where: { $0.node == node }) {
                if gaps[seen].sliceOnly, !gap.sliceOnly || gap.seconds > gaps[seen].seconds { gaps[seen] = gap }
            } else {
                gaps.append(gap)
            }
        }
        return gaps.sorted { ($0.sliceOnly ? 1 : 0, -$0.seconds) < ($1.sliceOnly ? 1 : 0, -$1.seconds) }
    }

    private static func verdict(lanes: [Lane], starter: Lane?) -> String {
        guard let pick = lanes.first else { return "" }
        let rivals = lanes.dropFirst()
        let gap = pick.gaps.first
        let place = gap?.node.map { " on \($0)" } ?? ""
        if pick.startsNow {
            if let gap {
                let size = DurationText.precise(gap.seconds)
                return gap.sliceOnly
                    ? "Starts now in a \(size) slice\(place), until a queued peer starts."
                    : "Starts now in a \(size) idle gap\(place), before a queued peer starts."
            }
            let faster = rivals.filter { ($0.speed ?? 0) > (pick.speed ?? 0) * 1.05 }.min { $0.finish < $1.finish }
            if let faster, let speed = faster.speed, faster.finish > pick.finish {
                return "Starts now. \(faster.name) runs \(RouterText.speed(speed)) but finishes \(DurationText.precise(faster.finish - pick.finish)) later."
            }
            return rivals.isEmpty ? "Starts now on the only tier that fits." : "Starts now on the fastest tier that fits."
        }
        // The race can hand the lease to a lane the ranking did not lead with.
        if let starter, starter.id != pick.id {
            return starter.finish > pick.finish
                ? "Done \(DurationText.precise(starter.finish - pick.finish)) before \(starter.name), but \(starter.name) starts first and keeps the lease."
                : "\(starter.name) starts first and keeps the lease; its penalties rank it lower."
        }
        let pace = pick.speed.map { " at \(RouterText.speed($0))" } ?? ""
        let lead = "Waits \(DurationText.precise(pick.start)), runs \(DurationText.precise(pick.candidate.computeSeconds))\(pace)"
        if let gap {
            return "\(lead); a \(DurationText.precise(gap.seconds)) \(gap.sliceOnly ? "slice" : "idle gap") is open\(place) now."
        }
        if let open = rivals.first(where: \.startsNow) {
            return open.finish > pick.finish
                ? "\(lead): \(DurationText.precise(open.finish - pick.finish)) ahead of \(open.name), free now."
                : "\(open.name) is free now but ranks lower once its penalties count."
        }
        if let next = rivals.first {
            return next.finish > pick.finish
                ? "\(lead): \(DurationText.precise(next.finish - pick.finish)) ahead of \(next.name)."
                : "\(lead). \(next.name) ranks lower on penalties."
        }
        return "\(lead) on the only tier that fits."
    }
}

/// The router's shortlist pinned to the diorama: which districts the job
/// would be sent to, in rank order.
struct CityRoute: Equatable, Sendable {
    struct Stop: Equatable, Sendable {
        let rank: Int
        let isRacer: Bool
        /// "H200"
        let name: String
    }

    static let stopLimit = 3

    /// Keyed by lowercased GPU profile.
    let stops: [String: Stop]
    /// Nodes with an idle gap the pick could use.
    let gapNodes: Set<String>
    /// "24G · 3h"
    let question: String
    let pick: String
    let finish: String

    init?(race: RouterRace, query: RouterQuery) {
        guard let winner = race.winner else { return nil }
        stops = Dictionary(
            race.lanes.prefix(Self.stopLimit).map {
                ($0.candidate.gpuProfile.lowercased(), Stop(rank: $0.rank, isRacer: $0.isRacer, name: $0.name))
            },
            uniquingKeysWith: { first, _ in first }
        )
        gapNodes = Set(winner.gaps.compactMap(\.node))
        question = query.brief
        pick = winner.name
        finish = DurationText.precise(winner.finish)
    }

    func stop(profile: String?) -> Stop? {
        profile.flatMap { stops[$0.lowercased()] }
    }
}

/// The Smart Router's ranking drawn as a race on one engraved time axis.
///
/// Each lane reads left to right: hatching while the job queues, a tick where
/// it starts, a solid block while it runs. A fast tier's block is short, so a
/// long job on H200 can queue for hours and still cross the line first, while
/// a ten-minute job is done on L4 before H200 has started.
struct RouterRacePlate: View {
    let race: RouterRace
    let palette: AppPalette
    /// The lane the pointer is on, or the pinned one.
    var focus: String?
    var pinned: String?
    var onHover: (_ lane: String, _ inside: Bool) -> Void = { _, _ in }
    var onPin: (_ lane: String) -> Void = { _ in }

    var body: some View {
        VStack(spacing: 0) {
            Canvas { context, size in
                Drawing(race: race, palette: palette, focus: focus, pinned: pinned, size: size).draw(&context)
            }
            .frame(height: RouterRaceMetrics.plotHeight(lanes: race.lanes.count))
            .accessibilityHidden(true)
            .overlay(alignment: .top) {
                VStack(spacing: 0) {
                    Color.clear.frame(height: RouterRaceMetrics.axisHeight).accessibilityHidden(true)
                    ForEach(race.lanes) { lane in
                        Button {
                            onPin(lane.id)
                        } label: {
                            Color.clear
                                .frame(height: RouterRaceMetrics.laneHeight)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { onHover(lane.id, $0) }
                        .accessibilityLabel(Self.summary(lane, raceK: race.raceK))
                        .accessibilityAddTraits(pinned == lane.id ? .isSelected : [])
                    }
                }
            }
            if let winner = race.winner {
                RouterRaceFoot(rule: race.rule, winner: winner) {
                    Text("\(winner.name) done \(DurationText.precise(winner.finish))")
                        .font(palette.text(8.5, weight: .bold))
                        .tracking(0.3)
                        .foregroundStyle(palette.accent)
                    RouterRaceKey(race: race, palette: palette)
                }
                .lineLimit(1)
                .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Route race, \(race.lanes.count) tiers")
    }

    static func summary(_ lane: RouterRace.Lane, raceK: Int) -> String {
        var parts = ["Rank \(lane.rank), \(RouterText.profile(lane.candidate.gpuProfile))"]
        parts.append(lane.startsNow ? "starts now" : "waits \(DurationText.precise(lane.start))")
        parts.append("runs \(DurationText.precise(lane.candidate.computeSeconds))")
        parts.append("done in \(DurationText.precise(lane.finish))")
        if lane.candidate.penaltySeconds > 0 { parts.append("penalty \(DurationText.precise(lane.candidate.penaltySeconds))") }
        if let gap = lane.gaps.first {
            parts.append("\(DurationText.precise(gap.seconds)) \(gap.sliceOnly ? "slice" : "gap")\(gap.node.map { " on \($0)" } ?? "")")
        }
        if lane.candidate.quotaThrottled { parts.append("held by quota") }
        if raceK > 1, lane.isRacer { parts.append("in the hedge race") }
        return parts.joined(separator: ", ")
    }

    /// One frame of the plate. Everything is positioned from the time rule, so
    /// the picture and the numbers cannot disagree.
    private struct Drawing {
        let race: RouterRace
        let palette: AppPalette
        let focus: String?
        let pinned: String?
        let size: CGSize

        private var x0: CGFloat { RouterRaceMetrics.gutter }
        private var x1: CGFloat { size.width - RouterRaceMetrics.trailing }
        private var lanesTop: CGFloat { RouterRaceMetrics.axisHeight }
        private var lanesBottom: CGFloat { lanesTop + CGFloat(race.lanes.count) * RouterRaceMetrics.laneHeight }

        private func x(_ seconds: Double) -> CGFloat {
            RouterRaceMetrics.x(seconds, rule: race.rule, width: size.width)
        }

        private func midY(_ index: Int) -> CGFloat {
            lanesTop + (CGFloat(index) + 0.5) * RouterRaceMetrics.laneHeight
        }

        private func line(_ context: GraphicsContext, _ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat,
                          _ ink: Color, _ width: CGFloat, dash: [CGFloat] = []) {
            drawAtlasLine(context, from: .init(x: x0, y: y0), to: .init(x: x1, y: y1), ink: ink, width: width, dash: dash)
        }

        private func label(_ text: String, size: CGFloat, weight: Font.Weight, color: Color, tracking: CGFloat = 0) -> Text {
            Text(text).font(palette.text(size, weight: weight)).tracking(tracking).foregroundStyle(color)
        }

        func draw(_ context: inout GraphicsContext) {
            guard x1 - x0 > 40 else { return }
            drawAxis(&context)
            for (index, lane) in race.lanes.enumerated() { drawLane(&context, lane, index: index) }
            drawRace(&context)
            drawFinish(&context)
        }

        // MARK: Axis

        private func drawAxis(_ context: inout GraphicsContext) {
            let base = lanesTop - 0.5
            line(context, x0, base, x1, base, palette.secondary.opacity(0.7), 1)
            var lastTick = -CGFloat.infinity
            var lastLabelEdge = -CGFloat.infinity
            for tick in race.rule.ticks {
                let position = x(tick.seconds)
                guard let title = tick.label else {
                    guard position - lastTick >= 3 else { continue }
                    lastTick = position
                    line(context, position, base - 2.5, position, base, palette.tertiary, 0.6)
                    continue
                }
                lastTick = position
                let isNow = tick.seconds == 0
                line(context, position, base - 5, position, base, palette.secondary, isNow ? 1.2 : 0.8)
                line(context, position, lanesTop, position, lanesBottom,
                     isNow ? palette.secondary.opacity(0.75) : palette.divider.opacity(0.8), isNow ? 0.8 : 0.5)
                let text = context.resolve(label(
                    title, size: 8.5, weight: isNow ? .bold : .medium,
                    color: isNow ? palette.primary : palette.tertiary, tracking: 0.4
                ))
                let width = text.measure(in: CGSize(width: 80, height: 20)).width
                let left = isNow ? position - 1 : min(position - width / 2, size.width - 2 - width)
                guard left >= lastLabelEdge + 7 else { continue }
                lastLabelEdge = left + width
                context.draw(text, at: CGPoint(x: left, y: base - 7), anchor: .bottomLeading)
            }
        }

        // MARK: Lane

        private func drawLane(_ context: inout GraphicsContext, _ lane: RouterRace.Lane, index: Int) {
            let mid = midY(index)
            let top = mid - RouterRaceMetrics.laneHeight / 2
            let presence = lane.isRacer ? 1.0 : 0.58
            let candidate = lane.candidate

            if focus == lane.id {
                context.fill(
                    Path(CGRect(x: 0, y: top, width: size.width, height: RouterRaceMetrics.laneHeight)),
                    with: .color(palette.elevated)
                )
            }
            if pinned == lane.id {
                context.fill(Path(CGRect(x: 0, y: top + 4, width: 2, height: RouterRaceMetrics.laneHeight - 8)), with: .color(palette.accent))
            }
            let baseline = top + RouterRaceMetrics.laneHeight - 0.25
            line(context, 0, baseline, size.width, baseline, palette.divider.opacity(0.6), 0.5)

            // Gutter: rank, tier, and how fast the tier runs this job.
            context.draw(
                Text("\(lane.rank)").font(palette.display(16, weight: .bold))
                    .foregroundStyle(lane.rank == 1 ? palette.accent : palette.tertiary.opacity(lane.isRacer ? 1 : 0.8)),
                at: CGPoint(x: 26, y: mid), anchor: .center
            )
            context.draw(
                label(lane.name, size: 11.5, weight: .semibold, color: palette.primary.opacity(lane.isRacer ? 1 : 0.7)),
                at: CGPoint(x: 38, y: mid - 5.5), anchor: .leading
            )
            let note: (String, Color) = if candidate.quotaThrottled {
                ("QUOTA", palette.status(.busy))
            } else {
                (lane.speed.map { "\(RouterText.speed($0)) SPEED" } ?? "", palette.tertiary)
            }
            context.draw(
                label(note.0, size: 8, weight: .semibold, color: note.1.opacity(presence), tracking: 0.5),
                at: CGPoint(x: 38, y: mid + 6.5), anchor: .leading
            )

            let start = x(lane.start)
            let finish = RouterRaceMetrics.finishX(lane, rule: race.rule, width: size.width)
            let scored = max(finish, x(lane.scoredEnd))
            let gap = lane.gaps.first
            let gapEnd = gap.map { max(x0 + 8, x($0.seconds)) }

            // Wait: architectural hatching, the drafting convention for "not yet built".
            let hatchFrom = min(start, gapEnd ?? x0)
            if start - hatchFrom > 1 {
                let band = CGRect(x: hatchFrom, y: mid - 4.5, width: start - hatchFrom, height: 9)
                let ink = (candidate.quotaThrottled ? palette.status(.busy) : palette.secondary).opacity(0.62 * presence)
                // A quota hold is not a queue that drains: cross-hatched shut.
                drawAtlasHatch(context, in: band, step: 4, ink: ink, lineWidth: 0.7, crossed: candidate.quotaThrottled)
                for y in [band.minY, band.maxY] { line(context, band.minX, y, band.maxX, y, ink.opacity(0.7), 0.5) }
            } else {
                line(context, x0, mid, start, mid, palette.divider, 0.5)
            }

            // Uncertainty: where the start tick may really land.
            if let whisker = lane.whisker {
                let y = mid + 11
                let low = x(whisker.lowerBound), high = min(finish, x(whisker.upperBound))
                let ink = palette.secondary.opacity(0.85 * presence)
                line(context, low, y, high, y, ink, 0.7)
                // Cut at the finish, the far end stays open: the start may fall later still.
                for end in lane.whiskerIsOpen ? [low] : [low, high] { line(context, end, y - 1.5, end, y + 1.5, ink, 0.7) }
            }

            // Backfill: an idle gap cut out of the wait, open until a queued peer's start.
            if let gap, let gapEnd {
                let tint = palette.status(.idle)
                let frame = CGRect(x: x0 + 0.5, y: mid - 7.5, width: gapEnd - x0 - 0.5, height: 15)
                context.fill(Path(frame), with: .color(tint.opacity(0.17)))
                context.stroke(
                    Path(frame), with: .color(tint.opacity(presence)),
                    style: StrokeStyle(lineWidth: 1, dash: gap.sliceOnly ? [3, 2] : [])
                )
                // The peer whose scheduled start closes the gap.
                var marker = Path()
                marker.move(to: CGPoint(x: gapEnd, y: mid - 11.5))
                marker.addLine(to: CGPoint(x: gapEnd + 3.5, y: mid - 8))
                marker.addLine(to: CGPoint(x: gapEnd, y: mid - 4.5))
                marker.addLine(to: CGPoint(x: gapEnd - 3.5, y: mid - 8))
                marker.closeSubpath()
                context.fill(marker, with: .color(palette.surface))
                context.stroke(marker, with: .color(palette.primary.opacity(presence)), lineWidth: 0.9)
            }

            // Compute: one pigment for every tier, laid on denser the faster the tier runs.
            let density = min(1, max(0.42, 0.34 + 0.33 * (lane.speed ?? 1)))
            let block = CGRect(x: start, y: mid - 6, width: finish - start, height: 12)
            context.fill(Path(block), with: .color(palette.gpu.opacity(density * (lane.isRacer ? 1 : 0.66))))
            line(context, start, mid - 9.5, start, mid + 9.5, palette.primary.opacity(lane.isRacer ? 1 : 0.65), 1.2)

            // Penalty: friction the router ranks by for fragmenting a node or delaying peers.
            // Not clock time, so it trails under the block's foot and leaves the finish where it is.
            if scored - finish >= 2 {
                let ink = palette.status(.drain).opacity(0.9 * presence)
                context.fill(Path(CGRect(x: finish, y: mid + 6.5, width: scored - finish, height: 2.5)), with: .color(ink))
                line(context, scored, mid + 5.5, scored, mid + 10, ink, 0.8)
            }

            // The finish, labelled where the block ends; a job that runs inside its gap clears the gap first.
            let inGap = gapEnd.map { lane.startsNow && $0 > finish } ?? false
            let after = inGap ? (gapEnd ?? finish) + 3 : finish
            let total = context.resolve(label(
                DurationText.precise(lane.finish), size: 9.5, weight: lane.rank == 1 ? .bold : .semibold,
                color: lane.rank == 1 ? palette.primary : palette.secondary.opacity(lane.isRacer ? 1 : 0.8)
            ))
            let width = total.measure(in: CGSize(width: 120, height: 20)).width
            var labelEnd: CGFloat?
            if after + 5 + width <= size.width - 2 {
                context.draw(total, at: CGPoint(x: after + 5, y: mid), anchor: .leading)
                labelEnd = after + 5 + width
            } else if start - 6 - width >= (gapEnd ?? x0) + 4 {
                // No room past the block: set it on a cleared patch of the hatching.
                let patch = CGRect(x: start - 9 - width, y: mid - 6, width: width + 6, height: 12)
                context.fill(Path(patch), with: .color(focus == lane.id ? palette.elevated : palette.surface))
                context.draw(total, at: CGPoint(x: start - 6, y: mid), anchor: .trailing)
            } else {
                context.draw(total, at: CGPoint(x: size.width - 2, y: mid - 11), anchor: .trailing)
            }

            // The gap, named: inside its frame while the job queues behind it, after the finish when the job fills it.
            if let gap, let gapEnd {
                let room: (from: CGFloat, to: CGFloat)? = if inGap {
                    labelEnd.map { ($0 + 8, size.width - 2) }
                } else if lane.startsNow {
                    nil
                } else {
                    (x0 + 5, gapEnd - 5)
                }
                let node = (gap.node ?? "gap") + (lane.gaps.count > 1 ? " +\(lane.gaps.count - 1)" : "")
                let names = ["\(node) \(gap.sliceOnly ? "slice" : "idle") \(DurationText.precise(gap.seconds))", node]
                if let room {
                    for name in names {
                        let text = context.resolve(label(
                            name, size: 8.5, weight: .bold, color: palette.status(.idle).opacity(presence), tracking: 0.2
                        ))
                        guard room.from + text.measure(in: CGSize(width: 200, height: 20)).width <= room.to else { continue }
                        context.draw(text, at: CGPoint(x: room.from, y: mid), anchor: .leading)
                        break
                    }
                }
            }
        }

        // MARK: Hedge race

        private func drawRace(_ context: inout GraphicsContext) {
            guard race.raceK > 1, let gun = race.gunSeconds else { return }
            let racers = race.lanes.indices.filter { race.lanes[$0].isRacer }
            // One bracket per unbroken run of racers: a tier held by quota stands outside it.
            var runs: [ClosedRange<Int>] = []
            for index in racers {
                if let last = runs.last, last.upperBound == index - 1 {
                    runs[runs.count - 1] = last.lowerBound...index
                } else {
                    runs.append(index...index)
                }
            }
            let inset = RouterRaceMetrics.laneHeight / 2 - 5
            for (order, run) in runs.enumerated() {
                let top = midY(run.lowerBound) - inset
                let bottom = midY(run.upperBound) + inset
                var bracket = Path()
                bracket.move(to: CGPoint(x: 15, y: top))
                bracket.addLine(to: CGPoint(x: 11, y: top))
                bracket.addLine(to: CGPoint(x: 11, y: bottom))
                bracket.addLine(to: CGPoint(x: 15, y: bottom))
                context.stroke(bracket, with: .color(palette.primary), lineWidth: 1)
                guard order == 0, run.count > 1 else { continue }
                var turned = context
                turned.translateBy(x: 5, y: (top + bottom) / 2)
                turned.rotate(by: .degrees(-90))
                turned.draw(
                    label("RACE", size: 7.5, weight: .bold, color: palette.secondary, tracking: 1.2),
                    at: .zero, anchor: .center
                )
            }

            // The starting gun: the first racer to start keeps the lease, the rest are struck.
            let position = x(gun)
            if position - x0 >= 1, let last = racers.last {
                line(context, position, lanesTop + 2, position, midY(last) + inset + 3, palette.primary, 0.9, dash: [2, 2])
            }
            // A gun fired now would bury its strikes in the NOW rule; they stand just clear of it.
            let strikeAt = max(position, x0 + 5)
            for index in racers {
                let lane = race.lanes[index]
                let mid = midY(index)
                if lane.start <= gun {
                    var flag = Path()
                    flag.move(to: CGPoint(x: position, y: mid - 14))
                    flag.addLine(to: CGPoint(x: position + 6, y: mid - 11.5))
                    flag.addLine(to: CGPoint(x: position, y: mid - 9))
                    flag.closeSubpath()
                    context.fill(flag, with: .color(palette.primary))
                } else {
                    var strike = Path()
                    for direction in [CGFloat(1), -1] {
                        strike.move(to: CGPoint(x: strikeAt - 3, y: mid - 3 * direction))
                        strike.addLine(to: CGPoint(x: strikeAt + 3, y: mid + 3 * direction))
                    }
                    context.stroke(strike, with: .color(focus == lane.id ? palette.elevated : palette.surface), lineWidth: 3.6)
                    context.stroke(strike, with: .color(palette.primary), lineWidth: 1.3)
                }
            }
        }

        // MARK: Finish line

        private func drawFinish(_ context: inout GraphicsContext) {
            guard let winner = race.winner else { return }
            let position = RouterRaceMetrics.finishX(winner, rule: race.rule, width: size.width)
            line(context, position, lanesTop - 5, position, size.height, palette.accent, 1)
            var pennant = Path()
            pennant.move(to: CGPoint(x: position - 3.5, y: lanesTop - 5.5))
            pennant.addLine(to: CGPoint(x: position + 3.5, y: lanesTop - 5.5))
            pennant.addLine(to: CGPoint(x: position, y: lanesTop))
            pennant.closeSubpath()
            context.fill(pennant, with: .color(palette.accent))
        }
    }
}

/// The plate's foot. The finish label rides the finish line; the key takes
/// whichever end of the line the label leaves clear, or a line of its own.
private struct RouterRaceFoot: Layout {
    let rule: RouterTimeRule
    let winner: RouterRace.Lane

    private static let line: CGFloat = 14
    /// Air kept between the label and the key.
    private static let clearance: CGFloat = 8

    private struct Arrangement {
        let label: CGFloat
        let key: CGFloat
        var keyDrops = false
    }

    private func arrange(width: CGFloat, label: CGFloat, key: CGFloat) -> Arrangement {
        let finish = RouterRaceMetrics.finishX(winner, rule: rule, width: width)
        let after = finish + 5, before = finish - 5 - label
        // The label reads after the line where it fits, before it otherwise.
        let sides = [after + label <= width - 2 ? after : nil, before >= 2 ? before : nil].compactMap { $0 }
        let ends = [width - RouterRaceMetrics.trailing - key, RouterRaceMetrics.gutter]
            .filter { $0 >= 2 && $0 + key <= width - 2 }
        for side in sides {
            let taken = (side - Self.clearance)...(side + label + Self.clearance)
            if let end = ends.first(where: { !taken.overlaps($0...($0 + key)) }) {
                return Arrangement(label: side, key: end)
            }
        }
        return Arrangement(
            label: sides.first ?? max(2, min(after, width - 2 - label)),
            key: max(2, width - RouterRaceMetrics.trailing - key), keyDrops: true
        )
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> Arrangement? {
        guard subviews.count == 2, width.isFinite, width > 0 else { return nil }
        return arrange(
            width: width, label: subviews[0].sizeThatFits(.unspecified).width, key: subviews[1].sizeThatFits(.unspecified).width
        )
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        let drops = arrange(width: width, subviews: subviews)?.keyDrops ?? false
        return CGSize(width: width, height: drops ? Self.line * 2 - 1 : Self.line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let plan = arrange(width: bounds.width, subviews: subviews) else { return }
        let first = bounds.minY + Self.line / 2 + 1
        subviews[0].place(at: CGPoint(x: bounds.minX + plan.label, y: first), anchor: .leading, proposal: .unspecified)
        subviews[1].place(
            at: CGPoint(x: bounds.minX + plan.key, y: plan.keyDrops ? first + Self.line - 1 : first),
            anchor: .leading, proposal: .unspecified
        )
    }
}

/// A drafting key for the marks in use on the plate.
private struct RouterRaceKey: View {
    let marks: [RouterRaceMarks.Mark]
    let palette: AppPalette

    init(race: RouterRace, palette: AppPalette) {
        var marks: [RouterRaceMarks.Mark] = [.wait, .run]
        if race.lanes.contains(where: { $0.scoredEnd - $0.finish > 0 }) { marks.append(.penalty) }
        // Only a lane's leading gap is drawn, so only it is keyed.
        if race.lanes.contains(where: { $0.gaps.first?.sliceOnly == false }) { marks.append(.gap) }
        if race.lanes.contains(where: { $0.gaps.first?.sliceOnly == true }) { marks.append(.slice) }
        self.marks = marks
        self.palette = palette
    }

    var body: some View {
        HStack(spacing: 9) {
            ForEach(marks, id: \.self) { mark in
                HStack(spacing: 3) {
                    Canvas { context, size in
                        RouterRaceMarks.swatch(mark, &context, in: CGRect(origin: .zero, size: size), palette: palette)
                    }
                    .frame(width: 10, height: 6)
                    Text(mark.rawValue)
                        .font(palette.text(8.5, weight: .medium))
                        .foregroundStyle(palette.tertiary)
                }
            }
        }
        .fixedSize()
    }
}

/// The plate's marks, shared by the lanes and the key that names them.
private enum RouterRaceMarks {
    enum Mark: String {
        case wait, run, penalty
        case gap = "idle gap"
        case slice
    }

    static func swatch(_ mark: Mark, _ context: inout GraphicsContext, in rect: CGRect, palette: AppPalette) {
        switch mark {
        case .wait:
            drawAtlasHatch(context, in: rect, step: 3, ink: palette.secondary.opacity(0.7), lineWidth: 0.7)
        case .run:
            context.fill(Path(rect), with: .color(palette.gpu.opacity(0.85)))
        case .penalty:
            let ink = palette.status(.drain)
            context.fill(Path(CGRect(x: rect.minX, y: rect.midY - 1.25, width: rect.width - 0.4, height: 2.5)), with: .color(ink))
            context.fill(Path(CGRect(x: rect.maxX - 0.8, y: rect.minY, width: 0.8, height: rect.height)), with: .color(ink))
        case .gap, .slice:
            context.fill(Path(rect), with: .color(palette.status(.idle).opacity(0.17)))
            context.stroke(
                Path(rect.insetBy(dx: 0.5, dy: 0.5)), with: .color(palette.status(.idle)),
                style: StrokeStyle(lineWidth: 0.9, dash: mark == .slice ? [2.5, 1.5] : [])
            )
        }
    }
}

/// The plate's fixed measures, shared by the drawing and the foot beneath it.
enum RouterRaceMetrics {
    static let axisHeight: CGFloat = 21
    static let laneHeight: CGFloat = 28
    /// The finish line's tail below the last lane.
    static let tail: CGFloat = 3
    static let gutter: CGFloat = 94
    /// Clears the last axis label, which centres on the horizon.
    static let trailing: CGFloat = 16

    static func plotHeight(lanes: Int) -> CGFloat {
        axisHeight + CGFloat(lanes) * laneHeight + tail
    }

    /// Where a moment falls across a plate `width` wide.
    static func x(_ seconds: Double, rule: RouterTimeRule, width: CGFloat) -> CGFloat {
        gutter + (width - trailing - gutter) * rule.position(seconds)
    }

    /// Where a lane's block ends; the briefest run still shows a sliver.
    static func finishX(_ lane: RouterRace.Lane, rule: RouterTimeRule, width: CGFloat) -> CGFloat {
        max(x(lane.start, rule: rule, width: width) + 3, x(lane.finish, rule: rule, width: width))
    }
}

/// The panel owns reads; this drawer only edits the question and displays its answer.
struct RouterView: View {
    let store: RouterStore
    let socketPath: String?
    let sourceName: String
    let now: Date
    let palette: AppPalette
    @Bindable var preferences: AppPreferences
    let onUseHub: () -> Void
    let onRetry: () -> Void
    @State private var hoveredLane: String? = nil
    @State private var pinnedLane: String? = nil

    var body: some View {
        if socketPath != nil {
            VStack(spacing: 0) {
                dials
                Hairline(palette: palette)
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(spacing: 0) {
                            ranking
                            ledger.id("ledger")
                        }
                        .padding(.bottom, 8)
                    }
                    .onChange(of: preferences.routerShowsLedger) { _, open in
                        if open { Task { @MainActor in scroll.scrollTo("ledger", anchor: .bottom) } }
                    }
                }
            }
        } else {
            message("The router lives in the local hub",
                    detail: "Smart Router rankings, retained leases and the coordination board are read from mleh-hub's local socket. This panel is reading \(sourceName).") {
                HStack(spacing: 8) {
                    action("Use local hub", run: onUseHub).help("Switch the data source to mleh-hub's local socket")
                    SettingsLink { palette.caption("Open Settings…", size: 12).padding(.horizontal, 10).frame(height: 26) }
                        .buttonStyle(AtlasButtonStyle(palette: palette))
                }
            }
            .frame(maxHeight: .infinity)
        }
    }

    private var dials: some View {
        HStack(spacing: 0) {
            dial("VRAM", RouterQuery.vramOptions, $preferences.routerMinVRAMGB, width: 62, hint: "Least VRAM per GPU") { "\($0)G" }
            dial("Run time", RouterQuery.durationOptions, $preferences.routerDurationMinutes, width: 80,
                 hint: "How long the job runs on the baseline GPU") { DurationText.precise(Double($0) * 60) }
            dial("GPUs", RouterQuery.gpuOptions, $preferences.routerGPUs, width: 56, hint: "GPUs on one node") { "×\($0)" }
            dial("Role", RouterQuery.Role.allCases, $preferences.routerRole, width: 60, hint: "Eval jobs prefer the small tiers", name: \.title)
            dial("Host RAM", RouterQuery.hostMemoryOptions.map { $0 ?? 0 }, $preferences.routerHostMemoryGB, width: 76,
                 hint: "Host memory; Auto takes each profile's default") { $0 > 0 ? "\($0)G" : "Auto" }
            dial("Checkpoint", [false, true], $preferences.routerCheckpointable,
                 hint: "A checkpointable job may run in idle gaps of \(RouterQuery.sliceMinutes) minutes or more") {
                $0 ? "≥\(RouterQuery.sliceMinutes)m" : "Off"
            }
        }
        .frame(height: 48).padding(.horizontal, panelInset - 8)
    }

    private func dial<Value: Hashable>(_ title: String, _ options: [Value], _ selection: Binding<Value>,
                                       width: CGFloat? = nil, hint: String, name: @escaping (Value) -> String) -> some View {
        HStack(spacing: 0) {
            RouterDial(title: title, options: options, selection: selection, palette: palette, hint: hint, name: name)
                .frame(width: width)
            if width != nil { Hairline(palette: palette, vertical: true) }
        }
    }

    @ViewBuilder private var ranking: some View {
        let query = preferences.routerQuery
        let current = store.routedQuery ?? query
        if let routing = store.routing {
            if let error = store.routerError {
                notice("\(error) Showing the last ranking.", status: .busy, retry: true).background(palette.elevated)
            }
            let race = RouterRace(estimate: routing.estimate, query: current)
            if let pick = race.winner {
                let pinned = race.lanes.first { $0.id == pinnedLane }
                let lane = pinned ?? race.lanes.first { $0.id == hoveredLane } ?? pick
                VStack(alignment: .leading, spacing: 2) {
                    verdict(race, pick: pick)
                    RouterRacePlate(race: race, palette: palette, focus: hoveredLane ?? pinnedLane, pinned: pinnedLane,
                                   onHover: { id, inside in
                                       if inside { hoveredLane = id } else if hoveredLane == id { hoveredLane = nil }
                                   }, onPin: pin).padding(.top, 4)
                    laneDetail(lane, open: pinned != nil)
                }
                .opacity(store.routedQuery == query ? 1 : 0.5)
                command(query)
            } else {
                let unranked = routing.estimate.unqualifiedGRES.map { RouterText.profile($0.gpuProfile, short: true) }
                let missing = unranked.isEmpty ? "" : " The router has not qualified \(unranked.joined(separator: ", ")), so it is never ranked."
                let size = current.gpus == 1 ? "on one GPU" : "across \(current.gpus) GPUs"
                message("No qualified profile fits \(current.minVRAMGB)G \(size)",
                        detail: "Lower the VRAM or the GPU count to see a route." + missing) { EmptyView() }
            }
        } else if let error = store.routerError {
            message("The router is out of reach", detail: error) { retryButton }
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                palette.caption("Asking the router", size: 12)
            }
            .frame(maxWidth: .infinity, minHeight: 160)
        }
    }

    private func pin(_ id: String) { pinnedLane = pinnedLane == id ? nil : id }

    private var retryButton: some View {
        action("Retry", color: palette.accent, run: onRetry).help("Refresh the router ranking and ledger")
    }

    private func action(_ title: String, color: Color? = nil, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Text(title).font(palette.text(12, weight: .medium)).foregroundStyle(color ?? palette.primary)
                .padding(.horizontal, 10).frame(height: 26)
                .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(palette.divider) }
        }
        .buttonStyle(AtlasButtonStyle(palette: palette)).fixedSize()
    }

    private func message<Actions: View>(_ title: String, detail: String, @ViewBuilder actions: () -> Actions) -> some View {
        VStack(spacing: 6) {
            Text(title).font(palette.display(17))
            palette.caption(detail, size: 12).lineLimit(4)
            actions()
        }
        .multilineTextAlignment(.center).padding(.horizontal, 30).frame(maxWidth: .infinity, minHeight: 160)
    }

    private func verdict(_ race: RouterRace, pick: RouterRace.Lane) -> some View {
        let name = RouterText.profile(pick.candidate.gpuProfile)
        let total = DurationText.precise(pick.finish)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .bottom) {
                headline(race.raceK > 1 ? "Route to · race of \(race.raceK)" : "Route to", value: name, alignment: .leading)
                Spacer(minLength: 8)
                headline("Done in", value: total, alignment: .trailing)
            }
            .lineLimit(1)
            palette.caption(race.verdict, size: 11.5).lineLimit(1).minimumScaleFactor(0.85)
        }
        .padding(.horizontal, panelInset).padding(.top, 8)
        .accessibilityElement(children: .ignore).accessibilityLabel("Route to \(name), done in \(total). \(race.verdict)")
    }

    private func headline(_ label: String, value: String, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 0) {
            MicroLabel(label, palette: palette)
            Text(value).font(palette.display(25, weight: .bold))
        }
    }

    private func laneDetail(_ lane: RouterRace.Lane, open: Bool) -> some View {
        let candidate = lane.candidate
        let note = candidate.quotaThrottled ? candidate.quotaReason ?? "held by a scheduler quota"
            : candidate.softYieldRecommended ? "soft yield recommended" : nil
        let brief = joined([
            candidate.liveWaitSeconds.map { $0 < 60 ? "no queue now" : "queue \(DurationText.precise($0)) now" },
            candidate.histWaitSeconds.map { "typically \(DurationText.precise($0))" },
            candidate.uncertainty.map { "±\(RouterText.percent($0))" },
        ])
        return VStack(spacing: 0) {
            disclosure("\(lane.name) · \(candidate.status.rawValue)", open: open, height: 22, toggle: { pin(lane.id) }) {
                if let note {
                    palette.caption(note, size: 10.5, tint: palette.status(candidate.quotaThrottled ? .busy : .partial)).lineLimit(1)
                }
                Spacer(minLength: 6)
                if open { MicroLabel("Pinned", palette: palette) }
                else if note == nil { palette.caption(brief, size: 10.5, tint: palette.tertiary).lineLimit(1) }
            }
            .accessibilityLabel(joined([lane.name, candidate.status.rawValue.lowercased(), note, brief], separator: ", "))
            if open { laneFigures(lane) }
        }
    }

    private func disclosure<Detail: View>(_ title: String, open: Bool, height: CGFloat, toggle: @escaping () -> Void,
                                          @ViewBuilder detail: () -> Detail) -> some View {
        Button(action: toggle) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(palette.tertiary).rotationEffect(.degrees(open ? 90 : 0))
                MicroLabel(title, palette: palette, color: palette.secondary).layoutPriority(1)
                detail()
            }
            .padding(.horizontal, panelInset).frame(height: height)
        }
        .buttonStyle(AtlasButtonStyle(palette: palette)).accessibilityHint(open ? "Collapse" : "Expand")
    }

    private func laneFigures(_ lane: RouterRace.Lane) -> some View {
        let c = lane.candidate
        let free = joined([c.freeGPUs.map(String.init), c.largestFreeNodeGPUs.flatMap { most in
            c.maxNodeGPUs.map { "freest node \(most) of \($0)" }
        }])
        let penalty = joined([c.fragmentationPenaltySeconds > 0 ? "fragmenting \(DurationText.precise(c.fragmentationPenaltySeconds))" : nil,
                              c.peerImpactPenaltySeconds > 0 ? "peers \(DurationText.precise(c.peerImpactPenaltySeconds))" : nil])
        let gap = lane.gaps.first.map { "\($0.node ?? "node") \(DurationText.precise($0.seconds))\($0.sliceOnly ? " slice" : "")" }
        return VStack(spacing: 0) {
            Hairline(palette: palette)
            HStack(alignment: .top, spacing: 16) {
                figures([
                    ("Queue now", c.liveWaitSeconds.map(DurationText.precise)),
                    ("Typical", joined([c.histWaitSeconds.map(DurationText.precise), c.uncertainty.map { "±\(RouterText.percent($0))" }], separator: " ")),
                    ("History", joined([c.observations.map { "\($0.formatted()) jobs" }, c.priorWeight.map { "\(RouterText.percent($0)) weight" }])),
                    ("Walltime", c.recommendedWalltimeSeconds.map(DurationText.precise)),
                ], width: 78)
                figures([
                    ("Free GPUs", free), ("Pending", "\(c.ownPending ?? 0) yours · \(c.otherPending ?? 0) peers"),
                    ("Penalty", penalty.isEmpty ? "none" : penalty), ("Idle gap", gap ?? "none"),
                ], width: 66)
            }
            .padding(.vertical, 3)
            Hairline(palette: palette)
        }
        .padding(.horizontal, panelInset).accessibilityElement(children: .combine)
    }

    private func figures(_ rows: [(String, String?)], width: CGFloat) -> some View {
        VStack(spacing: 0) {
            ForEach(rows.indices, id: \.self) { index in
                let (title, value) = rows[index]
                HStack(spacing: 6) {
                    MicroLabel(title, palette: palette).frame(width: width, alignment: .leading)
                    palette.caption(value.flatMap { $0.isEmpty ? nil : $0 } ?? "—", size: 10.5)
                        .lineLimit(1).minimumScaleFactor(0.85)
                    Spacer(minLength: 0)
                }
                .frame(height: 15)
            }
        }
    }

    private func command(_ query: RouterQuery) -> some View {
        let command = query.cliCommand
        return HStack(spacing: 6) {
            Text(query.cliLines(width: 58)).font(.system(size: 9.5, design: .monospaced)).foregroundStyle(palette.secondary)
                .lineLimit(3).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            AtlasCopyButton(command: command, accessibilityTitle: "Copy acquire command", palette: palette) { copied in
                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                    .font(palette.text(11, weight: .medium)).foregroundStyle(copied ? palette.status(.idle) : palette.primary)
                    .frame(width: 63, height: 24)
            }
            .id(command).help("Copy the command that acquires this lease")
        }
        .padding(.leading, 9).padding(.trailing, 4).padding(.vertical, 5)
        .background(palette.background, in: .rect(cornerRadius: 4))
        .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(palette.divider) }
        .padding(.horizontal, panelInset).padding(.vertical, 7)
    }

    private var ledger: some View {
        let rows = HarnessLeaseRow.rows(leases: store.leases, board: store.board)
        let agents = store.board?.agents ?? []
        let claims = store.board?.claims ?? []
        let open = preferences.routerShowsLedger
        let summary = joined([
            store.routing?.calibration.flatMap { $0.n > 0 ? $0.maeSeconds : nil }.map { "forecast ±\(DurationText.precise($0))" },
            store.hasLoadedHarness ? count(rows.count, "lease") : nil,
            agents.isEmpty ? nil : count(agents.count, "agent"), claims.isEmpty ? nil : count(claims.count, "claim"),
            store.routing?.observedAt.map { "seen \(DurationText.age(from: $0, to: now)) ago" },
        ])
        return VStack(spacing: 0) {
            Hairline(palette: palette).padding(.horizontal, panelInset)
            disclosure("Ledger", open: open, height: 28, toggle: { preferences.routerShowsLedger.toggle() }) {
                Spacer(minLength: 8)
                palette.caption(summary).lineLimit(1)
            }
            .accessibilityLabel("Ledger: \(summary)")
            if open {
                if let routing = store.routing {
                    calibrationRow(routing)
                    if store.hasLoadedHarness || store.harnessError != nil { Hairline(palette: palette).padding(.horizontal, panelInset) }
                }
                if let error = store.harnessError {
                    notice(error + (rows.isEmpty ? "" : " Showing the last reading."), status: .busy, retry: true)
                }
                if store.hasLoadedHarness {
                    if rows.isEmpty, store.harnessError == nil {
                        notice(store.leases == nil && store.board == nil ? "This hub publishes no lease registry or board." : "No retained leases.",
                               status: .unknown)
                    }
                    ForEach(rows, content: leaseRow)
                    ForEach(agents) { agent in
                        boardRow("agent", title: agent.id, detail: joined([agent.client, agent.project, agent.summary]), trailing: agent.status ?? "")
                    }
                    ForEach(claims) { claim in
                        boardRow("claim", title: claim.title ?? claim.id, detail: joined([claim.project, claim.owner]),
                                 trailing: claim.jobID.map { "#\($0)" } ?? claim.status ?? "").help(joined([claim.id, claim.leaseID]))
                    }
                }
            }
        }
    }

    private func count(_ count: Int, _ noun: String) -> String { "\(count) \(noun)\(count == 1 ? "" : "s")" }
    private func joined(_ parts: [String?], separator: String = " · ") -> String { parts.compactMap { $0 }.joined(separator: separator) }

    private func ledgerRow<Fields: View>(_ kind: String, @ViewBuilder fields: () -> Fields) -> some View {
        HStack(spacing: 8) {
            Text(kind).font(.system(size: 10, design: .monospaced)).foregroundStyle(palette.tertiary)
                .frame(width: 50, alignment: .leading)
            fields()
        }
        .font(palette.text(11.5)).foregroundStyle(palette.secondary).lineLimit(1)
        .padding(.horizontal, panelInset).frame(height: 24).accessibilityElement(children: .combine)
    }

    private func calibrationRow(_ routing: RouterState) -> some View {
        ledgerRow("forecast") {
            if let c = routing.calibration, c.n > 0 {
                let figures = joined(["n \(c.n.formatted())", c.maeSeconds.map { "MAE \(DurationText.precise($0))" },
                                      c.biasSeconds.map { "bias \(DurationText.signed($0))" },
                                      c.within5mRate.map { "≤5m \(RouterText.percent($0))" },
                                      c.within2xRate.map { "≤2× \(RouterText.percent($0))" }])
                Text(figures).font(.system(size: 10.5, design: .monospaced)).minimumScaleFactor(0.85)
            } else {
                Text("Awaiting the first calibrated acquisition")
            }
            Spacer(minLength: 0)
            if let samples = routing.observations { palette.caption("\(samples.formatted()) samples", tint: palette.tertiary) }
        }
    }

    private func notice(_ text: String, status: NodeStatus, retry: Bool = false) -> some View {
        HStack(spacing: 8) {
            PlotMark(color: palette.status(status))
            palette.caption(text, size: 11.5).lineLimit(2)
            Spacer(minLength: 0)
            if retry { retryButton }
        }
        .padding(.horizontal, panelInset).frame(minHeight: 24)
    }

    private func leaseRow(_ row: HarnessLeaseRow) -> some View {
        let status: NodeStatus = if row.isStale { .busy } else {
            switch row.state?.lowercased() {
            case "held", "active", "running": .idle
            case "acquiring", "pending", "submitted": .partial
            case "retiring", "retired", "draining": .drain
            default: .unknown
            }
        }
        let name = joined([row.profile.map { RouterText.profile($0, short: true) }, row.node])
        let expiry = row.isStale ? "stale" : row.expiresAt.map { DurationText.remaining(until: $0, now: now) }
            ?? row.timeLeft.map { "\($0) left" } ?? "—"
        return ledgerRow("lease") {
            Text(name.isEmpty ? "—" : name).font(palette.text(12, weight: .semibold)).foregroundStyle(palette.primary)
                .frame(width: 84, alignment: .leading)
            MicroLabel(row.isStale ? "stale" : row.state ?? "unknown", palette: palette, color: palette.status(status))
                .frame(width: 66, alignment: .leading)
            Text(row.occupancy ?? "").frame(maxWidth: .infinity, alignment: .leading)
            Text(row.jobID.map { "#\($0)" } ?? "").font(.system(size: 10.5, design: .monospaced)).frame(width: 58, alignment: .trailing)
            Text(expiry).foregroundStyle(row.isStale ? palette.status(.busy) : palette.secondary).frame(width: 70, alignment: .trailing)
        }
        .help(joined([row.label, row.owner.map { "held by \($0)" }, row.id]))
    }

    private func boardRow(_ kind: String, title: String, detail: String, trailing: String) -> some View {
        ledgerRow(kind) {
            Text(title).font(palette.text(12, weight: .medium)).foregroundStyle(palette.primary)
                .truncationMode(.middle).layoutPriority(1)
            Text(detail).frame(maxWidth: .infinity, alignment: .leading)
            Text(trailing).font(.system(size: 10.5, design: .monospaced))
        }
    }
}

private struct RouterDial<Value: Hashable>: View {
    let title: String
    let options: [Value]
    @Binding var selection: Value
    let palette: AppPalette
    let hint: String
    let name: (Value) -> String
    @State private var hovered = false
    @State private var scrubbing = false

    private let inset: CGFloat = 8
    private let margin: CGFloat = 3

    var body: some View {
        GeometryReader { proxy in
            VStack(alignment: .leading, spacing: 1) {
                MicroLabel(title, palette: palette)
                Text(name(selection)).font(palette.display(14, weight: .bold)).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                Canvas { context, size in
                    let base = size.height - 1
                    drawAtlasLine(context, from: .init(x: 0, y: base), to: .init(x: size.width, y: base), ink: palette.tertiary.opacity(0.7), width: 0.6)
                    for index in options.indices {
                        let x = margin + CGFloat(index) * (size.width - margin * 2) / CGFloat(max(1, options.count - 1))
                        if options[index] == selection {
                            context.fill(Path(roundedRect: CGRect(x: x - 2, y: 0, width: 4, height: size.height), cornerRadius: 1.2),
                                         with: .color(palette.accent))
                        } else {
                            drawAtlasLine(context, from: .init(x: x, y: base - 4), to: .init(x: x, y: base), ink: palette.secondary.opacity(0.8), width: 0.8)
                        }
                    }
                }
                .frame(height: 8)
            }
            .padding(.horizontal, inset).padding(.vertical, 6).frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
            .background(hovered || scrubbing ? palette.elevated : .clear).contentShape(Rectangle()).onHover { hovered = $0 }
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                if abs(value.translation.width) > 3 { scrubbing = true }
                if scrubbing { select(value.location.x, width: proxy.size.width) }
            }.onEnded { value in
                if !scrubbing {
                    if options.count == 2 { step(1, wraps: true) } else { select(value.location.x, width: proxy.size.width) }
                }
                scrubbing = false
            })
        }
        .accessibilityElement().accessibilityLabel(title).accessibilityValue(name(selection))
        .accessibilityAdjustableAction { step($0 == .increment ? 1 : -1) }.help(hint)
    }

    private func select(_ x: CGFloat, width: CGFloat) {
        let start = inset + margin
        let position = min(1, max(0, (x - start) / max(1, width - start * 2)))
        set(Int((position * CGFloat(options.count - 1)).rounded()))
    }

    private func step(_ delta: Int, wraps: Bool = false) {
        let next = (options.firstIndex(of: selection) ?? 0) + delta
        set(wraps ? (next + options.count) % options.count : min(max(0, next), options.count - 1))
    }

    private func set(_ index: Int) {
        if options[index] != selection { selection = options[index] }
    }
}
