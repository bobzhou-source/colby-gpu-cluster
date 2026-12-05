import Foundation
import Observation
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class AppShellTests: XCTestCase {
    func testSendableFetchClosureRecordsTrimmedHostThroughActor() async throws {
        let recorder = FetchHostRecorder()
        let fetch: @Sendable (ClusterSource) async throws -> ClusterSnapshot = { source in
            await recorder.record(source.identity)
            return .empty
        }
        let store = ClusterStore(fetchSnapshot: fetch)

        await store.refresh(host: "  colby  ")

        let hosts = await recorder.hosts
        XCTAssertEqual(hosts, ["ssh:colby"])
    }

    func testFailedRefreshKeepsLastGoodSnapshotAndExposesStaleWarning() async {
        let expected = try! SlurmParser.parseSnapshot("""
        ===SINFO===
        n7|idle|gpu:L4:1|gpu:L4:0(IDX:N/A)
        ===SQUEUE===
        ===RC=== 0 0
        """, now: Date(timeIntervalSince1970: 1_000))
        let store = ClusterStore(fetchSnapshot: { _ in expected })
        await store.refresh(host: "colby")

        store.fetchSnapshot = { _ in throw ClusterClientError.sshFailed(code: 255, message: "unreachable") }
        await store.refresh(host: "colby")

        XCTAssertEqual(store.snapshot.freeGPUs, 1)
        XCTAssertEqual(store.snapshot.totalGPUs, 1)
        XCTAssertNotNil(store.lastErrorAt)
        XCTAssertEqual(store.refreshState(at: Date(timeIntervalSince1970: 1_100), staleAfter: 500), .stale)
        XCTAssertEqual(store.menuBarStatus.text, "1/1")
        XCTAssertEqual(store.menuBarStatus.symbolName, "exclamationmark.triangle")
    }

    func testStatusClockPublishesOnlyWhenTheVisibleBadgeChanges() async throws {
        let observed = Date(timeIntervalSince1970: 1_000)
        let snapshot = try SlurmParser.parseSnapshot("""
        ===SINFO===
        n7|idle|gpu:L4:1|gpu:L4:0(IDX:N/A)
        ===SQUEUE===
        ===RC=== 0 0
        """, now: observed)
        let store = ClusterStore(fetchSnapshot: { _ in snapshot })
        await store.refresh(host: "colby")
        store.updateMenuBarStatus(at: observed)
        XCTAssertEqual(store.menuBarStatus.symbolName, "building.2.fill")
        let changed = expectation(description: "visible status became stale")
        withObservationTracking { _ = store.menuBarStatus } onChange: { changed.fulfill() }
        store.updateMenuBarStatus(at: observed.addingTimeInterval(120))
        XCTAssertEqual(store.menuBarStatus.symbolName, "building.2.fill")
        store.updateMenuBarStatus(at: observed.addingTimeInterval(121))
        await fulfillment(of: [changed], timeout: 0.1)
        XCTAssertEqual(store.menuBarStatus.symbolName, "clock.arrow.circlepath")
        withObservationTracking { _ = store.menuBarStatus } onChange: {
            XCTFail("An unchanged stale badge must not invalidate the status label")
        }
        store.updateMenuBarStatus(at: observed.addingTimeInterval(136))
    }

    func testRefreshQueuesLatestHostWhileCurrentFetchIsInFlight() async {
        let recorder = FetchHostRecorder()
        let releaseGate = FetchReleaseGate()
        let store = ClusterStore(fetchSnapshot: { source in
            await recorder.record(source.identity)
            if source.identity == "ssh:a" {
                await releaseGate.wait()
            }
            return .empty
        })

        let refreshTask = Task {
            await store.refresh(host: "a")
        }

        await recorder.waitForCount(1)
        await store.refresh(host: "intermediate")
        await store.refresh(host: "  b  ")
        var receivedHosts = await recorder.hosts
        XCTAssertEqual(receivedHosts, ["ssh:a"])

        await releaseGate.release()
        await refreshTask.value

        receivedHosts = await recorder.hosts
        XCTAssertEqual(receivedHosts, ["ssh:a", "ssh:b"])
    }

    func testWindowVisibilityDefaultsToVisible() {
        XCTAssertTrue(WindowVisibilityState().isVisible)
    }

    func testEmptyHostRefreshPolicyFetchesOnceWithoutScheduling() {
        XCTAssertEqual(
            RefreshLoopPolicy(configuration: RefreshConfiguration(host: "", enabled: true, interval: 20)),
            .refreshOnce
        )
    }

    func testStoredRefreshIntervalBelowMinimumClampsToSixtySeconds() {
        XCTAssertEqual(RefreshLoopPolicy.effectiveInterval(1), 60)
        XCTAssertEqual(RefreshLoopPolicy.effectiveInterval(5), 60)
        XCTAssertEqual(RefreshLoopPolicy.effectiveInterval(59), 60)
        XCTAssertEqual(RefreshLoopPolicy.effectiveInterval(60), 60)
        XCTAssertEqual(RefreshLoopPolicy.effectiveInterval(90), 90)
        XCTAssertEqual(RefreshLoopPolicy.effectiveInterval(600), 600)
        XCTAssertEqual(RefreshLoopPolicy.minimumInterval, 60)
        XCTAssertEqual(RefreshLoopPolicy.maximumInterval, 600)
    }

    func testAutomaticDelayDoublesPerFailureAndCapsAtFifteenMinutes() {
        XCTAssertEqual(RefreshLoopPolicy.automaticDelay(interval: 60, consecutiveFailures: 0), 60)
        XCTAssertEqual(RefreshLoopPolicy.automaticDelay(interval: 60, consecutiveFailures: 1), 120)
        XCTAssertEqual(RefreshLoopPolicy.automaticDelay(interval: 60, consecutiveFailures: 2), 240)
        XCTAssertEqual(RefreshLoopPolicy.automaticDelay(interval: 60, consecutiveFailures: 3), 480)
        XCTAssertEqual(RefreshLoopPolicy.automaticDelay(interval: 60, consecutiveFailures: 4), 900)
        XCTAssertEqual(RefreshLoopPolicy.automaticDelay(interval: 60, consecutiveFailures: 40), 900)
        XCTAssertEqual(RefreshLoopPolicy.automaticDelay(interval: 600, consecutiveFailures: 1), 900)
        // A stored value below the minimum backs off from the clamped base, not the raw one.
        XCTAssertEqual(RefreshLoopPolicy.automaticDelay(interval: 5, consecutiveFailures: 1), 120)
    }

    func testConsecutiveSnapshotFailuresGrowOnFailureAndResetOnSuccess() async {
        let shouldFail = FetchFailureSwitch()
        let store = ClusterStore(
            fetchSnapshot: { _ in
                if await shouldFail.value {
                    throw ClusterClientError.sshFailed(code: 255, message: "unreachable")
                }
                return .empty
            }
        )

        await store.refresh(host: "colby")
        XCTAssertEqual(store.consecutiveSnapshotFailures, 0)

        await shouldFail.set(true)
        await store.refresh(host: "colby")
        XCTAssertEqual(store.consecutiveSnapshotFailures, 1)
        await store.refresh(host: "colby")
        XCTAssertEqual(store.consecutiveSnapshotFailures, 2)

        await shouldFail.set(false)
        await store.refresh(host: "colby")
        XCTAssertEqual(store.consecutiveSnapshotFailures, 0)
    }

    func testStatusPageWithoutAURLReportsItsOwnConfigurationError() async {
        let recorder = FetchHostRecorder()
        let store = ClusterStore(fetchSnapshot: { source in
            await recorder.record(source.identity)
            return .empty
        })

        await store.refresh(source: .statusPage(url: "   "))

        XCTAssertEqual(store.errorMessage, "No status page URL configured — set one in Settings.")
        XCTAssertTrue(store.hasLoaded)
        let hosts = await recorder.hosts
        XCTAssertTrue(hosts.isEmpty)
    }

    func testBlankHostRefreshFinishesWithoutSpinnerAndReportsConfigurationError() async {
        let recorder = FetchHostRecorder()
        let store = ClusterStore(fetchSnapshot: { source in
            await recorder.record(source.identity)
            return .empty
        })

        await store.refresh(host: "  \n ")

        let hosts = await recorder.hosts
        XCTAssertTrue(hosts.isEmpty)
        XCTAssertTrue(store.hasLoaded)
        XCTAssertFalse(store.isRefreshing)
        XCTAssertEqual(store.refreshState(at: .now, staleAfter: 60), .unavailable)
        XCTAssertEqual(store.errorMessage, "No SSH host configured — set one in Settings.")
    }

    func testHiddenWindowUsesFrozenCanvasPolicy() {
        XCTAssertEqual(CityRenderUpdatePolicy(isWindowVisible: false), .frozenCanvases)
        XCTAssertEqual(CityRenderUpdatePolicy(isWindowVisible: true), .liveTimelines)
    }

    func testLaunchAtLoginKeepsToggleOnWhileApprovalIsPending() {
        XCTAssertEqual(
            LaunchAtLoginToggleState(serviceStatus: .requiresApproval),
            .approvalPending
        )
        XCTAssertTrue(LaunchAtLoginToggleState(serviceStatus: .requiresApproval).isOn)
    }

    func testShellTimestampLabelsDistinguishFailuresFromSuccessfulUpdates() {
        XCTAssertEqual(AppShellTimestampLabel.failurePrefix, "Failed ")
        XCTAssertEqual(AppShellTimestampLabel.successPrefix, "Last updated ")
    }
}

private actor FetchHostRecorder {
    private var recordedHosts: [String] = []
    private var waiters: [HostCountWaiter] = []

    var hosts: [String] {
        recordedHosts
    }

    func record(_ host: String) {
        recordedHosts.append(host)
        resumeReadyWaiters()
    }

    func waitForCount(_ count: Int) async {
        guard recordedHosts.count < count else { return }
        await withCheckedContinuation { continuation in
            waiters.append(HostCountWaiter(count: count, continuation: continuation))
        }
    }

    private func resumeReadyWaiters() {
        var pending: [HostCountWaiter] = []
        for waiter in waiters {
            if recordedHosts.count >= waiter.count {
                waiter.continuation.resume()
            } else {
                pending.append(waiter)
            }
        }
        waiters = pending
    }

    private struct HostCountWaiter {
        let count: Int
        let continuation: CheckedContinuation<Void, Never>
    }
}

private actor FetchReleaseGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var isReleased = false

    func wait() async {
        guard !isReleased else { return }
        await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func release() {
        isReleased = true
        continuation?.resume()
        continuation = nil
    }
}

private actor FetchFailureSwitch {
    private var shouldFail = false

    var value: Bool { shouldFail }

    func set(_ fail: Bool) {
        shouldFail = fail
    }
}
