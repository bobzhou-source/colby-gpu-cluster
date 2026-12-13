import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityReactivityCreaturesTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 700_000_000)
    private let identity = ClusterIdentity(clusterUsername: "alex", localUsername: "local-test")

    private func gpu(_ name: String, jobs: [ClusterJob] = [], drained: Bool = false) -> ClusterNode {
        ClusterNode(name: name, gres: [.init(gpuType: "H200", profile: "h200", vramGB: 141,
                                              count: 2, used: jobs.isEmpty ? 0 : 2)],
                    state: drained ? "drain" : jobs.isEmpty ? "idle" : "allocated",
                    status: drained ? .drain : jobs.isEmpty ? .idle : .busy,
                    stateLabel: drained ? "Drained" : jobs.isEmpty ? "Idle" : "Allocated", jobs: jobs)
    }

    private func cpu(_ name: String, allocated: Int, total: Int) -> ClusterNode {
        ClusterNode(name: name, gres: [], state: "mixed", status: .partial, stateLabel: "Mixed", jobs: [],
                    cpu: .init(total: total, allocated: allocated), kind: .cpu)
    }

    private func snapshot(_ nodes: [ClusterNode], at date: Date) -> ClusterSnapshot {
        ClusterSnapshot(generatedAt: date, nodes: nodes, pending: [])
    }

    private func tick(_ world: CityWorldSimulation, _ scape: CityScape, _ paths: CitySceneStaticPaths,
                      _ date: Date, reduceMotion: Bool = false, flash: Double = 0) -> CityFrameState {
        world.frame(scape: scape, staticPaths: paths, date: date, band: .city,
                    reduceMotion: reduceMotion, lightningFlashOverride: flash)
    }

    func testKaijuCorridorClearsOccupiedGroundAndWaterAcrossStatesAndLayouts() {
        let fixtures = [CityRenderHarness.colbySnapshot(date: now), CityRenderHarness.civicSnapshot(date: now),
                        snapshot([gpu("n1"), gpu("n16")], at: now)]
        for fixture in fixtures {
            let scape = CityScape.build(snapshot: fixture)
            let paths = CitySceneStaticPaths(scape: scape)
            let bounds = paths.groundWorldBounds
            let blocked: Set<CityOccupancy.Tag> = [
                .plot, .building, .shop, .bridge, .campground, .terrain, .tree, .woodland,
                .road, .avenue, .parkingLot, .parkingDriveway, .prop, .fixture, .activity, .campClearing, .river,
            ]
            let habitat = CityWorldDirector.KaijuHabitat(bounds: bounds, occupancy: paths.occupancy)
            XCTAssertGreaterThan(habitat.corridor.length, 25, "The monster needs a genuine route, not one safe point")
            let home = habitat.corridor.sample(distance: 0)
            let station = max(0, min(1, (home.y - 28) / 112))
            let eastBank = CityScape.riverPoint(station, lateral: CityScape.riverHalfWidth(station) + CityScape.riverLagoonBulge(station))
            XCTAssertLessThan(hypot(home.x - eastBank.x, home.y - eastBank.y), 17, "Lounge end must be by the riverbank")
            for segment in habitat.corridor.segments {
                let start = CityWorldDirector.KaijuPose(x: segment.startX, y: segment.startY, heading: -1, bob: 0)
                let end = CityWorldDirector.KaijuPose(x: segment.endX, y: segment.endY, heading: -1, bob: 0)
                let swept = CityCreatureGeometry.kaijuFootprint(for: start).union(CityCreatureGeometry.kaijuFootprint(for: end))
                XCTAssertTrue(bounds.contains(swept))
                XCTAssertTrue(paths.occupancy.isClear(rect: swept, blockedBy: blocked), "A corridor segment enters an occupied surface")
            }
            for offset in stride(from: 0.0, through: 100.0, by: 1.3) {
                let date = now.addingTimeInterval(offset)
                let poses = [
                    CityWorldDirector.kaijuRoamer(date: date, reduceMotion: false, habitat: habitat, patrolAnchor: nil,
                                         load: 0, charge: 0, patrolReason: nil, salute: nil, flash: 0),
                    CityWorldDirector.kaijuRoamer(date: date, reduceMotion: false, habitat: habitat,
                                         patrolAnchor: habitat.corridor.length * offset / 100, load: 0.8,
                                         charge: 0.8, patrolReason: "Drawn to n16", salute: nil, flash: 0),
                    CityWorldDirector.kaijuRoamer(date: date, reduceMotion: false, habitat: habitat,
                                         patrolAnchor: habitat.corridor.length / 2, load: 1, charge: 1,
                                         patrolReason: nil, salute: .init(start: date.addingTimeInterval(-1), reasonText: "Salute"), flash: 0),
                    CityWorldDirector.kaijuRoamer(date: date, reduceMotion: false, habitat: habitat,
                                         patrolAnchor: habitat.corridor.length / 2, load: 1, charge: 1,
                                         patrolReason: nil, salute: nil, flash: 1),
                ]
                XCTAssertEqual(poses.map(\.state), [.meadowLounge, .heatPatrol, .roarSalute, .stormFlinch])
                for pose in poses {
                    let footprint = CityCreatureGeometry.kaijuFootprint(for: pose)
                    XCTAssertTrue(bounds.contains(footprint))
                    XCTAssertTrue(paths.occupancy.isClear(rect: footprint, blockedBy: blocked))
                }
            }
        }
    }

    func testKaijuReactsToTelemetryOwnCompletionStormAndClick() {
        let fixture = snapshot([gpu("n1"), gpu("n16")], at: now)
        let world = CityWorldSimulation()
        let scape = CityScape.build(snapshot: fixture)
        let paths = CitySceneStaticPaths(scape: scape)
        world.reconcile(scape: scape, date: now, reduceMotion: false, identity: identity,
                        observation: .init(snapshot: fixture))
        let quiet = tick(world, scape, paths, now)
        XCTAssertEqual(quiet.kaijuReasonText, "Lounging by the river")

        let read = GPUDeviceTelemetry(index: 0, name: "H200", utilizationPercent: 96,
                                      memoryUsedMiB: nil, memoryTotalMiB: nil, powerDrawWatts: 360, temperatureCelsius: 76)
        var hot = WorldObservation(snapshot: fixture)
        let hotDate = now.addingTimeInterval(5)
        hot.telemetry = .init(sampledAt: hotDate, nodes: ["n16": .init(name: "n16", devices: [read])])
        world.reconcile(scape: scape, date: hotDate, reduceMotion: false, identity: identity, observation: hot)
        let patrol = tick(world, scape, paths, hotDate.addingTimeInterval(60))
        XCTAssertEqual(patrol.kaiju.state, .heatPatrol)
        XCTAssertEqual(patrol.kaijuReasonText, "Drawn to n16 · 76°C · 96% GPU")
        XCTAssertGreaterThan(patrol.kaiju.dorsalCharge, 0.85)

        let start = now.addingTimeInterval(70)
        let job = ClusterJob(id: "77", user: "alex", name: "train", state: "RUNNING", elapsedSeconds: 3,
                             limitSeconds: 300, remainingSeconds: 297, nodeList: "n1", reason: "",
                             gpuRequests: [.init(type: "H200", count: 2)])
        let running = snapshot([gpu("n1", jobs: [job]), gpu("n16")], at: start)
        let active = scape.updatingActivity(from: running)
        world.reconcile(scape: active, date: start, reduceMotion: false, identity: identity, observation: .init(snapshot: running))
        let saluting = tick(world, active, paths, start.addingTimeInterval(0.7))
        XCTAssertEqual(saluting.kaijuReasonText, "Saluting job 77")
        XCTAssertGreaterThan(saluting.kaiju.roar, 0.6)
        XCTAssertTrue(saluting.directives.panicSources.contains(CGPoint(x: saluting.kaiju.x, y: saluting.kaiju.y)))

        let finish = start.addingTimeInterval(8)
        world.reconcile(scape: scape, date: finish, reduceMotion: false, identity: identity,
                        observation: .init(snapshot: fixture, hubEvents: [.init(type: .jobTerminal, jobID: job.id, state: "COMPLETED")]))
        XCTAssertEqual(tick(world, scape, paths, finish).kaijuReasonText, "Saluting your completed job · 77")
        let flash = tick(world, scape, paths, finish.addingTimeInterval(0.3), flash: 1)
        XCTAssertEqual(flash.kaiju.state, .stormFlinch)
        XCTAssertEqual(flash.kaiju.roar, 0)
        XCTAssertEqual(flash.kaijuReasonText, "Startled by lightning")

        let click = finish.addingTimeInterval(4)
        world.triggerKaijuRoar(at: click)
        let visitor = tick(world, scape, paths, click.addingTimeInterval(0.4))
        XCTAssertEqual(visitor.kaijuReasonText, "Saluting a visitor")
        XCTAssertEqual(visitor.directives.panicElapsed ?? -1, 0.4, accuracy: 0.001)
        XCTAssertEqual(tick(world, scape, paths, click.addingTimeInterval(0.6)).leafBursts, visitor.leafBursts,
                       "One roar must not retrigger the leaf bursts every frame")
        XCTAssertEqual(tick(world, scape, paths, click.addingTimeInterval(3)).kaiju.state, .meadowLounge)

        let stormDate = click.addingTimeInterval(12)
        var surge = fixture
        surge.pending = (0..<6).map { .init(id: String($0), user: "alex", name: "train", reason: "Resources", limitSeconds: 900) }
        world.reconcile(scape: scape, date: stormDate, reduceMotion: false, identity: identity, observation: .init(snapshot: surge))
        XCTAssertEqual(tick(world, scape, paths, stormDate).kaijuReasonText, "Answering the storm")
    }

    func testTitanStirsPastFifteenPercentAndLooksAtBusyCPUIsland() throws {
        XCTAssertEqual(CityWorldSimulation.titanWakeTarget(cpuFraction: 0.15, gpuFraction: 1), 0)
        let slight = CityWorldSimulation.titanWakeTarget(cpuFraction: 0.151, gpuFraction: 0)
        XCTAssertGreaterThan(CityTitanGaze.eyelidOpenness(wake: slight), 0)
        XCTAssertLessThan(CityTitanGaze.eyelidOpenness(wake: slight), 0.5)
        XCTAssertEqual(CityTitanGaze.eyelidOpenness(wake: CityWorldSimulation.titanWakeTarget(cpuFraction: 0.45, gpuFraction: 0)), 1)
        XCTAssertEqual(CityWorldSimulation.titanWakeTarget(cpuFraction: 1, gpuFraction: 0), 1)
        XCTAssertGreaterThan(CityWorldSimulation.titanWakeTarget(cpuFraction: 0.30, gpuFraction: 1),
                             CityWorldSimulation.titanWakeTarget(cpuFraction: 0.30, gpuFraction: 0))

        var fixture = snapshot([gpu("n1")], at: now)
        fixture.cpuNodes = [cpu("c1", allocated: 320, total: 512), cpu("c2", allocated: 11, total: 480)]
        let world = CityWorldSimulation()
        let scape = CityScape.build(snapshot: fixture)
        let paths = CitySceneStaticPaths(scape: scape)
        world.reconcile(scape: scape, date: now, reduceMotion: false, observation: .init(snapshot: fixture))
        let start = tick(world, scape, paths, now)
        let settled = tick(world, scape, paths, now.addingTimeInterval(2))
        XCTAssertEqual(start.titanWake, 0)
        XCTAssertGreaterThan(settled.titanWake, 0.23)
        XCTAssertLessThan(settled.titanWake, 0.5)
        XCTAssertEqual(settled.titanReasonText, "Guarding 331/992 CPU cores")
        let island = try XCTUnwrap(scape.plots.first { $0.node.name == "c1" })
        let target = try XCTUnwrap(settled.titanWatchPoint)
        XCTAssertEqual(target, CGPoint(x: island.x + island.w / 2, y: island.y + island.d / 2))
        let projected = CityTitanGaze.target(hover: nil, busyCPU: target, ufo: settled.ufo, kaiju: settled.kaiju, seconds: 2)
        XCTAssertEqual(projected, IsoProjection.project(target.x, target.y, CivicArchetype.slabHeight))
        let pointer = CGPoint(x: 420, y: 570)
        XCTAssertEqual(CityTitanGaze.target(hover: pointer, busyCPU: target, ufo: settled.ufo,
                                           kaiju: settled.kaiju, seconds: 2), pointer)
    }

    func testCPUPendingAloneWakesTitanAndStaleReadingsNeverHauntBlocks() throws {
        var fixture = snapshot([gpu("n1")], at: now)
        fixture.cpuNodes = [cpu("c1", allocated: 0, total: 512)]
        let world = CityWorldSimulation()
        let scape = CityScape.build(snapshot: fixture)
        let paths = CitySceneStaticPaths(scape: scape)
        let sample = GPUDeviceTelemetry(index: 0, name: "H200", utilizationPercent: 98, memoryUsedMiB: 110,
                                        memoryTotalMiB: 115, powerDrawWatts: 300, temperatureCelsius: 75)
        let stale = GPUTelemetrySnapshot(sampledAt: now.addingTimeInterval(-120),
                                         nodes: ["n1": .init(name: "n1", devices: [sample])])
        world.reconcile(scape: scape, date: now, reduceMotion: false, observation: .init(snapshot: fixture, telemetry: stale))
        let idle = tick(world, scape, paths, now)
        XCTAssertEqual(idle.titanWake, 0)
        XCTAssertTrue(idle.directives.telemetry.plots.values.contains { $0.isStale })
        XCTAssertTrue(idle.directives.ruinTiers.isEmpty)
        XCTAssertNil(idle.fantasy.yellowKing)
        fixture.cpuPending = [.init(id: "12", user: "alex", name: "compute", reason: "Resources", limitSeconds: 300)]
        world.reconcile(scape: scape, date: now.addingTimeInterval(1), reduceMotion: false,
                        observation: .init(snapshot: fixture, telemetry: stale))
        let waiting = tick(world, scape, paths, now.addingTimeInterval(3))
        XCTAssertGreaterThan(waiting.titanWake, 0)
        XCTAssertTrue(waiting.titanReasonText.contains("CPU jobs queued"))
        XCTAssertNil(waiting.fantasy.yellowKing)
    }

    func testUFOInterruptsPatrolForExpiringLeaseAndLightsNearThePad() throws {
        var live = snapshot([gpu("n1"), gpu("n2")], at: now)
        let boundary = now.addingTimeInterval(100)
        live.leases = [.init(id: "first", profile: "h200", state: "held", jobID: nil, jobState: nil,
                             node: "n1", expiresAt: boundary.addingTimeInterval(1800))]
        let world = CityWorldSimulation()
        let scape = CityScape.build(snapshot: live)
        let paths = CitySceneStaticPaths(scape: scape)
        let observation = WorldObservation(snapshot: live)
        world.reconcile(scape: scape, date: now, reduceMotion: false, observation: observation)
        world.reconcile(scape: scape, date: boundary, reduceMotion: false, observation: observation)
        let hover = tick(world, scape, paths, boundary.addingTimeInterval(5))
        let pad = try XCTUnwrap(scape.plots.first { $0.node.name == "n1" })
        XCTAssertEqual(hover.ufo.worldCenter.x, pad.x + pad.w / 2, accuracy: 1e-8)
        XCTAssertEqual(hover.ufo.worldCenter.y, pad.y + pad.d / 2, accuracy: 1e-8)
        XCTAssertEqual(hover.ufoReasonText, "Scanning expiring lease · n1")
        XCTAssertEqual(hover.ufo.tint, .amber)
        XCTAssertGreaterThan(hover.ufo.beam, 0.9)
        XCTAssertEqual(hover.directives.focalPoint, hover.ufo.projectedCenter)
        XCTAssertTrue(hover.directives.panicSources.contains(hover.ufo.worldCenter))
        let point = IsoProjection.project(hover.ufo.x, hover.ufo.y)
        let camera = CityCamera(scale: 1, translation: CGSize(width: 100 - point.x, height: 100 - point.y))
        let plan = CityRenderPlan(scape: scape, staticPaths: paths, camera: camera,
                                  size: CGSize(width: 200, height: 200), band: .city)
        let field = CityVoxelFrame(sample: CityPalette.sample(t: 0), frame: hover,
                                   time: 0, flash: 0, cameraScale: 1, interacting: false)
        let renderer = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: false)
        renderer.gatherLights(into: field, plan: plan, band: .city, chasm: nil, frame: hover, date: boundary.addingTimeInterval(5))
        let light = try XCTUnwrap(field.lights(at: point).first { $0.color == CityWorldDirector.UFOBeamTint.amber.rgb })
        XCTAssertEqual(light.position.x, 0, accuracy: 0.001)
        XCTAssertEqual(light.position.y, 0, accuracy: 0.001)
        XCTAssertGreaterThan(light.position.z, 0, "Projector must light the ground from above")
        XCTAssertGreaterThan(light.intensity, 1)

        let resumed = tick(world, scape, paths, boundary.addingTimeInterval(16))
        XCTAssertNotEqual(resumed.ufo.worldCenter, hover.ufo.worldCenter)
        XCTAssertEqual(resumed.ufoReasonText, "Patrolling the river")
        world.triggerUFOInvestigate(at: boundary.addingTimeInterval(17))
        XCTAssertEqual(tick(world, scape, paths, boundary.addingTimeInterval(20)).ufoReasonText, "Investigating a visitor signal")

        let start = boundary.addingTimeInterval(25)
        let job = ClusterJob(id: "42", user: "alex", name: "train", state: "RUNNING", elapsedSeconds: 1,
                             limitSeconds: 60, remainingSeconds: 59, nodeList: "n2", reason: "",
                             gpuRequests: [.init(type: "H200", count: 1)])
        live.nodes[1] = gpu("n2", jobs: [job])
        let working = scape.updatingActivity(from: live)
        world.reconcile(scape: working, date: start, reduceMotion: false, identity: identity, observation: .init(snapshot: live))
        let own = tick(world, working, paths, start.addingTimeInterval(3))
        XCTAssertEqual(own.ufo.tint, .marigold)
        XCTAssertEqual(own.ufoReasonText, "Scanning your job · n2")
        XCTAssertNotEqual(own.kaiju.state, .roarSalute, "A single GPU job must not trigger a salute")

        let drain = start.addingTimeInterval(4)
        live.nodes[0] = gpu("n1", drained: true)
        let drained = working.updatingActivity(from: live)
        world.reconcile(scape: drained, date: drain, reduceMotion: false, identity: identity, observation: .init(snapshot: live))
        let inspection = tick(world, drained, paths, drain.addingTimeInterval(3))
        XCTAssertEqual(inspection.ufo.tint, .coral)
        XCTAssertEqual(inspection.ufoReasonText, "Scanning drained node · n1")
    }

    func testThirdPartyFireworksScatterBirdsWithoutSolicitingARoar() {
        let job = ClusterJob(id: "42", user: "other", name: "train", state: "RUNNING", elapsedSeconds: 22,
                             limitSeconds: 30, remainingSeconds: 8, nodeList: "n1", reason: "")
        let busy = snapshot([gpu("n1", jobs: [job])], at: now)
        let scape = CityScape.build(snapshot: busy)
        let paths = CitySceneStaticPaths(scape: scape)
        let world = CityWorldSimulation()
        world.reconcile(scape: scape, date: now, reduceMotion: false, identity: identity, observation: .init(snapshot: busy))
        let end = now.addingTimeInterval(8)
        let idle = snapshot([gpu("n1")], at: end)
        let settled = scape.updatingActivity(from: idle)
        world.reconcile(scape: settled, date: end, reduceMotion: false, identity: identity,
                        observation: .init(snapshot: idle, hubEvents: [.init(type: .jobTerminal, jobID: job.id, state: "COMPLETED")]))
        let frame = tick(world, settled, paths, end.addingTimeInterval(1.5))
        XCTAssertFalse(frame.celebrationsByPlot.isEmpty)
        XCTAssertEqual(frame.kaiju.state, .meadowLounge)
        XCTAssertEqual(frame.directives.panicElapsed ?? -1, 1.5, accuracy: 0.001)
        XCTAssertEqual(frame.directives.celebrationPulse, 1)
        XCTAssertEqual(frame.balloon.celebration, frame.directives.celebrationPulse)
        let faded = world.frame(scape: settled, staticPaths: paths, date: end.addingTimeInterval(12),
                                band: .city, reduceMotion: false, sample: CityPalette.sample(t: 0.55))
        XCTAssertEqual(faded.directives.celebrationPulse, 0)
        XCTAssertEqual(faded.balloon.celebration, 0)
    }

    func testBirdsRoostWhenPolicyDisablesFlight() {
        XCTAssertTrue(CityWorldDirector.birds(date: now, reduceMotion: false, active: false).isEmpty)
    }

    func testBalloonWindAndBurnerChangeTheVisibleFlight() {
        let date = now.addingTimeInterval(14)
        let still = CityWorldDirector.balloon(date: date, reduceMotion: false)
        let wind = CityWorldDirector.balloon(date: date, reduceMotion: false, wind: 0.95)
        let climbing = CityWorldDirector.balloon(date: date, reduceMotion: false, wind: 0.95, burnerSince: date.addingTimeInterval(-1.2))
        XCTAssertNotEqual(still.x, wind.x)
        XCTAssertNotEqual(still.sway, wind.sway)
        XCTAssertEqual(wind.celebration, 0, "Wind is not a celebration")
        XCTAssertGreaterThan(climbing.z, wind.z + 3)
        XCTAssertGreaterThan(climbing.burner, 0.5)
        XCTAssertEqual(CityWorldDirector.balloon(date: date, reduceMotion: false, wind: 0.95, burnerSince: date.addingTimeInterval(-4)), wind)
    }
}
