import Foundation
import XCTest
@testable import ColbyGPUCluster

final class ClusterClientTests: XCTestCase {
    func testDefaultArgumentsUseTheHarnessSharedMasterAndKeepalive() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let arguments = SSHCommandRunner.defaultArguments(host: "login.example.edu", script: "echo hi")

        XCTAssertTrue(arguments.contains("BatchMode=yes"))
        XCTAssertTrue(arguments.contains("ConnectTimeout=10"))
        XCTAssertTrue(arguments.contains("ServerAliveInterval=15"))
        XCTAssertTrue(arguments.contains("ServerAliveCountMax=3"))

        XCTAssertTrue(arguments.contains("ControlMaster=auto"))
        XCTAssertTrue(arguments.contains("ControlPersist=8h"))
        let pathIndex = arguments.firstIndex(of: "-S").map { $0 + 1 }
        XCTAssertEqual(pathIndex.map { arguments[$0] }, "\(home)/.ssh/cm-%r@%h:%p")

        XCTAssertEqual(arguments.suffix(3), ["--", "login.example.edu", "echo hi"])
    }

    @MainActor
    func testFetchRunsSchedulerAndReadsOnlyAnOwnedRegularBoundedCache() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cache = root.appendingPathComponent("cache")
        let feed = cache.appendingPathComponent("telemetry-latest.json")
        let otherFeed = root.appendingPathComponent("other.json")
        let invocations = root.appendingPathComponent("invocations")
        try files.createDirectory(at: cache, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }

        let client = ClusterClient(runner: SSHCommandRunner(executableURL: URL(fileURLWithPath: "/bin/sh")) { _, script in
            // Redirect only the fixed /tmp path so this exercises the actual remote
            // script without reading or modifying the running user's cache.
            let isolatedScript = script.replacingOccurrences(of: "\"/tmp/mleh-cache-${uid}\"", with: "\"$1\"")
            let scheduler = """
            printf x >> "$2"
            sinfo() {
                [ "$#" -eq 3 ] && [ "$1" = -N ] && [ "$2" = -h ] &&
                [ "$3" = '--Format=NodeHost:|,StateCompact:|,Gres:|,GresUsed:|,CPUsState:|,Memory:|,AllocMem:|,Partition:|,Reason:' ] || return 2
                printf '%s\\n' 'n1|mix|gpu:H200:1|gpu:H200:1|16/48/0/64|515000|128000|gpu|none' \\
                    'n3|mix|(null)|(null)|32/96/0/128|262144|65536|normal*|none'
            }
            squeue() {
                [ "$#" -eq 3 ] && [ "$1" = -h ] && [ "$2" = -o ] &&
                [ "$3" = '%i|%u|%j|%T|%M|%l|%b|%N|%R|%P|%C|%m|%E|%v' ] || return 2
                printf '%s\\n' '1|alice|train|RUNNING|1:00|2:00|gres/gpu:h200:1|n1|n1|gpu|16|125G' \\
                    '2|bob|preprocess|RUNNING|1:00|2:00|(null)|n3|n3|normal|32|64G' \\
                    '3|alice|train-next|PENDING|0:00|2:00|gres/gpu:h200:1||Dependency|gpu|16|125G|afterok:1|' \\
                    '4|alice|reserved|PENDING|0:00|2:00|gres/gpu:h200:1||Reservation|gpu|16|125G||workshop'
            }
            scontrol() {
                [ "$*" = '-o show reservation' ] || return 2
                printf '%s\\n' 'ReservationName=workshop Nodes=n1 Users=alice'
            }
            """
            return ["-c", scheduler + "\n" + isolatedScript, "fake-ssh", cache.path, invocations.path]
        })

        let missing = try await client.fetch(host: "unused")
        XCTAssertNil(missing.telemetry)
        XCTAssertEqual(missing.nodes.first?.cpu, SchedulerAllocation(total: 64, allocated: 16, idle: 48))
        XCTAssertEqual(missing.nodes.first?.memoryMB, SchedulerAllocation(total: 515_000, allocated: 128_000))
        XCTAssertEqual(missing.nodes.first?.jobs.first?.requestedGPUCount, 1)
        XCTAssertEqual(missing.pending.first { $0.id == "3" }?.dependency, "afterok:1")
        XCTAssertEqual(missing.pending.first { $0.id == "4" }?.reservation, "workshop")
        XCTAssertEqual(missing.reservationNodes?["workshop"], ["n1"])
        XCTAssertEqual(missing.cpuNodes.first?.partitions, ["normal"])
        XCTAssertEqual(missing.cpuNodes.first?.cpu, SchedulerAllocation(total: 128, allocated: 32, idle: 96))
        XCTAssertEqual(missing.cpuNodes.first?.jobs.first?.memoryMB, 65_536)

        let sample = """
        {"timestamp":"2026-01-01T00:00:00Z","nodes":[
          {"node":"n1","gpus":[{"index":0,"name":"H200","utilization_percent":33}]}
        ]}
        """
        var payload = Data(sample.utf8)
        payload.append(Data(repeating: 0x20, count: SlurmParser.maximumTelemetryBytes - payload.count))
        try payload.write(to: feed)
        let attached = try await client.fetch(host: "unused")
        XCTAssertEqual(attached.telemetry?.nodes["n1"]?.utilizationPercent, 33)
        XCTAssertEqual(attached.nodes, missing.nodes)

        payload.append(0x20)
        try payload.write(to: feed)
        let tooLarge = try await client.fetch(host: "unused")
        XCTAssertNil(tooLarge.telemetry)
        XCTAssertEqual(tooLarge.nodes, missing.nodes)

        try files.removeItem(at: feed)
        try Data(sample.utf8).write(to: otherFeed)
        try files.createSymbolicLink(at: feed, withDestinationURL: otherFeed)
        let linkedFile = try await client.fetch(host: "unused")
        XCTAssertNil(linkedFile.telemetry)
        XCTAssertEqual(linkedFile.nodes, missing.nodes)

        try files.removeItem(at: feed)
        try Data(sample.utf8).write(to: feed)
        let otherCache = root.appendingPathComponent("other-cache")
        try files.moveItem(at: cache, to: otherCache)
        try files.createSymbolicLink(at: cache, withDestinationURL: otherCache)
        let linkedDirectory = try await client.fetch(host: "unused")
        XCTAssertNil(linkedDirectory.telemetry)
        XCTAssertEqual(linkedDirectory.nodes, missing.nodes)
        XCTAssertEqual(try Data(contentsOf: invocations), Data("xxxxx".utf8))
    }
}
