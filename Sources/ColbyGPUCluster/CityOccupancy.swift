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
        case road, entryPath, avenue, river, bridge
        case plot, plotCore, building, shop, tree
        case lamp, intersection, lotCorner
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
        /// Band a GPU plot keeps for curb cars; props stay out of it.
        case curbLane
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
        for footprint in footprints where tags.contains(footprint.tag) {
            if footprint.rect.intersects(rect) { return false }
        }
        for polygon in polygons where tags.contains(polygon.tag) {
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
        .road: 0.2, .entryPath: 0.2, .avenue: 0.3, .river: 0.25, .bridge: 0.25,
        .building: 0.15, .shop: 0.3, .tree: 0.25, .woodland: 0.25,
        .lamp: 0.3, .intersection: 0.3, .lotCorner: 0.2,
        .campground: 0.2, .campClearing: 0.2, .terrain: 0.5, .prop: 0.4, .parkedCar: 0.4,
        .activity: 0.3, .fixture: 0.25, .curbLane: 0.05,
    ]

    /// Center clearances for curb seats. The whole vehicle must also clear
    /// the actual obstacles, including roads crossing the lane.
    static let parkedCarBlockers: [Tag: CGFloat] = [
        .building: 0.8, .shop: 1.1, .tree: 0.8, .woodland: 0.8,
        .lamp: 0.9, .intersection: 1.5, .lotCorner: 1.3,
        .campground: 0.2, .campClearing: 0.2, .terrain: 0.5, .prop: 0.9, .parkedCar: 0.5,
        .activity: 0.9,
    ]

    /// Registers everything derivable from the scape alone. Campground
    /// clearings are registered by `CitySceneStaticPaths` (it owns that list)
    /// before placement resolution runs.
    init(scape: CityScape) {
        self.init()
        for (index, street) in scape.localStreets.enumerated() {
            register(polyline: street, halfWidth: scape.localStreetHalfWidth(index), tag: .road)
        }
        register(polyline: scape.avenue, halfWidth: 3.0, tag: .avenue)
        for road in scape.arterials {
            register(polyline: road.points, halfWidth: road.halfWidth, tag: road.occupancyTag)
        }
        register(polygon: scape.river, tag: .river)
        for plot in scape.plots {
            if let entry = scape.entryPath(for: plot.id) {
                register(polyline: entry, halfWidth: 1.5, tag: .entryPath)
            }
            let slab = CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d)
            // Civic plots float over the works chasm, which opens past the slab.
            register(rect: plot.isCivic ? slab.insetBy(dx: -4.5, dy: -4.5) : slab, tag: .plot)
            register(rect: slab.insetBy(dx: 0.8, dy: 0.8), tag: .plotCore)
            if !plot.isCivic {
                register(rect: CityPlacementResolver.curbLaneRect(for: plot), tag: .curbLane)
                register(rect: CityVehicleSystem.curbAccessRect(for: plot), tag: .curbLane)
            }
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
        let deck = scape.bridgeDeck
        register(
            rect: CGRect(
                x: deck.min.0, y: deck.min.1,
                width: deck.max.0 - deck.min.0, height: deck.max.1 - deck.min.1
            ),
            tag: .bridge
        )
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

    typealias ParkedCar = CityVehicle

    /// Leisure vignette per plot id (picnic, kite, dog walk, ...).
    var activities: [String: CityWhimsy.ActivityScene] = [:]
    let props: [Prop]
    let parkedCars: [ParkedCar]
    /// Curb-lane seats for parked commute cars, nearest the lot corner first.
    let commuteSpots: [String: [CGPoint]]
    /// Ground spots for the CPU queue crowd by the works gate, nearest the
    /// gate first: open sidewalk/plaza only, never asphalt, slab or furniture.
    var cpuQueueSlots: [CGPoint] = []
    /// Occupancy-validated commuter-lane stops for queued cars.
    var queueAnchors: [CGPoint] = []
}

enum CityPlacementResolver {
    /// Curb lane: parked cars sit this far inside a plot's street-facing edge.
    static let curbLaneInset: CGFloat = 0.8
    /// The longest and widest model covers any future commuter assigned a seat.
    private static let curbSeatVehicle = CityScale.Vehicle.serviceTruck
    private static let commuteSeatPitch = curbSeatVehicle.length + 0.4
    static let curbFootprintBlockers = Set(CityOccupancy.parkedCarBlockers.keys)
        .union([.road, .entryPath, .avenue, .fixture])
    /// Height of a GPU plot podium top, where slab props stand.
    static let slabZ: CGFloat = CityWhimsy.plotSlabHeight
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
        let seatAxis = shop.facingX ? CGPoint(x: 0.7, y: 0) : CGPoint(x: 0, y: 0.7)
        let table = CGPoint(x: shop.x + outward.x, y: shop.y + outward.y)
        return (table, [-1, 1].map { CGPoint(x: table.x + seatAxis.x * $0, y: table.y + seatAxis.y * $0) })
    }

    static let cafeTableHalf: CGFloat = 0.3
    static let cafePatronHalf: CGFloat = 0.2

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

    /// What a CPU-queue waiter's standing spot must clear.
    static let queueWaiterBlockers: [CityOccupancy.Tag: CGFloat] = [
        .road: 0.15, .avenue: 0.2, .entryPath: 0.15, .intersection: 0.1, .river: 0.3, .bridge: 0.3,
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

    static func commuteSeatFootprint(at center: CGPoint) -> CGRect {
        CityActorFootprints.roadVehicleBounds(center: center, heading: CGVector(dx: -1, dy: 0), style: curbSeatVehicle)
    }

    /// Every spot a curb car may take on a plot: the band along the
    /// street-facing (y + d) edge between the outermost car seats.
    static func curbLaneRect(for plot: CityPlot) -> CGRect {
        let depth = curbSeatVehicle.width
        return CGRect(x: plot.x + 0.35, y: plot.y + plot.d - curbLaneInset - depth / 2, width: plot.w - 0.7, height: depth)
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
            case .road, .avenue, .entryPath:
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
        for polygon in occupancy.polygons where polygon.tag == .river {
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

    /// Keep the authored center clearances and ensure the body itself does
    /// not nose into a blocker or the asphalt crossing the curb lane.
    private static func isClearForCurbCar(_ footprint: CGRect, in occupancy: CityOccupancy) -> Bool {
        let gap = CityOccupancy.propBlockers[.parkedCar] ?? 0
        return occupancy.isClear(point: (footprint.midX, footprint.midY), clearances: CityOccupancy.parkedCarBlockers)
            && occupancy.isClear(rect: footprint.insetBy(dx: -gap, dy: -gap), blockedBy: [.prop])
            && occupancy.isClear(rect: footprint, blockedBy: curbFootprintBlockers)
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
        // Activities claim their ground first, so every prop and car placed
        // below yields to the picnic blanket, kite flyer or dog-walk orbit.
        var activities: [String: CityWhimsy.ActivityScene] = [:]
        for plot in scape.plots where !plot.isCivic {
            guard let scene = CityWhimsy.activityScene(
                for: plot,
                occupancy: occupancy,
                groundBounds: groundBounds
            ) else { continue }
            occupancy.register(rect: scene.footprint, tag: .activity)
            activities[plot.id] = scene
        }

        let dressing = occupancy.footprints.filter { $0.tag == .building }.flatMap { buildingDressing($0.rect) }
        var props: [CityPlacementPlan.Prop] = []
        func place(_ candidates: [(x: CGFloat, y: CGFloat, angleStep: Int)], kind: CityPlacementPlan.Prop.Kind) -> Bool {
            guard let prop = firstFit(candidates, kind: kind, scape: scape, occupancy: occupancy, dressing: dressing) else {
                return false
            }
            occupancy.register(rect: prop.rotatedFootprintRect, tag: .prop)
            props.append(prop)
            return true
        }

        // Corner planters dress each GPU podium: the front pair stands just
        // behind the curb lane, the back pair in the far corners. A corner
        // taken by a building or the entry drive slides inward along its
        // edge until the planter clears it.
        let planterExtent = CityPlacementPlan.Prop.Extent.planter
        for plot in scape.plots where !plot.isCivic {
            let inset = slabEdgeInset + planterExtent.halfWidth + 0.02
            let frontY = curbLaneRect(for: plot).minY - (CityOccupancy.propBlockers[.curbLane] ?? 0) - planterExtent.halfDepth - 0.02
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

        // Curb-parked cars along each plot's street-facing (y + d) edge:
        // 0-2 by plot hash, tucked 0.8 off the curb line, desaturated at draw
        // time. Cars yield to props because props registered first.
        var parkedCars: [CityPlacementPlan.ParkedCar] = []
        for plot in scape.plots {
            let plotHash = cityStableByteHash(plot.id) & Int.max
            let count = plotHash % 3
            guard count > 0 else { continue }
            let curbY = plot.y + plot.d - curbLaneInset
            let midX = plot.x + plot.w / 2
            for index in 0..<count {
                let pitch = curbSeatVehicle.length + 0.65
                let cx = midX + (CGFloat(index) - CGFloat(count - 1) / 2) * pitch
                guard cx >= plot.x + 1.35, cx <= plot.x + plot.w - 1.35 else { continue }
                let hash = cityStableByteHash("\(plot.id)-parked-\(index)") & Int.max
                let car = CityVehicleSystem.parked(plotID: plot.id, x: cx, y: curbY, hash: hash)
                let footprint = car.groundFootprint
                guard isClearForCurbCar(footprint, in: occupancy) else { continue }
                occupancy.register(rect: footprint, tag: .parkedCar)
                parkedCars.append(car)
            }
        }

        // Commute cars park in the same curb lane as the static parked cars:
        // nose-to-tail along the street-facing (y + d) rim, starting at the
        // lot-corner end where the entry path arrives and stepping back
        // along x. Seats register as parked cars so they never stack on a
        // static car, an activity, or each other.
        var commuteSpots: [String: [CGPoint]] = [:]
        for plot in scape.plots where !plot.isCivic {
            let curbY = plot.y + plot.d - curbLaneInset
            var seats: [CGPoint] = []
            var cx = plot.x + plot.w - 1.35
            while cx >= plot.x + 1.35, seats.count < 14 {
                let center = CGPoint(x: cx, y: curbY)
                let footprint = commuteSeatFootprint(at: center)
                if isClearForCurbCar(footprint, in: occupancy) {
                    occupancy.register(rect: footprint, tag: .parkedCar)
                    seats.append(center)
                    cx -= commuteSeatPitch
                } else {
                    // A blocker needn't consume a full berth. Search the
                    // residual curb instead of stranding a car on the road.
                    cx -= CityScale.world(9)
                }
            }
            if !seats.isEmpty {
                commuteSpots[plot.id] = seats
            }
        }

        return CityPlacementPlan(
            activities: activities,
            props: props,
            parkedCars: parkedCars,
            commuteSpots: commuteSpots,
            cpuQueueSlots: scape.worksGate.map { cpuQueueSlots(gate: $0, occupancy: occupancy) } ?? [],
            queueAnchors: CityVehicleSystem.validatedQueueAnchors(occupancy: occupancy)
        )
    }
}
