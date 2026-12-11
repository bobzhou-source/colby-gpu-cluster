import AppKit
import SwiftUI


enum CityBubbleTiming {
    static let lifetime: TimeInterval = 4
    static let fadeDuration: TimeInterval = 0.5

    static func opacity(shownAt: Date, now: Date) -> Double {
        let age = now.timeIntervalSince(shownAt)
        guard age >= 0, age < lifetime else { return 0 }
        return min(1, max(0, (lifetime - age) / fadeDuration))
    }
}

enum CityTooltipLayout {
    static func plate(preferredSize: CGSize, anchoredAt point: CGPoint, canvasSize: CGSize, margin: CGFloat = 4) -> CGRect {
        let maximumWidth = max(0, canvasSize.width - margin * 2)
        let maximumHeight = max(0, canvasSize.height - margin * 2)
        let size = CGSize(width: min(preferredSize.width, maximumWidth), height: min(preferredSize.height, maximumHeight))
        return CGRect(
            x: min(max(margin, point.x + 8), max(margin, canvasSize.width - margin - size.width)),
            y: min(max(margin, point.y - size.height - 4), max(margin, canvasSize.height - margin - size.height)),
            width: size.width,
            height: size.height
        )
    }
}
enum CityTooltipStyle {
    enum Foreground: Equatable {
        case paper

        var color: Color {
            switch self {
            case .paper: CalmCityStyle.paper.color
            }
        }
    }

    static let foreground: Foreground = .paper
}

struct CityTapResolution: Equatable {
    let selectedPlotID: String?
    let shouldFocus: Bool

    static func apply(intent: CityTapIntent, plotID: String?, selectedPlotID _: String?) -> Self {
        switch intent {
        case .focus:
            Self(selectedPlotID: nil, shouldFocus: true)
        case .select:
            Self(selectedPlotID: plotID, shouldFocus: false)
        }
    }
}


enum StreetFixtureCompositeLayer: Equatable {
    case groundLightPools
    case depthSortedGeometry
}


enum CityRenderPolicies {
    static func windowFacadeOpacity(lod: CityDetailLevel) -> Double { lod.fade(CityDetailLevel.windows) }
    static func streetDetailOpacity(lod: CityDetailLevel) -> Double { lod.fade(CityDetailLevel.streetDetail) }
    static func laneMarkingOpacity(lod: CityDetailLevel) -> Double { 0.85 * streetDetailOpacity(lod: lod) }
    static func shopDressingOpacity(lod: CityDetailLevel) -> Double { lod.fade(CityDetailLevel.shopDressing) }
    static func shopAwningOpacity(isOpen: Bool, lod: CityDetailLevel) -> Double {
        (isOpen ? 0.92 : 0.35) * shopDressingOpacity(lod: lod)
    }
    static func plazaOpacity(lod: CityDetailLevel) -> Double { shopDressingOpacity(lod: lod) }
    static func shouldDrawShopDoorGlow(isOpen: Bool, band: ZoomBand) -> Bool {
        isOpen && band != .province
    }
    static func shadowCasterCount(buildingCount: Int, band _: ZoomBand) -> Int {
        max(0, buildingCount)
    }
    static func shouldDrawStrollers(band: ZoomBand) -> Bool { band != .province }
    static let streetFixtureCompositeOrder: [StreetFixtureCompositeLayer] = [
        .groundLightPools,
        .depthSortedGeometry,
    ]
    static func canDrawWaterShimmer(_ river: [(CGFloat, CGFloat)]) -> Bool { river.count >= 2 }
    static func shouldMirrorBlob(heading: CGSize) -> Bool { heading.width < 0 }
}

enum CityScapeUpdatePlan: Equatable {
    case unchanged
    case activityOnly(nextGeometrySignature: String)
    case fullBuild(nextGeometrySignature: String)
}

enum CityScapeUpdatePolicy {
    static func plan(
        currentGeneratedAt: Date?,
        currentGeometrySignature: String,
        snapshot: ClusterSnapshot
    ) -> CityScapeUpdatePlan {
        guard currentGeneratedAt != snapshot.generatedAt else { return .unchanged }
        let nextGeometrySignature = CityScape.geometrySignature(of: snapshot)
        return currentGeometrySignature == nextGeometrySignature
            ? .activityOnly(nextGeometrySignature: nextGeometrySignature)
            : .fullBuild(nextGeometrySignature: nextGeometrySignature)
    }
}

enum CityTapIntent: Equatable {
    case focus
    case select

    static func resolve(doubleTapRecognized: Bool) -> Self {
        doubleTapRecognized ? .focus : .select
    }
}
struct CitySceneStaticPaths {
    struct CulledPath {
        let path: Path
        let bounds: CGRect
        let isCivic: Bool

        init(path: Path, bounds: CGRect, isCivic: Bool = false) {
            self.path = path
            self.bounds = bounds
            self.isCivic = isCivic
        }
    }

    struct RoadStrip {
        let fill: Path
        let outline: Path
        let isCivicEntry: Bool
        let isNorthRiverCrossing: Bool

        init(fill: Path, outline: Path, isCivicEntry: Bool = false, isNorthRiverCrossing: Bool = false) {
            self.fill = fill
            self.outline = outline
            self.isCivicEntry = isCivicEntry
            self.isNorthRiverCrossing = isNorthRiverCrossing
        }
    }

    struct CachedOccluder {
        let bounds: CGRect
        let silhouette: Path
        let rightWallX: CGFloat
        let frontWallY: CGFloat
        let plotID: String
        let revealStage: Int
        var tierCount: Int = 1
    }

    /// Static and posed masses share the same union of projected facets
    /// and the same `titan` group: the golem is one landmark, so its baked
    /// half can never punch holes in its posed half, while every other
    /// live actor still depth-sorts against both.
    static func titanOccluder(solid: CityTitanSolid, plotID: String = "titan") -> CachedOccluder {
        var silhouette = Path()
        var projectedBounds = CGRect.null
        for facet in solid.facets {
            var points = facet.projectedPoints
            projectedBounds = projectedBounds.union(bounds(for: points))
            // Back-facing facets project with opposite winding. Normalize
            // them so overlapping faces form a union, not holes in the mask.
            let area = points.indices.reduce(CGFloat(0)) { sum, index in
                let next = points[(index + 1) % points.count]
                return sum + points[index].x * next.y - next.x * points[index].y
            }
            if area < 0 { points.reverse() }
            silhouette.addPath(closedPath(points))
        }
        return CachedOccluder(
            bounds: projectedBounds,
            silhouette: silhouette,
            rightWallX: solid.worldBounds.maxX - 0.05,
            frontWallY: solid.worldBounds.maxY - 0.05,
            plotID: plotID,
            revealStage: 0
        )
    }

    /// One retained massif with model dimensions and precomputed projected paths.
    struct Mountain {
        let x: CGFloat
        let y: CGFloat
        let height: CGFloat
        let radius: CGFloat
        let geometry: CityMountainGeometry
        let companionGeometry: CityMountainGeometry
        let companionX: CGFloat
        let companionY: CGFloat
        let companionHeight: CGFloat
        let companionRadius: CGFloat
        let foothillSkirt: Path

        init(x: CGFloat, y: CGFloat, height: CGFloat, radius: CGFloat) {
            self.x = x
            self.y = y
            self.height = height
            self.radius = radius

            let geometry = CityMountainGeometry(
                x: x,
                y: y,
                height: height,
                radius: radius
            )
            self.geometry = geometry
            let clusterSeed = "\(x)|\(y)".utf8.reduce(2_166_136_261) {
                ($0 ^ Int($1)) &* 16_777_619
            }
            let side: CGFloat = clusterSeed & 1 == 0 ? 1 : -1
            let spread = radius * (
                0.88 + 0.22 * CGFloat((clusterSeed >> 4) & 0x7) / 7
            )
            let companionX = x + side * spread
            let companionY = y - side * spread
            let companionHeight = height * (
                0.60 + 0.14 * CGFloat((clusterSeed >> 8) & 0x7) / 7
            )
            let companionRadius = radius * 0.62
            self.companionX = companionX
            self.companionY = companionY
            self.companionHeight = companionHeight
            self.companionRadius = companionRadius
            self.companionGeometry = CityMountainGeometry(
                x: companionX,
                y: companionY,
                height: companionHeight,
                radius: companionRadius
            )

            var foothillSkirt = Path()
            foothillSkirt.move(to: geometry.far)
            foothillSkirt.addLines([
                geometry.right,
                geometry.near,
                geometry.left,
            ])
            foothillSkirt.closeSubpath()
            self.foothillSkirt = foothillSkirt
        }

        var projectedBounds: CGRect {
            geometry.bounds.union(companionGeometry.bounds)
        }

        var footprint: CGRect {
            CGRect(
                x: x - radius,
                y: y - radius,
                width: radius * 2,
                height: radius * 2
            )
        }
    }

    /// One soft interior mound: an ellipse dome between town and mountain
    /// ring, low enough that trees and meadow read over it naturally.
    struct Hill: Sendable, Equatable {
        let x: CGFloat
        let y: CGFloat
        let radius: CGFloat
        let height: CGFloat
    }

    struct Campground: Sendable, Equatable {
        let center: CGPoint
        let heading: CGFloat
        let tentCount: Int
        let seed: Int
    }

    let ground: Path
    /// World-space terrain extent, derived once from the current city geometry.
    let groundWorldBounds: CGRect
    /// Grid extent rounded out to grid intervals so it always covers terrain.
    let gridWorldBounds: CGRect
    let grid: Path
    let river: Path
    let riverIsland: Path
    let roads: [RoadStrip]
    let localStreets: [CulledPath]
    let sidewalks: [CulledPath]
    let curbs: Path
    let laneMarkings: [CulledPath]
    let blockOutlines: [CulledPath]
    let bridgeTop: Path
    let bridgeSoutheast: Path
    let bridgeSouthwest: Path
    let avenuePath: Path
    let renderBoundsByPlotID: [String: CGRect]
    let occluders: [CachedOccluder]
    let nonTitanOccluders: [CachedOccluder]
    /// World-space placement registry: every static feature's footprint.
    let occupancy: CityOccupancy
    /// Resolved sidewalk-prop and curb-parked-car placements (scape-only).
    let placement: CityPlacementPlan
    /// Woodland clusters scattered in the terrain margin outside the city
    /// core, far-to-near painter order. Pure scape geometry.
    let forest: [Tree]
    /// Oversized storybook tree anchoring one woodland clearing.
    let giantTree: Tree
    /// Small woodland destinations cut into successful forest clusters.
    let campgrounds: [Campground]
    /// Stylized mountain massifs hugging the far terrain rims (screen-top
    /// edges), far-to-near painter order. Pure scape geometry.
    let mountains: [Mountain]
    /// Rolling interior mounds between town and mountain ring, far-to-near
    /// painter order. Pure scape geometry.
    let hills: [Hill]
    var gridPathCount: Int { 1 }
    var roadPathCount: Int { roads.count }
    var localStreetPathCount: Int { localStreets.count }
    var laneMarkingPathCount: Int { laneMarkings.count }
    var geometrySignature: [Int] {
        [gridPathCount, roadPathCount, localStreetPathCount, laneMarkingPathCount, sidewalks.count, curbs.cgPath.isEmpty ? 0 : 1, blockOutlines.count]
    }

    init(scape: CityScape) {
        let terrainBounds = Self.worldBounds(for: scape).insetBy(dx: -16, dy: -16)
        self.groundWorldBounds = terrainBounds
        self.ground = Self.closedPath([
            IsoProjection.project(terrainBounds.minX, terrainBounds.minY),
            IsoProjection.project(terrainBounds.maxX, terrainBounds.minY),
            IsoProjection.project(terrainBounds.maxX, terrainBounds.maxY),
            IsoProjection.project(terrainBounds.minX, terrainBounds.maxY),
        ])
        let titanKeepout = CityRenderer.sleepingTitanGeometry(worldBounds: terrainBounds)
            .worldFootprintBounds.insetBy(dx: -2, dy: -2)
        // Woodland: three broad, dense hashed destinations rather than a
        // uniform tree blanket. Every tree and campground center is rejected
        // near terrain edges, plots, streets, the avenue, river, bridge,
        // plazas, and mountains. Pure retained scape geometry.
        let plotKeepouts = scape.plots.map {
            CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.d).insetBy(dx: -4, dy: -4)
        }
        let bridgeSpan = scape.bridgeDeck
        let deckKeepout = CGRect(
            x: bridgeSpan.min.0, y: bridgeSpan.min.1,
            width: bridgeSpan.max.0 - bridgeSpan.min.0, height: bridgeSpan.max.1 - bridgeSpan.min.1
        ).insetBy(dx: -2.5, dy: -2.5)
        var riverKeepout = Path()
        if let first = scape.river.first {
            riverKeepout.move(to: CGPoint(x: first.0, y: first.1))
            for point in scape.river.dropFirst() {
                riverKeepout.addLine(to: CGPoint(x: point.0, y: point.1))
            }
            riverKeepout.closeSubpath()
        }
        let streets = [scape.avenue] + scape.localStreets
        // A visually continuous but gapped horizon range belongs only on the
        // far north/west terrain bands. Every full footprint stays inset from
        // the painted terrain boundary.
        var mountains: [Mountain] = []
        enum Rim: String, CaseIterable { case north, west }
        for rim in Rim.allCases {
            let length = rim == .north
                ? terrainBounds.width
                : terrainBounds.height
            var along: CGFloat = 3
            var slot = 0
            while along < length - 3 {
                let peakHash = UInt(bitPattern: Self.forestHash(
                    "mountain-peak-\(rim.rawValue)-\(slot)"
                ))
                slot += 1
                var height: CGFloat = 6.5 + CGFloat((peakHash >> 16) % 8)
                let fraction = along / length
                if rim == .north, fraction > 0.70 {
                    height *= 0.62
                }
                let radius = height
                    * (0.38 + CGFloat((peakHash >> 24) % 5) * 0.04)
                let inward = radius + 3
                let jitter = (CGFloat(peakHash % 71) / 71 - 0.5) * 1.5
                let point: CGPoint
                switch rim {
                case .north:
                    point = CGPoint(
                        x: terrainBounds.minX + along + jitter,
                        y: terrainBounds.minY + inward
                    )
                case .west:
                    point = CGPoint(
                        x: terrainBounds.minX + inward,
                        y: terrainBounds.minY + along + jitter
                    )
                }

                let candidate = Mountain(
                    x: point.x,
                    y: point.y,
                    height: height,
                    radius: radius
                )
                let safeTerrain = terrainBounds.insetBy(dx: 2, dy: 2)
                let clearsPlots = plotKeepouts.allSatisfy {
                    !$0.insetBy(
                        dx: -radius * 0.7,
                        dy: -radius * 0.7
                    ).intersects(candidate.footprint)
                }
                let clearsInfrastructure = streets.allSatisfy {
                    Self.polylineDistance(from: point, to: $0) > radius + 3.5
                } && Self.polylineDistance(
                    from: point,
                    to: scape.river
                ) > radius + 4
                let clearsMountains = mountains.allSatisfy {
                    hypot($0.x - point.x, $0.y - point.y)
                        >= ($0.radius + radius) * 0.9
                }

                if safeTerrain.contains(candidate.footprint),
                   clearsPlots,
                   clearsInfrastructure,
                   clearsMountains {
                    mountains.append(candidate)
                    // Irregular stride: occasional tight clusters and open
                    // gaps break the fence-post rhythm of a fixed pitch.
                    along += radius * 2 * (0.72 + CGFloat((peakHash >> 8) % 61) / 61 * 0.85)
                } else {
                    along += 1.5
                }
            }
        }
        // Interior relief stays low and wooded; all true peaks remain on the
        // far horizon bands.
        var hills: [Hill] = []
        for slot in 0..<22 {
            let slotHash = UInt(bitPattern: Self.forestHash("relief-\(slot)"))
            let px = terrainBounds.minX + 5
                + CGFloat(slotHash % 997) / 997 * (terrainBounds.width - 10)
            let py = terrainBounds.minY + 5
                + CGFloat((slotHash >> 10) % 991) / 991
                * (terrainBounds.height - 10)
            let point = CGPoint(x: px, y: py)
            let radius = 3.5 + CGFloat((slotHash >> 24) % 5) * 0.7
            let height = radius
                * (0.32 + CGFloat((slotHash >> 28) % 3) * 0.05)
            guard !plotKeepouts.contains(where: {
                $0.insetBy(dx: -2, dy: -2).contains(point)
            }),
            streets.allSatisfy({
                Self.polylineDistance(from: point, to: $0) > radius + 2.5
            }),
            Self.polylineDistance(from: point, to: scape.river) > radius + 3,
            !deckKeepout.insetBy(dx: -3, dy: -3).contains(point),
            !titanKeepout.insetBy(dx: -radius, dy: -radius).contains(point),
            mountains.allSatisfy({
                hypot($0.x - point.x, $0.y - point.y)
                    > $0.radius + radius + 1
            }),
            hills.allSatisfy({
                hypot($0.x - point.x, $0.y - point.y)
                    > ($0.radius + radius) * 0.8
            })
            else { continue }
            hills.append(Hill(
                x: px,
                y: py,
                radius: radius,
                height: height
            ))
        }
        self.hills = hills.sorted {
            ($0.x + $0.y) != ($1.x + $1.y) ? ($0.x + $0.y) < ($1.x + $1.y) : $0.x < $1.x
        }
        self.mountains = mountains.sorted {
            ($0.x + $0.y) != ($1.x + $1.y) ? ($0.x + $0.y) < ($1.x + $1.y) : $0.x < $1.x
        }
        let forestClusterRadius: CGFloat = min(
            15,
            max(11, min(terrainBounds.width, terrainBounds.height) * 0.12)
        )
        let forestCenterSpacing = forestClusterRadius * 2.15
        let forestBounds = terrainBounds.insetBy(
            dx: max(3, forestClusterRadius * 0.45),
            dy: max(3, forestClusterRadius * 0.45)
        )
        func acceptsWoodlandPoint(_ point: CGPoint) -> Bool {
            terrainBounds.insetBy(dx: 1.5, dy: 1.5).contains(point)
                && !plotKeepouts.contains(where: { $0.contains(point) })
                && !deckKeepout.contains(point)
                && !riverKeepout.contains(point)
                && !titanKeepout.contains(point)
                && Self.polylineDistance(from: point, to: scape.river) > 3
                && !scape.plazas.contains(where: {
                    abs($0.x - point.x) < 4 && abs($0.y - point.y) < 4
                })
                && streets.allSatisfy({
                    Self.polylineDistance(from: point, to: $0) > 3.5
                })
                && mountains.allSatisfy({
                    hypot($0.x - point.x, $0.y - point.y) > $0.radius + 4
                })
        }

        var forest: [Tree] = []
        var successfulClusterCenters: [CGPoint] = []
        for candidate in 0..<96 {
            guard successfulClusterCenters.count < 3 else { break }
            let clusterHash = UInt(bitPattern: Self.forestHash(
                "forest-destination-\(candidate)"
            ))
            let center = CGPoint(
                x: forestBounds.minX
                    + CGFloat(clusterHash % 997) / 997 * forestBounds.width,
                y: forestBounds.minY
                    + CGFloat((clusterHash >> 10) % 991) / 991 * forestBounds.height
            )
            guard acceptsWoodlandPoint(center),
                  successfulClusterCenters.allSatisfy({
                      hypot($0.x - center.x, $0.y - center.y) >= forestCenterSpacing
                  })
            else { continue }

            let treeCount = 132 + Int((clusterHash >> 20) % 24)
            let ovalScale = 0.72
                + CGFloat((clusterHash >> 26) % 9) / 100
            var clusterTrees: [Tree] = []
            clusterTrees.reserveCapacity(treeCount)
            for index in 0..<treeCount {
                let treeHash = UInt(bitPattern: Self.forestHash(
                    "forest-tree-\(candidate)-\(index)"
                ))
                let angle = CGFloat.pi * 2
                    * CGFloat(treeHash % 4_091) / 4_091
                let radius = forestClusterRadius
                    * sqrt(CGFloat((treeHash >> 12) % 4_093) / 4_093)
                let point = CGPoint(
                    x: center.x + cos(angle) * radius,
                    y: center.y + sin(angle) * radius * ovalScale
                )
                guard acceptsWoodlandPoint(point) else { continue }
                clusterTrees.append(Tree(
                    x: point.x,
                    y: point.y,
                    size: 2.7
                        + CGFloat((treeHash >> 24) % 71) / 71 * 1.7
                ))
            }
            guard clusterTrees.count >= 68 else { continue }
            successfulClusterCenters.append(center)
            forest.append(contentsOf: clusterTrees)
        }

        let landmarkSeed = forest.max { lhs, rhs in
            func plotClearance(_ tree: Tree) -> CGFloat {
                plotKeepouts.map { rect in
                    hypot(tree.x - rect.midX, tree.y - rect.midY)
                }.min() ?? 0
            }
            return plotClearance(lhs) < plotClearance(rhs)
        } ?? Tree(x: terrainBounds.minX + 8, y: terrainBounds.minY + 8, size: 1)
        let landmark = Tree(x: landmarkSeed.x, y: landmarkSeed.y, size: 22)
        forest.removeAll {
            hypot($0.x - landmark.x, $0.y - landmark.y) < 8
        }
        forest.append(landmark)

        var campgrounds: [Campground] = []
        for (index, center) in successfulClusterCenters.enumerated() {
            guard campgrounds.count < 2 else { break }
            let distanceFromLandmark = hypot(
                center.x - landmark.x,
                center.y - landmark.y
            )
            let surroundingTreeCount = forest.reduce(into: 0) { count, tree in
                let distance = hypot(tree.x - center.x, tree.y - center.y)
                if distance >= 3.2, distance <= 9.5 {
                    count += 1
                }
            }
            guard distanceFromLandmark >= max(14, forestClusterRadius * 1.05),
                  !titanKeepout.insetBy(dx: -6.5, dy: -6.5).contains(center),
                  surroundingTreeCount >= 16,
                  campgrounds.allSatisfy({
                      hypot(
                          $0.center.x - center.x,
                          $0.center.y - center.y
                      ) >= forestClusterRadius * 1.75
                  })
            else { continue }

            let siteHash = UInt(bitPattern: Self.forestHash(
                "campground-\(index)"
            ))
            campgrounds.append(Campground(
                center: center,
                heading: CGFloat(siteHash % 6_283) / 1_000,
                tentCount: 2 + Int((siteHash >> 13) % 2),
                seed: Int(siteHash & UInt(Int.max))
            ))
        }
        let clearingRadius: CGFloat = 2.8
        forest.removeAll { tree in
            campgrounds.contains {
                hypot(tree.x - $0.center.x, tree.y - $0.center.y)
                    < clearingRadius
            }
        }
        self.campgrounds = campgrounds
        self.giantTree = landmark
        self.forest = forest.sorted {
            ($0.x + $0.y) != ($1.x + $1.y) ? ($0.x + $0.y) < ($1.x + $1.y) : $0.x < $1.x
        }
        let minX = (terrainBounds.minX / 10).rounded(.down) * 10
        let maxX = (terrainBounds.maxX / 10).rounded(.up) * 10
        let minY = (terrainBounds.minY / 10).rounded(.down) * 10
        let maxY = (terrainBounds.maxY / 10).rounded(.up) * 10
        self.gridWorldBounds = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        var grid = Path()
        for value in stride(from: minX, through: maxX, by: 10) {
            grid.move(to: IsoProjection.project(value, minY))
            grid.addLine(to: IsoProjection.project(value, maxY))
        }
        for value in stride(from: minY, through: maxY, by: 10) {
            grid.move(to: IsoProjection.project(minX, value))
            grid.addLine(to: IsoProjection.project(maxX, value))
        }
        self.grid = grid
        self.river = Self.closedPath(scape.river.map { IsoProjection.project($0.0, $0.1) })
        self.riverIsland = Self.closedPath(CityScape.riverIslandPolygon().map { IsoProjection.project($0.0, $0.1) })

        var roads: [RoadStrip] = []
        Self.appendRoadStrips(for: scape.avenue, halfWidth: 3.0, to: &roads)
        for plot in scape.plots {
            if let entryPath = scape.entryPath(for: plot.id) {
                Self.appendRoadStrips(for: entryPath, halfWidth: 1.5, isCivicEntry: plot.isCivic, to: &roads)
            }
        }
        self.roads = roads

        var localStreets: [CulledPath] = []
        var laneMarkings: [CulledPath] = []
        var sidewalks: [CulledPath] = []
        var curbs = Path()
        Self.appendSidewalks(for: scape.avenue, roadHalfWidth: 3.0, to: &sidewalks, curbs: &curbs)
        for street in scape.localStreets {
            Self.appendSidewalks(for: street, roadHalfWidth: 0.5, to: &sidewalks, curbs: &curbs)
        }
        let civicStreetFloorY = scape.worksGate.map { $0.y - 0.5 }
        for street in scape.localStreets {
            let points = street.map { IsoProjection.project($0.0, $0.1, 0.05) }
            let bounds = Self.bounds(for: points)
            var streetPath = Path()
            streetPath.addLines(points)
            let isCivicStreet = civicStreetFloorY.map { floorY in
                street.contains { $0.1 >= floorY }
            } ?? false
            localStreets.append(CulledPath(path: streetPath, bounds: bounds, isCivic: isCivicStreet))

            let lanePath = Self.laneMarkings(for: street)
            laneMarkings.append(CulledPath(path: lanePath, bounds: bounds, isCivic: isCivicStreet))
        }
        self.localStreets = localStreets
        self.laneMarkings = laneMarkings
        self.sidewalks = sidewalks
        self.curbs = curbs

        self.blockOutlines = scape.blocks.map { block in
            let bounds = CGRect(x: block.bounds.x, y: block.bounds.y, width: block.bounds.w, height: block.bounds.d)
            let corners = [
                IsoProjection.project(bounds.minX, bounds.minY, 0.15),
                IsoProjection.project(bounds.maxX, bounds.minY, 0.15),
                IsoProjection.project(bounds.maxX, bounds.maxY, 0.15),
                IsoProjection.project(bounds.minX, bounds.maxY, 0.15),
            ]
            return CulledPath(path: Self.closedPath(corners), bounds: Self.bounds(for: corners))
        }

        let deck = scape.bridgeDeck
        let x = deck.min.0, y = deck.min.1, w = deck.max.0 - deck.min.0, d = deck.max.1 - deck.min.1, h: CGFloat = 0.5
        let a = IsoProjection.project(x, y, h), b = IsoProjection.project(x + w, y, h), c = IsoProjection.project(x + w, y + d, h), e = IsoProjection.project(x, y + d, h)
        let b0 = IsoProjection.project(x + w, y), c0 = IsoProjection.project(x + w, y + d), e0 = IsoProjection.project(x, y + d)
        self.bridgeTop = Self.closedPath([a, b, c, e])
        self.bridgeSoutheast = Self.closedPath([b, b0, c0, c])
        self.bridgeSouthwest = Self.closedPath([e, c, c0, e0])
        var avenuePath = Path()
        let avenuePoints = scape.avenue.map { IsoProjection.project($0.0, $0.1, 0.06) }
        if let first = avenuePoints.first {
            avenuePath.move(to: first)
            avenuePath.addLines(Array(avenuePoints.dropFirst()))
        }
        self.avenuePath = avenuePath
        self.renderBoundsByPlotID = Dictionary(uniqueKeysWithValues: scape.plots.map { plot in
            (plot.id, Self.renderBounds(for: plot))
        })
        var occluders = scape.plots.flatMap { plot in
            plot.buildings.map { building in
                let bx = plot.x + building.ox
                let by = plot.y + building.oy
                let points = [
                    IsoProjection.project(bx, by, building.h),
                    IsoProjection.project(bx + building.bw, by, building.h),
                    IsoProjection.project(bx + building.bw, by, 0),
                    IsoProjection.project(bx + building.bw, by + building.bd, 0),
                    IsoProjection.project(bx, by + building.bd, 0),
                    IsoProjection.project(bx, by + building.bd, building.h),
                ]
                return CachedOccluder(
                    bounds: Self.bounds(for: points),
                    silhouette: Self.closedPath(points),
                    rightWallX: bx + building.bw - 0.05,
                    frontWallY: by + building.bd - 0.05,
                    plotID: plot.id,
                    revealStage: building.revealStage,
                    tierCount: max(1, building.tiers.count)
                )
            }
        }
        occluders += mountains.flatMap { mountain -> [CachedOccluder] in
            func massif(
                _ geometry: CityMountainGeometry,
                x: CGFloat,
                y: CGFloat,
                radius: CGFloat
            ) -> CachedOccluder {
                CachedOccluder(
                    bounds: geometry.bounds,
                    silhouette: geometry.outlinePath,
                    rightWallX: x + radius - 0.05,
                    frontWallY: y + radius - 0.05,
                    plotID: "terrain-mountain",
                    revealStage: 0
                )
            }
            return [
                massif(mountain.geometry, x: mountain.x, y: mountain.y, radius: mountain.radius),
                massif(
                    mountain.companionGeometry,
                    x: mountain.companionX,
                    y: mountain.companionY,
                    radius: mountain.companionRadius
                ),
            ]
        }
        let titanGeometry = CityRenderer.sleepingTitanGeometry(worldBounds: terrainBounds)
        occluders += titanGeometry.groundedSolids.map { Self.titanOccluder(solid: $0) }
        func treeOccluder(_ tree: Tree, plotID: String) -> CachedOccluder {
            let half = tree.size * 0.35
            let bx = tree.x - half
            let by = tree.y - half
            let points = [
                IsoProjection.project(bx, by, tree.size),
                IsoProjection.project(bx + half * 2, by, tree.size),
                IsoProjection.project(bx + half * 2, by, 0),
                IsoProjection.project(bx + half * 2, by + half * 2, 0),
                IsoProjection.project(bx, by + half * 2, 0),
                IsoProjection.project(bx, by + half * 2, tree.size),
            ]
            return CachedOccluder(
                bounds: Self.bounds(for: points),
                silhouette: Self.closedPath(points),
                rightWallX: bx + half * 2 - 0.05,
                frontWallY: by + half * 2 - 0.05,
                plotID: plotID,
                revealStage: tree.revealStage
            )
        }
        occluders += forest
            .filter { $0 != landmark && $0.size >= 3 }
            .map { treeOccluder($0, plotID: "terrain-forest") }
        occluders.append(treeOccluder(landmark, plotID: "terrain-giant-tree"))
        self.occluders = occluders
        self.nonTitanOccluders = occluders.filter { $0.plotID != "titan" }

        // Placement awareness: register woodland + campgrounds alongside the
        // scape-derived footprints, then resolve props and parked cars once.
        var occupancy = CityOccupancy(scape: scape)
        for tree in self.forest {
            occupancy.register(center: (tree.x, tree.y), half: max(0.3, tree.size * 0.25), tag: .tree)
        }
        occupancy.register(center: (self.giantTree.x, self.giantTree.y), half: max(0.5, self.giantTree.size * 0.3), tag: .tree)
        for campground in self.campgrounds {
            occupancy.register(center: (campground.center.x, campground.center.y), half: 6.5, tag: .campground)
        }
        for mountain in self.mountains {
            occupancy.register(
                center: (mountain.x, mountain.y),
                half: mountain.radius + 1,
                tag: .terrain
            )
            occupancy.register(
                center: (mountain.companionX, mountain.companionY),
                half: mountain.companionRadius + 1,
                tag: .terrain
            )
        }
        occupancy.register(rect: titanKeepout, tag: .terrain)
        self.placement = CityPlacementResolver.resolve(
            scape: scape,
            occupancy: &occupancy,
            groundBounds: terrainBounds
        )
        self.occupancy = occupancy
    }

    private static func appendRoadStrips(
        for path: [(CGFloat, CGFloat)],
        halfWidth: CGFloat,
        isCivicEntry: Bool = false,
        to roads: inout [RoadStrip]
    ) {
        for pair in zip(path, path.dropFirst()) {
            let dx = pair.1.0 - pair.0.0, dy = pair.1.1 - pair.0.1
            let length = max(1, hypot(dx, dy))
            let nx = -dy / length * halfWidth, ny = dx / length * halfWidth
            let points = [(pair.0.0 + nx, pair.0.1 + ny), (pair.1.0 + nx, pair.1.1 + ny), (pair.1.0 - nx, pair.1.1 - ny), (pair.0.0 - nx, pair.0.1 - ny)].map { IsoProjection.project($0.0, $0.1) }
            let isNorthCrossing = !isCivicEntry && halfWidth >= 2.5 && (
                (pair.0 == (60, 60) && pair.1 == (60, 76))
                    || (pair.0 == (60, 76) && pair.1 == (78, 76))
                    || (pair.0 == (78, 76) && pair.1 == (78, 90))
            )
            roads.append(RoadStrip(
                fill: closedPath(points),
                outline: closedPath(points),
                isCivicEntry: isCivicEntry,
                isNorthRiverCrossing: isNorthCrossing
            ))
        }
    }

    private static func appendSidewalks(for street: [(CGFloat, CGFloat)], roadHalfWidth: CGFloat, to sidewalks: inout [CulledPath], curbs: inout Path) {
        for side: CGFloat in [-1, 1] {
            var strip = Path()
            var projectedPoints: [CGPoint] = []
            for (start, end) in zip(street, street.dropFirst()) {
                let dx = end.0 - start.0, dy = end.1 - start.1
                let length = hypot(dx, dy)
                guard length > 0 else { continue }
                let nx = -dy / length, ny = dx / length
                let centerOffset = (roadHalfWidth + 0.33) * side
                let inner = centerOffset - 0.175, outer = centerOffset + 0.175
                let quad = [
                    IsoProjection.project(start.0 + nx * inner, start.1 + ny * inner, 0.03),
                    IsoProjection.project(end.0 + nx * inner, end.1 + ny * inner, 0.03),
                    IsoProjection.project(end.0 + nx * outer, end.1 + ny * outer, 0.03),
                    IsoProjection.project(start.0 + nx * outer, start.1 + ny * outer, 0.03),
                ]
                strip.addLines(quad)
                strip.closeSubpath()
                projectedPoints.append(contentsOf: quad)

                let curbOffset = (roadHalfWidth + 0.08) * side
                curbs.move(to: IsoProjection.project(start.0 + nx * curbOffset, start.1 + ny * curbOffset, 0.04))
                curbs.addLine(to: IsoProjection.project(end.0 + nx * curbOffset, end.1 + ny * curbOffset, 0.04))
            }
            guard !projectedPoints.isEmpty else { continue }
            sidewalks.append(CulledPath(path: strip, bounds: bounds(for: projectedPoints)))
        }
    }

    private static func laneMarkings(for path: [(CGFloat, CGFloat)]) -> Path {
        var markings = Path()
        for pair in zip(path, path.dropFirst()) {
            let dx = pair.1.0 - pair.0.0
            let dy = pair.1.1 - pair.0.1
            let length = hypot(dx, dy)
            guard length > 0 else { continue }
            let ux = dx / length
            let uy = dy / length
            for distance in stride(from: CGFloat(0.8), to: length, by: 2.4) {
                markings.move(to: IsoProjection.project(pair.0.0 + ux * distance, pair.0.1 + uy * distance, 0.07))
                markings.addLine(to: IsoProjection.project(pair.0.0 + ux * min(distance + 0.9, length), pair.0.1 + uy * min(distance + 0.9, length), 0.07))
            }
        }
        return markings
    }


    private static func forestHash(_ value: String) -> Int {
        value.utf8.reduce(2_166_136_261) { ($0 ^ Int($1)) &* 16_777_619 }
    }

    /// Shortest distance from a world point to a world polyline.
    private static func polylineDistance(from point: CGPoint, to line: [(CGFloat, CGFloat)]) -> CGFloat {
        guard let first = line.first else { return .greatestFiniteMagnitude }
        guard line.count > 1 else { return hypot(point.x - first.0, point.y - first.1) }
        var best = CGFloat.greatestFiniteMagnitude
        for index in 0..<(line.count - 1) {
            let a = line[index], b = line[index + 1]
            let abx = b.0 - a.0, aby = b.1 - a.1
            let lengthSquared = abx * abx + aby * aby
            let t = lengthSquared > 0
                ? min(max(((point.x - a.0) * abx + (point.y - a.1) * aby) / lengthSquared, 0), 1)
                : 0
            best = min(best, hypot(point.x - (a.0 + abx * t), point.y - (a.1 + aby * t)))
        }
        return best
    }

    private static func worldBounds(for scape: CityScape) -> CGRect {
        var bounds = scape.plots.reduce(CGRect.null) { bounds, plot in
            bounds.union(CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d))
        }
        let deck = scape.bridgeDeck
        let contextPoints = scape.avenue + scape.river + [
            deck.min,
            (deck.max.0, deck.min.1),
            deck.max,
            (deck.min.0, deck.max.1),
        ]
        for point in contextPoints {
            bounds = bounds.union(CGRect(x: point.0, y: point.1, width: 0, height: 0))
        }
        return bounds
    }

    private static func closedPath(_ points: [CGPoint]) -> Path {
        var path = Path()
        path.addLines(points)
        path.closeSubpath()
        return path
    }

    private static func bounds(for points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .null }
        return points.dropFirst().reduce(CGRect(origin: first, size: .zero)) {
            $0.union(CGRect(origin: $1, size: .zero))
        }
    }

    private static func renderBounds(for plot: CityPlot) -> CGRect {
        let maximumHeight = max(10, plot.buildings.map { $0.h * constructionGrowScaleMaximum }.max() ?? 0)
        return bounds(for: [
            IsoProjection.project(plot.x, plot.y),
            IsoProjection.project(plot.x + plot.w, plot.y),
            IsoProjection.project(plot.x, plot.y + plot.d),
            IsoProjection.project(plot.x + plot.w, plot.y + plot.d),
            IsoProjection.project(plot.x, plot.y, maximumHeight),
            IsoProjection.project(plot.x + plot.w, plot.y, maximumHeight),
            IsoProjection.project(plot.x, plot.y + plot.d, maximumHeight),
            IsoProjection.project(plot.x + plot.w, plot.y + plot.d, maximumHeight),
        ])
    }
}

private final class HoverState {
    var point: CGPoint?
    var plotID: String?
    var lastInteraction = Date()
}


enum CitySceneHitTest {
    /// Nearest tree whose canopy sits under the tap: forest, river-island
    /// and plot trees. Returns the canopy's world point for the leaf burst.
    static func tree(
        at screenPoint: CGPoint,
        in scape: CityScape,
        staticPaths: CitySceneStaticPaths,
        camera: CityCamera
    ) -> (x: CGFloat, y: CGFloat, z: CGFloat)? {
        let hitRadius = min(26, max(8, 1.3 * IsoProjection.s * camera.scale))
        var best: (point: (x: CGFloat, y: CGFloat, z: CGFloat), depth: CGFloat)?
        func consider(_ tree: Tree, baseZ: CGFloat) {
            let canopyZ = baseZ + 0.9 + (0.65 + tree.size * 0.6) * 0.6
            let center = camera.apply(IsoProjection.project(tree.x, tree.y, canopyZ))
            guard hypot(screenPoint.x - center.x, screenPoint.y - center.y) <= hitRadius else { return }
            let depth = tree.x + tree.y
            if best == nil || depth > best!.depth {
                best = ((tree.x, tree.y, canopyZ), depth)
            }
        }
        for tree in staticPaths.forest { consider(tree, baseZ: 0) }
        for tree in CityRenderer.riverIslandTrees { consider(tree, baseZ: 0) }
        for plot in scape.plots where !plot.isCivic && plot.mode != .closed {
            for tree in plot.trees { consider(tree, baseZ: 0.7) }
        }
        return best?.point
    }

    /// The nearest parked car under the tap.
    static func parkedCar(
        at screenPoint: CGPoint,
        staticPaths: CitySceneStaticPaths,
        camera: CityCamera
    ) -> CityPlacementPlan.ParkedCar? {
        let hitRadius = min(22, max(8, 1.2 * IsoProjection.s * camera.scale))
        return staticPaths.placement.parkedCars
            .filter { car in
                let center = camera.apply(IsoProjection.project(car.x, car.y, 0.4))
                return hypot(screenPoint.x - center.x, screenPoint.y - center.y) <= hitRadius
            }
            .max { $0.x + $0.y < $1.x + $1.y }
    }

    static func plot(at screenPoint: CGPoint, in scape: CityScape, camera: CityCamera) -> CityPlot? {
        let world = IsoProjection.unproject(camera.invert(screenPoint))
        return scape.plots
            .filter {
                CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.d)
                    .contains(CGPoint(x: world.x, y: world.y))
            }
            .max {
                IsoProjection.sortKey(x: $0.x, y: $0.y) <
                    IsoProjection.sortKey(x: $1.x, y: $1.y)
            }
    }

    /// The walker under the pointer: the nearest agent whose body centre
    /// projects within 8pt.
    static func agent(
        at screenPoint: CGPoint,
        frames: [CityAgentFrame],
        camera: CityCamera
    ) -> CityAgentFrame? {
        var best: (frame: CityAgentFrame, distance: CGFloat)?
        for frame in frames {
            let position = camera.apply(IsoProjection.project(frame.x, frame.y, frame.z + CityRenderer.humanWorldHeight / 2))
            let distance = hypot(screenPoint.x - position.x, screenPoint.y - position.y)
            guard distance <= 8, distance < (best?.distance ?? .infinity) else { continue }
            best = (frame, distance)
        }
        return best?.frame
    }

    @MainActor
    static func kaijuHit(
        at screenPoint: CGPoint,
        scape: CityScape,
        staticPaths: CitySceneStaticPaths,
        date: Date,
        reduceMotion: Bool,
        camera: CityCamera,
        pendingCount: Int = 0
    ) -> Bool {
        let vitals = CityRenderer.clusterVitals(scape: scape, pendingCount: pendingCount)
        let kaiju = CityWhimsy.kaijuPose(
            date: date,
            reduceMotion: reduceMotion,
            bounds: staticPaths.groundWorldBounds,
            energy: vitals.allocationFraction
        )
        let worldRect = CityCreatureGeometry.kaijuProjectedBounds(for: kaiju)
        let screenOrigin = camera.apply(worldRect.origin)
        let screenRect = CGRect(
            x: screenOrigin.x,
            y: screenOrigin.y,
            width: worldRect.width * camera.scale,
            height: worldRect.height * camera.scale
        ).insetBy(dx: -12, dy: -12)
        return screenRect.contains(screenPoint)
    }

    @MainActor
    static func titanHit(
        at screenPoint: CGPoint,
        scape: CityScape,
        staticPaths: CitySceneStaticPaths,
        wake: Double,
        date: Date,
        reduceMotion: Bool,
        camera: CityCamera,
        spriteAtlas: CitySpriteAtlas = .shared
    ) -> Bool {
        let golemSeconds = date.timeIntervalSinceReferenceDate
        let golemBreath: CGFloat = reduceMotion ? 0.5 : CGFloat(0.5 + 0.5 * sin(golemSeconds * 0.9))
        let golemPose = CityRenderer.sleepingTitanGeometry(
            worldBounds: staticPaths.groundWorldBounds,
            wake: CGFloat(wake),
            breath: golemBreath
        )
        let hasTitan = CityRenderer.hasTitanSprite(in: spriteAtlas)
        let offset = hasTitan
            ? CityRenderer.titanSpriteWorldOffset(for: golemPose, scape: scape, staticPaths: staticPaths, spriteAtlas: spriteAtlas)
            : .zero
        let worldRect = golemPose.renderBounds.offsetBy(
            dx: (offset.width - offset.height) * IsoProjection.s,
            dy: (offset.width + offset.height) * IsoProjection.fy
        )
        let screenOrigin = camera.apply(worldRect.origin)
        let screenRect = CGRect(
            x: screenOrigin.x,
            y: screenOrigin.y,
            width: worldRect.width * camera.scale,
            height: worldRect.height * camera.scale
        ).insetBy(dx: -8, dy: -8)
        return screenRect.contains(screenPoint)
    }

    @MainActor
    static func picnicOrCorgiPlotID(
        at screenPoint: CGPoint,
        in scape: CityScape,
        staticPaths: CitySceneStaticPaths,
        date: Date = Date(timeIntervalSinceReferenceDate: 0),
        reduceMotion: Bool = false,
        camera: CityCamera
    ) -> String? {
        let lod = CityDetailLevel(scale: camera.scale, band: ZoomBand(scale: camera.scale))
        guard CityRenderer.dynamicActorOpacity(lod: lod) > 0 else { return nil }
        let hitRadius = min(22, max(10, 1.35 * IsoProjection.s * camera.scale))
        let time = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        for plot in scape.plots where !plot.isCivic && plot.mode != .closed {
            guard let scene = staticPaths.placement.activities[plot.id],
                  let targetWorld = CityRenderer.activityCorgiWorldPoint(
                      scene: scene,
                      plotID: plot.id,
                      time: time,
                      z: scene.z + 0.35
                  ) else { continue }
            let center = camera.apply(targetWorld)
            if hypot(screenPoint.x - center.x, screenPoint.y - center.y) <= hitRadius {
                return plot.id
            }
        }
        return nil
    }
}


struct WindowVisibilityState: Sendable {
    /// Capture harnesses host the panel in a window the session may never
    /// composite (locked or sleeping display); they pin visibility here.
    nonisolated(unsafe) static var captureOverride: Bool?

    private(set) var isVisible = true

    mutating func update(occlusionState: NSWindow.OcclusionState) {
        isVisible = Self.captureOverride ?? occlusionState.contains(.visible)
    }

    /// Off every window, nothing is on screen.
    mutating func detach() {
        isVisible = Self.captureOverride ?? false
    }
}

enum CityRenderUpdatePolicy: Equatable {
    case liveTimelines
    case frozenCanvases

    init(isWindowVisible: Bool, isObscured: Bool = false) {
        self = isWindowVisible && !isObscured ? .liveTimelines : .frozenCanvases
    }
}
enum CityBaseInvalidation: Equatable {
    case geometry
    case palette
    case displayScale
    case visibility
    case viewport
    case camera
}

enum CitySceneRenderPolicy {
    static func liveCadence(reduceMotion: Bool) -> TimeInterval {
        reduceMotion ? 1 : 1 / 12
    }

    static func baseDelay(for invalidation: CityBaseInvalidation, isVisible: Bool) -> Duration? {
        guard isVisible else { return nil }
        return invalidation == .camera ? CityBaseLayerPolicy.cameraSettleDelay : .zero
    }
}

extension CityBaseRenderKey {
    static func make(
        scape: CityScape, geometrySignature: String, stages: [String: Int],
        viewport: CGSize, displayScale: CGFloat, paletteBucket: Int, camera: CityCamera, band: ZoomBand
    ) -> Self {
        Self(
            geometrySignature: "\(geometrySignature)|occupancy:\(CityWindows.occupancySignature(for: scape))",
            densitySignature: CityDensity.signature(stages: stages),
            viewport: viewport,
            displayScale: displayScale,
            paletteBucket: paletteBucket,
            camera: camera,
            band: band
        )
    }
}

struct CityCameraFlight: Equatable {
    static let duration: TimeInterval = 0.28
    let from: CityCamera
    let to: CityCamera
    let start: Date

    func camera(at date: Date) -> CityCamera {
        let t = CGFloat(date.timeIntervalSince(start) / Self.duration)
        guard t > 0 else { return from }
        guard t < 1 else { return to }
        let blend = t * t * (3 - 2 * t)
        return CityCamera(
            scale: from.scale + (to.scale - from.scale) * blend,
            translation: CGSize(
                width: from.translation.width + (to.translation.width - from.translation.width) * blend,
                height: from.translation.height + (to.translation.height - from.translation.height) * blend
            )
        )
    }
}


struct WindowVisibilityReader: NSViewRepresentable {
    @Binding var isVisible: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(isVisible: $isVisible)
    }

    func makeNSView(context: Context) -> VisibilityTrackingView {
        let view = VisibilityTrackingView()
        view.onWindowChanged = { [weak coordinator = context.coordinator] window in
            coordinator?.observe(window: window)
        }
        return view
    }

    func updateNSView(_ view: VisibilityTrackingView, context: Context) {
        context.coordinator.isVisible = $isVisible
    }

    @MainActor
    final class Coordinator: NSObject {
        var isVisible: Binding<Bool>
        private var state = WindowVisibilityState()
        private weak var window: NSWindow?

        init(isVisible: Binding<Bool>) {
            self.isVisible = isVisible
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        func observe(window: NSWindow?) {
            NotificationCenter.default.removeObserver(self)
            self.window = window
            guard let window else {
                // Detached, the view gets no further occlusion notices; it must not go on reading as visible.
                state.detach()
                isVisible.wrappedValue = state.isVisible
                return
            }
            updateVisibility(for: window)
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(occlusionStateDidChange),
                name: NSWindow.didChangeOcclusionStateNotification,
                object: window
            )
        }

        @objc private func occlusionStateDidChange() {
            guard let window else { return }
            updateVisibility(for: window)
        }

        private func updateVisibility(for window: NSWindow) {
            state.update(occlusionState: window.occlusionState)
            isVisible.wrappedValue = state.isVisible
        }
    }

    final class VisibilityTrackingView: NSView {
        var onWindowChanged: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindowChanged?(window)
        }
    }
}


/// The diorama's tie to the Router tab: the shortlist to stake out on the
/// ground, and the chip that shows, hides and explains it.
struct CityRouteLink {
    /// `nil` until the router has answered.
    var route: CityRoute?
    var isShown: Binding<Bool>
    /// Opens the Router tab on the same question.
    var open: () -> Void
}

struct CitySceneView: View {
    let store: ClusterStore
    let palette: AppPalette
    let isObscured: Bool
    @Binding var selectedPlotID: String?
    @Binding var focusPlotID: String?
    let identity: ClusterIdentity
    /// `nil` when no router is in reach; the diorama then carries no route chip.
    let routeLink: CityRouteLink?

    init(
        store: ClusterStore, palette: AppPalette, isObscured: Bool = false,
        selectedPlotID: Binding<String?> = .constant(nil), focusPlotID: Binding<String?> = .constant(nil),
        identity: ClusterIdentity = ClusterIdentity(), routeLink: CityRouteLink? = nil
    ) {
        self.store = store
        self.palette = palette
        self.isObscured = isObscured
        self._selectedPlotID = selectedPlotID
        self._focusPlotID = focusPlotID
        self.identity = identity
        self.routeLink = routeLink
    }

    private static let initialScape = CityScape.build(snapshot: .empty)

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @AppStorage("refreshInterval") private var refreshInterval = 60
    @AppStorage("cityCycleDemo") private var cityCycleDemo = false
    @State private var director = CityDirector()
    @State private var camera = CityCamera(scale: 1, translation: .zero)
    @State private var cameraFlight: CityCameraFlight?
    @State private var band: ZoomBand = .province
    @State private var fittedCamera: CityCamera?
    @State private var isDragging = false
    @State private var lastDragTranslation = CGSize.zero
    @State private var lastMagnification: CGFloat = 1
    @State private var viewportSize = CGSize.zero
    @State private var hover = HoverState()
    @State private var interactionStartDate: Date?
    @FocusState private var isSceneFocused: Bool
    @State private var bubble: Bubble?
    @State private var scape = CitySceneView.initialScape
    @State private var scapeGeometrySignature = CityScape.geometrySignature(of: .empty)
    @State private var staticPaths = CitySceneStaticPaths(scape: CitySceneView.initialScape)
    @State private var scapeGeneratedAt: Date?
    @State private var isWindowVisible = true
    @State private var frozenRenderDate = Date()
    @State private var frozenCamera = CityCamera(scale: 1, translation: .zero)
    @State private var frozenQueues: (gpu: [PendingJob], cpu: [PendingJob]) = ([], [])
    @State private var baseCoordinator = CityBaseRenderCoordinator()


    private struct Bubble: Identifiable {
        let plotID: String
        let agentID: String
        let text: String
        let shownAt: Date
        var id: String { "\(plotID)-\(shownAt.timeIntervalSinceReferenceDate)" }
    }

    func hud(for plot: CityPlot, isStale: Bool = false, now: Date = Date(), viewportHeight: CGFloat = 600) -> CityHUDView {
        CityHUDView(
            plot: plot,
            isStale: isStale,
            lastSuccessfulAt: store.lastSuccessfulAt,
            sshHost: store.activeSource?.sshHost ?? "",
            palette: palette,
            identity: identity,
            availableHeight: viewportHeight,
            gpuTelemetry: store.gpuTelemetry,
            showsSSHCommand: store.activeSource?.usesSSH == true && !store.isStatusPageFallback,
            showsTelemetry: !store.gpuTelemetry.isEmpty,
            now: now,
            onDismiss: { selectedPlotID = nil }
        )
    }

    private var isSceneLive: Bool {
        CityRenderUpdatePolicy(isWindowVisible: isWindowVisible, isObscured: isObscured) == .liveTimelines
    }

    private var queues: (gpu: [PendingJob], cpu: [PendingJob]) {
        (store.snapshot.gpuPending, store.snapshot.allCPUPending)
    }

    var body: some View {
        // Observe frame publication in the scene, not inside TimelineView's
        // separately evaluated content closure.
        let baseFrame = baseCoordinator.frame
        GeometryReader { proxy in
            Group {
                if isSceneLive {
                    TimelineView(.periodic(from: .now, by: cameraFlight == nil
                        ? CitySceneRenderPolicy.liveCadence(reduceMotion: reduceMotion)
                        : 1 / 60)) { timeline in
                        sceneLayers(
                            date: interactionStartDate ?? timeline.date,
                            viewport: proxy.size,
                            displayCamera: cameraFlight?.camera(at: timeline.date) ?? camera,
                            pending: queues,
                            baseFrame: baseFrame
                        )
                    }
                } else {
                    sceneLayers(date: frozenRenderDate, viewport: proxy.size, displayCamera: frozenCamera,
                                pending: frozenQueues, baseFrame: baseFrame, holdsFrame: true)
                }
            }
            .onChange(of: proxy.size, initial: true) { previous, nextSize in
                let isInitial = previous == nextSize
                viewportSize = nextSize
                if isInitial || isSceneLive { updateScene(at: .now) }
                if isInitial && !isSceneLive { freezeScene(at: .now) }
                if isWindowVisible && isObscured { primeFrozenBase(at: frozenRenderDate) }
            }
        }
        .background(ScrollWheelZoomCapture { location, deltaY in
            guard isSceneLive, viewportSize.width > 0, viewportSize.height > 0 else { return }
            zoom(by: exp(-deltaY * 0.01), anchor: location, scape: scape, viewport: viewportSize)
        })
        .background(WindowVisibilityReader(isVisible: $isWindowVisible))
        .onChange(of: isSceneLive) { _, live in
            let now = Date()
            if live {
                updateScene(at: now)
            } else {
                freezeScene(at: now)
                baseCoordinator.cancel()
            }
        }
        .onChange(of: isWindowVisible) { _, visible in
            if visible && isObscured { primeFrozenBase(at: frozenRenderDate) }
        }
        .onChange(of: store.snapshot.generatedAt) { _, _ in
            guard isSceneLive else { return }
            updateScene(at: .now)
        }
        .onChange(of: isObscured ? nil : focusPlotID) { _, id in
            if id != nil { updateScene(at: .now) }
        }
        .task(id: cameraFlight?.start) {
            guard let flight = cameraFlight else { return }
            try? await Task.sleep(for: .seconds(CityCameraFlight.duration))
            guard !Task.isCancelled, cameraFlight == flight else { return }
            cameraFlight = nil
        }
        .allowsHitTesting(!isObscured)
        .accessibilityHidden(isObscured)
        .clipped()
    }

    @ViewBuilder
    private func sceneLayers(
        date: Date, viewport: CGSize, displayCamera: CityCamera, pending: (gpu: [PendingJob], cpu: [PendingJob]),
        baseFrame: CityBaseFrame?, holdsFrame: Bool = false
    ) -> some View {
        let paletteFrame = CityPalette.frame(date: date, demo: cityCycleDemo)
        let densityStages = director.effectiveStages(at: date)
        let key = desiredBaseKey(frame: paletteFrame, size: viewport, stages: densityStages)
        let displayBand = ZoomBand.next(from: band, scale: displayCamera.scale)
        let refreshState = store.refreshState(
            at: date,
            staleAfter: Double(RefreshLoopPolicy.effectiveInterval(
                refreshInterval,
                minimum: store.activeSource.map(RefreshLoopPolicy.minimumInterval(forSource:))
                    ?? RefreshLoopPolicy.minimumInterval
            ) * 2)
        )
        let backdropLoad = CityRenderer.clusterVitals(scape: scape, pendingCount: pending.gpu.count).allocationFraction
        ZStack(alignment: .bottomTrailing) {
            Canvas { context, size in
                CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: reduceMotion)
                    .drawBackdrop(
                        context: &context,
                        size: size,
                        sample: paletteFrame.sample,
                        date: date,
                        allocationFraction: backdropLoad
                    )
            }
            cachedBaseCanvas(frame: baseFrame, key: key, displayCamera: displayCamera, holdsFrame: holdsFrame)
            Canvas { context, size in
                var renderer = CityRenderer(
                    scape: scape,
                    staticPaths: staticPaths,
                    reduceMotion: reduceMotion,
                    densityStages: densityStages
                )
                // Measured telemetry belongs to the live overlay only: the
                // retained base is keyed on geometry and palette, so feeding
                // it a changing sample would rebuild the whole city every poll.
                renderer.gpuTelemetry = store.gpuTelemetry
                renderer.identity = identity
                // Construction keeps animating (clamped at its final frame)
                // until the retained base actually displays the finished
                // stage, so finished geometry never blinks out between the
                // transition's end and the next base render landing.
                let displayedDensitySignature = baseFrame?.key.densitySignature
                let construction = displayedDensitySignature == key.densitySignature
                    ? director.activeDensityTransitions(at: date)
                    : director.densityTransitions
                renderer
                    .drawLiveOverlay(
                        context: &context,
                        size: size,
                        date: date,
                        sample: paletteFrame.sample,
                        palette: palette,
                        camera: displayCamera,
                        band: displayBand,
                        director: director,
                        refreshState: refreshState,
                        pending: pending.gpu,
                        cpuPending: pending.cpu,
                        hoverPoint: hover.point,
                        hoveredPlotID: hover.plotID,
                        selectedPlotID: selectedPlotID,
                        bubble: bubble.map { ($0.plotID, $0.agentID, $0.text, $0.shownAt) },
                        construction: construction,
                        route: routeLink.flatMap { $0.isShown.wrappedValue ? $0.route : nil }
                    )
            }
            Color.clear
                .contentShape(Rectangle())
                .onContinuousHover(coordinateSpace: .local) { phase in
                    switch phase {
                    case let .active(point):
                        guard !isDragging else { return }
                        hover.point = point
                        hover.plotID = displayBand == .province
                            ? nil
                            : CitySceneHitTest.plot(at: point, in: scape, camera: displayCamera)?.id
                    case .ended:
                        hover.point = nil
                        hover.plotID = nil
                    }
                }
                .gesture(DragGesture(minimumDistance: 2).onChanged { value in
                    if !isDragging {
                        lastDragTranslation = .zero
                        interactionStartDate = date
                    }
                    isDragging = true
                    hover.point = nil
                    hover.plotID = nil
                    // Incremental deltas compose with concurrent zooms; rebuilding
                    // from a drag-start camera stomped mid-drag scale changes and
                    // made the view jump.
                    let delta = CGSize(
                        width: value.translation.width - lastDragTranslation.width,
                        height: value.translation.height - lastDragTranslation.height
                    )
                    lastDragTranslation = value.translation
                    pan(by: delta, scape: scape, viewport: viewportSize)
                }.onEnded { _ in
                    isDragging = false
                    lastDragTranslation = .zero
                    interactionStartDate = nil
                })
                .simultaneousGesture(MagnifyGesture().onChanged { value in
                    if interactionStartDate == nil { interactionStartDate = date }
                    let anchor = CGPoint(x: value.startAnchor.x * viewportSize.width, y: value.startAnchor.y * viewportSize.height)
                    zoom(by: value.magnification / lastMagnification, anchor: anchor, scape: scape, viewport: viewportSize)
                    lastMagnification = value.magnification
                }.onEnded { _ in
                    lastMagnification = 1
                    interactionStartDate = nil
                })
                .simultaneousGesture(
                    SpatialTapGesture(count: 2).exclusively(before: SpatialTapGesture(count: 1)).onEnded { result in
                        switch result {
                        case let .first(value):
                            let plot = CitySceneHitTest.plot(at: value.location, in: scape, camera: displayCamera)
                            selectedPlotID = plot?.id
                            if let plot {
                                focus(on: plot, scape: scape, viewport: viewportSize, animated: !reduceMotion)
                            } else {
                                resetCamera(scape: scape, viewport: viewportSize, animated: !reduceMotion)
                            }
                        case let .second(value):
                            handleTap(at: value.location, scape: scape, date: date, camera: displayCamera)
                        }
                    }
                )
                .focusable()
                .focused($isSceneFocused)
                .onKeyPress(.escape) {
                    if selectedPlotID != nil { selectedPlotID = nil } else { resetCamera(scape: scape, viewport: viewportSize, animated: !reduceMotion) }
                    return .handled
                }
                .onKeyPress("+") { zoomFromControl(by: 1.4); return .handled }
                .onKeyPress("-") { zoomFromControl(by: 1 / 1.4); return .handled }
                .onKeyPress("0") { resetFromControl(); return .handled }
            if let selectedPlotID, let selectedPlot = scape.plots.first(where: { $0.id == selectedPlotID }) {
                hud(for: selectedPlot, isStale: refreshState == .stale || refreshState == .unavailable,
                    now: date, viewportHeight: viewport.height)
                    .padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
            if selectedPlotID == nil {
                sceneStateChip(refreshState: refreshState)
                    .padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            // Bottom-leading keeps the controls clear of the top-trailing
            // inspector regardless of how tall its job list grows.
            zoomControls
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            if let routeLink, selectedPlotID == nil {
                routeChip(routeLink)
            }
        }
        .onAppear { isSceneFocused = isSceneLive }
        .onChange(of: key, initial: true) { previous, current in
            guard isSceneLive else { return }
            let moved = current.camera != previous.camera && current.viewport == previous.viewport
            let invalidation: CityBaseInvalidation = moved && CityBaseLayerPolicy.canDisplay(previous, for: current)
                ? .camera : .geometry
            guard let delay = CitySceneRenderPolicy.baseDelay(for: invalidation, isVisible: isSceneLive) else { return }
            requestBase(key: current, stages: densityStages, delay: delay)
        }
        .onChange(of: band) { _, nextBand in
            if isSceneLive { director.reconcile(scape: scape, date: date, reduceMotion: reduceMotion, band: nextBand) }
        }
    }

    private func freezeScene(at date: Date) {
        frozenRenderDate = interactionStartDate ?? date
        frozenCamera = cameraFlight?.camera(at: date) ?? camera
        frozenQueues = queues
        cameraFlight = nil
    }

    private func updateScene(at date: Date) {
        let updated = rebuildScapeIfNeeded(snapshot: store.snapshot)
        if fittedCamera == nil, !updated.plots.isEmpty, viewportSize.width > 0, viewportSize.height > 0 {
            let fit = cameraFit(for: updated, viewport: viewportSize)
            camera = fit
            fittedCamera = fit
            updateBand()
        }
        director.reconcile(scape: updated, date: date, reduceMotion: reduceMotion, band: band)
        consumeFocusCommand()
    }

    private func consumeFocusCommand() {
        guard !isObscured, viewportSize.width > 0, viewportSize.height > 0, let id = focusPlotID else { return }
        focusPlotID = nil
        guard let plot = scape.plots.first(where: { $0.id == id }) else { return }
        selectedPlotID = id
        focus(on: plot, scape: scape, viewport: viewportSize, animated: !reduceMotion)
    }

    private func primeFrozenBase(at date: Date) {
        guard baseCoordinator.frame == nil else { return }
        let frame = CityPalette.frame(date: date, demo: cityCycleDemo)
        let stages = director.effectiveStages(at: date)
        requestBase(key: desiredBaseKey(frame: frame, size: viewportSize, stages: stages), stages: stages, delay: .zero)
    }

    private func desiredBaseKey(
        frame: CityPaletteFrame,
        size: CGSize,
        stages: [String: Int]
    ) -> CityBaseRenderKey {
        CityBaseRenderKey.make(
            scape: scape,
            geometrySignature: scapeGeometrySignature,
            stages: stages,
            viewport: size,
            displayScale: displayScale,
            paletteBucket: frame.key,
            camera: camera,
            band: band
        )
    }

    @ViewBuilder
    private func cachedBaseCanvas(
        frame: CityBaseFrame?, key: CityBaseRenderKey, displayCamera: CityCamera, holdsFrame: Bool
    ) -> some View {
        if let frame, holdsFrame || CityBaseLayerPolicy.canDisplay(frame.key, for: key) {
            Canvas { context, _ in
                context.concatenate(CityBaseLayerPolicy.screenTransform(from: frame.key.camera, to: displayCamera))
                let image = context.resolve(Image(decorative: frame.image, scale: frame.key.displayScale))
                // The frame is rendered with overscan; its key camera is
                // already shifted by the margin, so the image draws from the
                // rendered-screen origin at its full padded size.
                let padded = CGSize(
                    width: CGFloat(frame.image.width) / frame.key.displayScale,
                    height: CGFloat(frame.image.height) / frame.key.displayScale
                )
                context.draw(image, in: CGRect(origin: .zero, size: padded))
            }
        }
    }

    private func requestBase(key: CityBaseRenderKey, stages: [String: Int], delay: Duration) {
        guard key.viewport.width > 0, key.viewport.height > 0 else { return }
        let renderScape = scape
        let renderPaths = staticPaths
        // Overscan: render a margin beyond the viewport so fast drags keep
        // sliding real terrain (not sky) under the live overlay until the
        // next throttled frame lands. The stored key keeps the *requested*
        // viewport for canDisplay, and carries the margin-shifted camera so
        // screenTransform anchors the padded image correctly.
        let pad = CityBaseLayerPolicy.overscan
        let paddedSize = CGSize(width: key.viewport.width + pad * 2, height: key.viewport.height + pad * 2)
        let renderKey = CityBaseRenderKey(
            geometrySignature: key.geometrySignature,
            densitySignature: key.densitySignature,
            viewport: key.viewport,
            displayScale: key.displayScale,
            paletteBucket: key.paletteBucket,
            camera: CityCamera(
                scale: key.camera.scale,
                translation: CGSize(
                    width: key.camera.translation.width + pad,
                    height: key.camera.translation.height + pad
                )
            ),
            band: key.band
        )
        baseCoordinator.request(key: renderKey, delay: delay) {
            let content = Canvas { context, size in
                let renderer = CityRenderer(
                    scape: renderScape,
                    staticPaths: renderPaths,
                    reduceMotion: false,
                    densityStages: stages
                )
                renderer.drawBaseWorld(context: &context, size: size, sample: CityPalette.sample(for: renderKey.paletteBucket), camera: renderKey.camera, band: renderKey.band)
            }
            let renderer = ImageRenderer(content: content.frame(width: paddedSize.width, height: paddedSize.height))
            renderer.scale = renderKey.displayScale
            return renderer.cgImage
        }
    }

    private func recordInteraction(at date: Date) {
        hover.lastInteraction = date
    }

    private func updateBand() {
        let nextBand = ZoomBand.next(from: band, scale: camera.scale)
        guard nextBand != band else { return }
        band = nextBand
    }

    @ViewBuilder
    private func sceneStateChip(refreshState: SnapshotRefreshState) -> some View {
        switch refreshState {
        case .unavailable:
            if store.lastErrorAt != nil || store.lastSuccessfulAt != nil {
                chipLabel(
                    title: "No data",
                    detail: "Check connection, then retry from the menu bar",
                    symbol: "exclamationmark.triangle",
                    tint: palette.status(.partial)
                )
            }
        case .refreshing where store.snapshot.nodes.isEmpty && store.snapshot.cpuNodes.isEmpty:
            chipLabel(
                title: "Surveying",
                detail: "Loading district data",
                symbol: "antenna.radiowave.left.and.right",
                tint: palette.accent
            )
        case .stale:
            VStack(alignment: .leading, spacing: 2) {
                chipLabel(
                    title: "Last known",
                    detail: "Data may be outdated",
                    symbol: "clock.arrow.circlepath",
                    tint: palette.status(.partial)
                )
                if let lastSuccessfulAt = store.lastSuccessfulAt {
                    (Text(AppShellTimestampLabel.successPrefix) + Text(lastSuccessfulAt, style: .relative))
                        .font(.caption2.monospaced())
                        .foregroundStyle(palette.sceneForeground.opacity(0.8))
                        .padding(.leading, 2)
                }
            }
        case .fresh, .refreshing:
            EmptyView()
        }
    }

    private func chipLabel(
        title: String,
        detail: String,
        symbol: String,
        tint: Color
    ) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(tint)
            Text(title)
                .font(palette.text(11, weight: .semibold))
            Text(detail)
                .font(palette.text(11))
                .foregroundStyle(palette.sceneForeground.opacity(0.72))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .foregroundStyle(palette.sceneForeground)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(palette.sceneChip, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(palette.sceneForeground.opacity(0.16), lineWidth: 0.5)
        )
        .accessibilityElement(children: .combine)
    }

    /// The router's answer as one line on a paper tab: the glyph hides or
    /// shows the stakes, the text opens the Router on the same question.
    private func routeChip(_ link: CityRouteLink) -> some View {
        let shown = link.isShown.wrappedValue
        return HStack(spacing: 0) {
            Button {
                link.isShown.wrappedValue.toggle()
            } label: {
                Image(systemName: "scope")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(shown ? CalmCityStyle.marigold.color : palette.sceneForeground.opacity(0.6))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(shown ? "Hide the Smart Router's route" : "Show the Smart Router's route")
            .accessibilityLabel("Route overlay")
            .accessibilityValue(shown ? "On" : "Off")
            if shown, let route = link.route {
                Rectangle().fill(palette.sceneForeground.opacity(0.16)).frame(width: 0.5, height: 14)
                Button(action: link.open) {
                    HStack(spacing: 5) {
                        Text(route.question)
                            .foregroundStyle(palette.sceneForeground.opacity(0.72))
                        Image(systemName: "arrow.right")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(palette.sceneForeground.opacity(0.5))
                        Text(route.pick)
                            .font(palette.text(11, weight: .semibold))
                        Text(route.finish)
                            .foregroundStyle(palette.sceneForeground.opacity(0.72))
                    }
                    .font(palette.text(11))
                    .foregroundStyle(palette.sceneForeground)
                    .lineLimit(1)
                    .padding(.leading, 7)
                    .padding(.trailing, 9)
                    .frame(height: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open the Router: where this job would finish first")
                .accessibilityLabel("Route \(route.question) to \(route.pick), done in \(route.finish)")
            }
        }
        .fixedSize()
        .background(palette.sceneChip, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(palette.sceneForeground.opacity(0.16), lineWidth: 0.5)
        )
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }

    @ViewBuilder
    private var zoomControls: some View {
        // A small drafting key: three plain glyphs on one paper tab, ruled
        // apart by hairlines. No material, no capsule.
        VStack(spacing: 0) {
            zoomControlButton(symbol: "plus", label: "Zoom in") {
                zoomFromControl(by: 1.4)
            }
            Rectangle().fill(palette.sceneForeground.opacity(0.16)).frame(width: 14, height: 0.5)
            zoomControlButton(symbol: "minus", label: "Zoom out") {
                zoomFromControl(by: 1 / 1.4)
            }
            Rectangle().fill(palette.sceneForeground.opacity(0.16)).frame(width: 14, height: 0.5)
            zoomControlButton(symbol: "viewfinder", label: "Fit city") {
                resetFromControl()
            }
        }
        .background(palette.sceneChip, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(palette.sceneForeground.opacity(0.16), lineWidth: 0.5)
        )
        .padding(10)
    }

    private func zoomControlButton(symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(palette.sceneForeground.opacity(0.86))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    private func zoomFromControl(by factor: CGFloat) {
        guard viewportSize.width > 0, viewportSize.height > 0 else { return }
        recordInteraction(at: Date())
        zoom(
            by: factor,
            anchor: CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2),
            scape: scape,
            viewport: viewportSize
        )
    }

    private func resetFromControl() {
        recordInteraction(at: Date())
        selectedPlotID = nil
        resetCamera(scape: scape, viewport: viewportSize, animated: !reduceMotion)
    }


    @discardableResult
    private func rebuildScapeIfNeeded(snapshot: ClusterSnapshot) -> CityScape {
        let plan = CityScapeUpdatePolicy.plan(
            currentGeneratedAt: scapeGeneratedAt,
            currentGeometrySignature: scapeGeometrySignature,
            snapshot: snapshot
        )
        let updatedScape: CityScape
        switch plan {
        case .unchanged:
            return scape
        case let .activityOnly(nextGeometrySignature):
            updatedScape = scape.updatingActivity(from: snapshot)
            scapeGeometrySignature = nextGeometrySignature
        case let .fullBuild(nextGeometrySignature):
            let rebuiltScape = CityScape.build(snapshot: snapshot)
            updatedScape = rebuiltScape
            staticPaths = CitySceneStaticPaths(scape: rebuiltScape)
            scapeGeometrySignature = nextGeometrySignature
            // A full rebuild can retire per-GPU plot IDs; a selection that no
            // longer resolves would leave an invisible HUD and eat Esc presses.
            if let selectedPlotID,
               !rebuiltScape.plots.contains(where: { $0.id == selectedPlotID }) {
                self.selectedPlotID = nil
            }
        }
        scapeGeneratedAt = snapshot.generatedAt
        scape = updatedScape
        return updatedScape
    }


    private func cameraFit(for scape: CityScape, viewport: CGSize) -> CityCamera {
        return CityCamera.fitting(
            worldScreenBounds: Self.framedWorldBounds(scape: scape, staticPaths: staticPaths),
            in: viewport,
            margin: 24,
            labelInset: 30
        )
    }

    /// The default frame shows the whole valley: town plots plus the
    /// perimeter mountain ring, so the map reads as an enclosed diorama
    /// instead of a town floating on an unbounded meadow.
    static func framedWorldBounds(scape: CityScape, staticPaths: CitySceneStaticPaths) -> CGRect {
        let plotBounds = scape.plots
            .map { $0.screenBounds() }
            .reduce(CGRect.null) { $0.union($1) }
        // The diorama base extrudes up to 9.5 units of soil/bedrock strata below
        // the lawn plus its umbra; reserve that room so the fit never crops the walls.
        let ground = staticPaths.ground.boundingRect
        let groundedSlab = CGRect(
            x: ground.minX,
            y: ground.minY,
            width: ground.width,
            height: ground.height + 64
        )
        let terrainAndPlots = plotBounds.union(groundedSlab)
        return staticPaths.mountains.reduce(terrainAndPlots) { rect, mountain in
            rect.union(mountain.projectedBounds)
        }
    }

    private func sceneBounds(for scape: CityScape) -> CGRect {
        Self.framedWorldBounds(scape: scape, staticPaths: staticPaths)
    }
    private func pan(by delta: CGSize, scape: CityScape, viewport: CGSize) {
        interruptCameraFlight()
        var next = camera
        next.translation = CGSize(
            width: camera.translation.width + delta.width,
            height: camera.translation.height + delta.height
        )
        next.clampTranslation(worldScreenBounds: sceneBounds(for: scape), viewport: viewport)
        camera = next
    }

    private func zoom(by factor: CGFloat, anchor: CGPoint, scape: CityScape, viewport: CGSize) {
        interruptCameraFlight()
        var next = camera
        next.zoom(by: factor, anchor: anchor)
        next.clampTranslation(worldScreenBounds: sceneBounds(for: scape), viewport: viewport)
        camera = next
        updateBand()
    }

    private func focus(on plot: CityPlot, scape: CityScape, viewport: CGSize, animated: Bool) {
        let targetScale = plot.isCivic ? CGFloat(1.8) : max(3.5, camera.scale).clamped(to: CityCamera.scaleRange)
        let clearWidth = max(viewport.width - CityHUDView.cardWidth - 12, viewport.width * 0.35)
        let projectedCenter = IsoProjection.project(plot.x + plot.w / 2, plot.y + plot.d / 2)
        var target = CityCamera(
            scale: targetScale,
            translation: CGSize(
                width: clearWidth / 2 - projectedCenter.x * targetScale,
                height: viewport.height / 2 - projectedCenter.y * targetScale
            )
        )
        target.clampTranslation(worldScreenBounds: sceneBounds(for: scape), viewport: viewport)
        moveCamera(to: target, animated: animated)
    }

    private func handleTap(at point: CGPoint, scape: CityScape, date: Date, camera: CityCamera) {
        let agents = director.agentSystem(scape: scape, staticPaths: staticPaths)
        if let agent = CitySceneHitTest.agent(at: point, frames: agents.frames, camera: camera) {
            agents.react(
                near: CGPoint(x: agent.x, y: agent.y),
                radius: 0.3,
                kind: agent.archetype == .corgi ? .corgiLeap : .cheer,
                at: date
            )
            if let plotID = agent.plotID,
               let plot = scape.plots.first(where: { $0.id == plotID }),
               !plot.node.jobs.isEmpty {
                let job = plot.node.jobs[(cityStableByteHash(agent.id) & Int.max) % plot.node.jobs.count]
                bubble = Bubble(
                    plotID: plot.id,
                    agentID: agent.id,
                    text: "\(job.name) · \(DurationText.compact(job.elapsedSeconds)) in",
                    shownAt: date
                )
            }
        } else if CitySceneHitTest.kaijuHit(
            at: point,
            scape: scape,
            staticPaths: staticPaths,
            date: date,
            reduceMotion: reduceMotion,
            camera: camera,
            pendingCount: queues.gpu.count
        ) {
            director.triggerKaijuRoar(at: date)
        } else if CitySceneHitTest.titanHit(
            at: point,
            scape: scape,
            staticPaths: staticPaths,
            wake: reduceMotion ? director.titanWakeTarget : director.titanWake(at: date),
            date: date,
            reduceMotion: reduceMotion,
            camera: camera
        ) {
            director.triggerTitanWink(at: date)
        } else if let corgiPlotID = CitySceneHitTest.picnicOrCorgiPlotID(
            at: point,
            in: scape,
            staticPaths: staticPaths,
            date: date,
            reduceMotion: reduceMotion,
            camera: camera
        ) {
            director.triggerCorgiJoy(plotID: corgiPlotID, at: date)
        } else if let car = CitySceneHitTest.parkedCar(at: point, staticPaths: staticPaths, camera: camera) {
            director.triggerCarHonk(carID: CityRenderer.parkedCarID(car), at: date)
        } else if let tree = CitySceneHitTest.tree(at: point, in: scape, staticPaths: staticPaths, camera: camera) {
            director.triggerLeafBurst(x: tree.x, y: tree.y, z: tree.z, at: date)
        } else {
            let plot = CitySceneHitTest.plot(at: point, in: scape, camera: camera)
            if let plot { director.triggerPlotPulse(plotID: plot.id, at: date) }
            selectedPlotID = CityTapResolution.apply(
                intent: .select,
                plotID: plot?.id,
                selectedPlotID: selectedPlotID
            ).selectedPlotID
        }
    }

    private func resetCamera(scape: CityScape, viewport: CGSize, animated: Bool) {
        let target = cameraFit(for: scape, viewport: viewport)
        fittedCamera = target
        moveCamera(to: target, animated: animated)
    }

    private func moveCamera(to target: CityCamera, animated: Bool) {
        let date = Date()
        let current = cameraFlight?.camera(at: date) ?? camera
        cameraFlight = animated && target != current ? CityCameraFlight(from: current, to: target, start: date) : nil
        camera = target
        updateBand()
    }

    private func interruptCameraFlight() {
        guard let flight = cameraFlight else { return }
        camera = flight.camera(at: .now)
        cameraFlight = nil
        updateBand()
    }




}
func neonPhaseOffset(for plotID: String) -> Int {
    plotID.utf8.reduce(0) { ($0 &* 31) &+ Int($1) } % 13
}

func growScale(sinceStart: TimeInterval, delay: TimeInterval, reduceMotion: Bool) -> CGFloat {
    guard !reduceMotion else { return 1 }
    let elapsed = min(max((sinceStart - delay) / 0.42, 0), 1)
    let u = elapsed - 1
    return CGFloat(1 + u * u * (2.70158 * u + 1.70158))
}

func paletteDayFraction(date: Date, demo: Bool, calendar: Calendar = .current) -> Double {
    if demo {
        return (date.timeIntervalSinceReferenceDate / 90).truncatingRemainder(dividingBy: 1)
    }
    let start = calendar.startOfDay(for: date)
    let elapsed = date.timeIntervalSince(start)
    return min(max(elapsed / 86_400, 0), 1.nextDown)
}

func quantizedLocalDayFraction(date: Date, cadence: TimeInterval, calendar: Calendar = .current) -> Double {
    let start = calendar.startOfDay(for: date)
    let elapsed = date.timeIntervalSince(start)
    let quantized = floor(elapsed / cadence) * cadence
    return min(max(quantized / 86_400, 0), 1.nextDown)
}



private struct ScrollWheelZoomCapture: NSViewRepresentable {
    let onScroll: (CGPoint, CGFloat) -> Void

    func makeNSView(context: Context) -> ScrollView {
        let view = ScrollView()
        view.onScroll = onScroll
        return view
    }

    func updateNSView(_ nsView: ScrollView, context: Context) {
        nsView.onScroll = onScroll
    }

    final class ScrollView: NSView {
        override var isFlipped: Bool { true }

        var onScroll: ((CGPoint, CGFloat) -> Void)?
        nonisolated(unsafe) private var scrollMonitor: Any?
        private weak var monitoredWindow: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if scrollMonitor != nil, monitoredWindow === window { return }
            removeScrollMonitor()
            guard let window else { return }
            monitoredWindow = window
            scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { [weak self] event in
                guard let self, event.window === self.window else { return event }
                let location = self.convert(event.locationInWindow, from: nil)
                guard self.bounds.contains(location) else { return event }
                self.onScroll?(location, event.scrollingDeltaY)
                return event
            }
        }

        deinit {
            if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        }

        override func scrollWheel(with event: NSEvent) {
            if scrollMonitor == nil {
                let location = convert(event.locationInWindow, from: nil)
                onScroll?(location, event.scrollingDeltaY)
            }
            super.scrollWheel(with: event)
        }

        private func removeScrollMonitor() {
            if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
            scrollMonitor = nil
            monitoredWindow = nil
        }
    }
}
