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
        let graph = system.navGraph
        let door = try XCTUnwrap(graph.doorway(forPlot: jobPlot.id))
        let curb = try XCTUnwrap(graph.nodes.first {
            $0.kind == .sidewalk && (graph.path(from: $0.id, to: door)?.count ?? 0) > 2
        })
        let id = "crew:running:0"
        XCTAssertEqual(system.guideParty(id: id, job: "running", plot: jobPlot.id, own: true,
                                        from: CGPoint(x: curb.x, y: curb.y), since: start), .walking)
        system.retainParties([id])
        system.advance(to: start, drivers: drivers)
        func operatorFrame() throws -> CityAgentFrame { try XCTUnwrap(system.frames.first { $0.id == id }) }
        let initial = try operatorFrame()
        let center = CGPoint(x: initial.x, y: initial.y)
        let hazard = CityPedestrianHazards(king: .init(center: center, radius: 1.25))
        system.advance(to: start, drivers: drivers, hazards: hazard)
        let startled = try operatorFrame()
        XCTAssertEqual(startled.state, .sprintPanic)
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
        XCTAssertTrue(refuge.shelteredIndoors || refuge.reasonText == "Keeping clear of the Yellow King")

        system.advance(to: start.addingTimeInterval(4.05), drivers: drivers)
        let resumed = try operatorFrame()
        XCTAssertEqual(resumed.plotID, jobPlot.id)
        XCTAssertNotEqual(resumed.reasonText, refuge.reasonText)
        XCTAssertNotEqual(resumed.emote, "emote.alarm")
    }

    private let day = CityWorldPolicy(night: 0, weatherTier: .calm, storm: false, wind: 0)
    private let night = CityWorldPolicy(night: 1, weatherTier: .calm, storm: false, wind: 0)

    private func citizen(_ id: String, at node: CityNavGraph.Node, role: AgentArchetype = .visitor,
                         kind: CityAgentActivity = .gardening, owner: String? = nil) -> CityActivityCitizen {
        .init(id: id, role: role, slot: 0,
              pose: .init(kind: kind, foot: .init(x: node.x, y: node.y, z: node.z),
                          state: role == .corgi ? .sit : .work, partnerID: owner, reason: "Taking a break"))
    }

    private func unlitSidewalk() throws -> (CityPlot, CityNavGraph.Node) {
        let scape = CityDioramaFixture.scape
        let graph = CityDioramaFixture.graph
        for plot in scape.plots where !plot.isCivic {
            let local = CGRect(x: plot.x - 3, y: plot.y - 3, width: plot.w + 6, height: plot.d + 6)
            if let node = graph.nodes.first(where: { node in
                node.kind == .sidewalk && node.z < 1
                    && local.contains(CGPoint(x: node.x, y: node.y))
                    && scape.lamps.allSatisfy { hypot(node.x - $0.0, node.y - $0.1) > CityFantasyLayout.lampKeepAway }
            }) {
                return (plot, node)
            }
        }
        return try XCTUnwrap(nil as (CityPlot, CityNavGraph.Node)?, "Missing unlit sidewalk by a GPU block")
    }

    func testDrainedBlockTurnsAnExistingCitizenThenSpreadsByContactAndDawnCuresBoth() throws {
        let system = crowd()
        let (plot, street) = try unlitSidewalk()
        let drivers = CityAgentDrivers(drainedPlotIDs: [plot.id], reduceMotion: true)
        let nearby = citizen("0-nearby", at: street)
        func frame(_ id: String) throws -> CityAgentFrame { try XCTUnwrap(system.frames.first { $0.id == id }) }

        system.advance(to: start, drivers: drivers, policy: day, activityCitizens: [nearby])
        XCTAssertFalse(system.frames.contains { $0.state == .mutateBurst || $0.state == .shambleZombie })
        let healthy = Dictionary(uniqueKeysWithValues: system.frames.map { ($0.id, $0.appearanceSeed) })
        system.advance(to: start, drivers: drivers, population: .init(dark: true), policy: night, activityCitizens: [nearby])
        let turning = try XCTUnwrap(system.frames.first { $0.state == .mutateBurst })
        guard case .mutation? = turning.effect else { return XCTFail("The fault did not leave mutation smoke") }
        XCTAssertEqual(healthy[turning.id], turning.appearanceSeed)

        let neighbor = CityActivityCitizen(id: "00-neighbor", role: .visitor, slot: 0,
                                           pose: .init(kind: .gardening, foot: .init(x: turning.x, y: turning.y, z: turning.z),
                                                       state: .work, reason: "Tending the garden"))
        system.advance(to: start, drivers: drivers, population: .init(dark: true), policy: night, activityCitizens: [nearby, neighbor])
        XCTAssertEqual(try frame(neighbor.id).state, .work)
        system.advance(to: start.addingTimeInterval(0.8), drivers: drivers,
                       population: .init(dark: true), policy: night, activityCitizens: [nearby, neighbor])
        XCTAssertEqual(try frame(turning.id).state, .shambleZombie)
        XCTAssertEqual(try frame(turning.id).partnerID, neighbor.id)
        XCTAssertEqual(try frame(neighbor.id).state, .mutateBurst)

        system.advance(to: start.addingTimeInterval(1.05), drivers: drivers, policy: day, activityCitizens: [nearby, neighbor])
        let restored = try frame(turning.id)
        XCTAssertEqual(restored.appearanceSeed, turning.appearanceSeed)
        guard case .restoration? = restored.effect else { return XCTFail("Dawn did not leave restoration smoke") }
        guard case .restoration? = try frame(neighbor.id).effect else { return XCTFail("The contacted neighbor did not recover") }
        XCTAssertFalse(system.frames.contains { $0.state == .shambleZombie || $0.state == .mutateBurst })
    }

    func testRecoveryEventRestoresThePopulationWhileItIsStillDark() throws {
        let system = crowd()
        let (plot, street) = try unlitSidewalk()
        let extras = [citizen("0-near-fault", at: street)]
        let drained = ClusterWorldEvent.nodeStateChanged(plotID: plot.id, from: .busy, to: .drain, stateLabel: "drain")
        let recovered = ClusterWorldEvent.nodeStateChanged(plotID: plot.id, from: .drain, to: .idle, stateLabel: "idle")
        var drivers = CityAgentDrivers(reduceMotion: true)
        drivers.events = [.init(event: drained, date: start)]
        drivers.eventSerial = 1
        system.advance(to: start, drivers: drivers, population: .init(dark: true), policy: night, activityCitizens: extras)
        let turned = try XCTUnwrap(system.frames.first { $0.state == .mutateBurst })
        let recovery = start.addingTimeInterval(1)
        drivers.events.append(.init(event: recovered, date: recovery))
        drivers.eventSerial = 2
        system.advance(to: recovery, drivers: drivers, population: .init(dark: true), policy: night, activityCitizens: extras)
        let restored = try XCTUnwrap(system.frames.first { $0.id == turned.id })
        guard case .restoration? = restored.effect else { return XCTFail("Recovery did not restore the affected citizen") }
        XCTAssertEqual(restored.appearanceSeed, turned.appearanceSeed)
    }

    func testWarmStreetlampProtectsNearbyCitizenEvenWithAnActiveOutbreak() throws {
        let system = crowd()
        let scape = CityDioramaFixture.scape
        let (plot, street) = try unlitSidewalk()
        let lamp = try XCTUnwrap(scape.lamps.first)
        let sheltered = CityActivityCitizen(id: "0-under-lamp", role: .visitor, slot: 0,
                                            pose: .init(kind: .gardening, foot: .init(x: lamp.0 + 0.4, y: lamp.1, z: 0),
                                                        state: .work, reason: "Tending a lit garden"))
        let extras = [citizen("0-near-fault", at: street), sheltered]
        let drivers = CityAgentDrivers(reduceMotion: true, ruinTiers: [plot.id: .collapsed])
        system.advance(to: start, drivers: drivers, population: .init(dark: true), policy: night, activityCitizens: extras)
        XCTAssertTrue(system.frames.contains { $0.state == .mutateBurst })
        system.advance(to: start.addingTimeInterval(1), drivers: drivers,
                       population: .init(dark: true), policy: night, activityCitizens: extras)
        let underLamp = try XCTUnwrap(system.frames.first { $0.id == "0-under-lamp" })
        XCTAssertEqual(underLamp.state, .work)
        XCTAssertNil(underLamp.effect)
    }

    func testFleetRepairCrewStartsAtTheRealPedestrianDropoffAndReachesTheBlock() throws {
        let system = crowd()
        let (plot, street) = try unlitSidewalk()
        let id = "repair-crew-\(plot.id)"
        var drivers = CityAgentDrivers(ruinTiers: [plot.id: .quarantined], repairDeployments: [:])
        system.advance(to: start, drivers: drivers)
        XCTAssertFalse(system.frames.contains { $0.id == id })
        drivers.repairDeployments = [plot.id: CGPoint(x: street.x, y: street.y)]
        system.advance(to: start, drivers: drivers)
        let dropped = try XCTUnwrap(system.frames.first { $0.id == id })
        XCTAssertEqual(dropped.x, street.x, accuracy: 0.000_01)
        XCTAssertEqual(dropped.y, street.y, accuracy: 0.000_01)
        XCTAssertEqual(dropped.archetype, .worker)
        system.advance(to: start.addingTimeInterval(120), drivers: drivers)
        let arrived = try XCTUnwrap(system.frames.first { $0.id == id })
        XCTAssertEqual(arrived.state, .workRepair)
        XCTAssertEqual(arrived.plotID, plot.id)
    }

    func testGolemPulseRestoresAnInfectedIdentityAndPreventsAnotherTurnInsideItsWard() throws {
        let system = crowd()
        let (plot, street) = try unlitSidewalk()
        let drivers = CityAgentDrivers(ruinTiers: [plot.id: .collapsed])
        let extras = [citizen("0-citizen", at: street)]
        system.advance(to: start, drivers: drivers, population: .init(dark: true), policy: night, activityCitizens: extras)
        let infected = try XCTUnwrap(system.frames.first { $0.state == .mutateBurst })
        let ward = CityFantasyFrame.Golem(ward: 1, center: CGPoint(x: infected.x, y: infected.y), radius: 3)
        system.advance(to: start, drivers: drivers, population: .init(dark: true, ward: ward), policy: night, activityCitizens: extras)
        let restored = try XCTUnwrap(system.frames.first { $0.id == infected.id })
        guard case .restoration? = restored.effect else { return XCTFail("Golem did not leave restoration smoke") }
        XCTAssertEqual(restored.appearanceSeed, infected.appearanceSeed)
        XCTAssertNotEqual(restored.state, .mutateBurst)
        XCTAssertNotEqual(restored.state, .shambleZombie)
    }

    func testYellowSignFacesItsEdgeCaptivesAndReleasesTheSameCitizens() throws {
        let system = crowd()
        let (_, street) = try unlitSidewalk()
        let drivers = CityAgentDrivers()
        let extra = citizen("0-edge-gardener", at: street)
        let center = CGPoint(x: street.x - 2, y: street.y)
        let king = CityPedestrianHazards(king: .init(center: center, radius: 2))
        system.advance(to: start, drivers: drivers, hazards: king, policy: day, activityCitizens: [extra])
        let entranced = system.frames.filter { $0.state == .carcosaTrance }
        XCTAssertTrue((1...2).contains(entranced.count))
        let gardener = try XCTUnwrap(entranced.first { $0.id == extra.id })
        XCTAssertEqual(gardener.heading, .nw)
        XCTAssertNil(gardener.activity)

        system.advance(to: start, drivers: drivers, policy: day, activityCitizens: [extra])
        let returned = try XCTUnwrap(system.frames.first { $0.id == extra.id })
        XCTAssertEqual(returned.state, .work)
        XCTAssertEqual(returned.activity, .gardening)
        XCTAssertEqual(returned.appearanceSeed, gardener.appearanceSeed)
    }

    func testEvacuationInterruptsRealVenueActorsAndCorgisRetreatToTheirOwner() throws {
        let system = crowd()
        let (_, street) = try unlitSidewalk()
        let owner = citizen("0-owner", at: street, kind: .dogWalk)
        let corgi = citizen("0-dog", at: street, role: .corgi, kind: .dogWalk, owner: owner.id)
        let extras = [owner, corgi, citizen("works-waiter", at: street, kind: .worksQueue),
                      citizen("scaffold-worker", at: street, role: .worker, kind: .scaffold),
                      citizen("extra-café", at: street, kind: .cafe)]
        let drivers = CityAgentDrivers()
        system.advance(to: start, drivers: drivers, policy: day, activityCitizens: extras)
        let venues = try XCTUnwrap(system.frames.first { $0.id == owner.id })
        XCTAssertEqual(venues.activity, .dogWalk)
        system.advance(to: start, drivers: drivers, population: .init(evacuating: true), policy: day, activityCitizens: extras)
        for citizen in extras where citizen.role != .corgi {
            let frame = try XCTUnwrap(system.frames.first { $0.id == citizen.id })
            XCTAssertNil(frame.activity)
            XCTAssertTrue(frame.state == .sprintPanic || frame.state == .cower || frame.shelteredIndoors, "\(frame.id)")
        }
        let dog = try XCTUnwrap(system.frames.first { $0.id == corgi.id })
        XCTAssertEqual(dog.state, .barkCorgi)
        XCTAssertEqual(dog.emote, "emote.alarm")
        XCTAssertEqual(dog.partnerID, owner.id)

        system.advance(to: start.addingTimeInterval(180), drivers: drivers,
                       population: .init(evacuating: true), policy: day, activityCitizens: extras)
        let indoors = try XCTUnwrap(system.frames.first { $0.id == owner.id })
        XCTAssertTrue(indoors.shelteredIndoors)
        let door = try XCTUnwrap(system.navGraph.nearestNode(to: CGPoint(x: indoors.x, y: indoors.y), kinds: [.doorway]))
        XCTAssertEqual(indoors.x, system.navGraph.nodes[door].x, accuracy: 0.000_01)
        XCTAssertEqual(indoors.y, system.navGraph.nodes[door].y, accuracy: 0.000_01)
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

    func testIsolatedShoreVisitorCowersInsteadOfCrossingWater() throws {
        let system = crowd()
        let foot = CityVoxelWaterfront.boardingPoint
        let visitor = CityActivityCitizen(id: "stranded-shore", role: .visitor, slot: 0,
                                          pose: .init(kind: .telemetry,
                                                      foot: .init(x: foot.x, y: foot.y, z: CityVoxelWaterfront.boardingZ),
                                                      state: .wait, reason: "Waiting on the outer gangway"))
        let surge = CityPedestrianHazards(river: CityVoxelWaterfront.pivot,
                                         blight: [CGRect(x: foot.x - 10, y: foot.y - 10, width: 20, height: 20)])
        system.advance(to: start, drivers: .init(), hazards: surge,
                       population: .init(evacuating: true), policy: day, activityCitizens: [visitor])
        let stranded = try XCTUnwrap(system.frames.first { $0.id == visitor.id })
        XCTAssertEqual(stranded.state, .cower)
        XCTAssertFalse(stranded.shelteredIndoors)
        XCTAssertEqual(CGPoint(x: stranded.x, y: stranded.y), foot)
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
                           reduceMotion: false, riverTempo: 1, ufoNotice: notice)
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
