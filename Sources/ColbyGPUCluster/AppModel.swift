import Foundation
import Observation

@MainActor
@Observable
final class ClusterStore {
    static let shared = ClusterStore(cacheURL: ClusterSnapshotCache.defaultURL)

    var fetchSnapshot: @Sendable (ClusterSource) async throws -> ClusterSnapshot
    private(set) var activeSource: ClusterSource?
    private(set) var gpuTelemetry: GPUTelemetrySnapshot = .empty

    var snapshot: ClusterSnapshot = .empty
    private var schedulerSnapshot: ClusterSnapshot = .empty
    @ObservationIgnored private var localGPUTelemetry: GPUTelemetrySnapshot = .empty
    private(set) var isStatusPageFallback = false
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
    private var lastCompleteGeneration: Date?
    private let cacheURL: URL?
    private let sleep: @Sendable (Duration) async throws -> Void
    private let privateSSH: ClusterClient
    private var privateSSHHosts: Set<String> = []
    private let telemetryDefaults: UserDefaults
    private let telemetryNow: @Sendable () -> Date
    private let readGPUTelemetry: @Sendable (String) async throws -> GPUTelemetrySnapshot
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var refreshGeneration = 0
    @ObservationIgnored private var refreshQueued = false
    @ObservationIgnored private var scheduledRefresh: Task<Void, Never>?
    @ObservationIgnored private var wakeRefresh: Task<Void, Never>?
    @ObservationIgnored private var reconnectAfterWakeFetch = false
    @ObservationIgnored private var configuration: RefreshConfiguration?
    @ObservationIgnored private var menuBarClock: Task<Void, Never>?
    @ObservationIgnored private var networkPath = RefreshNetworkPath()
    /// Identity of the feed the current reading is attributed to: source plus bound host.
    private var gpuTelemetryAttribution: GPUTelemetryAttribution?
    /// Bumped whenever the source or host changes so a slow in-flight read cannot land late.
    private var gpuTelemetryGeneration = 0

    init(
        fetchSnapshot: (@Sendable (ClusterSource) async throws -> ClusterSnapshot)? = nil,
        cacheURL: URL? = nil,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        telemetryDefaults: UserDefaults = .standard,
        telemetryNow: @escaping @Sendable () -> Date = { .now },
        readGPUTelemetry: @escaping @Sendable (String) async throws -> GPUTelemetrySnapshot = { path in
            try await GPUTelemetryReader.read(path: path)
        }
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
            }
        }
        self.cacheURL = cacheURL
        self.sleep = sleep
        self.telemetryDefaults = telemetryDefaults
        self.telemetryNow = telemetryNow
        self.readGPUTelemetry = readGPUTelemetry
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
        let fallbackChanged = next.source.usesSSH
            && next.fallbackToStatusPage != (configuration?.fallbackToStatusPage ?? false)
        configuration = next
        defer { updateMenuBarStatus() }
        if selectSource(next.source, reset: fallbackChanged) { return requestRefresh() }
        if !next.enabled { cancelWakeRefresh() }
        scheduleNextRefresh()
        return nil
    }

    /// Mark outgoing observations invalid immediately, even if their fetch cannot be cancelled.
    @discardableResult
    private func selectSource(_ source: ClusterSource, reset: Bool = false) -> Bool {
        guard reset || source != activeSource else { return false }
        defer { updateMenuBarStatus() }
        cancelWakeRefresh()
        activeSource = source
        scheduledRefresh?.cancel()
        scheduledRefresh = nil
        invalidateRefresh()

        snapshot = .empty
        schedulerSnapshot = .empty
        isStatusPageFallback = false
        lastSuccessfulAt = nil
        lastCompleteGeneration = nil
        lastErrorAt = nil
        errorMessage = nil
        gpuTelemetryGeneration &+= 1
        gpuTelemetryAttribution = nil
        localGPUTelemetry = .empty
        gpuTelemetry = .empty
        consecutiveSnapshotFailures = 0
        isCachedSnapshot = false
        hasLoaded = false
        if !source.isConfigured {
            errorMessage = source.unconfiguredMessage
            lastErrorAt = .now
            hasLoaded = true
        } else if let cacheURL, let cached = ClusterSnapshotCache.load(from: cacheURL, source: source) {
            accept(cached, for: source)
            lastCompleteGeneration = cached.generatedAt
            isCachedSnapshot = true
        }
        return true
    }

    private func invalidateRefresh() {
        refreshGeneration &+= 1
        refreshQueued = false
        refreshTask?.cancel()
    }

    @discardableResult
    private func requestRefresh() -> Task<Void, Never>? {
        guard !isSettlingWake, let source = activeSource, source.isConfigured else { return nil }
        scheduledRefresh?.cancel()
        scheduledRefresh = nil
        if let refreshTask {
            if refreshTask.isCancelled { refreshQueued = true }
            return refreshTask
        }
        isRefreshing = true
        let generation = refreshGeneration
        let fetch = fetchSnapshot
        if case let .ssh(host, privateMux) = source, privateMux { privateSSHHosts.insert(host) }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.fetchAndAccept(source: source, fetch: fetch, generation: generation)
            self.refreshTask = nil
            self.isRefreshing = self.isSettlingWake
            if self.refreshQueued {
                self.refreshQueued = false
                await self.requestRefresh()?.value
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
        generation: Int
    ) async {
        // This independent, user-selected telemetry file must load even if the
        // network fetch fails. Local snapshots instead carry their own sample.
        async let separateTelemetry: Void = readSeparateTelemetry(for: source)
        do {
            let (next, fallback) = try await fetchObservation(source, fetch: fetch, generation: generation)
            guard generation == refreshGeneration, !Task.isCancelled else { return }
            // Do not let an out-of-order file or page replace the last complete observation.
            if !fallback, let lastCompleteGeneration, next.generatedAt < lastCompleteGeneration { return }
            let needsCacheWrite = !fallback && next.incomplete.isEmpty
                && (next.generatedAt != lastCompleteGeneration || next != schedulerSnapshot)
            accept(next, for: source, fallback: fallback)
            isCachedSnapshot = false
            errorMessage = nil
            lastErrorAt = nil
            consecutiveSnapshotFailures = 0
            if !fallback, next.incomplete.isEmpty {
                lastCompleteGeneration = next.generatedAt
                if let cacheURL, needsCacheWrite { ClusterSnapshotCache.save(next, to: cacheURL, source: source) }
            }
        } catch {
            guard generation == refreshGeneration, !Task.isCancelled, !(error is CancellationError) else { return }
            errorMessage = error.localizedDescription
            lastErrorAt = .now
            consecutiveSnapshotFailures = min(consecutiveSnapshotFailures + 1, 64)
            hasLoaded = true
        }
        updateMenuBarStatus()
        await separateTelemetry
    }

    private func fetchObservation(
        _ source: ClusterSource,
        fetch: @Sendable (ClusterSource) async throws -> ClusterSnapshot,
        generation: Int
    ) async throws -> (ClusterSnapshot, fallback: Bool) {
        do {
            return (try await fetch(source), false)
        } catch {
            let sshError = error
            guard source.usesSSH, configuration?.source == source,
                  configuration?.fallbackToStatusPage == true, generation == refreshGeneration,
                  !Task.isCancelled, !(sshError is CancellationError) else { throw sshError }
            do {
                var page = try await fetch(.statusPage(url: ClusterSourceDefaults.statusPageURL))
                guard !page.nodes.isEmpty else { throw sshError }
                // This is a counts-only view, distinct from SSH and its cache.
                for index in page.nodes.indices { page.nodes[index].jobs = [] }
                page.pending = []
                page.queuePublished = false
                page.jobsScope = nil
                page.leases = nil
                page.telemetry = nil
                return (page, true)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw sshError
            }
        }
    }

    private func accept(_ next: ClusterSnapshot, for source: ClusterSource, fallback: Bool = false) {
        schedulerSnapshot = next
        isStatusPageFallback = fallback
        if source.localSnapshotPath != nil {
            gpuTelemetry = next.telemetry ?? .empty
            snapshot = next
        } else {
            updateDisplayedTelemetry()
        }
        hasLoaded = true
        lastSuccessfulAt = next.generatedAt
    }

    private func updateDisplayedTelemetry() {
        let selected: GPUTelemetrySnapshot
        if isStatusPageFallback {
            selected = .empty
        } else if activeSource?.usesSSH == true, let remote = schedulerSnapshot.telemetry,
                  let sampledAt = remote.sampledAt, !remote.nodes.isEmpty, remote.readError == nil {
            let now = telemetryNow()
            let local = localGPUTelemetry
            let localAt = local.nodes.isEmpty || local.freshness(at: now) == .unavailable ? nil : local.sampledAt
            selected = remote.freshness(at: now) != .unavailable && (localAt.map { sampledAt > $0 } ?? true)
                ? remote : local
        } else {
            selected = localGPUTelemetry
        }
        gpuTelemetry = selected
        snapshot = selected.nodes.isEmpty
            ? schedulerSnapshot : StatusFeedMapper.enrichingVRAM(schedulerSnapshot, with: selected)
    }

    private func scheduleNextRefresh() {
        scheduledRefresh?.cancel()
        scheduledRefresh = nil
        guard refreshTask == nil, wakeRefresh == nil, let configuration,
              configuration.source == activeSource,
              RefreshLoopPolicy(configuration: configuration) == .refreshAndSchedule else { return }
        let delay = RefreshLoopPolicy.automaticDelay(
            interval: configuration.interval, consecutiveFailures: consecutiveSnapshotFailures,
            minimum: RefreshLoopPolicy.minimumInterval(forSource: configuration.source)
        )
        scheduledRefresh = Task { [weak self, sleep] in
            do { try await sleep(.seconds(delay)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.scheduledRefresh = nil
            self.requestRefresh()
        }
    }

    private func readSeparateTelemetry(for source: ClusterSource) async {
        guard source.localSnapshotPath == nil, source == activeSource, !Task.isCancelled else { return }
        let host = source.sshHost ?? telemetryDefaults.string(forKey: GPUTelemetrySettings.hostKey)
            ?? GPUTelemetrySettings.defaultHost
        await refreshGPUTelemetry(host: host)
    }

    /// Reloads the optional local file without contacting the cluster.
    func refreshGPUTelemetry(host: String) async {
        guard activeSource?.localSnapshotPath == nil, !Task.isCancelled else { return }
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = GPUTelemetryReader.resolvedPath(
            telemetryDefaults.string(forKey: GPUTelemetrySettings.pathKey) ?? ""
        )
        let boundHost = (telemetryDefaults.string(forKey: GPUTelemetrySettings.hostKey)
            ?? GPUTelemetrySettings.defaultHost)
            .trimmingCharacters(in: .whitespacesAndNewlines)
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

        guard !source.isEmpty,
              !boundHost.isEmpty,
              boundHost.caseInsensitiveCompare(host) == .orderedSame
        else {
            return
        }

        do {
            let next = try await readGPUTelemetry(source)
            guard generation == gpuTelemetryGeneration, !Task.isCancelled else { return }
            localGPUTelemetry = next
            updateDisplayedTelemetry()
        } catch is CancellationError {
        } catch {
            guard generation == gpuTelemetryGeneration, !Task.isCancelled else { return }
            // Keep the last good reading visible, flagged as no longer updating.
            var failed = localGPUTelemetry.markingReadError(error.localizedDescription)
            failed.sourcePath = source
            localGPUTelemetry = failed
            updateDisplayedTelemetry()
        }
    }

    private var isSettlingWake = false

    private func cancelWakeRefresh() {
        guard let wakeRefresh else { return }
        wakeRefresh.cancel()
        self.wakeRefresh = nil
        reconnectAfterWakeFetch = false
        isSettlingWake = false
        isRefreshing = refreshTask != nil
    }

    @discardableResult
    func systemDidWake() -> Task<Void, Never>? {
        guard configuration?.enabled == true, activeSource?.isConfigured == true else { return nil }
        if let wakeRefresh { return wakeRefresh }
        scheduledRefresh?.cancel()
        scheduledRefresh = nil
        invalidateRefresh()
        isSettlingWake = true
        isRefreshing = true
        let task = Task { [weak self, sleep] in
            do { try await sleep(.seconds(4)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.isSettlingWake = false
            await self.requestRefresh()?.value
            guard !Task.isCancelled else { return }
            self.wakeRefresh = nil
            if self.reconnectAfterWakeFetch {
                self.reconnectAfterWakeFetch = false
                self.consecutiveSnapshotFailures = 0
                await self.requestRefresh()?.value
            } else {
                self.isRefreshing = self.refreshTask != nil
                self.scheduleNextRefresh()
            }
        }
        wakeRefresh = task
        return task
    }

    @discardableResult
    func networkPathChanged(isSatisfied: Bool) -> Task<Void, Never>? {
        guard networkPath.update(isSatisfied: isSatisfied), !isSettlingWake,
              let configuration, configuration.enabled, configuration.source == activeSource,
              configuration.source.localSnapshotPath == nil else { return nil }
        if let wakeRefresh {
            // A recovery before the wake fetch starts is covered by that fetch. If it
            // already started, read once more after it finishes on the recovered path.
            if refreshTask?.isCancelled != true { reconnectAfterWakeFetch = true }
            return wakeRefresh
        }
        consecutiveSnapshotFailures = 0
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
        let interval = RefreshLoopPolicy.effectiveInterval(
            configuration?.interval ?? 60,
            minimum: activeSource.map(RefreshLoopPolicy.minimumInterval(forSource:)) ?? 60
        )
        let next = MenuBarStatusPresentation(store: self, staleAfter: Double(interval) * 2, now: now)
        if next != menuBarStatus { menuBarStatus = next }
    }

    func shutdown() {
        menuBarClock?.cancel()
        menuBarClock = nil
        configuration = nil
        scheduledRefresh?.cancel()
        scheduledRefresh = nil
        cancelWakeRefresh()
        invalidateRefresh()
        for host in privateSSHHosts { privateSSH.shutdown(host: host) }
    }

    func refreshState(at now: Date, staleAfter: TimeInterval) -> SnapshotRefreshState {
        let hasSnapshot = lastSuccessfulAt != nil || (hasLoaded && (errorMessage == nil || !snapshot.nodes.isEmpty))
        guard hasSnapshot else { return isRefreshing ? .refreshing : .unavailable }
        let age = now.timeIntervalSince(snapshot.generatedAt)
        if isCachedSnapshot || errorMessage != nil || !snapshot.incomplete.isEmpty || age > staleAfter || age < -5 {
            return .stale
        }
        return isRefreshing ? .refreshing : .fresh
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
        case .statusPage, .localSnapshotFile: 30
        }
    }

    static func effectiveInterval(_ storedInterval: Int, minimum: Int = minimumInterval) -> Int {
        max(minimum, storedInterval)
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

    init(source: ClusterSource, enabled: Bool, interval: Int, fallbackToStatusPage: Bool = false) {
        self.source = source
        self.enabled = enabled
        self.interval = interval
        self.fallbackToStatusPage = fallbackToStatusPage
    }

    /// Convenience for the SSH source, which callers identify by host.
    init(host: String, enabled: Bool, interval: Int) {
        self.init(source: .ssh(host: host), enabled: enabled, interval: interval)
    }
}
