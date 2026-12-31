import os
import VoxelEngine
import WorldSim

extension Figures {
    // The app, not GodWorld, owns these costumes. The headless values are
    // checked against CityWardrobe in the app tests. Each build has its own seed.
    static let headless: [BodyKind: [SIMD2<Float>]] = {
        var table: [BodyKind: [SIMD2<Float>]] = [.worker: [[20, 36], [20, 36]], .dog: [[8, 8]], .zombie: [[12, 12]], .runner: [[12, 12]]]
        for k in [BodyKind.rifle, .heavy, .hazmat, .firefighter, .medic] { table[k] = [[64.0 / 3, 36], [24, 40]] }
        table[.civilian] = [[20, 36], [64.0 / 3, 40], [24, 40], [64.0 / 3, 40], [24, 40], [64.0 / 3, 40]]
        return table
    }()
    private static let inherited = OSAllocatedUnfairLock(initialState: headless)
    static func cityTravel(_ k: BodyKind, _ build: Int) -> SIMD2<Float> {
        let cut = k == .civilian ? FiguresPeoples.Wear.all[build % townCuts].style : build
        return inherited.withLock { table in guard let row = table[k] else { return .zero }; return row[cut % row.count] }
    }
    public static func fitCity(_ models: [SceneChange], _ costumes: [CrowdCostume]) {
        let measured = measureCity(models, costumes)
        inherited.withLock { $0 = measured }
    }
    static func measureCity(_ models: [SceneChange], _ costumes: [CrowdCostume]) -> [BodyKind: [SIMD2<Float>]] {
        let shoes = costumes.filter { c in
            guard let k = BodyKind(rawValue: c.kind), headless[k] != nil else { return false }
            return c.posture == Posture.walking.rawValue || c.posture == Posture.running.rawValue
        }
        let ids = Set(shoes.flatMap { $0.frames.joined() })
        var ground: [ModelID: [Box]] = [:]
        for case let .define(id, boxes) in models where ids.contains(id) { ground[id] = boxes.filter { $0.low.z == 0 } }
        var table = [BodyKind: [SIMD2<Float>]]()
        for c in shoes {
            let k = BodyKind(rawValue: c.kind)!, gear = c.posture == Posture.walking.rawValue ? 0 : 1
            var row = table[k] ?? Array(repeating: .zero, count: c.frames.count)
            for (build, frames) in c.frames.enumerated() {
                // Track the same shoe through adjacent samples of its stance.
                // A running drawing may have both feet off the ground.
                var total: Float = 0, samples: Float = 0
                for i in frames.indices {
                    var dx = Float.infinity
                    for a in ground[frames[i]]! { for b in ground[frames[(i + 1) % frames.count]]!
                        where a.low.y == b.low.y && a.high.y == b.high.y && a.low.x > b.low.x {
                        dx = min(dx, a.low.x - b.low.x)
                    } }
                    if dx.isFinite { total += dx; samples += 1 }
                }
                if samples > 0 { row[build][gear] = total * Float(frames.count) / samples }
            }
            table[k] = row
        }
        return table
    }
}
