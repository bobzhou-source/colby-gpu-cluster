import XCTest
import simd
import WorldSim
@testable import GodWorld

/// What the whole world hears, what only stays with whoever it concerns, and how people are spoken of.
final class ChronicleTests: XCTestCase {
    private func person(_ t: Trial, _ name: String, _ x: Float, _ y: Float, _ more: @escaping (inout Soul) -> Void = { _ in }) -> BodyID {
        t.r.create("human", at: [x, y]) { s in s.name = name; s.traits = []; s.born = -25; s.isGrown = true; more(&s) }!
    }
    private func news(_ r: Realm) -> [String] { r.history.filter(\.isNews).map(\.text) }
    private func shown(_ r: Realm) -> [String] {
        r.part(TalesDomain.self).history(r).flatMap(\.blocks).flatMap { block -> [String] in if case let .lines(lines) = block { lines.map(\.label) } else { [] } }
    }

    func testWhatConcernsOnePersonStaysWithThem() throws {
        let t = Trial(), r = t.r, ann = person(t, "Ann", 20, 20), town = r.found(.village, "Moss Hollow", by: ann)
        r.record("Ann swept the step.", of: .being(ann), as: .own, also: town)
        XCTAssertEqual(r.history.last?.text, "Ann swept the step."); XCTAssertEqual(r.history.last?.isNews, false)
        XCTAssertFalse(shown(r).contains("Ann swept the step."))
        XCTAssertTrue(try XCTUnwrap(r.groups[town]).milestones.contains { $0.text == "Ann swept the step." })
        r.souls[ann]!.isFavourite = true
        r.record("Ann swept the step again.", of: .being(ann), as: .own)
        XCTAssertTrue(shown(r).contains("Ann swept the step again.")); XCTAssertEqual(r.history.last?.section, .favourites)
    }

    func testAnOldJokeIsToldToTheWorldOnce() throws {
        let t = Trial(), r = t.r, a = person(t, "Ann", 20, 20), b = person(t, "Bo", 24, 20)
        r.record("Ann whistled.", of: .being(a), as: .first("test.whistle")); r.record("Bo whistled.", of: .being(b), as: .first("test.whistle"))
        XCTAssertTrue(news(r).contains("Ann whistled.")); XCTAssertFalse(news(r).contains("Bo whistled."))
        let (saved, _) = try Realm.read(r.saved())
        XCTAssertEqual(saved.history.map(\.isNews), r.history.map(\.isNews)); XCTAssertEqual(saved.counts["told.test.whistle"], 1)
        let old = try JSONDecoder().decode(Happening.self, from: Data(#"{"year":2,"text":"Rain fell.","section":"Places","colour":0}"#.utf8))
        XCTAssertTrue(old.isNews)
    }

    func testALongStoryKeepsItsNewsAndDropsWhatWasPrivate() {
        let t = Trial(), r = t.r, a = person(t, "Ann", 20, 20)
        r.record("The first kingdom was founded.")
        for n in 0..<3200 { r.record("Ann sneezed \(n).", of: .being(a), as: .own) }
        XCTAssertLessThanOrEqual(r.history.count, 3000); XCTAssertTrue(news(r).contains("The first kingdom was founded."))
        XCTAssertEqual(r.history.last?.text, "Ann sneezed 3199.")
    }

    func testNobodyIsSomebodyWhileYouCanSeeThem() {
        let t = Trial(), r = t.r, zombie = r.create("zombie", at: [20, 20])!, elf = r.create("elf", at: [22, 20]) { $0.name = "Ilia" }!
        r.souls[zombie]!.name = ""
        XCTAssertEqual(r.say(zombie), "a zombie"); XCTAssertEqual(r.part(StatesDomain.self).called(zombie, r), "a zombie"); XCTAssertEqual(r.say(elf), "Ilia")
        XCTAssertEqual(TalesDomain.article("unicorn"), "a unicorn"); XCTAssertEqual(TalesDomain.article("orc"), "an orc")
        r.record("\(r.say(zombie)) waved."); XCTAssertEqual(r.history.last?.text, "A zombie waved.")
    }

    func testAKingKilledByAMonsterKnowsByWhat() {
        let t = Trial(), r = t.r, king = person(t, "Hii", 20, 20), land = r.found(.kingdom, "Umbrella Land", by: king), zombie = r.create("zombie", at: [22, 20])!
        r.souls[zombie]!.name = ""
        r.join(king, .kingdom, land); r.part(StatesDomain.self).crown(king, land, r); t.run(0.1); XCTAssertEqual(r.souls[king]?.office, "king")
        r.harm(king, 1e5, .claw, by: zombie); t.run(0.2)
        XCTAssertTrue(news(r).contains("A zombie killed Hii, king of Umbrella Land."), "\(news(r).suffix(6))")
    }

    func testAStrayShotNamesBothAndHerdsSwearNothing() {
        let t = Trial(), r = t.r, archer = person(t, "Ann", 20, 20), child = person(t, "Tom", 22, 20) { $0.isGrown = false }, calf = r.create("cow", at: [24, 20]) { $0.isGrown = false }!
        let herd = r.found(.family, "Herd"); r.join(calf, .family, herd)
        for _ in 0..<60 { r.stray(calf, by: archer, camp: 0, at: SIMD3(24, 20, 0)) }
        XCTAssertFalse(r.history.contains { $0.text.contains("stray shot") }, "\(r.history.suffix(3).map(\.text))")
        r.stray(child, by: archer, camp: 0, at: SIMD3(22, 20, 0))
        let told = r.history.filter { $0.text.contains("stray shot") }
        XCTAssertEqual(told.count, 1); XCTAssertFalse(told.contains { $0.text.lowercased().contains("somebody") })
        XCTAssertTrue(told.allSatisfy { $0.text.contains("Ann") && $0.text.contains("Tom") })
    }

    func testPeopleAreNotCalledLikeFamiliesAndHousesAreSaidOnce() {
        var d = Dice(seed: 9)
        for species in Naming.peoples.keys.sorted() { for _ in 0..<12 {
            let recipes = Naming.recipes(for: species, &d), sounds = Sounds.sets[Naming.people(species).sounds]
            for kind in GroupKind.allCases {
                guard let recipe = recipes[kind.rawValue] else { continue }
                let name = Naming.make(recipe, sounds, &d), words = name.split(separator: " ")
                XCTAssertFalse(zip(words, words.dropFirst()).contains { $0 == $1 }, "\(kind): \(name)")
                guard [.family, .clan, .religion].contains(kind) else { continue }
                XCTAssertFalse(name.contains(" Of ") || name.contains(" The "), name)
                if kind == .clan { XCTAssertFalse(name.hasPrefix("House") || name.hasPrefix("Of "), name) }
                if kind == .religion, recipes[kind.rawValue]!.last!.contains("Prompt") { XCTAssertTrue(recipes[kind.rawValue]!.last!.split(separator: "/").contains { name.hasSuffix($0) }, name) }
            }
        } }
        XCTAssertEqual(Naming.make(["Rock", "*space", "rock"], Sounds.sets[0], &d), "Rock")
        XCTAssertEqual(Naming.make(["Rock", "*again"], Sounds.sets[0], &d), "Rock Rock", "a recipe that asks for it gets it")
        let t = Trial(), r = t.r, states = r.part(StatesDomain.self)
        XCTAssertEqual(states.house(r.found(.clan, "Harp"), r), "House Harp")
        XCTAssertEqual(states.house(r.found(.clan, "House Harp"), r), "House Harp")
        XCTAssertEqual(states.house(r.found(.clan, "Of The Leaf"), r), "the House of the Leaf")
    }

    func testKrampusHasMoreThanOneNameOnHisList() {
        let t = Trial(), r = t.r, gore = r.part(GoreDomain.self), horror = r.part(HorrorDomain.self)
        r.setLaw("horror.visitors", true); r.setLaw("body.oddmakes", false)
        let bad = (0..<5).map { n in person(t, "N\(n)", 20 + Float(n) * 3, 30) }, good = (0..<8).map { n in person(t, "G\(n)", 20 + Float(n) * 3, 40) }
        // Newcomers draw a character of their own in their first second. Only then is it known who is on the list.
        t.run(2)
        for id in bad + good { r.souls[id]!.traits = bad.contains(id) ? ["greedy"] : []; r.souls[id]!.statuses = [:]; r.renew(id) }
        XCTAssertTrue(bad.allSatisfy { horror.naughty($0, r) }); XCTAssertFalse(good.contains { horror.naughty($0, r) })
        for _ in 0..<16 {
            t.run(0.04); gore.count(r); horror.visit(r)
            for id in r.souls.keys.sorted() where r.souls[id]?.species == "krampus" { r.erase(id) }
        }
        let visits = r.history.filter { $0.text.hasPrefix("Krampus came looking for") }
        XCTAssertEqual(visits.count, 16); XCTAssertEqual(visits.filter(\.isNews).count, 1)
        XCTAssertGreaterThan(Set(visits.compactMap(\.subject)).count, 1, "always the same door"); XCTAssertTrue(visits.allSatisfy { v in bad.contains { v.subject == .being($0) } })
    }
}
