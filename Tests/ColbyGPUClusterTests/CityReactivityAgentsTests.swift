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

    func testExistingWorkerWalksToDrainAndReturnsThroughStorm() throws {
        let system = system()
        let plot = plots[0]
        let door = graph.nodes[try XCTUnwrap(graph.doorway(forPlot: plot.id))]
        var drivers = CityAgentDrivers()
        system.advance(to: start, drivers: drivers)
        let idle = try agent("worker-0", in: system)
        XCTAssertEqual(idle.state, .idle)
        drivers.pedestrianUmbrellas = true
        drivers.pedestrianHurryFactor = 1.6
        drivers.drainedPlotIDs = [plot.id]
        system.advance(to: start.addingTimeInterval(1), drivers: drivers)
        let leaving = try agent(idle.id, in: system)
        XCTAssertEqual(leaving.state, .hurry)
        XCTAssertEqual(leaving.reasonText, "Repairing drained \(plot.node.name)")
        XCTAssertEqual(leaving.appearanceSeed, idle.appearanceSeed)
        XCTAssertEqual(hypot(leaving.x - idle.x, leaving.y - idle.y), 0, accuracy: 0.001)
        system.advance(to: start.addingTimeInterval(2), drivers: drivers)
        let walking = try agent(idle.id, in: system)
        XCTAssertGreaterThan(hypot(walking.x - idle.x, walking.y - idle.y), 1)
        XCTAssertTrue(graph.isClear(point: CGPoint(x: walking.x, y: walking.y)))
        system.advance(to: start.addingTimeInterval(200), drivers: drivers)
        let repair = try agent(idle.id, in: system)
        XCTAssertEqual(repair.state, .repair)
        XCTAssertEqual(repair.emote, "emote.spark")
        XCTAssertEqual(hypot(repair.x - door.x, repair.y - door.y), 0, accuracy: 0.001)
        drivers.drainedPlotIDs = []
        system.advance(to: start.addingTimeInterval(201), drivers: drivers)
        XCTAssertEqual(try agent(idle.id, in: system).reasonText, "Returning to Works Quarter")
        system.advance(to: start.addingTimeInterval(400), drivers: drivers)
        let back = try agent(idle.id, in: system)
        XCTAssertEqual(back.state, .idle)
        XCTAssertEqual(hypot(back.x - idle.x, back.y - idle.y), 0, accuracy: 0.001)
    }

    func testOwnOperatorAndCorgiRespondToStartAndCompletion() throws {
        let plot = plots[0]
        let door = graph.nodes[try XCTUnwrap(graph.doorway(forPlot: plot.id))]
        let system = system()
        var drivers = CityAgentDrivers()
        system.advance(to: start, drivers: drivers)
        let idle = try agent("own-0", in: system)
        XCTAssertEqual(idle.reasonText, "Relaxing by the river")
        let live = job("94883", on: plot)
        let began = start.addingTimeInterval(1)
        drivers.events = [.init(event: .jobStarted(job: live, plotIDs: [plot.id], fromQueue: false, isOwn: true), date: began)]
        drivers.eventSerial = 1
        drivers.ownJobPlotIDs = [plot.id]
        system.advance(to: began, drivers: drivers)
        let departing = try agent(idle.id, in: system)
        let pet = try agent("corgi-0", in: system)
        XCTAssertEqual(departing.appearanceSeed, idle.appearanceSeed)
        XCTAssertEqual(departing.state, .walk)
        XCTAssertEqual(departing.reasonText, "Walking to \(plot.node.name) · 94883")
        XCTAssertEqual(pet.plotID, plot.id)
        XCTAssertTrue(pet.reasonText.hasPrefix("Following operator"))

        let world = CityWorldSimulation()
        let frame = world.frame(scape: scape, staticPaths: paths, date: began, band: .street, reduceMotion: false)
        let night = CityVoxelFrame(sample: CityPalette.sample(t: 0), frame: frame, time: 2, flash: 0,
                                   cameraScale: 1, interacting: false)
        let day = CityVoxelFrame(sample: CityPalette.sample(t: 0.5), frame: frame, time: 2, flash: 0,
                                 cameraScale: 1, interacting: false)
        XCTAssertTrue(CityVoxelActors(agent: departing, field: night, reduceMotion: false).lantern)
        XCTAssertFalse(CityVoxelActors(agent: departing, field: day, reduceMotion: false).lantern)
        var lanterns: [UInt32] = []
        CityVoxelActors.forEachLight(for: departing, field: night, reduceMotion: false) { _, color, _, _ in lanterns.append(color) }
        XCTAssertEqual(lanterns, [0xFFB94E])

        system.advance(to: start.addingTimeInterval(2), drivers: drivers)
        let walking = try agent(idle.id, in: system)
        XCTAssertGreaterThan(hypot(walking.x - departing.x, walking.y - departing.y), 1)
        system.advance(to: start.addingTimeInterval(110), drivers: drivers)
        let waiting = try agent(pet.id, in: system)
        XCTAssertEqual(waiting.state, .sit)
        XCTAssertEqual(waiting.reasonText, "Waiting outside \(plot.node.name)")
        XCTAssertLessThan(hypot(waiting.x - door.x, waiting.y - door.y), 5)

        let finished = start.addingTimeInterval(111)
        drivers.ownJobPlotIDs = []
        drivers.events.append(.init(event: .jobCompleted(job: live, plotIDs: [plot.id], confirmed: true, isOwn: true, celebrate: true), date: finished))
        drivers.celebrationPulse = 1
        drivers.eventSerial = 2
        system.advance(to: finished, drivers: drivers)
        let cheerful = try agent(idle.id, in: system)
        XCTAssertEqual(cheerful.state, .cheer)
        XCTAssertEqual(try agent(pet.id, in: system).state, .cheer)
        system.advance(to: finished.addingTimeInterval(4), drivers: drivers)
        let relaxed = try agent(idle.id, in: system)
        XCTAssertEqual(relaxed.reasonText, "Relaxing by the river")
        XCTAssertGreaterThan(hypot(relaxed.x - cheerful.x, relaxed.y - cheerful.y), 1)
        XCTAssertNil(try agent(pet.id, in: system).plotID)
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
        var drivers = CityAgentDrivers(pendingGPU: 2, pendingJobs: [pending], ownQueuedJob: ownPending)
        system.advance(to: start, drivers: drivers)
        let camper = try agent("pend-0", in: system)
        let owner = try agent("own-0", in: system)
        XCTAssertEqual(owner.state, .sit)
        XCTAssertEqual(owner.reasonText, "Waiting for GPU · Priority")
        XCTAssertGreaterThan(hypot(owner.x - camper.x, owner.y - camper.y), 0.3)
        XCTAssertFalse(graph.campSeats.isEmpty, "Campgrounds are disconnected: \(paths.campgrounds.map(\.center))")
        XCTAssertEqual(camper.state, .sit)
        XCTAssertEqual(camper.reasonText, "Waiting for H200 · Resources")
        XCTAssertTrue(paths.campgrounds.contains { hypot(camper.x - $0.center.x, camper.y - $0.center.y) < 3 })
        XCTAssertTrue(graph.isClear(point: CGPoint(x: camper.x, y: camper.y)))
        let plot = plots[0]
        let dispatch = start.addingTimeInterval(1)
        drivers.pendingGPU = 1
        drivers.pendingJobs = []
        drivers.activePlotIDs = [plot.id]
        drivers.events = [.init(event: .jobStarted(job: job(pending.id, on: plot), plotIDs: [plot.id], fromQueue: true, isOwn: false), date: dispatch)]
        drivers.eventSerial = 1
        system.advance(to: dispatch, drivers: drivers)
        let leaving = try agent(camper.id, in: system)
        XCTAssertEqual(leaving.state, .hurry)
        XCTAssertEqual(leaving.appearanceSeed, camper.appearanceSeed)
        XCTAssertEqual(leaving.plotID, plot.id)
        XCTAssertEqual(leaving.reasonText, "Walking to \(plot.node.name) · 44")
        XCTAssertEqual(hypot(leaving.x - camper.x, leaving.y - camper.y), 0, accuracy: 0.001)
        system.advance(to: dispatch.addingTimeInterval(1), drivers: drivers)
        let walking = try agent(camper.id, in: system)
        XCTAssertGreaterThan(hypot(walking.x - camper.x, walking.y - camper.y), 1)
        XCTAssertTrue(graph.isClear(point: CGPoint(x: walking.x, y: walking.y)))

        system.advance(to: dispatch.addingTimeInterval(250), drivers: drivers)
        drivers.pendingGPU = 2 // Same serial + recent history must not dispatch the new waiter.
        system.advance(to: dispatch.addingTimeInterval(251), drivers: drivers)
        XCTAssertNotEqual(try agent(camper.id, in: system).plotID, plot.id)
        // Footpaths cross streets only at intersections, so the walk back
        // from the far plot to the second camp takes a few minutes.
        system.advance(to: dispatch.addingTimeInterval(600), drivers: drivers)
        XCTAssertEqual(try agent(camper.id, in: system).state, .sit)
        drivers.pedestrianUmbrellas = true
        drivers.pedestrianHurryFactor = 1.6
        system.advance(to: dispatch.addingTimeInterval(601), drivers: drivers)
        XCTAssertEqual(try agent(camper.id, in: system).state, .sit)
        XCTAssertNil(try agent(camper.id, in: system).plotID)
    }
}
