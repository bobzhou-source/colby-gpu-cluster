import CoreGraphics
import Foundation
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityFantasyReactionsTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 700_000_000)

    private func crowd() -> CityAgentSystem {
        CityAgentSystem(scape: CityDioramaFixture.scape, graph: CityDioramaFixture.graph,
                        placement: CityDioramaFixture.paths.placement)
    }

    func testVillagerFleesTheKingAlongClearWalkwaysThenResumesAssignment() throws {
        let system = crowd()
        let jobPlot = try XCTUnwrap(CityDioramaFixture.scape.plots.first { !$0.isCivic })
        let drivers = CityAgentDrivers(ownJobPlotIDs: [jobPlot.id])
        system.advance(to: start, drivers: drivers)
        func operatorFrame() throws -> CityAgentFrame { try XCTUnwrap(system.frames.first { $0.id == "own-0" }) }
        let initial = try operatorFrame()
        let center = CGPoint(x: initial.x, y: initial.y)
        let hazard = CityPedestrianHazards(king: .init(center: center, radius: 1.25))
        system.advance(to: start, drivers: drivers, hazards: hazard)
        let startled = try operatorFrame()
        XCTAssertEqual(startled.state, .hurry)
        XCTAssertEqual(startled.emote, "emote.alarm")
        XCTAssertEqual(startled.x, initial.x, accuracy: 0.000_01)
        XCTAssertEqual(startled.y, initial.y, accuracy: 0.000_01)

        for tick in 1...80 {
            system.advance(to: start.addingTimeInterval(Double(tick) * 0.05), drivers: drivers, hazards: hazard)
            let step = try operatorFrame()
            XCTAssertTrue(system.navGraph.isClear(point: CGPoint(x: step.x, y: step.y)))
        }
        let refuge = try operatorFrame()
        XCTAssertGreaterThan(hypot(refuge.x - center.x, refuge.y - center.y), 1.25)
        XCTAssertEqual(refuge.reasonText, "Keeping clear of the Yellow King")

        system.advance(to: start.addingTimeInterval(4.05), drivers: drivers)
        let resumed = try operatorFrame()
        XCTAssertEqual(resumed.plotID, jobPlot.id)
        XCTAssertNotEqual(resumed.reasonText, refuge.reasonText)
        XCTAssertNotEqual(resumed.emote, "emote.alarm")
    }

    func testBankEvacuationOnlyAllowsAnInlandRefugeAndBlightBlocksThroughRoutes() {
        let station: CGFloat = 0.85
        let shore = CityScape.riverHalfWidth(station) + CityScape.riverLagoonBulge(station)
        func point(_ lateral: CGFloat) -> CGPoint {
            let p = CityScape.riverPoint(station, lateral: lateral)
            return CGPoint(x: p.x, y: p.y)
        }
        let waterside = CityPedestrianHazards(river: point(7))
        let waterfront = point(shore + 1), inland = point(shore + 6.5)
        XCTAssertEqual(waterside.threat(at: waterfront), .lagoon)
        XCTAssertTrue(waterside.canTraverse(from: waterfront, to: inland))
        XCTAssertTrue(waterside.isRefuge(inland, from: waterfront))
        XCTAssertFalse(waterside.canTraverse(from: waterfront, to: point(shore - 1)))
        XCTAssertFalse(waterside.canTraverse(from: inland, to: waterfront))
        XCTAssertFalse(waterside.isRefuge(point(-CityScape.riverHalfWidth(station) - 7), from: waterfront))

        let blight = CityPedestrianHazards(blight: [CGRect(x: 0, y: 0, width: 4, height: 4)])
        XCTAssertFalse(blight.canTraverse(from: CGPoint(x: -2, y: 2), to: CGPoint(x: 6, y: 2)))
        XCTAssertTrue(blight.canTraverse(from: CGPoint(x: -2, y: 5), to: CGPoint(x: 6, y: 5)))
        XCTAssertTrue(blight.canTraverse(from: CGPoint(x: 1, y: 2), to: CGPoint(x: -1, y: 2)))
    }

    func testEntireFlockStaysUpstreamEvenOnFirstRisenFrame() {
        let site = CGPoint(x: 49.8, y: 121)
        for strength: CGFloat in [0, 0.5, 1] {
            let river = CityRiverAvoidance(site: site, strength: strength, elapsed: 0)
            for i in 0...300 {
                let station = river.duckStation(CGFloat(i) / 300)
                XCTAssertLessThanOrEqual(CityScape.riverCenter(station).y, site.y - 23)
            }
        }
    }

    func testLagoonDiversionKeepsFerryOnItsStationAndLeavesDockUntouched() throws {
        let station: CGFloat = 0.85
        let center = CityVehicleSystem.ferryPath(station)
        let site = CGPoint(x: center.x + 7, y: center.y)
        let effect = CityRiverAvoidance(site: site, strength: 1, elapsed: 2)
        let ferry = CityVehicle(id: "river-ferry", x: center.x, y: center.y,
                                kind: .ferry(ahead: CityVehicleSystem.ferryPath(station + 0.01),
                                             behind: CityVehicleSystem.ferryPath(station - 0.01), station: station))
        let diverted = CityVehicleSystem.divertFerry(ferry, around: effect)
        XCTAssertLessThan(diverted.x, ferry.x - 1)
        XCTAssertEqual(diverted.y, ferry.y)
        let westShore = CityScape.riverPoint(station, lateral: -CityScape.riverHalfWidth(station)).x
        XCTAssertGreaterThanOrEqual(diverted.x - westShore, CityVehicleSystem.FerryDock.mooringInset - 0.000_01)
        guard case let .ferry(ahead, behind, stationKept) = diverted.kind else { return XCTFail("Lost ferry pose") }
        XCTAssertEqual(stationKept, station)
        XCTAssertLessThan(ahead.x, CityVehicleSystem.ferryPath(station + 0.01).x)
        XCTAssertLessThan(behind.x, CityVehicleSystem.ferryPath(station - 0.01).x)

        let docked = try XCTUnwrap((0..<24).lazy.map {
            CityVehicleSystem.ferry(date: Date(timeIntervalSinceReferenceDate: Double($0)), reduceMotion: false)
        }.first(where: \.isDocked))
        XCTAssertEqual(CityVehicleSystem.divertFerry(docked, around: effect), docked)
    }

    func testRiverDiversionSweepsBackWithoutJumpingAndClearOfMonoliths() throws {
        let station: CGFloat = 0.85
        let river = CityScape.riverPoint(station, lateral: 0)
        let point = CGPoint(x: river.x, y: river.y)
        let site = CGPoint(x: point.x - 7, y: point.y)
        let threat = CityFantasyFrame.Cthulhu(site: site, stage: .risen, rise: 1, clock: 0, reasonText: "")
        var transition = CityRiverAvoidance.Transition()
        let opening = try XCTUnwrap(transition.sample(threat, at: start, reduceMotion: false))
        XCTAssertEqual(opening.position(point, bankClearance: 1.5), point)

        let active = try XCTUnwrap(transition.sample(threat, at: start.addingTimeInterval(2), reduceMotion: false))
        XCTAssertGreaterThan(active.position(point, bankClearance: 1.5).x, point.x + 2)
        let dropping = try XCTUnwrap(transition.sample(nil, at: start.addingTimeInterval(3), reduceMotion: false))
        XCTAssertEqual(dropping.position(point, bankClearance: 1.5), active.position(point, bankClearance: 1.5))
        XCTAssertNil(dropping.elapsed)
        XCTAssertNil(transition.sample(nil, at: start.addingTimeInterval(5), reduceMotion: false))

        var stones = active
        stones.monolithFootprints = [CGRect(x: point.x + 3, y: point.y - 1, width: 1, height: 2)]
        let deflected = stones.position(point, bankClearance: 1.5)
        XCTAssertGreaterThan(deflected.x, point.x)
        XCTAssertLessThanOrEqual(deflected.x, point.x + 1.5)
    }

    func testPassingCarsBrakeAndWaitUnderLowSaucer() throws {
        let scape = CityDioramaFixture.scape
        let placement = CityDioramaFixture.paths.placement
        var vehicles = CityVehicleSystem()
        func sample(_ elapsed: TimeInterval, notice: CityUFOGroundNotice? = nil) -> CityVehicleFrame {
            vehicles.frame(scape: scape, placement: placement, date: start.addingTimeInterval(elapsed),
                           reduceMotion: false, drawsQueue: false, drawsCommute: false, riverTempo: 1, ufoNotice: notice)
        }
        let initial = sample(0)
        let index = try XCTUnwrap(initial.ambient.indices.first { index in
            let car = initial.ambient[index]
            guard let speed = vehicles.ambientSpeed(index), speed > 1 else { return false }
            return scape.trafficControl.canPauseForUFO(.init(id: car.id, position: car.worldPosition,
                                                           heading: car.voxelHeading.direction,
                                                           length: car.roadStyle.length, speed: speed, cruise: speed,
                                                           width: car.roadStyle.width, ahead: nil))
        })
        let center = initial.ambient[index].worldPosition
        let notice = try XCTUnwrap(CityUFOGroundNotice(ufo: .init(x: center.x, y: center.y, altitude: 13, beam: 0.5)))
        let held = sample(0.7, notice: notice).ambient[index]
        let watching = sample(1.05, notice: notice).ambient[index]
        XCTAssertEqual(vehicles.ambientSpeed(index), 0)
        XCTAssertTrue(watching.braking)
        XCTAssertEqual(watching.id, held.id)
        XCTAssertEqual(watching.worldPosition, held.worldPosition)
    }

    func testInvitedCorgiWalksAllTheWayToTheStudyViewpoint() throws {
        let system = crowd()
        let graph = system.navGraph
        let drivers = CityAgentDrivers()
        system.advance(to: start, drivers: drivers)
        let dog = try XCTUnwrap(system.frames.first { $0.archetype == .corgi })
        let site = CGPoint(x: dog.x, y: dog.y)
        let nodeID = try XCTUnwrap(graph.nearestNode(to: site, kinds: [.park, .sidewalk, .apron]))
        let node = graph.nodes[nodeID]
        let neighbor = try XCTUnwrap(graph.neighbors[nodeID].lazy.map { graph.nodes[$0] }.first {
            $0.z == node.z && hypot($0.x - node.x, $0.y - node.y) > 0.2
        })
        let viewpoint = CGPoint(x: (node.x + neighbor.x) / 2, y: (node.y + neighbor.y) / 2)
        system.gather(at: site, spots: [.init(node: nodeID, spot: viewpoint)], radius: 10,
                      reason: "Visiting the glowing Fairy Ring", at: start, archetypes: [.corgi], linger: 20)
        for offset in stride(from: 0.25, through: 12, by: 0.25) {
            system.advance(to: start.addingTimeInterval(offset), drivers: drivers)
        }
        let curious = try XCTUnwrap(system.frames.first { $0.id == dog.id })
        XCTAssertEqual(curious.emote, "emote.wonder")
        XCTAssertEqual(CGPoint(x: curious.x, y: curious.y), viewpoint)
    }

    func testCorgiFacesLowSaucerAndHoldsItsPositionUntilItLeaves() throws {
        let system = crowd()
        let drivers = CityAgentDrivers()
        system.advance(to: start, drivers: drivers)
        let initial = try XCTUnwrap(system.frames.first { $0.archetype == .corgi })
        let notice = try XCTUnwrap(CityUFOGroundNotice(ufo: .init(x: initial.x - 4, y: initial.y, altitude: 13, beam: 0.5)))
        system.advance(to: start.addingTimeInterval(0.7), drivers: drivers, ufoNotice: notice)
        let alert = try XCTUnwrap(system.frames.first { $0.id == initial.id })
        XCTAssertEqual(alert.state, .sit)
        XCTAssertEqual(alert.emote, "emote.alarm")
        XCTAssertEqual(alert.heading, .nw)
        XCTAssertEqual(alert.speed, 0)
        XCTAssertEqual(alert.x, initial.x, accuracy: 0.000_01)
        XCTAssertEqual(alert.y, initial.y, accuracy: 0.000_01)
        system.advance(to: start.addingTimeInterval(1), drivers: drivers)
        XCTAssertNotEqual(system.frames.first { $0.id == initial.id }?.emote, "emote.alarm")
    }
}
