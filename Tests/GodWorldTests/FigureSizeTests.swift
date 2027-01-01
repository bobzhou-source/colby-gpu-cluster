import simd
import VoxelEngine
import WorldSim
import XCTest
@testable import GodWorld

final class FigureSizeTests: XCTestCase {
    func testNearbySizesPublishOneCutForPickingAndRendering() {
        var a = CrowdBody(), b = CrowdBody()
        a.size = 37; b.size = 40
        XCTAssertEqual(a.size, b.size)
        XCTAssertEqual(a.size, FigureSize.code(1.18))
        b.size = 33
        XCTAssertEqual(b.size, 0)
    }

    func testRunningVampireUsesTheBatEnvelopeAboveGround() {
        let flying = BodyRoom(.vampire, size: 1.375, posture: .running), bat = BodyRoom(.bat)
        XCTAssertEqual(flying.height, bat.height)
        XCTAssertEqual(flying.radius, bat.radius)
        XCTAssertEqual(flying.offset * 64, 20)
        XCTAssertEqual(BodyRoom(.vampire).offset, 0)
    }

    func testGrowingAddsRowsWithoutMultiplyingPixelsOrLosingFineFeatures() {
        let body = [Box(low: [-2, -2, 0], high: [2, 2, 9], color: 1, material: .matte),
                    Box(low: [-3, -4, 9], high: [3, 4, 17], color: 2, material: .matte),
                    Box(low: [-2, -3, 17], high: [3, 3, 23], color: 3, material: .matte),
                    Box(low: [3, 1, 20], high: [4, 2, 21], color: 4, material: .matte)]
        var last: Float = 0
        for input: Float in [0.1, 0.82, 1, 1.18, 12] {
            let size = FigureSize.nearest(input)
            let cut = FigureSize.cut(body, size: size, joints: [9,17,0])
            XCTAssertEqual(cut.joints!.x, cut.boxes[0].high.z)
            XCTAssertEqual(cut.joints!.y, cut.boxes[2].low.z)
            XCTAssertGreaterThan(cut.boxes[2].high.z, last)
            last = cut.boxes[2].high.z
            for b in cut.boxes {
                XCTAssertEqual(b.low, b.low.rounded(.down)); XCTAssertEqual(b.high, b.high.rounded(.down))
                XCTAssertTrue(all(b.high .> b.low))
            }
            if size == 1 { XCTAssertEqual(cut.boxes, body) }
        }
        XCTAssertLessThan(last, 33)
    }

    func testBatKeepsItsOwnCutAndTheOriginalBodyReturns() throws {
        let t = Trial(), r = t.r
        let id = try XCTUnwrap(r.create("vampire", at: [10, 10]) { $0.traits.insert("giantblood") })
        let before = try XCTUnwrap(r.build(id)).stature
        XCTAssertGreaterThan(before, 1)
        for form in ["bat", "frog"] {
            r.turn(id, into: form, forSeconds: 6)
            XCTAssertEqual(r.build(id)?.stature, 1)
            XCTAssertTrue(r.souls[id]!.traits.contains("giantblood"))
            XCTAssertEqual(t.hamlet.bodies[Int(id.index)].tuning.modelSize, 1)
            if form == "bat" { XCTAssertEqual(r.people.being(id)!.look >> 8 & 1, 1) }
            r.turn(id, into: "vampire")
            XCTAssertEqual(t.hamlet.bodies[Int(id.index)].tuning.modelSize, before)
        }
    }

    func testBothBatsUseTheSameSmallWingBeats() throws {
        let bat = try XCTUnwrap(FiguresAnimals.all.first { $0.kind == .bat })
        let poses = FiguresAnimals.cycle(bat, .run, 0)
        var tips = Set<Float>()
        for beat in 0..<4 {
            let ordinary = poses.pose(beat).boxes, vampire = FiguresAnimals.bat(beat, flying: true, vampire: true)
            XCTAssertEqual(ordinary.map(\.low), vampire.map(\.low))
            XCTAssertEqual(ordinary.map(\.high), vampire.map(\.high))
            XCTAssertEqual(vampire.filter { $0.emission > 0 }.count, 2)
            XCTAssertEqual(vampire.map(\.high.y).max()! - vampire.map(\.low.y).min()!, 12)
            tips.insert(vampire.first { $0.high.y == 6 }!.low.z)
        }
        XCTAssertGreaterThan(tips.count, 1)
    }
}
