import Darwin
import Foundation

/// The user chooses a public page, a local snapshot, the local hub, or SSH.
enum ClusterSourceKind: String, CaseIterable, Sendable {
    case statusPage, localSnapshotFile, ssh, hubSocket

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

    var sshHost: String? {
        if case let .ssh(host, _) = self { ClusterIdentity.trimmed(host) } else { nil }
    }

    var statusPageURL: String? {
        if case let .statusPage(url) = self { ClusterIdentity.trimmed(url) } else { nil }
    }

    var localSnapshotPath: String? {
        guard case let .localSnapshotFile(path) = self else { return nil }
        let expanded = (configuredPath(path, fallback: ClusterSourceDefaults.localSnapshotPath) as NSString)
            .expandingTildeInPath
        return URL(fileURLWithPath: expanded).standardizedFileURL.path
    }

    var hubSocketPath: String? {
        if case let .hubSocket(path) = self { configuredPath(path, fallback: ClusterSourceDefaults.hubSocketPath) }
        else { nil }
    }

    var usesSSH: Bool { sshHost != nil }

    /// Stable identity for attribution and in-flight supersession. Never shown.
    var identity: String {
        switch self {
        case .ssh: "ssh:\(sshHost!)"
        case .statusPage: "http:\(statusPageURL!)"
        case .localSnapshotFile: "file:\(localSnapshotPath!)"
        case .hubSocket: "hub:\(HubSocketClient.resolvedPath(hubSocketPath!))"
        }
    }

    var isConfigured: Bool {
        switch self {
        case .ssh: !sshHost!.isEmpty
        case .statusPage: HTTPStatusClient.url(from: statusPageURL!) != nil
        case .localSnapshotFile, .hubSocket: true
        }
    }

    var displayName: String {
        switch self {
        case .ssh: configuredPath(sshHost!, fallback: "no SSH host")
        case .statusPage: HTTPStatusClient.url(from: statusPageURL!)?.host ?? "no status page"
        case .localSnapshotFile: URL(fileURLWithPath: localSnapshotPath!).lastPathComponent
        case .hubSocket: "local hub"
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

private func configuredPath(_ raw: String, fallback: String) -> String {
    let path = ClusterIdentity.trimmed(raw)
    return path.isEmpty ? fallback : path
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
        case .ssh: .ssh(host: ClusterIdentity.trimmed(host), privateMux: privateMux)
        case .statusPage: .statusPage(url: ClusterIdentity.trimmed(url))
        case .localSnapshotFile:
            .localSnapshotFile(path: configuredPath(localPath, fallback: ClusterSourceDefaults.localSnapshotPath))
        case .hubSocket: .hubSocket(path: configuredPath(hubPath, fallback: ClusterSourceDefaults.hubSocketPath))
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

    fileprivate static func resource(_ type: String, count: Int, used: Int?) -> GPUResource {
        let hardware = lookup(type)
        let count = max(0, count)
        return GPUResource(gpuType: type, profile: hardware.profile, vramGB: hardware.vramGB,
                           count: count, used: used.map { min(count, max(0, $0)) })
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
        case let .invalidURL(url): "Not a usable status page URL: \(url)"
        case let .badStatus(code): "Status page returned HTTP \(code)."
        case .nonHTTPResponse: "Status page did not return an HTTP response."
        case .payloadTooLarge:
            "Status feed exceeds the \(HTTPStatusClient.maximumPayloadBytes / 1_024 / 1_024) MiB read limit."
        case let .unreadableFile(path, reason): "Could not read local snapshot at \(path): \(reason)"
        case .invalidSnapshot: "Local snapshot is missing its generation time or node list."
        case .emptyBody: "Status page returned an empty body."
        case let .malformedJSON(reason): "Status feed is not valid JSON: \(reason)"
        case .unsupportedRoot: "Status feed is not a JSON object."
        case let .unsupportedSchema(schema): "Status feed schema is \(schema ?? "none"); expected \(StatusFeedMapper.supportedSchema)."
        case .unreadableHTML: "Status page is HTML but has no node table this app can read."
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

/// Validate the opened inode, not a pathname checked before opening. Nonblocking
/// open prevents FIFOs from stalling a refresh; read at most one byte over budget.
private func readRegularFile(_ path: String, limit: Int, followLinks: Bool = false) throws -> Data {
    guard !path.utf8.contains(0) else { throw POSIXError(.EINVAL) }
    let descriptor = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | (followLinks ? 0 : O_NOFOLLOW))
    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    defer { try? handle.close() }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
        throw CocoaError(.fileReadNoSuchFile)
    }
    return try handle.read(upToCount: limit + 1) ?? Data()
}

enum LocalSnapshotReader {
    static func read(path: String) async throws -> ClusterSnapshot {
        let limit = HTTPStatusClient.maximumPayloadBytes
        let data: Data
        do { data = try readRegularFile(path, limit: limit) }
        catch { throw StatusFeedError.unreadableFile(path: path, reason: error.localizedDescription) }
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
        cpuNodes.sort(by: ClusterNode.nameOrder)

        let pending = SlurmParser.splitPendingJobs(jobs) { job in
            SlurmParser.queueKind(for: job) { cpuNames.contains($0) }
        }
        let cpuPending = hasCPUJobs ? SlurmParser.splitPendingJobs(cpuJobs) { _ in .cpu }.cpu : pending.cpu

        nodes.sort(by: ClusterNode.availabilityOrder)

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
            let used = usageReported ? integer(gres["used"]) : nil
            return (string(gres["type"]) ?? "GPU", total, used)
        }
        let resources: [(String, Int, Int?)]
        if !modernResources.isEmpty {
            resources = modernResources
        } else if let legacyTotal, legacyTotal > 0 {
            let used = usageReported ? integer(entry["gpus_used"]) : nil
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
            var resource = GPUHardwareProfile.resource(type, count: total, used: used)
            if let vram = measuredVRAM(type, profile: resource.profile, count: resources.count, devices: readings) {
                resource.vramGB = vram
            }
            return resource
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

    /// Only use device readings attributable to this GRES type. A single untyped
    /// resource can use homogeneous node readings; mixed nodes must match names.
    private static func measuredVRAM(
        _ type: String, profile: String, count: Int, devices: [GPUDeviceTelemetry]
    ) -> Double? {
        guard !devices.isEmpty else { return nil }
        let key = type.lowercased().filter { $0.isLetter || $0.isNumber }
        var first: Double?
        for device in devices {
            if key != "gpu" || count != 1 {
                let name = device.name.lowercased()
                guard (profile == "mig" || !name.contains("mig")),
                      name.filter({ $0.isLetter || $0.isNumber }).contains(key) else { continue }
            }
            guard let value = device.memoryTotalMiB, value.isFinite else { return nil }
            if let first {
                guard abs(value - first) < 1 else { return nil }
            } else {
                guard value > 0 else { return nil }
                first = value
            }
        }
        return first.map { $0 / 1024 }
    }

    static func enrichingVRAM(_ snapshot: ClusterSnapshot, with telemetry: GPUTelemetrySnapshot) -> ClusterSnapshot {
        var enriched = snapshot
        for (i, node) in snapshot.nodes.enumerated() {
            guard let devices = telemetry.nodes[node.name]?.devices else { continue }
            for (j, resource) in node.gres.enumerated() {
                if let value = measuredVRAM(resource.gpuType, profile: resource.profile, count: node.gres.count,
                                            devices: devices), value != resource.vramGB {
                    enriched.nodes[i].gres[j].vramGB = value
                }
            }
        }
        return enriched
    }

    private static func allocation(total: Any?, allocated: Any?, idle: Any? = nil) -> SchedulerAllocation? {
        .reported(total: integer(total), allocated: integer(allocated), idle: integer(idle))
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
        let remaining = ClusterJob.remaining(elapsed: elapsed, limit: limit)
        let nodes = (entry["nodes"] as? [Any])?.compactMap(string).joined(separator: ",")
            ?? string(entry["nodes"]) ?? ""

        let parsedGres = string(entry["gres"]).map(SlurmParser.parseJobGPURequests)
        let gpuRequests: [JobGPURequest]? = {
            if let parsedGres, !parsedGres.isEmpty { return parsedGres }
            return integer(entry["gpus"]).map { $0 > 0 ? [JobGPURequest(type: nil, count: $0)] : [] }
        }()

        return ClusterJob(
            id: id, user: string(entry["user"]) ?? "", name: string(entry["name"]) ?? "", state: state,
            elapsedSeconds: elapsed, limitSeconds: limit, remainingSeconds: remaining,
            nodeList: nodes, reason: string(entry["reason"]) ?? "", gpuRequests: gpuRequests,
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

    private static func integer(_ raw: Any?) -> Int? { jsonNumber(raw).flatMap(Int.init(exactly:)) }
}

/// JSON booleans bridge to NSNumber but are not measurements.
private func jsonNumber(_ raw: Any?) -> Double? {
    guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
    return number.doubleValue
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

enum GPUTelemetryError: LocalizedError, Sendable, Equatable {
    case missingFile(path: String)
    case unreadable(path: String, reason: String)
    case tooLarge(path: String, limitBytes: Int)
    case malformedJSON(reason: String)
    case unsupportedShape(reason: String)

    var errorDescription: String? {
        switch self {
        case let .missingFile(path): "No GPU telemetry file at \(path)."
        case let .unreadable(path, reason): "Could not read GPU telemetry at \(path): \(reason)"
        case let .tooLarge(path, bytes):
            "GPU telemetry file at \(path) exceeds the \(bytes / (1_024 * 1_024)) MiB read limit."
        case let .malformedJSON(reason): "GPU telemetry file is not valid JSON: \(reason)"
        case let .unsupportedShape(reason): "GPU telemetry file has an unsupported shape: \(reason)"
        }
    }
}

/// Reads an optional, user-selected local JSON telemetry file. It never launches a process,
/// opens a connection, or starts collection — it only decodes what some other tool already wrote.
enum GPUTelemetryReader {
    static let maximumPayloadBytes = 16 * 1_024 * 1_024
    private typealias Row = [String: Any]

    static func resolvedPath(_ configured: String) -> String {
        (ClusterIdentity.trimmed(configured) as NSString).expandingTildeInPath
    }

    static func read(path: String) async throws -> GPUTelemetrySnapshot {
        try Task.checkCancellation()
        let source = resolvedPath(path)
        let limit = maximumPayloadBytes
        let data: Data
        do {
            data = try readRegularFile(source, limit: limit, followLinks: true)
        } catch let error as POSIXError where error.code == .ENOENT {
            throw GPUTelemetryError.missingFile(path: source)
        } catch {
            throw GPUTelemetryError.unreadable(path: source, reason: error.localizedDescription)
        }
        guard data.count <= limit else { throw GPUTelemetryError.tooLarge(path: source, limitBytes: limit) }
        try Task.checkCancellation()
        return try snapshot(from: data, sourcePath: source)
    }

    static func snapshot(from data: Data, sourcePath: String?) throws -> GPUTelemetrySnapshot {
        let root: Any
        do { root = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) }
        catch { throw GPUTelemetryError.malformedJSON(reason: error.localizedDescription) }
        return try snapshot(from: root, sourcePath: sourcePath)
    }

    static func snapshot(from root: Any, sourcePath: String?) throws -> GPUTelemetrySnapshot {
        guard let row = root as? Row else {
            throw GPUTelemetryError.unsupportedShape(reason: "expected a JSON object at the document root")
        }
        // Ledger with no poll, projected sample list, or a single sample.
        let samples: [Any]
        if let ledger = row["telemetry"] as? Row {
            let poll = ledger["last_poll"] as? Row
            let result = poll?["result"] as? Row
            samples = result?["samples"] as? [Any] ?? []
        } else if let list = row["samples"] as? [Any] {
            samples = list
        } else if row["nodes"] is [Any] {
            samples = [row]
        } else {
            let keys = row.keys.sorted().prefix(8).joined(separator: ", ")
            throw GPUTelemetryError.unsupportedShape(
                reason: "no telemetry samples found (top-level keys: \(keys.isEmpty ? "none" : keys))"
            )
        }

        // Keep the last row when timestamps are unavailable, without inventing freshness.
        var latest: Row = [:]
        var sampledAt: Date?
        for case let sample as Row in samples {
            let timestamp = ISO8601Parsing.date(sample["timestamp"])
            if let sampledAt, timestamp.map({ $0 >= sampledAt }) != true { continue }
            (latest, sampledAt) = (sample, timestamp)
        }
        return GPUTelemetrySnapshot(sampledAt: sampledAt, nodes: nodes(from: latest), sourcePath: sourcePath)
    }

    private static func nodes(from sample: Row) -> [String: GPUNodeTelemetry] {
        var result: [String: GPUNodeTelemetry] = [:]
        var seen: [String: Set<Int>] = [:]
        for case let row as Row in sample["nodes"] as? [Any] ?? [] {
            let name = ClusterIdentity.trimmed(row["node"] as? String ?? "")
            guard !name.isEmpty else { continue }
            if result[name] == nil { result[name] = GPUNodeTelemetry(name: name, devices: []) }
            for case let device as Row in row["gpus"] as? [Any] ?? [] {
                let index = jsonNumber(device["index"]).flatMap(Int.init(exactly:)).flatMap { $0 >= 0 ? $0 : nil }
                // Repeated indexed devices represent the same physical GPU.
                if let index, !seen[name, default: []].insert(index).inserted { continue }
                func metric(_ field: String, valid: (Double) -> Bool = { $0 >= 0 }) -> Double? {
                    jsonNumber(device[field]).flatMap { $0.isFinite && valid($0) ? $0 : nil }
                }
                result[name]?.devices.append(GPUDeviceTelemetry(
                    index: index, name: ClusterIdentity.trimmed(device["name"] as? String ?? ""),
                    utilizationPercent: metric("utilization_percent") { (0...100).contains($0) },
                    memoryUsedMiB: metric("memory_used_mib"), memoryTotalMiB: metric("memory_total_mib"),
                    powerDrawWatts: metric("power_draw_watts"),
                    temperatureCelsius: metric("temperature_celsius") { $0 > -273.15 }
                ))
            }
        }
        return result
    }
}

/// Defaults keys shared by the store and Settings. The optional feed is bound to a host so a
/// snapshot from one cluster is never attributed to another.
enum GPUTelemetrySettings {
    static let pathKey = "gpuTelemetryPath"
    static let hostKey = "gpuTelemetryHost"
    static let defaultHost = ""
}


enum ClusterSnapshotCache {
    private static let version = 2
    private static let maximumBytes = 16 * 1_024 * 1_024

    static var defaultURL: URL {
        URL.cachesDirectory
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "edu.colby.gpu-cluster.community", isDirectory: true)
            .appendingPathComponent("last-snapshot.json")
    }

    private struct Envelope: Codable {
        let version: Int
        let source: String
        let snapshot: ClusterSnapshot
        let fromHub: Bool?
    }

    static func load(from url: URL, source: ClusterSource) -> ClusterSnapshot? {
        loadRecord(from: url, source: source)?.snapshot
    }

    static func loadRecord(from url: URL, source: ClusterSource) -> (snapshot: ClusterSnapshot, fromHub: Bool)? {
        guard let data = try? readRegularFile(url.path, limit: maximumBytes), data.count <= maximumBytes,
              let entry = try? JSONDecoder().decode(Envelope.self, from: data),
              entry.version == version, entry.source == source.identity,
              isGood(entry.snapshot) else { return nil }
        return (entry.snapshot, entry.fromHub == true)
    }

    static func save(_ snapshot: ClusterSnapshot, to url: URL, source: ClusterSource, fromHub: Bool = false) {
        guard isGood(snapshot) else { return }
        let entry = Envelope(version: version, source: source.identity, snapshot: snapshot, fromHub: fromHub ? true : nil)
        guard let data = try? JSONEncoder().encode(entry), data.count <= maximumBytes else { return }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try data.write(to: url, options: .atomic)
        } catch {
            // The cache is best-effort; a write failure must not hide a live observation.
        }
    }

    private static func isGood(_ snapshot: ClusterSnapshot) -> Bool {
        guard !snapshot.hasMissingHubSchedulerData, snapshot.generatedAt.timeIntervalSinceReferenceDate.isFinite else {
            return false
        }
        var nodeNames = Set<String>()
        var total = 0
        for node in snapshot.nodes {
            guard node.kind == .gpu, !node.name.isEmpty,
                  nodeNames.insert(node.name).inserted, !node.gres.isEmpty else { return false }
            for resource in node.gres {
                guard resource.count >= 0 else { return false }
                if let used = resource.used, !(0...resource.count).contains(used) { return false }
                let (sum, overflow) = total.addingReportingOverflow(resource.count)
                guard !overflow else { return false }
                total = sum
            }
        }
        for node in snapshot.cpuNodes {
            guard node.kind == .cpu, !node.name.isEmpty,
                  nodeNames.insert(node.name).inserted, node.gres.isEmpty else { return false }
        }
        return true
    }
}


/// Decodes the HTML node-status table Colby HPC publishes at
/// `https://hpc.colby.edu/public/gpu.html` into the app's snapshot model.
///
/// The page is a single `<table>` with one row per node:
/// `Node ID | State | Total Resources | Allocated GPUs`, where both resource
/// cells read `TYPE:COUNT` (comma-separated when a node has several types),
/// plus a `Last Updated: yyyy-MM-dd HH:mm:ss TZ` stamp in Colby's local time.
/// It publishes no jobs, queue, or reservations, so those stay empty.
enum HTMLStatusPageMapper {
    /// True when the body looks like an HTML page rather than a JSON document.
    static func looksLikeHTML(_ data: Data) -> Bool {
        guard let first = data.first(where: { !Character(UnicodeScalar($0)).isWhitespace }) else {
            return false
        }
        return first == UInt8(ascii: "<")
    }

    static func snapshot(from data: Data, now: Date = Date()) throws -> ClusterSnapshot {
        guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw StatusFeedError.unreadableHTML
        }
        guard let body = firstMatch(#"<tbody[^>]*>(.*?)</tbody>"#, in: html) else {
            throw StatusFeedError.unreadableHTML
        }

        var nodes: [ClusterNode] = []
        for row in allMatches(#"<tr[^>]*>(.*?)</tr>"#, in: body) {
            let cells = allMatches(#"<td[^>]*>(.*?)</td>"#, in: row).map(plainText)
            guard cells.count >= 4, !cells[0].isEmpty,
                  let node = node(name: cells[0], state: cells[1], total: cells[2], allocated: cells[3])
            else { continue }
            nodes.append(node)
        }

        nodes.sort(by: ClusterNode.availabilityOrder)
        let generatedAt = lastUpdated(in: html) ?? now
        return ClusterSnapshot(generatedAt: generatedAt, nodes: nodes, pending: [], queuePublished: false)
    }

    private static func node(name: String, state rawState: String, total: String, allocated: String) -> ClusterNode? {
        let totals = resources(total)
        guard !totals.isEmpty else { return nil }
        let used = Dictionary(resources(allocated).map { ($0.type.lowercased(), $0.count) }, uniquingKeysWith: +)
        let gres = totals.map { GPUHardwareProfile.resource($0.type, count: $0.count, used: used[$0.type.lowercased()] ?? 0) }
        let state = StatusFeedMapper.baseState(rawState)
        let (status, label) = StatusFeedMapper.statusAndLabel(forFeedState: rawState, reason: nil)
        return ClusterNode(name: name, gres: gres, state: state, status: status, stateLabel: label, jobs: [])
    }

    /// `A100:2` or `A100:2,L4:1` → `[(A100, 2), (L4, 1)]`. Entries without a
    /// numeric count are dropped rather than guessed.
    private static func resources(_ cell: String) -> [(type: String, count: Int)] {
        cell.split(separator: ",").compactMap { part in
            let fields = part.split(separator: ":").map { $0.trimmingCharacters(in: .whitespaces) }
            guard fields.count >= 2, !fields[0].isEmpty, let count = Int(fields[fields.count - 1]) else {
                return nil
            }
            return (fields[0..<(fields.count - 1)].joined(separator: ":"), count)
        }
    }

    /// The stamp is Colby wall-clock time with a zone abbreviation (EDT/EST).
    /// The abbreviation is dropped and the time read in America/New_York, which
    /// resolves daylight saving the same way the publisher did.
    private static func lastUpdated(in html: String) -> Date? {
        guard let stamp = firstMatch(#"Last Updated:\s*(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})"#, in: html) else {
            return nil
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "America/New_York")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.date(from: stamp)
    }

    private static func plainText(_ fragment: String) -> String {
        let stripped = fragment.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        return stripped
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        allMatches(pattern, in: text).first
    }

    private static func allMatches(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(
            pattern: pattern,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard match.numberOfRanges > 1, let captured = Range(match.range(at: 1), in: text) else { return nil }
            return String(text[captured])
        }
    }
}


enum SlurmParser {
    static let sinfoMarker = "===SINFO==="
    static let squeueMarker = "===SQUEUE==="
    static let allNodesMarker = "===SINFO_ALL==="
    static let allJobsMarker = "===SQUEUE_ALL==="
    static let rcMarker = "===RC==="
    static let telemetryMarker = "===TELEMETRY==="
    static let reservationsMarker = "===RESERVATIONS==="
    static let telemetryEndMarker = "===END_TELEMETRY==="
    static let maximumTelemetryBytes = 256 * 1_024

    static func parseDuration(_ text: String) -> Int? {
        let parts = ClusterIdentity.trimmed(text).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard let time = parts.last, let days = parts.count == 2 ? Int(parts[0]) : 0, days >= 0 else { return nil }
        let clock = time.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(clock.count) else { return nil }
        var seconds = 0
        for part in clock {
            guard let amount = Int(part), amount >= 0, seconds <= (Int.max - amount) / 60 else { return nil }
            seconds = seconds * 60 + amount
        }
        guard days <= (Int.max - seconds) / 86_400 else { return nil }
        return days * 86_400 + seconds
    }

    private static func splitSections(_ raw: String) throws -> (
        sinfo: ArraySlice<Substring>, squeue: ArraySlice<Substring>,
        allPartitions: Bool, trailer: ArraySlice<Substring>
    ) {
        let lines = raw.split(whereSeparator: \.isNewline)
        guard let sinfoIndex = lines.firstIndex(where: {
            let marker = $0.trimmingCharacters(in: .whitespaces)
            return marker == sinfoMarker || marker == allNodesMarker
        }) else {
            throw ClusterClientError.invalidResponse("The cluster returned no SLURM data.")
        }
        let allPartitions = lines[sinfoIndex].trimmingCharacters(in: .whitespaces) == allNodesMarker
        let jobsMarker = allPartitions ? allJobsMarker : squeueMarker
        guard let squeueIndex = lines.suffix(from: sinfoIndex + 1).firstIndex(where: {
            $0.trimmingCharacters(in: .whitespaces) == jobsMarker
        }) else {
            throw ClusterClientError.invalidResponse("The cluster returned no SLURM data.")
        }
        guard let rcIndex = lines.suffix(from: squeueIndex + 1).firstIndex(where: {
            $0.trimmingCharacters(in: .whitespaces).hasPrefix(rcMarker)
        }) else {
            throw ClusterClientError.invalidResponse("Truncated cluster response.")
        }
        let rcFields = lines[rcIndex].split(whereSeparator: \.isWhitespace)
        guard rcFields.count == 3, rcFields[0] == rcMarker,
              let sinfoRC = Int32(rcFields[1]), let squeueRC = Int32(rcFields[2])
        else {
            throw ClusterClientError.invalidResponse("Truncated cluster response.")
        }
        let sinfo = lines[(sinfoIndex + 1)..<squeueIndex]
        let squeue = lines[(squeueIndex + 1)..<rcIndex]
        for (command, code, output) in [("sinfo", sinfoRC, sinfo), ("squeue", squeueRC, squeue)] where code != 0 {
            throw ClusterClientError.invalidResponse("\(command) failed (exit \(code)): \(output.joined(separator: "\n").prefix(200))")
        }
        return (sinfo, squeue, allPartitions, lines.suffix(from: rcIndex + 1))
    }

    static func parseSnapshot(
        _ raw: String, now: Date = .now, readTelemetry: Bool = true
    ) throws -> ClusterSnapshot {
        let sections = try splitSections(raw)
        let rawNodes = parseNodes(sections.sinfo, allPartitions: sections.allPartitions)
        var nodesByName: [String: ClusterNode] = [:]
        for var node in rawNodes {
            if let previous = nodesByName[node.name] {
                let partitions = previous.partitions + node.partitions.filter { !previous.partitions.contains($0) }
                if previous.kind == .gpu || node.kind == previous.kind { node = previous }
                node.partitions = partitions
            }
            nodesByName[node.name] = node
        }
        guard !nodesByName.isEmpty else {
            let message = sections.allPartitions ? "SLURM returned no compute nodes."
                : "SLURM returned no GPU nodes for partition gpu."
            throw ClusterClientError.invalidResponse(message)
        }

        let jobs = parseJobs(sections.squeue, allPartitions: sections.allPartitions)
        let running = runningJobsByNode(jobs) { job, name in
            if nodesByName[name]?.kind == .cpu, job.gpuRequests?.isEmpty == true {
                return true
            }
            return nodesByName[name]?.kind == job.queueKind
        }
        var nodes: [ClusterNode] = []
        var cpuNodes: [ClusterNode] = []
        for var node in nodesByName.values {
            node.jobs = running[node.name] ?? []
            if node.kind == .cpu {
                cpuNodes.append(node)
            } else {
                nodes.append(node)
            }
        }
        let pending = splitPendingJobs(jobs) { job in
            queueKind(for: job) { nodesByName[$0]?.kind == .cpu }
        }
        cpuNodes.sort(by: ClusterNode.nameOrder)

        nodes.sort(by: ClusterNode.availabilityOrder)
        let reservationStart = sections.trailer.firstIndex(of: Substring(reservationsMarker))
        let telemetryLines = sections.trailer.prefix(upTo: reservationStart ?? sections.trailer.endIndex)
        let telemetry = readTelemetry ? decodeTelemetry(telemetryLines, nodes: nodes) : nil
        return ClusterSnapshot(
            generatedAt: now, nodes: nodes, pending: pending.gpu,
            telemetry: telemetry, cpuNodes: cpuNodes, cpuPending: pending.cpu,
            reservationNodes: reservationStart.map { parseReservationNodes(sections.trailer.suffix(from: $0 + 1)) }
        )
    }

    static func splitPendingJobs(
        _ jobs: [ClusterJob], classify: (ClusterJob) -> NodeComputeKind
    ) -> (gpu: [PendingJob], cpu: [PendingJob]) {
        var gpu: [PendingJob] = []
        var cpu: [PendingJob] = []
        for job in jobs where job.state == "PENDING" {
            if classify(job) == .cpu {
                cpu.append(job.pendingJob)
            } else {
                gpu.append(job.pendingJob)
            }
        }
        func ordered(_ lhs: PendingJob, _ rhs: PendingJob) -> Bool {
            lhs.id.localizedStandardCompare(rhs.id) == .orderedAscending
        }
        gpu.sort(by: ordered)
        cpu.sort(by: ordered)
        return (gpu, cpu)
    }

    private static func parseReservationNodes(_ lines: ArraySlice<Substring>) -> [String: Set<String>] {
        var reservations: [String: Set<String>] = [:]
        for line in lines where line.hasPrefix("ReservationName=") {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard let name = fields.first?.dropFirst("ReservationName=".count), !name.isEmpty,
                  let nodes = fields.first(where: { $0.hasPrefix("Nodes=") }) else { continue }
            reservations[String(name), default: []].formUnion(expandNodeList(String(nodes.dropFirst("Nodes=".count))))
        }
        return reservations
    }

    /// A reported zero-GPU job bound to a CPU host is CPU work, even
    /// when the row still lists a GPU partition as a candidate.
    static func queueKind(for job: ClusterJob, isCPUNode: (String) -> Bool) -> NodeComputeKind {
        if job.gpuRequests?.isEmpty == true, expandNodeList(job.nodeList).contains(where: isCPUNode) {
            return .cpu
        }
        return job.queueKind
    }

    static func runningJobsByNode(
        _ jobs: [ClusterJob], include: (ClusterJob, String) -> Bool
    ) -> [String: [ClusterJob]] {
        var running: [String: [ClusterJob]] = [:]
        for job in jobs where job.holdsAllocation {
            for name in expandNodeList(job.nodeList) where include(job, name) {
                running[name, default: []].append(job)
            }
        }
        return running
    }

    private static func decodeTelemetry(
        _ trailer: ArraySlice<Substring>, nodes: [ClusterNode]
    ) -> GPUTelemetrySnapshot? {
        // Base64 separates file bytes from scheduler control lines. The closing marker
        // is written only after the complete payload, even if a prefix is valid JSON.
        let start = trailer.startIndex
        guard trailer.count == 3, trailer[start] == telemetryMarker, trailer[start + 2] == telemetryEndMarker
        else { return nil }
        let encoded = trailer[start + 1]
        guard encoded.utf8.count <= ((maximumTelemetryBytes + 2) / 3) * 4,
              let payload = Data(base64Encoded: String(encoded)), payload.count <= maximumTelemetryBytes,
              let telemetry = try? GPUTelemetryReader.snapshot(
                from: payload, sourcePath: "SSH · /tmp/mleh-cache-<uid>/telemetry-latest.json"
              ), telemetry.sampledAt != nil,
              nodes.contains(where: { telemetry.nodes[$0.name]?.devices.contains(where: \.hasReading) == true })
        else { return nil }
        return telemetry
    }

    static func parseNodes(_ text: String, allPartitions: Bool = false) -> [ClusterNode] {
        parseNodes(text.split(whereSeparator: \.isNewline)[...], allPartitions: allPartitions)
    }

    private static func parseNodes(_ lines: ArraySlice<Substring>, allPartitions: Bool) -> [ClusterNode] {
        lines.compactMap { line in
            let fields = line.split(separator: "|", maxSplits: 8, omittingEmptySubsequences: false)
            guard fields.count >= (allPartitions ? 8 : 3) else { return nil }
            let nodeName = fields[0].trimmingCharacters(in: .whitespaces)
            guard !nodeName.isEmpty else { return nil }
            let rawState = fields[1].trimmingCharacters(in: .whitespaces)
            // The SSH contract classifies compact Slurm states by their base value.
            let state = rawState.trimmingCharacters(in: Self.stateFlagCharacters).lowercased()
            let totals = parseGRES(fields[2])
            let usedByType = fields.count >= 4 ? parseGRES(fields[3]) : nil
            let gres = totals.compactMap { type, resource -> GPUResource? in
                // Legacy GPU blocks retain reported zero-count resource rows.
                guard !allPartitions || resource.count > 0 else { return nil }
                let count = resource.count
                let used: Int
                if let usedByType {
                    if let exact = usedByType[type]?.count {
                        used = exact
                    } else if totals.count == 1 {
                        // A single resource can reconcile typed and untyped counts.
                        used = type == nil
                            ? usedByType.values.reduce(0) { $0 + $1.count }
                            : usedByType[nil]?.count ?? 0
                    } else {
                        used = 0
                    }
                } else {
                    used = state == "idle" ? 0 : count
                }
                return GPUHardwareProfile.resource(resource.type ?? "GPU", count: count, used: used)
            }
            .sorted(by: GPUResource.primaryFirst)
            let partitions = allPartitions ? partitionNames(fields[7]) : []
            guard !gres.isEmpty || partitions.contains(where: { !$0.lowercased().contains("gpu") }) else {
                return nil
            }
            let kind: NodeComputeKind = gres.isEmpty ? .cpu : .gpu

            let statusAndLabel: (NodeStatus, String) = switch state {
            case _ where kind == .cpu && rawState.hasSuffix("*"): (.drain, "Not responding")
            case "idle": (.idle, "Idle")
            case "mix", "mixed": (.partial, "Partial")
            case "alloc", "allocated": (.busy, "Allocated")
            case "comp", "completing": (.busy, "Completing")
            case "drain", "drng", "drned", "draining", "drained", "resv", "reserved",
                 "down", "maint", "boot", "reboot", "fail", "failing": (.drain, state.capitalized)
            default:
                (.unknown, allPartitions && fields.count >= 9 && !fields[8].trimmingCharacters(in: .whitespaces).isEmpty
                    ? fields[8].trimmingCharacters(in: .whitespaces) : state.isEmpty ? "Unknown" : state.capitalized)
            }
            let cpu = fields.count >= 5 ? cpuAllocation(fields[4]) : nil
            let memory = fields.count >= 6
                ? allocation(total: fields[5], allocated: fields.count >= 7 ? fields[6] : "")
                : nil
            return ClusterNode(
                name: nodeName, gres: gres, state: state, status: statusAndLabel.0, stateLabel: statusAndLabel.1,
                jobs: [], cpu: cpu, memoryMB: memory, kind: kind, partitions: partitions
            )
        }
    }

    static func partitionNames(_ text: Substring) -> [String] {
        text.split(separator: ",").compactMap {
            let name = $0.trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "*"))
            return name.isEmpty || name == "(null)" || name == "N/A" ? nil : name
        }
    }

    private static func cpuAllocation(_ text: Substring) -> SchedulerAllocation? {
        // CPUsState is allocated/idle/other/total. Other cores are not free.
        let fields = text.split(separator: "/", omittingEmptySubsequences: false)
        guard fields.count == 4 else { return nil }
        return allocation(total: fields[3], allocated: fields[0], idle: fields[1])
    }

    private static func allocation(total: Substring, allocated: Substring, idle: Substring = "") -> SchedulerAllocation? {
        func number(_ field: Substring) -> Int? { Int(field.trimmingCharacters(in: .whitespaces)) }
        return .reported(total: number(total), allocated: number(allocated), idle: number(idle))
    }

    static let stateFlagCharacters = CharacterSet(charactersIn: "*~#%!@^-$+")

    /// Slurm uses `gpu[:type]:count` for node GRES and may prefix it with
    /// `gres/` for per-node job requests. Socket/IDX annotations can contain commas.
    private static func parseGRES(_ text: Substring) -> [String?: JobGPURequest] {
        var resources: [String?: JobGPURequest] = [:]
        for entry in commaFields(text, open: "(", close: ")") {
            let fields = entry.prefix { $0 != "(" }.split(separator: ":", omittingEmptySubsequences: false)
            guard (2...3).contains(fields.count), let last = fields.last,
                  let count = Int(last.trimmingCharacters(in: .whitespaces)), count >= 0 else { continue }
            let resource = fields[0].trimmingCharacters(in: .whitespaces).lowercased()
            guard resource == "gpu" || resource == "gres/gpu" else { continue }
            let name = fields.count == 3 ? fields[1].trimmingCharacters(in: .whitespaces) : ""
            let type = name.isEmpty ? nil : name
            let key = type?.lowercased()
            let previous = resources[key]
            let (total, overflow) = (previous?.count ?? 0).addingReportingOverflow(count)
            guard !overflow else { continue }
            resources[key] = JobGPURequest(type: previous?.type ?? type, count: total)
        }
        return resources
    }

    static func parseJobGPURequests(_ text: String) -> [JobGPURequest] {
        parseGRES(text[...]).values.filter { $0.count > 0 }.sorted { ($0.type ?? "") < ($1.type ?? "") }
    }

    static func parseJobs(_ text: String, allPartitions: Bool = false) -> [ClusterJob] {
        parseJobs(text.split(whereSeparator: \.isNewline)[...], allPartitions: allPartitions)
    }

    private static func parseJobs(_ lines: ArraySlice<Substring>, allPartitions: Bool) -> [ClusterJob] {
        lines.compactMap { line in
            let fields = line.split(separator: "|", omittingEmptySubsequences: false)
            guard fields.count >= (allPartitions ? 12 : 9) else { return nil }
            let id = fields[0].trimmingCharacters(in: .whitespaces)
            guard !id.isEmpty else { return nil }
            let elapsed = parseDuration(String(fields[4]))
            let limit = parseDuration(String(fields[5]))
            let remaining = ClusterJob.remaining(elapsed: elapsed, limit: limit)
            // Older SSH captures put `%D` (node count) in this slot, not `%b`.
            let gres = (allPartitions || fields.count == 9 ? fields[6] : fields[fields.count - 1])
                .trimmingCharacters(in: .whitespaces)
            let gpuRequests = Int(gres) == nil ? parseJobGPURequests(gres) : nil
            let partitions = allPartitions ? partitionNames(fields[9]) : []
            let cpus = allPartitions ? Int(fields[10].trimmingCharacters(in: .whitespaces)).flatMap {
                $0 >= 0 ? $0 : nil
            } : nil
            func optionalField(_ index: Int) -> String? {
                guard allPartitions, fields.indices.contains(index) else { return nil }
                let value = fields[index].trimmingCharacters(in: .whitespaces)
                return value.isEmpty || value == "(null)" || value == "N/A" ? nil : value
            }
            return ClusterJob(
                id: id,
                user: fields[1].trimmingCharacters(in: .whitespaces),
                name: fields[2].trimmingCharacters(in: .whitespaces),
                state: fields[3].trimmingCharacters(in: .whitespaces),
                elapsedSeconds: elapsed, limitSeconds: limit, remainingSeconds: remaining,
                nodeList: fields[7].trimmingCharacters(in: .whitespaces),
                reason: fields[8].trimmingCharacters(in: CharacterSet(charactersIn: " ()")),
                gpuRequests: gpuRequests,
                partition: partitions.isEmpty ? nil : partitions.joined(separator: ","),
                cpus: cpus,
                memoryMB: allPartitions ? memoryRequestMB(fields[11], cpus: cpus) : nil,
                dependency: optionalField(12),
                reservation: optionalField(13)
            )
        }
    }

    /// `%m` reports minimum memory with a binary unit and optional per-CPU
    /// (`c`) or per-node (`n`) qualifier. Normalize to MB.
    private static func memoryRequestMB(_ field: Substring, cpus: Int?) -> Int? {
        var text = field.trimmingCharacters(in: .whitespaces)[...]
        let perCPU = text.last == "c"
        if perCPU || text.last == "n" { text = text.dropLast() }
        let factor: Double
        switch text.last {
        case "K", "k": factor = 1.0 / 1_024; text = text.dropLast()
        case "M", "m": factor = 1; text = text.dropLast()
        case "G", "g": factor = 1_024; text = text.dropLast()
        case "T", "t": factor = 1_048_576; text = text.dropLast()
        default: factor = 1
        }
        guard let amount = Double(text), amount >= 0, let multiplier = perCPU ? cpus : 1 else { return nil }
        return Int(exactly: (amount * factor * Double(multiplier)).rounded(.up))
    }

    static func expandNodeList(_ raw: String) -> Set<String> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "(null)", trimmed.uppercased() != "N/A" else { return [] }

        // A compact hostlist can expand far beyond the transport's byte budget.
        var budget = 16_384
        var bytesLeft = 4 * 1_024 * 1_024
        var names = Set<String>()
        for rawGroup in commaFields(trimmed[...], open: "[", close: "]") {
            let group = rawGroup.trimmingCharacters(in: .whitespaces)
            guard let open = group.firstIndex(of: "["), let close = group.lastIndex(of: "]"), open < close else {
                bytesLeft -= group.utf8.count
                guard budget > 0, bytesLeft >= 0 else { return [] }
                budget -= 1
                names.insert(group)
                continue
            }
            let prefix = String(group[..<open])
            let prefixBytes = prefix.utf8.count
            for component in group[group.index(after: open)..<close].split(separator: ",") {
                guard budget > 0 else { return [] }
                let bounds = component.split(separator: "-", maxSplits: 1)
                guard bounds.count == 2, let start = Int(bounds[0]), let end = Int(bounds[1]), start >= 0, end >= 0 else {
                    bytesLeft -= prefixBytes + component.utf8.count
                    guard bytesLeft >= 0 else { return [] }
                    budget -= 1
                    names.insert(prefix + component)
                    continue
                }
                let (low, high) = (min(start, end), max(start, end))
                guard high - low < budget else { return [] }
                let size = high - low + 1
                let width = max(bounds[0].count, bounds[1].count)
                guard prefixBytes + width <= bytesLeft / size else { return [] }
                bytesLeft -= size * (prefixBytes + width)
                budget -= size
                for index in low...high {
                    let digits = String(index)
                    names.insert(prefix + String(repeating: "0", count: max(0, width - digits.count)) + digits)
                }
            }
        }
        return names
    }

    private static func commaFields(_ text: Substring, open: Character, close: Character) -> [Substring] {
        var depth = 0
        return text.split { character in
            if character == open { depth += 1 }
            if character == close { depth = max(0, depth - 1) }
            return character == "," && depth == 0
        }
    }
}
