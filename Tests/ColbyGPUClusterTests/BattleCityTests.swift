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
            while from < 240, near.count < 12 || from < (Double(ProcessInfo.processInfo.environment["CGC_BATTLE_FROM"] ?? "") ?? 20.1) { from += 1.0 / 30; advance(to: from)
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

        /// Nothing stands between this spot and whoever looks at the picture along the view ray: no roof, tree or canopy.
        let query = stage.world.query
        func unblocked(_ p: SIMD2<Float>) -> Bool { let eye = SIMD3<Float>(0.5, 0.5, 0.62), chest = SIMD3<Float>(p.x, p.y, 0.9); for k in 2..<80 where query.isSolid(chest + eye * Float(k)) { return false }; return true }
        /// Turns to where the two sides are at each other's throats: the last second's wounds that no building hides, those with both close by first, and only so much of the way at once.
        func aim(_ part: Float = 1, within reach: Float = 5) { guard pulse != nil else { return }
            guard let w = crowd else { return }; let c = w.store.columns, up = (0..<w.store.rows).filter { c.flags[$0].contains(.alive) && c.posture[$0] != .dead && c.posture[$0] != .down }
            let sick = up.filter { c.kind[$0] == .zombie || c.kind[$0] == .runner }.map { c.place[$0] }, armed = up.filter { Life.isArmed(c.kind[$0]) }.map { c.place[$0] }, old = SIMD2(Float(mid.x), Float(mid.y))
            func close(_ a: [SIMD2<Float>], _ p: SIMD2<Float>) -> [SIMD2<Float>] { a.filter { simd_distance($0, p) < reach } }
            var best: (at: SIMD2<Float>, score: Float)?; let seen = hot.suffix(300).map(\.place).filter(unblocked)
            for p in seen { let both = min(close(sick, p).count, close(armed, p).count), score = Float(min(12, close(seen, p).count) + 4 * min(12, both)) * (part < 1 && simd_distance(p, old) < 9 ? 2 : 1); if score > best?.score ?? 0 { best = (p, score) } }
            guard let best else { return }; let there = [close(sick, best.at), close(armed, best.at), [best.at]].filter { !$0.isEmpty }.map { $0.reduce(.zero, +) / Float($0.count) }, new = old + (there.reduce(.zero, +) / Float(there.count) - old) * part
            mid = CGPoint(x: CGFloat(new.x), y: CGFloat(new.y)) }
        /// A body's middle on screen, raised so the whole figure sits near the middle of the view, as a world point to centre on.
        func above(_ p: SIMD2<Float>, _ lift: CGFloat = 1.9) -> CGPoint { let q = IsoProjection.project(CGFloat(p.x), CGFloat(p.y)), u = IsoProjection.unproject(CGPoint(x: q.x, y: q.y - lift)); return CGPoint(x: u.x, y: u.y) }
        enum Moment: String, CaseIterable { case faceOff, feeding, tornArm, reloading }
        /// How many people stand in a view of this size centred on a projected point.
        func peopleInView(_ at: CGPoint, zoom: CGFloat, size: CGSize) -> Int { guard let w = crowd else { return 99 }; let c = w.store.columns; var n = 0
            for i in 0..<w.store.rows where c.generation[i] != 0 && c.kind[i].rawValue <= BodyKind.medic.rawValue { let q = IsoProjection.project(CGFloat(c.place[i].x), CGFloat(c.place[i].y)); let dx = (q.x - at.x) * zoom, dy = (q.y - at.y) * zoom
                if abs(dx) <= size.width / 2 + zoom && dy >= -size.height / 2 - zoom && dy <= size.height / 2 + zoom { n += 1 } }
            return n }
        /// The nearest body (to where we look now) in the wanted situation that can be seen whole and has few neighbours in view; nil if none.
        func spot(_ m: Moment, zoom: CGFloat, size: CGSize, old: SIMD2<Float>) -> CGPoint? { guard let w = crowd else { return nil }; let c = w.store.columns, minds = w.life.minds
            let up = (0..<w.store.rows).filter { c.generation[$0] != 0 && c.flags[$0].contains(.alive) && c.posture[$0] != .dead }
            let armed = up.filter { Life.isArmed(c.kind[$0]) }, sick = up.filter { c.kind[$0] == .zombie || c.kind[$0] == .runner }
            var cands: [(mid: CGPoint, checks: [SIMD2<Float>], where: SIMD2<Float>)] = []
            switch m {
            case .faceOff:
                for i in armed where c.posture[i] != .down && minds[i].act != .reload { let p = c.place[i]; var near: (Float, Int)?
                    for j in sick { let d = simd_distance(c.place[j], p); if d <= 3, near == nil || d < near!.0 { near = (d, j) } }
                    if let (_, j) = near { let q = c.place[j]; cands.append((above((p + q) / 2, 2.3), [p, q], p)) } }
            case .feeding:
                for i in sick where c.posture[i] == .feeding || minds[i].act == .grabbing { cands.append((above(c.place[i], 2.4), [c.place[i]], c.place[i])) }
            case .tornArm:
                for i in sick { let look = Int(c.look[i] >> 8) % Mangle.sickLooks; if look == 0 || look == 5 || minds[i].has(Mind.arms) { cands.append((above(c.place[i]), [c.place[i]], c.place[i])) } }
            case .reloading:
                for i in armed where minds[i].act == .reload { cands.append((above(c.place[i]), [c.place[i]], c.place[i])) } }
            for k in cands.sorted(by: { simd_distance($0.where, old) < simd_distance($1.where, old) }) {
                let at = IsoProjection.project(CGFloat(k.mid.x), CGFloat(k.mid.y))
                guard k.checks.allSatisfy(unblocked), peopleInView(at, zoom: zoom, size: size) <= 8 else { continue }
                return k.mid }
            return nil }
        func look(_ zoom: CGFloat) throws -> (CityCamera, CityBaseFrame) { let at = IsoProjection.project(mid.x, mid.y), camera = CityCamera(scale: zoom, translation: CGSize(width: size.width / 2 - at.x * zoom, height: size.height / 2 - at.y * zoom))
        let key = CityBaseRenderKey.make(geometrySignature: CityScape.geometrySignature(of: snapshot), viewport: size, displayScale: scale, paletteBucket: 0, camera: camera, band: ZoomBand(scale: zoom),
                                         content: CityBaseLayerPolicy.contentBounds(staticPaths: paths))
        var request = CityGroundPlateRequest(scape: scape, staticPaths: paths, sample: sample, key: key, cameraScale: zoom); request.unlit = true
        return (camera, try XCTUnwrap(CityGroundPlate.render(request))) }
        var (camera, plate) = try look(zoom)
        func moment(_ t: Double) -> (EngineScene, CityEngineFeed.Input) {
            let date = start + t, frame = old.frame(scape: scape, staticPaths: paths, date: date, band: .street, reduceMotion: false, sample: sample, fantasyShowcase: nil, demo: true)
            return (EngineScene(frame: frame, date: date, colors: .init(key: 0, sample: sample), skySample: sample, stages: old.stages, scape: scape, paths: paths, palette: AppTheme.graphite.palette,
                                ground: plate, camera: camera, band: ZoomBand(scale: camera.scale), viewport: size, scale: scale, selected: nil, tip: nil),
                    .init(scape: scape, paths: paths, frame: frame, sample: sample, stages: old.stages, date: date, density: zoom * scale, pulse: pulse)) }

        /// The fight goes on under other skies, a second and a half each, seen from the street and from close by.
        func stills(after: Double, _ skies: Set<String>) throws { var t = from + after
            for (sky, day, air) in [("day", 0.5, nil), ("night", 0.0, nil), ("rain", 0.42, \Sky.rain), ("snow", 0.44, \Sky.snowfall)] as [(String, Double, WritableKeyPath<Sky, Float>?)] where skies.contains(sky) { sample = CityPalette.frame(date: start, demo: false, dayFraction: day).sample
                for close in [CGFloat(1.6), 3.4] { aim(); (camera, plate) = try look(close)
                    for n in 1...22 { t += 1.0 / 15; try autoreleasepool { let (scene, input) = moment(t); feeder.step(input); life.look(at: scene.closeUp); advance(to: t - 1.0 / 30); advance(to: t)
                        stage.apply(feeder.take().map { if case .sky(var s) = $0, let air { s[keyPath: air] = 0.9; if air == \.rain { s.wet = 0.9; s.overcast = 0.8 } else { s.snow = 0.9 }; return .sky(s) }; return $0 })
                        if n == 22 { for _ in 0..<50 { _ = stage.image(scene, time: t); usleep(30_000) }; let picture = try XCTUnwrap(stage.image(scene, time: t)), file = "\(name)-\(sky)-\(close < 2 ? "street" : "close").png"
                            print("BATTLE still \(file) at \(mid): \(hot.count) wounds in the last second, \(wounds) wounds so far, \((stage.world as? EngineRenderer)?.gore.counts as Any), \(Self.redness(picture)) pixels of blood"); try CityRenderHarness.save(Self.stamped(picture), to: out.appendingPathComponent(file)) } } } } } }

        /// One still of each kind of moment at the closest zoom, by day, 1840 wide, and one a little wider. Set CGC_BATTLE_MOMENTS.
        /// The camera is the one OneSpaceCityTests uses, on the body itself (not its feet raised), and it is drawn at the newest
        /// crowd step. Each candidate is proved on the finished picture: the people pass alone draws the chosen figure, and its
        /// pixels are counted in the middle third; too few and the next candidate is tried. It searches the battle up to 60 s.
        func momentStills(_ startAt: Double, until endAt: Double) throws { sample = CityPalette.frame(date: start, demo: false, dayFraction: 0.5).sample
            let view = CGSize(width: 920, height: 620), ss: CGFloat = 2, W = Int(view.width * ss), H = Int(view.height * ss)
            var want: [(String, Moment, CGFloat)] = [("face-off", .faceOff, 14), ("feeding", .feeding, 14), ("torn-arm", .tornArm, 14), ("reloading", .reloading, 14), ("wide", .faceOff, 9)]
            let eye = SIMD3<Float>(1, 1, Float(2 * IsoProjection.fy / IsoProjection.fz))
            func visible(_ p: SIMD2<Float>) -> Bool { guard let w = crowd else { return false }
                return [SIMD2<Float>(0, 0), [0.8, 0], [-0.8, 0]].allSatisfy { o in let q = SIMD3(p.x + o.x, p.y + o.y, 0.5); return w.frame.solids.trace(from: q + eye * 0.2, to: q + eye * 60) == nil } }
            struct Candidate { let middle: SIMD2<Float>, row: Int, subject: SIMD2<Float>, score: Float }
            func candidates(_ m: Moment) -> [Candidate] { guard let w = crowd else { return [] }
                let c = w.store.columns, minds = w.life.minds, old = SIMD2<Float>(Float(mid.x), Float(mid.y))
                let up = (0..<w.store.rows).filter { c.generation[$0] != 0 && c.flags[$0].contains(.alive) && c.posture[$0] != .dead }
                let armed = up.filter { Life.isArmed(c.kind[$0]) }, sick = up.filter { c.kind[$0] == .zombie || c.kind[$0] == .runner }
                var out: [Candidate] = []
                func add(_ row: Int, _ middle: SIMD2<Float>, _ subject: SIMD2<Float>, _ score: Float) { let seen = visible(subject)
                    out.append(.init(middle: middle, row: row, subject: subject, score: score + (seen ? 1000 : 0) - 0.05 * simd_distance(c.place[row], old))) }
                switch m {
                case .faceOff:
                    for i in armed where c.posture[i] != .down && minds[i].act != .reload { let p = c.place[i]; var near: (Float, Int)?
                        for j in sick { let d = simd_distance(c.place[j], p); if d <= 3, near == nil || d < near!.0 { near = (d, j) } }
                        if let (d, j) = near { let q = c.place[j]; add(i, (p + q) / 2, p, 2 - d - (visible(q) ? 0 : 500)) } }
                case .feeding: for i in sick where c.posture[i] == .feeding || minds[i].act == .grabbing { add(i, c.place[i], c.place[i], c.posture[i] == .feeding ? 1 : 0) }
                case .tornArm: for i in sick { let look = Int(c.look[i] >> 8) % Mangle.sickLooks; if look == 0 || look == 5 || minds[i].has(Mind.arms) { add(i, c.place[i], c.place[i], look == 0 || look == 5 ? 1 : 0) } }
                case .reloading: for i in armed where minds[i].act == .reload { add(i, c.place[i], c.place[i], 0) } }
                return out.sorted { $0.score > $1.score } }
            func pixels(_ image: CGImage) -> [UInt32] { let w = image.width, h = image.height; var p = [UInt32](repeating: 0, count: w * h)
                p.withUnsafeMutableBytes { buf in let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
                    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h)) }
                return p }
            var t = startAt
            while !want.isEmpty, t <= endAt { advance(to: t)
                for (tag, kind, close) in want { var done = false
                    for cand in candidates(kind).prefix(3) {
                        let flat = IsoProjection.project(CGFloat(cand.middle.x), CGFloat(cand.middle.y))
                        let cam = CityCamera(scale: close, translation: CGSize(width: view.width / 2 - flat.x * close, height: view.height / 2 - flat.y * close))
                        let key = CityBaseRenderKey.make(geometrySignature: CityScape.geometrySignature(of: snapshot), viewport: view, displayScale: ss, paletteBucket: 0, camera: cam, band: ZoomBand(scale: close), content: CityBaseLayerPolicy.contentBounds(staticPaths: paths))
                        var request = CityGroundPlateRequest(scape: scape, staticPaths: paths, sample: sample, key: key, cameraScale: close); request.unlit = true
                        let ground = try XCTUnwrap(CityGroundPlate.render(request)), RT = t + 2.0 / 30, date = start + RT
                        let frame = old.frame(scape: scape, staticPaths: paths, date: date, band: .street, reduceMotion: false, sample: sample, fantasyShowcase: nil, demo: true)
                        let scene = EngineScene(frame: frame, date: date, colors: .init(key: 0, sample: sample), skySample: sample, stages: old.stages, scape: scape, paths: paths, palette: AppTheme.graphite.palette, ground: ground, camera: cam, band: ZoomBand(scale: close), viewport: view, scale: ss, selected: nil, tip: nil)
                        let input = CityEngineFeed.Input(scape: scape, paths: paths, frame: frame, sample: sample, stages: old.stages, date: date, density: close * ss, pulse: pulse)
                        feeder.step(input); life.look(at: scene.closeUp); stage.apply(feeder.take())
                        var image: CGImage?
                        for _ in 0..<100 { image = try XCTUnwrap(stage.image(scene, time: RT)); usleep(30_000) }
                        guard let picture = image, let w = crowd else { continue }
                        let normal = pixels(picture)
                        // The people pass's own image of this one figure: the same rows, all empty but this one; then all empty.
                        var rows = [CrowdBody](repeating: CrowdBody(), count: SimDriver.capacity)
                        let count = rows.withUnsafeMutableBufferPointer { w.writeCrowd(into: $0) }
                        guard cand.row < count, rows[cand.row].generation != 0 else { continue }
                        let chosen = rows[cand.row], steps = stage.world.crowd
                        guard steps.step(capacity: count, at: RT, duration: 0, fill: { buf in for i in 0..<count { buf[i] = i == cand.row ? chosen : CrowdBody() }; return count }) else { continue }
                        let only = pixels(try XCTUnwrap(stage.image(scene, time: RT)))
                        let pushedEmpty = steps.step(capacity: 1, at: RT, duration: 0) { _ in 0 }
                        let none = pixels(try XCTUnwrap(stage.image(scene, time: RT)))
                        let restored = steps.step(capacity: count, at: RT, duration: 0) { buf in for i in 0..<count { buf[i] = rows[i] }; return count }
                        guard pushedEmpty, restored else { print("BATTLE moment \(tag): no step buffer free"); continue }
                        var total = 0, middle = 0, seen = 0
                        let x0 = W / 3, x1 = 2 * W / 3, y0 = H / 3, y1 = 2 * H / 3
                        for y in 0..<H { let a = y * W; for x in 0..<W { let k = a + x; if only[k] != none[k] { total += 1; if x >= x0, x < x1, y >= y0, y < y1 { middle += 1; if normal[k] != none[k] { seen += 1 } } } } }
                        print("BATTLE moment \(tag) at \(cand.subject) at \(t)s zoom \(close): \(total) pixels of the figure, \(middle) in the middle third, \(seen) in the picture")
                        if middle >= 300, seen >= 200 {
                            let file = "\(name)-moment-\(tag).png"; try CityRenderHarness.save(Self.stamped(picture), to: out.appendingPathComponent(file))
                            print("BATTLE still \(file) at \(cand.subject) at \(t)s zoom \(close), \(middle) pixels in the middle third")
                            done = true; break } }
                    if done { want.removeAll { $0.0 == tag } } }
                if !want.isEmpty { t += 0.5 } }
            for (tag, _, _) in want { print("BATTLE no moment for \(tag) up to \(endAt)s") } }

        // Models nobody has seen before are still being built: the film waits for them.
        if ProcessInfo.processInfo.environment["CGC_BATTLE_MOMENTS"] == "only" { try momentStills(from, until: from + 60); return }
        do { let (scene, input) = moment(from); feeder.step(input); life.look(at: scene.closeUp); stage.apply(feeder.take()); for _ in 0..<80 { _ = stage.image(scene, time: from); usleep(30_000) } }
        let wanted = ProcessInfo.processInfo.environment["CGC_BATTLE_STILLS"]; if wanted == "first" { try stills(after: 0, ["day", "snow"]); return }
        aim(); (camera, plate) = try look(zoom); do { let (scene, input) = moment(from); feeder.step(input); life.look(at: scene.closeUp); stage.apply(feeder.take()); for _ in 0..<80 { _ = stage.image(scene, time: from); usleep(30_000) } }
        if ProcessInfo.processInfo.environment["CGC_BATTLE_COST"] != nil { PassClock.shared = PassClock(stage.engine.queue.device) }; defer { PassClock.shared = nil }
        let film = try Film(out.appendingPathComponent("\(name)-TEST-SCENARIO.mp4"), width: Int(size.width * scale), height: Int(size.height * scale)); defer { film.finish() }
        var holdUntil = -100.0, prevPart: CGFloat?
        for n in 0..<Int(seconds * 15) { let t = from + Double(n) / 15; try autoreleasepool {
            let part = views[n * views.count / Int(seconds * 15)], cut = prevPart != nil && part != prevPart, reach: Float = part > 4.5 ? 2.5 : 5; prevPart = part; zoom = part
            if part > 4.5, pulse != nil {
                // Close up the camera settles on one concrete moment and holds it for two and a half seconds.
                if cut || n == 0 { let m = Moment.allCases[(n / 15) % Moment.allCases.count], old = SIMD2(Float(mid.x), Float(mid.y))
                    if let p = spot(m, zoom: part, size: size, old: old) ?? spot(.faceOff, zoom: part, size: size, old: old) ?? spot(.feeding, zoom: part, size: size, old: old) {
                        mid = p; holdUntil = t + 2.5; (camera, plate) = try look(part); print("BATTLE moment \(m.rawValue) at \(mid) from \(String(format: "%.1f", t)) s") } }
                else if t >= holdUntil { let was = mid; aim(0.05, within: reach); if mid != was { (camera, plate) = try look(part) } }
            } else if n > 0, pulse != nil { let was = mid; aim(cut ? 1 : 0.05, within: reach); if cut || mid != was { (camera, plate) = try look(zoom) } }
            if cut { let (scene, input) = moment(t); feeder.step(input); life.look(at: scene.closeUp); stage.apply(feeder.take()); for _ in 0..<80 { _ = stage.image(scene, time: t); usleep(30_000) } }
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
        if let passes = EngineStage.passes { print("BATTLE COST GPU ms a frame at zoom \(zoom): \(passes)"); PassClock.shared = nil }
        if ProcessInfo.processInfo.environment["CGC_BATTLE_MOMENTS"] != nil { try momentStills(from + seconds, until: from + seconds + 60) }
        if wanted != nil { try stills(after: seconds, ["day", "night", "rain", "snow"]) }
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
