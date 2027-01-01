import XCTest
import simd
import VoxelEngine
@testable import WorldSim

final class CoreTests: XCTestCase {
    func testLightningUsesTopAtStrikeNotNearestStreet() throws {
        let w = world(BoxWorld())
        let p = SIMD2<Float>(40, 23)
        let id = try XCTUnwrap(w.reopen(.orc, at: SIMD3(p, 0), look: 1, health: 1))
        XCTAssertEqual(w.strikeHeight(p, ground: 0), BodyRoom(.orc).height, accuracy: 0.01)
        w.hide(id, true)
        w.obstacle(1001, at: SIMD3(p, 0), size: [36, 36, 108])
        XCTAssertEqual(w.strikeHeight(p, ground: 0), 3, accuracy: 0.01)
    }

    func testRealRiderUsesOwnRowWithoutLeavingHiding() throws {
        let w = world(BoxWorld())
        let id = try XCTUnwrap(w.reopen(.orc, at: [40, 23, 0], look: 0x04B8, health: 1))
        w.hide(id, true)
        w.aboard(id, at: [21, 33, 1], yaw: 64)
        var rows = Array(repeating: CrowdBody(), count: 8000)
        func rider() -> CrowdBody {
            _ = rows.withUnsafeMutableBufferPointer { w.writeCrowd(into: $0) }
            return rows[Int(id.index)]
        }
        let b = rider()
        XCTAssertEqual(b.kind, BodyKind.orc.rawValue)
        XCTAssertEqual(b.look, 0x04B8)
        XCTAssertEqual([b.x, b.y, b.z], [1344, 2112, 64])
        XCTAssertEqual(b.yaw, 64)
        XCTAssertTrue(try XCTUnwrap(w.being(id)).isIndoors)
        w.clearDeck()
        XCTAssertEqual(rider().generation, 0)
        w.hide(id, false)
        XCTAssertNotEqual(rider().generation, 0)
    }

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
        var inside = 0, tight = 0, flights = 0, parts = 0, stuck = 0, who: [String] = []
        func note(_ what: String, _ step: Int, _ i: Int) { if who.count < 6 { who.append("\(what) in step \(step): \(c.kind[i]) \(c.posture[i]) \(w.life.minds[i].act) doll \(w.life.minds[i].doll) flags \(c.flags[i].rawValue) at \(c.place[i]) \(c.height[i])") } }
        for step in 0..<1500 {
            w.step(eventful(step, box, base))
            if step % 100 == 50 { w.impulse(at: [80, 95, 0], radius: 9, strength: 7) }
            guard step % 3 == 0 else { continue }
            // Whoever has gone into their building is not in the world.
            for i in 0..<w.store.rows where c.flags[i].contains(.alive) && c.posture[i] != .working {
                let p = SIMD3(c.place[i].x, c.place[i].y, c.height[i])
                // A lost arm is a hand's breadth thick and lies closer to a wall than anyone can stand.
                if c.kind[i] == .limb { parts += 1; if box.isSolid(p + [0, 0, 0.04]) { stuck += 1 }; continue }
                // A giant may stand astride a wall as high as his legs clear; above that nothing may be in him.
                if [.kaiju, .golem].contains(c.kind[i]) { if box.isSolid(p + [0, 0, Life.over + 0.5]) { inside += 1; note("thighs", step, i) }; continue }
                if box.isSolid(p + [0, 0, 0.3]) { inside += 1; note("waist", step, i) }
                if c.flags[i].contains(.airborne) || w.life.minds[i].doll != Store.none { flights += 1; continue }
                if c.flags[i].contains(.stray) { continue }
                if box.depenetrate(p + [0, 0, 0.31], radius: 0.15, height: 0.36) != nil { tight += 1; note("tight", step, i) }
            }
        }
        XCTAssertEqual(inside, 0, "waists inside a solid: \(who)"); XCTAssertEqual(tight, 0, "bodies too close to one: \(who)"); XCTAssertEqual(stuck, 0, "of \(parts) lost parts in a solid")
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
        // Whoever is in their house, hiding from the horde, is not drawn.
        let c = w.store.columns, indoors = (0..<w.store.rows).filter { c.flags[$0].contains(.alive) && c.posture[$0] == .working }.count
        XCTAssertEqual(count, poses.count); XCTAssertEqual(buffer[..<count].filter { $0.generation != 0 }.count, w.population - indoors); XCTAssertLessThan(indoors, 50)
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

    /// Fields may be made before the surface is filled. Every tile then has to be labelled, not only those edited later.
    func testWaysAreKnownWhenTheGroundIsFilledLate() {
        let box = BoxWorld(), late = Fields(surface: Surface(low: [0, 0, -4], high: [200, 250, 40]))
        late.surface.rebuildAll(box); late.refresh(box, work: .max)
        let south = SIMD3<Float>(80, 92, 0), north = SIMD3<Float>(80, 158, 0)
        XCTAssertTrue(late.portals.connected(south, north, .person))
        box.place(low: [77, 120, 0], high: [83, 122, 3], material: .stone, instance: 5000); late.refresh(box, work: .max)
        XCTAssertFalse(late.portals.connected(south, north, .person)); XCTAssertTrue(late.portals.connected(south, [40, 45, 0], .person))
        let first = Surface(low: [0, 0, -4], high: [200, 250, 40]); first.rebuildAll(box); let fresh = Fields(surface: first)
        for size in SizeClass.allCases { XCTAssertEqual(late.portals.regionCount(size), fresh.portals.regionCount(size)); XCTAssertEqual(late.portals.doorCount(size), fresh.portals.doorCount(size)) }
        XCTAssertTrue(sameIslands(late, fresh))
    }
    private func sameIslands(_ a: Fields, _ b: Fields) -> Bool {
        for size in SizeClass.allCases {
            var there: [Int32: Int32] = [:], back: [Int32: Int32] = [:]
            for n in 0..<min(a.surface.nodes, b.surface.nodes) where a.surface.sheetTile[n >> 8] == b.surface.sheetTile[n >> 8] && a.surface.sheetRank[n >> 8] == b.surface.sheetRank[n >> 8] {
                let i = a.portals.island(n, size), j = b.portals.island(n, size)
                if there[i, default: j] != j || back[j, default: i] != i { return false }
                there[i] = j; back[j] = i
            }
        }
        return true
    }

    func testMovingInPieceByPieceIsTheSameCity() {
        func history(_ work: Int?, threads: Int = 1) -> (pieces: Int, hashes: [UInt64]) {
            let box = BoxWorld(), w = CrowdWorld(solids: box, low: BoxWorld.low, high: BoxWorld.high, streets: [[40, 23, 0], [40, 230, 0]], seed: 41, capacity: 8000, threads: threads)
            var input = SimInput(truth: truth(box, 2400), cues: [.outbreak(at: [40, 23, 0], count: 300)]), pieces = 0
            if let work { repeat { pieces += 1; XCTAssertEqual(w.stepCount, 0) } while !w.open(input.truth.machines, work: work); XCTAssertEqual(w.population, 2400) }
            return (pieces, (0..<120).map { _ in w.step(input); input.cues = []; return w.stateHash })
        }
        let whole = history(nil), fine = history(20_000), coarse = history(300_000), wide = history(20_000, threads: 4)
        XCTAssertGreaterThan(fine.pieces, coarse.pieces); XCTAssertGreaterThan(fine.pieces, 40)
        XCTAssertEqual(fine.hashes, whole.hashes); XCTAssertEqual(coarse.hashes, whole.hashes); XCTAssertEqual(wide.hashes, whole.hashes)
    }

    func testAWorldFromASurveyIsTheWorldThatAskedEverything() {
        let streets: [SIMD3<Float>] = [[40, 23, 0], [40, 230, 0]]
        func make(_ box: BoxWorld, _ survey: Data? = nil, _ changed: [(low: SIMD3<Float>, high: SIMD3<Float>)] = []) -> CrowdWorld {
            CrowdWorld(solids: box, low: BoxWorld.low, high: BoxWorld.high, streets: streets, seed: 41, capacity: 8000, survey: survey, changed: changed) }
        func history(_ w: CrowdWorld, _ box: BoxWorld) -> [UInt64] {
            var input = SimInput(truth: truth(box, 2400), cues: [.outbreak(at: [40, 23, 0], count: 300)])
            return (0..<240).map { _ in w.step(input); input.cues = []; return w.stateHash } }
        let old = BoxWorld(), first = make(old), file = first.survey(); XCTAssertFalse(first.recalled)
        // Nothing changed: not one question.
        final class Mute: Solids, @unchecked Sendable { let box: BoxWorld; var asked = 0; init(_ b: BoxWorld) { box = b }
            func isSolid(_ p: SIMD3<Float>) -> Bool { asked += 1; return box.isSolid(p) }
            func support(_ p: SIMD3<Float>) -> (z: Float, instance: InstanceID?) { asked += 1; return box.support(p) }
            func pick(_ point: CGPoint, camera: Camera) -> (tag: UInt32, position: SIMD3<Float>)? { nil }
            func trace(from a: SIMD3<Float>, to b: SIMD3<Float>) -> (point: SIMD3<Float>, normal: SIMD3<Float>, material: Material, instance: InstanceID)? { asked += 1; return box.trace(from: a, to: b) }
            func depenetrate(_ foot: SIMD3<Float>, radius: Float, height: Float) -> SIMD3<Float>? { asked += 1; return box.depenetrate(foot, radius: radius, height: height) }
            func water(at p: SIMD2<Float>) -> Float? { asked += 1; return box.water(at: p) }
            var revision: UInt64 { box.revision }
            func dirty(since r: UInt64) -> [(low: SIMD3<Float>, high: SIMD3<Float>)] { box.dirty(since: r) } }
        let mute = Mute(BoxWorld()), quiet = CrowdWorld(solids: mute, low: BoxWorld.low, high: BoxWorld.high, streets: streets, seed: 41, capacity: 8000, survey: file)
        XCTAssertTrue(quiet.recalled); XCTAssertEqual(mute.asked, 0)
        let again = make(old, file); XCTAssertEqual(history(again, old), history(first, old))
        print("survey: \(file.count / 1024) KB; asked everything in \(first.opening), recalled in \(again.opening)")
        // Two houses opened, a wall across a street, a second storey: the new city asked whole, and the old file with what changed.
        let new = BoxWorld(), since = new.revision
        new.apply(.sphere(center: [100, 25.2, 0.8], radius: 1.6, char: true), to: BoxWorld.twoStoreyID); new.apply(.box(low: [12, 3, 0], high: [16, 22, 3], char: false), to: 0)
        new.place(low: [38, 50, 0], high: [42, 52, 3], material: .stone, instance: 6000); new.place(low: [44, 108, 5], high: [70, 142, 6], material: .stone, instance: 6001)
        let whole = make(new), part = make(new, file, new.dirty(since: since))
        XCTAssertTrue(part.recalled); XCTAssertEqual(history(part, new), history(whole, new))
        XCTAssertNotEqual(history(make(new, file), new).last, history(make(new), new).last, "the changes made no difference")
        // Damaged, cut off, for other streets, or no survey at all: ask, and be right.
        var bent = file; bent[file.count / 2] ^= 4
        for bad in [bent, file.prefix(file.count / 3), file.prefix(20), Data(), file + [0]] { XCTAssertFalse(make(old, Data(bad)).recalled) }
        XCTAssertFalse(CrowdWorld(solids: old, low: BoxWorld.low, high: BoxWorld.high, streets: [streets[0]], seed: 41, capacity: 8000, survey: file).recalled)
        // While an edit waits the ground on file would be the old one.
        old.apply(.box(low: [12, 3, 0], high: [16, 22, 3], char: false), to: 0); XCTAssertTrue(first.survey().isEmpty)
        for _ in 0..<60 { first.step(SimInput(truth: truth(old, 2400))) }; XCTAssertFalse(first.survey().isEmpty)
    }

    /// A vanished deck must stop affecting clearance, including on the street in the next tile.
    /// A second deck stays up throughout: the two height-sensitive neighbourhoods overlap.
    func testUpperStoreysLeaveNoTraceInAReusedSurvey() throws {
        let high = SIMD2<Float>(40, 32), street = SIMD3<Float>(4, 4, 0)
        func blank() -> Footing { Footing(low: .zero, high: high, upperTiles: 2) }
        func city(_ deck: Bool) -> BoxWorld {
            let box = BoxWorld(open: true)
            box.place(low: [25, 10, 3], high: [30, 15, 4], material: .stone, instance: 6000)
            if deck { box.place(low: [10, 10, 3], high: [15, 15, 4], material: .stone, instance: 6001) }
            return box
        }
        func fresh(_ box: BoxWorld) -> Footing {
            let f = blank(); f.bake(box, from: [street])
            _ = f.extend(box, from: [[27, 12, 4], [12, 12, 4]], high: true)
            return f
        }
        // The whole footing, including the private arrays of measured distances, nearest rows and tile indices.
        func survey(_ f: Footing) -> Data {
            var writer = SurveyWriter(reserve: 0); f.save(&writer); return writer.sealed(1)
        }
        var file = survey(fresh(city(true)))
        for deck in [false, true, false] {
            let box = city(deck), want = fresh(box), got = blank()
            try file.withUnsafeBytes { bytes in
                var reader = try XCTUnwrap(SurveyReader(bytes, key: 1))
                XCTAssertTrue(got.load(&reader)); XCTAssertTrue(reader.isDone)
            }
            let cell = got.view.cellOf([12, 12])
            XCTAssertEqual(got.view.node(cell, 4) >= 0, !deck)
            got.rebake(box, low: [10, 10], high: [15, 15])
            _ = got.extend(box, from: [[12, 12, 4]], high: true)
            XCTAssertEqual(got.view.node(cell, 4) >= 0, deck)
            XCTAssertEqual(got.view.upper[2 + got.view.tilesAcross], -2, "the other deck still needs this neighbour")
            file = survey(got)
            XCTAssertEqual(file, survey(want), "deck present: \(deck)")
        }
    }

    /// The file knows an island at one height, today it is at another, higher or lower.
    func testAnIslandThatMovedSinceTheSurveyIsAsIfSurveyedToday() {
        func city(_ z: Float) -> BoxWorld { let b = BoxWorld()
            b.place(low: [44, 108, z - 1], high: [70, 142, z], material: .stone, instance: 3000); b.place(low: [50, 114, z], high: [56, 122, z + 4], material: .stone, instance: 3000); return b }
        func make(_ box: BoxWorld, _ z: Float, _ survey: Data? = nil, _ changed: [(low: SIMD3<Float>, high: SIMD3<Float>)] = []) -> CrowdWorld {
            CrowdWorld(solids: box, low: BoxWorld.low, high: BoxWorld.high, streets: [[40, 23, 0], [40, 230, 0], [46, 110, z]], seed: 41, capacity: 8000, survey: survey, changed: changed) }
        let file = make(city(6), 6).survey()
        for z: Float in [3, 8.5, 5.8] {
            let whole = make(city(z), z), part = make(city(z), z, file, [([44, 108, min(z, 6) - 1], [70, 142, max(z, 6) + 4])]); XCTAssertTrue(part.recalled, "at \(z)")
            let a = part.footing.view, b = whole.footing.view, base = whole.footing.base
            XCTAssertEqual((0..<base).filter { a.z[$0] != b.z[$0] || a.clear[$0] != b.clear[$0] || a.back[$0] != b.back[$0] }.count, 0, "at \(z)")
            var input = SimInput(truth: truth(BoxWorld(), 1200)); input.truth.machines.append(machine([44, 108, z], [70, 142, z + 10], 250))
            for step in 0..<300 { part.step(input); whole.step(input); guard part.stateHash == whole.stateHash else { return XCTFail("differs from step \(step), island at \(z)") } }
            XCTAssertGreaterThan(part.residency()[40].outside, 150, "at \(z)")
        }
    }

    /// A field that ends somewhere: the same ways as an endless one as far as it goes, none beyond, and less memory. After edits
    /// every way it still gives leads to the goal.
    func testAFieldThatEndsAgreesWithOneThatDoesNot() {
        let box = BoxWorld(), surface = Surface(low: [0, 0, -4], high: [200, 250, 40]); surface.rebuildAll(box)
        let f = Fields(surface: surface), bare = f.bytes, at = SIMD3<Float>(40, 45, 0)
        let short = f.goal([at], crowded: false, measured: false, reach: 60); f.prepare(short, .person); f.refresh(box, work: .max); let small = f.bytes - bare
        let long = f.goal([at], crowded: false, measured: false); f.prepare(long, .person); f.refresh(box, work: .max); let large = f.bytes - bare - small
        func places(_ check: (SIMD3<Float>, Float) -> Void) {
            for n in stride(from: 0, to: surface.nodes, by: 7) where surface.floor[n] != Surface.nothing && surface.fits(n, .person) {
                let p = surface.position(of: n, size: .person); if let d = f.distance(from: p, goal: long, size: .person) { check(p, d) }
            }
        }
        var near = 0, far = 0
        places { p, d in
            if d < 58 { near += 1; XCTAssertEqual(f.heading(from: p, goal: short, size: .person), f.heading(from: p, goal: long, size: .person)); XCTAssertEqual(f.distance(from: p, goal: short, size: .person), d) }
            if d > 63 { far += 1; XCTAssertNil(f.heading(from: p, goal: short, size: .person)) }
        }
        XCTAssertGreaterThan(near, 500); XCTAssertGreaterThan(far, 2000); XCTAssertLessThan(small * 3, large)
        print("fields: \(small / 1024) KB with an end at 60, \(large / 1024) KB without")
        // Shut the street beside the goal, open a house, give both back.
        for edit in 0..<4 {
            switch edit {
            case 0: box.place(low: [38, 50, 0], high: [42, 52, 3], material: .stone, instance: 6000)
            case 1: box.apply(.box(low: [12, 24, 0], high: [16, 44, 3], char: false), to: 5)
            case 2: box.apply(.box(low: [38, 50, 0], high: [42, 52, 3], char: false), to: 6000)
            default: box.apply(.restore(fraction: 1), to: 5) }
            repeat { f.refresh(box, work: 5000) } while !f.isSettled || box.revision != surface.revision
            var agree = 0
            places { p, d in
                guard let mine = f.distance(from: p, goal: short, size: .person) else { return }
                XCTAssertGreaterThanOrEqual(mine, d - 0.01, "a way shorter than the shortest after edit \(edit)"); if mine <= d + 0.01 { agree += 1 }
            }
            XCTAssertGreaterThan(agree, 400, "after edit \(edit)")
        }
    }

    // MARK: The day

    /// Everyone by machine, and those outside who stand in a solid or on nothing.
    private func census(_ w: CrowdWorld, _ box: BoxWorld) -> (homes: [Int: Int], outside: Int, bad: Int) {
        let c = w.store.columns; var homes: [Int: Int] = [:], bad = 0, outside = 0
        for i in 0..<w.store.rows where c.flags[i].contains(.alive) {
            homes[Int(c.home[i]), default: 0] += 1; if c.posture[i] == .working { continue }
            let p = SIMD3(c.place[i].x, c.place[i].y, c.height[i]); outside += 1
            if c.flags[i].isDisjoint(with: [.airborne, .stray]), box.isSolid(p + [0, 0, 0.35]) || abs(box.support(p + [0, 0, 0.35]).z - p.z) > 0.36 { bad += 1 }
        }
        return (homes, outside, bad)
    }
    private func machine(_ low: SIMD3<Float>, _ high: SIMD3<Float>, _ people: Int, atWork: Int = 0) -> Truth.Machine { .init(id: 1, site: .busy, load: 0.5, residents: people, atWork: atWork, low: low, high: high) }
    /// The fullest 8 x 8 units, and how much of the town has somebody in the same or the next 16 x 16.
    private func spread(_ w: CrowdWorld) -> (most: Int, alive: Double) {
        let c = w.store.columns, v = w.footing.view; var small: [SIMD2<Int32>: Int] = [:], large = Set<SIMD2<Int32>>(), streets: [SIMD2<Int32>: Int] = [:]
        for i in 0..<w.store.rows where c.flags[i].contains(.alive) && c.posture[i] != .working { small[simd_int(c.place[i] / 8), default: 0] += 1; large.insert(simd_int(c.place[i] / 16)) }
        for n in 0..<v.base where v.z[n] > -.infinity { streets[simd_int(v.center(n) / 16), default: 0] += 1 }
        let walked = streets.filter { $0.value >= 64 }.keys      // Sixteen square units of ground or more.
        let near = walked.filter { t in (-1...1).contains { y in (-1...1).contains { x in large.contains(t &+ [Int32(x), Int32(y)]) } } }
        return (small.values.max() ?? 0, Double(near.count) / Double(walked.count))
    }

    func testTheCityIsAliveEverywhereAndCrowdedNowhere() {
        let box = BoxWorld(), w = world(box, capacity: 12_000), c = w.store.columns; var input = SimInput(truth: truth(box, 9000))
        for k in input.truth.machines.indices { input.truth.machines[k].atWork = k % 4 == 0 ? 60 : 20 }
        w.step(input)
        let doors = (0..<w.spotCount).filter { w.spots[$0].home >= 0 }.map { w.spots[$0].at }
        let atDoors = (0..<w.store.rows).filter { i in c.flags[i].contains(.alive) && c.posture[i] != .working && doors.contains { simd_distance($0, [c.place[i].x, c.place[i].y, c.height[i]]) < 2 } }.count
        XCTAssertLessThan(atDoors, 180, "people start at the doors")
        for step in 1...3600 {
            w.step(input); guard step % 300 == 0 else { continue }
            let (most, alive) = spread(w), r = w.residency()
            // About one to a unit where people meet or cross the one bridge; never a crush.
            XCTAssertLessThanOrEqual(most, 80, "too many in 8 x 8 after \(step / 30) s"); XCTAssertGreaterThanOrEqual(alive, 0.7)
            XCTAssertEqual(r.reduce(0) { $0 + $1.outside + $1.inside }, 9000)
            if step == 900 || step == 3600 { print("day after \(step / 30) s: at most \(most) in 8 x 8, \(Int(alive * 100))% of the town alive, \(r.reduce(0) { $0 + $1.outside }) outside, \(r.reduce(0) { $0 + $1.waiting }) without room, \(atDoors) began at a door") }
        }
        XCTAssertEqual(census(w, box).bad, 0)
    }

    func testExactlyAsManyAreAtWorkAsTheMachineSays() {
        let box = BoxWorld(), w = world(box); var input = SimInput(truth: truth(box, 2000)), faces: [Int: Set<Int>] = [:]
        for k in input.truth.machines.indices { input.truth.machines[k].atWork = k % 50 }
        let c = w.store.columns
        for _ in 0..<5400 {
            w.step(input); let r = w.residency()
            for (k, m) in input.truth.machines.enumerated() where r[k].inside != m.atWork { return XCTFail("machine \(k): \(r[k].inside) inside for \(m.atWork)") }
            for i in 0..<w.store.rows where c.posture[i] == .working { faces[Int(c.home[i]), default: []].insert(i) }
        }
        let relieved = faces.reduce(0) { $0 + $1.value.count - input.truth.machines[$1.key].atWork }
        print("shifts: \(relieved) people relieved somebody at work within three minutes")
        XCTAssertGreaterThan(relieved, 20, "always the same people at work")
        w.withCrowd { XCTAssertEqual($0.filter { $0.generation != 0 }.count, 2000 - input.truth.machines.reduce(0) { $0 + $1.atWork }) }
        input.truth.machines[7].atWork = 40; input.truth.machines[35].atWork = 0
        for _ in 0..<5400 { w.step(input) }
        XCTAssertEqual(w.residency()[7].inside, 40); XCTAssertEqual(w.residency()[7].residents, 50); XCTAssertEqual(w.residency()[35].inside, 0)
    }

    func testIslandersStayOnTheirIslandAndWhoeverHasNoRoomStaysIn() {
        // One far below the city, known from a point on it; one nobody mentioned, high over the bay.
        let box = BoxWorld()
        box.place(low: [206, 60, -17.5], high: [234, 92, -16.75], material: .stone, instance: 3000)
        box.place(low: [210, 64, -16.75], high: [230, 80, -10], material: .stone, instance: 3000)
        box.place(low: [44, 108, 5], high: [70, 142, 6], material: .stone, instance: 3001)
        let w = CrowdWorld(solids: box, low: BoxWorld.low, high: [240, 250], streets: [[40, 23, 0], [40, 230, 0], [207, 61, -16.75]], seed: 41, capacity: 8000), c = w.store.columns
        var input = SimInput(truth: truth(box, 1200))
        input.truth.machines += [machine([206, 60, -16.75], [234, 92, -5], 1400, atWork: 100), machine([44, 108, 6], [70, 142, 20], 300)]
        w.step(input)
        func check(_ when: String) {
            let (homes, _, bad) = census(w, box), r = w.residency()
            for (k, m) in input.truth.machines.enumerated() { XCTAssertEqual(homes[k, default: 0], m.residents, "machine \(k) \(when)") }
            XCTAssertEqual(bad, 0, when); XCTAssertGreaterThan(r[40].outside, 200, when); XCTAssertGreaterThan(r[41].outside, 200, when)
            XCTAssertEqual(r[40].inside, 100 + r[40].waiting, when); XCTAssertGreaterThan(r[40].waiting, 0, "there cannot be room for all \(when)")
            for i in 0..<w.store.rows where c.flags[i].contains(.alive) && c.home[i] >= 40 && c.home[i] < 42 && c.posture[i] != .working {
                // On its ground, or on the roof of the house that stands there (Revision 11c).
                let home = Int(c.home[i]), p = SIMD3(c.place[i].x, c.place[i].y, c.height[i]), isUp = home == 40 && w.staff[40].door >= 0 && c.goal[i] == RoofView.goal(40)
                    && w.isOnRoof(i) && p.x > 210 && p.x < 230 && p.y > 64 && p.y < 80 && abs(p.z + 10) < 0.4
                XCTAssertTrue(isUp || abs(p.z - (home == 40 ? -16.75 : 6)) < 0.4, "left the island \(when)")
            }
            print("islands \(when): \(r[40]) \(r[41])")
        }
        check("at first")
        let was = (0..<w.store.rows).map { c.place[$0] }
        for _ in 0..<900 { w.step(input) }
        check("after half a minute")
        for home: UInt16 in [40, 41] {
            XCTAssertGreaterThan((0..<was.count).filter { c.home[$0] == home && c.posture[$0] != .working && simd_distance(was[$0], c.place[$0]) > 2 }.count, 40, "nobody walks on island \(home)")
        }
        w.wake(after: 4000, input: input); check("after an hour away")
    }

    /// Two islands a few steps apart at almost the same height: what is near may be out of reach.
    func testNobodyIsSentToTheNextIsland() {
        let box = BoxWorld()
        box.place(low: [44, 106, 5], high: [58, 144, 6], material: .stone, instance: 3000); box.place(low: [61, 106, 5.2], high: [75, 144, 6.2], material: .stone, instance: 3001)
        let w = CrowdWorld(solids: box, low: BoxWorld.low, high: BoxWorld.high, streets: [[40, 23, 0], [40, 230, 0], [46, 108, 6], [63, 108, 6.2]], seed: 41, capacity: 8000), c = w.store.columns
        var input = SimInput(truth: truth(box, 1200)); input.truth.machines += [machine([44, 106, 6], [58, 144, 16], 260), machine([61, 106, 6.2], [75, 144, 16], 260)]
        var lost = 0, still = Array(repeating: 0, count: 8000), was = Array(repeating: SIMD2<Float>.zero, count: 8000), longest = 0
        for step in 0..<2700 {
            w.step(input)
            for i in 0..<w.store.rows where c.home[i] == 40 || c.home[i] == 41 {
                guard c.posture[i] != .working, !c.flags[i].contains(.lingering), Int(c.goal[i]) < w.spotCount else { still[i] = 0; was[i] = c.place[i]; continue }
                if (c.home[i] == 40) != (w.spots[Int(c.goal[i])].at.x < 59.5) { lost += 1 }
                if simd_distance(c.place[i], was[i]) > 0.5 { still[i] = 0; was[i] = c.place[i] } else { still[i] += 1; longest = max(longest, still[i]) }
            }
            _ = step
        }
        print("decks: longest hold-up \(longest / 30) s")
        XCTAssertEqual(lost, 0, "sent where there is no way")
        // By design people wait up to 24 s in a jam before they choose another place. Held up is what the street test calls it too.
        XCTAssertLessThan(longest, 900, "held up for \(longest / 30) s")
        XCTAssertGreaterThan(w.residency()[40].outside, 100); XCTAssertGreaterThan(w.residency()[41].outside, 100)
    }

    func testAPlotBuiltInOnAllSidesStillHasItsPeople() {
        let box = BoxWorld(), w = world(box); var input = SimInput(truth: Truth())
        input.truth.machines = [machine([12, 8, 0], [30, 17, 0], 300)]       // Inside the solid house on plot 0.
        XCTAssertTrue(box.isSolid([21, 12, 1])); w.step(input)
        let (homes, outside, bad) = census(w, box); XCTAssertEqual(homes[0], 300); XCTAssertEqual(outside, 300); XCTAssertEqual(bad, 0)
    }

    func testPeopleGoDownWithTheirIsland() {
        let box = BoxWorld(); func deck(_ z: Float) { box.place(low: [44, 108, z - 1], high: [70, 142, z], material: .stone, instance: 3000) }
        deck(6)
        let w = world(box), c = w.store.columns; var input = SimInput(truth: Truth()); input.truth.machines = [machine([44, 108, 6], [70, 142, 16], 300, atWork: 20)]
        for _ in 0..<60 { w.step(input) }
        box.apply(.box(low: [44, 108, 5], high: [70, 142, 6], char: false), to: 3000); deck(3)
        input.truth.machines = [machine([44, 108, 3], [70, 142, 13], 320, atWork: 20)]
        for _ in 0..<900 { w.step(input) }
        let (homes, outside, bad) = census(w, box); XCTAssertEqual(homes[0], 320); XCTAssertEqual(outside, 300); XCTAssertEqual(bad, 0)
        XCTAssertEqual((0..<w.store.rows).filter { c.flags[$0].contains(.alive) && c.posture[$0] != .working && abs(c.height[$0] - 3) > 0.4 }.count, 0, "someone stayed behind")
        XCTAssertGreaterThan((0..<w.spotCount).filter { w.spots[$0].room > 0 }.count, 0)
    }

    func testAPlaceThatWasBuriedOpensAgain() throws {
        let box = BoxWorld(), w = world(box), input = SimInput(truth: truth(box, 1200)); w.step(input)
        let s = try XCTUnwrap((0..<w.spotCount).first { w.spots[$0].home < 0 && w.spots[$0].room > 0 }), at = w.spots[s].at, low = at - SIMD3(20, 20, 1), high = at + SIMD3(20, 20, 30)
        box.place(low: low, high: high, material: .stone, instance: 4000); for _ in 0..<60 { w.step(input) }; XCTAssertEqual(w.spots[s].room, 0)
        box.apply(.box(low: low, high: high, char: false), to: 4000); for _ in 0..<60 { w.step(input) }; XCTAssertGreaterThan(w.spots[s].room, 0, "closed for good")
    }

    /// Half a minute later the living are further along their way. The dead are not.
    func testTheFallenStayWhereTheyLieWhileNobodyLooks() {
        let box = BoxWorld(), w = world(box), input = SimInput(truth: truth(box, 1200)), c = w.store.columns; for _ in 0..<60 { w.step(input) }
        let hit = (0..<w.store.rows).filter { c.flags[$0].contains(.alive) && c.posture[$0] == .walking && c.goal[$0] != Store.none && !RoofView.isUp(c.goal[$0]) }.prefix(20); XCTAssertEqual(hit.count, 20)
        for i in hit { w.life.hurt(w.frame, w, i, 255, push: .zero, .bullet) }; for _ in 0..<60 { w.step(input) }
        let lying = hit.filter { c.posture[$0] == .dead }, was = lying.map { c.place[$0] }; XCTAssertGreaterThan(lying.count, 10); w.wake(after: 30, input: input)
        for (i, p) in zip(lying, was) { XCTAssertLessThan(simd_distance(c.place[i], p), 0.3, "\(c.posture[i]) slid along the street") }
    }

    func testWakingIsPlausibleAndRepeatable() {
        func wake(_ seconds: Double) -> (UInt64, Int) {
            let box = BoxWorld(), w = world(box), base = truth(box, 2000), c = w.store.columns
            for step in 0..<300 { w.step(eventful(step, box, base)) }
            w.wake(after: seconds, input: SimInput(truth: base))
            var bad = 0
            for i in 0..<w.store.rows where c.flags[i].contains(.alive) && c.flags[i].isDisjoint(with: [.airborne, .stray]) {
                if c.kind[i] == .limb { if box.isSolid([c.place[i].x, c.place[i].y, c.height[i] + 0.04]) { bad += 1 }; continue }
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
    nonisolated(unsafe) static var made = 0, thread = pthread_self(), depth: Int32 = 0
    /// Who asked for the first one.
    nonisolated(unsafe) static let stack = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: 24)

    static func count(_ body: () -> Void) throws -> Int {
        let hook = try XCTUnwrap(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger")).assumingMemoryBound(to: Logger?.self)
        let before = hook.pointee
        made = 0; thread = pthread_self()
        hook.pointee = { type, _, _, _, _, _ in if type & 2 != 0, pthread_equal(pthread_self(), Allocations.thread) != 0 { Allocations.made += 1; if Allocations.made == 1 { Allocations.depth = backtrace(Allocations.stack, 24) } } }
        body()
        hook.pointee = before
        if made > 0, let names = backtrace_symbols(stack, depth) { print("line: \(made) allocations, the first by"); for k in 0..<Int(depth) { print("line: ", names[k].map { String(cString: $0) } ?? "?") }; free(names) }
        return made
    }
}
