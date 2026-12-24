import XCTest
import simd
import VoxelEngine
@testable import WorldSim

/// How the many dead of one place lie.
final class CorpseTests: XCTestCase {
    private func pose(_ a: Arena, _ i: Int) -> Int { Int(a.c.stride[i] >> 8) }
    private func apart(_ a: UInt16, _ b: UInt16) -> Int { abs(Int(Int16(bitPattern: a &- b))) }

    func testNeighboursNeverLieAlikeAndNobodyMovesOnceAtRest() {
        let a = Arena(); var all: [Int] = []
        for x in 0..<14 { for y in 0..<14 { let i = a.put(.civilian, 46 + Float(x) * 0.6, 46 + Float(y) * 0.6); a.c.home[i] = 0; all.append(i) } }
        a.step(); let before = a.rows { a.c.kind[$0] == .civilian }.count
        for (n, i) in all.enumerated() { let d = a.c.place[i] - SIMD2<Float>(50, 50), far = max(0.1, simd_length(d)); a.life.hurt(a.w.frame, a.w, i, 400, push: n % 3 == 0 ? .zero : d / far * (n % 3 == 1 ? 0.6 : 2.4), .blast) }
        for _ in 0..<150 { a.step() }
        let dead = all.filter { a.c.posture[$0] == .dead && a.life.minds[$0].doll == Store.none }; XCTAssertGreaterThan(dead.count, 100, "too few are at rest after five seconds")
        XCTAssertEqual(a.rows { a.c.kind[$0] == .civilian }.count, before, "somebody is missing")
        var pairs = 0
        for (n, i) in dead.enumerated() { for j in dead[..<n] where simd_distance(a.c.place[i], a.c.place[j]) < 1.6 { pairs += 1; XCTAssertNotEqual(pose(a, i), pose(a, j), "\(i) and \(j) lie alike") } }
        print("corpses: \(dead.count) dead, \(pairs) neighbouring pairs, \(Set(dead.map { pose(a, $0) }).count) poses, \(Set(dead.map { a.c.yaw[$0] >> 8 }).count) directions"); XCTAssertGreaterThan(pairs, 100)
        XCTAssertGreaterThan(Set(dead.map { pose(a, $0) }).count, 60)
        for how in 0..<4 { XCTAssertGreaterThan(dead.filter { CorpsePose.lies(pose(a, $0)) == how }.count, dead.count / 20, "too few lie as \(how)") }
        let was = dead.map { (a.c.stride[$0], a.c.yaw[$0]) }; a.step(20)
        for (i, w) in zip(dead, was) where a.c.posture[i] == .dead { XCTAssertEqual(a.c.stride[i], w.0); XCTAssertEqual(a.c.yaw[i], w.1) }
    }

    /// The head points where the blow went; hit from the front most fall on their backs, hit from behind on their faces.
    func testTheBlowDecidesHowABodyFalls() {
        var back = 0, front = 0, wrong = 0
        let a = Arena(), all = (0..<80).map { a.put(.civilian, 40 + Float($0 % 9) * 3, 40 + Float($0 / 9) * 3) }; a.step()
        for (n, i) in all.enumerated() { let face = a.w.frame.facing(i), push = (n % 2 == 0 ? -face : face) * 0.6, way = Life.heading(push)
            a.life.lieDown(a.w.frame, i, push); let how = CorpsePose.lies(pose(a, i)); if n % 2 == 0, how == 0 { back += 1 }; if n % 2 == 1, how == 1 { front += 1 }
            if apart(a.c.yaw[i], way) > 8200 { wrong += 1 } }
        print("corpses: \(back) of 40 on their backs, \(front) of 40 on their faces"); XCTAssertGreaterThan(back, 22); XCTAssertGreaterThan(front, 22); XCTAssertEqual(wrong, 0)
    }
}
