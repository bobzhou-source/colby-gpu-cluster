import AVFoundation
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class NativeCaptureTests: XCTestCase {
    func testVacantPreviewUsesRealIdleAgesOnFirstPoll() throws {
        let snapshot = CityRenderHarness.vacantSnapshot(date: Date(timeIntervalSince1970: 1_788_998_400))
        let world = CityWorldSimulation(), scape = CityScape.build(snapshot: snapshot)
        world.reconcile(scape: scape, date: snapshot.generatedAt, reduceMotion: false, observation: .init(snapshot: snapshot))
        let expected: [String: AbandonmentStage] = ["n8": .weathered, "n2": .overgrown, "n10": .derelict, "n16": .reclaimed]
        for (host, stage) in expected {
            let plot = try XCTUnwrap(scape.plots.first { $0.node.name == host })
            XCTAssertEqual(world.sites[plot.id]?.abandonment, stage, host)
        }
    }

    func testMeteorPreviewHandsOffOneSiteAndLeavesAnotherInOutbreak() throws {
        let now = Date(timeIntervalSince1970: 1_788_998_400), world = CityWorldSimulation()
        var previous: ClusterSnapshot?
        var current = try CityRenderHarness.replay("meteor", at: now, prior: &previous)
        var prior = try XCTUnwrap(previous)
        prior.generatedAt = now - 12
        let map = CityScape.build(snapshot: current), paths = CitySceneStaticPaths(scape: map)
        world.reconcile(scape: map.updatingActivity(from: prior), date: prior.generatedAt, reduceMotion: true, observation: .init(snapshot: prior))
        world.reconcile(scape: map, date: now, reduceMotion: false, observation: .init(snapshot: current))
        let scene = world.frame(scape: map, staticPaths: paths, date: now + 5, band: .city, reduceMotion: false).fantasy
        let handoff = try XCTUnwrap(scene.meteors.first { $0.handoff }?.plotID)
        let outbreak = try XCTUnwrap(scene.meteors.first { !$0.handoff }?.plotID)
        XCTAssertNotNil(scene.outbreaks[outbreak])
        XCTAssertNil(scene.outbreaks[handoff])
        let waiting = try XCTUnwrap(current.pending.first)
        XCTAssertTrue(CityRenderHarness.promoteHandoff(&current, prior: prior))
        XCTAssertEqual(current.nodes.first { $0.name == "n7" }?.jobs.first?.id, waiting.id)
        XCTAssertFalse(CityRenderHarness.promoteHandoff(&current, prior: prior))
    }

    func testRecordedClipHasRequestedTimingAndDecodableFrames() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let args = ["--record-video", url.path, "--city-size", "320x180", "--city-scale", "1",
                    "--city-scenario", "incidents", "--fps", "4", "--duration", "0.5",
                    "--city-t", "0.55", "--city-t-end", "0.95", "--city-night-weather", "rain"]
        XCTAssertEqual(CityRenderHarness.runIfRequested(args), 0)
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let (size, fps) = try await track.load(.naturalSize, .nominalFrameRate)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(size, CGSize(width: 320, height: 180))
        XCTAssertEqual(fps, 4, accuracy: 0.01)
        XCTAssertEqual(duration.seconds, 0.5, accuracy: 0.001)
        let decoder = AVAssetImageGenerator(asset: asset)
        decoder.requestedTimeToleranceBefore = .zero
        decoder.requestedTimeToleranceAfter = .zero
        let day = try await decoder.image(at: .zero).image
        let night = try await decoder.image(at: CMTime(value: 1, timescale: 4)).image
        let first = try XCTUnwrap(day.dataProvider?.data)
        let last = try XCTUnwrap(night.dataProvider?.data)
        XCTAssertNotEqual(first as Data, last as Data)
    }
}
