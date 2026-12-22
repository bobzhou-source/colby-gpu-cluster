import Foundation
import Observation
import SwiftUI

struct RouterQuery: Hashable, Sendable {
    enum Role: String, CaseIterable, Sendable {
        case train, eval
    }
    static let vramOptions = [24, 40, 80, 120], durationOptions = [10, 30, 60, 180, 480]
    static let gpuOptions = [1, 2, 4], hostMemoryOptions = [0, 10, 32, 64], sliceMinutes = 20
    let minVRAMGB, durationMinutes, gpus: Int
    let role: Role, hostMemoryGB: Int?, checkpointable: Bool
    init(minVRAMGB: Int = 40, durationMinutes: Int = 30, role: Role = .train, gpus: Int = 1,
         hostMemoryGB: Int? = nil, checkpointable: Bool = false) {
        (self.minVRAMGB, self.durationMinutes, self.gpus) = (max(1, minVRAMGB), max(1, durationMinutes), max(1, gpus))
        (self.role, self.checkpointable, self.hostMemoryGB) = (role, checkpointable, hostMemoryGB.positive)
    }
    var endpoint: String {
        var path = "/v1/router/state?min_vram_gb=\(minVRAMGB)&duration_minutes=\(durationMinutes)&gpus=\(gpus)&role=\(role.rawValue)"
        if let hostMemoryGB { path += "&host_mem_mib=\(hostMemoryGB * 1_024)" }
        if checkpointable { path += "&min_slice_minutes=\(Self.sliceMinutes)" }
        return path
    }
    var brief: String {
        joined([counted(gpus, "GPU"), "\(minVRAMGB) GB", ShellText.duration(durationMinutes * 60), role == .eval ? "evaluation" : nil], separator: ", ")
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
        return ClusterIdentity.trimmed(raw).nonEmpty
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
enum RouterCandidateStatus: String, Sendable { case immediate = "Starts right away", freeNow = "Free now", backfill = "Fits an opening", quota = "You are at your limit", queued = "Has a queue" }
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
            (partial[i].fitsFull, partial[i].sliceOnly) = (false, true)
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
        if !stale.isEmpty {
            let listed = Set(leases.lazy.map(\.id))
            leases.append(contentsOf: stale.lazy.filter { !listed.contains($0.id) })
        }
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
    var profile, node, state, occupancy, jobID, jobLabel, purpose, owner, timeLeft: String?, expiresAt: Date?, isStale = false
    var label: String? { purpose ?? jobLabel }
    static func rows(leases: HarnessLeaseStatus?, board: BoardBrief?) -> [Self] {
        let gpus = board?.gpus ?? []
        var remaining = Dictionary(gpus.lazy.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func merge(_ lease: HarnessLease, _ gpu: BoardGPU?) -> Self {
            Self(id: lease.id, profile: lease.profile ?? gpu?.profile, node: gpu?.node ?? lease.node,
                state: lease.state ?? gpu?.leaseState, occupancy: gpu?.occupancy, jobID: lease.jobID ?? gpu?.jobID,
                jobLabel: lease.jobLabel ?? gpu?.jobLabel, purpose: gpu?.purpose, owner: gpu?.owner,
                timeLeft: gpu?.timeLeft, expiresAt: lease.expiresAt ?? gpu?.expiresAt, isStale: lease.isStale)
        }
        var rows = (leases?.leases ?? []).map { merge($0, remaining.removeValue(forKey: $0.id)) }
        for gpu in gpus where remaining[gpu.id] != nil { rows.append(merge(.init(id: gpu.id), gpu)) }
        return rows
    }
}
enum RouterText {
    static func time(_ seconds: Double) -> String { ShellText.duration(Int(min(max(0, seconds), 1e9).rounded())) }
    static func percent(_ fraction: Double) -> String { "\(Int((min(max(fraction, 0), 9.99) * 100).rounded()))%" }
    static func speed(_ multiple: Double) -> String {
        let tenths = (max(0, multiple) * 10).rounded() / 10
        return tenths == tenths.rounded() ? "\(Int(tenths))×" : "\(tenths)×"
    }
    static func profile(_ profile: String) -> String { GPUTier(rawValue: profile) == .other ? "Other GPU" : profile.uppercased() }
    static func article(_ name: String, count: Int) -> String {
        if count > 1 { return "\(count) \(name)\(name == "MIG slice" ? "s" : " GPUs")" }
        return "\(name != "MIG slice" && "AEFHILMNORSX8".contains(name.prefix(1)) ? "an" : "a") \(name)"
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
        case HubSocketError.systemCall("connect", _): "The local hub is not running."
        case HubSocketError.badStatus(404): "This version of the local hub cannot estimate times."
        case HubSocketError.badStatus(503): "The local hub does not have what it needs for an estimate yet."
        case HubSocketError.badStatus(400): "The local hub did not accept this request."
        case is DecodingError: "The local hub sent an estimate this app cannot read."
        default: error.localizedDescription
        }
    }
}

// MARK: - Comparing the options
struct RouterRace: Equatable, Sendable {
    struct Gap: Equatable, Sendable { let node: String?, seconds: Double, sliceOnly: Bool }
    struct Lane: Equatable, Identifiable, Sendable {
        let candidate: RouterCandidate, rank: Int, isRacer: Bool, speed: Double?, gaps: [Gap]
        var id: String { candidate.id }
        var start: Double { candidate.waitSeconds }
        var finish: Double { candidate.totalSeconds }
        var startsNow: Bool { start < 60 }
        var name: String { ShellText.typeName(id, RouterText.profile(id)) }
        var done: String { RouterText.time(finish) }
        /// Why the router ranks this below an option that finishes later. Its score is time plus these penalties.
        var objection: String {
            if candidate.quotaThrottled { return "you are at your limit for it" }
            let split = candidate.fragmentationPenaltySeconds, peers = candidate.peerImpactPenaltySeconds
            if split <= 0, peers <= 0 { return "the router ranks it lower without giving a reason" }
            return split >= peers ? "it would break up a machine that bigger jobs may need whole" : "it would hold up other people’s jobs"
        }
    }
    let lanes: [Lane], raceK: Int
    var winner: Lane? { lanes.first }
    var horizon: Double { max(1, lanes.lazy.map(\.finish).max() ?? 1) }
    init(estimate: RouterEstimate, query: RouterQuery) {
        let field = estimate.candidates, hedge = min(max(1, estimate.hedgeK ?? 1), max(1, field.count))
        let open = field.prefix(hedge).indices.filter { !field[$0].quotaThrottled }, racers = hedge > 1 && !open.isEmpty ? open : [0]
        raceK = racers.count
        lanes = field.enumerated().map { i, candidate in
            Lane(candidate: candidate, rank: i + 1, isRacer: racers.contains(i),
                 speed: candidate.computeSeconds > 0 ? Double(query.durationMinutes) * 60 / candidate.computeSeconds : nil, gaps: Self.gaps(candidate))
        }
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
    func answer(gpus: Int) -> String {
        guard let pick = winner else { return "" }
        return "Use \(RouterText.article(pick.name, count: gpus)). Should finish in about \(pick.done)."
    }
    var why: String {
        guard let pick = winner else { return "" }
        let rivals = lanes.dropFirst(), sooner = Self.sooner(than: pick, in: rivals)
        var text: String
        if pick.startsNow {
            text = pick.gaps.first.map { "It can start now in a \(RouterText.time($0.seconds)) opening\($0.node.map { " on \($0)" } ?? "") before the next job." } ?? "It can start now."
        } else { text = "It waits about \(RouterText.time(pick.start)), then runs for \(RouterText.time(pick.candidate.computeSeconds))." }
        if let sooner {
            let name = RouterText.article(sooner.name, count: 1)
            text += " \(name.prefix(1).uppercased() + name.dropFirst()) finishes sooner, in \(sooner.done), but \(sooner.objection)."
        } else if let rival = rivals.min(by: { $0.finish < $1.finish }), rival.finish - pick.finish >= 60 {
            text += " The next best, \(rival.name), would finish \(RouterText.time(rival.finish - pick.finish)) later."
        }
        if raceK > 1 {
            let names = ShellText.list(lanes.filter(\.isRacer).map(\.name))
            text += " You could also ask for \(names) together and keep the first to start."
        }
        return text
    }
    /// The soonest option ranked below the pick, preferring one the user is allowed to start.
    private static func sooner(than pick: Lane, in rivals: ArraySlice<Lane>) -> Lane? {
        let found = rivals.filter { pick.finish - $0.finish >= 60 }.sorted { $0.finish < $1.finish }
        return found.first { !$0.candidate.quotaThrottled } ?? found.first
    }
}
/// Free GPUs that satisfy a request, read from the same snapshot as the header.
struct FreeMatch: Equatable, Identifiable {
    let id, node, hardware, state: String, plotID: String?
    /// The smallest card that fits comes first, which leaves the big ones for jobs that need them.
    static func matches(_ snapshot: ClusterSnapshot?, _ query: RouterQuery) -> [Self] {
        var found: [(memory: Double, match: Self)] = []
        for node in (snapshot?.nodes ?? []).sorted(by: ClusterNode.nameOrder) where node.acceptsAllocations {
            let plots = CityAtlasLayout.plotIDs(for: node)
            var offset = 0
            for resource in node.gres {
                defer { offset += max(0, resource.count) }
                let memory = ShellText.memory(resource)
                guard let free = resource.free, free >= query.gpus, memory >= Double(query.minVRAMGB) else { continue }
                found.append((memory, Self(id: "\(node.name):\(resource.gpuType)", node: node.name, hardware: ShellText.hardware(resource),
                                           state: "\(free) free", plotID: plots.indices.contains(offset) ? plots[offset] : nil)))
            }
        }
        return found.enumerated().sorted { ($0.element.memory, $0.offset) < ($1.element.memory, $1.offset) }.map(\.element.match)
    }
}
struct CityRoute: Equatable, Sendable {
    struct Stop: Equatable, Sendable { let rank: Int, isRacer: Bool, name: String }
    static let stopLimit = 3
    let stops: [String: Stop], gapNodes: Set<String>, summary: String
    init?(race: RouterRace, query: RouterQuery) {
        guard let winner = race.winner else { return nil }
        stops = Dictionary(race.lanes.prefix(Self.stopLimit).lazy.map {
            ($0.id.lowercased(), Stop(rank: $0.rank, isRacer: $0.isRacer, name: $0.name))
        }, uniquingKeysWith: { first, _ in first })
        gapNodes = Set(winner.gaps.lazy.compactMap(\.node))
        summary = "\(winner.name), done in about \(winner.done) (\(query.brief))"
    }
    func stop(profile: String?) -> Stop? { profile.flatMap { stops[$0.lowercased()] } }
}

// MARK: - Plan a job
struct RouterView: View {
    let store: RouterStore, socketPath: String?, sourceName: String, now: Date, palette: AppPalette
    @Bindable var preferences: AppPreferences
    let snapshot: ClusterSnapshot?, isStale: Bool
    let onFocus: (String?) -> Void, onUseHub: () -> Void, onRetry: () -> Void
    @State private var showsOptions = false
    @State private var opened: String?
    private var p: AppPalette { palette }
    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    question
                    options
                    p.rule
                    if socketPath == nil { noHub } else { result }
                    if socketPath != nil { p.rule.padding(.top, 8); ledger.id("ledger") }
                }.padding(.bottom, 8)
            }.onChange(of: preferences.routerShowsLedger) { _, open in
                if open { Task { @MainActor in scroll.scrollTo("ledger", anchor: .top) } }
            }
        }
    }
    private var question: some View {
        HStack(spacing: 5) {
            p.body("I need")
            pick("Number of GPUs on one machine", RouterQuery.gpuOptions, $preferences.routerGPUs) { "\($0)" }
            p.body(preferences.routerGPUs == 1 ? "GPU with at least" : "GPUs with at least")
            pick("Least memory per GPU", RouterQuery.vramOptions, $preferences.routerMinVRAMGB) { "\($0) GB" }
            p.body("for about")
            pick("Run time on a typical GPU", RouterQuery.durationOptions, $preferences.routerDurationMinutes) { ShellText.duration($0 * 60) }
        }.lineLimit(1).fixedSize().padding(.horizontal, panelInset).padding(.top, 12).padding(.bottom, 4)
    }
    private func pick<T: Hashable>(_ label: String, _ values: [T], _ selection: Binding<T>, _ name: @escaping (T) -> String) -> some View {
        Menu {
            Picker(label, selection: selection) { ForEach(values, id: \.self) { Text(name($0)).tag($0) } }.pickerStyle(.inline).labelsHidden()
        } label: {
            p.body(name(selection.wrappedValue), .semibold).padding(.horizontal, 7).frame(height: 24)
                .background(p.elevated).overlay(alignment: .bottom) { Rectangle().fill(p.secondary).frame(height: 1) }
        }.menuStyle(.button).shellButton(p).menuIndicator(.hidden).fixedSize().help(label)
            .accessibilityLabel(label).accessibilityValue(name(selection.wrappedValue))
    }
    private var options: some View {
        let query = preferences.routerQuery
        let chosen = joined([query.role == .eval ? "Evaluation" : nil, query.hostMemoryGB.map { "\($0) GB RAM" }, query.checkpointable ? "checkpoints" : nil], separator: ", ")
        return ShellDisclosure(title: "More options", summary: chosen.nonEmpty, palette: p, open: $showsOptions) {
            VStack(alignment: .leading, spacing: 8) {
                option("Kind of job", "Evaluation jobs prefer the smaller GPUs") {
                    pick("Kind of job", RouterQuery.Role.allCases, $preferences.routerRole) { $0 == .train ? "Training" : "Evaluation" }
                }
                option("RAM on the machine", "Automatic uses the default for each GPU type") {
                    pick("RAM on the machine", RouterQuery.hostMemoryOptions, $preferences.routerHostMemoryGB) { $0 > 0 ? "\($0) GB" : "Automatic" }
                }
                option("Saves checkpoints", "If yes, it can also use free openings of \(RouterQuery.sliceMinutes) min or more") {
                    pick("Saves checkpoints", [false, true], $preferences.routerCheckpointable) { $0 ? "Yes" : "No" }
                }
            }.padding(.horizontal, panelInset).padding(.bottom, 12)
        }
    }
    private func option(_ title: String, _ hint: String, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) { p.body(title); p.caption(hint) }
            Spacer(minLength: 8)
            control()
        }
    }

    // MARK: Result
    @ViewBuilder private var result: some View {
        let query = preferences.routerQuery
        if let routing = store.routing {
            let asked = store.routedQuery ?? query, race = RouterRace(estimate: routing.estimate, query: asked)
            if race.winner != nil { answer(race, asked, query) } else {
                let names = routing.estimate.unqualifiedGRES.map { ShellText.typeName($0.gpuProfile, RouterText.profile($0.gpuProfile)) }
                let skipped = names.isEmpty ? "" : " Estimates do not cover \(ShellText.list(names))."
                unanswered("No GPU type fits this request.", "Ask for less memory or fewer GPUs." + skipped) {}
            }
        } else if let error = store.routerError {
            unanswered("No time estimate right now.", error) { button("Try again", onRetry).help("Asks for the estimate and reservations again") }
        } else {
            HStack(spacing: 8) { ProgressView().controlSize(.small); p.body("Working out the quickest option", .regular, p.secondary) }
                .frame(maxWidth: .infinity, minHeight: 120)
        }
    }
    private var noHub: some View {
        unanswered("No time estimate from this source.", "Estimates and reservations come from the local hub. The app is reading \(sourceName).") {
            HStack(spacing: 8) {
                button("Use the local hub", onUseHub)
                SettingsLink { label("Settings…") }.shellButton(p)
            }
        }
    }
    private func answer(_ race: RouterRace, _ asked: RouterQuery, _ query: RouterQuery) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let error = store.routerError { notice("\(error) Showing the last estimate.", retry: true).background(p.elevated) }
            VStack(alignment: .leading, spacing: 4) {
                Text(race.answer(gpus: asked.gpus)).font(p.text(15, .semibold)).fixedSize(horizontal: false, vertical: true)
                p.body(race.why, .regular, p.secondary).fixedSize(horizontal: false, vertical: true)
                command(query).padding(.top, 8)
            }.padding(.horizontal, panelInset).padding(.vertical, 12)
            HStack { p.heading("Compare"); Spacer(minLength: 8); p.caption("Hollow bar: waiting. Solid bar: running.") }.padding(.horizontal, panelInset).padding(.bottom, 4)
            ForEach(race.lanes) { lane($0, race) }
        }.opacity(asked == query ? 1 : 0.5)
    }
    private func unanswered(_ title: String, _ detail: String, @ViewBuilder actions: () -> some View) -> some View {
        let query = preferences.routerQuery, matches = FreeMatch.matches(snapshot, query)
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(p.text(15, .semibold))
                p.body(detail, .regular, p.secondary).fixedSize(horizontal: false, vertical: true)
                actions().padding(.top, 8)
            }.padding(.horizontal, panelInset).padding(.vertical, 12)
            if snapshot != nil {
                p.heading(isStale ? "Free at the last update, without a time estimate" : "Free now, without a time estimate").padding(.horizontal, panelInset).padding(.bottom, 4)
                if matches.isEmpty { p.body("No free GPU fits this request.", .regular, p.secondary).padding(.horizontal, panelInset).frame(height: 28) }
                ForEach(matches) { match in
                    Button { onFocus(match.plotID) } label: {
                        HStack(spacing: 8) {
                            p.body(match.hardware, .medium)
                            p.body(match.node, .regular, p.secondary)
                            Spacer(minLength: 8)
                            p.body(match.state, .regular, p.status(.idle))
                        }.lineLimit(1).padding(.horizontal, panelInset).frame(height: 32)
                    }.shellButton(p).accessibilityHint("Shows this machine in the city")
                }
                if socketPath != nil, !matches.isEmpty { command(query).padding(.horizontal, panelInset).padding(.top, 8) }
            }
        }
    }
    private func label(_ title: String) -> some View {
        p.body(title, .medium).padding(.horizontal, 12).frame(height: 28).overlay(Rectangle().strokeBorder(p.secondary))
    }
    private func button(_ title: String, _ run: @escaping () -> Void) -> some View { Button(action: run) { label(title) }.shellButton(p).fixedSize() }
    private func command(_ query: RouterQuery) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ShellCopyButton(title: "Copy command", command: query.cliCommand, accessibilityTitle: "Copy the command that reserves this GPU", palette: p).id(query)
            Text(query.cliLines(width: 58)).font(.system(size: 11, design: .monospaced)).foregroundStyle(p.secondary).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
    private func lane(_ lane: RouterRace.Lane, _ race: RouterRace) -> some View {
        let c = lane.candidate, open = opened == lane.id, first = lane.rank == 1
        let start = c.quotaThrottled ? "at your limit" : lane.startsNow ? "starts now" : "waits \(RouterText.time(lane.start))"
        return VStack(spacing: 0) {
            Button { opened = open ? nil : lane.id } label: {
                HStack(spacing: 8) {
                    p.body(lane.name, first ? .semibold : .regular).frame(width: 76, alignment: .leading)
                    p.caption(start, c.quotaThrottled ? p.tint(.fault) : nil).frame(width: 92, alignment: .leading)
                    Canvas { context, size in
                        // One linear time scale for every row: hollow is waiting, solid is running.
                        let wait = (size.width * lane.start / race.horizon).rounded(), end = max(wait + 2, (size.width * lane.finish / race.horizon).rounded())
                        if wait > 2 { context.stroke(Path(CGRect(x: 0.5, y: 0.5, width: wait - 1, height: size.height - 1)), with: .color(p.secondary)) }
                        context.fill(Path(CGRect(x: wait, y: 0, width: end - wait, height: size.height)), with: .color(first ? p.primary : p.masonry))
                    }.frame(height: 8).accessibilityHidden(true)
                    p.body(lane.done, first ? .semibold : .regular).frame(width: 78, alignment: .trailing)
                }.lineLimit(1).padding(.horizontal, panelInset).frame(height: 32)
            }.shellButton(p).accessibilityLabel("\(lane.name), \(start), done in \(lane.done)").accessibilityHint(open ? "Hide details" : "Show details")
                .help("\(lane.name): \(start), runs \(RouterText.time(c.computeSeconds)), done in \(lane.done)")
            if open { figures(lane) }
        }
    }
    private func figures(_ lane: RouterRace.Lane) -> some View {
        let c = lane.candidate, spread = c.uncertainty.map { "give or take \(RouterText.percent($0))" }
        let penalty = joined([c.fragmentationPenaltySeconds > 0 ? "\(RouterText.time(c.fragmentationPenaltySeconds)) for splitting a machine" : nil,
                              c.peerImpactPenaltySeconds > 0 ? "\(RouterText.time(c.peerImpactPenaltySeconds)) for delaying others" : nil], separator: ", ")
        let rows: [(String, String?)] = [
            ("Status", joined([c.status.rawValue, c.quotaThrottled ? c.quotaReason : nil, c.softYieldRecommended ? "consider leaving it to others" : nil,
                               lane.isRacer && (store.routing?.estimate.hedgeK ?? 1) > 1 ? "worth asking for alongside others" : nil], separator: ", ")),
            ("Wait now", c.liveWaitSeconds.map { $0 < 60 ? "none" : RouterText.time($0) }),
            ("Usual wait", joined([c.histWaitSeconds.map { RouterText.time($0) }, spread], separator: ", ")),
            ("Running time", joined([RouterText.time(c.computeSeconds), lane.speed.map { "\(RouterText.speed($0)) speed" }], separator: ", ")),
            ("Time limit to ask for", c.recommendedWalltimeSeconds.map { RouterText.time($0) }),
            ("Free GPUs", c.freeGPUs.map { free in free == 0 ? "none" : "\(free)" + (c.largestFreeNodeGPUs.map { ", at most \($0) on one machine" } ?? "") }),
            ("Already waiting", joined([c.ownPending.positive.map { "\(counted($0, "job")) of yours" }, c.otherPending.positive.map { "\(counted($0, "job")) from other people" }], separator: ", ").nonEmpty ?? "nobody"),
            ("Openings", lane.gaps.map { "\(RouterText.time($0.seconds))\($0.node.map { " on \($0)" } ?? "")\($0.sliceOnly ? ", only with checkpoints" : "")" }.joined(separator: "; ")),
            ("Penalty", penalty),
            ("Based on", c.observations.map { "\($0.formatted()) past job\($0 == 1 ? "" : "s")" })]
        return Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 4) {
            ForEach(rows.indices, id: \.self) { i in
                if let value = rows[i].1?.nonEmpty {
                    GridRow { p.caption(rows[i].0); p.caption(value, p.primary).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading) }
                        .accessibilityElement(children: .combine)
                }
            }
        }.padding(.horizontal, panelInset).padding(.vertical, 8).background(p.background)
    }

    // MARK: Reservations and agents
    private var ledger: some View {
        let rows = HarnessLeaseRow.rows(leases: store.leases, board: store.board)
        let agents = store.board?.agents ?? [], claims = store.board?.claims ?? [], loaded = store.hasLoadedHarness
        let summary = joined([!loaded ? nil : rows.isEmpty && store.harnessError != nil ? "could not be read" : "\(rows.count) reserved", agents.isEmpty ? nil : counted(agents.count, "agent"),
                              claims.isEmpty ? nil : counted(claims.count, "task")], separator: ", ")
        return ShellDisclosure(title: "Reserved GPUs and agents", summary: summary.nonEmpty, palette: p, open: $preferences.routerShowsLedger) {
            VStack(alignment: .leading, spacing: 0) {
                if let error = store.harnessError { notice(error + (rows.isEmpty ? "" : " Showing the last reading."), retry: true) }
                if loaded, rows.isEmpty, store.harnessError == nil {
                    notice(store.leases == nil && store.board == nil ? "This hub does not list reservations or agents." : "No GPUs are reserved.")
                }
                ForEach(rows, content: lease)
                ForEach(agents) { entry($0.id, joined(["Agent", $0.client, $0.project, $0.summary], separator: ", "), $0.status) }
                ForEach(claims) { claim in
                    entry(claim.title ?? claim.id, joined(["Task", claim.project, claim.owner], separator: ", "), claim.jobID.map { "job \($0)" } ?? claim.status)
                        .help(joined([claim.id, claim.leaseID, claim.status], separator: "\n"))
                }
                if let routing = store.routing { calibration(routing) }
            }
        }
    }
    private func notice(_ text: String, retry: Bool = false) -> some View {
        HStack(spacing: 8) {
            p.caption(text, retry ? p.tint(.wait) : nil).lineLimit(2).help(text)
            Spacer(minLength: 0)
            if retry { button("Try again", onRetry) }
        }.padding(.horizontal, panelInset).frame(minHeight: 32)
    }
    private func entry(_ title: String, _ detail: String, _ trailing: String?, warns: Bool = false) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) { p.body(title, .medium).truncationMode(.middle); p.caption(detail) }
            Spacer(minLength: 0)
            p.caption(trailing ?? "", warns ? p.tint(.wait) : nil).fixedSize()
        }.lineLimit(1).padding(.horizontal, panelInset).frame(height: 40).accessibilityElement(children: .combine)
    }
    private func lease(_ row: HarnessLeaseRow) -> some View {
        let name = joined([row.profile.map { ShellText.typeName($0, RouterText.profile($0)) }, row.node], separator: " on ")
        let expiry = row.expiresAt.map { $0 <= now ? "expired" : "\(ShellText.age(now, at: $0)) left" } ?? row.timeLeft.map { "\($0) left" }
        let detail = joined([(row.state ?? "state unknown").capitalized, row.occupancy, row.label, row.jobID.map { "job \($0)" }], separator: ", ")
        return entry(name.isEmpty ? row.id : name, detail, row.isStale ? "not updating" : expiry, warns: row.isStale)
            .help(joined([row.label, row.owner.map { "Held by \($0)" }, row.id], separator: "\n"))
    }
    private func calibration(_ routing: RouterState) -> some View {
        let c = routing.calibration
        let score = c.flatMap { c in c.n > 0 ? joined([c.maeSeconds.map { "off by \(RouterText.time($0)) on average" }, c.within5mRate.map { "\(RouterText.percent($0)) within 5 min" }], separator: ", ") : nil }
        let help = joined([c.map { "\($0.n.formatted()) checked estimates" }, c?.biasSeconds.map { "Usually \(RouterText.time(abs($0))) too \($0 < 0 ? "low" : "high")" },
                           c?.within2xRate.map { "\(RouterText.percent($0)) within a factor of two" }], separator: "\n")
        return entry("How good the estimates are", score ?? "Not checked against a real job yet", routing.observedAt.map { "\(ShellText.age($0, at: now)) old" })
            .help(joined([help.nonEmpty, routing.observations.map { "Based on \($0.formatted()) past jobs" }], separator: "\n"))
    }
}
