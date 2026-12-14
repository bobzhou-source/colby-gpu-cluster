import CoreGraphics
import SwiftUI

/// One ground-plane cloud shadow in world coordinates (z = 0).
struct CloudShadow: Equatable, Sendable {
    var x: CGFloat
    var y: CGFloat
    var radiusX: CGFloat
    var radiusY: CGFloat
    var alpha: Double
    /// 0 slate, 1 sumi. Storm sits near 1.
    var darkness: Double
}

enum AmbientKind: Equatable, Sendable {
    case butterfly, firefly, petal, leaf
}

/// One ambient mote in world space. `z` is up.
struct AmbientParticle: Equatable, Sendable {
    var x: CGFloat
    var y: CGFloat
    var z: CGFloat
    var kind: AmbientKind
    var alpha: Double
    var sizeTexels: Int
    var tint: RGB
}

/// Status pulse color for a plot ring.
enum StatusRing: Equatable, Sendable {
    case amber, emerald

    var pigment: RGB {
        switch self {
        case .amber: CalmCityStyle.marigold
        case .emerald: CalmCityStyle.spruce
        }
    }
}

/// Deterministic weather geometry and pixel painters.
///
/// Geometry functions return world-space values. Painters assume `context` is
/// already in projected `IsoProjection` space, except the `Screen` draws,
/// which are in view pixels. Pass `time` in; nothing here reads the clock.
/// `reduceMotion` freezes the frame (no flashes, no travel).
enum CityWeatherFX {
    // Pre-camera projected world pitch; the screen-space rain/backdrop keeps its own UI points.
    static let fxTexel = CityPixelGrid.texel
    static let fxBlock = fxTexel * 2

    struct RainStreak: Equatable, Sendable {
        var x: CGFloat
        var y: CGFloat
        var length: Int
        var alpha: Double
    }

    // MARK: Clouds

    /// Backdrop widths travelled per second.
    static func cloudDriftSpeed(wind: Double) -> Double {
        0.004 + 0.016 * unitClamp(wind)
    }

    /// Allow the whole stamp to leave one edge before it re-enters the other.
    static func wrappedCloudX(seed: Double, travel: Double, padding: Double) -> Double {
        wrap(seed + travel + padding, 1 + 2 * padding) - padding
    }

    static func celestialVisibility(tier: WeatherTier) -> Double {
        switch tier {
        case .calm, .active: 1
        case .surge: 0.55
        case .storm: 0.20
        }
    }

    static func starTwinkle(index: Int, time: TimeInterval) -> Double {
        let phase = unit(mixHash(index, 31)) * 2 * .pi
        let pace = 0.65 + 0.6 * unit(mixHash(index, 77))
        return 0.83 + 0.17 * sin(finite(time) * pace + phase)
    }

    static func cloudShadows(
        time: TimeInterval,
        tier: WeatherTier,
        wind: Double,
        worldBounds: CGRect
    ) -> [CloudShadow] {
        let width = Double(worldBounds.width)
        let height = Double(worldBounds.height)
        guard width > 1, height > 1, width.isFinite, height.isFinite else { return [] }
        let clock = finite(time)
        let gust = unitClamp(wind)
        let count: Int
        let darkness: Double
        let baseAlpha: Double
        switch tier {
        case .calm: count = 2; darkness = 0.22; baseAlpha = 0.14
        case .active: count = 4; darkness = 0.38; baseAlpha = 0.20
        case .surge: count = 6; darkness = 0.55; baseAlpha = 0.28
        case .storm: count = 8; darkness = 0.86; baseAlpha = 0.42
        }
        let speed = 0.35 + gust * 2.2
        var shadows: [CloudShadow] = []
        shadows.reserveCapacity(count)
        for index in 0..<count {
            let seedX = unit(mixHash(index, 1))
            let seedY = unit(mixHash(index, 2))
            let pace = 0.6 + unit(mixHash(index, 3)) * 0.55
            let drift = clock * speed * pace
            let radius = 3.4 + unit(mixHash(index, 4)) * 4.2
            shadows.append(CloudShadow(
                x: worldBounds.minX + CGFloat(wrap(seedX * width + drift, width)),
                y: worldBounds.minY + CGFloat(wrap(seedY * height + drift * 0.32, height)),
                radiusX: CGFloat(radius),
                radiusY: CGFloat(radius * (0.52 + unit(mixHash(index, 5)) * 0.22)),
                alpha: baseAlpha * (0.8 + 0.2 * unit(mixHash(index, 6))),
                darkness: darkness
            ))
        }
        return shadows
    }

    static func drawCloudShadows(_ shadows: [CloudShadow], in context: inout GraphicsContext,
                                 sample: CityPalette.Sample, tier: WeatherTier) {
        let daylight = unitClamp(1 - sample.night / 0.30)
        guard tier < .surge, daylight > 0 else { return }
        let visibility = daylight * daylight * (3 - 2 * daylight)
        for shadow in shadows {
            let pigment = mix(CalmCityStyle.tile, CalmCityStyle.ink, 0.4 + unitClamp(shadow.darkness) * 0.55)
            drawSteppedGroundDisc(&context, worldX: shadow.x, worldY: shadow.y, radiusX: shadow.radiusX,
                                  radiusY: shadow.radiusY, color: pigment, alpha: shadow.alpha * visibility)
        }
    }
    // MARK: Rain

    static func rainStreaks(
        size: CGSize,
        time: TimeInterval,
        intensity: Double,
        reduceMotion: Bool
    ) -> [RainStreak] {
        guard intensity > 0.001, intensity.isFinite, size.width > 2, size.height > 2 else { return [] }
        let clock = reduceMotion ? 0 : finite(time)
        // Density per screen area, so a full-window storm reads as rain.
        let area = Double(size.width * size.height)
        let count = min(320, max(4, Int((intensity * area / 3_200).rounded(.down))))
        var streaks: [RainStreak] = []
        streaks.reserveCapacity(count)
        let speed = 80 + intensity * 70
        let span = Double(size.height) + 24
        for index in 0..<count {
            let travel = wrap(
                clock * speed * (0.7 + unit(mixHash(index, 5)) * 0.45) + unit(mixHash(index, 11)) * span,
                span
            )
            let x = wrap(unit(mixHash(index, 3)) * Double(size.width) + travel * 0.42, Double(size.width))
            streaks.append(RainStreak(
                x: CGFloat(x),
                y: CGFloat(wrap(travel - 12, Double(size.height))),
                length: 5 + Int(unit(mixHash(index, 7)) * 4.99),
                alpha: (0.28 + 0.4 * min(1, intensity)) * (0.65 + 0.35 * unit(mixHash(index, 9)))
            ))
        }
        return streaks
    }

    static func drawRainScreen(
        context: inout GraphicsContext,
        size: CGSize,
        time: TimeInterval,
        intensity: Double,
        reduceMotion: Bool
    ) {
        let streaks = rainStreaks(size: size, time: time, intensity: intensity, reduceMotion: reduceMotion)
        guard !streaks.isEmpty else { return }
        let pigment = mix(CalmCityStyle.water, CalmCityStyle.paper, 0.42).color
        // Batch three alpha bands, brightest at each streak's head.
        var bands = Array(repeating: (path: Path(), weight: 0.0, count: 0), count: 3)
        for streak in streaks {
            let length = max(1, streak.length)
            let x = streak.x.rounded(), y = streak.y.rounded()
            for step in 0..<length {
                let fade = 1 - Double(step) / Double(length + 1)
                let band = min(2, Int((1 - fade) * 3))
                bands[band].path.addRect(CGRect(x: x + CGFloat(step), y: y + CGFloat(step) * 2, width: 1, height: 2))
                bands[band].weight += streak.alpha * fade
                bands[band].count += 1
            }
        }
        for band in bands where band.count > 0 {
            context.fill(band.path, with: .color(pigment.opacity(band.weight / Double(band.count))))
        }
    }

    static func puddleRipples(
        time: TimeInterval,
        anchors: [CityRoadNetwork.Puddle],
        intensity: Double
    ) -> [(center: CGPoint, radius: CGFloat, z: CGFloat, alpha: Double)] {
        guard intensity > 0.001, intensity.isFinite, !anchors.isEmpty else { return [] }
        let clock = finite(time)
        let step = max(1, (anchors.count + 23) / 24)
        let rings = intensity > 0.55 ? 2 : 1
        var ripples: [(center: CGPoint, radius: CGFloat, z: CGFloat, alpha: Double)] = []
        ripples.reserveCapacity(min(anchors.count, 24) * rings)
        for index in Swift.stride(from: 0, to: anchors.count, by: step) {
            let anchor = anchors[index]
            let seed = mixHash(CityScale.texels(anchor.center.x), CityScale.texels(anchor.center.y))
            for ring in 0..<rings {
                let period = 0.86 + Double(ring) * 0.23
                let phase = wrap(clock / period + unit(mixHash(seed, ring + 2)), 1)
                let radius = min(0.34, anchor.radius * 0.48) * CGFloat(0.24 + 0.76 * phase)
                let alpha = (1 - phase) * min(0.8, intensity)
                // Separate impacts across the slick. Reserve the whole outer
                // wavelet and its texel fringe inside the paved footprint.
                let dx = anchor.radius * (ring == 0 ? -0.22 : 0.22)
                let center = CGPoint(x: anchor.center.x + dx, y: anchor.center.y - dx)
                ripples.append((center: center, radius: radius, z: anchor.z, alpha: alpha))
            }
        }
        return ripples
    }

    struct PuddleInk {
        let surface: Path
        let glints: Path
    }

    static func puddleInk(_ anchor: CityRoadNetwork.Puddle) -> PuddleInk {
        var surface = Path(), glints = Path()
        let center = anchor.projected
        let rx = anchor.radius * IsoProjection.s * sqrt(2)
        // Stepped basins and broken strips of reflected sky, not disks.
        let step = max(fxTexel, snapTexel(rx * groundSquash * 0.10))
        let mirror: CGFloat = CityScale.texels(anchor.center.x).isMultiple(of: 2) ? 1 : -1
        for row in -2...2 {
            let reach = snapTexel(rx * (0.81 - CGFloat(abs(row)) * 0.17))
            let shift = mirror * CGFloat(row) * step
            let y = center.y + CGFloat(row) * step
            let strip = texelRect(center.x + shift - reach, y, 2 * reach, step)
            surface.addRect(strip)
            if row == -1 || row == 2 {
                glints.addRect(texelRect(strip.minX + reach * 0.35, y, reach, fxTexel))
            }
        }
        return PuddleInk(surface: surface, glints: glints)
    }

    static func drawPuddles(_ decals: [PuddleInk], visible: [Int], in context: inout GraphicsContext,
                            sample: CityPalette.Sample, intensity: Double) {
        var surface = Path(), glints = Path()
        for index in visible {
            surface.addPath(decals[index].surface)
            glints.addPath(decals[index].glints)
        }
        let basin = Color(red: 0.065, green: 0.083, blue: 0.115)
        let sheen = Color(red: 0.44, green: 0.52, blue: 0.59)
        context.fill(surface, with: .color(basin.opacity(0.63 * intensity)))
        context.fill(glints, with: .color(sheen.opacity(0.24 * intensity * (1 - 0.55 * sample.night))))
    }

    static func drawPuddleRipples(
        _ ripples: [(center: CGPoint, radius: CGFloat, z: CGFloat, alpha: Double)],
        in context: inout GraphicsContext,
        sample: CityPalette.Sample
    ) {
        let pigment = mix(CalmCityStyle.water, CalmCityStyle.paper, 0.25 + unitClamp(sample.night) * 0.2)
        let dim = 0.45 + 0.55 * (1 - unitClamp(sample.night))
        for ripple in ripples {
            let alpha = ripple.alpha * dim * 0.7
            guard alpha > 0.02 else { continue }
            let center = IsoProjection.project(ripple.center.x, ripple.center.y, ripple.z)
            let rx = ripple.radius * IsoProjection.s * sqrt(2)
            let ry = rx * groundSquash
            // Two short crests, sampled by column at native pitch. No
            // dotted circumference that can read as a selection marker.
            let columns = Int(rx * 0.72 / fxTexel)
            var wave = Path()
            for column in -columns...columns {
                let x = CGFloat(column) * fxTexel
                let dy = ry * sqrt(max(0, 1 - x * x / (rx * rx)))
                wave.addRect(texelRect(center.x + x, center.y + dy, fxTexel, fxTexel))
                if column <= 0 {
                    wave.addRect(texelRect(center.x + x, center.y - dy, fxTexel, fxTexel))
                }
            }
            context.fill(wave, with: .color(pigment.color.opacity(alpha)))
        }
    }

    // MARK: Lightning

    private static let lightningWindow: TimeInterval = 6.5
    private static let lightningStride = 4

    private static func lightningBucket(time: TimeInterval) -> Int {
        Int(floor(finite(time) / lightningWindow))
    }

    /// 0 except a short storm flash. Reduced motion and every quieter tier stay dark.
    static func lightningFlash(time: TimeInterval, tier: WeatherTier, reduceMotion: Bool) -> Double {
        guard tier == .storm, !reduceMotion, time.isFinite else { return 0 }
        let window = lightningWindow
        let bucket = lightningBucket(time: time)
        let gate = mixHash(bucket, 91)
        let slot = gate == Int.min ? 0 : abs(gate) % lightningStride
        guard slot == 0 else { return 0 }
        let offset = 0.35 + unit(mixHash(bucket, 17)) * (window - 1.1)
        let local = time - Double(bucket) * window
        let delta = local - offset
        if delta >= 0 && delta < 0.08 { return 1 }
        if delta >= 0.08 && delta < 0.22 {
            return 0.45 * (1 - (delta - 0.08) / 0.14)
        }
        return 0
    }

    static func lightningPrefersTitan(time: TimeInterval) -> Bool {
        (lightningBucket(time: time) / lightningStride).isMultiple(of: 2)
    }

    private static func lightningSeed(time: TimeInterval, bolt: Int) -> Int {
        mixHash(lightningBucket(time: time), bolt)
    }

    static func lightningX(time: TimeInterval, bolt: Int, width: CGFloat, targetX: CGFloat? = nil) -> CGFloat {
        let placement = CGFloat(unit(mixHash(lightningSeed(time: time, bolt: bolt), 3)))
        if let targetX, targetX.isFinite {
            return min(width * 0.97, max(width * 0.03, targetX + width * (placement - 0.5) * 0.20))
        }
        return width * (0.12 + 0.76 * placement)
    }

    static func drawLightningScreen(
        context: inout GraphicsContext, size: CGSize, flash: Double, time: TimeInterval = 0,
        targets: (CGPoint?, CGPoint?) = (nil, nil)
    ) {
        guard flash > 0.02, flash.isFinite, size.width > 2, size.height > 2 else { return }
        let wash = min(1, flash)
        context.fill(
            Path(CGRect(origin: .zero, size: size)),
            with: .color(CalmCityStyle.paper.color.opacity(wash * 0.16))
        )
        let paths = lightningPaths(size: size, time: time, targets: targets)
        let core = mix(CalmCityStyle.paper, CalmCityStyle.water, 0.18)
        context.fill(paths.corona, with: .color(CalmCityStyle.water.color.opacity(wash * 0.49)))
        context.fill(paths.bolt, with: .color(core.color.opacity(wash * 0.95)))
    }

    static func lightningPaths(size: CGSize, time: TimeInterval, targets: (CGPoint?, CGPoint?)) -> (corona: Path, bolt: Path) {
        let grid = CityPixelGrid.screen
        var corona = Path(), boltPath = Path()
        for bolt in 0..<2 {
            let seed = lightningSeed(time: time, bolt: bolt)
            let target = bolt == 0 ? targets.0 : targets.1
            let x = lightningX(time: time, bolt: bolt, width: size.width, targetX: target?.x)
            let end = target ?? CGPoint(x: x, y: size.height * (bolt == 0 ? 0.80 : 0.66))
            var previous = CGPoint(x: x, y: 0)
            let segments = 9
            for segment in 1...segments {
                let t = CGFloat(segment) / CGFloat(segments)
                let jag = CGFloat(unit(mixHash(seed, segment + 8)) - 0.5) * 33 * (1 - t * t)
                let next = CGPoint(x: min(size.width, max(0, x + (end.x - x) * t + jag)), y: end.y * t)
                grid.addLine(&corona, from: previous, to: next, cells: 4)
                grid.addLine(&boltPath, from: previous, to: next, cells: 2)
                if segment == 3 || segment == 5 {
                    let side: CGFloat = (bolt + segment / 2).isMultiple(of: 2) ? 1 : -1
                    let fork = CGPoint(x: next.x + side * 10, y: next.y + 11)
                    grid.addLine(&corona, from: next, to: fork)
                    grid.addLine(&corona, from: fork, to: CGPoint(x: fork.x + side * 13, y: fork.y + 15))
                }
                previous = next
            }
            if let target {
                grid.addCell(&boltPath, at: target, cells: 4)
                grid.addCell(&corona, at: target, cells: 8)
            }
        }
        return (corona, boltPath)
    }

    // MARK: Ambient

    static func ambientParticles(
        time: TimeInterval,
        tier: WeatherTier,
        wind: Double,
        wet: Bool,
        sample: CityPalette.Sample,
        anchors: [CGPoint]
    ) -> [AmbientParticle] {
        guard !anchors.isEmpty else { return [] }
        let clock = finite(time)
        let gust = unitClamp(wind)
        let daylight = sample.dayAmount > 0.45 && sample.night < 0.35
        let nightLife = !wet && (sample.night >= 0.35 || sample.dayAmount < 0.15)
        let plan = debrisPlan(tier: tier, wind: gust)
        let step = max(1, anchors.count / 40)
        var particles: [AmbientParticle] = []
        particles.reserveCapacity(min(120, anchors.count * 4))
        for index in Swift.stride(from: 0, to: anchors.count, by: step) {
            if particles.count >= 120 { break }
            let anchor = anchors[index]
            guard anchor.x.isFinite, anchor.y.isFinite else { continue }
            if daylight && !wet && tier == .calm {
                appendButterfly(&particles, anchor: anchor, index: index, time: clock)
            }
            if nightLife {
                appendFirefly(&particles, anchor: anchor, index: index, slot: 0, time: clock)
                appendFirefly(&particles, anchor: anchor, index: index, slot: 1, time: clock)
            }
            for slot in 0..<plan.petals {
                appendDebris(&particles, anchor: anchor, index: index, slot: slot, time: clock, wind: gust, kind: .petal)
            }
            for slot in 0..<plan.leaves {
                appendDebris(&particles, anchor: anchor, index: index, slot: 8 + slot, time: clock, wind: gust, kind: .leaf)
            }
        }
        return particles
    }

    static func drawAmbientParticles(
        _ particles: [AmbientParticle],
        in context: inout GraphicsContext,
        sample: CityPalette.Sample
    ) {
        let daylight = 1 - unitClamp(sample.night) * 0.5
        for particle in particles {
            let point = IsoProjection.project(particle.x, particle.y, particle.z)
            let size = CGFloat(particle.sizeTexels) * fxTexel
            let alpha = particle.alpha * daylight
            switch particle.kind {
            case .firefly:
                drawFirefly(context: &context, at: point, tint: particle.tint.color, alpha: particle.alpha)
            case .butterfly:
                let wing = size + fxTexel
                fillTexels(&context, point.x - wing, point.y, wing, size, particle.tint, alpha)
                fillTexels(&context, point.x + fxTexel, point.y, wing, size, mix(particle.tint, CalmCityStyle.paper, 0.25), alpha)
                fillTexels(&context, point.x, point.y, fxTexel, wing, CalmCityStyle.ink, alpha * 0.8)
            case .petal, .leaf:
                fillTexels(&context, point.x, point.y, size, size + fxTexel, particle.tint, alpha)
            }
        }
    }

    static func drawFirefly(context: inout GraphicsContext, at point: CGPoint, tint: Color, alpha: Double) {
        guard alpha > 0.02 else { return }
        let grid = CityPixelGrid.native
        let core = grid.rect(point.x - fxBlock, point.y - fxBlock, 2 * fxBlock, 2 * fxBlock)
        var halo = Path()
        halo.addRect(core.insetBy(dx: -fxBlock, dy: 0))
        halo.addRect(core.insetBy(dx: 0, dy: -fxBlock))
        context.fill(halo, with: .color(tint.opacity(alpha * 0.22)))
        context.fill(Path(core), with: .color(tint.opacity(alpha * 0.72)))
        var wick = Path()
        grid.addCell(&wick, at: point, cells: 2)
        context.fill(wick, with: .color(CalmCityStyle.paper.color.opacity(alpha)))
    }

    // MARK: Node FX

    static func drawDomeArcs(
        context: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        time: TimeInterval
    ) {
        guard center.x.isFinite, center.y.isFinite, radius > 1, radius.isFinite else { return }
        let clock = finite(time)
        let core = mix(CalmCityStyle.paper, CalmCityStyle.water, 0.25)
        let reach = min(radius, 80)
        for arc in 0..<3 {
            let heading = Double(arc) / 3 * Double.pi * 2 + clock * 0.35
            var px = center.x
            var py = center.y
            let segments = 7
            for segment in 0..<segments {
                let jag = unit(mixHash(arc, segment + Int(clock * 4))) - 0.5
                let nextX = px + CGFloat(cos(heading)) * reach / CGFloat(segments) + CGFloat(jag) * 3
                let nextY = py + CGFloat(sin(heading)) * reach / CGFloat(segments) * groundSquash
                var streak = Path()
                CityPixelGrid.detail.addLine(&streak, from: CGPoint(x: px, y: py), to: CGPoint(x: nextX, y: nextY),
                                             dash: 4, gap: 2, phase: segment * 3)
                context.fill(streak, with: .color(core.color.opacity(0.76 - Double(segment) * 0.08)))
                px = nextX
                py = nextY
            }
        }
    }
    static func drawChimneyExhaust(
        context: inout GraphicsContext, at point: CGPoint, time: TimeInterval,
        wind: Double, heat: Int, sample: CityPalette.Sample, reduceMotion: Bool
    ) {
        let n = unitClamp(sample.night)
        let pigment = RGB(r: 224 - 97 * n, g: 219 - 82 * n, b: 207 - 46 * n)
        drawVapor(&context, at: point, time: time, wind: unitClamp(wind), color: pigment,
                  rise: 7, alpha: 0.36 + Double(heat) * 0.10, reduceMotion: reduceMotion)
    }

    static func drawLoadPulse(
        context: inout GraphicsContext,
        footprintCorners: [CGPoint],
        progress: Double
    ) {
        let alpha = fade(progress)
        guard alpha > 0.02, footprintCorners.count >= 3,
              footprintCorners.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return }
        var path = Path()
        for index in footprintCorners.indices {
            let start = footprintCorners[index]
            let end = footprintCorners[(index + 1) % footprintCorners.count]
            let dx = end.x - start.x, dy = end.y - start.y
            let steps = max(1, Int((max(abs(dx), abs(dy)) / fxBlock).rounded(.up)))
            for step in 0..<steps {
                let t = CGFloat(step) / CGFloat(steps)
                path.addRect(texelRect(start.x + t * dx, start.y + t * dy, fxBlock, fxBlock))
            }
        }
        context.fill(path, with: .color(CalmCityStyle.coral.color.opacity(alpha * 0.9)))
    }
    static func hazardBeaconOn(at anchor: CGPoint, time: TimeInterval, reduceMotion: Bool) -> Bool {
        reduceMotion || sin(finite(time) * 6.2 + phase(at: anchor, salt: 9) * 2 * .pi) > 0
    }

    static func drawCampfireSparks(
        context: inout GraphicsContext, at point: CGPoint, time: TimeInterval,
        intensity: Double, wind: Double, stoke: Double?, reduceMotion: Bool
    ) {
        let drift = unitClamp(wind)
        let smoke = mix(CalmCityStyle.lavender, CalmCityStyle.ink, 0.43)
        drawVapor(&context, at: point, time: time, wind: drift, color: smoke,
                  rise: 9, alpha: intensity * 0.55, reduceMotion: reduceMotion)
        guard !reduceMotion else { return }
        for index in 0..<7 {
            let t = wrap(time * 0.84 + Double(index) / 7, 1)
            let curl = sin(t * 5 - Double(index) * 1.7)
            let x = point.x + 1.35 * curl + drift * t * t * 5
            let y = point.y - t * (4 + Double(index % 3) * 1.4)
            let size = index.isMultiple(of: 3) ? fxBlock : fxTexel
            let pigment = index.isMultiple(of: 2) ? CalmCityStyle.marigold : CalmCityStyle.coral
            fillTexels(&context, x, y, size, size, pigment, intensity * sin(t * .pi))
        }
        if let t = stoke {
            for index in 0..<9 {
                let dx = Double(index - 4) * (0.35 + 1.3 * t)
                let lift = (7 + Double((index * 7) % 9)) * t - 6 * t * t
                fillTexels(&context, point.x + dx, point.y - lift, fxBlock, fxBlock,
                           CalmCityStyle.sun, intensity * (1 - t))
            }
        }
    }

    private static func drawVapor(
        _ context: inout GraphicsContext, at point: CGPoint, time: TimeInterval,
        wind: Double, color: RGB, rise: CGFloat, alpha: Double, reduceMotion: Bool
    ) {
        guard point.x.isFinite, point.y.isFinite else { return }
        let clock = finite(time)
        for index in 0..<4 {
            let offset = Double(index) * 0.25
            let t = reduceMotion ? 0.12 + offset : wrap(clock * (0.35 + wind * 0.12) + offset, 1)
            let opacity = alpha * (1 - t) * min(1, t * 8)
            guard opacity > 0.02 else { continue }
            var wisp = Path()
            for step in 0..<11 {
                let u = t + Double(step - 5) * Double(fxTexel) / rise
                let curl = sin(u * 9 + Double(index) * 0.9)
                let x = point.x + (0.8 + u * 1.1) * curl * u + wind * rise * 0.68 * u * u
                let y = point.y - rise * u
                let width = step < 3 || step > 7 ? fxTexel : fxBlock
                wisp.addRect(texelRect(x - width / 2, y, width, fxTexel))
            }
            context.fill(wisp, with: .color(color.color.opacity(opacity)))
        }
    }

    static func drawIslandCrystalGlow(context: inout GraphicsContext, at point: CGPoint, load: Double,
                                      time: TimeInterval, era: CityRuntimeEra, crystalBlue: Bool) {
        let maturity = Double(era.rawValue) / 5
        let pulse = 0.85 + 0.15 * sin(finite(time) * 2.2)
        let glow = min(1, (0.16 + 0.62 * unitClamp(load) + 0.24 * maturity) * pulse)
        let hue = crystalBlue ? RGB(r: 172, g: 223, b: 227) : RGB(r: 212, g: 197, b: 247)
        fillGlow(&context, point, 5 + 2 * maturity, 7 + 4 * maturity, hue, 0.42 * glow)
    }


    static func drawArrivalDust(context: inout GraphicsContext, at point: CGPoint, progress: Double) {
        let alpha = fade(progress)
        guard alpha > 0.02, point.x.isFinite, point.y.isFinite else { return }
        let pigment = mix(CalmCityStyle.road, CalmCityStyle.paper, 0.4)
        var motes = Path()
        for index in 0..<22 {
            let angle = Double(index) * 2.399963
            let radius = CGFloat(1.5 + progress * 7) * CGFloat(0.35 + unit(mixHash(index, 2)) * 0.75)
            let x = point.x + cos(angle) * radius
            let y = point.y + sin(angle) * radius * groundSquash
            let size = index.isMultiple(of: 3) ? fxBlock : fxTexel
            motes.addRect(texelRect(x, y, size, size))
        }
        context.fill(motes, with: .color(pigment.color.opacity(alpha * 0.65)))
    }

    static func drawEntranceFlare(context: inout GraphicsContext, at point: CGPoint, progress: Double) {
        let alpha = fade(progress)
        guard alpha > 0.02, point.x.isFinite, point.y.isFinite else { return }
        let height = max(fxTexel, snapTexel(8 + CGFloat(unitClamp(progress)) * 18))
        let pigment = mix(CalmCityStyle.paper, CalmCityStyle.marigold, 0.3)
        fillTexels(&context, point.x, point.y - height, fxTexel, height, pigment, alpha * 0.9)
        fillTexels(&context, point.x - fxTexel, point.y - 4 * fxTexel, 3 * fxTexel, 4 * fxTexel, pigment, alpha)
        fillGlow(&context, point, 6 + CGFloat(progress) * 4, 3, CalmCityStyle.marigold, alpha * 0.4)
    }

    static func leafBurstPigment(bloomingCherry: Bool) -> RGB {
        bloomingCherry ? CalmCityStyle.blossom : CalmCityStyle.leaf
    }

    static func drawLeafBurst(
        context: inout GraphicsContext,
        at point: CGPoint,
        progress: Double,
        bloomingCherry: Bool
    ) {
        let alpha = fade(progress)
        guard alpha > 0.02, point.x.isFinite, point.y.isFinite else { return }
        let pigment = leafBurstPigment(bloomingCherry: bloomingCherry)
        let travel = CGFloat(unitClamp(progress)) * 16
        for index in 0..<12 {
            let angle = Double(index) / 12 * Double.pi * 2 + 0.2
            let reach = travel * (0.65 + unit(mixHash(index, 6)) * 0.4)
            let x = point.x + cos(angle) * reach
            let y = point.y + sin(angle) * reach * 0.72 - CGFloat(progress) * 4
            let lean = index.isMultiple(of: 2) ? fxTexel : -fxTexel
            fillTexels(&context, x, y, fxBlock, fxBlock, pigment, alpha)
            fillTexels(&context, x + lean, y - fxTexel, fxBlock, fxTexel, pigment, alpha * 0.85)
        }
    }

    static func drawHeartBurst(context: inout GraphicsContext, at point: CGPoint, progress: Double) {
        let alpha = fade(progress)
        guard alpha > 0.02, point.x.isFinite, point.y.isFinite else { return }
        for index in 0..<3 {
            let rise = CGFloat(progress) * 14 + CGFloat(index) * 2
            let dx = CGFloat(index - 1) * (4 + CGFloat(progress) * 6)
            drawPixelHeart(&context, CGPoint(x: point.x + dx, y: point.y - rise), alpha * (1 - Double(index) * 0.15))
        }
    }

    static func drawHeadlightFlash(
        context: inout GraphicsContext,
        at point: CGPoint,
        headingRadians: Double,
        progress: Double
    ) {
        let alpha = fade(progress)
        guard alpha > 0.02, point.x.isFinite, point.y.isFinite, headingRadians.isFinite else { return }
        let dx = CGFloat(cos(headingRadians))
        let dy = CGFloat(sin(headingRadians))
        let reach = 6 + CGFloat(unitClamp(progress)) * 12
        fillTexels(&context, point.x, point.y, fxBlock, fxBlock, CalmCityStyle.paper, alpha)
        for step in 1...12 {
            let t = CGFloat(step) / 12
            let distance = reach * t
            let spread = 2 * t
            let size = step.isMultiple(of: 3) ? fxBlock : fxTexel
            fillTexels(
                &context,
                point.x + dx * distance - dy * spread,
                point.y + dy * distance + dx * spread,
                size, size,
                CalmCityStyle.marigold,
                alpha * (1 - Double(t) * 0.72)
            )
        }
    }

    static func drawHornSpark(context: inout GraphicsContext, at point: CGPoint, progress: Double) {
        let alpha = fade(progress)
        guard alpha > 0.02, point.x.isFinite, point.y.isFinite else { return }
        let radius = 2 + CGFloat(unitClamp(progress)) * 8
        for index in 0..<6 {
            let angle = Double(index) / 6 * Double.pi * 2
            let dx = cos(angle), dy = sin(angle)
            let x = point.x + dx * radius, y = point.y + dy * radius
            let pigment = index.isMultiple(of: 2) ? CalmCityStyle.sun : CalmCityStyle.marigold
            fillTexels(&context, x, y, fxBlock, fxBlock, pigment, alpha)
            fillTexels(&context, x - dx * fxBlock, y - dy * fxBlock,
                       fxTexel, fxTexel, pigment, alpha * 0.75)
        }
    }

    // MARK: Landmarks

    static func drawAtomicBeam(
        context: inout GraphicsContext,
        mouth: CGPoint,
        direction: CGVector,
        length: CGFloat,
        time: TimeInterval,
        intensity: Double
    ) {
        guard intensity > 0.01, intensity.isFinite, length > 0.5, length.isFinite, mouth.x.isFinite, mouth.y.isFinite else { return }
        let magnitude = hypot(direction.dx, direction.dy)
        let ux = magnitude > 0.001 ? direction.dx / magnitude : 1
        let uy = magnitude > 0.001 ? direction.dy / magnitude : 0
        let charge = min(1, intensity)
        let clock = finite(time)
        let core = mix(CalmCityStyle.paper, CalmCityStyle.water, 0.22)
        let sections = 8
        let steps = max(1, Int((length / CGFloat(sections) / fxBlock).rounded(.up)))
        for section in 0..<sections {
            let t0 = Double(section) / Double(sections)
            let shimmer = 0.9 + 0.1 * sin(clock * 7 + Double(section) * 1.2)
            let opacity = charge * (1 - 0.55 * t0) * shimmer
            let auraSize = CGFloat(6 + section / 2) * fxTexel
            var aura = Path()
            var ray = Path()
            for step in 0...steps {
                let t = t0 + Double(step) / Double(steps * sections)
                let x = mouth.x + ux * length * t, y = mouth.y + uy * length * t
                aura.addRect(texelRect(x - auraSize / 2, y - auraSize / 2, auraSize, auraSize))
                ray.addRect(texelRect(x - fxTexel, y - fxTexel, fxBlock, fxBlock))
            }
            context.fill(aura, with: .color(CalmCityStyle.water.color.opacity(opacity * 0.42)))
            context.fill(ray, with: .color(core.color.opacity(opacity)))
        }
        fillTexels(&context, mouth.x - 2 * fxTexel, mouth.y - 2 * fxTexel,
                   fxBlock * 2, fxBlock * 2, core, charge)
    }

    // MARK: Drawing

    private static let groundSquash = IsoProjection.fy / IsoProjection.s

    private static func drawSteppedGroundDisc(
        _ context: inout GraphicsContext,
        worldX: CGFloat,
        worldY: CGFloat,
        radiusX: CGFloat,
        radiusY: CGFloat,
        color: RGB,
        alpha: Double
    ) {
        guard alpha > 0.02, radiusX > 0.2, radiusY > 0.2 else { return }
        let center = IsoProjection.project(worldX, worldY)
        let worldSpan = hypot(radiusX, radiusY)
        let vertical = IsoProjection.fy * worldSpan
        let horizontal = 2 * IsoProjection.s * radiusX * radiusY / worldSpan
        let slant = IsoProjection.s * (radiusX * radiusX - radiusY * radiusY) / worldSpan
        let rows = Int(vertical / fxBlock)
        var plate = Path()
        for row in -rows...rows {
            let y = CGFloat(row) * fxBlock
            let t = y / vertical
            let halfWidth = horizontal * sqrt(max(0, 1 - t * t))
            let middle = center.x + t * slant
            let left = snapTexel(middle - halfWidth)
            let right = snapTexel(middle + halfWidth)
            if right > left {
                plate.addRect(texelRect(left, center.y + y, right - left, fxBlock))
            }
        }
        context.fill(plate, with: .color(color.color.opacity(alpha * 0.48)))
    }

    private static func drawPixelHeart(_ context: inout GraphicsContext, _ origin: CGPoint, _ alpha: Double) {
        var heart = Path()
        for (x, y, width) in [(0, 0, 2), (3, 0, 2), (0, 1, 5), (1, 2, 3), (2, 3, 1)] as [(CGFloat, CGFloat, CGFloat)] {
            heart.addRect(texelRect(origin.x + x * fxBlock, origin.y + y * fxBlock, width * fxBlock, fxBlock))
        }
        context.fill(heart, with: .color(CalmCityStyle.coral.color.opacity(alpha)))
    }

    private static func snapTexel(_ point: CGFloat) -> CGFloat { CityPixelGrid.native.snap(point) }

    private static func texelRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
        CityPixelGrid.native.rect(x, y, w, h)
    }

    private static func fillTexels(
        _ context: inout GraphicsContext, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat,
        _ color: RGB, _ alpha: Double
    ) {
        guard alpha > 0.02 else { return }
        context.fill(Path(texelRect(x, y, w, h)), with: .color(color.color.opacity(min(1, alpha))))
    }

    private static func fillGlow(_ context: inout GraphicsContext, _ center: CGPoint, _ rx: CGFloat, _ ry: CGFloat,
                                 _ color: RGB, _ alpha: Double) {
        guard alpha > 0.02, rx > 0, ry > 0, rx < 40, ry < 40, center.x.isFinite, center.y.isFinite else { return }
        CityPixelGrid.wash(&context, at: center, rx: rx, ry: ry, color: color.color.opacity(min(1, alpha)))
    }

    // MARK: Particles

    private static func debrisPlan(tier: WeatherTier, wind: Double) -> (petals: Int, leaves: Int) {
        if tier == .calm && wind < 0.35 { return (0, 0) }
        let petals = wind < 0.72 ? min(3, max(1, Int((wind * 2).rounded(.up)))) : 0
        let leaves = min(5, Int((wind * 4).rounded(.down)) + (tier >= .active ? 1 : 0))
        return (petals, leaves)
    }

    private static func appendButterfly(
        _ particles: inout [AmbientParticle],
        anchor: CGPoint,
        index: Int,
        time: TimeInterval
    ) {
        guard particles.count < 120 else { return }
        let seed = unit(anchorHash(anchor, index))
        let angle = time * 0.8 + seed * Double.pi * 2
        particles.append(AmbientParticle(
            x: anchor.x + CGFloat(cos(angle) * (1.1 + seed)),
            y: anchor.y + CGFloat(sin(angle * 1.3) * 0.8),
            z: 1.35 + CGFloat(sin(angle * 2) * 0.28),
            kind: .butterfly,
            alpha: 0.82,
            sizeTexels: 2,
            tint: mix(CalmCityStyle.marigold, CalmCityStyle.blossom, seed)
        ))
    }

    private static func appendFirefly(
        _ particles: inout [AmbientParticle],
        anchor: CGPoint,
        index: Int,
        slot: Int,
        time: TimeInterval
    ) {
        guard particles.count < 120 else { return }
        let seed = unit(anchorHash(anchor, index * 3 + slot))
        let angle = time * (0.45 + seed * 0.35) + seed * 7
        let blink = 0.35 + 0.65 * pow(0.5 + 0.5 * sin(time * (2.1 + seed) + seed * 6), 2)
        particles.append(AmbientParticle(
            x: anchor.x + CGFloat(cos(angle) * (1.0 + seed * 1.4)),
            y: anchor.y + CGFloat(sin(angle * 1.3) * (0.7 + seed)),
            z: 0.85 + CGFloat(0.45 + 0.4 * sin(angle * 2)),
            kind: .firefly,
            alpha: blink,
            sizeTexels: 2,
            tint: RGB(r: 199, g: 246, b: 133)
        ))
    }

    private static func appendDebris(
        _ particles: inout [AmbientParticle],
        anchor: CGPoint,
        index: Int,
        slot: Int,
        time: TimeInterval,
        wind: Double,
        kind: AmbientKind
    ) {
        guard particles.count < 120 else { return }
        let seed = unit(anchorHash(anchor, slot + index * 5))
        let speed = (kind == .leaf ? 1.15 : 0.55) + wind * (kind == .leaf ? 3.1 : 1.3)
        let traveled = wrap(seed * 8 + time * speed, 36)
        let tint = kind == .petal ? CalmCityStyle.blossom : CalmCityStyle.leaf
        particles.append(AmbientParticle(
            x: anchor.x - 8 + CGFloat(traveled),
            y: anchor.y + CGFloat(sin(time * 0.7 + seed * 6) * (0.35 + wind)),
            z: 1.1 + CGFloat(wrap(seed * 3 + time * (0.25 + wind * 0.4), 2.4)),
            kind: kind,
            alpha: 0.78,
            sizeTexels: kind == .leaf ? 2 : 1,
            tint: tint
        ))
    }

    // MARK: Math

    private static func fade(_ progress: Double) -> Double {
        1 - unitClamp(progress)
    }

    private static func phase(at point: CGPoint, salt: Int) -> Double {
        unit(mixHash(mixHash(Int(point.x * 4), Int(point.y * 4)), salt))
    }

    private static func anchorHash(_ point: CGPoint, _ slot: Int) -> Int {
        mixHash(mixHash(Int((point.x * 10).rounded()), Int((point.y * 10).rounded())), slot)
    }

    private static func finite(_ time: TimeInterval) -> TimeInterval {
        time.isFinite ? time : 0
    }

    private static func unitClamp(_ value: Double) -> Double {
        value.isFinite ? min(1, max(0, value)) : 0
    }

    private static func wrap(_ value: Double, _ modulus: Double) -> Double {
        guard modulus > 0, value.isFinite, modulus.isFinite else { return 0 }
        let remainder = value.truncatingRemainder(dividingBy: modulus)
        return remainder < 0 ? remainder + modulus : remainder
    }

    private static func mixHash(_ a: Int, _ b: Int) -> Int {
        (((2_166_136_261 ^ a) &* 16_777_619) ^ b) &* 16_777_619
    }

    private static func unit(_ hash: Int) -> Double {
        let magnitude = hash == Int.min ? 0 : abs(hash)
        return Double(magnitude % 10_000) / 9_999
    }

    private static func mix(_ a: RGB, _ b: RGB, _ t: Double) -> RGB { RGB.mix(a, b, unitClamp(t)) }

}

extension CityRenderer {
    func enqueueHazardBarricade(
        queue: inout CityLiveQueue, x: CGFloat, y: CGFloat, sample: CityPalette.Sample, time: TimeInterval
    ) {
        let z = scape.groundZ(x: x, y: y)
        let at = IsoProjection.project(x, y, z)
        let beaconOn = CityWeatherFX.hazardBeaconOn(at: at, time: time, reduceMotion: reduceMotion)
        let half = CityVoxelProps.barricadeLength / 2
        let back = CityVoxelProps.barricadeDepth / 2
        let right = CityVoxelProps.barricadeConeX + 6
        let front = max(back, CityVoxelProps.barricadeConeY + 6)
        let bounds = CityWorldBox(
            x: x - CityScale.world(half), y: y - CityScale.world(back),
            w: CityScale.world(half + right), d: CityScale.world(back + front),
            z0: z, z1: z + CityScale.world(CityVoxelProps.barricadeHeight)
        )
        let key = beaconOn ? "prop.barricade:lit" : "prop.barricade:dim"
        let lighting = voxelFrame?.lighting ?? CityLighting.sample(palette: sample, storm: storm)
        queue.shadows.add(on: z >= CityScale.plotSlabHeight
            ? scape.plots.first { !$0.isCivic && CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.d).contains(CGPoint(x: x, y: y)) }?.id
            : nil) { [self] ctx in
            shadowPainter(lighting).drawVoxelShadow(context: &ctx, key: "prop.barricade", at: at) {
                CityVoxelProps.hazardBarricade(beaconOn: false)
            }
        }
        queue.add(box: bounds, screenBounds: bounds.projectedBounds, priority: x + y) { [self] ctx in
            drawVoxel(context: &ctx, key: key, at: at, surfaceZ: z) {
                CityVoxelProps.hazardBarricade(beaconOn: beaconOn)
            }
        }
    }
}

// MARK: - City pigments

/// An RGB color in the reference city's 0...255 channel domain.
struct RGB: Equatable, Sendable {
    let r: Double
    let g: Double
    let b: Double

    static func mix(_ lower: RGB, _ upper: RGB, _ amount: Double) -> RGB {
        RGB(r: lower.r + (upper.r - lower.r) * amount,
            g: lower.g + (upper.g - lower.g) * amount,
            b: lower.b + (upper.b - lower.b) * amount)
    }

    /// The equivalent SwiftUI color normalized to the 0...1 channel domain.
    /// Clamped: palette math (daylight shading of bright candy bases) can
    /// overshoot 255, and an extended-range component would silently promote
    /// the whole rendered canvas to a 16-bit wide-gamut format.
    var color: Color {
        Color(
            red: min(max(r / 255, 0), 1),
            green: min(max(g / 255, 0), 1),
            blue: min(max(b / 255, 0), 1)
        )
    }
}

struct CityPaletteFrame: Equatable, Sendable {
    let key: Int
    let sample: CityPalette.Sample
}

/// Deterministic 24-hour sky and building-lighting palette for the city atlas.
enum CityPalette {
    /// A fully sampled palette for one wrapped fraction of a day.
    struct Sample: Equatable, Sendable {
        let t: Double
        let skyTop: RGB
        let skyHorizon: RGB
        let tint: RGB
        let tintAmount: Double
        let night: Double
        let dayAmount: Double
        let diffuseLeft: Double
        let diffuseRight: Double

        let sunProgress: Double
        let sunOpacity: Double
        var moonOpacity: Double { 1 - sunOpacity }
    }

    /// Dev-render pin, sampled from the same quantized key as the retained base.
    nonisolated(unsafe) static var pinnedDayFraction: Double?

    /// Selects one deterministic palette sample for a normal 15-minute or demo one-second bucket.
    static func frame(date: Date, demo: Bool, calendar: Calendar = .current) -> CityPaletteFrame {
        if let pinnedDayFraction {
            let key = 2_000 + Int((wrappedTime(pinnedDayFraction) * 10_000).rounded(.down))
            return CityPaletteFrame(key: key, sample: sample(for: key))
        }
        if demo {
            let elapsed = date.timeIntervalSinceReferenceDate
            let second = Int(elapsed.truncatingRemainder(dividingBy: 90) + 90).quotientAndRemainder(dividingBy: 90).remainder
            let key = 1_000 + second
            return CityPaletteFrame(key: key, sample: sample(for: key))
        }

        let components = calendar.dateComponents([.hour, .minute], from: date)
        let hour = min(max(components.hour ?? 0, 0), 23)
        let minute = min(max(components.minute ?? 0, 0), 59)
        let step = hour * 4 + minute / 15
        return CityPaletteFrame(key: step, sample: sample(for: step))
    }

    /// Only the retained terrain needs a cache bucket. The moving backdrop
    /// follows the fractional clock even between base-layer refreshes.
    static func skySample(date: Date, demo: Bool, calendar: Calendar = .current) -> Sample {
        sample(t: pinnedDayFraction ?? paletteDayFraction(date: date, demo: demo, calendar: calendar))
    }

    static func sample(for key: Int) -> Sample {
        if key >= 2_000 { return sample(t: Double(key - 2_000) / 10_000) }
        if key >= 1_000 { return sample(t: Double(key - 1_000) / 90) }
        return sample(t: Double(key) / 96)
    }

    /// Samples the calm palette after wrapping `t` into 0..<1.
    static func sample(t: Double) -> Sample {
        let wrapped = wrappedTime(t)
        var index = 0
        while index < keyframes.count - 2 && keyframes[index + 1].time < wrapped {
            index += 1
        }

        let lower = keyframes[index]
        let upper = keyframes[index + 1]
        let fraction = smooth((wrapped - lower.time) / (upper.time - lower.time))
        // Fold the clock at the horizons, easing the turnaround without
        // changing the middle of the track (including the diagonal crossing).
        let phase = 0.5 - abs(wrapped - 0.5)
        let p = 1 - abs(1 - abs(2 * wrapped - 0.5))
        let edge = min(p, 1 - p)
        let u = min(1, edge / 0.04)
        let eased = edge * u * (2 - u)
        let sunProgress = p < 0.5 ? eased : 1 - eased
        let dayAmount = phase > 0.25 ? sin(.pi * sunProgress) : 0

        return Sample(
            t: wrapped,
            skyTop: RGB.mix(lower.skyTop, upper.skyTop, fraction),
            skyHorizon: RGB.mix(lower.skyHorizon, upper.skyHorizon, fraction),
            tint: RGB.mix(lower.tint, upper.tint, fraction),
            tintAmount: lerp(lower.tintAmount, upper.tintAmount, fraction),
            night: lerp(lower.night, upper.night, fraction),
            dayAmount: dayAmount,
            diffuseLeft: sin(sunProgress * .pi / 2),
            diffuseRight: cos(sunProgress * .pi / 2),
            sunProgress: sunProgress,
            sunOpacity: smooth(clamp((phase - 0.23) / 0.04, 0, 1))
        )
    }

    /// Moonlight, not blackout: night keeps about a fifth of each surface's
    /// value and shifts it toward indigo, so land, roofs and water stay
    /// legible as cool silhouettes while lamps and windows carry the warmth.
    static func nightify(_ c: RGB, night: Double) -> RGB {
        let dark = RGB(r: c.r * 0.17 + 10, g: c.g * 0.20 + 16, b: c.b * 0.25 + 38)
        let curved = pow(clamp(night, 0, 1), 1.35)
        return RGB.mix(c, dark, curved * 0.98)
    }

    /// Produces the reference top, left, and right prism colors for a building base color.
    /// Side faces dim by mixing toward the plum ink rather than multiplying
    /// toward black, so candy facades keep their hue at close zoom instead of
    /// collapsing into tan/slate. Directional separation matches the old
    /// multiplicative factors one-for-one.
    static func faceColors(
        base: RGB,
        sample: Sample,
        lighting: CityLighting.Sample? = nil,
        nightAttenuation: Double = 1.0
    ) -> (top: RGB, left: RGB, right: RGB) {
        var factors: (top: Double, left: Double, right: Double)
        if let lighting {
            factors = (
                top: 0.90 + 0.28 * lighting.topIntensity,
                left: 0.36 + 0.30 * lighting.southwestIntensity,
                right: 0.52 + 0.30 * lighting.southeastIntensity
            )
        } else {
            factors = (
                top: 1.02 + 0.10 * sample.dayAmount,
                left: 0.40 + 0.30 * sample.diffuseLeft,
                right: 0.60 + 0.30 * sample.diffuseRight
            )
        }
        // Crafted-atlas stylization: keyed through one CalmCityStyle hook so
        // tops lift toward paper while side faces deepen toward ink, making
        // the isometric prism read as a solid miniature block.
        factors = CalmCityStyle.faceShading(factors: factors)
        var top = shade(base, factors.top)
        var right = RGB.mix(base, CalmCityStyle.ink, 1 - factors.right)
        var left = RGB.mix(base, CalmCityStyle.ink, 1 - factors.left)
        top = RGB.mix(top, sample.tint, sample.tintAmount * 0.40)

        let amber = CalmCityStyle.goldenHorizon
        let rightRim = sample.tintAmount * clamp(1 - sample.sunProgress * 2, 0, 1)
        let leftRim = sample.tintAmount * clamp(sample.sunProgress * 2 - 1, 0, 1)
        right = RGB.mix(right, amber, rightRim * 0.72)
        left = RGB.mix(left, amber, leftRim * 0.72)

        return (
            top: nightify(top, night: sample.night * nightAttenuation * 0.96),
            left: nightify(left, night: sample.night * nightAttenuation),
            right: nightify(right, night: sample.night * nightAttenuation)
        )
    }

    static let terrainDay = CalmCityStyle.ground
    static let surfaceDaylightLift = 0.82

    /// Blends world surfaces through the calm paper-and-sage daylight palette.
    static func surface(day: RGB, night nightBase: RGB, sample: Sample, nightAttenuation: Double = 1, daylightLift: Double = surfaceDaylightLift) -> RGB {
        let daylight = RGB.mix(nightBase, day, daylightLift)
        let base = RGB.mix(daylight, nightBase, sample.night)
        let tinted = RGB.mix(base, sample.tint, sample.tintAmount * 0.25 * (1 - sample.night))
        // Quadratic after-darkening: dusk keeps its pastel-plum charm while
        // midnight pulls hand-set night bases (asphalt, terrain) down to true
        // dark. Scaled by nightAttenuation so base-layer callers keep control.
        return nightify(tinted, night: sample.night * sample.night * 0.65 * nightAttenuation)
    }

    /// Returns the exact reference clock phase for a wrapped fraction of a day.
    static func phaseName(t: Double) -> String {
        let wrapped = wrappedTime(t)
        if wrapped < 0.21 { return "NIGHT" }
        if wrapped < 0.31 { return "DAWN" }
        if wrapped < 0.45 { return "MORNING" }
        if wrapped < 0.62 { return "MIDDAY" }
        if wrapped < 0.70 { return "AFTERNOON" }
        if wrapped < 0.775 { return "GOLDEN HOUR" }
        if wrapped < 0.85 { return "DUSK" }
        return "NIGHT"
    }

    private struct Keyframe: Sendable {
        let time: Double
        let skyTop: RGB
        let skyHorizon: RGB
        let tint: RGB
        let tintAmount: Double
        let night: Double
    }

    private static let keyframes: [Keyframe] = [
        Keyframe(time: 0.00, skyTop: CalmCityStyle.midnightSky, skyHorizon: CalmCityStyle.midnightHorizon, tint: CalmCityStyle.midnightHorizon, tintAmount: 0.18, night: 1.00),
        Keyframe(time: 0.18, skyTop: CalmCityStyle.midnightSky, skyHorizon: CalmCityStyle.midnightHorizon, tint: CalmCityStyle.midnightHorizon, tintAmount: 0.15, night: 0.82),
        Keyframe(time: 0.24, skyTop: CalmCityStyle.dawnTop, skyHorizon: CalmCityStyle.dawnHorizon, tint: CalmCityStyle.dawnHorizon, tintAmount: 0.22, night: 0.50),
        Keyframe(time: 0.285, skyTop: CalmCityStyle.skyTop, skyHorizon: CalmCityStyle.skyHorizon, tint: CalmCityStyle.paper, tintAmount: 0.16, night: 0.18),
        Keyframe(time: 0.34, skyTop: CalmCityStyle.skyTop, skyHorizon: CalmCityStyle.skyHorizon, tint: CalmCityStyle.paper, tintAmount: 0.06, night: 0.03),
        Keyframe(time: 0.50, skyTop: CalmCityStyle.skyTop, skyHorizon: CalmCityStyle.skyHorizon, tint: CalmCityStyle.paper, tintAmount: 0.00, night: 0.00),
        Keyframe(time: 0.66, skyTop: CalmCityStyle.skyTop, skyHorizon: CalmCityStyle.skyHorizon, tint: CalmCityStyle.paper, tintAmount: 0.04, night: 0.02),
        Keyframe(time: 0.735, skyTop: CalmCityStyle.goldenTop, skyHorizon: CalmCityStyle.goldenHorizon, tint: CalmCityStyle.goldenHorizon, tintAmount: 0.20, night: 0.10),
        Keyframe(time: 0.775, skyTop: CalmCityStyle.duskTop, skyHorizon: CalmCityStyle.duskHorizon, tint: CalmCityStyle.duskHorizon, tintAmount: 0.20, night: 0.42),
        Keyframe(time: 0.82, skyTop: CalmCityStyle.midnightSky, skyHorizon: CalmCityStyle.midnightHorizon, tint: CalmCityStyle.midnightHorizon, tintAmount: 0.16, night: 0.78),
        Keyframe(time: 0.88, skyTop: CalmCityStyle.midnightSky, skyHorizon: CalmCityStyle.midnightHorizon, tint: CalmCityStyle.midnightHorizon, tintAmount: 0.18, night: 1.00),
        Keyframe(time: 1.00, skyTop: CalmCityStyle.midnightSky, skyHorizon: CalmCityStyle.midnightHorizon, tint: CalmCityStyle.midnightHorizon, tintAmount: 0.18, night: 1.00),
    ]

    private static func wrappedTime(_ time: Double) -> Double {
        let remainder = time.truncatingRemainder(dividingBy: 1)
        return remainder < 0 ? remainder + 1 : remainder
    }

    private static func clamp(_ value: Double, _ lower: Double, _ upper: Double) -> Double {
        min(max(value, lower), upper)
    }

    private static func lerp(_ lower: Double, _ upper: Double, _ amount: Double) -> Double {
        lower + (upper - lower) * amount
    }

    private static func smooth(_ value: Double) -> Double {
        value * value * (3 - 2 * value)
    }

    private static func shade(_ color: RGB, _ factor: Double) -> RGB {
        RGB(r: color.r * factor, g: color.g * factor, b: color.b * factor)
    }
}

/// Atlas-plate design tokens. The city is drawn like a woodblock print on
/// washi: a short list of mineral pigments (indigo, vermilion, ochre, pine)
/// over warm paper, keyed by a blue-black sumi ink. Hue is rationed — walls
/// and land stay earthen so that status color and lamplight carry meaning.
enum CalmCityStyle {
    static let skyTop = RGB(r: 147, g: 184, b: 204)
    static let skyHorizon = RGB(r: 244, g: 236, b: 219)
    static let ground = RGB(r: 180, g: 187, b: 149)
    static let water = RGB(r: 70, g: 121, b: 152)
    static let ink = RGB(r: 40, g: 44, b: 62)
    static let road = RGB(r: 211, g: 200, b: 177)
    static let paper = RGB(r: 244, g: 236, b: 219)
    static let soilTop = RGB(r: 201, g: 185, b: 154)
    static let coral = RGB(r: 208, g: 86, b: 62)
    static let marigold = RGB(r: 228, g: 170, b: 70)
    static let spruce = RGB(r: 84, g: 140, b: 116)
    static let lavender = RGB(r: 150, g: 144, b: 176)
    static let midnightSky = RGB(r: 19, g: 25, b: 52)
    static let midnightHorizon = RGB(r: 40, g: 54, b: 92)
    static let sun = RGB(r: 240, g: 196, b: 104)
    static let moon = RGB(r: 240, g: 234, b: 210)
    static let leaf = RGB(r: 116, g: 152, b: 98)
    static let leafDeep = RGB(r: 70, g: 112, b: 92)
    static let blossom = RGB(r: 226, g: 156, b: 152)
    /// Kawara roof tile. Every tower wears it, so the skyline reads as one
    static let tile = RGB(r: 70, g: 84, b: 108)
    static let dawnTop = RGB(r: 112, g: 132, b: 168)
    static let dawnHorizon = RGB(r: 238, g: 178, b: 140)
    static let goldenTop = RGB(r: 132, g: 150, b: 176)
    static let goldenHorizon = RGB(r: 238, g: 192, b: 134)
    static let duskTop = RGB(r: 70, g: 80, b: 124)
    static let duskHorizon = RGB(r: 214, g: 128, b: 102)

    static func status(_ mode: CityMode) -> RGB {
        switch mode {
        case .lit: coral
        case .half: marigold
        case .vacant: spruce
        case .closed: lavender
        case .unknown: RGB(r: 138, g: 136, b: 128)
        }
    }

    /// Print-like value structure: roofs sit near their pigment, the shaded
    /// wall drops a clear step, the lit wall half a step. Kept gentler than a
    /// 3D render so faces read as flat inked planes.
    static func faceShading(factors: (top: Double, left: Double, right: Double)) -> (top: Double, left: Double, right: Double) {
        (
            top: min(1.12, factors.top * 1.02),
            left: factors.left * 0.92,
            right: factors.right * 0.98
        )
    }

    enum BuildingState: String {
        case allocated, free, drained, unknown
    }

    /// Scheduler uncertainty and maintenance override inferred per-plot use.
    static func buildingState(for plot: CityPlot) -> BuildingState {
        if plot.node.status == .drain { return .drained }
        if plot.node.status == .unknown { return .unknown }
        switch plot.mode {
        case .closed: return .drained
        case .unknown: return .unknown
        case .vacant: return .free
        case .lit, .half: return .allocated
        }
    }

    /// Facade-dominant mix: a paper wash sits every wall on the same sheet
    /// while the district pigment stays in charge.
    static func pavilionBase(facade: RGB) -> RGB { RGB.mix(paper, facade, 0.7) }

    /// Roof pigment for a wall color: mostly tile, with enough wall left in
    /// it that neighbouring districts' roofs are siblings, not clones.
    static func roofBase(wall: RGB) -> RGB {
        RGB(
            r: tile.r * 0.78 + wall.r * 0.22,
            g: tile.g * 0.78 + wall.g * 0.22,
            b: tile.b * 0.78 + wall.b * 0.22
        )
    }
}

// MARK: - Projected texel lattice

/// Projected voxels and effects share a lattice. Screen overlays can choose
/// their own point pitch without changing the projected world's grid.
struct CityPixelGrid {
    static let texel = IsoProjection.s / CityScale.groundTexelsPerWorldUnit
    static let native = Self(pitch: texel)
    static let detail = Self(pitch: 4 * texel)
    static let effect = Self(pitch: 8 * texel)
    static let screen = Self(pitch: 1)

    let pitch: CGFloat

    func snap(_ value: CGFloat) -> CGFloat { (value / pitch).rounded() * pitch }

    func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
        CGRect(x: snap(x), y: snap(y), width: width, height: height)
    }

    func addCell(_ path: inout Path, at point: CGPoint, cells: Int = 1) {
        let side = CGFloat(cells) * pitch
        path.addRect(rect(point.x - side / 2, point.y - side / 2, side, side))
    }

    /// Integer, major-axis traversal. Coalesce adjacent cells on a straight
    /// row/column into a single rectangle, including long beams and cables.
    @discardableResult
    func addLine(_ path: inout Path, from a: CGPoint, to b: CGPoint, cells: Int = 1,
                 dash: Int = 0, gap: Int = 0, phase: Int = 0) -> Int {
        let half = CGFloat(cells) * 0.5
        let ax = Int((a.x / pitch - half).rounded()), ay = Int((a.y / pitch - half).rounded())
        let bx = Int((b.x / pitch - half).rounded()), by = Int((b.y / pitch - half).rounded())
        let steep = abs(by - ay) > abs(bx - ax)
        let start = steep ? ay : ax, end = steep ? by : bx
        let other = steep ? ax : ay, finish = steep ? bx : by
        let length = abs(end - start), rise = finish - other
        let step = start <= end ? 1 : -1
        let period = dash + gap
        var first = 0, last = -1, lane = other
        func emit(_ path: inout Path) {
            guard last >= first else { return }
            let begin = min(start + first * step, start + last * step)
            let span = CGFloat(last - first + cells) * pitch, width = CGFloat(cells) * pitch
            path.addRect(CGRect(x: CGFloat(steep ? lane : begin) * pitch,
                                y: CGFloat(steep ? begin : lane) * pitch,
                                width: steep ? width : span, height: steep ? span : width))
        }
        for i in 0...length {
            let current = length == 0 ? other : other + (rise * i + (rise < 0 ? -length / 2 : length / 2)) / length
            if dash > 0 && (i + phase) % period >= dash {
                emit(&path)
                last = -1
            } else if last < 0 || current != lane {
                emit(&path)
                first = i; last = i; lane = current
            } else {
                last = i
            }
        }
        emit(&path)
        return length
    }

    func addPolyline(_ path: inout Path, _ points: [CGPoint], closed: Bool = false,
                     cells: Int = 1, dash: Int = 0, gap: Int = 0) {
        guard points.count > 1 else { return }
        var phase = 0
        let segments = points.count - (closed ? 0 : 1)
        for i in 0..<segments {
            let a = points[i], b = points[(i + 1) % points.count]
            let length = addLine(&path, from: a, to: b, cells: cells, dash: dash, gap: gap, phase: phase)
            phase += length
        }
    }

    /// Short curves need only a handful of chords; each chord stays connected
    /// even when its length is much larger than the pitch.
    func addQuadratic(_ path: inout Path, from a: CGPoint, control c: CGPoint, to b: CGPoint,
                      cells: Int = 1, chords: Int = 3) {
        var previous = a
        for i in 1...chords {
            let t = CGFloat(i) / CGFloat(chords), u = 1 - t
            let next = CGPoint(x: u * u * a.x + 2 * u * t * c.x + t * t * b.x,
                               y: u * u * a.y + 2 * u * t * c.y + t * t * b.y)
            addLine(&path, from: previous, to: next, cells: cells)
            previous = next
        }
    }

    /// Rasterize just the run boundaries, not every cell of a filled wedge.
    /// The convex input is in perimeter order; equal neighboring rows merge.
    func addWedge(_ path: inout Path, _ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) {
        let low = Int(floor(min(a.y, b.y, c.y, d.y) / pitch))
        let high = Int(ceil(max(a.y, b.y, c.y, d.y) / pitch))
        var start = low, left: CGFloat = 0, right: CGFloat = 0
        func emit(_ path: inout Path, ending: Int) {
            if right > left && ending > start {
                path.addRect(CGRect(x: left, y: CGFloat(start) * pitch,
                                    width: right - left, height: CGFloat(ending - start) * pitch))
            }
        }
        for row in low..<high {
            let y = (CGFloat(row) + 0.5) * pitch
            var lo = CGFloat.infinity, hi = -CGFloat.infinity
            func cross(_ p: CGPoint, _ q: CGPoint) {
                if (p.y > y) != (q.y > y) {
                    let x = p.x + (y - p.y) * (q.x - p.x) / (q.y - p.y)
                    lo = min(lo, x); hi = max(hi, x)
                }
            }
            cross(a, b); cross(b, c); cross(c, d); cross(d, a)
            let l = hi > lo ? snap(lo) : 0, r = hi > lo ? snap(hi) : 0
            if l != left || r != right {
                emit(&path, ending: row)
                start = row; left = l; right = r
            }
        }
        emit(&path, ending: high)
    }

    /// Odd-even scan conversion for non-convex marks. Only one crossing
    /// buffer is reused for the entire shape; never sample its interior.
    func addPolygon(_ path: inout Path, _ points: [CGPoint]) {
        guard points.count >= 3 else { return }
        var low = points[0].y, high = low
        for point in points.dropFirst() { low = min(low, point.y); high = max(high, point.y) }
        var crossings: [CGFloat] = []
        crossings.reserveCapacity(points.count)
        for row in Int(floor(low / pitch))..<Int(ceil(high / pitch)) {
            let top = CGFloat(row) * pitch, y = top + pitch / 2
            crossings.removeAll(keepingCapacity: true)
            var previous = points[points.count - 1]
            for point in points {
                if (previous.y > y) != (point.y > y) {
                    let t = (y - previous.y) / (point.y - previous.y)
                    crossings.append(previous.x + (point.x - previous.x) * t)
                }
                previous = point
            }
            crossings.sort()
            for i in stride(from: 0, to: crossings.count - crossings.count % 2, by: 2) {
                let left = snap(crossings[i]), right = snap(crossings[i + 1])
                if right > left { path.addRect(CGRect(x: left, y: top, width: right - left, height: pitch)) }
            }
        }
    }

    private static let circle = (0...16).map { index in
        let angle = CGFloat(index % 16) * .pi / 8
        return CGPoint(x: cos(angle), y: sin(angle))
    }

    /// Short, broken wave crests rather than a smooth selection oval.
    func addRing(_ path: inout Path, at center: CGPoint, rx: CGFloat, ry: CGFloat, phase: Int = 0) {
        func point(_ i: Int) -> CGPoint {
            let unit = Self.circle[i]
            return CGPoint(x: center.x + rx * unit.x, y: center.y + ry * unit.y)
        }
        for segment in 0..<16 where ((segment + phase) & 3) != 3 {
            addLine(&path, from: point(segment), to: point(segment + 1))
        }
    }

    /// Baked by row, with sparse alternating edge cells instead of a blur.
    /// Work is proportional to diameter, regardless of the disc's area.
    func addDisc(_ path: inout Path, at center: CGPoint, rx: CGFloat, ry: CGFloat, fringe: Bool = false) {
        let x = snap(center.x), y = snap(center.y)
        let vertical = max(pitch * 0.5, ry)
        let rows = Int((vertical / pitch).rounded(.up))
        for row in -rows..<rows {
            let t = (CGFloat(row) + 0.5) * pitch / vertical
            guard abs(t) <= 1 else { continue }
            let half = max(pitch * 0.5, snap(rx * sqrt(1 - t * t)))
            let left = snap(x - half), right = max(left + pitch, snap(x + half))
            let py = y + CGFloat(row) * pitch
            path.addRect(CGRect(x: left, y: py, width: right - left, height: pitch))
            if fringe {
                let edge = row.isMultiple(of: 2) ? left - pitch : right
                path.addRect(CGRect(x: edge, y: py, width: pitch, height: pitch))
            }
        }
    }

    static func wash(_ context: inout GraphicsContext, at point: CGPoint, rx: CGFloat, ry: CGFloat, color: Color) {
        guard rx > 0, ry > 0 else { return }
        // Use coarser detail for broad casts to cap rows; both pitches are
        // multiples of the same ground texel lattice.
        let grid = rx > 55 || ry > 29 ? Self(pitch: 16 * texel) : rx > 8 ? effect : detail
        var edge = Path(), falloff = Path(), core = Path()
        grid.addDisc(&edge, at: point, rx: rx, ry: ry, fringe: true)
        grid.addDisc(&falloff, at: point, rx: rx * 0.73, ry: ry * 0.71)
        grid.addDisc(&core, at: point, rx: rx * 0.45, ry: ry * 0.45)
        context.fill(edge, with: .color(color.opacity(0.18)))
        context.fill(falloff, with: .color(color.opacity(0.31)))
        context.fill(core, with: .color(color.opacity(0.43)))
    }

    /// A taper painted in nonoverlapping rows. Bands use disjoint paths so
    /// translucent light does not accumulate where neighboring cells touch.
    func fillShaft(_ context: inout GraphicsContext, from start: CGPoint, to end: CGPoint,
                   near: CGVector, far: CGVector, color: Color, bands: [Double]) {
        func corner(_ t: CGFloat, _ sign: CGFloat) -> CGPoint {
            let x = start.x + (end.x - start.x) * t, y = start.y + (end.y - start.y) * t
            return CGPoint(x: x + (near.dx + (far.dx - near.dx) * t) * sign,
                           y: y + (near.dy + (far.dy - near.dy) * t) * sign)
        }
        for (i, alpha) in bands.enumerated() where alpha > 0 {
            let lo = CGFloat(i) / CGFloat(bands.count), hi = CGFloat(i + 1) / CGFloat(bands.count)
            var band = Path()
            addWedge(&band, corner(lo, -1), corner(lo, 1), corner(hi, 1), corner(hi, -1))
            context.fill(band, with: .color(color.opacity(alpha)))
        }
    }
}
