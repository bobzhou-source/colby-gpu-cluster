@testable import VoxelEngine
@testable import WorldSim
import XCTest
import simd

/// The cluster changes and the popover closes and opens again while a siege is on.
final class ChangingListTests: XCTestCase {
    /// Machines come and go, all but one and all of them too, jobs start and end, and nobody looks for 0.7, 30 or 90 seconds.
    /// Whoever lives on a listed machine is there all the time.
    func testASiegeWhileMachinesComeAndGoAndNobodyLooks() {
        var longest = 0, climbed = 0, above = 0
        for seed in 1...6 as ClosedRange<UInt64> {
            let box = BoxWorld(), w = CrowdWorld(solids: box, low: BoxWorld.low, high: BoxWorld.high, streets: [[40, 23, 0], [40, 230, 0]], seed: seed, capacity: 24_000), c = w.store.columns; var draws = seed &* 0x9E37_79B9_7F4A_7C15
            func draw(_ n: Int) -> Int { draws = draws &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int((draws >> 33) % UInt64(n)) }
            func town(_ n: Int) -> Truth { var t = Truth()
                t.machines = box.plots.prefix(n).enumerated().map { k, p in let people = 250 + draw(4) * 50; return .init(id: UInt32(k), site: .busy, load: 0.5, residents: people, atWork: draw(80), low: p.low, high: p.high) }
                guard n > 0 else { return t }
                t.held = (0..<3).map { .init(job: UInt64(100 + draw(9)) * 10 + UInt64($0), machine: UInt32(draw(n)), gigabytes: 40, mine: $0 == 0) }; t.waiting = [.init(job: 9, gigabytes: 160, mine: true)]; return t }
            func check(_ t: Truth, _ when: String) { let r = w.residency(); longest += 1
                XCTAssertEqual(r.map(\.residents), t.machines.map(\.residents), "seed \(seed), \(when)"); XCTAssertEqual(r.reduce(0) { $0 + $1.inside + $1.outside }, t.machines.reduce(0) { $0 + $1.residents }, "seed \(seed), \(when)")
                XCTAssertEqual((0..<w.store.rows).filter { c.flags[$0].contains(.alive) && c.home[$0] != Store.none }.count, t.machines.reduce(0) { $0 + $1.residents }, "people of no machine: seed \(seed), \(when)") }
            func run(_ t: Truth, _ steps: Int, _ cues: [Cue] = []) { for k in 0..<steps { w.step(SimInput(truth: t, cues: k == 0 ? cues : [])); for case let .edit(id, e) in w.events { box.apply(e, to: id) }
                for i in 0..<w.store.rows where c.flags[i].contains(.alive) && c.home[i] == Store.none { if w.life.minds[i].act == .climb { climbed += 1 }; if RoofView.isUp(c.goal[i]), Life.isArmed(c.kind[i]) { above += 1 } } } }
            var t = town(40); run(t, 60); check(t, "at first")
            for (turn, n) in [40, 27, 40, 1, 40, 0, 33, 40, 12, 40].enumerated() {
                // The siege is where people are on a roof, the last machine of the list if it has any: that one goes first.
                let r = w.residency(); if let k = r.indices.last(where: { r[$0].roof > 30 && w.staff[$0].door >= 0 }) ?? r.indices.last(where: { w.staff[$0].door >= 0 }) { run(t, 1, [.outbreak(at: w.spots[w.staff[k].door].at, count: 200)]) }
                run(t, 90 + draw(200)); check(t, "turn \(turn), before")
                if turn % 2 == 0 { t = town(n); run(t, 1 + draw(40)); check(t, "turn \(turn), \(n) machines") }
                else { t = town(n) }                                                        // It changed while nobody looked.
                w.wake(after: [0.7, 30, 90][draw(3)], input: SimInput(truth: t)); for case let .edit(id, e) in w.events { box.apply(e, to: id) }; check(t, "turn \(turn), awake again")
            }
            t = town(40); run(t, 150); check(t, "at the end")
        }
        print("changing list: \(longest) looks, \(climbed) steps on a wall, \(above) steps of soldiers on roofs"); XCTAssertGreaterThan(climbed, 0); XCTAssertGreaterThan(above, 0)
    }
}
