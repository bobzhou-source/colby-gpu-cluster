import Foundation
import XCTest
@testable import ColbyGPUCluster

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

    func testWakeSettlesFourSecondsAndCoalescesRepeatedWakeAndPathRecovery() async {
        let clock = RefreshSleepProbe()
        let fetches = RefreshFetchProbe()
        let good = fixture(node: "live")
        let store = ClusterStore(fetchSnapshot: { _ in
            await fetches.record()
            return good
        }, sleep: { try await clock.sleep($0) })
        defer { store.shutdown() }

        await store.configureRefresh(RefreshConfiguration(source: page, enabled: true, interval: 30))?.value
        let initialDelay = await clock.request(0)
        XCTAssertEqual(initialDelay, .seconds(30))
        let wake = store.systemDidWake()
        let wakeDelay = await clock.request(1)
        XCTAssertEqual(wakeDelay, .seconds(4))
        XCTAssertEqual(store.refreshState(at: observed), .refreshing)
        XCTAssertEqual(store.refreshState(at: observed.addingTimeInterval(121)), .stale)
        XCTAssertNotNil(store.systemDidWake())
        XCTAssertNil(store.networkPathChanged(isSatisfied: false))
        XCTAssertNil(store.networkPathChanged(isSatisfied: true))
        let beforeSettle = await fetches.count
        XCTAssertEqual(beforeSettle, 1)

        await clock.release(1)
        await wake?.value
        let afterWakeDelay = await clock.request(2)
        let totalFetches = await fetches.count
        XCTAssertEqual(afterWakeDelay, .seconds(30))
        XCTAssertEqual(totalFetches, 2)
        XCTAssertEqual(store.refreshState(at: observed), .fresh)
    }

    func testInterruptedWakeSettlingDoesNotLeaveRefreshInProgress() async {
        let good = fixture(node: "loaded")
        let store = ClusterStore(fetchSnapshot: { _ in good }, sleep: { duration in
            if duration == .seconds(4) { throw URLError(.cancelled) }
            try await Task.sleep(for: duration)
        })
        defer { store.shutdown() }
        await store.configureRefresh(.init(source: page, enabled: true, interval: 30))?.value
        await store.systemDidWake()?.value
        XCTAssertFalse(store.isRefreshing)
        XCTAssertEqual(store.refreshState(at: observed), .fresh)
    }

    func testNetworkRecoveryDuringWakeFetchRetriesImmediatelyAndCoalescesEdges() async {
        let clock = RefreshSleepProbe()
        let fetches = RefreshFetchProbe()
        let wakeEntered = RefreshTestGate()
        let releaseWakeFetch = RefreshTestGate()
        let initial = fixture(node: "initial")
        let recovered = fixture(node: "recovered", offset: 10)
        let store = ClusterStore(fetchSnapshot: { _ in
            switch await fetches.record() {
            case 1: return initial
            case 2:
                await wakeEntered.open()
                await releaseWakeFetch.wait()
                throw URLError(.notConnectedToInternet)
            default: return recovered
            }
        }, sleep: { try await clock.sleep($0) })
        defer { store.shutdown() }

        await store.configureRefresh(.init(source: page, enabled: true, interval: 30))?.value
        _ = await clock.request(0)
        let wake = store.systemDidWake()
        _ = await clock.request(1)
        await clock.release(1)
        await wakeEntered.wait()

        XCTAssertNil(store.networkPathChanged(isSatisfied: false))
        XCTAssertNotNil(store.networkPathChanged(isSatisfied: true))
        XCTAssertNil(store.networkPathChanged(isSatisfied: true))
        XCTAssertNil(store.networkPathChanged(isSatisfied: false))
        XCTAssertNotNil(store.networkPathChanged(isSatisfied: true))
        let beforeRecovery = await fetches.count
        XCTAssertEqual(beforeRecovery, 2)
        await releaseWakeFetch.open()
        await wake?.value

        let totalFetches = await fetches.count
        XCTAssertEqual(totalFetches, 3)
        XCTAssertEqual(store.snapshot.nodes.first?.name, "recovered")
        XCTAssertNil(store.errorMessage)
        XCTAssertEqual(store.consecutiveSnapshotFailures, 0)
    }

    func testSwitchingSourceDuringSettleDoesNotDelayNewSourceOrClearItsWake() async throws {
        let clock = RefreshSleepProbe()
        let settles = RefreshFetchProbe()
        let fetches = RefreshFetchProbe()
        let oldSettleEntered = RefreshTestGate()
        let finishOldSettle = RefreshTestGate()
        let old = fixture(node: "old")
        let current = fixture(node: "current")
        let other = ClusterSource.localSnapshotFile(path: "/fixture/local.json")
        let store = ClusterStore(fetchSnapshot: { source in
            await fetches.record()
            return source == other ? current : old
        }, sleep: { duration in
            if duration == .seconds(4), await settles.record() == 1 {
                await oldSettleEntered.open()
                await finishOldSettle.wait()
            } else {
                try await clock.sleep(duration)
            }
        })
        defer { store.shutdown() }

        await store.configureRefresh(.init(source: page, enabled: true, interval: 30))?.value
        _ = await clock.request(0)
        let oldWake = try XCTUnwrap(store.systemDidWake())
        await oldSettleEntered.wait()
        let change = store.configureRefresh(.init(source: other, enabled: true, interval: 30))
        guard let change, oldWake.isCancelled else {
            await finishOldSettle.open()
            XCTFail("The source switch must supersede the old settle and refresh immediately.")
            return
        }
        await change.value
        XCTAssertEqual(store.snapshot.nodes.first?.name, "current")
        XCTAssertEqual(store.refreshState(at: observed), .fresh)

        _ = await clock.request(1)
        let newWake = store.systemDidWake()
        // Let the canceled sleep return normally only after the replacement wake starts.
        await finishOldSettle.open()
        await oldWake.value
        guard let newWake else {
            XCTFail("The replacement source must be able to start its own wake refresh.")
            return
        }
        XCTAssertEqual(store.refreshState(at: observed), .refreshing)
        let settleDelay = await clock.request(2)
        XCTAssertEqual(settleDelay, .seconds(4))
        await clock.release(2)
        await newWake.value

        let totalFetches = await fetches.count
        XCTAssertEqual(totalFetches, 3)
        XCTAssertEqual(store.snapshot.nodes.first?.name, "current")
        XCTAssertEqual(store.refreshState(at: observed), .fresh)
    }

    func testSourceSwitchDropsReconnectQueuedForSupersededWakeFetch() async {
        let clock = RefreshSleepProbe()
        let fetches = RefreshFetchProbe()
        let wakeEntered = RefreshTestGate()
        let releaseWakeFetch = RefreshTestGate()
        let old = fixture(node: "old")
        let current = fixture(node: "current")
        let other = ClusterSource.localSnapshotFile(path: "/fixture/local.json")
        let store = ClusterStore(fetchSnapshot: { source in
            if await fetches.record() == 2 {
                await wakeEntered.open()
                await releaseWakeFetch.wait()
            }
            return source == other ? current : old
        }, sleep: { try await clock.sleep($0) })
        defer { store.shutdown() }

        await store.configureRefresh(.init(source: page, enabled: true, interval: 30))?.value
        _ = await clock.request(0)
        let wake = store.systemDidWake()
        _ = await clock.request(1)
        await clock.release(1)
        await wakeEntered.wait()
        XCTAssertNil(store.networkPathChanged(isSatisfied: false))
        XCTAssertNotNil(store.networkPathChanged(isSatisfied: true))
        let change = store.configureRefresh(.init(source: other, enabled: true, interval: 30))
        await releaseWakeFetch.open()
        await change?.value
        await wake?.value

        let totalFetches = await fetches.count
        XCTAssertEqual(totalFetches, 3)
        XCTAssertEqual(store.snapshot.nodes.first?.name, "current")
    }

    func testRefreshByHostTrimsBeforeSelectingAndFetchingSource() async {
        let good = fixture(node: "live")
        let source = ClusterSource.ssh(host: "colby")
        let store = ClusterStore(fetchSnapshot: { requested in
            guard requested == source else { throw URLError(.unsupportedURL) }
            return good
        })
        await store.refresh(host: "  colby \n")
        XCTAssertEqual(store.activeSource, source)
        XCTAssertEqual(store.snapshot.nodes.first?.name, "live")
    }

    func testPathRisingEdgeCancelsBackoffAndSharesTheNextFetch() async {
        let clock = RefreshSleepProbe()
        let fetches = RefreshFetchProbe()
        let releaseSecond = RefreshTestGate()
        let secondEntered = RefreshTestGate()
        let good = fixture(node: "recovered")
        let store = ClusterStore(fetchSnapshot: { _ in
            if await fetches.record() == 1 { throw URLError(.notConnectedToInternet) }
            await secondEntered.open()
            await releaseSecond.wait()
            return good
        }, sleep: { try await clock.sleep($0) })
        defer { store.shutdown() }

        await store.configureRefresh(RefreshConfiguration(source: page, enabled: true, interval: 30))?.value
        let backoff = await clock.request(0)
        XCTAssertEqual(backoff, .seconds(60))
        XCTAssertNil(store.networkPathChanged(isSatisfied: true), "Initial path status is not a rising edge")
        XCTAssertNil(store.networkPathChanged(isSatisfied: false))
        let recovery = store.networkPathChanged(isSatisfied: true)
        await secondEntered.wait()
        XCTAssertNil(store.networkPathChanged(isSatisfied: true))
        // Even another full path transition during that read must not enqueue work.
        XCTAssertNil(store.networkPathChanged(isSatisfied: false))
        let concurrent = store.networkPathChanged(isSatisfied: true)
        await releaseSecond.open()
        await recovery?.value
        await concurrent?.value
        let resumedDelay = await clock.request(1)
        let totalFetches = await fetches.count
        XCTAssertEqual(resumedDelay, .seconds(30))
        XCTAssertEqual(totalFetches, 2)
        XCTAssertEqual(store.snapshot.nodes.first?.name, "recovered")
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

    func testLoadReturnsLastSavedSnapshot() {
        let cache = temporaryCacheURL()
        let first = fixture(node: "first")
        let second = fixture(node: "second", offset: 8)
        ClusterSnapshotCache.save(first, to: cache, source: page)
        XCTAssertEqual(ClusterSnapshotCache.load(from: cache, source: page), first)
        ClusterSnapshotCache.save(second, to: cache, source: page)
        XCTAssertEqual(ClusterSnapshotCache.load(from: cache, source: page), second)
    }

    func testUnchangedContentPollDoesNotRewriteCache() async throws {
        let cache = temporaryCacheURL()
        let first = fixture(node: "same")
        var laterSnapshot = first
        laterSnapshot.generatedAt = first.generatedAt.addingTimeInterval(12)
        let later = laterSnapshot
        let store = ClusterStore(fetchSnapshot: { _ in first }, cacheURL: cache)
        await store.refresh(source: page)
        let before = try Data(contentsOf: cache)
        let beforeDate = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: cache.path)[.modificationDate] as? Date
        )
        store.fetchSnapshot = { _ in later }
        await store.refresh(source: page)
        XCTAssertEqual(store.snapshot.generatedAt, later.generatedAt)
        XCTAssertEqual(try Data(contentsOf: cache), before)
        XCTAssertEqual(
            try FileManager.default.attributesOfItem(atPath: cache.path)[.modificationDate] as? Date,
            beforeDate
        )
        XCTAssertEqual(ClusterSnapshotCache.load(from: cache, source: page), first)
    }

    func testChangedContentPollRewritesCache() async throws {
        let cache = temporaryCacheURL()
        let first = fixture(node: "before")
        let changed = fixture(node: "after", offset: 4)
        let store = ClusterStore(fetchSnapshot: { _ in first }, cacheURL: cache)
        await store.refresh(source: page)
        XCTAssertEqual(ClusterSnapshotCache.load(from: cache, source: page), first)
        store.fetchSnapshot = { _ in changed }
        await store.refresh(source: page)
        XCTAssertEqual(ClusterSnapshotCache.load(from: cache, source: page), changed)
    }

    func testShutdownIsBoundedWhileCacheCoalescesPendingWrites() async {
        let cache = SnapshotCacheWriter()
        let store = ClusterStore(cacheWriter: cache)
        let release = DispatchSemaphore(value: 0)
        let writes = AsyncStream<Int>.makeStream()
        cache.enqueue {
            writes.continuation.yield(1)
            _ = release.wait(timeout: .now() + 2)
        }
        var iterator = writes.stream.makeAsyncIterator()
        let first = await iterator.next()
        XCTAssertEqual(first, 1)
        cache.enqueue { writes.continuation.yield(2) }
        cache.enqueue { writes.continuation.yield(3) }

        let start = ContinuousClock.now
        store.shutdown()
        let elapsed = ContinuousClock.now - start
        release.signal()
        await cache.flush()
        writes.continuation.finish()

        XCTAssertLessThan(elapsed, .milliseconds(500))
        let newest = await iterator.next()
        let end = await iterator.next()
        XCTAssertEqual(newest, 3)
        XCTAssertNil(end)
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

private actor RefreshFetchProbe {
    private(set) var count = 0
    @discardableResult func record() -> Int { count += 1; return count }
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

private actor RefreshSleepProbe {
    private var delays: [Duration] = []
    private var releaseWaiters: [Int: CheckedContinuation<Void, Error>] = [:]
    private var observers: [Int: CheckedContinuation<Duration, Never>] = [:]

    func sleep(_ delay: Duration) async throws {
        try Task.checkCancellation()
        let index = delays.count
        delays.append(delay)
        observers.removeValue(forKey: index)?.resume(returning: delay)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { releaseWaiters[index] = $0 }
        } onCancel: {
            Task { await self.cancel(index) }
        }
    }

    func request(_ index: Int) async -> Duration {
        if index < delays.count { return delays[index] }
        return await withCheckedContinuation { observers[index] = $0 }
    }

    func release(_ index: Int) { releaseWaiters.removeValue(forKey: index)?.resume() }
    private func cancel(_ index: Int) { releaseWaiters.removeValue(forKey: index)?.resume(throwing: CancellationError()) }
}
