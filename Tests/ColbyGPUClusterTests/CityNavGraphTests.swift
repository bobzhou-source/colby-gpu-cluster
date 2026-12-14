import CoreGraphics
import XCTest
@testable import ColbyGPUCluster

@MainActor
enum CityDioramaFixture {
    static let snapshot = CityRenderHarness.demoSnapshot(date: Date(timeIntervalSinceReferenceDate: 700_000_000))
    static let scape = CityScape.build(snapshot: snapshot)
    static let paths = CitySceneStaticPaths(scape: scape)
    static let graph = CityNavGraph(
        scape: scape,
        occupancy: paths.occupancy,
        groundBounds: paths.groundWorldBounds
    )
}

@MainActor
final class CityNavGraphTests: XCTestCase {
    private var scape: CityScape { CityDioramaFixture.scape }
    private var paths: CitySceneStaticPaths { CityDioramaFixture.paths }
    private var graph: CityNavGraph { CityDioramaFixture.graph }

    func testReclaimedSpursRemoveWalkwayNodesAndEdgesWithoutCuttingArterials() throws {
        let stages = paths.roadFrontages.stages(Dictionary(uniqueKeysWithValues:
            scape.plots.map { ($0.id, AbandonmentStage.reclaimed) }
        ))
        let closures = paths.roadFrontages.closures(stages: stages)
        let originalNode = try XCTUnwrap(graph.nodes.first {
            let point = CGPoint(x: $0.x, y: $0.y)
            return ($0.kind == .sidewalk || $0.kind == .crosswalk || $0.kind == .apron) && closures.blocks(point, point)
        })
        let closed = CityNavGraph(scape: scape, occupancy: paths.occupancy,
                                  groundBounds: paths.groundWorldBounds, roadClosures: closures)
        XCTAssertFalse(closed.isClear(point: CGPoint(x: originalNode.x, y: originalNode.y)))
        for node in closed.nodes {
            let point = CGPoint(x: node.x, y: node.y)
            XCTAssertFalse(closures.blocks(point, point))
            for id in closed.neighbors[node.id] where id > node.id {
                let next = closed.nodes[id]
                XCTAssertFalse(closures.blocks(point, CGPoint(x: next.x, y: next.y)))
            }
        }
        let arterial = try XCTUnwrap(scape.roadNetwork.crosswalks.first { crossing in
            let (a, b) = crossing.landings
            return !closures.blocks(a, b) && graph.isClear(segmentFrom: a, to: b)
        })
        let (a, b) = arterial.landings
        let from = try XCTUnwrap(closed.nearestNode(to: a, kinds: [.sidewalk, .crosswalk]))
        let to = try XCTUnwrap(closed.nearestNode(to: b, kinds: [.sidewalk, .crosswalk]))
        XCTAssertNotEqual(from, to)
        XCTAssertNotNil(closed.path(from: from, to: to))
    }

    func testGraphIsConnectedAndEveryPlotHasADoorway() {
        let graph = self.graph
        XCTAssertGreaterThan(
            graph.nodes.count,
            100,
            "nodes=\(graph.nodes.count) hub=\(String(describing: graph.transitHub))"
        )
        XCTAssertEqual(graph.neighbors.count, graph.nodes.count)
        for (index, node) in graph.nodes.enumerated() {
            XCTAssertEqual(node.id, index)
        }
        guard let hub = graph.transitHub else {
            XCTFail("missing transit hub")
            return
        }
        XCTAssertEqual(graph.nodes[hub].kind, .transit)

        var seen = Set<Int>()
        var stack = [hub]
        while let id = stack.popLast() {
            guard seen.insert(id).inserted else { continue }
            stack.append(contentsOf: graph.neighbors[id])
        }
        XCTAssertEqual(seen.count, graph.nodes.count, "hub component \(seen.count) of \(graph.nodes.count)")

        for (index, list) in graph.neighbors.enumerated() {
            XCTAssertEqual(list, list.sorted())
            XCTAssertEqual(Set(list).count, list.count)
            for next in list {
                XCTAssertNotEqual(next, index)
                XCTAssertTrue(graph.neighbors[next].contains(index))
            }
        }

        var missing: [String] = []
        var misplaced: [String] = []
        for plot in scape.plots where !plot.isCivic {
            guard let id = graph.doorway(forPlot: plot.id) else {
                missing.append(plot.id)
                continue
            }
            let node = graph.nodes[id]
            let near = CGRect(x: plot.x - 1.5, y: plot.y - 1.5, width: plot.w + 3, height: plot.d + 3)
            if node.kind != .doorway || abs(node.z - CityScale.plotSlabHeight) > 0.01 || !near.contains(CGPoint(x: node.x, y: node.y)) {
                misplaced.append("\(plot.id)@\(node.x),\(node.y) z=\(node.z) \(node.kind)")
            }
        }
        XCTAssertTrue(missing.isEmpty, "missing doorways \(missing.prefix(12))")
        XCTAssertTrue(misplaced.isEmpty, "bad doorways \(misplaced.prefix(8))")
        XCTAssertNil(graph.islandLanding(forPlot: "no-such-plot"))
        XCTAssertNil(graph.doorway(forPlot: "no-such-plot"))
        for plot in scape.plots where plot.isCivic {
            XCTAssertNotNil(graph.islandLanding(forPlot: plot.id), "civic \(plot.id)")
        }
    }

    func testNodesAndEdgesStayClearOfBlockers() {
        let graph = self.graph
        guard graph.nodes.count > 100 else {
            XCTFail("graph did not build")
            return
        }
        let hardTags: Set<CityOccupancy.Tag> = [
            .building, .shop, .tree, .lamp, .prop, .fixture, .parkedCar, .campground, .terrain, .activity,
        ]
        var hardRects: [CGRect] = []
        var roadRects: [CGRect] = []
        let riverPolygons = paths.occupancy.polygons.filter { $0.tag == .river }
        XCTAssertFalse(riverPolygons.isEmpty, "the river is an occupancy polygon")
        for footprint in paths.occupancy.footprints {
            if hardTags.contains(footprint.tag) { hardRects.append(footprint.rect) }
            if footprint.tag == .road || footprint.tag == .avenue { roadRects.append(footprint.rect) }
        }
        let hard = RectGrid(rects: hardRects)
        let roads = RectGrid(rects: roadRects)
        let deck = scape.bridgeDeck.insetBy(dx: -0.001, dy: -0.001)
        let chasms = scape.plots.filter(\.isCivic).map {
            CGRect(x: $0.x - 4.5, y: $0.y - 4.5, width: $0.w + 9, height: $0.d + 9)
        }
        let crossings = IntersectionIndex(points: streetIntersections(scape))

        for node in graph.nodes {
            let point = CGPoint(x: node.x, y: node.y)
            if let hit = hard.hit(point) {
                XCTFail("node \(node.id) \(node.kind) inside \(hit)")
                return
            }
            if riverPolygons.contains(where: { $0.contains(point) }) {
                let onBridge = deck.contains(point) && (node.kind == .bridge || node.kind == .transit)
                let onQuay = node.kind == .waterfront && CityVoxelWaterfront.walkingSurface(at: point) != nil
                XCTAssertTrue(onBridge || onQuay, "node \(node.id) stands in open water")
            }
            for chasm in chasms where chasm.contains(point) {
                XCTFail("node \(node.id) is in the civic chasm")
                return
            }
            XCTAssertTrue(graph.isClear(point: point), "isClear node \(node.id) \(node.kind)")
        }

        for index in graph.nodes.indices {
            for next in graph.neighbors[index] where next > index {
                let a = graph.nodes[index]
                let b = graph.nodes[next]
                let start = CGPoint(x: a.x, y: a.y)
                let end = CGPoint(x: b.x, y: b.y)
                if !graph.isClear(segmentFrom: start, to: end) {
                    var tags: [String] = []
                    for point in samples(from: start, to: end) {
                        for footprint in paths.occupancy.footprints {
                            let clearance = CityNavGraph.blockers[footprint.tag] ?? -1
                            guard clearance >= 0 else { continue }
                            if footprint.rect.insetBy(dx: -clearance, dy: -clearance).contains(point) {
                                tags.append(footprint.tag.rawValue)
                            }
                        }
                    }
                    XCTFail("edge \(index)-\(next) \(a.kind)->\(b.kind) \(start)->\(end) \(Set(tags))")
                    return
                }
                var crossesStreet = false
                for point in samples(from: start, to: end) {
                    if let hit = hard.hit(point) {
                        XCTFail("edge \(index)-\(next) hits \(hit)")
                        return
                    }
                    for chasm in chasms where chasm.contains(point) {
                        XCTFail("edge \(index)-\(next) crosses the chasm")
                        return
                    }
                    if riverPolygons.contains(where: { $0.contains(point) }) {
                        if !deck.contains(point),
                           a.kind != .waterfront || b.kind != .waterfront || CityVoxelWaterfront.walkingSurface(at: point) == nil {
                            XCTFail("edge \(index)-\(next) crosses open water at \(point)")
                            return
                        }
                    }
                    if roads.hit(point) != nil { crossesStreet = true }
                }
                if crossesStreet {
                    let mid = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
                    let nearest = crossings.distance(to: mid)
                    if nearest > 5 {
                        XCTFail("street crossing \(index)-\(next) midpoint is \(nearest) from an intersection")
                        return
                    }
                }
            }
        }
    }

    func testParkingAislesConnectToSidewalksAndGPUDoorways() throws {
        let graph = self.graph
        let doorway = try XCTUnwrap(scape.plots.lazy.filter { !$0.isCivic }.compactMap { graph.doorway(forPlot: $0.id) }.first)
        XCTAssertFalse(scape.parkingLots.isEmpty)
        for lot in scape.parkingLots {
            let aisle = try XCTUnwrap(graph.nodes.first {
                $0.kind == .apron && lot.aisleRect.insetBy(dx: -0.001, dy: -0.001).contains(CGPoint(x: $0.x, y: $0.y))
            }, "\(lot.id) has no walkable aisle")
            XCTAssertEqual(aisle.z, 0, lot.id)
            let route = try XCTUnwrap(graph.path(from: aisle.id, to: doorway), "\(lot.id) is disconnected from the GPU city")
            XCTAssertTrue(route.contains { graph.nodes[$0].kind == .sidewalk }, "\(lot.id) has no route via a sidewalk")
        }
    }

    func testPathIsDeterministicAndContiguous() {
        let graph = self.graph
        guard let hub = graph.transitHub else {
            XCTFail("missing hub")
            return
        }
        let doors = scape.plots.filter { !$0.isCivic }.compactMap { graph.doorway(forPlot: $0.id) }
        XCTAssertGreaterThan(doors.count, 1)
        let start = doors[0]
        let goal = doors[doors.count / 2]
        let first = graph.path(from: start, to: goal)
        let second = graph.path(from: start, to: goal)
        XCTAssertEqual(first, second)
        guard let path = first else {
            XCTFail("no path \(start) -> \(goal)")
            return
        }
        XCTAssertEqual(path.first, start)
        XCTAssertEqual(path.last, goal)
        XCTAssertGreaterThan(path.count, 1)
        for (lhs, rhs) in zip(path, path.dropFirst()) {
            XCTAssertTrue(graph.neighbors[lhs].contains(rhs))
        }
        let line = graph.polyline(path)
        XCTAssertEqual(line.count, path.count)
        XCTAssertEqual(line.first?.x ?? -1, graph.nodes[start].x)
        XCTAssertEqual(line.last?.y ?? -1, graph.nodes[goal].y)
        XCTAssertEqual(graph.path(from: hub, to: hub), [hub])
        let viaHub = graph.path(from: hub, to: goal)
        XCTAssertEqual(viaHub, graph.path(from: hub, to: goal))
        XCTAssertEqual(viaHub?.first, hub)
        XCTAssertEqual(viaHub?.last, goal)

        let near = graph.nearestNode(to: CGPoint(x: graph.nodes[goal].x, y: graph.nodes[goal].y))
        XCTAssertEqual(near, goal)
        let doorsOnly = graph.nearestNode(to: CGPoint(x: graph.nodes[goal].x + 3, y: graph.nodes[goal].y), kinds: [.doorway])
        XCTAssertNotNil(doorsOnly)
        if let doorsOnly {
            XCTAssertEqual(graph.nodes[doorsOnly].kind, .doorway)
        }
        XCTAssertGreaterThan(CityNavGraph.blockers[.building] ?? 0, 0)
        XCTAssertNotNil(CityNavGraph.blockers[.parkedCar])
        XCTAssertNotNil(CityNavGraph.blockers[.river])
        XCTAssertNotNil(CityNavGraph.blockers[.prop])
        XCTAssertNotNil(CityNavGraph.blockers[.terrain])
    }

    func testNavGraphInitIsSafeOffTheMainActor() async {
        let scape = CityDioramaFixture.scape
        let occupancy = CityDioramaFixture.paths.occupancy
        let bounds = CityDioramaFixture.paths.groundWorldBounds
        let built = await Task.detached {
            CityNavGraph(scape: scape, occupancy: occupancy, groundBounds: bounds)
        }.value
        XCTAssertEqual(built.nodes, graph.nodes)
        XCTAssertEqual(built.neighbors, graph.neighbors)
    }
}

private struct RectGrid {
    let cell: CGFloat
    var buckets: [Int: [CGRect]] = [:]
    var large: [CGRect] = []

    init(rects: [CGRect], cell: CGFloat = 16) {
        self.cell = cell
        for rect in rects where rect.width > 0 && rect.height > 0 {
            let x0 = Int(floor(rect.minX / cell))
            let x1 = Int(floor(rect.maxX / cell))
            let y0 = Int(floor(rect.minY / cell))
            let y1 = Int(floor(rect.maxY / cell))
            if x1 - x0 > 10 || y1 - y0 > 10 {
                large.append(rect)
                continue
            }
            for x in x0...x1 {
                for y in y0...y1 {
                    buckets[x &* 73856093 ^ y &* 19349663, default: []].append(rect)
                }
            }
        }
    }

    func hit(_ point: CGPoint) -> CGRect? {
        if let rect = large.first(where: { $0.contains(point) }) { return rect }
        let key = Int(floor(point.x / cell)) &* 73856093 ^ Int(floor(point.y / cell)) &* 19349663
        return buckets[key, default: []].first { $0.contains(point) }
    }
}

private struct IntersectionIndex {
    let cell: CGFloat = 8
    var buckets: [Int: [CGPoint]] = [:]

    init(points: [CGPoint]) {
        for point in points {
            let key = Int(floor(point.x / cell)) &* 73856093 ^ Int(floor(point.y / cell)) &* 19349663
            buckets[key, default: []].append(point)
        }
    }

    func distance(to point: CGPoint) -> CGFloat {
        var best = CGFloat.greatestFiniteMagnitude
        let reach = 2
        let originX = Int(floor(point.x / cell))
        let originY = Int(floor(point.y / cell))
        for dx in -reach...reach {
            for dy in -reach...reach {
                let key = (originX + dx) &* 73856093 ^ (originY + dy) &* 19349663
                for candidate in buckets[key, default: []] {
                    best = min(best, hypot(candidate.x - point.x, candidate.y - point.y))
                }
            }
        }
        if best < 20 { return best }
        for bucket in buckets.values {
            for candidate in bucket {
                best = min(best, hypot(candidate.x - point.x, candidate.y - point.y))
            }
        }
        return best
    }
}

private func samples(from start: CGPoint, to end: CGPoint) -> [CGPoint] {
    let dx = end.x - start.x
    let dy = end.y - start.y
    let length = hypot(dx, dy)
    let steps = max(1, Int(ceil(Double(length / 0.15))))
    return (0...steps).map { step in
        let t = CGFloat(step) / CGFloat(steps)
        return CGPoint(x: start.x + dx * t, y: start.y + dy * t)
    }
}

private func streetIntersections(_ scape: CityScape) -> [CGPoint] {
    var points = cityStreetIntersectionPoints(scape: scape).map { CGPoint(x: $0.0, y: $0.1) }
    points.append(contentsOf: scape.avenue.map { CGPoint(x: $0.0, y: $0.1) })
    points.append(contentsOf: scape.localStreets.flatMap { street in street.map { CGPoint(x: $0.0, y: $0.1) } })
    var segments: [(CGPoint, CGPoint)] = []
    func append(_ lines: [[(CGFloat, CGFloat)]]) {
        for line in lines {
            for (start, end) in zip(line, line.dropFirst()) {
                let a = CGPoint(x: start.0, y: start.1)
                let b = CGPoint(x: end.0, y: end.1)
                if hypot(a.x - b.x, a.y - b.y) > 0.05 { segments.append((a, b)) }
            }
        }
    }
    append(scape.localStreets)
    append([scape.avenue])
    for index in segments.indices {
        let lhs = segments[index]
        for other in (index + 1)..<segments.count {
            if let hit = segmentHit(lhs.0, lhs.1, segments[other].0, segments[other].1) {
                points.append(hit)
            }
        }
    }
    return points
}

private func segmentHit(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> CGPoint? {
    let rx = b.x - a.x
    let ry = b.y - a.y
    let sx = d.x - c.x
    let sy = d.y - c.y
    let denominator = rx * sy - ry * sx
    if abs(denominator) < 0.000_000_1 { return nil }
    let t = ((c.x - a.x) * sy - (c.y - a.y) * sx) / denominator
    let u = ((c.x - a.x) * ry - (c.y - a.y) * rx) / denominator
    guard t >= 0, t <= 1, u >= 0, u <= 1 else { return nil }
    return CGPoint(x: a.x + t * rx, y: a.y + t * ry)
}
