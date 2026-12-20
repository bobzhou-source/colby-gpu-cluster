import XCTest
import simd
@testable import ColbyGPUCluster

@MainActor final class LocomotionTests: XCTestCase {
    func testIdentityRangesAndVehicleEnvelopesDoNotAlias() {
        var ids = Set<UInt32>()
        for namespace in CityIdentity.allCases {
            var next: UInt32 = 0
            for _ in 0..<512 { XCTAssertTrue(ids.insert(namespace.issue(&next)).inserted) }
        }
        XCTAssertEqual(CityIdentity.workerName(CityIdentity.worker.id(31)), "p-1f")
        XCTAssertFalse(CityIdentity.worker.contains(CityIdentity.vehicle.id(31)))
        for (kind, model) in [(Locomotion.Kind.car, CityScale.Vehicle.sedan), (.truck, .serviceTruck)] {
            XCTAssertEqual(kind.trait.height, Float(model.height))
            XCTAssertEqual(kind.trait.radius, Float(hypot(model.length, model.width) / 2))
        }
        XCTAssertGreaterThan(CityScale.walkerClearance, CGFloat(Locomotion.Kind.civilian.trait.radius))
    }
    private func walker(_ id: Int, _ x: Float, _ y: Float) -> Locomotion.Body {
        .init(id: UInt32(id), kind: .civilian, plot: 0, p: .init(x, y, 0), hp: 1)
    }

    func testD2CollapseStaysOnTheFloorAndRoofsStayClearOfParapets() throws {
        let roof = CGRect(x: 8, y: 12, width: 7, height: 5)
        XCTAssertNil(CityActorPlacement.rooftop(.zero, within: CGRect(x: 0, y: 0, width: 2.99, height: 8)))
        for foot in [CGPoint(x: 8.1, y: 12.3), CGPoint(x: 14.8, y: 12.4),
                     CGPoint(x: 8.3, y: 16.9), CGPoint(x: 14.95, y: 16.98)] {
            let safe = try XCTUnwrap(CityActorPlacement.rooftop(foot, within: roof))
            let gap = min(safe.foot.x - roof.minX, roof.maxX - safe.foot.x,
                          safe.foot.y - roof.minY, roof.maxY - safe.foot.y)
            let heading = Voxels.directions[safe.angle]
            let inward = SIMD2(Float(roof.midX - safe.foot.x), Float(roof.midY - safe.foot.y))
            XCTAssertGreaterThanOrEqual(gap, 1.5)
            XCTAssertGreaterThan(simd_dot(heading, inward), 0)
            for pose in CityActorPose.allCases {
                XCTAssertFalse(CityActorPlacement.permits(pose, storey: 2, outdoors: true,
                                                          z: 4.8, floor: 4.8, parapetDistance: 1.49, facingInward: true))
                XCTAssertFalse(CityActorPlacement.permits(pose, storey: 2, outdoors: true,
                                                          z: 4.8, floor: 4.8, parapetDistance: gap, facingInward: false))
            }
            XCTAssertTrue(CityActorPlacement.permits(.slump, storey: 2, outdoors: true,
                                                    z: 4.8, floor: 4.8, parapetDistance: gap, facingInward: true))
            for pose in [CityActorPose.sitDown, .lieRest] {
                XCTAssertFalse(CityActorPlacement.permits(pose, storey: 2, outdoors: true,
                                                          z: 4.8, floor: 4.8, parapetDistance: gap, facingInward: true))
            }
        }
        XCTAssertFalse(CityActorPlacement.permits(.lieRest, storey: 1, outdoors: false, z: 2.4, floor: 2.4))
        XCTAssertFalse(CityActorPlacement.permits(.lieRest, storey: 0, outdoors: false, z: 0.62, floor: 0))
        for pose in [CityActorPose.sitDown, .lieRest] {
            XCTAssertTrue(CityActorPlacement.permits(pose, storey: 0, outdoors: true, z: 0.1, floor: 0.1))
            let model = CityVoxelActors(dress: .init(role: .exhausted, pose: pose), role: .worker, angle: 4, seed: 3)
            let box = model.worldBox(at: .zero, surfaceZ: 0.1)
            XCTAssertEqual(box.minZ, 0.1, accuracy: 0.001)
            XCTAssertLessThan(box.maxZ - box.minZ, pose == .lieRest ? 0.2 : CityScale.humanHeight,
                              "Ground exhaustion must not use the standing hull")
        }
    }

    func testKaijuShortcutCannotCrossAParkedRowEvenWhenBothEndsAreClear() {
        let field = WorldField(w: 32, h: 32)
        var motion = Locomotion()
        let a = CGPoint(x: 12, y: 32), b = CGPoint(x: 52, y: 32)
        motion.occupancy.insert(.init(center: CGPoint(x: 32, y: 32), heading: .init(dx: 1, dy: 0), style: .sedan))
        XCTAssertTrue(motion.kaijuWalkable(from: a, to: a, field: field))
        XCTAssertTrue(motion.kaijuWalkable(from: b, to: b, field: field))
        XCTAssertFalse(motion.kaijuWalkable(from: a, to: b, field: field))
        let path = CityPathGraph.walkerRoute(from: a, to: b, role: .kaiju, field: field,
            kaijuSweep: { motion.kaijuWalkable(from: $0, to: $1, field: field) })
        XCTAssertEqual(path.last?.end, b)
        for edge in path {
            XCTAssertGreaterThan(cityPointSegmentDistance(CGPoint(x: 32, y: 32), edge.start, edge.end), CityScale.kaijuRadius)
        }
    }

    func testKaijuCannotTakeThePaddedHalfCellBeyondTheCliff() {
        let field = WorldField(w: 24, h: 24), motion = Locomotion()
        let r = CityScale.kaijuRadius, edge = field.groundBounds.maxX
        let start = CGPoint(x: edge - 2 * r, y: field.groundBounds.midY)
        let near = CGPoint(x: edge - r - field.cell / 4, y: start.y)
        let overhang = CGPoint(x: edge - r + field.cell / 4, y: start.y)
        XCTAssertTrue(motion.kaijuWalkable(from: start, to: near, field: field))
        XCTAssertFalse(motion.kaijuWalkable(from: start, to: overhang, field: field))
        XCTAssertTrue(motion.kaijuWalkable(from: overhang, to: near, field: field), "Always allow an inward escape")
    }

    func testH4StretcherRidesBetweenFourGripsAndBoardsPatientSeat() throws {
        let scale = Float(CityScale.groundTexelsPerWorldUnit)
        let stretcher = CityVoxelProps.stretcher()
        let patientDress = CityActorDress(role: .patient, pose: .stretcherLie)
        var patient = walker(21, 8, 8)
        for angle in [0, 3, 8, 13] {
            let direction = Voxels.directions[angle], forward = SIMD3(direction.x, direction.y, 0)
            let trail = SIMD3<Float>(8, 3, 0.2) + forward * Float(angle)
            let lead = trail + forward * CityStretcherCarry.bearerSpan
            let anchor = CityStretcherCarry.patientAnchor(lead, trail)
            let centre = (lead + trail) * 0.5
            XCTAssertLessThan(simd_distance(anchor, centre + SIMD3(0, 0, Float(0.8 / CityScale.metresPerTexel) / scale)), 0.05)
            let model = CityVoxelActors(dress: patientDress, angle: angle, seed: 3, beat: 1)
            let deckXY = CGPoint(x: CGFloat(anchor.x), y: CGFloat(anchor.y))
            let box = model.worldBox(at: deckXY, surfaceZ: CGFloat(anchor.z))
            XCTAssertEqual(box.minZ, CGFloat(anchor.z), accuracy: 0.001)
            let deck = stretcher.worldBox(at: deckXY, z: CGFloat(anchor.z), angle: (angle + 4) & 15)
            XCTAssertTrue(deck.footprint.contains(box.footprint))
            XCTAssertTrue(model.build().rasterize(angle: angle).pixels.contains { $0.alpha != 0 && $0.color == 0x6C8EBF })
            for leading in [false, true] {
                let bearer = CityVoxelActors(dress: .init(role: .medic, pose: .stretcherCarry, leading: leading),
                                            angle: angle, seed: 2, beat: angle & 3)
                let feet = leading ? lead : trail
                for side: Float in [-1, 1] {
                    let grip = anchor + Voxels.rotated(.init(leading ? 16 : -16, side * 5, 1), angle: angle) / scale
                    let hand = bearer.build().section(fromY: side * 5 - 0.5, toY: side * 5 + 0.5)
                        .worldBox(at: CGPoint(x: CGFloat(feet.x), y: CGFloat(feet.y)), z: CGFloat(feet.z), angle: angle)
                    XCTAssertTrue(hand.footprint.contains(CGPoint(x: CGFloat(grip.x), y: CGFloat(grip.y))))
                    XCTAssertGreaterThanOrEqual(CGFloat(grip.z), hand.minZ)
                    XCTAssertLessThanOrEqual(CGFloat(grip.z), hand.maxZ)
                }
            }
            patient.board(host: "ambulance", seat: CityStretcherCarry.patientSeat, at: anchor)
            guard case let .ride(host, seat) = patient.ctl else { return XCTFail("Patient did not board") }
            XCTAssertEqual(host, "ambulance")
            XCTAssertEqual(seat, 2)
            XCTAssertEqual(patient.position(0.5), anchor)
            patient.alight(at: centre)
        }
    }

    func testC6CommuterRidesPreserveHumanIDsAndHealth() {
        var motion = Locomotion()
        motion.citizens = (0..<4).map { index in
            var body = walker(100 + index, Float(index), 6)
            body.owner = .citizen(body.id)
            body.vitality = 0.6 + Float(index) * 0.1
            body.trauma = Float(index) * 0.15
            body.v = SIMD3(0.8, 0.1, 0)
            return body
        }
        let original = motion.citizens
        for ride in 0..<4 {
            for i in motion.citizens.indices {
                let seat = i % 2, car = "commute-\(ride)-\(i / 2)"
                let pickUp = SIMD3(Float(i / 2), Float(ride * 3), Float(seat) * 0.12)
                motion.citizens[i].board(host: car, seat: seat, at: pickUp)
                let body = motion.citizens[i]
                guard case let .ride(host, seated) = body.ctl else { return XCTFail("Commuter did not board") }
                XCTAssertEqual(host, car)
                XCTAssertEqual(seated, seat)
                XCTAssertTrue(body.riding)
                XCTAssertEqual(body.position(0.5), pickUp)
                XCTAssertEqual(body.v, .zero, "Walking velocity must not leak into a ride")
            }
            XCTAssertEqual(motion.citizens.map(\.id), original.map(\.id))
            for i in motion.citizens.indices {
                let dropOff = SIMD3<Float>(Float(i), Float((ride + 1) * 3), 0)
                motion.citizens[i].alight(at: dropOff)
                let body = motion.citizens[i], was = original[i]
                guard case .hold = body.ctl else { return XCTFail("Alighted commuter is not on foot") }
                XCTAssertFalse(body.riding)
                XCTAssertEqual(body.position(0.5), dropOff)
                XCTAssertEqual(body.owner, was.owner)
                XCTAssertEqual(body.vitality, was.vitality)
                XCTAssertEqual(body.trauma, was.trauma)
            }
            XCTAssertEqual(motion.citizens.map(\.id), original.map(\.id))
        }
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
        let scape = CityScape.build(snapshot: CityScenario.fixture(.colby, date: start))
        let paths = CitySceneStaticPaths(scape: scape), sim = CityWorldSimulation()
        let system = sim.agentSystem(scape: scape, staticPaths: paths), labor = LaborLedger()
        labor.configure(ram: 131_072); system.labor = labor
        let worker = try XCTUnwrap(labor.ids.first), site = try XCTUnwrap(scape.plots.last { !$0.isCivic })
        let index = try XCTUnwrap(system.navGraph.doorway(forPlot: site.id)), door = system.navGraph.nodes[index]
        let shift = CityActivityCitizen(id: worker, role: .worker,
            pose: .init(kind: .telemetry, foot: .init(x: door.x, y: door.y, z: door.z), state: .work,
                        plotID: site.id, reason: "Reading instruments"), managedByLedger: true)
        var drivers = CityAgentDrivers(), prior = [String: SIMD3<Float>](), distance: Float = 0
        let screenHeights: [CGFloat] = [1, 1, 9, 4, 9], viewport = CGSize(width: 460, height: 600)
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
            let scale = screenHeights[tick % screenHeights.count] / (IsoProjection.fz * CityScale.humanHeight)
            system.lod.update(.centered(on: site.footprint.cityCenter.cityProjection, scale: scale, in: viewport), viewport, display: 1, dt: 0)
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

    func testRemoteShopReassignmentUsesTheStreetBeforeTakingTheCounterPose() throws {
        let start = Motion.date(0), city = CityScape.build(snapshot: CityScenario.fixture(.demo, date: start))
        let paths = CitySceneStaticPaths(scape: city)
        let agents = CityWorldSimulation.makeAgentSystem(scape: city, staticPaths: paths)
        let graph = agents.navGraph
        let counter = try XCTUnwrap(city.plots.flatMap(\.shops).map { CGPoint(x: $0.x, y: $0.y + 0.9) }
            .first { !graph.isClear(point: $0) })
        let origin = try XCTUnwrap(graph.nodes.first { $0.kind == .sidewalk && $0.point.cityDistance(counter) > 50 })
        let policy = CityWorldPolicy(night: 0, weatherTier: .calm, storm: false, wind: 0)
        func sample(_ tick: Int, _ point: CGPoint) throws -> CityAgentFrame {
            let visitor = CityActivityCitizen(id: "patron", role: .visitor, pose: .init(kind: .telemetry,
                foot: .init(x: point.x, y: point.y, z: city.groundZ(x: point.x, y: point.y)), state: .idle,
                reason: "Getting a coffee"), managedByLedger: true)
            agents.advance(to: start + Double(tick) * WorldClock.dt, drivers: .init(), policy: policy, activityCitizens: [visitor])
            return try XCTUnwrap(agents.frames.first { $0.id == visitor.id })
        }
        let first = try sample(0, origin.point)
        let next = try sample(1, counter)
        XCTAssertNil(next.activity, "The patron must not appear to be shopping while still across town")
        XCTAssertLessThanOrEqual(hypot(next.x - first.x, next.y - first.y), 3.6 * WorldClock.dt + 0.001)
        let walking = try sample(2, counter)
        XCTAssertEqual(walking.state, .walk)
    }

    func testStationaryCitizensSeparateAtOccupiedCrosswalk() throws {
        let city = CityScape.build(snapshot: Self.liveColby)
        let traffic = CityTrafficControl(network: city.roadNetwork)
        let i = try XCTUnwrap(traffic.crosswalks.firstIndex { $0.band.minX > 4 && $0.band.midY > 4 })
        let stripe = traffic.crosswalks[i].band
        let field = WorldField(w: Int(stripe.maxX / 2) + 4, h: Int(stripe.maxY / 2) + 4)
        var motion = Locomotion(), a = walker(1, Float(stripe.minX - 0.01), Float(stripe.midY))
        var b = walker(2, a.p.x, a.p.y)
        let curb = b.p
        for tick in 0..<12 {
            motion.citizens = [a, b]; motion.indexBodies([])
            func step(_ body: inout Locomotion.Body) {
                body.prev = body.p
                _ = CityAgentSystem.resolveFooting(&body, active: false, motion: motion, field: field,
                                                   dt: Float(WorldClock.dt), traffic: traffic,
                                                   date: Motion.date(Double(tick) * WorldClock.dt), occupied: [i])
                XCTAssertFalse(stripe.contains(CGPoint(city: body.p)))
                XCTAssertLessThanOrEqual(simd_distance(body.p, body.prev), body.kind.vmax * Float(WorldClock.dt))
            }
            step(&a); step(&b)
        }
        XCTAssertGreaterThan(abs(b.p.y - curb.y), 0.01, "Closed crossing must deflect the push along the curb")
        XCTAssertGreaterThanOrEqual(simd_distance(a.p, b.p), 2 * a.kind.trait.radius - 0.002)
    }

    func testOccupiedZebraCannotBeBypassedAlongItsOutsideEdge() throws {
        let traffic = CityTrafficControl(network: CityScape.build(snapshot: Self.liveColby).roadNetwork)
        let i = try XCTUnwrap(traffic.crosswalks.firstIndex { $0.crossesHorizontal && $0.band.minX > 4 && $0.band.minY > 4 })
        let band = traffic.crosswalks[i].band
        let field = WorldField(w: Int(band.maxX / 2) + 4, h: Int(band.maxY / 2) + 4)
        var b = walker(1, Float(band.minX - 0.1), Float(band.minY - CityTrafficControl.curbWait))
        // A displaced walker aims diagonally for the far landing. Its first
        // stride would enter the traffic lane before touching the painted band.
        b.prev = b.p
        b.p += SIMD3(0.04, 0.5, 0)
        _ = CityAgentSystem.resolveFooting(&b, active: true, motion: Locomotion(), field: field, dt: Float(WorldClock.dt),
                                           traffic: traffic, date: Motion.date(0), occupied: [i], stripe: i)
        XCTAssertLessThanOrEqual(CGFloat(b.p.y), band.minY)
        XCTAssertGreaterThan(b.p.x, b.prev.x)
    }

    // Dec 17, 12:03 Colby replay. Keep scheduler order, identities shared across jobs,
    // allocations, pending reasons and GPU load; omit account names and command strings.
    nonisolated static var liveColby: ClusterSnapshot {
        let start = Motion.date(819_219_880.802349)
        func job(_ id: Int, _ node: String, _ elapsed: Int, _ limit: Int, _ type: String? = nil, _ count: Int = 0) -> ClusterJob {
            let user = id == 101833 ? "a" : id == 17414 ? "b" : id == 100342 ? "c" : id == 100481 ? "d" : node == "n9" ? "e" : "f"
            return ClusterJob(id: String(id), user: user, name: "run", state: "RUNNING", elapsedSeconds: elapsed,
                              limitSeconds: limit, remainingSeconds: limit - elapsed, nodeList: node, reason: "",
                              gpuRequests: count == 0 ? [] : [.init(type: type, count: count)],
                              partition: id == 17414 ? "unlimited" : count > 0 ? "gpu" : "normal", startTime: start - Double(elapsed))
        }
        typealias Device = (Double, Double, Double, Double)
        var telemetry = GPUTelemetrySnapshot(sampledAt: Motion.date(819_219_877.541767))
        func gpu(_ n: Int, _ model: String, _ vram: Double, _ cores: Int, _ memory: Int, _ allocated: Int,
                 _ jobs: [ClusterJob], _ devices: [Device]) -> ClusterNode {
            let name = "n\(n)", reserved = n == 15, profile = n == 16 ? "rtxpro6000" : model.lowercased()
            let samples = devices.enumerated().map { i, d in
                GPUDeviceTelemetry(index: i, name: model, utilizationPercent: d.0, memoryUsedMiB: d.1,
                                   memoryTotalMiB: vram, powerDrawWatts: d.3, temperatureCelsius: d.2)
            }
            telemetry.nodes[name] = GPUNodeTelemetry(name: name, devices: samples)
            let extra = n == 2 ? ["aleja"] : n == 1 ? ["madison"] : []
            return ClusterNode(name: name, gres: [.init(gpuType: model, profile: profile, vramGB: vram / 1024,
                               count: devices.count, used: n == 2 ? 1 : devices.count)], state: "mixed",
                               status: reserved ? .drain : .partial, stateLabel: reserved ? "Reserved" : "Partial",
                               jobs: jobs, cpu: .init(total: n == 10 ? 32 : 64, allocated: cores),
                               memoryMB: .init(total: memory, allocated: allocated), partitions: (extra + ["gpu", "unlimited"]).sorted(),
                               schedulerState: reserved ? "mix+reserved" : "mix")
        }
        let nodes = [
            gpu(2, "L40S", 46068, 16, 1000000, 28672, [job(101833, "n2", 21443, 43200, "l40s", 1)], [(0,0,21,31.13), (94,45425,62,300.87)]),
            gpu(1, "A100", 81920, 16, 1000000, 368640, [job(104056, "n1", 26861, 43200, "a100", 1), job(104059, "n1", 23441, 43200, "a100", 1)],
                [(22,13799,48,99.88), (40,27429,64,113.32)]),
            gpu(7, "L4", 23034, 8, 360000, 122880, [job(104054, "n7", 30371, 43200, "l4", 1)], [(100,16756,59,69.35)]),
            gpu(8, "L4", 23034, 8, 360000, 61440, [job(103893, "n8", 72433, 86400, "l4", 1)], [(0,3036,42,27.3)]),
            gpu(10, "A100", 81920, 8, 62000, 51200, [job(104057, "n10", 23801, 43200, "a100", 2)], [(100,74449,61,276.18), (100,74449,65,286.64)]),
            gpu(15, "H200", 143771, 16, 750000, 524288, [job(100342, "n15", 267959, 475200, "h200", 4)],
                [(0,135203,38,99.26), (0,135203,39,100.77), (0,135203,40,102.38), (0,135203,42,101.67)]),
            gpu(16, "RTX", 97887, 32, 375000, 266240, [job(17414, "n16", 6127174, 7200000), job(103266, "n16", 23861, 129600, "rtx", 4)],
                [(52,88457,48,209.96), (55,88457,52,225.16), (0,31752,28,82.05), (0,30995,31,85.37)])
        ]
        let n9 = zip([103940,103976,103988,103994,104000,104001,104014,104028,104033,104044,104048,104049,104050,104051,104052,104055,104060,104061,104062,104063,104064,104065,104066,104067,104068],
                     [58477,53711,51030,50444,49004,47821,43174,41310,40980,37082,34436,32100,31848,31748,31005,26995,20435,20311,20033,19352,13947,10372,9670,9132,8901])
            .map { job($0, "n9", $1, 172800) }
        func cpu(_ name: String, _ cores: Int, _ ram: Int, _ partitions: [String]) -> ClusterNode {
            let partial = name == "n9", full = name == "n21", drain = name == "webmo-1"
            return ClusterNode(name: name, gres: [], state: partial ? "mixed" : full ? "allocated" : "idle",
                               status: partial ? .partial : full ? .busy : drain ? .drain : .idle,
                               stateLabel: partial ? "Partial" : full ? "Allocated" : drain ? "Drain" : "Idle",
                               jobs: partial ? n9 : full ? [job(100481, name, 261266, 518400)] : [],
                               cpu: .init(total: cores, allocated: partial ? 25 : full ? 32 : 0),
                               memoryMB: .init(total: ram, allocated: partial ? 204800 : full ? 32768 : 0),
                               kind: .cpu, partitions: partitions, schedulerState: partial ? "mix" : full ? "allocated" : drain ? "idle+drain" : "idle")
        }
        let normal = ["normal", "unlimited"]
        var cpuNodes = (3...6).map { cpu("n\($0)", 64, 360000, normal) }
        cpuNodes += [cpu("n9", 28, 510000, ["debug"] + normal), cpu("n11", 64, 1500000, normal),
                     cpu("n12", 8, 60000, normal), cpu("n13", 8, 60000, normal)]
        cpuNodes += (18...25).map { cpu("n\($0)", 32, 125000, ["ood"]) }
        cpuNodes += (26...28).map { cpu("n\($0)", 112, 185000, ["normal"]) }
        cpuNodes += [cpu("webmo-1", 4, 15000, ["webmo"]), cpu("webmo-2", 32, 62000, ["webmo"])]
        let reserved = "ReqNodeNotAvail, May be reserved for other job"
        func wait(_ id: Int, _ reason: String, _ type: String? = "rtx", _ count: Int = 4, _ limit: Int = 129600, _ eta: Double? = nil) -> PendingJob {
            PendingJob(id: String(id), user: id < 102000 ? "a" : "f", name: "queued", reason: reason, limitSeconds: limit,
                       gpuRequests: [.init(type: type, count: count)], partition: "gpu", startEstimate: eta.map(Motion.date))
        }
        let pending = [wait(101834, reserved, "h200", 1, 43200), wait(101885, "Dependency", nil, 1, 108000),
                       wait(103269, "Dependency"), wait(103982, "Resources", "rtx", 4, 129600, 820292706),
                       wait(103983, "Priority", "rtx", 4, 129600, 820292706), wait(103989, reserved, "h200"),
                       wait(103990, reserved, "h200"), wait(104058, "Priority", "l4", 1, 86400, 819232709)]
        let cpuIDs = [95452] + Array(100943...100949) + Array(100953...100959) + [101884, 101886]
        let cpuPending = cpuIDs.map { id in
            PendingJob(id: String(id), user: id > 101000 ? "a" : "e", name: "queued",
                       reason: id == 95452 ? "JobArrayTaskLimit" : id == 101884 ? "DependencyNeverSatisfied" : "Dependency",
                       limitSeconds: id == 95452 ? 172800 : id == 101884 ? 43200 : id == 101886 ? 36000 : 604800,
                       gpuRequests: [], partition: "normal")
        }
        let running = ["103893", "104056", "104054", "104057", "104059", "103266"]
        let open: [String?] = [nil, "103983", "103269", "104058", nil, "103989", "103990", "103982", nil]
        var leases = running.map { id -> SnapshotLease in
            let node = nodes.first { $0.jobs.contains { $0.id == id } }!
            let job = node.jobs.first { $0.id == id }!
            return SnapshotLease(id: "held-\(id)", profile: node.profile, state: "held", jobID: id, jobState: "RUNNING",
                                 node: node.name, expiresAt: start + Double(job.remainingSeconds!), stage: "started",
                                 runKind: id == "104057" ? .eval : .other, queuedCount: id == "103893" ? 0 : 1)
        }
        leases += open.enumerated().map { i, id in
            SnapshotLease(id: "pending-\(i)", profile: i == 3 ? "l4" : [5,6,8].contains(i) ? "h200" : "rtxpro6000",
                          state: "acquiring", jobID: id, jobState: id == nil ? nil : "PENDING", node: nil, expiresAt: nil, queuedCount: i == 8 ? 1 : 0)
        }
        return ClusterSnapshot(generatedAt: start, nodes: nodes, pending: pending, jobsScope: "cluster_queue",
                               leases: leases, staleLeases: [], telemetry: telemetry, incomplete: ["capacity.topology"],
                               cpuNodes: cpuNodes, cpuPending: cpuPending)
    }

    func testLiveColbyMobilityProgress() {
        let snapshot = Self.liveColby, start = snapshot.generatedAt
        let scape = CityScape.build(snapshot: snapshot), paths = CitySceneStaticPaths(scape: scape)
        let sim = CityWorldSimulation(), size = CGSize(width: 1280, height: 800)
        sim.reconcile(scape: scape, date: start, reduceMotion: false, observation: snapshot.fixtureObservation())
        let system = sim.agentSystem(scape: scape, staticPaths: paths)
        var lod = CrowdLOD()
        lod.update(.centered(on: system.crowdAnchor.cityProjection, scale: 2.6, in: size), size, display: 1, dt: WorldClock.dt)
        var anchors: [String: (tick: Int, position: SIMD3<Float>, since: Int)] = [:], failures = Set<String>()
        var walkers = Set<String>(), queued = Set<String>()
        var mergedSince: [String: Int] = [:]
        // Check displacement, not the commanded walk distance: a rejected step can
        // increment the odometer indefinitely. Legitimate waits leave locomotion.
        let limit = Int(ceil((CityTrafficControl.cycle + 2) / WorldClock.dt))
        for tick in 0...Int(150 / WorldClock.dt) {
            func track(_ id: String, _ p: SIMD3<Float>, _ label: String) {
                if let old = anchors[id], old.tick == tick - 1, simd_distance(old.position, p) < Locomotion.Kind.civilian.trait.radius {
                    if tick - old.since >= limit, failures.insert(id).inserted { XCTFail("\(id) stuck at \(p) since tick \(old.since): \(label)") }
                    anchors[id] = (tick, old.position, old.since)
                } else { anchors[id] = (tick, p, tick) }
            }
            let date = start + Double(tick) * WorldClock.dt
            let frame = sim.frame(scape: scape, staticPaths: paths, date: date, band: .street, lod: lod,
                                  reduceMotion: false, sample: CityPalette.frame(date: date, demo: false).sample)
            let world = frame.directives.world
            var line: [(id: String, p: CGPoint)] = [], touching = Set<String>()
            for a in frame.agents where a.opacity > 0 && !a.shelteredIndoors && a.remains == nil && a.scaffoldLift == nil {
                let waiting = a.reasonText.hasPrefix("Waiting ·")
                if waiting { queued.insert(a.id) }
                if waiting && a.state == .wait || a.reasonText == "Getting a coffee" {
                    let p = CGPoint(x: a.x, y: a.y)
                    for other in line where other.p.cityDistance(p) < CGFloat(Locomotion.Kind.civilian.trait.radius) {
                        let pair = min(a.id, other.id) + ":" + max(a.id, other.id)
                        touching.insert(pair)
                        if tick - mergedSince[pair, default: tick] >= limit, failures.insert(pair).inserted {
                            XCTFail("Counter or queue residents \(pair) remained merged at \(p)")
                        }
                        if mergedSince[pair] == nil { mergedSince[pair] = tick }
                    }
                    line.append((a.id, p))
                }
                if a.state == .walk || a.state == .hurry || a.state == .umbrellaWalk || a.state == .sprintPanic {
                    walkers.insert(a.id)
                    track(a.id, .init(Float(a.x), Float(a.y), Float(a.z)), a.reasonText)
                }
            }
            if !mergedSince.isEmpty { mergedSince = mergedSince.filter { touching.contains($0.key) } }
            for crew in world.crews where crew.phase == .rolling || crew.phase == .returning {
                let p = crew.position(world.alpha)
                track("crew-\(crew.id)", .init(Float(p.x), Float(p.y), Float(crew.height(world.alpha))), crew.role.rawValue)
            }
            for hospital in world.medicine.hospitals {
                for unit in hospital.ambulances where unit.path != nil {
                    let p = unit.path!.p
                    track(unit.id, .init(Float(p.x), Float(p.y), 0), String(describing: unit.phase))
                }
                for walker in hospital.waiting where walker.pause <= 0 {
                    track("clinic-\(walker.body.id)", walker.body.p, String(describing: walker.destination))
                }
            }
        }
        XCTAssertGreaterThan(walkers.count, 100)
        XCTAssertGreaterThanOrEqual(queued.count, snapshot.pending.count)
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
        let city = CityScape.build(snapshot: CityScenario.fixture(.colby))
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

    func testPartlyExploredFlowKeepsItsOriginalRoadsUntilRebuilt() throws {
        let city = CityScape.build(snapshot: CityScenario.fixture(.colby))
        let graph = CitySceneStaticPaths(scape: city).pathGraph
        let door = try XCTUnwrap(graph.nodes.first { $0.kind == .doorway && !graph.neighbors[$0.id].isEmpty }).id
        let start = try XCTUnwrap(graph.neighbors[door].first)
        var cache = FlowCache()
        let original = try XCTUnwrap(cache.field(.door(door), graph: graph, sources: { [door] }, allowing: { _, _ in true }))
        XCTAssertEqual(original.destination(door), door)
        cache.invalidate()
        _ = cache.field(.camp, graph: graph, sources: { [start] }, allowing: { _, _ in false })
        // The build budget is spent. The stale field must finish walking its old
        // frontier, not mix a closed edge into a partially explored open graph.
        let stale = try XCTUnwrap(cache.field(.door(door), graph: graph, sources: { [door] }, allowing: { _, _ in false }))
        XCTAssertEqual(stale.destination(start), door)
        cache.begin()
        let closed = try XCTUnwrap(cache.field(.door(door), graph: graph, sources: { [door] }, allowing: { _, _ in false }))
        XCTAssertNil(closed.destination(start))
        XCTAssertEqual(original.destination(start), door)
    }
    func testCensusProfiles() {
        typealias District = Census.District
        func group(_ n: Int, _ residents: Int, _ memory: Double, _ busy: Double) -> [District] {
            Array(repeating: District(residents: residents, memory: memory, busy: busy), count: n)
        }
        let cpu = group(19, 4, 0.25, 0.15) + group(2, 4, 0, 0.15)
        let quiet = group(2, 44, 0.36, 1) + group(1, 44, 0.08, 0.05) + group(2, 44, 0.12, 0.19) + group(1, 64, 0.08, 0.05) + group(1, 64, 0.1, 0.2) + cpu
        let idle = group(1, 44, 0.08, 0.05) + group(4, 44, 0.05, 0.05) + group(2, 64, 0.05, 0.05) + group(19, 4, 0.25, 0.05) + group(2, 4, 0, 0.05)
        let busy = group(5, 44, 0.84, 1) + group(2, 64, 0.84, 1) + group(21, 4, 0.25, 0.25)
        let demo = group(8, 84, 0.9, 1) + group(8, 144, 0.9, 1)
        func check(_ districts: [District], _ pending: Int, _ running: Int, _ failed: Int, _ hour: Double, _ expected: [Int]) {
            let c = Census(districts, pending: pending, running: running, failed: failed, day: hour == 23 ? 0.35 : 1, hour: hour)
            XCTAssertEqual([c.residents, c.workers, c.curb, c.leisure, c.street], expected)
        }
        check(quiet, 0, 3, 1, 23, [432, 76, 12, 32, 82])
        check(idle, 0, 2, 2, 12, [432, 37, 0, 187, 273])
        check(busy, 9, 10, 4, 12, [432, 314, 112, 0, 213])
        check(busy, 40, 10, 4, 17.5, [432, 314, 112, 0, 267])
        check(demo, 4, 20, 6, 12, [1824, 1648, 656, 0, 1018])
        check(demo, 30, 20, 6, 17.5, [1824, 1648, 656, 0, 1142])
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

    func testMotionSheetRespectsForegroundAndSpawnDiscontinuities() throws {
        let packer = CityMotionPacker(), window = CGRect(x: 0, y: 0, width: 80, height: 80)
        func frame(_ x: CGFloat) throws -> CGImage {
            let actor = CityWorldAnchor(x: x, y: 0, z: 0)
            let box = CityWorldBox(x: x, y: 0, w: 1, d: 1, z0: 0, z1: 1)
            let item = CitySceneEntity(id: "agent-walker", anchor: actor, box: box)
            let foot = actor.cityProjected
            return try XCTUnwrap(CityInk.image(size: window.size, scale: 2) { ink in
                packer.capture(&ink, viewport: window, enabled: true) { canvas in
                    canvas.translateBy(x: 40 - foot.x, y: 40 - foot.y)
                    let body = CGRect(x: foot.x - 4, y: foot.y - 8, width: 8, height: 8)
                    let paint: (inout CityInk) -> Void = { $0.fill(.init(body), with: .color(.white)) }
                    if !canvas.paintEntity(item, paint) { paint(&canvas) }
                    canvas.fill(.init(CGRect(x: foot.x, y: foot.y - 8, width: 4, height: 8)), with: .color(.black))
                    canvas.sealMotion()
                }
            })
        }
        func alpha(_ image: CGImage, _ x: Int, _ y: Int) throws -> UInt8 {
            let data = try XCTUnwrap(image.dataProvider?.data)
            return CFDataGetBytePtr(data)[image.bytesPerRow * y + 4 * x + 3]
        }
        XCTAssertEqual(try alpha(frame(1), 75, 70), 255) // entrance paints directly
        let base = try frame(1.25)
        let motion = try XCTUnwrap(packer.result), slice = try XCTUnwrap(motion.slices.first)
        let image = try XCTUnwrap(motion.image.snapshot())
        let x = Int((40 - slice.rect.minX) * 2), y = Int((36 - slice.rect.minY) * 2)
        XCTAssertEqual(try alpha(base, 75, 70), 0) // no ghost on the base
        XCTAssertEqual(try alpha(image, x - 4, y), 255)
        XCTAssertEqual(try alpha(image, x + 4, y), 0) // nearer wall stays in front
        XCTAssertEqual(try alpha(frame(30), 75, 70), 255) // never tween across a respawn
        XCTAssertNil(packer.result)
    }

    func testCrowdTiers() {
        let height = CityScale.humanHeight
        let one = 1 / (IsoProjection.fz * height)
        let held = CityDetail.History()
        XCTAssertEqual(held.settle(one, tracking: true), one)
        XCTAssertEqual(held.settle(one * 0.99, tracking: true), one)
        XCTAssertEqual(held.settle(one * 0.99, tracking: false), one * 0.99)
        for seed in 0..<1000 {
            let near = CityDetail(scale: one * 3.5, display: 2)
            XCTAssertEqual(near.style(height: height, seed: seed), .full)
            XCTAssertEqual(CityDetail(scale: one * 3.5, display: 1).style(height: height, seed: seed), .mark)
            XCTAssertEqual(CityDetail(scale: one * 0.99, display: 2).style(height: height, seed: seed), .hidden)
            XCTAssertEqual(CityDetail(scale: one * 1.4, display: 1).style(height: height * 10, seed: seed), .full)
        }
    }
}
