import AppKit
import AVFoundation
import os
@testable import VoxelEngine
@testable import WorldSim
import XCTest
import simd
@testable import ColbyGPUCluster

/// TEST SCENARIO, NOT CLUSTER DATA. The live city with idle and waiting jobs invented here, to see a battle on the real bricks.
/// Nothing in the app makes these jobs or sends these cues. Runs only when CGC_BATTLE_OUT names a folder for its pictures.
@MainActor final class BattleCityTests: XCTestCase {
    /// Invented. An idle job's gigabytes rise as zombies at its machine; a waiting GPU job's gigabytes stand as soldiers beside them.
    private static let idle: [(node: String, gigabytes: Int)] = [("n1", 700), ("n2", 500)], waiting = [160, 160, 128]

    func testAnInventedBattleOnTheRealCity() throws {
        guard let folder = ProcessInfo.processInfo.environment["CGC_BATTLE_OUT"] else { throw XCTSkip("a scenario for pictures; set CGC_BATTLE_OUT") }
        let out = URL(fileURLWithPath: folder), seconds = Double(ProcessInfo.processInfo.environment["CGC_BATTLE_SECONDS"] ?? "") ?? 40
        let snapshot = try CityScenario.readSnapshot(URL(fileURLWithPath: "/tmp/cgc-live-snap.json"))
        let stage = try XCTUnwrap(CityEngine().flatMap { EngineStage($0) }, "needs an Apple GPU")
        let scape = CityScape.build(snapshot: snapshot), paths = CitySceneStaticPaths(scape: scape), old = CityWorldSimulation(), start = snapshot.generatedAt
        old.reconcile(scape: scape, date: start, reduceMotion: false, observation: snapshot.fixtureObservation())
        let blocks = Self.idle.compactMap { job in scape.blocks.first { $0.node.name == job.node } }
        XCTAssertEqual(blocks.count, Self.idle.count)

        // The view: the street in front of the first idle machine, wide enough for both sides.
        let f = blocks[0].footprint, mid = CGPoint(x: f.midX + 8, y: f.maxY + 3), size = CGSize(width: 640, height: 400), scale: CGFloat = 2, zoom: CGFloat = 2.6
        let at = IsoProjection.project(mid.x, mid.y), camera = CityCamera(scale: zoom, translation: CGSize(width: size.width / 2 - at.x * zoom, height: size.height / 2 - at.y * zoom))
        let sample = CityPalette.frame(date: start, demo: false, dayFraction: 0.5).sample
        let key = CityBaseRenderKey.make(geometrySignature: CityScape.geometrySignature(of: snapshot), viewport: size, displayScale: scale, paletteBucket: 0, camera: camera, band: ZoomBand(scale: zoom),
                                         content: CityBaseLayerPolicy.contentBounds(staticPaths: paths))
        var request = CityGroundPlateRequest(scape: scape, staticPaths: paths, sample: sample, key: key, cameraScale: zoom); request.unlit = true
        let plate = try XCTUnwrap(CityGroundPlate.render(request))
        func moment(_ t: Double) -> (EngineScene, CityEngineFeed.Input) {
            let date = start + t, frame = old.frame(scape: scape, staticPaths: paths, date: date, band: .street, reduceMotion: false, sample: sample, fantasyShowcase: nil, demo: true)
            return (EngineScene(frame: frame, date: date, colors: .init(key: 0, sample: sample), skySample: sample, stages: old.stages, scape: scape, paths: paths, palette: AppTheme.graphite.palette,
                                ground: plate, camera: camera, band: ZoomBand(scale: zoom), viewport: size, scale: scale, selected: nil, tip: nil),
                    .init(scape: scape, paths: paths, frame: frame, sample: sample, stages: old.stages, date: date, density: zoom * scale)) }

        // The same feeder as the app, with a clock turned by hand.
        let clock = OSAllocatedUnfairLock(initialState: 0.0), feeder = EngineFeeder(clock: { clock.withLock { $0 } }), life = feeder.life
        feeder.populate(stage.world); feeder.step(moment(0).1); life.show(); life.catchUp()
        for t in 1...150 { clock.withLock { $0 = Double(t) / 30 }; life.catchUp() }
        let people = life.report().population
        // Theatre, from the invented jobs and nothing else.
        for (job, block) in zip(Self.idle, blocks) { let b = block.footprint; life.play(.outbreak(at: [Float(b.midX), Float(b.maxY) + 3, 0], count: job.gigabytes)) }
        for (k, gigabytes) in Self.waiting.enumerated() { let b = blocks[0].footprint
            life.play(.soldiers(at: [Float(b.midX) + 17, Float(b.maxY) + 3 + Float(k - 1) * 6, 0], facing: [-1, 0], count: gigabytes)) }

        let film = try Film(out.appendingPathComponent("city-battle-TEST-SCENARIO.mp4"), width: Int(size.width * scale), height: Int(size.height * scale)); defer { film.finish() }
        var edits = 0, steps: [Double] = [], slow: [String] = [], given = 0, struck = 0; _ = life.report()
        let crowd = Mirror(reflecting: life).children.first { $0.label == "world" }?.value as? CrowdWorld; crowd?.timed = true
        for n in 0..<Int(seconds * 15) { let t = 5 + Double(n) / 15; try autoreleasepool {
            let (scene, input) = moment(t); feeder.step(input); life.look(at: scene.closeUp)
            // The driver's own report runs on the clock turned by hand, so the time is taken here: one step with its bricks and its rows for the GPU.
            for half in 1...2 { clock.withLock { $0 = t + Double(half) / 30 }; let began = CACurrentMediaTime(); life.catchUp(); let ms = (CACurrentMediaTime() - began) * 1000; steps.append(ms)
                if ms > 8 { slow.append(String(format: "%.1f ms at %.2f s, after %d changes to the scene and %d wall edits: ", ms, t, given, struck) + "\((crowd?.phases).map { "\($0)" } ?? "")") }; given = 0; struck = 0 }
            let changes = feeder.take(); for case .edit in changes { edits += 1; struck += 1 }; given = changes.count
            stage.apply(changes)
            let picture = try XCTUnwrap(stage.image(scene, time: t + 2.0 / 30)), marked = Self.stamped(picture)
            try film.add(marked)
            if n % 75 == 0, let w = crowd { let c = w.store.columns
                let armed = (0..<w.store.rows).filter { c.flags[$0].contains(.alive) && Life.isArmed(c.kind[$0]) && c.posture[$0] != .dead }, middle = armed.reduce(SIMD2<Float>.zero) { $0 + c.place[$1] } / Float(max(1, armed.count))
                print("BATTLE at \(Int(t)) s: \(armed.count) soldiers about \(middle), looking at \(mid), \(w.life.tally)") }
            if n % 75 == 60 { try CityRenderHarness.save(marked, to: out.appendingPathComponent("city-battle-\(Int(t)).png")) } } }
        steps.sort()
        let end = life.report()
        print(String(format: "BATTLE (invented jobs) on the live city: %d people before, %d bodies after; %d wall edits in %.0f s; one step with bricks and rows, two threads: median %.2f p95 %.2f worst %.2f ms",
                     people, end.population, edits, seconds, steps[steps.count / 2], steps[steps.count * 95 / 100], steps.last!))
        print("BATTLE steps over 8 ms: \(slow.count) of \(steps.count)"); for l in slow.prefix(12) { print("BATTLE slow " + l) }
        XCTAssertGreaterThan(end.population, people)
    }

    /// Every picture says what it is.
    private static func stamped(_ image: CGImage) -> CGImage {
        let c = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        c.setFillColor(CGColor(gray: 0, alpha: 0.7)); c.fill(CGRect(x: 0, y: 0, width: image.width, height: 34))
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        ("TEST SCENARIO: idle and waiting jobs are invented" as NSString).draw(at: CGPoint(x: 12, y: 7), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 17), .foregroundColor: NSColor.white])
        NSGraphicsContext.restoreGraphicsState(); return c.makeImage()! }

    /// Fifteen pictures a second.
    private final class Film { let writer: AVAssetWriter, input: AVAssetWriterInput, feed: AVAssetWriterInputPixelBufferAdaptor; var n = 0
        init(_ url: URL, width: Int, height: Int) throws { try? FileManager.default.removeItem(at: url)
            writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
            input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height, AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 16_000_000]])
            feed = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height])
            writer.add(input); writer.startWriting(); writer.startSession(atSourceTime: .zero) }
        func add(_ image: CGImage) throws {
            while !input.isReadyForMoreMediaData { usleep(1000) }
            var made: CVPixelBuffer?; CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(feed.pixelBufferPool), &made)
            let b = try XCTUnwrap(made); CVPixelBufferLockBaseAddress(b, []); defer { CVPixelBufferUnlockBaseAddress(b, []) }
            let c = CGContext(data: CVPixelBufferGetBaseAddress(b), width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(b), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            c?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            XCTAssertTrue(feed.append(b, withPresentationTime: CMTime(value: CMTimeValue(n), timescale: 15))); n += 1 }
        func finish() { input.markAsFinished(); let done = DispatchSemaphore(value: 0); writer.finishWriting { done.signal() }; done.wait() } }
}
