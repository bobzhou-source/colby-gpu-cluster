import Foundation
import Observation
import os
import XCTest
@testable import ColbyGPUCluster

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
