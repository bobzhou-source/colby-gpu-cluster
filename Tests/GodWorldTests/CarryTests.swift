import AppKit
import SwiftUI
import simd
import VoxelEngine
import WorldSim
import XCTest
@testable import GodPanel
@testable import GodWorld

@MainActor final class CarryTests: XCTestCase {
    private let start = CGPoint(x: 105,y: 105), end = CGPoint(x: 245,y: 265)
    private func village() -> Sitting {
        var plan = WorldPlan(); plan.shape = .blank; plan.side = 64
        return Sitting(plan: plan)
    }
    private func corpse(_ s: Sitting) throws -> BodyID {
        s.beat(); let r = try XCTUnwrap(s.desk.realm)
        r.setLaw("gore.risen", false)
        let id = try XCTUnwrap(r.create("human", at: [10.5,10.5]) { $0.name = "Ada"; $0.isGrown = true })
        r.harm(id, 9999, .crush); s.beat(2)
        XCTAssertTrue(r.dead.contains(id)); return id
    }
    private func lift(_ s: Sitting, from: CGPoint? = nil) {
        s.session.down(from ?? start); s.session.drag(end); s.beat(1)
    }
    private func release(_ s: Sitting) { s.session.up(end); s.beat(33) }
    func testCarriedDeadKeepTheirNameAndDoNotFeedAnyone() throws {
        let s = village(), id = try corpse(s), r = s.desk.realm!, gore = r.part(GoreDomain.self)
        let old = try XCTUnwrap(gore.remains.first { $0.body == id })
        lift(s); XCTAssertTrue(r.held.contains(id)); XCTAssertGreaterThan(try XCTUnwrap(r.people.being(id)).place.z, 2)
        XCTAssertFalse(gore.eatBody(id, 1, r)); s.beat(92)
        XCTAssertEqual(gore.remains.first { $0.body == id }?.rot, old.rot)
        XCTAssertNil(gore.nearest([10.5,10.5], within: 50))
        s.desk.requestSave(); s.beat(1)
        let opened = Sitting(opening: try XCTUnwrap(s.desk.takeSaved())); opened.beat(35)
        let restored = try XCTUnwrap(opened.desk.realm), back = try XCTUnwrap(restored.reborn[id])
        XCTAssertEqual(restored.place(back), [24.5,26.5]); XCTAssertTrue(restored.dead.contains(back)); XCTAssertFalse(restored.held.contains(back))
        XCTAssertEqual(restored.part(GoreDomain.self).remains.first?.name, "Ada")
        s.desk.undo(); s.beat(1); s.session.up(end); s.beat(34)
        XCTAssertEqual(r.place(id), [10.5,10.5]); XCTAssertFalse(r.held.contains(id))
        lift(s); s.session.up(end); s.beat(5); s.desk.undo(); s.beat(34)
        XCTAssertEqual(r.place(id), [10.5,10.5]); XCTAssertTrue(r.dead.contains(id))
    }
    func testLandingAndUndoAtGraveInFireAndBesideAHungryWolf() throws {
        for cause in ["grave", "fire", "wolf"] {
            let s = village(), id = try corpse(s), r = s.desk.realm!, g = r.part(GoreDomain.self), i = r.land.index([24.5,26.5])!
            if cause == "grave" {
                let other = try XCTUnwrap(r.create("human", at: [25.5,26.5]) { $0.name = "Bo" })
                r.harm(other, 9999, .crush); s.beat(2); _ = r.wield(Stroke("gore.bury", at: [25.5,26.5], brush: Brush(radius: 0)))
                XCTAssertEqual(g.graves.count, 1)
            }
            lift(s); s.session.up(end); s.beat(31)
            var eater: BodyID?
            if cause == "fire" { r.land.edit(i) { $0.fire = 255 } }
            if cause == "wolf" { let w = try XCTUnwrap(r.create("wolf", at: [25.2,26.5])); r.souls[w]![.food] = 0.05; eater = w }
            s.beat(2); XCTAssertNil(r.souls[id], cause)
            if cause == "grave" { XCTAssertEqual(g.graves.count, 2); XCTAssertTrue(g.graves.values.contains { $0.name == "Ada" }) }
            if cause == "fire" { XCTAssertGreaterThan(r.land[i].char, 100) }
            if let eater { XCTAssertGreaterThan(r.souls[eater]![.food], 0.8); XCTAssertEqual(r.land[i].growth, .bones) }
            s.desk.undo(); s.beat(1)
            let back = try XCTUnwrap(g.remains.first { $0.name == "Ada" }?.body)
            XCTAssertEqual(r.place(back), [10.5,10.5]); XCTAssertTrue(r.dead.contains(back)); XCTAssertFalse(r.held.contains(back))
            if cause == "grave" { XCTAssertEqual(g.graves.count, 1) }
            if let eater { XCTAssertLessThan(r.souls[eater]![.food], 0.2); XCTAssertNotEqual(r.land[i].growth, .bones) }
        }
    }
    func testEggLivingSleeperLooseItemAndBonesFollowOnePointer() throws {
        for k in ["egg", "living", "sleeping", "item", "bones"] {
            let s = village(); s.beat(); let r = s.desk.realm!, a = r.land.index([10.5,10.5])!, b = r.land.index([24.5,26.5])!
            var body: BodyID?, item: Ref?
            if k == "bones" { r.land.edit(a) { $0.growth = .bones } }
            else if k == "item" { item = try XCTUnwrap(r.part(HandDomain.self).make("boots", "copper", .ground(a), r)) }
            else {
                body = try XCTUnwrap(r.create(k == "egg" ? "hen" : "human", at: [10.5,10.5]) { $0.isEgg = k == "egg" })
                if k == "sleeping" { r.afflict(body!, "asleep", for: 30) }
            }
            s.beat()
            if body == nil {
                let shape = try XCTUnwrap(item.flatMap { s.desk.aim.gear[$0] } ?? s.desk.aim.bones[a])
                let box = try XCTUnwrap(shape.boxes.first)
                let p = shape.at + (box.low + box.high) * (shape.scale / 72)
                let d = p.z / (2 * Silhouette.Ray.slope)
                lift(s, from: CGPoint(x: CGFloat(p.x-d)*10,y: CGFloat(p.y-d)*10))
                let parcel = try XCTUnwrap(s.desk.aim.flying.first)
                XCTAssertEqual(parcel.scale, shape.scale)
                XCTAssertEqual(parcel.boxes(), shape.boxes)
                XCTAssertNil(s.desk.aim.bones[a])
            } else { lift(s) }
            if let body { XCTAssertTrue(r.held.contains(body)); XCTAssertGreaterThan(try XCTUnwrap(r.people.being(body)).place.z, 2) }
            else { XCTAssertEqual(s.desk.aim.flying.first?.subject, item.map(Subject.item) ?? .tile(a)); XCTAssertGreaterThan(s.desk.aim.flying.first?.above ?? 0, 2) }
            release(s)
            if let body { XCTAssertEqual(r.place(body), [24.5,26.5]); XCTAssertFalse(r.held.contains(body)); XCTAssertEqual(r.souls[body]?.isEgg, k == "egg") }
            else if let item { XCTAssertEqual(r.items[item]?.holder, .ground(b)) }
            else { XCTAssertNotEqual(r.land[a].growth, .bones); XCTAssertEqual(r.land[b].growth, .bones) }
        }
    }
    func testHandDistinguishesLoopClickAndCancel() async throws {
        let s = village(), dead = try corpse(s), r = s.desk.realm!
        let a = try XCTUnwrap(r.create("human", at: [8,6])), b = try XCTUnwrap(r.create("human", at: [12,6]))
        s.session.down(start); s.session.drag(CGPoint(x: 107,y: 106)); s.session.up(start); s.beat()
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
        XCTAssertEqual(s.session.subject, .being(dead)); s.session.close(); s.desk.choose([a,b]); s.beat()
        lift(s); XCTAssertEqual(r.held, [dead]); s.session.loseFocus(); s.beat(33); XCTAssertTrue(r.held.isEmpty)
        s.desk.wield(Stroke("hand.magnet", at: [7,6])); s.beat(1); XCTAssertEqual(r.held, [a,b])
        var up = Stroke("hand.magnet", at: [10,10], isFirst: false); up.isLast = true; s.desk.wield(up); s.beat(33)
        XCTAssertEqual(r.place(a), [11,10]); XCTAssertEqual(r.place(b), [15,10])
    }
    func testEscapeAndAnInterveningEditKeepSeparateUndos() throws {
        let s = village(), id = try corpse(s), r = s.desk.realm!
        lift(s); s.session.drag(CGPoint(x: 265, y: 265)); XCTAssertTrue(s.session.back())
        s.desk.setLaw("hand.unhurt", true); s.beat(34)
        XCTAssertEqual(r.place(id), [26.5,26.5]); XCTAssertTrue(r.held.isEmpty)
        s.desk.undo(); s.beat(1)
        XCTAssertFalse(r.isLaw("hand.unhurt")); XCTAssertEqual(r.place(id), [26.5,26.5])
        s.desk.undo(); s.beat(1)
        XCTAssertEqual(r.place(id), [10.5,10.5])
        XCTAssertEqual(r.part(GoreDomain.self).remains.first { $0.body == id }?.at, [10.5,10.5])
    }
    func testThrownCorpseTravelsBeyondPointerAndCannotBeDuplicatedAfterDecay() throws {
        let s = village(), id = try corpse(s), r = s.desk.realm!
        s.session.down(start); s.session.drag(CGPoint(x: 185, y: 265)); s.session.drag(end); s.beat(1)
        let ghost = try XCTUnwrap(s.session.aimFrame()?.destination(for: .being(id)))
        XCTAssertGreaterThan(ghost.x, 25.5)
        release(s)
        XCTAssertEqual(r.place(id), [ghost.x,ghost.y])
        let g = r.part(GoreDomain.self), x = try XCTUnwrap(g.remains.first { $0.body == id })
        g.clear(x.id, r)
        XCTAssertNotEqual(r.undo(), "Taken back.")
        XCTAssertNil(r.souls[id]); XCTAssertFalse(g.remains.contains { $0.id == x.id })
    }
    func testBasketPausesTheCursedDeadUntilTheyAreReleased() throws {
        let s = village(); s.beat()
        let r = s.desk.realm!, g = r.part(GoreDomain.self)
        r.setLaw("gore.risen", true)
        let id = try XCTUnwrap(r.create("human", at: [10.5,10.5]))
        r.afflict(id, "cursed", for: 60); r.harm(id, 9999, .crush); s.beat(2)
        let left = try XCTUnwrap(g.stirs.first { $0.body == id }).at - r.time
        _ = r.wield(Stroke("hand.pack", at: [10.5,10.5], brush: Brush(radius: 0)))
        XCTAssertFalse(g.raise(id, into: "skeleton", r))
        s.beat(300)
        XCTAssertTrue(r.dead.contains(id))
        XCTAssertEqual(try XCTUnwrap(g.stirs.first { $0.body == id }).at - r.time, left, accuracy: 0.001)
        _ = r.wield(Stroke("hand.unpack", at: [24.5,26.5]))
        s.beat(300)
        XCTAssertTrue(r.isAlive(id)); XCTAssertEqual(r.souls[id]?.species, "skeleton")
    }
    func testBasketStoresLooseObjectsTogetherAndReleasesThemOnce() throws {
        let s = village(), id = try corpse(s), r = s.desk.realm!, hand = r.part(HandDomain.self)
        let i = try XCTUnwrap(r.land.index([10.5,10.5]))
        let boots = try XCTUnwrap(hand.make("boots","copper",.ground(i),r))
        r.land.edit(i) { $0.growth = .bones }
        _ = r.wield(Stroke("hand.pack", at: [10.5,10.5], brush: Brush(radius: 0)))
        XCTAssertTrue(r.held.contains(id)); XCTAssertNil(r.items[boots]); XCTAssertNotEqual(r.land[i].growth, .bones)
        XCTAssertEqual(hand.basket.count, 3)
        var unpack = Stroke("hand.unpack", at: [24.5,26.5], brush: Brush(radius: 3))
        unpack.amount = 3; _ = r.wield(unpack)
        XCTAssertTrue(hand.basket.isEmpty); XCTAssertFalse(r.held.contains(id)); XCTAssertNotNil(r.items[boots])
        XCTAssertLessThan(simd_distance(try XCTUnwrap(r.place(id)), [24.5,26.5]), 5)
        s.desk.undo(); s.beat(1)
        XCTAssertEqual(hand.basket.count, 3); XCTAssertTrue(r.held.contains(id)); XCTAssertNil(r.items[boots])
        s.desk.undo(); s.beat(1)
        XCTAssertTrue(hand.basket.isEmpty); XCTAssertFalse(r.held.contains(id)); XCTAssertEqual(r.items[boots]?.holder, .ground(i))
        XCTAssertEqual(r.land[i].growth, .bones); XCTAssertEqual(r.place(id), [10.5,10.5])
    }
    func testRealSeveredPieceAndCorpseThroughTheDrawnCamera() throws {
        let w = SpaceTests.Wood(), r = w.r, crowd = try XCTUnwrap(r.people as? CrowdWorld), session = GodSession(desk: w.desk, store: nil)
        // A realm figure: the app supplies the human.
        let id = try XCTUnwrap(r.create("elf", at: [0,0]) { $0.name = "Ada"; $0.isGrown = true })
        crowd.setGore(2); crowd.sever(id, .leftArm, velocity: .zero)
        var piece: CrowdWorld.LoosePart?; crowd.parts { piece = $0 }; let part = try XCTUnwrap(piece)
        let scale: CGFloat = 86, centre = SIMD2<Float>(3,3)
        session.host.project = { p in let q = SIMD2(p.x,p.y) - centre; return CGPoint(x: 240 + CGFloat(q.x-q.y)*scale, y: 330 + CGFloat((q.x+q.y)*Silhouette.Ray.slope-p.z)*scale) }
        session.host.spot = { p in let x = Float((p.x-240)/scale), y = Float((p.y-330)/scale)/Silhouette.Ray.slope; return Spot(ground: centre + SIMD2(y+x,y-x)*0.5) }
        let dest = try XCTUnwrap(session.host.project([3,3,0]))
        func step(_ n: Int = 1) { session.usher.sort(crowd); for _ in 0..<n { w.beat() }; session.refresh() }
        func point(_ id: BodyID, _ row: CrowdBody, _ place: SIMD3<Float>) throws {
            session.host.crowd = { visit in visit(Int(id.index),row,place) }
            let pose = try XCTUnwrap(Silhouette.pose(row)), box = try XCTUnwrap(pose.boxes.first)
            let at = try XCTUnwrap(session.host.project(place + (box.low + box.high) / 72))
            XCTAssertEqual(session.pointed(at)?.seat?.row, Int(id.index)); session.down(at); session.drag(dest); step()
        }
        let arm = CrowdBody(kind: BodyKind.limb.rawValue, posture: Posture.dead.rawValue, health: Part.leftArm.rawValue, generation: UInt8(truncatingIfNeeded: part.id.generation))
        try point(part.id, arm, part.place)
        XCTAssertGreaterThan(try XCTUnwrap(crowd.loosePart(Int(part.id.index))).place.z, 2)
        session.up(dest); step(34)
        XCTAssertLessThan(simd_distance(try XCTUnwrap(crowd.loosePart(Int(part.id.index))).place,[3,3,0]), 0.15)
        r.harm(id, 9999, .crush); step(8)
        let b = try XCTUnwrap(crowd.being(id)); XCTAssertTrue(b.isDead)
        let row = CrowdBody(kind: b.kind.rawValue, posture: b.posture.rawValue, look: b.look, generation: UInt8(truncatingIfNeeded: id.generation))
        try point(id,row,b.place); XCTAssertTrue(r.held.contains(id))
        let high = try XCTUnwrap(crowd.being(id)).place; XCTAssertGreaterThan(high.z, 2)
        try picture("carried", session, row, high, scale)
        session.up(dest); step(35); let low = try XCTUnwrap(crowd.being(id)).place
        XCTAssertLessThan(simd_distance(low,[3,3,0]), 0.2); XCTAssertFalse(r.held.contains(id))
        session.host.crowd = { visit in visit(Int(id.index),row,low) }
        try picture("dropped",session,row,low,scale)
        // The crowd pushes a body inward at the edge; both ghost and remains follow it.
        let edge = SIMD2<Float>(23.98, 2)
        _ = r.wield(Stroke("hand.lift", at: edge, hit: .being(id)))
        let h = r.part(HandDomain.self), target = h.preview(try XCTUnwrap(h.hung.first), velocity: .zero, r)
        XCTAssertLessThan(target.x, edge.x)
        var up = Stroke("hand.lift", at: edge, isFirst: false); up.isLast = true
        _ = r.wield(up); step(34)
        XCTAssertEqual(r.place(id), [target.x,target.y])
        XCTAssertEqual(r.part(GoreDomain.self).remains.first { $0.body == id }?.at, r.place(id))
    }
    private func picture(_ name: String, _ session: GodSession, _ row: CrowdBody, _ place: SIMD3<Float>, _ unit: CGFloat) throws {
        guard let dir = ProcessInfo.processInfo.environment["CGC_STRIP"] else { return }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let frame = try XCTUnwrap(session.aimFrame()), host = session.host, feet = try XCTUnwrap(host.project(place))
        let sprite = try XCTUnwrap(Silhouette.pose(row).flatMap { Silhouette.sprite($0) }), s = unit / 36
        let canvas = Canvas { c,size in
            c.fill(Path(CGRect(origin: .zero,size: size)), with: .color(Color(red: 0.29,green: 0.46,blue: 0.31)))
            for y in -3...6 { for x in -3...6 where (x+y).isMultiple(of: 2) {
                let a = SIMD3(Float(x),Float(y),0); var path = Path(); path.addLines([a,a+[1,0,0],a+[1,1,0],a+[0,1,0]].compactMap(host.project)); path.closeSubpath(); c.fill(path, with: .color(.white.opacity(0.06)))
            } }
            c.draw(Image(decorative: sprite.image, scale: 1).interpolation(.none), in: CGRect(x: feet.x+sprite.offset.x*s, y: feet.y+sprite.offset.y*s, width: CGFloat(sprite.image.width)*s, height: CGFloat(sprite.image.height)*s))
            GodOverlay.drawAim(frame,&c,size,host)
        }.frame(width: 480,height: 420)
        let renderer = ImageRenderer(content: canvas); renderer.scale = 2
        let rep = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
        try XCTUnwrap(rep.representation(using: .png,properties: [:])).write(to: URL(filePath: dir).appending(path: "corpse-\(name).png"))
    }
}
