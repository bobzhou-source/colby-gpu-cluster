import CoreGraphics
import Foundation
import XCTest
@testable import ColbyGPUCluster

final class HorrorPresentationTests: XCTestCase {
    func testShamblersPursueTheNearestFleeingCitizenOrStoppedCarInsideTheOutbreak() throws {
        var field = WorldField(w: 12, h: 1)
        for i in 0...9 { field.infection[i] = 200 }
        func citizen(_ id: String, _ cell: Int, _ state: AgentState) -> CityAgentFrame {
            .init(id: id, archetype: .visitor, state: state, heading: .se, x: field.center(cell).x, y: 1, z: 0,
                  accentHue: 0, appearanceSeed: 0, reasonText: "", carriesLantern: false, emote: nil, plotID: nil,
                  animationPhase: 0, speed: 2, partnerID: nil, seatedCamper: false, pendingJobID: nil)
        }
        var car = CityVehicle(id: "taxi", x: field.center(5).x, y: 1, kind: .ambient(direction: .init(dx: 1, dy: 0), forward: true, brightness: 1))
        let people = [citizen("walking", 3, .walk), citizen("running", 7, .sprintPanic)]
        func target(in perimeter: CGRect = .init(x: 0, y: 0, width: 20, height: 2)) -> (id: String, point: CGPoint)? {
            let cars = CityVehicleFrame(assets: [:], commuteByPlotID: [:], queue: [], ambient: [car], ferry: car, recentDropoffs: [], repairDeployments: [:])
            let start = field.center(2), stimuli = StimulusField([.init(kind: .outbreak, center: field.center(6), radius: 20)], field: field)
            return CityAgentSystem.zombieTarget(from: start, citizens: people, cars: cars, field: field, perimeter: perimeter) {
                stimuli.canTraverse(from: start, to: $0, infected: true)
            }
        }
        XCTAssertEqual(target()?.id, "running")
        car.braking = true
        let braking = try XCTUnwrap(target())
        XCTAssertEqual(braking.id, "taxi")
        XCTAssertFalse(car.groundFootprint.contains(braking.point))
        car.braking = false
        car.parked = true
        XCTAssertEqual(target()?.id, "taxi")
        XCTAssertNil(target(in: CGRect(x: 0, y: 0, width: 10, height: 2)), "Infected cells beyond the origin perimeter are never pursuit targets")
        field.seal([4], true)
        XCTAssertNil(target(), "A cordon blocks even an infected route")
        field.seal([4], false)
        field.infection[5] = 0
        XCTAssertNil(target(), "A gap in the infected pavement breaks pursuit")
        field.infection[5] = 200
        field.depositRubble(4, 160)
        XCTAssertNil(target(), "A blocked lane cannot be crossed to reach either target")
    }

    func testShamblerTakesAnOpenEdgeAroundBlockedCorners() throws {
        var field = WorldField(w: 4, h: 3)
        for i in 0..<12 { field.infection[i] = 200 }
        field.seal([1, 5], true)
        let car = CityVehicle(id: "ferry", x: 0, y: 0, kind: .ambient(direction: .init(dx: 1, dy: 0), forward: true, brightness: 1))
        let traffic = CityVehicleFrame(assets: [:], commuteByPlotID: [:], queue: [], ambient: [], ferry: car, recentDropoffs: [], repairDeployments: [:])
        let runner = CityAgentFrame(id: "runner", archetype: .visitor, state: .sprintPanic, heading: .se, x: 5, y: 1, z: 0,
            accentHue: 0, appearanceSeed: 1, reasonText: "", carriesLantern: false, emote: nil, plotID: nil,
            animationPhase: 0, speed: 3, partnerID: nil, seatedCamper: false, pendingJobID: nil)
        var point = field.center(0)
        for expected in [4, 8, 9, 10, 6, 2] {
            let step = try XCTUnwrap(CityAgentSystem.zombieTarget(from: point, citizens: [runner], cars: traffic,
                field: field, perimeter: CGRect(x: 0, y: 0, width: 8, height: 6)) { _ in true })
            XCTAssertEqual(field.index(step.point), expected)
            point = step.point
        }
    }

    @MainActor func testWalkingPoseTracksGroundDistanceAcrossFramesAndStops() throws {
        let date = Date(timeIntervalSince1970: 1_788_998_400), snapshot = CityRenderHarness.colbySnapshot(date: date)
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
        for k in 0...12 {
            agents.advance(to: date + Double(k) / 20, drivers: .init())
            for a in agents.frames where a.id.hasPrefix("stroller-") { positions[a.id, default: []].append(a) }
        }
        let walker = try XCTUnwrap(start.first { a in
            guard let end = positions[a.id]?.last else { return false }
            return hypot(a.x - end.x, a.y - end.y) > 1.12 && positions[a.id]?.allSatisfy { $0.state == .walk } == true
        })
        let samples = try XCTUnwrap(positions[walker.id])
        var poses = Set<Int>()
        for (k, a) in samples.enumerated() {
            let distance = hypot(a.x - walker.x, a.y - walker.y)
            XCTAssertEqual(a.travelled - walker.travelled, distance, accuracy: 0.02)
            let pose = beat(a, Double(k) * 7)
            XCTAssertEqual(pose, Int(a.travelled / 0.21) & 3)
            poses.insert(pose)
        }
        XCTAssertEqual(poses.count, 4)
        let stopped = CityAgentFrame(id: walker.id, archetype: walker.archetype, state: .walk, heading: walker.heading,
            x: walker.x, y: walker.y, z: 0, accentHue: 0, appearanceSeed: 0, reasonText: "", carriesLantern: false,
            emote: nil, plotID: nil, animationPhase: 0, speed: 0, partnerID: nil, seatedCamper: false, pendingJobID: nil)
        XCTAssertEqual(Set((0...12).map { beat(stopped, Double($0) / 10) }).count, 1)
    }

    @MainActor func testAnExistingPedestrianRunsFromAStimulusWithoutChangingTheRoster() throws {
        let date = Date(timeIntervalSince1970: 1_788_998_400)
        let scape = CityScape.build(snapshot: CityRenderHarness.colbySnapshot(date: date)), paths = CitySceneStaticPaths(scape: scape)
        let world = CityWorldSimulation(), agents = world.agentSystem(scape: scape, staticPaths: paths)
        let graph = agents.navGraph
        let start = try XCTUnwrap(graph.nodes.first { n in
            n.kind == .sidewalk && graph.neighbors[n.id].contains {
                graph.nodes[$0].kind == .sidewalk && graph.nodes[$0].point.cityDistance(n.point) > 2
            }
        })
        let resident = CityActivityCitizen(id: "resident", role: .visitor, slot: 0,
            pose: .init(kind: .cafe, foot: .init(x: start.x, y: start.y, z: start.z), state: .sit, reason: "On a café break"))
        let policy = CityWorldPolicy(night: 0, weatherTier: .calm, storm: false, wind: 0)
        agents.advance(to: date, drivers: .init(), policy: policy, activityCitizens: [resident])
        let people = Set(agents.frames.map(\.id))
        XCTAssertTrue(people.contains(resident.id))
        let stimuli = StimulusField([.init(kind: .wreck, center: start.point, radius: 1)])
        agents.advance(to: date, drivers: .init(), stimuli: stimuli, policy: policy)
        let runner = try XCTUnwrap(agents.frames.first { $0.id == resident.id })
        XCTAssertEqual(runner.state, .sprintPanic)
        XCTAssertEqual(runner.reasonText, StimulusField.Threat.wreck.reason)
        XCTAssertEqual(Set(agents.frames.map(\.id)), people)
        agents.advance(to: date + 0.65, drivers: .init(), stimuli: stimuli, policy: policy)
        let safe = try XCTUnwrap(agents.frames.first { $0.id == resident.id })
        XCTAssertGreaterThan(CGPoint(x: safe.x, y: safe.y).cityDistance(start.point), 1)
        XCTAssertNil(stimuli.threat(at: .init(x: safe.x, y: safe.y)))
    }

    @MainActor func testVacantDistrictCanGatherAndDisperseCrashOnlookersWithoutTeleporting() throws {
        let date = Date(timeIntervalSince1970: 1_788_998_400)
        let city = CityScape.build(snapshot: CityRenderHarness.colbySnapshot(date: date))
        let paths = CitySceneStaticPaths(scape: city)
        let agents = CityWorldSimulation().agentSystem(scape: city, staticPaths: paths)
        let vacant = Set(city.plots.map(\.id)), drivers = CityAgentDrivers(liveMemory: 1)
        func step(_ t: Double, _ hazards: StimulusField = .init()) {
            agents.advance(to: date + t, drivers: drivers, stimuli: hazards, vacantPlots: vacant)
        }
        func positions() -> [String: CGPoint] {
            Dictionary(uniqueKeysWithValues: agents.frames.map { ($0.id, CGPoint(x: $0.x, y: $0.y)) })
        }
        step(0)
        let before = positions()
        XCTAssertEqual(before.keys.count(where: { $0.hasPrefix("stroller-") }), 12)
        XCTAssertEqual(before.keys.count(where: { $0.hasPrefix("dogwalker-") }), 4)
        XCTAssertEqual(before.keys.count(where: { $0.hasPrefix("researcher-") }), 8)
        let streets = before.filter { $0.key.hasPrefix("stroller-") }.values
        let roads = city.roadNetwork.segments.filter { $0.isArterial && $0.a.cityDistance($0.b) >= 28 }
        let point = try XCTUnwrap(roads.map { $0.a.cityMid($0.b) }.min { a, b in
            streets.map { $0.cityDistance(a) }.sorted().prefix(4).reduce(0, +)
                < streets.map { $0.cityDistance(b) }.sorted().prefix(4).reduce(0, +)
        })
        let hazards = StimulusField([.init(kind: .wreck, center: point, radius: 8)])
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

    @MainActor func testCheckpointFloodlightsAppearAtHolding() throws {
        let date = Date(timeIntervalSinceReferenceDate: 47), snapshot = CityRenderHarness.colbySnapshot(date: date)
        let city = CityScape.build(snapshot: snapshot), paths = CitySceneStaticPaths(scape: city), sim = CityWorldSimulation()
        let night = CityPalette.sample(t: 0), renderer = CityRenderer(scape: city, staticPaths: paths, reduceMotion: false)
        sim.reconcile(scape: city, date: date, reduceMotion: false, observation: .init(snapshot: snapshot))
        func sample(_ t: Double) -> CityFrameState {
            sim.frame(scape: city, staticPaths: paths, date: date + t, band: .street, reduceMotion: false, sample: night, fantasyShowcase: .zombies)
        }
        _ = sample(0)
        let before = sample(0.25), held = sample(40), world = held.directives.world
        let host = try XCTUnwrap(world.containments.first { $0.value.phase == .holding && $0.value.strength > 0 }?.key)
        let ring = try XCTUnwrap(world.field.perimeters[host])
        let horde = held.agents.filter { $0.infectionOrigin == host && $0.state == .shambleZombie && !$0.shelteredIndoors && $0.opacity > 0 }
        XCTAssertGreaterThanOrEqual(horde.count, 8)
        XCTAssertLessThanOrEqual(horde.count, 14)
        XCTAssertTrue(horde.allSatisfy { ring.contains(CGPoint(x: $0.x, y: $0.y)) })
        XCTAssertGreaterThanOrEqual(held.agents.filter { $0.duty == .military && $0.plotID == host }.count, 4)
        let tower = try XCTUnwrap(world.containments[host]?.towers.first)
        let apron = try XCTUnwrap(world.field.ordinal[host])
        let point = world.field.center(tower), z = world.surfaceZ(ordinal: apron) + CityVoxelFrame.floodlightHeight
        XCTAssertTrue(ring.contains(point))
        let pixel = IsoProjection.project(point.x, point.y, z)
        let camera = CityCamera(scale: 3, translation: .init(width: 240 - pixel.x * 3, height: 180 - pixel.y * 3))
        let plan = CityRenderPlan(scape: city, staticPaths: paths, camera: camera, size: .init(width: 480, height: 360), band: .street)
        func lit(_ frame: CityFrameState, _ t: Double) -> Bool {
            let field = CityVoxelFrame(sample: night, frame: frame, time: t, flash: 0, cameraScale: 3, interacting: false)
            renderer.gatherLights(into: field, plan: plan, band: .street, chasm: renderer.worksChasmBounds(), frame: frame, date: date + t)
            guard let query = field.lightQuery(at: pixel, surfaceZ: z, around: nil) else { return false }
            return field.lights(query, extent: 0, zRange: 0...0).contains { $0.color == CityVoxelFrame.floodlightColor }
        }
        XCTAssertFalse(lit(before, 0.25))
        XCTAssertTrue(lit(held, 40))
    }

    @MainActor func testCarcosaStaysOnDryGpuAndCrashedCpuCourtyards() throws {
        let date = Date(timeIntervalSinceReferenceDate: 47), sample = CityPalette.sample(t: 0.5)
        let base = CityRenderHarness.colbySnapshot(date: date)
        for (name, civic) in [("n7", false), ("n17", true)] {
            let broken = try CityRenderHarness.drainedSnapshot(base, node: name)
            let scape = CityScape.build(snapshot: broken), paths = CitySceneStaticPaths(scape: scape), world = CityWorldSimulation()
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
            for i in 1...45 {
                agents.advance(to: date + Double(i) * 0.2, drivers: .init(), stimuli: frame.directives.hazards, world: frame.directives.world)
                for actor in cast() {
                    let p = CGPoint(x: actor.x, y: actor.y)
                    XCTAssertTrue(dry.contains(p))
                    XCTAssertTrue((floor...king.court.paving).contains(actor.z))
                    if actor.state == .mutateBurst { bursts.insert(actor.id) }
                    if actor.state == .carcosaTrance {
                        XCTAssertEqual(actor.z, king.court.paving)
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
        XCTAssertTrue(cthulhu.chargesLamp(at: .init(x: rim.x + 10, y: rim.y - 9)))
        XCTAssertFalse(cthulhu.chargesLamp(at: .init(x: rim.x, y: rim.y - 35)))
        XCTAssertFalse(cthulhu.chargesLamp(at: .init(x: rim.x, y: rim.y + 2)))
        func hasGreenGlass(_ lamp: CityVoxelStack) -> Bool {
            lamp.rasterize().pixels.contains { $0.alpha != 0 && $0.color == CityVoxelProps.abyssLampColor && $0.emission > 0 }
        }
        XCTAssertTrue(hasGreenGlass(CityVoxelProps.lantern(emission: 200, abyssal: true)))
        XCTAssertFalse(hasGreenGlass(CityVoxelProps.lantern(emission: 200)))
        XCTAssertFalse(hasGreenGlass(CityVoxelProps.lantern(emission: 0, blackedOut: true, abyssal: true)))
    }

    @MainActor func testPallidMaskAndAbyssalEyesSurviveIntoShamble() {
        let date = Date(timeIntervalSinceReferenceDate: 60), sample = CityPalette.sample(t: 0.5)
        let scape = CityScape.build(snapshot: CityRenderHarness.demoSnapshot(date: date)), world = CityWorldSimulation()
        world.reconcile(scape: scape, date: date, reduceMotion: true)
        let frame = world.frame(scape: scape, staticPaths: CitySceneStaticPaths(scape: scape), date: date, band: .city,
                                reduceMotion: true, sample: sample)
        let field = CityVoxelFrame(sample: sample, frame: frame, time: 0, flash: 0, cameraScale: 1, interacting: false)
        func shows(_ pigment: UInt32, state: AgentState, strain: CityMutationStrain) -> Bool {
            let actor = CityVoxelActors(role: .visitor, state: state, angle: 0, seed: 0, phase: 0,
                                        field: field, reduceMotion: true, strain: strain)
            return actor.build().rasterize().pixels.contains { $0.alpha != 0 && $0.color == pigment && $0.emission > 0 }
        }
        XCTAssertTrue(shows(0xE7DAB4, state: .shamblePallid, strain: .pallid))
        XCTAssertTrue(shows(0xE7DAB4, state: .carcosaTrance, strain: .pallid))
        XCTAssertTrue(shows(0xB5FFD5, state: .shambleZombie, strain: .abyssal))
        XCTAssertFalse(shows(0xB5FFD5, state: .shambleZombie, strain: .outbreak))
    }
}
