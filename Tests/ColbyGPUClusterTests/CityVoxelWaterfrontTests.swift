import XCTest
@testable import ColbyGPUCluster

final class CityVoxelWaterfrontTests: XCTestCase {
    private typealias Port = CityVoxelWaterfront
    private typealias Craft = CityVoxelWatercraft

    func testCraftStacksMatchTheirAuthoredExtents() {
        func check(_ stack: CityVoxelStack, _ size: CityScale.Extent, height: Bool) {
            XCTAssertFalse(stack.isEmpty)
            let e = stack.worldExtent
            let texels = CityScale.groundTexelsPerWorldUnit * Craft.scale
            XCTAssertEqual(e.halfX * 2 * texels, CGFloat(size.lengthTexels), accuracy: 1)
            XCTAssertEqual(e.halfY * 2 * texels, CGFloat(size.widthTexels), accuracy: 1)
            if height { XCTAssertEqual(e.height * texels, CGFloat(size.heightTexels), accuracy: 1) }
        }
        check(Craft.ferry(lit: false), CityScale.Watercraft.ferry, height: true)
        check(Craft.ferry(lit: true), CityScale.Watercraft.ferry, height: true)
        check(Craft.rowboatHull(), CityScale.Watercraft.rowboat, height: true)
        for drake in [false, true] {
            let duck = Craft.duck(drake: drake)
            let extent = duck.worldExtent
            let length = CityScale.texels(2 * extent.halfX)
            XCTAssertTrue((8...10).contains(length))
            XCTAssertEqual(extent.height, CityScale.Watercraft.duck.height, accuracy: 1e-6)
            XCTAssertEqual(duck.worldBottom, 0)
        }
        XCTAssertFalse(Port.quay().isEmpty)
        XCTAssertFalse(Port.booth(lit: false).isEmpty)
    }

    func testOnlyTheLitFerryAndLanternGlow() {
        func glow(_ stack: CityVoxelStack) -> Int {
            stack.rasterize(angle: Port.angle).pixels.count { $0.emission > 0 }
        }
        XCTAssertEqual(glow(Craft.ferry(lit: false)), 0)
        XCTAssertGreaterThan(glow(Craft.ferry(lit: true)), 0)
        XCTAssertEqual(glow(Port.lantern(emission: 0)), 0)
        XCTAssertGreaterThan(glow(Port.lantern(emission: 240)), 0)
        XCTAssertGreaterThan(glow(Port.booth(lit: true)), glow(Port.booth(lit: false)))
    }

    func testRowerFramesSweepTheOarsAndDipTheBladesOnTheDrive() {
        let strokes = (0..<Craft.rowerFrameCount).map(Craft.rowerStroke(frame:))
        XCTAssertEqual(strokes[0].sweep, 1, accuracy: 0.001)
        XCTAssertEqual(strokes[4].sweep, -1, accuracy: 0.001)
        XCTAssertTrue(strokes[1...3].allSatisfy { $0.bladeZ == 0 })
        XCTAssertTrue(strokes[5...7].allSatisfy { $0.bladeZ > 1 })
        XCTAssertEqual(Craft.rowerGripX(frame: 0), 4)
        XCTAssertEqual(Craft.rowerGripX(frame: 4), -4)
        let silhouettes = Set((0..<Craft.rowerFrameCount).map { frame -> [Int] in
            let buffer = Craft.rowboat(frame: frame).rasterize()
            return buffer.pixels.indices.filter { buffer.pixels[$0].alpha > 0 }
        })
        XCTAssertGreaterThan(silhouettes.count, 4)
    }

    func testLandingSitsOnTheEastBankClearOfTheBridge() {
        let pivot = Port.pivot
        XCTAssertEqual(Port.eastBankX(atWorldY: pivot.y), pivot.x, accuracy: 0.01)
        let footprints = Port.deckFootprints + [Port.corners(x: Port.quayX, y: (Port.quayLandY - 14)..<Port.quayLandY)]
        for quad in footprints {
            XCTAssertFalse(Self.intersects(quad, Self.quad(CityBridge.natureClearance)))
        }
        // The deck's outer edge stands over open water, its landward edge on the lawn.
        for span in Port.deckSpans {
            let x = CGFloat(span.x.lowerBound + 1)
            XCTAssertEqual(Port.bevelFraction(at: Port.world(x, CGFloat(span.edge))), 1)
            XCTAssertEqual(Port.bevelFraction(at: Port.world(x, CGFloat(Port.quayLandY))), 0)
        }
        XCTAssertLessThan(Port.deckSpans.map(\.edge).max() ?? .max, Port.hullSideY)
    }

    func testFerryHullNeverCutsTheLandingStageOnEitherLegAtAnyTempo() {
        let deck = Port.deckFootprints
        for speed in [1.0, 1.6, 2.2] {
            let cycle = 2 * (20 / speed + 3.5)
            for step in 0..<Int(cycle * 20) {
                let date = Date(timeIntervalSinceReferenceDate: Double(step) / 20)
                let ferry = CityVehicleSystem.ferry(date: date, reduceMotion: false, speedMultiplier: speed)
                let hull = Craft.ferryFootprint(center: ferry.worldPosition, angle: Craft.ferryAngle(ferry))
                for quad in deck where Self.intersects(hull, quad) {
                    XCTFail("ferry at \(ferry.worldPosition) speed \(speed) cuts the landing stage")
                    return
                }
            }
        }
    }

    func testMooredFerryLiesAlongsideTheStage() {
        var angles: Set<Int> = []
        for step in 0..<1000 {
            let date = Date(timeIntervalSinceReferenceDate: Double(step) / 20)
            let ferry = CityVehicleSystem.ferry(date: date, reduceMotion: false)
            guard ferry.isDocked else { continue }
            XCTAssertEqual(ferry.x, CityVehicleSystem.ferryDock.mooring.x, accuracy: 0.05)
            XCTAssertEqual(ferry.y, CityVehicleSystem.ferryDock.mooring.y, accuracy: 0.05)
            angles.insert(Craft.ferryAngle(ferry))
        }
        // Parallel to the stage on both legs: bow downstream or upstream.
        XCTAssertEqual(angles, [Port.angle, (Port.angle + 8) & 15])
    }

    func testFerryLanternRidesTheBowAboveTheWater() throws {
        let date = Date(timeIntervalSinceReferenceDate: 3)
        let ferry = CityVehicleSystem.ferry(date: date, reduceMotion: false)
        let light = try XCTUnwrap(CityVoxelVehicles.ferryLantern(for: ferry, night: 1))
        let unit = Float(CityScale.groundTexelsPerWorldUnit)
        let lantern = CGPoint(x: CGFloat(light.position.x / unit), y: CGFloat(light.position.y / unit))
        let heading = CityVoxelStack.heading(angleStep: Craft.ferryAngle(ferry))
        let ahead = (lantern.x - ferry.x) * cos(heading) + (lantern.y - ferry.y) * sin(heading)
        XCTAssertGreaterThan(ahead, 1.2)
        XCTAssertGreaterThan(CGFloat(light.position.z / unit), CityWaterline.surfaceZ)
    }

    @MainActor
    func testRowboatRowsInFairWeatherAndStaysAshoreWhenWet() throws {
        let clear = CityWorldPolicy(night: 0, weatherTier: .calm, storm: false, wind: 0.2)
        let storm = CityWorldPolicy(night: 0, weatherTier: .storm, storm: true, wind: 0.9)
        XCTAssertNil(CityWatercraftCrew.rowboatPose(time: 100, policy: storm))
        let a = try XCTUnwrap(CityWatercraftCrew.rowboatPose(time: 100, policy: clear))
        let b = try XCTUnwrap(CityWatercraftCrew.rowboatPose(time: 112, policy: clear))
        XCTAssertNotEqual(a.position, b.position)
        XCTAssertNotEqual(a.angle, b.angle)
        let anchor = CityRenderer.rowboatWorldAnchor
        for pose in [a, b] {
            XCTAssertLessThanOrEqual(hypot(pose.position.x - anchor.x, pose.position.y - anchor.y),
                                     CityRenderer.rowboatLoopRadius + 0.001)
            XCTAssertLessThan(pose.position.x, Port.eastBankX(atWorldY: pose.position.y) - CityShoreline.bevelRun)
        }
    }

    @MainActor
    func testCoreBoatCrewFollowTheirHullAndCowerThenResume() throws {
        let fixture = CityDioramaFixture.self
        let crowd = CityAgentSystem(scape: fixture.scape, graph: fixture.graph, placement: fixture.paths.placement)
        let clear = CityWorldPolicy(night: 0, weatherTier: .calm, storm: false, wind: 0.2)
        func advance(_ time: TimeInterval, danger: Bool, waterPolicy: CityWorldPolicy? = nil) {
            let date = Date(timeIntervalSinceReferenceDate: time)
            let ferry = CityVehicleSystem.ferry(date: date, reduceMotion: false)
            let pose = CityWatercraftCrew.rowboatPose(time: time, policy: waterPolicy ?? clear)
            let stations = CityAgentSystem.watercraftCitizens(ferry: ferry, rowboat: pose, hazards: .init(), evacuating: danger)
            crowd.advance(to: date, drivers: CityAgentDrivers(), population: .init(evacuating: danger),
                          policy: clear, activityCitizens: stations)
            for station in stations {
                guard let frame = crowd.frames.first(where: { $0.id == station.id }) else {
                    XCTFail("Missing aboard citizen \(station.id)")
                    continue
                }
                XCTAssertTrue(frame.afloat)
                XCTAssertEqual(frame.x, station.pose.foot.x, accuracy: 1e-6)
                XCTAssertEqual(frame.y, station.pose.foot.y, accuracy: 1e-6)
                XCTAssertEqual(frame.z, station.pose.foot.z, accuracy: 1e-6)
                XCTAssertEqual(frame.angle, station.pose.angle)
                XCTAssertEqual(frame.state, danger ? .cower : station.id == CityWatercraftCrew.rowing.id ? .sit : .wait)
            }
        }

        advance(100, danger: false)
        let fair = CityWatercraftCrew(agents: crowd.frames)
        let before = try XCTUnwrap(fair.portPassenger)
        let rower = try XCTUnwrap(fair.rower)
        advance(112, danger: true)
        let startled = CityWatercraftCrew(agents: crowd.frames)
        let after = try XCTUnwrap(startled.portPassenger)
        XCTAssertNotEqual(CGPoint(x: before.x, y: before.y), CGPoint(x: after.x, y: after.y))
        XCTAssertEqual(before.appearanceSeed, after.appearanceSeed)
        XCTAssertEqual(startled.rower?.appearanceSeed, rower.appearanceSeed)
        advance(114, danger: false)
        let storm = CityWorldPolicy(night: 0, weatherTier: .storm, storm: true, wind: 0.9)
        advance(115, danger: true, waterPolicy: storm)
        XCTAssertNil(CityWatercraftCrew(agents: crowd.frames).rower)
    }

    @MainActor
    func testNativeRowerFitsInsideLiveQueueBoundsWithOarsUnfurled() throws {
        let fixture = CityDioramaFixture.self
        let date = Date(timeIntervalSinceReferenceDate: 100)
        let sample = CityPalette.sample(t: 0.55)
        let world = CityWorldSimulation()
        let frame = world.frame(scape: fixture.scape, staticPaths: fixture.paths, date: date,
                                band: .street, reduceMotion: false, sample: sample)
        let field = CityVoxelFrame(sample: sample, frame: frame, time: 100, flash: 0,
                                   cameraScale: 3, interacting: false)
        let ferry = CityVehicleSystem.ferry(date: date, reduceMotion: false)
        let calm = CityWorldPolicy(night: 0, weatherTier: .calm, storm: false, wind: 0.2)
        let pose = try XCTUnwrap(CityWatercraftCrew.rowboatPose(time: 100, policy: calm))
        let extras = CityAgentSystem.watercraftCitizens(ferry: ferry, rowboat: pose, hazards: .init(), evacuating: false)
        let crowd = CityAgentSystem(scape: fixture.scape, graph: fixture.graph, placement: fixture.paths.placement)
        crowd.advance(to: date, drivers: CityAgentDrivers(), policy: calm, activityCitizens: extras)
        let crew = CityWatercraftCrew(agents: crowd.frames)
        let rower = try XCTUnwrap(crew.rower)
        let passenger = try XCTUnwrap(crew.portPassenger)
        let passengerPose = CityVoxelActors(agent: passenger, field: field, reduceMotion: true)
        XCTAssertEqual(passengerPose.build().worldExtent.height, CityScale.humanHeight, accuracy: 1e-6)
        let rowingPose = CityVoxelActors(agent: rower, field: field, reduceMotion: true, oarGripX: Craft.rowerGripX(frame: pose.frame))
        XCTAssertLessThan(rowingPose.height, passengerPose.height)
        let model = Craft.rowboat(frame: pose.frame, rower: rowingPose)
        let expected = model.worldBox(at: pose.position, z: CityWaterline.surfaceZ)
        XCTAssertEqual(expected.maxZ - CityWaterline.surfaceZ, model.worldExtent.height, accuracy: 1e-6)
        XCTAssertEqual(expected.maxY - pose.position.y, model.worldExtent.halfY, accuracy: 1e-6)

        var renderer = CityRenderer(scape: fixture.scape, staticPaths: fixture.paths, reduceMotion: true)
        renderer.voxelFrame = field
        var queue = CityLiveQueue()
        renderer.enqueueVoxelRowboat(queue: &queue, pose: pose, rower: rower,
                                     visibleRect: expected.projectedBounds.insetBy(dx: -16, dy: -16), lighting: field.lighting)
        let vessel = try XCTUnwrap(queue.sortedItems().first { $0.id == "river-rowboat" })
        XCTAssertEqual(vessel.anchor.z, CityWaterline.surfaceZ)
        let rotated = model.worldBox(at: pose.position, z: CityWaterline.surfaceZ, angle: pose.angle)
        // The queue translates the cached local box after rotation. Rounding
        // can differ by an ulp from rotating directly at the world anchor.
        XCTAssertEqual(vessel.box.minX, rotated.minX, accuracy: 1e-12)
        XCTAssertEqual(vessel.box.maxX, rotated.maxX, accuracy: 1e-12)
        XCTAssertEqual(vessel.box.minY, rotated.minY, accuracy: 1e-12)
        XCTAssertEqual(vessel.box.maxY, rotated.maxY, accuracy: 1e-12)
        XCTAssertEqual(vessel.box.minZ, rotated.minZ, accuracy: 1e-12)
        XCTAssertEqual(vessel.box.maxZ, rotated.maxZ, accuracy: 1e-12)
        XCTAssertGreaterThan(vessel.box.maxZ, CityWaterline.surfaceZ + CityScale.Watercraft.rowboat.height)
    }

    @MainActor
    func testBothCitiesCanReachTheWaterfrontStopsWithoutWalkingOnOpenWater() throws {
        let colby = CityScape.build(snapshot: CityRenderHarness.colbySnapshot(date: CityDioramaFixture.snapshot.generatedAt))
        let colbyPaths = CitySceneStaticPaths(scape: colby)
        let colbyGraph = CityNavGraph(scape: colby, occupancy: colbyPaths.occupancy,
                                      groundBounds: colbyPaths.groundWorldBounds)
        for graph in [CityDioramaFixture.graph, colbyGraph] {
            let hub = try XCTUnwrap(graph.transitHub)
            for role in Port.Stop.allCases {
                let stop = try XCTUnwrap(graph.waterfront[role], "Missing waterfront stop \(role)")
                let path = try XCTUnwrap(graph.path(from: hub, to: stop))
                XCTAssertEqual(graph.nodes[stop].kind, .waterfront)
                for (a, b) in zip(path, path.dropFirst()) {
                    let from = graph.nodes[a], to = graph.nodes[b]
                    XCTAssertTrue(graph.isClear(segmentFrom: CGPoint(x: from.x, y: from.y),
                                                to: CGPoint(x: to.x, y: to.y)))
                }
            }
            let pier = graph.nodes[try XCTUnwrap(graph.waterfront[.pier])]
            XCTAssertEqual(pier.z, try XCTUnwrap(Port.walkingSurface(at: CGPoint(x: pier.x, y: pier.y))))
            XCTAssertFalse(graph.isClear(point: CityVehicleSystem.ferryDock.mooring),
                           "The gangway is not permanent walkable space")
        }
    }

    @MainActor
    func testVisitorsUseTheBenchAndPierAndACommuterDisembarksOnlyWhenMoored() throws {
        let fixture = CityDioramaFixture.self
        let crowd = CityAgentSystem(scape: fixture.scape, graph: fixture.graph, placement: fixture.paths.placement)
        let drivers = CityAgentDrivers()
        func step(_ seconds: TimeInterval) {
            let date = Date(timeIntervalSinceReferenceDate: seconds)
            let ferry = CityVehicleSystem.ferry(date: date, reduceMotion: false)
            crowd.advance(to: date, drivers: drivers, ferry: ferry.portCall)
        }
        step(0)
        let seated = try XCTUnwrap(crowd.frames.first { $0.reasonText == "Sitting on the quay bench" })
        let waiting = try XCTUnwrap(crowd.frames.first { $0.reasonText == "Waiting for the ferry" })
        let graph = fixture.graph
        let bench = graph.nodes[try XCTUnwrap(graph.waterfront[.bench])]
        let landing = graph.nodes[try XCTUnwrap(graph.waterfront[.waiting])]
        XCTAssertEqual(seated.state, .sit)
        XCTAssertEqual(CGPoint(x: seated.x, y: seated.y), CGPoint(x: bench.x, y: bench.y))
        XCTAssertEqual(waiting.state, .wait)
        XCTAssertEqual(CGPoint(x: waiting.x, y: waiting.y), CGPoint(x: landing.x, y: landing.y))
        XCTAssertFalse(crowd.frames.contains { $0.id == "commuter-ferry" })

        step(5.1)
        let passenger = try XCTUnwrap(crowd.frames.first { $0.id == "commuter-ferry" })
        XCTAssertEqual(passenger.reasonText, "Disembarking from the ferry")
        XCTAssertEqual(CGPoint(x: passenger.x, y: passenger.y), Port.boardingPoint)
        XCTAssertEqual(passenger.z, Port.boardingZ)
        XCTAssertEqual(crowd.frames.first { $0.id == waiting.id }?.reasonText, "Watching the ferry unload")

        for t in stride(from: 5.6, through: 9.0, by: 0.25) {
            step(t)
            let ashore = try XCTUnwrap(crowd.frames.first { $0.id == passenger.id })
            XCTAssertTrue(graph.isClear(point: CGPoint(x: ashore.x, y: ashore.y)))
        }
        let inland = try XCTUnwrap(crowd.frames.first { $0.id == passenger.id })
        XCTAssertGreaterThan(hypot(inland.x - passenger.x, inland.y - passenger.y), 1)
    }

    @MainActor
    func testActualLagoonDiversionAlarmsPassengersWaitingAtTheLanding() throws {
        let fixture = CityDioramaFixture.self
        let graph = fixture.graph
        let crowd = CityAgentSystem(scape: fixture.scape, graph: graph, placement: fixture.paths.placement)
        let date = Date(timeIntervalSinceReferenceDate: 0)
        let drivers = CityAgentDrivers()
        crowd.advance(to: date, drivers: drivers, ferry: .crossing)
        let waiting = try XCTUnwrap(crowd.frames.first { $0.reasonText == "Waiting for the ferry" })

        let station: CGFloat = 0.85
        let center = CityVehicleSystem.ferryPath(station)
        let ferry = CityVehicle(id: "river-ferry", x: center.x, y: center.y,
                                kind: .ferry(ahead: CityVehicleSystem.ferryPath(station + 0.01),
                                             behind: CityVehicleSystem.ferryPath(station - 0.01), station: station))
        let surge = CityRiverAvoidance(site: CGPoint(x: center.x + 7, y: center.y), strength: 1, elapsed: 2)
        let call = CityVehicleSystem.divertFerry(ferry, around: surge).portCall
        XCTAssertEqual(call, .diverted)
        crowd.advance(to: date, drivers: drivers, ferry: call)
        let startled = try XCTUnwrap(crowd.frames.first { $0.id == waiting.id })
        XCTAssertEqual(startled.emote, "emote.alarm")
        XCTAssertEqual(startled.state, .hurry)

        crowd.advance(to: date.addingTimeInterval(1.5), drivers: drivers, ferry: call)
        let retreat = try XCTUnwrap(crowd.frames.first { $0.id == waiting.id })
        let entrance = graph.nodes[try XCTUnwrap(graph.waterfront[.entrance])]
        XCTAssertLessThan(hypot(retreat.x - entrance.x, retreat.y - entrance.y), 0.2)
        XCTAssertTrue(graph.isClear(point: CGPoint(x: retreat.x, y: retreat.y)))
        XCTAssertFalse(crowd.frames.contains { $0.id == "commuter-ferry" })
    }

    // MARK: Convex quads

    private static func quad(_ rect: CGRect) -> [CGPoint] {
        [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
         CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)]
    }

    /// Separating-axis test for two convex polygons.
    private static func intersects(_ a: [CGPoint], _ b: [CGPoint]) -> Bool {
        for polygon in [a, b] {
            for i in polygon.indices {
                let p = polygon[i], q = polygon[(i + 1) % polygon.count]
                let axis = CGPoint(x: q.y - p.y, y: p.x - q.x)
                let pa = a.map { $0.x * axis.x + $0.y * axis.y }, pb = b.map { $0.x * axis.x + $0.y * axis.y }
                if (pa.max() ?? 0) <= (pb.min() ?? 0) || (pb.max() ?? 0) <= (pa.min() ?? 0) { return false }
            }
        }
        return true
    }
}
