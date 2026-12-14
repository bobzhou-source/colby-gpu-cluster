import CoreGraphics
import Foundation
import XCTest
@testable import ColbyGPUCluster

final class HorrorPresentationTests: XCTestCase {
    func testCarcosaAudienceTransformsInStaggeredBurstsAfterFault() {
        var signals = CityMythicSignals()
        signals.faults = [.init(kind: .down, plotID: "frontage", label: "n7 down")]
        let began = Date(timeIntervalSinceReferenceDate: 47)
        let event = StampedWorldEvent(event: .nodeStateChanged(plotID: "frontage", from: .idle, to: .drain, stateLabel: "down"), date: began)
        let sampled = began.addingTimeInterval(1.15)
        let onset = signals.applying(events: [event], date: sampled).faults.first?.at
        XCTAssertEqual(onset, began)
        let elapsed = sampled.timeIntervalSince(onset ?? sampled)
        let near = CityRenderer.carcosaAudiencePose(elapsed: elapsed, index: 0)
        XCTAssertEqual(near.state, .mutateBurst)
        XCTAssertGreaterThan(near.burst ?? 0, 0)
        XCTAssertEqual(CityRenderer.carcosaAudiencePose(elapsed: elapsed, index: 1).state, .carcosaTrance)
        XCTAssertEqual(CityRenderer.carcosaAudiencePose(elapsed: elapsed + 5, index: 3).state, .shamblePallid)
    }

    func testRimTentaclesRootBelowSlabAndCreepPastLip() {
        let edge = CGPoint(x: 40, y: 140), root = CGPoint(x: edge.x, y: edge.y + 7)
        for variant in 0..<3 { for beat in 0..<4 {
            let limb = CityVoxelEldritch.rimTentacleModel(variant: variant, beat: beat)
            let box = limb.worldBox(at: root, z: CityVoxelEldritch.abyssBaseZ)
            XCTAssertGreaterThan(box.maxY, edge.y + 6)
            XCTAssertLessThan(box.minY, edge.y - 5)
            XCTAssertLessThan(box.minZ, 0)
            XCTAssertGreaterThan(box.maxZ, 3)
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
        XCTAssertTrue(shows(0xB5FFD5, state: .shambleZombie, strain: .abyssal))
        XCTAssertFalse(shows(0xB5FFD5, state: .shambleZombie, strain: .outbreak))
    }
}
