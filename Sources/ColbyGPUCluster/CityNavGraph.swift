import CoreGraphics
import Foundation
import os

struct PlanQueue: Sendable {
    private var pending: [UInt32] = [], head = 0, waiting = Set<UInt32>(), admitted = Set<UInt32>()
    private(set) var searches = 0, tick = -1
    mutating func begin(_ step: Int) { guard tick != step else { return }
        tick = step; searches = 0; admitted.removeAll(keepingCapacity: true)
        guard head < pending.count else { return }
        let end = min(head + 12, pending.count)
        admitted.formUnion(pending[head..<end]); waiting.subtract(admitted)
        head = end
        if head == pending.count { pending.removeAll(keepingCapacity: true); head = 0 }
        else if head >= pending.count - head { pending.removeFirst(head); head = 0 } }
    mutating func admit(_ id: UInt32) -> Bool {
        if admitted.remove(id) != nil || searches + admitted.count < 12 && pending.isEmpty { searches += 1; return true }
        if waiting.insert(id).inserted { pending.append(id) }; return false } }

struct FlowCache: Sendable {
    // Each LRU entry owns one resumable reverse Dijkstra. A stale entry served while
    // the build budget is spent must continue using the graph and hazards it was born with.
    struct Field: Sendable {
        private struct State: Sendable {
            var work = CityPathGraph.SearchScratch()
            var expand: (@Sendable (inout CityPathGraph.SearchScratch, Int?) -> Void)?
            var next: [Int32] = [], dist: [Float] = []
            mutating func resolve(_ node: Int?) {
                guard let expand else { return }
                if let node, let head = work.heap.first, work.distances[node] <= head.g { return }
                expand(&work, node)
                guard work.heap.isEmpty else { return }
                // Compact a finished field and release the captured snapshot and heap.
                let root = work.parents.count - 1
                next = (0..<root).map { i in work.parents[i].map { Int32($0 == root ? i : $0) } ?? -1 }
                dist = work.distances.dropLast().map(Float.init)
                self.expand = nil
                work = .init()
            }
            func hop(_ i: Int) -> Int? {
                if expand == nil { return next[i] < 0 ? nil : Int(next[i]) }
                guard let parent = work.parents[i] else { return nil }
                return parent == work.parents.count - 1 ? i : parent
            }
        }
        private let state: OSAllocatedUnfairLock<State>
        fileprivate init(_ graph: CityPathGraph, seeds: [Int], allowing: @escaping @Sendable (CGPoint, CGPoint) -> Bool) {
            let points = graph.nodes, edges = graph.neighbors, root = points.count
            state = OSAllocatedUnfairLock(initialState: State(expand: { work, node in
                let start = work.distances.isEmpty ? root : nil
                _ = CityPathGraph.search(count: root + 1, from: start, scratch: &work, reuse: false,
                    neighbors: { $0 == root ? seeds : edges[$0] }, cost: { a, b in
                        (b, a == root ? 0 : points[b].point.cityDistance(points[a].point))
                    }, estimate: { _ in 0 }, goal: { _ in false }, allowed: { a, b in
                        if a == root { return true }
                        let p = points[b].point, q = points[a].point
                        return points[a].airLink(to: points[b]) ? allowing(p, p) && allowing(q, q) : allowing(p, q)
                    }, through: node, nonnegativeTarget: { $0 })
            }))
        }
        var next: [Int32] { state.withLock { $0.resolve(nil); return $0.next } }
        var dist: [Float] { state.withLock { $0.resolve(nil); return $0.dist } }
        func hop(_ i: Int) -> Int? { state.withLock { $0.resolve(i); return $0.hop(i) } }
        func destination(_ start: Int) -> Int? {
            state.withLock { field in
                field.resolve(start)
                var i = start
                while let j = field.hop(i) { if i == j { return i }; i = j }
                return nil
            }
        }
    }
    private var fields: [FlowClass: Field] = [:], order: [FlowClass] = [], stale = Set<FlowClass>()
    private(set) var builds = 0
    mutating func begin() { builds = 0 }
    mutating func invalidate() { stale.formUnion(fields.keys) }
    /// Touches `key` in LRU order. `.some` means no build is due (a fresh entry, or this tick's build budget is spent),
    /// so per-hop callers can skip assembling sources and edge predicates; `nil` means `field` would rebuild.
    mutating func cached(_ key: FlowClass) -> Field?? {
        if order.last != key, let i = order.firstIndex(of: key) { order.remove(at: i); order.append(key) }
        let field = fields[key]
        return builds == 2 || field != nil && (stale.isEmpty || !stale.contains(key)) ? .some(field) : nil }
    mutating func field(_ key: FlowClass, graph g: CityPathGraph, sources: () -> [Int],
                        allowing: @escaping @Sendable (CGPoint, CGPoint) -> Bool) -> Field? {
        if let hit = cached(key) { return hit }
        let result = Field(g, seeds: sources(), allowing: allowing)
        if fields[key] == nil {
            if order.count == 64 { let evicted = order.removeFirst(); fields[evicted] = nil; stale.remove(evicted) }
            order.append(key) }
        fields[key] = result; stale.remove(key); builds += 1; return result } }
extension CityPathGraph {
    struct SearchResult { let distances: [CGFloat], parents: [Int?], destination: Int?
        func ancestors(from node: Int) -> some Sequence<Int> { sequence(first: node) { parents[$0] } } }
    struct SearchScratch: Sendable {
        fileprivate var distances: [CGFloat] = [], parents: [Int?] = [], touched: [Int] = []
        fileprivate var heap: [(f: CGFloat, id: Int, g: CGFloat)] = []
    }
    static func search<Edge>(count: Int, from start: Int, neighbors: (Int) -> [Edge], cost: (Int, Edge) -> (Int, CGFloat)?,
                             estimate: (Int) -> CGFloat = { _ in 0 }, goal: (Int) -> Bool = { _ in false },
                             allowed: (Int, Edge) -> Bool = { _, _ in true }) -> SearchResult {
        var work = SearchScratch()
        let end = search(count: count, from: start, scratch: &work, reuse: false, neighbors: neighbors, cost: cost,
                         estimate: estimate, goal: goal, allowed: allowed)
        return .init(distances: work.distances, parents: work.parents, destination: end) }
    fileprivate static func search<Edges: Sequence>(count: Int, from start: Int?, scratch: inout SearchScratch, reuse: Bool,
                                                    neighbors: (Int) -> Edges, cost: (Int, Edges.Element) -> (Int, CGFloat)?,
                                                    estimate: (Int) -> CGFloat, goal: (Int) -> Bool,
                                                    allowed: (Int, Edges.Element) -> Bool = { _, _ in true },
                                                    through: Int? = nil, limit: CGFloat = .infinity,
                                                    nonnegativeTarget: (Edges.Element) -> Int? = { _ in nil }) -> Int? {
        if let start {
            if scratch.distances.count != count {
                scratch.distances = Array(repeating: .infinity, count: count)
                scratch.parents = Array(repeating: nil, count: count)
            } else {
                for id in scratch.touched { scratch.distances[id] = .infinity; scratch.parents[id] = nil } }
            scratch.touched.removeAll(keepingCapacity: true)
            scratch.heap.removeAll(keepingCapacity: true)
            scratch.heap.append((estimate(start), start, 0))
            if reuse { scratch.touched.append(start) }
            scratch.distances[start] = 0
        }
        while let item = scratch.heap.first {
            // For Dijkstra only: no remaining nonnegative edge can strictly improve the
            // requested distance. Leave even the first equal-cost item in place for resume.
            if let through, item.g >= scratch.distances[through] { return through }
            let tail = scratch.heap.removeLast()
            if !scratch.heap.isEmpty {
                var i = 0
                while i * 2 + 1 < scratch.heap.count {
                    let left = i * 2 + 1, right = left + 1
                    let child = right < scratch.heap.count && (scratch.heap[right].f, scratch.heap[right].id) < (scratch.heap[left].f, scratch.heap[left].id) ? right : left
                    guard (scratch.heap[child].f, scratch.heap[child].id) < (tail.f, tail.id) else { break }
                    scratch.heap[i] = scratch.heap[child]
                    i = child }
                scratch.heap[i] = tail }
            guard item.g == scratch.distances[item.id] else { continue }
            if goal(item.id) { return item.id }
            for edge in neighbors(item.id) {
                if let to = nonnegativeTarget(edge), item.g >= scratch.distances[to] { continue }
                guard let (next, weight) = cost(item.id, edge) else { continue }
                let distance = item.g + weight
                // A rejected relaxation cannot change parents, even if the link is open.
                guard distance <= limit, distance < scratch.distances[next], allowed(item.id, edge) else { continue }
                if reuse, scratch.distances[next] == .infinity { scratch.touched.append(next) }
                let f = distance + estimate(next)
                scratch.distances[next] = distance
                scratch.parents[next] = item.id
                var i = scratch.heap.count
                scratch.heap.append((f, next, distance))
                while i > 0 {
                    let parent = (i - 1) / 2
                    guard (f, next) < (scratch.heap[parent].f, scratch.heap[parent].id) else { break }
                    scratch.heap[i] = scratch.heap[parent]
                    i = parent }
                scratch.heap[i] = (f, next, distance) } }
        return nil } }

extension WorldSpace.Hazards {
    func allowsLink(_ p: CityPathGraph.Node, _ q: CityPathGraph.Node) -> Bool {
        if p.airLink(to: q) { return canTraverse(from: p.point, to: p.point) && canTraverse(from: q.point, to: q.point) }
        return canTraverse(from: p.point, to: q.point) }
}

extension WorldSpace {
struct Grid: Sendable {
    typealias Cell = WorldSpace.Tile
    let pitch: CGFloat
    private var cells: [Cell: [Int]] = [:]
    init(_ pitch: CGFloat) { self.pitch = pitch }
    func cell(_ p: CGPoint) -> Cell { .init(x: Int(floor(p.x / pitch)), y: Int(floor(p.y / pitch))) }
    subscript(_ key: Cell) -> [Int] { cells[key] ?? [] }
    mutating func insert(_ id: Int, _ rect: CGRect) { let lo = cell(rect.origin), hi = cell(rect.cityEnd)
        for x in lo.x...hi.x { for y in lo.y...hi.y { cells[Cell(x: x, y: y), default: []].append(id) } } }
    mutating func insert(_ id: Int, at point: CGPoint) { cells[cell(point), default: []].append(id) }
    func visit(_ a: CGPoint, _ b: CGPoint, margin: CGFloat = 0, until match: (Int) -> Bool) -> Bool {
        if a == b, margin == 0 { return self[cell(a)].contains(where: match) }
        let lo = cell(.init(x: min(a.x, b.x) - margin, y: min(a.y, b.y) - margin))
        let hi = cell(.init(x: max(a.x, b.x) + margin, y: max(a.y, b.y) + margin))
        for x in lo.x...hi.x { for y in lo.y...hi.y where self[.init(x: x, y: y)].contains(where: match) { return true } }
        return false }
}

}

/// One writer per world. A survey is built before the terrain can be graded;
/// readers get value snapshots, never an alias to the mutable routing state.
final class WorldNavigation {
    private(set) var graph: CityPathGraph
    private var fitted = false

    init(scape: CityScape, occupancy: WorldSpace.Statics, land: CGRect,
         camps: [CitySceneStaticPaths.Campground], hospitals: [CityHospitalSite]) {
        graph = CityPathGraph(scape: scape, occupancy: occupancy, groundBounds: land,
                              campgrounds: camps, hospitals: hospitals)
    }
    func finish(_ occupancy: WorldSpace.Statics, depot: CityPathGraph.Depot) -> CityPathGraph {
        graph.installGround(occupancy, depot: depot)
        return graph
    }
    init(survey: CityPathGraph) { graph = survey }

    /// The first collision envelope is available only after the building plans
    /// have been placed. Never refit for a camera change or a street closure.
    @discardableResult
    func update(_ closures: WorldSpace.Closures, state: @autoclosure () -> WorldState? = nil) -> Bool {
        if !fitted, let state = state(), !state.motion.boxes.isEmpty || !state.field.streetSolids.footprints.isEmpty {
            graph.fitFrontages(state.snapshot())
            fitted = true
            graph.setDynamicClosures(closures)
            return true
        }
        return graph.setDynamicClosures(closures)
    }
}

struct CityPathGraph: Sendable {
    let network: CityRoadNetwork
    private(set) var depotRoutes: Depot?
    enum Kind: String, Sendable, Hashable { case sidewalk, crosswalk, apron, doorway, park, bridge, transit, islandLanding, waterfront, deck, deckPad }
    struct Node: Sendable, Equatable { let id: Int, point: CGPoint, z: CGFloat
        var kind: Kind, plotID: String?
        /// W41 §4.2: the `WorldField` ordinal of the island this node rides on (0 on the mainland). Its live z is
        /// `plotZ[deckOrd] + tilt·(p − centre)`; the stored `z` is the idle deck height for static consumers.
        var deckOrd: UInt16 = 0
        var x: CGFloat { point.x }
        var y: CGFloat { point.y }
        func airLink(to other: Node) -> Bool { (deckOrd == 0) != (other.deckOrd == 0) } }
    static let blockers: [WorldSpace.Statics.Tag: CGFloat] = [
        .road: 0.05, .avenue: 0.05, .intersection: 0, .river: 0, .building: 0.08, .shop: 0.16,
        .hospital: 0.08, .accretion: 0.1,
        .tree: 0.10, .lamp: 0.10, .prop: 0.16, .fixture: 0.16, .parkedCar: 0.05, .campground: 0.28, .terrain: 0.08, .activity: 0.25, ]
    static let hardTags = Set(blockers.keys).subtracting([.road, .avenue, .intersection, .river])
    static func buildingYard(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX + r.width * 0.76, y: r.minY + r.height * 0.4, width: r.width * 0.24 + 0.5, height: r.height * 0.6 + 0.75) }

    private(set) var nodes: [Node] = []
    private var links: [[Int]] = [], openLinks: [[Int]]?
    var neighbors: [[Int]] { openLinks ?? links }
    private(set) var campSeats: [Int] = [], campLoops: [[Int]] = [], waterfront: [CityVoxelWaterfront.Stop: Int] = [:]
    private(set) var transitHub: Int?
    private var doors: [String: Int] = [:], landings: [String: Int] = [:], pads: [String: Int] = [:], grid = WorldSpace.Grid(4), stripeGrid = WorldSpace.Grid(6)
    private var stripes: [(CGPoint, CGPoint, CGFloat)] = [], decks: [CGRect] = []
    private(set) var closures = WorldSpace.Closures.empty
    private var edgeGrid = WorldSpace.Grid(6), vehicleGrid = WorldSpace.Grid(6)
    private var vehicleEdges: [(a: CGPoint, b: CGPoint, half: CGFloat)] = []
    private var surface: WorldSpace.Statics
    private let bounds: CGRect
    init(network: CityRoadNetwork, closures: WorldSpace.Closures = .empty) {
        (self.network, self.closures, surface, bounds, depotRoutes) = (network, closures, .init(), .null, nil) }
    init(scape: CityScape, occupancy: WorldSpace.Statics, groundBounds: CGRect, campgrounds: [CitySceneStaticPaths.Campground] = [],
         hospitals: [CityHospitalSite] = []) {
        network = scape.roadNetwork
        (surface, bounds) = (occupancy, groundBounds.cityInset(-1))
        build(scape, campgrounds: campgrounds, hospitals: hospitals)
        reindexFootEdges()
        // Vehicle routes are generated on demand. Index their swept street/parking envelopes
        // rather than enumerating every possible turn and parking route.
        Self.visitRoadEnvelopes(in: network) { a, b, half in indexVehicleEdge(a, b, half: half) }
        for lot in scape.parkingLots {
            indexVehicleEdge(lot.roadAccess, lot.aisleEntrance, half: 0.5 * min(lot.drivewayRect.width, lot.drivewayRect.height))
            indexVehicleEdge(lot.aisleEntrance, CGPoint(x: lot.aisleRect.maxX, y: lot.aisleRect.midY), half: 0.5 * lot.aisleRect.height)
            for stall in lot.stalls {
                indexVehicleEdge(CGPoint(x: stall.center.x, y: lot.aisleRect.midY), stall.center,
                                 half: 0.5 * min(stall.rect.width, stall.rect.height)) } } }

    // Foot routes determine the grade. The final forest and apron depend on
    // that grade; install them without regenerating or renumbering the routes.
    fileprivate mutating func installGround(_ occupancy: WorldSpace.Statics, depot: Depot) {
        surface = occupancy
        depotRoutes = depot
    }

    // The atlas knows lot outlines, but only the installed building plan includes
    // stoops and façade details. Fit the *anchors*, not just the links: no corner
    // detour can finish inside a swept solid. Keep all authored node identities.
    fileprivate mutating func fitFrontages(_ world: WorldSnapshot) {
        let radius = CGFloat(Locomotion.Kind.civilian.trait.radius)
        var changed = false
        for i in nodes.indices {
            let n = nodes[i]
            guard n.deckOrd == 0, n.kind == .doorway || n.kind == .apron || n.kind == .park || n.kind == .sidewalk || n.kind == .crosswalk else { continue }
            let p = SIMD3(Float(n.x), Float(n.y), Float(n.z))
            guard !world.motion.walkable(from: p, to: p, field: world.field) else { continue }
            var best: CGPoint?, distance = n.kind == .crosswalk ? 0.42 : 4 * radius
            func consider(_ q: CGPoint) {
                let d = n.point.cityDistance(q)
                guard d < distance, bounds.contains(q), walkable(q) else { return }
                let foot = SIMD3(Float(q.x), Float(q.y), p.z)
                let support = world.motion.support(foot, world.field)
                guard support.surface == .ground, abs(support.z - p.z) < 0.01,
                      world.motion.walkable(from: foot, to: foot, field: world.field) else { return }
                best = q; distance = d
            }
            func fit(_ box: CityWorldBox) {
                let r = box.footprint.cityInset(-0.31)
                guard r.contains(n.point), box.minZ <= n.z + 0.55, box.maxZ > n.z + 0.001 else { return }
                consider(.init(x: r.minX, y: n.y)); consider(.init(x: r.maxX, y: n.y))
                consider(.init(x: n.x, y: r.minY)); consider(.init(x: n.x, y: r.maxY))
                for corner in r.cityCorners { consider(corner) }
            }
            let area = n.point.citySquare(2 * radius)
            world.motion.nearby(area) { _, box in fit(box) }
            world.field.streetSolids.visit(area) { f in fit(f.rect.cityBox(0, 1.5)); return false }
            guard let best else { continue }
            nodes[i] = .init(id: i, point: best, z: n.z, kind: n.kind, plotID: n.plotID)
            changed = true
        }
        if changed {
            grid = WorldSpace.Grid(4)
            for n in nodes { grid.insert(n.id, at: n.point) }
        }
        fitWalkLinks(world)
        reindexFootEdges()
        let active = closures
        if !active.isEmpty { setDynamicClosures(.empty); setDynamicClosures(active) }
    }

    // A path admitted for a point can be too narrow for a walker. Prefer the
    // connected network of clear sweeps; only leave an obstructed link to the
    // corner solver when it is the sole connection to an authored destination.
    private mutating func fitWalkLinks(_ world: WorldSnapshot) {
        var parent = Array(nodes.indices), blocked: [(Int, Int)] = []
        func root(_ i: Int) -> Int {
            var j = i
            while parent[j] != j { parent[j] = parent[parent[j]]; j = parent[j] }
            return j
        }
        func clear(_ a: Node, _ b: Node) -> Bool {
            world.motion.walkable(from: .init(Float(a.x), Float(a.y), Float(a.z)),
                                  to: .init(Float(b.x), Float(b.y), Float(b.z)), field: world.field)
        }
        for a in nodes {
            for j in links[a.id] where j > a.id {
                let b = nodes[j]
                if a.deckOrd != 0 || b.deckOrd != 0 || clear(a, b) {
                    let u = root(a.id), v = root(j)
                    parent[v] = u
                } else { blocked.append((a.id, j)) }
            }
        }
        // Repair narrow bridges at construction, not on each resident's
        // approach. In particular a tree can pinch off an entire plot's exit.
        for (i, j) in blocked {
            let u = root(i), v = root(j)
            if u != v {
                let a = nodes[i], b = nodes[j]
                let start = SIMD3(Float(a.x), Float(a.y), Float(a.z))
                let end = SIMD3(Float(b.x), Float(b.y), Float(b.z))
                parent[v] = u
                guard let turns = footDetour(from: start, to: end, world: world, hazards: .init(), onDeck: false) else { continue }
                var prior = i
                for turn in turns.reversed() {
                    let p = CGPoint(city: turn)
                    let next = insertNode(p, z: CGFloat(turn.z), kind: .sidewalk, plot: surface.plot(p))
                    links[prior].append(next); links[next].append(prior)
                    prior = next
                }
                links[prior].append(j); links[j].append(prior)
            }
            links[i].removeAll { $0 == j }
            links[j].removeAll { $0 == i }
        }
    }

    /// Rebuild after adding or compacting the foot graph; closures do not change the index.
    mutating func reindexFootEdges() {
        edgeGrid = WorldSpace.Grid(6)
        for i in links.indices { for j in links[i] where i < j {
            edgeGrid.insert(i, .citySpan(nodes[i].point, nodes[j].point)) } } }

    private static func visitRoadEnvelopes(in network: CityRoadNetwork, _ visit: (CGPoint, CGPoint, CGFloat) -> Void) {
        for road in network.segments { visit(road.a, road.b, road.half) }
        for j in network.intersections { visit(j.point, j.point, hypot(j.horizontalHalf, j.verticalHalf)) }
    }

    private mutating func indexVehicleEdge(_ a: CGPoint, _ b: CGPoint, half: CGFloat) {
        vehicleGrid.insert(vehicleEdges.count, CGRect.citySpan(a, b).cityInset(-half))
        vehicleEdges.append((a, b, half)) }

    /// Walking routes can cross a road; a staffed post must leave the entire
    /// driving envelope clear, including crosswalks, driveways and parking aisles.
    func clearsVehicleLanes(at p: CGPoint, radius: CGFloat) -> Bool {
        !vehicleGrid.visit(p, p, margin: radius) { i in
            let edge = vehicleEdges[i]
            return cityPointSegmentDistance(p, edge.a, edge.b) < edge.half + radius
        }
    }

    /// Distance to open foot edges, conservatively reduced by any nearby vehicle envelope.
    /// A finite `limit` asks only whether the required local clearance has been reached.
    func clearance(at p: CGPoint, upTo limit: CGFloat = .infinity) -> CGFloat {
        let edges = neighbors
        var best = limit
        @discardableResult func include(_ a: CGPoint, _ b: CGPoint, _ half: CGFloat) -> Bool {
            best = min(best, max(0, cityPointSegmentDistance(p, a, b) - half))
            return best == 0
        }
        func foot(_ i: Int) -> Bool {
            guard nodes[i].deckOrd == 0 else { return false }
            let a = nodes[i].point
            return edges[i].contains { i < $0 && nodes[$0].deckOrd == 0 && include(a, nodes[$0].point, 0) }
        }
        func vehicle(_ i: Int) -> Bool {
            let edge = vehicleEdges[i]
            return include(edge.a, edge.b, edge.half)
        }
        // The lightweight network-only initializer does not pay the indexing cost.
        if vehicleEdges.isEmpty {
            Self.visitRoadEnvelopes(in: network) { include($0, $1, $2) }
            if best == 0 { return 0 }
        }
        let reach = min(limit, edgeGrid.pitch)
        if edgeGrid.visit(p, p, margin: reach, until: foot) ||
            vehicleGrid.visit(p, p, margin: reach, until: vehicle) { return 0 }
        // Far-away exact queries are uncommon; placement always supplies a local radius.
        if best > reach {
            for i in nodes.indices where foot(i) { return 0 }
            for i in vehicleEdges.indices where vehicle(i) { return 0 } }
        return best }

    @discardableResult fileprivate mutating func setDynamicClosures(_ next: WorldSpace.Closures) -> Bool { guard next != closures else { return false }
        (closures, openLinks) = (next, nil)
        guard !next.isEmpty, !links.isEmpty else { return true }
        var affected = Set<Int>()
        for rect in next.footprints where !rect.isEmpty {
            _ = edgeGrid.visit(rect.origin, rect.cityEnd) { affected.insert($0); return false } }
        var masked = links
        for i in affected { let a = nodes[i].point
            for j in links[i] where i < j && !isAir(i, j) && !permits(a, nodes[j].point) {
                masked[i].removeAll { $0 == j }
                masked[j].removeAll { $0 == i } } }
        openLinks = masked
        return true }
    var hasClosures: Bool { !closures.isEmpty }
    func permits(_ a: CGPoint, _ b: CGPoint, exiting: Bool = false) -> Bool { !closures.blocks(a, b, exiting: exiting) }
    func doorway(forPlot id: String) -> Int? { doors[id] }
    enum Surface: Sendable { case sidewalk, crosswalk, lane, turn, parking, curb, doorway, park, deck, water, air
        enum Control { case unrestricted, crossing, intersection, yield }
        var control: Control { switch self {
            case .lane, .turn: .intersection
            case .parking, .curb, .water: .yield
            case .air, .deck: .unrestricted
            default: .crossing } }
        var speedLimit: CGFloat { switch self {
            case .air: 14
            case .lane, .turn, .parking: CGFloat(Locomotion.Kind.car.vmax)
            default: .infinity } }
    }
    // Do not cache endpoint-derived metadata separately from the adjacency: a deck moves with its plot.
    static let walkMode: UInt8 = 1, passengerMode: UInt8 = 2, shuttleMode: UInt8 = 4
    func isAir(_ i: Int, _ j: Int) -> Bool { nodes[i].airLink(to: nodes[j]) }
    func traversal(_ i: Int, _ j: Int) -> Surface {
        if isAir(i, j) { return .air }
        let a = nodes[i], b = nodes[j]
        if a.deckOrd != 0 { return .deck }
        if a.kind == .crosswalk || b.kind == .crosswalk { return .crosswalk }
        if a.kind == .doorway || b.kind == .doorway { return .doorway }
        if a.kind == .apron || b.kind == .apron { return .curb }
        if a.kind == .park || b.kind == .park { return .park }
        return .sidewalk }
    func mode(_ i: Int, _ j: Int) -> UInt8 {
        isAir(i, j) ? Self.passengerMode | Self.shuttleMode : nodes[i].kind == .deckPad || nodes[j].kind == .deckPad ? Self.walkMode | Self.passengerMode : Self.walkMode }
    func deckPad(forPlot id: String) -> Int? { pads[id] }
    func islandLanding(forPlot id: String) -> Int? { landings[id] }
    func polyline(_ path: [Int]) -> [CGPoint] { path.map { nodes[$0].point } }
    func nearestNode(to p: CGPoint, kinds: Set<Kind>? = nil) -> Int? {
        nearestNode(to: p, radius: nil) { kinds?.contains($0.kind) != false && permits($0.point, $0.point) }
    }
    // Only pure predicates may opt into a local first pass: others touch the flow LRU in grid order.
    func nearestNode(to p: CGPoint, within radius: CGFloat, nearFirst: Bool = false, where allows: (Node) -> Bool) -> Int? {
        nearestNode(to: p, radius: radius, nearFirst: nearFirst) { permits($0.point, $0.point) && allows($0) }
    }
    private func nearestNode(to p: CGPoint, radius: CGFloat?, nearFirst: Bool = false, accepts: (Node) -> Bool) -> Int? {
        guard !nodes.isEmpty else { return nil }
        var best = (radius ?? CGFloat.infinity, Int.max)
        func rank(_ id: Int) { let n = nodes[id], candidate = (p.cityDistance(n.point), id)
            if candidate < best, accepts(n) { best = candidate } }
        if let radius {
            if nearFirst, radius > grid.pitch {
                _ = grid.visit(p, p, margin: grid.pitch) { rank($0); return false }
                if best.0 < grid.pitch { return best.1 }
            }
            _ = grid.visit(p, p, margin: radius) { rank($0); return false }
        } else {
            let center = grid.cell(p)
            func visit(_ x: Int, _ y: Int) { for id in grid[.init(x: center.x + x, y: center.y + y)] { rank(id) } }
            visit(0, 0)
            for ring in 1..<80 { for x in -ring...ring { visit(x, -ring); visit(x, ring) }
                for y in (-ring + 1)..<ring { visit(-ring, y); visit(ring, y) }
                if best.0 < CGFloat(ring) * grid.pitch { break } }
            if best.1 == Int.max { for id in nodes.indices { rank(id) } }
        }
        return best.1 == Int.max ? nil : best.1
    }
    // Static links can outlive a particular pavilion, stair or district frontage. Route
    // the obstructed leg around its actual swept corners, not through a smaller collider.
    // Return intermediate points as a stack; the original controller owns the destination.
    func footDetour(from p: SIMD3<Float>, to q: SIMD3<Float>, world: WorldSnapshot,
                    hazards: WorldSpace.Hazards, onDeck: Bool, vehicle: Locomotion.VehicleHull? = nil) -> [SIMD3<Float>]? {
        let a = CGPoint(city: p), b = CGPoint(city: q), radius = CGFloat(Locomotion.Kind.civilian.trait.radius)
        let clearance: CGFloat = 0.31, bounds = CGRect.citySpan(a, b).cityInset(-6 * radius)
        var points = [p, q]
        // A car can cover a sidewalk link without closing the entire street.
        // Use its oriented corners, not another approach to the same bumper.
        if let vehicle {
            for sign: CGFloat in [-1, 1] {
                let end = vehicle.center.cityShift(vehicle.heading, sign * (vehicle.style.length / 2 + clearance))
                for side: CGFloat in [-1, 1] {
                    let c = end.cityShift(vehicle.heading.cityNormal, side * (vehicle.style.width / 2 + clearance))
                    let s = SIMD3(Float(c.x), Float(c.y), p.z)
                    if world.motion.walkable(from: s, to: s, field: world.field), world.motion.standable(s, world.field) {
                        points.append(s)
                    }
                }
            }
        }
        func corners(_ box: CityWorldBox) {
            guard box.minZ <= CGFloat(max(p.z, q.z)) + 0.55, box.maxZ > CGFloat(min(p.z, q.z)) + 0.001 else { return }
            for c in box.footprint.cityInset(-clearance).cityCorners where bounds.contains(c) || c.cityDistance(a) + c.cityDistance(b) <= bounds.width + bounds.height + clearance * 2 {
                var s = SIMD3(Float(c.x), Float(c.y), p.z)
                let support = world.motion.support(s, world.field)
                guard support.surface == .ground, abs(support.z - p.z) <= Locomotion.Kind.civilian.trait.stepH else { continue }
                s.z = support.z
                if world.motion.walkable(from: s, to: s, field: world.field), !points.contains(s) { points.append(s) }
            }
        }
        world.motion.nearby(bounds) { _, box in corners(box) }
        world.field.streetSolids.visit(bounds) { f in
            if f.rect.intersects(bounds) { corners(f.rect.cityBox(0, 1.5)) }
            return false
        }
        for site in world.field.districtSolids.footprints where site.rect.intersects(bounds) {
            corners(site.rect.cityBox(0, site.tag == .hospital ? 8.4 : 1.5))
        }
        for pier in world.motion.gatePiers where pier.intersects(bounds) { corners(pier.cityBox(0, 2.6)) }
        for wall in world.motion.barriers where wall.footprint.intersects(bounds) { corners(wall) }
        guard points.count > 2 else { return nil }
        let indices = Array(points.indices)
        let tree = Self.search(count: points.count, from: 0, neighbors: { _ in indices }, cost: { i, j in
            guard i != j, j != 0, !(i == 0 && j == 1) else { return nil }
            return (j, CGPoint(city: points[i]).cityDistance(CGPoint(city: points[j])))
        }, estimate: { CGPoint(city: points[$0]).cityDistance(b) }, goal: { $0 == 1 }, allowed: { i, j in
            let u = CGPoint(city: points[i]), v = CGPoint(city: points[j])
            return vehicle?.crosses(points[i], points[j], radius: Float(radius) + 0.01) != true
                && permits(u, v, exiting: i == 0) && hazards.canTraverse(from: u, to: v)
                && world.motion.walkable(from: points[i], to: points[j], field: world.field)
                && (onDeck || !surface.blocks(u, v, by: [.road, .river]) || walkable(u, v))
        })
        guard tree.destination != nil else { return nil }
        return tree.ancestors(from: 1).dropFirst().compactMap { $0 == 0 ? nil : points[$0] }
    }
    func path(from start: Int, to goal: Int, allowingEdge: ((Node, Node) -> Bool)? = nil) -> [Int]? {
        guard nodes.indices.contains(goal), nodes.indices.contains(start), permits(nodes[start].point, nodes[start].point) else { return nil }
        let target = nodes[goal].point, edges = neighbors
        let tree = Self.search(count: nodes.count, from: start, neighbors: { edges[$0] }, cost: { i, j in
            allowingEdge?(nodes[i], nodes[j]) == false ? nil : (j, nodes[i].point.cityDistance(nodes[j].point))
        }, estimate: { nodes[$0].point.cityDistance(target) }, goal: { $0 == goal })
        guard tree.destination != nil else { return nil }
        return tree.ancestors(from: goal).reversed() }

    // One lazy row per expanded node, in the exact order of the current open adjacency.
    // Lengths last until a frontage or closure changes; access is directed and lasts only
    // for one installed hazard snapshot. Walker-specific exclusions never enter this cache.
    struct WalkLinks {
        fileprivate struct Row {
            var first = -1, goal = -1, estimate: CGFloat = 0, reached = 0
        }
        fileprivate var rows: [Row] = [], links: [(to: Int, length: CGFloat, access: Int)] = []
        fileprivate var epoch = 1, reach = 1
        mutating func invalidateGraph() {
            rows.removeAll(keepingCapacity: true)
            links.removeAll(keepingCapacity: true)
            epoch = 1; reach = 1 }
        // An exhausted search proves none of its reached nodes can lead outside the
        // set, even with directional hazards. Never retain the mutable distance buffer.
        mutating func invalidateReach() {
            if reach == Int.max {
                for i in rows.indices { rows[i].reached = 0 }
                reach = 1
            } else { reach += 1 }
        }
        func unreachable(from start: Int, to goal: Int) -> Bool {
            !rows.isEmpty && rows[start].reached == reach && rows[goal].reached != reach
        }
        mutating func invalidateHazards() {
            if epoch == Int.max { invalidateGraph() } else { epoch += 1 } }
        fileprivate mutating func row(_ i: Int, _ edges: [[Int]], _ points: [Node]) -> Range<Int> {
            if rows[i].first < 0 {
                rows[i].first = links.count
                let origin = points[i].point
                for j in edges[i] { links.append((j, origin.cityDistance(points[j].point), 0)) }
            }
            let first = rows[i].first
            return first..<(first + edges[i].count) }
    }
    /// One bounded Dijkstra supplies both reachable places and the route to
    /// the selected one. This is the same work queue used by mandatory trips.
    func reachable(from start: Int, within budget: CGFloat, scratch: inout SearchScratch,
                   hazards: WorldSpace.Hazards, delay: (Int, Int) -> CGFloat,
                   select: (_ cost: (Int) -> CGFloat) -> Int?) -> [Int] {
        let edges = neighbors, calm = hazards.isEmpty
        _ = Self.search(count: nodes.count, from: start, scratch: &scratch, reuse: true,
                        neighbors: { edges[$0] }, cost: { i, j in
            guard nodes[j].deckOrd == 0 else { return nil }
            return (j, nodes[i].point.cityDistance(nodes[j].point) + delay(i, j))
        }, estimate: { _ in 0 }, goal: { _ in false }, allowed: { i, j in
            calm || hazards.allowsLink(nodes[i], nodes[j])
        }, limit: budget, nonnegativeTarget: { $0 })
        guard var i = select({ scratch.distances[$0] }), scratch.distances[i].isFinite else { return [] }
        var path: [Int] = []
        while let prev = scratch.parents[i] { path.append(i); i = prev }
        return path
    }

    /// Returns the walk stack in reverse order without the starting node.
    func waypoints(from start: Int, to goal: Int, scratch: inout SearchScratch, cache: inout WalkLinks,
                   hazards: WorldSpace.Hazards, rememberExhaustion: Bool, allowingLink: (Int, Int) -> Bool = { _, _ in true }) -> [Int]? {
        guard nodes.indices.contains(goal), nodes.indices.contains(start), permits(nodes[start].point, nodes[start].point) else { return nil }
        let target = nodes[goal].point, edges = neighbors, points = nodes, calm = hazards.isEmpty
        if cache.rows.isEmpty { cache.rows.append(contentsOf: repeatElement(WalkLinks.Row(), count: points.count)) }
        let epoch = cache.epoch
        let end = Self.search(count: points.count, from: start, scratch: &scratch, reuse: true,
                              neighbors: { cache.row($0, edges, points) }, cost: { _, index in
            let link = cache.links[index]
            return (link.to, link.length)
        }, estimate: { i in
            // One last goal per node, independent of hazards. Keep the original hypot and precision.
            if cache.rows[i].goal != goal {
                cache.rows[i].goal = goal
                cache.rows[i].estimate = points[i].point.cityDistance(target)
            }
            return cache.rows[i].estimate
        }, goal: { $0 == goal }, allowed: { i, index in
            let link = cache.links[index]
            guard allowingLink(i, link.to) else { return false }
            if calm || link.access == epoch { return true }
            if link.access == -epoch { return false }
            let open = hazards.allowsLink(points[i], points[link.to])
            cache.links[index].access = open ? epoch : -epoch
            return open
        })
        guard var node = end else {
            if rememberExhaustion {
                cache.invalidateReach()
                let mark = cache.reach
                for i in scratch.touched { cache.rows[i].reached = mark }
            }
            return nil
        }
        var route: [Int] = []
        while node != start { route.append(node); node = scratch.parents[node]! }
        return route }
    /// Every node within `radius` of `p` (inclusive) that `allows` accepts, nearest first with id tie-breaks. Dynamic
    /// closures are deliberately ignored: callers cache this static list and filter it with `permits` per query.
    func candidates(near p: CGPoint, within radius: CGFloat, where allows: (Node) -> Bool) -> [Int] {
        rankedNodes(near: p, within: radius, where: allows).map(\.1)
    }
    private func rankedNodes(near p: CGPoint, within radius: CGFloat, where allows: (Node) -> Bool) -> [(CGFloat, Int)] {
        var found: [(CGFloat, Int)] = []
        _ = grid.visit(p, p, margin: radius) { id in
            let d = p.cityDistance(nodes[id].point)
            if d <= radius, allows(nodes[id]) { found.append((d, id)) }
            return false }
        found.sort(by: <)
        return found }

    enum ConduitRoute: Sendable, Equatable {
        case span(from: CGPoint, to: CGPoint)
        case trench(points: [CGPoint], manholes: [CGPoint])
        case unrouted
    }

    /// Route once per fabric-link change, sharing the same per-tick search budget as walkers.
    /// `nil` means the request is queued; `.unrouted` means it ran but no mainland foot path exists.
    func conduit(from a: CGPoint, to b: CGPoint, request: UInt32, queue: inout PlanQueue) -> ConduitRoute? {
        if a.cityDistance(b) <= 40 { return .span(from: a, to: b) }
        guard queue.admit(request) else { return nil }
        guard let points = mainlandRoute(from: a, to: b) else { return .unrouted }
        var manholes = [points[0]], remaining: CGFloat = 6
        for (p, q) in points.cityEdges {
            let length = p.cityDistance(q)
            while remaining <= length {
                manholes.append(blend(p, q, remaining / length))
                remaining += 6 }
            remaining -= length }
        return .trench(points: points, manholes: manholes) }

    private func mainlandRoute(from a: CGPoint, to b: CGPoint) -> [CGPoint]? {
        func anchor(_ p: CGPoint) -> Int? { nearestNode(to: p, radius: nil) { $0.deckOrd == 0 && permits($0.point, $0.point) } }
        guard let start = anchor(a), let end = anchor(b),
              let ids = path(from: start, to: end, allowingEdge: { $0.deckOrd == 0 && $1.deckOrd == 0 }) else { return nil }
        return polyline(ids)
    }

    func isClear(point p: CGPoint) -> Bool { permits(p, p) && walkable(p) }
    private func walkable(_ p: CGPoint) -> Bool { let hit = surface.hit(p, p)
        guard !hit.contains(.solid) else { return false }
        if !hit.contains(.road), !hit.contains(.river) { return true }
        if hit.contains(.river), CityVoxelWaterfront.walkingSurface(at: p) != nil { return !hit.contains(.road) }
        if !hit.contains(.road), decks.contains(where: { $0.contains(p) }) { return true }
        return stripeGrid[stripeGrid.cell(p)].contains { id in
            let (a, b, radius) = stripes[id]
            return cityPointSegmentDistance(p, a, b) <= radius } }
    func isClear(segmentFrom a: CGPoint, to b: CGPoint) -> Bool { permits(a, b) && isStaticallyClear(segmentFrom: a, to: b) }
    /// The closure-independent part of `isClear(segmentFrom:to:)`; stable for the graph's lifetime.
    func isStaticallyClear(segmentFrom a: CGPoint, to b: CGPoint) -> Bool { !surface.blocks(a, b, by: .solid) && walkable(a, b) }
    /// A separation impulse can strand a foot outside the authored pavement.
    /// Recovery must end on dry land, not a zebra or another traffic lane.
    /// The body sweep still checks the full stride against physical obstacles.
    func returnsToPavement(from a: CGPoint, to b: CGPoint) -> Bool {
        !walkable(a) && !surface.blocks(b, b)
    }
    private func walkable(_ a: CGPoint, _ b: CGPoint) -> Bool { let count = max(1, Int(ceil(a.cityDistance(b) / 0.15)))
        return (0...count).allSatisfy { walkable(blend(a, b, CGFloat($0) / CGFloat(count))) } }
    private mutating func add(_ p: CGPoint, _ kind: Kind? = nil, z: CGFloat? = nil, plot: String? = nil, authored: Bool = false) -> Int? {
        guard bounds.contains(p), !surface.blocks(p, p, by: authored ? .solid : .all) else { return nil }
        let at = surface.plot(p)
        return insertNode(p, z: z ?? (at == nil ? 0 : CityScale.plotSlabHeight),
                          kind: kind ?? (at == nil ? .sidewalk : .apron), plot: plot ?? at)
    }
    private mutating func insertNode(_ p: CGPoint, z: CGFloat, kind: Kind, plot: String?, deckOrd: UInt16 = 0) -> Int {
        let id = nodes.count
        nodes.append(.init(id: id, point: p, z: z, kind: kind, plotID: plot, deckOrd: deckOrd))
        links.append([])
        grid.insert(id, at: p)
        return id
    }
    private mutating func link(_ i: Int, _ j: Int, as kind: Kind? = nil) { guard i != j, !links[i].contains(j) else { return }
        var blockers: WorldSpace.Statics.Hit = .solid
        if kind != .bridge, kind != .crosswalk { blockers.insert(.road) }
        if kind != .bridge, kind != .waterfront { blockers.insert(.river) }
        let a = nodes[i].point, b = nodes[j].point
        guard !surface.blocks(a, b, by: blockers), kind != .waterfront || walkable(a, b) else { return }
        links[i].append(j)
        links[j].append(i)
        if kind == .crosswalk || kind == .bridge {
            let radius: CGFloat = kind == .bridge ? 0.5 : 0.42
            stripeGrid.insert(stripes.count, CGRect.citySpan(a, b).cityInset(-radius))
            stripes.append((a, b, radius)) } }
    private mutating func chain(_ points: [CGPoint], kind: Kind? = nil, authored: Bool = false) -> [Int] {
        var ids: [Int] = [], previous: Int?
        for p in points {
            let id = add(p, kind, z: kind == .bridge ? CityBridge.shared.surfaceZ(at: p) : nil, authored: authored)
            if let id { if let previous { link(previous, id, as: kind) }; ids.append(id) }
            previous = id }
        return ids }
    private mutating func connect(_ id: Int, radius: CGFloat = 9, limit: Int = 4, to valid: Set<Int>? = nil) {
        // Deck nodes never take mainland walk links: an island joins the hub only through its `.air` legs (W41 §4.2).
        guard nodes[id].deckOrd == 0 else { return }
        let from = nodes[id], adjacent = links[id], target = adjacent.count + limit
        for (_, other) in rankedNodes(near: from.point, within: radius, where: {
            $0.id != id && $0.deckOrd == 0 && valid?.contains($0.id) != false && !adjacent.contains($0.id)
              && abs(from.z - $0.z) <= CityScale.plotSlabHeight + 0.01
        }) {
            guard links[id].count < target else { break }
            link(id, other)
        }
    }
    var medicalPortal: CGPoint { CityRoadNetwork.commuteEntry }
    func roadCenterline(from start: CGPoint, to end: CGPoint, halfWidth: CGFloat = 0) -> [CGPoint]? {
        RoadTree(network: network, origin: start, closures: closures.padded(by: halfWidth)).path(to: end)
    }
    func medicalRoute(from a: CGPoint, to b: CGPoint, ambulance: Bool) -> [CGPoint]? {
        if !ambulance { return isClear(segmentFrom: a, to: b) ? [b] : mainlandRoute(from: a, to: b) }
        let lane = closures.padded(by: CityScale.Vehicle.serviceTruck.width / 2)
        func shoulder(_ p: CGPoint) -> CGPoint? {
            var distance = CGFloat.infinity, chosen: CGPoint?
            for road in network.segments where road.isGrid {
                let q = road.point(along: road.station(p).clamped(to: road.range))
                let d = q.cityDistance(p)
                if d < distance, !lane.blocks(q, q) { distance = d; chosen = q }
            }
            return chosen
        }
        guard let start = shoulder(a), let stop = shoulder(b) else { return nil }
        guard !lane.blocks(a, start, exiting: true) else { return nil }
        if start.cityDistance(stop) < 0.1 { return lane.blocks(start, stop) ? nil : [stop] }
        return roadCenterline(from: start, to: stop, halfWidth: CityScale.Vehicle.serviceTruck.width / 2)
    }
    private mutating func build(_ scape: CityScape, campgrounds: [CitySceneStaticPaths.Campground], hospitals: [CityHospitalSite]) {
        let roads = scape.roadNetwork
        for road in roads.segments where road.hasSidewalks || road.layer == .country || road.layer == .civic {
            let a = road.a, b = road.b, d = a.cityDistance(b)
            guard d > 0.05 else { continue }
            let dx = (b.x - a.x) / d, dy = (b.y - a.y) / d
            let verge = road.half >= 1.5 ? CityRoadNetwork.sidewalkWidth(forHalf: road.half) - 0.16 : CityRoadNetwork.landingOffset
            for side: CGFloat in [-1, 1] {
                var previous: Int?
                let steps = Int(ceil(d / (road.half > 1 ? 4.2 : 4.8)))
                for step in 0...steps {
                    let p = blend(a, b, CGFloat(step) / CGFloat(steps))
                    for (along, away): (CGFloat, CGFloat) in [(0, 0), (0.55, 0), (-0.55, 0), (1.05, 0), (-1.05, 0), (0, 0.4), (0, 0.75), (0.6, 0.45), (-0.6, 0.45)] {
                        let offset = side * (road.half + verge + away)
                        let q = CGPoint(x: p.x + dx * along - dy * offset, y: p.y + dy * along + dx * offset)
                        guard let id = add(q) else { continue }
                        if let previous { link(previous, id) }
                        previous = id
                        break } } } }
        for crossing in roads.crosswalks {
            let (a, b) = crossing.landings
            _ = chain([a, b], kind: .crosswalk, authored: true) }
        for j in roads.intersections {
            let x = j.point.x, y = j.point.y, offset = CityRoadNetwork.landingOffset, w = j.verticalHalf + offset, h = j.horizontalHalf + offset
            for side: CGFloat in [-1, 1] {
                if j.verticalHalf < CityRoadNetwork.crosswalkMinimumHalfWidth {
                    _ = chain([CGPoint(x: x - w, y: y + side * h), CGPoint(x: x + w, y: y + side * h)], kind: .crosswalk) }
                if j.horizontalHalf < CityRoadNetwork.crosswalkMinimumHalfWidth {
                    _ = chain([CGPoint(x: x + side * w, y: y - h), CGPoint(x: x + side * w, y: y + h)], kind: .crosswalk) } } }
        let deck = scape.bridgeDeck, grade = CityBridge.gradeBounds, crown = CityBridge.crownY
        for side: CGFloat in [-1, 1] {
            let x = deck.midX + side * (deck.width - CityBridge.walkwayWidth) / 2, ys = [grade.minY, deck.minY, (deck.minY + crown) / 2, crown,
                      (crown + deck.maxY) / 2, deck.maxY, grade.maxY]
            let ids = chain(ys.map { CGPoint(x: x, y: $0) }, kind: .bridge, authored: true)
            for (id, y) in [(ids.first, grade.minY), (ids.last, grade.maxY)] {
                let outside = y + (y == grade.minY ? -0.25 : 0.25), p = CGPoint(x: deck.midX + side * (deck.width / 2 + 0.4), y: outside)
                if let id, nodes[id].y == y, let verge = add(p) { link(id, verge, as: .bridge) } } }
        layCrossings(scape)
        for lot in scape.parkingLots {
            let start = lot.aisleEntrance.x + 1.2
            let aisle = chain([lot.aisleEntrance] + stride(from: start, through: lot.aisleRect.maxX - 0.5, by: 2.2)
                .map { CGPoint(x: $0, y: lot.aisleRect.midY) }, kind: .apron)
            if let first = aisle.first, let sidewalk = add(lot.sidewalkAccess) { link(first, sidewalk) } }
        for plot in scape.plots where !plot.isCivic { layPlot(plot, entry: scape.entryPath(for: plot.id)) }
        for (i, plot) in scape.plots.filter(\.isCivic).sorted(by: { $0.id < $1.id }).enumerated() {
            guard let gate = scape.worksGate else { break }
            let p = CGPoint(x: gate.x - 1.6 - CGFloat(i % 3) * 0.8, y: gate.y - 1.4 - CGFloat(i / 3) * 0.9)
            func landing(_ q: CGPoint) -> Int? { add(q, .islandLanding, z: 0, plot: plot.id) }
            landings[plot.id] = landing(p) ?? (1...18).cityFirst { i in
                ring(p, CGFloat(i) * 0.45, max(8, i * 4)).cityFirst(landing) }
            if let ord = scape.plots.firstIndex(where: { $0.id == plot.id }) { layDeck(plot, ord: UInt16(ord + 1)) } }
        for plaza in scape.plazas { let center = CGPoint(x: plaza.x, y: plaza.y)
            for (i, p) in ring(center, 1, 16).enumerated() {
                _ = add(blend(center, p, i.isMultiple(of: 2) ? 2.2 : 2.6), .park) } }
        for f in surface.footprints where f.tag == .activity { _ = chain(perimeter(f.rect.insetBy(dx: -0.7, dy: -0.7), pitch: 1.3), kind: .park) }
        for id in nodes.indices where nodes[id].kind != .bridge { connect(id) }
        var largest = Set<Int>(), visited = [Bool](repeating: false, count: nodes.count)
        for id in nodes.indices where !visited[id] {
            let group = component(id)
            if group.count > largest.count { largest = group }
            for member in group { visited[member] = true } }
        let hub = largest.lazy.filter { [nodes] in [Kind.sidewalk, .bridge, .crosswalk].contains(nodes[$0].kind) }
            .map { [nodes] in (nodes[$0].point.cityDistance(CGPoint(x: deck.maxX + CityRoadNetwork.landingOffset, y: CityBridge.join.y)), $0) }.min(by: <)?.1
        if let hub {
            transitHub = hub
            nodes[hub].kind = .transit
            for id in (Array(doors.values) + Array(landings.values)).sorted() where !largest.contains(id) {
                connect(id, radius: 16, to: largest)
                if neighbors[id].contains(where: largest.contains) { largest = component(hub) } }
            for plot in scape.plots where !plot.isCivic { guard let door = doors[plot.id], !largest.contains(door) else { continue }
                let local = plot.footprint.insetBy(dx: -plot.w, dy: -plot.d)
                let approaches = component(door).filter { local.contains(nodes[$0].point) }.sorted()
                if footpath(approaches, to: largest, around: nodes[door].point, within: local) { largest = component(hub) } } }
        if transitHub != nil, !campgrounds.isEmpty {
            let mainland = largest.filter { nodes[$0].deckOrd == 0 }
            for camp in campgrounds { layCamp(camp.center, roots: mainland) } }
        layWaterfront()
        if let hub = transitHub, !hospitals.isEmpty {
            let roots = component(hub).filter { nodes[$0].deckOrd == 0 }
            for (i, site) in hospitals.enumerated() {
                let id = "hospital-\(i)"
                guard let door = add(site.door, .doorway, z: 0, plot: id, authored: true) else { continue }
                doors[id] = door
                connectEntrance(door, to: roots)
                for p in site.bays + [site.curb] {
                    guard let node = add(p, .apron, z: 0, authored: true) else { continue }
                    link(door, node); connect(node, radius: 7, limit: 2, to: roots)
                }
            }
        }
        compact(scape) }
    /// W41 §4.2: the walkable island deck — lookout rail loop, hall doors, silo yard and the shuttle pad — validated against
    /// the inflated hall/silo masses (mainland occupancy marks the whole civic rect solid), joined to the Skyport only by air.
    private mutating func layDeck(_ plot: CityPlot, ord: UInt16) {
        let a = plot.civicArchetype, slab = plot.footprint, inner = slab.insetBy(dx: 0.6, dy: 0.6), start = nodes.count
        let form = plot.civicLandform
        let masses = ((a.halls + [a.silo]).map(\.footprint) + form.sockets.map(\.rect) + (form.pallet.map { [$0] } ?? [])).map {
            $0.offsetBy(dx: plot.x, dy: plot.y).cityInset(-CityScale.walkerClearance) }
        func local(_ p: CGPoint) -> CGPoint { .init(x: p.x - plot.x, y: p.y - plot.y) }
        func free(_ p: CGPoint) -> Bool { inner.contains(p) && !masses.contains { $0.contains(p) } && form.plateau(local(p), margin: 0.6) }
        func open(_ p: CGPoint, _ q: CGPoint) -> Bool {
            guard !masses.contains(where: { citySegmentIntersects(p, q, $0) }) else { return false }
            if form.kind == .survey { return true }
            let steps = max(1, Int(ceil(p.cityDistance(q) / 0.4)))
            for k in 1..<steps { let t = CGFloat(k) / CGFloat(steps)
                if !form.plateau(.init(x: p.x - plot.x + (q.x - p.x)*t, y: p.y - plot.y + (q.y - p.y)*t), margin: 0.35) { return false } }
            return true }
        func put(_ p: CGPoint, _ kind: Kind) -> Int? {
            free(p) ? insertNode(p, z: CivicArchetype.slabHeight, kind: kind, plot: plot.id, deckOrd: ord) : nil
        }
        func wire(_ i: Int, _ j: Int) { guard i != j, !links[i].contains(j), open(nodes[i].point, nodes[j].point) else { return }
            links[i].append(j); links[j].append(i) }
        let rail = form.promenade.compactMap { put(CGPoint(x: plot.x + $0.x, y: plot.y + $0.y), .deck) }
        for (i, id) in rail.enumerated() where rail.count > 1 { wire(id, rail[(i + 1) % rail.count]) }
        func nearestFirst(_ ids: some Sequence<Int>, to p: CGPoint) -> [Int] {
            ids.map { (nodes[$0].point.cityDistance(p), $0) }.sorted(by: <).map(\.1) }
        func moor(_ id: Int, _ n: Int) { for j in nearestFirst(rail, to: nodes[id].point).prefix(n) { wire(id, j) } }
        for hall in a.halls { let r = hall.footprint.offsetBy(dx: plot.x, dy: plot.y)
            let front = CGPoint(x: r.midX, y: r.maxY + 0.5), side = CGPoint(x: r.maxX + 0.5, y: r.midY)
            guard let door = put(free(front) ? front : side, .doorway) else { continue }
            moor(door, 2); if doors[plot.id] == nil { doors[plot.id] = door } }
        let silo = a.silo.footprint.offsetBy(dx: plot.x, dy: plot.y)
        for row in 0..<2 { for col in 0..<3 {
            let p = CGPoint(x: min(inner.maxX, max(inner.minX, silo.minX - 3 + CGFloat(col) * 1.2)), y: min(inner.maxY, max(inner.minY, silo.minY - 0.6 + CGFloat(row) * 1.2)))
            if let y = put(p, .deck) { moor(y, 2) } } }
        let anchor = CivicArchetype.shuttleLanding(on: slab)
        guard let pad = put(anchor, .deckPad) ?? (1...10).cityFirst({ i in ring(anchor, CGFloat(i) * 0.4, max(8, i * 4)).cityFirst { put($0, .deckPad) } }) else { return }
        pads[plot.id] = pad; moor(pad, 3)
        // A separate parallel line lets passengers wait without blocking the
        // promenade, the flight receiver or each other.
        var previous = pad
        for slot in 0..<plot.capacity.waitingPlaces {
            let p = CGPoint(x: anchor.x - 1.9 - CGFloat(slot) * CityScale.boardingPitch, y: slab.maxY - 2)
            guard let stop = put(p, .deck) else { break }
            wire(previous, stop); moor(stop, 1); previous = stop
        }
        // Every deck node must reach its pad on foot; stitch stragglers to the nearest reached node with a clear segment.
        var reached = component(pad)
        var prior: Int
        repeat {
            prior = reached.count
            for id in start..<nodes.count where !reached.contains(id) {
                let p = nodes[id].point
                if let host = nearestFirst(reached, to: p).first(where: { open(p, nodes[$0].point) }) { wire(id, host); reached = component(pad) } }
        } while reached.count > prior && reached.count < nodes.count - start
        if let landing = landings[plot.id] { links[pad].append(landing); links[landing].append(pad) } }
    private mutating func layPlot(_ plot: CityPlot, entry: [(CGFloat, CGFloat)]?) {
        let slab = plot.footprint, inset = slab.cityInset(0.7), apron = perimeter(inset, pitch: 6)
        if let first = apron.first { _ = chain(apron + [first], kind: .apron) }
        if let entry, entry.count > 1, let last = entry.last {
            let prev = entry[entry.count - 2], p = CGPoint(x: last.0, y: last.1), d = p.cityDistance(CGPoint(x: prev.0, y: prev.1))
            if d > 0 {
                let dx = (last.0 - prev.0) / d, dy = (last.1 - prev.1) / d
                for offset: CGFloat in [0, -2, 2, -4, 4] {
                    let q = CGPoint(x: p.x - dy * offset, y: p.y + dx * offset), s = CityRoadNetwork.landingOffset
                    let sidewalk = CGPoint(x: q.x + dx * s, y: q.y + dy * s)
                    let edge = CGPoint(x: min(inset.maxX, max(inset.minX, q.x)), y: min(inset.maxY, max(inset.minY, q.y)))
                    let approach = chain([sidewalk, edge])
                    if approach.count == 2, neighbors[approach[0]].contains(approach[1]) { break } } } }
        let indoors = slab.cityInset(0.4)
        func door(_ p: CGPoint) -> Int? { indoors.contains(p) ? add(p, .doorway, plot: plot.id) : nil }
        if let b = plot.buildings.max(by: { ($0.bw * $0.bd, $0.h, -$0.ox) < ($1.bw * $1.bd, $1.h, -$1.ox) }) {
            let x = plot.x + b.ox, y = plot.y + b.oy
            for (p, dx, dy): (CGPoint, CGFloat, CGFloat) in [
                (CGPoint(x: x + b.bw / 2, y: y + b.bd), 0, 1), (CGPoint(x: x + b.bw, y: y + b.bd / 2), 1, 0),
                (CGPoint(x: x, y: y + b.bd / 2), -1, 0), (CGPoint(x: x + b.bw / 2, y: y), 0, -1), ] {
                for along: CGFloat in [0, -0.9, 0.9, -1.8, 1.8] {
                    for depth: CGFloat in [0.48, 0.85, 1.2] {
                        let q = CGPoint(x: p.x + dx * depth - dy * along, y: p.y + dy * depth + dx * along)
                        if let id = door(q) { doors[plot.id] = id; return } } } } }
        doors[plot.id] = apron.cityFirst(door) }
    private mutating func layCamp(_ center: CGPoint, roots: Set<Int>) {
        // The loop and the seat spokes must all be walkable before this site can
        // become a roster destination. A partial circuit is not a jogging route.
        let count = 16, beds = CityCampgroundLayout.tents.count * 2
        let circuit = ring(center, 5.4, count)
        guard grid.visit(center, center, margin: 24, until: roots.contains),
              circuit.indices.allSatisfy({ !surface.blocks(circuit[$0], circuit[($0 + 1) % count]) }) else { return }
        var spokes: [(CGPoint, Int)] = []
        for radius: CGFloat in [1.6, 2.75, 4.4] {
            for (i, p) in ring(center, radius, count).enumerated() {
                // Body coordinates round-trip through Float when a camper stands.
                let seat = CGPoint(x: CGFloat(Float(p.x)), y: CGFloat(Float(p.y)))
                guard let exit = [i, (i + 1) % count, (i + count - 1) % count].first(where: {
                    !surface.blocks(seat, circuit[$0])
                }) else { continue }
                spokes.append((seat, exit))
                if spokes.count == beds { break }
            }
            if spokes.count == beds { break }
        }
        guard spokes.count == beds, spokes[1].0.cityDistance(center) < 3 else { return }
        let loop = chain(circuit)
        guard loop.count == count else { return }
        link(loop[0], loop[count - 1])
        // Use the existing mainland component, not a full graph flood per site.
        var joined = false
        for id in loop {
            connect(id, radius: 14, limit: 1, to: roots)
            if links[id].contains(where: roots.contains) { joined = true; break }
        }
        guard joined || footpath(loop, to: roots, around: center, within: center.citySquare(19)) else { return }
        for (seat, index) in spokes {
            if let id = add(seat, .park) { link(id, loop[index]); campSeats.append(id) }
        }
        campLoops.append(loop)
    }
    /// Two ways over the channel, the lane that leads to them from the avenue, and the trail that joins them on the far bank.
    private mutating func layCrossings(_ scape: CityScape) { let crossings = scape.worldLayout.valley?.crossings ?? []
        decks = crossings.map(\.walkway)
        var landings: [CGPoint] = []
        for c in crossings { let deck = c.walkway, y = deck.midY, lanes: [CGFloat] = c.kind == .stone ? [-1.8, 0, 1.8] : [0]
            let ends = [deck.minX - 0.6, deck.maxX + 0.6].map { add(CGPoint(x: $0, y: y), .park, authored: true) }
            for lane in lanes { let ids = chain((0...c.count).map { CGPoint(x: deck.minX + 0.1 + (deck.width - 0.2) * CGFloat($0) / CGFloat(c.count), y: y + lane) }, kind: .bridge, authored: true)
                for (id, end) in [(ids.first, ends[0]), (ids.last, ends[1])] { if let id, let end { link(id, end, as: .bridge) } } }
            landings.append(CGPoint(x: deck.minX - 0.6, y: y))
            _ = chain(stride(from: deck.maxX + 0.6, to: CityBridge.centerX - 2, by: 3).map { CGPoint(x: $0, y: y) }, kind: .park) }
        if landings.count == 2 { let a = landings[0], b = landings[1], n = max(2, Int(a.cityDistance(b) / 3))
            _ = chain((0...n).map { let t = CGFloat($0) / CGFloat(n); return CGPoint(x: a.x + (b.x - a.x) * t - 5 * sin(.pi * t), y: a.y + (b.y - a.y) * t) }, kind: .park)
            // A wider round through the meadow, where people camp once the avenue is full.
            let out = CGPoint(x: a.x - 14, y: a.y + 4), back = CGPoint(x: b.x - 14, y: b.y - 2)
            for (p, q) in [(a, out), (out, back), (back, b)] { let n = max(2, Int(p.cityDistance(q) / 3)); _ = chain((0...n).map { blend(p, q, CGFloat($0) / CGFloat(n)) }, kind: .park) } } }
    private mutating func layWaterfront() { guard let hub = transitHub else { return }
        let roots = component(hub)
        var stations: [CityFootKey: Int] = [:]
        for path in CityVoxelWaterfront.walkingPaths {
            var previous: Int?
            for stop in path {
                let key = CityFootKey(stop.point)
                guard let id = stations[key] ?? add(stop.point, .waterfront, z: stop.z, authored: true) else { break }
                stations[key] = id
                if let previous {
                    link(previous, id, as: .waterfront)
                    guard neighbors[previous].contains(id) else { break } }
                if let role = stop.stop { waterfront[role] = id }
                previous = id } }
        if let entrance = waterfront[.entrance] { connectEntrance(entrance, to: roots) } }
    private mutating func connectEntrance(_ id: Int, to roots: Set<Int>) {
        connect(id, radius: 16, to: roots)
        if !links[id].contains(where: roots.contains) { footpath([id], to: roots, around: nodes[id].point) }
    }
    private mutating func compact(_ scape: CityScape) { guard let hub = transitHub else { return }
        let kept = component(hub).sorted()
        var remap = [Int?](repeating: nil, count: nodes.count)
        for (i, id) in kept.enumerated() { remap[id] = i }
        for plot in scape.plots where !plot.isCivic && doors[plot.id].flatMap({ remap[$0] }) == nil {
            let p = CGPoint(x: plot.x + plot.w / 2, y: plot.y + plot.d - 1)
            if let host = nearestNode(to: p, within: max(plot.w, plot.d), where: { n in
                remap[n.id] != nil && n.kind == .apron && n.plotID == plot.id
            }) {
                doors[plot.id] = host
                nodes[host].kind = .doorway } }
        links = kept.map { links[$0].compactMap { remap[$0] }.sorted() }
        nodes = kept.enumerated().map { i, old in let n = nodes[old]
            return .init(id: i, point: n.point, z: n.z, kind: n.kind, plotID: n.plotID, deckOrd: n.deckOrd) }
        grid = WorldSpace.Grid(4)
        for node in nodes { grid.insert(node.id, at: node.point) }
        doors = doors.compactMapValues { remap[$0] }
        landings = landings.compactMapValues { remap[$0] }
        pads = pads.compactMapValues { remap[$0] }
        waterfront = waterfront.compactMapValues { remap[$0] }
        transitHub = remap[hub]
        campSeats = campSeats.compactMap { remap[$0] }
        campLoops = campLoops.map { $0.compactMap { remap[$0] } }.filter { $0.count >= 6 } }
    private func component(_ root: Int) -> Set<Int> {
        let edges = neighbors
        var seen: Set<Int> = [root], stack = [root]
        while let id = stack.popLast() { for next in edges[id] where seen.insert(next).inserted { stack.append(next) } }
        return seen }

    @discardableResult
    private mutating func footpath(_ origins: [Int], to roots: Set<Int>, around center: CGPoint, within bounds: CGRect? = nil) -> Bool {
        let pitch: CGFloat = bounds == nil ? 0.75 : 0.45, reach: CGFloat = 5
        // A bounded search cannot reach a root outside its window (including snapped origins and the last link).
        if let bounds, !grid.visit(bounds.origin, bounds.cityEnd, margin: reach + pitch, until: roots.contains) { return false }
        func point(_ c: WorldSpace.Grid.Cell) -> CGPoint { .init(x: center.x + CGFloat(c.x) * pitch, y: center.y + CGFloat(c.y) * pitch) }
        var seen = Set<WorldSpace.Grid.Cell>(), queue: [(cell: WorldSpace.Grid.Cell, parent: Int?, origin: Int)] = []
        for id in origins {
            let p = nodes[id].point, c = WorldSpace.Grid.Cell(x: Int(((p.x - center.x) / pitch).rounded()), y: Int(((p.y - center.y) / pitch).rounded()))
            guard !seen.contains(c), !surface.blocks(p, point(c)) else { continue }
            seen.insert(c)
            queue.append((c, nil, id)) }
        let steps = [(-1, 0), (0, -1), (1, 0), (0, 1), (-1, -1), (1, -1), (-1, 1), (1, 1)]
        var cursor = 0
        while cursor < queue.count {
            let visit = queue[cursor], p = point(visit.cell)
            defer { cursor += 1 }
            if let target = nearestNode(to: p, within: reach, where: { roots.contains($0.id) && !surface.blocks(p, $0.point) }) {
                var trail = [visit.cell], parent = visit.parent, id = visit.origin
                while let i = parent { trail.append(queue[i].cell); parent = queue[i].parent }
                for step in trail.reversed() {
                    let q = point(step)
                    if nodes[id].point.cityDistance(q) < 0.001 { continue }
                    guard let next = add(q) else { return false }
                    link(id, next)
                    id = next }
                link(id, target)
                return neighbors[id].contains(target) }
            for (dx, dy) in steps {
                let next = WorldSpace.Grid.Cell(x: visit.cell.x + dx, y: visit.cell.y + dy), q = point(next)
                guard !seen.contains(next), self.bounds.contains(q), bounds?.contains(q) != false, !surface.blocks(p, q) else { continue }
                seen.insert(next)
                queue.append((next, cursor, visit.origin)) } }
        return false }
}

/// A hospital owns one spill sequence. The finite interior tiers are precomputed;
/// the curb tail uses arithmetic addressing so adding cots never reallocates the chain.
struct CityTriageSpill: Equatable, Sendable {
    enum Stage: Int, Sendable, Comparable {
        case lawn, parking, plaza, curb
        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    struct Cell: Equatable, Sendable {
        let index: Int, center: CGPoint, stage: Stage, closure: String?
        var rect: CGRect { center.citySquare(CityTriageSpill.pitch / 2) }
    }

    static let pitch: CGFloat = 2
    static let seatsPerCell = 3
    private let hospital: Int, interior: [Cell], curb: CGPoint, axis: CGVector
    var firstCurbCell: Int { interior.count }

    init(hospital: Int, door: CGPoint, lawn: CGRect, lots: [CGRect], plaza: CGPoint?,
         curb: (from: CGPoint, to: CGPoint), isClear: (CGRect) -> Bool = { _ in true }) {
        self.hospital = hospital
        self.curb = curb.from
        axis = curb.from == curb.to ? .init(dx: 1, dy: 0) : curb.from.cityUnit(to: curb.to)
        let half = Self.pitch / 2
        var cells: [Cell] = []
        func add(_ points: [CGPoint], as stage: Stage) {
            for p in points.sorted(by: { ($0.cityDistance(door), $0.y, $0.x) < ($1.cityDistance(door), $1.y, $1.x) }) {
                let rect = p.citySquare(half)
                if isClear(rect), !cells.contains(where: { $0.rect.intersects(rect) &&
                    $0.center.cityDistance(p) < Self.pitch - 0.001 }) {
                    cells.append(.init(index: cells.count, center: p, stage: stage, closure: nil)) } } }
        func grid(_ rect: CGRect) -> [CGPoint] {
            guard rect.width >= Self.pitch, rect.height >= Self.pitch else { return [] }
            var points: [CGPoint] = []
            for y in stride(from: rect.minY + half, through: rect.maxY - half, by: Self.pitch) {
                for x in stride(from: rect.minX + half, through: rect.maxX - half, by: Self.pitch) {
                    points.append(CGPoint(x: x, y: y)) } }
            return points }
        add(grid(lawn), as: .lawn)
        if let lot = lots.min(by: {
            ($0.cityDistance(to: door), $0.minY, $0.minX) < ($1.cityDistance(to: door), $1.minY, $1.minX)
        }) { add(grid(lot), as: .parking) }
        if let plaza { add(ring(plaza, 4, 12), as: .plaza) }
        interior = cells
    }

    func cell(_ index: Int) -> Cell {
        if index < interior.count { return interior[index] }
        return .init(index: index, center: curbCenter(index), stage: .curb, closure: closureKey(index))
    }

    func seat(_ index: Int) -> CGPoint {
        let cell = index / Self.seatsPerCell
        let center = cell < interior.count ? interior[cell].center : curbCenter(cell)
        return center.cityShift(axis.cityNormal, CGFloat(index % Self.seatsPerCell - 1) * 0.64)
    }

    static func density(pLawn: Double, delta: Double) -> Double { 0.17 * pLawn + 1.5 * delta }

    func admits(_ index: Int, density: Double) -> Bool {
        let sample = SplitMix64.mix(UInt64(index) ^ SplitMix64.mix(UInt64(hospital)))
        return Double(index) + Double(sample >> 11) * 0x1p-53 < density
    }

    func closures(throughCell index: Int) -> [(key: String, rect: CGRect)] {
        guard index >= firstCurbCell else { return [] }
        return (firstCurbCell...index).map { (key: closureKey($0), rect: curbCenter($0).citySquare(Self.pitch / 2)) }
    }

    private func curbCenter(_ index: Int) -> CGPoint { curb.cityShift(axis, (CGFloat(index - interior.count) + 0.5) * Self.pitch) }
    private func closureKey(_ index: Int) -> String { "triage:\(hospital):\(index)" }
}

private func blend(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint { .init(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t) }

private func ring(_ p: CGPoint, _ radius: CGFloat, _ count: Int) -> [CGPoint] {
    (0..<count).map { let a = CGFloat($0) * 2 * .pi / CGFloat(count)
        return CGPoint(x: p.x + cos(a) * radius, y: p.y + sin(a) * radius) } }

private func perimeter(_ r: CGRect, pitch: CGFloat) -> [CGPoint] { guard r.width > 0, r.height > 0 else { return [] }
    let corners = [r.origin, CGPoint(x: r.maxX, y: r.minY), r.cityEnd, CGPoint(x: r.minX, y: r.maxY), r.origin]
    return corners.cityEdges.flatMap { a, b in let n = max(1, Int(ceil(a.cityDistance(b) / pitch)))
        return (0..<n).map { blend(a, b, CGFloat($0) / CGFloat(n)) } } }
