import CoreGraphics
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityScaffoldWorkerTests: XCTestCase {
    private let origin = CGPoint(x: 12, y: -4)

    private func design(slot: Int = 0) throws -> CityVoxelBuildings.Design {
        let plot = try XCTUnwrap(CityDioramaFixture.scape.plots.first { !$0.isCivic && !$0.buildings.isEmpty })
        return CityVoxelBuildings.Design(plot: plot, building: plot.buildings[0], slot: slot)
    }

    func testActiveShellAndKickoffHaveDeterministicDeckCrews() throws {
        let design = try design()
        for (state, complete, era) in [
            (CityVoxelBuildings.State.building, false, CityRuntimeEra.idle),
            (.allocated, true, .kickoff),
        ] {
            let site = try XCTUnwrap(CityVoxelBuildings.scaffold(for: design, state: state, height: design.height,
                                                               complete: complete, era: era))
            let crew = CityRenderer.scaffoldWorkerPlacements(for: site, origin: origin, lift: nil)
            XCTAssertTrue((1...2).contains(crew.count))
            XCTAssertEqual(crew, CityRenderer.scaffoldWorkerPlacements(for: site, origin: origin, lift: nil))
            let deck = site.worldRect(origin: origin, site.deckX, site.deckY, site.deckWidth, site.deckFront - site.deckY)
            for worker in crew {
                let point = CGPoint(x: worker.foot.x, y: worker.foot.y)
                XCTAssertTrue(deck.insetBy(dx: CityScale.world(3), dy: CityScale.world(3)).contains(point))
                XCTAssertEqual(worker.foot.z, CityScale.world(CityScale.plotSlabHeightTexels + site.workDeckTop))
                XCTAssertFalse(worker.onLift)
            }
        }
    }

    func testBuildingAddsOneWorkerWhoMovesWithLiftAndPinsUnderReducedMotion() throws {
        let design = try design()
        let site = try XCTUnwrap(CityVoxelBuildings.scaffold(for: design, state: .building, height: design.height,
                                                           complete: true, era: .idle))
        func lift(at time: TimeInterval, reduceMotion: Bool = false, working: Bool = true) -> CityRenderer.ScaffoldLift? {
            CityRenderer.scaffoldLift(for: site, origin: origin, time: time, reduceMotion: reduceMotion, working: working)
        }
        let first = try XCTUnwrap(lift(at: 1))
        let second = try XCTUnwrap(lift(at: 3))
        let crew = CityRenderer.scaffoldWorkerPlacements(for: site, origin: origin, lift: first)
        let later = CityRenderer.scaffoldWorkerPlacements(for: site, origin: origin, lift: second)
        XCTAssertEqual(crew.filter(\.onLift).map(\.foot), [first.foot])
        XCTAssertEqual(crew.first?.foot, first.foot, "with a single spare crew member, the operator must ride")
        XCTAssertEqual(later.filter(\.onLift).map(\.foot), [second.foot])
        XCTAssertEqual(crew.filter { !$0.onLift }, later.filter { !$0.onLift })
        XCTAssertNotEqual(first.top, second.top)
        XCTAssertEqual(lift(at: 1, reduceMotion: true), lift(at: 3, reduceMotion: true))
        let parked = try XCTUnwrap(lift(at: 1, working: false))
        XCTAssertEqual(parked, lift(at: 3, working: false))
        XCTAssertLessThan(parked.top, max(first.top, second.top))
        for pose in [first, second, parked] {
            XCTAssertEqual(pose.deckTexels + pose.cableHeight, site.hoistBeamBottom)
            XCTAssertGreaterThanOrEqual(pose.cableHeight, CityScale.humanHeightTexels)
            var rig = CityVoxelProps.scaffoldCradle(width: pose.width, depth: pose.depth)
            let extra = pose.cableHeight - CityVoxelProps.hoistHeadroom
            if extra > 0 {
                let cables = CityVoxelProps.scaffoldCables(width: pose.width, height: extra)
                rig.add(cables, at: SIMD3(0, 0, Float(CityVoxelProps.hoistHeadroom)), reversed: false)
            }
            let visible = rig.rasterize().pixels.filter { $0.alpha != 0 }
            let top = try XCTUnwrap(visible.map(\.z).max())
            XCTAssertEqual(top, Float(pose.cableHeight), accuracy: 0.01)
            XCTAssertTrue(visible.contains { $0.material == .wood && $0.z == 0 })
            XCTAssertTrue(visible.allSatisfy { $0.emission == 0 }, "work lights should shade the rig; it isn't emissive")
        }
    }

    func testHoistCablesRunStraightAboveTheHelmetAndWorkerIsInsideTheRail() throws {
        let sample = CityPalette.sample(t: 0.5)
        let frame = CityWorldSimulation().frame(scape: CityDioramaFixture.scape, staticPaths: CityDioramaFixture.paths,
                                                date: Date(timeIntervalSince1970: 1_700_000_000),
                                                band: .street, reduceMotion: true, sample: sample)
        let field = CityVoxelFrame(sample: sample, frame: frame, time: 0, flash: 0,
                                   cameraScale: 2, interacting: false)
        let worker = CityVoxelActors(role: .worker, state: .idle, angle: 0, seed: 0, phase: 0,
                                     field: field, reduceMotion: true).build()
        let car = CityVoxelProps.scaffoldCradle(width: 18, depth: 12, rider: worker)
        for angle in [0, 4] {
            let pixels = car.rasterize(angle: angle).pixels.filter { $0.alpha != 0 }
            XCTAssertTrue(pixels.contains { $0.color == 0xFFC93A }, "helmet must clear the frame")
            XCTAssertTrue(pixels.contains { $0.color == 0xFF8F2B }, "vest must show above the rail")
            XCTAssertTrue(pixels.contains { $0.material == .metal && $0.z == 12 }, "missing waist rail")
            let cables = CityVoxelProps.scaffoldCables(width: 18, height: 90).rasterize(angle: angle)
            func columns(_ row: Int) -> [Int] {
                (0..<cables.width).filter { cables.pixels[row * cables.width + $0].alpha > 0 }
            }
            let middle = columns(cables.height / 2)
            XCTAssertFalse(middle.isEmpty)
            XCTAssertTrue(zip(middle, middle.dropFirst()).contains { $1 - $0 > 8 }, "two separated suspension lines")
            for row in (cables.height / 3)..<(cables.height * 2 / 3) {
                XCTAssertEqual(columns(row), middle, "suspension cable drifted at angle \(angle)")
            }
        }
    }

    func testSettledThrivingTiersAndClosedSitesDoNotKeepScaffolds() throws {
        let design = try design()
        let thriving = CityRuntimeEra(elapsedSeconds: 4 * 3_600 + 1_800)
        for complete in [false, true] {
            for (state, era) in [
                (CityVoxelBuildings.State.allocated, thriving), (.free, .idle), (.drained, .kickoff), (.unknown, .kickoff)
            ] {
                let site = CityVoxelBuildings.scaffold(for: design, state: state, height: design.height, complete: complete, era: era)
                XCTAssertNil(site)
                XCTAssertTrue(CityRenderer.scaffoldWorkerPlacements(for: site, origin: origin, lift: nil).isEmpty)
            }
        }
    }

    func testBarricadeBeaconChangesEmissionWithoutChangingTheMesh() throws {
        let bright = CityVoxelProps.hazardBarricade(beaconOn: true).rasterize()
        let dim = CityVoxelProps.hazardBarricade(beaconOn: false).rasterize()
        let opaque = bright.pixels.filter { $0.alpha > 0 }
        let lamp = opaque.filter { $0.emission > 0 }
        XCTAssertTrue(lamp.allSatisfy { $0.material == .glass })
        XCTAssertEqual(try XCTUnwrap(lamp.map(\.z).max()), Float(CityScale.humanHeightTexels), accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(lamp.map(\.emission).max()), 255)
        XCTAssertLessThan(try XCTUnwrap(dim.pixels.map(\.emission).max()), 100)
        XCTAssertEqual(bright.anchor, dim.anchor)
        XCTAssertEqual(bright.pixels.map(\.alpha), dim.pixels.map(\.alpha))
    }

    func testScaffoldWorkLampFollowsWorldPolicy() throws {
        let design = try design()
        let site = try XCTUnwrap(CityVoxelBuildings.scaffold(for: design, state: .building, height: design.height,
                                                           complete: true, era: .idle))
        let day = CityWorldPolicy(night: 0, weatherTier: .calm, storm: false, wind: 0)
        let night = CityWorldPolicy(night: 1, weatherTier: .calm, storm: false, wind: 0)
        let storm = CityWorldPolicy(night: 0, weatherTier: .storm, storm: true, wind: 1)
        XCTAssertNil(CityRenderer.scaffoldWorkLight(for: site, policy: day))
        let light = try XCTUnwrap(CityRenderer.scaffoldWorkLight(for: site, policy: night))
        XCTAssertEqual(light.position.z, Float(CityScale.plotSlabHeightTexels + site.lamp.z))
        XCTAssertEqual(light, CityRenderer.scaffoldWorkLight(for: site, policy: storm))
        XCTAssertNil(CityRenderer.scaffoldWorkLight(for: site, policy: night, brownout: true))
    }

    func testWorkSitesKeepFeetInsideTheirPlotAndClearOfOtherBuildings() throws {
        let colby = CityScape.build(snapshot: CityRenderHarness.colbySnapshot(date: .init(timeIntervalSinceReferenceDate: 700_000_000)))
        for scape in [CityDioramaFixture.scape, colby] {
            for plot in scape.plots where !plot.isCivic {
                let slab = CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d)
                let buildings = plot.buildings.map { CGRect(x: plot.x + $0.ox, y: plot.y + $0.oy, width: $0.bw, height: $0.bd) }
                for (slot, building) in plot.buildings.enumerated() {
                    let design = CityVoxelBuildings.Design(plot: plot, building: building, slot: slot)
                    let origin = CityVoxelBuildings.origin(plot: plot, building: building)
                    let site = try XCTUnwrap(CityVoxelBuildings.scaffold(for: design, state: .building, height: design.height,
                                                                       complete: true, era: .idle))
                    let lift = CityRenderer.scaffoldLift(for: site, origin: origin, time: 0, reduceMotion: true)
                    let size = CityScale.humanShoulder
                    for worker in CityRenderer.scaffoldWorkerPlacements(for: site, origin: origin, lift: lift) {
                        let rect = CGRect(x: worker.foot.x - size / 2, y: worker.foot.y - size / 2, width: size, height: size)
                        XCTAssertTrue(slab.contains(rect), "\(plot.id) slot \(slot) crew left their slab (lift=\(worker.onLift))")
                        XCTAssertFalse(buildings.contains { $0.intersects(rect) }, "\(plot.id) slot \(slot) crew clips a building (lift=\(worker.onLift))")
                    }
                }
            }
        }
    }
}
