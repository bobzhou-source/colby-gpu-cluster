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
}

/// What a local street is for; it sets the painted asphalt width.
enum CityLocalStreetRole: Sendable, Equatable {
    /// Street between two plot columns or rows inside a block.
    case block
    /// Civic quarter street off the works gate.
    case civic

    var halfWidth: CGFloat { self == .block ? 0.72 : 0.5 }
}

/// Shared road-network geometry: the painter, nav graph and occupancy read
/// the same merged segments, intersection boxes and crosswalks.
struct CityRoadNetwork: Sendable {
    /// Wide roads get a full 1 wu sidewalk, which runs flush to the plot
    /// edge along every boulevard and cross-street; block streets a 0.6 one.
    static func sidewalkWidth(forHalf half: CGFloat) -> CGFloat { half >= 1.5 ? CityScale.sidewalkWidth : 0.6 }
    static let curbWidth: CGFloat = 0.14
    /// Zebra depth along the crossed road, and its centre's distance past
    /// the other road's asphalt edge.
    static let crosswalkDepth: CGFloat = 0.9
    static let crosswalkSetback: CGFloat = 0.6
    /// Crosswalk landings sit mid-sidewalk, like the nav sidewalk nodes.
    static let landingOffset: CGFloat = 0.33
    /// Only roads at least this wide get zebra crossings.
    static let crosswalkMinimumHalfWidth: CGFloat = 1.5

    enum Marking: Sendable, Hashable { case boulevard, street }

    enum Layer: Sendable, Hashable, CaseIterable {
        case city
        /// Civic quarter streets; unpainted over the works chasm.
        case civic
        /// Country approach, without sidewalks.
        case country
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
        func append(_ line: [(CGFloat, CGFloat)], half: CGFloat, marking: Marking, layer: Layer, sidewalks: Bool) {
            for pair in zip(line, line.dropFirst()) where pair.0 != pair.1 {
                raw.append(Segment(
                    a: CGPoint(x: pair.0.0, y: pair.0.1), b: CGPoint(x: pair.1.0, y: pair.1.1),
                    half: half, marking: marking, layer: layer, hasSidewalks: sidewalks
                ))
            }
        }
        append(CityBridge.approach, half: CityBridge.halfWidth, marking: .boulevard, layer: .country, sidewalks: false)
        append(CityBridge.stub, half: CityBridge.halfWidth, marking: .boulevard, layer: .city, sidewalks: false)
        // South of the join the avenue rides the spine. Append only its
        // uncovered extension to the works gate (no second pavement strip).
        if let end = avenue.last, end.1 > CityBridge.join.y {
            let spineEnd = arterials.filter { $0.kind == .boulevard && $0.points.allSatisfy { $0.0 == CityBridge.centerX } }
                .flatMap(\.points).map(\.1).max() ?? CityBridge.join.y
            if end.1 > spineEnd {
                append([(CityBridge.centerX, spineEnd), end], half: CityRoad.civicSouthHalfWidth, marking: .street,
                       layer: .city, sidewalks: false)
            }
        }
        for road in arterials {
            append(road.points, half: road.halfWidth, marking: road.kind == .boulevard ? .boulevard : .street,
                   layer: .city, sidewalks: true)
        }
        for (street, role) in zip(localStreets, localStreetRoles) {
            append(street, half: role.halfWidth, marking: .street,
                   layer: role == .civic ? .civic : .city, sidewalks: role == .block)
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

    /// Paint bounds for a straight road, with square intersection caps.
    func asphaltRect(for segment: Segment) -> CGRect {
        let start = capExtension(of: segment, atStart: true)
        let end = capExtension(of: segment, atStart: false)
        if segment.isHorizontal {
            return CGRect(x: segment.a.x - start, y: segment.a.y - segment.half,
                          width: segment.b.x - segment.a.x + start + end, height: segment.half * 2)
        }
        return CGRect(x: segment.a.x - segment.half, y: segment.a.y - start,
                      width: segment.half * 2, height: segment.b.y - segment.a.y + start + end)
    }

    /// One source shortest paths to paved locations. Intersections split
    /// each road into edges, so a trip can turn onto any connected street.
    struct DrivingRoutes {
        private let segments: [Segment]
        private let vertices: [CGPoint]
        private let sections: [[Int]]
        private let distances: [CGFloat]
        private let parents: [Int?]

        init(network: CityRoadNetwork, origin: CGPoint) {
            let segments = network.segments.filter { $0.layer != .country && ($0.isHorizontal || $0.isVertical) }
            var vertices: [CGPoint] = []
            var indices: [Int64: Int] = [:]
            func vertex(_ point: CGPoint) -> Int {
                let key = CityRoadNetwork.pointKey(point)
                if let id = indices[key] { return id }
                let id = vertices.count
                indices[key] = id
                vertices.append(point)
                return id
            }
            let originID = vertex(origin)
            let junctions = network.intersections.map(\.point) + segments.flatMap { [$0.a, $0.b] } + [origin]
            let sections = segments.map { segment in
                Set(junctions.lazy.filter { Self.contains($0, in: segment) }.map(vertex)).sorted {
                    let a = vertices[$0], b = vertices[$1]
                    return segment.isHorizontal ? a.x < b.x : a.y < b.y
                }
            }
            var links = [[(Int, CGFloat)]](repeating: [], count: vertices.count)
            for line in sections {
                for (a, b) in zip(line, line.dropFirst()) {
                    let length = Self.distance(vertices[a], vertices[b])
                    links[a].append((b, length))
                    links[b].append((a, length))
                }
            }
            var distances = [CGFloat](repeating: .infinity, count: vertices.count)
            var parents = [Int?](repeating: nil, count: vertices.count)
            var visited = [Bool](repeating: false, count: vertices.count)
            distances[originID] = 0
            while let next = vertices.indices.lazy.filter({ !visited[$0] && distances[$0].isFinite })
                .min(by: { (distances[$0], $0) < (distances[$1], $1) }) {
                visited[next] = true
                for (id, length) in links[next] where distances[next] + length < distances[id] {
                    distances[id] = distances[next] + length
                    parents[id] = next
                }
            }
            self.segments = segments
            self.vertices = vertices
            self.sections = sections
            self.distances = distances
            self.parents = parents
        }

        func path(to point: CGPoint) -> [CGPoint]? {
            var best: (cost: CGFloat, id: Int)?
            for (index, segment) in segments.enumerated() where Self.contains(point, in: segment) {
                for id in sections[index] where distances[id].isFinite {
                    let cost = distances[id] + Self.distance(vertices[id], point)
                    if best == nil || cost < best!.cost { best = (cost, id) }
                }
            }
            guard let best else { return nil }
            var route = [point]
            var vertex: Int? = best.id
            while let id = vertex {
                if vertices[id] != route.last { route.append(vertices[id]) }
                vertex = parents[id]
            }
            return Array(route.reversed())
        }

        private static func contains(_ point: CGPoint, in segment: Segment) -> Bool {
            let tolerance: CGFloat = 0.000_01
            return point.x >= segment.a.x - tolerance && point.x <= segment.b.x + tolerance
                && point.y >= segment.a.y - tolerance && point.y <= segment.b.y + tolerance
        }

        private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
            abs(a.x - b.x) + abs(a.y - b.y)
        }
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
