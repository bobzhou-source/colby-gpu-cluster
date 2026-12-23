import AppKit
import os
@testable import VoxelEngine
@testable import WorldSim
import XCTest
import simd
@testable import ColbyGPUCluster

/// The quiet live city at noon with its people on the roofs: how many there are, and pictures of the fullest. CGC_ROOF_OUT names the folder.
@MainActor final class RoofCityTests: XCTestCase {
    func testPeopleOnTheRoofsOfTheRealCity() throws {
        guard let folder = ProcessInfo.processInfo.environment["CGC_ROOF_OUT"] else { throw XCTSkip("pictures; set CGC_ROOF_OUT") }
        let out = URL(fileURLWithPath: folder); try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let snapshot = try CityScenario.readSnapshot(URL(fileURLWithPath: "/tmp/cgc-live-snap.json")), stage = try XCTUnwrap(CityEngine().flatMap { EngineStage($0) }, "needs an Apple GPU")
        let scape = CityScape.build(snapshot: snapshot), paths = CitySceneStaticPaths(scape: scape), old = CityWorldSimulation(), start = snapshot.generatedAt
        old.reconcile(scape: scape, date: start, reduceMotion: false, observation: snapshot.fixtureObservation())
        let sample = CityPalette.frame(date: start, demo: false, dayFraction: 0.5).sample, size = CGSize(width: 640, height: 400), scale: CGFloat = 2, zoom: CGFloat = 2.6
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
        for (n, k) in order.prefix(3).enumerated() where homes[k].roof > 0 {
            let all = (0..<Int(view.count[k])).map { view.place(UInt16(k), UInt16($0))! }, mid = all.reduce(SIMD3<Float>.zero) { $0 + SIMD3($1.at.x, $1.at.y, $1.z) } / Float(all.count)
            let at = IsoProjection.project(CGFloat(mid.x), CGFloat(mid.y), CGFloat(mid.z)), camera = CityCamera(scale: zoom, translation: CGSize(width: size.width / 2 - at.x * zoom, height: size.height / 2 - at.y * zoom))
            let key = CityBaseRenderKey.make(geometrySignature: CityScape.geometrySignature(of: snapshot), viewport: size, displayScale: scale, paletteBucket: 0, camera: camera, band: ZoomBand(scale: zoom), content: CityBaseLayerPolicy.contentBounds(staticPaths: paths))
            var request = CityGroundPlateRequest(scape: scape, staticPaths: paths, sample: sample, key: key, cameraScale: zoom); request.unlit = true
            let plate = try XCTUnwrap(CityGroundPlate.render(request)); var picture: CGImage?
            for _ in 0..<60 { try autoreleasepool { let t = from, f = frame(t); from += 1.0 / 15
                let scene = EngineScene(frame: f, date: start + t, colors: .init(key: 0, sample: sample), skySample: sample, stages: old.stages, scape: scape, paths: paths, palette: AppTheme.graphite.palette, ground: plate, camera: camera, band: ZoomBand(scale: zoom), viewport: size, scale: scale, selected: nil, tip: nil)
                feeder.step(input(t, f)); life.look(at: scene.closeUp); for half in 1...2 { advance(to: t + Double(half) / 30) }
                stage.apply(feeder.take()); picture = try XCTUnwrap(stage.image(scene, time: t + 2.0 / 30)) } }
            try CityRenderHarness.save(XCTUnwrap(picture), to: out.appendingPathComponent("roof-\(n)-\(scape.blocks[k].node.name).png"))
        }
    }
}
