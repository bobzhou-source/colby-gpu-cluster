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



enum StreetFixtureCompositeLayer: Equatable {
    case groundLightPools
    case depthSortedGeometry
}


enum CityRenderPolicies {
    static func streetDetailOpacity(lod: CityDetailLevel) -> Double { lod.fade(CityDetailLevel.streetDetail) }
    static func laneMarkingOpacity(lod: CityDetailLevel) -> Double { 0.85 * streetDetailOpacity(lod: lod) }
    static func shadowCasterCount(buildingCount: Int, band _: ZoomBand) -> Int {
        max(0, buildingCount)
    }
    enum PlotSlabDecoration: Equatable { case flowerDots }
    /// Flat ground dressing painted with a plot's podium. Voxel mode paints
    /// none: its podium dressing is the depth-sorted corner-planter props.
    static func plotSlabDecorations(style: CityRenderStyle, band: ZoomBand) -> [PlotSlabDecoration] {
        style == .voxel || band == .province ? [] : [.flowerDots]
    }
    static let streetFixtureCompositeOrder: [StreetFixtureCompositeLayer] = [
        .groundLightPools,
        .depthSortedGeometry,
    ]
    static func canDrawWaterShimmer(_ river: [(CGFloat, CGFloat)]) -> Bool { river.count >= 2 }
    static func shouldMirrorBlob(heading: CGSize) -> Bool { heading.width < 0 }
}

enum CityScapeUpdatePlan: Equatable {
    case unchanged
    case activityOnly
    case fullBuild
}

/// Controls updates to the retained scape, not which observations the world sees.
struct CityScapeVisualKey: Equatable {
    struct Node: Equatable {
        struct Job: Equatable {
            let user: String
            let name: String
            let state: String
            let progressStage: Int
        }

        let status: NodeStatus
        let stateLabel: String
        let gres: [GPUResource]
        let cpu: Int?
        let memory: Int?
        let partitions: [String]
        let jobs: [String: Job]

        init(_ node: ClusterNode) {
            status = node.status
            stateLabel = node.stateLabel
            gres = node.gres
            partitions = node.partitions
            cpu = CivicActivity.bucket(CivicActivity.fraction(for: node.cpu))
            memory = CivicActivity.bucket(CivicActivity.fraction(for: node.memoryMB))
            jobs = node.jobs.reduce(into: [:]) { jobs, job in
                jobs[job.id] = Job(user: job.user, name: job.name, state: job.state,
                                   progressStage: CityDensity.stage(progress: job.progress))
            }
        }
    }

    let nodes: [String: Node]
    let gpuPending: [PendingJob]
    let cpuPending: [PendingJob]

    init(snapshot: ClusterSnapshot) {
        nodes = (snapshot.nodes + snapshot.cpuNodes).reduce(into: [:]) { $0[$1.name] = Node($1) }
        gpuPending = snapshot.gpuPending
        cpuPending = snapshot.allCPUPending
    }

}

struct CityScapeContent: Equatable {
    let geometry: String
    let visual: CityScapeVisualKey

    init(_ snapshot: ClusterSnapshot) {
        geometry = CityScape.geometrySignature(of: snapshot)
        visual = CityScapeVisualKey(snapshot: snapshot)
    }
}

enum CityScapeUpdatePolicy {
    static func plan(current: CityScapeContent?, next: CityScapeContent) -> CityScapeUpdatePlan {
        guard current != next else { return .unchanged }
        return current?.geometry == next.geometry ? .activityOnly : .fullBuild
    }
}

struct CitySceneStaticPaths {
    /// Forest trees are cleared within this radius of every camp center.
    static let campClearingRadius: CGFloat = 6.0
    /// The tents, firepit and camper ring fit inside this radius.
    static let campRingRadius: CGFloat = 3.3
    /// Drawn canopy radius of a tree of `size`.
    static func treeCanopyRadius(size: CGFloat) -> CGFloat { 0.65 + size * 0.6 }
    /// Extra clearing toward the viewer: a tree standing in front of the camp
    /// projects its crown up over the tents, so the front arc opens wider.
    static let campFrontClearance: CGFloat = 2.5

    /// Whether a forest tree at (`x`, `y`) stands inside a camp's clearing.
    static func campClearingExcludes(treeX x: CGFloat, y: CGFloat, size: CGFloat, camp: CGPoint) -> Bool {
        let dx = x - camp.x, dy = y - camp.y
        let distance = hypot(dx, dy)
        let frontness = distance > 0 ? max(0, (dx + dy) / (distance * 2.squareRoot())) : 0
        let reach = distance - campFrontClearance * frontness
        return reach < campClearingRadius || reach - treeCanopyRadius(size: size) < campRingRadius + 0.3
    }
    let agentLayoutID = UUID()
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

    /// Projected paint of one road layer, filled pass by pass so every
    /// sidewalk sits under every curb, every curb under all asphalt, and the
    /// markings on top: corners and tees then read as one paved surface.
    struct RoadPaint {
        var entry = Path()
        var sidewalk = Path()
        var curb = Path()
        var asphalt = Path()
        var goldDashes = Path()
        var goldSolid = Path()
        var streetDashes = Path()
        var zebra = Path()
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
    /// Road paint per network layer; the painter picks the active layers.
    let roadPaint: [CityRoadNetwork.Layer: RoadPaint]
    let blockOutlines: [CulledPath]
    let bridgeTop: Path
    let bridgeSoutheast: Path
    let bridgeSouthwest: Path
    let avenuePath: Path
    let renderBoundsByPlotID: [String: CGRect]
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
    /// Default camera frame, computed once from the build scape.
    let framedWorldBounds: CGRect
    /// Plot screen bounds of the scape this cache was built from.
    let framedPlotScreenBounds: [CGRect]
    /// Padded projected bounds, parallel to `forest`, covering full sprite height.
    let forestProjectedBounds: [CGRect]
    let propProjectedBounds: [CGRect]
    let parkedCarProjectedBounds: [CGRect]
    let forestIndex: ProjectedCullIndex
    let propIndex: ProjectedCullIndex
    let parkedCarIndex: ProjectedCullIndex
    /// Grid, road segments, intersections, crosswalks, painted city
    /// sidewalk (1/0), block outlines.
    let geometrySignature: [Int]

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
        // The road grid keeps scenery back by each road's own width.
        let arterials = scape.arterials
        func arterialClearance(_ point: CGPoint) -> CGFloat {
            arterials.map { Self.polylineDistance(from: point, to: $0.points) - $0.halfWidth }.min() ?? .greatestFiniteMagnitude
        }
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
                    && arterialClearance(point) > radius + 1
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
            arterialClearance(point) > radius + 1,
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
                && arterialClearance(point) > 3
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
                  arterialClearance(center) >= 7,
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
                seed: Int(siteHash & UInt(Int.max))
            ))
        }
        // The tents, firepit and camper ring stand in open grass: no trunk
        // inside the clearing and no canopy reaching over the ring. Trees
        // beyond it stay as the clearing's framing ring.
        forest.removeAll { tree in
            campgrounds.contains {
                Self.campClearingExcludes(treeX: tree.x, y: tree.y, size: tree.size, camp: $0.center)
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

        let roadPaint = Self.roadPaint(scape: scape)
        self.roadPaint = roadPaint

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
            var bounds = Self.renderBounds(for: plot)
            if plot.isCivic {
                // The rim may be off screen while the suspended crag is still visible.
                bounds.size.height += CityVoxelProps.islandDepth(for: plot) * IsoProjection.fz
            } else {
                for building in plot.buildings {
                    bounds = bounds.union(CityVoxelBuildings.worldBounds(plot: plot, building: building).projectedBounds)
                }
            }
            return (plot.id, bounds)
        })

        // Placement awareness: register woodland + campgrounds alongside the
        // scape-derived footprints, then resolve props and parked cars once.
        var occupancy = CityOccupancy(scape: scape)
        // Forest trees reserve their canopy for placement; feet only route
        // around the trunk.
        for tree in self.forest {
            let canopy = max(0.3, tree.size * 0.25)
            occupancy.register(center: (tree.x, tree.y), half: canopy, tag: .woodland)
            occupancy.register(center: (tree.x, tree.y), half: canopy * Self.forestTrunkFraction, tag: .tree)
        }
        occupancy.register(center: (self.giantTree.x, self.giantTree.y), half: max(0.5, self.giantTree.size * 0.3), tag: .tree)
        // The clearing is a placement reservation; the equipment inside it
        // (hearth, guy-roped tents, benches, thermos, bedroll) is what
        // blocks feet.
        for campground in self.campgrounds {
            occupancy.register(center: (campground.center.x, campground.center.y), half: 6.5, tag: .campClearing)
            for obstacle in campground.obstacles {
                occupancy.register(rect: obstacle, tag: .campground)
            }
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
        let chasm = CityRenderer.worksChasmBounds(scape: scape, groundWorldBounds: terrainBounds, spriteAtlas: .shared)
        self.placement = CityPlacementResolver.resolve(
            scape: scape,
            occupancy: &occupancy,
            groundBounds: terrainBounds,
            undressedStreets: Set(scape.localStreets.indices.filter {
                CityRenderer.isUnpaintedCivicStreet(scape.localStreets[$0], chasm: chasm, gate: scape.worksGate)
            })
        )
        self.occupancy = occupancy

        let plotBounds = scape.plots.map { $0.screenBounds() }
        self.framedPlotScreenBounds = plotBounds
        self.framedWorldBounds = Self.computeFramedWorldBounds(
            plotScreenBounds: plotBounds,
            ground: self.ground,
            mountains: self.mountains
        )
        let forestProjected = self.forest.map(Self.forestTreeProjectedBounds)
        self.forestProjectedBounds = forestProjected
        self.forestIndex = ProjectedCullIndex(bounds: forestProjected)
        let propBounds = self.placement.props.map(Self.propProjectedBounds)
        self.propProjectedBounds = propBounds
        self.propIndex = ProjectedCullIndex(bounds: propBounds)
        let carBounds = self.placement.parkedCars.map(Self.parkedCarProjectedBounds)
        self.parkedCarProjectedBounds = carBounds
        self.parkedCarIndex = ProjectedCullIndex(bounds: carBounds)
        self.geometrySignature = [
            1,
            scape.roadNetwork.segments.count,
            scape.roadNetwork.intersections.count,
            scape.roadNetwork.crosswalks.count,
            roadPaint[.city]?.sidewalk.isEmpty == false ? 1 : 0,
            self.blockOutlines.count,
        ]
    }

    /// Trunk half-extent as a fraction of a forest tree's canopy reservation.
    static let forestTrunkFraction: CGFloat = 0.46

    func matchesFramedScape(_ scape: CityScape) -> Bool {
        guard scape.plots.count == framedPlotScreenBounds.count else { return false }
        for (plot, cached) in zip(scape.plots, framedPlotScreenBounds) where plot.screenBounds() != cached {
            return false
        }
        return true
    }

    func forestIndices(intersecting rect: CGRect) -> [Int] {
        forestIndex.indices(intersecting: rect)
    }

    func propIndices(intersecting rect: CGRect) -> [Int] {
        propIndex.indices(intersecting: rect)
    }

    func parkedCarIndices(intersecting rect: CGRect) -> [Int] {
        parkedCarIndex.indices(intersecting: rect)
    }

    static func computeFramedWorldBounds(
        plotScreenBounds: [CGRect],
        ground: Path,
        mountains: [Mountain]
    ) -> CGRect {
        let plotBounds = plotScreenBounds.reduce(CGRect.null) { $0.union($1) }
        let groundRect = ground.boundingRect
        let groundedSlab = CGRect(
            x: groundRect.minX,
            y: groundRect.minY,
            width: groundRect.width,
            height: groundRect.height + 64
        )
        let terrainAndPlots = plotBounds.union(groundedSlab)
        return mountains.reduce(terrainAndPlots) { rect, mountain in
            rect.union(mountain.projectedBounds)
        }
    }

    /// Projected paint bounds of a forest tree, padded to the tallest sprite
    /// (giant canopy) so zoomed street views never drop a visible crown.
    static func forestTreeProjectedBounds(_ tree: Tree) -> CGRect {
        let foot = IsoProjection.project(tree.x, tree.y, 0)
        let giant = tree.size >= 10
        let halfW: CGFloat = giant ? 72 : 32
        let up: CGFloat = giant ? 128 : 52
        let down: CGFloat = giant ? 20 : 12
        var rect = CGRect(x: foot.x - halfW, y: foot.y - up, width: halfW * 2, height: up + down)
        let depth = CityRenderer.treeDepthBox(x: tree.x, y: tree.y, size: tree.size, baseZ: 0).screen
        rect = rect.union(depth)
        return rect.insetBy(dx: -8, dy: -8)
    }

    static func propProjectedBounds(_ prop: CityPlacementPlan.Prop) -> CGRect {
        // The voxel stamp's sun shadow falls a few pixels past the box.
        prop.worldBox.projectedBounds.insetBy(dx: -12, dy: -12)
    }

    static func parkedCarProjectedBounds(_ car: CityPlacementPlan.ParkedCar) -> CGRect {
        let footprint = CityPlacementResolver.curbCarFootprint(x: car.x, y: car.y)
        let box = CityWorldBox(
            x: footprint.minX,
            y: footprint.minY,
            w: footprint.width,
            d: footprint.height,
            z0: car.surfaceZ,
            z1: car.surfaceZ + 1.5
        )
        return box.projectedBounds.insetBy(dx: -12, dy: -14)
    }

    /// Uniform grid over projected space. Query returns original indices in
    /// ascending order so painter insertion order stays stable.
    struct ProjectedCullIndex: Sendable {
        let origin: CGPoint
        let cellW: CGFloat
        let cellH: CGFloat
        let cols: Int
        let rows: Int
        let buckets: [[Int]]
        let bounds: [CGRect]

        init(bounds: [CGRect], cellSize: CGFloat = 32) {
            self.bounds = bounds
            let pitch = max(8, cellSize)
            var union = CGRect.null
            for rect in bounds where !rect.isNull {
                union = union.union(rect)
            }
            if union.isNull || bounds.isEmpty {
                self.origin = .zero
                self.cellW = pitch
                self.cellH = pitch
                self.cols = 1
                self.rows = 1
                self.buckets = [[]]
                return
            }
            self.origin = CGPoint(x: union.minX, y: union.minY)
            let cols = max(1, min(128, Int(ceil(union.width / pitch)) + 1))
            let rows = max(1, min(128, Int(ceil(union.height / pitch)) + 1))
            self.cols = cols
            self.rows = rows
            let cellW = max(pitch, union.width / CGFloat(cols))
            let cellH = max(pitch, union.height / CGFloat(rows))
            self.cellW = cellW
            self.cellH = cellH
            var buckets = Array(repeating: [Int](), count: cols * rows)
            for (index, rect) in bounds.enumerated() where !rect.isNull {
                let span = Self.span(
                    rect,
                    origin: self.origin,
                    cellW: cellW,
                    cellH: cellH,
                    cols: cols,
                    rows: rows
                )
                for r in span.r0...span.r1 {
                    for c in span.c0...span.c1 {
                        buckets[r * cols + c].append(index)
                    }
                }
            }
            self.buckets = buckets
        }

        func indices(intersecting rect: CGRect) -> [Int] {
            guard !bounds.isEmpty, !rect.isNull else { return [] }
            let span = Self.span(
                rect,
                origin: origin,
                cellW: cellW,
                cellH: cellH,
                cols: cols,
                rows: rows
            )
            var seen = [Bool](repeating: false, count: bounds.count)
            var hits: [Int] = []
            hits.reserveCapacity(32)
            for r in span.r0...span.r1 {
                for c in span.c0...span.c1 {
                    for index in buckets[r * cols + c] where !seen[index] {
                        seen[index] = true
                        if bounds[index].intersects(rect) {
                            hits.append(index)
                        }
                    }
                }
            }
            hits.sort()
            return hits
        }

        private static func span(
            _ rect: CGRect,
            origin: CGPoint,
            cellW: CGFloat,
            cellH: CGFloat,
            cols: Int,
            rows: Int
        ) -> (c0: Int, c1: Int, r0: Int, r1: Int) {
            let c0 = max(0, min(cols - 1, Int(floor((rect.minX - origin.x) / cellW))))
            let c1 = max(0, min(cols - 1, Int(floor((rect.maxX - origin.x) / cellW))))
            let r0 = max(0, min(rows - 1, Int(floor((rect.minY - origin.y) / cellH))))
            let r1 = max(0, min(rows - 1, Int(floor((rect.maxY - origin.y) / cellH))))
            return (c0, max(c0, c1), r0, max(r0, r1))
        }
    }

    /// Projected road paint for every network layer: entry drives, sidewalk
    /// and curb bands, asphalt with square intersection caps, absolute-phase
    /// centreline dashes kept out of intersection boxes, and zebra bars.
    private static func roadPaint(scape: CityScape) -> [CityRoadNetwork.Layer: RoadPaint] {
        let network = scape.roadNetwork
        var paint = Dictionary(uniqueKeysWithValues: CityRoadNetwork.Layer.allCases.map { ($0, RoadPaint()) })
        func add(_ corners: [CGPoint], to path: inout Path) {
            guard !corners.isEmpty else { return }
            path.addLines(corners.map { IsoProjection.project($0.x, $0.y) })
            path.closeSubpath()
        }
        // Entry drives: driveway asphalt under the sidewalks, square-jointed.
        for plot in scape.plots {
            guard let entry = scape.entryPath(for: plot.id) else { continue }
            let layer: CityRoadNetwork.Layer = plot.isCivic ? .civic : .city
            let half = CityRoadNetwork.entryDriveHalfWidth
            for (start, end) in zip(entry, entry.dropFirst()) where start != end {
                add(CityRoadNetwork.quad(CGPoint(x: start.0, y: start.1), CGPoint(x: end.0, y: end.1),
                                         half: half, startExtension: half, endExtension: half),
                    to: &paint[layer, default: RoadPaint()].entry)
            }
        }
        let curb = CityRoadNetwork.curbWidth
        for segment in network.segments {
            var layerPaint = paint[segment.layer, default: RoadPaint()]
            let sidewalk = CityRoadNetwork.sidewalkWidth(forHalf: segment.half)
            let startCap = network.capExtension(of: segment, atStart: true)
            let endCap = network.capExtension(of: segment, atStart: false)
            if segment.hasSidewalks {
                add(CityRoadNetwork.quad(segment.a, segment.b, half: segment.half + sidewalk,
                                         startExtension: startCap + sidewalk, endExtension: endCap + sidewalk),
                    to: &layerPaint.sidewalk)
                add(CityRoadNetwork.quad(segment.a, segment.b, half: segment.half + curb,
                                         startExtension: startCap + curb, endExtension: endCap + curb),
                    to: &layerPaint.curb)
            }
            add(CityRoadNetwork.quad(segment.a, segment.b, half: segment.half,
                                     startExtension: startCap, endExtension: endCap),
                to: &layerPaint.asphalt)
            appendMarkings(for: segment, gaps: network.markingGaps(on: segment), to: &layerPaint, add: add)
            paint[segment.layer] = layerPaint
        }
        for crosswalk in network.crosswalks {
            appendZebra(crosswalk, to: &paint[.city, default: RoadPaint()].zebra, add: add)
        }
        return paint
    }

    /// Centreline paint. Dash phase is anchored to world coordinates so the
    /// rhythm never restarts at a junction; boulevards carry a gold double
    /// line (one solid line at province zoom), streets a white single dash.
    private static func appendMarkings(
        for segment: CityRoadNetwork.Segment,
        gaps: [ClosedRange<CGFloat>],
        to paint: inout RoadPaint,
        add: (_ corners: [CGPoint], _ path: inout Path) -> Void
    ) {
        let dx = segment.b.x - segment.a.x, dy = segment.b.y - segment.a.y
        let length = hypot(dx, dy)
        let endTrim: CGFloat = 0.5
        guard length > endTrim * 2 + 0.6 else { return }
        let ux = dx / length, uy = dy / length
        // Station along the road in absolute world terms.
        let origin = segment.a.x * ux + segment.a.y * uy
        let lo = origin + endTrim, hi = origin + length - endTrim
        func point(_ station: CGFloat, lateral: CGFloat) -> CGPoint {
            let t = station - origin
            return CGPoint(x: segment.a.x + ux * t - uy * lateral, y: segment.a.y + uy * t + ux * lateral)
        }
        func line(_ from: CGFloat, _ to: CGFloat, lateral: CGFloat, width: CGFloat, into path: inout Path) {
            add(CityRoadNetwork.quad(point(from, lateral: lateral), point(to, lateral: lateral),
                                     half: width / 2, startExtension: 0, endExtension: 0), &path)
        }
        func clear(_ from: CGFloat, _ to: CGFloat) -> Bool {
            !gaps.contains { $0.lowerBound < to && $0.upperBound > from }
        }
        // Open stretches between intersection gaps, for the solid line.
        var openSpans: [(CGFloat, CGFloat)] = [(lo, hi)]
        for gap in gaps.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            openSpans = openSpans.flatMap { span -> [(CGFloat, CGFloat)] in
                guard gap.lowerBound < span.1, gap.upperBound > span.0 else { return [span] }
                return [(span.0, gap.lowerBound), (gap.upperBound, span.1)].filter { $0.1 - $0.0 > 0.4 }
            }
        }
        let period: CGFloat = 2.0
        switch segment.marking {
        case .boulevard:
            for span in openSpans {
                line(span.0, span.1, lateral: 0, width: 0.22, into: &paint.goldSolid)
            }
            var station = (lo / period).rounded(.up) * period
            while station + 1.2 <= hi {
                if clear(station, station + 1.2) {
                    for lateral: CGFloat in [-0.16, 0.16] {
                        line(station, station + 1.2, lateral: lateral, width: 0.12, into: &paint.goldDashes)
                    }
                }
                station += period
            }
        case .street:
            var station = (lo / period).rounded(.up) * period
            while station + 0.9 <= hi {
                if clear(station, station + 0.9) {
                    line(station, station + 0.9, lateral: 0, width: 0.1, into: &paint.streetDashes)
                }
                station += period
            }
        }
    }

    /// Zebra bars run along the road, stacked across it curb to curb.
    private static func appendZebra(
        _ crosswalk: CityRoadNetwork.Crosswalk,
        to path: inout Path,
        add: (_ corners: [CGPoint], _ path: inout Path) -> Void
    ) {
        let pitch: CGFloat = 0.6, bar: CGFloat = 0.3, inset: CGFloat = 0.2
        let span = crosswalk.roadHalf * 2 - inset * 2
        let count = Int((span + pitch - bar) / pitch)
        guard count > 0 else { return }
        let first = -(CGFloat(count - 1) * pitch) / 2
        let depth = CityRoadNetwork.crosswalkDepth
        for index in 0..<count {
            let across = first + CGFloat(index) * pitch
            let rect = crosswalk.crossesHorizontal
                ? CGRect(x: crosswalk.center.x - depth / 2, y: crosswalk.center.y + across - bar / 2, width: depth, height: bar)
                : CGRect(x: crosswalk.center.x + across - bar / 2, y: crosswalk.center.y - depth / 2, width: bar, height: depth)
            add([
                CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY),
            ], &path)
        }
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
    var lastInteraction = Date()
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
    static let interactionCadence: TimeInterval = 1 / 60
    static let scrollZoomHold: TimeInterval = 0.25

    static func liveCadence(reduceMotion: Bool) -> TimeInterval {
        reduceMotion ? 1 : 1 / 12
    }

    static func sceneCadence(reduceMotion: Bool, interacting: Bool) -> TimeInterval {
        interacting ? interactionCadence : liveCadence(reduceMotion: reduceMotion)
    }

    static func baseDelay(for invalidation: CityBaseInvalidation, isVisible: Bool) -> Duration? {
        guard isVisible else { return nil }
        return invalidation == .camera ? CityBaseLayerPolicy.cameraSettleDelay : .zero
    }
}

extension CityBaseRenderKey {
    static func make(
        scape: CityScape, geometrySignature: String, stages: [String: Int],
        viewport: CGSize, displayScale: CGFloat, paletteBucket: Int, camera: CityCamera, band: ZoomBand,
        content: CGRect = .infinite
    ) -> Self {
        _ = scape
        _ = stages
        _ = band
        let bucket = CityBaseLayerPolicy.scaleBucket(for: camera.scale)
        let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: viewport)
        return Self(
            geometrySignature: geometrySignature,
            paletteBucket: paletteBucket,
            displayScale: displayScale,
            scaleBucket: bucket,
            tile: CityBaseLayerPolicy.tileRect(visible: visible, content: content),
            content: content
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
                publishVisibility()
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
            publishVisibility()
        }

        private func publishVisibility() {
            if isVisible.wrappedValue != state.isVisible { isVisible.wrappedValue = state.isVisible }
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


private struct CityWindowVisibleKey: EnvironmentKey {
    static let defaultValue = true
}

private struct OpenCityRouterKey: EnvironmentKey {
    static let defaultValue: OpenCityRouter? = nil
}

extension EnvironmentValues {
    var cityWindowVisible: Bool {
        get { self[CityWindowVisibleKey.self] }
        set { self[CityWindowVisibleKey.self] = newValue }
    }

    var openCityRouter: OpenCityRouter? {
        get { self[OpenCityRouterKey.self] }
        set { self[OpenCityRouterKey.self] = newValue }
    }
}

/// Stable action from the panel; the scene's route input carries only data.
@MainActor
final class OpenCityRouter {
    private let open: () -> Void

    init(_ open: @escaping () -> Void) { self.open = open }
    func callAsFunction() { open() }
}

private struct CitySceneHubInputs: Equatable {
    let harness: HarnessLeaseStatus?
    let board: BoardBrief?
    let events: [HubWatchEvent]

    @MainActor
    init(store: ClusterStore, routerStore: RouterStore?, socketPath: String?) {
        if let socketPath, let routerStore, routerStore.answersFrom(socketPath) {
            harness = routerStore.leases
            board = routerStore.board
        } else {
            harness = nil
            board = nil
        }
        events = store.hubEvents
    }
}

/// Keep raw feed publications in an inert observer, outside the tracked
/// simulation properties and the Canvas rendering path.
private struct CitySceneDataIngress: View {
    let store: ClusterStore
    let routerStore: RouterStore?
    let routerSocketPath: String?
    let isLive: Bool
    let onSnapshot: (ClusterSnapshot) -> Void
    let onSignals: () -> Void

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: store.snapshot) { _, snapshot in
                if isLive { onSnapshot(snapshot) }
            }
            .onChange(of: isLive ? CitySceneHubInputs(store: store, routerStore: routerStore, socketPath: routerSocketPath) : nil) {
                if isLive { onSignals() }
            }
            .task(id: isLive ? store.gpuTelemetry : nil) {
                guard isLive else { return }
                let telemetry = store.gpuTelemetry
                onSignals()
                guard let sampledAt = telemetry.sampledAt, telemetry.readError == nil else { return }
                for boundary in [sampledAt.addingTimeInterval(-GPUTelemetrySnapshot.futureTolerance),
                                 sampledAt.addingTimeInterval(GPUTelemetrySnapshot.freshWindow + 0.001)] {
                    let delay = boundary.timeIntervalSinceNow
                    guard delay > 0 else { continue }
                    try? await Task.sleep(for: .seconds(delay))
                    guard !Task.isCancelled else { return }
                    onSignals()
                }
            }
    }
}

struct CitySceneView: View {
    let store: ClusterStore
    let palette: AppPalette
    let isObscured: Bool
    @Binding var selectedPlotID: String?
    @Binding var focusPlotID: String?
    let identity: ClusterIdentity
    let route: CityRoute?
    let canRoute: Bool
    let routerStore: RouterStore?
    let routerSocketPath: String?

    init(
        store: ClusterStore, palette: AppPalette, isObscured: Bool = false,
        selectedPlotID: Binding<String?> = .constant(nil), focusPlotID: Binding<String?> = .constant(nil),
        identity: ClusterIdentity = ClusterIdentity(), route: CityRoute? = nil, canRoute: Bool = false,
        routerStore: RouterStore? = nil, routerSocketPath: String? = nil
    ) {
        self.store = store
        self.palette = palette
        self.isObscured = isObscured
        self._selectedPlotID = selectedPlotID
        self._focusPlotID = focusPlotID
        self.identity = identity
        self.route = route
        self.canRoute = canRoute
        self.routerStore = routerStore
        self.routerSocketPath = routerSocketPath
    }

    private static let initialScape = CityScape.build(snapshot: .empty)

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(\.cityWindowVisible) private var isWindowVisible
    @Environment(\.openCityRouter) private var openRouter

    private var cityCycleDemo: Bool { store.preferences.cityCycleDemo }
    @State private var director = CityWorldSimulation()
    @State private var camera = CityCamera(scale: 1, translation: .zero)
    @State private var cameraFlight: CityCameraFlight?
    @State private var band: ZoomBand = .province
    @State private var fittedCamera: CityCamera?
    @State private var isDragging = false
    @State private var isMagnifying = false
    @State private var lastDragTranslation = CGSize.zero
    @State private var lastMagnification: CGFloat = 1
    @State private var viewportSize = CGSize.zero
    @State private var hover = HoverState()
    @State private var hitSink = CitySceneHitSink()
    @State private var scrollZoomHoldUntil: Date?
    @FocusState private var isSceneFocused: Bool
    @State private var bubble: CityWhyBubble?
    @State private var scape = CitySceneView.initialScape
    @State private var scapeGeometrySignature = CityScape.geometrySignature(of: .empty)
    @State private var staticPaths = CitySceneStaticPaths.empty
    @State private var scapeContent: CityScapeContent?
    @State private var hasLiveWorld = false
    @State private var worldBuildGate = CityWorldBuildGate()
    @State private var worldBuildTask: Task<Void, Never>?
    @State private var pendingWorld: PendingWorld?
    @State private var frozenRenderDate = Date()
    @State private var frozenCamera = CityCamera(scale: 1, translation: .zero)
    @State private var frozenRefreshState = SnapshotRefreshState.unavailable
    @State private var baseCoordinator = CityBaseRenderCoordinator()


    private struct PendingWorld {
        let snapshot: ClusterSnapshot
        let content: CityScapeContent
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

    private var isSceneInteracting: Bool {
        if isDragging || isMagnifying || cameraFlight != nil { return true }
        if let scrollZoomHoldUntil, scrollZoomHoldUntil > Date() { return true }
        return false
    }

    var body: some View {
        // Observe frame publication in the scene, not inside TimelineView's
        // separately evaluated content closure.
        let baseFrame = baseCoordinator.frame
        let renderStyle = store.preferences.cityRenderStyle
        GeometryReader { proxy in
            Group {
                if isSceneLive {
                    TimelineView(.periodic(
                        from: .now,
                        by: CitySceneRenderPolicy.sceneCadence(
                            reduceMotion: reduceMotion,
                            interacting: isSceneInteracting
                        )
                    )) { timeline in
                        sceneLayers(
                            date: timeline.date,
                            viewport: proxy.size,
                            displayCamera: cameraFlight?.camera(at: timeline.date) ?? camera,
                            baseFrame: baseFrame,
                            renderStyle: renderStyle
                        )
                    }
                } else {
                    sceneLayers(date: frozenRenderDate, viewport: proxy.size, displayCamera: frozenCamera,
                                baseFrame: baseFrame, renderStyle: renderStyle, holdsFrame: true)
                }
            }
            .onChange(of: proxy.size, initial: true) { previous, nextSize in
                let isInitial = previous == nextSize
                viewportSize = nextSize
                if isInitial { updateScene(at: .now) }
                else if isSceneLive { settleScene(at: .now) }
                if isInitial && !isSceneLive { freezeScene(at: .now) }
                if hasLiveWorld && isWindowVisible && isObscured { primeFrozenBase(at: frozenRenderDate) }
            }
        }
        .background(ScrollWheelZoomCapture { location, deltaY in
            guard isSceneLive, viewportSize.width > 0, viewportSize.height > 0 else { return false }
            noteScrollZoom()
            zoom(by: exp(-deltaY * 0.01), anchor: location, scape: scape, viewport: viewportSize)
            return true
        })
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
            if hasLiveWorld && visible && isObscured { primeFrozenBase(at: frozenRenderDate) }
        }
        .background {
            CitySceneDataIngress(store: store, routerStore: routerStore, routerSocketPath: routerSocketPath, isLive: isSceneLive) {
                ingestSnapshot($0, at: .now)
            } onSignals: {
                reconcileSimulation(at: .now)
            }
        }
        .task(id: isSceneLive ? director.nextLeaseBoundary : nil) {
            guard isSceneLive, let boundary = director.nextLeaseBoundary else { return }
            do {
                try await Task.sleep(for: .seconds(max(0, boundary.timeIntervalSinceNow)))
                guard !Task.isCancelled else { return }
                reconcileSimulation(at: .now)
            } catch {
                // The scene froze or a newer lease observation replaced this deadline.
            }
        }
        .onChange(of: identity) { _, _ in
            if isSceneLive { reconcileSimulation(at: .now) }
        }
        .onChange(of: isObscured ? nil : focusPlotID) { _, id in
            if id != nil { consumeFocusCommand() }
        }
        .task(id: cameraFlight?.start) {
            guard let flight = cameraFlight else { return }
            try? await Task.sleep(for: .seconds(CityCameraFlight.duration))
            guard !Task.isCancelled, cameraFlight == flight else { return }
            cameraFlight = nil
        }
        .task(id: scrollZoomHoldUntil) {
            guard let until = scrollZoomHoldUntil else { return }
            let remaining = until.timeIntervalSinceNow
            if remaining > 0 {
                try? await Task.sleep(for: .seconds(remaining))
            }
            guard !Task.isCancelled, scrollZoomHoldUntil == until else { return }
            scrollZoomHoldUntil = nil
        }
        .onDisappear { cancelWorldBuild() }
        .allowsHitTesting(!isObscured)
        .accessibilityHidden(isObscured)
        .clipped()
    }

    @ViewBuilder
    private func sceneLayers(
        date: Date, viewport: CGSize, displayCamera: CityCamera,
        baseFrame: CityBaseFrame?, renderStyle: CityRenderStyle, holdsFrame: Bool = false
    ) -> some View {
        let paletteFrame = CityPalette.frame(date: date, demo: cityCycleDemo)
        let densityStages = director.effectiveStages(at: date)
        let key = desiredBaseKey(frame: paletteFrame, size: viewport, camera: displayCamera)
        let displayBand = ZoomBand.next(from: band, scale: displayCamera.scale)
        let refreshState = holdsFrame ? frozenRefreshState : store.refreshState(at: date)
        let backdropMood = director.mood
        ZStack(alignment: .bottomTrailing) {
            CityBackdropView(
                scape: scape,
                staticPaths: staticPaths,
                geometrySignature: scapeGeometrySignature,
                sample: paletteFrame.sample,
                date: date,
                tier: backdropMood.tier,
                wind: backdropMood.wind,
                cloudTravel: reduceMotion ? 0 : director.cloudTravel(at: date),
                reduceMotion: reduceMotion,
                renderStyle: renderStyle
            )
            .equatable()
            cachedBaseCanvas(frame: baseFrame, key: key, displayCamera: displayCamera, holdsFrame: holdsFrame)
            if hasLiveWorld {
                Canvas { context, size in
                    let renderer = CityRenderer(
                        scape: scape,
                        staticPaths: staticPaths,
                        reduceMotion: reduceMotion,
                        densityStages: densityStages,
                        renderStyle: renderStyle,
                        isInteracting: isSceneInteracting
                    )
                    // Construction keeps animating (clamped at its final frame)
                    // until the retained base actually displays the finished
                    // stage, so finished geometry never blinks out between the
                    // transition's end and the next base render landing.
                    let construction = baseFrame == nil
                        ? director.densityTransitions
                        : director.activeDensityTransitions(at: date)
                    let frame = director.frame(scape: scape, staticPaths: staticPaths, date: date,
                                               band: displayBand, reduceMotion: reduceMotion, construction: construction)
                    renderer
                        .drawLiveOverlay(
                            context: &context,
                            size: size,
                            date: date,
                            sample: paletteFrame.sample,
                            palette: palette,
                            camera: displayCamera,
                            band: displayBand,
                            frame: frame,
                            refreshState: refreshState,
                            hoverPoint: hover.point,
                            selectedPlotID: selectedPlotID,
                            bubble: bubble,
                            route: route,
                            hitSink: hitSink
                        )
                }
            }
            Color.clear
                .contentShape(Rectangle())
                .onContinuousHover(coordinateSpace: .local) { phase in
                    switch phase {
                    case let .active(point):
                        guard !isDragging else { return }
                        hover.point = point
                    case .ended:
                        hover.point = nil
                    }
                }
                .gesture(DragGesture(minimumDistance: 2).onChanged { value in
                    if !isDragging {
                        lastDragTranslation = .zero
                    }
                    isDragging = true
                    hover.point = nil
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
                })
                .simultaneousGesture(MagnifyGesture().onChanged { value in
                    isMagnifying = true
                    let anchor = CGPoint(x: value.startAnchor.x * viewportSize.width, y: value.startAnchor.y * viewportSize.height)
                    zoom(by: value.magnification / lastMagnification, anchor: anchor, scape: scape, viewport: viewportSize)
                    lastMagnification = value.magnification
                }.onEnded { _ in
                    lastMagnification = 1
                    isMagnifying = false
                })
                .simultaneousGesture(
                    SpatialTapGesture(count: 2).exclusively(before: SpatialTapGesture(count: 1)).onEnded { result in
                        switch result {
                        case let .first(value):
                            switch hitSink.target(at: value.location) {
                            case let .plot(id), let .civicIsland(id):
                                guard let plot = scape.plots.first(where: { $0.id == id }) else { return }
                                selectedPlotID = id
                                focus(on: plot, scape: scape, viewport: viewportSize, animated: !reduceMotion)
                            case nil:
                                selectedPlotID = nil
                                resetCamera(scape: scape, viewport: viewportSize, animated: !reduceMotion)
                            default:
                                break
                            }
                        case let .second(value):
                            handleTap(at: value.location, scape: scape, date: date)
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
            if !holdsFrame, let selectedPlotID, let selectedPlot = scape.plots.first(where: { $0.id == selectedPlotID }) {
                hud(for: selectedPlot, isStale: refreshState == .stale || refreshState == .unavailable,
                    now: date, viewportHeight: viewport.height)
                    .background(CitySceneScrollOccluder())
                    .padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
            if !holdsFrame, selectedPlotID == nil {
                sceneStateChip(refreshState: refreshState)
                    .background(CitySceneScrollOccluder())
                    .padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            // Bottom-leading keeps the controls clear of the top-trailing
            // inspector regardless of how tall its job list grows.
            zoomControls
                .background(CitySceneScrollOccluder())
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            if !holdsFrame, canRoute, selectedPlotID == nil {
                routeChip
            }
        }
        .onAppear { isSceneFocused = isSceneLive }
        .onChange(of: key, initial: true) { _, current in
            guard isSceneLive else { return }
            let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: displayCamera, viewport: viewport)
            let bandChanged = baseCoordinator.frame.map { $0.band != ZoomBand(scale: displayCamera.scale) } ?? true
            guard bandChanged || CityBaseLayerPolicy.needsRequest(
                displayed: baseCoordinator.frame?.key,
                desired: current,
                visible: visible,
                scale: displayCamera.scale
            ) else { return }
            let structural = baseCoordinator.frame.map {
                $0.key.geometrySignature != current.geometrySignature
                    || $0.key.paletteBucket != current.paletteBucket
                    || $0.key.displayScale != current.displayScale
            } ?? true
            let invalidation: CityBaseInvalidation = structural ? .geometry : .camera
            guard let delay = CitySceneRenderPolicy.baseDelay(for: invalidation, isVisible: isSceneLive) else { return }
            requestBase(key: current, band: ZoomBand(scale: displayCamera.scale), cameraScale: displayCamera.scale, delay: delay)
        }
    }

    private func freezeScene(at date: Date) {
        frozenRenderDate = date
        frozenCamera = cameraFlight?.camera(at: date) ?? camera
        frozenRefreshState = store.refreshState(at: date)
        cameraFlight = nil
    }

    private func updateScene(at date: Date) {
        ingestSnapshot(store.snapshot, at: date)
    }

    private func ingestSnapshot(_ snapshot: ClusterSnapshot, at date: Date) {
        let applied = rebuildScapeIfNeeded(snapshot: snapshot)
        settleScene(at: date, snapshot: applied ? snapshot : nil)
    }

    /// Fits, reconciles and consumes focus against the applied world. Until
    /// the first detached build lands there is nothing real to settle on.
    private func settleScene(at date: Date, snapshot: ClusterSnapshot? = nil) {
        guard hasLiveWorld else { return }
        if fittedCamera == nil, !scape.plots.isEmpty, viewportSize.width > 0, viewportSize.height > 0 {
            let fit = cameraFit(for: scape, viewport: viewportSize)
            camera = fit
            fittedCamera = fit
            updateBand()
        }
        reconcileSimulation(at: date, snapshot: snapshot)
        consumeFocusCommand()
    }

    private func reconcileSimulation(at date: Date, snapshot: ClusterSnapshot? = nil) {
        guard let snapshot = snapshot ?? director.previousObservation?.snapshot else { return }
        let hub = CitySceneHubInputs(store: store, routerStore: routerStore, socketPath: routerSocketPath)
        let observation = WorldObservation(snapshot: snapshot, telemetry: store.gpuTelemetry,
                                           harness: hub.harness, board: hub.board, hubEvents: hub.events)
        director.reconcile(scape: scape, date: date, reduceMotion: reduceMotion, identity: identity, observation: observation)
    }

    private func consumeFocusCommand() {
        guard hasLiveWorld, !isObscured, viewportSize.width > 0, viewportSize.height > 0, let id = focusPlotID else { return }
        focusPlotID = nil
        guard let plot = scape.plots.first(where: { $0.id == id }) else { return }
        selectedPlotID = id
        focus(on: plot, scape: scape, viewport: viewportSize, animated: !reduceMotion)
    }

    private func primeFrozenBase(at date: Date) {
        guard baseCoordinator.frame == nil else { return }
        let frame = CityPalette.frame(date: date, demo: cityCycleDemo)
        let cameraForPlate = frozenCamera
        requestBase(
            key: desiredBaseKey(frame: frame, size: viewportSize, camera: cameraForPlate),
            band: ZoomBand(scale: cameraForPlate.scale),
            cameraScale: cameraForPlate.scale,
            delay: .zero
        )
    }

    private func desiredBaseKey(
        frame: CityPaletteFrame,
        size: CGSize,
        camera: CityCamera
    ) -> CityBaseRenderKey {
        CityBaseRenderKey.make(
            scape: scape,
            geometrySignature: scapeGeometrySignature,
            stages: [:],
            viewport: size,
            displayScale: displayScale,
            paletteBucket: frame.key,
            camera: camera,
            band: ZoomBand(scale: camera.scale),
            content: CityBaseLayerPolicy.contentBounds(staticPaths: staticPaths)
        )
    }

    @ViewBuilder
    private func cachedBaseCanvas(
        frame: CityBaseFrame?, key: CityBaseRenderKey, displayCamera: CityCamera, holdsFrame: Bool
    ) -> some View {
        let _ = key
        let _ = holdsFrame
        if let frame {
            Canvas { context, _ in
                let exact = CityBaseLayerPolicy.samplesOneToOne(
                    pixelScale: frame.pixelScale,
                    cameraScale: displayCamera.scale,
                    displayScale: displayScale
                )
                let image = context.resolve(
                    Image(decorative: frame.image, scale: 1).interpolation(exact ? .none : .medium)
                )
                context.draw(image, in: CityBaseLayerPolicy.destinationRect(tile: frame.key.tile, camera: displayCamera))
            }
        } else {
            Color.clear
        }
    }

    private func requestBase(key: CityBaseRenderKey, band: ZoomBand, cameraScale: CGFloat, delay: Duration) {
        guard key.tile.width > 0, key.tile.height > 0 else { return }
        let request = CityGroundPlateRequest(
            scape: scape,
            staticPaths: staticPaths,
            sample: CityPalette.sample(for: key.paletteBucket),
            key: key,
            band: band,
            cameraScale: cameraScale
        )
        baseCoordinator.request(key: key, delay: delay) {
            CityGroundPlate.render(request)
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
        case .refreshing where scape.plots.isEmpty:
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
    private var routeChip: some View {
        let shown = store.preferences.dioramaShowsRoute
        return HStack(spacing: 0) {
            Button {
                store.preferences.dioramaShowsRoute.toggle()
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
            if shown, let route, let openRouter {
                Rectangle().fill(palette.sceneForeground.opacity(0.16)).frame(width: 0.5, height: 14)
                Button(action: { openRouter() }) {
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
        .background(CitySceneScrollOccluder())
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


    private func rebuildScapeIfNeeded(snapshot: ClusterSnapshot) -> Bool {
        let content = CityScapeContent(snapshot)
        switch CityScapeUpdatePolicy.plan(current: scapeContent, next: content) {
        case .unchanged:
            // A superseding snapshot can return to the applied geometry.
            cancelWorldBuild()
            return true
        case .activityOnly:
            cancelWorldBuild()
            if scapeContent?.visual.nodes != content.visual.nodes { scape = scape.updatingActivity(from: snapshot) }
            scapeContent = content
            return true
        case .fullBuild:
            startWorldBuild(snapshot: snapshot, content: content)
            return false
        }
    }

    private func cancelWorldBuild() {
        guard worldBuildTask != nil else { return }
        _ = worldBuildGate.begin()
        worldBuildTask?.cancel()
        worldBuildTask = nil
        pendingWorld = nil
    }

    private func startWorldBuild(snapshot: ClusterSnapshot, content: CityScapeContent) {
        if let pendingWorld, pendingWorld.content.geometry == content.geometry {
            if pendingWorld.snapshot != snapshot { self.pendingWorld = PendingWorld(snapshot: snapshot, content: content) }
            return
        }
        let generation = worldBuildGate.begin()
        pendingWorld = PendingWorld(snapshot: snapshot, content: content)
        worldBuildTask?.cancel()
        worldBuildTask = Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) {
                CityWorldBuild.build(snapshot: snapshot, generation: generation, geometrySignature: content.geometry)
            }.value
            guard !Task.isCancelled else { return }
            applyWorldBuild(result, original: content)
        }
    }

    private func applyWorldBuild(_ result: CityWorldBuildResult, original: CityScapeContent) {
        guard worldBuildGate.accepts(result.generation), let pendingWorld else { return }
        scape = original.visual.nodes == pendingWorld.content.visual.nodes
            ? result.scape : result.scape.updatingActivity(from: pendingWorld.snapshot)
        staticPaths = result.staticPaths
        if scapeGeometrySignature != result.geometrySignature { scapeGeometrySignature = result.geometrySignature }
        scapeContent = pendingWorld.content
        director.installAgentSystem(result.agentSystem, for: result.staticPaths)
        if !hasLiveWorld { hasLiveWorld = true }
        self.pendingWorld = nil
        worldBuildTask = nil
        // A full rebuild can retire per-GPU plot IDs; clear any retired selection.
        if let selectedPlotID, !scape.plots.contains(where: { $0.id == selectedPlotID }) { self.selectedPlotID = nil }
        settleScene(at: .now, snapshot: pendingWorld.snapshot)
        if !isSceneLive {
            frozenCamera = camera
            if isWindowVisible && isObscured { primeFrozenBase(at: frozenRenderDate) }
        }
    }

    private func noteScrollZoom() {
        scrollZoomHoldUntil = Date().addingTimeInterval(CitySceneRenderPolicy.scrollZoomHold)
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
        if staticPaths.matchesFramedScape(scape) {
            return staticPaths.framedWorldBounds
        }
        return CitySceneStaticPaths.computeFramedWorldBounds(
            plotScreenBounds: scape.plots.map { $0.screenBounds() },
            ground: staticPaths.ground,
            mountains: staticPaths.mountains
        )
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

    private func handleTap(at point: CGPoint, scape: CityScape, date: Date) {
        guard hasLiveWorld else { return }
        guard let entity = hitSink.entity(at: point), let target = entity.hitTarget else {
            bubble = nil
            selectedPlotID = nil
            return
        }
        switch target {
        case .plot, .civicIsland, .tree, .parkedCar:
            bubble = nil
        default:
            bubble = CityWhyBubble(target: target, entityID: entity.id, shownAt: date)
        }
        switch target {
        case let .agent(id):
            let agents = director.agentSystem(scape: scape, staticPaths: staticPaths)
            guard let agent = agents.frames.first(where: { $0.id == id }) else { return }
            agents.react(
                near: CGPoint(x: agent.x, y: agent.y),
                radius: 0.3,
                kind: agent.archetype == .corgi ? .corgiLeap : .cheer,
                at: date
            )
        case .kaiju:
            director.triggerKaijuRoar(at: date)
        case .titan:
            director.triggerTitanWink(at: date)
        case .ufo:
            director.triggerUFOInvestigate(at: date)
        case .balloon:
            director.triggerBalloonBurner(at: date)
        case .ferry:
            director.triggerFerryHorn(at: date)
        case let .campground(index):
            director.triggerCampfireStoke(index: index, at: date)
        case let .picnic(id):
            director.triggerCorgiJoy(plotID: id, at: date)
        case let .parkedCar(id), let .commuteCar(id), let .queuedCar(id):
            director.triggerCarHonk(carID: id, at: date)
        case let .tree(x, y, z, bloomingCherry):
            director.triggerLeafBurst(x: x, y: y, z: z, bloomingCherry: bloomingCherry, at: date)
        case let .plot(id), let .civicIsland(id):
            director.triggerPlotPulse(plotID: id, at: date)
            selectedPlotID = id
        case .duck, .worksGate, .activity:
            break // Their click bubbles follow the painted entity.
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



/// Marks HUD chrome that sits above the diorama so scroll-wheel zoom
/// leaves inspector lists, zoom keys, and the route chip alone.
struct CitySceneScrollOccluder: NSViewRepresentable {
    func makeNSView(context: Context) -> CitySceneScrollOccluderView {
        CitySceneScrollOccluderView()
    }

    func updateNSView(_ nsView: CitySceneScrollOccluderView, context: Context) {}
}

final class CitySceneScrollOccluderView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
enum CitySceneScrollZoom {
    static func occluderContains(_ locationInWindow: NSPoint, in root: NSView) -> Bool {
        if let occluder = root as? CitySceneScrollOccluderView {
            let local = occluder.convert(locationInWindow, from: nil)
            if !occluder.isHiddenOrHasHiddenAncestor, occluder.bounds.contains(local) {
                return true
            }
        }
        for subview in root.subviews where occluderContains(locationInWindow, in: subview) {
            return true
        }
        return false
    }

    static func shouldZoom(
        eventWindow: NSWindow?,
        sceneWindow: NSWindow?,
        locationInScene: CGPoint,
        sceneBounds: CGRect,
        locationInWindow: NSPoint,
        contentView: NSView?
    ) -> Bool {
        guard eventWindow === sceneWindow, sceneWindow != nil else { return false }
        guard sceneBounds.contains(locationInScene) else { return false }
        if let contentView, occluderContains(locationInWindow, in: contentView) {
            return false
        }
        return true
    }
}

/// Sky, stars, and cloud banks. Inputs exclude the camera so pan and zoom
/// do not re-evaluate this canvas.
struct CityBackdropView: View, Equatable {
    let scape: CityScape
    let staticPaths: CitySceneStaticPaths
    let geometrySignature: String
    let sample: CityPalette.Sample
    let date: Date
    let tier: WeatherTier
    let wind: Double
    let cloudTravel: Double
    let reduceMotion: Bool
    let renderStyle: CityRenderStyle

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.geometrySignature == rhs.geometrySignature
            && lhs.sample == rhs.sample
            && lhs.date == rhs.date
            && lhs.tier == rhs.tier
            && lhs.wind == rhs.wind
            && lhs.cloudTravel == rhs.cloudTravel
            && lhs.reduceMotion == rhs.reduceMotion
            && lhs.renderStyle == rhs.renderStyle
    }

    var body: some View {
        Canvas { context, size in
            CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: reduceMotion, renderStyle: renderStyle)
                .drawBackdrop(
                    context: &context,
                    size: size,
                    sample: sample,
                    date: date,
                    tier: tier,
                    wind: wind,
                    cloudTravel: cloudTravel
                )
        }
    }
}

private struct ScrollWheelZoomCapture: NSViewRepresentable {
    let onScroll: (CGPoint, CGFloat) -> Bool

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

        var onScroll: ((CGPoint, CGFloat) -> Bool)?
        nonisolated(unsafe) private var scrollMonitor: Any?
        private weak var monitoredWindow: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if scrollMonitor != nil, monitoredWindow === window { return }
            removeScrollMonitor()
            guard let window else { return }
            monitoredWindow = window
            scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { [weak self] event in
                guard let self else { return event }
                return self.handleScroll(event) ? nil : event
            }
        }

        deinit {
            if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        }

        override func scrollWheel(with event: NSEvent) {
            if scrollMonitor == nil, handleScroll(event) {
                return
            }
            super.scrollWheel(with: event)
        }

        private func handleScroll(_ event: NSEvent) -> Bool {
            let location = convert(event.locationInWindow, from: nil)
            guard CitySceneScrollZoom.shouldZoom(
                eventWindow: event.window,
                sceneWindow: window,
                locationInScene: location,
                sceneBounds: bounds,
                locationInWindow: event.locationInWindow,
                contentView: window?.contentView
            ) else { return false }
            return onScroll?(location, event.scrollingDeltaY) ?? false
        }

        private func removeScrollMonitor() {
            if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
            scrollMonitor = nil
            monitoredWindow = nil
        }
    }
}
