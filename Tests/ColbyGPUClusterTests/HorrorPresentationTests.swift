import CoreGraphics
import Foundation
import XCTest
@testable import ColbyGPUCluster

final class HorrorPresentationTests: XCTestCase {
    private var military: Crew {
        .init(slot: 0, role: .military, phase: .working, lane: .init(.init(x: 2, y: 5), .init(x: 3, y: 5), reversing: false), target: 16)
    }

    // A single surviving member can exercise a tactic without the rest of the squad firing.
    private var depletedSquad: [Crew] {
        var crew = military
        crew.deployedMask = 0b11111
        crew.reserve = 0
        return [crew]
    }

    func testServiceCrewDoesNotMaterializeAtACleanFortification() {
        var combat = Locomotion(), crews = [military]
        var field = WorldField(w: 8, h: 6)
        combat.orders(&field, crews: &crews, zones: ["": .init(strength: 0)], step: 4, seed: 0)
        XCTAssertTrue(combat.bodies.isEmpty)
        combat.orders(&field, crews: &crews, zones: ["": .init(strength: 1)], step: 5, seed: 0)
        XCTAssertEqual(combat.bodies.sorted { $0.member < $1.member }.map(\.kind), [.rifle, .rifle, .rifle, .heavy, .hazmat])
    }

    func testRiflemanFlanksOpaqueBoxBeforeFiring() {
        var combat = Locomotion(), crews = depletedSquad
        var field = WorldField(w: 8, h: 6)
        let zone = SiteState.Zone(strength: 1, recovered: true)
        combat.boxes = [.init(x: 5, y: 3, w: 2, d: 2, z0: 0, z1: 3)]
        combat.boxRange = [0..<1]
        combat.spawn(.rifle, 0, .init(3, 4, 0), slot: 0)
        combat.spawn(.zombie, 0, .init(9, 4, 0))
        combat.orders(&field, crews: &crews, zones: ["": zone], step: 1, seed: 0)
        XCTAssertEqual(combat.bodies[0].tactic, .flank)
        XCTAssertGreaterThan(abs(combat.bodies[0].desired.y), 0)
        XCTAssertTrue(combat.events.isEmpty)
        combat.step(&field, step: 1)
        var regainedSight = false
        for step in 2...24 {
            combat.orders(&field, crews: &crews, zones: ["": zone], step: step, seed: 0)
            if combat.events.contains(where: { $0.kind == .rifle || $0.kind == .miss }) { regainedSight = true; break }
            combat.step(&field, step: step)
        }
        XCTAssertTrue(regainedSight)
    }

    func testHeavyBlastHitsPackButNotZombieOutsideItsCone() {
        var combat = Locomotion(), crews = depletedSquad
        var field = WorldField(w: 8, h: 6)
        let zone = SiteState.Zone(strength: 1)
        combat.spawn(.heavy, 0, .init(4, 5, 0), slot: 0, member: 3)
        for y in [Float(5), 4.7, 5.3] { combat.spawn(.zombie, 0, .init(6, y, 0)) }
        combat.spawn(.zombie, 0, .init(4, 7.5, 0))
        combat.orders(&field, crews: &crews, zones: ["": zone], step: 1, seed: 0)
        XCTAssertEqual(combat.events.map(\.kind), [.blast])
        combat.step(&field, step: 1)
        for b in combat.bodies[1...3] {
            XCTAssertEqual(b.hit, 1)
            // One HP of blast damage arrives as trauma; only half drains on the impact tick.
            XCTAssertEqual(b.vitality, 0.75, accuracy: 1e-6)
            XCTAssertEqual(b.trauma, 0.25, accuracy: 1e-6)
            XCTAssertGreaterThan(b.position(0.5).z, 0.03)
        }
        let bystander = combat.bodies[4]
        XCTAssertEqual(bystander.hit, -1)
        XCTAssertEqual(bystander.vitality, 1)
        XCTAssertEqual(bystander.trauma, 0)
    }

    func testFastFeetKeepTheirPhaseAndIdleTimeDoesNotPayForASprint() {
        var body = Locomotion.Body(id: 12, kind: .civilian, plot: 0, p: .zero, hp: 1)
        for _ in 0..<80 { body.beginStride() }
        body.p.x += 0.9
        XCTAssertEqual(body.travel(at: 1), 0.9, accuracy: 1e-6)
        let peak = body.gaitPhase(at: 1)
        XCTAssertEqual(peak, 1.5 * WorldClock.dt, accuracy: 1e-6)
        XCTAssertEqual(body.gaitPhase(at: 0.5), peak / 2, accuracy: 1e-6)
        body.beginStride(pace: .run)
        XCTAssertEqual(body.gaitPhase(at: 0), peak, accuracy: 1e-6)
        body.p.x += 0.05
        XCTAssertEqual(body.gaitPhase(at: 1) - peak,
                       0.05 / CityFootfall.cycleLength(.run, seed: 12), accuracy: 1e-6)
    }

    func testGroundedShoesHoldThroughEveryStanceAndRunnersHaveFlight() {
        for pace in CityFootfall.Pace.allCases {
            var phases = Set<Int>()
            for seed in 0..<24 {
                func pose(_ d: Int) -> CityFootfall { .init(pace, seed: seed, distance: CityScale.world(d), strength: 1) }
                let start = pose(0), cycle = 2 * start.step
                phases.insert(start.phase)
                var planted = 0, airborne = 0
                for d in 1...cycle {
                    let a = pose(d - 1), b = pose(d)
                    for side in [-1, 1] where a.leg(side).lift == 0 && b.leg(side).lift == 0 {
                        XCTAssertEqual(a.leg(side).x + d - 1, b.leg(side).x + d)
                        planted += 1
                    }
                    if b.near.lift > 0 && b.far.lift > 0 { airborne += 1 }
                }
                XCTAssertGreaterThan(planted, 12)
                if pace == .run { XCTAssertGreaterThan(airborne, 0) }
                XCTAssertEqual(pose(cycle).phase, start.phase)
            }
            XCTAssertGreaterThan(phases.count, 8)
        }
    }

    @MainActor func testWalkingPoseTracksGroundDistanceAcrossFramesAndStops() throws {
        let date = Date(timeIntervalSince1970: 1_788_998_400), snapshot = CityScenario.fixture(.colby, date: date)
        let city = CityScape.build(snapshot: snapshot), paths = CitySceneStaticPaths(scape: city), sim = CityWorldSimulation()
        sim.reconcile(scape: city, date: date, reduceMotion: false, observation: .init(snapshot: snapshot))
        let sample = CityPalette.sample(t: 0.5)
        let scene = sim.frame(scape: city, staticPaths: paths, date: date, band: .street, reduceMotion: false, sample: sample)
        func beat(_ agent: CityAgentFrame, _ time: Double) -> Int {
            let field = CityVoxelFrame(sample: sample, frame: scene, time: time, flash: 0, cameraScale: 3.2, interacting: false)
            return CityVoxelActors(agent: agent, field: field, reduceMotion: false).beat
        }
        let agents = CityWorldSimulation.makeAgentSystem(scape: city, staticPaths: paths)
        agents.advance(to: date, drivers: .init())
        let start = agents.frames.filter { $0.id.hasPrefix("stroller-") && $0.state == .walk }
        var positions = [String: [CityAgentFrame]]()
        for tick in 1...3 {
            agents.advance(to: date + Double(tick) * WorldClock.dt, drivers: .init())
            for substep in 0..<5 {
                for a in agents.figures(alpha: Double(substep) / 5) where a.id.hasPrefix("stroller-") {
                    positions[a.id, default: []].append(a)
                }
            }
        }
        let walker = try XCTUnwrap(start.first { a in
            guard let end = positions[a.id]?.last else { return false }
            return hypot(a.x - end.x, a.y - end.y) > 1.30 && positions[a.id]?.allSatisfy { $0.state == .walk } == true
        })
        let samples = try XCTUnwrap(positions[walker.id])
        var poses = Set<Int>()
        for (k, a) in samples.enumerated() {
            let distance = hypot(a.x - walker.x, a.y - walker.y)
            XCTAssertEqual(a.travelled - walker.travelled, distance, accuracy: 0.02)
            let pose = beat(a, Double(k) * 7)
            XCTAssertEqual(pose, beat(a, 100 + Double(k)))
            poses.insert(pose)
        }
        XCTAssertGreaterThanOrEqual(poses.count, 8)
        let stopped = CityAgentFrame(id: walker.id, archetype: walker.archetype, state: .walk, heading: walker.heading,
            x: walker.x, y: walker.y, z: 0, appearanceSeed: 0, reasonText: "", carriesLantern: false,
            emote: nil, plotID: nil, animationPhase: 0, speed: 0, partnerID: nil, seatedCamper: false, pendingJobID: nil)
        XCTAssertEqual(Set((0...12).map { beat(stopped, Double($0) / 10) }).count, 1)
    }

    @MainActor func testLagoonSpooksPedestriansWithoutTurningThem() throws {
        let date = Date(timeIntervalSince1970: 1_788_998_400)
        let scape = CityScape.build(snapshot: CityScenario.fixture(.colby, date: date)), paths = CitySceneStaticPaths(scape: scape)
        let world = CityWorldSimulation(), agents = world.agentSystem(scape: scape, staticPaths: paths)
        let graph = agents.navGraph
        let start = try XCTUnwrap(graph.nodes.first { n in
            n.kind == .sidewalk && graph.neighbors[n.id].contains {
                graph.nodes[$0].kind == .sidewalk && graph.nodes[$0].point.cityDistance(n.point) > 2
            }
        })
        let resident = CityActivityCitizen(id: "resident", role: .visitor,
            pose: .init(kind: .cafe, foot: .init(x: start.x, y: start.y, z: start.z), state: .sit, reason: "On a café break"))
        let policy = CityWorldPolicy(night: 0, weatherTier: .calm, storm: false, wind: 0)
        agents.advance(to: date, drivers: .init(), policy: policy, activityCitizens: [resident])
        let people = Set(agents.frames.map(\.id))
        XCTAssertTrue(people.contains(resident.id))
        let stimuli = WorldSpace.Hazards([.init(kind: .lagoon, center: start.point, radius: 1)])
        agents.advance(to: date, drivers: .init(), stimuli: stimuli, policy: policy)
        let runner = try XCTUnwrap(agents.frames.first { $0.id == resident.id })
        XCTAssertEqual(runner.state, .sprintPanic)
        XCTAssertEqual(runner.reasonText, WorldSpace.Hazards.Threat.lagoon.reason)
        XCTAssertEqual(Set(agents.frames.map(\.id)), people)
        XCTAssertFalse(agents.frames.contains { $0.strain != nil })
        agents.advance(to: date + 0.65, drivers: .init(), stimuli: stimuli, policy: policy)
        let safe = try XCTUnwrap(agents.frames.first { $0.id == resident.id })
        XCTAssertGreaterThan(CGPoint(x: safe.x, y: safe.y).cityDistance(start.point), 1)
        XCTAssertNil(stimuli.threat(at: .init(x: safe.x, y: safe.y)))
    }

    @MainActor func testVacantDistrictCanGatherAndDisperseCrashOnlookersWithoutTeleporting() throws {
        let date = Date(timeIntervalSince1970: 1_788_998_400)
        let city = CityScape.build(snapshot: CityScenario.fixture(.colby, date: date))
        let paths = CitySceneStaticPaths(scape: city)
        let agents = CityWorldSimulation().agentSystem(scape: city, staticPaths: paths)
        let vacant = Set(city.plots.map(\.id)), drivers = CityAgentDrivers()
        func step(_ t: Double, _ hazards: WorldSpace.Hazards = .init()) {
            agents.advance(to: date + t, drivers: drivers, stimuli: hazards, vacantPlots: vacant)
        }
        func positions() -> [String: CGPoint] {
            Dictionary(uniqueKeysWithValues: agents.frames.map { ($0.id, CGPoint(x: $0.x, y: $0.y)) })
        }
        step(0)
        let before = positions()
        let census = agents.baselineCensus(drivers)
        XCTAssertEqual(before.keys.count(where: { $0.hasPrefix("stroller-") }), census.strollers)
        XCTAssertEqual(before.keys.count(where: { $0.hasPrefix("dogwalker-") }), census.pairs)
        XCTAssertEqual(before.keys.count(where: { $0.hasPrefix("researcher-") }), census.scholars / 2)
        let streets = before.filter { $0.key.hasPrefix("stroller-") }.values
        let roads = city.roadNetwork.segments.filter { $0.isArterial && $0.a.cityDistance($0.b) >= 28 }
        let point = try XCTUnwrap(roads.map { $0.a.cityMid($0.b) }.min { a, b in
            streets.map { $0.cityDistance(a) }.sorted().prefix(4).reduce(0, +)
                < streets.map { $0.cityDistance(b) }.sorted().prefix(4).reduce(0, +)
        })
        let hazards = WorldSpace.Hazards([.init(kind: .wreck, center: point, radius: 8)])
        step(0, hazards)
        XCTAssertEqual(positions(), before)
        var t = 0.0
        for i in 1...90 {
            t = Double(i) / 2
            step(t, hazards)
            if agents.frames.count(where: { $0.reasonText == "Watching the crash" }) >= 2 { break }
        }
        let watching = agents.frames.filter { $0.reasonText == "Watching the crash" }
        XCTAssertGreaterThanOrEqual(watching.count, 2)
        for watcher in watching {
            let foot = CGPoint(x: watcher.x, y: watcher.y)
            XCTAssertGreaterThanOrEqual(foot.cityDistance(point), 9)
            XCTAssertTrue(agents.navGraph.isClear(point: foot))
            XCTAssertFalse(city.trafficControl.crosswalks.contains { $0.band.cityDistance(to: foot) < 1.25 })
            XCTAssertEqual(watcher.heading, .from(dx: point.x - foot.x, dy: point.y - foot.y))
            XCTAssertEqual(watcher.speed, 0)
        }
        let gathered = positions()
        step(t)
        XCTAssertEqual(positions(), gathered)
        XCTAssertFalse(agents.frames.contains { $0.reasonText == "Watching the crash" })
    }

    @MainActor func testCordonCoursesMatchCollisionAndCracksDisappearOnRepair() throws {
        var field = WorldField(w: 3, h: 3)
        let i = 4, cells = [1, 3, 4, 5, 7]
        field.claim(cells, towers: [], ordinal: 0, adding: true)
        for cell in cells { field.setWall(cell, 255) }
        for axis in 0...1 {
            let (lo, hi) = try XCTUnwrap(field.barrierStrip(field.barrierMask(i), axis: axis))
            for hp: UInt8 in [1, 84, 85, 199, 200, 239, 240, 255] {
                field.setWall(i, hp)
                let box = field.barrierBox(i, lo: lo, hi: hi, axis: axis)
                let wall = CityRenderer.Model.wall(field, i, box, axis: axis, lo: lo, hi: hi, checkpoint: false).build()
                let top = wall.worldBox(at: field.center(i)).maxZ
                XCTAssertEqual(top, box.maxZ, accuracy: 1e-9)
                XCTAssertEqual(CityScale.texels(top), hp < 85 ? 11 : hp < 200 ? 23 : 34)
                let pixels = wall.rasterize().pixels
                XCTAssertEqual(pixels.contains { $0.alpha != 0 && $0.color == 0x403B37 }, (200..<240).contains(hp))
                XCTAssertEqual(pixels.contains { $0.alpha != 0 && $0.color == 0xDA692D }, hp >= 200)
            }
        }
    }

    @MainActor func testCheckpointFloodlightsRequireStandingTowerCells() throws {
        let date = Date(timeIntervalSinceReferenceDate: 47), snapshot = CityScenario.fixture(.colby, date: date)
        let city = CityScape.build(snapshot: snapshot), paths = CitySceneStaticPaths(scape: city), sim = CityWorldSimulation()
        let night = CityPalette.sample(t: 0), renderer = CityRenderer(scape: city, staticPaths: paths, reduceMotion: false)
        sim.reconcile(scape: city, date: date, reduceMotion: false, observation: .init(snapshot: snapshot))
        func sample(_ t: Double) -> CityFrameState {
            sim.frame(scape: city, staticPaths: paths, date: date + t, band: .street, reduceMotion: false, sample: night)
        }
        let before = sample(0)
        let host = try XCTUnwrap(city.plots.first { !$0.isCivic && before.directives.world.containments[$0.id] == nil }).id
        // A clean lockdown plans the same tower cells without waiting for a convoy to arrive.
        sim.worldState.seedZone(host, strength: 0)
        let time = WorldClock.dt, unbuilt = sample(time), world = unbuilt.directives.world
        XCTAssertEqual(world.phase(host), .lockdown)
        let ring = try XCTUnwrap(world.field.perimeters[host])
        let tower = try XCTUnwrap(world.containments[host]?.towers.first)
        let point = world.field.center(tower), z = world.field.barrierZ(tower) + CityVoxelFrame.floodlightHeight
        XCTAssertTrue(ring.contains(point))
        let pixel = IsoProjection.project(point.x, point.y, z)
        let camera = CityCamera(scale: 3, translation: .init(width: 240 - pixel.x * 3, height: 180 - pixel.y * 3))
        let plan = CityRenderPlan(scape: city, staticPaths: paths, camera: camera, size: .init(width: 480, height: 360), band: .street)
        func lit(_ frame: CityFrameState, _ t: Double) -> Bool {
            let field = CityVoxelFrame(sample: night, frame: frame, time: t, flash: 0, cameraScale: 3, interacting: false)
            renderer.gatherLights(into: field, plan: plan, frame: frame, date: date + t)
            guard let query = field.lightQuery(at: pixel, surfaceZ: z, around: nil) else { return false }
            return field.lights(query, extent: 0, zRange: 0...0).contains { $0.color == CityVoxelFrame.floodlightColor }
        }
        XCTAssertFalse(lit(before, 0))
        XCTAssertFalse(lit(unbuilt, time))
        sim.worldState.field.setWall(tower, 64)
        XCTAssertTrue(lit(sample(time), time))
        sim.worldState.field.setWall(tower, 0)
        XCTAssertFalse(lit(sample(time), time))
    }

    @MainActor func testCarcosaStaysOnDryGpuAndCrashedCpuCourtyards() throws {
        let date = Date(timeIntervalSinceReferenceDate: 47), sample = CityPalette.sample(t: 0.5)
        let base = CityScenario.fixture(.colby, date: date)
        for (name, civic) in [("n7", false), ("n17", true)] {
            let broken = try CityScenario.drainedSnapshot(base, node: name)
            let scape = CityScape.build(snapshot: broken), paths = CitySceneStaticPaths(scape: scape), world = CityWorldSimulation()
            for plot in scape.plots where plot.node.name == name { world.siteLedger.inject(plot.id, down: 43_200) }
            world.reconcile(scape: scape, date: date, reduceMotion: false, observation: .init(snapshot: broken))
            let frame = world.frame(scape: scape, staticPaths: paths, date: date, band: .city, reduceMotion: false, sample: sample)
            let king = try XCTUnwrap(frame.fantasy.yellowKing)
            let plot = try XCTUnwrap(scape.plots.first { $0.id == king.plotID })
            XCTAssertEqual(plot.node.name, name)
            XCTAssertEqual(plot.isCivic, civic)
            XCTAssertTrue(plot.footprint.contains(king.footprint))
            XCTAssertTrue(paths.occupancy.isClear(rect: king.footprint, blockedBy: [.river, .road, .avenue, .intersection, .bridge]))
            let dry = civic ? plot.footprint.cityCenter.citySquare(CityVoxelProps.crashedIslandCourtRadius) : plot.footprint
            let floor = if civic { try XCTUnwrap(frame.sitePoses[plot.id]).deckZ } else { CityScale.plotSlabHeight }
            XCTAssertEqual(king.floor, floor)
            XCTAssertGreaterThan(floor, CanyonTerrain.waterZ)
            for beat in 0..<4 {
                let box = CityVoxelEldritch.theaterModel(beat).worldBox(at: king.court.center, z: floor)
                XCTAssertTrue(dry.contains(box.footprint), "\(name) pose \(beat)")
                XCTAssertEqual(box.minZ, floor)
                let body = CityVoxelEldritch.yellowKingModel(beat).worldBox(at: king.court.throne, z: king.z)
                XCTAssertTrue(dry.contains(body.footprint))
                XCTAssertGreaterThan(body.minZ, king.court.paving)
            }

            let agents = world.agentSystem(scape: scape, staticPaths: paths)
            func cast() -> [CityAgentFrame] { agents.frames.filter { $0.plotID == king.plotID && $0.id.hasPrefix("carcosa-") } }
            let initial = Dictionary(uniqueKeysWithValues: cast().map { ($0.id, CGPoint(x: $0.x, y: $0.y)) })
            XCTAssertEqual(initial.count, 4)
            var bursts = Set<String>(), bows: [String: CGPoint] = [:], roamed = Set<String>()
            // Agent bodies store z as Float; compare against the representable deck boundaries.
            let courtHeights = CGFloat(Float(floor))...CGFloat(Float(king.court.paving))
            for i in 1...45 {
                agents.advance(to: date + Double(i) * 0.2, drivers: .init(), stimuli: frame.directives.hazards, world: frame.directives.world)
                for actor in cast() {
                    let p = CGPoint(x: actor.x, y: actor.y)
                    XCTAssertTrue(dry.contains(p))
                    XCTAssertTrue(courtHeights.contains(actor.z))
                    if actor.state == .mutateBurst {
                        XCTAssertEqual(actor.strain, .pallid)
                        XCTAssertEqual(actor.infectionOrigin, king.plotID)
                        if case let .mutation(_, strain)? = actor.effect { XCTAssertEqual(strain, .pallid) }
                        else { XCTFail("Pallid turn must have a mutation effect") }
                        bursts.insert(actor.id)
                    }
                    if actor.state == .carcosaTrance {
                        XCTAssertEqual(actor.z, king.court.paving, accuracy: CGFloat(Float(king.court.paving).ulp))
                        if let start = initial[actor.id] { XCTAssertGreaterThan(start.cityDistance(p), 1) }
                        bows[actor.id] = p
                    }
                    if let bow = bows[actor.id], actor.state == .shamblePallid, actor.speed > 0, p.cityDistance(bow) > 0.5 { roamed.insert(actor.id) }
                }
                if i == 2 { XCTAssertEqual(bursts.count, 1) }
            }
            XCTAssertEqual(bursts, Set(initial.keys))
            XCTAssertEqual(Set(bows.keys), bursts)
            XCTAssertEqual(roamed, bursts)
            agents.advance(to: date + 10, drivers: .init())
            XCTAssertTrue(cast().isEmpty)
        }
    }

    func testEveryRimTentacleCrestsTheLipThenGripsAndCurlsInland() throws {
        typealias Sculpt = CityVoxelEldritch
        let edge = CGPoint(x: 40, y: 140)
        for (i, lane) in Sculpt.rimTentacleLanes.enumerated() { for beat in 0..<4 {
            let root = Sculpt.rimTentacleRoot(on: edge, lane: lane), variant = i % 3
            var sections: [CityWorldBox] = []
            Sculpt.forEachRimSegment(variant: variant, beat: beat) { section in
                let box = section.worldBox(at: root)
                if box.maxY >= edge.y {
                    XCTAssertLessThan(section.progress, 0.48, "Only the rising root may be outside")
                    if let previous = sections.last { XCTAssertGreaterThanOrEqual(box.minZ, previous.minZ - 0.25) }
                }
                if box.minY <= edge.y && box.maxY >= edge.y {
                    XCTAssertGreaterThan(box.minZ, 1.25, "Even the lowest voxel must clear the rim")
                }
                if section.progress >= 0.55 {
                    XCTAssertLessThan(box.maxY, edge.y - 3)
                    XCTAssertGreaterThanOrEqual(box.minZ, 0)
                }
                sections.append(box)
            }
            let first = try XCTUnwrap(sections.first), end = try XCTUnwrap(sections.last)
            let contact = try XCTUnwrap(sections.first { $0.maxY < edge.y - 5 && $0.minZ <= 0.5 })
            let deepest = try XCTUnwrap(sections.map(\.minY).min())
            XCTAssertGreaterThan(first.minY, edge.y)
            XCTAssertLessThan(first.minZ, 0)
            XCTAssertGreaterThan(end.minZ, contact.minZ + 2, "The planted hook curls back up")
            XCTAssertGreaterThan(end.minY, deepest, "Tip curls back toward the grass grip")
            XCTAssertEqual(sections.reduce(first) { $0.union($1) },
                Sculpt.rimTentacleModel(variant: variant, beat: beat).worldBox(at: root, z: Sculpt.abyssBaseZ))
        } }
    }

    func testSeaGreenLightOnlyReachesIntactInlandEdgeLamps() {
        let rim = CGPoint(x: 50, y: 145)
        let cthulhu = CityFantasyFrame.Cthulhu(site: .init(x: rim.x, y: rim.y + 7), stage: .risen,
                                              rise: 1, clock: 0, reasonText: "", edge: rim)
        XCTAssertTrue(CityPixelLight.Lamp.charged(at: .init(x: rim.x + 10, y: rim.y - 9), rim: cthulhu.energizedRim))
        XCTAssertFalse(CityPixelLight.Lamp.charged(at: .init(x: rim.x, y: rim.y - 35), rim: cthulhu.energizedRim))
        XCTAssertFalse(CityPixelLight.Lamp.charged(at: .init(x: rim.x, y: rim.y + 2), rim: cthulhu.energizedRim))
        func hasGreenGlass(_ lamp: CityVoxelStack) -> Bool {
            lamp.rasterize().pixels.contains { $0.alpha != 0 && $0.color == CityVoxelProps.abyssLampColor && $0.emission > 0 }
        }
        XCTAssertTrue(hasGreenGlass(CityVoxelProps.lantern(emission: 200, abyssal: true)))
        XCTAssertFalse(hasGreenGlass(CityVoxelProps.lantern(emission: 200)))
        XCTAssertFalse(hasGreenGlass(CityVoxelProps.lantern(emission: 0, blackedOut: true, abyssal: true)))
    }

    @MainActor func testPallidMaskAndAbyssalCombatEyesSurviveIntoShamble() throws {
        let date = Date(timeIntervalSinceReferenceDate: 60), sample = CityPalette.sample(t: 0.5)
        let scape = CityScape.build(snapshot: CityScenario.fixture(.demo, date: date)), world = CityWorldSimulation()
        let paths = CitySceneStaticPaths(scape: scape)
        world.reconcile(scape: scape, date: date, reduceMotion: true)
        let frame = world.frame(scape: scape, staticPaths: paths, date: date, band: .city, reduceMotion: true, sample: sample)
        let field = CityVoxelFrame(sample: sample, frame: frame, time: 0, flash: 0, cameraScale: 1, interacting: false)
        var state = WorldState(field: .init(scape: scape, paths: paths))
        let plot = try XCTUnwrap(scape.plots.first { !$0.isCivic }), p = plot.footprint.cityCenter
        let ordinal = try XCTUnwrap(state.field.ordinal[plot.id])
        state.seedZone(plot.id, strength: 0.5, strain: .abyssal)
        state.motion.spawn(.zombie, ordinal, .init(Float(p.x), Float(p.y), 0))
        state.motion.spawn(.zombie, 0, .init(Float(p.x), Float(p.y), 0))
        let figures = CityAgentSystem.figures(world: state.snapshot(), alpha: 0)
        XCTAssertEqual(figures.map(\.strain), [.abyssal, .outbreak])
        func shows(_ pigment: UInt32, _ actor: CityVoxelActors) -> Bool {
            actor.build().rasterize().pixels.contains { $0.alpha != 0 && $0.color == pigment && $0.emission > 0 }
        }
        for pose in [AgentState.shamblePallid, .carcosaTrance] {
            XCTAssertTrue(shows(0xE7DAB4, CityVoxelActors(role: .visitor, state: pose, angle: 0, seed: 0, phase: 0,
                                                        field: field, reduceMotion: true, strain: .pallid)))
        }
        XCTAssertTrue(shows(0xB5FFD5, CityVoxelActors(agent: figures[0], field: field, reduceMotion: true)))
        XCTAssertFalse(shows(0xB5FFD5, CityVoxelActors(agent: figures[1], field: field, reduceMotion: true)))
    }

    func testRealUtilityWorkerWorksFacingItsTargetCell() throws {
        var state = WorldState(field: .init(w: 8, h: 6))
        state.motion.spawn(.worker, 0, .init(3, 4, 0))
        state.motion.bodies[0].target = 20
        state.motion.bodies[0].aim = .init(3, 5, 0)
        state.motion.bodies[0].v = .init(1, 0, 0)
        let walking = try XCTUnwrap(CityAgentSystem.figures(world: state.snapshot(), alpha: 0).first)
        XCTAssertEqual(walking.state, .walk)
        state.motion.bodies[0].v = .zero
        let worker = try XCTUnwrap(CityAgentSystem.figures(world: state.snapshot(), alpha: 0).first)
        XCTAssertEqual(worker.id, walking.id)
        XCTAssertEqual(worker.duty, .utility)
        XCTAssertEqual(worker.state, .workRepair)
        XCTAssertEqual(worker.heading, .sw)
        XCTAssertEqual(worker.aim?.cityFoot, .init(x: 3, y: 5))
        XCTAssertNil(worker.partnerID)
    }

    func testFiremanWalksWhileAimingAndTiltsDuringKnockback() throws {
        var state = WorldState(field: .init(w: 8, h: 6))
        state.motion.spawn(.fireman, 0, .init(3, 4, 0))
        state.motion.bodies[0].aim = .init(5, 4, 0)
        state.motion.bodies[0].v = .init(1, 0, 0)
        func figure() throws -> CityAgentFrame { try XCTUnwrap(CityAgentSystem.figures(world: state.snapshot(), alpha: 0).first) }
        XCTAssertEqual(try figure().state, .walk)
        XCTAssertEqual(try figure().aim?.cityFoot, .init(x: 5, y: 4))
        state.motion.bodies[0].v = .zero
        XCTAssertEqual(try figure().state, .work)
        state.motion.bodies[0].surface = .air
        let flying = try figure()
        XCTAssertTrue(flying.afloat)
        XCTAssertEqual(flying.tilt, 35)
        XCTAssertNil(flying.aim)
    }

    func testMantlingZombieFacesTheLipWithoutWallDepthCut() throws {
        var state = WorldState(field: .init(w: 8, h: 6))
        state.motion.spawn(.zombie, 0, .init(3, 4, 5))
        state.motion.bodies[0].surface = .mantle
        state.motion.bodies[0].face = 1
        let figure = try XCTUnwrap(CityAgentSystem.figures(world: state.snapshot(), alpha: 0.5).first)
        XCTAssertEqual(figure.state, .climb)
        XCTAssertEqual(figure.heading, .ne)
        XCTAssertNil(figure.wallFace)
    }
}
