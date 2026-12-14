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
    static func plate(anchoredAt point: CGPoint, canvasSize: CGSize, avoiding hud: [CGRect] = [],
                      measure: (CGFloat) -> CGSize) -> CGRect? {
        let screen = CGRect(origin: .zero, size: canvasSize).insetBy(dx: 4, dy: 4)
        guard screen.width > 14, screen.height >= 22 else { return nil }
        var regions = [screen]
        for obstacle in hud {
            let blocked = obstacle.insetBy(dx: -4, dy: -4)
            regions = regions.flatMap { region -> [CGRect] in
                let cut = region.intersection(blocked)
                guard !cut.isEmpty else { return [region] }
                // Overlap the strips at their corners so a plate can use the
                // full width above or below a card, or its full height beside it.
                return [
                    CGRect(x: region.minX, y: region.minY, width: cut.minX - region.minX, height: region.height),
                    CGRect(x: cut.maxX, y: region.minY, width: region.maxX - cut.maxX, height: region.height),
                    CGRect(x: region.minX, y: region.minY, width: region.width, height: cut.minY - region.minY),
                    CGRect(x: region.minX, y: cut.maxY, width: region.width, height: region.maxY - cut.maxY),
                ].filter { $0.width > 14 && $0.height >= 22 }
            }
        }
        var best: CGRect?
        var bestCost = CGFloat.infinity
        var measurements: [CGFloat: CGSize] = [:]
        for region in regions {
            let width = min(380, region.width)
            let size = measurements[width] ?? measure(width)
            measurements[width] = size
            guard size.width <= region.width, size.height <= region.height else { continue }
            for below in [false, true] {
                let x = min(max(region.minX, point.x + 8), region.maxX - size.width)
                let desiredY = below ? point.y + 8 : point.y - size.height - 4
                let y = min(max(region.minY, desiredY), region.maxY - size.height)
                let rect = CGRect(x: x, y: y, width: size.width, height: size.height)
                let dx = max(rect.minX - point.x, point.x - rect.maxX, 0)
                let dy = max(rect.minY - point.y, point.y - rect.maxY, 0)
                let coversAnchor = rect.insetBy(dx: -2, dy: -2).contains(point)
                let cost = hypot(dx, dy) + (rect.maxY <= point.y - 4 ? 0 : 8)
                    + (coversAnchor ? 36 : 0) + (below ? 0.5 : 0)
                if cost < bestCost { bestCost = cost; best = rect }
            }
        }
        return best
    }
}

private enum CityTooltipHUD: PreferenceKey {
    static let defaultValue: [CGRect] = []
    static let coordinateSpace = "city-tooltip-hud"

    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) { value.append(contentsOf: nextValue()) }
}

private extension View {
    func avoidsCityTooltip() -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(key: CityTooltipHUD.self,
                                       value: [proxy.frame(in: .named(CityTooltipHUD.coordinateSpace))])
                    .allowsHitTesting(false)
            }
        }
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

    /// Viewport culling of the live overlay (render plan, ground tiles).
    /// Off, every object is issued and the canvas clip alone trims it: the
    /// reference that culled frames must match pixel for pixel.
    /// Written only by tests, before rendering on the main thread.
    nonisolated(unsafe) static var viewportCulling = true
}

enum CityScapeUpdatePlan: Equatable {
    case unchanged
    case activityOnly
    case fullBuild
}

/// The geometry signature is the only rebuild key. Keep the COW node arrays
/// intact: visual buckets cannot decide whether job and resource facts changed.
struct CityScapeContent: Equatable {
    let geometry: String
    let nodes: [ClusterNode]
    let cpuNodes: [ClusterNode]
    let pending: [PendingJob]
    let cpuPending: [PendingJob]

    init(_ snapshot: ClusterSnapshot) {
        geometry = CityScape.geometrySignature(of: snapshot)
        nodes = snapshot.nodes
        cpuNodes = snapshot.cpuNodes
        pending = snapshot.pending
        cpuPending = snapshot.cpuPending
    }

    func hasSameNodes(as other: Self) -> Bool {
        nodes == other.nodes && cpuNodes == other.cpuNodes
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
    /// Ground-plane radius of the drawn canopy, not a walking obstacle.
    static func treeCanopyRadius(_ tree: Tree) -> CGFloat {
        CityVoxelTree.model(for: tree).canopyRadius(tree)
    }
    /// Extra clearing toward the viewer: a tree standing in front of the camp
    /// projects its crown up over the tents, so the front arc opens wider.
    static let campFrontClearance: CGFloat = 2.5

    /// Whether a forest tree or its crown stands inside a camp's clearing.
    static func campClearingExcludes(_ tree: Tree, camp: CGPoint) -> Bool {
        let dx = tree.x - camp.x, dy = tree.y - camp.y
        let distance = hypot(dx, dy)
        let frontness = distance > 0 ? max(0, (dx + dy) / (distance * 2.squareRoot())) : 0
        let reach = distance - campFrontClearance * frontness
        return reach < campClearingRadius || reach - treeCanopyRadius(tree) < campRingRadius + 0.3
    }
    let agentLayoutID = UUID()
    /// Projected paint of one road layer, filled pass by pass so every
    /// sidewalk sits under every curb, every curb under all asphalt, and the
    /// markings on top: corners and tees then read as one paved surface.
    struct RoadPaint {
        var sidewalk = Path()
        var sidewalkJoints = Path()
        var curb = Path()
        var curbLip = Path()
        var asphalt = Path()
        var goldDashes = Path()
        var goldSolid = Path()
        var streetDashes = Path()
        var zebra = Path()
        var stopBars = Path()
        var cracks = Path()
        var weeds = Path()
        var rubble = Path()
        var tracks = Path()
    }

    struct RoadPaintBatch {
        let layer: CityRoadNetwork.Layer
        let stage: AbandonmentStage
        let paint: RoadPaint
    }

    /// Retained asphalt and curb paint with low raised curbs and wheel stops.
    struct ParkingPaint {
        private(set) var curb = Path()
        private(set) var asphalt = Path()
        private(set) var planting = Path()
        private(set) var aprons = Path()
        private(set) var curbReturns = Path()
        private(set) var curbReturnFeet = Path()
        private(set) var lines = Path()
        private(set) var stalls = Path()
        private(set) var stopBases = Path()
        private(set) var stopEnds = Path()
        private(set) var stopFronts = Path()
        private(set) var stopTops = Path()

        init(lots: [CityParkingLot]) {
            func add(_ rect: CGRect, to path: inout Path) {
                guard rect.width > 0, rect.height > 0 else { return }
                path.addPath(CitySceneStaticPaths.closedPath(CitySceneStaticPaths.projectedCorners(rect)))
            }
            let edge = CityRoadNetwork.curbWidth
            for lot in lots {
                add(lot.rect, to: &curb)
                let inside = lot.rect.insetBy(dx: edge, dy: edge)
                add(inside, to: &asphalt)
                addDriveway(lot, edge: edge)
                for rowHeading: CGFloat in [-1, 1] {
                    let row = lot.stalls.reduce(CGRect.null) { bounds, stall in
                        stall.heading.dy * rowHeading > 0 ? bounds.union(stall.rect) : bounds
                    }
                    guard !row.isNull else { continue }
                    let atNorth = rowHeading < 0
                    let stripStart = atNorth ? inside.minY : row.maxY + 0.12
                    let stripEnd = atNorth ? row.minY - 0.12 : inside.maxY
                    if stripEnd > stripStart {
                        add(CGRect(x: row.minX - 0.27, y: stripStart,
                                   width: row.width + 0.54, height: stripEnd - stripStart), to: &planting)
                    }
                }
                let aisle = lot.aisleRect
                if let start = lot.stalls.first?.rect.minX, let end = lot.stalls.last?.rect.maxX {
                    for y in [aisle.minY + 0.13, aisle.maxY - 0.13] {
                        add(CGRect(x: start, y: y, width: end - start, height: 0.055), to: &lines)
                    }
                }
                for stall in lot.stalls {
                    let rect = stall.rect
                    let pointsNorth = stall.heading.dy < 0
                    let head = pointsNorth ? rect.minY : rect.maxY
                    let stripe: CGFloat = 0.08
                    let markStart = rect.minY + (pointsNorth ? 0 : 0.12)
                    let markLength = rect.height - 0.12
                    for x in [rect.minX, rect.maxX] {
                        add(CGRect(x: x - stripe / 2, y: markStart, width: stripe, height: markLength), to: &stalls)
                    }
                    add(CGRect(x: rect.minX, y: head - stripe / 2, width: rect.width, height: stripe), to: &stalls)
                    let stopWidth = rect.width * 0.58
                    let stopY = head - stall.heading.dy * 0.16
                    let stop = CGRect(x: rect.midX - stopWidth / 2, y: stopY - 0.065, width: stopWidth, height: 0.13)
                    add(stop.insetBy(dx: -0.035, dy: -0.025), to: &stopBases)
                    let base = CitySceneStaticPaths.projectedCorners(stop)
                    let top = CitySceneStaticPaths.projectedCorners(
                        stop.insetBy(dx: 0.035, dy: 0.022), z: CityScale.world(3)
                    )
                    stopEnds.addPath(CitySceneStaticPaths.closedPath([top[1], base[1], base[2], top[2]]))
                    stopFronts.addPath(CitySceneStaticPaths.closedPath([top[3], top[2], base[2], base[3]]))
                    stopTops.addPath(CitySceneStaticPaths.closedPath(top))
                }
            }
        }

        private mutating func addDriveway(_ lot: CityParkingLot, edge: CGFloat) {
            let drive = lot.drivewayRect
            let alongX = drive.maxX <= lot.rect.minX || drive.minX >= lot.rect.maxX
            let road = alongX ? lot.roadAccess.x : lot.roadAccess.y
            let entrance = alongX ? lot.aisleEntrance.x : lot.aisleEntrance.y
            let direction: CGFloat = road < entrance ? 1 : -1
            let start = alongX
                ? (direction > 0 ? drive.minX : drive.maxX)
                : (direction > 0 ? drive.minY : drive.maxY)
            let length = alongX ? drive.width : drive.height
            let half = (alongX ? drive.height : drive.width) / 2
            let radius = min(0.52, length * 0.30)
            func p(_ u: CGFloat, _ v: CGFloat, _ z: CGFloat = 0) -> CGPoint {
                alongX ? IsoProjection.project(start + direction * u, drive.midY + v, z)
                       : IsoProjection.project(drive.midX + v, start + direction * u, z)
            }

            // Keep the authored lane width through the throat; round out both
            // mouths to turn the roadside and lot curbs back into the apron.
            let beyondLot = length + edge + 0.03
            aprons.move(to: p(-0.03, -half - radius))
            aprons.addLine(to: p(0, -half - radius))
            aprons.addQuadCurve(to: p(radius, -half), control: p(0, -half))
            aprons.addLine(to: p(length - radius, -half))
            aprons.addQuadCurve(to: p(length, -half - radius), control: p(length, -half))
            aprons.addLine(to: p(beyondLot, -half - radius))
            aprons.addLine(to: p(beyondLot, half + radius))
            aprons.addLine(to: p(length, half + radius))
            aprons.addQuadCurve(to: p(length - radius, half), control: p(length, half))
            aprons.addLine(to: p(radius, half))
            aprons.addQuadCurve(to: p(0, half + radius), control: p(0, half))
            aprons.addLine(to: p(-0.03, half + radius))
            aprons.closeSubpath()

            func addReturns(z: CGFloat, to path: inout Path) {
                for side: CGFloat in [-1, 1] {
                    let v = side * (half + edge / 2)
                    let mouth = v + side * radius
                    path.move(to: p(0, mouth, z))
                    path.addQuadCurve(to: p(radius, v, z), control: p(0, v, z))
                    path.addLine(to: p(length - radius, v, z))
                    path.addQuadCurve(to: p(length, mouth, z), control: p(length, v, z))
                }
            }
            addReturns(z: 0, to: &curbReturnFeet)
            addReturns(z: CityScale.world(3), to: &curbReturns)
        }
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
    let river: Path
    let riverIsland: Path
    /// Road paint per network layer; the painter picks the active layers.
    let roadPaint: [CityRoadNetwork.Layer: RoadPaint]
    let roadBatches: [RoadPaintBatch]
    let roadFrontages: CityRoadFrontages
    let lampFeet: [CGPoint]
    let lampIndex: ProjectedCullIndex
    let asphalt: Path
    let parkingPaint: ParkingPaint
    let puddleAnchors: [CityRoadNetwork.Puddle]
    let puddleInk: [CityWeatherFX.PuddleInk]
    let puddleIndex: ProjectedCullIndex
    let bridgeTop: Path
    let renderBoundsByPlotID: [String: CGRect]
    /// `renderBoundsByPlotID` grown by the reach of the plot's building
    /// lights onto neighbouring receivers, so a light on an off-screen lot
    /// still shades what it touches on screen.
    let lightBoundsByPlotID: [String: CGRect]
    /// World-space placement registry: every static feature's footprint.
    let occupancy: CityOccupancy
    /// Resolved sidewalk props and reserved parking geometry.
    let placement: CityPlacementPlan
    /// Woodland clusters scattered in the terrain margin outside the city
    /// core, far-to-near painter order. Pure scape geometry.
    let forest: [Tree]
    /// Oversized storybook tree anchoring one woodland clearing.
    let giantTree: Tree
    /// Small woodland destinations cut into successful forest clusters.
    let campgrounds: [Campground]
    /// The illustrated sprite style keeps its authored horizon artwork.
    let mountains: [Mountain]
    let terrain: CityTerrainField
    var canyon: CanyonTerrain? { terrain.canyon }
    let kaijuHabitat: CityWorldDirector.KaijuHabitat
    private struct TreeFoot: Hashable { let x: CGFloat; let y: CGFloat }
    private let raisedForest: [TreeFoot: (z: CGFloat, receiver: Path)]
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
    let forestIndex: ProjectedCullIndex
    let forestShadowIndex: ProjectedCullIndex
    let propIndex: ProjectedCullIndex
    let propShadowIndex: ProjectedCullIndex
    /// Version, road segments, intersections, crosswalks, sidewalk flag,
    /// followed by the retained plot and parking-lot rectangles.
    let geometrySignature: [Int]

    init(scape: CityScape) {
        let terrainBounds = Self.groundBounds(plots: scape.plots)
        self.groundWorldBounds = terrainBounds
        self.ground = Self.closedPath([
            IsoProjection.project(terrainBounds.minX, terrainBounds.minY),
            IsoProjection.project(terrainBounds.maxX, terrainBounds.minY),
            IsoProjection.project(terrainBounds.maxX, terrainBounds.maxY),
            IsoProjection.project(terrainBounds.minX, terrainBounds.maxY),
        ])
        let golem = CityRenderer.sleepingTitanGeometry(worldBounds: terrainBounds).worldFootprintBounds
        let titanKeepout = golem.insetBy(dx: -2, dy: -2)
        let civicPlots = scape.plots.filter(\.isCivic)
        let titanShift = CityRenderer.titanWorldOffset(for: golem, in: terrainBounds, civicPlots: civicPlots)
        let terrace = CGRect(x: golem.midX + titanShift.width - 15, y: golem.midY + titanShift.height - 13.4,
                             width: 30, height: 26.8)
        // Woodland: three broad, dense hashed destinations rather than a
        // uniform tree blanket. Every tree and campground center is rejected
        // near terrain edges, plots, streets, the avenue, river, bridge,
        // plazas, and mountains. Pure retained scape geometry.
        let plotKeepouts = scape.plots.map {
            CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.d).insetBy(dx: -4, dy: -4)
        }
        let lotKeepouts = scape.parkingLots.flatMap { [$0.rect, $0.drivewayRect] }
        let chasm = CityRenderer.worksChasmBounds(
            plots: civicPlots, groundWorldBounds: terrainBounds, gate: scape.worksGate
        )
        let canyon = chasm.map { CanyonTerrain(rim: $0, plots: civicPlots) }
        let deckKeepout = CityBridge.natureClearance
        func clearsReservedGround(_ rect: CGRect) -> Bool {
            !deckKeepout.intersects(rect) && !(chasm?.intersects(rect) ?? false)
                && !lotKeepouts.contains { $0.intersects(rect) }
        }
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
        // Horizon art and its placement reservations for the sprite style.
        // Voxel ground has an independent, continuous heightfield.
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

                let companion = CGRect(
                    x: candidate.companionX - candidate.companionRadius,
                    y: candidate.companionY - candidate.companionRadius,
                    width: 2 * candidate.companionRadius, height: 2 * candidate.companionRadius
                )
                if safeTerrain.contains(candidate.footprint),
                   clearsReservedGround(candidate.footprint.union(companion)),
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
            let height = 1 + CGFloat((slotHash >> 28) % 4)
            guard !plotKeepouts.contains(where: {
                $0.insetBy(dx: -2, dy: -2).contains(point)
            }),
            streets.allSatisfy({
                Self.polylineDistance(from: point, to: $0) > radius + 2.5
            }),
            arterialClearance(point) > radius + 1,
            Self.polylineDistance(from: point, to: scape.river) > radius + 3,
            clearsReservedGround(CGRect(x: px - radius, y: py - radius, width: 2 * radius, height: 2 * radius)),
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
                && clearsReservedGround(CGRect(x: point.x - 2, y: point.y - 2, width: 4, height: 4))
                && !riverKeepout.contains(point)
                && !titanKeepout.contains(point)
                && !terrace.insetBy(dx: -1, dy: -1).contains(point)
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
        // Preserve three dense camp woods, then seed smaller, looser
        // copses in the open valley. Both obey the same canopy keepouts.
        let groveBudget = min(22, Int(terrainBounds.width * terrainBounds.height / 5_000))
        for candidate in 0..<192 {
            guard successfulClusterCenters.count < 3 + groveBudget else { break }
            let copse = successfulClusterCenters.count >= 3
            let clusterHash = UInt(bitPattern: Self.forestHash(
                "forest-destination-\(candidate)"
            ))
            let center = CGPoint(
                x: forestBounds.minX
                    + CGFloat(clusterHash % 997) / 997 * forestBounds.width,
                y: forestBounds.minY
                    + CGFloat((clusterHash >> 10) % 991) / 991 * forestBounds.height
            )
            // Leave an approach from the eastern meadow to the river.
            // Reserve the whole copse radius, not just its first trunk.
            if copse {
                let station = min(1, max(0, (center.y - 28) / 112))
                let bank = CityScape.riverPoint(station, lateral: CityScape.riverHalfWidth(station)
                                               + CityScape.riverLagoonBulge(station))
                if hypot(center.x - bank.x, center.y - bank.y) < 36 { continue }
            }
            guard acceptsWoodlandPoint(center),
                  successfulClusterCenters.allSatisfy({
                      hypot($0.x - center.x, $0.y - center.y) >= forestCenterSpacing
                  })
            else { continue }

            let treeCount = copse ? 6 + Int((clusterHash >> 20) % 9) : 132 + Int((clusterHash >> 20) % 24)
            let reach = copse ? 5 + CGFloat((clusterHash >> 31) % 6) : forestClusterRadius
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
                let radius = reach * sqrt(CGFloat((treeHash >> 12) % 4_093) / 4_093)
                let point = CGPoint(
                    x: center.x + cos(angle) * radius,
                    y: center.y + sin(angle) * radius * ovalScale
                )
                guard acceptsWoodlandPoint(point) else { continue }
                let sizes = Tree.woodlandSizes
                let size = sizes.lowerBound
                    + CGFloat((treeHash >> 24) % 71) / 71 * (sizes.upperBound - sizes.lowerBound)
                clusterTrees.append(Tree(x: point.x, y: point.y, size: size))
            }
            guard clusterTrees.count >= (copse ? 4 : 68) else { continue }
            successfulClusterCenters.append(center)
            forest.append(contentsOf: clusterTrees)
        }

        let landmarkRadius = Self.treeCanopyRadius(Tree(x: 0, y: 0, size: Tree.landmarkSize))
        let landmarkSeed = forest.lazy.filter { tree in
            clearsReservedGround(CGRect(x: tree.x - landmarkRadius, y: tree.y - landmarkRadius,
                                        width: 2 * landmarkRadius, height: 2 * landmarkRadius))
        }.max { lhs, rhs in
            func plotClearance(_ tree: Tree) -> CGFloat {
                plotKeepouts.map { rect in
                    hypot(tree.x - rect.midX, tree.y - rect.midY)
                }.min() ?? 0
            }
            return plotClearance(lhs) < plotClearance(rhs)
        } ?? Tree(x: terrainBounds.minX + 8, y: terrainBounds.minY + 8, size: 1)
        let landmark = Tree(x: landmarkSeed.x, y: landmarkSeed.y, size: Tree.landmarkSize)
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
                  clearsReservedGround(CGRect(x: center.x - 6.5, y: center.y - 6.5, width: 13, height: 13)),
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
                Self.campClearingExcludes(tree, camp: $0.center)
            }
        }
        // These trees are intentional fixtures on the landscaped strips.
        // The same retained tree pipeline supplies culling, shadows, and hits.
        let woodlandCount = forest.count
        for lot in scape.parkingLots {
            for point in lot.treePositions {
                forest.append(Tree(x: point.x, y: point.y, size: 0.55))
            }
        }
        self.campgrounds = campgrounds
        self.giantTree = landmark
        let islandPolygon = CityScape.riverIslandPolygon()
        self.river = Self.closedPath(scape.river.map { IsoProjection.project($0.0, $0.1) })
        self.riverIsland = Self.closedPath(islandPolygon.map { IsoProjection.project($0.0, $0.1) })

        let roadBatches = Self.makeRoadPaint(scape: scape)
        let roadPaint = Dictionary(uniqueKeysWithValues: roadBatches.map { ($0.layer, $0.paint) })
        self.roadPaint = roadPaint
        self.roadBatches = roadBatches
        self.roadFrontages = CityRoadFrontages(scape: scape)
        let lampFeet = scape.lamps.map { IsoProjection.project($0.0, $0.1) }
        self.lampFeet = lampFeet
        self.lampIndex = ProjectedCullIndex(bounds: lampFeet.map {
            CGRect(x: $0.x - 0.05, y: $0.y - 0.05, width: 0.1, height: 0.1)
        })
        self.asphalt = Self.pavedPath(roadBatches, includeCivic: chasm == nil)
        self.parkingPaint = ParkingPaint(lots: scape.parkingLots)
        self.bridgeTop = CityBridgeArtwork.receiver
        var renderBoundsByPlotID: [String: CGRect] = [:]
        var lightBoundsByPlotID: [String: CGRect] = [:]
        for plot in scape.plots {
            var bounds = Self.renderBounds(for: plot)
            if !plot.isCivic {
                for building in plot.buildings {
                    var roof = CityVoxelBuildings.worldBounds(plot: plot, building: building).projectedBounds
                    // The chimney may be offscreen below an eight-unit plume.
                    roof.origin.y -= 8 * IsoProjection.fz
                    roof.size.height += 8 * IsoProjection.fz
                    bounds = bounds.union(roof)
                }
                for tree in plot.trees {
                    let model = CityVoxelTree.model(for: tree)
                    bounds = bounds.union(model.visualBounds(tree, baseZ: CityScale.plotSlabHeight, includeWind: true))
                }
            }
            // Every cast shadow of a lot (towers, crowns, rising shells)
            // is clipped to its own podium, inside these bounds.
            renderBoundsByPlotID[plot.id] = bounds
            lightBoundsByPlotID[plot.id] = CityRenderPlan.lightBounds(for: bounds)
        }
        self.renderBoundsByPlotID = renderBoundsByPlotID
        self.lightBoundsByPlotID = lightBoundsByPlotID

        // Placement awareness: register woodland + campgrounds alongside the
        // scape-derived footprints, then resolve props and parking geometry once.
        var occupancy = CityOccupancy(scape: scape)
        // Forest trees reserve their canopy for placement; feet only route
        // around the trunk.
        for (index, tree) in forest.enumerated() {
            let model = CityVoxelTree.model(for: tree)
            if index < woodlandCount {
                occupancy.register(center: (tree.x, tree.y), half: model.canopyRadius(tree), tag: .woodland)
            }
            occupancy.register(center: (tree.x, tree.y), half: model.trunkRadius(tree), tag: .tree)
        }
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
        var placement = CityPlacementResolver.resolve(
            scape: scape,
            occupancy: &occupancy,
            groundBounds: terrainBounds,
            undressedStreets: Set(scape.localStreets.indices.filter {
                CityRenderer.isUnpaintedCivicStreet(scape.localStreets[$0], chasm: chasm, gate: scape.worksGate)
            })
        )
        // Fantasy sites claim open meadow after every prop and car, so
        // nothing placed earlier shifts; knolls below yield to them.
        placement.fantasy = CityFantasySites.resolve(
            scape: scape, occupancy: &occupancy, groundBounds: terrainBounds
        )
        self.placement = placement
        // Knolls stand on open meadow only: a candidate whose square touches
        // anything registered so far (props and activities included) is
        // dropped; each kept knoll reserves its square as terrain.
        var keptHills: [Hill] = []
        for hill in hills where CityVoxelTerrain.hillIsClear(hill, occupancy: occupancy) {
            occupancy.register(rect: CityVoxelTerrain.hillFootprint(hill), tag: .terrain)
            keptHills.append(hill)
        }
        self.hills = keptHills.sorted {
            ($0.x + $0.y) != ($1.x + $1.y) ? ($0.x + $0.y) < ($1.x + $1.y) : $0.x < $1.x
        }
        let habitat = CityWorldDirector.KaijuHabitat(bounds: terrainBounds, occupancy: occupancy)
        self.kaijuHabitat = habitat
        let quay = CityVoxelWaterfront.quayBox, booth = CityVoxelWaterfront.boothBox
        let landing = CGRect(x: min(quay.minX, booth.minX), y: min(quay.minY, booth.minY),
                             width: max(quay.maxX, booth.maxX) - min(quay.minX, booth.minX),
                             height: max(quay.maxY, booth.maxY) - min(quay.minY, booth.minY))
        var reserves = [titanKeepout, terrace, deckKeepout, landing]
        // A route's legs are orthogonal. The union of the translated endpoint
        // boxes is the swept footprint, so no frame has to regrade terrain.
        let kaijuFootprint = CityCreatureGeometry.kaijuFootprint(for: .init(x: 0, y: 0, heading: -1, bob: 0))
        if habitat.corridor.segments.isEmpty {
            let point = habitat.corridor.sample(distance: 0)
            reserves.append(kaijuFootprint.offsetBy(dx: point.x, dy: point.y))
        } else {
            for leg in habitat.corridor.segments {
                reserves.append(kaijuFootprint.offsetBy(dx: leg.startX, dy: leg.startY)
                    .union(kaijuFootprint.offsetBy(dx: leg.endX, dy: leg.endY)))
            }
        }
        let terrain = CityTerrainField(bounds: terrainBounds, roads: scape.roadNetwork, occupancy: occupancy,
                                       reserves: reserves, hills: keptHills, island: islandPolygon, canyon: canyon)
        self.terrain = terrain
        for tree in terrain.foothillPines(avoiding: forest, occupancy: occupancy) {
            occupancy.register(center: (tree.x, tree.y), half: CityVoxelTree.pine.trunkRadius(tree), tag: .tree)
            forest.append(tree)
        }
        let sortedForest = forest.sorted {
            ($0.x + $0.y) != ($1.x + $1.y) ? ($0.x + $0.y) < ($1.x + $1.y) : $0.x < $1.x
        }
        self.forest = sortedForest
        var raised: [TreeFoot: (z: CGFloat, receiver: Path)] = [:]
        var forestProjected: [CGRect] = [], forestShadows: [CGRect] = []
        forestProjected.reserveCapacity(sortedForest.count)
        forestShadows.reserveCapacity(sortedForest.count)
        for tree in sortedForest {
            let z = max(0, terrain.elevation(tree.x, tree.y))
            if z > 0 {
                let radius = CityVoxelTree.model(for: tree).trunkRadius(tree) * 2.5
                raised[TreeFoot(x: tree.x, y: tree.y)] = (z, terrain.contactSurface(x: tree.x, y: tree.y, radius: radius, z: z))
            }
            forestProjected.append(Self.forestTreeProjectedBounds(tree, baseZ: z))
            forestShadows.append(Self.forestTreeShadowBounds(tree, baseZ: z))
        }
        self.raisedForest = raised
        self.forestProjectedBounds = forestProjected
        self.forestIndex = ProjectedCullIndex(bounds: forestProjected)
        self.forestShadowIndex = ProjectedCullIndex(bounds: forestShadows)
        self.occupancy = occupancy
        let puddles = scape.roadNetwork.puddles(avoiding: chasm)
        self.puddleAnchors = puddles
        self.puddleInk = puddles.map(CityWeatherFX.puddleInk)
        self.puddleIndex = ProjectedCullIndex(bounds: puddles.map(\.projectedBounds))

        let plotBounds = scape.plots.map(Self.renderBounds)
        self.framedPlotScreenBounds = plotBounds
        self.framedWorldBounds = Self.computeFramedWorldBounds(
            plotScreenBounds: plotBounds,
            ground: self.ground,
            mountains: self.mountains,
            relief: terrain.projectedBounds
        )
        let propBounds = self.placement.props.map(Self.propProjectedBounds)
        self.propProjectedBounds = propBounds
        self.propIndex = ProjectedCullIndex(bounds: propBounds)
        self.propShadowIndex = ProjectedCullIndex(bounds: self.placement.props.map(Self.propShadowBounds))
        var signature = [
            2,
            scape.roadNetwork.segments.count,
            scape.roadNetwork.intersections.count,
            scape.roadNetwork.crosswalks.count,
            roadPaint[.city]?.sidewalk.isEmpty == false ? 1 : 0,
            scape.plots.count,
            scape.parkingLots.count,
        ]
        func appendRect(_ rect: CGRect) {
            for value in [rect.minX, rect.minY, rect.width, rect.height] {
                signature.append(Int((value * 1000).rounded()))
            }
        }
        for plot in scape.plots { appendRect(CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d)) }
        for lot in scape.parkingLots {
            appendRect(lot.rect)
            appendRect(lot.drivewayRect)
        }
        self.geometrySignature = signature
    }

    func matchesFramedScape(_ scape: CityScape) -> Bool {
        guard scape.plots.count == framedPlotScreenBounds.count else { return false }
        for (plot, cached) in zip(scape.plots, framedPlotScreenBounds) where Self.renderBounds(for: plot) != cached {
            return false
        }
        return true
    }

    func forestIndices(intersecting rect: CGRect) -> [Int] {
        forestIndex.indices(intersecting: rect)
    }

    func forestSurfaceZ(_ tree: Tree) -> CGFloat {
        raisedForest[TreeFoot(x: tree.x, y: tree.y)]?.z ?? 0
    }

    func forestShadowReceiver(_ tree: Tree) -> Path? {
        raisedForest[TreeFoot(x: tree.x, y: tree.y)]?.receiver
    }

    func forestShadowIndices(intersecting rect: CGRect) -> [Int] {
        forestShadowIndex.indices(intersecting: rect)
    }

    func propIndices(intersecting rect: CGRect) -> [Int] {
        propIndex.indices(intersecting: rect)
    }

    func propShadowIndices(intersecting rect: CGRect) -> [Int] {
        propShadowIndex.indices(intersecting: rect)
    }

    static func computeFramedWorldBounds(
        plotScreenBounds: [CGRect],
        ground: Path,
        mountains: [Mountain],
        relief: CGRect
    ) -> CGRect {
        let plotBounds = plotScreenBounds.reduce(CGRect.null) { $0.union($1) }
        let groundRect = ground.boundingRect
        let groundedSlab = CGRect(
            x: groundRect.minX,
            y: groundRect.minY,
            width: groundRect.width,
            height: groundRect.height + 64
        )
        let terrainAndPlots = plotBounds.union(groundedSlab).union(relief)
        return mountains.reduce(terrainAndPlots) { rect, mountain in
            rect.union(mountain.projectedBounds)
        }
    }

    /// Shared index for both render styles. Use the crown silhouette rather
    /// than the trunk, and retain room for illustration assets and shadows.
    static func forestTreeProjectedBounds(_ tree: Tree, baseZ: CGFloat = 0) -> CGRect {
        let foot = IsoProjection.project(tree.x, tree.y, 0)
        let halfW: CGFloat = tree.isGiant ? 72 : 32
        let up: CGFloat = tree.isGiant ? 128 : 52
        let down: CGFloat = tree.isGiant ? 20 : 12
        let sprite = CGRect(x: foot.x - halfW, y: foot.y - up, width: halfW * 2, height: up + down)
        let voxel = CityVoxelTree.model(for: tree).visualBounds(tree, baseZ: baseZ, includeWind: true)
        return sprite.union(voxel).insetBy(dx: -8, dy: -8)
    }

    /// The crown plus the longest sun shadow it lays on the ground.
    static func forestTreeShadowBounds(_ tree: Tree, baseZ: CGFloat = 0) -> CGRect {
        let foot = IsoProjection.project(tree.x, tree.y, 0)
        let voxel = CityVoxelTree.model(for: tree).visualBounds(tree, includeWind: true)
        let shadow = CityLighting.castShadowMargin(height: voxel.height / IsoProjection.fz)
        return forestTreeProjectedBounds(tree, baseZ: baseZ)
            .union(CGRect(origin: foot, size: .zero).insetBy(dx: -shadow.width - 8, dy: -shadow.height - 8))
    }

    static func propProjectedBounds(_ prop: CityPlacementPlan.Prop) -> CGRect {
        // The voxel stamp's contact shadow falls a few pixels past the box.
        prop.worldBox.projectedBounds.insetBy(dx: -12, dy: -12)
    }

    static func propShadowBounds(_ prop: CityPlacementPlan.Prop) -> CGRect {
        let shadow = CityLighting.castShadowMargin(height: prop.worldBox.maxZ)
        return propProjectedBounds(prop).insetBy(dx: -shadow.width, dy: -shadow.height)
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

    func roadCondition(scape: CityScape, stages: [AbandonmentStage], lamps: [CityRoadLampKey: AbandonmentStage],
                       reusing previous: CityRoadClosures?) -> CityRoadCondition? {
        guard !lamps.isEmpty || stages.contains(where: { $0 != .maintained }) else { return nil }
        let paint = Self.makeRoadPaint(scape: scape, wear: Array(zip(roadFrontages.spans, stages)))
        let asphalt = Self.pavedPath(paint, includeCivic: canyon == nil)
        let wet = puddleAnchors.indices.filter { asphalt.contains(puddleAnchors[$0].projected) }
        let puddles = wet.map { puddleAnchors[$0] }
        let detected = roadFrontages.closures(stages: stages)
        let closures = detected.isEmpty ? .empty : previous.flatMap {
            $0.footprints == detected.footprints ? $0 : nil
        } ?? detected
        return CityRoadCondition(paint: paint, lamps: lamps, asphalt: asphalt, puddles: puddles,
                                 puddleInk: wet.map { puddleInk[$0] },
                                 puddleIndex: ProjectedCullIndex(bounds: puddles.map(\.projectedBounds)), closures: closures)
    }

    private static func pavedPath(_ paint: [RoadPaintBatch], includeCivic: Bool) -> Path {
        var path = Path()
        for batch in paint where batch.stage < .derelict && (includeCivic || batch.layer != .civic) {
            path.addPath(batch.paint.asphalt)
        }
        return path
    }

    /// Projected sidewalk and curb bands, joined asphalt, and markings.
    private static func makeRoadPaint(scape: CityScape, wear: [(CityRoadFrontages.Span, AbandonmentStage)] = []) -> [RoadPaintBatch] {
        struct Style: Hashable {
            let layer: CityRoadNetwork.Layer
            let stage: AbandonmentStage
        }
        let network = scape.roadNetwork
        var paint = Dictionary(uniqueKeysWithValues: CityRoadNetwork.Layer.allCases.map {
            (Style(layer: $0, stage: .maintained), RoadPaint())
        })
        func add(_ corners: [CGPoint], to path: inout Path) {
            guard !corners.isEmpty else { return }
            path.addLines(corners.map { IsoProjection.project($0.x, $0.y) })
            path.closeSubpath()
        }
        // Add round patches only at interior joints; the two exposed ends
        // are square, including the flush seam at the bridge.
        let country = network.segments.filter { $0.layer == .country }
        if let first = country.first {
            var layer = RoadPaint()
            for segment in country {
                add(CityRoadNetwork.quad(segment.a, segment.b, half: segment.half,
                                         startExtension: 0, endExtension: 0), to: &layer.asphalt)
                let start = CityBridge.approach.first
                let trim = start.map { segment.a == CGPoint(x: $0.0, y: $0.1) } == true
                    ? -CityRoadNetwork.countryTurnaround : 0
                add(CityRoadNetwork.quad(segment.a, segment.b, half: 0.08,
                                         startExtension: trim, endExtension: 0), to: &layer.goldSolid)
            }
            for sample in CityBridge.approach.dropFirst().dropLast() {
                func joint(radius: CGFloat) -> [CGPoint] {
                    (0..<24).map { step in
                        let angle = -2 * CGFloat.pi * CGFloat(step) / 24
                        return CGPoint(x: sample.0 + radius * cos(angle), y: sample.1 + radius * sin(angle))
                    }
                }
                add(joint(radius: first.half), to: &layer.asphalt)
                add(joint(radius: 0.08), to: &layer.goldSolid)
            }
            paint[Style(layer: .country, stage: .maintained)] = layer
        }
        let grouped = Dictionary(grouping: wear, by: { $0.0.road })
        let curb = CityRoadNetwork.curbWidth
        for (index, road) in network.segments.enumerated() where road.layer != .country {
            var pieces: [(CGPoint, CGPoint, AbandonmentStage)] = []
            for (span, stage) in grouped[index] ?? [] {
                if let last = pieces.last, last.2 == stage {
                    pieces[pieces.count - 1].1 = span.segment.b
                } else {
                    pieces.append((span.segment.a, span.segment.b, stage))
                }
            }
            if pieces.isEmpty { pieces.append((road.a, road.b, .maintained)) }
            var gaps = network.markingGaps(on: road)
            for lot in scape.parkingLots where cityPointSegmentDistance(lot.roadAccess, road.a, road.b) < 0.0001 {
                let station = road.isHorizontal ? lot.roadAccess.x : lot.roadAccess.y
                gaps.append((station - 1.7)...(station + 1.7))
            }
            for (a, b, stage) in pieces {
                let segment = CityRoadNetwork.Segment(a: a, b: b, half: road.half, marking: road.marking,
                                                      layer: road.layer, hasSidewalks: road.hasSidewalks)
                let style = Style(layer: road.layer, stage: stage)
                var batch = paint[style, default: RoadPaint()]
                let sidewalk = CityRoadNetwork.sidewalkWidth(forHalf: road.half)
                let startCap = a == road.a ? network.capExtension(of: road, atStart: true) : 0
                let endCap = b == road.b ? network.capExtension(of: road, atStart: false) : 0
                if stage < .overgrown, segment.hasSidewalks {
                    let startWalk = a == road.a ? startCap + sidewalk : 0
                    let endWalk = b == road.b ? endCap + sidewalk : 0
                    add(CityRoadNetwork.quad(a, b, half: road.half + sidewalk,
                                             startExtension: startWalk, endExtension: endWalk), to: &batch.sidewalk)
                    add(CityRoadNetwork.quad(a, b, half: road.half + curb,
                                             startExtension: startCap + (a == road.a ? curb : 0),
                                             endExtension: endCap + (b == road.b ? curb : 0)), to: &batch.curb)
                    let lip = curb * 0.42
                    add(CityRoadNetwork.quad(a, b, half: road.half + lip,
                                             startExtension: startCap + (a == road.a ? lip : 0),
                                             endExtension: endCap + (b == road.b ? lip : 0)), to: &batch.curbLip)
                    appendSidewalkJoints(for: segment, sidewalk: sidewalk, startExtension: startWalk,
                                         endExtension: endWalk, to: &batch.sidewalkJoints)
                }
                if stage < .derelict {
                    add(CityRoadNetwork.quad(a, b, half: road.half,
                                             startExtension: startCap, endExtension: endCap), to: &batch.asphalt)
                }
                if stage < .overgrown, segment.half >= 1 {
                    appendMarkings(for: segment, gaps: gaps, to: &batch, add: add)
                }
                if stage != .maintained { appendRoadWear(segment, stage: stage, to: &batch, add: add) }
                paint[style] = batch
            }
        }
        func markingStage(at center: CGPoint, horizontal: Bool) -> AbandonmentStage {
            wear.first { span, _ in
                span.segment.layer == .city && span.segment.isHorizontal == horizontal
                    && cityPointSegmentDistance(center, span.segment.a, span.segment.b) < 0.0001
            }?.1 ?? .maintained
        }
        for crosswalk in network.crosswalks {
            let stage = markingStage(at: crosswalk.center, horizontal: crosswalk.crossesHorizontal)
            guard stage < .overgrown else { continue }
            appendZebra(crosswalk, to: &paint[Style(layer: .city, stage: stage), default: RoadPaint()].zebra, add: add)
        }
        for approach in scape.trafficControl.approaches {
            let bar = approach.bar
            let center = CGPoint(x: approach.stopLine.x - approach.right.dx * approach.laneOffset,
                                 y: approach.stopLine.y - approach.right.dy * approach.laneOffset)
            let stage = markingStage(at: center, horizontal: approach.direction.dx != 0)
            guard stage < .overgrown else { continue }
            add([CGPoint(x: bar.minX, y: bar.minY), CGPoint(x: bar.maxX, y: bar.minY),
                 CGPoint(x: bar.maxX, y: bar.maxY), CGPoint(x: bar.minX, y: bar.maxY)],
                to: &paint[Style(layer: .city, stage: stage), default: RoadPaint()].stopBars)
        }
        return CityRoadNetwork.Layer.allCases.flatMap { layer in
            AbandonmentStage.allCases.reversed().compactMap { stage in
                paint[Style(layer: layer, stage: stage)].map { RoadPaintBatch(layer: layer, stage: stage, paint: $0) }
            }
        }
    }

    /// Square world texels preserve the isometric pixel language. Deterioration
    /// is seeded by world station, so it never crawls when the camera pans.
    private static func appendRoadWear(
        _ road: CityRoadNetwork.Segment, stage: AbandonmentStage, to paint: inout RoadPaint,
        add: (_ corners: [CGPoint], _ path: inout Path) -> Void
    ) {
        let length = hypot(road.b.x - road.a.x, road.b.y - road.a.y)
        let dx = (road.b.x - road.a.x) / length, dy = (road.b.y - road.a.y) / length
        let sidewalk = CityRoadNetwork.sidewalkWidth(forHalf: road.half)
        func point(_ along: CGFloat, _ across: CGFloat) -> CGPoint {
            CGPoint(x: road.a.x + along * dx - across * dy, y: road.a.y + along * dy + across * dx)
        }
        func tile(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat, into path: inout Path) {
            add([point(a, c), point(b, c), point(b, d), point(a, d)], &path)
        }
        let pitch: CGFloat = stage == .weathered ? 2.6 : stage == .overgrown ? 0.92 : 0.57
        let origin = road.a.x * dx + road.a.y * dy
        let crossStation = road.a.x * dy + road.a.y * dx
        let first = Int((origin / pitch).rounded(.down))
        let last = Int(((origin + length) / pitch).rounded(.down))
        for i in first...last {
            let start = max(0, CGFloat(i) * pitch - origin)
            let end = min(length, CGFloat(i + 1) * pitch - origin)
            guard end - start > 0.06 else { continue }
            let seed = i &* 73_856_093 ^ Int((crossStation * 64).rounded()) &* 19_349_663
            let sign: CGFloat = seed & 8 == 0 ? -1 : 1
            let grain = CGFloat((seed >> 4) & 7) / 7
            let center = start + (end - start) * (0.25 + 0.35 * grain)
            let edge = road.half
            switch stage {
            case .maintained: break
            case .weathered, .overgrown:
                let opening: CGFloat = stage == .weathered ? 0.065 : 0.115
                let steps = stage == .weathered ? 5 : 7
                for j in 0..<steps {
                    let along = center + CGFloat(j / 2) * opening * (grain > 0.5 ? 0.74 : -0.74)
                    let across = sign * (edge - CGFloat(j + 1) * opening * 1.6)
                    if along >= start, along + opening < end {
                        tile(along, along + opening, across - opening, across + opening, into: &paint.cracks)
                        if j == 2, along + opening * 3 < end {
                            tile(along + opening, along + opening * 3, across - opening / 2, across + opening / 2,
                                 into: &paint.cracks)
                        }
                    }
                }
                if stage == .overgrown {
                    let verge = edge + sidewalk
                    for side: CGFloat in [-1, 1] {
                        let buckle: CGFloat = (side == sign ? grain - 0.5 : 0.5 - grain) * 0.15
                        let stop = max(start, end - (0.11 + grain * 0.22))
                        let inner = edge + min(0, buckle), outer = verge + buckle
                        if stop > start {
                            tile(start, stop, min(side * inner, side * outer), max(side * inner, side * outer),
                                 into: &paint.sidewalk)
                            let curb = edge + 0.135 + buckle
                            tile(start, stop, min(side * inner, side * curb), max(side * inner, side * curb),
                                 into: &paint.curb)
                        }
                    }
                    if seed & 3 != 0 {
                        let rubble = sign * (edge + grain * sidewalk)
                        tile(start, min(end, start + 0.28), rubble - 0.19, rubble + 0.14, into: &paint.rubble)
                    }
                    let clump = sign * (edge - 0.12 + grain * sidewalk)
                    tile(start, min(end, start + 0.22), clump - 0.11, clump + 0.11, into: &paint.weeds)
                    tile(center, min(end, center + 0.14), clump - 0.22, clump - 0.10, into: &paint.weeds)
                }
            case .derelict, .reclaimed:
                if stage == .derelict {
                    let r = edge * (0.76 + grain * 0.21)
                    tile(start, end, -r, r, into: &paint.asphalt)
                    for side: CGFloat in [-1, 1] {
                        let track = side * edge * (0.40 + grain * 0.09)
                        tile(start, end, track - 0.11, track + 0.11, into: &paint.tracks)
                    }
                    if seed & 3 == 1 {
                        let chip = sign * edge * grain * 0.83
                        tile(center, min(end, center + 0.12), chip - 0.05, chip + 0.055, into: &paint.rubble)
                    }
                }
                let curb = sign * (edge + 0.05 + grain * 0.28)
                if seed & (stage == .reclaimed ? 7 : 3) != 0 {
                    tile(center, min(end, center + 0.10 + grain * 0.17), curb - 0.08, curb + 0.08,
                         into: &paint.rubble)
                }
                if stage == .reclaimed || seed & 3 == 0 {
                    let tufts = sign * edge * (grain - 0.35)
                    tile(start, min(end, start + 0.22), tufts - 0.18, tufts + 0.18, into: &paint.weeds)
                    tile(center, min(end, center + 0.15), curb - 0.14, curb + 0.09, into: &paint.weeds)
                }
            }
        }
    }

    /// Transverse slab joints are laid out on a world grid, including the
    /// extended sidewalk at corners. Later paint passes cover junctions and
    /// driveways exactly as they do the concrete underneath.
    private static func appendSidewalkJoints(
        for segment: CityRoadNetwork.Segment, sidewalk: CGFloat,
        startExtension: CGFloat, endExtension: CGFloat, to path: inout Path
    ) {
        let dx = segment.b.x - segment.a.x, dy = segment.b.y - segment.a.y
        let length = hypot(dx, dy)
        let ux = dx / length, uy = dy / length
        let origin = segment.a.x * ux + segment.a.y * uy
        let pitch: CGFloat = 1.5
        let inner = segment.half + CityRoadNetwork.curbWidth
        let outer = segment.half + sidewalk
        var station = ((origin - startExtension) / pitch).rounded(.up) * pitch
        while station < origin + length + endExtension {
            let x = segment.a.x + (station - origin) * ux
            let y = segment.a.y + (station - origin) * uy
            path.move(to: IsoProjection.project(x - uy * inner, y + ux * inner))
            path.addLine(to: IsoProjection.project(x - uy * outer, y + ux * outer))
            path.move(to: IsoProjection.project(x + uy * inner, y - ux * inner))
            path.addLine(to: IsoProjection.project(x + uy * outer, y - ux * outer))
            station += pitch
        }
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
                        line(station, station + 1.2, lateral: lateral,
                             width: 2 * (CityRoadNetwork.boulevardPaintHalfWidth - abs(lateral)), into: &paint.goldDashes)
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

        // Delineate the travel strip where the curb leaves a shoulder.
        // The stripe's inner edge matches the same limit used by car lanes
        // and stop bars; break the paint at every junction and driveway.
        let lane = CityRoadNetwork.rightLaneBounds(half: segment.half, marking: segment.marking)
        let edgeWidth: CGFloat = 0.07
        guard segment.half - lane.upperBound >= 0.22 else { return }
        let edge = lane.upperBound + edgeWidth / 2
        var station = (lo / period).rounded(.up) * period
        while station + 0.72 <= hi {
            if clear(station, station + 0.72) {
                line(station, station + 0.72, lateral: edge, width: edgeWidth, into: &paint.streetDashes)
                line(station, station + 0.72, lateral: -edge, width: edgeWidth, into: &paint.streetDashes)
            }
            station += period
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

    static func groundBounds(plots: [CityPlot]) -> CGRect {
        var bounds = plots.reduce(CityBridge.deck) { bounds, plot in
            bounds.union(CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d))
        }
        for (x, y) in CityBridge.approach + CityScape.riverPolygon() {
            bounds = bounds.union(CGRect(x: x, y: y, width: 0, height: 0))
        }
        var ground = bounds.insetBy(dx: -16, dy: -16)
        // The golem's southern terrace needs solid ground beyond the
        // recessed valley, even on a layout with an incomplete last row.
        let civic = plots.filter(\.isCivic)
        if let rim = CityRenderer.worksChasmBounds(plots: civic, groundWorldBounds: ground, gate: nil) {
            let titan = CityRenderer.sleepingTitanGeometry(worldBounds: ground).worldFootprintBounds
            // Reserve the unshifted footprint: the shift itself shrinks
            // once there is more space between the titan and the plots.
            let terraceNorth = titan.midY - 13.4
            ground.size.height += max(0, ceil(rim.maxY + 2 - terraceNorth))
        }
        return ground
    }

    static func projectedCorners(_ rect: CGRect, z: CGFloat = 0) -> [CGPoint] {
        [IsoProjection.project(rect.minX, rect.minY, z), IsoProjection.project(rect.maxX, rect.minY, z),
         IsoProjection.project(rect.maxX, rect.maxY, z), IsoProjection.project(rect.minX, rect.maxY, z)]
    }

    private static func closedPath(_ points: [CGPoint]) -> Path {
        var path = Path()
        path.addLines(points)
        path.closeSubpath()
        return path
    }

    static func renderBounds(for plot: CityPlot) -> CGRect {
        guard plot.isCivic else { return plot.screenBounds() }
        // Include both extremes even when the deck and rim are off screen:
        // a lower support, waterfall or roof can still project into the view.
        return LandingSite(plot: plot).sweptBounds.projectedBounds.union(plot.screenBounds())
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

    init(isWindowVisible: Bool, isObscured: Bool = false, hasData: Bool = true) {
        self = isWindowVisible && !isObscured && hasData ? .liveTimelines : .frozenCanvases
    }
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
}

/// A clock tick publishes all inputs that must move together. No SwiftUI
/// redraw, hit test, or camera change can step traffic or the crowd.
struct CityScenePublication {
    let date: Date
    let palette: CityPaletteFrame
    let skySample: CityPalette.Sample
    let sky: CityWorldDirector.Sky
    let frame: CityFrameState
    let densityStages: [String: Int]

    @MainActor
    init(director: CityWorldSimulation, scape: CityScape, paths: CitySceneStaticPaths,
         date: Date, band: ZoomBand, reduceMotion: Bool, demo: Bool) {
        self.date = date
        palette = CityPalette.frame(date: date, demo: demo)
        skySample = CityPalette.skySample(date: date, demo: demo)
        sky = director.worldSky(scape: scape, date: date, mood: director.mood, sample: palette.sample,
                                showcase: nil, reduceMotion: reduceMotion)
        densityStages = director.effectiveStages(at: date)
        frame = director.frame(scape: scape, staticPaths: paths, date: date, band: band,
                               reduceMotion: reduceMotion, construction: director.activeDensityTransitions(at: date),
                               sample: palette.sample, sky: sky)
    }
}

extension CityBaseRenderKey {
    static func make(
        scape: CityScape, geometrySignature: String, stages: [String: Int],
        viewport: CGSize, displayScale: CGFloat, paletteBucket: Int, camera: CityCamera, band: ZoomBand,
        storm: Bool, content: CGRect = .infinite, renderStyle: CityRenderStyle = .voxel,
        roadConditionID: UUID? = nil
    ) -> Self {
        _ = scape
        _ = stages
        let bucket = CityBaseLayerPolicy.scaleBucket(for: camera.scale)
        let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: viewport)
        return Self(
            geometrySignature: geometrySignature,
            paletteBucket: paletteBucket,
            displayScale: displayScale,
            scaleBucket: bucket,
            tile: CityBaseLayerPolicy.tileRect(visible: visible, content: content, pixelScale: camera.scale * max(displayScale, 1)),
            content: content,
            band: band,
            storm: storm,
            renderStyle: renderStyle,
            roadConditionID: roadConditionID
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
    let router: RouterState?
    let harness: HarnessLeaseStatus?
    let board: BoardBrief?
    let events: [HubWatchEvent]

    @MainActor
    init(store: ClusterStore, routerStore: RouterStore?, socketPath: String?) {
        if let socketPath, let routerStore, routerStore.answersFrom(socketPath) {
            // A failed refresh retains the last ranking in the Router tab,
            // but it is not a live wait estimate for the map.
            router = routerStore.routerError == nil ? routerStore.routing : nil
            harness = routerStore.leases
            board = routerStore.board
        } else {
            router = nil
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
    @State private var director = CityWorldSimulation(defaults: WindowVisibilityState.captureOverride == nil ? .standard : nil)
    @State private var publication: CityScenePublication?
    @State private var publicationSource: ClusterSource?
    @State private var isSleeping = false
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
    @State private var tooltipHUD: [CGRect] = []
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
    @State private var baseContent = CGRect.null
    @State private var baseCoordinator = CityBaseRenderCoordinator()


    private struct PendingWorld {
        let snapshot: ClusterSnapshot
        let content: CityScapeContent
        let source: ClusterSource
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
        guard !isSleeping, store.hasLoaded, store.activeSource == nil || store.activeSource == store.preferences.source else {
            return false
        }
        return CityRenderUpdatePolicy(isWindowVisible: isWindowVisible, isObscured: isObscured,
                                      hasData: !store.snapshot.nodes.isEmpty || !store.snapshot.cpuNodes.isEmpty) == .liveTimelines
    }

    private var isSceneInteracting: Bool {
        if isDragging || isMagnifying || cameraFlight != nil { return true }
        if let scrollZoomHoldUntil, scrollZoomHoldUntil > Date() { return true }
        return false
    }

    var body: some View {
        let live = isSceneLive
        let source = store.preferences.source
        let renderStyle = store.preferences.cityRenderStyle
        GeometryReader { proxy in
            Group {
                if let publication, publicationSource == source, store.activeSource == nil || store.activeSource == source {
                    sceneLayers(publication, viewport: proxy.size, renderStyle: renderStyle, live: live)
                } else {
                    Color.clear
                }
            }
            .onChange(of: proxy.size, initial: true) { _, size in
                viewportSize = size
                if live {
                    fitCameraIfNeeded()
                    consumeFocusCommand()
                }
            }
        }
        .background(ScrollWheelZoomCapture { location, deltaY in
            guard isSceneLive, viewportSize.width > 0, viewportSize.height > 0 else { return false }
            noteScrollZoom()
            zoom(by: exp(-deltaY * 0.01), anchor: location, viewport: viewportSize)
            return true
        })
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
            isSleeping = true
            director.interruptObservations()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
            isSleeping = false
        }
        .onChange(of: store.lastErrorAt) { _, failure in
            if failure != nil { director.interruptObservations() }
        }
        .onChange(of: live ? source : nil, initial: true) { last, next in
            resetInteraction(focused: next != nil)
            if last != nil { suspendScene() }
            if next != nil {
                ingestSnapshot(store.snapshot, at: .now)
                fitCameraIfNeeded()
            }
        }
        .task(id: live && hasLiveWorld ? CitySceneRenderPolicy.liveCadence(reduceMotion: reduceMotion) : nil) {
            guard live, hasLiveWorld else { return }
            // A monotonic cadence, with wall-epoch timestamps shared by
            // scheduler events. Never replay missed ticks on wake.
            let cadence = Duration.seconds(CitySceneRenderPolicy.liveCadence(reduceMotion: reduceMotion))
            let clock = ContinuousClock()
            var next = clock.now + cadence
            while !Task.isCancelled {
                do { try await clock.sleep(until: next) } catch { return }
                guard !Task.isCancelled else { return }
                publishSimulation(at: .now)
                next += cadence
                if next <= clock.now { next = clock.now + cadence }
            }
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
        .onChange(of: live ? focusPlotID : nil) { _, id in
            if id != nil { consumeFocusCommand() }
        }
        .task(id: cameraFlight?.start) {
            guard let flight = cameraFlight else { return }
            while !Task.isCancelled, cameraFlight == flight {
                let now = Date()
                camera = flight.camera(at: now)
                updateBand()
                if now.timeIntervalSince(flight.start) >= CityCameraFlight.duration {
                    cameraFlight = nil
                    return
                }
                do { try await Task.sleep(for: .seconds(CitySceneRenderPolicy.interactionCadence)) } catch { return }
            }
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
        .onDisappear {
            resetInteraction(focused: false)
            suspendScene()
        }
        .allowsHitTesting(live)
        .accessibilityHidden(!live)
        .clipped()
    }

    private func sceneLayers(
        _ world: CityScenePublication, viewport: CGSize, renderStyle: CityRenderStyle, live: Bool
    ) -> some View {
        let date = world.date
        let mood = world.frame.mood
        let refreshState = store.refreshState(at: date)
        let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: viewport)
        let key = desiredBaseKey(frame: world.palette, size: viewport, camera: camera,
                                 band: band, storm: mood.tier == .storm,
                                 roadConditionID: world.frame.roadCondition?.id)
        let plate = baseCoordinator.displayFrame(for: key, visible: visible)
        let interacting = live && isSceneInteracting
        let demand = live ? CityBaseDemand(desired: key, visible: visible, scale: camera.scale,
                                           displayed: plate, interacting: interacting, fit: fittedCamera?.scale) : nil
        return ZStack(alignment: .bottomTrailing) {
            if !CityBaseLayerPolicy.hidesBackdrop(plate: plate, visible: visible, paths: staticPaths) {
                CityBackdropPaper(sample: world.skySample, doomsday: world.sky.omens.doomsday).equatable()
                CityBackdropView(
                    scape: scape, staticPaths: staticPaths, geometrySignature: scapeGeometrySignature,
                    sample: world.skySample, date: date, tier: mood.tier, wind: mood.wind,
                    cloudTravel: world.frame.cloudTravel, reduceMotion: reduceMotion, renderStyle: renderStyle,
                    shootingStars: world.sky.stars, omens: world.sky.omens
                )
                .equatable()
            }
            if let plate {
                CityCachedBaseCanvas(frame: plate, camera: camera, displayScale: displayScale).equatable()
                if interacting {
                    TimelineView(.animation(minimumInterval: CitySceneRenderPolicy.sceneCadence(
                        reduceMotion: reduceMotion, interacting: true
                    ))) { tick in
                        overlay(world, at: tick.date, renderStyle: renderStyle, interacting: true, refreshState: refreshState)
                    }
                } else {
                    overlay(world, at: date, renderStyle: renderStyle, interacting: false, refreshState: refreshState)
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
                    pan(by: delta, viewport: viewportSize)
                }.onEnded { _ in
                    isDragging = false
                    lastDragTranslation = .zero
                })
                .simultaneousGesture(MagnifyGesture().onChanged { value in
                    isMagnifying = true
                    let anchor = CGPoint(x: value.startAnchor.x * viewportSize.width, y: value.startAnchor.y * viewportSize.height)
                    zoom(by: value.magnification / lastMagnification, anchor: anchor, viewport: viewportSize)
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
                                focus(on: plot, viewport: viewportSize, animated: !reduceMotion)
                            case nil:
                                selectedPlotID = nil
                                resetCamera(viewport: viewportSize, animated: !reduceMotion)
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
                    if selectedPlotID != nil { selectedPlotID = nil } else { resetCamera(viewport: viewportSize, animated: !reduceMotion) }
                    return .handled
                }
                .onKeyPress("+") { zoomFromControl(by: 1.4); return .handled }
                .onKeyPress("=") { zoomFromControl(by: 1.4); return .handled }
                .onKeyPress("-") { zoomFromControl(by: 1 / 1.4); return .handled }
                .onKeyPress("0") { resetFromControl(); return .handled }
            if live, let selectedPlotID, let selectedPlot = scape.plots.first(where: { $0.id == selectedPlotID }) {
                hud(for: selectedPlot, isStale: refreshState == .stale || refreshState == .unavailable,
                    now: date, viewportHeight: viewport.height)
                    .background(CitySceneScrollOccluder())
                    .avoidsCityTooltip()
                    .padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
            if live, selectedPlotID == nil {
                sceneStateChip(refreshState: refreshState)
                    .background(CitySceneScrollOccluder())
                    .avoidsCityTooltip()
                    .padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            // Bottom-leading keeps the controls clear of the top-trailing
            // inspector regardless of how tall its job list grows.
            zoomControls
                .background(CitySceneScrollOccluder())
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            if live, canRoute, selectedPlotID == nil {
                routeChip
            }
        }
        .coordinateSpace(.named(CityTooltipHUD.coordinateSpace))
        .onPreferenceChange(CityTooltipHUD.self) { [hud = $tooltipHUD] in hud.wrappedValue = $0 }
        .onAppear { isSceneFocused = live }
        .onChange(of: demand, initial: true) { _, demand in
            guard let demand else { baseCoordinator.cancel(); return }
            requestBase(key: demand.key, cameraScale: demand.scale, delay: demand.delay)
        }
    }

    private func overlay(_ world: CityScenePublication, at date: Date, renderStyle: CityRenderStyle,
                         interacting: Bool, refreshState: SnapshotRefreshState) -> some View {
        let renderer = CityRenderer(scape: scape, staticPaths: staticPaths, reduceMotion: reduceMotion,
                                    densityStages: world.densityStages, renderStyle: renderStyle, isInteracting: interacting)
        return Canvas { [camera, band, selectedPlotID, bubble, tooltipHUD, hoverPoint = hover.point] context, size in
            renderer.drawLiveOverlay(context: &context, size: size, date: date, sample: world.palette.sample,
                                     palette: palette, camera: camera, band: band, frame: world.frame,
                                     refreshState: refreshState, hoverPoint: hoverPoint, selectedPlotID: selectedPlotID,
                                     bubble: bubble, route: route, hitSink: hitSink, tooltipHUD: tooltipHUD)
        }
    }

    private func publishSimulation(at date: Date) {
        guard isSceneLive, hasLiveWorld, pendingWorld == nil, publicationSource == store.preferences.source,
              director.previousObservation != nil else { return }
        publication = CityScenePublication(director: director, scape: scape, paths: staticPaths, date: date,
                                           band: band, reduceMotion: reduceMotion, demo: cityCycleDemo)
    }

    private func resetInteraction(focused: Bool) {
        isDragging = false
        isMagnifying = false
        lastDragTranslation = .zero
        lastMagnification = 1
        isSceneFocused = focused
        scrollZoomHoldUntil = nil
        hover.point = nil
        bubble = nil
        cameraFlight = nil
    }

    private func suspendScene() {
        director.interruptObservations()
        cancelWorldBuild()
        baseCoordinator.cancel()
    }

    private func ingestSnapshot(_ snapshot: ClusterSnapshot, at date: Date) {
        guard isSceneLive, rebuildScapeIfNeeded(snapshot: snapshot) else { return }
        reconcileSimulation(at: date, snapshot: snapshot)
        consumeFocusCommand()
    }

    private func fitCameraIfNeeded() {
        guard hasLiveWorld, !scape.plots.isEmpty, viewportSize.width > 0, viewportSize.height > 0 else { return }
        let fit = cameraFit(viewport: viewportSize)
        if fittedCamera == nil || fittedCamera == camera {
            camera = fit
            updateBand()
        }
        fittedCamera = fit
    }

    private func reconcileSimulation(at date: Date, snapshot: ClusterSnapshot? = nil) {
        guard isSceneLive, hasLiveWorld, pendingWorld == nil else { return }
        let source = store.activeSource ?? store.preferences.source
        // A signal callback may run before the snapshot callback on the
        // same run loop turn. Never reconcile a new feed with old plots.
        if snapshot == nil {
            guard publicationSource == source, director.previousObservation?.snapshot == store.snapshot else { return }
        }
        let snapshot = snapshot ?? store.snapshot
        let hub = CitySceneHubInputs(store: store, routerStore: routerStore, socketPath: routerSocketPath)
        let observation = WorldObservation(snapshot: snapshot, telemetry: store.gpuTelemetry,
                                           harness: hub.harness, board: hub.board, hubEvents: hub.events, router: hub.router)
        publicationSource = source
        director.reconcile(scape: scape, date: date, reduceMotion: reduceMotion, identity: identity,
                           observation: observation, clusterID: source.identity)
        if store.isCachedSnapshot || store.errorMessage != nil { director.interruptObservations() }
        publishSimulation(at: date)
    }

    private func consumeFocusCommand() {
        guard hasLiveWorld, isSceneLive, pendingWorld == nil,
              viewportSize.width > 0, viewportSize.height > 0, let id = focusPlotID else { return }
        focusPlotID = nil
        guard let plot = scape.plots.first(where: { $0.id == id }) else { return }
        selectedPlotID = id
        focus(on: plot, viewport: viewportSize, animated: !reduceMotion)
    }

    private func desiredBaseKey(
        frame: CityPaletteFrame,
        size: CGSize,
        camera: CityCamera,
        band: ZoomBand,
        storm: Bool,
        roadConditionID: UUID?
    ) -> CityBaseRenderKey {
        CityBaseRenderKey.make(
            scape: scape,
            geometrySignature: scapeGeometrySignature,
            stages: [:],
            viewport: size,
            displayScale: displayScale,
            paletteBucket: frame.key,
            camera: camera,
            band: band,
            storm: storm,
            content: baseContent,
            renderStyle: store.preferences.cityRenderStyle,
            roadConditionID: roadConditionID
        )
    }

    private func requestBase(key: CityBaseRenderKey, cameraScale: CGFloat, delay: Duration) {
        guard key.tile.width > 0, key.tile.height > 0 else { return }
        let request = CityGroundPlateRequest(
            scape: scape,
            staticPaths: staticPaths,
            sample: CityPalette.sample(for: key.paletteBucket),
            key: key,
            cameraScale: cameraScale,
            roadCondition: publication?.frame.roadCondition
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
        .avoidsCityTooltip()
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
        .avoidsCityTooltip()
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
            viewport: viewportSize
        )
    }

    private func resetFromControl() {
        recordInteraction(at: Date())
        selectedPlotID = nil
        resetCamera(viewport: viewportSize, animated: !reduceMotion)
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
            if scapeContent?.hasSameNodes(as: content) != true { scape = scape.updatingActivity(from: snapshot) }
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
        let source = store.activeSource ?? store.preferences.source
        let next = PendingWorld(snapshot: snapshot, content: content, source: source)
        if let pendingWorld, pendingWorld.source == source, pendingWorld.content.geometry == content.geometry {
            if pendingWorld.snapshot != snapshot { self.pendingWorld = next }
            return
        }
        let generation = worldBuildGate.begin()
        pendingWorld = next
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
        guard worldBuildGate.accepts(result.generation), let pendingWorld, isSceneLive,
              pendingWorld.source == store.preferences.source else { return }
        scape = original.hasSameNodes(as: pendingWorld.content)
            ? result.scape : result.scape.updatingActivity(from: pendingWorld.snapshot)
        staticPaths = result.staticPaths
        baseContent = CityBaseLayerPolicy.contentBounds(staticPaths: result.staticPaths)
        hitSink.beginFrame(camera: camera)
        if scapeGeometrySignature != result.geometrySignature { scapeGeometrySignature = result.geometrySignature }
        scapeContent = pendingWorld.content
        director.installAgentSystem(result.agentSystem, for: result.staticPaths)
        if !hasLiveWorld { hasLiveWorld = true }
        self.pendingWorld = nil
        worldBuildTask = nil
        // A full rebuild can retire per-GPU plot IDs; clear any retired selection.
        if let selectedPlotID, !scape.plots.contains(where: { $0.id == selectedPlotID }) { self.selectedPlotID = nil }
        fitCameraIfNeeded()
        reconcileSimulation(at: .now, snapshot: pendingWorld.snapshot)
        consumeFocusCommand()
    }

    private func noteScrollZoom() {
        scrollZoomHoldUntil = Date().addingTimeInterval(CitySceneRenderPolicy.scrollZoomHold)
    }


    private func cameraFit(viewport: CGSize) -> CityCamera {
        return CityCamera.fitting(
            worldScreenBounds: staticPaths.framedWorldBounds,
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
            plotScreenBounds: scape.plots.map(CitySceneStaticPaths.renderBounds),
            ground: staticPaths.ground,
            mountains: staticPaths.mountains,
            relief: staticPaths.terrain.projectedBounds
        )
    }

    private func pan(by delta: CGSize, viewport: CGSize) {
        interruptCameraFlight()
        var next = camera
        next.translation = CGSize(
            width: camera.translation.width + delta.width,
            height: camera.translation.height + delta.height
        )
        next.clampTranslation(worldScreenBounds: staticPaths.framedWorldBounds, viewport: viewport)
        camera = next
    }

    private func zoom(by factor: CGFloat, anchor: CGPoint, viewport: CGSize) {
        interruptCameraFlight()
        var next = camera
        next.zoom(by: factor, anchor: anchor, fittedScale: fittedCamera?.scale)
        next.clampTranslation(worldScreenBounds: staticPaths.framedWorldBounds, viewport: viewport)
        camera = next
        updateBand()
    }

    private func focus(on plot: CityPlot, viewport: CGSize, animated: Bool) {
        let targetScale = plot.isCivic ? CGFloat(1.8) : max(3.5, camera.scale).clamped(to: CityCamera.scaleRange)
        let clearWidth = max(viewport.width - CityHUDView.cardWidth - 12, viewport.width * 0.35)
        let deck = publication?.frame.sitePoses[plot.id]?.deckZ ?? 0
        let projectedCenter = IsoProjection.project(plot.x + plot.w / 2, plot.y + plot.d / 2, deck)
        var target = CityCamera(
            scale: targetScale,
            translation: CGSize(
                width: clearWidth / 2 - projectedCenter.x * targetScale,
                height: viewport.height / 2 - projectedCenter.y * targetScale
            )
        )
        target.clampTranslation(worldScreenBounds: staticPaths.framedWorldBounds, viewport: viewport)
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
        case .plot, .civicIsland, .tree:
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
        case let .commuteCar(id), let .queuedCar(id):
            director.triggerCarHonk(carID: id, at: date)
        case let .tree(x, y, z, bloomingCherry):
            director.triggerLeafBurst(x: x, y: y, z: z, bloomingCherry: bloomingCherry, at: date)
        case let .plot(id), let .civicIsland(id):
            director.triggerPlotPulse(plotID: id, at: date)
            selectedPlotID = id
        case .duck, .worksGate, .activity, .fantasy, .telemetryProp, .telemetryLink,
             .ferryPier, .ferryTicketBooth, .abyssMonolith:
            break // Their click bubbles follow the painted entity.
        }
    }

    private func resetCamera(viewport: CGSize, animated: Bool) {
        let target = cameraFit(viewport: viewport)
        fittedCamera = target
        moveCamera(to: target, animated: animated)
    }

    private func moveCamera(to target: CityCamera, animated: Bool) {
        let date = Date()
        let current = cameraFlight?.camera(at: date) ?? camera
        cameraFlight = animated && target != current ? CityCameraFlight(from: current, to: target, start: date) : nil
        if cameraFlight == nil {
            camera = target
            updateBand()
        }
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
    let local = date.timeIntervalSinceReferenceDate + Double(calendar.timeZone.secondsFromGMT(for: date))
    let days = local / 86_400
    return days - floor(days)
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

private struct CityBackdropPaper: View, Equatable {
    let sample: CityPalette.Sample
    let doomsday: Bool

    var body: some View {
        Canvas { context, size in
            CityRenderer.drawBackdropPaper(context: &context, size: size, sample: sample, doomsday: doomsday)
        }
    }
}

private struct CityCachedBaseCanvas: View, Equatable {
    let frame: CityBaseFrame
    let camera: CityCamera
    let displayScale: CGFloat

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.frame.image === rhs.frame.image && lhs.camera == rhs.camera && lhs.displayScale == rhs.displayScale
    }

    var body: some View {
        Canvas { context, _ in
            let exact = CityBaseLayerPolicy.samplesOneToOne(pixelScale: frame.pixelScale, cameraScale: camera.scale,
                                                            displayScale: displayScale)
            let image = context.resolve(Image(decorative: frame.image, scale: 1).interpolation(exact ? .none : .medium))
            context.draw(image, in: CityBaseLayerPolicy.destinationRect(tile: frame.projectedRect, camera: camera))
        }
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
    var shootingStars: [CityFantasyFrame.ShootingStar] = []
    var omens: CitySkyOmens

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.geometrySignature == rhs.geometrySignature
            && lhs.shootingStars == rhs.shootingStars
            && lhs.omens == rhs.omens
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
                .drawBackdropSky(
                    context: &context,
                    size: size,
                    sample: sample,
                    date: date,
                    tier: tier,
                    wind: wind,
                    cloudTravel: cloudTravel,
                    shootingStars: shootingStars, omens: omens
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
