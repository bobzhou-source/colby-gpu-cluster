import SwiftUI

/// Crisp texel-grid FX for the Wave 8 fantasy vignettes. Every particle is a
/// whole number of ground texels (1/36 world unit) snapped to that grid, so
/// motes, sparks and emotes read as pixel art at any camera zoom.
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
                shadows.move(to: p(u, depth: 0.15))
                shadows.addQuadCurve(to: p(u + run, depth: 0.15), control: p(u + run * 0.54, depth: 0.07))
                if wave % 3 != 1 {
                    eddies.move(to: p(u + 0.01, depth: 0))
                    eddies.addQuadCurve(to: p(u + run, depth: 0), control: p(u + run * 0.6, depth: -0.04))
                }
                if (wave + arm) % 3 == 1 {
                    foam.move(to: p(u + 0.04, depth: -0.045))
                    foam.addLine(to: p(u + 0.091, depth: -0.045))
                }
            }
        }
        context.stroke(shadows, with: .color(color(0x071716).opacity(0.68 * strength)), lineWidth: 2.2)
        context.stroke(eddies, with: .color(color(0x9FB5B0).opacity(0.62 * strength)), lineWidth: 1.15)
        context.stroke(foam, with: .color(color(0xD9E2DE).opacity(0.78 * strength)), lineWidth: 0.84)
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

    private nonisolated static let meteorAcceleration = 1.35
    /// Even distances down the trail, with emission times that follow the accelerating head.
    private static let meteorSmokePuffs: [(along: CGFloat, emittedAt: TimeInterval)] = (0..<56).map { index in
        let arc = Double(index) / 56
        return (CGFloat(arc), pow(arc, 1 / meteorAcceleration) * CityFantasyDirector.meteorFallDuration)
    }

    /// The meteor's world position while falling: a long diagonal from the
    /// upper-left sky down onto the crater site.
    nonisolated static func meteorPosition(site: CGPoint, fall: Double) -> (x: CGFloat, y: CGFloat, z: CGFloat) {
        let u = CGFloat(pow(min(max(fall, 0), 1), meteorAcceleration))
        return (site.x - 31 * (1 - u), site.y + 16 * (1 - u), 42 * (1 - u))
    }

    private func meteorPosition(site: CGPoint, fall: Double) -> (x: CGFloat, y: CGFloat, z: CGFloat) {
        Self.meteorPosition(site: site, fall: fall)
    }

    func enqueueFantasy(
        queue: inout CityLiveQueue, context: inout GraphicsContext, caster: CityRenderer,
        frame state: CityFrameState, plan: CityRenderPlan, date: Date, sample: CityPalette.Sample,
        golemPose: CityIsometricTitanGeometry, golemOffset: CGSize, titanWake: Double,
        titanWinking: Bool, titanVisible: Bool, creatureHistory: CityCreaturePresentation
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
                CityFairyGroveFX.drawInsects(context: &ctx, center: c, glow: fairy.glow, night: sample.night, time: time)
            }
        }

        // Meteor strike and crystal crater.
        if let meteor = f.meteor {
            let site = meteor.site
            let origin = IsoProjection.project(site.x, site.y, 0)
            let sortKey = IsoProjection.sortKey(x: site.x, y: site.y)
            if meteor.reentrySmoke > 0.03 {
                let first = meteorPosition(site: site, fall: 0)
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
                            CityFantasyFX.addTexel(&coal, point, size)
                            CityFantasyFX.addTexel(&ash, CGPoint(x: point.x + size * CityFantasyFX.texel * 0.30,
                                                                 y: point.y - size * CityFantasyFX.texel * 0.24),
                                                   (size * 0.68).rounded())
                        }
                        CityFantasyFX.fill(&context, coal, 0x483D49, 0.68 * meteor.reentrySmoke)
                        CityFantasyFX.fill(&context, ash, 0x8B7F82, 0.50 * meteor.reentrySmoke)
                    }
                }
            }
            if let fall = meteor.fall {
                let p = meteorPosition(site: site, fall: fall)
                if seen(p.x, p.y, p.z) {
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
                            CityFantasyFX.addTexel(&cloud, point, size)
                            let offset = CityFantasyFX.texel * size
                            let edge = CGPoint(x: point.x - offset * 0.22, y: point.y - offset * 0.20)
                            CityFantasyFX.addTexel(&steam, edge, (size * 0.76).rounded())
                            if u < 0.52 {
                                CityFantasyFX.addTexel(&lit, edge, (size * 0.44).rounded())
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

        enqueueEldritch(queue: &queue, context: &context, caster: caster, frame: f,
                        flushElapsed: state.riverAvoidance?.elapsed, seen: seen)

        enqueueGolemTerrace(queue: &queue, context: &context, caster: caster, frame: f.golem,
                            visible: plan.visibleRect, date: date, pose: golemPose, offset: golemOffset,
                            wake: titanWake, winking: titanWinking, titanVisible: titanVisible, history: creatureHistory)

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
        frame f: CityFantasyFrame, flushElapsed: TimeInterval?, seen: (CGFloat, CGFloat, CGFloat) -> Bool
    ) {
        if let cthulhu = f.cthulhu {
            enqueueAbyssMonoliths(cthulhu.monoliths, queue: &queue, context: &context, caster: caster, seen: seen)
            if let flushElapsed { enqueueAbyssGulls(queue: &queue, site: cthulhu.site, elapsed: flushElapsed, seen: seen) }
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
                // Fragments of the bow wave peel off each shoulder.
                var foam = Path()
                let reach = IsoProjection.s * (risen ? 2.45 : 1.65)
                for k in 0..<7 {
                    let lane = (CGFloat(k) - 3) / 3
                    let x = origin.x + lane * reach
                    let y = origin.y + (1 - abs(lane)) * 2.4 + (risen ? 4.3 : 2.4)
                        + 0.55 * sin(CGFloat(cthulhu.clock) * 2.2 + CGFloat(k) * 1.7)
                    let length = CGFloat(2 + k % 3)
                    foam.move(to: CGPoint(x: x - length, y: y))
                    foam.addLine(to: CGPoint(x: x + length * 0.35, y: y - abs(lane)))
                }
                context.stroke(foam, with: .color(CityFantasyFX.color(0xD6E1DD).opacity(0.72)), lineWidth: 1.1)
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
                          surfaceZ: king.z, scale: scale, nearbyLights: false, build: build)
                drawVoxel(context: &context, key: CityVoxelEldritch.yellowSignKey, at: sign, angle: angle,
                          surfaceZ: signZ, scale: scale, nearbyLights: false, build: CityVoxelEldritch.yellowSign)
            }
        }
    }
}
