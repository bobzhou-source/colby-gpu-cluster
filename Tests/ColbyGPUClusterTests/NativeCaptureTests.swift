import AVFoundation
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class NativeCaptureTests: XCTestCase {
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
