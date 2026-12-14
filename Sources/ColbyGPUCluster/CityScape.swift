import CoreGraphics
import SwiftUI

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
        naturalSpeciesKey = prefersPine ? 0 : Int(UInt(bitPattern: cityStableByteHash("\(x)-\(y)-species")) % 20)
        canBloom = !prefersPine && size < 4 && UInt(bitPattern: cityStableByteHash("\(x)-\(y)-blossom")) % 4 == 0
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
    fileprivate(set) var fixtures: [RoofFixture]
    fileprivate(set) var neonSign: NeonSignSpec?
    /// Density stage (0...10) at which the building becomes visible.
    fileprivate(set) var revealStage: Int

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
        worldLayout.podiumContains(CGPoint(x: x, y: y)) ? CityScale.plotSlabHeight : 0.05
    }
}

/// World-space lot geometry and its deterministic visual props.
struct CityPlot: Identifiable, Sendable {
    /// Resource counters remain host-wide; jobs belong to this site only.
    fileprivate(set) var node: ClusterNode
    fileprivate(set) var bindingConfidence: BindingConfidence
    fileprivate(set) var gres: GPUResource?
    let gpuIndex: Int
    let gpuCount: Int
    let plotID: String
    let x: CGFloat
    let y: CGFloat
    let w: CGFloat
    let d: CGFloat
    fileprivate(set) var mode: CityMode
    fileprivate(set) var buildings: [BuildingSpec]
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
    var footprint: CGRect { CGRect(x: x, y: y, width: w, height: d) }
    var civicArchetype: CivicArchetype { CivicArchetype(cores: node.cpu?.total) }
    var cpuFraction: Double? { CivicActivity.fraction(for: node.cpu) }
    var cpuBucket: Int? { CivicActivity.bucket(cpuFraction) }
    var memoryBucket: Int? { CivicActivity.bucket(CivicActivity.fraction(for: node.memoryMB)) }

    var lotCorner: (x: CGFloat, y: CGFloat) {
        (x + w - 1.2, y + d - 2.8)
    }

    func screenBounds() -> CGRect {
        let slab = CityWorldBox(x: x, y: y, w: w, d: d, z0: 0, z1: CityScale.plotSlabHeight)
        return buildings.reduce(slab.projectedBounds) {
            $0.union(CityVoxelBuildings.worldBounds(plot: self, building: $1).projectedBounds)
        }
    }

    func screenBounds(camera: CityCamera) -> CGRect {
        let bounds = screenBounds()
        return CGRect(origin: camera.apply(bounds.origin),
                      size: CGSize(width: bounds.width * camera.scale, height: bounds.height * camera.scale))
    }
}

struct CityBlock: Identifiable, Sendable {
    fileprivate(set) var node: ClusterNode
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
        trafficRoutes: [[(CGFloat, CGFloat)]],
        avenue: [(CGFloat, CGFloat)],
        worksGate: CGPoint?,
        valley: CGRect?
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
                let gpuUnits = gpuUnits(for: node)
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
        let chasm = CityWorldLayout.valleyBounds(plots: plots.filter(\.isCivic), ground: terrain, gate: worksGate)
        let lots = CityParkingGeometry.lots(blocks: blocks, plots: plots, roads: grid.roads,
                                            network: roadNetwork, terrain: terrain, chasm: chasm)
        return (plots: plots, blocks: blocks, localStreets: streets, localStreetRoles: roles,
                arterials: grid.roads, roadNetwork: roadNetwork, parkingLots: lots,
                trafficRoutes: [avenue + avenue.reversed().dropFirst()] + grid.loops,
                avenue: avenue, worksGate: worksGate, valley: chasm)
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
    ) -> (roads: [CityRoad], boulevardYs: [CGFloat], loops: [[(CGFloat, CGFloat)]]) {
        let rowBlocks = rows.map { row in
            blocks.filter { $0.district == row.district }.sorted { $0.bounds.x < $1.bounds.x }
        }
        guard let gpuRowsEndY, !rows.isEmpty, rowBlocks.allSatisfy({ !$0.isEmpty }) else {
            return ([], [], [])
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
                        loops.append([(x, north), (x, south), (east, south), (east, north), (x, north)])
                    } else {
                        let y = first.1
                        roads.append(CityRoad(points: [(west, y), (rect.minX, y)], halfWidth: CityLocalStreetRole.block.halfWidth, kind: .connector))
                        roads.append(CityRoad(points: [(rect.maxX, y), (east, y)], halfWidth: CityLocalStreetRole.block.halfWidth, kind: .connector))
                        loops.append([(west, y), (east, y), (east, south), (west, south), (west, y)])
                    }
                }
            }
        }
        return (roads, boulevardYs, loops)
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
            let a = CGPoint(x: street[0].0, y: street[0].1), b = CGPoint(x: street[1].0, y: street[1].1)
            return !plotRects.contains { citySegmentIntersects(a, b, $0) }
        }
        guard valid.count > 1 else { return valid }
        return CityRandom.stringHash(block.id) & 1 == 0
            ? valid
            : [valid[Int(CityRandom.stringHash(block.id) % UInt32(valid.count))]]
    }

    /// Lamp posts along sidewalks, clear of asphalt and driveway mouths.
    static func lampPositions(
        localStreets: [[(CGFloat, CGFloat)]],
        plots: [CityPlot],
        wideRoads: [(polyline: [(CGFloat, CGFloat)], halfWidth: CGFloat)] = [],
        localHalfWidths: [CGFloat] = [],
        arterials: [CityRoad] = [],
        crosswalks: [CityRoadNetwork.Crosswalk] = [],
        parkingLots: [CityParkingLot] = [],
        world: CityWorldLayout? = nil
    ) -> [(CGFloat, CGFloat)] {
        func localHalf(_ i: Int) -> CGFloat { localHalfWidths.indices.contains(i) ? localHalfWidths[i] : 0.5 }
        let foot = CityWorldLayout.lampFootprint(.zero).width / 2 + 0.05
        let roads = localStreets.indices.map { (localStreets[$0], localHalf($0)) }
            + wideRoads.map { ($0.polyline, $0.halfWidth) } + arterials.map { ($0.points, $0.halfWidth) }
        let slabs = plots.map(\.footprint)
        let keepouts = crosswalks.map { $0.band.insetBy(dx: -0.9, dy: -0.9) }
            + parkingLots.flatMap { [$0.rect, $0.drivewayRect.insetBy(dx: -0.8, dy: -0.8)] } + [CityBridge.natureClearance]
        func clearance(_ p: CGPoint) -> CGFloat? {
            let distance = slabs.lazy.map { r in
                hypot(max(r.minX - p.x, 0, p.x - r.maxX), max(r.minY - p.y, 0, p.y - r.maxY))
            }.min() ?? .infinity
            guard distance >= 0.4, !keepouts.contains(where: { $0.contains(p) }),
                  world == nil || world?.surface(for: CityWorldLayout.lampFootprint(p)) == .activeSidewalk,
                  roads.allSatisfy({ cityPolylineDistance((p.x, p.y), $0.0) >= $0.1 + foot }) else { return nil }
            return distance
        }
        func offset(_ p: CGPoint, _ normal: CGVector, _ distance: CGFloat) -> CGPoint {
            CGPoint(x: p.x + normal.dx * distance, y: p.y + normal.dy * distance)
        }
        var lamps: [CGPoint] = []
        for (i, street) in localStreets.enumerated() {
            let reach = localHalf(i) + 0.33
            cityRoadStations(street, spacing: 6, endClearance: 1) { center, normal in
                let preferred = i.isMultiple(of: 2) ? -reach : reach
                let a = offset(center, normal, preferred), b = offset(center, normal, -preferred)
                let d0 = clearance(a) ?? -1, d1 = clearance(b) ?? -1
                if max(d0, d1) >= 0 { lamps.append(d0 >= d1 ? a : b) }
            }
        }
        let junctions = arterials.flatMap(\.points) + localStreets.compactMap(\.first)
        var index = 0
        for road in arterials where road.kind != .connector {
            for (a, b) in zip(road.points, road.points.dropFirst()) where hypot(b.0 - a.0, b.1 - a.1) > 14 {
                cityRoadStations([a, b], spacing: 14, first: 7, endClearance: 7) { center, normal in
                    index += 1
                    guard junctions.allSatisfy({ hypot($0.0 - center.x, $0.1 - center.y) >= road.halfWidth + 3 }) else { return }
                    let reach = road.halfWidth + 0.33
                    let preferred = index.isMultiple(of: 2) ? reach : -reach
                    for sign in [preferred, -preferred] {
                        let p = offset(center, normal, sign)
                        if clearance(p) != nil, lamps.allSatisfy({ hypot($0.x - p.x, $0.y - p.y) >= 4 }) {
                            lamps.append(p)
                            break
                        }
                    }
                }
            }
        }
        return lamps.map { ($0.x, $0.y) }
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

    fileprivate static func gpuUnits(for node: ClusterNode) -> [(resource: GPUResource, ordinal: Int)] {
        node.gres.flatMap { resource in
            resource.count > 0 ? (1...resource.count).map { (resource, $0) } : []
        }
    }

    static func plotIDs(for node: ClusterNode) -> [String] {
        node.kind == .cpu ? [civicPlotID(for: node)] : gpuUnits(for: node).map {
            plotID(for: node, resource: $0.resource, ordinal: $0.ordinal)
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
        return base.enumerated().map { index, spec in
            var building = spec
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
            building.fixtures = fixtures
            building.neonSign = neonSign
            return building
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
        buildings.enumerated().map { index, spec in
            var building = spec
            building.revealStage = CityDensity.revealStage(index: index, baseline: baselineBuildingCount, total: buildings.count)
            return building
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
        var best: (plot: Int, building: Int, height: CGFloat)?
        for (i, plot) in plots.enumerated() {
            for (j, building) in plot.buildings.enumerated() {
                if let best, (-best.height, plots[best.plot].id, best.building) <= (-building.h, plot.id, j) { continue }
                best = (i, j, building.h)
            }
        }
        guard let best else { return plots }
        var result = plots
        let plot = plots[best.plot]
        var building = plot.buildings[best.building]
        let inset = (building.tiers.last?.inset ?? 0) + 0.6
        let dx = CGFloat(fixtureSeed("\(plot.id)-radar-x") * 2 - 1) * max(0, building.bw / 2 - inset)
        let dy = CGFloat(fixtureSeed("\(plot.id)-radar-y") * 2 - 1) * max(0, building.bd / 2 - inset)
        building.fixtures.append(.radarDish(dx: dx, dy: dy))
        result[best.plot].buildings[best.building] = building
        return result
    }
}

struct CityScape: Sendable {
    private(set) var observationID = UUID()
    private(set) var plots: [CityPlot]
    private(set) var sortedPlots: [CityPlot]
    private(set) var allocations: AllocationLedger
    var runningJobs: [ClusterJob] { allocations.jobs }
    private(set) var blocks: [CityBlock]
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
    let worldLayout: CityWorldLayout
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
        var city = self
        city.observationID = UUID()
        city.allocations = AllocationLedger(snapshot: snapshot, previous: allocations)
        let nodes = Dictionary(uniqueKeysWithValues: (snapshot.nodes + snapshot.cpuNodes).map { ($0.id, $0) })
        let devices = Dictionary(uniqueKeysWithValues: snapshot.nodes.flatMap { node in
            CityAtlasLayout.gpuUnits(for: node).map { unit in
                (CityAtlasLayout.plotID(for: node, resource: unit.resource, ordinal: unit.ordinal), unit.resource)
            }
        })
        precondition(city.allocations.sites.count == plots.count && nodes.count == blocks.count,
                     "CityScape activity updates require matching topology.")
        city.plots = plots.map { plot in
            var result = plot
            let site = city.allocations.sites[plot.id]!
            result.node = nodes[plot.node.id]!
            result.node.jobs = site.jobs
            result.mode = site.mode
            result.bindingConfidence = site.binding
            result.gres = devices[plot.id]
            return result
        }
        let byID = Dictionary(uniqueKeysWithValues: city.plots.map { ($0.id, $0) })
        city.sortedPlots = sortedPlots.map { byID[$0.id]! }
        city.blocks = blocks.map {
            var block = $0
            block.node = nodes[$0.node.id]!
            return block
        }
        return city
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
        let chasm = layout.valley
        let river = Self.riverPolygon()
        let world = CityWorldLayout(plots: layout.plots, network: roadNetwork, lots: layout.parkingLots,
                                    river: river, valley: chasm)
        let lamps = CityAtlasLayout.lampPositions(
            localStreets: layout.localStreets, plots: layout.plots,
            wideRoads: [(CityBridge.crossing, CityBridge.halfWidth)],
            localHalfWidths: layout.localStreetRoles.map(\.halfWidth), arterials: layout.arterials,
            crosswalks: roadNetwork.crosswalks, parkingLots: layout.parkingLots, world: world
        )
        let lotLamps = layout.parkingLots.flatMap { $0.lampPositions }.filter {
            world.surface(for: CityWorldLayout.lampFootprint($0)) == .activePlaza
        }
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
            lamps: lamps + lotLamps.map { ($0.x, $0.y) },
            avenue: layout.avenue,
            worksGate: layout.worksGate,
            ambientTraffic: CityVehicleSystem.AmbientTraffic(routes: layout.trafficRoutes, network: roadNetwork),
            trafficControl: CityTrafficControl(network: roadNetwork),
            river: river,
            plazas: CityAtlasLayout.plazas(
                plots: layout.plots,
                blocks: layout.blocks,
                roads: localRoads + arterialRoads
            ),
            worldLayout: world,
            entryPaths: paths,
            entryRouteMetricsByPlotID: entryRouteMetricsByPlotID
        )
    }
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

private extension CityScape {
    /// Find an actual street alongside this plot, then append only the short
    /// approach to its curb. The elevated apron starts on the pedestrian graph.
    private static func entryPath(
        to plot: CityPlot, network: CityRoadNetwork, routes: CityRoadNetwork.DrivingRoutes
    ) -> [(CGFloat, CGFloat)]? {
        var frontages: [(gap: CGFloat, road: CGPoint, curb: CGPoint, northSouth: Bool)] = []
        let midX = plot.x + plot.w / 2, midY = plot.y + plot.d / 2
        for segment in network.segments where segment.layer == (plot.isCivic ? .civic : .city) {
            guard segment.isHorizontal || segment.isVertical else { continue }
            let horizontal = segment.isHorizontal
            let along = horizontal ? midX : midY
            let near = horizontal ? plot.y : plot.x, far = near + (horizontal ? plot.d : plot.w)
            let across = segment.cross(segment.a)
            let before = across < near, gap = before ? near - across : across - far
            guard segment.range.contains(along), gap >= segment.half - 0.001,
                  gap <= (horizontal ? 4.05 : 6.05) else { continue }
            frontages.append((gap, segment.point(along: along),
                              segment.point(along: along, offset: before ? segment.half : -segment.half), horizontal))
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


public enum CityDistrict: String, CaseIterable, Sendable {
    case metropolis
    case large
    case mid
    case town
    case hamlet
    case civic
}

struct DistrictStyle: Sendable {
    let accent: RGB
    let facadeFamilies: [RGB]
    let treeTarget: ClosedRange<Int>
    let shopChance: Double
    let rowGap: CGFloat
    var hasCrane = false

    enum Civic {
        static let limestone = RGB(r: 226, g: 212, b: 186)
        static let clayBrick = RGB(r: 180, g: 110, b: 88)
        static let duskStone = RGB(r: 152, g: 154, b: 170)
        static let roofSlate = RGB(r: 70, g: 84, b: 108)
        static let roofTile = RGB(r: 168, g: 90, b: 70)
        static let roofZinc = RGB(r: 146, g: 156, b: 160)
        static let trimPaper = RGB(r: 244, g: 236, b: 219)
        static let glassDay = RGB(r: 176, g: 200, b: 206)
        static let glassNight = RGB(r: 44, g: 52, b: 82)
        static let plazaTop = RGB(r: 226, g: 216, b: 194)
    }

    static func style(for district: CityDistrict) -> DistrictStyle {
        func make(_ accent: (Double, Double, Double), _ facades: [(Double, Double, Double)],
                  _ trees: ClosedRange<Int>, _ shops: Double, _ gap: CGFloat, crane: Bool = false) -> DistrictStyle {
            DistrictStyle(accent: RGB(r: accent.0, g: accent.1, b: accent.2),
                          facadeFamilies: facades.map { RGB(r: $0.0, g: $0.1, b: $0.2) },
                          treeTarget: trees, shopChance: shops, rowGap: gap, hasCrane: crane)
        }
        return switch district {
        case .metropolis:
            make((96, 122, 158), [(176, 190, 206), (194, 204, 212), (158, 176, 198)], 2...4, 0.85, 14, crane: true)
        case .large:
            make((196, 106, 78), [(196, 106, 78), (208, 128, 94), (178, 96, 78)], 3...5, 0.7, 12)
        case .mid:
            make((214, 172, 104), [(214, 172, 104), (224, 188, 126), (200, 158, 104)], 3...6, 0.5, 12)
        case .town:
            make((150, 174, 152), [(150, 174, 152), (170, 188, 164), (138, 164, 150)], 4...7, 0.4, 10)
        case .hamlet:
            make((170, 150, 140), [(170, 150, 138), (186, 168, 150), (156, 142, 124)], 4...8, 0.3, 10)
        case .civic:
            DistrictStyle(accent: Civic.clayBrick, facadeFamilies: [Civic.limestone, Civic.clayBrick, Civic.duskStone],
                          treeTarget: 2...2, shopChance: 0, rowGap: 10)
        }
    }
}

/// One civic solid in lot-local units above the plinth.
struct CivicMass: Sendable {
    let x: CGFloat
    let y: CGFloat
    let w: CGFloat
    let d: CGFloat
    let h: CGFloat
    let roofH: CGFloat
    let facade: RGB

    var footprint: CGRect { CGRect(x: x, y: y, width: w, height: d) }
}

enum CivicArchetype: String, Sendable {
    case assembly, workshop, courtyard

    static let slabHeight: CGFloat = 0.7

    init(cores: Int?) {
        switch cores ?? 0 {
        case 96...: self = .assembly
        case 48...95: self = .workshop
        default: self = .courtyard
        }
    }

    var halls: [CivicMass] { geometry.halls }
    var silo: CivicMass { geometry.silo }
    var chimney: CivicMass? { geometry.chimney }
    var paneCount: Int { geometry.paneCount }
    var maxHeight: CGFloat { geometry.maxHeight }

    private typealias Geometry = (halls: [CivicMass], silo: CivicMass, chimney: CivicMass?, paneCount: Int, maxHeight: CGFloat)

    private var geometry: Geometry {
        switch self {
        case .assembly: Self.assemblyGeometry
        case .workshop: Self.workshopGeometry
        case .courtyard: Self.courtyardGeometry
        }
    }

    private static let assemblyGeometry: Geometry = (
        halls: [
            CivicMass(x: 3, y: 4, w: 16, d: 8, h: 2.4, roofH: 3.6, facade: DistrictStyle.Civic.clayBrick),
            CivicMass(x: 3, y: 12, w: 6, d: 3, h: 1.8, roofH: 2, facade: DistrictStyle.Civic.limestone),
        ],
        silo: CivicMass(x: 19.2, y: 12.6, w: 2, d: 2, h: 3, roofH: 3.5, facade: DistrictStyle.Civic.limestone),
        chimney: CivicMass(x: 17.2, y: 4.6, w: 0.8, d: 0.8, h: 4.2, roofH: 4.2, facade: DistrictStyle.Civic.clayBrick),
        paneCount: 4,
        maxHeight: 4.2
    )

    private static let workshopGeometry: Geometry = (
        halls: [
            CivicMass(x: 2.5, y: 3, w: 7.5, d: 9.5, h: 2.2, roofH: 3.4, facade: DistrictStyle.Civic.limestone),
            CivicMass(x: 12, y: 3, w: 7.5, d: 9.5, h: 2.2, roofH: 3.4, facade: DistrictStyle.Civic.duskStone),
            CivicMass(x: 10, y: 6, w: 2, d: 4, h: 1.6, roofH: 1.8, facade: DistrictStyle.Civic.clayBrick),
        ],
        silo: CivicMass(x: 19.6, y: 13.4, w: 1.8, d: 1.8, h: 2.6, roofH: 3.1, facade: DistrictStyle.Civic.limestone),
        chimney: CivicMass(x: 17.5, y: 4.8, w: 0.7, d: 0.7, h: 3.9, roofH: 3.9, facade: DistrictStyle.Civic.clayBrick),
        paneCount: 6,
        maxHeight: 3.9
    )

    private static let courtyardGeometry: Geometry = (
        halls: [
            CivicMass(x: 3, y: 3, w: 16, d: 2.6, h: 2, roofH: 2.2, facade: DistrictStyle.Civic.limestone),
            CivicMass(x: 3, y: 3, w: 2.6, d: 9, h: 2, roofH: 2.2, facade: DistrictStyle.Civic.limestone),
            CivicMass(x: 16.4, y: 3, w: 2.6, d: 9, h: 2, roofH: 2.2, facade: DistrictStyle.Civic.limestone),
        ],
        silo: CivicMass(x: 19.8, y: 13.6, w: 1.6, d: 1.6, h: 2.2, roofH: 2.7, facade: DistrictStyle.Civic.limestone),
        chimney: nil,
        paneCount: 3,
        maxHeight: 2.9
    )
}
