import CoreGraphics
import XCTest
@testable import ColbyGPUCluster

@MainActor
enum CityDioramaFixture {
    static let scape = CityScape.build(snapshot: CityRenderHarness.demoSnapshot())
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
            if node.kind != .doorway || abs(node.z - 0.7) > 0.01 || !near.contains(CGPoint(x: node.x, y: node.y)) {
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
        let deck = scape.bridgeDeck
        let bridgeZone = CGRect(
            x: deck.min.0 - 16,
            y: deck.min.1 - 16,
            width: deck.max.0 - deck.min.0 + 32,
            height: deck.max.1 - deck.min.1 + 32
        )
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
                XCTAssertTrue(node.kind == .bridge || node.kind == .transit, "node \(node.id) stands in the river")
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
                        let bridgeEnd = a.kind == .bridge || a.kind == .transit || b.kind == .bridge || b.kind == .transit
                        if !bridgeZone.contains(point) && !bridgeEnd {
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

    func testDemoSnapshotGraphMatchesPlacementFingerprint() {
        let fingerprint = navGraphFingerprint(graph)
        XCTAssertEqual(fingerprint.nodes, 3882)
        XCTAssertEqual(fingerprint.links, 5106)
        XCTAssertEqual(fingerprint.hash, 3_064_408_384_536_754_410)
    }

    func testNavGraphInitIsSafeOffTheMainActor() async {
        let scape = CityDioramaFixture.scape
        let occupancy = CityDioramaFixture.paths.occupancy
        let bounds = CityDioramaFixture.paths.groundWorldBounds
        let built = await Task.detached {
            CityNavGraph(scape: scape, occupancy: occupancy, groundBounds: bounds)
        }.value
        let fingerprint = navGraphFingerprint(built)
        XCTAssertEqual(fingerprint.nodes, 3882)
        XCTAssertEqual(fingerprint.links, 5106)
        XCTAssertEqual(fingerprint.hash, 3_064_408_384_536_754_410)
        XCTAssertEqual(built.nodes.map(\.id), graph.nodes.map(\.id))
        XCTAssertEqual(built.neighbors, graph.neighbors)
    }
}

private func navGraphFingerprint(_ graph: CityNavGraph) -> (nodes: Int, links: Int, hash: UInt64) {
    var links = 0
    var hash: UInt64 = 1_469_598_103_934_665_603
    func mix(_ value: UInt64) {
        hash ^= value
        hash = hash &* 1_099_511_628_211
    }
    mix(UInt64(graph.nodes.count))
    for node in graph.nodes {
        mix(UInt64(node.id))
        mix(UInt64(node.x.bitPattern))
        mix(UInt64(node.y.bitPattern))
        mix(UInt64(node.z.bitPattern))
        for byte in node.kind.rawValue.utf8 { mix(UInt64(byte)) }
        mix(0x9e)
        if let plotID = node.plotID {
            for byte in plotID.utf8 { mix(UInt64(byte)) }
        }
        mix(0x9f)
    }
    for (index, list) in graph.neighbors.enumerated() {
        mix(UInt64(index))
        mix(UInt64(list.count))
        for next in list {
            mix(UInt64(next))
            links += 1
        }
    }
    links /= 2
    mix(UInt64(links))
    return (graph.nodes.count, links, hash)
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
    append(scape.plots.compactMap { scape.entryPath(for: $0.id) })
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
