import Foundation

enum SlurmParser {
    static let sinfoMarker = "===SINFO==="
    static let squeueMarker = "===SQUEUE==="
    static let rcMarker = "===RC==="
    static let telemetryMarker = "===TELEMETRY==="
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
        sinfo: String, squeue: String, sinfoRC: Int32, squeueRC: Int32, trailer: ArraySlice<Substring>
    ) {
        let lines = raw.split(whereSeparator: \.isNewline)
        guard let sinfoIndex = lines.firstIndex(where: {
            $0.trimmingCharacters(in: .whitespaces) == sinfoMarker
        }), let squeueIndex = lines.suffix(from: sinfoIndex + 1).firstIndex(where: {
            $0.trimmingCharacters(in: .whitespaces) == squeueMarker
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
            sinfoRC, squeueRC, lines.suffix(from: rcIndex + 1)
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

        var nodes = parseNodes(sections.sinfo)
        guard !nodes.isEmpty else {
            throw ClusterClientError.invalidResponse("SLURM returned no GPU nodes for partition gpu.")
        }
        let jobs = parseJobs(sections.squeue)
        let runningNodeLists = Dictionary(
            uniqueKeysWithValues: jobs.map { ($0.id, expandNodeList($0.nodeList)) }
        )

        for index in nodes.indices {
            nodes[index].jobs = jobs.filter { job in
                job.state == "RUNNING" && (runningNodeLists[job.id] ?? []).contains(nodes[index].name)
            }
        }

        let pending = jobs
            .filter { $0.state == "PENDING" }
            .map {
                PendingJob(
                    id: $0.id,
                    user: $0.user,
                    name: $0.name,
                    reason: $0.reason.isEmpty ? "Pending" : $0.reason,
                    limitSeconds: $0.limitSeconds,
                    gpuRequests: $0.gpuRequests
                )
            }
            .sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }

        nodes.sort {
            if $0.isIdle != $1.isIdle { return $0.isIdle }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        let telemetry = readTelemetry ? decodeTelemetry(sections.trailer, nodes: nodes) : nil
        return ClusterSnapshot(generatedAt: now, nodes: nodes, pending: pending, telemetry: telemetry)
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

    static func parseNodes(_ text: String) -> [ClusterNode] {
        text.components(separatedBy: .newlines).compactMap { line in
            let fields = line.split(separator: "|", omittingEmptySubsequences: false)
            guard fields.count >= 3 else { return nil }
            let nodeName = fields[0].trimmingCharacters(in: .whitespaces)
            let rawState = fields[1].trimmingCharacters(in: .whitespaces)
            // `StateCompact` appends flag characters to the base state
            // (`*` not responding, `~` powered down, `#` powering up,
            // `%` powering down, `!` pending power down, `@` pending reboot,
            // `^` reboot issued, `-` planned, `$` maintenance reservation,
            // `+` reservation). Availability comes from the base state.
            let state = rawState.trimmingCharacters(in: Self.stateFlagCharacters).lowercased()
            let totals = parseGRES(String(fields[2]))
            let usedByType = fields.count >= 4 ? parseGRES(String(fields[3])) : nil
            let gres = totals.map { type, resource in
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
            guard !gres.isEmpty else { return nil }

            let statusAndLabel: (NodeStatus, String) = switch state {
            case "idle": (.idle, "Idle")
            case "mix": (.partial, "Partial")
            case "alloc", "comp": (.busy, state == "comp" ? "Completing" : "Allocated")
            case "drain", "drng", "drned", "resv", "down", "maint", "boot": (.drain, state.capitalized)
            default: (.unknown, state.isEmpty ? "Unknown" : state.capitalized)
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
                memoryMB: memory
            )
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

    static func parseJobs(_ text: String) -> [ClusterJob] {
        text.components(separatedBy: .newlines).compactMap { line in
            let fields = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 9 else { return nil }
            let elapsed = parseDuration(fields[4])
            let limit = parseDuration(fields[5])
            let remaining = elapsed.flatMap { elapsed in limit.map { max(0, $0 - elapsed) } }
            // Older SSH captures put `%D` (node count) in this slot, not `%b`.
            let gres = (fields.count > 9 ? fields[fields.count - 1] : fields[6])
                .trimmingCharacters(in: .whitespaces)
            let gpuRequests = Int(gres) == nil
                ? parseGRES(gres).values.filter { $0.count > 0 }.sorted { ($0.type ?? "") < ($1.type ?? "") }
                : nil
            return ClusterJob(
                id: fields[0].trimmingCharacters(in: .whitespaces),
                user: fields[1].trimmingCharacters(in: .whitespaces),
                name: fields[2].trimmingCharacters(in: .whitespaces),
                state: fields[3].trimmingCharacters(in: .whitespaces),
                elapsedSeconds: elapsed,
                limitSeconds: limit,
                remainingSeconds: remaining,
                nodeList: fields[7].trimmingCharacters(in: .whitespaces),
                reason: fields[8].trimmingCharacters(in: CharacterSet(charactersIn: " ()")),
                gpuRequests: gpuRequests
            )
        }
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

        return Set(groups.flatMap { group -> [String] in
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
