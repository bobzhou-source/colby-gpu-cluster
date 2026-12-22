import XCTest
@testable import WorldSim

final class SimContractTests: XCTestCase {
    func testAReusedRowDoesNotAnswerForItsPreviousBody() {
        XCTAssertNotEqual(BodyID(index: 4, generation: 1), BodyID(index: 4, generation: 2))
    }

    func testACrowdBodyStaysSixteenBytesForTheGPU() {
        XCTAssertEqual(MemoryLayout<CrowdPose>.stride, 16)
    }
}
