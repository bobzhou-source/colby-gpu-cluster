import CoreGraphics
import Foundation

/// Walkable network for one scape: sidewalks, intersection crosswalks, plot aprons,
/// doorways, park paths, bridge lanes, a transit hub, and civic island landings.
/// Built once. Every kept node and edge is clearance-tested against `CityOccupancy`.
struct CityNavGraph: Sendable {
    enum Kind: String, Sendable, Hashable {
        case sidewalk, crosswalk, apron, doorway, park, bridge, transit, islandLanding, waterfront
    }

    struct Node: Sendable, Equatable {
        let id: Int
        let x: CGFloat
        let y: CGFloat
        let z: CGFloat
        let kind: Kind
        let plotID: String?
    }

    let nodes: [Node]
    /// Undirected adjacency. `neighbors[i]` is sorted ascending and contains no duplicates.
    let neighbors: [[Int]]

    /// Clearance past each footprint used for node and segment rejection.
    /// `.plot` slabs are not listed: GPU aprons stand on them. Civic chasm rects
    /// (civic slabs expanded by 4.5) are rejected separately. `.bridge` is the deck
    /// surface and stays walkable.
    static let blockers: [CityOccupancy.Tag: CGFloat] = [
        .road: 0.05,
        .avenue: 0.05,
        .intersection: 0,
        .river: 0,
        .building: 0.08,
        .shop: 0.16,
        .tree: 0.10,
        .lamp: 0.10,
        .prop: 0.16,
        .fixture: 0.16,
        .parkedCar: 0.05,
        .campground: 0.28,
        .terrain: 0.08,
        .activity: 0.25,
    ]

    /// Tags whose footprints no walker may enter (past their clearance).
    static let hardTags: Set<CityOccupancy.Tag> = [
        .building, .shop, .tree, .lamp, .prop, .fixture, .parkedCar, .campground, .terrain, .activity,
    ]

    /// Ground-level dressing a voxel building paints past its +y façade
    /// (plinth, door steps, kickoff scaffold posts). Short of the 0.48
    /// doorway stand-off, so every door stays reachable.
    static let buildingFrontDepth: CGFloat = 0.3

    /// The right-front yard: courtyard walls, gate pier and kickoff crates
    /// stand right of the door (x ≥ 76% of the façade) and up to 0.72 units
    /// past the right and front faces.
    static func buildingYard(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX + rect.width * 0.76, y: rect.minY + rect.height * 0.4,
               width: rect.width * 0.24 + 0.5, height: rect.height * 0.6 + 0.75)
    }

    private let index: OccupancyIndex
    private let chasms: [CGRect]
    private let crosswalkSegments: [(CGPoint, CGPoint)]
    private let bridgeSegments: [(CGPoint, CGPoint)]
    private let nodeHash: NodeHash
    private let doorwayIDs: [String: Int]
    private let landingIDs: [String: Int]
    private let hubID: Int?
    let campSeats: [Int]
    let waterfront: [CityVoxelWaterfront.Stop: Int]
    /// Per campground, an ordered jogging loop around the clearing (node
    /// ids on the hub component). Consecutive entries, and last to first,
    /// are joined by `path(from:to:)`.
    let campLoops: [[Int]]

    init(scape: CityScape, occupancy: CityOccupancy, groundBounds: CGRect,
         campgrounds: [CitySceneStaticPaths.Campground] = [], roadClosures: CityRoadClosures = .empty) {
        var occupancy = occupancy
        for footprint in roadClosures.footprints {
            occupancy.register(rect: footprint, tag: .activity)
        }
        let built = NavGraphBuilder(scape: scape, occupancy: occupancy, groundBounds: groundBounds,
                                    campgrounds: campgrounds).build()
        nodes = built.nodes
        neighbors = built.neighbors
        index = built.index
        chasms = built.chasms
        crosswalkSegments = built.crosswalkSegments
        bridgeSegments = built.bridgeSegments
        nodeHash = built.nodeHash
        doorwayIDs = built.doorwayIDs
        landingIDs = built.landingIDs
        hubID = built.hubID
        campSeats = built.campSeats
        campLoops = built.campLoops
        waterfront = built.waterfront
    }

    func nearestNode(to point: CGPoint, kinds: Set<Kind>? = nil) -> Int? {
        nodeHash.nearest(to: point, nodes: nodes, kinds: kinds)
    }

    /// Deterministic A*. Equal f is broken by the smaller node id.
    func path(from start: Int, to goal: Int) -> [Int]? {
        path(from: start, to: goal, allowingEdge: nil)
    }

    func path(from start: Int, to goal: Int, allowingEdge: ((Node, Node) -> Bool)?) -> [Int]? {
        guard nodes.indices.contains(goal) else { return nil }
        return search(from: start, goal: goal, reaching: { _ in false }, allowingEdge: allowingEdge ?? { _, _ in true })
    }

    /// One Dijkstra search instead of attempting separate routes to every
    /// nearby refuge. Stops at the least walking distance, not air distance.
    func pathToRefuge(from start: Int, allowingEdge: (Node, Node) -> Bool,
                      reaching: (Node) -> Bool) -> [Int]? {
        search(from: start, goal: nil, reaching: reaching, allowingEdge: allowingEdge)
    }

    private func search(from start: Int, goal: Int?, reaching: (Node) -> Bool,
                        allowingEdge: (Node, Node) -> Bool) -> [Int]? {
        guard nodes.indices.contains(start) else { return nil }
        if start == goal { return [start] }
        var reached: Int?
        let count = nodes.count
        var gScore = [CGFloat](repeating: .greatestFiniteMagnitude, count: count)
        var parent = [Int](repeating: -1, count: count)
        var finalized = [Bool](repeating: false, count: count)
        gScore[start] = 0
        var heap = NavHeap()
        heap.push(f: goal.map { heuristic(start, $0) } ?? 0, id: start, g: 0)
        while let item = heap.pop() {
            if finalized[item.id] { continue }
            if item.g > gScore[item.id] + 0.000_1 { continue }
            if item.id == goal || (goal == nil && reaching(nodes[item.id])) {
                reached = item.id
                break
            }
            finalized[item.id] = true
            let from = nodes[item.id]
            for next in neighbors[item.id] {
                if !allowingEdge(from, nodes[next]) { continue }
                let step = hypot(nodes[next].x - from.x, nodes[next].y - from.y)
                let tentative = item.g + step
                if tentative + 0.000_1 < gScore[next] {
                    gScore[next] = tentative
                    parent[next] = item.id
                    heap.push(f: tentative + (goal.map { heuristic(next, $0) } ?? 0), id: next, g: tentative)
                }
            }
        }
        guard let reached else { return nil }
        var out: [Int] = [reached]
        var cursor = reached
        while cursor != start {
            let previous = parent[cursor]
            if previous < 0 { return nil }
            out.append(previous)
            cursor = previous
            if out.count > count { return nil }
        }
        return out.reversed()
    }

    func polyline(_ path: [Int]) -> [CGPoint] {
        path.map { CGPoint(x: nodes[$0].x, y: nodes[$0].y) }
    }

    func doorway(forPlot plotID: String) -> Int? {
        doorwayIDs[plotID]
    }

    var transitHub: Int? { hubID }

    func islandLanding(forPlot plotID: String) -> Int? {
        landingIDs[plotID]
    }

    func isClear(point: CGPoint) -> Bool {
        let hit = index.hit(point)
        if hit.hard || containsChasm(point) { return false }
        // Crosswalks and the dry bridge landings may touch asphalt.
        let onBridge = near(point, segments: bridgeSegments, radius: 0.5)
        if hit.road || hit.avenue || hit.intersection {
            if !onBridge && !near(point, segments: crosswalkSegments, radius: 0.42) { return false }
        }
        if hit.river, !onBridge, CityVoxelWaterfront.walkingSurface(at: point) == nil { return false }
        return true
    }

    func isClear(segmentFrom a: CGPoint, to b: CGPoint) -> Bool {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let length = hypot(dx, dy)
        if length < 0.000_001 { return isClear(point: a) }
        let steps = max(1, Int(ceil(Double(length / 0.15))))
        for step in 0...steps {
            let t = CGFloat(step) / CGFloat(steps)
            if !isClear(point: CGPoint(x: a.x + dx * t, y: a.y + dy * t)) { return false }
        }
        return true
    }

    private func heuristic(_ a: Int, _ b: Int) -> CGFloat {
        hypot(nodes[a].x - nodes[b].x, nodes[a].y - nodes[b].y)
    }

    private func containsChasm(_ point: CGPoint) -> Bool {
        chasms.contains { $0.contains(point) }
    }

    private func near(_ point: CGPoint, segments: [(CGPoint, CGPoint)], radius: CGFloat) -> Bool {
        let radiusSquared = radius * radius
        for (a, b) in segments {
            if distanceSquared(point, a, b) <= radiusSquared { return true }
        }
        return false
    }
}

private func distanceSquared(_ point: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
    let dx = b.x - a.x
    let dy = b.y - a.y
    let lengthSquared = dx * dx + dy * dy
    let t: CGFloat
    if lengthSquared > 0 {
        t = min(1, max(0, ((point.x - a.x) * dx + (point.y - a.y) * dy) / lengthSquared))
    } else {
        t = 0
    }
    let px = a.x + dx * t - point.x
    let py = a.y + dy * t - point.y
    return px * px + py * py
}

private struct NavHeap {
    struct Item {
        var f: CGFloat
        var id: Int
        var g: CGFloat
    }

    private var items: [Item] = []

    mutating func push(f: CGFloat, id: Int, g: CGFloat) {
        items.append(Item(f: f, id: id, g: g))
        var index = items.count - 1
        while index > 0 {
            let parent = (index - 1) / 2
            if !precedes(items[index], items[parent]) { break }
            items.swapAt(index, parent)
            index = parent
        }
    }

    mutating func pop() -> Item? {
        guard !items.isEmpty else { return nil }
        if items.count == 1 { return items.removeLast() }
        let top = items[0]
        items[0] = items.removeLast()
        var index = 0
        while true {
            let left = index * 2 + 1
            let right = left + 1
            var best = index
            if left < items.count, precedes(items[left], items[best]) { best = left }
            if right < items.count, precedes(items[right], items[best]) { best = right }
            if best == index { break }
            items.swapAt(index, best)
            index = best
        }
        return top
    }

    private func precedes(_ lhs: Item, _ rhs: Item) -> Bool {
        if lhs.f != rhs.f { return lhs.f < rhs.f }
        return lhs.id < rhs.id
    }
}

private struct HitMask {
    var hard = false
    var road = false
    var avenue = false
    var intersection = false
    var river = false

    var blocked: Bool { hard || road || avenue || river }
}

/// Flat grid of blocker footprints. A query touches only the cell under the
/// point, so long roads and driveways are not re-tested for every sample.
private struct OccupancyIndex: Sendable {
    struct Footprint: Sendable {
        var rect: CGRect
        var tag: CityOccupancy.Tag
    }

    private struct Span {
        var index: Int
        var x0: Int
        var x1: Int
        var y0: Int
        var y1: Int
    }

    let cell: CGFloat
    let originX: Int
    let originY: Int
    let width: Int
    let height: Int
    let footprints: [Footprint]
    /// Polygon blockers (the river banks), tested exactly.
    let polygons: [CityOccupancy.Polygon]
    let offsets: [Int]
    let indices: [Int]
    let large: [Int]

    func hit(_ point: CGPoint) -> HitMask {
        var mask = HitMask()
        for index in large {
            absorb(footprints[index], point: point, into: &mask)
            if mask.hard { return mask }
        }
        if let range = slot(at: point) {
            for position in range {
                absorb(footprints[indices[position]], point: point, into: &mask)
                if mask.hard { return mask }
            }
        }
        for polygon in polygons {
            let clearance = CityNavGraph.blockers[polygon.tag] ?? -1
            guard clearance >= 0, polygon.isWithin(clearance, of: point) else { continue }
            if polygon.tag == .river { mask.river = true }
            if polygon.tag == .avenue { mask.avenue = true }
        }
        return mask
    }

    /// Body returns false to stop. Footprints that overlap several cells of
    /// `box` may be visited once per cell; flags are idempotent.
    func visit(overlapping box: CGRect, _ body: (Footprint) -> Bool) {
        for index in large {
            if !body(footprints[index]) { return }
        }
        guard width > 0, height > 0 else { return }
        let x0 = max(0, Int(floor(box.minX / cell)) - originX)
        let x1 = min(width - 1, Int(floor(box.maxX / cell)) - originX)
        let y0 = max(0, Int(floor(box.minY / cell)) - originY)
        let y1 = min(height - 1, Int(floor(box.maxY / cell)) - originY)
        guard x0 <= x1, y0 <= y1 else { return }
        for y in y0...y1 {
            let row = y * width
            for x in x0...x1 {
                let slot = row + x
                var position = offsets[slot]
                let end = offsets[slot + 1]
                while position < end {
                    if !body(footprints[indices[position]]) { return }
                    position += 1
                }
            }
        }
    }

    private func slot(at point: CGPoint) -> Range<Int>? {
        guard width > 0, height > 0 else { return nil }
        let x = Int(floor(point.x / cell)) - originX
        let y = Int(floor(point.y / cell)) - originY
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        let slot = y * width + x
        return offsets[slot]..<offsets[slot + 1]
    }

    private func absorb(_ footprint: Footprint, point: CGPoint, into mask: inout HitMask) {
        let clearance = CityNavGraph.blockers[footprint.tag] ?? -1
        guard clearance >= 0 else { return }
        let expanded = footprint.rect.insetBy(dx: -clearance, dy: -clearance)
        guard expanded.contains(point) else { return }
        switch footprint.tag {
        case _ where CityNavGraph.hardTags.contains(footprint.tag):
            mask.hard = true
        case .road: mask.road = true
        case .avenue: mask.avenue = true
        case .intersection: mask.intersection = true
        case .river: mask.river = true
        default: break
        }
    }

    static func make(occupancy: CityOccupancy) -> OccupancyIndex {
        let cell: CGFloat = 4
        // Occupancy already separates reservations (camp clearing, forest
        // canopy) from the physical obstacles feet avoid; only buildings
        // grow by the dressing their voxel stamps paint past the walls.
        let polygons = occupancy.polygons.filter { CityNavGraph.blockers[$0.tag] != nil }
        var footprints = occupancy.footprints.map { footprint -> Footprint in
            let rect = footprint.rect
            if footprint.tag == .building {
                var front = rect
                front.size.height += CityNavGraph.buildingFrontDepth
                return Footprint(rect: front, tag: .building)
            }
            return Footprint(rect: rect, tag: footprint.tag)
        }
        for footprint in occupancy.footprints where footprint.tag == .building {
            footprints.append(Footprint(rect: CityNavGraph.buildingYard(footprint.rect), tag: .building))
        }
        var spans: [Span] = []
        spans.reserveCapacity(footprints.count)
        var large: [Int] = []
        var minX = Int.max
        var minY = Int.max
        var maxX = Int.min
        var maxY = Int.min
        for (index, footprint) in footprints.enumerated() {
            guard let clearance = CityNavGraph.blockers[footprint.tag] else { continue }
            let rect = footprint.rect.insetBy(dx: -clearance, dy: -clearance)
            guard rect.width > 0, rect.height > 0 else { continue }
            let x0 = Int(floor(rect.minX / cell))
            let x1 = Int(floor(rect.maxX / cell))
            let y0 = Int(floor(rect.minY / cell))
            let y1 = Int(floor(rect.maxY / cell))
            guard x1 >= x0, y1 >= y0 else { continue }
            if x1 - x0 > 240 || y1 - y0 > 240 {
                large.append(index)
                continue
            }
            spans.append(Span(index: index, x0: x0, x1: x1, y0: y0, y1: y1))
            minX = min(minX, x0)
            minY = min(minY, y0)
            maxX = max(maxX, x1)
            maxY = max(maxY, y1)
        }
        guard !spans.isEmpty, minX <= maxX, minY <= maxY else {
            return OccupancyIndex(
                cell: cell, originX: 0, originY: 0, width: 0, height: 0,
                footprints: footprints, polygons: polygons, offsets: [0], indices: [], large: large
            )
        }
        let originX = minX
        let originY = minY
        let width = maxX - minX + 1
        let height = maxY - minY + 1
        var counts = [Int](repeating: 0, count: width * height)
        for span in spans {
            for y in span.y0...span.y1 {
                let row = (y - originY) * width
                for x in span.x0...span.x1 {
                    counts[row + (x - originX)] += 1
                }
            }
        }
        var offsets = [Int](repeating: 0, count: width * height + 1)
        var running = 0
        for slot in 0..<counts.count {
            offsets[slot] = running
            running += counts[slot]
        }
        offsets[counts.count] = running
        var indices = [Int](repeating: 0, count: running)
        var cursor = offsets
        for span in spans {
            for y in span.y0...span.y1 {
                let row = (y - originY) * width
                for x in span.x0...span.x1 {
                    let slot = row + (x - originX)
                    indices[cursor[slot]] = span.index
                    cursor[slot] += 1
                }
            }
        }
        return OccupancyIndex(
            cell: cell, originX: originX, originY: originY, width: width, height: height,
            footprints: footprints, polygons: polygons, offsets: offsets, indices: indices, large: large
        )
    }
}

private struct NodeHash: Sendable {
    let cell: CGFloat
    let buckets: [Int: [Int]]

    func nearest(to point: CGPoint, nodes: [CityNavGraph.Node], kinds: Set<CityNavGraph.Kind>?) -> Int? {
        guard !nodes.isEmpty else { return nil }
        let originX = Int(floor(point.x / cell))
        let originY = Int(floor(point.y / cell))
        var best: Int?
        var bestDistance = CGFloat.greatestFiniteMagnitude
        var ring = 0
        while ring < 80 {
            if ring >= 2, bestDistance < CGFloat(ring - 1) * cell { break }
            let minDX = ring == 0 ? 0 : -ring
            for dx in minDX...ring {
                for dy in -ring...ring {
                    if ring > 0, max(abs(dx), abs(dy)) != ring { continue }
                    let key = (originX + dx) &* 73856093 ^ (originY + dy) &* 19349663
                    guard let bucket = buckets[key] else { continue }
                    for id in bucket {
                        if let kinds, !kinds.contains(nodes[id].kind) { continue }
                        let distance = hypot(nodes[id].x - point.x, nodes[id].y - point.y)
                        if distance < bestDistance - 0.000_01
                            || (abs(distance - bestDistance) <= 0.000_01 && (best == nil || id < best!)) {
                            bestDistance = distance
                            best = id
                        }
                    }
                }
            }
            ring += 1
        }
        if best != nil { return best }
        for node in nodes {
            if let kinds, !kinds.contains(node.kind) { continue }
            let distance = hypot(node.x - point.x, node.y - point.y)
            if distance < bestDistance - 0.000_01 || (best == nil || (abs(distance - bestDistance) <= 0.000_01 && node.id < best!)) {
                bestDistance = distance
                best = node.id
            }
        }
        return best
    }

    static func make(nodes: [CityNavGraph.Node]) -> NodeHash {
        let cell: CGFloat = 8
        var buckets: [Int: [Int]] = [:]
        for node in nodes {
            let key = Int(floor(node.x / cell)) &* 73856093 ^ Int(floor(node.y / cell)) &* 19349663
            buckets[key, default: []].append(node.id)
        }
        return NodeHash(cell: cell, buckets: buckets)
    }
}

private struct NavBuilt {
    var nodes: [CityNavGraph.Node]
    var neighbors: [[Int]]
    var index: OccupancyIndex
    var chasms: [CGRect]
    var crosswalkSegments: [(CGPoint, CGPoint)]
    var bridgeSegments: [(CGPoint, CGPoint)]
    var nodeHash: NodeHash
    var doorwayIDs: [String: Int]
    var landingIDs: [String: Int]
    var hubID: Int?
    var campSeats: [Int] = []
    var campLoops: [[Int]] = []
    var waterfront: [CityVoxelWaterfront.Stop: Int] = [:]
}

private final class NavGraphBuilder {
    struct Draft {
        var x: CGFloat
        var y: CGFloat
        var z: CGFloat
        var kind: CityNavGraph.Kind
        var plotID: String?
    }

    struct Link {
        var a: Int
        var b: Int
        var kind: LinkKind
    }

    enum LinkKind {
        case strict, crosswalk, bridge, waterfront
    }

    struct PlotBox {
        var id: String
        var rect: CGRect
        var civic: Bool
    }

    let scape: CityScape
    let groundBounds: CGRect
    let index: OccupancyIndex
    let campgrounds: [CitySceneStaticPaths.Campground]
    let plots: [PlotBox]
    let plotBuckets: [Int: [Int]]
    let chasms: [CGRect]
    let deck: CGRect
    let deckLanding: CGRect
    let intersections: [CGPoint]
    let intersectionBuckets: [Int: [Int]]
    /// Paint centre lines, bucketed for crossing tests.
    let roadSegments: [TaggedSegment]
    let roadBuckets: [Int: [Int]]
    let roadCell: CGFloat = 6

    var nodes: [Draft] = []
    var links: [Link] = []
    var campSeats: [Int] = []
    var campLoops: [[Int]] = []
    var waterfront: [CityVoxelWaterfront.Stop: Int] = [:]
    var linkKeys = Set<UInt64>()
    var buckets: [Int: [Int]] = [:]
    var adjacency: [[Int]] = []
    var adjacencyNodeCount = -1
    var adjacencyLinkCount = -1
    let hashCell: CGFloat = 4
    let maxLink: CGFloat = 16

    init(scape: CityScape, occupancy: CityOccupancy, groundBounds: CGRect,
         campgrounds: [CitySceneStaticPaths.Campground]) {
        self.scape = scape
        self.groundBounds = groundBounds.insetBy(dx: -1, dy: -1)
        self.campgrounds = campgrounds
        self.index = OccupancyIndex.make(occupancy: occupancy)
        let plots = scape.plots.map {
            PlotBox(id: $0.id, rect: CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.d), civic: $0.isCivic)
        }
        self.plots = plots
        let plotCell: CGFloat = 8
        var plotBuckets: [Int: [Int]] = [:]
        for (index, plot) in plots.enumerated() {
            let x0 = Int(floor(plot.rect.minX / plotCell))
            let x1 = Int(floor(plot.rect.maxX / plotCell))
            let y0 = Int(floor(plot.rect.minY / plotCell))
            let y1 = Int(floor(plot.rect.maxY / plotCell))
            guard x1 >= x0, y1 >= y0, x1 - x0 < 80, y1 - y0 < 80 else { continue }
            for y in y0...y1 {
                for x in x0...x1 {
                    plotBuckets[Self.cellKey(x, y), default: []].append(index)
                }
            }
        }
        self.plotBuckets = plotBuckets
        self.chasms = scape.plots.filter(\.isCivic).map {
            CGRect(x: $0.x - 4.5, y: $0.y - 4.5, width: $0.w + 9, height: $0.d + 9).insetBy(dx: -0.25, dy: -0.25)
        }
        self.deck = scape.bridgeDeck
        self.deckLanding = CityBridge.gradeBounds.insetBy(dx: -0.7, dy: -0.7)
        let intersections = Self.intersectionPoints(scape: scape)
        self.intersections = intersections
        let intersectionCell: CGFloat = 4
        var intersectionBuckets: [Int: [Int]] = [:]
        for (index, point) in intersections.enumerated() {
            let key = Self.cellKey(
                Int(floor(point.x / intersectionCell)),
                Int(floor(point.y / intersectionCell))
            )
            intersectionBuckets[key, default: []].append(index)
        }
        self.intersectionBuckets = intersectionBuckets
        let roadSegments = Self.taggedSegments(scape: scape)
        self.roadSegments = roadSegments
        var roadBuckets: [Int: [Int]] = [:]
        for (index, segment) in roadSegments.enumerated() {
            let x0 = Int(floor((min(segment.a.x, segment.b.x) - segment.half) / roadCell))
            let x1 = Int(floor((max(segment.a.x, segment.b.x) + segment.half) / roadCell))
            let y0 = Int(floor((min(segment.a.y, segment.b.y) - segment.half) / roadCell))
            let y1 = Int(floor((max(segment.a.y, segment.b.y) + segment.half) / roadCell))
            guard x1 >= x0, y1 >= y0, x1 - x0 < 200, y1 - y0 < 200 else { continue }
            for y in y0...y1 {
                for x in x0...x1 {
                    roadBuckets[Self.cellKey(x, y), default: []].append(index)
                }
            }
        }
        self.roadBuckets = roadBuckets
    }

    static func cellKey(_ x: Int, _ y: Int) -> Int {
        x &* 73856093 ^ y &* 19349663
    }

    func build() -> NavBuilt {
        nodes.reserveCapacity(4096)
        links.reserveCapacity(8192)
        layStreets()
        layCrosswalks()
        layBridge()
        layParking()
        joinLooseEnds(radius: 8)
        let hub = chooseHub()
        layAprons()
        layEntryAprons()
        linkAprons()
        layParks()
        linkParks()
        layDoorways()
        linkDoorways()
        layLandings()
        linkLandings()
        joinLooseEnds(radius: 7)
        if let hub {
            attachToHub(hub)
            layCampgrounds(hub: hub)
            layWaterfront(hub: hub)
        }
        return compact(hub: hub)
    }

    private func layWaterfront(hub: Int) {
        let city = component(of: hub)
        var laid: [(CGPoint, Int)] = []
        for path in CityVoxelWaterfront.walkingPaths {
            var previous: Int?
            for stop in path {
                let point = stop.point
                let hit = index.hit(point)
                guard groundBounds.contains(point), !containsChasm(point), !hit.hard,
                      !hit.road, !hit.avenue, !hit.intersection,
                      !hit.river || CityVoxelWaterfront.walkingSurface(at: point) != nil else { break }
                let id: Int
                if let existing = laid.first(where: { $0.0 == point }) {
                    id = existing.1
                } else {
                    id = addNode(point, kind: .waterfront, z: stop.z, plotID: nil, merge: false)
                    laid.append((point, id))
                }
                if let previous {
                    let a = CGPoint(x: nodes[previous].x, y: nodes[previous].y)
                    let exact = segmentHit(a, point)
                    guard !exact.hard, !exact.road, !exact.avenue, !exact.intersection,
                          !segmentHitsChasm(a, point), confirm(a, point, kind: .waterfront) else { break }
                    if linkKeys.insert(pairKey(previous, id)).inserted {
                        links.append(Link(a: previous, b: id, kind: .waterfront))
                    }
                }
                if let role = stop.stop { waterfront[role] = id }
                previous = id
            }
        }
        guard let entrance = waterfront[.entrance] else { return }
        var connected = [Bool](repeating: false, count: nodes.count)
        for id in city { connected[id] = true }
        if !linkNearby(entrance, radius: 16, kinds: [.sidewalk, .apron, .park], limit: 12, required: connected) {
            let node = nodes[entrance]
            connectFootpath([entrance], to: Set(city), center: CGPoint(x: node.x, y: node.y))
        }
    }

    /// Graft a checked footpath onto the city graph; keep the search grid
    /// temporary so city-wide A* never has to visit the rest of the woodland.
    func layCampgrounds(hub: Int) {
        guard !campgrounds.isEmpty else { return }
        let city = Set(component(of: hub))
        for camp in campgrounds {
            var seats: [Int] = []
            for ring in [1.6, 2.75] as [CGFloat] {
                for degrees in [14, 76, 110, 156, 198, 240, 284, 332] {
                    let angle = CGFloat(degrees) * .pi / 180
                    let p = CGPoint(x: camp.center.x + cos(angle) * ring, y: camp.center.y + sin(angle) * ring)
                    guard let placed = accept(p), placed.kind == .sidewalk else { continue }
                    seats.append(addNode(p, kind: .park, z: placed.z, plotID: nil))
                }
            }
            guard !seats.isEmpty else { continue }
            // Connect neighboring seats plus the open grass between tents.
            // This makes seating on either side of the fire accessible from
            // the one path into camp without walking over the fire itself.
            var clearing = seats
            for y in -3...3 {
                for x in -3...3 where x * x + y * y <= 10 {
                    let p = CGPoint(x: camp.center.x + CGFloat(x), y: camp.center.y + CGFloat(y))
                    guard let placed = accept(p), placed.kind == .sidewalk else { continue }
                    clearing.append(addNode(p, kind: .sidewalk, z: placed.z, plotID: nil))
                }
            }
            for (index, a) in clearing.enumerated() {
                for b in clearing.prefix(index) where dist2(a, b) <= 2.6 {
                    _ = tryConnect(a, b)
                }
            }
            var seatingComponent = Set<Int>()
            for seat in seats where !seatingComponent.contains(seat) {
                seatingComponent.formUnion(component(of: seat))
            }
            connectFootpath(clearing.filter(seatingComponent.contains), to: city, center: camp.center)
            let loop = layCampLoop(around: camp.center, clearing: clearing)
            let connected = Set(component(of: hub))
            campSeats.append(contentsOf: seats.lazy.filter(connected.contains).prefix(9))
            let keptLoop = loop.filter(connected.contains)
            if keptLoop.count >= 6 { campLoops.append(keptLoop) }
        }
    }

    /// A jogging ring just inside the clearing edge, outside every tent's
    /// guy ropes. Each surviving station links to its ring neighbours and to
    /// the clearing grid, so the loop shares the camp's one checked path in.
    func layCampLoop(around center: CGPoint, clearing: [Int]) -> [Int] {
        var loop: [Int] = []
        for step in 0..<Self.campLoopStations {
            let angle = CGFloat(step) * 2 * .pi / CGFloat(Self.campLoopStations)
            let p = CGPoint(x: center.x + cos(angle) * Self.campLoopRadius, y: center.y + sin(angle) * Self.campLoopRadius)
            guard let placed = accept(p), placed.kind == .sidewalk else { continue }
            loop.append(addNode(p, kind: .sidewalk, z: placed.z, plotID: nil, merge: false))
        }
        guard loop.count > 2 else { return loop }
        for (a, b) in zip(loop, loop.dropFirst() + loop.prefix(1)) where !tryConnect(a, b) {
            _ = bend(a, b)
        }
        for station in loop {
            let nearest = clearing.sorted { dist2(station, $0) == dist2(station, $1) ? $0 < $1 : dist2(station, $0) < dist2(station, $1) }
            for node in nearest.prefix(3) where dist2(station, node) <= 2.6 * 2.6 {
                if tryConnect(station, node) { break }
            }
        }
        return loop
    }

    static let campLoopStations = 16
    static let campLoopRadius: CGFloat = 4.4

    private func connectFootpath(_ roots: [Int], to city: Set<Int>, center: CGPoint) {
        // The finer spacing fits the gaps between spruce trunks. A route
        // follows only the chosen cells, not the whole search neighborhood.
        let stepSize: CGFloat = 0.75
        let left = Int(floor((groundBounds.minX - center.x) / stepSize))
        let top = Int(floor((groundBounds.minY - center.y) / stepSize))
        let width = Int(ceil((groundBounds.maxX - center.x) / stepSize)) - left + 1
        let height = Int(ceil((groundBounds.maxY - center.y) / stepSize)) - top + 1
        var parents = [Int](repeating: -1, count: width * height)
        var queue: [Int] = []

        func point(_ cell: Int) -> CGPoint {
            CGPoint(x: center.x + CGFloat(left + cell % width) * stepSize,
                    y: center.y + CGFloat(top + cell / width) * stepSize)
        }
        func walkable(_ point: CGPoint) -> Bool {
            guard let kind = accept(point)?.kind else { return false }
            return kind == .sidewalk || kind == .apron
        }
        for root in roots {
            let node = nodes[root]
            let p = CGPoint(x: node.x, y: node.y)
            let col = Int(((p.x - center.x) / stepSize).rounded()) - left
            let row = Int(((p.y - center.y) / stepSize).rounded()) - top
            for y in max(0, row - 1)...min(height - 1, row + 1) {
                for x in max(0, col - 1)...min(width - 1, col + 1) {
                    let cell = y * width + x
                    guard parents[cell] == -1 else { continue }
                    let candidate = point(cell)
                    guard walkable(candidate), linkKind(p, candidate) == .strict else { continue }
                    parents[cell] = -root - 2
                    queue.append(cell)
                }
            }
        }

        let steps = [(-1, 0), (0, -1), (1, 0), (0, 1), (-1, -1), (1, -1), (-1, 1), (1, 1)]
        var cursor = 0
        while cursor < queue.count {
            let cell = queue[cursor]
            let p = point(cell)
            cursor += 1
            for goal in nearestExistingList(p, radius: 5) where city.contains(goal) {
                let node = nodes[goal]
                let target = CGPoint(x: node.x, y: node.y)
                guard linkKind(p, target) != nil else { continue }
                var trail = [cell]
                while let last = trail.last, parents[last] >= 0 {
                    trail.append(parents[last])
                }
                guard let source = trail.last else { return }
                // Every hop was checked during the search; each still goes
                // through `tryConnect`, and a refused hop abandons the trail
                // (the orphaned stations drop out at compaction).
                var previous = -parents[source] - 2
                for step in trail.reversed() {
                    let point = point(step)
                    let from = nodes[previous]
                    if hypot(from.x - point.x, from.y - point.y) < 0.000_1 { continue }
                    guard let placed = accept(point) else { return }
                    let node = addNode(point, kind: placed.kind, z: placed.z, plotID: placed.plotID, merge: false)
                    guard tryConnect(previous, node) else { return }
                    previous = node
                }
                _ = tryConnect(previous, goal)
                return
            }
            let col = cell % width, row = cell / width
            for (dx, dy) in steps {
                let x = col + dx, y = row + dy
                guard x >= 0, x < width, y >= 0, y < height else { continue }
                let next = y * width + x
                guard parents[next] == -1 else { continue }
                let target = point(next)
                guard walkable(target), linkKind(p, target) == .strict else { continue }
                parents[next] = cell
                queue.append(next)
            }
        }
    }

    // MARK: - Streets

    func layStreets() {
        var tagged: [(points: [(CGFloat, CGFloat)], half: CGFloat)] = []
        for (index, street) in scape.localStreets.enumerated() {
            tagged.append((street, scape.localStreetHalfWidth(index)))
        }
        // Country walkers follow the verge; there is no painted sidewalk.
        tagged.append((CityBridge.approach, CityBridge.halfWidth))
        for road in scape.arterials {
            tagged.append((road.points, road.halfWidth))
        }
        for street in tagged where street.points.count > 1 {
            for side: CGFloat in [-1, 1] {
                laySide(street.points, half: street.half, side: side)
            }
        }
    }

    func laySide(_ points: [(CGFloat, CGFloat)], half: CGFloat, side: CGFloat) {
        // Lamps sit near the curb. Walk along the outer part of a full
        // sidewalk, then turn in toward a zebra's curb landing as needed.
        let verge = half >= 1.5 ? CityRoadNetwork.sidewalkWidth(forHalf: half) - 0.16
                               : CityRoadNetwork.landingOffset
        let offset = half + verge
        var samples: [(CGPoint, CGPoint, CGPoint)] = []
        for (start, end) in zip(points, points.dropFirst()) {
            let startPoint = CGPoint(x: start.0, y: start.1)
            let endPoint = CGPoint(x: end.0, y: end.1)
            let delta = CGPoint(x: endPoint.x - startPoint.x, y: endPoint.y - startPoint.y)
            let length = hypot(delta.x, delta.y)
            guard length > 0.05 else { continue }
            let tangent = CGPoint(x: delta.x / length, y: delta.y / length)
            let normal = CGPoint(x: -tangent.y * side, y: tangent.x * side)
            let spacing: CGFloat = half > 1 ? 4.2 : 4.8
            var distance: CGFloat = 0
            while distance <= length {
                let base = CGPoint(
                    x: startPoint.x + tangent.x * distance + normal.x * offset,
                    y: startPoint.y + tangent.y * distance + normal.y * offset
                )
                samples.append((base, tangent, normal))
                if distance == length { break }
                distance = min(length, distance + spacing)
            }
        }
        var previous: Int?
        for sample in samples {
            guard let id = place(sample.0, tangent: sample.1, normal: sample.2) else { continue }
            if let previous {
                connect(previous, id)
            }
            previous = id
        }
    }

    func place(_ point: CGPoint, tangent: CGPoint, normal: CGPoint) -> Int? {
        let shifts: [CGPoint] = [
            .zero,
            CGPoint(x: tangent.x * 0.55, y: tangent.y * 0.55),
            CGPoint(x: -tangent.x * 0.55, y: -tangent.y * 0.55),
            CGPoint(x: tangent.x * 1.05, y: tangent.y * 1.05),
            CGPoint(x: -tangent.x * 1.05, y: -tangent.y * 1.05),
            CGPoint(x: normal.x * 0.4, y: normal.y * 0.4),
            CGPoint(x: normal.x * 0.75, y: normal.y * 0.75),
            CGPoint(x: tangent.x * 0.6 + normal.x * 0.45, y: tangent.y * 0.6 + normal.y * 0.45),
            CGPoint(x: -tangent.x * 0.6 + normal.x * 0.45, y: -tangent.y * 0.6 + normal.y * 0.45),
        ]
        for shift in shifts {
            let candidate = CGPoint(x: point.x + shift.x, y: point.y + shift.y)
            if let placed = accept(candidate) {
                return addNode(candidate, kind: placed.kind, z: placed.z, plotID: placed.plotID)
            }
        }
        return nil
    }

    func layCrosswalks() {
        layPaintedCrosswalks()
        layConnectorCrossings()
        let segments = Self.taggedSegments(scape: scape, includeArterials: false)
        guard !segments.isEmpty else { return }
        let cell: CGFloat = 6
        func hash(_ x: Int, _ y: Int) -> Int { x &* 73856093 ^ y &* 19349663 }
        var buckets: [Int: [Int]] = [:]
        for (index, segment) in segments.enumerated() {
            let minX = min(segment.a.x, segment.b.x) - 0.5
            let maxX = max(segment.a.x, segment.b.x) + 0.5
            let minY = min(segment.a.y, segment.b.y) - 0.5
            let maxY = max(segment.a.y, segment.b.y) + 0.5
            let x0 = Int(floor(minX / cell))
            let x1 = Int(floor(maxX / cell))
            let y0 = Int(floor(minY / cell))
            let y1 = Int(floor(maxY / cell))
            guard x1 >= x0, y1 >= y0, x1 - x0 < 200, y1 - y0 < 200 else { continue }
            for x in x0...x1 {
                for y in y0...y1 {
                    buckets[hash(x, y), default: []].append(index)
                }
            }
        }
        var seen = Set<Int>()
        for raw in intersections {
            let qx = Int((raw.x * 5).rounded())
            let qy = Int((raw.y * 5).rounded())
            guard seen.insert(qx &* 73856093 ^ qy &* 19349663).inserted else { continue }
            let ix = Int(floor(raw.x / cell))
            let iy = Int(floor(raw.y / cell))
            var matched: [Int] = []
            var used = Set<Int>()
            for dx in -1...1 {
                for dy in -1...1 {
                    guard let bucket = buckets[hash(ix + dx, iy + dy)] else { continue }
                    for index in bucket where used.insert(index).inserted {
                        if distanceSquared(raw, segments[index].a, segments[index].b) < 0.35 * 0.35 {
                            matched.append(index)
                        }
                    }
                }
            }
            // A single segment endpoint is a bend or a dead end, not a crossing.
            guard matched.count >= 2 else { continue }
            for index in matched {
                let segment = segments[index]
                let delta = CGPoint(x: segment.b.x - segment.a.x, y: segment.b.y - segment.a.y)
                let length = hypot(delta.x, delta.y)
                guard length > 0.05 else { continue }
                let tangent = CGPoint(x: delta.x / length, y: delta.y / length)
                let normal = CGPoint(x: -tangent.y, y: tangent.x)
                let offset = segment.half + 0.33
                let left = CGPoint(x: raw.x + normal.x * offset, y: raw.y + normal.y * offset)
                let right = CGPoint(x: raw.x - normal.x * offset, y: raw.y - normal.y * offset)
                guard let leftID = place(left, tangent: tangent, normal: normal),
                      let rightID = place(right, tangent: tangent, normal: CGPoint(x: -normal.x, y: -normal.y))
                else { continue }
                _ = tryConnect(leftID, rightID)
            }
        }
    }

    /// Short connectors interrupt the adjoining boulevard sidewalk, but
    /// are too narrow for zebras. Carry the sidewalk across their mouths
    /// rather than forcing a detour around the next whole block.
    func layConnectorCrossings() {
        let kinds: Set<CityNavGraph.Kind> = [.sidewalk, .apron, .crosswalk]
        let offset = CityRoadNetwork.landingOffset
        for junction in scape.roadNetwork.intersections {
            let reachX = junction.verticalHalf + offset
            let reachY = junction.horizontalHalf + offset
            for side: CGFloat in [-1, 1] {
                if junction.verticalHalf < CityRoadNetwork.crosswalkMinimumHalfWidth {
                    let y = junction.point.y + side * reachY
                    connectCorners(CGPoint(x: junction.point.x - reachX, y: y),
                                   CGPoint(x: junction.point.x + reachX, y: y))
                }
                if junction.horizontalHalf < CityRoadNetwork.crosswalkMinimumHalfWidth {
                    let x = junction.point.x + side * reachX
                    connectCorners(CGPoint(x: x, y: junction.point.y - reachY),
                                   CGPoint(x: x, y: junction.point.y + reachY))
                }
            }
        }

        func connectCorners(_ a: CGPoint, _ b: CGPoint) {
            guard let left = accept(a), let right = accept(b) else { return }
            let leftID = addNode(a, kind: left.kind, z: left.z, plotID: left.plotID)
            let rightID = addNode(b, kind: right.kind, z: right.z, plotID: right.plotID)
            guard tryConnect(leftID, rightID) else { return }
            _ = linkNearby(leftID, radius: 7, kinds: kinds, limit: 6)
            _ = linkNearby(rightID, radius: 7, kinds: kinds, limit: 6)
        }
    }

    /// Every zebra the ground painter draws is a walkable crossing: link
    /// its two sidewalk landings.
    func layPaintedCrosswalks() {
        let sidewalkKinds: Set<CityNavGraph.Kind> = [.sidewalk, .apron, .crosswalk]
        for crosswalk in scape.roadNetwork.crosswalks {
            let (left, right) = crosswalk.landings
            let tangent = crosswalk.crossesHorizontal ? CGPoint(x: 1, y: 0) : CGPoint(x: 0, y: 1)
            func landing(_ point: CGPoint) -> Int? {
                for shift: CGFloat in [0, 0.3, -0.3] {
                    let candidate = CGPoint(x: point.x + tangent.x * shift, y: point.y + tangent.y * shift)
                    if let placed = accept(candidate) {
                        return addNode(candidate, kind: placed.kind, z: placed.z, plotID: placed.plotID)
                    }
                }
                return nil
            }
            guard let leftID = landing(left), let rightID = landing(right) else { continue }
            // Unlike an inferred street crossing, the actual zebra already
            // establishes where asphalt may be crossed. Still check every
            // obstacle along the exact walking link.
            guard addLink(leftID, rightID, crosswalk: true) else { continue }
            _ = linkNearby(leftID, radius: 9, kinds: sidewalkKinds, limit: 8)
            _ = linkNearby(rightID, radius: 9, kinds: sidewalkKinds, limit: 8)
        }
    }

    func layBridge() {
        for side: CGFloat in [-1, 1] {
            let x = deck.midX + side * (deck.width / 2 - CityBridge.walkwayWidth / 2)
            let grade = CityBridge.gradeBounds
            let crown = CityBridge.crownY
            let stations = [grade.minY, deck.minY, (deck.minY + crown) / 2, crown,
                            (crown + deck.maxY) / 2, deck.maxY, grade.maxY]
            let ids = stations.map { y in
                let point = CGPoint(x: x, y: y)
                return addNode(point, kind: .bridge, z: CityBridge.shared.surfaceZ(at: point), plotID: nil, merge: false)
            }
            for (a, b) in zip(ids, ids.dropFirst()) { _ = tryConnect(a, b) }
            for (id, end) in [(ids[0], grade.minY - 0.25), (ids[stations.count - 1], grade.maxY + 0.25)] {
                let verge = CGPoint(x: deck.midX + side * (deck.width / 2 + 0.4), y: end)
                guard let placed = accept(verge) else { continue }
                let landing = addNode(verge, kind: placed.kind, z: placed.z, plotID: nil)
                _ = tryConnect(id, landing)
                _ = linkNearby(landing, radius: 10, kinds: [.sidewalk, .crosswalk], limit: 4)
            }
        }
    }

    func layParking() {
        for lot in scape.parkingLots {
            // Cars are hard blockers in the stall rows. The central aisle
            // provides a clear dropoff at walking distance from every berth.
            let exit = lot.sidewalkAccess
            guard let placed = accept(exit) else { continue }
            let sidewalk = addNode(exit, kind: placed.kind, z: placed.z, plotID: nil)
            _ = linkNearby(sidewalk, radius: 8, kinds: [.sidewalk, .crosswalk], limit: 4)
            let entrance = addNode(lot.aisleEntrance, kind: .apron, z: 0, plotID: nil)
            _ = tryConnect(sidewalk, entrance)
            var previous = entrance
            for x in stride(from: lot.aisleEntrance.x + 1.2, through: lot.aisleRect.maxX - 0.5, by: 2.2) {
                let point = CGPoint(x: x, y: lot.aisleRect.midY)
                guard accept(point) != nil else { continue }
                let id = addNode(point, kind: .apron, z: 0, plotID: nil)
                _ = tryConnect(previous, id)
                previous = id
            }
        }
    }

    func layEntryAprons() {
        for plot in plots where !plot.civic {
            guard let path = scape.entryPath(for: plot.id), path.count > 1, let curb = path.last else { continue }
            let road = path[path.count - 2]
            let distance = hypot(curb.0 - road.0, curb.1 - road.1)
            let nx = (curb.0 - road.0) / distance, ny = (curb.1 - road.1) / distance
            let curbPoint = CGPoint(x: curb.0, y: curb.1)
            let plotSide = nx > 0 ? plot.rect.minX : nx < 0 ? -plot.rect.maxX
                : ny > 0 ? plot.rect.minY : -plot.rect.maxY
            let setback = plotSide - (curb.0 * nx + curb.1 * ny) + 0.7
            for offset: CGFloat in [0, -2, 2, -4, 4] {
                let base = CGPoint(x: curbPoint.x - ny * offset, y: curbPoint.y + nx * offset)
                let landing = CGPoint(x: base.x + nx * CityRoadNetwork.landingOffset,
                                      y: base.y + ny * CityRoadNetwork.landingOffset)
                let apron = CGPoint(x: base.x + nx * setback, y: base.y + ny * setback)
                guard let street = accept(landing), let platform = accept(apron),
                      platform.plotID == plot.id, classify(landing, apron) != nil else { continue }
                let sidewalk = addNode(landing, kind: street.kind, z: street.z, plotID: street.plotID)
                let step = addNode(apron, kind: platform.kind, z: platform.z, plotID: plot.id)
                _ = tryConnect(sidewalk, step)
                _ = linkNearby(sidewalk, radius: 9, kinds: [.sidewalk, .crosswalk], limit: 8)
                _ = linkNearby(step, radius: 8, kinds: [.apron], limit: 6)
                break
            }
        }
    }

    // MARK: - Plots, parks, landings

    func layAprons() {
        for plot in scape.plots where !plot.isCivic {
            let rect = CGRect(x: plot.x + 0.7, y: plot.y + 0.7, width: plot.w - 1.4, height: plot.d - 1.4)
            guard rect.width > 2, rect.height > 2 else { continue }
            let perimeter = 2 * (rect.width + rect.height)
            let steps = max(4, Int(perimeter / 6))
            var ring: [Int] = []
            for step in 0..<steps {
                let distance = perimeter * CGFloat(step) / CGFloat(steps)
                guard let point = pointOnRect(rect, distance: distance) else { continue }
                guard accept(point) != nil else { continue }
                ring.append(addNode(point, kind: .apron, z: CityScale.plotSlabHeight, plotID: plot.id))
            }
            for (a, b) in zip(ring, ring.dropFirst()) {
                connect(a, b)
            }
            if let first = ring.first, let last = ring.last, ring.count > 2 {
                connect(last, first)
            }
        }
    }

    func layParks() {
        // Loiterers ring the fountain basin; `addPark` drops any spot the
        // fountain or balloon cart footprint claims.
        for plaza in scape.plazas {
            let plotID = plazaPlot(near: CGPoint(x: plaza.x, y: plaza.y))
            for step in 0..<16 {
                let angle = CGFloat(step) * .pi / 8
                let radius: CGFloat = step.isMultiple(of: 2) ? 2.2 : 2.6
                addPark(CGPoint(x: plaza.x + cos(angle) * radius, y: plaza.y + sin(angle) * radius), plotID: plotID)
            }
        }
        // Onlookers ring each leisure activity on a cleared perimeter, the
        // way loiterers ring the fountain; the footprint itself blocks feet.
        var rings: [[Int]] = []
        for footprint in index.footprints where footprint.tag == .activity {
            let center = CGPoint(x: footprint.rect.midX, y: footprint.rect.midY)
            let plotID = plazaPlot(near: center)
            let reach = (CityNavGraph.blockers[.activity] ?? 0) + 0.45
            let ring = footprint.rect.insetBy(dx: -reach, dy: -reach)
            let perimeter = 2 * (ring.width + ring.height)
            let steps = max(8, Int(perimeter / 1.3))
            var stations: [Int] = []
            for step in 0..<steps {
                guard let point = pointOnRect(ring, distance: perimeter * CGFloat(step) / CGFloat(steps)),
                      let id = addPark(point, plotID: plotID) else { continue }
                if stations.last != id { stations.append(id) }
            }
            rings.append(stations)
        }
        let parks = nodes.indices.filter { nodes[$0].kind == .park }
        for (a, b) in zip(parks, parks.dropFirst()) where hypot(nodes[a].x - nodes[b].x, nodes[a].y - nodes[b].y) < 2.4 {
            _ = tryConnect(a, b)
        }
        for stations in rings where stations.count > 2 {
            if let first = stations.first, let last = stations.last, dist2(first, last) < 2.4 * 2.4 {
                _ = tryConnect(last, first)
            }
        }
    }

    @discardableResult
    func addPark(_ point: CGPoint, plotID: String?) -> Int? {
        guard let placed = accept(point), placed.kind != .bridge else { return nil }
        return addNode(point, kind: .park, z: placed.z, plotID: plotID ?? placed.plotID)
    }

    func layDoorways() {
        for plot in scape.plots where !plot.isCivic {
            guard let point = doorwayPoint(for: plot) else { continue }
            _ = addNode(point, kind: .doorway, z: CityScale.plotSlabHeight, plotID: plot.id)
        }
    }

    func doorwayPoint(for plot: CityPlot) -> CGPoint? {
        let slab = CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d)
        let inner = slab.insetBy(dx: 0.4, dy: 0.4)
        var candidates: [CGPoint] = []
        if let building = plot.buildings.max(by: { lhs, rhs in
            let left = lhs.bw * lhs.bd
            let right = rhs.bw * rhs.bd
            if left != right { return left < right }
            if lhs.h != rhs.h { return lhs.h < rhs.h }
            return lhs.ox > rhs.ox
        }) {
            let rect = CGRect(
                x: plot.x + building.ox,
                y: plot.y + building.oy,
                width: building.bw,
                height: building.bd
            )
            let faces: [(CGPoint, CGPoint)] = [
                (CGPoint(x: 0, y: 1), CGPoint(x: rect.midX, y: rect.maxY)),
                (CGPoint(x: 1, y: 0), CGPoint(x: rect.maxX, y: rect.midY)),
                (CGPoint(x: -1, y: 0), CGPoint(x: rect.minX, y: rect.midY)),
                (CGPoint(x: 0, y: -1), CGPoint(x: rect.midX, y: rect.minY)),
            ]
            for (direction, origin) in faces {
                let tangent = CGPoint(x: -direction.y, y: direction.x)
                for along in [CGFloat(0), -0.9, 0.9, -1.8, 1.8] {
                    for distance in [CGFloat(0.48), 0.85, 1.2] {
                        candidates.append(CGPoint(
                            x: origin.x + direction.x * distance + tangent.x * along,
                            y: origin.y + direction.y * distance + tangent.y * along
                        ))
                    }
                }
            }
        }
        candidates.append(CGPoint(x: slab.midX, y: slab.maxY - 0.85))
        candidates.append(CGPoint(x: slab.maxX - 0.85, y: slab.midY))
        candidates.append(CGPoint(x: slab.minX + 0.85, y: slab.midY))
        candidates.append(CGPoint(x: slab.midX, y: slab.minY + 0.85))
        for candidate in candidates where inner.contains(candidate) && accept(candidate) != nil {
            return candidate
        }
        return nil
    }

    func layLandings() {
        guard let gate = scape.worksGate else { return }
        let civics = scape.plots.filter(\.isCivic).sorted { $0.id < $1.id }
        for (index, plot) in civics.enumerated() {
            let seed = CGPoint(
                x: gate.x - 1.6 - CGFloat(index % 3) * 0.8,
                y: gate.y - 1.4 - CGFloat(index / 3) * 0.9
            )
            guard let point = spiral(around: seed, limit: 18) else { continue }
            _ = addNode(point, kind: .islandLanding, z: 0, plotID: plot.id)
        }
    }

    // MARK: - Hub and connectivity

    func chooseHub() -> Int? {
        let components = componentLists()
        guard let largest = components.max(by: { $0.count < $1.count }) else { return nil }
        let anchors = CityVehicleSystem.queueAnchors(count: 4)
        let east = CGPoint(x: deck.maxX + CityRoadNetwork.landingOffset, y: CityBridge.join.y)
        var best: Int?
        var bestScore = CGFloat.greatestFiniteMagnitude
        for id in largest {
            let kind = nodes[id].kind
            guard kind == .sidewalk || kind == .bridge || kind == .crosswalk else { continue }
            let point = CGPoint(x: nodes[id].x, y: nodes[id].y)
            var score = hypot(point.x - east.x, point.y - east.y)
            if let nearestAnchor = anchors.map({ hypot($0.x - point.x, $0.y - point.y) }).min() {
                score = min(score, nearestAnchor + 0.4)
            }
            if score < bestScore || (abs(score - bestScore) < 0.001 && (best == nil || id < best!)) {
                bestScore = score
                best = id
            }
        }
        if let best {
            nodes[best].kind = .transit
            return best
        }
        return nil
    }

    /// One new link from each dead-end, skipping neighbors that are already joined.
    func joinLooseEnds(radius: CGFloat) {
        let degree = degrees()
        for index in nodes.indices where degree[index] <= 1 {
            _ = linkNearby(index, radius: radius, kinds: nil, limit: 4)
        }
    }

    func linkAprons() {
        var byPlot: [String: [Int]] = [:]
        for id in nodes.indices where nodes[id].kind == .apron {
            if let plotID = nodes[id].plotID {
                byPlot[plotID, default: []].append(id)
            }
        }
        let streetKinds: Set<CityNavGraph.Kind> = [.sidewalk, .crosswalk, .bridge, .transit]
        for plot in plots where !plot.civic {
            guard let apronIDs = byPlot[plot.id], !apronIDs.isEmpty else { continue }
            var pairs: [(CGFloat, Int, Int)] = []
            for apron in apronIDs {
                for other in nearbyIDs(apron, radius: 10) where streetKinds.contains(nodes[other].kind) {
                    pairs.append((dist2(apron, other), apron, other))
                }
            }
            pairs.sort { lhs, rhs in
                if lhs.0 != rhs.0 { return lhs.0 < rhs.0 }
                if lhs.1 != rhs.1 { return lhs.1 < rhs.1 }
                return lhs.2 < rhs.2
            }
            var linked = false
            var tried = 0
            for pair in pairs {
                if tried >= 6 { break }
                if linkKeys.contains(pairKey(pair.1, pair.2)) { continue }
                tried += 1
                if tryConnect(pair.1, pair.2) || bend(pair.1, pair.2) {
                    linked = true
                    break
                }
            }
            if !linked, let apron = apronIDs.first {
                spur(from: apron)
            }
        }
    }

    func linkParks() {
        let kinds: Set<CityNavGraph.Kind> = [.sidewalk, .crosswalk, .bridge, .transit, .apron, .park]
        for id in nodes.indices where nodes[id].kind == .park {
            if linkNearby(id, radius: 16, kinds: kinds, limit: 4) { continue }
            spur(from: id)
        }
    }

    func linkDoorways() {
        var aprons: [String: [Int]] = [:]
        for id in nodes.indices where nodes[id].kind == .apron {
            if let plotID = nodes[id].plotID {
                aprons[plotID, default: []].append(id)
            }
        }
        let streets: Set<CityNavGraph.Kind> = [.sidewalk, .crosswalk, .bridge, .transit, .apron]
        for id in nodes.indices where nodes[id].kind == .doorway {
            if let plotID = nodes[id].plotID, linkCandidates(id, candidates: aprons[plotID] ?? [], limit: 4) {
                continue
            }
            if linkNearby(id, radius: 14, kinds: streets, limit: 4) { continue }
            spur(from: id)
        }
    }

    func linkLandings() {
        let kinds: Set<CityNavGraph.Kind> = [.sidewalk, .crosswalk, .bridge, .transit, .apron]
        for id in nodes.indices where nodes[id].kind == .islandLanding {
            if linkNearby(id, radius: 22, kinds: kinds, limit: 6) { continue }
            spur(from: id)
        }
    }

    func attachToHub(_ hub: Int) {
        guard nodes.indices.contains(hub) else { return }
        let kinds: Set<CityNavGraph.Kind> = [
            .sidewalk, .crosswalk, .bridge, .transit, .apron, .park, .doorway, .islandLanding,
        ]
        for _ in 0..<3 {
            let keep = component(of: hub)
            var inHub = [Bool](repeating: false, count: nodes.count)
            for id in keep { inHub[id] = true }
            var seeds: [Int] = []
            for id in nodes.indices where !inHub[id] {
                switch nodes[id].kind {
                case .doorway, .islandLanding, .apron, .park:
                    seeds.append(id)
                default:
                    break
                }
            }
            if seeds.isEmpty { return }
            var progressed = false
            for seed in seeds where !inHub[seed] {
                if linkNearby(seed, radius: 16, kinds: kinds, limit: 4, required: inHub) {
                    progressed = true
                }
            }
            if !progressed { return }
        }
    }

    func linkCandidates(_ id: Int, candidates: [Int], limit: Int) -> Bool {
        var best: [(CGFloat, Int)] = []
        best.reserveCapacity(candidates.count)
        for other in candidates where other != id {
            best.append((dist2(id, other), other))
        }
        best.sort { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 < $1.0 }
        var tried = 0
        for candidate in best {
            if tried >= limit { break }
            if linkKeys.contains(pairKey(id, candidate.1)) { continue }
            let gap = hypot(nodes[id].x - nodes[candidate.1].x, nodes[id].y - nodes[candidate.1].y)
            if gap > maxLink { continue }
            tried += 1
            if tryConnect(id, candidate.1) || bend(id, candidate.1) { return true }
        }
        return false
    }

    func linkNearby(
        _ id: Int,
        radius: CGFloat,
        kinds: Set<CityNavGraph.Kind>?,
        limit: Int,
        required: [Bool]? = nil
    ) -> Bool {
        var best: [(CGFloat, Int)] = []
        for other in nearbyIDs(id, radius: radius) where other != id {
            if let kinds, !kinds.contains(nodes[other].kind) { continue }
            if let required, other >= required.count || !required[other] { continue }
            best.append((dist2(id, other), other))
        }
        best.sort { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 < $1.0 }
        var tried = 0
        for candidate in best {
            if tried >= limit { break }
            if linkKeys.contains(pairKey(id, candidate.1)) { continue }
            tried += 1
            if tryConnect(id, candidate.1) || bend(id, candidate.1) { return true }
        }
        return false
    }

    func spur(from origin: Int) {
        let directions: [CGPoint] = [
            CGPoint(x: 1, y: 0), CGPoint(x: -1, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: 0, y: -1),
            CGPoint(x: 0.707, y: 0.707), CGPoint(x: 0.707, y: -0.707),
            CGPoint(x: -0.707, y: 0.707), CGPoint(x: -0.707, y: -0.707),
        ]
        for direction in directions {
            var previous = origin
            var point = CGPoint(x: nodes[origin].x, y: nodes[origin].y)
            for _ in 0..<6 {
                point.x += direction.x * 1.35
                point.y += direction.y * 1.35
                guard let placed = accept(point) else { break }
                let previousPoint = CGPoint(x: nodes[previous].x, y: nodes[previous].y)
                guard classify(previousPoint, point) != nil else { break }
                let next = addNode(point, kind: placed.kind, z: placed.z, plotID: placed.plotID ?? nodes[origin].plotID)
                guard addLink(previous, next) else { break }
                if next != previous {
                    switch nodes[next].kind {
                    case .sidewalk, .bridge, .crosswalk, .transit:
                        return
                    default:
                        break
                    }
                }
                if next == previous { break }
                previous = next
            }
        }
    }

    func dist2(_ a: Int, _ b: Int) -> CGFloat {
        let dx = nodes[a].x - nodes[b].x
        let dy = nodes[a].y - nodes[b].y
        return dx * dx + dy * dy
    }

    func compact(hub: Int?) -> NavBuilt {
        guard let hub, nodes.indices.contains(hub) else {
            return emptyBuilt()
        }
        let keep = Set(self.component(of: hub))
        let orderedKeep = keep.sorted()
        // A doorway that failed to join is dropped with its fragment. Re-home it
        // onto the nearest kept sidewalk/apron node inside the same plot so every
        // GPU plot still has a doorway on the hub component.
        var claimed = Set<Int>()
        for plot in plots where !plot.civic {
            let existing = nodes.enumerated().contains { id, node in
                keep.contains(id) && node.kind == .doorway && node.plotID == plot.id
            }
            if existing { continue }
            // Hosts come from inside the slab only, so they already stand at
            // podium height; no street-level node is lifted onto the slab.
            if let host = nearestKeptNode(in: plot, orderedKeep: orderedKeep), !claimed.contains(host) {
                claimed.insert(host)
                nodes[host].kind = .doorway
                nodes[host].plotID = plot.id
            }
        }
        var remap = [Int](repeating: -1, count: nodes.count)
        var kept: [Draft] = []
        kept.reserveCapacity(keep.count)
        for id in nodes.indices where keep.contains(id) {
            remap[id] = kept.count
            kept.append(nodes[id])
        }
        var neighbors = Array(repeating: [Int](), count: kept.count)
        var crosswalks: [(CGPoint, CGPoint)] = []
        var bridges: [(CGPoint, CGPoint)] = []
        for link in links {
            guard link.a < remap.count, link.b < remap.count else { continue }
            let a = remap[link.a]
            let b = remap[link.b]
            guard a >= 0, b >= 0, a != b else { continue }
            neighbors[a].append(b)
            neighbors[b].append(a)
            let pa = CGPoint(x: kept[a].x, y: kept[a].y)
            let pb = CGPoint(x: kept[b].x, y: kept[b].y)
            if link.kind == .crosswalk {
                crosswalks.append((pa, pb))
            }
            if link.kind == .bridge || kept[a].kind == .bridge || kept[b].kind == .bridge
                || kept[a].kind == .transit || kept[b].kind == .transit {
                bridges.append((pa, pb))
            }
        }
        for index in neighbors.indices {
            neighbors[index] = Array(Set(neighbors[index])).sorted()
        }
        let finalNodes: [CityNavGraph.Node] = kept.enumerated().map { index, draft in
            CityNavGraph.Node(id: index, x: draft.x, y: draft.y, z: draft.z, kind: draft.kind, plotID: draft.plotID)
        }
        var doors: [String: Int] = [:]
        var landings: [String: Int] = [:]
        var hubID: Int?
        for node in finalNodes {
            if node.kind == .doorway, let plotID = node.plotID, doors[plotID] == nil {
                doors[plotID] = node.id
            }
            if node.kind == .islandLanding, let plotID = node.plotID, landings[plotID] == nil {
                landings[plotID] = node.id
            }
            if node.kind == .transit { hubID = node.id }
        }
        if hubID == nil, hub < remap.count, remap[hub] >= 0 {
            hubID = remap[hub]
        }
        return NavBuilt(
            nodes: finalNodes,
            neighbors: neighbors,
            index: index,
            chasms: chasms,
            crosswalkSegments: crosswalks,
            bridgeSegments: bridges,
            nodeHash: NodeHash.make(nodes: finalNodes),
            doorwayIDs: doors,
            landingIDs: landings,
            hubID: hubID,
            campSeats: campSeats.compactMap { remap[$0] >= 0 ? remap[$0] : nil },
            campLoops: campLoops.map { $0.compactMap { remap[$0] >= 0 ? remap[$0] : nil } }.filter { $0.count >= 6 },
            waterfront: waterfront.compactMapValues { remap[$0] >= 0 ? remap[$0] : nil }
        )
    }

    func nearestKeptNode(in plot: PlotBox, orderedKeep: [Int]) -> Int? {
        let search = plot.rect.insetBy(dx: 0.4, dy: 0.4)
        var best: Int?
        var bestDistance = CGFloat.greatestFiniteMagnitude
        let center = CGPoint(x: plot.rect.midX, y: plot.rect.maxY - 1)
        for id in orderedKeep {
            let point = CGPoint(x: nodes[id].x, y: nodes[id].y)
            guard search.contains(point), nodes[id].z == CityScale.plotSlabHeight else { continue }
            switch nodes[id].kind {
            case .sidewalk, .crosswalk, .apron, .park: break
            case .doorway where nodes[id].plotID == plot.id || nodes[id].plotID == nil: break
            default: continue
            }
            let distance = hypot(point.x - center.x, point.y - center.y)
            if distance < bestDistance {
                bestDistance = distance
                best = id
            }
        }
        return best
    }

    func emptyBuilt() -> NavBuilt {
        NavBuilt(
            nodes: [],
            neighbors: [],
            index: index,
            chasms: chasms,
            crosswalkSegments: [],
            bridgeSegments: [],
            nodeHash: NodeHash(cell: 8, buckets: [:]),
            doorwayIDs: [:],
            landingIDs: [:],
            hubID: nil
        )
    }

    // MARK: - Nodes and links

    @discardableResult
    func addNode(_ point: CGPoint, kind: CityNavGraph.Kind, z: CGFloat, plotID: String?, merge: Bool = true) -> Int {
        if merge, let existing = nearestExisting(point, radius: 0.46), canMerge(nodes[existing], kind: kind, z: z, plotID: plotID) {
            if kind == .doorway {
                nodes[existing].kind = .doorway
                nodes[existing].z = z
                nodes[existing].plotID = plotID
            } else if priority(kind) > priority(nodes[existing].kind) {
                nodes[existing].kind = kind
                nodes[existing].z = z
                if nodes[existing].plotID == nil { nodes[existing].plotID = plotID }
            } else if nodes[existing].plotID == nil {
                nodes[existing].plotID = plotID
            }
            return existing
        }
        let id = nodes.count
        nodes.append(Draft(x: point.x, y: point.y, z: z, kind: kind, plotID: plotID))
        let key = hashKey(point)
        buckets[key, default: []].append(id)
        return id
    }

    func canMerge(_ existing: Draft, kind: CityNavGraph.Kind, z: CGFloat, plotID: String?) -> Bool {
        let ground: Set<CityNavGraph.Kind> = [.sidewalk, .crosswalk, .bridge, .transit]
        let plotKinds: Set<CityNavGraph.Kind> = [.apron, .doorway, .park]
        if ground.contains(existing.kind), ground.contains(kind) { return true }
        // A park on the meadow never merges into a podium node (or back):
        // the merged node would take the wrong surface height.
        if plotKinds.contains(existing.kind), plotKinds.contains(kind), existing.z == z {
            if let left = existing.plotID, let right = plotID, left != right { return false }
            return true
        }
        return false
    }

    func priority(_ kind: CityNavGraph.Kind) -> Int {
        switch kind {
        case .doorway: 8
        case .islandLanding: 7
        case .transit: 6
        case .crosswalk: 5
        case .bridge: 4
        case .park: 3
        case .apron: 2
        case .sidewalk, .waterfront: 1
        }
    }

    func tryConnect(_ i: Int, _ j: Int) -> Bool {
        guard i != j, nodes.indices.contains(i), nodes.indices.contains(j) else { return false }
        if linkKeys.contains(pairKey(i, j)) { return true }
        let a = CGPoint(x: nodes[i].x, y: nodes[i].y)
        let b = CGPoint(x: nodes[j].x, y: nodes[j].y)
        guard hypot(a.x - b.x, a.y - b.y) <= maxLink else { return false }
        return addLink(i, j)
    }

    func connect(_ i: Int, _ j: Int) {
        if tryConnect(i, j) { return }
        _ = bend(i, j)
    }

    func bend(_ i: Int, _ j: Int) -> Bool {
        let a = CGPoint(x: nodes[i].x, y: nodes[i].y)
        let b = CGPoint(x: nodes[j].x, y: nodes[j].y)
        let delta = CGPoint(x: b.x - a.x, y: b.y - a.y)
        let length = hypot(delta.x, delta.y)
        guard length > 0.4, length < maxLink else { return false }
        let normal = CGPoint(x: -delta.y / length, y: delta.x / length)
        for scale in [CGFloat(0.75), 1.15, -0.75, -1.15] {
            let mid = CGPoint(
                x: (a.x + b.x) / 2 + normal.x * scale,
                y: (a.y + b.y) / 2 + normal.y * scale
            )
            guard let placed = accept(mid), classify(a, mid) != nil, classify(mid, b) != nil else { continue }
            let id = addNode(mid, kind: placed.kind, z: placed.z, plotID: placed.plotID)
            if addLink(i, id), addLink(id, j) { return true }
        }
        return false
    }

    /// The only way a link enters the graph. Node positions are final here
    /// (merges already happened), so the exact segment test runs on the
    /// segment agents will actually walk.
    @discardableResult
    func addLink(_ i: Int, _ j: Int, crosswalk: Bool = false) -> Bool {
        guard i != j, nodes.indices.contains(i), nodes.indices.contains(j) else { return false }
        let key = pairKey(i, j)
        if linkKeys.contains(key) { return true }
        let a = CGPoint(x: nodes[i].x, y: nodes[i].y)
        let b = CGPoint(x: nodes[j].x, y: nodes[j].y)
        let kind: LinkKind
        if crosswalk {
            let hit = segmentHit(a, b)
            guard !hit.hard, !hit.river, !segmentHitsChasm(a, b),
                  confirm(a, b, kind: .crosswalk) else { return false }
            kind = .crosswalk
        } else {
            guard let inferred = linkKind(a, b) else { return false }
            kind = inferred
        }
        linkKeys.insert(key)
        links.append(Link(a: min(i, j), b: max(i, j), kind: kind))
        return true
    }

    /// Exact classification cross-checked by the point samples
    /// `CityNavGraph.isClear` uses, so no shipped segment is one agents
    /// would be rejected from.
    func linkKind(_ a: CGPoint, _ b: CGPoint) -> LinkKind? {
        guard let kind = classify(a, b) else { return nil }
        return confirm(a, b, kind: kind) ? kind : nil
    }

    /// Point samples matching `CityNavGraph.isClear`. Never changes the
    /// link kind: a strict link that touches asphalt is refused.
    func confirm(_ a: CGPoint, _ b: CGPoint, kind: LinkKind) -> Bool {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let length = hypot(dx, dy)
        if length < 0.000_001 { return true }
        let steps = max(1, Int(ceil(Double(length / 0.15))))
        for step in 0...steps {
            let t = CGFloat(step) / CGFloat(steps)
            let point = CGPoint(x: a.x + dx * t, y: a.y + dy * t)
            if containsChasm(point) { return false }
            let hit = index.hit(point)
            if hit.hard { return false }
            if hit.river, kind != .bridge,
               kind != .waterfront || CityVoxelWaterfront.walkingSurface(at: point) == nil { return false }
            if hit.road || hit.avenue || hit.intersection {
                if kind == .bridge { continue }
                if kind != .crosswalk { return false }
            }
        }
        return true
    }

    func classify(_ a: CGPoint, _ b: CGPoint) -> LinkKind? {
        let hit = segmentHit(a, b)
        if hit.hard || segmentHitsChasm(a, b) { return nil }
        let road = hit.road || hit.avenue
        let deckBounds = CityBridge.gradeBounds.insetBy(dx: -0.000_01, dy: -0.000_01)
        let aOnDeck = deckBounds.contains(a), bOnDeck = deckBounds.contains(b)
        if aOnDeck && bOnDeck { return .bridge }
        if hit.river { return nil }
        if aOnDeck || bOnDeck {
            // A verge joins at the foot of a ramp. Cutting in through a
            // raised kerb mid-slope would create a vertical step off the road.
            let inner = aOnDeck ? a : b, outer = aOnDeck ? b : a
            let grade = CityBridge.gradeBounds
            let north = abs(inner.y - grade.minY) < 0.000_01 && outer.y <= grade.minY
            let south = abs(inner.y - grade.maxY) < 0.000_01 && outer.y >= grade.maxY
            return (north || south) && deckLanding.contains(a) && deckLanding.contains(b) ? .bridge : nil
        }
        if road || hit.intersection {
            return isRoadCrossing(a, b) ? .crosswalk : nil
        }
        return .strict
    }

    /// A genuine crossing walks straight across asphalt from curb to curb:
    /// short, steep to every strip it crosses, with its endpoints on
    /// opposite sides of that strip's centre line, and (streets and the
    /// avenue) at an intersection. A strip it only clips must be clipped
    /// where the curb wraps an intersection corner.
    func isRoadCrossing(_ a: CGPoint, _ b: CGPoint) -> Bool {
        let dx = b.x - a.x, dy = b.y - a.y
        let length = hypot(dx, dy)
        guard length > 0.05 else { return false }
        var crossed = false
        var clipped = false
        var widest: CGFloat = 0
        for index in roadSegments(near: a, b) {
            let road = roadSegments[index]
            // The strip as `segmentHit` sees it: asphalt plus its nav clearance.
            let tag: CityOccupancy.Tag = road.half > 1 ? .avenue : .road
            let band = road.half + (CityNavGraph.blockers[tag] ?? 0)
            guard segmentDistance(a, b, road.a, road.b) <= band else { continue }
            widest = max(widest, road.half)
            let rx = road.b.x - road.a.x, ry = road.b.y - road.a.y
            let roadLength = hypot(rx, ry)
            let sideA = (rx * (a.y - road.a.y) - ry * (a.x - road.a.x)) / roadLength
            let sideB = (rx * (b.y - road.a.y) - ry * (b.x - road.a.x)) / roadLength
            let steep = abs(dx * rx + dy * ry) / (length * roadLength) <= 0.6
            if sideA * sideB < 0, steep,
               let hit = lineCrossing(a, b, road.a, road.b),
               hit.u >= -road.half / roadLength, hit.u <= 1 + road.half / roadLength {
                let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                if !nearIntersection(mid, radius: 4.5) { return false }
                crossed = true
                continue
            }
            // Clipped only: allowed where the curb wraps a corner.
            let closest = closestPoint(on: a, b, to: road.a, road.b)
            if !nearIntersection(closest, radius: road.half + 1.6) { return false }
            clipped = true
        }
        if crossed { return length <= 2 * widest + 1.9 }
        // A short step around a curb corner, never along a whole block.
        return clipped && length <= 3
    }

    func roadSegments(near a: CGPoint, _ b: CGPoint) -> [Int] {
        let cell = roadCell
        let x0 = Int(floor((min(a.x, b.x) - 3.5) / cell)), x1 = Int(floor((max(a.x, b.x) + 3.5) / cell))
        let y0 = Int(floor((min(a.y, b.y) - 3.5) / cell)), y1 = Int(floor((max(a.y, b.y) + 3.5) / cell))
        var seen = Set<Int>()
        var out: [Int] = []
        for y in y0...y1 {
            for x in x0...x1 {
                for index in roadBuckets[Self.cellKey(x, y)] ?? [] where seen.insert(index).inserted {
                    out.append(index)
                }
            }
        }
        return out.sorted()
    }

    func accept(_ point: CGPoint) -> (kind: CityNavGraph.Kind, z: CGFloat, plotID: String?)? {
        guard groundBounds.contains(point) else { return nil }
        if containsChasm(point) { return nil }
        let hit = index.hit(point)
        if hit.hard { return nil }
        if CityBridge.gradeBounds.insetBy(dx: -0.000_01, dy: -0.000_01).contains(point) {
            return (.bridge, CityBridge.shared.surfaceZ(at: point), nil)
        }
        let roadLike = hit.road || hit.avenue
        if let plot = plot(at: point) {
            if plot.civic { return nil }
            if roadLike || hit.river { return nil }
            return (.apron, CityScale.plotSlabHeight, plot.id)
        }
        if roadLike { return nil }
        if hit.river { return nil }
        return (.sidewalk, 0, nil)
    }

    // MARK: - Queries

    func segmentHit(_ a: CGPoint, _ b: CGPoint) -> HitMask {
        var mask = HitMask()
        let box = CGRect(
            x: min(a.x, b.x) - 0.35,
            y: min(a.y, b.y) - 0.35,
            width: abs(a.x - b.x) + 0.7,
            height: abs(a.y - b.y) + 0.7
        )
        index.visit(overlapping: box) { footprint in
            let clearance = CityNavGraph.blockers[footprint.tag] ?? -1
            guard clearance >= 0 else { return true }
            let expanded = footprint.rect.insetBy(dx: -clearance, dy: -clearance)
            guard citySegmentIntersects(a, b, expanded) else { return true }
            switch footprint.tag {
            case _ where CityNavGraph.hardTags.contains(footprint.tag):
                mask.hard = true
            case .road: mask.road = true
            case .avenue: mask.avenue = true
            case .intersection: mask.intersection = true
            case .river: mask.river = true
            default: break
            }
            return !mask.hard
        }
        if !mask.hard {
            for polygon in index.polygons {
                let clearance = CityNavGraph.blockers[polygon.tag] ?? -1
                guard clearance >= 0, polygon.intersects(segmentFrom: a, to: b, clearance: clearance) else { continue }
                if polygon.tag == .river { mask.river = true }
                if polygon.tag == .avenue { mask.avenue = true }
            }
        }
        return mask
    }

    func containsChasm(_ point: CGPoint) -> Bool {
        chasms.contains { $0.contains(point) }
    }

    func segmentHitsChasm(_ a: CGPoint, _ b: CGPoint) -> Bool {
        chasms.contains { citySegmentIntersects(a, b, $0) }
    }

    func segmentDistance(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> CGFloat {
        if citySegmentCrossing(a, b, c, d) != nil { return 0 }
        return min(cityPointSegmentDistance(a, c, d), cityPointSegmentDistance(b, c, d),
                   cityPointSegmentDistance(c, a, b), cityPointSegmentDistance(d, a, b))
    }

    /// Parameters of the infinite-line crossing of ab with cd (t along ab, u along cd).
    func lineCrossing(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> (t: CGFloat, u: CGFloat)? {
        let rx = b.x - a.x, ry = b.y - a.y, sx = d.x - c.x, sy = d.y - c.y
        let denominator = rx * sy - ry * sx
        guard abs(denominator) > 0.000_000_1 else { return nil }
        let qx = c.x - a.x, qy = c.y - a.y
        return ((qx * sy - qy * sx) / denominator, (qx * ry - qy * rx) / denominator)
    }

    /// The point of segment ab nearest segment cd.
    func closestPoint(on a: CGPoint, _ b: CGPoint, to c: CGPoint, _ d: CGPoint) -> CGPoint {
        if let hit = citySegmentCrossing(a, b, c, d) { return hit }
        var best = a
        var bestDistance = cityPointSegmentDistance(a, c, d)
        let distanceB = cityPointSegmentDistance(b, c, d)
        if distanceB < bestDistance { best = b; bestDistance = distanceB }
        for endpoint in [c, d] {
            let ex = b.x - a.x, ey = b.y - a.y
            let lengthSquared = ex * ex + ey * ey
            let t = lengthSquared > 0 ? max(0, min(1, ((endpoint.x - a.x) * ex + (endpoint.y - a.y) * ey) / lengthSquared)) : 0
            let point = CGPoint(x: a.x + ex * t, y: a.y + ey * t)
            let distance = cityPointSegmentDistance(point, c, d)
            if distance < bestDistance { best = point; bestDistance = distance }
        }
        return best
    }

    func plot(at point: CGPoint) -> PlotBox? {
        let cell: CGFloat = 8
        let key = Self.cellKey(Int(floor(point.x / cell)), Int(floor(point.y / cell)))
        guard let bucket = plotBuckets[key] else { return nil }
        for index in bucket where plots[index].rect.contains(point) {
            return plots[index]
        }
        return nil
    }

    func plazaPlot(near point: CGPoint) -> String? {
        plot(at: point)?.id
    }

    func nearIntersection(_ point: CGPoint, radius: CGFloat) -> Bool {
        let radiusSquared = radius * radius
        let cell: CGFloat = 4
        let reach = Int(ceil(radius / cell))
        let ix = Int(floor(point.x / cell))
        let iy = Int(floor(point.y / cell))
        for y in (iy - reach)...(iy + reach) {
            for x in (ix - reach)...(ix + reach) {
                guard let bucket = intersectionBuckets[Self.cellKey(x, y)] else { continue }
                for index in bucket {
                    let hit = intersections[index]
                    let dx = hit.x - point.x
                    let dy = hit.y - point.y
                    if dx * dx + dy * dy <= radiusSquared { return true }
                }
            }
        }
        return false
    }

    func nearestExisting(_ point: CGPoint, radius: CGFloat) -> Int? {
        let ix = Int(floor(point.x / hashCell))
        let iy = Int(floor(point.y / hashCell))
        let reach = Int(ceil(radius / hashCell)) + 1
        var best: Int?
        var bestDistance = radius
        for x in (ix - reach)...(ix + reach) {
            for y in (iy - reach)...(iy + reach) {
                guard let bucket = buckets[x &* 73856093 ^ y &* 19349663] else { continue }
                for id in bucket {
                    let distance = hypot(nodes[id].x - point.x, nodes[id].y - point.y)
                    if distance <= bestDistance + 0.000_01 && (best == nil || distance < bestDistance || id < best!) {
                        bestDistance = distance
                        best = id
                    }
                }
            }
        }
        return best
    }

    func nearbyIDs(_ id: Int, radius: CGFloat) -> [Int] {
        nearestExistingList(CGPoint(x: nodes[id].x, y: nodes[id].y), radius: radius)
    }

    func nearestExistingList(_ point: CGPoint, radius: CGFloat) -> [Int] {
        let ix = Int(floor(point.x / hashCell))
        let iy = Int(floor(point.y / hashCell))
        let reach = Int(ceil(radius / hashCell)) + 1
        var result: [Int] = []
        let radiusSquared = radius * radius
        for x in (ix - reach)...(ix + reach) {
            for y in (iy - reach)...(iy + reach) {
                guard let bucket = buckets[x &* 73856093 ^ y &* 19349663] else { continue }
                for id in bucket {
                    let dx = nodes[id].x - point.x
                    let dy = nodes[id].y - point.y
                    if dx * dx + dy * dy <= radiusSquared { result.append(id) }
                }
            }
        }
        return result
    }

    func hashKey(_ point: CGPoint) -> Int {
        Int(floor(point.x / hashCell)) &* 73856093 ^ Int(floor(point.y / hashCell)) &* 19349663
    }

    func degrees() -> [Int] {
        var degree = [Int](repeating: 0, count: nodes.count)
        for link in links {
            degree[link.a] += 1
            degree[link.b] += 1
        }
        return degree
    }

    func cachedAdjacency() -> [[Int]] {
        if adjacencyNodeCount == nodes.count, adjacencyLinkCount == links.count, adjacency.count == nodes.count {
            return adjacency
        }
        var next = Array(repeating: [Int](), count: nodes.count)
        for link in links {
            next[link.a].append(link.b)
            next[link.b].append(link.a)
        }
        adjacency = next
        adjacencyNodeCount = nodes.count
        adjacencyLinkCount = links.count
        return next
    }

    func componentLists() -> [[Int]] {
        let adjacency = cachedAdjacency()
        var seen = [Bool](repeating: false, count: nodes.count)
        var components: [[Int]] = []
        for start in nodes.indices where !seen[start] {
            var component: [Int] = []
            var stack = [start]
            seen[start] = true
            while let id = stack.popLast() {
                component.append(id)
                for next in adjacency[id] where !seen[next] {
                    seen[next] = true
                    stack.append(next)
                }
            }
            components.append(component)
        }
        return components
    }

    func component(of start: Int) -> [Int] {
        let adjacency = cachedAdjacency()
        var seen = [Bool](repeating: false, count: nodes.count)
        var stack = [start]
        var component: [Int] = []
        seen[start] = true
        while let id = stack.popLast() {
            component.append(id)
            for next in adjacency[id] where !seen[next] {
                seen[next] = true
                stack.append(next)
            }
        }
        return component
    }

    func pairKey(_ a: Int, _ b: Int) -> UInt64 {
        let lo = UInt64(min(a, b))
        let hi = UInt64(max(a, b))
        return (lo << 32) | hi
    }

    func spiral(around origin: CGPoint, limit: Int) -> CGPoint? {
        if accept(origin) != nil { return origin }
        for ring in 1...limit {
            let radius = CGFloat(ring) * 0.45
            for step in 0..<max(8, ring * 4) {
                let angle = CGFloat(step) / CGFloat(max(8, ring * 4)) * .pi * 2
                let point = CGPoint(x: origin.x + cos(angle) * radius, y: origin.y + sin(angle) * radius)
                if accept(point) != nil { return point }
            }
        }
        return nil
    }

    func pointOnRect(_ rect: CGRect, distance: CGFloat) -> CGPoint? {
        let width = rect.width
        let height = rect.height
        let perimeter = 2 * (width + height)
        guard perimeter > 0 else { return nil }
        var remaining = distance.truncatingRemainder(dividingBy: perimeter)
        if remaining < 0 { remaining += perimeter }
        if remaining <= width { return CGPoint(x: rect.minX + remaining, y: rect.minY) }
        remaining -= width
        if remaining <= height { return CGPoint(x: rect.maxX, y: rect.minY + remaining) }
        remaining -= height
        if remaining <= width { return CGPoint(x: rect.maxX - remaining, y: rect.maxY) }
        remaining -= width
        return CGPoint(x: rect.minX, y: rect.maxY - remaining)
    }

    static func intersectionPoints(scape: CityScape) -> [CGPoint] {
        var points = cityStreetIntersectionPoints(scape: scape).map { CGPoint(x: $0.0, y: $0.1) }
        points.append(CityBridge.join)
        points.append(contentsOf: scape.localStreets.flatMap { $0.map { CGPoint(x: $0.0, y: $0.1) } })
        let segments = taggedSegments(scape: scape)
        let cell: CGFloat = 12
        func hash(_ x: Int, _ y: Int) -> Int { x &* 73856093 ^ y &* 19349663 }
        var buckets: [Int: [Int]] = [:]
        for (index, segment) in segments.enumerated() {
            let x0 = Int(floor(min(segment.a.x, segment.b.x) / cell))
            let x1 = Int(floor(max(segment.a.x, segment.b.x) / cell))
            let y0 = Int(floor(min(segment.a.y, segment.b.y) / cell))
            let y1 = Int(floor(max(segment.a.y, segment.b.y) / cell))
            guard x1 >= x0, y1 >= y0, x1 - x0 < 100, y1 - y0 < 100 else { continue }
            for x in x0...x1 {
                for y in y0...y1 {
                    buckets[hash(x, y), default: []].append(index)
                }
            }
        }
        var seenPairs = Set<UInt64>()
        for (index, segment) in segments.enumerated() {
            let x0 = Int(floor(min(segment.a.x, segment.b.x) / cell))
            let x1 = Int(floor(max(segment.a.x, segment.b.x) / cell))
            let y0 = Int(floor(min(segment.a.y, segment.b.y) / cell))
            let y1 = Int(floor(max(segment.a.y, segment.b.y) / cell))
            guard x1 >= x0, y1 >= y0, x1 - x0 < 100, y1 - y0 < 100 else { continue }
            for x in x0...x1 {
                for y in y0...y1 {
                    for other in buckets[hash(x, y), default: []] where other > index {
                        let key = (UInt64(index) << 32) | UInt64(other)
                        guard seenPairs.insert(key).inserted else { continue }
                        if let hit = citySegmentCrossing(segment.a, segment.b, segments[other].a, segments[other].b) {
                            points.append(hit)
                        }
                    }
                }
            }
        }
        return points
    }

    struct TaggedSegment {
        var a: CGPoint
        var b: CGPoint
        var half: CGFloat
    }

    static func taggedSegments(scape: CityScape, includeArterials: Bool = true) -> [TaggedSegment] {
        var segments: [TaggedSegment] = []
        func append(_ lines: [[(CGFloat, CGFloat)]], half: CGFloat) {
            for line in lines {
                for (start, end) in zip(line, line.dropFirst()) {
                    let a = CGPoint(x: start.0, y: start.1)
                    let b = CGPoint(x: end.0, y: end.1)
                    if hypot(a.x - b.x, a.y - b.y) > 0.05 {
                        segments.append(TaggedSegment(a: a, b: b, half: half))
                    }
                }
            }
        }
        for (index, street) in scape.localStreets.enumerated() {
            append([street], half: scape.localStreetHalfWidth(index))
        }
        if includeArterials {
            append([CityBridge.approach, CityBridge.stub], half: CityBridge.halfWidth)
            for road in scape.arterials {
                append([road.points], half: road.halfWidth)
            }
        }
        return segments
    }
}
