import CoreGraphics
import Foundation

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
        let dx = end.0 - start.0, dy = end.1 - start.1
        let lengthSquared = dx * dx + dy * dy
        let progress = lengthSquared > 0
            ? max(0, min(1, ((point.0 - start.0) * dx + (point.1 - start.1) * dy) / lengthSquared))
            : 0
        let px = start.0 + dx * progress, py = start.1 + dy * progress
        best = min(best, hypot(point.0 - px, point.1 - py))
    }
    return best
}

/// Exact segment-vs-rect overlap (touching counts).
func citySegmentIntersects(_ a: CGPoint, _ b: CGPoint, _ rect: CGRect) -> Bool {
    if rect.contains(a) || rect.contains(b) { return true }
    let minX = min(a.x, b.x)
    let maxX = max(a.x, b.x)
    let minY = min(a.y, b.y)
    let maxY = max(a.y, b.y)
    if maxX < rect.minX || minX > rect.maxX || maxY < rect.minY || minY > rect.maxY { return false }
    let topLeft = CGPoint(x: rect.minX, y: rect.minY)
    let topRight = CGPoint(x: rect.maxX, y: rect.minY)
    let bottomRight = CGPoint(x: rect.maxX, y: rect.maxY)
    let bottomLeft = CGPoint(x: rect.minX, y: rect.maxY)
    return citySegmentCrossing(a, b, topLeft, topRight) != nil
        || citySegmentCrossing(a, b, topRight, bottomRight) != nil
        || citySegmentCrossing(a, b, bottomRight, bottomLeft) != nil
        || citySegmentCrossing(a, b, bottomLeft, topLeft) != nil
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
    var points: [(CGFloat, CGFloat)] = []
    var segments: [((CGFloat, CGFloat), (CGFloat, CGFloat))] = []
    for street in scape.localStreets + scape.arterials.map(\.points) {
        points.append(contentsOf: street)
        for (a, b) in zip(street, street.dropFirst()) { segments.append((a, b)) }
    }
    for i in segments.indices {
        for j in (i + 1)..<segments.count {
            let (a, b) = segments[i], (c, d) = segments[j]
            let aHorizontal = a.1 == b.1
            let cHorizontal = c.1 == d.1
            guard aHorizontal != cHorizontal else { continue }
            let (h, v) = aHorizontal ? ((a, b), (c, d)) : ((c, d), (a, b))
            let hy = h.0.1
            let vx = v.0.0
            if vx >= min(h.0.0, h.1.0), vx <= max(h.0.0, h.1.0),
               hy >= min(v.0.1, v.1.1), hy <= max(v.0.1, v.1.1) {
                points.append((vx, hy))
            }
        }
    }
    return points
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

    /// Registers a polyline as one footprint per segment, buffered by
    /// `halfWidth` past the center line.
    mutating func register(polyline: [(CGFloat, CGFloat)], halfWidth: CGFloat, tag: Tag) {
        for (start, end) in zip(polyline, polyline.dropFirst()) {
            let rect = CGRect(
                x: min(start.0, end.0) - halfWidth,
                y: min(start.1, end.1) - halfWidth,
                width: abs(end.0 - start.0) + halfWidth * 2,
                height: abs(end.1 - start.1) + halfWidth * 2
            )
            register(rect: rect, tag: tag)
        }
    }

    /// Point query: true when any footprint whose tag appears in `clearances`
    /// lies within (its own bounds + that tag's clearance) of the point.
    func isBlocked(point: (CGFloat, CGFloat), clearances: [Tag: CGFloat]) -> Bool {
        let clearances = TagTable(clearances)
        for footprint in footprints {
            guard let clearance = clearances[footprint.tag] else { continue }
            if footprint.rect.insetBy(dx: -clearance, dy: -clearance).contains(CGPoint(x: point.0, y: point.1)) {
                return true
            }
        }
        for polygon in polygons {
            guard let clearance = clearances[polygon.tag] else { continue }
            if polygon.isWithin(clearance, of: CGPoint(x: point.0, y: point.1)) { return true }
        }
        return false
    }

    func isClear(point: (CGFloat, CGFloat), clearances: [Tag: CGFloat]) -> Bool {
        !isBlocked(point: point, clearances: clearances)
    }

    /// Rect query: false when any footprint whose tag appears in
    /// `clearances`, grown by that tag's clearance, overlaps `rect`.
    func isClear(rect: CGRect, clearances: [Tag: CGFloat]) -> Bool {
        let clearances = TagTable(clearances)
        for footprint in footprints {
            guard let clearance = clearances[footprint.tag] else { continue }
            if footprint.rect.insetBy(dx: -clearance, dy: -clearance).intersects(rect) { return false }
        }
        for polygon in polygons {
            guard let clearance = clearances[polygon.tag] else { continue }
            if polygon.intersects(rect: rect.insetBy(dx: -clearance, dy: -clearance)) { return false }
        }
        return true
    }

    /// Rect query for bulk placements (tents, structures, activities).
    func isClear(rect: CGRect, blockedBy tags: Set<Tag>) -> Bool {
        let tags = TagTable(tags)
        for footprint in footprints where tags[footprint.tag] != nil {
            if footprint.rect.intersects(rect) { return false }
        }
        for polygon in polygons where tags[polygon.tag] != nil {
            if polygon.intersects(rect: rect) { return false }
        }
        return true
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
        let clearances = TagTable(clearances)
        for footprint in footprints {
            guard let clearance = clearances[footprint.tag] else { continue }
            if citySegmentIntersects(a, b, footprint.rect.insetBy(dx: -clearance, dy: -clearance)) { return false }
        }
        for polygon in polygons {
            guard let clearance = clearances[polygon.tag] else { continue }
            if polygon.intersects(segmentFrom: a, to: b, clearance: clearance) { return false }
        }
        return true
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

    /// Courtyards are on a podium, not on the grass at street grade. Keep
    /// rain off the fountain itself, buildings, and other solid fixtures.
    func plazaPuddles(scape: CityScape) -> [CityRoadNetwork.Puddle] {
        let blockers: Set<Tag> = [.building, .shop, .prop, .fixture, .tree, .activity]
        let radius: CGFloat = 0.50
        return scape.plazas.flatMap { plaza -> [CityRoadNetwork.Puddle] in
            let reach = CityPlaza.fountainRadius + radius + 0.2
            return [CGPoint(x: reach, y: 0), CGPoint(x: -reach, y: 0), CGPoint(x: 0, y: reach), CGPoint(x: 0, y: -reach)]
                .compactMap { d in
                    let center = CGPoint(x: plaza.x + d.x, y: plaza.y + d.y)
                    let inset = radius + 0.08
                    let rect = CGRect(x: center.x - inset, y: center.y - inset, width: inset * 2, height: inset * 2)
                    guard isClear(rect: rect, blockedBy: blockers), scape.plots.contains(where: {
                        !$0.isCivic && CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.d).contains(rect)
                    }) else { return nil }
                    return CityRoadNetwork.Puddle(center: center, radius: radius, z: CityScale.plotSlabHeight)
                }
        }
    }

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
        for lamp in scape.lamps {
            register(center: lamp, half: 0.3, tag: .lamp)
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

        init(x: CGFloat, y: CGFloat, z: CGFloat, angleStep: Int, kind: Kind) {
            self.x = x
            self.y = y
            self.z = z
            self.angleStep = angleStep & 15
            self.kind = kind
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
        var approachDirection: CGVector { CGVector(dx: -armDirection.dy, dy: armDirection.dx) }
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

    typealias ParkedCar = CityVehicle

    /// Leisure vignette per plot id (picnic, kite, dog walk, ...).
    var activities: [String: CityWorldDirector.ActivityScene] = [:]
    let props: [Prop]
    let parkedCars: [ParkedCar]
    /// Separate stable fill ranks for lot stalls and curb bays.
    var parkedCarFillRanks: [Double] = []

    func showsParkedCar(at index: Int, fill: Double) -> Bool {
        parkedCarFillRanks[index] <= fill
    }

    /// Distinct parking assignments, nearest available lot stalls first.
    let commuteSpots: [String: [CityParkingSpot]]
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
}

/// Curb furniture stays off the through sidewalk. Every pickup uses the
/// shared right-hand offset, with its full sweep on the frontage's asphalt.
struct CityTelemetryFrontage: Equatable, Sendable {
    struct Pickup: Equatable, Sendable {
        let stop: CGPoint
        let heading: CGVector
        let approach: CGFloat
    }

    let staging: CityWorldAnchor
    let worker: CityWorldAnchor
    let workerRun: CGFloat
    let stanchions: CityWorldAnchor?
    let tangent: CGVector
    let pickup: Pickup?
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
        let curb: CGPoint, roadCenter: CGPoint
        let half: CGFloat, nx: CGFloat, ny: CGFloat
        if civic {
            // Floating civic slabs have no drivable curb. Use their visible
            // apron, testing the same hall and silo footprints as the island.
            curb = CGPoint(x: plot.x + plot.w / 2, y: plot.y + plot.d)
            roadCenter = curb
            half = 0
            nx = 0
            ny = -1
        } else if let front {
            half = front.half
            roadCenter = CGPoint(x: plot.x + plot.w / 2, y: front.a.y)
            curb = CGPoint(x: roadCenter.x, y: roadCenter.y - half)
            nx = 0
            ny = -1
        } else {
            // Entry paths resolve against the actual street network.
            guard let path = scape.entryPath(for: plot.id), path.count >= 2, let end = path.last else { return nil }
            curb = CGPoint(x: end.0, y: end.1)
            let road = path[path.count - 2]
            roadCenter = CGPoint(x: road.0, y: road.1)
            half = hypot(curb.x - roadCenter.x, curb.y - roadCenter.y)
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
        let roadNetwork = scape.roadNetwork
        let street = civic ? nil : front ?? roadNetwork.segments.first {
            $0.layer == .city && abs($0.half - half) < 0.001 && ($0.isHorizontal ? ny != 0 : $0.isVertical && nx != 0)
                && cityPointSegmentDistance(roadCenter, $0.a, $0.b) < 0.001
        }
        func pickup(at distance: CGFloat) -> CityTelemetryFrontage.Pickup? {
            let style = CityScale.Vehicle.serviceTruck
            guard let street else { return nil }
            let lane = CityRoadNetwork.rightLaneOffset(half: half, marking: street.marking)
            guard lane > 0, street.marking != .boulevard
                || lane > style.width / 2 + CityRoadNetwork.boulevardPaintHalfWidth else { return nil }
            let stop = CGPoint(x: roadCenter.x + distance * tangent.dx + lane * nx,
                               y: roadCenter.y + distance * tangent.dy + lane * ny)
            let stopBounds = CityActorFootprints.roadVehicleBounds(center: stop, heading: tangent, style: style)
            for approach: CGFloat in [2.6, 1.5, 0.8] {
                let sweep = stopBounds.insetBy(dx: -abs(tangent.dx) * approach, dy: -abs(tangent.dy) * approach)
                guard roadNetwork.asphaltRect(for: street).contains(sweep),
                      !roadNetwork.crosswalks.contains(where: { $0.band.intersects(sweep) }),
                      occupancy.isClear(rect: sweep, clearances: CityOccupancy.parkedCarBlockers) else { continue }
                return .init(stop: stop, heading: tangent, approach: approach)
            }
            return nil
        }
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
            let pickup = pickup(at: distance)
            for inset: CGFloat in [0.94, 1.44, 2.05] {
                let across = setback + inset
                guard let staging = site(along: distance, across: across, radius: 0.49) else { continue }
                let sign: CGFloat = distance < 0 ? -1 : 1
                let workerDistance = distance - sign * 0.98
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
                let site = CityTelemetryFrontage(staging: staging, worker: worker, workerRun: workerRun,
                                                 stanchions: stanchions, tangent: tangent, pickup: pickup)
                if pickup != nil, stanchions != nil { return site }
                if firstClear == nil || (pickup != nil && firstClear?.pickup == nil)
                    || (stanchions != nil && firstClear?.pickup == nil && firstClear?.stanchions == nil) {
                    firstClear = site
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
    static func surfaceZ(of rect: CGRect, scape: CityScape, occupancy: CityOccupancy) -> CGFloat? {
        var nearSlab = false
        for footprint in occupancy.footprints {
            switch footprint.tag {
            case .road, .avenue, .parkingLot, .parkingDriveway:
                if footprint.rect.insetBy(dx: -roadClearance, dy: -roadClearance).intersects(rect) { return nil }
            case .bridge:
                if footprint.rect.insetBy(dx: -slabClearance, dy: -slabClearance).intersects(rect) { return nil }
            case .plot:
                if !nearSlab, footprint.rect.insetBy(dx: -slabClearance, dy: -slabClearance).intersects(rect) {
                    nearSlab = true
                }
            default:
                break
            }
        }
        for polygon in occupancy.polygons where polygon.tag == .river || polygon.tag == .road || polygon.tag == .avenue {
            if polygon.intersects(rect: rect.insetBy(dx: -slabClearance, dy: -slabClearance)) { return nil }
        }
        guard nearSlab else { return 0 }
        for plot in scape.plots where !plot.isCivic {
            let inner = CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d)
                .insetBy(dx: slabEdgeInset, dy: slabEdgeInset)
            if inner.contains(rect) { return slabZ }
        }
        return nil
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
        dressing: [CGRect]
    ) -> CityPlacementPlan.Prop? {
        let buildingGap = CityOccupancy.propBlockers[.building] ?? 0
        for candidate in candidates {
            let probe = CityPlacementPlan.Prop(x: candidate.x, y: candidate.y, z: 0, angleStep: candidate.angleStep, kind: kind)
            let rect = probe.rotatedFootprintRect
            guard occupancy.isClear(rect: rect, clearances: CityOccupancy.propBlockers),
                  !dressing.contains(where: { $0.insetBy(dx: -buildingGap, dy: -buildingGap).intersects(rect) }),
                  let z = surfaceZ(of: rect, scape: scape, occupancy: occupancy)
            else { continue }
            return CityPlacementPlan.Prop(x: candidate.x, y: candidate.y, z: z, angleStep: candidate.angleStep, kind: kind)
        }
        return nil
    }

    /// Ports the former render-time placement loops, replacing their
    /// hand-rolled keepouts with occupancy queries. Props resolve first and
    /// register, so parked cars yield to them; both yield to everything the
    /// scape registered. Draw-time culling/occlusion stays in the renderer.
    /// `undressedStreets` are local-street indices the ground painter leaves
    /// unpainted; they get no benches, planters or hydrants.
    static func resolve(
        scape: CityScape,
        occupancy: inout CityOccupancy,
        groundBounds: CGRect? = nil,
        undressedStreets: Set<Int> = []
    ) -> CityPlacementPlan {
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
        func place(_ candidates: [(x: CGFloat, y: CGFloat, angleStep: Int)], kind: CityPlacementPlan.Prop.Kind) -> Bool {
            guard let prop = firstFit(candidates, kind: kind, scape: scape, occupancy: occupancy, dressing: dressing) else {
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
        where street.count > 1 && !undressedStreets.contains(streetIndex) {
            let roadHalfWidth = scape.localStreetHalfWidth(streetIndex)
            var distanceToNext: CGFloat = 3.5
            var slot = 0
            for (start, end) in zip(street, street.dropFirst()) {
                let dx = end.0 - start.0, dy = end.1 - start.1
                let length = hypot(dx, dy)
                guard length > 0 else { continue }
                let nx = -dy / length, ny = dx / length
                var travelled: CGFloat = 0
                while travelled + distanceToNext <= length {
                    travelled += distanceToNext
                    distanceToNext = 3.5
                    let progress = travelled / length
                    let seed = cityStableByteHash("street-prop-\(streetIndex)-\(slot)") & Int.max
                    slot += 1
                    let side: CGFloat = seed % 2 == 0 ? 1 : -1
                    let kind: CityPlacementPlan.Prop.Kind = slot % 2 == 1 ? .bench : .planter(seed: seed)
                    let halfDepth = kind.extent.halfDepth
                    let center = (start.0 + dx * progress, start.1 + dy * progress)
                    var candidates: [(x: CGFloat, y: CGFloat, angleStep: Int)] = []
                    for sign in [side, -side] {
                        let rear = CGVector(dx: nx * sign, dy: ny * sign)
                        let angle = kind == .bench ? CityPlacementPlan.Prop.angleStep(rear: rear) : 0
                        for step in 0..<14 {
                            let offset = roadHalfWidth + furnitureSetback + halfDepth + 0.02 + CGFloat(step) * 0.1
                            candidates.append((center.0 + rear.dx * offset, center.1 + rear.dy * offset, angle))
                        }
                    }
                    _ = place(candidates, kind: kind)
                }
                distanceToNext -= length - travelled
            }
        }

        // Hydrants: sparse, and only ever near intersection corners, stepping
        // out along the corner diagonal (far-from-camera side first) until
        // the base stands clear of the asphalt and any podium wall.
        for (streetIndex, street) in scape.localStreets.enumerated() where !undressedStreets.contains(streetIndex) {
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
                _ = place(candidates, kind: .hydrant)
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
        func takeSpot(for plot: CityPlot, preferLot: Bool = true) -> CityParkingSpot? {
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
            while let index = preferLot ? nearest(lots) ?? nearest(bays) : nearest(bays) ?? nearest(lots) {
                free[index] = false
                let spot = candidates[index]
                guard occupancy.isClear(rect: spot.footprint, clearances: CityOccupancy.parkedCarBlockers) else { continue }
                if spot.target == .bay { occupiedBays.append(spot) }
                return spot
            }
            return nil
        }
        var parkedCars: [CityPlacementPlan.ParkedCar] = []
        var lotCars: [Int] = [], curbCars: [Int] = []
        for plot in scape.plots where !plot.isCivic {
            let count = (cityStableByteHash(plot.id) & Int.max) % 3
            for index in 0..<count {
                guard let spot = takeSpot(for: plot, preferLot: index == 0) else { break }
                let hash = cityStableByteHash("\(plot.id)-parked-\(index)") & Int.max
                let car = CityVehicleSystem.parked(plotID: plot.id, x: spot.center.x, y: spot.center.y, hash: hash, heading: spot.heading)
                occupancy.register(rect: car.groundFootprint, tag: .parkedCar)
                if spot.target == .bay { curbCars.append(parkedCars.count) }
                else { lotCars.append(parkedCars.count) }
                parkedCars.append(car)
            }
        }
        var parkedCarFillRanks = [Double](repeating: 0, count: parkedCars.count)
        for group in [lotCars, curbCars] {
            let ranked = group.sorted { parkedCars[$0].roadStyleHash < parkedCars[$1].roadStyleHash }
            for (rank, index) in ranked.enumerated() {
                parkedCarFillRanks[index] = (Double(rank) + 0.5) / Double(ranked.count)
            }
        }

        // Give every GPU plot a first berth before reserving additional job
        // slots. Reserve the largest car so workload changes cannot grow a
        // vehicle into an adjacent stall or walker.
        let gpuPlots = scape.plots.filter { !$0.isCivic }
        var commuteSpots: [String: [CityParkingSpot]] = [:]
        allocation: for _ in 0..<14 where !gpuPlots.isEmpty {
            for plot in gpuPlots {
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
            parkedCars: parkedCars,
            parkedCarFillRanks: parkedCarFillRanks,
            commuteSpots: commuteSpots,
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
                && !walks.contains { segment($0.0, $0.1, intersects: reach) }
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
                var offsets: [(along: CGFloat, across: CGFloat)] = []
                for along in stride(from: 0.28 as CGFloat, through: 3.0, by: 0.08) {
                    for across in stride(from: 0.28 as CGFloat, through: 1.2, by: 0.08) {
                        offsets.append((along, across))
                    }
                }
                offsets.sort { abs($0.along - 0.5) + abs($0.across - 0.5) < abs($1.along - 0.5) + abs($1.across - 0.5) }
                let candidates = [approach.farRightCorner(of: center)]
                    + offsets.map { corner(approach.crossHalf + $0.along, approach.roadHalf + $0.across) }
                    + offsets.map { corner(-approach.crossHalf - $0.along, approach.roadHalf + $0.across) }
                let half = CityPlacementPlan.TrafficSignalPost.footHalf
                // The head hangs over the middle of the right-hand half-lane,
                // and only where that lane is asphalt: the far corner of a
                // T-junction's stem looks out over grass, so the stem's mast
                // falls back to the near corner.
                let laneMid = (0.08 + approach.roadHalf - 0.1) / 2
                var placed: CityPlacementPlan.TrafficSignalPost?
                for spot in candidates where fits(spot, half: half) {
                    let reach = (spot.x - center.x) * r.dx + (spot.y - center.y) * r.dy - laneMid
                    let armTexels = 2 * Int((reach * CityScale.groundTexelsPerWorldUnit / 2).rounded())
                    let post = CityPlacementPlan.TrafficSignalPost(
                        approach: index, position: spot, armDirection: CGVector(dx: -r.dx, dy: -r.dy),
                        armLength: CityScale.world(armTexels)
                    )
                    if asphalt.contains(where: { $0.contains(post.headPoint) }) {
                        placed = post
                        break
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
            let curb = approach.roadHalf + CityRoadNetwork.sidewalkWidth(forHalf: approach.roadHalf) * 0.5
            // Beside the bar first; then the nearest open sidewalk around it,
            // back along the block or forward onto the corner past the zebra.
            var offsets: [(back: CGFloat, across: CGFloat)] = []
            for back in stride(from: -1.6 as CGFloat, through: 1.6, by: 0.1) {
                for across in [0.26, 0.3, 0.36, 0.42, 0.5, 0.6, 0.72, 0.86, 1.0] as [CGFloat] {
                    offsets.append((back, approach.roadHalf + across - curb))
                }
            }
            offsets.sort { abs($0.back) + abs($0.across) < abs($1.back) + abs($1.across) }
            var candidates = [preferred]
            for offset in offsets {
                candidates.append(CGPoint(x: preferred.x - d.dx * offset.back + r.dx * offset.across,
                                          y: preferred.y - d.dy * offset.back + r.dy * offset.across))
            }
            let half = CityPlacementPlan.StopSignPost.footHalf
            guard let spot = candidates.first(where: { fits($0, half: half) }) else { continue }
            let post = CityPlacementPlan.StopSignPost(approach: index, position: spot,
                                                      facing: CGVector(dx: -d.dx, dy: -d.dy))
            occupancy.register(rect: post.footprint, tag: .lamp)
            stops.append(post)
        }
        return (signals, stops)
    }

    private static func segment(_ a: CGPoint, _ b: CGPoint, intersects rect: CGRect) -> Bool {
        if rect.contains(a) || rect.contains(b) { return true }
        let steps = max(2, Int((hypot(b.x - a.x, b.y - a.y) / 0.04).rounded(.up)))
        return (1..<steps).contains { step in
            let t = CGFloat(step) / CGFloat(steps)
            return rect.contains(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
        }
    }
}
