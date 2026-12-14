import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityTurningTests: XCTestCase {
    func testBothLoopDirectionsVisitEveryYawWithoutSkippingAtSeam() {
        for sign in [CGFloat(1), -1] {
            let route = CityWorldDirector.RouteMetrics([(0, 0), (8, 0), (8, 8 * sign), (0, 8 * sign), (0, 0)])
            let path = CityMobilityGraph.Path(route, loops: true)
            var car = VehicleAgent(id: "loop", path: path, style: .van, cruise: 5, start: .distantPast)
            var bins = Set<Int>()
            let tick: CGFloat = 1 / 15
            for _ in 0..<180 {
                let before = car.heading, position = car.position
                car.advance(car.cruise * tick, dt: tick)
                let after = car.heading
                let turn = atan2(before.dx * after.dy - before.dy * after.dx, before.dx * after.dx + before.dy * after.dy)
                XCTAssertGreaterThanOrEqual(sign * turn, -1e-8)
                XCTAssertLessThanOrEqual(abs(turn), VehicleAgent.maxYawRate * tick + 1e-8)
                XCTAssertLessThanOrEqual(hypot(car.position.x - position.x, car.position.y - position.y), car.cruise * tick + 1e-8)
                let bin = CityVehicleHeading(direction: after).angle
                let change = abs(bin - CityVehicleHeading(direction: before).angle)
                XCTAssertLessThanOrEqual(min(change, 16 - change), 1)
                bins.insert(bin)
            }
            XCTAssertEqual(bins, Set(0..<16))
        }
    }

    func testTailBeamAlwaysPointsAwayFromNoseAndNeverFloodsNeighbourLane() throws {
        for bin in 0..<16 {
            let angle = CGFloat(bin) * .pi / 8
            let direction = CGVector(dx: cos(angle), dy: sin(angle))
            var car = CityVehicle(id: "test", x: 40, y: 40, kind: .commute(CalmCityStyle.ink), voxelDirection: direction)
            for braking in [false, true] {
                car.braking = braking
                var lights: [(radius: Float, power: Float, beam: Int?)] = []
                CityVoxelVehicles.forEachLight(for: car, headlightsOn: true) { _, _, radius, power, beam in
                    lights.append((radius, power, beam))
                }
                let tail = try XCTUnwrap(lights.first { $0.beam == ((bin + 8) & 15) })
                let head = try XCTUnwrap(lights.first { $0.beam == bin })
                XCTAssertEqual(tail.radius, braking ? 1.05 : 0.75, accuracy: 0.01)
                XCTAssertEqual(tail.power, braking ? 0.58 : 0.34, accuracy: 0.01)
                XCTAssertLessThan(tail.power, head.power)
                let nose = SIMD3<Float>(Float(direction.dx), Float(direction.dy), 0)
                let beam = CityPixelLighting.beamDirections[try XCTUnwrap(tail.beam)]
                XCTAssertEqual(CityPixelLighting.beamFactor(beam, delta: -nose * 0.4, radius: tail.radius), 0)
                XCTAssertGreaterThan(CityPixelLighting.beamFactor(beam, delta: nose * 0.4, radius: tail.radius), 0.8)
                let side = SIMD3<Float>(-nose.y, nose.x, 0)
                XCTAssertEqual(CityPixelLighting.beamFactor(-beam, delta: side - nose * 2, radius: head.radius), 0)
            }
        }
    }
}
