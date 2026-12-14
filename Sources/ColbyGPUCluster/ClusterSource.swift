import Foundation

/// The user chooses a public page, a local snapshot, the local hub, or SSH.
enum ClusterSourceKind: String, CaseIterable, Sendable {
    case statusPage
    case localSnapshotFile
    case ssh
    case hubSocket

    var title: String {
        switch self {
        case .statusPage: "Status page URL"
        case .localSnapshotFile: "Local snapshot file"
        case .ssh: "SSH"
        case .hubSocket: "Local hub"
        }
    }
}

enum ClusterSource: Hashable, Sendable {
    case ssh(host: String, privateMux: Bool = false)
    case statusPage(url: String)
    case localSnapshotFile(path: String)
    case hubSocket(path: String)

    /// Trimmed SSH host, or `nil` for a feed source.
    var sshHost: String? {
        guard case let .ssh(host, _) = self else { return nil }
        return host.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Trimmed status-page URL, or `nil` for an SSH source.
    var statusPageURL: String? {
        guard case let .statusPage(url) = self else { return nil }
        return url.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var localSnapshotPath: String? {
        guard case let .localSnapshotFile(path) = self else { return nil }
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let expanded = ((trimmed.isEmpty ? ClusterSourceDefaults.localSnapshotPath : trimmed) as NSString)
            .expandingTildeInPath
        return URL(fileURLWithPath: expanded).standardizedFileURL.path
    }

    var hubSocketPath: String? {
        guard case let .hubSocket(path) = self else { return nil }
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? ClusterSourceDefaults.hubSocketPath : trimmed
    }

    var usesSSH: Bool {
        if case .ssh = self { true } else { false }
    }

    /// Stable identity for attribution and in-flight supersession. Never shown.
    var identity: String {
        switch self {
        case let .ssh(host, _): "ssh:\(host.trimmingCharacters(in: .whitespacesAndNewlines))"
        case let .statusPage(url): "http:\(url.trimmingCharacters(in: .whitespacesAndNewlines))"
        case .localSnapshotFile: "file:\(localSnapshotPath!)"
        case .hubSocket: "hub:\(HubSocketClient.resolvedPath(hubSocketPath!))"
        }
    }

    var isConfigured: Bool {
        switch self {
        case let .ssh(host, _): return !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case let .statusPage(url): return HTTPStatusClient.url(from: url) != nil
        case .localSnapshotFile, .hubSocket: return true
        }
    }

    /// What to name this source in the UI.
    var displayName: String {
        switch self {
        case let .ssh(rawHost, _):
            let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
            return host.isEmpty ? "no SSH host" : host
        case let .statusPage(url):
            return HTTPStatusClient.url(from: url)?.host ?? "no status page"
        case .localSnapshotFile:
            return URL(fileURLWithPath: localSnapshotPath!).lastPathComponent
        case .hubSocket:
            return "local hub"
        }
    }

    var unconfiguredMessage: String {
        switch self {
        case .ssh: "No SSH host configured — set one in Settings."
        case .statusPage: "No status page URL configured — set one in Settings."
        case .localSnapshotFile: "No local snapshot file configured — set one in Settings."
        case .hubSocket: "No local hub socket configured — set one in Settings."
        }
    }
}

/// The picker stores a raw kind string; all app surfaces resolve it identically.
enum ClusterSourceResolution {
    static func source(
        kind: String,
        url: String,
        host: String,
        localPath: String = ClusterSourceDefaults.localSnapshotPath,
        privateMux: Bool = false,
        hubPath: String = ClusterSourceDefaults.hubSocketPath
    ) -> ClusterSource {
        switch ClusterSourceKind(rawValue: kind) ?? .statusPage {
        case .ssh:
            return .ssh(host: host.trimmingCharacters(in: .whitespacesAndNewlines), privateMux: privateMux)
        case .statusPage:
            return .statusPage(url: url.trimmingCharacters(in: .whitespacesAndNewlines))
        case .localSnapshotFile:
            let path = localPath.trimmingCharacters(in: .whitespacesAndNewlines)
            return .localSnapshotFile(path: path.isEmpty ? ClusterSourceDefaults.localSnapshotPath : path)
        case .hubSocket:
            let path = hubPath.trimmingCharacters(in: .whitespacesAndNewlines)
            return .hubSocket(path: path.isEmpty ? ClusterSourceDefaults.hubSocketPath : path)
        }
    }
}

// MARK: - Hardware profiles

/// Maps a human-readable GPU name from a status feed onto the app's tier
/// profiles. Unknown names stay intact so they still render as themselves.
enum GPUHardwareProfile {
    static func lookup(_ gpuType: String) -> (profile: String, vramGB: Double) {
        let upper = gpuType.uppercased()
        if let slice = migSliceVRAM(gpuType) { return ("mig", slice) }
        if upper.contains("MIG") { return ("mig", 0) }
        if upper.contains("H200") { return ("h200", 141) }
        if upper.contains("RTX") { return ("rtxpro6000", 96) }
        if upper.contains("A100") { return ("a100", 80) }
        if upper.contains("L40S") { return ("l40s", 48) }
        if upper.contains("L4") { return ("l4", 24) }
        return (gpuType.lowercased(), 0)
    }

    /// Slurm MIG GRES names include `1g.20gb` and `1g35gb`.
    private static func migSliceVRAM(_ gpuType: String) -> Double? {
        let label = gpuType.lowercased()
        guard let match = label.firstMatch(of: #/(?:^|[_\-/])\d+g\.?(\d+)gb(?:[.+-][a-z0-9]+)*$/#),
              let value = Double(match.1), value > 0
        else { return nil }
        return value
    }
}

// MARK: - HTTP source

enum ClusterSourceDefaults {
    /// Colby HPC's public GPU node-status page. Reading it needs no SSH login
    /// or cluster account, so it is the out-of-the-box source.
    static let statusPageURL = "https://hpc.colby.edu/public/gpu.html"
    static let localSnapshotPath = "~/.local/state/ml-experiment-harness/cluster-status.json"
    static let hubSocketPath = "~/Library/Caches/ml-experiment-harness/mleh.sock"
}

enum StatusFeedError: LocalizedError, Sendable, Equatable {
    case invalidURL(String)
    case badStatus(Int)
    case nonHTTPResponse
    case payloadTooLarge
    case unreadableFile(path: String, reason: String)
    case invalidSnapshot
    case emptyBody
    case malformedJSON(reason: String)
    case unsupportedRoot
    case unsupportedSchema(String?)
    case unreadableHTML

    var errorDescription: String? {
        switch self {
        case let .invalidURL(url):
            return "Not a usable status page URL: \(url)"
        case let .badStatus(code):
            return "Status page returned HTTP \(code)."
        case .nonHTTPResponse:
            return "Status page did not return an HTTP response."
        case .payloadTooLarge:
            return "Status feed exceeds the \(HTTPStatusClient.maximumPayloadBytes / 1_024 / 1_024) MiB read limit."
        case let .unreadableFile(path, reason):
            return "Could not read local snapshot at \(path): \(reason)"
        case .invalidSnapshot:
            return "Local snapshot is missing its generation time or node list."
        case .emptyBody:
            return "Status page returned an empty body."
        case let .malformedJSON(reason):
            return "Status feed is not valid JSON: \(reason)"
        case .unsupportedRoot:
            return "Status feed is not a JSON object."
        case let .unsupportedSchema(schema):
            let found = schema.map { "\($0)" } ?? "none"
            return "Status feed schema is \(found); expected \(StatusFeedMapper.supportedSchema)."
        case .unreadableHTML:
            return "Status page is HTML but has no node table this app can read."
        }
    }
}

/// Fetches a published `colby-gpu-status/1` JSON document, or Colby HPC's HTML
/// node-status table, over HTTP and maps it into the same `ClusterSnapshot` the
/// SSH source produces.
struct HTTPStatusClient: Sendable {
    static let defaultTimeout: TimeInterval = 25
    static let maximumPayloadBytes = 8 * 1_024 * 1_024

    private let session: URLSession?
    private let now: @Sendable () -> Date

    init(session: URLSession? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.session = session
        self.now = now
    }

    static func url(from raw: String) -> URL? {
        let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let url, let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    func fetch(urlString: String) async throws -> ClusterSnapshot {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = Self.url(from: trimmed) else {
            throw StatusFeedError.invalidURL(trimmed)
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = Self.defaultTimeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json, text/html;q=0.9", forHTTPHeaderField: "Accept")

        // Do not reuse a connection across sleep, VPN changes or successive polls.
        let session = self.session ?? URLSession(configuration: .ephemeral)
        defer { if self.session == nil { session.invalidateAndCancel() } }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw StatusFeedError.nonHTTPResponse }
        if !(200..<300).contains(http.statusCode) {
            throw StatusFeedError.badStatus(http.statusCode)
        }
        guard !data.isEmpty else { throw StatusFeedError.emptyBody }
        guard data.count <= Self.maximumPayloadBytes else {
            throw StatusFeedError.payloadTooLarge
        }
        if HTMLStatusPageMapper.looksLikeHTML(data) {
            return try HTMLStatusPageMapper.snapshot(from: data, now: now())
        }
        return try StatusFeedMapper.snapshot(from: data, now: now())
    }
}

enum LocalSnapshotReader {
    static func read(path: String) async throws -> ClusterSnapshot {
        let url = URL(fileURLWithPath: path)
        let limit = HTTPStatusClient.maximumPayloadBytes
        let data: Data
        do {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            data = try handle.read(upToCount: limit + 1) ?? Data()
        } catch {
            throw StatusFeedError.unreadableFile(path: path, reason: error.localizedDescription)
        }
        guard data.count <= limit else { throw StatusFeedError.payloadTooLarge }
        return try StatusFeedMapper.snapshot(from: data, localPath: path)
    }
}

// MARK: - Feed mapping

/// Decodes the published status contract into the app's snapshot model.
/// Unknown fields are ignored; missing optional fields degrade to empty or nil.
enum StatusFeedMapper {
    static let supportedSchema = "colby-gpu-status/1"

    static func snapshot(
        from data: Data, now: Date = Date(), localPath: String? = nil, inferStaleLeases: Bool = false
    ) throws -> ClusterSnapshot {
        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            throw StatusFeedError.malformedJSON(reason: error.localizedDescription)
        }
        guard let document = root as? [String: Any] else {
            throw StatusFeedError.unsupportedRoot
        }
        let schema = document["schema"] as? String
        guard schema == supportedSchema else {
            throw StatusFeedError.unsupportedSchema(schema)
        }

        let timestamp = ISO8601Parsing.date(document["generated_at"])
        let nodeEntries = document["nodes"] as? [Any]
        let cpuNodeEntries = document["cpu_nodes"] as? [Any]
        let jobEntries = document["jobs"] as? [Any]
        let cpuJobEntries = document["cpu_jobs"] as? [Any]
        let hasCPUJobs = document["cpu_jobs"] != nil
        if localPath != nil, timestamp == nil ||
            (nodeEntries == nil && cpuNodeEntries == nil) ||
            (nodeEntries == nil && document["nodes"] != nil) ||
            (cpuNodeEntries == nil && document["cpu_nodes"] != nil) {
            throw StatusFeedError.invalidSnapshot
        }
        let telemetry: GPUTelemetrySnapshot?
        if let payload = document["mleh_telemetry"], !(payload is NSNull) {
            do {
                telemetry = try GPUTelemetryReader.snapshot(from: payload, sourcePath: localPath)
            } catch {
                telemetry = GPUTelemetrySnapshot(readError: error.localizedDescription, sourcePath: localPath)
            }
        } else {
            telemetry = nil
        }
        let incomplete = (document["incomplete"] as? [Any] ?? []).compactMap(string)
        let coverage = document["coverage"].map { raw in
            (raw as? [String: Any] ?? [:]).compactMapValues(sectionCoverage(from:))
        }
        let usageReported = !incomplete.contains("capacity.nodes")
        let allNodes = (nodeEntries ?? []).compactMap { node(from: $0, telemetry: telemetry, usageReported: usageReported) }
        let explicitCPUNodes = (cpuNodeEntries ?? []).compactMap {
            node(from: $0, telemetry: nil, usageReported: usageReported, explicitCPU: true)
        }
        if localPath != nil, allNodes.count != (nodeEntries?.count ?? 0) ||
            explicitCPUNodes.count != (cpuNodeEntries?.count ?? 0) {
            throw StatusFeedError.invalidSnapshot
        }
        var nodes = allNodes.filter { $0.kind == .gpu }
        let gpuNames = Set(nodes.map(\.name))
        var names = gpuNames
        var cpuNodes = explicitCPUNodes.filter { names.insert($0.name).inserted }
        for node in allNodes where node.kind == .cpu && names.insert(node.name).inserted {
            cpuNodes.append(node)
        }
        let cpuNames = Set(cpuNodes.map(\.name))

        let jobs = (jobEntries ?? []).compactMap(job(from:))
        let cpuJobs = (cpuJobEntries ?? []).compactMap(job(from:)).filter { !$0.requestsGPU }
        let running = SlurmParser.runningJobsByNode(jobs) { job, nodeName in
            if gpuNames.contains(nodeName) { return true }
            guard !hasCPUJobs, cpuNames.contains(nodeName) else { return false }
            return job.queueKind == .cpu || job.gpuRequests?.isEmpty == true
        }
        let cpuRunning = hasCPUJobs
            ? SlurmParser.runningJobsByNode(cpuJobs) { _, nodeName in cpuNames.contains(nodeName) }
            : running
        for index in nodes.indices { nodes[index].jobs = running[nodes[index].name] ?? [] }
        for index in cpuNodes.indices { cpuNodes[index].jobs = cpuRunning[cpuNodes[index].name] ?? [] }
        cpuNodes.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        let pending = SlurmParser.splitPendingJobs(jobs) { job in
            SlurmParser.queueKind(for: job) { cpuNames.contains($0) }
        }
        let cpuPending = hasCPUJobs ? SlurmParser.splitPendingJobs(cpuJobs) { _ in .cpu }.cpu : pending.cpu

        nodes.sort {
            if $0.isIdle != $1.isIdle { return $0.isIdle }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }

        let jobsScope = string(document["jobs_scope"])
        let queuePublished = (cpuJobEntries != nil || (jobEntries != nil && jobsScope != "owned_running_gpu")) &&
            !incomplete.contains("snapshot.jobs") && (coverage == nil ||
                (coverage?["jobs"]?.status == .complete && coverage?["jobs"]?.observedAt != nil))
        var snapshot = ClusterSnapshot(
            generatedAt: timestamp ?? now, nodes: nodes, pending: pending.gpu,
            queuePublished: queuePublished, jobsScope: jobsScope, telemetry: telemetry, incomplete: incomplete,
            cpuNodes: cpuNodes, cpuPending: cpuPending, coverage: coverage
        )
        let leaseRows = (document["mleh_leases"] ?? document["leases"]) as? [Any]
        snapshot.leases = leaseRows?.compactMap(lease(from:))
        if let staleRows = (document["stale_leases"] ?? document["mleh_stale_leases"]) as? [Any] {
            snapshot.staleLeases = staleRows.compactMap(lease(from:))
        } else if inferStaleLeases, !incomplete.contains("leases.leases") {
            // The hub's v1 snapshot can omit the dedicated stale list from its lease-status endpoint.
            // Its lease rows are active and include both current and successor scheduler states.
            snapshot.staleLeases = leaseRows?.compactMap(staleLease(from:))
        }
        snapshot.topologyFingerprint = string(document["topology_fingerprint"])
        if coverage == nil || coverage?["reservations"]?.status == .complete,
           let reservations = document["reservations"] as? [[String: Any]] {
            var nodesByReservation: [String: Set<String>] = [:]
            for row in reservations {
                guard let name = string(row["name"]) else { continue }
                let nodes = (row["nodes"] as? [Any])?.compactMap(string).joined(separator: ",")
                    ?? string(row["nodes"]) ?? ""
                nodesByReservation[name, default: []].formUnion(SlurmParser.expandNodeList(nodes))
            }
            snapshot.reservationNodes = nodesByReservation
        }
        return snapshot
    }

    private static func sectionCoverage(from raw: Any) -> SnapshotSectionCoverage? {
        guard let row = raw as? [String: Any],
              let text = string(row["status"]), let status = SnapshotSectionCoverage.Status(rawValue: text)
        else { return nil }
        return SnapshotSectionCoverage(
            status: status, observedAt: ISO8601Parsing.date(row["observed_at"]),
            partitions: (row["partitions"] as? [Any])?.compactMap(string)
        )
    }

    private static func node(
        from raw: Any, telemetry: GPUTelemetrySnapshot?, usageReported: Bool, explicitCPU: Bool = false
    ) -> ClusterNode? {
        guard let entry = raw as? [String: Any],
              let name = string(entry["name"]),
              !name.isEmpty
        else { return nil }

        let partitions = (entry["partitions"] as? [String] ?? []).flatMap { SlurmParser.partitionNames($0[...]) }
        let legacyTotal = integer(entry["gpus_total"]) ?? integer(entry["gpus"])
        let modernResources = (entry["gpus"] as? [Any] ?? []).compactMap { raw -> (String, Int, Int?)? in
            guard let gres = raw as? [String: Any],
                  let total = integer(gres["total"]), total > 0
            else { return nil }
            let used = usageReported ? gpuUsage(gres["used"], total: total) : nil
            return (string(gres["type"]) ?? "GPU", total, used)
        }
        let resources: [(String, Int, Int?)]
        if !modernResources.isEmpty {
            resources = modernResources
        } else if let legacyTotal, legacyTotal > 0 {
            let used = usageReported ? gpuUsage(entry["gpus_used"], total: legacyTotal) : nil
            resources = [(string(entry["gpu_type"]) ?? "Unknown", legacyTotal, used)]
        } else {
            resources = []
        }
        guard !explicitCPU || resources.isEmpty else { return nil }
        if resources.isEmpty, !explicitCPU {
            let cpuPartition = !partitions.isEmpty && partitions.allSatisfy {
                ["normal", "debug"].contains($0.lowercased())
            }
            guard legacyTotal == 0 || cpuPartition else { return nil }
        }
        let readings = telemetry?.nodes[name]?.devices ?? []
        let gres = resources.map { type, total, used in
            let hardware = GPUHardwareProfile.lookup(type)
            let measured = measuredVRAM(for: type, resourceCount: resources.count, devices: readings)
            return GPUResource(
                gpuType: type, profile: hardware.profile, vramGB: measured ?? hardware.vramGB,
                count: total, used: used
            )
        }.sorted(by: GPUResource.primaryFirst)
        let rawState = string(entry["state"]) ?? "unknown"
        let state = baseState(rawState)
        let (status, label) = statusAndLabel(forFeedState: rawState, reason: string(entry["reason"]))

        return ClusterNode(
            name: name, gres: gres, state: state, status: status,
            stateLabel: label, jobs: [],
            cpu: allocation(total: entry["cpus_total"], allocated: entry["cpus_alloc"], idle: entry["cpus_idle"]),
            memoryMB: allocation(total: entry["mem_total_mb"], allocated: entry["mem_alloc_mb"]),
            kind: resources.isEmpty ? .cpu : .gpu, partitions: partitions,
            lastBusyAt: ISO8601Parsing.date(entry["last_busy_at"]), schedulerState: string(entry["state"]),
            gpuUsageSource: string(entry["gpu_usage_source"])
        )
    }

    private static func gpuUsage(_ raw: Any?, total: Int) -> Int? {
        integer(raw).map { min(total, max(0, $0)) }
    }

    /// Only use device readings attributable to this GRES type. A single untyped
    /// resource can use homogeneous node readings; mixed nodes must match names.
    private static func measuredVRAM(
        for type: String, resourceCount: Int, devices: [GPUDeviceTelemetry]
    ) -> Double? {
        let key = type.lowercased().filter { $0.isLetter || $0.isNumber }
        let matched: [GPUDeviceTelemetry]
        if key == "gpu" && resourceCount == 1 {
            matched = devices
        } else {
            matched = devices.filter { device in
                let name = device.name.lowercased()
                let isSlice = GPUHardwareProfile.lookup(type).profile == "mig"
                guard !name.contains("mig") || isSlice else { return false }
                return name.filter { $0.isLetter || $0.isNumber }.contains(key)
            }
        }
        guard !matched.isEmpty,
              let first = matched.first?.memoryTotalMiB, first > 0, first.isFinite,
              matched.allSatisfy({
                  guard let value = $0.memoryTotalMiB else { return false }
                  return value.isFinite && abs(value - first) < 1
              })
        else { return nil }
        return first / 1024
    }

    static func enrichingVRAM(_ snapshot: ClusterSnapshot, with telemetry: GPUTelemetrySnapshot) -> ClusterSnapshot {
        var enriched = snapshot
        enriched.nodes = snapshot.nodes.map { node in
            let readings = telemetry.nodes[node.name]?.devices ?? []
            let gres = node.gres.map { resource in
                guard let measured = measuredVRAM(
                    for: resource.gpuType, resourceCount: node.gres.count, devices: readings
                ) else { return resource }
                return GPUResource(
                    gpuType: resource.gpuType, profile: resource.profile, vramGB: measured,
                    count: resource.count, used: resource.used
                )
            }
            guard gres != node.gres else { return node }
            return ClusterNode(
                name: node.name, gres: gres, state: node.state, status: node.status,
                stateLabel: node.stateLabel, jobs: node.jobs, cpu: node.cpu, memoryMB: node.memoryMB,
                kind: node.kind, partitions: node.partitions, lastBusyAt: node.lastBusyAt,
                schedulerState: node.schedulerState, gpuUsageSource: node.gpuUsageSource
            )
        }
        return enriched
    }

    private static func allocation(total: Any?, allocated: Any?, idle: Any? = nil) -> SchedulerAllocation? {
        let total = integer(total).flatMap { $0 >= 0 ? $0 : nil }
        let allocated = integer(allocated).flatMap { $0 >= 0 ? $0 : nil }
        let idle = integer(idle).flatMap { $0 >= 0 ? $0 : nil }
        guard total != nil || allocated != nil || idle != nil else { return nil }
        return SchedulerAllocation(total: total, allocated: allocated, idle: idle)
    }

    private static func lease(from raw: Any) -> SnapshotLease? {
        guard let entry = raw as? [String: Any],
              let id = string(entry["lease_id"]),
              let state = string(entry["state"])
        else { return nil }
        return SnapshotLease(
            id: id, profile: string(entry["profile"]), state: state,
            jobID: string(entry["current_job_id"]) ?? integer(entry["current_job_id"]).map(String.init),
            jobState: string(entry["current_job_state"]), node: string(entry["current_node"]),
            expiresAt: ISO8601Parsing.date(entry["expires_at"]),
            successorJobID: string(entry["successor_job_id"]) ?? integer(entry["successor_job_id"]).map(String.init)
        )
    }

    private static let terminalSlurmStates: Set<String> = [
        "COMPLETED", "FAILED", "CANCELLED", "TIMEOUT", "OUT_OF_MEMORY", "NODE_FAIL",
        "BOOT_FAIL", "DEADLINE", "PREEMPTED", "REVOKED", "SPECIAL_EXIT",
    ]

    private static func staleLease(from raw: Any) -> SnapshotLease? {
        guard let entry = raw as? [String: Any], let current = string(entry["current_job_state"]),
              terminalSlurmStates.contains(current.uppercased()) else { return nil }
        if string(entry["successor_job_id"]) != nil || integer(entry["successor_job_id"]) != nil {
            guard let successor = string(entry["successor_job_state"]),
                  terminalSlurmStates.contains(successor.uppercased()) else { return nil }
        }
        return lease(from: entry)
    }

    private static func job(from raw: Any) -> ClusterJob? {
        guard let entry = raw as? [String: Any],
              let id = string(entry["id"]) ?? integer(entry["id"]).map(String.init)
        else { return nil }

        let state = (string(entry["state"]) ?? "").uppercased()
        let elapsed = integer(entry["elapsed_s"])
        let limit = integer(entry["time_limit_s"])
        let remaining: Int? = {
            guard let elapsed, let limit, elapsed >= 0, limit >= 0 else { return nil }
            return max(0, limit - elapsed)
        }()
        let nodes = (entry["nodes"] as? [Any])?.compactMap(string).joined(separator: ",")
            ?? string(entry["nodes"]) ?? ""

        let parsedGres = string(entry["gres"]).map(SlurmParser.parseJobGPURequests)
        let gpuRequests: [JobGPURequest]? = {
            if let parsedGres, !parsedGres.isEmpty { return parsedGres }
            return integer(entry["gpus"]).map { $0 > 0 ? [JobGPURequest(type: nil, count: $0)] : [] }
        }()

        return ClusterJob(
            id: id,
            user: string(entry["user"]) ?? "",
            name: string(entry["name"]) ?? "",
            state: state,
            elapsedSeconds: elapsed,
            limitSeconds: limit,
            remainingSeconds: remaining,
            nodeList: nodes,
            reason: string(entry["reason"]) ?? "",
            gpuRequests: gpuRequests,
            partition: string(entry["partition"]).flatMap {
                let partitions = SlurmParser.partitionNames($0[...])
                return partitions.isEmpty ? nil : partitions.joined(separator: ",")
            },
            cpus: integer(entry["cpus"]).flatMap { $0 >= 0 ? $0 : nil },
            memoryMB: integer(entry["mem_mb"]).flatMap { $0 >= 0 ? $0 : nil },
            dependency: string(entry["dependency"]),
            reservation: string(entry["reservation"]),
            allocatedGPUs: allocatedGPUs(from: entry["allocated_gpus"]),
            startTime: ISO8601Parsing.date(entry["start_time"]),
            startEstimate: ISO8601Parsing.date(entry["start_estimate"])
        )
    }

    private static func allocatedGPUs(from raw: Any?) -> [String: [AllocatedGPU]]? {
        guard let hosts = raw as? [String: Any] else { return nil }
        return hosts.compactMapValues { value -> [AllocatedGPU]? in
            guard let rows = value as? [[String: Any]] else { return nil }
            let devices = rows.compactMap { row -> AllocatedGPU? in
                let index = integer(row["index"]).flatMap { $0 >= 0 ? $0 : nil }
                let type = string(row["type"])
                guard index != nil || type != nil else { return nil }
                return AllocatedGPU(index: index, type: type)
            }
            return devices.count == rows.count ? devices : nil
        }
    }

    private static let stateDecorations = SlurmParser.stateFlagCharacters.union(.whitespacesAndNewlines)

    /// The web page carries punctuation suffixes from `sinfo`; the local
    /// harness feed carries named flags from `scontrol`. An unavailable flag
    /// overrides the base allocation state, even if some GPUs are unused.
    static func statusAndLabel(forFeedState rawState: String, reason: String?) -> (NodeStatus, String) {
        let compact = rawState.prefix { $0 != "+" }
        let suffix = compact.reversed().prefix { $0.unicodeScalars.allSatisfy(stateDecorations.contains) }
        if suffix.contains("*") { return (.drain, "Not responding") }

        let state = baseState(rawState)
        var blocked = unavailableLabel(state)
        if blocked == nil {
            if suffix.contains("$") { blocked = "Maintenance" }
            else if suffix.contains("@") || suffix.contains("^") { blocked = "Rebooting" }
            else if suffix.contains("~") || suffix.contains("#") || suffix.contains("!") || suffix.contains("%") {
                blocked = "Powered down"
            }
        }
        var planned = suffix.contains("-")
        var unknownFlag = false
        for part in rawState.split(separator: "+").dropFirst() {
            let flag = part.trimmingCharacters(in: stateDecorations).lowercased()
            switch flag {
            case "": continue
            case "planned": planned = true
            case "not_responding": return (.drain, "Not responding")
            default:
                if let label = unavailableLabel(flag) {
                    blocked = blocked ?? label
                } else {
                    unknownFlag = true
                }
            }
        }
        if let blocked { return (.drain, blocked) }
        if unknownFlag { return (.unknown, reason ?? rawState.capitalized) }

        let completing = rawState.trimmingCharacters(in: .whitespacesAndNewlines).last == "+"
        let (status, label) = baseStatusAndLabel(completing ? "completing" : state, reason: reason)
        return (status, planned ? "\(label) · held for a queued job" : label)
    }

    static func baseState(_ rawState: String) -> String {
        let state = (rawState.split(separator: "+", maxSplits: 1).first ?? "")
            .trimmingCharacters(in: stateDecorations).lowercased()
        switch state {
        case "mix": return "mixed"
        case "alloc": return "allocated"
        default: return state
        }
    }

    private static func unavailableLabel(_ state: String) -> String? {
        switch state {
        case "drain", "drained": return "Drain"
        case "draining": return "Draining"
        case "down": return "Down"
        case "not_responding": return "Not responding"
        case "fail", "failing": return "Failing"
        case "maint": return "Maintenance"
        case "reserved": return "Reserved"
        case "reboot", "reboot_issued", "reboot_requested", "boot": return "Rebooting"
        case "power_down", "powered_down", "powering_down", "powering_up": return "Powered down"
        default: return nil
        }
    }

    private static func baseStatusAndLabel(_ state: String, reason: String?) -> (NodeStatus, String) {
        switch state {
        case "idle": return (.idle, "Idle")
        case "mixed": return (.partial, "Partial")
        case "allocated": return (.busy, "Allocated")
        case "completing": return (.busy, "Completing")
        case "planned": return (.busy, "Held for a queued job")
        case "": return (.unknown, "Unknown")
        default:
            if let reason, !reason.isEmpty { return (.unknown, reason) }
            return (.unknown, state.capitalized)
        }
    }

    private static func string(_ raw: Any?) -> String? {
        guard let text = raw as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func integer(_ raw: Any?) -> Int? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
            return nil
        }
        let value = number.doubleValue
        return Int(exactly: value)
    }
}

// MARK: - Dates

enum ISO8601Parsing {
    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let seconds = Date.ISO8601FormatStyle()

    /// Accepts a complete zoned timestamp with or without fractional seconds.
    static func date(_ raw: Any?) -> Date? {
        guard let text = raw as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.wholeMatch(of: fractional)?.output ?? trimmed.wholeMatch(of: seconds)?.output
    }
}
