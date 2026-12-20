import XCTest
@testable import ColbyGPUCluster
import SwiftUI
import simd

// Narrative bands are test oracles only; simulation and art use the continuous scalar.
enum WearBand: Int, CaseIterable { case maintained, weathered, overgrown, derelict, reclaimed
    var sample: Wear { [0, 0.18, 0.35, 0.60, 1][rawValue] } }
extension Wear {
    var band: WearBand {
        self < 0.10 ? .maintained : self < 0.25 ? .weathered : self < 0.45 ? .overgrown : self < 0.75 ? .derelict : .reclaimed }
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
                    let panes = stack.rasterize().pixels.filter { $0.alpha > 0 && $0.material == .glass }
                    XCTAssertFalse(panes.isEmpty)
                    let glowing = panes.count { $0.emission == SiteState.Mill.shopGlow }
                    XCTAssertEqual(Double(glowing) / Double(panes.count), try XCTUnwrap(economy.panes).share, accuracy: 0.02)
                    if economy.panes?.allocated == 0 {
                        XCTAssertEqual(glowing, 0)
                        XCTAssertFalse(panes.contains { $0.color == SiteState.Mill.amber || $0.emission > 0 })
                    }
                    if economy.frontage {
                        let shop = CityVoxelProps.storefront(economy, width: 128, height: 30).rasterize().pixels
                        XCTAssertEqual(shop.contains { $0.emission == SiteState.Mill.shopGlow }, a > 0)
                        XCTAssertEqual(shop.contains { $0.alpha > 0 && $0.material == .metal }, a < c)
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
            let text = CityWhyText.allocationText(site, node: block.node, rooms: 2, shown: 2)
            for label in ["2 rooms · 2/3 cars", "24h · 5 jobs · 3u · 25.0h · 6.0h idle",
                          "7d · 7 jobs · 4u · 128.0h · 84.0h idle · cont. idle 3.9h", "Last · "] { XCTAssertTrue(text.contains(label), text) }
        }
        let world = CityWorldSimulation(), paths = CitySceneStaticPaths(scape: city)
        world.reconcile(scape: city, date: origin, reduceMotion: true, observation: obs)
        let frame = world.frame(scape: city, staticPaths: paths, date: origin, band: .street, reduceMotion: true)
        for block in city.blocks {
            let spots = block.plotIDs.flatMap { paths.placement.commuteSpots[$0] ?? [] }
            let shown = frame.vehicles.visitorsShown[block.node.name] ?? 0
            let cars = block.plotIDs.flatMap { frame.vehicles.commuteByPlotID[$0] ?? [] }.filter { $0.id.hasPrefix("visitor-") }
            XCTAssertEqual(cars.count, shown)
            XCTAssertLessThanOrEqual(shown, min(3, spots.count))
            XCTAssertEqual(Set(cars.map { CityFootKey($0.worldPosition) }).count, shown)
            for car in cars { XCTAssertTrue(spots.contains { $0.center == car.worldPosition }) }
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

    func testUnknownFreezesAxisAndW43AxesRecover() {
        let host = observation(0).snapshot.nodes[0]
        var site = SiteState.Observation(), deep = SlotEvidence()
        func drive(_ value: Double?) {
            deep.nv = value; deep.throttle = value; deep.fault = value; deep.scar = value; deep.vault = value
            deep.freight = value; deep.relay = value; deep.serve = value; deep.train = value; deep.eval = value
        }
        drive(1)
        site.advanceDeep(deep, node: host, dt: 21600, held: true)
        let high = site.axes
        drive(nil)
        site.advanceDeep(deep, node: host, dt: 3600, held: true)
        XCTAssertEqual(site.axes, high)
        deep.stale = true
        site.advanceDeep(deep, node: host, dt: 480, held: true)
        XCTAssertEqual(site.axes[.sync].age, 21600 / exp(1.0), accuracy: 1e-6)
        drive(0)
        let axes = DurationBank.Axis.allCases.dropFirst(7)
        for _ in 0..<10 {
            let previous = site.axes
            site.advanceDeep(deep, node: host, dt: 7200, held: true)
            for axis in axes { XCTAssertLessThan(site.axes[axis].age, previous[axis].age) }
        }
        for axis in axes {
            XCTAssertEqual(high[axis].age, 21600)
            XCTAssertLessThan(site.depth(axis), 0.05)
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

    func testIdleAgesNeverDamageHealthySites() {
        for age in idleAges + [1_209_600, 2_419_200] {
            let site = SiteState.Observation(occupancy: .free, verifiedIdle: age, uncertain: false)
            XCTAssertEqual(site.green, 0)
            XCTAssertEqual(site.surfaceWear, 0)
            XCTAssertEqual(site.wear, 0)
            XCTAssertFalse(site.surfaceWear.shellLost)
            XCTAssertFalse(site.surfaceWear.footingsOnly)
            XCTAssertEqual(CitySiteSuccession.Growth(site.green, area: 10000).saplings, 0)
        }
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

    func testLedgerLegacyDecode() throws {
        let suite = "SiteLifecycleTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let scape = CityScape.build(snapshot: observation(0).snapshot)
        let id = try XCTUnwrap(scape.plots.first { !$0.isCivic && $0.gpuIndex == 1 }).id
        _ = apply(SiteLifecycleLedger(defaults: defaults), observation(0), scape: scape)
        let key = try XCTUnwrap(defaults.persistentDomain(forName: suite)?.keys.first { $0.hasPrefix("city.site-history.v1.") })
        let v1: [[String: Any]] = [["host": "n1", "device": 1, "type": "h200"],
                                   ["occupancy": "free", "verified": origin, "idle": 86_400.0],
                                   ["host": "n1", "device": 2, "type": "h200"],
                                   ["occupancy": "unavailable", "health": RuinTier.collapsed.rawValue, "verified": origin, "idle": 21_600.0]]
        defaults.set(try PropertyListSerialization.data(fromPropertyList: v1, format: .binary, options: 0), forKey: key)
        let ledger = SiteLifecycleLedger(defaults: defaults)
        let loaded = apply(ledger, observation(5), scape: scape)
        let recovered = try XCTUnwrap(scape.plots.first { !$0.isCivic && $0.gpuIndex == 2 }).id
        XCTAssertEqual(loaded[recovered]?.verifiedIdle, 0, "A legacy crash must not seed greenery on recovery")
        let site = try XCTUnwrap(loaded[id])
        XCTAssertEqual(site.verifiedIdle, 86_400)
        XCTAssertEqual(site.downFor, 0)
        XCTAssertEqual(site.wear.band, .maintained)
        XCTAssertEqual(apply(ledger, observation(10), scape: scape)[id]?.verifiedIdle, 86_405)
    }

    func testIdleCannotDamageRoadsOrCloseThemToTraffic() {
        let director = CityWorldSimulation()
        let scape = CityScape.build(snapshot: observation(0).snapshot)
        let paths = CitySceneStaticPaths(scape: scape)
        func condition(at seconds: Double, age: Double? = nil, used: Int = 0) -> CityRoadCondition? {
            let obs = observation(seconds, used: used)
            let current = scape.updatingActivity(from: obs.snapshot)
            if let age { for plot in current.plots { director.siteLedger.inject(plot.id, idle: age) } }
            director.reconcile(scape: current, date: obs.snapshot.generatedAt, reduceMotion: true, observation: obs)
            return director.roadCondition(scape: current, staticPaths: paths)
        }
        XCTAssertNil(condition(at: 0))
        for (i, age) in idleAges.enumerated() { XCTAssertNil(condition(at: Double(i + 1), age: age)) }
        XCTAssertNil(condition(at: 10, used: 1))
    }

    func testEquivalentPollsKeepBothSiteTypesIntactAndChangeOnlyAllocatedUnits() throws {
        let world = CityWorldSimulation()
        let idle = CityScape.build(snapshot: observation(0).snapshot)
        var obs = observation(0)
        for index in idleAges.indices {
            obs.snapshot.generatedAt = origin + Double(index * 5)
            for plot in idle.plots { world.siteLedger.inject(plot.id, idle: idleAges[index]) }
            world.reconcile(scape: idle, date: obs.snapshot.generatedAt, reduceMotion: true, observation: obs)
            for plot in idle.plots {
                let site = try XCTUnwrap(world.sites[plot.id])
                XCTAssertEqual(site.wear.band, .maintained, plot.id)
                XCTAssertEqual(site.occupancy, .free)
                XCTAssertFalse(site.uncertain)
                XCTAssertNil(site.health)
            }
        }
        let active = observation(25, used: 1, cores: 2)
        let scape = CityScape.build(snapshot: active.snapshot)
        world.reconcile(scape: scape, date: active.snapshot.generatedAt, reduceMotion: false, observation: active)
        let gpu = try XCTUnwrap(scape.plots.first { !$0.isCivic && $0.mode == .lit })
        let sibling = try XCTUnwrap(scape.plots.first { !$0.isCivic && $0.mode == .vacant })
        let cpu = try XCTUnwrap(scape.plots.first(where: \.isCivic))
        for id in [gpu.id, cpu.id] {
            XCTAssertEqual(world.sites[id]?.occupancy, .allocated)
            let occupied = try XCTUnwrap(world.sites[id])
            XCTAssertEqual(occupied.surfaceWear, 0)
            XCTAssertEqual(occupied.axes[.jobless].age, 0)
            XCTAssertEqual(occupied.wear, 0)
            XCTAssertEqual(world.sites[id]?.lastConfirmedBusyAt, active.snapshot.generatedAt)
        }
        XCTAssertEqual(world.sites[sibling.id]?.wear.band, .maintained)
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
            XCTAssertEqual(e.panes?.share, plot.isCivic ? 0.25 : 1)
            if e.frontage { XCTAssertEqual(e.aperture, plot.isCivic ? 0.25 : 1) }
            if !plot.isCivic { XCTAssertEqual(site.activeJobs, 1); XCTAssertEqual(site.activeUsers, 1) }
        }
        ledger.interrupt()
        let baseline = apply(ledger, start, scape: active)
        XCTAssertTrue(baseline.values.allSatisfy { $0.openingJob == nil && $0.arrivals.isEmpty })
        obs.snapshot.generatedAt = origin + 10
        let released = apply(ledger, obs, scape: city)
        XCTAssertTrue(released.values.allSatisfy { $0.economy.dark && $0.economy.boards == nil && $0.economy.verge == nil })
    }

    func testLiveAllocationSurvivesAnUnobservedJobSection() throws {
        var obs = observation(0, used: 1, cores: 16)
        obs.snapshot.coverage = ["nodes": .init(status: .complete, observedAt: origin),
                                 "jobs": .init(status: .unavailable, observedAt: nil)]
        let city = CityScape.build(snapshot: obs.snapshot), sites = apply(SiteLifecycleLedger(), obs, scape: city)
        for block in city.blocks {
            let site = try XCTUnwrap(sites[block.plotIDs[0]])
            XCTAssertEqual(site.economy.aperture, 0.5)
            XCTAssertNil(site.activeJobs); XCTAssertNil(site.activeUsers)
            XCTAssertTrue(site.customers.isEmpty)
        }
    }

    func testBusyUnallocatedDeviceIsNotVerifiedFree() throws {
        var obs = observation(5)
        let reading = GPUDeviceTelemetry(index: 0, name: "h200", utilizationPercent: 100)
        obs.telemetry = .init(sampledAt: origin + 5, nodes: ["n1": GPUNodeTelemetry(name: "n1", devices: [reading])])
        let city = CityScape.build(snapshot: obs.snapshot), ledger = SiteLifecycleLedger()
        let plot = try XCTUnwrap(city.plots.first { !$0.isCivic && $0.gpuIndex == 1 })
        XCTAssertEqual(apply(ledger, observation(0), scape: city)[plot.id]?.occupancy, .free)
        XCTAssertEqual(apply(ledger, obs, scape: city)[plot.id]?.occupancy, .unknown)
        XCTAssertEqual(apply(SiteLifecycleLedger(), obs, scape: city)[plot.id]?.occupancy, .unknown)
    }

    func testReoccupyingOnlyTheClaimedDeviceAndReplayDoesNotAgeIt() throws {
        let ledger = SiteLifecycleLedger(), idle = observation(0)
        let vacant = CityScape.build(snapshot: idle.snapshot)
        _ = apply(ledger, idle, scape: vacant)
        _ = apply(ledger, observation(60), scape: vacant)
        let first = observation(75, used: 1), active = CityScape.build(snapshot: first.snapshot)
        let held = try XCTUnwrap(active.plots.first { !$0.isCivic && $0.mode == .lit }?.id)
        let free = try XCTUnwrap(active.plots.first { !$0.isCivic && $0.mode == .vacant }?.id)
        _ = apply(ledger, first, scape: active)
        let poll = observation(90, used: 1), live = apply(ledger, poll, scape: active)
        let tenant = try XCTUnwrap(live[held])
        XCTAssertEqual(tenant.green, 0)
        XCTAssertEqual(tenant.axes[.jobless].age, 0)
        XCTAssertEqual(live[free]?.verifiedIdle, 90)
        XCTAssertEqual(tenant.parked.age, 30)
        XCTAssertEqual(apply(ledger, poll, scape: active)[held]?.axes, tenant.axes)
        ledger.interrupt()
        XCTAssertEqual(apply(ledger, observation(115, used: 1), scape: active)[held]?.axes, tenant.axes)
    }

    func testPersistenceExcludesClosedSleepSourceSwitchAndRepeatedTimestamp() throws {
        let suite = "SiteLifecycleTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let scape = CityScape.build(snapshot: observation(0).snapshot)
        let id = try XCTUnwrap(scape.plots.first { !$0.isCivic && $0.gpuIndex == 2 }).id
        var ledger = SiteLifecycleLedger(defaults: defaults)
        _ = apply(ledger, observation(0), scape: scape)
        XCTAssertEqual(apply(ledger, observation(10), scape: scape)[id]?.verifiedIdle, 10)
        ledger = SiteLifecycleLedger(defaults: defaults)
        XCTAssertEqual(apply(ledger, observation(14), scape: scape)[id]?.verifiedIdle, 10)
        XCTAssertEqual(apply(ledger, observation(14), scape: scape)[id]?.verifiedIdle, 10)
        ledger.interrupt()
        _ = apply(ledger, observation(14), scape: scape)
        XCTAssertEqual(apply(ledger, observation(19), scape: scape)[id]?.verifiedIdle, 10)
        XCTAssertEqual(apply(ledger, observation(21_619), scape: scape)[id]?.verifiedIdle, 10)
        XCTAssertEqual(apply(ledger, observation(21_624), scape: scape)[id]?.verifiedIdle, 15)
        XCTAssertEqual(apply(ledger, observation(21_625), scape: scape, cluster: "west")[id]?.verifiedIdle, 0)
        XCTAssertEqual(apply(ledger, observation(21_628), scape: scape)[id]?.verifiedIdle, 15)
        XCTAssertEqual(apply(ledger, observation(21_633), scape: scape)[id]?.verifiedIdle, 20)
    }

    func testOnlyReportedPhysicalDeviceAgesAndMissingRowsBreakContinuity() throws {
        let scape = CityScape.build(snapshot: observation(0).snapshot)
        let first = try XCTUnwrap(scape.plots.first { !$0.isCivic && $0.gpuIndex == 1 }).id
        let second = try XCTUnwrap(scape.plots.first { !$0.isCivic && $0.gpuIndex == 2 }).id
        let ledger = SiteLifecycleLedger()
        _ = apply(ledger, observation(0), scape: scape)
        let partial = apply(ledger, observation(5, devices: [1]), scape: scape)
        XCTAssertEqual(partial[first]?.verifiedIdle, 0)
        XCTAssertEqual(partial[first]?.uncertain, true)
        XCTAssertEqual(partial[second]?.verifiedIdle, 5)
        XCTAssertEqual(apply(ledger, observation(10), scape: scape)[first]?.verifiedIdle, 0)
        var stale = observation(15)
        stale.telemetry.sampledAt = origin.addingTimeInterval(-120)
        XCTAssertEqual(apply(ledger, stale, scape: scape)[second]?.verifiedIdle, 10)
        XCTAssertEqual(apply(ledger, observation(20), scape: scape)[second]?.verifiedIdle, 10)
        var absent = observation(25)
        absent.snapshot.nodes = []
        XCTAssertEqual(apply(ledger, absent, scape: scape)[second]?.uncertain, true)
        XCTAssertEqual(apply(ledger, observation(30), scape: scape)[second]?.verifiedIdle, 10)
        var partialScheduler = observation(35)
        partialScheduler.snapshot.incomplete = ["capacity.nodes"]
        XCTAssertEqual(apply(ledger, partialScheduler, scape: scape)[second]?.uncertain, true)
        XCTAssertEqual(apply(ledger, observation(40), scape: scape)[second]?.verifiedIdle, 10)
        XCTAssertEqual(apply(ledger, observation(45), scape: scape, at: origin.addingTimeInterval(145))[second]?.uncertain, true)
        XCTAssertEqual(apply(ledger, observation(50), scape: scape)[second]?.verifiedIdle, 10)
        XCTAssertEqual(apply(ledger, observation(55), scape: scape)[second]?.verifiedIdle, 15)
    }

    func testPartialCensusReplayedSectionAndAmbiguousDeviceBreakIdleEvidence() throws {
        let epoch = Date(timeIntervalSinceReferenceDate: 710_000_000)
        let ledger = SiteLifecycleLedger()
        func idle(at second: Double, jobTime: Double? = nil, partial: Bool = false, duplicate: Bool = false) throws -> SiteState.Observation {
            let now = epoch + second
            var snapshot = CityScenario.decaySnapshot(date: now, used: 1)
            snapshot.coverage = [
                "nodes": .init(status: .complete, observedAt: now),
                "jobs": .init(status: partial ? .partial : .complete, observedAt: epoch + (jobTime ?? second)),
                "reservations": .init(status: .complete, observedAt: now),
            ]
            if duplicate {
                snapshot.telemetry?.nodes["n1"]?.devices.append(.init(index: 5, name: "H200", utilizationPercent: 0))
            }
            let scape = CityScape.build(snapshot: snapshot)
            let slot = try XCTUnwrap(scape.plots.first { $0.node.name == "n1" && $0.gpuIndex == 6 })
            let results = apply(ledger, .init(snapshot: snapshot, telemetry: snapshot.telemetry ?? .empty),
                                scape: scape, cluster: "coverage", at: now)
            return try XCTUnwrap(results[slot.id])
        }
        XCTAssertEqual(try idle(at: 0).verifiedIdle, 0)
        XCTAssertEqual(try idle(at: 5).verifiedIdle, 5)
        XCTAssertTrue(try idle(at: 7, partial: true).uncertain)
        XCTAssertEqual(try idle(at: 10).verifiedIdle, 5)
        XCTAssertTrue(try idle(at: 12, jobTime: 4).uncertain)
        XCTAssertEqual(try idle(at: 15).verifiedIdle, 5)
        XCTAssertTrue(try idle(at: 17, duplicate: true).uncertain)
        XCTAssertEqual(try idle(at: 20).verifiedIdle, 5)
        XCTAssertEqual(try idle(at: 25).verifiedIdle, 10)
    }

    func testRetainedLeaseAndReservedCoresProtectOnlyTheirOwnResources() throws {
        var obs = observation(0)
        let scape = CityScape.build(snapshot: obs.snapshot)
        let ledger = SiteLifecycleLedger()
        obs.snapshot.leases = [.init(id: "retained", profile: "h200", state: "acquiring", jobID: nil,
                                     jobState: nil, node: "n1", expiresAt: nil)]
        obs.snapshot.reservationNodes = ["class": ["c1"]]
        for plot in scape.plots { ledger.inject(plot.id, idle: 604_800) }
        _ = apply(ledger, obs, scape: scape)
        obs.snapshot.generatedAt = origin.addingTimeInterval(20)
        let sites = apply(ledger, obs, scape: scape)
        let core = try XCTUnwrap(scape.plots.first(where: \.isCivic))
        XCTAssertEqual(sites[core.id]?.occupancy, .reserved)
        let gpu = scape.plots.filter { !$0.isCivic }.compactMap { sites[$0.id] }
        XCTAssertEqual(gpu.filter { $0.occupancy == .reserved }.map(\.wear.band), [.maintained])
        XCTAssertEqual(gpu.filter { $0.occupancy == .free }.map(\.wear.band), [.maintained])
        let missing = observation(25, used: nil, cores: nil)
        let hidden = apply(ledger, missing, scape: CityScape.build(snapshot: missing.snapshot))
        XCTAssertTrue(hidden.values.allSatisfy(\.uncertain))
    }

    func testTimedReservationFortifiesWithoutInfectionAndRestoresAtRelease() throws {
        let city = CityScape.build(snapshot: observation(0).snapshot)
        let paths = CitySceneStaticPaths(scape: city), world = CityWorldSimulation()
        let plot = try XCTUnwrap(city.plots.first { $0.isCivic }), id = plot.id
        func sample(_ seconds: Double) -> CityFrameState {
            var input = observation(seconds)
            input.snapshot.reservationNodes = ["class": ["c1"]]
            input.snapshot.reservations = [.init(name: "class", nodes: ["c1"], start: origin + 1, end: origin + 8)]
            let date = input.snapshot.generatedAt
            world.reconcile(scape: city, date: date, reduceMotion: true, observation: input)
            return world.frame(scape: city, staticPaths: paths, date: date, band: .city, reduceMotion: true)
        }
        let early = sample(0)
        XCTAssertEqual(early.directives.sites[id]?.occupancy, .free)
        XCTAssertTrue(early.activityText(for: id).contains("Reservation: class"))
        _ = sample(1)
        let active = sample(3)
        let zone = try XCTUnwrap(active.directives.world.containments[id])
        XCTAssertEqual(active.directives.sites[id]?.occupancy, .reserved)
        XCTAssertNil(active.directives.ruinTiers[id])
        XCTAssertTrue(active.activityText(for: id).contains("Active reservation: class"))
        XCTAssertEqual(zone.strength, 0)
        XCTAssertEqual(active.directives.world.phase(id), .lockdown)
        XCTAssertTrue(zone.cells.isEmpty)
        XCTAssertTrue(active.directives.world.field.islands.contains(id))
        XCTAssertTrue(zone.blueprint.isEmpty, "Island lockdowns never dispatch ground builders")
        XCTAssertEqual(active.directives.world.field.barrierCount, 0)
        XCTAssertFalse(active.directives.world.crews.contains { $0.role == .military && $0.phase != .idle })
        XCTAssertTrue(active.directives.world.motion.bodies.isEmpty)
        XCTAssertNil(active.fantasy.golem.threat)
        let after = sample(8)
        XCTAssertEqual(after.directives.sites[id]?.occupancy, .free)
        XCTAssertFalse(after.activityText(for: id).contains("class"))
        XCTAssertNil(after.directives.world.phase(id))
        XCTAssertTrue(after.directives.world.log.events.contains(.containment(id, .cleared)))
        XCTAssertEqual(after.directives.world.plots[id]?.life, .vacant)
        XCTAssertNil(after.fantasy.golem.recoverySite)
        XCTAssertFalse(after.directives.world.crews.contains { $0.plot == plot.id && $0.job == 2 })
        XCTAssertEqual(sample(120).directives.world.plots[id]?.life, .vacant)
    }

    func testPlannedMaintenanceClearsInfectionAndDrainedGPURecoversWithoutAJob() throws {
        let base = CityScape.build(snapshot: observation(0).snapshot)
        let paths = CitySceneStaticPaths(scape: base), world = CityWorldSimulation()
        let plot = try XCTUnwrap(base.plots.first { !$0.isCivic }), id = plot.id
        func sample(_ seconds: Double, state: String, running: Bool = false) -> CityFrameState {
            var input = observation(seconds, used: running ? 1 : 0)
            let jobs: [ClusterJob] = running ? [.init(id: "running", user: "ops", name: "demo", state: "RUNNING",
                elapsedSeconds: 30, limitSeconds: nil, remainingSeconds: nil, nodeList: "n1", reason: "")] : []
            let node = input.snapshot.nodes[0]
            input.snapshot.nodes[0] = .init(name: node.name, gres: node.gres, state: state, status: state == "idle" ? .idle : .drain,
                stateLabel: state, jobs: jobs)
            let city = base.updatingActivity(from: input.snapshot), date = input.snapshot.generatedAt
            world.reconcile(scape: city, date: date, reduceMotion: true, observation: input)
            return world.frame(scape: city, staticPaths: paths, date: date, band: .city, reduceMotion: true)
        }
        let infected = sample(0, state: "drng", running: true).directives
        let outbreak = try XCTUnwrap(infected.world.containments[id])
        XCTAssertEqual(infected.ruinTiers[id], .quarantined)
        XCTAssertFalse(outbreak.cells.isEmpty)
        let hold = sample(1, state: "drng+maint", running: true)
        XCTAssertEqual(hold.directives.sites[id]?.occupancy, .reserved)
        XCTAssertNil(hold.directives.ruinTiers[id])
        let ord = try XCTUnwrap(hold.directives.world.field.ordinal[id])
        XCTAssertTrue(hold.directives.world.motion.bodies.filter { $0.plot == ord && $0.kind == .zombie && $0.hp > 0 }.allSatisfy(\.evacuating),
                      "stand-down walks the outbreak off the lot instead of deleting it")
        XCTAssertTrue(outbreak.cells.allSatisfy { hold.directives.world.field.infection[$0] == 0 })
        XCTAssertNil(hold.fantasy.golem.threat)

        let drained = sample(2, state: "drained")
        XCTAssertEqual(drained.directives.ruinTiers[id], .abandoned)
        let recovery = sample(3, state: "idle")
        XCTAssertEqual(recovery.directives.sites[id]?.occupancy, .free)
        XCTAssertEqual(recovery.directives.world.plots[id]?.life, .swept)
        // The node drain affects both GPUs. The nearest reachable swept lot,
        // not the first device in telemetry order, owns the physical survey.
        let guardian = try XCTUnwrap(recovery.directives.world.crews.first { $0.role == .golem && $0.phase != .idle })
        let target = try XCTUnwrap(base.plots.first { $0.id == guardian.plot })
        XCTAssertEqual(target.node.name, plot.node.name)
        XCTAssertEqual(recovery.directives.world.plots[target.id]?.life, .swept)
        XCTAssertEqual(recovery.fantasy.golem.recoverySite, target.footprint.cityCenter)
    }

    func testFreshSchedulerLastBusyTrimsIntervalsButDoesNotBackfillUnseenHours() throws {
        let ledger = SiteLifecycleLedger()
        var obs = observation(0)
        obs.snapshot.nodes[0].lastBusyAt = origin.addingTimeInterval(-86_400)
        let scape = CityScape.build(snapshot: obs.snapshot)
        let id = try XCTUnwrap(scape.plots.first { !$0.isCivic }).id
        XCTAssertEqual(apply(ledger, obs, scape: scape)[id]?.verifiedIdle, 0)
        _ = apply(ledger, observation(10), scape: scape)
        obs = observation(20)
        obs.snapshot.nodes[0].lastBusyAt = origin.addingTimeInterval(17)
        let site = try XCTUnwrap(apply(ledger, obs, scape: CityScape.build(snapshot: obs.snapshot))[id])
        XCTAssertEqual(site.verifiedIdle, 3)
        XCTAssertEqual(site.wear.band, .maintained)
    }

    func testLegacyLastJobEndIsDiagnosticOnly() throws {
        let stamp = origin.ISO8601Format()
        let coverage = Dictionary(uniqueKeysWithValues: ["nodes", "jobs", "reservations"].map {
            ($0, ["status": "complete", "observed_at": stamp])
        })
        let cases: [TimeInterval] = [1_600, 1_800, 7_200, 21_600, 86_400, 604_800]
        func gpu(_ index: Int) -> [String: Any] {
            ["name": "n\(index)", "state": "idle", "gpus": [["type": "H200", "total": 1, "used": 0]]]
        }
        var nodes = cases.enumerated().map { i, age in
            var row = gpu(i)
            let end = origin.addingTimeInterval(-age)
            if i.isMultiple(of: 2) { row["last_job_end"] = end.timeIntervalSince1970 }
            else { row["last_job_end"] = end.ISO8601Format() }
            return row
        }
        for (i, invalid) in ([NSNull(), true, "not an end", origin.addingTimeInterval(1).ISO8601Format()] as [Any]).enumerated() {
            var row = gpu(cases.count + i)
            row["last_job_end"] = invalid
            nodes.append(row)
        }
        nodes.append(gpu(nodes.count)) // Legacy row with no accounting field.
        nodes.append(["name": "c1", "state": "idle", "gpus_total": 0, "cpus_total": 32, "cpus_alloc": 0,
                      "last_job_end": origin.addingTimeInterval(-86_400).ISO8601Format(),
                      "last_busy_at": origin.addingTimeInterval(-1_800).ISO8601Format()])
        let document: [String: Any] = [
            "schema": "colby-gpu-status/1", "generated_at": stamp, "coverage": coverage,
            "nodes": nodes, "jobs": [], "reservations": [],
        ]
        let payload = try JSONSerialization.data(withJSONObject: document)
        let snapshot = try StatusFeedMapper.snapshot(from: payload, localPath: "/tmp/status.json")
        let scape = CityScape.build(snapshot: snapshot)
        let sites = apply(SiteLifecycleLedger(), .init(snapshot: snapshot), scape: scape)
        for (i, age) in cases.enumerated() {
            let plot = try XCTUnwrap(scape.plots.first { $0.node.name == "n\(i)" })
            let site = try XCTUnwrap(sites[plot.id])
            XCTAssertEqual(site.occupancy, .free)
            XCTAssertEqual(site.verifiedIdle, age)
            XCTAssertEqual(site.wear.band, .maintained)
            XCTAssertNil(site.economy.boards)
            XCTAssertNil(site.economy.verge)
            XCTAssertNil(site.economy.fade)
            XCTAssertEqual(site.lastConfirmedBusyAt, origin.addingTimeInterval(-age))
        }
        for i in cases.count..<(nodes.count - 1) {
            let plot = try XCTUnwrap(scape.plots.first { $0.node.name == "n\(i)" })
            XCTAssertEqual(sites[plot.id]?.occupancy, .unknown)
            XCTAssertEqual(sites[plot.id]?.wear.band, .maintained)
        }
        let civic = try XCTUnwrap(scape.plots.first(where: \.isCivic))
        XCTAssertEqual(sites[civic.id]?.wear.band, .maintained)
        XCTAssertEqual(sites[civic.id]?.verifiedIdle, 1_800)
    }

    func testAccountingCannotOverrideAReservationOrAnUnavailableCensus() throws {
        var obs = observation(0, devices: [])
        obs.telemetry = .empty
        obs.snapshot.nodes[0].lastJobEnd = origin.addingTimeInterval(-86_400)
        let scape = CityScape.build(snapshot: obs.snapshot)
        let id = try XCTUnwrap(scape.plots.first { !$0.isCivic }).id
        let ledger = SiteLifecycleLedger()
        let stale = apply(ledger, obs, scape: scape, at: origin.addingTimeInterval(61))
        XCTAssertEqual(stale[id]?.wear.band, .maintained)
        XCTAssertEqual(stale[id]?.uncertain, true)
        obs.snapshot.coverage = [
            "nodes": .init(status: .complete, observedAt: origin),
            "jobs": .init(status: .complete, observedAt: origin),
            "reservations": .init(status: .unavailable, observedAt: nil),
        ]
        XCTAssertEqual(apply(ledger, obs, scape: scape)[id]?.occupancy, .unknown)
        obs.snapshot.coverage?["reservations"] = .init(status: .complete, observedAt: origin)
        obs.snapshot.reservationNodes = ["held": ["n1"]]
        let reserved = apply(ledger, obs, scape: scape)
        XCTAssertEqual(reserved[id]?.occupancy, .reserved)
        XCTAssertEqual(reserved[id]?.verifiedIdle, 0)
    }

    func testLateAccountingDoesNotBackfillAnExistingOrInterruptedInterval() throws {
        let ledger = SiteLifecycleLedger()
        let initial = observation(0)
        let scape = CityScape.build(snapshot: initial.snapshot)
        let id = try XCTUnwrap(scape.plots.first { !$0.isCivic }).id
        _ = apply(ledger, initial, scape: scape)
        var late = observation(5)
        late.snapshot.nodes[0].lastJobEnd = origin.addingTimeInterval(-86_400)
        XCTAssertEqual(apply(ledger, late, scape: CityScape.build(snapshot: late.snapshot))[id]?.verifiedIdle, 5)
        ledger.interrupt()
        late = observation(3_600)
        late.snapshot.nodes[0].lastJobEnd = origin.addingTimeInterval(-86_400)
        XCTAssertEqual(apply(ledger, late, scape: CityScape.build(snapshot: late.snapshot))[id]?.verifiedIdle, 5)
    }

    func testFaultTimeSurvivesRestartAndTierChangesButNotMaintenance() throws {
        let suite = "SiteLifecycleTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var ledger = SiteLifecycleLedger(defaults: defaults)
        func sample(_ second: Double, _ state: String) throws -> SiteState.Observation {
            var obs = observation(second)
            obs.snapshot.nodes[0].schedulerState = state
            let scape = CityScape.build(snapshot: obs.snapshot)
            let id = try XCTUnwrap(scape.plots.first { !$0.isCivic }).id
            return try XCTUnwrap(apply(ledger, obs, scape: scape)[id])
        }
        XCTAssertEqual(try sample(0, "idle").verifiedIdle, 0)
        XCTAssertEqual(try sample(10, "idle").verifiedIdle, 10)
        let drained = try sample(20, "drained")
        XCTAssertEqual(drained.health, .abandoned)
        XCTAssertEqual(drained.downFor, 0)
        XCTAssertEqual(drained.verifiedIdle, 0)
        XCTAssertEqual(try sample(30, "down").downFor, 10)
        ledger = SiteLifecycleLedger(defaults: defaults)
        XCTAssertEqual(try sample(40, "down").downFor, 10)
        XCTAssertEqual(try sample(45, "drained").downFor, 15)
        let planned = try sample(50, "idle+maint")
        XCTAssertTrue(planned.fortified)
        XCTAssertNil(planned.health)
        XCTAssertEqual(planned.downFor, 0)
        XCTAssertEqual(try sample(55, "down").downFor, 0)
        XCTAssertEqual(try sample(60, "idle").verifiedIdle, 0)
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
            XCTAssertEqual(site.wear.band, .maintained)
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
        XCTAssertEqual(thirty[gpu.id]?.wear.band, .overgrown)
        XCTAssertEqual(thirty[gpu.id]?.scorchTarget, 122)
        XCTAssertEqual(thirty[cpu.id]?.wear.band, .derelict)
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

    func testFreshVacancyRetainsPavilionsWithoutWorkingLights() throws {
        let initial = observation(0, used: 1, cores: 8)
        let scape = CityScape.build(snapshot: initial.snapshot), paths = CitySceneStaticPaths(scape: scape)
        let world = CityWorldSimulation(), night = CityPalette.sample(t: 0)
        let vacant = try XCTUnwrap(scape.plots.first { !$0.isCivic && $0.mode == .vacant })
        let active = try XCTUnwrap(scape.plots.first { !$0.isCivic && $0.mode == .lit })
        let pavilion = try XCTUnwrap(vacant.buildings.first)
        world.reconcile(scape: scape, date: origin, reduceMotion: true, observation: initial)
        let frame = world.frame(scape: scape, staticPaths: paths, date: origin, band: .street, reduceMotion: true, sample: night)
        var renderer = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: true)
        (renderer.power, renderer.ruinTiers) = (frame.directives.power, frame.directives.ruinTiers)
        XCTAssertEqual(frame.directives.sites[vacant.id]?.verifiedIdle, 0)
        XCTAssertFalse(renderer.power.brownout(vacant.id))
        XCTAssertNil(renderer.vacantLot(for: vacant))
        XCTAssertFalse(renderer.visiblePavilions(for: vacant).isEmpty)
        XCTAssertTrue(renderer.voxelBuildingLights(for: vacant, building: pavilion, sample: night).isEmpty)
        XCTAssertTrue(frame.buildingPlans.keys.contains { $0.plotID == vacant.id })
        XCTAssertFalse(frame.occupiedRooms.contains { $0.building.plotID == vacant.id })
        XCTAssertNil(renderer.vacantLot(for: active))
        XCTAssertFalse(renderer.visiblePavilions(for: active).isEmpty)
        XCTAssertTrue(frame.buildingPlans.keys.contains { $0.plotID == active.id })
        for tier in [RuinTier.quarantined, .collapsed] {
            renderer.ruinTiers = [vacant.id: tier]
            XCTAssertNil(renderer.vacantLot(for: vacant))
            XCTAssertFalse(renderer.visiblePavilions(for: vacant).isEmpty)
        }
        let fresh = CitySiteSuccession.vacant(width: 144, depth: 108, wear: 0, down: false, variant: 1, growth: .init(0, area: 144 * 108)).rasterize()
        XCTAssertTrue(fresh.pixels.contains { $0.alpha > 0 && $0.color == 0x716C60 }, "Foundation fissure survives rasterization")
        XCTAssertTrue(fresh.pixels.contains { $0.alpha > 0 && $0.material == .wood && $0.z > 6 }, "Surveyor stake survives rasterization")
        XCTAssertTrue(fresh.pixels.contains { $0.alpha > 0 && $0.material == .metal }, "Bare utility hookup survives rasterization")
        XCTAssertFalse(fresh.pixels.contains { $0.emission > 0 || $0.z >= 12 }, "A clear pad has no active lights or building-height forms")
    }

    func testHealthyIdleNeverAddsCanopy() {
        let city = CityScape.build(snapshot: observation(0).snapshot)
        for plot in city.plots {
            for age in idleAges + [1_209_600] {
                let site = SiteState.Observation(occupancy: .free, verifiedIdle: age, uncertain: false)
                XCTAssertTrue(CitySiteSuccession.trees(for: plot, green: site.green).isEmpty)
            }
        }
    }

    func testVacantStampFitsItsHeightBudget() {
        for variant in 0..<4 {
            let stamp = CitySiteSuccession.vacant(width: 144, depth: 108, wear: 1, down: false,
                variant: variant, growth: .init(1, area: 144 * 108))
            XCTAssertLessThanOrEqual(CGFloat(stamp.heightRange.upperBound) * CitySiteSuccession.scale,
                CitySiteSuccession.vacantHeight * CityScale.groundTexelsPerWorldUnit)
        }
    }

    func testVacancyNeverSelectsTheWeatheredOutagePad() throws {
        let obs = observation(0), world = CityWorldSimulation()
        let scape = CityScape.build(snapshot: obs.snapshot), paths = CitySceneStaticPaths(scape: scape)
        let plot = try XCTUnwrap(scape.plots.first { !$0.isCivic })
        var renderer = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: true)
        for stage in WearBand.allCases {
            let sample = observation(Double(stage.rawValue * 5)), date = sample.snapshot.generatedAt
            world.siteLedger.inject(plot.id, idle: idleAges[stage.rawValue])
            world.reconcile(scape: scape, date: date, reduceMotion: true, observation: sample)
            let frame = world.frame(scape: scape, staticPaths: paths, date: date, band: .street, reduceMotion: true)
            (renderer.power, renderer.ruinTiers) = (frame.directives.power, frame.directives.ruinTiers)
            XCTAssertEqual(frame.directives.sites[plot.id]?.wear.band, .maintained)
            XCTAssertEqual(frame.directives.sites[plot.id]?.surfaceWear, 0)
            XCTAssertNil(renderer.vacantLot(for: plot))
            XCTAssertFalse(renderer.visiblePavilions(for: plot).isEmpty)
            XCTAssertNil(frame.directives.world.containments[plot.id])
        }
        func vacantPixels(_ stage: WearBand, down: Bool = false) -> [CityVoxelPixel] {
            CitySiteSuccession.vacant(width: 144, depth: 108, wear: stage.sample, down: down, variant: 1,
                growth: .init(down ? 0 : Double(stage.sample), area: 144 * 108)).rasterize(stride: 2).pixels
        }
        let weatheredPad = vacantPixels(.weathered), overgrownPad = vacantPixels(.overgrown)
        XCTAssertTrue(weatheredPad.contains { $0.alpha > 0 && ($0.color == 0xDABA66 || $0.color == 0xC4A0AF) })
        XCTAssertGreaterThan(overgrownPad.count { $0.alpha > 0 && $0.material == .foliage },
                             weatheredPad.count { $0.alpha > 0 && $0.material == .foliage })
        for stage in [WearBand.derelict, .reclaimed] {
            let healthy = vacantPixels(stage)
            XCTAssertTrue(healthy.contains { $0.alpha > 0 && $0.color == 0x716C60 }, "The sunken slab retains fissures")
            XCTAssertFalse(healthy.contains { $0.alpha > 0 && $0.material == .stone }, "Healthy vacancy must not draw collapse rubble")
        }
        XCTAssertTrue(vacantPixels(.derelict, down: true).contains { $0.alpha > 0 && $0.material == .stone && $0.z > 2 })
        XCTAssertTrue(vacantPixels(.reclaimed).contains { $0.alpha > 0 && $0.material == .foliage })
        func ground(_ stage: WearBand, civic: Bool = false) -> CityVoxelBuffer {
            CitySiteSuccession.ground(width: 144, depth: 108, civic: civic, wear: stage.sample, variant: 1,
                                      foundations: [CGRect(x: 29, y: 25, width: 34, height: 41)])
                .rasterize(stride: 2)
        }
        let weathered = ground(.weathered).pixels
        let overgrown = ground(.overgrown).pixels
        XCTAssertGreaterThan(overgrown.count { $0.alpha > 0 && $0.material == .foliage },
                             weathered.count { $0.alpha > 0 })
        XCTAssertTrue(ground(.derelict).pixels.contains { $0.alpha > 0 && $0.material == .stone })
        for civic in [false, true] {
            let meadow = ground(.reclaimed, civic: civic)
            let covered = meadow.pixels.count { $0.alpha > 0 }
            XCTAssertLessThan(covered, meadow.width * meadow.height * 2 / 5, "Ground stamp masks the terrain")
            XCTAssertTrue(meadow.pixels.contains { $0.alpha > 0 && $0.material == .foliage })
            XCTAssertTrue(meadow.pixels.contains { $0.alpha > 0 && $0.material == .stone && $0.z <= 2 })
            XCTAssertFalse(meadow.pixels.contains { $0.emission > 0 })
        }
    }
}

@MainActor
final class CityVoxelRuinsTests: XCTestCase {
    private func plot(_ status: NodeStatus, state: String, label: String,
                      mode: SiteState.Mode = .closed, buildings: [BuildingSpec] = [], used: Int? = nil,
                      jobState: String? = nil) -> CityPlot {
        let gpu = GPUResource(gpuType: "h200", profile: "h200", vramGB: 141, count: 1, used: used)
        let jobs: [ClusterJob] = jobState.map { [.init(id: "1", user: "ops", name: "demo", state: $0,
            elapsedSeconds: 30, limitSeconds: nil, remainingSeconds: nil, nodeList: "test-hall", reason: "")] } ?? []
        let node = ClusterNode(name: "test-hall", gres: [gpu], state: state, status: status, stateLabel: label, jobs: jobs)
        return CityPlot(node: node, gpuIndex: 0, gpuCount: 1, x: 0, y: 0, w: 12, d: 9,
                        mode: mode, buildings: buildings, hasCrane: false)
    }

    func testSchedulerTiersDoNotMistakeUnknownOrReservedLotsForDamage() {
        XCTAssertEqual(RuinTier.tier(for: plot(.drain, state: "drng", label: "Draining")), .abandoned)
        XCTAssertNil(RuinTier.tier(for: plot(.drain, state: "idle+maint", label: "Maintenance")))
        XCTAssertEqual(RuinTier.tier(for: plot(.drain, state: "mix+drain", label: "Drain", used: 1)), .abandoned)
        XCTAssertEqual(RuinTier.tier(for: plot(.drain, state: "mix+drain", label: "Drain", jobState: "RUNNING")), .quarantined)
        XCTAssertEqual(RuinTier.tier(for: plot(.drain, state: "drng", label: "Draining", jobState: "COMPLETING")), .abandoned)
        XCTAssertEqual(RuinTier.tier(for: plot(.drain, state: "idle+drain", label: "Drain", used: 0)), .abandoned)
        XCTAssertEqual(RuinTier.tier(for: plot(.drain, state: "DRAIN", label: "Draining", used: 0)), .abandoned)
        XCTAssertEqual(RuinTier.tier(for: plot(.drain, state: "drained", label: "Drain")), .abandoned)
        XCTAssertEqual(RuinTier.tier(for: plot(.drain, state: "powered_down", label: "Powered down")), .abandoned)
        XCTAssertEqual(RuinTier.tier(for: plot(.drain, state: "down+not_responding+maint", label: "Maintenance")), .collapsed)
        XCTAssertEqual(RuinTier.tier(for: plot(.unknown, state: "IDLE*", label: "Unknown")), .collapsed)
        XCTAssertEqual(RuinTier.tier(for: plot(.unknown, state: "IDLE, NO_RESP", label: "Unknown")), .collapsed)
        XCTAssertEqual(RuinTier.tier(for: plot(.unknown, state: "invalid", label: " Not responding ")), .collapsed)
        XCTAssertNil(RuinTier.tier(for: plot(.unknown, state: "unknown", label: "Unknown")))
        XCTAssertNil(RuinTier.tier(for: plot(.unknown, state: "idle", label: "Usage unknown")))
        for state in ["reserved", "RESV", "IDLE+RESV", "DRAIN+MAINT", "MIX$", "MIX+PLANNED", "IDLE-"] {
            let site = plot(.drain, state: state, label: "Scheduler hold", jobState: "RUNNING")
            XCTAssertTrue(site.node.plannedMaintenance, state)
            XCTAssertNil(RuinTier.tier(for: site), state)
        }
        for state in ["DRAINED+RESV", "RESV+DRAINED"] {
            XCTAssertEqual(RuinTier.tier(for: plot(.drain, state: state, label: "Drained")), .abandoned)
        }
        XCTAssertNil(RuinTier.tier(for: plot(.idle, state: "idle", label: "Idle", mode: .vacant)))
    }

    func testRepeatedWorkloadFailuresOnlyDispatchLocalService() {
        let site = plot(.busy, state: "allocated", label: "Allocated", mode: .lit)
        let date = Date(timeIntervalSinceReferenceDate: 100)
        func failure(_ id: String, _ age: Double, reason: String = "FAILED", plotID: String? = nil) -> StampedWorldEvent {
            let job = ClusterJob(id: id, user: "ops", name: "run", state: "RUNNING", elapsedSeconds: 5,
                                 limitSeconds: nil, remainingSeconds: nil, nodeList: site.node.name, reason: "")
            return StampedWorldEvent(event: .jobFailedOrCancelled(job: job, plotIDs: [plotID ?? site.id], state: reason),
                                     date: date.addingTimeInterval(-age))
        }
        let events = [failure("one", 2), failure("two", 12), failure("three", 27),
                      failure("four", 3, reason: "cancelled by 1102", plotID: "other"),
                      failure("five", 2, reason: "PREEMPTED", plotID: "other"),
                      failure("six", 2, reason: "TIMEOUT 10:00", plotID: "timed-out")]
        let signals = CityMythicSignals(tier: .storm).applying(events: events, date: date)
        XCTAssertEqual(signals.incidents, [site.id, "timed-out"])
        XCTAssertTrue(signals.ruinTiers.isEmpty)
        XCTAssertTrue(signals.faults.isEmpty)
        let sky = CitySkyOmens(signals: signals, showcase: nil)
        XCTAssertFalse(sky.carcosa)
        XCTAssertFalse(sky.doomsday)
        let power = CityBlockPower(world: WorldState(field: .init(w: 1, h: 1)).snapshot(), ruinTiers: signals.ruinTiers, events: events,
                                   date: date, notice: nil, reduceMotion: false, sites: [:])
        XCTAssertNotNil(power.failure(site.id))
        XCTAssertNotNil(power.failure("timed-out"))
        XCTAssertNil(power.failure("other"))
        XCTAssertFalse(power.brownout(site.id))
        XCTAssertTrue(CityMythicSignals().applying(events: events, date: date.addingTimeInterval(120)).incidents.isEmpty)
    }

    func testEachRoofVariantLosesItsUpperMassAndOnlyCoalsEmitAtOverviewStride() {
        // Ten slots exercise all ten roof designs, including the monitor roof,
        // crossed gables, gambrel, mansard, verge orientations and towers.
        let building = BuildingSpec(ox: 2, oy: 2, bw: 4.9, bd: 3.9, h: 5.4, crackSeed: true,
                                    facade: RGB(r: 198, g: 175, b: 147),
                                    tiers: [.init(f0: 0, f1: 0.62, inset: 0), .init(f0: 0.62, f1: 1, inset: 0.16)])
        let site = plot(.drain, state: "drain", label: "Drain", buildings: [building])
        let occupied = CityVoxelBuildings.Activity(state: .allocated, heat: 4, owner: false)
        // A delayed utilization poll may still say hot/owned; damage wins.
        let collapsed = CityVoxelBuildings.Activity(state: .allocated, heat: 4, owner: true, ruin: .collapsed)
        let abandoned = CityVoxelBuildings.Activity(state: .allocated, heat: 4, owner: true, ruin: .abandoned)
        let quarantine = CityVoxelBuildings.Activity(state: .free, heat: 0, owner: false,
                                                    ruin: .quarantined, warning: 2)
        let warningMask = RoomEmissionMask(plan: nil, occupied: [], powered: true, light: .night, material: .init(warning: 2))
        let stride = 2
        for slot in 0..<10 {
            let design = CityVoxelBuildings.Design(plot: site, building: building, slot: slot)
            let collapse = CityVoxelBuildings.collapse(design: design, height: design.height)
            let healthy = CityVoxelBuildings.stack(design: design, building: building, activity: occupied,
                                                   height: design.height, complete: true).rasterize(stride: stride)
            let ruin = CityVoxelBuildings.stack(design: design, building: building, activity: collapsed,
                                                height: design.height, complete: true, era: .citadel).rasterize(stride: stride)
            let blight = CityVoxelBuildings.stack(design: design, building: building, activity: abandoned,
                                                  height: design.height, complete: true).rasterize(stride: stride)
            let warning = CityVoxelBuildings.stack(design: design, building: building, activity: quarantine,
                                                    height: design.height, complete: true).rasterize(stride: stride)
            let upper = Float(collapse.bottom + (collapse.span.z - collapse.bottom) * 3 / 4) / Float(stride)
            func upperPixels(_ buffer: CityVoxelBuffer) -> Int {
                buffer.pixels.count { $0.alpha > 0 && $0.z >= upper }
            }
            let intact = upperPixels(healthy)
            XCTAssertGreaterThan(intact, 500)
            XCTAssertLessThan(upperPixels(ruin), intact / 3, "Variant \(design.variants) kept its upper mass")
            XCTAssertGreaterThan(upperPixels(blight), intact * 3 / 4)
            XCTAssertGreaterThan(upperPixels(warning), intact * 3 / 4)
            XCTAssertTrue(blight.pixels.contains { $0.color == CityVoxelRuins.cavity && $0.material == .matte })
            XCTAssertFalse(blight.pixels.contains { $0.emission > 0 }, "Abandoned hall kept stale lights")
            XCTAssertFalse(warning.pixels.contains { $0.color == CityVoxelRuins.cavity && $0.material == .matte },
                           "Quarantine boarded an intact facade")
            let maxWarning = warning.pixels.map {
                warningMask.emission(Int($0.emissionGroup), maximum: $0.emission)
            }.max() ?? 0
            XCTAssertGreaterThan(maxWarning, 0)
            XCTAssertLessThan(maxWarning, 70)
            XCTAssertTrue(ruin.pixels.contains { $0.material == .wood })
            XCTAssertTrue(ruin.pixels.contains { $0.material == .metal })
            XCTAssertFalse(ruin.pixels.contains { $0.material == .glass || $0.material == .foliage })
            assertOnlyCoalsEmit(ruin)
            assertSupported(ruin, base: Float(collapse.bottom) / Float(stride))
        }
    }

    func testReleasePickupKeepsItsValidatedBerthUntilLeaving() throws {
        let scape = CityDioramaFixture.scape, placement = CityDioramaFixture.paths.placement
        let plot = try XCTUnwrap(scape.plots.first { placement.fleetSpots[$0.node.name] != nil })
        let spot = try XCTUnwrap(placement.fleetSpots[plot.node.name])
        let date = Date(timeIntervalSinceReferenceDate: 100)
        var vehicles = CityVehicleSystem(), truckID: String?
        for countdown in [180, 60, 10] {
            let telemetry = CityTelemetryDirectives(plots: [plot.id: .init(activity: .init(plot, slot: nil), freeingSoonSeconds: countdown)], links: [], queue: [:], nextLeaseExpiry: nil)
            let frame = vehicles.frame(scape: scape, graph: CityDioramaFixture.paths.pathGraph, placement: placement, date: date - Double(countdown), reduceMotion: true,
                                       riverTempo: 1, telemetry: telemetry)
            let truck = try XCTUnwrap(frame.commuteByPlotID[plot.id]?.first)
            if let truckID { XCTAssertEqual(truck.id, truckID) }
            truckID = truck.id
            XCTAssertEqual(truck.kind, .pickup)
            XCTAssertTrue(truck.parked)
            XCTAssertEqual(truck.groundFootprint, spot.footprint)
        }
        let leaving = vehicles.frame(scape: scape, graph: CityDioramaFixture.paths.pathGraph, placement: placement, date: date, reduceMotion: false, riverTempo: 1)
        XCTAssertEqual(leaving.assets[try XCTUnwrap(truckID)]?.phase, .departing)
        let cleared = vehicles.frame(scape: scape, graph: CityDioramaFixture.paths.pathGraph, placement: placement, date: date + 1, reduceMotion: true, riverTempo: 1)
        XCTAssertNil(cleared.commuteByPlotID[plot.id])
    }

    private func assertOnlyCoalsEmit(_ raster: CityVoxelBuffer, file: StaticString = #filePath, line: UInt = #line) {
        let glowing = raster.pixels.filter { $0.alpha > 0 && $0.emission > 0 }
        XCTAssertFalse(glowing.isEmpty, "Coals are missing at overview stride", file: file, line: line)
        XCTAssertTrue(glowing.allSatisfy { $0.color == CityVoxelRuins.ember || $0.color == CityVoxelRuins.emberCore },
                      "Stale operational lights lit the ruin", file: file, line: line)
    }

    /// A visible shard of timber must connect to the rubble on the ground.
    /// Traverse the rendered silhouette, not the constructor's list of parts.
    private func assertSupported(_ raster: CityVoxelBuffer, base: Float,
                                 file: StaticString = #filePath, line: UInt = #line) {
        let w = raster.width, pixels = raster.pixels
        var seen = Set<Int>()
        for index in pixels.indices where pixels[index].alpha > 0 && pixels[index].material == .wood {
            guard seen.insert(index).inserted else { continue }
            var pending = [index], floor = pixels[index].z
            while let i = pending.popLast() {
                floor = min(floor, pixels[i].z)
                for y in max(0, i / w - 1)...min(raster.height - 1, i / w + 1) {
                    for x in max(0, i % w - 1)...min(w - 1, i % w + 1) {
                        let j = y * w + x
                        if pixels[j].alpha > 0 && seen.insert(j).inserted { pending.append(j) }
                    }
                }
            }
            XCTAssertLessThanOrEqual(floor, base + 1, "Disconnected timber at pixel \(index)", file: file, line: line)
        }
    }

}

// W41 §7.1–§7.3 floating-island dynamics on the `IslandMotion` integrator alone (no world, no renderer).
extension SiteLifecycleTests {
    private func island(cores: Int, memory: Int) throws -> (plot: CityPlot, site: LandingSite) {
        let node = ClusterNode(name: "c1", gres: [], state: cores > 0 ? "MIXED" : "IDLE", status: cores > 0 ? .partial : .idle, stateLabel: "CPU",
                               jobs: [], cpu: .init(total: 128, allocated: cores), memoryMB: .init(total: 1_468_006, allocated: memory), kind: .cpu)
        let scape = CityScape.build(snapshot: .init(generatedAt: origin, nodes: [], pending: [], cpuNodes: [node]))
        let plot = try XCTUnwrap(scape.plots.first(where: \.isCivic))
        return (plot, LandingSite(plot: plot))
    }

    func testIdleIslandDocksLevelWithoutWrecking() throws {
        let idle = try island(cores: 0, memory: 0), pose = idle.site.pose(for: idle.plot, ruin: nil)
        XCTAssertEqual(pose.deckZ, idle.site.restingDeckZ)
        XCTAssertFalse(pose.powered)
        var isles = IslandMotion()
        isles.admit(1, pose, footprint: idle.plot.footprint)
        for _ in 0..<240 { _ = isles.step(0, dt: 0.25) }
        XCTAssertEqual(isles.wreck[0], 0)
        XCTAssertEqual(isles.tilt[0], .zero)
        XCTAssertEqual(isles.z[0], Float(idle.site.restingDeckZ))
        let hot = try island(cores: 112, memory: 1_300_000)
        XCTAssertEqual(hot.site.pose(for: hot.plot, ruin: nil).deckZ, hot.site.activeDeckZ, accuracy: 0.05)
        let drained = hot.site.pose(for: hot.plot, ruin: .quarantined)
        XCTAssertFalse(drained.powered)
        XCTAssertGreaterThan(drained.wreck, 0.9)
    }

    func testDrainSinkIsContinuous() throws {
        let hot = try island(cores: 112, memory: 1_300_000)
        var isles = IslandMotion()
        isles.admit(1, hot.site.pose(for: hot.plot, ruin: nil), footprint: hot.plot.footprint)
        isles.hT[0] = 0; isles.wreckT[0] = 1
        var z = isles.z[0], jump: Float = 0, low = z, splashes = 0, tilt: Float = 0
        for _ in 0..<480 {
            let e = isles.step(0, dt: 0.25)
            jump = max(jump, abs(isles.z[0] - z)); z = isles.z[0]; low = min(low, z)
            splashes += e.splash; tilt = max(tilt, simd_length(isles.tilt[0]))
        }
        let rest = Float(hot.site.restingDeckZ)
        // The spring tops out near the spec's −2.2…−2.8 u/s water entry: ≤ 0.75 u per 0.25 s tick, never a teleport.
        XCTAssertLessThanOrEqual(jump, 0.75)
        XCTAssertGreaterThanOrEqual(low, rest - 0.05 - 1e-4, "bedrock is never penetrated")
        XCTAssertEqual(isles.z[0], rest, accuracy: 0.5)
        XCTAssertGreaterThan(isles.wreck[0], 0.9)
        XCTAssertGreaterThan(splashes, 0)
        XCTAssertGreaterThan(tilt, 0.03)
    }

    func testTetherRigSpeedsRelift() throws {
        let idle = try island(cores: 0, memory: 0)
        func relift(rig: Bool) -> Float {
            var isles = IslandMotion()
            isles.admit(1, idle.site.pose(powered: false), footprint: idle.plot.footprint)
            isles.hT[0] = 1; isles.wreckT[0] = 0
            let goal = isles.z[0] + 0.9 * (isles.zf[0] - isles.z[0])
            for tick in 1...1200 {
                if rig { isles.pull[0] = 1 }
                _ = isles.step(0, dt: 0.25)
                if isles.z[0] >= goal { return Float(tick) * 0.25 }
            }
            return .infinity
        }
        XCTAssertLessThanOrEqual(relift(rig: true), 25)
        XCTAssertGreaterThanOrEqual(relift(rig: false), 50)
    }

    func testCargoRateIsMinOfCPUAndGPU() throws {
        let hot = try island(cores: 112, memory: 1_300_000)
        func produced(gamma: Float, heat: Float) -> Float {
            var isles = IslandMotion()
            isles.admit(1, hot.site.pose(for: hot.plot, ruin: nil), footprint: hot.plot.footprint)
            (isles.u[0], isles.theta[0], isles.h[0], isles.gamma[0], isles.dest[0]) = (heat, heat, 1, gamma, gamma > 0 ? 2 : 0)
            for _ in 0..<2400 { _ = isles.step(0, dt: 0.25) }
            return isles.stock[0]
        }
        XCTAssertEqual(produced(gamma: 1, heat: 1), 24, accuracy: 0.01)
        XCTAssertEqual(produced(gamma: 0, heat: 1), 0)
        XCTAssertEqual(produced(gamma: 1, heat: 0), 0)
        XCTAssertEqual(produced(gamma: 0.5, heat: 1), 12, accuracy: 0.01)
    }
}
