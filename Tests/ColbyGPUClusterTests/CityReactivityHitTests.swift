import SwiftUI
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityReactivityHitTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    func testPlotTooltipUsesTheHoveredSlotAndIncludesSchedulerContext() throws {
        let (scape, paths, director) = fixture()
        let frame = director.frame(scape: scape, staticPaths: paths, date: now, band: .city, reduceMotion: true)
        let first = try XCTUnwrap(CityWhyText.text(for: .plot("n1-gpu1"), frame: frame, scape: scape, band: .city))
        let second = try XCTUnwrap(CityWhyText.text(for: .plot("n1-gpu2"), frame: frame, scape: scape, band: .city))
        for part in ["train-cats", "alice", "42m left", "17% util", "52°C"] {
            XCTAssertTrue(first.contains(part), first)
        }
        XCTAssertTrue(second.contains("91% util"), second)
        XCTAssertTrue(second.contains("78°C"), second)
        XCTAssertFalse(second.contains("52°C"), second)
        XCTAssertTrue(first.contains("Estimated placement"), first)
        XCTAssertTrue(second.contains("Host only"), second)
        XCTAssertFalse(second.contains("train-cats"), second)
        XCTAssertFalse(second.contains("alice"), second)
        XCTAssertNil(CityWhyText.text(for: .plot("missing"), frame: frame, scape: scape, band: .city))
    }

    func testProvinceHoverUsesThePaintedPlotAndDrawsItsTooltip() throws {
        let (scape, paths, director) = fixture()
        let date = now
        let sample = CityPalette.sample(t: 0.5)
        let frame = director.frame(scape: scape, staticPaths: paths, date: date, band: .province,
                                   reduceMotion: true, sample: sample)
        let plot = try XCTUnwrap(scape.plots.first { $0.id == "n1-gpu1" })
        let viewport = CGSize(width: 240, height: 155)
        let focus = IsoProjection.project(plot.x + plot.w / 2, plot.y + plot.d / 2, 1)
        let scale: CGFloat = 0.52
        let camera = CityCamera(scale: scale, translation: CGSize(width: 120 - scale * focus.x, height: 78 - scale * focus.y))
        let renderer = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: true, renderStyle: .sprites)
        let hits = CitySceneHitSink()
        func render(hover: CGPoint?) throws -> Data {
            let picture = Canvas { context, size in
                renderer.drawLiveOverlay(context: &context, size: size, date: date, sample: sample,
                                         palette: AppTheme.graphite.palette, camera: camera, band: .province,
                                         frame: frame, refreshState: .fresh, hoverPoint: hover, selectedPlotID: nil,
                                         bubble: nil, hitSink: hits)
            }
            .frame(width: viewport.width, height: viewport.height)
            let image = try XCTUnwrap(ImageRenderer(content: picture).cgImage)
            return try XCTUnwrap(image.dataProvider?.data) as Data
        }
        let unhovered = try render(hover: nil)
        let scan = stride(from: -14, through: 14, by: 2)
        let pointer = try XCTUnwrap(scan.lazy.flatMap { dy in
            scan.lazy.map { dx in CGPoint(x: 120 + dx, y: 78 + dy) }
        }.first { hits.target(at: $0) == .plot(plot.id) })
        let tooltip = try XCTUnwrap(CityWhyText.text(for: .plot(plot.id), frame: frame, scape: scape, band: .province))
        XCTAssertTrue(tooltip.contains("1 running"), tooltip)
        XCTAssertNotEqual(unhovered, try render(hover: pointer))
    }

    func testQueueAndStreetTargetsExplainTheirOwnActivity() throws {
        let (scape, paths, director) = fixture()
        let date = now.addingTimeInterval(4)
        // Test the open queue, not the fully booked fixture's evacuation.
        let frame = director.frame(scape: scape, staticPaths: paths, date: date, band: .city, reduceMotion: true,
                                   moodOverride: director.mood.withWeatherTier(.calm), fantasyShowcase: .golemWard)
        func reason(_ target: CityHitTarget) throws -> String {
            try XCTUnwrap(CityWhyText.text(for: target, frame: frame, scape: scape, band: .city), "\(target)")
        }
        let queued = try XCTUnwrap(frame.agents.first { $0.pendingJobID == "q1" })
        XCTAssertEqual(queued.id, director.crewLedger.crews["q1"]?.members.first)
        let waiter = try reason(.agent(queued.id))
        XCTAssertTrue(waiter.contains("Resources"), waiter)
        let commute = try XCTUnwrap(frame.vehicles.commuteByPlotID["n1-gpu1"]?.first)
        let commuteText = try reason(.commuteCar(commute.id))
        for part in ["n1", "94883", "alice"] { XCTAssertTrue(commuteText.contains(part), commuteText) }
        let queueText = try reason(.queuedCar("commuter-q1"))
        XCTAssertTrue(queueText.contains("q1") && queueText.contains("Resources"), queueText)
        let campText = try reason(.campground(0))
        XCTAssertTrue(campText.contains("1 GPU + 1 CPU") && campText.contains("Resources"), campText)
        XCTAssertEqual(try reason(.worksGate), "1 CPU job queued · Priority")
        XCTAssertEqual(try reason(.duck(0)), "Duck · drifting downriver")
        XCTAssertEqual(try reason(.activity(.kite)), "Kite · catching the breeze")
        XCTAssertEqual(try reason(.activity(.ballGame)), "Ball game · playing catch")
        XCTAssertEqual(try reason(.activity(.gardening)), "Gardening · tending the sprouts")
    }

    func testLandmarkReasonsReflectClickReactionsAndLiveCoreLoad() throws {
        let (scape, paths, director) = fixture()
        director.triggerKaijuRoar(at: now)
        director.triggerUFOInvestigate(at: now)
        director.triggerBalloonBurner(at: now)
        let frame = director.frame(scape: scape, staticPaths: paths, date: now.addingTimeInterval(0.3), band: .province, reduceMotion: true)
        func reason(_ target: CityHitTarget) -> String? {
            CityWhyText.text(for: target, frame: frame, scape: scape, band: .province)
        }
        XCTAssertEqual(reason(.kaiju), "Saluting a visitor")
        // A fully booked cluster storms, so risen Cthulhu draws the golem's ward.
        XCTAssertEqual(reason(.titan), "Moss Golem · warding against risen Cthulhu, the storm")
        XCTAssertEqual(reason(.ufo), "Investigating a visitor signal")
        XCTAssertEqual(reason(.balloon), "Balloon · firing the burner")
        XCTAssertTrue(["Moored at the dock", "Crossing the river"].contains(try XCTUnwrap(reason(.ferry))))
    }

    private func fixture() -> (CityScape, CitySceneStaticPaths, CityWorldSimulation) {
        let running = ClusterJob(id: "94883", user: "alice", name: "train-cats", state: "RUNNING", elapsedSeconds: 1_080,
                                 limitSeconds: 3_600, remainingSeconds: 2_520, nodeList: "n1", reason: "")
        let gpu = ClusterNode(name: "n1", gres: [.init(gpuType: "H200", profile: "h200", vramGB: 141, count: 2, used: 2)],
                              state: "ALLOCATED", status: .busy, stateLabel: "Allocated", jobs: [running])
        let cpu = ClusterNode(name: "c1", gres: [], state: "MIXED", status: .partial, stateLabel: "Mixed", jobs: [],
                              cpu: .init(total: 64, allocated: 32), kind: .cpu)
        let gpuPending = PendingJob(id: "q1", user: "carol", name: "embed", reason: "Resources", limitSeconds: 3_600)
        let cpuPending = PendingJob(id: "q2", user: "dave", name: "preprocess", reason: "Priority", limitSeconds: 3_600)
        let snapshot = ClusterSnapshot(generatedAt: now, nodes: [gpu], pending: [gpuPending], cpuNodes: [cpu], cpuPending: [cpuPending])
        let devices = [
            GPUDeviceTelemetry(index: 0, name: "H200", utilizationPercent: 17, memoryUsedMiB: 10, memoryTotalMiB: 141,
                               powerDrawWatts: 57, temperatureCelsius: 52),
            GPUDeviceTelemetry(index: 1, name: "H200", utilizationPercent: 91, memoryUsedMiB: 11, memoryTotalMiB: 141,
                               powerDrawWatts: 300, temperatureCelsius: 78),
        ]
        let telemetry = GPUTelemetrySnapshot(sampledAt: now, nodes: ["n1": .init(name: "n1", devices: devices)])
        let scape = CityScape.build(snapshot: snapshot)
        let director = CityWorldSimulation()
        director.reconcile(scape: scape, date: now, reduceMotion: true,
                           identity: ClusterIdentity(clusterUsername: "alice", localUsername: "local-test"),
                           observation: WorldObservation(snapshot: snapshot, telemetry: telemetry))
        return (scape, CitySceneStaticPaths(scape: scape), director)
    }
}
