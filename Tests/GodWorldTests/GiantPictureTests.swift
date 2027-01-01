import XCTest
import GodPanel
import VoxelEngine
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
    func testPausedDriveStartsChargeBeforeFirstTick() throws {
        let people = Hamlet(), desk = Desk(map: Land(origin: .zero, width: 64, depth: 64), plan: WorldPlan())
        func paused() { _ = desk.step(people, truth: Truth(), events: [], dt: 0) }
        paused()
        let r = try XCTUnwrap(desk.realm), id = try XCTUnwrap(r.create("kaiju", at: [24,24]))
        r.driven = [id]
        var drive = Drive(); drive.aim = [42,24]; drive.deeds = [.shoot, .shout]
        desk.drive(drive); paused()
        let pose = try XCTUnwrap(r.part(LifeDomain.self).pose(id, r))
        XCTAssertEqual(pose.chargeAge, 0); XCTAssertEqual(pose.target, [42,24,0]); XCTAssertTrue(pose.roaring)
        XCTAssertTrue(people.shots.isEmpty)
    }

    func testRigBodiesAndLegacyFollowers() throws {
        let t = Trial(), r = t.r
        let deep = try XCTUnwrap(r.create("deepOne", at: [24,24]))
        let king = try XCTUnwrap(r.create("yellowKing", at: [44,44]))
        var (world, land) = try Realm.read(r.saved())
        for i in world.beings.indices {
            if world.beings[i].id == deep { world.beings[i].kind = BodyKind.tidespawn.rawValue }
            if world.beings[i].id == king { world.beings[i].kind = BodyKind.courtier.rawValue }
        }
        let reopened = Trial(); try reopened.r.open(world, land)
        for id in [deep, king] {
            let now = try XCTUnwrap(reopened.r.reborn[id]), b = try XCTUnwrap(reopened.hamlet.being(now))
            let room = BodyRoom(b.kind, size: reopened.r.stats(now)[.size])
            XCTAssertGreaterThan(room.height, id == deep ? 18 : 8)
            XCTAssertGreaterThan(room.radius, id == deep ? 10 : 0.8)
        }
        for name in ["wyrm", "greatWyrm"] {
            let dragon = try XCTUnwrap(r.create(name, at: [32,40]))
            let room = BodyRoom(try XCTUnwrap(r.people.being(dragon)).kind, size: r.stats(dragon)[.size])
            XCTAssertEqual(room.height, BodyRoom(.wyrm).height)
            let plan = SpawnPlan.make(name, stroke: Stroke("hand.spawn." + name, at: [45,30]), on: SpawnGround(r), seed: 1)
            XCTAssertEqual(plan.first?.size, 1)
        }
    }

    private struct Wing: WorldQuery {
        func isSolid(_ p: SIMD3<Float>) -> Bool { false }
        func support(_ p: SIMD3<Float>) -> (z: Float, instance: InstanceID?) { (0, nil) }
        func pick(_ point: CGPoint, camera: Camera) -> (tag: UInt32, position: SIMD3<Float>)? { (7, [14,14,8]) }
    }

    @MainActor func testWingHasAnOwnerButBrushStaysUnderPointer() throws {
        var picture = GodPicture()
        picture.presented(Camera(scale: 1, translation: .zero, viewport: CGSize(width: 640, height: 480), displayScale: 1), at: 1)
        let seat = Usher.Seat(row: 11, generation: 2), tip = try XCTUnwrap(picture.project([24,22,0]))
        let spot = try XCTUnwrap(picture.spot(tip, query: Wing(), land: Land(origin: .zero, width: 64, depth: 64)) { tag in
            tag == 7 ? Spot(ground: [8,12], seat: seat) : nil
        })
        XCTAssertEqual(spot.ground, [24,22]); XCTAssertEqual(spot.seat, seat)
    }

    func testOnlyTheGreatOnesWearTheCityRig() throws {
        let t = Trial(), r = t.r
        for (great, small) in [("deepOne", "tidespawn"), ("yellowKing", "courtier")] {
            let a = try XCTUnwrap(r.create(great, at: [20, 20])), b = try XCTUnwrap(r.create(small, at: [48, 48]))
            XCTAssertNotEqual(r.people.being(a)?.kind, r.people.being(b)?.kind)
            let life = r.part(LifeDomain.self), pose = try XCTUnwrap(life.pose(a, r))
            XCTAssertEqual(pose.species, great); XCTAssertNil(life.pose(b, r))
            r.turn(b, into: great); XCTAssertTrue(r.large.contains(b)); r.turn(b, into: small); XCTAssertNil(life.pose(b, r))
        }
    }
}
