import XCTest
@testable import GodPanel
@testable import GodWorld

final class FamiliesTests: XCTestCase {
    private let powers = Realm.powers
    private lazy var families = Families.all(powers)
    private lazy var byID = Dictionary(uniqueKeysWithValues: powers.map { ($0.id, $0) })

    func testEveryPowerHasExactlyOnePlace() {
        let placed = families.flatMap(\.members)
        XCTAssertEqual(placed.count, Set(placed).count, "a power stands in two families")
        XCTAssertEqual(Set(placed).intersection(Families.elsewhere.keys), [])
        XCTAssertEqual(Set(placed).union(Families.elsewhere.keys), Set(byID.keys))
        XCTAssertEqual(families.count, Set(families.map(\.id)).count)
        for p in powers { XCTAssertEqual(Families.family(of: p.id, in: families) == nil, Families.elsewhere[p.id] != nil, p.id) }
    }

    func testANewPowerGetsItsOwnButtonInItsOwnTab() {
        let new = Power("ruin.brandNew", .ruin, "Bombs", "Brand new", "Nobody grouped it.", .click), all = Families.all(powers + [new])
        let f = Families.family(of: new.id, in: all)
        XCTAssertEqual(f?.members, [new.id]); XCTAssertEqual(f?.tab, .ruin); XCTAssertEqual(f?.name, "Brand new"); XCTAssertEqual(f?.single, true)
        XCTAssertEqual(all.count, families.count + 1)
    }

    func testOnlyMapAndAgeControlsLeaveTheStrip() {
        for p in powers {
            if p.tab == .world && p.group == "Ages" { XCTAssertEqual(Families.elsewhere[p.id], "Ages", p.id) }
            else if p.use == .toggle { XCTAssertEqual(Families.elsewhere[p.id], "Map", p.id) }
            else { XCTAssertNil(Families.elsewhere[p.id], p.id) }
        }
    }

    func testVariantsOfAFamilyAreUsedAlike() throws {
        for f in families {
            let first = try XCTUnwrap(f.members.first.flatMap { byID[$0] })
            for id in f.members { XCTAssertEqual(byID[id]?.use, first.use, "\(id) cannot be used like \(first.id)") }
        }
    }

    func testChangingVariantKeepsTheTargetAndIntent() throws {
        func variants(_ id: String) throws -> [String] { try XCTUnwrap(Families.family(of: id, in: families)).members }
        XCTAssertEqual(try variants("gifts.cure").first, "hand.heal")
        XCTAssertEqual(try variants("hand.copy"), ["hand.copy", "hand.stamp"], "Brush and square stamps have separate clipboards")
        XCTAssertEqual(try variants("land.copy"), ["land.copy", "land.stamp"])
        XCTAssertEqual(Set(try variants("states.war")), ["states.war", "states.ally"])
        XCTAssertFalse(try variants("hand.love").contains("hand.join"), "A village is not a second person")
        XCTAssertFalse(try variants("ruin.bandits").contains("ruin.ratking"), "Crowning nearby rats doesn't summon an invasion")
        for prefix in ["land.seed.", "land.wall", "towns.raise.", "land.plot.", "states.dust.", "gifts.give-"] {
            let ids = powers.map(\.id).filter { $0.hasPrefix(prefix) }
            XCTAssertEqual(Set(try variants(XCTUnwrap(ids.first))), Set(ids), prefix)
        }
    }

    func testHelpAndHarmDoNotShareAButton() {
        let help: Set = ["Blessings", "Healing"], harm: Set = ["Curses", "Illnesses", "Bombs", "Lying in wait", "Nests", "Disasters"]
        for f in families { let groups = Set(f.members.compactMap { byID[$0]?.group })
            XCTAssertTrue(groups.isDisjoint(with: help) || groups.isDisjoint(with: harm), "\(f.name): \(groups)") }
        for p in powers where p.id.hasPrefix("hand.spawn.") || p.group == "Bombs" || p.group == "Lying in wait" {
            let button = Families.family(of: p.id, in: families)
            XCTAssertEqual(button?.members, [p.id], "Keep the picture of \(p.name)")
            if p.id.hasPrefix("hand.spawn.") { XCTAssertEqual(button?.tab, .life, p.id) }
        }
    }

    func testNamesAreShortWholeAndDifferent() {
        for (tab, all) in Dictionary(grouping: families, by: \.tab) { let names = all.map { $0.name.lowercased() }
            XCTAssertEqual(Dictionary(grouping: names) { $0 }.filter { $1.count > 1 }.keys.sorted(), [], "twice in \(tab.rawValue)") }
        for f in families { let names = f.members.compactMap { byID[$0] }.map(Families.short)
            XCTAssertEqual(names.count, Set(names).count, "\(f.name): \(names)"); XCTAssertLessThanOrEqual(f.name.count, 12, f.name); XCTAssertFalse(f.line.isEmpty, f.name) }
        for p in powers where Families.elsewhere[p.id] == nil {
            let n = Families.short(p)
            XCTAssertFalse(n.isEmpty, p.id)
            XCTAssertLessThanOrEqual(n.count, 12, "\(p.id) needs a label: \(n)")
            XCTAssertLessThanOrEqual(n.split(separator: " ").count, 2, n)
            XCTAssertFalse(n.count == 12 && p.name.count > 12 && p.name.hasPrefix(n) && !p.name.hasPrefix(n + " "), "Cut off: \(p.name)")
        }
    }

    func testALongUnknownNameIsCutBetweenWords() {
        XCTAssertEqual(Families.short(Power("x.y", .life, "", "Enormous purple thing", "", .click)), "Enormous")
        XCTAssertEqual(Families.short(Power("x.z", .life, "", "Incomprehensibilities", "", .click)), "Incomprehens")
    }

    func testTabsFitTwoRowsOfEight() {
        for tab in PowerTab.allCases { let all = families.filter { $0.tab == tab }, tools = all.filter { !$0.id.hasPrefix("hand.spawn.") }
            print("\(tab.rawValue): \(powers.filter { $0.tab == tab }.count) before, \(all.count) after, \(tools.count) without creatures")
            if tab != .ruin { XCTAssertLessThanOrEqual(tools.count, 16, tab.rawValue) } }
    }
}
