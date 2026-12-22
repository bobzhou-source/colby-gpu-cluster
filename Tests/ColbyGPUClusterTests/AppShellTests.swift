import Foundation
import Observation
import ServiceManagement
import SwiftUI
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class AppShellTests: XCTestCase {
    func testArchitectureBudgetsAndPlainLanguageUI() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let files = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("Sources/ColbyGPUCluster"),
                                                                 includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        XCTAssertEqual(files.count, 24)
        let sign = try NSRegularExpression(pattern: #"\b(?:systemImage|systemName|systemSymbolName)\s*:|\.badge\s*\(|\bPlotMark\b|"[^"\n]*[\x{1F300}-\x{1FAFF}\x{2600}-\x{27BF}]"#)
        let clock = try NSRegularExpression(pattern: #"Date\(\)|timeIntervalSince"#)
        let declaration = try NSRegularExpression(pattern: #"\b(?:struct|enum|class|func)\s+(\w+)"#)
        let unique: Set<String> = ["SiteState", "BuildingUse", "buildingUse", "IsoProjection", "Body", "Crew", "Locomotion",
                                   "WorldSpace", "IslandMotion", "stepSegment", "CityPixelLight", "lampFixture"]
        let retired: Set<String> = ["CityMode", "PlotState", "PlotLife", "SiteLifecycle", "CityRuntimeEra", "ClusterPressure",
                                    "BarrierGrid", "projectedBounds", "projectedCorners", "buildingState", "streetLampLevel", "chargesLamp"]
        var owners = [String: String]()
        let uses = try files.reduce(0) { count, file in
            let source = try String(contentsOf: file, encoding: .utf8)
            let ns = source as NSString, range = NSRange(source.startIndex..., in: source)
            XCTAssertNil(sign.firstMatch(in: source, range: range), "Use words instead of signs in \(file.lastPathComponent)")
            for match in declaration.matches(in: source, range: range) {
                let name = ns.substring(with: match.range(at: 1))
                if unique.contains(name) {
                    XCTAssertNil(owners.updateValue(file.lastPathComponent, forKey: name), "Duplicate \(name): \(file.lastPathComponent)")
                }
                if name == "project" || name == "sortKey" { XCTAssertEqual(file.lastPathComponent, "CityScape.swift", name) }
                if retired.contains(name) { XCTFail("Retired authority \(name) in \(file.lastPathComponent)") }
            }
            return count + clock.numberOfMatches(in: source, range: range)
        }
        XCTAssertEqual(Set(owners.keys), unique)
        XCTAssertLessThanOrEqual(uses, 64)
    }
    func testEverySiteStateHasAnUnambiguousReading() {
        let states = SiteState.Code.allCases
        XCTAssertEqual(Set(states.map(\.mask)).count, states.count)
        for state in states {
            XCTAssertNotEqual(state.mask, 0)
            XCTAssertTrue(state.scene.label.contains(where: \.isLetter))
            XCTAssertTrue(state.scene.reading.contains(where: \.isLetter))
        }
    }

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
        XCTAssertEqual(store.menuBarStatus.text, "Failed · 1/1")
        XCTAssertTrue(store.menuBarStatus.accessibilityLabel.contains("unreachable"))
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
        XCTAssertEqual(preferences.mode, .router)
        XCTAssertEqual(preferences.routerQuery.role, .eval)
        XCTAssertEqual(preferences.gpuTelemetryPath, "/tmp/telemetry.json")

        var refreshes: [RefreshConfiguration] = []
        preferences.onRefreshConfigurationChanged = { refreshes.append($0) }
        preferences.appTheme = .terminal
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
        XCTAssertEqual(store.menuBarStatus.text, "1/1")
        let changed = expectation(description: "visible status became stale")
        withObservationTracking { _ = store.menuBarStatus } onChange: { changed.fulfill() }
        store.updateMenuBarStatus(at: observed.addingTimeInterval(120))
        XCTAssertEqual(store.menuBarStatus.text, "1/1")
        store.updateMenuBarStatus(at: observed.addingTimeInterval(121))
        await fulfillment(of: [changed], timeout: 0.1)
        XCTAssertEqual(store.menuBarStatus.text, "Stale · 1/1")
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
        XCTAssertEqual(gpuStatus.accessibilityLabel, "1/1")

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

    func testWindowVisibilityEndsWhenTheViewLeavesItsWindow() {
        var visible = true
        let tracker = WindowVisibilityReader.Tracker()
        tracker.visibility = Binding(get: { visible }, set: { visible = $0 })
        tracker.viewDidMoveToWindow()
        XCTAssertFalse(visible)
    }

    func testPanelClockTicksOnlyWhileTheWindowIsVisible() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        XCTAssertEqual(Array(PanelClock(isRunning: false).entries(from: start, mode: .normal)), [start])
        XCTAssertEqual(
            Array(PanelClock(isRunning: true).entries(from: start, mode: .normal).prefix(3)),
            [start, start + 1, start + 2]
        )
    }

    func testEmptyHostRefreshPolicyDoesNotSchedule() {
        XCTAssertFalse(RefreshConfiguration(source: .ssh(host: ""), enabled: true, interval: 20).schedulesRefresh)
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

    func testLaunchAtLoginKeepsToggleOnWhileApprovalIsPending() {
        XCTAssertTrue(LaunchAtLogin.isOn(.requiresApproval))
        XCTAssertTrue(LaunchAtLogin.isOn(.enabled))
        XCTAssertFalse(LaunchAtLogin.isOn(.notRegistered))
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

final class CityHUDModelTests: XCTestCase {

    func testCustomSSHHostIsSafelyQuotedInCopiedStatusCommand() {
        let model = CityHUDModel(
            plot: plot(
                node: ClusterNode(
                    name: "a100-01",
                    gpuType: "A100",
                    profile: "a100",
                    vramGB: 80,
                    gpuCount: 1,
                    state: "idle",
                    status: .idle,
                    stateLabel: "Idle",
                    jobs: []
                ),
                gpuIndex: 1,
                gpuCount: 1
            ),
            sshHost: "research cluster; echo unsafe", identity: .init(), telemetry: nil
        )

        XCTAssertEqual(
            model.command,
            "ssh 'research cluster; echo unsafe' 'sinfo -p gpu -N -h'"
        )
    }

    @MainActor
    func testMixedNodeInspectorUsesSelectedGRESAndUnknownVRAMDoesNotDisplayZero() {
        let full = GPUResource(gpuType: "A100", profile: "a100", vramGB: 80, count: 1, used: 0)
        let slice = GPUResource(gpuType: "1g.20gb", profile: "mig", vramGB: 20, count: 2, used: 1)
        let node = ClusterNode(
            name: "n16", gres: [full, slice], state: "mixed",
            status: .partial, stateLabel: "Partial", jobs: []
        )
        let plot = CityPlot(
            node: node, gres: slice, gpuIndex: 2, gpuCount: 3,
            x: 0, y: 0, w: 8, d: 6, mode: .lit, buildings: [], hasCrane: false
        )
        let model = CityHUDModel(plot: plot, sshHost: "cluster", identity: .init(), telemetry: nil)
        XCTAssertEqual(model.hardwareText, "A100, 80 GB + MIG slice, 20 GB")
        XCTAssertEqual(model.plotContext?.0, "Plot 2/3 · Allocated · Host only")
        XCTAssertTrue(model.plotContext?.1.contains("1g.20gb · Allocated") == true)
        XCTAssertEqual(
            CityRenderer.hardwareSignText(gpuIndex: 1, gpuCount: 1, gpuType: "B200", vramGB: 0),
            "B200 · POP unknown"
        )
        let requested = ClusterJob(
            id: "86234", user: "alice", name: "train", state: "RUNNING",
            elapsedSeconds: 60, limitSeconds: 3600, remainingSeconds: 3540,
            nodeList: "n16", reason: "", gpuRequests: [JobGPURequest(type: nil, count: 2)]
        )
        XCTAssertTrue(CityHUDModel.jobTimingDetail(requested).contains("requests 2 GPUs"))
    }

    func testInspectorVRAMFollowsReportedDeviceIndexAndNeverSubstitutesTheHostTotal() throws {
        let resource = GPUResource(gpuType: "A100", profile: "a100", vramGB: 80, count: 3, used: 1)
        let node = ClusterNode(name: "n1", gres: [resource], state: "mixed", status: .partial, stateLabel: "Mixed", jobs: [])
        let sample = GPUNodeTelemetry(name: "n1", devices: [
            .init(index: 2, name: "A100", memoryUsedMiB: 4096, memoryTotalMiB: 8192),
            .init(index: 0, name: "A100", memoryUsedMiB: 1024, memoryTotalMiB: 8192),
        ])
        let selected = CityHUDModel(plot: plot(node: node, gpuIndex: 3, gpuCount: 3),
                                    sshHost: "cluster", identity: .init(), telemetry: sample)
        XCTAssertEqual(selected.meters.first { $0.kind == .vram }?.fraction, 0.5)
        let unknown = CityHUDModel(plot: plot(node: node, gpuIndex: 2, gpuCount: 3),
                                   sshHost: "cluster", identity: .init(), telemetry: sample)
        XCTAssertNil(unknown.meters.first { $0.kind == .vram }?.fraction)
    }

    func testUnspecifiedGRESDoesNotDisplayZeroGPURequest() throws {
        for field in ["N/A", "(null)"] {
            let job = try XCTUnwrap(SlurmParser.parseJobs(
                "86234|alice|train|RUNNING|1:00|1:00:00|\(field)|n16|None"
            ).first)
            XCTAssertEqual(job.gpuRequests, [])
            XCTAssertFalse(CityHUDModel.jobTimingDetail(job).contains("requests"))
        }
    }

    func testInspectorDistinguishesMissingUsageFromExplicitZero() throws {
        let payload = """
        {"schema":"colby-gpu-status/1","nodes":[
          {"name":"n1","state":"idle","gpus":[{"type":"A100","total":1,"used":null}]},
          {"name":"n2","state":"idle","gpus":[{"type":"A100","total":1,"used":0}]}
        ],"jobs":[]}
        """
        let snapshot = try StatusFeedMapper.snapshot(from: Data(payload.utf8))
        let plots = CityScape.build(snapshot: snapshot).plots
        let unknown = CityHUDModel(plot: try XCTUnwrap(plots.first { $0.id == "n1" }),
                                   sshHost: "cluster", identity: .init(), telemetry: nil)
        XCTAssertEqual(unknown.statusKey, .unknown)
        XCTAssertEqual(unknown.statusText, "GPU usage unknown")
        XCTAssertEqual(unknown.meters.first?.value, "—")
        XCTAssertNil(unknown.meters.first?.fraction)
        XCTAssertNil(unknown.unavailabilityReason)

        let known = CityHUDModel(plot: try XCTUnwrap(plots.first { $0.id == "n2" }),
                                 sshHost: "cluster", identity: .init(), telemetry: nil)
        XCTAssertEqual(known.statusKey, .idle)
        XCTAssertEqual(known.meters.first?.value, "0 / 1")
        XCTAssertEqual(known.meters.first?.fraction, 0)
    }

    func testSchedulerFreeCapacityRequiresReportedTotalAndAllocation() {
        XCTAssertEqual(SchedulerAllocation(total: 64, allocated: 0).free, 64)
        XCTAssertEqual(SchedulerAllocation(total: 64, allocated: 64).free, 0)
        XCTAssertNil(SchedulerAllocation(total: 750_000, allocated: nil).free)
        XCTAssertNil(SchedulerAllocation(total: nil, allocated: 20).free)
    }

    func testCPUInspectorOnlyOffersCPUResources() throws {
        let payload = """
        {"schema":"colby-gpu-status/1","nodes":[],"jobs":[],"cpu_nodes":[
          {"name":"n3","state":"mix","partitions":["normal"],"cpus_total":64,"cpus_alloc":32,
           "mem_total_mb":262144,"mem_alloc_mb":184320}
        ],"cpu_jobs":[
          {"id":"123","user":"owner","name":"analysis","state":"RUNNING","nodes":["n3"],
           "gpus":0,"cpus":24,"mem_mb":131072,"elapsed_s":600,"time_limit_s":2400},
          {"id":"124","user":"other","name":"array","state":"RUNNING","nodes":["n3"],
           "gpus":0,"cpus":8}
        ]}
        """
        let snapshot = try StatusFeedMapper.snapshot(from: Data(payload.utf8))
        let model = CityHUDModel(
            plot: try XCTUnwrap(CityScape.build(snapshot: snapshot).plots.first),
            sshHost: "owner@cluster",
            identity: ClusterIdentity(localUsername: "owner"),
            telemetry: GPUNodeTelemetry(name: "n3", devices: [
                GPUDeviceTelemetry(index: 0, name: "H200", memoryUsedMiB: 1_024, memoryTotalMiB: 2_048)
            ])
        )

        XCTAssertEqual(model.meters.map(\.kind), [.cpu, .hostRAM])
        XCTAssertEqual(model.meters.map(\.value), ["32 / 64", "180 / 256 GB"])
        XCTAssertEqual(model.hardwareText, "64 cores, 256 GB RAM")
        XCTAssertEqual(model.statusText, "32 of 64 cores free")
        XCTAssertEqual(model.partitionText, "Partition normal")
        XCTAssertNil(model.plotContext)
        XCTAssertEqual(model.ownJobs.first?.requestText, "24 cores, 128 GB RAM")
        XCTAssertEqual(model.ownJobs.first?.progress, 0.25)
        XCTAssertEqual(model.ownJobs.first?.remainingText, "30 min")
        XCTAssertEqual(model.otherJobs.map(\.user), ["other"])
        XCTAssertEqual(model.otherJobs.first?.requestText, "8 cores")
        XCTAssertEqual(model.command, "ssh 'owner@cluster' 'sinfo -p normal -n n3 -N -h'")
        let job = try XCTUnwrap(model.ownJobs.first)
        let strings = [model.hardwareText, model.statusText, model.stateLabel, model.command,
                       job.requestText ?? "", job.timingDetail] + model.meters.map(\.label)
        XCTAssertFalse(strings.contains { $0.localizedCaseInsensitiveContains("GPU") })
    }

    private func plot(node: ClusterNode, gpuIndex: Int, gpuCount: Int) -> CityPlot {
        CityPlot(
            node: node,
            gpuIndex: gpuIndex,
            gpuCount: gpuCount,
            x: 0,
            y: 0,
            w: 8,
            d: 6,
            mode: .lit,
            buildings: [],
            hasCrane: false
        )
    }
}

@MainActor
final class ClusterTransportStateTests: XCTestCase {
    private let page = ClusterSource.statusPage(url: "https://cluster.example/status.json")
    private let observed = Date(timeIntervalSince1970: 1_800_000_000)

    func testColdStartRestoresOnlyMatchingSnapshotAndKeepsItsOriginalAgeAcrossFailure() async throws {
        let cache = temporaryCacheURL()
        let good = fixture(node: "cached")
        let first = ClusterStore(fetchSnapshot: { _ in good }, cacheURL: cache)
        await first.refresh(source: page)
        XCTAssertEqual(ClusterSnapshotCache.load(from: cache, source: page)?.nodes.first?.name, "cached")

        let restored = ClusterStore(fetchSnapshot: { _ in throw URLError(.notConnectedToInternet) }, cacheURL: cache)
        let attempt = restored.configureRefresh(RefreshConfiguration(source: page, enabled: false, interval: 30))
        XCTAssertTrue(restored.isRefreshing)
        await restored.settleCacheRestore()
        XCTAssertTrue(restored.isCachedSnapshot)
        XCTAssertEqual(restored.snapshot.nodes.first?.name, "cached")
        XCTAssertEqual(restored.lastSuccessfulAt, observed)
        XCTAssertEqual(restored.refreshState(at: observed), .stale)
        await attempt?.value
        XCTAssertNotNil(restored.errorMessage)
        XCTAssertEqual(restored.snapshot.generatedAt, observed)
        XCTAssertEqual(restored.refreshState(at: observed.addingTimeInterval(1_000)), .stale)

        let other = ClusterSource.statusPage(url: "https://cluster.example/other.json")
        await restored.refresh(source: other)
        XCTAssertTrue(restored.snapshot.nodes.isEmpty)
        XCTAssertNil(restored.lastSuccessfulAt)
        XCTAssertEqual(restored.refreshState(at: observed), .unavailable)
        XCTAssertNotNil(ClusterSnapshotCache.load(from: cache, source: page))
    }

    func testPartialSnapshotsAreStaleAndDoNotReplaceLastGoodCache() async throws {
        let cache = temporaryCacheURL()
        let good = fixture(node: "complete")
        let partial = fixture(node: "partial", offset: 10, incomplete: ["snapshot.jobs"])
        let store = ClusterStore(fetchSnapshot: { _ in good }, cacheURL: cache)
        await store.refresh(source: page)
        store.fetchSnapshot = { _ in partial }
        await store.refresh(source: page)

        XCTAssertEqual(store.snapshot.nodes.first?.name, "partial")
        XCTAssertEqual(store.refreshState(at: partial.generatedAt), .stale)
        XCTAssertEqual(ClusterSnapshotCache.load(from: cache, source: page)?.nodes.first?.name, "complete")

        try Data("{broken".utf8).write(to: cache)
        XCTAssertNil(ClusterSnapshotCache.load(from: cache, source: page))
    }

    func testSourceChangeHidesPreviousDataAndLateFetchCannotOverwriteSourceOrCache() async {
        let cache = temporaryCacheURL()
        let previous = fixture(node: "old", offset: 30)
        let current = fixture(node: "new")
        let gate = RefreshTestGate()
        let entered = RefreshTestGate()
        let page = page
        let other = ClusterSource.localSnapshotFile(path: "/fixture/cluster-status.json")
        let store = ClusterStore(fetchSnapshot: { source in
            guard source == page else { return current }
            await entered.open()
            await gate.wait()
            // Deliberately ignore cancellation, as a late process result can do.
            return previous
        }, cacheURL: cache)
        let oldTask = store.configureRefresh(RefreshConfiguration(source: page, enabled: false, interval: 30))
        await entered.wait()
        store.configureRefresh(RefreshConfiguration(source: other, enabled: false, interval: 30))
        XCTAssertTrue(store.snapshot.nodes.isEmpty)
        XCTAssertEqual(store.activeSource, other)
        await gate.open()
        await oldTask?.value

        XCTAssertEqual(store.snapshot.nodes.first?.name, "new")
        XCTAssertNil(ClusterSnapshotCache.load(from: cache, source: page))
        XCTAssertEqual(ClusterSnapshotCache.load(from: cache, source: other)?.nodes.first?.name, "new")
    }

    func testCacheRoundTripsMultiGRESAndTopologyFingerprint() throws {
        let url = temporaryCacheURL()
        let payload = """
        {"schema":"colby-gpu-status/1","topology_fingerprint":"f00dbabe",
         "generated_at":"2026-12-05T14:00:00Z",
         "nodes":[{"name":"n16","state":"mixed","gpu_type":"A100","gpus_total":1,
                   "gpus":[{"type":"A100","total":1,"used":1},
                           {"type":"1g.20gb","total":4,"used":2},
                           {"type":"B200","total":1,"used":null},
                           {"type":"L4","total":1,"used":0}]}],"jobs":[]}
        """
        let snapshot = try StatusFeedMapper.snapshot(from: Data(payload.utf8))
        ClusterSnapshotCache.save(snapshot, to: url, source: page)
        let restored = try XCTUnwrap(ClusterSnapshotCache.load(from: url, source: page))
        XCTAssertEqual(restored, snapshot)
        XCTAssertEqual(restored.topologyFingerprint, "f00dbabe")
        XCTAssertEqual(restored.nodes[0].gres.map(\.gpuType), ["A100", "L4", "B200", "1g.20gb"])
        XCTAssertEqual(restored.nodes[0].gres.map(\.used), [1, 0, nil, 2])
    }

    func testVersionOneCacheIsDiscarded() throws {
        let url = temporaryCacheURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fixture = """
        {"version":1,"source":"\(page.identity)","snapshot":{
          "generatedAt":0,"pending":[],"queuePublished":true,"incomplete":[],
          "nodes":[{"name":"legacy","state":"idle","status":"idle","stateLabel":"Idle","jobs":[],
                    "gres":[{"gpuType":"L4","profile":"l4","vramGB":24,"count":2,"used":0}]}]}}
        """
        try Data(fixture.utf8).write(to: url)
        XCTAssertNil(ClusterSnapshotCache.load(from: url, source: page))
    }

    func testVersionTwoCacheRoundTripsCPUOnlySnapshot() throws {
        let url = temporaryCacheURL()
        let snapshot = try StatusFeedMapper.snapshot(from: Data("""
        {"schema":"colby-gpu-status/1","generated_at":"2026-12-05T14:00:00Z",
         "cpu_nodes":[{"name":"n3","state":"mixed","partitions":["normal"],"cpus_total":64,"cpus_alloc":32}],
         "cpu_jobs":[{"id":"1","state":"PENDING","partition":"normal","gpus":0,"cpus":4,"mem_mb":4096}]}
        """.utf8))
        ClusterSnapshotCache.save(snapshot, to: url, source: page, fromHub: true)
        let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertEqual(envelope["version"] as? Int, 2)
        XCTAssertEqual(ClusterSnapshotCache.load(from: url, source: page), snapshot)

        var invalid = snapshot
        invalid.cpuNodes[0].kind = .gpu
        ClusterSnapshotCache.save(invalid, to: url, source: page, fromHub: true)
        XCTAssertEqual(ClusterSnapshotCache.load(from: url, source: page), snapshot)
    }

    private func fixture(node: String, offset: TimeInterval = 0, incomplete: [String] = []) -> ClusterSnapshot {
        ClusterSnapshot(generatedAt: observed.addingTimeInterval(offset), nodes: [ClusterNode(
            name: node, gres: [GPUResource(gpuType: "L4", profile: "l4", vramGB: 24, count: 1, used: 0)],
            state: "idle", status: .idle, stateLabel: "Idle", jobs: []
        )], pending: [], incomplete: incomplete)
    }

    private func temporaryCacheURL() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir.appendingPathComponent("last-snapshot.json")
    }
}

private actor RefreshTestGate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if !opened { await withCheckedContinuation { waiters.append($0) } }
    }

    func open() {
        opened = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}

final class ShellPresentationTests: XCTestCase {
    private let me = ClusterIdentity(localUsername: "me")
    private func snapshot(_ nodes: String, _ jobs: String = "") throws -> ClusterSnapshot {
        try StatusFeedMapper.snapshot(from: Data("""
        {"schema":"colby-gpu-status/1","nodes":[\(nodes)],"jobs":[\(jobs)]}
        """.utf8))
    }
    private func node(_ name: String, _ type: String, _ total: Int, _ used: String, state: String = "mixed") -> String {
        #"{"name":"\#(name)","state":"\#(state)","gpus":[{"type":"\#(type)","total":\#(total),"used":\#(used)}]}"#
    }

    func testStreetHasOneLotPerGPUAndAgreesWithTheFreeCount() throws {
        let snapshot = try snapshot([node("n2", "L4", 2, "0", state: "idle"), node("n15", "H200", 4, "4", state: "draining"),
                                     node("n1", "A100", 4, "3"), node("n9", "B300", 1, "null")].joined(separator: ","), """
        {"id":"7","user":"me","name":"mine","state":"RUNNING","nodes":["n1"],"gpus":2,"gres":"gres/gpu=2,gres/gpu:a100=2","elapsed_s":60,"time_limit_s":7260}
        """)
        let street = GPUStreet(nodes: snapshot.nodes, identity: me), lots = street.groups.flatMap(\.blocks).flatMap(\.lots)
        XCTAssertEqual(street.groups.map(\.name), ["H200", "A100", "L4", "B300"])
        XCTAssertEqual(lots.count, snapshot.totalGPUs)
        XCTAssertEqual(lots.count { $0.mode == .vacant }, snapshot.freeGPUs)
        XCTAssertEqual(lots.count { $0.mode == .unknown }, snapshot.unknownGPUs)
        XCTAssertEqual(street.groups[0].blocks[0].lots.map(\.mode), Array(repeating: .closed, count: 4), "A draining machine is not free.")
        XCTAssertEqual(street.groups[1].blocks[0].lots.map(\.own), [true, true, false, false])
        XCTAssertEqual(street.groups[1].blocks[0].sentence, "A100 · n1 · 4 GPUs · 1 of 4 free")

        let answer = PanelData(snapshot: snapshot, identity: me).answer(stale: false, failed: false)
        XCTAssertEqual(answer, .init(count: 3, words: "GPUs free", detail: "1 A100, 2 L4"))
        XCTAssertEqual(PanelData(snapshot: snapshot, identity: me).cpuLine, "CPU cores not reported. 1 GPU not reporting")
        XCTAssertEqual(street.groups[3].blocks[0].sentence, "B300 · n9 · 1 GPU · GPU usage unknown")
        XCTAssertEqual(PanelData(snapshot: snapshot, identity: me).answer(stale: true, failed: true).words, "GPUs were free")
    }

    func testAnswerNeverTurnsMissingDataIntoZeroFree() throws {
        let unknown = try snapshot(node("n1", "A100", 2, "null"))
        XCTAssertNil(PanelData(snapshot: unknown, identity: me).answer(stale: false, failed: false).count)
        XCTAssertNil(PanelData(snapshot: nil, identity: me).answer(stale: false, failed: true).count)
        let mixed = try snapshot([node("n1", "A100", 2, "null"), node("n2", "H200", 4, "4", state: "draining")].joined(separator: ","))
        XCTAssertEqual(PanelData(snapshot: mixed, identity: me).answer(stale: false, failed: false), .init(count: nil, words: "GPU use is not reported", detail: ""))
        let partly = try snapshot([node("n1", "A100", 2, "null"), node("n2", "H200", 4, "4")].joined(separator: ","))
        XCTAssertEqual(PanelData(snapshot: partly, identity: me).answer(stale: false, failed: false).words, "No GPU is known to be free")
        let full = try snapshot(node("n1", "A100", 2, "2"), """
        {"id":"1","user":"a","name":"x","state":"RUNNING","nodes":["n1"],"gpus":1,"elapsed_s":0,"time_limit_s":10800},
        {"id":"2","user":"b","name":"y","state":"RUNNING","nodes":["n1"],"gpus":1,"elapsed_s":0,"time_limit_s":172800}
        """)
        XCTAssertEqual(PanelData(snapshot: full, identity: me).answer(stale: false, failed: false),
                       .init(count: 0, words: "GPUs free", detail: "first back in about 3 h"))
        XCTAssertEqual(ShellText.state(full.nodes[0]), "Full, first GPU back in about 3 h")
    }

    func testStreetStaysOneToOneAndInsideThePanelWithTwentyFourGPUs() throws {
        let types = ["H200", "RTX_Pro_6000", "A100", "L40S", "L4", "1g.20gb"]
        let snapshot = try snapshot(types.enumerated().map { node("n\($0.offset)", $0.element, 4, "1") }.joined(separator: ","))
        let street = GPUStreet(nodes: snapshot.nodes, identity: me), room: CGFloat = 460 - 2 * panelInset, fit = street.fit(room)
        XCTAssertEqual(street.groups.reduce(0) { $0 + $1.lots }, 24)
        let width = street.groups.reduce(-fit.gap) { $0 + PixelLots.width($1.lots, fit) + fit.gap }
        XCTAssertLessThanOrEqual(width, room)
        XCTAssertGreaterThanOrEqual(fit.width, 5, "A building needs two columns of windows to show its state.")
    }

    func testQueueReasonsArePlainAndUnknownCodesStayRaw() {
        XCTAssertEqual(ShellText.reason("Resources"), "Waiting for enough free GPUs")
        XCTAssertEqual(ShellText.reason("ReqNodeNotAvail, UnavailableNodes:n15"), "The machine it needs is unavailable")
        XCTAssertEqual(ShellText.reason("QOSMaxGRESPerUser"), "At a job limit")
        XCTAssertEqual(ShellText.reason("AssocGrpGRES"), "At a job limit")
        XCTAssertEqual(ShellText.reason("MaxJobsPerUserLimit"), "At a job limit")
        XCTAssertEqual(ShellText.reason("BurstBufferStageIn"), "BurstBufferStageIn")
    }

    func testYourOwnJobWinsTheStripAndAnEmptyQueueHidesIt() throws {
        let nodes = node("n1", "A100", 2, "1")
        let peer = #"{"id":"3","user":"a","name":"theirs","state":"PENDING","gpus":1,"reason":"Priority"}"#
        let own = #"{"id":"4","user":"me","name":"pit-v2-qwen","state":"PENDING","gpus":4,"gres":"gres/gpu=4,gres/gpu:rtx=4","reason":"Resources"}"#
        let waiting = try PanelData(snapshot: snapshot(nodes, peer + "," + own), identity: me).strip
        XCTAssertEqual(waiting, .init(lead: "Your job", name: "pit-v2-qwen", tail: "is waiting for 4 RTX Pro GPUs", reason: nil, more: nil))
        let later = own.replacingOccurrences(of: "Resources", with: "Dependency")
        XCTAssertEqual(try PanelData(snapshot: snapshot(nodes, later), identity: me).strip?.tail, "is waiting for another job to finish")
        XCTAssertEqual(try PanelData(snapshot: snapshot(nodes, peer), identity: me).strip?.lead, "1 job waiting for GPUs")
        XCTAssertNil(try PanelData(snapshot: snapshot(nodes), identity: me).strip)
    }

    func testFreeMatchesAnswerThePlanWithoutAnEstimate() throws {
        let snapshot = try snapshot([node("n1", "A100", 4, "2"), node("n2", "L4", 2, "0", state: "idle"), node("n3", "H200", 4, "0", state: "draining"),
                                     node("n4", "H200", 4, "1"), node("n5", "L40S", 2, "null")].joined(separator: ","))
        XCTAssertEqual(FreeMatch.matches(snapshot, .init(minVRAMGB: 40)).map(\.node), ["n1", "n4"])
        XCTAssertEqual(FreeMatch.matches(snapshot, .init(minVRAMGB: 24)).map(\.node), ["n2", "n1", "n4"])
        XCTAssertEqual(FreeMatch.matches(snapshot, .init(minVRAMGB: 40, gpus: 3)).map(\.node), ["n4"])
    }

    func testPlanNamesASoonerOptionAndTheRealReasonItIsNotFirst() throws {
        func race(_ rivals: String) throws -> RouterRace {
            let json = #"{"candidates":[{"gpu_profile":"rtxpro6000","wait_s":4200,"compute_s":1200,"score":5400},"# + rivals + "]}"
            return RouterRace(estimate: try JSONDecoder().decode(RouterState.self, from: Data(json.utf8)).estimate, query: .init())
        }
        let split = try race(#"{"gpu_profile":"a100","wait_s":0,"compute_s":2400,"fragmentation_penalty_s":5800,"score":8200}"#)
        XCTAssertEqual(split.answer(gpus: 1), "Use an RTX Pro. Should finish in about 1 h 30 min.")
        XCTAssertTrue(split.why.contains("An A100 finishes sooner, in 40 min, but it would break up a machine that bigger jobs may need whole."), split.why)
        let peers = try race(#"{"gpu_profile":"a100","wait_s":0,"compute_s":2400,"peer_impact_penalty_s":5800,"score":8200}"#)
        XCTAssertTrue(peers.why.contains("but it would hold up other people’s jobs."), peers.why)
        let held = try race(#"{"gpu_profile":"h200","wait_s":0,"compute_s":900,"quota_throttled":true,"score":9000}"#)
        XCTAssertTrue(held.why.contains("An H200 finishes sooner, in 15 min, but you are at your limit for it."), held.why)
        let later = try race(#"{"gpu_profile":"a100","wait_s":9000,"compute_s":2400,"score":11400}"#)
        XCTAssertFalse(later.why.contains("sooner"), later.why)
    }

    func testDurationsReadAsWords() {
        XCTAssertEqual([20, 2460, 5400, 172_800, 183_600].map { ShellText.duration($0) }, ["1 min", "41 min", "1 h 30 min", "2 days", "2 days 3 h"])
        XCTAssertEqual([4_800, 10_700, 200_000].map { ShellText.duration($0, rough: true) }, ["80 min", "3 h", "2 days"])
    }
}
