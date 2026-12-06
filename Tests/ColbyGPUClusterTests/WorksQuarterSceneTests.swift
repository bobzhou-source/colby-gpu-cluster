import XCTest
@testable import ColbyGPUCluster

final class WorksQuarterSceneTests: XCTestCase {
    func testDrawerSuppressesLiveTimelineEvenWhenItsWindowIsVisible() {
        XCTAssertEqual(CityRenderUpdatePolicy(isWindowVisible: true, isObscured: true), .frozenCanvases)
        XCTAssertEqual(CityRenderUpdatePolicy(isWindowVisible: true, isObscured: false), .liveTimelines)
    }

    func testCameraFlightInterpolatesScaleAndPanThenSettlesOnDestination() {
        let from = CityCamera(scale: 0.5, translation: CGSize(width: 40, height: 220))
        let to = CityCamera(scale: 1.8, translation: CGSize(width: 180, height: -80))
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let flight = CityCameraFlight(from: from, to: to, start: start)
        XCTAssertEqual(flight.camera(at: start.addingTimeInterval(-1)), from)
        let mid = flight.camera(at: start.addingTimeInterval(CityCameraFlight.duration / 2))
        XCTAssertEqual(mid.scale, 1.15, accuracy: 0.0001)
        XCTAssertEqual(mid.translation.width, 110, accuracy: 0.0001)
        XCTAssertEqual(mid.translation.height, 70, accuracy: 0.0001)
        XCTAssertEqual(flight.camera(at: start.addingTimeInterval(1)), to)
    }

    @MainActor
    func testCPUOnlyPublicFallbackKeepsCountsButStripsJobDetails() async {
        var page = CityRenderHarness.civicSnapshot()
        page.nodes.removeAll()
        page.pending.removeAll()
        let response = page
        let store = ClusterStore(fetchSnapshot: { source in
            guard !source.usesSSH else { throw CocoaError(.fileReadUnknown) }
            return response
        })
        let config = RefreshConfiguration(source: .ssh(host: "offline-fixture"), enabled: false, interval: 60,
                                          fallbackToStatusPage: true, preferHubSocket: false)
        await store.configureRefresh(config)?.value
        XCTAssertTrue(store.isStatusPageFallback)
        XCTAssertEqual(store.snapshot.cpuNodes.map(\.name), page.cpuNodes.map(\.name))
        XCTAssertTrue(store.snapshot.cpuNodes.allSatisfy { $0.jobs.isEmpty })
        XCTAssertTrue(store.snapshot.cpuPending.isEmpty)
        XCTAssertEqual(store.snapshot.totalGPUs, 0)
    }
}
