import CoreGraphics
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class TrafficTests: XCTestCase {
    func testShoulderObstacleClipsWideHullButNotNarrowHull() throws {
        let shoulder = WorldSpace.Closures(footprints: [CGRect(x: 4, y: 0.8, width: 1, height: 1)])
        let a = CGPoint.zero, b = CGPoint(x: 10, y: 0)
        XCTAssertNil(shoulder.padded(by: 0.7).firstHit(a, b))
        XCTAssertEqual(try XCTUnwrap(shoulder.padded(by: 1).firstHit(a, b)), 0.4, accuracy: 1e-6)
        XCTAssertFalse(shoulder.blocks(a, b))
    }

    func testW43FleetFormulas() {
        XCTAssertEqual([0, 1, 16, 160, 640, 3_200].map(CityFleet.carCount(population:)), [0, 1, 3, 30, 120, 600])
        XCTAssertEqual([0, 200_000_000, 2_000_000_000, 20_000_000_000].map(CityFleet.truckCount(ioBytesPerSecond:)), [2, 5, 12, 21])
        XCTAssertEqual(CityFleet.dispatchRate(band: 1, pulse: 1), 1 / 30, accuracy: 1e-12)
        XCTAssertEqual(CityFleet.berthCount(depth: 3.8), 4)
    }

    func testW43GarageRisesAndDrainsBeforeUnwinding() {
        var garage = CityGarage()
        for _ in 0..<8_825 { garage.step(demand: 33, stalls: 30, topInUse: false, dt: 1) }
        XCTAssertEqual(garage.levels, 2)
        XCTAssertEqual(garage.openLevels, 1, "An unfinished deck cannot accept reservations")
        XCTAssertEqual(garage.phase, .raising)
        let low = garage.deckTexels(level: 1)
        for _ in 0..<30 { garage.step(demand: 33, stalls: 30, topInUse: false, dt: 1) }
        XCTAssertEqual(garage.openLevels, 2)
        XCTAssertEqual(garage.deckTexels(level: 1), 32)
        XCTAssertLessThan(low, garage.deckTexels(level: 1))
        for _ in 0..<1_200 { garage.step(demand: 33, stalls: 30, topInUse: true, dt: 1) }
        XCTAssertEqual(garage.phase, .open, "A successful new deck must not make itself surplus")
        for _ in 0..<60 { garage.step(demand: 14, stalls: 30, topInUse: true, dt: 1) }
        XCTAssertEqual(garage.phase, .draining)
        XCTAssertEqual(garage.openLevels, 1, "The barricade stops new reservations, not the existing occupants")
        XCTAssertEqual(garage.deckTexels(level: 1), 32)
        for _ in 0..<16 { garage.step(demand: 14, stalls: 30, topInUse: false, dt: 1) }
        XCTAssertEqual(garage.phase, .lowering)
        XCTAssertLessThan(garage.deckTexels(level: 1), 32)
        for _ in 0..<16 { garage.step(demand: 14, stalls: 30, topInUse: false, dt: 1) }
        XCTAssertEqual(garage.levels, 1)
        XCTAssertEqual(garage.openLevels, 1)
    }

    func testSustainedSingleStallDeficitAddsOnlyTheNeededDeckAndReverses() {
        var garage = CityGarage()
        garage.observePressure(demand: 101, stalls: 100, seconds: 24 * 3600)
        XCTAssertEqual(garage.openLevels, 2)
        garage.observePressure(demand: 201, stalls: 100, seconds: 24 * 3600)
        XCTAssertEqual(garage.openLevels, 3)
        XCTAssertEqual(garage.deckTexels(level: 2), 2 * CityGarage.levelHeight)
        garage.observePressure(demand: 0, stalls: 100, seconds: 24 * 3600)
        XCTAssertEqual(garage.levels, 1)
        XCTAssertEqual(garage.phase, .open)
    }

    func testW43AdmissionLeavesOneSlotEvenForTrucks() {
        let length: CGFloat = 9.6 // five 1.9 u slots
        XCTAssertTrue(CityFleet.admits(length: length, occupancy: 2, weight: 2))
        XCTAssertFalse(CityFleet.admits(length: length, occupancy: 3, weight: 2))
        XCTAssertTrue(CityFleet.admits(length: length, occupancy: 3, weight: 1))
        XCTAssertFalse(CityFleet.admits(length: length, occupancy: 4, weight: 1))
    }

    func testW43HighwayBerthsStayPutWhenTheLeadCarMerges() throws {
        let grid = Self.grid()
        var fleet = CityFleet(network: .init(points: grid.points, links: grid.links, portals: [0],
                                             lots: grid.lots, curbs: grid.curbs, depot: grid.depot))
        let shoulder = [CGPoint(x: -3, y: -4), CGPoint(x: -3, y: -8), CGPoint(x: -3, y: -12)]
        fleet.step(dt: 0.25, population: 160, ioBytesPerSecond: 0, workplaces: [0], freight: [], crewAvailable: { _ in false })
        fleet.stageOverflow(shoulder[...])
        let initial = fleet.queueVehicles()
        XCTAssertEqual(initial.map(\.worldPosition), shoulder)
        for car in initial {
            guard case .queued = car.kind else { return XCTFail("Invisible in the queue render pass") }
        }
        let lead = try XCTUnwrap(initial.first)
        fleet.step(dt: 0.25, population: 160, ioBytesPerSecond: 0, workplaces: [0], freight: [])
        fleet.stageOverflow(shoulder[...])
        let merging = try XCTUnwrap(fleet.roadVehicles(alpha: 0).first(where: { $0.id == lead.id }))
        XCTAssertEqual(merging.worldPosition, lead.worldPosition)
        let remaining = fleet.queueVehicles()
        for car in initial.dropFirst() {
            XCTAssertEqual(remaining.first { $0.id == car.id }?.worldPosition, car.worldPosition)
        }
        XCTAssertFalse(remaining.contains { $0.worldPosition == lead.worldPosition })
        XCTAssertTrue(fleet.isConserved)
    }

    func testJunctionHandoffStartsAtTheLastRenderedRoadPose() throws {
        var fleet = CityFleet(network: Self.grid())
        for _ in 0..<80 {
            let prior = fleet.vehicles
            fleet.step(dt: 0.25, population: 160, ioBytesPerSecond: 0, workplaces: [3], freight: [])
            for v in fleet.vehicles.values {
                guard let old = prior[v.id], case .lane(let from) = old.place,
                      case .lane(let to) = v.place, from != to else { continue }
                let last = try XCTUnwrap(fleet.pose(old))
                let start = try XCTUnwrap(fleet.pose(v, alpha: 0))
                let mid = try XCTUnwrap(fleet.pose(v, alpha: 0.5))
                let end = try XCTUnwrap(fleet.pose(v))
                XCTAssertEqual(start.point, last.point)
                XCTAssertEqual(start.heading, last.heading)
                XCTAssertEqual(mid.point.x, (last.point.x + end.point.x) / 2, accuracy: 1e-6)
                XCTAssertEqual(mid.point.y, (last.point.y + end.point.y) / 2, accuracy: 1e-6)
                return
            }
        }
        XCTFail("The simulated commuters never traversed a junction")
    }

    func testW43NoGridlockUnderFreight() {
        let graph = Self.grid()
        var fleet = CityFleet(network: graph)
        let docks = graph.docks.keys.sorted()
        var speed = 0.0, samples = 0, worstStop = 0.0, deliveries = 0, commuterArrivals = 0
        for tick in 0..<2_400 {
            let elapsed = Double(tick) * 0.25
            let pulse = max(0, 1 - elapsed.truncatingRemainder(dividingBy: 300) / 20)
            let freight = docks.map { CityFleet.Freight(plotID: $0, depth: 4, band: 1, pulse: pulse) }
            fleet.step(dt: 0.25, population: 640, ioBytesPerSecond: 2_000_000_000, workplaces: [0, 1, 2, 3], freight: freight)
            guard fleet.isConserved, fleet.census.total == 132 else { return XCTFail("Vehicle ledger diverged at \(elapsed)s") }
            for v in fleet.vehicles.values where { if case .lane = v.place { return true }; return false }() {
                speed += Double(v.speed / v.kind.cruise); samples += 1
                worstStop = max(worstStop, v.stationary)
            }
            for event in fleet.events {
                if case let .arrived(id, sink) = event, let v = fleet.vehicles[id] {
                    if case .curb = sink, v.kind == .truck, v.returning { deliveries += 1 }
                    if case .stall = sink, v.kind == .car { commuterArrivals += 1 }
                }
            }
        }
        XCTAssertGreaterThan(deliveries, 10)
        XCTAssertGreaterThan(commuterArrivals, 30)
        XCTAssertGreaterThan(samples, 0)
        XCTAssertLessThanOrEqual(worstStop, 120)
        XCTAssertGreaterThanOrEqual(speed / Double(max(1, samples)), 0.3)

        // A changed demand target is not permission to delete a truck still on the road.
        var exits = Set<Int>(), retired = Set<Int>()
        for _ in 0..<1_800 {
            fleet.step(dt: 0.25, population: 0, ioBytesPerSecond: 0, workplaces: [], freight: [])
            guard fleet.isConserved else { return XCTFail("Retirement broke fleet conservation") }
            for event in fleet.events {
                if case let .exited(id) = event { exits.insert(id) }
                if case let .removed(id) = event { retired.insert(id) }
            }
            if fleet.census.total == 2 { break }
        }
        XCTAssertEqual(fleet.census.total, 2)
        XCTAssertGreaterThan(exits.intersection(retired).count, 20)
    }

    func testW44AmbulanceBarPhaseAndReducedMotion() {
        let bar = CityVoxelVehicles.ambulanceBar(seconds: 0.01, responding: 0.8, reduceMotion: false)
        XCTAssertTrue(bar.red)
        XCTAssertFalse(bar.blue)
        XCTAssertTrue(bar.white)
        let other = CityVoxelVehicles.ambulanceBar(seconds: 0.30, responding: 0.8, reduceMotion: false)
        XCTAssertFalse(other.red)
        XCTAssertTrue(other.blue)
        XCTAssertFalse(other.white)
        let steady = CityVoxelVehicles.ambulanceBar(seconds: 0.01, responding: 0.8, reduceMotion: true)
        XCTAssertTrue(steady.red && steady.blue)
        XCTAssertFalse(steady.white)
        XCTAssertFalse(CityVoxelVehicles.ambulanceBar(seconds: 0.01, responding: 0, reduceMotion: false).lit)
    }

    private static func grid() -> CityFleet.Network {
        typealias Network = CityFleet.Network
        let side = 5
        let points = (0..<(side * side)).map { i in CGPoint(x: (i % side) * 12, y: (i / side) * 12) }
        var edges: [Network.Link] = []
        for i in points.indices {
            for j in [i % side + 1 < side ? i + 1 : nil, i + side < points.count ? i + side : nil].compactMap({ $0 }) {
                edges.append(.init(from: i, to: j, length: 12, offset: 0.7))
                edges.append(.init(from: j, to: i, length: 12, offset: 0.7))
            }
        }
        let lots = [5, 10, 14, 22, 12].enumerated().map { lot, node in
            let p = points[node]
            let stalls = (0..<30).map { i in
                let x = p.x + CGFloat(i % 15) * 2.5, y = p.y + CGFloat(i / 15) * 4
                return CityParkingLot.Stall(center: .init(x: x, y: y), heading: .init(dx: 0, dy: 1),
                                            rect: .init(x: x - 1.25, y: y - 1.5, width: 2.5, height: 3))
            }
            return Network.Lot(id: "lot-\(lot)", node: node, stalls: stalls, rect: .init(x: p.x, y: p.y, width: 40, height: 7), aisle: p)
        }
        let curbs = [2, 6, 8, 16, 18, 23].flatMap { node in (0..<5).map { i in
            Network.Curb(node: node, point: .init(x: points[node].x + CGFloat(i) * 2.6, y: points[node].y + 2), heading: .init(dx: 1, dy: 0))
        } }
        let docks = Dictionary(uniqueKeysWithValues: (0..<6).map { ("dock-\($0)", Array(($0 * 5)..<(($0 + 1) * 5))) })
        return .init(points: points, links: edges, portals: [0, 4, 20, 24], lots: lots, curbs: curbs, docks: docks, depot: 4, gate: 17)
    }
}

/// Signals, STOP signs, stop bars and the right-of-way rules shared by every
/// road vehicle and walker, read from the real Colby and demo road networks.
@MainActor
final class CityTrafficControlTests: XCTestCase {
    private static let colbySnapshot = CityScenario.fixture(.colby, date: Date(timeIntervalSinceReferenceDate: 700_000_000))
    private static let colby: CityScape = CityScape.build(snapshot: colbySnapshot)
    private static let colbyPaths = CitySceneStaticPaths(scape: colby)

    func testOverheadGarageLeavesPlantedVergesAndCoversParkedCommuters() throws {
        let lot = try XCTUnwrap(Self.colby.parkingLots.first)
        let plan = CityFleet.Network.Lot(id: lot.id, node: 0, stalls: lot.stalls, rect: lot.rect, aisle: lot.aisleEntrance)
        var garage = CityGarage()
        garage.observePressure(demand: 3 * Double(lot.stalls.count), stalls: lot.stalls.count, seconds: 86_400)
        let rows = Array(repeating: Array(repeating: UInt8.zero, count: lot.stalls.count), count: garage.levels)
        let deck = CityFleet.LotModel(lot: plan, garage: garage, rows: rows).deckBounds
        for point in lot.treePositions + lot.lampPositions {
            XCTAssertFalse(deck.footprint.contains(point), "The slab must not grow through a lamp or tree")
        }
        for stall in lot.stalls {
            let car = CityVoxelVehicles.footprint(center: stall.center, heading: stall.heading, style: .serviceTruck)
            XCTAssertTrue(deck.footprint.contains(car))
            XCTAssertEqual(CityWorldBox.isBehind(car.cityBox(0, CityScale.Vehicle.serviceTruck.height), deck), true)
        }
    }
    func testCollapseDropsRubbleThatClosesRoute() throws {
        let city = Self.colby, paths = Self.colbyPaths, now = Self.colbySnapshot.generatedAt
        let simulation = CityWorldSimulation()
        simulation.reconcile(scape: city, date: now, reduceMotion: false, observation: .init(snapshot: Self.colbySnapshot))
        _ = simulation.frame(scape: city, staticPaths: paths, date: now, band: .street, reduceMotion: false)
        let agents = simulation.agentSystem(scape: city, staticPaths: paths)
        let ids = Set(agents.frames.map(\.id)), original = agents.navGraph
        XCTAssertFalse(ids.isEmpty)
        let intact = try XCTUnwrap(simulation.worldState)
        var tried = Set<BuildingID>()
        // Find a through sidewalk beside an actual building, with a second way around its block.
        for i in intact.field.buildings.keys.sorted() {
            guard let id = intact.field.buildings[i], tried.insert(id).inserted else { continue }
            var state = intact
            state.damage(id, by: 1)
            state.stepField()
            let mask = state.field.closures
            guard !mask.isEmpty else { continue }
            let navigation = WorldNavigation(survey: original)
            navigation.update(mask)
            let closed = navigation.graph
            let ends = original.nodes.filter { !closed.neighbors[$0.id].isEmpty && original.neighbors[$0.id] != closed.neighbors[$0.id] }
            for a in ends { for b in ends where b.id > a.id {
                guard let path = original.path(from: a.id, to: b.id),
                      original.polyline(path).cityEdges.contains(where: { mask.blocks($0, $1) }),
                      let detour = closed.path(from: a.id, to: b.id) else { continue }
                XCTAssertNotEqual(path, detour)
                XCTAssertFalse(closed.polyline(detour).cityEdges.contains { mask.blocks($0, $1) })
                XCTAssertTrue(state.log.events.contains(.collapsed(id)))
                XCTAssertEqual(state.field.rubble[i], 255)
                simulation.worldState = state
                let same = simulation.agentSystem(scape: city, staticPaths: paths)
                XCTAssertTrue(same === agents)
                XCTAssertEqual(Set(same.frames.map(\.id)), ids)
                XCTAssertEqual(same.navGraph.path(from: a.id, to: b.id), detour)
                let cars = try XCTUnwrap(simulation.worldState.field.pathGraph)
                XCTAssertEqual(cars.closures, same.navGraph.closures)
                XCTAssertEqual(cars.path(from: a.id, to: b.id), detour)
                XCTAssertNil(cars.path(centerline: original.polyline(path)))
                navigation.update(.empty)
                XCTAssertEqual(navigation.graph.path(from: a.id, to: b.id), path)
                XCTAssertEqual(closed.path(from: a.id, to: b.id), detour)
                return
            } }
        }
        XCTFail("No collapsed building closed a through route with a viable detour")
    }
    func testTowWorksOnSceneBeforeReopeningRoadAndReturnsToDepot() throws {
        let city = Self.colby, paths = Self.colbyPaths, now = Self.colbySnapshot.generatedAt
        let simulation = CityWorldSimulation()
        simulation.reconcile(scape: city, date: now, reduceMotion: false, observation: .init(snapshot: Self.colbySnapshot))
        func frame(_ t: Double) -> CityFrameState {
            simulation.frame(scape: city, staticPaths: paths, date: now + t, band: .street, reduceMotion: false)
        }
        let initial = frame(0), field = initial.directives.world.field
        let car = try XCTUnwrap(initial.vehicles.ambient.filter { car in
            guard let i = field.index(car.worldPosition) else { return false }
            return field.flags[i] & WorldField.road != 0 && !field.blocksDriving(i) && city.roadNetwork.segments.contains {
                $0.layer == .city && $0.isGrid && $0.hasSidewalks && $0.strip(half: $0.half).contains(car.worldPosition)
            }
        }.min { field.depot.cityDistance(to: $0.worldPosition) < field.depot.cityDistance(to: $1.worldPosition) })
        let cell = try XCTUnwrap(field.index(car.worldPosition)), p = field.center(cell)
        simulation.reconcile(scape: city, date: now + 0.1, reduceMotion: false,
                             observation: .init(snapshot: Self.colbySnapshot, crashes: [.init(cell: cell, id: car.id)]))
        let wreck = frame(0.25)
        XCTAssertFalse(wreck.vehicles.ambient.contains { $0.id == car.id }, "\(car.id) still driving despite wrecks \(wreck.directives.world.wrecks)")
        XCTAssertTrue(wreck.directives.world.field.closures.blocks(p, p))
        var state = try XCTUnwrap(simulation.worldState)
        var workedWhileBlocked = false, hauled = false
        for t in stride(from: 0.5, through: 90.0, by: WorldClock.dt) {
            state.advance(to: now + t)
            let tow = try XCTUnwrap(state.crews.first { $0.role == .tow })
            if let crash = state.wrecks[cell] {
                let hitched = crash.tow >= 0
                XCTAssertEqual(state.field.closures.blocks(p, p), !hitched)
                if hitched {
                    XCTAssertTrue(workedWhileBlocked)
                    XCTAssertEqual(Int(crash.tow), tow.slot)
                    XCTAssertEqual(tow.phase, .returning)
                    hauled = true
                } else {
                    XCTAssertFalse(hauled, "A returning tow must retain the same wreck")
                    if tow.phase == .working { workedWhileBlocked = true }
                }
            } else {
                XCTAssertTrue(hauled, "The wreck vanished before being hauled")
                XCTAssertEqual(tow.phase, .idle)
                XCTAssertFalse(state.field.closures.blocks(p, p))
                XCTAssertTrue(field.depot.contains(tow.position(1)))
                state.advance(to: now + t + 2)
                XCTAssertEqual(state.crews.first { $0.role == .tow }?.phase, .idle)
                XCTAssertTrue(state.wrecks.isEmpty)
                return
            }
        }
        XCTFail("Tow did not haul the wreck to the depot")
    }

    private func combatTraffic() -> (Date, CityWorldSimulation, CityWorldDirectives) {
        let now = Self.colbySnapshot.generatedAt, simulation = CityWorldSimulation()
        simulation.reconcile(scape: Self.colby, date: now, reduceMotion: false, observation: .init(snapshot: Self.colbySnapshot))
        return (now, simulation, trafficDirectives(simulation, now))
    }

    private func trafficDirectives(_ simulation: CityWorldSimulation, _ now: Date) -> CityWorldDirectives {
        simulation.frame(scape: Self.colby, staticPaths: Self.colbyPaths, date: now, band: .street, reduceMotion: false).directives
    }

    private func traffic(_ cars: inout CityVehicleSystem, at date: Date, _ directives: CityWorldDirectives) -> [CityVehicle] {
        cars.frame(scape: Self.colby, graph: Self.colbyPaths.pathGraph, placement: Self.colbyPaths.placement, date: date, reduceMotion: false,
                   riverTempo: 1, directives: directives).ambient
    }

    func testCombatPanicProposesOneCrashOnTheNextTick() throws {
        let (now, simulation, clear) = combatTraffic()
        var baseline = CityVehicleSystem()
        let cars = traffic(&baseline, at: now, clear)
        XCTAssertNil(baseline.takeCrash())
        for useImpulse in [false, true] {
            var combat = Locomotion()
            for car in cars {
                let p = car.worldPosition
                if useImpulse { combat.sites.append(p) }
                else { combat.spawn(.zombie, 0, SIMD3(Float(p.x), Float(p.y), 0)) }
            }
            simulation.worldState.motion = combat
            let threatened = trafficDirectives(simulation, now)
            var drivers = baseline
            for _ in 0..<3 { _ = traffic(&drivers, at: now, threatened) }
            var state = try XCTUnwrap(simulation.worldState)
            state.advance(to: now + WorldClock.dt) { _, _ in
                .init(crashes: drivers.takeCrash().map { [$0] } ?? [])
            }
            XCTAssertNil(drivers.takeCrash())
            XCTAssertEqual(state.wrecks.count, 1)
            let crash = try XCTUnwrap(state.wrecks.values.first)
            let car = try XCTUnwrap(cars.first { $0.id == crash.id })
            XCTAssertEqual(state.field.index(car.worldPosition), crash.cell)
            XCTAssertTrue(state.field.blocksDriving(crash.cell))
            let impact = state.field.center(crash.cell)
            XCTAssertFalse(state.motion.sites.contains { $0.cityDistance(impact) < 0.001 }, "A wreck's shock must not trigger another crash")
        }
    }

    func testLooseZombieOffCrosswalkBrakesOrWrecksByStoppingDistance() throws {
        let (now, simulation, clear) = combatTraffic(), field = clear.world.field
        var baseline = CityVehicleSystem()
        let cars = traffic(&baseline, at: now, clear)
        var free = baseline
        let moving = traffic(&free, at: now + WorldClock.dt, clear)
        func road(_ p: CGPoint) -> Bool {
            guard let i = field.index(p), !field.blocksDriving(i) else { return false }
            return field.flags[i] & (WorldField.road | WorldField.building | WorldField.barrier) == WorldField.road
        }
        for car in cars {
            guard case let .ambient(h, _, _) = car.kind, road(car.worldPosition),
                  let next = moving.first(where: { $0.id == car.id && !$0.braking }) else { continue }
            let travel = car.worldPosition.cityDistance(next.worldPosition), v = travel / WorldClock.dt
            guard v > 2, cars.allSatisfy({ $0.id == car.id || $0.worldPosition.cityDistance(car.worldPosition) > 6 }) else { continue }
            func ahead(_ factor: CGFloat) -> CGPoint {
                car.worldPosition.cityShift(h, car.roadStyle.length / 2 + 0.6 + factor * v * v / 18)
            }
            let near = ahead(0.75), far = ahead(1.75)
            guard road(near), road(far), Self.colby.trafficControl.occupied([near, far]).isEmpty,
                  let ord = field.plotRects.indices.dropFirst().first(where: {
                      !field.islandOrd[$0] && field.perimeterRects[$0].cityDistance(to: near) > 5
                  }) else { continue }
            for p in [far, near] {
                var combat = Locomotion(), drivers = baseline
                combat.spawn(.zombie, UInt16(ord), SIMD3(Float(p.x), Float(p.y), 0))
                simulation.worldState.motion = combat
                let hazard = trafficDirectives(simulation, now)
                let stopped = try XCTUnwrap(traffic(&drivers, at: now + WorldClock.dt, hazard).first { $0.id == car.id })
                XCTAssertTrue(stopped.braking)
                if p == far {
                    XCTAssertGreaterThan(stopped.worldPosition.cityDistance(car.worldPosition), 0)
                    XCTAssertLessThan(stopped.worldPosition.cityDistance(car.worldPosition), travel)
                    XCTAssertNil(drivers.takeCrash())
                } else {
                    XCTAssertEqual(stopped.worldPosition, car.worldPosition)
                    let proposal = try XCTUnwrap(drivers.takeCrash())
                    XCTAssertEqual(proposal.id, car.id)
                    XCTAssertEqual(proposal.cell, field.index(car.worldPosition))
                    XCTAssertNil(drivers.takeCrash())
                }
            }
            return
        }
        XCTFail("No isolated moving car with an open stretch of road")
    }

    func testCamperHandoffIsScopedToTheTaggedCampAndEndsWithItsLastBody() throws {
        let (now, simulation, clear) = combatTraffic(), paths = Self.colbyPaths
        let agents = simulation.agentSystem(scape: Self.colby, staticPaths: paths)
        let policy = CityWorldPolicy(night: 1, weatherTier: .calm, storm: false, wind: 0)
        let plots = Array(Self.colby.plots.prefix(2)), camp = 0
        let p = try XCTUnwrap(paths.campgrounds.first?.center)
        var drivers = CityAgentDrivers()
        let sites = Dictionary(uniqueKeysWithValues: plots.map { ($0.id, SiteState.Observation(occupancy: .free, lastConfirmedBusyAt: now)) })
        // Assign one crew per camp independently of which side of town the fixture plots occupy.
        drivers.roster.reconcile(plots, sites: sites, camps: plots.map { $0.footprint.cityCenter }, date: now)
        func visible(_ world: WorldSnapshot) -> Set<String> {
            agents.advance(to: now, drivers: drivers, world: world, policy: policy)
            return Set(agents.frames.filter(\.seatedCamper).map(\.id))
        }
        let all = visible(clear.world)
        let neighbors = Set(agents.frames.filter { $0.seatedCamper && p.cityDistance(.init(x: $0.x, y: $0.y)) > 3 }.map(\.id))
        XCTAssertEqual(all.count, 4)
        XCTAssertEqual(neighbors.count, 2)
        var state = try XCTUnwrap(simulation.worldState)
        for kind in [Locomotion.Kind.runner, .zombie] {
            state.motion.spawn(kind, 0, SIMD3(Float(p.x), Float(p.y), 0))
            state.motion.bodies[state.motion.bodies.count - 1].camp = camp
        }
        for _ in 0..<2 {
            XCTAssertEqual(visible(state.snapshot()), neighbors)
            state.motion.bodies.remove(at: try XCTUnwrap(state.motion.bodies.firstIndex { $0.camp == camp }))
        }
        XCTAssertEqual(visible(state.snapshot()), all)
    }

    func testRoadBodiesAndKaijuFeetStopAMovingCar() throws {
        let (now, simulation, clear) = combatTraffic(), field = clear.world.field
        var baseline = CityVehicleSystem()
        let before = traffic(&baseline, at: now, clear)
        var free = baseline
        let moving = traffic(&free, at: now + WorldClock.dt, clear)
        let car = try XCTUnwrap(before.first { c in
            let p = c.worldPosition.cityShift(c.voxelHeading.direction, 0.25)
            guard let cell = field.index(p), field.flags[cell] & (WorldField.road | WorldField.building | WorldField.barrier) == WorldField.road else { return false }
            return moving.contains { $0.id == c.id && !$0.braking && $0.worldPosition != c.worldPosition }
        })
        for foot in [false, true] {
            let p = car.worldPosition.cityShift(car.voxelHeading.direction, foot ? 2.4 : 0.25)
            var combat = Locomotion()
            if foot { combat.feet = [p] }
            else { combat.spawn(.runner, 0, SIMD3(Float(p.x), Float(p.y), 0)) }
            simulation.worldState.motion = combat
            let blocked = trafficDirectives(simulation, now)
            var drivers = baseline
            let stopped = try XCTUnwrap(traffic(&drivers, at: now + WorldClock.dt, blocked).first { $0.id == car.id })
            XCTAssertTrue(stopped.braking)
            XCTAssertEqual(stopped.worldPosition, car.worldPosition)
            XCTAssertNil(drivers.takeCrash())
        }
    }

    func testAmbientTrafficSlowsOnActualRoadRubble() throws {
        let (now, simulation, clear) = combatTraffic(), field = clear.world.field
        var baseline = CityVehicleSystem()
        let starting = traffic(&baseline, at: now, clear)
        var clearDrivers = baseline
        let arrived = traffic(&clearDrivers, at: now + WorldClock.dt, clear), threshold = 1.4 * WorldClock.dt + 0.002
        let (car, cell, unobstructed) = try XCTUnwrap(starting.lazy.compactMap { car -> (CityVehicle, Int, CGFloat)? in
            guard let i = field.index(car.worldPosition), field.flags[i] & WorldField.road != 0,
                  let ahead = arrived.first(where: { $0.id == car.id && !$0.braking }) else { return nil }
            let distance = car.worldPosition.cityDistance(ahead.worldPosition)
            return distance > threshold ? (car, i, distance) : nil
        }.first)
        simulation.worldState.field.depositRubble(cell, 40)
        let rubble = trafficDirectives(simulation, now)
        let slowed = try XCTUnwrap(traffic(&baseline, at: now + WorldClock.dt, rubble).first { $0.id == car.id })
        XCTAssertTrue(slowed.braking)
        XCTAssertGreaterThan(car.worldPosition.cityDistance(slowed.worldPosition), 0)
        XCTAssertLessThan(car.worldPosition.cityDistance(slowed.worldPosition), unobstructed)
    }

    func testGolemWalksFromItsBodyToClearGroundWithoutSnappingToTrafficLanes() throws {
        let field = WorldField(w: 72, h: 72), work = CGPoint(x: 48.3, y: 55.2)
        for from in [CGPoint(x: 31.3, y: 29.85), CGPoint(x: 31.9, y: 29.85)] {
            let route = CityPathGraph.walkerRoute(from: from, to: work, role: .golem, field: field)
            XCTAssertEqual(route.first?.start, from)
            XCTAssertEqual(route.last?.end, work)
            for (first, second) in zip(route, route.dropFirst()) { XCTAssertEqual(first.end, second.start) }
            for edge in route {
                let cell = try XCTUnwrap(field.index(edge.end))
                XCTAssertGreaterThanOrEqual(field.clearance(cell), CityScale.titanRadius)
            }
        }
    }

    func testFireCrewReopensBurningRoadRegardlessOfFrameCadence() throws {
        let city = Self.colby, start = Self.colbySnapshot.generatedAt
        let field = WorldField(scape: city, paths: Self.colbyPaths)
        // A midblock fire near the depot gives the crew time to reach it before burnout.
        let point = try XCTUnwrap(city.roadNetwork.segments.filter { $0.isGrid && $0.layer == .city && $0.hasSidewalks }
            .map { $0.point(along: ($0.range.lowerBound + $0.range.upperBound) / 2, offset: 0) }
            .min { field.depot.cityDistance(to: $0) < field.depot.cityDistance(to: $1) })
        let cell = try XCTUnwrap(field.index(point)), center = field.center(cell)
        func run(_ framesPerSample: Int) -> WorldSnapshot? {
            var state = WorldState(field: field)
            state.field.fuel[cell] = 255
            state.ignite(cell)
            state.advance(to: start)
            state.advance(to: start + WorldClock.dt)
            XCTAssertTrue(state.field.closures.blocks(center, center))
            for i in 1...(8 * framesPerSample) {
                state.advance(to: start + WorldClock.dt + 3 * Double(i) / Double(framesPerSample))
                if i.isMultiple(of: framesPerSample), state.field.water[cell] > 0, state.field.fire[cell] == 0 {
                    XCTAssertTrue(state.crews.contains { $0.role == .fire && $0.deployed })
                    XCTAssertFalse(state.field.closures.blocks(center, center))
                    return state.snapshot()
                }
            }
            return nil
        }
        let settled = try XCTUnwrap(run(1), "The fire went out without the crew reaching it")
        let smooth = try XCTUnwrap(run(12))
        XCTAssertEqual(settled.simTime, smooth.simTime)
        XCTAssertEqual(settled.field.water[cell], smooth.field.water[cell])
        XCTAssertEqual(settled.log.events, smooth.log.events)
    }

    private var control: CityTrafficControl { Self.colby.trafficControl }
    private let step: TimeInterval = 1.0 / 30
    private var reservations = CityTrafficControl.RoadState()

    // MARK: - Harness

    private struct Car {
        let id: String
        var driver: Locomotion.Lane
        var length: CGFloat { driver.style.length }
        var braking: Bool { driver.brake > 0 }
        var speed: CGFloat {
            get { driver.speed }
            set { driver.speed = newValue }
        }
        var position: CGPoint {
            get { driver.position }
            set { driver = Self.onLine(from: newValue, heading: driver.heading, style: driver.style, speed: driver.cruise) }
        }

        static func onLine(from p: CGPoint, heading h: CGVector, style: CityScale.Vehicle, speed: CGFloat) -> Locomotion.Lane {
            let route = CityWorldDirector.RouteMetrics([(p.x, p.y), (p.x + h.dx * 500, p.y + h.dy * 500)])
            return Locomotion.Lane(path: .init(route), style: style, cruise: speed, start: .distantPast, speed: speed)
        }
    }

    private func advance(_ cars: inout [Car], walkers: [CGPoint] = [], at date: Date) {
        advance(&cars, using: control, state: &reservations, walkers: walkers, at: date)
    }

    private func advance(_ cars: inout [Car], using street: CityTrafficControl,
                         state: inout CityTrafficControl.RoadState, walkers: [CGPoint] = [], at date: Date) {
        var drivers = cars.map(\.driver)
        let nearby = WorldSpace(drivers.map(\.position))
        let limits = street.limits(cars.map(\.id), &drivers, state: &state, nearby: nearby,
                                   pedestrians: street.occupied(walkers), at: date, dt: step)
        for i in cars.indices {
            drivers[i].advance(toward: limits[i], dt: step)
            cars[i].driver = drivers[i]
        }
    }

    private func along(_ point: CGPoint, _ approach: CityTrafficControl.Approach) -> CGFloat {
        point.x * approach.direction.dx + point.y * approach.direction.dy
    }

    private func car(_ id: String, on approach: CityTrafficControl.Approach, behindBar distance: CGFloat,
                     style: CityScale.Vehicle = .sedan, speed: CGFloat = 3) -> Car {
        let d = approach.direction
        let back = distance + style.length / 2
        let p = CGPoint(x: approach.stopLine.x - d.dx * back, y: approach.stopLine.y - d.dy * back)
        return Car(id: id, driver: Car.onLine(from: p, heading: d, style: style, speed: speed))
    }

    /// First instant at or after `from` when the approach turns `aspect`.
    private func onset(of aspect: CityTrafficControl.Aspect, approach: Int, from: Date) -> Date {
        var t = from
        while control.aspect(forApproach: approach, at: t) == aspect { t += step }
        while control.aspect(forApproach: approach, at: t) != aspect { t += step }
        return t
    }

    private var signalApproaches: [Int] {
        control.approaches.indices.filter { !control.approaches[$0].stopSign }
    }

    private func crosswalkAhead(of approach: CityTrafficControl.Approach) -> Int? {
        let d = approach.direction
        let probe = CityTrafficControl.stopBarWidth / 2 + CityTrafficControl.stopBarGap + CityRoadNetwork.crosswalkDepth / 2
        let point = CGPoint(x: approach.stopLine.x + d.dx * probe, y: approach.stopLine.y + d.dy * probe)
        return control.crosswalks.indices.first { control.crosswalks[$0].band.contains(point) }
    }

    private func walkSignalApproach(_ crosswalk: Int) -> Int? {
        guard let signal = control.walkSignals[crosswalk] else { return nil }
        return control.controls[signal].approaches.first {
            (control.approaches[$0].direction.dx == 0) == control.crosswalks[crosswalk].crossesHorizontal
        }
    }

    func testPhasesNeverGiveBothAxesGreenAndClearThroughAllRed() {
        XCTAssertEqual(CityTrafficControl.cycle, 18.4, accuracy: 1e-9)
        let offsets = Set(control.controls.map(\.phaseOffset))
        XCTAssertGreaterThan(offsets.count, 1)
        for item in control.controls where item.kind == .signal {
            let arcs = Dictionary(grouping: item.approaches, by: { control.approaches[$0].direction.dx != 0 })
            guard let ns = arcs[false]?.first, let ew = arcs[true]?.first else {
                XCTFail("signal lacks a controlled axis")
                continue
            }
            for time in stride(from: 0.005, to: 36.8, by: 0.01) {
                let date = Date(timeIntervalSinceReferenceDate: time - item.phaseOffset)
                let north = control.aspect(forApproach: ns, at: date)
                let east = control.aspect(forApproach: ew, at: date)
                let station = time.truncatingRemainder(dividingBy: 18.4)
                XCTAssertEqual(north, station < 7 ? .green : station < 8.6 ? .yellow : .red)
                XCTAssertEqual(east, station < 9.2 ? .red : station < 16.2 ? .green : station < 17.8 ? .yellow : .red)
            }
        }
    }

    func testCarHaltsBehindBarOnRedWithBrakeLightsThenGoesOnGreen() throws {
        let index = try XCTUnwrap(signalApproaches.first)
        let approach = control.approaches[index]
        var date = onset(of: .red, approach: index, from: Date(timeIntervalSinceReferenceDate: 5000))
        var cars = [car("lead", on: approach, behindBar: 7, style: .serviceTruck)]
        let bar = along(approach.stopLine, approach)
        while control.aspect(forApproach: index, at: date) == .red {
            advance(&cars, at: date)
            date += step
            let front = along(cars[0].position, approach) + cars[0].length / 2
            // The front bumper never reaches the white bar, let alone the zebra.
            XCTAssertLessThanOrEqual(front, bar - CityTrafficControl.stopBarWidth / 2, "nosed onto the stop bar at \(date)")
        }
        XCTAssertEqual(cars[0].speed, 0, accuracy: 0.001)
        XCTAssertTrue(cars[0].braking, "a car held at the bar shows brake lights")
        let front = along(cars[0].position, approach) + cars[0].length / 2
        XCTAssertGreaterThan(front, bar - 0.6, "stops at the bar, not far short of it")
        XCTAssertEqual(control.aspect(forApproach: index, at: date), .green)
        for _ in 0..<90 { advance(&cars, at: date); date += step }
        XCTAssertGreaterThan(along(cars[0].position, approach) - cars[0].length / 2, bar, "proceeds through on green")
        XCTAssertFalse(cars[0].braking)
    }

    func testTrailingCarQueuesBehindStoppedLeaderAtFollowingGap() throws {
        let index = try XCTUnwrap(signalApproaches.first)
        let approach = control.approaches[index]
        var date = onset(of: .red, approach: index, from: Date(timeIntervalSinceReferenceDate: 7000))
        let lead = CityScale.Vehicle.van, trail = CityScale.Vehicle.sedan
        let gap = trafficHeadway(lead, trail)
        var cars = [car("lead", on: approach, behindBar: 5, style: lead),
                    car("trail", on: approach, behindBar: 5 + lead.length + 0.55, style: trail, speed: 3.6)]
        XCTAssertGreaterThan(gap - (lead.length + trail.length) / 2, 0.25, "there is room between the two bumpers")
        while control.aspect(forApproach: index, at: date) == .red {
            advance(&cars, at: date)
            date += step
            let separation = along(cars[0].position, approach) - along(cars[1].position, approach)
            XCTAssertGreaterThanOrEqual(separation, gap - 0.02, "trailing car closed inside the following gap")
        }
        let separation = along(cars[0].position, approach) - along(cars[1].position, approach)
        XCTAssertEqual(cars[1].speed, 0, accuracy: 0.001)
        XCTAssertLessThan(separation, gap + 0.5, "queues snugly behind the leader")
        XCTAssertTrue(cars[1].braking)
        // Only one car owns the box at a time. Both must clear the stop
        // line in the same green, with no loss of headway during handoff.
        while control.aspect(forApproach: index, at: date) == .green {
            advance(&cars, at: date)
            date += step
            XCTAssertGreaterThanOrEqual(along(cars[0].position, approach) - along(cars[1].position, approach), gap - 0.02)
        }
        XCTAssertGreaterThan(along(cars[1].position, approach) - cars[1].length / 2, along(approach.stopLine, approach))
        XCTAssertGreaterThan(cars[1].speed, 1, "the queue discharges on green")
    }

    func testCarStopsForPedestrianOnCrosswalkThenResumes() throws {
        let index = try XCTUnwrap(signalApproaches.first { crosswalkAhead(of: control.approaches[$0]) != nil })
        let approach = control.approaches[index]
        let crosswalk = control.crosswalks[try XCTUnwrap(crosswalkAhead(of: approach))]
        var date = onset(of: .green, approach: index, from: Date(timeIntervalSinceReferenceDate: 9000))
        let d = approach.direction
        let probe = CityTrafficControl.stopBarWidth / 2 + CityTrafficControl.stopBarGap + CityRoadNetwork.crosswalkDepth / 2
        let walker = CGPoint(x: approach.stopLine.x + d.dx * probe, y: approach.stopLine.y + d.dy * probe)
        XCTAssertTrue(crosswalk.band.contains(walker))
        var cars = [car("yield", on: approach, behindBar: 6)]
        let nearEdge = min(along(CGPoint(x: crosswalk.band.minX, y: crosswalk.band.minY), approach),
                           along(CGPoint(x: crosswalk.band.maxX, y: crosswalk.band.maxY), approach))
        for _ in 0..<90 {
            XCTAssertEqual(control.aspect(forApproach: index, at: date), .green)
            advance(&cars, walkers: [walker], at: date)
            date += step
            XCTAssertLessThan(along(cars[0].position, approach) + cars[0].length / 2, nearEdge, "drove onto an occupied zebra")
        }
        XCTAssertEqual(cars[0].speed, 0, accuracy: 0.001)
        XCTAssertTrue(cars[0].braking)
        for _ in 0..<60 { advance(&cars, at: date); date += step }
        XCTAssertGreaterThan(along(cars[0].position, approach) - cars[0].length / 2, nearEdge, "resumes once the walker is across")
    }

    func testStopSignApproachPausesThenGoesOnAClearGap() throws {
        let index = try XCTUnwrap(control.approaches.indices.first { control.approaches[$0].stopSign })
        let approach = control.approaches[index]
        var date = Date(timeIntervalSinceReferenceDate: 11_000)
        var cars = [car("minor", on: approach, behindBar: 4)]
        let bar = along(approach.stopLine, approach)
        var stoppedFor: TimeInterval = 0
        var departed = false
        for _ in 0..<240 {
            advance(&cars, at: date)
            date += step
            let front = along(cars[0].position, approach) + cars[0].length / 2
            if cars[0].speed < 0.01, front > bar - 0.5 { stoppedFor += step }
            if front > bar + 1 { departed = true; break }
        }
        XCTAssertTrue(departed, "a clear STOP is served")
        XCTAssertGreaterThanOrEqual(stoppedFor, CityTrafficControl.stopSignDwell - step)
        XCTAssertLessThan(stoppedFor, CityTrafficControl.stopSignDwell + 0.5)
    }

    func testGreenDoesNotAdmitCarUntilDownstreamQueueClears() throws {
        let index = try XCTUnwrap(signalApproaches.first)
        let approach = control.approaches[index]
        let junction = control.controls[approach.control].intersection
        let date = onset(of: .green, approach: index, from: Date(timeIntervalSinceReferenceDate: 5000))
        var lead = car("enter", on: approach, behindBar: 0.14, style: .serviceTruck)
        lead.speed = 0
        var blocker = car("blocked", on: approach, behindBar: 0, style: .van, speed: 0)
        let reach = approach.crossHalf + CityRoadNetwork.crosswalkSetback + CityRoadNetwork.crosswalkDepth / 2 + blocker.length / 2 + 0.5
        let lateral = approach.laneOffset
        blocker.position = CGPoint(x: junction.point.x + approach.direction.dx * reach + approach.right.dx * lateral,
                                   y: junction.point.y + approach.direction.dy * reach + approach.right.dy * lateral)
        var cars = [lead, blocker]
        for tick in 0..<40 { advance(&cars, at: date + Double(tick) * step) }
        XCTAssertNil(reservations.owners[approach.control])
        XCTAssertEqual(cars.first?.position, lead.position)
        cars.removeLast()
        advance(&cars, at: date + 1.4)
        XCTAssertEqual(reservations.owners[approach.control]?.driver, lead.id)
        XCTAssertGreaterThan(cars[0].speed, 0)
    }

    func testOpposedSTOPRequestsHaveOneStableWinnerAndBothProgress() throws {
        let network = CityRoadNetwork(avenue: [], arterials: [
            CityRoad(points: [(380, 400), (420, 400)], halfWidth: 2, kind: .crossStreet)
        ], localStreets: [[(400, 380), (400, 420)]], localStreetRoles: [.block])
        let street = CityTrafficControl(network: network)
        let junction = try XCTUnwrap(street.controls.firstIndex { $0.kind == .stopSign && $0.approaches.count == 2 })
        let approaches = street.controls[junction].approaches.map { street.approaches[$0] }
        var vehicles = [car("z", on: approaches[0], behindBar: 0.14), car("a", on: approaches[1], behindBar: 0.14)]
        for i in vehicles.indices { vehicles[i].speed = 0 }
        var tickets = CityTrafficControl.RoadState()
        var observed: [String] = []
        for tick in 0..<330 {
            advance(&vehicles, using: street, state: &tickets,
                    at: Date(timeIntervalSinceReferenceDate: Double(tick) * step))
            if let winner = tickets.owners[junction]?.driver, observed.last != winner { observed.append(winner) }
            if tick < 29 { XCTAssertTrue(observed.isEmpty, "STOP dwell cannot be skipped") }
            if tick == 20 { vehicles.reverse() }
        }
        XCTAssertEqual(observed, ["a", "z"])
        XCTAssertNil(tickets.owners[junction])
        XCTAssertTrue(vehicles.allSatisfy { abs($0.position.y - 400) > 5 && $0.speed > 0 })
    }

    func testPedestrianWaitsAtCurbOnRedAndCrossesOnGreen() throws {
        let crosswalkIndex = try XCTUnwrap(control.walkSignals.firstIndex { $0 != nil })
        let parallel = try XCTUnwrap(walkSignalApproach(crosswalkIndex)), crosswalk = control.crosswalks[crosswalkIndex]
        let reach = crosswalk.roadHalf + CityRoadNetwork.landingOffset
        let route: [CGPoint] = crosswalk.crossesHorizontal
            ? [CGPoint(x: crosswalk.center.x, y: crosswalk.center.y - reach), CGPoint(x: crosswalk.center.x, y: crosswalk.center.y + reach)]
            : [CGPoint(x: crosswalk.center.x - reach, y: crosswalk.center.y), CGPoint(x: crosswalk.center.x + reach, y: crosswalk.center.y)]
        let length = 2 * reach, entry = reach - crosswalk.roadHalf
        func segment(from travelled: CGFloat, time: Double, endingAt end: Date) -> (distance: CGFloat, leftover: Double, waiting: Bool) {
            let p = route[0].cityShift(route[0].cityUnit(to: route[1]), travelled)
            return control.stepSegment(from: p, to: route[1], length: length - travelled, speed: 0.9, time: time, endingAt: end)
        }
        func walk(from travelled: CGFloat, at start: Date, seconds: Double) -> (travelled: CGFloat, waited: Double, enteredOnRed: Bool) {
            var t = start, distance = travelled, waited = 0.0, enteredOnRed = false
            while t < start + seconds && distance < length - 1e-8 {
                let before = distance
                let result = segment(from: distance, time: step, endingAt: t + step)
                distance += result.distance
                if result.waiting { waited += step }
                if before < entry, distance >= entry, control.aspect(forApproach: parallel, at: t + step) != .green {
                    enteredOnRed = true
                }
                t += step
            }
            return (distance, waited, enteredOnRed)
        }
        let red = onset(of: .red, approach: parallel, from: Date(timeIntervalSinceReferenceDate: 13_000))
        // Red the whole time: waits on the curb, never steps onto the zebra.
        let held = walk(from: 0, at: red, seconds: 4)
        XCTAssertEqual(held.travelled, entry - CityTrafficControl.curbWait, accuracy: 0.001)
        XCTAssertGreaterThan(held.waited, 3)
        XCTAssertFalse(held.enteredOnRed)
        // Waiting through red, then across on the parallel green.
        let full = walk(from: 0, at: red, seconds: CityTrafficControl.cycle + 4)
        XCTAssertEqual(full.travelled, length, accuracy: 0.001)
        XCTAssertFalse(full.enteredOnRed)
        // One long step (a sleeping app catching up) obeys the same signal.
        let jump = segment(from: 0, time: CityTrafficControl.cycle + 4, endingAt: red + CityTrafficControl.cycle + 4)
        XCTAssertEqual(jump.distance, length, accuracy: 0.001)
        XCTAssertGreaterThan(jump.leftover, 0)
        XCTAssertEqual(jump.leftover, CityTrafficControl.cycle + 4 - (full.waited + Double(length / 0.9)), accuracy: 0.1)
        // A walker already on the zebra when the walk ends finishes crossing.
        let midway = walk(from: entry + 0.4, at: red, seconds: 9)
        XCTAssertEqual(midway.travelled, length, accuracy: 0.001)
    }

    func testColbyMultiGPUJobDispatchesOnePhysicalCarToItsPrimaryAllocation() throws {
        let snapshot = Self.colbySnapshot
        let start = snapshot.generatedAt
        var before = snapshot
        let n16 = try XCTUnwrap(before.nodes.firstIndex { $0.name == "n16" })
        let job = try XCTUnwrap(before.nodes[n16].jobs.first)
        before.nodes[n16].jobs = []
        before.pending.insert(PendingJob(id: job.id, user: job.user, name: job.name, reason: "Resources",
                                         limitSeconds: job.limitSeconds, gpuRequests: job.gpuRequests), at: 0)

        let scape = Self.colby
        let paths = Self.colbyPaths
        let plots = scape.plots.filter { $0.node.name == "n16" }
        XCTAssertEqual(plots.count, 4)
        let director = CityWorldSimulation()
        director.reconcile(scape: CityScape.build(snapshot: before), date: start - 1, reduceMotion: false,
                           observation: .init(snapshot: before))
        let staged = director.frame(scape: scape, staticPaths: paths, date: start - 0.1, band: .city, reduceMotion: false)
        let dispatchedID = try XCTUnwrap(staged.vehicles.queue.first { $0.pendingJobID == job.id }?.id)
        director.reconcile(scape: scape, date: start, reduceMotion: false, observation: .init(snapshot: snapshot))

        let primary = try XCTUnwrap(scape.allocations.primaryPlotID(for: job.id))
        var seenJobPlots: Set<String> = []
        var reachedBridge = false
        for tick in 0...180 {
            let date = start + Double(tick) * 0.2
            let frame = director.frame(scape: scape, staticPaths: paths, date: date, band: .city, reduceMotion: false)
            let cars = plots.flatMap { plot in
                let cars = frame.vehicles.commuteByPlotID[plot.id] ?? []
                if cars.contains(where: { !$0.parked && ($0.id == dispatchedID || $0.id == "\(plot.id)|\(job.id)") }) {
                    seenJobPlots.insert(plot.id)
                }
                return cars.filter { !$0.parked }
            }
            let allIDs = frame.vehicles.queue.map(\.id) + cars.map(\.id)
            XCTAssertEqual(Set(allIDs).count, allIDs.count, "unique physical cars at tick \(tick)")
            let assigned = frame.vehicles.assets.values.filter { $0.jobID == job.id }
            XCTAssertEqual(assigned.map(\.id), [dispatchedID])
            XCTAssertEqual(assigned.first?.plotID, primary)
            if cars.contains(where: { $0.id == dispatchedID && abs($0.x - CityRoadNetwork.commuteLaneEntry.x) < 0.1
                && $0.y >= CityRoadNetwork.commuteLaneEntry.y && $0.y < CityBridge.join.y }) {
                reachedBridge = true
            }
            for (i, a) in cars.enumerated() {
                for b in cars[(i + 1)...] {
                    let sa = a.roadStyle, sb = b.roadStyle
                    XCTAssertFalse(trafficBodiesOverlap(
                        a.worldPosition, a.voxelHeading.direction, sa.length, sa.width,
                        b.worldPosition, b.voxelHeading.direction, sb.length, sb.width, padding: -0.02
                    ), "\(a.id) and \(b.id) overlap at tick \(tick)")
                }
            }
        }
        XCTAssertTrue(reachedBridge)
        XCTAssertEqual(seenJobPlots, [primary])
    }

    func testJobConvoyPaintVariesAndOnlyOwnerUsesMarigold() throws {
        let marigold: UInt32 = 0xe1a42b
        let peers = (100..<148).map { id in
            CityVehicle(id: "\(id)", x: 0, y: 0, kind: .queued(carColorRGB(for: "\(id)")), commuteStyleSeed: id % 10)
        }
        let paints = Set(peers.map { CityVoxelVehicles.appearance(for: $0).paint })
        XCTAssertEqual(paints.count, 6, "All coat families survive the mix of car bodies")
        XCTAssertFalse(paints.contains(marigold))

        let start = Self.colbySnapshot.generatedAt
        let identity = ClusterIdentity(clusterUsername: "qzhou29", localUsername: "test")
        let jobs = try [("n15", true), ("n16", false)].map { host, own in
            try XCTUnwrap(Self.colbySnapshot.nodes.first { $0.name == host }?.jobs.first { identity.isOwn($0.user) == own })
        }
        let tickets = jobs.map {
            PendingJob(id: $0.id, user: $0.user, name: $0.name, reason: "Resources", limitSeconds: $0.limitSeconds,
                       gpuRequests: [.init(type: nil, count: 1)])
        }
        let waiting = ClusterSnapshot(generatedAt: start, nodes: Self.colbySnapshot.nodes, pending: tickets)
        let scape = Self.colby, placement = Self.colbyPaths.placement
        let ledger = QueueLedger(snapshot: waiting, scape: scape, date: start)
        var system = CityVehicleSystem()
        system.setQueue(ledger.gpu, own: identity, at: start, reduceMotion: true)
        let queued = system.frame(scape: scape, graph: Self.colbyPaths.pathGraph, placement: placement, date: start, reduceMotion: true, riverTempo: 1).queue

        system.setQueue([], own: identity, at: start, reduceMotion: true)
        for job in jobs {
            let id = try XCTUnwrap(scape.allocations.primaryPlotID(for: job.id))
            let plot = try XCTUnwrap(scape.plots.first { $0.id == id })
            system.reconcile(plot: plot, previous: [], current: [job.id], queuedOrigins: [:], endedJobs: [], date: start, animate: false)
        }
        let running = system.frame(scape: scape, graph: Self.colbyPaths.pathGraph, placement: placement, date: start + 1, reduceMotion: true, riverTempo: 1)
        for job in jobs {
            let queuedCar = try XCTUnwrap(queued.first { $0.pendingJobID == job.id })
            let asset = try XCTUnwrap(running.assets.values.first { $0.jobID == job.id })
            let car = try XCTUnwrap(running.commuteByPlotID.values.lazy.flatMap { $0 }.first { $0.id == asset.id })
            let queuedPaint = CityVoxelVehicles.appearance(for: queuedCar).paint
            XCTAssertEqual(CityVoxelVehicles.appearance(for: car).paint, queuedPaint, "The car keeps its coat when the job starts")
            if job.user == "qzhou29" { XCTAssertEqual(queuedPaint, marigold) }
            else { XCTAssertNotEqual(queuedPaint, marigold) }
        }
    }

    func testLocalLaneClearanceAndBridgeGrounding() {
        let halfVehicle = CityScale.Vehicle.serviceTruck.width / 2
        for role in [CityLocalStreetRole.block, .civic] {
            let half = role.halfWidth
            let lane = CityRoadNetwork.rightLaneOffset(half: half, marking: .street)
            XCTAssertGreaterThan(lane - halfVehicle, 0.015, "opposing pickups must clear the safe swept-body margin")
            XCTAssertLessThan(lane + halfVehicle, half, "a pickup must not ride the outer curb")
        }
        let deck = CGPoint(x: CityBridge.deck.midX, y: CityBridge.crownY)
        let heading = CGVector(dx: 0, dy: 1)
        let coat = RGB(r: 90, g: 100, b: 115)
        let kinds: [CityVehicle.Kind] = [.queued(coat), .commute(coat), .pickup,
                                         .ambient(direction: heading, forward: true, brightness: 1)]
        for kind in kinds {
            let north = CityBridge.approachRamps[0], south = CityBridge.approachRamps[1]
            let stations = [north.minY - 0.1, north.midY, north.maxY, deck.y, south.minY, south.midY, south.maxY + 0.1]
            let heights = stations.map { y -> CGFloat in
                let car = CityVehicle(id: "crossing", x: deck.x, y: y, kind: kind)
                let z = CityBridge.shared.surfaceZ(at: car.worldPosition)
                XCTAssertEqual(car.surfaceZ, z, accuracy: 0.000_01)
                XCTAssertEqual(CityVoxelVehicles.depthBox(for: car).minZ, z, accuracy: 0.000_01)
                return car.surfaceZ
            }
            XCTAssertEqual(heights[0], 0)
            XCTAssertGreaterThan(heights[1], 0)
            XCTAssertGreaterThan(heights[2], heights[1])
            XCTAssertGreaterThan(heights[3], heights[2])
            XCTAssertGreaterThan(heights[3], heights[4])
            XCTAssertGreaterThan(heights[4], heights[5])
            XCTAssertGreaterThan(heights[5], 0)
            XCTAssertEqual(heights[6], 0)
        }
        let passingFerry = CityVehicle(id: "ferry", x: deck.x, y: deck.y,
                                       kind: .ferry(ahead: deck, behind: deck, station: 0.5))
        XCTAssertEqual(passingFerry.surfaceZ, 0)
    }

    func testLiveWorldHonorsWalkSignalsAndKeepsCarsApart() {
        let scape = Self.colby
        let paths = Self.colbyPaths
        let director = CityWorldSimulation()
        let start = Self.colbySnapshot.generatedAt
        // Keep Colby's scheduler load and pedestrian roster, but isolate
        // ordinary right-of-way from the high-queue evacuation vignette.
        let policy = CityWorldPolicy(night: 0, weatherTier: .active, storm: false, wind: 0.2)
        let sky = CityWorldDirector.Sky(policy: policy, signals: CityMythicSignals(tier: .active),
                                        date: start, showcase: nil, reduceMotion: false)
        director.reconcile(scape: scape, date: start, reduceMotion: false, observation: .init(snapshot: Self.colbySnapshot))
        let bands = control.crosswalks.indices.compactMap { i in walkSignalApproach(i).map { (i, $0) } }
        var previous: [String: CGPoint] = [:]
        var previousCars: [String: CGPoint] = [:]
        var waits = 0, braking = 0, overlaps = Set<String>(), stoppedOnZebra = 0
        for tick in 0..<400 {
            let date = start.addingTimeInterval(Double(tick) * WorldClock.dt)
            let frame = director.frame(scape: scape, staticPaths: paths, date: date, band: .city,
                                       reduceMotion: false, sky: sky)
            for agent in frame.agents {
                let now = CGPoint(x: agent.x, y: agent.y)
                if agent.reasonText == "Waiting for the walk signal" { waits += 1 }
                if let before = previous[agent.id] {
                    for (band, parallel) in bands where control.crosswalks[band].band.contains(now)
                        && !control.crosswalks[band].band.insetBy(dx: -0.05, dy: -0.05).contains(before) {
                        // Figures interpolate the previous completed fixed tick.
                        let showed = stride(from: -2 * WorldClock.dt, through: -WorldClock.dt, by: 0.005).contains {
                            control.aspect(forApproach: parallel, at: date.addingTimeInterval($0)) == .green
                        }
                        XCTAssertTrue(showed, "\(agent.id) stepped onto zebra \(band) on red")
                    }
                }
                previous[agent.id] = now
            }
            let cars = frame.vehicles.ambient + frame.vehicles.commuteByPlotID.values.flatMap { $0.filter { !$0.parked } }
            braking += cars.filter(\.braking).count
            for car in cars {
                defer { previousCars[car.id] = car.worldPosition }
                guard car.braking, let before = previousCars[car.id],
                      hypot(car.worldPosition.x - before.x, car.worldPosition.y - before.y) < 0.001 else { continue }
                let style = car.roadStyle
                for crosswalk in control.crosswalks {
                    let band = crosswalk.band
                    if trafficBodiesOverlap(car.worldPosition, car.voxelHeading.direction, style.length, style.width,
                                            CGPoint(x: band.midX, y: band.midY), CGVector(dx: 1, dy: 0),
                                            band.width, band.height, padding: -0.02) {
                        stoppedOnZebra += 1
                        XCTFail("\(car.id) stopped on zebra \(band) at \(car.worldPosition) tick \(tick)")
                    }
                }
            }
            for (i, a) in cars.enumerated() {
                let sa = a.roadStyle
                for b in cars[(i + 1)...] {
                    let sb = b.roadStyle
                    if trafficBodiesOverlap(a.worldPosition, a.voxelHeading.direction, sa.length, sa.width,
                                            b.worldPosition, b.voxelHeading.direction, sb.length, sb.width, padding: -0.06) {
                        overlaps.insert("\(a.id)/\(b.id) @\(tick)") }
                }
            }
        }
        XCTAssertGreaterThan(waits, 0, "someone waits for a walk signal")
        XCTAssertGreaterThan(braking, 0, "someone brakes for a light, sign, walker or queue")
        XCTAssertTrue(overlaps.isEmpty, "road vehicles overlap: \(overlaps.sorted())")
        XCTAssertEqual(stoppedOnZebra, 0, "stopped cars wait behind the stop bar, never on the zebra")
    }

    func testFourSimultaneousApproachesClearTheJunction() throws {
        let network = CityRoadNetwork(avenue: [], arterials: [
            CityRoad(points: [(380, 400), (420, 400)], halfWidth: 3, kind: .boulevard),
            CityRoad(points: [(400, 380), (400, 420)], halfWidth: 2, kind: .crossStreet)
        ], localStreets: [], localStreetRoles: [])
        let street = CityTrafficControl(network: network)
        var tickets = CityTrafficControl.RoadState()
        let junction = try XCTUnwrap(street.controls.first { $0.kind == .signal && $0.approaches.count == 4 })
        let arms = junction.approaches.map { street.approaches[$0] }
        var cars = arms.enumerated().map { car("driver-\($0.offset)", on: $0.element, behindBar: 0.25) }
        for i in cars.indices { cars[i].speed = 0 }
        let start = Self.colbySnapshot.generatedAt
        var cleared = Set<String>()
        for tick in 0..<1800 {
            advance(&cars, using: street, state: &tickets, at: start.addingTimeInterval(Double(tick) * step))
            for (vehicle, arm) in zip(cars, arms) {
                let progress = along(vehicle.position, arm) - along(junction.intersection.point, arm)
                if progress > vehicle.length { cleared.insert(vehicle.id) }
            }
            if cleared.count == cars.count { break }
        }
        XCTAssertEqual(cleared, Set(cars.map(\.id)))
    }

}
