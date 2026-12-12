import CoreGraphics
import Foundation
import SwiftUI

/// Deterministic, world-space city life models. Every animated result is derived from its
/// input date and stable byte-hash seed; renderers project these coordinates with IsoProjection.
enum CityWhimsy {
    struct Tint: Equatable, Sendable {
        let red: Double
        let green: Double
        let blue: Double
        let opacity: Double

        var color: Color { Color(red: red, green: green, blue: blue).opacity(opacity) }
    }

    struct Puff: Equatable, Sendable {
        let x: CGFloat
        let y: CGFloat
        let z: CGFloat
        let radius: CGFloat
        let opacity: Double
    }


    /// Immutable polyline data prepared once and sampled repeatedly by animation frames.
    struct RouteMetrics: Sendable {
        struct Segment: Sendable {
            let startX: CGFloat
            let startY: CGFloat
            let endX: CGFloat
            let endY: CGFloat
            let length: CGFloat
            /// Distance from the route origin to this segment's start.
            let prefixLength: CGFloat
        }

        let segments: [Segment]
        let length: CGFloat
        private let fallback: (x: CGFloat, y: CGFloat)

        init(_ points: [(CGFloat, CGFloat)]) {
            fallback = points.first ?? (0, 0)
            var builtSegments: [Segment] = []
            builtSegments.reserveCapacity(max(0, points.count - 1))
            var accumulatedLength: CGFloat = 0

            for index in points.indices.dropLast() {
                let start = points[index]
                let end = points[points.index(after: index)]
                let segmentLength = hypot(end.0 - start.0, end.1 - start.1)
                guard segmentLength > 0 else { continue }
                builtSegments.append(
                    Segment(
                        startX: start.0,
                        startY: start.1,
                        endX: end.0,
                        endY: end.1,
                        length: segmentLength,
                        prefixLength: accumulatedLength
                    )
                )
                accumulatedLength += segmentLength
            }

            segments = builtSegments
            length = accumulatedLength
        }

        func sample(distance: CGFloat) -> (x: CGFloat, y: CGFloat) {
            guard let segment = segment(containing: distance) else { return fallback }
            let clamped = min(max(0, distance), length)
            let fraction = (clamped - segment.prefixLength) / segment.length
            return (
                segment.startX + (segment.endX - segment.startX) * fraction,
                segment.startY + (segment.endY - segment.startY) * fraction
            )
        }

        func sample(progress: CGFloat) -> (x: CGFloat, y: CGFloat, alongX: Bool) {
            guard let segment = segment(containing: length * min(max(0, progress), 1)) else {
                return (fallback.x, fallback.y, true)
            }
            let clamped = length * min(max(0, progress), 1)
            let fraction = (clamped - segment.prefixLength) / segment.length
            return (
                segment.startX + (segment.endX - segment.startX) * fraction,
                segment.startY + (segment.endY - segment.startY) * fraction,
                abs(segment.endX - segment.startX) >= abs(segment.endY - segment.startY)
            )
        }

        func segmentEndpoints(progress: CGFloat) -> (start: (x: CGFloat, y: CGFloat), end: (x: CGFloat, y: CGFloat))? {
            guard let segment = segment(containing: length * min(max(0, progress), 1)) else {
                return nil
            }
            return (
                start: (segment.startX, segment.startY),
                end: (segment.endX, segment.endY)
            )
        }

        private func segment(containing distance: CGFloat) -> Segment? {
            guard length > 0 else { return nil }
            let clamped = min(max(0, distance), length)
            var lower = 0
            var upper = segments.count
            while lower < upper {
                let midpoint = lower + (upper - lower) / 2
                if segments[midpoint].prefixLength + segments[midpoint].length < clamped {
                    lower = midpoint + 1
                } else {
                    upper = midpoint
                }
            }
            return lower < segments.count ? segments[lower] : segments.last
        }
    }




    struct Bird: Equatable, Sendable {
        let x: CGFloat
        let y: CGFloat
        let z: CGFloat
        let flapPhase: Double
    }

    struct Balloon: Equatable, Sendable {
        let x: CGFloat
        let y: CGFloat
        let z: CGFloat
        let bob: CGFloat
        let tint: Tint
        /// 0..1 festival state: at 1 the balloon tows a pennant string.
        let celebration: Double
        var wind: Double = 0
        var sway: CGFloat = 0
        var burner: Double = 0
        var burnerProgress: Double?
    }

    struct Spark: Equatable, Sendable {
        let x: CGFloat
        let y: CGFloat
        let z: CGFloat
        let radius: CGFloat
        let opacity: Double
        let tint: Tint
    }

    /// City band and closer: returns 2–4 rising puffs from a lit plot's tallest roof.
    /// `plotOrigin` is the plot's world x/y, so every returned coordinate is world-space.
    /// Province omits smoke; city renders it; street inherits the city layer.
    static func smokePuffs(plotID: String, plotOrigin: CGPoint, building: BuildingSpec, load: Double, date: Date, reduceMotion: Bool) -> [Puff] {
        let fill = min(1, max(0, load))
        let count = 2 + Int((fill * 2.999).rounded(.down))
        let baseX = plotOrigin.x + building.ox + building.bw / 2
        let baseY = plotOrigin.y + building.oy + building.bd / 2
        let seconds = date.timeIntervalSinceReferenceDate
        return (0..<count).map { index in
            let seed = unitSeed("\(plotID):smoke:\(index)")
            let cycle = reduceMotion ? positiveRemainder(seed + 0.31, 1) : positiveRemainder(seconds * (0.18 + fill * 0.24) + seed, 1)
            let rise = CGFloat(cycle * (2.1 + fill * 2.4))
            return Puff(x: baseX + CGFloat(seed - 0.5) * 0.7, y: baseY + CGFloat(seed * 0.7 - 0.35), z: building.h + rise, radius: 0.35 + CGFloat(cycle) * 0.85, opacity: max(0, (1 - cycle) * (0.34 + fill * 0.46)))
        }
    }

    /// City and street: red aviation-light opacity for towers at least 8 world units high.
    static func antennaBlink(plotID: String, date: Date) -> Double {
        let phase = positiveRemainder(date.timeIntervalSinceReferenceDate / 2.4 + unitSeed("\(plotID):blink"), 1)
        return 0.15 + 0.85 * pow(max(0, sin(phase * .pi * 2)), 3)
    }



    /// All bands: returns a five-bird flock crossing the world sky diagonally. Renderers draw
    /// sky life in their dynamic layer, so province, city, and street all retain the flock.
    static func birds(date: Date, reduceMotion: Bool, night: Double = 0,
                      storm: Bool = false, scatterSince: Date? = nil) -> [Bird] {
        guard night <= 0.5, !storm else { return [] }
        let seconds = date.timeIntervalSinceReferenceDate
        let progress = reduceMotion ? 0.35 : positiveRemainder(seconds / 45, 1)
        let leaderX = CGFloat(-20 + 200 * progress)
        let leaderY = CGFloat(30 + 24 * sin(progress * .pi * 2 * 0.5))
        let flapBase = reduceMotion ? 0 : seconds * 6
        var flock = [Bird(x: leaderX, y: leaderY, z: 15, flapPhase: flapBase)]

        for index in 1...2 {
            let distance = CGFloat(index)
            let flapPhase = reduceMotion ? 0 : flapBase + Double(index)
            flock.append(Bird(x: leaderX - 2.2 * distance, y: leaderY + 1.6 * distance, z: 15 - 0.3 * distance, flapPhase: flapPhase))
            flock.append(Bird(x: leaderX - 2.2 * distance, y: leaderY - 1.6 * distance, z: 15 - 0.3 * distance, flapPhase: flapPhase))
        }
        guard !reduceMotion, let scatterSince else { return flock }
        let elapsed = date.timeIntervalSince(scatterSince)
        guard (0..<3).contains(elapsed) else { return flock }
        let spread = CGFloat(sin(elapsed / 3 * .pi))
        for index in flock.indices {
            let bird = flock[index]
            let side = index.isMultiple(of: 2) ? -1.0 : 1.0
            let lane = CGFloat((index + 1) / 2)
            flock[index] = Bird(
                x: bird.x - lane * spread * 5, y: bird.y + side * lane * spread * 7,
                z: bird.z + spread * (2 + lane), flapPhase: bird.flapPhase + elapsed * 10
            )
        }
        return flock
    }

    /// All bands: returns a warm hot-air balloon crossing the world sky. Renderers draw it in
    /// their dynamic layer, applying `bob` to `z`, so province, city, and street all retain it.
    /// `celebration` (0..1) tows a pennant string when the cluster is fully taken.
    static func balloon(date: Date, reduceMotion: Bool, celebration: Double = 0,
                        wind: Double = 0, burnerSince: Date? = nil) -> Balloon {
        let seconds = date.timeIntervalSinceReferenceDate
        let gust = min(1, max(0, wind))
        // Wind changes the instantaneous drift without multiplying a weather
        // change by the epoch clock and teleporting the balloon on ingress.
        let clock = seconds / 70
        let base = positiveRemainder(clock, 1)
        let drift = base + 0.5 * gust * sin(base * 2 * .pi) / (2 * .pi)
        let progress = reduceMotion ? 0.4 : drift
        let loop = reduceMotion ? 0 : Int(floor(clock))
        let elapsed = burnerSince.map { date.timeIntervalSince($0) }
        let burst = elapsed.flatMap { (0..<3.2).contains($0) ? $0 / 3.2 : nil }
        let climb = burst.map { pow(sin($0 * .pi), 0.75) } ?? 0
        let burner = burst.map { min(1, (1 - $0) * 2.4) } ?? 0
        let sway = reduceMotion ? 0 : CGFloat(sin(seconds * (0.63 + gust * 0.4)) * gust)
        let tint = loop.isMultiple(of: 2)
            ? Tint(red: 1, green: 0.58, blue: 0.24, opacity: 0.92)
            : Tint(red: 0.96, green: 0.34, blue: 0.28, opacity: 0.92)
        return Balloon(
            x: CGFloat(-10 + 180 * progress),
            y: CGFloat(110 - 60 * progress),
            z: 20 + (reduceMotion ? 0 : 5.5 * climb),
            bob: reduceMotion ? 0 : CGFloat(2 * sin(progress * .pi * 6)) + sway * 0.8,
            tint: tint,
            celebration: min(1, max(0, celebration, burner * 0.8, gust * 0.8)),
            wind: gust, sway: sway, burner: burner, burnerProgress: burst
        )
    }

    /// City band and closer: warm sparks drifting over a fully idle plot at
    /// night - unused capacity twinkles instead of lighting windows. Each
    /// firefly rides a slow Lissajous around the anchor and pulses on its
    /// own deterministic clock.
    static func fireflies(
        plotID: String,
        anchor: (x: CGFloat, y: CGFloat),
        count: Int,
        date: Date,
        reduceMotion: Bool
    ) -> [Spark] {
        let seconds = date.timeIntervalSinceReferenceDate
        return (0..<max(0, count)).map { index in
            let seed = unitSeed("\(plotID):firefly:\(index)")
            let orbitX = 1.2 + unitSeed("\(plotID):firefly-orbit-x:\(index)") * 1.6
            let orbitY = 0.9 + unitSeed("\(plotID):firefly-orbit-y:\(index)") * 1.2
            let speed = 0.35 + seed * 0.4
            let phase = reduceMotion ? seed : positiveRemainder(seconds * speed + seed * 7, 1)
            let angle = phase * .pi * 2
            let blink = reduceMotion
                ? 0.7
                : 0.35 + 0.65 * pow(0.5 + 0.5 * sin(seconds * (2.2 + seed * 2) + seed * 20), 2)
            return Spark(
                x: anchor.x + CGFloat(cos(angle) * orbitX),
                y: anchor.y + CGFloat(sin(angle * 1.3) * orbitY),
                z: 0.9 + CGFloat(0.5 + 0.5 * sin(angle * 2 + seed * 9)),
                radius: 0.14,
                opacity: blink,
                tint: Tint(red: 0.78, green: 0.98, blue: 0.52, opacity: blink)
            )
        }
    }


    /// City band and closer: produces a rocket then a 12–16-spark burst after a plot is freed.
    /// `plotOrigin` is the world x/y launch site beneath the burst. Province omits fireworks; street inherits them. Reduced motion returns one static peak burst.
    static func fireworkParticles(plotID: String, plotOrigin: CGPoint, sinceLaunch: TimeInterval, reduceMotion: Bool) -> [Spark] {
        let launchSite = (x: plotOrigin.x, y: plotOrigin.y)
        if reduceMotion { return sparks(plotID: plotID, origin: launchSite, elapsed: 1.2, opacity: 0.78) }
        guard sinceLaunch >= 0 else { return [] }
        if sinceLaunch < 0.7 {
            let progress = CGFloat(sinceLaunch / 0.7)
            return [Spark(x: launchSite.x, y: launchSite.y, z: 0.3 + progress * 8, radius: 0.22, opacity: max(0, 1 - Double(progress) * 0.25), tint: Tint(red: 1, green: 0.78, blue: 0.33, opacity: 1))]
        }
        return sparks(plotID: plotID, origin: launchSite, elapsed: sinceLaunch - 0.7, opacity: max(0, 1 - (sinceLaunch - 0.7) / 2.5))
    }

    /// City band and closer: returns a slow sweep angle for an h200 plot's searchlight. Province omits it; street inherits it. The caller gates this to h200.
    static func searchlightAngle(plotID: String, date: Date) -> Angle? {
        let phase = positiveRemainder(date.timeIntervalSinceReferenceDate / 14 + unitSeed("\(plotID):searchlight"), 1)
        return .radians(-0.85 + sin(phase * .pi * 2) * 0.7)
    }




    private static func sparks(plotID: String, origin: (x: CGFloat, y: CGFloat), elapsed: TimeInterval, opacity: Double) -> [Spark] {
        let count = 12 + Int(unitSeed("\(plotID):firework-count") * 4.999)
        return (0..<count).map { index in
            let angle = (Double(index) / Double(count)) * .pi * 2 + unitSeed("\(plotID):spark-angle:\(index)") * 0.35
            let time = CGFloat(elapsed)
            let distance = CGFloat(2.2 + unitSeed("\(plotID):spark-speed:\(index)") * 1.8) * time
            return Spark(x: origin.x + cos(angle) * distance, y: origin.y + sin(angle) * distance, z: 8.3 + sin(angle) * distance - 0.85 * time * time, radius: 0.16, opacity: opacity, tint: Tint(red: 1, green: 0.46 + unitSeed("\(plotID):spark-tint:\(index)") * 0.4, blue: 0.20, opacity: opacity))
        }
    }

    private static func shopperEase(_ progress: Double) -> CGFloat {
        let value = min(1, max(0, progress))
        return CGFloat(value * value * (3 - 2 * value))
    }

    enum ActivityKind: CaseIterable, Equatable, Sendable {
        case picnic, kite, dogWalk, ballGame, gardening

        /// Ground extent the scene covers, relative to its anchor, in world
        /// units: every seated/standing actor's sprite half-width, the
        /// blanket, the corgi, the kite stake, the dog-walk orbit, the ball
        /// players and the sprout row. Airborne pieces (kite, ball) are not
        /// ground clutter and stay out of it.
        var extent: CGRect {
            switch self {
            case .picnic:
                // Blanket (4.4u-wide sprite) covers a ±1.1 ground diamond;
                // sitters at (∓1.15, ±1.15) and the corgi at (+0.35, +1.55)
                // add their sprite half-widths; the kite stake sits at x +1.25.
                CGRect(x: -1.6, y: -1.6, width: 3.2, height: 3.65)
            case .kite:
                CGRect(x: -0.6, y: -0.9, width: 1.8, height: 1.5)
            case .dogWalk:
                // Walker orbits ±1.1 × ±0.7; the corgi trails one more unit.
                CGRect(x: -2.45, y: -1.75, width: 4.9, height: 3.5)
            case .ballGame:
                CGRect(x: -2.25, y: -0.5, width: 4.5, height: 1.0)
            case .gardening:
                CGRect(x: -0.5, y: -0.5, width: 3.1, height: 1.5)
            }
        }

        func footprint(x: CGFloat, y: CGFloat) -> CGRect {
            extent.offsetBy(dx: x, dy: y)
        }
    }

    struct ActivityScene: Equatable, Sendable {
        let kind: ActivityKind
        /// World-space anchor: open meadow beside the plot when there is
        /// room, otherwise well inside the plaza slab.
        let x: CGFloat
        let y: CGFloat
        /// Ground elevation under the anchor: 0 on the meadow, the slab
        /// top on a plaza.
        var z: CGFloat = 0

        /// World rect the scene's actors and props occupy on the ground.
        var footprint: CGRect { kind.footprint(x: x, y: y) }
    }

    /// Height of the stone slab every plot sits on; plaza-top props draw here.
    static let plotSlabHeight: CGFloat = 0.7
    /// Extra gap between an activity and roads, sidewalks and plot curbs.
    static let activityMargin: CGFloat = 1.0
    /// The plot rim along the street-facing (y + d) edge is the curb lane
    /// parked cars use; plaza activities stay this far inside it.
    static let plotCurbLaneDepth: CGFloat = 1.6

    static func activityKind(plotID: String) -> ActivityKind {
        let seed = unitSeed("\(plotID)-activity")
        let kinds = ActivityKind.allCases
        return kinds[min(kinds.count - 1, Int(seed * Double(kinds.count)))]
    }

    /// Footprints an activity must clear when it sits on the open meadow.
    static let meadowActivityBlockers: Set<CityOccupancy.Tag> = [
        .road, .entryPath, .avenue, .river, .bridge, .plot, .building, .shop, .tree,
        .lamp, .intersection, .campground, .terrain, .prop, .parkedCar, .activity,
    ]

    /// Footprints an activity must clear when it falls back onto its plaza.
    static let plazaActivityBlockers: Set<CityOccupancy.Tag> = [
        .road, .entryPath, .avenue,
        .building, .shop, .tree, .lamp, .lotCorner, .prop, .parkedCar, .activity,
    ]

    /// Deterministic leisure vignette for a plot, resolved against the
    /// placement registry. The kind hashes from the plot id. The scene
    /// prefers open meadow just outside the plot's camera-facing edges (so
    /// picnics, kites and dog walks sit on grass, not stone), then any other
    /// meadow edge, then a plaza spot whose whole extent stays inside the
    /// curb and clear of every building, tree and the curb parking lane.
    /// Returns nil when nothing fits.
    static func activityScene(
        for plot: CityPlot,
        occupancy: CityOccupancy,
        groundBounds: CGRect?
    ) -> ActivityScene? {
        guard !plot.isCivic else { return nil }
        let kind = activityKind(plotID: plot.id)
        let extent = kind.extent
        let plotRect = CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d)
        let gap = activityMargin
        let rotation = Int(unitSeed("\(plot.id)-activity-corner") * 3)
        func along(_ count: Int) -> [CGFloat] {
            let fractions: [CGFloat] = [0.3, 0.55, 0.8]
            return (0..<count).map { fractions[(rotation + $0) % fractions.count] }
        }
        // Meadow candidates, camera-facing edges first (+y, +x), then the
        // far edges, each sampled at three hash-rotated stations.
        var meadow: [(CGFloat, CGFloat)] = []
        for fraction in along(3) {
            meadow.append((plot.x + plot.w * fraction, plotRect.maxY + gap - extent.minY))
        }
        for fraction in along(3) {
            meadow.append((plotRect.maxX + gap - extent.minX, plot.y + plot.d * fraction))
        }
        for fraction in along(3) {
            meadow.append((plot.x + plot.w * fraction, plotRect.minY - gap - extent.maxY))
        }
        for fraction in along(3) {
            meadow.append((plotRect.minX - gap - extent.maxX, plot.y + plot.d * fraction))
        }
        let safeGround = groundBounds?.insetBy(dx: 3, dy: 3)
        for (cx, cy) in meadow {
            let rect = kind.footprint(x: cx, y: cy)
            if let safeGround, !safeGround.contains(rect) { continue }
            guard occupancy.isClear(rect: rect.insetBy(dx: -gap, dy: -gap), blockedBy: meadowActivityBlockers) else { continue }
            return ActivityScene(kind: kind, x: cx, y: cy, z: 0)
        }
        // Plaza fallback: the whole extent inside the curb stroke, off the
        // street-facing curb lane, clear of buildings and trees.
        let inner = CGRect(
            x: plotRect.minX + gap,
            y: plotRect.minY + gap,
            width: plotRect.width - gap - gap,
            height: plotRect.height - gap - plotCurbLaneDepth
        )
        guard inner.width >= extent.width, inner.height >= extent.height else { return nil }
        let minX = inner.minX - extent.minX, maxX = inner.maxX - extent.maxX
        let minY = inner.minY - extent.minY, maxY = inner.maxY - extent.maxY
        let plaza: [(CGFloat, CGFloat)] = [
            (minX, maxY), (maxX, maxY), ((minX + maxX) / 2, maxY),
            (maxX, (minY + maxY) / 2), (minX, (minY + maxY) / 2),
            (minX, minY), (maxX, minY), ((minX + maxX) / 2, minY),
        ]
        let start = Int(unitSeed("\(plot.id)-activity-corner") * Double(plaza.count))
        for offset in 0..<plaza.count {
            let (cx, cy) = plaza[(start + offset) % plaza.count]
            let rect = kind.footprint(x: cx, y: cy)
            guard occupancy.isClear(rect: rect.insetBy(dx: -0.4, dy: -0.4), blockedBy: plazaActivityBlockers) else { continue }
            return ActivityScene(kind: kind, x: cx, y: cy, z: plotSlabHeight)
        }
        return nil
    }

    struct KaijuPose: Equatable, Sendable {
        let x: CGFloat
        let y: CGFloat
        let heading: CGFloat
        let bob: CGFloat
        /// Walk-cycle phase 0...1; the two feet alternate lifts off this.
        var step: CGFloat = 0.31
        /// Foot fore-aft half-excursion in world units. Derived from the
        /// patrol speed (travelRate * walkPeriod / 4) so a stance foot's
        /// linear backtrack cancels the body's ground speed exactly and
        /// planted feet never slide.
        var stride: CGFloat = 0.2
        /// Lateral carriage sway; the rig subtracts it from the feet so
        /// planted toes keep the patrol lane while the body rolls.
        var sway: CGFloat = 0
        /// Tail-wag clock in radians; the rig phase-shifts it per segment
        /// so the tail ripples instead of swinging as one stick.
        var tailPhase: CGFloat = 1.1
        /// Roar envelope 0...1: jaw drop, head rear, dorsal glow, breath.
        var roar: CGFloat = 0
        /// Cluster-derived liveliness 0...1; scales every motion amplitude.
        var liveliness: CGFloat = 1
        var state: KaijuState = .meadowLounge
        var dorsalCharge: Double = 0
        var roarProgress: Double?
        var reasonText = "Lounging by the river"

        /// Jaw lower-z drop while roaring.
        var jawDrop: CGFloat { roar * 0.62 }
        /// Head/neck/snout lift while roaring.
        var headRear: CGFloat { roar * 0.95 }
    }

    enum KaijuState: Equatable, Sendable {
        case meadowLounge, heatPatrol, roarSalute, stormFlinch
    }

    struct KaijuHabitat: Sendable {
        let corridor: RouteMetrics

        init(bounds: CGRect, occupancy: CityOccupancy) {
            // A bank entrance leads into the eastern meadow, then follows
            // the pad perimeter toward the southern meadow. Sweep the
            // largest art footprint along every accepted segment, rather
            // than trusting endpoints or collision-testing animation frames.
            let obstacles = occupancy.footprints.filter {
                switch $0.tag {
                case .plot, .building, .shop, .bridge, .campground, .terrain: true
                default: false
                }
            }
            let shore: [(CGFloat, CGFloat)] = [0.16, 0.12, 0.08, 0.04].map { s in
                CityScape.riverPoint(s, lateral: CityScape.riverHalfWidth(s) + CityScape.riverLagoonBulge(s) + 5)
            }
            let east = bounds.maxX - 5
            let south = bounds.maxY - 8.5
            let north = min(south, bounds.minY + CityCreatureGeometry.Kaiju.tailReach + 0.5)
            let lane = max(bounds.minX + 5, min(east, shore.last?.0 ?? east))
            let bank = shore.map { (max(bounds.minX + 5, min(east, $0.0)), max(north, min(south, $0.1))) }
            let approachY = bank.last?.1 ?? north
            let southWest = max(bounds.minX + 20, obstacles.lazy.filter { $0.tag == .plot }.map(\.rect.minX).min() ?? lane)
            let waypoints = bank + [(east, approachY), (east, south), (min(east, southWest), south)]

            func clear(_ a: (CGFloat, CGFloat), _ b: (CGFloat, CGFloat)) -> Bool {
                let swept = CityCreatureGeometry.kaijuFootprint(for: KaijuPose(x: a.0, y: a.1, heading: -1, bob: 0))
                    .union(CityCreatureGeometry.kaijuFootprint(for: KaijuPose(x: b.0, y: b.1, heading: -1, bob: 0)))
                    .insetBy(dx: -0.25, dy: -0.25)
                return bounds.contains(swept) && !obstacles.contains { $0.rect.intersects(swept) }
            }

            var route: [(CGFloat, CGFloat)] = []
            var best: [(CGFloat, CGFloat)] = []
            var length: CGFloat = 0
            var bestLength: CGFloat = -1
            for (a, b) in zip(waypoints, waypoints.dropFirst()) {
                let steps = max(1, Int(ceil(hypot(b.0 - a.0, b.1 - a.1) / 3)))
                for step in 0..<steps {
                    func point(_ step: Int) -> (CGFloat, CGFloat) {
                        let t = CGFloat(step) / CGFloat(steps)
                        return (a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t)
                    }
                    let start = point(step), end = point(step + 1)
                    if clear(start, end) {
                        if route.isEmpty { route.append(start) }
                        route.append(end)
                        length += hypot(end.0 - start.0, end.1 - start.1)
                    } else if !route.isEmpty {
                        if length > bestLength {
                            bestLength = length
                            swap(&best, &route)
                        }
                        route.removeAll(keepingCapacity: true)
                        length = 0
                    }
                }
            }
            if length > bestLength && !route.isEmpty { best = route }
            if let entry = best.first {
                let connector = Self.connectShore(to: entry, bounds: bounds, obstacles: obstacles, clear: clear)
                corridor = RouteMetrics(connector + best)
            } else {
                corridor = RouteMetrics(waypoints.first { clear($0, $0) }.map { [$0] } ?? [(lane, approachY)])
            }
        }

        /// Find a route through open ground where a straight approach from the
        /// river is blocked. Rasterize swept keep-outs just once per map, then
        /// trace the shortest walk from the perimeter to an unobstructed bank.
        private static func connectShore(
            to entry: (CGFloat, CGFloat), bounds: CGRect, obstacles: [CityOccupancy.Footprint],
            clear: ((CGFloat, CGFloat), (CGFloat, CGFloat)) -> Bool
        ) -> [(CGFloat, CGFloat)] {
            func bank(at y: CGFloat) -> (station: CGFloat, x: CGFloat) {
                let s = min(1, max(0, (y - 28) / 112))
                return (s, CityScape.riverPoint(s, lateral: CityScape.riverHalfWidth(s) + CityScape.riverLagoonBulge(s)).x)
            }
            let entryBank = bank(at: entry.1)
            if entry.0 >= entryBank.x - 1, entry.0 <= entryBank.x + 12, (28...140).contains(entry.1) { return [] }
            let footprint = CityCreatureGeometry.kaijuFootprint(for: KaijuPose(x: 0, y: 0, heading: -1, bob: 0))
            let west = bounds.minX - footprint.minX + 0.5
            let north = bounds.minY - footprint.minY + 0.5
            let east = bounds.maxX - footprint.maxX - 0.5
            let south = bounds.maxY - footprint.maxY - 0.5
            guard east > west, south > north else { return [] }
            let width = max(2, Int(ceil((east - west) / 3)) + 1)
            let height = max(2, Int(ceil((south - north) / 3)) + 1)
            let dx = (east - west) / CGFloat(width - 1)
            let dy = (south - north) / CGFloat(height - 1)
            func point(_ cell: Int) -> (CGFloat, CGFloat) {
                (west + CGFloat(cell % width) * dx, north + CGFloat(cell / width) * dy)
            }
            let unvisited = -1, blocked = -2
            var parents = [Int](repeating: unvisited, count: width * height)
            for obstacle in obstacles {
                // Include half a grid step around every sampled center. With
                // axis-aligned neighbors this checks the entire swept segment,
                // not just its endpoints.
                let box = obstacle.rect
                let left = max(0, Int(ceil((box.minX - footprint.maxX - dx / 2 - west) / dx)))
                let right = min(width - 1, Int(floor((box.maxX - footprint.minX + dx / 2 - west) / dx)))
                let top = max(0, Int(ceil((box.minY - footprint.maxY - dy / 2 - north) / dy)))
                let bottom = min(height - 1, Int(floor((box.maxY - footprint.minY + dy / 2 - north) / dy)))
                if left > right || top > bottom { continue }
                for row in top...bottom {
                    for cell in (row * width + left)...(row * width + right) { parents[cell] = blocked }
                }
            }
            var shoreColumns = [Int](repeating: -1, count: height)
            for row in 0..<height {
                let y = north + CGFloat(row) * dy
                let (s, bankX) = bank(at: y)
                let first = min(width, max(0, Int(ceil((bankX - 1 - west) / dx))))
                for column in 0..<first { parents[row * width + column] = blocked }
                if (28...140).contains(y), !(0.30...0.70).contains(s), first < width {
                    shoreColumns[row] = min(width - 1, Int(floor((bankX + 11 - west) / dx)))
                }
            }

            let column = min(width - 1, max(0, Int(((entry.0 - west) / dx).rounded())))
            let row = min(height - 1, max(0, Int(((entry.1 - north) / dy).rounded())))
            var frontier: [Int] = []
            for y in max(0, row - 1)...min(height - 1, row + 1) {
                for x in max(0, column - 1)...min(width - 1, column + 1) {
                    let cell = y * width + x
                    guard parents[cell] == unvisited, clear(entry, point(cell)) else { continue }
                    parents[cell] = cell
                    frontier.append(cell)
                }
            }
            var head = 0
            while head < frontier.count {
                let cell = frontier[head]
                let x = cell % width, y = cell / width
                if x <= shoreColumns[y] {
                    var path = [point(cell)]
                    var current = cell
                    while parents[current] != current {
                        current = parents[current]
                        path.append(point(current))
                    }
                    return path
                }
                func visit(_ next: Int) {
                    guard parents[next] == unvisited else { return }
                    parents[next] = cell
                    frontier.append(next)
                }
                if x > 0 { visit(cell - 1) }
                if y > 0 { visit(cell - width) }
                if y + 1 < height { visit(cell + width) }
                if x + 1 < width { visit(cell + 1) }
                head += 1
            }
            return []
        }

        func distance(nearest target: CGPoint) -> CGFloat {
            var result: CGFloat = 0
            var best = CGFloat.infinity
            for segment in corridor.segments {
                let dx = segment.endX - segment.startX, dy = segment.endY - segment.startY
                let tx = target.x - segment.startX, ty = target.y - segment.startY
                let t = min(1, max(0, (tx * dx + ty * dy) / (segment.length * segment.length)))
                let x = tx - dx * t, y = ty - dy * t
                let distance = x * x + y * y
                if distance < best {
                    best = distance
                    result = segment.prefixLength + t * segment.length
                }
            }
            return result
        }
    }

    struct KaijuLure: Equatable, Sendable {
        let anchor: CGPoint
        let dorsalCharge: Double
        let reasonText: String

        static func hottest(in scape: CityScape, mood: ClusterMood, vitals: ClusterVitals) -> Self? {
            var best: (plot: CityPlot, temperature: Double?, utilization: Double?, power: Double?, score: Double)?
            for plot in scape.plots where !plot.isCivic {
                guard let node = mood.nodesByPlotID[plot.id], !node.isDrained else { continue }
                let slot = mood.slotTelemetry(plotID: plot.id)
                let temperature = slot?.temperatureCelsius ?? node.temperatureCelsius
                let utilization = slot?.utilizationPercent.map { $0 / 100 } ?? node.utilization
                let power = slot?.powerDrawWatts ?? node.powerDrawWatts
                let hot = (temperature ?? 0) >= 72, busy = (utilization ?? 0) >= 0.80
                guard hot || busy || plot.id == vitals.busiestPlotID else { continue }
                let score = hot ? 2 + (temperature ?? 0) / 100 : busy ? 1 + (utilization ?? 0) : 0
                if score > (best?.score ?? -.infinity) {
                    best = (plot, temperature, utilization, power, score)
                }
            }
            guard let best else { return nil }
            let plot = best.plot
            var reason = "Drawn to \(plot.node.name)"
            if let temperature = best.temperature { reason += " · \(Int(temperature.rounded()))°C" }
            if let utilization = best.utilization { reason += " · \(Int((utilization * 100).rounded()))% GPU" }
            let utilization = best.utilization ?? mood.nodesByPlotID[plot.id]?.load ?? mood.load
            let charge = min(1, max(0, best.power.map { 0.65 * utilization + 0.35 * min(1, $0 / 400) } ?? utilization))
            return Self(anchor: CGPoint(x: plot.x + plot.w / 2, y: plot.y + plot.d / 2),
                        dorsalCharge: charge, reasonText: reason)
        }
    }

    struct KaijuSalute: Equatable, Sendable {
        static let duration: TimeInterval = 2.6
        let start: Date
        let reasonText: String
    }

    static func kaijuRoamer(date: Date, reduceMotion: Bool, habitat: KaijuHabitat,
                            patrolAnchor: CGFloat?, load: Double, charge: Double,
                            patrolReason: String?, salute: KaijuSalute?, flash: Double,
                            travelCenter: CGFloat? = nil) -> KaijuPose {
        let seconds = date.timeIntervalSinceReferenceDate
        let patrol = patrolAnchor != nil || load >= 0.35
        let roarProgress = salute.flatMap {
            let elapsed = date.timeIntervalSince($0.start)
            return (0..<KaijuSalute.duration).contains(elapsed) ? elapsed / KaijuSalute.duration : nil
        }
        let state: KaijuState = flash > 0.04 ? .stormFlinch
            : roarProgress != nil ? .roarSalute : patrol ? .heatPatrol : .meadowLounge
        let length = habitat.corridor.length
        let range = min(length / 2, 5)
        let center = travelCenter ?? patrolAnchor ?? (patrol ? length * 0.65 : range)
        let period = 64.0
        let gaitDate = roarProgress == nil ? date : salute?.start ?? date
        let gaitTime = gaitDate.timeIntervalSinceReferenceDate
        let phase = positiveRemainder(gaitTime / period, 1)
        let offset = reduceMotion ? 0 : (2 * triangleWave(phase) - 1) * range
        let distance = center + offset
        let point = habitat.corridor.sample(distance: distance)
        let motion = !reduceMotion && state != .stormFlinch && state != .roarSalute && range > 0
        let walkPeriod = 2.6
        let step = motion ? CGFloat(positiveRemainder(gaitTime / walkPeriod, 1)) : 0
        let flinch = reduceMotion ? 0 : CGFloat(min(1, flash))
        let roar = roarProgress.map { reduceMotion ? 0.85 : min(1, $0 * 8, (1 - $0) * 5) } ?? 0
        let reason = switch state {
        case .meadowLounge: "Lounging by the river"
        case .heatPatrol: patrolReason ?? "Patrolling the meadow"
        case .roarSalute: salute?.reasonText ?? "Saluting the city"
        case .stormFlinch: "Startled by lightning"
        }
        return KaijuPose(
            x: point.x, y: point.y, heading: -1,
            bob: (motion ? 0.16 * sin(step * .pi * 2) : 0) - 0.62 * flinch,
            step: step, stride: motion && (0..<length).contains(distance) ? range * CGFloat(walkPeriod / period) : 0,
            sway: 0, tailPhase: reduceMotion ? 1.1 : CGFloat(seconds * .pi * 2 / 5.2),
            roar: state == .stormFlinch ? 0 : CGFloat(roar), liveliness: patrol ? 0.85 : 0.32,
            state: state, dorsalCharge: charge, roarProgress: state == .roarSalute ? roarProgress : nil,
            reasonText: reason
        )
    }

    /// What the saucer should look at this cycle, derived from cluster data.
    /// All fields optional: a fully idle cluster leaves the UFO on patrol.
    struct UFOMission: Equatable, Sendable {
        /// World-space center of the busiest lit plot (most jobs, then load).
        var scanTarget: CGPoint?
        var scanSite: String?
        /// Scheduler job pressure at the scan target; drives beam strength while hovering.
        var scanIntensity: Double = 0
        /// World-space anchor of the pending-job queue.
        var queueTarget: CGPoint?
        var queueDepth: Int = 0
    }

    enum UFOBeamTint: Equatable, Sendable {
        case cyan, marigold, amber, coral

        var rgb: UInt32 {
            switch self {
            case .cyan: 0x59E8F6
            case .marigold: 0xFFDB68
            case .amber: 0xFFAC43
            case .coral: 0xFF7970
            }
        }

        var pigment: RGB {
            RGB(r: Double((rgb >> 16) & 255), g: Double((rgb >> 8) & 255), b: Double(rgb & 255))
        }
    }

    struct UFOInvestigation: Equatable, Sendable {
        static let duration: TimeInterval = 15
        let start: Date
        let target: CGPoint
        let tint: UFOBeamTint
        let reasonText: String
    }

    struct UFOEvent: Equatable, Sendable {
        let x: CGFloat
        let y: CGFloat
        let altitude: CGFloat
        let beam: CGFloat
        var tint: UFOBeamTint = .cyan
        var reasonText = "Patrolling the river"

        var worldCenter: CGPoint { CGPoint(x: x, y: y) }
        var projectedCenter: CGPoint { IsoProjection.project(x, y, altitude) }

        var groundLight: CityPixelLight {
            let density = Float(CitySpriteAtlas.groundTexelsPerWorldUnit)
            // The wide lower cone catches both ground and elevated roofs.
            return CityPixelLight(position: SIMD3(Float(x), Float(y), 3.5) * density,
                                  color: tint.rgb, radius: (6 + 3 * Float(beam)) * density,
                                  intensity: 1.45 * Float(beam))
        }
    }

    /// The 90-second patrol can detour to the busiest plot or pending queue.
    /// New scheduler events interrupt it for a dedicated inspection.
    static func ufoEvent(date: Date, reduceMotion: Bool, bounds: CGRect, mission: UFOMission? = nil,
                         investigation: UFOInvestigation? = nil) -> UFOEvent {
        let patrol = ufoPatrol(date: date, reduceMotion: reduceMotion, bounds: bounds, mission: mission)
        guard let investigation else { return patrol }
        let elapsed = date.timeIntervalSince(investigation.start)
        guard (0..<UFOInvestigation.duration).contains(elapsed) else { return patrol }
        let approach = min(1, elapsed / 2.6)
        let depart = max(0, min(1, (elapsed - 11) / (UFOInvestigation.duration - 11)))
        func smooth(_ value: Double) -> Double { value * value * (3 - 2 * value) }
        let toward = reduceMotion ? 1 : smooth(approach) * (1 - smooth(depart))
        let target = investigation.target
        return UFOEvent(
            x: patrol.x + (target.x - patrol.x) * toward,
            y: patrol.y + (target.y - patrol.y) * toward,
            altitude: patrol.altitude + (15.8 - patrol.altitude) * toward,
            beam: patrol.beam + (0.94 - patrol.beam) * toward,
            tint: investigation.tint, reasonText: investigation.reasonText
        )
    }

    private static func ufoPatrol(date: Date, reduceMotion: Bool, bounds: CGRect, mission: UFOMission?) -> UFOEvent {
        let seconds = date.timeIntervalSinceReferenceDate
        let sortieLength: Double = 90
        let phase = reduceMotion ? 0.58 : positiveRemainder(seconds / sortieLength, 1)
        let sweep = 0.5 - 0.5 * cos(phase * .pi * 2)
        let safe = bounds.insetBy(
            dx: CityCreatureGeometry.UFO.diameter / 2,
            dy: CityCreatureGeometry.UFO.diameter / 2
        )
        // The quiet flight lane also anchors sortie departures and returns.
        let patrol = (
            x: safe.minX + safe.width * (0.799 + 0.03 * sweep),
            y: safe.minY + safe.height * 0.446
        )
        guard let mission, mission.scanTarget != nil || mission.queueTarget != nil else {
            return UFOEvent(
                x: patrol.x,
                y: patrol.y,
                altitude: 22.4 + CGFloat(sin(phase * .pi * 2)) * 1.5,
                beam: reduceMotion
                    ? 0.42
                    : 0.34 + 0.28 * triangleWave(phase * 2)
            )
        }

        let loop = reduceMotion ? 0 : Int(floor(seconds / sortieLength))
        let sortie = reduceMotion ? 0.5 : phase
        // Alternate between scanning the busiest plot and inspecting the queue.
        let visitQueue = mission.queueDepth > 0
            && mission.queueTarget != nil
            && (mission.scanTarget == nil || loop % 2 == 1)
        let destination = visitQueue ? mission.queueTarget! : mission.scanTarget
        guard let target = destination else {
            // Work exists only in the other category this loop; hold the lane.
            return UFOEvent(x: patrol.x, y: patrol.y, altitude: 22.4, beam: 0.2)
        }
        let beamStrength = visitQueue
            ? min(1, 0.3 + 0.12 * Double(mission.queueDepth))
            : 0.35 + 0.65 * min(1, max(0, mission.scanIntensity))

        // Sortie envelope: approach (0..0.3), hover (0.3..0.75), depart (0.75..1).
        let approach = min(1, CGFloat(sortie / 0.3))
        let depart = sortie > 0.75 ? CGFloat((sortie - 0.75) / 0.25) : 0
        let easedApproach = approach * approach * (3 - 2 * approach)
        let easedDepart = depart * depart * (3 - 2 * depart)
        let toward = easedApproach * (1 - easedDepart)
        // Slow inspection drift while hovering.
        let hover = min(1, max(0, (CGFloat(sortie) - 0.3) / 0.12)) * (1 - easedDepart)
        let driftAngle = seconds * 0.9
        let drift = (
            x: cos(driftAngle) * 1.1 * hover,
            y: sin(driftAngle) * 0.8 * hover
        )
        let x = patrol.x + (target.x + drift.x - patrol.x) * toward
        let y = patrol.y + (target.y + drift.y - patrol.y) * toward
        let altitude = 22.4 - 5.6 * hover + CGFloat(sin(seconds * 1.7)) * 0.5 * hover
        let pulse = reduceMotion ? 0.5 : 0.5 + 0.5 * sin(seconds * 2.3)
        let beam = 0.15 + (beamStrength - 0.15) * hover * (0.75 + 0.25 * pulse)
        let reason: String
        if toward < 0.25 {
            reason = "Patrolling the river"
        } else if visitQueue {
            reason = "Surveying the queue · \(mission.queueDepth) pending"
        } else {
            reason = mission.scanSite.map { "Scanning busy district · \($0)" } ?? "Scanning the busiest district"
        }
        return UFOEvent(x: x, y: y, altitude: altitude, beam: beam, reasonText: reason)
    }

    private static func triangleWave(_ value: Double) -> CGFloat { CGFloat(1 - abs(2 * positiveRemainder(value, 1) - 1)) }

    static func unitSeed(_ value: String) -> Double {
        let hash = value.utf8.reduce(UInt64(1_469_598_103_934_665_603)) { partial, byte in (partial ^ UInt64(byte)) &* 1_099_511_628_211 }
        return Double(hash % 1_000_000) / 1_000_000
    }

    static func positiveRemainder(_ value: Double, _ modulus: Double) -> Double {
        let remainder = value.truncatingRemainder(dividingBy: modulus)
        return remainder >= 0 ? remainder : remainder + modulus
    }
}
