import os
@testable import VoxelEngine
@testable import WorldSim
import XCTest
import simd
@testable import ColbyGPUCluster

/// TEST SCENARIO, NOT CLUSTER DATA. An outbreak invented here on the live city, to see what happens at its windows.
/// Runs only when CGC_WINDOW_OUT names a folder for its pictures.
@MainActor final class WindowCityTests: XCTestCase {
    func testWindowsOfTheRealCity() throws {
        guard let folder = ProcessInfo.processInfo.environment["CGC_WINDOW_OUT"] else { throw XCTSkip("a scenario for pictures; set CGC_WINDOW_OUT") }
        let out = URL(fileURLWithPath: folder), zoom = CGFloat(Double(ProcessInfo.processInfo.environment["CGC_WINDOW_ZOOM"] ?? "") ?? 20)
        let snapshot = try CityScenario.readSnapshot(URL(fileURLWithPath: "/tmp/cgc-live-snap.json"))
        let stage = try XCTUnwrap(CityEngine().flatMap { EngineStage($0) }, "needs an Apple GPU")
        let scape = CityScape.build(snapshot: snapshot), paths = CitySceneStaticPaths(scape: scape), old = CityWorldSimulation(), start = snapshot.generatedAt
        old.reconcile(scape: scape, date: start, reduceMotion: false, observation: snapshot.fixtureObservation())
        let size = CGSize(width: 920, height: 600), scale: CGFloat = 2, sample = CityPalette.frame(date: start, demo: false, dayFraction: 0.5).sample
        func frame(_ t: Double) -> CityFrameState { old.frame(scape: scape, staticPaths: paths, date: start + t, band: .street, reduceMotion: false, sample: sample, fantasyShowcase: nil, demo: true) }
        func input(_ t: Double) -> CityEngineFeed.Input { .init(scape: scape, paths: paths, frame: frame(t), sample: sample, stages: old.stages, date: start + t, density: zoom * scale, pulse: nil) }
        let clock = OSAllocatedUnfairLock(initialState: 0.0), feeder = EngineFeeder(clock: { clock.withLock { $0 } }), life = feeder.life
        feeder.populate(stage.world); feeder.step(input(0)); life.show(); life.catchUp()
        let w = try XCTUnwrap(Mirror(reflecting: life).children.first { $0.label == "world" }?.value as? CrowdWorld)
        var t = 0.0; func beat() { t += 1.0 / 30; let now = t; clock.withLock { $0 = now }; life.catchUp() }
        for _ in 0..<60 { beat() }
        // At the doors of the fullest machines, and of those with people on their roofs.
        let busiest = w.staff.indices.filter({ w.staff[$0].door >= 0 }).sorted(by: { w.staff[$0].inside > w.staff[$1].inside }).prefix(4)
        for k in busiest { let at = w.spots[w.staff[k].door].at
            print("WINDOW \(w.staff[k].inside) inside machine \(k), door at \(at)"); life.play(.outbreak(at: at, count: 60)) }
        let homes = w.residency()
        for k in homes.indices.filter({ homes[$0].roof > 0 && w.staff[$0].door >= 0 && !busiest.contains($0) }).sorted(by: { homes[$0].roof > homes[$1].roof }).prefix(2) {
            let m = w.truth.machines[k], door = w.spots[w.staff[k].door].at, x = Float(m.high.x) + 1.2, y = Float(m.high.y) + 1.2, g = w.frame.solids.support(SIMD3(x, y, door.z + 0.8)).z, at = SIMD3(x, y, g)
            print("WINDOW machine \(k) has \(homes[k].roof) on its roof, \(w.staff[k].inside) inside; bounds \(m.low) to \(m.high), door \(door); outbreak by its corner at \(at)"); life.play(.outbreak(at: at, count: 60)) }

        func picture(_ s: Windows.Slot, _ name: String) throws {
            feeder.step(input(t)); stage.apply(feeder.take())
            let p = s.site.pane.at, z = s.high ? zoom * 0.85 : zoom, flat = IsoProjection.project(p + SIMD3(0, 0, s.high ? -0.15 : 0.2)), camera = CityCamera(scale: z, translation: CGSize(width: size.width / 2 - flat.x * z, height: size.height / 2 - flat.y * z))
            let key = CityBaseRenderKey.make(geometrySignature: CityScape.geometrySignature(of: snapshot), viewport: size, displayScale: scale, paletteBucket: 0, camera: camera, band: ZoomBand(scale: z), content: CityBaseLayerPolicy.contentBounds(staticPaths: paths))
            var request = CityGroundPlateRequest(scape: scape, staticPaths: paths, sample: sample, key: key, cameraScale: z); request.unlit = true
            let scene = EngineScene(frame: frame(t), date: start + t, colors: .init(key: 0, sample: sample), skySample: sample, stages: old.stages, scape: scape, paths: paths, palette: AppTheme.graphite.palette, ground: try XCTUnwrap(CityGroundPlate.render(request)),
                                    camera: camera, band: ZoomBand(scale: z), viewport: size, scale: scale, selected: nil, tip: nil)
            // The bricks of a new hole are cut on their own time; the picture is taken when they are there.
            var image: CGImage?; for _ in 0..<12 { image = stage.image(scene, time: t); usleep(40_000) }
            try CityRenderHarness.save(try XCTUnwrap(image), to: out.appendingPathComponent(name + ".png"))
            print("WINDOW \(name) at \(String(format: "%.1f", t)) s: \(s.stage), \(s.look), out \(s.out), work \(s.work), \(s.fists) at it, sill \(p.z - s.foot.z) up") }
        // Nothing stands between the window (and, when known, every place a body hangs at it) and the eye.
        let eye = SIMD3<Float>(1, 1, Float(2 * IsoProjection.fy / IsoProjection.fz))
        func clear(_ p: SIMD3<Float>) -> Bool { w.frame.solids.trace(from: p, to: p + eye * 60) == nil }
        func isSeen(_ s: Site, side: Float? = nil, seats: UInt8 = 7) -> Bool {
            guard [Float(0.35), 0.9].allSatisfy({ d in clear(s.point(d, 0, 0.3)) }) else { return false }
            guard let side else { return true }
            return (0..<3).allSatisfy { k in seats & 1 << k == 0 || clear({ let p = Windows.place(s, side, k); return SIMD3(p.x, p.y, p.z + 0.35) }()) } }
        let only = Set((ProcessInfo.processInfo.environment["CGC_WINDOW_ONLY"] ?? "").split(separator: ",").map(String.init))
        func want(_ name: String) -> Bool { only.isEmpty || only.contains(name) }
        var roofFrames = 0, maxRoof = 0, maxPrey = 0
        var taken: [String: Int] = [:], shot = Set<SIMD3<Float>>(), bound = Set<Int>()
        var film: (slot: Int, serial: UInt32, next: Int)? = nil, upper: (slot: Int, serial: UInt32, next: Int)? = nil, turned: [(at: Int, slot: Int, serial: UInt32)] = [], turn: (slot: Int, serial: UInt32, next: Int)? = nil
        func advance(_ m: inout (slot: Int, serial: UInt32, next: Int)?, _ name: String, _ when: [Bool]) throws {
            guard let f = m, f.next < when.count else { return }
            let s = w.windows.slots[f.slot]
            if s.serial != f.serial || s.stage == .left || s.stage == .entering && f.next < when.count - 1 { m = nil }
            else if when[f.next] { m!.next += 1; try picture(s, "\(name)-\(f.next + 1)") } }
        for n in 0..<3600 { beat(); if n % 15 == 0 { feeder.step(input(t)); stage.apply(feeder.take()) }
            if n == 60 { let high = w.windows.book.sites.filter { $0.pane.at.z - w.frame.solids.support($0.point(1.2)).z > Windows.upstairs }, room = high.map { s in [Float(1), -1].map { w.windows.seats(w.frame, s, $0, from: SIMD2(s.point(Windows.hold).x, s.point(Windows.hold).y)).nonzeroBitCount }.max()! }
                print("WINDOW \(high.count) further up; places on the wall 0, 1, 2, 3 at \((0...3).map { k in room.filter { $0 == k }.count })")
                for k in 0..<w.staff.count where w.roofs.view.count[k] > 0 { print("WINDOW machine \(k): \(w.roofs.view.count[k]) roof places, \(w.roofs.view.prey[k]) on the roof, \(w.staff[k].inside) inside, door \(w.staff[k].door)") } }
            // One window from the first crack to the street, five pictures; begun again elsewhere if it ends another way.
            if want("strip") {
                if film == nil { for k in 0..<Windows.most { let s = w.windows.slots[k]; if s.stage == .pounded, !s.high, s.look == .cracked, s.fists > 2, isSeen(s.site, side: s.side, seats: s.seats) { film = (k, s.serial, 0); break } } }
                try advance(&film, "strip", [w.windows.slots[film?.slot ?? 0].stage == .pounded && w.windows.slots[film?.slot ?? 0].work > 100, w.windows.slots[film?.slot ?? 0].stage == .opening && w.windows.slots[film?.slot ?? 0].clock >= 5, w.windows.slots[film?.slot ?? 0].stage == .hauling && w.windows.slots[film?.slot ?? 0].work >= 64, w.windows.slots[film?.slot ?? 0].stage == .hauling && w.windows.slots[film?.slot ?? 0].work >= 98, w.windows.slots[film?.slot ?? 0].stage == .left]) }
            // The same further up, with more than one on the wall.
            if want("upper"), upper == nil { for k in 0..<Windows.most { let s = w.windows.slots[k]; if s.stage == .pounded, s.high, s.look == .cracked, s.fists > 1, isSeen(s.site, side: s.side, seats: s.seats) { upper = (k, s.serial, 0); break } } }
            try advance(&upper, "upper", [w.windows.slots[upper?.slot ?? 0].stage == .pounded && w.windows.slots[upper?.slot ?? 0].work > 100, w.windows.slots[upper?.slot ?? 0].stage == .hauling && w.windows.slots[upper?.slot ?? 0].work >= 64, w.windows.slots[upper?.slot ?? 0].stage == .hauling && w.windows.slots[upper?.slot ?? 0].work >= 98, w.windows.slots[upper?.slot ?? 0].stage == .falling && w.windows.slots[upper?.slot ?? 0].clock >= 8, w.windows.slots[upper?.slot ?? 0].stage == .entering && w.windows.slots[upper?.slot ?? 0].clock >= 22 || w.windows.slots[upper?.slot ?? 0].stage == .left])
            // Those who were on their way to a roof and turned aside: one still half a second later, and the first of them from crack to haul.
            let c = w.store.columns; for i in bound where c.flags[i].contains(.alive) && w.life.isOnWall(w.frame, i) && !RoofView.isUp(c.goal[i]) { let k = Int(w.life.minds[i].target); turned.append((n + 15, k, w.windows.slots[k].serial)) }
            bound = Set((0..<w.store.rows).filter { c.flags[$0].contains(.alive) && w.life.isOnWall(w.frame, $0) && RoofView.isUp(c.goal[$0]) })
            if !bound.isEmpty { roofFrames += 1; maxRoof = max(maxRoof, bound.count) }
            if n % 10 == 0 { var prey = 0; for i in 0..<w.store.rows where c.flags[i].contains(.alive) && c.posture[i] != .dead && Life.isPerson(c.kind[i]) && RoofView.isUp(c.goal[i]) { prey += 1 }; maxPrey = max(maxPrey, prey) }
            for u in turned where u.at == n { let s = w.windows.slots[u.slot]; guard s.serial == u.serial, isSeen(s.site, side: s.side, seats: s.seats) else { continue }
                if turn == nil { turn = (u.slot, u.serial, 0) }
                if taken["turned", default: 0] < 4 { taken["turned", default: 0] += 1; try picture(s, "turned-\(taken["turned"]!)") } }
            try advance(&turn, "turn", [w.windows.slots[turn?.slot ?? 0].stage == .pounded && w.windows.slots[turn?.slot ?? 0].work > 100, w.windows.slots[turn?.slot ?? 0].stage == .opening && w.windows.slots[turn?.slot ?? 0].clock >= 5, w.windows.slots[turn?.slot ?? 0].stage == .hauling && w.windows.slots[turn?.slot ?? 0].work >= 98])
            for k in 0..<Windows.most { let s = w.windows.slots[k]; var name: String?
                switch s.stage {
                case .pounded where s.high && s.fists >= 3: name = "three"
                case .pounded where s.high && s.look == .cracked && s.fists > 1: name = "hanging"
                case .hauling where s.high && s.work >= 100 && s.fists > 1: name = "over-the-edge"
                case .falling where s.clock == 9: name = "falling"
                case .hauling where !s.high && s.work >= 96 && s.work < 110 && s.fists > 1: name = "pulled"
                case .hauling where !s.high && s.work >= 70 && s.work < 76 && s.fists > 1: name = "tipped"
                case .pounded where !s.high && s.look == .cracked && s.work > 100 && s.fists > 2: name = "cracked"
                case .entering where s.clock == 22: name = "climbing"
                case .left where s.look == .boarded: name = "boarded"
                case .left where s.look == .broken: name = "broken"
                default: break }
                if let name, want(name), taken[name, default: 0] < 3, isSeen(s.site, side: s.side, seats: s.seats), !shot.contains(s.site.pane.at) || taken[name] == nil { shot.insert(s.site.pane.at); taken[name, default: 0] += 1; try picture(s, "\(name)-\(taken[name]!)") } }
            if n > 2400 || only.isEmpty && film?.next == 5 && upper?.next == 5 && turn?.next == 3 && taken["pulled", default: 0] == 3 && taken["three", default: 0] > 0 && taken["turned", default: 0] > 0 { break } }
        print("WINDOW roofs: \(roofFrames) frames with climbers, at most \(maxRoof) climbing to roofs, at most \(maxPrey) on roofs; probe \(w.windows.probe.sorted { $0.key < $1.key })")
        print("WINDOW \(w.windows.tally), \(taken)"); XCTAssertGreaterThan(taken["pulled", default: 0], 0); XCTAssertGreaterThan(taken["turned", default: 0], 0, "nobody turned aside to a window"); XCTAssertGreaterThan(taken["three", default: 0], 0, "never three at an upper window")
    }
}
