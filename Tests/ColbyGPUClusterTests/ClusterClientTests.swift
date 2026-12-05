import Foundation
import XCTest
@testable import ColbyGPUCluster

final class ClusterClientTests: XCTestCase {
    func testDefaultArgumentsUseTheHarnessSharedMasterAndKeepalive() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let arguments = SSHCommandRunner.defaultArguments(host: "login.example.edu", script: "echo hi")

        XCTAssertTrue(arguments.contains("BatchMode=yes"))
        XCTAssertTrue(arguments.contains("ConnectTimeout=10"))
        XCTAssertTrue(arguments.contains("ServerAliveInterval=15"))
        XCTAssertTrue(arguments.contains("ServerAliveCountMax=3"))

        XCTAssertTrue(arguments.contains("ControlMaster=auto"))
        XCTAssertTrue(arguments.contains("ControlPersist=8h"))
        let pathIndex = arguments.firstIndex(of: "-S").map { $0 + 1 }
        XCTAssertEqual(pathIndex.map { arguments[$0] }, "\(home)/.ssh/cm-%r@%h:%p")

        XCTAssertEqual(arguments.suffix(3), ["--", "login.example.edu", "echo hi"])
    }
}
