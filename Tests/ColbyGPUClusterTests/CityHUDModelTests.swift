import Foundation
import XCTest
@testable import ColbyGPUCluster

final class CityHUDModelTests: XCTestCase {


    func testCustomSSHHostIsSafelyQuotedInCopiedStatusCommand() {
        let model = CityHUDModel(
            plot: plot(
                node: ClusterNode(
                    name: "a100-01",
                    gpuType: "A100",
                    profile: "a100",
                    vramGB: 80,
                    gpuCount: 1,
                    state: "idle",
                    status: .idle,
                    stateLabel: "Idle",
                    jobs: []
                ),
                gpuIndex: 1,
                gpuCount: 1
            ),
            sshHost: "research cluster; echo unsafe"
        )

        XCTAssertEqual(
            model.command,
            "ssh 'research cluster; echo unsafe' 'sinfo -p gpu -N -h'"
        )
    }

    @MainActor
    func testMixedNodeInspectorUsesSelectedGRESAndUnknownVRAMDoesNotDisplayZero() {
        let full = GPUResource(gpuType: "A100", profile: "a100", vramGB: 80, count: 1, used: 0)
        let slice = GPUResource(gpuType: "1g.20gb", profile: "mig", vramGB: 20, count: 2, used: 1)
        let node = ClusterNode(
            name: "n16", gres: [full, slice], state: "mixed",
            status: .partial, stateLabel: "Partial", jobs: []
        )
        let plot = CityPlot(
            node: node, gres: slice, gpuIndex: 2, gpuCount: 3,
            x: 0, y: 0, w: 8, d: 6, mode: .lit, buildings: [], hasCrane: false
        )
        let model = CityHUDModel(plot: plot)
        XCTAssertEqual(model.tierText, "MIG")
        XCTAssertEqual(model.districtSubtitle, "Plot 2 of 3 · 1g.20gb")
        XCTAssertEqual(
            CityRenderer.hardwareSignText(gpuIndex: 1, gpuCount: 1, gpuType: "B200", vramGB: 0),
            "B200 · POP unknown"
        )
        let requested = ClusterJob(
            id: "86234", user: "alice", name: "train", state: "RUNNING",
            elapsedSeconds: 60, limitSeconds: 3600, remainingSeconds: 3540,
            nodeList: "n16", reason: "", gpuRequests: [JobGPURequest(type: nil, count: 2)]
        )
        XCTAssertTrue(CityHUDModel.jobTimingDetail(requested).contains("requests 2 GPUs"))
    }

    func testUnspecifiedGRESDoesNotDisplayZeroGPURequest() throws {
        for field in ["N/A", "(null)"] {
            let job = try XCTUnwrap(SlurmParser.parseJobs(
                "86234|alice|train|RUNNING|1:00|1:00:00|\(field)|n16|None"
            ).first)
            XCTAssertEqual(job.gpuRequests, [])
            XCTAssertFalse(CityHUDModel.jobTimingDetail(job).contains("requests"))
        }
    }

    func testInspectorDistinguishesMissingUsageFromExplicitZero() throws {
        let payload = """
        {"schema":"colby-gpu-status/1","nodes":[
          {"name":"n1","state":"idle","gpus":[{"type":"A100","total":1,"used":null}]},
          {"name":"n2","state":"idle","gpus":[{"type":"A100","total":1,"used":0}]}
        ],"jobs":[]}
        """
        let snapshot = try StatusFeedMapper.snapshot(from: Data(payload.utf8))
        let plots = CityScape.build(snapshot: snapshot).plots
        let unknown = CityHUDModel(plot: try XCTUnwrap(plots.first { $0.id == "n1" }))
        XCTAssertEqual(unknown.statusKey, .unknown)
        XCTAssertEqual(unknown.statusText, "GPU usage unknown")
        XCTAssertEqual(unknown.freeGPUText, "Unknown")
        XCTAssertEqual(unknown.plotUseText, "Usage unknown")
        XCTAssertNil(unknown.unavailabilityReason)

        let known = CityHUDModel(plot: try XCTUnwrap(plots.first { $0.id == "n2" }))
        XCTAssertEqual(known.statusKey, .idle)
        XCTAssertEqual(known.freeGPUText, "1 of 1")
        XCTAssertEqual(known.plotUseText, "Free")
    }

    func testSchedulerFreeCapacityRequiresReportedTotalAndAllocation() {
        XCTAssertEqual(SchedulerAllocation(total: 64, allocated: 0).free, 64)
        XCTAssertEqual(SchedulerAllocation(total: 64, allocated: 64).free, 0)
        XCTAssertNil(SchedulerAllocation(total: 750_000, allocated: nil).free)
        XCTAssertNil(SchedulerAllocation(total: nil, allocated: 20).free)
    }

    private func plot(node: ClusterNode, gpuIndex: Int, gpuCount: Int) -> CityPlot {
        CityPlot(
            node: node,
            gpuIndex: gpuIndex,
            gpuCount: gpuCount,
            x: 0,
            y: 0,
            w: 8,
            d: 6,
            mode: .lit,
            buildings: [],
            hasCrane: false
        )
    }
}
