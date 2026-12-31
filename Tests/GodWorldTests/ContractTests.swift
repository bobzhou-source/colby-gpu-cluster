import XCTest
@testable import GodWorld

final class ContractTests: XCTestCase {
    func testEveryPowerIsNamedOnceAndBelongsToItsPart() { var seen = Set<String>()
        for k in Realm.kinds { for p in k.powers { XCTAssertTrue(p.id.hasPrefix(k.name + "."), p.id); XCTAssertTrue(seen.insert(p.id).inserted, "twice: \(p.id)"); XCTAssertTrue(p.icon.isEmpty || p.icon.count == 8 && p.icon.allSatisfy { $0.count == 8 && $0.allSatisfy { Icon.palette[$0] != nil } }, p.id) } }
        XCTAssertEqual(Set(Realm.lawBook.map(\.id)).count, Realm.lawBook.count) }
    func testASavedWorldOpensAsItWas() throws { let a = Trial(); a.run(2); a.r.land.edit(70) { $0.soil = .solder }; let d = try a.r.saved(), b = Trial(seed: 9); try b.r.open(d); XCTAssertEqual(b.r.land[70].soil, .solder); XCTAssertEqual(b.r.time, a.r.time); XCTAssertEqual(b.r.souls.count, a.r.souls.count) }
}
