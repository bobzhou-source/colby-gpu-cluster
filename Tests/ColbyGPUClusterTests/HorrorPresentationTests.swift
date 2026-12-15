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
        let tower = try XCTUnwrap(world.containments.values.first { $0.phase == .holding }?.towers.first)
        let point = world.field.center(tower), z = world.surfaceZ(ordinal: world.field.plot[tower]) + CityVoxelFrame.floodlightHeight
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
