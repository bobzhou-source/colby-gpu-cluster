import CoreGraphics
import Foundation

/// A stepped height field. The submerged channel is continuous; the raised
/// shelves, their sockets and the keel shoes share the same world coordinates.
struct CanyonTerrain: Sendable {
    static let riverbedZ: CGFloat = -19
    static let waterZ: CGFloat = -17.5
    let rim: CGRect
    let landingSites: [String: LandingSite]

    init(rim: CGRect, plots: [CityPlot]) {
        self.rim = rim
        var sites: [String: LandingSite] = [:]
        for plot in plots where plot.isCivic { sites[plot.id] = LandingSite(plot: plot) }
        landingSites = sites
    }

    func bedrockZ(at point: CGPoint) -> CGFloat? {
        guard rim.contains(point) else { return nil }
        for site in landingSites.values where site.support.contains(point) { return site.bedrockContactZ }
        return Self.riverbedZ
    }

    func waterSurface(at point: CGPoint) -> CGFloat? {
        guard let bed = bedrockZ(at: point), bed < Self.waterZ else { return nil }
        return Self.waterZ
    }

    static func sitePoses(plots: [CityPlot], ruinTiers: [String: RuinTier], terrain: CanyonTerrain? = nil) -> [String: SitePose] {
        var poses: [String: SitePose] = [:]
        poses.reserveCapacity(terrain?.landingSites.count ?? 0)
        for plot in plots where plot.isCivic {
            let site = terrain?.landingSites[plot.id] ?? LandingSite(plot: plot)
            poses[plot.id] = site.pose(for: plot, ruin: ruinTiers[plot.id])
        }
        return poses
    }

    /// Check both ends of each vertical sweep, including normally dark sites.
    /// The horizontal cross section is invariant during a lift.
    static func auditPlacement(plots: [CityPlot], terrain: CanyonTerrain?) -> Int {
        let civic = plots.filter(\.isCivic)
        guard let terrain else { return civic.count }
        var faults = abs(civic.count - terrain.landingSites.count)
        for (index, plot) in civic.enumerated() {
            guard let site = terrain.landingSites[plot.id] else { faults += 1; continue }
            if !terrain.rim.contains(site.sweptFootprint) || site != LandingSite(plot: plot) { faults += 1 }
            let anchor = site.powerAnchor
            let foot = CGPoint(x: anchor.x, y: anchor.y)
            if terrain.bedrockZ(at: foot) != anchor.z || terrain.bedrockZ(at: site.keelCenter) != site.bedrockContactZ
                || !site.support.contains(foot) || site.bedrockContactZ <= waterZ { faults += 1 }
            for powered in [false, true] {
                let pose = site.pose(powered: powered)
                let socket = pose.tetherSocket
                if pose.undersideZ < site.bedrockContactZ - 0.0001 || (powered ? pose.undersideZ <= anchor.z : abs(pose.undersideZ - anchor.z) > 0.0001)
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
    let support: CGRect
    let bedrockContactZ: CGFloat
    let undersideDepth: CGFloat
    let powerAnchor: CityWorldAnchor
    let spill: CGPoint?
    var restingDeckZ: CGFloat { bedrockContactZ + undersideDepth }
    let activeDeckZ: CGFloat = 3.5
    var keelCenter: CGPoint { CGPoint(x: footprint.minX + footprint.width * 0.75, y: footprint.minY + footprint.height * 0.75) }

    init(plot: CityPlot) {
        footprint = CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d)
        support = CGRect(x: plot.x + plot.w * 0.42, y: plot.y + plot.d * 0.56,
                         width: plot.w * 0.50, height: plot.d * 0.44 + 2.1)
        bedrockContactZ = -16.75 + CGFloat(cityStableByteHash(plot.id) & 7) * 0.25
        undersideDepth = CityVoxelProps.islandDepth(for: plot)
        powerAnchor = CityWorldAnchor(x: plot.x + plot.w * 0.48, y: plot.y + plot.d + 1.45, z: bedrockContactZ)
        if plot.civicArchetype == .assembly {
            let texels = CityVoxelProps.islandTexelsPerUnit
            let depth = Int((plot.d * texels).rounded())
            spill = CGPoint(x: plot.x + plot.w, y: plot.y + plot.d / 2 + CGFloat(CityVoxelProps.islandSpillY(depth: depth)) / texels)
        } else { spill = nil }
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

    func pose(for plot: CityPlot, ruin: RuinTier?) -> SitePose {
        let productive = (plot.mode == .half || plot.mode == .lit) && (plot.cpuFraction ?? 0) > 0
        return pose(powered: productive && ruin == nil)
    }

    func pose(powered: Bool) -> SitePose { SitePose(site: self, powered: powered) }
}

/// One world transform per civic plot per frame, shared by actors, emitters,
/// geometry, shadows and picking. `lift` translates legacy slab-local anchors.
struct SitePose: Equatable, Sendable {
    let site: LandingSite
    let powered: Bool
    var deckZ: CGFloat { powered ? site.activeDeckZ : site.restingDeckZ }
    var undersideZ: CGFloat { powered ? deckZ - site.undersideDepth : site.bedrockContactZ }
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
        return site.pose(for: plot, ruin: ruinTier(for: plot))
    }
}
