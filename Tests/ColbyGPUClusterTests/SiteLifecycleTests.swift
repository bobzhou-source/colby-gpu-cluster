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

    func testRoadSurfaceTracksVerifiedIdleAndRecovery() throws {
        let director = CityWorldSimulation(durations: durations)
        let scape = CityScape.build(snapshot: observation(0).snapshot)
        let paths = CitySceneStaticPaths(scape: scape)
        func condition(at seconds: Double, used: Int = 0) -> CityRoadCondition? {
            let obs = observation(seconds, used: used)
            let current = scape.updatingActivity(from: obs.snapshot)
            director.reconcile(scape: current, date: obs.snapshot.generatedAt, reduceMotion: true, observation: obs)
            return director.roadCondition(scape: current, staticPaths: paths)
        }
        XCTAssertNil(condition(at: 0))
        let weathered = try XCTUnwrap(condition(at: 5))
        XCTAssertTrue(weathered.paint.contains { $0.stage == .weathered && !$0.paint.cracks.isEmpty })
        XCTAssertEqual(condition(at: 6)?.id, weathered.id, "A repeat at the same wear grade keeps the retained plate")
        let overgrown = try XCTUnwrap(condition(at: 10))
        XCTAssertTrue(overgrown.paint.contains { $0.stage == .overgrown && !$0.paint.weeds.isEmpty && !$0.paint.curb.isEmpty })
        XCTAssertTrue(overgrown.lamps.values.contains(.overgrown))
        XCTAssertTrue(overgrown.closures.isEmpty)
        let derelict = try XCTUnwrap(condition(at: 15))
        XCTAssertTrue(derelict.paint.contains { $0.stage == .derelict && !$0.paint.tracks.isEmpty && $0.paint.zebra.isEmpty })
        XCTAssertTrue(derelict.lamps.values.contains(.derelict))
        XCTAssertTrue(derelict.closures.isEmpty)
        let reclaimed = try XCTUnwrap(condition(at: 20))
        let closed = try XCTUnwrap(reclaimed.closures.footprints.first)
        XCTAssertFalse(reclaimed.asphalt.contains(IsoProjection.project(closed.midX, closed.midY)))
        XCTAssertTrue(reclaimed.puddles.allSatisfy { !reclaimed.closures.blocks($0.center, $0.center) })
        let reopened = try XCTUnwrap(condition(at: 25, used: 1))
        let spur = CGPoint(x: closed.midX, y: closed.midY)
        XCTAssertFalse(reopened.closures.blocks(spur, spur))
        XCTAssertTrue(reopened.asphalt.contains(IsoProjection.project(spur.x, spur.y)))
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

    func testVerifiedCrashesAgeWithoutBecomingFreeOnBothSiteTypes() throws {
        let ledger = SiteLifecycleLedger(durations: durations)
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
            XCTAssertEqual(site.abandonment, .maintained)
        }
        _ = apply(ledger, crashed(at: 5, missingCPU: true), scape: scape)
        let ten = apply(ledger, crashed(at: 10), scape: scape)
        XCTAssertEqual(ten[gpu.id]?.abandonment, .overgrown)
        XCTAssertEqual(ten[cpu.id]?.abandonment, .maintained)
        let twenty = apply(ledger, crashed(at: 20), scape: scape)
        XCTAssertEqual(twenty[gpu.id]?.abandonment, .reclaimed)
        XCTAssertEqual(twenty[cpu.id]?.abandonment, .overgrown)
        let thirty = apply(ledger, crashed(at: 30), scape: scape)
        for id in [gpu.id, cpu.id] {
            XCTAssertEqual(thirty[id]?.abandonment, .reclaimed)
            XCTAssertEqual(thirty[id]?.health, .collapsed)
            XCTAssertEqual(thirty[id]?.verifiedIdle, 0)
            XCTAssertEqual(thirty[id]?.occupancy, .unavailable)
        }
        let recovery = observation(35, used: 2, cores: 8)
        let recovered = apply(ledger, recovery, scape: CityScape.build(snapshot: recovery.snapshot))
        for id in [gpu.id, cpu.id] {
            XCTAssertEqual(recovered[id]?.abandonment, .maintained)
            XCTAssertNil(recovered[id]?.health)
            XCTAssertEqual(recovered[id]?.occupancy, .allocated)
        }
    }

    func testReclaimedMeadowHasNoCasterOrLightAndCivicFootingsStayMossy() throws {
        let obs = observation(0)
        let scape = CityScape.build(snapshot: obs.snapshot)
        let plot = try XCTUnwrap(scape.plots.first { !$0.isCivic })
        var renderer = CityRenderer(scape: scape, staticPaths: CitySceneStaticPaths(scape: scape), reduceMotion: true)
        XCTAssertFalse(renderer.visiblePavilions(for: plot).isEmpty)
        let ledger = SiteLifecycleLedger(durations: durations)
        _ = apply(ledger, obs, scape: scape)
        let derelict = apply(ledger, observation(15), scape: scape)
        renderer.power = CityBlockPower(plots: scape.plots, ruinTiers: [:], events: [], date: origin,
                                        notice: nil, reduceMotion: true, sites: derelict)
        XCTAssertFalse(renderer.visiblePavilions(for: plot).isEmpty, "Derelict walls are still standing")
        XCTAssertNil(renderer.completedChimneyHost(for: plot), "A half-shell cannot emit chimney exhaust")
        let sites = apply(ledger, observation(20), scape: scape)
        renderer.power = CityBlockPower(plots: scape.plots, ruinTiers: [:], events: [], date: origin,
                                        notice: nil, reduceMotion: true, sites: sites)
        XCTAssertTrue(renderer.visiblePavilions(for: plot).isEmpty)
        XCTAssertNil(renderer.eraHost(for: plot))
        XCTAssertNil(renderer.completedChimneyHost(for: plot))
        XCTAssertTrue(renderer.power.brownout(plot.id))
        XCTAssertFalse(renderer.power.lampFallen(CGPoint(x: plot.x, y: plot.y)))
        func ground(_ stage: AbandonmentStage, civic: Bool = false) -> CityVoxelBuffer {
            CitySiteSuccession.ground(width: 144, depth: 108, civic: civic, stage: stage, variant: 1,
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
