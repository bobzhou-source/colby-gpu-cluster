import SwiftUI
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class TrafficTests: XCTestCase {
    private static let colbySnapshot = CityScenario.fixture(.colby, date: Date(timeIntervalSinceReferenceDate: 700_000_000))
    private static let colby: CityScape = CityScape.build(snapshot: colbySnapshot)
    private var control: CityTrafficControl { Self.colby.trafficControl }
    func testShoulderObstacleClipsWideHullButNotNarrowHull() throws {
        let shoulder = WorldSpace.Closures(footprints: [CGRect(x: 4, y: 0.8, width: 1, height: 1)])
        let a = CGPoint.zero, b = CGPoint(x: 10, y: 0)
        XCTAssertNil(shoulder.padded(by: 0.7).firstHit(a, b))
        XCTAssertEqual(try XCTUnwrap(shoulder.padded(by: 1).firstHit(a, b)), 0.4, accuracy: 1e-6)
        XCTAssertFalse(shoulder.blocks(a, b))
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

    func testAdmissionLeavesOneSlotEvenForTrucks() {
        let length: CGFloat = 9.6 // five 1.9 u slots
        XCTAssertTrue(CityFleet.admits(length: length, occupancy: 2, weight: 2))
        XCTAssertFalse(CityFleet.admits(length: length, occupancy: 3, weight: 2))
        XCTAssertTrue(CityFleet.admits(length: length, occupancy: 3, weight: 1))
        XCTAssertFalse(CityFleet.admits(length: length, occupancy: 4, weight: 1))
    }

    func testOverheadGarageLeavesPlantedVergesAndCoversParkedCommuters() throws {
        let lot = try XCTUnwrap(Self.colby.parkingLots.first)
        let plan = CityFleet.Network.Lot(id: lot.id, node: 0, stalls: lot.stalls, rect: lot.rect, aisle: lot.aisleEntrance)
        var garage = CityGarage()
        garage.observePressure(demand: 3 * Double(lot.stalls.count), stalls: lot.stalls.count, seconds: 86_400)
        let rows = Array(repeating: Array(repeating: UInt8.zero, count: lot.stalls.count), count: garage.levels)
        let deck = CityFleet.LotModel(lot: plan, garage: garage, rows: rows).deckBounds
        XCTAssertGreaterThan(CityScale.world(CityGarage.levelHeight - CityGarage.slabDepth), CityScale.Vehicle.serviceTruck.height)
        for point in lot.treePositions + lot.lampPositions {
            XCTAssertFalse(deck.footprint.contains(point), "The slab must not grow through a lamp or tree")
        }
        for stall in lot.stalls {
            let car = CityVoxelVehicles.footprint(center: stall.center, heading: stall.heading, style: .serviceTruck)
            XCTAssertTrue(deck.footprint.contains(car))
            XCTAssertEqual(CityWorldBox.isBehind(car.cityBox(0, CityScale.Vehicle.serviceTruck.height), deck), true)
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
            for time in [0.005, 6.999, 7.001, 8.599, 8.601, 9.199, 9.201, 16.199, 16.201, 17.799, 17.801, 18.399, 18.401] {
                let date = Date(timeIntervalSinceReferenceDate: time - item.phaseOffset)
                let north = control.aspect(forApproach: ns, at: date)
                let east = control.aspect(forApproach: ew, at: date)
                let station = time.truncatingRemainder(dividingBy: 18.4)
                XCTAssertEqual(north, station < 7 ? .green : station < 8.6 ? .yellow : .red)
                XCTAssertEqual(east, station < 9.2 ? .red : station < 16.2 ? .green : station < 17.8 ? .yellow : .red)
            }
        }
    }

    /// Drives random one-way trips on an empty road. A trip's length is a sum of rounded pieces: arriving must
    /// not depend on the steps adding up to it exactly, and a car must keep its speed where a straight runs into a bend.
    func testTripsArriveAndKeepTheirSpeedThroughBends() {
        var random = SplitMix64(state: 7), stuck = 0, slowest: CGFloat = 1
        let dt: CGFloat = 1 / 16
        func leg() -> CGFloat { 4 + CGFloat(random.next() >> 40) / 16_777_216 * 9 }
        for trip in 0..<300 {
            var points = [(CGFloat, CGFloat)](), x: CGFloat = 0, y: CGFloat = 0
            for i in 0..<5 { points.append((x, y)); if i.isMultiple(of: 2) { x += leg() } else { y += random.next().isMultiple(of: 2) ? leg() : -leg() } }
            var car = Locomotion.Lane(path: .init(.init(points)), style: .sedan, cruise: 3 + CGFloat(trip % 5), start: .distantPast)
            for _ in 0..<2_000 where !car.finished {
                let target = min(car.desiredSpeed, car.speed + 2.4 * dt)
                car.advance(target * dt, dt: dt)
                if !car.finished { slowest = min(slowest, car.speed / target) }
            }
            if !car.finished { stuck += 1 }
        }
        XCTAssertEqual(stuck, 0, "trips that never arrive")
        XCTAssertGreaterThan(slowest, 0.9, "a smooth joint must not cost speed")
    }

    /// Two junctions with less than a car's length to wait between them: a car that turned off at the first
    /// must not run into the second while the traffic there has its green. Whoever is on a junction has been let in.
    func testCarsTakeCloseJunctionsWithoutWedging() {
        let control = self.control, lines = control.approaches, start = Date(timeIntervalSinceReferenceDate: 0)
        func isAcross(_ a: CGVector, _ b: CGVector) -> Bool { abs(a.dot(b)) < 0.1 }
        func lane(_ points: [CGPoint]) -> Locomotion.Lane {
            .init(path: .init(.init(points.map { ($0.x, $0.y) })), style: .sedan, cruise: 3.4, start: .distantPast) }
        var driven = 0, touched: Set<String> = [], stuck: Set<String> = [], unasked: Set<String> = []
        for second in lines {
            let way = second.direction
            guard let first = lines.first(where: { a in let d = a.stopLine.toward(second.stopLine)
                      return a.control != second.control && a.direction == way && (1..<9).contains(d.dot(way)) && abs(d.cross(way)) < 0.1 }) else { continue }
            for side in lines where side.control == first.control && isAcross(side.direction, way) {
                let corner = side.stopLine.cityShift(side.direction, side.stopLine.toward(second.stopLine).dot(side.direction))
                for across in lines where across.control == second.control && isAcross(across.direction, way) {
                    driven += 1
                    for back in [9, 14, 19] as [CGFloat] { for offset in stride(from: 0, to: CityTrafficControl.cycle, by: 3.1) {
                        var cars = [lane([side.stopLine.cityShift(side.direction, -9), corner, second.stopLine.cityShift(way, 14)]),
                                    lane([across.stopLine.cityShift(across.direction, -back), across.stopLine.cityShift(across.direction, 14)])]
                        var state = CityTrafficControl.RoadState()
                        let name = "\(side.stopLine) to \(second.stopLine), \(across.stopLine) from \(back) at \(offset)"
                        for n in 0..<720 where !cars.allSatisfy(\.finished) {
                            let limits = control.limits(["a", "b"], &cars, state: &state, nearby: WorldSpace(cars.map(\.position)), pedestrians: [],
                                                        at: start + offset + Double(n) / 12, dt: 1 / 12)
                            for i in cars.indices where !cars[i].finished { cars[i].advance(toward: limits[i], dt: 1 / 12) }
                            for (id, car) in zip(["a", "b"], cars) where !car.finished { for j in [first.control, second.control] {
                                let x = control.controls[j].intersection, p = car.position
                                if abs(p.x - x.point.x) < x.verticalHalf, abs(p.y - x.point.y) < x.horizontalHalf, state.owners[j]?.driver != id { unasked.insert("\(id): \(name)") } } }
                            if cars.allSatisfy({ !$0.finished }), trafficBodiesOverlap(cars[0].position, cars[0].heading, cars[0].style.length, cars[0].style.width,
                                                                                       cars[1].position, cars[1].heading, cars[1].style.length, cars[1].style.width) { touched.insert(name) }
                        }
                        if !cars.allSatisfy(\.finished) { stuck.insert(name) }
                    } }
                }
            }
        }
        XCTAssertGreaterThan(driven, 0, "the city has no such pair")
        XCTAssertEqual(unasked.count, 0, "on a junction without a claim: \(unasked.sorted().prefix(3))")
        XCTAssertEqual(touched.count, 0, "cars driving through each other: \(touched.sorted().prefix(3))")
        XCTAssertEqual(stuck.count, 0, "somebody waits for ever: \(stuck.sorted().prefix(3))")
    }

    /// A response truck out and back over a route with corners: even steps along each stretch, and home where it started.
    func testTruckDrivesEachStretchEvenlyAndComesHome() {
        let corners = [CGPoint(x: 0, y: 0), .init(x: 10.3, y: 0), .init(x: 10.3, y: 8.7), .init(x: 21.9, y: 8.7)]
        let route = CityPathGraph.Edge.rounded(zip(corners, corners.dropFirst()).map { .init($0, $1, reversing: false) })
        var truck = Crew(slot: 0, role: .fire, reserve: 0, lane: route[0])
        truck.approach(route, nearby: false)
        XCTAssertEqual(route.filter { $0.curvature != 0 }.count, 2)
        func drive(until end: Crew.Phase) -> [[CGFloat]] {
            var stretches: [[CGFloat]] = [], last = truck.lane.id
            for n in 1...200 where truck.phase != end {
                Locomotion.step(&truck, at: Double(n) * WorldClock.dt)
                if truck.phase == end { break }
                if stretches.isEmpty || truck.lane.id != last { stretches.append([]); last = truck.lane.id }
                stretches[stretches.count - 1].append(truck.s - truck.prevS)
            }
            return stretches
        }
        for end in [Crew.Phase.onScene, .idle] {
            let stretches = drive(until: end)
            XCTAssertEqual(truck.phase, end)
            XCTAssertEqual(stretches.count, route.count)
            for steps in stretches { XCTAssertEqual(steps.min()!, steps.max()!, accuracy: 0.001, "a hitch at a joint") }
            if end == .onScene { truck.depart(0) }
        }
        XCTAssertLessThan(truck.position(1).cityDistance(corners[0]), 0.001)
    }

    func testLocalLaneClearanceAndBridgeGrounding() {
        let halfVehicle = CityScale.Vehicle.serviceTruck.width / 2
        for role in [CityLocalStreetRole.block, .civic] {
            let half = role.halfWidth
            let lane = CityRoadNetwork.rightLaneOffset(half: half, marking: .street)
            XCTAssertGreaterThan(lane - halfVehicle, 0.015, "opposing pickups must clear the safe swept-body margin")
            XCTAssertLessThan(lane + halfVehicle, half, "a pickup must not ride the outer curb")
        }
        let crown = CGPoint(x: CityBridge.deck.midX, y: CityBridge.crownY)
        let heading = CGVector(dx: 0, dy: 1)
        let coat = RGB(r: 90, g: 100, b: 115)
        let kinds: [CityVehicle.Kind] = [.queued(coat), .commute(coat), .pickup,
                                         .ambient(direction: heading, forward: true, brightness: 1)]
        for kind in kinds {
            let deck = CityBridge.deck, ramp = CityBridge.rampLength
            let north = CGRect(x: deck.minX, y: deck.minY - ramp, width: deck.width, height: ramp), south = CGRect(x: deck.minX, y: deck.maxY, width: deck.width, height: ramp)
            let stations = [north.minY - 0.1, north.midY, north.maxY, crown.y, south.minY, south.midY, south.maxY + 0.1]
            let heights = stations.map { y -> CGFloat in
                let car = CityVehicle(id: "crossing", x: crown.x, y: y, kind: kind)
                let z = CityBridge.shared.surfaceZ(at: car.worldPosition)
                XCTAssertEqual(car.surfaceZ, z, accuracy: 0.000_01)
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
        let passingFerry = CityVehicle(id: "ferry", x: crown.x, y: crown.y,
                                       kind: .ferry(ahead: crown, behind: crown, station: 0.5))
        XCTAssertEqual(passingFerry.surfaceZ, 0)
    }

    func testFullSurveyKeepsBuildingsAndStallsOffRoads() {
        let city = Self.colby, roads = city.roadNetwork
        let asphalt = roads.segments.filter { $0.isGrid && $0.visible(above: city.worldLayout.valley) }
            .map { roads.asphaltRect(for: $0) }
        XCTAssertFalse(asphalt.isEmpty)
        var footprints = [CGRect]()
        for plot in city.plots where !plot.isCivic {
            for building in plot.buildings {
                let rect = building.footprint(at: plot.footprint.origin)
                XCTAssertTrue(plot.footprint.contains(rect), plot.id)
                XCTAssertFalse(asphalt.contains { rect.intersects($0) }, plot.id)
                XCTAssertFalse(footprints.contains { rect.intersects($0) }, plot.id)
                footprints.append(rect)
            }
        }
        XCTAssertFalse(footprints.isEmpty)
        XCTAssertFalse(city.parkingLots.isEmpty)
        XCTAssertFalse(city.parkingBays.isEmpty)
        let truck = CityScale.Vehicle.serviceTruck
        let fleet = CityFleet.Network(scape: city)
        XCTAssertTrue(fleet.docks.values.contains { !$0.isEmpty }, "Freight needs curb berths clear of live lanes")
        for bay in city.parkingBays {
            XCTAssertTrue(roads.segments.contains { road in
                guard road.isGrid, road.contains(bay.roadAccess) else { return false }
                let offset = abs(road.cross(bay.center) - road.cross(road.a))
                let lane = CityRoadNetwork.rightLaneBounds(half: road.half, marking: road.marking)
                return offset + truck.width / 2 < road.half && offset - truck.width / 2 > lane.upperBound
            }, "The whole parked truck must fit between the travel lane and curb")
        }
        for lot in city.parkingLots {
            for stall in lot.stalls {
                let vehicle = CityVoxelVehicles.footprint(center: stall.center, heading: stall.heading, style: .sedan)
                XCTAssertTrue(lot.rect.contains(vehicle), lot.id)
                XCTAssertFalse(footprints.contains { vehicle.intersects($0) }, lot.id)
                XCTAssertFalse(asphalt.contains { vehicle.intersects($0) }, lot.id)
            }
        }
    }

    func testReservedParkingDoesNotClipSlabsOrOtherBays() {
        let paths = SmallCity.paths, plan = paths.placement
        let registered = paths.occupancy.footprints.filter { $0.tag == .parkedCar }.map(\.rect)
        let reserved = plan.commuteSpots.values.flatMap { $0 } + Array(plan.fleetSpots.values)
        XCTAssertFalse(reserved.isEmpty)
        XCTAssertEqual(reserved.count, registered.count)
        for (index, spot) in reserved.enumerated() {
            XCTAssertTrue(registered.contains(spot.footprint))
            XCTAssertFalse(SmallCity.scape.plots.contains { $0.footprint.intersects(spot.footprint) })
            XCTAssertFalse(reserved.dropFirst(index + 1).contains { $0.footprint.intersects(spot.footprint) })
            XCTAssertEqual(spot.surfaceZ, 0)
        }
    }

    func testStreetFurnitureStandsWhollyOnOneSurfaceAndOffAsphalt() {
        let paths = SmallCity.paths, plots = SmallCity.scape.plots
        let roads: Set<WorldSpace.Statics.Tag> = [.road, .avenue, .parkingLot, .parkingDriveway]
        let asphalt = paths.occupancy.footprints.filter { roads.contains($0.tag) }.map(\.rect)
        XCTAssertFalse(paths.placement.props.isEmpty)
        for prop in paths.placement.props {
            let rect = prop.rotatedFootprintRect
            XCTAssertFalse(asphalt.contains { $0.intersects(rect) }, "\(prop.kind) at \(rect)")
            if let plot = plots.first(where: { $0.footprint.intersects(rect) }) {
                XCTAssertFalse(plot.isCivic)
                XCTAssertTrue(plot.footprint.cityInset(CityPlacementResolver.slabEdgeInset).contains(rect))
                XCTAssertEqual(prop.z, CityPlacementResolver.slabZ)
            } else {
                XCTAssertEqual(prop.z, 0)
            }
        }
    }
}
