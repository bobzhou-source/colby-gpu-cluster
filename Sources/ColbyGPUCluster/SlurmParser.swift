import Foundation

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
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !["UNLIMITED", "INVALID", "NOT_SET", "N/A"].contains(trimmed.uppercased())
        else { return nil }

        let dayParts = trimmed.split(separator: "-", maxSplits: 1).map(String.init)
        let days: Int
        let timeText: String
        if dayParts.count == 2 {
            guard let parsedDays = Int(dayParts[0]) else { return nil }
            days = parsedDays
            timeText = dayParts[1]
        } else {
            days = 0
            timeText = trimmed
        }

        let values = timeText.split(separator: ":").compactMap { Int($0) }
        guard values.count == timeText.split(separator: ":").count else { return nil }
        switch values.count {
        case 3: return days * 86_400 + values[0] * 3_600 + values[1] * 60 + values[2]
        case 2: return days * 86_400 + values[0] * 60 + values[1]
        case 1: return days * 86_400 + values[0]
        default: return nil
        }
    }

    private static func splitSections(_ raw: String) throws -> (
        sinfo: String, squeue: String, sinfoRC: Int32, squeueRC: Int32,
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
        return (
            lines[(sinfoIndex + 1)..<squeueIndex].joined(separator: "\n"),
            lines[(squeueIndex + 1)..<rcIndex].joined(separator: "\n"),
            sinfoRC, squeueRC, allPartitions, lines.suffix(from: rcIndex + 1)
        )
    }

    static func parseSnapshot(
        _ raw: String, now: Date = .now, readTelemetry: Bool = true
    ) throws -> ClusterSnapshot {
        let sections = try splitSections(raw)
        let (sinfoRC, squeueRC) = (sections.sinfoRC, sections.squeueRC)
        if sinfoRC != 0 {
            throw ClusterClientError.invalidResponse(
                "sinfo failed (exit \(sinfoRC)): \(String(sections.sinfo.prefix(200)))"
            )
        }
        if squeueRC != 0 {
            throw ClusterClientError.invalidResponse(
                "squeue failed (exit \(squeueRC)): \(String(sections.squeue.prefix(200)))"
            )
        }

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
        cpuNodes.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        nodes.sort {
            if $0.isIdle != $1.isIdle { return $0.isIdle }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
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
            var seen = Set<String>()
            for name in expandNodeList(job.nodeList) where seen.insert(name).inserted && include(job, name) {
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
              nodes.contains(where: { node in
                telemetry.nodes[node.name]?.devices.contains { device in
                    device.utilizationPercent != nil || device.memoryUsedMiB != nil ||
                        device.memoryTotalMiB != nil || device.powerDrawWatts != nil ||
                        device.temperatureCelsius != nil
                } == true
              })
        else { return nil }
        return telemetry
    }

    static func parseNodes(_ text: String, allPartitions: Bool = false) -> [ClusterNode] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: "|", maxSplits: 8, omittingEmptySubsequences: false)
            guard fields.count >= (allPartitions ? 8 : 3) else { return nil }
            let nodeName = fields[0].trimmingCharacters(in: .whitespaces)
            guard !nodeName.isEmpty else { return nil }
            let rawState = fields[1].trimmingCharacters(in: .whitespaces)
            // `StateCompact` appends flag characters to the base state
            // (`*` not responding, `~` powered down, `#` powering up,
            // `%` powering down, `!` pending power down, `@` pending reboot,
            // `^` reboot issued, `-` planned, `$` maintenance reservation,
            // `+` reservation). Availability comes from the base state.
            let state = rawState.trimmingCharacters(in: Self.stateFlagCharacters).lowercased()
            let totals = parseGRES(String(fields[2]))
            let usedByType = fields.count >= 4 ? parseGRES(String(fields[3])) : nil
            let gres = totals.compactMap { type, resource -> GPUResource? in
                // Legacy GPU blocks retain reported zero-count resource rows.
                guard !allPartitions || resource.count > 0 else { return nil }
                let gpuType = resource.type ?? "GPU"
                let hardware = GPUHardwareProfile.lookup(gpuType)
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
                return GPUResource(
                    gpuType: gpuType, profile: hardware.profile, vramGB: hardware.vramGB,
                    count: count, used: min(count, used)
                )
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
                name: nodeName,
                gres: gres,
                state: state,
                status: statusAndLabel.0,
                stateLabel: statusAndLabel.1,
                jobs: [],
                cpu: cpu,
                memoryMB: memory,
                kind: kind,
                partitions: partitions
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
        func nonNegative(_ text: Substring) -> Int? {
            guard let value = Int(text.trimmingCharacters(in: .whitespaces)), value >= 0 else {
                return nil
            }
            return value
        }
        let total = nonNegative(total)
        let allocated = nonNegative(allocated)
        let idle = nonNegative(idle)
        guard total != nil || allocated != nil || idle != nil else { return nil }
        return SchedulerAllocation(total: total, allocated: allocated, idle: idle)
    }

    static let stateFlagCharacters = CharacterSet(charactersIn: "*~#%!@^-$+")

    /// Slurm uses `gpu[:type]:count` for node GRES and may prefix it with
    /// `gres/` for per-node job requests. Socket/IDX annotations can contain commas.
    private static func parseGRES(_ text: String) -> [String?: JobGPURequest] {
        var resources: [String?: JobGPURequest] = [:]
        var start = text.startIndex
        var end: String.Index?
        var depth = 0

        func parseEntry(through stop: String.Index) {
            let fields = text[start..<(end ?? stop)].split(separator: ":", omittingEmptySubsequences: false)
            guard fields.count == 2 || fields.count == 3,
                  let count = Int(fields[fields.count - 1].trimmingCharacters(in: .whitespaces)),
                  count >= 0 else { return }
            let resource = fields[0].trimmingCharacters(in: .whitespaces).lowercased()
            guard resource == "gpu" || resource == "gres/gpu" else { return }
            let name = fields.count == 3 ? fields[1].trimmingCharacters(in: .whitespaces) : ""
            let type = name.isEmpty ? nil : name
            let key = type?.lowercased()
            let previous = resources[key]
            resources[key] = JobGPURequest(type: previous?.type ?? type, count: (previous?.count ?? 0) + count)
        }

        for index in text.indices {
            switch text[index] {
            case "(":
                if depth == 0 && end == nil { end = index }
                depth += 1
            case ")" where depth > 0:
                depth -= 1
            case "," where depth == 0:
                parseEntry(through: index)
                start = text.index(after: index)
                end = nil
            default: break
            }
        }
        parseEntry(through: text.endIndex)
        return resources
    }

    static func parseJobGPURequests(_ text: String) -> [JobGPURequest] {
        parseGRES(text).values.filter { $0.count > 0 }.sorted { ($0.type ?? "") < ($1.type ?? "") }
    }

    static func parseJobs(_ text: String, allPartitions: Bool = false) -> [ClusterJob] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: "|", omittingEmptySubsequences: false)
            guard fields.count >= (allPartitions ? 12 : 9) else { return nil }
            let id = fields[0].trimmingCharacters(in: .whitespaces)
            guard !id.isEmpty else { return nil }
            let elapsed = parseDuration(String(fields[4]))
            let limit = parseDuration(String(fields[5]))
            let remaining = elapsed.flatMap { elapsed in limit.map { max(0, $0 - elapsed) } }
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
                elapsedSeconds: elapsed,
                limitSeconds: limit,
                remainingSeconds: remaining,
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

        var groups: [String] = []
        var current = ""
        var depth = 0
        for character in trimmed {
            switch character {
            case "[": depth += 1; current.append(character)
            case "]": depth = max(0, depth - 1); current.append(character)
            case "," where depth == 0: groups.append(current); current = ""
            default: current.append(character)
            }
        }
        if !current.isEmpty { groups.append(current) }

        return Set(groups.flatMap { rawGroup -> [String] in
            let group = rawGroup.trimmingCharacters(in: .whitespaces)
            guard let open = group.firstIndex(of: "["), let close = group.lastIndex(of: "]"), open < close else {
                return [group]
            }
            let prefix = String(group[..<open])
            let inner = group[group.index(after: open)..<close]
            return inner.split(separator: ",").flatMap { component -> [String] in
                let bounds = component.split(separator: "-", maxSplits: 1).map(String.init)
                guard bounds.count == 2, let start = Int(bounds[0]), let end = Int(bounds[1]) else {
                    return [prefix + component]
                }
                let width = max(bounds[0].count, bounds[1].count)
                return (min(start, end)...max(start, end)).map {
                    prefix + String(format: "%0\(width)d", $0)
                }
            }
        })
    }
}
