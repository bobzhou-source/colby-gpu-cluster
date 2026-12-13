import AppKit
import SwiftUI

extension CityRenderer {
    // MARK: - Backdrop

    private static let starPositions: [(x: CGFloat, y: CGFloat, radius: CGFloat)] = (0..<46).map { index in
        let hash = UInt(bitPattern: Self.byteHash("atlas-star-\(index)"))
        return (CGFloat(hash % 997) / 997, CGFloat((hash >> 10) % 991) / 991,
                0.0011 + CGFloat((hash >> 20) % 3) * 0.0005)
    }

    private static var cachedStarTwinkles = (step: Int.min, values: [Double](repeating: 0, count: starPositions.count))

    private static let backdropCloudKeys = ["weather.cloud.storm", "weather.cloud.active", "weather.cloud.calm"]
    private static let backdropCloudRows: [(seed: Double, y: CGFloat, pace: Double, scale: CGFloat, opacity: Double)] = [
        (0.14, 0.10, 0.85, 0.85, 0.80),
        (0.78, 0.14, 1.05, 0.95, 0.85),
        (0.34, 0.22, 0.95, 0.75, 0.72),
    ]

    /// The sheet behind the plate. A bokashi wash runs from the hour's
    /// zenith pigment to bare paper by mid-frame, so the land sits on paper
    /// like a printed map rather than hovering in a gradient.
    func drawBackdrop(
        context: inout GraphicsContext,
        size: CGSize,
        sample: CityPalette.Sample,
        date: Date = Date(timeIntervalSinceReferenceDate: 0),
        tier: WeatherTier = .calm,
        wind: Double = ClusterMood.calm.wind,
        cloudTravel: Double? = nil
    ) {
        // The lower sheet stays close to bare paper at every daylight hour;
        // only the band behind the far rim takes the hour's pigment.
        let sheet = Self.mixed(sample.skyHorizon, CalmCityStyle.paper, 0.78 * (1 - sample.night))
        context.fill(
            Path(CGRect(origin: .zero, size: size)),
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: sample.skyTop.color, location: 0),
                    .init(color: Self.mixed(sample.skyTop, sample.skyHorizon, 0.58).color, location: 0.22),
                    .init(color: sample.skyHorizon.color, location: 0.44),
                    .init(color: sheet.color, location: 0.7),
                    .init(color: sheet.color, location: 1),
                ]),
                startPoint: .zero,
                endPoint: CGPoint(x: 0, y: size.height)
            )
        )
        let unit = min(size.width, size.height)
        let pixelArtActive = spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0
        let time = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        let celestialVisibility = CityWeatherFX.celestialVisibility(tier: tier)
        let travel = reduceMotion ? 0 : cloudTravel ?? time * CityWeatherFX.cloudDriftSpeed(wind: wind)
        if sample.night > 0.3 {
            let step = Int(floor(time * 8))
            if Self.cachedStarTwinkles.step != step {
                Self.cachedStarTwinkles.step = step
                for index in Self.starPositions.indices {
                    Self.cachedStarTwinkles.values[index] = CityWeatherFX.starTwinkle(index: index, time: Double(step) / 8)
                }
            }
            let strength = 0.62 * min(1, (sample.night - 0.3) / 0.5) * celestialVisibility
            let pigment = CalmCityStyle.moon.color
            for (index, star) in Self.starPositions.enumerated() {
                let x = star.x * size.width, y = star.y * size.height * 0.46
                let r = unit * star.radius
                let fade = 1 - Double(star.y) * 0.6
                let starRect = CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)
                context.fill(
                    pixelArtActive ? Path(starRect) : Path(ellipseIn: starRect),
                    with: .color(pigment.opacity(strength * fade * Self.cachedStarTwinkles.values[index]))
                )
            }
        }
        if let cloudKey = reactiveCloudSpriteKey(tier: tier) {
            drawReactiveCloudSprites(
                cloudKey: cloudKey,
                context: &context,
                size: size,
                sample: sample,
                time: time,
                travel: travel,
                tier: tier
            )
        } else {
            // Suyari-gasumi: stepped mist, each bank a stack of touching bars
            // fused into one flat shape. It takes the horizon pigment, so it is
            // paper by day, amber at golden hour, and a paler indigo at night.
            let wash = Self.mixed(sample.skyHorizon, sample.night > 0.5 ? CalmCityStyle.lavender : CalmCityStyle.paper, 0.35)
            let mist = Self.mixed(wash, CalmCityStyle.ink, (1 - celestialVisibility) * 0.44)
            let bar = unit * 0.0105
            var fog = Path()
            for (index, bank) in Self.backdropMistBanks.enumerated() {
                let x = CityWeatherFX.wrappedCloudX(seed: bank.x, travel: travel * (0.85 + 0.1 * Double(index)), padding: 0.52)
                for (row, piece) in bank.bars.enumerated() {
                    fog.addRoundedRect(
                        in: CGRect(
                            x: size.width * (CGFloat(x) + piece.dx),
                            y: size.height * bank.y + CGFloat(row) * bar,
                            width: size.width * piece.w,
                            height: bar + 0.5
                        ),
                        cornerSize: CGSize(width: bar / 2, height: bar / 2)
                    )
                }
            }
            context.fill(fog, with: .color(mist.color.opacity(0.74 - 0.5 * sample.night + 0.1 * (1 - celestialVisibility))))
        }
        drawSheetKey(context: &context, size: size, sample: sample)
        if sample.t > 0.25 && sample.t < 0.75 {
            drawCelestialBody(context: &context, size: size, sample: sample, pixelStepped: pixelArtActive)
            return
        }
        // The moon prints only once the sky has gone to indigo, so it never
        // shows as a pale disc against the dusk wash.
        let presence = min(1, max(0, (sample.night - 0.3) / 0.3)) * celestialVisibility
        if presence > 0 {
            let diameter = unit * 0.11
            let position = CityLighting.celestialPosition(palette: sample)
            let center = CGPoint(x: size.width * position.x, y: size.height * position.y)
            if pixelArtActive {
                let pixelSize = max(2.0, (diameter / 14.0).rounded())
                let moonPath = Self.pixelDiscPath(center: center, diameter: diameter, pixelSize: pixelSize)
                context.fill(moonPath, with: .color(CalmCityStyle.moon.color.opacity(0.86 * presence)))
            } else {
                let disc = CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter)
                context.fill(Path(ellipseIn: disc), with: .color(CalmCityStyle.moon.color.opacity(0.86 * presence)))
            }
        }
    }

    private static let backdropMistBanks: [(x: Double, y: CGFloat, bars: [(dx: CGFloat, w: CGFloat)])] = [
        (-0.04, 0.150, [(0.10, 0.20), (0.0, 0.36), (0.05, 0.24), (0.16, 0.10)]),
        (0.60, 0.080, [(0.0, 0.22), (0.05, 0.46), (0.12, 0.20)]),
        (0.76, 0.262, [(0.05, 0.30), (0.0, 0.18)]),
    ]

    private func reactiveCloudSpriteKey(tier: WeatherTier) -> String? {
        switch tier {
        case .surge, .storm:
            spriteAtlas.firstAvailableKey(Self.backdropCloudKeys)
        case .active:
            spriteAtlas.firstAvailableKey(["weather.cloud.active", "weather.cloud.calm"])
        case .calm:
            spriteAtlas.firstAvailableKey(["weather.cloud.calm"])
        }
    }

    private func drawReactiveCloudSprites(
        cloudKey: String,
        context: inout GraphicsContext,
        size: CGSize,
        sample: CityPalette.Sample,
        time: TimeInterval,
        travel: Double,
        tier: WeatherTier
    ) {
        guard size.width > 0 else { return }
        // Every tier uses the same wrap span, so changing the cloud art
        // doesn't move a bank to a new phase.
        let cloudWidth = Self.backdropCloudKeys.reduce(CGFloat.zero) { width, key in
            max(width, spriteAtlas.projectedSpriteBounds(key: key, at: .zero)?.width ?? 0)
        }
        let padding = max(0.12, Double(cloudWidth / size.width))
        let nightOpacity = tier >= .surge ? 0.62 : 0.42
        for (idx, row) in Self.backdropCloudRows.enumerated() {
            let x = size.width * CGFloat(CityWeatherFX.wrappedCloudX(seed: row.seed, travel: travel * row.pace, padding: padding))
            let y = size.height * row.y
            let effectiveOpacity = row.opacity * (1.0 - sample.night) + nightOpacity * sample.night
            _ = spriteAtlas.drawAnySprite(
                key: cloudKey,
                context: &context,
                at: CGPoint(x: x, y: y),
                flipX: idx % 2 == 1,
                time: time,
                phaseOffset: Double(idx) * 1.3,
                reduceMotion: reduceMotion,
                sample: sample,
                litFraction: tier >= .surge ? 0.8 : 0.15,
                opacity: effectiveOpacity,
                scaleMultiplier: row.scale
            )
        }
    }

    /// All floating pieces (including their hit boxes and emitters) use the
    /// same lift. The retained ground shadow uses the settled base height.
    func liveCivicIslandFloatZ(for plot: CityPlot, time: TimeInterval) -> CGFloat {
        let base = civicIslandFloatZ(for: plot)
        guard !reduceMotion else { return base }
        let load = Double(plot.cpuBucket ?? 0) / 4
        let phase = Double(plot.x * 0.13 + plot.y * 0.21)
        return base + CGFloat(0.23 * (1 - 0.80 * load) * sin(time * 0.85 + phase))
    }

    private static let chasmMistKeys = ["chasm.mist.0", "chasm.mist.1"]
    private static let chasmMistBanks: [(x: Double, y: CGFloat, pace: Double, scale: CGFloat, flip: Bool)] =
        (0..<9).map { index in
            let row = index / 3, column = index % 3
            let hash = UInt(bitPattern: Self.byteHash("chasm-cloud-bank-\(row)-\(column)"))
            return (
                (Double(column) + 0.5 + (Double(hash % 47) / 47 - 0.5) * 0.46) / 3,
                0.22 + 0.62 * (CGFloat(row) + 0.5) / 3,
                0.54 + 0.20 * Double(row), 1.0 + CGFloat((hash >> 12) % 5) * 0.1,
                (hash >> 16) % 2 == 1
            )
        }

    private static let chasmMistMaxScale = chasmMistBanks.reduce(1) { max($0, $1.scale) }

    private static let chasmMistStamp: (body: Path, shadow: Path, highlight: Path) = {
        var body = Path(), shadow = Path(), highlight = Path()
        for lobe in 0..<4 {
            let hash = UInt(bitPattern: Self.byteHash("chasm-mist-lobe-\(lobe)"))
            let x = CGFloat(lobe * 20 - 30), y = CGFloat(Int(hash % 5) - 2) * 2
            let rx = CGFloat(17 + (hash >> 6) % 15), ry = CGFloat(6 + (hash >> 12) % 5)
            for dy in stride(from: -ry + 1, to: ry, by: 2) {
                let half = (rx * sqrt(1 - dy * dy / (ry * ry)) / 2).rounded() * 2
                let rect = CGRect(x: x - half, y: y + dy, width: half * 2, height: 2)
                body.addRect(rect)
                if dy > ry * 0.28 { shadow.addRect(rect.offsetBy(dx: 2, dy: 2)) }
                if dy < -ry * 0.42 { highlight.addRect(rect.insetBy(dx: 2, dy: 0)) }
            }
        }
        return (body, shadow, highlight)
    }()

    func drawChasmMist(context: inout GraphicsContext, chasm: CGRect, visibleRect: CGRect,
                       sample: CityPalette.Sample, travel: Double) {
        let interior = chasm.insetBy(dx: 0.23, dy: 0.23)
        guard !interior.isEmpty else { return }
        let nw = IsoProjection.project(interior.minX, interior.minY)
        let ne = IsoProjection.project(interior.maxX, interior.minY)
        let se = IsoProjection.project(interior.maxX, interior.maxY)
        let sw = IsoProjection.project(interior.minX, interior.maxY)
        let width = ne.x - sw.x, height = se.y - nw.y
        let rect = CGRect(x: sw.x, y: nw.y, width: width, height: height)
        guard rect.intersects(visibleRect) else { return }
        let clip = Path { path in
            path.addLines([nw, ne, se, sw])
            path.closeSubpath()
        }
        var mist = context
        mist.clip(to: clip)
        let opacity = 0.66 - 0.30 * sample.night
        let firstKey = spriteAtlas.firstAvailableKey(Self.chasmMistKeys)
        let secondKey = spriteAtlas.hasSprite(key: "chasm.mist.1") ? "chasm.mist.1" : firstKey
        var radiusX: CGFloat = 88
        var radiusY: CGFloat = 22
        for key in Self.chasmMistKeys {
            guard let bounds = spriteAtlas.projectedSpriteBounds(key: key, at: .zero) else { continue }
            radiusX = max(radiusX, max(-bounds.minX, bounds.maxX) * Self.chasmMistMaxScale)
            radiusY = max(radiusY, max(-bounds.minY, bounds.maxY) * Self.chasmMistMaxScale)
        }
        let visible = visibleRect.insetBy(dx: -radiusX, dy: -radiusY)
        let padding = Double(radiusX / width)
        let stamp = Self.chasmMistStamp
        let body = nightified(Self.mixed(CalmCityStyle.paper, sample.skyHorizon, 0.45), sample: sample, attenuation: 0.42)
        let shade = nightified(Self.mixed(sample.skyTop, CalmCityStyle.lavender, 0.45), sample: sample, attenuation: 0.48)
        let rim = nightified(Self.mixed(CalmCityStyle.paper, sample.skyHorizon, 0.15), sample: sample, attenuation: 0.36)
        for (index, bank) in Self.chasmMistBanks.enumerated() {
            let x = CityWeatherFX.wrappedCloudX(seed: bank.x, travel: travel * bank.pace, padding: padding)
            let point = CGPoint(x: rect.minX + CGFloat(x) * width, y: rect.minY + bank.y * height)
            guard visible.contains(point) else { continue }
            if let key = index.isMultiple(of: 2) ? firstKey : secondKey,
               spriteAtlas.drawStaticSprite(key: key, context: &mist, at: point, sample: sample, litFraction: 0.15,
                                           opacity: opacity, scaleMultiplier: bank.scale, flipX: bank.flip) {
                continue
            }
            var cloud = mist
            cloud.translateBy(x: point.x, y: point.y)
            cloud.scaleBy(x: bank.flip ? -bank.scale : bank.scale, y: bank.scale)
            cloud.fill(stamp.shadow, with: .color(shade.opacity(opacity * 0.48)))
            cloud.fill(stamp.body, with: .color(body.opacity(opacity * 0.65)))
            cloud.fill(stamp.highlight, with: .color(rim.opacity(opacity * 0.56)))
        }
    }

    func lightningTargets(mood: ClusterMood, plan: CityRenderPlan, camera: CityCamera, size: CGSize,
                          kaiju: CityWhimsy.KaijuPose, titan: CGRect, time: TimeInterval) -> (CGFloat?, CGFloat?) {
        func visibleX(_ projected: CGPoint) -> CGFloat? {
            let point = camera.apply(projected)
            guard CGRect(origin: .zero, size: size).contains(point) else { return nil }
            return point.x
        }
        var hotX: CGFloat?
        var hottest = -Double.infinity
        for plot in plan.visiblePlots {
            guard let node = mood.nodesByPlotID[plot.id], node.isHot,
                  let x = visibleX(IsoProjection.project(plot.x + plot.w / 2, plot.y + plot.d / 2)) else { continue }
            let temperature = mood.slotTelemetry(plotID: plot.id)?.temperatureCelsius ?? node.temperatureCelsius ?? 0
            if temperature > hottest {
                hotX = x
                hottest = temperature
            }
        }
        let monster = visibleX(IsoProjection.project(kaiju.x, kaiju.y, 2))
        let golem = visibleX(CGPoint(x: titan.midX, y: titan.midY))
        if let hotX {
            let preferGolem = CityWeatherFX.lightningPrefersTitan(time: time)
            return (hotX, preferGolem ? golem ?? monster : monster ?? golem)
        }
        return (monster ?? golem, monster == nil ? nil : golem)
    }

    /// The plate's printed key in the lower-right margin: one pigment square
    /// per node state, set in the sheet's own ink. The land covers it once
    /// the reader zooms past the province plate.
    private func drawSheetKey(context: inout GraphicsContext, size: CGSize, sample: CityPalette.Sample) {
        guard size.width >= 300, size.height >= 300 else { return }
        let ink = Self.mixed(CalmCityStyle.ink, CalmCityStyle.paper, min(1, sample.night * 1.4))
        let entries: [(String, RGB)] = [
            ("allocated", CalmCityStyle.coral),
            ("partly free", CalmCityStyle.marigold),
            ("available", CalmCityStyle.spruce),
            ("drained", CalmCityStyle.lavender),
        ]
        let mark: CGFloat = 5.5
        var right = size.width - 14
        let baseline = size.height - 16
        for (word, pigment) in entries.reversed() {
            let text = context.resolve(Text(word).font(Self.labelFont(size: 9.5, weight: .regular)).foregroundStyle(ink.color.opacity(0.62)))
            let measured = text.measure(in: CGSize(width: 160, height: 20))
            context.draw(text, at: CGPoint(x: right, y: baseline), anchor: .trailing)
            right -= measured.width + 4 + mark
            context.fill(
                Path(CGRect(x: right, y: baseline - mark / 2, width: mark, height: mark)),
                with: .color(pigment.color.opacity(0.92))
            )
            right -= 10
        }
    }

    private static func pixelDiscPath(center: CGPoint, diameter: CGFloat, pixelSize: CGFloat) -> Path {
        let step = max(2.0, pixelSize)
        let radius = diameter * 0.5
        let halfCells = max(1, Int((radius / step).rounded(.down)))
        var path = Path()
        for row in -halfCells...halfCells {
            let dy = (CGFloat(row) + 0.0) * step
            let sq = max(0, radius * radius - dy * dy)
            let spanSteps = Int((sq.squareRoot() / step).rounded())
            guard spanSteps > 0 else { continue }
            let halfW = min(radius, CGFloat(spanSteps) * step)
            let topY = center.y + dy - step * 0.5
            let clampedTop = max(center.y - radius, topY)
            let clampedBottom = min(center.y + radius, topY + step)
            guard clampedBottom > clampedTop else { continue }
            path.addRect(CGRect(
                x: center.x - halfW,
                y: clampedTop,
                width: halfW * 2,
                height: clampedBottom - clampedTop
            ))
        }
        return path
    }

    /// A flat printed sun: one disc, no halo, no gradient. It is ochre when
    /// high and reddens toward vermilion as the hour's tint deepens.
    func drawCelestialBody(
        context: inout GraphicsContext,
        size: CGSize,
        sample: CityPalette.Sample,
        pixelStepped: Bool = false
    ) {
        guard sample.t > 0.25 && sample.t < 0.75 else { return }
        let diameter = min(size.width, size.height) * 0.064
        let position = CityLighting.celestialPosition(palette: sample)
        let center = CGPoint(x: size.width * position.x, y: size.height * position.y)
        let pigment = Self.mixed(CalmCityStyle.sun, CalmCityStyle.coral, min(0.9, sample.tintAmount * 2.6))
        if pixelStepped {
            let step = max(2.0, (diameter / 12.0).rounded())
            let sunPath = Self.pixelDiscPath(center: center, diameter: diameter, pixelSize: step)
            context.fill(sunPath, with: .color(pigment.color))
            let highlight = Self.pixelDiscPath(
                center: CGPoint(x: center.x - step, y: center.y - step),
                diameter: diameter * 0.58,
                pixelSize: step
            )
            context.fill(highlight, with: .color(CalmCityStyle.paper.color.opacity(0.26)))
        } else {
            let disc = CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter)
            context.fill(Path(ellipseIn: disc), with: .color(pigment.color))
        }
    }

    // MARK: - Ground plate

    static func localStreets(in block: CityBlock, scape: CityScape) -> [[(CGFloat, CGFloat)]] {
        let blockRect = CGRect(
            x: block.bounds.x,
            y: block.bounds.y - 4.1,
            width: block.bounds.w,
            height: block.bounds.d + 4.2
        )
        return scape.localStreets.filter { street in
            street.contains { point in
                blockRect.contains(CGPoint(x: point.0, y: point.1))
            }
        }
    }

    static func block(containing plotID: String, scape: CityScape) -> CityBlock? {
        scape.blocks.first { $0.plotIDs.contains(plotID) }
    }

    /// Projected ground hull for one sunlight cast shadow. Height only scales
    /// the bounded world-space offset; it never changes the footprint.
    static func realtimeShadowQuad(
        x: CGFloat,
        y: CGFloat,
        bw: CGFloat,
        bd: CGFloat,
        h: CGFloat,
        lighting: CityLighting.Sample,
        offsetScale: CGFloat = 1
    ) -> [CGPoint]? {
        guard lighting.shadowOpacity > 0, h > 0, bw > 0, bd > 0 else { return nil }
        let heightScale = min(1, h / 10)
        let dx = CGFloat(lighting.shadowOffset.width) * heightScale * offsetScale
        let dy = CGFloat(lighting.shadowOffset.height) * heightScale * offsetScale
        return [
            IsoProjection.project(x, y, 0.71),
            IsoProjection.project(x + bw, y, 0.71),
            IsoProjection.project(x + bw + dx, y + dy, 0.71),
            IsoProjection.project(x + bw + dx, y + bd + dy, 0.71),
            IsoProjection.project(x + dx, y + bd + dy, 0.71),
            IsoProjection.project(x, y + bd, 0.71),
        ]
    }

    func drawBaseWorld(
        context: inout GraphicsContext,
        size: CGSize,
        sample: CityPalette.Sample,
        camera: CityCamera,
        band: ZoomBand
    ) {
        context.concatenate(
            CGAffineTransform(translationX: camera.translation.width, y: camera.translation.height)
                .scaledBy(x: camera.scale, y: camera.scale)
        )
        let plan = CityRenderPlan(
            scape: scape,
            staticPaths: staticPaths,
            camera: camera,
            size: size,
            band: band
        )
        var drawing = CityDrawingContext(graphicsContext: context)
        CityGroundPlatePainter(scape: scape, staticPaths: staticPaths, spriteAtlas: spriteAtlas)
            .drawBaseWorld(
                context: &drawing,
                visibleRect: plan.visibleRect,
                sample: sample,
                band: band
            )
        drawing.apply(to: &context)
    }

    // MARK: - Legacy ground drawing

    private func surfaceColor(day: RGB, night: RGB, sample: CityPalette.Sample, attenuation: Double = 1, daylightLift: Double = CityPalette.surfaceDaylightLift) -> Color {
        CityPalette.surface(day: day, night: night, sample: sample, nightAttenuation: attenuation, daylightLift: daylightLift).color
    }

    /// Confetti drifts of wildflowers scattered across open meadow, cleared
    /// of plots, streets, and the river. Tiny fills, no strokes; they give
    /// the empty middle distance a storybook meadow texture at every zoom.
    private func drawWildflowerDrifts(context: inout GraphicsContext, sample: CityPalette.Sample, chasm: CGRect?) {
        let bounds = staticPaths.groundWorldBounds
        let polylines = [scape.avenue] + scape.localStreets + [scape.river]
        let pixelArtActive = spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0
        func clearOfInfrastructure(_ x: CGFloat, _ y: CGFloat) -> Bool {
            if let chasm, chasm.insetBy(dx: -1.5, dy: -1.5).contains(CGPoint(x: x, y: y)) {
                return false
            }
            for polyline in polylines {
                for point in polyline where abs(point.0 - x) < 8 && abs(point.1 - y) < 8 {
                    if hypot(point.0 - x, point.1 - y) < 2.6 { return false }
                }
            }
            return !scape.plots.contains {
                $0.x - 2 <= x && x <= $0.x + $0.w + 2 && $0.y - 2 <= y && y <= $0.y + $0.d + 2
            }
        }
        for drift in 0..<9 {
            let hash = UInt(bitPattern: Self.byteHash("wildflower-drift-\(drift)"))
            let cx = bounds.minX + 8 + CGFloat(hash % 941) / 941 * (bounds.width - 16)
            let cy = bounds.minY + 8 + CGFloat((hash >> 10) % 947) / 947 * (bounds.height - 16)
            guard clearOfInfrastructure(cx, cy) else { continue }
            let petals = 7 + Int((hash >> 20) % 6)
            for petal in 0..<petals {
                let phash = UInt(bitPattern: Self.byteHash("wildflower-\(drift)-\(petal)"))
                let px = cx + (CGFloat(phash % 89) / 89 - 0.5) * 9
                let py = cy + (CGFloat((phash >> 7) % 83) / 83 - 0.5) * 9
                guard clearOfInfrastructure(px, py) else { continue }
                let tonePick = (phash >> 13) % 3
                let tone = tonePick == 0 ? CalmCityStyle.blossom : tonePick == 1 ? CalmCityStyle.marigold : CalmCityStyle.paper
                let p = IsoProjection.project(px, py, 0.02)
                let r = 0.55 + CGFloat((phash >> 20) % 3) * 0.2
                let rect = CGRect(x: p.x - r, y: p.y - r * 0.62, width: r * 2, height: r * 1.24)
                context.fill(
                    pixelArtActive ? Path(rect) : Path(ellipseIn: rect),
                    with: .color(nightified(tone, sample: sample).opacity(0.75))
                )
            }
        }
    }

    /// Render the island in the same depth item as its halls, with the rock
    /// crown at the plinth height so trees and equipment stand on the soil.
    func drawVoxelCivicIsland(context: inout GraphicsContext, plot: CityPlot, floatZ: CGFloat, waterfall: Bool) {
        let texels = CityVoxelProps.islandTexelsPerUnit
        let width = max(1, Int((plot.w * texels).rounded()))
        let depth = max(1, Int((plot.d * texels).rounded()))
        let variant = Self.byteHash(plot.id) & 7
        let anchor = IsoProjection.project(plot.x + plot.w / 2, plot.y + plot.d / 2)
        let night = ((voxelFrame?.sample.night ?? 0) * 16).rounded() / 16
        let spill = CityVoxelProps.chasmBounce(width: width, depth: depth, night: night)
        let era = runtimeEra(for: plot)
        var floating = context
        floating.translateBy(x: 0, y: -(floatZ + CivicArchetype.slabHeight) * IsoProjection.fz)
        drawVoxel(
            context: &floating, key: "island.slate.\(width).\(depth).\(variant).\(waterfall).e\(era.rawValue)",
            at: anchor, shadow: false, scale: CityVoxelProps.islandScale, extraLights: spill
        ) {
            CityVoxelProps.island(width: width, depth: depth, variant: variant, waterfall: waterfall, era: era)
        }
    }

    /// The plate's cut edge on the two near rims: a thin shaded lip under the
    /// field, then pale board over a darker core, with one soft contact
    /// shadow on the paper. Drawn before the ground fill so the field caps
    /// it. Geometry-only, so the retained base stays byte-identical when
    /// jobs change.
    private func drawDioramaBase(context: inout GraphicsContext, sample: CityPalette.Sample) {
        let bounds = staticPaths.groundWorldBounds
        let southwest = IsoProjection.project(bounds.minX, bounds.maxY)
        let near = IsoProjection.project(bounds.maxX, bounds.maxY)
        let southeast = IsoProjection.project(bounds.maxX, bounds.minY)
        let shadowStrength = 0.35 + 0.65 * sample.dayAmount
        func band(_ a: CGPoint, _ b: CGPoint, _ top: CGFloat, _ bottom: CGFloat) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: a.x, y: a.y + top))
            path.addLine(to: CGPoint(x: b.x, y: b.y + top))
            path.addLine(to: CGPoint(x: b.x, y: b.y + bottom))
            path.addLine(to: CGPoint(x: a.x, y: a.y + bottom))
            path.closeSubpath()
            return path
        }

        guard spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0 else {
            let depth: CGFloat = 10
            context.fill(
                staticPaths.ground.offsetBy(dx: 0, dy: depth * 1.7),
                with: .color(CalmCityStyle.ink.color.opacity(0.07 * shadowStrength))
            )
            for (a, b, shade) in [(southwest, near, 0.0), (near, southeast, 0.16)] as [(CGPoint, CGPoint, Double)] {
                let lip = Self.mixed(CalmCityStyle.ground, CalmCityStyle.ink, 0.22 + shade)
                let board = Self.mixed(CalmCityStyle.soilTop, CalmCityStyle.ink, shade)
                let core = Self.mixed(CalmCityStyle.soilDeep, CalmCityStyle.ink, shade)
                context.fill(band(a, b, 0, 1.6), with: .color(nightified(lip, sample: sample)))
                context.fill(band(a, b, 1.6, depth * 0.62), with: .color(nightified(board, sample: sample)))
                context.fill(band(a, b, depth * 0.62, depth), with: .color(nightified(core, sample: sample)))
            }
            return
        }

        // Layered 4-strata pixel cut diorama cliff matching our Sky Island rock palettes:
        // 0..0.9 wu crisp green turf lip, 0.9..2.6 wu warm ochre soil seam,
        // 2.6..9.5 wu stepped slate bedrock strata, and dark shaded corner seam.
        let fz = IsoProjection.fz
        let lipBottom = 0.9 * fz
        let soilBottom = 2.6 * fz
        let bedrockMid = 5.8 * fz
        let bedrockLower = 7.9 * fz
        let bedrockBottom = 9.5 * fz

        context.fill(
            staticPaths.ground.offsetBy(dx: 0, dy: bedrockBottom + 11),
            with: .color(CalmCityStyle.ink.color.opacity(0.08 * shadowStrength))
        )

        let turfLight = Self.mixed(CalmCityStyle.leaf, CalmCityStyle.ground, 0.28)
        let soilOchre = RGB(r: 170, g: 126, b: 80)
        let slateUpper = RGB(r: 92, g: 98, b: 118)
        let slateMid = RGB(r: 68, g: 74, b: 94)
        let slateDeep = RGB(r: 48, g: 54, b: 72)

        for (faceIdx, (a, b, shade)) in [(southwest, near, 0.0), (near, southeast, 0.18)].enumerated() {
            let turfTone = Self.mixed(turfLight, CalmCityStyle.ink, shade * 0.8)
            let soilTone = Self.mixed(soilOchre, CalmCityStyle.ink, shade)
            let rockTopTone = Self.mixed(slateUpper, CalmCityStyle.ink, shade)
            let rockMidTone = Self.mixed(slateMid, CalmCityStyle.ink, shade)
            let rockDeepTone = Self.mixed(slateDeep, CalmCityStyle.ink, shade)

            // Bedrock strata (2.6..9.5 wu) + stepped rock crag blocks
            context.fill(band(a, b, soilBottom, bedrockMid), with: .color(nightified(rockTopTone, sample: sample)))
            context.fill(band(a, b, bedrockMid, bedrockLower), with: .color(nightified(rockMidTone, sample: sample)))
            context.fill(band(a, b, bedrockLower, bedrockBottom), with: .color(nightified(rockDeepTone, sample: sample)))

            // Stepped bedrock masonry/crag facets & moss pockets along the cliff wall
            let segmentCount = 26
            for seg in 0..<segmentCount {
                let h = UInt(bitPattern: Self.byteHash("diorama-cliff-\(faceIdx)-\(seg)"))
                let t0 = CGFloat(seg) / CGFloat(segmentCount)
                let t1 = CGFloat(seg + 1) / CGFloat(segmentCount)
                let p0 = CGPoint(x: a.x + (b.x - a.x) * t0, y: a.y + (b.y - a.y) * t0)
                let p1 = CGPoint(x: a.x + (b.x - a.x) * t1, y: a.y + (b.y - a.y) * t1)
                if h % 3 == 0 {
                    let topOff = soilBottom + CGFloat((h >> 3) % 4) * 2.2
                    let botOff = min(bedrockBottom - 1.5, topOff + 7.5 + CGFloat((h >> 6) % 3) * 3.0)
                    let facetShade = h % 2 == 0 ? rockMidTone : Self.mixed(rockTopTone, CalmCityStyle.paper, 0.12)
                    context.fill(band(p0, p1, topOff, botOff), with: .color(nightified(facetShade, sample: sample)))
                }
                // Warm ochre soil root/pebble notch
                if h % 4 == 1 {
                    context.fill(
                        band(p0, p1, lipBottom + 2.0, soilBottom - 1.5),
                        with: .color(nightified(Self.mixed(soilTone, CalmCityStyle.ink, 0.18), sample: sample))
                    )
                }
                // Hanging green moss tufts below the turf overhang
                if h % 5 == 2 {
                    let tuftDrop = soilBottom + 2.5 + CGFloat((h >> 9) % 3) * 1.8
                    context.fill(band(p0, p1, lipBottom, tuftDrop), with: .color(nightified(Self.mixed(CalmCityStyle.leafDeep, CalmCityStyle.ink, shade), sample: sample)))
                }
                // Stepped crisp dark rock under-lip along bottom edge
                if h % 2 == 0 {
                    context.fill(
                        band(p0, p1, bedrockBottom - 2.2, bedrockBottom + 1.2),
                        with: .color(nightified(Self.mixed(rockDeepTone, CalmCityStyle.ink, 0.32), sample: sample))
                    )
                }
            }

            // Warm ochre soil seam (0.9..2.6 wu)
            context.fill(band(a, b, lipBottom, soilBottom), with: .color(nightified(soilTone, sample: sample)))
            context.fill(
                band(a, b, lipBottom, lipBottom + 1.4),
                with: .color(nightified(CalmCityStyle.ink, sample: sample).opacity(0.32))
            )

            // Crisp green turf overhanging lip (0..0.9 wu) with stepped grass teeth
            context.fill(band(a, b, 0, lipBottom), with: .color(nightified(turfTone, sample: sample)))
            for tooth in 0..<32 where tooth % 3 != 0 {
                let th = UInt(bitPattern: Self.byteHash("turf-tooth-\(faceIdx)-\(tooth)"))
                let t0 = CGFloat(tooth) / 32.0
                let t1 = CGFloat(tooth + 1) / 32.0
                let p0 = CGPoint(x: a.x + (b.x - a.x) * t0, y: a.y + (b.y - a.y) * t0)
                let p1 = CGPoint(x: a.x + (b.x - a.x) * t1, y: a.y + (b.y - a.y) * t1)
                let extra = CGFloat(1 + th % 2) * 1.4
                context.fill(band(p0, p1, lipBottom, lipBottom + extra), with: .color(nightified(turfTone, sample: sample)))
            }

            // Crisp stratum divider lines & outer keyline
            stroke(
                context: &context,
                [CGPoint(x: a.x, y: a.y + bedrockBottom), CGPoint(x: b.x, y: b.y + bedrockBottom)],
                color: nightified(CalmCityStyle.ink, sample: sample).opacity(0.68),
                width: 1.2
            )
            stroke(
                context: &context,
                [CGPoint(x: a.x, y: a.y + soilBottom), CGPoint(x: b.x, y: b.y + soilBottom)],
                color: nightified(CalmCityStyle.ink, sample: sample).opacity(0.35),
                width: 0.7
            )
        }

        // Dark shaded corner seam at near vertex + outer corner lines
        let seamInk = nightified(CalmCityStyle.ink, sample: sample).opacity(0.75)
        for corner in [southwest, near, southeast] {
            stroke(
                context: &context,
                [corner, CGPoint(x: corner.x, y: corner.y + bedrockBottom)],
                color: corner == near ? seamInk : seamInk.opacity(0.6),
                width: corner == near ? 1.6 : 1.0
            )
        }
    }

    /// Field parcels: the open land is surveyed into strip fields, row by
    /// row, each strip a pale wash with a ruled furrow hatch and a balk
    /// between neighbours. This gives the empty middle distance the
    /// structure of a cadastral plate. Pure scape geometry, so the retained
    /// base stays byte-identical when jobs change.
    private func drawFieldParcels(
        context: inout GraphicsContext,
        sample: CityPalette.Sample,
        band: ZoomBand,
        chasm: CGRect?
    ) {
        let bounds = staticPaths.groundWorldBounds.insetBy(dx: 4, dy: 4)
        let blockers: Set<CityOccupancy.Tag> = [
            .road, .entryPath, .avenue, .bridge, .plotCore, .building, .campground, .campClearing, .terrain,
            .tree, .woodland,
        ]
        let hasPastureSprite = spriteAtlas.hasSprite(key: "ground.pasture")
        let pixelArtActive = hasPastureSprite || (spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0)
        let washes = [
            Self.mixed(CalmCityStyle.ground, CalmCityStyle.leaf, 0.42),
            Self.mixed(CalmCityStyle.ground, CalmCityStyle.paper, 0.46),
            Self.mixed(CalmCityStyle.ground, CalmCityStyle.marigold, 0.30),
            Self.mixed(CalmCityStyle.ground, CalmCityStyle.leafDeep, 0.26),
            Self.mixed(CalmCityStyle.ground, CalmCityStyle.paper, 0.22),
        ]
        let softWashes = [
            Self.mixed(CalmCityStyle.ground, CalmCityStyle.leaf, 0.22),
            Self.mixed(CalmCityStyle.ground, CalmCityStyle.leafDeep, 0.16),
            Self.mixed(CalmCityStyle.ground, CalmCityStyle.marigold, 0.14),
            Self.mixed(CalmCityStyle.ground, CalmCityStyle.paper, 0.16),
            Self.mixed(CalmCityStyle.ground, CalmCityStyle.spruce, 0.12),
        ]
        let rule = nightified(Self.mixed(CalmCityStyle.ground, CalmCityStyle.ink, 0.42), sample: sample)
        let lineOpacity = 0.55 - 0.2 * sample.night
        let balk: CGFloat = 0.9
        var y = bounds.minY
        var row = 0
        while y < bounds.maxY - 5 {
            let rowHash = UInt(bitPattern: Self.byteHash("field-row-\(row)"))
            let d = min(6 + CGFloat(rowHash % 3) * 2.5, bounds.maxY - y)
            var x = bounds.minX + CGFloat((rowHash >> 5) % 6)
            var column = 0
            while x < bounds.maxX - 6 {
                let hash = UInt(bitPattern: Self.byteHash("field-parcel-\(row)-\(column)"))
                let w = min(8 + CGFloat((hash >> 4) % 12), bounds.maxX - x)
                let rect = CGRect(x: x, y: y, width: w, height: d)
                x += w + balk
                column += 1
                // Fallow gaps keep the cadastre from tiling the whole sheet.
                guard (hash >> 17) % 100 < 58,
                      staticPaths.occupancy.isClear(rect: rect.insetBy(dx: -1.2, dy: -1.2), blockedBy: blockers),
                      !staticPaths.occupancy.touchesWater(rect, margin: CityOccupancy.parcelShoreMargin) else { continue }
                if let chasm, chasm.insetBy(dx: -1.5, dy: -1.5).intersects(rect) {
                    continue
                }
                if pixelArtActive {
                    // Softer organic chamfered pasture patches instead of rigid rectangles
                    let chamfer = min(min(w, d) * 0.28, 1.4 + CGFloat((hash >> 8) % 3) * 0.45)
                    let pts = [
                        IsoProjection.project(rect.minX + chamfer, rect.minY, 0.004),
                        IsoProjection.project(rect.maxX - chamfer, rect.minY, 0.004),
                        IsoProjection.project(rect.maxX, rect.minY + chamfer, 0.004),
                        IsoProjection.project(rect.maxX, rect.maxY - chamfer, 0.004),
                        IsoProjection.project(rect.maxX - chamfer, rect.maxY, 0.004),
                        IsoProjection.project(rect.minX + chamfer, rect.maxY, 0.004),
                        IsoProjection.project(rect.minX, rect.maxY - chamfer, 0.004),
                        IsoProjection.project(rect.minX, rect.minY + chamfer, 0.004),
                    ]
                    var patchPath = Path()
                    patchPath.addLines(pts)
                    patchPath.closeSubpath()
                    if hasPastureSprite {
                        _ = spriteAtlas.drawTiledTexture(
                            key: "ground.pasture",
                            context: &context,
                            in: patchPath,
                            sample: sample,
                            opacity: 0.45
                        )
                    } else {
                        context.fill(
                            patchPath,
                            with: .color(nightified(softWashes[Int(hash % 5)], sample: sample).opacity(0.45))
                        )
                    }
                    if band != .province {
                        var furrows = Path()
                        let alongX = (hash >> 2) % 3 != 0
                        let pitch: CGFloat = 1.6 + CGFloat((hash >> 6) % 3) * 0.55
                        var offset = pitch
                        while offset < (alongX ? rect.height : rect.width) - 0.5 {
                            if alongX {
                                furrows.move(to: IsoProjection.project(rect.minX + chamfer * 0.7, rect.minY + offset, 0.005))
                                furrows.addLine(to: IsoProjection.project(rect.maxX - chamfer * 0.7, rect.minY + offset, 0.005))
                            } else {
                                furrows.move(to: IsoProjection.project(rect.minX + offset, rect.minY + chamfer * 0.7, 0.005))
                                furrows.addLine(to: IsoProjection.project(rect.minX + offset, rect.maxY - chamfer * 0.7, 0.005))
                            }
                            offset += pitch
                        }
                        context.stroke(furrows, with: .color(rule.opacity(lineOpacity * 0.34)), lineWidth: 0.35)
                    }
                    continue
                }
                let corners = [
                    IsoProjection.project(rect.minX, rect.minY, 0.004),
                    IsoProjection.project(rect.maxX, rect.minY, 0.004),
                    IsoProjection.project(rect.maxX, rect.maxY, 0.004),
                    IsoProjection.project(rect.minX, rect.maxY, 0.004),
                ]
                fill(context: &context, corners, color: nightified(washes[Int(hash % 5)], sample: sample).opacity(0.86))
                var furrows = Path()
                let alongX = (hash >> 2) % 3 != 0
                let pitch: CGFloat = 1.25 + CGFloat((hash >> 6) % 3) * 0.5
                var offset = pitch
                while offset < (alongX ? rect.height : rect.width) - 0.2 {
                    if alongX {
                        furrows.move(to: IsoProjection.project(rect.minX + 0.4, rect.minY + offset, 0.005))
                        furrows.addLine(to: IsoProjection.project(rect.maxX - 0.4, rect.minY + offset, 0.005))
                    } else {
                        furrows.move(to: IsoProjection.project(rect.minX + offset, rect.minY + 0.4, 0.005))
                        furrows.addLine(to: IsoProjection.project(rect.minX + offset, rect.maxY - 0.4, 0.005))
                    }
                    offset += pitch
                }
                context.stroke(furrows, with: .color(rule.opacity(lineOpacity * 0.6)), lineWidth: 0.3)
                stroke(context: &context, corners + [corners[0]], color: rule.opacity(lineOpacity), width: 0.4)
            }
            y += d + balk
            row += 1
        }
    }

    /// Layer 0 holds only the ground: every vertical object (buildings,
    /// civic islands, trees, lamps, props, parked cars, golem masses)
    /// paints in the per-frame depth pass. Their ground shadows and contact
    /// patches stay here, under everything that stands.
    private func drawWorldGroundShadows(
        context: inout GraphicsContext,
        plan: CityRenderPlan,
        sample: CityPalette.Sample,
        chasm: CGRect?
    ) {
        let forestCullRect = plan.visibleRect.insetBy(dx: -24, dy: -24)
        for tree in staticPaths.forest + Self.riverIslandTrees {
            if let chasm, chasm.insetBy(dx: -1.5, dy: -1.5).contains(CGPoint(x: tree.x, y: tree.y)) { continue }
            guard forestCullRect.contains(IsoProjection.project(tree.x, tree.y, 0)) else { continue }
            drawTreeShadow(context: &context, tree: tree, sample: sample)
        }
        for plot in plan.visiblePlots where plot.isCivic && civicIslandSpriteKey(for: plot) != nil {
            let floatZ = civicIslandFloatZ(for: plot)
            let groundCenter = IsoProjection.project(plot.x + plot.w / 2, plot.y + plot.d / 2, 0.02)
            let shadowScale = max(0.84, 1.0 - (floatZ - 1.3) * 0.08)
            let shadowRX = max(8, plot.w * 2.4 * shadowScale)
            let shadowRY = max(4, plot.d * 1.3 * shadowScale)
            context.fill(
                Path(ellipseIn: CGRect(
                    x: groundCenter.x - shadowRX,
                    y: groundCenter.y - shadowRY,
                    width: shadowRX * 2,
                    height: shadowRY * 2
                )),
                with: .color(CalmCityStyle.ink.color.opacity(0.22))
            )
        }
        let titan = sleepingTitanGeometry()
        if !hasTitanSprite && plan.visibleRect.intersects(titan.renderBounds) {
            drawTitanContacts(context: &context, geometry: titan)
        }
    }

    private func drawMainlandRoads(
        context: inout GraphicsContext,
        sample: CityPalette.Sample,
        chasm: CGRect?,
        cleanBridgeApproach: Bool
    ) {
        let roadFill = nightified(CalmCityStyle.road, sample: sample)
        let hasGravel = spriteAtlas.hasSprite(key: "ground.gravel")
        let pixelArtActive = hasGravel || (spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0)
        var combinedRoad = Path()
        for road in staticPaths.roads {
            if chasm != nil && road.isCivicEntry { continue }
            if cleanBridgeApproach && road.isNorthRiverCrossing { continue }
            if hasGravel || pixelArtActive {
                combinedRoad.addPath(road.fill)
            } else {
                context.fill(road.fill, with: .color(roadFill))
            }
        }
        if cleanBridgeApproach {
            // Route north-bank avenue cleanly along dry land to the bridge's north abutment (78, 70)
            let approach: [(CGFloat, CGFloat)] = [(60, 60), (60, 67), (78, 67), (78, 74)]
            let halfWidth: CGFloat = 3.0
            for pair in zip(approach, approach.dropFirst()) {
                let dx = pair.1.0 - pair.0.0, dy = pair.1.1 - pair.0.1
                let length = max(1, hypot(dx, dy))
                let nx = -dy / length * halfWidth, ny = dx / length * halfWidth
                let points = [
                    (pair.0.0 + nx, pair.0.1 + ny),
                    (pair.1.0 + nx, pair.1.1 + ny),
                    (pair.1.0 - nx, pair.1.1 - ny),
                    (pair.0.0 - nx, pair.0.1 - ny),
                ].map { IsoProjection.project($0.0, $0.1) }
                var strip = Path()
                strip.addLines(points)
                strip.closeSubpath()
                combinedRoad.addPath(strip)
            }
        }
        if pixelArtActive && !combinedRoad.isEmpty {
            let mossyShoulder = nightified(Self.mixed(CalmCityStyle.leafDeep, CalmCityStyle.ground, 0.42), sample: sample)
            context.stroke(
                combinedRoad,
                with: .color(mossyShoulder.opacity(0.65)),
                style: StrokeStyle(lineWidth: 2.2, lineCap: .square, lineJoin: .miter)
            )
            if !spriteAtlas.drawTiledTexture(
                key: "ground.gravel",
                context: &context,
                in: combinedRoad,
                sample: sample
            ) {
                context.fill(combinedRoad, with: .color(roadFill))
            }
        }
    }

    /// Low faceted world-space foothills separate the town meadow from the
    /// horizon mountains. Static source coordinates keep retained rendering
    /// deterministic when job data changes.
    private func drawHills(context: inout GraphicsContext, sample: CityPalette.Sample, visibleRect: CGRect, chasm: CGRect?) {
        if spriteAtlas.hasSprite(key: "ground.meadow") { return }
        let sunward = Self.mixed(CalmCityStyle.ground, CalmCityStyle.paper, 0.07)
        let middle = Self.mixed(CalmCityStyle.ground, CalmCityStyle.spruce, 0.08)
        let shaded = Self.mixed(CalmCityStyle.ground, CalmCityStyle.ink, 0.035)
        for hill in staticPaths.hills {
            if let chasm, chasm.insetBy(dx: -hill.radius, dy: -hill.radius).contains(CGPoint(x: hill.x, y: hill.y)) {
                continue
            }
            let geometry = CityIsometricMoundGeometry(
                x: hill.x,
                y: hill.y,
                height: hill.height * 0.82,
                radius: hill.radius * 0.90
            )
            guard visibleRect.insetBy(dx: -24, dy: -24).intersects(geometry.projectedBounds) else { continue }

            context.fill(
                geometry.contactShadowPath,
                with: .color(nightified(CalmCityStyle.ink, sample: sample).opacity(0.08))
            )
            for facet in geometry.facets {
                let token: RGB
                switch facet.light {
                case .top:
                    token = sunward
                case .left:
                    token = shaded
                case .right:
                    token = middle
                }
                context.fill(facet.path, with: .color(nightified(token, sample: sample)))
            }
        }
    }

    /// Stylized far-rim mountains: flat screen-space prisms with split
    /// light/shadow faces, a jagged snow cap, and a haze mix toward the
    /// horizon so they read as distant scenery behind the town. Pure static
    /// geometry - the retained base stays byte-identical when jobs change.
    private func drawMountains(context: inout GraphicsContext, sample: CityPalette.Sample, visibleRect: CGRect) {
        // Distant ranges are indigo, the far-blue of a landscape print.
        let range = Self.mixed(CalmCityStyle.tile, CalmCityStyle.water, 0.4)
        let leftColor = Self.mixed(range, CalmCityStyle.ink, 0.12)
        let rightColor = Self.mixed(range, CalmCityStyle.paper, 0.40)
        let leftSnow = Self.mixed(CalmCityStyle.paper, CalmCityStyle.tile, 0.12)
        let rightSnow = CalmCityStyle.paper

        func point(from apex: CGPoint, toward base: CGPoint, amount: CGFloat) -> CGPoint {
            CGPoint(
                x: apex.x + (base.x - apex.x) * amount,
                y: apex.y + (base.y - apex.y) * amount
            )
        }

        // Atmospheric perspective: mountains sit on the far north/west rims,
        // so x+y is a stable depth proxy (smaller = farther from camera).
        // Farther massifs wash toward the horizon sky and lose outline
        // contrast; nearer ones stay saturated. Far-to-near paint order keeps
        // overlaps correct.
        let minDepth = staticPaths.mountains.first.map { $0.x + $0.y } ?? 0
        let maxDepth = staticPaths.mountains.last.map { $0.x + $0.y } ?? 0
        let depthSpan = max(maxDepth - minDepth, 0.001)
        let horizon = Self.mixed(
            CalmCityStyle.skyHorizon,
            CalmCityStyle.skyTop,
            0.35
        )
        let rockPool = ["rock.mountain.0", "rock.mountain.1", "rock.mountain.2", "rock.mountain", "rock.boulder.0"]
            .filter { spriteAtlas.hasSprite(key: $0) }
        for (mountainIndex, mountain) in staticPaths.mountains.enumerated() {
            let haze = 0.15 + 0.5 * (
                1 - (mountain.x + mountain.y - minDepth) / depthSpan
            )
            let geometry = mountain.geometry
            guard visibleRect.insetBy(
                dx: -24,
                dy: -24
            ).intersects(mountain.projectedBounds) else {
                continue
            }

            if !rockPool.isEmpty {
                let mHash = UInt(bitPattern: Self.byteHash("mountain-\(mountain.x)-\(mountain.y)"))
                // Keep natural mountain pass gaps along the rim instead of a uniform stamp wall
                if mountainIndex > 1 && mountainIndex < staticPaths.mountains.count - 2 && mHash % 7 == 3 {
                    continue
                }
                let rockKey = rockPool[Int(mHash % UInt(rockPool.count))]
                let scaleJitter = 0.88 + CGFloat((mHash >> 5) % 9) * 0.032
                if spriteAtlas.drawStaticSprite(
                    key: rockKey,
                    context: &context,
                    at: IsoProjection.project(mountain.x, mountain.y, 0),
                    sample: sample,
                    litFraction: 0.0,
                    opacity: max(0.55, Double(1 - haze * 0.45)),
                    scaleMultiplier: (mountain.height / 10.0) * scaleJitter,
                    flipX: (mHash >> 3) % 2 == 1
                ) {
                    continue
                }
            }

            context.fill(
                mountain.foothillSkirt,
                with: .color(nightified(
                    Self.mixed(
                        CalmCityStyle.leafDeep,
                        CalmCityStyle.tile,
                        0.40
                    ),
                    sample: sample
                ))
            )

            // One massif = jagged faces + summit ridge + snow cap; the loop
            // below draws a smaller companion peak behind the main one so
            // clusters read as multi-summit ranges instead of lone pyramids.
            func drawMassif(_ geometry: CityMountainGeometry) {
                func flank(_ shoulders: [CGPoint], corner: CGPoint) -> Path {
                    var path = Path()
                    path.move(to: geometry.apex)
                    for shoulder in shoulders { path.addLine(to: shoulder) }
                    path.addLine(to: corner)
                    path.addLine(to: geometry.near)
                    path.closeSubpath()
                    return path
                }
                let leftFace = flank(geometry.leftShoulders, corner: geometry.left)
                let rightFace = flank(geometry.rightShoulders, corner: geometry.right)
                // Faces shade from lit summit to grounded base with a
                // gradient: depth comes from value falloff instead of a
                // pasted shade wedge.
                let leftBaseMid = CGPoint(
                    x: (geometry.left.x + geometry.near.x) / 2,
                    y: (geometry.left.y + geometry.near.y) / 2
                )
                let rightBaseMid = CGPoint(
                    x: (geometry.right.x + geometry.near.x) / 2,
                    y: (geometry.right.y + geometry.near.y) / 2
                )
                let leftTop = nightified(Self.mixed(leftColor, horizon, haze), sample: sample)
                let leftBottom = nightified(
                    Self.mixed(Self.mixed(leftColor, CalmCityStyle.ink, 0.30), horizon, haze),
                    sample: sample
                )
                let rightTop = nightified(Self.mixed(rightColor, horizon, haze), sample: sample)
                let rightBottom = nightified(
                    Self.mixed(Self.mixed(rightColor, CalmCityStyle.ink, 0.16), horizon, haze),
                    sample: sample
                )
                context.fill(
                    leftFace,
                    with: .linearGradient(
                        Gradient(colors: [leftTop, leftBottom]),
                        startPoint: geometry.apex,
                        endPoint: leftBaseMid
                    )
                )
                context.fill(
                    rightFace,
                    with: .linearGradient(
                        Gradient(colors: [rightTop, rightBottom]),
                        startPoint: geometry.apex,
                        endPoint: rightBaseMid
                    )
                )
                // Jagged snow cap: notch points pushed further down-slope
                // break the cap's lower edge so it reads as wind-carved snow
                // rather than two pasted triangles.
                let capAmount: CGFloat = 0.30
                let capLeft = point(from: geometry.apex, toward: geometry.left, amount: capAmount * 1.08)
                let capNear = point(from: geometry.apex, toward: geometry.near, amount: capAmount * 0.92)
                let capRight = point(from: geometry.apex, toward: geometry.right, amount: capAmount)
                func notch(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
                    let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                    return CGPoint(
                        x: mid.x + (mid.x - geometry.apex.x) * 0.42,
                        y: mid.y + (mid.y - geometry.apex.y) * 0.42
                    )
                }
                var leftCap = Path()
                leftCap.move(to: geometry.apex)
                leftCap.addLine(to: capNear)
                leftCap.addLine(to: notch(capNear, capLeft))
                leftCap.addLine(to: capLeft)
                leftCap.closeSubpath()
                var rightCap = Path()
                rightCap.move(to: geometry.apex)
                rightCap.addLine(to: capRight)
                rightCap.addLine(to: notch(capRight, capNear))
                rightCap.addLine(to: capNear)
                rightCap.closeSubpath()
                context.fill(
                    leftCap,
                    with: .color(nightified(Self.mixed(leftSnow, horizon, haze * 0.6), sample: sample, attenuation: 0.72))
                )
                context.fill(
                    rightCap,
                    with: .color(nightified(Self.mixed(rightSnow, horizon, haze * 0.6), sample: sample, attenuation: 0.72))
                )
            }

            // The companion summit is retained with the static scene.
            drawMassif(mountain.companionGeometry)
            drawMassif(geometry)
            // Darker base band grounds each massif against the terrain.
            let bandLeft = point(from: geometry.apex, toward: geometry.left, amount: 0.72)
            let bandNear = point(from: geometry.apex, toward: geometry.near, amount: 0.72)
            let bandRight = point(from: geometry.apex, toward: geometry.right, amount: 0.72)
            var band = Path()
            band.move(to: bandLeft)
            band.addLine(to: bandNear)
            band.addLine(to: bandRight)
            band.addLine(to: geometry.right)
            band.addLine(to: geometry.near)
            band.addLine(to: geometry.left)
            band.closeSubpath()
            context.fill(band, with: .color(nightified(CalmCityStyle.ink, sample: sample).opacity(0.08 * Double(1 - haze))))
        }
    }

    private func drawCityDetail(
        context: inout GraphicsContext,
        staticPaths: CitySceneStaticPaths,
        plan: CityRenderPlan,
        sample: CityPalette.Sample,
        chasm: CGRect?
    ) {
        let pixelArtActive = spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0
        let asphalt = pixelArtActive
            ? surfaceColor(day: RGB(r: 126, g: 124, b: 122), night: RGB(r: 36, g: 42, b: 64), sample: sample)
            : surfaceColor(day: RGB(r: 166, g: 160, b: 152), night: RGB(r: 38, g: 44, b: 68), sample: sample)
        let curbStone = surfaceColor(day: RGB(r: 196, g: 192, b: 184), night: RGB(r: 54, g: 60, b: 86), sample: sample)
        let curbInk = nightified(CalmCityStyle.ink, sample: sample).opacity(0.28)
        let laneMarkingOpacity = plan.band == .province ? 0.45 : 0.85
        for (street, laneMarkings) in zip(staticPaths.localStreets, staticPaths.laneMarkings) where street.bounds.intersects(plan.visibleRect) {
            if chasm != nil && street.isCivic { continue }
            if pixelArtActive {
                context.stroke(street.path, with: .color(curbInk), style: StrokeStyle(lineWidth: 7.0, lineCap: .square, lineJoin: .miter))
                context.stroke(street.path, with: .color(curbStone), style: StrokeStyle(lineWidth: 6.2, lineCap: .square, lineJoin: .miter))
                context.stroke(street.path, with: .color(asphalt), style: StrokeStyle(lineWidth: 4.8, lineCap: .square, lineJoin: .miter))
                if laneMarkingOpacity > 0 {
                    context.stroke(
                        laneMarkings.path,
                        with: .color(CalmCityStyle.paper.color.opacity(laneMarkingOpacity * 0.72)),
                        style: StrokeStyle(lineWidth: 0.9, lineCap: .square, dash: [6.0, 4.5])
                    )
                }
            } else {
                context.stroke(street.path, with: .color(asphalt), lineWidth: 5.0)
                if laneMarkingOpacity > 0 {
                    context.stroke(
                        laneMarkings.path,
                        with: .color(CalmCityStyle.paper.color.opacity(laneMarkingOpacity * 0.8)),
                        style: StrokeStyle(lineWidth: 0.9, dash: [7.2, 4.2])
                    )
                }
            }
        }
        if pixelArtActive && plan.band != .province {
            let fleckLight = surfaceColor(day: RGB(r: 164, g: 160, b: 154), night: RGB(r: 58, g: 66, b: 96), sample: sample).opacity(0.55)
            let fleckDark = nightified(CalmCityStyle.ink, sample: sample).opacity(0.20)
            var lightFlecks = Path()
            var darkFlecks = Path()
            for (streetIndex, street) in scape.localStreets.enumerated() where street.count > 1 {
                if Self.isUnpaintedCivicStreet(street, chasm: chasm, gate: scape.worksGate) { continue }
                for segIndex in 0..<(street.count - 1) {
                    let a = street[segIndex], b = street[segIndex + 1]
                    let len = hypot(b.0 - a.0, b.1 - a.1)
                    guard len > 1 else { continue }
                    let count = min(12, max(2, Int(len / 3.2)))
                    for i in 0..<count {
                        let fh = UInt(bitPattern: Self.byteHash("asphalt-fleck-\(streetIndex)-\(segIndex)-\(i)"))
                        let t = CGFloat(fh % 97) / 97.0
                        let lat = (CGFloat((fh >> 7) % 100) / 100.0 - 0.5) * 0.65
                        let dx = (b.0 - a.0) / len
                        let dy = (b.1 - a.1) / len
                        let wx = a.0 + (b.0 - a.0) * t - dy * lat
                        let wy = a.1 + (b.1 - a.1) * t + dx * lat
                        let p = IsoProjection.project(wx, wy, 0.05)
                        guard plan.visibleRect.contains(p) else { continue }
                        let dot = CGRect(x: p.x.rounded() - 0.5, y: p.y.rounded() - 0.4, width: 1.0, height: 0.8)
                        if (fh >> 14) % 2 == 0 {
                            lightFlecks.addRect(dot)
                        } else {
                            darkFlecks.addRect(dot)
                        }
                    }
                }
            }
            context.fill(lightFlecks, with: .color(fleckLight))
            context.fill(darkFlecks, with: .color(fleckDark))
        }
        // Manhole dots at street midpoints: the smallest street-furniture
        // mark, only worth its ink at street zoom.
        if plan.band == .street {
            let manholeInk = nightified(CalmCityStyle.ink, sample: sample).opacity(0.16)
            for street in scape.localStreets where street.count > 1 {
                if Self.isUnpaintedCivicStreet(street, chasm: chasm, gate: scape.worksGate) { continue }
                for index in 0..<(street.count - 1) {
                    let a = street[index], b = street[index + 1]
                    let mid = IsoProjection.project((a.0 + b.0) / 2, (a.1 + b.1) / 2, 0.04)
                    guard plan.visibleRect.contains(mid) else { continue }
                    context.fill(
                        Path(ellipseIn: CGRect(x: mid.x - 1.1, y: mid.y - 0.55, width: 2.2, height: 1.1)),
                        with: .color(manholeInk)
                    )
                }
            }
        }
    }
}

struct CityMountainGeometry {
    let apex: CGPoint
    let far: CGPoint
    let right: CGPoint
    let near: CGPoint
    let left: CGPoint
    /// Silhouette shoulders descending the apex->left screen edge, apex-first.
    /// Each sits on the isometric flank with its height nudged off the straight
    /// slope, so the outline reads as a folded massif instead of a clean pyramid.
    let leftShoulders: [CGPoint]
    /// Silhouette shoulders descending the apex->right screen edge, apex-first.
    let rightShoulders: [CGPoint]

    init(x: CGFloat, y: CGFloat, height: CGFloat, radius: CGFloat) {
        apex = IsoProjection.project(x, y, height)
        far = IsoProjection.project(x - radius, y - radius)
        right = IsoProjection.project(x + radius, y - radius)
        near = IsoProjection.project(x + radius, y + radius)
        left = IsoProjection.project(x - radius, y + radius)

        // Deterministic per-massif seed: same mountain always folds the same
        // way, so the retained base render stays byte-identical.
        let seed = "\(x)-\(y)".utf8.reduce(2_166_136_261) { ($0 ^ Int($1)) &* 16_777_619 }
        func unit(_ shift: Int) -> CGFloat { CGFloat((seed >> shift) & 0xff) / 255 }
        // Shoulders zigzag down each flank: knuckles stay near the straight
        // slope while notches bite well below it, so every massif gets a
        // craggy stepped outline regardless of seed. All folds stay below the
        // 0.30 snow-cap boundary ((1 - t) * lift <= 0.68).
        func shoulders(toX: CGFloat, toY: CGFloat, phase: Int) -> [CGPoint] {
            let stops: [(t: CGFloat, knuckle: Bool, lane: Int)] = [
                (0.40, true, 0), (0.52, false, 1), (0.66, true, 2), (0.82, false, 3),
            ]
            return stops.map { stop in
                let lift = stop.knuckle
                    ? 0.94 + 0.14 * unit(phase + stop.lane * 5)
                    : 0.34 + 0.26 * unit(phase + stop.lane * 5)
                let wx = x + (toX - x) * stop.t
                let wy = y + (toY - y) * stop.t
                return IsoProjection.project(wx, wy, height * (1 - stop.t) * lift)
            }
        }
        leftShoulders = shoulders(toX: x - radius, toY: y + radius, phase: 0)
        rightShoulders = shoulders(toX: x + radius, toY: y - radius, phase: 13)
    }

    /// Full projected outline: apex down the right flank to the near corner
    /// and back up the left. Shared by terrain drawing and actor occlusion.
    var outlinePath: Path {
        var path = Path()
        path.move(to: apex)
        path.addLines(rightShoulders)
        path.addLine(to: right)
        path.addLine(to: near)
        path.addLine(to: left)
        path.addLines(leftShoulders.reversed())
        path.closeSubpath()
        return path
    }

    var footprintBounds: CGRect {
        [far, right, near, left].reduce(CGRect.null) {
            $0.union(CGRect(origin: $1, size: .zero))
        }
    }

    var bounds: CGRect {
        ([apex, far, right, near, left] + leftShoulders + rightShoulders)
            .reduce(CGRect.null) {
                $0.union(CGRect(origin: $1, size: .zero))
            }
    }
}
