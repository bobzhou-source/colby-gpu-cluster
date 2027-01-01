import AppKit
import simd
import XCTest
import WorldSim
@testable import GodPanel
@testable import GodWorld

/// A small saved game. Construction ends before the player's first input. The two
/// survivors are the last people of their villages; the oldest animal is older still.
@MainActor private enum Valley {
    static func saved() throws -> Data {
        var plan = WorldPlan(); plan.name = "Two Rivers"; plan.shape = .blank; plan.side = 64
        let table = Sitting(plan: plan)
        table.beat()
        let world = try XCTUnwrap(table.desk.realm)
        func settle(_ name: String, _ years: Double, _ place: SIMD2<Float>, _ village: String, _ realm: String, _ tint: UInt32) throws -> BodyID {
            let id = try XCTUnwrap(world.create("human", at: place) {
                $0.name = name; $0.born = -years; $0.isGrown = true
                $0.traits.subtract(["brave", "fireproof", "immortal"])
            })
            let v = world.found(.village, village, by: id) { $0.middle = place }
            let k = world.found(.kingdom, realm, by: id) { $0.seat = v; $0.middle = place; $0.banner.colour = tint }
            world.groups[v]?.parent = k
            world.join(id, .village, v); world.join(id, .kingdom, k)
            for i in world.land.under(place, Brush(radius: 2)) { world.land.owner[i] = v }
            return id
        }
        let ada = try settle("Ada", 22, [23, 19], "Birch", "North", 0xD1493F)
        _ = try settle("Fern", 61, [48, 25], "Willow", "South", 0x3E7BD1)
        _ = try XCTUnwrap(world.create("dog", at: [37, 36]) { $0.name = "Spot"; $0.born = -70 })
        table.hamlet.hurt(ada, 0.995, push: .zero, cause: .hand)
        // With no final losses, Codable omits the optional field just as older saves did.
        let data = try world.saved()
        XCTAssertNil(data.range(of: Data("finalLoss".utf8)))
        return data
    }
}

/// The design's ten-task checklist contains eleven actions. Count each click,
/// key, continuous gesture or text entry once. Simulation and layout aren't input.
@MainActor final class TenTasksTests: XCTestCase {
    @MainActor private final class Player {
        let table: Sitting, session: GodSession, window: PanelTests.PanelWindow, world: Realm
        let ada = CGPoint(x: 230, y: 190), fern = CGPoint(x: 480, y: 250)
        var inputs: [String] = []
        init() throws {
            let t = Sitting(opening: try Valley.saved())
            table = t
            var host = t.session.host
            host.project = { CGPoint(x: CGFloat($0.x * 10), y: CGFloat($0.y * 10)) }
            let g = GodSession(desk: t.desk, host: host, shelf: t.shelf, store: nil)
            session = g
            for _ in 0..<8 { _ = g.usher.step(t.hamlet, truth: Sitting.truth, events: [], dt: 0) }
            g.refresh()
            world = try XCTUnwrap(t.desk.realm)
            XCTAssertFalse(g.view.failedToOpen)
            window = PanelTests.host(g, large: true)
        }
        func id(_ name: String) throws -> BodyID { try XCTUnwrap(world.souls.first { $0.value.name == name }?.key) }
        func kingdom(_ name: String) throws -> Ref { try XCTUnwrap(world.groups.values.first { $0.kind == .kingdom && $0.name == name }?.id) }
        func publish() {
            // A click is resolved against the running population first. Its reply is
            // delivered on the main actor; the next publication carries its page.
            session.usher.sort(table.hamlet)
            window.settle()
            for _ in 0..<8 { _ = session.usher.step(table.hamlet, truth: Sitting.truth, events: [], dt: 0) }
            session.refresh(); window.settle()
        }
        func press(_ label: String) throws {
            inputs.append(label)
            try window.press(label)
            publish()
        }
        func type(_ text: String) throws {
            inputs.append(text)
            try window.type(text)
        }
        func key(_ code: Key.Code) {
            inputs.append(String(describing: code))
            XCTAssertTrue(session.key(Key(code))); window.settle()
        }
        func search(_ text: String) throws {
            key(.char("/")); try type(text); key(.enter)
        }
        func click(_ here: CGPoint) {
            inputs.append("click \(here)"); session.down(here); session.up(here); publish()
        }
        func drag(_ from: CGPoint, _ to: CGPoint, right: Bool = false) {
            inputs.append(right ? "right flick" : "drag")
            if right { session.rightDown(from) } else { session.down(from) }
            session.drag(to); session.up(to); publish()
        }
        func visible(_ label: String) throws -> CGRect {
            let box = try XCTUnwrap(window.controls[label], label)
            XCTAssertTrue(CGRect(origin: .zero, size: window.frame.size).contains(box), label)
            return box
        }
    }
    private func play(_ task: String, limit: Int = 5, _ run: (Player) throws -> Void) throws {
        let p = try Player()
        defer {
            print("PLAYER TASK \(task): \(p.inputs.count) inputs — \(p.inputs.joined(separator: ", "))")
            XCTAssertLessThanOrEqual(p.inputs.count, limit, task)
            p.window.close()
        }
        try run(p)
    }
    func testWhoIsIt() throws {
        try play("Who is it?", limit: 1) { p in
            p.click(p.ada)
            _ = try p.visible("Subject card")
            XCTAssertEqual(p.session.page?.subject, .being(try p.id("Ada")))
            XCTAssertTrue(p.session.page?.title.contains("Ada") == true)
        }
    }
    func testGiveATrait() throws {
        try play("Give a trait") { p in
            let id = try p.id("Ada")
            XCTAssertFalse(p.world.has(id, "brave"))
            p.click(p.ada); try p.press("action.Change"); try p.press("topic.Traits")
            try p.type("Brave"); try p.press("tile.Brave")
            XCTAssertTrue(p.world.has(id, "brave"))
        }
    }
    func testDropTenSheep() throws {
        try play("Drop ten sheep") { p in
            try p.search("10 sheep"); p.click(CGPoint(x: 330, y: 290))
            let sheep = p.world.souls.filter { $0.value.species == "sheep" && p.world.isAlive($0.key) }
            XCTAssertEqual(sheep.count, 10)
            for id in sheep.keys { XCTAssertLessThan(simd_distance(try XCTUnwrap(p.world.place(id)), [33, 29]), 10) }
        }
    }
    func testPaintRiver() throws {
        try play("Paint a river") { p in
            try p.search("Shallows"); p.drag(CGPoint(x: 120, y: 320), CGPoint(x: 480, y: 320))
            for x in 12...48 { XCTAssertEqual(p.world.land[32 * 64 + x].soil, .shallows, "gap at \(x)") }
            XCTAssertFalse(p.world.land[25 * 64 + 30].soil.isSea)
        }
    }
    func testStartWar() throws {
        try play("Start a war") { p in
            let a = try p.kingdom("North"), b = try p.kingdom("South")
            XCTAssertFalse(p.world.isAtWar(a, b))
            try p.search("Start war"); p.drag(p.ada, p.fern)
            XCTAssertTrue(p.world.isAtWar(a, b))
        }
    }
    func testWhoOwnsTheLand() throws {
        try play("Who owns the land?", limit: 2) { p in
            try p.press("Map"); try p.press("map.group.Kingdoms")
            let v = p.session.view
            XCTAssertEqual(v.layer, .kingdoms)
            guard v.zones.count == p.world.land.tiles.count else { return XCTFail("Missing land overlay") }
            for (name, i) in [("North", 19 * 64 + 23), ("South", 25 * 64 + 48)] {
                let id = try p.kingdom(name)
                XCTAssertEqual(p.world.groups[p.world.land.owner[i]]?.parent, id)
                XCTAssertEqual(v.zones[i], p.world.groups[id]?.banner.colour)
                XCTAssertTrue(v.marks.contains { $0.kingdom == id && $0.realmName == name })
            }
            XCTAssertEqual(v.zones[0], 0)
        }
    }
    func testOldestPerson() throws {
        try play("Find the oldest person") { p in
            try p.press("World"); try p.press("book.Lists"); try p.press("order.Most renowned"); try p.press("sort.Oldest person")
            let first = try p.visible("line.Fern"), second = try p.visible("line.Ada")
            XCTAssertLessThan(first.minY, second.minY); XCTAssertNil(p.window.controls["line.Spot"])
            try p.press("line.Fern")
            let people = p.world.souls.filter { Lore.species[$0.value.species]?.isSapient == true }
            let oldest = try XCTUnwrap(people.min { $0.value.born < $1.value.born })
            XCTAssertEqual(p.session.page?.subject, .being(oldest.key))
        }
    }
    func testTurnOffDisasters() throws {
        try play("Turn off disasters") { p in
            p.key(.char("l")); try p.type("disasters")
            for name in ["Natural disasters", "Other disasters"] {
                let law = try XCTUnwrap(Realm.lawBook.first { $0.name == name })
                XCTAssertTrue(p.world.isLaw(law.id))
                try p.press("switch." + name)
                XCTAssertFalse(p.world.isLaw(law.id))
            }
        }
    }
    func testHealWithOneFlick() throws {
        try play("Heal with the wheel", limit: 1) { p in
            let id = try p.id("Ada")
            XCTAssertLessThan(try XCTUnwrap(p.table.hamlet.being(id)).health, 1)
            p.drag(p.ada, CGPoint(x: 370, y: 50), right: true)
            XCTAssertEqual(p.table.hamlet.being(id)?.health, 1)
            XCTAssertFalse(p.session.hasWheel)
        }
    }
    func testReadWhyAVillageVanished() throws {
        try play("Read why a village vanished") { p in
            let id = try p.id("Ada"), v = try XCTUnwrap(p.world.souls[id]?[.village])
            p.world.harm(id, 80, .crush) // A healthy person gets away from one fire.
            try p.search("Fire"); p.click(p.ada)
            for _ in 0..<1200 {
                if p.world.groups[v]?.ended != nil { break }
                _ = p.session.usher.step(p.table.hamlet, truth: Sitting.truth, events: [], dt: 1.0 / 30)
            }
            XCTAssertFalse(p.world.isAlive(id)); XCTAssertNotNil(p.world.groups[v]?.ended)
            p.publish(); try p.press("World")
            let story = try XCTUnwrap(p.world.history.last { $0.subject == .group(v) && $0.text.contains("Birch") && $0.text.contains("fire") && $0.text.contains("last resident") })
            _ = try p.visible("story." + story.text)
        }
    }
    func testMakeANewWorld() throws {
        try play("Make a new world") { p in
            try p.press("World"); try p.press("book.Worlds"); try p.press("New world"); try p.press("Create")
            guard case let .world(plan)? = p.table.starts.first else { return XCTFail("No world started") }
            let next = Desk(map: Land(origin: .zero, width: plan.side, depth: plan.side), plan: plan)
            _ = next.step(Hamlet(side: Float(plan.side)), truth: Sitting.truth, events: [], dt: 0)
            let land = try XCTUnwrap(next.realm).land
            XCTAssertEqual(next.view.plan.name, plan.name); XCTAssertNotEqual(plan.name, p.world.plan.name)
            XCTAssertEqual(land.width, plan.side); XCTAssertTrue(land.tiles.contains { $0.soil != .soil })
        }
    }
}
