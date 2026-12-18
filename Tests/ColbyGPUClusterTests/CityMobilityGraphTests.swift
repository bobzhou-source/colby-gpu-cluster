import XCTest
@testable import ColbyGPUCluster
import CoreGraphics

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

    func testBlockedSeparationSlidesAlongGateWithoutCrossingIt() {
        let field = WorldField(w: 16, h: 16)
        var motion = Locomotion()
        motion.gatePiers = [CGRect(x: 9, y: 8, width: 1, height: 4)]
        var body = Locomotion.Body(id: 1, kind: .civilian, plot: 0, p: .init(10.01, 10, 0), hp: 1)
        let other = Locomotion.Body(id: 2, kind: .civilian, plot: 0, p: .init(10.15, 10, 0), hp: 1)
        motion.citizens = [body, other]
        motion.indexBodies([])
        XCTAssertTrue(motion.occupancy.overlapsDisc(body))
        motion.displace(&body, field, dt: Float(WorldClock.dt))
        XCTAssertGreaterThan(body.p.x, 10)
        XCTAssertGreaterThan(abs(body.p.y - 10), 0.01)
        XCTAssertTrue(motion.walkable(from: body.prev, to: body.p, field: field))
    }

    func testRightHandGradeAndSharedLaneLookupAcrossDifferentRouteOrigins() throws {
        let world = CityScape.build(snapshot: snapshot(count: 1))
        let graph = CityPathGraph(network: world.roadNetwork)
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
        let startZ = CityBridge.shared.surfaceZ(at: down.point(0))
        let crownZ = CityBridge.shared.surfaceZ(at: down.point(4))
        XCTAssertEqual(crownZ, CityBridge.deckCrownZ, accuracy: 1e-8)
        XCTAssertLessThan(startZ, crownZ)
        XCTAssertEqual(down.id, joined.edges.first?.id)
        XCTAssertNotEqual(down.id, up.id)
        let a = Locomotion.Lane(path: south, style: .van, cruise: 4, start: start)
        let b = Locomotion.Lane(path: north, style: .sedan, cruise: 4, start: start)
        let c = Locomotion.Lane(path: joined, style: .taxi, cruise: 4, start: start)
        var cars = [a, b, c]
        var reservations = CityTrafficControl.RoadState()
        let nearby = WorldSpace(cars.map(\.position))
        let rules = CityTrafficControl(network: .empty)
        let limits = rules.limits(["a", "b", "c"], &cars, state: &reservations, nearby: nearby,
                                  pedestrians: [], at: start, dt: 1 / 30)
        XCTAssertEqual(limits[0].gap, c.station - a.station - trafficHeadway(c.style, a.style), accuracy: 1e-8)
        XCTAssertEqual(limits[1].gap, .infinity)
        XCTAssertEqual(limits[2].gap, .infinity)
    }

    func testOnlyFullyReclaimedLocalFrontagesCloseAndArterialsStillRoute() throws {
        let world = CityScape.build(snapshot: snapshot(count: 4))
        let frontages = CityRoadFrontages(scape: world)
        let local = try XCTUnwrap(frontages.spans.first {
            !$0.protected && $0.plots.count > 1
                && hypot($0.segment.a.x - $0.segment.b.x, $0.segment.a.y - $0.segment.b.y) > 2
        })
        let reclaimed = Dictionary(uniqueKeysWithValues: world.plots.map { ($0.id, Wear(1)) })
        let roads = world.roadNetwork
        let target = CGPoint(x: (local.segment.a.x + local.segment.b.x) / 2,
                             y: (local.segment.a.y + local.segment.b.y) / 2)
        let arterial = try XCTUnwrap(roads.segments.first { $0.isArterial && $0.isHorizontal })
        let trunk = CGPoint(x: (arterial.a.x + arterial.b.x) / 2, y: arterial.a.y)

        var mixed = reclaimed
        mixed[try XCTUnwrap(local.plots.first)] = 0
        let first = CGPoint(x: (local.segment.a.x + target.x) / 2, y: (local.segment.a.y + target.y) / 2)
        let mixedGraph = CityPathGraph(network: roads, closures: frontages.closures(wear: frontages.wear(mixed)))
        XCTAssertNotNil(mixedGraph.path(centerline: [first, target]))

        let normal = CityPathGraph(network: roads)
        XCTAssertNotNil(normal.path(from: CityBridge.join, to: target))
        let closed = CityPathGraph(network: roads, closures: frontages.closures(wear: frontages.wear(reclaimed)))
        XCTAssertNil(closed.path(centerline: [first, target]))
        XCTAssertNil(closed.path(from: CityBridge.join, to: target))
        XCTAssertNotNil(closed.path(from: CityBridge.join, to: trunk))
    }

    func testPlantedFootFindsARealBerthAfterTheDriverLeavesItsLane() throws {
        let scape = CityScape.build(snapshot: snapshot(count: 1))
        let paths = CitySceneStaticPaths(scape: scape), plot = try XCTUnwrap(scape.plots.first)
        var system = CityVehicleSystem()
        system.reconcile(plot: plot, previous: [], current: ["ride-0"], queuedOrigins: [:], endedJobs: [], date: start, animate: false)
        func sample() -> CityVehicleFrame {
            system.frame(scape: scape, graph: paths.pathGraph, placement: paths.placement, date: start, reduceMotion: true, riverTempo: 1)
        }
        let parked = try XCTUnwrap(sample().commuteByPlotID[plot.id]?.first)
        XCTAssertTrue(parked.parked)
        let field = WorldField(scape: scape, paths: paths)
        let crashes = system.takeCrushed([parked.worldPosition], field: field)
        XCTAssertEqual(crashes.filter { $0.crushed && $0.id == parked.id }.count, 1)
        XCTAssertNil(sample().assets[parked.id])
        XCTAssertTrue(system.takeCrushed([parked.worldPosition], field: field).isEmpty)
    }

    func testResumeSettlesArrivalAndDepartureAndPublishesExactlyOneHandoff() throws {
        let scape = CityScape.build(snapshot: snapshot(count: 1))
        let paths = CitySceneStaticPaths(scape: scape), placement = paths.placement
        let plot = try XCTUnwrap(scape.plots.first)
        var system = CityVehicleSystem()
        system.reconcile(plot: plot, previous: [], current: ["ride-0"], queuedOrigins: [:], endedJobs: [], date: start, animate: true)
        func sample(_ offset: Double) -> CityVehicleFrame {
            system.frame(scape: scape, graph: paths.pathGraph, placement: placement, date: start + offset, reduceMotion: false, riverTempo: 1)
        }
        let initial = sample(0)
        XCTAssertEqual(system.lastTrafficSteps, 0)
        let car = try XCTUnwrap(initial.commuteByPlotID[plot.id]?.first)
        XCTAssertEqual(initial.assets[car.id]?.phase, .driving)
        let rolling = sample(3 * WorldClock.dt)
        XCTAssertEqual(system.lastTrafficSteps, 3 * CityVehicleSystem.laneSubsteps)
        XCTAssertNotEqual(rolling.assets[car.id]?.position, car.worldPosition)
        let resumed = sample(1800)
        XCTAssertEqual(system.lastTrafficSteps, (7200 - 3) * 4)
        let asset = try XCTUnwrap(resumed.assets[car.id])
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
        XCTAssertTrue(system.lastTrafficSteps.isMultiple(of: 4))
    }

    func testBackfillPullsOutAlongsideWaitingCarsWithoutLosingIdentityOrPaint() throws {
        let scape = CityScape.build(snapshot: snapshot(count: 1))
        let plot = try XCTUnwrap(scape.plots.first)
        let job = try XCTUnwrap(plot.node.jobs.first)
        let paths = CitySceneStaticPaths(scape: scape), parking = paths.placement
        var system = CityVehicleSystem()
        let queue = ["first", "second", job.id, "fourth"].map {
            PendingJob(id: $0, user: job.user, name: job.name, reason: "Resources", limitSeconds: 10)
        }
        func entries(_ jobs: [PendingJob]) -> [QueueLedger.Entry] {
            QueueLedger(snapshot: .init(generatedAt: start, nodes: [], pending: jobs), scape: scape, date: start).gpu
        }
        system.setQueue(entries(queue), at: start, reduceMotion: false)
        func frame(_ time: Double) -> CityVehicleFrame {
            system.frame(scape: scape, graph: paths.pathGraph, placement: parking, date: start + time, reduceMotion: false, riverTempo: 1)
        }
        let waiting = frame(0).queue
        XCTAssertEqual(waiting.count, 4)
        XCTAssertEqual(Set(waiting.map(\.roadStyle)).count, 3)
        let waitingCar = try XCTUnwrap(waiting.first { $0.pendingJobID == job.id })
        let origins = system.promoteQueuedCars(for: [.jobStarted(job: job, plotIDs: [plot.id], fromQueue: true, isOwn: false)],
                                               scape: scape, at: start, reduceMotion: false)
        system.setQueue(entries(queue.filter { $0.id != job.id }), at: start, reduceMotion: false)
        system.reconcile(plot: plot, previous: [], current: [job.id], queuedOrigins: origins[plot.id] ?? [:],
                         endedJobs: [], date: start, animate: true)
        let finish = CityVoxelVehicles.appearance(for: waitingCar).cacheKey
        for tick in 0...80 {
            let live = frame(Double(tick) * WorldClock.dt)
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
        let paths = CitySceneStaticPaths(scape: scape), geometry = paths.placement
        let site = try XCTUnwrap(scape.plots.first)
        let spot = try XCTUnwrap(geometry.commuteSpots[site.id]?.first)
        let parking = CityPlacementPlan(props: [], commuteSpots: [site.id: [spot]], fleetSpots: [:], occupiedBays: [],
                                        queueAnchors: Array(geometry.queueAnchors.prefix(1)))
        var system = CityVehicleSystem()
        let pending = (0..<3).map { PendingJob(id: "waiting-\($0)", user: "bob", name: "test", reason: "Resources", limitSeconds: 90) }
        system.setQueue(QueueLedger(snapshot: .init(generatedAt: start, nodes: [], pending: pending), scape: scape, date: start).gpu,
                        at: start, reduceMotion: false)
        for plot in scape.plots.reversed() {
            system.reconcile(plot: plot, previous: [], current: Set(plot.node.jobs.map(\.id)), queuedOrigins: [:],
                             endedJobs: [], date: start, animate: true)
        }
        let first = system.frame(scape: scape, graph: paths.pathGraph, placement: parking, date: start, reduceMotion: false, riverTempo: 1)
        XCTAssertEqual(first.queue.count, 1)
        XCTAssertEqual(Set(first.assets.values.filter { $0.plotID == nil }.compactMap(\.jobID)), Set(pending.map(\.id)))
        XCTAssertEqual(first.assets.values.filter { $0.phase == .overflow }.count, 2)
        XCTAssertEqual(first.assets.values.compactMap(\.spot), [spot])
        XCTAssertEqual(Set(first.recentDropoffs.map(\.jobID)).count, 2)
        let final = system.frame(scape: scape, graph: paths.pathGraph, placement: parking, date: start + 1800, reduceMotion: false, riverTempo: 1)
        XCTAssertEqual(Set(first.assets.keys), Set(final.assets.keys))
        XCTAssertEqual(final.assets.values.filter { $0.phase == .parked }.count, 1)
        XCTAssertEqual(final.assets.values.filter { $0.phase == .overflow }.count, 2)
        XCTAssertEqual(final.commuteByPlotID.values.joined().map(\.worldPosition), [spot.center])
        XCTAssertEqual(Set((first.recentDropoffs + final.recentDropoffs).map(\.jobID)), ["ride-0", "ride-1", "ride-2"])
    }
}

@MainActor
final class CityTurningTests: XCTestCase {
    func testBothLoopDirectionsVisitEveryYawWithoutSkippingAtSeam() {
        for sign in [CGFloat(1), -1] {
            let route = CityWorldDirector.RouteMetrics([(0, 0), (8, 0), (8, 8 * sign), (0, 8 * sign), (0, 0)])
            let path = CityPathGraph.Path(route, loops: true)
            var car = Locomotion.Lane(path: path, style: .van, cruise: 5, start: .distantPast)
            var bins = Set<Int>()
            let tick: CGFloat = 1 / 15
            for _ in 0..<180 {
                let before = car.heading, position = car.position
                car.advance(car.cruise * tick, dt: tick)
                let after = car.heading
                let turn = atan2(before.dx * after.dy - before.dy * after.dx, before.dx * after.dx + before.dy * after.dy)
                XCTAssertGreaterThanOrEqual(sign * turn, -1e-8)
                XCTAssertLessThanOrEqual(abs(turn), Locomotion.Lane.maxYawRate * tick + 1e-8)
                XCTAssertLessThanOrEqual(hypot(car.position.x - position.x, car.position.y - position.y), car.cruise * tick + 1e-8)
                let bin = CityVehicleHeading(direction: after).angle
                let change = abs(bin - CityVehicleHeading(direction: before).angle)
                XCTAssertLessThanOrEqual(min(change, 16 - change), 1)
                bins.insert(bin)
            }
            XCTAssertEqual(bins, Set(0..<16))
        }
    }

    func testTailBeamAlwaysPointsAwayFromNoseAndNeverFloodsNeighbourLane() throws {
        for bin in 0..<16 {
            let angle = CGFloat(bin) * .pi / 8
            let direction = CGVector(dx: cos(angle), dy: sin(angle))
            var car = CityVehicle(id: "test", x: 40, y: 40, kind: .commute(CalmCityStyle.ink), voxelDirection: direction)
            for braking in [false, true] {
                car.braking = braking
                var lights: [(radius: Float, power: Float, beam: Int?)] = []
                CityVoxelVehicles.forEachLight(for: car, headlightsOn: true) { _, _, radius, power, beam in
                    lights.append((radius, power, beam))
                }
                let tail = try XCTUnwrap(lights.first { $0.beam == ((bin + 8) * 16 & 255) })
                let head = try XCTUnwrap(lights.first { $0.beam == bin * 16 })
                XCTAssertEqual(tail.radius, braking ? 1.05 : 0.75, accuracy: 0.01)
                XCTAssertEqual(tail.power, braking ? 0.58 : 0.34, accuracy: 0.01)
                XCTAssertLessThan(tail.power, head.power)
                let nose = SIMD3<Float>(Float(direction.dx), Float(direction.dy), 0)
                let beam = CityPixelLight.direction(beam: try XCTUnwrap(tail.beam))
                XCTAssertEqual(CityPixelLighting.aperture(beam, -nose * 0.4, tail.radius), 0)
                XCTAssertGreaterThan(CityPixelLighting.aperture(beam, nose * 0.4, tail.radius), 0.8)
                let side = SIMD3<Float>(-nose.y, nose.x, 0)
                XCTAssertEqual(CityPixelLighting.aperture(-beam, side - nose * 1.2, head.radius), 0, "outside the 28° cone")
                XCTAssertGreaterThan(CityPixelLighting.aperture(-beam, side * 0.3 - nose * 2, head.radius), 0.5, "a wide cone, not a ruler stripe")
            }
        }
    }
}

@MainActor
final class CityNavGraphTests: XCTestCase {
    private var scape: CityScape { CityDioramaFixture.scape }
    private var paths: CitySceneStaticPaths { CityDioramaFixture.paths }
    private var graph: CityPathGraph { CityDioramaFixture.graph }

    func testReclaimedSpursMaskWalkwaysWithoutRenumberingNodesOrCuttingArterials() throws {
        let stages = paths.roadFrontages.wear(Dictionary(uniqueKeysWithValues:
            scape.plots.map { ($0.id, Wear(1)) }
        ))
        let closures = paths.roadFrontages.closures(wear: stages)
        let originalNode = try XCTUnwrap(graph.nodes.first {
            let point = CGPoint(x: $0.x, y: $0.y)
            return ($0.kind == .sidewalk || $0.kind == .crosswalk || $0.kind == .apron) && closures.blocks(point, point)
        })
        let navigation = WorldNavigation(survey: graph)
        navigation.update(closures)
        let closed = navigation.graph
        XCTAssertEqual(closed.nodes, graph.nodes)
        XCTAssertFalse(closed.isClear(point: CGPoint(x: originalNode.x, y: originalNode.y)))
        for node in closed.nodes {
            let point = CGPoint(x: node.x, y: node.y)
            if closures.blocks(point, point) { XCTAssertTrue(closed.neighbors[node.id].isEmpty) }
            for id in closed.neighbors[node.id] where id > node.id {
                let next = closed.nodes[id]
                XCTAssertFalse(closures.blocks(point, CGPoint(x: next.x, y: next.y)))
            }
        }
        let arterial = try XCTUnwrap(scape.roadNetwork.crosswalks.first { crossing in
            let (a, b) = crossing.landings
            return !closures.blocks(a, b) && graph.isClear(segmentFrom: a, to: b)
        })
        let (a, b) = arterial.landings
        let from = try XCTUnwrap(closed.nearestNode(to: a, kinds: [.sidewalk, .crosswalk]))
        let to = try XCTUnwrap(closed.nearestNode(to: b, kinds: [.sidewalk, .crosswalk]))
        XCTAssertNotEqual(from, to)
        let route = try XCTUnwrap(closed.path(from: from, to: to))
        let exits = Dictionary(uniqueKeysWithValues: zip(route, route.dropFirst()))
        XCTAssertEqual(closed.path(from: from, to: to) { exits[$0.id] == $1.id }, route)
        XCTAssertNil(closed.path(from: to, to: from) { exits[$0.id] == $1.id })
    }

    func testGraphIsConnectedAndEveryPlotHasADoorway() {
        let graph = self.graph
        XCTAssertGreaterThan(
            graph.nodes.count,
            100,
            "nodes=\(graph.nodes.count) hub=\(String(describing: graph.transitHub))"
        )
        XCTAssertEqual(graph.neighbors.count, graph.nodes.count)
        for (index, node) in graph.nodes.enumerated() {
            XCTAssertEqual(node.id, index)
        }
        guard let hub = graph.transitHub else {
            XCTFail("missing transit hub")
            return
        }
        XCTAssertEqual(graph.nodes[hub].kind, .transit)

        var seen = Set<Int>()
        var stack = [hub]
        while let id = stack.popLast() {
            guard seen.insert(id).inserted else { continue }
            stack.append(contentsOf: graph.neighbors[id])
        }
        XCTAssertEqual(seen.count, graph.nodes.count, "hub component \(seen.count) of \(graph.nodes.count)")

        for (index, list) in graph.neighbors.enumerated() {
            XCTAssertEqual(list, list.sorted())
            XCTAssertEqual(Set(list).count, list.count)
            for next in list {
                XCTAssertNotEqual(next, index)
                XCTAssertTrue(graph.neighbors[next].contains(index))
            }
        }

        var missing: [String] = []
        var misplaced: [String] = []
        for plot in scape.plots where !plot.isCivic {
            guard let id = graph.doorway(forPlot: plot.id) else {
                missing.append(plot.id)
                continue
            }
            let node = graph.nodes[id]
            let near = CGRect(x: plot.x - 1.5, y: plot.y - 1.5, width: plot.w + 3, height: plot.d + 3)
            if node.kind != .doorway || abs(node.z - CityScale.plotSlabHeight) > 0.01 || !near.contains(CGPoint(x: node.x, y: node.y)) {
                misplaced.append("\(plot.id)@\(node.x),\(node.y) z=\(node.z) \(node.kind)")
            }
        }
        XCTAssertTrue(missing.isEmpty, "missing doorways \(missing.prefix(12))")
        XCTAssertTrue(misplaced.isEmpty, "bad doorways \(misplaced.prefix(8))")
        XCTAssertNil(graph.islandLanding(forPlot: "no-such-plot"))
        XCTAssertNil(graph.doorway(forPlot: "no-such-plot"))
        for plot in scape.plots where plot.isCivic {
            XCTAssertNotNil(graph.islandLanding(forPlot: plot.id), "civic \(plot.id)")
        }
    }

    func testEveryIslandDeckIsWalkableAndReachedOnlyByAir() throws {
        let graph = self.graph
        for plot in scape.plots where plot.isCivic {
            let pad = try XCTUnwrap(graph.deckPad(forPlot: plot.id), plot.id), landing = try XCTUnwrap(graph.islandLanding(forPlot: plot.id))
            let door = try XCTUnwrap(graph.doorway(forPlot: plot.id)), ord = graph.nodes[pad].deckOrd
            XCTAssertNotEqual(ord, 0, plot.id)
            XCTAssertEqual(graph.nodes[pad].kind, .deckPad)
            XCTAssertTrue(graph.neighbors[pad].contains(landing), plot.id)
            XCTAssertTrue(graph.isAir(pad, landing))
            XCTAssertEqual(graph.mode(pad, landing) & CityPathGraph.walkMode, 0, "the canyon is crossed by shuttle, never on foot")
            XCTAssertEqual(graph.nodes[door].deckOrd, ord, "civic staff enter halls from the deck, not the canyon floor")
            var seen = Set<Int>(), stack = [door]
            while let id = stack.popLast() {
                guard seen.insert(id).inserted else { continue }
                stack += graph.neighbors[id].filter { !graph.isAir(id, $0) } }
            XCTAssertTrue(seen.contains(pad), "deck of \(plot.id) is one walkable component")
            XCTAssertTrue(seen.allSatisfy { graph.nodes[$0].deckOrd == ord }, "walk edges never leave deck \(plot.id)")
            XCTAssertGreaterThan(seen.count, 8, plot.id) }
    }

    func testParkingAislesConnectToSidewalksAndGPUDoorways() throws {
        let graph = self.graph
        let doorway = try XCTUnwrap(scape.plots.lazy.filter { !$0.isCivic }.compactMap { graph.doorway(forPlot: $0.id) }.first)
        XCTAssertFalse(scape.parkingLots.isEmpty)
        for lot in scape.parkingLots {
            let aisle = try XCTUnwrap(graph.nodes.first {
                $0.kind == .apron && lot.aisleRect.insetBy(dx: -0.001, dy: -0.001).contains(CGPoint(x: $0.x, y: $0.y))
            }, "\(lot.id) has no walkable aisle")
            XCTAssertEqual(aisle.z, 0, lot.id)
            let route = try XCTUnwrap(graph.path(from: aisle.id, to: doorway), "\(lot.id) is disconnected from the GPU city")
            XCTAssertTrue(route.contains { graph.nodes[$0].kind == .sidewalk }, "\(lot.id) has no route via a sidewalk")
        }
    }

}
