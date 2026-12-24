import XCTest
import simd
@testable import VoxelEngine

final class CorpsePoseTests: XCTestCase {
    /// Every piece touches down without sinking in, stays joined to its neighbour, and none is folded past what a body can do.
    func testEveryPoseRestsOnTheGroundInOnePiece() {
        for id in 0..<CorpsePose.count { let p = CorpsePose.table[id]
            for k in CorpsePose.solid.indices { XCTAssertGreaterThan(CorpsePose.lowest(k, p[k]), -0.05, "pose \(id) piece \(k) sinks in"); XCTAssertEqual(simd_determinant(p[k].turn), 1, accuracy: 1e-3) }
            // Trunk and head lie on the ground; a limb ends on it, or on the body it lies across.
            for k in 0..<3 { XCTAssertLessThan(CorpsePose.lowest(k, p[k]), 0.05, "pose \(id) piece \(k) floats") }
            for k in [5, 6, 9, 10] { XCTAssertLessThan(CorpsePose.lowest(k, p[k]), 8, "pose \(id) limb \(k) is held up in the air") }
            let c = CorpsePose.solid.map { ($0.low + $0.high) / 2 }
            for (a, b, far) in [(3, 5, 2.0), (4, 6, 2.0), (7, 9, 2.0), (8, 10, 2.0)] as [(Int, Int, Float)] { let near = p[a]([CorpsePose.solid[a].low.x, c[a].y, c[a].z]), next = p[b]([CorpsePose.solid[b].high.x, c[b].y, c[b].z])
                XCTAssertLessThan(simd_distance(near, next), far, "pose \(id): \(a) and \(b) come apart") } } }

    /// Seen from above, no two of one sort put their hands, feet and head in the same places.
    func testNoTwoPosesAreAlike() {
        func ends(_ id: Int) -> [SIMD3<Float>] { let p = CorpsePose.table[id]; return [2, 5, 6, 9, 10].map { k in let b = CorpsePose.solid[k]; return p[k]([k == 2 ? b.high.x : b.low.x, (b.low.y + b.high.y) / 2, (b.low.z + b.high.z) / 2]) } }
        var least = Float.infinity; for a in 0..<256 { for b in 0..<a where a >> 5 == b >> 5 { least = min(least, zip(ends(a), ends(b)).map { simd_distance($0, $1) }.max()!) } }
        print("closest two poses: a hand, foot or head \(least) texels apart"); XCTAssertGreaterThan(least, 1.5)
        for how in 0..<4 { XCTAssertEqual((0..<256).filter { CorpsePose.lies($0) == how }.count, 64) } }
}
