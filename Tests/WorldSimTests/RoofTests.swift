import Foundation
@testable import VoxelEngine
@testable import WorldSim
import XCTest
import simd

/// People on top of the buildings they live in.
final class RoofTests: XCTestCase {
    private static let streets: [SIMD3<Float>] = [[40, 23, 0], [40, 230, 0]]
    private func world(_ box: BoxWorld, threads: Int = 1, survey: Data? = nil) -> CrowdWorld {
        CrowdWorld(solids: box, low: BoxWorld.low, high: BoxWorld.high, streets: Self.streets, seed: 77, capacity: 24_000, threads: threads, survey: survey) }
    /// So many people that the streets cannot take them.
    private func town(_ box: BoxWorld, each: Int = 480, atWork: Int = 60) -> Truth { var t = Truth()
        t.machines = box.plots.enumerated().map { k, p in .init(id: UInt32(k), site: .busy, load: 0.5, residents: each, atWork: atWork, low: p.low, high: p.high) }; return t }
    private func up(_ w: CrowdWorld) -> [Int] { let c = w.store.columns; return (0..<w.store.rows).filter { c.flags[$0].contains(.alive) && RoofView.isUp(c.goal[$0]) } }

    func testRoofsAreLevelWideOpenAndKeepOffTheEdge() {
        let box = BoxWorld(), w = world(box), t = town(box); w.step(SimInput(truth: t)); let v = w.roofs.view; var found = 0
        for k in 0..<40 { for s in 0..<Int(v.count[k]) { let p = v.place(UInt16(k), UInt16(s))!, m = t.machines[k]; found += 1
            XCTAssertGreaterThan(p.z, m.low.z + 1.5); XCTAssertEqual(box.support([p.at.x, p.at.y, p.z + 0.3]).z, p.z, accuracy: 0.05)
            XCTAssertNil(box.trace(from: [p.at.x, p.at.y, p.z + 0.3], to: [p.at.x, p.at.y, p.z + 1.8]), "no headroom")
            for d in [SIMD2<Float>(0.3, 0), [-0.3, 0], [0, 0.3], [0, -0.3]] { XCTAssertEqual(box.support([p.at.x + d.x, p.at.y + d.y, p.z + 0.3]).z, p.z, accuracy: 0.05, "at the edge") }
            XCTAssertFalse(w.paths.portals.connected([p.at.x, p.at.y, p.z], w.spots[w.staff[k].door].at, .person), "a way up from the street") } }
        XCTAssertGreaterThan(found, 1000)
        for s in 0..<w.spotCount { let at = w.spots[s].at, n = w.footing.view.node(w.footing.view.cellOf([at.x, at.y]), at.z); XCTAssertFalse(n >= 0 && w.footing.view.high[n], "a place of the streets on a roof") }
    }

    func testWhoHasNoRoomBelowIsOnTheRoofAndTheNumbersHold() {
        let box = BoxWorld(), w = world(box), t = town(box); var wrong = 0, seated = false, walked = false
        for step in 0..<900 { w.step(SimInput(truth: t)); guard step % 10 == 0 else { continue }
            let c = w.store.columns, r = w.residency(); if r.contains(where: { $0.residents != 480 || $0.inside + $0.outside != 480 || $0.roof > $0.outside }) { wrong += 1 }
            for i in up(w) { if !w.isOnRoof(i) { wrong += 1 }; if c.posture[i] == .seated { seated = true }; if c.posture[i] == .walking { walked = true } } }
        let r = w.residency(), roof = r.reduce(0) { $0 + $1.roof }, waiting = r.reduce(0) { $0 + $1.waiting }
        print("ROOFS \(w.roofs.used) places, \(roof) up, \(waiting) still inside for want of room, fullest \(r.map(\.roof).max() ?? 0)")
        XCTAssertEqual(wrong, 0); XCTAssertGreaterThan(roof, 1000); XCTAssertTrue(seated); XCTAssertTrue(walked)
        for k in 0..<40 { XCTAssertTrue(r[k].waiting < 5 || r[k].roof >= Int(w.roofs.view.count[k]) - 5, "machine \(k): \(r[k]) of \(w.roofs.view.count[k])") }
        var places = Set<UInt32>(); let c = w.store.columns
        for i in up(w) where c.seat[i] <= Seat.last { XCTAssertTrue(places.insert(UInt32(c.goal[i]) << 16 | UInt32(c.seat[i])).inserted, "two on one place") }
    }

    /// More is measured at work: those on the roof go down at once.
    func testTheRoofIsCalledToWorkFirst() {
        let box = BoxWorld(), w = world(box); var t = town(box); for _ in 0..<60 { w.step(SimInput(truth: t)) }
        let k = w.residency().enumerated().max { $0.element.roof < $1.element.roof }!.offset, r = w.residency()[k]
        t.machines[k].atWork = r.inside + min(40, r.roof); w.step(SimInput(truth: t)); w.step(SimInput(truth: t))
        XCTAssertGreaterThanOrEqual(w.residency()[k].inside, t.machines[k].atWork); XCTAssertEqual(w.residency()[k].residents, 480)
    }

    func testTheSameRoofsOnAnyNumberOfThreadsAndFromAFile() {
        let boxes = (0..<3).map { _ in BoxWorld() }, worlds = zip(boxes, [1, 2, 4]).map { world($0, threads: $1) }, t = town(boxes[0])
        for step in 0..<240 { for w in worlds { w.step(SimInput(truth: t)) }; if step % 20 == 0 { XCTAssertEqual(Set(worlds.map(\.stateHash)).count, 1, "step \(step)") } }
        let kept = worlds[0].survey(), again = world(BoxWorld(), survey: kept), fresh = world(BoxWorld()); XCTAssertTrue(again.recalled)
        for _ in 0..<60 { again.step(SimInput(truth: t)); fresh.step(SimInput(truth: t)) }
        XCTAssertEqual(again.residency(), fresh.residency()); XCTAssertEqual(again.roofs.used, fresh.roofs.used); XCTAssertEqual(again.stateHash, fresh.stateHash)
        XCTAssertEqual(again.roofs.version, 0, "looked at roofs the file knows"); XCTAssertGreaterThan(fresh.roofs.version, 0)
        var old = kept; old.withUnsafeMutableBytes { $0.storeBytes(of: SurveyWriter.version - 1, toByteOffset: 8, as: UInt64.self) }
        XCTAssertFalse(world(BoxWorld(), survey: old).recalled, "a file from before there were roofs")
    }

    /// A roof shot away: nobody hangs in the air, and nobody is lost.
    func testALostRoofSendsItsPeopleInside() {
        let box = BoxWorld(), w = world(box), t = town(box); for _ in 0..<60 { w.step(SimInput(truth: t)) }
        let k = (0..<40).max { w.residency()[$0].roof < w.residency()[$1].roof }!, before = w.residency()[k].roof, place = w.roofs.view.place(UInt16(k), 0)!
        box.apply(.box(low: [place.at.x - 6, place.at.y - 6, place.z - 1], high: [place.at.x + 6, place.at.y + 6, place.z + 1], char: false), to: InstanceID(k))
        for _ in 0..<30 { w.step(SimInput(truth: t)) }
        XCTAssertGreaterThan(before, 0); XCTAssertEqual(w.residency()[k].residents, 480); XCTAssertTrue(up(w).allSatisfy { w.isOnRoof($0) })
    }

    func testAWarmStepWithFullRoofsAllocatesNothing() throws {
        let box = BoxWorld(), w = world(box), input = SimInput(truth: town(box)); for _ in 0..<300 { w.step(input) }
        XCTAssertGreaterThan(up(w).count, 1000); XCTAssertEqual(try Allocations.count { for _ in 0..<300 { w.step(input) } }, 0)
    }

    func testAFileWithMorePiecesOfRoofThanAnyCityHasIsRefused() {
        let w = world(BoxWorld()); w.step(SimInput(truth: town(BoxWorld()))); XCTAssertTrue(world(BoxWorld(), survey: w.survey()).recalled)
        w.roofs.homes += Array(repeating: 0, count: 20_000); XCTAssertFalse(world(BoxWorld(), survey: w.survey()).recalled)
    }
}
