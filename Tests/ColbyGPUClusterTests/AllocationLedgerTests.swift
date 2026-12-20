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
        let world = CityWorldSimulation()
        world.reconcile(scape: scape, date: now, reduceMotion: true)
        let stages = world.stages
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

    func testPublishedIndicesRequireMatchingTopologyAndUnambiguousCounts() throws {
        var first = job("a", count: 2), other = job("b", count: 1)
        first.gpuIndices = ["n1": [2, 6]]
        other.gpuIndices = ["n1": [4]]
        let pinned = AllocationLedger(snapshot: snapshot([node([first, other], used: 3)]))
        XCTAssertEqual(pinned.byJobID[first.id]?.first?.deviceIndices, [2, 6])
        XCTAssertEqual(pinned.byJobID[other.id]?.first?.deviceIndices, [4])
        for bad in [[2, 4], [1, 1], [0, 8], [0], [0, 1, 2]] {
            first.gpuIndices = ["n1": bad]
            let unknown = AllocationLedger(snapshot: snapshot([node([first, other], used: 3)]))
            XCTAssertEqual(unknown.sites.values.count { $0.mode == .lit }, 3)
            XCTAssertEqual(unknown.byJobID[first.id]?.first?.deviceIndices, [])
        }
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
        let events = ClusterWorldEvent.diff(previous: previous, current: current,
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
        XCTAssertEqual(signals["n1-gpu3"]?.leases.first?.phase, .preparing)
        XCTAssertEqual(signals["n1-gpu1"]?.leases.first?.phase, .closing)
        let events = ClusterWorldEvent.diff(previous: empty, current: next,
                                            identity: identity, at: now)
        XCTAssertEqual(events, [.leaseAcquired(leaseID: "b", plotID: "n1-gpu1")])
        let expiry = now.addingTimeInterval(120), warning = expiry.addingTimeInterval(-CityLeaseLedger.warningWindow)
        let entry = try XCTUnwrap(leases.entries["b"])
        XCTAssertNil(entry.warning(at: warning - 1))
        XCTAssertEqual(leases.nextBoundary(after: warning - 1), warning)
        XCTAssertEqual(entry.warning(at: warning), expiry)
        XCTAssertNil(entry.warning(at: expiry))
        next.snapshot.leases?[1].successorJobID = "43"
        let successor = CityLeaseLedger(observation: next, allocations: scape.allocations, at: now)
        XCTAssertEqual(successor.nextBoundary(after: warning - 1), expiry)
        XCTAssertNil(successor.entries["b"]?.warning(at: now))
        next.hubEvents = [.init(type: .leaseClosed, leaseID: "b")]
        XCTAssertNil(CityLeaseLedger(observation: next, allocations: scape.allocations, at: now).entries["b"])
    }

    func testReorderedSparseHardwareAndSustainedStallRecovery() throws {
        let base = snapshot([node([job("10", index: 2), job("20")], used: 2)])
        let scape = CityScape.build(snapshot: base)
        let world = CityWorldSimulation()
        func reading(_ value: Double, after seconds: TimeInterval, in replacement: CityScape? = nil, fill: Double = 0.9) -> CityTelemetryDirectives {
            let city = replacement ?? scape
            let date = now.addingTimeInterval(seconds)
            let sample = GPUTelemetrySnapshot(sampledAt: date, nodes: ["n1": .init(name: "n1", devices: [
                .init(index: 2, name: "H200", utilizationPercent: value, memoryUsedMiB: 8192 * fill, memoryTotalMiB: 8192),
                .init(index: 0, name: "H200", utilizationPercent: 0, memoryUsedMiB: 2048, memoryTotalMiB: 8192),
            ])])
            world.reconcile(scape: city, date: date, reduceMotion: true, identity: identity, telemetry: sample)
            return world.telemetryDirectives(scape: city, telemetry: sample, date: date)
        }
        let first = reading(2, after: 0)
        XCTAssertEqual(first["n1-gpu3"]?.activity.vramFraction, 0.9)
        XCTAssertEqual(first["n1-gpu1"]?.activity.vramFraction, 0.25)
        XCTAssertNil(first["n1-gpu2"]?.activity.vramFraction)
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
        XCTAssertEqual(reading(0, after: 200, in: replacement, fill: 0.89)["n1-gpu3"]?.isStalled, false)
        XCTAssertEqual(reading(0, after: 210, in: replacement)["n1-gpu3"]?.isStalled, true)
        XCTAssertEqual(reading(0, after: 220, in: replacement, fill: 0.1)["n1-gpu3"]?.isStalled, false)
    }
}

@MainActor
final class CityEconomyIntegrationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_788_998_400)

    func testOneVehicleAndCrewPerJobAcrossEightGPUs() throws {
        let snapshot = CityScenario.fixture(.demo, date: now)
        let scape = CityScape.build(snapshot: snapshot)
        let paths = CitySceneStaticPaths(scape: scape)
        let world = CityWorldSimulation()
        world.reconcile(scape: scape, date: now, reduceMotion: false, observation: .init(snapshot: snapshot))
        let host = try XCTUnwrap(snapshot.nodes.first { $0.name == "n1" })
        let jobs = Set(host.jobs.map(\.id))
        XCTAssertEqual(host.gpuCount, 8)
        XCTAssertEqual(jobs.count, 4)
        let frame = world.frame(scape: scape, staticPaths: paths, date: now, band: .province, reduceMotion: false)
        let commuting = frame.vehicles.assets.values.compactMap(\.jobID).filter(jobs.contains)
        XCTAssertEqual(commuting.sorted(), jobs.sorted())
        let crews = world.crewLedger.crews.values.filter { jobs.contains($0.jobID) }
        XCTAssertEqual(crews.count, 4)
        let residents = crews.flatMap(\.members)
        XCTAssertFalse(residents.isEmpty)
        XCTAssertEqual(Set(residents).count, residents.count)
        XCTAssertTrue(residents.allSatisfy { world.crewLedger.locations[$0] != nil })
        let night = world.frame(scape: scape, staticPaths: paths, date: now.addingTimeInterval(1_800),
                                band: .street, reduceMotion: false, sample: CityPalette.sample(t: 0.95))
        XCTAssertEqual(night.vehicles.assets.values.compactMap(\.jobID).filter(jobs.contains).sorted(), jobs.sorted())
        let working = world.crewLedger.locations.values.compactMap { location -> RoomID? in
            guard case let .working(room) = location else { return nil }
            return room
        }
        XCTAssertFalse(working.isEmpty)
        XCTAssertEqual(working.count, night.occupiedRooms.count)
        XCTAssertEqual(Set(working), night.occupiedRooms)
        let glazed = Set(night.buildingPlans.values.flatMap { $0.apertures.map(\.room) })
        XCTAssertTrue(night.occupiedRooms.isSubset(of: glazed))
        XCTAssertEqual(world.crewLedger.arrivals - world.crewLedger.departures, world.crewLedger.locations.count)
    }

    func testTelemetryOnlyObservationRestaffsTheSameGPUAndStaleDataStopsDrivingRooms() throws {
        let job = ClusterJob(id: "60", user: "analyst", name: "run", state: "RUNNING", elapsedSeconds: 60_000,
                             limitSeconds: 86_400, remainingSeconds: 26_400, nodeList: "n1", reason: "",
                             gpuRequests: [.init(type: nil, count: 1)], allocatedGPUs: ["n1": [.init(index: 0, type: "H200")]])
        let node = ClusterNode(name: "n1", gres: [.init(gpuType: "H200", profile: "h200", vramGB: 141, count: 1, used: 1)],
                               state: "ALLOCATED", status: .busy, stateLabel: "Allocated", jobs: [job])
        let snapshot = ClusterSnapshot(generatedAt: now, nodes: [node], pending: [])
        let scape = CityScape.build(snapshot: snapshot)
        let paths = CitySceneStaticPaths(scape: scape)
        let world = CityWorldSimulation()
        func report(_ utilization: Double, memory: Double, at seconds: TimeInterval) {
            let date = now.addingTimeInterval(seconds)
            let telemetry = GPUTelemetrySnapshot(sampledAt: date, nodes: ["n1": .init(name: "n1", devices: [
                .init(index: 0, name: "H200", utilizationPercent: utilization, memoryUsedMiB: memory, memoryTotalMiB: 1_024),
            ])])
            world.reconcile(scape: scape, date: date, reduceMotion: true, observation: .init(snapshot: snapshot, telemetry: telemetry))
        }
        report(97, memory: 800, at: 0)
        let full = world.crewLedger.occupiedRooms
        report(4, memory: 160, at: 5)
        let quiet = world.crewLedger.occupiedRooms
        XCTAssertFalse(quiet.isEmpty)
        XCTAssertTrue(quiet.isStrictSubset(of: full))
        let expired = world.frame(scape: scape, staticPaths: paths, date: now.addingTimeInterval(66),
                                  band: .street, reduceMotion: true)
        XCTAssertEqual(expired.occupiedRooms, quiet, "Stale memory does not cause another commute")
        XCTAssertEqual(expired.directives.telemetry[try XCTUnwrap(scape.plots.first).id]?.isStale, true)
    }

    func testSuccessiveDeviceReleasesKeepUnoccupiedBuildings() throws {
        let world = CityWorldSimulation()
        var scape = CityScape.build(snapshot: CityScenario.decaySnapshot(date: now, used: 5))
        for step in 0...4 {
            let instant = now.addingTimeInterval(Double(step))
            let sample = CityScenario.decaySnapshot(date: instant, used: 5 - step)
            scape = scape.updatingActivity(from: sample)
            let idle = scape.plots.filter { $0.mode == .vacant }.sorted { $0.gpuIndex < $1.gpuIndex }
            for (plot, age) in zip(idle, [0.0, 1_800, 21_600, 86_400, 604_800]) { world.siteLedger.inject(plot.id, idle: age) }
            world.reconcile(scape: scape, date: instant, reduceMotion: false,
                            observation: .init(snapshot: sample, telemetry: try XCTUnwrap(sample.telemetry)))
        }
        let frame = world.frame(scape: scape, staticPaths: .init(scape: scape), date: now.addingTimeInterval(4),
                                band: .city, reduceMotion: false)
        let free = scape.plots.filter { $0.mode == .vacant }.sorted { $0.gpuIndex < $1.gpuIndex }
        XCTAssertEqual(free.compactMap { world.sites[$0.id]?.wear.band }, Array(repeating: .maintained, count: free.count))
        for plot in free {
            XCTAssertTrue(plot.node.jobs.isEmpty)
            XCTAssertEqual(frame.runtimeEra(plotID: plot.id), .idle)
            XCTAssertFalse(frame.occupiedRooms.contains { $0.building.plotID == plot.id })
        }
        for plot in free {
            XCTAssertTrue(frame.buildingPlans.keys.contains { $0.plotID == plot.id })
            XCTAssertNil(frame.directives.ruinTiers[plot.id])
        }
    }
}
