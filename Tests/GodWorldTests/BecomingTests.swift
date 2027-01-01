import AppKit
import Metal
import XCTest
import simd
@testable import VoxelEngine
import WorldSim
@testable import GodWorld

final class BecomingTests: XCTestCase {
    private func rows(_ t: Trial, _ n: Int = 0) -> [CrowdBody] {
        var rows = [CrowdBody](repeating: CrowdBody(), count: max(t.hamlet.rows, n) + 40)
        for i in 0..<t.hamlet.rows {
            guard let b = t.hamlet.being(i) else { continue }
            rows[i] = CrowdBody(x: Int16(b.place.x * 64), y: Int16(b.place.y * 64), kind: b.kind.rawValue, posture: b.posture.rawValue, look: b.look, generation: UInt8(truncatingIfNeeded: b.id.generation))
        }
        let count = rows.withUnsafeMutableBufferPointer { t.r.changes.draw($0, max(t.hamlet.rows, n), t.r) }
        rows.removeLast(rows.count - count); return rows
    }
    private func signs(_ t: Trial) -> [Change] {
        rows(t).dropFirst(t.hamlet.rows).compactMap { Change(rawValue: UInt8($0.look >> 8)) }
    }
    func testEventsAreVisibleAtTheRightBody() throws {
        let t = Trial(), r = t.r, a = r.create("human", at: [10, 10])!, b = r.create("human", at: [11, 10])!
        let cases: [(Event, Change)] = [(.died, .soul), (.drained, .drink), (.learned, .secret), (.discovered, .secret), (.fellInLove, .wedding), (.mated, .brood), (.betrayed, .betrayal), (.befriended, .friend), (.gave, .gift), (.stole, .theft), (.rite, .rite), (.starved, .hunger), (.ate, .meal), (.feasted, .meal), (.levelled, .level), (.converted, .belief), (.rebelled, .revolt), (.talked, .chat), (.healed, .heal), (.made, .forge), (.touched, .touch), (.claimed, .claim)]
        r.setLaw("gore.off", false)
        for (event, expected) in cases {
            r.changes.cancel(); r.tell(Tiding(event, a, by: b))
            let v = try XCTUnwrap(rows(t).dropFirst(t.hamlet.rows).first, "\(event)")
            XCTAssertEqual(v.look >> 8, UInt16(expected.rawValue), "\(event)")
            if event == .drained { XCTAssertEqual(v.x, rows(t)[Int(a.index)].x) }
            else { XCTAssertEqual(v.x, event == .gave || event == .discovered ? 704 : 640, "\(event)") }
        }
        r.changes.cancel(); r.join(a, .army, r.found(.army, "Guard")); XCTAssertEqual(signs(t), [.oath])
        r.changes.cancel(); r.setLaw("gore.off", true); r.tell(Tiding(.drained, a, by: b)); XCTAssertEqual(signs(t), [.breath])
        r.changes.cancel(); r.tell(Tiding(.spell, a, by: b)); XCTAssertEqual(signs(t), [])
        r.afflict(a, "shielded", for: 2); r.part(GiftsDomain.self).strike("snare", b, a, [10, 10], r); XCTAssertEqual(signs(t), [])
        r.cure(a, "shielded"); r.part(GiftsDomain.self).strike("snare", b, a, [10, 10], r); XCTAssertEqual(signs(t), [.spell])
    }
    func testNewStatusNotRefreshAndBothDirections() {
        for (key, sign) in Illnesses.byStatus.keys.map({ ($0, Change.illness) }) + [("possessed", .possession), ("cursed", .curse), ("blessed", .blessing), ("petrified", .stone)] {
            let t = Trial(), r = t.r, id = r.create(key == "rusting" ? "brassfolk" : "human", at: [16, 16])!
            r.changes.cancel(); r.afflict(id, key, for: 60); XCTAssertEqual(signs(t), [sign], key)
            r.steps += 60; r.afflict(id, key, for: 80); XCTAssertEqual(signs(t), [], key)
            r.cure(id, key); if key == "possessed" { XCTAssertEqual(signs(t), [.release]) }; if key == "petrified" { XCTAssertEqual(signs(t), [.crumble]) }
        }
    }
    func testChangesKeepTheOldBodyUntilHalfway() {
        for (species, expected) in [("skeleton", Change.undead), ("werewolf", .wolf), ("vampire", .vampire), ("sheep", .monster)] {
            let t = Trial(), r = t.r, a = r.create("human", at: [8, 8])!, was = rows(t)[Int(a.index)]
            r.turn(a, into: species); let actual = r.people.being(a)!.kind.rawValue
            XCTAssertNotEqual(actual, was.kind); XCTAssertEqual(rows(t)[Int(a.index)].kind, was.kind); XCTAssertEqual(signs(t), [expected])
            r.steps += expected.duration / 4 + 1; XCTAssertEqual(rows(t)[Int(a.index)].kind, actual)
            r.steps += expected.duration / 4 + 1; XCTAssertEqual(signs(t), [])
        }
    }
    func testStolenLifeWearsTheRightFaceAndChangesClothes() {
        let t = Trial(), r = t.r, h = r.part(HorrorDomain.self), v = r.create("human", at: [8, 8])!, a = r.create("shapeshifter", at: [8.5, 8])!
        let own = r.people.being(a)!.look
        r.people.turn(v, into: .civilian, look: 0x003A); r.souls[v]!.job = "miner"; r.souls[v]!.isGrown = true
        r.gain(v, "giantblood")
        var sizing = Tuning(size: r.stats(v)[.size]); Figures.dress(v, &sizing, r)
        let look = r.people.being(v)!.look
        var tuning = Tuning()
        r.time = 1
        for _ in 0..<5 {
            _ = h.pursue("horror.prowl", a, r)
            XCTAssertEqual(signs(t), [.struggle]); XCTAssertNotNil(r.people.being(v))
            r.steps += 8
        }
        _ = h.pursue("horror.prowl", a, r); Figures.dress(a, &tuning, r)
        XCTAssertEqual(signs(t), [.face, .scrap]); XCTAssertEqual(rows(t)[Int(a.index)].kind, BodyKind.shapeshifter.rawValue)
        XCTAssertEqual(tuning.modelSize, sizing.modelSize)
        XCTAssertEqual(tuning.size, 1); XCTAssertFalse(r.has(a, "giantblood"))
        r.steps += 20; XCTAssertEqual(rows(t)[Int(a.index)].look, look); XCTAssertNil(r.people.being(v))
        r.souls[a]!.job = "fisher"; Figures.dress(a, &tuning, r); XCTAssertNotEqual(r.people.being(a)!.look, look)
        r.steps = 78; XCTAssertTrue(signs(t).contains(.smile)); h.unmask(a, found: true, r); XCTAssertEqual(signs(t), [.unmask, .scrap])
        r.steps += 24; XCTAssertEqual(r.people.being(a)!.look, own); XCTAssertEqual(signs(t), [])
        Figures.dress(a, &tuning, r); XCTAssertEqual(tuning.modelSize, tuning.size)
    }
    func testBorrowedAnimalStageDoesNotOverwriteOriginalBuild() {
        let t = Trial(), r = t.r, id = r.create("werewolf", at: [8, 8])!
        r.people.turn(id, into: .werewolf, look: 0x0D1A)
        r.turn(id, into: "bat", forSeconds: 6)
        r.people.turn(id, into: .bat, look: 0x001A)
        r.turn(id, into: "werewolf")
        XCTAssertEqual(r.people.being(id)?.look, 0x0D1A)
    }
    func testFoldOnFirstRunAndDebounce() {
        let t = Trial(), r = t.r, id = r.create("vampire", at: [8, 8])!, k = Int(id.index)
        r.part(HorrorDomain.self).veins[id] = .init(sire: nil, made: 0); r.steps = 60; r.changes.cancel()
        XCTAssertEqual(signs(t), []); t.hamlet.bodies[k].b.posture = .running; XCTAssertEqual(signs(t), [.fold])
        r.steps += 8; t.hamlet.bodies[k].b.posture = .standing; XCTAssertEqual(signs(t), [])
        r.steps += 45; t.hamlet.bodies[k].b.posture = .running; XCTAssertEqual(signs(t), [.fold])
        r.steps += 45; t.hamlet.bodies[k].b.posture = .standing; XCTAssertEqual(signs(t), [.unfold])
        r.turn(id, into: "bat"); XCTAssertEqual(signs(t), [.fold]); r.turn(id, into: "vampire"); XCTAssertEqual(signs(t), [.unfold])
    }
    func testDrinkerReleasesVictimAndCoughHasTwoBends() {
        let t = Trial(), r = t.r, a = r.create("vampire", at: [10, 10])!, v = r.create("human", at: [10.5, 10])!
        let ai = Int(a.index), vi = Int(v.index)
        r.changes.cancel(); r.tell(Tiding(.drained, v, by: a))
        r.steps += 13
        let grip = rows(t)
        XCTAssertEqual(grip[ai].look >> 8, UInt16(ChangeBody.drink.rawValue))
        XCTAssertEqual(grip[vi].look >> 8, UInt16(ChangeBody.limp.rawValue))
        XCTAssertNotEqual(grip[vi].tint, 0)
        r.steps += 16
        let released = rows(t)
        XCTAssertEqual(released[vi].kind, BodyKind.civilian.rawValue)
        XCTAssertEqual(released[ai].look >> 8, UInt16(ChangeBody.wipe.rawValue))
        r.steps += 5; r.afflict(v, "sick", for: 60)
        r.steps += 6; XCTAssertEqual(rows(t)[vi].look >> 8, UInt16(ChangeBody.cough.rawValue))
        r.steps += 5; XCTAssertEqual(rows(t)[vi].posture, Posture.staggered.rawValue)
        r.steps += 4; XCTAssertEqual(rows(t)[vi].look >> 8, UInt16(ChangeBody.coughAgain.rawValue))
        r.steps += 15; XCTAssertEqual(rows(t)[vi].kind, BodyKind.civilian.rawValue)
        XCTAssertTrue(r.has(status: "sick", v))
    }
    func testNoFlickerOrTransferToAReusedRow() {
        let t = Trial(), r = t.r, a = r.create("human", at: [9, 9])!
        r.tell(Tiding(.learned, a)); var buf = [CrowdBody](repeating: CrowdBody(generation: 2), count: t.hamlet.rows + 1)
        XCTAssertEqual(buf.withUnsafeMutableBufferPointer { r.changes.draw($0, t.hamlet.rows, r) }, t.hamlet.rows)
        r.changes.enabled = false; r.turn(a, into: "werewolf"); XCTAssertEqual(signs(t), []); XCTAssertEqual(rows(t)[Int(a.index)].kind, BodyKind.werewolf.rawValue)
        r.changes.enabled = true; XCTAssertEqual(signs(t), [])
    }
    func testCrowdOfFiveThousand() {
        let t = Trial(side: 192), r = t.r
        for i in 0..<5000 { let id = r.create("human", at: [Float(i % 96) + 1, Float(i / 96) + 1])!; r.afflict(id, "sick", for: 20) }
        var buf = rows(t, 5000); let n = buf.count; XCTAssertGreaterThan(n, 5000); XCTAssertLessThanOrEqual(n, 5036)
        let start = Date(); var sum = 0
        buf.withUnsafeMutableBufferPointer { b in for _ in 0..<500 { sum += r.changes.draw(b, 5000, r) } }
        print("CROWD 5000, \(n - 5000) active: \(Date().timeIntervalSince(start) * 2) ms per draw")
        XCTAssertEqual(sum, 500 * n)
    }
    /// Same seed, feet, frames and warmed-up world. Alternate the order so first-use
    /// initialization, cache pressure and host load don't all land in one column.
    func testCostWithAndWithoutChanges() {
        func world(_ enabled: Bool) -> Trial {
            let t = Trial(side: 200); t.r.changes.enabled = enabled
            for k in 0..<5000 { t.r.create(k % 20 == 0 ? "wolf" : "human", at: [Float(k % 199) + 0.5, Float(k / 199 * 7 % 199) + 0.5]) }
            t.run(0.5); return t
        }
        let worlds = [world(false), world(true)]
        var times = [[Double](), [Double]()]
        for i in 0..<8 {
            for j in [i % 2, 1 - i % 2] {
                let t = worlds[j], start = Date()
                for _ in 0..<8 { t.r.step(1.0 / 30) }
                times[j].append(Date().timeIntervalSince(start) * 125)
            }
        }
        XCTAssertEqual(worlds[0].r.counts, worlds[1].r.counts)
        let median = times.map { ($0.sorted()[3] + $0.sorted()[4]) / 2 }
        print("BEATS 5000 souls, median ms/step without and with: \(median), samples \(times)")
    }
    func testDistinctVisibleStrips() {
        var first = Set<String>()
        for s in Change.allCases {
            let frames = ChangeArt.costume.frames[Int(s.rawValue)]
            var geometry = Set<String>()
            for i in frames.indices {
                let boxes = ChangeArt.draw(s, i)
                XCTAssertTrue(boxes.contains { $0.high.z > 14 && $0.high.z < 70 && $0.low.x < 20 && $0.high.x > -20 }, "\(s) frame \(i)")
                let description = boxes.map { "\($0.low)\($0.high)\($0.color)" }.joined()
                geometry.insert(description); if i == 0 { XCTAssertTrue(first.insert(description).inserted, "\(s)") }
            }
            XCTAssertGreaterThan(geometry.count, 1, "\(s)")
        }
    }
}
