import Foundation
import XCTest
@testable import ColbyGPUCluster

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
        XCTAssertTrue(CityDensity.targetStages(scape: refreshed).isEmpty)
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
