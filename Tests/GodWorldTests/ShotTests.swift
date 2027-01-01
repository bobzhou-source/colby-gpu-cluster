import XCTest
import AppKit
import simd
import VoxelEngine
@testable import WorldSim
@testable import GodWorld

/// Hamlet has a flat floor and no standing scenery. Sweep each step against
/// current bodies with the same cylinder and integration as the real crowd.
struct PracticeShot {
    var p, v: SIMD3<Float>, g: Float, left: Float, by: BodyID?, land: any Landing
    mutating func advance(_ dt: Float, _ h: Hamlet) -> Bool {
        let a = p, d = v * dt - SIMD3<Float>(0, 0, 0.5 * g * dt * dt), b = a + d, owner = by
        var end: Float = b.z <= 0 && d.z < 0 ? -a.z / d.z : 2, hit: BodyID?
        h.near(SIMD2(a.x, a.y), simd_length(d) + 2) { body in
            if body.id != owner, !body.isDead { let room = BodyRoom(body.kind, size: h.bodies[Int(body.id.index)].tuning.size, posture: body.posture)
                if let t = Folk.contact(a, b, at: body.place + SIMD3(0, 0, room.offset), radius: room.radius, height: room.height), t < end { hit = body.id; end = t } }; return true }
        if end <= 1 { land(hit, a + d * end, nil); return true }
        p = b; v.z -= g * dt; left -= dt; return left <= 0
    }
}
extension Hamlet {
    func send(_ shot: Shot, from a: SIMD3<Float>, to b: SIMD3<Float>, by id: BodyID?, target: BodyID?, camp: UInt16, radius: Float, land: any Landing) -> Bool {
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
        func person(_ x: Float, _ y: Float = 0, kind: BodyKind = .civilian, shot: Shot? = nil, camp: UInt16 = 1, care: Float = 1, skill: Float = 2) -> BodyID {
            let id = w.reopen(kind, at: [x, y, 0], look: 0, health: 1)!
            var t = Tuning(); t.shot = shot; t.accuracy = skill; t.care = care
            w.tune(id, t); w.enlist(id, camp: camp); w.order(id, .stay); return id
        }
        func beat(_ n: Int = 1) { for _ in 0..<n { ground.tick(); w.step(.init(truth: Truth())) } }
        func wall(_ roof: Bool = false) {
            let block = Box(low: .zero, high: roof ? [29, 96, 4] : [5, 96, 25], color: 0xA87858, material: .wood)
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
            let f = Field(), w = f.w, gun = f.person(0, shot: .bullet, care: mad ? 0 : 1), front = f.person(1.5), target = f.person(5, camp: 2)
            w.order(gun, .attack(target)); f.beat()
            XCTAssertEqual(w.folk.flying.isEmpty, !mad); f.beat(27)
            if mad { XCTAssertLessThan(w.being(front)!.health, 1); XCTAssertEqual(w.being(target)!.health, 1) }
            else { XCTAssertEqual(w.being(front)!.health, 1); XCTAssertLessThan(w.being(target)!.health, 1); XCTAssertGreaterThan(abs(w.being(gun)!.place.y), 0.2) }
        }
    }

    func testNobodyShootsWithAFriendRightBehindTheTarget() {
        for behind in [false, true] {
            let f = Field(), w = f.w, gun = f.person(0, shot: .bullet), foe = f.person(5, camp: 2)
            if behind { _ = f.person(5.7) }
            w.order(gun, .attack(foe)); f.beat(); XCTAssertEqual(w.folk.flying.isEmpty, behind)
        }
    }

    func testACarelessManDecidesOncePerShot() throws {
        let f = Field(), w = f.w, gun = f.person(0, care: 0.3), foe = f.person(5, camp: 2); _ = f.person(1.5); f.beat()
        var said: [Bool] = []
        for _ in 0..<80 {
            f.beat(); let i = try XCTUnwrap(w.folk.row(gun, w.frame)), j = try XCTUnwrap(w.folk.row(foe, w.frame))
            said.append(w.folk.danger(w.frame, i, j, 1, [0, 0, 0.4], [5, 0, 0.35], 0.2, 0, 0, 0) == nil)
        }
        XCTAssertLessThanOrEqual(zip(said, said.dropFirst()).filter { $0 != $1 }.count, 1)
    }

    /// Side elevation of the volley; plan view of the rifle line. Draw the real
    /// boxes without Metal so headless builders can keep the strip too.
    func testStrip() throws {
        guard let folder = ProcessInfo.processInfo.environment["CGC_STRIP"] else { throw XCTSkip("no pictures requested") }
        let width = 1600, height = 480
        let g = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        func rect(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ color: UInt32) {
            g.setFillColor(red: CGFloat(color >> 16 & 255) / 255, green: CGFloat(color >> 8 & 255) / 255, blue: CGFloat(color & 255) / 255, alpha: 1)
            g.fill(CGRect(x: CGFloat(x), y: CGFloat(y), width: CGFloat(w), height: CGFloat(h)))
        }
        g.setShouldAntialias(false); rect(0, 0, 1600, 480, 0x152435)
        for bow in [true, false] {
            let f = Field(), w = f.w
            let back = f.person(0, kind: .elf, shot: bow ? .arrow : .bullet), middle = f.person(0.65, kind: .elf, shot: bow ? .arrow : nil)
            let front = f.person(1.3, kind: .elf, shot: bow ? .arrow : nil), foe = f.person(5.8, kind: .orc, camp: 2)
            let people = [back, middle, front, foe]
            for id in people.prefix(bow ? 3 : 1) { w.order(id, .attack(foe)) }
            var last = 0
            for (column, step) in (bow ? [2, 9, 19, 29] : [1, 8, 11, 14]).enumerated() {
                f.beat(step - last); last = step
                let left = Float(400 * column), floor: Float = bow ? 271 : 100
                rect(left + 2, bow ? 242 : 2, 396, 236, bow ? 0xB8DADB : 0x87AA7A)
                if bow { rect(left + 2, 242, 396, floor - 242, 0x87AA7A) }
                func paint(_ boxes: [Box], _ p: SIMD3<Float>, _ enemy: Bool = false) {
                    for box in boxes.sorted(by: { bow ? $0.low.y > $1.low.y : $0.low.z < $1.low.z }) {
                        let lo = box.low, size = box.high - lo
                        var color = box.color
                        if color == CrowdCostume.coat { color = enemy ? 0xC54032 : 0x225480 }
                        if color == CrowdCostume.trousers { color = 0x3C3548 }
                        let x = left + 37 + 56 * p.x + 1.56 * (enemy ? -box.high.x : lo.x)
                        let y = floor + 56 * (bow ? p.z : p.y) + 1.56 * (bow ? lo.z : lo.y)
                        rect(x, y, max(1, size.x * 1.56), max(1, (bow ? size.z : size.y) * 1.56), color)
                    }
                }
                for id in people { let b = try XCTUnwrap(w.being(id)), pose: FiguresPeoples.Act = b.posture == .aiming ? .aim : b.posture == .running ? .run : .stand
                    let model = try XCTUnwrap(FiguresPeoples.byKind[b.kind])
                    paint(FiguresPeoples.figure(model, .init(weapon: bow && id != foe ? .bow : .none), pose, 0).boxes, b.place, id == foe)
                }
                for m in w.folk.flying where m.row >= 0 {
                    var clay = FiguresMonsters.Clay(); let phase = Int(w.store.columns.stride[Int(m.row)] >> 8)
                    FiguresMonsters.flight(&clay, m.shot, phase * (bow ? 9 : 4) / 256); paint(clay.boxes, m.at)
                }
            }
        }
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: try XCTUnwrap(g.makeImage())).representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("shots.png"))
    }

    func testCover() {
        for roof in [false, true] { for shot in [Shot.arrow, .bullet] {
            let f = Field(), w = f.w, foe = f.person(5, camp: 2); f.wall(roof); f.beat()
            w.shoot(shot, from: [0, 0, roof && shot == .arrow ? 2.4 : 0.5], to: [5, 0, 0.35], by: nil, harm: 0.2); f.beat(36)
            if shot == .arrow { XCTAssertEqual(w.folk.embedded.isEmpty, !roof) }
            XCTAssertEqual(w.being(foe)!.health < 1, roof == (shot == .bullet), "\(shot), roof: \(roof)")
        } }
    }

    func testCanopyDeckAndUnchangedWalk() {
        func walk(_ cover: Bool) -> [SIMD3<Float>] {
            let f = Field(), w = f.w, id = f.person(-2); f.wall(); f.beat()
            if cover { w.shotCover(10, centre: [0, 0, 1], half: [1, 1, 0.65], tree: 4); w.shotCover(12, centre: [1, 0, 0.1], half: [1, 0.5, 0.2]) }
            w.order(id, .go([5, 0, 0], run: true))
            return (0..<150).map { _ in f.beat(); return w.being(id)!.place }
        }
        let path = walk(true); XCTAssertEqual(path, walk(false)); XCTAssertGreaterThan(path.last!.x, 2.6)
        let f = Field(), w = f.w
        w.shotCover(44, centre: [1, 0, 0.9], half: [0.8, 0.8, 0.8], tree: 4)
        w.shoot(.arrow, from: [0, 0, 0.7], to: [4, 0, 0.5], by: nil, harm: 0.1)
        w.shoot(.shell, from: [0, 0, 0.7], to: [4, 0, 0.5], by: nil, harm: 0.1)
        f.beat(6); XCTAssertEqual(w.folk.flying.map(\.shot), [.shell]); XCTAssertEqual(w.folk.embedded.count, 1)
        w.shotCover(44); w.shotCover(45, centre: [1, 0, 0.1], half: [1, 0.3, 0.25])
        func crosses(_ y: Float, _ z: Float) -> Bool { var found = false; w.folk.cover.visit([-1, y, z], [3, y, z]) { _, _ in found = true }; return found }
        XCTAssertTrue(crosses(0, 0.2)); XCTAssertFalse(crosses(0.6, 0.2)); XCTAssertFalse(crosses(0, 0.5))
        w.shotCover(45, centre: [1, 2, 0.1], half: [1, 0.3, 0.25], yaw: 4, duration: 0.15)
        XCTAssertTrue(crosses(0, 0.2)); XCTAssertFalse(crosses(2, 0.2))
        f.beat(2); XCTAssertTrue(crosses(1.6, 0.2)); XCTAssertFalse(crosses(2.4, 0.2)); f.beat(3)
        XCTAssertFalse(crosses(0, 0.2)); XCTAssertTrue(crosses(2.6, 0.2))
    }

    func testSaveInFlight() throws {
        let f = Field(), w = f.w
        var plan = WorldPlan(); plan.shape = .blank
        let r = Realm(land: Land(origin: [-12, -12], width: 24, depth: 24), people: w, plan: plan)
        let caster = try XCTUnwrap(r.create("human", at: [0, 0]) { $0.level = 40; $0.spark = 10 })
        let victim = try XCTUnwrap(r.create("human", at: [4, 0])), thrown = try XCTUnwrap(r.create("human", at: [0, 4]))
        for id in [caster, victim, thrown] { _ = r.stats(id); w.order(id, .stay) }; f.beat()
        XCTAssertTrue(r.part(GiftsDomain.self).cast("curse", by: caster, on: victim, r))
        w.launch(thrown, [2, 1, 3]); f.beat(4)
        let v = try XCTUnwrap(w.being(thrown)?.velocity), m = try XCTUnwrap(w.folk.flying.first)
        XCTAssertGreaterThan(v.z, 0); XCTAssertFalse(r.has(status: "cursed", victim))
        let (save, land) = try Realm.read(r.saved()), next = Field(), resumed = Realm(land: land, people: next.w, plan: plan)
        _ = next.person(-8); try resumed.open(save, land)
        let target = try XCTUnwrap(resumed.reborn[victim]), actor = try XCTUnwrap(resumed.reborn[thrown])
        XCTAssertEqual(next.w.being(actor)?.velocity, v); XCTAssertEqual(next.w.folk.flying.first?.at, m.at)
        XCTAssertEqual(next.w.folk.flying.first?.velocity, m.velocity); XCTAssertEqual(resumed.souls[resumed.reborn[caster]!]!.spark, r.souls[caster]!.spark)
        next.w.order(target, .stay); next.beat(30); resumed.resolveShots()
        XCTAssertTrue(resumed.has(status: "cursed", target)); XCTAssertTrue(next.w.folk.flying.isEmpty)
    }

    func testBatIsAimedAtAboveTheGround() throws {
        let f = Field(), w = f.w, r = Realm(land: Land(origin: [-12, -12], width: 24, depth: 24), people: w, plan: WorldPlan())
        let a = f.person(0), bat = try XCTUnwrap(w.spawn(.bat, at: [4, 0, 0], look: 0))
        w.order(bat, .stay); f.beat(5)
        let body = try XCTUnwrap(w.being(bat)); XCTAssertGreaterThan(body.place.z, 0.5)
        XCTAssertEqual(r.shotRoom(body).height, BodyRoom(.bat).height)
        XCTAssertTrue(r.send(.bullet, by: a, at: bat, effect: .arrow(5)))
        f.beat(8); XCTAssertEqual(r.landings.first?.hit, bat)
    }

    func testShotPassesUnderFlyingVampire() throws {
        let f = Field(), w = f.w
        let bat = try XCTUnwrap(w.reopen(.vampire, at: [0, 0, 0], look: 0, health: 1))
        w.order(bat, .steer([2, 0])); f.beat(4)
        let body = try XCTUnwrap(w.being(bat)), room = w.bodyRoom(body)
        XCTAssertGreaterThan(room.offset, 0)
        for z in [room.offset * 0.5, room.offset + room.height / 2] {
            let p = body.place + SIMD3<Float>(0, 0, z)
            w.shoot(.bullet, from: p - [0.5, 0, 0], to: p + [2, 0, 0], by: nil, harm: 0.2)
        }
        f.beat()
        XCTAssertEqual(w.folk.flying.count, 1)
        XCTAssertEqual(w.folk.flying.first?.at.z, body.place.z + room.offset * 0.5)
        XCTAssertLessThan(w.being(bat)!.health, 1)
    }

    func testPossessedSnowman() throws {
        let f = Field(), r = Realm(land: Land(origin: [-12, -12], width: 24, depth: 24), people: f.w, plan: WorldPlan())
        let id = try XCTUnwrap(r.create("snowman", at: [0, 0])), foe = f.person(4, camp: 2)
        _ = r.stats(id); f.w.order(id, .attack(foe)); f.beat()
        XCTAssertEqual(f.w.folk.flying.first?.shot, .snowball)
        XCTAssertEqual(r.part(HandDomain.self).shot(of: id, r), .snowball)
    }

    func testWoodStep() {
        let f = Field(), w = f.w; _ = f.person(-9); f.beat(3)
        for x in -8...8 { for y in -8...8 {
            let i = (x + 8) * 17 + y + 8
            w.shotCover(InstanceID(i), centre: [Float(x), Float(y), 1], half: [0.47, 0.47, 0.55], tree: i)
        } }
        var elapsed: UInt64 = 0
        for _ in 0..<20 {
            for n in 0..<200 { let y = Float(n % 16) - 8; w.shoot(.shell, from: [-8, y, 1], to: [8, y, 1], by: nil, harm: 0.1) }
            XCTAssertEqual(w.folk.flying.count, 200)
            let start = DispatchTime.now().uptimeNanoseconds; f.beat(16); elapsed += DispatchTime.now().uptimeNanoseconds - start
            f.beat(45)
        }
        print("200 missiles in wood, mean ms/step:", Double(elapsed) / 320e6)
    }

    func testThrownParcelAndUnattributedBlast() throws {
        func burst(_ blame: Bool) throws -> Float {
            let f = Field(), w = f.w
            let r = Realm(land: Land(origin: [-12, -12], width: 24, depth: 24), people: w, plan: WorldPlan())
            let a = try XCTUnwrap(r.create("human", at: [0, 0])), b = try XCTUnwrap(r.create("human", at: [4, 0])), c = try XCTUnwrap(r.create("human", at: [4, 1]))
            r.join(a, .kingdom, r.found(.kingdom, "Home")); r.join(b, .kingdom, r.found(.kingdom, "Away"))
            f.beat()
            let t = Tiding(.blast, by: blame ? a : nil, at: r.place(c), amount: 25, radius: 1.5, word: "parcel", subject: blame ? .being(c) : nil)
            let ruin = r.part(RuinDomain.self); ruin.explode(t, r)
            XCTAssertEqual(r.counts["stray shots", default: 0], blame ? 1 : 0)
            return try XCTUnwrap(w.being(b)).health
        }
        let player = try burst(false); XCTAssertLessThan(player, 1); XCTAssertEqual(try burst(true), player)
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
        // At a child's shoulder height, not an adult's (which can pass overhead).
        let muzzle = w.being(a)!.place + SIMD3<Float>(0, 0, 0.25)
        XCTAssertFalse(r.send(.bullet, by: a, at: c, from: muzzle, effect: .arrow(10)))
        r.afflict(a, "mad", for: Realm.year); _ = r.stats(a)
        XCTAssertTrue(r.send(.bullet, by: a, at: c, from: muzzle, effect: .arrow(10)))
        f.beat(8); XCTAssertTrue(r.part(StatesDomain.self).opinion(of: away, about: home, r).contains { $0.text.contains("shot one of ours") && $0.weight < 0 })
        XCTAssertLessThan(r.souls[b]?.feelings[a] ?? 0, 0)
        XCTAssertEqual(r.landings.first?.hit, b); r.resolveShots(); XCTAssertLessThan(w.being(b)!.health, 1); XCTAssertEqual(w.being(c)!.health, 1)
    }

    func testLeadsRunnerAndHoldsBomb() {
        let f = Field(), w = f.w, archer = f.person(0, shot: .arrow), foe = f.person(5, camp: 2)
        w.order(foe, .steer([0, 1])); f.beat(15); w.order(archer, .attack(foe)); f.beat(); w.order(archer, .stay); f.beat(35)
        XCTAssertLessThan(w.being(foe)!.health, 1)
        let b = Field(), thrower = b.person(0, shot: .bomb), enemy = b.person(5, camp: 2), friend = b.person(5, 0.8)
        b.w.order(thrower, .attack(enemy)); b.beat(10); XCTAssertTrue(b.w.folk.flying.isEmpty); XCTAssertEqual(b.w.being(friend)!.health, 1)
    }
}
