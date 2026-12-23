import XCTest
import simd
import VoxelEngine
import WorldSim
@testable import ColbyGPUCluster

final class FightMarksTests: XCTestCase {
    private func bursts(_ marks: inout FightMarks, _ events: [SimEvent], _ rows: inout [CrowdBody]) -> [Burst] { rows.withUnsafeMutableBufferPointer { marks.bursts(events, $0, $0.count) } }
    private func body(_ kind: BodyKind, _ posture: Posture = .standing, blood: UInt16 = 0, x: Float = 0) -> CrowdBody { .init(x: Int16(x * 64), kind: kind.rawValue, posture: posture.rawValue, generation: 4, flags: blood << 8) }
    private func id(_ row: UInt32) -> BodyID { .init(index: row, generation: 0x104) }

    /// For drawing the figures somewhere else.
    func testFigures() throws { guard let out = ProcessInfo.processInfo.environment["CGC_FIGURES"] else { throw XCTSkip("for looking") }
        var all: [String: [[Float]]] = [:], cuts: [String: [Float]] = [:]; for case let .define(id, boxes) in CityWardrobe.shared.models { all["\(id)"] = boxes.map { [$0.low.x, $0.low.y, $0.low.z, $0.high.x, $0.high.y, $0.high.z, Float($0.color >> 16), Float($0.color >> 8 & 255), Float($0.color & 255)] } }
        for c in CityWardrobe.shared.costumes { for (id, j) in c.joints { cuts["\(id)"] = [j.x, j.y, j.z] } }
        try JSONSerialization.data(withJSONObject: ["boxes": all, "cuts": cuts]).write(to: URL(fileURLWithPath: out)) }
    func testOnlyTheLivingBleedAndTheSickBleedBlack() { var marks = FightMarks(), rows = [body(.civilian), body(.zombie), body(.car), body(.golem)]
        let hits = (0..<4).map { SimEvent.wound(id($0), at: .zero, along: [1, 0, 0], force: 1, cause: .bullet) }
        let seen = bursts(&marks, hits, &rows); XCTAssertEqual(seen.map(\.kind), [.spray, .spray]); XCTAssertEqual(seen.map(\.dark), [false, true]) }

    /// No blood without a fight: whoever just lies down leaves none.
    func testAFallLeavesAPoolOnlyUnderTheWounded() { var marks = FightMarks(), rows = [body(.civilian, .down), body(.civilian, .down, blood: 9)]
        XCTAssertTrue(bursts(&marks, [.fell(id(0))], &rows).isEmpty); XCTAssertEqual(bursts(&marks, [.fell(id(1))], &rows).map(\.kind), [.pool])
        XCTAssertTrue(bursts(&marks, [.fell(.init(index: 1, generation: 5))], &rows).isEmpty, "somebody else has the row now") }

    func testACrawlerSmearsItsWayAndNobodyElseDoes() { var marks = FightMarks(), smears = 0, length: Float = 0
        for step in 0..<60 { let x = Float(step) * 0.05; var rows = [body(.zombie, .crawling, blood: 8, x: x), body(.zombie, .crawling, x: x), body(.zombie, .walking, blood: 2, x: x)]
            for b in bursts(&marks, [], &rows) { XCTAssertEqual(b.kind, .smear); XCTAssertTrue(b.dark); smears += 1; length += simd_length(b.along) } }
        XCTAssertGreaterThan(smears, 8); XCTAssertLessThan(smears, 20); XCTAssertEqual(length, 2.95, accuracy: 0.25) }

    /// Each mouthful bleeds once, and whoever takes the row afterwards starts clean.
    func testABodyBleedsWhenMoreOfItIsEaten() { var marks = FightMarks(), rows = [body(.civilian, .dead)]
        func pools(_ eaten: UInt16, _ generation: UInt8 = 4) -> Int { rows[0].flags = eaten << 12; rows[0].generation = generation; return bursts(&marks, [], &rows).filter { $0.kind == .pool }.count }
        XCTAssertEqual([0, 1, 1, 4, 4, 7, 7].map { pools($0) }, [0, 1, 0, 1, 0, 1, 0]); XCTAssertEqual(pools(0, 5), 0); XCTAssertEqual(pools(2, 5), 1) }

    /// The figure a body wears follows from how far it is eaten and what it has lost, for every kind that can fall prey.
    func testTheEatenAndTheLeglessWearTheirOwnFigures() throws { let legs = Part.leftLeg.mark | Part.rightLeg.mark, costumes = CityWardrobe.shared.costumes, boxes = Dictionary(CityWardrobe.shared.models.compactMap { if case let .define(id, b) = $0 { (id, b) } else { nil } }, uniquingKeysWith: { a, _ in a })
        func figure(_ b: CrowdBody) throws -> ModelID { var rows = [b]; rows.withUnsafeMutableBufferPointer { FightMarks.dress($0, 1) }; let r = rows[0], c = try XCTUnwrap(costumes.last { $0.kind == r.kind && $0.posture == r.posture }), run = c.frames[Int(r.look >> 8) % c.frames.count]; return run[(Int(r.phase) * run.count) >> 8] }
        for k in [BodyKind.civilian, .worker, .rifle, .heavy, .hazmat, .firefighter, .medic] { var seen: [ModelID] = []
            for eaten in [UInt16(0), 2, 4, 6, 7] { var b = body(k, .dead); b.phase = 200; b.flags = eaten << 12; seen.append(try figure(b)) }
            XCTAssertEqual(Set(seen).count, 5, "\(k)"); var clean = body(k, .down); clean.phase = 0; XCTAssertEqual(seen[0], try figure(clean), "\(k) lies whole until somebody eats")
            XCTAssertLessThan(try XCTUnwrap(boxes[seen[4]]?.map(\.high.z).max()), 12) }
        var crawler = body(.zombie, .crawling); crawler.look = 3 << 8; let whole = try figure(crawler); crawler.flags = Part.leftLeg.mark; XCTAssertEqual(try figure(crawler), whole); crawler.flags = legs; XCTAssertNotEqual(try figure(crawler), whole)
        XCTAssertEqual(Set(try (UInt16(0)..<8).map { var b = body(.zombie); b.look = $0 << 8; return try figure(b) }).count, 8)
        XCTAssertNotEqual(try figure(body(.zombie, .feeding)), try figure(body(.zombie))) }

    func testFireNeedsACharredHoleOrTheBurnt() { var marks = FightMarks(), rows = [body(.zombie)]
        func kinds(_ e: [SimEvent]) -> [Burst.Kind] { bursts(&marks, e, &rows).map(\.kind) }
        XCTAssertEqual(kinds([.strike(at: .zero, force: 6)]), [.dust]); XCTAssertEqual(kinds([.edit(3, .sphere(center: .zero, radius: 1, char: false)), .strike(at: .zero, force: 6)]), [.dust, .dust])
        XCTAssertEqual(kinds([.edit(3, .sphere(center: .zero, radius: 1, char: true)), .strike(at: .zero, force: 6)]), [.blast])
        XCTAssertEqual(kinds([.strike(at: .zero, force: 3), .wound(id(0), at: [1, 0, 0], along: [1, 0, 0], force: 1, cause: .blast)]), [.blast, .spray])
        XCTAssertTrue(kinds([.strike(at: .zero, force: 0.3)]).isEmpty) }

    /// A piece keeps the size the simulation gave it and the colour of the building it was cut from, also after it has fallen.
    func testAChunkKeepsItsWallsColour() {
        var walls = WallChunks(); walls.note([.put(7, Instance(model: "pavilion:n1:1:large:paint\(0xC68A78):soot0", position: .zero))])
        var rows = [CrowdBody](repeating: .init(), count: 3)
        rows[1] = .init(x: 640, y: 640, z: 320, kind: BodyKind.debris.rawValue, look: 128, generation: 4)
        func dress(_ e: [SimEvent]) -> UInt16 { rows[1].look = 128; rows.withUnsafeMutableBufferPointer { walls.dress($0, 3, e) }; return rows[1].look }
        let brick = UInt16(CityWardrobe.wallTone(0xC68A78)); XCTAssertNotEqual(brick, 0)
        XCTAssertEqual(dress([]) & 255, 0, "not cut yet: no building named")
        let cut = dress([.edit(7, .box(low: [9, 9.5, 5], high: [11, 10.5, 6], char: false))])
        XCTAssertEqual(cut & 255, brick); XCTAssertEqual(Int(cut >> 8), CityWardrobe.chunkSize(2))
        rows[1].z = 0; XCTAssertEqual(dress([]), cut)
        rows[1].generation = 5; XCTAssertEqual(dress([]) & 255, 0, "another piece in the same row") }
}
