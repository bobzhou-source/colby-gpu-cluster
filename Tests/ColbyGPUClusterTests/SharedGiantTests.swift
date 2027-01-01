import Foundation
import XCTest
import VoxelEngine
import WorldSim
@testable import GodWorld
@testable import ColbyGPUCluster

final class SharedGiantTests: XCTestCase {
    private struct Floor: Solids {
        var revision: UInt64 { 0 }
        func isSolid(_ p: SIMD3<Float>) -> Bool { p.z < 0 }
        func support(_ p: SIMD3<Float>) -> (z: Float, instance: InstanceID?) { (0, nil) }
        func pick(_ point: CGPoint, camera: Camera) -> (tag: UInt32, position: SIMD3<Float>)? { nil }
        func trace(from a: SIMD3<Float>, to b: SIMD3<Float>) -> (point: SIMD3<Float>, normal: SIMD3<Float>, material: Material, instance: InstanceID)? { nil }
        func depenetrate(_ foot: SIMD3<Float>, radius: Float, height: Float) -> SIMD3<Float>? { nil }
        func water(at p: SIMD2<Float>) -> Float? { nil }
        func dirty(since revision: UInt64) -> [(low: SIMD3<Float>, high: SIMD3<Float>)] { [] }
        func struck(since revision: UInt64) -> [(low: SIMD3<Float>, high: SIMD3<Float>)] { [] }
    }
    private func pose(_ species: String, distance: Float = 0, charge: Double? = nil, down: Posture = .standing) -> GiantPose {
        let b = Being(id: .init(index: 10, generation: 12), kind: Lore.species[species]!.kind, place: [distance, 0, 0], posture: down)
        return GiantPose(body: b, species: species, yaw: 0, walked: distance, moving: distance > 0, asleep: down != .standing, meat: 1,
                         time: 0, night: false, chargeAge: charge, target: charge == nil ? nil : [22, 0, 0], warmth: 0, roaring: false, carrying: false)
    }
    func testStanceUsesTheSameSoleAndBeamLeavesTheJaw() throws {
        let art = CityGiantArt(), a = pose("kaiju", distance: 0.2), b = pose("kaiju", distance: 1.1)
        XCTAssertEqual(art.foot(a, near: true).0.x, art.foot(b, near: true).0.x, accuracy: 0.0001)
        XCTAssertNotEqual(art.foot(a, near: false).0.x, art.foot(b, near: false).0.x)
        let w = CrowdWorld(solids: Floor(), low: [-48, -48], high: [48, 48], streets: [], seed: 3, capacity: 256)
        defer { withExtendedLifetime(w) {} }
        let r = Realm(land: Land(origin: [-48, -48], width: 96, depth: 96), people: w, plan: WorldPlan())
        let warm = pose("kaiju", charge: 1.8), hot = pose("kaiju", charge: 2.1)
        art.draw(warm, in: r); art.finish(r, whole: false)
        XCTAssertFalse((r.news.lights ?? []).isEmpty); XCTAssertTrue((r.news.plumes ?? []).isEmpty)
        r.news = CompanionNews(); art.draw(hot, in: r); art.finish(r, whole: false)
        let beam = try XCTUnwrap(r.news.plumes?.first); XCTAssertEqual(beam.base, art.mouth(hot)); XCTAssertEqual(beam.base + beam.reach, hot.target)
        r.news = CompanionNews(); art.draw(pose("kaiju", down: .dead), in: r); art.finish(r, whole: false)
        XCTAssertEqual(r.news.lights, []); XCTAssertEqual(r.news.plumes, [])
    }
    typealias Piece = (Instance, [VoxelEngine.Box])
    /// A matched camera can also be applied off the test host, which need not have a Metal device.
    private func export(_ pieces: [Piece], _ name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["CGC_STRIP"] else { return }
        var data = Data()
        for (m, boxes) in pieces {
            let p = m.position
            let header = [p.x, p.y, p.z, m.scale, Float(m.yaw), m.opacity, Float(boxes.count)]
            header.withUnsafeBytes { data.append(contentsOf: $0) }
            for b in boxes {
                let row = [b.low.x, b.low.y, b.low.z, b.high.x, b.high.y, b.high.z, Float(bitPattern: b.color), Float(b.emission)]
                row.withUnsafeBytes { data.append(contentsOf: $0) }
            }
        }
        try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".boxes"))
    }
    func testCityCarvingsReachTheEngineUnaltered() throws {
        let w = CrowdWorld(solids: Floor(), low: [-48, -48], high: [48, 48], streets: [], seed: 3, capacity: 256)
        defer { withExtendedLifetime(w) {} }
        typealias Sea = CityVoxelEldritch
        for name in ["kaiju", "golem", "deepOne", "kraken", "yellowKing", "wyrm", "greatWyrm", "saucer"] {
            let r = Realm(land: Land(origin: [-48, -48], width: 96, depth: 96), people: w, plan: WorldPlan())
            let art = CityGiantArt(), p = pose(name); art.draw(p, in: r); art.finish(r, whole: false)
            var models: [String: [VoxelEngine.Box]] = [:], game: [Piece] = [], city: [Piece] = []
            for change in r.news.scene { switch change {
            case let .define(key, boxes): models[key] = boxes
            case let .put(_, x):
                XCTAssertEqual(art.pick(x.tag)?.seat?.row, Int(p.body.id.index)); XCTAssertFalse(x.solid)
                game.append((x, try XCTUnwrap(models[x.model])))
            default: break
            } }
            func append(_ m: ActorModel, _ q: SIMD3<Float> = .zero) {
                city.append((Instance(model: name, position: q, yaw: UInt8(m.angle), scale: Float(m.scale)), m.stack.engineBoxes()))
            }
            switch name {
            case "kaiju":
                let k = KaijuPose(x: 0, y: 0, heading: -1, bob: 0, step: 0, stride: 0, tailPhase: 0, liveliness: 0, travelYaw: 0)
                KaijuRig(k, still: false).forEachPart { _, m, q in append(m, q) }
            case "golem": append(CityVoxelTitan(wake: 1, load: 1, winking: false, beat: 0, reduceMotion: false, yaw: 12).body.model)
            case "deepOne", "kraken":
                if name == "deepOne" { append(Sea.cthulhuModel(0), [0, 0, Float(Sea.cthulhuBaseZ)]) }
                for i in 0..<6 {
                    let m = Sea.rimTentacleModel(variant: i % 3, beat: i & 3), a = Float(i) * .pi / 3
                    let q = SIMD3<Float>(cos(a), sin(a), 0) * (name == "deepOne" ? 12 : 2) + SIMD3(0, 0, Float(Sea.abyssBaseZ))
                    let angle = CityVoxelStack.angleStep(heading: CGFloat(a))
                    city.append((Instance(model: name, position: q, yaw: UInt8(angle), scale: Float(m.scale)), m.stack.engineBoxes()))
                }
            case "yellowKing": append(Sea.yellowKingModel(0))
            case "wyrm", "greatWyrm": append(ActorModel(CityVoxelFantasy.dragon(wing: 0), scale: CityVoxelFantasy.dragonScale))
            default:
                typealias Ship = CityVoxelAerial
                let q = SIMD3<Float>(0, 0, -Float(Ship.ufoWorld(Ship.ufoKeel)))
                for stack in [Ship.ufoHull(), Ship.ufoBeacons(frame: Ship.ufoFrame(at: 0, reduceMotion: false)), Ship.ufoCanopy()] { append(ActorModel(stack, scale: Ship.ufoScale), q) }
                city[2].0.opacity = 0.7
            }
            if name == "deepOne" {
                XCTAssertEqual(art.inside { $0.x > 12 && $0.z > 0 }.map(\.row), [Int(p.body.id.index)])
                XCTAssertTrue(art.inside { $0.x > 100 }.isEmpty)
            }
            XCTAssertEqual(city.count, game.count, name)
            for (a, b) in zip(city, game) {
                XCTAssertFalse(a.1.isEmpty, name); XCTAssertEqual(a.1.count, b.1.count, name)
                XCTAssertTrue(zip(a.1, b.1).allSatisfy { original, native in
                    var box = original; box.low *= a.0.scale; box.high *= a.0.scale; return box == native
                }, name)
                XCTAssertEqual(a.0.position, b.0.position, name); XCTAssertEqual(b.0.scale, 1, name); XCTAssertEqual(a.0.yaw, b.0.yaw, name)
            }
            try export(city, name + "-city"); try export(game, name + "-game")
            var replay = FeedReplay(); replay.apply(r.news.scene)
            for posture in [Posture.sleeping, .dead] {
                r.news = CompanionNews(); art.draw(pose(name, down: posture), in: r); art.finish(r, whole: false); replay.apply(r.news.scene)
                XCTAssertFalse(replay.bodies.isEmpty); XCTAssertTrue(replay.faults.isEmpty, "\(name): \(replay.faults)")
            }
            r.news = CompanionNews(); art.finish(r, whole: false); replay.apply(r.news.scene); XCTAssertTrue(replay.bodies.isEmpty)
        }
    }
}
