import Foundation
import XCTest
@testable import ColbyGPUCluster

final class CityWindowsTests: XCTestCase {
    func testConcurrentActiveJobsIncreasePressureRegardlessOfProgress() {
        let fewActive = node(gpuCount: 4, jobs: [job(id: "nearly-finished", elapsed: 99, limit: 100)])
        let manyActive = node(gpuCount: 4, jobs: [
            job(id: "early-1", elapsed: 1, limit: 100),
            job(id: "early-2", elapsed: 2, limit: 100),
            job(id: "early-3", elapsed: 3, limit: 100),
        ])
        XCTAssertEqual(CityWindows.runningJobPressure(for: fewActive), 0.25, accuracy: 1e-12)
        XCTAssertEqual(CityWindows.runningJobPressure(for: manyActive), 0.75, accuracy: 1e-12)
    }

    private func node(gpuCount: Int, jobs: [ClusterJob]) -> ClusterNode {
        ClusterNode(
            name: "n15",
            gpuType: "H200",
            profile: "h200",
            vramGB: 141,
            gpuCount: gpuCount,
            state: "alloc",
            status: .busy,
            stateLabel: "Allocated",
            jobs: jobs
        )
    }

    private func job(id: String, elapsed: Int, limit: Int) -> ClusterJob {
        ClusterJob(
            id: id,
            user: "alice",
            name: "train",
            state: "RUNNING",
            elapsedSeconds: elapsed,
            limitSeconds: limit,
            remainingSeconds: limit - elapsed,
            nodeList: "n15",
            reason: ""
        )
    }
}
