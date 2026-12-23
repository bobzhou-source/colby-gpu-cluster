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
        let scape = CityScape.build(snapshot: snapshot), paths = CitySceneStaticPaths(scape: scape), start = snapshot.generatedAt; var old = CityWorldSimulation(), lies: CitySnowSnapshot?, lift: CGFloat = 0
        old.reconcile(scape: scape, date: start, reduceMotion: false, observation: snapshot.fixtureObservation())
        let blocks = Self.idle.compactMap { job in scape.blocks.first { $0.node.name == job.node } }
        XCTAssertEqual(blocks.count, Self.idle.count)

        // The view: the street in front of the first idle machine, wide enough for both sides.
        let f = blocks[0].footprint, near = CGPoint(x: f.midX + 8, y: f.maxY + 3), size = CGSize(width: 640, height: 400), scale: CGFloat = 2
        // Several, separated by commas, share the film between them.
        let zooms = (ProcessInfo.processInfo.environment["CGC_BATTLE_ZOOM"] ?? "").split(separator: ",").compactMap { Double($0).map { CGFloat($0) } }, views = zooms.isEmpty ? [2.6] : zooms; var zoom = views[0]
        var sample = CityPalette.frame(date: start, demo: false, dayFraction: 0.5).sample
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
        /// Where somebody was hurt in the last second.
        var hot: [(at: Double, place: SIMD2<Float>)] = [], wounds = 0
        func advance(to t: Double) { clock.withLock { $0 = t }; let began = CACurrentMediaTime(); life.catchUp(); let ms = (CACurrentMediaTime() - began) * 1000; steps.append(ms)
            for e in crowd?.events ?? [] { switch e { case let .wound(_, p, _, _, _): wounds += 1; hot.append((t, SIMD2(p.x, p.y))); default: break } }; hot.removeAll { $0.at < t - 1 }
            if let q = crowd?.phases { for (k, v) in [q.fight, q.life, q.paths, q.move].enumerated() { parts[k].append(v) } }
            if ms > 8 { slow.append((ms, String(format: "%.1f ms at %.2f s, after %d changes to the scene and %d wall edits: ", ms, t, given, struck) + "\((crowd?.phases).map { "\($0)" } ?? "")")) }; given = 0; struck = 0
            // Whatever the fight does, both sides are what the pulse says.
            if let pulse, let m = life.muster { let z = pulse.held.reduce(0) { $0 + $1.gigabytes }, s = pulse.waiting.reduce(0) { $0 + $1.gigabytes }
                if m.zombies.gigabytes != z || m.soldiers.gigabytes != s || m.zombies.shown + m.zombies.coming != z / m.zombies.perBody || m.soldiers.shown + m.soldiers.coming != s / m.soldiers.perBody || t > 15 && m.zombies.coming + m.soldiers.coming > 0 {
                    wrong += 1; if wrong < 5 { print("BATTLE wrong at \(t): \(m), measured \(z) and \(s)") } } } }
        if pulse != nil, let w = crowd { // The soldiers have some way to go. The film begins where the first shots fall.
            var first: SIMD3<Float>?, near: [SIMD3<Float>] = [], busy = Set<Int>(), told = false
            while from < 240, near.count < 12 || from < (Double(ProcessInfo.processInfo.environment["CGC_BATTLE_FROM"] ?? "") ?? 20.1) { from += 1.0 / 30; if Int((from * 30).rounded()) % 5 == 0 { old.watch(life.road); feeder.step(input(from)) }; advance(to: from)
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

        /// Turns to where the two sides are at each other's throats, but at the edge of the crush, where one can still tell them apart: the last second's wounds that no building hides, those with both sides close by first.
        func aim() { guard pulse != nil else { return }; let q = stage.world.query, reach: Float = 5
            /// Nothing stands between this body and whoever looks at the picture.
            func open(_ p: SIMD2<Float>) -> Bool { let eye = SIMD3<Float>(0.5, 0.5, 0.62), chest = SIMD3<Float>(p.x, p.y, 0.9); for k in 2..<80 where q.isSolid(chest + eye * Float(k)) { return false }; return true }
            guard let w = crowd else { return }; let c = w.store.columns, up = (0..<w.store.rows).filter { c.flags[$0].contains(.alive) && c.posture[$0] != .dead && c.posture[$0] != .down }
            let sick = up.filter { c.kind[$0] == .zombie || c.kind[$0] == .runner }.map { c.place[$0] }, armed = up.filter { Life.isArmed(c.kind[$0]) }.map { c.place[$0] }, lying = (0..<w.store.rows).filter { c.flags[$0].contains(.alive) && (c.posture[$0] == .dead || c.posture[$0] == .down) }.map { c.place[$0] }
            func close(_ a: [SIMD2<Float>], _ p: SIMD2<Float>, _ r: Float = reach) -> [SIMD2<Float>] { a.filter { simd_distance($0, p) < r } }
            var best: (at: SIMD2<Float>, score: Float)?; let seen = hot.suffix(300).map(\.place).filter(open)
            for p in seen { let both = min(close(sick, p).count, close(armed, p).count), crush = close(sick, p, 1.5).count + close(lying, p, 1.5).count, bodies = close(lying, p).count
                let score = Float(min(12, close(seen, p).count) + 4 * min(12, both) - 3 * max(0, crush - 4)) - 1.5 * Float(bodies); if score > best?.score ?? -.infinity { best = (p, score) } }
            guard let best else { return }; let there = [close(sick, best.at), close(armed, best.at), [best.at]].filter { !$0.isEmpty }.map { $0.reduce(.zero, +) / Float($0.count) }, new = there.reduce(.zero, +) / Float(there.count)
            mid = CGPoint(x: CGFloat(new.x), y: CGFloat(new.y)); lift = 0 }
        /// Turns to a window that is about to burst with the infected at it, one that nothing hides: further up for choice, where they hang on the wall. The fight goes on until there is one, half a minute at most.
        func aimAtWindow(_ t: inout Double) { guard let w = crowd else { return }; let eye = SIMD3<Float>(1, 1, Float(2 * IsoProjection.fy / IsoProjection.fz)), until = t + 30; var best: (at: SIMD3<Float>, score: Float, said: String)?
            func clear(_ p: SIMD3<Float>) -> Bool { w.frame.solids.trace(from: p, to: p + eye * 60) == nil }
            while t < until { for k in 0..<Windows.most { let s = w.windows.slots[k]; guard s.car == 0, s.stage == .pounded, s.look == .cracked, s.work > Windows.burst - 25, s.fists > 1, clear(s.site.point(0.35, 0, 0.3)), clear(s.site.point(0.9, 0, 0.3)) else { continue }
                    let places = s.high ? (0..<3).filter { s.seats & 1 << $0 != 0 }.map { Windows.place(s.site, s.side, $0) }.filter { clear(SIMD3($0.x, $0.y, $0.z + 0.35)) }.count : 1, score = Float(places) + (s.high ? 3 : 0) + Float(min(3, s.fists)) + Float(s.crew) / 5
                    if score > best?.score ?? 0 { best = (s.site.pane.at, score, "\(s.high ? "high" : "low"), \(s.fists) at it, \(places) places seen") } }
                if let best, best.score > 5 || t > until - 20 { break }; t += 1.0 / 30; advance(to: t) }
            if let best { mid = CGPoint(x: CGFloat(best.at.x), y: CGFloat(best.at.y)); lift = CGFloat(best.at.z) - 0.6; print("BATTLE window shot at \(best.at) at \(t) s: \(best.said); \(w.windows.tally)") } else { print("BATTLE no window to film; \(w.windows.tally)"); aim() } }
        func look(_ zoom: CGFloat) throws -> (CityCamera, CityBaseFrame) { let at = IsoProjection.project(mid.x, mid.y), camera = CityCamera(scale: zoom, translation: CGSize(width: size.width / 2 - at.x * zoom, height: size.height / 2 - (at.y - lift * IsoProjection.fz) * zoom))
        let key = CityBaseRenderKey.make(geometrySignature: CityScape.geometrySignature(of: snapshot), viewport: size, displayScale: scale, paletteBucket: 0, camera: camera, band: ZoomBand(scale: zoom),
                                         content: CityBaseLayerPolicy.contentBounds(staticPaths: paths))
        var request = CityGroundPlateRequest(scape: scape, staticPaths: paths, sample: sample, key: key, cameraScale: zoom); request.unlit = true; request.snow = lies
        return (camera, try XCTUnwrap(CityGroundPlate.render(request))) }
        var (camera, plate) = try look(zoom)
        func moment(_ t: Double) -> (EngineScene, CityEngineFeed.Input) {
            old.watch(life.road); let date = start + t, frame = old.frame(scape: scape, staticPaths: paths, date: date, band: .street, reduceMotion: false, sample: sample, fantasyShowcase: nil, demo: true)
            return (EngineScene(frame: frame, date: date, colors: .init(key: 0, sample: sample), skySample: sample, stages: old.stages, scape: scape, paths: paths, palette: AppTheme.graphite.palette,
                                ground: plate, camera: camera, band: ZoomBand(scale: camera.scale), viewport: size, scale: scale, selected: nil, tip: nil),
                    .init(scape: scape, paths: paths, frame: frame, sample: sample, stages: old.stages, date: date, density: zoom * scale, pulse: pulse)) }

        /// Draws the same moment until the picture stands still: bricks load and levels are planned on their own time, and a cut has none.
        func stand(_ t: Double, _ name: String) { let (scene, input) = moment(t); feeder.step(input); life.look(at: scene.closeUp); stage.apply(feeder.take()); var n = 0, left = (stage.world as? EngineRenderer)?.unsettled ?? "no renderer"
            while n < 600 { n += 1; _ = stage.image(scene, time: t); if let r = stage.world as? EngineRenderer { left = r.unsettled; if r.isSettled && n > 2 { break } }; usleep(30_000) }
            _ = stage.image(scene, time: t); print("BATTLE \(name) settled after \(n) pictures; left: \(left)") }

        /// The fight goes on under other skies, a second and a half each, seen from the street and from close by.
        func stills(after: Double, _ skies: Set<String>) throws { var t = from + after
            for (sky, day, air) in [("day", 0.5, nil), ("night", 0.0, nil), ("rain", 0.42, \Sky.rain), ("snow", 0.44, \Sky.snowfall)] as [(String, Double, WritableKeyPath<Sky, Float>?)] where skies.contains(sky) { try CityPalette.$pinnedDayOfYear.withValue(sky == "snow" ? 20 : CityPalette.midsummer) { sample = CityPalette.frame(date: start, demo: false, dayFraction: day).sample
                // Snow falls on the twentieth of January, on what has fallen since November: bare trees, and roofs and ground under it.
                if sky == "snow" { old = CityWorldSimulation(); old.reconcile(scape: scape, date: start + t - 60, reduceMotion: false, observation: snapshot.fixtureObservation()); var f: CityFrameState?; for i in 0...240 { f = old.frame(scape: scape, staticPaths: paths, date: start + t - 60 + Double(i) / 4, band: .street, reduceMotion: false, sample: sample, fantasyShowcase: nil, demo: false) }
                    if let f { lies = CitySnowSnapshot(f.directives.world.field); print("BATTLE winter: \(f.atmosphere.snowCover) of the ground under snow, plate \(lies == nil ? "bare" : "white")") } }
                for close in [CGFloat(1.6), 3.4] { aim(); (camera, plate) = try look(close)
                    for n in 1...22 { t += 1.0 / 15; try autoreleasepool { let (scene, input) = moment(t); feeder.step(input); life.look(at: scene.closeUp); advance(to: t - 1.0 / 30); advance(to: t)
                        stage.apply(feeder.take().map { if case .sky(var s) = $0, let air { s[keyPath: air] = 0.9; if air == \.rain { s.wet = 0.9; s.overcast = 0.8 } else { s.snow = 0.9 }; return .sky(s) }; return $0 })
                        if n == 22 { for _ in 0..<50 { _ = stage.image(scene, time: t); usleep(30_000) }; let picture = try XCTUnwrap(stage.image(scene, time: t)), file = "\(name)-\(sky)-\(close < 2 ? "street" : "close").png"
                            print("BATTLE still \(file) at \(mid): \(hot.count) wounds in the last second, \(wounds) wounds so far, \((stage.world as? EngineRenderer)?.gore.counts as Any), \(Self.redness(picture)) pixels of blood"); try CityRenderHarness.save(Self.stamped(picture), to: out.appendingPathComponent(file)) } } } } } } }

        /// Four stills at the closest zoom, by day, 1840 wide: a soldier, a civilian, a feeding zombie and one that lost an arm. Set CGC_BATTLE_MOMENTS.
        /// Whoever has nobody in front and few others within 1.5 units is tried first. The finished picture decides: drawn alone, the figure must be in
        /// the middle third, and at least 80 % of its pixels must look the same in the full picture. It searches the battle up to 60 s.
        func momentStills(_ startAt: Double, until endAt: Double) throws { sample = CityPalette.frame(date: start, demo: false, dayFraction: 0.5).sample
            guard let w = crowd else { return }; let view = CGSize(width: 920, height: 620), ss: CGFloat = 2, W = Int(view.width * ss), H = Int(view.height * ss), close: CGFloat = 14
            var want = ["soldier", "civilian", "feeding", "torn-arm"]; let eye = SIMD3<Float>(1, 1, Float(2 * IsoProjection.fy / IsoProjection.fz))
            func place(_ b: CrowdBody) -> SIMD3<Float> { SIMD3(Float(b.x), Float(b.y), Float(b.z)) / 64 }
            func flat(_ b: CrowdBody) -> CGPoint { let p = place(b), q = IsoProjection.project(CGFloat(p.x), CGFloat(p.y)); return CGPoint(x: q.x, y: q.y - CGFloat(p.z) * IsoProjection.fz) }
            func bodies() -> [CrowdBody] { var rows = [CrowdBody](repeating: CrowdBody(), count: SimDriver.capacity); let n = rows.withUnsafeMutableBufferPointer { w.writeCrowd(into: $0) }; return Array(rows.prefix(n)) }
            func fits(_ b: CrowdBody, _ tag: String) -> Bool { guard b.generation != 0, let kind = BodyKind(rawValue: b.kind), let posture = Posture(rawValue: b.posture), posture != .dead, posture != .down else { return false }
                let sick = kind == .zombie || kind == .runner, look = Int(b.look >> 8) % Mangle.sickLooks
                switch tag { case "soldier": return Life.isArmed(kind); case "civilian": return kind == .civilian; case "feeding": return sick && posture == .feeding; default: return sick && posture != .feeding && posture != .crawling && look == 0 } }
            func candidates(_ tag: String, _ rows: [CrowdBody]) -> [(row: Int, score: Float)] { let living = rows.indices.filter { rows[$0].generation != 0 }; var out: [(row: Int, score: Float)] = []
                func lies(_ b: CrowdBody) -> Bool { b.posture == Posture.dead.rawValue || b.posture == Posture.down.rawValue }
                func hidden(_ p: SIMD3<Float>) -> Bool { for side: Float in [0, 0.8, -0.8] { let from = SIMD3<Float>(p.x + side, p.y, p.z + 0.5); if w.frame.solids.trace(from: from + eye * 0.2, to: from + eye * 60) != nil { return true } }; return false }
                for i in living where fits(rows[i], tag) { let p = place(rows[i]), q = flat(rows[i]); if hidden(p) { continue }
                    var beside: Float = 0, before: Float = 0
                    for j in living where j != i && !lies(rows[j]) { let o = place(rows[j]), far = simd_distance(o, p); if far >= 8 { continue }
                        if far < 1.5 { beside += 1 }; let s = flat(rows[j]); if o.x + o.y > p.x + p.y, abs(s.x - q.x) < 2.2, s.y - q.y < 4 { before += 1 } }
                    let turn = Float(rows[i].yaw) * Float.pi / 128, towards: Float = (cos(turn) + sin(turn)) * 0.7071
                    // Faces and wounds are on the front; a feeder bends over its meal and is let off.
                    if tag != "feeding", towards < 0.35 { continue }
                    let aims: Float = rows[i].posture == Posture.aiming.rawValue ? 1 : 0, pose: Float = tag == "soldier" ? aims - abs(towards - 0.8) : towards
                    out.append((row: i, score: pose - 3 * before - 2 * beside)) }
                return out.sorted { $0.score > $1.score } }
            func pixels(_ image: CGImage) -> [UInt32] { let w = image.width, h = image.height; var p = [UInt32](repeating: 0, count: w * h)
                p.withUnsafeMutableBytes { buf in let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
                    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h)) }
                return p }
            func alike(_ a: UInt32, _ b: UInt32) -> Bool { for k: UInt32 in [0, 8, 16] where abs(Int((a >> k) & 255) - Int((b >> k) & 255)) > 12 { return false }; return true }
            var t = startAt, saved: [String: Int] = [:]
            while !want.isEmpty, t <= endAt { advance(to: t)
                for tag in want { for cand in candidates(tag, bodies()).prefix(2) where cand.score > (tag == "feeding" ? -14 : -4) {
                    let at = flat(bodies()[cand.row]), cam = CityCamera(scale: close, translation: CGSize(width: view.width / 2 - at.x * close, height: view.height / 2 - (at.y - 2) * close))
                    let key = CityBaseRenderKey.make(geometrySignature: CityScape.geometrySignature(of: snapshot), viewport: view, displayScale: ss, paletteBucket: 0, camera: cam, band: ZoomBand(scale: close), content: CityBaseLayerPolicy.contentBounds(staticPaths: paths))
                    var request = CityGroundPlateRequest(scape: scape, staticPaths: paths, sample: sample, key: key, cameraScale: close); request.unlit = true
                    let ground = try XCTUnwrap(CityGroundPlate.render(request)), RT = t + 2.0 / 30, date = start + RT
                    old.watch(life.road); let frame = old.frame(scape: scape, staticPaths: paths, date: date, band: .street, reduceMotion: false, sample: sample, fantasyShowcase: nil, demo: true)
                    let scene = EngineScene(frame: frame, date: date, colors: .init(key: 0, sample: sample), skySample: sample, stages: old.stages, scape: scape, paths: paths, palette: AppTheme.graphite.palette, ground: ground, camera: cam, band: ZoomBand(scale: close), viewport: view, scale: ss, selected: nil, tip: nil)
                    feeder.step(.init(scape: scape, paths: paths, frame: frame, sample: sample, stages: old.stages, date: date, density: close * ss, pulse: pulse)); life.look(at: scene.closeUp); stage.apply(feeder.take())
                    // The same step three times: everybody, only the chosen one, nobody.
                    let rows = bodies(), steps = stage.world.crowd; guard cand.row < rows.count, rows[cand.row].generation != 0 else { continue }
                    func drawn(_ frames: Int, _ show: (Int) -> Bool) throws -> CGImage? { guard steps.step(capacity: rows.count, at: RT, duration: 0, fill: { buf in for i in rows.indices { buf[i] = show(i) ? rows[i] : CrowdBody() }; return rows.count }) else { return nil }
                        for _ in 1..<frames { _ = stage.image(scene, time: RT); usleep(30_000) }; return stage.image(scene, time: RT) }
                    guard let picture = try drawn(100, { _ in true }), let one = try drawn(3, { $0 == cand.row }), let none = try drawn(3, { _ in false }) else { print("BATTLE moment \(tag): no step buffer free"); continue }
                    let full = pixels(picture), only = pixels(one), empty = pixels(none); var total = 0, middle = 0, seen = 0
                    for y in 0..<H { for x in 0..<W { let k = y * W + x; if only[k] != empty[k] { total += 1; if x >= W / 3, x < 2 * W / 3, y >= H / 3, y < 2 * H / 3 { middle += 1 }; if alike(full[k], only[k]) { seen += 1 } } } }
                    let good = middle >= 2000 && seen * 5 >= total * 4; print("BATTLE moment \(tag) at \(place(rows[cand.row])) at \(t) s: \(total) pixels of the figure, \(middle) in the middle third, \(total == 0 ? 0 : seen * 100 / total) % unobscured, score \(cand.score)\(good ? ", saved" : "")")
                    if good { try CityRenderHarness.save(Self.stamped(picture), to: out.appendingPathComponent("\(name)-moment-\(tag)-\(saved[tag, default: 0] + 1).png")); saved[tag, default: 0] += 1; if saved[tag] == 3 { want.removeAll { $0 == tag } }; break } } }
                t += 0.5 }
            for tag in want where saved[tag] == nil { print("BATTLE no moment for \(tag) up to \(endAt) s") } }

        // Models nobody has seen before are still being built: the film waits for them.
        if ProcessInfo.processInfo.environment["CGC_BATTLE_MOMENTS"] == "only" { try momentStills(from, until: from + 60); return }
        do { let (scene, input) = moment(from); feeder.step(input); life.look(at: scene.closeUp); stage.apply(feeder.take()); var n = 0; while n < 600 { n += 1; _ = stage.image(scene, time: from); if (stage.world as? EngineRenderer)?.isSettled == true, n > 2 { break }; usleep(30_000) }; print("BATTLE start settled after \(n) pictures") }
        let wanted = ProcessInfo.processInfo.environment["CGC_BATTLE_STILLS"]; if wanted == "first" { try stills(after: 0, ["day", "snow"]); return }
        aim(); (camera, plate) = try look(zoom); stand(from, "first view"); var skipped = 0.0
        if ProcessInfo.processInfo.environment["CGC_BATTLE_COST"] != nil { PassClock.shared = PassClock(stage.engine.queue.device) }; defer { PassClock.shared = nil }
        let film = try Film(out.appendingPathComponent("\(name)-TEST-SCENARIO.mp4"), width: Int(size.width * scale), height: Int(size.height * scale)); defer { film.finish() }
        for n in 0..<Int(seconds * 30) { var t = from + skipped + Double(n) / 30; try autoreleasepool {
            // Each view stands still. The next one is a cut to wherever the fight is by then; the second one waits for a window about to burst.
            let part = views[n * views.count / Int(seconds * 30)], cut = n > 0 && part != views[(n - 1) * views.count / Int(seconds * 30)]
            if cut { zoom = part; if part == views[1], views.count > 2 { let at = t; aimAtWindow(&t); skipped += t - at } else { aim() }; (camera, plate) = try look(zoom); stand(t, "view at \(zoom)") }
            let (scene, input) = moment(t); feeder.step(input); life.look(at: scene.closeUp)
            advance(to: t + 1.0 / 30)
            let changes = feeder.take(); for case .edit in changes { edits += 1; struck += 1 }; given = changes.count
            stage.apply(changes)
            let picture = try XCTUnwrap(stage.image(scene, time: t + 1.0 / 30)), marked = Self.stamped(picture)
            try film.add(marked)
            if n % 75 == 0, let w = crowd { let c = w.store.columns, here = SIMD2(Float(mid.x), Float(mid.y))
                let sick = (0..<w.store.rows).filter { c.flags[$0].contains(.alive) && (c.kind[$0] == .zombie || c.kind[$0] == .runner) && c.posture[$0] != .dead && c.posture[$0] != .down && simd_distance(c.place[$0], here) < 8 }.map { c.place[$0] }
                let gaps = sick.indices.map { i in sick.indices.reduce(Float(9)) { $1 == i ? $0 : min($0, simd_distance(sick[i], sick[$1])) } }.sorted()
                if !gaps.isEmpty { print("BATTLE gaps between \(gaps.count) sick on their feet: nearest neighbour median \(gaps[gaps.count / 2]), a tenth under \(gaps[gaps.count / 10]) units") }
                let armed = (0..<w.store.rows).filter { c.flags[$0].contains(.alive) && Life.isArmed(c.kind[$0]) && c.posture[$0] != .dead }, middle = armed.reduce(SIMD2<Float>.zero) { $0 + c.place[$1] } / Float(max(1, armed.count))
                print("BATTLE at \(Int(t)) s: \(armed.count) soldiers about \(middle), looking at \(mid), \(w.life.tally)") }
            if n % 60 == 45 { try CityRenderHarness.save(marked, to: out.appendingPathComponent("\(name)-\(Double(n) / 30).png")) } } }
        if let passes = EngineStage.passes { print("BATTLE COST GPU ms a frame at zoom \(zoom): \(passes)"); PassClock.shared = nil }
        if ProcessInfo.processInfo.environment["CGC_BATTLE_MOMENTS"] != nil { try momentStills(from + seconds + skipped, until: from + seconds + skipped + 60) }
        if wanted != nil { try stills(after: seconds + skipped, ["day", "night", "rain", "snow"]) }
        steps.sort()
        let end = life.report()
        print(String(format: "BATTLE (invented jobs) on the live city: %d people before, %d bodies after; %d wall edits in %.0f s; one step with bricks and rows, two threads: median %.2f p95 %.2f worst %.2f ms",
                     people, end.population, edits, seconds, steps[steps.count / 2], steps[steps.count * 95 / 100], steps.last!))
        for (name, all) in zip(["fight", "life", "paths", "move"], parts) { let v = all.sorted(); if !v.isEmpty { print(String(format: "BATTLE part \(name): median %.3f p95 %.3f worst %.2f ms", v[v.count / 2], v[v.count * 95 / 100], v.last!)) } }
        print("BATTLE steps over 8 ms: \(slow.count) of \(steps.count)"); for l in slow.sorted(by: { $0.0 > $1.0 }).prefix(12) { print("BATTLE slow " + l.1) }
        if pulse == nil { XCTAssertGreaterThan(end.population, people) }; XCTAssertEqual(wrong, 0, "steps on which a side was not what the pulse says")
    }

    /// Pixels far redder than green or blue and dark, as blood is and little else in the city.
    private static func redness(_ image: CGImage) -> Int { let c = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height)); let p = c.data!.assumingMemoryBound(to: UInt8.self)
        return (0..<image.width * image.height).count { let r = Int(p[$0 * 4]), g = Int(p[$0 * 4 + 1]), b = Int(p[$0 * 4 + 2]); return r > 40 && r < 190 && r > 2 * g + 12 && r > 2 * b - 10 } }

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
            XCTAssertTrue(feed.append(b, withPresentationTime: CMTime(value: CMTimeValue(n), timescale: 30))); n += 1 }
        func finish() { input.markAsFinished(); let done = DispatchSemaphore(value: 0); writer.finishWriting { done.signal() }; done.wait() } }
}
