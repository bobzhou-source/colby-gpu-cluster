import XCTest
import simd
@testable import WorldSim

final class GaitTests: XCTestCase {
    private struct Trial { var slip: Float = 0, stretch: Float = 0, steps = 0, p = SIMD2<Float>.zero, v = SIMD2<Float>.zero, standing = true, apart: Float = 0 }
    private func walk(_ seconds: Float, shove: (at: Int, by: SIMD2<Float>)? = nil, _ want: (Float) -> SIMD2<Float>) -> Trial {
        var g = Gait(), r = Trial(); g.stand(at: .zero, facing: [1, 0])
        for n in 0..<Int(seconds / Frame.dt) {
            if let shove, n == shove.at { r.v += shove.by }
            let stance = g.stance, foot = g[stance], wasWalking = g.walking
            g.step(&r.p, &r.v, want: want(Float(n) * Frame.dt), facing: [1, 0])
            if g.stance == stance, wasWalking { r.slip = max(r.slip, simd_distance(foot, g[stance])) }
            if g.stance != stance { r.steps += 1 }
            r.stretch = max(r.stretch, simd_distance(r.p, g[g.stance]))
        }
        r.standing = !g.walking; r.apart = simd_distance(g.left, g.right)
        return r
    }

    func testThePlantedFootStaysAndTheSpeedIsTheOneAskedFor() {
        for speed in [0.4, 0.8, 1.35, 2.2, 3] as [Float] {
            let r = walk(10) { _ in [speed, 0] }
            XCTAssertEqual(r.slip, 0); XCTAssertEqual(r.p.x / 10, speed, accuracy: speed * 0.12, "\(speed)")
            XCTAssertLessThan(abs(r.p.y), 0.3); XCTAssertLessThan(r.stretch, 0.85)
        }
    }

    func testAStopTakesAStepAndThenStands() {
        for speed in [0.4, 0.8, 2.2, 3] as [Float] {
            let r = walk(7) { $0 < 3 ? [speed, 0] : .zero }
            XCTAssertTrue(r.standing, "\(speed)"); XCTAssertLessThan(simd_length(r.v), 0.03); XCTAssertEqual(r.slip, 0); XCTAssertLessThan(r.apart, 0.2, "in the splits")
        }
    }

    func testAShoveCostsStepsByItsStrength() {
        let light = walk(5, shove: (30, [0, 0.5])) { _ in .zero }, hard = walk(5, shove: (30, [0, 2.5])) { _ in .zero }
        XCTAssertEqual(light.steps, 0); XCTAssertGreaterThan(hard.steps, 1)
        for r in [light, hard] { XCTAssertTrue(r.standing); XCTAssertLessThan(simd_length(r.v), 0.05); XCTAssertEqual(r.slip, 0) }
        XCTAssertLessThan(abs(light.p.y), 0.15); XCTAssertGreaterThan(hard.p.y, 0.5); XCTAssertLessThan(hard.p.y, 1.5); XCTAssertLessThan(hard.apart, 0.2)
    }

    /// A runner is away at once instead of waiting to topple: the back foot pushes off.
    func testAStartDoesNotWait() {
        var g = Gait(), p = SIMD2<Float>.zero, v = SIMD2<Float>.zero; g.stand(at: p, facing: [1, 0])
        for n in 1...30 { g.step(&p, &v, want: [2.2, 0], facing: [1, 0]); if n == 10 { XCTAssertGreaterThan(p.x, 0.15) } }
        XCTAssertGreaterThan(p.x, 1.4)
    }
}
