import Foundation
import Observation
import SwiftUI

struct RouterQuery: Hashable, Sendable {
    enum Role: String, CaseIterable, Sendable {
        case train, eval
        var title: String { rawValue.capitalized }
    }
    static let vramOptions = [24, 40, 80, 120], durationOptions = [10, 30, 60, 180, 480]
    static let gpuOptions = [1, 2, 4], hostMemoryOptions = [0, 10, 32, 64], sliceMinutes = 20
    let minVRAMGB, durationMinutes, gpus: Int
    let role: Role, hostMemoryGB: Int?, checkpointable: Bool
    init(minVRAMGB: Int = 40, durationMinutes: Int = 30, role: Role = .train, gpus: Int = 1,
         hostMemoryGB: Int? = nil, checkpointable: Bool = false) {
        (self.minVRAMGB, self.durationMinutes, self.gpus) = (max(1, minVRAMGB), max(1, durationMinutes), max(1, gpus))
        (self.role, self.checkpointable) = (role, checkpointable)
        self.hostMemoryGB = hostMemoryGB.flatMap { $0 > 0 ? $0 : nil }
    }
    var endpoint: String {
        var path = "/v1/router/state?min_vram_gb=\(minVRAMGB)&duration_minutes=\(durationMinutes)&gpus=\(gpus)&role=\(role.rawValue)"
        if let hostMemoryGB { path += "&host_mem_mib=\(hostMemoryGB * 1_024)" }
        if checkpointable { path += "&min_slice_minutes=\(Self.sliceMinutes)" }
        return path
    }
    var brief: String {
        joined(["\(minVRAMGB)G", DurationText.precise(Double(durationMinutes) * 60),
                gpus > 1 ? "×\(gpus)" : nil, role == .eval ? "eval" : nil])
    }
    var cliCommand: String { cliLines(width: .max) }
    /// Keep flag/value pairs together, including when pasted into a shell.
    func cliLines(width: Int) -> String {
        var lines = ["ml-experiment lease acquire"]
        let flags: [String?] = ["--min-vram-gb \(minVRAMGB)", "--duration-minutes \(durationMinutes)", "--conda-env mleh",
            gpus > 1 ? "--gpus \(gpus)" : nil, role == .eval ? "--role eval" : nil,
            hostMemoryGB.map { "--mem \($0)G" }, checkpointable ? "--checkpointable" : nil]
        for case let flag? in flags {
            let last = lines.count - 1
            if lines[last].count + flag.count + 3 <= width { lines[last] += " " + flag } else { lines.append("  " + flag) }
        }
        return lines.joined(separator: " \\\n")
    }
}

// MARK: - Tolerant hub rows (including SQLite integers and older field names)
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
    func value<T: Decodable>(_ key: HubKey, as type: T.Type = T.self) -> T? { try? decodeIfPresent(type, forKey: key) }
    func number(_ key: HubKey) -> Double? { value(key, as: Double.self).flatMap { $0.isFinite ? $0 : nil } }
    func integer(_ key: HubKey) -> Int? { value(key) ?? number(key).flatMap { Int(exactly: $0.rounded()) } }
    func flag(_ key: HubKey) -> Bool { value(key) ?? ((integer(key) ?? 0) != 0) }
    func text(_ key: HubKey) -> String? {
        guard let raw: String = value(key) else { return integer(key).map(String.init) }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
    func requiredText(_ key: HubKey, for record: String) throws -> String {
        guard let text = text(key) else {
            throw DecodingError.keyNotFound(key, .init(codingPath: codingPath, debugDescription: "\(record) needs \(key.stringValue)."))
        }
        return text
    }
    func date(_ key: HubKey) -> Date? { ISO8601Parsing.date(text(key)) }
    func list<T: Decodable>(_ key: HubKey, of type: T.Type = T.self) -> [T] { value(key, as: [Lossy<T>].self)?.compactMap(\.value) ?? [] }
    func child(_ key: HubKey) -> KeyedDecodingContainer<HubKey>? { try? nestedContainer(keyedBy: HubKey.self, forKey: key) }
    fileprivate func seconds(_ key: HubKey) -> Double { max(0, number(key) ?? 0) }
}
typealias HubFields = KeyedDecodingContainer<HubKey>
protocol HubRecord: Decodable, Equatable, Sendable { static func read(_ row: HubFields) throws -> Self }
extension HubRecord { init(from decoder: Decoder) throws { self = try Self.read(decoder.container(keyedBy: HubKey.self)) } }
struct RouterCalibration: HubRecord {
    let n: Int
    private(set) var maeSeconds, biasSeconds, within5mRate, within2xRate: Double?
    static func read(_ row: HubFields) throws -> Self {
        return Self(n: row.integer("n") ?? 0, maeSeconds: row.number("mae_s"), biasSeconds: row.number("bias_s"),
                  within5mRate: row.number("within_5m_rate"), within2xRate: row.number("within_2x_rate"))
    }
}
struct RouterBackfillWindow: HubRecord {
    private(set) var node: String?, windowSeconds: Double?, timeMinMinutes: Double?
    var fitsFull = true, sliceOnly = false
    static func read(_ row: HubFields) throws -> Self {
        let slice = row.flag("slice_only")
        return Self(node: row.text("node"), windowSeconds: row.number("window_s"), timeMinMinutes: row.number("time_min_minutes"),
                  fitsFull: row.contains("fits_full") ? row.flag("fits_full") : !slice, sliceOnly: slice)
    }
}
enum RouterCandidateStatus: String, Sendable { case immediate = "IMMEDIATE", freeNow = "FREE NOW", backfill = "BACKFILL", quota = "QUOTA", queued = "QUEUED" }
struct RouterCandidate: HubRecord, Identifiable {
    let gpuProfile: String
    var tier: Int?, rolePreferred = false, waitSeconds = 0.0, liveWaitSeconds: Double?, histWaitSeconds: Double?
    var computeSeconds = 0.0, recommendedWalltimeSeconds: Double?, fragmentationPenaltySeconds = 0.0, peerImpactPenaltySeconds = 0.0
    var reportedScore: Double?, uncertainty: Double?, recommendedHedgeK: Int?, freeGPUs: Int?, largestFreeNodeGPUs: Int?, maxNodeGPUs: Int?
    var freeNow = false, immediate = false, ownPending: Int?, otherPending: Int?, releaseSeconds: Double?
    var quotaThrottled = false, quotaReason: String?, quotaHeadroomGPUs: Int?, observations: Int?, priorWeight: Double?, forecastError: Double?
    var backfillWindows: [RouterBackfillWindow] = [], partialBackfillWindows: [RouterBackfillWindow] = [], softYieldRecommended = false
    var id: String { gpuProfile }
    var penaltySeconds: Double { fragmentationPenaltySeconds + peerImpactPenaltySeconds }
    var totalSeconds: Double { waitSeconds + computeSeconds }
    var score: Double { reportedScore ?? totalSeconds + penaltySeconds }
    var status: RouterCandidateStatus {
        if quotaThrottled { return .quota }
        if immediate || freeNow { return immediate ? .immediate : .freeNow }
        return backfillWindows.isEmpty && partialBackfillWindows.isEmpty ? .queued : .backfill
    }
    static func read(_ row: HubFields) throws -> Self {
        var partial: [RouterBackfillWindow] = row.list("partial_backfill_windows")
        for i in partial.indices {
            partial[i].fitsFull = false
            partial[i].sliceOnly = true
        }
        let profile = try row.requiredText("gpu_profile", for: "A Router candidate"), quota = row.text("quota_reason")
        return Self(gpuProfile: profile, tier: row.integer("tier") ?? row.integer("catalog_tier"), rolePreferred: row.flag("role_preferred"),
            waitSeconds: row.seconds("wait_s"), liveWaitSeconds: row.number("live_wait_s"), histWaitSeconds: row.number("hist_wait_s"),
            computeSeconds: row.seconds("compute_s"), recommendedWalltimeSeconds: row.number("recommended_walltime_s"),
            fragmentationPenaltySeconds: row.seconds("fragmentation_penalty_s"), peerImpactPenaltySeconds: row.seconds("peer_impact_penalty_s"),
            reportedScore: row.number("score"), uncertainty: row.number("uncertainty"), recommendedHedgeK: row.integer("recommended_hedge_k"),
            freeGPUs: row.integer("free_gpus"), largestFreeNodeGPUs: row.integer("largest_free_node_gpus"), maxNodeGPUs: row.integer("max_node_gpus"),
            freeNow: row.flag("free_now"), immediate: row.flag("immediate"), ownPending: row.integer("own_pending"),
            otherPending: row.integer("other_pending"), releaseSeconds: row.number("release_s"),
            quotaThrottled: row.flag("quota_throttled") || quota != nil, quotaReason: quota, quotaHeadroomGPUs: row.integer("quota_headroom_gpus"),
            observations: row.integer("n_obs"), priorWeight: row.number("prior_weight"), forecastError: row.number("forecast_error"),
            backfillWindows: row.list("backfill_windows"), partialBackfillWindows: partial, softYieldRecommended: row.flag("soft_yield_recommended"))
    }
}
struct RouterUnqualifiedGRES: Decodable, Equatable, Sendable {
    let gpuProfile: String
    var gresKinds: [String] = [], reason: String?
}
extension RouterUnqualifiedGRES {
    init(from decoder: Decoder) throws {
        if let name = try? decoder.singleValueContainer().decode(String.self) { self.init(gpuProfile: name) }
        else {
            let row = try decoder.container(keyedBy: HubKey.self), name = try row.requiredText("gpu_profile", for: "An unqualified GRES record")
            self.init(gpuProfile: name, gresKinds: row.list("gres_kinds"), reason: row.text("reason"))
        }
    }
}
struct RouterEstimate: HubRecord {
    var candidates: [RouterCandidate] = [], recommendedHedgeK: Int?, calibrationOverall: RouterCalibration?
    var role: String?, gpus: Int?, calibration: [String: RouterCalibration] = [:], unqualifiedGRES: [RouterUnqualifiedGRES] = []
    var recommended: RouterCandidate? { candidates.first }
    var hedgeK: Int? { recommendedHedgeK ?? recommended?.recommendedHedgeK }
    static func read(_ row: HubFields) throws -> Self {
        let scores: [String: Lossy<RouterCalibration>]? = row.value("calibration")
        let candidates: [RouterCandidate] = row.list("candidates")
        return Self(candidates: candidates.sorted { $0.score < $1.score }, recommendedHedgeK: row.integer("recommended_hedge_k"),
                  calibrationOverall: row.value("calibration_overall"), role: row.text("role"), gpus: row.integer("gpus"),
                  calibration: scores?.compactMapValues(\.value) ?? [:], unqualifiedGRES: row.list("unqualified_gres"))
    }
}
struct RouterState: HubRecord {
    var estimate: RouterEstimate, observedAt: Date? = nil
    var profileObservations: [String: Int] = [:], stateCalibration: RouterCalibration? = nil
    var calibration: RouterCalibration? { estimate.calibrationOverall ?? stateCalibration }
    var observations: Int? {
        if !profileObservations.isEmpty { return profileObservations.values.reduce(0, +) }
        return estimate.candidates.lazy.compactMap(\.observations).reduce(nil as Int?) { ($0 ?? 0) + $1 }
    }
    static func read(_ root: HubFields) throws -> Self {
        let state = root.child("state"), estimate: RouterEstimate
        if root.contains("estimate") { estimate = try root.decode(RouterEstimate.self, forKey: "estimate") }
        else if root.contains("candidates") { estimate = try RouterEstimate.read(root) }
        else { throw DecodingError.dataCorrupted(.init(codingPath: root.codingPath, debugDescription: "The hub's router state carries no ranking.")) }
        var result = Self(estimate: estimate, observedAt: root.date("observed_at"), stateCalibration: state?.value("calibration"))
        if let profiles = state?.child("profiles") {
            for key in profiles.allKeys { result.profileObservations[key.stringValue] = profiles.child(key)?.integer("n_obs") }
        }
        return result
    }
}

// MARK: - Harness registry and coordination board
struct HarnessLease: HubRecord, Identifiable {
    let id: String
    var profile, node, state, jobID, jobLabel, schedulerState: String?
    var expiresAt: Date?, successorJobID: String?, isStale = false
    static func read(_ row: HubFields) throws -> Self {
        return Self(id: try row.requiredText("lease_id", for: "A lease"), profile: row.text("profile"),
                  node: row.text("current_node") ?? row.text("node_constraint"), state: row.text("state"),
                  jobID: row.text("current_job_id"), jobLabel: row.text("job_label"),
                  schedulerState: row.text("scheduler_state") ?? row.text("current_job_state"), expiresAt: row.date("expires_at"),
                  successorJobID: row.text("successor_job_id"), isStale: row.flag("stale"))
    }
}
struct HarnessLeaseStatus: HubRecord {
    var leases: [HarnessLease]
    static func read(_ row: HubFields) throws -> Self {
        let stale = row.list("stale_leases", of: HarnessLease.self), ids = Set(row.list("stale_lease_ids", of: String.self)).union(stale.lazy.map(\.id))
        var leases: [HarnessLease] = row.list("leases")
        let listed = Set(leases.lazy.map(\.id))
        leases.append(contentsOf: stale.lazy.filter { !listed.contains($0.id) })
        for i in leases.indices where ids.contains(leases[i].id) { leases[i].isStale = true }
        return Self(leases: leases)
    }
}
struct BoardAgent: HubRecord, Identifiable {
    let id: String
    var client, project, status, summary: String?
    static func read(_ row: HubFields) throws -> Self {
        return Self(id: try row.requiredText("agent_id", for: "A board agent"), client: row.text("client") ?? row.text("client_kind"),
                  project: row.text("project"), status: row.text("status"), summary: row.text("summary"))
    }
}
struct BoardClaim: HubRecord, Identifiable {
    let id: String
    var project, title, owner, status, leaseID, jobID: String?
    static func read(_ row: HubFields) throws -> Self {
        return Self(id: try row.requiredText("task_id", for: "A board claim"), project: row.text("project"), title: row.text("title"),
                  owner: row.text("owner") ?? row.text("owner_agent_id"), status: row.text("status"),
                  leaseID: row.text("lease_id"), jobID: row.text("slurm_job_id"))
    }
}
struct BoardGPU: HubRecord, Identifiable {
    let id: String
    var profile, leaseState, occupancy, owner, sharingPolicy, purpose, node, jobID, jobLabel, slurmState, timeLeft: String?, expiresAt: Date?
    static func read(_ row: HubFields) throws -> Self {
        let meta = row.child("board_meta"), id = try row.requiredText("lease_id", for: "A board GPU row")
        return Self(id: id, profile: row.text("profile"), leaseState: row.text("lease_state"),
            occupancy: row.text("occupancy"), owner: row.text("owner") ?? meta?.text("owner_agent_id"),
            sharingPolicy: row.text("sharing_policy") ?? meta?.text("sharing_policy"), purpose: row.text("purpose") ?? meta?.text("purpose"),
            node: row.text("node"), jobID: row.text("current_job_id"), jobLabel: row.text("job_label"),
            slurmState: row.text("slurm_state"), timeLeft: row.text("time_left"), expiresAt: row.date("expires_at"))
    }
}
struct BoardBrief: HubRecord {
    var agents: [BoardAgent] = [], claims: [BoardClaim] = [], gpus: [BoardGPU] = []
    static func read(_ row: HubFields) -> Self {
        Self(agents: row.list("agents"), claims: row.list(row.contains("claims") ? "claims" : "tasks"), gpus: row.list("gpus"))
    }
}
struct HarnessLeaseRow: Equatable, Identifiable, Sendable {
    let id: String
    var profile, node, state, occupancy, jobID, label, jobLabel, purpose, owner, timeLeft: String?, expiresAt: Date?, isStale = false
    static func rows(leases: HarnessLeaseStatus?, board: BoardBrief?) -> [Self] {
        let gpus = board?.gpus ?? []
        var remaining = Dictionary(gpus.lazy.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func merge(_ lease: HarnessLease, _ gpu: BoardGPU?) -> Self {
            let job = lease.jobLabel ?? gpu?.jobLabel
            return Self(id: lease.id, profile: lease.profile ?? gpu?.profile, node: gpu?.node ?? lease.node,
                state: lease.state ?? gpu?.leaseState, occupancy: gpu?.occupancy, jobID: lease.jobID ?? gpu?.jobID,
                label: gpu?.purpose ?? job, jobLabel: job, purpose: gpu?.purpose, owner: gpu?.owner,
                timeLeft: gpu?.timeLeft, expiresAt: lease.expiresAt ?? gpu?.expiresAt, isStale: lease.isStale)
        }
        var rows = (leases?.leases ?? []).map { merge($0, remaining.removeValue(forKey: $0.id)) }
        for gpu in gpus where remaining[gpu.id] != nil { rows.append(merge(.init(id: gpu.id), gpu)) }
        return rows
    }
}
enum RouterText {
    static func percent(_ fraction: Double) -> String { "\(Int((min(max(fraction, 0), 9.99) * 100).rounded()))%" }
    static func speed(_ multiple: Double) -> String {
        let tenths = (max(0, multiple) * 10).rounded() / 10
        return tenths == tenths.rounded() ? "\(Int(tenths))×" : "\(tenths)×"
    }
    static func profile(_ profile: String, short: Bool = false) -> String {
        guard let tier = GPUTier(rawValue: profile), tier != .other else { return profile.uppercased() }
        return short ? tier.shortLabel : tier.displayName
    }
}
private func joined(_ parts: [String?], separator: String = " · ") -> String { parts.compactMap { $0 }.joined(separator: separator) }

/// A manual refresh suspends both feeds until the snapshot attempt finishes.
struct RouterRefreshCycle {
    private var revision = 0, inFlight = false
    var readyRevision: Int? { inFlight ? nil : revision }
    mutating func begin() -> Bool {
        defer { inFlight = true }
        return !inFlight
    }
    mutating func finish() { (revision, inFlight) = (revision &+ 1, false) }
}
@MainActor @Observable final class RouterStore {
    struct Feeds: Sendable {
        let router: @Sendable (String, RouterQuery) async throws -> RouterState
        let leases: @Sendable (String) async throws -> HarnessLeaseStatus?
        let board: @Sendable (String) async throws -> BoardBrief?
        static let hub = Feeds(router: { try await HubSocketClient().routerState(socketPath: $0, query: $1) },
            leases: { try await HubSocketClient().leaseStatus(socketPath: $0) }, board: { try await HubSocketClient().boardBrief(socketPath: $0) })
    }
    private struct Route: Equatable { let state: RouterState, query: RouterQuery }
    private struct Ledger: Equatable { let leases: HarnessLeaseStatus?, board: BoardBrief? }
    /// Channels invalidate independently. A late or identical result must not wake readers.
    @MainActor @Observable fileprivate final class Channel<Value: Equatable> {
        struct Reading: Equatable { let value: Value?, error: String? }
        private(set) var reading: Reading?
        @ObservationIgnored private var generation = 0
        func load(keepingLast: Bool, fetch: @MainActor () async throws -> Value) async {
            generation &+= 1
            let ticket = generation, next: Reading
            do { next = Reading(value: try await fetch(), error: nil) }
            catch is CancellationError { return }
            catch { next = Reading(value: keepingLast ? reading?.value : nil, error: RouterStore.message(for: error)) }
            if !Task.isCancelled, generation == ticket, next != reading { reading = next }
        }
    }
    private let feeds: Feeds
    @MainActor private struct Session { let path: String?, ranking = Channel<Route>(), ledger = Channel<Ledger>() }
    private var session = Session(path: nil)
    var routing: RouterState? { session.ranking.reading?.value?.state }
    var routedQuery: RouterQuery? { session.ranking.reading?.value?.query }
    var routerError: String? { session.ranking.reading?.error }
    var leases: HarnessLeaseStatus? { session.ledger.reading?.value?.leases }
    var board: BoardBrief? { session.ledger.reading?.value?.board }
    var harnessError: String? { session.ledger.reading?.error }
    var hasLoadedHarness: Bool { session.ledger.reading != nil }
    init(feeds: Feeds = .hub) { self.feeds = feeds }
    func answersFrom(_ path: String) -> Bool { session.path == path }
    private func select(_ path: String) -> Bool {
        if !Task.isCancelled, !answersFrom(path) { session = Session(path: path) }
        return !Task.isCancelled
    }
    func route(_ query: RouterQuery, socketPath: String) async {
        guard select(socketPath) else { return }
        await session.ranking.load(keepingLast: routedQuery == query) { Route(state: try await feeds.router(socketPath, query), query: query) }
    }
    func refreshHarness(socketPath: String) async {
        guard select(socketPath) else { return }
        await session.ledger.load(keepingLast: true) { [feeds] in
            async let leases = feeds.leases(socketPath)
            async let board = feeds.board(socketPath)
            return try await Ledger(leases: leases, board: board)
        }
    }
    nonisolated static func message(for error: Error) -> String {
        switch error {
        case HubSocketError.systemCall("connect", _): "mleh-hub is not running: nothing is listening on its socket."
        case HubSocketError.badStatus(404): "This mleh-hub predates the Smart Router endpoint."
        case HubSocketError.badStatus(503): "mleh-hub has no fresh cluster observation yet."
        case HubSocketError.badStatus(400): "mleh-hub rejected this routing question."
        case is DecodingError: "mleh-hub sent a router state this app cannot read."
        default: error.localizedDescription
        }
    }
}

// MARK: - A shared time scale for the race, the pick and the diorama
struct RouterTimeRule: Equatable, Sendable {
    struct Tick: Equatable, Sendable { let seconds: Double, label: String? }
    let horizon: Double
    private static let hours = [0.5, 0.75, 1, 1.5, 2, 3, 4, 6, 8, 12, 16, 20, 24, 30, 36, 48, 60, 72, 96, 120, 168]
    private static let majors = [10, 30, 60, 120, 240, 480, 960, 1_440, 2_160, 2_880, 4_320, 5_760, 10_080].map { $0 * 60.0 }
    init(covering seconds: Double) {
        let reach = max(0, seconds) / 0.74
        horizon = Self.hours.lazy.map { $0 * 3600 }.first { $0 >= reach } ?? ceil(reach / 86400) * 86400
    }
    func position(_ seconds: Double) -> Double { (min(max(0, seconds), horizon) / horizon).squareRoot() }
    var ticks: [Tick] {
        var result = [Tick(seconds: 0, label: "NOW")], seconds = 0.0
        for (step, end) in [(600.0, 3600.0), (1800, 14400), (3600, 57600), (14400, 172800), (43200, .infinity)] {
            while seconds + step <= min(end, horizon) {
                seconds += step
                result.append(Tick(seconds: seconds, label: Self.majors.contains(seconds) ? DurationText.axisOffset(seconds) : nil))
            }
        }
        return result
    }
}
struct RouterRace: Equatable, Sendable {
    struct Gap: Equatable, Sendable {
        let node: String?, seconds: Double, sliceOnly: Bool
        var size: String { DurationText.precise(seconds) }
        var place: String { node.map { " on \($0)" } ?? "" }
        var kind: String { sliceOnly ? "slice" : "idle gap" }
    }
    struct Lane: Equatable, Identifiable, Sendable {
        let candidate: RouterCandidate, rank: Int, isRacer: Bool, speed: Double?, whisker: ClosedRange<Double>?, whiskerIsOpen: Bool, gaps: [Gap]
        var id: String { candidate.id }
        var start: Double { candidate.waitSeconds }
        var finish: Double { candidate.totalSeconds }
        var scoredEnd: Double { max(finish, candidate.score) }
        var startsNow: Bool { start < 60 }
        var name: String { RouterText.profile(id, short: true) }
        var done: String { DurationText.precise(finish) }
        var wait: String { DurationText.precise(start) }
        var run: String { DurationText.precise(candidate.computeSeconds) }
    }
    let lanes: [Lane], raceK: Int, rule: RouterTimeRule, starter: Lane?
    var winner: Lane? { lanes.first }
    var gunSeconds: Double? { starter?.start }
    init(estimate: RouterEstimate, query: RouterQuery) {
        let field = estimate.candidates, hedge = min(max(1, estimate.hedgeK ?? 1), max(1, field.count))
        let open = field.prefix(hedge).indices.filter { !field[$0].quotaThrottled }, racers = hedge > 1 && !open.isEmpty ? open : [0]
        raceK = racers.count
        lanes = field.enumerated().map { i, candidate in
            let spread = min(max(0, candidate.uncertainty ?? 0), 1), wait = candidate.waitSeconds
            let reach = wait * (1 + spread), show = wait >= 60 && spread > 0
            return Lane(candidate: candidate, rank: i + 1, isRacer: racers.contains(i),
                speed: candidate.computeSeconds > 0 ? Double(query.durationMinutes) * 60 / candidate.computeSeconds : nil,
                whisker: show ? (wait * (1 - spread))...min(reach, candidate.totalSeconds) : nil,
                whiskerIsOpen: show && reach > candidate.totalSeconds, gaps: Self.gaps(candidate))
        }
        rule = RouterTimeRule(covering: lanes.lazy.map(\.scoredEnd).max() ?? 0)
        starter = raceK > 1 ? lanes.lazy.filter(\.isRacer).min { $0.start < $1.start } : nil
    }
    private static func gaps(_ candidate: RouterCandidate) -> [Gap] {
        var gaps: [Gap] = []
        for window in [candidate.backfillWindows, candidate.partialBackfillWindows].joined() {
            guard let seconds = window.windowSeconds, seconds > 0 else { continue }
            let gap = Gap(node: window.node, seconds: seconds, sliceOnly: window.sliceOnly || !window.fitsFull)
            if let node = gap.node, let i = gaps.firstIndex(where: { $0.node == node }) {
                if gaps[i].sliceOnly, !gap.sliceOnly || seconds > gaps[i].seconds { gaps[i] = gap }
            } else { gaps.append(gap) }
        }
        return gaps.sorted { $0.sliceOnly == $1.sliceOnly ? $0.seconds > $1.seconds : !$0.sliceOnly }
    }
    var verdict: String {
        guard let pick = winner else { return "" }
        let rivals = lanes.dropFirst(), gap = pick.gaps.first
        func lead(_ lane: Lane) -> String { DurationText.precise(lane.finish - pick.finish) }
        if pick.startsNow {
            if let gap { return "Starts now in a \(gap.size) \(gap.kind)\(gap.place), \(gap.sliceOnly ? "until" : "before") a queued peer starts." }
            let faster = rivals.lazy.filter { ($0.speed ?? 0) > (pick.speed ?? 0) * 1.05 }.min { $0.finish < $1.finish }
            if let faster, let speed = faster.speed, faster.finish > pick.finish {
                return "Starts now. \(faster.name) runs \(RouterText.speed(speed)) but finishes \(lead(faster)) later."
            }
            return "Starts now on the \(rivals.isEmpty ? "only" : "fastest") tier that fits."
        }
        if let starter, starter.id != pick.id {
            let result = "\(starter.name) starts first and keeps the lease"
            return starter.finish > pick.finish ? "Done \(lead(starter)) before \(starter.name), but \(result)." : "\(result); its penalties rank it lower."
        }
        let pace = pick.speed.map { " at \(RouterText.speed($0))" } ?? "", intro = "Waits \(pick.wait), runs \(pick.run)\(pace)"
        if let gap { return "\(intro); a \(gap.size) \(gap.kind) is open\(gap.place) now." }
        guard let rival = rivals.first(where: \.startsNow) ?? rivals.first else { return "\(intro) on the only tier that fits." }
        if rival.finish > pick.finish { return "\(intro): \(lead(rival)) ahead of \(rival.name)\(rival.startsNow ? ", free now" : "")." }
        return rival.startsNow ? "\(rival.name) is free now but ranks lower once its penalties count." : "\(intro). \(rival.name) ranks lower on penalties."
    }
}
struct CityRoute: Equatable, Sendable {
    struct Stop: Equatable, Sendable { let rank: Int, isRacer: Bool, name: String }
    static let stopLimit = 3
    let stops: [String: Stop], gapNodes: Set<String>, question: String, pick: String, finish: String
    init?(race: RouterRace, query: RouterQuery) {
        guard let winner = race.winner else { return nil }
        stops = Dictionary(race.lanes.prefix(Self.stopLimit).lazy.map {
            ($0.id.lowercased(), Stop(rank: $0.rank, isRacer: $0.isRacer, name: $0.name))
        }, uniquingKeysWith: { first, _ in first })
        gapNodes = Set(winner.gaps.lazy.compactMap(\.node))
        (question, pick, finish) = (query.brief, winner.name, winner.done)
    }
    func stop(profile: String?) -> Stop? { profile.flatMap { stops[$0.lowercased()] } }
}

// MARK: - Race plate
private typealias Lane = RouterRace.Lane
private typealias Scale = RouterRaceMetrics
enum RouterRaceMetrics {
    static let axisHeight: CGFloat = 21, laneHeight: CGFloat = 28, tail: CGFloat = 3, gutter: CGFloat = 94, trailing: CGFloat = 16
    static func plotHeight(lanes: Int) -> CGFloat { axisHeight + CGFloat(lanes) * laneHeight + tail }
    static func x(_ seconds: Double, rule: RouterTimeRule, width: CGFloat) -> CGFloat { gutter + (width - trailing - gutter) * rule.position(seconds) }
    static func finishX(_ lane: RouterRace.Lane, rule: RouterTimeRule, width: CGFloat) -> CGFloat {
        max(x(lane.start, rule: rule, width: width) + 3, x(lane.finish, rule: rule, width: width))
    }
}
struct RouterRacePlate: View {
    let race: RouterRace, palette: AppPalette
    var focus: String?, pinned: String?
    var onHover: (String, Bool) -> Void = { _, _ in }, onPin: (String) -> Void = { _ in }
    var body: some View {
        VStack(spacing: 0) {
            Canvas { RaceDrawing(c: $0, p: palette, size: $1, race: race, focus: focus, pinned: pinned).draw() }
            .frame(height: Scale.plotHeight(lanes: race.lanes.count)).accessibilityHidden(true).overlay(alignment: .top) {
                VStack(spacing: 0) {
                    Color.clear.frame(height: Scale.axisHeight).accessibilityHidden(true)
                    ForEach(race.lanes) { lane in
                        Button { onPin(lane.id) } label: { Color.clear.frame(height: Scale.laneHeight).contentShape(Rectangle()) }
                            .buttonStyle(.plain).onHover { onHover(lane.id, $0) }.accessibilityLabel(Self.summary(lane, raceK: race.raceK))
                            .accessibilityAddTraits(pinned == lane.id ? .isSelected : [])
                    }
                }
            }
            if let pick = race.winner {
                RaceFoot(rule: race.rule, pick: pick) {
                    Text("\(pick.name) done \(pick.done)").font(palette.text(8.5, weight: .bold)).tracking(0.3).foregroundStyle(palette.accent)
                    HStack(spacing: 9) { ForEach(marks, id: \.self) { key($0) } }.fixedSize()
                }.lineLimit(1).accessibilityHidden(true)
            }
        }.accessibilityElement(children: .contain).accessibilityLabel("Route race, \(race.lanes.count) tiers")
    }
    static func summary(_ lane: RouterRace.Lane, raceK: Int) -> String {
        let c = lane.candidate, gap = lane.gaps.first.map { "\($0.size) \($0.sliceOnly ? "slice" : "gap")\($0.place)" }
        return joined(["Rank \(lane.rank), \(RouterText.profile(lane.id))", lane.startsNow ? "starts now" : "waits \(lane.wait)",
            "runs \(lane.run)", "done in \(lane.done)", c.penaltySeconds > 0 ? "penalty \(DurationText.precise(c.penaltySeconds))" : nil,
            gap, c.quotaThrottled ? "held by quota" : nil, raceK > 1 && lane.isRacer ? "in the hedge race" : nil], separator: ", ")
    }
    private enum Mark: String { case wait, run, penalty, gap = "idle gap", slice }
    private var marks: [Mark] {
        let penalty = race.lanes.contains { $0.scoredEnd > $0.finish }, gaps = race.lanes.lazy.compactMap { $0.gaps.first?.sliceOnly }
        return [Mark.wait, .run, penalty ? .penalty : nil, gaps.contains(false) ? .gap : nil, gaps.contains(true) ? .slice : nil].compactMap { $0 }
    }
    private func key(_ mark: Mark) -> some View {
        Canvas { c, size in
            let rect = CGRect(origin: .zero, size: size)
            switch mark {
            case .wait: drawAtlasHatch(c, in: rect, step: 3, ink: palette.secondary.opacity(0.7), lineWidth: 0.7)
            case .run: c.fill(Path(rect), with: .color(palette.gpu.opacity(0.85)))
            case .penalty:
                c.atlasBox(0, rect.midY - 1.25, rect.width - 0.4, 2.5, palette.status(.drain))
                c.atlasBox(rect.maxX - 0.8, 0, 0.8, rect.height, palette.status(.drain))
            case .gap, .slice: c.gap(rect, palette.status(.idle), slice: mark == .slice, key: true)
            }
        }.frame(width: 10, height: 6).beside(palette.ink(mark.rawValue, 8.5, .medium, palette.tertiary), spacing: 3)
    }
}
/// The key may sit on either side of the finish label, or drop to a second line.
private struct RaceFoot: Layout {
    let rule: RouterTimeRule, pick: Lane
    private func plan(_ width: CGFloat, _ views: Subviews) -> (label: CGFloat, key: CGFloat, drop: CGFloat)? {
        guard views.count == 2, width.isFinite, width > 0 else { return nil }
        let label = views[0].sizeThatFits(.unspecified).width, key = views[1].sizeThatFits(.unspecified).width
        let finish = Scale.finishX(pick, rule: rule, width: width), right = width - Scale.trailing - key
        let sides = [finish + 5 + label <= width - 2 ? finish + 5 : nil, finish - 5 - label >= 2 ? finish - 5 - label : nil].compactMap { $0 }
        let ends = [right, Scale.gutter].filter { $0 >= 2 && $0 + key <= width - 2 }
        for x in sides {
            if let end = ends.first(where: { $0 + key < x - 8 || $0 > x + label + 8 }) { return (x, end, 0) }
        }
        return (sides.first ?? max(2, min(finish + 5, width - 2 - label)), max(2, right), 13)
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        return CGSize(width: width, height: 14 + (plan(width, subviews)?.drop ?? 0))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let layout = plan(bounds.width, subviews) else { return }
        subviews[0].place(at: .init(x: bounds.minX + layout.label, y: bounds.minY + 8), anchor: .leading, proposal: .unspecified)
        subviews[1].place(at: .init(x: bounds.minX + layout.key, y: bounds.minY + 8 + layout.drop), anchor: .leading, proposal: .unspecified)
    }
}
private extension GraphicsContext {
    func gap(_ rect: CGRect, _ ink: Color, slice: Bool, key: Bool = false, presence: Double = 1) {
        fill(Path(rect), with: .color(ink.opacity(0.17)))
        let outline = Path(key ? rect.insetBy(dx: 0.5, dy: 0.5) : rect), dash: [CGFloat] = key ? [2.5, 1.5] : [3, 2]
        stroke(outline, with: .color(ink.opacity(presence)), style: StrokeStyle(lineWidth: key ? 0.9 : 1, dash: slice ? dash : []))
    }
}
private struct RaceDrawing {
    let c: GraphicsContext, p: AppPalette, size: CGSize, race: RouterRace, focus: String?, pinned: String?
    private let origin = Scale.gutter, top = Scale.axisHeight, height = Scale.laneHeight
    private var width: CGFloat { size.width }
    private func x(_ seconds: Double) -> CGFloat { Scale.x(seconds, rule: race.rule, width: width) }
    private func finish(_ lane: Lane) -> CGFloat { Scale.finishX(lane, rule: race.rule, width: width) }
    private func mid(_ i: Int) -> CGFloat { top + (CGFloat(i) + 0.5) * height }
    private func paper(_ lane: Lane) -> Color { focus == lane.id ? p.elevated : p.surface }
    private func label(_ text: String, _ size: CGFloat, _ weight: Font.Weight, _ color: Color, _ tracking: CGFloat = 0) -> Text {
        Text(text).font(p.text(size, weight: weight)).tracking(tracking).foregroundStyle(color)
    }
    private func shape(_ a: (CGFloat, CGFloat), _ b: (CGFloat, CGFloat), _ d: (CGFloat, CGFloat),
                       _ e: (CGFloat, CGFloat)? = nil, closed: Bool = true) -> Path {
        var path = Path()
        path.move(to: .init(x: a.0, y: a.1))
        path.addLine(to: .init(x: b.0, y: b.1))
        path.addLine(to: .init(x: d.0, y: d.1))
        if let e { path.addLine(to: .init(x: e.0, y: e.1)) }
        if closed { path.closeSubpath() }
        return path
    }
    func draw() {
        guard width - Scale.trailing - origin > 40 else { return }
        axis()
        for (i, lane) in race.lanes.enumerated() { draw(lane, at: mid(i)) }
        if let gun = race.gunSeconds { hedge(gun) }
        guard let winner = race.winner else { return }
        let end = finish(winner)
        c.atlasLine(end, top - 5, end, size.height, p.accent, 1)
        c.fill(shape((end - 3.5, top - 5.5), (end + 3.5, top - 5.5), (end, top)), with: .color(p.accent))
    }
    private func axis() {
        let base = top - 0.5, bottom = top + height * CGFloat(race.lanes.count)
        c.atlasLine(origin, base, width - Scale.trailing, base, p.secondary.opacity(0.7), 1)
        var last = -CGFloat.infinity, edge = last
        for tick in race.rule.ticks {
            let pos = x(tick.seconds), now = tick.seconds == 0
            guard tick.label != nil || pos - last >= 3 else { continue }
            last = pos
            let major = tick.label != nil
            c.atlasLine(pos, base - (major ? 5 : 2.5), pos, base, major ? p.secondary : p.tertiary, major ? (now ? 1.2 : 0.8) : 0.6)
            guard let title = tick.label else { continue }
            c.atlasLine(pos, top, pos, bottom, now ? p.secondary.opacity(0.75) : p.divider.opacity(0.8), now ? 0.8 : 0.5)
            let text = c.resolve(label(title, 8.5, now ? .bold : .medium, now ? p.primary : p.tertiary, 0.4))
            let w = text.measure(in: .init(width: 80, height: 20)).width, left = now ? pos - 1 : min(pos - w / 2, width - 2 - w)
            guard left >= edge + 7 else { continue }
            edge = left + w
            c.draw(text, at: .init(x: left, y: base - 7), anchor: .bottomLeading)
        }
    }
    private func draw(_ lane: Lane, at y: CGFloat) {
        let row = y - height / 2, base = row + height - 0.25, held = lane.candidate.quotaThrottled
        let live = lane.isRacer, presence = live ? 1.0 : 0.58, first = lane.rank == 1
        if focus == lane.id { c.atlasBox(0, row, width, height, p.elevated) }
        if pinned == lane.id { c.atlasBox(0, row + 4, 2, height - 8, p.accent) }
        c.atlasLine(0, base, width, base, p.divider.opacity(0.6), 0.5)
        let rank = Text("\(lane.rank)").font(p.display(16, weight: .bold)).foregroundStyle(first ? p.accent : p.tertiary.opacity(live ? 1 : 0.8))
        c.draw(rank, at: .init(x: 26, y: y), anchor: .center)
        c.draw(label(lane.name, 11.5, .semibold, p.primary.opacity(live ? 1 : 0.7)), at: .init(x: 38, y: y - 5.5), anchor: .leading)
        let note = held ? "QUOTA" : lane.speed.map { "\(RouterText.speed($0)) SPEED" } ?? ""
        c.draw(label(note, 8, .semibold, (held ? p.status(.busy) : p.tertiary).opacity(presence), 0.5), at: .init(x: 38, y: y + 6.5), anchor: .leading)
        let start = x(lane.start), end = finish(lane), scored = max(end, x(lane.scoredEnd)), gap = lane.gaps.first
        let gapEnd = gap.map { max(origin + 8, x($0.seconds)) }, from = min(start, gapEnd ?? origin)
        if start - from > 1 {
            let band = CGRect(x: from, y: y - 4.5, width: start - from, height: 9), ink = (held ? p.status(.busy) : p.secondary).opacity(0.62 * presence)
            drawAtlasHatch(c, in: band, step: 4, ink: ink, lineWidth: 0.7, crossed: held)
            for edge in [band.minY, band.maxY] { c.atlasLine(from, edge, band.maxX, edge, ink.opacity(0.7), 0.5) }
        } else { c.atlasLine(origin, y, start, y, p.divider, 0.5) }
        if let range = lane.whisker {
            let low = x(range.lowerBound), high = min(end, x(range.upperBound)), ink = p.secondary.opacity(0.85 * presence)
            c.atlasLine(low, y + 11, high, y + 11, ink, 0.7)
            for edge in lane.whiskerIsOpen ? [low] : [low, high] { c.atlasLine(edge, y + 9.5, edge, y + 12.5, ink, 0.7) }
        }
        if let gap, let edge = gapEnd {
            c.gap(.init(x: origin + 0.5, y: y - 7.5, width: edge - origin - 0.5, height: 15), p.status(.idle), slice: gap.sliceOnly, presence: presence)
            let marker = shape((edge, y - 11.5), (edge + 3.5, y - 8), (edge, y - 4.5), (edge - 3.5, y - 8))
            c.fill(marker, with: .color(p.surface))
            c.stroke(marker, with: .color(p.primary.opacity(presence)), lineWidth: 0.9)
        }
        let density = min(1, max(0.42, 0.34 + 0.33 * (lane.speed ?? 1)))
        c.atlasBox(start, y - 6, end - start, 12, p.gpu.opacity(density * (live ? 1 : 0.66)))
        c.atlasLine(start, y - 9.5, start, y + 9.5, p.primary.opacity(live ? 1 : 0.65), 1.2)
        if scored - end >= 2 {
            let ink = p.status(.drain).opacity(0.9 * presence)
            c.atlasBox(end, y + 6.5, scored - end, 2.5, ink)
            c.atlasLine(scored, y + 5.5, scored, y + 10, ink, 0.8)
        }
        let inside = lane.startsNow && (gapEnd ?? end) > end, left = inside ? (gapEnd ?? end) + 8 : end + 5
        let total = c.resolve(label(lane.done, 9.5, first ? .bold : .semibold, first ? p.primary : p.secondary.opacity(live ? 1 : 0.8)))
        let w = total.measure(in: .init(width: 120, height: 20)).width, fits = left + w <= width - 2
        if fits { c.draw(total, at: .init(x: left, y: y), anchor: .leading) }
        else if start - 6 - w >= (gapEnd ?? origin) + 4 {
            c.atlasBox(start - 9 - w, y - 6, w + 6, 12, paper(lane))
            c.draw(total, at: .init(x: start - 6, y: y), anchor: .trailing)
        } else { c.draw(total, at: .init(x: width - 2, y: y - 11), anchor: .trailing) }
        guard let gap, let gapEnd, !lane.startsNow || (inside && fits) else { return }
        let a = inside ? left + w + 8 : origin + 5, b = inside ? width - 2 : gapEnd - 5
        let node = (gap.node ?? "gap") + (lane.gaps.count > 1 ? " +\(lane.gaps.count - 1)" : "")
        for title in ["\(node) \(gap.sliceOnly ? "slice" : "idle") \(gap.size)", node] {
            let text = c.resolve(label(title, 8.5, .bold, p.status(.idle).opacity(presence), 0.2))
            guard a + text.measure(in: .init(width: 200, height: 20)).width <= b else { continue }
            c.draw(text, at: .init(x: a, y: y), anchor: .leading)
            break
        }
    }
    private func hedge(_ gun: Double) {
        let racers = race.lanes.indices.filter { race.lanes[$0].isRacer }, inset = height / 2 - 5, pos = x(gun)
        guard let last = racers.last else { return }
        var start = racers.startIndex
        for i in racers.indices where i == racers.count - 1 || racers[i + 1] != racers[i] + 1 {
            let a = mid(racers[start]) - inset, b = mid(racers[i]) + inset
            c.stroke(shape((15, a), (11, a), (11, b), (15, b), closed: false), with: .color(p.primary), lineWidth: 1)
            if start == 0, i > 0 {
                var turned = c
                turned.translateBy(x: 5, y: (a + b) / 2)
                turned.rotate(by: .degrees(-90))
                turned.draw(label("RACE", 7.5, .bold, p.secondary, 1.2), at: .zero, anchor: .center)
            }
            start = i + 1
        }
        if pos - origin >= 1 { c.atlasLine(pos, top + 2, pos, mid(last) + inset + 3, p.primary, 0.9, dash: [2, 2]) }
        let strike = max(pos, origin + 5)
        for i in racers {
            let lane = race.lanes[i], y = mid(i)
            if lane.start <= gun { c.fill(shape((pos, y - 14), (pos + 6, y - 11.5), (pos, y - 9)), with: .color(p.primary)) }
            else {
                var cross = Path()
                for d in [CGFloat(3), -3] {
                    cross.move(to: .init(x: strike - 3, y: y - d))
                    cross.addLine(to: .init(x: strike + 3, y: y + d))
                }
                c.stroke(cross, with: .color(paper(lane)), lineWidth: 3.6)
                c.stroke(cross, with: .color(p.primary), lineWidth: 1.3)
            }
        }
    }
}

// MARK: - Router panel
struct RouterView: View {
    let store: RouterStore, socketPath: String?, sourceName: String, now: Date, palette: AppPalette
    @Bindable var preferences: AppPreferences
    let onUseHub: () -> Void, onRetry: () -> Void
    @State private var selection = (hovered: String?.none, pinned: String?.none)
    private var p: AppPalette { palette }
    var body: some View {
        if socketPath != nil {
            VStack(spacing: 0) {
                dials
                p.rule
                ScrollViewReader { scroll in
                    ScrollView { ranking.above(ledger.id("ledger")).padding(.bottom, 8) }.onChange(of: preferences.routerShowsLedger) { _, open in
                        if open { Task { @MainActor in scroll.scrollTo("ledger", anchor: .bottom) } }
                    }
                }
            }
        } else {
            message("The router lives in the local hub",
                "Smart Router rankings, retained leases and the coordination board are read from mleh-hub's local socket. This panel is reading \(sourceName).") {
                action("Use local hub", p.primary, onUseHub).help("Switch the data source to mleh-hub's local socket")
                    .beside(SettingsLink { p.caption("Open Settings…", size: 12).padding(.horizontal, 10).frame(height: 26) }.atlasButton(p))
            }.frame(maxHeight: .infinity)
        }
    }
    private var dials: some View {
        let slice = RouterQuery.sliceMinutes
        return p.row(48, spacing: 0, inset: panelInset - 8) {
            dial("VRAM", RouterQuery.vramOptions, $preferences.routerMinVRAMGB, 62, "Least VRAM per GPU") { "\($0)G" }
            dial("Run time", RouterQuery.durationOptions, $preferences.routerDurationMinutes, 80,
                 "How long the job runs on the baseline GPU") { DurationText.precise(Double($0) * 60) }
            dial("GPUs", RouterQuery.gpuOptions, $preferences.routerGPUs, 56, "GPUs on one node") { "×\($0)" }
            dial("Role", RouterQuery.Role.allCases, $preferences.routerRole, 60, "Eval jobs prefer the small tiers", \.title)
            dial("Host RAM", RouterQuery.hostMemoryOptions, $preferences.routerHostMemoryGB, 76,
                 "Host memory; Auto takes each profile's default") { $0 > 0 ? "\($0)G" : "Auto" }
            dial("Checkpoint", [false, true], $preferences.routerCheckpointable, nil,
                 "A checkpointable job may run in idle gaps of \(slice) minutes or more") { $0 ? "≥\(slice)m" : "Off" }
        }
    }
    private func dial<T: Hashable>(_ title: String, _ options: [T], _ selection: Binding<T>, _ width: CGFloat?,
                                   _ hint: String, _ name: @escaping (T) -> String) -> some View {
        RouterDial(title: title, options: options, selection: selection, p: p, name: name).help(hint).frame(width: width)
            .beside(width == nil ? nil : Hairline(palette: p, vertical: true), spacing: 0)
    }
    @ViewBuilder private var ranking: some View {
        let query = preferences.routerQuery, current = store.routedQuery ?? query
        if let routing = store.routing {
            if let error = store.routerError { notice("\(error) Showing the last ranking.", retry: true).background(p.elevated) }
            let race = RouterRace(estimate: routing.estimate, query: current)
            if let pick = race.winner {
                let selected = race.lanes.first { $0.id == selection.pinned }, lane = selected ?? race.lanes.first { $0.id == selection.hovered } ?? pick
                VStack(alignment: .leading, spacing: 2) {
                    verdict(race, pick)
                    RouterRacePlate(race: race, palette: p, focus: selection.hovered ?? selection.pinned, pinned: selection.pinned, onHover: { id, inside in
                        if inside || selection.hovered == id { selection.hovered = inside ? id : nil }
                    }, onPin: pin).padding(.top, 4)
                    laneDetail(lane, open: selected != nil)
                }.opacity(store.routedQuery == query ? 1 : 0.5)
                command(query)
            } else {
                let names = routing.estimate.unqualifiedGRES.map { RouterText.profile($0.gpuProfile, short: true) }
                let missing = names.isEmpty ? "" : " The router has not qualified \(names.joined(separator: ", ")), so it is never ranked."
                let size = current.gpus == 1 ? "on one GPU" : "across \(current.gpus) GPUs"
                message("No qualified profile fits \(current.minVRAMGB)G \(size)", "Lower the VRAM or the GPU count to see a route." + missing) {}
            }
        } else if let error = store.routerError { message("The router is out of reach", error) { retry } }
        else {
            ProgressView().controlSize(.small).beside(p.caption("Asking the router", size: 12)).frame(maxWidth: .infinity, minHeight: 160)
        }
    }
    private func pin(_ id: String) { selection.pinned = selection.pinned == id ? nil : id }
    private var retry: some View { action("Retry", p.accent, onRetry).help("Refresh the router ranking and ledger") }
    private func action(_ title: String, _ ink: Color, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { p.ink(title, 12, .medium, ink).padding(.horizontal, 10).frame(height: 26).atlasBorder(p) }.atlasButton(p).fixedSize()
    }
    private func message(_ title: String, _ detail: String, @ViewBuilder actions: () -> some View) -> some View {
        VStack(spacing: 6) {
            Text(title).font(p.display(17))
            p.caption(detail, size: 12).lineLimit(4)
            actions()
        }.multilineTextAlignment(.center).padding(.horizontal, 30).frame(maxWidth: .infinity, minHeight: 160)
    }
    private func verdict(_ race: RouterRace, _ pick: Lane) -> some View {
        let name = RouterText.profile(pick.id), verdict = race.verdict
        func headline(_ title: String, _ value: String, _ alignment: HorizontalAlignment) -> some View {
            p.micro(title).above(Text(value).font(p.display(25, weight: .bold)), alignment: alignment)
        }
        return VStack(alignment: .leading, spacing: 5) {
            headline(race.raceK > 1 ? "Route to · race of \(race.raceK)" : "Route to", name, .leading)
                .beside(headline("Done in", pick.done, .trailing), alignment: .bottom, spacing: nil, spacer: 8).lineLimit(1)
            p.caption(verdict, size: 11.5).lineLimit(1).minimumScaleFactor(0.85)
        }.padding(.horizontal, panelInset).padding(.top, 8).atlasLabel("Route to \(name), done in \(pick.done). \(verdict)")
    }
    private func disclosure(_ title: String, _ open: Bool, _ height: CGFloat, _ toggle: @escaping () -> Void,
                            @ViewBuilder detail: () -> some View) -> some View {
        Button(action: toggle) {
            p.row(height, spacing: 6) {
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(p.tertiary).rotationEffect(.degrees(open ? 90 : 0))
                p.micro(title, p.secondary).layoutPriority(1)
                detail()
            }
        }.atlasButton(p).accessibilityHint(open ? "Collapse" : "Expand")
    }
    private func laneDetail(_ lane: Lane, open: Bool) -> some View {
        let c = lane.candidate, status = c.status.rawValue, uncertainty = c.uncertainty.map { "±\(RouterText.percent($0))" }
        let note = c.quotaThrottled ? c.quotaReason ?? "held by a scheduler quota" : c.softYieldRecommended ? "soft yield recommended" : nil
        let brief = joined([c.liveWaitSeconds.map { $0 < 60 ? "no queue now" : "queue \(DurationText.precise($0)) now" },
                            c.histWaitSeconds.map { "typically \(DurationText.precise($0))" }, uncertainty])
        return VStack(spacing: 0) {
            disclosure("\(lane.name) · \(status)", open, 22, { pin(lane.id) }) {
                if let note { p.caption(note, size: 10.5, tint: p.status(c.quotaThrottled ? .busy : .partial)).lineLimit(1) }
                Spacer(minLength: 6)
                if open { p.micro("Pinned") } else if note == nil { p.caption(brief, size: 10.5, tint: p.tertiary).lineLimit(1) }
            }.accessibilityLabel(joined([lane.name, status.lowercased(), note, brief], separator: ", "))
            if open { laneFigures(lane, uncertainty) }
        }
    }
    private func laneFigures(_ lane: Lane, _ uncertainty: String?) -> some View {
        let c = lane.candidate, gap = lane.gaps.first.map { "\($0.node ?? "node") \($0.size)\($0.sliceOnly ? " slice" : "")" }
        let free = joined([c.freeGPUs.map(String.init), c.largestFreeNodeGPUs.flatMap { most in c.maxNodeGPUs.map { "freest node \(most) of \($0)" } }])
        let penalty = joined([c.fragmentationPenaltySeconds > 0 ? "fragmenting \(DurationText.precise(c.fragmentationPenaltySeconds))" : nil,
                              c.peerImpactPenaltySeconds > 0 ? "peers \(DurationText.precise(c.peerImpactPenaltySeconds))" : nil])
        let history = joined([c.observations.map { "\($0.formatted()) jobs" }, c.priorWeight.map { "\(RouterText.percent($0)) weight" }])
        func figures(_ width: CGFloat, _ rows: [(String, String?)]) -> some View {
            VStack(spacing: 0) {
                ForEach(rows.indices, id: \.self) { i in
                    p.row(15, spacing: 6, inset: 0) {
                        p.micro(rows[i].0).atlasCell(width)
                        p.caption(rows[i].1.flatMap { $0.isEmpty ? nil : $0 } ?? "—", size: 10.5).lineLimit(1).minimumScaleFactor(0.85)
                        Spacer(minLength: 0)
                    }
                }
            }
        }
        return HStack(alignment: .top, spacing: 16) {
            figures(78, [("Queue now", c.liveWaitSeconds.map(DurationText.precise)), ("Typical", joined([c.histWaitSeconds.map(DurationText.precise), uncertainty], separator: " ")),
                             ("History", history), ("Walltime", c.recommendedWalltimeSeconds.map(DurationText.precise))])
            figures(66, [("Free GPUs", free), ("Pending", "\(c.ownPending ?? 0) yours · \(c.otherPending ?? 0) peers"),
                             ("Penalty", penalty.isEmpty ? "none" : penalty), ("Idle gap", gap ?? "none")])
        }.padding(.vertical, 3).betweenRules(p).padding(.horizontal, panelInset).accessibilityElement(children: .combine)
    }
    private func command(_ query: RouterQuery) -> some View {
        let command = query.cliCommand
        return HStack(spacing: 6) {
            Text(query.cliLines(width: 58)).atlasMono(9.5).foregroundStyle(p.secondary).lineLimit(3).textSelection(.enabled).atlasCell()
            AtlasCopyButton(command: command, accessibilityTitle: "Copy acquire command", palette: p) { copied in
                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc").font(p.text(11, weight: .medium))
                    .foregroundStyle(copied ? p.status(.idle) : p.primary).frame(width: 63, height: 24)
            }.id(command).help("Copy the command that acquires this lease")
        }.padding(.leading, 9).padding(.trailing, 4).padding(.vertical, 5).background(p.background, in: .rect(cornerRadius: 4))
            .atlasBorder(p).padding(.horizontal, panelInset).padding(.vertical, 7)
    }
    private var ledger: some View {
        let rows = HarnessLeaseRow.rows(leases: store.leases, board: store.board), open = preferences.routerShowsLedger
        let agents = store.board?.agents ?? [], claims = store.board?.claims ?? [], loaded = store.hasLoadedHarness
        func count(_ n: Int, _ name: String) -> String { "\(n) \(name)\(n == 1 ? "" : "s")" }
        let summary = joined([store.routing?.calibration.flatMap { $0.n > 0 ? $0.maeSeconds : nil }.map { "forecast ±\(DurationText.precise($0))" },
            loaded ? count(rows.count, "lease") : nil, agents.isEmpty ? nil : count(agents.count, "agent"), claims.isEmpty ? nil : count(claims.count, "claim"),
            store.routing?.observedAt.map { "seen \(DurationText.age(from: $0, to: now)) ago" }])
        return VStack(spacing: 0) {
            p.insetRule
            disclosure("Ledger", open, 28, { preferences.routerShowsLedger.toggle() }) {
                Spacer(minLength: 8)
                p.caption(summary).lineLimit(1)
            }.accessibilityLabel("Ledger: \(summary)")
            if open {
                if let routing = store.routing {
                    calibration(routing)
                    if loaded || store.harnessError != nil { p.insetRule }
                }
                if let error = store.harnessError { notice(error + (rows.isEmpty ? "" : " Showing the last reading."), retry: true) }
                if loaded {
                    if rows.isEmpty, store.harnessError == nil { notice(store.leases == nil && store.board == nil ? "This hub publishes no lease registry or board." : "No retained leases.") }
                    ForEach(rows, content: lease)
                    ForEach(agents) { board("agent", $0.id, joined([$0.client, $0.project, $0.summary]), $0.status) }
                    ForEach(claims) { claim in
                        board("claim", claim.title ?? claim.id, joined([claim.project, claim.owner]), claim.jobID.map { "#\($0)" } ?? claim.status)
                            .help(joined([claim.id, claim.leaseID]))
                    }
                }
            }
        }
    }
    private func notice(_ text: String, retry: Bool = false) -> some View {
        p.badge(retry ? .busy : .unknown, spacing: 8) {
            p.caption(text, size: 11.5).lineLimit(2)
            Spacer(minLength: 0)
            if retry { self.retry }
        }.padding(.horizontal, panelInset).frame(minHeight: 24)
    }
    private func entry(_ title: String, @ViewBuilder fields: () -> some View) -> some View {
        Text(title).atlasMono(10).foregroundStyle(p.tertiary).atlasCell(50).beside(fields()).padding(.horizontal, panelInset).frame(height: 24)
            .font(p.text(11.5)).foregroundStyle(p.secondary).lineLimit(1).accessibilityElement(children: .combine)
    }
    private func calibration(_ routing: RouterState) -> some View {
        entry("forecast") {
            if let c = routing.calibration, c.n > 0 {
                Text(joined(["n \(c.n.formatted())", c.maeSeconds.map { "MAE \(DurationText.precise($0))" }, c.biasSeconds.map { "bias \(DurationText.signed($0))" },
                    c.within5mRate.map { "≤5m \(RouterText.percent($0))" }, c.within2xRate.map { "≤2× \(RouterText.percent($0))" }])).atlasMono().minimumScaleFactor(0.85)
            } else { Text("Awaiting the first calibrated acquisition") }
            Spacer(minLength: 0)
            if let samples = routing.observations { p.caption("\(samples.formatted()) samples", tint: p.tertiary) }
        }
    }
    private static let leaseStates: [String: NodeStatus] = ["held": .idle, "active": .idle, "running": .idle,
        "acquiring": .partial, "pending": .partial, "submitted": .partial, "retiring": .drain, "retired": .drain, "draining": .drain]
    private func lease(_ row: HarnessLeaseRow) -> some View {
        let status = Self.leaseStates[row.state?.lowercased() ?? "", default: .unknown]
        let name = joined([row.profile.map { RouterText.profile($0, short: true) }, row.node])
        let expiry = row.isStale ? "stale" : row.expiresAt.map { DurationText.remaining(until: $0, now: now) } ?? row.timeLeft.map { "\($0) left" } ?? "—"
        return entry("lease") {
            p.ink(name.isEmpty ? "—" : name, 12, .semibold, p.primary).atlasCell(84)
            p.micro(row.isStale ? "stale" : row.state ?? "unknown", p.status(row.isStale ? .busy : status)).atlasCell(66)
            Text(row.occupancy ?? "").atlasCell()
            Text(row.jobID.map { "#\($0)" } ?? "").atlasMono().atlasCell(58, .trailing)
            Text(expiry).foregroundStyle(row.isStale ? p.status(.busy) : p.secondary).atlasCell(70, .trailing)
        }.help(joined([row.label, row.owner.map { "held by \($0)" }, row.id]))
    }
    private func board(_ kind: String, _ title: String, _ detail: String, _ trailing: String?) -> some View {
        entry(kind) {
            p.ink(title, 12, .medium, p.primary).truncationMode(.middle).layoutPriority(1)
            Text(detail).atlasCell()
            Text(trailing ?? "").atlasMono()
        }
    }
}
private struct RouterDial<Value: Hashable>: View {
    let title: String, options: [Value]
    @Binding var selection: Value
    let p: AppPalette, name: (Value) -> String
    @State private var pointer = (hovered: false, scrubbing: false)
    var body: some View {
        GeometryReader { proxy in
            VStack(alignment: .leading, spacing: 1) {
                p.micro(title)
                Text(name(selection)).font(p.display(14, weight: .bold)).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                Canvas { c, size in
                    let base = size.height - 1
                    c.atlasLine(0, base, size.width, base, p.tertiary.opacity(0.7), 0.6)
                    for i in options.indices {
                        let x = 3 + CGFloat(i) * (size.width - 6) / CGFloat(max(1, options.count - 1))
                        if options[i] == selection { c.atlasBox(x - 2, 0, 4, size.height, p.accent, radius: 1.2) }
                        else { c.atlasLine(x, base - 4, x, base, p.secondary.opacity(0.8), 0.8) }
                    }
                }.frame(height: 8)
            }.padding(.horizontal, 8).padding(.vertical, 6).frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
                .background(pointer.hovered || pointer.scrubbing ? p.elevated : .clear).contentShape(Rectangle()).onHover { pointer.hovered = $0 }
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    if abs(value.translation.width) > 3 { pointer.scrubbing = true }
                    if pointer.scrubbing { select(value.location.x, proxy.size.width) }
                }.onEnded { value in
                    if pointer.scrubbing { pointer.scrubbing = false }
                    else if options.count == 2 { set(1 - index) } else { select(value.location.x, proxy.size.width) }
                })
        }.accessibilityElement().accessibilityLabel(title).accessibilityValue(name(selection))
            .accessibilityAdjustableAction { set(min(max(0, index + ($0 == .increment ? 1 : -1)), options.count - 1)) }
    }
    private var index: Int { options.firstIndex(of: selection) ?? 0 }
    private func select(_ x: CGFloat, _ width: CGFloat) {
        let fraction = min(1, max(0, (x - 11) / max(1, width - 22)))
        set(Int((fraction * CGFloat(options.count - 1)).rounded()))
    }
    private func set(_ index: Int) { if options[index] != selection { selection = options[index] } }
}
