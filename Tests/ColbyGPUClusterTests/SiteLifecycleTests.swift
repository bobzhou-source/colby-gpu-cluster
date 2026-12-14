import XCTest
@testable import ColbyGPUCluster

@MainActor
final class SiteLifecycleTests: XCTestCase {
    private let origin = Date(timeIntervalSinceReferenceDate: 711_000_000)
    private let durations = SiteLifecycle.Durations(weathered: 5, overgrown: 10, derelict: 15, reclaimed: 20)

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
                       cluster: String = "east", at date: Date? = nil) -> [String: SiteLifecycle] {
        ledger.reconcile(scape: scape, observation: obs, clusterID: cluster, date: date ?? obs.snapshot.generatedAt)
    }

    func testEquivalentPollsAdvanceBothSiteTypesAndBusySlotsRecoverIndependently() throws {
        let world = CityWorldSimulation(durations: durations)
        let idle = CityScape.build(snapshot: observation(0).snapshot)
        for (index, expected) in AbandonmentStage.allCases.enumerated() {
            let obs = observation(Double(index * 5))
            world.reconcile(scape: idle, date: obs.snapshot.generatedAt, reduceMotion: true, observation: obs)
            for plot in idle.plots {
                let site = try XCTUnwrap(world.sites[plot.id])
                XCTAssertEqual(site.abandonment, expected, plot.id)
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
            XCTAssertEqual(world.sites[id]?.abandonment, .maintained)
            XCTAssertEqual(world.sites[id]?.lastConfirmedBusyAt, active.snapshot.generatedAt)
        }
        XCTAssertEqual(world.sites[sibling.id]?.abandonment, .reclaimed)
    }

    func testPersistenceExcludesClosedSleepSourceSwitchAndRepeatedTimestamp() throws {
        let suite = "SiteLifecycleTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let scape = CityScape.build(snapshot: observation(0).snapshot)
        let id = try XCTUnwrap(scape.plots.first { !$0.isCivic && $0.gpuIndex == 2 }).id
        var ledger = SiteLifecycleLedger(defaults: defaults, durations: durations)
        _ = apply(ledger, observation(0), scape: scape)
        XCTAssertEqual(apply(ledger, observation(10), scape: scape)[id]?.abandonment, .overgrown)
        ledger = SiteLifecycleLedger(defaults: defaults, durations: durations)
        XCTAssertEqual(apply(ledger, observation(14), scape: scape)[id]?.verifiedIdle, 10)
        XCTAssertEqual(apply(ledger, observation(14), scape: scape)[id]?.verifiedIdle, 10)
        ledger.interrupt()
        _ = apply(ledger, observation(14), scape: scape)
        XCTAssertEqual(apply(ledger, observation(19), scape: scape)[id]?.verifiedIdle, 10)
        XCTAssertEqual(apply(ledger, observation(21_619), scape: scape)[id]?.verifiedIdle, 10)
        XCTAssertEqual(apply(ledger, observation(21_624), scape: scape)[id]?.abandonment, .derelict)
        XCTAssertEqual(apply(ledger, observation(21_625), scape: scape, cluster: "west")[id]?.verifiedIdle, 0)
        XCTAssertEqual(apply(ledger, observation(21_628), scape: scape)[id]?.verifiedIdle, 15)
        XCTAssertEqual(apply(ledger, observation(21_633), scape: scape)[id]?.abandonment, .reclaimed)
    }

    func testOnlyReportedPhysicalDeviceAgesAndMissingRowsBreakContinuity() throws {
        let scape = CityScape.build(snapshot: observation(0).snapshot)
        let first = try XCTUnwrap(scape.plots.first { !$0.isCivic && $0.gpuIndex == 1 }).id
        let second = try XCTUnwrap(scape.plots.first { !$0.isCivic && $0.gpuIndex == 2 }).id
        let ledger = SiteLifecycleLedger(durations: durations)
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
        func idle(at second: Double, jobTime: Double? = nil, partial: Bool = false, duplicate: Bool = false) throws -> SiteLifecycle {
            let now = epoch + second
            var snapshot = CityRenderHarness.decaySnapshot(date: now, used: 1)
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
            let results = ledger.reconcile(scape: scape, observation: .init(snapshot: snapshot, telemetry: snapshot.telemetry ?? .empty),
                                           clusterID: "coverage", date: now)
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
        let ledger = SiteLifecycleLedger(durations: durations)
        obs.snapshot.leases = [.init(id: "retained", profile: "h200", state: "acquiring", jobID: nil,
                                     jobState: nil, node: "n1", expiresAt: nil)]
        obs.snapshot.reservationNodes = ["class": ["c1"]]
        _ = apply(ledger, obs, scape: scape)
        obs.snapshot.generatedAt = origin.addingTimeInterval(20)
        let sites = apply(ledger, obs, scape: scape)
        let core = try XCTUnwrap(scape.plots.first(where: \.isCivic))
        XCTAssertEqual(sites[core.id]?.occupancy, .reserved)
        let gpu = scape.plots.filter { !$0.isCivic }.compactMap { sites[$0.id] }
        XCTAssertEqual(gpu.filter { $0.occupancy == .reserved }.map(\.abandonment), [.maintained])
        XCTAssertEqual(gpu.filter { $0.occupancy == .free }.map(\.abandonment), [.reclaimed])
        let missing = observation(25, used: nil, cores: nil)
        let hidden = apply(ledger, missing, scape: CityScape.build(snapshot: missing.snapshot))
        XCTAssertTrue(hidden.values.allSatisfy(\.uncertain))
    }

    func testFreshSchedulerLastBusyTrimsIntervalsButDoesNotBackfillUnseenHours() throws {
        let ledger = SiteLifecycleLedger(durations: durations)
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
        XCTAssertEqual(site.abandonment, .maintained)
    }

    func testReclaimedMeadowHasNoCasterOrLightAndCivicFootingsStayMossy() throws {
        let obs = observation(0)
        let scape = CityScape.build(snapshot: obs.snapshot)
        let plot = try XCTUnwrap(scape.plots.first { !$0.isCivic })
        var renderer = CityRenderer(scape: scape, staticPaths: CitySceneStaticPaths(scape: scape), reduceMotion: true)
        XCTAssertFalse(renderer.visiblePavilions(for: plot).isEmpty)
        let ledger = SiteLifecycleLedger(durations: durations)
        _ = apply(ledger, obs, scape: scape)
        let sites = apply(ledger, observation(20), scape: scape)
        renderer.power = CityBlockPower(plots: scape.plots, ruinTiers: [:], events: [], date: origin,
                                        notice: nil, reduceMotion: true, sites: sites)
        XCTAssertTrue(renderer.visiblePavilions(for: plot).isEmpty)
        XCTAssertNil(renderer.eraHost(for: plot))
        XCTAssertNil(renderer.completedChimneyHost(for: plot))
        XCTAssertTrue(renderer.power.brownout(plot.id))
        XCTAssertFalse(renderer.power.lampFallen(CGPoint(x: plot.x, y: plot.y)))
        func pixels(_ stage: AbandonmentStage, civic: Bool = false) -> [CityVoxelPixel] {
            CitySiteSuccession.ground(width: 144, depth: 108, civic: civic, stage: stage, variant: 1)
                .rasterize(stride: 2).pixels.filter { $0.alpha != 0 }
        }
        let weathered = pixels(.weathered)
        let overgrown = pixels(.overgrown)
        XCTAssertGreaterThan(overgrown.filter { $0.material == .foliage }.count, weathered.count)
        XCTAssertTrue(pixels(.derelict).contains { $0.material == .stone })
        let meadow = pixels(.reclaimed)
        XCTAssertTrue(meadow.contains { $0.material == .foliage })
        XCTAssertFalse(meadow.contains { $0.material == .stone || $0.emission > 0 })
        let foundation = pixels(.reclaimed, civic: true)
        XCTAssertTrue(foundation.contains { $0.material == .stone })
        XCTAssertTrue(foundation.contains { $0.material == .foliage })
        XCTAssertFalse(foundation.contains { $0.emission > 0 })
    }
}
