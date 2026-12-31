import AppKit
import XCTest
import simd
import VoxelEngine
@testable import WorldSim
@testable import GodWorld

final class StepTests: XCTestCase {
    private func cycle(_ k: BodyKind, _ build: Int, _ run: Bool) -> FootCycle? {
        if let p = FiguresPeoples.byKind[k] {
            return FiguresPeoples.cycle(p, FiguresPeoples.Wear.all[build], run ? .run : .walk)
        }
        if let a = FiguresAnimals.all.first(where: { $0.kind == k }) {
            return FiguresAnimals.cycle(a, run && !a.lacks.contains(.run) ? .run : .walk, build)
        }
        guard let m = FiguresMonsters.all.first(where: { $0.kind == k }) else { return nil }
        let act: FiguresMonsters.Act = run && !m.lacks.contains(.run) ? .run : .walk
        return FootCycle((0..<act.frames).map { FiguresMonsters.figure(m, act, $0, build) }, running: act == .run)
    }

    func testSoles() throws {
        var rows = "kind,posture,build,scale,cycle,rawSpan,slidePercent,speed,heightsPerSecond\n"
        var walkers = Set<BodyKind>()
        for costume in Figures.costumes where costume.posture == Posture.walking.rawValue || costume.posture == Posture.running.rawValue {
            let k = BodyKind(rawValue: costume.kind)!, run = costume.posture == Posture.running.rawValue
            for (build, ids) in costume.frames.enumerated() {
                if let n = Figures.stages[k], build >= 2 * n { continue } // Eggs do not walk.
                let wear = FiguresPeoples.byKind[k] == nil ? nil : FiguresPeoples.Wear.all[build]
                let look = UInt16(build) << 8, travel = Figures.travel(k, look), length = run ? travel.y : travel.x
                guard let gait = cycle(k, build, run) else { continue }
                let label = "\(k) \(run ? "run" : "walk") \(build)"
                if Figures.hops(k, young: build >= (Figures.stages[k] ?? Int.max)) {
                    for (beat, key) in gait.keys.enumerated() { XCTAssertEqual(key.boxes.map(\.low.z).min()! == 0, beat == 0, label) }
                    continue
                }
                guard !gait.keys[0].legs.isEmpty, gait.grounded else { XCTAssertEqual(length, 0, label); continue }
                walkers.insert(k)
                XCTAssertGreaterThan(length, 0, label); guard length > 0 else { continue }
                XCTAssertEqual(ids.count, gait.count, label)
                let frames = (0..<gait.count).map(gait.pose)
                let size: Float = wear?.dress == .child ? 0.75 : 1, scale: Float = 1
                var worst: Float = 0, span: Float = 0
                for leg in frames[0].legs.indices {
                    let old = gait.keys.map { $0.sole(leg).x }; span = max(span, old.max()! - old.min()!)
                    var contacts = 0, slip: Float = 0
                    for i in frames.indices {
                        let a = frames[i].sole(leg), b = frames[(i + 1) % frames.count].sole(leg)
                        if a.y == 0 && b.y == 0 {
                            contacts += 1
                            slip += abs((b.x - a.x + length / Float(ids.count)) * scale / 36)
                        }
                    }
                    XCTAssertEqual(contacts, frames.count / 2, "\(label) leg \(leg)")
                    worst = max(worst, slip / (length * scale / 72))
                }
                XCTAssertLessThan(worst, 0.15, label)
                for f in frames { XCTAssertTrue(f.legs.indices.contains { f.sole($0).y == 0 }, "\(label) unsupported") }
                var t = Tuning(size: size); t.travel = travel; t.modelSize = scale
                let nature = Nature.of(k), speed = nature.speed(k, t, run: run)
                let height = frames[0].boxes.map(\.high.z).max()! * scale / 36
                XCTAssertTrue((run ? 0.15...9.0 : 0.08...4.0).contains(Double(speed / height)), "\(label): \(speed / height) heights/s")
                if wear == nil || build == 0 || build == FiguresPeoples.Wear.styles {
                    rows += "\(k),\(run ? "run" : "walk"),\(build),\(scale),\(length),\(span),\(worst * 100),\(speed),\(speed / height)\n"
                }
            }
        }
        print("STEP walkers \(walkers.count): \(walkers.map { String(describing: $0) }.sorted())")
        // The city's civilian cycles are measured against CityWardrobe in CityStepTests.
        XCTAssertTrue(Set<BodyKind>([.crystalfolk, .sheep, .wolf, .hen, .sandSpider, .golem, .kaiju, .antBlue, .walkingHouse, .giantCrab]).isSubset(of: walkers))
        if let folder = ProcessInfo.processInfo.environment["CGC_STRIP"] { try rows.write(toFile: folder + "/after.csv", atomically: true, encoding: .utf8) }
    }

    func testRealMotion() throws {
        var plan = WorldPlan(); plan.shape = .blank; plan.side = 64
        let valley = try WholeTests.Valley(plan: plan); defer { withExtendedLifetime(valley) {} }
        let r = try XCTUnwrap(valley.desk.realm), w = try XCTUnwrap(r.people as? CrowdWorld), c = w.store.columns
        func beat() { w.step(.init(truth: Truth())) }
        for run in [false, true] {
            let id = try XCTUnwrap(w.spawn(.civilian, at: [0, run ? 5 : -5, 0], look: 0)), i = Int(id.index)
            var t = Tuning(); t.travel = Figures.travel(.civilian, 0); w.tune(id, t); c.yaw[i] = 0
            w.order(id, .go([20, run ? 5 : -5, 0], run: run))
            beat(); let initial = simd_length(c.velocity[i]); for _ in 0..<40 { beat() }
            let p = c.place[i], phase = c.stride[i]; var turns: Float = 0, last = phase
            for _ in 0..<30 { beat(); turns += Float(c.stride[i] &- last) / 65536; last = c.stride[i] }
            let distance = c.place[i].x - p.x
            print("STEP civilian \(run ? "run" : "walk") \(distance) units/s, \(turns) cycles, first \(initial)")
            XCTAssertTrue((run ? 1.3...1.5 : 0.45...0.55).contains(Double(distance)))
            XCTAssertLessThan(initial, distance * 0.5)
            XCTAssertEqual(distance, turns * (run ? t.travel.y : t.travel.x) / 36, accuracy: 0.003)
            w.order(id, .stay); beat(); XCTAssertGreaterThan(simd_length(c.velocity[i]), 0)
            for _ in 0..<50 { beat() }; let rest = c.stride[i]
            for _ in 0..<20 { beat() }; XCTAssertEqual(c.stride[i], rest)
        }
        let id = try XCTUnwrap(w.spawn(.rabbit, at: .zero, look: 0)), i = Int(id.index)
        var t = Tuning(); t.hops = true; w.tune(id, t); c.yaw[i] = 0; w.order(id, .go([20, 0, 0], run: true))
        var airborne: Float = 0, plants = 0
        for _ in 0..<45 { let p = c.place[i]; beat(); if c.stride[i] < 16384 { XCTAssertEqual(c.place[i], p); plants += 1 } else { airborne += simd_distance(c.place[i], p) } }
        XCTAssertGreaterThan(airborne, 0.5); XCTAssertGreaterThan(plants, 3)
    }

    func testTurnInPlaceAndShove() throws {
        var plan = WorldPlan(); plan.shape = .blank; plan.side = 64
        let valley = try WholeTests.Valley(plan: plan); defer { withExtendedLifetime(valley) {} }
        let w = try XCTUnwrap(valley.desk.realm?.people as? CrowdWorld), c = w.store.columns
        let id = try XCTUnwrap(w.spawn(.civilian, at: .zero, look: 0)), i = Int(id.index)
        let other = try XCTUnwrap(w.spawn(.civilian, at: [0, 0.7, 0], look: 0)), j = Int(other.index)
        var t = Tuning(); t.travel = Figures.travel(.civilian, 0); w.tune(id, t); w.tune(other, t)
        w.order(other, .stay); w.order(id, .follow(other)); c.yaw[i] = 0
        let start = c.place[i], first = c.stride[i]
        for _ in 0..<8 { w.step(.init(truth: Truth())) }
        XCTAssertEqual(c.place[i], start); XCTAssertNotEqual(c.yaw[i], 0)
        XCTAssertNotEqual(c.stride[i], first, "An in-place turn should take small steps")
        w.order(id, .stay); c.place[j] = start - SIMD2<Float>(0, 0.1)
        let rest = c.stride[i]
        for _ in 0..<5 { w.step(.init(truth: Truth())) }
        XCTAssertGreaterThan(simd_distance(c.place[i], start), 0.01)
        XCTAssertEqual(c.stride[i], rest, "A neighbour pushing us must not power a stride")
    }

    func testLegacySaveKeepsAgeAndHour() throws {
        let trial = Trial(), r = trial.r; defer { withExtendedLifetime(trial) {} }
        var old = try PropertyListDecoder().decode(Realm.Saved.self, from: r.saved())
        old.time = 105; old.clock?.steps = 3150; old.clock?.subframe = nil; old.clock?.sunrise = nil
        let opened = try WholeTests.Valley(opening: PropertyListEncoder().encode(old))
        defer { withExtendedLifetime(opened) {} }
        let restored = try XCTUnwrap(opened.desk.realm)
        XCTAssertEqual(restored.years, 1.75); XCTAssertEqual(restored.hour, 5, accuracy: 1e-8)
        XCTAssertEqual(restored.frames, 6300)
        restored.skip(Realm.year / 4)
        XCTAssertEqual(restored.hour, 11, accuracy: 1e-8)
    }

    func testTwoClocksAndHalfTickSave() throws {
        let trial = Trial(), r = trial.r
        for _ in 0..<61 { r.advance(1.0 / 30) }
        let data = try r.saved(), opened = try WholeTests.Valley(opening: data); defer { withExtendedLifetime(opened) {} }
        let restored = try XCTUnwrap(opened.desk.realm)
        XCTAssertEqual(restored.frames, 61); XCTAssertEqual(restored.time, r.time); XCTAssertEqual(restored.hour, r.hour)
        for _ in 61..<3600 { r.advance(1.0 / 30) }
        XCTAssertEqual(r.years, 1, accuracy: 1e-8); XCTAssertEqual(r.hour, 8, accuracy: 1e-8)
        XCTAssertEqual(r.seconds, 120, accuracy: 1e-8); XCTAssertEqual(r.steps, 1800)
    }

    func testStrip() throws {
        guard let folder = ProcessInfo.processInfo.environment["CGC_STRIP"] else { return }
        let kinds: [BodyKind] = [.crystalfolk, .sheep, .wolf, .hen, .sandSpider, .golem], columns = 9, width = 196, height = 166
        let context = try XCTUnwrap(CGContext(data: nil, width: columns * width, height: kinds.count * height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ rgb: UInt32) {
            context.setFillColor(red: CGFloat(rgb >> 16 & 255) / 255, green: CGFloat(rgb >> 8 & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
            context.fill(CGRect(x: x, y: y, width: w, height: h))
        }
        for (row, kind) in kinds.reversed().enumerated() {
            let gait = try XCTUnwrap(cycle(kind, 0, false)), costume = try XCTUnwrap(Figures.costumes.first { $0.kind == kind.rawValue && $0.posture == Posture.walking.rawValue })
            let boxes = gait.keys[0].boxes, high = boxes.map(\.high.z).max()!, left = boxes.map(\.low.x).min()!, right = boxes.map(\.high.x).max()!
            let unit = CGFloat(min(132 / (high + 3), 174 / (right - left + Float(gait.count) + 5)))
            for j in 0..<columns {
                let origin = CGFloat(j * width), floor = CGFloat(row * height + 22), frame = j * gait.count / (columns - 1), f = gait.pose(frame % gait.count)
                let start = origin + CGFloat(width) / 2 - CGFloat(left + right + Float(gait.count)) * unit / 2
                rect(origin, floor - 22, CGFloat(width - 1), CGFloat(height - 1), 0xE7F0E8)
                rect(origin, floor - 2, CGFloat(width - 1), 2, 0x536F62)
                for x in -40...40 { let at = start + CGFloat(x) * unit; if at > origin && at < origin + CGFloat(width) { rect(at, floor - 8, 1, 6, 0x759789) } }
                // Where each sole is planted on the ground, whatever the body does above it.
                for i in f.legs.indices {
                    let first = gait.pose(0).sole(i).x > gait.pose(gait.count / 2).sole(i).x, planted = first ? 0 : gait.count / 2
                    let at = start + CGFloat(gait.pose(planted).sole(i).x + Float(planted)) * unit
                    rect(at - 1, floor - 17, 2, 15, first ? 0xDE5026 : 0x007A9B)
                }
                for b in f.boxes.sorted(by: { $0.low.y > $1.low.y }) {
                    let dye = costume.cloth.first ?? SIMD2<UInt32>(0x717A87, 0x44372D)
                    let colour = b.color == CrowdCostume.coat ? dye.x : b.color == CrowdCostume.trousers ? dye.y : b.color
                    rect(start + CGFloat(b.low.x + Float(frame)) * unit, floor + CGFloat(b.low.z) * unit, CGFloat(b.high.x - b.low.x) * unit, CGFloat(b.high.z - b.low.z) * unit, colour)
                }
            }
        }
        let image = try XCTUnwrap(context.makeImage()), data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: folder + "/steps.png"))
    }
}
