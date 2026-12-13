import SwiftUI

/// One circuit decision for the glass, cast light and pool of each lamp,
/// and for both the baked windows and local light sources of a failed job.
struct CityBlockPower {
    struct Failure {
        let age: TimeInterval
        let still: Bool
        var arc: Bool { !still && (age < 0.24 || (0.46..<0.65).contains(age)) }
        var brownout: Bool {
            if still { return age < 3 }
            return age < 0.32 || (0.44..<1.7).contains(age) || (1.88..<2.6).contains(age)
        }
        var smoke: Double { min(1, (18 - age) / 6) }
    }

    private var failures: [String: Failure] = [:]
    private var deadBlocks: [CGRect] = []
    private var interference: CityUFOGroundNotice?
    private var tick = 0

    init() {}

    @MainActor init(plots: [CityPlot], events: [StampedWorldEvent], date: Date, notice: CityUFOGroundNotice?, reduceMotion: Bool) {
        for plot in plots where !plot.isCivic && CityVoxelRuins.affects(plot) {
            deadBlocks.append(CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d).insetBy(dx: -3.5, dy: -3.5))
        }
        for event in events.reversed() {
            guard case let .jobFailedOrCancelled(_, ids, _) = event.event else { continue }
            let age = date.timeIntervalSince(event.date)
            guard age >= 0, age < 18 else { continue }
            for id in ids where failures[id] == nil { failures[id] = Failure(age: age, still: reduceMotion) }
        }
        interference = notice
        tick = reduceMotion ? 0 : Int(date.timeIntervalSinceReferenceDate * 5)
    }

    func brownout(_ id: String) -> Bool { failures[id]?.brownout == true }
    func failure(_ id: String) -> Failure? { failures[id] }

    func lampOut(_ point: CGPoint) -> Bool {
        if deadBlocks.contains(where: { $0.contains(point) }) { return true }
        guard interference?.contains(point) == true else { return false }
        let phase = tick &+ Int(point.x * 13 + point.y * 7)
        return (phase & 7) < 3 || (phase & 7) == 5
    }

    static func cooling(temperature: Double?, utilization: Double?) -> Bool {
        (temperature ?? 0) >= ClusterMood.hotTemperatureCelsius || (utilization ?? 0) >= 85
    }
}

extension CityRenderer {
    /// Recessed iron heat exchanger. Two banks of incandescent fins and a
    /// lipped outlet fit on the roof peak, independently of pavilion style.
    nonisolated static func coolingStack() -> CityVoxelStack {
        var stack = CityVoxelStack()
        stack.box(-21, -16, -6, 42, 32, 7, 0x353443, material: .metal)
        stack.box(-18, -13, 1, 36, 26, 20, 0x423942, material: .metal)
        for z in stride(from: 3, through: 15, by: 4) {
            for x in [-15, 1] {
                stack.box(x, 13, z, 14, 2, 2, 0xFF892E, material: .metal, emission: 245)
            }
            stack.box(18, -10, z, 2, 20, 2, 0xFFB14D, material: .metal, emission: 242)
        }
        stack.box(-20, -15, 20, 40, 30, 3, 0x877677, material: .metal)
        stack.box(-16, -11, 23, 32, 22, 1, 0x302838, material: .metal)
        for x in stride(from: -14, through: 14, by: 5) {
            stack.box(x, -11, 24, 2, 22, 1, 0xAD8C73, material: .metal)
        }
        return stack
    }

    func drawRoofEvent(_ context: inout GraphicsContext, anchor: CityWorldAnchor, failure: CityBlockPower.Failure?,
                       time: Double, wind: Double) {
        var point = IsoProjection.project(anchor.x, anchor.y, anchor.z)
        if failure == nil, voxelFrame != nil {
            drawVoxel(context: &context, key: "roof.cooler", at: point, surfaceZ: anchor.z, nearbyLights: false,
                      build: Self.coolingStack)
            point.y -= 25 * CityFantasyFX.texel
        }
        let dark = failure != nil
        let rise: CGFloat = dark ? 60 : 46
        let seed = Double(anchor.x * 0.67 + anchor.y * 0.31)
        let phase = reduceMotion ? 0.06 : time * 0.31 + seed
        let strength = failure?.smoke ?? 1
        for i in 0..<9 {
            let cycle = phase + Double(i) / 9
            let u = cycle - floor(cycle)
            let x = point.x + (3 + 16 * wind) * u * u + sin(seed + u * 8) * (0.7 + 2 * u)
            let y = point.y - rise * u
            let width = CGFloat(2.2 + 5.2 * u)
            var cloud = Path()
            for row in -2...2 {
                let r = width * (1 - Double(abs(row)) * 0.18)
                let offset = sin(Double(row + i) * 3.7) * width * 0.42
                cloud.addRect(CGRect(x: CityFantasyFX.snap(x + offset - r), y: CityFantasyFX.snap(y) + CGFloat(row) * width * 0.55,
                                     width: 2 * r, height: width * 0.57))
            }
            let color: UInt32 = dark ? (i % 2 == 0 ? 0x211F32 : 0x453C48) : (i % 2 == 0 ? 0xE4EFF1 : 0xFFF6DD)
            CityFantasyFX.fill(&context, cloud, color, strength * (dark ? 0.92 : 0.68) * (1 - u))
        }
        if let failure, failure.arc {
            var discharge = Path()
            for side in [-1.0, 1.0] {
                let offset = side * (failure.age < 0.3 ? 1 : 1.4)
                discharge.move(to: point)
                for (dx, dy) in [(4.0, -3.0), (2.0, -5.0), (7.0, -8.0), (6.0, -10.0), (10.0, -12.0)] {
                    discharge.addLine(to: CGPoint(x: point.x + dx * offset, y: point.y + dy))
                }
            }
            context.stroke(discharge, with: .color(CityFantasyFX.color(0x6897FF)), lineWidth: 2.2)
            context.stroke(discharge, with: .color(.white), lineWidth: 0.95)
        }
    }
}
