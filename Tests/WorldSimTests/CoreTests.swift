import XCTest
import simd
import VoxelEngine
@testable import WorldSim

final class CoreTests: XCTestCase {
    func testAHandleNeverNamesALaterBody() {
        let store = Store(capacity: 512), draw = Keyed(seed: 7)
        var held: [BodyID] = [], gone: [BodyID] = [], seen = Set<BodyID>()
        for step in 0..<20_000 {
            if held.isEmpty || (held.count < 512 && draw.unit(0, 0, UInt64(step), .spawn) < 0.52) {
                guard let id = store.spawn(.civilian, at: .zero, height: 0) else { return XCTFail("table full at \(held.count)") }
                XCTAssertTrue(seen.insert(id).inserted, "\(id) was handed out twice")
                XCTAssertNotEqual(id.generation & 255, 0)
                held.append(id)
            } else {
                let id = held.remove(at: Int(draw.bits(0, 0, UInt64(step), .turn) % UInt64(held.count)))
                store.remove(id); store.remove(id); gone.append(id)
            }
        }
        XCTAssertEqual(store.live, held.count)
        XCTAssertTrue(held.allSatisfy(store.contains))
        XCTAssertFalse(gone.contains(where: store.contains))
    }
}
