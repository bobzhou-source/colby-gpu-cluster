import Foundation
import XCTest
@testable import ColbyGPUCluster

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
