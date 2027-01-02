import XCTest
import GodPanel
import WorldSim
@testable import GodWorld

final class HospitalityTests: XCTestCase {
    private func person(_ r: Realm, _ name: String, _ x: Float, _ traits: Set<String> = []) throws -> BodyID {
        try XCTUnwrap(r.create("human", at: [x, 20]) {
            $0.born = -28; $0.name = name; $0.traits = traits; $0.isGrown = true; $0[.food] = 0.9
        })
    }

    func testTheNextPersonCanShareAfterARefusalAndTheGuestCanRepayIt() throws {
        let t = Trial(), r = t.r, states = r.part(StatesDomain.self)
        let keeper = try person(r, "Tam", 20, ["greedy", "wicked"]), guest = try person(r, "Sal", 21)
        let friend = try person(r, "May", 23, ["generous", "kindhearted"])
        let v = r.found(.village, "Rill", by: keeper), culture = r.found(.culture, "The Door", by: keeper)
        r.setTrait(culture, "closedhouse", true); r.groups[v]!.numbers["culture"] = Double(culture)
        for id in [keeper, friend] { r.join(id, .village, v); r.join(id, .culture, culture) }
        r.groups[v]!.goods[.bread] = 1; r.souls[guest]![.food] = 0.12; r.souls[friend]!.friend = guest
        states.hospitalityMonth(v, [friend, keeper], r)
        XCTAssertGreaterThan(r.souls[guest]![.food], 0.4); XCTAssertEqual(r.groups[v]!.goods[.bread], 0)
        XCTAssertLessThan(r.regard(guest, keeper), 0); XCTAssertLessThan(r.regard(keeper, friend), 0)
        XCTAssertEqual(r.souls[guest]?.memories.last(where: { $0.event == .gave })?.other, friend)
        let strip = ProcessInfo.processInfo.environment["CGC_STRIP"]
        let folder = (strip.map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory).appending(path: UUID().uuidString)
        let shelf = Shelf(folder: folder)
        defer { if strip == nil { try? FileManager.default.removeItem(at: folder) } }
        let header = KeptWorld(name: "Rill", date: .now, year: r.years, souls: r.souls.count, age: r.age, shape: .blank)
        try shelf.save(header, city: nil, world: r.saved())
        let (kept, land) = try Realm.read(shelf.open(header).world), next = Trial(seed: 2), world = next.r
        let extra = try XCTUnwrap(next.hamlet.spawn(.hen, at: .zero, look: 0)); next.hamlet.remove(extra)
        try world.open(kept, land)
        let host = try XCTUnwrap(world.souls.first { $0.value.name == "Sal" }?.key)
        let traveller = try XCTUnwrap(world.souls.first { $0.value.name == "May" }?.key)
        XCTAssertNotEqual(traveller, friend)
        XCTAssertEqual(world.souls[host]?.memories.last(where: { $0.event == .gave })?.other, traveller)
        let w = world.found(.village, "Upper Rill", by: host); world.join(host, .village, w); world.join(host, .culture, culture)
        world.groups[w]!.numbers["culture"] = Double(culture); world.groups[w]!.goods[.bread] = 1
        world.souls[traveller]![.food] = 0.12; world.gain(host, "greedy"); world.gain(host, "wicked")
        world.part(StatesDomain.self).hospitalityMonth(w, [host], world)
        XCTAssertGreaterThan(world.souls[traveller]![.food], 0.4); XCTAssertEqual(world.groups[w]!.goods[.bread], 0)
    }

    func testNoFoodAppearsAtADistanceOrFromSeedOrFromASleepingHost() throws {
        let t = Trial(), r = t.r, states = r.part(StatesDomain.self)
        let host = try person(r, "Dee", 20, ["generous"]), stranger = try person(r, "Bea", 31)
        let v = r.found(.village, "Rill", by: host); r.join(host, .village, v); r.souls[stranger]![.food] = 0.08
        r.groups[v]!.goods[.bread] = 1; states.hospitalityMonth(v, [host], r)
        XCTAssertEqual(r.groups[v]!.goods[.bread], 1)
        t.hamlet.place(stranger, at: [21, 20, 0]); r.afflict(host, "asleep", for: 10)
        states.hospitalityMonth(v, [host], r); XCTAssertEqual(r.groups[v]!.goods[.bread], 1)
        r.cure(host, "asleep"); r.groups[v]!.goods = [:]; r.groups[v]!.numbers["seed"] = 4
        states.hospitalityMonth(v, [host], r); XCTAssertEqual(r.groups[v]!.numbers["seed"], 4)
        XCTAssertEqual(r.souls[stranger]![.food], 0.08); XCTAssertTrue(r.souls[stranger]!.memories.isEmpty)
    }
}
