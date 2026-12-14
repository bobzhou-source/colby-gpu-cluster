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
        /// Center of the stop bar, mid right-hand half-lane.
        let stopLine: CGPoint
        /// World rect of the painted bar across the right-hand half-lane.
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
            let center = CGPoint(x: stopLine.x - right.dx * roadHalf / 2, y: stopLine.y - right.dy * roadHalf / 2)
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

    static let empty = CityTrafficControl(network: .empty)

    var signalCount: Int { controls.lazy.filter { $0.kind == .signal }.count }
    var stopApproachCount: Int { approaches.lazy.filter(\.stopSign).count }
    var stopSignCount: Int { controls.lazy.filter { $0.kind == .stopSign }.count }

    init(network: CityRoadNetwork) {
        struct Arm {
            var reach: CGFloat = 0
            var half: CGFloat = 0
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
                        arms[index] = Arm(reach: reach, half: segment.half, sidewalks: segment.hasSidewalks)
                    }
                } else if segment.isVertical, abs(segment.a.x - p.x) < epsilon,
                          p.y >= segment.a.y - epsilon, p.y <= segment.b.y + epsilon {
                    for (index, reach) in [(2, p.y - segment.a.y), (3, segment.b.y - p.y)] where reach > arms[index].reach {
                        arms[index] = Arm(reach: reach, half: segment.half, sidewalks: segment.hasSidewalks)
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
                let roadHalf = index < 2 ? h : v
                let crossHalf = index < 2 ? v : h
                let distance = Self.stopDistance(crossHalf: crossHalf)
                let right = CGVector(dx: -direction.dy, dy: direction.dx)
                let barCenter = CGPoint(x: p.x - direction.dx * distance, y: p.y - direction.dy * distance)
                let inner: CGFloat = 0.08, outer = roadHalf - 0.1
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
                                           crossHalf: crossHalf, stopLine: stopLine, bar: bar,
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

    /// The nearest approach whose stop bar lies ahead of `point` on its
    /// right-hand lane, with the distance along `heading` to the bar.
    func approachAhead(of point: CGPoint, heading: CGVector, within reach: CGFloat) -> (index: Int, distance: CGFloat)? {
        var best: (Int, CGFloat)?
        for (index, approach) in approaches.enumerated() {
            let d = approach.direction
            guard heading.dx * d.dx + heading.dy * d.dy > 0.92 else { continue }
            let center = controls[approach.control].intersection.point
            let toCenter = (center.x - point.x) * d.dx + (center.y - point.y) * d.dy
            guard toCenter > 0 else { continue }
            let lateral = (point.x - center.x) * approach.right.dx + (point.y - center.y) * approach.right.dy
            guard lateral > 0.02, lateral < approach.roadHalf + 0.2 else { continue }
            let along = (approach.stopLine.x - point.x) * d.dx + (approach.stopLine.y - point.y) * d.dy
            guard along > -1.5, along < reach else { continue }
            if best == nil || along < best!.1 { best = (index, along) }
        }
        return best.map { (index: $0.0, distance: $0.1) }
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
}

/// Per-vehicle rule memory carried between steps.
struct CityTrafficMemory: Sendable, Equatable {
    /// STOP approach the vehicle is waiting at, and how long it has stood.
    var stopApproach: Int?
    var waited: Double = 0
    /// Approach it may now proceed through (STOP served, or yellow run).
    var cleared: Int?
    /// Seconds spent held only by crossing traffic, to break rare 4-way ties.
    var crossHold: Double = 0
    var crossIgnoreUntil: Double = 0
    var braking = false
    var brakeHold: Double = 0
}

extension CityTrafficControl {
    enum HoldReason: Sendable, Equatable { case signal, stopSign, pedestrian, leader, rubble, ufo }

    struct Decision: Sendable, Equatable {
        var target: CGFloat
        var reason: HoldReason?
    }

    /// Comfortable deceleration used to plan stops, and the hard limit.
    static let comfortBrake: CGFloat = 3.2
    static let hardBrake: CGFloat = 9
    static let acceleration: CGFloat = 2.4
    static let lookahead: CGFloat = 7
    static let stopSignDwell: Double = 1.0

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
        for (index, crosswalk) in crosswalks.enumerated() {
            let band = crosswalk.band.insetBy(dx: -0.12, dy: -0.12)
            for walker in walkers where band.contains(walker) { result.append((index, walker)) }
        }
        return result.map { (crosswalk: $0.0, walker: $0.1) }
    }

    /// The speed vehicle `index` should hold this step and why it is held.
    func decide(_ index: Int, among vehicles: [CityTrafficParticipant], memory: inout CityTrafficMemory,
                occupiedCrosswalks: [(crosswalk: Int, walker: CGPoint)], date: Date, clock: Double, dt: Double) -> Decision {
        let me = vehicles[index]
        let h = me.heading
        let half = me.length / 2
        var decision = Decision(target: me.cruise, reason: nil)
        func limit(_ speed: CGFloat, _ reason: HoldReason) {
            if speed < decision.target {
                decision.target = speed
                decision.reason = reason
            }
        }

        // Signals and STOP bars: the front bumper halts behind the bar.
        if let ahead = approachAhead(of: me.position, heading: h, within: Self.lookahead + half) {
            let approach = approaches[ahead.index]
            let gap = ahead.distance - Self.stopBarWidth / 2 - Self.stopBarClearance - half
            if memory.cleared != ahead.index, gap > -0.05 {
                if approach.stopSign {
                    limit(Self.safeSpeed(distance: gap), .stopSign)
                    if gap < 0.45, me.speed < 0.08 {
                        if memory.stopApproach != ahead.index { memory.stopApproach = ahead.index; memory.waited = 0 }
                        memory.waited += dt
                        if memory.waited >= Self.stopSignDwell,
                           crossTrafficClear(at: approach.control, excluding: index, among: vehicles) {
                            memory.cleared = ahead.index
                            memory.stopApproach = nil
                            decision = Decision(target: me.cruise, reason: nil)
                        }
                    }
                } else {
                    switch aspect(forApproach: ahead.index, at: date) {
                    case .green:
                        break
                    case .yellow:
                        if gap >= me.speed * me.speed / (2 * Self.comfortBrake) {
                            limit(Self.safeSpeed(distance: gap), .signal)
                        } else {
                            memory.cleared = ahead.index
                        }
                    case .red:
                        if gap >= me.speed * me.speed / (2 * Self.hardBrake) - 0.05 {
                            limit(Self.safeSpeed(distance: gap), .signal)
                        } else {
                            memory.cleared = ahead.index
                        }
                    }
                }
            }
            if let cleared = memory.cleared, cleared != ahead.index { memory.cleared = nil }
        } else {
            memory.cleared = nil
            memory.stopApproach = nil
        }

        // Walkers on a crosswalk ahead, signalized or not.
        for (crosswalkIndex, walker) in occupiedCrosswalks {
            let crosswalk = crosswalks[crosswalkIndex]
            let normal = crosswalk.crossesHorizontal ? CGVector(dx: 1, dy: 0) : CGVector(dx: 0, dy: 1)
            guard abs(h.dx * normal.dx + h.dy * normal.dy) > 0.5 else { continue }
            let band = crosswalk.band
            let corners = [CGPoint(x: band.minX, y: band.minY), CGPoint(x: band.maxX, y: band.minY),
                           CGPoint(x: band.minX, y: band.maxY), CGPoint(x: band.maxX, y: band.maxY)]
            let along = corners.map { ($0.x - me.position.x) * h.dx + ($0.y - me.position.y) * h.dy }
            let near = along.min() ?? 0
            let gap = near - half - 0.25
            guard gap > -0.2, gap < Self.lookahead else { continue }
            let walkerAlong = (walker.x - me.position.x) * h.dx + (walker.y - me.position.y) * h.dy
            let walkerLateral = (walker.x - me.position.x) * h.dy - (walker.y - me.position.y) * h.dx
            guard walkerAlong > 0, abs(walkerLateral) < 1.3 else { continue }
            limit(Self.safeSpeed(distance: gap), .pedestrian)
        }

        // The vehicle ahead in this lane or crossing its path.
        var crossOnly = true
        var leaderLimit: CGFloat = .infinity
        for (otherIndex, other) in vehicles.enumerated() where otherIndex != index {
            let rx = other.position.x - me.position.x, ry = other.position.y - me.position.y
            let along = rx * h.dx + ry * h.dy
            guard along > 0, along < Self.lookahead + me.length else { continue }
            let lateral = abs(rx * h.dy - ry * h.dx)
            let facing = h.dx * other.heading.dx + h.dy * other.heading.dy
            guard facing > -0.3 else { continue }
            let gap = Self.followingGap(leaderLength: other.length, followerLength: me.length)
            let inLane = lateral < 0.6 || (lateral < 0.9 && along < gap)
            guard inLane else { continue }
            let crossing = facing < 0.5
            if crossing {
                guard clock >= memory.crossIgnoreUntil else { continue }
                // Two crossing vehicles that both see the other ahead: only
                // the one farther from the conflict waits.
                let backAlong = -(rx * other.heading.dx + ry * other.heading.dy)
                let backLateral = abs(rx * other.heading.dy - ry * other.heading.dx)
                if backAlong > 0, backLateral < 0.6, backAlong > along || (backAlong == along && other.id < me.id) {
                    continue
                }
            }
            let leaderSpeed = max(0, other.speed * facing)
            let speed = Self.safeSpeed(distance: along - gap, leaderSpeed: crossing ? 0 : leaderSpeed)
            if speed < leaderLimit {
                leaderLimit = speed
                crossOnly = crossing
            }
        }
        // Bodies that would touch within the next half second, including
        // vehicles making intersecting turns or joining from an apron: a
        // turning car yields to straight traffic, otherwise the one farther
        // from the conflict waits. Poses ahead follow each car's own route.
        let mine = me.ahead ?? Self.straightAhead(me)
        let straight = Self.isAxisAligned(h) && Self.isAxisAligned(mine.heading)
        let reach = max(me.speed, 1) * Self.conflictHorizon
        for (otherIndex, other) in vehicles.enumerated() where otherIndex != index && clock >= memory.crossIgnoreUntil {
            let rx = other.position.x - me.position.x, ry = other.position.y - me.position.y
            guard abs(rx) + abs(ry) < me.length + other.length + 2 * reach + 1 else { continue }
            let theirs: (position: CGPoint, heading: CGVector) = other.speed > 0.05
                ? other.ahead ?? Self.straightAhead(other) : (other.position, other.heading)
            guard Self.bodiesOverlap(mine.position, mine.heading, me.length, me.width,
                                     theirs.position, theirs.heading, other.length, other.width, margin: 0.06)
                || Self.bodiesOverlap(mine.position, mine.heading, me.length, me.width,
                                      other.position, other.heading, other.length, other.width, margin: 0.06)
            else { continue }
            let otherStraight = Self.isAxisAligned(other.heading) && Self.isAxisAligned((other.ahead ?? theirs).heading)
            let yields: Bool
            if straight != otherStraight {
                yields = !straight
            } else {
                let mineAlong = rx * h.dx + ry * h.dy
                let theirAlong = -(rx * other.heading.dx + ry * other.heading.dy)
                yields = mineAlong > theirAlong + 0.01 || (abs(mineAlong - theirAlong) <= 0.01 && me.id > other.id)
            }
            if yields { leaderLimit = min(leaderLimit, 0) }
        }
        if leaderLimit < decision.target {
            limit(leaderLimit, .leader)
            if crossOnly, me.speed < 0.05 {
                memory.crossHold += dt
                if memory.crossHold > 6 {
                    memory.crossIgnoreUntil = clock + 1.5
                    memory.crossHold = 0
                }
            } else {
                memory.crossHold = 0
            }
        } else {
            memory.crossHold = 0
        }
        return decision
    }

    /// How far ahead, in seconds of travel, cars check for body conflicts.
    static let conflictHorizon: CGFloat = 0.5

    /// Route-free guess of a pose `conflictHorizon` ahead.
    static func straightAhead(_ car: CityTrafficParticipant) -> (position: CGPoint, heading: CGVector) {
        let reach = max(car.speed, 1) * conflictHorizon
        return (CGPoint(x: car.position.x + car.heading.dx * reach, y: car.position.y + car.heading.dy * reach), car.heading)
    }

    static func isAxisAligned(_ heading: CGVector) -> Bool { max(abs(heading.dx), abs(heading.dy)) > 0.995 }

    /// Oriented car bodies (centers, unit headings, length × width) overlap
    /// once each is grown by `margin`.
    static func bodiesOverlap(_ a: CGPoint, _ ha: CGVector, _ la: CGFloat, _ wa: CGFloat,
                              _ b: CGPoint, _ hb: CGVector, _ lb: CGFloat, _ wb: CGFloat, margin: CGFloat = 0) -> Bool {
        let d = CGVector(dx: b.x - a.x, dy: b.y - a.y)
        let axes = [ha, CGVector(dx: -ha.dy, dy: ha.dx), hb, CGVector(dx: -hb.dy, dy: hb.dx)]
        for axis in axes {
            func extent(_ h: CGVector, _ length: CGFloat, _ width: CGFloat) -> CGFloat {
                abs(h.dx * axis.dx + h.dy * axis.dy) * length / 2 + abs(-h.dy * axis.dx + h.dx * axis.dy) * width / 2 + margin
            }
            if abs(d.dx * axis.dx + d.dy * axis.dy) > extent(ha, la, wa) + extent(hb, lb, wb) { return false }
        }
        return true
    }

    /// No through-road vehicle is inside the box or closing on it.
    func crossTrafficClear(at controlIndex: Int, excluding index: Int, among vehicles: [CityTrafficParticipant]) -> Bool {
        let control = controls[controlIndex]
        let p = control.intersection.point
        let box = CGRect(x: p.x - control.intersection.verticalHalf, y: p.y - control.intersection.horizontalHalf,
                         width: control.intersection.verticalHalf * 2, height: control.intersection.horizontalHalf * 2)
            .insetBy(dx: -0.4, dy: -0.4)
        let majorHalf = control.majorAxis == .eastWest ? control.intersection.horizontalHalf : control.intersection.verticalHalf
        let alongMajor = control.majorAxis == .eastWest
        for (otherIndex, other) in vehicles.enumerated() where otherIndex != index {
            if box.contains(other.position) { return false }
            guard other.speed > 0.2, abs(alongMajor ? other.heading.dx : other.heading.dy) > 0.7 else { continue }
            let toCenter = (p.x - other.position.x) * other.heading.dx + (p.y - other.position.y) * other.heading.dy
            let lateral = abs((p.x - other.position.x) * other.heading.dy - (p.y - other.position.y) * other.heading.dx)
            if toCenter > 0, toCenter < 8, lateral < majorHalf + 0.3 { return false }
        }
        return true
    }

    /// Advances one vehicle's speed toward its decision with bounded
    /// acceleration and braking, and latches the brake light.
    static func apply(_ decision: Decision, speed: CGFloat, memory: inout CityTrafficMemory, dt: Double) -> CGFloat {
        let step = CGFloat(dt)
        let next: CGFloat
        if decision.target >= speed {
            next = min(decision.target, speed + acceleration * step)
        } else {
            next = max(decision.target, speed - hardBrake * step, 0)
        }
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
