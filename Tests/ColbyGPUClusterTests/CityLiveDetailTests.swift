import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import ColbyGPUCluster

@MainActor final class CityLiveDetailTests: XCTestCase {
    func testWindowFillFractionUsesTheMostCompleteKnownJobAndDefaultsToZero() {
        let runningNode = node(jobs: [
            job(id: "running-low", elapsed: 15, limit: 100),
            job(id: "running-high", elapsed: 90, limit: 100),
            job(id: "unbounded", elapsed: nil, limit: nil),
        ])

        XCTAssertEqual(windowFillFraction(for: runningNode), 0.9, accuracy: 1e-12)
        XCTAssertEqual(windowFillFraction(for: node(jobs: [])), 0)
        XCTAssertEqual(windowFillFraction(for: node(jobs: [job(id: "unbounded", elapsed: nil, limit: nil)])), 0)
    }

    func testQueueCarCountHasOneCarForEveryPendingJob() {
        let snapshot = CityRenderHarness.colbySnapshot()
        let scape = CityScape.build(snapshot: snapshot)
        let paths = CitySceneStaticPaths(scape: scape)
        let director = CityWorldSimulation()
        let date = snapshot.generatedAt
        for jobs in [(1...5).map { pending(id: String($0)) }, []] {
            director.reconcile(scape: scape, date: date, reduceMotion: true, pending: jobs)
            let frame = director.frame(scape: scape, staticPaths: paths, date: date, band: .street, reduceMotion: true)
            XCTAssertEqual(frame.vehicles.queue.map(\.id), jobs.map { "commuter-\($0.id)" })
        }
    }

    func testJobPlateLinesExcludeNonRunningJobs() {
        XCTAssertEqual(CityRenderer.jobPlateLines(node: node(jobs: [
            job(id: "queued", state: "PENDING"),
            job(id: "completed", state: "COMPLETED"),
        ])), [])
    }

    func testJobPlateLinesFormatRunningJobWithRemainingTime() {
        XCTAssertEqual(CityRenderer.jobPlateLines(node: node(jobs: [
            job(id: "job-1", elapsed: 120, limit: 600, remaining: 480),
        ])), ["job-1 alice · 2m · 8m left"])
    }

    func testJobPlateLinesUsesNoWallForUnboundedRunningJob() {
        XCTAssertEqual(CityRenderer.jobPlateLines(node: node(jobs: [
            job(id: "job-1", elapsed: nil, limit: nil, remaining: nil),
        ])), ["job-1 alice · 0m · no wall"])
    }

    func testJobPlateLinesLimitsRunningJobsAndReportsOverflow() {
        XCTAssertEqual(CityRenderer.jobPlateLines(node: node(jobs: [
            job(id: "job-1"),
            job(id: "job-2"),
            job(id: "job-3"),
        ])), [
            "job-1 alice · 1s · 9s left",
            "job-2 alice · 1s · 9s left",
            "+1 more",
        ])
    }
    func testCommuterQueueAnchorsExtendOnTheInboundShoulder() {
        let anchors = CityVehicleSystem.queueAnchors(count: 6)

        XCTAssertEqual(anchors.count, 6)
        let truck = CityScale.Vehicle.serviceTruck
        for anchor in anchors {
            XCTAssertGreaterThan(anchor.x - truck.width / 2, CityBridge.deck.minX + CityBridge.walkwayWidth)
            XCTAssertGreaterThan(CityBridge.centerX - (CityRoadNetwork.commuteLaneEntry.x + truck.width / 2),
                                 CityRoadNetwork.boulevardPaintHalfWidth)
            XCTAssertLessThan(anchor.x + truck.width / 2, CityRoadNetwork.commuteLaneEntry.x - truck.width / 2)
        }
        for (first, next) in zip(anchors, anchors.dropFirst()) {
            XCTAssertGreaterThan(first.y - next.y, truck.length)
            XCTAssertLessThan(first.y, CityRoadNetwork.commuteEntry.y)
        }
    }

    func testSceneDimmingMapsEveryFreshnessStateExactly() {
        XCTAssertEqual(sceneDimming(for: .fresh), 0)
        XCTAssertEqual(sceneDimming(for: .refreshing), 0)
        XCTAssertEqual(sceneDimming(for: .stale), 0.35)
        XCTAssertEqual(sceneDimming(for: .unavailable), 1)
    }
    func testStoreRefreshStateUsesLoadingErrorAgeAndRefreshingFacts() {
        let now = Date(timeIntervalSince1970: 10_000)
        let store = ClusterStore()
        XCTAssertEqual(store.refreshState(at: now), .unavailable)
        store.isRefreshing = true
        XCTAssertEqual(store.refreshState(at: now), .refreshing)
        store.hasLoaded = true
        store.isRefreshing = false
        store.snapshot = ClusterSnapshot(generatedAt: now.addingTimeInterval(-121), nodes: [], pending: [])
        XCTAssertEqual(store.refreshState(at: now), .stale)
        store.snapshot = ClusterSnapshot(generatedAt: now, nodes: [node(jobs: [])], pending: [])
        XCTAssertEqual(store.refreshState(at: now), .fresh)
        store.isRefreshing = true
        XCTAssertEqual(store.refreshState(at: now), .refreshing)
        store.errorMessage = "ssh unavailable"
        XCTAssertEqual(store.refreshState(at: now), .stale)
    }


    func testAmbientTrafficCountIsQuietWhenIdleAndScalesWithLoad() {
        let jobs = [job(id: "1"), job(id: "2"), job(id: "3"), job(id: "4"), job(id: "5"), job(id: "6"), job(id: "7"), job(id: "8"), job(id: "9")]

        XCTAssertEqual(ambientTrafficCount(runningJobs: []), 0)
        XCTAssertEqual(ambientTrafficCount(runningJobs: Array(jobs.prefix(2))), 8)
        XCTAssertEqual(ambientTrafficCount(runningJobs: jobs), 22)
        XCTAssertEqual(ambientTrafficCount(runningJobs: Array(repeating: jobs[0], count: 50)), 40)
        XCTAssertLessThan(ambientTrafficCount(runningJobs: Array(jobs.prefix(3))), ambientTrafficCount(runningJobs: jobs))
    }



    func testCommuteCarColorsAreKeyedByUserNotJobID() {
        let date = Date(timeIntervalSinceReferenceDate: 1_000)
        let scape = CityScape.build(snapshot: ClusterSnapshot(
            generatedAt: date,
            nodes: [ClusterNode(name: "a100-01", gpuType: "A100", profile: "a100", vramGB: 80, gpuCount: 2,
                                state: "alloc", status: .busy, stateLabel: "Allocated", jobs: [
                job(id: "same-a", user: "alice"),
                job(id: "same-b", user: "alice"),
            ])],
            pending: []
        ))
        let director = CityWorldSimulation()

        director.reconcile(scape: scape, date: date, reduceMotion: false)

        XCTAssertEqual(scape.plots.flatMap { director.vehicles.commuters(in: $0.id) }.count, 2)
        XCTAssertEqual(Set(scape.plots.flatMap { director.vehicles.commuters(in: $0.id) }.map { colorSignature($0.colorToken.color) }), Set([colorSignature(carColor(for: "alice"))]))
    }



    func testDirectorKeepsOneCarForSameJobAcrossGPUPlots() {
        let date = Date(timeIntervalSinceReferenceDate: 1_000)
        let scape = CityScape.build(snapshot: ClusterSnapshot(
            generatedAt: date,
            nodes: [
                ClusterNode(
                    name: "a100-01",
                    gpuType: "A100",
                    profile: "a100",
                    vramGB: 80,
                    gpuCount: 2,
                    state: "alloc",
                    status: .busy,
                    stateLabel: "Allocated",
                    jobs: [job(id: "shared-job")]
                )
            ],
            pending: []
        ))
        let director = CityWorldSimulation()

        director.reconcile(scape: scape, date: date, reduceMotion: false)
        director.reconcile(scape: scape, date: date.addingTimeInterval(1), reduceMotion: false)

        let commuters = scape.plots.flatMap { director.vehicles.commuters(in: $0.id) }
        XCTAssertEqual(commuters.map(\.jobID), ["shared-job"])
        XCTAssertEqual(commuters.first?.plotID, scape.allocations.primaryPlotID(for: "shared-job"))
    }

    private func node(name: String = "a100-01", status: NodeStatus = .busy, jobs: [ClusterJob]) -> ClusterNode {
        ClusterNode(name: name, gpuType: "A100", profile: "a100", vramGB: 80, gpuCount: 1, state: "alloc", status: status, stateLabel: "Allocated", jobs: jobs)
    }

    private func job(id: String, user: String = "alice", state: String = "RUNNING", elapsed: Int? = 1, limit: Int? = 10, remaining: Int? = 9) -> ClusterJob {
        ClusterJob(id: id, user: user, name: "train", state: state, elapsedSeconds: elapsed, limitSeconds: limit, remainingSeconds: remaining, nodeList: "a100-01", reason: "a100-01")
    }

    private func pending(id: String) -> PendingJob {
        PendingJob(id: id, user: "alice", name: "queued", reason: "Resources", limitSeconds: 3_600)
    }

    private func plot(node: ClusterNode, id: String, x: CGFloat, y: CGFloat, shops: [ShopSpec]) -> CityPlot {
        CityPlot(
            node: node,
            gpuIndex: 1,
            gpuCount: 1,
            plotID: id,
            x: x,
            y: y,
            w: 18,
            d: 18,
            mode: .lit,
            buildings: [BuildingSpec(ox: 2, oy: 2, bw: 4, bd: 5, h: 8, crackSeed: false, facade: RGB(r: 100, g: 110, b: 120))],
            hasCrane: false,
            shops: shops
        )
    }

    private func shop(x: CGFloat, y: CGFloat) -> ShopSpec {
        ShopSpec(kind: .cafe, x: x, y: y, facingX: true, accent: 0)
    }

    private func colorSignature(_ color: Color) -> String {
        let converted = NSColor(color).usingColorSpace(.sRGB)!
        return String(
            format: "%.3f:%.3f:%.3f:%.3f",
            converted.redComponent,
            converted.greenComponent,
            converted.blueComponent,
            converted.alphaComponent
        )
    }
}
