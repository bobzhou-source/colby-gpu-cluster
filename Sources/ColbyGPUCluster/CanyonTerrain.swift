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
        let field = CityOccupancy.Polygon(points: Array(contour), tag: .terrain)
        // Cut the watershed independently of the city grid. A split around
        // an alluvial bar rejoins downstream; feeder runs drain the slopes.
        let xCenters = (0..<columns).map { rim.minX + (CGFloat($0) + 0.5) * dx }
        let channels = xCenters.map { x -> (main: CGFloat, fork: CGFloat, width: CGFloat) in
            let u = (x - rim.minX) / rim.width
            let main = rim.midY + rim.height * (0.17 * sin(u * 8.7) - 0.07 * sin(u * 18.2)) + 1.18 * sin(x * 0.49)
            let fork = main - rim.height * 0.31 * sin(u * 6.6) + 2.2 * sin(x * 0.27)
            return (main, fork, 6.2 + 2.3 * sin(x * 0.18) + 0.85 * sin(x * 0.59))
        }
        var levels = [Int8](repeating: 0, count: columns * rows)
        for j in 0..<rows {
            let y = rim.minY + (CGFloat(j) + 0.5) * dy
            let feeder = rim.midX + 0.29 * rim.width * sin(y * 0.096) + 2.8 * sin(y * 0.37)
            let rowSites = sites.filter { y >= $0.footprint.minY - 1 && y <= $0.footprint.maxY + 2.65 }
            for i in 0..<columns {
                let x = xCenters[i]
                let point = CGPoint(x: x, y: y)
                guard field.contains(point) else { continue }
                let channel = channels[i]
                let run = min(abs(y - channel.main) - channel.width, abs(y - channel.fork) - 3.4,
                              abs(x - feeder) - 2.7)
                var z: CGFloat
                if run < -0.53 {
                    z = Self.riverbedZ
                } else if run < 0.56 {
                    z = Self.waterZ - 0.5
                } else {
                    let rise = min(5, (run - 0.45) * 0.77)
                    let rib = 0.73 * sin(x * 0.29 + y * 0.15) + 0.34 * sin(y * 0.53 - x * 0.07)
                    z = max(-17.25, ((-17.32 + rise + rib) * 4).rounded() / 4)
                }

                // Erosion cuts the upper shoulders into uneven downslopes,
                // shallower outwash fans, and recesses where water meets rock.
                let fringe = min(x - rim.minX, rim.maxX - x, y - rim.minY, rim.maxY - y)
                let fault = 0.91 * sin(y * 0.36 + x * 0.13) + 0.33 * sin(x * 0.86 - y * 0.68)
                let ledge = fringe + fault
                let slope = max(0, 1 - ledge / 7.4)
                if slope > 0 { z = max(z, min(-1.75, -17 + (16 * slope * slope * 2).rounded() * 0.5)) }
                for site in rowSites where x >= site.footprint.minX - 1 && x <= site.footprint.maxX + 2.65 {
                    if site.receivesSpill(point) {
                        z = min(z, Self.waterZ - 0.5)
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
                || site.bedrockContactZ <= waterZ { faults += 1 }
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
        bedrockContactZ = -16.25 + CGFloat(cityStableByteHash(plot.id) & 7) * 0.25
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
                            z0: CanyonTerrain.waterZ, z1: activeDeckZ + 14)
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
