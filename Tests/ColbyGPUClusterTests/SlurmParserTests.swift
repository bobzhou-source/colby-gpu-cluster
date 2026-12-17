import Foundation
import XCTest
@testable import ColbyGPUCluster

final class SlurmParserTests: XCTestCase {
    func testW43DependencyEdges() {
        let edges = DependencyEdge.parse("afterok:1:2,afterany:3_*(unfulfilled)?after:4+3,singleton,afterok:bad")
        XCTAssertEqual(edges.map(\.jobID), ["1", "2", "3", "4", ""])
        XCTAssertEqual(edges.map(\.kind), [.afterok, .afterok, .afterany, .after, .singleton])
        XCTAssertEqual(edges[2].state, "unfulfilled")
    }
    private let liveResponse = """
    ===SINFO===
    n2|mix|gpu:L40S:1|gpu:L40S:1(IDX:0)
    n7|mix|gpu:L4:1|gpu:L4:0(IDX:N/A)
    n8|idle|gpu:L4:1|gpu:L4:0(IDX:N/A)
    n10|mix|gpu:A100:1,gpu:1g.20gb:4|gpu:A100:1(IDX:0),gpu:1g.20gb:0(IDX:N/A)
    n14|down*|gpu:1g.20gb:4|gpu:1g.20gb:0(IDX:N/A)
    n15|drain|gpu:H200:1,gpu:HEQ:12|gpu:H200:0(IDX:N/A),gpu:HEQ:0(IDX:N/A)
    n16|mix|gpu:RTX:1,gpu:HEQ:12|gpu:RTX:1(IDX:0),gpu:HEQ:0(IDX:N/A)
    ===SQUEUE===
    ===RC=== 0 0
    """

    func testDurationFormats() {
        XCTAssertEqual(SlurmParser.parseDuration("45"), 45)
        XCTAssertEqual(SlurmParser.parseDuration("12:34"), 754)
        XCTAssertEqual(SlurmParser.parseDuration("01:02:03"), 3_723)
        XCTAssertEqual(SlurmParser.parseDuration("2-01:00:00"), 176_400)
        XCTAssertNil(SlurmParser.parseDuration("UNLIMITED"))
        XCTAssertNil(SlurmParser.parseDuration("bad"))
    }

    func testParsesAndJoinsClusterSnapshot() throws {
        let raw = """
        ===SINFO===
        gpu01|idle|gpu:A100:1(S:0-3)|gpu:A100:0(IDX:N/A)
        gpu02|alloc|gpu:H200:1|gpu:H200:1(IDX:0)
        gpu03|drain*|gpu:L40S:1|gpu:L40S:0(IDX:N/A)
        cpu01|idle|(null)|(null)
        ===SQUEUE===
        100|alice|train|RUNNING|01:00:00|04:00:00|1|gpu02|gpu02
        101|bob|eval|PENDING|00:00|02:00:00|1||Resources
        ===RC=== 0 0
        """

        let snapshot = try SlurmParser.parseSnapshot(
            raw,
            now: Date(timeIntervalSince1970: 1_000)
        )

        XCTAssertEqual(snapshot.nodes.count, 3)
        XCTAssertEqual(snapshot.freeGPUs, 1)
        XCTAssertEqual(snapshot.pending.count, 1)
        XCTAssertTrue(snapshot.cpuNodes.isEmpty)
        XCTAssertTrue(snapshot.cpuPending.isEmpty)
        XCTAssertEqual(snapshot.nodes[0].name, "gpu01")
        XCTAssertEqual(snapshot.nodes[0].vramGB, 80)

        let h200 = try XCTUnwrap(snapshot.nodes.first { $0.name == "gpu02" })
        XCTAssertEqual(h200.jobs.first?.user, "alice")
        XCTAssertEqual(h200.freeInSeconds, 10_800)

        let drained = try XCTUnwrap(snapshot.nodes.first { $0.name == "gpu03" })
        XCTAssertEqual(drained.status, .drain)
    }

    func testSinfoParsesExplicitCPUAndMemoryAllocationWithoutGuessing() throws {
        let snapshot = try SlurmParser.parseSnapshot("""
        ===SINFO===
        legacy|idle|gpu:H200:1|gpu:H200:0
        partial|mix|gpu:H200:1|gpu:H200:1| -1/48/16/64 | 515000 | N/A
        known|mix|gpu:H200:1|gpu:H200:1| 16/40/8/64 | 515000 | 128000
        zero|idle|gpu:H200:1|gpu:H200:0| 0/64/0/64 | N/A | 0
        unknown|down|gpu:H200:1|gpu:H200:0| N/A | -1 | N/A
        ===SQUEUE===
        ===RC=== 0 0
        """)
        let nodes = Dictionary(uniqueKeysWithValues: snapshot.nodes.map { ($0.name, $0) })
        XCTAssertEqual(nodes["known"]?.cpu, SchedulerAllocation(total: 64, allocated: 16, idle: 40))
        XCTAssertEqual(nodes["known"]?.cpu?.free, 40, "Slurm's eight other cores are not idle")
        XCTAssertEqual(nodes["known"]?.memoryMB, SchedulerAllocation(total: 515_000, allocated: 128_000))
        XCTAssertEqual(nodes["partial"]?.cpu, SchedulerAllocation(total: 64, allocated: nil, idle: 48))
        XCTAssertEqual(nodes["partial"]?.memoryMB, SchedulerAllocation(total: 515_000, allocated: nil))
        XCTAssertEqual(nodes["zero"]?.cpu, SchedulerAllocation(total: 64, allocated: 0, idle: 64))
        XCTAssertEqual(nodes["zero"]?.memoryMB, SchedulerAllocation(total: nil, allocated: 0))
        for name in ["legacy", "unknown"] {
            let node = try XCTUnwrap(nodes[name])
            XCTAssertNil(node.cpu)
            XCTAssertNil(node.memoryMB)
        }
    }

    func testParsesLiveSinfoResourceCountsAndAvailability() throws {
        let snapshot = try SlurmParser.parseSnapshot(liveResponse)
        let n10 = try XCTUnwrap(snapshot.nodes.first { $0.name == "n10" })
        let a100 = try XCTUnwrap(n10.gres.first { $0.profile == "a100" })
        let mig = try XCTUnwrap(n10.gres.first { $0.profile == "mig" })
        let n15 = try XCTUnwrap(snapshot.nodes.first { $0.name == "n15" })

        XCTAssertEqual(n10.gres.count, 2)
        XCTAssertEqual(a100.count, 1)
        XCTAssertEqual(a100.used, 1)
        XCTAssertEqual(a100.free, 0)
        XCTAssertEqual(mig.count, 4)
        XCTAssertEqual(mig.used, 0)
        XCTAssertEqual(mig.free, 4)
        XCTAssertEqual(n10.freeGPUCount, 4)
        XCTAssertTrue(try XCTUnwrap(snapshot.nodes.first { $0.name == "n7" }).isIdle)
        XCTAssertFalse(try XCTUnwrap(snapshot.nodes.first { $0.name == "n2" }).isIdle)
        XCTAssertEqual(n15.freeGPUCount, 0)
        XCTAssertEqual(n15.gres.map(\.gpuType), ["H200", "HEQ"])
        XCTAssertEqual(n15.gres.last?.vramGB, 0)
    }

    func testLiveSinfoSnapshotTotalsCountAllResources() throws {
        let snapshot = try SlurmParser.parseSnapshot(liveResponse)

        XCTAssertEqual(snapshot.freeGPUs, 18)
        XCTAssertEqual(snapshot.totalGPUs, 38)
    }

    func testLiveSinfoMIGTierContainsN10FreeEntry() throws {
        let snapshot = try SlurmParser.parseSnapshot(liveResponse)
        let migSection = try XCTUnwrap(snapshot.tierSections.first { $0.tier == .mig })
        let entry = try XCTUnwrap(migSection.entries.first { $0.node.name == "n10" })

        XCTAssertEqual(entry.gres.profile, "mig")
        XCTAssertEqual(entry.gres.free, 4)
    }

    func testGenericAndUnknownGRESKeepAccurateCountsAndFullGPUPrimary() throws {
        let nodes = SlurmParser.parseNodes("""
        g1|mix|gpu:1g.20gb:4(S:0,2),gpu:B200:2,gpu:b200:2|gpu:1g.20gb:1(IDX:0),gres/gpu:b200:2(IDX:0,2)
        g2|mix|gpu:6|gres/gpu:2(IDX:0,4)
        g3|mix|gpu:H200:4|gpu:1
        g4|mix|gpu:A100:4,gpu:L4:1|gpu:A100:7(IDX:0-3)
        g5|alloc|gpu:L4:1|(null)
        g6|mix|gres/gpu:4|gpu:H200:1
        g7|idle|gpu:1g.20gb:1,gpu:B200:1,gpu:A100:1
        """)
        let byName = Dictionary(uniqueKeysWithValues: nodes.map { ($0.name, $0) })
        let mixed = try XCTUnwrap(byName["g1"])
        XCTAssertEqual(mixed.gres.map(\.gpuType), ["B200", "1g.20gb"])
        XCTAssertEqual(mixed.gres.map(\.used), [2, 1])
        XCTAssertEqual(mixed.gpuCount, 4)
        XCTAssertEqual(mixed.vramGB, 0)
        let untyped = try XCTUnwrap(byName["g2"])
        XCTAssertEqual(untyped.totalGPUCount, 6)
        XCTAssertEqual(untyped.freeGPUCount, 4)
        XCTAssertEqual(untyped.vramGB, 0)
        XCTAssertEqual(byName["g3"]?.freeGPUCount, 3)
        XCTAssertEqual(byName["g4"]?.gres.map(\.used), [4, 0])
        XCTAssertEqual(byName["g5"]?.freeGPUCount, 1)
        XCTAssertEqual(byName["g6"]?.freeGPUCount, 3)
        XCTAssertEqual(byName["g7"]?.gres.map(\.gpuType), ["A100", "B200", "1g.20gb"])
    }

    func testRunningAndPendingRequestsParseSqueueGres() throws {
        let snapshot = try SlurmParser.parseSnapshot("""
        ===SINFO===
        g1|mix|gpu:H200:4|gpu:H200:2(IDX:0-1)
        ===SQUEUE===
        100|alice|train|RUNNING|01:00:00|04:00:00|gres/gpu:2|g1|g1
        101|bob|eval|PENDING|00:00|02:00:00|1||(Resources)|gres/gpu:H200:1,gres/gpu:B200:3
        102|carol|legacy|PENDING|00:00|02:00:00|1||Priority
        ===RC=== 0 0
        """)
        let running = try XCTUnwrap(snapshot.nodes.first?.jobs.first)
        XCTAssertEqual(running.gpuRequests, [.init(type: nil, count: 2)])
        XCTAssertEqual(running.requestedGPUCount, 2)
        let pending = try XCTUnwrap(snapshot.pending.first)
        XCTAssertEqual(pending.reason, "Resources")
        XCTAssertEqual(pending.gpuRequests, [.init(type: "B200", count: 3), .init(type: "H200", count: 1)])
        XCTAssertEqual(pending.requestedGPUCount, 4)
        XCTAssertNil(snapshot.pending.last?.requestedGPUCount)
        XCTAssertEqual(try JSONDecoder().decode(ClusterSnapshot.self, from: JSONEncoder().encode(snapshot)), snapshot)
    }

    func testRejectsFailedSinfoReturnCode() {
        assertParseError(
            liveResponse.replacingOccurrences(of: "===RC=== 0 0", with: "===RC=== 1 0"),
            contains: "sinfo failed"
        )
    }

    func testRejectsTruncatedResponseWithoutReturnCode() {
        assertParseError(
            liveResponse.replacingOccurrences(of: "===RC=== 0 0", with: ""),
            contains: "Truncated"
        )
    }

    func testRejectsSuccessfulResponseWithNoGPUNodes() {
        assertParseError(
            """
            ===SINFO===
            cpu01|idle|(null)|(null)
            ===SQUEUE===
            ===RC=== 0 0
            """,
            contains: "no GPU nodes"
        )
    }

    func testAllPartitionsDeduplicatesHostsAndKeepsGPUAndCPUJobsSeparate() throws {
        let snapshot = try SlurmParser.parseSnapshot("""
        ===SINFO_ALL===
        g1|mix|gpu:H200:2|gpu:H200:1|4/60/0/64|262144|32768|gpu|none
        g1|mix|gpu:H200:2|gpu:H200:1|4/60/0/64|262144|32768|normal*|none
        n3|mix|licenses:special:1|(null)|32/28/4/64|262144|65536|normal*|none
        n3|mix|(null)|(null)|32/28/4/64|262144|65536|debug|none
        n4|down*|gpu:0|(null)|0/0/48/48|131072|0|normal*,debug|node offline
        phantom|idle|gpu:H200:0|(null)|0/8/0/8|1024|0|gpu|none
        ===SQUEUE_ALL===
        100|alice|train|RUNNING|1:00|2:00|gres/gpu:H200:1|g1|g1|gpu|4|32G
        101|bob|preprocess|RUNNING|1:00|2:00|(null)|n[3-4]|n[3-4]|normal*|32|2Gc
        102|bob|nextCPU|PENDING|0:00|2:00|license:2||(Resources)|normal*,debug|8|512M
        103|alice|nextGPU|PENDING|0:00|2:00|gres/gpu:H200:1||(Priority)|normal|4|32G
        104|carol|nextGPU|PENDING|0:00|2:00|(null)||(Priority)|normal,gpu*|4|N/A
        105|dan|gpuCannotUseCPULane|RUNNING|1:00|2:00|gres/gpu:H200:1|n3|n3|normal|4|32G
        106|dan|nextCPU|PENDING|0:00|2:00|(null)|n3|(Resources)||16|8G
        ===RC=== 0 0
        """)
        XCTAssertEqual(snapshot.nodes.map(\.name), ["g1"])
        XCTAssertEqual(snapshot.nodes.first?.partitions, ["gpu", "normal"])
        XCTAssertEqual(snapshot.nodes.first?.jobs.map(\.id), ["100"])
        XCTAssertEqual(snapshot.cpuNodes.map(\.name), ["n3", "n4"])
        let n3 = try XCTUnwrap(snapshot.cpuNodes.first)
        XCTAssertEqual(n3.kind, .cpu)
        XCTAssertTrue(n3.gres.isEmpty)
        XCTAssertEqual(n3.partitions, ["normal", "debug"])
        XCTAssertEqual(n3.cpu, .init(total: 64, allocated: 32, idle: 28))
        XCTAssertEqual(n3.memoryMB, .init(total: 262_144, allocated: 65_536))
        XCTAssertEqual(n3.jobs.map(\.id), ["101"])
        XCTAssertEqual(n3.jobs.first?.memoryMB, 65_536)
        XCTAssertEqual(snapshot.cpuNodes.last?.status, .drain)
        XCTAssertEqual(snapshot.cpuNodes.last?.jobs.map(\.id), ["101"])
        XCTAssertEqual(snapshot.pending.map(\.id), ["103", "104"])
        XCTAssertEqual(snapshot.cpuPending.map(\.id), ["102", "106"])
        let pending = try XCTUnwrap(snapshot.cpuPending.first)
        XCTAssertEqual(pending.partition, "normal,debug")
        XCTAssertEqual(pending.reason, "Resources")
        XCTAssertEqual(pending.cpus, 8)
        XCTAssertEqual(pending.memoryMB, 512)
        XCTAssertNil(snapshot.pending.last?.memoryMB)
        XCTAssertEqual(snapshot.headline.secondary, "2 commuters at the bridge")
    }

    func testAllPartitionsAcceptsCPUOnlyObservation() throws {
        let snapshot = try SlurmParser.parseSnapshot("""
        ===SINFO_ALL===
        n3|idle|(null)|(null)|0/64/0/64|65536|0|normal*|none
        ===SQUEUE_ALL===
        42|bob|preprocess|PENDING|0:00|2:00|(null)||(Resources)|normal|16|16G
        ===RC=== 0 0
        """)
        XCTAssertTrue(snapshot.nodes.isEmpty)
        XCTAssertEqual(snapshot.cpuNodes.map(\.name), ["n3"])
        XCTAssertTrue(snapshot.gpuPending.isEmpty)
        XCTAssertEqual(snapshot.cpuPending.map(\.id), ["42"])
        XCTAssertEqual(snapshot.menuBarAvailabilityText, ClusterSnapshot.empty.menuBarAvailabilityText)
        XCTAssertEqual(snapshot.headline, ClusterSnapshot.empty.headline)
    }

    func testTelemetryTrailerDecodesSampleWithoutChangingSchedulerData() throws {
        let baseline = try SlurmParser.parseSnapshot(liveResponse)
        XCTAssertNil(baseline.telemetry)
        let snapshot = try SlurmParser.parseSnapshot(liveResponse + "\n" + telemetryFrame(Data(telemetryJSON.utf8)))
        let telemetry = try XCTUnwrap(snapshot.telemetry)

        XCTAssertEqual(snapshot.nodes, baseline.nodes)
        XCTAssertEqual(snapshot.pending, baseline.pending)
        XCTAssertEqual(telemetry.sampledAt, Date(timeIntervalSince1970: 1_767_225_600))
        XCTAssertEqual(telemetry.nodes["n2"]?.utilizationPercent, 0)
        XCTAssertNil(telemetry.nodes["n2"]?.devices.first?.index,
                     "An overflowing hardware index cannot be attributed to GPU zero.")
    }

    func testIncompleteOrMisplacedTelemetryFrameDoesNotChangeSchedulerSuccess() throws {
        let payload = Data(telemetryJSON.utf8)
        let frame = telemetryFrame(payload)
        let afterRC = liveResponse + "\n"
        let beforeRC = liveResponse.replacingOccurrences(of: "===RC=== 0 0", with: frame + "\n===RC=== 0 0")
        let truncated = "\(SlurmParser.telemetryMarker)\n\(payload.base64EncodedString())"
        for raw in [beforeRC, afterRC + truncated, afterRC + frame + "\nunframed output"] {
            let snapshot = try SlurmParser.parseSnapshot(raw)
            XCTAssertEqual(snapshot.nodes.count, 7)
            XCTAssertNil(snapshot.telemetry)
        }
        assertParseError(
            liveResponse.replacingOccurrences(of: "===RC=== 0 0", with: "===RC=== 0 1") + "\n" + frame,
            contains: "squeue failed"
        )
    }

    func testMalformedUnusableOrOversizedTelemetryDoesNotChangeSchedulerSuccess() throws {
        var oversized = Data(telemetryJSON.utf8)
        oversized.append(Data(repeating: 0x20, count: SlurmParser.maximumTelemetryBytes + 1 - oversized.count))
        let samples = [
            "{",
            #"{"samples":[]}"#,
            telemetryJSON.replacingOccurrences(of: "2026-01-01T00:00:00Z", with: "not a timestamp"),
            telemetryJSON.replacingOccurrences(of: #""node":"n2""#, with: #""node":"other""#),
            telemetryJSON.replacingOccurrences(of: #""utilization_percent":0"#, with: #""utilization_percent":101"#),
        ]
        for payload in samples.map({ Data($0.utf8) }) + [oversized] {
            let snapshot = try SlurmParser.parseSnapshot(liveResponse + "\n" + telemetryFrame(payload))
            XCTAssertEqual(snapshot.nodes.count, 7)
            XCTAssertNil(snapshot.telemetry)
        }
    }

    func testExpandsSlurmHostlists() {
        XCTAssertEqual(SlurmParser.expandNodeList("n[2,7-8,10]"), Set(["n2", "n7", "n8", "n10"]))
        XCTAssertEqual(SlurmParser.expandNodeList("n[01-03]"), Set(["n01", "n02", "n03"]))
        XCTAssertEqual(SlurmParser.expandNodeList("n2,n10"), Set(["n2", "n10"]))
        XCTAssertEqual(SlurmParser.expandNodeList("n[8-10],rack[1-2]n[01,03]"),
                       ["n8", "n9", "n10", "rack1n01", "rack1n03", "rack2n01", "rack2n03"])
        XCTAssertEqual(SlurmParser.expandNodeList("(null)"), Set<String>())
    }

    func testJobOnN1DoesNotAttachToN10() throws {
        let snapshot = try SlurmParser.parseSnapshot(
            """
            ===SINFO===
            n1|alloc|gpu:A100:1|gpu:A100:1(IDX:0)
            n10|alloc|gpu:A100:1|gpu:A100:1(IDX:0)
            ===SQUEUE===
            100|alice|train|RUNNING|01:00:00|04:00:00|1|n1|n1
            ===RC=== 0 0
            """
        )

        XCTAssertEqual(try XCTUnwrap(snapshot.nodes.first { $0.name == "n1" }).jobs.map(\.id), ["100"])
        XCTAssertTrue(try XCTUnwrap(snapshot.nodes.first { $0.name == "n10" }).jobs.isEmpty)
    }

    func testRejectsUnmarkedOutput() {
        XCTAssertThrowsError(try SlurmParser.parseSnapshot("ssh: host not found"))
    }

    func testOptionalReservationObservationDistinguishesEmptyFromUnavailable() throws {
        XCTAssertNil(try SlurmParser.parseSnapshot(liveResponse).reservations)
        let observed = liveResponse + "\n===RESERVATIONS===\n"
        XCTAssertEqual(try SlurmParser.parseSnapshot(observed).reservations, [])
        XCTAssertNil(try SlurmParser.parseSnapshot(observed, readReservations: false).reservations)
    }

    @MainActor
    func testSSHTerminalStatesReconcileWithoutEnteringTheLiveQueue() throws {
        let now = Date(timeIntervalSinceReferenceDate: 710_000_000)
        let states = ["COMPLETED", "FAILED", "OUT_OF_MEMORY", "TIMEOUT", "CANCELLED", "NODE_FAIL", "PREEMPTED"]
        let ids = (100...106).map { String($0) }
        func running(_ id: String) -> String { "\(id)|alice|train|RUNNING|1:00|31:00|gpu:H200:1|n1|n1" }
        func poll(_ jobs: [String], used: Int, offset: TimeInterval, trailer: String = "") throws -> ClusterSnapshot {
            try SlurmParser.parseSnapshot("""
            ===SINFO===
            n1|mix|gpu:H200:12|gpu:H200:\(used)(IDX:\(used == 1 ? "0" : "0-9"))
            ===SQUEUE===
            \(jobs.joined(separator: "\n"))
            ===RC=== 0 0
            \(trailer)
            """, now: now + offset)
        }
        let before = try poll((100...109).map { running(String($0)) }, used: 10, offset: 0)
        let rows = zip(ids, states).map { "\($0.0)|\($0.1)" } + [
            "100|COMPLETED", "107|PREEMPTED", "108|FAILED", "109|COMPLETED", "109|PENDING", "109|COMPLETED",
        ]
        let after = try poll(["107|alice|requeued|PENDING|0:00|31:00|1||Priority", running("108")],
                             used: 1, offset: 1, trailer: terminalFrame(rows.joined(separator: "\n")))
        XCTAssertEqual(after.terminalStates, Dictionary(uniqueKeysWithValues:
            Array(zip(ids, states)) + [("107", "PREEMPTED"), ("108", "FAILED")]))
        XCTAssertEqual(after.nodes.flatMap(\.jobs).map(\.id), ["108"])
        XCTAssertEqual(after.pending.map(\.id), ["107"])
        XCTAssertTrue(after.cpuNodes.flatMap(\.jobs).isEmpty)
        XCTAssertTrue(after.cpuPending.isEmpty)

        let city = CityScape.build(snapshot: before)
        func reconcile(_ snapshot: ClusterSnapshot, on world: CityWorldSimulation, hubEvents: [HubWatchEvent] = []) {
            world.reconcile(scape: city.updatingActivity(from: snapshot), date: snapshot.generatedAt,
                            reduceMotion: true, observation: .init(snapshot: snapshot, hubEvents: hubEvents))
        }
        func outcomes(_ world: CityWorldSimulation) -> [String] {
            world.recentEvents.compactMap { stamp in
                switch stamp.event {
                case let .jobCompleted(job, _, true, _, true): "\(job.id):COMPLETED"
                case let .jobFailedOrCancelled(job, _, state): "\(job.id):\(state)"
                case let .departedUnknown(job, _): "\(job.id):UNKNOWN"
                default: nil
                }
            }.sorted()
        }
        let world = CityWorldSimulation()
        reconcile(before, on: world)
        reconcile(after, on: world)
        let expected = zip(ids, states).map { "\($0.0):\($0.1)" } + ["109:UNKNOWN"]
        XCTAssertEqual(outcomes(world), expected)
        var repeated = after
        repeated.generatedAt += 1
        reconcile(repeated, on: world)
        XCTAssertEqual(outcomes(world), expected)

        for incomplete in [true, false] {
            var partial = after
            if incomplete { partial.incomplete = ["snapshot.jobs"] }
            else { partial.queuePublished = false }
            let world = CityWorldSimulation()
            reconcile(before, on: world)
            reconcile(partial, on: world, hubEvents: [.init(type: .jobTerminal, jobID: "100", state: "CANCELLED by 42")])
            XCTAssertEqual(outcomes(world), ["100:CANCELLED"])
        }
    }

    func testOnlyOneCompleteTerminalFrameCountsAsAnObservation() throws {
        let baseline = try SlurmParser.parseSnapshot(liveResponse)
        XCTAssertNil(baseline.terminalStates)
        XCTAssertEqual(try SlurmParser.parseSnapshot(liveResponse + "\n" + terminalFrame("")).terminalStates, [:])
        let conflict = terminalFrame("10|FAILED\n10|COMPLETED\n11|NODE_FAIL")
        XCTAssertEqual(try SlurmParser.parseSnapshot(liveResponse + "\n" + conflict).terminalStates, ["11": "NODE_FAIL"])
        let complete = terminalFrame("10|FAILED")
        for invalid in [
            "\(SlurmParser.terminalMarker)\n10|FAILED",
            terminalFrame("10|FAILED\n11|"),
            complete + "\n" + complete,
        ] {
            let snapshot = try SlurmParser.parseSnapshot(liveResponse + "\n" + invalid)
            XCTAssertNil(snapshot.terminalStates)
            XCTAssertEqual(snapshot.nodes, baseline.nodes)
        }
        XCTAssertNil(try SlurmParser.parseSnapshot(liveResponse + "\n" + complete, readTerminalStates: false).terminalStates)
    }

    private func terminalFrame(_ rows: String) -> String {
        "\(SlurmParser.terminalMarker)\n\(rows)\n\(SlurmParser.terminalEndMarker)"
    }

    func testGPUProfileCoverage() {
        let nodes = SlurmParser.parseNodes("""
        g1|idle|gpu:H200:1|gpu:H200:0(IDX:N/A)
        g2|idle|gpu:RTX:1|gpu:RTX:0(IDX:N/A)
        g3|idle|gpu:A100:1|gpu:A100:0(IDX:N/A)
        g4|idle|gpu:L40S:1|gpu:L40S:0(IDX:N/A)
        g5|idle|gpu:L4:1|gpu:L4:0(IDX:N/A)
        g6|idle|gpu:1g.20gb:1|gpu:1g.20gb:0(IDX:N/A)
        """)

        XCTAssertEqual(Set(nodes.flatMap(\.gres).map(\.profile)), Set(["h200", "rtxpro6000", "a100", "l40s", "l4", "mig"]))
    }

    /// Live `sinfo` reported n15 as `mix-` (planned by backfill) and the node
    /// fell into `.unknown`; every documented flag suffix must strip cleanly.
    func testStateFlagSuffixesStillClassifyTheBaseState() {
        let nodes = SlurmParser.parseNodes("""
        n15|mix-|gpu:H200:4|gpu:H200:4(IDX:0-3)
        n16|idle%|gpu:L4:1|gpu:L4:0(IDX:N/A)
        n17|alloc@|gpu:L4:1|gpu:L4:1(IDX:0)
        n18|idle!|gpu:L4:1|gpu:L4:0(IDX:N/A)
        n19|drain^|gpu:L4:1|gpu:L4:0(IDX:N/A)
        """)

        XCTAssertEqual(nodes.map(\.status), [.partial, .idle, .busy, .idle, .drain])
        XCTAssertEqual(nodes.map(\.state), ["mix", "idle", "alloc", "idle", "drain"])
    }

    private let telemetryJSON = """
    {"samples":[{"timestamp":"2026-01-01T00:00:00Z","nodes":[
      {"node":"n2","gpus":[{"index":9223372036854775808,"name":"L40S","utilization_percent":0}]}
    ]}]}
    """

    private func telemetryFrame(_ payload: Data) -> String {
        "\(SlurmParser.telemetryMarker)\n\(payload.base64EncodedString())\n\(SlurmParser.telemetryEndMarker)"
    }

    private func assertParseError(_ raw: String, contains expectedText: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try SlurmParser.parseSnapshot(raw), file: file, line: line) { error in
            XCTAssertTrue(
                String(describing: error).contains(expectedText),
                "Expected error containing \"\(expectedText)\", got: \(error)",
                file: file,
                line: line
            )
        }
    }
}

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
            cache_path=$1
            sinfo() {
                [ "$#" -eq 4 ] && [ "$1" = --all ] && [ "$2" = -N ] && [ "$3" = -h ] &&
                [ "$4" = '--Format=NodeHost:|,StateCompact:|,Gres:|,GresUsed:|,CPUsState:|,Memory:|,AllocMem:|,Partition:|,Reason:' ] || return 2
                printf '%s\\n' 'n1|mix|gpu:H200:1|gpu:H200:1|16/48/0/64|515000|128000|gpu|none' \\
                    'n3|mix|(null)|(null)|32/96/0/128|262144|65536|normal*|none'
            }
            squeue() {
                if [ "$*" = '--all -t CD,CA,F,TO,OOM,NF,PR -h -o %i|%T' ]; then
                    printf '%s\\n' '8|FAILED'
                    [ -f "$cache_path/telemetry-latest.json" ]
                    return $?
                fi
                [ "$#" -eq 4 ] && [ "$1" = --all ] && [ "$2" = -h ] && [ "$3" = -o ] &&
                [ "$TZ" = UTC ] && [ "$SLURM_TIME_FORMAT" = '%Y-%m-%dT%H:%M:%SZ' ] &&
                [ "$4" = '%i|%u|%j|%T|%M|%l|%b|%N|%r|%P|%C|%m|%E|%v|%D|%n|%Y|%V|%S' ] || return 2
                printf '%s\\n' '1|alice|train|RUNNING|1:00|31:00|gres/gpu:h200:1|n1|None|gpu|16|125G|||1|||2026-12-05T14:00:00Z|2026-12-05T14:05:00Z' \\
                    '2|bob|preprocess|RUNNING|1:00|2:00|(null)|n3|None|normal|32|64G' \\
                    '3|alice|train-next|PENDING|0:00|2:00|gres/gpu:H200:4||Dependency|gpu|16|125G|afterok:1||2|n[8-10]|n[15-16]|2026-12-05T14:00:00Z|Unknown' \\
                    '4|alice|reserved|PD|0:00|2:00|gres/gpu:RTX_PRO_6000:2||BeginTime|gpu|16|125G||workshop|1|(null)|N/A|2026-12-05T14:00:00Z|2026-12-05T15:00:00Z'
            }
            scontrol() {
                [ "$*" = '-o show reservation' ] || return 2
                printf '%s\\n' 'ReservationName=workshop StartTime=2026-12-05T15:00:00Z EndTime=2026-12-05T17:00:00Z Nodes=n[1,3] Users=alice' \\
                    'ReservationName=maintenance StartTime=2026-12-05T16:00:00 EndTime=2026-12-05T20:00:00' \\
                    '  Nodes=n[8-10] Flags=MAINT' '  Comment=Visible without a queued job Nodes=n99'
            }
            """
            return ["-c", scheduler + "\n" + isolatedScript, "fake-ssh", cache.path, invocations.path]
        })

        let missing = try await client.fetch(host: "unused")
        XCTAssertNil(missing.telemetry)
        XCTAssertNil(missing.terminalStates)
        XCTAssertEqual(missing.nodes.first?.cpu, SchedulerAllocation(total: 64, allocated: 16, idle: 48))
        XCTAssertEqual(missing.nodes.first?.memoryMB, SchedulerAllocation(total: 515_000, allocated: 128_000))
        let running = try XCTUnwrap(missing.nodes.first?.jobs.first)
        XCTAssertEqual(running.requestedGPUCount, 1)
        XCTAssertTrue(running.isFreeingSoon, "A running job with exactly 30 minutes left can hand off")
        let clock = ISO8601DateFormatter()
        let submit = try XCTUnwrap(clock.date(from: "2026-12-05T14:00:00Z"))
        XCTAssertEqual(running.startTime, submit.addingTimeInterval(300))
        let targeted = try XCTUnwrap(missing.pending.first { $0.id == "3" })
        XCTAssertEqual(targeted.dependency, "afterok:1")
        XCTAssertEqual(targeted.reqNodes, ["n8", "n9", "n10"])
        XCTAssertEqual(targeted.schedNodes, ["n15", "n16"])
        XCTAssertEqual(targeted.requestedNodes, 2)
        XCTAssertEqual(targeted.requestedGPUCount, 4)
        XCTAssertNil(targeted.startEstimate)
        let reserved = try XCTUnwrap(missing.pending.first { $0.id == "4" })
        XCTAssertEqual(reserved.reservation, "workshop")
        XCTAssertEqual(reserved.reason, "BeginTime")
        XCTAssertEqual(reserved.submittedAt, submit)
        XCTAssertEqual(reserved.startEstimate, submit.addingTimeInterval(3_600))
        XCTAssertEqual(reserved.gpuRequests, [JobGPURequest(type: "RTX_PRO_6000", count: 2)])
        XCTAssertNil(reserved.reqNodes)
        XCTAssertNil(reserved.schedNodes)
        XCTAssertEqual(missing.reservationNodes?["workshop"], ["n1", "n3"])
        XCTAssertEqual(missing.reservations, [
            ClusterReservation(name: "workshop", nodes: ["n1", "n3"],
                               start: submit.addingTimeInterval(3_600), end: submit.addingTimeInterval(10_800)),
            ClusterReservation(name: "maintenance", nodes: ["n8", "n9", "n10"],
                               start: submit.addingTimeInterval(7_200), end: submit.addingTimeInterval(21_600)),
        ])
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
        XCTAssertEqual(attached.terminalStates, ["8": "FAILED"])
        XCTAssertEqual(attached.reservations, missing.reservations)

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
