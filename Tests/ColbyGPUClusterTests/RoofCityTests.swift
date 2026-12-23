import AppKit
import os
@testable import VoxelEngine
@testable import WorldSim
import XCTest
import simd
@testable import ColbyGPUCluster

/// The quiet live city at noon with its people on the roofs: how many there are, and pictures of the fullest. CGC_ROOF_OUT names the folder.
@MainActor final class RoofCityTests: XCTestCase {
    func testPeopleOnTheRoofsOfTheRealCity() throws { try show(siege: false) }
    /// TEST SCENARIO, NOT CLUSTER DATA: an outbreak played at the door of a house whose roof is full.
    func testTheHordeClimbsToARoofOfTheRealCity() throws { try show(siege: true) }

    private func show(siege: Bool) throws {
        guard let folder = ProcessInfo.processInfo.environment["CGC_ROOF_OUT"] else { throw XCTSkip("pictures; set CGC_ROOF_OUT") }
        let out = URL(fileURLWithPath: folder); try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let snapshot = try CityScenario.readSnapshot(URL(fileURLWithPath: "/tmp/cgc-live-snap.json")), stage = try XCTUnwrap(CityEngine().flatMap { EngineStage($0) }, "needs an Apple GPU")
        let scape = CityScape.build(snapshot: snapshot), paths = CitySceneStaticPaths(scape: scape), old = CityWorldSimulation(), start = snapshot.generatedAt
        old.reconcile(scape: scape, date: start, reduceMotion: false, observation: snapshot.fixtureObservation())
        let sample = CityPalette.frame(date: start, demo: false, dayFraction: 0.5).sample, size = CGSize(width: 640, height: 400), scale: CGFloat = 2, zoom: CGFloat = siege ? 5.5 : 2.6
        func frame(_ t: Double) -> CityFrameState { old.frame(scape: scape, staticPaths: paths, date: start + t, band: .street, reduceMotion: false, sample: sample, fantasyShowcase: nil, demo: true) }
        func input(_ t: Double, _ f: CityFrameState) -> CityEngineFeed.Input { .init(scape: scape, paths: paths, frame: f, sample: sample, stages: old.stages, date: start + t, density: zoom * scale, pulse: nil) }
        let clock = OSAllocatedUnfairLock(initialState: 0.0), feeder = EngineFeeder(clock: { clock.withLock { $0 } }), life = feeder.life; var steps: [Double] = []
        feeder.populate(stage.world); feeder.step(input(0, frame(0))); life.show(); life.catchUp()
        let world = try XCTUnwrap(Mirror(reflecting: life).children.first { $0.label == "world" }?.value as? CrowdWorld)
        func advance(to t: Double) { clock.withLock { $0 = t }; let began = CACurrentMediaTime(); life.catchUp(); steps.append((CACurrentMediaTime() - began) * 1000) }
        for t in 1...300 { advance(to: Double(t) / 30) }
        let homes = world.residency(), view = world.roofs.view, order = homes.indices.sorted { homes[$0].roof > homes[$1].roof }
        steps.removeFirst(30); steps.sort()
        print("ROOFS of the live city: \(homes.reduce(0) { $0 + $1.residents }) people, \(homes.reduce(0) { $0 + $1.roof }) on \(homes.filter { $0.roof > 0 }.count) roofs with \(world.roofs.used) places, \(homes.reduce(0) { $0 + $1.waiting }) still inside for want of room; bytes \(Double(world.bytes) / 1e6) MB")
        print(String(format: "ROOFS steps median %.2f p95 %.2f worst %.2f ms, %d over 10", steps[steps.count / 2], steps[steps.count * 95 / 100], steps.last!, steps.filter { $0 > 10 }.count))
        for k in order where homes[k].residents > 0 { print("ROOFS \(scape.blocks[k].node.name): \(homes[k].roof) up of \(view.count[k]) places on \(Int(world.roofs.area[k])) units, \(homes[k].waiting) waiting inside, door \(world.staff[k].door)") }
        var from = 10.0
        /// Four seconds of the city with that point in the middle, and a picture of the last.
        func shoot(_ mid: SIMD3<Float>, _ name: String) throws {
            let at = IsoProjection.project(CGFloat(mid.x), CGFloat(mid.y), CGFloat(mid.z)), camera = CityCamera(scale: zoom, translation: CGSize(width: size.width / 2 - at.x * zoom, height: size.height / 2 - at.y * zoom))
            let key = CityBaseRenderKey.make(geometrySignature: CityScape.geometrySignature(of: snapshot), viewport: size, displayScale: scale, paletteBucket: 0, camera: camera, band: ZoomBand(scale: zoom), content: CityBaseLayerPolicy.contentBounds(staticPaths: paths))
            var request = CityGroundPlateRequest(scape: scape, staticPaths: paths, sample: sample, key: key, cameraScale: zoom); request.unlit = true
            let plate = try XCTUnwrap(CityGroundPlate.render(request)); var picture: CGImage?
            for _ in 0..<(siege ? 15 : 60) { try autoreleasepool { old.watch(life.road); let t = from, f = frame(t); from += 1.0 / 15
                let scene = EngineScene(frame: f, date: start + t, colors: .init(key: 0, sample: sample), skySample: sample, stages: old.stages, scape: scape, paths: paths, palette: AppTheme.graphite.palette, ground: plate, camera: camera, band: ZoomBand(scale: zoom), viewport: size, scale: scale, selected: nil, tip: nil)
                feeder.step(input(t, f)); life.look(at: scene.closeUp); for half in 1...2 { advance(to: t + Double(half) / 30) }
                stage.apply(feeder.take()); picture = try XCTUnwrap(stage.image(scene, time: t + 2.0 / 30)) } }
            try CityRenderHarness.save(XCTUnwrap(picture), to: out.appendingPathComponent(name + ".png"))
        }
        func middle(_ k: Int) -> SIMD3<Float> {
            let all = (0..<Int(world.roofs.view.count[k])).map { world.roofs.view.place(UInt16(k), UInt16($0))! }; return all.reduce(SIMD3<Float>.zero) { $0 + SIMD3($1.at.x, $1.at.y, $1.z) } / Float(all.count) }
        guard siege else { for (n, k) in order.prefix(3).enumerated() where homes[k].roof > 0 { try shoot(middle(k), "roof-\(n)-\(scape.blocks[k].node.name)") }; return }

        let c = world.store.columns, eye = SIMD3<Float>(1, 1, Float(2 * IsoProjection.fy / IsoProjection.fz)), solids = try XCTUnwrap(Mirror(reflecting: life).children.first { $0.label == "solids" }?.value as? any Solids)
        /// Nothing stands between that point and the camera.
        func isSeen(_ p: SIMD3<Float>) -> Bool { solids.trace(from: p + eye * 0.4, to: p + eye * 40) == nil }
        // Of the roofs with room for more, the one with most of its wall in plain sight of the camera from the street to the top.
        struct Front { var k = 0, seen = 0, top: Float = 0, sum = SIMD2<Float>.zero, places = 0, free = 0 }
        let ground = world.footing.view, roofs = world.roofs; var fronts: [Int: Front] = [:]
        for k in homes.indices where world.staff[k].door >= 0 { for s in 0..<Int(view.count[k]) { let q = view.place(UInt16(k), UInt16(s))!
            fronts[Int(q.piece), default: Front(k: k)].places += 1; if !roofs.taken[Int(view.first[k]) + s] { fronts[Int(q.piece)]!.free += 1 } } }
        for y in 0..<ground.depth { for x in 0..<ground.width { let n = world.footing.highNode(y * ground.width + x); guard n >= 0, let piece = roofs.piece(n), fronts[Int(piece)] != nil else { continue }
            for (dx, dy) in [(1, 0), (0, 1)] where x + dx < ground.width && y + dy < ground.depth { let m = world.footing.highNode((y + dy) * ground.width + x + dx); if m >= 0, roofs.piece(m) == piece { continue }
                let q = ground.center(y * ground.width + x) + SIMD2(Float(dx), Float(dy)), top = Float(ground.z[n]), foot = solids.support([q.x, q.y, top + 0.4]).z
                guard foot < top - 2, foot > top - Life.highest, stride(from: foot + 0.3, to: top + 1, by: 0.5).allSatisfy({ isSeen([q.x, q.y, $0]) }) else { continue }
                fronts[Int(piece)]!.seen += 1; fronts[Int(piece)]!.sum += q; fronts[Int(piece)]!.top = max(fronts[Int(piece)]!.top, top) } } }
        for (n, f) in fronts.sorted(by: { $0.key < $1.key }) { print("ROOFS piece \(n) of \(scape.blocks[f.k].node.name): \(f.places) places, \(f.free) free, top \(f.top), \(f.seen) half units of wall in plain sight") }
        let best = try XCTUnwrap(fronts.values.filter { $0.free >= 5 && $0.free < $0.places && $0.seen > 0 }.max { ($0.seen, $0.places) < ($1.seen, $1.places) }, "no roof with people on it can be seen"), k = best.k, door = world.spots[world.staff[k].door].at
        // The outbreak comes from the camera's side, far enough off for people to reach the door.
        let front = best.sum / Float(best.seen), source = (0..<world.spotCount).map { world.spots[$0].at }.filter { abs($0.z - door.z) < 1.5 && simd_distance($0, door) > 9 && simd_distance([$0.x, $0.y], front) > 7 }.min { simd_distance([$0.x, $0.y], front) < simd_distance([$1.x, $1.y], front) } ?? door
        func upThere() -> Int { (0..<world.store.rows).filter { c.flags[$0].contains(.alive) && c.home[$0] != Store.none && RoofView.isUp(c.goal[$0]) && RoofView.roof(c.goal[$0]) == k && c.kind[$0] == .civilian && world.isOnRoof($0) }.count }
        /// On a wall that faces the camera, well off the ground, with no house in front.
        func inSight() -> [Int] { climbers().filter { let a = Float(c.yaw[$0]) * (2 * .pi / 65536)
            return min(cos(a), sin(a)) < -0.7 && c.height[$0] > world.life.minds[$0].post.y + 0.4 && isSeen([c.place[$0].x, c.place[$0].y, c.height[$0] + 0.5]) } }
        func climbers() -> [Int] { (0..<world.store.rows).filter { c.flags[$0].contains(.alive) && c.posture[$0] == .climbing && RoofView.isUp(c.goal[$0]) } }
        life.play(.outbreak(at: source, count: 220)); let before = upThere(); var fled = before
        print("ROOFS outbreak \(simd_distance(source, door)) from the door of \(scape.blocks[k].node.name), \(before) of \(view.count[k]) places taken")
        var most = 0, reached: Double?, shot = false, wrong = 0
        while from < 130, reached == nil || !shot { from += 1.0 / 30; advance(to: from); let now = climbers(); most = max(most, now.count); fled = max(fled, upThere())
            if Int((from * 30).rounded()) % 90 == 0 { let w = world.life.walls, near = (0..<world.store.rows).filter { i in c.flags[i].contains(.alive) && (c.kind[i] == .zombie || c.kind[i] == .runner) && w.near.contains { c.place[i].x > $0.low.x && c.place[i].y > $0.low.y && c.place[i].x < $0.high.x && c.place[i].y < $0.high.y } }.count
                print("ROOFS \(Int(from)) s: \(w.feet.count) places to climb at \(w.near.count) roofs, \(w.feet.filter { $0.into.x + $0.into.y < 0 && isSeen([$0.at.x, $0.at.y, $0.z + 2]) }.count) in sight; \(world.life.tally.horde) in the horde, \(near) near, \(now.count) climbing, \(inSight().count) in sight; \(upThere()) people up there, \(world.roofs.view.horde[k]) of the horde") }
            let r = world.residency(); if zip(r, homes).contains(where: { $0.residents != $1.residents || $0.inside + $0.outside != $0.residents }) { wrong += 1 }
            if !shot { let seen = inSight(), top = world.life.minds
                // Five and more of them side by side, with the edge of the roof in the picture.
                for i in seen where top[i].post.x - c.height[i] < 6 { let group = seen.filter { simd_distance(c.place[$0], c.place[i]) < 5 && top[$0].post.x - c.height[$0] < 7 }; guard group.count > 4 else { continue }
                    shot = true; print("ROOFS picture at \(from) s: \(group.count) on the wall in sight, \(upThere()) people up there"); try shoot([c.place[i].x, c.place[i].y, top[i].post.x - 1.5], "siege-climbing"); break } }
            if reached == nil, let up = homes.indices.first(where: { world.roofs.view.horde[$0] > 2 }) { _ = up; reached = from } }
        print("ROOFS siege of \(scape.blocks[k].node.name), \(middle(k).z - door.z) units high: \(most) on the walls at once, on a roof after \(reached.map { "\($0 - 10) s" } ?? "never"), \(fled) people up there at most, \(world.life.tally)")
        XCTAssertGreaterThan(most, 5); XCTAssertNotNil(reached); XCTAssertEqual(wrong, 0); XCTAssertTrue(shot, "never five in sight at once")
    }
}
