import Darwin
import Foundation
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
    var sshHost: String? { if case let .ssh(host, _) = self { ClusterIdentity.trimmed(host) } else { nil } }
    var statusPageURL: String? { if case let .statusPage(url) = self { ClusterIdentity.trimmed(url) } else { nil } }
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
    var usesSSH: Bool { if case .ssh = self { true } else { false } }
    var usesLocalSnapshot: Bool { if case .localSnapshotFile = self { true } else { false } }
    var identity: String {
        switch self {
        case .ssh: "ssh:\(sshHost!)"
        case .statusPage: "http:\(statusPageURL!)"
        case .localSnapshotFile: "file:\(localSnapshotPath!)"
        case .hubSocket: "hub:\(HubSocketClient.resolvedPath(hubSocketPath!))"
        }
    }
    var isConfigured: Bool { configurationError == nil }
    var displayName: String {
        switch self {
        case .ssh: configuredPath(sshHost!, fallback: "no SSH host")
        case .statusPage: HTTPStatusClient.url(from: statusPageURL!)?.host ?? "no status page"
        case .localSnapshotFile: URL(fileURLWithPath: localSnapshotPath!).lastPathComponent
        case .hubSocket: "local hub"
        }
    }
    var configurationError: String? {
        switch self {
        case let .ssh(host, _) where ClusterIdentity.trimmed(host).isEmpty:
            "No SSH host configured — set one in Settings."
        case let .statusPage(url) where HTTPStatusClient.url(from: url) == nil:
            "No status page URL configured — set one in Settings."
        default: nil
        }
    }
}
private func configuredPath(_ raw: String, fallback: String) -> String {
    let path = ClusterIdentity.trimmed(raw)
    return path.isEmpty ? fallback : path
}
enum ClusterSourceResolution {
    static func source(
        kind: String, url: String, host: String, localPath: String = ClusterSourceDefaults.localSnapshotPath,
        privateMux: Bool = false, hubPath: String = ClusterSourceDefaults.hubSocketPath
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
enum GPUHardwareProfile {
    static func lookup(_ gpuType: String) -> (profile: String, vramGB: Double) {
        let upper = gpuType.uppercased()
        if let match = gpuType.lowercased().firstMatch(of: #/(?:^|[_\-/])\d+g\.?(\d+)gb(?:[.+-][a-z0-9]+)*$/#),
           let slice = Double(match.1), slice > 0 { return ("mig", slice) }
        return known.first { upper.contains($0.marker) }.map { ($0.profile, $0.vramGB) } ?? (gpuType.lowercased(), 0)
    }
    private static let known: [(marker: String, profile: String, vramGB: Double)] = [
        ("MIG", "mig", 0), ("H200", "h200", 141), ("RTX", "rtxpro6000", 96), ("A100", "a100", 80), ("L40S", "l40s", 48), ("L4", "l4", 24),
    ]
    fileprivate static func resource(_ type: String, count: Int, used: Int?) -> GPUResource {
        let hardware = lookup(type), count = max(0, count)
        return GPUResource(gpuType: type, profile: hardware.profile, vramGB: hardware.vramGB,
                           count: count, used: used.map { min(count, max(0, $0)) })
    }
}
enum ClusterSourceDefaults {
    static let statusPageURL = "https://hpc.colby.edu/public/gpu.html"
    static let localSnapshotPath = "~/.local/state/ml-experiment-harness/cluster-status.json"
    static let hubSocketPath = "~/Library/Caches/ml-experiment-harness/mleh.sock"
}
enum StatusFeedError: LocalizedError, Sendable, Equatable {
    case invalidURL(String)
    case badStatus(Int)
    case nonHTTPResponse, payloadTooLarge
    case unreadableFile(path: String, reason: String)
    case invalidSnapshot, emptyBody
    case malformedJSON(reason: String)
    case unsupportedRoot
    case unsupportedSchema(String?)
    case unreadableHTML
    var errorDescription: String? {
        switch self {
        case let .invalidURL(url): "Not a usable status page URL: \(url)"
        case let .badStatus(code): "Status page returned HTTP \(code)."
        case .nonHTTPResponse: "Status page did not return an HTTP response."
        case .payloadTooLarge: "Status feed exceeds the \(HTTPStatusClient.maximumPayloadBytes / 1_024 / 1_024) MiB read limit."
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
struct HTTPStatusClient: Sendable {
    static let defaultTimeout: TimeInterval = 25
    static let maximumPayloadBytes = 8 * 1_024 * 1_024
    private let session: URLSession?
    private let now: @Sendable () -> Date
    init(session: URLSession? = nil, now: @escaping @Sendable () -> Date = { Date.now }) {
        (self.session, self.now) = (session, now)
    }
    static func url(from raw: String) -> URL? {
        let url = URL(string: ClusterIdentity.trimmed(raw))
        guard let url, let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = url.host, !host.isEmpty else { return nil }
        return url
    }
    func fetch(urlString: String) async throws -> ClusterSnapshot {
        guard let url = Self.url(from: urlString) else { throw StatusFeedError.invalidURL(ClusterIdentity.trimmed(urlString)) }
        var request = URLRequest(url: url)
        request.timeoutInterval = Self.defaultTimeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json, text/html;q=0.9", forHTTPHeaderField: "Accept")
        // Do not reuse a connection across sleep, VPN changes or successive polls.
        let session = self.session ?? URLSession(configuration: .ephemeral)
        defer { if self.session == nil { session.invalidateAndCancel() } }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw StatusFeedError.nonHTTPResponse }
        if !(200..<300).contains(http.statusCode) { throw StatusFeedError.badStatus(http.statusCode) }
        guard !data.isEmpty else { throw StatusFeedError.emptyBody }
        guard data.count <= Self.maximumPayloadBytes else { throw StatusFeedError.payloadTooLarge }
        if HTMLStatusPageMapper.looksLikeHTML(data) { return try HTMLStatusPageMapper.snapshot(from: data, now: now()) }
        return try StatusFeedMapper.snapshot(from: data, now: now())
    }
}
private func readRegularFile(_ path: String, limit: Int, followLinks: Bool = false) throws -> Data {
    guard !path.utf8.contains(0) else { throw POSIXError(.EINVAL) }
    let descriptor = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | (followLinks ? 0 : O_NOFOLLOW))
    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    defer { try? handle.close() }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { throw CocoaError(.fileReadNoSuchFile) }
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
enum StatusFeedMapper {
    static let supportedSchema = "colby-gpu-status/1"
    static func snapshot(from data: Data, now: Date = Date.now, localPath: String? = nil, inferStaleLeases: Bool = false) throws -> ClusterSnapshot {
        let json: Any
        do { json = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) }
        catch { throw StatusFeedError.malformedJSON(reason: error.localizedDescription) }
        guard let document = json as? [String: Any] else { throw StatusFeedError.unsupportedRoot }
        let schema = document["schema"] as? String
        guard schema == supportedSchema else { throw StatusFeedError.unsupportedSchema(schema) }
        let timestamp = ISO8601Parsing.date(document["generated_at"])
        let jobs = document["jobs"] as? [Any], cpuJobs = document["cpu_jobs"] as? [Any]
        if localPath != nil, timestamp == nil || (document["nodes"] == nil && document["cpu_nodes"] == nil) {
            throw StatusFeedError.invalidSnapshot
        }
        let telemetry: GPUTelemetrySnapshot?
        if let payload = document["mleh_telemetry"], !(payload is NSNull) {
            do { telemetry = try GPUTelemetryReader.snapshot(from: payload, sourcePath: localPath) }
            catch { telemetry = .init(readError: error.localizedDescription, sourcePath: localPath) }
        } else { telemetry = nil }
        let incomplete = (document["incomplete"] as? [Any] ?? []).compactMap(string)
        let coverage = document["coverage"].map { ($0 as? [String: Any] ?? [:]).compactMapValues(sectionCoverage(from:)) }
        let usageReported = !incomplete.contains("capacity.nodes")
        func readNodes(_ key: String, explicitCPU: Bool = false) throws -> [ClusterNode] {
            guard let raw = document[key] else { return [] }
            let rows = raw as? [Any]
            let nodes = (rows ?? []).compactMap { node(from: $0, usageReported: usageReported, explicitCPU: explicitCPU, details: coverage?["node_details"]) }
            if localPath != nil, nodes.count != rows?.count { throw StatusFeedError.invalidSnapshot }
            return nodes
        }
        var allNodes = try readNodes("nodes")
        let cpuOnly = try readNodes("cpu_nodes", explicitCPU: true)
        updateVRAM(in: &allNodes, from: telemetry, sortResources: true)
        var nodes = allNodes.filter { $0.kind == .gpu }
        let gpuNames = Set(nodes.map(\.name))
        var names = gpuNames
        var cpuNodes = cpuOnly.filter { names.insert($0.name).inserted }
        for node in allNodes where node.kind == .cpu && names.insert(node.name).inserted { cpuNodes.append(node) }
        let cpuNames = Set(cpuNodes.map(\.name)), hasCPUJobs = document["cpu_jobs"] != nil
        let queue = (jobs ?? []).compactMap(job(from:)), cpuQueue = (cpuJobs ?? []).compactMap(job(from:)).filter { !$0.requestsGPU }
        let running = SlurmParser.runningJobsByNode(queue) { job, name in
            gpuNames.contains(name) || (!hasCPUJobs && cpuNames.contains(name) && (job.queueKind == .cpu || job.gpuRequests?.isEmpty == true))
        }
        let cpuRunning = hasCPUJobs ? SlurmParser.runningJobsByNode(cpuQueue) { _, name in cpuNames.contains(name) } : running
        for i in nodes.indices { nodes[i].jobs = running[nodes[i].name] ?? [] }
        for i in cpuNodes.indices { cpuNodes[i].jobs = cpuRunning[cpuNodes[i].name] ?? [] }
        nodes.sort(by: ClusterNode.availabilityOrder)
        cpuNodes.sort(by: ClusterNode.nameOrder)
        let pending = SlurmParser.splitPendingJobs(queue) { job in SlurmParser.queueKind(for: job) { cpuNames.contains($0) } }
        let cpuPending = hasCPUJobs ? SlurmParser.splitPendingJobs(cpuQueue) { _ in .cpu }.cpu : pending.cpu
        let scope = string(document["jobs_scope"]), jobCoverage = coverage?["jobs"]
        let published = (cpuJobs != nil || (jobs != nil && scope != "owned_running_gpu"))
            && !incomplete.contains("snapshot.jobs") && (coverage == nil || jobCoverage?.isObserved == true)
        let leases = (document["mleh_leases"] ?? document["leases"]) as? [Any]
        let stale = (document["stale_leases"] ?? document["mleh_stale_leases"]) as? [Any]
        let staleLeases = stale?.compactMap { lease(from: $0) }
            ?? (inferStaleLeases && !incomplete.contains("leases.leases") ? leases?.compactMap { lease(from: $0, requireTerminal: true) } : nil)
        let reservations = coverage == nil || coverage?["reservations"]?.status == .complete
            ? (document["reservations"] as? [Any]).map(parseReservations) : nil
        let queue10m = boundedNumber((document["cluster_trend"] as? [String: Any])?["queue_10m"], upper: 2)
        return ClusterSnapshot(generatedAt: timestamp ?? now, nodes: nodes, pending: pending.gpu,
            queuePublished: published, jobsScope: scope, leases: leases?.compactMap { lease(from: $0) }, staleLeases: staleLeases,
            telemetry: telemetry, incomplete: incomplete, topologyFingerprint: string(document["topology_fingerprint"]),
            cpuNodes: cpuNodes, cpuPending: cpuPending, reservationNodes: reservations?.nodesByName,
            reservations: reservations?.windows, coverage: coverage, queue10m: queue10m)
    }
    private static func parseReservations(_ rows: [Any]) -> ReservationFeed {
        var reservations = ReservationFeed()
        for raw in rows {
            guard let row = raw as? [String: Any], let name = string(row["name"]) else { continue }
            reservations.append(name, nodes: SlurmParser.expandNodeList(nodeList(row["nodes"])),
                                start: ISO8601Parsing.date(row["start"]), end: ISO8601Parsing.date(row["end"]))
        }
        return reservations
    }
    private static func nodeList(_ raw: Any?) -> String { (raw as? [Any])?.compactMap(string).joined(separator: ",") ?? string(raw) ?? "" }
    private static func sectionCoverage(from raw: Any) -> SnapshotSectionCoverage? {
        guard let row = raw as? [String: Any],
              let text = string(row["status"]), let status = SnapshotSectionCoverage.Status(rawValue: text) else { return nil }
        return SnapshotSectionCoverage(status: status, observedAt: ISO8601Parsing.date(row["observed_at"]),
                                       partitions: (row["partitions"] as? [Any])?.compactMap(string))
    }
    private static func node(from raw: Any, usageReported: Bool, explicitCPU: Bool, details: SnapshotSectionCoverage?) -> ClusterNode? {
        guard let entry = raw as? [String: Any], let name = string(entry["name"]) else { return nil }
        let partitions = (entry["partitions"] as? [String] ?? []).flatMap { SlurmParser.partitionNames($0[...]) }
        let legacyTotal = integer(entry["gpus_total"]) ?? integer(entry["gpus"])
        var gres = (entry["gpus"] as? [Any] ?? []).compactMap { raw -> GPUResource? in
            guard let row = raw as? [String: Any], let total = integer(row["total"]), total > 0 else { return nil }
            return GPUHardwareProfile.resource(string(row["type"]) ?? "GPU", count: total,
                                               used: usageReported ? integer(row["used"]) : nil)
        }
        if gres.isEmpty, let total = legacyTotal, total > 0 {
            gres.append(GPUHardwareProfile.resource(string(entry["gpu_type"]) ?? "Unknown", count: total,
                                                   used: usageReported ? integer(entry["gpus_used"]) : nil))
        }
        guard !explicitCPU || gres.isEmpty else { return nil }
        if gres.isEmpty, !explicitCPU {
            let cpuPartition = !partitions.isEmpty && partitions.allSatisfy { ["normal", "debug"].contains($0.lowercased()) }
            guard legacyTotal == 0 || cpuPartition else { return nil }
        }
        let rawState = string(entry["state"])
        let (state, status, label) = feedNodeState(rawState ?? "unknown", reason: string(entry["reason"]))
        return ClusterNode(name: name, gres: gres, state: state, status: status, stateLabel: label, jobs: [],
            cpu: allocation(total: entry["cpus_total"], allocated: entry["cpus_alloc"], idle: entry["cpus_idle"]),
            memoryMB: allocation(total: entry["mem_total_mb"], allocated: entry["mem_alloc_mb"]),
            kind: gres.isEmpty ? .cpu : .gpu, partitions: partitions,
            lastBusyAt: ISO8601Parsing.date(entry["last_busy_at"]), lastJobEnd: jobEnd(entry["last_job_end"]),
            schedulerState: rawState, gpuUsageSource: string(entry["gpu_usage_source"]), trend: trend(entry["trend"]),
            cpuHardware: gres.isEmpty ? cpuHardware(entry["cpu_hardware"]) : nil,
            hostTelemetry: hostTelemetry(entry, details: details),
            allocationHistory: allocationHistory(entry["allocation_history"], resource: gres.isEmpty ? .cpu : .gpu))
    }
    private static func allocationHistory(_ raw: Any?, resource: NodeComputeKind) -> AllocationHistory? {
        guard let row = raw as? [String: Any], string(row["resource"]) == resource.rawValue,
              let stamp = ISO8601Parsing.date(row["as_of"]), let windows = row["windows"] as? [String: Any] else { return nil }
        func date(_ key: String) -> Date? { ISO8601Parsing.date(row[key]).flatMap { $0 <= stamp ? $0 : nil } }
        let from = date("covered_from")
        func window(_ key: String, seconds: Int) -> AllocationHistory.Window {
            guard let fields = windows[key] as? [String: Any],
                  let name = string(fields["status"]), let status = SnapshotSectionCoverage.Status(rawValue: name)
            else { return .init(status: .unavailable, coveredSeconds: nil) }
            func metric(_ name: String) -> Int? { integer(fields[name]).nonNegative }
            func duration(_ name: String) -> Int? { metric(name).flatMap { $0 <= seconds ? $0 : nil } }
            let covered = duration("covered_seconds")
            guard status == .complete, covered == seconds, let from, from.addingTimeInterval(Double(seconds)) <= stamp else {
                return .init(status: status == .complete ? .partial : status, coveredSeconds: covered)
            }
            return .init(status: status, coveredSeconds: covered, jobs: metric("jobs"), users: metric("users"),
                         starts: metric("starts"), allocatedUnitSeconds: metric("allocated_unit_seconds"),
                         idleSeconds: duration("idle_seconds"), idleTailSeconds: duration("idle_tail_seconds"),
                         eligibleSeconds: duration("eligible_seconds"))
        }
        return .init(resource: resource, asOf: stamp, coveredFrom: from,
                     lastAllocStartAt: date("last_alloc_start_at"), lastAllocEndAt: date("last_alloc_end_at"),
                     day: window("24h", seconds: AllocationHistory.daySeconds),
                     week: window("7d", seconds: AllocationHistory.weekSeconds))
    }
    private static func hostTelemetry(_ entry: [String: Any], details: SnapshotSectionCoverage?) -> HostTelemetry? {
        guard details?.status != .unavailable else { return nil }
        let load = jsonNumber(entry["cpu_load"]).nonNegative, free = integer(entry["mem_free_mb"]).nonNegative
        let configured = integer(entry["real_memory_mb"]).flatMap { $0 > 0 ? $0 : nil }
        let boot = ISO8601Parsing.date(entry["boot_time"])
        guard load != nil || free != nil || configured != nil || boot != nil else { return nil }
        return HostTelemetry(loadAverage: load, freeMB: free, configuredMB: configured, bootTime: boot, observedAt: details?.observedAt)
    }
    private static func cpuHardware(_ raw: Any?) -> CPUHardware? {
        guard let row = raw as? [String: Any], let vendor = string(row["vendor"]), let model = string(row["model"]),
              let label = string(row["class_label"]), let generation = string(row["microarchitecture"]),
              let cores = integer(row["physical_cores"]), cores > 0, let isa = row["isa"] as? [String] else { return nil }
        return .init(vendor: vendor, model: model, classLabel: label, microarchitecture: generation, physicalCores: cores, isa: isa)
    }
    private static func trend(_ raw: Any?) -> NodeTrend? {
        guard let fields = raw as? [String: Any] else { return nil }
        let trend = NodeTrend(duty30m: boundedNumber(fields["duty_30m"]), duty3d: boundedNumber(fields["duty_3d"]),
                              wear24h: boundedNumber(fields["wear_24h"]), thermal30m: boundedNumber(fields["thermal_30m"]),
                              downSince: ISO8601Parsing.date(fields["down_since"]),
                              lastActiveAt: ISO8601Parsing.date(fields["last_active_at"]),
                              faults2d: boundedNumber(fields["faults_2d"], upper: .greatestFiniteMagnitude),
                              hwFault: boundedNumber(fields["hw_fault"]), faultLastAt: ISO8601Parsing.date(fields["fault_last_at"]))
        return trend == NodeTrend() ? nil : trend
    }
    private static func boundedNumber(_ raw: Any?, upper: Double = 1) -> Double? {
        jsonNumber(raw).map { min(upper, max(0, $0)) }
    }
    private static func jobEnd(_ raw: Any?) -> Date? {
        if let epoch = jsonNumber(raw) ?? string(raw).flatMap(Double.init), epoch.isFinite { return Date(timeIntervalSince1970: epoch) }
        return ISO8601Parsing.date(raw)
    }
    private static func measuredVRAM(_ resource: GPUResource, count: Int, devices: [GPUDeviceTelemetry]) -> Double? {
        let key = resource.gpuType.lowercased().filter { $0.isLetter || $0.isNumber }
        var first: Double?
        for device in devices {
            if key != "gpu" || count != 1 {
                let name = device.name.lowercased()
                guard (resource.profile == "mig" || !name.contains("mig")),
                      name.filter({ $0.isLetter || $0.isNumber }).contains(key) else { continue }
            }
            guard let value = device.memoryTotalMiB, value.isFinite else { return nil }
            guard first.map({ abs(value - $0) < 1 }) ?? (value > 0) else { return nil }
            if first == nil { first = value }
        }
        return first.map { $0 / 1024 }
    }
    static func enrichingVRAM(_ snapshot: ClusterSnapshot, with telemetry: GPUTelemetrySnapshot) -> ClusterSnapshot {
        var enriched = snapshot
        updateVRAM(in: &enriched.nodes, from: telemetry)
        return enriched
    }
    private static func updateVRAM(in nodes: inout [ClusterNode], from telemetry: GPUTelemetrySnapshot?, sortResources: Bool = false) {
        for i in nodes.indices {
            let count = nodes[i].gres.count
            if let devices = telemetry?.nodes[nodes[i].name]?.devices, !devices.isEmpty {
                for j in 0..<count {
                    let resource = nodes[i].gres[j]
                    if let value = measuredVRAM(resource, count: count, devices: devices), value != resource.vramGB {
                        nodes[i].gres[j].vramGB = value
                    }
                }
            }
            if sortResources, count > 1 { nodes[i].gres.sort(by: GPUResource.primaryFirst) }
        }
    }
    private static func allocation(total: Any?, allocated: Any?, idle: Any? = nil) -> SchedulerAllocation? {
        .reported(total: integer(total), allocated: integer(allocated), idle: integer(idle))
    }
    private static let terminalSlurmStates: Set<String> = [
        "COMPLETED", "FAILED", "CANCELLED", "TIMEOUT", "OUT_OF_MEMORY", "NODE_FAIL",
        "BOOT_FAIL", "DEADLINE", "PREEMPTED", "REVOKED", "SPECIAL_EXIT",
    ]
    private static func lease(from raw: Any, requireTerminal: Bool = false) -> SnapshotLease? {
        guard let entry = raw as? [String: Any], let id = string(entry["lease_id"]),
              let state = string(entry["state"]) else { return nil }
        let jobState = string(entry["current_job_state"]), successorID = identifier(entry["successor_job_id"])
        if requireTerminal {
            func isTerminal(_ value: String?) -> Bool {
                value.map { terminalSlurmStates.contains($0.uppercased()) } == true
            }
            guard isTerminal(jobState),
                  successorID == nil || isTerminal(string(entry["successor_job_state"])) else { return nil }
        }
        return SnapshotLease(
            id: id, profile: string(entry["profile"]), state: state, jobID: identifier(entry["current_job_id"]),
            jobState: jobState, node: string(entry["current_node"]),
            expiresAt: ISO8601Parsing.date(entry["expires_at"]), successorJobID: successorID,
            stage: string(entry["stage"]), stageProgress: jsonNumber(entry["stage_progress"]),
            lastExitCode: integer(entry["last_exit_code"]), runKind: string(entry["run_kind"]).flatMap(GPUApp.Archetype.init),
            queuedCount: integer(entry["queued_count"]), drainSealed: entry["drain_sealed"] as? Bool,
            queueHalted: entry["queue_halted"] as? Bool, busyDevices: integer(entry["busy_devices"])
        )
    }
    private static func efficiency(_ raw: Any?) -> JobEfficiency? {
        guard let e = raw as? [String: Any] else { return nil }
        func value(_ name: String) -> Double? { jsonNumber(e[name]).nonNegative }
        let result = JobEfficiency(rssMB: value("rss_mb"), reqMemMB: value("req_mem_mb"), cpuEfficiency: value("cpu_efficiency"),
            diskWriteBps: value("disk_write_bps"), diskReadBps: value("disk_read_bps"),
            restarts: integer(e["restarts"]).nonNegative, observedAt: ISO8601Parsing.date(e["observed_at"]))
        return result == JobEfficiency() ? nil : result
    }
    private static func job(from raw: Any) -> ClusterJob? {
        guard let entry = raw as? [String: Any],
              let id = identifier(entry["id"]) else { return nil }
        let state = SlurmParser.jobState(string(entry["state"]) ?? "")
        let elapsed = integer(entry["elapsed_s"]), limit = integer(entry["time_limit_s"])
        let parsedGres = string(entry["gres"]).map(SlurmParser.parseJobGPURequests)
        let gpuRequests = parsedGres?.nonEmpty
            ?? integer(entry["gpus"]).map { $0 > 0 ? [JobGPURequest(type: nil, count: $0)] : [] }
        return ClusterJob(
            id: id, user: string(entry["user"]) ?? "", name: string(entry["name"]) ?? "", state: state,
            elapsedSeconds: elapsed, limitSeconds: limit, remainingSeconds: ClusterJob.remaining(elapsed: elapsed, limit: limit),
            nodeList: nodeList(entry["nodes"]), reason: SlurmParser.jobReason(string(entry["reason"]) ?? ""), gpuRequests: gpuRequests,
            partition: string(entry["partition"]).flatMap { SlurmParser.jobPartition($0[...]) },
            cpus: integer(entry["cpus"]).nonNegative,
            memoryMB: integer(entry["mem_mb"]).nonNegative,
            dependency: string(entry["dependency"]),
            reservation: string(entry["reservation"]),
            allocatedGPUs: allocatedGPUs(from: entry["allocated_gpus"]),
            gpuIndices: (entry["gpu_indices"] as? [String: Any])?.compactMapValues { raw -> [Int]? in
                guard let rows = raw as? [Any], !rows.isEmpty else { return nil }
                let indices = rows.compactMap { integer($0).nonNegative }
                return indices.count == rows.count && Set(indices).count == indices.count ? indices : nil
            },
            startTime: state == "PENDING" ? nil : ISO8601Parsing.date(entry["start_time"]),
            startEstimate: ISO8601Parsing.date(entry["start_estimate"]) ?? (state == "PENDING"
                ? ISO8601Parsing.date(entry["start_time"]) ?? ISO8601Parsing.date(entry["begin_time"]) : nil),
            reqNodes: SlurmParser.placement(nodeList(entry["req_nodes"])),
            schedNodes: SlurmParser.placement(nodeList(entry["sched_nodes"])),
            requestedNodes: integer(entry["requested_nodes"]).positive,
            submittedAt: ISO8601Parsing.date(entry["submit_time"]), efficiency: efficiency(entry["efficiency"])
        )
    }
    private static func allocatedGPUs(from raw: Any?) -> [String: [AllocatedGPU]]? {
        guard let hosts = raw as? [String: Any] else { return nil }
        return hosts.compactMapValues { value -> [AllocatedGPU]? in
            guard let rows = value as? [[String: Any]] else { return nil }
            let devices = rows.compactMap { row -> AllocatedGPU? in
                let index = integer(row["index"]).nonNegative, type = string(row["type"])
                guard index != nil || type != nil else { return nil }
                return AllocatedGPU(index: index, type: type)
            }
            return devices.count == rows.count ? devices : nil
        }
    }
    private static let stateDecorations = SlurmParser.stateFlagCharacters.union(.whitespacesAndNewlines)
    fileprivate static func feedNodeState(_ rawState: String, reason: String?) -> (String, NodeStatus, String) {
        let base = (rawState.split(separator: "+", maxSplits: 1).first ?? "")
            .trimmingCharacters(in: stateDecorations).lowercased()
        let state = stateAliases[base] ?? base
        let compact = rawState.prefix { $0 != "+" }
        let suffix = compact.reversed().prefix { $0.unicodeScalars.allSatisfy(stateDecorations.contains) }
        if suffix.contains("*") { return (state, .drain, "Not responding") }
        var blocked = unavailableLabels[state] ?? suffixLabels.first(where: { suffix.contains($0.flag) })?.label
        var planned = suffix.contains("-")
        var unknownFlag = false
        for part in rawState.split(separator: "+").dropFirst() {
            let flag = part.trimmingCharacters(in: stateDecorations).lowercased()
            switch flag {
            case "": continue
            case "planned": planned = true
            case "not_responding": return (state, .drain, "Not responding")
            default:
                if let label = unavailableLabels[flag] { blocked = blocked ?? label } else { unknownFlag = true }
            }
        }
        if let blocked { return (state, .drain, blocked) }
        if unknownFlag { return (state, .unknown, reason ?? rawState.capitalized) }
        let completing = ClusterIdentity.trimmed(rawState).last == "+"
        let (status, label) = baseStatusAndLabel(completing ? "completing" : state, reason: reason)
        return (state, status, planned ? "\(label) · held for a queued job" : label)
    }
    private static let stateAliases = ["mix": "mixed", "alloc": "allocated"]
    private static let suffixLabels: [(flag: Character, label: String)] = [
        ("$", "Maintenance"), ("@", "Rebooting"), ("^", "Rebooting"),
        ("~", "Powered down"), ("#", "Powered down"), ("!", "Powered down"), ("%", "Powered down"),
    ]
    private static let unavailableLabels = [
        "drain": "Drain", "drained": "Drain", "draining": "Draining", "down": "Down", "not_responding": "Not responding",
        "fail": "Failing", "failing": "Failing", "maint": "Maintenance", "reserved": "Reserved",
        "reboot": "Rebooting", "reboot_issued": "Rebooting", "reboot_requested": "Rebooting", "boot": "Rebooting",
        "power_down": "Powered down", "powered_down": "Powered down", "powering_down": "Powered down", "powering_up": "Powered down",
    ]
    private static func baseStatusAndLabel(_ state: String, reason: String?) -> (NodeStatus, String) {
        if let presentation = allocationPresentation(state) { return presentation }
        if state == "planned" { return (.busy, "Held for a queued job") }
        if state.isEmpty { return (.unknown, "Unknown") }
        return (.unknown, reason?.nonEmpty ?? state.capitalized)
    }
    private static func string(_ raw: Any?) -> String? {
        (raw as? String).map(ClusterIdentity.trimmed)?.nonEmpty
    }
    private static func identifier(_ raw: Any?) -> String? { string(raw) ?? integer(raw).map(String.init) }
}
private func allocationPresentation(_ state: String) -> (NodeStatus, String)? {
    switch state {
    case "idle": (.idle, "Idle")
    case "mix", "mixed": (.partial, "Partial")
    case "alloc", "allocated": (.busy, "Allocated")
    case "completing": (.busy, "Completing")
    default: nil
    }
}
private func integer(_ raw: Any?) -> Int? { jsonNumber(raw).flatMap(Int.init(exactly:)) }
private func jsonNumber(_ raw: Any?) -> Double? {
    guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
    let value = number.doubleValue
    return value.isFinite ? value : nil
}
enum ISO8601Parsing {
    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let seconds = Date.ISO8601FormatStyle()
    static func date(_ raw: Any?) -> Date? {
        guard let text = (raw as? String).map(ClusterIdentity.trimmed) else { return nil }
        return text.wholeMatch(of: fractional)?.output ?? text.wholeMatch(of: seconds)?.output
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
        case let .tooLarge(path, bytes): "GPU telemetry file at \(path) exceeds the \(bytes / (1_024 * 1_024)) MiB read limit."
        case let .malformedJSON(reason): "GPU telemetry file is not valid JSON: \(reason)"
        case let .unsupportedShape(reason): "GPU telemetry file has an unsupported shape: \(reason)"
        }
    }
}
enum GPUTelemetryReader {
    static let maximumPayloadBytes = 16 * 1_024 * 1_024
    private typealias Row = [String: Any]
    static func resolvedPath(_ configured: String) -> String { HubSocketClient.resolvedPath(configured) }
    static func read(path: String) async throws -> GPUTelemetrySnapshot {
        try Task.checkCancellation()
        let source = resolvedPath(path), limit = maximumPayloadBytes
        let data: Data
        do { data = try readRegularFile(source, limit: limit, followLinks: true) }
        catch let error as POSIXError where error.code == .ENOENT {
            throw GPUTelemetryError.missingFile(path: source)
        } catch { throw GPUTelemetryError.unreadable(path: source, reason: error.localizedDescription) }
        guard data.count <= limit else { throw GPUTelemetryError.tooLarge(path: source, limitBytes: limit) }
        try Task.checkCancellation()
        return try snapshot(from: data, sourcePath: source)
    }
    static func snapshot(from data: Data, sourcePath: String?) throws -> GPUTelemetrySnapshot {
        let root: Any
        do { root = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) }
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
            let poll = ledger["last_poll"] as? Row, result = poll?["result"] as? Row
            samples = result?["samples"] as? [Any] ?? []
        } else if let list = row["samples"] as? [Any] { samples = list }
        else if row["nodes"] is [Any] { samples = [row] }
        else {
            let keys = row.keys.sorted().prefix(8).joined(separator: ", ")
            throw GPUTelemetryError.unsupportedShape(reason: "no telemetry samples found (top-level keys: \(keys.isEmpty ? "none" : keys))")
        }
        // Keep the last row when timestamps are unavailable, without inventing freshness.
        var latest: Row = [:], sampledAt: Date?
        for case let sample as Row in samples {
            let timestamp = ISO8601Parsing.date(sample["timestamp"])
            if let sampledAt, timestamp.map({ $0 >= sampledAt }) != true { continue }
            (latest, sampledAt) = (sample, timestamp)
        }
        var result = GPUTelemetrySnapshot(sampledAt: sampledAt, nodes: nodes(from: latest), sourcePath: sourcePath)
        if samples.count > 1, let sampledAt {
            let oldest = sampledAt.addingTimeInterval(-GPUTelemetrySnapshot.deepWindow)
            let recent = samples.compactMap { raw -> (Date, Row)? in
                guard let sample = raw as? Row, let stamp = ISO8601Parsing.date(sample["timestamp"]),
                      stamp >= oldest, stamp < sampledAt else { return nil }
                return (stamp, sample)
            }.sorted { $0.0 > $1.0 }
            for (stamp, sample) in recent {
                result.mergeDeep(from: .init(sampledAt: stamp, nodes: nodes(from: sample), sourcePath: sourcePath))
            }
        }
        return result
    }
    private static func nodes(from sample: Row) -> [String: GPUNodeTelemetry] {
        var result: [String: GPUNodeTelemetry] = [:]
        var seen: [String: Set<Int>] = [:]
        for case let row as Row in sample["nodes"] as? [Any] ?? [] {
            let name = ClusterIdentity.trimmed(row["node"] as? String ?? "")
            guard !name.isEmpty else { continue }
            if result[name] == nil {
                let peers = (row["peers"] as? [Any])?.compactMap { raw -> GPUPeer? in
                    guard let triple = raw as? [Any], triple.count == 3, let a = integer(triple[0]), let b = integer(triple[1]),
                          let lanes = integer(triple[2]), a >= 0, a < b, lanes > 0 else { return nil }
                    return GPUPeer(a: a, b: b, lanes: lanes)
                }
                result[name] = GPUNodeTelemetry(name: name, devices: [],
                    fabricTxBps: jsonNumber(row["fabric_tx_bps"]).nonNegative,
                    fabricRxBps: jsonNumber(row["fabric_rx_bps"]).nonNegative, peers: peers)
            }
            for case let device as Row in row["gpus"] as? [Any] ?? [] {
                let index = integer(device["index"]).nonNegative
                // Repeated indexed devices represent the same physical GPU.
                if let index, !seen[name, default: []].insert(index).inserted { continue }
                func metric(_ field: String) -> Double? { jsonNumber(device[field]).nonNegative }
                func percent(_ field: String) -> Double? {
                    jsonNumber(device[field]).flatMap { (0...100).contains($0) ? $0 : nil }
                }
                let apps = (device["apps"] as? [Any])?.compactMap { raw -> GPUApp? in
                    guard let row = raw as? Row, let kind = row["archetype"] as? String,
                          let archetype = GPUApp.Archetype(rawValue: kind) else { return nil }
                    return GPUApp(archetype: archetype, usedMiB: jsonNumber(row["used_mib"]).nonNegative)
                }
                result[name]?.devices.append(GPUDeviceTelemetry(
                    index: index, name: ClusterIdentity.trimmed(device["name"] as? String ?? ""),
                    utilizationPercent: percent("utilization_percent"),
                    memoryUsedMiB: metric("memory_used_mib"), memoryTotalMiB: metric("memory_total_mib"),
                    powerDrawWatts: metric("power_draw_watts"),
                    temperatureCelsius: jsonNumber(device["temperature_celsius"]).flatMap { $0 > -273.15 ? $0 : nil },
                    memoryTemperatureCelsius: jsonNumber(device["temperature_memory_celsius"]).flatMap { $0 > -273.15 ? $0 : nil },
                    memoryUtilPercent: percent("memory_utilization_percent"),
                    clockMHz: metric("clock_mhz"), clockMaxMHz: metric("clock_max_mhz"),
                    fanPercent: percent("fan_percent"), eccUncorrected: metric("ecc_uncorrected"),
                    powerLimitWatts: metric("power_limit_watts"), throttleMask: integer(device["throttle_mask"]).flatMap(UInt32.init(exactly:)),
                    pstate: metric("pstate").flatMap(Int.init(exactly:)), pcieGen: metric("pcie_gen").flatMap(Int.init(exactly:)),
                    pcieWidth: metric("pcie_width").flatMap(Int.init(exactly:)),
                    nvlinkTxBps: metric("nvlink_tx_bps"), nvlinkRxBps: metric("nvlink_rx_bps"),
                    pcieTxBps: metric("pcie_tx_bps"), pcieRxBps: metric("pcie_rx_bps"),
                    archetype: (device["archetype"] as? String).flatMap(GPUApp.Archetype.init), apps: apps
                ))
            }
        }
        return result
    }
}
enum GPUTelemetrySettings {
    static let pathKey = "gpuTelemetryPath", hostKey = "gpuTelemetryHost"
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
    private struct Envelope: Codable { let version: Int, source: String, snapshot: ClusterSnapshot, fromHub: Bool? }
    static func load(from url: URL, source: ClusterSource) -> ClusterSnapshot? { loadRecord(from: url, source: source)?.snapshot }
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
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try data.write(to: url, options: .atomic)
        } catch {
            // A cache write failure must not hide a live observation.
        }
    }
    private static func isGood(_ snapshot: ClusterSnapshot) -> Bool {
        guard !snapshot.hasMissingHubSchedulerData, snapshot.generatedAt.timeIntervalSinceReferenceDate.isFinite else { return false }
        var nodeNames = Set<String>()
        var total = 0
        func validNodes(_ nodes: [ClusterNode], kind: NodeComputeKind) -> Bool {
            for node in nodes {
                guard node.kind == kind, !node.name.isEmpty, nodeNames.insert(node.name).inserted,
                      node.gres.isEmpty == (kind == .cpu) else { return false }
                for resource in node.gres {
                    guard resource.count >= 0 else { return false }
                    if let used = resource.used, !(0...resource.count).contains(used) { return false }
                    let (sum, overflow) = total.addingReportingOverflow(resource.count)
                    guard !overflow else { return false }
                    total = sum
                }
            }
            return true
        }
        return validNodes(snapshot.nodes, kind: .gpu) && validNodes(snapshot.cpuNodes, kind: .cpu)
    }
}
enum HTMLStatusPageMapper {
    static func looksLikeHTML(_ data: Data) -> Bool {
        guard let first = data.first(where: { !Character(UnicodeScalar($0)).isWhitespace }) else { return false }
        return first == UInt8(ascii: "<")
    }
    static func snapshot(from data: Data, now: Date = Date.now) throws -> ClusterSnapshot {
        guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw StatusFeedError.unreadableHTML
        }
        guard let body = html.firstMatch(of: #/(?is)<tbody[^>]*>(.*?)</tbody>/#)?.1 else { throw StatusFeedError.unreadableHTML }
        var nodes = body.matches(of: #/(?is)<tr[^>]*>(.*?)</tr>/#).compactMap { row -> ClusterNode? in
            let cells = row.1.matches(of: #/(?is)<td[^>]*>(.*?)</td>/#).map { plainText($0.1) }
            guard cells.count >= 4, !cells[0].isEmpty else { return nil }
            return node(name: cells[0], state: cells[1], total: cells[2], allocated: cells[3])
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
        let (state, status, label) = StatusFeedMapper.feedNodeState(rawState, reason: nil)
        return ClusterNode(name: name, gres: gres, state: state, status: status, stateLabel: label, jobs: [])
    }
    private static func resources(_ cell: String) -> [(type: String, count: Int)] {
        cell.split(separator: ",").compactMap { part in
            let fields = part.split(separator: ":").map { $0.trimmingCharacters(in: .whitespaces) }
            guard fields.count >= 2, !fields[0].isEmpty, let count = Int(fields[fields.count - 1]) else { return nil }
            return (fields[0..<(fields.count - 1)].joined(separator: ":"), count)
        }
    }
    private static func lastUpdated(in html: String) -> Date? {
        guard let stamp = html.firstMatch(of: #/(?i)Last Updated:\s*(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})/#)?.1 else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "America/New_York")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.date(from: String(stamp))
    }
    private static func plainText(_ fragment: Substring) -> String {
        fragment.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private struct ReservationFeed {
    var nodesByName: [String: Set<String>] = [:], windows: [ClusterReservation] = []

    mutating func append(_ name: String, nodes: Set<String>, start: Date?, end: Date?) {
        nodesByName[name, default: []].formUnion(nodes)
        if let start, let end, start < end { windows.append(ClusterReservation(name: name, nodes: nodes, start: start, end: end)) }
    }
}
enum SlurmParser {
    static let sinfoMarker = "===SINFO===", squeueMarker = "===SQUEUE==="
    static let allNodesMarker = "===SINFO_ALL===", allJobsMarker = "===SQUEUE_ALL==="
    static let rcMarker = "===RC==="
    static let telemetryMarker = "===TELEMETRY===", telemetryEndMarker = "===END_TELEMETRY==="
    static let reservationsMarker = "===RESERVATIONS==="
    static let terminalMarker = "===SQUEUE_TERMINAL===", terminalEndMarker = "===END_SQUEUE_TERMINAL==="
    static let terminalCodes: Set<Substring> = ["COMPLETED", "FAILED", "CANCELLED", "TIMEOUT", "OUT_OF_MEMORY", "PREEMPTED", "NODE_FAIL"]
    static let maximumTelemetryBytes = 256 * 1_024
    static func parseDuration(_ text: String) -> Int? {
        let parts = ClusterIdentity.trimmed(text).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard let time = parts.last, let days = parts.count == 2 ? Int(parts[0]) : 0, days >= 0 else { return nil }
        let clock = time.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(clock.count) else { return nil }
        var seconds = 0
        for part in clock {
            guard let amount = Int(part).nonNegative, seconds <= (Int.max - amount) / 60 else { return nil }
            seconds = seconds * 60 + amount
        }
        guard days <= (Int.max - seconds) / 86_400 else { return nil }
        return days * 86_400 + seconds
    }
    private static func splitSections(_ raw: String) throws -> (sinfo: ArraySlice<Substring>,
        squeue: ArraySlice<Substring>, allPartitions: Bool, trailer: ArraySlice<Substring>) {
        let lines = raw.split(whereSeparator: \.isNewline)
        func marker(_ line: Substring) -> String { line.trimmingCharacters(in: .whitespaces) }
        let missing = ClusterClientError.invalidResponse("The cluster returned no SLURM data.")
        let truncated = ClusterClientError.invalidResponse("Truncated cluster response.")
        guard let start = lines.firstIndex(where: {
            let value = marker($0)
            return value == sinfoMarker || value == allNodesMarker
        }) else { throw missing }
        let all = marker(lines[start]) == allNodesMarker, jobsMarker = all ? allJobsMarker : squeueMarker
        guard let jobs = lines[(start + 1)...].firstIndex(where: { marker($0) == jobsMarker }) else { throw missing }
        guard let end = lines[(jobs + 1)...].firstIndex(where: { marker($0).hasPrefix(rcMarker) }) else { throw truncated }
        let fields = lines[end].split(whereSeparator: \.isWhitespace)
        guard fields.count == 3, fields[0] == rcMarker,
              let sinfoRC = Int32(fields[1]), let squeueRC = Int32(fields[2]) else { throw truncated }
        let nodes = lines[(start + 1)..<jobs], queue = lines[(jobs + 1)..<end]
        for (name, code, rows) in [("sinfo", sinfoRC, nodes), ("squeue", squeueRC, queue)] where code != 0 {
            throw ClusterClientError.invalidResponse("\(name) failed (exit \(code)): \(rows.joined(separator: "\n").prefix(200))")
        }
        return (nodes, queue, all, lines[(end + 1)...])
    }
    static func parseSnapshot(
        _ raw: String, now: Date = .now, readTelemetry: Bool = true, readReservations: Bool = true, readTerminalStates: Bool = true
    ) throws -> ClusterSnapshot {
        let sections = try splitSections(raw), all = sections.allPartitions
        var inventory: [String: ClusterNode] = [:]
        for var node in parseNodes(sections.sinfo, allPartitions: all) {
            if let previous = inventory[node.name] {
                let partitions = previous.partitions + node.partitions.filter { !previous.partitions.contains($0) }
                if previous.kind == .gpu || previous.kind == node.kind { node = previous }
                node.partitions = partitions
            }
            inventory[node.name] = node
        }
        guard !inventory.isEmpty else {
            throw ClusterClientError.invalidResponse(all ? "SLURM returned no compute nodes."
                : "SLURM returned no GPU nodes for partition gpu.")
        }
        let jobs = parseJobs(sections.squeue, allPartitions: all)
        let running = runningJobsByNode(jobs) { job, name in
            let kind = inventory[name]?.kind
            return kind == job.queueKind || (kind == .cpu && job.gpuRequests?.isEmpty == true)
        }
        let pending = splitPendingJobs(jobs) { job in queueKind(for: job) { inventory[$0]?.kind == .cpu } }
        var nodes: [ClusterNode] = [], cpuNodes: [ClusterNode] = []
        for var node in inventory.values {
            node.jobs = running[node.name] ?? []
            if node.kind == .cpu { cpuNodes.append(node) } else { nodes.append(node) }
        }
        nodes.sort(by: ClusterNode.availabilityOrder)
        cpuNodes.sort(by: ClusterNode.nameOrder)
        let terminalStart = sections.trailer.firstIndex(of: Substring(terminalMarker))
        let trailer = sections.trailer.prefix(upTo: terminalStart ?? sections.trailer.endIndex)
        let reservationStart = trailer.firstIndex(of: Substring(reservationsMarker))
        let telemetryLines = trailer.prefix(upTo: reservationStart ?? trailer.endIndex)
        let telemetry = readTelemetry ? decodeTelemetry(telemetryLines, nodes: nodes) : nil
        let reservations = readReservations ? reservationStart.map { parseReservations(trailer.suffix(from: $0 + 1)) } : nil
        return ClusterSnapshot(
            generatedAt: now, nodes: nodes, pending: pending.gpu,
            telemetry: telemetry, cpuNodes: cpuNodes, cpuPending: pending.cpu,
            reservationNodes: reservations?.nodesByName, reservations: reservations?.windows,
            terminalStates: readTerminalStates ? terminalStart.flatMap { parseTerminalStates(sections.trailer.suffix(from: $0 + 1)) } : nil
        )
    }
    private static func parseTerminalStates(_ lines: ArraySlice<Substring>) -> [String: String]? {
        guard lines.last == Substring(terminalEndMarker) else { return nil }
        var states: [String: String] = [:], ambiguous = Set<String>()
        for line in lines.dropLast() {
            let fields = line.split(separator: "|", omittingEmptySubsequences: false)
            guard fields.count == 2 else { return nil }
            let id = fields[0].trimmingCharacters(in: .whitespaces), state = fields[1].trimmingCharacters(in: .whitespaces)
            guard !id.isEmpty, !state.isEmpty else { return nil }
            guard !ambiguous.contains(id) else { continue }
            if !terminalCodes.contains(state[...]) || states[id].map({ $0 != state }) == true {
                states.removeValue(forKey: id)
                ambiguous.insert(id)
            } else { states[id] = state }
        }
        return states
    }
    static func splitPendingJobs(_ jobs: [ClusterJob], classify: (ClusterJob) -> NodeComputeKind) -> (gpu: [PendingJob], cpu: [PendingJob]) {
        var gpu: [PendingJob] = [], cpu: [PendingJob] = []
        for job in jobs where job.state == "PENDING" {
            if classify(job) == .cpu { cpu.append(job.pendingJob) } else { gpu.append(job.pendingJob) }
        }
        func ordered(_ lhs: PendingJob, _ rhs: PendingJob) -> Bool { lhs.id.localizedStandardCompare(rhs.id) == .orderedAscending }
        gpu.sort(by: ordered)
        cpu.sort(by: ordered)
        return (gpu, cpu)
    }
    private static func parseReservations(_ lines: ArraySlice<Substring>) -> ReservationFeed {
        var reservations = ReservationFeed()
        var name: String?, start: Date?, end: Date?, nodes: Set<String> = []
        for line in lines {
            for field in line.split(whereSeparator: \.isWhitespace) {
                let pair = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard pair.count == 2 else { continue }
                if pair[0] == "Comment" { break }
                guard !pair[1].isEmpty else { continue }
                switch pair[0] {
                case "ReservationName":
                    if let name { reservations.append(name, nodes: nodes, start: start, end: end) }
                    (name, start, end, nodes) = (String(pair[1]), nil, nil, [])
                case "Nodes": nodes = expandNodeList(String(pair[1]))
                case "StartTime": start = schedulerDate(String(pair[1]))
                case "EndTime": end = schedulerDate(String(pair[1]))
                default: continue
                }
            }
        }
        if let name { reservations.append(name, nodes: nodes, start: start, end: end) }
        return reservations
    }
    static func queueKind(for job: ClusterJob, isCPUNode: (String) -> Bool) -> NodeComputeKind {
        if !job.requestsGPU, (job.reqNodes ?? job.schedNodes ?? expandNodeList(job.nodeList)).contains(where: isCPUNode) { return .cpu }
        return job.queueKind
    }
    static func runningJobsByNode(_ jobs: [ClusterJob], include: (ClusterJob, String) -> Bool) -> [String: [ClusterJob]] {
        var running: [String: [ClusterJob]] = [:]
        for job in jobs where job.holdsAllocation {
            for name in expandNodeList(job.nodeList) where include(job, name) { running[name, default: []].append(job) }
        }
        return running
    }
    private static func decodeTelemetry(_ trailer: ArraySlice<Substring>, nodes: [ClusterNode]) -> GPUTelemetrySnapshot? {
        // Base64 separates file bytes from scheduler control lines. The closing marker
        // is written only after the complete payload, even if a prefix is valid JSON.
        let start = trailer.startIndex
        guard trailer.count == 3, trailer[start] == telemetryMarker, trailer[start + 2] == telemetryEndMarker else { return nil }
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
            func field(_ i: Int) -> String { fields[i].trimmingCharacters(in: .whitespaces) }
            let name = field(0), rawState = field(1)
            guard !name.isEmpty else { return nil }
            let state = rawState.trimmingCharacters(in: stateFlagCharacters).lowercased()
            let totals = parseGRES(fields[2]), used = fields.count > 3 ? parseGRES(fields[3]) : nil
            let gres = totals.compactMap { type, row -> GPUResource? in
                guard !allPartitions || row.count > 0 else { return nil }
                let count: Int
                if let used {
                    count = used[type]?.count ?? (totals.count != 1 ? 0 : type == nil
                        ? used.values.reduce(0) { $0 + $1.count } : used[nil]?.count ?? 0)
                } else { count = state == "idle" ? 0 : row.count }
                return GPUHardwareProfile.resource(row.type ?? "GPU", count: row.count, used: count)
            }.sorted(by: GPUResource.primaryFirst)
            let partitions = allPartitions ? partitionNames(fields[7]) : []
            guard !gres.isEmpty || partitions.contains(where: { !$0.lowercased().contains("gpu") }) else { return nil }
            let kind: NodeComputeKind = gres.isEmpty ? .cpu : .gpu
            let (status, label): (NodeStatus, String) = switch state {
            case _ where kind == .cpu && rawState.hasSuffix("*"): (.drain, "Not responding")
            case "drain", "drng", "drned", "draining", "drained", "resv", "reserved",
                 "down", "maint", "boot", "reboot", "fail", "failing": (.drain, state.capitalized)
            default: allocationPresentation(state == "comp" ? "completing" : state)
                ?? (.unknown, allPartitions && fields.count >= 9 && !field(8).isEmpty
                    ? field(8) : state.isEmpty ? "Unknown" : state.capitalized)
            }
            let cpu = fields.count > 4 ? cpuAllocation(fields[4]) : nil
            let memory = SchedulerAllocation.reported(total: fields.count > 5 ? Int(field(5)) : nil,
                                                      allocated: fields.count > 6 ? Int(field(6)) : nil)
            return ClusterNode(name: name, gres: gres, state: state, status: status, stateLabel: label,
                               jobs: [], cpu: cpu, memoryMB: memory, kind: kind, partitions: partitions)
        }
    }
    static func partitionNames(_ text: Substring) -> [String] {
        text.split(separator: ",").compactMap {
            let name = $0.trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "*"))
            return name.isEmpty || name == "(null)" || name == "N/A" ? nil : name
        }
    }
    fileprivate static func jobPartition(_ text: Substring) -> String? {
        partitionNames(text).nonEmpty?.joined(separator: ",")
    }
    private static func cpuAllocation(_ text: Substring) -> SchedulerAllocation? {
        // CPUsState is allocated/idle/other/total. Other cores are not free.
        let fields = text.split(separator: "/", omittingEmptySubsequences: false)
        guard fields.count == 4 else { return nil }
        func number(_ index: Int) -> Int? { Int(fields[index].trimmingCharacters(in: .whitespaces)) }
        return .reported(total: number(3), allocated: number(0), idle: number(1))
    }
    static let stateFlagCharacters = CharacterSet(charactersIn: "*~#%!@^-$+")
    private static func parseGRES(_ text: Substring) -> [String?: JobGPURequest] {
        var resources: [String?: JobGPURequest] = [:]
        var aggregate = 0
        for entry in commaFields(text, open: "(", close: ")") {
            let base = entry.prefix { $0 != "(" }
            let fields = base.split(omittingEmptySubsequences: false) { $0 == ":" || $0 == "=" }
            guard (2...3).contains(fields.count), let last = fields.last,
                  let count = Int(last.trimmingCharacters(in: .whitespaces)).nonNegative else { continue }
            let resource = fields[0].trimmingCharacters(in: .whitespaces).lowercased()
            guard resource == "gpu" || resource == "gres/gpu" else { continue }
            let name = fields.count == 3 ? fields[1].trimmingCharacters(in: .whitespaces) : ""
            let type = name.nonEmpty
            if type == nil, base.contains("=") {
                aggregate = max(aggregate, count)
                continue
            }
            let key = type?.lowercased(), previous = resources[key]
            let (total, overflow) = (previous?.count ?? 0).addingReportingOverflow(count)
            guard !overflow else { continue }
            resources[key] = JobGPURequest(type: previous?.type ?? type, count: total)
        }
        if aggregate > 0 {
            let untyped = resources.values.reduce(aggregate) { $1.type == nil ? $0 : max(0, $0 - $1.count) }
            let (total, overflow) = (resources[nil]?.count ?? 0).addingReportingOverflow(untyped)
            if untyped > 0, !overflow { resources[nil] = JobGPURequest(type: nil, count: total) }
        }
        return resources
    }
    static func parseJobGPURequests(_ text: String) -> [JobGPURequest] {
        parseGRES(text[...]).values.filter { $0.count > 0 }.sorted { ($0.type ?? "") < ($1.type ?? "") }
    }
    private static let jobStateCodes = [
        "PD": "PENDING", "R": "RUNNING", "CF": "CONFIGURING", "CG": "COMPLETING", "S": "SUSPENDED", "ST": "STOPPED", "RS": "RESIZING",
    ]
    static func jobState(_ text: String) -> String {
        let state = text.uppercased()
        return jobStateCodes[state] ?? state
    }
    private static func schedulerValue(_ value: String) -> String? {
        switch value.lowercased() {
        case "", "(null)", "null", "n/a", "none", "unknown", "invalid": nil
        default: value
        }
    }
    static func jobReason(_ raw: String) -> String {
        let value = raw.hasPrefix("(") && raw.hasSuffix(")") ? String(raw.dropFirst().dropLast()) : raw
        return schedulerValue(ClusterIdentity.trimmed(value)) ?? ""
    }
    fileprivate static func placement(_ value: String) -> Set<String>? {
        expandNodeList(value).nonEmpty
    }
    private static func schedulerDate(_ value: String) -> Date? {
        // The SSH command pins UTC; old Slurm time output may omit the zone.
        ISO8601Parsing.date(value) ?? (value.count == 19 ? ISO8601Parsing.date(value + "Z") : nil)
    }
    static func parseJobs(_ text: String, allPartitions: Bool = false) -> [ClusterJob] {
        parseJobs(text.split(whereSeparator: \.isNewline)[...], allPartitions: allPartitions)
    }
    private static func parseJobs(_ lines: ArraySlice<Substring>, allPartitions all: Bool) -> [ClusterJob] {
        lines.compactMap { line in
            let fields = line.split(separator: "|", omittingEmptySubsequences: false)
            guard fields.count >= (all ? 12 : 9) else { return nil }
            func field(_ i: Int) -> String { fields[i].trimmingCharacters(in: .whitespaces) }
            let id = field(0)
            guard !id.isEmpty else { return nil }
            let elapsed = parseDuration(String(fields[4])), limit = parseDuration(String(fields[5]))
            // Old captures used a node count in place of GRES.
            let gres = field(all || fields.count == 9 ? 6 : fields.count - 1)
            let cpus = all ? Int(field(10)).nonNegative : nil
            func optional(_ i: Int) -> String? { all && fields.indices.contains(i) ? schedulerValue(field(i)) : nil }
            let state = jobState(field(3)), pending = state == "PENDING", start = optional(18).flatMap(schedulerDate)
            let requested = pending ? (optional(14) ?? gres) : ""
            return ClusterJob(id: id, user: field(1), name: field(2), state: state, elapsedSeconds: elapsed,
                limitSeconds: limit, remainingSeconds: ClusterJob.remaining(elapsed: elapsed, limit: limit),
                nodeList: field(7), reason: jobReason(field(8)),
                gpuRequests: Int(gres) == nil ? parseJobGPURequests(gres) : nil,
                partition: all ? jobPartition(fields[9]) : nil, cpus: cpus,
                memoryMB: all ? memoryRequestMB(fields[11], cpus: cpus) : nil, dependency: optional(12), reservation: optional(13),
                startTime: pending ? nil : start, startEstimate: pending ? start : nil,
                reqNodes: optional(15).flatMap(placement), schedNodes: optional(16).flatMap(placement),
                requestedNodes: Int(requested).positive,
                submittedAt: optional(17).flatMap(schedulerDate))
        }
    }
    private static func memoryRequestMB(_ field: Substring, cpus: Int?) -> Int? {
        var text = field.trimmingCharacters(in: .whitespaces)[...]
        let perCPU = text.last == "c"
        if perCPU || text.last == "n" { text = text.dropLast() }
        let factor = text.last.flatMap { memoryUnitMB[$0.lowercased()] }
        if factor != nil { text = text.dropLast() }
        guard let amount = Double(text), amount >= 0, let multiplier = perCPU ? cpus : 1 else { return nil }
        return Int(exactly: (amount * (factor ?? 1) * Double(multiplier)).rounded(.up))
    }
    private static let memoryUnitMB: [String: Double] = ["k": 1.0 / 1_024, "m": 1, "g": 1_024, "t": 1_048_576]
    static func expandNodeList(_ raw: String) -> Set<String> {
        let trimmed = ClusterIdentity.trimmed(raw)
        guard schedulerValue(trimmed) != nil else { return [] }
        // A compact hostlist can expand far beyond the transport's byte budget.
        var budget = 16_384, bytesLeft = 4 * 1_024 * 1_024
        var names = Set<String>()
        func expand(_ group: Substring, prefix: String, depth: Int) -> Bool {
            guard depth < 16 else { return false }
            guard let open = group.firstIndex(of: "["),
                  let close = group[open...].firstIndex(of: "]") else {
                let width = prefix.utf8.count + group.utf8.count
                guard budget > 0, width <= bytesLeft else { return false }
                (budget, bytesLeft) = (budget - 1, bytesLeft - width)
                names.insert(prefix + group)
                return true
            }
            let stem = prefix + group[..<open], suffix = group[group.index(after: close)...]
            for component in group[group.index(after: open)..<close].split(separator: ",") {
                let bounds = component.split(separator: "-", maxSplits: 1)
                guard bounds.count == 2, let low = Int(bounds[0]), let high = Int(bounds[1]), low >= 0, low <= high else {
                    guard expand(suffix, prefix: stem + component, depth: depth + 1) else { return false }
                    continue
                }
                let width = bounds[0].count
                guard high - low < budget else { return false }
                for index in low...high {
                    let digits = String(index)
                    let value = stem + String(repeating: "0", count: max(0, width - digits.count)) + digits
                    guard expand(suffix, prefix: value, depth: depth + 1) else { return false }
                }
            }
            return true
        }
        for rawGroup in commaFields(trimmed[...], open: "[", close: "]") {
            let group = rawGroup.trimmingCharacters(in: .whitespaces)
            guard schedulerValue(group) != nil else { continue }
            guard expand(group[...], prefix: "", depth: 0) else { return [] }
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
