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

    func testAnInventedBattleOnTheRealCity() throws { try film(nil) }

    /// The way the app does it: nothing but a pulse. CGC_BATTLE_PULSE names a saved one; two of its jobs are said to be idle here, which they were not.
    func testABattleFromAPulseWithInventedVerdicts() throws {
        guard let path = ProcessInfo.processInfo.environment["CGC_BATTLE_PULSE"] else { throw XCTSkip("a scenario for pictures; set CGC_BATTLE_PULSE") }
        var top = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as? [String: Any]), pulse = try XCTUnwrap(top["pulse"] as? [String: Any])
        let invented = Set((ProcessInfo.processInfo.environment["CGC_BATTLE_IDLE"] ?? "107381,107242").split(separator: ",").map(String.init)); var changed = 0
        pulse["jobs"] = try XCTUnwrap(pulse["jobs"] as? [[String: Any]]).map { job in var job = job; if let id = job["job_id"] as? String, invented.contains(id) { job["verdict"] = "idle"; changed += 1 }; return job }
        top["pulse"] = pulse; XCTAssertEqual(changed, invented.count)
        let raw = try NodePulse.read(JSONSerialization.data(withJSONObject: top)), at = try XCTUnwrap(raw.scheduler?.observed_at.flatMap(NodePulse.time))
        try film(CityPulse(raw, now: at, identity: ClusterIdentity(clusterUsername: "qzhou29", localUsername: "")))
    }

    private func film(_ pulse: CityPulse?) throws {
        guard let folder = ProcessInfo.processInfo.environment["CGC_BATTLE_OUT"] else { throw XCTSkip("a scenario for pictures; set CGC_BATTLE_OUT") }
        let out = URL(fileURLWithPath: folder), seconds = Double(ProcessInfo.processInfo.environment["CGC_BATTLE_SECONDS"] ?? "") ?? 40
        let snapshot = try CityScenario.readSnapshot(URL(fileURLWithPath: "/tmp/cgc-live-snap.json"))
        let stage = try XCTUnwrap(CityEngine().flatMap { EngineStage($0) }, "needs an Apple GPU")
        let scape = CityScape.build(snapshot: snapshot), paths = CitySceneStaticPaths(scape: scape), old = CityWorldSimulation(), start = snapshot.generatedAt
        old.reconcile(scape: scape, date: start, reduceMotion: false, observation: snapshot.fixtureObservation())
        let blocks = Self.idle.compactMap { job in scape.blocks.first { $0.node.name == job.node } }
        XCTAssertEqual(blocks.count, Self.idle.count)

        // The view: the street in front of the first idle machine, wide enough for both sides.
        let f = blocks[0].footprint, near = CGPoint(x: f.midX + 8, y: f.maxY + 3), size = CGSize(width: 640, height: 400), scale: CGFloat = 2, zoom: CGFloat = 2.6
        let sample = CityPalette.frame(date: start, demo: false, dayFraction: 0.5).sample
        func input(_ t: Double) -> CityEngineFeed.Input { let date = start + t
            return CityEngineFeed.Input(scape: scape, paths: paths, frame: old.frame(scape: scape, staticPaths: paths, date: date, band: .street, reduceMotion: false, sample: sample, fantasyShowcase: nil, demo: true),
                         sample: sample, stages: old.stages, date: date, density: zoom * scale, pulse: pulse) }
        let name = pulse == nil ? "city-battle" : "pulse-battle"
        // The same feeder as the app, with a clock turned by hand.
        let clock = OSAllocatedUnfairLock(initialState: 0.0), feeder = EngineFeeder(clock: { clock.withLock { $0 } }), life = feeder.life
        feeder.populate(stage.world); feeder.step(input(0)); life.show(); life.catchUp()
        if pulse == nil { for t in 1...150 { clock.withLock { $0 = Double(t) / 30 }; life.catchUp() } }
        let people = life.report().population
        // Theatre, from the invented jobs and nothing else.
        if pulse == nil { for (job, block) in zip(Self.idle, blocks) { let b = block.footprint; life.play(.outbreak(at: [Float(b.midX), Float(b.maxY) + 3, 0], count: job.gigabytes)) }
        for (k, gigabytes) in Self.waiting.enumerated() { let b = blocks[0].footprint
            life.play(.soldiers(at: [Float(b.midX) + 17, Float(b.maxY) + 3 + Float(k - 1) * 6, 0], facing: [-1, 0], count: gigabytes)) } }

        var edits = 0, steps: [Double] = [], slow: [(Double, String)] = [], given = 0, struck = 0, from = pulse == nil ? 5.0 : 0, mid = near, wrong = 0, parts: [[Double]] = [[], [], [], []]; _ = life.report()
        let crowd = Mirror(reflecting: life).children.first { $0.label == "world" }?.value as? CrowdWorld; crowd?.timed = true
        // The driver's own report runs on the clock turned by hand, so the time is taken here: one step with its bricks and its rows for the GPU.
        func advance(to t: Double) { clock.withLock { $0 = t }; let began = CACurrentMediaTime(); life.catchUp(); let ms = (CACurrentMediaTime() - began) * 1000; steps.append(ms)
            if let q = crowd?.phases { for (k, v) in [q.fight, q.life, q.paths, q.move].enumerated() { parts[k].append(v) } }
            if ms > 8 { slow.append((ms, String(format: "%.1f ms at %.2f s, after %d changes to the scene and %d wall edits: ", ms, t, given, struck) + "\((crowd?.phases).map { "\($0)" } ?? "")")) }; given = 0; struck = 0
            // Whatever the fight does, both sides are what the pulse says.
            if let pulse, let m = life.muster { let z = pulse.held.reduce(0) { $0 + $1.gigabytes }, s = pulse.waiting.reduce(0) { $0 + $1.gigabytes }
                if m.zombies.gigabytes != z || m.soldiers.gigabytes != s || m.zombies.shown + m.zombies.coming != z / m.zombies.perBody || m.soldiers.shown + m.soldiers.coming != s / m.soldiers.perBody || t > 15 && m.zombies.coming + m.soldiers.coming > 0 {
                    wrong += 1; if wrong < 5 { print("BATTLE wrong at \(t): \(m), measured \(z) and \(s)") } } } }
        if pulse != nil, let w = crowd { // The soldiers have some way to go. The film begins where the first shots fall.
            var first: SIMD3<Float>?, near: [SIMD3<Float>] = [], busy = Set<Int>(), told = false
            while from < 240, near.count < 12 || from < 20.1 { from += 1.0 / 30; advance(to: from)
                for case let .shot(a, b, _) in w.events { near.append((a + b) / 2) }
                // Rows are not used again within this while: whoever falls lies there for longer than it lasts, or is counted once more.
                for i in 0..<w.store.rows where Life.isArmed(w.store.columns.kind[i]) && w.store.columns.flags[i].contains(.alive) && (w.life.minds[i].cover != 0 || w.life.minds[i].magazine < Arm.of(w.store.columns.kind[i]).magazine) { busy.insert(i) }
                if !told, from >= 20 { told = true; print("BATTLE after 20 s: \(busy.count) soldiers have fired or taken cover, \(near.count) shots, \(w.sides.posts.count) posts, \(w.life.tally)") }
                if first == nil, let p = near.first { first = p; print(String(format: "BATTLE first shot after %.1f s at %.0f, %.0f", from, p.x, p.y)) }
                if Int((from * 30).rounded()) % 150 == 0, let m = life.muster { print("BATTLE standing after \(Int(from.rounded())) s: \(m.zombies.shown - m.zombies.lying) of \(m.zombies.shown) zombies, \(m.soldiers.shown - m.soldiers.lying) of \(m.soldiers.shown) soldiers")
                    let q = w.nerves(); print("BATTLE nerves after \(Int(from.rounded())) s: \(q.near) people near the horde, \(q.calm) of them not running, \(q.toward) towards it, \(q.hidden) indoors beyond those at work; \(q.idle) of \(q.soldiers) soldiers idle: \(q.why.sorted { $0.value > $1.value }) calm: \(q.who.sorted { $0.value > $1.value }.prefix(6))") } }
            XCTAssertNotNil(first, "nobody met anybody")
            // Where most of the latest shots are, not wherever the very last one fell.
            let last = near.suffix(200); if let p = last.max(by: { a, b in last.count { simd_distance($0, a) < 8 } < last.count { simd_distance($0, b) < 8 } }) { mid = CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)) } }

        let at = IsoProjection.project(mid.x, mid.y), camera = CityCamera(scale: zoom, translation: CGSize(width: size.width / 2 - at.x * zoom, height: size.height / 2 - at.y * zoom))
        let key = CityBaseRenderKey.make(geometrySignature: CityScape.geometrySignature(of: snapshot), viewport: size, displayScale: scale, paletteBucket: 0, camera: camera, band: ZoomBand(scale: zoom),
                                         content: CityBaseLayerPolicy.contentBounds(staticPaths: paths))
        var request = CityGroundPlateRequest(scape: scape, staticPaths: paths, sample: sample, key: key, cameraScale: zoom); request.unlit = true
        let plate = try XCTUnwrap(CityGroundPlate.render(request))
        func moment(_ t: Double) -> (EngineScene, CityEngineFeed.Input) {
            let date = start + t, frame = old.frame(scape: scape, staticPaths: paths, date: date, band: .street, reduceMotion: false, sample: sample, fantasyShowcase: nil, demo: true)
            return (EngineScene(frame: frame, date: date, colors: .init(key: 0, sample: sample), skySample: sample, stages: old.stages, scape: scape, paths: paths, palette: AppTheme.graphite.palette,
                                ground: plate, camera: camera, band: ZoomBand(scale: zoom), viewport: size, scale: scale, selected: nil, tip: nil),
                    .init(scape: scape, paths: paths, frame: frame, sample: sample, stages: old.stages, date: date, density: zoom * scale, pulse: pulse)) }

        let film = try Film(out.appendingPathComponent("\(name)-TEST-SCENARIO.mp4"), width: Int(size.width * scale), height: Int(size.height * scale)); defer { film.finish() }
        for n in 0..<Int(seconds * 15) { let t = from + Double(n) / 15; try autoreleasepool {
            let (scene, input) = moment(t); feeder.step(input); life.look(at: scene.closeUp)
            for half in 1...2 { advance(to: t + Double(half) / 30) }
            let changes = feeder.take(); for case .edit in changes { edits += 1; struck += 1 }; given = changes.count
            stage.apply(changes)
            let picture = try XCTUnwrap(stage.image(scene, time: t + 2.0 / 30)), marked = Self.stamped(picture)
            try film.add(marked)
            if n % 75 == 0, let w = crowd { let c = w.store.columns
                let armed = (0..<w.store.rows).filter { c.flags[$0].contains(.alive) && Life.isArmed(c.kind[$0]) && c.posture[$0] != .dead }, middle = armed.reduce(SIMD2<Float>.zero) { $0 + c.place[$1] } / Float(max(1, armed.count))
                print("BATTLE at \(Int(t)) s: \(armed.count) soldiers about \(middle), looking at \(mid), \(w.life.tally)") }
            if n % 75 == 60 { try CityRenderHarness.save(marked, to: out.appendingPathComponent("\(name)-\(n / 15).png")) } } }
        steps.sort()
        let end = life.report()
        print(String(format: "BATTLE (invented jobs) on the live city: %d people before, %d bodies after; %d wall edits in %.0f s; one step with bricks and rows, two threads: median %.2f p95 %.2f worst %.2f ms",
                     people, end.population, edits, seconds, steps[steps.count / 2], steps[steps.count * 95 / 100], steps.last!))
        for (name, all) in zip(["fight", "life", "paths", "move"], parts) { let v = all.sorted(); if !v.isEmpty { print(String(format: "BATTLE part \(name): median %.3f p95 %.3f worst %.2f ms", v[v.count / 2], v[v.count * 95 / 100], v.last!)) } }
        print("BATTLE steps over 8 ms: \(slow.count) of \(steps.count)"); for l in slow.sorted(by: { $0.0 > $1.0 }).prefix(12) { print("BATTLE slow " + l.1) }
        if pulse == nil { XCTAssertGreaterThan(end.population, people) }; XCTAssertEqual(wrong, 0, "steps on which a side was not what the pulse says")
    }

    /// Every picture says what it is.
    static func stamped(_ image: CGImage, _ text: String = "TEST SCENARIO: idle and waiting jobs are invented") -> CGImage {
        let c = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        c.setFillColor(CGColor(gray: 0, alpha: 0.7)); c.fill(CGRect(x: 0, y: 0, width: image.width, height: 34))
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        (text as NSString).draw(at: CGPoint(x: 12, y: 7), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 17), .foregroundColor: NSColor.white])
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
