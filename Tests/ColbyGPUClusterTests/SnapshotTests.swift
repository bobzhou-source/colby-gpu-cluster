@testable import ColbyGPUCluster
import Foundation
import XCTest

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
    func testEmptySnapshotMenuBarSummaryUsesDashAndNoTowers() {
        XCTAssertEqual(ClusterSnapshot.empty.menuBarSummary.text, "—")
        XCTAssertTrue(ClusterSnapshot.empty.menuBarSummary.towers.isEmpty)
    }

    func testPartialSnapshotRibbonIgnoresOptionalHubSections() {
        var snapshot = ClusterSnapshot(generatedAt: .now, nodes: [], pending: [])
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
        let snapshot = ClusterSnapshot(generatedAt: .now, nodes: [], pending: [], cpuNodes: [node, unknownCores])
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
        XCTAssertEqual(CityWindows.runningJobPressure(for: plot.node), 0.5)
        XCTAssertEqual(plot.cpuBucket, 2)
        XCTAssertNil(plot.memoryBucket)

        snapshot.cpuNodes[0].cpu = SchedulerAllocation(total: 64, allocated: 62)
        snapshot.cpuNodes[0].jobs = [ClusterJob(
            id: "cpu-1", user: "someone", name: "build", state: "RUNNING",
            elapsedSeconds: 98, limitSeconds: 100, remainingSeconds: 2, nodeList: "n3", reason: ""
        )]
        let refreshed = scape.updatingActivity(from: snapshot)
        let activePlot = try XCTUnwrap(refreshed.plots.first)
        XCTAssertEqual(refreshed.plots.map(\.id), ["n3-cpu"])
        XCTAssertEqual(activePlot.mode, .lit)
        XCTAssertEqual(activePlot.cpuBucket, 4)
        XCTAssertNil(activePlot.memoryBucket)
        XCTAssertEqual(activePlot.buildings, plot.buildings)
        XCTAssertEqual(activePlot.trees, plot.trees)
        XCTAssertEqual(refreshed.blocks.first?.node.cpu?.allocated, 62)
        XCTAssertEqual(activePlot.node.jobs.map(\.id), ["cpu-1"])
        let world = CityWorldSimulation()
        world.reconcile(scape: refreshed, date: snapshot.generatedAt, reduceMotion: true)
        XCTAssertTrue(world.effectiveStages(at: snapshot.generatedAt).isEmpty)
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

final class ClusterSnapshotViewModelTests: XCTestCase {
    func testTierSectionsRankProfilesFromBestToLowest() throws {
        let snapshot = try snapshot(
            sinfo: """
            mig-01|idle|gpu:1g.20gb:1
            l4-01|idle|gpu:L4:1
            h200-01|idle|gpu:H200:1
            """
        )

        XCTAssertEqual(snapshot.tierSections.map(\.tier), [.h200, .l4, .mig])
    }

    func testOtherTierShowsEveryUnknownGPUInMenuBar() throws {
        let snapshot = try snapshot(sinfo: """
        n1|mix|gpu:B200:2,gpu:HEQ:1|gpu:B200:1,gpu:HEQ:1
        n2|idle|gpu:3|gpu:0
        """)
        let section = try XCTUnwrap(snapshot.tierSections.first)
        XCTAssertEqual(section.tier, .other)
        XCTAssertEqual(section.entries.map(\.gres.gpuType), ["B200", "HEQ", "GPU"])
        XCTAssertEqual(Set(section.entries.map(\.id)).count, 3)
        XCTAssertEqual(section.openCount, 4)
        XCTAssertEqual(snapshot.menuBarSummary.text, "4/6")
        XCTAssertEqual(towerDescriptions(snapshot.menuBarSummary), ["other:open", "other:working", "other:open"])
    }

    func testTopologyFingerprintRoundTripsAndDecodesLegacySnapshot() throws {
        let legacyJSON = """
        {"generatedAt":0,"pending":[],"queuePublished":true,"incomplete":[],
         "nodes":[{"name":"legacy","state":"idle","status":"idle","stateLabel":"Idle","jobs":[],
                   "gres":[{"gpuType":"L4","profile":"l4","vramGB":24,"count":2,"used":0}]}]}
        """
        var snapshot = try JSONDecoder().decode(ClusterSnapshot.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(snapshot.topologyFingerprint)
        XCTAssertEqual(snapshot.nodes.first?.kind, .gpu)
        XCTAssertEqual(snapshot.freeGPUs, 2)
        XCTAssertTrue(snapshot.cpuNodes.isEmpty)
        snapshot.topologyFingerprint = String(repeating: "a", count: 64)
        let restored = try JSONDecoder().decode(ClusterSnapshot.self, from: JSONEncoder().encode(snapshot))
        XCTAssertEqual(restored.topologyFingerprint, snapshot.topologyFingerprint)
    }

    func testQueueKindAndHeadlineUseOnlyGPUPending() throws {
        let cpu = PendingJob(id: "1", user: "alice", name: "prep", reason: "Priority", limitSeconds: nil,
                             partition: "normal")
        let explicitCPU = PendingJob(id: "1", user: "alice", name: "prep", reason: "Resources", limitSeconds: nil)
        let gpu = PendingJob(id: "2", user: "bob", name: "train", reason: "Resources", limitSeconds: nil,
                             gpuRequests: [.init(type: "H200", count: 2)], partition: "normal")
        let legacy = PendingJob(id: "3", user: "carol", name: "eval", reason: "Priority", limitSeconds: nil)
        let gpuPartition = PendingJob(id: "4", user: "dan", name: "inference", reason: "Priority", limitSeconds: nil,
                                      partition: "normal,GPU-test")
        XCTAssertEqual(cpu.queueKind, .cpu)
        XCTAssertEqual(gpu.queueKind, .gpu)
        XCTAssertEqual(legacy.queueKind, .gpu)
        XCTAssertEqual(gpuPartition.queueKind, .gpu)

        var snapshot = try snapshot(sinfo: "n1|idle|gpu:H200:2|gpu:H200:0")
        snapshot.pending = [cpu, gpu, legacy, gpuPartition]
        snapshot.cpuPending = [explicitCPU]
        XCTAssertEqual(snapshot.gpuPending, [gpu, legacy, gpuPartition])
        XCTAssertEqual(snapshot.allCPUPending, [explicitCPU])
        XCTAssertEqual(snapshot.headline.secondary, "3 commuters at the bridge")
    }

    func testHeadlineNamesBestVacantTierAndHigherTierRelease() throws {
        let snapshot = try snapshot(
            sinfo: """
            a100-01|idle|gpu:A100:1
            h200-01|alloc|gpu:H200:1
            """,
            squeue: """
            100|alice|train|RUNNING|01:00:00|03:06:00|1|h200-01|h200-01
            """
        )

        XCTAssertEqual(snapshot.headline.primary, "A100 is vacant")
        XCTAssertEqual(snapshot.headline.secondary, "Next best: H200 frees in ~2.1h")
        XCTAssertEqual(snapshot.headline.statusKey, .idle)
    }

    func testHeadlineAppendsSingularCommuterSuffixForPendingWork() throws {
        let snapshot = try snapshot(
            sinfo: """
            a100-01|idle|gpu:A100:1
            h200-01|alloc|gpu:H200:1
            """,
            squeue: """
            100|alice|train|RUNNING|01:00:00|03:06:00|1|h200-01|h200-01
            101|bob|evaluate|PENDING|00:00|02:00:00|1||Resources
            """
        )

        XCTAssertEqual(snapshot.headline.secondary, "Next best: H200 frees in ~2.1h · 1 commuter at the bridge")
    }

    func testSettledProvinceShowsSoonestReleaseInHeadline() throws {
        let snapshot = try snapshot(
            sinfo: """
            h200-01|alloc|gpu:H200:1
            """,
            squeue: """
            100|alice|train|RUNNING|01:00:00|02:00:00|1|h200-01|h200-01
            """
        )

        XCTAssertEqual(snapshot.headline.primary, "All cities settled")
        XCTAssertEqual(snapshot.headline.secondary, "Soonest: H200 frees in ~1.0h")
    }

    func testDrainedProvinceReportsClosureWithoutAvailability() throws {
        let snapshot = try snapshot(
            sinfo: """
            h200-01|drain*|gpu:H200:1
            """
        )

        XCTAssertEqual(snapshot.headline.primary, "Province closed")
        XCTAssertEqual(snapshot.headline.secondary, "All cities are offline")
        XCTAssertEqual(snapshot.headline.statusKey, .drain)
    }

    func testMenuBarSummaryUsesOpenTowersAndTierThenNameOrder() throws {
        let snapshot = try snapshot(
            sinfo: """
            a100-01|idle|gpu:A100:1
            h200-b|alloc|gpu:H200:1
            h200-a|idle|gpu:H200:1
            """
        )

        XCTAssertEqual(snapshot.menuBarSummary.text, "2/3")
        XCTAssertEqual(towerDescriptions(snapshot.menuBarSummary), ["h200:open", "h200:working", "a100:open"])
    }

    func testMenuBarSummaryUsesWorkingTowerForNonIdleNonDrainedNode() throws {
        let snapshot = try snapshot(sinfo: "h200-01|alloc|gpu:H200:1")

        XCTAssertEqual(snapshot.menuBarSummary.text, "0/1")
        XCTAssertEqual(towerDescriptions(snapshot.menuBarSummary), ["h200:working"])
    }

    func testMenuBarSummaryUsesOfflineTowersForDrainedAndUnknownNodes() throws {
        let snapshot = try snapshot(
            sinfo: """
            l4-01|mystery|gpu:L4:1
            h200-01|drain*|gpu:H200:1
            """
        )

        XCTAssertEqual(snapshot.menuBarSummary.text, "0/2 · 1 unknown")
        XCTAssertEqual(towerDescriptions(snapshot.menuBarSummary), ["h200:offline", "l4:offline"])
    }

    func testUnknownUsageDoesNotAdvertiseWorkingTowerOrReleaseTime() throws {
        let payload = """
        {"schema":"colby-gpu-status/1","nodes":[
          {"name":"unreported","state":"allocated","gpu_type":"H200","gpus_total":1,"gpus_used":null},
          {"name":"occupied","state":"allocated","gpu_type":"A100","gpus_total":1,"gpus_used":1}
        ],"jobs":[{"id":42,"state":"RUNNING","nodes":["unreported"],"elapsed_s":10,"time_limit_s":60}]}
        """
        let snapshot = try StatusFeedMapper.snapshot(from: Data(payload.utf8))
        XCTAssertEqual(snapshot.headline.primary, "GPU availability unknown")
        XCTAssertEqual(snapshot.headline.secondary, "1 GPU unknown")
        XCTAssertEqual(towerDescriptions(snapshot.menuBarSummary), ["h200:unknown", "a100:working"])
    }

    private func towerDescriptions(_ summary: MenuBarSummary) -> [String] {
        summary.towers.map { tower in
            let state: String = switch tower.state {
            case .open: "open"
            case .working: "working"
            case .offline: "offline"
            case .unknown: "unknown"
            }
            return "\(tower.tier.rawValue):\(state)"
        }
    }

    private func snapshot(sinfo: String, squeue: String = "") throws -> ClusterSnapshot {
        try SlurmParser.parseSnapshot(
            """
            ===SINFO===
            \(sinfo)
            ===SQUEUE===
            \(squeue)
            ===RC=== 0 0
            """,
            now: Date(timeIntervalSince1970: 1_000)
        )
    }
}

@MainActor
final class LocalClusterSnapshotTests: XCTestCase {
    func testExplicitLocalSourceDefaultsToHarnessPathWithoutChangingCommunityDefault() throws {
        let page = ClusterSourceDefaults.statusPageURL
        let local = ClusterSourceResolution.source(kind: "localSnapshotFile", url: page, host: "colby", localPath: "   ")
        let expected = (ClusterSourceDefaults.localSnapshotPath as NSString).expandingTildeInPath
        XCTAssertEqual(local.localSnapshotPath, expected)
        XCTAssertTrue(local.isConfigured)
        XCTAssertFalse(local.usesSSH)
        XCTAssertEqual(ClusterSourceResolution.source(kind: "unrecognised", url: page, host: "colby"), .statusPage(url: page))
        XCTAssertEqual(ClusterSourceResolution.source(kind: "ssh", url: page, host: " colby ", privateMux: true),
                       .ssh(host: "colby", privateMux: true))
    }

    func testSharedTimestampParserKeepsFractionsAndRequiresACompleteZonedTimestamp() throws {
        let seconds = try XCTUnwrap(ISO8601Parsing.date("2026-10-05T14:30:00-04:00"))
        let fraction = try XCTUnwrap(ISO8601Parsing.date(" 2026-10-05T18:30:00.293089Z "))
        XCTAssertEqual(seconds, ISO8601Parsing.date("2026-10-05T18:30:00Z"))
        XCTAssertEqual(fraction.timeIntervalSince(seconds), 0.293089, accuracy: 0.000001)
        XCTAssertNil(ISO8601Parsing.date("2026-10-05T18:30:00.293089"))
        XCTAssertNil(ISO8601Parsing.date("2026-10-05T18:30:00Zgarbage"))
    }

    func testReadsHarnessFileAndAttributesOptionalMetricsAndLeaseDataToIt() async throws {
        let path = try makeFile("""
        {
          "schema":"colby-gpu-status/1", "generated_at":"2026-12-05T14:00:00Z",
          "jobs_scope":"owned_running_gpu", "unknown_extension":true,
          "nodes":[
            {"name":"n7", "state":"mixed", "gpu_type":"L4", "gpus_total":2, "gpus_used":1,
             "cpus_total":64, "cpus_alloc":0, "mem_total_mb":750000, "mem_alloc_mb":null},
            {"name":"n8", "state":"idle", "gpu_type":"L4", "gpus_total":2, "gpus_used":0}
          ],
          "jobs":[{"id":110, "state":"RUNNING", "nodes":["n7"], "elapsed_s":10, "time_limit_s":60}],
          "mleh_leases":[
            {"lease_id":"lease-01", "profile":"l4", "state":"active", "current_job_id":110,
             "current_job_state":"RUNNING", "current_node":"n7", "expires_at":"2026-12-05T15:00:00Z"}
          ],
          "mleh_telemetry":{
            "timestamp":"2026-12-05T13:59:59Z",
            "nodes":[{"node":"n7", "gpus":[{"index":0,"name":"L4","utilization_percent":48,"memory_used_mib":89}]}]
          },
          "incomplete":["capacity.nodes"]
        }
        """)
        let store = ClusterStore()
        await store.refresh(source: .localSnapshotFile(path: path))

        XCTAssertNil(store.errorMessage)
        XCTAssertFalse(store.snapshot.queuePublished, "Running jobs alone are not a queue observation")
        XCTAssertEqual(store.snapshot.jobsScope, "owned_running_gpu")
        XCTAssertEqual(store.snapshot.incomplete, ["capacity.nodes"])
        let node = try XCTUnwrap(store.snapshot.nodes.first { $0.name == "n7" })
        XCTAssertEqual(node.cpu, SchedulerAllocation(total: 64, allocated: 0))
        XCTAssertEqual(node.memoryMB, SchedulerAllocation(total: 750_000, allocated: nil))
        XCTAssertNil(store.snapshot.nodes.first { $0.name == "n8" }?.cpu)
        XCTAssertEqual(node.jobs.first?.remainingSeconds, 50)
        let lease = try XCTUnwrap(store.snapshot.leases?.first)
        XCTAssertEqual(lease.id, "lease-01")
        XCTAssertEqual(lease.jobID, "110")
        XCTAssertEqual(lease.node, "n7")
        XCTAssertEqual(store.gpuTelemetry.sourcePath, path)
        XCTAssertEqual(store.gpuTelemetry.nodes["n7"]?.devices.first?.utilizationPercent, 48)
        let generatedAt = try XCTUnwrap(ISO8601Parsing.date("2026-12-05T14:00:00Z"))
        XCTAssertEqual(store.lastSuccessfulAt, generatedAt)
        XCTAssertEqual(store.gpuTelemetry.sampledAt, generatedAt.addingTimeInterval(-1))
        XCTAssertEqual(store.refreshState(at: generatedAt), .stale)
    }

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

    func testLocalFileDoesNotInventFreshnessWhenThePublisherTimestampIsMissing() async throws {
        let path = try makeFile(#"{"schema":"colby-gpu-status/1","nodes":[],"jobs":[],"mleh_telemetry":null}"#)
        do {
            _ = try await LocalSnapshotReader.read(path: path)
            XCTFail("Expected invalid publisher snapshot")
        } catch {
            XCTAssertEqual(error as? StatusFeedError, .invalidSnapshot)
        }
    }

    func testOwnedQueueIsVisibleAndDisabledTelemetryRemainsAbsent() async throws {
        let path = try makeFile(#"{"schema":"colby-gpu-status/1","generated_at":"2026-12-05T14:00:00Z","nodes":[],"jobs_scope":"owned_queue","jobs":[{"id":"9","state":"PENDING"}],"mleh_leases":[],"mleh_telemetry":null}"#)
        let store = ClusterStore(readGPUTelemetry: { _ in
            XCTFail("A local snapshot must never read unrelated telemetry")
            return .empty
        })
        await store.refresh(source: .localSnapshotFile(path: path))
        XCTAssertTrue(store.snapshot.queuePublished)
        XCTAssertEqual(store.snapshot.pending.map(\.id), ["9"])
        XCTAssertEqual(store.snapshot.leases, [])
        XCTAssertTrue(store.gpuTelemetry.isEmpty)
    }

    func testOptionalHubSectionsDoNotMakeLocalFileStaleOrUncacheable() async throws {
        let path = try makeFile("""
        {"schema":"colby-gpu-status/1","generated_at":"2026-12-05T14:00:00Z","nodes":[],"jobs":[],
         "incomplete":["capacity.topology","capacity.telemetry","leases.leases"]}
        """)
        let source = ClusterSource.localSnapshotFile(path: path)
        let cache = URL(fileURLWithPath: path + ".cache")
        addTeardownBlock { try? FileManager.default.removeItem(at: cache) }
        let store = ClusterStore(cacheURL: cache)
        await store.refresh(source: source)
        XCTAssertEqual(store.refreshState(at: store.snapshot.generatedAt), .fresh)
        XCTAssertEqual(ClusterSnapshotCache.load(from: cache, source: source), store.snapshot)
    }

    private func makeFile(_ body: String) throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("snapshot-fixture-\(UUID()).json")
        try Data(body.utf8).write(to: url, options: .atomic)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url.path
    }
}

@MainActor
final class StatusHTTPErrorTests: XCTestCase {
    func testHTTPFailurePreservesTheActualStatusCode() async {
        let error = await fetchError(at: "/unavailable")
        XCTAssertEqual(error as? StatusFeedError, .badStatus(503))
    }

    func testPayloadAndParseErrorsDoNotMasqueradeAsHTTPStatus() async {
        let oversized = await fetchError(at: "/oversized")
        let malformed = await fetchError(at: "/malformed")
        XCTAssertEqual(oversized as? StatusFeedError, .payloadTooLarge)
        guard case .malformedJSON = malformed as? StatusFeedError else { return XCTFail("Expected a parse error") }
    }

    func testTransportFailureIsNotReclassifiedAsAnHTTPOrParseError() async {
        let error = await fetchError(at: "/transport")
        XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet)
        XCTAssertNil(error as? StatusFeedError)
    }

    private func fetchError(at path: String) async -> (any Error)? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StatusResponseProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        do {
            _ = try await HTTPStatusClient(session: session).fetch(urlString: "https://cluster.invalid\(path)")
            XCTFail("Expected failure for \(path)")
            return nil
        } catch {
            return error
        }
    }
}

private final class StatusResponseProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        if url.path == "/transport" {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let status = url.path == "/unavailable" ? 503 : 200
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        let body = url.path == "/oversized"
            ? Data(repeating: 0, count: HTTPStatusClient.maximumPayloadBytes + 1)
            : Data("{malformed".utf8)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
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

    func testHTTPClientRoutesHTMLAndJSONBodiesToTheirMappers() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureURLProtocol.self]
        let client = HTTPStatusClient(session: URLSession(configuration: configuration))

        FixtureURLProtocol.body = try fixtureData()
        let html = try await client.fetch(urlString: "https://status.test/gpu.html")
        XCTAssertEqual(html.totalGPUs, 16)

        FixtureURLProtocol.body = Data(#"{"schema": "colby-gpu-status/1", "nodes": []}"#.utf8)
        let json = try await client.fetch(urlString: "https://status.test/status.json")
        XCTAssertTrue(json.nodes.isEmpty)
    }

    func testTheDefaultSourceIsColbysPublicPageNotSSH() {
        let source = ClusterSourceResolution.source(
            kind: ClusterSourceKind.statusPage.rawValue,
            url: ClusterSourceDefaults.statusPageURL,
            host: ""
        )
        XCTAssertFalse(source.usesSSH)
        XCTAssertTrue(source.isConfigured)
    }
}

/// Serves `body` for every request so the HTTP client runs without a network.
private final class FixtureURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var body = Data()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
