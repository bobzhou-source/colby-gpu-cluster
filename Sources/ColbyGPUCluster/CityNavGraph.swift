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

        var point: CGPoint { CGPoint(x: x, y: y) }
    }

    var nodes: [Node] { built.nodes }
    /// Undirected adjacency. `neighbors[i]` is sorted ascending and contains no duplicates.
    var neighbors: [[Int]] { built.neighbors }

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

    private let built: NavBuilt
    var campSeats: [Int] { built.campSeats }
    var waterfront: [CityVoxelWaterfront.Stop: Int] { built.waterfront }
    /// Per campground, an ordered jogging loop around the clearing (node
    /// ids on the hub component). Consecutive entries, and last to first,
    /// are joined by `path(from:to:)`.
    var campLoops: [[Int]] { built.campLoops }

    init(scape: CityScape, occupancy: CityOccupancy, groundBounds: CGRect,
         campgrounds: [CitySceneStaticPaths.Campground] = [], roadClosures: CityRoadClosures = .empty) {
        var occupancy = occupancy
        for footprint in roadClosures.footprints {
            occupancy.register(rect: footprint, tag: .activity)
        }
        built = NavGraphBuilder(scape: scape, occupancy: occupancy, groundBounds: groundBounds,
                                campgrounds: campgrounds).build()
    }

    func nearestNode(to point: CGPoint, kinds: Set<Kind>? = nil) -> Int? {
        built.nodeHash.nearest(to: point, nodes: nodes, kinds: kinds)
    }

    func nearestNode(to point: CGPoint, within radius: CGFloat, where allows: (Node) -> Bool) -> Int? {
        var best: (CGFloat, Int)?
        built.nodeHash.visit(NavGrid.bounds(point, point, padding: radius)) { id in
            let node = nodes[id]
            let distance = NavGrid.distance2(node.point, point)
            if distance <= radius * radius, best.map({ (distance, id) < $0 }) != false, allows(node) {
                best = (distance, id)
            }
            return true
        }
        return best?.1
    }

    /// Deterministic A*. Equal f is broken by the smaller node id.
    func path(from start: Int, to goal: Int) -> [Int]? {
        path(from: start, to: goal, allowingEdge: nil)
    }

    func path(from start: Int, to goal: Int, allowingEdge: ((Node, Node) -> Bool)?) -> [Int]? {
        guard nodes.indices.contains(start), nodes.indices.contains(goal) else { return nil }
        if start == goal { return [start] }
        if neighbors[start].contains(goal), allowingEdge?(nodes[start], nodes[goal]) != false {
            return [start, goal]
        }
        let point = nodes[goal].point
        return search(from: start, reaching: { $0.id == goal },
                      estimate: { hypot($0.x - point.x, $0.y - point.y) },
                      allowingEdge: allowingEdge ?? { _, _ in true })
    }

    /// One Dijkstra search instead of attempting separate routes to every
    /// nearby refuge. Stops at the least walking distance, not air distance.
    func pathToRefuge(from start: Int, allowingEdge: (Node, Node) -> Bool,
                      reaching: (Node) -> Bool) -> [Int]? {
        search(from: start, reaching: reaching, estimate: { _ in 0 }, allowingEdge: allowingEdge)
    }

    private func search(from start: Int, reaching: (Node) -> Bool, estimate: (Node) -> CGFloat,
                        allowingEdge: (Node, Node) -> Bool) -> [Int]? {
        guard nodes.indices.contains(start) else { return nil }
        let search = CityMobilityGraph.search(count: nodes.count, from: start,
                                              neighbors: { neighbors[$0] }, cost: { from, to in
            let a = nodes[from], b = nodes[to]
            return allowingEdge(a, b) ? (to, hypot(b.x - a.x, b.y - a.y)) : nil
        }, estimate: { estimate(nodes[$0]) }, goal: { reaching(nodes[$0]) })
        guard let goal = search.destination else { return nil }
        var path = [goal]
        while let parent = search.parents[path[path.count - 1]] { path.append(parent) }
        path.reverse()
        return path
    }

    func polyline(_ path: [Int]) -> [CGPoint] {
        path.map { nodes[$0].point }
    }

    func doorway(forPlot plotID: String) -> Int? { built.doorwayIDs[plotID] }
    var transitHub: Int? { built.hubID }
    func islandLanding(forPlot plotID: String) -> Int? { built.landingIDs[plotID] }

    func isClear(point: CGPoint) -> Bool {
        let hit = built.index.hit(point)
        if hit.hard || built.chasms.contains(where: { $0.contains(point) }) { return false }
        let asphalt = hit.road || hit.avenue || hit.intersection
        guard asphalt || hit.river else { return true }
        if near(point, segments: built.bridgeSegments, radius: 0.5) { return true }
        return (!asphalt || near(point, segments: built.crosswalkSegments, radius: 0.42))
            && (!hit.river || CityVoxelWaterfront.walkingSurface(at: point) != nil)
    }

    func isClear(segmentFrom a: CGPoint, to b: CGPoint) -> Bool {
        checkedSegment(a, b, allows: isClear(point:))
    }

    private func near(_ point: CGPoint, segments: [(CGPoint, CGPoint)], radius: CGFloat) -> Bool {
        let radiusSquared = radius * radius
        for (a, b) in segments {
            if distanceSquared(point, a, b) <= radiusSquared { return true }
        }
        return false
    }
}

private func checkedSegment(_ a: CGPoint, _ b: CGPoint, allows: (CGPoint) -> Bool) -> Bool {
    let dx = b.x - a.x, dy = b.y - a.y
    let steps = max(1, Int(ceil(hypot(dx, dy) / 0.15)))
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps)
        if !allows(CGPoint(x: a.x + t * dx, y: a.y + t * dy)) { return false }
    }
    return true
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

extension CityMobilityGraph {
    struct SearchResult {
        let distances: [CGFloat]
        let parents: [Int?]
        let destination: Int?
    }

    /// The same ordered frontier drives sidewalk A*, refuge Dijkstra, and
    /// road routing. Each surface supplies adjacency and its own edge rules.
    static func search<Edge>(count: Int, from start: Int, neighbors: (Int) -> [Edge],
                             cost: (Int, Edge) -> (Int, CGFloat)?,
                             estimate: (Int) -> CGFloat = { _ in 0 },
                             goal: (Int) -> Bool = { _ in false }) -> SearchResult {
        var distances = [CGFloat](repeating: .infinity, count: count)
        var parents = [Int?](repeating: nil, count: count)
        var heap = MobilityFrontier()
        distances[start] = 0
        heap.push(f: estimate(start), id: start, g: 0)
        while let item = heap.pop() {
            guard item.g == distances[item.id] else { continue }
            if goal(item.id) {
                return SearchResult(distances: distances, parents: parents, destination: item.id)
            }
            for edge in neighbors(item.id) {
                guard let (next, length) = cost(item.id, edge) else { continue }
                let distance = item.g + length
                guard distance < distances[next] else { continue }
                distances[next] = distance
                parents[next] = item.id
                heap.push(f: distance + estimate(next), id: next, g: distance)
            }
        }
        return SearchResult(distances: distances, parents: parents, destination: nil)
    }
}

private struct MobilityFrontier {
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

    mutating func record(_ tag: CityOccupancy.Tag) {
        switch tag {
        case .road: road = true
        case .avenue: avenue = true
        case .intersection: intersection = true
        case .river: river = true
        default: hard = hard || CityNavGraph.hardTags.contains(tag)
        }
    }
}

/// The same expanded footprint boxes are used for point and segment tests.
private struct OccupancyIndex: Sendable {
    struct Footprint: Sendable {
        let rect: CGRect
        let expanded: CGRect
        let tag: CityOccupancy.Tag

        init(_ rect: CGRect, _ tag: CityOccupancy.Tag, clearance: CGFloat) {
            self.rect = rect
            self.expanded = rect.insetBy(dx: -clearance, dy: -clearance)
            self.tag = tag
        }
    }

    let footprints: [Footprint]
    let polygons: [CityOccupancy.Polygon]
    let grid: NavGrid
    let large: [Int]

    static func make(occupancy: CityOccupancy) -> OccupancyIndex {
        var footprints: [Footprint] = []
        var large: [Int] = []
        var grid = NavGrid(cell: 4)
        func append(_ rect: CGRect, tag: CityOccupancy.Tag, clearance: CGFloat) {
            let footprint = Footprint(rect, tag, clearance: clearance)
            let box = footprint.expanded
            guard box.width > 0, box.height > 0 else { return }
            if box.width > 960 || box.height > 960 {
                large.append(footprints.count)
            } else {
                grid.append(footprints.count, in: box)
            }
            footprints.append(footprint)
        }
        for footprint in occupancy.footprints {
            guard let clearance = CityNavGraph.blockers[footprint.tag] else { continue }
            var rect = footprint.rect
            if footprint.tag == .building { rect.size.height += CityNavGraph.buildingFrontDepth }
            append(rect, tag: footprint.tag, clearance: clearance)
            if footprint.tag == .building {
                append(CityNavGraph.buildingYard(footprint.rect), tag: .building, clearance: clearance)
            }
        }
        return OccupancyIndex(footprints: footprints, polygons: occupancy.polygons.filter {
            CityNavGraph.blockers[$0.tag] != nil
        }, grid: grid, large: large)
    }

    func hit(_ point: CGPoint) -> HitMask {
        var mask = HitMask()
        func record(_ id: Int) -> Bool {
            let footprint = footprints[id]
            if footprint.expanded.contains(point) { mask.record(footprint.tag) }
            return !mask.hard
        }
        for id in large where !record(id) { return mask }
        for id in grid[point] where !record(id) { return mask }
        for polygon in polygons where polygon.isWithin(CityNavGraph.blockers[polygon.tag] ?? 0, of: point) {
            mask.record(polygon.tag)
        }
        return mask
    }

    func hit(from a: CGPoint, to b: CGPoint) -> HitMask {
        var mask = HitMask()
        func record(_ id: Int) -> Bool {
            let footprint = footprints[id]
            if citySegmentIntersects(a, b, footprint.expanded) { mask.record(footprint.tag) }
            return !mask.hard
        }
        for id in large where !record(id) { return mask }
        guard grid.visit(NavGrid.bounds(a, b, padding: 0.35), record) else { return mask }
        for polygon in polygons where polygon.intersects(
            segmentFrom: a, to: b, clearance: CityNavGraph.blockers[polygon.tag] ?? 0
        ) { mask.record(polygon.tag) }
        return mask
    }
}

private struct NavGrid: Sendable {
    struct Cell: Hashable, Sendable {
        let x: Int
        let y: Int
    }

    let cell: CGFloat
    private var buckets: [Cell: [Int]] = [:]

    init(cell: CGFloat) { self.cell = cell }

    init(cell: CGFloat, rects: some Sequence<CGRect>) {
        self.init(cell: cell)
        for (id, rect) in rects.enumerated() { append(id, in: rect) }
    }

    private func key(_ p: CGPoint) -> Cell {
        Cell(x: Int(floor(p.x / cell)), y: Int(floor(p.y / cell)))
    }

    subscript(_ p: CGPoint) -> [Int] { buckets[key(p)] ?? [] }

    mutating func append(_ id: Int, in rect: CGRect) {
        let low = key(rect.origin), high = key(CGPoint(x: rect.maxX, y: rect.maxY))
        for y in low.y...high.y {
            for x in low.x...high.x { buckets[Cell(x: x, y: y), default: []].append(id) }
        }
    }

    @discardableResult
    func visit(_ rect: CGRect, _ body: (Int) -> Bool) -> Bool {
        let low = key(rect.origin), high = key(CGPoint(x: rect.maxX, y: rect.maxY))
        for y in low.y...high.y {
            for x in low.x...high.x {
                for id in buckets[Cell(x: x, y: y)] ?? [] where !body(id) { return false }
            }
        }
        return true
    }

    func nearest(to point: CGPoint, nodes: [CityNavGraph.Node], kinds: Set<CityNavGraph.Kind>?) -> Int? {
        guard !nodes.isEmpty else { return nil }
        let origin = key(point)
        var best: (CGFloat, Int)?
        func consider(_ id: Int) {
            let node = nodes[id]
            guard kinds?.contains(node.kind) != false else { return }
            let candidate = (Self.distance2(node.point, point), id)
            if let best, !(candidate < best) { return }
            best = candidate
        }
        func visit(_ dx: Int, _ dy: Int) {
            for id in buckets[Cell(x: origin.x + dx, y: origin.y + dy)] ?? [] { consider(id) }
        }
        visit(0, 0)
        for ring in 1..<80 {
            let lowerBound = CGFloat(ring - 1) * cell
            if let best, best.0 < lowerBound * lowerBound { break }
            for dx in -ring...ring { visit(dx, -ring); visit(dx, ring) }
            for dy in (-ring + 1)..<ring { visit(-ring, dy); visit(ring, dy) }
        }
        if best == nil { for index in nodes.indices { consider(index) } }
        return best?.1
    }

    static func bounds(_ a: CGPoint, _ b: CGPoint, padding: CGFloat) -> CGRect {
        CGRect(x: min(a.x, b.x) - padding, y: min(a.y, b.y) - padding,
               width: abs(a.x - b.x) + 2 * padding, height: abs(a.y - b.y) + 2 * padding)
    }

    static func distance2(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = a.x - b.x, dy = a.y - b.y
        return dx * dx + dy * dy
    }
}

private struct NavBuilt: Sendable {
    var nodes: [CityNavGraph.Node]
    var neighbors: [[Int]]
    var index: OccupancyIndex
    var chasms: [CGRect]
    var crosswalkSegments: [(CGPoint, CGPoint)]
    var bridgeSegments: [(CGPoint, CGPoint)]
    var nodeHash: NavGrid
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
        var point: CGPoint { CGPoint(x: x, y: y) }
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
    let plotBuckets: NavGrid
    let chasms: [CGRect]
    let deck: CGRect
    let deckLanding: CGRect
    let intersections: [CGPoint]
    let intersectionBuckets: NavGrid
    /// Paint centre lines, bucketed for crossing tests.
    let roadSegments: [CityRoadNetwork.Segment]
    let roadBuckets: NavGrid

    var nodes: [Draft] = []
    var links: [Link] = []
    var campSeats: [Int] = []
    var campLoops: [[Int]] = []
    var waterfront: [CityVoxelWaterfront.Stop: Int] = [:]
    var linkKeys = Set<UInt64>()
    var buckets = NavGrid(cell: 4)
    var adjacency: [[Int]] = []
    var adjacencyLinkCount = -1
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
        self.plotBuckets = NavGrid(cell: 8, rects: plots.lazy.map(\.rect))
        self.chasms = scape.plots.filter(\.isCivic).map {
            CGRect(x: $0.x - 4.5, y: $0.y - 4.5, width: $0.w + 9, height: $0.d + 9).insetBy(dx: -0.25, dy: -0.25)
        }
        self.deck = scape.bridgeDeck
        self.deckLanding = CityBridge.gradeBounds.insetBy(dx: -0.7, dy: -0.7)
        let roadSegments = scape.roadNetwork.segments
        let intersections = scape.roadNetwork.intersections.map(\.point)
            + roadSegments.flatMap { [$0.a, $0.b] } + [CityBridge.join]
        self.intersections = intersections
        self.intersectionBuckets = NavGrid(cell: 4, rects: intersections.lazy.map { CGRect(origin: $0, size: .zero) })
        self.roadSegments = roadSegments
        self.roadBuckets = NavGrid(cell: 6, rects: roadSegments.lazy.map { NavGrid.bounds($0.a, $0.b, padding: $0.half) })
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
        for road in roadSegments {
            let dx = road.b.x - road.a.x, dy = road.b.y - road.a.y
            let length = hypot(dx, dy)
            guard length > 0.05, road.hasSidewalks || road.layer == .country || road.layer == .civic else { continue }
            let tangent = CGPoint(x: dx / length, y: dy / length)
            let verge = road.half >= 1.5 ? CityRoadNetwork.sidewalkWidth(forHalf: road.half) - 0.16
                : CityRoadNetwork.landingOffset
            let offset = road.half + verge
            let spacing: CGFloat = road.half > 1 ? 4.2 : 4.8
            for side: CGFloat in [-1, 1] {
                let normal = CGPoint(x: -tangent.y * side, y: tangent.x * side)
                var previous: Int?
                var station: CGFloat = 0
                while true {
                    let point = CGPoint(x: road.a.x + tangent.x * station + normal.x * offset,
                                        y: road.a.y + tangent.y * station + normal.y * offset)
                    if let id = place(point, tangent: tangent, normal: normal) {
                        if let previous { connect(previous, id) }
                        previous = id
                    }
                    if station == length { break }
                    station = min(length, station + spacing)
                }
            }
        }
    }

    func place(_ point: CGPoint, tangent: CGPoint, normal: CGPoint) -> Int? {
        let shifts: [(CGFloat, CGFloat)] = [(0, 0), (0.55, 0), (-0.55, 0), (1.05, 0), (-1.05, 0),
                                            (0, 0.4), (0, 0.75), (0.6, 0.45), (-0.6, 0.45)]
        for (along, away) in shifts {
            let candidate = CGPoint(x: point.x + along * tangent.x + away * normal.x,
                                    y: point.y + along * tangent.y + away * normal.y)
            if let placed = accept(candidate) {
                return addNode(candidate, kind: placed.kind, z: placed.z, plotID: placed.plotID)
            }
        }
        return nil
    }

    func layCrosswalks() {
        layPaintedCrosswalks()
        layConnectorCrossings()
        for junction in scape.roadNetwork.intersections {
            let p = junction.point
            for (half, tangent, normal) in [
                (junction.horizontalHalf, CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1)),
                (junction.verticalHalf, CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 0)),
            ] where half < CityRoadNetwork.crosswalkMinimumHalfWidth {
                let reach = half + CityRoadNetwork.landingOffset
                let a = CGPoint(x: p.x + normal.x * reach, y: p.y + normal.y * reach)
                let b = CGPoint(x: p.x - normal.x * reach, y: p.y - normal.y * reach)
                guard let first = place(a, tangent: tangent, normal: normal),
                      let second = place(b, tangent: tangent, normal: CGPoint(x: -normal.x, y: -normal.y))
                else { continue }
                _ = tryConnect(first, second)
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
                        let candidate = CGPoint(x: origin.x + direction.x * distance + tangent.x * along,
                                                y: origin.y + direction.y * distance + tangent.y * along)
                        if inner.contains(candidate), accept(candidate) != nil { return candidate }
                    }
                }
            }
        }
        return [CGPoint(x: slab.midX, y: slab.maxY - 0.85), CGPoint(x: slab.maxX - 0.85, y: slab.midY),
                CGPoint(x: slab.minX + 0.85, y: slab.midY), CGPoint(x: slab.midX, y: slab.minY + 0.85)]
            .first { inner.contains($0) && accept($0) != nil }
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

    func linkCandidates<S: Sequence>(_ id: Int, candidates: S, limit: Int) -> Bool where S.Element == Int {
        let maximum = maxLink * maxLink
        let ranked = candidates.lazy.filter { $0 != id && !self.linkKeys.contains(self.pairKey(id, $0)) }
            .map { (self.dist2(id, $0), $0) }.filter { $0.0 <= maximum }.sorted { $0 < $1 }
        for (_, other) in ranked.prefix(limit) where tryConnect(id, other) || bend(id, other) { return true }
        return false
    }

    func linkNearby(_ id: Int, radius: CGFloat, kinds: Set<CityNavGraph.Kind>?, limit: Int,
                    required: [Bool]? = nil) -> Bool {
        linkCandidates(id, candidates: nearbyIDs(id, radius: radius).lazy.filter { other in
            (kinds?.contains(self.nodes[other].kind) ?? true) && (required.map { mask in
                mask.indices.contains(other) && mask[other]
            } ?? true)
        }, limit: limit)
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

    func dist2(_ a: Int, _ b: Int) -> CGFloat { NavGrid.distance2(nodes[a].point, nodes[b].point) }

    func compact(hub: Int?) -> NavBuilt {
        guard let hub, nodes.indices.contains(hub) else {
            return emptyBuilt()
        }
        let orderedKeep = component(of: hub).sorted()
        // A doorway that failed to join is dropped with its fragment. Re-home it
        // onto the nearest kept sidewalk/apron node inside the same plot so every
        // GPU plot still has a doorway on the hub component.
        let existingDoors = Set(orderedKeep.compactMap { nodes[$0].kind == .doorway ? nodes[$0].plotID : nil })
        var claimed = Set<Int>()
        for plot in plots where !plot.civic && !existingDoors.contains(plot.id) {
            // Hosts come from inside the slab only, so they already stand at
            // podium height; no street-level node is lifted onto the slab.
            if let host = nearestKeptNode(in: plot, orderedKeep: orderedKeep), !claimed.contains(host) {
                claimed.insert(host)
                nodes[host].kind = .doorway
                nodes[host].plotID = plot.id
            }
        }
        var remap = [Int](repeating: -1, count: nodes.count)
        let finalNodes = orderedKeep.enumerated().map { index, id in
            remap[id] = index
            let draft = nodes[id]
            return CityNavGraph.Node(id: index, x: draft.x, y: draft.y, z: draft.z, kind: draft.kind, plotID: draft.plotID)
        }
        var neighbors = Array(repeating: [Int](), count: finalNodes.count)
        var crosswalks: [(CGPoint, CGPoint)] = []
        var bridges: [(CGPoint, CGPoint)] = []
        for link in links {
            guard link.a < remap.count, link.b < remap.count else { continue }
            let a = remap[link.a]
            let b = remap[link.b]
            guard a >= 0, b >= 0, a != b else { continue }
            neighbors[a].append(b)
            neighbors[b].append(a)
            let pa = finalNodes[a].point, pb = finalNodes[b].point
            if link.kind == .crosswalk {
                crosswalks.append((pa, pb))
            }
            if link.kind == .bridge || finalNodes[a].kind == .bridge || finalNodes[b].kind == .bridge
                || finalNodes[a].kind == .transit || finalNodes[b].kind == .transit {
                bridges.append((pa, pb))
            }
        }
        for index in neighbors.indices { neighbors[index].sort() }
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
            nodeHash: NavGrid(cell: 8, rects: finalNodes.lazy.map { CGRect(origin: $0.point, size: .zero) }),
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
            nodeHash: NavGrid(cell: 8),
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
        buckets.append(id, in: CGRect(origin: point, size: .zero))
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
        checkedSegment(a, b) { point in
            guard !containsChasm(point) else { return false }
            let hit = index.hit(point)
            guard !hit.hard else { return false }
            if kind == .bridge { return true }
            if hit.river, kind != .waterfront || CityVoxelWaterfront.walkingSurface(at: point) == nil { return false }
            return !(hit.road || hit.avenue || hit.intersection) || kind == .crosswalk
        }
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
        var hits = Set<Int>()
        roadBuckets.visit(NavGrid.bounds(a, b, padding: 3.5)) {
            hits.insert($0)
            return true
        }
        return hits.sorted()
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

    func segmentHit(_ a: CGPoint, _ b: CGPoint) -> HitMask { index.hit(from: a, to: b) }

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
        plotBuckets[point].first(where: { plots[$0].rect.contains(point) }).map { plots[$0] }
    }

    func plazaPlot(near point: CGPoint) -> String? { plot(at: point)?.id }

    func nearIntersection(_ point: CGPoint, radius: CGFloat) -> Bool {
        !intersectionBuckets.visit(NavGrid.bounds(point, point, padding: radius)) {
            NavGrid.distance2(intersections[$0], point) > radius * radius
        }
    }

    func nearestExisting(_ point: CGPoint, radius: CGFloat) -> Int? {
        nearestExistingList(point, radius: radius).min {
            (NavGrid.distance2(nodes[$0].point, point), $0) < (NavGrid.distance2(nodes[$1].point, point), $1)
        }
    }

    func nearbyIDs(_ id: Int, radius: CGFloat) -> [Int] {
        nearestExistingList(nodes[id].point, radius: radius)
    }

    func nearestExistingList(_ point: CGPoint, radius: CGFloat) -> [Int] {
        var result: [Int] = []
        buckets.visit(NavGrid.bounds(point, point, padding: radius)) {
            if NavGrid.distance2(nodes[$0].point, point) <= radius * radius { result.append($0) }
            return true
        }
        return result
    }

    func degrees() -> [Int] { cachedAdjacency().map(\.count) }

    func cachedAdjacency() -> [[Int]] {
        if adjacencyLinkCount != links.count || adjacency.count != nodes.count {
            adjacency = Array(repeating: [], count: nodes.count)
            for link in links {
                adjacency[link.a].append(link.b)
                adjacency[link.b].append(link.a)
            }
            adjacencyLinkCount = links.count
        }
        return adjacency
    }

    func componentLists() -> [[Int]] {
        let adjacency = cachedAdjacency()
        var seen = [Bool](repeating: false, count: adjacency.count)
        var components: [[Int]] = []
        for start in adjacency.indices where !seen[start] {
            components.append(Self.component(from: start, adjacency: adjacency, seen: &seen))
        }
        return components
    }

    func component(of start: Int) -> [Int] {
        let adjacency = cachedAdjacency()
        var seen = [Bool](repeating: false, count: adjacency.count)
        return Self.component(from: start, adjacency: adjacency, seen: &seen)
    }

    private static func component(from start: Int, adjacency: [[Int]], seen: inout [Bool]) -> [Int] {
        var stack = [start], component: [Int] = []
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

}
