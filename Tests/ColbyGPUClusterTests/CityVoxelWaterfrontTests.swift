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
        for frame in 0..<Craft.rowerFrameCount { XCTAssertFalse(Craft.rower(frame: frame).isEmpty) }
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
        let silhouettes = Set((0..<Craft.rowerFrameCount).map { frame -> [Int] in
            let buffer = Craft.rower(frame: frame).rasterize()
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
        XCTAssertNil(CityRenderer.rowboatPose(time: 100, policy: storm))
        let a = try XCTUnwrap(CityRenderer.rowboatPose(time: 100, policy: clear))
        let b = try XCTUnwrap(CityRenderer.rowboatPose(time: 112, policy: clear))
        XCTAssertNotEqual(a.position, b.position)
        XCTAssertNotEqual(a.angle, b.angle)
        let anchor = CityRenderer.rowboatWorldAnchor
        for pose in [a, b] {
            XCTAssertLessThanOrEqual(hypot(pose.position.x - anchor.x, pose.position.y - anchor.y),
                                     CityRenderer.rowboatLoopRadius + 0.001)
            XCTAssertLessThan(pose.position.x, Port.eastBankX(atWorldY: pose.position.y) - CityShoreline.bevelRun)
        }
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
