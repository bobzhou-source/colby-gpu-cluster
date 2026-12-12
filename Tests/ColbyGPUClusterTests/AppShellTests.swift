import Foundation
import Observation
import SwiftUI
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
        XCTAssertEqual(store.refreshState(at: Date(timeIntervalSince1970: 1_100)), .stale)
        XCTAssertEqual(store.menuBarStatus.text, "1/1")
        XCTAssertEqual(store.menuBarStatus.symbolName, "exclamationmark.triangle")
    }

    func testIdenticalSnapshotDoesNotPublishContentChanges() async throws {
        let expected = try SlurmParser.parseSnapshot("""
        ===SINFO===
        n7|idle|gpu:L4:1|gpu:L4:0(IDX:N/A)
        ===SQUEUE===
        ===RC=== 0 0
        """)
        let store = ClusterStore(fetchSnapshot: { _ in expected }, preferences: AppPreferences(defaults: nil))
        await store.refresh(host: "colby")
        XCTAssertEqual(store.snapshot, expected)

        // A manual poll still starts/stops its spinner; its unchanged data must
        // not invalidate the menu label, scene, or other readers of the payload.
        withObservationTracking {
            _ = (store.snapshot, store.lastSuccessfulAt, store.gpuTelemetry, store.hasLoaded,
                 store.isCachedSnapshot, store.errorMessage, store.lastErrorAt, store.activeTransportBadge,
                 store.menuBarStatus)
        } onChange: {
            XCTFail("An identical snapshot invalidated observable content")
        }
        await store.refresh(host: "colby")
    }

    func testStoredPreferencesRoundTripAndOnlyConnectionEditsReconfigureRefresh() throws {
        let suite = "AppShellTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("ssh", forKey: "dataSourceKind")
        defaults.set(" colby ", forKey: "sshHost")
        defaults.set(false, forKey: "preferHubSocket")
        defaults.set("blueprint", forKey: "appTheme")
        defaults.set("router", forKey: "panelViewMode")
        defaults.set("eval", forKey: "routerRole")
        defaults.set("/tmp/telemetry.json", forKey: GPUTelemetrySettings.pathKey)

        let preferences = AppPreferences(defaults: defaults)
        XCTAssertEqual(preferences.refreshConfiguration.source, .ssh(host: "colby"))
        XCTAssertNil(preferences.refreshConfiguration.hubSource)
        XCTAssertEqual(preferences.appTheme, .blueprint)
        XCTAssertEqual(preferences.cityRenderStyle, .voxel)
        XCTAssertEqual(preferences.mode, .router)
        XCTAssertEqual(preferences.routerQuery.role, .eval)
        XCTAssertEqual(preferences.gpuTelemetryPath, "/tmp/telemetry.json")

        var refreshes: [RefreshConfiguration] = []
        preferences.onRefreshConfigurationChanged = { refreshes.append($0) }
        preferences.appTheme = .terminal
        preferences.cityRenderStyle = .sprites
        preferences.routerGPUs = 2
        preferences.gpuTelemetryHost = "other-cluster"
        preferences.preferHubSocket = false
        XCTAssertTrue(refreshes.isEmpty)

        preferences.preferHubSocket = true
        preferences.refreshInterval = 90
        XCTAssertEqual(refreshes.map(\.interval), [60, 90])
        XCTAssertEqual(refreshes.last?.hubSource?.hubSocketPath, ClusterSourceDefaults.hubSocketPath)

        let reopened = AppPreferences(defaults: defaults)
        XCTAssertEqual(reopened.appTheme, .terminal)
        XCTAssertEqual(reopened.cityRenderStyle, .sprites)
        XCTAssertEqual(reopened.routerQuery.gpus, 2)
        XCTAssertEqual(reopened.gpuTelemetryHost, "other-cluster")
        XCTAssertEqual(reopened.refreshConfiguration, refreshes.last)
    }

    func testSnapshotFreshnessUsesTheConfiguredSourcesMinimumInterval() async {
        let observed = Date(timeIntervalSince1970: 1_000)
        let snapshot = ClusterSnapshot(generatedAt: observed, nodes: [], pending: [])
        let store = ClusterStore(fetchSnapshot: { _ in snapshot }, preferences: AppPreferences(defaults: nil))
        let source = ClusterSource.statusPage(url: "https://example.org/status")
        await store.configureRefresh(.init(source: source, enabled: false, interval: 5))?.value
        XCTAssertEqual(store.refreshState(at: observed - 5), .fresh)
        XCTAssertEqual(store.refreshState(at: observed - 6), .stale)
        XCTAssertEqual(store.refreshState(at: observed + 60), .fresh)
        XCTAssertEqual(store.refreshState(at: observed + 61), .stale)
        store.configureRefresh(.init(source: source, enabled: false, interval: 90))
        XCTAssertEqual(store.refreshState(at: observed + 61), .fresh)
        XCTAssertEqual(store.refreshState(at: observed + 181), .stale)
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

    func testCPUNodesAndBacklogDoNotChangeMenuBarStatus() throws {
        let gpuOnly = try SlurmParser.parseSnapshot("""
        ===SINFO===
        n7|idle|gpu:L4:1|gpu:L4:0(IDX:N/A)
        ===SQUEUE===
        ===RC=== 0 0
        """)
        let store = ClusterStore()
        store.snapshot = gpuOnly
        store.hasLoaded = true
        store.updateMenuBarStatus(at: gpuOnly.generatedAt)
        let gpuStatus = store.menuBarStatus
        XCTAssertEqual(gpuStatus.text, "1/1")
        XCTAssertEqual(gpuStatus.symbolName, "building.2.fill")

        var withCPU = gpuOnly
        withCPU.cpuNodes = (1...20).map { index in
            ClusterNode(name: "cpu\(index)", gres: [], state: "mixed", status: .partial, stateLabel: "Mixed",
                        jobs: [], cpu: .init(total: 64, allocated: 32), kind: .cpu)
        }
        withCPU.cpuPending = (1...30).map { index in
            PendingJob(id: "\(index)", user: "cpu-user", name: "job", reason: "Priority",
                       limitSeconds: nil, partition: "normal")
        }
        withObservationTracking { _ = store.menuBarStatus } onChange: {
            XCTFail("CPU additions must not invalidate the static menu-bar label")
        }
        store.snapshot = withCPU
        store.updateMenuBarStatus(at: gpuOnly.generatedAt)
        XCTAssertEqual(store.menuBarStatus, gpuStatus)
    }

    func testClusterIdentityKeepsImmediateFallbacksAndPrefersExplicitSettingsToAnAliasLookup() {
        let fallback = ClusterIdentity(sshHost: " cluster-user@colby ", localUsername: "mac-user")
        XCTAssertTrue(fallback.isOwn("cluster-user"))
        XCTAssertTrue(fallback.isOwn("mac-user"))
        XCTAssertFalse(fallback.isOwn("colby"))

        let resolved = ClusterIdentity(clusterUsername: " \n ", sshHost: "colby", resolvedSSHUser: "alias-user",
                                       localUsername: "mac-user")
        XCTAssertTrue(resolved.isOwn("alias-user"))
        let override = ClusterIdentity(clusterUsername: " preferred ", sshHost: "colby", resolvedSSHUser: "alias-user",
                                       localUsername: "mac-user")
        XCTAssertTrue(override.isOwn("preferred"))
        XCTAssertFalse(override.isOwn("alias-user"))
    }

    func testFailedSSHDoesNotFetchPublicPageByDefault() async {
        let recorder = FetchHostRecorder()
        let store = ClusterStore(fetchSnapshot: { source in
            await recorder.record(source.identity)
            throw ClusterClientError.sshFailed(code: 255, message: "unreachable")
        })
        await store.configureRefresh(.init(source: .ssh(host: "colby"), enabled: false, interval: 60, preferHubSocket: false))?.value

        let hosts = await recorder.hosts
        XCTAssertEqual(hosts, ["ssh:colby"])
        XCTAssertNil(store.statusPageFallbackMessage)
        XCTAssertNotNil(store.errorMessage)
    }

    func testStartupFallbackShowsPublicCountsWithoutReplacingSSHCacheOrBlockingRecovery() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let cache = temp.appendingPathComponent("last-snapshot.json")
        let ssh: ClusterSource = .ssh(host: "colby")
        let page: ClusterSource = .statusPage(url: ClusterSourceDefaults.statusPageURL)
        let time = Date(timeIntervalSince1970: 10_000)
        let cached = try SlurmParser.parseSnapshot("""
        ===SINFO===
        n7|idle|gpu:L4:1|gpu:L4:0
        ===SQUEUE===
        ===RC=== 0 0
        """, now: time)
        ClusterSnapshotCache.save(cached, to: cache, source: ssh)
        let recovered = try SlurmParser.parseSnapshot("""
        ===SINFO===
        n7|mix|gpu:L4:2|gpu:L4:1
        ===SQUEUE===
        71|owner|active|RUNNING|0:10|1:00:00|gres/gpu:L4:1|n7|None
        72|owner|queued|PENDING|0:00|1:00:00|gres/gpu:L4:1||Priority
        ===RC=== 0 0
        """, now: time.addingTimeInterval(1))
        // Simulate a later page observation with a different inventory. A page timestamp
        // must not set the ordering floor for subsequent SSH observations.
        var publicSnapshot = recovered
        publicSnapshot.generatedAt = time.addingTimeInterval(2)
        let fallbackSnapshot = publicSnapshot
        let recorder = FetchHostRecorder()
        let sshOffline = FetchFailureSwitch()
        await sshOffline.set(true)
        let store = ClusterStore(fetchSnapshot: { source in
            await recorder.record(source.identity)
            if source == page { return fallbackSnapshot }
            if await sshOffline.value { throw ClusterClientError.sshFailed(code: 255, message: "unreachable") }
            return recovered
        }, cacheURL: cache)
        let configuration = RefreshConfiguration(source: ssh, enabled: false, interval: 60, fallbackToStatusPage: true, preferHubSocket: false)
        await store.configureRefresh(configuration)?.value

        XCTAssertEqual(store.activeSource, ssh)
        XCTAssertEqual(store.snapshot.totalGPUs, 2)
        XCTAssertEqual(store.statusPageFallbackMessage, "Status page fallback (jobs unavailable)")
        XCTAssertFalse(store.snapshot.queuePublished)
        XCTAssertTrue(store.snapshot.pending.isEmpty)
        XCTAssertTrue(store.snapshot.nodes.allSatisfy { $0.jobs.isEmpty })
        XCTAssertEqual(store.refreshState(at: fallbackSnapshot.generatedAt), .fresh)
        XCTAssertEqual(ClusterSnapshotCache.load(from: cache, source: ssh), cached)

        await sshOffline.set(false)
        await store.refresh(source: ssh)

        let hosts = await recorder.hosts
        XCTAssertEqual(hosts, [ssh.identity, page.identity, ssh.identity])
        XCTAssertNil(store.statusPageFallbackMessage)
        XCTAssertEqual(store.snapshot.nodes.first?.jobs.map(\.id), ["71"])
        XCTAssertEqual(store.snapshot.pending.map(\.id), ["72"])
        XCTAssertEqual(ClusterSnapshotCache.load(from: cache, source: ssh), recovered)
    }

    func testDisablingFallbackDiscardsAnInFlightPageAndRetriesSSH() async {
        let recorder = FetchHostRecorder()
        let releasePage = FetchReleaseGate()
        let ssh: ClusterSource = .ssh(host: "colby")
        let store = ClusterStore(fetchSnapshot: { source in
            await recorder.record(source.identity)
            if source == ssh { throw ClusterClientError.sshFailed(code: 255, message: "unreachable") }
            await releasePage.wait()
            return try SlurmParser.parseSnapshot("""
            ===SINFO===
            n7|idle|gpu:L4:1|gpu:L4:0
            ===SQUEUE===
            ===RC=== 0 0
            """, now: Date(timeIntervalSince1970: 10_000))
        })
        let initial = store.configureRefresh(.init(source: ssh, enabled: false, interval: 60, fallbackToStatusPage: true, preferHubSocket: false))
        await recorder.waitForCount(2)
        let updated = store.configureRefresh(.init(source: ssh, enabled: false, interval: 60, preferHubSocket: false))
        await releasePage.release()
        await initial?.value
        await updated?.value

        let hosts = await recorder.hosts
        XCTAssertEqual(hosts, [ssh.identity, "http:\(ClusterSourceDefaults.statusPageURL)", ssh.identity])
        XCTAssertNil(store.statusPageFallbackMessage)
        XCTAssertEqual(store.refreshState(at: Date(timeIntervalSince1970: 10_000)), .unavailable)
        XCTAssertNotNil(store.errorMessage)
    }

    func testUnavailableFallbackKeepsLastKnownSSHCounts() async throws {
        let time = Date(timeIntervalSince1970: 10_000)
        let previous = try SlurmParser.parseSnapshot("""
        ===SINFO===
        n7|idle|gpu:L4:1|gpu:L4:0
        ===SQUEUE===
        ===RC=== 0 0
        """, now: time)
        let ssh: ClusterSource = .ssh(host: "colby")
        let store = ClusterStore(fetchSnapshot: { _ in previous })
        await store.configureRefresh(.init(source: ssh, enabled: false, interval: 60, fallbackToStatusPage: true, preferHubSocket: false))?.value
        store.fetchSnapshot = { source in
            if source == ssh { throw ClusterClientError.sshFailed(code: 255, message: "unreachable") }
            throw StatusFeedError.badStatus(503)
        }
        await store.refresh(source: ssh)

        XCTAssertEqual(store.snapshot, previous)
        XCTAssertNil(store.statusPageFallbackMessage)
        XCTAssertEqual(store.refreshState(at: time), .stale)
        XCTAssertNotNil(store.errorMessage)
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

    func testWindowVisibilityEndsWhenTheViewLeavesItsWindow() {
        var state = WindowVisibilityState()
        state.update(occlusionState: [.visible])
        XCTAssertTrue(state.isVisible)
        state.detach()
        XCTAssertFalse(state.isVisible)
    }

    func testPanelClockTicksOnlyWhileTheWindowIsVisible() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        XCTAssertEqual(Array(PanelClock(isRunning: false).entries(from: start, mode: .normal)), [start])
        XCTAssertEqual(
            Array(PanelClock(isRunning: true).entries(from: start, mode: .normal).prefix(3)),
            [start, start + 1, start + 2]
        )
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
        XCTAssertEqual(store.refreshState(at: .now), .unavailable)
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
