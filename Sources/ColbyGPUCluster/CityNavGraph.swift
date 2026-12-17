import CoreGraphics
import Foundation

struct PlanQueue: Sendable {
    private var pending: [UInt32] = [], waiting = Set<UInt32>(), admitted = Set<UInt32>()
    private(set) var searches = 0, tick = -1
    mutating func begin(_ step: Int) { guard tick != step else { return }
        tick = step; searches = 0; admitted = Set(pending.prefix(12))
        waiting.subtract(admitted); pending.removeFirst(admitted.count) }
    mutating func admit(_ id: UInt32) -> Bool {
        if admitted.remove(id) != nil || searches + admitted.count < 12 && pending.isEmpty { searches += 1; return true }
        if waiting.insert(id).inserted { pending.append(id) }; return false } }

struct FlowCache: Sendable {
    struct Field: Sendable { let next: [Int32], dist: [Float]
        func hop(_ i: Int) -> Int? { next[i] < 0 ? nil : Int(next[i]) }
        func destination(_ start: Int) -> Int? { var i = start
            while let j = hop(i) { if i == j { return i }; i = j }; return nil } }
    private var fields: [FlowClass: Field] = [:], order: [FlowClass] = [], stale = Set<FlowClass>()
    private(set) var builds = 0
    mutating func begin() { builds = 0 }
    mutating func invalidate() { stale.formUnion(fields.keys) }
    mutating func field(_ key: FlowClass, graph g: CityNavGraph, sources: () -> [Int], allowing: (CGPoint, CGPoint) -> Bool) -> Field? {
        if let i = order.firstIndex(of: key) { order.remove(at: i); order.append(key) }
        if builds == 2 || fields[key] != nil && !stale.contains(key) { return fields[key] }
        let root = g.nodes.count, seeds = sources(), edges = g.neighbors
        let tree = CityMobilityGraph.search(count: root + 1, from: root, neighbors: { $0 == root ? seeds : edges[$0] }, cost: { a, b in
            if a == root { return (b, 0) }
            let p = g.nodes[b].point, q = g.nodes[a].point
            return allowing(p, q) ? (b, p.cityDistance(q)) : nil })
        let next = g.nodes.indices.map { i in tree.parents[i].map { Int32($0 == root ? i : $0) } ?? -1 }
        let result = Field(next: next, dist: tree.distances.dropLast().map(Float.init))
        if fields[key] == nil { if order.count == 64 { fields[order.removeFirst()] = nil }; order.append(key) }
        fields[key] = result; stale.remove(key); builds += 1; return result } }
extension CityMobilityGraph {
    struct SearchResult { let distances: [CGFloat], parents: [Int?], destination: Int?
        func ancestors(from node: Int) -> some Sequence<Int> { sequence(first: node) { parents[$0] } } }
    static func search<Edge>(count: Int, from start: Int, neighbors: (Int) -> [Edge], cost: (Int, Edge) -> (Int, CGFloat)?,
                             estimate: (Int) -> CGFloat = { _ in 0 }, goal: (Int) -> Bool = { _ in false }) -> SearchResult {
        var distances = Array(repeating: CGFloat.infinity, count: count), parents = [Int?](repeating: nil, count: count)
        var heap = [(f: estimate(start), id: start, g: CGFloat.zero)]
        distances[start] = 0
        while let item = heap.first, let tail = heap.popLast() {
            if !heap.isEmpty {
                var i = 0
                while i * 2 + 1 < heap.count {
                    let left = i * 2 + 1, right = left + 1
                    let child = right < heap.count && (heap[right].f, heap[right].id) < (heap[left].f, heap[left].id) ? right : left
                    guard (heap[child].f, heap[child].id) < (tail.f, tail.id) else { break }
                    heap[i] = heap[child]
                    i = child }
                heap[i] = tail }
            guard item.g == distances[item.id] else { continue }
            if goal(item.id) { return .init(distances: distances, parents: parents, destination: item.id) }
            for edge in neighbors(item.id) {
                guard let (next, weight) = cost(item.id, edge), item.g + weight < distances[next] else { continue }
                let distance = item.g + weight, f = distance + estimate(next)
                distances[next] = distance
                parents[next] = item.id
                var i = heap.count
                heap.append((f, next, distance))
                while i > 0 {
                    let parent = (i - 1) / 2
                    guard (f, next) < (heap[parent].f, heap[parent].id) else { break }
                    heap[i] = heap[parent]
                    i = parent }
                heap[i] = (f, next, distance) } }
        return .init(distances: distances, parents: parents, destination: nil) } }

private struct WalkGrid: Sendable {
    struct Cell: Hashable, Sendable { let x: Int, y: Int
        func hash(into h: inout Hasher) { h.combine(x &* 1_000_003 &+ y) } }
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

struct CityNavGraph: Sendable {
    enum Kind: String, Sendable, Hashable { case sidewalk, crosswalk, apron, doorway, park, bridge, transit, islandLanding, waterfront, deck, deckPad }
    struct Node: Sendable, Equatable { let id: Int, point: CGPoint, z: CGFloat
        var kind: Kind, plotID: String?
        /// W41 §4.2: the `WorldField` ordinal of the island this node rides on (0 on the mainland). Its live z is
        /// `plotZ[deckOrd] + tilt·(p − centre)`; the stored `z` is the idle deck height for static consumers.
        var deckOrd: UInt16 = 0
        var x: CGFloat { point.x }
        var y: CGFloat { point.y } }
    static let blockers: [CityOccupancy.Tag: CGFloat] = [
        .road: 0.05, .avenue: 0.05, .intersection: 0, .river: 0, .building: 0.08, .shop: 0.16,
        .tree: 0.10, .lamp: 0.10, .prop: 0.16, .fixture: 0.16, .parkedCar: 0.05, .campground: 0.28, .terrain: 0.08, .activity: 0.25, ]
    static let hardTags = Set(blockers.keys).subtracting([.road, .avenue, .intersection, .river]), buildingFrontDepth: CGFloat = 0.3
    static func buildingYard(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX + r.width * 0.76, y: r.minY + r.height * 0.4, width: r.width * 0.24 + 0.5, height: r.height * 0.6 + 0.75) }

    private(set) var nodes: [Node] = []
    private var links: [[Int]] = [], openLinks: [[Int]]?
    var neighbors: [[Int]] { openLinks ?? links }
    private(set) var campSeats: [Int] = [], campLoops: [[Int]] = [], waterfront: [CityVoxelWaterfront.Stop: Int] = [:]
    private(set) var transitHub: Int?
    private var doors: [String: Int] = [:], landings: [String: Int] = [:], pads: [String: Int] = [:], grid = WalkGrid(4), stripeGrid = WalkGrid(6)
    private var stripes: [(CGPoint, CGPoint, CGFloat)] = []
    private var closures = CityRoadClosures.empty, closureGrid = WalkGrid(4), closureBounds = CGRect.null, edgeGrid = WalkGrid(6)
    private let surface: Ground
    init(scape: CityScape, occupancy: CityOccupancy, groundBounds: CGRect, campgrounds: [CitySceneStaticPaths.Campground] = []) {
        surface = Ground(scape, occupancy, groundBounds.cityInset(-1))
        build(scape, campgrounds: campgrounds)
        for i in links.indices { for j in links[i] where i < j {
            edgeGrid.insert(i, .citySpan(nodes[i].point, nodes[j].point)) } } }

    @discardableResult mutating func setDynamicClosures(_ next: CityRoadClosures) -> Bool { guard next.id != closures.id else { return false }
        (closures, closureGrid, closureBounds, openLinks) = (next, WalkGrid(4), .null, nil)
        guard !next.isEmpty else { return true }
        var affected = Set<Int>()
        for (i, rect) in next.footprints.enumerated() where !rect.isEmpty {
            closureGrid.insert(i, rect)
            closureBounds = closureBounds.union(rect)
            _ = edgeGrid.visit(rect.origin, rect.cityEnd) { affected.insert($0); return false } }
        var masked = links
        for i in affected { let a = nodes[i].point
            for j in links[i] where i < j && !isAir(i, j) && !permits(a, nodes[j].point) {
                masked[i].removeAll { $0 == j }
                masked[j].removeAll { $0 == i } } }
        openLinks = masked
        return true }
    var hasClosures: Bool { !closureBounds.isNull }
    func permits(_ a: CGPoint, _ b: CGPoint, exiting: Bool = false) -> Bool {
        guard hasClosures, citySegmentIntersects(a, b, closureBounds) else { return true }
        return !closureGrid.visit(a, b) { i in
            let r = closures.footprints[i]
            return !(exiting && r.contains(a) && !r.contains(b)) && citySegmentIntersects(a, b, r) } }
    func doorway(forPlot id: String) -> Int? { doors[id] }
    /// W41 §4.2 edge modes (walk 1, passenger 2, shuttle 4), derived from the endpoints so no parallel adjacency exists:
    /// an edge between a deck node and a mainland node is an `.air` leg (passenger + shuttle).
    static let walkMode: UInt8 = 1, passengerMode: UInt8 = 2, shuttleMode: UInt8 = 4
    func isAir(_ i: Int, _ j: Int) -> Bool { (nodes[i].deckOrd == 0) != (nodes[j].deckOrd == 0) }
    func mode(_ i: Int, _ j: Int) -> UInt8 {
        isAir(i, j) ? Self.passengerMode | Self.shuttleMode : nodes[i].kind == .deckPad || nodes[j].kind == .deckPad ? Self.walkMode | Self.passengerMode : Self.walkMode }
    func deckPad(forPlot id: String) -> Int? { pads[id] }
    var deckPads: [String: Int] { pads }
    func islandLanding(forPlot id: String) -> Int? { landings[id] }
    func polyline(_ path: [Int]) -> [CGPoint] { path.map { nodes[$0].point } }
    func nearestNode(to p: CGPoint, kinds: Set<Kind>? = nil) -> Int? { guard !nodes.isEmpty else { return nil }
        let center = grid.cell(p)
        var best = (CGFloat.infinity, Int.max)
        func rank(_ id: Int) { let n = nodes[id], candidate = (p.cityDistance(n.point), id)
            if candidate < best, kinds?.contains(n.kind) != false, permits(n.point, n.point) { best = candidate } }
        func visit(_ x: Int, _ y: Int) { for id in grid[.init(x: center.x + x, y: center.y + y)] { rank(id) } }
        visit(0, 0)
        for ring in 1..<80 { for x in -ring...ring { visit(x, -ring); visit(x, ring) }
            for y in (-ring + 1)..<ring { visit(-ring, y); visit(ring, y) }
            if best.0 < CGFloat(ring) * grid.pitch { break } }
        if best.1 == Int.max { for id in nodes.indices { rank(id) } }
        return best.1 == Int.max ? nil : best.1 }
    func nearestNode(to p: CGPoint, within radius: CGFloat, where allows: (Node) -> Bool) -> Int? { var best = (radius, Int.max)
        _ = grid.visit(p, p, margin: radius) { id in
            let n = nodes[id], candidate = (p.cityDistance(n.point), id)
            if candidate < best, permits(n.point, n.point), allows(n) { best = candidate }
            return false }
        return best.1 == Int.max ? nil : best.1 }
    func path(from start: Int, to goal: Int, allowingEdge: ((Node, Node) -> Bool)? = nil) -> [Int]? {
        guard nodes.indices.contains(goal), nodes.indices.contains(start), permits(nodes[start].point, nodes[start].point) else { return nil }
        let target = nodes[goal].point, edges = neighbors
        let tree = CityMobilityGraph.search(count: nodes.count, from: start, neighbors: { edges[$0] }, cost: { a, b in
            allowingEdge?(nodes[a], nodes[b]) == false ? nil : (b, nodes[a].point.cityDistance(nodes[b].point))
        }, estimate: { nodes[$0].point.cityDistance(target) }, goal: { $0 == goal })
        return tree.destination.map { Array(tree.ancestors(from: $0).reversed()) } }
    func isClear(point p: CGPoint) -> Bool { permits(p, p) && walkable(p) }
    private func walkable(_ p: CGPoint) -> Bool { let hit = surface.hit(p, p)
        guard !hit.contains(.solid) else { return false }
        if !hit.contains(.road), !hit.contains(.river) { return true }
        if hit.contains(.river), CityVoxelWaterfront.walkingSurface(at: p) != nil { return !hit.contains(.road) }
        return stripeGrid[stripeGrid.cell(p)].contains { id in
            let (a, b, radius) = stripes[id]
            return cityPointSegmentDistance(p, a, b) <= radius } }
    func isClear(segmentFrom a: CGPoint, to b: CGPoint) -> Bool { permits(a, b) && !surface.blocks(a, b, by: .solid) && walkable(a, b) }
    private func walkable(_ a: CGPoint, _ b: CGPoint) -> Bool { let count = max(1, Int(ceil(a.cityDistance(b) / 0.15)))
        return (0...count).allSatisfy { walkable(blend(a, b, CGFloat($0) / CGFloat(count))) } }
    private mutating func add(_ p: CGPoint, _ kind: Kind? = nil, z: CGFloat? = nil, plot: String? = nil, authored: Bool = false) -> Int? {
        guard surface.bounds.contains(p), !surface.blocks(p, p, by: authored ? .solid : .all) else { return nil }
        let at = surface.plot(p), id = nodes.count
        nodes.append(.init(id: id, point: p, z: z ?? (at == nil ? 0 : CityScale.plotSlabHeight),
                           kind: kind ?? (at == nil ? .sidewalk : .apron), plotID: plot ?? at))
        links.append([])
        grid.insert(id, at: p)
        return id }
    private mutating func link(_ i: Int, _ j: Int, as kind: Kind? = nil) { guard i != j, !links[i].contains(j) else { return }
        var blockers: Ground.Hit = .solid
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
        var candidates: [(CGFloat, Int)] = []
        _ = grid.visit(from.point, from.point, margin: radius) { other in
            guard other != id, nodes[other].deckOrd == 0, valid?.contains(other) != false, !adjacent.contains(other),
                  abs(from.z - nodes[other].z) <= CityScale.plotSlabHeight + 0.01 else { return false }
            let distance = from.point.cityDistance(nodes[other].point)
            if distance <= radius { candidates.append((distance, other)) }
            return false }
        candidates.sort(by: <)
        for (_, other) in candidates { guard links[id].count < target else { break }
            link(id, other) } }
    private mutating func build(_ scape: CityScape, campgrounds: [CitySceneStaticPaths.Campground]) {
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
        for r in surface.activities { _ = chain(perimeter(r.insetBy(dx: -0.7, dy: -0.7), pitch: 1.3), kind: .park) }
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
        for camp in campgrounds { layCamp(camp.center) }
        layWaterfront()
        compact(scape) }
    /// W41 §4.2: the walkable island deck — lookout rail loop, hall doors, silo yard and the shuttle pad — validated against
    /// the inflated hall/silo masses (mainland `Ground` marks the whole civic rect solid), joined to the Skyport only by air.
    private mutating func layDeck(_ plot: CityPlot, ord: UInt16) {
        let a = plot.civicArchetype, slab = plot.footprint, inner = slab.insetBy(dx: 0.6, dy: 0.6), start = nodes.count
        let masses = (a.halls + [a.silo]).map { $0.footprint.offsetBy(dx: plot.x, dy: plot.y).insetBy(dx: -0.35, dy: -0.35) }
        func free(_ p: CGPoint) -> Bool { inner.contains(p) && !masses.contains { $0.contains(p) } }
        func open(_ p: CGPoint, _ q: CGPoint) -> Bool { !masses.contains { citySegmentIntersects(p, q, $0) } }
        func put(_ p: CGPoint, _ kind: Kind) -> Int? { guard free(p) else { return nil }
            let id = nodes.count
            nodes.append(.init(id: id, point: p, z: CivicArchetype.slabHeight, kind: kind, plotID: plot.id, deckOrd: ord))
            links.append([]); grid.insert(id, at: p); return id }
        func wire(_ i: Int, _ j: Int) { guard i != j, !links[i].contains(j), open(nodes[i].point, nodes[j].point) else { return }
            links[i].append(j); links[j].append(i) }
        let rail = perimeter(slab.insetBy(dx: 0.9, dy: 0.9), pitch: 1.6).compactMap { put($0, .deck) }
        for (i, id) in rail.enumerated() where rail.count > 1 { wire(id, rail[(i + 1) % rail.count]) }
        func moor(_ id: Int, _ n: Int) { let p = nodes[id].point
            for j in rail.sorted(by: { (nodes[$0].point.cityDistance(p), $0) < (nodes[$1].point.cityDistance(p), $1) }).prefix(n) { wire(id, j) } }
        for hall in a.halls { let r = hall.footprint.offsetBy(dx: plot.x, dy: plot.y)
            let front = CGPoint(x: r.midX, y: r.maxY + 0.5), side = CGPoint(x: r.maxX + 0.5, y: r.midY)
            guard let door = put(free(front) ? front : side, .doorway) else { continue }
            moor(door, 2); if doors[plot.id] == nil { doors[plot.id] = door } }
        let silo = a.silo.footprint.offsetBy(dx: plot.x, dy: plot.y)
        for row in 0..<2 { for col in 0..<3 {
            let p = CGPoint(x: min(inner.maxX, max(inner.minX, silo.minX - 3 + CGFloat(col) * 1.2)), y: min(inner.maxY, max(inner.minY, silo.minY - 0.6 + CGFloat(row) * 1.2)))
            if let y = put(p, .deck) { moor(y, 2) } } }
        let anchor = CGPoint(x: slab.midX + 3.5, y: slab.maxY - 1.6)
        guard let pad = put(anchor, .deckPad) ?? (1...10).cityFirst({ i in ring(anchor, CGFloat(i) * 0.4, max(8, i * 4)).cityFirst { put($0, .deckPad) } }) else { return }
        pads[plot.id] = pad; moor(pad, 3)
        // Every deck node must reach its pad on foot; stitch stragglers to the nearest reached node with a clear segment.
        var reached = component(pad)
        for id in start..<nodes.count where !reached.contains(id) {
            let p = nodes[id].point
            if let host = reached.sorted(by: { (nodes[$0].point.cityDistance(p), $0) < (nodes[$1].point.cityDistance(p), $1) })
                .first(where: { open(p, nodes[$0].point) }) { wire(id, host); reached = component(pad) } }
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
    private mutating func layCamp(_ center: CGPoint) { guard let hub = transitHub else { return }
        let start = nodes.count, roots = component(hub)
        let seats = (ring(center, 1.6, 12) + ring(center, 2.75, 16) + ring(center, 4.4, 20)).compactMap { add($0, .park) }
        let loop = chain(ring(center, 5.4, 16))
        if let a = loop.first, let b = loop.last { link(a, b) }
        for y in -3...3 { for x in -3...3 where x * x + y * y <= 10 {
            _ = add(CGPoint(x: center.x + CGFloat(x), y: center.y + CGFloat(y))) } }
        for id in start..<nodes.count { connect(id, radius: 3) }
        footpath(loop + seats, to: roots, around: center)
        let reachable = component(hub)
        campSeats.append(contentsOf: seats.filter(reachable.contains).prefix(12))
        let kept = loop.filter(reachable.contains)
        if kept.count >= 6 { campLoops.append(kept) } }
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
        if let entrance = waterfront[.entrance] {
            connect(entrance, radius: 16, to: roots)
            if !neighbors[entrance].contains(where: roots.contains) { footpath([entrance], to: roots, around: nodes[entrance].point) } } }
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
        grid = WalkGrid(4)
        for node in nodes { grid.insert(node.id, at: node.point) }
        doors = doors.compactMapValues { remap[$0] }
        landings = landings.compactMapValues { remap[$0] }
        pads = pads.compactMapValues { remap[$0] }
        waterfront = waterfront.compactMapValues { remap[$0] }
        transitHub = remap[hub]
        campSeats = campSeats.compactMap { remap[$0] }
        campLoops = campLoops.map { $0.compactMap { remap[$0] } }.filter { $0.count >= 6 } }
    private func component(_ root: Int) -> Set<Int> {
        var seen: Set<Int> = [root], stack = [root]
        while let id = stack.popLast() { for next in neighbors[id] where seen.insert(next).inserted { stack.append(next) } }
        return seen }

    @discardableResult
    private mutating func footpath(_ origins: [Int], to roots: Set<Int>, around center: CGPoint, within bounds: CGRect? = nil) -> Bool {
        let pitch: CGFloat = bounds == nil ? 0.75 : 0.45, reach: CGFloat = 5
        // A bounded search cannot reach a root outside its window (including snapped origins and the last link).
        if let bounds, !grid.visit(bounds.origin, bounds.cityEnd, margin: reach + pitch, until: roots.contains) { return false }
        func point(_ c: WalkGrid.Cell) -> CGPoint { .init(x: center.x + CGFloat(c.x) * pitch, y: center.y + CGFloat(c.y) * pitch) }
        var seen = Set<WalkGrid.Cell>(), queue: [(cell: WalkGrid.Cell, parent: Int?, origin: Int)] = []
        for id in origins {
            let p = nodes[id].point, c = WalkGrid.Cell(x: Int(((p.x - center.x) / pitch).rounded()), y: Int(((p.y - center.y) / pitch).rounded()))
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
                let next = WalkGrid.Cell(x: visit.cell.x + dx, y: visit.cell.y + dy), q = point(next)
                guard !seen.contains(next), surface.bounds.contains(q), bounds?.contains(q) != false, !surface.blocks(p, q) else { continue }
                seen.insert(next)
                queue.append((next, cursor, visit.origin)) } }
        return false }
}

private func blend(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint { .init(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t) }

private func ring(_ p: CGPoint, _ radius: CGFloat, _ count: Int) -> [CGPoint] {
    (0..<count).map { let a = CGFloat($0) * 2 * .pi / CGFloat(count)
        return CGPoint(x: p.x + cos(a) * radius, y: p.y + sin(a) * radius) } }

private func perimeter(_ r: CGRect, pitch: CGFloat) -> [CGPoint] { guard r.width > 0, r.height > 0 else { return [] }
    let corners = [r.origin, CGPoint(x: r.maxX, y: r.minY), r.cityEnd, CGPoint(x: r.minX, y: r.maxY), r.origin]
    return corners.cityEdges.flatMap { a, b in let n = max(1, Int(ceil(a.cityDistance(b) / pitch)))
        return (0..<n).map { blend(a, b, CGFloat($0) / CGFloat(n)) } } }

private struct Ground: Sendable {
    struct Hit: OptionSet, Sendable { let rawValue: Int
        static let solid = Self(rawValue: 1), road = Self(rawValue: 2), river = Self(rawValue: 4), all: Self = [.solid, .road, .river] }
    let bounds: CGRect
    private(set) var activities: [CGRect] = []
    private var grid = WalkGrid(4), plots = WalkGrid(8), boxes: [(CGRect, Hit)] = [], large: [Int] = [], slabs: [(CGRect, String)] = []
    private let polygons: [(CityOccupancy.Polygon, CGFloat, Hit)]
    init(_ scape: CityScape, _ occupancy: CityOccupancy, _ bounds: CGRect) {
        self.bounds = bounds
        let clearances = CityOccupancy.TagTable(CityNavGraph.blockers)
        func mask(_ tag: CityOccupancy.Tag) -> Hit { tag == .river ? .river : CityNavGraph.hardTags.contains(tag) ? .solid : .road }
        polygons = occupancy.polygons.compactMap { p in clearances[p.slot].map { (p, $0, mask(p.tag)) } }
        for f in occupancy.footprints { guard let gap = clearances[f.slot] else { continue }
            var r = f.rect
            if f.tag == .activity { activities.append(r) }
            if f.tag == .building {
                r.size.height += CityNavGraph.buildingFrontDepth
                insert(CityNavGraph.buildingYard(f.rect).cityInset(-gap), .solid) }
            insert(r.cityInset(-gap), mask(f.tag)) }
        for plot in scape.plots { let r = plot.footprint
            if plot.isCivic { insert(r.cityInset(-4.75), .solid) }
            else { plots.insert(slabs.count, r); slabs.append((r, plot.id)) } } }
    private mutating func insert(_ rect: CGRect, _ hit: Hit) { guard !rect.isEmpty else { return }
        if max(rect.width, rect.height) > 960 { large.append(boxes.count) }
        else { grid.insert(boxes.count, rect) }
        boxes.append((rect, hit)) }
    func plot(_ p: CGPoint) -> String? { plots[plots.cell(p)].cityFirst { let (r, id) = slabs[$0]; return r.contains(p) ? id : nil } }
    func blocks(_ a: CGPoint, _ b: CGPoint, by mask: Hit = .all) -> Bool { !hit(a, b, blockedBy: mask).isEmpty }
    func hit(_ a: CGPoint, _ b: CGPoint, blockedBy mask: Hit? = nil) -> Hit {
        let point = a == b, wanted = mask ?? .all
        var result = Hit()
        func record(_ hit: Hit, when intersects: @autoclosure () -> Bool) -> Bool {
            guard wanted.contains(hit), !result.contains(hit), intersects() else { return false }
            result.formUnion(hit)
            return mask != nil || hit == .solid }
        func visit(_ id: Int) -> Bool { let (r, hit) = boxes[id]
            return record(hit, when: point ? r.contains(a) : citySegmentIntersects(a, b, r)) }
        _ = large.contains(where: visit) || grid.visit(a, b, margin: point ? 0 : 0.001, until: visit) || polygons.contains { polygon, gap, hit in
            record(hit, when: point ? polygon.isWithin(gap, of: a) : polygon.intersects(segmentFrom: a, to: b, clearance: gap)) }
        return result }
}
