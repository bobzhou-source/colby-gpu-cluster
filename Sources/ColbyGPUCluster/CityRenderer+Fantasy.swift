import SwiftUI

extension CityRenderer {
    struct WildlifePanic {
        let heading: CGFloat
        let strength: CGFloat
    }

    /// The nearest local disturbance sets an outward heading and a soft
    /// distance falloff. A shared clock makes all colonies break together.
    nonisolated static func wildlifePanic(at point: CGPoint, sources: [CGPoint], radius: CGFloat) -> WildlifePanic? {
        var nearest = radius * radius
        var heading: CGFloat?
        for source in sources {
            let dx = point.x - source.x, dy = point.y - source.y
            let squared = dx * dx + dy * dy
            guard squared < nearest else { continue }
            nearest = squared
            heading = atan2(dy, dx)
        }
        guard let heading else { return nil }
        return WildlifePanic(heading: heading, strength: 1 - nearest.squareRoot() / radius)
    }

    nonisolated static func panicWave(elapsed: TimeInterval?, duration: TimeInterval) -> CGFloat {
        guard let elapsed, elapsed >= 0, elapsed < duration else { return 0 }
        return CGFloat(min(1, elapsed * 5, (duration - elapsed) / (duration * 0.60)))
    }
}

/// Crisp texel-grid FX for the Wave 8 fantasy vignettes. Every particle is a
/// whole number of ground texels (1/36 world unit) snapped to that grid, so
/// motes, sparks and emotes read as pixel art at any camera zoom.
enum CityFantasyFX {
    static let texel = CityPixelGrid.texel

    static func color(_ hex: UInt32) -> Color {
        Color(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
              blue: Double(hex & 0xFF) / 255)
    }

    static func snap(_ value: CGFloat) -> CGFloat { CityPixelGrid.native.snap(value) }

    /// Adds a `size`-texel square centered on `point`, snapped to the grid.
    static func addTexel(_ path: inout Path, _ point: CGPoint, _ size: CGFloat = 1) {
        guard point.x.isFinite, point.y.isFinite else { return }
        let side = size * texel
        path.addRect(CityPixelGrid.native.rect(point.x - side / 2, point.y - side / 2, side, side))
    }

    /// Seven stepped rows with asymmetric lobes, not a scaled-up texel.
    /// Size is the requested diameter in native ground texels.
    static func addBillow(_ path: inout Path, _ point: CGPoint, _ size: CGFloat) {
        let pitch = max(1, (size / 8).rounded()) * texel
        let x = snap(point.x), y = snap(point.y)
        func strip(_ start: Int, _ row: Int, _ width: Int, _ height: Int = 1) {
            path.addRect(CGRect(x: x + CGFloat(start) * pitch, y: y + CGFloat(row) * pitch,
                                width: CGFloat(width) * pitch, height: CGFloat(height) * pitch))
        }
        strip(-1, -3, 3)
        strip(-2, -2, 5)
        strip(-4, -1, 7)
        strip(-4, 0, 8, 2)
        strip(-3, 2, 6)
        strip(-2, 3, 2)
    }

    static func addThread(_ path: inout Path, from a: CGPoint, to b: CGPoint) {
        CityPixelGrid.native.addLine(&path, from: a, to: b)
    }

    static func fill(_ context: inout GraphicsContext, _ path: Path, _ hex: UInt32, _ alpha: Double) {
        guard alpha > 0.02, !path.isEmpty else { return }
        context.fill(path, with: .color(color(hex).opacity(min(1, alpha))))
    }

    /// Three wind speeds give the airborne coals parallax without a particle store.
    static func drawEmberFall(context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let pixel = max(1, (size.height / 780).rounded())
        var glow = Path(), fire = Path(), ash = Path()
        let count = min(320, Int(size.width * size.height / 6_000))
        for i in 0..<count {
            let t = CGFloat(time) * (0.022 + CGFloat(i % 3) * 0.014)
            let u = CGFloat(i * 137 % 223) / 223 + t
            let v = CGFloat(i * 83 % 227) / 227 + t * 0.39
            let x = (u - floor(u)) * size.width
            let y = (v - floor(v)) * size.height + sin(t * 23 + CGFloat(i)) * 8
            let box = CGRect(x: (x / pixel).rounded() * pixel, y: (y / pixel).rounded() * pixel,
                             width: pixel * (i % 5 == 0 ? 2 : 1), height: pixel)
            if i % 3 == 0 {
                ash.addRect(box)
            } else {
                glow.addRect(box.insetBy(dx: -pixel, dy: -pixel))
                fire.addRect(box)
            }
        }
        fill(&context, ash, 0x211D2B, 0.62)
        fill(&context, glow, 0xFF5929, 0.25)
        fill(&context, fire, 0xFFB04A, 0.95)
    }

    // MARK: Emotes

    enum Glyph {
        case question, alarm, wonder, heart, spark, clock, coffee, reservation, dependency

        init?(emoteKey: String) {
            switch emoteKey {
            case "emote.question": self = .question
            case "emote.alarm": self = .alarm
            case "emote.wonder": self = .wonder
            case "emote.heart": self = .heart
            case "emote.spark": self = .spark
            case "emote.clock": self = .clock
            case "emote.coffee": self = .coffee
            case "emote.reservation": self = .reservation
            case "emote.dependency": self = .dependency
            default: return nil
            }
        }

        var rows: [String] {
            switch self {
            case .question: [".###.", "...#.", "..#..", ".....", "..#.."]
            case .alarm: ["..#..", "..#..", "..#..", ".....", "..#.."]
            case .wonder: ["..#..", "..#..", ".#.#.", "..#..", "..#.."]
            case .heart: [".#.#.", "#####", "#####", ".###.", "..#.."]
            case .spark: ["..#..", "..#..", "#####", "..#..", "..#.."]
            case .clock: [".###.", "#.#.#", "#.###", "#...#", ".###."]
            case .coffee: [".#.#.", ".....", "#####", "#..##", "###.."]
            case .reservation: [".#.#.", "#####", "#.#.#", "#####", ".#.#."]
            case .dependency: ["##...", "###..", "..#..", "..###", "...##"]
            }
        }

        var hasPaintedSprite: Bool {
            switch self {
            case .heart, .spark, .clock, .coffee: true
            default: false
            }
        }

        var ink: UInt32 {
            switch self {
            case .question: 0x1F8FA8
            case .alarm: 0xD8433A
            case .wonder: 0x8A55D6
            case .heart: 0xCB345E
            case .spark: 0xBF781C
            case .clock: 0x4A5483
            case .coffee: 0x94522C
            case .reservation: 0xB95024
            case .dependency: 0x28785E
            }
        }
    }

    /// A tiny pixel speech bubble. `anchor` is the tail tip above the actor.
    static func drawGlyphEmote(_ glyph: Glyph, context: inout GraphicsContext, at anchor: CGPoint,
                               opacity: Double, scale: CGFloat) {
        let b = texel * max(1, (1.75 * scale).rounded())
        let left = snap(anchor.x - 4.5 * b), top = snap(anchor.y - 9 * b)
        func cell(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat = 1, _ h: CGFloat = 1) -> CGRect {
            CGRect(x: left + x * b, y: top + y * b, width: w * b, height: h * b)
        }
        var outline = Path(), paper = Path(), mark = Path()
        outline.addRect(cell(1, 0, 7, 8))
        outline.addRect(cell(0, 1, 9, 6))
        outline.addRect(cell(4, 8))
        paper.addRect(cell(1, 1, 7, 6))
        let centerOffset = (b / (2 * texel)).rounded(.down) * texel
        for (row, line) in glyph.rows.enumerated() {
            for (column, char) in line.enumerated() where char == "#" {
                mark.addRect(cell(CGFloat(2 + column), CGFloat(1 + row)).offsetBy(dx: 0, dy: centerOffset))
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

    /// An undertow drawn as staggered, open strokes in the water. No disc,
    /// colored aura or closed contour: the troughs and shredded foam carry it.
    static func drawWhirlpool(context: inout GraphicsContext, center: CGPoint, z: CGFloat, radius: CGFloat,
                              time: Double, strength: Double) {
        guard strength > 0.02, radius > 0.2 else { return }
        let phase = CGFloat((time * 0.4).truncatingRemainder(dividingBy: 2 * .pi))
        var shadows = Path(), eddies = Path(), foam = Path()
        for arm in 0..<3 {
            let head = 2 * CGFloat.pi * CGFloat(arm) / 3 - phase
            func p(_ u: CGFloat, depth: CGFloat) -> CGPoint {
                let r = radius * (0.78 + 1.17 * u) - depth
                let theta = head + u * (2.42 + CGFloat(arm) * 0.25)
                return IsoProjection.project(center.x + cos(theta) * r, center.y + sin(theta) * r, z)
            }
            for wave in 0..<5 {
                let u = CGFloat(wave) * 0.18 + CGFloat(arm) * 0.035
                let run: CGFloat = wave % 2 == 0 ? 0.13 : 0.095
                CityPixelGrid.effect.addQuadratic(&shadows, from: p(u, depth: 0.15),
                                                  control: p(u + run * 0.54, depth: 0.07),
                                                  to: p(u + run, depth: 0.15), cells: 2)
                if wave % 3 != 1 {
                    CityPixelGrid.effect.addQuadratic(&eddies, from: p(u + 0.01, depth: 0),
                                                      control: p(u + run * 0.6, depth: -0.04), to: p(u + run, depth: 0))
                }
                if (wave + arm) % 3 == 1 {
                    CityPixelGrid.detail.addLine(&foam, from: p(u + 0.04, depth: -0.045), to: p(u + 0.091, depth: -0.045))
                }
            }
        }
        fill(&context, shadows, 0x071716, 0.68 * strength)
        fill(&context, eddies, 0x9FB5B0, 0.62 * strength)
        fill(&context, foam, 0xD9E2DE, 0.78 * strength)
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
                let point = CityWorldDirector.meteorPosition(site: site, fall: fall)
                field.emit(at(point.x, point.y, point.z), 0xFFB15C, 5, 1.5, castsPool: false)
            }
        }
        if let cthulhu = f.cthulhu, seen(cthulhu.site.x, cthulhu.site.y, 4) {
            let s = cthulhu.site, surface = CityWaterline.surfaceZ
            let risen = cthulhu.stage == .risen
            let eyes = Float(risen ? CityVoxelEldritch.cthulhuHeight * 0.72 : 0.9)
            field.emit(SIMD3(Float(s.x + 0.9), Float(s.y + 0.9), Float(surface) + eyes), 0x9FFFE0,
                       Float(risen ? 4.5 : 2.4), Float(risen ? 1.4 : 0.9), castsPool: false)
        }
        if let king = f.yellowKing, seen(king.x, king.y) {
            // Fixed height (not the bob) so lit sprites near him stay cached.
            field.emit(at(king.x, king.y, 0.34 + CityVoxelEldritch.yellowKingHeight), 0xF3DC8A, 1.4,
                       Float(0.6 * king.intensity), castsPool: false)
        }
    }

    /// Even distances down the trail, with emission times that follow the accelerating head.
    private static let meteorSmokePuffs: [(along: CGFloat, emittedAt: TimeInterval)] = (0..<56).map { index in
        let arc = Double(index) / 56
        return (CGFloat(arc), pow(arc, 1 / CityWorldDirector.meteorAcceleration) * CityWorldDirector.meteorFallDuration)
    }


    func enqueueFantasy(
        queue: inout CityLiveQueue, context: inout GraphicsContext, caster: CityRenderer,
        frame state: CityFrameState, plan: CityRenderPlan, date: Date, sample: CityPalette.Sample,
        golemPose: CityIsometricTitanGeometry, golemOffset: CGSize, titanWake: Double,
        titanWinking: Bool, titanVisible: Bool, creatureHistory: CityCreaturePresentation,
        hitSink: CitySceneHitSink?
    ) {
        let f = state.fantasy
        guard voxelFrame != nil else { return }
        let time = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        let visible = plan.visibleRect.insetBy(dx: -24, dy: -24)
        func seen(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat = 0) -> Bool {
            visible.contains(IsoProjection.project(x, y, z))
        }

        // Woodland clearing: any free GPU sustains the red caps; night
        // swaps butterflies for fireflies without lighting the ground.
        if let fairy = f.fairy, seen(fairy.center.x, fairy.center.y) {
            let c = fairy.center
            let lush = fairy.glow > 0
            let origin = IsoProjection.project(c.x, c.y)
            let key = CityVoxelFantasy.fairyKey(lush: lush)
            let build = { CityVoxelFantasy.fairyRing(lush: lush) }
            caster.drawVoxelShadow(context: &context, key: key, at: origin, build: build)
            queue.enqueue(CitySceneEntity(
                id: "fantasy-fairy", layer: .world, anchor: CityWorldAnchor(x: c.x, y: c.y, z: 0),
                sortKey: IsoProjection.sortKey(x: c.x, y: c.y),
                box: .around(x: c.x, y: c.y, radius: CityFantasySites.fairyHalf, z0: 0, z1: lush ? 0.66 : 0.30),
                hitTarget: .fantasy(.fairyRing), minimumHitRadius: 6
            )) { [self] ctx in
                drawVoxel(context: &ctx, key: key, at: origin, build: build)
                if !state.policy.wet {
                    CityFairyGroveFX.drawInsects(context: &ctx, center: c, glow: fairy.glow, night: sample.night, time: time)
                }
            }
        }

        // Meteor strike and crystal crater.
        if let meteor = f.meteor {
            let site = meteor.site
            let origin = IsoProjection.project(site.x, site.y, 0)
            let sortKey = IsoProjection.sortKey(x: site.x, y: site.y)
            if meteor.reentrySmoke > 0.03 {
                let first = CityWorldDirector.meteorPosition(site: site, fall: 0)
                let start = IsoProjection.project(first.x, first.y, first.z)
                let bounds = CGRect(x: min(start.x, origin.x), y: min(start.y, origin.y),
                                    width: abs(start.x - origin.x), height: abs(start.y - origin.y))
                    .insetBy(dx: -22, dy: -22)
                if plan.visibleRect.intersects(bounds) {
                    queue.enqueue(CitySceneEntity(
                        id: "fantasy-reentry-smoke", layer: .aerial,
                        anchor: CityWorldAnchor(x: first.x, y: first.y, z: first.z),
                        sortKey: IsoProjection.sortKey(x: first.x, y: first.y) - 0.01,
                        screenBounds: bounds
                    )) { [self] ctx in
                        var context = ctx
                        var coal = Path(), ash = Path()
                        let dx = site.x - first.x, dy = site.y - first.y
                        for (index, puff) in Self.meteorSmokePuffs.enumerated() {
                            let age = meteor.elapsed - puff.emittedAt
                            guard age > 0 else { break }
                            let u = puff.along
                            let spread = reduceMotion ? 0 : CGFloat(min(1, age / 7))
                            let sway = CGFloat(index % 5 - 2) * (0.09 + 0.19 * spread)
                            let point = IsoProjection.project(first.x + dx * u + sway + spread * 1.6,
                                                              first.y + dy * u, first.z * (1 - u) + spread * 1.2)
                            let size: CGFloat = (meteor.grand ? 46 : 40) + (index % 4 == 0 ? 10 : 0) + 24 * spread
                            CityFantasyFX.addBillow(&coal, point, size)
                            CityFantasyFX.addBillow(&ash, CGPoint(x: point.x + size * CityFantasyFX.texel * 0.30,
                                                                 y: point.y - size * CityFantasyFX.texel * 0.24),
                                                   (size * 0.68).rounded())
                        }
                        CityFantasyFX.fill(&context, coal, 0x483D49, 0.68 * meteor.reentrySmoke)
                        CityFantasyFX.fill(&context, ash, 0x8B7F82, 0.50 * meteor.reentrySmoke)
                    }
                }
            }
            if let fall = meteor.fall {
                let p = CityWorldDirector.meteorPosition(site: site, fall: fall)
                if seen(p.x, p.y, p.z) {
                    let tailWorld = CityWorldDirector.meteorPosition(site: site, fall: max(0, fall - (meteor.grand ? 0.3 : 0.22)))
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
                        drawVoxel(context: &context, key: CityVoxelFantasy.meteorKey, at: headPoint,
                                  angle: Int(time * 6) & 15, surfaceZ: p.z, scale: meteor.grand ? 2.25 : 1.5,
                                  build: CityVoxelFantasy.meteor)
                    }
                }
            }
            if meteor.crater > 0.01, seen(site.x, site.y) {
                let heat = min(3, Int((meteor.heat * 3).rounded()))
                let key = CityVoxelFantasy.craterKey(heat: heat)
                let bowl = { CityVoxelFantasy.crater(heat: heat) }
                var ground = context
                ground.opacity *= meteor.crater
                drawVoxel(context: &ground, key: CityVoxelFantasy.scorchKey, at: origin, nearbyLights: false,
                          build: CityVoxelFantasy.scorch)
                // Cooling changes pigments and emission, not shadow geometry.
                caster.drawVoxelShadow(context: &ground, key: CityVoxelFantasy.craterKey(heat: 0), at: origin) {
                    CityVoxelFantasy.crater(heat: 0)
                }
                queue.enqueue(CitySceneEntity(
                    id: "fantasy-crater", layer: .world, anchor: CityWorldAnchor(x: site.x, y: site.y, z: 0),
                    sortKey: sortKey,
                    box: .around(x: site.x, y: site.y, radius: 2.2, z0: 0, z1: CityScale.world(30)),
                    hitTarget: .fantasy(.meteor), minimumHitRadius: 6
                )) { [self] ctx in
                    var context = ctx
                    context.opacity *= meteor.crater
                    drawVoxel(context: &context, key: key, at: origin, build: bowl)
                }
            }
            if meteor.steam > 0.03 {
                let plumeBounds = CityWorldBox.around(x: site.x + 0.7, y: site.y, radius: 1.6, z0: 0.4, z1: 7.8)
                if plan.visibleRect.intersects(plumeBounds.projectedBounds) {
                    let clock = reduceMotion ? 0 : meteor.elapsed
                    queue.enqueue(CitySceneEntity(
                        id: "fantasy-crater-steam", layer: .world,
                        anchor: CityWorldAnchor(x: site.x, y: site.y, z: 0.45),
                        sortKey: sortKey + 0.04, box: plumeBounds
                    )) { ctx in
                        var context = ctx
                        var cloud = Path(), steam = Path(), lit = Path()
                        for index in 0..<18 {
                            let u = CGFloat((clock * 0.27 + Double(index) / 18).truncatingRemainder(dividingBy: 1))
                            let drift = u * u
                            let wobble = sin(u * 11 - CGFloat(clock * 0.65)) * (0.07 + 0.42 * u)
                            let point = IsoProjection.project(site.x + 1.4 * drift + wobble, site.y + 0.38 * drift,
                                                              0.54 + 6.7 * u)
                            let size = (12 + 43 * u).rounded()
                            CityFantasyFX.addBillow(&cloud, point, size)
                            let offset = CityFantasyFX.texel * size
                            let edge = CGPoint(x: point.x - offset * 0.22, y: point.y - offset * 0.20)
                            CityFantasyFX.addBillow(&steam, edge, (size * 0.76).rounded())
                            if u < 0.52 {
                                CityFantasyFX.addBillow(&lit, edge, (size * 0.44).rounded())
                            }
                        }
                        CityFantasyFX.fill(&context, cloud, 0x7C738C, 0.58 * meteor.steam)
                        CityFantasyFX.fill(&context, steam, 0xC1BDCA, 0.66 * meteor.steam)
                        CityFantasyFX.fill(&context, lit, 0xE9DCEB, 0.54 * meteor.steam)
                    }
                }
            }
            if let impact = meteor.impact, seen(site.x, site.y) {
                queue.enqueue(CitySceneEntity(
                    id: "fantasy-impact", layer: .aerial, anchor: CityWorldAnchor(x: site.x, y: site.y, z: 0),
                    sortKey: sortKey
                )) { ctx in
                    var context = ctx
                    CityFantasyFX.drawSparkBurst(context: &context, center: site, progress: impact)
                }
            }
        }

        // The beam presses three bands of blades flat. This cached surface
        // imprint stays on the meadow after the UFO and scouts are gone.
        if let crop = f.cropCircle, crop.opacity > 0.02, seen(crop.center.x, crop.center.y) {
            var turf = context
            turf.opacity *= crop.opacity
            drawVoxel(context: &turf, key: "fantasy.crop-circle", at: IsoProjection.project(crop.center.x, crop.center.y),
                      nearbyLights: false) {
                var s = CityVoxelStack(baseZ: 1)
                let cell = 3
                for x in stride(from: -54, to: 54, by: cell) {
                    for y in stride(from: -54, to: 54, by: cell) {
                        let cx = x + 1, cy = y + 1
                        let r2 = cx * cx + cy * cy
                        let dark: UInt32
                        switch r2 {
                        case (11 * 11)..<(19 * 19), (27 * 27)..<(36 * 36): dark = 0x646C42
                        case (43 * 43)..<(54 * 54): dark = 0x545F37
                        default: continue
                        }
                        s.box(x, y, 0, cell, cell, 1, dark, material: .foliage)
                        // Laid blades run around the band rather than radiating outward.
                        let grain = ((x / cell * 13) ^ (y / cell * 7)) & 7
                        let straw: UInt32 = grain < 3 ? 0xA69C69 : 0x7E8050
                        if abs(cx) > abs(cy) {
                            s.box(x + grain % cell, y, 0, 1, cell, 1, straw, material: .foliage)
                        } else {
                            s.box(x, y + grain % cell, 0, cell, 1, 1, straw, material: .foliage)
                        }
                    }
                }
                return s
            }
        }

        // Alien scout party under the hovering saucer.
        if let visit = f.alien {
            let c = visit.landing.center
            if visit.beam > 0.02, seen(c.x, c.y) {
                let altitude = max(1, visit.ufo.altitude + CityVoxelAerial.world(CityVoxelAerial.ufoKeel))
                queue.enqueue(CitySceneEntity(
                    id: "fantasy-beam", layer: .world, anchor: CityWorldAnchor(x: c.x, y: c.y, z: 0),
                    sortKey: IsoProjection.sortKey(x: c.x, y: c.y) + 0.05,
                    box: .around(x: c.x, y: c.y, radius: 1.5, z0: 0, z1: altitude)
                )) { ctx in
                    var context = ctx
                    context.blendMode = .screen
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
                                 z1: scout.z + CityScale.world(CityWorldDirector.scoutTexels)),
                    hitTarget: .fantasy(.alien), minimumHitRadius: 6
                )) { [self] ctx in
                    var context = ctx
                    context.opacity *= scout.opacity
                    let foot = IsoProjection.project(scout.x, scout.y, scout.z)
                    drawVoxel(context: &context, key: key, at: foot, angle: angle, surfaceZ: scout.z, build: build)
                    if scanning, index == 0, !state.policy.wet {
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
                    }
                    if scout.emote != nil {
                        drawEmoteBubble(key: "emote.question", context: &context, at: foot,
                                        aboveWorldHeight: CityScale.world(CityWorldDirector.scoutTexels),
                                        date: date, sample: sample, phaseSeed: Double(index))
                    }
                }
            }
        }

        let panicSources = state.directives.panicSources
        let panicElapsed = state.directives.panicElapsed
        enqueueEldritch(queue: &queue, context: &context, caster: caster, frame: f, viewport: plan.visibleRect,
                        seen: seen, hitSink: hitSink)
        if let panicElapsed {
            let range = CityScape.riverLagoonRange
            let lagoon = CityScape.riverPoint((range.lowerBound + range.upperBound) / 2, lateral: 0)
            let site = f.cthulhu?.site ?? CGPoint(x: lagoon.x, y: lagoon.y)
            enqueueAbyssGulls(queue: &queue, site: site, sources: panicSources, elapsed: panicElapsed, seen: seen)
        }

        enqueueGolemTerrace(queue: &queue, caster: caster, frame: f.golem,
                            visible: plan.visibleRect, date: date, pose: golemPose, offset: golemOffset,
                            wake: titanWake, winking: titanWinking, titanVisible: titanVisible, history: creatureHistory,
                            birdsActive: state.policy.golemBirds, panicSources: panicSources, panicElapsed: panicElapsed)

        // The same animated silhouette rides the sky and the ground. The
        // shadow can cross the viewport well before the dragon comes into it.
        if let dragon = f.dragon, dragon.opacity > 0.02, let lighting = voxelFrame?.lighting {
            let wing = reduceMotion ? 1 : CityVoxelFantasy.dragonWing(phase: dragon.wing)
            let angle = CityVoxelStack.angleStep(heading: dragon.heading)
            let body = IsoProjection.project(dragon.x, dragon.y, dragon.z)
            let key = CityVoxelFantasy.dragonKey(wing: wing)
            let build = { CityVoxelFantasy.dragon(wing: wing) }
            let viewport = plan.visibleRect
            let shadow = CityDragonScene.shadowProjection(dragon, lighting: lighting)
            if viewport.intersects(CityDragonScene.bounds(at: shadow.anchor, angle: angle, rise: shadow.rise)) {
                var shade = context
                shade.opacity *= lighting.shadowOpacity * dragon.opacity
                caster.drawVoxelShadow(context: &shade, key: key, at: shadow.anchor, angle: angle,
                                       scale: CityVoxelFantasy.dragonScale, layer: .opaqueCast, build: build)
            }
            let bodyBounds = CityDragonScene.bounds(at: body, angle: angle)
            if viewport.intersects(bodyBounds.insetBy(dx: -80, dy: -80)) {
                let visibleSwifts = viewport.insetBy(dx: -14, dy: -14)
                queue.enqueue(CitySceneEntity(
                    id: "fantasy-dragon", layer: .aerial, anchor: CityWorldAnchor(x: dragon.x, y: dragon.y, z: dragon.z),
                    sortKey: IsoProjection.sortKey(x: dragon.x, y: dragon.y),
                    projectedVisualBounds: bodyBounds,
                    hitTarget: dragon.opacity > 0.3 ? .fantasy(.dragon) : nil, minimumHitRadius: 10
                )) { [self] ctx in
                    var context = ctx
                    context.opacity *= dragon.opacity
                    CityDragonScene.drawSunbeams(context: &context, at: body, lighting: lighting, daylight: sample.dayAmount)
                    CityDragonScene.drawMotes(context: &context, around: dragon, time: time)
                    for index in 0..<CityDragonScene.swiftCount {
                        let swift = CityDragonScene.swift(index, around: dragon, time: time)
                        guard visibleSwifts.contains(swift.point) else { continue }
                        drawVoxel(context: &context, key: CityVoxelFantasy.dragonSwiftKey(beat: swift.beat),
                                  at: swift.point, angle: swift.angle, surfaceZ: swift.altitude,
                                  scale: CityVoxelFantasy.dragonSwiftScale, nearbyLights: false) {
                            CityVoxelFantasy.dragonSwift(beat: swift.beat)
                        }
                    }
                    if bodyBounds.intersects(viewport) {
                        drawVoxel(context: &context, key: key, at: body, angle: angle, surfaceZ: dragon.z,
                                  scale: CityVoxelFantasy.dragonScale, nearbyLights: false, build: build)
                    }
                }
            }
        }
    }

    /// Cthulhu in the lagoon and the Yellow King over his omen. Both are
    /// cached voxel stacks; per frame only texel FX and blits run.
    private func enqueueEldritch(
        queue: inout CityLiveQueue, context: inout GraphicsContext, caster: CityRenderer,
        frame f: CityFantasyFrame, viewport: CGRect, seen: (CGFloat, CGFloat, CGFloat) -> Bool,
        hitSink: CitySceneHitSink?
    ) {
        if let cthulhu = f.cthulhu {
            enqueueAbyssMonoliths(cthulhu.monoliths, queue: &queue, context: &context, caster: caster,
                                  viewport: viewport, hitSink: hitSink)
        }
        if let cthulhu = f.cthulhu, seen(cthulhu.site.x, cthulhu.site.y, 0) || seen(cthulhu.site.x, cthulhu.site.y, 10) {
            let site = cthulhu.site
            let surface = CityWaterline.surfaceZ
            let risen = cthulhu.stage == .risen
            let scale = CityVoxelEldritch.cthulhuScale
            let facing = CityVoxelStack.angleStep(heading: .pi / 4)
            let beat = Int(cthulhu.clock * 0.8) & 3
            let origin = IsoProjection.project(site.x, site.y, surface)
            let pool = risen ? CityFantasyLayout.abyssRadius : CityVoxelEldritch.cthulhuRadius + 0.3
            var wash = context
            clipAbyssWater(&wash)
            CityFantasyFX.drawWhirlpool(context: &wash, center: site, z: surface, radius: pool,
                                        time: cthulhu.clock, strength: risen ? 1 : 0.75)
            let bodyKey = risen ? CityVoxelEldritch.cthulhuBodyKey(beat: beat) : CityVoxelEldritch.cthulhuStirringKey(beat: beat)
            let bodyBuild = { risen ? CityVoxelEldritch.cthulhuBody(beat: beat) : CityVoxelEldritch.cthulhuStirring(beat: beat) }
            caster.drawVoxelShadow(context: &wash, key: bodyKey, at: origin, angle: facing, scale: scale,
                                   build: bodyBuild)
            let height = risen ? CityVoxelEldritch.cthulhuHeight : 1.6
            let bodyBox = CityWorldBox.around(x: site.x, y: site.y, radius: risen ? 7.7 : CityVoxelEldritch.cthulhuRadius,
                                              z0: surface, z1: surface + height)
            let bodyHit = hitSink.map { _ in
                CitySceneEntity(id: "fantasy-cthulhu", anchor: .init(x: site.x, y: site.y, z: surface),
                                sortKey: bodyBox.centroidKey, box: bodyBox, hitTarget: .fantasy(.cthulhu))
            }
            queue.enqueue(.init(sortKey: bodyBox.centroidKey, box: bodyBox)) { [self] ctx in
                var context = ctx
                drawVoxel(context: &context, key: bodyKey, at: origin, angle: facing, surfaceZ: surface, scale: scale,
                          hitSink: hitSink, hit: bodyHit, build: bodyBuild)
                // Fragments of the bow wave peel off each shoulder.
                var foam = Path()
                let reach = IsoProjection.s * (risen ? 2.45 : 1.65)
                for k in 0..<7 {
                    let lane = (CGFloat(k) - 3) / 3
                    let x = origin.x + lane * reach
                    let y = origin.y + (1 - abs(lane)) * 2.4 + (risen ? 4.3 : 2.4)
                        + 0.55 * sin(CGFloat(cthulhu.clock) * 2.2 + CGFloat(k) * 1.7)
                    let length = CGFloat(2 + k % 3)
                    CityPixelGrid.effect.addLine(&foam, from: CGPoint(x: x - length, y: y),
                                                 to: CGPoint(x: x + length * 0.35, y: y - abs(lane)))
                }
                CityFantasyFX.fill(&context, foam, 0xD6E1DD, 0.72)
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
                    caster.drawVoxelShadow(context: &wash, key: key, at: foot, angle: angle, scale: scale, build: build)
                    drawAbyssLeeWash(context: &wash, at: foot, time: cthulhu.clock, phase: CGFloat(index))
                    let box = CityWorldBox.around(x: x, y: y, radius: 0.45, z0: surface, z1: surface + 5)
                    let hit = hitSink.map { _ in
                        CitySceneEntity(id: "fantasy-tentacle-\(index)", anchor: .init(x: x, y: y, z: surface),
                                        sortKey: box.centroidKey, box: box, hitTarget: .fantasy(.cthulhu))
                    }
                    queue.enqueue(.init(sortKey: box.centroidKey, box: box)) { [self] ctx in
                        var context = ctx
                        drawVoxel(context: &context, key: key, at: foot, angle: angle, surfaceZ: surface, scale: scale,
                                  hitSink: hitSink, hit: hit, build: build)
                    }
                }
            }
        }

        if let king = f.yellowKing {
            let height = CityVoxelEldritch.yellowKingHeight
            let signZ = king.z + CityVoxelEldritch.yellowSignLift + 0.16 * sin(king.clock * 0.9)
            let top = signZ + CityVoxelEldritch.yellowSignHeight
            guard seen(king.x, king.y, king.z) || seen(king.x, king.y, king.z + height * 0.5)
                    || seen(king.x, king.y, signZ) || seen(king.x, king.y, top) else { return }
            let scale = CityVoxelEldritch.yellowKingScale
            let beat = Int(king.clock * 1.6) & 3
            let key = CityVoxelEldritch.yellowKingKey(beat: beat)
            let build = { CityVoxelEldritch.yellowKing(beat: beat) }
            let angle = CityVoxelStack.angleStep(heading: .pi / 4)
            let body = IsoProjection.project(king.x, king.y, king.z)
            let sign = IsoProjection.project(king.x, king.y, signZ)
            let wind = voxelFrame?.mood.wind ?? 0
            caster.drawVoxelShadow(context: &context, key: key, at: IsoProjection.project(king.x, king.y, 0),
                                   angle: angle, scale: scale,
                                   elevation: Int((CGFloat(CityScale.texels(king.z)) / scale).rounded()), build: build)
            queue.enqueue(CitySceneEntity(
                id: "fantasy-yellow-king", layer: .world, anchor: CityWorldAnchor(x: king.x, y: king.y, z: king.z),
                sortKey: IsoProjection.sortKey(x: king.x, y: king.y),
                box: .around(x: king.x, y: king.y, radius: CityFantasyLayout.kingHalf, z0: king.z, z1: top),
                hitTarget: .fantasy(.yellowKing), minimumHitRadius: 8
            )) { [self] ctx in
                var context = ctx
                // Paired ash and paper streams peel off on the leeward side.
                // Keep them behind the cloth and don't paint a circle of light.
                var ash = Path(), parchment = Path()
                for k in 0..<13 {
                    let u = (king.clock * (0.22 + 0.12 * wind) + Double(k) / 13).truncatingRemainder(dividingBy: 1)
                    let isPaper = k.isMultiple(of: 3)
                    let drift = 0.32 + u * (1.6 + 1.25 * wind)
                    let flutter = (0.1 + 0.2 * u) * sin(king.clock * 2.6 + Double(k) * 2.4 - u * 4)
                    let rise = Double((k * 7) % 13) / 13
                    let z = king.z + height * (0.18 + 0.58 * rise) + (isPaper ? -1.65 : 0.54) * u
                    let point = IsoProjection.project(king.x + drift + flutter, king.y - drift + flutter, max(0.1, z))
                    if isPaper {
                        CityFantasyFX.addTexel(&parchment, point, 5)
                        CityFantasyFX.addTexel(&parchment, CGPoint(x: point.x - 2 * CityFantasyFX.texel,
                                                                  y: point.y + 3 * flutter * CityFantasyFX.texel), 3)
                    } else {
                        CityFantasyFX.addTexel(&ash, point, k.isMultiple(of: 2) ? 3 : 2)
                    }
                }
                CityFantasyFX.fill(&context, ash, 0x9C7B5B, 0.7 * king.intensity)
                CityFantasyFX.fill(&context, parchment, 0xE6C989, 0.86 * king.intensity)
                drawVoxel(context: &context, key: key, at: body, angle: angle,
                          surfaceZ: king.z, scale: scale, build: build)
                drawVoxel(context: &context, key: CityVoxelEldritch.yellowSignKey, at: sign, angle: angle,
                          surfaceZ: signZ, scale: scale, nearbyLights: false, build: CityVoxelEldritch.yellowSign)
            }
        }
    }
}

// MARK: - Presentation history and wildlife

/// Short-lived visual history only; cluster state, routes and triggers are
/// still owned by the simulation. Key by retained layout, not by pose or view
/// position, so panning cannot move a planted print or restart a stone rise.
@MainActor
final class CityCreaturePresentation {
    private static let layouts: NSCache<NSUUID, CityCreaturePresentation> = {
        let cache = NSCache<NSUUID, CityCreaturePresentation>()
        cache.countLimit = 8
        return cache
    }()

    static func forLayout(_ id: UUID) -> CityCreaturePresentation {
        let key = id as NSUUID
        if let history = layouts.object(forKey: key) { return history }
        let history = CityCreaturePresentation()
        layouts.setObject(history, forKey: key)
        return history
    }

    private var ward = Transition()
    private var bloom = Transition()
    private struct Transition {
        var wasActive: Bool?
        var startedAt: TimeInterval?

        mutating func progress(active: Bool, now: TimeInterval, still: Bool, duration: TimeInterval) -> Double {
            if active && wasActive == false { startedAt = now }
            if !active || still || (startedAt.map { now < $0 || now >= $0 + duration } ?? false) {
                startedAt = nil
            }
            wasActive = active
            guard active else { return 0 }
            // Initially-active scenes and static captures start fully dressed.
            return startedAt.map { (now - $0) / duration } ?? 1
        }
    }

    func golem(ward defending: Bool, healthy: Bool, now: TimeInterval, still: Bool) -> (rise: Double, bloom: Double) {
        let rise = ward.progress(active: defending, now: now, still: still, duration: 1.04)
        let flowers = bloom.progress(active: healthy, now: now, still: still, duration: 1.15)
        return (rise, flowers)
    }

    struct Print {
        let point: CGPoint
        let heading: CGFloat
        let at: TimeInterval
    }
    private struct Gait {
        let pose: CityWorldDirector.KaijuPose
        let at: TimeInterval
    }
    private var gait: Gait?
    private(set) var prints: [Print] = []
    static let trailDuration: TimeInterval = 5

    func updateKaiju(pose: CityWorldDirector.KaijuPose, now: TimeInterval, still: Bool) {
        if still || (gait.map { now < $0.at } ?? false) || (prints.last.map { now < $0.at } ?? false) {
            gait = nil
            prints.removeAll(keepingCapacity: true)
            if still { return }
        }
        while let oldest = prints.first, now - oldest.at >= Self.trailDuration { prints.removeFirst() }
        guard pose.stride > 0 else {
            gait = nil
            return
        }
        defer { gait = Gait(pose: pose, at: now) }
        // A full phase wraps at the near foot's landing; the other foot
        // lands at half phase. Don't invent prints across a skipped frame.
        guard let last = gait, now > last.at, now - last.at < 0.7,
              (last.pose.heading < 0) == (pose.heading < 0),
              hypot(pose.x - last.pose.x, pose.y - last.pose.y) < 2 else { return }
        let near = pose.step < last.pose.step
        let far = last.pose.step < 0.5 && pose.step >= 0.5
        guard near || far else { return }
        let advance = pose.step - last.pose.step + (near ? 1 : 0)
        let u = ((near ? 1 : 0.5) - last.pose.step) / advance
        let x = last.pose.x + u * (pose.x - last.pose.x)
        let y = last.pose.y + u * (pose.y - last.pose.y)
        let across = 15 * CityScale.kaijuScale / CityScale.groundTexelsPerWorldUnit * (near ? 1 : -1)
        let ahead = pose.stride
        let point = pose.heading < 0 ? CGPoint(x: x + across, y: y + ahead) : CGPoint(x: x + ahead, y: y + across)
        prints.append(Print(point: point, heading: pose.heading, at: last.at + Double(u) * (now - last.at)))
    }

    private var flushAt: TimeInterval?
    private var flushSource: CGPoint?
    private var flushingTrees: [Tree] = []

    func flushingTrees(near source: CGPoint, startedAt start: TimeInterval, woods: [Tree]) -> [Tree] {
        if let flushSource, hypot(flushSource.x - source.x, flushSource.y - source.y) < 3 { return flushingTrees }
        if let flushAt, abs(flushAt - start) < 0.01 { return flushingTrees }
        flushSource = source
        flushAt = start
        flushingTrees.removeAll(keepingCapacity: true)
        // Pick the nearest three distinct crowns within earshot. Do this
        // once per roar, not for every wingbeat and not only when on camera.
        for _ in 0..<3 {
            var choice: Tree?
            var closest: CGFloat = 58 * 58
            for tree in woods {
                let dx = tree.x - source.x, dy = tree.y - source.y
                let distance = dx * dx + dy * dy
                if distance < closest, !flushingTrees.contains(where: { hypot($0.x - tree.x, $0.y - tree.y) < 4 }) {
                    closest = distance
                    choice = tree
                }
            }
            guard let choice else { break }
            flushingTrees.append(choice)
        }
        return flushingTrees
    }
}

/// Shared by the flight's culling, hit bounds and sunlight projection. All
/// dimensions here are in the dragon stack's local coarse texels.
enum CityDragonScene {
    private static let sculptPitch =
        CGFloat(CityVoxelFantasy.skySculptDensity) * CityVoxelFantasy.dragonScale * CityFantasyFX.texel

    static func bounds(at anchor: CGPoint, angle: Int, rise: CGVector = CGVector(dx: 0, dy: -1)) -> CGRect {
        let axisX = CityVoxelStack.screenDirection(local: CGVector(dx: 1, dy: 0), angleStep: angle)
        let axisY = CityVoxelStack.screenDirection(local: CGVector(dx: 0, dy: 1), angleStep: angle)
        // Contract with the sculpt: nose at +34, tail at -52, sails at ±36,
        // horns at +39. Pad for the normalized ink fringe at either stride.
        let midX = anchor.x - 9 * axisX.dx * sculptPitch + 19.5 * rise.dx * sculptPitch
        let midY = anchor.y - 9 * axisX.dy * sculptPitch + 19.5 * rise.dy * sculptPitch
        let rx = (43 * abs(axisX.dx) + 36 * abs(axisY.dx) + 19.5 * abs(rise.dx)) * sculptPitch + 3
        let ry = (43 * abs(axisX.dy) + 36 * abs(axisY.dy) + 19.5 * abs(rise.dy)) * sculptPitch + 3
        return CGRect(x: midX - rx, y: midY - ry, width: 2 * rx, height: 2 * ry)
    }

    /// Same bucketed ray as the cached voxel cast. Move the stamp by the
    /// altitude term instead of rerasterizing each time the body heaves.
    static func shadowProjection(_ dragon: CityFantasyFrame.Dragon, lighting: CityLighting.Sample)
        -> (anchor: CGPoint, rise: CGVector) {
        let geometry = lighting.geometryKey
        let dx = CGFloat(geometry.shadowXQuarterUnits) / 40
        let dy = CGFloat(geometry.shadowYQuarterUnits) / 40
        return (IsoProjection.project(dragon.x + dx * dragon.z, dragon.y + dy * dragon.z),
                CGVector(dx: dx - dy, dy: (dx + dy) * IsoProjection.fy / IsoProjection.s))
    }

    static let swiftCount = 5

    static func swift(_ index: Int, around dragon: CityFantasyFrame.Dragon, time: TimeInterval)
        -> (point: CGPoint, angle: Int, beat: Int, altitude: CGFloat) {
        let clock = CGFloat(time)
        let omega = 0.64 + 0.055 * CGFloat(index % 3)
        let theta = clock * omega + CGFloat(index) * 2 * .pi / CGFloat(swiftCount)
        let c = cos(theta), s = sin(theta), forward = cos(dragon.heading), right = sin(dragon.heading)
        // Elongated orbit: birds pass underneath the wing on the inside
        // turn, then climb clear on the outside turn.
        let localX = -6.4 + 9.2 * c, localY = 14.8 * s
        let x = dragon.x + localX * forward - localY * right
        let y = dragon.y + localX * right + localY * forward
        let z = dragon.z - 3.5 + 1.2 * cos(theta + 0.7)
        let heading = dragon.heading + atan2(14.8 * c, 3.2 / omega - 9.2 * s)
        let beat = Int(((clock * 3.8 + CGFloat(index) * 0.57) * 4).rounded(.down)) & 3
        return (IsoProjection.project(x, y, z), CityVoxelStack.angleStep(heading: heading), beat, z)
    }

    static func drawSunbeams(context: inout GraphicsContext, at anchor: CGPoint,
                             lighting: CityLighting.Sample, daylight: Double) {
        let opacity = daylight * (0.11 + (1 - lighting.altitude) * 0.20)
        guard opacity > 0.025 else { return }
        let towardShade = CGFloat(-lighting.screenSide), down: CGFloat = 0.8
        let length = hypot(towardShade, down)
        let dx = towardShade / length, dy = down / length
        let gold = CityFantasyFX.color(0xFFDA94)
        let bands = [0.18, 0.48, 0.78, 1, 0.68, 0.35, 0.13].map { $0 * opacity }
        var beams = context
        beams.blendMode = .screen
        for (lane, reach, width) in [(-33.0, 68.0, 7.0), (-12.0, 54.0, 4.0), (25.0, 62.0, 9.0)] as [(CGFloat, CGFloat, CGFloat)] {
            let cx = anchor.x - dy * lane, cy = anchor.y + dx * lane
            let start = CGPoint(x: cx - dx * reach, y: cy - dy * reach)
            let end = CGPoint(x: cx + dx * reach, y: cy + dy * reach)
            let edge = CGVector(dx: -dy * width, dy: dx * width)
            CityPixelGrid.effect.fillShaft(&beams, from: start, to: end,
                                           near: CGVector(dx: edge.dx * 0.38, dy: edge.dy * 0.38),
                                           far: edge, color: gold, bands: bands)
        }
    }

    static func drawMotes(context: inout GraphicsContext, around dragon: CityFantasyFrame.Dragon, time: TimeInterval) {
        var dust = Path(), gleams = Path()
        let forward = cos(dragon.heading), right = sin(dragon.heading)
        for i in 0..<22 {
            let slot = time * 0.48 + Double(i) / 22
            let u = CGFloat(slot - floor(slot))
            let x = -1.6 - 11.4 * u
            let y = CGFloat(i % 2 == 0 ? 1 : -1) * (1.3 + 4.0 * u) + sin(CGFloat(i) * 2.4 + u * 5) * 1.7
            let z = dragon.z + 1.8 - 4.4 * u + 1.2 * cos(CGFloat(i) * 1.7 + u * 4)
            let point = IsoProjection.project(dragon.x + forward * x - right * y, dragon.y + right * x + forward * y, z)
            if i.isMultiple(of: 4), u < 0.68 {
                CityFantasyFX.addTexel(&gleams, point, 5)
            } else {
                CityFantasyFX.addTexel(&dust, point, 3)
            }
        }
        CityFantasyFX.fill(&context, dust, 0xF7BC62, 0.56)
        CityFantasyFX.fill(&context, gleams, 0xFFE5A2, 0.87)
    }
}

enum CityFairyGroveFX {
    static func insectActivity(glow: Double, night: Double) -> (butterflies: Double, fireflies: Double) {
        guard glow > 0 else { return (0, 0) }
        let t = max(0, min(1, (night - 0.30) / 0.40))
        let dusk = t * t * (3 - 2 * t)
        let activity = 0.52 + 0.48 * sqrt(glow)
        return (activity * (1 - dusk), activity * dusk)
    }

    static func drawInsects(context: inout GraphicsContext, center: CGPoint, glow: Double, night: Double, time: TimeInterval) {
        let activity = insectActivity(glow: glow, night: night)
        guard activity.butterflies > 0.02 || activity.fireflies > 0.02 else { return }
        let clock = CGFloat(time)
        if activity.butterflies > 0.02 {
            var amber = Path(), blue = Path(), body = Path()
            let b = CityFantasyFX.texel
            for i in 0..<5 {
                let seed = CGFloat(i)
                let a = seed * 2.4 + clock * (i.isMultiple(of: 2) ? 0.82 : -0.63)
                let r = 0.64 + 0.30 * sin(seed * 1.8 + clock * 1.1)
                let z = 0.62 + 0.32 * cos(clock * 1.7 + seed * 2.7)
                let p = IsoProjection.project(center.x + r * cos(a), center.y + r * sin(a), z)
                let width = (1.2 + 3.2 * abs(sin(clock * 16 + seed))) * b
                let left = CGPoint(x: p.x - width, y: p.y - b), right = CGPoint(x: p.x + width, y: p.y - b)
                if i.isMultiple(of: 2) {
                    CityFantasyFX.addTexel(&amber, left, 4)
                    CityFantasyFX.addTexel(&amber, right, 4)
                } else {
                    CityFantasyFX.addTexel(&blue, left, 4)
                    CityFantasyFX.addTexel(&blue, right, 4)
                }
                CityFantasyFX.addTexel(&body, p, 2)
            }
            CityFantasyFX.fill(&context, amber, 0xFFBF5C, activity.butterflies)
            CityFantasyFX.fill(&context, blue, 0x86DDEC, activity.butterflies)
            CityFantasyFX.fill(&context, body, 0x532F36, activity.butterflies)
        }
        if activity.fireflies > 0.02 {
            var dim = Path(), gleams = Path(), cores = Path()
            for i in 0..<10 {
                let seed = CGFloat(i)
                let a = seed * 2.4 + clock * 0.43
                let r = 0.66 + 0.40 * sin(clock * 0.73 + seed * 1.8)
                let z = 0.43 + 0.40 * (0.5 + 0.5 * sin(clock * 0.91 + seed))
                let p = IsoProjection.project(center.x + r * cos(a), center.y + r * sin(a), z)
                if sin(clock * 3.6 + seed * 2.3) > 0 {
                    CityFantasyFX.addTexel(&gleams, p, 7)
                    CityFantasyFX.addTexel(&cores, p, 4)
                } else {
                    CityFantasyFX.addTexel(&dim, p, 3)
                }
            }
            CityFantasyFX.fill(&context, gleams, 0xDDE982, 0.22 * activity.fireflies)
            CityFantasyFX.fill(&context, dim, 0xCFEA80, 0.58 * activity.fireflies)
            CityFantasyFX.fill(&context, cores, 0xF6FFA2, activity.fireflies)
        }
    }
}

/// Fixed river contours and seeded whitecap sites; only the current's short
/// strokes and the shore fog advance with time.
@MainActor
private struct CityAbyssWaterGeometry {
    struct Crest {
        let center: CGPoint
        let phase: CGFloat
        let length: CGFloat
        let lean: CGFloat
        let whitecap: Bool
    }

    let wet: Path
    let shelf: Path
    let channel: Path
    let trench: Path
    let bounds: CGRect

    init(recessed: Bool) {
        let z = recessed ? CityWaterline.surfaceZ : 0
        let stations = CityScape.riverStations
        let shore = recessed ? CityShoreline.bevelRun + 0.08 : 0.20
        func band(_ low: CGFloat, _ high: CGFloat, stepped: Bool = false) -> Path {
            func p(_ station: CityScape.RiverStation, _ ratio: CGFloat) -> CGPoint {
                let west = station.west + 0.20, east = station.east - shore
                return IsoProjection.project(station.x + west + (east - west) * ratio, station.y, z)
            }
            let points = stations.map { p($0, low) } + stations.reversed().map { p($0, high) }
            var path = Path()
            if stepped {
                CityPixelGrid.effect.addPolygon(&path, points)
            } else {
                path.addLines(points)
                path.closeSubpath()
            }
            return path
        }
        let shoreline = band(0, 1)
        shelf = shoreline
        channel = band(0.13, 0.85, stepped: recessed)
        trench = band(0.34, 0.74, stepped: recessed)
        bounds = shoreline.boundingRect
        var wet = shoreline
        wet.addPath(CityShoreline.islandLens(expand: recessed ? CityShoreline.islandSandStep + 0.36 : 0.30,
                                            z: recessed ? z / 2 : 0))
        self.wet = wet
    }

    static let recessed = CityAbyssWaterGeometry(recessed: true)
    static let flat = CityAbyssWaterGeometry(recessed: false)

    static let crests: [Crest] = {
        var crests: [Crest] = []
        crests.reserveCapacity(CityScape.riverStationCount * 3)
        for station in CityScape.riverStations.dropFirst().dropLast() {
            let count = CityScape.riverLagoonRange.contains(station.s) ? 10 : 2
            for index in 0..<count {
                let seed = UInt(bitPattern: cityStableByteHash("abyss-crest-\(Int(station.s * 600))-\(index)"))
                let s = station.s + CGFloat(seed % 13) * 0.001 - 0.006
                let half = CityScape.riverHalfWidth(s), east = half + CityScape.riverLagoonBulge(s)
                let u = 0.08 + CGFloat((seed >> 8) % 85) * 0.01
                let world = CityScape.riverPoint(s, lateral: -half + (half + east) * u)
                guard !CityRiverLife.isNearBridge(x: world.x, y: world.y) else { continue }
                crests.append(Crest(center: IsoProjection.project(world.x, world.y),
                                    phase: CGFloat((seed >> 16) % 100) * 0.15,
                                    length: 2.6 + CGFloat((seed >> 24) % 10) * 0.44,
                                    lean: CGFloat(Int((seed >> 29) % 9) - 4) * 0.23, whitecap: (seed >> 5) % 3 == 0))
            }
        }
        return crests.sorted { $0.center.x < $1.center.x }
    }()

    static func visibleCrests(in rect: CGRect) -> ArraySlice<Crest> {
        func lowerBound(_ x: CGFloat) -> Int {
            var low = 0, high = crests.count
            while low < high {
                let middle = (low + high) / 2
                if crests[middle].center.x < x { low = middle + 1 } else { high = middle }
            }
            return low
        }
        return crests[lowerBound(rect.minX)..<lowerBound(rect.maxX)]
    }
}

private enum CityAbyssGulls {
    static let scale: CGFloat = 0.62
    static let flightTime = 7.5
    static let count = 7
    static let keys = (0..<4).map { "fantasy.rlyeh.gull.\($0)" }

    static func stack(beat: Int) -> CityVoxelStack {
        var stack = CityVoxelStack()
        stack.box(-3, -1, 0, 6, 2, 2, 0xC6CDCB, material: .matte)
        stack.box(2, -1, 1, 2, 2, 2, 0xE5E7DF, material: .matte)
        stack.box(4, 0, 1, 2, 1, 1, 0xB3A482, material: .matte)
        stack.box(-5, -1, 0, 3, 2, 1, 0xABB6B6, material: .matte)
        let lift = [1, 3, 1, -2][beat]
        for side in [-1, 1] {
            for span in 0..<7 {
                let y = side == 1 ? span + 1 : -span - 2
                let z = lift * span / 5
                stack.box(1 - span / 2, y, z, span < 4 ? 3 : 2, 1, 1,
                          span > 4 ? 0x525F63 : 0xD0D9D6, material: .matte)
            }
        }
        return stack
    }
}

extension CityRenderer {
    func clipAbyssWater(_ context: inout GraphicsContext) {
        let geometry = renderStyle == .voxel ? CityAbyssWaterGeometry.recessed : .flat
        context.clip(to: geometry.wet, style: FillStyle(eoFill: true))
    }

    func drawAbyssWater(context: inout GraphicsContext, cthulhu: CityFantasyFrame.Cthulhu, time: TimeInterval,
                        sample: CityPalette.Sample, wind: Double, visible: CGRect) {
        let voxel = renderStyle == .voxel
        let geometry = voxel ? CityAbyssWaterGeometry.recessed : .flat
        guard visible.intersects(geometry.bounds.insetBy(dx: -12, dy: -12)) else { return }
        let risen = cthulhu.stage == .risen
        let power = risen ? 1.0 : 0.76
        var surface = context
        clipAbyssWater(&surface)
        // A silted shelf and submerged trench, not a color filter over land.
        surface.fill(geometry.shelf, with: .color(nightified(RGB(r: 49, g: 82, b: 77), sample: sample).opacity(0.91 * power)))
        surface.fill(geometry.channel, with: .color(nightified(RGB(r: 19, g: 44, b: 43), sample: sample).opacity(0.92 * power)))
        surface.fill(geometry.trench, with: .color(nightified(RGB(r: 9, g: 25, b: 24), sample: sample).opacity(0.88 * power)))

        let drop = voxel ? CityWaterline.screenDrop : 0
        let drift = CGFloat(time * (0.9 + 0.7 * wind))
        var breaking = Path(), ripple = Path(), trough = Path()
        for crest in CityAbyssWaterGeometry.visibleCrests(in: visible) {
            let p = CGPoint(x: crest.center.x, y: crest.center.y + drop)
            guard visible.contains(p) else { continue }
            let cycle = drift + crest.phase
            let roll = sin(cycle)
            let x = p.x + 1.1 * roll, y = p.y + 0.7 * cos(cycle)
            let l = crest.length * (0.87 + 0.13 * roll)
            let dy = crest.lean
            let grid = CityPixelGrid.detail
            grid.addQuadratic(&trough, from: CGPoint(x: x - l * 0.46, y: y + 1.04),
                              control: CGPoint(x: x, y: y + 0.75 + dy * 0.5),
                              to: CGPoint(x: x + l * 0.54, y: y + 1.04 + dy), cells: 2, chords: 2)
            let cap = (crest.whitecap || roll > 0.66) && roll > (risen ? -0.35 : 0.22)
            if cap {
                grid.addQuadratic(&breaking, from: CGPoint(x: x - l * 0.5, y: y),
                                  control: CGPoint(x: x - l * 0.21, y: y - 0.55),
                                  to: CGPoint(x: x + l * 0.12, y: y + dy * 0.6), chords: 2)
                grid.addLine(&breaking, from: CGPoint(x: x + l * 0.28, y: y + dy * 0.64),
                             to: CGPoint(x: x + l * 0.5, y: y + dy))
            } else {
                grid.addQuadratic(&ripple, from: CGPoint(x: x - l * 0.43, y: y),
                                  control: CGPoint(x: x - l * 0.01, y: y - 0.38 + dy * 0.5),
                                  to: CGPoint(x: x + l * 0.36, y: y + dy), chords: 2)
            }
        }
        CityFantasyFX.fill(&surface, trough, 0x051614, 0.56 * power)
        CityFantasyFX.fill(&surface, ripple, 0x91A6A3, 0.36 * power)
        CityFantasyFX.fill(&surface, breaking, 0xD9E3DE, 0.73 * power)
    }

    private func enqueueAbyssMonoliths(_ rocks: [CityAbyssMonolith], queue: inout CityLiveQueue,
                                       context: inout GraphicsContext, caster: CityRenderer, viewport: CGRect,
                                       hitSink: CitySceneHitSink?) {
        let bodyCull = viewport.insetBy(dx: -24, dy: -24)
        var shadowSurface = context
        var clipped = false
        let z = CityWaterline.surfaceZ
        for (index, rock) in rocks.enumerated() {
            let c = rock.center
            let rect = rock.footprint
            let box = CityWorldBox(x: rect.minX, y: rect.minY, w: rect.width, d: rect.height, z0: z, z1: z + rock.height)
            guard bodyCull.intersects(box.projectedBounds) else { continue }
            let origin = IsoProjection.project(c.x, c.y, z)
            let shape = CityAbyssBasalt.shapes[rock.variant]
            if !clipped {
                clipAbyssWater(&shadowSurface)
                clipped = true
            }
            caster.drawVoxelShadow(context: &shadowSurface, key: rock.stackKey, at: origin,
                                   scale: CityAbyssBasalt.scale, build: shape.stack)
            let hit = hitSink.map { _ in
                CitySceneEntity(id: "abyss-monolith-\(index)", anchor: .init(x: c.x, y: c.y, z: z),
                                sortKey: box.centroidKey, box: box, hitTarget: .abyssMonolith)
            }
            queue.enqueue(.init(sortKey: box.centroidKey, box: box)) { [self] ctx in
                var context = ctx
                drawVoxel(context: &context, key: rock.stackKey, at: origin, surfaceZ: z, scale: CityAbyssBasalt.scale,
                          nearbyLights: false, hitSink: hitSink, hit: hit, build: shape.stack)
            }
        }
    }

    /// The lagoon colony takes flight away from the same disturbances as the
    /// inland flocks. The undisturbed shore has no circling gull overlay.
    func enqueueAbyssGulls(queue: inout CityLiveQueue, site: CGPoint, sources: [CGPoint], elapsed: TimeInterval,
                           seen: (CGFloat, CGFloat, CGFloat) -> Bool) {
        guard !reduceMotion, elapsed >= 0, elapsed < CityAbyssGulls.flightTime,
              let panic = Self.wildlifePanic(at: site, sources: sources, radius: 95) else { return }
        let origin = CityFantasyLayout.riverCoordinates(site).s
        for index in 0..<CityAbyssGulls.count {
            let age = elapsed - Double(index) * 0.115
            guard age > 0 else { continue }
            let s = origin + CGFloat(index - 3) * 0.009
            let shore = CityScape.riverHalfWidth(s) + CityScape.riverLagoonBulge(s)
            let start = CityScape.riverPoint(s, lateral: shore + 0.15 * CGFloat(index % 3))
            let heading = panic.heading + CGFloat(index - 3) * 0.2
            let speed = (1.65 + 0.22 * CGFloat(index % 3)) * (0.65 + 0.55 * panic.strength)
            let vx = cos(heading) * speed, vy = sin(heading) * speed
            let x = start.x + vx * CGFloat(age), y = start.y + vy * CGFloat(age)
            let z = CGFloat(0.25 + 6.5 * (1 - exp(-age * 0.64)) + age * 0.55)
            guard seen(x, y, z) else { continue }
            let point = IsoProjection.project(x, y, z)
            let beat = Int(age * 8 + Double(index)) & 3
            let angle = CityVoxelStack.angleStep(heading: heading)
            let opacity = min(1, age * 4, (CityAbyssGulls.flightTime - elapsed) * 0.8)
            queue.enqueue(CitySceneEntity(
                id: "abyss-gull-\(index)", layer: .aerial, anchor: CityWorldAnchor(x: x, y: y, z: z),
                sortKey: IsoProjection.sortKey(x: x, y: y),
                projectedVisualBounds: CGRect(x: point.x - 5, y: point.y - 4, width: 10, height: 8)
            )) { [self] ctx in
                var bird = ctx
                bird.opacity *= opacity
                drawVoxel(context: &bird, key: CityAbyssGulls.keys[beat], at: point, angle: angle, surfaceZ: z,
                          scale: CityAbyssGulls.scale, nearbyLights: false) { CityAbyssGulls.stack(beat: beat) }
            }
        }
    }

    /// A short wake on the lee side of a rising tentacle, never a ring.
    func drawAbyssLeeWash(context: inout GraphicsContext, at foot: CGPoint, time: Double, phase: CGFloat) {
        let shift = 0.65 * sin(CGFloat(time) * 1.7 + phase)
        var foam = Path()
        CityPixelGrid.detail.addLine(&foam, from: CGPoint(x: foot.x + shift - 2.3, y: foot.y + 1.8),
                                     to: CGPoint(x: foot.x + shift + 0.9, y: foot.y + 1.3))
        CityPixelGrid.detail.addLine(&foam, from: CGPoint(x: foot.x + shift + 2.0, y: foot.y + 1.2),
                                     to: CGPoint(x: foot.x + shift + 3.3, y: foot.y + 0.9))
        CityFantasyFX.fill(&context, foam, 0xD1DBD6, 0.69)
    }

    func drawAbyssShoreFog(context: inout GraphicsContext, cthulhu: CityFantasyFrame.Cthulhu, time: TimeInterval,
                          wind: Double, visible: CGRect) {
        let originS = CityFantasyLayout.riverCoordinates(cthulhu.site).s
        let power = cthulhu.stage == .risen ? 1.0 : 0.62
        let mist = Color(red: 0.72, green: 0.80, blue: 0.78)
        let visible = visible.insetBy(dx: -46, dy: -16)
        for index in 0..<10 {
            let phase = CGFloat(time * 0.34 + Double(index) * 1.22)
            let side: CGFloat = index.isMultiple(of: 3) ? -1 : 1
            let s = originS + CGFloat(index - 4) * 0.024 + sin(phase) * 0.012
            guard (0.04...0.96).contains(s) else { continue }
            func bankPoint(_ s: CGFloat) -> CGPoint {
                let bulge = side > 0 ? CityScape.riverLagoonBulge(s) : 0
                let offset = side * (CityScape.riverHalfWidth(s) + bulge - 0.6 + cos(phase) * CGFloat(0.7 + wind))
                let p = CityScape.riverPoint(s, lateral: offset)
                return IsoProjection.project(p.x, p.y, 0.22 + sin(phase) * 0.12)
            }
            let c = bankPoint(s)
            guard visible.contains(c) else { continue }
            let a = bankPoint(s - 0.025), b = bankPoint(s + 0.025)
            let dx = b.x - a.x, dy = b.y - a.y
            let length = max(1, hypot(dx, dy))
            let ux = dx / length, uy = dy / length
            let run = 16 + CGFloat(index % 4) * 5 + 2 * sin(phase)
            let loft = 3.4 + CGFloat(index % 3) * 1.1 + 0.8 * cos(phase)
            func p(_ along: CGFloat, _ cross: CGFloat) -> CGPoint {
                CGPoint(x: c.x + ux * along - uy * cross, y: c.y + uy * along + ux * cross)
            }
            let alpha = power * (0.44 + 0.08 * Double(cos(phase)))
            var fringe = Path(), wisps = Path()
            for knot in -6...6 {
                let u = CGFloat(knot) / 7
                let q = p(u * run, 1.7 * sin(phase + u * 6))
                let span = loft * (1 - 0.7 * abs(u))
                CityFantasyFX.addBillow(&fringe, q, span * 1.8 / CityFantasyFX.texel)
                let glint = p(u * run + 2, 0.7 * sin(phase + u * 6))
                CityFantasyFX.addBillow(&wisps, glint, span * 0.94 / CityFantasyFX.texel)
            }
            context.fill(fringe, with: .color(mist.opacity(alpha * 0.47)))
            context.fill(wisps, with: .color(mist.opacity(alpha * 0.54)))
        }
    }
}

// MARK: - Roof events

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
                       sample: CityPalette.Sample, time: Double, wind: Double) {
        var point = IsoProjection.project(anchor.x, anchor.y, anchor.z)
        if let failure {
            // A local service marker remains legible under Reduce Motion.
            // Only the brief discharge animates; no smoke or power loss.
            var marker = context
            marker.opacity *= failure.strength
            if voxelFrame != nil {
                drawVoxel(context: &marker, key: "roof.service.\(failure.arc)", at: point,
                          surfaceZ: anchor.z, nearbyLights: false) { CityVoxelRuins.serviceBeacon(arc: failure.arc) }
            } else {
                drawRuinStamp(context: &marker, key: "roof.service.\(failure.arc)", at: point, sample: sample) {
                    CityVoxelRuins.serviceBeacon(arc: failure.arc)
                }
            }
            return
        }
        if voxelFrame != nil {
            drawVoxel(context: &context, key: "roof.cooler", at: point, surfaceZ: anchor.z, nearbyLights: false,
                      build: Self.coolingStack)
            point.y -= 25 * CityFantasyFX.texel
        }
        let rise: CGFloat = 14
        let seed = Double(anchor.x * 0.67 + anchor.y * 0.31)
        let phase = reduceMotion ? 0.06 : time * 0.31 + seed
        for i in 0..<9 {
            let cycle = phase + Double(i) / 9
            let u = cycle - floor(cycle)
            let x = point.x + (1 + 4 * wind) * u * u + sin(seed + u * 8) * (0.35 + u)
            let y = point.y - rise * u
            var cloud = Path()
            CityFantasyFX.addBillow(&cloud, CGPoint(x: x, y: y), 8 + 16 * u)
            let color: UInt32 = i % 2 == 0 ? 0xE4EFF1 : 0xFFF6DD
            CityFantasyFX.fill(&context, cloud, color, 0.68 * (1 - u))
        }
    }
}
