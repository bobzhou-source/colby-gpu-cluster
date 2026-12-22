import Darwin
import Dispatch
import Foundation
import Observation
import XCTest
@testable import ColbyGPUCluster

extension ClusterNode {
    init(
        name: String,
        gpuType: String,
        profile: String,
        vramGB: Double,
        gpuCount: Int,
        state: String,
        status: NodeStatus,
        stateLabel: String,
        jobs: [ClusterJob]
    ) {
        self.init(
            name: name,
            gres: [
                GPUResource(
                    gpuType: gpuType,
                    profile: profile,
                    vramGB: vramGB,
                    count: gpuCount,
                    used: status == .idle ? 0 : gpuCount
                )
            ],
            state: state,
            status: status,
            stateLabel: stateLabel,
            jobs: jobs
        )
    }
}

final class ClusterSnapshotTests: XCTestCase {
    func testEmptySnapshotMenuBarUsesDash() {
        XCTAssertEqual(ClusterSnapshot.empty.menuBarAvailabilityText, "—")
    }

    func testPersistedSnapshotRoundTripsTrendSignals() throws {
        let node = ClusterNode(name: "n1", gpuType: "L4", profile: "l4", vramGB: 24, gpuCount: 2,
                               state: "down", status: .drain, stateLabel: "Down", jobs: [])
        let stamp = Date(timeIntervalSinceReferenceDate: 123_456)
        var snapshot = ClusterSnapshot(generatedAt: stamp, nodes: [node], pending: [])
        snapshot.nodes[0].trend = NodeTrend(duty30m: 0.82, duty3d: 0.71, wear24h: 0.44, thermal30m: 0.58,
                                           downSince: stamp.addingTimeInterval(-3600))
        snapshot.queue10m = 1.37

        let encoded = try JSONEncoder().encode(snapshot)
        XCTAssertEqual(try JSONDecoder().decode(ClusterSnapshot.self, from: encoded), snapshot)
    }

    func testPartialSnapshotRibbonIgnoresOptionalHubSections() {
        var snapshot = ClusterSnapshot(generatedAt: Date(timeIntervalSince1970: 1700000000), nodes: [], pending: [])
        XCTAssertNil(snapshot.partialSnapshotRibbonText)

        snapshot.incomplete = ["capacity.topology", "capacity.telemetry", "leases.leases"]
        XCTAssertEqual(snapshot.missingHubSchedulerFields, [])
        XCTAssertFalse(snapshot.hasMissingHubSchedulerData)
        XCTAssertNil(snapshot.partialSnapshotRibbonText, "optional sections alone must not raise the ribbon")

        snapshot.incomplete = ["capacity.telemetry", "snapshot.jobs", "leases.leases", "capacity.nodes"]
        XCTAssertEqual(snapshot.missingHubSchedulerFields, ["snapshot.jobs", "capacity.nodes"])
        XCTAssertTrue(snapshot.hasMissingHubSchedulerData)
        XCTAssertEqual(snapshot.partialSnapshotRibbonText, "Partial snapshot · snapshot.jobs, capacity.nodes")
    }

    func testCPUCoreTotalsIgnoreNodesWithUnreportedTotals() {
        let node = ClusterNode(
            name: "n3", gres: [], state: "mixed", status: .partial, stateLabel: "Partial", jobs: [],
            cpu: .init(total: 64, allocated: 32), kind: .cpu
        )
        let unknownCores = ClusterNode(
            name: "n4", gres: [], state: "idle", status: .idle, stateLabel: "Idle", jobs: [],
            cpu: .init(total: nil, allocated: 8), kind: .cpu
        )
        XCTAssertEqual(unknownCores.freeInText, "Cores unreported")
        let snapshot = ClusterSnapshot(generatedAt: Date(timeIntervalSince1970: 1700000000), nodes: [], pending: [], cpuNodes: [node, unknownCores])
        XCTAssertEqual(snapshot.cpuCoreTotals?.total, 64)
        XCTAssertEqual(snapshot.cpuCoreTotals?.allocated, 32)
        XCTAssertNil(ClusterSnapshot.empty.cpuCoreTotals)
    }

    @MainActor
    func testCPUOnlyNodeBuildsAndRefreshesOneCivicPlotWithoutGRES() throws {
        let cpu = ClusterNode(
            name: "n3", gres: [], state: "MIXED", status: .partial, stateLabel: "Mixed",
            jobs: [], cpu: SchedulerAllocation(total: 64, allocated: 32), kind: .cpu
        )
        XCTAssertEqual(cpu.gpuType, "CPU")
        XCTAssertEqual(cpu.gpuCount, 0)
        XCTAssertEqual(cpu.freeInText, "32 of 64 cores free")

        var snapshot = ClusterSnapshot(generatedAt: .distantPast, nodes: [], pending: [], cpuNodes: [cpu])
        let scape = CityScape.build(snapshot: snapshot)
        XCTAssertEqual(scape.plots.map(\.id), ["n3-cpu"])
        let plot = try XCTUnwrap(scape.plots.first)
        XCTAssertTrue(plot.isCivic)
        XCTAssertNil(plot.gres)
        XCTAssertEqual(plot.civicArchetype, .workshop)
        XCTAssertEqual(plot.mode, .half)
        XCTAssertEqual(plot.facts.cpuFraction, 0.5)
        XCTAssertEqual(plot.facts.allocatedCompute, 32.0 / 64)
        XCTAssertNil(plot.facts.ramFraction)

        snapshot.cpuNodes[0].cpu = SchedulerAllocation(total: 64, allocated: 62)
        snapshot.cpuNodes[0].jobs = [ClusterJob(
            id: "cpu-1", user: "someone", name: "build", state: "RUNNING",
            elapsedSeconds: 98, limitSeconds: 100, remainingSeconds: 2, nodeList: "n3", reason: ""
        )]
        let refreshed = scape.updatingActivity(from: snapshot)
        let activePlot = try XCTUnwrap(refreshed.plots.first)
        XCTAssertEqual(refreshed.plots.map(\.id), ["n3-cpu"])
        XCTAssertEqual(activePlot.mode, .lit)
        XCTAssertEqual(activePlot.facts.allocatedCompute, 62.0 / 64)
        XCTAssertNil(activePlot.facts.ramFraction)
        XCTAssertEqual(activePlot.buildings, plot.buildings)
        XCTAssertEqual(activePlot.trees, plot.trees)
        XCTAssertEqual(refreshed.blocks.first?.node.cpu?.allocated, 62)
        XCTAssertEqual(activePlot.facts.jobs.map(\.id), ["cpu-1"])
    }

    func testNewerMatchingSnapshotReplacesRenderedState() {
        var gate = ServiceSnapshotGate()
        let now = Date(timeIntervalSince1970: 10_000)
        let first = ServiceStatusSnapshot(
            sourceID: "colby-webui",
            attemptID: "attempt-1",
            sequence: 2,
            observedAt: now,
            staleAfter: now.addingTimeInterval(30),
            refreshState: .fresh,
            errors: []
        )
        let stale = ServiceStatusSnapshot(
            sourceID: "colby-webui",
            attemptID: "attempt-1",
            sequence: 1,
            observedAt: now.addingTimeInterval(1),
            staleAfter: now.addingTimeInterval(31),
            refreshState: .fresh,
            errors: []
        )

        XCTAssertTrue(gate.accept(first, now: now))
        XCTAssertFalse(gate.accept(stale, now: now))
        XCTAssertEqual(gate.snapshot?.sequence, 2)
    }

    func testWrongAttemptCannotOverwriteCurrentService() {
        var gate = ServiceSnapshotGate()
        let now = Date(timeIntervalSince1970: 10_000)
        XCTAssertTrue(gate.accept(ServiceStatusSnapshot(
            sourceID: "colby-webui", attemptID: "attempt-1", sequence: 1,
            observedAt: now, staleAfter: now.addingTimeInterval(30), refreshState: .fresh, errors: []
        ), now: now))
        XCTAssertFalse(gate.accept(ServiceStatusSnapshot(
            sourceID: "colby-webui", attemptID: "attempt-2", sequence: 2,
            observedAt: now, staleAfter: now.addingTimeInterval(30), refreshState: .fresh, errors: []
        ), now: now))
    }

    func testSnapshotBecomesStaleWithoutFetching() {
        var gate = ServiceSnapshotGate()
        let now = Date(timeIntervalSince1970: 10_000)
        XCTAssertTrue(gate.accept(ServiceStatusSnapshot(
            sourceID: "colby-webui", attemptID: "attempt-1", sequence: 1,
            observedAt: now, staleAfter: now.addingTimeInterval(5), refreshState: .fresh, errors: []
        ), now: now))
        XCTAssertEqual(gate.freshness(at: now.addingTimeInterval(6)), .stale)
    }
}
@MainActor
final class LocalClusterSnapshotTests: XCTestCase {
    func testGeneratedHarnessSnapshotMapsNodeAliasesAndBlockingFlags() async throws {
        let fixture = try XCTUnwrap(Bundle.module.url(
            forResource: "harness-status", withExtension: "json", subdirectory: "Resources"
        ))
        let snapshot = try await LocalSnapshotReader.read(path: fixture.path)
        let expected: [(name: String, state: String, status: NodeStatus, label: String, free: Int)] = [
            ("n1", "mixed", .partial, "Partial", 3),
            ("n2", "allocated", .busy, "Allocated", 0),
            ("n3", "mixed", .drain, "Drain", 0),
            ("n4", "idle", .drain, "Down", 0),
            ("n5", "idle", .drain, "Not responding", 0),
            ("n6", "mixed", .drain, "Maintenance", 0),
            ("n7", "idle", .drain, "Reserved", 0),
            ("n8", "mixed", .drain, "Failing", 0),
            ("n9", "mixed", .partial, "Partial", 3),
            ("n10", "down", .drain, "Not responding", 0),
            ("n12", "idle", .drain, "Powered down", 0),
        ]
        for row in expected {
            let node = try XCTUnwrap(snapshot.nodes.first { $0.name == row.name }, row.name)
            XCTAssertEqual(node.state, row.state, row.name)
            XCTAssertEqual(node.status, row.status, row.name)
            XCTAssertEqual(node.stateLabel, row.label, row.name)
            XCTAssertEqual(node.freeGPUCount, row.free, row.name)
        }
        let drained = try XCTUnwrap(snapshot.nodes.first { $0.name == "n3" })
        XCTAssertEqual(drained.gpuCount, 4)
        XCTAssertEqual(drained.gres.first?.used, 1, "Draining must not erase existing occupancy")
        let unrecognized = try XCTUnwrap(snapshot.nodes.first { $0.name == "n11" })
        XCTAssertEqual(unrecognized.status, .unknown)
        XCTAssertNil(unrecognized.gres.first?.used, "Missing AllocTRES must stay unknown")
        XCTAssertEqual(unrecognized.unknownGPUCount, 4)
        XCTAssertEqual(unrecognized.freeGPUCount, 0, "Unknown compound flags must not expose capacity")
        XCTAssertEqual(snapshot.freeGPUs, 6)
    }
}
/// Decoding of Colby HPC's public HTML GPU page. The fixture is the live
/// `https://hpc.colby.edu/public/gpu.html` captured on 2026-10-08.
final class HTMLStatusPageMapperTests: XCTestCase {
    private func fixtureData() throws -> Data {
        let url = Bundle.module.url(forResource: "colby-hpc-gpu", withExtension: "html", subdirectory: "Resources")
            ?? Bundle.module.url(forResource: "colby-hpc-gpu", withExtension: "html")
        return try Data(contentsOf: try XCTUnwrap(url, "missing fixture colby-hpc-gpu.html"))
    }

    func testLiveColbyPageMapsEveryNodeWithSchedulerCounts() throws {
        let snapshot = try HTMLStatusPageMapper.snapshot(from: fixtureData(), now: Date(timeIntervalSince1970: 0))

        XCTAssertEqual(snapshot.nodes.map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedAscending },
                       ["n1", "n2", "n7", "n8", "n10", "n15", "n16"])
        XCTAssertEqual(snapshot.totalGPUs, 16)
        // n1 is draining, so its GPUs are not free even though the page lists them.
        XCTAssertEqual(snapshot.freeGPUs, 10)
        XCTAssertTrue(snapshot.pending.isEmpty)
        XCTAssertFalse(snapshot.queuePublished)

        let draining = try XCTUnwrap(snapshot.nodes.first { $0.name == "n1" })
        XCTAssertEqual(draining.status, .drain)
        XCTAssertEqual(draining.stateLabel, "Draining")
        XCTAssertEqual(draining.freeGPUCount, 0)

        let full = try XCTUnwrap(snapshot.nodes.first { $0.name == "n15" })
        XCTAssertEqual(full.profile, "h200")
        XCTAssertEqual(full.gpuCount, 4)
        XCTAssertEqual(full.freeGPUCount, 0)

        let rtx = try XCTUnwrap(snapshot.nodes.first { $0.name == "n16" })
        XCTAssertEqual(rtx.profile, "rtxpro6000")
        XCTAssertEqual(rtx.freeGPUCount, 4)
    }

    func testLastUpdatedIsReadAsColbyLocalTime() throws {
        let snapshot = try HTMLStatusPageMapper.snapshot(from: fixtureData(), now: Date(timeIntervalSince1970: 0))
        // "2026-10-08 19:23:02 EDT" is 23:23:02 UTC.
        XCTAssertEqual(snapshot.generatedAt, ISO8601Parsing.date("2026-10-08T23:23:02Z"))
    }

    func testMultiTypeNodesMatchAllocationByTypeAndClampToTotal() throws {
        let html = """
        <table><tbody>
        <tr><td><strong>n9</strong></td><td>mixed</td><td>A100:2,L4:1</td><td>L4:3,A100:1</td></tr>
        <tr><td><strong>n3</strong></td><td>idle</td><td>none</td><td>none</td></tr>
        </tbody></table>
        """
        let snapshot = try HTMLStatusPageMapper.snapshot(from: Data(html.utf8), now: Date(timeIntervalSince1970: 7))

        // A row with no parseable GPU resources is not a GPU node.
        XCTAssertEqual(snapshot.nodes.map(\.name), ["n9"])
        let node = try XCTUnwrap(snapshot.nodes.first)
        XCTAssertEqual(node.gres.map(\.gpuType), ["A100", "L4"])
        XCTAssertEqual(node.gres.map(\.used), [1, 1])
        XCTAssertEqual(node.freeGPUCount, 1)
        XCTAssertEqual(snapshot.generatedAt, Date(timeIntervalSince1970: 7))
    }

    func testHTMLWithoutANodeTableIsRejected() {
        XCTAssertThrowsError(try HTMLStatusPageMapper.snapshot(from: Data("<html><body>Not Found</body></html>".utf8))) {
            XCTAssertEqual($0 as? StatusFeedError, .unreadableHTML)
        }
    }

    func testSinfoFlagSuffixesKeepTheBaseStateAvailability() throws {
        // gpu.html publishes sinfo's long state with flag suffixes; `mixed-`
        // (planned by backfill) showed up live on n15 on 2026-10-08.
        let html = """
        <table><tbody>
        <tr><td>n15</td><td>mixed-</td><td>H200:4</td><td>H200:2</td></tr>
        <tr><td>n2</td><td>idle*</td><td>L40S:2</td><td>L40S:0</td></tr>
        <tr><td>n7</td><td>drained$</td><td>L4:1</td><td>L4:0</td></tr>
        </tbody></table>
        """
        let nodes = try HTMLStatusPageMapper.snapshot(from: Data(html.utf8)).nodes
        let planned = try XCTUnwrap(nodes.first { $0.name == "n15" })
        XCTAssertEqual(planned.status, .partial)
        XCTAssertEqual(planned.state, "mixed")
        XCTAssertEqual(planned.stateLabel, "Partial · held for a queued job")
        XCTAssertEqual(planned.freeGPUCount, 2)

        let silent = try XCTUnwrap(nodes.first { $0.name == "n2" })
        XCTAssertEqual(silent.status, .drain)
        XCTAssertEqual(silent.stateLabel, "Not responding")
        XCTAssertEqual(silent.freeGPUCount, 0)

        XCTAssertEqual(nodes.first { $0.name == "n7" }?.status, .drain)
    }
}

final class SlurmParserTests: XCTestCase {
    func testDependencyEdges() {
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

final class StatusFeedMapperTests: XCTestCase {
    private func fixtureData(_ name: String = "demo-status") throws -> Data {
        let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Resources")
            ?? Bundle.module.url(forResource: name, withExtension: "json")
        return try Data(contentsOf: try XCTUnwrap(url, "missing fixture \(name).json"))
    }

    private func fixtureSnapshot() throws -> ClusterSnapshot {
        try StatusFeedMapper.snapshot(from: fixtureData(), now: Date(timeIntervalSince1970: 0))
    }

    // MARK: - Fixture mapping

    func testAllocationHistoryAndDeviceBindingsSurviveSnapshotCache() throws {
        let data = Data(#"""
        {"schema":"colby-gpu-status/1","generated_at":"2026-12-18T00:01:00Z",
         "nodes":[{"name":"n1","state":"MIXED","gpu_type":"h200","gpus_total":4,"gpus_used":2,
           "allocation_history":{"resource":"gpu","as_of":"2026-12-18T00:00:00Z","covered_from":"2026-12-11T00:00:00Z",
             "last_alloc_start_at":"2026-12-17T23:15:00Z","last_alloc_end_at":null,
             "windows":{"24h":{"status":"complete","covered_seconds":86400,"jobs":3,"users":2,"starts":2,
                         "allocated_unit_seconds":7200,"idle_seconds":81900,"idle_tail_seconds":0,"eligible_seconds":null},
                        "7d":{"status":"complete","covered_seconds":604800,"jobs":20,"users":null,"starts":17,
                         "allocated_unit_seconds":null,"idle_seconds":111111,"idle_tail_seconds":0}}}},
          {"name":"n2","state":"idle","gpus_total":1,"gpus_used":0}],
         "cpu_nodes":[{"name":"c1","state":"idle","cpus_total":32,"cpus_alloc":0,
           "allocation_history":{"resource":"cpu","as_of":"2026-12-18T00:00:00Z","covered_from":"2026-12-17T00:00:00Z",
             "last_alloc_start_at":null,"last_alloc_end_at":"2026-12-17T12:00:00Z",
             "windows":{"24h":{"status":"complete","covered_seconds":86400,"jobs":1,"users":1,"starts":1,
                         "allocated_unit_seconds":14400,"idle_seconds":82800,"idle_tail_seconds":43200},
                        "7d":{"status":"partial","covered_seconds":86400,"jobs":1,"users":1,"idle_seconds":82800}}}},
          {"name":"c2","state":"idle","cpus_total":32,"cpus_alloc":0,
           "allocation_history":{"resource":"cpu","as_of":"2026-12-18T00:00:00Z","covered_from":"2026-12-17T12:00:00Z",
             "windows":{"24h":{"status":"partial","covered_seconds":43200,"users":0,"idle_seconds":0},
                        "7d":{"status":"unavailable","covered_seconds":null,"idle_tail_seconds":0}}}}],
         "jobs":[{"id":"42","nodes":["n1"],"user":"alice","state":"RUNNING","gpus":2,"gpu_indices":{"n1":[1,3]}}]}
        """#.utf8)
        let snapshot = try StatusFeedMapper.snapshot(from: data)
        let host = try XCTUnwrap(snapshot.nodes.first { $0.name == "n1" })
        let gpu = try XCTUnwrap(host.allocationHistory)
        XCTAssertEqual(gpu.resource, .gpu)
        XCTAssertEqual(gpu.day.complete?.jobs, 3); XCTAssertEqual(gpu.day.users, 2); XCTAssertEqual(gpu.day.starts, 2)
        XCTAssertEqual(gpu.day.allocatedUnitSeconds, 7200); XCTAssertEqual(gpu.day.idleTailSeconds, 0)
        XCTAssertEqual(gpu.week.complete?.idleSeconds, 111111); XCTAssertNil(gpu.week.users)
        XCTAssertNil(gpu.week.allocatedUnitSeconds); XCTAssertNil(gpu.day.eligibleSeconds)
        XCTAssertEqual(gpu.lastAllocStartAt, gpu.asOf - 2700); XCTAssertNil(gpu.lastAllocEndAt)
        XCTAssertNil(snapshot.nodes.first { $0.name == "n2" }?.allocationHistory)
        XCTAssertEqual(host.jobs.first?.gpuIndices?["n1"], [1, 3])
        let cpu = try XCTUnwrap(snapshot.cpuNodes.first { $0.name == "c1" }?.allocationHistory)
        XCTAssertEqual(cpu.resource, .cpu); XCTAssertEqual(cpu.day.complete?.idleTailSeconds, 43200)
        XCTAssertEqual(cpu.lastAllocEndAt, cpu.asOf - 43200)
        XCTAssertEqual(cpu.week.status, .partial); XCTAssertNil(cpu.week.complete); XCTAssertNil(cpu.week.idleSeconds)
        let incomplete = try XCTUnwrap(snapshot.cpuNodes.first { $0.name == "c2" }?.allocationHistory)
        XCTAssertEqual(incomplete.week.status, .unavailable); XCTAssertNil(incomplete.week.idleTailSeconds)
        XCTAssertNil(incomplete.day.users); XCTAssertNil(incomplete.day.idleSeconds)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let source = ClusterSource.statusPage(url: "https://example.edu/status.json")
        ClusterSnapshotCache.save(snapshot, to: url, source: source, fromHub: true)
        XCTAssertEqual(ClusterSnapshotCache.load(from: url, source: source), snapshot)
    }

    func testDirtyNodeTrendsDropInvalidFieldsAndClampNumbers() throws {
        let payload = """
        {"schema":"colby-gpu-status/1","nodes":[
          {"name":"mixed-trend","state":"down","gpus_total":1,"gpus_used":0,
           "trend":{"duty_30m":-1,"duty_3d":7,"wear_24h":0.44,"thermal_30m":0.58,
                    "down_since":"2001-01-01T00:00:00-05:00"}},
          {"name":"invalid-trend","state":"down","gpus_total":1,"gpus_used":0,
           "trend":{"duty_30m":"NaN","duty_3d":"0.5","wear_24h":{"sample":0.8},
                    "thermal_30m":true,"down_since":"not a timestamp","future_key":0.25}}
        ],"jobs":[]}
        """
        let snapshot = try StatusFeedMapper.snapshot(from: Data(payload.utf8))
        let mixed = try XCTUnwrap(snapshot.nodes.first { $0.name == "mixed-trend" })
        XCTAssertEqual(mixed.trend, NodeTrend(duty30m: 0, duty3d: 1, wear24h: 0.44, thermal30m: 0.58,
                                             downSince: Date(timeIntervalSinceReferenceDate: 18_000)))
        XCTAssertNil(try XCTUnwrap(snapshot.nodes.first { $0.name == "invalid-trend" }).trend)
    }

    func testFixtureDecodesTierOccupancyAndStates() throws {
        let snapshot = try fixtureSnapshot()

        XCTAssertEqual(snapshot.nodes.count, 7)
        XCTAssertEqual(snapshot.totalGPUs, 16)
        // Draining and reserved nodes publish no free GPUs even when idle.
        XCTAssertEqual(snapshot.freeGPUs, 3)
        XCTAssertEqual(snapshot.busyCount, 7)

        let partial = try XCTUnwrap(snapshot.nodes.first { $0.name == "n1" })
        XCTAssertEqual(partial.status, .partial)
        XCTAssertEqual(partial.stateLabel, "Partial")
        XCTAssertEqual(partial.gpuType, "A100")
        XCTAssertEqual(partial.profile, "a100")
        XCTAssertEqual(partial.gpuCount, 2)
        XCTAssertEqual(partial.freeGPUCount, 1)
    }

    func testAdditiveMixedGRESOverridesLegacyAndKeepsFutureTypesVisible() throws {
        let payload = """
        {"schema":"colby-gpu-status/1","topology_fingerprint":"abc123",
         "nodes":[
           {"name":"n16","state":"mixed","gpu_type":"A100","gpus_total":1,"gpus_used":1,
            "gpus":[{"type":"1g.20gb","total":4,"used":2},{"type":"A100","total":1,"used":1}]},
           {"name":"n17","state":"idle","gpu_type":"B200","gpus_total":2,"gpus_used":0,
            "gpus":[{"type":"B200","total":1,"used":0},{"type":"1g35gb","total":3,"used":1}]}
         ],"jobs":[{"id":86234,"state":"RUNNING","nodes":["n16"],"gpus":2},
                   {"id":86235,"state":"PENDING","gpus":1}]}
        """
        let snapshot = try StatusFeedMapper.snapshot(from: Data(payload.utf8))
        XCTAssertEqual(snapshot.topologyFingerprint, "abc123")
        let mixed = try XCTUnwrap(snapshot.nodes.first { $0.name == "n16" })
        XCTAssertEqual(mixed.gres.map(\.gpuType), ["A100", "1g.20gb"])
        XCTAssertEqual(mixed.gres.map(\.count), [1, 4])
        XCTAssertEqual(mixed.gres.map(\.used), [1, 2])
        XCTAssertEqual(mixed.totalGPUCount, 5)
        XCTAssertEqual(mixed.jobs.first?.requestedGPUCount, 2)
        XCTAssertEqual(snapshot.pending.first?.requestedGPUCount, 1)
        let future = try XCTUnwrap(snapshot.nodes.first { $0.name == "n17" })
        XCTAssertEqual(future.gres.map(\.gpuType), ["B200", "1g35gb"])
        XCTAssertEqual(future.gres.map(\.vramGB), [0, 35])
        XCTAssertEqual(snapshot.tierSections.last?.tier, .other)
    }

    func testNullAndMissingUsageStayUnknownWhileExplicitZeroIsFree() throws {
        let payload = """
        {"schema":"colby-gpu-status/1","nodes":[
          {"name":"modern","state":"mixed","gpus_used":0,"gpus":[
            {"type":"A100","total":4,"used":2},{"type":"1g.20gb","total":3,"used":null},
            {"type":"HEQ","total":2},{"type":"L4","total":1,"used":0}
          ]},
          {"name":"legacy-null","state":"idle","gpu_type":"H200","gpus_total":2,"gpus_used":null},
          {"name":"legacy-missing","state":"idle","gpu_type":"H200","gpus_total":2},
          {"name":"legacy-zero","state":"idle","gpu_type":"H200","gpus_total":1,"gpus_used":0}
        ],"jobs":[]}
        """
        let snapshot = try StatusFeedMapper.snapshot(from: Data(payload.utf8))
        let byName = Dictionary(uniqueKeysWithValues: snapshot.nodes.map { ($0.name, $0) })
        let modern = try XCTUnwrap(byName["modern"])
        let byType = Dictionary(uniqueKeysWithValues: modern.gres.map { ($0.gpuType, $0) })
        XCTAssertNil(try XCTUnwrap(byType["1g.20gb"]).used)
        XCTAssertNil(try XCTUnwrap(byType["HEQ"]).free)
        XCTAssertEqual(try XCTUnwrap(byType["L4"]).used, 0)
        XCTAssertEqual(try XCTUnwrap(byType["L4"]).free, 1)
        XCTAssertNil(try XCTUnwrap(byName["legacy-null"]?.gres.first).used)
        XCTAssertNil(try XCTUnwrap(byName["legacy-missing"]?.gres.first).free)
        XCTAssertEqual(try XCTUnwrap(byName["legacy-zero"]?.gres.first).free, 1)
        XCTAssertEqual(snapshot.totalGPUs, 15)
        XCTAssertEqual(snapshot.freeGPUs, 4)
        XCTAssertEqual(snapshot.busyCount, 2)
        XCTAssertEqual(snapshot.unknownGPUs, 9)
        XCTAssertEqual(modern.freeInText, "3 known free · 5 unknown")
        XCTAssertEqual(snapshot.menuBarAvailabilityText, "4/15 · 9 unknown")
    }

    func testIncompleteNodeCapacityInvalidatesUsageWithoutDiscardingTopologyOrJobs() throws {
        let payload = """
        {"schema":"colby-gpu-status/1","incomplete":["capacity.nodes"],"nodes":[
          {"name":"modern","state":"allocated","gpus":[{"type":"A100","total":2,"used":2}]},
          {"name":"legacy","state":"idle","gpu_type":"H200","gpus_total":2,"gpus_used":0}
        ],"jobs":[{"id":42,"state":"RUNNING","nodes":["modern"],"elapsed_s":10,"time_limit_s":60}]}
        """
        let snapshot = try StatusFeedMapper.snapshot(from: Data(payload.utf8))
        XCTAssertEqual(snapshot.nodes.count, 2)
        XCTAssertEqual(snapshot.nodes.flatMap(\.gres).map(\.used), [nil, nil])
        XCTAssertEqual(snapshot.totalGPUs, 4)
        XCTAssertEqual(snapshot.unknownGPUs, 4)
        XCTAssertEqual(snapshot.freeGPUs, 0)
        XCTAssertEqual(snapshot.busyCount, 0)
        XCTAssertEqual(snapshot.nodes.first { $0.name == "modern" }?.jobs.first?.id, "42")
        XCTAssertTrue(snapshot.tierSections.allSatisfy { $0.soonestFreeSeconds == nil })
        XCTAssertEqual(snapshot.headline.statusKey, .unknown)
        XCTAssertEqual(snapshot.menuBarAvailabilityText, "Unknown")
    }

    func testRunningJobsAttachToTheirNodesAndPendingJobsSortById() throws {
        let snapshot = try fixtureSnapshot()

        let n1 = try XCTUnwrap(snapshot.nodes.first { $0.name == "n1" })
        XCTAssertEqual(n1.jobs.map(\.id), ["17251"])
        XCTAssertEqual(n1.jobs.first?.user, "alice")
        XCTAssertEqual(n1.jobs.first?.remainingSeconds, 34_000)

        let n16 = try XCTUnwrap(snapshot.nodes.first { $0.name == "n16" })
        XCTAssertEqual(n16.jobs.map(\.id), ["17254", "17255"])

        XCTAssertEqual(snapshot.pending.map(\.id), ["17256", "17257"])
        XCTAssertEqual(snapshot.pending.first?.reason, "Resources")
        XCTAssertEqual(snapshot.pending.first?.limitSeconds, 86_400)
    }

    func testPublisherFixtureOutputMapsCleanly() throws {
        let snapshot = try StatusFeedMapper.snapshot(from: fixtureData("publisher-status"))

        XCTAssertEqual(snapshot.nodes.count, 7)
        XCTAssertEqual(snapshot.pending.count, 2)

        let h200 = try XCTUnwrap(snapshot.nodes.first { $0.name == "n15" })
        XCTAssertEqual(h200.status, .idle)
        XCTAssertEqual(h200.profile, "h200")
        XCTAssertEqual(h200.gpuCount, 4)

        let mig = try XCTUnwrap(snapshot.nodes.first { $0.name == "n30" })
        XCTAssertEqual(mig.profile, "mig")
        XCTAssertEqual(mig.gpuType, "1g.20gb")
        XCTAssertEqual(mig.gpuCount, 7)

        let a100 = try XCTUnwrap(snapshot.nodes.first { $0.name == "n20" })
        XCTAssertEqual(a100.status, .busy)
        XCTAssertEqual(a100.gpuCount, 2)
        XCTAssertEqual(a100.freeGPUCount, 0)

        XCTAssertEqual(snapshot.pending.map(\.id), ["1004", "1005"])
    }

    func testHubCPUSectionsOwnTheirNodesAndQueues() throws {
        let payload = """
        {"schema":"colby-gpu-status/1","generated_at":"2026-12-05T14:00:00Z",
         "nodes":[{"name":"g1","state":"mixed","partitions":["gpu"],"gpus_total":2,"gpus_used":1}],
         "cpu_nodes":[
           {"name":"c03","state":"mixed","partitions":["normal","debug"],"cpus_total":64,"cpus_alloc":32,
            "mem_total_mb":262144,"mem_alloc_mb":180224},
           {"name":"c04","state":"down+not_responding","partitions":["normal"],"reason":"unreachable"}],
         "jobs":[
           {"id":101,"state":"RUNNING","nodes":["g1","c03"],"gpus":1,"partition":"gpu"},
           {"id":102,"state":"RUNNING","nodes":["c03"],"gpus":0,"partition":"normal"},
           {"id":103,"state":"PENDING","gpus":1,"partition":"normal"},
           {"id":104,"state":"PENDING","gpus":0,"partition":"normal"}],
         "cpu_jobs":[
           {"id":201,"state":"RUNNING","nodes":["c[03-04]","g1"],"gpus":0,
            "partition":"normal","cpus":24,"mem_mb":131072},
           {"id":202,"state":"PENDING","gpus":0,"partition":"debug","cpus":8,"mem_mb":4096,"reason":"Priority"},
           {"id":203,"state":"PENDING","gpus":2,"partition":"normal"}]}
        """
        let snapshot = try StatusFeedMapper.snapshot(from: Data(payload.utf8), localPath: "/tmp/test-hub.sock")
        XCTAssertEqual(snapshot.nodes.map(\.name), ["g1"])
        XCTAssertEqual(snapshot.nodes.first?.jobs.map(\.id), ["101"])
        XCTAssertEqual(snapshot.cpuNodes.map(\.name), ["c03", "c04"])
        let cpu = try XCTUnwrap(snapshot.cpuNodes.first)
        XCTAssertEqual(cpu.kind, .cpu)
        XCTAssertTrue(cpu.gres.isEmpty)
        XCTAssertEqual(cpu.partitions, ["normal", "debug"])
        XCTAssertEqual(cpu.cpu, .init(total: 64, allocated: 32))
        XCTAssertEqual(cpu.memoryMB, .init(total: 262_144, allocated: 180_224))
        XCTAssertEqual(cpu.jobs.map(\.id), ["201"])
        XCTAssertEqual(cpu.jobs.first?.partition, "normal")
        XCTAssertEqual(cpu.jobs.first?.cpus, 24)
        XCTAssertEqual(cpu.jobs.first?.memoryMB, 131_072)
        XCTAssertEqual(snapshot.cpuNodes.last?.jobs.map(\.id), ["201"])
        XCTAssertEqual(snapshot.cpuNodes.last?.status, .drain)
        XCTAssertEqual(snapshot.pending.map(\.id), ["103"])
        XCTAssertEqual(snapshot.cpuPending.map(\.id), ["202"])
        XCTAssertEqual(snapshot.cpuPending.first?.requestedGPUCount, 0)
        XCTAssertEqual(snapshot.cpuPending.first?.partition, "debug")
        XCTAssertEqual(snapshot.cpuPending.first?.cpus, 8)
        XCTAssertEqual(snapshot.cpuPending.first?.memoryMB, 4_096)
        XCTAssertEqual(snapshot.headline.secondary, "1 commuter at the bridge")
    }

    func testCPUProbeSurvivesCacheRoundTripWithoutLabelingUnprobedHosts() throws {
        let data = Data("""
        {"schema":"colby-gpu-status/1","generated_at":"2026-12-05T14:00:00Z","cpu_nodes":[
          {"name":"n11","state":"idle","cpus_total":64,"mem_total_mb":1500000,"cpu_hardware":{
            "vendor":"GenuineIntel","model":"Xeon Platinum 8562Y+","class_label":"Xeon 8562Y+",
            "microarchitecture":"Emerald Rapids","physical_cores":64,"isa":["avx512f","amx_tile"]}},
          {"name":"webmo-1","state":"idle","cpus_total":4}]}
        """.utf8)
        let snapshot = try StatusFeedMapper.snapshot(from: data)
        let cached = try JSONDecoder().decode(ClusterSnapshot.self, from: JSONEncoder().encode(snapshot))
        let node = try XCTUnwrap(cached.cpuNodes.first { $0.name == "n11" })
        XCTAssertEqual(node.cpuHardware?.manufacturer, "Intel")
        XCTAssertEqual(node.cpuHardware?.classLabel, "Xeon 8562Y+")
        XCTAssertEqual(CityVoxelCivic.Foundry(node)?.lanes, 2)
        XCTAssertNil(CityVoxelCivic.Foundry(try XCTUnwrap(cached.cpuNodes.first { $0.name == "webmo-1" })))
    }

    func testIncompleteCensusDoesNotRepresentPublishedRowsAsACompleteQueue() throws {
        let payload = """
        {"schema":"colby-gpu-status/1","generated_at":"2026-12-05T14:00:00Z",
         "coverage":{"nodes":{"status":"complete","observed_at":"2026-12-05T14:00:00Z"},
                     "jobs":{"status":"partial","observed_at":"2026-12-05T14:00:00Z","partitions":["debug"]}},
         "nodes":[],"jobs":[{"id":1,"state":"PENDING","partition":"debug","gpus":0}]}
        """
        let snapshot = try StatusFeedMapper.snapshot(from: Data(payload.utf8))
        XCTAssertEqual(snapshot.missingHubSchedulerFields, ["snapshot.jobs"])
        XCTAssertEqual(snapshot.coverage?["jobs"]?.partitions, ["debug"])
        XCTAssertFalse(snapshot.queuePublished)
        XCTAssertEqual(snapshot.cpuPending.map(\.id), ["1"])
    }

    // MARK: - Rejections

    func testUnsupportedSchemaIsRejected() {
        let payload = #"{"schema": "colby-gpu-status/2", "nodes": []}"#
        XCTAssertThrowsError(try StatusFeedMapper.snapshot(from: Data(payload.utf8))) { error in
            guard case .unsupportedSchema = error as? StatusFeedError else {
                return XCTFail("expected unsupportedSchema, got \(error)")
            }
        }
    }

    func testMalformedJSONIsRejected() {
        XCTAssertThrowsError(try StatusFeedMapper.snapshot(from: Data("{not json".utf8))) { error in
            guard case .malformedJSON = error as? StatusFeedError else {
                return XCTFail("expected malformedJSON, got \(error)")
            }
        }
    }
}

final class ClusterSourceTests: XCTestCase {
    func testBlankStatusPageDoesNotFallBackToSSH() {
        let source = ClusterSourceResolution.source(kind: "statusPage", url: "   ", host: "login.example.edu")
        XCTAssertEqual(source, .statusPage(url: ""))
        XCTAssertFalse(source.isConfigured)
    }

    func testStatusPageKindUsesTheURLEvenWhenAnSSHHostExists() {
        let source = ClusterSourceResolution.source(
            kind: "statusPage",
            url: "https://example.edu/status.json",
            host: "login.example.edu"
        )
        XCTAssertEqual(source, .statusPage(url: "https://example.edu/status.json"))
        XCTAssertNil(source.sshHost)
        XCTAssertFalse(source.usesSSH)
        XCTAssertTrue(source.isConfigured)
    }

    func testSSHKindIgnoresAConfiguredStatusPage() {
        let source = ClusterSourceResolution.source(
            kind: "ssh",
            url: "https://example.edu/status.json",
            host: "login.example.edu"
        )
        XCTAssertEqual(source, .ssh(host: "login.example.edu"))
        XCTAssertTrue(source.usesSSH)
    }

    func testUnconfiguredSourcesAreNotConfigured() {
        XCTAssertFalse(ClusterSource.ssh(host: "  ").isConfigured)
        XCTAssertFalse(ClusterSource.statusPage(url: "  ").isConfigured)
        XCTAssertFalse(ClusterSource.statusPage(url: "example.edu/status.json").isConfigured)
        XCTAssertTrue(ClusterSource.statusPage(url: "https://example.edu/status.json").isConfigured)
    }

    func testHTTPPollsFasterThanSSHAndBackoffStillCapsAtFifteenMinutes() {
        XCTAssertEqual(RefreshLoopPolicy.minimumInterval(forSource: .ssh(host: "h")), 60)
        XCTAssertEqual(RefreshLoopPolicy.minimumInterval(forSource: .statusPage(url: "https://e/status.json")), 30)
        XCTAssertEqual(RefreshLoopPolicy.automaticDelay(interval: 20, consecutiveFailures: 0, minimum: 30), 30)
        XCTAssertEqual(RefreshLoopPolicy.automaticDelay(interval: 20, consecutiveFailures: 1, minimum: 30), 60)

        XCTAssertEqual(
            RefreshLoopPolicy.effectiveInterval(5, minimum: RefreshLoopPolicy.minimumInterval(forSource: .statusPage(url: "u"))),
            30
        )
        XCTAssertEqual(
            RefreshLoopPolicy.effectiveInterval(45, minimum: RefreshLoopPolicy.minimumInterval(forSource: .statusPage(url: "u"))),
            45
        )
        XCTAssertEqual(RefreshLoopPolicy.automaticDelay(interval: 30, consecutiveFailures: 6), 900)
    }

    func testConfiguredStatusPageSchedulesAndAnUnsetOneDoesNot() {
        XCTAssertTrue(RefreshConfiguration(
            source: .statusPage(url: "https://example.edu/status.json"), enabled: true, interval: 30
        ).schedulesRefresh)
        XCTAssertFalse(RefreshConfiguration(
            source: .statusPage(url: "  "), enabled: true, interval: 30
        ).schedulesRefresh)
    }
}

final class RouterModelsTests: XCTestCase {
    // MARK: Query

    func testQueryBuildsTheHubEndpointAndTheAcquireCommand() {
        let auto = RouterQuery()
        XCTAssertEqual(auto.endpoint, "/v1/router/state?min_vram_gb=40&duration_minutes=30&gpus=1&role=train")
        // Smart routing, one GPU, the train role and auto host memory are the CLI's defaults.
        XCTAssertEqual(auto.cliCommand, "ml-experiment lease acquire --min-vram-gb 40 --duration-minutes 30 --conda-env mleh")
        XCTAssertEqual(auto.brief, "1 GPU, 40 GB, 30 min")

        let sized = RouterQuery(
            minVRAMGB: 120, durationMinutes: 480, role: .eval, gpus: 4, hostMemoryGB: 10, checkpointable: true
        )
        XCTAssertEqual(
            sized.endpoint,
            "/v1/router/state?min_vram_gb=120&duration_minutes=480&gpus=4&role=eval&host_mem_mib=10240&min_slice_minutes=20"
        )
        XCTAssertEqual(
            sized.cliCommand,
            "ml-experiment lease acquire --min-vram-gb 120 --duration-minutes 480 --conda-env mleh"
                + " --gpus 4 --role eval --mem 10G --checkpointable"
        )
        XCTAssertEqual(sized.brief, "4 GPUs, 120 GB, 8 h, evaluation")
    }

    func testQueryNeverSendsSelectorsTheHubRejects() {
        let query = RouterQuery(minVRAMGB: 0, durationMinutes: -5, role: .train, gpus: 0, hostMemoryGB: 0)
        XCTAssertEqual(query, RouterQuery(minVRAMGB: 1, durationMinutes: 1, role: .train, gpus: 1, hostMemoryGB: nil))
        XCTAssertFalse(query.endpoint.contains("host_mem_mib"))
        XCTAssertFalse(query.cliCommand.contains("--mem"))
    }

    func testEveryOfferedChoiceIsAValidSelector() {
        for vram in RouterQuery.vramOptions { XCTAssertEqual(RouterQuery(minVRAMGB: vram).minVRAMGB, vram) }
        for minutes in RouterQuery.durationOptions {
            XCTAssertEqual(RouterQuery(durationMinutes: minutes).durationMinutes, minutes)
        }
        for gpus in RouterQuery.gpuOptions { XCTAssertEqual(RouterQuery(gpus: gpus).gpus, gpus) }
        XCTAssertEqual(RouterQuery.hostMemoryOptions.map { RouterQuery(hostMemoryGB: $0).hostMemoryGB }, [nil, 10, 32, 64])
    }

    // MARK: Router state

    func testWrappedRouterStateDecodesTheRankingInScoreOrder() throws {
        let state = try decode(RouterState.self, Self.wrappedState)

        XCTAssertEqual(state.observedAt, ISO8601Parsing.date("2026-12-06T23:52:42.293089Z"))
        XCTAssertEqual(state.profileObservations, ["a100": 1561, "rtxpro6000": 6240])
        XCTAssertEqual(state.observations, 7801)
        XCTAssertNil(state.calibration)
        XCTAssertEqual(state.estimate.role, "train")
        XCTAssertEqual(state.estimate.hedgeK, 3)
        XCTAssertEqual(state.estimate.unqualifiedGRES, [
            RouterUnqualifiedGRES(gpuProfile: "t4", gresKinds: ["gpu:t4", "gpu:tesla_t4"], reason: "unqualified_gpu_capability"),
        ])
        XCTAssertEqual(state.estimate.candidates.map(\.recommendedWalltimeSeconds), [1_800, nil, nil])
        // The fixture lists the slower profile first; the plate must still lead with the best score.
        XCTAssertEqual(state.estimate.candidates.map(\.gpuProfile), ["rtxpro6000", "a100", "h200"])
        XCTAssertEqual(state.estimate.candidates.last?.score, 44_287.5)

        let pick = try XCTUnwrap(state.estimate.recommended)
        XCTAssertEqual(pick.waitSeconds, 4_238.5)
        XCTAssertEqual(pick.computeSeconds, 1_200)
        XCTAssertEqual(pick.totalSeconds, 5_438.5)
        XCTAssertEqual(pick.penaltySeconds, 900)
        XCTAssertEqual(pick.score, 6_338.5)
        XCTAssertEqual(pick.liveWaitSeconds, 4_275.5)
        XCTAssertEqual(pick.histWaitSeconds, 2_054.9)
        XCTAssertEqual(pick.uncertainty, 0.8)
        XCTAssertEqual(pick.freeGPUs, 0)
        XCTAssertEqual(pick.ownPending, 0)
        XCTAssertEqual(pick.otherPending, 1)
        XCTAssertEqual(pick.observations, 6240)
        XCTAssertEqual(pick.status, .queued)

        let free = state.estimate.candidates[1]
        XCTAssertEqual(free.status, .freeNow)
        XCTAssertEqual(free.waitSeconds, 0, "An integer wait decodes like a fractional one.")
        XCTAssertEqual(free.backfillWindows, [RouterBackfillWindow(node: "n1", windowSeconds: 1_500, timeMinMinutes: 10)])
        XCTAssertEqual(free.backfillWindows.first?.fitsFull, true, "A window without flags is a whole-job gap.")
        XCTAssertEqual(free.partialBackfillWindows, [])

        let held = state.estimate.candidates[2]
        XCTAssertEqual(held.status, .quota)
        XCTAssertEqual(held.quotaReason, "QOSMaxGRESPerUser")
        XCTAssertEqual(held.quotaHeadroomGPUs, 0)
    }

    func testFlatEstimateFromAnEarlierHubDecodesWithEveryOptionalFieldMissing() throws {
        let state = try decode(RouterState.self, """
        {"ok":true,"role":"eval","gpus":2,"recommended_hedge_k":2,
         "calibration":{"l40s":{"n":3,"mae_s":30},"h200":null},
         "calibration_overall":{"n":5,"mae_s":42.5,"bias_s":-12,"within_5m_rate":1,"within_2x_rate":0.8},
         "candidates":[{"gpu_profile":"l40s"}]}
        """)

        XCTAssertNil(state.observedAt)
        XCTAssertNil(state.observations)
        XCTAssertEqual(state.estimate.gpus, 2)
        XCTAssertEqual(state.estimate.calibration, ["l40s": RouterCalibration(n: 3, maeSeconds: 30)])
        XCTAssertEqual(
            state.calibration,
            RouterCalibration(n: 5, maeSeconds: 42.5, biasSeconds: -12, within5mRate: 1, within2xRate: 0.8)
        )
        let bare = try XCTUnwrap(state.estimate.recommended)
        XCTAssertEqual(bare.gpuProfile, "l40s")
        XCTAssertEqual(bare.totalSeconds, 0)
        XCTAssertEqual(bare.score, 0)
        XCTAssertNil(bare.freeGPUs)
        XCTAssertNil(bare.uncertainty)
        XCTAssertEqual(bare.status, .queued)
    }

    func testUnqualifiedGRESDecodesRecordsBareNamesAndSkipsWhatIsNeither() throws {
        let state = try decode(RouterState.self, """
        {"estimate":{"candidates":[],"unqualified_gres":[
            {"gpu_profile":"t4","gres_kinds":["gpu:t4"],"reason":"unqualified_gpu_capability"},
            "gpu:p100",
            {"gres_kinds":["gpu:k80"]},
            {"gpu_profile":"v100","gres_kinds":"gpu:v100"},
            7
        ]}}
        """)
        XCTAssertEqual(state.estimate.unqualifiedGRES, [
            RouterUnqualifiedGRES(gpuProfile: "t4", gresKinds: ["gpu:t4"], reason: "unqualified_gpu_capability"),
            RouterUnqualifiedGRES(gpuProfile: "gpu:p100"),
            RouterUnqualifiedGRES(gpuProfile: "v100"),
        ])
    }

    func testStateLevelCalibrationBacksAnEstimateWithoutOne() throws {
        let state = try decode(RouterState.self, """
        {"observed_at":"2026-12-06T18:52:42-05:00",
         "state":{"calibration":{"n":0,"mae_s":null,"bias_s":null,"within_5m_rate":null,"within_2x_rate":null},"profiles":{}},
         "estimate":{"ok":true,"candidates":[],"calibration_overall":null}}
        """)
        XCTAssertEqual(state.calibration, RouterCalibration(n: 0))
        XCTAssertEqual(state.observedAt, ISO8601Parsing.date("2026-12-06T23:52:42Z"))
        XCTAssertNil(state.estimate.recommended)
        XCTAssertNil(state.estimate.hedgeK)
        XCTAssertEqual(state.estimate.candidates, [])
    }

    func testOneMalformedCandidateDoesNotCostTheRanking() throws {
        let state = try decode(RouterState.self, """
        {"estimate":{"candidates":[
            {"wait_s":10},
            "rtxpro6000",
            {"gpu_profile":"a100","wait_s":"soon","compute_s":600,"free_gpus":2.0,"immediate":1,"quota_throttled":0},
            {"gpu_profile":"l4","score":120,"wait_s":60,"compute_s":60}
        ]}}
        """)
        XCTAssertEqual(state.estimate.candidates.map(\.gpuProfile), ["l4", "a100"])
        let lenient = state.estimate.candidates[1]
        XCTAssertEqual(lenient.waitSeconds, 0)
        XCTAssertEqual(lenient.score, 600, "Without a reported score the rank is wait + compute + penalties.")
        XCTAssertEqual(lenient.freeGPUs, 2)
        XCTAssertEqual(lenient.status, .immediate)
    }

    func testRouterStateWithoutARankingIsRejected() {
        XCTAssertThrowsError(try decode(RouterState.self, #"{"ok":false,"error":"invalid lease route selector"}"#))
        XCTAssertThrowsError(try decode(RouterState.self, #"{"observed_at":"2026-12-06T23:52:42Z","state":{"profiles":{}}}"#))
    }

    func testStatusPrecedenceIsQuotaThenImmediateThenFreeThenBackfill() {
        var candidate = RouterCandidate(gpuProfile: "a100")
        XCTAssertEqual(candidate.status, .queued)
        candidate.partialBackfillWindows = [RouterBackfillWindow(node: "n1", fitsFull: false, sliceOnly: true)]
        XCTAssertEqual(candidate.status, .backfill, "A slice-only gap is still a way in.")
        candidate.backfillWindows = [RouterBackfillWindow(node: "n1")]
        XCTAssertEqual(candidate.status, .backfill)
        candidate.freeNow = true
        XCTAssertEqual(candidate.status, .freeNow)
        candidate.immediate = true
        XCTAssertEqual(candidate.status, .immediate)
        candidate.quotaThrottled = true
        XCTAssertEqual(candidate.status, .quota)
    }
    func testLeaseStatusDecodesRegistryRowsAndFoldsStaleOnesIn() throws {
        let status = try decode(HarnessLeaseStatus.self, Self.leaseStatus)

        XCTAssertEqual(status.leases.map(\.id), ["lease-a", "lease-b", "lease-c", "lease-d"])
        let acquiring = status.leases[0]
        XCTAssertEqual(acquiring.profile, "a100")
        XCTAssertEqual(acquiring.node, "n1")
        XCTAssertEqual(acquiring.state, "acquiring")
        XCTAssertEqual(acquiring.jobID, "87418")
        XCTAssertEqual(acquiring.jobLabel, "w43-sft-8h")
        XCTAssertEqual(acquiring.schedulerState, "PENDING")
        XCTAssertNil(acquiring.expiresAt)
        XCTAssertFalse(acquiring.isStale)

        let held = status.leases[1]
        XCTAssertEqual(held.jobID, "87420", "A bare integer job id reads as its digits.")
        XCTAssertEqual(held.expiresAt, ISO8601Parsing.date("2026-12-07T07:50:46Z"))
        XCTAssertTrue(held.isStale, "stale_lease_ids marks a listed lease.")
        XCTAssertTrue(status.leases[2].isStale, "The row's own stale flag is honoured.")
        XCTAssertTrue(status.leases[3].isStale, "A lease listed only under stale_leases still shows.")
        XCTAssertEqual(status.leases[3].profile, "l40s")
    }

    private func decode<Value: Decodable>(_ type: Value.Type, _ json: String) throws -> Value {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    /// The shape mleh-hub answers a parameterized `/v1/router/state` with.
    static let wrappedState = """
    {"observed_at":"2026-12-06T23:52:42.293089Z","age_s":1.346,"complete":true,
     "constraints":{"min_vram_gb":40.0,"duration_minutes":30.0,"gpus":1,"role":"train","host_mem_mib":10240},
     "state":{"profiles":{
        "a100":{"hist_wait_s":43429.3,"forecast_error":1.13,"prior_weight":0.16,"n_obs":1561,"calibration":null},
        "rtxpro6000":{"hist_wait_s":2054.9,"forecast_error":0.8,"prior_weight":0.02,"n_obs":6240,"calibration":null}}},
     "estimate":{"ok":true,"role":"train","gpus":1,"recommended_hedge_k":3,
        "calibration":{"a100":null,"rtxpro6000":null},"calibration_overall":null,
        "unqualified_gres":[{"gpu_profile":"t4","gres_kinds":["gpu:t4","gpu:tesla_t4"],"reason":"unqualified_gpu_capability"}],
        "candidates":[
          {"gpu_profile":"a100","tier":3,"wait_s":0,"compute_s":2400.0,"live_wait_s":0,"hist_wait_s":43429.3,
           "free_gpus":1,"largest_free_node_gpus":1,"max_node_gpus":4,"free_now":true,"immediate":false,
           "own_pending":1,"other_pending":0,"quota_throttled":false,"quota_reason":null,
           "fragmentation_penalty_s":5800.25,"peer_impact_penalty_s":0.0,"uncertainty":1.13,"n_obs":1561,
           "backfill_windows":[{"node":"n1","window_s":1500,"time_min_minutes":10}],"score":8200.25},
          {"gpu_profile":"h200","tier":6,"wait_s":41887.5,"compute_s":900.0,"free_gpus":4,"free_now":true,
           "quota_throttled":true,"quota_reason":"QOSMaxGRESPerUser","quota_headroom_gpus":0,
           "peer_impact_penalty_s":1500.0,"backfill_windows":[],"score":44287.5},
          {"gpu_profile":"rtxpro6000","tier":5,"catalog_tier":5,"role_preferred":false,
           "wait_s":4238.5,"compute_s":1200.0,"recommended_walltime_s":1800.0,
           "live_wait_s":4275.5,"hist_wait_s":2054.9,"prior_weight":0.02,
           "forecast_error":0.8,"n_obs":6240,"uncertainty":0.8,"recommended_hedge_k":3,"free_gpus":0,
           "largest_free_node_gpus":0,"free_now":false,"own_pending":0,"other_pending":1,"immediate":false,
           "release_s":3661.0,"quota_throttled":false,"quota_reason":null,"quota_headroom_gpus":8,"max_node_gpus":4,
           "fragmentation_penalty_s":0.0,"peer_impact_penalty_s":900.0,"backfill_windows":[],
           "soft_yield_recommended":false,"score":6338.5}
        ]}}
    """

    /// `/v1/leases/status` rows as the lease registry (SQLite) publishes them.
    static let leaseStatus = """
    {"control_db":"/state/control.sqlite3","stale_lease_ids":["lease-b"],
     "leases":[
       {"lease_id":"lease-a","profile":"a100","node_constraint":"n1","current_job_id":"87418","walltime":"08:00:00",
        "submitted_at":"2026-12-06T18:50:46.074738-05:00","started_at":null,"expires_at":null,"state":"acquiring",
        "worker_suspect":0,"job_label":"w43-sft-8h","scheduler_state":"PENDING","scheduler_terminal":false,
        "stale":false,"runtime_json":"{}","exec_binding":{"state":"unbound"}},
       {"lease_id":"lease-b","profile":"h200","current_job_id":87420,"state":"held",
        "expires_at":"2026-12-07T02:50:46-05:00","worker_suspect":1,"scheduler_state":"RUNNING"},
       {"lease_id":"lease-c","profile":"l4","state":"held","stale":true}
     ],
     "stale_leases":[{"lease_id":"lease-c","profile":"l4"},{"lease_id":"lease-d","profile":"l40s","state":"held"}]}
    """
}

@MainActor
final class HubSocketClientTests: XCTestCase {
    func testContentLengthMapsPrivateSnapshotAndCachedTelemetry() async throws {
        let body = Self.privateSnapshot()
        let (snapshot, request) = try await withServer({ peer in
            try peer.sendContentLength(body)
            // Content-Length must complete the response without waiting for EOF.
            try peer.expectEOF("completed Content-Length response")
        }) { path in
            try await HubSocketClient().fetch(socketPath: path, fresh: false, timeout: 2)
        }
        XCTAssertEqual(request.line, "GET /v1/snapshot HTTP/1.1")
        XCTAssertEqual(request.headers["accept"], "application/json")
        XCTAssertTrue(snapshot.queuePublished)
        XCTAssertEqual(snapshot.jobsScope, "owned_queue")
        XCTAssertEqual(snapshot.freeGPUs, 3)
        XCTAssertEqual(snapshot.busyCount, 1)
        let node = try XCTUnwrap(snapshot.nodes.first)
        XCTAssertEqual(node.name, "n1")
        XCTAssertEqual(node.cpu, SchedulerAllocation(total: 64, allocated: 16))
        XCTAssertEqual(node.memoryMB, SchedulerAllocation(total: 512_000, allocated: 131_072))
        let running = try XCTUnwrap(node.jobs.first)
        XCTAssertEqual(running.id, "110")
        XCTAssertEqual(running.user, "local-owner")
        XCTAssertEqual(running.name, "unmasked résumé")
        XCTAssertEqual(running.remainingSeconds, 50)
        XCTAssertEqual(running.requestedGPUCount, 1)
        let pending = try XCTUnwrap(snapshot.pending.first)
        XCTAssertEqual(pending.user, "local-owner")
        XCTAssertEqual(pending.name, "queued calibration")
        XCTAssertEqual(pending.requestedGPUCount, 2)

        XCTAssertEqual(snapshot.leases?.map(\.id), ["lease-current"])
        let lease = try XCTUnwrap(snapshot.leases?.first)
        XCTAssertEqual(lease.state, "active")
        XCTAssertEqual(lease.jobID, "110")
        XCTAssertEqual(lease.node, "n1")
        XCTAssertEqual(lease.expiresAt, snapshot.generatedAt.addingTimeInterval(3_600))
        XCTAssertEqual(snapshot.staleLeases?.map(\.id), ["lease-missing"])
        XCTAssertEqual(snapshot.staleLeases?.first?.state, "stale")

        let telemetry = try XCTUnwrap(snapshot.telemetry)
        XCTAssertEqual(telemetry.sampledAt, snapshot.generatedAt.addingTimeInterval(-65))
        XCTAssertNil(telemetry.readError)
        let gpu = try XCTUnwrap(telemetry.nodes["n1"]?.devices.first)
        XCTAssertEqual(gpu.name, "NVIDIA H200")
        XCTAssertEqual(gpu.utilizationPercent, 48)
        XCTAssertEqual(gpu.memoryUsedMiB, 9_216)
        XCTAssertEqual(node.vramGB, 139)
    }

    func testChunkedSnapshotHandlesFragmentationTrailerAndStaleLeaseAlias() async throws {
        let body = Self.privateSnapshot(staleKey: "mleh_stale_leases")
        let (snapshot, _) = try await withServer({ peer in
            try peer.send("HTTP/1.1 200 OK\r\nTransfer-Enc")
            Thread.sleep(forTimeInterval: 0.01)
            try peer.send("oding: chunked\r\nTrailer: X-Test-Trailer\r\n\r\n")
            let split = body.count / 2
            let first = body.prefix(split)
            try peer.send(String(first.count, radix: 16) + ";test=fragmented\r")
            Thread.sleep(forTimeInterval: 0.01)
            try peer.send("\n")
            try peer.send(first)
            try peer.send("\r\n")
            try peer.sendChunk(body.dropFirst(split))
            try peer.send("0\r\nX-Test-Trailer: done\r\n\r\n")
        }) { path in
            try await HubSocketClient().fetch(socketPath: path, fresh: false, timeout: 2)
        }
        XCTAssertEqual(snapshot.nodes.first?.jobs.first?.name, "unmasked résumé")
        XCTAssertEqual(snapshot.staleLeases?.map(\.id), ["lease-missing"])
    }

    func testInfersStaleLeasesFromActiveHubRowsOnlyWhenNoExplicitListIsPublished() async throws {
        let body = Data("""
        {"schema":"colby-gpu-status/1","generated_at":"2026-12-05T14:00:00Z","nodes":[],"jobs":[],
         "mleh_leases":[
            {"lease_id":"terminal","state":"active","current_job_state":"COMPLETED"},
            {"lease_id":"replaced","state":"active","current_job_state":"FAILED","successor_job_id":5,"successor_job_state":"PENDING"},
            {"lease_id":"unverified","state":"active","current_job_state":"TIMEOUT","successor_job_id":"6"},
            {"lease_id":"retirable","state":"active","current_job_state":"PREEMPTED","successor_job_id":"7","successor_job_state":"CANCELLED"},
            {"lease_id":"no-proof","state":"active","current_job_state":null}]}
        """.utf8)
        let (snapshot, _) = try await withServer({ try $0.sendContentLength(body) }) { path in
            try await HubSocketClient().fetch(socketPath: path)
        }
        XCTAssertEqual(snapshot.staleLeases?.map(\.id), ["terminal", "retirable"])
        let explicitEmpty = Data((String(decoding: body.dropLast(), as: UTF8.self) + ",\"stale_leases\":[]}").utf8)
        let (authoritative, _) = try await withServer({ try $0.sendContentLength(explicitEmpty) }) { path in
            try await HubSocketClient().fetch(socketPath: path)
        }
        XCTAssertEqual(authoritative.staleLeases, [])
    }

    func testFreshFetchUsesFreshPathAndJSONHeadersWithEOFTermination() async throws {
        let body = Self.snapshotJSON(node: "n7")
        let (snapshot, request) = try await withServer({ peer in
            try peer.send("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n" + body)
        }) { path in
            try await HubSocketClient().fetch(socketPath: path, fresh: true, timeout: 2)
        }
        XCTAssertEqual(snapshot.nodes.map(\.name), ["n7"])
        XCTAssertEqual(request.line, "GET /v1/snapshot?fresh=1 HTTP/1.1")
        XCTAssertEqual(request.headers["host"], "localhost")
        XCTAssertEqual(request.headers["accept"], "application/json")
        XCTAssertEqual(request.headers["connection"]?.lowercased(), "close")
    }

    func testHealthMapsOnlyPublishedFields() async throws {
        let (health, request) = try await withServer({ peer in
            try peer.sendContentLength(Data(#"{"ok":true,"pid":1234,"uptime_s":81.5,"last_poll_age_s":2.25,"active_sse_clients":3}"#.utf8))
        }) { path in
            try await HubSocketClient().health(socketPath: path, timeout: 2)
        }
        XCTAssertEqual(request.line, "GET /v1/health HTTP/1.1")
        XCTAssertEqual(request.headers["accept"], "application/json")
        XCTAssertEqual(health.ok, true)
        XCTAssertEqual(health.pid, 1234)
        XCTAssertEqual(health.uptimeSeconds, 81.5)
        XCTAssertEqual(health.lastPollAgeSeconds, 2.25)
        XCTAssertEqual(health.activeSSEClients, 3)
    }

    func testMissingSocketAndNon200ResponseAreRejected() async throws {
        await expectFetchFailure("/tmp/cgc-test-\(UUID().uuidString.prefix(12)).sock")

        let body = Self.snapshotJSON(node: "not-a-success")
        for status in [201, 503] {
            _ = try await withServer({ peer in
                try peer.send("HTTP/1.1 \(status) Test\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)")
            }) { path in
                await expectFetchFailure(path, as: .badStatus(status))
            }
        }
    }

    func testDeclaredOversizeIsRejectedBeforeAnyBodyArrives() async throws {
        _ = try await withServer({ peer in
            try peer.send("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2097153\r\n\r\n")
            try peer.expectEOF("oversized declared body")
        }) { path in
            // The server's shorter deadline prevents a read timeout from passing this test.
            await expectFetchFailure(path, timeout: 6, as: .payloadTooLarge)
        }
    }

    func testMalformedUTF8AndMalformedJSONAreRejected() async throws {
        let text = Self.snapshotJSON(node: "bad-byte")
        var invalidUTF8 = Data(text.replacingOccurrences(of: "bad-byte", with: "\u{7f}").utf8)
        let invalidIndex = try XCTUnwrap(invalidUTF8.firstIndex(of: 0x7f))
        invalidUTF8[invalidIndex] = 0xff
        for body in [invalidUTF8, Data("{\"schema\":\"colby-gpu-status/1\",]".utf8)] {
            _ = try await withServer({ peer in
                try peer.sendContentLength(body)
            }) { path in
                await expectFetchFailure(path)
            }
        }
    }

    func testSocketPathBoundaryUsesUTF8ByteCount() async throws {
        let body = Data(Self.snapshotJSON(node: "at-limit").utf8)
        let (snapshot, _) = try await withServer(pathBytes: 103, { peer in
            try peer.sendContentLength(body)
        }) { path in
            let tooLong = path + "x"
            XCTAssertEqual(path.utf8.count, 103)
            XCTAssertEqual(tooLong.utf8.count, 104)
            XCTAssertLessThan(tooLong.count, 104)
            // The valid prefix is listening, so silently truncating the path would succeed.
            await expectFetchFailure(tooLong, as: .invalidSocketPath(tooLong))
            return try await HubSocketClient().fetch(socketPath: path, fresh: false, timeout: 2)
        }
        XCTAssertEqual(snapshot.nodes.map(\.name), ["at-limit"])
    }

    func testChunkedSSEYieldsTwoSnapshotsWithCommentHeartbeats() async throws {
        let first = Self.snapshotJSON(node: "n1")
        let second = Self.snapshotJSON(node: "n2")
        let receivedFirst = DispatchSemaphore(value: 0)
        let (nodes, request) = try await withServer({ peer in
            try peer.send("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n")
            try peer.sendChunk(Data(": connected\r\n\r\nevent: snapshot\r\ndata: \(first.prefix(31))".utf8))
            try peer.sendChunk(Data("\(first.dropFirst(31))\r\n\r".utf8))
            // The production inbox coalesces snapshots until the consumer reads them.
            guard receivedFirst.wait(timeout: .now() + 2) == .success else {
                throw SocketTestError(description: "First SSE snapshot was not delivered")
            }
            let last = "\n: heartbeat\r\n\r\nevent: snapshot\r\ndata: \(second)\r\n\r\n"
            try peer.send("\(String(last.utf8.count, radix: 16))\r\n\(last)\r\n0\r\n\r\n")
        }) { path in
            var nodes: [[String]] = []
            for try await event in HubSocketClient().streamEvents(socketPath: path) {
                guard case let .snapshot(snapshot) = event else {
                    throw SocketTestError(description: "Unexpected lifecycle event")
                }
                nodes.append(snapshot.nodes.map(\.name))
                if nodes.count == 1 { receivedFirst.signal() }
            }
            return nodes
        }
        XCTAssertEqual(nodes, [["n1"], ["n2"]])
        XCTAssertEqual(request.line, "GET /v1/events?types=snapshot,watch HTTP/1.1")
        XCTAssertEqual(request.headers["accept"], "text/event-stream")
        XCTAssertEqual(request.headers["connection"], "keep-alive")
    }

    private func withServer<Value>(
        pathBytes: Int? = nil,
        _ respond: @escaping @Sendable (SocketTestPeer) throws -> Void,
        operation: (String) async throws -> Value
    ) async throws -> (Value, SocketTestRequest) {
        let server = try SocketTestServer(pathBytes: pathBytes, respond: respond)
        let value: Value
        do {
            value = try await operation(server.path)
        } catch {
            // Join even on failure so the descriptor and path are always reclaimed.
            _ = await server.finished.result
            throw error
        }
        return (value, try await server.finished.value)
    }

    private func expectFetchFailure(
        _ path: String, timeout: TimeInterval = 2, as expected: HubSocketError? = nil,
        file: StaticString = #filePath, line: UInt = #line
    ) async {
        do {
            _ = try await HubSocketClient().fetch(socketPath: path, fresh: false, timeout: timeout)
            XCTFail("Expected the socket fetch to fail", file: file, line: line)
        } catch {
            if let expected { XCTAssertEqual(error as? HubSocketError, expected, file: file, line: line) }
        }
    }

    private static func snapshotJSON(node: String) -> String {
        #"{"schema":"colby-gpu-status/1","generated_at":"2026-12-05T14:00:00Z","nodes":[{"name":"\#(node)","state":"idle","gpu_type":"L4","gpus_total":1,"gpus_used":0}],"jobs":[]}"#
    }

    private static func privateSnapshot(staleKey: String = "stale_leases") -> Data {
        Data("""
        {
          "schema":"colby-gpu-status/1", "generated_at":"2026-12-05T14:00:00Z", "jobs_scope":"owned_queue",
          "nodes":[{"name":"n1","state":"mixed","gpus":[{"type":"H200","total":4,"used":1}],
                    "cpus_total":64,"cpus_alloc":16,"mem_total_mb":512000,"mem_alloc_mb":131072}],
          "jobs":[
            {"id":110,"state":"RUNNING","user":"local-owner","name":"unmasked résumé","nodes":["n1"],"gpus":1,"elapsed_s":10,"time_limit_s":60},
            {"id":111,"state":"PENDING","user":"local-owner","name":"queued calibration","gpus":2,"reason":"Resources"}
          ],
          "mleh_leases":[{"lease_id":"lease-current","profile":"h200","state":"active","current_job_id":110,
                          "current_job_state":"RUNNING","current_node":"n1","expires_at":"2026-12-05T15:00:00Z"}],
          "\(staleKey)":[{"lease_id":"lease-missing","profile":"h200","state":"stale","current_job_id":"109"}],
          "mleh_telemetry":{"timestamp":"2026-12-05T13:58:55Z","nodes":[{"node":"n1","gpus":[
            {"index":0,"name":"NVIDIA H200","utilization_percent":48,"memory_used_mib":9216,"memory_total_mib":142336}
          ]}]}
        }
        """.utf8)
    }
}
// One real, one-request Unix listener. Only its worker owns the accepted socket;
// nonblocking I/O and one monotonic deadline bound every exit path.
private struct SocketTestServer {
    let path: String
    let finished: Task<SocketTestRequest, any Error>

    init(pathBytes: Int?, respond: @escaping @Sendable (SocketTestPeer) throws -> Void) throws {
        let base = "/tmp/cgc-test-\(UUID().uuidString.prefix(12))"
        let padding = (pathBytes ?? (base.utf8.count + 5)) - base.utf8.count - 5
        let path = base + String(repeating: "é", count: padding / 2) + (padding.isMultiple(of: 2) ? "" : "x") + ".sock"
        let listener = try Self.listen(at: path)
        self.path = path
        self.finished = Task {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global().async {
                    continuation.resume(with: Result {
                        defer {
                            Darwin.close(listener)
                            Darwin.unlink(path)
                        }
                        let deadline = DispatchTime.now().uptimeNanoseconds + 4_000_000_000
                        let listeningPeer = SocketTestPeer(fd: listener, deadline: deadline)
                        let accepted: Int32 = try listeningPeer.io(POLLIN, "accept") { Darwin.accept(listener, nil, nil) }
                        defer { Darwin.close(accepted) }
                        guard Darwin.fcntl(accepted, F_SETFL, O_NONBLOCK) == 0 else {
                            throw SocketTestError.system("fcntl accepted socket")
                        }
                        var enabled: Int32 = 1
                        guard setsockopt(accepted, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
                            throw SocketTestError.system("setsockopt SO_NOSIGPIPE")
                        }
                        let peer = SocketTestPeer(fd: accepted, deadline: deadline)
                        let request = try peer.readRequest()
                        try respond(peer)
                        return request
                    })
                }
            }
        }
    }

    private static func listen(at path: String) throws -> Int32 {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketTestError.system("socket") }
        var bound = false
        do {
            guard Darwin.fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
                throw SocketTestError.system("fcntl listener")
            }
            var address = sockaddr_un()
            let length = socklen_t(MemoryLayout<sockaddr_un>.size)
            address.sun_len = UInt8(length)
            address.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
            let result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, length) }
            }
            guard result == 0 else { throw SocketTestError.system("bind") }
            bound = true
            guard Darwin.listen(fd, 1) == 0 else { throw SocketTestError.system("listen") }
            return fd
        } catch {
            Darwin.close(fd)
            if bound { Darwin.unlink(path) }
            throw error
        }
    }
}

private struct SocketTestError: Error, CustomStringConvertible {
    let description: String

    static func system(_ operation: String, code: Int32 = errno) -> Self {
        Self(description: "\(operation): \(String(cString: strerror(code))) (\(code))")
    }
}

private struct SocketTestRequest: Sendable {
    let line: String
    let headers: [String: String]
}

private struct SocketTestPeer: Sendable {
    let fd: Int32
    let deadline: UInt64

    func io<Value: FixedWidthInteger>(_ event: Int32, _ operation: String, _ call: () -> Value) throws -> Value {
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { throw SocketTestError(description: "Timed out waiting for \(operation)") }
            let remainingMS = Int32((deadline - now + 999_999) / 1_000_000)
            var descriptor = pollfd(fd: fd, events: Int16(event), revents: 0)
            let ready = Darwin.poll(&descriptor, 1, remainingMS)
            if ready == 0 { continue }
            if ready < 0 {
                let code = errno
                if code == EINTR { continue }
                throw SocketTestError.system("poll for \(operation)", code: code)
            }
            let result = call()
            if result >= 0 { return result }
            let code = errno
            if code == EINTR || code == EAGAIN || code == EWOULDBLOCK { continue }
            throw SocketTestError.system(operation, code: code)
        }
    }

    func readRequest() throws -> SocketTestRequest {
        let separator = Data("\r\n\r\n".utf8)
        var request = Data()
        var buffer = [UInt8](repeating: 0, count: 1_024)
        while request.count < 8_192 {
            let count = try io(POLLIN, "receive HTTP request") {
                buffer.withUnsafeMutableBytes { Darwin.recv(fd, $0.baseAddress, $0.count, 0) }
            }
            guard count > 0 else { break }
            request.append(contentsOf: buffer.prefix(count))
            guard let end = request.range(of: separator)?.lowerBound else { continue }
            let lines = String(decoding: request.prefix(end), as: UTF8.self).components(separatedBy: "\r\n")
            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                let pair = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                guard pair.count == 2 else { throw SocketTestError(description: "Malformed request header: \(line)") }
                headers[pair[0].lowercased()] = pair[1].trimmingCharacters(in: .whitespaces)
            }
            return SocketTestRequest(line: lines[0], headers: headers)
        }
        throw SocketTestError(description: "Did not receive complete HTTP request headers")
    }

    func sendContentLength(_ bytes: Data) throws {
        try send("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(bytes.count)\r\n\r\n")
        try send(bytes)
    }

    func sendChunk(_ bytes: Data) throws {
        try send(String(bytes.count, radix: 16) + "\r\n")
        try send(bytes)
        try send("\r\n")
    }

    func send(_ text: String) throws { try send(Data(text.utf8)) }

    func send(_ bytes: Data) throws {
        try bytes.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let sent = try io(POLLOUT, "send HTTP response") {
                    Darwin.send(fd, base.advanced(by: offset), buffer.count - offset, 0)
                }
                guard sent > 0 else { throw SocketTestError(description: "No progress sending HTTP response") }
                offset += sent
            }
        }
    }

    func expectEOF(_ reason: String) throws {
        var byte: UInt8 = 0
        let count = try io(POLLIN, "client EOF after \(reason)") { Darwin.recv(fd, &byte, 1, 0) }
        guard count == 0 else { throw SocketTestError(description: "Received more client data rather than EOF after \(reason)") }
    }
}

@MainActor
final class SSHProcessReliabilityTests: XCTestCase {
    func testSeparateStreamsDrainBeyondPipeCapacity() async throws {
        let fake = try FakeSSH(remote: #"""
        printf 'warning: an ssh diagnostic\n' >&2
        /usr/bin/head -c 262144 /dev/zero >&2
        /usr/bin/head -c 262144 /dev/zero | /usr/bin/tr '\000' x
        """#)
        defer { fake.remove() }

        let result = try await fake.run(timeout: 2)
        XCTAssertEqual(result.exitStatus, 0)
        XCTAssertFalse(result.timedOut)
        XCTAssertFalse(result.truncated)
        XCTAssertEqual(result.raw.utf8.count, 262144)
        XCTAssertTrue(result.raw.utf8.allSatisfy { $0 == 120 })
        XCTAssertTrue(result.stderr.hasPrefix("warning: an ssh diagnostic\n"))
        XCTAssertTrue(result.diagnostic.hasPrefix("warning: an ssh diagnostic"))
        XCTAssertLessThan(result.stderr.utf8.count, 262144)
    }

    func testOutputLimitDoesNotRetryAPartialResponse() async throws {
        let fake = try FakeSSH(remote: "/usr/bin/head -c 262144 /dev/zero")
        defer { fake.remove() }
        let result = try await fake.run(maxBytes: 100, retry: true)
        XCTAssertTrue(result.truncated)
        XCTAssertEqual(result.raw.utf8.count, 100)
        XCTAssertEqual(try fake.events().count, 1)
    }

    func testResponsiveSharedMasterIsNeverExitedAndRetryBypassesIt() async throws {
        let fake = try FakeSSH(remote: FakeSSH.failMuxed, check: "exit 0")
        defer { fake.remove() }
        try fake.bindSocket(at: fake.sharedSocket)

        let result = try await fake.run(retry: true)
        XCTAssertEqual(result.raw, "clean retry\n")
        XCTAssertEqual(try fake.events(), [fake.normal, "resolve", fake.checkEvent, "remote|none"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: fake.sharedSocket))
        XCTAssertFalse(ClusterClient(runner: fake.runner).shutdown(host: FakeSSH.host))
        XCTAssertEqual(try fake.events().count, 4)
    }

    func testRefusedSharedSocketIsUnlinkedAndRetriesWithCleanMux() async throws {
        let fake = try FakeSSH(remote: FakeSSH.requireCleanMux, check: FakeSSH.refused)
        defer { fake.remove() }
        try fake.bindSocket(at: fake.sharedSocket)

        let result = try await fake.run(retry: true)
        XCTAssertEqual(result.raw, "clean mux\n")
        XCTAssertEqual(try fake.events(), [fake.normal, "resolve", fake.checkEvent, fake.normal])
        XCTAssertFalse(FileManager.default.fileExists(atPath: fake.sharedSocket))
    }

    func testRetryIsOptInAndNeverRunsMoreThanOnce() async throws {
        let fake = try FakeSSH(remote: "exit 255", check: "exit 0")
        defer { fake.remove() }
        try fake.bindSocket(at: fake.sharedSocket)

        let unsafe = try await fake.run()
        XCTAssertEqual(unsafe.exitStatus, 255)
        XCTAssertEqual(try fake.events(), [fake.normal])

        let retry = try await fake.run(retry: true)
        XCTAssertEqual(retry.exitStatus, 255)
        XCTAssertEqual(try fake.events(), [fake.normal, fake.normal, "resolve", fake.checkEvent, "remote|none"])
    }
}

private struct FakeSSH: Sendable {
    static let host = "configured-alias"
    static let failMuxed = #"""
    if [ "$path" != none ]; then printf 'ssh: mux failed\n' >&2; exit 255; fi
    printf 'clean retry\n'
    """#
    static let requireCleanMux = #"""
    if [ "$path" = none ] || [ -S "$SHARED" ]; then exit 255; fi
    printf 'clean mux\n'
    """#
    static let refused = #"""
    LC_ALL=C printf 'Control socket connect(%.100s): Connection refused\n' "$4" >&2
    exit 255
    """#

    let home: URL
    let runner: SSHCommandRunner
    private var logFile: URL { home.appendingPathComponent("events") }
    var sharedSocket: String { home.appendingPathComponent(".ssh/cm-test@login.example.edu:2222").path }
    var normal: String { "remote|\(home.path)/.ssh/cm-%r@%h:%p" }
    var checkEvent: String { "check|/dev/null|\(sharedSocket)|--|localhost" }

    init(remote: String, check: String = "exit 255") throws {
        let home = URL(fileURLWithPath: "/tmp/cg-\(UUID().uuidString.prefix(8))", isDirectory: true)
        self.home = home
        let executable = home.appendingPathComponent("ssh-fixture")
        runner = Self.makeRunner(.shared, home: home, executable: executable)
        let log = home.appendingPathComponent("events").path
        let shared = home.appendingPathComponent(".ssh/cm-test@login.example.edu:2222").path
        do {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(".ssh", isDirectory: true),
                                                     withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            let script = #"""
            #!/bin/sh
            LOG='\#(log)'
            SHARED='\#(shared)'
            if [ "$1" = -G ]; then
                echo resolve >> "$LOG"
                printf 'host configured-alias\nhostname login.example.edu\nuser test\nport 2222\n'
                exit 0
            fi
            if [ "$1" = -F ]; then
                printf '%s|%s|%s|%s|%s\n' "$6" "$2" "$4" "$7" "$8" >> "$LOG"
                if [ "$6" = exit ]; then exit 0; fi
                \#(check)
            fi
            path=''
            while [ "$#" -gt 0 ]; do
                case "$1" in
                    -S) path="$2"; shift 2 ;;
                    --) break ;;
                    *) shift ;;
                esac
            done
            printf 'remote|%s\n' "$path" >> "$LOG"
            \#(remote)
            """#
            try script.write(to: executable, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        } catch {
            try? FileManager.default.removeItem(at: home)
            throw error
        }
    }

    private static func makeRunner(_ mode: SSHMuxMode, home: URL, executable: URL,
                                   terminationGrace: TimeInterval = 0.05) -> SSHCommandRunner {
        SSHCommandRunner(muxMode: mode, executableURL: executable, homeDirectory: home,
                         controlTimeout: 0.25, terminationGrace: terminationGrace)
    }

    func run(timeout: TimeInterval = 1, maxBytes: Int = SSHCommandRunner.defaultMaxBytes,
             retry: Bool = false) async throws -> SSHCommandResult {
        try await runner.run(host: Self.host, script: "read-only command", timeout: timeout,
                             maxBytes: maxBytes, retryOnTransportFailure: retry)
    }

    func events() throws -> [String] {
        try String(contentsOf: logFile, encoding: .utf8).split(separator: "\n").map(String.init)
    }

    @discardableResult
    func bindSocket(at path: String) throws -> UInt64 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd != -1 else { throw POSIXError(.EIO) }
        defer { close(fd) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        address.sun_len = UInt8(length)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw POSIXError(.ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes.map(UInt8.init(bitPattern:))) }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) }
        }
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return try inode(at: path)
    }

    func inode(at path: String) throws -> UInt64 {
        var info = stat()
        guard lstat(path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return info.st_ino
    }

    func remove() { try? FileManager.default.removeItem(at: home) }
}
