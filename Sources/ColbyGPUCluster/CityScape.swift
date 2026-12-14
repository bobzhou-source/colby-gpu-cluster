import CoreGraphics
import SwiftUI

/// Conservative upper bound for the shared back-out construction animation.
let constructionGrowScaleMaximum: CGFloat = 1.100_005

/// A vertical fraction range and horizontal setback for one massing tier of a building.
struct Tier: Sendable, Equatable {
    /// Inclusive lower fraction of the building height.
    let f0: CGFloat
    /// Inclusive upper fraction of the building height.
    let f1: CGFloat
    /// World-unit inset applied to every footprint edge at this tier.
    let inset: CGFloat
}

/// A lot-apron or woodland tree positioned in city world coordinates.
struct Tree: Sendable, Equatable {
    static let plotSizes: ClosedRange<CGFloat> = 0.22...0.46
    static let woodlandSizes: ClosedRange<CGFloat> = 2.7...4.4
    static let landmarkSize: CGFloat = 22

    /// World position of the trunk.
    let x: CGFloat
    let y: CGFloat
    /// Authored size selector, not a world dimension.
    let size: CGFloat
    /// Density stage (0...10) at which the tree becomes visible; zero means
    /// part of the permanent baseline scenery.
    let revealStage: Int
    private let naturalSpeciesKey: Int
    private let canBloom: Bool

    init(x: CGFloat, y: CGFloat, size: CGFloat, revealStage: Int = 0, prefersPine: Bool = false) {
        self.x = x
        self.y = y
        self.size = size
        self.revealStage = revealStage
        naturalSpeciesKey = prefersPine ? 0 : Int(UInt(bitPattern: CityRenderer.byteHash("\(x)-\(y)-species")) % 20)
        canBloom = !prefersPine && size < 4 && UInt(bitPattern: CityRenderer.byteHash("\(x)-\(y)-blossom")) % 4 == 0
    }

    var isGiant: Bool { size >= 10 }

    func speciesKey(lollipop: Bool) -> Int { lollipop ? 19 : naturalSpeciesKey }
    func isBlooming(speciesKey: Int) -> Bool { speciesKey > 10 && canBloom }

    /// Three authored heights per grove type, independent of tree species.
    var standardHeightTexels: Int {
        let woodland = size >= Self.woodlandSizes.lowerBound
        let sizes = woodland ? Self.woodlandSizes : Self.plotSizes
        let heights = woodland ? CityScale.woodlandTreeHeightTexels : CityScale.plotTreeHeightTexels
        let tier = 3 * (size - sizes.lowerBound) / (sizes.upperBound - sizes.lowerBound)
        if tier < 1 { return heights.lowerBound }
        if tier >= 2 { return heights.upperBound }
        return (heights.lowerBound + heights.upperBound) / 2
    }
}
/// Deterministic rooftop equipment, positioned relative to a building's roof center.
/// Offsets keep each fixture's footprint inside the building's top massing tier.
enum RoofFixture: Sendable, Equatable {
    case waterTower(dx: CGFloat, dy: CGFloat)
    case acUnit(dx: CGFloat, dy: CGFloat)
    case antennaMast(height: CGFloat)
    case smokestack(dx: CGFloat, dy: CGFloat)
    case radarDish(dx: CGFloat, dy: CGFloat)
}

/// Deterministic facade-neon configuration for a building.
struct NeonSignSpec: Sendable, Equatable {
    /// Number of stacked glyph panels (three through five).
    let segments: Int
    /// Vertical position along the facade, from 0.15 through 0.65.
    let offsetFraction: CGFloat
    /// Whether the sign emits magenta rather than teal.
    let usesMagenta: Bool
    /// Whether the sign uses the broken-sign flicker treatment.
    let broken: Bool
}


/// Render-independent geometry and presentation seeds for one building footprint.
///
/// Tier fractions always span the complete normalized building height.
struct BuildingSpec: Sendable, Equatable {
    let ox: CGFloat
    let oy: CGFloat
    let bw: CGFloat
    let bd: CGFloat
    let h: CGFloat
    let crackSeed: Bool
    let facade: RGB
    /// Stacked massing tiers, from the ground to the roof.
    let tiers: [Tier]
    /// Roof equipment rendered above the top massing tier.
    let fixtures: [RoofFixture]
    /// Optional neon glyph-panel configuration for the facade.
    let neonSign: NeonSignSpec?
    /// Density stage (0...10) at which the building becomes visible; zero
    /// means part of the permanent baseline silhouette.
    let revealStage: Int

    /// Creates a building with a full-height, zero-inset tier when no tiers are supplied.
    init(
        ox: CGFloat,
        oy: CGFloat,
        bw: CGFloat,
        bd: CGFloat,
        h: CGFloat,
        crackSeed: Bool,
        facade: RGB,
        tiers: [Tier] = [Tier(f0: 0, f1: 1, inset: 0)],
        fixtures: [RoofFixture] = [],
        neonSign: NeonSignSpec? = nil,
        revealStage: Int = 0
    ) {
        self.ox = ox
        self.oy = oy
        self.bw = bw
        self.bd = bd
        self.h = h
        self.crackSeed = crackSeed
        self.facade = facade
        self.tiers = tiers
        self.fixtures = fixtures
        self.neonSign = neonSign
        self.revealStage = revealStage
    }
}

enum CityMode: Equatable, Sendable {
    case lit
    case vacant
    case half
    case closed
    case unknown
}

enum CivicActivity {
    static func fraction(for allocation: SchedulerAllocation?) -> Double? {
        guard let allocated = allocation?.allocated, let total = allocation?.total, total > 0 else { return nil }
        return Double(allocated) / Double(total)
    }

    static func bucket(_ fraction: Double?) -> Int? {
        guard let fraction else { return nil }
        switch fraction {
        case ...0: return 0
        case ..<0.34: return 1
        case ..<0.67: return 2
        case ..<0.95: return 3
        default: return 4
        }
    }

    static func mode(for node: ClusterNode) -> CityMode {
        if node.status == .drain { return .closed }
        guard node.status != .unknown, let cores = bucket(fraction(for: node.cpu)) else { return .unknown }
        if cores == 0 && !node.jobs.contains(where: { $0.state == "RUNNING" }) { return .vacant }
        if cores == 4 || bucket(fraction(for: node.memoryMB)) == 4 { return .lit }
        return .half
    }
}

enum ShopKind: CaseIterable, Sendable, Equatable {
    case cafe
    case market
    case bakery
    case records
    case arcade
}

struct ShopSpec: Sendable, Equatable {
    let kind: ShopKind
    let x: CGFloat
    let y: CGFloat
    let facingX: Bool
    let accent: Int
}

struct CityPlaza: Sendable, Equatable {
    let blockID: String
    let x: CGFloat
    let y: CGFloat

    static var fountainRadius: CGFloat { CityScale.Prop.fountain.width / 2 }
    static var cartRadius: CGFloat { CityScale.Prop.cart.width / 2 }
    /// The balloon cart parks beside the basin, on the same slab.
    let cart: CGPoint
}

extension CityScape {
    /// Ground height under a point: the raised slab of a non-civic plot
    /// (where its walkers stand), else the street grade.
    func groundZ(x: CGFloat, y: CGFloat) -> CGFloat {
        let point = CGPoint(x: x, y: y)
        let onSlab = plots.contains {
            !$0.isCivic && CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.d).contains(point)
        }
        return onSlab ? CityScale.plotSlabHeight : 0.05
    }
}

/// World-space lot geometry and its deterministic visual props.
struct CityPlot: Identifiable, Sendable {
    /// Resource counters remain host-wide; jobs belong to this site only.
    let node: ClusterNode
    let bindingConfidence: BindingConfidence
    let gres: GPUResource?
    let gpuIndex: Int
    let gpuCount: Int
    let plotID: String
    let x: CGFloat
    let y: CGFloat
    let w: CGFloat
    let d: CGFloat
    let mode: CityMode
    let buildings: [BuildingSpec]
    let hasCrane: Bool
    /// Small trees placed on this plot's unobstructed apron.
    let trees: [Tree]
    let shops: [ShopSpec]
    /// Civic nodes named or partitioned for OOD / debug work float on those
    /// islands. Resolved once here: the renderer asks on every frame, and
    /// locale-aware matching is far too slow for that.
    let isOODCivic: Bool
    let isDebugCivic: Bool

    /// Creates a plot with no trees unless explicitly provided.
    init(
        node: ClusterNode,
        bindingConfidence: BindingConfidence = .hostOnly,
        gres: GPUResource? = nil,
        gpuIndex: Int,
        gpuCount: Int,
        plotID: String? = nil,
        x: CGFloat,
        y: CGFloat,
        w: CGFloat,
        d: CGFloat,
        mode: CityMode,
        buildings: [BuildingSpec],
        hasCrane: Bool,
        trees: [Tree] = [],
        shops: [ShopSpec] = []
    ) {
        self.node = node
        self.bindingConfidence = bindingConfidence
        self.gres = gres ?? node.gres.first
        self.gpuIndex = gpuIndex
        self.gpuCount = gpuCount
        self.plotID = plotID ?? (node.kind == .cpu
            ? CityAtlasLayout.civicPlotID(for: node)
            : (gpuCount == 1 ? node.id : "\(node.id)-gpu\(gpuIndex)"))
        self.x = x
        self.y = y
        self.w = w
        self.d = d
        self.mode = mode
        self.buildings = buildings
        self.hasCrane = hasCrane
        self.trees = trees
        self.shops = shops
        let civic = node.kind == .cpu
        isOODCivic = civic && Self.nodeMentions("ood", node)
        isDebugCivic = civic && Self.nodeMentions("debug", node)
    }

    private static func nodeMentions(_ word: String, _ node: ClusterNode) -> Bool {
        node.partitions.contains { $0.localizedCaseInsensitiveContains(word) }
            || node.name.localizedCaseInsensitiveContains(word)
    }

    var id: String { plotID }

    var isCivic: Bool { node.kind == .cpu }
    var civicArchetype: CivicArchetype { CivicArchetype(cores: node.cpu?.total) }
    var cpuFraction: Double? { CivicActivity.fraction(for: node.cpu) }
    var cpuBucket: Int? { CivicActivity.bucket(cpuFraction) }
    var memoryBucket: Int? { CivicActivity.bucket(CivicActivity.fraction(for: node.memoryMB)) }

    var lotCorner: (x: CGFloat, y: CGFloat) {
        (x + w - 1.2, y + d - 2.8)
    }

    func screenBounds() -> CGRect {
        let envelopeHeight = max(
            CGFloat(10),
            buildings.reduce(CGFloat.zero) { max($0, $1.h * constructionGrowScaleMaximum) }
        )
        let corners = [
            IsoProjection.project(x, y),
            IsoProjection.project(x + w, y),
            IsoProjection.project(x, y + d),
            IsoProjection.project(x + w, y + d),
            IsoProjection.project(x, y, envelopeHeight),
            IsoProjection.project(x + w, y, envelopeHeight),
            IsoProjection.project(x, y + d, envelopeHeight),
            IsoProjection.project(x + w, y + d, envelopeHeight),
        ]
        let xs = corners.map(\.x)
        let ys = corners.map(\.y)
        return CGRect(
            x: xs.min() ?? 0,
            y: ys.min() ?? 0,
            width: (xs.max() ?? 0) - (xs.min() ?? 0),
            height: (ys.max() ?? 0) - (ys.min() ?? 0)
        )
    }
    func screenBounds(camera: CityCamera) -> CGRect {
        let bounds = screenBounds()
        let corners = [
            camera.apply(bounds.origin),
            camera.apply(CGPoint(x: bounds.maxX, y: bounds.minY)),
            camera.apply(CGPoint(x: bounds.minX, y: bounds.maxY)),
            camera.apply(CGPoint(x: bounds.maxX, y: bounds.maxY)),
        ]
        let xs = corners.map(\.x)
        let ys = corners.map(\.y)
        return CGRect(
            x: xs.min() ?? 0,
            y: ys.min() ?? 0,
            width: (xs.max() ?? 0) - (xs.min() ?? 0),
            height: (ys.max() ?? 0) - (ys.min() ?? 0)
        )
    }
}

struct CityBlock: Identifiable, Sendable {
    let node: ClusterNode
    let district: CityDistrict
    let plotIDs: [String]
    let bounds: (x: CGFloat, y: CGFloat, w: CGFloat, d: CGFloat)

    var id: String { district == .civic ? CityAtlasLayout.civicPlotID(for: node) : node.id }
}


enum CityAtlasLayout {
    static let buildingHeightScale: CGFloat = 1.2

    private static let streetWidth: CGFloat = 2
    private static let firstRowY: CGFloat = 94
    private static let firstBlockX: CGFloat = 84

    static func place(snapshot: ClusterSnapshot, allocations supplied: AllocationLedger? = nil) -> (
        plots: [CityPlot],
        blocks: [CityBlock],
        localStreets: [[(CGFloat, CGFloat)]],
        localStreetRoles: [CityLocalStreetRole],
        arterials: [CityRoad],
        roadNetwork: CityRoadNetwork,
        parkingLots: [CityParkingLot],
        drivableStreets: [[(CGFloat, CGFloat)]],
        trafficRoutes: [[(CGFloat, CGFloat)]],
        avenue: [(CGFloat, CGFloat)],
        worksGate: CGPoint?
    ) {
        let allocations = supplied ?? AllocationLedger(snapshot: snapshot)
        let knownProfiles = Set(GPUTier.allCases.map(\.rawValue))
        let orderedNodes = GPUTier.allCases.flatMap { tier in
            snapshot.nodes
                .filter { GPUTier(rawValue: $0.profile) == tier }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        } + snapshot.nodes
            .filter { !knownProfiles.contains($0.profile) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        var plots: [CityPlot] = []
        var blocks: [CityBlock] = []
        var rows: [(district: CityDistrict, y: CGFloat)] = []
        var currentY = firstRowY
        var gpuRowsEndY: CGFloat?

        for row in districtRows(from: orderedNodes) {
            var cursorX = firstBlockX
            var rowMaxDepth = CGFloat.zero
            rows.append((district: row.district, y: currentY))

            let style = DistrictStyle.style(for: row.district)
            for node in row.nodes {
                let gpuUnits = node.gres.flatMap { resource in
                    resource.count > 0 ? (1...resource.count).map { (resource: resource, ordinal: $0) } : []
                }
                let count = gpuUnits.count
                let grid = grid(for: count)
                let kind = row.district
                let lot = lotSize(for: kind)
                let blockWidth = CGFloat(grid.columns) * lot.w + CGFloat(grid.columns - 1) * streetWidth
                let blockDepth = CGFloat(grid.rows) * lot.d + CGFloat(grid.rows - 1) * streetWidth
                let plotIDs = gpuUnits.map { unit in
                    Self.plotID(for: node, resource: unit.resource, ordinal: unit.ordinal)
                }
                let block = CityBlock(
                    node: node,
                    district: kind,
                    plotIDs: plotIDs,
                    bounds: (x: cursorX, y: currentY, w: blockWidth, d: blockDepth)
                )

                for (zeroBased, unit) in gpuUnits.enumerated() {
                    let gpuIndex = zeroBased + 1
                    let column = zeroBased % grid.columns
                    let plotRow = zeroBased / grid.columns
                    let x = block.bounds.x + CGFloat(column) * (lot.w + streetWidth)
                    let y = block.bounds.y + CGFloat(plotRow) * (lot.d + streetWidth)
                    let plotID = plotIDs[zeroBased]
                    let site = allocations.sites[plotID]!
                    var scoped = node
                    scoped.jobs = site.jobs
                    let buildings = Self.assigningRevealStages(buildings(for: kind, plotID: plotID, nodeName: node.name))
                    plots.append(CityPlot(
                        node: scoped,
                        bindingConfidence: site.binding,
                        gres: unit.resource,
                        gpuIndex: gpuIndex,
                        gpuCount: count,
                        plotID: plotID,
                        x: x,
                        y: y,
                        w: lot.w,
                        d: lot.d,
                        mode: site.mode,
                        buildings: buildings,
                        hasCrane: style.hasCrane,
                        trees: Self.assigningRevealStages(trees(
                            for: kind,
                            plotID: plotID,
                            x: x,
                            y: y,
                            w: lot.w,
                            d: lot.d,
                            buildings: buildings
                        )),
                        shops: shops(for: kind, plotID: plotID, x: x, y: y, buildings: buildings)
                    ))
                }
                blocks.append(block)
                cursorX += blockWidth + streetWidth * 3
                rowMaxDepth = max(rowMaxDepth, blockDepth)
            }
            gpuRowsEndY = currentY + rowMaxDepth
            currentY += rowMaxDepth + style.rowGap
        }
        plots = addingRadarDish(to: plots)

        let worksGate = placeCivicQuarter(
            nodes: snapshot.cpuNodes, allocations: allocations, gpuRowsEndY: gpuRowsEndY, plots: &plots, blocks: &blocks
        )
        let spineX = CityBridge.centerX
        let (streets, roles) = localStreets(plots: plots, blocks: blocks, worksGate: worksGate)
        let grid = roadGrid(
            rows: rows, blocks: blocks, plots: plots, spineX: spineX,
            gpuRowsEndY: gpuRowsEndY, hasCivicQuarter: worksGate != nil
        )
        var avenue = CityBridge.crossing
        avenue.append(contentsOf: grid.boulevardYs.dropFirst().map { (spineX, $0) })
        if let worksGate, worksGate.y > (avenue.last?.1 ?? 0) { avenue.append((worksGate.x, worksGate.y)) }
        let roadNetwork = CityRoadNetwork(avenue: avenue, arterials: grid.roads,
                                          localStreets: streets, localStreetRoles: roles)
        let terrain = CitySceneStaticPaths.groundBounds(plots: plots)
        let chasm = CityRenderer.worksChasmBounds(plots: plots.filter(\.isCivic), groundWorldBounds: terrain, gate: worksGate)
        let lots = CityParkingGeometry.lots(blocks: blocks, plots: plots, roads: grid.roads,
                                            network: roadNetwork, terrain: terrain, chasm: chasm)
        let civicStreets = zip(streets, roles).filter { $0.1 == .civic }.map(\.0)
        let civicDrivable = drivableStreets(civicStreets, plots: plots)
        func roundTrip(_ points: [(CGFloat, CGFloat)]) -> [(CGFloat, CGFloat)] {
            points + points.reversed().dropFirst()
        }
        return (plots: plots, blocks: blocks, localStreets: streets, localStreetRoles: roles,
                arterials: grid.roads, roadNetwork: roadNetwork, parkingLots: lots,
                drivableStreets: grid.roads.map(\.points) + grid.blockStreets + civicDrivable,
                trafficRoutes: [roundTrip(avenue)] + grid.loops + civicDrivable.map(roundTrip),
                avenue: avenue, worksGate: worksGate)
    }

    /// The connected road grid between GPU rows. Each row gets a boulevard
    /// along its front (`row.y - 4`), the last row a south boulevard, and
    /// every block a cross-street in the 6 wu gap on its east side. The east
    /// edge steps with the rows: a boulevard runs only as far east as the
    /// wider of the two rows it separates, so no road crosses open country.
    /// Internal block streets extend through connectors to the surrounding
    /// boulevards and cross-streets. Traffic loops circle every block.
    private static func roadGrid(
        rows: [(district: CityDistrict, y: CGFloat)],
        blocks: [CityBlock],
        plots: [CityPlot],
        spineX: CGFloat,
        gpuRowsEndY: CGFloat?,
        hasCivicQuarter: Bool
    ) -> (roads: [CityRoad], boulevardYs: [CGFloat], blockStreets: [[(CGFloat, CGFloat)]], loops: [[(CGFloat, CGFloat)]]) {
        let rowBlocks = rows.map { row in
            blocks.filter { $0.district == row.district }.sorted { $0.bounds.x < $1.bounds.x }
        }
        guard let gpuRowsEndY, !rows.isEmpty, rowBlocks.allSatisfy({ !$0.isEmpty }) else {
            return ([], [], [], [])
        }
        // Above a civic quarter the south boulevard narrows and rises so its
        // sidewalk clears the quarter's street at the works gate.
        let southY = hasCivicQuarter ? gpuRowsEndY + 3 : gpuRowsEndY + 4
        let southHalf = hasCivicQuarter ? CityRoad.civicSouthHalfWidth : CityRoad.boulevardHalfWidth
        let boulevardYs = rows.map { $0.y - 4 } + [southY]
        // Street x positions per row: the spine, then each block's east side.
        let streetXs = rowBlocks.map { row in [spineX] + row.map { $0.bounds.x + $0.bounds.w + 3 } }
        let eastXs = streetXs.map { $0.last ?? spineX }
        var roads: [CityRoad] = []
        for (index, y) in boulevardYs.enumerated() {
            let east = max(index > 0 ? eastXs[index - 1] : spineX, index < rows.count ? eastXs[index] : spineX)
            roads.append(CityRoad(
                points: [(spineX, y), (east, y)],
                halfWidth: index == rows.count ? southHalf : CityRoad.boulevardHalfWidth,
                kind: .boulevard
            ))
        }
        roads.append(CityRoad(points: [(spineX, boulevardYs[0]), (spineX, southY)],
                              halfWidth: CityRoad.boulevardHalfWidth, kind: .boulevard))
        var blockStreets: [[(CGFloat, CGFloat)]] = []
        var loops: [[(CGFloat, CGFloat)]] = []
        // The perimeter: down the spine, along the south boulevard, then up
        // the stepped east edge.
        var perimeter: [(CGFloat, CGFloat)] = [(spineX, boulevardYs[0])]
        for (index, east) in eastXs.enumerated() {
            perimeter.append((east, boulevardYs[index]))
            perimeter.append((east, boulevardYs[index + 1]))
        }
        perimeter.append((spineX, southY))
        perimeter.append((spineX, boulevardYs[0]))
        loops.append(perimeter)
        for (rowIndex, row) in rowBlocks.enumerated() {
            let north = boulevardYs[rowIndex], south = boulevardYs[rowIndex + 1]
            for (blockIndex, block) in row.enumerated() {
                let west = streetXs[rowIndex][blockIndex], east = streetXs[rowIndex][blockIndex + 1]
                roads.append(CityRoad(points: [(east, north), (east, south)],
                                      halfWidth: CityRoad.crossStreetHalfWidth, kind: .crossStreet))
                loops.append([(west, north), (east, north), (east, south), (west, south), (west, north)])
                let blockPlots = plots.filter { block.plotIDs.contains($0.id) }
                let rect = CGRect(x: block.bounds.x, y: block.bounds.y, width: block.bounds.w, height: block.bounds.d)
                for street in internalStreets(for: block, plots: blockPlots) {
                    guard let first = street.first, let last = street.last else { continue }
                    if first.0 == last.0 {
                        let x = first.0
                        roads.append(CityRoad(points: [(x, north), (x, rect.minY)], halfWidth: CityLocalStreetRole.block.halfWidth, kind: .connector))
                        roads.append(CityRoad(points: [(x, rect.maxY), (x, south)], halfWidth: CityLocalStreetRole.block.halfWidth, kind: .connector))
                        blockStreets.append([(x, north), (x, south)])
                        loops.append([(x, north), (x, south), (east, south), (east, north), (x, north)])
                    } else {
                        let y = first.1
                        roads.append(CityRoad(points: [(west, y), (rect.minX, y)], halfWidth: CityLocalStreetRole.block.halfWidth, kind: .connector))
                        roads.append(CityRoad(points: [(rect.maxX, y), (east, y)], halfWidth: CityLocalStreetRole.block.halfWidth, kind: .connector))
                        blockStreets.append([(west, y), (east, y)])
                        loops.append([(west, y), (east, y), (east, south), (west, south), (west, y)])
                    }
                }
            }
        }
        return (roads, boulevardYs, blockStreets, loops)
    }

    private static func placeCivicQuarter(
        nodes: [ClusterNode],
        allocations: AllocationLedger,
        gpuRowsEndY: CGFloat?,
        plots: inout [CityPlot],
        blocks: inout [CityBlock]
    ) -> CGPoint? {
        guard !nodes.isEmpty else { return nil }
        let cpu = nodes.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let lot = lotSize(for: .civic)
        let gap = streetWidth * 2
        let gpuMaxX = blocks.map { $0.bounds.x + $0.bounds.w }.max()
        let gpuWidth = gpuMaxX.map { $0 - firstBlockX } ?? 0
        func quarterWidth(_ cols: Int) -> CGFloat { CGFloat(cols) * lot.w + CGFloat(cols - 1) * gap }
        var cols = min(6, (cpu.count + 1) / 2)
        while cols > 2 && quarterWidth(cols) > max(gpuWidth, 70) { cols -= 1 }
        let originX = firstBlockX + max(0, gpuWidth - quarterWidth(cols)).rounded() / 2
        let originY = gpuRowsEndY.map { $0 + DistrictStyle.style(for: .civic).rowGap } ?? firstRowY
        for (index, node) in cpu.enumerated() {
            let x = originX + CGFloat(index % cols) * (lot.w + gap)
            let y = originY + CGFloat(index / cols) * (lot.d + gap)
            let id = civicPlotID(for: node)
            let archetype = CivicArchetype(cores: node.cpu?.total)
            let silo = archetype.silo
            let treeX: CGFloat = silo.footprint.contains(CGPoint(x: 20, y: 14.5)) ? 12 : 20
            var trees = [
                Tree(x: x + 2, y: y + 14.5, size: 0.4),
                Tree(x: x + treeX, y: y + 14.5, size: 0.4),
            ]
            if archetype == .courtyard {
                trees.append(Tree(x: x + 11, y: y + 8.5, size: Tree.plotSizes.upperBound))
            }
            // Wall prisms also describe the permanent civic occluders; the custom
            // renderer uses the archetype for the more elaborate roof silhouettes.
            let buildings = (archetype.halls + [silo]).map { mass in
                BuildingSpec(
                    ox: mass.x, oy: mass.y, bw: mass.w, bd: mass.d, h: mass.h + CivicArchetype.slabHeight,
                    crackSeed: false, facade: mass.facade
                )
            }
            let site = allocations.sites[id]!
            var scoped = node
            scoped.jobs = site.jobs
            plots.append(CityPlot(
                node: scoped, gpuIndex: 1, gpuCount: 1, plotID: id,
                x: x, y: y, w: lot.w, d: lot.d, mode: site.mode,
                buildings: buildings, hasCrane: false, trees: trees
            ))
            blocks.append(CityBlock(
                node: node, district: .civic, plotIDs: [id], bounds: (x: x, y: y, w: lot.w, d: lot.d)
            ))
        }
        return CGPoint(x: CityBridge.centerX, y: originY - 4)
    }

    private static func districtRows(from orderedNodes: [ClusterNode]) -> [(district: CityDistrict, nodes: [ClusterNode])] {
        var districts: [CityDistrict] = []
        var nodesByDistrict: [CityDistrict: [ClusterNode]] = [:]
        for node in orderedNodes {
            let district = kind(for: node)
            if nodesByDistrict[district] == nil {
                districts.append(district)
                nodesByDistrict[district] = []
            }
            nodesByDistrict[district]?.append(node)
        }
        return districts.compactMap { district in
            guard let nodes = nodesByDistrict[district], !nodes.isEmpty else { return nil }
            return (district: district, nodes: nodes)
        }
    }

    fileprivate static func blockEntry(for block: CityBlock, worksGate: CGPoint?) -> (CGFloat, CGFloat) {
        let y = block.bounds.y
        let betweenCivicRows = block.district == .civic && y - 4 != worksGate?.y
        return (block.bounds.x + block.bounds.w / 2, y - (betweenCivicRows ? streetWidth : 4))
    }

    private static func grid(for count: Int) -> (columns: Int, rows: Int) {
        switch count {
        case ...0: (1, 1)
        case 1: (1, 1)
        case 2: (2, 1)
        case 3...4: (2, 2)
        default: (4, (count + 3) / 4)
        }
    }

    private static func localStreets(
        plots: [CityPlot], blocks: [CityBlock], worksGate: CGPoint?
    ) -> (streets: [[(CGFloat, CGFloat)]], roles: [CityLocalStreetRole]) {
        let blocksByPlotID = Dictionary(uniqueKeysWithValues: blocks.flatMap { block in
            block.plotIDs.map { ($0, block) }
        })
        let internalStreets = blocks.flatMap { block -> [[(CGFloat, CGFloat)]] in
            guard block.plotIDs.count > 1 else { return [] }
            return Self.internalStreets(for: block, plots: plots.filter { blocksByPlotID[$0.id]?.id == block.id })
        }
        let gpuRoles = Array(repeating: CityLocalStreetRole.block, count: internalStreets.count)
        guard let worksGate else { return (internalStreets, gpuRoles) }

        // One entry on the province avenue; narrower streets branch off its
        // extension to serve each row of the quarter without crossing lots.
        let entriesByRow = Dictionary(grouping: blocks.filter { $0.district == .civic }.map {
            blockEntry(for: $0, worksGate: worksGate)
        }, by: { $0.1 })
        let rowYs = entriesByRow.keys.sorted()
        let civicCrossStreets = rowYs.map { y in
            [(worksGate.x, y)] + (entriesByRow[y] ?? []).sorted { $0.0 < $1.0 }
        }
        let civicSpine = rowYs.map { (worksGate.x, $0) }
        let civicStreets = civicCrossStreets + (civicSpine.count > 1 ? [civicSpine] : [])
        return (internalStreets + civicStreets,
                gpuRoles + Array(repeating: CityLocalStreetRole.civic, count: civicStreets.count))
    }

    /// Clip traffic-only civic centerlines away from building footprints.
    private static func drivableStreets(
        _ streets: [[(CGFloat, CGFloat)]], plots: [CityPlot]
    ) -> [[(CGFloat, CGFloat)]] {
        let keepouts = plots.flatMap { plot -> [CGRect] in
            if !plot.isCivic {
                return [CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d)]
            }
            return plot.buildings.map {
                CGRect(x: plot.x + $0.ox, y: plot.y + $0.oy, width: $0.bw, height: $0.bd)
            }
        }
        return streets.flatMap { street -> [[(CGFloat, CGFloat)]] in
            var pieces: [[(CGFloat, CGFloat)]] = []
            var piece: [(CGFloat, CGFloat)] = []
            var length: CGFloat = 0
            func finishPiece() {
                // Leave enough road for one car; a tiny exposed fragment at
                // the far edge of a driveway is not a traffic route.
                if length >= 2 { pieces.append(piece) }
                piece.removeAll(keepingCapacity: true)
                length = 0
            }
            for (a, b) in zip(street, street.dropFirst()) {
                let horizontal = a.1 == b.1
                let start = horizontal ? a.0 : a.1
                let end = horizontal ? b.0 : b.1
                let fixed = horizontal ? a.1 : a.0
                let span = end - start
                guard span != 0 else { continue }
                var blocked: [(low: CGFloat, high: CGFloat)] = []
                for rect in keepouts {
                    // A car is longer than it is wide, so reserve more at
                    // the end of an ingress than beside an internal road.
                    let box = rect.insetBy(dx: horizontal ? -1.05 : -0.55, dy: horizontal ? -0.55 : -1.05)
                    let across = horizontal ? box.minY...box.maxY : box.minX...box.maxX
                    guard across.contains(fixed) else { continue }
                    let lo = ((horizontal ? box.minX : box.minY) - start) / span
                    let hi = ((horizontal ? box.maxX : box.maxY) - start) / span
                    let lower = max(0, min(lo, hi)), upper = min(1, max(lo, hi))
                    if lower < upper { blocked.append((lower, upper)) }
                }
                blocked.sort { $0.low < $1.low }
                func append(_ low: CGFloat, _ high: CGFloat) {
                    guard low < high else { return }
                    func point(_ t: CGFloat) -> (CGFloat, CGFloat) {
                        if t == 0 { return a }
                        if t == 1 { return b }
                        let value = start + span * t
                        return horizontal ? (value, fixed) : (fixed, value)
                    }
                    if piece.isEmpty { piece.append(point(low)) }
                    piece.append(point(high))
                    length += abs(span) * (high - low)
                }
                var cursor: CGFloat = 0
                for interval in blocked where interval.high > cursor {
                    append(cursor, interval.low)
                    finishPiece()
                    cursor = interval.high
                }
                append(cursor, 1)
            }
            finishPiece()
            return pieces
        }
    }

    private static func internalStreets(for block: CityBlock, plots: [CityPlot]) -> [[(CGFloat, CGFloat)]] {
        guard plots.count > 1 else { return [] }
        let plotRects = plots.map { CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.d).insetBy(dx: -0.25, dy: -0.25) }
        let blockRect = CGRect(x: block.bounds.x, y: block.bounds.y, width: block.bounds.w, height: block.bounds.d)
        let columns = Array(Set(plots.map(\.x))).sorted()
        let rows = Array(Set(plots.map(\.y))).sorted()
        var candidates: [[(CGFloat, CGFloat)]] = []

        if columns.count > 1 {
            let left = plots.filter { $0.x == columns[0] }.map { $0.x + $0.w }.max() ?? blockRect.minX
            let right = plots.filter { $0.x == columns[1] }.map(\.x).min() ?? blockRect.maxX
            candidates.append([((left + right) / 2, blockRect.minY), ((left + right) / 2, blockRect.maxY)])
        }
        if rows.count > 1 {
            let top = plots.filter { $0.y == rows[0] }.map { $0.y + $0.d }.max() ?? blockRect.minY
            let bottom = plots.filter { $0.y == rows[1] }.map(\.y).min() ?? blockRect.maxY
            candidates.append([(blockRect.minX, (top + bottom) / 2), (blockRect.maxX, (top + bottom) / 2)])
        }
        let valid = candidates.filter { street in
            street.allSatisfy { point in
                point.0 >= blockRect.minX && point.0 <= blockRect.maxX
                    && point.1 >= blockRect.minY && point.1 <= blockRect.maxY
            } && !streetIntersectsAnyPlot(street, plotRects: plotRects)
        }
        guard valid.count > 1 else { return valid }
        return CityRandom.stringHash(block.id) & 1 == 0
            ? valid
            : [valid[Int(CityRandom.stringHash(block.id) % UInt32(valid.count))]]
    }

    private static func streetIntersectsAnyPlot(_ street: [(CGFloat, CGFloat)], plotRects: [CGRect]) -> Bool {
        zip(street, street.dropFirst()).contains { start, end in
            plotRects.contains { rect in
                if start.0 == end.0 {
                    return start.0 >= rect.minX && start.0 <= rect.maxX
                        && max(min(start.1, end.1), rect.minY) <= min(max(start.1, end.1), rect.maxY)
                }
                if start.1 == end.1 {
                    return start.1 >= rect.minY && start.1 <= rect.maxY
                        && max(min(start.0, end.0), rect.minX) <= min(max(start.0, end.0), rect.maxX)
                }
                return rect.contains(CGPoint(x: start.0, y: start.1))
                    || rect.contains(CGPoint(x: end.0, y: end.1))
            }
        }
    }

    /// Lamp posts along sidewalks, clear of asphalt and driveway mouths.
    static func lampPositions(
        localStreets: [[(CGFloat, CGFloat)]],
        plots: [CityPlot],
        wideRoads: [(polyline: [(CGFloat, CGFloat)], halfWidth: CGFloat)] = [],
        localHalfWidths: [CGFloat] = [],
        arterials: [CityRoad] = [],
        crosswalks: [CityRoadNetwork.Crosswalk] = [],
        parkingLots: [CityParkingLot] = []
    ) -> [(CGFloat, CGFloat)] {
        let spacing: CGFloat = 6
        // Half the voxel lantern's cast foot, plus the gap it keeps from any
        // asphalt edge.
        let footHalf = CityVoxelProps.lantern(emission: 0).groundFootHalfExtent
        let asphaltGap: CGFloat = 0.05
        func localHalf(_ index: Int) -> CGFloat {
            localHalfWidths.indices.contains(index) ? localHalfWidths[index] : 0.5
        }
        let vertexClearance: CGFloat = 1
        // Mid-sidewalk: the painted strip spans roadHalf...roadHalf+0.6, so
        // poles stand at roadHalf+0.33, never on the curb seam.
        let sidewalkInset: CGFloat = 0.33
        let plotClearance: CGFloat = 0.4
        let plotFootprints = plots.map { CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.d) }
        let keepouts = crosswalks.map { $0.band.insetBy(dx: -0.9, dy: -0.9) }
            + parkingLots.flatMap { [$0.rect, $0.drivewayRect.insetBy(dx: -0.8, dy: -0.8)] }
            + [CityBridge.natureClearance]
        func clearsAsphalt(_ point: (CGFloat, CGFloat)) -> Bool {
            localStreets.indices.allSatisfy { distance(from: point, to: localStreets[$0]) >= localHalf($0) + footHalf + asphaltGap }
                && wideRoads.allSatisfy { distance(from: point, to: $0.polyline) >= $0.halfWidth + footHalf + asphaltGap }
                && arterials.allSatisfy { distance(from: point, to: $0.points) >= $0.halfWidth + footHalf + asphaltGap }
                && !keepouts.contains { $0.contains(CGPoint(x: point.0, y: point.1)) }
        }
        var lamps: [(CGFloat, CGFloat)] = []

        for (streetIndex, street) in localStreets.enumerated() where street.count > 1 {
            let sidewalkOffset = localHalf(streetIndex) + sidewalkInset
            var distanceToNextLamp = spacing
            for (_, pair) in zip(street.indices, zip(street, street.dropFirst())) {
                let start = pair.0, end = pair.1
                let deltaX = end.0 - start.0
                let deltaY = end.1 - start.1
                let length = hypot(deltaX, deltaY)
                guard length > 0 else { continue }

                var travelled: CGFloat = 0
                while travelled + distanceToNextLamp <= length {
                    travelled += distanceToNextLamp
                    let progress = travelled / length
                    if travelled >= vertexClearance && length - travelled >= vertexClearance {
                        let centre = (start.0 + deltaX * progress, start.1 + deltaY * progress)
                        let normal = (-deltaY / length, deltaX / length)
                        let sides = [-1 as CGFloat, 1].map { sign in
                            (centre.0 + normal.0 * sidewalkOffset * sign, centre.1 + normal.1 * sidewalkOffset * sign)
                        }
                        let distances = sides.map { point in
                            plotFootprints.map { distance(from: point, to: $0) }.min() ?? .greatestFiniteMagnitude
                        }
                        // Do not put a pole on asphalt or too near the slab.
                        let eligible = sides.indices.filter { distances[$0] >= plotClearance && clearsAsphalt(sides[$0]) }
                        if !eligible.isEmpty {
                            let preferredSide = streetIndex & 1
                            let selectedIndex = eligible.max { lhs, rhs in
                                if distances[lhs] == distances[rhs] {
                                    return lhs != preferredSide && rhs == preferredSide
                                }
                                return distances[lhs] < distances[rhs]
                            }!
                            lamps.append(sides[selectedIndex])
                        }
                    }
                    distanceToNextLamp = spacing
                }
                distanceToNextLamp -= length - travelled
            }
        }

        // Boulevards and cross-streets: a pole every 14 wu, alternating
        // sides, kept off corners and crosswalks and clear of the lamps the
        // local streets already planted on the same sidewalk.
        let arterialSpacing: CGFloat = 14
        let junctions = arterials.flatMap(\.points) + localStreets.compactMap(\.first)
        var arterialIndex = 0
        for road in arterials where road.kind != .connector {
            for (start, end) in zip(road.points, road.points.dropFirst()) {
                let deltaX = end.0 - start.0, deltaY = end.1 - start.1
                let length = hypot(deltaX, deltaY)
                guard length > arterialSpacing else { continue }
                let normal = (-deltaY / length, deltaX / length)
                let offset = road.halfWidth + sidewalkInset
                for travelled in stride(from: arterialSpacing / 2, through: length - arterialSpacing / 2, by: arterialSpacing) {
                    let centre = (start.0 + deltaX * travelled / length, start.1 + deltaY * travelled / length)
                    arterialIndex += 1
                    guard junctions.allSatisfy({ hypot($0.0 - centre.0, $0.1 - centre.1) >= road.halfWidth + 3 }) else { continue }
                    let preferred: CGFloat = arterialIndex.isMultiple(of: 2) ? 1 : -1
                    for sign in [preferred, -preferred] {
                        let point = (centre.0 + normal.0 * offset * sign, centre.1 + normal.1 * offset * sign)
                        let plotDistance = plotFootprints.map { distance(from: point, to: $0) }.min() ?? .greatestFiniteMagnitude
                        guard plotDistance >= plotClearance, clearsAsphalt(point),
                              lamps.allSatisfy({ hypot($0.0 - point.0, $0.1 - point.1) >= 4 })
                        else { continue }
                        lamps.append(point)
                        break
                    }
                }
            }
        }
        return lamps
    }

    private static func distance(from point: (CGFloat, CGFloat), to rect: CGRect) -> CGFloat {
        hypot(max(max(rect.minX - point.0, 0), point.0 - rect.maxX), max(max(rect.minY - point.1, 0), point.1 - rect.maxY))
    }



    private static func distance(from point: (CGFloat, CGFloat), to street: [(CGFloat, CGFloat)]) -> CGFloat {
        zip(street, street.dropFirst()).map { start, end in
            let dx = end.0 - start.0, dy = end.1 - start.1
            let lengthSquared = dx * dx + dy * dy
            guard lengthSquared > 0 else { return hypot(point.0 - start.0, point.1 - start.1) }
            let progress = min(1, max(0, ((point.0 - start.0) * dx + (point.1 - start.1) * dy) / lengthSquared))
            return hypot(point.0 - (start.0 + dx * progress), point.1 - (start.1 + dy * progress))
        }.min() ?? .greatestFiniteMagnitude
    }

    static func kind(for node: ClusterNode) -> CityDistrict {
        if node.kind == .cpu { return .civic }
        return switch GPUTier(rawValue: node.profile) {
        case .h200: .metropolis
        case .rtxpro6000: .large
        case .a100, .l40s: .mid
        case .l4: .town
        case .mig, .other, nil: .hamlet
        }
    }

    private static func lotSize(for kind: CityDistrict) -> (w: CGFloat, d: CGFloat) {
        switch kind {
        case .metropolis: (38, 26)
        case .large: (30, 20)
        case .mid: (25, 18)
        case .town: (19, 14)
        case .hamlet: (14, 10)
        case .civic: (22, 16)
        }
    }

    fileprivate static func civicPlotID(for node: ClusterNode) -> String { "\(node.id)-cpu" }

    static func firstPlotID(for node: ClusterNode) -> String? {
        if node.kind == .cpu { return civicPlotID(for: node) }
        guard let resource = node.gres.first(where: { $0.count > 0 }) else { return nil }
        return plotID(for: node, resource: resource, ordinal: 1)
    }

    static func plotIDs(for node: ClusterNode) -> [String] {
        if node.kind == .cpu { return [civicPlotID(for: node)] }
        return node.gres.flatMap { resource in
            guard resource.count > 0 else { return [String]() }
            return (1...resource.count).map { plotID(for: node, resource: resource, ordinal: $0) }
        }
    }

    fileprivate static func plotID(for node: ClusterNode, resource: GPUResource, ordinal: Int) -> String {
        if let first = node.gres.first, resource == first {
            return node.gres.count == 1 && resource.count == 1
                ? node.id
                : "\(node.id)-gpu\(ordinal)"
        }
        return "\(node.id)-\(resource.gpuType)-gpu\(ordinal)"
    }

    private static func heightMultiplier(_ name: String, index: Int) -> CGFloat {
        let seed = name.utf8.reduce(5381) { ($0 << 5) &+ $0 &+ Int($1) }
        let value = (seed &* 31 &+ index &* 7919) % 1000
        return 0.85 + 0.3 * CGFloat(Double(value) / 1000)
    }

    /// Generates one to three contiguous normalized massing tiers with upward setbacks.
    private static func tiers(for height: CGFloat, random: inout CityRandom.Mulberry32) -> [Tier] {
        let count: Int
        if height >= 9 {
            count = 3
        } else if height >= 6.5 {
            count = 2
        } else {
            count = 1
        }
        guard count > 1 else { return [Tier(f0: 0, f1: 1, inset: 0)] }

        let firstEnd = CGFloat(0.48 + random.next() * 0.12)
        let secondEnd = count == 3
            ? min(CGFloat(0.88), firstEnd + CGFloat(0.25 + random.next() * 0.10))
            : 1
        let firstInset = CGFloat(0.25 + random.next() * 0.25)
        let secondInset = firstInset + CGFloat(0.25 + random.next() * 0.25)
        if count == 2 {
            return [
                Tier(f0: 0, f1: firstEnd, inset: 0),
                Tier(f0: firstEnd, f1: 1, inset: firstInset),
            ]
        }
        return [
            Tier(f0: 0, f1: firstEnd, inset: 0),
            Tier(f0: firstEnd, f1: secondEnd, inset: firstInset),
            Tier(f0: secondEnd, f1: 1, inset: secondInset),
        ]
    }

    /// Places a deterministic number of trees in unoccupied portions of a lot apron.
    private static func trees(
        for kind: CityDistrict,
        plotID: String,
        x: CGFloat,
        y: CGFloat,
        w: CGFloat,
        d: CGFloat,
        buildings: [BuildingSpec]
    ) -> [Tree] {
        let footprints = buildings.map {
            CGRect(x: x + $0.ox, y: y + $0.oy, width: $0.bw, height: $0.bd)
        }
        var random = CityRandom.Mulberry32(seed: CityRandom.stringHash(plotID) ^ 0x5452_4545)
        let targetRange = DistrictStyle.style(for: kind).treeTarget
        let targetSpan = targetRange.upperBound - targetRange.lowerBound + 1
        let target = targetRange.lowerBound + min(targetSpan - 1, Int(random.next() * Double(targetSpan)))
        var result: [Tree] = []
        for _ in 0..<(target * 24) where result.count < target {
            let candidate = CGPoint(
                x: x + 0.25 + CGFloat(random.next()) * (w - 0.5),
                y: y + 0.25 + CGFloat(random.next()) * (d - 0.5)
            )
            guard !footprints.contains(where: { $0.contains(candidate) }) else { continue }
            let sizes = Tree.plotSizes
            let size = sizes.lowerBound + CGFloat(random.next()) * (sizes.upperBound - sizes.lowerBound)
            result.append(Tree(x: candidate.x, y: candidate.y, size: size))
        }
        return result
    }

    private static func buildings(
        for kind: CityDistrict,
        plotID: String,
        nodeName: String
    ) -> [BuildingSpec] {
        let lot = lotSize(for: kind)
        let facadeFamilies = DistrictStyle.style(for: kind).facadeFamilies
        let layout: (columns: Int, rows: Int, count: Int, heights: (CGFloat, CGFloat))
        switch kind {
        case .metropolis: layout = (4, 3, 10, (5, 14))
        case .large: layout = (4, 2, 8, (4.5, 11))
        case .mid: layout = (3, 2, 6, (4, 9))
        case .town: layout = (2, 2, 4, (3, 6.5))
        case .hamlet: layout = (2, 2, 3, (2.5, 4.5))
        case .civic: return []
        }

        let margin: CGFloat = 1
        let cellWidth = (lot.w - 2 * margin) / CGFloat(layout.columns)
        let cellDepth = (lot.d - 2 * margin) / CGFloat(layout.rows)

        let base = (0..<layout.count).map { index in
            var random = CityRandom.Mulberry32(
                seed: (CityRandom.stringHash(plotID) ^ UInt32(index)) &* 0x9E37_79B9
            )
            let width = cellWidth * CGFloat(0.70 + 0.24 * random.next())
            let depth = cellDepth * CGFloat(0.68 + 0.24 * random.next())
            let column = index % layout.columns
            let row = index / layout.columns
            let cellX = margin + CGFloat(column) * cellWidth
            let cellY = margin + CGFloat(row) * cellDepth
            let jitterX = CGFloat((random.next() - 0.5) * 0.30) * cellWidth
            let jitterY = CGFloat((random.next() - 0.5) * 0.30) * cellDepth
            let offsetX = min(max(cellX, cellX + (cellWidth - width) / 2 + jitterX), cellX + cellWidth - width)
            let offsetY = min(max(cellY, cellY + (cellDepth - depth) / 2 + jitterY), cellY + cellDepth - depth)
            let height = (
                layout.heights.0 + CGFloat(random.next()) * (layout.heights.1 - layout.heights.0)
            ) * heightMultiplier(nodeName, index: index) * buildingHeightScale
            let crackSeed = random.next() < 0.25
            let tiers = tiers(for: height, random: &random)
            let facadeIndex = min(facadeFamilies.count - 1, Int(random.next() * Double(facadeFamilies.count)))

            return BuildingSpec(
                ox: offsetX,
                oy: offsetY,
                bw: width,
                bd: depth,
                h: height,
                crackSeed: crackSeed,
                facade: facadeFamilies[facadeIndex],
                tiers: tiers
            )
        }
        let shortest = base.indices.min { base[$0].h == base[$1].h ? $0 < $1 : base[$0].h < base[$1].h } ?? 0
        return base.enumerated().map { index, building in
            let fixturePrefix = "\(plotID)-fixture-\(index)"
            var fixtures: [RoofFixture] = []
            let roofInset = building.tiers.last?.inset ?? 0
            let roofOffset: (String, CGFloat) -> (CGFloat, CGFloat) = { key, margin in
                let xr = max(0, building.bw / 2 - roofInset - margin)
                let yr = max(0, building.bd / 2 - roofInset - margin)
                return (
                    CGFloat(fixtureSeed("\(key)-x") * 2 - 1) * xr,
                    CGFloat(fixtureSeed("\(key)-y") * 2 - 1) * yr
                )
            }
            if building.h >= 8, fixtureSeed("\(fixturePrefix)-antenna") < 0.60 {
                fixtures.append(.antennaMast(height: 1.2 + CGFloat(fixtureSeed("\(fixturePrefix)-antenna-height")) * 1.2))
            } else if building.h >= 4, fixtureSeed("\(fixturePrefix)-water") < 0.35 {
                let (dx, dy) = roofOffset("\(fixturePrefix)-water", 0.65)
                fixtures.append(.waterTower(dx: dx, dy: dy))
            }
            if fixtureSeed("\(fixturePrefix)-ac") < 0.55 {
                let count = fixtureSeed("\(fixturePrefix)-ac-count") < 0.5 ? 1 : 2
                for acIndex in 0..<count {
                    let (dx, dy) = roofOffset("\(fixturePrefix)-ac-\(acIndex)", 0.45)
                    fixtures.append(.acUnit(dx: dx, dy: dy))
                }
            }
            if index == shortest, fixtureSeed("\(plotID)-smokestack") < 0.40 {
                let (dx, dy) = roofOffset("\(plotID)-smokestack", 0.4)
                fixtures.append(.smokestack(dx: dx, dy: dy))
            }
            let neonSign: NeonSignSpec?
            if (4...12).contains(building.h), fixtureSeed("\(fixturePrefix)-neon") < 0.30 {
                neonSign = NeonSignSpec(
                    segments: 3 + Int(fixtureSeed("\(fixturePrefix)-neon-segments") * 3),
                    offsetFraction: 0.15 + CGFloat(fixtureSeed("\(fixturePrefix)-neon-offset")) * 0.5,
                    usesMagenta: fixtureSeed("\(fixturePrefix)-neon-magenta") < 0.45,
                    broken: fixtureSeed("\(fixturePrefix)-neon-broken") < 0.12
                )
            } else {
                neonSign = nil
            }
            return BuildingSpec(
                ox: building.ox, oy: building.oy, bw: building.bw, bd: building.bd, h: building.h,
                crackSeed: building.crackSeed, facade: building.facade, tiers: building.tiers,
                fixtures: fixtures, neonSign: neonSign
            )
        }
    }

    /// FNV-1a alone has weak avalanche when inputs differ only in a trailing
    /// character (e.g. `…-shop-0` vs `…-shop-1`), which correlates every gate
    /// on the same plot. A murmur3 fmix32 finalizer decorrelates the seeds.
    private static func fixtureSeed(_ input: String) -> Double {
        var h = CityRandom.stringHash(input)
        h ^= h >> 16
        h = h &* 0x85EB_CA6B
        h ^= h >> 13
        h = h &* 0xC2B2_AE35
        h ^= h >> 16
        return Double(h) / Double(UInt32.max)
    }

    private static func shops(
        for kind: CityDistrict,
        plotID: String,
        x: CGFloat,
        y: CGFloat,
        buildings: [BuildingSpec]
    ) -> [ShopSpec] {
        let chance = DistrictStyle.style(for: kind).shopChance
        let eligible = buildings.enumerated().filter { $0.element.h <= 6 }
        let chosen = Array(eligible.filter { fixtureSeed("\(plotID)-shop-\($0.offset)") < chance }.prefix(2))
        return chosen.map { index, building in
            let facingX = fixtureSeed("\(plotID)-shop-face-\(index)") < 0.5
            let along = CGFloat(fixtureSeed("\(plotID)-shop-door-\(index)"))
            let doorX = x + building.ox + (facingX ? building.bw : along * building.bw)
            let doorY = y + building.oy + (facingX ? along * building.bd : building.bd)
            let kinds = ShopKind.allCases
            let kind = kinds[Int(fixtureSeed("\(plotID)-shop-kind-\(index)") * Double(kinds.count)) % kinds.count]
            return ShopSpec(
                kind: kind,
                x: doorX,
                y: doorY,
                facingX: facingX,
                accent: Int(fixtureSeed("\(plotID)-shop-accent-\(index)") * 4)
            )
        }
    }

    /// One fountain plaza per non-civic block, in the clearing nearest a
    /// plot's center that clears every building and every road strip.
    static func plazas(
        plots: [CityPlot],
        blocks: [CityBlock],
        roads: [(polyline: [(CGFloat, CGFloat)], halfWidth: CGFloat)]
    ) -> [CityPlaza] {
        let roadStrips = roads.flatMap { road in
            zip(road.polyline, road.polyline.dropFirst()).map { start, end in
                CGRect(
                    x: min(start.0, end.0), y: min(start.1, end.1),
                    width: abs(end.0 - start.0), height: abs(end.1 - start.1)
                ).insetBy(dx: -road.halfWidth - 0.3, dy: -road.halfWidth - 0.3)
            }
        }
        return blocks.compactMap { block in
            guard block.district != .civic else { return nil }
            // Plots fill their blocks edge to edge, so open space only exists
            // between buildings INSIDE a plot. Scan each plot's courtyard for
            // a 3x3 clearing, preferring spots nearest the plot center.
            let blockPlots = plots
                .filter { $0.node.id == block.node.id && block.plotIDs.contains($0.id) }
                .sorted { $0.id < $1.id }
            for plot in blockPlots {
                guard plot.w > 5, plot.d > 5 else { continue }
                let slab = CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d)
                let obstacles = plot.buildings.map {
                    CGRect(
                        x: plot.x + $0.ox - 0.3,
                        y: plot.y + $0.oy - 0.3,
                        width: $0.bw + 0.6,
                        height: $0.bd + 0.6
                    )
                } + roadStrips.filter { $0.intersects(slab) }
                let center = CGPoint(x: plot.x + plot.w / 2, y: plot.y + plot.d / 2)
                let steps = 7
                var candidates: [CGPoint] = []
                for row in 0..<steps {
                    for column in 0..<steps {
                        candidates.append(CGPoint(
                            x: plot.x + 1.8 + (plot.w - 3.6) * CGFloat(column) / CGFloat(steps - 1),
                            y: plot.y + 1.8 + (plot.d - 3.6) * CGFloat(row) / CGFloat(steps - 1)
                        ))
                    }
                }
                candidates.sort {
                    let lhs = hypot($0.x - center.x, $0.y - center.y)
                    let rhs = hypot($1.x - center.x, $1.y - center.y)
                    if lhs != rhs { return lhs < rhs }
                    if $0.y != $1.y { return $0.y < $1.y }
                    return $0.x < $1.x
                }
                let basin = CityPlaza.fountainRadius, cart = CityPlaza.cartRadius
                let pitch = basin + cart + 0.12
                let offsets = [CGPoint(x: pitch, y: 1.05), CGPoint(x: -pitch, y: 1.05),
                               CGPoint(x: 1.05, y: pitch), CGPoint(x: 1.05, y: -pitch)]
                for point in candidates {
                    let basinRect = CGRect(x: point.x - basin, y: point.y - basin, width: basin * 2, height: basin * 2)
                    guard !obstacles.contains(where: { basinRect.intersects($0) }) else { continue }
                    for offset in offsets {
                        let center = CGPoint(x: point.x + offset.x, y: point.y + offset.y)
                        let cartRect = CGRect(x: center.x - cart, y: center.y - cart, width: cart * 2, height: cart * 2)
                        if slab.contains(cartRect), !obstacles.contains(where: { cartRect.intersects($0) }) {
                            return CityPlaza(blockID: block.id, x: point.x, y: point.y, cart: center)
                        }
                    }
                }
            }
            return nil
        }
    }

    /// Baseline element count that stays visible on an idle plot; everything
    /// beyond it is density geometry unlocked by job progress.
    static let baselineBuildingCount = 3
    static let baselineTreeCount = 3

    private static func assigningRevealStages(_ buildings: [BuildingSpec]) -> [BuildingSpec] {
        buildings.enumerated().map { index, building in
            BuildingSpec(
                ox: building.ox, oy: building.oy, bw: building.bw, bd: building.bd, h: building.h,
                crackSeed: building.crackSeed, facade: building.facade, tiers: building.tiers,
                fixtures: building.fixtures, neonSign: building.neonSign,
                revealStage: CityDensity.revealStage(index: index, baseline: baselineBuildingCount, total: buildings.count)
            )
        }
    }

    private static func assigningRevealStages(_ trees: [Tree]) -> [Tree] {
        trees.enumerated().map { index, tree in
            Tree(
                x: tree.x, y: tree.y, size: tree.size,
                revealStage: CityDensity.revealStage(index: index, baseline: baselineTreeCount, total: trees.count)
            )
        }
    }

    private static func addingRadarDish(to plots: [CityPlot]) -> [CityPlot] {
        let candidate = plots.flatMap { plot in
            plot.buildings.indices.map { (plot: plot, buildingIndex: $0) }
        }.sorted {
            let left = $0.plot.buildings[$0.buildingIndex]
            let right = $1.plot.buildings[$1.buildingIndex]
            if left.h != right.h { return left.h > right.h }
            if $0.plot.id != $1.plot.id { return $0.plot.id < $1.plot.id }
            return $0.buildingIndex < $1.buildingIndex
        }.first
        guard let candidate else { return plots }
        return plots.map { plot in
            guard plot.id == candidate.plot.id else { return plot }
            let buildings = plot.buildings.enumerated().map { index, building in
                guard index == candidate.buildingIndex else { return building }
                let roofInset = building.tiers.last?.inset ?? 0
                let dx = CGFloat(fixtureSeed("\(plot.id)-radar-x") * 2 - 1) * max(0, building.bw / 2 - roofInset - 0.6)
                let dy = CGFloat(fixtureSeed("\(plot.id)-radar-y") * 2 - 1) * max(0, building.bd / 2 - roofInset - 0.6)
                return BuildingSpec(
                    ox: building.ox, oy: building.oy, bw: building.bw, bd: building.bd, h: building.h,
                    crackSeed: building.crackSeed, facade: building.facade, tiers: building.tiers,
                    fixtures: building.fixtures + [.radarDish(dx: dx, dy: dy)], neonSign: building.neonSign,
                    revealStage: building.revealStage
                )
            }
            return CityPlot(
                node: plot.node, bindingConfidence: plot.bindingConfidence,
                gres: plot.gres, gpuIndex: plot.gpuIndex, gpuCount: plot.gpuCount,
                plotID: plot.plotID, x: plot.x, y: plot.y, w: plot.w, d: plot.d, mode: plot.mode,
                buildings: buildings, hasCrane: plot.hasCrane, trees: plot.trees, shops: plot.shops
            )
        }
    }
}

struct CityScape: Sendable {
    let observationID = UUID()
    let plots: [CityPlot]
    let sortedPlots: [CityPlot]
    let allocations: AllocationLedger
    var runningJobs: [ClusterJob] { allocations.jobs }
    let blocks: [CityBlock]
    let localStreets: [[(CGFloat, CGFloat)]]
    /// Parallel to `localStreets`: what each street is for and how wide it paints.
    let localStreetRoles: [CityLocalStreetRole]
    /// Boulevards, cross-streets and connectors of the connected road grid.
    let arterials: [CityRoad]
    /// Shared merged road geometry, intersections and crosswalks.
    let roadNetwork: CityRoadNetwork
    let parkingLots: [CityParkingLot]
    let parkingLotSpots: [CityParkingSpot]
    let parkingBays: [CityParkingSpot]
    /// Every centreline a car may drive: the grid, block streets carried
    /// through to it, and the clipped civic streets.
    let drivableStreets: [[(CGFloat, CGFloat)]]
    let lamps: [(CGFloat, CGFloat)]
    /// Painter order is stable scene geometry, not a per-frame render concern.
    let avenue: [(CGFloat, CGFloat)]
    let worksGate: CGPoint?
    let ambientTraffic: CityVehicleSystem.AmbientTraffic
    /// Signals, STOP signs and stop bars derived from `roadNetwork`.
    let trafficControl: CityTrafficControl
    var bridgeDeck: CGRect { CityBridge.deck }
    let river: [(CGFloat, CGFloat)]
    let plazas: [CityPlaza]
    private let entryPaths: [String: [(CGFloat, CGFloat)]]
    /// Fallback right-hand routes to a plot when its reserved spaces are full.
    let entryRouteMetricsByPlotID: [String: CityRoadNetwork.DrivingPath]

    func entryPath(for plotID: String) -> [(CGFloat, CGFloat)]? {
        entryPaths[plotID]
    }

    /// Painted asphalt half-width of local street `index`.
    func localStreetHalfWidth(_ index: Int) -> CGFloat {
        localStreetRoles.indices.contains(index) ? localStreetRoles[index].halfWidth : CityLocalStreetRole.civic.halfWidth
    }

    func entryRouteMetrics(for plotID: String) -> CityRoadNetwork.DrivingPath? {
        entryRouteMetricsByPlotID[plotID]
    }

    /// Authored meandering river, with a straight constriction at the bridge
    /// and the island and lagoon downstream.
    struct RiverStation: Sendable {
        /// Flow parameter 0...1, north-east source to south-west mouth.
        let s: CGFloat
        /// Center-line world position.
        let x: CGFloat
        let y: CGFloat
        /// Bank offsets relative to center x (west negative, east positive;
        /// east includes the lagoon bulge).
        let west: CGFloat
        let east: CGFloat
    }

    static let riverStationCount = 61
    /// Braided island occupies this stretch of the flow, east of center.
    static let riverIslandRange: ClosedRange<CGFloat> = 0.66...0.75
    /// Lagoon bulge on the east bank, downstream.
    static let riverLagoonRange: ClosedRange<CGFloat> = 0.76...0.93

    private static func smoothstep(_ edge0: CGFloat, _ edge1: CGFloat, _ value: CGFloat) -> CGFloat {
        let t = min(max((value - edge0) / (edge1 - edge0), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// 1 away from the bridge, 0 through it: no meander in the crossing.
    private static func riverCalm(_ s: CGFloat) -> CGFloat {
        smoothstep(0.31, 0.22, s) + smoothstep(0.66, 0.74, s)
    }

    /// 0 at the map-edge cross-sections so the source and mouth rows stay
    /// byte-identical to the legacy quad corners.
    private static func riverEndTaper(_ s: CGFloat) -> CGFloat {
        smoothstep(0, 0.06, s) * smoothstep(1, 0.94, s)
    }

    /// Meander offset (world x) applied to the straight center line.
    private static func riverMeander(_ s: CGFloat) -> CGFloat {
        let wave = 6 * sin(2 * .pi * 1.5 * s + 0.9) + 2.5 * sin(2 * .pi * 3.3 * s + 2.1)
        return wave * riverCalm(s) * riverEndTaper(s)
    }

    /// Island lens half-width across the flow (0 outside the island range).
    static func riverIslandHalfLens(_ s: CGFloat) -> CGFloat {
        let range = riverIslandRange
        guard range.contains(s) else { return 0 }
        return 2.5 * sin(.pi * (s - range.lowerBound) / (range.upperBound - range.lowerBound))
    }

    /// Island center offset east of the river center line.
    static let riverIslandLateral: CGFloat = 5

    static func riverCenter(_ s: CGFloat) -> (x: CGFloat, y: CGFloat) {
        let y = 28 + 112 * s
        return (158 - y + riverMeander(s) - 6 * CityBridge.narrows(atRiverY: y), y)
    }

    /// Symmetric channel width, except the separate east-bank lagoon.
    static func riverHalfWidth(_ s: CGFloat) -> CGFloat {
        let shaped = riverCalm(s) * riverEndTaper(s)
        let braid = 2.5 * smoothstep(0.66, 0.69, s) * smoothstep(0.75, 0.72, s)
        return 10 + (2.2 * sin(2 * .pi * 2.6 * s + 4.0) + braid) * shaped
            - 4 * CityBridge.narrows(atRiverY: 28 + 112 * s)
    }

    /// Extra east-bank offset forming the downstream lagoon.
    static func riverLagoonBulge(_ s: CGFloat) -> CGFloat {
        8 * smoothstep(0.76, 0.82, s) * smoothstep(0.93, 0.88, s)
    }

    static let riverStations: [RiverStation] = (0..<riverStationCount).map { index in
        let s = CGFloat(index) / CGFloat(riverStationCount - 1)
        let center = riverCenter(s)
        let half = riverHalfWidth(s)
        return RiverStation(s: s, x: center.x, y: center.y, west: -half, east: half + riverLagoonBulge(s))
    }

    /// World position at flow parameter `s`, `lateral` world units east of
    /// the center line.
    static func riverPoint(_ s: CGFloat, lateral: CGFloat) -> (x: CGFloat, y: CGFloat) {
        let center = riverCenter(s)
        return (center.x + lateral, center.y)
    }

    /// Closed bank polygon: west bank downstream, east bank back up.
    static func riverPolygon() -> [(CGFloat, CGFloat)] {
        riverStations.map { ($0.x + $0.west, $0.y) } + riverStations.reversed().map { ($0.x + $0.east, $0.y) }
    }

    /// Closed island lens polygon (empty when the island range is empty).
    static func riverIslandPolygon() -> [(CGFloat, CGFloat)] {
        let samples = riverStations.filter { riverIslandHalfLens($0.s) > 0.15 }
        let westEdge = samples.map { station in
            (station.x + riverIslandLateral - riverIslandHalfLens(station.s), station.y)
        }
        let eastEdge = samples.reversed().map { station in
            (station.x + riverIslandLateral + riverIslandHalfLens(station.s), station.y)
        }
        return westEdge + eastEdge
    }

    static func geometrySignature(of snapshot: ClusterSnapshot) -> String {
        (snapshot.nodes + snapshot.cpuNodes)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { node in
                if node.kind == .cpu {
                    let cores = node.cpu?.total
                    return "\(node.name)|cpu|c\(cores ?? -1)|\(CivicArchetype(cores: cores).rawValue)"
                }
                let gresSignature = node.gres
                    .map { "\($0.gpuType):\($0.count)" }
                    .joined(separator: ",")
                // Status, used counts, and jobs are omitted: the atlas/static-path
                // inputs are mode-independent, and activity is refreshed in-place.
                return "\(node.name)|\(node.profile)|\(gresSignature)"
            }
            .joined(separator: "\n")
    }

    func updatingActivity(from snapshot: ClusterSnapshot) -> CityScape {
        let nextAllocations = AllocationLedger(snapshot: snapshot, previous: allocations)
        let plotActivities = Dictionary(grouping: Self.plotActivities(from: snapshot, allocations: nextAllocations), by: \.id)
        precondition(
            plotActivities.values.allSatisfy { $0.count == 1 },
            "CityScape activity updates require unique snapshot plot IDs."
        )
        let plotActivitiesByID = plotActivities.mapValues { $0[0] }
        precondition(
            Set(plotActivitiesByID.keys) == Set(plots.map(\.id)),
            "CityScape activity updates require matching plot topology."
        )
        precondition(
            Set(sortedPlots.map(\.id)) == Set(plots.map(\.id)),
            "CityScape activity updates require sorted plots to match plot topology."
        )

        let blockActivities = Dictionary(grouping: Self.blockActivities(from: snapshot), by: \.id)
        precondition(
            blockActivities.values.allSatisfy { $0.count == 1 },
            "CityScape activity updates require unique snapshot block IDs."
        )
        let blockActivitiesByID = blockActivities.mapValues { $0[0] }
        precondition(
            Set(blockActivitiesByID.keys) == Set(blocks.map(\.id)),
            "CityScape activity updates require matching block topology."
        )

        let updatedPlots = plots.map { plot -> CityPlot in
            guard let activity = plotActivitiesByID[plot.id] else {
                preconditionFailure("Missing snapshot plot \(plot.id) for CityScape activity update.")
            }
            return plot.updatingActivity(from: activity)
        }
        let updatedPlotsByID = Dictionary(uniqueKeysWithValues: updatedPlots.map { ($0.id, $0) })
        let updatedSortedPlots = sortedPlots.map { plot -> CityPlot in
            guard let updatedPlot = updatedPlotsByID[plot.id] else {
                preconditionFailure("Missing sorted plot \(plot.id) for CityScape activity update.")
            }
            return updatedPlot
        }

        let updatedBlocks = blocks.map { block -> CityBlock in
            guard let activity = blockActivitiesByID[block.id] else {
                preconditionFailure("Missing snapshot block \(block.id) for CityScape activity update.")
            }
            return block.updatingActivity(from: activity)
        }

        return CityScape(
            plots: updatedPlots,
            sortedPlots: updatedSortedPlots,
            allocations: nextAllocations,
            blocks: updatedBlocks,
            localStreets: localStreets,
            localStreetRoles: localStreetRoles,
            arterials: arterials,
            roadNetwork: roadNetwork,
            parkingLots: parkingLots,
            parkingLotSpots: parkingLotSpots,
            parkingBays: parkingBays,
            drivableStreets: drivableStreets,
            lamps: lamps,
            avenue: avenue,
            worksGate: worksGate,
            ambientTraffic: ambientTraffic,
            trafficControl: trafficControl,
            river: river,
            plazas: plazas,
            entryPaths: entryPaths,
            entryRouteMetricsByPlotID: entryRouteMetricsByPlotID
        )
    }

    static func build(snapshot: ClusterSnapshot) -> CityScape {
        let allocations = AllocationLedger(snapshot: snapshot)
        let layout = CityAtlasLayout.place(snapshot: snapshot, allocations: allocations)
        let roadNetwork = layout.roadNetwork
        let bridgeSide = layout.avenue.min {
            hypot($0.0 - CityBridge.join.x, $0.1 - CityBridge.join.y)
                < hypot($1.0 - CityBridge.join.x, $1.1 - CityBridge.join.y)
        }.map { CGPoint(x: $0.0, y: $0.1) } ?? CityBridge.join
        let routes = CityRoadNetwork.DrivingRoutes(network: roadNetwork, origin: bridgeSide)
        let paths = Dictionary(uniqueKeysWithValues: layout.plots.compactMap { plot in
            entryPath(to: plot, network: roadNetwork, routes: routes).map { (plot.id, $0) }
        })
        // The final curb apron belongs to pedestrians. Overflow cars use
        // the street alongside it, never the center of the turnout.
        let entryRouteMetricsByPlotID = paths.mapValues { path in
            roadNetwork.drivingPath(routes.withBridgeApproach(path.dropLast().map { CGPoint(x: $0.0, y: $0.1) }))
        }
        let sortedPlots = layout.plots.sorted {
            IsoProjection.sortKey(x: $0.x, y: $0.y) < IsoProjection.sortKey(x: $1.x, y: $1.y)
        }
        let localRoads = zip(layout.localStreets, layout.localStreetRoles).map { ($0.0, $0.1.halfWidth) }
        let arterialRoads = layout.arterials.map { ($0.points, $0.halfWidth) }
        let terrain = CitySceneStaticPaths.groundBounds(plots: layout.plots)
        let chasm = CityRenderer.worksChasmBounds(plots: layout.plots.filter(\.isCivic), groundWorldBounds: terrain,
                                                 gate: layout.worksGate)

        return CityScape(
            plots: layout.plots,
            sortedPlots: sortedPlots,
            allocations: allocations,
            blocks: layout.blocks,
            localStreets: layout.localStreets,
            localStreetRoles: layout.localStreetRoles,
            arterials: layout.arterials,
            roadNetwork: roadNetwork,
            parkingLots: layout.parkingLots,
            parkingLotSpots: CityParkingGeometry.stalls(in: layout.parkingLots, routes: routes),
            parkingBays: CityParkingGeometry.bays(network: roadNetwork, lots: layout.parkingLots, routes: routes, chasm: chasm),
            drivableStreets: layout.drivableStreets,
            lamps: CityAtlasLayout.lampPositions(
                localStreets: layout.localStreets,
                plots: layout.plots,
                wideRoads: [(CityBridge.crossing, CityBridge.halfWidth)],
                localHalfWidths: layout.localStreetRoles.map(\.halfWidth),
                arterials: layout.arterials,
                crosswalks: roadNetwork.crosswalks,
                parkingLots: layout.parkingLots
            ) + layout.parkingLots.flatMap { $0.lampPositions.map { ($0.x, $0.y) } },
            avenue: layout.avenue,
            worksGate: layout.worksGate,
            ambientTraffic: CityVehicleSystem.AmbientTraffic(routes: layout.trafficRoutes, network: roadNetwork),
            trafficControl: CityTrafficControl(network: roadNetwork),
            river: Self.riverPolygon(),
            plazas: CityAtlasLayout.plazas(
                plots: layout.plots,
                blocks: layout.blocks,
                roads: localRoads + arterialRoads
            ),
            entryPaths: paths,
            entryRouteMetricsByPlotID: entryRouteMetricsByPlotID
        )
    }
}

private struct CityPlotActivity: Sendable {
    let id: String
    let node: ClusterNode
    let gres: GPUResource?
    let gpuIndex: Int
    let gpuCount: Int
    let site: AllocationLedger.Site
}

private struct CityBlockActivity: Sendable {
    let id: String
    let node: ClusterNode
    let district: CityDistrict
    let plotIDs: [String]
}

/// The five-vehicle palette in 0...255 RGB token space (same tokens as
/// `carColor(for:)`) so renderers can nightify bodies before converting.
func carColorRGB(for key: String) -> RGB {
    let tokens: [RGB] = [
        RGB(r: 63.75, g: 224.4, b: 234.6),
        RGB(r: 255, g: 79.05, b: 160.65),
        RGB(r: 255, g: 209.1, b: 63.75),
        RGB(r: 234.6, g: 239.7, b: 249.9),
        RGB(r: 76.5, g: 132.6, b: 242.25),
    ]
    let value = key.utf8.reduce(0) { ($0 &* 31) &+ Int($1) }
    return tokens[abs(value) % tokens.count]
}

func carColor(for key: String) -> Color {
    carColorRGB(for: key).color
}

private extension CityPlot {
    func updatingActivity(from activity: CityPlotActivity) -> CityPlot {
        if !isCivic {
            precondition(id == activity.id, "CityPlot activity updates require matching plot IDs.")
            precondition(gpuIndex == activity.gpuIndex, "CityPlot activity updates require matching GPU indices.")
            precondition(gpuCount == activity.gpuCount, "CityPlot activity updates require matching GPU counts.")
            if let gres, let updated = activity.gres {
                precondition(gres.gpuType == updated.gpuType, "CityPlot activity updates require matching GRES types.")
                precondition(gres.count == updated.count, "CityPlot activity updates require matching GRES counts.")
            }
        }

        var scoped = activity.node
        scoped.jobs = activity.site.jobs
        return CityPlot(
            node: scoped,
            bindingConfidence: activity.site.binding,
            gres: activity.gres,
            gpuIndex: gpuIndex,
            gpuCount: gpuCount,
            plotID: plotID,
            x: x,
            y: y,
            w: w,
            d: d,
            mode: activity.site.mode,
            buildings: buildings,
            hasCrane: hasCrane,
            trees: trees,
            shops: shops
        )
    }
}

private extension CityBlock {
    func updatingActivity(from activity: CityBlockActivity) -> CityBlock {
        if district != .civic {
            precondition(id == activity.id, "CityBlock activity updates require matching node IDs.")
            precondition(district == activity.district, "CityBlock activity updates require matching districts.")
            precondition(plotIDs == activity.plotIDs, "CityBlock activity updates require matching plot IDs.")
        }

        return CityBlock(
            node: activity.node,
            district: district,
            plotIDs: plotIDs,
            bounds: bounds
        )
    }
}

private extension CityScape {
    static func plotActivities(from snapshot: ClusterSnapshot, allocations: AllocationLedger) -> [CityPlotActivity] {
        (snapshot.nodes + snapshot.cpuNodes).flatMap { node -> [CityPlotActivity] in
            if node.kind == .cpu {
                let id = CityAtlasLayout.civicPlotID(for: node)
                return [CityPlotActivity(
                    id: id, node: node, gres: nil,
                    gpuIndex: 1, gpuCount: 1, site: allocations.sites[id]!
                )]
            }
            let gpuUnits = node.gres.flatMap { resource -> [(resource: GPUResource, ordinal: Int)] in
                guard resource.count > 0 else { return [] }
                return (1...resource.count).map { (resource: resource, ordinal: $0) }
            }
            let gpuCount = gpuUnits.count
            return gpuUnits.enumerated().map { zeroBased, unit in
                let id = CityAtlasLayout.plotID(for: node, resource: unit.resource, ordinal: unit.ordinal)
                return CityPlotActivity(
                    id: id,
                    node: node,
                    gres: unit.resource,
                    gpuIndex: zeroBased + 1,
                    gpuCount: gpuCount,
                    site: allocations.sites[id]!
                )
            }
        }
    }

    static func blockActivities(from snapshot: ClusterSnapshot) -> [CityBlockActivity] {
        (snapshot.nodes + snapshot.cpuNodes).map { node in
            if node.kind == .cpu {
                let id = CityAtlasLayout.civicPlotID(for: node)
                return CityBlockActivity(id: id, node: node, district: .civic, plotIDs: [id])
            }
            let plotIDs = node.gres.flatMap { resource -> [String] in
                guard resource.count > 0 else { return [] }
                return (1...resource.count).map { ordinal in
                    CityAtlasLayout.plotID(for: node, resource: resource, ordinal: ordinal)
                }
            }
            return CityBlockActivity(
                id: node.id,
                node: node,
                district: CityAtlasLayout.kind(for: node),
                plotIDs: plotIDs
            )
        }
    }

    /// Find an actual street alongside this plot, then append only the short
    /// approach to its curb. The elevated apron starts on the pedestrian graph.
    private static func entryPath(
        to plot: CityPlot, network: CityRoadNetwork, routes: CityRoadNetwork.DrivingRoutes
    ) -> [(CGFloat, CGFloat)]? {
        var frontages: [(gap: CGFloat, road: CGPoint, curb: CGPoint, northSouth: Bool)] = []
        let midX = plot.x + plot.w / 2, midY = plot.y + plot.d / 2
        for segment in network.segments where segment.layer == (plot.isCivic ? .civic : .city) {
            if segment.isHorizontal, segment.a.x <= midX, midX <= segment.b.x {
                let roadY = segment.a.y
                let north = roadY < plot.y
                let gap = north ? plot.y - roadY : roadY - (plot.y + plot.d)
                if gap >= segment.half - 0.001, gap <= 4.05 {
                    frontages.append((gap, CGPoint(x: midX, y: roadY),
                                      CGPoint(x: midX, y: roadY + (north ? segment.half : -segment.half)), true))
                }
            } else if segment.isVertical, segment.a.y <= midY, midY <= segment.b.y {
                let roadX = segment.a.x
                let west = roadX < plot.x
                let gap = west ? plot.x - roadX : roadX - (plot.x + plot.w)
                if gap >= segment.half - 0.001, gap <= 6.05 {
                    frontages.append((gap, CGPoint(x: roadX, y: midY),
                                      CGPoint(x: roadX + (west ? segment.half : -segment.half), y: midY), false))
                }
            }
        }
        frontages.sort { lhs, rhs in
            let a = (lhs.gap, lhs.northSouth ? 0 : 1, lhs.road.y, lhs.road.x)
            let b = (rhs.gap, rhs.northSouth ? 0 : 1, rhs.road.y, rhs.road.x)
            return a < b
        }
        for frontage in frontages {
            if let route = routes.path(to: frontage.road) {
                return (route + [frontage.curb]).map { ($0.x, $0.y) }
            }
        }
        return nil
    }
}

// MARK: - Detached atlas construction


/// Generation token for detached world builds. A newer `begin()` makes every
/// earlier token stale so late results can be dropped on the main actor.
struct CityWorldBuildGate: Equatable, Sendable {
    private(set) var generation = 0

    mutating func begin() -> Int {
        generation += 1
        return generation
    }

    func accepts(_ token: Int) -> Bool {
        token == generation
    }
}

/// Full-world payload produced off the main actor: scape, static paths, and
/// the crowd whose nav graph is the expensive part of the first live frame.
struct CityWorldBuildResult: @unchecked Sendable {
    let generation: Int
    let scape: CityScape
    let staticPaths: CitySceneStaticPaths
    let geometrySignature: String
    let agentSystem: CityAgentSystem
}

enum CityWorldBuild {
    static func build(
        snapshot: ClusterSnapshot,
        generation: Int,
        geometrySignature: String
    ) -> CityWorldBuildResult {
        let scape = CityScape.build(snapshot: snapshot)
        let staticPaths = CitySceneStaticPaths(scape: scape)
        let agentSystem = CityWorldSimulation.makeAgentSystem(scape: scape, staticPaths: staticPaths)
        return CityWorldBuildResult(
            generation: generation,
            scape: scape,
            staticPaths: staticPaths,
            geometrySignature: geometrySignature,
            agentSystem: agentSystem
        )
    }
}

extension CitySceneStaticPaths {
    /// Shared placeholder used before the first detached world build lands.
    /// Built once so `CitySceneView` does not construct static paths as a
    /// `@State` default on every view init.
    static let empty = CitySceneStaticPaths(scape: CityScape.build(snapshot: .empty))
}

extension CitySceneStaticPaths: @unchecked Sendable {}
