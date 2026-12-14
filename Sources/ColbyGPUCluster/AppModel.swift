import Foundation
import Observation
import ServiceManagement
import SwiftUI
import AppKit
import Darwin
import Network

@MainActor
@Observable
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
    var statusPageFallbackMessage: String? {
        isStatusPageFallback ? "Status page fallback (jobs unavailable)" : nil
    }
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
    @ObservationIgnored private var privateSSHHosts: Set<String> = []
    private let telemetryNow: @Sendable () -> Date
    private let readGPUTelemetry: @Sendable (String) async throws -> GPUTelemetrySnapshot
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var refreshGeneration = 0
    @ObservationIgnored private var refreshQueued = false
    @ObservationIgnored private var queuedHubFailure: Error?
    @ObservationIgnored private var isPollingFallback = false
    @ObservationIgnored private var scheduledRefresh: Task<Void, Never>?
    @ObservationIgnored private var wakeRefresh: Task<Void, Never>?
    @ObservationIgnored private var hubStream: Task<Void, Never>?
    @ObservationIgnored private var hubStreamGeneration = 0
    @ObservationIgnored private var hubStreamLive = false
    @ObservationIgnored private var hubWatchCursor: HubWatchCursor?
    @ObservationIgnored private var isSleeping = false
    @ObservationIgnored private var reconnectAfterWakeFetch = false
    private var configuration: RefreshConfiguration?
    @ObservationIgnored private var menuBarClock: Task<Void, Never>?
    @ObservationIgnored private var networkPath = RefreshNetworkPath()
    /// Identity of the feed the current reading is attributed to: source plus bound host.
    @ObservationIgnored private var gpuTelemetryAttribution: GPUTelemetryAttribution?
    /// Bumped whenever the source or host changes so a slow in-flight read cannot land late.
    @ObservationIgnored private var gpuTelemetryGeneration = 0
    @ObservationIgnored private var cacheLoadTask: Task<Void, Never>?
    @ObservationIgnored private let cacheWriter: SnapshotCacheWriter
    @ObservationIgnored private var cacheEpoch = 0
    @ObservationIgnored private var cachedContent: CacheContent?

    private struct CacheContent: Equatable {
        let snapshot: ClusterSnapshot
        let source: String
        let fromHub: Bool

        init(_ snapshot: ClusterSnapshot, source: ClusterSource, fromHub: Bool) {
            // Timestamps alone don't change the cached scheduler content.
            var content = snapshot
            let epoch = Date(timeIntervalSinceReferenceDate: 0)
            content.generatedAt = epoch
            content.coverage = snapshot.coverage?.mapValues {
                SnapshotSectionCoverage(status: $0.status, observedAt: $0.observedAt.map { _ in epoch },
                                        partitions: $0.partitions)
            }
            self.snapshot = content
            self.source = source.identity
            self.fromHub = fromHub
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
        streamSnapshots: (@Sendable (String) -> AsyncThrowingStream<ClusterSnapshot, Error>)? = nil,
        streamEvents: (@Sendable (String, Int?) -> HubEventStream)? = nil,
        cacheWriter: SnapshotCacheWriter = SnapshotCacheWriter()
    ) {
        let sharedSSH = ClusterClient()
        let privateSSH = ClusterClient(muxMode: .private)
        self.privateSSH = privateSSH
        self.fetchSnapshot = fetchSnapshot ?? { source in
            switch source {
            case let .ssh(host, privateMux):
                return try await (privateMux ? privateSSH : sharedSSH).fetch(host: host)
            case let .statusPage(url):
                return try await HTTPStatusClient().fetch(urlString: url)
            case .localSnapshotFile:
                return try await LocalSnapshotReader.read(path: source.localSnapshotPath!)
            case .hubSocket:
                return try await HubSocketClient().fetch(socketPath: source.hubSocketPath!)
            }
        }
        self.cacheURL = cacheURL
        self.cacheWriter = cacheWriter
        self.sleep = sleep
        self.preferences = preferences
        self.telemetryNow = telemetryNow
        self.readGPUTelemetry = readGPUTelemetry
        if let streamEvents {
            streamHubEvents = streamEvents
        } else if let streamSnapshots {
            streamHubEvents = { path, _ in
                HubEventStream { inbox, signal in
                    let consumer = Task {
                        do {
                            for try await snapshot in streamSnapshots(path) {
                                try inbox.append(.snapshot(snapshot), signal: signal)
                            }
                            signal.finish()
                        } catch {
                            signal.finish(throwing: error)
                        }
                    }
                    return { consumer.cancel() }
                }
            }
        } else {
            streamHubEvents = { HubSocketClient().streamEvents(socketPath: $0, after: $1) }
        }
    }

    func refresh(host: String) async {
        await refresh(source: .ssh(host: host.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    func refresh(source: ClusterSource) async {
        guard !Task.isCancelled else { return }
        let sourceChanged = selectSource(source)
        if sourceChanged, refreshTask != nil {
            _ = requestRefresh()
            return
        }
        await requestRefresh()?.value
    }

    @discardableResult
    func configureRefresh(_ next: RefreshConfiguration) -> Task<Void, Never>? {
        guard configuration != next else { return nil }
        let previous = configuration
        configuration = next
        defer { updateMenuBarStatus() }
        if selectSource(next.source) { return requestRefresh() }
        if next.sshFallback?.sshHost != previous?.sshFallback?.sshHost {
            gpuTelemetryGeneration &+= 1
        }

        if next.hubSource != previous?.hubSource { resetHubWatchHistory() }
        let routeChanged = next.hubSource != previous?.hubSource
            || next.sshFallback != previous?.sshFallback
            || next.allowsStatusPageFallback != (previous?.allowsStatusPageFallback ?? false)
        let hubScheduleChanged = next.hubSource != nil
            && next.enabled && (previous?.enabled != true || previous?.interval != next.interval)
        if routeChanged || hubScheduleChanged {
            cancelWakeRefresh()
            cancelHubStream()
            invalidateRefresh()
            return requestRefresh()
        }
        if !next.enabled {
            cancelWakeRefresh()
            cancelHubStream()
        }
        scheduleNextRefresh()
        return nil
    }

    /// Mark outgoing observations invalid immediately, even if their fetch cannot be cancelled.
    @discardableResult
    private func selectSource(_ source: ClusterSource) -> Bool {
        guard source != activeSource else { return false }
        defer { updateMenuBarStatus() }
        cancelWakeRefresh()
        cancelHubStream()
        activeSource = source
        resetHubWatchHistory()
        cancelScheduledRefresh()
        invalidateRefresh()

        if snapshot != .empty { snapshot = .empty }
        schedulerSnapshot = .empty
        if snapshotTransport != nil { snapshotTransport = nil }
        if lastSuccessfulAt != nil { lastSuccessfulAt = nil }
        lastCompleteGeneration = nil
        gpuTelemetryGeneration &+= 1
        gpuTelemetryAttribution = nil
        localGPUTelemetry = .empty
        if gpuTelemetry != .empty { gpuTelemetry = .empty }
        if consecutiveSnapshotFailures != 0 { consecutiveSnapshotFailures = 0 }
        if isCachedSnapshot { isCachedSnapshot = false }
        cachedContent = nil
        cacheEpoch &+= 1
        cacheLoadTask?.cancel()
        cacheLoadTask = nil
        if source.isConfigured {
            if errorMessage != nil { errorMessage = nil }
            if lastErrorAt != nil { lastErrorAt = nil }
            if hasLoaded { hasLoaded = false }
            restoreCachedSnapshot(for: source)
        } else {
            let message = source.unconfiguredMessage
            if errorMessage != message { errorMessage = message }
            lastErrorAt = .now
            if !hasLoaded { hasLoaded = true }
        }
        return true
    }

    /// Disk restore runs off the main actor. Callers that need the cached
    /// snapshot before the first live fetch await `settleCacheRestore()`.
    private func restoreCachedSnapshot(for source: ClusterSource) {
        guard let cacheURL else { return }
        let epoch = cacheEpoch
        cacheLoadTask = Task { [weak self] in
            let record = await Task.detached(priority: .userInitiated) {
                ClusterSnapshotCache.loadRecord(from: cacheURL, source: source)
            }.value
            guard let self, !Task.isCancelled, self.cacheEpoch == epoch, self.activeSource == source else { return }
            guard let record, self.lastSuccessfulAt == nil else { return }
            self.accept(record.snapshot, for: source)
            self.lastCompleteGeneration = record.snapshot.generatedAt
            self.isCachedSnapshot = true
            self.snapshotTransport = .cached
            self.cachedContent = CacheContent(record.snapshot, source: source, fromHub: record.fromHub)
            self.updateMenuBarStatus()
        }
    }

    func settleCacheRestore() async {
        await cacheLoadTask?.value
    }

    private func invalidateRefresh() {
        refreshGeneration &+= 1
        refreshQueued = false
        queuedHubFailure = nil
        refreshTask?.cancel()
    }

    @discardableResult
    private func requestRefresh(afterHubFailure: Error? = nil, queueIfRefreshing: Bool = false) -> Task<Void, Never>? {
        guard !isSleeping, !isSettlingWake, let source = activeSource, source.isConfigured else { return nil }
        cancelScheduledRefresh()
        if let refreshTask {
            if refreshTask.isCancelled || queueIfRefreshing { refreshQueued = true }
            if afterHubFailure != nil, refreshTask.isCancelled || !isPollingFallback {
                queuedHubFailure = afterHubFailure
            }
            return refreshTask
        }
        if !isRefreshing { isRefreshing = true }
        let generation = refreshGeneration
        let fetch = fetchSnapshot
        let task = Task { [weak self] in
            guard let self else { return }
            await self.fetchAndAccept(source: source, fetch: fetch, generation: generation, afterHubFailure: afterHubFailure)
            self.refreshTask = nil
            self.isPollingFallback = false
            if self.isRefreshing != self.isSettlingWake { self.isRefreshing = self.isSettlingWake }
            let hubFailure = self.hubStreamLive ? nil : self.queuedHubFailure
            self.queuedHubFailure = nil
            if self.refreshQueued || hubFailure != nil {
                self.refreshQueued = false
                await self.requestRefresh(afterHubFailure: hubFailure)?.value
            } else {
                self.scheduleNextRefresh()
            }
        }
        refreshTask = task
        return task
    }

    private func fetchAndAccept(
        source: ClusterSource,
        fetch: @Sendable (ClusterSource) async throws -> ClusterSnapshot,
        generation: Int,
        afterHubFailure: Error?
    ) async {
        // This independent, user-selected telemetry file must load even if the
        // network fetch fails. Local snapshots instead carry their own sample.
        async let separateTelemetry: Void = readSeparateTelemetry(for: source)
        await settleCacheRestore()
        do {
            try checkRefresh(generation)
            let (next, transport) = try await fetchObservation(
                source, fetch: fetch, generation: generation, afterHubFailure: afterHubFailure
            )
            try checkRefresh(generation)
            // A stream that recovered during a fallback poll has priority over its late result.
            if !hubStreamLive || transport.isHub {
                publish(next, for: source, transport: transport)
                if transport != .hubLive {
                    await cacheWriter.flush()
                    try checkRefresh(generation)
                }
            }
        } catch is CancellationError {
            return
        } catch {
            guard generation == refreshGeneration, !Task.isCancelled, !hubStreamLive else { return }
            let message = error.localizedDescription
            if errorMessage != message { errorMessage = message }
            lastErrorAt = .now
            if consecutiveSnapshotFailures < 64 { consecutiveSnapshotFailures += 1 }
            if !hasLoaded { hasLoaded = true }
        }
        updateMenuBarStatus()
        await separateTelemetry
    }

    private func fetchObservation(
        _ source: ClusterSource,
        fetch: @Sendable (ClusterSource) async throws -> ClusterSnapshot,
        generation: Int,
        afterHubFailure: Error?
    ) async throws -> (ClusterSnapshot, SnapshotTransport) {
        let settings = configuration?.source == source ? configuration : nil
        let hub = source.hubSocketPath == nil ? settings?.hubSource : source
        guard hub != nil || source.usesSSH else {
            return (try await fetch(source), source.localSnapshotPath == nil ? .page : .localFile)
        }

        var failure = afterHubFailure
        if let hub, let path = hub.hubSocketPath, failure == nil {
            let socketReady: Bool
            if hubStreamLive || source == hub {
                socketReady = true
            } else {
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
                    if let lastCompleteGeneration, next.generatedAt < lastCompleteGeneration {
                        throw HubSnapshotError.stale
                    }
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
            do {
                return (try await fetch(ssh), .ssh)
            } catch {
                try checkRefresh(generation, error: error)
                failure = error
            }
        }

        // Hub/SSH exhaustion retains the last good observation unless the user enabled
        // a counts-only public fallback. The public page never overwrites the cache.
        guard !hubStreamLive, settings?.allowsStatusPageFallback == true else {
            throw failure ?? CancellationError()
        }
        do {
            var page = try await fetch(.statusPage(url: ClusterSourceDefaults.statusPageURL))
            try checkRefresh(generation)
            guard !page.nodes.isEmpty || !page.cpuNodes.isEmpty else { throw StatusFeedError.invalidSnapshot }
            for index in page.nodes.indices { page.nodes[index].jobs = [] }
            for index in page.cpuNodes.indices { page.cpuNodes[index].jobs = [] }
            page.pending = []
            page.cpuPending = []
            page.queuePublished = false
            page.jobsScope = nil
            page.leases = nil
            page.staleLeases = nil
            page.telemetry = nil
            return (page, .pageFallback)
        } catch {
            try checkRefresh(generation, error: error)
            throw failure ?? error
        }
    }

    private func checkRefresh(_ generation: Int, error: Error? = nil) throws {
        if generation != refreshGeneration || Task.isCancelled || error is CancellationError {
            throw CancellationError()
        }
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

    @discardableResult
    private func publish(_ next: ClusterSnapshot, for source: ClusterSource, transport: SnapshotTransport) -> Bool {
        let fallback = transport == .pageFallback
        // Public fallback must not set the ordering floor for an authenticated recovery.
        if !fallback, let lastCompleteGeneration, next.generatedAt < lastCompleteGeneration { return false }
        if snapshotTransport != transport { snapshotTransport = transport }
        accept(next, for: source)
        if isCachedSnapshot { isCachedSnapshot = false }
        if errorMessage != nil { errorMessage = nil }
        if lastErrorAt != nil { lastErrorAt = nil }
        if consecutiveSnapshotFailures != 0 { consecutiveSnapshotFailures = 0 }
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
        cacheWriter.enqueue {
            ClusterSnapshotCache.save(snapshot, to: cacheURL, source: source, fromHub: fromHub)
        }
    }

    private func resetHubWatchHistory() {
        hubWatchCursor = nil
        if !hubEvents.isEmpty { hubEvents = [] }
    }

    private func advanceHubWatch(_ cursor: HubWatchCursor, replayingGap: Bool) throws -> Bool {
        guard cursor.eventID > 0 else { return true }
        if let previous = hubWatchCursor {
            if cursor.eventID <= previous.eventID {
                guard let epoch = cursor.epoch, let previousEpoch = previous.epoch, epoch != previousEpoch else {
                    return false
                }
                // The daemon can lose its ring on restart. Revalidate without
                // treating the new epoch's lower IDs as duplicates forever.
                requestRefresh(queueIfRefreshing: true)
            } else if cursor.eventID - previous.eventID > 1 {
                // First request replay from the last delivered event. If the
                // retained window still has a gap, the scheduler read is the
                // only remaining revalidation; never fabricate the lost edges.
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
        let generation = hubStreamGeneration
        let source = configuration.source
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
                        let next: ClusterSnapshot
                        switch event {
                        case let .watch(watch):
                            if let eventID = watch.eventID {
                                guard try self.advanceHubWatch(
                                    .init(eventID: eventID, epoch: watch.hubEpoch), replayingGap: replayingGap
                                ) else { continue }
                                replayingGap = false
                            } else if self.hubEvents.contains(watch) {
                                continue
                            }
                            if self.hubEvents.count == 512 { self.hubEvents.removeFirst() }
                            self.hubEvents.append(watch)
                            continue
                        case let .watchCursor(cursor):
                            if try self.advanceHubWatch(cursor, replayingGap: replayingGap) { replayingGap = false }
                            continue
                        case let .snapshot(snapshot):
                            next = snapshot
                        }
                        try self.validateHubSnapshot(next, for: source)
                        if self.publish(next, for: source, transport: .hubLive) {
                            firstLiveFrame = firstLiveFrame ?? .now
                            needsFallback = true
                            self.hubStreamLive = true
                            if self.isPollingFallback {
                                self.refreshTask?.cancel()
                                if self.isRefreshing { self.isRefreshing = false }
                            }
                            self.scheduleNextRefresh()
                            self.updateMenuBarStatus()
                        }
                    }
                    failure = HubSnapshotError.disconnected
                } catch {
                    failure = error
                }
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
        hubStream = nil
        hubStreamLive = false
        if snapshotTransport == .hubLive { snapshotTransport = .hub }
    }

    private func accept(_ next: ClusterSnapshot, for source: ClusterSource) {
        let schedulerChanged = schedulerSnapshot != next
        if schedulerChanged { schedulerSnapshot = next }
        if source.localSnapshotPath != nil {
            let telemetry = next.telemetry ?? .empty
            if gpuTelemetry != telemetry { gpuTelemetry = telemetry }
            if snapshot != next { snapshot = next }
        } else {
            updateDisplayedTelemetry(schedulerChanged: schedulerChanged)
        }
        if !hasLoaded { hasLoaded = true }
        if lastSuccessfulAt != next.generatedAt { lastSuccessfulAt = next.generatedAt }
    }

    private func updateDisplayedTelemetry(schedulerChanged: Bool = false) {
        let selected: GPUTelemetrySnapshot
        if isStatusPageFallback {
            selected = .empty
        } else if (activeSource?.usesSSH == true || activeSource?.hubSocketPath != nil),
                  let remote = schedulerSnapshot.telemetry,
                  let sampledAt = remote.sampledAt, !remote.nodes.isEmpty, remote.readError == nil {
            let now = telemetryNow()
            let local = localGPUTelemetry
            let localAt = local.nodes.isEmpty || local.freshness(at: now) == .unavailable ? nil : local.sampledAt
            selected = remote.freshness(at: now) != .unavailable && (localAt.map { sampledAt > $0 } ?? true)
                ? remote : local
        } else {
            selected = localGPUTelemetry
        }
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
              configuration.source == activeSource,
              RefreshLoopPolicy(configuration: configuration) == .refreshAndSchedule else { return }
        let delay: TimeInterval
        if hubStreamLive {
            // The hub pushes changes only. Revalidate quiet streams with a local,
            // non-forcing read; a new event postpones it without touching SSH.
            delay = Double(min(60, RefreshLoopPolicy.effectiveInterval(
                configuration.interval, minimum: RefreshLoopPolicy.minimumInterval(forSource: configuration.source)
            )))
        } else {
            delay = RefreshLoopPolicy.automaticDelay(
                interval: configuration.interval, consecutiveFailures: consecutiveSnapshotFailures,
                minimum: configuration.sshFallback == nil
                    ? RefreshLoopPolicy.minimumInterval(forSource: configuration.source) : RefreshLoopPolicy.minimumInterval
            )
        }
        scheduledRefresh = Task { [weak self, sleep] in
            do { try await sleep(.seconds(delay)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.scheduledRefresh = nil
            self.requestRefresh()
        }
    }

    private func readSeparateTelemetry(for source: ClusterSource) async {
        guard source.localSnapshotPath == nil, source == activeSource, !Task.isCancelled else { return }
        let host = source.sshHost ?? configuration?.sshFallback?.sshHost ?? preferences.gpuTelemetryHost
        await refreshGPUTelemetry(host: host)
    }

    /// Reloads the optional local file without contacting the cluster.
    func refreshGPUTelemetry(host: String) async {
        guard activeSource?.localSnapshotPath == nil, !Task.isCancelled else { return }
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let pathPreference = preferences.gpuTelemetryPath
        let hostPreference = preferences.gpuTelemetryHost
        let source = GPUTelemetryReader.resolvedPath(pathPreference)
        let boundHost = hostPreference.trimmingCharacters(in: .whitespacesAndNewlines)
        let attribution = GPUTelemetryAttribution(
            sourcePath: source,
            host: host,
            boundHost: boundHost
        )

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

        guard !source.isEmpty,
              !boundHost.isEmpty,
              boundHost.caseInsensitiveCompare(host) == .orderedSame
        else {
            return
        }

        do {
            let next = try await readGPUTelemetry(source)
            guard isCurrentRead() else { return }
            localGPUTelemetry = next
            updateDisplayedTelemetry()
        } catch is CancellationError {
        } catch {
            guard isCurrentRead() else { return }
            // Keep the last good reading visible, flagged as no longer updating.
            var failed = localGPUTelemetry.markingReadError(error.localizedDescription)
            failed.sourcePath = source
            localGPUTelemetry = failed
            updateDisplayedTelemetry()
        }
    }

    @ObservationIgnored private var isSettlingWake = false

    private func cancelWakeRefresh() {
        guard let wakeRefresh else { return }
        wakeRefresh.cancel()
        self.wakeRefresh = nil
        reconnectAfterWakeFetch = false
        isSettlingWake = false
        let stillRefreshing = refreshTask?.isCancelled == false && !isSleeping
        if isRefreshing != stillRefreshing { isRefreshing = stillRefreshing }
    }

    func systemWillSleep() {
        isSleeping = true
        cancelScheduledRefresh()
        cancelWakeRefresh()
        cancelHubStream()
        invalidateRefresh()
        if isRefreshing { isRefreshing = false }
    }

    @discardableResult
    func systemDidWake() -> Task<Void, Never>? {
        isSleeping = false
        guard configuration?.enabled == true, activeSource?.isConfigured == true else { return nil }
        if let wakeRefresh { return wakeRefresh }
        cancelScheduledRefresh()
        cancelHubStream()
        invalidateRefresh()
        isSettlingWake = true
        if !isRefreshing { isRefreshing = true }
        let task = Task { [weak self, sleep] in
            do { try await sleep(.seconds(4)) } catch {
                if !Task.isCancelled { self?.cancelWakeRefresh() }
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.isSettlingWake = false
            if let refresh = self.requestRefresh() {
                await refresh.value
            } else if self.isRefreshing {
                self.isRefreshing = false
            }
            guard !Task.isCancelled else { return }
            self.wakeRefresh = nil
            if self.reconnectAfterWakeFetch {
                self.reconnectAfterWakeFetch = false
                if self.consecutiveSnapshotFailures != 0 { self.consecutiveSnapshotFailures = 0 }
                await self.requestRefresh()?.value
            } else {
                let stillRefreshing = self.refreshTask != nil
                if self.isRefreshing != stillRefreshing { self.isRefreshing = stillRefreshing }
                self.scheduleNextRefresh()
            }
        }
        wakeRefresh = task
        return task
    }

    @discardableResult
    func networkPathChanged(isSatisfied: Bool) -> Task<Void, Never>? {
        guard networkPath.update(isSatisfied: isSatisfied), !isSleeping, !isSettlingWake,
              let configuration, configuration.enabled, configuration.source == activeSource,
              configuration.source.localSnapshotPath == nil else { return nil }
        if let wakeRefresh {
            // Hub attempts already reconnect on the new wake epoch; a local socket does not
            // need a second fetch when the network path changes during the wake fetch.
            if configuration.hubSource == nil, refreshTask?.isCancelled != true { reconnectAfterWakeFetch = true }
            return wakeRefresh
        }
        let reconnectPath = hubStream == nil ? nil : configuration.hubSource?.hubSocketPath
        cancelHubStream()
        if refreshTask?.isCancelled == false, let reconnectPath {
            startHubStream(path: reconnectPath, needsFallbackOnDisconnect: false)
        }
        if consecutiveSnapshotFailures != 0 { consecutiveSnapshotFailures = 0 }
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
        let next = MenuBarStatusPresentation(store: self, now: now)
        if next != menuBarStatus { menuBarStatus = next }
    }

    func shutdown() {
        menuBarClock?.cancel()
        menuBarClock = nil
        if configuration != nil { configuration = nil }
        gpuTelemetryGeneration &+= 1
        cancelScheduledRefresh()
        cancelWakeRefresh()
        cancelHubStream()
        invalidateRefresh()
        cacheLoadTask?.cancel()
        cacheLoadTask = nil
        if isRefreshing { isRefreshing = false }
        let deadline: DispatchTime = .now() + .milliseconds(400)
        let teardown = DispatchGroup()
        let client = privateSSH
        let hosts = privateSSHHosts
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
            ) {
            return .stale
        }
        return isRefreshing ? .refreshing : .fresh
    }
}

/// Best-effort atomic cache writes. While one write is in progress, only the
/// newest complete observation needs saving; no stream consumer awaits I/O.
final class SnapshotCacheWriter: @unchecked Sendable {
    private let lock = NSLock()
    private let group = DispatchGroup()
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
        }) {
            write()
        }
    }

    func flush() async {
        guard lock.withLock({ isDraining }) else { return }
        await withCheckedContinuation { continuation in
            group.notify(queue: .global(qos: .utility)) { continuation.resume() }
        }
    }

    func wait(until deadline: DispatchTime) {
        _ = group.wait(timeout: deadline)
    }
}

private enum SnapshotTransport {
    case hub, hubLive, ssh, page, pageFallback, localFile, cached

    var isHub: Bool { self == .hub || self == .hubLive }

    var badge: String {
        switch self {
        case .hub: "Hub"
        case .hubLive: "Hub Live"
        case .ssh: "SSH"
        case .page, .pageFallback: "Status Page"
        case .localFile: "Local File"
        case .cached: "Cached"
        }
    }
}

private enum HubSnapshotError: LocalizedError, Equatable {
    case stale, incomplete, disconnected, watchGap

    var errorDescription: String? {
        switch self {
        case .stale: "The local hub returned an outdated snapshot."
        case .incomplete: "The local hub snapshot is missing scheduler data."
        case .disconnected: "The local hub's event stream disconnected."
        case .watchGap: "The local hub's lifecycle event sequence has a gap."
        }
    }
}

/// NWPathMonitor publishes an initial state on start; it is not a reconnection.
struct RefreshNetworkPath {
    private var wasSatisfied: Bool?

    mutating func update(isSatisfied: Bool) -> Bool {
        defer { wasSatisfied = isSatisfied }
        return wasSatisfied == false && isSatisfied
    }
}

/// Which feed a stored GPU reading came from: the file, the host it was refreshed for, and the
/// host the feed is bound to. Any change invalidates the previous reading.
private struct GPUTelemetryAttribution: Equatable {
    let sourcePath: String
    let host: String
    let boundHost: String
}

enum RefreshLoopPolicy: Equatable {
    static let minimumInterval = 60
    static let maximumInterval = 600
    static let maximumBackoff: TimeInterval = 15 * 60

    case refreshOnce
    case refreshAndSchedule

    init(configuration: RefreshConfiguration) {
        self = configuration.source.isConfigured && configuration.enabled ? .refreshAndSchedule : .refreshOnce
    }

    /// File and page reads need no scheduler session.
    static func minimumInterval(forSource source: ClusterSource) -> Int {
        switch source {
        case .ssh: minimumInterval
        case .statusPage, .localSnapshotFile, .hubSocket: 30
        }
    }

    static func effectiveInterval(_ storedInterval: Int, minimum: Int = minimumInterval) -> Int {
        max(minimum, storedInterval)
    }

    static func staleAfter(interval: Int?, source: ClusterSource?) -> TimeInterval {
        let minimum = source.map(minimumInterval(forSource:)) ?? minimumInterval
        return TimeInterval(effectiveInterval(interval ?? minimumInterval, minimum: minimum)) * 2
    }

    static func isCurrent(_ observedAt: Date, at now: Date, maximumAge: TimeInterval) -> Bool {
        let age = now.timeIntervalSince(observedAt)
        return age >= -5 && age <= maximumAge
    }

    static func automaticDelay(
        interval storedInterval: Int,
        consecutiveFailures: Int,
        minimum: Int = minimumInterval
    ) -> TimeInterval {
        var delay = TimeInterval(effectiveInterval(storedInterval, minimum: minimum))
        for _ in 0..<max(0, consecutiveFailures) {
            guard delay < maximumBackoff else { return maximumBackoff }
            delay = min(delay * 2, maximumBackoff)
        }
        return delay
    }
}

struct RefreshConfiguration: Hashable {
    let source: ClusterSource
    let enabled: Bool
    let interval: Int
    let fallbackToStatusPage: Bool

    let hubSocketPath: String
    let preferHubSocket: Bool
    let sshHost: String
    let privateSSHMux: Bool

    var hubSource: ClusterSource? {
        if source.hubSocketPath != nil { return source }
        return source.usesSSH && preferHubSocket ? .hubSocket(path: hubSocketPath) : nil
    }

    var sshFallback: ClusterSource? {
        guard source.hubSocketPath != nil, !sshHost.isEmpty else { return nil }
        return .ssh(host: sshHost, privateMux: privateSSHMux)
    }

    var allowsStatusPageFallback: Bool {
        fallbackToStatusPage && (source.usesSSH || source.hubSocketPath != nil)
    }

    init(
        source: ClusterSource, enabled: Bool, interval: Int, fallbackToStatusPage: Bool = false,
        hubSocketPath: String = ClusterSourceDefaults.hubSocketPath, preferHubSocket: Bool = true,
        sshHost: String = "", privateSSHMux: Bool = false
    ) {
        self.source = source
        self.enabled = enabled
        self.interval = interval
        self.fallbackToStatusPage = fallbackToStatusPage
        self.hubSocketPath = hubSocketPath.trimmingCharacters(in: .whitespacesAndNewlines)
        self.preferHubSocket = preferHubSocket
        self.sshHost = sshHost.trimmingCharacters(in: .whitespacesAndNewlines)
        self.privateSSHMux = privateSSHMux
    }

    /// Convenience for the SSH source, which callers identify by host.
    init(host: String, enabled: Bool, interval: Int) {
        self.init(source: .ssh(host: host), enabled: enabled, interval: interval)
    }
}

// MARK: - Preferences and settings

/// The app's live settings. Only connection and scheduling settings reconfigure
/// the refresh loop; appearance, telemetry and Router controls have their own consumers.
@MainActor
@Observable
final class AppPreferences {
    static let shared = AppPreferences()

    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored var onRefreshConfigurationChanged: ((RefreshConfiguration) -> Void)?

    var sshHost: String { didSet { save(sshHost, oldValue, "sshHost", refresh: true) } }
    var statusPageURL: String { didSet { save(statusPageURL, oldValue, "statusPageURL", refresh: true) } }
    var dataSourceKind: ClusterSourceKind {
        didSet { save(dataSourceKind.rawValue, oldValue.rawValue, "dataSourceKind", refresh: true) }
    }
    var localSnapshotPath: String { didSet { save(localSnapshotPath, oldValue, "localSnapshotPath", refresh: true) } }
    var hubSocketPath: String { didSet { save(hubSocketPath, oldValue, "hubSocketPath", refresh: true) } }
    var preferHubSocket: Bool { didSet { save(preferHubSocket, oldValue, "preferHubSocket", refresh: true) } }
    var privateSSHMux: Bool { didSet { save(privateSSHMux, oldValue, "privateSSHMux", refresh: true) } }
    var fallbackToStatusPage: Bool {
        didSet { save(fallbackToStatusPage, oldValue, "fallbackToStatusPage", refresh: true) }
    }
    var autoRefresh: Bool { didSet { save(autoRefresh, oldValue, "autoRefresh", refresh: true) } }
    var refreshInterval: Int { didSet { save(refreshInterval, oldValue, "refreshInterval", refresh: true) } }

    var clusterUsername: String { didSet { save(clusterUsername, oldValue, ClusterIdentity.preferenceKey) } }
    var appTheme: AppTheme { didSet { save(appTheme.rawValue, oldValue.rawValue, "appTheme") } }
    var cityCycleDemo: Bool { didSet { save(cityCycleDemo, oldValue, "cityCycleDemo") } }
    var mode: PanelViewMode { didSet { save(mode.rawValue, oldValue.rawValue, "panelViewMode") } }
    var queueScope: QueueLaneScope { didSet { save(queueScope.rawValue, oldValue.rawValue, "queueLaneScope") } }
    var dioramaShowsRoute: Bool { didSet { save(dioramaShowsRoute, oldValue, "dioramaShowsRoute") } }

    var gpuTelemetryPath: String { didSet { save(gpuTelemetryPath, oldValue, GPUTelemetrySettings.pathKey) } }
    var gpuTelemetryHost: String { didSet { save(gpuTelemetryHost, oldValue, GPUTelemetrySettings.hostKey) } }

    var routerMinVRAMGB: Int { didSet { save(routerMinVRAMGB, oldValue, "routerMinVRAMGB") } }
    var routerDurationMinutes: Int { didSet { save(routerDurationMinutes, oldValue, "routerDurationMinutes") } }
    var routerRole: RouterQuery.Role { didSet { save(routerRole.rawValue, oldValue.rawValue, "routerRole") } }
    var routerGPUs: Int { didSet { save(routerGPUs, oldValue, "routerGPUs") } }
    /// 0 stores "Auto".
    var routerHostMemoryGB: Int { didSet { save(routerHostMemoryGB, oldValue, "routerHostMemoryGB") } }
    var routerCheckpointable: Bool { didSet { save(routerCheckpointable, oldValue, "routerCheckpointable") } }
    var routerShowsLedger: Bool { didSet { save(routerShowsLedger, oldValue, "routerShowsLedger") } }

    /// A nil defaults store is in-memory only (for fixtures and previews).
    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        func value<T>(_ key: String, _ fallback: T) -> T { defaults?.object(forKey: key) as? T ?? fallback }
        func choice<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
            guard let raw = defaults?.string(forKey: key) else { return fallback }
            return T(rawValue: raw) ?? fallback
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
        cityCycleDemo = value("cityCycleDemo", false)
        mode = choice("panelViewMode", .diorama)
        queueScope = choice("queueLaneScope", .gpu)
        dioramaShowsRoute = value("dioramaShowsRoute", true)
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
        ClusterSourceResolution.source(
            kind: dataSourceKind.rawValue, url: statusPageURL, host: sshHost,
            localPath: localSnapshotPath, privateMux: privateSSHMux, hubPath: hubSocketPath
        )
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
            role: routerRole, gpus: routerGPUs, hostMemoryGB: routerHostMemoryGB,
            checkpointable: routerCheckpointable
        )
    }

    private func save<T: Equatable>(_ value: T, _ previous: T, _ key: String, refresh: Bool = false) {
        guard value != previous else { return }
        defaults?.set(value, forKey: key)
        if refresh { onRefreshConfigurationChanged?(refreshConfiguration) }
    }
}

enum LaunchAtLoginServiceStatus {
    case enabled, requiresApproval, disabled
}

enum LaunchAtLoginToggleState: Equatable {
    case enabled, approvalPending, disabled

    init(serviceStatus: LaunchAtLoginServiceStatus) {
        self = switch serviceStatus {
        case .enabled: .enabled
        case .requiresApproval: .approvalPending
        case .disabled: .disabled
        }
    }

    var isOn: Bool { self != .disabled }

    static var current: Self {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .requiresApproval: .approvalPending
        default: .disabled
        }
    }
}

struct AppSettingsView: View {
    private let store: ClusterStore
    @Bindable private var preferences: AppPreferences
    @State private var launchAtLogin = LaunchAtLoginToggleState.current
    @State private var loginError: String?
    @State private var reloadRevision = 0

    private struct TelemetryReload: Equatable {
        let source: ClusterSource
        let path: String
        let host: String
        let boundHost: String
        let revision: Int
    }

    init(store: ClusterStore = .shared) {
        self.store = store
        preferences = store.preferences
    }

    private var configuration: RefreshConfiguration { preferences.refreshConfiguration }
    private var source: ClusterSource { configuration.source }
    private var usesHub: Bool { configuration.hubSource != nil }
    private var isLocal: Bool { source.localSnapshotPath != nil }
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
            Form { appearance }
                .formStyle(.grouped).tabItem { Label("Appearance", systemImage: "paintpalette") }
            Form { telemetry }
                .formStyle(.grouped).tabItem { Label("Telemetry", systemImage: "waveform.path.ecg") }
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
            LabeledContent("Active") {
                note(activeSourceDescription, color: source.isConfigured ? .secondary : .orange)
                    .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
            }
        }
    }

    private var activeSourceDescription: String {
        if source == store.activeSource, let badge = store.activeTransportBadge ?? store.statusPageFallbackMessage {
            return badge
        }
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
            Toggle("Start at login", isOn: Binding(get: { launchAtLogin.isOn }, set: setLaunchAtLogin))
            if let loginError { note(loginError, color: .red) }
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        defer { launchAtLogin = .current }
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

    private var appearance: some View {
        Section("Display") {
            Picker("Theme", selection: $preferences.appTheme) {
                ForEach(AppTheme.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            Toggle(isOn: $preferences.cityCycleDemo) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Preview day and night")
                    note("Shows a full day in 90 seconds")
                }
            }
        }
    }

    private var telemetry: some View {
        Group {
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
            Section("Current source") {
                TimelineView(.periodic(from: .now, by: 5)) { time in telemetryStatus(at: time.date) }
            }
        }
    }

    private func telemetryStatus(at now: Date) -> some View {
        let reading = store.gpuTelemetry
        let freshness = reading.freshness(at: now)
        let file = GPUTelemetryReader.resolvedPath(preferences.gpuTelemetryPath)
        let feed = ClusterIdentity.trimmed(preferences.gpuTelemetryHost)
        let mismatch = !isLocal && !file.isEmpty && (feed.isEmpty || connectionHost.map {
            $0.caseInsensitiveCompare(feed) != .orderedSame
        } == true)
        let count = reading.nodes.count
        let cpuOnly = store.activeSource == source && store.snapshot.nodes.isEmpty && !store.snapshot.cpuNodes.isEmpty
        return VStack(alignment: .leading, spacing: 5) {
            LabeledContent("File") {
                note(reading.sourcePath ?? source.localSnapshotPath ?? file)
                    .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
            }
            note(GPUTelemetrySummaryView.sampleStatusText(freshness: freshness, sampledAt: reading.sampledAt, now: now),
                 color: GPUTelemetrySummaryView.tint(freshness, palette: preferences.appTheme.palette,
                                                     hasReadError: reading.readError != nil)).monospacedDigit()
            note(count > 0 ? "\(count) node\(count == 1 ? "" : "s") measured" : cpuOnly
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

    private func note(_ text: String, color: Color = .secondary) -> some View {
        Text(text).font(.caption).foregroundStyle(color)
    }
}

// MARK: - App lifecycle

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
        if let status = CityRenderHarness.runIfRequested() ?? CityRenderBenchmark.runIfRequested() {
            exit(status)
        }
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

        guard ProcessInfo.processInfo.arguments.contains("--preview") else { return }

        let controller = NSHostingController(
            rootView: MenuBarPanel(store: .shared)
                .frame(width: 460, height: 600)
        )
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
        MenuBarExtra {
            MenuBarPanel(store: store)
        } label: {
            MenuBarStatusLabel(store: store)
        }
        .menuBarExtraStyle(.window)

        Settings {
            AppSettingsView()
        }
    }
}
