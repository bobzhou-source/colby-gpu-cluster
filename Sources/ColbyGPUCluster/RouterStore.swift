import Foundation
import Observation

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
