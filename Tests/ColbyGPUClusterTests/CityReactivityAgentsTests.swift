import CoreGraphics
import Foundation
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityReactivityAgentsTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)
    private var scape: CityScape { CityDioramaFixture.scape }
    private var paths: CitySceneStaticPaths { CityDioramaFixture.paths }
    private var graph: CityNavGraph { CityDioramaFixture.graph }
    private var plots: [CityPlot] { scape.plots.filter { !$0.isCivic } }

    private func system() -> CityAgentSystem {
        CityAgentSystem(scape: scape, graph: graph, placement: paths.placement)
    }

    private func agent(_ id: String, in system: CityAgentSystem) throws -> CityAgentFrame {
        try XCTUnwrap(system.frames.first { $0.id == id })
    }

    private func job(_ id: String, on plot: CityPlot) -> ClusterJob {
        ClusterJob(id: id, user: "test", name: "demo", state: "RUNNING", elapsedSeconds: 1,
                   limitSeconds: 300, remainingSeconds: 299, nodeList: plot.node.name, reason: "")
    }

    func testDeployedRepairWorkerWalksToTheDoorAndReturnsThroughStorm() throws {
        let system = system()
        let plot = plots[0]
        let doorID = try XCTUnwrap(graph.doorway(forPlot: plot.id))
        let door = graph.nodes[doorID]
        let curb = try XCTUnwrap(graph.nodes.first {
            $0.kind == .sidewalk && hypot($0.x - door.x, $0.y - door.y) > 8
                && graph.path(from: $0.id, to: doorID) != nil
        })
        let access = CGPoint(x: curb.x, y: curb.y)
        let id = "repair-crew-\(plot.id)"
        var drivers = CityAgentDrivers(pedestrianUmbrellas: true, pedestrianHurryFactor: 1.6,
                                       drainedPlotIDs: [plot.id])
        system.advance(to: start, drivers: drivers)
        XCTAssertFalse(system.frames.contains { $0.id == id })
        drivers.repairDeployments[plot.id] = access
        system.advance(to: start, drivers: drivers)
        let leaving = try agent(id, in: system)
        XCTAssertEqual(leaving.state, .hurry)
        XCTAssertEqual(leaving.reasonText, "Repairing \(plot.node.name)")
        XCTAssertEqual(CGPoint(x: leaving.x, y: leaving.y), access)
        system.advance(to: start.addingTimeInterval(1), drivers: drivers)
        let walking = try agent(id, in: system)
        XCTAssertGreaterThan(hypot(walking.x - curb.x, walking.y - curb.y), 1)
        XCTAssertEqual(walking.appearanceSeed, leaving.appearanceSeed)
        XCTAssertTrue(graph.isClear(point: CGPoint(x: walking.x, y: walking.y)))
        system.advance(to: start.addingTimeInterval(200), drivers: drivers)
        let repair = try agent(id, in: system)
        XCTAssertEqual(repair.state, .workRepair)
        XCTAssertEqual(repair.emote, "emote.spark")
        XCTAssertEqual(hypot(repair.x - door.x, repair.y - door.y), 0, accuracy: 0.001)
        drivers.drainedPlotIDs = []
        drivers.repairDeployments = [:]
        system.advance(to: start.addingTimeInterval(200), drivers: drivers)
        let returning = try agent(id, in: system)
        XCTAssertEqual(returning.reasonText, "Returning to Works Quarter")
        XCTAssertEqual(returning.appearanceSeed, leaving.appearanceSeed)
        XCTAssertEqual(CGPoint(x: returning.x, y: returning.y), CGPoint(x: repair.x, y: repair.y))
        system.advance(to: start.addingTimeInterval(400), drivers: drivers)
        XCTAssertFalse(system.frames.contains { $0.id == id }, "The crew retires after returning to Works Quarter")
    }

    func testOwnCrewCarriesALanternAndJobCompletionCheerExpires() throws {
        let plot = plots[0]
        let door = try XCTUnwrap(graph.doorway(forPlot: plot.id))
        let curb = try XCTUnwrap(graph.nodes.first {
            $0.kind == .sidewalk && $0.id != door && (graph.path(from: $0.id, to: door)?.count ?? 0) > 2
        })
        let system = system()
        var drivers = CityAgentDrivers(ownJobPlotIDs: [plot.id])
        system.advance(to: start, drivers: drivers)
        let id = "crew:94883:0"
        XCTAssertEqual(system.guideParty(id: id, job: "94883", plot: plot.id, own: true,
                                        from: CGPoint(x: curb.x, y: curb.y), since: start), .walking)
        system.retainParties([id])
        system.advance(to: start, drivers: drivers)
        let walker = try agent(id, in: system)
        XCTAssertEqual(walker.archetype, .own)
        XCTAssertEqual(walker.accentHue, 0.11, accuracy: 0.0001)
        XCTAssertEqual(walker.state, .hurry)
        XCTAssertEqual(walker.reasonText, "Walking to \(plot.node.name) · 94883")

        let world = CityWorldSimulation()
        let frame = world.frame(scape: scape, staticPaths: paths, date: start, band: .street, reduceMotion: false)
        let night = CityVoxelFrame(sample: CityPalette.sample(t: 0), frame: frame, time: 2, flash: 0,
                                   cameraScale: 1, interacting: false)
        let day = CityVoxelFrame(sample: CityPalette.sample(t: 0.5), frame: frame, time: 2, flash: 0,
                                 cameraScale: 1, interacting: false)
        XCTAssertTrue(CityVoxelActors(agent: walker, field: night, reduceMotion: false).lantern)
        XCTAssertFalse(CityVoxelActors(agent: walker, field: day, reduceMotion: false).lantern)
        var lanterns: [UInt32] = []
        CityVoxelActors.forEachLight(for: walker, field: night, reduceMotion: false) { _, color, _, _ in lanterns.append(color) }
        XCTAssertEqual(lanterns, [0xFFB94E])

        let finished = start.addingTimeInterval(1)
        drivers.ownJobPlotIDs = []
        drivers.events = [.init(event: .jobCompleted(job: job("94883", on: plot), plotIDs: [plot.id],
                                                   confirmed: true, isOwn: true, celebrate: true), date: finished)]
        drivers.celebrationPulse = 1
        drivers.eventSerial = 1
        system.retainParties([])
        system.advance(to: finished, drivers: drivers)
        XCTAssertFalse(system.frames.contains { $0.id == id })
        let pet = try XCTUnwrap(system.frames.first { $0.archetype == .corgi && $0.state == .cheer })
        XCTAssertEqual(pet.emote, "emote.heart")
        system.advance(to: finished.addingTimeInterval(4), drivers: drivers)
        XCTAssertNotEqual(try agent(pet.id, in: system).state, .cheer)
    }

    func testCourierRetargetsInPlaceAndPausesAtLiveDoorway() throws {
        let a = plots[0], b = try XCTUnwrap(plots.first { $0.node.name != a.node.name })
        let system = system()
        var drivers = CityAgentDrivers(activePlotIDs: [a.id])
        system.advance(to: start, drivers: drivers)
        XCTAssertEqual(try agent("courier-0", in: system).plotID, a.id)
        system.advance(to: start.addingTimeInterval(1), drivers: drivers)
        let before = try agent("courier-0", in: system)
        drivers.activePlotIDs = [b.id]
        drivers.arrivals = [b.id: start.addingTimeInterval(1)]
        system.advance(to: start.addingTimeInterval(1), drivers: drivers)
        let rerouted = try agent(before.id, in: system)
        XCTAssertEqual(rerouted.plotID, b.id)
        XCTAssertEqual(rerouted.reasonText, "Delivering batch → \(b.node.name)")
        XCTAssertEqual(hypot(before.x - rerouted.x, before.y - rerouted.y), 0, accuracy: 0.001)
        var deliveryStarted: TimeInterval?
        var delivered: TimeInterval?
        for tick in 5...800 {
            let offset = Double(tick) / 4
            system.advance(to: start.addingTimeInterval(offset), drivers: drivers)
            let courier = try agent(before.id, in: system)
            if courier.reasonText == "Delivering at \(b.node.name)" {
                if deliveryStarted == nil { deliveryStarted = offset }
                XCTAssertEqual(courier.state, .idle)
            } else if deliveryStarted != nil {
                delivered = offset
                break
            }
        }
        let dwell = try XCTUnwrap(delivered) - XCTUnwrap(deliveryStarted)
        XCTAssertGreaterThanOrEqual(dwell, 1.75)
        XCTAssertLessThanOrEqual(dwell, 3.25)
        let returnTime = try XCTUnwrap(delivered)
        drivers.activePlotIDs = [a.id, b.id]
        drivers.arrivals[a.id] = start.addingTimeInterval(returnTime)
        for tick in 1...600 {
            system.advance(to: start.addingTimeInterval(returnTime + Double(tick) / 4), drivers: drivers)
            let courier = try agent(before.id, in: system)
            if courier.plotID != nil {
                XCTAssertEqual(courier.plotID, a.id)
                return
            }
        }
        XCTFail("Courier did not leave Works Quarter for the next batch")
    }

    func testWaitingCamperSitsByFireAndSameVillagerDispatchesOnce() throws {
        let graph = CityNavGraph(scape: scape, occupancy: paths.occupancy, groundBounds: paths.groundWorldBounds,
                                 campgrounds: paths.campgrounds)
        let system = CityAgentSystem(scape: scape, graph: graph, placement: paths.placement,
                                     campgrounds: paths.campgrounds.map(\.center))
        let pending = PendingJob(id: "44", user: "peer", name: "batch", reason: "Resources", limitSeconds: 300,
                                 gpuRequests: [.init(type: "h200", count: 1)])
        let ownPending = PendingJob(id: "45", user: "operator", name: "own batch", reason: "Priority", limitSeconds: 300)
        let identity = ClusterIdentity(clusterUsername: ownPending.user)
        let ledger = CrewLedger()
        let clear = CityWorldPolicy(night: 0, weatherTier: .calm, storm: false, wind: 0)
        var drivers = CityAgentDrivers(pendingGPU: 2)
        let host = try XCTUnwrap(plots.first { $0.node.profile == "h200" }?.node.name)
        let ferry = CityVehicleSystem.ferry(date: start, reduceMotion: true)
        let plans = Dictionary(uniqueKeysWithValues: scape.plots.map {
            ($0.id, BuildingPlan.plans(for: $0, stage: CityDensity.stageCount, ruin: nil))
        })
        func sample(_ date: Date, car: CityVehicleAsset? = nil,
                    dropoff: CityVehicleSystem.Dropoff? = nil, policy override: CityWorldPolicy? = nil) {
            let policy = override ?? clear
            let fleet = CityVehicleFrame(assets: car.map { [$0.id: $0] } ?? [:], commuteByPlotID: [:],
                                         queue: [], ambient: [], ferry: ferry,
                                         recentDropoffs: dropoff.map { [$0] } ?? [], repairDeployments: [:])
            let citizens = ledger.advance(vehicles: fleet, activities: [], openCafes: [], policy: policy,
                                          population: .init(), agents: system, at: date)
            system.advance(to: date, drivers: drivers, policy: policy, activityCitizens: citizens)
        }
        ledger.reconcile(scape: scape, plans: plans, pending: [pending, ownPending], identity: identity)
        sample(start)
        let camper = try agent(XCTUnwrap(ledger.crews[pending.id]?.members.first), in: system)
        let owner = try agent(XCTUnwrap(ledger.crews[ownPending.id]?.members.first), in: system)
        XCTAssertEqual(owner.archetype, .own)
        XCTAssertEqual(owner.state, .sit)
        XCTAssertEqual(owner.reasonText, "Waiting for GPU · Priority")
        XCTAssertGreaterThan(hypot(owner.x - camper.x, owner.y - camper.y), 0.3)
        XCTAssertFalse(graph.campSeats.isEmpty, "Campgrounds are disconnected: \(paths.campgrounds.map(\.center))")
        XCTAssertEqual(camper.state, .sit)
        XCTAssertEqual(camper.reasonText, "Waiting for H200 · Resources")
        XCTAssertTrue(paths.campgrounds.contains { hypot(camper.x - $0.center.x, camper.y - $0.center.y) < 3 })
        XCTAssertTrue(graph.isClear(point: CGPoint(x: camper.x, y: camper.y)))

        let live = ClusterJob(id: pending.id, user: pending.user, name: pending.name, state: "RUNNING",
                              elapsedSeconds: 20, limitSeconds: 300, remainingSeconds: 280,
                              nodeList: host, reason: "", gpuRequests: pending.gpuRequests)
        var snapshot = CityDioramaFixture.snapshot
        let node = try XCTUnwrap(snapshot.nodes.firstIndex { $0.name == host })
        snapshot.nodes[node].jobs = [live]
        let running = scape.updatingActivity(from: snapshot)
        let binding = try XCTUnwrap(running.allocations.primaryPlotID(for: live.id))
        let plot = try XCTUnwrap(plots.first { $0.id == binding })
        ledger.reconcile(scape: running, plans: plans, pending: [ownPending], identity: identity)
        XCTAssertEqual(ledger.crews[pending.id]?.members.first, camper.id)

        let door = try XCTUnwrap(graph.doorway(forPlot: plot.id))
        let doorway = graph.nodes[door]
        let curb = try XCTUnwrap(graph.nodes.first {
            let distance = hypot($0.x - doorway.x, $0.y - doorway.y)
            return $0.kind == .sidewalk && distance > 3 && distance < 25
                && (graph.path(from: $0.id, to: door)?.count ?? 0) > 2
        })
        let access = CGPoint(x: curb.x, y: curb.y)
        let dispatch = start.addingTimeInterval(1)
        drivers.pendingGPU = 1
        drivers.activePlotIDs = [plot.id]
        let car = CityVehicleAsset(id: "car", jobID: live.id, plotID: plot.id, phase: .driving, position: access, spot: nil)
        sample(dispatch, car: car)
        XCTAssertEqual(ledger.locations[camper.id], .travelling(car.id))
        XCTAssertFalse(system.frames.contains { $0.id == camper.id })

        let arrival = dispatch.addingTimeInterval(1)
        let dropoff = CityVehicleSystem.Dropoff(jobID: live.id, plotID: plot.id, position: access, walkAccess: access, date: arrival)
        sample(arrival, dropoff: dropoff)
        let leaving = try agent(camper.id, in: system)
        XCTAssertEqual(leaving.state, .hurry)
        XCTAssertEqual(leaving.appearanceSeed, camper.appearanceSeed)
        XCTAssertEqual(leaving.plotID, plot.id)
        XCTAssertEqual(leaving.reasonText, "Walking to \(plot.node.name) · 44")
        XCTAssertEqual(CGPoint(x: leaving.x, y: leaving.y), access)
        sample(arrival.addingTimeInterval(1), dropoff: dropoff)
        let walking = try agent(camper.id, in: system)
        XCTAssertGreaterThan(hypot(walking.x - curb.x, walking.y - curb.y), 1)
        XCTAssertTrue(graph.isClear(point: CGPoint(x: walking.x, y: walking.y)))

        sample(arrival.addingTimeInterval(250), dropoff: dropoff)
        drivers.pedestrianUmbrellas = true
        drivers.pedestrianHurryFactor = 1.6
        let rain = CityWorldPolicy(night: 0, weatherTier: .surge, storm: false, wind: 0)
        sample(arrival.addingTimeInterval(251), dropoff: dropoff, policy: rain)
        guard case .working? = ledger.locations[camper.id] else { return XCTFail("The dispatched villager did not go indoors") }
        XCTAssertFalse(system.frames.contains { $0.id == camper.id })
        let waiting = try agent(owner.id, in: system)
        XCTAssertEqual(waiting.state, .sit)
        XCTAssertNil(waiting.plotID)
        XCTAssertEqual(waiting.pendingJobID, ownPending.id)
    }
}
