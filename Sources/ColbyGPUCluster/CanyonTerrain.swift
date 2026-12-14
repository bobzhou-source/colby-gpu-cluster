import CoreGraphics
import SwiftUI

/// Retained lower stratum of the city height field. The channel, shoulders,
/// landing rock and spill impacts are sampled from the same world grid.
struct CanyonTerrain: Sendable {
    static let riverbedZ: CGFloat = -19
    static let waterZ: CGFloat = -17.5
    let rim: CGRect
    let landingSites: [String: LandingSite]
    let opening: Path
    let depthClip: Path
    let paint: CanyonArtwork
    private let columns: Int
    private let rows: Int
    private let stepX: CGFloat
    private let stepY: CGFloat
    private let levels: [Int8]

    init(rim: CGRect, plots: [CityPlot]) {
        self.rim = rim
        var sites: [LandingSite] = []
        var sitesByID: [String: LandingSite] = [:]
        for plot in plots where plot.isCivic {
            let site = LandingSite(plot: plot)
            sites.append(site)
            sitesByID[plot.id] = site
        }
        self.landingSites = sitesByID
        // The footprint is a placement reservation, not a visible rectangular cut.
        // Scale the weathering to the actual clearance of the nearest sweep.
        let sweep = sites.reduce(CGRect.null) { $0.union($1.sweptFootprint) }
        let insetN = max(0, min(2.1, sweep.minY - rim.minY - 0.25))
        let insetS = max(0, min(1.6, rim.maxY - sweep.maxY - 0.25))
        let insetW = max(0, min(2.8, sweep.minX - rim.minX - 0.25))
        let insetE = max(0, min(2.8, rim.maxX - sweep.maxX - 0.25))
        func side(length: CGFloat, inset: CGFloat, phase: CGFloat, _ point: (CGFloat, CGFloat) -> CGPoint) -> [CGPoint] {
            let count = max(2, Int((length / 2.3).rounded()))
            return (0...count).map { i in
                let t = CGFloat(i) / CGFloat(count), along = t * length
                let bank = (0.52 + 0.27 * sin(along * 0.29 + phase) + 0.20 * sin(along * 0.91)) * min(1, 9 * min(t, 1 - t))
                return point(along, inset * bank)
            }
        }
        let north = side(length: rim.width, inset: insetN, phase: 0.3) { CGPoint(x: rim.minX + $0, y: rim.minY + $1) }
        let south = side(length: rim.width, inset: insetS, phase: 3.3) { CGPoint(x: rim.minX + $0, y: rim.maxY - $1) }
        let west = side(length: rim.height, inset: insetW, phase: 1.7) { CGPoint(x: rim.minX + $1, y: rim.minY + $0) }
        let east = side(length: rim.height, inset: insetE, phase: 2.5) { CGPoint(x: rim.maxX - $1, y: rim.minY + $0) }
        var contour = Array(north.dropLast())
        contour.append(contentsOf: east.dropLast())
        contour.append(contentsOf: south.reversed().dropLast())
        contour.append(contentsOf: west.reversed().dropLast())
        let opening = Self.projected(contour, z: 0)
        self.opening = opening
        let skyline = IsoProjection.project(rim.minX, rim.minY, 18).y
        let left = IsoProjection.project(rim.minX, rim.maxY)
        let right = IsoProjection.project(rim.maxX, rim.minY)
        self.depthClip = Path { p in
            p.move(to: CGPoint(x: left.x, y: skyline))
            p.addLine(to: CGPoint(x: right.x, y: skyline))
            for point in east { p.addLine(to: IsoProjection.project(point.x, point.y)) }
            for point in south.dropLast().reversed() { p.addLine(to: IsoProjection.project(point.x, point.y)) }
            p.closeSubpath()
        }

        // Cells are at most 0.85 wu so even the smallest assembly spill has
        // a receiving channel wide enough for all animated sheets and spray.
        let columns = max(1, Int(ceil(rim.width / 0.85))), rows = max(1, Int(ceil(rim.height / 0.85)))
        self.columns = columns
        self.rows = rows
        let dx = rim.width / CGFloat(columns), dy = rim.height / CGFloat(rows)
        self.stepX = dx
        self.stepY = dy
        let field = CityOccupancy.Polygon(points: contour, tag: .terrain)
        var levels = [Int8](repeating: 0, count: columns * rows)
        for j in 0..<rows {
            let y = rim.minY + (CGFloat(j) + 0.5) * dy
            let rowSites = sites.filter { y >= $0.footprint.minY - 1 && y <= $0.footprint.maxY + 2.65 }
            for i in 0..<columns {
                let x = rim.minX + (CGFloat(i) + 0.5) * dx
                let point = CGPoint(x: x, y: y)
                guard field.contains(point) else { continue }
                // Only the outer rim rises above the waterline. Island
                // footprints and spill channels cut cleanly through that rim.
                let fringe = min(x - rim.minX, rim.maxX - x, y - rim.minY, rim.maxY - y)
                let ledge = fringe + 0.91 * sin(y * 0.36 + x * 0.13) + 0.33 * sin(x * 0.86 - y * 0.68)
                let slope = max(0, 1 - ledge / 7.4)
                var z = min(-1.75, Self.riverbedZ + (18 * slope * slope * 2).rounded() * 0.5)
                for site in rowSites where x >= site.footprint.minX - 1 && x <= site.footprint.maxX + 2.65 {
                    if site.receivesSpill(point) {
                        z = Self.riverbedZ
                    } else if site.hasLandingRock(at: point) {
                        z = site.bedrockContactZ
                    } else if site.footprint.contains(point) {
                        z = min(site.bedrockContactZ, z)
                    }
                }
                levels[j * columns + i] = Int8((z * 4).rounded())
            }
        }
        self.levels = levels
        self.paint = CanyonArtwork(rim: rim, opening: opening, north: north, west: west,
                                   columns: columns, rows: rows, dx: dx, dy: dy, levels: levels, sites: sites)
    }

    func bedrockZ(at point: CGPoint) -> CGFloat? {
        guard rim.contains(point) else { return nil }
        let i = min(columns - 1, Int((point.x - rim.minX) / stepX))
        let j = min(rows - 1, Int((point.y - rim.minY) / stepY))
        let z = levels[j * columns + i]
        return z < 0 ? CGFloat(z) / 4 : nil
    }

    func waterSurface(at point: CGPoint) -> CGFloat? {
        guard let bed = bedrockZ(at: point), bed < Self.waterZ else { return nil }
        return Self.waterZ
    }

    private static func projected(_ points: [CGPoint], z: CGFloat) -> Path {
        Path { path in
            path.addLines(points.map { IsoProjection.project($0.x, $0.y, z) })
            path.closeSubpath()
        }
    }

    static func sitePoses(plots: [CityPlot], ruinTiers: [String: RuinTier], terrain: CanyonTerrain? = nil,
                          reclaimed: Set<String> = []) -> [String: SitePose] {
        var poses: [String: SitePose] = [:]
        poses.reserveCapacity(terrain?.landingSites.count ?? 0)
        for plot in plots where plot.isCivic {
            let site = terrain?.landingSites[plot.id] ?? LandingSite(plot: plot)
            poses[plot.id] = site.pose(for: plot, ruin: ruinTiers[plot.id], reclaimed: reclaimed.contains(plot.id))
        }
        return poses
    }

    /// Check both ends of each vertical sweep, including normally dark sites.
    static func auditPlacement(plots: [CityPlot], terrain: CanyonTerrain?) -> Int {
        let civic = plots.filter(\.isCivic)
        guard let terrain else { return civic.count }
        var faults = abs(civic.count - terrain.landingSites.count)
        for (index, plot) in civic.enumerated() {
            guard let site = terrain.landingSites[plot.id] else { faults += 1; continue }
            if !terrain.rim.contains(site.sweptFootprint) || site != LandingSite(plot: plot) { faults += 1 }
            let anchor = site.powerAnchor
            let foot = CGPoint(x: anchor.x, y: anchor.y)
            if terrain.bedrockZ(at: foot) != anchor.z || terrain.bedrockZ(at: site.contactPoint) != site.bedrockContactZ
                || site.bedrockContactZ >= waterZ || site.restingDeckZ <= waterZ { faults += 1 }
            for powered in [false, true] {
                let pose = site.pose(powered: powered)
                let socket = pose.tetherSocket
                if pose.undersideZ < site.bedrockContactZ || (powered ? pose.undersideZ <= anchor.z : pose.undersideZ != anchor.z)
                    || socket.y != site.footprint.maxY || socket.z <= anchor.z || socket.z > pose.deckZ
                    || !site.sweptFootprint.contains(CGPoint(x: socket.x, y: socket.y))
                    || !site.sweptBounds.projectedBounds.contains(pose.islandBox.projectedBounds) { faults += 1 }
                if let fall = pose.waterfall {
                    let end = fall.impact
                    if !powered || terrain.waterSurface(at: CGPoint(x: end.x, y: end.y)) != end.z
                        || !site.sweptFootprint.contains(CGPoint(x: end.x, y: end.y)) || fall.lip.z != pose.deckZ { faults += 1 }
                } else if powered && plot.civicArchetype == .assembly { faults += 1 }
            }
            for other in civic.prefix(index) {
                if let neighbor = terrain.landingSites[other.id], site.sweptFootprint.intersects(neighbor.sweptFootprint) { faults += 1 }
            }
        }
        return faults
    }
}

struct LandingSite: Equatable, Sendable {
    let footprint: CGRect
    let bedrockContactZ: CGFloat
    let floatingDepth: CGFloat
    let powerAnchor: CityWorldAnchor
    let spill: CGPoint?
    var restingDeckZ: CGFloat { bedrockContactZ + CityVoxelProps.settledIslandDepth }
    let activeDeckZ: CGFloat = 3.5
    var contactPoint: CGPoint { CGPoint(x: footprint.minX + footprint.width * 0.70, y: footprint.minY + footprint.height * 0.70) }

    init(plot: CityPlot) {
        footprint = CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d)
        // Keep the supporting rock below water even when a site lifts off.
        bedrockContactZ = -18.5 + CGFloat(cityStableByteHash(plot.id) & 3) * 0.25
        floatingDepth = CityVoxelProps.floatingIslandDepth(for: plot)
        powerAnchor = CityWorldAnchor(x: plot.x + plot.w * 0.57, y: plot.y + plot.d + 1.15, z: bedrockContactZ)
        if plot.civicArchetype == .assembly {
            let texels = CityVoxelProps.islandTexelsPerUnit
            let depth = Int((plot.d * texels).rounded())
            spill = CGPoint(x: plot.x + plot.w, y: plot.y + plot.d / 2 + CGFloat(CityVoxelProps.islandSpillY(depth: depth)) / texels)
        } else { spill = nil }
    }

    func receivesSpill(_ point: CGPoint) -> Bool {
        guard let spill else { return false }
        return point.x > spill.x + 0.3 && point.x < spill.x + 2.65 && abs(point.y - spill.y) < 1.65
    }

    func hasLandingRock(at point: CGPoint) -> Bool {
        let r = footprint
        let dx = (point.x - contactPoint.x) / (r.width * 0.19)
        let dy = (point.y - contactPoint.y) / (r.height * 0.21)
        let rock = dx * dx + dy * dy < 0.82 + 0.17 * sin(point.x * 1.19 - point.y * 0.63)
        let tx = point.x - powerAnchor.x, ty = point.y - powerAnchor.y
        let toeRadius = 1.35 + 0.19 * sin(point.x * 2.2)
        let toe = tx * tx + ty * ty < toeRadius * toeRadius
        return rock || toe
    }

    /// Reserve the channel and the chain even when the pumps are stopped.
    var sweptFootprint: CGRect {
        CGRect(x: footprint.minX, y: footprint.minY, width: footprint.width + 2.5, height: footprint.height + 2.1)
    }

    var sweptBounds: CityWorldBox {
        let area = sweptFootprint
        return CityWorldBox(x: area.minX, y: area.minY, w: area.width, d: area.height,
                            z0: bedrockContactZ, z1: activeDeckZ + 14)
    }

    func pose(for plot: CityPlot, ruin: RuinTier?, reclaimed: Bool = false) -> SitePose {
        let productive = (plot.mode == .half || plot.mode == .lit) && (plot.cpuFraction ?? 0) > 0
        return pose(powered: productive && ruin == nil && !reclaimed)
    }

    func pose(powered: Bool) -> SitePose { SitePose(site: self, powered: powered) }
}

/// One world transform per civic plot per frame, shared by actors, emitters,
/// geometry, shadows and picking. `lift` translates legacy slab-local anchors.
struct SitePose: Equatable, Sendable {
    let site: LandingSite
    let powered: Bool
    var deckZ: CGFloat { powered ? site.activeDeckZ : site.restingDeckZ }
    var undersideZ: CGFloat { powered ? deckZ - site.floatingDepth : site.bedrockContactZ }
    var lift: CGFloat { deckZ - CivicArchetype.slabHeight }
    var islandBox: CityWorldBox {
        let r = site.footprint
        return CityWorldBox(x: r.minX, y: r.minY, w: r.width, d: r.height, z0: undersideZ, z1: deckZ)
    }
    var tetherSocket: CityWorldAnchor {
        let r = site.footprint
        return CityWorldAnchor(x: r.minX + 0.64 * r.width, y: r.maxY, z: deckZ - 0.45)
    }

    struct Waterfall: Equatable, Sendable {
        let lip: CityWorldAnchor
        let impact: CityWorldAnchor
        var dropTexels: Int { Int(((lip.z - impact.z) * CityVoxelProps.islandTexelsPerUnit).rounded()) }
    }

    var waterfall: Waterfall? {
        guard powered, let spill = site.spill else { return nil }
        return Waterfall(lip: CityWorldAnchor(x: spill.x, y: spill.y, z: deckZ),
                         impact: CityWorldAnchor(x: spill.x + CityVoxelProps.islandSpillReach, y: spill.y, z: CanyonTerrain.waterZ))
    }
}

extension CityRenderer {
    func sitePose(for plot: CityPlot) -> SitePose {
        if let pose = sitePoses[plot.id] { return pose }
        // Standalone renderer passes (e.g. component previews) have no frame.
        let site = staticPaths.canyon?.landingSites[plot.id] ?? LandingSite(plot: plot)
        return site.pose(for: plot, ruin: ruinTier(for: plot), reclaimed: power.stage(for: plot.id).removesBuildings)
    }
}


/// One crossing shared by paving, traffic, walking, shoreline props and art.
struct CityBridge: Sendable {
    static let shared = CityBridge()
    static let centerX: CGFloat = 78
    static let halfWidth = CityRoad.boulevardHalfWidth
    static let join = CGPoint(x: centerX, y: 90)
    static let deckCrownZ: CGFloat = 1.26
    static let sillZ: CGFloat = 0.19
    static let rampLength: CGFloat = 2
    static let foundationZ: CGFloat = CityWaterline.surfaceZ - 0.50

    private init() {}

    private static func ease(_ t: CGFloat) -> CGFloat {
        let u = min(1, max(0, t))
        return u * u * (3 - 2 * u)
    }

    /// The eased constriction is flat across the abutments and the first
    /// paved city corner, and rejoins the unmodified channel at each end.
    static func narrows(atRiverY y: CGFloat) -> CGFloat {
        ease((y - 46) / 17) * ease((108 - y) / 20)
    }

    static let deck: CGRect = {
        let left = centerX - halfWidth, right = centerX + halfWidth
        let stations = CityScape.riverStations
        func crossingY(x: CGFloat, offset: KeyPath<CityScape.RiverStation, CGFloat>) -> CGFloat {
            for (upstream, downstream) in zip(stations, stations.dropFirst()) {
                let a = upstream.x + upstream[keyPath: offset]
                let b = downstream.x + downstream[keyPath: offset]
                if a >= x, x >= b, a != b {
                    return upstream.y + (downstream.y - upstream.y) * (a - x) / (a - b)
                }
            }
            preconditionFailure("River banks must span the bridge")
        }
        // The banks cross at 45°, so 1.5 along the deck is at least one
        // world unit of dry ground perpendicular to either bank.
        let abutment: CGFloat = 1.5
        let north = crossingY(x: right, offset: \.west) - abutment
        let south = crossingY(x: left, offset: \.east) + abutment
        return CGRect(x: left, y: north, width: halfWidth * 2, height: south - north)
    }()

    static let gradeBounds = deck.insetBy(dx: 0, dy: -rampLength)
    static let natureClearance = deck.insetBy(dx: -1.5, dy: -(rampLength + 0.8))

    /// Street grade outside the crossing. Inside it the same continuous
    /// surface carries the carriageway, both walking lanes and the kerbs.
    func surfaceZ(at point: CGPoint) -> CGFloat {
        let bounds = Self.gradeBounds
        guard point.x >= bounds.minX, point.x <= bounds.maxX,
              point.y > bounds.minY, point.y < bounds.maxY else { return 0 }
        return surfaceZ(alongY: point.y)
    }

    /// Sample the longitudinal profile for masonry outside the paved width too.
    func surfaceZ(alongY y: CGFloat) -> CGFloat {
        let deck = Self.deck
        if y < deck.minY {
            return Self.sillZ * Self.ease((y - Self.gradeBounds.minY) / Self.rampLength)
        }
        if y > deck.maxY {
            return Self.sillZ * Self.ease((Self.gradeBounds.maxY - y) / Self.rampLength)
        }
        let crown = Self.crownY
        let u = y <= crown ? (y - deck.minY) / (crown - deck.minY)
                          : (deck.maxY - y) / (deck.maxY - crown)
        return Self.sillZ + (Self.deckCrownZ - Self.sillZ) * Self.ease(u)
    }

    /// Shared samples for projected receiver outlines. Include each seam and the
    /// crown exactly rather than letting chord sampling miss the grade extrema.
    static func profileStations(in range: ClosedRange<CGFloat>) -> [CGFloat] {
        let steps = max(1, Int(ceil((range.upperBound - range.lowerBound) * 4)))
        var result = (0...steps).map {
            range.lowerBound + (range.upperBound - range.lowerBound) * CGFloat($0) / CGFloat(steps)
        }
        for y in [deck.minY, crownY, deck.maxY] where y > range.lowerBound && y < range.upperBound {
            result.append(y)
        }
        result.sort()
        return result
    }

    func projectedSurface(in rect: CGRect) -> [CGPoint] {
        let stations = Self.profileStations(in: rect.minY...rect.maxY)
        return stations.map { IsoProjection.project(rect.minX, $0, surfaceZ(alongY: $0)) }
            + stations.reversed().map { IsoProjection.project(rect.maxX, $0, surfaceZ(alongY: $0)) }
    }

    /// Granite wedges join both road grades without narrowing the bridge.
    static let approachRamps = [
        CGRect(x: deck.minX, y: deck.minY - rampLength, width: deck.width, height: rampLength),
        CGRect(x: deck.minX, y: deck.maxY, width: deck.width, height: rampLength),
    ]

    // MARK: Voxel masonry

    /// Voxel bridge models are built at twice the ground scale: one model
    /// texel is 1/18 world unit.
    static let modelScale: CGFloat = 2
    static var modelTexelsPerWorldUnit: CGFloat { CityScale.groundTexelsPerWorldUnit / modelScale }
    /// Parapets stand outside the paved deck so no traffic lane loses width.
    static let parapetDepth: CGFloat = 0.5
    static var parapetHeight: CGFloat { CGFloat(CityVoxelProps.parapetTopTexels) / modelTexelsPerWorldUnit }
    /// The camera-facing (+x) spandrel face, flush with the near parapet.
    static var faceX: CGFloat { deck.maxX + parapetDepth }
    static let walkwayWidth: CGFloat = 0.77
    static let spandrelDepth: CGFloat = 0.22
    static let portalRelief: CGFloat = 0.46
    static let portalBand: CGFloat = 0.30
    static let cutwaterReach: CGFloat = 1.08
    static let cutwaterRise: CGFloat = 1.13
    /// Lamps stand on the pilasters over the central pier.
    static let lampLightColor: UInt32 = 0xFFAD51
    static let lampLightRadius: CGFloat = 6.6
    static let lampLightPower: CGFloat = 1.72

    /// y range along the near face whose waterline is drawn over the channel.
    /// A point at the waterline projects onto the ground point shifted
    /// by `k` along both axes, so the face is only visible where that
    /// shifted point lies inside the river.
    static let wetSpan: ClosedRange<CGFloat> = {
        let k = -CityWaterline.surfaceZ * IsoProjection.fz / (2 * IsoProjection.fy)
        let river = CityOccupancy.Polygon(points: CityScape.riverPolygon().map { CGPoint(x: $0.0, y: $0.1) }, tag: .river)
        let x = faceX + k
        var low: CGFloat?, high: CGFloat = deck.minY
        var y = deck.minY
        while y <= deck.maxY {
            if river.contains(CGPoint(x: x, y: y + k)) {
                if low == nil { low = y }
                high = y
            }
            y += 0.05
        }
        let start = low ?? deck.midY
        return start...max(start, high)
    }()

    /// Two equal arches either side of one central pier, both springing
    /// inside the wet span so no masonry foot is cut off over the bank.
    struct Arches: Equatable, Sendable {
        let first: ClosedRange<CGFloat>
        let pier: ClosedRange<CGFloat>
        let second: ClosedRange<CGFloat>
    }

    static let arches: Arches = {
        let abutment: CGFloat = 0.6
        let pier: CGFloat = 1.18
        let start = wetSpan.lowerBound + abutment, end = wetSpan.upperBound - abutment
        let span = max(0.5, (end - start - pier) / 2)
        let mid = (start + end) / 2
        return Arches(first: (mid - pier / 2 - span)...(mid - pier / 2),
                      pier: (mid - pier / 2)...(mid + pier / 2),
                      second: (mid + pier / 2)...(mid + pier / 2 + span))
    }()

    static let crownY = (arches.pier.lowerBound + arches.pier.upperBound) / 2

    /// Elliptic barrels spring at the water and run through the entire bridge.
    /// Leave enough stone over the crown for the voussoirs and the deck bed.
    func soffitZ(alongY y: CGFloat) -> CGFloat? {
        for arch in [Self.arches.first, Self.arches.second] where arch.contains(y) {
            let half = (arch.upperBound - arch.lowerBound) / 2
            let centre = arch.lowerBound + half
            let u = (y - centre) / half
            let rise = min(half * 0.72, surfaceZ(alongY: centre) - CityWaterline.surfaceZ - Self.spandrelDepth - 0.05)
            return min(surfaceZ(alongY: y) - Self.spandrelDepth,
                       CityWaterline.surfaceZ + rise * sqrt(max(0, 1 - u * u)))
        }
        return nil
    }

    static let lampBaseZ: CGFloat = {
        let water = CityWaterline.surfaceZ, t = modelTexelsPerWorldUnit
        return water + ((deckCrownZ - water) * t).rounded() / t + parapetHeight
    }()

    /// World positions of the twin lantern emitters on the crown pilasters.
    static let lampSockets: [SIMD3<Float>] = {
        let z = Float(lampBaseZ) + CityVoxelProps.lanternLightHeight
        return [SIMD3(Float(deck.minX - parapetDepth / 2), Float(crownY), z),
                SIMD3(Float(deck.maxX + parapetDepth / 2), Float(crownY), z)]
    }()

    /// Country approach with a tangent-aligned straight lead-in. The road
    /// and deck have the same width and meet at their cut ends.
    static let approach: [(CGFloat, CGFloat)] = {
        let curve = (0...16).map { step -> (CGFloat, CGFloat) in
            let t = CGFloat(step) / 16, u = 1 - t
            return (14 * u * u * (u + 3 * t) + centerX * t * t * (3 * u + t),
                    20 * u * u * u + 132 * u * u * t + 72 * u * t * t + 50 * t * t * t)
        }
        return curve + [(centerX, deck.minY)]
    }()

    static var stub: [(CGFloat, CGFloat)] { [(centerX, deck.maxY), (join.x, join.y)] }
    static var crossing: [(CGFloat, CGFloat)] { approach + stub }
}


/// One campground's equipment in world space. The voxel stamps, the canvas
/// fallback, and the nav graph all read this layout, so seats and footpaths
/// avoid exactly the tents, logs and hearth the renderer paints.
extension CitySceneStaticPaths.Campground {
    /// A camp's heading snapped to the 16 voxel stamp angles.
    var headingStep: Int { Self.headingStep(heading) }
    var quantizedHeading: CGFloat { CityVoxelStack.heading(angleStep: headingStep) }

    static func headingStep(_ heading: CGFloat) -> Int {
        CityVoxelStack.angleStep(heading: heading)
    }

    /// Rotates a camp-local offset by the quantized heading.
    func world(_ local: CGPoint) -> CGPoint {
        let angle = quantizedHeading
        let c = cos(angle), s = sin(angle)
        return CGPoint(x: center.x + local.x * c - local.y * s, y: center.y + local.x * s + local.y * c)
    }

    /// World-space ground rect around a camp-local rectangle (rotated AABB).
    func worldRect(_ part: CityCampgroundLayout.Part) -> CGRect {
        let mid = world(part.center)
        let angle = quantizedHeading
        let c = abs(cos(angle)), s = abs(sin(angle))
        let halfX = c * part.half.width + s * part.half.height
        let halfY = s * part.half.width + c * part.half.height
        return CGRect(x: mid.x - halfX, y: mid.y - halfY, width: halfX * 2, height: halfY * 2)
    }

    /// Every piece of equipment that can stand in this camp, regardless of
    /// the live tent count, so the static graph never routes through one.
    /// Tents carry their guy-rope stakes as padding. `CitySceneStaticPaths`
    /// registers each rect once in `CityOccupancy` as `.campground`.
    var obstacles: [CGRect] {
        let pad = CityCampgroundLayout.guyRopePadding
        return CityCampgroundLayout.tents.map { worldRect($0).insetBy(dx: -pad, dy: -pad) }
            + ([CityCampgroundLayout.hearth] + CityCampgroundLayout.tents.map(\.backpack)
                + CityCampgroundLayout.benches + [CityCampgroundLayout.thermos, CityCampgroundLayout.bedroll])
            .map(worldRect)
    }
}

/// Camp-local layout in world units, sharing the voxel models' footprints.
enum CityCampgroundLayout {
    struct Part: Sendable {
        let center: CGPoint
        let half: CGSize
        let height: CGFloat

        /// The pack leaning against a tent's +x/+y corner.
        var backpack: Part {
            let pack = CityCampgroundLayout.part(CityVoxelProps.campBackpackPivot, extent: CityScale.Prop.campBackpack)
            return Part(center: CGPoint(x: center.x + pack.center.x, y: center.y + pack.center.y),
                        half: pack.half, height: pack.height)
        }
    }

    static let texelsPerUnit = CityScale.groundTexelsPerWorldUnit / CityScale.campgroundScale
    /// Guy ropes and stakes reach this far past a tent's fly.
    static let guyRopePadding: CGFloat = 0.25

    private static func part(_ pivot: (Int, Int), extent: CityScale.Extent, raisedBy: CGFloat = 0) -> Part {
        Part(center: CGPoint(x: CGFloat(pivot.0) / texelsPerUnit, y: CGFloat(pivot.1) / texelsPerUnit),
             half: CGSize(width: extent.length / 2, height: extent.width / 2), height: extent.height + raisedBy)
    }

    static let hearth = part((0, 0), extent: CityScale.Prop.campfire)
    static let tents = CityVoxelProps.campTentSites.map { part($0, extent: CityScale.Prop.campTent) }
    /// Two log benches; the near one carries a mug.
    static let benches = CityVoxelProps.campBenchPivots.enumerated().map {
        part($0.element, extent: CityScale.Prop.campLogBench, raisedBy: $0.offset == 1 ? CityScale.Prop.campMug.height : 0)
    }
    static let thermos = part(CityVoxelProps.campThermosPivot, extent: CityScale.Prop.campThermos)
    /// Shown instead of tents when nobody is camping.
    static let bedroll = part(CityVoxelProps.campBedrollPivot, extent: CityScale.Prop.campBedroll)
}

// MARK: - Queue and campfire activity

/// Queue facts change on scheduler observations, not on animation ticks.
struct CityCampgroundQueue: Equatable, Sendable {
    let pendingGPU: Int
    let pendingCPU: Int
    let tentCount: Int
    let reasonText: String

    static let empty = Self(gpu: [], cpu: [])

    init(gpu: [PendingJob], cpu: [PendingJob]) {
        pendingGPU = gpu.count
        pendingCPU = cpu.count
        tentCount = min(3, (gpu.count + cpu.count + 1) / 2)
        guard let head = gpu.first ?? cpu.first else {
            reasonText = "Queue clear · Camp packed up"
            return
        }
        let queue = gpu.isEmpty ? "\(cpu.count) CPU" : cpu.isEmpty ? "\(gpu.count) GPU" : "\(gpu.count) GPU + \(cpu.count) CPU"
        let reason = head.reason.isEmpty ? "Waiting for allocation" : head.reason
        reasonText = "\(queue) queued · \(reason) (\(tentCount) \(tentCount == 1 ? "tent" : "tents"))"
    }
}

struct CityCampgroundState: Equatable, Sendable {
    static let stokeDuration: TimeInterval = 1.1

    let queue: CityCampgroundQueue
    let light: CityPixelLight?
    let fireIntensity: Double
    let stokeProgress: Double?

    var tentCount: Int { queue.tentCount }
    var pendingGPU: Int { queue.pendingGPU }
    var pendingCPU: Int { queue.pendingCPU }
    var reasonText: String { queue.reasonText }

    init(queue: CityCampgroundQueue, center: CGPoint, seed: Int, policy: CityWorldPolicy,
         date: Date, stokedAt: Date? = nil, reduceMotion: Bool = false) {
        self.queue = queue
        fireIntensity = queue.tentCount > 0 ? policy.campfireIntensity : 0
        guard fireIntensity > 0 else {
            light = nil
            stokeProgress = nil
            return
        }
        let elapsed = stokedAt.map { date.timeIntervalSince($0) } ?? -1
        let progress = 0 <= elapsed && elapsed < Self.stokeDuration ? elapsed / Self.stokeDuration : nil
        stokeProgress = reduceMotion ? nil : progress
        let phase = Double(seed % 6_283) / 1_000
        let seconds = date.timeIntervalSinceReferenceDate
        let coals = fireIntensity < CityVoxelProps.campfireCoalsThreshold
        let flicker = reduceMotion ? 1
            : 1 + 0.14 * sin(seconds * 8.4 + phase) + 0.075 * sin(seconds * 17.9 + phase * 2)
        let stoke = stokeProgress.map { 0.56 * sin($0 * .pi) } ?? 0
        let units = Float(CityScale.groundTexelsPerWorldUnit)
        let lightZ = coals ? CityScale.world(4) : CityScale.Prop.campfire.height * 0.7
        light = CityPixelLight(position: SIMD3(Float(center.x), Float(center.y), Float(lightZ)) * units,
                               color: 0xFF983F, radius: 4.8 * units,
                               intensity: Float((1.65 * flicker + stoke) * fireIntensity))
    }
}


enum IsoProjection {
    static let s: CGFloat = 5.5
    static let fy: CGFloat = 3.4
    static let fz: CGFloat = 5.5
    static let ox: CGFloat = 250
    static let oy: CGFloat = 30

    static func project(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat = 0) -> CGPoint {
        CGPoint(x: (x - y) * s + ox, y: (x + y) * fy - z * fz + oy)
    }

    /// Inverse at z = 0 (hit-testing).
    static func unproject(_ p: CGPoint) -> (x: CGFloat, y: CGFloat) {
        let a = (p.x - ox) / s
        let b = (p.y - oy) / fy
        return ((a + b) / 2, (b - a) / 2)
    }

    /// Painter order: larger key draws later (nearer camera).
    static func sortKey(x: CGFloat, y: CGFloat) -> CGFloat { x + y }
}


