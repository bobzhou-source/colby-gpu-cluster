import XCTest
import WorldSim
@testable import GodWorld

final class GiantPictureTests: XCTestCase {
    func testOpeningABeastWithoutRigStateAndKeepingACharge() throws {
        let first = Trial(), r = first.r, id = try XCTUnwrap(r.create("kaiju", at: [24, 24]))
        let life = r.part(LifeDomain.self); life.count(r); life.beasts[id]?.hoard = 18
        // A nil walk is omitted by Codable, as in a world saved before joint poses.
        XCTAssertNil(life.beasts[id]?.walk)
        let (old, land) = try Realm.read(r.saved()), next = Trial(); try next.r.open(old, land)
        let k = try XCTUnwrap(next.r.reborn[id]), mind = next.r.part(LifeDomain.self)
        XCTAssertTrue(next.r.large.contains(k)); XCTAssertEqual(mind.beasts[k]?.hoard, 18)
        let awake = try XCTUnwrap(mind.pose(k, next.r)); XCTAssertEqual(awake.body.kind, .kaiju)
        next.r.driven = [k]; next.r.drive.aim = [42, 24]; next.r.drive.deeds = [.shoot]
        mind.command(next.r); next.r.drive.deeds = []; next.run(0.5)
        XCTAssertTrue(next.hamlet.shots.isEmpty)
        let (charged, shore) = try Realm.read(next.r.saved()), last = Trial(); try last.r.open(charged, shore)
        let king = try XCTUnwrap(last.r.reborn[k]), again = last.r.part(LifeDomain.self)
        XCTAssertEqual(try XCTUnwrap(again.pose(king, last.r)?.chargeAge), 1, accuracy: 0.01)
        last.run(0.6); XCTAssertEqual(last.hamlet.shots.filter { $0.0 == .beam }.count, 1)
        last.run(0.5); XCTAssertEqual(last.hamlet.shots.filter { $0.0 == .beam }.count, 1)
        last.r.erase(king); XCTAssertFalse(last.r.large.contains(king))
    }
    func testOnlyTheGreatOnesWearTheCityRig() throws {
        let t = Trial(), r = t.r
        for (great, small) in [("deepOne", "tidespawn"), ("yellowKing", "courtier")] {
            let a = try XCTUnwrap(r.create(great, at: [20, 20])), b = try XCTUnwrap(r.create(small, at: [48, 48]))
            XCTAssertEqual(r.people.being(a)?.kind, r.people.being(b)?.kind)
            let life = r.part(LifeDomain.self), pose = try XCTUnwrap(life.pose(a, r))
            XCTAssertEqual(pose.scale, 1, accuracy: 0.01); XCTAssertNil(life.pose(b, r))
            r.turn(b, into: great); XCTAssertTrue(r.large.contains(b)); r.turn(b, into: small); XCTAssertNil(life.pose(b, r))
        }
    }
}
