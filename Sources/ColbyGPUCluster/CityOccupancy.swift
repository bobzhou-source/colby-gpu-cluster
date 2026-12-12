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

/// Street endpoints, corners, and axis crossings — the spots curb parking
/// and sidewalk props must yield to.
func cityStreetIntersectionPoints(scape: CityScape) -> [(CGFloat, CGFloat)] {
    var points: [(CGFloat, CGFloat)] = []
    var segments: [((CGFloat, CGFloat), (CGFloat, CGFloat))] = []
    for street in scape.localStreets {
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
        case campground, terrain, prop, parkedCar, activity
        /// Band a GPU plot keeps for curb cars; props stay out of it.
        case curbLane
    }

    struct Footprint: Sendable, Equatable {
        let rect: CGRect
        let tag: Tag
    }

    private(set) var footprints: [Footprint] = []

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
        return true
    }

    /// Rect query for future bulk placements (tents, structures).
    func isClear(rect: CGRect, blockedBy tags: Set<Tag>) -> Bool {
        for footprint in footprints where tags.contains(footprint.tag) {
            if footprint.rect.intersects(rect) { return false }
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
        .building: 0.15, .shop: 0.3, .tree: 0.25,
        .lamp: 0.3, .intersection: 0.3, .lotCorner: 0.2,
        .campground: 0.2, .terrain: 0.5, .prop: 0.4, .parkedCar: 0.4,
        .activity: 0.3, .curbLane: 0.05,
    ]

    /// What a curb-parked car must clear. Roads and plot cores are absent by
    /// design: the curb lane sits between the plot apron and the asphalt.
    static let parkedCarBlockers: [Tag: CGFloat] = [
        .building: 0.8, .shop: 1.1, .tree: 0.8,
        .lamp: 0.9, .intersection: 1.5, .lotCorner: 1.3,
        .campground: 0.2, .terrain: 0.5, .prop: 0.9, .parkedCar: 0.5,
        .activity: 0.9,
    ]

    /// Registers everything derivable from the scape alone. Campground
    /// clearings are registered by `CitySceneStaticPaths` (it owns that list)
    /// before placement resolution runs.
    init(scape: CityScape) {
        self.init()
        for street in scape.localStreets {
            register(polyline: street, halfWidth: 0.5, tag: .road)
        }
        register(polyline: scape.avenue, halfWidth: 3.0, tag: .avenue)
        register(polyline: scape.river, halfWidth: 10, tag: .river)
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
}

enum CityPlacementResolver {
    /// Curb lane: parked cars sit this far inside a plot's street-facing edge.
    static let curbLaneInset: CGFloat = 0.8
    /// Nose-to-tail spacing between commute seats along the curb lane.
    static let commuteSeatPitch: CGFloat = 2.2
    /// Height of a GPU plot podium top, where slab props stand.
    static let slabZ: CGFloat = CityWhimsy.plotSlabHeight
    /// A slab prop keeps its whole footprint this far inside the podium wall.
    static let slabEdgeInset: CGFloat = 0.35
    /// A ground prop keeps this far off asphalt...
    static let roadClearance: CGFloat = 0.20
    /// ...and this far off every podium wall.
    static let slabClearance: CGFloat = 0.25

    /// Ground rect of a car parked nose-to-tail along x in the curb lane.
    static func curbCarFootprint(x: CGFloat, y: CGFloat) -> CGRect {
        CGRect(x: x - 1.0, y: y - 0.35, width: 2.0, height: 0.7)
    }

    /// Every spot a curb car may take on a plot: the band along the
    /// street-facing (y + d) edge between the outermost car seats.
    static func curbLaneRect(for plot: CityPlot) -> CGRect {
        CGRect(x: plot.x + 0.35, y: plot.y + plot.d - curbLaneInset - 0.35, width: plot.w - 0.7, height: 0.7)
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
            case .river, .bridge:
                if footprint.rect.insetBy(dx: -slabClearance, dy: -slabClearance).intersects(rect) { return nil }
            case .plot:
                if !nearSlab, footprint.rect.insetBy(dx: -slabClearance, dy: -slabClearance).intersects(rect) {
                    nearSlab = true
                }
            default:
                break
            }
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

    /// A curb car keeps the props' parked-car clearance from its whole
    /// body, not just its centre, and never noses onto a road strip that
    /// crosses its curb lane (entry paths run down plot edges).
    private static func isClearOfPropsAndAsphalt(_ footprint: CGRect, in occupancy: CityOccupancy) -> Bool {
        let gap = CityOccupancy.propBlockers[.parkedCar] ?? 0
        return occupancy.isClear(rect: footprint.insetBy(dx: -gap, dy: -gap), blockedBy: [.prop])
            && occupancy.isClear(rect: footprint, blockedBy: [.road, .entryPath, .avenue])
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
        let roadHalfWidth: CGFloat = 0.5
        for (streetIndex, street) in scape.localStreets.enumerated()
        where street.count > 1 && !undressedStreets.contains(streetIndex) {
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
                            let offset = roadHalfWidth + roadClearance + halfDepth + 0.02 + CGFloat(step) * 0.1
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
                let cx = midX + (CGFloat(index) - CGFloat(count - 1) / 2) * 2.5
                guard cx >= plot.x + 1.35, cx <= plot.x + plot.w - 1.35 else { continue }
                guard occupancy.isClear(point: (cx, curbY), clearances: CityOccupancy.parkedCarBlockers),
                      isClearOfPropsAndAsphalt(curbCarFootprint(x: cx, y: curbY), in: occupancy)
                else { continue }
                let hash = cityStableByteHash("\(plot.id)-parked-\(index)") & Int.max
                occupancy.register(rect: curbCarFootprint(x: cx, y: curbY), tag: .parkedCar)
                parkedCars.append(CityVehicleSystem.parked(plotID: plot.id, x: cx, y: curbY, hash: hash))
            }
        }

        // Commute cars park in the same curb lane as the static parked cars:
        // nose-to-tail along the street-facing (y + d) rim, starting at the
        // lot-corner end where the entry path arrives and stepping back
        // along x. Seats register as parked cars so they never stack on a
        // static car, an activity, or each other.
        var commuteSpots: [String: [CGPoint]] = [:]
        for plot in scape.plots {
            let curbY = plot.y + plot.d - curbLaneInset
            var seats: [CGPoint] = []
            var cx = plot.x + plot.w - 1.35
            while cx >= plot.x + 1.35, seats.count < 14 {
                defer { cx -= commuteSeatPitch }
                let footprint = curbCarFootprint(x: cx, y: curbY)
                guard occupancy.isClear(rect: footprint, blockedBy: [.building, .activity, .parkedCar]),
                      occupancy.isClear(point: (cx, curbY), clearances: CityOccupancy.parkedCarBlockers),
                      isClearOfPropsAndAsphalt(footprint, in: occupancy)
                else { continue }
                occupancy.register(rect: footprint, tag: .parkedCar)
                seats.append(CGPoint(x: cx, y: curbY))
            }
            if !seats.isEmpty {
                commuteSpots[plot.id] = seats
            }
        }

        return CityPlacementPlan(
            activities: activities,
            props: props,
            parkedCars: parkedCars,
            commuteSpots: commuteSpots
        )
    }
}
