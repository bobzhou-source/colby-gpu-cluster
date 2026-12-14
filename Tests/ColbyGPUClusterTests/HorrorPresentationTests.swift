import CoreGraphics
import Foundation
import XCTest
@testable import ColbyGPUCluster

final class HorrorPresentationTests: XCTestCase {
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
                agents.advance(to: date + Double(i) * 0.2, drivers: .init(), hazards: frame.directives.hazards)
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
