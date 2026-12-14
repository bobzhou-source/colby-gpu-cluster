import Foundation
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class HubTransportTests: XCTestCase {
    private let hub = ClusterSource.hubSocket(path: "/tmp/hub-test.sock")
    private let ssh = ClusterSource.ssh(host: "colby", privateMux: true)
    private let page = ClusterSource.statusPage(url: ClusterSourceDefaults.statusPageURL)

    func testHubOptionalGapsAreFreshAndCacheableButMissingSchedulerDataFallsBack() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = root.appendingPathComponent("snapshot.json")
        let requests = HubRequests()
        let hub = self.hub
        let fresh = fixture("available", incomplete: ["capacity.topology", "capacity.telemetry", "leases.leases"])
        let partial = fixture("missing-gpu-counts", incomplete: ["capacity.nodes"])
        let fallback = fixture("ssh")
        let store = ClusterStore(fetchSnapshot: { source in
            let attempt = await requests.record(source)
            if source == hub { return attempt == 1 ? fresh : partial }
            return fallback
        }, cacheURL: cache)
        await store.configureRefresh(.init(source: hub, enabled: false, interval: 30, sshHost: "colby"))?.value
        XCTAssertEqual(store.snapshot, fresh)
        XCTAssertEqual(store.activeTransportBadge, "Hub")
        XCTAssertEqual(store.refreshState(at: fresh.generatedAt), .fresh)
        XCTAssertEqual(ClusterSnapshotCache.load(from: cache, source: hub), fresh)

        await store.refresh(source: hub)
        XCTAssertEqual(store.snapshot, fallback)
        XCTAssertEqual(store.activeTransportBadge, "SSH")
        XCTAssertEqual(ClusterSnapshotCache.load(from: cache, source: hub), fallback)
        XCTAssertFalse(store.isRefreshing)
    }

    func testFreshEnvelopeDoesNotHideAnOutdatedJobsCensus() async {
        let hub = self.hub
        let initial = fixture("hub")
        var oldCoverage = initial
        oldCoverage.coverage = [
            "nodes": .init(status: .complete, observedAt: initial.generatedAt),
            "jobs": .init(status: .complete, observedAt: initial.generatedAt.addingTimeInterval(-180)),
        ]
        let covered = oldCoverage
        let fallback = fixture("ssh")
        let store = ClusterStore(fetchSnapshot: { $0 == hub ? covered : fallback })
        await store.configureRefresh(.init(source: hub, enabled: false, interval: 60, sshHost: "colby"))?.value

        XCTAssertEqual(store.activeTransportBadge, "SSH")
        XCTAssertEqual(store.snapshot, fallback)
    }

    func testExplicitHubUsesConfiguredPrivateSSHThenCountsOnlyPage() async {
        let requests = HubRequests()
        let page = self.page
        let published = fixture("public")
        let store = ClusterStore(fetchSnapshot: { source in
            await requests.record(source)
            if source == page { return published }
            throw URLError(.cannotConnectToHost)
        })
        await store.configureRefresh(.init(source: hub, enabled: false, interval: 30,
                                           fallbackToStatusPage: true, sshHost: " colby ", privateSSHMux: true))?.value
        let attempts = await requests.sources
        XCTAssertEqual(attempts, [hub, ssh, page])
        XCTAssertEqual(store.activeSource, hub)
        XCTAssertEqual(store.activeTransportBadge, "Status Page")
        XCTAssertEqual(store.snapshot.nodes.first?.name, "public")
        XCTAssertFalse(store.snapshot.queuePublished)
        XCTAssertTrue(store.snapshot.pending.isEmpty)
        XCTAssertNil(store.snapshot.leases)
        XCTAssertNil(store.snapshot.staleLeases)
        XCTAssertNil(store.errorMessage)
        XCTAssertFalse(store.isRefreshing)
    }

    func testExplicitHubWithNoSSHHostCanFallBackDirectlyToPage() async {
        let requests = HubRequests()
        let page = self.page
        let published = fixture("public")
        let store = ClusterStore(fetchSnapshot: { source in
            await requests.record(source)
            if source == page { return published }
            throw URLError(.cannotConnectToHost)
        })
        await store.configureRefresh(.init(source: hub, enabled: false, interval: 30, fallbackToStatusPage: true))?.value
        let attempts = await requests.sources
        XCTAssertEqual(attempts, [hub, page])
        XCTAssertEqual(store.activeTransportBadge, "Status Page")
        XCTAssertFalse(store.isRefreshing)
    }

    func testSSHPreferenceUsesHubFirstAndFallsBackForStaleAndFailedHub() async throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data().write(to: marker)
        defer { try? FileManager.default.removeItem(at: marker) }
        let hub = ClusterSource.hubSocket(path: marker.path)
        let ssh = self.ssh
        let requests = HubRequests()
        let fresh = fixture("hub")
        let stale = fixture("old-hub", at: .now.addingTimeInterval(-600))
        let fromSSH = fixture("ssh")
        let store = ClusterStore(fetchSnapshot: { source in
            let attempt = await requests.record(source)
            if source == ssh { return fromSSH }
            switch attempt {
            case 1: return fresh
            case 2: return stale
            default: throw URLError(.cannotConnectToHost)
            }
        })
        await store.configureRefresh(.init(source: ssh, enabled: false, interval: 60, hubSocketPath: marker.path))?.value
        XCTAssertEqual(store.snapshot, fresh)
        XCTAssertEqual(store.activeTransportBadge, "Hub")
        XCTAssertFalse(store.isRefreshing)

        await store.refresh(source: ssh)
        XCTAssertEqual(store.snapshot, fromSSH)
        XCTAssertEqual(store.activeTransportBadge, "SSH")
        XCTAssertFalse(store.isRefreshing)
        await store.refresh(source: ssh)
        XCTAssertEqual(store.snapshot, fromSSH)
        XCTAssertEqual(store.activeTransportBadge, "SSH")
        XCTAssertNil(store.errorMessage)
        XCTAssertFalse(store.isRefreshing)

        await store.configureRefresh(.init(source: ssh, enabled: false, interval: 60,
                                           hubSocketPath: marker.path, preferHubSocket: false))?.value
        let attempts = await requests.sources
        XCTAssertEqual(attempts, [hub, hub, ssh, hub, ssh, ssh])
    }

    func testSSHPreferenceSkipsMissingPathAndKeepsDataIfAllTransportsFail() async {
        let requests = HubRequests()
        let ssh = self.ssh
        let lastGood = fixture("old-ssh")
        let store = ClusterStore(fetchSnapshot: { source in
            let index = await requests.record(source)
            if index == 1 { return lastGood }
            throw URLError(.cannotConnectToHost)
        })
        await store.configureRefresh(.init(source: ssh, enabled: false, interval: 60,
                                           fallbackToStatusPage: true, hubSocketPath: "/tmp/no-hub-\(UUID()).sock"))?.value
        await store.refresh(source: ssh)
        let attempts = await requests.sources
        XCTAssertEqual(attempts, [ssh, ssh, page])
        XCTAssertEqual(store.snapshot, lastGood)
        XCTAssertEqual(store.activeTransportBadge, "SSH")
        XCTAssertNotNil(store.errorMessage)
        XCTAssertFalse(store.isRefreshing)
    }

    func testStreamDisconnectFallsBackImmediatelyThenRetriesWithBoundedBackoff() async throws {
        let streams = HubStreams()
        let sleeps = HubSleeps()
        let requests = HubRequests()
        let hub = self.hub
        let initial = fixture("initial")
        let live = fixture("live", at: initial.generatedAt.addingTimeInterval(1))
        let fallback = fixture("fallback", at: live.generatedAt)
        let store = ClusterStore(fetchSnapshot: { source in
            await requests.record(source)
            return source == hub ? initial : fallback
        }, sleep: { try await sleeps.sleep($0) }, streamSnapshots: { _ in streams.open() })
        defer { store.shutdown() }
        await store.configureRefresh(.init(source: hub, enabled: true, interval: 60,
                                           sshHost: "colby", privateSSHMux: true))?.value
        try await eventually { streams.count == 1 }
        streams.send(live, on: 0)
        try await eventually { store.activeTransportBadge == "Hub Live" }
        XCTAssertEqual(store.snapshot, live)
        XCTAssertFalse(store.isRefreshing)

        for (index, delay) in [2, 4, 8, 30, 30].enumerated() {
            streams.finish(index)
            try await eventually { await sleeps.retries.count == index + 1 }
            let recorded = await sleeps.retries
            XCTAssertEqual(recorded.last, .seconds(delay))
            if index == 0 {
                try await eventually { store.activeTransportBadge == "SSH" && !store.isRefreshing }
                XCTAssertEqual(store.snapshot, fallback)
            }
            await sleeps.releaseRetry(index)
            try await eventually { streams.count == index + 2 }
        }
        let attempts = await requests.sources
        XCTAssertEqual(attempts, [hub, ssh], "Failed reconnects must not repeatedly poll the login node")
        streams.send(fixture("restored", at: live.generatedAt.addingTimeInterval(1)), on: 5)
        try await eventually { store.activeTransportBadge == "Hub Live" }
        XCTAssertEqual(store.snapshot.nodes.first?.name, "restored")
    }

    func testSleepWakeNetworkSettingsSwitchAndShutdownCancelOldStreams() async throws {
        let streams = HubStreams()
        let sleeps = HubSleeps()
        let requests = HubRequests()
        let initial = fixture("initial")
        let store = ClusterStore(fetchSnapshot: { source in
            await requests.record(source)
            return initial
        }, sleep: { try await sleeps.sleep($0) }, streamSnapshots: { _ in streams.open() })
        defer { store.shutdown() }
        let enabled = RefreshConfiguration(source: hub, enabled: true, interval: 60)
        await store.configureRefresh(enabled)?.value
        try await eventually { streams.count == 1 }
        streams.send(initial, on: 0)
        try await eventually { store.activeTransportBadge == "Hub Live" }

        store.systemWillSleep()
        try await eventually { streams.wasCancelled(0) }
        XCTAssertEqual(store.activeTransportBadge, "Hub")
        let wake = store.systemDidWake()
        try await eventually { await sleeps.retries == [.seconds(4)] }
        XCTAssertNil(store.networkPathChanged(isSatisfied: false))
        XCTAssertNil(store.networkPathChanged(isSatisfied: true))
        await sleeps.releaseRetry(0)
        await wake?.value
        try await eventually { streams.count == 2 }
        let wakeRequests = await requests.sources
        XCTAssertEqual(wakeRequests, [hub, hub])

        XCTAssertNil(store.networkPathChanged(isSatisfied: false))
        await store.networkPathChanged(isSatisfied: true)?.value
        try await eventually { streams.wasCancelled(1) && streams.count == 3 }
        XCTAssertNil(store.networkPathChanged(isSatisfied: true))
        store.configureRefresh(.init(source: hub, enabled: false, interval: 60))
        try await eventually { streams.wasCancelled(2) }
        XCTAssertEqual(store.snapshot, initial)
        await store.configureRefresh(enabled)?.value
        try await eventually { streams.count == 4 }

        await store.configureRefresh(.init(source: page, enabled: false, interval: 60))?.value
        try await eventually { streams.wasCancelled(3) }
        streams.send(fixture("late"), on: 3)
        XCTAssertEqual(store.activeTransportBadge, "Status Page")
        XCTAssertEqual(store.snapshot, initial)
        await store.configureRefresh(enabled)?.value
        try await eventually { streams.count == 5 }
        store.shutdown()
        try await eventually { streams.wasCancelled(4) }
        let finalRequests = await requests.sources
        XCTAssertEqual(finalRequests, [hub, hub, hub, hub, page, hub])
        XCTAssertFalse(store.isRefreshing)
    }

    func testQuietLiveStreamRevalidatesLocallyAndFallsBackWhenSnapshotStopsUpdating() async throws {
        let streams = HubStreams()
        let sleeps = HubSleeps(capturePeriodic: true)
        let requests = HubRequests()
        let hub = self.hub
        let initial = fixture("quiet")
        let verified = fixture("quiet", at: initial.generatedAt.addingTimeInterval(1))
        let stale = fixture("stale", at: initial.generatedAt.addingTimeInterval(-180))
        let fallback = fixture("ssh", at: initial.generatedAt.addingTimeInterval(2))
        let store = ClusterStore(fetchSnapshot: { source in
            let attempt = await requests.record(source)
            if source != hub { return fallback }
            return attempt == 1 ? initial : attempt == 2 ? verified : stale
        }, sleep: { try await sleeps.sleep($0) }, streamSnapshots: { _ in streams.open() })
        defer { store.shutdown() }
        await store.configureRefresh(.init(source: hub, enabled: true, interval: 60, sshHost: "colby"))?.value
        try await eventually { await sleeps.retries.count == 1 }
        try await eventually { streams.count == 1 }
        streams.send(initial, on: 0)
        try await eventually { await sleeps.retries.count == 2 }
        await sleeps.releaseRetry(1)

        try await eventually { store.snapshot.generatedAt == verified.generatedAt && !store.isRefreshing }
        XCTAssertEqual(store.activeTransportBadge, "Hub Live")
        XCTAssertEqual(streams.count, 1)
        XCTAssertFalse(streams.wasCancelled(0))
        try await eventually { await sleeps.retries.count == 3 }
        let pollDelays = await sleeps.retries
        XCTAssertEqual(pollDelays, [.seconds(60), .seconds(60), .seconds(60)])
        await sleeps.releaseRetry(2)

        try await eventually { streams.wasCancelled(0) && store.activeTransportBadge == "SSH" && !store.isRefreshing }
        XCTAssertEqual(store.snapshot, fallback)
        let attempts = await requests.sources
        XCTAssertEqual(attempts, [hub, hub, hub, .ssh(host: "colby")])
    }

    func testStaleFrameClosesStreamAndTriggersFallbackWithoutReplacingLiveData() async throws {
        let streams = HubStreams()
        let requests = HubRequests()
        let hub = self.hub
        let initial = fixture("valid")
        let store = ClusterStore(fetchSnapshot: { source in
            await requests.record(source)
            if source == hub { return initial }
            throw URLError(.cannotConnectToHost)
        }, streamSnapshots: { _ in streams.open() })
        defer { store.shutdown() }
        await store.configureRefresh(.init(source: hub, enabled: true, interval: 30, sshHost: "colby"))?.value
        try await eventually { streams.count == 1 }
        streams.send(initial, on: 0)
        try await eventually { store.activeTransportBadge == "Hub Live" }
        streams.send(fixture("stale", at: initial.generatedAt.addingTimeInterval(-180)), on: 0)
        try await eventually { streams.wasCancelled(0) && store.errorMessage != nil && !store.isRefreshing }
        let attempts = await requests.sources
        XCTAssertEqual(attempts, [hub, .ssh(host: "colby")])
        XCTAssertEqual(store.snapshot, initial)
        XCTAssertEqual(store.activeTransportBadge, "Hub")
        XCTAssertEqual(store.refreshState(at: initial.generatedAt), .stale)
    }

    func testFreshStreamWinsOverInFlightSSHFallback() async throws {
        let streams = HubStreams()
        let requests = HubRequests()
        let sleeps = HubSleeps()
        let hub = self.hub
        let initial = fixture("hub")
        let fallback = fixture("late-ssh", at: initial.generatedAt.addingTimeInterval(2))
        let releaseSSH = AsyncStream<Void>.makeStream()
        let store = ClusterStore(fetchSnapshot: { source in
            await requests.record(source)
            if source == hub { return initial }
            for await _ in releaseSSH.stream { break }
            return fallback
        }, sleep: { try await sleeps.sleep($0) }, streamSnapshots: { _ in streams.open() })
        defer {
            releaseSSH.continuation.finish()
            store.shutdown()
        }
        await store.configureRefresh(.init(source: hub, enabled: true, interval: 60, sshHost: "colby"))?.value
        try await eventually { streams.count == 1 }
        streams.finish(0)
        try await eventually {
            let requested = await requests.sources.count
            let retries = await sleeps.retries.count
            return requested == 2 && retries == 1
        }
        await sleeps.releaseRetry(0)
        try await eventually { streams.count == 2 }
        streams.send(fixture("stream", at: initial.generatedAt.addingTimeInterval(1)), on: 1)
        try await eventually { store.activeTransportBadge == "Hub Live" }
        releaseSSH.continuation.finish()
        try await eventually { !store.isRefreshing }
        XCTAssertEqual(store.snapshot.nodes.first?.name, "stream")
        XCTAssertEqual(store.activeTransportBadge, "Hub Live")
        XCTAssertNil(store.errorMessage)
    }

    func testWatchGapRevalidatesSchedulerAndRequestsReplayFromLastDeliveredEvent() async throws {
        let sleeps = HubSleeps()
        let requests = HubRequests()
        let initial = fixture("initial")
        let recovered = fixture("recovered", at: initial.generatedAt.addingTimeInterval(1))
        let store = ClusterStore(fetchSnapshot: { source in
            await requests.record(source) == 1 ? initial : recovered
        }, sleep: { try await sleeps.sleep($0) }, streamEvents: { _, after in
            HubEventStream { inbox, signal in
                do {
                    if after == nil {
                        try inbox.append(.snapshot(initial), signal: signal)
                        var closed = HubWatchEvent(type: .leaseClosed, leaseID: "one")
                        closed.eventID = 20
                        try inbox.append(.watch(closed), signal: signal)
                    } else if after == 20 {
                        try inbox.append(.watchCursor(.init(eventID: 21, epoch: "same")), signal: signal)
                    }
                    var terminal = HubWatchEvent(type: .jobTerminal, jobID: "42", state: "FAILED")
                    terminal.eventID = 22
                    terminal.hubEpoch = "same"
                    try inbox.append(.watch(terminal), signal: signal)
                    if after == 20 { try inbox.append(.snapshot(recovered), signal: signal) }
                } catch {
                    signal.finish(throwing: error)
                }
                return { signal.finish() }
            }
        })
        defer { store.shutdown() }
        await store.configureRefresh(.init(source: hub, enabled: true, interval: 60))?.value
        try await eventually { await sleeps.retries == [.seconds(2)] }
        XCTAssertEqual(store.hubEvents.compactMap(\.eventID), [20])
        try await eventually { await requests.sources.count == 2 }
        await sleeps.releaseRetry(0)
        try await eventually { store.hubEvents.compactMap(\.eventID) == [20, 22] && store.activeTransportBadge == "Hub Live" }
        XCTAssertEqual(store.snapshot, recovered)
        XCTAssertEqual(store.hubEvents.last?.state, "FAILED")
    }

    private func fixture(_ name: String, at time: Date = .now, incomplete: [String] = []) -> ClusterSnapshot {
        let lease = SnapshotLease(id: "lease", profile: "l4", state: "running", jobID: "1",
                                  jobState: "RUNNING", node: name, expiresAt: nil)
        return ClusterSnapshot(generatedAt: time, nodes: [ClusterNode(
            name: name, gres: [GPUResource(gpuType: "L4", profile: "l4", vramGB: 24, count: 1, used: 0)],
            state: "idle", status: .idle, stateLabel: "Idle", jobs: []
        )], pending: [PendingJob(id: "2", user: "owner", name: "job", reason: "Priority", limitSeconds: 60, gpuRequests: [])],
           leases: [lease], staleLeases: [lease], incomplete: incomplete)
    }

    private func eventually(_ predicate: @MainActor () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !(await predicate()) {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting for hub transport transition")
                throw URLError(.timedOut)
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

private actor HubRequests {
    private(set) var sources: [ClusterSource] = []

    @discardableResult
    func record(_ source: ClusterSource) -> Int {
        sources.append(source)
        return sources.count
    }
}

private actor HubSleeps {
    let capturePeriodic: Bool
    private(set) var retries: [Duration] = []
    private var waiters: [Int: CheckedContinuation<Void, Error>] = [:]

    init(capturePeriodic: Bool = false) { self.capturePeriodic = capturePeriodic }

    func sleep(_ duration: Duration) async throws {
        if !capturePeriodic, duration >= .seconds(60) { return try await Task.sleep(for: duration) }
        try Task.checkCancellation()
        let index = retries.count
        retries.append(duration)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiters[index] = $0 }
        } onCancel: {
            Task { await self.cancel(index) }
        }
    }

    func releaseRetry(_ index: Int) { waiters.removeValue(forKey: index)?.resume() }
    private func cancel(_ index: Int) { waiters.removeValue(forKey: index)?.resume(throwing: CancellationError()) }
}

private final class HubStreams: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [AsyncThrowingStream<ClusterSnapshot, Error>.Continuation] = []
    private var cancelled: Set<Int> = []

    var count: Int { lock.withLock { continuations.count } }

    func open() -> AsyncThrowingStream<ClusterSnapshot, Error> {
        let pair = AsyncThrowingStream<ClusterSnapshot, Error>.makeStream()
        lock.withLock {
            let index = continuations.count
            pair.continuation.onTermination = { [weak self] reason in
                guard case .cancelled = reason, let self else { return }
                self.lock.withLock { _ = self.cancelled.insert(index) }
            }
            continuations.append(pair.continuation)
        }
        return pair.stream
    }

    func wasCancelled(_ index: Int) -> Bool { lock.withLock { cancelled.contains(index) } }
    func send(_ snapshot: ClusterSnapshot, on index: Int) { _ = lock.withLock { continuations[index] }.yield(snapshot) }
    func finish(_ index: Int) { lock.withLock { continuations[index] }.finish() }
}
