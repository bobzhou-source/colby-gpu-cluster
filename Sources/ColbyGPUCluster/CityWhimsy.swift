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
    static func birds(date: Date, reduceMotion: Bool) -> [Bird] {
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
        return flock
    }

    /// All bands: returns a warm hot-air balloon crossing the world sky. Renderers draw it in
    /// their dynamic layer, applying `bob` to `z`, so province, city, and street all retain it.
    /// `celebration` (0..1) tows a pennant string when the cluster is fully taken.
    static func balloon(date: Date, reduceMotion: Bool, celebration: Double = 0) -> Balloon {
        let seconds = date.timeIntervalSinceReferenceDate
        let progress = reduceMotion ? 0.4 : positiveRemainder(seconds / 70, 1)
        let loop = reduceMotion ? 0 : Int(floor(seconds / 70))
        let tint = loop.isMultiple(of: 2)
            ? Tint(red: 1, green: 0.58, blue: 0.24, opacity: 0.92)
            : Tint(red: 0.96, green: 0.34, blue: 0.28, opacity: 0.92)
        return Balloon(
            x: CGFloat(-10 + 180 * progress),
            y: CGFloat(110 - 60 * progress),
            z: 20,
            bob: reduceMotion ? 0 : CGFloat(2 * sin(progress * .pi * 6)),
            tint: tint,
            celebration: min(1, max(0, celebration))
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

        /// Jaw lower-z drop while roaring.
        var jawDrop: CGFloat { roar * 0.62 }
        /// Head/neck/snout lift while roaring.
        var headRear: CGFloat { roar * 0.95 }
    }

    /// What the saucer should look at this cycle, derived from cluster data.
    /// All fields optional: a fully idle cluster leaves the UFO on patrol.
    struct UFOMission: Equatable, Sendable {
        /// World-space center of the busiest lit plot (most jobs, then load).
        var scanTarget: CGPoint?
        /// Scheduler job pressure at the scan target; drives beam strength while hovering.
        var scanIntensity: Double = 0
        /// World-space anchor of the pending-job queue.
        var queueTarget: CGPoint?
        var queueDepth: Int = 0
    }

    struct UFOEvent: Equatable, Sendable {
        let x: CGFloat
        let y: CGFloat
        let altitude: CGFloat
        let beam: CGFloat
    }

    /// A friendly kaiju patrols a narrow meadow habitat beside the city core,
    /// remaining discoverable as the camera moves through every zoom band.
    /// `energy` (0..1) follows cluster activity: a busy cluster keeps the
    /// kaiju lively; an empty one leaves it dozing with a barely-there bob.
    /// Reduced motion freezes it at a stable, fully connected stance.
    static func kaijuPose(date: Date, reduceMotion: Bool, bounds: CGRect, energy: Double = 1) -> KaijuPose {
        let patrolPeriod: Double = 36
        let phase = reduceMotion
            ? 0.31
            : positiveRemainder(date.timeIntervalSinceReferenceDate / patrolPeriod, 1)
        let seconds = date.timeIntervalSinceReferenceDate
        let travel = triangleWave(phase)
        let safe = bounds.insetBy(
            dx: CityCreatureGeometry.Kaiju.tailReach,
            dy: CityCreatureGeometry.Kaiju.footprint.height / 2 + 1
        )
        let liveliness = CGFloat(0.25 + 0.75 * min(1, max(0, energy)))
        // Lateral carriage sway rides on the patrol lane; the rig subtracts
        // it from the feet so planted toes never drift with the body roll.
        // Capped so lanes minus sway plus half a foot stay inside the
        // culled footprint depth.
        let sway = CGFloat(sin(phase * .pi * 4)) * min(0.25, safe.height * 0.008) * liveliness
        // Bound the patrol excursion rather than clipping stride after the
        // speed calculation. Every stance then cancels actual world travel,
        // including on large maps, without overstretching the leg rig.
        let walkPeriod: Double = 2.6
        let maximumStride: CGFloat = 0.5
        let patrolSpan = min(safe.width * 0.04, maximumStride * 2 * CGFloat(patrolPeriod / walkPeriod))
        let travelRate = reduceMotion ? CGFloat(0) : patrolSpan * 2 / CGFloat(patrolPeriod)
        let stride = travelRate * CGFloat(walkPeriod) / 4
        let x = safe.minX + safe.width * 0.75 + patrolSpan * (travel - 0.5)
        let y = safe.minY + safe.height * 0.454 + sway
        // Roar: a ~2s smooth pulse once per 36s patrol loop, while facing +x.
        let roarDistance = min(abs(phase - 0.22), 1 - abs(phase - 0.22))
        let roarRaw = max(0, 1 - roarDistance / 0.055)
        let roarEnvelope = roarRaw * roarRaw * (3 - 2 * roarRaw)
        return KaijuPose(
            x: x,
            y: y,
            heading: phase < 0.5 ? 1 : -1,
            bob: reduceMotion ? 0 : CGFloat(sin(phase * .pi * 8)) * 0.35 * liveliness,
            // Reduced motion freezes locomotion at a connected neutral
            // stance: step 0 parks both lift clocks at zero crossings, so
            // both feet ground on their stations with the chains level.
            step: reduceMotion ? 0 : CGFloat(positiveRemainder(seconds / walkPeriod, 1)),
            stride: reduceMotion ? 0 : stride,
            sway: sway,
            tailPhase: reduceMotion ? 1.1 : CGFloat(seconds * .pi * 2 / 5.2),
            roar: reduceMotion ? 0 : CGFloat(roarEnvelope) * liveliness,
            liveliness: liveliness
        )
    }

    /// A recurring saucer crosses the near-city sky where its ground beam and
    /// hull remain discoverable at every zoom band. Without a mission it
    /// patrols the legacy lane; with one it runs 90-second sorties - easing
    /// out to the busiest plot (or the pending queue every other loop),
    /// hovering low with a beam scaled to the target's load, then returning.
    static func ufoEvent(date: Date, reduceMotion: Bool, bounds: CGRect, mission: UFOMission? = nil) -> UFOEvent {
        let phase = reduceMotion
            ? 0.58
            : positiveRemainder(date.timeIntervalSinceReferenceDate / 28, 1)
        let kaijuPhase = reduceMotion
            ? 0.31
            : positiveRemainder(date.timeIntervalSinceReferenceDate / 36, 1)
        let companionLaneOffset: CGFloat = sin(kaijuPhase * .pi * 2) >= 0 ? 0.012 : 0
        let safe = bounds.insetBy(
            dx: CityCreatureGeometry.UFO.diameter / 2,
            dy: CityCreatureGeometry.UFO.diameter / 2
        )
        // Legacy patrol lane; also the anchor sorties depart from and return to.
        let patrol = (
            x: safe.minX + safe.width * (0.793 + companionLaneOffset + 0.03 * CGFloat(phase)),
            y: safe.minY + safe.height * 0.446 - safe.width * companionLaneOffset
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

        let seconds = date.timeIntervalSinceReferenceDate
        let sortieLength: Double = 90
        let loop = reduceMotion ? 0 : Int(floor(seconds / sortieLength))
        let sortie = reduceMotion ? 0.5 : positiveRemainder(seconds / sortieLength, 1)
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
        return UFOEvent(x: x, y: y, altitude: altitude, beam: beam)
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
