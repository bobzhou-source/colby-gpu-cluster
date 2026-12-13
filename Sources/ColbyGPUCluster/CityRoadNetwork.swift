import CoreGraphics

/// One paved road of the connected grid between GPU district rows:
/// boulevards along every row front, cross-streets in the gaps between
/// blocks, and connectors carrying internal block streets out to the grid.
struct CityRoad: Sendable {
    enum Kind: Sendable, Equatable { case boulevard, crossStreet, connector }

    let points: [(CGFloat, CGFloat)]
    let halfWidth: CGFloat
    let kind: Kind

    static let boulevardHalfWidth: CGFloat = 3
    /// The south boulevard narrows above the civic works gate so its
    /// sidewalk stays clear of the quarter's own street.
    static let civicSouthHalfWidth: CGFloat = 1.8
    /// Cross-streets fill the 6 wu gap between blocks: 4 wu of asphalt and
    /// a 1 wu sidewalk on each side, flush with both blocks.
    static let crossStreetHalfWidth: CGFloat = 2

    /// Occupancy class: wide roads read as avenue, narrow ones as street.
    var occupancyTag: CityOccupancy.Tag { halfWidth > 1 ? .avenue : .road }
}

/// What a local street is for; it sets the painted asphalt width.
enum CityLocalStreetRole: Sendable, Equatable {
    /// Plot driveway stub from the boulevard; the entry drive paints it.
    case ingress
    /// Street between two plot columns or rows inside a block.
    case block
    /// Civic quarter street off the works gate.
    case civic

    var halfWidth: CGFloat { self == .block ? 0.95 : 0.5 }
}

/// Shared road-network geometry: the painter, nav graph and occupancy read
/// the same merged segments, intersection boxes and crosswalks.
struct CityRoadNetwork: Sendable {
    /// Wide roads get a full 1 wu sidewalk, which runs flush to the plot
    /// edge along every boulevard and cross-street; block streets a 0.6 one.
    static func sidewalkWidth(forHalf half: CGFloat) -> CGFloat { half >= 1.5 ? CityScale.sidewalkWidth : 0.6 }
    static let curbWidth: CGFloat = 0.14
    /// Painted half-width of an entry drive; its occupancy keeps 1.5.
    static let entryDriveHalfWidth: CGFloat = 0.9
    /// Zebra depth along the crossed road, and its centre's distance past
    /// the other road's asphalt edge.
    static let crosswalkDepth: CGFloat = 0.9
    static let crosswalkSetback: CGFloat = 0.6
    /// Crosswalk landings sit mid-sidewalk, like the nav sidewalk nodes.
    static let landingOffset: CGFloat = 0.33
    /// Only roads at least this wide get zebra crossings.
    static let crosswalkMinimumHalfWidth: CGFloat = 1.5

    static let northRiverCrossing: [((CGFloat, CGFloat), (CGFloat, CGFloat))] = [
        ((60, 60), (60, 76)), ((60, 76), (78, 76)), ((78, 76), (78, 90)),
    ]
    /// With the bridge sprite, the north-bank avenue runs along dry land to
    /// the bridge's north abutment instead of the legacy crossing.
    static let cleanBridgeApproach: [(CGFloat, CGFloat)] = [(60, 60), (60, 67), (78, 67), (78, 74)]

    enum Marking: Sendable, Hashable { case boulevard, street }

    enum Layer: Sendable, Hashable, CaseIterable {
        case city
        /// Civic quarter streets; unpainted over the works chasm.
        case civic
        /// Legacy avenue crossing, replaced by `cleanApproach` when the
        /// bridge sprite draws.
        case northCrossing
        case cleanApproach
    }

    struct Segment: Sendable, Equatable {
        let a: CGPoint
        let b: CGPoint
        let half: CGFloat
        let marking: Marking
        let layer: Layer
        let hasSidewalks: Bool

        var isHorizontal: Bool { a.y == b.y && a.x != b.x }
        var isVertical: Bool { a.x == b.x && a.y != b.y }
    }

    struct Intersection: Sendable, Equatable {
        let point: CGPoint
        /// Half-width of the east-west road (the box's north-south half).
        let horizontalHalf: CGFloat
        /// Half-width of the north-south road (the box's east-west half).
        let verticalHalf: CGFloat
    }

    /// A zebra across one road beside an intersection.
    struct Crosswalk: Sendable, Equatable {
        let center: CGPoint
        /// True when the crossed road runs east-west.
        let crossesHorizontal: Bool
        let roadHalf: CGFloat

        /// Sidewalk landings on either side; the nav graph links these.
        var landings: (CGPoint, CGPoint) {
            let reach = roadHalf + CityRoadNetwork.landingOffset
            return crossesHorizontal
                ? (CGPoint(x: center.x, y: center.y - reach), CGPoint(x: center.x, y: center.y + reach))
                : (CGPoint(x: center.x - reach, y: center.y), CGPoint(x: center.x + reach, y: center.y))
        }

        /// World rect of the painted band, curb to curb.
        var band: CGRect {
            let depth = CityRoadNetwork.crosswalkDepth
            return crossesHorizontal
                ? CGRect(x: center.x - depth / 2, y: center.y - roadHalf, width: depth, height: roadHalf * 2)
                : CGRect(x: center.x - roadHalf, y: center.y - depth / 2, width: roadHalf * 2, height: depth)
        }
    }

    let segments: [Segment]
    let intersections: [Intersection]
    let crosswalks: [Crosswalk]

    static let empty = CityRoadNetwork(segments: [], intersections: [], crosswalks: [])

    private init(segments: [Segment], intersections: [Intersection], crosswalks: [Crosswalk]) {
        self.segments = segments
        self.intersections = intersections
        self.crosswalks = crosswalks
    }

    init(
        avenue: [(CGFloat, CGFloat)],
        arterials: [CityRoad],
        localStreets: [[(CGFloat, CGFloat)]],
        localStreetRoles: [CityLocalStreetRole]
    ) {
        var raw: [Segment] = []
        func append(_ line: [(CGFloat, CGFloat)], half: CGFloat, marking: Marking, layer: (((CGFloat, CGFloat), (CGFloat, CGFloat))) -> Layer, sidewalks: (((CGFloat, CGFloat), (CGFloat, CGFloat))) -> Bool) {
            for pair in zip(line, line.dropFirst()) where pair.0 != pair.1 {
                raw.append(Segment(
                    a: CGPoint(x: pair.0.0, y: pair.0.1), b: CGPoint(x: pair.1.0, y: pair.1.1),
                    half: half, marking: marking, layer: layer(pair), hasSidewalks: sidewalks(pair)
                ))
            }
        }
        // The countryside avenue north of the city keeps no sidewalks.
        func isCountryside(_ pair: ((CGFloat, CGFloat), (CGFloat, CGFloat))) -> Bool {
            max(pair.0.1, pair.1.1) <= 90 && max(pair.0.0, pair.1.0) <= 78
        }
        append(avenue, half: CityRoad.boulevardHalfWidth, marking: .boulevard, layer: { pair in
            Self.northRiverCrossing.contains { $0.0 == pair.0 && $0.1 == pair.1 } ? .northCrossing : .city
        }, sidewalks: { !isCountryside($0) })
        append(Self.cleanBridgeApproach, half: CityRoad.boulevardHalfWidth, marking: .boulevard,
               layer: { _ in .cleanApproach }, sidewalks: { _ in false })
        for road in arterials {
            append(road.points, half: road.halfWidth, marking: road.kind == .boulevard ? .boulevard : .street,
                   layer: { _ in .city }, sidewalks: { _ in true })
        }
        for (street, role) in zip(localStreets, localStreetRoles) where role != .ingress {
            append(street, half: role.halfWidth, marking: .street,
                   layer: { _ in role == .civic ? .civic : .city }, sidewalks: { _ in role == .block })
        }
        let segments = Self.merged(raw)

        // Every perpendicular meeting, corners and tees included.
        var intersections: [Intersection] = []
        var intersectionIndex: [Int64: Int] = [:]
        var crosswalks: [Crosswalk] = []
        var crosswalkKeys = Set<Int64>()
        let horizontals = segments.filter(\.isHorizontal)
        let verticals = segments.filter(\.isVertical)
        let epsilon: CGFloat = 1e-6
        for h in horizontals {
            for v in verticals {
                let p = CGPoint(x: v.a.x, y: h.a.y)
                guard p.x >= h.a.x - epsilon, p.x <= h.b.x + epsilon,
                      p.y >= v.a.y - epsilon, p.y <= v.b.y + epsilon else { continue }
                let key = Self.pointKey(p)
                if let existing = intersectionIndex[key] {
                    let old = intersections[existing]
                    intersections[existing] = Intersection(
                        point: p,
                        horizontalHalf: max(old.horizontalHalf, h.half),
                        verticalHalf: max(old.verticalHalf, v.half)
                    )
                } else {
                    intersectionIndex[key] = intersections.count
                    intersections.append(Intersection(point: p, horizontalHalf: h.half, verticalHalf: v.half))
                }
                guard h.layer == .city, v.layer == .city, h.hasSidewalks, v.hasSidewalks else { continue }
                let depth = Self.crosswalkDepth
                // Across the east-west road, on each arm it actually has.
                if h.half >= Self.crosswalkMinimumHalfWidth {
                    let reach = v.half + Self.crosswalkSetback
                    for side: CGFloat in [-1, 1] {
                        let cx = p.x + side * reach
                        let armEnd = side < 0 ? h.a.x : h.b.x
                        guard (armEnd - cx) * side >= depth / 2 + 0.2 else { continue }
                        let crosswalk = Crosswalk(center: CGPoint(x: cx, y: p.y), crossesHorizontal: true, roadHalf: h.half)
                        if crosswalkKeys.insert(Self.pointKey(crosswalk.center)).inserted { crosswalks.append(crosswalk) }
                    }
                }
                // Across the north-south road.
                if v.half >= Self.crosswalkMinimumHalfWidth {
                    let reach = h.half + Self.crosswalkSetback
                    for side: CGFloat in [-1, 1] {
                        let cy = p.y + side * reach
                        let armEnd = side < 0 ? v.a.y : v.b.y
                        guard (armEnd - cy) * side >= depth / 2 + 0.2 else { continue }
                        let crosswalk = Crosswalk(center: CGPoint(x: p.x, y: cy), crossesHorizontal: false, roadHalf: v.half)
                        if crosswalkKeys.insert(Self.pointKey(crosswalk.center)).inserted { crosswalks.append(crosswalk) }
                    }
                }
            }
        }
        self.segments = segments
        self.intersections = intersections
        self.crosswalks = crosswalks
    }

    private static func pointKey(_ point: CGPoint) -> Int64 {
        let qx = Int64((point.x * 100).rounded()), qy = Int64((point.y * 100).rounded())
        return qx &* 1_000_003 &+ qy
    }

    /// Collinear axis-aligned pieces of one road class fuse into a single
    /// segment, so the avenue riding a boulevard paints once and dash
    /// phases never restart mid-street.
    private static func merged(_ raw: [Segment]) -> [Segment] {
        struct Key: Hashable {
            let horizontal: Bool
            let fixed: Int64
            let half: Int64
            let marking: Marking
            let layer: Layer
            let sidewalks: Bool
        }
        var order: [Key] = []
        var groups: [Key: [(CGFloat, CGFloat)]] = [:]
        var diagonal: [Segment] = []
        for segment in raw {
            let horizontal = segment.a.y == segment.b.y
            guard horizontal || segment.a.x == segment.b.x else {
                diagonal.append(segment)
                continue
            }
            let key = Key(
                horizontal: horizontal,
                fixed: Int64(((horizontal ? segment.a.y : segment.a.x) * 1000).rounded()),
                half: Int64((segment.half * 1000).rounded()),
                marking: segment.marking,
                layer: segment.layer,
                sidewalks: segment.hasSidewalks
            )
            let lo = horizontal ? min(segment.a.x, segment.b.x) : min(segment.a.y, segment.b.y)
            let hi = horizontal ? max(segment.a.x, segment.b.x) : max(segment.a.y, segment.b.y)
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append((lo, hi))
        }
        var result: [Segment] = []
        for key in order {
            let intervals = groups[key, default: []].sorted { $0.0 < $1.0 }
            var current: (CGFloat, CGFloat)?
            func flush() {
                guard let span = current else { return }
                let fixed = CGFloat(key.fixed) / 1000
                result.append(Segment(
                    a: key.horizontal ? CGPoint(x: span.0, y: fixed) : CGPoint(x: fixed, y: span.0),
                    b: key.horizontal ? CGPoint(x: span.1, y: fixed) : CGPoint(x: fixed, y: span.1),
                    half: CGFloat(key.half) / 1000, marking: key.marking, layer: key.layer, hasSidewalks: key.sidewalks
                ))
            }
            for interval in intervals {
                if let span = current, interval.0 <= span.1 + 1e-6 {
                    current = (span.0, max(span.1, interval.1))
                } else {
                    flush()
                    current = interval
                }
            }
            flush()
        }
        return result + diagonal
    }

    // MARK: - Paint geometry

    /// How far a segment's asphalt runs past `end`: to the far curb of a
    /// crossing road, or flush at a dead end.
    func capExtension(of segment: Segment, atStart: Bool) -> CGFloat {
        let end = atStart ? segment.a : segment.b
        var reach: CGFloat = 0
        for intersection in intersections where abs(intersection.point.x - end.x) < 1e-6 && abs(intersection.point.y - end.y) < 1e-6 {
            reach = max(reach, segment.isHorizontal ? intersection.verticalHalf : intersection.horizontalHalf)
        }
        return reach
    }

    /// Intervals along a marked segment that stay paint-free: every
    /// intersection box plus the crosswalk bands beside it.
    func markingGaps(on segment: Segment) -> [ClosedRange<CGFloat>] {
        let pad = Self.crosswalkSetback + Self.crosswalkDepth / 2 + 0.3
        var gaps: [ClosedRange<CGFloat>] = []
        for intersection in intersections {
            let p = intersection.point
            if segment.isHorizontal, abs(p.y - segment.a.y) < 1e-6,
               p.x >= segment.a.x - 1e-6, p.x <= segment.b.x + 1e-6 {
                let reach = intersection.verticalHalf + pad
                gaps.append((p.x - reach)...(p.x + reach))
            } else if segment.isVertical, abs(p.x - segment.a.x) < 1e-6,
                      p.y >= segment.a.y - 1e-6, p.y <= segment.b.y + 1e-6 {
                let reach = intersection.horizontalHalf + pad
                gaps.append((p.y - reach)...(p.y + reach))
            }
        }
        return gaps
    }

    /// World quad of a segment widened by `half` on each side and extended
    /// by `startExtension`/`endExtension` along its direction.
    static func quad(_ a: CGPoint, _ b: CGPoint, half: CGFloat, startExtension: CGFloat, endExtension: CGFloat) -> [CGPoint] {
        let dx = b.x - a.x, dy = b.y - a.y
        let length = hypot(dx, dy)
        guard length > 0 else { return [] }
        let ux = dx / length, uy = dy / length
        let start = CGPoint(x: a.x - ux * startExtension, y: a.y - uy * startExtension)
        let end = CGPoint(x: b.x + ux * endExtension, y: b.y + uy * endExtension)
        let nx = -uy * half, ny = ux * half
        return [
            CGPoint(x: start.x + nx, y: start.y + ny),
            CGPoint(x: end.x + nx, y: end.y + ny),
            CGPoint(x: end.x - nx, y: end.y - ny),
            CGPoint(x: start.x - nx, y: start.y - ny),
        ]
    }
}
