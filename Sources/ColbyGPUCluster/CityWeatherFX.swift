import CoreGraphics
import SwiftUI

struct RGB: Equatable, Sendable {
    let r, g, b: Double
    static func mix(_ a: RGB, _ b: RGB, _ t: Double) -> RGB { RGB(r: a.r + (b.r - a.r) * t, g: a.g + (b.g - a.g) * t, b: a.b + (b.b - a.b) * t) }
    var color: Color { Color(red: unit(r / 255), green: unit(g / 255), blue: unit(b / 255)) }
}

struct CityPaletteFrame: Equatable, Sendable { let key: Int, sample: CityPalette.Sample }

enum CityPalette {
    struct Sample: Equatable, Sendable {
        let t: Double, skyTop, skyHorizon: RGB
        var tint: RGB { skyHorizon }
        let tintAmount, night, dayAmount, sunProgress, sunOpacity: Double
        var moonOpacity: Double { 1 - sunOpacity }
    }
    nonisolated(unsafe) static var pinnedDayFraction: Double?
    static let surfaceDaylightLift = 0.82
    static func frame(date: Date, demo: Bool, calendar: Calendar = .current) -> CityPaletteFrame {
        let key: Int
        if let pin = pinnedDayFraction {
            key = 2_000 + Int(wrap(pin, period: 1) * 10_000)
        } else if demo {
            let elapsed = date.timeIntervalSinceReferenceDate
            key = 1_000 + Int(elapsed.truncatingRemainder(dividingBy: 90) + 90) % 90
        } else {
            let clock = calendar.dateComponents([.hour, .minute], from: date)
            key = (clock.hour ?? 0) * 4 + (clock.minute ?? 0) / 15
        }
        return CityPaletteFrame(key: key, sample: sample(for: key))
    }
    static func skySample(date: Date, demo: Bool, calendar: Calendar = .current) -> Sample {
        sample(t: pinnedDayFraction ?? paletteDayFraction(date: date, demo: demo, calendar: calendar))
    }
    static func sample(for key: Int) -> Sample {
        if key >= 2_000 { return sample(t: Double(key - 2_000) / 10_000) }
        if key >= 1_000 { return sample(t: Double(key - 1_000) / 90) }
        return sample(t: Double(key) / 96)
    }
    private typealias Stop = (time: Double, colors: Int, tint: Double, night: Double)
    private static let colors: [(top: RGB, horizon: RGB)] = [
        (.init(r: 19, g: 25, b: 52), .init(r: 40, g: 54, b: 92)), (.init(r: 112, g: 132, b: 168), .init(r: 238, g: 178, b: 140)),
        (.init(r: 147, g: 184, b: 204), CalmCityStyle.paper), (.init(r: 132, g: 150, b: 176), .init(r: 238, g: 192, b: 134)),
        (.init(r: 70, g: 80, b: 124), .init(r: 214, g: 128, b: 102)), ]
    private static let stops: [Stop] = [
        (0, 0, 0.18, 1), (0.18, 0, 0.15, 0.82), (0.24, 1, 0.22, 0.50), (0.285, 2, 0.16, 0.18), (0.34, 2, 0.06, 0.03), (0.50, 2, 0, 0),
        (0.66, 2, 0.04, 0.02), (0.735, 3, 0.20, 0.10), (0.775, 4, 0.20, 0.42), (0.82, 0, 0.16, 0.78), (0.88, 0, 0.18, 1), (1, 0, 0.18, 1), ]
    static func sample(t: Double) -> Sample {
        let t = wrap(t, period: 1), i = stops.dropFirst().firstIndex { t <= $0.time } ?? stops.count - 1
        let a = stops[i - 1], b = stops[i], lower = colors[a.colors], upper = colors[b.colors]
        let f = smooth((t - a.time) / (b.time - a.time))
        // Ease the reversal at either horizon; keep the center of the track unchanged.
        let p = 1 - abs(1 - abs(2 * t - 0.5)), phase = 0.5 - abs(t - 0.5), edge = min(p, 1 - p), u = min(1, edge / 0.04)
        let shoulder = edge * u * (2 - u), sun = p < 0.5 ? shoulder : 1 - shoulder
        let horizon = RGB.mix(lower.horizon, upper.horizon, f)
        return Sample(t: t, skyTop: .mix(lower.top, upper.top, f), skyHorizon: horizon, tintAmount: a.tint + (b.tint - a.tint) * f,
                      night: a.night + (b.night - a.night) * f, dayAmount: phase > 0.25 ? sin(.pi * sun) : 0,
                      sunProgress: sun, sunOpacity: smooth(unit((phase - 0.23) / 0.04)))
    }
    static func nightify(_ c: RGB, night: Double) -> RGB {
        let dark = RGB(r: c.r * 0.17 + 10, g: c.g * 0.20 + 16, b: c.b * 0.25 + 38)
        return .mix(c, dark, pow(unit(night), 1.35) * 0.98)
    }
    static func surface(day: RGB, night: RGB, sample: Sample, nightAttenuation: Double = 1, daylightLift: Double = surfaceDaylightLift) -> RGB {
        let base = RGB.mix(.mix(night, day, daylightLift), night, sample.night)
        let tint = RGB.mix(base, sample.tint, sample.tintAmount * 0.25 * (1 - sample.night))
        return nightify(tint, night: sample.night * sample.night * 0.65 * nightAttenuation)
    }
}

enum CalmCityStyle {
    static let ground = RGB(r: 180, g: 187, b: 149), water = RGB(r: 70, g: 121, b: 152)
    static let ink = RGB(r: 40, g: 44, b: 62), road = RGB(r: 211, g: 200, b: 177)
    static let paper = RGB(r: 244, g: 236, b: 219), coral = RGB(r: 208, g: 86, b: 62)
    static let marigold = RGB(r: 228, g: 170, b: 70), spruce = RGB(r: 84, g: 140, b: 116)
    static let lavender = RGB(r: 150, g: 144, b: 176), blossom = RGB(r: 226, g: 156, b: 152)
    static let sun = RGB(r: 240, g: 196, b: 104), moon = RGB(r: 240, g: 234, b: 210)
    static let leaf = RGB(r: 116, g: 152, b: 98), leafDeep = RGB(r: 70, g: 112, b: 92)
    static let tile = RGB(r: 70, g: 84, b: 108)
    enum BuildingState: String { case allocated, free, drained, unknown }
    static func buildingState(for plot: CityPlot) -> BuildingState {
        if plot.node.status == .drain { return .drained }
        if plot.node.status == .unknown { return .unknown }
        return switch plot.mode {
        case .closed: .drained
        case .unknown: .unknown
        case .vacant: .free
        case .lit, .half: .allocated
        }
    }
    static func pavilionBase(facade: RGB) -> RGB { RGB.mix(paper, facade, 0.7) }
}

enum StatusRing {
    case amber, emerald
    var pigment: RGB { self == .amber ? CalmCityStyle.marigold : CalmCityStyle.spruce }
}

private func unit(_ x: Double) -> Double { x.isFinite ? min(1, max(0, x)) : 0 }
private func smooth(_ x: Double) -> Double { x * x * (3 - 2 * x) }
private func wrap(_ x: Double, period: Double) -> Double {
    let remainder = x.truncatingRemainder(dividingBy: period)
    return remainder < 0 ? remainder + period : remainder
}
typealias CloudShadow = (x: CGFloat, y: CGFloat, radiusX: CGFloat, radiusY: CGFloat, alpha: Double, darkness: Double)

enum AmbientKind: Equatable, Sendable { case butterfly, firefly, petal, leaf }
typealias AmbientParticle = (x: CGFloat, y: CGFloat, z: CGFloat, kind: AmbientKind, alpha: Double, sizeTexels: Int, tint: RGB)

enum CityWeatherFX {
    private typealias Ink = CalmCityStyle
    private static let grid = CityPixelGrid.native
    static let fxTexel = CityPixelGrid.texel
    private static let block = 2 * fxTexel, squash = IsoProjection.fy / IsoProjection.s
    private static let lightningWindow = 6.5
    private static func hash(_ a: Int, _ b: Int) -> Int { (((2_166_136_261 ^ a) &* 16_777_619) ^ b) &* 16_777_619 }
    private static func noise(_ a: Int, _ b: Int) -> Double {
        let h = hash(a, b)
        return Double((h == .min ? 0 : abs(h)) % 10_000) / 9_999
    }
    static func cloudDriftSpeed(wind: Double) -> Double { 0.004 + 0.016 * unit(wind) }
    static func wrappedCloudX(seed: Double, travel: Double, padding: Double) -> Double { wrap(seed + travel + padding, period: 1 + 2 * padding) - padding }
    static func celestialVisibility(tier: WeatherTier) -> Double { tier == .storm ? 0.20 : tier == .surge ? 0.55 : 1 }
    static func starTwinkle(index: Int, time: TimeInterval) -> Double {
        0.83 + 0.17 * sin(time * (0.65 + 0.6 * noise(index, 77)) + noise(index, 31) * 2 * .pi)
    }
    static func cloudShadows(time: TimeInterval, tier: WeatherTier, wind: Double, worldBounds: CGRect) -> [CloudShadow] {
        let w = Double(worldBounds.width), h = Double(worldBounds.height)
        guard tier < .surge, w > 1, h > 1, w.isFinite, h.isFinite else { return [] }
        let (count, dark, alpha) = tier == .calm ? (2, 0.22, 0.14) : (4, 0.38, 0.20)
        let speed = time * (0.35 + unit(wind) * 2.2)
        return (0..<count).map { i in
            let drift = speed * (0.6 + noise(i, 3) * 0.55), radius = 3.4 + noise(i, 4) * 4.2
            return (worldBounds.minX + wrap(noise(i, 1) * w + drift, period: w), worldBounds.minY + wrap(noise(i, 2) * h + drift * 0.32, period: h),
                    radius, radius * (0.52 + noise(i, 5) * 0.22), alpha * (0.8 + 0.2 * noise(i, 6)), dark)
        }
    }
    static func drawCloudShadows(_ shadows: [CloudShadow], in context: inout GraphicsContext, sample: CityPalette.Sample, visible: CGRect) {
        let visibility = smooth(unit(1 - sample.night / 0.30))
        for s in shadows where s.alpha * visibility > 0.02 && min(s.radiusX, s.radiusY) > 0.2 {
            let p = IsoProjection.project(s.x, s.y), span = hypot(s.radiusX, s.radiusY)
            let ry = IsoProjection.fy * span, rx = 2 * IsoProjection.s * s.radiusX * s.radiusY / span
            let slant = IsoProjection.s * (s.radiusX * s.radiusX - s.radiusY * s.radiusY) / span
            let halfWidth = rx + abs(slant) + block
            guard visible.intersects(CGRect(x: p.x - halfWidth, y: p.y - ry, width: 2 * halfWidth, height: 2 * ry + block)) else { continue }
            let rows = Int(ry / block)
            var path = Path()
            for row in -rows...rows {
                let y = CGFloat(row) * block, t = y / ry, half = rx * sqrt(max(0, 1 - t * t)), middle = p.x + t * slant
                let left = grid.snap(middle - half), right = grid.snap(middle + half)
                if right > left { path.addRect(grid.rect(left, p.y + y, right - left, block)) }
            }
            var shade = context
            shade.opacity *= s.alpha * visibility * (0.42 + 0.23 * s.darkness) * CityBayer.castGain
            shade.fill(path, with: .tiledImage(cloudDither, scale: block))
        }
    }
    static func shroudPigment(night: Double) -> RGB {
        RGB.mix(.init(r: 185, g: 201, b: 198), .init(r: 55, g: 73, b: 99), night)
    }
    // This is absolute world height, not the vertical position on screen:
    // a distant road is still buried; a lifted island is not.
    static func shroudDensity(at height: Float, rank: Int) -> Float {
        let depth = min(1, max(0, (7.2 - height) / 5.4))
        let step = (depth * 8 + Float(rank) / 16).rounded(.down) / 8
        return step * (0.87 + Float(rank & 3) * 0.025)
    }
    // Tile seams are periodic along both axes. The Bayer pattern is authored
    // into the moving banks once, rather than redrawn as thousands of paths.
    private static let shroudBank = atmosphereTile(96, 56) { x, y in
        let u = Double(x) / 96 * 2 * .pi, v = Double(y) / 56 * 2 * .pi
        let swell = 0.5 + 0.5 * cos(v + 0.7 * sin(u) + 0.54 * cos(2 * u))
        return Double(CityBayer.rank(x, y)) < 16 * swell * swell ? 0x5C5C5C5C : 0
    }
    private static let cloudDither = atmosphereTile(4, 4) { x, y in
        CityBayer.rank(x, y) < CityBayer.castCoverage ? 0xFF261110 : 0
    }
    private static func atmosphereTile(_ w: Int, _ h: Int, texel: (Int, Int) -> UInt32) -> Image {
        var bytes = Data(count: w * h * 4)
        bytes.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            let pixels = raw.bindMemory(to: UInt32.self)
            for y in 0..<h { for x in 0..<w { pixels[y * w + x] = texel(x, y).littleEndian } }
        }
        let provider = CGDataProvider(data: bytes as CFData)!
        let bitmap = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue).union(.byteOrder32Big)
        let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmap, provider: provider,
                            decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return Image(decorative: image, scale: 1).interpolation(.none)
    }
    static func drawShroud(in context: GraphicsContext, ground: Path, visible: CGRect, sample: CityPalette.Sample, time: TimeInterval) {
        var mist = context
        mist.clip(to: ground)
        let area = Path(visible)
        mist.fill(area, with: .color(shroudPigment(night: sample.night).color.opacity(0.90)))
        for (pace, height, scale) in [(3.4, -24.0, 3.0), (7.1, 30.0, 2.0)] {
            let travel = (time * pace / scale).rounded(.down) * scale
            let origin = CGPoint(x: wrap(travel, period: 96 * scale), y: height + wrap((travel / 6).rounded(.down) * scale, period: 56 * scale))
            mist.opacity = (scale == 3 ? 0.63 : 0.47) * (1 - 0.48 * sample.night)
            mist.fill(area, with: .tiledImage(shroudBank, origin: origin, scale: scale))
        }
    }
    static func drawRainScreen(context: inout GraphicsContext, size: CGSize, time: TimeInterval, intensity: Double, reduceMotion: Bool) {
        let w = Double(size.width), h = Double(size.height)
        guard intensity > 0.001, intensity.isFinite, w > 2, h > 2 else { return }
        let count = min(320, max(4, Int((intensity * (w * h) / 3_200).rounded(.down))))
        let speed = (reduceMotion ? 0 : time) * (80 + intensity * 70), span = h + 24
        var bands = Array(repeating: (path: Path(), weight: 0.0, count: 0), count: 3)
        for i in 0..<count {
            let t = wrap(speed * (0.7 + noise(i, 5) * 0.45) + noise(i, 11) * span, period: span)
            let x = wrap(noise(i, 3) * w + t * 0.42, period: w).rounded()
            let y = wrap(t - 12, period: h).rounded(), length = 5 + Int(noise(i, 7) * 4.99)
            let alpha = (0.28 + 0.4 * min(1, intensity)) * (0.65 + 0.35 * noise(i, 9))
            for step in 0..<length {
                let fade = 1 - Double(step) / Double(length + 1), band = min(2, Int((1 - fade) * 3)), offset = CGFloat(step)
                bands[band].path.addRect(CGRect(x: x + offset, y: y + 2 * offset, width: 1, height: 2))
                bands[band].weight += alpha * fade
                bands[band].count += 1
            }
        }
        let pigment = RGB.mix(Ink.water, Ink.paper, 0.42)
        for band in bands where band.count > 0 { fill(&context, band.path, pigment, band.weight / Double(band.count)) }
    }
    typealias Ripple = (center: CGPoint, radius: CGFloat, z: CGFloat, alpha: Double)
    struct PuddleInk { let surface, glints: Path }
    static func puddleRipples(time: TimeInterval, anchors: [CityRoadNetwork.Puddle], intensity: Double) -> [Ripple] {
        guard intensity > 0.001, intensity.isFinite else { return [] }
        let step = max(1, (anchors.count + 23) / 24), rings = intensity > 0.55 ? 2 : 1
        var result: [Ripple] = []
        result.reserveCapacity(min(anchors.count, 24) * rings)
        for i in stride(from: 0, to: anchors.count, by: step) {
            let a = anchors[i], seed = hash(CityScale.texels(a.center.x), CityScale.texels(a.center.y))
            for ring in 0..<rings {
                let phase = wrap(time / (0.86 + Double(ring) * 0.23) + noise(seed, ring + 2), period: 1)
                let dx = a.radius * (ring == 0 ? -0.22 : 0.22)
                result.append((CGPoint(x: a.center.x + dx, y: a.center.y - dx),
                               min(0.34, a.radius * 0.48) * (0.24 + 0.76 * phase), a.z, (1 - phase) * min(0.8, intensity)))
            }
        }
        return result
    }
    static func puddleInk(_ anchor: CityRoadNetwork.Puddle) -> PuddleInk {
        var surface = Path(), glints = Path()
        let p = anchor.projected, rx = anchor.radius * IsoProjection.s * sqrt(2)
        let step = max(fxTexel, grid.snap(rx * squash * 0.10))
        let mirror: CGFloat = CityScale.texels(anchor.center.x).isMultiple(of: 2) ? 1 : -1
        for row in -2...2 {
            let reach = grid.snap(rx * (0.81 - CGFloat(abs(row)) * 0.17)), dy = CGFloat(row) * step
            let strip = grid.rect(p.x + mirror * dy - reach, p.y + dy, 2 * reach, step)
            surface.addRect(strip)
            if row == -1 || row == 2 { glints.addRect(grid.rect(strip.minX + reach * 0.35, p.y + dy, reach, fxTexel)) }
        }
        return PuddleInk(surface: surface, glints: glints)
    }
    static func drawPuddles(_ decals: [PuddleInk], visible: [Int], in context: inout GraphicsContext, sample: CityPalette.Sample, intensity: Double) {
        var surface = Path(), glints = Path()
        for i in visible {
            surface.addPath(decals[i].surface)
            glints.addPath(decals[i].glints)
        }
        context.fill(surface, with: .color(Color(red: 0.065, green: 0.083, blue: 0.115).opacity(0.63 * intensity)))
        let sheen = Color(red: 0.44, green: 0.52, blue: 0.59)
        context.fill(glints, with: .color(sheen.opacity(0.24 * intensity * (1 - 0.55 * sample.night))))
    }
    static func drawPuddleRipples(_ ripples: [Ripple], in context: inout GraphicsContext, sample: CityPalette.Sample) {
        let pigment = RGB.mix(Ink.water, Ink.paper, 0.25 + sample.night * 0.2)
        for r in ripples {
            let alpha = r.alpha * (0.45 + 0.55 * (1 - sample.night)) * 0.7
            guard alpha > 0.02 else { continue }
            let p = IsoProjection.project(r.center.x, r.center.y, r.z)
            let rx = r.radius * IsoProjection.s * sqrt(2), columns = Int(rx * 0.72 / fxTexel)
            var wave = Path()
            for column in -columns...columns {
                let x = CGFloat(column) * fxTexel, y = rx * squash * sqrt(max(0, 1 - x * x / (rx * rx)))
                wave.addRect(grid.rect(p.x + x, p.y + y, fxTexel, fxTexel))
                if column <= 0 { wave.addRect(grid.rect(p.x + x, p.y - y, fxTexel, fxTexel)) }
            }
            fill(&context, wave, pigment, alpha)
        }
    }
    private static func boltBucket(_ time: TimeInterval) -> Int { Int(floor(time / lightningWindow)) }
    static func lightningPrefersTitan(time: TimeInterval) -> Bool { (boltBucket(time) / 4).isMultiple(of: 2) }
    static func lightningFlash(time: TimeInterval, tier: WeatherTier, reduceMotion: Bool) -> Double {
        guard tier == .storm, !reduceMotion, time.isFinite else { return 0 }
        let bucket = boltBucket(time), gate = hash(bucket, 91)
        guard gate.isMultiple(of: 4) else { return 0 }
        let delta = time - Double(bucket) * lightningWindow - (0.35 + noise(bucket, 17) * (lightningWindow - 1.1))
        guard delta >= 0, delta < 0.22 else { return 0 }
        return delta < 0.08 ? 1 : 0.45 * (1 - (delta - 0.08) / 0.14)
    }
    static func drawLightningScreen(context: inout GraphicsContext, size: CGSize, flash: Double,
                                    time: TimeInterval = 0, targets: (CGPoint?, CGPoint?) = (nil, nil)) {
        guard flash > 0.02, flash.isFinite, size.width > 2, size.height > 2 else { return }
        let wash = min(1, flash), screen = CityPixelGrid.screen
        fill(&context, Path(CGRect(origin: .zero, size: size)), Ink.paper, wash * 0.16)
        var corona = Path(), ray = Path()
        for bolt in 0..<2 {
            let target = bolt == 0 ? targets.0 : targets.1, seed = hash(boltBucket(time), bolt)
            let w = size.width, placement = noise(seed, 3)
            let x = target.map { min(w * 0.97, max(w * 0.03, $0.x + w * (placement - 0.5) * 0.20)) } ?? w * (0.12 + 0.76 * placement)
            let end = target ?? CGPoint(x: x, y: size.height * (bolt == 0 ? 0.80 : 0.66))
            var previous = CGPoint(x: x, y: 0)
            for segment in 1...9 {
                let t = CGFloat(segment) / 9, jag = (noise(seed, segment + 8) - 0.5) * 33 * (1 - t * t)
                let next = CGPoint(x: min(w, max(0, x + (end.x - x) * t + jag)), y: end.y * t)
                screen.addLine(&corona, from: previous, to: next, cells: 4)
                screen.addLine(&ray, from: previous, to: next, cells: 2)
                if segment == 3 || segment == 5 {
                    let side: CGFloat = (bolt + segment / 2).isMultiple(of: 2) ? 1 : -1
                    let fork = CGPoint(x: next.x + side * 10, y: next.y + 11)
                    screen.addLine(&corona, from: next, to: fork)
                    screen.addLine(&corona, from: fork, to: CGPoint(x: fork.x + side * 13, y: fork.y + 15))
                }
                previous = next
            }
            if let target {
                screen.addCell(&ray, at: target, cells: 4)
                screen.addCell(&corona, at: target, cells: 8)
            }
        }
        fill(&context, corona, Ink.water, wash * 0.49)
        fill(&context, ray, .mix(Ink.paper, Ink.water, 0.18), wash * 0.95)
    }
    static func ambientParticles(time: TimeInterval, tier: WeatherTier, wind: Double, wet: Bool,
                                 sample: CityPalette.Sample, anchors: [CGPoint]) -> [AmbientParticle] {
        let gust = unit(wind), butterfly = !wet && tier == .calm && sample.dayAmount > 0.45 && sample.night < 0.35
        let fireflies = !wet && (sample.night >= 0.35 || sample.dayAmount < 0.15) ? 2 : 0
        let debris = tier != .calm || gust >= 0.35, petals = debris && gust < 0.72 ? min(3, max(1, Int(ceil(gust * 2)))) : 0
        let leaves = debris ? min(5, Int(floor(gust * 4)) + (tier >= .active ? 1 : 0)) : 0, fauna = butterfly ? 1 : fireflies
        var result: [AmbientParticle] = []
        result.reserveCapacity(min(120, anchors.count * 4))
        for i in stride(from: 0, to: anchors.count, by: max(1, anchors.count / 40)) {
            let anchor = anchors[i]
            guard anchor.x.isFinite, anchor.y.isFinite else { continue }
            let seed = hash(Int((anchor.x * 10).rounded()), Int((anchor.y * 10).rounded()))
            for slot in 0..<(fauna + petals + leaves) {
                if result.count == 120 { return result }
                let kind: AmbientKind = slot < fauna ? (butterfly ? .butterfly : .firefly) : slot < fauna + petals ? .petal : .leaf
                result.append(particle(kind, seed: seed, index: i, slot: slot - (slot < fauna ? 0 : fauna),
                                       petals: petals, anchor: anchor, time: time, gust: gust))
            }
        }
        return result
    }
    private static func particle(_ kind: AmbientKind, seed: Int, index: Int, slot: Int, petals: Int,
                                 anchor: CGPoint, time: Double, gust: Double) -> AmbientParticle {
        let x = anchor.x, y = anchor.y
        if kind == .petal || kind == .leaf {
            let leaf = kind == .leaf, h = noise(seed, index * 5 + (leaf ? 8 + slot - petals : slot))
            let speed = leaf ? 1.15 + gust * 3.1 : 0.55 + gust * 1.3
            return (x - 8 + wrap(h * 8 + time * speed, period: 36), y + sin(time * 0.7 + h * 6) * (0.35 + gust),
                    1.1 + wrap(h * 3 + time * (0.25 + gust * 0.4), period: 2.4), kind, 0.78, leaf ? 2 : 1, leaf ? Ink.leaf : Ink.blossom)
        }
        let butterfly = kind == .butterfly, h = noise(seed, butterfly ? index : index * 3 + slot)
        let a = butterfly ? time * 0.8 + h * Double.pi * 2 : time * (0.45 + h * 0.35) + h * 7
        let alpha = butterfly ? 0.82 : 0.35 + 0.65 * pow(0.5 + 0.5 * sin(time * (2.1 + h) + h * 6), 2)
        let tint = butterfly ? RGB.mix(Ink.marigold, Ink.blossom, h) : RGB(r: 199, g: 246, b: 133)
        return (x + cos(a) * (butterfly ? 1.1 + h : 1 + h * 1.4), y + sin(a * 1.3) * (butterfly ? 0.8 : 0.7 + h),
                butterfly ? 1.35 + sin(a * 2) * 0.28 : 0.85 + (0.45 + 0.4 * sin(a * 2)), kind, alpha, 2, tint)
    }
    static func drawAmbientParticles(_ particles: [AmbientParticle], in context: inout GraphicsContext, sample: CityPalette.Sample) {
        let day = 1 - sample.night * 0.5
        for p in particles {
            let at = IsoProjection.project(p.x, p.y, p.z), size = CGFloat(p.sizeTexels) * fxTexel, alpha = p.alpha * day
            if p.kind == .firefly { drawFirefly(context: &context, at: at, tint: p.tint.color, alpha: p.alpha) }
            else if p.kind == .butterfly {
                let wing = size + fxTexel
                rect(&context, at.x - wing, at.y, wing, size, p.tint, alpha)
                rect(&context, at.x + fxTexel, at.y, wing, size, .mix(p.tint, Ink.paper, 0.25), alpha)
                rect(&context, at.x, at.y, fxTexel, wing, Ink.ink, alpha * 0.8)
            } else { rect(&context, at.x, at.y, size, size + fxTexel, p.tint, alpha) }
        }
    }
    static func drawFirefly(context: inout GraphicsContext, at p: CGPoint, tint: Color, alpha: Double) {
        guard alpha > 0.02 else { return }
        let core = grid.rect(p.x - block, p.y - block, 2 * block, 2 * block)
        var halo = Path(), wick = Path()
        halo.addRect(core.insetBy(dx: -block, dy: 0))
        halo.addRect(core.insetBy(dx: 0, dy: -block))
        grid.addCell(&wick, at: p, cells: 2)
        context.fill(halo, with: .color(tint.opacity(alpha * 0.22)))
        context.fill(Path(core), with: .color(tint.opacity(alpha * 0.72)))
        fill(&context, wick, Ink.paper, alpha)
    }
    static func drawDomeArcs(context: inout GraphicsContext, center: CGPoint, radius: CGFloat, time: TimeInterval) {
        guard radius > 1, radius.isFinite else { return }
        let core = RGB.mix(Ink.paper, Ink.water, 0.25), reach = min(radius, 80) / 7
        for arc in 0..<3 {
            let a = Double(arc) / 3 * Double.pi * 2 + time * 0.35
            var p = center
            for segment in 0..<7 {
                let jag = noise(arc, segment + Int(time * 4)) - 0.5
                let q = CGPoint(x: p.x + cos(a) * reach + jag * 3, y: p.y + sin(a) * reach * squash)
                var path = Path()
                CityPixelGrid.detail.addLine(&path, from: p, to: q, dash: 4, gap: 2, phase: segment * 3)
                fill(&context, path, core, 0.76 - Double(segment) * 0.08)
                p = q
            }
        }
    }
    enum ExhaustHeat: Equatable { case cool, warm, ember
        init(temperature: Double?) { let t = temperature ?? 0
            self = t >= 78 ? .ember : t >= 65 ? .warm : .cool }
    }
    static func drawChimneyExhaust(context: inout GraphicsContext, at point: CGPoint, time: TimeInterval,
                                  wind: Double, utilization: Double, temperature: Double?, watts: Double?,
                                  sample: CityPalette.Sample, reduceMotion: Bool) {
        let heat = ExhaustHeat(temperature: temperature), power = unit((watts ?? 0) / 500), drift = unit(wind)
        let cool = RGB(r: 189, g: 218, b: 228), warm = RGB(r: 242, g: 194, b: 146), ember = RGB(r: 228, g: 144, b: 104)
        let daylight = RGB.mix(heat == .cool ? cool : heat == .warm ? warm : ember, warm, power * 0.23)
        let pigment = RGB.mix(daylight, Ink.lavender, sample.night * 0.42)
        let cadence = 0.62 + 2.2 * unit(utilization)
        vapor(&context, point, time * cadence, drift, pigment, rise: 9 + 7 * power,
              alpha: 0.54 + 0.22 * power, still: reduceMotion)
        guard heat == .ember else { return }
        var sparks = Path()
        for i in 0..<4 {
            let t = reduceMotion ? (Double(i) + 1) / 6 : wrap(time * cadence + Double(i) / 4, period: 1)
            let x = point.x + sin(Double(i) + t * 8) * (2 + t) + drift * t * t * 8
            let y = point.y - (3 + t * (9 + 10 * power))
            sparks.addRect(grid.rect(x, y, fxTexel, i == 0 ? block : fxTexel))
        }
        fill(&context, sparks, Ink.marigold, 0.88)
    }
    static func drawLoadPulse(context: inout GraphicsContext, footprintCorners: [CGPoint], progress: Double) {
        let alpha = 1 - unit(progress), points = footprintCorners
        guard alpha > 0.02, points.count >= 3 else { return }
        var path = Path()
        for i in points.indices {
            let a = points[i], b = points[(i + 1) % points.count], dx = b.x - a.x, dy = b.y - a.y
            let steps = max(1, Int(ceil(max(abs(dx), abs(dy)) / block)))
            for s in 0..<steps {
                let t = CGFloat(s) / CGFloat(steps)
                path.addRect(grid.rect(a.x + t * dx, a.y + t * dy, block, block))
            }
        }
        fill(&context, path, Ink.coral, alpha * 0.9)
    }
    static func hazardBeaconOn(at p: CGPoint, time: TimeInterval, reduceMotion: Bool) -> Bool {
        reduceMotion || sin(time * 6.2 + noise(hash(Int(p.x * 4), Int(p.y * 4)), 9) * 2 * .pi) > 0
    }
    static func drawCampfireSparks(context: inout GraphicsContext, at p: CGPoint, time: TimeInterval,
                                   intensity: Double, wind: Double, stoke: Double?, reduceMotion: Bool) {
        let drift = unit(wind), smoke = RGB.mix(Ink.lavender, Ink.ink, 0.43)
        vapor(&context, p, time, drift, smoke, rise: 9, alpha: intensity * 0.55, still: reduceMotion)
        guard !reduceMotion else { return }
        for i in 0..<7 {
            let t = wrap(time * 0.84 + Double(i) / 7, period: 1), curl = sin(t * 5 - Double(i) * 1.7)
            let size = i.isMultiple(of: 3) ? block : fxTexel
            rect(&context, p.x + 1.35 * curl + drift * t * t * 5, p.y - t * (4 + Double(i % 3) * 1.4),
                 size, size, i.isMultiple(of: 2) ? Ink.marigold : Ink.coral, intensity * sin(t * .pi))
        }
        if let t = stoke {
            for i in 0..<9 {
                let dx = Double(i - 4) * (0.35 + 1.3 * t), lift = (7 + Double((i * 7) % 9)) * t - 6 * t * t
                rect(&context, p.x + dx, p.y - lift, block, block, Ink.sun, intensity * (1 - t))
            }
        }
    }
    private static func vapor(_ context: inout GraphicsContext, _ p: CGPoint, _ time: Double, _ wind: Double,
                              _ pigment: RGB, rise: CGFloat, alpha: Double, still: Bool) {
        for i in 0..<4 {
            let offset = Double(i) * 0.25, t = still ? 0.12 + offset : wrap(time * (0.35 + wind * 0.12) + offset, period: 1)
            let opacity = alpha * (1 - t) * min(1, t * 8)
            guard opacity > 0.02 else { continue }
            var path = Path()
            for step in 0..<11 {
                let u = t + Double(step - 5) * Double(fxTexel) / rise, curl = sin(u * 9 + Double(i) * 0.9)
                let x = p.x + (0.8 + u * 1.1) * curl * u + wind * rise * 0.68 * u * u
                let width = step < 3 || step > 7 ? fxTexel : block
                path.addRect(grid.rect(x - width / 2, p.y - rise * u, width, fxTexel))
            }
            fill(&context, path, pigment, opacity)
        }
    }
    static func drawIslandCrystalGlow(context: inout GraphicsContext, at p: CGPoint, load: Double,
                                      time: TimeInterval, era: CityRuntimeEra, crystalBlue: Bool) {
        let maturity = Double(era.rawValue) / 5, pulse = 0.85 + 0.15 * sin(time * 2.2)
        let glow = min(1, (0.16 + 0.62 * unit(load) + 0.24 * maturity) * pulse)
        let hue = crystalBlue ? RGB(r: 172, g: 223, b: 227) : RGB(r: 212, g: 197, b: 247)
        CityPixelGrid.wash(&context, at: p, rx: 5 + 2 * maturity, ry: 7 + 4 * maturity, color: hue.color.opacity(0.42 * glow))
    }
    static func drawArrivalDust(context: inout GraphicsContext, at p: CGPoint, progress: Double) {
        let alpha = 1 - unit(progress)
        guard alpha > 0.02 else { return }
        var path = Path()
        for i in 0..<22 {
            let angle = Double(i) * 2.399963, radius = (1.5 + progress * 7) * (0.35 + noise(i, 2) * 0.75)
            let size = i.isMultiple(of: 3) ? block : fxTexel
            path.addRect(grid.rect(p.x + cos(angle) * radius, p.y + sin(angle) * radius * squash, size, size))
        }
        fill(&context, path, .mix(Ink.road, Ink.paper, 0.4), alpha * 0.65)
    }
    static func drawEntranceFlare(context: inout GraphicsContext, at p: CGPoint, progress: Double) {
        let alpha = 1 - unit(progress), height = max(fxTexel, grid.snap(8 + unit(progress) * 18))
        guard alpha > 0.02 else { return }
        let pigment = RGB.mix(Ink.paper, Ink.marigold, 0.3)
        rect(&context, p.x, p.y - height, fxTexel, height, pigment, alpha * 0.9)
        rect(&context, p.x - fxTexel, p.y - 4 * fxTexel, 3 * fxTexel, 4 * fxTexel, pigment, alpha)
        if alpha * 0.4 > 0.02 { CityPixelGrid.wash(&context, at: p, rx: 6 + progress * 4, ry: 3, color: Ink.marigold.color.opacity(alpha * 0.4)) }
    }
    static func drawLeafBurst(context: inout GraphicsContext, at p: CGPoint, progress: Double, bloomingCherry: Bool) {
        let alpha = 1 - unit(progress), travel = unit(progress) * 16, tint = bloomingCherry ? Ink.blossom : Ink.leaf
        guard alpha > 0.02 else { return }
        for i in 0..<12 {
            let angle = Double(i) / 12 * Double.pi * 2 + 0.2, reach = travel * (0.65 + noise(i, 6) * 0.4)
            let x = p.x + cos(angle) * reach, y = p.y + sin(angle) * reach * 0.72 - progress * 4
            let lean = i.isMultiple(of: 2) ? fxTexel : -fxTexel
            rect(&context, x, y, block, block, tint, alpha)
            rect(&context, x + lean, y - fxTexel, block, fxTexel, tint, alpha * 0.85)
        }
    }
    static func drawHeartBurst(context: inout GraphicsContext, at p: CGPoint, progress: Double) {
        let alpha = 1 - unit(progress)
        guard alpha > 0.02 else { return }
        for i in 0..<3 {
            let x = p.x + CGFloat(i - 1) * (4 + progress * 6), y = p.y - (progress * 14 + CGFloat(i) * 2)
            var path = Path()
            for (dx, dy, width): (CGFloat, CGFloat, CGFloat) in [(0, 0, 2), (3, 0, 2), (0, 1, 5), (1, 2, 3), (2, 3, 1)] {
                path.addRect(grid.rect(x + dx * block, y + dy * block, width * block, block))
            }
            fill(&context, path, Ink.coral, alpha * (1 - Double(i) * 0.15))
        }
    }
    static func drawHeadlightFlash(context: inout GraphicsContext, at p: CGPoint, headingRadians: Double, progress: Double) {
        let alpha = 1 - unit(progress), reach = 6 + unit(progress) * 12
        guard alpha > 0.02 else { return }
        let dx = cos(headingRadians), dy = sin(headingRadians)
        rect(&context, p.x, p.y, block, block, Ink.paper, alpha)
        for step in 1...12 {
            let t = CGFloat(step) / 12, size = step.isMultiple(of: 3) ? block : fxTexel
            rect(&context, p.x + dx * reach * t - dy * 2 * t, p.y + dy * reach * t + dx * 2 * t, size, size, Ink.marigold, alpha * (1 - t * 0.72))
        }
    }
    static func drawHornSpark(context: inout GraphicsContext, at p: CGPoint, progress: Double) {
        let alpha = 1 - unit(progress), radius = 2 + unit(progress) * 8
        guard alpha > 0.02 else { return }
        for i in 0..<6 {
            let angle = Double(i) / 6 * Double.pi * 2, dx = cos(angle), dy = sin(angle)
            let x = p.x + dx * radius, y = p.y + dy * radius, tint = i.isMultiple(of: 2) ? Ink.sun : Ink.marigold
            rect(&context, x, y, block, block, tint, alpha)
            rect(&context, x - dx * block, y - dy * block, fxTexel, fxTexel, tint, alpha * 0.75)
        }
    }
    private static func fill(_ context: inout GraphicsContext, _ path: Path, _ color: RGB, _ alpha: Double) {
        context.fill(path, with: .color(color.color.opacity(alpha)))
    }
    private static func rect(_ context: inout GraphicsContext, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: RGB, _ alpha: Double) {
        if alpha > 0.02 { fill(&context, Path(grid.rect(x, y, w, h)), color, min(1, alpha)) }
    }
}

extension CityRenderer {
    func enqueueHazardBarricade(queue: inout CityLiveQueue, x: CGFloat, y: CGFloat, sample: CityPalette.Sample, time: TimeInterval) {
        let z = scape.groundZ(x: x, y: y), point = IsoProjection.project(x, y, z)
        let lit = CityWeatherFX.hazardBeaconOn(at: point, time: time, reduceMotion: reduceMotion)
        let half = CityVoxelProps.barricadeLength / 2, back = CityVoxelProps.barricadeDepth / 2
        let right = CityVoxelProps.barricadeConeX + 6, front = max(back, CityVoxelProps.barricadeConeY + 6)
        let bounds = CityWorldBox(x: x - CityScale.world(half), y: y - CityScale.world(back),
                                  w: CityScale.world(half + right), d: CityScale.world(back + front),
                                  z0: z, z1: z + CityScale.world(CityVoxelProps.barricadeHeight))
        let light = voxelFrame?.lighting ?? CityLighting.sample(palette: sample, storm: storm)
        let receiver = z < CityScale.plotSlabHeight ? nil : scape.plots.first {
            !$0.isCivic && CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.d).contains(CGPoint(x: x, y: y))
        }?.id
        queue.shadows.add(on: receiver) { [self] ctx in
            shadowPainter(light).drawVoxelShadow(context: &ctx, key: "prop.barricade", at: point) { CityVoxelProps.hazardBarricade(beaconOn: false) }
        }
        queue.add(box: bounds, screenBounds: bounds.projectedBounds, priority: x + y) { [self] ctx in
            drawVoxel(context: &ctx, key: lit ? "prop.barricade:lit" : "prop.barricade:dim", at: point, surfaceZ: z) {
                CityVoxelProps.hazardBarricade(beaconOn: lit)
            }
        }
    }
}

/// One projected lattice, with run-length scan conversion for large marks.
struct CityPixelGrid {
    static let texel = IsoProjection.s / CityScale.groundTexelsPerWorldUnit
    static let native = Self(pitch: texel), detail = Self(pitch: 4 * texel)
    static let effect = Self(pitch: 8 * texel), screen = Self(pitch: 1)
    let pitch: CGFloat
    func snap(_ value: CGFloat) -> CGFloat { (value / pitch).rounded() * pitch }
    func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect { CGRect(x: snap(x), y: snap(y), width: width, height: height) }
    func addCell(_ path: inout Path, at p: CGPoint, cells: Int = 1) {
        let side = CGFloat(cells) * pitch
        path.addRect(rect(p.x - side / 2, p.y - side / 2, side, side))
    }
    @discardableResult
    func addLine(_ path: inout Path, from a: CGPoint, to b: CGPoint, cells: Int = 1, dash: Int = 0, gap: Int = 0, phase: Int = 0) -> Int {
        let half = CGFloat(cells) * 0.5
        func pixel(_ x: CGFloat) -> Int { Int((x / pitch - half).rounded()) }
        let ax = pixel(a.x), ay = pixel(a.y), bx = pixel(b.x), by = pixel(b.y)
        let steep = abs(by - ay) > abs(bx - ax), start = steep ? ay : ax, end = steep ? by : bx
        let other = steep ? ax : ay, rise = (steep ? bx : by) - other
        let length = abs(end - start), step = start <= end ? 1 : -1, period = dash + gap
        let width = CGFloat(cells) * pitch, rounding = rise < 0 ? -length / 2 : length / 2
        runs(0..<(length + 1), sample: { i -> Int? in
            if dash > 0 && (i + phase) % period >= dash { return nil }
            return length == 0 ? other : other + (rise * i + rounding) / length
        }) { range, lane in
            let first = start + range.lowerBound * step, last = start + (range.upperBound - 1) * step
            let begin = min(first, last), span = CGFloat(range.count - 1 + cells) * pitch
            path.addRect(CGRect(x: CGFloat(steep ? lane : begin) * pitch, y: CGFloat(steep ? begin : lane) * pitch,
                                width: steep ? width : span, height: steep ? span : width))
        }
        return length
    }
    func addPolyline(_ path: inout Path, _ points: [CGPoint], closed: Bool = false, cells: Int = 1, dash: Int = 0, gap: Int = 0) {
        guard points.count > 1 else { return }
        var phase = 0
        for i in 0..<(points.count - (closed ? 0 : 1)) {
            phase += addLine(&path, from: points[i], to: points[(i + 1) % points.count], cells: cells, dash: dash, gap: gap, phase: phase)
        }
    }
    func addQuadratic(_ path: inout Path, from a: CGPoint, control c: CGPoint, to b: CGPoint, cells: Int = 1, chords: Int = 3) {
        var previous = a
        for i in 1...chords {
            let t = CGFloat(i) / CGFloat(chords), u = 1 - t
            let next = CGPoint(x: u * u * a.x + 2 * u * t * c.x + t * t * b.x, y: u * u * a.y + 2 * u * t * c.y + t * t * b.y)
            addLine(&path, from: previous, to: next, cells: cells)
            previous = next
        }
    }
    @inline(__always) private func runs<T: Equatable>(_ rows: Range<Int>, sample: (Int) -> T?, draw: (Range<Int>, T) -> Void) {
        var start = rows.lowerBound, value: T?
        for row in rows {
            let next = sample(row)
            guard next != value else { continue }
            if let value { draw(start..<row, value) }
            (start, value) = (row, next)
        }
        if let value { draw(start..<rows.upperBound, value) }
    }
    func addWedge(_ path: inout Path, _ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) {
        let low = Int(floor(min(a.y, b.y, c.y, d.y) / pitch)), high = Int(ceil(max(a.y, b.y, c.y, d.y) / pitch))
        runs(low..<high, sample: { row -> SIMD2<Double>? in
            let y = (CGFloat(row) + 0.5) * pitch
            var lo = CGFloat.infinity, hi = -CGFloat.infinity
            func cross(_ p: CGPoint, _ q: CGPoint) {
                guard (p.y > y) != (q.y > y) else { return }
                let x = p.x + (y - p.y) * (q.x - p.x) / (q.y - p.y)
                (lo, hi) = (min(lo, x), max(hi, x))
            }
            cross(a, b)
            cross(b, c)
            cross(c, d)
            cross(d, a)
            guard lo < hi else { return nil }
            let left = snap(lo), right = snap(hi)
            return left < right ? SIMD2(Double(left), Double(right - left)) : nil
        }) { rows, span in
            path.addRect(CGRect(x: span.x, y: CGFloat(rows.lowerBound) * pitch, width: span.y, height: CGFloat(rows.count) * pitch))
        }
    }
    func addPolygon(_ path: inout Path, _ points: [CGPoint]) {
        guard let last = points.last, points.count >= 3 else { return }
        var low = last.y, high = low
        for p in points { (low, high) = (min(low, p.y), max(high, p.y)) }
        var crossings: [CGFloat] = []
        crossings.reserveCapacity(points.count)
        for row in Int(floor(low / pitch))..<Int(ceil(high / pitch)) {
            let top = CGFloat(row) * pitch, y = top + pitch / 2
            crossings.removeAll(keepingCapacity: true)
            var p = last
            for q in points {
                if (p.y > y) != (q.y > y) { crossings.append(p.x + (y - p.y) / (q.y - p.y) * (q.x - p.x)) }
                p = q
            }
            crossings.sort()
            for i in stride(from: 0, to: crossings.count - crossings.count % 2, by: 2) {
                let left = snap(crossings[i]), right = snap(crossings[i + 1])
                if right > left { path.addRect(CGRect(x: left, y: top, width: right - left, height: pitch)) }
            }
        }
    }
    private static let circle = (0...16).map { i in
        let a = CGFloat(i % 16) * .pi / 8
        return CGPoint(x: cos(a), y: sin(a))
    }
    func addRing(_ path: inout Path, at center: CGPoint, rx: CGFloat, ry: CGFloat, phase: Int = 0) {
        func point(_ i: Int) -> CGPoint { CGPoint(x: center.x + rx * Self.circle[i].x, y: center.y + ry * Self.circle[i].y) }
        for i in 0..<16 where ((i + phase) & 3) != 3 { addLine(&path, from: point(i), to: point(i + 1)) }
    }
    func addDisc(_ path: inout Path, at center: CGPoint, rx: CGFloat, ry: CGFloat, fringe: Bool = false) {
        let x = snap(center.x), y = snap(center.y), vertical = max(pitch * 0.5, ry), rows = Int(ceil(vertical / pitch))
        for row in -rows..<rows {
            let t = (CGFloat(row) + 0.5) * pitch / vertical
            guard abs(t) <= 1 else { continue }
            let half = max(pitch * 0.5, snap(rx * sqrt(1 - t * t)))
            let left = snap(x - half), right = max(left + pitch, snap(x + half)), py = y + CGFloat(row) * pitch
            path.addRect(CGRect(x: left, y: py, width: right - left, height: pitch))
            if fringe { path.addRect(CGRect(x: row.isMultiple(of: 2) ? left - pitch : right, y: py, width: pitch, height: pitch)) }
        }
    }
    static func wash(_ context: inout GraphicsContext, at p: CGPoint, rx: CGFloat, ry: CGFloat, color: Color) {
        guard rx > 0, ry > 0 else { return }
        let grid = rx > 55 || ry > 29 ? Self(pitch: 16 * texel) : rx > 8 ? effect : detail
        for (x, y, alpha) in [(1.0, 1.0, 0.18), (0.73, 0.71, 0.31), (0.45, 0.45, 0.43)] {
            var path = Path()
            grid.addDisc(&path, at: p, rx: rx * x, ry: ry * y, fringe: x == 1)
            context.fill(path, with: .color(color.opacity(alpha)))
        }
    }
    func fillShaft(_ context: inout GraphicsContext, from start: CGPoint, to end: CGPoint, near: CGVector, far: CGVector, color: Color, bands: [Double]) {
        func corner(_ t: CGFloat, _ sign: CGFloat) -> CGPoint {
            let x = start.x + (end.x - start.x) * t, y = start.y + (end.y - start.y) * t
            return CGPoint(x: x + (near.dx + (far.dx - near.dx) * t) * sign, y: y + (near.dy + (far.dy - near.dy) * t) * sign)
        }
        for (i, alpha) in bands.enumerated() where alpha > 0 {
            let lo = CGFloat(i) / CGFloat(bands.count), hi = CGFloat(i + 1) / CGFloat(bands.count)
            var path = Path()
            addWedge(&path, corner(lo, -1), corner(lo, 1), corner(hi, 1), corner(hi, -1))
            context.fill(path, with: .color(color.opacity(alpha)))
        }
    }
}
