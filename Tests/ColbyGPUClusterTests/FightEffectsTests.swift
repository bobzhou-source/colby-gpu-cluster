import XCTest
import simd
import VoxelEngine
import WorldSim
@testable import ColbyGPUCluster

final class FightEffectsTests: XCTestCase {
    private func plumes(_ changes: [SceneChange]) -> [Plume]? { for case let .plumes(p) in changes { return p }; return nil }
    /// A fight is laid over the city's own smoke, never instead of it, and nothing of it stays behind.
    func testAFightLeavesTheCitysPlumesAsTheyWere() throws {
        let smoke = (0..<5).map { Plume(id: UInt64($0), kind: .smoke, base: .zero, reach: [0, 0, 3], radius: [0.1, 0.4], strength: 1, rate: 1) }
        var fight = FightEffects(); XCTAssertEqual(plumes(fight.lay(over: [.plumes(smoke)], at: 0)), smoke)
        XCTAssertTrue(fight.lay(over: [], at: 0.1).isEmpty, "peace sends nothing")
        let volley = (0..<500).map { SimEvent.shot(from: [Float($0), 0, 1], to: [Float($0), 3, 1], hit: $0 % 3 == 0) }
        for step in 0..<30 { fight.add(volley, at: 1 + Double(step) / 30) }
        XCTAssertNil(plumes(fight.lay(over: [], at: 0.9)), "a shot is not seen before its step is drawn")
        let seen = try XCTUnwrap(plumes(fight.lay(over: [], at: 1.01)))
        XCTAssertEqual(Array(seen.prefix(5)), smoke); XCTAssertGreaterThan(seen.count, 5); XCTAssertLessThanOrEqual(seen.count, 5 + FightEffects.limit)
        XCTAssertEqual(Set(seen.map(\.id)).count, seen.count)
        let fewer = Array(smoke.prefix(2)); XCTAssertEqual(plumes(fight.lay(over: [.plumes(fewer)], at: 9)), fewer)
        XCTAssertTrue(fight.lay(over: [], at: 9.1).isEmpty, "and then silence again") }
    /// A piece keeps the size the simulation gave it and the colour of the building it was cut from, also after it has fallen.
    func testAChunkKeepsItsWallsColour() {
        var walls = WallChunks(); walls.note([.put(7, Instance(model: "pavilion:n1:1:large:paint\(0xC68A78):soot0", position: .zero))])
        var rows = [CrowdBody](repeating: .init(), count: 3)
        rows[1] = .init(x: 640, y: 640, z: 320, kind: BodyKind.debris.rawValue, look: 128, generation: 4)
        func dress(_ e: [SimEvent]) -> UInt16 { rows[1].look = 128; rows.withUnsafeMutableBufferPointer { walls.dress($0, 3, e) }; return rows[1].look }
        let brick = UInt16(CityWardrobe.wallTone(0xC68A78)); XCTAssertNotEqual(brick, 0)
        XCTAssertEqual(dress([]) & 255, 0, "not cut yet: no building named")
        let cut = dress([.edit(7, .box(low: [9, 9.5, 5], high: [11, 10.5, 6], char: false))])
        XCTAssertEqual(cut & 255, brick); XCTAssertEqual(Int(cut >> 8), CityWardrobe.chunkSize(2))
        rows[1].z = 0; XCTAssertEqual(dress([]), cut)
        rows[1].generation = 5; XCTAssertEqual(dress([]) & 255, 0, "another piece in the same row") }
}
