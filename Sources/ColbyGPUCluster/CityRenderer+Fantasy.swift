import SwiftUI

/// Crisp texel-grid FX for the Wave 8 fantasy vignettes. Every particle is a
/// whole number of ground texels (1/36 world unit) snapped to that grid, so
/// rings, motes, sparks and emotes read as pixel art at any camera zoom.
enum CityFantasyFX {
    static let texel = CityWeatherFX.fxTexel

    static func color(_ hex: UInt32) -> Color {
        Color(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
              blue: Double(hex & 0xFF) / 255)
    }

    static func snap(_ value: CGFloat) -> CGFloat { (value / texel).rounded() * texel }

    /// Adds a `size`-texel square centered on `point`, snapped to the grid.
    static func addTexel(_ path: inout Path, _ point: CGPoint, _ size: CGFloat = 1) {
        guard point.x.isFinite, point.y.isFinite else { return }
        let side = size * texel
        path.addRect(CGRect(x: snap(point.x - side / 2), y: snap(point.y - side / 2), width: side, height: side))
    }

    static func fill(_ context: inout GraphicsContext, _ path: Path, _ hex: UInt32, _ alpha: Double) {
        guard alpha > 0.02, !path.isEmpty else { return }
        context.fill(path, with: .color(color(hex).opacity(min(1, alpha))))
    }

    /// An iso ground ring of texel dots around a world point.
    static func drawWorldRing(context: inout GraphicsContext, center: CGPoint, z: CGFloat = 0, radius: CGFloat,
                              dot: CGFloat = 1, color hex: UInt32, alpha: Double, dash: Int = 0,
                              phase: CGFloat = 0) {
        guard alpha > 0.02, radius > 0.05 else { return }
        let pitch = dot * 1.35 / CityScale.groundTexelsPerWorldUnit
        let count = min(900, max(16, Int((2 * .pi * radius / pitch).rounded(.up))))
        var path = Path()
        for index in 0..<count {
            if dash > 0, (index / dash).isMultiple(of: 2) == false { continue }
            let theta = CGFloat(index) / CGFloat(count) * 2 * .pi + phase
            addTexel(&path, IsoProjection.project(center.x + cos(theta) * radius, center.y + sin(theta) * radius, z), dot)
        }
        fill(&context, path, hex, alpha)
    }

    /// A soft ground light pool: an iso ellipse matching a world circle.
    static func drawGroundPool(context: inout GraphicsContext, center: CGPoint, radius: CGFloat,
                               color hex: UInt32, alpha: Double) {
        guard alpha > 0.02 else { return }
        let c = IsoProjection.project(center.x, center.y, 0)
        let rx = radius * IsoProjection.s * sqrt(2), ry = radius * IsoProjection.fy * sqrt(2)
        var glow = context
        glow.blendMode = .screen
        for (scale, share) in [(1.0, 0.45), (0.66, 0.7), (0.36, 1.0)] as [(CGFloat, Double)] {
            let rect = CGRect(x: c.x - rx * scale, y: c.y - ry * scale, width: 2 * rx * scale, height: 2 * ry * scale)
            glow.fill(Path(ellipseIn: rect), with: .color(color(hex).opacity(alpha * share * 0.5)))
        }
    }

    /// Texel dust ring where a giant foot plants.
    static func drawStompRing(context: inout GraphicsContext, at point: CGPoint, progress: Double) {
        let p = CGFloat(min(max(progress, 0), 1))
        guard p < 1, point.x.isFinite else { return }
        let radius = 0.9 + 2.6 * p
        let rx = radius * IsoProjection.s * sqrt(2), ry = radius * IsoProjection.fy * sqrt(2)
        let count = Int(18 + 26 * p)
        var path = Path()
        for index in 0..<count where index % 5 != 4 {
            let theta = CGFloat(index) / CGFloat(count) * 2 * .pi
            addTexel(&path, CGPoint(x: point.x + cos(theta) * rx, y: point.y + sin(theta) * ry), 2)
        }
        fill(&context, path, 0xCDB99A, Double(1 - p) * 0.75)
    }

    // MARK: Emotes

    enum Glyph {
        case question, alarm, wonder

        init?(emoteKey: String) {
            switch emoteKey {
            case "emote.question": self = .question
            case "emote.alarm": self = .alarm
            case "emote.wonder": self = .wonder
            default: return nil
            }
        }

        var rows: [String] {
            switch self {
            case .question: ["###", "..#", ".##", "...", ".#."]
            case .alarm: [".#.", ".#.", ".#.", "...", ".#."]
            case .wonder: [".#.", ".#.", "#.#", ".#.", ".#."]
            }
        }

        var ink: UInt32 {
            switch self {
            case .question: 0x1F8FA8
            case .alarm: 0xD8433A
            case .wonder: 0x8A55D6
            }
        }
    }

    /// A tiny pixel speech bubble with a crisp `?` or `!` glyph. `anchor`
    /// is the tail tip above the actor's head.
    static func drawGlyphEmote(_ glyph: Glyph, context: inout GraphicsContext, at anchor: CGPoint,
                               opacity: Double, scale: CGFloat) {
        let b = texel * 1.75 * max(1, scale)
        let left = snap(anchor.x - 3.5 * b), top = snap(anchor.y - 9 * b)
        func cell(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat = 1, _ h: CGFloat = 1) -> CGRect {
            CGRect(x: left + x * b, y: top + y * b, width: w * b, height: h * b)
        }
        var outline = Path(), paper = Path(), mark = Path()
        outline.addRect(cell(1, 0, 5, 8))
        outline.addRect(cell(0, 1, 7, 6))
        outline.addRect(cell(3, 8, 1, 1))
        paper.addRect(cell(1, 1, 5, 6))
        for (row, line) in glyph.rows.enumerated() {
            for (column, char) in line.enumerated() where char == "#" {
                mark.addRect(cell(CGFloat(2 + column), CGFloat(1 + row) + 0.5))
            }
        }
        var canvas = context
        canvas.opacity *= opacity
        canvas.fill(outline, with: .color(color(0x211E30)))
        canvas.fill(paper, with: .color(color(0xFFF8E6)))
        canvas.fill(mark, with: .color(color(glyph.ink)))
    }

    // MARK: Particles

    static func drawPoof(context: inout GraphicsContext, at foot: CGPoint, progress: Double, seed: Int) {
        let p = CGFloat(min(max(progress, 0), 1))
        guard p < 1 else { return }
        var light = Path(), dark = Path()
        for index in 0..<7 {
            let a = CGFloat(index) / 7 * 2 * .pi + CGFloat(seed) * 0.7
            let spread = 0.6 + 2.4 * p
            let center = CGPoint(x: foot.x + cos(a) * spread * 1.4,
                                 y: foot.y - 2.2 - p * 2.6 + sin(a) * spread * 0.7)
            let size: CGFloat = p < 0.5 ? 3 : 2
            addTexel(&light, center, size)
            addTexel(&dark, CGPoint(x: center.x + texel, y: center.y + texel * size * 0.5), 1)
        }
        fill(&context, light, 0xD9D2E6, Double(1 - p) * 0.9)
        fill(&context, dark, 0x8E86A6, Double(1 - p) * 0.8)
    }

    static func drawSparkBurst(context: inout GraphicsContext, center: CGPoint, progress: Double) {
        let p = CGFloat(min(max(progress, 0), 1))
        guard p < 1 else { return }
        var warm = Path(), violet = Path(), dust = Path()
        for index in 0..<16 {
            let a = CGFloat(index) / 16 * 2 * .pi + 0.2
            let reach = (0.6 + CGFloat(index % 3) * 0.35) * 2.4 * p
            let height = 4 * p * (1 - p) * (1.2 + CGFloat(index % 4) * 0.3)
            let point = IsoProjection.project(center.x + cos(a) * reach, center.y + sin(a) * reach, height)
            if index % 3 == 0 { addTexel(&violet, point, index % 4 == 0 ? 2 : 1) } else { addTexel(&warm, point, index % 4 == 0 ? 2 : 1) }
        }
        for index in 0..<12 {
            let a = CGFloat(index) / 12 * 2 * .pi
            let r = 0.9 + 1.7 * p
            addTexel(&dust, IsoProjection.project(center.x + cos(a) * r, center.y + sin(a) * r, 0.15 + 0.4 * p), 3)
        }
        fill(&context, dust, 0xB9A487, Double(1 - p) * 0.6)
        fill(&context, warm, 0xFFD27A, Double(1 - p))
        fill(&context, violet, 0xC59BFF, Double(1 - p))
        drawWorldRing(context: &context, center: center, radius: 0.5 + 3.1 * p, dot: 2, color: 0xFFE3A0,
                      alpha: Double(1 - p) * 0.9)
        drawWorldRing(context: &context, center: center, radius: 0.3 + 2.2 * p, dot: 1, color: 0xB27BFF,
                      alpha: Double(1 - p) * 0.85)
    }

    /// A falling meteor's tapering texel trail from `head` back to `tail`.
    static func drawMeteorTrail(context: inout GraphicsContext, head: CGPoint, tail: CGPoint) {
        let dx = tail.x - head.x, dy = tail.y - head.y
        let length = hypot(dx, dy)
        guard length > 0.5 else { return }
        let steps = Int(length / texel)
        var hot = Path(), warm = Path(), ember = Path()
        for index in 0..<steps {
            let u = CGFloat(index) / CGFloat(steps)
            let point = CGPoint(x: head.x + dx * u, y: head.y + dy * u)
            let size: CGFloat = u < 0.18 ? 3 : u < 0.5 ? 2 : 1
            if u > 0.6, index % 2 == 1 { continue }
            if u < 0.2 { addTexel(&hot, point, size) } else if u < 0.55 { addTexel(&warm, point, size) } else { addTexel(&ember, point, size) }
        }
        fill(&context, ember, 0xD0503A, 0.75)
        fill(&context, warm, 0xFF9F4A, 0.95)
        fill(&context, hot, 0xFFF1C2, 1)
    }

    /// Small blocky runes (3x3 texel glyphs).
    static func drawRune(context: inout GraphicsContext, at point: CGPoint, variant: Int, hex: UInt32, alpha: Double) {
        let shapes: [[(Int, Int)]] = [
            [(0, 0), (1, 0), (2, 0), (1, 1), (1, 2)],
            [(0, 0), (0, 1), (0, 2), (1, 1), (2, 2)],
            [(1, 0), (0, 1), (2, 1), (1, 2)],
            [(0, 0), (2, 0), (1, 1), (0, 2), (2, 2)],
        ]
        var path = Path()
        for (x, y) in shapes[variant % shapes.count] {
            addTexel(&path, CGPoint(x: point.x + CGFloat(x - 1) * texel, y: point.y + CGFloat(y - 1) * texel))
        }
        fill(&context, path, hex, alpha)
    }

    /// Cthulhu's dark-emerald whirlpool on the water surface: a deep disc,
    /// three foam spiral arms, popping bubbles and a dashed foam rim.
    static func drawWhirlpool(context: inout GraphicsContext, center: CGPoint, z: CGFloat, radius: CGFloat,
                              time: Double, strength: Double) {
        guard strength > 0.02, radius > 0.2 else { return }
        let c = IsoProjection.project(center.x, center.y, z)
        let rx = radius * IsoProjection.s * sqrt(2), ry = radius * IsoProjection.fy * sqrt(2)
        for (scale, hex, alpha) in [(1.0, 0x0E3B2E, 0.5), (0.62, 0x0A2C22, 0.62), (0.3, 0x041510, 0.8)]
            as [(CGFloat, UInt32, Double)] {
            let rect = CGRect(x: c.x - rx * scale, y: c.y - ry * scale, width: 2 * rx * scale, height: 2 * ry * scale)
            context.fill(Path(ellipseIn: rect), with: .color(color(hex).opacity(alpha * strength)))
        }
        var foam = Path(), emerald = Path(), bubbles = Path()
        let steps = max(16, Int(radius * 9))
        for arm in 0..<3 {
            for k in 0..<steps {
                let u = CGFloat(k) / CGFloat(steps)
                let r = radius * (0.14 + 0.84 * u)
                let theta = CGFloat(arm) * 2 * .pi / 3 + u * 3.8 - CGFloat(time * 0.9)
                let point = IsoProjection.project(center.x + cos(theta) * r, center.y + sin(theta) * r, z)
                if k % 3 == 0 { addTexel(&emerald, point, 2) } else if k % 3 == 1 { addTexel(&foam, point, u > 0.55 ? 2 : 1) }
            }
        }
        for k in 0..<12 {
            let u = CGFloat((time * 0.55 + Double(k) * 0.29).truncatingRemainder(dividingBy: 1))
            let a = CGFloat(k) * 2.39 + CGFloat(time * 0.2)
            let r = radius * (0.25 + 0.7 * CGFloat((k * 7) % 10) / 10)
            let base = IsoProjection.project(center.x + cos(a) * r, center.y + sin(a) * r, z)
            let pop = 1 + 2 * u
            addTexel(&bubbles, CGPoint(x: base.x - pop * texel, y: base.y))
            addTexel(&bubbles, CGPoint(x: base.x + pop * texel, y: base.y))
            addTexel(&bubbles, CGPoint(x: base.x, y: base.y - pop * texel * 0.6))
        }
        fill(&context, emerald, 0x2FB487, 0.75 * strength)
        fill(&context, foam, 0xCFFFEF, 0.85 * strength)
        fill(&context, bubbles, 0x9FFFE0, 0.7 * strength)
        drawWorldRing(context: &context, center: center, z: z, radius: radius, dot: 2, color: 0xBFF7E4,
                      alpha: 0.7 * strength, dash: 3, phase: CGFloat(time * 0.3))
        drawWorldRing(context: &context, center: center, z: z, radius: radius * 1.12, dot: 1, color: 0x7FE8C4,
                      alpha: 0.45 * strength, dash: 2, phase: -CGFloat(time * 0.2))
    }

    /// The Yellow Sign: a crooked 9x9 pixel sigil with a dark keyline,
    /// centered on `center` in screen space.
    static func drawYellowSign(context: inout GraphicsContext, center: CGPoint, alpha: Double, scale: CGFloat) {
        let rows = [
            "..###....",
            ".#...#.#.",
            ".#..##..#",
            "..##.#..#",
            ".....#.#.",
            ".###.#...",
            "#...#.##.",
            "#..#....#",
            ".##......",
        ]
        let b = texel * max(1, scale)
        let left = snap(center.x - 4.5 * b), top = snap(center.y - 4.5 * b)
        var ink = Path(), keyline = Path()
        for (row, line) in rows.enumerated() {
            for (column, char) in line.enumerated() where char == "#" {
                let rect = CGRect(x: left + CGFloat(column) * b, y: top + CGFloat(row) * b, width: b, height: b)
                ink.addRect(rect)
                keyline.addRect(rect.insetBy(dx: -b * 0.5, dy: -b * 0.5))
            }
        }
        fill(&context, keyline, 0x2A1A06, 0.75 * alpha)
        fill(&context, ink, 0xF6CF4A, alpha)
    }

    /// A clean pixel shooting star in screen space (backdrop).
    static func drawShootingStar(context: inout GraphicsContext, star: CityFantasyFrame.ShootingStar,
                                 size: CGSize, pixel: CGFloat, alpha: Double) {
        let p = CGFloat(star.progress)
        let start = CGPoint(x: star.start.x * size.width, y: star.start.y * size.height)
        let end = CGPoint(x: star.end.x * size.width, y: star.end.y * size.height)
        let head = CGPoint(x: start.x + (end.x - start.x) * p, y: start.y + (end.y - start.y) * p)
        let trail = min(p, 0.55)
        let tail = CGPoint(x: head.x - (end.x - start.x) * trail, y: head.y - (end.y - start.y) * trail)
        let fade = Double(min(1, (1 - p) * 4)) * alpha
        let dx = head.x - tail.x, dy = head.y - tail.y
        let steps = max(1, Int(hypot(dx, dy) / pixel))
        var bright = Path(), dim = Path()
        for index in 0...steps {
            let u = CGFloat(index) / CGFloat(steps)
            let x = ((tail.x + dx * u) / pixel).rounded() * pixel, y = ((tail.y + dy * u) / pixel).rounded() * pixel
            let rect = CGRect(x: x, y: y, width: pixel, height: pixel)
            if u > 0.7 { bright.addRect(rect) } else if index % (u > 0.35 ? 1 : 2) == 0 { dim.addRect(rect) }
        }
        let hx = (head.x / pixel).rounded() * pixel, hy = (head.y / pixel).rounded() * pixel
        bright.addRect(CGRect(x: hx - pixel, y: hy, width: 3 * pixel, height: pixel))
        bright.addRect(CGRect(x: hx, y: hy - pixel, width: pixel, height: 3 * pixel))
        context.fill(dim, with: .color(color(0xA9C8FF).opacity(fade * 0.55)))
        context.fill(bright, with: .color(color(0xFFFCEB).opacity(fade)))
    }
}

extension CityRenderer {
    func gatherFantasyLights(into field: CityVoxelFrame, frame f: CityFantasyFrame, visible: CGRect) {
        func seen(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat = 0) -> Bool {
            visible.insetBy(dx: -30, dy: -30).contains(IsoProjection.project(x, y, z))
        }
        func at(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat) -> SIMD3<Float> { SIMD3(Float(x), Float(y), Float(z)) }
        if let visit = f.alien, seen(visit.landing.center.x, visit.landing.center.y) {
            for scout in visit.scouts where scout.opacity > 0.3 {
                field.emit(at(scout.x, scout.y, scout.z + 0.55), 0x9CFFB8, 0.9, Float(0.45 * scout.opacity))
            }
        }
        if let meteor = f.meteor, seen(meteor.site.x, meteor.site.y) {
            let site = meteor.site
            if let fall = meteor.fall {
                let point = meteorPosition(site: site, fall: fall)
                field.emit(at(point.x, point.y, point.z), 0xFFB15C, 5, 1.5)
            }
            if let impact = meteor.impact {
                field.emit(at(site.x, site.y, 0.8), 0xFFD27A, 2 + 5 * Float(1 - impact), Float(1.8 * (1 - impact)))
            }
            if meteor.crater > 0 {
                field.emit(at(site.x, site.y, 0.5), 0xB27BFF, 3.4, Float((0.35 + 0.9 * meteor.heat) * meteor.crater))
                field.emit(at(site.x + 0.3, site.y - 0.2, 0.6), 0x6FF0FF, 1.8, Float(0.6 * meteor.heat * meteor.crater))
            }
        }
        if let fairy = f.fairy, fairy.glow > 0.05, seen(fairy.center.x, fairy.center.y) {
            field.emit(at(fairy.center.x, fairy.center.y, 0.4), 0x6FF5C8, 2.4, Float(0.85 * fairy.glow))
        }
        if let cthulhu = f.cthulhu, seen(cthulhu.site.x, cthulhu.site.y, 4) {
            let s = cthulhu.site, surface = CityWaterline.surfaceZ
            let risen = cthulhu.stage == .risen
            field.emit(at(s.x, s.y, surface + 0.4), 0x2FE0A0, Float(risen ? 6 : 4), Float(risen ? 1.1 : 0.7))
            let eyes = Float(risen ? CityVoxelEldritch.cthulhuHeight * 0.72 : 0.9)
            field.emit(SIMD3(Float(s.x + 0.9), Float(s.y + 0.9), Float(surface) + eyes), 0x9FFFE0,
                       Float(risen ? 4.5 : 2.4), Float(risen ? 1.4 : 0.9))
        }
        if let king = f.yellowKing, seen(king.x, king.y) {
            field.emit(at(king.x, king.y, 0.4), 0xFFB63A, 3.2, Float(0.95 * king.intensity))
            // Fixed height (not the bob) so lit sprites near him stay cached.
            field.emit(at(king.x, king.y, 0.34 + CityVoxelEldritch.yellowKingHeight), 0xF3DC8A, 1.4,
                       Float(0.6 * king.intensity))
        }
        if f.golem.ward > 0, seen(f.golem.center.x, f.golem.center.y) {
            field.emit(at(f.golem.center.x, f.golem.center.y, 1), 0x63E5A0, Float(f.golem.radius + 2), Float(0.8 * f.golem.ward))
        }
    }

    /// The meteor's world position while falling: a long diagonal from the
    /// north-west sky down onto the crater site.
    nonisolated static func meteorPosition(site: CGPoint, fall: Double) -> (x: CGFloat, y: CGFloat, z: CGFloat) {
        let u = CGFloat(pow(min(max(fall, 0), 1), 1.35))
        return (site.x - 14 * (1 - u), site.y - 9 * (1 - u), 42 * (1 - u))
    }

    private func meteorPosition(site: CGPoint, fall: Double) -> (x: CGFloat, y: CGFloat, z: CGFloat) {
        Self.meteorPosition(site: site, fall: fall)
    }

    func enqueueFantasy(
        queue: inout CityLiveQueue, context: inout GraphicsContext, caster: CityRenderer,
        frame state: CityFrameState, plan: CityRenderPlan, date: Date, sample: CityPalette.Sample,
        golemPose: CityIsometricTitanGeometry, golemOffset: CGSize, titanWake: Double,
        titanWinking: Bool, titanVisible: Bool
    ) {
        let f = state.fantasy
        guard voxelFrame != nil else { return }
        let time = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        let visible = plan.visibleRect.insetBy(dx: -24, dy: -24)
        func seen(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat = 0) -> Bool {
            visible.contains(IsoProjection.project(x, y, z))
        }

        // Woodland fairy ring: always present, glowing after dusk.
        if let fairy = f.fairy, seen(fairy.center.x, fairy.center.y) {
            let c = fairy.center
            let glow = Int((fairy.glow * 3).rounded())
            let origin = IsoProjection.project(c.x, c.y, 0)
            CityFantasyFX.drawGroundPool(context: &context, center: c, radius: 1.7, color: 0x6FF5C8,
                                         alpha: 0.5 * fairy.glow)
            caster.drawVoxel(context: &context, key: CityVoxelFantasy.fairyKey(glow: glow), at: origin) {
                CityVoxelFantasy.fairyRing(glow: glow)
            }
            queue.enqueue(CitySceneEntity(
                id: "fantasy-fairy", layer: .world, anchor: CityWorldAnchor(x: c.x, y: c.y, z: 0),
                sortKey: IsoProjection.sortKey(x: c.x, y: c.y),
                box: .around(x: c.x, y: c.y, radius: CityFantasySites.fairyHalf, z0: 0, z1: 0.3),
                hitTarget: .fantasy(.fairyRing), minimumHitRadius: 6
            )) { [self] ctx in
                var context = ctx
                drawVoxel(context: &context, key: CityVoxelFantasy.fairyKey(glow: glow), at: origin) {
                    CityVoxelFantasy.fairyRing(glow: glow)
                }
                guard fairy.glow > 0.05 else { return }
                for index in 0..<7 {
                    let a = Double(index) / 7 * 2 * .pi + time * 0.21
                    let r = 0.4 + 0.5 * (0.5 + 0.5 * sin(time * 0.6 + Double(index) * 1.7))
                    let z = 0.35 + 0.45 * (0.5 + 0.5 * sin(time * 1.3 + Double(index)))
                    let point = IsoProjection.project(c.x + CGFloat(cos(a) * r), c.y + CGFloat(sin(a) * r), CGFloat(z))
                    let twinkle = 0.55 + 0.45 * sin(time * 3.1 + Double(index) * 2.3)
                    CityWeatherFX.drawFirefly(context: &context, at: point,
                                              tint: CityFantasyFX.color(index % 2 == 0 ? 0xB8FF9A : 0x7FF6FF),
                                              alpha: fairy.glow * twinkle)
                }
            }
        }

        // Meteor strike and crystal crater.
        if let meteor = f.meteor, seen(meteor.site.x, meteor.site.y) {
            let site = meteor.site
            if let fall = meteor.fall {
                let p = meteorPosition(site: site, fall: fall)
                let tailWorld = meteorPosition(site: site, fall: max(0, fall - (meteor.grand ? 0.3 : 0.22)))
                let headPoint = IsoProjection.project(p.x, p.y, p.z)
                queue.enqueue(CitySceneEntity(
                    id: "fantasy-meteor", layer: .aerial, anchor: CityWorldAnchor(x: p.x, y: p.y, z: p.z),
                    sortKey: IsoProjection.sortKey(x: p.x, y: p.y),
                    projectedVisualBounds: CGRect(x: headPoint.x - 10, y: headPoint.y - 10, width: 20, height: 20),
                    hitTarget: .fantasy(.meteor), minimumHitRadius: 8
                )) { [self] ctx in
                    var context = ctx
                    let tail = IsoProjection.project(tailWorld.x, tailWorld.y, tailWorld.z)
                    CityFantasyFX.drawMeteorTrail(context: &context, head: headPoint, tail: tail)
                    if meteor.grand {
                        // A multi-GPU or own launch: a second, wider ember trail.
                        CityFantasyFX.drawMeteorTrail(context: &context,
                                                      head: CGPoint(x: headPoint.x + 3, y: headPoint.y - 2),
                                                      tail: CGPoint(x: tail.x + 6, y: tail.y - 4))
                    }
                    drawVoxel(context: &context, key: CityVoxelFantasy.meteorKey, at: headPoint,
                              angle: Int(time * 6) & 15, surfaceZ: p.z, scale: meteor.grand ? 2.25 : 1.5,
                              build: CityVoxelFantasy.meteor)
                }
            }
            if meteor.crater > 0.01 {
                let heat = min(3, Int((meteor.heat * 3).rounded()))
                let origin = IsoProjection.project(site.x, site.y, 0)
                CityFantasyFX.drawGroundPool(context: &context, center: site, radius: 2.4, color: 0x9A6BE0,
                                             alpha: (0.25 + 0.5 * meteor.heat) * meteor.crater)
                var ground = context
                ground.opacity *= meteor.crater
                caster.drawVoxel(context: &ground, key: CityVoxelFantasy.craterKey(heat: heat), at: origin) {
                    CityVoxelFantasy.crater(heat: heat)
                }
                queue.enqueue(CitySceneEntity(
                    id: "fantasy-crater", layer: .world, anchor: CityWorldAnchor(x: site.x, y: site.y, z: 0),
                    sortKey: IsoProjection.sortKey(x: site.x, y: site.y),
                    box: .around(x: site.x, y: site.y, radius: 1.5, z0: 0, z1: 0.6),
                    hitTarget: .fantasy(.meteor), minimumHitRadius: 6
                )) { [self] ctx in
                    var context = ctx
                    context.opacity *= meteor.crater
                    drawVoxel(context: &context, key: CityVoxelFantasy.craterKey(heat: heat), at: origin) {
                        CityVoxelFantasy.crater(heat: heat)
                    }
                    // Rising texel wisps over the shards while it smokes.
                    var violet = Path(), cyan = Path(), smoke = Path()
                    let vents: [(CGFloat, CGFloat, CGFloat)] = [(-4, -4, 18), (6, -10, 13), (-12, 6, 11), (10, 8, 9)]
                    for (index, vent) in vents.enumerated() {
                        for k in 0..<4 {
                            let u = CGFloat((time * 0.32 + Double(k) / 4 + Double(index) * 0.23)
                                .truncatingRemainder(dividingBy: 1))
                            let sway = sin(CGFloat(time) * 1.4 + CGFloat(k + index)) * 0.12 * u
                            let x = site.x + vent.0 / 36 + sway, y = site.y + vent.1 / 36
                            let point = IsoProjection.project(x, y, vent.2 / 36 + u * 1.7)
                            if index.isMultiple(of: 2) {
                                CityFantasyFX.addTexel(&violet, point, u < 0.3 ? 2 : 1)
                            } else {
                                CityFantasyFX.addTexel(&cyan, point, u < 0.3 ? 2 : 1)
                            }
                        }
                    }
                    for k in 0..<5 {
                        let u = CGFloat((time * 0.18 + Double(k) / 5).truncatingRemainder(dividingBy: 1))
                        let point = IsoProjection.project(site.x - 0.1 + sin(CGFloat(k) * 2.1) * 0.35, site.y,
                                                          0.4 + u * 2.6)
                        CityFantasyFX.addTexel(&smoke, point, 2 + (u * 2).rounded())
                    }
                    let wisp = meteor.heat * 0.95
                    CityFantasyFX.fill(&context, smoke, 0x8E83A8, 0.34 * meteor.heat)
                    CityFantasyFX.fill(&context, violet, 0xC59BFF, wisp)
                    CityFantasyFX.fill(&context, cyan, 0x7FF6FF, wisp)
                }
            }
            if let impact = meteor.impact {
                queue.enqueue(CitySceneEntity(
                    id: "fantasy-impact", layer: .aerial, anchor: CityWorldAnchor(x: site.x, y: site.y, z: 0),
                    sortKey: IsoProjection.sortKey(x: site.x, y: site.y)
                )) { ctx in
                    var context = ctx
                    CityFantasyFX.drawSparkBurst(context: &context, center: site, progress: impact)
                    if meteor.grand {
                        CityFantasyFX.drawWorldRing(context: &context, center: site, radius: 1 + 5 * CGFloat(impact),
                                                    dot: 2, color: 0xFFC46A, alpha: (1 - impact) * 0.8, dash: 2)
                    }
                }
            }
        }

        // Alien scout party under the hovering saucer.
        if let visit = f.alien {
            let c = visit.landing.center
            if visit.beam > 0.02, seen(c.x, c.y) {
                CityFantasyFX.drawGroundPool(context: &context, center: c, radius: 1.7, color: 0x59E8F6,
                                             alpha: 0.3 * visit.beam)
                CityFantasyFX.drawWorldRing(context: &context, center: c, radius: 1.45, dot: 2, color: 0x7FF6FF,
                                            alpha: 0.85 * visit.beam, dash: 3, phase: CGFloat(time * 0.6))
                CityFantasyFX.drawWorldRing(context: &context, center: c, radius: 0.95, dot: 1, color: 0x59E8F6,
                                            alpha: 0.7 * visit.beam)
                let altitude = visit.ufo.altitude - 0.9
                queue.enqueue(CitySceneEntity(
                    id: "fantasy-beam", layer: .world, anchor: CityWorldAnchor(x: c.x, y: c.y, z: 0),
                    sortKey: IsoProjection.sortKey(x: c.x, y: c.y) + 0.05,
                    box: .around(x: c.x, y: c.y, radius: 1.5, z0: 0, z1: altitude)
                )) { ctx in
                    var context = ctx
                    context.blendMode = .screen
                    for k in 0..<4 {
                        let u = CGFloat((time * 0.45 + Double(k) / 4).truncatingRemainder(dividingBy: 1))
                        let z = altitude * (1 - u)
                        let radius = 0.45 + 1.0 * u
                        CityFantasyFX.drawWorldRing(context: &context, center: c, z: z, radius: radius, dot: 1,
                                                    color: 0x9FFBFF, alpha: 0.75 * visit.beam * Double(0.4 + 0.6 * u))
                    }
                    var motes = Path()
                    for k in 0..<14 {
                        let u = CGFloat((time * 0.3 + Double(k) * 0.137).truncatingRemainder(dividingBy: 1))
                        let a = CGFloat(k) * 2.39
                        let r = (0.25 + 0.9 * CGFloat(k % 5) / 5) * (0.5 + 0.5 * (1 - u))
                        CityFantasyFX.addTexel(&motes, IsoProjection.project(c.x + cos(a) * r, c.y + sin(a) * r,
                                                                             altitude * u))
                    }
                    CityFantasyFX.fill(&context, motes, 0xD8FFFF, 0.9 * visit.beam)
                }
            }
            for (index, scout) in visit.scouts.enumerated() where scout.opacity > 0.02 && seen(scout.x, scout.y) {
                let beat = Int((scout.phase * 4).rounded(.down)) & 3
                let scanning = scout.emote != nil
                let key = CityVoxelFantasy.scoutKey(beat: beat, walking: scout.walking, scanning: scanning)
                let angle = CityVoxelStack.angleStep(heading: scout.heading)
                let build = { CityVoxelFantasy.scout(beat: beat, walking: scout.walking, scanning: scanning) }
                var shade = context
                shade.opacity *= scout.opacity
                caster.drawVoxelShadow(context: &shade, key: key, at: IsoProjection.project(scout.x, scout.y, 0),
                                       angle: angle, elevation: CityScale.texels(scout.z), build: build)
                let target = visit.landing.target
                queue.enqueue(CitySceneEntity(
                    id: "fantasy-scout-\(index)", layer: .world,
                    anchor: CityWorldAnchor(x: scout.x, y: scout.y, z: scout.z),
                    sortKey: IsoProjection.sortKey(x: scout.x, y: scout.y),
                    box: .around(x: scout.x, y: scout.y, radius: 0.2, z0: scout.z,
                                 z1: scout.z + CityScale.world(CityFantasyDirector.scoutTexels)),
                    hitTarget: .fantasy(.alien), minimumHitRadius: 6
                )) { [self] ctx in
                    var context = ctx
                    context.opacity *= scout.opacity
                    let foot = IsoProjection.project(scout.x, scout.y, scout.z)
                    drawVoxel(context: &context, key: key, at: foot, angle: angle, surfaceZ: scout.z, build: build)
                    if scanning, index == 0 {
                        // Scanner sweep: a pulsing dotted cyan line to the subject.
                        let from = IsoProjection.project(scout.x + cos(scout.heading) * 0.15,
                                                         scout.y + sin(scout.heading) * 0.15, 0.28)
                        let to = IsoProjection.project(target.x, target.y, 0.2)
                        let steps = max(2, Int(hypot(to.x - from.x, to.y - from.y) / (CityFantasyFX.texel * 2)))
                        var dots = Path()
                        let pulse = Int(time * 8)
                        for i in 0...steps where (i + pulse) % 3 != 0 {
                            let u = CGFloat(i) / CGFloat(steps)
                            CityFantasyFX.addTexel(&dots, CGPoint(x: from.x + (to.x - from.x) * u,
                                                                  y: from.y + (to.y - from.y) * u))
                        }
                        CityFantasyFX.fill(&context, dots, 0x7FF6FF, 0.9)
                        CityFantasyFX.drawWorldRing(context: &context, center: target, z: 0.05, radius: 0.32, dot: 1,
                                                    color: 0x7FF6FF, alpha: 0.85)
                    }
                    if scout.emote != nil {
                        drawEmoteBubble(key: "emote.question", context: &context, at: foot,
                                        aboveWorldHeight: CityScale.world(CityFantasyDirector.scoutTexels),
                                        date: date, sample: sample, phaseSeed: Double(index))
                    }
                }
            }
        }

        // Shamblers.
        for (index, zombie) in f.zombies.enumerated() where seen(zombie.actor.x, zombie.actor.y) {
            let actor = zombie.actor
            let beat = Int((actor.phase * 4).rounded(.down)) & 3
            let key = CityVoxelFantasy.zombieKey(beat: beat, variant: index)
            let angle = CityVoxelStack.angleStep(heading: actor.heading)
            let build = { CityVoxelFantasy.zombie(beat: beat, variant: index) }
            let fade = actor.opacity * (zombie.poof.map { max(0, 1 - $0 * 1.8) } ?? 1)
            let foot = IsoProjection.project(actor.x, actor.y, 0)
            if fade > 0.02 {
                var shade = context
                shade.opacity *= fade
                caster.drawVoxelShadow(context: &shade, key: key, at: foot, angle: angle, build: build)
            }
            queue.enqueue(CitySceneEntity(
                id: "fantasy-zombie-\(index)", layer: .world, anchor: CityWorldAnchor(x: actor.x, y: actor.y, z: 0),
                sortKey: IsoProjection.sortKey(x: actor.x, y: actor.y),
                box: .around(x: actor.x, y: actor.y, radius: 0.22, z0: 0, z1: CityScale.humanHeight),
                hitTarget: fade > 0.3 ? .fantasy(.zombie) : nil, minimumHitRadius: 6
            )) { [self] ctx in
                var context = ctx
                if fade > 0.02 {
                    var body = context
                    body.opacity *= fade
                    drawVoxel(context: &body, key: key, at: foot, angle: angle, build: build)
                }
                if let poof = zombie.poof {
                    CityFantasyFX.drawPoof(context: &context, at: foot, progress: poof, seed: index)
                }
            }
        }

        enqueueEldritch(queue: &queue, context: &context, caster: caster, frame: f, seen: seen)

        // Moss Golem: drifting runes, shoulder birds, or a storm ward.
        if titanVisible {
            let anchor = IsoProjection.project(golemPose.worldFootprintBounds.midX + golemOffset.width,
                                               golemPose.worldFootprintBounds.midY + golemOffset.height, 0)
            let near = golemPose.nearSortKey + golemOffset.width + golemOffset.height
            if f.golem.ward > 0 {
                let c = f.golem.center, r = f.golem.radius
                let pulse = reduceMotion ? 0 : CGFloat(sin(time * 1.6)) * 0.18
                CityFantasyFX.drawGroundPool(context: &context, center: c, radius: r + 1.2, color: 0x63E5A0,
                                             alpha: 0.32 * f.golem.ward)
                CityFantasyFX.drawWorldRing(context: &context, center: c, radius: r + pulse, dot: 2, color: 0x63E5A0,
                                            alpha: 0.9 * f.golem.ward)
                CityFantasyFX.drawWorldRing(context: &context, center: c, radius: r * 0.86 - pulse, dot: 2,
                                            color: 0xB27BFF, alpha: 0.85 * f.golem.ward, dash: 4,
                                            phase: CGFloat(time * 0.12))
                CityFantasyFX.drawWorldRing(context: &context, center: c, radius: r * 1.1, dot: 1, color: 0x9CFFD0,
                                            alpha: 0.6 * f.golem.ward, dash: 2, phase: -CGFloat(time * 0.08))
                // Rune stones stand at the ward's cardinal points.
                for k in 0..<8 {
                    let a = CGFloat(k) / 8 * 2 * .pi + CGFloat(time * 0.12)
                    let point = IsoProjection.project(c.x + cos(a) * r * 0.93, c.y + sin(a) * r * 0.93, 0.35)
                    CityFantasyFX.drawRune(context: &context, at: point, variant: k,
                                           hex: k.isMultiple(of: 2) ? 0xB8FFD8 : 0xD9B8FF, alpha: f.golem.ward)
                }
            }
            if f.golem.runes > 0 || f.golem.birds > 0 {
                let perches = CityVoxelTitan.shoulderPerches(at: anchor, wake: titanWake, winking: titanWinking)
                queue.enqueue(CitySceneEntity(
                    id: "fantasy-golem", layer: .aerial,
                    anchor: CityWorldAnchor(x: golemPose.worldFootprintBounds.midX + golemOffset.width,
                                            y: golemPose.worldFootprintBounds.midY + golemOffset.height, z: 0),
                    sortKey: near + 0.5
                )) { [self] ctx in
                    var context = ctx
                    for (index, perch) in perches.prefix(f.golem.birds).enumerated() {
                        let beat = Int(time * 1.3 + Double(index) * 1.7) % 5 == 0 ? 1 : 0
                        drawVoxel(context: &context, key: CityVoxelFantasy.birdKey(beat: beat), at: perch,
                                  angle: index == 0 ? 3 : 13, nearbyLights: false) { CityVoxelFantasy.bird(beat: beat) }
                    }
                    guard f.golem.runes > 0 else { return }
                    for k in 0..<7 {
                        let u = CGFloat((time * 0.07 + Double(k) / 7).truncatingRemainder(dividingBy: 1))
                        let spread = CGFloat(k % 2 == 0 ? -1 : 1) * (8 + CGFloat((k * 37) % 23))
                        let point = CGPoint(x: anchor.x + spread + sin(u * 6 + CGFloat(k)) * 1.6,
                                            y: anchor.y - 12 - u * 44)
                        CityFantasyFX.drawRune(context: &context, at: point, variant: k, hex: 0x7BF2B0,
                                               alpha: f.golem.runes * Double(sin(u * .pi)) * 0.9)
                    }
                }
            }
        }

        // Golden-hour sky dragon.
        if let dragon = f.dragon, dragon.opacity > 0.02,
           plan.visibleRect.insetBy(dx: -60, dy: -60).contains(IsoProjection.project(dragon.x, dragon.y, dragon.z)) {
            let ground = IsoProjection.project(dragon.x, dragon.y, 0)
            var shade = context
            shade.opacity *= 0.16 * dragon.opacity
            shade.fill(Path(ellipseIn: CGRect(x: ground.x - 13, y: ground.y - 4, width: 26, height: 8)),
                       with: .color(CityFantasyFX.color(0x1E2430)))
            let wing = Int(dragon.wing * 4) & 3
            let angle = CityVoxelStack.angleStep(heading: dragon.heading)
            let body = IsoProjection.project(dragon.x, dragon.y, dragon.z)
            queue.enqueue(CitySceneEntity(
                id: "fantasy-dragon", layer: .aerial, anchor: CityWorldAnchor(x: dragon.x, y: dragon.y, z: dragon.z),
                sortKey: IsoProjection.sortKey(x: dragon.x, y: dragon.y),
                projectedVisualBounds: CGRect(x: body.x - 26, y: body.y - 30, width: 52, height: 40),
                hitTarget: dragon.opacity > 0.3 ? .fantasy(.dragon) : nil, minimumHitRadius: 10
            )) { [self] ctx in
                var context = ctx
                context.opacity *= dragon.opacity
                drawVoxel(context: &context, key: CityVoxelFantasy.dragonKey(wing: wing),
                          at: body, angle: angle, surfaceZ: dragon.z,
                          scale: CityVoxelFantasy.dragonScale, nearbyLights: false) { CityVoxelFantasy.dragon(wing: wing) }
            }
        }
    }

    /// Cthulhu in the lagoon and the Yellow King over his omen. Both are
    /// cached voxel stacks; per frame only texel FX and blits run.
    private func enqueueEldritch(
        queue: inout CityLiveQueue, context: inout GraphicsContext, caster: CityRenderer,
        frame f: CityFantasyFrame, seen: (CGFloat, CGFloat, CGFloat) -> Bool
    ) {
        if let cthulhu = f.cthulhu, seen(cthulhu.site.x, cthulhu.site.y, 0) || seen(cthulhu.site.x, cthulhu.site.y, 10) {
            let site = cthulhu.site
            let surface = CityWaterline.surfaceZ
            let risen = cthulhu.stage == .risen
            let scale = CityVoxelEldritch.cthulhuScale
            let facing = CityVoxelStack.angleStep(heading: .pi / 4)
            let beat = Int(cthulhu.clock * 0.8) & 3
            let origin = IsoProjection.project(site.x, site.y, surface)
            // The outer foam ring (1.12x) stays inside the audited open water.
            let pool = risen ? CityFantasyLayout.abyssRadius : CityVoxelEldritch.cthulhuRadius + 0.3
            CityFantasyFX.drawWhirlpool(context: &context, center: site, z: surface, radius: pool,
                                        time: cthulhu.clock, strength: risen ? 1 : 0.75)
            let bodyKey = risen ? CityVoxelEldritch.cthulhuBodyKey(beat: beat) : CityVoxelEldritch.cthulhuStirringKey(beat: beat)
            let bodyBuild = { risen ? CityVoxelEldritch.cthulhuBody(beat: beat) : CityVoxelEldritch.cthulhuStirring(beat: beat) }
            caster.drawVoxelShadow(context: &context, key: bodyKey, at: origin, angle: facing, scale: scale,
                                   build: bodyBuild)
            let height = risen ? CityVoxelEldritch.cthulhuHeight : 1.6
            let bodyBox = CityWorldBox.around(x: site.x, y: site.y, radius: CityVoxelEldritch.cthulhuRadius * 0.8,
                                              z0: surface, z1: surface + height)
            queue.enqueue(CitySceneEntity(
                id: "fantasy-cthulhu", layer: .world, anchor: CityWorldAnchor(x: site.x, y: site.y, z: surface),
                sortKey: IsoProjection.sortKey(x: site.x, y: site.y), box: bodyBox,
                hitTarget: .fantasy(.cthulhu), minimumHitRadius: 10
            )) { [self] ctx in
                var context = ctx
                drawVoxel(context: &context, key: bodyKey, at: origin, angle: facing, surfaceZ: surface, scale: scale,
                          build: bodyBuild)
                // Foam breaking on the camera-side waterline of the body.
                var foam = Path()
                let rim = CityVoxelEldritch.cthulhuRadius * (risen ? 0.85 : 0.7)
                for k in 0..<28 {
                    let a = .pi / 4 + (CGFloat(k) / 27 - 0.5) * .pi * 1.1
                    let jitter = 0.12 * sin(CGFloat(cthulhu.clock) * 2.2 + CGFloat(k) * 1.7)
                    CityFantasyFX.addTexel(&foam, IsoProjection.project(site.x + cos(a) * (rim + jitter),
                                                                        site.y + sin(a) * (rim + jitter), surface),
                                           k.isMultiple(of: 3) ? 3 : 2)
                }
                CityFantasyFX.fill(&context, foam, 0xDDFBF0, 0.85)
                guard risen else { return }
                // Low sea mist curling around the colossus.
                var mist = Path()
                for k in 0..<16 {
                    let u = CGFloat((cthulhu.clock * 0.05 + Double(k) / 16).truncatingRemainder(dividingBy: 1))
                    let a = CGFloat(k) * 2.4 + u * 1.4
                    let r = CityVoxelEldritch.cthulhuRadius * (1.0 + 0.6 * CGFloat(k % 4) / 4)
                    let point = IsoProjection.project(site.x + cos(a) * r, site.y + sin(a) * r,
                                                      surface + 0.3 + 2.2 * u)
                    CityFantasyFX.addTexel(&mist, point, 4)
                }
                CityFantasyFX.fill(&context, mist, 0xC9E6DC, 0.28)
            }
            if risen {
                // Tentacles rise around the whirlpool, leaving the face clear.
                let offsets: [CGFloat] = [-2.55, -1.7, -0.95, 0.95, 1.7, 2.55]
                for (index, offset) in offsets.enumerated() {
                    let a = .pi / 4 + offset
                    let x = site.x + cos(a) * CityVoxelEldritch.tentacleRing
                    let y = site.y + sin(a) * CityVoxelEldritch.tentacleRing
                    let variant = index % 3
                    let tentacleBeat = (beat + index) & 3
                    let key = CityVoxelEldritch.cthulhuTentacleKey(variant: variant, beat: tentacleBeat)
                    let build = { CityVoxelEldritch.cthulhuTentacle(variant: variant, beat: tentacleBeat) }
                    let angle = CityVoxelStack.angleStep(heading: a)
                    let foot = IsoProjection.project(x, y, surface)
                    caster.drawVoxelShadow(context: &context, key: key, at: foot, angle: angle, scale: scale, build: build)
                    CityFantasyFX.drawWorldRing(context: &context, center: CGPoint(x: x, y: y), z: surface, radius: 0.55,
                                                dot: 2, color: 0xCFFFEF, alpha: 0.7, dash: 2,
                                                phase: CGFloat(cthulhu.clock) + CGFloat(index))
                    queue.enqueue(CitySceneEntity(
                        id: "fantasy-tentacle-\(index)", layer: .world, anchor: CityWorldAnchor(x: x, y: y, z: surface),
                        sortKey: IsoProjection.sortKey(x: x, y: y),
                        box: .around(x: x, y: y, radius: 0.45, z0: surface, z1: surface + 5),
                        hitTarget: .fantasy(.cthulhu), minimumHitRadius: 6
                    )) { [self] ctx in
                        var context = ctx
                        drawVoxel(context: &context, key: key, at: foot, angle: angle, surfaceZ: surface, scale: scale,
                                  build: build)
                    }
                }
            }
        }

        if let king = f.yellowKing, seen(king.x, king.y, 0) || seen(king.x, king.y, 2) {
            let ground = CGPoint(x: king.x, y: king.y)
            let scale = CityVoxelEldritch.yellowKingScale
            let beat = Int(king.clock * 1.6) & 3
            let key = CityVoxelEldritch.yellowKingKey(beat: beat)
            let build = { CityVoxelEldritch.yellowKing(beat: beat) }
            let angle = CityVoxelStack.angleStep(heading: .pi / 4)
            let pulse = 0.85 + 0.15 * sin(king.clock * 1.7)
            CityFantasyFX.drawGroundPool(context: &context, center: ground, radius: 2.2 + 0.8 * CGFloat(king.intensity),
                                         color: 0xFFB63A, alpha: 0.6 * king.intensity * pulse)
            CityFantasyFX.drawWorldRing(context: &context, center: ground, radius: 1.6, dot: 1, color: 0xE0A82E,
                                        alpha: 0.7 * king.intensity, dash: 3, phase: CGFloat(king.clock * 0.25))
            caster.drawVoxelShadow(context: &context, key: key, at: IsoProjection.project(king.x, king.y, 0),
                                   angle: angle, scale: scale,
                                   elevation: Int((CGFloat(CityScale.texels(king.z)) / scale).rounded()), build: build)
            let height = CityVoxelEldritch.yellowKingHeight
            queue.enqueue(CitySceneEntity(
                id: "fantasy-yellow-king", layer: .world, anchor: CityWorldAnchor(x: king.x, y: king.y, z: king.z),
                sortKey: IsoProjection.sortKey(x: king.x, y: king.y),
                box: .around(x: king.x, y: king.y, radius: 0.8, z0: king.z, z1: king.z + height),
                hitTarget: .fantasy(.yellowKing), minimumHitRadius: 8
            )) { [self] ctx in
                var context = ctx
                drawVoxel(context: &context, key: key, at: IsoProjection.project(king.x, king.y, king.z), angle: angle,
                          surfaceZ: king.z, scale: scale, nearbyLights: false, build: build)
                // Ochre wisps curling up off the robe hem.
                var wisps = Path()
                for k in 0..<9 {
                    let u = CGFloat((king.clock * 0.22 + Double(k) / 9).truncatingRemainder(dividingBy: 1))
                    let a = CGFloat(k) * 2.1 + u * 2
                    let r = 0.7 + 0.6 * u
                    CityFantasyFX.addTexel(&wisps, IsoProjection.project(king.x + cos(a) * r, king.y + sin(a) * r,
                                                                         king.z + 0.15 + 0.9 * height * u), u < 0.4 ? 3 : 2)
                }
                CityFantasyFX.fill(&context, wisps, 0xC98F22, 0.75 * king.intensity)
                let sign = IsoProjection.project(king.x, king.y, king.z + height + 0.8)
                CityFantasyFX.drawYellowSign(context: &context,
                                             center: CGPoint(x: sign.x, y: sign.y - 2 * CGFloat(sin(king.clock * 0.9))),
                                             alpha: (0.7 + 0.3 * pulse) * king.intensity + 0.1, scale: 5)
            }
        }
    }
}
