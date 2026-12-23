import VoxelEngine
@testable import WorldSim
import XCTest
import simd

/// The test city joins the pieces its holes leave. It must answer as the city that keeps every piece does.
final class BoxWorldTests: XCTestCase {
    func testJoinedPiecesAnswerAsTheLoosePiecesDo() {
        let joined = BoxWorld(), loose = BoxWorld(joins: false, bucket: 4)
        var seed: UInt64 = 77
        func unit() -> Float { seed = Keyed.mix(seed &+ 0x9E37_79B9_7F4A_7C15); return Keyed.unit(seed) }
        func cut(_ e: Edit, _ id: InstanceID) { joined.apply(e, to: id); loose.apply(e, to: id) }
        // The south wall of three houses, one of them with two storeys.
        let walls = [0, 7, 12].map { (id: InstanceID($0), low: joined.plots[$0].low) }
        func near(_ w: SIMD3<Float>) -> SIMD3<Float> { [w.x + 1 + unit() * 7, w.y - 0.6 + unit() * 1.6, unit() * 1.8] }
        func same(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Bool { simd_distance(a, b) < 1e-4 }

        func compare(_ stage: String) {
            var solid = 0, support = 0, trace = 0, matter = 0, free = 0, moved = 0, pushed = 0, full = 0
            for (_, low) in walls { for _ in 0..<4000 {
                let p = near(low), q = near(low)
                if joined.isSolid(p) { full += 1 }
                if joined.isSolid(p) != loose.isSolid(p) { solid += 1 }
                let s = joined.support(p), t = loose.support(p); if s.z != t.z || s.instance != t.instance { support += 1 }
                switch (joined.trace(from: p, to: q), loose.trace(from: p, to: q)) {
                case (nil, nil): break
                case let (a?, b?): if !same(a.point, b.point) { trace += 1 } else if a.material != b.material || a.instance != b.instance || !same(a.normal, b.normal) { matter += 1 }
                default: trace += 1
                }
                let r = 0.1 + unit() * 0.3, h = 2 * r + unit() * 0.4
                switch (joined.depenetrate(p, radius: r, height: h), loose.depenetrate(p, radius: r, height: h)) {
                case (nil, nil): break
                case let (a?, b?): pushed += 1; if !same(a, b) { moved += 1 }
                default: free += 1
                }
            } }
            print("BOXES \(stage): \(joined.boxes.count) joined, \(loose.boxes.count) loose; of 12000: \(full) solid; differ: solid \(solid), support \(support), trace \(trace), surface \(matter), free \(free); pushed elsewhere \(moved) of \(pushed)")
            XCTAssertGreaterThan(full, 500, stage); XCTAssertEqual(solid, 0, stage); XCTAssertEqual(support, 0, stage); XCTAssertEqual(trace, 0, stage); XCTAssertEqual(matter, 0, stage); XCTAssertEqual(free, 0, stage)
        }

        compare("whole")
        for _ in 0..<40 { for (id, low) in walls {
            let along = 1.5 + unit() * 5, deep = 0.1 + unit() * 0.2, up = 0.15 + unit() * 0.9
            cut(.sphere(center: low * [1, 1, 0] + [along, deep, up], radius: 0.24, char: false), id)
        } }
        compare("shot at")
        XCTAssertLessThan(joined.boxes.count * 2, loose.boxes.count)
        for (id, low) in walls { cut(.box(low: low + [2, -0.1, 0.1], high: low + [3, 0.6, 1], char: false), id) }
        compare("broken into")
        for (id, _) in walls { cut(.restore(fraction: 0.5), id) }
        compare("half mended")
        for (id, _) in walls { cut(.restore(fraction: 1), id) }
        compare("mended")
    }
}
