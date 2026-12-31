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

    func testAStaleIDInTheTablesIsFound() {
        XCTAssertEqual(Set(Families.labels.keys).subtracting(byID.keys), [], "labels for powers that do not exist")
        for f in families { XCTAssertNotNil(byID[f.id], "the first listed power of \(f.name) does not exist") }
    }

    /// One gesture for the whole family, unless it begins with a window to fill in and its line says so.
    func testVariantsOfAFamilyAreUsedAlike() {
        let mixed: Set = ["hand.made", "gifts.teach"]
        for f in families { let uses = f.members.compactMap { byID[$0]?.use }
            if mixed.contains(f.id) { XCTAssertEqual(uses.first, .basket, f.name); XCTAssertTrue(uses.dropFirst().allSatisfy { $0 == .brush }, f.name); XCTAssertTrue(f.line.contains("first"), f.name) }
            else { XCTAssertTrue(uses.allSatisfy { $0 == uses.first }, "\(f.name) mixes gestures: \(f.members)") } }
    }

    func testHelpAndHarmDoNotShareAButton() {
        let help: Set = ["Blessings", "Healing"], harm: Set = ["Curses", "Illnesses", "Bombs", "Lying in wait", "Nests", "Disasters"]
        for f in families { let groups = Set(f.members.compactMap { byID[$0]?.group })
            XCTAssertTrue(groups.isDisjoint(with: help) || groups.isDisjoint(with: harm), "\(f.name): \(groups)") }
        for f in families where !f.single { XCTAssertFalse(f.members.contains { $0.hasPrefix("hand.spawn.") }, "a creature's picture is the point") }
    }

    func testNamesAreShortWholeAndDifferent() {
        for (tab, all) in Dictionary(grouping: families, by: \.tab) { let names = all.map { $0.name.lowercased() }
            XCTAssertEqual(Dictionary(grouping: names) { $0 }.filter { $1.count > 1 }.keys.sorted(), [], "twice in \(tab.rawValue)") }
        for f in families { let names = f.members.compactMap { byID[$0] }.map(Families.short)
            XCTAssertEqual(names.count, Set(names).count, "\(f.name): \(names)"); XCTAssertLessThanOrEqual(f.name.count, 12, f.name); XCTAssertFalse(f.line.isEmpty, f.name) }
        for p in powers where Families.elsewhere[p.id] == nil { let n = Families.labels[p.id] ?? p.name
            XCTAssertLessThanOrEqual(n.count, 12, "\(p.id) needs a label: \(n)"); XCTAssertFalse(Families.short(p).isEmpty, p.id) }
    }

    func testALongUnknownNameIsCutBetweenWords() {
        XCTAssertEqual(Families.short(Power("x.y", .life, "", "Enormous purple thing", "", .click)), "Enormous")
        XCTAssertEqual(Families.short(Power("x.z", .life, "", "Incomprehensibilities", "", .click)), "Incomprehens")
    }

    func testTabsFitTwoRowsOfEight() {
        for tab in PowerTab.allCases { let all = families.filter { $0.tab == tab }, tools = all.filter { !$0.id.hasPrefix("hand.spawn.") }
            print("TABLE \(tab.rawValue): \(powers.filter { $0.tab == tab }.count) before, \(all.count) after, \(tools.count) without creatures")
            for f in tools { print("TABLE   \(f.name): \(f.members.compactMap { byID[$0] }.map(Families.short).joined(separator: ", "))") }
            if tab != .ruin { XCTAssertLessThanOrEqual(tools.count, 16, tab.rawValue) } }
    }
}
