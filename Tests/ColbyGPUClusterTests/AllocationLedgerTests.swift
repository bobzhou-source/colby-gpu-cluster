import XCTest
@testable import ColbyGPUCluster

@MainActor
final class AllocationLedgerTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let identity = ClusterIdentity(clusterUsername: "ann", localUsername: "local")

    private func job(_ id: String, host: String = "n1", count: Int? = nil, elapsed: Int = 60,
                     index: Int? = nil, state: String = "RUNNING") -> ClusterJob {
        ClusterJob(id: id, user: "ann", name: "work-\(id)", state: state, elapsedSeconds: elapsed,
                   limitSeconds: 86_400, remainingSeconds: 86_400 - elapsed, nodeList: host, reason: "",
                   gpuRequests: count.map { [.init(type: "H200", count: $0)] },
                   allocatedGPUs: index.map { [host: [.init(index: $0, type: "H200")]] })
    }

    private func node(_ jobs: [ClusterJob], used: Int?, name: String = "n1") -> ClusterNode {
        ClusterNode(name: name, gres: [.init(gpuType: "H200", profile: "h200", vramGB: 141, count: 8, used: used)],
                    state: "MIXED", status: .partial, stateLabel: "Mixed", jobs: jobs)
    }

    private func snapshot(_ nodes: [ClusterNode]) -> ClusterSnapshot {
        ClusterSnapshot(generatedAt: now, nodes: nodes, pending: [])
    }

    func testMultiGPUPlacementsAreDisjointStableAndMatureOnlyTheirOwnSites() throws {
        let old = job("30", count: 2, elapsed: 50_000)
        let recent = job("20")
        let pinned = job("40", index: 6)
        let initial = snapshot([node([old, recent, pinned], used: 5)])
        let scape = CityScape.build(snapshot: initial)
        let ledger = scape.allocations
        XCTAssertEqual(ledger, AllocationLedger(snapshot: snapshot([node([pinned, recent, old], used: 5)])))
        XCTAssertEqual(ledger.byJobID[old.id]?.first?.binding, .deterministicEstimate)
        XCTAssertEqual(ledger.byJobID[old.id]?.first?.deviceIndices, [])
        XCTAssertEqual(ledger.primaryPlotID(for: pinned.id), "n1-gpu7")
        XCTAssertEqual(ledger.sites["n1-gpu7"]?.binding, .schedulerConfirmed)
        XCTAssertEqual(scape.plots.count(where: { $0.mode == .lit && $0.node.jobs.isEmpty }), 1)
        XCTAssertEqual(scape.plots.count(where: { $0.mode == .vacant }), 3)
        XCTAssertEqual(scape.plots.flatMap(\.node.jobs).map(\.id).sorted(), ["20", "30", "30", "40"])
        let stages = CityDensity.targetStages(scape: scape)
        for plot in scape.plots {
            if plot.node.jobs.first?.id == old.id {
                XCTAssertEqual(CityRuntimeEra(node: plot.node), .citadel)
                XCTAssertGreaterThanOrEqual(try XCTUnwrap(stages[plot.id]), 8)
            } else if plot.node.jobs.isEmpty {
                XCTAssertEqual(CityRuntimeEra(node: plot.node), .idle)
                XCTAssertEqual(stages[plot.id], 0)
            } else {
                XCTAssertEqual(CityRuntimeEra(node: plot.node), .kickoff)
            }
        }
        let updated = scape.updatingActivity(from: snapshot([node([job("10"), recent], used: 2)]))
        XCTAssertEqual(updated.allocations.primaryPlotID(for: recent.id), ledger.primaryPlotID(for: recent.id))
        XCTAssertEqual(updated.plots.filter { $0.mode == .vacant }.flatMap(\.node.jobs), [])
        XCTAssertEqual(updated.blocks.first?.node.jobs.map(\.id), ["10", "20"])
    }

    func testDistributedJobsHaveOneRelationshipPerHostAndOneEndpointPerRelationship() {
        let shared = job("10", host: "n[1-3]", count: 2)
        let hosts = [node([shared], used: 2, name: "n3"), node([shared], used: 2), node([shared], used: 2, name: "n2")]
        let ledger = AllocationLedger(snapshot: snapshot(hosts))
        XCTAssertEqual(ledger.jobs, [shared])
        XCTAssertEqual(ledger.byJobID[shared.id]?.map(\.host), ["n1", "n2", "n3"])
        XCTAssertEqual(ledger.byJobID[shared.id]?.map { $0.plotIDs.count }, [2, 2, 2])
        XCTAssertEqual(ledger.anchors(for: shared.id), ["n1-gpu1", "n2-gpu1", "n3-gpu1"])
        XCTAssertEqual(ledger.primaryPlotID(for: shared.id), "n1-gpu1")
        XCTAssertEqual(ledger, AllocationLedger(snapshot: snapshot(Array(hosts.reversed()))))
    }

    func testUnknownCapacityAndConflictingIndicesDoNotInventBindings() {
        let unknown = AllocationLedger(snapshot: snapshot([node([job("a")], used: nil)]))
        XCTAssertEqual(unknown.byJobID["a"]?.first?.binding, .hostOnly)
        XCTAssertNil(unknown.primaryPlotID(for: "a"))
        XCTAssertTrue(unknown.sites.values.allSatisfy { $0.mode == .unknown && $0.jobs.isEmpty })
        let conflict = AllocationLedger(snapshot: snapshot([node([job("a", index: 2), job("b", index: 2)], used: 1)]))
        XCTAssertEqual(conflict.sites["n1-gpu3"]?.mode, .lit)
        XCTAssertEqual(conflict.sites["n1-gpu3"]?.binding, .hostOnly)
        XCTAssertTrue(conflict.sites.values.allSatisfy { $0.jobs.isEmpty })
    }

    func testExitUsesPreviousRetainedEndpointAndExplicitTerminalOutcome() {
        let live = job("20", count: 2)
        let initial = AllocationLedger(snapshot: snapshot([node([job("10", count: 2), live], used: 4)]))
        let previous = WorldObservation(snapshot: snapshot([node([live], used: 2)]))
        let previousLedger = AllocationLedger(snapshot: previous.snapshot, previous: initial)
        let current = WorldObservation(snapshot: snapshot([node([job("20", state: "COMPLETED")], used: 0)]))
        let events = ClusterWorldEvent.diff(previous: previous, current: current, previousTier: .calm, currentTier: .calm,
                                            identity: identity, at: now, previousAllocations: previousLedger,
                                            currentAllocations: AllocationLedger(snapshot: current.snapshot))
        XCTAssertEqual(events, [.jobCompleted(job: live, plotIDs: ["n1-gpu3"], confirmed: true, isOwn: true, celebrate: true)])
    }

    func testLeaseLabelsReservationsAndEdgesShareTheSameScopedIdentity() throws {
        let active = job("42", count: 2)
        let base = snapshot([node([active], used: 2)])
        let scape = CityScape.build(snapshot: base)
        let empty = WorldObservation(snapshot: base)
        var next = empty
        next.snapshot.leases = [
            SnapshotLease(id: "a", profile: "h200", state: "acquiring", jobID: nil, jobState: nil, node: "n1", expiresAt: nil),
            SnapshotLease(id: "b", profile: "h200", state: "held", jobID: "42", jobState: "RUNNING", node: "n1",
                          expiresAt: now.addingTimeInterval(120)),
        ]
        let leases = CityLeaseLedger(observation: next, allocations: scape.allocations, at: now)
        XCTAssertEqual(leases.protectedPlotIDs, ["n1-gpu1", "n1-gpu2", "n1-gpu3"])
        let signals = CityTelemetryDirectives.make(scape: scape, mood: .calm, telemetry: .empty, date: now,
                                                   observation: next, identity: identity)
        XCTAssertEqual(signals.plots.values.flatMap(\.leases).map(\.id).sorted(), ["a", "b"])
        XCTAssertEqual(signals["n1-gpu3"]?.leases.first?.state, "acquiring")
        XCTAssertEqual(signals["n1-gpu1"]?.leases.first?.id, "b")
        XCTAssertEqual(signals.nextLeaseExpiry, now.addingTimeInterval(120))
        let events = ClusterWorldEvent.diff(previous: empty, current: next, previousTier: .calm, currentTier: .calm,
                                            identity: identity, at: now)
        XCTAssertEqual(events, [.leaseAcquired(leaseID: "b", plotID: "n1-gpu1"),
                                .leaseExpiring(leaseID: "b", plotID: "n1-gpu1", remainingSeconds: 120)])
        next.hubEvents = [.init(type: .leaseClosed, leaseID: "b")]
        XCTAssertNil(CityLeaseLedger(observation: next, allocations: scape.allocations, at: now).entries["b"])
    }

    func testReorderedSparseHardwareAndSustainedStallRecovery() throws {
        let base = snapshot([node([job("10", index: 2), job("20")], used: 2)])
        let scape = CityScape.build(snapshot: base)
        let world = CityWorldSimulation()
        func reading(_ value: Double, after seconds: TimeInterval, in replacement: CityScape? = nil) -> CityTelemetryDirectives {
            let city = replacement ?? scape
            let date = now.addingTimeInterval(seconds)
            let sample = GPUTelemetrySnapshot(sampledAt: date, nodes: ["n1": .init(name: "n1", devices: [
                .init(index: 2, name: "H200", utilizationPercent: value, memoryUsedMiB: 1024, memoryTotalMiB: 8192),
                .init(index: 0, name: "H200", utilizationPercent: 0, memoryUsedMiB: 2048, memoryTotalMiB: 8192),
            ])])
            world.reconcile(scape: city, date: date, reduceMotion: true, identity: identity, telemetry: sample)
            return world.telemetryDirectives(scape: city, telemetry: sample, date: date)
        }
        let first = reading(2, after: 0)
        XCTAssertEqual(first["n1-gpu3"]?.vramFraction, 0.125)
        XCTAssertEqual(first["n1-gpu1"]?.vramFraction, 0.25)
        XCTAssertNil(first["n1-gpu2"]?.vramFraction)
        XCTAssertEqual(first["n1-gpu3"]?.isStalled, false)
        XCTAssertEqual(reading(2, after: 0)["n1-gpu3"]?.isStalled, false)
        XCTAssertEqual(reading(4, after: 15)["n1-gpu3"]?.isStalled, false)
        let low = reading(3, after: 30)
        XCTAssertEqual(low["n1-gpu3"]?.isStalled, true)
        XCTAssertEqual(low["n1-gpu1"]?.isStalled, false, "Estimated placements cannot diagnose a physical device")
        XCTAssertEqual(reading(12, after: 40)["n1-gpu3"]?.isStalled, true)
        XCTAssertEqual(reading(25, after: 50)["n1-gpu3"]?.isStalled, false)
        _ = reading(2, after: 60)
        _ = reading(2, after: 75)
        let replacement = scape.updatingActivity(from: snapshot([node([job("31", index: 2)], used: 1)]))
        XCTAssertEqual(reading(1, after: 90, in: replacement)["n1-gpu3"]?.isStalled, false)
        XCTAssertEqual(reading(1, after: 105, in: replacement)["n1-gpu3"]?.isStalled, false)
        XCTAssertEqual(reading(1, after: 190, in: replacement)["n1-gpu3"]?.isStalled, false,
                       "A telemetry gap must restart the evidence window")
    }
}
