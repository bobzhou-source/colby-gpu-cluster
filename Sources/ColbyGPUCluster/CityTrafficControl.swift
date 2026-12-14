import CoreGraphics
import Foundation

/// Signals, STOP signs and stop bars derived from the road network's own
/// intersections, plus the right-of-way rules every road vehicle obeys.
/// Nothing here is authored per map: both fixtures read the same rules.
struct CityTrafficControl: Sendable {
    enum Kind: Sendable, Equatable { case signal, stopSign }

    enum Axis: Sendable, Equatable { case northSouth, eastWest }

    /// One signal cycle. Each green belongs to one travel axis and to the
    /// crosswalks walked parallel to it.
    enum Phase: Sendable, Equatable, CaseIterable {
        case nsGreen, nsYellow, allRed1, ewGreen, ewYellow, allRed2

        var duration: Double {
            switch self {
            case .nsGreen, .ewGreen: CityTrafficControl.greenDuration
            case .nsYellow, .ewYellow: CityTrafficControl.yellowDuration
            case .allRed1, .allRed2: CityTrafficControl.allRedDuration
            }
        }

        func aspect(for axis: Axis) -> Aspect {
            switch (self, axis) {
            case (.nsGreen, .northSouth), (.ewGreen, .eastWest): .green
            case (.nsYellow, .northSouth), (.ewYellow, .eastWest): .yellow
            default: .red
            }
        }

        /// Pedestrians may step off the curb only on their axis's green.
        func walks(_ axis: Axis) -> Bool { aspect(for: axis) == .green }
    }

    enum Aspect: Sendable, Equatable { case green, yellow, red }

    /// One controlled intersection.
    struct Control: Sendable, Equatable {
        let intersection: CityRoadNetwork.Intersection
        let kind: Kind
        /// Seconds added to the shared clock: a small hashed stagger.
        let phaseOffset: Double
        /// For STOP control, the through road that never stops.
        let majorAxis: Axis?
        /// Indices into `approaches`.
        let approaches: [Int]
    }

    /// One incoming lane approach and its painted stop bar.
    struct Approach: Sendable, Equatable {
        let control: Int
        /// Unit travel direction toward the intersection.
        let direction: CGVector
        /// Half-width of the road this approach drives on.
        let roadHalf: CGFloat
        /// Half-width of the road it is about to cross.
        let crossHalf: CGFloat
        /// Center of the stop bar and its offset from the road axis.
        let stopLine: CGPoint
        let laneOffset: CGFloat
        /// World rect of the painted bar across the right-hand travel strip.
        let bar: CGRect
        /// True for STOP-controlled minor approaches.
        let stopSign: Bool

        var axis: Axis { direction.dx != 0 ? .eastWest : .northSouth }
        /// Driver's right in world space (y grows south).
        var right: CGVector { CGVector(dx: -direction.dy, dy: direction.dx) }

        /// Sidewalk point beside the bar on the driver's right: the STOP
        /// sign's preferred post position.
        var curbsideBeforeBar: CGPoint {
            let reach = roadHalf + CityRoadNetwork.sidewalkWidth(forHalf: roadHalf) * 0.5
            let center = CGPoint(x: stopLine.x - right.dx * laneOffset, y: stopLine.y - right.dy * laneOffset)
            return CGPoint(x: center.x + right.dx * reach, y: center.y + right.dy * reach)
        }

        /// Far-right sidewalk corner past the intersection: the signal mast's
        /// preferred position, its arm reaching back over this lane.
        func farRightCorner(of point: CGPoint) -> CGPoint {
            let along = crossHalf + CityScale.sidewalkWidth * 0.5
            let across = roadHalf + CityScale.sidewalkWidth * 0.5
            return CGPoint(x: point.x + direction.dx * along + right.dx * across,
                           y: point.y + direction.dy * along + right.dy * across)
        }
    }

    static let greenDuration = 7.0
    static let yellowDuration = 1.6
    static let allRedDuration = 0.6
    static var cycle: Double { 2 * (greenDuration + yellowDuration + allRedDuration) }
    /// Largest per-intersection stagger of the shared clock.
    static let maximumStagger = 2.4

    static let stopBarWidth: CGFloat = 0.16
    /// Clear asphalt between the zebra's near edge and the stop bar.
    static let stopBarGap: CGFloat = 0.12
    /// Asphalt a stopped car leaves between its front bumper and the bar.
    static let stopBarClearance: CGFloat = 0.06

    /// Distance from the intersection center to the stop bar's center line.
    static func stopDistance(crossHalf: CGFloat) -> CGFloat {
        crossHalf + CityRoadNetwork.crosswalkSetback + CityRoadNetwork.crosswalkDepth / 2 + stopBarGap + stopBarWidth / 2
    }

    struct CrosswalkGate: Sendable, Equatable {
        let control: Int
        let axis: Axis
    }

    let controls: [Control]
    let approaches: [Approach]
    /// Parallel to the network's crosswalks: the signal and axis that gate
    /// each walk, nil for uncontrolled crossings.
    let crosswalkSignals: [CrosswalkGate?]
    let crosswalks: [CityRoadNetwork.Crosswalk]
    private let gateIndex: [Tile: [Gate]]
    private let zebraIndex: [Tile: [Int]]

    struct Tile: Hashable, Sendable {
        static let pitch: CGFloat = 12
        let x: Int
        let y: Int

        init(_ p: CGPoint) {
            x = Int(floor(p.x / Self.pitch))
            y = Int(floor(p.y / Self.pitch))
        }

        static func covering(_ bounds: CGRect, _ visit: (Tile) -> Void) {
            let low = Tile(bounds.origin), high = Tile(CGPoint(x: bounds.maxX, y: bounds.maxY))
            for y in low.y...high.y {
                for x in low.x...high.x { visit(Tile(x: x, y: y)) }
            }
        }

        init(x: Int, y: Int) { self.x = x; self.y = y }
    }

    /// Through lanes at a minor-road STOP do not get painted bars, but
    /// still participate in the same conflict-box reservation.
    struct Gate: Sendable {
        let control: Int
        let approach: Int?
        let direction: CGVector
        let roadHalf: CGFloat
        let setback: CGFloat
    }

    static let empty = CityTrafficControl(network: .empty)

    var signalCount: Int { controls.lazy.filter { $0.kind == .signal }.count }
    var stopApproachCount: Int { approaches.lazy.filter(\.stopSign).count }
    var stopSignCount: Int { controls.lazy.filter { $0.kind == .stopSign }.count }

    init(network: CityRoadNetwork) {
        struct Arm {
            var reach: CGFloat = 0
            var half: CGFloat = 0
            var marking: CityRoadNetwork.Marking = .street
            var sidewalks = true
        }
        let epsilon: CGFloat = 1e-4
        let city = network.segments.filter { $0.layer == .city && ($0.isHorizontal || $0.isVertical) }
        var controls: [Control] = []
        var approaches: [Approach] = []
        for intersection in network.intersections {
            let p = intersection.point
            // West, east, north, south arms (approaches travel the opposite way).
            var arms = [Arm](repeating: Arm(), count: 4)
            var touchesOtherLayer = false
            for segment in network.segments where segment.layer != .city {
                if segment.isHorizontal, abs(segment.a.y - p.y) < epsilon,
                   p.x >= segment.a.x - epsilon, p.x <= segment.b.x + epsilon { touchesOtherLayer = true }
                if segment.isVertical, abs(segment.a.x - p.x) < epsilon,
                   p.y >= segment.a.y - epsilon, p.y <= segment.b.y + epsilon { touchesOtherLayer = true }
            }
            guard !touchesOtherLayer else { continue }
            for segment in city {
                if segment.isHorizontal, abs(segment.a.y - p.y) < epsilon,
                   p.x >= segment.a.x - epsilon, p.x <= segment.b.x + epsilon {
                    for (index, reach) in [(0, p.x - segment.a.x), (1, segment.b.x - p.x)] where reach > arms[index].reach {
                        arms[index] = Arm(reach: reach, half: segment.half, marking: segment.marking, sidewalks: segment.hasSidewalks)
                    }
                } else if segment.isVertical, abs(segment.a.x - p.x) < epsilon,
                          p.y >= segment.a.y - epsilon, p.y <= segment.b.y + epsilon {
                    for (index, reach) in [(2, p.y - segment.a.y), (3, segment.b.y - p.y)] where reach > arms[index].reach {
                        arms[index] = Arm(reach: reach, half: segment.half, marking: segment.marking, sidewalks: segment.hasSidewalks)
                    }
                }
            }
            let h = intersection.horizontalHalf, v = intersection.verticalHalf
            let wide = CityRoadNetwork.crosswalkMinimumHalfWidth
            let directions = [CGVector(dx: 1, dy: 0), CGVector(dx: -1, dy: 0), CGVector(dx: 0, dy: 1), CGVector(dx: 0, dy: -1)]
            func armUsable(_ index: Int) -> Bool {
                let crossHalf = index < 2 ? v : h
                return arms[index].reach >= Self.stopDistance(crossHalf: crossHalf) + 0.6 && arms[index].sidewalks
            }
            let usable = (0..<4).filter(armUsable)
            let kind: Kind
            let major: Axis?
            if h >= wide, v >= wide, usable.count >= 3 {
                kind = .signal
                major = nil
            } else if min(h, v) < wide, max(h, v) >= wide {
                let majorAxis: Axis = h >= wide ? .eastWest : .northSouth
                let minorArms = usable.filter { ($0 < 2 ? Axis.eastWest : .northSouth) != majorAxis }
                let majorArms = (0..<4).filter { arms[$0].reach > 0 && ($0 < 2 ? Axis.eastWest : .northSouth) == majorAxis }
                guard !minorArms.isEmpty, !majorArms.isEmpty else { continue }
                kind = .stopSign
                major = majorAxis
            } else {
                continue
            }
            let controlIndex = controls.count
            var owned: [Int] = []
            for index in usable {
                let direction = directions[index]
                let axis: Axis = index < 2 ? .eastWest : .northSouth
                if kind == .stopSign, axis == major { continue }
                let roadHalf = arms[index].half
                let crossHalf = index < 2 ? v : h
                let distance = Self.stopDistance(crossHalf: crossHalf)
                let right = CGVector(dx: -direction.dy, dy: direction.dx)
                let barCenter = CGPoint(x: p.x - direction.dx * distance, y: p.y - direction.dy * distance)
                let lane = CityRoadNetwork.rightLaneBounds(half: roadHalf, marking: arms[index].marking)
                let inner = lane.lowerBound, outer = lane.upperBound
                let laneMid = (inner + outer) / 2
                let stopLine = CGPoint(x: barCenter.x + right.dx * laneMid, y: barCenter.y + right.dy * laneMid)
                let bar: CGRect
                let thickness = Self.stopBarWidth, span = outer - inner
                if direction.dx != 0 {
                    bar = CGRect(x: barCenter.x - thickness / 2, y: stopLine.y - span / 2, width: thickness, height: span)
                } else {
                    bar = CGRect(x: stopLine.x - span / 2, y: barCenter.y - thickness / 2, width: span, height: thickness)
                }
                owned.append(approaches.count)
                approaches.append(Approach(control: controlIndex, direction: direction, roadHalf: roadHalf,
                                           crossHalf: crossHalf, stopLine: stopLine, laneOffset: laneMid, bar: bar,
                                           stopSign: kind == .stopSign))
            }
            guard !owned.isEmpty else { continue }
            let key = "traffic-signal:\(Int((p.x * 100).rounded())):\(Int((p.y * 100).rounded()))"
            controls.append(Control(intersection: intersection, kind: kind,
                                    phaseOffset: CityWorldDirector.unitSeed(key) * Self.maximumStagger,
                                    majorAxis: major, approaches: owned))
        }
        self.controls = controls
        self.approaches = approaches
        crosswalks = network.crosswalks
        var gates: [Tile: [Gate]] = [:]
        for (i, junction) in controls.enumerated() {
            let box = junction.intersection
            var arms = junction.approaches.map { index in
                let a = approaches[index]
                return Gate(control: i, approach: index, direction: a.direction, roadHalf: a.roadHalf,
                            setback: Self.stopDistance(crossHalf: a.crossHalf))
            }
            if let axis = junction.majorAxis {
                for sign: CGFloat in [-1, 1] {
                    let ew = axis == .eastWest
                    arms.append(Gate(control: i, approach: nil,
                                     direction: CGVector(dx: ew ? sign : 0, dy: ew ? 0 : sign),
                                     roadHalf: ew ? box.horizontalHalf : box.verticalHalf,
                                     setback: Self.stopDistance(crossHalf: ew ? box.verticalHalf : box.horizontalHalf)))
                }
            }
            let reach = Self.lookahead + max(box.horizontalHalf, box.verticalHalf) + 4
            Tile.covering(CGRect(origin: box.point, size: .zero).insetBy(dx: -reach, dy: -reach)) {
                gates[$0, default: []].append(contentsOf: arms)
            }
        }
        gateIndex = gates
        var stripes: [Tile: [Int]] = [:]
        for (index, crossing) in network.crosswalks.enumerated() {
            Tile.covering(crossing.band.insetBy(dx: -0.12, dy: -0.12)) { stripes[$0, default: []].append(index) }
        }
        zebraIndex = stripes
        crosswalkSignals = network.crosswalks.map { crosswalk in
            for (index, control) in controls.enumerated() where control.kind == .signal {
                let p = control.intersection.point
                if crosswalk.crossesHorizontal {
                    if abs(crosswalk.center.y - p.y) < epsilon,
                       abs(abs(crosswalk.center.x - p.x) - (control.intersection.verticalHalf + CityRoadNetwork.crosswalkSetback)) < 0.01 {
                        // Walking north-south across the east-west road.
                        return CrosswalkGate(control: index, axis: .northSouth)
                    }
                } else if abs(crosswalk.center.x - p.x) < epsilon,
                          abs(abs(crosswalk.center.y - p.y) - (control.intersection.horizontalHalf + CityRoadNetwork.crosswalkSetback)) < 0.01 {
                    return CrosswalkGate(control: index, axis: .eastWest)
                }
            }
            return nil
        }
    }

    // MARK: - Clock

    static func phase(atCycleTime time: Double) -> Phase {
        var t = CityWorldDirector.positiveRemainder(time, cycle)
        for phase in Phase.allCases {
            if t < phase.duration { return phase }
            t -= phase.duration
        }
        return .allRed2
    }

    func phase(for controlIndex: Int, at date: Date) -> Phase {
        Self.phase(atCycleTime: date.timeIntervalSinceReferenceDate + controls[controlIndex].phaseOffset)
    }

    /// The light an approach shows; STOP approaches always read red.
    func aspect(forApproach index: Int, at date: Date) -> Aspect {
        let approach = approaches[index]
        guard !approach.stopSign else { return .red }
        return phase(for: approach.control, at: date).aspect(for: approach.axis)
    }

    /// Whether a walker may start across crosswalk `index` now. Uncontrolled
    /// crossings always allow it; drivers yield there instead.
    func walkAllowed(crosswalk index: Int, at date: Date) -> Bool {
        guard crosswalkSignals.indices.contains(index), let gate = crosswalkSignals[index] else { return true }
        return phase(for: gate.control, at: date).walks(gate.axis)
    }

    private func gateAhead(of car: CityTrafficParticipant) -> (gate: Gate, gap: CGFloat)? {
        var best: (gate: Gate, gap: CGFloat)?
        guard let gates = gateIndex[Tile(car.position)] else { return nil }
        for gate in gates {
            let d = gate.direction
            guard car.heading.dx * d.dx + car.heading.dy * d.dy > 0.92 else { continue }
            let center = controls[gate.control].intersection.point
            let dx = center.x - car.position.x, dy = center.y - car.position.y
            let lateral = dx * d.dy - dy * d.dx
            guard lateral > 0.02, lateral < gate.roadHalf + 0.15 else { continue }
            let gap = dx * d.dx + dy * d.dy - gate.setback - Self.stopBarWidth / 2 - Self.stopBarClearance - car.length / 2
            guard gap >= -0.05, gap < Self.lookahead, gap < (best?.gap ?? .infinity) else { continue }
            // Do not queue for a light after the turn into our own driveway.
            if let cursor = car.cursor, gap > 0 {
                let future = cursor.pose(ahead: gap)
                if future.heading.dx * d.dx + future.heading.dy * d.dy < 0.9 { continue }
            }
            best = (gate, max(0, gap))
        }
        return best
    }
}

// MARK: - Walk signals

extension CityTrafficControl {
    /// One signalized zebra on a walking route, as distances along it.
    struct WalkCrossing: Sendable, Equatable {
        let start: CGFloat
        let end: CGFloat
        let crosswalk: Int
    }

    /// Distance short of the zebra's edge where a walker waits on the curb.
    static let curbWait: CGFloat = 0.12

    /// Where a walking polyline enters and leaves each signalized zebra band.
    /// A route that begins on a zebra is already crossing it.
    func walkCrossings(along points: [CGPoint]) -> [WalkCrossing] {
        guard points.count > 1, crosswalkSignals.contains(where: { $0 != nil }) else { return [] }
        var result: [WalkCrossing] = []
        var travelled: CGFloat = 0
        var onZebraAtStart: Int?
        for (a, b) in zip(points, points.dropFirst()) {
            let dx = b.x - a.x, dy = b.y - a.y
            let length = hypot(dx, dy)
            defer { travelled += length }
            guard length > 0.000_001 else { continue }
            let span = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(dx), height: abs(dy))
            for (index, gate) in crosswalkSignals.enumerated() where gate != nil {
                let band = crosswalks[index].band
                guard span.insetBy(dx: -0.01, dy: -0.01).intersects(band) else { continue }
                // Liang-Barsky clip of the segment against the band.
                var t0: CGFloat = 0, t1: CGFloat = 1
                var inside = true
                for (p, q) in [(-dx, a.x - band.minX), (dx, band.maxX - a.x), (-dy, a.y - band.minY), (dy, band.maxY - a.y)] {
                    if abs(p) < 0.000_001 {
                        if q < 0 { inside = false; break }
                    } else {
                        let r = q / p
                        if p < 0 { t0 = max(t0, r) } else { t1 = min(t1, r) }
                    }
                }
                guard inside, t1 - t0 > 0.000_001 else { continue }
                let start = travelled + t0 * length, end = travelled + t1 * length
                let continues = result.last.map { $0.crosswalk == index && abs($0.end - start) < 0.01 } ?? false
                if !continues, start <= 0.001 || (t0 < 0.000_001 && onZebraAtStart == index) {
                    onZebraAtStart = index
                    continue
                }
                if continues, let last = result.last {
                    result[result.count - 1] = WalkCrossing(start: last.start, end: end, crosswalk: index)
                } else {
                    result.append(WalkCrossing(start: start, end: end, crosswalk: index))
                }
            }
        }
        return result.sorted { $0.start < $1.start }
    }

    /// Seconds from `date` until crosswalk `index` shows walk; 0 when it
    /// already does or is uncontrolled.
    func secondsUntilWalk(crosswalk index: Int, at date: Date) -> TimeInterval {
        guard crosswalkSignals.indices.contains(index), let gate = crosswalkSignals[index],
              !walkAllowed(crosswalk: index, at: date) else { return 0 }
        let cycleTime = CityWorldDirector.positiveRemainder(date.timeIntervalSinceReferenceDate + controls[gate.control].phaseOffset, Self.cycle)
        let greenStart = gate.axis == .northSouth ? 0 : Self.cycle / 2
        return CityWorldDirector.positiveRemainder(greenStart - cycleTime, Self.cycle)
    }

    /// Walks `travelled` toward `length` at `speed` for `time` seconds ending
    /// at `end`, waiting on the curb before each zebra in `crossings[next...]`
    /// until its walk shows. A walker on a zebra always finishes it. Returns
    /// the seconds left over after reaching `length` (0 if still walking) and
    /// whether the walker is standing at a curb.
    func walk(_ crossings: [WalkCrossing], next: inout Int, travelled: inout CGFloat, length: CGFloat,
              speed: CGFloat, time: TimeInterval, endingAt end: Date) -> (leftover: TimeInterval, waiting: Bool) {
        var remaining = time
        while true {
            let crossing = crossings.indices.contains(next) ? crossings[next] : nil
            let target = crossing.map { max(travelled, $0.start - Self.curbWait) } ?? length
            let needed = Double(max(0, target - travelled) / speed)
            guard needed <= remaining else {
                travelled += speed * CGFloat(remaining)
                return (0, false)
            }
            travelled = target
            remaining -= needed
            guard let crossing else { return (remaining, false) }
            // The walk must still show when the walker reaches the zebra.
            let now = end.addingTimeInterval(-remaining)
            let lead = Double(max(0, crossing.start - travelled) / speed)
            var wait = secondsUntilWalk(crosswalk: crossing.crosswalk, at: now)
            if wait == 0, !walkAllowed(crosswalk: crossing.crosswalk, at: now.addingTimeInterval(lead)) {
                wait = lead + secondsUntilWalk(crosswalk: crossing.crosswalk, at: now.addingTimeInterval(lead))
            }
            guard wait < remaining || wait == 0 else { return (0, true) }
            remaining -= wait
            next += 1
        }
    }
}

// MARK: - Right of way

/// One road vehicle as the right-of-way rules see it for a single step.
struct CityTrafficParticipant: Sendable {
    let id: String
    let position: CGPoint
    /// Unit travel direction.
    let heading: CGVector
    let length: CGFloat
    var speed: CGFloat
    /// Free-flow speed on an empty road.
    let cruise: CGFloat
    var width: CGFloat = CityScale.Vehicle.sedan.width
    /// Pose along the vehicle's own route `conflictHorizon` seconds ahead at
    /// `max(speed, 1)`; nil means straight ahead.
    var ahead: (position: CGPoint, heading: CGVector)?
    var cursor: VehicleAgent? = nil

    var laneID: LaneEdge.ID { cursor?.lane.id ?? .init(position, heading) }
    var station: CGFloat { cursor.map { $0.lane.origin + $0.s } ?? (position.x * heading.dx + position.y * heading.dy) }

    func pose(ahead distance: CGFloat) -> (position: CGPoint, heading: CGVector) {
        if let cursor { return cursor.pose(ahead: distance) }
        return (CGPoint(x: position.x + heading.dx * distance, y: position.y + heading.dy * distance), heading)
    }
}

/// Per-vehicle rule memory carried between steps.
struct CityTrafficMemory: Sendable, Equatable {
    /// STOP approach the vehicle is waiting at, and how long it has stood.
    var stopApproach: Int?
    var waited: Double = 0
    var braking = false
    var brakeHold: Double = 0
}

extension CityTrafficControl {
    enum HoldReason: Sendable, Equatable { case signal, stopSign, pedestrian, leader, rubble, ufo }

    struct Decision: Sendable, Equatable {
        var target: CGFloat
        var reason: HoldReason?
        var travelLimit: CGFloat = .infinity

        mutating func stop(in gap: CGFloat, for reason: HoldReason, leaderSpeed: CGFloat = 0) {
            travelLimit = min(travelLimit, max(0, gap))
            let safe = CityTrafficControl.safeSpeed(distance: gap, leaderSpeed: leaderSpeed)
            if safe < target { target = safe; self.reason = reason }
        }
    }

    /// Comfortable deceleration used to plan stops, and the hard limit.
    static let comfortBrake: CGFloat = 3.2
    static let hardBrake: CGFloat = 9
    static let acceleration: CGFloat = 2.4
    static let lookahead: CGFloat = 7
    static let stopSignDwell: Double = 1.0

    /// Seed part of the initial demand in the approach queues that an
    /// already-running city would have. Stay on the driver's own directed
    /// route, stagger by free-flow headway and leave the box and zebra free.
    func seedApproach(_ driver: inout VehicleAgent, ordinal: Int) {
        guard !controls.isEmpty else { return }
        let largest = CityScale.Vehicle.serviceTruck.length
        let pitch = Self.followingGap(leaderLength: largest, followerLength: largest)
        let back = driver.style.length / 2 + 1.5 + CGFloat(ordinal % 5) * (pitch + 0.7)
        for offset in controls.indices {
            let junction = controls[(ordinal + offset) % controls.count]
            guard junction.kind == .signal else { continue }
            var prefix: CGFloat = 0
            for edge in driver.path.edges {
                defer { prefix += edge.length }
                for index in junction.approaches {
                    let arm = approaches[index]
                    let d = arm.direction
                    guard edge.heading.dx * d.dx + edge.heading.dy * d.dy > 0.999 else { continue }
                    let dx = arm.stopLine.x - edge.start.x, dy = arm.stopLine.y - edge.start.y
                    let station = dx * d.dx + dy * d.dy
                    guard station >= back, station < edge.length, abs(dx * d.dy - dy * d.dx) < arm.roadHalf / 2 else { continue }
                    let delta = prefix + station - back - driver.distance
                    driver.advance(delta < 0 ? delta + driver.path.length : delta)
                    return
                }
            }
        }
    }

    /// Curiosity never strands a vehicle in an intersection or on a zebra.
    func canPauseForUFO(_ car: CityTrafficParticipant) -> Bool {
        let margin = max(car.length, car.width) / 2 + car.speed * car.speed / (2 * Self.hardBrake) + 0.25
        for control in controls {
            let intersection = control.intersection
            if abs(car.position.x - intersection.point.x) < intersection.verticalHalf + margin,
               abs(car.position.y - intersection.point.y) < intersection.horizontalHalf + margin { return false }
        }
        return !crosswalks.contains { $0.band.insetBy(dx: -margin, dy: -margin).contains(car.position) }
    }
    /// Top speed for commute cars: a little above ambient cruise (2.2–4.2)
    /// and low enough to stop comfortably for anything seen within
    /// `lookahead` (sqrt(2 · 3.2 · 7) ≈ 6.7).
    static let commuteCruise: CGFloat = 6
    /// Center-to-center following distance for two vehicle lengths.
    static func followingGap(leaderLength: CGFloat, followerLength: CGFloat) -> CGFloat {
        (leaderLength + followerLength) / 2 + 0.3
    }

    /// Largest speed that still stops within `distance` at comfortable braking,
    /// arriving at `leaderSpeed` when following a moving vehicle.
    static func safeSpeed(distance: CGFloat, leaderSpeed: CGFloat = 0) -> CGFloat {
        guard distance > 0.01 else { return 0 }
        return sqrt(leaderSpeed * leaderSpeed + 2 * comfortBrake * distance)
    }

    /// Walkers inside a crosswalk band, by crosswalk index.
    func crosswalkOccupancy(_ walkers: [CGPoint]) -> [(crosswalk: Int, walker: CGPoint)] {
        guard !walkers.isEmpty else { return [] }
        var result: [(Int, CGPoint)] = []
        for walker in walkers {
            guard let candidates = zebraIndex[Tile(walker)] else { continue }
            for i in candidates where crosswalks[i].band.insetBy(dx: -0.12, dy: -0.12).contains(walker) {
                result.append((i, walker))
            }
        }
        return result
    }

    /// Resolve requests as a batch, independent of array/dictionary order.
    /// Only the winning car occupies a box, and it owns no downstream box.
    /// A blocked outlet never joins the eligible set or holds a reservation.
    struct Reservations {
        fileprivate struct Owner {
            let id: String
            let direction: CGVector
            let entry: CGPoint
            let entryGap: CGFloat
        }
        fileprivate var owners: [Int: Owner] = [:]
        fileprivate var since: [String: (control: Int, date: Date)] = [:]

        func owner(at control: Int) -> String? { owners[control]?.id }
    }

    private struct Request {
        let driver: Int
        let gate: Gate
        let gap: CGFloat
        let since: Date
    }

    /// Local broad phase for crossing and turning bodies. Longitudinal
    /// headway is handled separately by LaneIndex, never by all-pairs scans.
    struct Neighborhood {
        private var tiles: [Tile: [Int]] = [:]

        mutating func insert(_ index: Int, at p: CGPoint) {
            tiles[Tile(p), default: []].append(index)
        }

        func contains(near p: CGPoint, radius: CGFloat, _ matches: (Int) -> Bool) -> Bool {
            let lo = Tile(CGPoint(x: p.x - radius, y: p.y - radius))
            let hi = Tile(CGPoint(x: p.x + radius, y: p.y + radius))
            for y in lo.y...hi.y {
                for x in lo.x...hi.x {
                    if let local = tiles[Tile(x: x, y: y)], local.contains(where: matches) { return true }
                }
            }
            return false
        }
    }

    private func box(_ index: Int, margin: CGFloat) -> CGRect {
        let c = controls[index].intersection
        return CGRect(x: c.point.x - c.verticalHalf, y: c.point.y - c.horizontalHalf,
                      width: 2 * c.verticalHalf, height: 2 * c.horizontalHalf).insetBy(dx: -margin, dy: -margin)
    }

    private func clearExit(_ request: Request, cars: [CityTrafficParticipant], nearby: Neighborhood,
                           occupied: [(crosswalk: Int, walker: CGPoint)]) -> Bool {
        let car = cars[request.driver]
        let junction = request.gate.control
        let center = controls[junction].intersection.point
        let crossing = box(junction, margin: 0.1)
        let farZebra = CityRoadNetwork.crosswalkSetback + CityRoadNetwork.crosswalkDepth / 2
        let clearance = box(junction, margin: farZebra + hypot(car.length, car.width) / 2 + 0.06)
        // Follow the actual turn, not the incoming heading projected
        // straight through a corner. Check for a full car-length of space
        // after the far zebra, including the rear of a standing queue.
        var d = request.gap + request.gate.setback + car.length / 2
        var exit = car.pose(ahead: d)
        let maximum = d + clearance.width + clearance.height
        while clearance.contains(exit.position), d < maximum {
            d += 0.4
            exit = car.pose(ahead: d)
        }
        if nearby.contains(near: center, radius: max(clearance.width, clearance.height) + 3, { index in
            guard index != request.driver else { return false }
            let other = cars[index]
            if Self.bodiesOverlap(center, CGVector(dx: 1, dy: 0), crossing.width, crossing.height,
                                  other.position, other.heading, other.length, other.width) { return true }
            let dx = other.position.x - exit.position.x, dy = other.position.y - exit.position.y
            let lateral = abs(dx * exit.heading.dy - dy * exit.heading.dx)
            let along = dx * exit.heading.dx + dy * exit.heading.dy
            let headway = Self.followingGap(leaderLength: other.length, followerLength: car.length)
            return lateral < (car.width + other.width) / 2 + 0.06 && abs(along) < headway
        }) { return false }
        return !occupied.contains { clearance.contains($0.walker) && abs(($0.walker.x - exit.position.x) * exit.heading.dy
            - ($0.walker.y - exit.position.y) * exit.heading.dx) < 1.2 }
    }

    func decisions(for cars: [CityTrafficParticipant], memory: inout [CityTrafficMemory],
                   reservations: inout Reservations, occupied: [(crosswalk: Int, walker: CGPoint)],
                   date: Date, dt: TimeInterval) -> [Decision] {
        var nearby = Neighborhood()
        var byID: [String: Int] = [:]
        for (i, car) in cars.enumerated() {
            nearby.insert(i, at: car.position)
            byID[car.id] = i
        }
        let lanes = CityMobilityGraph.LaneIndex(cars)
        var committed = Set<String>()
        for (junction, owner) in reservations.owners {
            if let i = byID[owner.id] {
                let car = cars[i]
                let moved = (car.position.x - owner.entry.x) * owner.direction.dx + (car.position.y - owner.entry.y) * owner.direction.dy
                let farZebra = CityRoadNetwork.crosswalkSetback + CityRoadNetwork.crosswalkDepth / 2 + 0.06
                let envelope = box(junction, margin: farZebra)
                let center = controls[junction].intersection.point
                if (moved >= 0 && moved < owner.entryGap + 0.5)
                    || Self.bodiesOverlap(center, CGVector(dx: 1, dy: 0), envelope.width, envelope.height,
                                          car.position, car.heading, car.length, car.width) {
                    committed.insert(owner.id)
                    continue
                }
            }
            reservations.owners[junction] = nil
        }
        var winners: [Int: Request] = [:]
        var waiting: [String: (control: Int, date: Date)] = [:]
        var decisions = cars.map { Decision(target: $0.cruise) }
        for (i, car) in cars.enumerated() {
            if let j = lanes.leader(of: car, within: Self.lookahead + car.length) {
                let leader = cars[j]
                let gap = leader.station - car.station - Self.followingGap(leaderLength: leader.length, followerLength: car.length)
                decisions[i].stop(in: gap, for: .leader, leaderSpeed: leader.speed)
            }
            for (index, walker) in occupied {
                let crossing = crosswalks[index]
                let h = car.heading
                guard (crossing.crossesHorizontal ? abs(h.dx) : abs(h.dy)) > 0.5 else { continue }
                let dx = walker.x - car.position.x, dy = walker.y - car.position.y
                guard dx * h.dx + dy * h.dy > 0, abs(dx * h.dy - dy * h.dx) < 1.3 else { continue }
                let band = crossing.band
                let distance = (band.midX - car.position.x) * h.dx + (band.midY - car.position.y) * h.dy
                let gap = distance - (abs(h.dx) * band.width + abs(h.dy) * band.height + car.length) / 2 - 0.25
                if gap >= -0.2, gap < Self.lookahead { decisions[i].stop(in: gap, for: .pedestrian) }
            }
            guard !committed.contains(car.id), let (gate, gap) = gateAhead(of: car) else {
                memory[i].stopApproach = nil
                memory[i].waited = 0
                continue
            }
            let stop = gate.approach.map { approaches[$0].stopSign } ?? false
            let reason: HoldReason = stop ? .stopSign : .signal
            let brakingDistance = car.speed * car.speed / (2 * Self.comfortBrake)
            var eligible = true
            if stop {
                if memory[i].stopApproach != gate.approach {
                    memory[i].stopApproach = gate.approach
                    memory[i].waited = 0
                }
                if gap < 0.15 && car.speed < 0.08 { memory[i].waited += dt }
                eligible = memory[i].waited >= Self.stopSignDwell
            } else if let index = gate.approach {
                let aspect = aspect(forApproach: index, at: date)
                eligible = aspect == .green || (aspect == .yellow && gap < brakingDistance)
            }
            guard gap <= max(0.4, brakingDistance + car.speed * CGFloat(dt) + 0.15) else {
                if !eligible { decisions[i].stop(in: gap, for: reason) }
                continue
            }
            let old = reservations.since[car.id]
            let since = old?.control == gate.control ? old!.date : date
            waiting[car.id] = (gate.control, since)
            let request = Request(driver: i, gate: gate, gap: gap, since: since)
            if eligible, reservations.owners[gate.control] == nil,
               decisions[i].travelLimit > gap + 0.1,
               clearExit(request, cars: cars, nearby: nearby, occupied: occupied) {
                if let old = winners[gate.control] {
                    if (old.since, cars[old.driver].id) <= (since, car.id) {
                        decisions[i].stop(in: gap, for: reason)
                        continue
                    }
                    decisions[old.driver].stop(in: old.gap, for: .leader)
                }
                winners[gate.control] = request
            } else {
                decisions[i].stop(in: gap, for: reason)
            }
        }
        reservations.since = waiting
        for (junction, winner) in winners {
            let car = cars[winner.driver]
            // Planning a stop does not acquire the box: signal changes and
            // a newly blocked outlet still apply until the nose reaches it.
            if winner.gap <= max(0.1, (car.speed + Self.acceleration * CGFloat(dt)) * CGFloat(dt)) {
                reservations.owners[junction] = .init(id: car.id, direction: car.heading, entry: car.position, entryGap: winner.gap)
                committed.insert(car.id)
            }
        }
        // Uncontrolled merges and corners: reserve the swept body. A sole
        // winner is selected by commitment, then distance and stable ID.
        // There is no timeout that lets two overlapping vehicles proceed.
        for (i, car) in cars.enumerated() {
            let future = car.ahead ?? Self.straightAhead(car)
            let turn = future.heading != car.heading
            let conflict = nearby.contains(near: car.position, radius: 8) { j in
                guard i != j else { return false }
                let other = cars[j]
                let dx = other.position.x - car.position.x, dy = other.position.y - car.position.y
                guard abs(dx) + abs(dy) < 10 else { return false }
                let theirs = other.ahead ?? Self.straightAhead(other)
                if car.laneID == other.laneID, !turn, other.heading == theirs.heading { return false }
                let blocked = Self.bodiesOverlap(future.position, future.heading, car.length, car.width,
                                                 other.position, other.heading, other.length, other.width, margin: 0.015)
                let colliding = Self.bodiesOverlap(future.position, future.heading, car.length, car.width,
                                                   theirs.position, theirs.heading, other.length, other.width, margin: 0.015)
                guard blocked || colliding else { return false }
                if blocked, other.speed < 0.05 {
                    let now = car.pose(ahead: car.speed * CGFloat(dt) + 0.03)
                    if Self.bodiesOverlap(now.position, now.heading, car.length, car.width,
                                          other.position, other.heading, other.length, other.width, margin: 0.01) { return true }
                }
                if committed.contains(car.id) != committed.contains(other.id) { return committed.contains(other.id) }
                let mine = dx * car.heading.dx + dy * car.heading.dy
                let his = -dx * other.heading.dx - dy * other.heading.dy
                return mine > his + 0.01 || (abs(mine - his) <= 0.01 && car.id > other.id)
            }
            if conflict { decisions[i].stop(in: 0, for: .leader) }
        }
        return decisions
    }

    /// How far ahead, in seconds of travel, cars check for body conflicts.
    static let conflictHorizon: CGFloat = 0.5

    /// Route-free guess of a pose `conflictHorizon` ahead.
    static func straightAhead(_ car: CityTrafficParticipant) -> (position: CGPoint, heading: CGVector) {
        let reach = max(car.speed, 1) * conflictHorizon
        return (CGPoint(x: car.position.x + car.heading.dx * reach, y: car.position.y + car.heading.dy * reach), car.heading)
    }

    /// Oriented car bodies (centers, unit headings, length × width) overlap
    /// once each is grown by `margin`.
    static func bodiesOverlap(_ a: CGPoint, _ ha: CGVector, _ la: CGFloat, _ wa: CGFloat,
                              _ b: CGPoint, _ hb: CGVector, _ lb: CGFloat, _ wb: CGFloat, margin: CGFloat = 0) -> Bool {
        let d = CGVector(dx: b.x - a.x, dy: b.y - a.y)
        let dot = abs(ha.dx * hb.dx + ha.dy * hb.dy)
        let cross = abs(ha.dx * hb.dy - ha.dy * hb.dx)
        let padding = margin * 2
        return abs(d.dx * ha.dx + d.dy * ha.dy) <= (la + dot * lb + cross * wb) / 2 + padding
            && abs(d.dy * ha.dx - d.dx * ha.dy) <= (wa + cross * lb + dot * wb) / 2 + padding
            && abs(d.dx * hb.dx + d.dy * hb.dy) <= (lb + dot * la + cross * wa) / 2 + padding
            && abs(d.dy * hb.dx - d.dx * hb.dy) <= (wb + cross * la + dot * wa) / 2 + padding
    }

    /// Advances one vehicle's speed toward its decision with bounded
    /// acceleration and braking, and latches the brake light.
    static func apply(_ decision: Decision, speed: CGFloat, memory: inout CityTrafficMemory, dt: Double) -> CGFloat {
        let step = CGFloat(dt)
        var next: CGFloat
        if decision.target >= speed {
            next = min(decision.target, speed + acceleration * step)
        } else {
            next = max(decision.target, speed - hardBrake * step, 0)
        }
        if step > 0 { next = min(next, decision.travelLimit / step) }
        let decelerating = next < speed - 0.02 * step
        let held = decision.reason != nil && next < 0.08
        if decelerating || held {
            memory.brakeHold = 0.25
        } else {
            memory.brakeHold = max(0, memory.brakeHold - dt)
        }
        memory.braking = decelerating || held || memory.brakeHold > 0
        return next < 0.01 && decision.target < 0.01 ? 0 : next
    }
}
