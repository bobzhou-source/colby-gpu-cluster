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
        XCTAssertEqual(Set(placed).union(Families.elsewhere.keys).union(Families.twins.keys), Set(byID.keys))
        XCTAssertEqual(families.count, Set(families.map(\.id)).count)
        for p in Families.single(powers) { XCTAssertEqual(Families.family(of: p.id, in: families) == nil, Families.elsewhere[p.id] != nil, p.id) }
        for (old, new) in Families.twins { XCTAssertNotNil(byID[old]); XCTAssertNotNil(Families.family(of: new, in: families)); XCTAssertNil(Families.family(of: old, in: families)) }
    }

    func testANewPowerGetsItsOwnButtonInItsOwnTab() {
        let new = Power("ruin.brandNew", .ruin, "Bombs", "Brand new", "Nobody grouped it.", .click), all = Families.all(powers + [new])
        let f = Families.family(of: new.id, in: all)
        XCTAssertEqual(f?.members, [new.id]); XCTAssertEqual(f?.tab, .ruin); XCTAssertEqual(f?.name, "Brand new"); XCTAssertEqual(f?.single, true)
        XCTAssertEqual(all.count, families.count + 1)
    }

    func testNonToolsHaveADestination() {
        for p in powers {
            if p.tab == .world && p.group == "Ages" { XCTAssertEqual(Families.elsewhere[p.id], "Ages", p.id) }
            else if p.use == .toggle { XCTAssertEqual(Families.elsewhere[p.id], "Map", p.id) }
            else if ["hand.possess", "hand.favourite"].contains(p.id) { XCTAssertEqual(Families.elsewhere[p.id], "Selected", p.id) }
            else { XCTAssertNil(Families.elsewhere[p.id], p.id) }
        }
    }

    func testGesturesStayTogetherInTheOrderExplained() throws {
        let changes: [String: [Power.Use]] = [
            "sky.rain": [.brush, .click], "hand.magnet": [.brush, .sling], "towns.improve": [.click, .brush],
            "states.scheme": [.click, .brush], "ruin.thumper": [.brush, .click], "ruin.whirl": [.click, .hold],
            "ruin.tangle": [.click, .brush], "gore.blood": [.brush, .click]
        ]
        for f in families {
            var gestures: [Power.Use] = []
            for id in f.members {
                let use = try XCTUnwrap(byID[id]?.use)
                if gestures.last != use { gestures.append(use) }
            }
            if let expected = changes[f.id] { XCTAssertEqual(gestures, expected, f.name) }
            else { XCTAssertEqual(gestures.count, 1, "\(f.name) mixes gestures: \(f.members)") }
        }
    }

    func testChangingVariantKeepsTheTargetAndIntent() throws {
        func variants(_ id: String) throws -> [String] { try XCTUnwrap(Families.family(of: id, in: families)).members }
        XCTAssertEqual(try variants("gifts.cure").first, "hand.heal")
        XCTAssertEqual(try variants("hand.copy"), ["hand.copy", "hand.stamp", "land.copy", "land.stamp"], "Keep each clipboard's copy and paste together")
        XCTAssertEqual(Set(try variants("hand.flick")), ["hand.magnet", "hand.pack", "hand.unpack", "hand.flick"])
        XCTAssertEqual(Set(try variants("hand.erase")), ["hand.kill", "hand.erase"])
        XCTAssertEqual(Set(try variants("hand.send")), ["hand.send", "hand.gather"])
        XCTAssertTrue(Set(try variants("sky.rain")).isSuperset(of: ["sky.snow", "sky.raincloud", "sky.snowcloud"]))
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
    }

    func testEachSortHasOneCompleteGrid() throws {
        let spawns = powers.filter { $0.id.hasPrefix("hand.spawn.") }
        let sorts = Dictionary(grouping: spawns, by: \.group)
        let grids = families.filter(\.isCreature)
        XCTAssertEqual(grids.count, sorts.count)
        for (group, kinds) in sorts {
            let button = try XCTUnwrap(Families.family(of: XCTUnwrap(kinds.first).id, in: families))
            XCTAssertEqual(button.tab, .life)
            XCTAssertTrue(button.isCreature, group)
            XCTAssertEqual(Set(button.members), Set(kinds.map(\.id)), group)
            XCTAssertLessThanOrEqual(button.members.count, 64, "The whole \(group) grid should fit")
            print("\(button.name): \(button.members.count)")
        }
        for group in ["Bombs", "Lying in wait"] {
            let ids = powers.filter { $0.group == group }.map(\.id)
            let button = try XCTUnwrap(Families.family(of: XCTUnwrap(ids.first), in: families))
            XCTAssertEqual(Set(button.members), Set(ids), group)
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
        for tab in PowerTab.allCases {
            let buttons = families.filter { $0.tab == tab }
            print("\(tab.rawValue): \(powers.filter { $0.tab == tab }.count) before, \(buttons.count) after")
            XCTAssertLessThanOrEqual(buttons.count, 16, tab.rawValue)
        }
    }
}
