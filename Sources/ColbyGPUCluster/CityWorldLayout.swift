import CoreGraphics
import Foundation
import SwiftUI


/// World-space support shared by placement, live wear and rendering.
struct CityWorldLayout: Sendable {
    enum Surface: Equatable, Sendable { case activeSidewalk, activePlaza, dryMeadowAboveValley }

    let valley: CGRect?
    private let slabs: [CGRect]
    private let sidewalks: [CGRect]
    private let lots: [CGRect]
    private let asphalt: [CGRect]
    private let river: CityOccupancy.Polygon

    init(plots: [CityPlot], network: CityRoadNetwork, lots: [CityParkingLot],
         river: [(CGFloat, CGFloat)], valley: CGRect?) {
        self.valley = valley
        self.lots = lots.map(\.rect)
        slabs = plots.filter { !$0.isCivic }.map(\.footprint)
        self.river = .init(points: river.map { CGPoint(x: $0.0, y: $0.1) }, tag: .river)
        let roads = network.segments.filter { ($0.isHorizontal || $0.isVertical) && ($0.layer != .civic || valley == nil) }
        asphalt = roads.map { network.asphaltRect(for: $0) }
        sidewalks = zip(roads, asphalt).compactMap { road, rect in
            guard road.hasSidewalks else { return nil }
            let width = CityRoadNetwork.sidewalkWidth(forHalf: road.half)
            return rect.insetBy(dx: -width, dy: -width)
        }
    }

    func surface(for rect: CGRect, condition: CityRoadCondition? = nil) -> Surface? {
        guard valley?.intersects(rect) != true, condition?.permitsProp(rect) != false else { return nil }
        if let slab = slabs.first(where: { $0.intersects(rect) }) { return slab.contains(rect) ? .activePlaza : nil }
        if let lot = lots.first(where: { $0.intersects(rect) }) { return lot.contains(rect) ? .activePlaza : nil }
        guard !CityBridge.gradeBounds.intersects(rect), !river.intersects(rect: rect),
              !asphalt.contains(where: { $0.intersects(rect) }) else { return nil }
        return sidewalks.contains(where: { $0.contains(rect) }) ? .activeSidewalk : .dryMeadowAboveValley
    }

    func podiumContains(_ point: CGPoint) -> Bool { slabs.contains { $0.contains(point) } }
    func podiumContains(_ rect: CGRect) -> Bool { slabs.contains { $0.contains(rect) } }

    static func valleyBounds(plots civic: [CityPlot], ground: CGRect, gate: CGPoint?) -> CGRect? {
        guard !civic.isEmpty else { return nil }
        let sites = civic.reduce(CGRect.null) { $0.union($1.footprint) }
        let safe = ground.insetBy(dx: 3.5, dy: 3.5)
        let x = max(safe.minX, max(gate.map { $0.x + 2.8 } ?? sites.minX - 4, sites.minX - 4.5))
        let y = max(safe.minY, sites.minY - 2.6)
        let right = min(safe.maxX, sites.maxX + 6), bottom = min(safe.maxY, sites.maxY + 5.5)
        guard right > x, bottom > y else { return nil }
        return CGRect(x: x, y: y, width: right - x, height: bottom - y)
    }

    private static let lampHalf = CityVoxelProps.lantern(emission: 0).groundFootHalfExtent

    static func lampFootprint(_ point: CGPoint) -> CGRect {
        let h = lampHalf
        return CGRect(x: point.x - h, y: point.y - h, width: 2 * h, height: 2 * h)
    }
}

/// Closed pavement and walkways share the identical footprint; mouths at
/// live arterials are outside it, leaving the through street and its verge open.
struct CityRoadClosures: Sendable {
    let id = UUID()
    let footprints: [CGRect]

    static let empty = CityRoadClosures(footprints: [])
    var isEmpty: Bool { footprints.isEmpty }

    func blocks(_ a: CGPoint, _ b: CGPoint) -> Bool {
        footprints.contains { citySegmentIntersects(a, b, $0) }
    }

    func permits(_ route: CityWorldDirector.RouteMetrics) -> Bool {
        isEmpty || !route.segments.contains { leg in
            blocks(CGPoint(x: leg.startX, y: leg.startY), CGPoint(x: leg.endX, y: leg.endY))
        }
    }
}

struct CityRoadLampKey: Hashable, Sendable {
    let x: CGFloat
    let y: CGFloat

    init(_ point: CGPoint) { x = point.x; y = point.y }
}

/// Geometry-only index. A boulevard can pass several independent lifecycle
/// states: each span sees only the sites fronting that part of the street.
struct CityRoadFrontages: Sendable {
    private struct Frontage {
        let start: CGFloat
        let end: CGFloat
        let plotID: String
    }

    struct Span: Sendable {
        let road: Int
        let segment: CityRoadNetwork.Segment
        let plots: [String]
        let protected: Bool
    }

    private struct LampFrontage: Sendable {
        let span: Int
        let site: String?
    }

    let spans: [Span]
    private let lampFrontages: [CityRoadLampKey: LampFrontage]
    private let podiums: [String: CGRect]

    init(scape: CityScape) {
        let roads = scape.roadNetwork.segments
        var spans: [Span] = []
        var alongRoad = [[Int]](repeating: [], count: roads.count)
        for (index, road) in roads.enumerated() where road.layer != .country && (road.isHorizontal || road.isVertical) {
            let horizontal = road.isHorizontal
            let fixed = road.cross(road.a), start = road.range.lowerBound, end = road.range.upperBound

            var frontages: [Frontage] = []
            var boundaries = [start, end]
            for plot in scape.plots where plot.isCivic == (road.layer == .civic) {
                let near = horizontal ? plot.y : plot.x
                let far = near + (horizontal ? plot.d : plot.w)
                let gap = max(near - fixed, fixed - far)
                guard gap >= road.half - 0.01, gap <= (plot.isCivic ? 6.05 : 4.05) else { continue }
                let edge = horizontal ? plot.x : plot.y
                // Follow the frontage across a small gap between lots, but
                // do not import a different block across an open junction.
                let lo = max(start, edge - 1.25)
                let hi = min(end, edge + (horizontal ? plot.w : plot.d) + 1.25)
                guard hi - lo > 0.001 else { continue }
                frontages.append(Frontage(start: lo, end: hi, plotID: plot.id))
                boundaries.append(contentsOf: [lo, hi])
            }

            var junctionMouths: [ClosedRange<CGFloat>] = []
            if !road.isArterial {
                for arterial in roads where arterial.isArterial
                    && (horizontal ? arterial.isVertical : arterial.isHorizontal) {
                    let station = arterial.cross(arterial.a)
                    guard arterial.range.contains(fixed) else { continue }
                    let clearance = arterial.half + CityRoadNetwork.sidewalkWidth(forHalf: arterial.half) + 0.28
                    let lo = max(start, station - clearance), hi = min(end, station + clearance)
                    guard hi > lo else { continue }
                    junctionMouths.append(lo...hi)
                    boundaries.append(contentsOf: [lo, hi])
                }
            }

            let cuts = Set(boundaries).sorted()
            for (lo, hi) in zip(cuts, cuts.dropFirst()) where hi - lo > 0.001 {
                let mid = (lo + hi) / 2
                let plots = frontages.filter { $0.start < mid && mid < $0.end }.map(\.plotID)
                let protected = road.isArterial || junctionMouths.contains { $0.contains(mid) }
                alongRoad[index].append(spans.count)
                spans.append(Span(road: index,
                                  segment: .init(a: road.point(along: lo), b: road.point(along: hi), half: road.half, marking: road.marking,
                                                 layer: road.layer, hasSidewalks: road.hasSidewalks),
                                  plots: plots, protected: protected))
            }
        }
        self.spans = spans

        let lotRects = Dictionary(uniqueKeysWithValues: scape.plots.map { ($0.id, $0.footprint) })
        podiums = lotRects
        var lampFrontages: [CityRoadLampKey: LampFrontage] = [:]
        for (x, y) in scape.lamps {
            let point = CGPoint(x: x, y: y)
            var nearest: (distance: CGFloat, index: Int)?
            for (r, road) in roads.enumerated() where !alongRoad[r].isEmpty {
                let distance = cityPointSegmentDistance(point, road.a, road.b)
                let shoulder = road.half + CityRoadNetwork.sidewalkWidth(forHalf: road.half)
                guard distance <= shoulder + 0.03, distance >= road.half - 0.03,
                      distance < (nearest?.distance ?? .infinity) else { continue }
                let along = road.station(point)
                guard let index = alongRoad[r].first(where: { spans[$0].segment.range.contains(along) }) else { continue }
                nearest = (distance, index)
            }
            if let nearest {
                func distance(to id: String) -> CGFloat {
                    let lot = lotRects[id]!
                    return hypot(max(0, lot.minX - x, x - lot.maxX), max(0, lot.minY - y, y - lot.maxY))
                }
                let site = spans[nearest.index].plots.min { (distance(to: $0), $0) < (distance(to: $1), $1) }
                lampFrontages[CityRoadLampKey(point)] = LampFrontage(span: nearest.index, site: site)
            }
        }
        self.lampFrontages = lampFrontages
    }

    static func stage(_ site: SiteLifecycle) -> AbandonmentStage {
        let health: AbandonmentStage = switch site.health {
        case nil: .maintained
        case .quarantined: .weathered
        case .abandoned: .overgrown
        case .collapsed: .derelict
        }
        return max(health, site.abandonment)
    }

    func stages(_ sites: [String: AbandonmentStage]) -> [AbandonmentStage] {
        spans.map { span in
            guard !span.plots.isEmpty else { return .maintained }
            var best: AbandonmentStage = .reclaimed, worst: AbandonmentStage = .maintained
            for id in span.plots {
                let stage = sites[id] ?? .maintained
                best = min(best, stage)
                worst = max(worst, stage)
            }
            if span.protected || best == .maintained { return min(.overgrown, worst) }
            if best == .reclaimed { return .reclaimed }
            return min(.derelict, worst)
        }
    }

    func lampStages(_ sites: [String: AbandonmentStage], roads: [AbandonmentStage]) -> [CityRoadLampKey: AbandonmentStage] {
        lampFrontages.compactMapValues { lamp in
            let road = roads[lamp.span]
            if road == .reclaimed { return .reclaimed }
            // A through road may stay paved while the utility supply to a
            // nearby post fails. Keep the dead street furniture visible
            // rather than putting lamps inside the narrow GPU plot gaps.
            let frontage = min(.derelict, lamp.site.flatMap { sites[$0] } ?? .maintained)
            let condition = max(road, frontage)
            return condition == .maintained ? nil : condition
        }
    }

    func closures(stages: [AbandonmentStage]) -> CityRoadClosures {
        CityRoadClosures(footprints: wornWalks(stages, from: .reclaimed))
    }

    func inactivePropSurfaces(stages: [AbandonmentStage], reclaimedPlots: Set<String>) -> [CGRect] {
        wornWalks(stages, from: .overgrown) + reclaimedPlots.sorted().compactMap { podiums[$0] }
    }

    private func wornWalks(_ stages: [AbandonmentStage], from threshold: AbandonmentStage) -> [CGRect] {
        zip(spans, stages).compactMap { span, stage in
            guard stage >= threshold else { return nil }
            let s = span.segment, w = s.half + CityRoadNetwork.sidewalkWidth(forHalf: s.half)
            return s.strip(half: w)
        }
    }
}

/// Immutable, revision-keyed rendering payload. Neither the Canvas nor the
/// plate's raster bands need to resolve lifecycle frontages themselves.
struct CityRoadCondition: @unchecked Sendable {
    let id = UUID()
    let paint: [CitySceneStaticPaths.RoadPaintBatch]
    let lamps: [CityRoadLampKey: AbandonmentStage]
    let asphalt: Path
    let puddles: [CityRoadNetwork.Puddle]
    let puddleInk: [CityWeatherFX.PuddleInk]
    let puddleIndex: CitySceneStaticPaths.ProjectedCullIndex
    let closures: CityRoadClosures
    var inactivePropSurfaces: [CGRect] = []

    func permitsProp(_ rect: CGRect, attachedTo road: CGPoint? = nil) -> Bool {
        !inactivePropSurfaces.contains { patch in
            patch.intersects(rect) || road.map { patch.contains($0) } == true
        }
    }
    func lampStage(at point: CGPoint) -> AbandonmentStage? { lamps[CityRoadLampKey(point)] }
    func permitsLamp(at point: CGPoint) -> Bool {
        lampStage(at: point) != .reclaimed && permitsProp(CityWorldLayout.lampFootprint(point))
    }
}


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

    // Both fit inside the existing two-unit block gap and let two of the
    // largest vehicles pass slowly without touching the curb or each other.
    var halfWidth: CGFloat { 0.99 }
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
        func station(_ p: CGPoint) -> CGFloat { isHorizontal ? p.x : p.y }
        func cross(_ p: CGPoint) -> CGFloat { isHorizontal ? p.y : p.x }
        var range: ClosedRange<CGFloat> { station(a)...station(b) }

        func point(along: CGFloat, offset: CGFloat = 0) -> CGPoint {
            isHorizontal ? CGPoint(x: along, y: a.y + offset) : CGPoint(x: a.x + offset, y: along)
        }

        func strip(half width: CGFloat, start: CGFloat = 0, end: CGFloat = 0) -> CGRect {
            let length = range.upperBound - range.lowerBound + start + end
            return isHorizontal
                ? CGRect(x: a.x - start, y: a.y - width, width: length, height: 2 * width)
                : CGRect(x: a.x - width, y: a.y - start, width: 2 * width, height: length)
        }
        /// The city grid's wide cross streets, boulevards and station approach
        /// are through routes. Narrow block connectors are local access.
        var isArterial: Bool { layer == .city && half >= CityRoadNetwork.crosswalkMinimumHalfWidth }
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
        segment.strip(half: segment.half, start: capExtension(of: segment, atStart: true),
                      end: capExtension(of: segment, atStart: false))
    }

    /// Inset the anchor by its largest visible ring, so even a late flash
    /// cannot splash beyond the painted asphalt onto the verge.
    struct Puddle: Equatable, Sendable {
        let center: CGPoint
        let radius: CGFloat
        let z: CGFloat

        var projected: CGPoint { IsoProjection.project(center.x, center.y, z) }

        var projectedBounds: CGRect {
            let p = projected
            let x = radius * IsoProjection.s * sqrt(2) + 1
            let y = radius * IsoProjection.fy * sqrt(2) + 1
            return CGRect(x: p.x - x, y: p.y - y, width: 2 * x, height: 2 * y)
        }
    }

    func puddles(avoiding chasm: CGRect?) -> [Puddle] {
        var puddles: [Puddle] = []
        for (index, road) in segments.enumerated() where road.layer == .city && road.half >= 0.7 {
            let rect = asphaltRect(for: road)
            let horizontal = road.isHorizontal
            let lo = horizontal ? rect.minX : rect.minY
            let hi = horizontal ? rect.maxX : rect.maxY
            let radius = min(0.94, road.half * 0.68)
            let lateral = (road.half - radius) * 0.68
            let start = lo + 1.2 + CGFloat((index * 13) % 17) * 0.31
            for (step, along) in stride(from: start, through: hi - radius - 0.15, by: 6.4).enumerated() {
                let side: CGFloat = (index + step).isMultiple(of: 2) ? 1 : -1
                let center = horizontal ? CGPoint(x: along, y: road.a.y + side * lateral)
                    : CGPoint(x: road.a.x + side * lateral, y: along)
                let bounds = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                guard rect.contains(bounds.insetBy(dx: -0.08, dy: -0.08)),
                      chasm?.intersects(bounds) != true else { continue }
                puddles.append(Puddle(center: center, radius: radius, z: 0))
            }
        }
        return puddles
    }

    /// Outer edge of the center paint on a boulevard or a marked street.
    static let boulevardPaintHalfWidth: CGFloat = 0.22
    private static let streetPaintHalfWidth: CGFloat = 0.05
    /// Main travel strip, excluding the center paint and the curb shoulder.
    static let travelLaneWidth: CGFloat = 1.53
    static let countryTurnaround: CGFloat = 2.0
    /// On the bridge approach the outer inbound track is a waiting queue.
    /// Keep the largest body clear of the yellow paint, its neighbor and the walk.
    static let bridgeThroughOffset = boulevardPaintHalfWidth + CityScale.Vehicle.serviceTruck.width / 2 + 0.05
    static let bridgeQueueOffset = bridgeThroughOffset + CityScale.Vehicle.serviceTruck.width + 0.04
    static let commuteEntry = CGPoint(x: CityBridge.centerX, y: CityBridge.join.y - 8)

    static var commuteLaneEntry: CGPoint {
        CGPoint(x: commuteEntry.x - bridgeThroughOffset, y: commuteEntry.y)
    }

    /// Usable lateral limits of the right-side strip, measured from the road axis.
    static func rightLaneBounds(half: CGFloat, marking: Marking) -> ClosedRange<CGFloat> {
        let paint = marking == .boulevard ? boulevardPaintHalfWidth : streetPaintHalfWidth
        let available = max(0, half - 0.02)
        let inner = min(available, half < crosswalkMinimumHalfWidth ? 0.02 : paint)
        return inner...min(available, inner + travelLaneWidth)
    }

    static func rightLaneOffset(half: CGFloat, marking: Marking) -> CGFloat {
        let lane = rightLaneBounds(half: half, marking: marking)
        return (lane.lowerBound + lane.upperBound) / 2
    }

    struct DrivingPath: Equatable, Sendable {
        let inbound: CityWorldDirector.RouteMetrics
        let outbound: CityWorldDirector.RouteMetrics

        var length: CGFloat { inbound.length }
    }

    /// A route's two physical lanes, prepared once. Offset each road leg
    /// independently, then join its lane axes at the intersection; this
    /// preserves clearance through collinear graph splits and curved
    /// country roads instead of fading back onto the centerline at vertices.
    func drivingPath(
        _ centerline: [CGPoint],
        parkingApproach: [CGPoint] = [],
        outboundCenterline: [CGPoint]? = nil,
        outboundApproach: [CGPoint]? = nil
    ) -> DrivingPath {
        let inbound = offsetRoad(centerline) + parkingApproach
        let outbound = Array((outboundApproach ?? parkingApproach).reversed())
            + offsetRoad(Array((outboundCenterline ?? centerline).reversed()))
        return DrivingPath(
            inbound: CityWorldDirector.RouteMetrics(inbound.map { ($0.x, $0.y) }),
            outbound: CityWorldDirector.RouteMetrics(outbound.map { ($0.x, $0.y) })
        )
    }

    private func offsetRoad(_ points: [CGPoint]) -> [CGPoint] {
        struct Leg {
            let a: CGPoint
            let b: CGPoint
            let direction: CGVector
            let offset: CGFloat

            func shifted(_ point: CGPoint) -> CGPoint {
                CGPoint(x: point.x - direction.dy * offset, y: point.y + direction.dx * offset)
            }
        }

        let legs: [Leg] = zip(points, points.dropFirst()).compactMap { a, b in
            let dx = b.x - a.x, dy = b.y - a.y
            let length = hypot(dx, dy)
            guard length > 0 else { return nil }
            let direction = CGVector(dx: dx / length, dy: dy / length)
            let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            let road = segments.lazy.filter { road in
                let rx = road.b.x - road.a.x, ry = road.b.y - road.a.y
                return abs(rx * direction.dy - ry * direction.dx) < 0.0001
                    && cityPointSegmentDistance(mid, road.a, road.b) < 0.0001
            }.max { $0.half < $1.half }
            if a.x == CityBridge.centerX, b.x == a.x, direction.dy > 0, a.y < CityBridge.join.y {
                return Leg(a: a, b: b, direction: direction, offset: Self.bridgeThroughOffset)
            }
            let bridge = CityBridge.deck.contains(mid)
            let half = road?.half ?? (bridge ? CityBridge.halfWidth : CityLocalStreetRole.block.halfWidth)
            let marking = road?.marking ?? (bridge ? .boulevard : .street)
            return Leg(a: a, b: b, direction: direction, offset: Self.rightLaneOffset(half: half, marking: marking))
        }
        guard let first = legs.first, let last = legs.last else { return points }
        let closed = first.a == last.b
        var result: [CGPoint] = []
        result.reserveCapacity(legs.count + 1)

        func join(_ left: Leg, _ right: Leg) {
            let a = left.shifted(left.b), b = right.shifted(right.a)
            let u = left.direction, v = right.direction
            let cross = u.dx * v.dy - u.dy * v.dx
            if abs(cross) < 0.0001 {
                // Same lane through a straight seam; a hairpin uses the
                // short turning apron across the end of the two lanes.
                if u.dx * v.dx + u.dy * v.dy > 0 {
                    result.append(CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2))
                } else {
                    let trim = CityScale.Vehicle.serviceTruck.length / 2 + 0.08
                    result.append(CGPoint(x: a.x - u.dx * trim, y: a.y - u.dy * trim))
                    result.append(CGPoint(x: b.x + v.dx * trim, y: b.y + v.dy * trim))
                }
            } else {
                let t = ((b.x - a.x) * v.dy - (b.y - a.y) * v.dx) / cross
                result.append(CGPoint(x: a.x + u.dx * t, y: a.y + u.dy * t))
            }
        }

        if !closed { result.append(first.shifted(first.a)) }
        for (left, right) in zip(legs, legs.dropFirst()) { join(left, right) }
        if closed {
            join(last, first)
            if let start = result.first { result.append(start) }
        } else {
            result.append(last.shifted(last.b))
        }
        return result
    }

    /// One source shortest paths to paved locations. Intersections split
    /// each road into edges, so a trip can turn onto any connected street.
    struct DrivingRoutes {
        let network: CityRoadNetwork
        private let segments: [Segment]
        private let vertices: [CGPoint]
        private let sections: [[Int]]
        private struct Edge: Hashable {
            let low: Int
            let high: Int

            init(_ a: Int, _ b: Int) {
                low = min(a, b)
                high = max(a, b)
            }
        }

        private struct Tree {
            var distances: [CGFloat]
            var parents: [Int?]
        }

        private let originID: Int
        private let closures: CityRoadClosures
        private let links: [[(Int, CGFloat)]]
        private let shortest: Tree
        private var aroundEdge: [Edge: Tree] = [:]

        init(network: CityRoadNetwork, origin: CGPoint, closures: CityRoadClosures = .empty) {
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
                for (a, b) in zip(line, line.dropFirst()) where !closures.blocks(vertices[a], vertices[b]) {
                    let length = Self.distance(vertices[a], vertices[b])
                    links[a].append((b, length))
                    links[b].append((a, length))
                }
            }
            self.network = network
            self.segments = segments
            self.vertices = vertices
            self.sections = sections
            self.originID = originID
            self.closures = closures
            self.links = links
            self.shortest = Self.tree(links: links, originID: originID, avoiding: nil)
        }

        private static func tree(links: [[(Int, CGFloat)]], originID: Int, avoiding: Edge?) -> Tree {
            let tree = CityMobilityGraph.search(
                count: links.count, from: originID, neighbors: { links[$0] },
                cost: { source, link in avoiding == Edge(source, link.0) ? nil : link }
            )
            return Tree(distances: tree.distances, parents: tree.parents)
        }

        func path(to point: CGPoint) -> [CGPoint]? {
            var best: (cost: CGFloat, id: Int)?
            for (index, segment) in segments.enumerated() where Self.contains(point, in: segment) {
                for id in sections[index] where shortest.distances[id].isFinite && !closures.blocks(vertices[id], point) {
                    let cost = shortest.distances[id] + Self.distance(vertices[id], point)
                    if best == nil || cost < best!.cost { best = (cost, id) }
                }
            }
            return best.map { buildPath(to: point, via: $0.id, parents: shortest.parents) }
        }

        /// To enter/exit a curb berth facing with traffic, reach the correct
        /// end of its road edge without driving past the berth and doubling
        /// back. Share the detour tree between all berths on that edge.
        mutating func path(to point: CGPoint, approachedAlong heading: CGVector) -> [CGPoint]? {
            for (index, segment) in segments.enumerated() where Self.contains(point, in: segment) {
                guard segment.isHorizontal ? heading.dx != 0 : heading.dy != 0 else { continue }
                let target = segment.station(point), line = sections[index]
                for (a, b) in zip(line, line.dropFirst()) where segment.station(vertices[a]) < target && target < segment.station(vertices[b]) {
                    let increasing = heading.dx + heading.dy > 0
                    let (near, far) = increasing ? (a, b) : (b, a)
                    guard shortest.distances[near].isFinite, !closures.blocks(vertices[near], point) else { return nil }
                    if shortest.parents[near] != far {
                        return buildPath(to: point, via: near, parents: shortest.parents)
                    }
                    let edge = Edge(a, b)
                    let alternate = aroundEdge[edge] ?? Self.tree(links: links, originID: originID, avoiding: edge)
                    aroundEdge[edge] = alternate
                    guard alternate.distances[near].isFinite else { return nil }
                    return buildPath(to: point, via: near, parents: alternate.parents)
                }
            }
            return nil
        }

        private func buildPath(to point: CGPoint, via id: Int, parents: [Int?]) -> [CGPoint] {
            var route = [point]
            var vertex: Int? = id
            while let node = vertex {
                if vertices[node] != route.last { route.append(vertices[node]) }
                vertex = parents[node]
            }
            return Array(route.reversed())
        }

        func withBridgeApproach(_ path: [CGPoint]) -> [CGPoint] {
            path.first == CityBridge.join ? [CityRoadNetwork.commuteEntry] + path : path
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
        guard segment.isHorizontal || segment.isVertical else { return [] }
        for intersection in intersections {
            let p = intersection.point, along = segment.station(p), range = segment.range
            guard abs(segment.cross(p) - segment.cross(segment.a)) < 1e-6,
                  along >= range.lowerBound - 1e-6, along <= range.upperBound + 1e-6 else { continue }
            let reach = (segment.isHorizontal ? intersection.verticalHalf : intersection.horizontalHalf) + pad
            gaps.append((along - reach)...(along + reach))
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


/// FNV-1a over UTF-8 bytes — identical recipe to the renderer's
/// `stableByteHash` (kept file-private there), so placement seeds match the
/// hashes the draw code derives for the same features.
func cityStableByteHash(_ value: String) -> Int {
    value.utf8.reduce(2_166_136_261) { ($0 ^ Int($1)) &* 16_777_619 }
}

/// Shortest distance from a world point to a polyline.
func cityPolylineDistance(_ point: (CGFloat, CGFloat), _ polyline: [(CGFloat, CGFloat)]) -> CGFloat {
    var best = CGFloat.greatestFiniteMagnitude
    for (start, end) in zip(polyline, polyline.dropFirst()) {
        best = min(best, cityPointSegmentDistance(CGPoint(x: point.0, y: point.1),
                                                  CGPoint(x: start.0, y: start.1), CGPoint(x: end.0, y: end.1)))
    }
    return best
}

/// Sample at fixed arc-length intervals without restarting at polyline vertices.
func cityRoadStations(_ line: [(CGFloat, CGFloat)], spacing: CGFloat, first: CGFloat? = nil,
                      endClearance: CGFloat = 0,
                      visit: (CGPoint, CGVector) -> Void) {
    var next = first ?? spacing
    for (a, b) in zip(line, line.dropFirst()) {
        let dx = b.0 - a.0, dy = b.1 - a.1, length = hypot(dx, dy)
        guard length > 0 else { continue }
        let normal = CGVector(dx: -dy / length, dy: dx / length)
        var travelled: CGFloat = 0
        while travelled + next <= length {
            travelled += next
            next = spacing
            if travelled >= endClearance, length - travelled >= endClearance {
                let t = travelled / length
                visit(CGPoint(x: a.0 + dx * t, y: a.1 + dy * t), normal)
            }
        }
        next -= length - travelled
    }
}

/// Exact segment-vs-rect overlap (touching counts).
func citySegmentIntersects(_ a: CGPoint, _ b: CGPoint, _ rect: CGRect) -> Bool {
    var low: CGFloat = 0, high: CGFloat = 1
    func clip(_ start: CGFloat, _ end: CGFloat, _ near: CGFloat, _ far: CGFloat) -> Bool {
        if start == end { return start >= near && start <= far }
        let t0 = (near - start) / (end - start), t1 = (far - start) / (end - start)
        low = max(low, min(t0, t1))
        high = min(high, max(t0, t1))
        return low <= high
    }
    return clip(a.x, b.x, rect.minX, rect.maxX) && clip(a.y, b.y, rect.minY, rect.maxY)
}

/// Crossing point of segments ab and cd, nil when they miss or run parallel.
func citySegmentCrossing(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> CGPoint? {
    let rx = b.x - a.x
    let ry = b.y - a.y
    let sx = d.x - c.x
    let sy = d.y - c.y
    let denominator = rx * sy - ry * sx
    if abs(denominator) < 0.000_000_1 { return nil }
    let qx = c.x - a.x
    let qy = c.y - a.y
    let t = (qx * sy - qy * sx) / denominator
    let u = (qx * ry - qy * rx) / denominator
    guard t >= 0, t <= 1, u >= 0, u <= 1 else { return nil }
    return CGPoint(x: a.x + t * rx, y: a.y + t * ry)
}

/// Shortest distance from `point` to segment ab.
func cityPointSegmentDistance(_ point: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
    let dx = b.x - a.x, dy = b.y - a.y
    let lengthSquared = dx * dx + dy * dy
    let t = lengthSquared > 0 ? max(0, min(1, ((point.x - a.x) * dx + (point.y - a.y) * dy) / lengthSquared)) : 0
    return hypot(a.x + dx * t - point.x, a.y + dy * t - point.y)
}

/// Street endpoints, corners, and axis crossings — the spots curb parking
/// and sidewalk props must yield to.
func cityStreetIntersectionPoints(scape: CityScape) -> [(CGFloat, CGFloat)] {
    (scape.localStreets + scape.arterials.map(\.points)).flatMap { $0 }
        + scape.roadNetwork.intersections.map { ($0.point.x, $0.point.y) }
}

/// Deterministic world-space placement registry: every static feature
/// (roads, buildings, trees, lamps, campgrounds, props, parked cars)
/// registers a footprint, and every placement query asks before committing.
/// Built once per scape next to `CitySceneStaticPaths`; placement order is
/// fixed (infrastructure → nature → props → vehicles) so results
/// never depend on frame timing or job data. Future systems register their
/// own tag and query against everything already here.
struct CityOccupancy: Sendable, Equatable {
    enum Tag: String, Sendable, Hashable, CaseIterable {
        case road, avenue, river, bridge
        case parkingLot, parkingDriveway, parkingStall
        case plot, plotCore, building, shop, tree
        /// Street poles: lamps, traffic-signal masts and STOP posts.
        case lamp
        case intersection, lotCorner
        /// Physical camp equipment (hearth, padded tents, benches, thermos,
        /// bedroll): what feet must walk around.
        case campground
        /// The whole clearing reserved for a camp; placement stays off it,
        /// walkers may cross it.
        case campClearing
        /// Forest canopy reservation; `.tree` carries the trunk feet avoid.
        case woodland
        case terrain, prop, parkedCar, activity
        /// Small fixed furniture that is not a resolved prop: café tables
        /// and seated patrons, festival pole bases, works-gate piers.
        case fixture

        /// Dense index for per-query tag tables. Queries scan every
        /// footprint, and hashing the String raw value once per footprint
        /// dominated scene placement.
        var ordinal: Int {
            switch self {
            case .road: 0
            case .avenue: 1
            case .river: 2
            case .bridge: 3
            case .parkingLot: 4
            case .parkingDriveway: 5
            case .parkingStall: 6
            case .plot: 7
            case .plotCore: 8
            case .building: 9
            case .shop: 10
            case .tree: 11
            case .lamp: 12
            case .intersection: 13
            case .lotCorner: 14
            case .campground: 15
            case .campClearing: 16
            case .woodland: 17
            case .terrain: 18
            case .prop: 19
            case .parkedCar: 20
            case .activity: 21
            case .fixture: 22
            }
        }

        // Tag-keyed tables are probed per footprint in placement and
        // nav-graph queries; hash the ordinal, not the String raw value.
        static func == (lhs: Tag, rhs: Tag) -> Bool { lhs.ordinal == rhs.ordinal }
        func hash(into hasher: inout Hasher) { hasher.combine(ordinal) }
    }

    /// A clearance per tag, read by ordinal; nil marks a tag the query ignores.
    private struct TagTable {
        private static let tagCount = Tag.allCases.count
        private var clearance = [CGFloat?](repeating: nil, count: tagCount)

        init(_ clearances: [Tag: CGFloat]) {
            for (tag, value) in clearances { clearance[tag.ordinal] = value }
        }

        init(_ tags: Set<Tag>) {
            for tag in tags { clearance[tag.ordinal] = 0 }
        }

        subscript(tag: Tag) -> CGFloat? { clearance[tag.ordinal] }
    }

    struct Footprint: Sendable, Equatable {
        let rect: CGRect
        let tag: Tag
    }

    /// Closed polygon obstacle (the river banks). Edges are bucketed by
    /// horizontal bands so point, rect and segment queries only touch the
    /// few edges near the query instead of every bank vertex.
    struct Polygon: Sendable, Equatable {
        let points: [CGPoint]
        let tag: Tag
        let bounds: CGRect
        private let bandHeight: CGFloat
        /// Edge `i` runs points[i] -> points[(i + 1) % count].
        private let bands: [[Int]]

        init(points: [CGPoint], tag: Tag) {
            self.points = points
            self.tag = tag
            let xs = points.map(\.x), ys = points.map(\.y)
            let minX = xs.min() ?? 0, minY = ys.min() ?? 0
            bounds = CGRect(x: minX, y: minY, width: (xs.max() ?? 0) - minX, height: (ys.max() ?? 0) - minY)
            bandHeight = 2
            var bands = Array(repeating: [Int](), count: max(1, Int(ceil(bounds.height / bandHeight)) + 1))
            for index in points.indices {
                let a = points[index], b = points[(index + 1) % points.count]
                let low = Self.band(min(a.y, b.y), minY: minY, height: bandHeight, count: bands.count)
                let high = Self.band(max(a.y, b.y), minY: minY, height: bandHeight, count: bands.count)
                for band in low...high { bands[band].append(index) }
            }
            self.bands = bands
        }

        static func == (lhs: Polygon, rhs: Polygon) -> Bool {
            lhs.tag == rhs.tag && lhs.points == rhs.points
        }

        private static func band(_ y: CGFloat, minY: CGFloat, height: CGFloat, count: Int) -> Int {
            min(count - 1, max(0, Int(floor((y - minY) / height))))
        }

        /// Edges whose band overlaps minY...maxY (an edge spanning several
        /// bands may repeat; every test below is idempotent).
        private func edges(minY: CGFloat, maxY: CGFloat, _ body: (CGPoint, CGPoint) -> Bool) -> Bool {
            guard maxY >= bounds.minY, minY <= bounds.maxY else { return false }
            let low = Self.band(minY, minY: bounds.minY, height: bandHeight, count: bands.count)
            let high = Self.band(maxY, minY: bounds.minY, height: bandHeight, count: bands.count)
            for band in low...high {
                for index in bands[band] where body(points[index], points[(index + 1) % points.count]) {
                    return true
                }
            }
            return false
        }

        /// Even-odd point-in-polygon test.
        func contains(_ point: CGPoint) -> Bool {
            guard bounds.contains(point) else { return false }
            var inside = false
            let band = Self.band(point.y, minY: bounds.minY, height: bandHeight, count: bands.count)
            for index in bands[band] {
                let a = points[index], b = points[(index + 1) % points.count]
                guard (a.y > point.y) != (b.y > point.y) else { continue }
                let x = a.x + (point.y - a.y) / (b.y - a.y) * (b.x - a.x)
                if point.x < x { inside.toggle() }
            }
            return inside
        }

        /// Inside the polygon or within `distance` of its boundary.
        func isWithin(_ distance: CGFloat, of point: CGPoint) -> Bool {
            if contains(point) { return true }
            guard distance > 0, bounds.insetBy(dx: -distance, dy: -distance).contains(point) else { return false }
            return edges(minY: point.y - distance, maxY: point.y + distance) { a, b in
                cityPointSegmentDistance(point, a, b) <= distance
            }
        }

        /// True when the rect and the polygon share any area or boundary.
        func intersects(rect: CGRect) -> Bool {
            guard bounds.intersects(rect) else { return false }
            let corners = [
                CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY),
            ]
            if corners.contains(where: contains) { return true }
            if let first = points.first, rect.contains(first) { return true }
            return edges(minY: rect.minY, maxY: rect.maxY) { a, b in citySegmentIntersects(a, b, rect) }
        }

        /// Exact segment test: true when segment ab enters the polygon or
        /// passes within `clearance` of its boundary.
        func intersects(segmentFrom a: CGPoint, to b: CGPoint, clearance: CGFloat = 0) -> Bool {
            let box = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
            guard bounds.insetBy(dx: -clearance, dy: -clearance).intersects(box) else { return false }
            if contains(a) || contains(b) { return true }
            return edges(minY: box.minY - clearance, maxY: box.maxY + clearance) { c, d in
                if citySegmentCrossing(a, b, c, d) != nil { return true }
                guard clearance > 0 else { return false }
                return cityPointSegmentDistance(c, a, b) <= clearance || cityPointSegmentDistance(d, a, b) <= clearance
                    || cityPointSegmentDistance(a, c, d) <= clearance || cityPointSegmentDistance(b, c, d) <= clearance
            }
        }
    }

    private(set) var footprints: [Footprint] = []
    private(set) var polygons: [Polygon] = []

    mutating func register(polygon: [(CGFloat, CGFloat)], tag: Tag) {
        guard polygon.count >= 3 else { return }
        polygons.append(Polygon(points: polygon.map { CGPoint(x: $0.0, y: $0.1) }, tag: tag))
    }

    mutating func register(rect: CGRect, tag: Tag) {
        guard rect.width > 0, rect.height > 0 else { return }
        footprints.append(Footprint(rect: rect, tag: tag))
    }

    mutating func register(center: (CGFloat, CGFloat), half: CGFloat, tag: Tag) {
        register(
            rect: CGRect(x: center.0 - half, y: center.1 - half, width: half * 2, height: half * 2),
            tag: tag
        )
    }

    private func isClear(_ clearances: TagTable, rect: (CGRect) -> Bool,
                         polygon test: (Polygon, CGFloat) -> Bool) -> Bool {
        for footprint in footprints {
            if let gap = clearances[footprint.tag], rect(footprint.rect.insetBy(dx: -gap, dy: -gap)) { return false }
        }
        for polygon in polygons {
            if let gap = clearances[polygon.tag], test(polygon, gap) { return false }
        }
        return true
    }

    func keepingIntactProps(_ condition: CityRoadCondition?) -> Self {
        guard let condition, !condition.inactivePropSurfaces.isEmpty else { return self }
        var occupancy = self
        occupancy.footprints = footprints.filter {
            switch $0.tag {
            case .lamp, .prop, .fixture, .tree: condition.permitsProp($0.rect)
            default: true
            }
        }
        return occupancy
    }

    /// Point query: true when any footprint whose tag appears in `clearances`
    /// lies within (its own bounds + that tag's clearance) of the point.
    func isBlocked(point: (CGFloat, CGFloat), clearances: [Tag: CGFloat]) -> Bool {
        !isClear(point: point, clearances: clearances)
    }

    func isClear(point: (CGFloat, CGFloat), clearances: [Tag: CGFloat]) -> Bool {
        let p = CGPoint(x: point.0, y: point.1)
        return isClear(TagTable(clearances), rect: { $0.contains(p) }, polygon: { $0.isWithin($1, of: p) })
    }

    /// Rect query: false when any footprint whose tag appears in
    /// `clearances`, grown by that tag's clearance, overlaps `rect`.
    func isClear(rect: CGRect, clearances: [Tag: CGFloat]) -> Bool {
        isClear(TagTable(clearances), rect: rect.intersects, polygon: { $0.intersects(rect: rect.insetBy(dx: -$1, dy: -$1)) })
    }

    /// Rect query for bulk placements (tents, structures, activities).
    func isClear(rect: CGRect, blockedBy tags: Set<Tag>) -> Bool {
        isClear(TagTable(tags), rect: rect.intersects, polygon: { outline, _ in outline.intersects(rect: rect) })
    }

    /// True when `rect`, grown by `margin`, touches a `.river` polygon.
    func touchesWater(_ rect: CGRect, margin: CGFloat) -> Bool {
        let grown = rect.insetBy(dx: -margin, dy: -margin)
        return polygons.contains { $0.tag == .river && $0.intersects(rect: grown) }
    }

    /// Field parcels keep this far off the river banks so the shore reads
    /// as open meadow.
    static let parcelShoreMargin: CGFloat = 3

    /// Segment query: false when segment ab touches any footprint or polygon
    /// whose tag appears in `clearances`, grown by that tag's clearance.
    func isClear(segmentFrom a: CGPoint, to b: CGPoint, clearances: [Tag: CGFloat]) -> Bool {
        isClear(TagTable(clearances), rect: { citySegmentIntersects(a, b, $0) },
                polygon: { $0.intersects(segmentFrom: a, to: b, clearance: $1) })
    }
}

extension CityOccupancy {
    /// Gap a prop's whole rotated footprint keeps from each footprint
    /// (rect to rect). Podium walls are not here: `CityPlacementResolver`
    /// decides the surface separately, so a prop is either wholly on a slab
    /// or wholly on open ground.
    static let propBlockers: [Tag: CGFloat] = [
        .road: 0.2, .avenue: 0.3, .river: 0.25, .bridge: 0.25,
        .parkingLot: 0.25, .parkingDriveway: 0.25,
        .building: 0.15, .shop: 0.3, .tree: 0.25, .woodland: 0.25,
        .lamp: 0.3, .intersection: 0.3, .lotCorner: 0.2,
        .campground: 0.2, .campClearing: 0.2, .terrain: 0.5, .prop: 0.4, .parkedCar: 0.4,
        .activity: 0.3, .fixture: 0.25,
    ]

    /// Vehicle-body clearances; street and lot pavement are the parking
    /// surface, not obstacles. Physical fixtures sit outside the stall box.
    static let parkedCarBlockers: [Tag: CGFloat] = [
        .plot: 0.05, .building: 0.1, .shop: 0.15, .tree: 0.1, .woodland: 0.1,
        .lamp: 0.1, .intersection: 0.25, .river: 0.15, .bridge: 0.15,
        .campground: 0.2, .campClearing: 0.2, .terrain: 0.25, .prop: 0.15, .parkedCar: 0.15,
        .activity: 0.15, .fixture: 0.15, .parkingDriveway: 0.1,
    ]

    /// Registers everything derivable from the scape alone. Campground
    /// clearings are registered by `CitySceneStaticPaths` (it owns that list)
    /// before placement resolution runs.
    init(scape: CityScape) {
        self.init()
        for segment in scape.roadNetwork.segments {
            let tag: Tag = segment.half > 1 ? .avenue : .road
            if segment.isHorizontal || segment.isVertical {
                register(rect: scape.roadNetwork.asphaltRect(for: segment), tag: tag)
            } else {
                let dx = segment.b.x - segment.a.x, dy = segment.b.y - segment.a.y
                let scale = segment.half / hypot(dx, dy)
                let x = -dy * scale, y = dx * scale
                let a = segment.a, b = segment.b
                register(polygon: [(a.x + x, a.y + y), (b.x + x, b.y + y),
                                   (b.x - x, b.y - y), (a.x - x, a.y - y)], tag: tag)
            }
        }
        register(polygon: scape.river, tag: .river)
        if let valley = scape.worldLayout.valley { register(rect: valley, tag: .terrain) }
        for lot in scape.parkingLots {
            register(rect: lot.rect, tag: .parkingLot)
            register(rect: lot.drivewayRect, tag: .parkingDriveway)
            for stall in lot.stalls { register(rect: stall.rect, tag: .parkingStall) }
            for tree in lot.treePositions { register(center: (tree.x, tree.y), half: 0.3, tag: .tree) }
        }
        for plot in scape.plots {
            let slab = CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d)
            // Civic plots float over the works chasm, which opens past the slab.
            register(rect: plot.isCivic ? slab.insetBy(dx: -4.5, dy: -4.5) : slab, tag: .plot)
            register(rect: slab.insetBy(dx: 0.8, dy: 0.8), tag: .plotCore)
            for building in plot.buildings {
                register(
                    rect: CGRect(x: plot.x + building.ox, y: plot.y + building.oy, width: building.bw, height: building.bd),
                    tag: .building
                )
            }
            for shop in plot.shops {
                register(center: (shop.x, shop.y), half: 0.4, tag: .shop)
            }
            for tree in plot.trees {
                register(center: (tree.x, tree.y), half: 0.3, tag: .tree)
            }
            register(center: (plot.lotCorner.x, plot.lotCorner.y), half: 0.5, tag: .lotCorner)
        }
        register(rect: scape.bridgeDeck, tag: .bridge)
        for (x, y) in scape.lamps {
            register(rect: CityWorldLayout.lampFootprint(CGPoint(x: x, y: y)), tag: .lamp)
        }
        for plaza in scape.plazas {
            register(center: (plaza.x, plaza.y), half: CityPlaza.fountainRadius, tag: .prop)
            register(center: (plaza.cart.x, plaza.cart.y), half: CityPlaza.cartRadius, tag: .prop)
        }
        // Café tables and their seated patrons stand in front of every shop.
        for plot in scape.plots {
            for shop in plot.shops where shop.kind == .cafe {
                let seating = CityPlacementResolver.cafeSeating(for: shop)
                register(center: (seating.table.x, seating.table.y), half: CityPlacementResolver.cafeTableHalf, tag: .fixture)
                for patron in seating.patrons {
                    register(center: (patron.x, patron.y), half: CityPlacementResolver.cafePatronHalf, tag: .fixture)
                }
            }
            // Festival string-light poles plant on citadel-era podium rims.
            if !plot.isCivic {
                for pole in CityPlacementResolver.festivalPoleBases(for: plot) {
                    register(center: (pole.x, pole.y), half: CityPlacementResolver.festivalPoleHalf, tag: .fixture)
                }
            }
        }
        // The works gate's brick piers flank the spine under the lintel.
        if let gate = scape.worksGate {
            for pier in CityPlacementResolver.worksGatePiers(gate: gate) {
                register(rect: pier, tag: .fixture)
            }
        }
        for point in cityStreetIntersectionPoints(scape: scape) {
            register(center: point, half: 0.5, tag: .intersection)
        }
    }
}

/// Resolved static placements for one scape: every sidewalk prop and curb
/// parked car, already filtered through `CityOccupancy`. Positions depend on
/// scape geometry only — never on job data or the clock — so the retained
/// base stays byte-identical when cluster state changes. Per-frame concerns
/// (viewport culling, occlusion probes, palette) stay in the renderer.
struct CityPlacementPlan: Sendable, Equatable {
    /// One oriented static prop. Occupancy, the nav graph, the depth scene
    /// and the renderer all read the same position, surface height, stamp
    /// angle and voxel-sized footprint, so what blocks feet is exactly what
    /// paints.
    struct Prop: Sendable, Equatable {
        enum Kind: Sendable, Equatable {
            /// Seat length along local +X, backrest on local +Y.
            case bench
            case planter(seed: Int)
            case hydrant
            case mailbox

            var extent: Extent {
                switch self {
                case .bench: Extent.bench
                case .planter: Extent.planter
                case .hydrant: Extent.hydrant
                case .mailbox: Extent.mailbox
                }
            }
        }

        /// Half extents along the prop's local X/Y and its height, in world
        /// units, enclosing every box of its voxel stamp.
        struct Extent: Sendable, Equatable {
            let halfWidth: CGFloat
            let halfDepth: CGFloat
            let height: CGFloat

            init(halfWidth: CGFloat, halfDepth: CGFloat, height: CGFloat) {
                self.halfWidth = halfWidth
                self.halfDepth = halfDepth
                self.height = height
            }

            init(enclosing stacks: [CityVoxelStack]) {
                let extents = stacks.map(\.worldExtent)
                self.init(
                    halfWidth: extents.map(\.halfX).max() ?? 0,
                    halfDepth: extents.map(\.halfY).max() ?? 0,
                    height: extents.map(\.height).max() ?? 0
                )
            }

            static let bench = Extent(enclosing: [CityVoxelProps.bench()])
            static let planter = Extent(enclosing: (0..<4).map { CityVoxelProps.planter(variant: $0) })
            static let hydrant = Extent(enclosing: [CityVoxelProps.hydrant()])
            static let mailbox = Extent(enclosing: [CityVoxelProps.mailbox()])
        }

        let x: CGFloat
        let y: CGFloat
        /// Surface the prop stands on: `slabZ` on a GPU plot podium, 0 on open ground.
        let z: CGFloat
        /// Stamp heading in sixteenths of a turn, the `CityVoxelStack` convention.
        let angleStep: Int
        let kind: Kind
        let roadAnchor: CGPoint?

        init(x: CGFloat, y: CGFloat, z: CGFloat, angleStep: Int, kind: Kind, roadAnchor: CGPoint? = nil) {
            self.x = x
            self.y = y
            self.z = z
            self.angleStep = angleStep & 15
            self.kind = kind
            self.roadAnchor = roadAnchor
        }

        var extent: Extent { kind.extent }
        var heading: CGFloat { CityVoxelStack.heading(angleStep: angleStep) }

        /// Local +Y turned by the stamp angle: where a bench's backrest sits.
        var rearNormal: CGVector {
            CGVector(dx: -sin(heading), dy: cos(heading))
        }

        /// Stamp angle that turns local +Y (the backrest) onto `rear`.
        static func angleStep(rear: CGVector) -> Int {
            CityVoxelStack.angleStep(heading: atan2(rear.dy, rear.dx) - .pi / 2)
        }

        /// World ground AABB of the footprint rotated by `angleStep`.
        var rotatedFootprintRect: CGRect {
            let c = abs(cos(heading)), s = abs(sin(heading))
            let halfX = c * extent.halfWidth + s * extent.halfDepth
            let halfY = s * extent.halfWidth + c * extent.halfDepth
            return CGRect(x: x - halfX, y: y - halfY, width: halfX * 2, height: halfY * 2)
        }

        var worldBox: CityWorldBox {
            let rect = rotatedFootprintRect
            return CityWorldBox(x: rect.minX, y: rect.minY, w: rect.width, d: rect.height, z0: z, z1: z + extent.height)
        }
    }

    /// Mast of one signal head, standing on the far-right sidewalk corner
    /// past the junction; the arm reaches back over the approach's lane.
    struct TrafficSignalPost: Sendable, Equatable {
        static let footHalf = CityScale.world(CityVoxelProps.signalFootTexels) / 2

        let approach: Int
        let position: CGPoint
        /// Unit axis vector from the mast out over the approach lane.
        let armDirection: CGVector
        let armLength: CGFloat

        /// The mast base: all that blocks feet. The arm overhangs the road.
        var footprint: CGRect {
            CGRect(x: position.x - Self.footHalf, y: position.y - Self.footHalf,
                   width: Self.footHalf * 2, height: Self.footHalf * 2)
        }

        /// Travel direction of the approach: local +Y of the stamp, so the
        /// lenses on local -Y face the oncoming driver.
        var leftMounted = false
        var approachDirection: CGVector {
            leftMounted ? CGVector(dx: armDirection.dy, dy: -armDirection.dx)
                        : CGVector(dx: -armDirection.dy, dy: armDirection.dx)
        }
        /// Stamp angle turning local +X onto the arm.
        var angleStep: Int { CityVoxelStack.angleStep(heading: atan2(armDirection.dy, armDirection.dx)) }
        var armTexels: Int { CityScale.texels(armLength) }

        /// World point of local model texel (x, y, z).
        func world(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let along = CityScale.world(1) * x, back = CityScale.world(1) * y
            return CGPoint(x: position.x + armDirection.dx * along + approachDirection.dx * back,
                           y: position.y + armDirection.dy * along + approachDirection.dy * back)
        }

        /// Lens-centre of the head, where the frame emits its aspect glow.
        var headPoint: CGPoint {
            world(CGFloat(armTexels) - CGFloat(CityVoxelProps.signalHousingWidthTexels) / 2, -5)
        }

        var mastBox: CityWorldBox {
            .around(x: position.x, y: position.y, radius: Self.footHalf, z0: 0,
                    z1: CityScale.world(CityVoxelProps.signalMastTopTexels + 1))
        }

        /// The arm and hanging head, high over the lane.
        var armBox: CityWorldBox {
            let a = world(2, -7), b = world(CGFloat(armTexels) + 2, 3)
            return CityWorldBox(x: min(a.x, b.x), y: min(a.y, b.y), w: abs(a.x - b.x), d: abs(a.y - b.y),
                                z0: CityScale.world(CityVoxelProps.signalHousingBottomTexels - 2),
                                z1: CityScale.world(CityVoxelProps.signalArmZTexels + 3))
        }
    }

    /// STOP post on the right-hand sidewalk beside the stop bar.
    struct StopSignPost: Sendable, Equatable {
        static let footHalf = CityScale.world(CityVoxelProps.stopFootTexels) / 2

        let approach: Int
        let position: CGPoint
        /// Unit vector the sign face looks along: toward the oncoming driver.
        let facing: CGVector

        var footprint: CGRect {
            CGRect(x: position.x - Self.footHalf, y: position.y - Self.footHalf,
                   width: Self.footHalf * 2, height: Self.footHalf * 2)
        }

        /// Stamp angle turning local +Y onto the travel direction, so the
        /// face on local -Y looks along `facing`.
        var angleStep: Int { Prop.angleStep(rear: CGVector(dx: -facing.dx, dy: -facing.dy)) }

        /// The post plus the octagon plate beside it.
        var worldBox: CityWorldBox {
            let half = CityScale.world(CityVoxelProps.stopFaceTexels) / 2
            let along = CGVector(dx: -facing.dy, dy: facing.dx)
            let plate = CityScale.world(5)
            let xs = [position.x + along.dx * half, position.x - along.dx * half,
                      position.x + facing.dx * plate, position.x - facing.dx * Self.footHalf]
            let ys = [position.y + along.dy * half, position.y - along.dy * half,
                      position.y + facing.dy * plate, position.y - facing.dy * Self.footHalf]
            let minX = xs.min()!, minY = ys.min()!
            return CityWorldBox(x: minX, y: minY, w: max(xs.max()! - minX, Self.footHalf * 2),
                                d: max(ys.max()! - minY, Self.footHalf * 2),
                                z0: 0, z1: CityScale.world(CityVoxelProps.stopSignTopTexels))
        }
    }

    /// Leisure vignette per plot id (picnic, kite, dog walk, ...).
    var activities: [String: CityWorldDirector.ActivityScene] = [:]
    var props: [Prop]

    /// Distinct parking assignments, nearest available lot stalls first.
    let commuteSpots: [String: [CityParkingSpot]]
    /// Service and dispatch share a validated berth per node, not per GPU.
    let fleetSpots: [String: CityParkingSpot]
    let occupiedBays: [CityParkingSpot]
    /// Ground spots for the CPU queue crowd by the works gate, nearest the
    /// gate first: open sidewalk/plaza only, never asphalt, slab or furniture.
    var cpuQueueSlots: [CGPoint] = []
    /// Occupancy-validated commuter-lane stops for queued cars.
    var queueAnchors: [CGPoint] = []
    var telemetryFrontages: [String: CityTelemetryFrontage] = [:]
    /// One mast per approach of every signalled junction.
    var trafficSignals: [TrafficSignalPost] = []
    /// One post per STOP-controlled approach.
    var stopSigns: [StopSignPost] = []
    /// Fairy ring, meteor crater and UFO landing zone on open meadow.
    var fantasy = CityFantasySites()

    func keepingIntactProps(_ condition: CityRoadCondition?, scape: CityScape) -> Self {
        guard let condition, !condition.inactivePropSurfaces.isEmpty else { return self }
        var plan = self
        plan.props = props.filter { condition.permitsProp($0.rotatedFootprintRect, attachedTo: $0.roadAnchor) }
        let approaches = scape.trafficControl.approaches
        plan.trafficSignals = trafficSignals.filter {
            condition.permitsProp($0.footprint, attachedTo: approaches[$0.approach].stopLine)
        }
        plan.stopSigns = stopSigns.filter {
            condition.permitsProp($0.footprint, attachedTo: approaches[$0.approach].stopLine)
        }
        plan.cpuQueueSlots = cpuQueueSlots.filter {
            condition.permitsProp(CGRect(x: $0.x - 0.2, y: $0.y - 0.2, width: 0.4, height: 0.4))
        }
        plan.queueAnchors = queueAnchors.filter { !condition.closures.blocks($0, $0) }
        plan.telemetryFrontages = telemetryFrontages.filter { _, frontage in
            let pad = CGRect(x: frontage.staging.x - 0.49, y: frontage.staging.y - 0.49, width: 0.98, height: 0.98)
            return condition.permitsProp(pad)
        }
        return plan
    }
}

/// Telemetry furniture and workers occupy the podium, not the through sidewalk.
struct CityTelemetryFrontage: Equatable, Sendable {
    let staging: CityWorldAnchor
    let worker: CityWorldAnchor
    let workerRun: CGFloat
    let stationaryCourier: CityWorldAnchor?
    let stanchions: CityWorldAnchor?
    let tangent: CGVector
}

enum CityPlacementResolver {
    /// Height of a GPU plot podium top, where slab props stand.
    static let slabZ: CGFloat = CityWorldDirector.plotSlabHeight
    /// A slab prop keeps its whole footprint this far inside the podium wall.
    static let slabEdgeInset: CGFloat = 0.35
    /// A ground prop keeps this far off asphalt...
    static let roadClearance: CGFloat = 0.20
    /// ...and this far off every podium wall.
    static let slabClearance: CGFloat = 0.25

    /// Café table and seated-patron centres in front of a shop. The renderer
    /// and occupancy both read this, so what blocks feet is what paints.
    static func cafeSeating(for shop: ShopSpec) -> (table: CGPoint, patrons: [CGPoint]) {
        let outward = shop.facingX ? CGPoint(x: 0, y: 0.9) : CGPoint(x: 0.9, y: 0)
        let seatAxis = shop.facingX ? CGPoint(x: cafeSeatAxis, y: 0) : CGPoint(x: 0, y: cafeSeatAxis)
        let table = CGPoint(x: shop.x + outward.x, y: shop.y + outward.y)
        return (table, [-1, 1].map { CGPoint(x: table.x + seatAxis.x * $0, y: table.y + seatAxis.y * $0) })
    }

    /// The bistro table is 16 texels (0.44 wu) across; patrons sit at its edge.
    static let cafeTableHalf: CGFloat = 0.24
    static let cafePatronHalf: CGFloat = 0.2
    static let cafeSeatAxis: CGFloat = cafeTableHalf + cafePatronHalf

    /// Festival string-light pole bases (each span's own pole plus the
    /// closing corner pole), from the same spans the renderer strings.
    static func festivalPoleBases(for plot: CityPlot) -> [CGPoint] {
        CityRenderer.festivalSpans(for: plot).flatMap { $0.closes ? [$0.a, $0.b] : [$0.a] }
    }

    static let festivalPoleHalf: CGFloat = 0.14

    /// The two brick piers under the works-gate lintel, exactly as drawn.
    static func worksGatePiers(gate: CGPoint) -> [CGRect] {
        [-1.6, 1.2].map { CGRect(x: gate.x + $0, y: gate.y - 0.2, width: 0.4, height: 0.4) }
    }

    static func telemetryFrontage(for plot: CityPlot, scape: CityScape,
                                  occupancy: CityOccupancy) -> CityTelemetryFrontage? {
        // An entrance on the far side of a dense block can be entirely
        // occluded. Prefer a real street on the visible front of the same
        // podium, falling back to the entrance if that apron is occupied.
        if !plot.isCivic {
            let midX = plot.x + plot.w / 2
            for street in scape.roadNetwork.segments where street.layer == .city && street.isHorizontal
                && street.a.x <= midX && midX <= street.b.x {
                let gap = street.a.y - street.half - (plot.y + plot.d)
                // The inter-district verge is wider than a block sidewalk;
                // accept up to one road width of setback, never another lot.
                guard gap >= 0, gap <= street.half * 2,
                      occupancy.isClear(rect: CGRect(x: midX - 0.5, y: plot.y + plot.d + 0.01,
                                                     width: 1, height: max(0, gap - 0.02)),
                                        blockedBy: [.plot, .river, .building]) else { continue }
                if let site = resolveFrontage(for: plot, scape: scape, occupancy: occupancy, front: street) {
                    return site
                }
            }
        }
        return resolveFrontage(for: plot, scape: scape, occupancy: occupancy, front: nil)
    }

    private static func resolveFrontage(for plot: CityPlot, scape: CityScape, occupancy: CityOccupancy,
                                        front: CityRoadNetwork.Segment?) -> CityTelemetryFrontage? {
        let civic = plot.isCivic
        let curb: CGPoint
        let nx: CGFloat, ny: CGFloat
        if civic {
            // Floating civic slabs have no drivable curb. Use their visible
            // apron, testing the same hall and silo footprints as the island.
            curb = CGPoint(x: plot.x + plot.w / 2, y: plot.y + plot.d)
            nx = 0
            ny = -1
        } else if let front {
            curb = CGPoint(x: plot.x + plot.w / 2, y: front.a.y - front.half)
            nx = 0
            ny = -1
        } else {
            // Entry paths resolve against the actual street network.
            guard let path = scape.entryPath(for: plot.id), path.count >= 2, let end = path.last else { return nil }
            curb = CGPoint(x: end.0, y: end.1)
            let road = path[path.count - 2]
            let roadCenter = CGPoint(x: road.0, y: road.1)
            let half = hypot(curb.x - roadCenter.x, curb.y - roadCenter.y)
            guard half > 0 else { return nil }
            nx = (curb.x - roadCenter.x) / half
            ny = (curb.y - roadCenter.y) / half
        }
        let tangent = CGVector(dx: ny, dy: -nx)
        let plotEdge = nx > 0 ? plot.x : nx < 0 ? -plot.x - plot.w
            : ny > 0 ? plot.y : -plot.y - plot.d
        let setback = plotEdge - curb.x * nx - curb.y * ny
        let podium = CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d)
            .insetBy(dx: slabEdgeInset, dy: slabEdgeInset)
        let blockers = civic ? CityNavGraph.hardTags.subtracting([.terrain]) : CityNavGraph.hardTags
        let masses = civic ? (plot.civicArchetype.halls + [plot.civicArchetype.silo]).map {
            $0.footprint.offsetBy(dx: plot.x, dy: plot.y)
        } : []
        func site(along: CGFloat, across: CGFloat, radius: CGFloat) -> CityWorldAnchor? {
            let x = curb.x + along * tangent.dx + across * nx
            let y = curb.y + along * tangent.dy + across * ny
            let rect = CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius)
            guard podium.contains(rect), occupancy.isClear(rect: rect, blockedBy: blockers),
                  !masses.contains(where: { $0.intersects(rect) }) else { return nil }
            return CityWorldAnchor(x: x, y: y, z: civic ? CivicArchetype.slabHeight : slabZ)
        }

        // Stay outside the ordinary entry apron and favor the two street-
        // facing shoulders. Test the whole worker excursion, not just its end.
        var firstClear: CityTelemetryFrontage?
        let reach = (nx == 0 ? plot.w : plot.d) / 2 - slabEdgeInset - 0.49
        for distance: CGFloat in [-2.2, 2.2, -3.5, 3.5, -4.8, 4.8, -1.55, 1.55,
                                  -6.1, 6.1, -7.4, 7.4, -8.7, 8.7, -10, 10] where abs(distance) <= reach {
            for inset: CGFloat in [0.94, 1.44, 2.05] {
                let across = setback + inset
                guard let staging = site(along: distance, across: across, radius: 0.49) else { continue }
                let sign: CGFloat = distance < 0 ? -1 : 1
                // Leave the whole moving pair clear of the staging sprite,
                // not just their feet clear of the crate pallet.
                let workerDistance = distance - sign * 1.34
                let movingWorker = site(along: workerDistance, across: across, radius: 0.47)
                guard let worker = movingWorker ?? site(along: workerDistance, across: across, radius: 0.20)
                    ?? site(along: distance + sign * 0.96, across: across, radius: 0.20) else { continue }
                let workerRun: CGFloat = movingWorker == nil ? 0 : 0.28
                func postPair(at offset: CGFloat) -> CityWorldAnchor? {
                    guard let anchor = site(along: offset, across: across, radius: 0.44),
                          hypot(anchor.x - worker.x, anchor.y - worker.y) >= 0.64 + workerRun else { return nil }
                    return anchor
                }
                let stanchions = postPair(at: -distance) ?? postPair(at: distance + sign * 1.20)
                var stationaryCourier: CityWorldAnchor?
                if workerRun == 0 {
                    // A tiny clear worker pad may not support the walking
                    // excursion. Find a separate place to stand, so the two
                    // telemetry actors never have to share the same silhouette.
                    candidate: for inward in [0.0, 0.55, 1.1, 1.65, -0.55] {
                        for shift in [-0.72, 0.72, -1.18, 1.18, -1.72, 1.72] {
                            guard let anchor = site(along: workerDistance + shift, across: across + inward, radius: 0.20),
                                  hypot(anchor.x - worker.x, anchor.y - worker.y) >= 0.64,
                                  hypot(anchor.x - staging.x, anchor.y - staging.y) >= 1.02 else { continue }
                            if let stanchions, hypot(anchor.x - stanchions.x, anchor.y - stanchions.y) < 0.69 { continue }
                            stationaryCourier = anchor
                            break candidate
                        }
                    }
                }
                let frontage = CityTelemetryFrontage(staging: staging, worker: worker, workerRun: workerRun,
                                                      stationaryCourier: stationaryCourier, stanchions: stanchions, tangent: tangent)
                let hasPair = workerRun > 0 || stationaryCourier != nil
                if stanchions != nil, hasPair { return frontage }
                if firstClear == nil || (hasPair && firstClear?.workerRun == 0 && firstClear?.stationaryCourier == nil) {
                    firstClear = frontage
                }
            }
        }
        return firstClear
    }

    /// What a CPU-queue waiter's standing spot must clear.
    static let queueWaiterBlockers: [CityOccupancy.Tag: CGFloat] = [
        .road: 0.15, .avenue: 0.2, .parkingLot: 0.15, .parkingDriveway: 0.15, .intersection: 0.1, .river: 0.3, .bridge: 0.3,
        .plot: 0.25, .building: 0.25, .shop: 0.25, .tree: 0.2, .lamp: 0.2, .lotCorner: 0.1,
        .prop: 0.25, .fixture: 0.2, .parkedCar: 0.25, .campground: 0.25, .terrain: 0.3, .activity: 0.25,
    ]

    /// Up to `count` standing spots near the works gate on open ground,
    /// nearest the gate first, at least 0.85 apart.
    static func cpuQueueSlots(gate: CGPoint, occupancy: CityOccupancy, count: Int = 24) -> [CGPoint] {
        let pitch: CGFloat = 0.45
        var candidates: [(distance: CGFloat, point: CGPoint)] = []
        for row in -24...24 {
            for column in -24...24 {
                let point = CGPoint(x: gate.x + CGFloat(column) * pitch, y: gate.y + CGFloat(row) * pitch)
                let distance = hypot(point.x - gate.x, point.y - gate.y)
                guard distance <= 10.5 else { continue }
                candidates.append((distance, point))
            }
        }
        candidates.sort { $0.distance == $1.distance ? ($0.point.y, $0.point.x) < ($1.point.y, $1.point.x) : $0.distance < $1.distance }
        var slots: [CGPoint] = []
        for candidate in candidates where slots.count < count {
            let point = candidate.point
            guard !slots.contains(where: { hypot($0.x - point.x, $0.y - point.y) < 0.85 }),
                  occupancy.isClear(point: (point.x, point.y), clearances: queueWaiterBlockers)
            else { continue }
            slots.append(point)
        }
        return slots
    }

    /// The walkable surface a prop footprint stands on wholly: `slabZ`
    /// when it lies inside a GPU podium at least `slabEdgeInset` from the
    /// wall, 0 when it is on open ground `slabClearance` off every podium.
    /// Nil when it touches asphalt or water, straddles a podium wall, or
    /// sits in a gutter too narrow for it.
    private static let propSurfaceGaps: [CityOccupancy.Tag: CGFloat] = [
        .road: roadClearance, .avenue: roadClearance, .parkingLot: roadClearance,
        .parkingDriveway: roadClearance, .bridge: slabClearance, .river: slabClearance
    ]

    static func surfaceZ(of rect: CGRect, scape: CityScape, occupancy: CityOccupancy) -> CGFloat? {
        let world = scape.worldLayout
        guard world.surface(for: rect) != nil, occupancy.isClear(rect: rect, clearances: propSurfaceGaps) else { return nil }
        if occupancy.isClear(rect: rect, clearances: [.plot: slabClearance]) { return 0 }
        return world.podiumContains(rect.insetBy(dx: -slabEdgeInset, dy: -slabEdgeInset)) ? slabZ : nil
    }

    /// Ground dressing a voxel building paints around its walls (plinth and
    /// door steps past the +y façade, the right-front yard) plus the door
    /// apron walkers use. Props stand clear of all of it.
    static func buildingDressing(_ rect: CGRect) -> [CGRect] {
        var front = rect
        front.size.height += CityNavGraph.buildingFrontDepth
        let door = CGRect(x: rect.midX - 0.9, y: rect.maxY, width: 1.8, height: 1.2)
        return [front, CityNavGraph.buildingYard(rect), door]
    }

    /// The prop at the first candidate whose rotated footprint stands
    /// wholly on a walkable surface and clears everything already placed;
    /// the returned prop carries that surface height.
    private static func firstFit(
        _ candidates: [(x: CGFloat, y: CGFloat, angleStep: Int)],
        kind: CityPlacementPlan.Prop.Kind,
        scape: CityScape,
        occupancy: CityOccupancy,
        dressing: [CGRect],
        roadAnchor: CGPoint?
    ) -> CityPlacementPlan.Prop? {
        let buildingGap = CityOccupancy.propBlockers[.building] ?? 0
        for candidate in candidates {
            let probe = CityPlacementPlan.Prop(x: candidate.x, y: candidate.y, z: 0, angleStep: candidate.angleStep, kind: kind)
            let rect = probe.rotatedFootprintRect
            guard occupancy.isClear(rect: rect, clearances: CityOccupancy.propBlockers),
                  !dressing.contains(where: { $0.insetBy(dx: -buildingGap, dy: -buildingGap).intersects(rect) }),
                  let z = surfaceZ(of: rect, scape: scape, occupancy: occupancy)
            else { continue }
            return CityPlacementPlan.Prop(x: candidate.x, y: candidate.y, z: z, angleStep: candidate.angleStep,
                                         kind: kind, roadAnchor: roadAnchor)
        }
        return nil
    }

    /// Ports the former render-time placement loops, replacing their
    /// hand-rolled keepouts with occupancy queries. Props resolve first and
    /// register, so parked cars yield to them; both yield to everything the
    /// scape registered. Draw-time culling/occlusion stays in the renderer.
    static func resolve(scape: CityScape, occupancy: inout CityOccupancy,
                        groundBounds: CGRect? = nil) -> CityPlacementPlan {
        func dresses(_ street: Int) -> Bool {
            scape.localStreetRoles[street] != .civic || scape.worldLayout.valley == nil
        }
        let dressing = occupancy.footprints.filter { $0.tag == .building }.flatMap { buildingDressing($0.rect) }
        // Traffic poles are street infrastructure: they stand first, and
        // every activity, prop and parked car below yields to them.
        let posts = trafficPosts(scape: scape, occupancy: &occupancy, dressing: dressing)

        // Activities claim their ground next, so every prop and car placed
        // below yields to the picnic blanket, kite flyer or dog-walk orbit.
        var activities: [String: CityWorldDirector.ActivityScene] = [:]
        for plot in scape.plots where !plot.isCivic {
            guard let scene = CityWorldDirector.activityScene(
                for: plot,
                occupancy: occupancy,
                groundBounds: groundBounds
            ) else { continue }
            occupancy.register(rect: scene.footprint, tag: .activity)
            activities[plot.id] = scene
        }

        var props: [CityPlacementPlan.Prop] = []
        func place(_ candidates: [(x: CGFloat, y: CGFloat, angleStep: Int)],
                   kind: CityPlacementPlan.Prop.Kind, roadAnchor: CGPoint? = nil) -> Bool {
            guard let prop = firstFit(candidates, kind: kind, scape: scape, occupancy: occupancy,
                                      dressing: dressing, roadAnchor: roadAnchor) else {
                return false
            }
            occupancy.register(rect: prop.rotatedFootprintRect, tag: .prop)
            props.append(prop)
            return true
        }

        // Corner planters dress the podium; a corner taken by a building
        // slides inward along its edge until the planter clears it.
        let planterExtent = CityPlacementPlan.Prop.Extent.planter
        for plot in scape.plots where !plot.isCivic {
            let inset = slabEdgeInset + planterExtent.halfWidth + 0.02
            let frontY = plot.y + plot.d - slabEdgeInset - planterExtent.halfDepth - 0.02
            let corners: [(CGFloat, CGFloat)] = [
                (plot.x + inset, frontY),
                (plot.x + plot.w - inset, frontY),
                (plot.x + inset, plot.y + inset),
                (plot.x + plot.w - inset, plot.y + inset),
            ]
            for (corner, point) in corners.enumerated() {
                let seed = cityStableByteHash("\(plot.id)-planter-\(corner)") & Int.max
                guard seed % 3 != 0 else { continue }
                let inward: CGFloat = corner.isMultiple(of: 2) ? 1 : -1
                _ = place((0..<8).map { (point.0 + inward * CGFloat($0) * 0.5, point.1, 0) }, kind: .planter(seed: seed))
            }
        }

        // Benches and planters step along each street every 3.5 world units,
        // alternating kinds per slot. Each tries its hash-picked side first,
        // stepping outward from the asphalt until its whole footprint stands
        // on open ground or inside a podium. A bench runs along the street,
        // seat facing it, backrest away from it.
        // Street furniture stands behind the pedestrian line the nav graph
        // walks (roadHalf + landingOffset), so sidewalks stay passable.
        let furnitureSetback = max(
            roadClearance,
            CityRoadNetwork.landingOffset + (CityNavGraph.blockers[.prop] ?? 0) + 0.1
        )
        for (streetIndex, street) in scape.localStreets.enumerated()
        where street.count > 1 && dresses(streetIndex) {
            let roadHalfWidth = scape.localStreetHalfWidth(streetIndex)
            var slot = 0
            cityRoadStations(street, spacing: 3.5) { center, normal in
                let seed = cityStableByteHash("street-prop-\(streetIndex)-\(slot)") & Int.max
                slot += 1
                let side: CGFloat = seed % 2 == 0 ? 1 : -1
                let kind: CityPlacementPlan.Prop.Kind = slot % 2 == 1 ? .bench : .planter(seed: seed)
                let offset = roadHalfWidth + furnitureSetback + kind.extent.halfDepth + 0.02
                let candidates = [side, -side].flatMap { sign in
                    let rear = CGVector(dx: normal.dx * sign, dy: normal.dy * sign)
                    let angle = kind == .bench ? CityPlacementPlan.Prop.angleStep(rear: rear) : 0
                    return (0..<14).map { step in
                        let reach = offset + CGFloat(step) * 0.1
                        return (center.x + rear.dx * reach, center.y + rear.dy * reach, angle)
                    }
                }
                _ = place(candidates, kind: kind, roadAnchor: center)
            }
        }

        // Hydrants: sparse, and only ever near intersection corners, stepping
        // out along the corner diagonal (far-from-camera side first) until
        // the base stands clear of the asphalt and any podium wall.
        for (streetIndex, street) in scape.localStreets.enumerated() where dresses(streetIndex) {
            let roadHalfWidth = scape.localStreetHalfWidth(streetIndex)
            for (vertexIndex, vertex) in street.enumerated() {
                let seed = cityStableByteHash("hydrant-\(streetIndex)-\(vertexIndex)") & Int.max
                guard seed % 2 == 0 else { continue }
                var nx: CGFloat = 0, ny: CGFloat = 0
                if vertexIndex > 0 {
                    let sx = vertex.0 - street[vertexIndex - 1].0, sy = vertex.1 - street[vertexIndex - 1].1
                    let len = max(0.001, hypot(sx, sy)); nx += -sy / len; ny += sx / len
                }
                if vertexIndex < street.count - 1 {
                    let sx = street[vertexIndex + 1].0 - vertex.0, sy = street[vertexIndex + 1].1 - vertex.1
                    let len = max(0.001, hypot(sx, sy)); nx += -sy / len; ny += sx / len
                }
                let cornerLen = max(0.001, hypot(nx, ny)); nx /= cornerLen; ny /= cornerLen
                let preferred: CGFloat = nx + ny > 0 ? -1 : 1
                var candidates: [(x: CGFloat, y: CGFloat, angleStep: Int)] = []
                for side in [preferred, -preferred] {
                    for step in 0..<10 {
                        let offset = roadHalfWidth + 0.3 + CGFloat(step) * 0.15
                        candidates.append((vertex.0 + nx * offset * side, vertex.1 + ny * offset * side, 0))
                    }
                }
                _ = place(candidates, kind: .hydrant, roadAnchor: CGPoint(x: vertex.0, y: vertex.1))
            }
        }

        // Mailboxes: one near every second plot, at the first corner (in a
        // hash-rotated order) where it fits just outside the podium on open
        // ground or just inside it.
        let mailbox = CityPlacementPlan.Prop.Extent.mailbox
        for plot in scape.plots {
            let seed = cityStableByteHash("mailbox-\(plot.id)") & Int.max
            guard seed % 2 == 0 else { continue }
            let outside = (x: slabClearance + mailbox.halfWidth + 0.05, y: slabClearance + mailbox.halfDepth + 0.05)
            let inside = (x: -(slabEdgeInset + mailbox.halfWidth + 0.05), y: -(slabEdgeInset + mailbox.halfDepth + 0.05))
            let corners: [(x: CGFloat, y: CGFloat, sx: CGFloat, sy: CGFloat)] = [
                (plot.x + plot.w, plot.y + plot.d, 1, 1),
                (plot.x, plot.y + plot.d, -1, 1),
                (plot.x + plot.w, plot.y, 1, -1),
                (plot.x, plot.y, -1, -1),
            ]
            var candidates: [(x: CGFloat, y: CGFloat, angleStep: Int)] = []
            for offsetIndex in 0..<4 {
                let corner = corners[((seed >> 3) + offsetIndex) % 4]
                for offset in [outside, inside] {
                    candidates.append((corner.x + corner.sx * offset.x, corner.y + corner.sy * offset.y, 0))
                }
            }
            _ = place(candidates, kind: .mailbox)
        }

        let candidates = scape.parkingLotSpots + scape.parkingBays
        let lotCount = scape.parkingLotSpots.count
        var free = candidates.map { occupancy.isClear(rect: $0.footprint, clearances: CityOccupancy.parkedCarBlockers) }
        var occupiedBays: [CityParkingSpot] = []
        func takeSpot(for plot: CityPlot, preferLot: Bool? = true) -> CityParkingSpot? {
            let x = plot.x + plot.w / 2, y = plot.y + plot.d / 2
            func nearest(_ indices: Range<Int>) -> Int? {
                var best: Int?, bestDistance = CGFloat.infinity
                for index in indices where free[index] {
                    let point = candidates[index].center
                    let dx = point.x - x, dy = point.y - y
                    let distance = dx * dx + dy * dy
                    if distance < bestDistance { best = index; bestDistance = distance }
                }
                return best
            }
            let lots = 0..<lotCount, bays = lotCount..<candidates.count
            func nextSpot() -> Int? {
                guard let preferLot else { return nearest(candidates.indices) }
                return preferLot ? nearest(lots) ?? nearest(bays) : nearest(bays) ?? nearest(lots)
            }
            while let index = nextSpot() {
                free[index] = false
                let spot = candidates[index]
                guard occupancy.isClear(rect: spot.footprint, clearances: CityOccupancy.parkedCarBlockers) else { continue }
                if spot.target == .bay { occupiedBays.append(spot) }
                return spot
            }
            return nil
        }
        // Reserve the largest body so a maintenance pickup and a loaded
        // service truck can share the same berth without changing clearance.
        var fleetSpots: [String: CityParkingSpot] = [:]
        var reservedNodes: Set<String> = []
        for plot in scape.plots where reservedNodes.insert(plot.node.name).inserted {
            guard let spot = takeSpot(for: plot, preferLot: nil) else { break }
            fleetSpots[plot.node.name] = spot
            occupancy.register(rect: spot.footprint, tag: .parkedCar)
        }
        // Topology owns pavement, never an occupant. Each plot gets first
        // choice of its nearest stalls; unused capacity is shared at dispatch.
        let destinations = scape.plots.sorted { $0.id < $1.id }
        var commuteSpots: [String: [CityParkingSpot]] = [:]
        allocation: while !destinations.isEmpty {
            for plot in destinations {
                guard let spot = takeSpot(for: plot) else { break allocation }
                occupancy.register(rect: spot.footprint, tag: .parkedCar)
                commuteSpots[plot.id, default: []].append(spot)
            }
        }

        let telemetryFrontages = Dictionary(uniqueKeysWithValues: scape.plots.compactMap { plot in
            telemetryFrontage(for: plot, scape: scape, occupancy: occupancy).map { (plot.id, $0) }
        })
        return CityPlacementPlan(
            activities: activities,
            props: props,
            commuteSpots: commuteSpots,
            fleetSpots: fleetSpots,
            occupiedBays: occupiedBays,
            cpuQueueSlots: scape.worksGate.map { cpuQueueSlots(gate: $0, occupancy: occupancy) } ?? [],
            queueAnchors: CityVehicleSystem.validatedQueueAnchors(occupancy: occupancy),
            telemetryFrontages: telemetryFrontages,
            trafficSignals: posts.signals,
            stopSigns: posts.stops
        )
    }

    /// Gap a traffic pole keeps past every crosswalk landing and the
    /// corner walk between two landings, beyond the nav graph's own lamp
    /// clearance, so no zebra loses its curb or its corner turn.
    static let trafficPostWalkGap: CGFloat = (CityNavGraph.blockers[.lamp] ?? 0) + 0.06

    /// What a traffic pole keeps clear of: the prop gaps, minus the
    /// activities, props and parked cars that resolve after the poles and
    /// keep their own gaps from them. Poles stand just behind the curb, so
    /// an avenue keeps only the street-level asphalt gap.
    static let trafficPostBlockers: [CityOccupancy.Tag: CGFloat] = CityOccupancy.propBlockers
        .filter { ![.activity, .prop, .parkedCar].contains($0.key) }
        .merging([.avenue: roadClearance]) { _, curbside in curbside }

    // Try both corners before moving farther along the curb. Wide local
    // lanes can leave only the far side of a driveway clear of the zebra.
    private static let signalOffsets: [(along: CGFloat, across: CGFloat)] = {
        var offsets: [(along: CGFloat, across: CGFloat)] = []
        let curb = roadClearance + CityPlacementPlan.TrafficSignalPost.footHalf + 0.002
        for along in stride(from: curb, through: 3, by: 0.08) {
            for across in stride(from: curb, through: 1.2, by: 0.08) {
                offsets.append((along, across))
            }
        }
        offsets.sort { abs($0.along - 0.5) + abs($0.across - 0.5) < abs($1.along - 0.5) + abs($1.across - 0.5) }
        return offsets
    }()

    /// One signal mast per approach of every `.signal` control and one STOP
    /// post per STOP approach, derived only from `scape.trafficControl`.
    /// Each tries its preferred spot (the far-right corner past the junction,
    /// the curb beside the stop bar), then deterministic shifts along and
    /// across the sidewalk; it must stand on open ground off the asphalt,
    /// clear of everything registered, of building dressing and of the walks
    /// at the zebras. Placed poles register as `.lamp`.
    private static func trafficPosts(
        scape: CityScape,
        occupancy: inout CityOccupancy,
        dressing: [CGRect]
    ) -> (signals: [CityPlacementPlan.TrafficSignalPost], stops: [CityPlacementPlan.StopSignPost]) {
        let control = scape.trafficControl
        guard !control.approaches.isEmpty else { return ([], []) }
        let buildingGap = CityOccupancy.propBlockers[.building] ?? 0
        let landings = scape.roadNetwork.crosswalks.flatMap { [$0.landings.0, $0.landings.1] }
        // Corner turns: landings of different zebras that share a corner.
        var walks: [(CGPoint, CGPoint)] = []
        for i in landings.indices {
            for j in (i + 1)..<landings.count where i / 2 != j / 2 {
                let a = landings[i], b = landings[j]
                if hypot(a.x - b.x, a.y - b.y) < 1.8 { walks.append((a, b)) }
            }
        }

        func fits(_ point: CGPoint, half: CGFloat) -> Bool {
            let rect = CGRect(x: point.x - half, y: point.y - half, width: half * 2, height: half * 2)
            guard occupancy.isClear(rect: rect, clearances: trafficPostBlockers),
                  !dressing.contains(where: { $0.insetBy(dx: -buildingGap, dy: -buildingGap).intersects(rect) }),
                  surfaceZ(of: rect, scape: scape, occupancy: occupancy) == 0
            else { return false }
            let reach = rect.insetBy(dx: -trafficPostWalkGap, dy: -trafficPostWalkGap)
            return !landings.contains { reach.contains($0) }
                && !walks.contains { citySegmentIntersects($0.0, $0.1, reach) }
        }

        let asphalt = occupancy.footprints.filter { $0.tag == .road || $0.tag == .avenue }.map(\.rect)
        var signals: [CityPlacementPlan.TrafficSignalPost] = []
        var stops: [CityPlacementPlan.StopSignPost] = []
        for item in control.controls where item.kind == .signal {
            let center = item.intersection.point
            for index in item.approaches {
                let approach = control.approaches[index]
                let d = approach.direction, r = approach.right
                func corner(_ along: CGFloat, _ across: CGFloat) -> CGPoint {
                    CGPoint(x: center.x + d.dx * along + r.dx * across, y: center.y + d.dy * along + r.dy * across)
                }
                // Preferred corner first, then the nearest open ground on the
                // far-right corner: tucked toward the curbs, or out along
                // either leg past its zebra. A far corner taken by a lane or
                // a lot falls back to the near-right corner behind the bar.
                let preferred = approach.farRightCorner(of: center)
                let half = CityPlacementPlan.TrafficSignalPost.footHalf
                // The head hangs over the middle of the right-hand half-lane,
                // and only where that lane is asphalt: the far corner of a
                // T-junction's stem looks out over grass, so the stem's mast
                // falls back to the near corner.
                let laneMid = (0.08 + approach.roadHalf - 0.1) / 2
                var placed: CityPlacementPlan.TrafficSignalPost?
                // Where both right corners are built up, hang the same head
                // over the driver's lane from the opposite sidewalk.
                sides: for side: CGFloat in [1, -1] {
                    for attempt in 0...(2 * signalOffsets.count) {
                        let spot: CGPoint
                        if attempt == 0 {
                            guard side == 1 else { continue }
                            spot = preferred
                        } else {
                            let offset = signalOffsets[(attempt - 1) / 2]
                            let sign: CGFloat = attempt.isMultiple(of: 2) ? -1 : 1
                            spot = corner(sign * (approach.crossHalf + offset.along), side * (approach.roadHalf + offset.across))
                        }
                        guard fits(spot, half: half) else { continue }
                        let reach = side * ((spot.x - center.x) * r.dx + (spot.y - center.y) * r.dy - laneMid)
                        let armTexels = 2 * Int((reach * CityScale.groundTexelsPerWorldUnit / 2).rounded())
                        let post = CityPlacementPlan.TrafficSignalPost(
                            approach: index, position: spot, armDirection: CGVector(dx: -side * r.dx, dy: -side * r.dy),
                            armLength: CityScale.world(armTexels), leftMounted: side < 0
                        )
                        if asphalt.contains(where: { $0.contains(post.headPoint) }) {
                            placed = post
                            break sides
                        }
                    }
                }
                guard let post = placed else { continue }
                occupancy.register(rect: post.footprint, tag: .lamp)
                signals.append(post)
            }
        }
        for (index, approach) in control.approaches.enumerated() where approach.stopSign {
            let d = approach.direction, r = approach.right
            let preferred = approach.curbsideBeforeBar
            let half = CityPlacementPlan.StopSignPost.footHalf
            let curb = approach.roadHalf + CityRoadNetwork.sidewalkWidth(forHalf: approach.roadHalf) * 0.5
            // A narrow connector may have only a sliver of usable curb
            // between a landing and the nearest building. Try the matching
            // upstream sidewalk on both sides rather than omitting the sign.
            func stand() -> CGPoint? {
                if fits(preferred, half: half) { return preferred }
                let center = CGPoint(x: preferred.x - r.dx * curb, y: preferred.y - r.dy * curb)
                for distance in 0...45 {
                    let back = CGFloat(distance) * 0.1
                    for shift in [back, -back] where shift >= -1.6 {
                        for side: CGFloat in [1, -1] {
                            for gap: CGFloat in [0.36, 0.42, 0.5, 0.6, 0.72, 0.86, 1.0, roadClearance + half + 0.002] {
                                let lateral = side * (approach.roadHalf + gap)
                                let p = CGPoint(x: center.x - d.dx * shift + r.dx * lateral,
                                                y: center.y - d.dy * shift + r.dy * lateral)
                                if fits(p, half: half) { return p }
                            }
                        }
                    }
                }
                // Between podiums the connector may have no usable shoulder
                // beyond the corner at all. Continue around the corner on
                // the cross-street sidewalk, keeping the face toward drivers.
                for side: CGFloat in [1, -1] {
                    for reach in stride(from: CGFloat(1.05), through: 3, by: 0.05) {
                        let lateral = side * (approach.roadHalf + reach)
                        for gap in stride(from: roadClearance + half + 0.002, through: 0.95, by: 0.05) {
                            let shift = CityTrafficControl.stopDistance(crossHalf: approach.crossHalf) - approach.crossHalf - gap
                            let p = CGPoint(x: center.x + d.dx * shift + r.dx * lateral,
                                            y: center.y + d.dy * shift + r.dy * lateral)
                            if fits(p, half: half) { return p }
                        }
                    }
                }
                return nil
            }
            guard let spot = stand() else { continue }
            let post = CityPlacementPlan.StopSignPost(approach: index, position: spot,
                                                      facing: CGVector(dx: -d.dx, dy: -d.dy))
            occupancy.register(rect: post.footprint, tag: .lamp)
            stops.append(post)
        }
        return (signals, stops)
    }

}
