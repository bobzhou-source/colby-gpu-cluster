import Metal
import simd
import XCTest
@testable import VoxelEngine

final class BakeTests: XCTestCase {
    private struct Dice { var s: UInt64; mutating func next(_ n: Int) -> Int { s = s &* 6364136223846793005 &+ 1442695040888963407; return Int(s >> 33) % n } }
    private func box(_ x: Int, _ y: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int, _ c: UInt32, _ m: Material = .stone, normal: SIMD3<Float>? = nil, emission: UInt8 = 0, group: UInt16 = 0) -> Box {
        Box(low: SIMD3(Float(x), Float(y), Float(z)), high: SIMD3(Float(x + w), Float(y + d), Float(z + h)), normal: normal, color: c, material: m, emission: emission, emissionGroup: group) }
    /// A small building: floors, window panes with one-voxel bars, a mast, and trim painted over walls; partly below and left of its own origin.
    private func house(_ seed: UInt64 = 1, size: Int = 60) -> [Box] { var d = Dice(s: seed), b = [box(-20, -12, -5, size, size, 90, 0x8090A0)]
        for i in 0..<60 { let y = d.next(size - 8) - 12, z = d.next(80), glow = UInt8(d.next(2) * 200)
            b.append(box(size - 21, y, z, 1, 6, 8, UInt32(d.next(0xFFFFFF)), .glass, emission: glow, group: UInt16(i))); b.append(box(size - 20, y + 2, z, 1, 1, 8, 0x202020, .metal)) }
        for _ in 0..<20 { b.append(box(d.next(40) - 20, d.next(40) - 12, 85, 4, 5, d.next(12) + 1, UInt32(d.next(0xFFFFFF)), .foliage, normal: SIMD3(Float(d.next(9)) - 4, Float(d.next(9)) - 4, 5))) }
        b.append(box(0, 0, 85, 2, 2, 40, 0xFF0000, .metal)); return b }
    /// Few bricks alike, so it needs much room.
    private func rubble(_ seed: UInt64) -> [Box] { var d = Dice(s: seed); return (0..<2200).map { _ in box(d.next(110), d.next(110), d.next(110), 5, 4, 3, UInt32(d.next(0xFFFFFF))) } }
    private func slabs(_ b: [Box]) -> [Slab] { b.compactMap(Slab.init) }
    private func blocks(_ b: [Box]) -> [Block] { let s = slabs(b); return Bricks.build(s, Frame3(s)) }
    private func pool(_ bake: BakeFile? = nil, cache: URL? = nil, megabytes: Int = 16) throws -> BrickPool {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        return try XCTUnwrap(BrickPool(device: device, bake: bake, cache: cache, megabytes: megabytes)) }
    private func scratch() throws -> URL { let u = FileManager.default.temporaryDirectory.appendingPathComponent("bake-\(UUID().uuidString)"); try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: u) }; return u }
    private func until(_ what: String, _ seconds: Double = 20, _ test: () -> Bool) { let end = Date(timeIntervalSinceNow: seconds); while !test() { if Date() > end { XCTFail("timed out: \(what)"); return }; usleep(500) } }

    /// What the tracer would read for a voxel, following Layout.h word by word.
    private func seen(_ p: BrickPool, _ record: Int, _ v: SIMD3<Int>) -> Paint {
        let m = p.models.contents().assumingMemoryBound(to: ModelRecord.self)[record], c = v &- SIMD3(Int(m.origin.x), Int(m.origin.y), Int(m.origin.z)), d = SIMD3(Int(m.dims.x), Int(m.dims.y), Int(m.dims.z))
        guard c.x >= 0, c.y >= 0, c.z >= 0, c.x >> 3 < d.x, c.y >> 3 < d.y, c.z >> 3 < d.z else { return 0 }
        let id = p.grid.contents().assumingMemoryBound(to: UInt32.self)[Int(m.dims.w) + ((c.z >> 3) * d.y + c.y >> 3) * d.x + c.x >> 3]; if id == 0 { return 0 }
        let b = p.bricks.contents().assumingMemoryBound(to: UInt32.self) + (id == 1 ? 34 : Int(id &- 2 &+ m.base.x) * 34), word = (c.z & 7) * 2 + (c.y & 7) >> 2, bit = UInt32(1) << UInt32((c.y & 3) * 8 + (c.x & 7))
        let attrs = p.attrs.contents().assumingMemoryBound(to: Paint.self), indices = p.indices.contents().assumingMemoryBound(to: UInt16.self)
        guard b[word] & bit != 0 else { return 0 }; guard b[16 + word] & bit != 0 else { return attrs[Int(m.base.y)] }
        var rank = 0; if b[33] & 1 == 0 { for i in 0..<word { rank += b[16 + i].nonzeroBitCount }; rank += (b[16 + word] & (bit - 1)).nonzeroBitCount }
        if b[33] & 2 != 0 { return attrs[Int(b[32]) + rank] }
        return m.base.w != 0 ? attrs[Int(m.base.y) + Int(indices[Int(m.base.z) + Int(b[32]) + rank])] : attrs[Int(m.base.y) + Int(b[32]) + rank] }
    private func assertShows(_ p: BrickPool, _ number: Int, _ expected: Block, file: StaticString = #filePath, line: UInt = #line) {
        let r = p.resolve(number, expected.level); XCTAssertEqual(r.level, expected.level, file: file, line: line); var wrong = 0
        let o = expected.origin, s = expected.dims &* 8
        for z in 0..<s.z { for y in 0..<s.y { for x in 0..<s.x { let v = o &+ SIMD3(x, y, z); if seen(p, r.record, v) != expected.paint(v) { wrong += 1 } } } }
        XCTAssertEqual(wrong, 0, "voxels differ at level \(expected.level)", file: file, line: line) }
    /// Ask for a level as a view would, frame after frame, until it is there.
    private func bring(_ p: BrickPool, _ number: Int, _ level: Int, _ frame: inout Int) { let end = Date(timeIntervalSinceNow: 20)
        while p.resolve(number, level).level != level { if Date() > end { XCTFail("level \(level) never arrived"); return }; frame += 1; p.keep(shown: [], wanted: [(number, level)], frame: frame); usleep(500) } }

    // MARK: Boxes to bricks

    func testBoxesBecomeTheSameVoxelsAtFullDetail() {
        let boxes = house(), s = slabs(boxes), b = blocks(boxes)[0], f = Frame3(s)
        var solidity = 0, colour = 0
        for z in f.low.z - 2..<f.high.z + 2 { for y in stride(from: f.low.y - 2, to: f.high.y + 2, by: 7) { for x in f.low.x - 2..<f.high.x + 2 {
            let q = SIMD3<Int16>(Int16(x), Int16(y), Int16(z)), want = s.last { all($0.low .<= q) && all($0.high .> q) }?.paint ?? 0, got = b.paint(SIMD3(x, y, z))
            // paint is kept only where a face is open; solidity always
            if (got != 0) != (want != 0) { solidity += 1 }; if got != 0, got != Paints.neutral, got != want { colour += 1 } } } }
        XCTAssertEqual(solidity, 0); XCTAssertEqual(colour, 0)
        XCTAssertNotEqual(b.paint(SIMD3(39, 0, 10)), Paints.neutral, "an outer wall keeps its paint") }

    func testEveryLevelSurvivesPackingAndThePool() throws {
        let boxes = house(), all = blocks(boxes)
        for b in all { XCTAssertEqual(Packed(b).block(), b, "level \(b.level)"); XCTAssertEqual(b.dims, Frame3(slabs(boxes)).dims(b.level)); XCTAssertTrue(b.grid.contains { $0 != 0 }) }
        let p = try pool(), n = try XCTUnwrap(p.define("house", boxes)); var frame = 0
        for b in all.reversed() { settled(p, n, b, &frame) } }

    func testCoarserLevelsAverageWhatCanBeSeen() {
        // red and blue cells alternate on the surface; the inside is green and must not leak out
        var b = [box(0, 0, 0, 32, 32, 32, 0x00FF00)]
        for y in 0..<32 { for x in 0..<32 { b.append(box(x, y, 31, 1, 1, 1, (x + y) % 2 == 0 ? 0xFF0000 : 0x0000FF)) } }
        XCTAssertEqual(blocks(b)[1].paint(SIMD3(5, 5, 15)) & 0xFFFFFF, 0x800080) }

    func testThinBarsStayVisibleInCoarserLevels() {
        let glass = box(0, 0, 0, 64, 32, 32, 0xFFFFFF, .glass), bars = (0..<8).map { box(64, $0 * 4, 0, 1, 1, 32, 0x000000, .metal) }, plain = blocks([glass]), barred = blocks([glass] + bars)
        for level in 1...2 { let x = (64 >> level) - 1, row = { (b: [Block]) in (0..<32 >> level).map { b[level].paint(SIMD3(x, $0, 2)) & 255 } }
            XCTAssertTrue(row(plain).allSatisfy { $0 == 255 }); XCTAssertLessThan(row(barred).min()!, 230, "level \(level)") } }

    func testAModelThinnerThanACellIsStillSomewhereAtEveryLevel() { for b in blocks([box(3, 3, 0, 2, 2, 30, 0xFF0000)]) { XCTAssertTrue(b.grid.contains { $0 != 0 }, "level \(b.level)") } }

    func testLaterBoxesWinOnCoincidentFaces() {
        let wall = box(0, 0, 0, 16, 16, 16, 0x111111), trim = box(15, 0, 4, 1, 16, 2, 0xEEEEEE), top = SIMD3(15, 3, 4)
        XCTAssertEqual(blocks([wall, trim])[0].paint(top) & 0xFFFFFF, 0xEEEEEE); XCTAssertEqual(blocks([trim, wall])[0].paint(top) & 0xFFFFFF, 0x111111) }

    func testHandSetNormalsSurvive() {
        let n = simd_normalize(SIMD3<Float>(0.3, -0.5, 0.8)), all = blocks([box(0, 0, 0, 32, 32, 32, 0x808080, normal: n)])
        for b in all { let code = UInt32(truncatingIfNeeded: b.paint(SIMD3(0, 0, 0)) >> 32) & 0xFFFF; XCTAssertNotEqual(code, 0xFFFF); XCTAssertGreaterThan(simd_dot(Paints.decode(code), n), 0.999, "level \(b.level)") }
        XCTAssertEqual(blocks([box(0, 0, 0, 8, 8, 8, 1)])[0].paint(.zero) >> 32 & 0xFFFF, 0xFFFF, "no normal means the face that was hit") }

    func testNoNormalLooksLikeAnEmptyVoxel() { for x in -3...3 { for y in -3...3 { let v = SIMD3(Float(x) * 1e-4, Float(y) * 1e-4, -1)
        let p = Paints.pack(box(0, 0, 0, 1, 1, 1, 0, .matte, normal: v)); XCTAssertNotEqual(p >> 32, 0); XCTAssertLessThan(Paints.decode(UInt32(truncatingIfNeeded: p >> 32) & 0xFFFF).z, -0.98) } } }

    func testGlowKeepsTheGroupThatShinesMost() {
        let b = blocks([box(0, 0, 0, 32, 32, 32, 0x808080), box(31, 0, 0, 1, 32, 32, 0xFFFFFF, .glass, emission: 80, group: 7), box(31, 0, 0, 1, 1, 32, 0xFFFFFF, .glass, emission: 200, group: 9)])[1]
        XCTAssertEqual(b.paint(SIMD3(15, 8, 8)) >> 56, 7); XCTAssertEqual(b.paint(SIMD3(15, 0, 8)) >> 56, 9) }

    /// Until a model is built its stand-in is on screen: lit windows must not go out, and one diode must not light a tower.
    func testTheStandInNeitherLosesNorInventsWindowLight() {
        func light(_ b: Block) -> Float { var sum: Float = 0; let d = b.dims &* 8; for z in 0..<d.z { for y in 0..<d.y { for x in 0..<d.x { sum += Float(b.paint(b.origin &+ SIMD3(x, y, z)) >> 48 & 255) } } }; return sum }
        func rough(_ b: [Box]) -> Float { let s = slabs(b); return light(Bricks.rough(s, Frame3(s))) }
        let wall = box(0, 0, 0, 128, 128, 256, 0x303840); var lit = [wall]
        for floor in 0..<8 { for bay in 0..<4 { lit.append(box(127, bay * 32 + 4, floor * 32 + 6, 1, 24, 20, 0xFFD9A0, .glass, emission: 200)); lit.append(box(128, bay * 32 + 15, floor * 32 + 6, 1, 2, 20, 0x202020, .metal)) } }
        let whole = light(blocks(lit)[5]), share = rough(lit) / whole; XCTAssertGreaterThan(whole, 0); XCTAssertGreaterThan(share, 0.4); XCTAssertLessThan(share, 1.6)
        XCTAssertEqual(rough([wall]), 0); XCTAssertLessThan(rough([wall, box(127, 40, 40, 1, 2, 2, 0xFF0000, .glass, emission: 255)]), 3) }

    func testEqualBricksAreStoredOnce() { let b = blocks([box(0, 0, 0, 512, 8, 8, 0x445566)])[0]; XCTAssertEqual(b.grid.count, 64); XCTAssertEqual(b.count, 3, "two ends and a middle") }

    func testManyColoursFallBackToWholePaint() throws {
        var b: [Box] = []; for i in 0..<70_000 { b.append(box(i % 300, i / 300, 0, 1, 1, 1, UInt32(i + 1))) }
        let s = slabs(b), f = Frame3(s), block = Block(Level(s, origin: f.origin, dims: f.dims(0)), origin: f.origin, level: 0); XCTAssertTrue(block.wide); XCTAssertEqual(Packed(block).block(), block)
        let p = try pool(megabytes: 32), n = try XCTUnwrap(p.define("wide", b)); var frame = 0; bring(p, n, 0, &frame); let r = p.resolve(n, 0).record
        for i in stride(from: 0, to: 70_000, by: 997) { XCTAssertEqual(seen(p, r, SIMD3(i % 300, i / 300, 0)) & 0xFFFFFF, UInt64(i + 1)) } }

    // MARK: The file

    func testTheFileGivesBackEveryModelAndSharesEqualOnes() throws {
        let url = try scratch().appendingPathComponent("city.bricks"), a = house(1), b = house(2)
        let r = try BakeFile.write([("a", a), ("twin", a), ("b", b)], to: url); XCTAssertEqual(r.models, 2); XCTAssertEqual(r.built, 2)
        let f = try XCTUnwrap(BakeFile(url)); XCTAssertEqual(f.content(of: "a"), f.content(of: "twin")); XCTAssertNil(f.content(of: "c"))
        for (name, boxes) in [("a", a), ("b", b)] { let m = try XCTUnwrap(f.model(try XCTUnwrap(f.content(of: name)))); XCTAssertEqual(m.levels.map { $0.block() }, blocks(boxes)); XCTAssertEqual(m.slabs.slabs(), slabs(boxes)) }
        let p = try pool(f), one = try XCTUnwrap(p.define("a", nil)), two = try XCTUnwrap(p.define("twin", nil)); XCTAssertNotEqual(one, two); XCTAssertEqual(p.resolve(one, 5).record, p.resolve(two, 5).record, "equal models share bricks")
        XCTAssertNil(p.define("c", nil)) }

    func testOnlyAChangedModelBakesAgain() throws {
        let dir = try scratch(), old = dir.appendingPathComponent("1"), new = dir.appendingPathComponent("2"); _ = try BakeFile.write([("a", house(1)), ("b", house(2))], to: old)
        let r = try BakeFile.write([("a", house(1)), ("b", house(3))], to: new, previous: BakeFile(old)); XCTAssertEqual(r.built, 1)
        let f = try XCTUnwrap(BakeFile(new)); XCTAssertEqual(f.model(f.content(of: "a")!)?.levels[0].block(), blocks(house(1))[0]); XCTAssertEqual(f.model(f.content(of: "b")!)?.levels[0].block(), blocks(house(3))[0]) }

    func testAnotherVersionOrACutFileIsNotOpened() throws {
        let url = try scratch().appendingPathComponent("f"); _ = try BakeFile.write([("a", house())], to: url); let good = try Data(contentsOf: url)
        func opens(_ d: Data) throws -> Bool { let u = try scratch().appendingPathComponent("x"); try d.write(to: u); return BakeFile(u) != nil }
        XCTAssertTrue(try opens(good))
        for at in [0, 8, 12, 24, 40, 70, 100] { var d = good; d[at] ^= 1; XCTAssertFalse(try opens(d), "byte \(at)") }
        for n in [0, 20, 63, 200, good.count - 1] { XCTAssertFalse(try opens(good.prefix(n)), "\(n) bytes") }
        XCTAssertNil(BakeFile(url.appendingPathExtension("missing"))) }

    func testDamagedBricksAreBuiltAgainFromBoxes() throws {
        let boxes = house(), url = try scratch().appendingPathComponent("f"); _ = try BakeFile.write([("a", boxes)], to: url); let good = try Data(contentsOf: url), want = blocks(boxes), m = BakeFile(url)!.model(BakeFile(url)!.content(of: "a")!)!
        func offset(_ p: Packed) -> Int { if case .file(_, let o, let n, _) = p.source { return o + n / 2 }; return 0 }
        func open(_ hurt: [Int]) throws -> BrickPool { var d = good; for o in hurt { d[o] ^= 0x55 }; let u = try scratch().appendingPathComponent("x"); try d.write(to: u); return try pool(XCTUnwrap(BakeFile(u))) }
        var frame = 0
        for level in [0, 5] { let p = try open([offset(m.levels[level])]), n = try XCTUnwrap(p.define("a", nil)); bring(p, n, 0, &frame); assertShows(p, n, want[0])
            until("true coarse level") { let r = p.resolve(n, 5).record; return self.seen(p, r, SIMD3(0, 0, 0)) == want[5].paint(SIMD3(0, 0, 0)) }; assertShows(p, n, want[5]) }
        // slabs gone too: boxes in hand still win, and without any the coarser bricks stay
        let hurt = [offset(m.levels[0]), offset(m.levels[5]), offset(m.slabs)], p = try open(hurt), n = try XCTUnwrap(p.define("a", boxes)); bring(p, n, 0, &frame); assertShows(p, n, want[0])
        XCTAssertNil(try open(hurt).define("a", nil))
        let q = try open([offset(m.levels[0]), offset(m.slabs)]), k = try XCTUnwrap(q.define("a", nil)); bring(q, k, 1, &frame)
        for _ in 0..<20 { frame += 1; q.keep(shown: [], wanted: [(k, 0)], frame: frame); usleep(1000) }; XCTAssertEqual(q.resolve(k, 0).level, 1); XCTAssertTrue(q.hasGivenUp(k, 0)); XCTAssertFalse(q.hasGivenUp(k, 1)) }

    func testAModelBuiltWhileRunningIsKeptForTheNextLaunch() throws {
        let dir = try scratch(), boxes = house(5); var frame = 0
        let first = try pool(cache: dir); bring(first, try XCTUnwrap(first.define("new", boxes)), 0, &frame)
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil); XCTAssertEqual(files.count, 1)
        XCTAssertEqual(BakeFile(files[0])?.model(ContentHash(slabs(boxes)))?.levels[0].block(), blocks(boxes)[0]) }

    // MARK: The pool

    func testANewModelStandsAtOnceAndAReplacedOneNeverShowsTheOld() throws {
        let p = try pool(), n = try XCTUnwrap(p.define("a", house(1))); let r = p.resolve(n, 0); XCTAssertNotEqual(r.record, 0); XCTAssertEqual(r.level, 5)
        XCTAssertEqual(p.bounds(n).low, SIMD3(-20, -12, -5)); var frame = 0
        let v = p.version; XCTAssertEqual(p.define("a", house(2)), n); XCTAssertNotEqual(p.version, v); bring(p, n, 0, &frame); assertShows(p, n, blocks(house(2))[0])
        XCTAssertEqual(p.models.contents().assumingMemoryBound(to: ModelRecord.self)[0].dims.x, 0) }

    func testEvictionKeepsTheCapTheLastParentAndWhatIsOnScreen() throws {
        let p = try pool(megabytes: 2); var numbers: [Int] = []; for i in 0..<24 { numbers.append(try XCTUnwrap(p.define("m\(i)", house(UInt64(i + 1), size: 90)))) }
        var frame = 0; bring(p, numbers[0], 0, &frame); let kept = p.resolve(numbers[0], 0).record
        for round in 0..<3 { for n in numbers.dropFirst() { let end = Date(timeIntervalSinceNow: 30)
            repeat { frame += 1; p.keep(shown: [(numbers[0], 0)], wanted: [(numbers[0], 0), (n, round % 2)], frame: frame); usleep(300)
                for m in numbers { XCTAssertNotEqual(p.resolve(m, 5).record, 0, "a model lost its last parent") } } while p.resolve(n, round % 2).level != round % 2 && Date() < end 
            XCTAssertEqual(p.resolve(n, round % 2).level, round % 2, "never arrived") } }
        XCTAssertGreaterThan(p.evicted, 0); XCTAssertEqual(p.resolve(numbers[0], 0).record, kept); assertShows(p, numbers[0], blocks(house(1, size: 90))[0])
        for m in numbers { XCTAssertEqual(p.resolve(m, 5).level, 5) } }

    /// A plan that `fill` accepts must load completely, and one it refuses must not: whichever buffer is the tight one.
    func testFillForetellsWhatThePoolCanHold() throws {
        let dir = try scratch(), url = dir.appendingPathComponent("f"), hollow = (0..<6).map { i in ("frame\(i)", [box(0, 0, 0, 1, 1, 1, UInt32(i)), box(200, 200, 290 + i, 1, 1, 1, 9)]) }, dense = (0..<6).map { ("rubble\($0)", self.rubble(UInt64($0 + 1))) }
        _ = try BakeFile.write(hollow + dense, to: url)
        for list in [hollow, dense] { var held = 0, refused = 0
            for count in 1...6 { let p = try pool(BakeFile(url), megabytes: 2), ns = try list.prefix(count).map { try XCTUnwrap(p.define($0.0, nil)) }, share = p.fill(Dictionary(uniqueKeysWithValues: ns.map { ($0, 0) })); var frame = 0
                let end = Date(timeIntervalSinceNow: share <= 1 ? 30 : 0.3); repeat { frame += 1; p.keep(shown: [], wanted: ns.map { ($0, 0) }, frame: frame); usleep(500) } while ns.contains { p.resolve($0, 0).level != 0 } && Date() < end
                let all = ns.allSatisfy { p.resolve($0, 0).level == 0 }; if share <= 0.9 { XCTAssertTrue(all, "\(list[0].0) x\(count), \(share)"); held += 1 }; if share > 1 { XCTAssertFalse(all, "\(list[0].0) x\(count), \(share)"); refused += 1 } }
            XCTAssertGreaterThan(held, 0, list[0].0); XCTAssertGreaterThan(refused, 0, list[0].0) } }

    /// A hollow giant that lacks grid must not keep out models that need little of it.
    func testOneModelWithoutRoomDoesNotBlockTheOthers() throws {
        let p = try pool(megabytes: 1), huge = try XCTUnwrap(p.define("huge", [box(0, 0, 0, 1, 1, 1, 1), box(210, 210, 300, 1, 1, 1, 2)])), hold = try XCTUnwrap(p.define("hold", [box(0, 0, 0, 1, 1, 1, 3), box(200, 200, 150, 1, 1, 1, 4)])), other = try XCTUnwrap(p.define("other", house(4))); var frame = 0
        bring(p, hold, 0, &frame)
        until("the other model") { frame += 1; p.keep(shown: [(hold, 0)], wanted: [(huge, 0), (other, 0)], frame: frame); return p.resolve(other, 0).level == 0 }
        XCTAssertEqual(p.resolve(hold, 0).level, 0); XCTAssertNotEqual(p.resolve(huge, 0).level, 0)
        until("the next coarser level in its place") { frame += 1; p.keep(shown: [(hold, 0), (other, 0)], wanted: [(huge, 0)], frame: frame); return p.resolve(huge, 0).level == 1 && p.hasGivenUp(huge, 0) } }

    /// A picture waits for what is late and not for what cannot come.
    func testOnlyALevelThatCannotComeCountsAsGivenUp() throws {
        let p = try pool(megabytes: 1), slow = try XCTUnwrap(p.define("slow", rubble(7))); var frame = 0
        while p.misses[0].order == nil { frame += 1; p.keep(shown: [], wanted: [(slow, 0)], frame: frame); let given = p.hasGivenUp(slow, 0); if p.misses[0].order == nil { XCTAssertFalse(given, "still being built") }; usleep(500) }
        bring(p, slow, 0, &frame); XCTAssertEqual(p.stalled, 0)
        let huge = try XCTUnwrap(p.define("huge", [box(0, 0, 0, 1, 1, 1, 1), box(600, 600, 600, 1, 1, 1, 2)]))
        until("no room") { frame += 1; p.keep(shown: [], wanted: [(huge, 0)], frame: frame); return p.hasGivenUp(huge, 0) }; XCTAssertFalse(p.hasGivenUp(huge, 5)); XCTAssertFalse(p.hasGivenUp(slow, 0)) }

    func testLargeModelsOnScreenAreBuiltBeforeSmallAndUnseenOnes() throws {
        let p = try pool(megabytes: 64); var small: [Int] = []; for i in 0..<40 { small.append(try XCTUnwrap(p.define("small\(i)", rubble(UInt64(i + 1))))) }
        let seen = try XCTUnwrap(p.define("seen", rubble(99))), tower = try XCTUnwrap(p.define("tower", house(3, size: 180))); p.keep(shown: [(seen, 5), (tower, 5)], wanted: [], frame: 1)
        until("all built") { p.misses.allSatisfy { $0.order != nil } }; func place(_ n: String) -> Int { p.misses.first { $0.name == n }!.order! }
        XCTAssertEqual(p.misses.count, 42); XCTAssertLessThan(place("tower"), 20); XCTAssertLessThan(place("seen"), 20) }

    func testOnlyModelsTheStoreLacksAreNamed() throws {
        let dir = try scratch(), url = dir.appendingPathComponent("f"), cache = dir.appendingPathComponent("cache"); _ = try BakeFile.write([("a", house(1)), ("b", house(2))], to: url); let store = try XCTUnwrap(BakeFile(url))
        let list = [("a", house(1)), ("b", house(3)), ("elsewhere", house(2))].map { m in BoxList.Entry(name: m.0, count: m.1.count) { m.1 } }; XCTAssertEqual(store.missing(list), ["b"], "content decides, not names")
        for run in 0..<2 { let p = try pool(store, cache: cache); for m in list { _ = p.define(m.name, m.boxes()) }; XCTAssertEqual(p.misses.map(\.name), ["b"])
            if run == 0 { until("built") { p.misses[0].order != nil } } else { XCTAssertNil(p.misses[0].order, "the cache had it, yet the store still lacks it") } } }

    /// A coarser level that came because there was no room must not hold the room the wanted one needs, once that would fit.
    func testAStandInMakesRoomForTheLevelItStandsFor() throws {
        let p = try pool(megabytes: 1), a = try XCTUnwrap(p.define("a", rubble(1))), b = try XCTUnwrap(p.define("b", rubble(2))); var frame = 0; bring(p, a, 0, &frame)
        until("a level between, for good") { frame += 1; let r = p.resolve(b, 0).level; p.keep(shown: [(a, 0), (b, r)], wanted: [(b, 0)], frame: frame); return (1..<5).contains(r) && p.hasGivenUp(b, 0) }
        for _ in 0..<40 { frame += 1; let r = p.resolve(b, 0).level; p.keep(shown: [(a, 0), (b, r)], wanted: [(b, 0)], frame: frame); usleep(500); XCTAssertTrue(p.hasGivenUp(b, 0), "a stays, so nothing better can come") }
        bring(p, b, 0, &frame) }

    func testBricksOfARecentFrameAreNotReused() throws {
        let p = try pool(megabytes: 1), a = try XCTUnwrap(p.define("a", rubble(1))), b = try XCTUnwrap(p.define("b", rubble(2))); var frame = 0; bring(p, a, 0, &frame)
        p.keep(shown: [(a, 0)], wanted: [], frame: 1000)
        for f in 1000...1003 { p.keep(shown: [], wanted: [(b, 0)], frame: f); usleep(20_000); XCTAssertEqual(p.evicted, 0, "evicted at frame \(f)"); if f > 1000 { XCTAssertFalse(p.hasGivenUp(b, 0), "room comes as soon as a has rested") } }
        XCTAssertNotEqual(p.resolve(b, 0).level, 0, "the pool must be too small for both"); frame = 1003; bring(p, b, 0, &frame); XCTAssertGreaterThan(p.evicted, 0) }

    func testSleepLetsGoAndEverythingComesBack() throws {
        let boxes = house(), p = try pool(), n = try XCTUnwrap(p.define("a", boxes)); var frame = 0; bring(p, n, 0, &frame)
        let e = p.edit(n, .sphere(centre: SIMD3(39, 10, 40), radius: 12, char: false)); let before = p.residentBytes; p.sleep(); XCTAssertLessThan(p.residentBytes, before)
        XCTAssertNotEqual(p.resolve(n, 5).record, 0); bring(p, n, 0, &frame); assertShows(p, n, blocks(boxes)[0])
        XCTAssertFalse(p.isSolid(e.number, SIMD3(38, 10, 40))); bring(p, e.number, 0, &frame); XCTAssertEqual(seen(p, p.resolve(e.number, 0).record, SIMD3(38, 10, 40)), 0) }

    // MARK: Damage

    /// The same damage made the slow way: cut the whole model, then build every level from it.
    private func rebuilt(_ boxes: [Box], _ cuts: [Cut]) -> [Block] { let s = slabs(boxes), f = Frame3(s); var l = Level(s, origin: f.origin, dims: f.dims(0)), painted = [Bool](repeating: false, count: l.ref.count), out: [Block] = []
        for c in cuts { c.apply(&l, f.origin, painted: &painted) }
        for k in 0..<6 { out.append(Block(l, origin: f.origin &>> SIMD3(repeating: k), level: k)); if k < 5 { l = l.halved() } }; return out }
    private func settled(_ p: BrickPool, _ n: Int, _ want: Block, _ frame: inout Int) { bring(p, n, want.level, &frame); let v = want.origin, s = want.dims &* 8
        until("level \(want.level)") { let r = p.resolve(n, want.level); for z in 0..<s.z { for y in 0..<s.y { for x in 0..<s.x { let q = v &+ SIMD3(x, y, z); if self.seen(p, r.record, q) != want.paint(q) { return false } } } }; return true } }

    func testDamageEqualsRebuildingTheCutModelAtEveryLevel() throws {
        let boxes = house(4), p = try pool(), n = try XCTUnwrap(p.define("a", boxes)); var frame = 0; bring(p, n, 0, &frame)
        let edits: [LocalEdit] = [.sphere(centre: SIMD3(38, 12, 40), radius: 13.5, char: true), .box(centre: SIMD3(10, 10, 80), half: SIMD3(20, 5, 9), yaw: 0.6, char: false), .sphere(centre: SIMD3(38, 20, 44), radius: 8, char: true)]
        var now = n, cuts: [Cut] = []
        for e in edits { let r = p.edit(now, e); if now != n { p.release(now) }; now = r.number; cuts.append(Cut(e)!); XCTAssertTrue(all(r.low .< r.high)) }
        for b in rebuilt(boxes, cuts) { settled(p, now, b, &frame) }
        for (i, b) in blocks(boxes).enumerated() { bring(p, n, i, &frame); assertShows(p, n, b) } }

    func testOnlyTouchedBricksAreCopied() {
        let boxes = house(), s = slabs(boxes), f = Frame3(s), cut = Cut(.sphere(centre: SIMD3(39, 10, 40), radius: 10, char: false))!; var patches: [Int32: Patch] = [:]
        Damage.carve(s, f, [], [cut], cut.reach, &patches); let whole = blocks(boxes)[0]; XCTAssertFalse(patches.isEmpty); XCTAssertLessThan(patches.count, whole.grid.count / 4)
        for (cell, q) in patches { XCTAssertNotEqual(q, whole.patch(Int(cell))) } }

    func testRestoreReturnsTheOriginalLowestFirst() throws {
        let boxes = house(), p = try pool(), n = try XCTUnwrap(p.define("a", boxes)); var frame = 0; bring(p, n, 0, &frame)
        let hurt = p.edit(n, .sphere(centre: SIMD3(39, 10, 40), radius: 12, char: true)), low = SIMD3(38, 10, 31), high = SIMD3(38, 10, 49)
        XCTAssertFalse(p.isSolid(hurt.number, low)); XCTAssertFalse(p.isSolid(hurt.number, high)); XCTAssertTrue(p.isSolid(n, low), "other instances are untouched")
        let half = p.edit(hurt.number, .restore(fraction: 0.5)); XCTAssertTrue(p.isSolid(half.number, low)); XCTAssertFalse(p.isSolid(half.number, high))
        let done = p.edit(half.number, .restore(fraction: 1)); XCTAssertTrue(p.isSolid(done.number, high))
        for number in [hurt.number, half.number] { p.release(number) }
        for (k, b) in blocks(boxes).enumerated() { settled(p, n, b, &frame); XCTAssertEqual(p.resolve(done.number, k).record, p.resolve(n, k).record, "the very same bricks"); assertShows(p, done.number, b) }
        p.release(done.number); assertShows(p, n, blocks(boxes)[0]) }

    func testDamageBeforeTheModelIsBuiltStillShows() throws {
        let boxes = house(9), p = try pool(), n = try XCTUnwrap(p.define("a", boxes)), e = LocalEdit.sphere(centre: SIMD3(39, 10, 40), radius: 12, char: true), r = p.edit(n, e); var frame = 0
        XCTAssertFalse(p.isSolid(r.number, SIMD3(38, 10, 40))); for b in rebuilt(boxes, [Cut(e)!]) { settled(p, r.number, b, &frame) } }

    func testSolidityIsExactWhateverTheViewHolds() throws {
        let dir = try scratch(), url = dir.appendingPathComponent("f"), boxes = house(); _ = try BakeFile.write([("a", boxes)], to: url)
        let p = try pool(BakeFile(url)), n = try XCTUnwrap(p.define("a", nil)), pane = SIMD3(1, 1, 124), beside = SIMD3(3, 1, 124); _ = p.isSolid(n, pane)
        until("exact answers") { p.isSolid(n, pane) && !p.isSolid(n, beside) }; XCTAssertEqual(p.resolve(n, 0).level, 5); let b = blocks(boxes)[0]; var wrong = 0
        for z in stride(from: -6, to: 126, by: 3) { for y in -13..<50 { for x in stride(from: -21, to: 42, by: 5) { if p.isSolid(n, SIMD3(x, y, z)) != (b.paint(SIMD3(x, y, z)) != 0) { wrong += 1 } } } }; XCTAssertEqual(wrong, 0) }

    func testBoxListsReadBackWhatWasWritten() throws { let u = try scratch().appendingPathComponent("m.boxes"), h = house(); try BoxList.write([("a", h), ("b", [])], to: u); let r = try XCTUnwrap(BoxList.read(u)); XCTAssertEqual(r.map(\.name), ["a", "b"]); XCTAssertEqual(r[0].boxes, h) }
}
