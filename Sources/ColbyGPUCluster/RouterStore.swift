import Foundation
import Observation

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
    @ObservationIgnored private var socketPath: String?
    @ObservationIgnored private var routeGeneration = 0
    @ObservationIgnored private var harnessGeneration = 0

    init(feeds: Feeds = .hub) {
        self.feeds = feeds
    }

    /// Latest call wins: an answer to a superseded or cancelled question is dropped.
    func route(_ query: RouterQuery, socketPath: String) async {
        select(socketPath)
        routeGeneration &+= 1
        let generation = routeGeneration
        do {
            let next = try await feeds.router(socketPath, query)
            guard generation == routeGeneration, !Task.isCancelled else { return }
            routing = next
            routedQuery = query
            routerError = nil
        } catch is CancellationError {
        } catch {
            guard generation == routeGeneration, !Task.isCancelled else { return }
            // A ranking for a different question would mislead; the same question's stays as last known.
            if routedQuery != query {
                routing = nil
                routedQuery = nil
            }
            routerError = Self.message(for: error)
        }
    }

    func refreshHarness(socketPath: String) async {
        select(socketPath)
        harnessGeneration &+= 1
        let generation = harnessGeneration
        let feeds = feeds
        do {
            async let leaseStatus = feeds.leases(socketPath)
            async let brief = feeds.board(socketPath)
            let next = try await (leaseStatus, brief)
            guard generation == harnessGeneration, !Task.isCancelled else { return }
            leases = next.0
            board = next.1
            harnessError = nil
            hasLoadedHarness = true
        } catch is CancellationError {
        } catch {
            guard generation == harnessGeneration, !Task.isCancelled else { return }
            harnessError = Self.message(for: error)
            hasLoadedHarness = true
        }
    }

    /// State read from one hub says nothing about another.
    private func select(_ path: String) {
        guard path != socketPath else { return }
        socketPath = path
        routeGeneration &+= 1
        harnessGeneration &+= 1
        routing = nil
        routedQuery = nil
        routerError = nil
        leases = nil
        board = nil
        harnessError = nil
        hasLoadedHarness = false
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
