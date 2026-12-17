import Foundation
import Observation
import ServiceManagement
import SwiftUI
import AppKit
import Darwin
import Network
@MainActor @Observable
final class ClusterStore {
    static let shared = ClusterStore(cacheURL: ClusterSnapshotCache.defaultURL)
    let preferences: AppPreferences
    @ObservationIgnored var fetchSnapshot: @Sendable (ClusterSource) async throws -> ClusterSnapshot
    private(set) var activeSource: ClusterSource?
    private(set) var gpuTelemetry: GPUTelemetrySnapshot = .empty
    private(set) var hubEvents: [HubWatchEvent] = []
    var snapshot: ClusterSnapshot = .empty
    @ObservationIgnored private var schedulerSnapshot: ClusterSnapshot = .empty
    @ObservationIgnored private var localGPUTelemetry: GPUTelemetrySnapshot = .empty
    var isStatusPageFallback: Bool { snapshotTransport == .pageFallback }
    private var snapshotTransport: SnapshotTransport?
    var activeTransportBadge: String? { snapshotTransport?.badge }
    var statusPageFallbackMessage: String? { isStatusPageFallback ? SnapshotTransport.pageFallback.rawValue : nil }
    var isRefreshing = false
    var hasLoaded = false
    var errorMessage: String?
    var lastErrorAt: Date?
    private(set) var lastSuccessfulAt: Date?
    private(set) var consecutiveSnapshotFailures = 0
    private(set) var isCachedSnapshot = false
    private(set) var menuBarStatus = MenuBarStatusPresentation.checking
    @ObservationIgnored private var lastCompleteGeneration: Date?
    private let cacheURL: URL?
    private let sleep: @Sendable (Duration) async throws -> Void
    private let streamHubEvents: @Sendable (String, Int?) -> HubEventStream
    private let privateSSH: ClusterClient
    private let telemetryNow: @Sendable () -> Date
    private let readGPUTelemetry: @Sendable (String) async throws -> GPUTelemetrySnapshot
    private var configuration: RefreshConfiguration?
    @ObservationIgnored private let cacheWriter: SnapshotCacheWriter
    @ObservationIgnored private var privateSSHHosts = Set<String>()
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var scheduledRefresh: Task<Void, Never>?
    @ObservationIgnored private var wakeRefresh: Task<Void, Never>?
    @ObservationIgnored private var menuBarClock: Task<Void, Never>?
    @ObservationIgnored private var hubStream: Task<Void, Never>?
    @ObservationIgnored private var cacheLoadTask: Task<Void, Never>?
    @ObservationIgnored private var refreshGeneration = 0
    @ObservationIgnored private var hubStreamGeneration = 0
    @ObservationIgnored private var gpuTelemetryGeneration = 0
    @ObservationIgnored private var cacheEpoch = 0
    @ObservationIgnored private var refreshQueued = false
    @ObservationIgnored private var isPollingFallback = false
    @ObservationIgnored private var hubStreamLive = false
    @ObservationIgnored private var isSleeping = false
    @ObservationIgnored private var isSettlingWake = false
    @ObservationIgnored private var reconnectAfterWakeFetch = false
    @ObservationIgnored private var queuedHubFailure: Error?
    @ObservationIgnored private var hubWatchCursor: HubWatchCursor?
    @ObservationIgnored private var gpuTelemetryAttribution: GPUTelemetryAttribution?
    @ObservationIgnored private var cachedContent: CacheContent?
    @ObservationIgnored private var networkWasSatisfied = true

    private struct CacheContent: Equatable {
        let snapshot: ClusterSnapshot, source: String, fromHub: Bool
        let coverage: [String: SnapshotSectionCoverage]?
        init(_ snapshot: ClusterSnapshot, source: ClusterSource, fromHub: Bool) {
            var content = snapshot
            content.generatedAt = Date(timeIntervalSinceReferenceDate: 0)
            content.coverage = nil
            (self.snapshot, self.source, self.fromHub, coverage) = (content, source.identity, fromHub, snapshot.coverage)
        }
        static func == (lhs: Self, rhs: Self) -> Bool {
            guard lhs.fromHub == rhs.fromHub, lhs.source == rhs.source,
                  lhs.coverage?.count == rhs.coverage?.count else { return false }
            // An observation appearing or disappearing matters; advancing its timestamp does not.
            if let coverage = lhs.coverage {
                for (key, row) in coverage {
                    guard let other = rhs.coverage?[key], row.status == other.status, row.partitions == other.partitions,
                          (row.observedAt == nil) == (other.observedAt == nil) else { return false }
                }
            }
            return lhs.snapshot == rhs.snapshot
        }
    }
    init(
        fetchSnapshot: (@Sendable (ClusterSource) async throws -> ClusterSnapshot)? = nil,
        cacheURL: URL? = nil,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        preferences: AppPreferences = .shared,
        telemetryNow: @escaping @Sendable () -> Date = { .now },
        readGPUTelemetry: @escaping @Sendable (String) async throws -> GPUTelemetrySnapshot = { path in
            try await GPUTelemetryReader.read(path: path)
        },
        streamEvents: @escaping @Sendable (String, Int?) -> HubEventStream = { HubSocketClient().streamEvents(socketPath: $0, after: $1) },
        cacheWriter: SnapshotCacheWriter = SnapshotCacheWriter()
    ) {
        let sharedSSH = ClusterClient(), privateSSH = ClusterClient(muxMode: .private)
        self.privateSSH = privateSSH
        self.fetchSnapshot = fetchSnapshot ?? { source in
            switch source {
            case let .ssh(host, privateMux):
                return try await (privateMux ? privateSSH : sharedSSH).fetch(host: host)
            case let .statusPage(url): return try await HTTPStatusClient().fetch(urlString: url)
            case .localSnapshotFile: return try await LocalSnapshotReader.read(path: source.localSnapshotPath!)
            case .hubSocket: return try await HubSocketClient().fetch(socketPath: source.hubSocketPath!)
            }
        }
        (self.cacheURL, self.cacheWriter, self.sleep, self.preferences) = (cacheURL, cacheWriter, sleep, preferences)
        (self.telemetryNow, self.readGPUTelemetry) = (telemetryNow, readGPUTelemetry)
        streamHubEvents = streamEvents
    }
    func refresh(host: String) async { await refresh(source: .ssh(host: ClusterIdentity.trimmed(host))) }
    func refresh(source: ClusterSource) async {
        guard !Task.isCancelled else { return }
        let changedDuringRefresh = selectSource(source) && refreshTask != nil, task = requestRefresh()
        if !changedDuringRefresh { await task?.value }
    }
    @discardableResult func configureRefresh(_ next: RefreshConfiguration) -> Task<Void, Never>? {
        guard configuration != next else { return nil }
        let previous = configuration
        configuration = next
        defer { updateMenuBarStatus() }
        if selectSource(next.source) { return requestRefresh() }
        if next.sshFallback?.sshHost != previous?.sshFallback?.sshHost { gpuTelemetryGeneration &+= 1 }
        if next.hubSource != previous?.hubSource { resetHubWatchHistory() }
        let routeChanged = next.hubSource != previous?.hubSource
            || next.sshFallback != previous?.sshFallback
            || next.allowsStatusPageFallback != (previous?.allowsStatusPageFallback ?? false)
        let hubScheduleChanged = next.hubSource != nil
            && next.enabled && (previous?.enabled != true || previous?.interval != next.interval)
        if routeChanged || hubScheduleChanged {
            cancelRefreshRoute()
            return requestRefresh()
        }
        if !next.enabled {
            cancelWakeRefresh()
            cancelHubStream()
        }
        scheduleNextRefresh()
        return nil
    }
    private func selectSource(_ source: ClusterSource) -> Bool {
        guard source != activeSource else { return false }
        cancelRefreshRoute(includingScheduled: true)
        activeSource = source
        resetHubWatchHistory()
        assign(\.snapshot, .empty)
        assign(\.snapshotTransport, nil)
        assign(\.lastSuccessfulAt, nil)
        assign(\.gpuTelemetry, .empty)
        assign(\.consecutiveSnapshotFailures, 0)
        assign(\.isCachedSnapshot, false)
        (schedulerSnapshot, localGPUTelemetry) = (.empty, .empty)
        (lastCompleteGeneration, gpuTelemetryAttribution, cachedContent) = (nil, nil, nil)
        gpuTelemetryGeneration &+= 1
        cacheEpoch &+= 1
        cacheLoadTask?.cancel()
        cacheLoadTask = nil
        if let error = source.configurationError { recordError(error) }
        else {
            clearError()
            assign(\.hasLoaded, false)
            restoreCachedSnapshot(for: source)
        }
        updateMenuBarStatus()
        return true
    }

    // Avoid Observation notifications for a poll that changes no displayed value.
    private func assign<T: Equatable>(_ key: ReferenceWritableKeyPath<ClusterStore, T>, _ value: T) {
        if self[keyPath: key] != value { self[keyPath: key] = value }
    }
    private func clearError() {
        assign(\.errorMessage, nil)
        assign(\.lastErrorAt, nil)
    }
    private func recordError(_ message: String, failedPoll: Bool = false) {
        assign(\.errorMessage, message)
        lastErrorAt = .now
        if failedPoll, consecutiveSnapshotFailures < 64 { consecutiveSnapshotFailures += 1 }
        assign(\.hasLoaded, true)
    }
    private func restoreCachedSnapshot(for source: ClusterSource) {
        guard let cacheURL else { return }
        let epoch = cacheEpoch
        cacheLoadTask = Task { [weak self] in
            let record = await Task.detached(priority: .userInitiated) {
                ClusterSnapshotCache.loadRecord(from: cacheURL, source: source)
            }.value
            guard let self, !Task.isCancelled, self.cacheEpoch == epoch, self.activeSource == source,
                  let record, self.lastSuccessfulAt == nil else { return }
            self.accept(record.snapshot, for: source)
            self.lastCompleteGeneration = record.snapshot.generatedAt
            self.isCachedSnapshot = true
            self.snapshotTransport = .cached
            self.cachedContent = CacheContent(record.snapshot, source: source, fromHub: record.fromHub)
            self.updateMenuBarStatus()
        }
    }
    func settleCacheRestore() async { await cacheLoadTask?.value }
    private func cancelRefreshRoute(includingScheduled: Bool = false) {
        if includingScheduled { cancelScheduledRefresh() }
        cancelWakeRefresh()
        cancelHubStream()
        invalidateRefresh()
    }
    private func invalidateRefresh() {
        refreshGeneration &+= 1
        (refreshQueued, queuedHubFailure) = (false, nil)
        refreshTask?.cancel()
    }
    @discardableResult private func requestRefresh(afterHubFailure: Error? = nil, queueIfRefreshing: Bool = false) -> Task<Void, Never>? {
        guard !isSleeping, !isSettlingWake, let source = activeSource, source.isConfigured else { return nil }
        cancelScheduledRefresh()
        if let refreshTask {
            if refreshTask.isCancelled || queueIfRefreshing { refreshQueued = true }
            if afterHubFailure != nil, refreshTask.isCancelled || !isPollingFallback { queuedHubFailure = afterHubFailure }
            return refreshTask
        }
        assign(\.isRefreshing, true)
        let generation = refreshGeneration, fetch = fetchSnapshot
        let task = Task { [weak self] in
            guard let self else { return }
            await self.fetchAndAccept(source: source, fetch: fetch, generation: generation, afterHubFailure: afterHubFailure)
            (self.refreshTask, self.isPollingFallback) = (nil, false)
            self.assign(\.isRefreshing, self.isSettlingWake)
            let hubFailure = self.hubStreamLive ? nil : self.queuedHubFailure
            self.queuedHubFailure = nil
            if self.refreshQueued || hubFailure != nil {
                self.refreshQueued = false
                await self.requestRefresh(afterHubFailure: hubFailure)?.value
            } else { self.scheduleNextRefresh() }
        }
        refreshTask = task
        return task
    }
    private typealias Fetch = @Sendable (ClusterSource) async throws -> ClusterSnapshot
    private func fetchAndAccept(source: ClusterSource, fetch: Fetch, generation: Int, afterHubFailure: Error?) async {
        // This independent, user-selected telemetry file must load even if the
        // network fetch fails. Local snapshots instead carry their own sample.
        async let separateTelemetry: Void = readSeparateTelemetry(for: source)
        await settleCacheRestore()
        do {
            try checkRefresh(generation)
            let (next, transport) = try await fetchObservation(source, fetch: fetch, generation: generation,
                                                               afterHubFailure: afterHubFailure)
            try checkRefresh(generation)
            // A stream that recovered during a fallback poll has priority over its late result.
            if !hubStreamLive || transport.isHub {
                publish(next, for: source, transport: transport)
                if transport != .hubLive {
                    await cacheWriter.flush()
                    try checkRefresh(generation)
                }
            }
        } catch is CancellationError { return }
        catch {
            guard generation == refreshGeneration, !Task.isCancelled, !hubStreamLive else { return }
            recordError(error.localizedDescription, failedPoll: true)
        }
        updateMenuBarStatus()
        await separateTelemetry
    }
    private func fetchObservation(_ source: ClusterSource, fetch: Fetch, generation: Int,
                                  afterHubFailure: Error?) async throws -> (ClusterSnapshot, SnapshotTransport) {
        let settings = configuration?.source == source ? configuration : nil
        let hub = source.hubSocketPath == nil ? settings?.hubSource : source
        guard hub != nil || source.usesSSH else { return (try await fetch(source), source.usesLocalSnapshot ? .localFile : .page) }
        var failure = afterHubFailure
        if let hub, let path = hub.hubSocketPath, failure == nil {
            let socketReady: Bool
            if hubStreamLive || source == hub { socketReady = true } else {
                let resolved = HubSocketClient.resolvedPath(path)
                socketReady = await Task.detached(priority: .utility) {
                    FileManager.default.fileExists(atPath: resolved)
                }.value
                try checkRefresh(generation)
            }
            if socketReady {
                let lastObservation = lastSuccessfulAt
                do {
                    let next = try await fetch(hub)
                    try checkRefresh(generation)
                    try validateHubSnapshot(next, for: source)
                    if let lastCompleteGeneration, next.generatedAt < lastCompleteGeneration { throw HubSnapshotError.stale }
                    startHubStream(path: path, needsFallbackOnDisconnect: true)
                    return (next, hubStreamLive ? .hubLive : .hub)
                } catch {
                    try checkRefresh(generation, error: error)
                    // A newer push received during this read already revalidated the stream.
                    if hubStreamLive, lastObservation != lastSuccessfulAt { throw CancellationError() }
                    let wasLive = hubStreamLive
                    if wasLive { cancelHubStream() }
                    startHubStream(path: path, needsFallbackOnDisconnect: false, retryAfterDelay: wasLive)
                    failure = error
                }
            }
        }
        if hub != nil { isPollingFallback = true }
        if !hubStreamLive, let ssh = source.usesSSH ? source : settings?.sshFallback {
            if case let .ssh(host, privateMux) = ssh, privateMux { privateSSHHosts.insert(host) }
            do { return (try await fetch(ssh), .ssh) } catch {
                try checkRefresh(generation, error: error)
                failure = error
            }
        }
        // Hub/SSH exhaustion retains the last good observation unless the user enabled
        // a counts-only public fallback. The public page never overwrites the cache.
        guard !hubStreamLive, settings?.allowsStatusPageFallback == true else { throw failure ?? CancellationError() }
        do {
            var page = try await fetch(.statusPage(url: ClusterSourceDefaults.statusPageURL))
            try checkRefresh(generation)
            guard !page.nodes.isEmpty || !page.cpuNodes.isEmpty else { throw StatusFeedError.invalidSnapshot }
            for index in page.nodes.indices { page.nodes[index].jobs = [] }
            for index in page.cpuNodes.indices { page.cpuNodes[index].jobs = [] }
            (page.pending, page.cpuPending) = ([], [])
            (page.queuePublished, page.jobsScope) = (false, nil)
            (page.leases, page.staleLeases, page.telemetry) = (nil, nil, nil)
            return (page, .pageFallback)
        } catch {
            try checkRefresh(generation, error: error)
            throw failure ?? error
        }
    }
    private func checkRefresh(_ generation: Int, error: Error? = nil) throws {
        if generation != refreshGeneration || Task.isCancelled || error is CancellationError { throw CancellationError() }
    }
    private func validateHubSnapshot(_ snapshot: ClusterSnapshot, for source: ClusterSource) throws {
        let maximumAge = min(120, RefreshLoopPolicy.staleAfter(interval: configuration?.interval, source: source))
        guard !snapshot.hasMissingHubSchedulerData else { throw HubSnapshotError.incomplete }
        guard Self.isCurrent(snapshot, at: .now, maximumAge: maximumAge) else { throw HubSnapshotError.stale }
    }
    private static func isCurrent(_ snapshot: ClusterSnapshot, at now: Date, maximumAge: TimeInterval) -> Bool {
        guard RefreshLoopPolicy.isCurrent(snapshot.generatedAt, at: now, maximumAge: maximumAge) else { return false }
        guard let coverage = snapshot.coverage else { return true }
        return ["nodes", "jobs"].allSatisfy { key in
            guard let observed = coverage[key]?.observedAt else { return false }
            return RefreshLoopPolicy.isCurrent(observed, at: now, maximumAge: maximumAge)
        }
    }
    @discardableResult private func publish(_ next: ClusterSnapshot, for source: ClusterSource, transport: SnapshotTransport) -> Bool {
        let fallback = transport == .pageFallback
        // Public fallback must not set the ordering floor for an authenticated recovery.
        if !fallback, let lastCompleteGeneration, next.generatedAt < lastCompleteGeneration { return false }
        assign(\.snapshotTransport, transport)
        accept(next, for: source)
        assign(\.isCachedSnapshot, false)
        clearError()
        assign(\.consecutiveSnapshotFailures, 0)
        if !fallback, !next.hasMissingHubSchedulerData {
            lastCompleteGeneration = next.generatedAt
            enqueueCacheSaveIfNeeded(next, source: source, fromHub: transport.isHub)
        }
        return true
    }
    private func enqueueCacheSaveIfNeeded(_ snapshot: ClusterSnapshot, source: ClusterSource, fromHub: Bool) {
        guard let cacheURL else { return }
        let content = CacheContent(snapshot, source: source, fromHub: fromHub)
        guard cachedContent != content else { return }
        cachedContent = content
        cacheWriter.enqueue { ClusterSnapshotCache.save(snapshot, to: cacheURL, source: source, fromHub: fromHub) }
    }
    private func resetHubWatchHistory() {
        hubWatchCursor = nil
        if !hubEvents.isEmpty { hubEvents = [] }
    }
    private func advanceHubWatch(_ cursor: HubWatchCursor, replayingGap: Bool) throws -> Bool {
        guard cursor.eventID > 0 else { return true }
        if let previous = hubWatchCursor {
            if cursor.eventID <= previous.eventID {
                guard let epoch = cursor.epoch, let previousEpoch = previous.epoch, epoch != previousEpoch else { return false }
                requestRefresh(queueIfRefreshing: true)
            } else if cursor.eventID - previous.eventID > 1 {
                guard replayingGap else { throw HubSnapshotError.watchGap }
                requestRefresh(queueIfRefreshing: true)
            }
        }
        hubWatchCursor = HubWatchCursor(eventID: cursor.eventID, epoch: cursor.epoch ?? hubWatchCursor?.epoch)
        return true
    }
    private func startHubStream(path: String, needsFallbackOnDisconnect: Bool, retryAfterDelay: Bool = false) {
        guard hubStream == nil, !isSleeping, !isSettlingWake, let configuration, configuration.enabled,
              configuration.source == activeSource, configuration.hubSource?.hubSocketPath == path else { return }
        let generation = hubStreamGeneration, source = configuration.source
        let retryDelays: [Duration] = [.seconds(2), .seconds(4), .seconds(8), .seconds(30)]
        hubStream = Task { [weak self, streamHubEvents, sleep] in
            var needsFallback = needsFallbackOnDisconnect
            var replayingGap = false
            var retry = 0
            if retryAfterDelay {
                do { try await sleep(retryDelays[0]) } catch { return }
                retry = 1
            }
            while !Task.isCancelled, self?.hubStreamGeneration == generation {
                var firstLiveFrame: ContinuousClock.Instant?
                let failure: Error
                do {
                    let events = streamHubEvents(path, self?.hubWatchCursor?.eventID)
                    defer { events.cancel() }
                    for try await event in events {
                        guard let self, !Task.isCancelled, self.hubStreamGeneration == generation else { return }
                        switch event {
                        case let .watch(watch):
                            if let eventID = watch.eventID {
                                guard try self.advanceHubWatch(
                                    .init(eventID: eventID, epoch: watch.hubEpoch), replayingGap: replayingGap
                                ) else { continue }
                                replayingGap = false
                            } else if self.hubEvents.contains(watch) { continue }
                            if self.hubEvents.count == 512 { self.hubEvents.removeFirst() }
                            self.hubEvents.append(watch)
                        case let .watchCursor(cursor):
                            if try self.advanceHubWatch(cursor, replayingGap: replayingGap) { replayingGap = false }
                        case let .snapshot(snapshot):
                            try self.validateHubSnapshot(snapshot, for: source)
                            guard self.publish(snapshot, for: source, transport: .hubLive) else { continue }
                            firstLiveFrame = firstLiveFrame ?? .now
                            (needsFallback, self.hubStreamLive) = (true, true)
                            if self.isPollingFallback {
                                self.refreshTask?.cancel()
                                self.assign(\.isRefreshing, false)
                            }
                            self.scheduleNextRefresh()
                            self.updateMenuBarStatus()
                        }
                    }
                    failure = HubSnapshotError.disconnected
                } catch { failure = error }
                guard !Task.isCancelled, self?.hubStreamGeneration == generation else { return }
                if let firstLiveFrame, ContinuousClock.now - firstLiveFrame >= .seconds(30) { retry = 0 }
                self?.hubStreamLive = false
                if self?.snapshotTransport == .hubLive { self?.snapshotTransport = .hub }
                if (failure as? HubSnapshotError) == .watchGap || (failure as? HubSocketError) == .watchBacklog {
                    replayingGap = true
                    self?.requestRefresh(queueIfRefreshing: true)
                } else if needsFallback {
                    self?.requestRefresh(afterHubFailure: failure)
                    needsFallback = false
                }
                do { try await sleep(retryDelays[retry]) } catch { return }
                retry = min(retry + 1, retryDelays.count - 1)
            }
        }
    }
    private func cancelHubStream() {
        hubStreamGeneration &+= 1
        hubStream?.cancel()
        (hubStream, hubStreamLive) = (nil, false)
        if snapshotTransport == .hubLive { snapshotTransport = .hub }
    }
    private func accept(_ next: ClusterSnapshot, for source: ClusterSource) {
        var next = next
        if let previous = schedulerSnapshot.telemetry { next.telemetry?.mergeDeep(from: previous) }
        let schedulerChanged = schedulerSnapshot != next
        if schedulerChanged { schedulerSnapshot = next }
        if source.usesLocalSnapshot {
            assign(\.gpuTelemetry, next.telemetry ?? .empty)
            assign(\.snapshot, next)
        } else { updateDisplayedTelemetry(schedulerChanged: schedulerChanged) }
        assign(\.hasLoaded, true)
        assign(\.lastSuccessfulAt, next.generatedAt)
    }
    private func updateDisplayedTelemetry(schedulerChanged: Bool = false) {
        var selected: GPUTelemetrySnapshot
        if isStatusPageFallback { selected = .empty }
        else if (activeSource?.usesSSH == true || activeSource?.hubSocketPath != nil),
                  let remote = schedulerSnapshot.telemetry,
                  let sampledAt = remote.sampledAt, !remote.nodes.isEmpty, remote.readError == nil {
            let now = telemetryNow(), local = localGPUTelemetry
            let localAt = local.nodes.isEmpty || local.freshness(at: now) == .unavailable ? nil : local.sampledAt
            selected = remote.freshness(at: now) != .unavailable && (localAt.map { sampledAt > $0 } ?? true)
                ? remote : local
        } else { selected = localGPUTelemetry }
        selected.mergeDeep(from: gpuTelemetry)
        let telemetryChanged = gpuTelemetry != selected
        guard schedulerChanged || telemetryChanged else { return }
        if telemetryChanged { gpuTelemetry = selected }
        let enriched = selected.nodes.isEmpty
            ? schedulerSnapshot : StatusFeedMapper.enrichingVRAM(schedulerSnapshot, with: selected)
        if snapshot != enriched { snapshot = enriched }
    }
    private func cancelScheduledRefresh() {
        scheduledRefresh?.cancel()
        scheduledRefresh = nil
    }
    private func scheduleNextRefresh() {
        cancelScheduledRefresh()
        guard !isSleeping, refreshTask == nil, wakeRefresh == nil, let configuration,
              configuration.source == activeSource, configuration.schedulesRefresh else { return }
        // Revalidate quiet streams with a non-forcing local read, not SSH.
        let minimum = RefreshLoopPolicy.minimumInterval(forSource: configuration.source)
        let delay = hubStreamLive
            ? Double(min(60, RefreshLoopPolicy.effectiveInterval(configuration.interval, minimum: minimum)))
            : RefreshLoopPolicy.automaticDelay(
                interval: configuration.interval, consecutiveFailures: consecutiveSnapshotFailures,
                minimum: configuration.sshFallback == nil ? minimum : RefreshLoopPolicy.minimumInterval
            )
        scheduledRefresh = Task { [weak self, sleep] in
            do { try await sleep(.seconds(delay)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.scheduledRefresh = nil
            self.requestRefresh()
        }
    }
    private func readSeparateTelemetry(for source: ClusterSource) async {
        guard !source.usesLocalSnapshot, source == activeSource, !Task.isCancelled else { return }
        await refreshGPUTelemetry(host: source.sshHost ?? configuration?.sshFallback?.sshHost ?? preferences.gpuTelemetryHost)
    }
    func refreshGPUTelemetry(host: String) async {
        guard activeSource?.usesLocalSnapshot != true, !Task.isCancelled else { return }
        let host = ClusterIdentity.trimmed(host), pathPreference = preferences.gpuTelemetryPath
        let hostPreference = preferences.gpuTelemetryHost, source = GPUTelemetryReader.resolvedPath(pathPreference)
        let boundHost = ClusterIdentity.trimmed(hostPreference)
        let attribution = GPUTelemetryAttribution(sourcePath: source, host: host, boundHost: boundHost)
        if gpuTelemetryAttribution != attribution {
            // Source, active host, or binding changed: the previous reading describes a different
            // feed, so drop it instead of relabelling it.
            gpuTelemetryAttribution = attribution
            localGPUTelemetry = .empty
            updateDisplayedTelemetry()
        }
        // Every invocation supersedes the one before it, so a slow read — from an old source, an
        // old binding, or simply an earlier overlapping refresh — can never land last.
        gpuTelemetryGeneration &+= 1
        let generation = gpuTelemetryGeneration
        func isCurrentRead() -> Bool {
            generation == gpuTelemetryGeneration && !Task.isCancelled
                && pathPreference == preferences.gpuTelemetryPath && hostPreference == preferences.gpuTelemetryHost
        }
        guard !source.isEmpty, !boundHost.isEmpty, boundHost.caseInsensitiveCompare(host) == .orderedSame else { return }
        let reading: GPUTelemetrySnapshot
        do { reading = try await readGPUTelemetry(source) }
        catch is CancellationError { return }
        catch {
            var failed = localGPUTelemetry.markingReadError(error.localizedDescription)
            failed.sourcePath = source
            reading = failed
        }
        guard isCurrentRead() else { return }
        localGPUTelemetry = reading
        updateDisplayedTelemetry()
    }
    private func cancelWakeRefresh() {
        guard let wakeRefresh else { return }
        wakeRefresh.cancel()
        (self.wakeRefresh, reconnectAfterWakeFetch, isSettlingWake) = (nil, false, false)
        assign(\.isRefreshing, refreshTask?.isCancelled == false && !isSleeping)
    }
    func systemWillSleep() {
        isSleeping = true
        cancelRefreshRoute(includingScheduled: true)
        assign(\.isRefreshing, false)
    }
    @discardableResult func systemDidWake() -> Task<Void, Never>? {
        isSleeping = false
        guard configuration?.enabled == true, activeSource?.isConfigured == true else { return nil }
        if let wakeRefresh { return wakeRefresh }
        cancelRefreshRoute(includingScheduled: true)
        isSettlingWake = true
        assign(\.isRefreshing, true)
        let task = Task { [weak self, sleep] in
            do { try await sleep(.seconds(4)) } catch {
                if !Task.isCancelled { self?.cancelWakeRefresh() }
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.isSettlingWake = false
            if let refresh = self.requestRefresh() { await refresh.value }
            else if self.isRefreshing { self.isRefreshing = false }
            guard !Task.isCancelled else { return }
            self.wakeRefresh = nil
            if self.reconnectAfterWakeFetch {
                self.reconnectAfterWakeFetch = false
                self.assign(\.consecutiveSnapshotFailures, 0)
                await self.requestRefresh()?.value
            } else {
                self.assign(\.isRefreshing, self.refreshTask != nil)
                self.scheduleNextRefresh()
            }
        }
        wakeRefresh = task
        return task
    }
    @discardableResult func networkPathChanged(isSatisfied: Bool) -> Task<Void, Never>? {
        let recovered = isSatisfied && !networkWasSatisfied
        networkWasSatisfied = isSatisfied
        guard recovered, !isSleeping, !isSettlingWake,
              let configuration, configuration.enabled, configuration.source == activeSource,
              !configuration.source.usesLocalSnapshot else { return nil }
        if let wakeRefresh {
            // Hub attempts already reconnect on the new wake epoch; a local socket does not
            // need a second fetch when the network path changes during the wake fetch.
            if configuration.hubSource == nil, refreshTask?.isCancelled != true { reconnectAfterWakeFetch = true }
            return wakeRefresh
        }
        let reconnectPath = hubStream == nil ? nil : configuration.hubSource?.hubSocketPath
        cancelHubStream()
        if refreshTask?.isCancelled == false, let reconnectPath { startHubStream(path: reconnectPath, needsFallbackOnDisconnect: false) }
        assign(\.consecutiveSnapshotFailures, 0)
        return requestRefresh()
    }
    func startMenuBarClock(wait: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(15)) }) {
        guard menuBarClock == nil else { return }
        menuBarClock = Task { [weak self] in
            while !Task.isCancelled {
                do { try await wait() } catch { return }
                guard !Task.isCancelled, let self else { return }
                self.updateMenuBarStatus()
            }
        }
    }
    func updateMenuBarStatus(at now: Date = .now) {
        assign(\.menuBarStatus, MenuBarStatusPresentation(store: self, now: now))
    }
    func shutdown() {
        menuBarClock?.cancel()
        menuBarClock = nil
        assign(\.configuration, nil)
        gpuTelemetryGeneration &+= 1
        cancelRefreshRoute(includingScheduled: true)
        cacheLoadTask?.cancel()
        cacheLoadTask = nil
        assign(\.isRefreshing, false)
        let deadline: DispatchTime = .now() + .milliseconds(400), teardown = DispatchGroup()
        let client = privateSSH, hosts = privateSSHHosts
        privateSSHHosts.removeAll()
        if !hosts.isEmpty {
            DispatchQueue.global(qos: .userInitiated).async(group: teardown) {
                for host in hosts { client.shutdown(host: host) }
            }
        }
        cacheWriter.wait(until: deadline)
        _ = teardown.wait(timeout: deadline)
    }
    func refreshState(at now: Date) -> SnapshotRefreshState {
        let hasNodes = !snapshot.nodes.isEmpty || !snapshot.cpuNodes.isEmpty
        let hasSnapshot = lastSuccessfulAt != nil || (hasLoaded && (errorMessage == nil || hasNodes))
        guard hasSnapshot else { return isRefreshing ? .refreshing : .unavailable }
        if isCachedSnapshot || errorMessage != nil || snapshot.hasMissingHubSchedulerData
            || !Self.isCurrent(
                snapshot, at: now,
                maximumAge: RefreshLoopPolicy.staleAfter(interval: configuration?.interval, source: activeSource)
            ) { return .stale }
        return isRefreshing ? .refreshing : .fresh
    }
}
final class SnapshotCacheWriter: @unchecked Sendable {
    private let lock = NSLock(), group = DispatchGroup()
    private var pending: (@Sendable () -> Void)?
    private var isDraining = false
    func enqueue(_ write: @escaping @Sendable () -> Void) {
        let start = lock.withLock {
            pending = write
            guard !isDraining else { return false }
            isDraining = true
            group.enter()
            return true
        }
        if start { DispatchQueue.global(qos: .utility).async { self.drain() } }
    }
    private func drain() {
        while let write = lock.withLock({ () -> (@Sendable () -> Void)? in
            guard let pending else {
                isDraining = false
                group.leave()
                return nil
            }
            self.pending = nil
            return pending
        }) { write() }
    }
    func flush() async {
        guard lock.withLock({ isDraining }) else { return }
        await withCheckedContinuation { continuation in
            group.notify(queue: .global(qos: .utility)) { continuation.resume() }
        }
    }
    func wait(until deadline: DispatchTime) { _ = group.wait(timeout: deadline) }
}
private enum SnapshotTransport: String {
    case hub = "Hub", hubLive = "Hub Live", ssh = "SSH", localFile = "Local File", cached = "Cached"
    case page = "Status Page", pageFallback = "Status page fallback (jobs unavailable)"
    var isHub: Bool { self == .hub || self == .hubLive }
    var badge: String { self == .pageFallback ? Self.page.rawValue : rawValue }
}
private enum HubSnapshotError: String, LocalizedError {
    case stale = "The local hub returned an outdated snapshot."
    case incomplete = "The local hub snapshot is missing scheduler data."
    case disconnected = "The local hub's event stream disconnected."
    case watchGap = "The local hub's lifecycle event sequence has a gap."
    var errorDescription: String? { rawValue }
}
private struct GPUTelemetryAttribution: Equatable { let sourcePath, host, boundHost: String }
enum RefreshLoopPolicy {
    static let minimumInterval = 60, maximumInterval = 600
    static let maximumBackoff: TimeInterval = 15 * 60
    static func minimumInterval(forSource source: ClusterSource) -> Int { source.usesSSH ? minimumInterval : 30 }
    static func effectiveInterval(_ storedInterval: Int, minimum: Int = minimumInterval) -> Int { max(minimum, storedInterval) }
    static func staleAfter(interval: Int?, source: ClusterSource?) -> TimeInterval {
        let minimum = source.map(minimumInterval(forSource:)) ?? minimumInterval
        return TimeInterval(effectiveInterval(interval ?? minimumInterval, minimum: minimum)) * 2
    }
    static func isCurrent(_ observedAt: Date, at now: Date, maximumAge: TimeInterval) -> Bool {
        let age = now.timeIntervalSince(observedAt)
        return age >= -5 && age <= maximumAge
    }
    static func automaticDelay(interval storedInterval: Int, consecutiveFailures: Int, minimum: Int = minimumInterval) -> TimeInterval {
        var delay = TimeInterval(effectiveInterval(storedInterval, minimum: minimum))
        for _ in 0..<max(0, consecutiveFailures) {
            guard delay < maximumBackoff else { return maximumBackoff }
            delay = min(delay * 2, maximumBackoff)
        }
        return delay
    }
}
struct RefreshConfiguration: Hashable {
    let source: ClusterSource, enabled: Bool, interval: Int, fallbackToStatusPage: Bool
    let hubSocketPath: String, preferHubSocket: Bool, sshHost: String, privateSSHMux: Bool
    var hubSource: ClusterSource? {
        if source.hubSocketPath != nil { return source }
        return source.usesSSH && preferHubSocket ? .hubSocket(path: hubSocketPath) : nil
    }
    var sshFallback: ClusterSource? {
        guard source.hubSocketPath != nil, !sshHost.isEmpty else { return nil }
        return .ssh(host: sshHost, privateMux: privateSSHMux)
    }
    var allowsStatusPageFallback: Bool { fallbackToStatusPage && (source.usesSSH || source.hubSocketPath != nil) }
    var schedulesRefresh: Bool { source.isConfigured && enabled }
    init(
        source: ClusterSource, enabled: Bool, interval: Int, fallbackToStatusPage: Bool = false,
        hubSocketPath: String = ClusterSourceDefaults.hubSocketPath, preferHubSocket: Bool = true,
        sshHost: String = "", privateSSHMux: Bool = false
    ) {
        (self.source, self.enabled, self.interval) = (source, enabled, interval)
        (self.fallbackToStatusPage, self.preferHubSocket) = (fallbackToStatusPage, preferHubSocket)
        (self.hubSocketPath, self.sshHost) = (ClusterIdentity.trimmed(hubSocketPath), ClusterIdentity.trimmed(sshHost))
        self.privateSSHMux = privateSSHMux
    }
}
@MainActor @Observable
final class AppPreferences {
    static let shared = AppPreferences()
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored var onRefreshConfigurationChanged: ((RefreshConfiguration) -> Void)?
    var sshHost: String { didSet { save(sshHost, oldValue, "sshHost", refresh: true) } }
    var statusPageURL: String { didSet { save(statusPageURL, oldValue, "statusPageURL", refresh: true) } }
    var dataSourceKind: ClusterSourceKind { didSet { save(dataSourceKind.rawValue, oldValue.rawValue, "dataSourceKind", refresh: true) } }
    var localSnapshotPath: String { didSet { save(localSnapshotPath, oldValue, "localSnapshotPath", refresh: true) } }
    var hubSocketPath: String { didSet { save(hubSocketPath, oldValue, "hubSocketPath", refresh: true) } }
    var preferHubSocket: Bool { didSet { save(preferHubSocket, oldValue, "preferHubSocket", refresh: true) } }
    var privateSSHMux: Bool { didSet { save(privateSSHMux, oldValue, "privateSSHMux", refresh: true) } }
    var fallbackToStatusPage: Bool { didSet { save(fallbackToStatusPage, oldValue, "fallbackToStatusPage", refresh: true) } }
    var autoRefresh: Bool { didSet { save(autoRefresh, oldValue, "autoRefresh", refresh: true) } }
    var refreshInterval: Int { didSet { save(refreshInterval, oldValue, "refreshInterval", refresh: true) } }
    var clusterUsername: String { didSet { save(clusterUsername, oldValue, ClusterIdentity.preferenceKey) } }
    var appTheme: AppTheme { didSet { save(appTheme.rawValue, oldValue.rawValue, "appTheme") } }
    var mode: PanelViewMode { didSet { save(mode.rawValue, oldValue.rawValue, "panelViewMode") } }
    var queueScope: NodeComputeKind { didSet { save(queueScope.rawValue, oldValue.rawValue, "queueLaneScope") } }
    var dioramaShowsRoute: Bool { didSet { save(dioramaShowsRoute, oldValue, "dioramaShowsRoute") } }
    var citySoundEnabled: Bool { didSet { save(citySoundEnabled, oldValue, "citySoundEnabled") } }
    private var savedCitySoundVolume: Double { didSet { save(savedCitySoundVolume, oldValue, "citySoundVolume") } }
    var citySoundVolume: Double {
        get { savedCitySoundVolume }
        set { savedCitySoundVolume = Self.soundVolume(newValue) }
    }
    private static func soundVolume(_ x: Double) -> Double { x.isFinite ? min(1, max(0, x)) : 0.70 }
    var gpuTelemetryPath: String { didSet { save(gpuTelemetryPath, oldValue, GPUTelemetrySettings.pathKey) } }
    var gpuTelemetryHost: String { didSet { save(gpuTelemetryHost, oldValue, GPUTelemetrySettings.hostKey) } }
    var routerMinVRAMGB: Int { didSet { save(routerMinVRAMGB, oldValue, "routerMinVRAMGB") } }
    var routerDurationMinutes: Int { didSet { save(routerDurationMinutes, oldValue, "routerDurationMinutes") } }
    var routerRole: RouterQuery.Role { didSet { save(routerRole.rawValue, oldValue.rawValue, "routerRole") } }
    var routerGPUs: Int { didSet { save(routerGPUs, oldValue, "routerGPUs") } }
    var routerHostMemoryGB: Int { didSet { save(routerHostMemoryGB, oldValue, "routerHostMemoryGB") } }
    var routerCheckpointable: Bool { didSet { save(routerCheckpointable, oldValue, "routerCheckpointable") } }
    var routerShowsLedger: Bool { didSet { save(routerShowsLedger, oldValue, "routerShowsLedger") } }
    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        func value<T>(_ key: String, _ fallback: T) -> T { defaults?.object(forKey: key) as? T ?? fallback }
        func choice<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
            guard let raw = defaults?.string(forKey: key) else { return fallback }; return T(rawValue: raw) ?? fallback
        }
        sshHost = value("sshHost", "")
        statusPageURL = value("statusPageURL", ClusterSourceDefaults.statusPageURL)
        dataSourceKind = choice("dataSourceKind", .statusPage)
        localSnapshotPath = value("localSnapshotPath", ClusterSourceDefaults.localSnapshotPath)
        hubSocketPath = value("hubSocketPath", ClusterSourceDefaults.hubSocketPath)
        preferHubSocket = value("preferHubSocket", true)
        privateSSHMux = value("privateSSHMux", false)
        fallbackToStatusPage = value("fallbackToStatusPage", false)
        autoRefresh = value("autoRefresh", true)
        refreshInterval = value("refreshInterval", 60)
        clusterUsername = value(ClusterIdentity.preferenceKey, "")
        appTheme = choice("appTheme", .graphite)
        mode = choice("panelViewMode", .diorama)
        queueScope = choice("queueLaneScope", .gpu)
        dioramaShowsRoute = value("dioramaShowsRoute", true)
        citySoundEnabled = value("citySoundEnabled", true)
        savedCitySoundVolume = Self.soundVolume(value("citySoundVolume", 0.70))
        gpuTelemetryPath = value(GPUTelemetrySettings.pathKey, "")
        gpuTelemetryHost = value(GPUTelemetrySettings.hostKey, GPUTelemetrySettings.defaultHost)
        routerMinVRAMGB = value("routerMinVRAMGB", 40)
        routerDurationMinutes = value("routerDurationMinutes", 30)
        routerRole = choice("routerRole", .train)
        routerGPUs = value("routerGPUs", 1)
        routerHostMemoryGB = value("routerHostMemoryGB", 0)
        routerCheckpointable = value("routerCheckpointable", false)
        routerShowsLedger = value("routerShowsLedger", false)
    }
    var source: ClusterSource {
        ClusterSourceResolution.source(kind: dataSourceKind.rawValue, url: statusPageURL, host: sshHost,
                                       localPath: localSnapshotPath, privateMux: privateSSHMux, hubPath: hubSocketPath)
    }
    var refreshConfiguration: RefreshConfiguration {
        RefreshConfiguration(
            source: source, enabled: autoRefresh, interval: refreshInterval,
            fallbackToStatusPage: fallbackToStatusPage, hubSocketPath: hubSocketPath,
            preferHubSocket: preferHubSocket, sshHost: sshHost, privateSSHMux: privateSSHMux
        )
    }
    var routerQuery: RouterQuery {
        RouterQuery(
            minVRAMGB: routerMinVRAMGB, durationMinutes: routerDurationMinutes,
            role: routerRole, gpus: routerGPUs, hostMemoryGB: routerHostMemoryGB, checkpointable: routerCheckpointable
        )
    }
    private func save<T: Equatable>(_ value: T, _ previous: T, _ key: String, refresh: Bool = false) {
        guard value != previous else { return }
        defaults?.set(value, forKey: key)
        if refresh { onRefreshConfigurationChanged?(refreshConfiguration) }
    }
}
enum LaunchAtLogin {
    static func isOn(_ status: SMAppService.Status) -> Bool { status == .enabled || status == .requiresApproval }
    static var current: Bool { isOn(SMAppService.mainApp.status) }
}
struct AppSettingsView: View {
    private let store: ClusterStore
    @Bindable private var preferences: AppPreferences
    @State private var launchAtLogin = LaunchAtLogin.current
    @State private var loginError: String?
    @State private var reloadRevision = 0
    private struct TelemetryReload: Equatable {
        let source: ClusterSource, path, host, boundHost: String, revision: Int
    }
    init(store: ClusterStore = .shared) {
        self.store = store
        preferences = store.preferences
    }
    private var configuration: RefreshConfiguration { preferences.refreshConfiguration }
    private var source: ClusterSource { configuration.source }
    private var usesHub: Bool { configuration.hubSource != nil }
    private var isLocal: Bool { source.usesLocalSnapshot }
    private var connectionHost: String? { source.sshHost ?? configuration.sshFallback?.sshHost }
    private var reload: TelemetryReload? {
        guard !isLocal else { return nil }
        return .init(source: source, path: preferences.gpuTelemetryPath,
                     host: connectionHost ?? preferences.gpuTelemetryHost,
                     boundHost: preferences.gpuTelemetryHost, revision: reloadRevision)
    }
    var body: some View {
        let reload = reload
        TabView {
            Form { connection; refresh; startup; advanced }
                .formStyle(.grouped).tabItem { Label("Connection", systemImage: "network") }
            Form { appearance }.formStyle(.grouped).tabItem { Label("Appearance", systemImage: "paintpalette") }
            Form { telemetry }.formStyle(.grouped).tabItem { Label("Telemetry", systemImage: "waveform.path.ecg") }
        }
        .task(id: reload) {
            guard let reload else { return }
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            await store.refreshGPUTelemetry(host: reload.host)
        }
        .scenePadding().frame(width: 470, height: 392)
    }
    private var connection: some View {
        Section("Data source") {
            Picker("Source", selection: $preferences.dataSourceKind) {
                ForEach(ClusterSourceKind.allCases, id: \.rawValue) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            if source.usesSSH { Toggle("Prefer local hub", isOn: $preferences.preferHubSocket) }
            if usesHub {
                field("Hub socket path", $preferences.hubSocketPath, ClusterSourceDefaults.hubSocketPath)
                    .help("Clear the field to use the default socket path.")
            }
            if source.usesSSH || usesHub {
                field(source.usesSSH ? "SSH host" : "Fallback SSH host", $preferences.sshHost, "login-node.example.edu")
                Toggle("Use an app-private SSH connection", isOn: $preferences.privateSSHMux)
                    .help("Otherwise, the app reuses the shared SSH connection.")
                Toggle("Fall back to Colby’s public status page", isOn: $preferences.fallbackToStatusPage)
                    .help("Public status has GPU counts but no jobs or queue.")
                note(connectionDescription)
            } else if isLocal {
                field("Snapshot file", $preferences.localSnapshotPath, ClusterSourceDefaults.localSnapshotPath)
                note("Reads an existing harness snapshot without SSH or HTTP. Clear the field to use the default path.")
            } else {
                field("Status page URL", $preferences.statusPageURL, ClusterSourceDefaults.statusPageURL)
                note("Recommended. Colby HPC's public GPU page or a colby-gpu-status/1 JSON feed. No SSH login needed.")
            }
            pathRow("Active", activeSourceDescription, color: source.isConfigured ? .secondary : .orange)
        }
    }
    private var activeSourceDescription: String {
        if source == store.activeSource, let badge = store.activeTransportBadge { return badge }
        guard source.isConfigured else { return "Not configured" }
        if source.usesSSH { return "SSH · \(source.displayName)" }
        if let path = source.localSnapshotPath { return path }
        if let path = source.hubSocketPath { return "Local hub · \(path)" }
        return "Status page · \(source.displayName)"
    }
    private var connectionDescription: String {
        if !source.usesSSH {
            return "Streams from the local hub. Leave the fallback SSH host blank to skip SSH if the hub is unavailable."
        }
        let path = usesHub ? "Streams from the local hub when available; otherwise uses SSH."
            : "Reads GPU and queue status and cached GPU readings."
        return "\(path) Ask the HPC admin before polling the login node."
    }
    private var refresh: some View {
        let minimum = RefreshLoopPolicy.minimumInterval(forSource: source)
        let interval = Binding(get: { RefreshLoopPolicy.effectiveInterval(preferences.refreshInterval, minimum: minimum) },
                               set: { preferences.refreshInterval = $0 })
        return Section("Refresh") {
            Toggle("Refresh automatically", isOn: $preferences.autoRefresh)
            Stepper("Every \(interval.wrappedValue) seconds", value: interval,
                    in: minimum...RefreshLoopPolicy.maximumInterval, step: 30).disabled(!preferences.autoRefresh)
            note("With automatic refresh on, the hub streams updates while connected. SSH polls at least 60 seconds apart; pages and files at least 30 seconds apart. Failures back off up to 15 minutes.")
        }
    }
    private var startup: some View {
        Section("Startup") {
            Toggle("Start at login", isOn: Binding(get: { launchAtLogin }, set: setLaunchAtLogin))
            if let loginError { note(loginError, color: .red) }
        }
    }
    private func setLaunchAtLogin(_ enabled: Bool) {
        defer { launchAtLogin = LaunchAtLogin.current }
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch { loginError = error.localizedDescription }
    }
    private var advanced: some View {
        Section("Advanced") {
            field("Cluster username", $preferences.clusterUsername, NSUserName())
            note("Highlights your jobs. Leave blank to detect your SSH username automatically.")
        }
    }
    @ViewBuilder private var appearance: some View {
        Section("Display") {
            Picker("Theme", selection: $preferences.appTheme) { ForEach(AppTheme.allCases) { Text($0.title).tag($0) } }
            .pickerStyle(.menu)
        }
        Section("City sound") {
            Toggle("Play city sound", isOn: $preferences.citySoundEnabled)
            HStack {
                Slider(value: $preferences.citySoundVolume, in: 0...1, step: 0.01) { Text("Volume") }
                Text(CitySoundscape.volumeLabel(preferences.citySoundVolume))
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            .disabled(!preferences.citySoundEnabled)
            note("Quieter when zoomed out. Louder at street level.")
        }
    }
    @ViewBuilder private var telemetry: some View {
        Section("Measured GPU telemetry") {
            if isLocal {
                note("Telemetry is shown only when the harness includes a measurement in the local snapshot.")
            } else {
                field("Telemetry file", $preferences.gpuTelemetryPath, "~/path/to/gpu-telemetry.json")
                note(usesHub || source.usesSSH
                     ? "A local JSON file can supply a newer reading than the cached remote sample."
                     : "Optional local JSON file for measured GPU telemetry.")
                field("Feed's cluster", $preferences.gpuTelemetryHost)
                note("Readings only appear when the connection's host matches this one. For a status page, set it to the host the feed describes.")
            }
            note("The app never starts collection.")
        }
        Section("Current source") { TimelineView(.periodic(from: .now, by: 5)) { time in telemetryStatus(at: time.date) } }
    }
    private func telemetryStatus(at now: Date) -> some View {
        let reading = store.gpuTelemetry, freshness = reading.freshness(at: now)
        let file = GPUTelemetryReader.resolvedPath(preferences.gpuTelemetryPath)
        let feed = ClusterIdentity.trimmed(preferences.gpuTelemetryHost)
        let mismatch = !isLocal && !file.isEmpty && (feed.isEmpty || connectionHost.map {
            $0.caseInsensitiveCompare(feed) != .orderedSame
        } == true)
        let count = reading.nodes.count
        let cpuOnly = store.activeSource == source && store.snapshot.nodes.isEmpty && !store.snapshot.cpuNodes.isEmpty
        return VStack(alignment: .leading, spacing: 5) {
            pathRow("File", reading.sourcePath ?? source.localSnapshotPath ?? file)
            note(GPUTelemetrySummaryView.sampleStatusText(freshness: freshness, sampledAt: reading.sampledAt, now: now),
                 color: GPUTelemetrySummaryView.tint(freshness, palette: preferences.appTheme.palette,
                                                     hasReadError: reading.readError != nil)).monospacedDigit()
            note(count > 0 ? counted(count, "node") + " measured" : cpuOnly
                 ? "This snapshot contains only CPU nodes. GPU telemetry does not apply." : "No GPU measurements in this reading")
            if let error = reading.readError { note("Last read failed: \(error)", color: .red).lineLimit(3).textSelection(.enabled) }
            if mismatch { note("Local file is ignored: its cluster must match the connection’s host.", color: .orange) }
            Button("Read source again") {
                if isLocal { Task { await store.refresh(source: source) } } else { reloadRevision &+= 1 }
            }
            .buttonStyle(.borderless).font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private func field(_ title: String, _ value: Binding<String>, _ placeholder: String = "") -> some View {
        TextField(title, text: value, prompt: Text(placeholder)).textFieldStyle(.roundedBorder)
    }
    private func note(_ text: String, color: Color = .secondary) -> some View { Text(text).font(.caption).foregroundStyle(color) }
    private func pathRow(_ title: String, _ text: String, color: Color = .secondary) -> some View {
        LabeledContent(title) { note(text, color: color).lineLimit(2).truncationMode(.middle).textSelection(.enabled) }
    }
}
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var previewWindow: NSWindow?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var networkMonitor: NWPathMonitor?
    func applicationWillTerminate(_ notification: Notification) {
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach { center.removeObserver($0) }
        ClusterStore.shared.preferences.onRefreshConfigurationChanged = nil
        networkMonitor?.cancel()
        ClusterStore.shared.shutdown()
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        if let status = CityRenderHarness.runIfRequested() ?? CityRenderBenchmark.runIfRequested() { exit(status) }
        observeWorkspace(NSWorkspace.willSleepNotification) { ClusterStore.shared.systemWillSleep() }
        observeWorkspace(NSWorkspace.didWakeNotification) { _ = ClusterStore.shared.systemDidWake() }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            let satisfied = path.status == .satisfied
            MainActor.assumeIsolated { _ = ClusterStore.shared.networkPathChanged(isSatisfied: satisfied) }
        }
        monitor.start(queue: .main)
        networkMonitor = monitor
        let store = ClusterStore.shared
        store.preferences.onRefreshConfigurationChanged = { [weak store] configuration in
            store?.configureRefresh(configuration)
        }
        store.configureRefresh(store.preferences.refreshConfiguration)
        store.startMenuBarClock()
        guard CityRenderBenchmark.liveDirectory != nil || ProcessInfo.processInfo.arguments.contains("--preview") else { return }
        let controller = NSHostingController(rootView: MenuBarPanel(store: .shared).frame(width: 460, height: 600))
        let window = NSWindow(contentViewController: controller)
        window.title = "Colby GPU Cluster Preview"
        window.styleMask = [.titled, .closable]
        window.setContentSize(NSSize(width: 460, height: 600))
        window.center()
        window.makeKeyAndOrderFront(nil)
        previewWindow = window
        NSApp.activate(ignoringOtherApps: true)
    }
    private func observeWorkspace(_ name: Notification.Name, action: @escaping @MainActor @Sendable () -> Void) {
        workspaceObservers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { action() }
        })
    }
}
@main
struct ColbyGPUClusterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store = ClusterStore.shared
    var body: some Scene {
        MenuBarExtra { MenuBarPanel(store: store) } label: { MenuBarStatusLabel(store: store) }
            .menuBarExtraStyle(.window)
        Settings { AppSettingsView() }
    }
}
