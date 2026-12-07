import Foundation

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
        var parts = ["\(minVRAMGB)G", RouterText.duration(Double(durationMinutes) * 60)]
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
        guard let profile = values.text("gpu_profile") else {
            throw DecodingError.keyNotFound(HubKey("gpu_profile"), .init(
                codingPath: decoder.codingPath, debugDescription: "A router candidate needs its GPU profile."
            ))
        }
        gpuProfile = profile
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
        guard let profile = values.text("gpu_profile") else {
            throw DecodingError.keyNotFound(HubKey("gpu_profile"), .init(
                codingPath: decoder.codingPath, debugDescription: "An unqualified GRES record needs its GPU profile."
            ))
        }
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
    var isStale = false

    init(id: String, profile: String? = nil, state: String? = nil) {
        self.id = id
        self.profile = profile
        self.state = state
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: HubKey.self)
        guard let id = values.text("lease_id") else {
            throw DecodingError.keyNotFound(HubKey("lease_id"), .init(
                codingPath: decoder.codingPath, debugDescription: "A lease needs its id."
            ))
        }
        self.id = id
        profile = values.text("profile")
        node = values.text("current_node") ?? values.text("node_constraint")
        state = values.text("state")
        jobID = values.text("current_job_id")
        jobLabel = values.text("job_label")
        schedulerState = values.text("scheduler_state") ?? values.text("current_job_state")
        expiresAt = values.date("expires_at")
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
        guard let id = values.text("agent_id") else {
            throw DecodingError.keyNotFound(HubKey("agent_id"), .init(
                codingPath: decoder.codingPath, debugDescription: "A board agent needs its id."
            ))
        }
        self.id = id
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
        guard let id = values.text("task_id") else {
            throw DecodingError.keyNotFound(HubKey("task_id"), .init(
                codingPath: decoder.codingPath, debugDescription: "A board claim needs its task id."
            ))
        }
        self.id = id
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
        guard let id = values.text("lease_id") else {
            throw DecodingError.keyNotFound(HubKey("lease_id"), .init(
                codingPath: decoder.codingPath, debugDescription: "A board GPU row needs its lease id."
            ))
        }
        self.id = id
        let meta = values.child("board_meta")
        profile = values.text("profile")
        leaseState = values.text("lease_state")
        occupancy = values.text("occupancy")
        owner = values.text("owner") ?? meta?.text("owner_agent_id")
        sharingPolicy = values.text("sharing_policy") ?? meta?.text("sharing_policy")
        purpose = meta?.text("purpose")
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
                owner: seen?.owner, timeLeft: seen?.timeLeft, expiresAt: lease.expiresAt ?? seen?.expiresAt,
                isStale: lease.isStale
            )
        }
        for seen in board?.gpus ?? [] where boardRows[seen.id] != nil {
            rows.append(HarnessLeaseRow(
                id: seen.id, profile: seen.profile, node: seen.node, state: seen.leaseState,
                occupancy: seen.occupancy, jobID: seen.jobID, label: seen.purpose ?? seen.jobLabel,
                owner: seen.owner, timeLeft: seen.timeLeft, expiresAt: seen.expiresAt
            ))
        }
        return rows
    }
}

enum RouterText {
    /// Minute-exact durations: a 20-minute compute must not round into a 1.2 h wait.
    static func duration(_ seconds: Double) -> String {
        let total = Int(max(0, seconds).rounded())
        if total < 60 { return "\(total)s" }
        let minutes = Int((Double(total) / 60).rounded())
        if minutes < 60 { return "\(minutes)m" }
        if minutes < 24 * 60 {
            return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m"
        }
        let hours = Int((Double(minutes) / 60).rounded())
        return hours % 24 == 0 ? "\(hours / 24)d" : "\(hours / 24)d \(hours % 24)h"
    }

    static func signedDuration(_ seconds: Double) -> String {
        (seconds < 0 ? "−" : "+") + duration(abs(seconds))
    }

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

    /// `expires_at` as time remaining; an elapsed expiry reads as such.
    static func remaining(until expiry: Date, now: Date) -> String {
        let seconds = expiry.timeIntervalSince(now)
        return seconds <= 0 ? "expired" : "\(duration(seconds)) left"
    }
}
