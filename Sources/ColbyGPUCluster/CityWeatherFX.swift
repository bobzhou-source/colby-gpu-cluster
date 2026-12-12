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
    var size: CGFloat
    var phase: Double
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
                alpha: ripple.alpha * dim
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
        sample: CityPalette.Sample,
        anchors: [CGPoint]
    ) -> [AmbientParticle] {
        guard !anchors.isEmpty else { return [] }
        let clock = finite(time)
        let gust = unitClamp(wind)
        let daylight = sample.dayAmount > 0.45 && sample.night < 0.35
        let nightLife = sample.night >= 0.35 || sample.dayAmount < 0.15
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
        sample: CityPalette.Sample,
        pixelScale: CGFloat = 1
    ) {
        let night = unitClamp(sample.night)
        let k = max(0.1, pixelScale)
        for particle in particles {
            let point = IsoProjection.project(particle.x, particle.y, particle.z)
            let alpha = particle.kind == .firefly ? particle.alpha : particle.alpha * (1 - night * 0.5)
            let size = max(1.5, particle.size) * k
            switch particle.kind {
            case .firefly:
                fillGlow(&context, point, 3.2 * k, 3.2 * k, particle.tint, alpha * 0.35)
                fillPixel(&context, point.x, point.y, size, size, particle.tint, alpha)
            case .butterfly:
                let wing = size + k
                fillPixel(&context, point.x - wing, point.y, wing, size, particle.tint, alpha)
                fillPixel(&context, point.x + k, point.y, wing, size, mix(particle.tint, CalmCityStyle.paper, 0.25), alpha)
                fillPixel(&context, point.x, point.y, 2 * k, size + k, CalmCityStyle.ink, alpha * 0.8)
            case .petal, .leaf:
                fillPixel(&context, point.x, point.y, size, size + k, particle.tint, alpha)
            }
        }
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
        if dusk > 0.04 {
            fillGlow(&context, roofTop, 11, 8, CalmCityStyle.marigold, dusk * 0.45)
        }
        fillPixel(&context, roofTop.x - 1, roofTop.y, 2, 7, CalmCityStyle.tile, 0.95)
        fillPixel(&context, roofTop.x - 3, roofTop.y - 4, 6, 4, CalmCityStyle.marigold, 0.95)
        fillPixel(&context, roofTop.x - 1, roofTop.y - 3, 3, 2, mix(CalmCityStyle.sun, CalmCityStyle.paper, 0.35), pulse)
        let orbit = reduceMotion ? 0.4 : clock * 1.6
        for spark in 0..<3 {
            let angle = orbit + Double(spark) / 3 * Double.pi * 2
            let radius: CGFloat = 5 + CGFloat(spark)
            fillPixel(
                &context,
                roofTop.x + CGFloat(cos(angle)) * radius,
                roofTop.y - 3 + CGFloat(sin(angle)) * radius * 0.62,
                2, 2,
                CalmCityStyle.sun,
                0.45 + 0.4 * pulse
            )
        }
    }

    static func drawSteamPlume(
        context: inout GraphicsContext,
        atlas: CitySpriteAtlas,
        at point: CGPoint,
        time: TimeInterval,
        wind: Double,
        sample: CityPalette.Sample,
        reduceMotion: Bool
    ) {
        guard point.x.isFinite, point.y.isFinite else { return }
        if atlas.hasSprite(key: "fx.steam.anim"),
           atlas.drawSheetFrame(
            key: "fx.steam.anim",
            context: &context,
            at: point,
            time: finite(time),
            phaseOffset: phase(at: point, salt: 4),
            speedMultiplier: 0.75 + unitClamp(wind) * 0.7,
            reduceMotion: reduceMotion,
            sample: sample,
            opacity: 0.92
           ) {
            return
        }
        let clock = reduceMotion ? 1.1 : finite(time)
        let gust = CGFloat(unitClamp(wind))
        let pigment = mix(CalmCityStyle.paper, CalmCityStyle.ink, 0.12 + unitClamp(sample.night) * 0.25)
        for index in 0..<3 {
            let cycle = reduceMotion ? 0.35 + Double(index) * 0.15 : wrap(clock * (0.28 + Double(index) * 0.04) + Double(index) * 0.33, 1)
            let rise = CGFloat(cycle) * 14
            let lean = gust * 12 * CGFloat(cycle)
            fillGlow(
                &context,
                CGPoint(x: point.x + lean, y: point.y - rise),
                2.2 + CGFloat(cycle) * 3.2,
                1.6 + CGFloat(cycle) * 2.2,
                pigment,
                (1 - cycle) * 0.55
            )
        }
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
                fillPixel(&context, (px + nextX) / 2, (py + nextY) / 2, 2, 2, core, 0.8 - Double(segment) * 0.08)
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
            fillPixel(&context, foot.x - 2, foot.y - 7, 1.2, 7, ink, 0.9)
            fillPixel(&context, foot.x + 1, foot.y - 7, 1.2, 7, ink, 0.9)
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
        fillGlow(&context, lamp, 4, 3, CalmCityStyle.marigold, blink * 0.45)
        fillPixel(&context, lamp.x - 1.5, lamp.y - 1.5, 3, 3, CalmCityStyle.marigold, blink)
    }

    static func drawGreySmoke(
        context: inout GraphicsContext,
        at point: CGPoint,
        time: TimeInterval,
        reduceMotion: Bool
    ) {
        guard point.x.isFinite, point.y.isFinite else { return }
        let clock = reduceMotion ? 1.2 : finite(time)
        let pigment = mix(CalmCityStyle.lavender, CalmCityStyle.ink, 0.35)
        for index in 0..<3 {
            let cycle = reduceMotion ? 0.4 + Double(index) * 0.12 : wrap(clock * 0.32 + Double(index) * 0.33, 1)
            let rise = CGFloat(cycle) * 16
            let drift = CGFloat(unit(mixHash(index, 4)) - 0.5) * 5
            fillGlow(
                &context,
                CGPoint(x: point.x + drift, y: point.y - rise),
                2 + CGFloat(cycle) * 3.5,
                1.5 + CGFloat(cycle) * 2.4,
                pigment,
                (1 - cycle) * 0.5
            )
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
        fillPixel(&context, point.x, point.y, 2, 2, CalmCityStyle.marigold, alpha)
    }

    static func drawDataPacketStream(
        context: inout GraphicsContext,
        from: CGPoint,
        to: CGPoint,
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
        let dots = max(6, Int(span / 6))
        for index in 1..<dots {
            let point = quadratic(from, control, to, CGFloat(index) / CGFloat(dots))
            fillPixel(&context, point.x - 1, point.y - 1, 2, 2, pigment, 0.45 * min(1, intensity + 0.3))
        }
        for index in 0..<count {
            let t = CGFloat(wrap(clock * (0.32 + min(1, intensity) * 0.35) + Double(index) / Double(count), 1))
            let point = quadratic(from, control, to, t)
            fillPixel(&context, point.x - 3, point.y - 3, 7, 7, glow, 0.30 * min(1, intensity + 0.3))
            fillPixel(&context, point.x - 1.5, point.y - 1.5, 4, 4, pigment, 0.92)
            fillPixel(&context, point.x - 0.5, point.y - 1.5, 1.5, 1.5, CalmCityStyle.paper, 0.8)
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
        fillPixel(&context, point.x - 1, point.y - 4, 2, 2, mix(CalmCityStyle.paper, CalmCityStyle.water, 0.3), glow)
        fillPixel(&context, point.x - 3, point.y - 1, 6, 3, CalmCityStyle.water, min(1, glow + 0.2))
        fillPixel(&context, point.x - 1, point.y + 2, 2, 3, mix(CalmCityStyle.water, CalmCityStyle.ink, 0.25), glow)
    }

    static func drawPixelUmbrella(
        context: inout GraphicsContext,
        headTop: CGPoint,
        hue: RGB,
        scale: CGFloat
    ) {
        guard headTop.x.isFinite, headTop.y.isFinite, scale.isFinite, scale > 0.05 else { return }
        let pigment = clamped(hue)
        let width = 8 * scale
        fillPixel(&context, headTop.x - width / 2, headTop.y, width, 2 * scale, pigment, 0.95)
        fillPixel(&context, headTop.x - width / 2 + scale, headTop.y + 2 * scale, width - 2 * scale, 2 * scale, mix(pigment, CalmCityStyle.ink, 0.2), 0.95)
        fillPixel(&context, headTop.x - scale, headTop.y + 3 * scale, 2 * scale, 5 * scale, CalmCityStyle.ink, 0.9)
    }

    static func drawHazardBlinker(context: inout GraphicsContext, at point: CGPoint, time: TimeInterval) {
        guard point.x.isFinite, point.y.isFinite else { return }
        let phase = wrap(finite(time), 0.7)
        let left = phase < 0.28 ? 1.0 : 0.18
        let right = phase >= 0.35 && phase < 0.63 ? 1.0 : 0.18
        fillPixel(&context, point.x - 4, point.y, 2, 2, CalmCityStyle.marigold, left)
        fillPixel(&context, point.x + 2, point.y, 2, 2, CalmCityStyle.marigold, right)
    }

    // MARK: Events

    static func drawArrivalDust(context: inout GraphicsContext, at point: CGPoint, progress: Double) {
        let alpha = fade(progress)
        guard alpha > 0.02, point.x.isFinite, point.y.isFinite else { return }
        let pigment = mix(CalmCityStyle.road, CalmCityStyle.paper, 0.4)
        for index in 0..<5 {
            let angle = Double(index) / 5 * Double.pi * 2
            let radius = CGFloat(1.5 + progress * 7) * CGFloat(0.7 + unit(mixHash(index, 2)) * 0.4)
            fillGlow(
                &context,
                CGPoint(x: point.x + CGFloat(cos(angle)) * radius, y: point.y + CGFloat(sin(angle)) * radius * groundSquash),
                2 + CGFloat(progress) * 2,
                1.4,
                pigment,
                alpha * 0.45
            )
        }
    }

    static func drawEntranceFlare(context: inout GraphicsContext, at point: CGPoint, progress: Double) {
        let alpha = fade(progress)
        guard alpha > 0.02, point.x.isFinite, point.y.isFinite else { return }
        let height = 8 + CGFloat(progress) * 18
        fillPixel(&context, point.x - 1, point.y - height, 3, height, mix(CalmCityStyle.paper, CalmCityStyle.marigold, 0.3), alpha * 0.9)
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
                dots: 8 + ring * 3,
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
        drawScreenIsoRing(&context, at: point, radius: radius, dots: 14, color: color.pigment, alpha: alpha * 0.9)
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
        for index in 0..<8 {
            let angle = Double(index) / 8 * Double.pi * 2 + 0.2
            fillPixel(
                &context,
                point.x + CGFloat(cos(angle)) * travel,
                point.y + CGFloat(sin(angle)) * travel * 0.72 - CGFloat(progress) * 4,
                2, 3, pigment, alpha
            )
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
        fillPixel(&context, point.x, point.y, 2, 2, CalmCityStyle.paper, alpha)
        for step in 1...4 {
            let distance = reach * CGFloat(step) / 4
            let spread = CGFloat(step)
            fillPixel(
                &context,
                point.x + dx * distance - dy * spread,
                point.y + dy * distance + dx * spread,
                2, 2,
                CalmCityStyle.marigold,
                alpha * (1 - Double(step) * 0.18)
            )
        }
    }

    static func drawHornSpark(context: inout GraphicsContext, at point: CGPoint, progress: Double) {
        let alpha = fade(progress)
        guard alpha > 0.02, point.x.isFinite, point.y.isFinite else { return }
        let radius = 2 + CGFloat(unitClamp(progress)) * 8
        for index in 0..<6 {
            let angle = Double(index) / 6 * Double.pi * 2
            fillPixel(
                &context,
                point.x + CGFloat(cos(angle)) * radius,
                point.y + CGFloat(sin(angle)) * radius,
                2, 2,
                index.isMultiple(of: 2) ? CalmCityStyle.sun : CalmCityStyle.marigold,
                alpha
            )
        }
    }

    static func drawLoadPulse(
        context: inout GraphicsContext,
        footprintCorners: [CGPoint],
        progress: Double
    ) {
        let alpha = fade(progress)
        guard alpha > 0.02, footprintCorners.count >= 3 else { return }
        var path = Path()
        var started = false
        for corner in footprintCorners where corner.x.isFinite && corner.y.isFinite {
            if started {
                path.addLine(to: corner)
            } else {
                path.move(to: corner)
                started = true
            }
        }
        guard started else { return }
        path.closeSubpath()
        context.stroke(
            path,
            with: .color(CalmCityStyle.coral.color.opacity(alpha * 0.9)),
            style: StrokeStyle(lineWidth: 2, lineCap: .square, lineJoin: .miter)
        )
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
        let steps = min(40, max(2, Int(length / 3)))
        let stepLength = length / CGFloat(steps)
        let charge = min(1, intensity)
        let clock = finite(time)
        let core = mix(CalmCityStyle.paper, CalmCityStyle.water, 0.22)
        for index in 0...steps {
            let distance = CGFloat(index) * stepLength
            let shimmer = 0.9 + 0.1 * sin(clock * 7 + Double(index) * 0.6)
            let fade = charge * (1 - 0.4 * Double(index) / Double(steps)) * shimmer
            let x = mouth.x + ux * distance
            let y = mouth.y + uy * distance
            let spread = 1 + CGFloat(index) / CGFloat(steps)
            fillGlow(&context, CGPoint(x: x, y: y), 4.5 * spread, 3.2 * spread, CalmCityStyle.water, fade * 0.30)
            fillPixel(&context, x - 2 * spread, y - 2 * spread, 4 * spread, 4 * spread, CalmCityStyle.water, fade * 0.75)
            fillPixel(&context, x - 1, y - 1, 2.5, 2.5, core, fade)
        }
        fillGlow(&context, mouth, 6, 5, core, charge * 0.6)
    }

    static func drawRoarShockwave(context: inout GraphicsContext, center: CGPoint, progress: Double) {
        let alpha = fade(progress)
        guard alpha > 0.02, center.x.isFinite, center.y.isFinite else { return }
        let radius = 4 + CGFloat(unitClamp(progress)) * 34
        drawScreenIsoRing(
            &context,
            at: center,
            radius: radius,
            dots: 18,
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
            fillPixel(&context, point.x - 2.5, point.y - 2.5, 5, 5, CalmCityStyle.water, charge * 0.85 * twinkle)
            fillPixel(&context, point.x - 1, point.y - 1.5, 2.5, 2.5, pigment, charge * twinkle)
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
            fillPixel(
                &context,
                center.x + CGFloat(cos(angle)) * radius,
                center.y + CGFloat(sin(angle)) * radius * groundSquash,
                2, 2, pigment, 0.55 + 0.4 * charge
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
        fillPixel(&context, point.x - 1, point.y - 1, 3, 3, mix(CalmCityStyle.coral, CalmCityStyle.paper, 0.25), charge)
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
        let bands = 5
        for band in 0..<bands {
            let t = (CGFloat(band) + 0.5) / CGFloat(bands) * 2 - 1
            let half = sqrt(max(0, 1 - t * t))
            let y = worldY + t * radiusY
            let left = IsoProjection.project(worldX - radiusX * half, y, 0)
            let right = IsoProjection.project(worldX + radiusX * half, y, 0)
            let steps = min(12, max(2, Int(abs(right.x - left.x) / 2)))
            let bandAlpha = alpha * (0.55 + 0.45 * Double(half))
            for step in 0...steps {
                let u = CGFloat(step) / CGFloat(steps)
                fillPixel(
                    &context,
                    left.x + (right.x - left.x) * u,
                    left.y + (right.y - left.y) * u,
                    2, 2, color, bandAlpha
                )
            }
        }
    }

    private static func drawWorldRing(
        _ context: inout GraphicsContext,
        x: CGFloat,
        y: CGFloat,
        radius: CGFloat,
        color: RGB,
        alpha: Double
    ) {
        guard alpha > 0.02, radius > 0 else { return }
        let steps = 14
        for index in 0..<steps {
            let theta = CGFloat(index) / CGFloat(steps) * .pi * 2
            let point = IsoProjection.project(x + cos(theta) * radius, y + sin(theta) * radius, 0)
            fillPixel(&context, point.x, point.y, 2, 2, color, alpha)
        }
    }

    private static func drawScreenIsoRing(
        _ context: inout GraphicsContext,
        at center: CGPoint,
        radius: CGFloat,
        dots: Int,
        color: RGB,
        alpha: Double
    ) {
        guard alpha > 0.02, radius > 0, center.x.isFinite, center.y.isFinite else { return }
        let count = min(24, max(6, dots))
        for index in 0..<count {
            let theta = CGFloat(index) / CGFloat(count) * .pi * 2
            fillPixel(
                &context,
                center.x + cos(theta) * radius,
                center.y + sin(theta) * radius * groundSquash,
                2, 2, color, alpha
            )
        }
    }

    private static func drawCone(_ context: inout GraphicsContext, _ base: CGPoint) {
        fillPixel(&context, base.x, base.y - 2, 5, 2, CalmCityStyle.coral, 0.95)
        fillPixel(&context, base.x + 1, base.y - 5, 3, 3, CalmCityStyle.coral, 0.95)
        fillPixel(&context, base.x + 2, base.y - 7, 1, 2, CalmCityStyle.marigold, 0.9)
    }

    private static func drawPixelHeart(_ context: inout GraphicsContext, _ origin: CGPoint, _ alpha: Double) {
        let pigment = CalmCityStyle.coral
        fillPixel(&context, origin.x, origin.y, 2, 2, pigment, alpha)
        fillPixel(&context, origin.x + 3, origin.y, 2, 2, pigment, alpha)
        fillPixel(&context, origin.x, origin.y + 2, 5, 2, pigment, alpha)
        fillPixel(&context, origin.x + 1, origin.y + 4, 3, 2, pigment, alpha)
        fillPixel(&context, origin.x + 2, origin.y + 6, 1, 2, pigment, alpha)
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
            size: 2.2,
            phase: seed,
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
            size: 2,
            phase: seed,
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
            size: kind == .leaf ? 2 : 1.7,
            phase: seed,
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
