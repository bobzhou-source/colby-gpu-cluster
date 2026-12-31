import VoxelEngine
import WorldSim
import XCTest
@testable import GodWorld

final class LifeTests: XCTestCase {
    func person(_ t: Trial, _ x: Float, _ y: Float, _ name: String = "Ada", shape: (inout Soul) -> Void = { _ in }) -> BodyID { let id = t.r.create("human", at: [x, y]) { $0.name = name; $0.isGrown = true }!; shape(&t.r.souls[id]!); t.r.renew(id); return id }
    func horror(_ t: Trial) -> HorrorDomain { t.r.part(HorrorDomain.self) }
    func testDrowningOrigins() { let seed: UInt64 = 3; var victims = [String: Int](); let t = Trial(side: 72, seed: seed), r = t.r, v = r.found(.village, "Hollow") { $0.middle = [36, 36] }; for i in 0..<r.land.tiles.count { let x = i % 72, y = i / 72; r.land.edit(i) { $0.biome = x < 14 ? .reedmarsh : x > 58 ? .frostrack : y < 14 ? .nightGarden : y > 58 ? .fanDunes : .mosswood } }
        func add() { let id = person(t, 26 + r.dice.roll() * 20, 26 + r.dice.roll() * 20, "N\(r.steps)"); r.join(id, .village, v); if r.dice.roll() < 0.2 { r.gain(id, "greedy") } }; for _ in 0..<50 { add() }; let made = person(t, 40, 40, "Vlasta"); r.gain(made, "vampirism"); r.gain(person(t, 30, 40, "Wanda"), "lycanthropy")
        var fewest = 99, seen = Set<String>(), nights = 0
        for _ in 0..<1200 { for _ in 0..<150 {
                t.hamlet.walk(1 / 30); r.step(1.0 / 30)
                for e in r.told where e.event == .died && e.cause == .drowning {
                    guard let id = e.who, let s = r.souls[id], let p = e.at, let i = r.land.index(p) else { continue }
                    let tile = r.land[i]
                    let source = s.statuses["drowning"] != nil ? "submerged" : tile.water > 90 ? "wet" : "dry"
                    let label = "\(s.species) \(r.age) \(source) \(tile.soil)"
                    if victims[label] == nil { print("FIRST", label, p, "water", tile.water, "tags", r.has(id, tag: .hot), "statuses", s.statuses.keys.sorted(), "traits", s.traits.sorted(), "urge", s.urge) }
                    victims[label, default: 0] += 1
                }
            }; let folk = r.souls.keys.filter { r.isAlive($0) && r.has($0, tag: .person) && r.has($0, tag: .living) && horror(t).veins[$0] == nil }.sorted(); fewest = min(fewest, folk.count); for id in r.souls.keys.sorted() where r.isAlive(id) { r.souls[id]![.blood] -= 5 / 240; if r.has(id, tag: .monster) { seen.insert(r.souls[id]!.species); r.souls[id]![.food] -= 0.03 } }; if !horror(t).veins.isEmpty { nights += 1 }
            // Two children a year for ten people, as long as there is room.
            if folk.count < 90 { for _ in folk where r.dice.roll() < 0.2 / 12 { add() } } }
        print("VICTIMS", victims, r.counts.filter { $0.key.hasPrefix("died") }); XCTAssertGreaterThan(r.steps, 0) }
    func testFiftyYearsInTheWild() {
        for seed: UInt64 in [1, 3] {
            var plan = WorldPlan(); plan.side = 128; plan.seed = seed; plan.switches["peoples"] = false
            let hamlet = Hamlet(side: Float(plan.side))
            let r = Realm(land: Land(origin: .zero, width: plan.side, depth: plan.side), people: hamlet, plan: plan)
            r.setLaw("sky.thoughts", false)
            r.begin()
            var peak: [String: Int] = [:], alive: [String: Int] = [:]
            func census() {
                alive.removeAll(keepingCapacity: true)
                for (id, soul) in r.souls where r.isAlive(id) { alive[soul.species, default: 0] += 1 }
                for (kind, count) in alive { peak[kind] = max(count, peak[kind] ?? 0) }
            }
            census()
            XCTAssertFalse(alive.keys.contains { Lore.species[$0]?.isSapient == true })
            for _ in 0..<(50 * 12) {
                for _ in 0..<Int(Realm.month * 30) { hamlet.walk(1 / 30); r.step(1.0 / 30) }
                census()
            }
            let animals = Creature.animals.filter { alive[$0.s.id] != nil }
            let prey = animals.filter { !$0.s.diet.contains(.meat) && !$0.s.diet.contains(.fish) && $0.s.rank < 5 }
            let predators = animals.filter { $0.s.diet.contains(.meat) && $0.s.rank > 1 }
            print("WILD seed \(seed): prey \(prey.map(\.s.id)), predators \(predators.map(\.s.id)), alive \(alive), deaths \(r.counts.filter { $0.key.hasPrefix("died") })")
            XCTAssertGreaterThanOrEqual(prey.count, 5, "seed \(seed)")
            XCTAssertGreaterThanOrEqual(predators.count, 2, "seed \(seed)")
            for (kind, count) in peak { XCTAssertLessThanOrEqual(count, Lore.species[kind]!.limit, "seed \(seed): \(kind)") }
        }
    }
}
