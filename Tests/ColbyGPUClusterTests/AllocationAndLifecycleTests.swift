import SwiftUI
import VoxelEngine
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

    func testMultiGPUPlacementsAreDisjointStableAcrossPolls() throws {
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
}

@MainActor
final class SiteLifecycleTests: XCTestCase {
    private let origin = Date(timeIntervalSinceReferenceDate: 711_000_000)
    private func history(_ resource: NodeComputeKind) -> AllocationHistory {
        .init(resource: resource, asOf: origin, coveredFrom: origin - 604_800,
              lastAllocStartAt: origin - 22_000, lastAllocEndAt: origin - 14_000,
              day: .init(status: .complete, coveredSeconds: 86_400, jobs: 5, users: 3, starts: 4,
                         allocatedUnitSeconds: 90_000, idleSeconds: 21_601, idleTailSeconds: 14_000),
              week: .init(status: .complete, coveredSeconds: 604_800, jobs: 7, users: 4, starts: 6,
                          allocatedUnitSeconds: 460_800, idleSeconds: 302_401, idleTailSeconds: 14_000))
    }

    func testWorkingGlassAndStorefrontUseOnlyLiveUnits() throws {
        for (used, cores) in [(0, 0), (1, 7), (2, 32)] {
            let obs = observation(0, used: used, cores: cores), scape = CityScape.build(snapshot: obs.snapshot)
            let sites = apply(SiteLifecycleLedger(), obs, scape: scape)
            for block in scape.blocks {
                let cpu = block.node.kind == .cpu, a = cpu ? cores : used, c = cpu ? 32 : 2
                let economies = try block.plotIDs.map { try XCTUnwrap(sites[$0]?.economy) }
                XCTAssertEqual(economies.compactMap(\.aperture), [Double(a) / Double(c)])
                XCTAssertEqual(economies.compactMap(\.panes).reduce(0) { $0 + $1.allocated }, a)
                XCTAssertEqual(economies.compactMap(\.panes).reduce(0) { $0 + $1.total }, c)
                for economy in economies {
                    XCTAssertEqual(economy.powered, a > 0)
                    XCTAssertEqual(economy.dark, a == 0)
                    XCTAssertNil(economy.boards); XCTAssertNil(economy.verge)
                    XCTAssertNil(economy.fade); XCTAssertNil(economy.visitors)
                    var stack = CityVoxelStack()
                    stack.box(0, 0, 0, 128, 1, 20, 0xabcdef, material: .glass, emission: 200, emissionGroup: 1)
                    stack.tenancy(economy)
                    let panes = stack.engineBoxes().filter { $0.material == .glass }
                    XCTAssertFalse(panes.isEmpty)
                    func area(_ boxes: [VoxelEngine.Box]) -> Float { boxes.reduce(0) { $0 + ($1.high.x - $1.low.x) * ($1.high.z - $1.low.z) } }
                    let glowing = area(panes.filter { $0.emission == SiteState.Mill.shopGlow })
                    XCTAssertEqual(Double(glowing / area(panes)), try XCTUnwrap(economy.panes).share, accuracy: 0.02)
                    if economy.panes?.allocated == 0 {
                        XCTAssertEqual(glowing, 0)
                        XCTAssertFalse(panes.contains { $0.color == SiteState.Mill.amber || $0.emission > 0 })
                    }
                    if economy.frontage {
                        let shop = CityVoxelProps.storefront(economy, width: 128, height: 30).engineBoxes()
                        XCTAssertEqual(shop.contains { $0.emission == SiteState.Mill.shopGlow }, a > 0)
                        XCTAssertEqual(shop.contains { $0.material == .metal }, a < c)
                    }
                }
            }
        }
    }

    func testOnlyCompleteAccountingDrivesContinuousSurfacesAndParking() throws {
        var obs = observation(0)
        obs.snapshot.nodes[0].allocationHistory = history(.gpu)
        obs.snapshot.cpuNodes[0].allocationHistory = history(.cpu)
        let city = CityScape.build(snapshot: obs.snapshot)
        let sites = apply(SiteLifecycleLedger(), obs, scape: city)
        for block in city.blocks {
            let site = try XCTUnwrap(sites[block.plotIDs[0]]), e = site.economy
            XCTAssertEqual(e.boards, 21_601.0 / 86_400)
            XCTAssertEqual(e.verge, 14_000.0 / 604_800)
            XCTAssertEqual(e.fade, 302_401.0 / 604_800)
            XCTAssertEqual(e.visitors, 3)
            let empty = CityWhyText.allocationText(site, node: block.node, rooms: 2, shown: 0)
            XCTAssertFalse(empty.contains("cars"), empty)
            XCTAssertFalse(empty.contains("parked"), empty)
            let text = CityWhyText.allocationText(site, node: block.node, rooms: 2, shown: 2)
            for label in ["2 rooms · 2 parked", "24h · 5 jobs · 3 users · 25.0h · 6.0h idle",
                          "7d · 7 jobs · 4 users · 128.0h · 84.0h idle · cont. idle 3.9h", "Last job · "] { XCTAssertTrue(text.contains(label), text) }
        }
    }
    private let idleAges: [TimeInterval] = [0, 1_800, 21_600, 86_400, 604_800]

    func testUnobservedWindowsNeverImplyNoActivity() throws {
        for status in [SnapshotSectionCoverage.Status.partial, .unavailable] {
            let window = AllocationHistory.Window(status: status, coveredSeconds: 300, jobs: 0, users: 0, starts: 0,
                                                  allocatedUnitSeconds: 0, idleSeconds: 300, idleTailSeconds: 300)
            var obs = observation(0)
            obs.snapshot.nodes[0].allocationHistory = .init(resource: .gpu, asOf: origin, coveredFrom: origin - 300,
                lastAllocStartAt: nil, lastAllocEndAt: nil, day: window, week: window)
            let city = CityScape.build(snapshot: obs.snapshot), sites = apply(SiteLifecycleLedger(), obs, scape: city)
            for block in city.blocks {
                let site = try XCTUnwrap(sites[block.plotIDs[0]])
                let economy = site.economy, text = CityWhyText.allocationText(site, node: block.node, rooms: 2, shown: 0)
                XCTAssertNil(economy.boards); XCTAssertNil(economy.verge)
                XCTAssertNil(economy.fade); XCTAssertNil(economy.visitors)
                XCTAssertFalse(text.contains("cars"), text)
                XCTAssertFalse(text.contains("0.0h"), text)
                let incomplete = block.node.allocationHistory != nil && status == .partial
                XCTAssertTrue(text.lowercased().contains(incomplete ? "partial" : block.node.allocationHistory == nil ? "no accounting history" : "no history"), text)
            }
        }
    }

    private func observation(_ seconds: TimeInterval, used: Int? = 0, cores: Int? = 0,
                             devices: [Int] = [1, 0]) -> WorldObservation {
        let stamp = origin.addingTimeInterval(seconds)
        let gpu = GPUResource(gpuType: "h200", profile: "h200", vramGB: 141, count: 2, used: used)
        let host = ClusterNode(name: "n1", gres: [gpu], state: used == 0 ? "idle" : "mix",
                               status: used == 0 ? .idle : .partial, stateLabel: "GPU", jobs: [])
        let cpu = ClusterNode(name: "c1", gres: [], state: cores == 0 ? "idle" : "mix",
                              status: cores == 0 ? .idle : .partial, stateLabel: "CPU", jobs: [],
                              cpu: .init(total: 32, allocated: cores), kind: .cpu)
        let snapshot = ClusterSnapshot(generatedAt: stamp, nodes: [host], pending: [], cpuNodes: [cpu])
        let readings = devices.map { GPUDeviceTelemetry(index: $0, name: "h200", utilizationPercent: 0) }
        return WorldObservation(snapshot: snapshot, telemetry: .init(sampledAt: stamp,
            nodes: [host.name: GPUNodeTelemetry(name: host.name, devices: readings)]))
    }

    private func apply(_ ledger: SiteLifecycleLedger, _ obs: WorldObservation, scape: CityScape,
                       cluster: String = "east", at date: Date? = nil) -> [String: SiteState.Observation] {
        let stamp = date ?? obs.snapshot.generatedAt
        return ClusterState.build(scape: scape, observation: obs, identity: .init(), lifecycle: ledger,
            clusterID: cluster, date: stamp, tier: .calm, previous: .init(),
            leases: .init(observation: obs, allocations: scape.allocations, at: stamp),
            queue: .init(snapshot: obs.snapshot, scape: scape, date: stamp),
            world: [:], fresh: obs.telemetry.freshness(at: stamp), layoutChanged: true).sites
    }

    func testPublishedOutageUsesCensusCutoffAndSurvivesRestart() throws {
        for (offset, age) in [(-86_400.0, 86_400.0), (60, 0)] {
            var snapshot = observation(0).snapshot
            snapshot.nodes[0] = ClusterNode(name: "n1", gres: snapshot.nodes[0].gres, state: "down", status: .drain, stateLabel: "Down", jobs: [])
            snapshot.nodes[0].trend = .init(downSince: origin.addingTimeInterval(offset))
            let scape = CityScape.build(snapshot: snapshot)
            let id = try XCTUnwrap(scape.plots.first { !$0.isCivic }?.id)
            for _ in 0..<2 {
                let sites = apply(SiteLifecycleLedger(), .init(snapshot: snapshot), scape: scape)
                XCTAssertEqual(sites[id]?.downFor, age)
            }
        }
    }

    func testOperationalIdleSlotsCollapseAndLongIdleReclaimsWhileActiveAndReservedStayIntact() throws {
        // Session-only verifiedIdle without operational economy never triggers destruction.
        for age in idleAges + [1_209_600, 2_419_200] {
            let unmeasured = SiteState.Observation(occupancy: .free, verifiedIdle: age, uncertain: false)
            XCTAssertFalse(unmeasured.idleDestroyed)
            XCTAssertEqual(unmeasured.surfaceWear, 0)
            XCTAssertFalse(unmeasured.reclaimed)
        }
        // Partial GPU node: allocated slot stays intact, idle slot collapses into cold ruin.
        let partial = observation(0, used: 1, cores: 8)
        let scape = CityScape.build(snapshot: partial.snapshot)
        let sites = apply(SiteLifecycleLedger(), partial, scape: scape)
        let activeGPU = try XCTUnwrap(scape.plots.first { !$0.isCivic && $0.facts.occupied })
        let idleGPU = try XCTUnwrap(scape.plots.first { !$0.isCivic && !$0.facts.occupied })
        let activeSite = try XCTUnwrap(sites[activeGPU.id])
        let idleSite = try XCTUnwrap(sites[idleGPU.id])
        XCTAssertFalse(activeSite.idleDestroyed)
        XCTAssertEqual(activeSite.surfaceWear, 0)
        XCTAssertTrue(idleSite.idleDestroyed)
        XCTAssertTrue(idleSite.surfaceWear.shellLost)
        XCTAssertFalse(idleSite.surfaceWear.footingsOnly)
        XCTAssertFalse(idleSite.reclaimed)
        XCTAssertEqual(idleSite.scorchTarget, 0)

        // Sustained 7d idle from real sacct history razes footings and reclaims without outage scorch.
        var longIdle = SiteState.Observation(occupancy: .free, uncertain: false)
        longIdle.economy = .init(units: .init(allocated: 0, total: 4), panes: .init(allocated: 0, total: 1),
                                 operational: true, frontage: true, boards: 1, verge: 0.9, fade: 0.93, visitors: 0)
        XCTAssertTrue(longIdle.idleDestroyed)
        XCTAssertTrue(longIdle.surfaceWear.footingsOnly)
        XCTAssertTrue(longIdle.reclaimed)
        XCTAssertEqual(longIdle.green, 0.9, accuracy: 1e-6)
        XCTAssertEqual(longIdle.scorchTarget, 0)

        // Reserved or fortified slots stay standing even when unallocated.
        var reserved = longIdle
        reserved.occupancy = .reserved
        XCTAssertFalse(reserved.idleDestroyed)
        XCTAssertEqual(reserved.surfaceWear, 0)
        XCTAssertFalse(reserved.reclaimed)
    }

    func testWearKnotsKeepTheLogTail() {
        func outage(_ seconds: Double) -> Wear { SiteState.Observation(health: .collapsed, downFor: seconds).wear }
        XCTAssertEqual(outage(3_600), 0)
        XCTAssertEqual(outage(5_400), 0.05, accuracy: 0.00001)
        XCTAssertEqual(outage(7_200), 0.10, accuracy: 0.00001)
        for (scorch, expected): (Double, Wear) in [(67, 0.25), (134, 0.45)] {
            let age = 7_200 * exp(scorch * log1p(5.0) / 200)
            XCTAssertEqual(outage(age), expected, accuracy: 0.00001)
            XCTAssertLessThan(outage(age - 1), outage(age))
            XCTAssertGreaterThan(outage(age + 1), outage(age))
        }
        XCTAssertGreaterThan(outage(2_419_200), outage(1_209_600))
        XCTAssertGreaterThan(outage(1_209_600), 1)
    }

    func testNewAssignmentOpensImmediatelyEvenWhenHistoryTrails() throws {
        let ledger = SiteLifecycleLedger()
        var obs = observation(0)
        obs.snapshot.nodes[0].allocationHistory = history(.gpu)
        obs.snapshot.cpuNodes[0].allocationHistory = history(.cpu)
        let city = CityScape.build(snapshot: obs.snapshot)
        _ = apply(ledger, obs, scape: city)
        var start = observation(5, used: 2, cores: 8)
        let job = ClusterJob(id: "42", user: "alice", name: "train", state: "RUNNING", elapsedSeconds: 2,
                             limitSeconds: 500, remainingSeconds: 498, nodeList: "n1", reason: "",
                             gpuRequests: [.init(type: "h200", count: 2)], startTime: origin + 3)
        start.snapshot.nodes[0].jobs = [job]
        start.snapshot.nodes[0].allocationHistory = history(.gpu)
        start.snapshot.cpuNodes[0].allocationHistory = history(.cpu)
        let active = city.updatingActivity(from: start.snapshot), sites = apply(ledger, start, scape: active)
        XCTAssertEqual(sites.values.compactMap(\.openingJob), [job.id])
        XCTAssertEqual(sites.values.flatMap(\.arrivals), [job.id])
        XCTAssertEqual(sites.values.flatMap(\.customers).map(\.jobID), [job.id], "Two GPUs do not create two customers")
        for plot in active.plots {
            let site = try XCTUnwrap(sites[plot.id]), e = site.economy
            XCTAssertTrue(e.powered); XCTAssertNil(e.boards); XCTAssertNil(e.verge)
            XCTAssertFalse(site.idleDestroyed); XCTAssertEqual(site.surfaceWear, 0); XCTAssertFalse(site.reclaimed)
            XCTAssertEqual(e.panes?.share, plot.isCivic ? 0.25 : 1)
            if e.frontage { XCTAssertEqual(e.aperture, plot.isCivic ? 0.25 : 1) }
            if !plot.isCivic { XCTAssertEqual(site.activeJobs, 1); XCTAssertEqual(site.activeUsers, 1) }
        }
        let plot = try XCTUnwrap(active.plots.first { !$0.isCivic && sites[$0.id]?.latestObservedStart != nil })
        let site = try XCTUnwrap(sites[plot.id])
        let text = CityWhyText.allocationText(site, node: plot.node, rooms: 2, shown: 0)
        XCTAssertTrue(text.contains("Last job · ") && text.contains(" · live"), text)
        XCTAssertTrue(text.contains("0/3 cars"), text)
        ledger.interrupt()
        let baseline = apply(ledger, start, scape: active)
        XCTAssertTrue(baseline.values.allSatisfy { $0.openingJob == nil && $0.arrivals.isEmpty })
        obs.snapshot.generatedAt = origin + 10
        let released = apply(ledger, obs, scape: city)
        XCTAssertTrue(released.values.allSatisfy { $0.economy.dark && $0.economy.boards == nil && $0.economy.verge == nil })
    }

    func testVerifiedCrashesAgeWithoutBecomingFreeOnBothSiteTypes() throws {
        let ledger = SiteLifecycleLedger()
        func crashed(at seconds: TimeInterval, missingCPU: Bool = false) -> WorldObservation {
            var obs = observation(seconds, used: 1, cores: 8)
            obs.snapshot.nodes[0].schedulerState = "DOWN+NOT_RESPONDING"
            obs.snapshot.cpuNodes[0].schedulerState = "DOWN"
            if missingCPU { obs.snapshot.cpuNodes = [] }
            return obs
        }
        let initial = crashed(at: 0)
        let scape = CityScape.build(snapshot: initial.snapshot)
        let gpu = try XCTUnwrap(scape.plots.first { !$0.isCivic })
        let cpu = try XCTUnwrap(scape.plots.first(where: \.isCivic))
        for id in [gpu.id, cpu.id] {
            let site = try XCTUnwrap(apply(ledger, initial, scape: scape)[id])
            XCTAssertEqual(site.health, .collapsed)
            XCTAssertEqual(site.occupancy, .unavailable)
        }
        _ = apply(ledger, crashed(at: 5, missingCPU: true), scape: scape)
        let ten = apply(ledger, crashed(at: 10), scape: scape)
        XCTAssertEqual(ten[gpu.id]?.downFor, 10)
        XCTAssertEqual(ten[cpu.id]?.downFor, 0)
        let twenty = apply(ledger, crashed(at: 20), scape: scape)
        XCTAssertEqual(twenty[gpu.id]?.downFor, 20)
        XCTAssertEqual(twenty[cpu.id]?.downFor, 10)
        ledger.inject(gpu.id, down: 21_600)
        ledger.inject(cpu.id, down: 43_200)
        let thirty = apply(ledger, crashed(at: 30), scape: scape)
        XCTAssertEqual(thirty[gpu.id]?.scorchTarget, 122)
        XCTAssertEqual(thirty[cpu.id]?.scorchTarget, 200)
        for id in [gpu.id, cpu.id] {
            XCTAssertEqual(thirty[id]?.health, .collapsed)
            XCTAssertEqual(thirty[id]?.green, 0)
            XCTAssertEqual(thirty[id]?.verifiedIdle, 0)
            XCTAssertEqual(thirty[id]?.occupancy, .unavailable)
        }
        let recovery = observation(35, used: 2, cores: 8)
        let recovered = apply(ledger, recovery, scape: CityScape.build(snapshot: recovery.snapshot))
        for id in [gpu.id, cpu.id] {
            let active = try XCTUnwrap(recovered[id])
            XCTAssertEqual(active.surfaceWear, 0)
            XCTAssertFalse(active.reclaimed)
            XCTAssertEqual(active.green, 0)
            XCTAssertEqual(active.scorchTarget, 0)
            XCTAssertLessThan(active.wear, try XCTUnwrap(thirty[id]).wear)
            XCTAssertGreaterThan(active.wear, 0)
            XCTAssertNil(recovered[id]?.health)
            XCTAssertEqual(recovered[id]?.downFor, 0)
            XCTAssertEqual(recovered[id]?.occupancy, .allocated)
        }
    }
    func testSustainedOutageOrMeasuredSevenDayIdleCanReclaimLand() {
        XCTAssertFalse(SiteState.Observation(health: .collapsed, downFor: 7_200).reclaimed)
        XCTAssertTrue(SiteState.Observation(health: .collapsed, downFor: 2_419_200).reclaimed)
        XCTAssertFalse(SiteState.Observation(occupancy: .free, verifiedIdle: 2_419_200, uncertain: false).reclaimed)
        var idleWeek = SiteState.Observation(occupancy: .free, uncertain: false)
        idleWeek.economy = .init(units: .init(allocated: 0, total: 1), panes: .init(allocated: 0, total: 1),
                                 operational: true, frontage: true, boards: 1, verge: 0.85, fade: 0.90, visitors: 0)
        XCTAssertTrue(idleWeek.reclaimed)
        XCTAssertFalse(Wear(0.749).footingsOnly)
        XCTAssertTrue(Wear(0.75).footingsOnly)
    }
}

@MainActor
final class QueueLedgerTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func node(_ name: String, _ type: String, used: Int = 0, jobs: [ClusterJob] = []) -> ClusterNode {
        let hardware = GPUHardwareProfile.lookup(type)
        return .init(name: name, gres: [.init(gpuType: type, profile: hardware.profile, vramGB: hardware.vramGB, count: 4, used: used)],
                     state: used == 0 ? "IDLE" : used == 4 ? "ALLOCATED" : "MIXED",
                     status: used == 0 ? .idle : used == 4 ? .busy : .partial, stateLabel: "fixture", jobs: jobs)
    }

    private func pending(_ id: String, count: Int = 1, type: String? = nil, hosts: Set<String>? = nil,
                         reason: String = "Resources", age: Double = 20, user: String = "peer") -> PendingJob {
        .init(id: id, user: user, name: "fixture", reason: reason, limitSeconds: nil, gpuRequests: [.init(type: type, count: count)],
              reqNodes: hosts, submittedAt: now - age)
    }

    func testSharedStopCountsUniquePendingRowsWithoutAssigningThemToHosts() throws {
        let row = pending("tier", type: "H200"), generic = pending("generic")
        let snapshot = ClusterSnapshot(generatedAt: now, nodes: [node("n15", "H200"), node("n16", "H200")],
                                       pending: [row, generic, row])
        let city = CityScape.build(snapshot: snapshot), queue = QueueLedger(snapshot: snapshot, scape: city, date: now)
        XCTAssertEqual(queue.gpu.map(\.job.id), [row.id, generic.id])
        for plot in city.plots {
            XCTAssertEqual(queue.stagingDepth(plot.id), 0)
            let notice = try XCTUnwrap(queue.sharedStop(for: plot))
            XCTAssertEqual(notice.rows, 2)
            XCTAssertEqual(notice.typed, 1)
            XCTAssertEqual(notice.generic, 1)
        }
    }

    func testOnlyRequiredDestinationsUseLocalQueuePositions() throws {
        let running = ClusterJob(id: "active", user: "peer", name: "run", state: "RUNNING", elapsedSeconds: 200, limitSeconds: 2_000,
                                 remainingSeconds: 1_800, nodeList: "n15", reason: "", gpuRequests: [.init(type: "H200", count: 2)])
        let jobs = [pending("heavy", count: 4, hosts: ["n15"], age: 2_000), pending("typed", count: 2, type: "H200", age: 400),
                    pending("held", hosts: ["n15"], reason: "JobHeldUser"), pending("mine", hosts: ["n15"], user: "qzhou29"),
                    pending("wild"), pending("a100", type: "A100"), pending("old", hosts: ["n16"], age: 7_201)]
        let snapshot = ClusterSnapshot(generatedAt: now, nodes: [node("n15", "H200", used: 2, jobs: [running]), node("n16", "RTX_PRO_6000"),
                                      node("n17", "A100"), node("n18", "L40S")], pending: jobs)
        let scape = CityScape.build(snapshot: snapshot), ledger = QueueLedger(snapshot: snapshot, scape: scape, date: now)
        let n15 = try XCTUnwrap(scape.allocations.plotIDsByHost["n15"]), n18 = try XCTUnwrap(scape.allocations.plotIDsByHost["n18"]?.first)
        XCTAssertEqual(n15.map(ledger.depth), [4, 4, 4, 4])
        XCTAssertEqual(n15.count(where: ledger.handoff), 2)
        XCTAssertEqual(ledger.depth(n18), 0)
        XCTAssertFalse(ledger.hasHandoffCandidate(n18))
        XCTAssertEqual(ledger.highway.map(\.job.id), ["typed", "wild", "a100"])
        XCTAssertNil(ledger.entries["typed"]?.primaryHost)
        XCTAssertNil(ledger.entries["a100"]?.primaryHost)
        XCTAssertEqual(ledger.entries["mine"]?.position, 2)
        XCTAssertEqual(ledger.entries["old"]?.wait(at: now), .locked)
        XCTAssertEqual(ledger.entries["heavy"]?.wait(at: now), .boarding)
        XCTAssertEqual(ledger.entries["typed"]?.wait(at: now), .moderate)
        XCTAssertEqual(ledger.entries["held"]?.wait(at: now), .held)
    }

    func testForecastBoardingSupersedesLongWaitAtTheThirtyMinuteBoundaryButNotHolds() throws {
        var ready = pending("ready", hosts: ["n15"], reason: "BeginTime", age: 8_000)
        ready.startEstimate = now + 1_801
        var held = pending("held", hosts: ["n16"], reason: "JobHeldUser", age: 8_000)
        held.startEstimate = now + 300
        let snapshot = ClusterSnapshot(generatedAt: now, nodes: [node("n15", "H200"), node("n16", "A100")], pending: [ready, held])
        let scape = CityScape.build(snapshot: snapshot)
        let before = QueueLedger(snapshot: snapshot, scape: scape, date: now)
        let after = QueueLedger(snapshot: snapshot, scape: scape, date: now + 1)
        XCTAssertEqual(before.entries[ready.id]?.wait(at: now), .locked)
        XCTAssertEqual(before.nextBoundary, now + 1)
        XCTAssertEqual(after.entries[ready.id]?.wait(at: now + 1), .boarding)
        XCTAssertEqual(after.entries[held.id]?.wait(at: now + 1), .held)
        let holdPlot = try XCTUnwrap(after.entries[held.id]?.primaryPlotID)
        XCTAssertFalse(after.hasHandoffCandidate(holdPlot))
    }

    func testTierBlockerUsesItsHeadAndDoesNotClaimOtherEligibleCapacity() {
        let jobs = [pending("other-tier", type: "A100"), pending("large", count: 4, type: "H200"), pending("small", type: "H200")]
        var snapshot = ClusterSnapshot(generatedAt: now, nodes: [node("n15", "H200", used: 2), node("n17", "A100")], pending: jobs)
        func labels() -> [String] { QueueLedger.fullNodeBlockers(snapshot: snapshot, gpu: snapshot.gpuPending).map(\.text) }
        XCTAssertEqual(labels(), ["2 queued (4g) · waiting for full node (2/4 free)"])
        snapshot.nodes.append(node("n18", "H200"))
        XCTAssertTrue(labels().isEmpty, "Another H200 node can already fit the tier request")
        snapshot.nodes.removeLast()
        snapshot.pending = [jobs[0], jobs[2], jobs[1]]
        XCTAssertTrue(labels().isEmpty, "A large request behind a fitting head is not a head-of-line blocker")
    }

    func testExplicitHostBeatsForecastAndForecastBeatsTierInference() throws {
        var req = pending("req", type: "NVIDIA RTX PRO 6000", hosts: ["n16"])
        req.schedNodes = ["n15"]
        var scheduled = pending("forecast", type: "H200")
        scheduled.schedNodes = ["n15", "n18"]
        scheduled.requestedNodes = 2
        let pendingUnknown = pending("unknown", hosts: ["no-inventory"])
        var planned = node("n19", "H200")
        planned.schedulerState = "IDLE-"
        let drained = ClusterNode(name: "n20", gres: planned.gres, state: "DRAIN", status: .drain, stateLabel: "fixture", jobs: [])
        let snapshot = ClusterSnapshot(generatedAt: now, nodes: [node("n15", "H200"), node("n16", "RTX_PRO_6000"), node("n18", "H200"), planned, drained],
                                       pending: [req, scheduled, pendingUnknown, pending("planned", hosts: ["n19"]),
                                                 pending("drained", hosts: ["n20"]), pending("wrong-tier", type: "A100", hosts: ["n15"]),
                                                 pending("too-large", count: 5, type: "H200")])
        let scape = CityScape.build(snapshot: snapshot), ledger = QueueLedger(snapshot: snapshot, scape: scape, date: now)
        XCTAssertEqual(ledger.entries["req"]?.primaryHost, "n16")
        let n18 = try XCTUnwrap(scape.allocations.plotIDsByHost["n18"]?.first)
        XCTAssertEqual(ledger.depth(n18), 1)
        XCTAssertNil(ledger.entries["forecast"]?.primaryHost)
        XCTAssertNil(ledger.entries["forecast"]?.primaryPlotID)
        for id in ["unknown", "planned", "drained", "wrong-tier", "too-large"] {
            XCTAssertEqual(ledger.entries[id]?.plotIDs, [], id)
        }
        XCTAssertEqual(ledger.highway.map(\.job.id), ["forecast", "unknown", "planned", "drained", "wrong-tier", "too-large"])
    }

    func testReservationsHaveIndependentHalfOpenIntervals() throws {
        let start = now + 3_600
        let reservation = ClusterReservation(name: "class", nodes: ["n15", "n16"], start: start, end: start + 1_800)
        let small = ClusterReservation(name: "short", nodes: ["n17"], start: start, end: start + 3_600)
        let jobs = [pending("multi", count: 2, hosts: ["n15", "n16"]), pending("next", hosts: ["n16"])]
        let snapshot = ClusterSnapshot(generatedAt: now, nodes: [node("n15", "H200"), node("n16", "H200"), node("n17", "A100")],
                                       pending: jobs, reservations: [reservation, small])
        let scape = CityScape.build(snapshot: snapshot)
        let a = try XCTUnwrap(scape.allocations.plotIDsByHost["n15"]?.first), b = try XCTUnwrap(scape.allocations.plotIDsByHost["n16"]?.first)
        let c = try XCTUnwrap(scape.allocations.plotIDsByHost["n17"]?.first)
        func stage(_ date: Date) -> QueueLedger {
            QueueLedger(snapshot: snapshot, scape: scape, date: date)
        }
        let upcoming = stage(now)
        XCTAssertEqual(upcoming.entries["multi"]?.size, .distributed)
        XCTAssertNil(upcoming.entries["multi"]?.primaryHost)
        XCTAssertEqual(upcoming.entries["next"]?.position, 0)
        XCTAssertEqual(upcoming.depth(a), 1)
        XCTAssertEqual(upcoming.depth(b), 2)
        XCTAssertEqual(upcoming.reservations[a]?.phase, .upcoming)
        XCTAssertFalse(upcoming.reserved(a))
        let active = stage(start)
        XCTAssertTrue(active.reserved(c))
        XCTAssertTrue(active.fortified(c))
        XCTAssertTrue(active.fortified(a) && active.fortified(b))
        let ended = stage(reservation.end)
        XCTAssertFalse(ended.reserved(a))
        XCTAssertTrue(ended.reserved(c))
        XCTAssertFalse(stage(small.end).reserved(c))
    }
}
