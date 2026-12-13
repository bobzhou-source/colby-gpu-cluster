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

    func testIncompleteShellKickoffAndRepairHaveDeterministicDeckCrews() throws {
        let design = try design()
        for (state, complete, era) in [
            (CityVoxelBuildings.State.building, false, CityRuntimeEra.idle),
            (.allocated, true, .kickoff),
            (.drained, true, .idle),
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
                XCTAssertEqual(worker.foot.z, CityWhimsy.plotSlabHeight + CityScale.world(site.workDeckTop))
                XCTAssertFalse(worker.onLift)
            }
        }
    }

    func testBuildingAddsOneWorkerWhoMovesWithLiftAndPinsUnderReducedMotion() throws {
        let design = try design()
        let site = try XCTUnwrap(CityVoxelBuildings.scaffold(for: design, state: .building, height: design.height,
                                                           complete: true, era: .idle))
        func lift(at time: TimeInterval, reduceMotion: Bool = false) -> CityRenderer.ScaffoldLift? {
            CityRenderer.scaffoldLift(for: site, origin: origin, time: time, reduceMotion: reduceMotion)
        }
        let first = try XCTUnwrap(lift(at: 1))
        let second = try XCTUnwrap(lift(at: 3))
        let crew = CityRenderer.scaffoldWorkerPlacements(for: site, origin: origin, lift: first)
        let later = CityRenderer.scaffoldWorkerPlacements(for: site, origin: origin, lift: second)
        XCTAssertEqual(crew.filter(\.onLift).map(\.foot), [first.foot])
        XCTAssertEqual(later.filter(\.onLift).map(\.foot), [second.foot])
        XCTAssertEqual(crew.filter { !$0.onLift }, later.filter { !$0.onLift })
        XCTAssertNotEqual(first.top, second.top)
        XCTAssertEqual(lift(at: 1, reduceMotion: true), lift(at: 3, reduceMotion: true))
        let repair = try XCTUnwrap(CityVoxelBuildings.scaffold(for: design, state: .drained, height: design.height,
                                                             complete: true, era: .idle))
        XCTAssertNil(CityRenderer.scaffoldLift(for: repair, origin: origin, time: 1, reduceMotion: false))
    }

    func testNoScaffoldHasNoWorkers() throws {
        let design = try design(slot: 1)
        for (state, era) in [(CityVoxelBuildings.State.free, CityRuntimeEra.idle), (.drained, .kickoff), (.unknown, .kickoff)] {
            let site = CityVoxelBuildings.scaffold(for: design, state: state, height: design.height, complete: true, era: era)
            XCTAssertTrue(CityRenderer.scaffoldWorkerPlacements(for: site, origin: origin, lift: nil).isEmpty)
        }
    }

    func testScaffoldWorkLampFollowsWorldPolicy() throws {
        let design = try design()
        let site = try XCTUnwrap(CityVoxelBuildings.scaffold(for: design, state: .drained, height: design.height,
                                                           complete: true, era: .idle))
        let day = CityWorldPolicy(night: 0, weatherTier: .calm, storm: false, wind: 0)
        let night = CityWorldPolicy(night: 1, weatherTier: .calm, storm: false, wind: 0)
        let storm = CityWorldPolicy(night: 0, weatherTier: .storm, storm: true, wind: 1)
        XCTAssertNil(CityRenderer.scaffoldWorkLight(for: site, policy: day))
        let light = try XCTUnwrap(CityRenderer.scaffoldWorkLight(for: site, policy: night))
        XCTAssertEqual(light.position.z, Float(CityScale.texels(CityWhimsy.plotSlabHeight) + site.lamp.z))
        XCTAssertEqual(light, CityRenderer.scaffoldWorkLight(for: site, policy: storm))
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
