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
    static let fxTexel: CGFloat = IsoProjection.s / CityScale.groundTexelsPerWorldUnit
    static let fxBlock: CGFloat = fxTexel * 2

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

    static func drawCloudShadows(
        _ shadows: [CloudShadow],
        in context: inout GraphicsContext,
        sample: CityPalette.Sample
    ) {
        let night = unitClamp(sample.night)
        let visibility = 0.15 + 0.85 * (1 - night)
        for shadow in shadows {
            let pigment = mix(CalmCityStyle.tile, CalmCityStyle.ink, 0.4 + unitClamp(shadow.darkness) * 0.55)
            drawSteppedGroundDisc(
                &context,
                worldX: shadow.x,
                worldY: shadow.y,
                radiusX: shadow.radiusX,
                radiusY: shadow.radiusY,
                color: pigment,
                alpha: shadow.alpha * visibility
            )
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
        let pigment = clamped(mix(CalmCityStyle.water, CalmCityStyle.paper, 0.42)).color
        // Head pixels are brightest, tails fade; three alpha bands batch the
        // hundreds of storm pixels into three fills.
        var bands = [Path](repeating: Path(), count: 3)
        var weight = [Double](repeating: 0, count: 3)
        var samples = [Int](repeating: 0, count: 3)
        for streak in streaks {
            let length = max(1, streak.length)
            for step in 0..<length {
                let fade = 1 - Double(step) / Double(length + 1)
                let band = min(2, Int((1 - fade) * 3))
                bands[band].addRect(CGRect(x: streak.x + CGFloat(step), y: streak.y + CGFloat(step) * 2, width: 2, height: 2))
                weight[band] += streak.alpha * fade
                samples[band] += 1
            }
        }
        for band in 0..<3 where samples[band] > 0 {
            context.fill(bands[band], with: .color(pigment.opacity(weight[band] / Double(samples[band]))))
        }
    }

    static func puddleRipples(
        time: TimeInterval,
        anchors: [CGPoint],
        intensity: Double
    ) -> [(center: CGPoint, radius: CGFloat, alpha: Double)] {
        guard intensity > 0.001, intensity.isFinite, !anchors.isEmpty else { return [] }
        let clock = finite(time)
        let step = max(1, anchors.count / 24)
        let rings = intensity > 0.55 ? 2 : 1
        var ripples: [(center: CGPoint, radius: CGFloat, alpha: Double)] = []
        ripples.reserveCapacity(min(anchors.count, 24) * rings)
        for index in Swift.stride(from: 0, to: anchors.count, by: step) {
            let anchor = anchors[index]
            guard anchor.x.isFinite, anchor.y.isFinite else { continue }
            for ring in 0..<rings {
                let period = 1.7 + Double(ring) * 0.45
                let phase = wrap(clock / period + unit(mixHash(index, ring + 2)), 1)
                let radius = 0.28 + CGFloat(phase) * CGFloat(0.7 + min(1, intensity) * 1.3)
                let alpha = max(0.05, (1 - phase) * min(0.8, intensity))
                ripples.append((center: anchor, radius: radius, alpha: alpha))
            }
        }
        return ripples
    }

    static func drawPuddleRipples(
        _ ripples: [(center: CGPoint, radius: CGFloat, alpha: Double)],
        in context: inout GraphicsContext,
        sample: CityPalette.Sample
    ) {
        let pigment = mix(CalmCityStyle.water, CalmCityStyle.paper, 0.25 + unitClamp(sample.night) * 0.2)
        let dim = 0.45 + 0.55 * (1 - unitClamp(sample.night))
        for ripple in ripples {
            drawWorldRing(
                &context,
                x: ripple.center.x,
                y: ripple.center.y,
                radius: ripple.radius,
                color: pigment,
                alpha: ripple.alpha * dim * 0.62
            )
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
        targets: (CGFloat?, CGFloat?) = (nil, nil)
    ) {
        guard flash > 0.02, flash.isFinite, size.width > 2, size.height > 2 else { return }
        let wash = min(1, flash)
        context.fill(
            Path(CGRect(origin: .zero, size: size)),
            with: .color(CalmCityStyle.paper.color.opacity(wash * 0.16))
        )
        let core = mix(CalmCityStyle.paper, CalmCityStyle.water, 0.18)
        let edge = CalmCityStyle.water
        for bolt in 0..<2 {
            let seed = lightningSeed(time: time, bolt: bolt)
            var x = lightningX(time: time, bolt: bolt, width: size.width, targetX: bolt == 0 ? targets.0 : targets.1)
            var y = CGFloat(0)
            let segments = 9
            let dy = size.height / CGFloat(segments)
            for segment in 0..<segments {
                let jag = CGFloat(unit(mixHash(seed, segment + 8)) - 0.5) * 16
                let next = CGPoint(x: min(size.width, max(0, x + jag)), y: y + dy)
                let steps = 3
                for step in 0..<steps {
                    let u = CGFloat(step) / CGFloat(steps)
                    let px = x + (next.x - x) * u
                    let py = y + (next.y - y) * u
                    fillPixel(&context, px - 1, py, 2, 3, edge, wash * 0.45)
                    fillPixel(&context, px, py, 2, 2, core, wash * 0.95)
                }
                x = next.x
                y = next.y
            }
        }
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
            if daylight && tier == .calm {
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
        let radius = 3 * fxTexel
        let halo = CGRect(x: point.x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius)
        context.fill(Path(ellipseIn: halo), with: .color(tint.opacity(alpha * 0.20)))
        let core = texelRect(point.x - fxTexel, point.y - fxTexel, fxBlock, fxBlock)
        context.fill(Path(core), with: .color(tint.opacity(alpha * 0.85)))
    }

    // MARK: Node FX

    static func drawOwnBeacon(
        context: inout GraphicsContext,
        roofTop: CGPoint,
        time: TimeInterval,
        sample: CityPalette.Sample,
        reduceMotion: Bool
    ) {
        guard roofTop.x.isFinite, roofTop.y.isFinite else { return }
        let clock = reduceMotion ? 0 : finite(time)
        let pulse = reduceMotion ? 0.88 : 0.62 + 0.38 * (0.5 + 0.5 * sin(clock * 3.4))
        let duskBand = sample.night > 0.05 && sample.night < 0.82
        let dusk = duskBand ? unitClamp(sample.tintAmount) * (0.55 + (1 - unitClamp(sample.dayAmount))) : 0
        let b = fxBlock
        let neck = CGPoint(x: roofTop.x, y: roofTop.y - 7 * b)
        if dusk > 0.04 {
            fillGlow(&context, neck, 8 * b, 6 * b, CalmCityStyle.marigold, dusk * 0.45)
        }
        fillTexels(&context, neck.x - b, neck.y, 2 * b, 7 * b, CalmCityStyle.tile, 0.95)
        fillTexels(&context, neck.x - 3 * b, neck.y - 4 * b, 6 * b, 4 * b, CalmCityStyle.marigold, 0.95)
        fillTexels(&context, neck.x - b, neck.y - 3 * b, 3 * b, 2 * b,
                   mix(CalmCityStyle.sun, CalmCityStyle.paper, 0.35), pulse)
        let orbit = reduceMotion ? 0.4 : clock * 1.6
        for spark in 0..<3 {
            let angle = orbit + Double(spark) / 3 * Double.pi * 2
            let radius = (5 + CGFloat(spark)) * b
            fillTexels(
                &context,
                neck.x + CGFloat(cos(angle)) * radius,
                neck.y - 3 * b + CGFloat(sin(angle)) * radius * 0.62,
                b, b,
                CalmCityStyle.sun,
                0.45 + 0.4 * pulse
            )
        }
    }

    static func drawSteamPlume(
        context: inout GraphicsContext,
        at point: CGPoint,
        time: TimeInterval,
        wind: Double,
        sample: CityPalette.Sample,
        reduceMotion: Bool
    ) {
        let pigment = mix(CalmCityStyle.paper, CalmCityStyle.ink, 0.12 + unitClamp(sample.night) * 0.25)
        drawVapor(&context, at: point, time: time, wind: unitClamp(wind), color: pigment,
                  rise: 14, alpha: 0.58, reduceMotion: reduceMotion)
    }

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
                let dx = nextX - px, dy = nextY - py
                let dots = max(1, Int(ceil(hypot(dx, dy) / (fxBlock * 1.35))))
                var streak = Path()
                for index in 0..<dots {
                    let t = (CGFloat(index) + 0.5) / CGFloat(dots)
                    let dot = index.isMultiple(of: 4) ? fxBlock : fxTexel
                    streak.addRect(texelRect(px + dx * t - dot / 2, py + dy * t - dot / 2, dot, dot))
                }
                context.fill(streak, with: .color(core.color.opacity(0.76 - Double(segment) * 0.08)))
                px = nextX
                py = nextY
            }
        }
    }

    static func drawHazardSite(
        context: inout GraphicsContext,
        atlas: CitySpriteAtlas,
        at point: CGPoint,
        time: TimeInterval,
        sample: CityPalette.Sample,
        reduceMotion: Bool
    ) {
        guard point.x.isFinite, point.y.isFinite else { return }
        if atlas.hasSprite(key: "prop.hazard.anim"),
           atlas.drawSheetFrame(
            key: "prop.hazard.anim",
            context: &context,
            at: point,
            time: finite(time),
            phaseOffset: phase(at: point, salt: 9),
            reduceMotion: reduceMotion,
            sample: sample,
            opacity: 1
           ) {
            return
        }
        let clock = reduceMotion ? 0.2 : finite(time)
        // Sawhorse barricade laid along the pad edge (iso +x axis).
        let along = CGVector(dx: 5.5 / 6.48, dy: 3.4 / 6.48)
        func edge(_ t: CGFloat, lift: CGFloat) -> CGPoint {
            CGPoint(x: point.x + along.dx * t, y: point.y + along.dy * t - lift)
        }
        let ink = CalmCityStyle.ink
        for t: CGFloat in [-6.5, 6.5] {
            let foot = edge(t, lift: 0)
            let postHeight = 46 * fxTexel
            fillTexels(&context, foot.x - 13 * fxTexel, foot.y - postHeight, 4 * fxTexel, postHeight, ink, 0.9)
            fillTexels(&context, foot.x + 7 * fxTexel, foot.y - postHeight, 4 * fxTexel, postHeight, ink, 0.9)
        }
        for segment in 0..<5 {
            let t0 = -8 + CGFloat(segment) * 3.2
            let pigment = segment.isMultiple(of: 2) ? CalmCityStyle.coral : CalmCityStyle.paper
            var plank = Path()
            plank.move(to: edge(t0, lift: 8))
            plank.addLine(to: edge(t0 + 3.2, lift: 8))
            plank.addLine(to: edge(t0 + 3.2, lift: 5))
            plank.addLine(to: edge(t0, lift: 5))
            plank.closeSubpath()
            context.fill(plank, with: .color(pigment.color.opacity(0.97)))
        }
        var outline = Path()
        outline.move(to: edge(-8, lift: 8))
        outline.addLine(to: edge(8, lift: 8))
        outline.addLine(to: edge(8, lift: 5))
        outline.addLine(to: edge(-8, lift: 5))
        outline.closeSubpath()
        context.stroke(outline, with: .color(ink.color.opacity(0.85)), lineWidth: 0.7)
        drawCone(&context, edge(-12, lift: -1))
        drawCone(&context, edge(11, lift: -1))
        drawCone(&context, edge(15, lift: -1))
        let blink = reduceMotion ? 0.9 : (sin(clock * 6.2) > 0 ? 1 : 0.22)
        let lamp = edge(6.5, lift: 10)
        fillGlow(&context, lamp, 5 * fxTexel, 4 * fxTexel, CalmCityStyle.marigold, blink * 0.45)
        fillTexels(&context, lamp.x - fxBlock, lamp.y - fxBlock, 2 * fxBlock, 2 * fxBlock, CalmCityStyle.marigold, blink)
    }

    static func drawGreySmoke(
        context: inout GraphicsContext,
        at point: CGPoint,
        time: TimeInterval,
        reduceMotion: Bool
    ) {
        let pigment = mix(CalmCityStyle.lavender, CalmCityStyle.ink, 0.35)
        drawVapor(&context, at: point, time: time, wind: 0.22, color: pigment,
                  rise: 16, alpha: 0.48, reduceMotion: reduceMotion)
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

    static func drawWindowFlicker(
        context: inout GraphicsContext,
        at point: CGPoint,
        time: TimeInterval,
        sample: CityPalette.Sample,
        reduceMotion: Bool
    ) {
        guard point.x.isFinite, point.y.isFinite else { return }
        let on: Bool
        if reduceMotion {
            on = true
        } else {
            let bucket = Int(floor(finite(time) / 0.4))
            let roll = unit(mixHash(bucket, mixHash(Int(point.x * 10), Int(point.y * 10))))
            on = roll > 0.12
        }
        let alpha = (on ? 0.45 + unitClamp(sample.night) * 0.5 : 0.12)
        fillTexels(&context, point.x, point.y, fxBlock, fxBlock, CalmCityStyle.marigold, alpha)
    }

    static func drawDataPacketStream(
        context: inout GraphicsContext,
        from: CGPoint,
        roofPeak to: CGPoint,
        time: TimeInterval,
        intensity: Double,
        hue: RGB
    ) {
        guard intensity > 0.001, intensity.isFinite, from.x.isFinite, from.y.isFinite, to.x.isFinite, to.y.isFinite else { return }
        let count = min(6, max(1, Int((min(1, intensity) * 5).rounded(.up))))
        let span = hypot(to.x - from.x, to.y - from.y)
        let lift = max(12, span * 0.28)
        let control = CGPoint(x: (from.x + to.x) / 2, y: min(from.y, to.y) - lift)
        let pigment = clamped(hue)
        let glow = mix(pigment, CalmCityStyle.paper, 0.45)
        let clock = finite(time)
        // A faint dotted uplink so the stream reads as a link, not stray dust.
        let dots = min(256, max(6, Int(span / (fxBlock * 5))))
        var trace = Path()
        for index in 0...dots {
            let point = quadratic(from, control, to, CGFloat(index) / CGFloat(dots))
            trace.addRect(texelRect(point.x, point.y, fxTexel, fxTexel))
        }
        context.fill(trace, with: .color(pigment.color.opacity(0.53 * min(1, intensity + 0.3))))
        for index in 0..<count {
            let t = CGFloat(wrap(clock * (0.32 + min(1, intensity) * 0.35) + Double(index) / Double(count), 1))
            let point = quadratic(from, control, to, t)
            let tail = quadratic(from, control, to, max(0, t - 0.012))
            fillTexels(&context, tail.x, tail.y, fxTexel, fxTexel, pigment, 0.65)
            fillTexels(&context, point.x - fxTexel, point.y - fxTexel, fxBlock, fxBlock, pigment, 0.96)
            fillTexels(&context, point.x, point.y, fxTexel, fxTexel, glow, 0.92)
        }
    }

    static func drawIslandCrystalGlow(
        context: inout GraphicsContext,
        at point: CGPoint,
        load: Double,
        time: TimeInterval,
        era: CityRuntimeEra = .idle
    ) {
        guard point.x.isFinite, point.y.isFinite else { return }
        let charge = unitClamp(load)
        let maturity = Double(era.rawValue) / 5
        let pulse = 0.85 + 0.15 * sin(finite(time) * 2.2)
        let glow = min(1, (0.16 + 0.62 * charge + 0.24 * maturity) * pulse)
        fillGlow(&context, point, 7 + 4 * maturity, 5 + 3 * maturity, CalmCityStyle.water, glow * 0.55)
        let b = fxBlock
        fillTexels(&context, point.x - b, point.y - 4 * b, 2 * b, 2 * b,
                   mix(CalmCityStyle.paper, CalmCityStyle.water, 0.3), glow)
        fillTexels(&context, point.x - 3 * b, point.y - b, 6 * b, 3 * b, CalmCityStyle.water, min(1, glow + 0.2))
        fillTexels(&context, point.x - b, point.y + 2 * b, 2 * b, 3 * b,
                   mix(CalmCityStyle.water, CalmCityStyle.ink, 0.25), glow)
    }

    static func drawPixelUmbrella(
        context: inout GraphicsContext,
        headTop: CGPoint,
        hue: RGB
    ) {
        guard headTop.x.isFinite, headTop.y.isFinite else { return }
        let pigment = clamped(hue)
        let b = fxBlock
        fillTexels(&context, headTop.x - b, headTop.y + 4 * b, b, 9 * b, CalmCityStyle.ink, 0.9)
        fillTexels(&context, headTop.x - 5 * b, headTop.y, 10 * b, b, pigment, 0.95)
        fillTexels(&context, headTop.x - 6 * b, headTop.y + b, 12 * b, 2 * b, pigment, 0.95)
        fillTexels(&context, headTop.x - 7 * b, headTop.y + 3 * b, 14 * b, b,
                   mix(pigment, CalmCityStyle.ink, 0.2), 0.95)
    }

    static func drawHazardBlinker(context: inout GraphicsContext, at point: CGPoint, time: TimeInterval) {
        guard point.x.isFinite, point.y.isFinite else { return }
        let phase = wrap(finite(time), 0.7)
        let left = phase < 0.28 ? 1.0 : 0.18
        let right = phase >= 0.35 && phase < 0.63 ? 1.0 : 0.18
        fillTexels(&context, point.x - 3 * fxBlock, point.y, fxBlock, fxBlock, CalmCityStyle.marigold, left)
        fillTexels(&context, point.x + 2 * fxBlock, point.y, fxBlock, fxBlock, CalmCityStyle.marigold, right)
    }

    // MARK: Events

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

    static func drawFireworkRings(
        context: inout GraphicsContext,
        at point: CGPoint,
        progress: Double,
        hue: RGB
    ) {
        let alpha = fade(progress)
        guard alpha > 0.02, point.x.isFinite, point.y.isFinite else { return }
        let pigment = clamped(hue)
        for ring in 0..<3 {
            let radius = CGFloat(4 + ring * 3) + CGFloat(unitClamp(progress)) * CGFloat(10 + ring * 6)
            drawScreenIsoRing(
                &context,
                at: point,
                radius: radius,
                dot: fxBlock,
                color: ring == 1 ? mix(pigment, CalmCityStyle.paper, 0.35) : pigment,
                alpha: alpha * (0.9 - Double(ring) * 0.2)
            )
        }
    }

    static func drawStatusRingPulse(
        context: inout GraphicsContext,
        at point: CGPoint,
        progress: Double,
        color: StatusRing
    ) {
        let alpha = fade(progress)
        guard alpha > 0.02, point.x.isFinite, point.y.isFinite else { return }
        let radius = 4 + CGFloat(unitClamp(progress)) * 14
        drawScreenIsoRing(&context, at: point, radius: radius, dot: fxBlock, color: color.pigment, alpha: alpha * 0.9)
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

    static func drawRoarShockwave(context: inout GraphicsContext, center: CGPoint, progress: Double) {
        let alpha = fade(progress)
        guard alpha > 0.02, center.x.isFinite, center.y.isFinite else { return }
        let radius = 4 + CGFloat(unitClamp(progress)) * 34
        drawScreenIsoRing(
            &context,
            at: center,
            radius: radius,
            dot: fxBlock,
            color: mix(CalmCityStyle.paper, CalmCityStyle.water, 0.3),
            alpha: alpha
        )
    }

    static func drawDorsalGlow(
        context: inout GraphicsContext,
        points: [CGPoint],
        intensity: Double,
        time: TimeInterval
    ) {
        guard intensity > 0.01, intensity.isFinite else { return }
        let charge = min(1, intensity)
        let clock = finite(time)
        let pigment = mix(CalmCityStyle.paper, CalmCityStyle.water, 0.28)
        var drawn = 0
        for (index, point) in points.enumerated() {
            if drawn >= 24 { break }
            guard point.x.isFinite, point.y.isFinite else { continue }
            let twinkle = 0.75 + 0.25 * sin(clock * 2 + Double(index))
            fillGlow(&context, point, 7, 6, CalmCityStyle.water, charge * 0.55 * twinkle)
            fillTexels(&context, point.x - fxBlock, point.y - fxBlock, 2 * fxBlock, 2 * fxBlock,
                       CalmCityStyle.water, charge * 0.85 * twinkle)
            fillTexels(&context, point.x - fxTexel, point.y - fxTexel, fxBlock, fxBlock, pigment, charge * twinkle)
            drawn += 1
        }
    }

    static func drawRunePebbles(
        context: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        time: TimeInterval,
        count: Int,
        intensity: Double
    ) {
        let pebbles = min(12, max(0, count))
        guard pebbles > 0, intensity > 0.01, intensity.isFinite, radius.isFinite, radius > 0,
              center.x.isFinite, center.y.isFinite else { return }
        let clock = finite(time)
        let charge = min(1, intensity)
        for index in 0..<pebbles {
            let angle = clock * 0.7 + Double(index) / Double(pebbles) * Double.pi * 2
            let pigment = index.isMultiple(of: 2) ? CalmCityStyle.marigold : mix(CalmCityStyle.water, CalmCityStyle.paper, 0.3)
            fillTexels(
                &context,
                center.x + CGFloat(cos(angle)) * radius,
                center.y + CGFloat(sin(angle)) * radius * groundSquash,
                fxBlock, fxBlock, pigment, 0.55 + 0.4 * charge
            )
        }
    }

    static func drawRuneGlow(
        context: inout GraphicsContext,
        at point: CGPoint,
        radius: CGFloat,
        intensity: Double
    ) {
        guard intensity > 0.01, intensity.isFinite, radius > 0, radius.isFinite, point.x.isFinite, point.y.isFinite else { return }
        let charge = min(1, intensity)
        let reach = min(radius, 28)
        fillGlow(&context, point, reach, reach * 0.72, CalmCityStyle.marigold, charge * 0.4)
        fillTexels(&context, point.x - fxTexel, point.y - fxTexel, fxBlock, fxBlock,
                   mix(CalmCityStyle.coral, CalmCityStyle.paper, 0.25), charge)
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

    private static func drawWorldRing(
        _ context: inout GraphicsContext,
        x: CGFloat,
        y: CGFloat,
        radius: CGFloat,
        color: RGB,
        alpha: Double
    ) {
        // A ground circle projects to an axis-aligned ellipse with a sqrt(2) wider radius.
        drawScreenIsoRing(&context, at: IsoProjection.project(x, y),
                          radius: radius * IsoProjection.s * sqrt(2),
                          dot: fxTexel, color: color, alpha: alpha)
    }

    private static func drawScreenIsoRing(
        _ context: inout GraphicsContext,
        at center: CGPoint,
        radius: CGFloat,
        dot: CGFloat,
        color: RGB,
        alpha: Double
    ) {
        guard alpha > 0.02, radius > 0, radius.isFinite, center.x.isFinite, center.y.isFinite else { return }
        let step = max(dot, fxBlock) * 1.24
        let count = min(640, max(12, Int((2 * .pi * radius / step).rounded(.up))))
        var ring = Path()
        for index in 0..<count {
            let theta = CGFloat(index) / CGFloat(count) * .pi * 2
            let x = center.x + cos(theta) * radius - dot / 2
            let y = center.y + sin(theta) * radius * groundSquash - dot / 2
            ring.addRect(texelRect(x, y, dot, dot))
        }
        context.fill(ring, with: .color(color.color.opacity(alpha)))
    }

    private static func drawCone(_ context: inout GraphicsContext, _ base: CGPoint) {
        let b = fxBlock
        fillTexels(&context, base.x - 2 * b, base.y - b, 5 * b, b, CalmCityStyle.ink, 0.9)
        fillTexels(&context, base.x - b, base.y - 3 * b, 3 * b, 2 * b, CalmCityStyle.coral, 0.95)
        fillTexels(&context, base.x - b, base.y - 3 * b, 3 * b, fxTexel, CalmCityStyle.paper, 0.9)
        fillTexels(&context, base.x, base.y - 5 * b, b, 2 * b, CalmCityStyle.coral, 0.95)
    }

    private static func drawPixelHeart(_ context: inout GraphicsContext, _ origin: CGPoint, _ alpha: Double) {
        let b = fxBlock
        var heart = Path()
        heart.addRect(texelRect(origin.x, origin.y, 2 * b, b))
        heart.addRect(texelRect(origin.x + 3 * b, origin.y, 2 * b, b))
        heart.addRect(texelRect(origin.x, origin.y + b, 5 * b, b))
        heart.addRect(texelRect(origin.x + b, origin.y + 2 * b, 3 * b, b))
        heart.addRect(texelRect(origin.x + 2 * b, origin.y + 3 * b, b, b))
        context.fill(heart, with: .color(CalmCityStyle.coral.color.opacity(alpha)))
    }

    private static func snapTexel(_ point: CGFloat) -> CGFloat {
        (point / fxTexel).rounded() * fxTexel
    }

    private static func texelRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
        CGRect(x: snapTexel(x), y: snapTexel(y), width: w, height: h)
    }

    private static func fillTexels(
        _ context: inout GraphicsContext, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat,
        _ color: RGB, _ alpha: Double
    ) {
        guard alpha > 0.02 else { return }
        context.fill(Path(texelRect(x, y, w, h)), with: .color(color.color.opacity(min(1, alpha))))
    }

    private static func fillPixel(
        _ context: inout GraphicsContext,
        _ x: CGFloat,
        _ y: CGFloat,
        _ w: CGFloat,
        _ h: CGFloat,
        _ color: RGB,
        _ alpha: Double
    ) {
        guard alpha > 0.02, w > 0, h > 0, x.isFinite, y.isFinite else { return }
        let rect = CGRect(x: x.rounded(), y: y.rounded(), width: w, height: h)
        context.fill(Path(rect), with: .color(color.color.opacity(min(1, alpha))))
    }

    private static func fillGlow(
        _ context: inout GraphicsContext,
        _ center: CGPoint,
        _ rx: CGFloat,
        _ ry: CGFloat,
        _ color: RGB,
        _ alpha: Double
    ) {
        guard alpha > 0.02, rx > 0, ry > 0, rx < 40, ry < 40, center.x.isFinite, center.y.isFinite else { return }
        let rect = CGRect(x: center.x - rx, y: center.y - ry, width: rx * 2, height: ry * 2)
        context.fill(Path(ellipseIn: rect), with: .color(color.color.opacity(min(1, alpha))))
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

    private static func quadratic(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ t: CGFloat) -> CGPoint {
        let u = 1 - t
        return CGPoint(
            x: u * u * a.x + 2 * u * t * b.x + t * t * c.x,
            y: u * u * a.y + 2 * u * t * b.y + t * t * c.y
        )
    }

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
        var hash = (2_166_136_261 ^ a) &* 16_777_619
        hash = (hash ^ b) &* 16_777_619
        return hash
    }

    private static func unit(_ hash: Int) -> Double {
        let magnitude = hash == Int.min ? 0 : abs(hash)
        return Double(magnitude % 10_000) / 9_999
    }

    private static func mix(_ lower: RGB, _ upper: RGB, _ amount: Double) -> RGB {
        let t = unitClamp(amount)
        return RGB(
            r: min(255, max(0, lower.r + (upper.r - lower.r) * t)),
            g: min(255, max(0, lower.g + (upper.g - lower.g) * t)),
            b: min(255, max(0, lower.b + (upper.b - lower.b) * t))
        )
    }

    private static func clamped(_ color: RGB) -> RGB {
        RGB(
            r: min(255, max(0, color.r)),
            g: min(255, max(0, color.g)),
            b: min(255, max(0, color.b))
        )
    }
}
