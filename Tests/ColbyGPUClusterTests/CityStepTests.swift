import XCTest
import WorldSim
@testable import GodWorld
@testable import ColbyGPUCluster

final class CityStepTests: XCTestCase {
    func testHeadlessStrideTableMatchesTheActualShoes() throws {
        let wardrobe = CityWardrobe.shared
        let measured = Figures.measureCity(wardrobe.models, wardrobe.costumes)
        XCTAssertEqual(Set(measured.keys), Set(Figures.headless.keys))
        for (kind, lengths) in measured {
            let expected = try XCTUnwrap(Figures.headless[kind])
            for (build, length) in lengths.enumerated() {
                XCTAssertEqual(length, expected[build % expected.count], "\(kind) build \(build)")
            }
        }
    }
}
