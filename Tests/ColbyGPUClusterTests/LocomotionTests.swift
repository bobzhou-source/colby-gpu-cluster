import XCTest
import simd
@testable import ColbyGPUCluster

@MainActor final class LocomotionTests: XCTestCase {
    private func walker(_ id: Int, _ x: Float, _ y: Float) -> Locomotion.Body {
        .init(id: UInt32(id), kind: .civilian, plot: 0, p: .init(x, y, 0), hp: 1)
    }

    func testSecondDispatchPreservesBoardedWorkersAndTheirInjuries() throws {
        var field = WorldField(w: 24, h: 24), motion = Locomotion()
        let lane = CityPathGraph.Edge(.init(x: 20, y: 20), .init(x: 28, y: 20), reversing: false)
        var crews = [Crew(slot: 0, role: .utility, phase: .working, lane: lane)]
        motion.staff(crews)
        let original = try XCTUnwrap(motion.table.seats[0])
        motion.orders(&field, crews: &crews, zones: [:], step: 1, seed: 1)
        XCTAssertEqual(motion.bodies.map(\.id), original.prefix(2).map(\.id))
        let worker = try XCTUnwrap(motion.bodies.first?.id)
        motion.bodies[0].vitality = 0.65
        crews[0].phase = .returning
        motion.orders(&field, crews: &crews, zones: [:], step: 2, seed: 1)
        XCTAssertTrue(motion.bodies.isEmpty)
        XCTAssertEqual(Set(try XCTUnwrap(motion.table.seats[0]).map(\.id)), Set(original.map(\.id)))
        crews[0].phase = .working
        crews[0].deployedMask = 0
        motion.orders(&field, crews: &crews, zones: [:], step: 3, seed: 1)
        XCTAssertEqual(try XCTUnwrap(motion.bodies.first { $0.id == worker }).vitality, 0.65)
        XCTAssertEqual(motion.bodies.count + (motion.table.seats[0]?.count ?? 0), original.count)
    }

    func testNoTeleportAcrossLaborCampWinterOutbreakAndRecovery() throws {
        let start = Date(timeIntervalSince1970: 1_788_998_400)
        let scape = CityScape.build(snapshot: CityRenderHarness.fixture(.colby, date: start))
        let paths = CitySceneStaticPaths(scape: scape), sim = CityWorldSimulation()
        let system = sim.agentSystem(scape: scape, staticPaths: paths), labor = LaborLedger()
        labor.configure(ram: 131_072); system.labor = labor
        let worker = try XCTUnwrap(labor.ids.first), site = try XCTUnwrap(scape.plots.last { !$0.isCivic })
        let index = try XCTUnwrap(system.navGraph.doorway(forPlot: site.id)), door = system.navGraph.nodes[index]
        let shift = CityActivityCitizen(id: worker, role: .worker,
            pose: .init(kind: .telemetry, foot: .init(x: door.x, y: door.y, z: door.z), state: .work,
                        plotID: site.id, reason: "Reading instruments"), managedByLedger: true)
        var drivers = CityAgentDrivers(), prior = [String: SIMD3<Float>](), distance: Float = 0
        let bands: [ZoomBand] = [.province, .province, .street, .city, .street]
        for tick in 0..<112 {
            let phase = tick / 16, now = start + WorldClock.dt * Double(tick)
            let winter = phase == 4, outbreak = phase == 5, busy = phase == 1 || phase == 6
            if tick == 16 || tick == 96 { labor.bind(worker, user: "researcher") }
            if tick == 32 { labor.release(worker, from: site.id, severity: 1) }
            if phase >= 3 { drivers.roster.reconcile(scape.plots, sites: [:], camps: paths.campgrounds.map(\.center), date: now, labor: labor) }
            if tick == 48 { XCTAssertTrue(drivers.roster.memberIDs.contains(worker)) }
            drivers.activePlotIDs = busy ? [site.id] : []; drivers.busyPlotIDs = drivers.activePlotIDs
            drivers.leisureIDs = busy || (3...5).contains(phase) ? Array(labor.ids.dropFirst()) : labor.ids
            drivers.pedestrianHurryFactor = winter ? 1.6 : 1; drivers.workerPace[site.id] = 1.4
            let hazards = outbreak ? WorldSpace.Hazards([.init(kind: .outbreak, center: site.footprint.cityCenter, radius: 10)]) : .init()
            system.lod = .init(band: bands[tick % bands.count])
            system.advance(to: now, drivers: drivers, stimuli: hazards, evacuating: outbreak,
                           policy: .init(night: winter ? 1 : 0, weatherTier: winter ? .storm : .calm, storm: winter, wind: 0.2),
                           activityCitizens: busy ? [shift] : [])
            for alpha in [0.0, 0.5, 1.0] {
                let frames = system.figures(alpha: alpha)
                XCTAssertTrue(frames.contains { $0.id == worker }, "Lost the same worker at tick \(tick)")
                for a in frames {
                    let p = SIMD3(Float(a.x), Float(a.y), Float(a.z))
                    if let last = prior[a.id] {
                        let delta = simd_distance(last, p), vmax: Float = a.archetype == .corgi ? 4.2 : 3.6
                        let budget = alpha == 0 ? 0 : vmax * Float(WorldClock.dt) / 2
                        XCTAssertLessThanOrEqual(delta, budget + 0.001, "\(a.id) at \(tick)+\(alpha): \(last) → \(p)")
                        if a.id == worker { distance += delta } }
                    prior[a.id] = p } }
            XCTAssertEqual(system.visiblePassengers, 0) }
        XCTAssertGreaterThan(distance, 3, "Reassignment must lead to real travel")
    }

    func testNewWallsWaitUntilTheStreetBodyAndItsSweptPathAreClear() throws {
        let census = LaborLedger()
        census.configure(ram: 0, unmetered: 1)
        var b = try XCTUnwrap(census.people.values.first?.body)
        var motion = Locomotion()
        let wall = CGRect(x: 8, y: 8, width: 1, height: 3).cityBox(0, 3)
        b.prev = .init(7.5, 9, 0); b.p = .init(9.5, 9, 0)
        motion.citizens = [b]
        XCTAssertFalse(motion.canBuild([wall]), "An interpolating pedestrian still crosses the proposed wall")
        b.prev = b.p; b.p.x = 9.15
        motion.citizens = [b]
        XCTAssertFalse(motion.canBuild([wall]), "A person's shoulder still occupies the worksite")
        b.p.x = 10; b.prev.x = 9.5
        motion.citizens = [b]
        XCTAssertTrue(motion.canBuild([wall]))
    }

    func testStreetTransferRequiresContactOrAnEffectiveImpulse() throws {
        let labor = LaborLedger()
        labor.configure(ram: 20_000)
        let originals = labor.ids.compactMap { labor.people[$0]?.body }
        XCTAssertEqual(originals.count, 3)
        let contact = try XCTUnwrap(originals.first)
        let hit = try XCTUnwrap(originals.dropFirst().first)
        let untouched = try XCTUnwrap(originals.last)
        var field = WorldField(w: 24, h: 24), motion = Locomotion()
        var walking = contact, struck = hit, safe = untouched
        walking.prev = .init(7.5, 8, 0); walking.p = .init(9.5, 8, 0)
        walking.lastStep = 1; walking.stride = 4; walking.vitality = 0.65
        struck.p = .init(16, 8, 0); struck.prev = struck.p
        safe.p = .init(24, 8, 0); safe.prev = safe.p
        motion.citizens = [walking, struck, safe]
        motion.spawn(.zombie, 0, .init(8.5, 8, 0))
        motion.impulses = [
            .init(o: safe.p, dir: nil, radius: 1, force: 0, damage: 0),
            .init(o: struck.p, dir: .init(1, 0), radius: 1, force: 1, damage: 0, body: struck.id)
        ]

        motion.step(&field, step: 2)
        XCTAssertEqual(motion.citizens.map(\.id), [safe.id])
        let runner = try XCTUnwrap(motion.bodies.first { $0.id == contact.id })
        XCTAssertEqual(runner.kind, .runner)
        XCTAssertEqual(runner.owner, contact.owner)
        XCTAssertEqual(runner.prev, .init(8, 8, 0))
        XCTAssertEqual(runner.vitality, walking.vitality)
        XCTAssertEqual(runner.lifeAge, contact.lifeAge + WorldClock.dt)
        let blownBack = try XCTUnwrap(motion.bodies.first { $0.id == struck.id })
        XCTAssertGreaterThan(blownBack.p.x, struck.p.x)

        motion.step(&field, step: 3)
        XCTAssertEqual(motion.takeStreetTransfers(), [contact.id, struck.id])
        XCTAssertTrue(motion.takeStreetTransfers().isEmpty)
        XCTAssertEqual(motion.bodies.count { $0.id == contact.id }, 1)
    }

    func testKaijuCrushesCar() throws {
        var world = WorldState(field: .init(w: 24, h: 24)), traffic = CityVehicleSystem()
        let pose = CityWorldDirector.KaijuPose(x: 22, y: 22, heading: -1, bob: 0, stride: 0)
        let p = KaijuRig(pose, still: false).footContact(near: true), cell = try XCTUnwrap(world.field.index(p))
        world.field.flags[cell] |= WorldField.road
        traffic.park("parked", at: p)
        world.latch(pose: pose, plots: [], showcase: nil, crater: nil)
        let crashes = traffic.takeCrushed(world.motion.planted, field: world.field)
        XCTAssertEqual(crashes.map(\.id), ["parked"])
        XCTAssertTrue(traffic.takeCrushed(world.motion.planted, field: world.field).isEmpty)
        world.stepField(inputs: .init(crashes: crashes))
        let wreck = try XCTUnwrap(world.wrecks[cell])
        XCTAssertTrue(wreck.crushed)
        XCTAssertLessThan(CityRenderer.wreckPose(wreck, in: world.snapshot()).point.cityDistance(p), 0.5)
        XCTAssertGreaterThanOrEqual(world.field.rubble[cell], 96)
        for i in world.field.rubble.indices where world.field.rubble[i] != 0 {
            XCTAssertLessThan(world.field.center(i).cityDistance(p), 4.5)
        }
    }

    func testCrowdScatter() {
        let field = WorldField(w: 16, h: 16), foot = SIMD3<Float>(15, 15, 0)
        var motion = Locomotion()
        motion.planted = [.init(city: foot)]
        for i in 0..<60 { motion.citizens.append(walker(i, 15 + (Float(i % 10) - 4.5) * 0.9, 15 + (Float(i / 10) - 2.5) * 0.9)) }
        let starts = motion.citizens.map(\.p)
        for _ in 0..<4 {
            motion.indexBodies([])
            for i in motion.citizens.indices {
                var b = motion.citizens[i]; b.prev = b.p
                motion.displace(&b, field, dt: 0.25)
                XCTAssertLessThanOrEqual(simd_distance(b.p, b.prev), 4.7 * 0.25 + 0.02)
                XCTAssertTrue(motion.standable(b.p, field))
                XCTAssertEqual(b.surface, .ground)
                motion.citizens[i] = b
            }
        }
        for (p, b) in zip(starts, motion.citizens) {
            XCTAssertGreaterThan(simd_dot(b.p - p, p - foot), 0)
            XCTAssertGreaterThanOrEqual(simd_distance(b.p, foot), 2.78)
        }
    }

    func testKaijuBarricadeBerm() {
        var world = WorldState(field: .init(w: 16, h: 16))
        let i = 8 * 16 + 8, cells = [i - 1, i, i + 1]
        world.field.claim(cells, towers: [], ordinal: 0, adding: true)
        for cell in cells { world.field.setWall(cell, 90) }
        world.motion.planted = [world.field.center(i)]
        world.formBerms()
        XCTAssertEqual(world.field.sealed[i], 255)
        XCTAssertNotEqual(world.field.flags[i] & WorldField.barrier, 0)
        XCTAssertEqual(world.field.rubble[i], 255)
        world.motion.rebuildBarriers(world.field, changed: world.field.changedWalls)
        world.motion.planted = []
        world.motion.spawn(.zombie, 0, .init(17, 14, 0))
        for step in 1...120 {
            world.motion.bodies[0].desired = .init(0, 4)
            world.motion.step(&world.field, step: step)
            XCTAssertLessThan(world.motion.bodies[0].p.y, 17)
        }
    }

    func testGolemNeverCrushes() {
        var motion = Locomotion()
        let field = WorldField(w: 32, h: 32)
        XCTAssertFalse(Locomotion.Kind.golem.trait.crushes(Locomotion.Kind.car.trait))
        for i in 0..<40 {
            var b = walker(i, 20 + Float(i % 8) - 3.5, 20 + Float(i / 8) - 2)
            let p = CGPoint(x: 20, y: 20)
            motion.occupancy.insert(p, .init(id: 90, kind: .golem, radius: 1.6))
            for _ in 0..<2 { b.prev = b.p; motion.displace(&b, field, dt: 0.25) }
            XCTAssertGreaterThanOrEqual(CGPoint(city: b.p).cityDistance(p), 1.78)
            motion.occupancy.reset()
        }
    }

    func testHeadOnPass() {
        var motion = Locomotion(), a = walker(1, 12, 10.27), b = walker(2, 16, 9.73)
        let field = WorldField(w: 16, h: 16)
        for _ in 0..<10 {
            motion.citizens = [a, b]; motion.indexBodies([])
            a.prev = a.p; b.prev = b.p; a.p.x += 0.5; b.p.x -= 0.5
            motion.displace(&a, field, dt: 0.25); motion.displace(&b, field, dt: 0.25)
            XCTAssertGreaterThanOrEqual(simd_distance(a.p, b.p), 0.46)
            XCTAssertLessThanOrEqual(max(abs(a.p.y - 10), abs(b.p.y - 10)), 0.32)
        }
        XCTAssertGreaterThan(a.p.x, b.p.x)
    }

    func testFlowParityWithAStar() throws {
        let city = CityScape.build(snapshot: CityRenderHarness.fixture(.colby))
        let graph = CitySceneStaticPaths(scape: city).pathGraph
        let goal = try XCTUnwrap(graph.nodes.first { $0.kind == .doorway && !graph.neighbors[$0.id].isEmpty }).id
        var cache = FlowCache()
        let flow = try XCTUnwrap(cache.field(.door(goal), graph: graph, sources: { [goal] }, allowing: { _, _ in true }))
        var visited = Set([goal]), open = [goal]
        while let i = open.popLast(), visited.count < 100 {
            for j in graph.neighbors[i] where visited.insert(j).inserted { open.append(j) }
        }
        XCTAssertGreaterThan(visited.count, 1)
        for i in visited {
            let path = try XCTUnwrap(graph.path(from: i, to: goal))
            let length = zip(path, path.dropFirst()).reduce(CGFloat.zero) { $0 + graph.nodes[$1.0].point.cityDistance(graph.nodes[$1.1].point) }
            XCTAssertEqual(flow.destination(i), goal)
            XCTAssertEqual(flow.dist[i], Float(length), accuracy: 0.001)
        }
    }

    func testCensusProfiles() {
        typealias District = Census.District
        func group(_ n: Int, _ gpu: Int, _ memory: Double, _ busy: Double) -> [District] {
            Array(repeating: District(gpus: gpu, memory: memory, busy: busy), count: n)
        }
        let cpu = group(19, 0, 0.25, 0.15) + group(2, 0, 0, 0.15)
        let quiet = group(2, 2, 0.36, 1) + group(1, 2, 0.08, 0.05) + group(2, 2, 0.12, 0.19) + group(1, 3, 0.08, 0.05) + group(1, 3, 0.1, 0.2) + cpu
        let idle = group(1, 2, 0.08, 0.05) + group(4, 2, 0.05, 0.05) + group(2, 3, 0.05, 0.05) + group(19, 0, 0.25, 0.05) + group(2, 0, 0, 0.05)
        let busy = group(5, 2, 0.84, 1) + group(2, 3, 0.84, 1) + group(21, 0, 0.25, 0.25)
        let demo = group(8, 4, 0.9, 1) + group(8, 7, 0.9, 1)
        func check(_ districts: [District], _ pending: Int, _ running: Int, _ failed: Int, _ hour: Double, _ expected: [Int]) {
            let c = Census(districts, pending: pending, running: running, failed: failed, day: hour == 23 ? 0.35 : 1, hour: hour)
            XCTAssertEqual([c.residents, c.workers, c.curb, c.leisure, c.street], expected)
        }
        check(quiet, 0, 3, 1, 23, [432, 76, 12, 32, 82])
        check(idle, 0, 2, 2, 12, [432, 37, 0, 187, 273])
        check(busy, 9, 10, 4, 12, [432, 314, 112, 0, 258])
        check(busy, 40, 10, 4, 17.5, [432, 314, 112, 0, 467])
        check(demo, 4, 20, 6, 12, [1824, 1648, 656, 0, 1038])
        check(demo, 30, 20, 6, 17.5, [1824, 1648, 656, 0, 1292])
    }

    func testCameraIndependentWorldDigest() {
        let start = Date(timeIntervalSince1970: 1_788_998_400)
        let a = CityRenderBenchmark.Cycle(start: start), b = CityRenderBenchmark.Cycle(start: start)
        for step in 0...16 {
            let t = Double(step) * WorldClock.dt
            _ = a.frame(t, band: .province); _ = b.frame(t, band: .street)
            if step.isMultiple(of: 4) { XCTAssertEqual(CityRenderBenchmark.digest(a.director.worldState), CityRenderBenchmark.digest(b.director.worldState)) }
        }
    }

    func testPlanQueueBudget() {
        var queue = PlanQueue(), waiting = Set<UInt32>(0..<100)
        for step in 0..<10 {
            queue.begin(step)
            for id in waiting.sorted() where queue.admit(id) { waiting.remove(id) }
            XCTAssertLessThanOrEqual(queue.searches, 12)
        }
        XCTAssertTrue(waiting.isEmpty)
    }

    func testCrowdTiers() throws {
        let cycle = CityRenderBenchmark.Cycle(start: Date(timeIntervalSince1970: 1_788_998_400))
        let actor = try XCTUnwrap(cycle.frame(0).agents.first)
        for band in [ZoomBand.province, .city, .street] {
            var dots = CrowdDots()
            for _ in 0..<1000 { _ = dots.enqueue(actor, at: .zero, opacity: 1, band: band) }
            XCTAssertEqual(dots.full, band == .street ? 150 : 0)
            XCTAssertEqual(dots.points.count, 1000 - dots.full)
            XCTAssertEqual(dots.tiles.count, 1)
        }
    }
}
