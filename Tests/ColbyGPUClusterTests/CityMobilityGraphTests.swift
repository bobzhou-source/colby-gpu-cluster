import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityMobilityGraphTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 700_000_000)

    private func snapshot(count: Int) -> ClusterSnapshot {
        let jobs = (0..<count).map { i in
            ClusterJob(id: "ride-\(i)", user: "alice", name: "training", state: "RUNNING", elapsedSeconds: 10,
                       limitSeconds: 3600, remainingSeconds: 3590, nodeList: "n15", reason: "")
        }
        let gpu = GPUResource(gpuType: "H200", profile: "h200", vramGB: 141, count: count, used: count)
        let node = ClusterNode(name: "n15", gres: [gpu], state: "allocated", status: .busy, stateLabel: "Busy", jobs: jobs)
        return ClusterSnapshot(generatedAt: start, nodes: [node], pending: [])
    }

    func testRightHandGradeAndSharedLaneLookupAcrossDifferentRouteOrigins() throws {
        let world = CityScape.build(snapshot: snapshot(count: 1))
        let graph = CityMobilityGraph(network: world.roadNetwork)
        let x = CityBridge.centerX, y = CityBridge.crownY
        let from = CGPoint(x: x, y: y - 4), to = CGPoint(x: x, y: y + 4)
        let south = try XCTUnwrap(graph.path(centerline: [from, to]))
        let north = try XCTUnwrap(graph.path(centerline: [to, from]))
        let joined = try XCTUnwrap(graph.path(centerline: [CGPoint(x: x, y: y - 1), to]))
        let down = try XCTUnwrap(south.edges.first)
        let up = try XCTUnwrap(north.edges.first)
        XCTAssertEqual(down.start.x, CityRoadNetwork.commuteLaneEntry.x, accuracy: 1e-8)
        XCTAssertLessThan(down.start.x + CityScale.Vehicle.serviceTruck.width / 2, x - CityRoadNetwork.boulevardPaintHalfWidth)
        XCTAssertGreaterThan(up.start.x - CityScale.Vehicle.serviceTruck.width / 2, x)
        XCTAssertLessThan(up.start.x + CityScale.Vehicle.serviceTruck.width / 2, CityBridge.deck.maxX - CityBridge.walkwayWidth)
        XCTAssertEqual(down.z(at: 4), CityBridge.deckCrownZ, accuracy: 1e-8)
        XCTAssertLessThan(down.z(at: 0), down.z(at: 4))
        XCTAssertEqual(down.id, joined.edges.first?.id)
        XCTAssertNotEqual(down.id, up.id)
        let a = VehicleAgent(id: "a", path: south, style: .van, cruise: 4, start: start)
        let b = VehicleAgent(id: "b", path: north, style: .sedan, cruise: 4, start: start)
        let c = VehicleAgent(id: "c", path: joined, style: .taxi, cruise: 4, start: start)
        let cars = [a.participant, b.participant, c.participant]
        let index = CityMobilityGraph.LaneIndex(cars)
        XCTAssertEqual(index.leader(of: cars[0], within: 7), 2)
        XCTAssertNil(index.leader(of: cars[1], within: 7))
        XCTAssertNil(index.leader(of: cars[2], within: 7))
    }

    func testOnlyFullyReclaimedLocalFrontagesCloseAndArterialsStillRoute() throws {
        let world = CityScape.build(snapshot: snapshot(count: 4))
        let frontages = CityRoadFrontages(scape: world)
        let local = try XCTUnwrap(frontages.spans.first {
            !$0.protected && $0.plots.count > 1
                && hypot($0.segment.a.x - $0.segment.b.x, $0.segment.a.y - $0.segment.b.y) > 2
        })
        let reclaimed = Dictionary(uniqueKeysWithValues: world.plots.map { ($0.id, AbandonmentStage.reclaimed) })
        let roads = world.roadNetwork
        let target = CGPoint(x: (local.segment.a.x + local.segment.b.x) / 2,
                             y: (local.segment.a.y + local.segment.b.y) / 2)
        let arterial = try XCTUnwrap(roads.segments.first { $0.isArterial && $0.isHorizontal })
        let trunk = CGPoint(x: (arterial.a.x + arterial.b.x) / 2, y: arterial.a.y)

        var mixed = reclaimed
        mixed[try XCTUnwrap(local.plots.first)] = .maintained
        let first = CGPoint(x: (local.segment.a.x + target.x) / 2, y: (local.segment.a.y + target.y) / 2)
        let mixedGraph = CityMobilityGraph(network: roads, closures: frontages.closures(stages: frontages.stages(mixed)))
        XCTAssertNotNil(mixedGraph.path(centerline: [first, target]))

        let normal = CityMobilityGraph(network: roads)
        XCTAssertNotNil(normal.path(from: CityBridge.join, to: target))
        let closed = CityMobilityGraph(network: roads, closures: frontages.closures(stages: frontages.stages(reclaimed)))
        XCTAssertNil(closed.path(centerline: [first, target]))
        XCTAssertNil(closed.path(from: CityBridge.join, to: target))
        XCTAssertNotNil(closed.path(from: CityBridge.join, to: trunk))
    }

    func testResumeSettlesArrivalAndDepartureAndPublishesExactlyOneHandoff() throws {
        let scape = CityScape.build(snapshot: snapshot(count: 1))
        let placement = CitySceneStaticPaths(scape: scape).placement
        let plot = try XCTUnwrap(scape.plots.first)
        var system = CityVehicleSystem()
        system.reconcile(plot: plot, previous: [], current: ["ride-0"], queuedOrigins: [:], endedJobs: [], date: start, animate: true)
        func sample(_ offset: Double) -> CityVehicleFrame {
            system.frame(scape: scape, placement: placement, date: start + offset, reduceMotion: false, riverTempo: 1)
        }
        let initial = sample(0)
        XCTAssertEqual(system.lastTrafficSteps, 0)
        let car = try XCTUnwrap(initial.commuteByPlotID[plot.id]?.first)
        XCTAssertEqual(initial.assets[car.id]?.phase, .driving)
        let rolling = sample(0.8)
        XCTAssertLessThanOrEqual(system.lastTrafficSteps, CityVehicleSystem.maxTrafficSteps)
        XCTAssertNotEqual(rolling.assets[car.id]?.position, car.worldPosition)
        let resumed = sample(1800)
        XCTAssertEqual(system.lastTrafficSteps, 0)
        let asset = try XCTUnwrap(system.economy.vehicles[car.id])
        XCTAssertEqual(asset.phase, .parked)
        XCTAssertEqual(asset.position, asset.spot?.center)
        XCTAssertEqual(resumed.recentDropoffs.map(\.jobID), ["ride-0"])
        XCTAssertEqual(resumed.recentDropoffs.first?.position, asset.position)
        XCTAssertEqual(sample(1800).recentDropoffs, resumed.recentDropoffs)
        XCTAssertTrue(sample(1810).recentDropoffs.isEmpty)
        system.reconcile(plot: plot, previous: ["ride-0"], current: [], queuedOrigins: [:], endedJobs: ["ride-0"],
                         date: start + 1810, animate: true)
        XCTAssertEqual(sample(1810).assets[car.id]?.phase, .departing)
        XCTAssertNil(sample(3610).assets[car.id])
        XCTAssertEqual(system.lastTrafficSteps, 0)
    }

    func testBackfillPullsOutAlongsideWaitingCarsWithoutLosingIdentityOrPaint() throws {
        let scape = CityScape.build(snapshot: snapshot(count: 1))
        let plot = try XCTUnwrap(scape.plots.first)
        let job = try XCTUnwrap(plot.node.jobs.first)
        let parking = CitySceneStaticPaths(scape: scape).placement
        var system = CityVehicleSystem()
        let queue = ["first", "second", job.id, "fourth"].map {
            PendingJob(id: $0, user: job.user, name: job.name, reason: "Resources", limitSeconds: 10)
        }
        system.setQueue(queue, at: start, reduceMotion: false)
        func frame(_ time: Double) -> CityVehicleFrame {
            system.frame(scape: scape, placement: parking, date: start + time, reduceMotion: false, riverTempo: 1)
        }
        let waiting = frame(0).queue
        XCTAssertEqual(waiting.count, 4)
        XCTAssertEqual(Set(waiting.map(\.roadStyle)).count, 3)
        let waitingCar = try XCTUnwrap(waiting.first { $0.pendingJobID == job.id })
        let origins = system.promoteQueuedCars(for: [.jobStarted(job: job, plotIDs: [plot.id], fromQueue: true, isOwn: false)],
                                               scape: scape, at: start, reduceMotion: false)
        system.setQueue(queue.filter { $0.id != job.id }, at: start, reduceMotion: false)
        system.reconcile(plot: plot, previous: [], current: [job.id], queuedOrigins: origins[plot.id] ?? [:],
                         endedJobs: [], date: start, animate: true)
        let finish = CityVoxelVehicles.appearance(for: waitingCar).cacheKey
        for tick in 0...80 {
            let live = frame(Double(tick) / 30)
            let moving = try XCTUnwrap(live.commuteByPlotID[plot.id]?.first)
            XCTAssertEqual(moving.id, waitingCar.id)
            XCTAssertEqual(moving.roadStyleHash, waitingCar.roadStyleHash)
            XCTAssertEqual(CityVoxelVehicles.appearance(for: moving).cacheKey, finish)
            XCTAssertEqual(live.queue.prefix(2).map(\.worldPosition), waiting.prefix(2).map(\.worldPosition))
            for car in live.queue {
                XCTAssertFalse(car.groundFootprint.intersects(moving.groundFootprint))
            }
        }
        let parked = try XCTUnwrap(frame(1800).commuteByPlotID[plot.id]?.first)
        XCTAssertTrue(parked.parked)
        XCTAssertEqual(parked.id, waitingCar.id)
        XCTAssertEqual(CityVoxelVehicles.appearance(for: parked).cacheKey, finish)
    }

    func testFullLotAndQueueKeepOffsiteIdentitiesWithoutDoubleBooking() throws {
        let scape = CityScape.build(snapshot: snapshot(count: 3))
        let geometry = CitySceneStaticPaths(scape: scape).placement
        let site = try XCTUnwrap(scape.plots.first)
        let spot = try XCTUnwrap(geometry.commuteSpots[site.id]?.first)
        let parking = CityPlacementPlan(props: [], commuteSpots: [site.id: [spot]], fleetSpots: [:], occupiedBays: [],
                                        queueAnchors: Array(geometry.queueAnchors.prefix(1)))
        var system = CityVehicleSystem()
        let pending = (0..<3).map { PendingJob(id: "waiting-\($0)", user: "bob", name: "test", reason: "Resources", limitSeconds: 90) }
        system.setQueue(pending, at: start, reduceMotion: false)
        for plot in scape.plots.reversed() {
            system.reconcile(plot: plot, previous: [], current: Set(plot.node.jobs.map(\.id)), queuedOrigins: [:],
                             endedJobs: [], date: start, animate: true)
        }
        let first = system.frame(scape: scape, placement: parking, date: start, reduceMotion: false, riverTempo: 1)
        XCTAssertEqual(first.queue.count, 1)
        XCTAssertEqual(Set(first.assets.values.filter { $0.plotID == nil }.compactMap(\.jobID)), Set(pending.map(\.id)))
        XCTAssertEqual(first.assets.values.filter { $0.phase == .overflow }.count, 2)
        XCTAssertEqual(first.assets.values.compactMap(\.spot), [spot])
        XCTAssertEqual(Set(first.recentDropoffs.map(\.jobID)).count, 2)
        let final = system.frame(scape: scape, placement: parking, date: start + 1800, reduceMotion: false, riverTempo: 1)
        XCTAssertEqual(Set(first.assets.keys), Set(final.assets.keys))
        XCTAssertEqual(final.assets.values.filter { $0.phase == .parked }.count, 1)
        XCTAssertEqual(final.assets.values.filter { $0.phase == .overflow }.count, 2)
        XCTAssertEqual(final.commuteByPlotID.values.joined().map(\.worldPosition), [spot.center])
        XCTAssertEqual(Set((first.recentDropoffs + final.recentDropoffs).map(\.jobID)), ["ride-0", "ride-1", "ride-2"])
    }
}
