import VoxelEngine
import WorldSim
import XCTest
@testable import GodWorld

final class LifeTests: XCTestCase {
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
            let founders = Creature.animals.filter { alive[$0.s.id] != nil }
            XCTAssertTrue(founders.contains { $0.s.diet.contains(.meat) })
            XCTAssertTrue(founders.contains { $0.s.diet.meets(Creature.browse) && !$0.s.diet.contains(.meat) })
            var deaths = 0
            for _ in 0..<(50 * 12) {
                for _ in 0..<Int(Realm.month * 30) {
                    hamlet.walk(1 / 30); r.step(1.0 / 30)
                    for death in r.told where death.event == .died {
                        deaths += 1
                        // Hamlet has no external death feed. A death here must have a matching fatal wound.
                        guard death.who != nil, let cause = death.cause, r.told.contains(where: {
                            $0.event == .hurt && $0.who == death.who && $0.cause == cause && $0.amount > 0
                        }) else { return XCTFail("Seed \(seed) at \(r.time): unexplained death \(death)") }
                    }
                }
                census()
                XCTAssertEqual(r.part(LifeDomain.self).census.filter { $0.value != 0 }, alive, "seed \(seed), month \(r.time / Realm.month)")
            }
            XCTAssertEqual(deaths, r.counts["died", default: 0])
            let hatched = Set(r.souls.compactMap { id, soul in r.isAlive(id) && !soul.isEgg ? soul.species : nil })
            let animals = Creature.animals.filter { hatched.contains($0.s.id) }
            let prey = animals.filter { !$0.s.diet.contains(.meat) && !$0.s.diet.contains(.fish) && $0.s.rank < 5 }
            let predators = animals.filter { $0.s.diet.contains(.meat) && $0.s.rank > 1 }
            print("WILD seed \(seed): prey \(prey.map(\.s.id)), predators \(predators.map(\.s.id)), alive \(alive), deaths \(r.counts.filter { $0.key.hasPrefix("died") })")
            for (kind, count) in peak { XCTAssertLessThanOrEqual(count, Lore.species[kind]!.limit, "seed \(seed): \(kind)") }
        }
    }
}
