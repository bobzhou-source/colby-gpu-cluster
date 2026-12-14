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
        XCTAssertEqual(model.hardwareText, "1× A100")
        XCTAssertEqual(model.plotCaption, "Plot 2/3 · Allocated · Host only")
        XCTAssertTrue(model.plotDetail?.contains("1g.20gb · Allocated") == true)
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

    func testInspectorVRAMFollowsReportedDeviceIndexAndNeverSubstitutesTheHostTotal() throws {
        let resource = GPUResource(gpuType: "A100", profile: "a100", vramGB: 80, count: 3, used: 1)
        let node = ClusterNode(name: "n1", gres: [resource], state: "mixed", status: .partial, stateLabel: "Mixed", jobs: [])
        let sample = GPUNodeTelemetry(name: "n1", devices: [
            .init(index: 2, name: "A100", memoryUsedMiB: 4096, memoryTotalMiB: 8192),
            .init(index: 0, name: "A100", memoryUsedMiB: 1024, memoryTotalMiB: 8192),
        ])
        let selected = CityHUDModel(plot: plot(node: node, gpuIndex: 3, gpuCount: 3), telemetry: sample)
        XCTAssertEqual(selected.meters.first { $0.kind == .vram }?.fraction, 0.5)
        let unknown = CityHUDModel(plot: plot(node: node, gpuIndex: 2, gpuCount: 3), telemetry: sample)
        XCTAssertNil(unknown.meters.first { $0.kind == .vram }?.fraction)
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
        XCTAssertEqual(unknown.meters.first?.value, "—")
        XCTAssertNil(unknown.meters.first?.fraction)
        XCTAssertNil(unknown.unavailabilityReason)

        let known = CityHUDModel(plot: try XCTUnwrap(plots.first { $0.id == "n2" }))
        XCTAssertEqual(known.statusKey, .idle)
        XCTAssertEqual(known.meters.first?.value, "0 / 1")
        XCTAssertEqual(known.meters.first?.fraction, 0)
    }

    func testSchedulerFreeCapacityRequiresReportedTotalAndAllocation() {
        XCTAssertEqual(SchedulerAllocation(total: 64, allocated: 0).free, 64)
        XCTAssertEqual(SchedulerAllocation(total: 64, allocated: 64).free, 0)
        XCTAssertNil(SchedulerAllocation(total: 750_000, allocated: nil).free)
        XCTAssertNil(SchedulerAllocation(total: nil, allocated: 20).free)
    }

    func testCPUInspectorOnlyOffersCPUResources() throws {
        let payload = """
        {"schema":"colby-gpu-status/1","nodes":[],"jobs":[],"cpu_nodes":[
          {"name":"n3","state":"mix","partitions":["normal"],"cpus_total":64,"cpus_alloc":32,
           "mem_total_mb":262144,"mem_alloc_mb":184320}
        ],"cpu_jobs":[
          {"id":"123","user":"owner","name":"analysis","state":"RUNNING","nodes":["n3"],
           "gpus":0,"cpus":24,"mem_mb":131072,"elapsed_s":600,"time_limit_s":2400},
          {"id":"124","user":"other","name":"array","state":"RUNNING","nodes":["n3"],
           "gpus":0,"cpus":8}
        ]}
        """
        let snapshot = try StatusFeedMapper.snapshot(from: Data(payload.utf8))
        let model = CityHUDModel(
            plot: try XCTUnwrap(CityScape.build(snapshot: snapshot).plots.first),
            sshHost: "owner@cluster",
            identity: ClusterIdentity(localUsername: "owner"),
            telemetry: GPUNodeTelemetry(name: "n3", devices: [
                GPUDeviceTelemetry(index: 0, name: "H200", memoryUsedMiB: 1_024, memoryTotalMiB: 2_048)
            ])
        )

        XCTAssertEqual(model.meters.map(\.kind), [.cpu, .hostRAM])
        XCTAssertEqual(model.meters.map(\.value), ["32 / 64", "180 / 256 G"])
        XCTAssertEqual(model.hardwareText, "64c · 256G")
        XCTAssertEqual(model.statusText, "32 of 64 cores free")
        XCTAssertEqual(model.partitionText, "Partition normal")
        XCTAssertNil(model.plotCaption)
        XCTAssertNil(model.plotDetail)
        XCTAssertEqual(model.ownJobs.first?.requestText, "24c · 128G")
        XCTAssertEqual(model.ownJobs.first?.progress, 0.25)
        XCTAssertEqual(model.ownJobs.first?.remainingText, "30m")
        XCTAssertEqual(model.otherJobs.map(\.user), ["other"])
        XCTAssertEqual(model.otherJobs.first?.requestText, "8c")
        XCTAssertEqual(model.command, "ssh 'owner@cluster' 'sinfo -p normal -n n3 -N -h'")
        let job = try XCTUnwrap(model.ownJobs.first)
        let strings = [model.hardwareText, model.statusText, model.stateLabel, model.command,
                       job.requestText ?? "", job.timingDetail] + model.meters.map(\.label)
        XCTAssertFalse(strings.contains { $0.localizedCaseInsensitiveContains("GPU") })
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
