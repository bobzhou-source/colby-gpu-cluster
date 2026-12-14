import Foundation
import Observation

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
    @ObservationIgnored private var lastCachedContent: ClusterSnapshot?
    @ObservationIgnored private var lastCachedSource: String?
    @ObservationIgnored private var lastCachedFromHub: Bool?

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
        scheduledRefresh?.cancel()
        scheduledRefresh = nil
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
        lastCachedContent = nil
        lastCachedSource = nil
        lastCachedFromHub = nil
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
            self.lastCachedContent = Self.cacheContent(record.snapshot)
            self.lastCachedSource = source.identity
            self.lastCachedFromHub = record.fromHub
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
        scheduledRefresh?.cancel()
        scheduledRefresh = nil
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

    private static func cacheContent(_ snapshot: ClusterSnapshot) -> ClusterSnapshot {
        var copy = snapshot
        let zero = Date(timeIntervalSinceReferenceDate: 0)
        copy.generatedAt = zero
        copy.coverage = snapshot.coverage?.mapValues {
            SnapshotSectionCoverage(status: $0.status, observedAt: $0.observedAt.map { _ in zero },
                                    partitions: $0.partitions)
        }
        return copy
    }

    private func enqueueCacheSaveIfNeeded(_ snapshot: ClusterSnapshot, source: ClusterSource, fromHub: Bool) {
        guard let cacheURL else { return }
        let content = Self.cacheContent(snapshot)
        if lastCachedSource == source.identity, lastCachedFromHub == fromHub, lastCachedContent == content {
            return
        }
        lastCachedContent = content
        lastCachedSource = source.identity
        lastCachedFromHub = fromHub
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

    private func scheduleNextRefresh() {
        scheduledRefresh?.cancel()
        scheduledRefresh = nil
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
        scheduledRefresh?.cancel()
        scheduledRefresh = nil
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
        scheduledRefresh?.cancel()
        scheduledRefresh = nil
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

    func startMenuBarClock() {
        guard menuBarClock == nil else { return }
        menuBarClock = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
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
        scheduledRefresh?.cancel()
        scheduledRefresh = nil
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
