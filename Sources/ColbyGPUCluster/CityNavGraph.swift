import CoreGraphics
import Foundation

extension CityMobilityGraph {
    struct SearchResult {
        let distances: [CGFloat], parents: [Int?], destination: Int?
    }

    static func search<Edge>(count: Int, from start: Int, neighbors: (Int) -> [Edge],
                             cost: (Int, Edge) -> (Int, CGFloat)?,
                             estimate: (Int) -> CGFloat = { _ in 0 },
                             goal: (Int) -> Bool = { _ in false }) -> SearchResult {
        var distances = Array(repeating: CGFloat.infinity, count: count)
        var parents = [Int?](repeating: nil, count: count)
        var heap = [(f: estimate(start), id: start, g: CGFloat.zero)]
        distances[start] = 0
        while let item = heap.first {
            let tail = heap.removeLast()
            if !heap.isEmpty {
                var i = 0
                while i * 2 + 1 < heap.count {
                    let left = i * 2 + 1, right = left + 1
                    let child = right < heap.count && (heap[right].f, heap[right].id) < (heap[left].f, heap[left].id) ? right : left
                    guard (heap[child].f, heap[child].id) < (tail.f, tail.id) else { break }
                    heap[i] = heap[child]
                    i = child
                }
                heap[i] = tail
            }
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
                    i = parent
                }
                heap[i] = (f, next, distance)
            }
        }
        return .init(distances: distances, parents: parents, destination: nil)
    }
}

private struct WalkGrid: Sendable {
    struct Cell: Hashable, Sendable { let x: Int, y: Int }
    let pitch: CGFloat
    private var cells: [Cell: [Int]] = [:]

    init(_ pitch: CGFloat) { self.pitch = pitch }

    func cell(_ p: CGPoint) -> Cell {
        .init(x: Int(floor(p.x / pitch)), y: Int(floor(p.y / pitch)))
    }

    subscript(_ key: Cell) -> [Int] { cells[key] ?? [] }

    mutating func insert(_ id: Int, _ rect: CGRect) {
        let a = cell(rect.origin), b = cell(CGPoint(x: rect.maxX, y: rect.maxY))
        for x in a.x...b.x {
            for y in a.y...b.y { cells[Cell(x: x, y: y), default: []].append(id) }
        }
    }

    func visit(_ rect: CGRect, until match: (Int) -> Bool) -> Bool {
        let a = cell(rect.origin), b = cell(CGPoint(x: rect.maxX, y: rect.maxY))
        for x in a.x...b.x {
            for y in a.y...b.y {
                if self[Cell(x: x, y: y)].contains(where: match) { return true }
            }
        }
        return false
    }
}

private func span(_ a: CGPoint, _ b: CGPoint, _ margin: CGFloat = 0) -> CGRect {
    CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        .insetBy(dx: -margin, dy: -margin)
}

private func length(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

struct CityNavGraph: Sendable {
    enum Kind: String, Sendable, Hashable {
        case sidewalk, crosswalk, apron, doorway, park, bridge, transit, islandLanding, waterfront
    }

    struct Node: Sendable, Equatable {
        let id: Int, point: CGPoint, z: CGFloat
        var kind: Kind, plotID: String?
        var x: CGFloat { point.x }
        var y: CGFloat { point.y }
    }

    static let blockers: [CityOccupancy.Tag: CGFloat] = [
        .road: 0.05, .avenue: 0.05, .intersection: 0, .river: 0, .building: 0.08, .shop: 0.16,
        .tree: 0.10, .lamp: 0.10, .prop: 0.16, .fixture: 0.16, .parkedCar: 0.05,
        .campground: 0.28, .terrain: 0.08, .activity: 0.25,
    ]
    static let hardTags = Set(blockers.keys).subtracting([.road, .avenue, .intersection, .river])
    static let buildingFrontDepth: CGFloat = 0.3

    static func buildingYard(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX + r.width * 0.76, y: r.minY + r.height * 0.4,
               width: r.width * 0.24 + 0.5, height: r.height * 0.6 + 0.75)
    }

    private(set) var nodes: [Node] = [], neighbors: [[Int]] = []
    private(set) var campSeats: [Int] = [], campLoops: [[Int]] = []
    private(set) var waterfront: [CityVoxelWaterfront.Stop: Int] = [:]
    private(set) var transitHub: Int?
    private var doors: [String: Int] = [:], landings: [String: Int] = [:]
    private var grid = WalkGrid(4), stripeGrid = WalkGrid(6)
    private var stripes: [(CGPoint, CGPoint, CGFloat)] = []
    private let surface: Ground

    init(scape: CityScape, occupancy: CityOccupancy, groundBounds: CGRect,
         campgrounds: [CitySceneStaticPaths.Campground] = [], roadClosures: CityRoadClosures = .empty) {
        surface = Ground(scape, occupancy, groundBounds.insetBy(dx: -1, dy: -1), roadClosures)
        build(scape, campgrounds: campgrounds)
    }

    func doorway(forPlot id: String) -> Int? { doors[id] }
    func islandLanding(forPlot id: String) -> Int? { landings[id] }
    func polyline(_ path: [Int]) -> [CGPoint] { path.map { nodes[$0].point } }

    func nearestNode(to p: CGPoint, kinds: Set<Kind>? = nil) -> Int? {
        guard !nodes.isEmpty else { return nil }
        let center = grid.cell(p)
        var best = (CGFloat.infinity, Int.max)
        func visit(_ x: Int, _ y: Int) {
            for id in grid[.init(x: center.x + x, y: center.y + y)] where kinds?.contains(nodes[id].kind) != false {
                best = minPair(best, (length(p, nodes[id].point), id))
            }
        }
        visit(0, 0)
        for ring in 1..<80 where best.0 >= CGFloat(ring - 1) * grid.pitch {
            for x in -ring...ring {
                visit(x, -ring)
                visit(x, ring)
            }
            for y in (-ring + 1)..<ring {
                visit(-ring, y)
                visit(ring, y)
            }
            if best.0 < CGFloat(ring) * grid.pitch { break }
        }
        if best.1 == Int.max {
            for node in nodes where kinds?.contains(node.kind) != false {
                best = minPair(best, (length(p, node.point), node.id))
            }
        }
        return best.1 == Int.max ? nil : best.1
    }

    func nearestNode(to p: CGPoint, within radius: CGFloat, where allows: (Node) -> Bool) -> Int? {
        var best = (radius, Int.max)
        _ = grid.visit(span(p, p, radius)) { id in
            let candidate = (length(p, nodes[id].point), id)
            if candidate < best, allows(nodes[id]) { best = candidate }
            return false
        }
        return best.1 == Int.max ? nil : best.1
    }

    func path(from start: Int, to goal: Int, allowingEdge: ((Node, Node) -> Bool)? = nil) -> [Int]? {
        guard nodes.indices.contains(goal) else { return nil }
        return route(start, estimate: { length($0.point, nodes[goal].point) },
                     allows: allowingEdge ?? { _, _ in true }, goal: { $0.id == goal })
    }

    func pathToRefuge(from start: Int, allowingEdge: (Node, Node) -> Bool,
                      reaching: (Node) -> Bool) -> [Int]? {
        route(start, estimate: { _ in 0 }, allows: allowingEdge, goal: reaching)
    }

    private func route(_ start: Int, estimate: (Node) -> CGFloat, allows: (Node, Node) -> Bool,
                       goal: (Node) -> Bool) -> [Int]? {
        guard nodes.indices.contains(start) else { return nil }
        let tree = CityMobilityGraph.search(count: nodes.count, from: start, neighbors: { neighbors[$0] },
            cost: { a, b in allows(nodes[a], nodes[b]) ? (b, length(nodes[a].point, nodes[b].point)) : nil },
            estimate: { estimate(nodes[$0]) }, goal: { goal(nodes[$0]) })
        guard var last = tree.destination else { return nil }
        var path = [last]
        while let parent = tree.parents[last] {
            path.append(parent)
            last = parent
        }
        return path.reversed()
    }

    func isClear(point p: CGPoint) -> Bool {
        let hit = surface.hit(p, p)
        guard !hit.contains(.solid) else { return false }
        if !hit.contains(.road), !hit.contains(.river) { return true }
        if hit.contains(.river), CityVoxelWaterfront.walkingSurface(at: p) != nil { return !hit.contains(.road) }
        return stripeGrid[stripeGrid.cell(p)].contains { id in
            let (a, b, radius) = stripes[id]
            return cityPointSegmentDistance(p, a, b) <= radius
        }
    }

    func isClear(segmentFrom a: CGPoint, to b: CGPoint) -> Bool {
        guard !surface.hit(a, b).contains(.solid) else { return false }
        let count = max(1, Int(ceil(length(a, b) / 0.15)))
        return (0...count).allSatisfy { isClear(point: blend(a, b, CGFloat($0) / CGFloat(count))) }
    }

    private mutating func add(_ p: CGPoint, _ kind: Kind? = nil, z: CGFloat? = nil,
                              plot: String? = nil, authored: Bool = false) -> Int? {
        let at = surface.plot(p)
        let hit = surface.hit(p, p)
        guard surface.bounds.contains(p), !hit.contains(.solid),
              authored || (!hit.contains(.road) && !hit.contains(.river)) else { return nil }
        let id = nodes.count
        nodes.append(.init(id: id, point: p, z: z ?? (at == nil ? 0 : CityScale.plotSlabHeight),
                           kind: kind ?? (at == nil ? .sidewalk : .apron), plotID: plot ?? at))
        neighbors.append([])
        grid.insert(id, span(p, p))
        return id
    }

    private mutating func link(_ i: Int, _ j: Int, as kind: Kind? = nil) {
        guard i != j, !neighbors[i].contains(j) else { return }
        let a = nodes[i].point, b = nodes[j].point, hit = surface.hit(a, b)
        guard !hit.contains(.solid), !hit.contains(.river) || kind == .bridge || kind == .waterfront,
              !hit.contains(.road) || kind == .bridge || kind == .crosswalk else { return }
        if kind == .waterfront, !isClear(segmentFrom: a, to: b) { return }
        neighbors[i].append(j)
        neighbors[j].append(i)
        if kind == .crosswalk || kind == .bridge {
            let radius: CGFloat = kind == .bridge ? 0.5 : 0.42
            stripeGrid.insert(stripes.count, span(a, b, radius))
            stripes.append((a, b, radius))
        }
    }

    private mutating func chain(_ points: [CGPoint], kind: Kind? = nil, authored: Bool = false) -> [Int] {
        var ids: [Int] = []
        var previous: Int?
        for p in points {
            let id = add(p, kind, z: kind == .bridge ? CityBridge.shared.surfaceZ(at: p) : nil, authored: authored)
            if let id {
                if let previous { link(previous, id, as: kind) }
                ids.append(id)
            }
            previous = id
        }
        return ids
    }

    private mutating func connect(_ id: Int, radius: CGFloat = 9, limit: Int = 4, to valid: Set<Int>? = nil) {
        let p = nodes[id].point
        let candidates = ranked(p, radius: radius) { other in
            other != id && !neighbors[id].contains(other) && valid?.contains(other) != false
                && abs(nodes[id].z - nodes[other].z) <= CityScale.plotSlabHeight + 0.01
        }
        let target = neighbors[id].count + limit
        for (_, other) in candidates {
            link(id, other)
            if neighbors[id].count >= target { break }
        }
    }

    private func ranked(_ p: CGPoint, radius: CGFloat, where allows: (Int) -> Bool) -> [(CGFloat, Int)] {
        var result: [(CGFloat, Int)] = []
        _ = grid.visit(span(p, p, radius)) { id in
            let d = length(p, nodes[id].point)
            if d <= radius, allows(id) { result.append((d, id)) }
            return false
        }
        return result.sorted { $0 < $1 }
    }

    private mutating func build(_ scape: CityScape, campgrounds: [CitySceneStaticPaths.Campground]) {
        let roads = scape.roadNetwork
        for road in roads.segments where road.hasSidewalks || road.layer == .country || road.layer == .civic {
            let a = road.a, b = road.b, d = length(a, b)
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
                        break
                    }
                }
            }
        }
        for crossing in roads.crosswalks {
            let (a, b) = crossing.landings
            _ = chain([a, b], kind: .crosswalk, authored: true)
        }
        for j in roads.intersections {
            let x = j.point.x, y = j.point.y, offset = CityRoadNetwork.landingOffset
            let w = j.verticalHalf + offset, h = j.horizontalHalf + offset
            for side: CGFloat in [-1, 1] {
                if j.verticalHalf < CityRoadNetwork.crosswalkMinimumHalfWidth {
                    _ = chain([CGPoint(x: x - w, y: y + side * h), CGPoint(x: x + w, y: y + side * h)], kind: .crosswalk)
                }
                if j.horizontalHalf < CityRoadNetwork.crosswalkMinimumHalfWidth {
                    _ = chain([CGPoint(x: x + side * w, y: y - h), CGPoint(x: x + side * w, y: y + h)], kind: .crosswalk)
                }
            }
        }
        let deck = scape.bridgeDeck, grade = CityBridge.gradeBounds, crown = CityBridge.crownY
        for side: CGFloat in [-1, 1] {
            let x = deck.midX + side * (deck.width - CityBridge.walkwayWidth) / 2
            let ys = [grade.minY, deck.minY, (deck.minY + crown) / 2, crown,
                      (crown + deck.maxY) / 2, deck.maxY, grade.maxY]
            let ids = chain(ys.map { CGPoint(x: x, y: $0) }, kind: .bridge, authored: true)
            for (id, y) in [(ids.first, grade.minY), (ids.last, grade.maxY)] {
                let outside = y + (y == grade.minY ? -0.25 : 0.25)
                let p = CGPoint(x: deck.midX + side * (deck.width / 2 + 0.4), y: outside)
                if let id, nodes[id].y == y, let verge = add(p) { link(id, verge, as: .bridge) }
            }
        }
        for lot in scape.parkingLots {
            let start = lot.aisleEntrance.x + 1.2
            let aisle = chain([lot.aisleEntrance] + stride(from: start, through: lot.aisleRect.maxX - 0.5, by: 2.2)
                .map { CGPoint(x: $0, y: lot.aisleRect.midY) }, kind: .apron)
            if let first = aisle.first, let sidewalk = add(lot.sidewalkAccess) { link(first, sidewalk) }
        }
        for plot in scape.plots where !plot.isCivic { layPlot(plot, entry: scape.entryPath(for: plot.id)) }
        for (i, plot) in scape.plots.filter(\.isCivic).sorted(by: { $0.id < $1.id }).enumerated() {
            guard let gate = scape.worksGate else { break }
            let p = CGPoint(x: gate.x - 1.6 - CGFloat(i % 3) * 0.8, y: gate.y - 1.4 - CGFloat(i / 3) * 0.9)
            for q in [p] + (1...18).flatMap({ ring(p, CGFloat($0) * 0.45, max(8, $0 * 4)) }) {
                if let id = add(q, .islandLanding, z: 0, plot: plot.id) {
                    landings[plot.id] = id
                    break
                }
            }
        }
        for plaza in scape.plazas {
            for (i, p) in ring(CGPoint(x: plaza.x, y: plaza.y), 1, 16).enumerated() {
                _ = add(blend(CGPoint(x: plaza.x, y: plaza.y), p, i.isMultiple(of: 2) ? 2.2 : 2.6), .park)
            }
        }
        for r in surface.activities { _ = chain(perimeter(r.insetBy(dx: -0.7, dy: -0.7), pitch: 1.3), kind: .park) }
        for id in nodes.indices where nodes[id].kind != .bridge { connect(id) }
        let hubPoint = CGPoint(x: deck.maxX + CityRoadNetwork.landingOffset, y: CityBridge.join.y)
        var largest = Set<Int>(), remaining = Set(nodes.indices)
        for id in nodes.indices where remaining.contains(id) {
            let group = component(id)
            if group.count > largest.count { largest = group }
            remaining.subtract(group)
        }
        let hubKinds: Set<Kind> = [.sidewalk, .bridge, .crosswalk]
        var nearest: (distance: CGFloat, id: Int)?
        for id in largest where hubKinds.contains(nodes[id].kind) {
            let candidate = (length(nodes[id].point, hubPoint), id)
            if let nearest, nearest <= candidate { continue }
            nearest = candidate
        }
        let hub = nearest?.id
        if let hub {
            transitHub = hub
            nodes[hub].kind = .transit
            for id in (Array(doors.values) + Array(landings.values)).sorted() where !largest.contains(id) {
                connect(id, radius: 16, to: largest)
                if neighbors[id].contains(where: largest.contains) { largest = component(hub) }
            }
            for plot in scape.plots where !plot.isCivic {
                guard let door = doors[plot.id], !largest.contains(door) else { continue }
                let local = plot.footprint.insetBy(dx: -plot.w, dy: -plot.d)
                let approaches = component(door).filter { local.contains(nodes[$0].point) }.sorted()
                if footpath(approaches, to: largest, around: nodes[door].point, within: local) {
                    largest = component(hub)
                }
            }
        }
        for camp in campgrounds { layCamp(camp.center) }
        layWaterfront()
        compact(scape)
    }

    private mutating func layPlot(_ plot: CityPlot, entry: [(CGFloat, CGFloat)]?) {
        let slab = CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d)
        let apron = perimeter(slab.insetBy(dx: 0.7, dy: 0.7), pitch: 6)
        if let first = apron.first { _ = chain(apron + [first], kind: .apron) }
        if let entry, entry.count > 1, let last = entry.last {
            let prev = entry[entry.count - 2], p = CGPoint(x: last.0, y: last.1)
            let d = length(p, CGPoint(x: prev.0, y: prev.1))
            if d > 0 {
                let dx = (last.0 - prev.0) / d, dy = (last.1 - prev.1) / d
                for offset: CGFloat in [0, -2, 2, -4, 4] {
                    let q = CGPoint(x: p.x - dy * offset, y: p.y + dx * offset)
                    let s = CityRoadNetwork.landingOffset
                    let sidewalk = CGPoint(x: q.x + dx * s, y: q.y + dy * s)
                    let inset = slab.insetBy(dx: 0.7, dy: 0.7)
                    let apron = CGPoint(x: min(inset.maxX, max(inset.minX, q.x)), y: min(inset.maxY, max(inset.minY, q.y)))
                    let approach = chain([sidewalk, apron])
                    if approach.count == 2, neighbors[approach[0]].contains(approach[1]) { break }
                }
            }
        }
        var candidates: [CGPoint] = []
        if let b = plot.buildings.max(by: { ($0.bw * $0.bd, $0.h, -$0.ox) < ($1.bw * $1.bd, $1.h, -$1.ox) }) {
            let x = plot.x + b.ox, y = plot.y + b.oy
            for (p, dx, dy): (CGPoint, CGFloat, CGFloat) in [
                (CGPoint(x: x + b.bw / 2, y: y + b.bd), 0, 1), (CGPoint(x: x + b.bw, y: y + b.bd / 2), 1, 0),
                (CGPoint(x: x, y: y + b.bd / 2), -1, 0), (CGPoint(x: x + b.bw / 2, y: y), 0, -1),
            ] {
                for along: CGFloat in [0, -0.9, 0.9, -1.8, 1.8] {
                    for depth: CGFloat in [0.48, 0.85, 1.2] {
                        candidates.append(CGPoint(x: p.x + dx * depth - dy * along, y: p.y + dy * depth + dx * along))
                    }
                }
            }
        }
        for p in (candidates + apron) where slab.insetBy(dx: 0.4, dy: 0.4).contains(p) {
            if let id = add(p, .doorway, plot: plot.id) {
                doors[plot.id] = id
                break
            }
        }
    }

    private mutating func layCamp(_ center: CGPoint) {
        guard let hub = transitHub else { return }
        let start = nodes.count, roots = component(hub)
        var seats: [Int] = []
        for r: CGFloat in [1.6, 2.75] {
            for degree in [14, 76, 110, 156, 198, 240, 284, 332] {
                let a = CGFloat(degree) * .pi / 180
                let p = CGPoint(x: center.x + cos(a) * r, y: center.y + sin(a) * r)
                if let id = add(p, .park) { seats.append(id) }
            }
        }
        let loop = chain(ring(center, 4.4, 16))
        if let a = loop.first, let b = loop.last { link(a, b) }
        for y in -3...3 {
            for x in -3...3 where x * x + y * y <= 10 {
                _ = add(CGPoint(x: center.x + CGFloat(x), y: center.y + CGFloat(y)))
            }
        }
        for id in start..<nodes.count { connect(id, radius: 3) }
        footpath(loop + seats, to: roots, around: center)
        let reachable = component(hub)
        campSeats.append(contentsOf: seats.filter(reachable.contains).prefix(9))
        let kept = loop.filter(reachable.contains)
        if kept.count >= 6 { campLoops.append(kept) }
    }

    private mutating func layWaterfront() {
        guard let hub = transitHub else { return }
        let roots = component(hub)
        var stations: [(point: CGPoint, id: Int)] = []
        for path in CityVoxelWaterfront.walkingPaths {
            var previous: Int?
            for stop in path {
                let existing = stations.first { $0.point == stop.point }?.id
                guard let id = existing ?? add(stop.point, .waterfront, z: stop.z, authored: true) else { break }
                if existing == nil { stations.append((stop.point, id)) }
                if let previous {
                    link(previous, id, as: .waterfront)
                    guard neighbors[previous].contains(id) else { break }
                }
                if let role = stop.stop { waterfront[role] = id }
                previous = id
            }
        }
        if let entrance = waterfront[.entrance] {
            connect(entrance, radius: 16, to: roots)
            if !neighbors[entrance].contains(where: roots.contains) {
                footpath([entrance], to: roots, around: nodes[entrance].point)
            }
        }
    }

    private mutating func compact(_ scape: CityScape) {
        guard let hub = transitHub else { return }
        let kept = component(hub).sorted()
        var remap = [Int?](repeating: nil, count: nodes.count)
        for (i, id) in kept.enumerated() { remap[id] = i }
        for plot in scape.plots where !plot.isCivic && doors[plot.id].flatMap({ remap[$0] }) == nil {
            let p = CGPoint(x: plot.x + plot.w / 2, y: plot.y + plot.d - 1)
            if let host = ranked(p, radius: max(plot.w, plot.d), where: { id in
                remap[id] != nil && nodes[id].kind == .apron && nodes[id].plotID == plot.id
            }).first?.1 {
                doors[plot.id] = host
                nodes[host].kind = .doorway
            }
        }
        neighbors = kept.map { neighbors[$0].compactMap { remap[$0] }.sorted() }
        nodes = kept.enumerated().map { i, old in
            let n = nodes[old]
            return .init(id: i, point: n.point, z: n.z, kind: n.kind, plotID: n.plotID)
        }
        grid = WalkGrid(4)
        for node in nodes { grid.insert(node.id, span(node.point, node.point)) }
        doors = doors.compactMapValues { remap[$0] }
        landings = landings.compactMapValues { remap[$0] }
        waterfront = waterfront.compactMapValues { remap[$0] }
        transitHub = remap[hub]
        campSeats = campSeats.compactMap { remap[$0] }
        campLoops = campLoops.map { $0.compactMap { remap[$0] } }.filter { $0.count >= 6 }
    }

    private func component(_ root: Int) -> Set<Int> {
        var seen: Set<Int> = [root], stack = [root]
        while let id = stack.popLast() {
            for next in neighbors[id] where seen.insert(next).inserted { stack.append(next) }
        }
        return seen
    }

    @discardableResult
    private mutating func footpath(_ origins: [Int], to roots: Set<Int>, around center: CGPoint,
                                   within bounds: CGRect? = nil) -> Bool {
        let pitch: CGFloat = bounds == nil ? 0.75 : 0.45
        func point(_ c: WalkGrid.Cell) -> CGPoint {
            CGPoint(x: center.x + CGFloat(c.x) * pitch, y: center.y + CGFloat(c.y) * pitch)
        }
        var parents: [WalkGrid.Cell: WalkGrid.Cell] = [:], starts: [WalkGrid.Cell: Int] = [:]
        var queue: [WalkGrid.Cell] = []
        for id in origins {
            let p = nodes[id].point
            let c = WalkGrid.Cell(x: Int(((p.x - center.x) / pitch).rounded()), y: Int(((p.y - center.y) / pitch).rounded()))
            guard starts[c] == nil, surface.hit(p, point(c)).isEmpty else { continue }
            starts[c] = id
            queue.append(c)
        }
        let steps = [(-1, 0), (0, -1), (1, 0), (0, 1), (-1, -1), (1, -1), (-1, 1), (1, 1)]
        var cursor = 0
        while cursor < queue.count {
            let cell = queue[cursor], p = point(cell)
            cursor += 1
            if let (_, target) = ranked(p, radius: 5, where: roots.contains).first(where: { surface.hit(p, nodes[$0.1].point).isEmpty }) {
                var trail = [cell], current = cell
                while let parent = parents[current] {
                    trail.append(parent)
                    current = parent
                }
                guard var id = starts[current] else { return false }
                for step in trail.reversed() {
                    let q = point(step)
                    if length(nodes[id].point, q) < 0.001 { continue }
                    guard let next = add(q) else { return false }
                    link(id, next)
                    id = next
                }
                link(id, target)
                return neighbors[id].contains(target)
            }
            for (dx, dy) in steps {
                let next = WalkGrid.Cell(x: cell.x + dx, y: cell.y + dy), q = point(next)
                guard parents[next] == nil, starts[next] == nil, surface.bounds.contains(q),
                      bounds?.contains(q) != false, surface.hit(p, q).isEmpty else { continue }
                parents[next] = cell
                queue.append(next)
            }
        }
        return false
    }
}

private func minPair(_ a: (CGFloat, Int), _ b: (CGFloat, Int)) -> (CGFloat, Int) { a < b ? a : b }
private func blend(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
    CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
}

private func ring(_ p: CGPoint, _ radius: CGFloat, _ count: Int) -> [CGPoint] {
    (0..<count).map {
        let a = CGFloat($0) * 2 * .pi / CGFloat(count)
        return CGPoint(x: p.x + cos(a) * radius, y: p.y + sin(a) * radius)
    }
}

private func perimeter(_ r: CGRect, pitch: CGFloat) -> [CGPoint] {
    guard r.width > 0, r.height > 0 else { return [] }
    let corners = [r.origin, CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
    return corners.indices.flatMap { i -> [CGPoint] in
        let a = corners[i], b = corners[(i + 1) % corners.count]
        let n = max(1, Int(ceil(length(a, b) / pitch)))
        return (0..<n).map { blend(a, b, CGFloat($0) / CGFloat(n)) }
    }
}

private struct Ground: Sendable {
    struct Hit: OptionSet, Sendable {
        let rawValue: Int
        static let solid = Self(rawValue: 1), road = Self(rawValue: 2), river = Self(rawValue: 4)
    }
    let bounds: CGRect, activities: [CGRect]
    private var grid = WalkGrid(4), plots = WalkGrid(8)
    private var boxes: [(CGRect, Hit)] = [], large: [Int] = [], slabs: [(CGRect, String)] = []
    private let polygons: [(CityOccupancy.Polygon, CGFloat, Hit)]

    init(_ scape: CityScape, _ occupancy: CityOccupancy, _ bounds: CGRect, _ closures: CityRoadClosures) {
        self.bounds = bounds
        activities = occupancy.footprints.filter { $0.tag == .activity }.map(\.rect) + closures.footprints
        func mask(_ tag: CityOccupancy.Tag) -> Hit {
            tag == .river ? .river : CityNavGraph.hardTags.contains(tag) ? .solid : .road
        }
        polygons = occupancy.polygons.compactMap { p in CityNavGraph.blockers[p.tag].map { (p, $0, mask(p.tag)) } }
        for f in occupancy.footprints {
            guard let gap = CityNavGraph.blockers[f.tag] else { continue }
            var r = f.rect
            if f.tag == .building {
                r.size.height += CityNavGraph.buildingFrontDepth
                insert(CityNavGraph.buildingYard(f.rect).insetBy(dx: -gap, dy: -gap), .solid)
            }
            insert(r.insetBy(dx: -gap, dy: -gap), mask(f.tag))
        }
        for r in closures.footprints { insert(r.insetBy(dx: -0.25, dy: -0.25), .solid) }
        for plot in scape.plots {
            let r = CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d)
            if plot.isCivic { insert(r.insetBy(dx: -4.75, dy: -4.75), .solid) }
            else {
                plots.insert(slabs.count, r)
                slabs.append((r, plot.id))
            }
        }
    }

    private mutating func insert(_ rect: CGRect, _ hit: Hit) {
        guard !rect.isEmpty else { return }
        if max(rect.width, rect.height) > 960 { large.append(boxes.count) }
        else { grid.insert(boxes.count, rect) }
        boxes.append((rect, hit))
    }

    func plot(_ p: CGPoint) -> String? {
        slabsForPoint(p).first { slabs[$0].0.contains(p) }.map { slabs[$0].1 }
    }

    private func slabsForPoint(_ p: CGPoint) -> [Int] { plots[plots.cell(p)] }

    func hit(_ a: CGPoint, _ b: CGPoint) -> Hit {
        var result = Hit()
        func visit(_ id: Int) -> Bool {
            let (r, hit) = boxes[id]
            if a == b ? r.contains(a) : citySegmentIntersects(a, b, r) { result.formUnion(hit) }
            return result.contains(.solid)
        }
        if large.contains(where: visit) || grid.visit(span(a, b, 0.001), until: visit) { return .solid }
        for (polygon, gap, hit) in polygons {
            if a == b ? polygon.isWithin(gap, of: a) : polygon.intersects(segmentFrom: a, to: b, clearance: gap) {
                result.formUnion(hit)
            }
        }
        return result
    }
}
