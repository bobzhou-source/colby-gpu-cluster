import CoreGraphics
import XCTest
@testable import ColbyGPUCluster

/// Signals, STOP signs, stop bars and the right-of-way rules shared by every
/// road vehicle and walker, read from the real Colby and demo road networks.
@MainActor
final class CityTrafficControlTests: XCTestCase {
    private static let colbySnapshot = CityRenderHarness.colbySnapshot(date: Date(timeIntervalSinceReferenceDate: 700_000_000))
    private static let colby: CityScape = CityScape.build(snapshot: colbySnapshot)
    private static let colbyPaths = CitySceneStaticPaths(scape: colby)
    private var control: CityTrafficControl { Self.colby.trafficControl }
    private let step: TimeInterval = 1.0 / 30
    private var reservations = CityTrafficControl.Reservations()

    // MARK: - Harness

    private struct Car {
        var position: CGPoint
        let heading: CGVector
        let length: CGFloat
        let width: CGFloat
        var speed: CGFloat
        let cruise: CGFloat
        var memory = CityTrafficMemory()
        let id: String

        var participant: CityTrafficParticipant {
            CityTrafficParticipant(id: id, position: position, heading: heading, length: length, speed: speed, cruise: cruise, width: width)
        }
    }

    /// One step of exactly the decide/apply engine the vehicle system runs.
    private func advance(_ cars: inout [Car], walkers: [CGPoint] = [], at date: Date) {
        let participants = cars.map(\.participant)
        let occupied = control.crosswalkOccupancy(walkers)
        var memory = cars.map(\.memory)
        let decisions = control.decisions(for: participants, memory: &memory, reservations: &reservations,
                                          occupied: occupied, date: date, dt: step)
        for index in cars.indices {
            cars[index].memory = memory[index]
            cars[index].speed = CityTrafficControl.apply(decisions[index], speed: cars[index].speed,
                                                         memory: &cars[index].memory, dt: step)
            cars[index].position.x += cars[index].heading.dx * cars[index].speed * CGFloat(step)
            cars[index].position.y += cars[index].heading.dy * cars[index].speed * CGFloat(step)
        }
    }

    private func along(_ point: CGPoint, _ approach: CityTrafficControl.Approach) -> CGFloat {
        point.x * approach.direction.dx + point.y * approach.direction.dy
    }

    private func car(_ id: String, on approach: CityTrafficControl.Approach, behindBar distance: CGFloat,
                     style: CityScale.Vehicle = .sedan, speed: CGFloat = 3) -> Car {
        let d = approach.direction
        let back = distance + style.length / 2
        return Car(position: CGPoint(x: approach.stopLine.x - d.dx * back, y: approach.stopLine.y - d.dy * back),
                   heading: d, length: style.length, width: style.width, speed: speed, cruise: speed, id: id)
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

    // MARK: - Derivation and clock

    func testControlsAreDerivedFromIntersectionsInBothWorlds() {
        for (name, scape) in [("colby", Self.colby), ("demo", CityDioramaFixture.scape)] {
            let traffic = scape.trafficControl
            XCTAssertGreaterThan(traffic.signalCount, 0, name)
            XCTAssertGreaterThan(traffic.stopSignCount, 0, name)
            for control in traffic.controls {
                let h = control.intersection.horizontalHalf, v = control.intersection.verticalHalf
                XCTAssertTrue(scape.roadNetwork.intersections.contains(control.intersection), name)
                switch control.kind {
                case .signal:
                    XCTAssertTrue(h >= 1.5 && v >= 1.5, "\(name) signal at \(control.intersection.point)")
                    XCTAssertGreaterThanOrEqual(control.approaches.count, 3, name)
                case .stopSign:
                    XCTAssertTrue(min(h, v) < 1.5 && max(h, v) >= 1.5, "\(name) stop at \(control.intersection.point)")
                    // Only the minor street stops.
                    for index in control.approaches {
                        XCTAssertNotEqual(traffic.approaches[index].axis, control.majorAxis, name)
                    }
                }
                for index in control.approaches {
                    let approach = traffic.approaches[index]
                    // The stop bar sits behind the zebra, on the right-hand half-lane.
                    for crosswalk in traffic.crosswalks {
                        XCTAssertFalse(crosswalk.band.intersects(approach.bar), "\(name) bar \(approach.bar) overlaps zebra")
                    }
                    let lateral = (approach.stopLine.x - control.intersection.point.x) * approach.right.dx
                        + (approach.stopLine.y - control.intersection.point.y) * approach.right.dy
                    XCTAssertGreaterThan(lateral, 0, name)
                    XCTAssertLessThan(lateral, approach.roadHalf, name)
                }
            }
        }
    }

    func testPhasesNeverGiveBothAxesGreenAndClearThroughAllRed() {
        XCTAssertEqual(CityTrafficControl.cycle, 18.4, accuracy: 1e-9)
        var lastGreen: (axis: CityTrafficControl.Axis, end: Double)?
        var t = 0.0
        while t < CityTrafficControl.cycle * 2 {
            let phase = CityTrafficControl.phase(atCycleTime: t)
            let ns = phase.aspect(for: .northSouth), ew = phase.aspect(for: .eastWest)
            XCTAssertTrue(ns == .red || ew == .red, "both axes moving at \(t): \(phase)")
            for axis in [CityTrafficControl.Axis.northSouth, .eastWest] where phase.aspect(for: axis) == .green {
                if let lastGreen, lastGreen.axis != axis {
                    // Yellow then all-red separate opposing greens.
                    XCTAssertGreaterThanOrEqual(t - lastGreen.end, CityTrafficControl.yellowDuration + CityTrafficControl.allRedDuration - 0.02)
                }
                lastGreen = (axis, t)
            }
            t += 0.01
        }
        let durations = CityTrafficControl.Phase.allCases.map(\.duration)
        XCTAssertEqual(durations, [7.0, 1.6, 0.6, 7.0, 1.6, 0.6])
        // Staggered, but every real intersection still honors the same rule.
        let offsets = Set(control.controls.map(\.phaseOffset))
        XCTAssertGreaterThan(offsets.count, 1)
        for (index, item) in control.controls.enumerated() where item.kind == .signal {
            for sample in stride(from: 0.0, to: CityTrafficControl.cycle, by: 0.05) {
                let date = Date(timeIntervalSinceReferenceDate: 1000 + sample)
                let moving = item.approaches.filter { control.aspect(forApproach: $0, at: date) != .red }
                XCTAssertLessThanOrEqual(Set(moving.map { control.approaches[$0].axis }).count, 1, "control \(index) at \(sample)")
                // Walkers only cross with their parallel traffic's green.
                for crosswalk in control.crosswalks.indices where control.crosswalkSignals[crosswalk]?.control == index {
                    guard control.walkAllowed(crosswalk: crosswalk, at: date) else { continue }
                    let axis = control.crosswalkSignals[crosswalk]!.axis
                    XCTAssertEqual(control.phase(for: index, at: date).aspect(for: axis), .green)
                }
            }
        }
    }

    // MARK: - Vehicles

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
        XCTAssertTrue(cars[0].memory.braking, "a car held at the bar shows brake lights")
        let front = along(cars[0].position, approach) + cars[0].length / 2
        XCTAssertGreaterThan(front, bar - 0.6, "stops at the bar, not far short of it")
        XCTAssertEqual(control.aspect(forApproach: index, at: date), .green)
        for _ in 0..<90 { advance(&cars, at: date); date += step }
        XCTAssertGreaterThan(along(cars[0].position, approach) - cars[0].length / 2, bar, "proceeds through on green")
        XCTAssertFalse(cars[0].memory.braking)
    }

    func testCarAlreadyPastTheBarClearsTheIntersectionOnRed() throws {
        let index = try XCTUnwrap(signalApproaches.first)
        let approach = control.approaches[index]
        var date = onset(of: .red, approach: index, from: Date(timeIntervalSinceReferenceDate: 5000))
        var cars = [car("late", on: approach, behindBar: -1.0)]
        for _ in 0..<30 { advance(&cars, at: date); date += step }
        XCTAssertEqual(cars[0].speed, 3, accuracy: 0.001, "a car beyond the bar keeps going")
    }

    func testTrailingCarQueuesBehindStoppedLeaderAtFollowingGap() throws {
        let index = try XCTUnwrap(signalApproaches.first)
        let approach = control.approaches[index]
        var date = onset(of: .red, approach: index, from: Date(timeIntervalSinceReferenceDate: 7000))
        let lead = CityScale.Vehicle.van, trail = CityScale.Vehicle.sedan
        let gap = CityVehicleSystem.followingGap(leader: lead, follower: trail)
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
        XCTAssertTrue(cars[1].memory.braking)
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
        XCTAssertTrue(cars[0].memory.braking)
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

    func testCompactDecayLayoutHasOnePhysicalPoleForEveryApproach() {
        let scape = CityScape.build(snapshot: CityRenderHarness.decaySnapshot(date: Self.colbySnapshot.generatedAt, used: 1))
        let paths = CitySceneStaticPaths(scape: scape)
        let approaches = scape.trafficControl.approaches
        let stops = paths.placement.stopSigns
        XCTAssertFalse(stops.isEmpty)
        XCTAssertEqual(stops.map(\.approach).sorted(), approaches.indices.filter { approaches[$0].stopSign })
        XCTAssertEqual(paths.placement.trafficSignals.map(\.approach).sorted(), approaches.indices.filter { !approaches[$0].stopSign })
        for post in stops {
            XCTAssertEqual(CityPlacementResolver.surfaceZ(of: post.footprint, scape: scape, occupancy: paths.occupancy), 0)
            let approach = approaches[post.approach]
            XCTAssertEqual(post.facing.dx * approach.direction.dx + post.facing.dy * approach.direction.dy, -1)
            XCTAssertFalse(scape.roadNetwork.crosswalks.contains { $0.band.intersects(post.footprint) })
        }
    }

    func testLoadedCitySeedsMovingTrafficOnRealSignalApproaches() {
        var vehicles = CityVehicleSystem()
        let date = Self.colbySnapshot.generatedAt
        func sample(_ t: TimeInterval) -> [CityVehicle] {
            vehicles.frame(scape: Self.colby, placement: Self.colbyPaths.placement, date: date + t,
                           reduceMotion: false, riverTempo: 1).ambient
        }
        let initial = sample(0)
        let approaching = initial.filter { car in
            control.approaches.contains { arm in
                let d = arm.direction
                let dx = arm.stopLine.x - car.x, dy = arm.stopLine.y - car.y
                return !arm.stopSign && car.voxelHeading.direction == d
                    && (0...18).contains(dx * d.dx + dy * d.dy) && abs(dx * d.dy - dy * d.dx) < arm.roadHalf / 2
            }
        }
        XCTAssertGreaterThanOrEqual(approaching.count, 3)
        let rolling = Dictionary(uniqueKeysWithValues: sample(0.5).map { ($0.id, $0.worldPosition) })
        XCTAssertGreaterThanOrEqual(approaching.filter { rolling[$0.id] != $0.worldPosition }.count, 2)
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
        XCTAssertNil(reservations.owner(at: approach.control))
        XCTAssertEqual(cars.first?.position, lead.position)
        cars.removeLast()
        advance(&cars, at: date + 1.4)
        XCTAssertEqual(reservations.owner(at: approach.control), lead.id)
        XCTAssertGreaterThan(cars[0].speed, 0)
    }

    func testLongTruckKeepsTheIntersectionUntilItsRearClearsTheFarZebra() throws {
        let index = try XCTUnwrap(signalApproaches.first)
        let approach = control.approaches[index]
        let junction = control.controls[approach.control].intersection
        let date = onset(of: .green, approach: index, from: Date(timeIntervalSinceReferenceDate: 5000))
        var cars = [car("truck", on: approach, behindBar: 0.14, style: .serviceTruck)]
        let farZebra = along(junction.point, approach)
            + approach.crossHalf + CityRoadNetwork.crosswalkSetback + CityRoadNetwork.crosswalkDepth / 2
        var wasOnZebra = false
        for tick in 0..<180 {
            let before = along(cars[0].position, approach)
            advance(&cars, at: date + Double(tick) * step)
            if before + cars[0].length / 2 > farZebra, before - cars[0].length / 2 < farZebra {
                wasOnZebra = true
                XCTAssertEqual(reservations.owner(at: approach.control), "truck")
            }
        }
        XCTAssertTrue(wasOnZebra)
        XCTAssertGreaterThan(along(cars[0].position, approach) - cars[0].length / 2, farZebra)
        XCTAssertNil(reservations.owner(at: approach.control))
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
        var tickets = CityTrafficControl.Reservations()
        var observed: [String] = []
        for tick in 0..<330 {
            var memory = vehicles.map(\.memory)
            let choices = street.decisions(for: vehicles.map(\.participant), memory: &memory, reservations: &tickets,
                                           occupied: [], date: Date(timeIntervalSinceReferenceDate: Double(tick) * step), dt: step)
            if let winner = tickets.owner(at: junction), observed.last != winner { observed.append(winner) }
            for i in vehicles.indices {
                let speed = CityTrafficControl.apply(choices[i], speed: vehicles[i].speed, memory: &memory[i], dt: step)
                vehicles[i].memory = memory[i]
                vehicles[i].speed = speed
                let d = vehicles[i].heading
                vehicles[i].position.x += d.dx * speed * CGFloat(step)
                vehicles[i].position.y += d.dy * speed * CGFloat(step)
            }
            if tick < 29 { XCTAssertTrue(observed.isEmpty, "STOP dwell cannot be skipped") }
            if tick == 20 { vehicles.reverse() }
        }
        XCTAssertEqual(observed, ["a", "z"])
        XCTAssertNil(tickets.owner(at: junction))
        XCTAssertTrue(vehicles.allSatisfy { abs($0.position.y - 400) > 5 && $0.speed > 0 })
    }

    // MARK: - Pedestrians

    func testPedestrianWaitsAtCurbOnRedAndCrossesOnGreen() throws {
        let crosswalkIndex = try XCTUnwrap(control.crosswalkSignals.firstIndex { $0 != nil })
        let crosswalk = control.crosswalks[crosswalkIndex]
        let reach = crosswalk.roadHalf + CityRoadNetwork.landingOffset
        let route: [CGPoint] = crosswalk.crossesHorizontal
            ? [CGPoint(x: crosswalk.center.x, y: crosswalk.center.y - reach), CGPoint(x: crosswalk.center.x, y: crosswalk.center.y + reach)]
            : [CGPoint(x: crosswalk.center.x - reach, y: crosswalk.center.y), CGPoint(x: crosswalk.center.x + reach, y: crosswalk.center.y)]
        let crossings = control.walkCrossings(along: route)
        let crossing = try XCTUnwrap(crossings.first)
        XCTAssertEqual(crossings.count, 1)
        XCTAssertEqual(crossing.crosswalk, crosswalkIndex)
        let length = 2 * reach
        func walk(from travelled: CGFloat, at start: Date, seconds: Double) -> (travelled: CGFloat, waited: Double, enteredOnRed: Bool) {
            var t = start, distance = travelled, waited = 0.0, enteredOnRed = false
            var next = crossings.firstIndex { $0.start >= travelled - 0.001 } ?? crossings.count
            while t < start + seconds {
                let before = distance
                let result = control.walk(crossings, next: &next, travelled: &distance, length: length,
                                          speed: 0.9, time: step, endingAt: t + step)
                if result.waiting { waited += step }
                if before < crossing.start, distance >= crossing.start, !control.walkAllowed(crosswalk: crosswalkIndex, at: t + step) {
                    enteredOnRed = true
                }
                t += step
            }
            return (distance, waited, enteredOnRed)
        }
        var red = Date(timeIntervalSinceReferenceDate: 13_000)
        while control.walkAllowed(crosswalk: crosswalkIndex, at: red) { red += step }
        // Red the whole time: waits on the curb, never steps onto the zebra.
        let held = walk(from: 0, at: red, seconds: 4)
        XCTAssertFalse(control.walkAllowed(crosswalk: crosswalkIndex, at: red + 4))
        XCTAssertEqual(held.travelled, crossing.start - CityTrafficControl.curbWait, accuracy: 0.001)
        XCTAssertGreaterThan(held.waited, 3)
        XCTAssertFalse(held.enteredOnRed)
        // Waiting through red, then across on the parallel green.
        let full = walk(from: 0, at: red, seconds: CityTrafficControl.cycle + 4)
        XCTAssertEqual(full.travelled, length, accuracy: 0.001)
        XCTAssertFalse(full.enteredOnRed)
        // One long step (a sleeping app catching up) obeys the same signal.
        var next = 0, distance: CGFloat = 0
        let jump = control.walk(crossings, next: &next, travelled: &distance, length: length, speed: 0.9,
                                time: CityTrafficControl.cycle + 4, endingAt: red + CityTrafficControl.cycle + 4)
        XCTAssertGreaterThan(jump.leftover, 0)
        XCTAssertEqual(jump.leftover, CityTrafficControl.cycle + 4 - (full.waited + Double(length / 0.9)), accuracy: 0.1)
        // A walker already on the zebra when the walk ends finishes crossing.
        let midway = walk(from: crossing.start + 0.4, at: red, seconds: 9)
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
                    XCTAssertFalse(CityTrafficControl.bodiesOverlap(
                        a.worldPosition, a.voxelHeading.direction, sa.length, sa.width,
                        b.worldPosition, b.voxelHeading.direction, sb.length, sb.width, margin: -0.01
                    ), "\(a.id) and \(b.id) overlap at tick \(tick)")
                }
            }
        }
        XCTAssertTrue(reachedBridge)
        XCTAssertEqual(seenJobPlots, [primary])
    }

    func testRequeuedJobGetsANewCarWhileItsFirstDispatchIsStillOnTheRoad() throws {
        let scape = Self.colby
        let placement = Self.colbyPaths.placement
        let start = Self.colbySnapshot.generatedAt
        let plots = scape.plots.filter { $0.node.name == "n16" }
        let first = try XCTUnwrap(plots.first { plot in
            plot.node.jobs.contains { scape.allocations.primaryPlotID(for: $0.id) == plot.id }
        })
        let job = try XCTUnwrap(first.node.jobs.first)
        let pending = PendingJob(id: job.id, user: job.user, name: job.name, reason: "Resources",
                                 limitSeconds: job.limitSeconds, gpuRequests: job.gpuRequests)
        var vehicles = CityVehicleSystem()
        func stage(at date: Date) throws -> CityVehicle {
            vehicles.setQueue([pending], at: date, reduceMotion: false)
            let frame = vehicles.frame(scape: scape, placement: placement, date: date, reduceMotion: false,
                                       riverTempo: 1)
            return try XCTUnwrap(frame.queue.first)
        }
        func dispatch(to plot: CityPlot, at date: Date) {
            let origins = vehicles.promoteQueuedCars(
                for: [.jobStarted(job: job, plotIDs: [plot.id], fromQueue: true, isOwn: false)],
                scape: scape, at: date, reduceMotion: false)
            vehicles.reconcile(plot: plot, previous: [], current: [job.id], queuedOrigins: origins[plot.id] ?? [:],
                               endedJobs: [], date: date, animate: true)
        }

        let firstCar = try stage(at: start)
        dispatch(to: first, at: start)
        let secondCar = try stage(at: start + 0.2)
        XCTAssertNotEqual(firstCar.id, secondCar.id)
        XCTAssertEqual(vehicles.commuters(in: first.id).map(\.id), [firstCar.id])
        XCTAssertEqual(vehicles.assets[secondCar.id]?.phase, .queued)
        XCTAssertEqual(vehicles.assets[firstCar.id]?.phase, .driving)
    }

    func testRepairTruckYieldsToFleeingPedestrianThenParksAndDeparts() throws {
        let original = CityDioramaFixture.snapshot
        var quiet = original
        func withoutJobs(_ node: ClusterNode) -> ClusterNode {
            var node = node
            node.jobs = []
            return node
        }
        quiet.nodes = quiet.nodes.map(withoutJobs)
        quiet.cpuNodes = quiet.cpuNodes.map(withoutJobs)
        let scape = CityScape.build(snapshot: quiet)
        let placement = CityDioramaFixture.paths.placement
        let berth = try XCTUnwrap(placement.fleetSpots.min { ($0.value.route.length, $0.key) < ($1.value.route.length, $1.key) })
        let plot = try XCTUnwrap(scape.plots.first { $0.node.name == berth.key })
        let spot = berth.value
        let lane = spot.route.inbound
        let entry = lane.sample(distance: 0)
        let ahead = lane.sample(distance: 0.85)
        let fleeing = [CGPoint(x: ahead.x, y: ahead.y)]
        let start = original.generatedAt
        var vehicles = CityVehicleSystem()
        func sample(_ seconds: Double, damaged: Bool = true, fleeing: [CGPoint] = []) -> CityVehicleFrame {
            vehicles.frame(scape: scape, placement: placement, date: start + seconds, reduceMotion: false,
                           riverTempo: 1,
                           ruinTiers: damaged ? [plot.id: .collapsed] : [:], fleeing: fleeing)
        }
        _ = sample(0, fleeing: fleeing)
        let held = sample(0.6, fleeing: fleeing)
        let truck = try XCTUnwrap(held.commuteByPlotID[plot.id]?.first)
        XCTAssertEqual(truck.worldPosition, CGPoint(x: entry.x, y: entry.y))
        XCTAssertTrue(truck.braking)
        XCTAssertTrue(held.repairDeployments.isEmpty)

        let rolling = sample(1.6)
        let moving = try XCTUnwrap(rolling.commuteByPlotID[plot.id]?.first)
        XCTAssertEqual(moving.id, truck.id)
        XCTAssertGreaterThan(hypot(moving.x - truck.x, moving.y - truck.y), 0.1)
        XCTAssertFalse(moving.parked)
        XCTAssertTrue(rolling.repairDeployments.isEmpty)

        var parkedAt = 1.6
        var parked = rolling
        while parked.repairDeployments.isEmpty && parkedAt < 150 {
            parkedAt += 0.5
            parked = sample(parkedAt)
        }
        let arrived = try XCTUnwrap(parked.commuteByPlotID[plot.id]?.first)
        XCTAssertEqual(arrived.id, truck.id)
        XCTAssertTrue(arrived.parked)
        XCTAssertEqual(arrived.worldPosition, spot.center)
        XCTAssertEqual(parked.repairDeployments[plot.id], spot.walkAccess)

        let leaving = sample(parkedAt + 0.1, damaged: false)
        let returning = try XCTUnwrap(leaving.commuteByPlotID[plot.id]?.first)
        XCTAssertEqual(returning.id, truck.id)
        XCTAssertFalse(returning.parked)
        XCTAssertTrue(leaving.repairDeployments.isEmpty)
        XCTAssertLessThan(hypot(returning.x - spot.center.x, returning.y - spot.center.y), 0.2)
    }

    func testFreeingSoonDispatchUsesPhysicalParkingWithoutDeployingCrew() throws {
        let scape = CityDioramaFixture.scape
        let placement = CityDioramaFixture.paths.placement
        let plot = try XCTUnwrap(scape.plots.first { !$0.isCivic && placement.fleetSpots[$0.node.name] != nil })
        let spot = try XCTUnwrap(placement.fleetSpots[plot.node.name])
        let telemetry = CityTelemetryDirectives(plots: [plot.id: .init(freeingSoonSeconds: 75)],
                                                links: [], queue: [:], nextLeaseExpiry: nil)
        var vehicles = CityVehicleSystem()
        let date = CityDioramaFixture.snapshot.generatedAt
        let staged = vehicles.frame(scape: scape, placement: placement, date: date, reduceMotion: true,
                                    riverTempo: 1, telemetry: telemetry)
        let pickup = try XCTUnwrap(staged.commuteByPlotID[plot.id]?.first)
        XCTAssertEqual(pickup.kind, .service(packing: true))
        XCTAssertTrue(pickup.parked)
        XCTAssertEqual(pickup.worldPosition, spot.center)
        XCTAssertTrue(staged.repairDeployments.isEmpty)
        let cleared = vehicles.frame(scape: scape, placement: placement, date: date + 1, reduceMotion: true,
                                      riverTempo: 1)
        XCTAssertNil(cleared.commuteByPlotID[plot.id])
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
        let kinds: [CityVehicle.Kind] = [.queued(coat), .commute(coat), .service(packing: false),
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

    /// The live world: walkers never step onto a zebra against the signal,
    /// some wait at the curb, and moving road vehicles never overlap.
    func testLiveWorldHonorsWalkSignalsAndKeepsCarsApart() {
        let scape = Self.colby
        let paths = Self.colbyPaths
        let director = CityWorldSimulation()
        let start = Self.colbySnapshot.generatedAt
        // Keep Colby's scheduler load and pedestrian roster, but isolate
        // ordinary right-of-way from the high-queue evacuation vignette.
        let policy = CityWorldPolicy(night: 0, weatherTier: .active, storm: false, wind: 0.2, dayFraction: 0.55)
        let sky = CityWorldDirector.Sky(policy: policy, signals: CityMythicSignals(tier: .active),
                                        date: start, showcase: nil, reduceMotion: false)
        director.reconcile(scape: scape, date: start, reduceMotion: false, observation: .init(snapshot: Self.colbySnapshot))
        let bands = control.crosswalks.indices.filter { control.crosswalkSignals[$0] != nil }
        var previous: [String: CGPoint] = [:]
        var previousCars: [String: CGPoint] = [:]
        var waits = 0, braking = 0, overlaps = 0, stoppedOnZebra = 0
        for tick in 0..<400 {
            let date = start.addingTimeInterval(Double(tick) * 0.1)
            let frame = director.frame(scape: scape, staticPaths: paths, date: date, band: .city,
                                       reduceMotion: false, sky: sky)
            for agent in frame.agents {
                let now = CGPoint(x: agent.x, y: agent.y)
                if agent.reasonText == "Waiting for the walk signal" { waits += 1 }
                if let before = previous[agent.id] {
                    for band in bands where control.crosswalks[band].band.contains(now)
                        && !control.crosswalks[band].band.insetBy(dx: -0.05, dy: -0.05).contains(before) {
                        // Stepped on sometime in the last 0.1 s, so the walk showed then.
                        let showed = stride(from: -0.1, through: 0, by: 0.005).contains {
                            control.walkAllowed(crosswalk: band, at: date.addingTimeInterval($0))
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
                    if CityTrafficControl.bodiesOverlap(car.worldPosition, car.voxelHeading.direction, style.length, style.width,
                                                        CGPoint(x: band.midX, y: band.midY), CGVector(dx: 1, dy: 0),
                                                        band.width, band.height, margin: -0.01) {
                        stoppedOnZebra += 1
                        XCTFail("\(car.id) stopped on zebra \(band) at \(car.worldPosition) tick \(tick)")
                    }
                }
            }
            for (i, a) in cars.enumerated() {
                let sa = a.roadStyle
                for b in cars[(i + 1)...] {
                    let sb = b.roadStyle
                    if CityTrafficControl.bodiesOverlap(a.worldPosition, a.voxelHeading.direction, sa.length, sa.width,
                                                        b.worldPosition, b.voxelHeading.direction, sb.length, sb.width, margin: -0.03) { overlaps += 1 }
                }
            }
        }
        XCTAssertGreaterThan(waits, 0, "someone waits for a walk signal")
        XCTAssertGreaterThan(braking, 0, "someone brakes for a light, sign, walker or queue")
        XCTAssertEqual(overlaps, 0, "road vehicles never overlap")
        XCTAssertEqual(stoppedOnZebra, 0, "stopped cars wait behind the stop bar, never on the zebra")
    }
}
