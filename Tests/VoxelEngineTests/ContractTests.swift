import XCTest
@testable import VoxelEngine

final class ContractTests: XCTestCase {
    func testMaterialsKeepTheirBakedNumbers() {
        // Baked files store raw values; renumbering would repaint the world.
        XCTAssertEqual(Material.allCases.map(\.rawValue), Array(0..<UInt8(Material.allCases.count)))
    }
}
