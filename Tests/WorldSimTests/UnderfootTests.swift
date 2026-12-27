import XCTest
import simd
import VoxelEngine
@testable import WorldSim

/// Over the fallen and over each other, on nothing but their own feet.
final class UnderfootTests: XCTestCase {
    private func send(_ a: Arena, _ i: Int, _ way: SIMD2<Float>) { a.c.flags[i].insert(.ordered); a.c.wish[i] = SIMD2(Int16(way.x * 4096), Int16(way.y * 4096)); if a.c.posture[i] != .down, a.c.posture[i] != .rising { a.c.posture[i] = .walking } }
    private func lay(_ a: Arena, _ x: Float, _ y: Float) -> Int { let j = a.put(.civilian, x, y); a.life.fell(a.w.frame, a.w, j, push: .zero); return j }

    private struct Watch { var slip: Float = 0, jump: Float = 0, highest: Float = 0, adrift = 0, aloft = 0 }
    /// Steps once and looks at the feet of `who`: against what each stands on, not against the ground.
    private func watch(_ a: Arena, _ who: [Int], _ w: inout Watch) {
        let c = a.c, was = who.map { c.gait[$0] }, h = who.map { c.height[$0] }; a.step()
        for (k, i) in who.enumerated() where c.posture[i] != .dead { let g = c.gait[i], b = was[k], s = Int(g.stance)
            w.jump = max(w.jump, abs(c.height[i] - h[k])); w.highest = max(w.highest, g.raise)
            if c.posture[i] == .walking, g.walking, b.walking, g.stance == b.stance, g.on[s] == b.on[s] { let ride = g.on[s] >= 0 ? g.was(g.stance) - b.was(g.stance) : .zero; w.slip = max(w.slip, simd_distance(g[g.stance] - b[g.stance], ride)) }
            if g.raise > 0.15 { w.aloft += 1; if g.z.max() < g.raise - 0.12 { w.adrift += 1 } } }
    }

    func testSomebodyWalksOverTheFallen() {
        let a = Arena(), c = a.c, i = a.put(.civilian, 50, 50); a.w.frame.turn(i, [1, 0], 1)
        for k in 0..<6 { _ = lay(a, 51.5 + Float(k) * 0.55, 50 + Float(k % 3 - 1) * 0.15) }
        a.step(40); var w = Watch(), trod = 0
        for _ in 0..<260 { send(a, i, [0.8, 0]); watch(a, [i], &w); let g = c.gait[i], s = Int(g.stance)
            guard g.walking, g.on[s] >= 0, g.t > 0.2 else { continue }; trod += 1
            // The sole is on the body as it is drawn, neither in it nor over it.
            XCTAssertEqual(g.z[s], a.w.frame.top(Int(g.on[s]), g[g.stance], climbing: false), accuracy: 0.03) }
        XCTAssertGreaterThan(trod, 10); XCTAssertGreaterThan(w.highest, 0.12); XCTAssertLessThan(w.slip, 0.002); XCTAssertLessThan(w.jump, 0.065)
        XCTAssertGreaterThan(c.place[i].x, 55); XCTAssertEqual(c.height[i], 0, accuracy: 0.001)
    }

    private func press(threads: Int = 1, steps: Int, _ each: (Arena, [Int]) -> Void) -> Arena {
        let a = Arena(threads: threads, capacity: 2000) { $0.place(low: [60, 40, -1], high: [61, 60, 4], material: .stone, instance: 1) }
        let z = (0..<160).map { a.put(.zombie, 57.5 - Float($0 / 10) * 0.35, 49 + Float($0 % 10) * 0.35) }
        for _ in 0..<steps { for i in z where a.c.posture[i] != .dead { send(a, i, [0.75, 0]) }; each(a, z) }
        return a
    }

    /// The living hold up only whoever is higher than they are: down from body to body, everybody ends on the ground, whatever the heap.
    /// A foot that comes down as the other body rises may close a ring; the next look at what is beneath opens it.
    func testNobodyHoldsHimselfUp() { var ringed: [Int: Int] = [:], longest = 0
        _ = press(steps: 420) { a, z in a.step(); let c = a.c
            func beneath(_ i: Int) -> Int? { let g = c.gait[i]; return g.raise <= 0.15 ? nil : (g.walking ? [Int(g.on[Int(g.stance)])] : [Int(g.on.x), Int(g.on.y)]).filter { $0 >= 0 }.min { c.height[$0] < c.height[$1] } }
            for i in z { var j = beneath(i), n = 0; while let k = j, k != i, n < 40 { j = beneath(k); n += 1 }
                ringed[i] = j == i ? ringed[i, default: 0] + 1 : 0; longest = max(longest, ringed[i]!) } }
        print("RINGS longest \(longest) steps"); XCTAssertLessThan(longest, 4, "held up by himself")
    }

    func testAStuckHordeClimbsOverItself() {
        var w = Watch(); let a = press(steps: 420) { watch($0, $1, &w) }, heap = a.rows { a.c.gait[$0].raise > 0.2 }
        // Those of them who stand clear of each other, so that nobody is left beneath.
        let up = heap.reduce(into: [Int]()) { kept, i in if kept.allSatisfy({ simd_distance(a.c.place[$0], a.c.place[i]) > 0.8 }) { kept.append(i) } }
        XCTAssertGreaterThan(heap.count, 5); XCTAssertGreaterThan(w.highest, 0.4); XCTAssertLessThan(w.jump, 0.065)
        XCTAssertLessThan(Double(w.adrift), 0.01 * Double(w.aloft)); XCTAssertLessThan(w.slip, 0.12)
        // Gone from under them, everybody is down again within two seconds.
        for i in up { a.c.wish[i] = .zero }
        for i in a.rows({ a.c.kind[$0] == .zombie && !up.contains($0) }) { a.c.place[i] = [20 + Float(i % 40) * 0.5, 20 + Float(i / 40)]; a.c.wish[i] = .zero }
        a.step(60); for i in up where a.c.flags[i].contains(.alive) { XCTAssertLessThan(a.c.height[i], 0.05 + a.w.frame.rest(i, base: 0) + a.c.gait[i].z.max()) }
        for i in up { XCTAssertLessThan(a.c.height[i], 0.3) }
    }

    func testWhoDiesUpThereComesDown() {
        let a = press(steps: 420) { a, _ in a.step() }, up = a.rows { a.c.gait[$0].raise > 0.2 }; XCTAssertFalse(up.isEmpty)
        for i in up { a.life.fell(a.w.frame, a.w, i, push: .zero) }
        for i in a.rows({ a.c.kind[$0] == .zombie && a.c.posture[$0] != .dead }) { a.c.place[i] = [20 + Float(i % 40) * 0.5, 20 + Float(i / 40)]; a.c.wish[i] = .zero }
        a.step(120)
        // Each on somebody below him or on the ground; there, now and then, against one who came down beside him later.
        let off = up.filter { a.c.flags[$0].contains(.alive) && abs(a.c.height[$0] - a.w.frame.rest($0, base: 0)) > 0.05 }
        print("CORPSES \(up.count) came down, \(off.count) lie against another"); XCTAssertLessThanOrEqual(off.count, up.count / 20)
        for i in off { XCTAssertEqual(a.c.height[i], 0, accuracy: 0.001); XCTAssertLessThan(a.w.frame.rest(i, base: 0), 0.2) }
    }

    func testTheSameOnAnyNumberOfThreads() {
        func heights(_ n: Int) -> [Float] { let a = press(threads: n, steps: 300) { a, _ in a.step() }; return a.rows { _ in true }.flatMap { [a.c.place[$0].x, a.c.height[$0]] } }
        let one = heights(1); XCTAssertEqual(one, heights(4)); XCTAssertEqual(one, heights(2)); XCTAssertGreaterThan(one.max()!, 0.3)
    }
}
