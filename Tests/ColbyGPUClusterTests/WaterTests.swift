import XCTest
@testable import ColbyGPUCluster

/// River, channel and bay are one body of water.
@MainActor final class WaterTests: XCTestCase {
    private static let city: (scape: CityScape, paths: CitySceneStaticPaths) = {
        let scape = CityScape.build(snapshot: CityScenario.fixture(.colby, date: SmallCity.now)); return (scape, .init(scape: scape)) }()
    private var canyon: CanyonTerrain { get throws { try XCTUnwrap(Self.city.paths.canyon) } }
    private static let pitch: CGFloat = 0.8

    /// Distance from every sample to the nearest thing that is not open water, in units.
    private func depths(_ canyon: CanyonTerrain) -> (area: CGRect, columns: Int, clear: [CGFloat]) {
        let river = WorldSpace.Statics.Polygon(points: CityScape.riverPolygon().map(CGPoint.init(city:)), tag: .river)
        let island = WorldSpace.Statics.Polygon(points: CityScape.riverIslandPolygon().map(CGPoint.init(city:)), tag: .terrain)
        let area = canyon.bay.bounds.union(river.bounds), columns = Int(area.width / Self.pitch), rows = Int(area.height / Self.pitch)
        var clear = (0..<columns * rows).map { k -> CGFloat in let p = CGPoint(x: area.minX + (CGFloat(k % columns) + 0.5) * Self.pitch, y: area.minY + (CGFloat(k / columns) + 0.5) * Self.pitch)
            return canyon.waterSurface(at: p) != nil || !canyon.bay.contains(p) && river.contains(p) && !island.contains(p) ? .greatestFiniteMagnitude : 0 }
        cityChamfer(&clear, columns, rows)
        return (area, columns, clear.map { $0 * Self.pitch }) }
    private func clear(_ map: (area: CGRect, columns: Int, clear: [CGFloat]), _ p: CGPoint) -> CGFloat { map.clear[Int((p.y - map.area.minY) / Self.pitch) * map.columns + Int((p.x - map.area.minX) / Self.pitch)] }
    private func reaches(_ map: (area: CGRect, columns: Int, clear: [CGFloat]), from a: CGPoint, to b: CGPoint, radius: CGFloat) -> Bool {
        func cell(_ p: CGPoint) -> Int { Int((p.y - map.area.minY) / Self.pitch) * map.columns + Int((p.x - map.area.minX) / Self.pitch) }
        var seen = Set([cell(a)]), stack = [cell(a)]
        guard map.clear[cell(a)] > radius else { return false }
        while let k = stack.popLast() { if k == cell(b) { return true }
            for n in [k - 1, k + 1, k - map.columns, k + map.columns] where map.clear.indices.contains(n) && map.clear[n] > radius && seen.insert(n).inserted { stack.append(n) } }
        return false }

    func testTheWidestWaderSwimsFromTheRiverToTheBay() throws {
        let canyon = try canyon, channel = try XCTUnwrap(canyon.bay.channel), map = depths(canyon)
        let river = CGPoint(city: CityScape.riverPoint(0.5, lateral: 0)), end = channel.stations.last!.point
        func place(_ k: Int) -> CGPoint { CGPoint(x: map.area.minX + (CGFloat(k % map.columns) + 0.5) * Self.pitch, y: map.area.minY + (CGFloat(k / map.columns) + 0.5) * Self.pitch) }
        // The widest open place on the far side of the bay, well beyond the channel's own mouth.
        let bay = place(try XCTUnwrap(map.clear.indices.filter { place($0).cityDistance(end) > 150 && canyon.level(at: place($0)) == CanyonTerrain.waterZ && canyon.bay.contains(place($0)) }.max { map.clear[$0] < map.clear[$1] }))
        let lane = canyon.waterway.point(canyon.waterway.length)
        XCTAssertGreaterThan(lane.cityDistance(end), 20, "boats and ducks get out onto the bay")
        XCTAssertTrue(reaches(map, from: river, to: bay, radius: 0))
        // Past the city bridge, which spans less than his width, the kaiju has room all the way. Half a sample more than his radius: distances run between the middles of samples.
        let lagoon = try XCTUnwrap(channel.stations.filter { $0.along < 30 }.max { a, b in clear(map, a.point) < clear(map, b.point) }).point
        XCTAssertTrue(reaches(map, from: lagoon, to: bay, radius: CityChannel.clearHalf + Self.pitch / 2))
    }

    func testTheWaterRunsDownhillInStepsASwimmerCanTake() throws {
        let canyon = try canyon, bay = canyon.bay, channel = try XCTUnwrap(bay.channel)
        XCTAssertEqual(channel.levels.first, CityWaterline.surfaceZ); XCTAssertEqual(channel.levels.last, CanyonTerrain.waterZ)
        XCTAssertEqual(channel.risers, channel.risers.sorted())
        for (a, b) in zip(channel.levels, channel.levels.dropFirst()) { XCTAssertLessThan(b, a); XCTAssertLessThan(a - b, CityChannel.depth) }
        // Along the clear middle no two neighbouring cells differ by more than the water is deep.
        for j in 0..<bay.south.count - 1 { for i in 0..<bay.east.count - 1 {
            guard let o = bay.offset(i, j), o < CityChannel.clearHalf, let here = bay.water(i, j) else { continue }
            for (x, y) in [(i + 1, j), (i, j + 1)] { if let next = bay.offset(x, y), next < CityChannel.clearHalf, let level = bay.water(x, y) { XCTAssertLessThan(abs(level - here), CityChannel.depth, "\(i),\(j)") } } } }
    }

    func testBothCrossingsJoinTheFarMeadowToTheCity() throws {
        let canyon = try canyon, graph = Self.city.paths.pathGraph, hub = try XCTUnwrap(graph.transitHub), crossings = canyon.bay.crossings
        XCTAssertEqual(crossings.map(\.kind), [.stone, .timber])
        let field = WorldField(scape: Self.city.scape, paths: Self.city.paths), motion = Locomotion()
        for c in crossings { let deck = c.deck, far = CGPoint(x: deck.minX - 0.6, y: deck.midY)
            XCTAssertGreaterThanOrEqual(c.walkway.height, c.kind.clear - 0.001)
            let bank = try XCTUnwrap(graph.nodes.first { $0.point.cityDistance(far) < 0.01 }, "\(c.kind)")
            XCTAssertNotNil(graph.path(from: hub, to: bank.id), "\(c.kind)")
            XCTAssertTrue(graph.isClear(segmentFrom: CGPoint(x: deck.minX + 0.2, y: deck.midY), to: CGPoint(x: deck.maxX - 0.2, y: deck.midY)), "\(c.kind)")
            let on = motion.support(SIMD3(Float(deck.midX), Float(deck.midY), 0), field), off = motion.support(SIMD3(Float(deck.midX), Float(deck.maxY + 2), 0), field)
            XCTAssertEqual(on.z, 0); XCTAssertEqual(on.surface, .ground)
            XCTAssertEqual(CGFloat(off.z), canyon.level(at: CGPoint(x: deck.midX, y: deck.maxY + 2)), accuracy: 0.001); XCTAssertEqual(off.surface, .air) }
        for plot in Self.city.scape.plots where !plot.isCivic { XCTAssertNotNil(graph.doorway(forPlot: plot.id).flatMap { graph.path(from: hub, to: $0) }, plot.id) }
    }

    func testTentaclesMaySurfaceInAllThreeWatersButNeverBeforeAMachine() throws {
        let canyon = try canyon, way = canyon.waterway
        for reach in CityWaterway.Reach.allCases { let all = try XCTUnwrap(way.berths[reach], "\(reach)"); XCTAssertGreaterThan(all.count, 30, "\(reach)")
            for berth in all { let p = berth.point
                XCTAssertEqual(canyon.waterline(at: p), berth.z)
                XCTAssertFalse(canyon.landingSites.values.contains { $0.sweptFootprint.contains(p) }, "\(p)") } }
    }
}
