import XCTest
import simd
import VoxelEngine
@testable import WorldSim
@testable import GodWorld

/// Hamlet has a flat floor and no standing scenery. Sweep each step against
/// current bodies with the same cylinder and integration as the real crowd.
struct PracticeShot {
    var p, v: SIMD3<Float>, g: Float, left: Float, by: BodyID?, land: Landing
    mutating func advance(_ dt: Float, _ h: Hamlet) -> Bool {
        let a = p, d = v * dt - SIMD3<Float>(0, 0, 0.5 * g * dt * dt), b = a + d, owner = by
        var end: Float = b.z <= 0 && d.z < 0 ? -a.z / d.z : 2, hit: BodyID?
        h.near(SIMD2(a.x, a.y), simd_length(d) + 2) { body in
            if body.id != owner, !body.isDead { let room = BodyRoom(body.kind, size: h.bodies[Int(body.id.index)].tuning.size)
                if let t = Folk.contact(a, b, at: body.place, radius: room.width, height: room.height), t < end { hit = body.id; end = t } }; return true }
        if end <= 1 { land(hit, a + d * end, nil); return true }
        p = b; v.z -= g * dt; left -= dt; return left <= 0
    }
}
extension Hamlet {
    func send(_ shot: Shot, from a: SIMD3<Float>, to b: SIMD3<Float>, by id: BodyID?, target: BodyID?, camp: UInt16, radius: Float, land: @escaping Landing) -> Bool {
        let kind = WorldSim.Flight.of(shot), time = max(0.01, simd_distance(a, b) / kind.speed)
        var v = (b - a) / time; v.z += 0.5 * kind.gravity * time
        shots.append((shot, a, b)); missiles.append(PracticeShot(p: a, v: v, g: kind.gravity, left: time * 2 + 1, by: id, land: land)); return true
    }
}

final class ShotTests: XCTestCase {
    private final class Field {
        let ground = SolidWorld(), w: CrowdWorld
        init(seed: UInt64 = 91) {
            ground.apply([.terrain(origin: [-12, -12], cell: 0.5, columns: 48, heights: .init(repeating: 0, count: 2304), paint: .init(repeating: 7 << 24, count: 2304), water: .init(repeating: -1e9, count: 2304))])
            w = CrowdWorld(solids: ground, low: [-12, -12], high: [12, 12], streets: [], seed: seed, capacity: 1024)
        }
        func person(_ x: Float, _ y: Float = 0, shot: Shot? = nil, camp: UInt16 = 1, care: Float = 1, skill: Float = 2) -> BodyID {
            let id = w.reopen(.civilian, at: [x, y, 0], look: 0, health: 1)!
            var t = Tuning(); t.shot = shot; t.accuracy = skill; t.care = care
            w.tune(id, t); w.enlist(id, camp: camp); w.order(id, .stay); return id
        }
        func beat(_ n: Int = 1) { for _ in 0..<n { w.step(.init(truth: Truth())) } }
        func wall(_ roof: Bool = false) {
            let block = Box(low: .zero, high: roof ? [64, 96, 4] : [5, 96, 25], color: 0xA87858, material: .wood)
            ground.apply([.define("shelter", [block]), .put(23, Instance(model: "shelter", position: roof ? [3.8, -1.5, 0.85] : [2.4, -1.5, 0]))])
        }
    }

    func testVolley() {
        func volley() -> [SIMD3<Float>] {
            let f = Field(), w = f.w, ranks = [f.person(0, shot: .arrow), f.person(0.65, shot: .arrow), f.person(1.3, shot: .arrow)], foe = f.person(5.8, camp: 2)
            for id in ranks { w.order(id, .attack(foe)) }; f.beat()
            let start = w.folk.flying.map(\.velocity)
            XCTAssertEqual(Set(w.folk.flying.compactMap(\.by)), Set(ranks))
            XCTAssertGreaterThan(start.first?.z ?? 0, start.last?.z ?? 0)
            for id in ranks { w.order(id, .stay) }; f.beat(60)
            XCTAssertLessThan(w.being(foe)!.health, 0.74)
            XCTAssertTrue(ranks.allSatisfy { w.being($0)!.health == 1 }); return start
        }
        XCTAssertEqual(volley(), volley())
    }

    func testRifleMovesButMadShootsThroughTheLine() {
        for mad in [false, true] {
            let f = Field(), w = f.w, gun = f.person(0, shot: .bullet, care: mad ? 0 : 1), front = f.person(1), target = f.person(5, camp: 2)
            w.order(gun, .attack(target)); f.beat()
            XCTAssertEqual(w.folk.flying.isEmpty, !mad); f.beat(27)
            if mad { XCTAssertLessThan(w.being(front)!.health, 1); XCTAssertEqual(w.being(target)!.health, 1) }
            else { XCTAssertEqual(w.being(front)!.health, 1); XCTAssertLessThan(w.being(target)!.health, 1); XCTAssertGreaterThan(abs(w.being(gun)!.place.y), 0.2) }
        }
    }

    func testCover() {
        for roof in [false, true] { for shot in [Shot.arrow, .bullet] {
            let f = Field(), w = f.w, foe = f.person(5, camp: 2); f.wall(roof); f.beat()
            w.shoot(shot, from: [0, 0, roof && shot == .arrow ? 2.4 : 0.5], to: [5, 0, 0.35], by: nil, harm: 0.2); f.beat(65)
            XCTAssertEqual(w.being(foe)!.health < 1, roof == (shot == .bullet), "\(shot), roof: \(roof)")
        } }
    }

    func testChildAndGrievance() throws {
        let f = Field(), w = f.w
        var plan = WorldPlan(); plan.shape = .blank
        let r = Realm(land: Land(origin: [-12, -12], width: 24, depth: 24), people: w, plan: plan)
        let a = try XCTUnwrap(r.create("human", at: [0, 0]) { $0.name = "Gunner"; $0.born = -23 }), b = try XCTUnwrap(r.create("human", at: [1, 0]) { $0.name = "Child"; $0.isGrown = false }), c = try XCTUnwrap(r.create("human", at: [5, 0]))
        let home = r.found(.kingdom, "Home"), away = r.found(.kingdom, "Away")
        r.join(a, .kingdom, home); r.join(b, .kingdom, away)
        _ = r.stats(a); _ = r.stats(b); _ = r.stats(c)
        for id in [a, b, c] { w.order(id, .stay) }; f.beat()
        XCTAssertFalse(r.send(.bullet, by: a, at: c) { _, _, _, _ in XCTFail("unsafe shot") })
        r.afflict(a, "mad", for: Realm.year); _ = r.stats(a)
        var hit: BodyID?
        XCTAssertTrue(r.send(.bullet, by: a, at: c) { r, who, _, _ in hit = who; if let who { r.harm(who, 10, .bullet, by: a) } })
        f.beat(8); XCTAssertTrue(r.part(StatesDomain.self).opinion(of: away, about: home, r).contains { $0.text.contains("shot one of ours") && $0.weight < 0 })
        XCTAssertLessThan(r.souls[b]?.feelings[a] ?? 0, 0)
        for arrival in r.landings { arrival(r) }; XCTAssertEqual(hit, b); XCTAssertLessThan(w.being(b)!.health, 1); XCTAssertEqual(w.being(c)!.health, 1)
    }

    func testLeadsRunnerAndHoldsBomb() {
        let f = Field(), w = f.w, archer = f.person(0, shot: .arrow), foe = f.person(5, camp: 2)
        w.order(foe, .steer([0, 1])); f.beat(15); w.order(archer, .attack(foe)); f.beat(); w.order(archer, .stay); f.beat(35)
        XCTAssertLessThan(w.being(foe)!.health, 1)
        let b = Field(), thrower = b.person(0, shot: .bomb), enemy = b.person(5, camp: 2), friend = b.person(5, 0.8)
        b.w.order(thrower, .attack(enemy)); b.beat(10); XCTAssertTrue(b.w.folk.flying.isEmpty); XCTAssertEqual(b.w.being(friend)!.health, 1)
    }
}
