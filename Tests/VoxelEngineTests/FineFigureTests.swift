import XCTest
import Metal
@testable import VoxelEngine

final class FineFigureTests: XCTestCase {
    /// Far more poses than fit pass by the camera. What is kept stays below its limit, and whoever is on screen at the end is served.
    func testUnseenFiguresMakeRoom() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let store = BrickPool(device: device, bake: nil, cache: nil, megabytes: 40) else { throw XCTSkip("no graphics card") }
        let close = CloseFigures(), before = store.residentBytes; var frame = 0
        func crowd(_ k: Int) -> [(id: ModelID, recipe: FineFigure.Recipe)] { (0..<40).map { i in let n = k * 40 + i
            return ("p\(n)", .init(coarse: [Box(low: SIMD3(-2, -3, 0), high: SIMD3(2, 3, 17), color: UInt32(n + 1), material: .matte), Box(low: SIMD3(-3, -3, 17), high: SIMD3(3, 3, 23), color: 0xFFCE9B, material: .matte)], joints: SIMD3(9, 17, 0), seed: n)) } }
        for k in 0..<8 { let people = crowd(k); var served = 0
            for _ in 0..<4000 { frame += 1; served = close.serve(people, store, frame: frame).records.filter { $0 != 0 }.count; store.keep(shown: [], wanted: close.wanted, frame: frame); XCTAssertLessThanOrEqual(close.count, CloseFigures.most); if served == 40 { break }; usleep(2000) }
            XCTAssertEqual(served, 40, "crowd \(k)"); frame += 200 }
        let grown = Double(store.residentBytes - before) / 1_048_576; print("320 finer figures passed by: \(close.count) kept, \(grown) MB more"); XCTAssertLessThanOrEqual(grown, 15)
        close.rest(); XCTAssertTrue(close.wanted.isEmpty); close.empty(); XCTAssertEqual(close.count, 0) }

    /// The same recipe gives the same figure, or the copy kept on disk would never be found again.
    func testAFigureIsMadeTheSameEveryTime() { let r = FineFigure.Recipe(coarse: [Box(low: SIMD3(-2, -3, 0), high: SIMD3(2, 3, 17), color: CrowdCostume.coat, material: .matte), Box(low: SIMD3(-3, -3, 17), high: SIMD3(3, 3, 23), color: 0xFFCE9B, material: .matte)], joints: SIMD3(9, 17, 0), seed: 3)
        XCTAssertEqual(r.boxes(), r.boxes()); XCTAssertGreaterThan(r.boxes().count, r.coarse.count) }
}
