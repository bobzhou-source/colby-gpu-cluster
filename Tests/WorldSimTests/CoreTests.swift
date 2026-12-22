import XCTest
import simd
import VoxelEngine
@testable import WorldSim

final class CoreTests: XCTestCase {
    func testAHandleNeverNamesALaterBody() {
        let store = Store(capacity: 512), draw = Keyed(seed: 7)
        var held: [BodyID] = [], gone: [BodyID] = [], seen = Set<BodyID>()
        for step in 0..<20_000 {
            if held.isEmpty || (held.count < 512 && draw.unit(0, 0, UInt64(step), .spawn) < 0.52) {
                guard let id = store.spawn(.civilian, at: .zero, height: 0) else { return XCTFail("table full at \(held.count)") }
                XCTAssertTrue(seen.insert(id).inserted, "\(id) was handed out twice")
                XCTAssertNotEqual(id.generation & 255, 0)
                held.append(id)
            } else {
                let id = held.remove(at: Int(draw.bits(0, 0, UInt64(step), .turn) % UInt64(held.count)))
                store.remove(id); store.remove(id); gone.append(id)
            }
        }
        XCTAssertEqual(store.live, held.count)
        XCTAssertTrue(held.allSatisfy(store.contains))
        XCTAssertFalse(gone.contains(where: store.contains))
    }

    // MARK: A small city with everything going on

    private func world(_ box: BoxWorld, threads: Int = 1, capacity: Int = 8000) -> CrowdWorld {
        CrowdWorld(solids: box, low: BoxWorld.low, high: BoxWorld.high, streets: [[40, 23, 0], [40, 230, 0]], seed: 41, capacity: capacity, threads: threads)
    }
    private func truth(_ box: BoxWorld, _ people: Int) -> Truth {
        var t = Truth()
        t.machines = box.plots.enumerated().map { k, p in .init(id: UInt32(k), site: .busy, load: 0.5, residents: people / 40, atWork: 0, low: p.low, high: p.high) }
        return t
    }
    /// Outbreak, giant, a breached wall and a changed headcount, on a fixed timetable.
    private func eventful(_ step: Int, _ box: BoxWorld, _ base: Truth) -> SimInput {
        var input = SimInput(truth: base)
        switch step {
        case 60: input.cues = [.outbreak(at: [40, 23, 0], count: 900)]
        case 200: input.cues = [.kaiju(target: 5)]
        case 400: box.apply(.sphere(center: [100, 25.2, 0.8], radius: 1.6, char: true), to: BoxWorld.twoStoreyID)
        case 1500: input.cues = [.calm]
        case 1700: input.cues = [.outbreak(at: [158, 230, 0], count: 600), .kaiju(target: 9)]
        default: break
        }
        if step >= 900 { for k in 0..<10 { input.truth.machines[k].residents = 40 } }
        return input
    }

    func testTheSameInputGivesTheSameHistoryOnAnyNumberOfThreads() {
        func run(threads: Int) -> [UInt64] {
            let box = BoxWorld(), w = world(box, threads: threads), base = truth(box, 2400)
            return (0..<3000).map { w.step(eventful($0, box, base)); return w.stateHash }
        }
        let one = run(threads: 1)
        XCTAssertEqual(Set(one).count, 3000, "the world stood still")
        for threads in [1, 2, 4] {
            let other = run(threads: threads)
            XCTAssertNil(zip(one, other).enumerated().first { $0.element.0 != $0.element.1 }?.offset, "first differing step, \(threads) threads")
        }
    }

    func testNobodyIsEverInsideASolid() {
        let box = BoxWorld(), w = world(box), base = truth(box, 3600), c = w.store.columns
        var inside = 0, tight = 0, flights = 0
        for step in 0..<1500 {
            w.step(eventful(step, box, base))
            if step % 100 == 50 { w.impulse(at: [80, 95, 0], radius: 9, strength: 7) }
            guard step % 3 == 0 else { continue }
            for i in 0..<w.store.rows where c.flags[i].contains(.alive) {
                let p = SIMD3(c.place[i].x, c.place[i].y, c.height[i])
                if box.isSolid(p + [0, 0, 0.3]) { inside += 1 }
                if c.flags[i].contains(.airborne) || w.life.minds[i].doll != Store.none { flights += 1; continue }
                if c.flags[i].contains(.stray) { continue }
                if box.depenetrate(p + [0, 0, 0.31], radius: 0.15, height: 0.36) != nil { tight += 1 }
            }
        }
        XCTAssertEqual(inside, 0); XCTAssertEqual(tight, 0)
        XCTAssertGreaterThan(flights, 1000)
    }

    func testLookingChangesOnlyThePicture() {
        let box = BoxWorld(), other = BoxWorld(), watched = world(box), unseen = world(other), base = truth(box, 3600)
        var moved = 0
        for step in 0..<600 {
            let at = SIMD2(Float(step % 200), 20 + Float(step % 60))
            watched.focus = step % 7 == 0 ? nil : (at, at + 40)
            watched.step(eventful(step, box, base)); unseen.step(eventful(step, other, base))
            let a = watched.withCrowd { Array($0) }, b = unseen.withCrowd { Array($0) }
            XCTAssertEqual(a.count, b.count)
            for (p, q) in zip(a, b) where p != q {
                moved += 1
                XCTAssertLessThanOrEqual(max(abs(Int(p.x) - Int(q.x)), abs(Int(p.y) - Int(q.y))), 14, "drawn more than a shoulder away")
                XCTAssertEqual(p.kind, q.kind); XCTAssertEqual(p.posture, q.posture); XCTAssertEqual(p.generation, q.generation)
            }
            guard watched.stateHash == unseen.stateHash else { return XCTFail("history changed at step \(step)") }
        }
        XCTAssertGreaterThan(moved, 0, "the window did nothing")
    }

    func testFiveThousandCrossOneBridgeAndItClears() {
        let box = BoxWorld(), w = world(box), c = w.store.columns
        for x: Float in [40, 80, 119, 158] { w.addSpot([x, 175, 0]); w.addSpot([x, 205, 0]) }
        for i in 0..<5000 { let id = w.spawn(.civilian, near: [80, 50, 0], spread: 37); c.goal[Int(id!.index)] = UInt16(i % 8) }
        func count(_ where: (Float) -> Bool) -> Int { (0..<w.store.rows).reduce(0) { $0 + (`where`(c.place[$1].y) ? 1 : 0) } }
        XCTAssertEqual(w.population, 5000); XCTAssertEqual(count { $0 > 100 }, 0, "someone starts beyond the near bank")
        var least = Int.max, before = 0
        for minute in 1...25 {
            for _ in 0..<1800 { w.step(SimInput(truth: Truth())) }
            let over = count { $0 > 153 }
            print("bridge: minute \(minute), \(over) across, \(count { $0 >= 97 && $0 <= 153 }) on it")
            if minute > 2, over < 4800 { least = min(least, over - before) }; before = over
            if over == 5000 { break }
        }
        XCTAssertEqual(before, 5000); XCTAssertGreaterThan(least, 200, "fewer than 200 in some minute between the first arrivals and the last")
    }

    /// A thousand each way, there and back, through 86 units of street four wide. The limits are what the crowd managed before it
    /// walked by the shared fields: three people held up for more than half a minute, none beyond 43 s.
    func testTwoStreamsPassInANarrowStreetWithoutLocking() {
        let box = BoxWorld()
        for x: Float in [37.5, 42] { box.place(low: [x, 4, -1], high: [x + 0.5, 90, 3], material: .stone, instance: 2000) }
        let w = CrowdWorld(solids: box, low: BoxWorld.low, high: BoxWorld.high, streets: [[40, 23, 0], [40, 230, 0]], seed: 41, threads: 1), c = w.store.columns
        let ends: [SIMD3<Float>] = [[40, 2, 0], [40, 94, 0]]
        for e in ends { w.addSpot(e) }
        for i in 0..<2000 { let id = w.spawn(.civilian, near: ends[i % 2], spread: 28); c.goal[Int(id!.index)] = UInt16(1 - i % 2) }
        var mark = Array(repeating: SIMD2<Float>.zero, count: 2000), since = Array(repeating: 0, count: 2000), held = Set<Int>(), longest = 0
        for t in 1...18_000 {
            w.step(SimInput(truth: Truth()))
            for i in 0..<2000 {
                if c.flags[i].contains(.lingering) || simd_distance(c.place[i], mark[i]) > 0.5 { mark[i] = c.place[i]; since[i] = t }
                longest = max(longest, t - since[i]); if t - since[i] > 900 { held.insert(i) }
            }
        }
        print("street: \(held.count) held longer than 30 s, longest \(longest / 30) s")
        XCTAssertLessThanOrEqual(held.count, 3); XCTAssertLessThanOrEqual(longest / 30, 43)
    }

    func testEveryGigabyteIsOnePersonAndTheatreAddsNone() {
        let box = BoxWorld(), w = world(box); var input = SimInput(truth: truth(box, 2000))
        func people() -> Int { (0..<w.store.rows).reduce(0) { $0 + (w.store.columns.flags[$1].contains(.alive) && w.store.columns.home[$1] != Store.none ? 1 : 0) } }
        w.step(input); XCTAssertEqual(people(), 2000)
        input.cues = [.outbreak(at: [40, 23, 0], count: 300)]; w.step(input); input.cues = []
        for _ in 0..<300 { w.step(input) }
        XCTAssertEqual(people(), 2000); XCTAssertGreaterThan(w.population, 2000)
        input.truth.machines[3].residents = 7; input.truth.machines[4].residents = 90; w.step(input)
        XCTAssertEqual(people(), 2000 - 43 + 40)
        input.cues = [.calm]; w.step(input); XCTAssertEqual(w.population, 1997)
    }

    func testAnEditLeavesTheSameGroundAsAFreshLook() {
        let box = BoxWorld(), footing = Footing(low: BoxWorld.low, high: BoxWorld.high), streets: [SIMD3<Float>] = [[40, 23, 0], [40, 230, 0]]
        footing.bake(box, from: streets)
        func look(_ f: Footing) -> [Int32] { (0..<f.base).map { f.view.z[$0] == -.infinity ? -1 : Int32(f.view.clear[$0]) } }
        let whole = look(footing)
        // Open a solid house from street to street, then give it back.
        let plot = box.plots[0], a = SIMD3(plot.low.x + 10, plot.low.y - 1, -0.0), b = SIMD3(plot.low.x + 14, plot.high.y + 1, 3)
        box.apply(.box(low: a, high: b, char: false), to: 0)
        footing.rebake(box, low: [a.x, a.y], high: [b.x, b.y])
        let fresh = Footing(low: BoxWorld.low, high: BoxWorld.high); fresh.bake(box, from: streets)
        XCTAssertNotEqual(look(footing), whole)
        XCTAssertEqual(zip(look(footing), look(fresh)).filter { $0 != $1 }.count, 0)
        box.apply(.restore(fraction: 1), to: 0); footing.rebake(box, low: [a.x, a.y], high: [b.x, b.y])
        XCTAssertEqual(zip(look(footing), whole).filter { $0 != $1 }.count, 0)
    }

    func testTheRenderersBufferGetsTheSameCrowdAndNoGhosts() {
        let box = BoxWorld(), w = world(box, threads: 4), base = truth(box, 2000)
        // Left over from some earlier step: every row claims to be alive.
        var buffer = Array(repeating: CrowdBody(x: 1, y: 2, z: 3, generation: 77), count: w.store.capacity)
        for step in 0..<300 {
            w.step(eventful(step, box, base)); if step == 250 { var fewer = base; fewer.machines[2].residents = 5; w.step(SimInput(truth: fewer)) } }
        w.focus = ([20, 10], [70, 60])
        let count = buffer.withUnsafeMutableBufferPointer { w.writeCrowd(into: $0) }, poses = w.withCrowd { Array($0) }
        XCTAssertEqual(count, poses.count); XCTAssertEqual(buffer[..<count].filter { $0.generation != 0 }.count, w.population)
        for (b, p) in zip(buffer, poses) where b.generation != 0 || p.generation != 0 {
            guard (b.x, b.y, b.z, b.generation) == (p.x, p.y, p.z, p.generation), (b.yaw, b.phase, b.look, b.health) == (p.yaw, p.phase, p.look, p.health),
                  b.kind == p.kind.rawValue, b.posture == p.posture.rawValue else { return XCTFail("\(b) for \(p)") }
        }
        XCTAssertEqual(buffer[count].generation, 77, "wrote past the rows in use")
    }

    /// Sixty edits anywhere, each repaired locally: every cell's way back must be the one a sweep over the whole map finds.
    func testARepairedWayBackEqualsAWholeSweep() {
        let box = BoxWorld(), footing = Footing(low: BoxWorld.low, high: BoxWorld.high), draw = Keyed(seed: 3)
        footing.bake(box, from: [[40, 23, 0], [40, 230, 0]])
        var moved = 0
        for k in 0..<60 {
            let u = draw.unit(k, 0, 0, .place), v = draw.unit(k, 1, 0, .place), n = Int(draw.bits(k, 2, 0, .place) % 40), plot = box.plots[n]
            let p = SIMD3(plot.low.x + u * (plot.high.x - plot.low.x), plot.low.y + v * (plot.high.y - plot.low.y), 0.9), r = 0.6 + 3 * draw.unit(k, 3, 0, .place)
            if k % 7 == 6 { box.apply(.restore(fraction: 1), to: UInt64(n)) } else if k % 5 == 4 { box.place(low: [p.x - r, plot.low.y - 2, -1], high: [p.x + r, plot.low.y - 1, 2], material: .stone, instance: 5000 + UInt64(k)) }
            else { box.apply(.sphere(center: p, radius: r, char: false), to: UInt64(n)) }
            let e = box.dirty(since: box.revision - 1)[0]
            footing.rebake(box, low: [e.low.x, e.low.y], high: [e.high.x, e.high.y])
            let local = (0..<footing.base).map { footing.view.back[$0] }
            footing.homeward()
            let whole = (0..<footing.base).map { footing.view.back[$0] }
            if local != whole { return XCTFail("edit \(k): \(zip(local, whole).filter { $0 != $1 }.count) cells differ") }
            moved += zip(whole, whole.dropFirst()).filter { $0 != $1 }.count
        }
        XCTAssertGreaterThan(moved, 0)
        let t = ContinuousClock(), a = t.now; for k in 0..<100 { let p = box.plots[k % 40]; footing.rebake(box, low: [p.low.x + 3, p.low.y - 0.5], high: [p.low.x + 4, p.low.y + 0.5]) }
        print("line: one region taken in by the footing in \((t.now - a) / 100)")
    }

    func testWakingIsPlausibleAndRepeatable() {
        func wake(_ seconds: Double) -> (UInt64, Int) {
            let box = BoxWorld(), w = world(box), base = truth(box, 2000), c = w.store.columns
            for step in 0..<300 { w.step(eventful(step, box, base)) }
            w.wake(after: seconds, input: SimInput(truth: base))
            var bad = 0
            for i in 0..<w.store.rows where c.flags[i].contains(.alive) && c.flags[i].isDisjoint(with: [.airborne, .stray]) {
                if box.depenetrate([c.place[i].x, c.place[i].y, c.height[i] + 0.31], radius: 0.15, height: 0.36) != nil { bad += 1 }
            }
            XCTAssertEqual(bad, 0)
            return (w.stateHash, w.population)
        }
        XCTAssertEqual(wake(8).0, wake(8).0); XCTAssertEqual(wake(4000).0, wake(4000).0)
        XCTAssertEqual(wake(4000).1, 2000, "after an hour the outbreak is over and everyone is home")
    }

    func testAWarmStepAllocatesNothing() throws {
        let box = BoxWorld(), w = world(box); var input = SimInput(truth: truth(box, 3600), cues: [.outbreak(at: [40, 23, 0], count: 800), .kaiju(target: 5)])
        w.step(input); input.cues = []
        let buffer = UnsafeMutableBufferPointer<CrowdBody>.allocate(capacity: w.store.capacity); defer { buffer.deallocate() }
        for _ in 0..<900 { w.step(input); w.withCrowd { _ in } }
        let count = try Allocations.count { for _ in 0..<300 { w.step(input); w.withCrowd { _ in }; _ = w.writeCrowd(into: buffer) } }
        XCTAssertEqual(count, 0)
        XCTAssertGreaterThan(try Allocations.count { _ = [UInt8](repeating: 1, count: 4096).withUnsafeBufferPointer { $0.baseAddress.hashValue } }, 0, "the counter does not count")
    }
}

/// Counts heap allocations made by the calling thread, through the hook malloc offers to profilers.
enum Allocations {
    typealias Logger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void
    nonisolated(unsafe) static var made = 0, thread = pthread_self()

    static func count(_ body: () -> Void) throws -> Int {
        let hook = try XCTUnwrap(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger")).assumingMemoryBound(to: Logger?.self)
        let before = hook.pointee
        made = 0; thread = pthread_self()
        hook.pointee = { type, _, _, _, _, _ in if type & 2 != 0, pthread_equal(pthread_self(), Allocations.thread) != 0 { Allocations.made += 1 } }
        body()
        hook.pointee = before
        return made
    }
}
