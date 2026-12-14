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
        cloudTravel: Double? = nil,
        shootingStars: [CityFantasyFrame.ShootingStar] = [],
        omens: CitySkyOmens = CitySkyOmens(frame: .empty)
    ) {
        Self.drawBackdropPaper(context: &context, size: size, sample: sample, doomsday: omens.doomsday)
        drawBackdropSky(context: &context, size: size, sample: sample, date: date, tier: tier,
                        wind: wind, cloudTravel: cloudTravel, shootingStars: shootingStars, omens: omens)
    }

    static func drawBackdropPaper(context: inout GraphicsContext, size: CGSize, sample: CityPalette.Sample, doomsday: Bool) {
        // The lower sheet stays close to bare paper at every daylight hour;
        // only the band behind the far rim takes the hour's pigment.
        let sheet = Self.mixed(sample.skyHorizon, CalmCityStyle.paper, 0.78 * (1 - sample.night))
        let stops: [(Double, RGB)] = doomsday ? [
            (0, RGB(r: 38, g: 24, b: 45)), (0.15, RGB(r: 131, g: 55, b: 67)),
            (0.31, RGB(r: 190, g: 112, b: 61)), (0.56, RGB(r: 74, g: 41, b: 61)),
            (1, RGB(r: 33, g: 26, b: 44))
        ] : [
            (0, sample.skyTop), (0.22, Self.mixed(sample.skyTop, sample.skyHorizon, 0.58)),
            (0.44, sample.skyHorizon), (0.7, sheet), (1, sheet)
        ]
        // Butt adjacent ink bands on whole rows, including at fractional sizes.
        var upper = 1
        for row in 0..<40 {
            let f = (Double(row) + 0.5) / 40
            while f > stops[upper].0 { upper += 1 }
            let (a, from) = stops[upper - 1], (b, to) = stops[upper]
            let ink = Self.mixed(from, to, (f - a) / (b - a))
            let y = (size.height * CGFloat(row) / 40).rounded(.up)
            let end = (size.height * CGFloat(row + 1) / 40).rounded(.up)
            context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: end - y)), with: .color(ink.color))
        }
    }

    func drawBackdropSky(
        context: inout GraphicsContext, size: CGSize, sample: CityPalette.Sample, date: Date,
        tier: WeatherTier, wind: Double, cloudTravel: Double?,
        shootingStars: [CityFantasyFrame.ShootingStar], omens: CitySkyOmens
    ) {
        let unit = min(size.width, size.height)
        let pixelArtActive = renderStyle == .voxel || (spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0)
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
            let pixel = max(1, (unit / 320).rounded())
            for star in shootingStars {
                CityFantasyFX.drawShootingStar(context: &context, star: star, size: size, pixel: pixel,
                                               alpha: min(1, strength * 1.6))
            }
        }
        if omens.abyss != nil, tier == .storm, !reduceMotion {
            let pulse = CitySkyOmens.lightning(time)
            if pulse > 0 {
                let step = (size.height / 40).rounded(.up)
                for row in 0..<13 {
                    let strip = CGRect(x: 0, y: CGFloat(row) * step, width: size.width, height: step)
                    CityFantasyFX.fill(&context, Path(strip), 0x97FFDA, (0.26 - 0.02 * Double(row)) * pulse)
                }
            }
        }
        if renderStyle == .sprites, let cloudKey = reactiveCloudSpriteKey(tier: tier) {
            drawReactiveCloudSprites(
                cloudKey: cloudKey,
                context: &context,
                size: size,
                sample: sample,
                time: time,
                travel: travel,
                tier: tier
            )
        } else if renderStyle == .voxel {
            drawPixelBackdropClouds(context: &context, size: size, sample: sample, travel: travel, tier: tier)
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
        if !omens.doomsday && sample.sunOpacity > 0 {
            var sun = context
            sun.opacity *= sample.sunOpacity * celestialVisibility
            drawCelestialBody(context: &sun, size: size, sample: sample, pixelStepped: pixelArtActive)
        }
        if omens.carcosa {
            let presence = omens.blackStarVisibility(night: sample.night)
            guard presence > 0 else { return }
            for (index, moon) in CitySkyOmens.moons.enumerated() {
                let center = CGPoint(x: size.width * moon.x, y: size.height * moon.y)
                drawPixelMoon(context: &context, center: center, diameter: unit * (index == 0 ? 0.072 : 0.044),
                              presence: presence * 0.82, waxing: index == 0)
            }
            var corona = Path(), cores = Path()
            for (index, star) in CitySkyOmens.blackStars.enumerated() {
                let p = max(1, (unit * (index % 3 == 0 ? 0.0022 : 0.0015)).rounded())
                let x = (star.x * size.width / p).rounded() * p
                let y = (star.y * size.height / p).rounded() * p
                for row in -3...3 {
                    let w = CGFloat([2, 1, 0, 0][abs(row)])
                    let strip = CGRect(x: x - w * p, y: y + CGFloat(row) * p, width: p * (2 * w + 1), height: p)
                    corona.addRect(strip.insetBy(dx: -p * 0.6, dy: -p * 0.6))
                    cores.addRect(strip)
                }
            }
            CityFantasyFX.fill(&context, corona, 0xF4D895, presence * 0.68)
            CityFantasyFX.fill(&context, cores, 0x100F20, presence)
            return
        }
        let presence = sample.moonOpacity * celestialVisibility
        if presence > 0 {
            let diameter = unit * 0.11
            let position = CityLighting.celestialPosition(palette: sample)
            if pixelArtActive {
                let anchor = Self.printedCelestialAnchor(arc: position)
                let center = CGPoint(x: size.width * anchor.x, y: size.height * anchor.y)
                drawPixelMoon(context: &context, center: center, diameter: diameter, presence: presence,
                              waxing: CityLighting.waxing(at: date))
            } else {
                let center = CGPoint(x: size.width * position.x, y: size.height * position.y)
                let disc = CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter)
                context.fill(Path(ellipseIn: disc), with: .color(CalmCityStyle.moon.color.opacity(0.86 * presence)))
            }
        }
    }

    /// Project both bodies onto one continuous shallow arc above the ridge.
    static func printedCelestialAnchor(arc position: CGPoint) -> CGPoint {
        let side = (position.x - 0.48) / 0.30
        return CGPoint(x: 0.5 + 0.37 * tanh(3 * side), y: 0.075 + 0.065 * position.y)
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

    private func drawPixelBackdropClouds(context: inout GraphicsContext, size: CGSize,
                                         sample: CityPalette.Sample, travel: Double, tier: WeatherTier) {
        let squall = tier >= .surge
        let stamp = Self.chasmMistStamp
        let body = Self.mixed(sample.skyHorizon, squall ? sample.skyTop : CalmCityStyle.paper, squall ? 0.69 : 0.52)
        let base = Self.mixed(body, CalmCityStyle.ink, squall ? 0.37 : 0.17)
        let rim = Self.mixed(body, CalmCityStyle.paper, squall ? 0.12 : 0.36)
        let unit = min(size.width, size.height)
        let scale = max(1, (unit / (squall ? 255 : 390)).rounded())
        for (index, row) in Self.backdropCloudRows.enumerated() {
            let x = CityWeatherFX.wrappedCloudX(seed: row.seed, travel: travel * row.pace, padding: 0.43)
            var cloud = context
            cloud.translateBy(x: (size.width * CGFloat(x)).rounded(), y: (size.height * row.y).rounded())
            cloud.scaleBy(x: index.isMultiple(of: 2) ? scale : -scale, y: scale)
            cloud.opacity *= row.opacity * (squall ? 0.82 : 0.58) * (1 - 0.38 * sample.night)
            cloud.fill(stamp.shadow, with: .color(base.color))
            cloud.fill(stamp.body, with: .color(body.color))
            cloud.fill(stamp.highlight, with: .color(rim.color.opacity(0.64)))
        }
    }

    func islandShadow(for pose: SitePose, receiverZ: CGFloat, lighting: CityLighting.Sample) -> CGRect {
        let r = pose.site.footprint
        let gap = pose.deckZ - receiverZ
        let delta = lighting.displacement(height: gap)
        let center = IsoProjection.project(r.midX + delta.width, r.midY + delta.height, receiverZ)
        let span = (r.width + r.height) * max(0.30, 0.53 - 0.008 * gap)
        let rx = span * IsoProjection.s, ry = span * IsoProjection.fy
        return CGRect(x: center.x - rx, y: center.y - ry, width: rx * 2, height: ry * 2)
    }

    /// The river receives the moving pools and the suspended islands' shade.
    /// Its retained path already excludes dry terraces, boulders and cliff faces.
    func drawCanyonReceivers(context: inout GraphicsContext, canyon: CanyonTerrain, plan: CityRenderPlan,
                             lighting: CityLighting.Sample) {
        guard plan.visibleRect.intersects(canyon.paint.waterBounds) else { return }
        var water = context
        water.clip(to: canyon.paint.water)
        let river = LightReceiver(footprint: canyon.rim, elevation: CanyonTerrain.waterZ, material: .water)
        for plot in plan.lightPlots where plot.isCivic {
            let pose = sitePose(for: plot)
            let rect = islandShadow(for: pose, receiverZ: river.elevation, lighting: lighting)
            guard plan.visibleRect.intersects(rect) else { continue }
            fillSoftRadialEllipse(context: &water, center: CGPoint(x: rect.midX, y: rect.midY),
                                  radiusX: rect.width / 2, radiusY: rect.height / 2,
                                  color: Self.shadowInk.opacity(lighting.shadowOpacity + lighting.contactOpacity * 0.7))
        }
        voxelFrame?.drawPools(context: &water, receiver: river)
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

    func drawChasmMist(context: inout GraphicsContext, canyon: CanyonTerrain, visibleRect: CGRect,
                       sample: CityPalette.Sample, travel: Double) {
        let interior = canyon.rim.insetBy(dx: 0.23, dy: 0.23)
        guard !interior.isEmpty else { return }
        let nw = IsoProjection.project(interior.minX, interior.minY)
        let ne = IsoProjection.project(interior.maxX, interior.minY)
        let se = IsoProjection.project(interior.maxX, interior.maxY)
        let sw = IsoProjection.project(interior.minX, interior.maxY)
        let width = ne.x - sw.x, height = se.y - nw.y
        let rect = CGRect(x: sw.x, y: nw.y, width: width, height: height)
        guard rect.intersects(visibleRect) else { return }
        var mist = context
        mist.clip(to: canyon.opening)
        let opacity = 0.17 - 0.08 * sample.night
        let firstKey = renderStyle == .sprites ? spriteAtlas.firstAvailableKey(Self.chasmMistKeys) : nil
        let secondKey = firstKey != nil && spriteAtlas.hasSprite(key: "chasm.mist.1") ? "chasm.mist.1" : firstKey
        var radiusX: CGFloat = 88
        var radiusY: CGFloat = 22
        if firstKey != nil {
            for key in Self.chasmMistKeys {
                guard let bounds = spriteAtlas.projectedSpriteBounds(key: key, at: .zero) else { continue }
                radiusX = max(radiusX, max(-bounds.minX, bounds.maxX) * Self.chasmMistMaxScale)
                radiusY = max(radiusY, max(-bounds.minY, bounds.maxY) * Self.chasmMistMaxScale)
            }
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
                          kaiju: CityWorldDirector.KaijuPose, titan: CGRect, time: TimeInterval) -> (CGPoint?, CGPoint?) {
        func visible(_ projected: CGPoint) -> CGPoint? {
            let point = camera.apply(projected)
            return CGRect(origin: .zero, size: size).contains(point) ? point : nil
        }
        var hotRoof: CGPoint?
        var hottest = -Double.infinity
        for plot in plan.visiblePlots {
            guard let node = mood.nodesByPlotID[plot.id], node.isHot,
                  let host = eraHost(for: plot) ?? visiblePavilions(for: plot).first else { continue }
            let temperature = mood.slotTelemetry(plotID: plot.id)?.temperatureCelsius ?? node.temperatureCelsius ?? 0
            guard temperature > hottest else { continue }
            let roof = renderStyle == .voxel ? CityVoxelBuildings.roofAnchor(plot: plot, building: host)
                : CityWorldAnchor(x: plot.x + host.ox + host.bw / 2, y: plot.y + host.oy + host.bd / 2,
                                  z: CityScale.plotSlabHeight + min(host.h, Self.maxBuildingWorldHeight))
            if let point = visible(IsoProjection.project(roof.x, roof.y, roof.z)) {
                hotRoof = point
                hottest = temperature
            }
        }
        let monster = visible(IsoProjection.project(kaiju.x, kaiju.y, 2))
        let golem = visible(CGPoint(x: titan.midX, y: titan.minY + titan.height * 0.22))
        if let hotRoof {
            let preferGolem = CityWeatherFX.lightningPrefersTitan(time: time)
            return (hotRoof, preferGolem ? golem ?? monster : monster ?? golem)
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

    /// A crisp pixel-art moon: stepped halo, 1-pixel rim, a soft terminator
    /// and a few maria, drawn on a whole-pixel grid.
    private func drawPixelMoon(context: inout GraphicsContext, center: CGPoint, diameter: CGFloat,
                               presence: Double, waxing: Bool) {
        let cells = 16
        let pixel = max(2, (diameter / CGFloat(cells)).rounded())
        let origin = CGPoint(x: (center.x / pixel).rounded() * pixel - CGFloat(cells / 2) * pixel,
                             y: (center.y / pixel).rounded() * pixel - CGFloat(cells / 2) * pixel)
        let r = CGFloat(cells) / 2
        func rect(_ i: Int, _ j: Int) -> CGRect {
            CGRect(x: origin.x + CGFloat(i) * pixel, y: origin.y + CGFloat(j) * pixel, width: pixel, height: pixel)
        }
        var halo = [Path(), Path()], rim = Path(), lit = Path(), shade = Path(), maria = Path(), glint = Path()
        let mare: Set<Int> = [5 * 16 + 9, 5 * 16 + 10, 6 * 16 + 10, 9 * 16 + 5, 9 * 16 + 6, 10 * 16 + 6,
                              11 * 16 + 10, 4 * 16 + 5, 12 * 16 + 7, 12 * 16 + 8]
        for j in -3..<(cells + 3) {
            for i in -3..<(cells + 3) {
                let dx = CGFloat(i) + 0.5 - r, dy = CGFloat(j) + 0.5 - r
                let d = (dx * dx + dy * dy).squareRoot()
                if d > r {
                    if d <= r + 1.5 { halo[0].addRect(rect(i, j)) } else if d <= r + 3 { halo[1].addRect(rect(i, j)) }
                    continue
                }
                if d > r - 1 {
                    rim.addRect(rect(i, j))
                } else if (waxing ? -dx : dx) > r * 0.52 - abs(dy) * 0.18 {
                    shade.addRect(rect(i, j))
                } else if mare.contains(j * 16 + i) {
                    maria.addRect(rect(i, j))
                } else if (j == 3 && (i == 6 || i == 7)) || (j == 4 && i == 4) {
                    glint.addRect(rect(i, j))
                } else {
                    lit.addRect(rect(i, j))
                }
            }
        }
        context.fill(halo[1], with: .color(Color(red: 0.78, green: 0.80, blue: 0.95).opacity(0.07 * presence)))
        context.fill(halo[0], with: .color(Color(red: 0.86, green: 0.87, blue: 0.97).opacity(0.14 * presence)))
        context.fill(lit, with: .color(Color(red: 0.96, green: 0.93, blue: 0.81).opacity(presence)))
        context.fill(maria, with: .color(Color(red: 0.84, green: 0.81, blue: 0.70).opacity(presence)))
        context.fill(shade, with: .color(Color(red: 0.74, green: 0.73, blue: 0.70).opacity(presence)))
        context.fill(rim, with: .color(Color(red: 0.82, green: 0.80, blue: 0.72).opacity(presence)))
        context.fill(glint, with: .color(Color(red: 1, green: 0.99, blue: 0.93).opacity(presence)))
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
        let diameter = min(size.width, size.height) * 0.064
        let position = CityLighting.celestialPosition(palette: sample)
        let pigment = Self.mixed(CalmCityStyle.sun, CalmCityStyle.coral, min(0.9, sample.tintAmount * 2.6))
        if pixelStepped {
            let anchor = Self.printedCelestialAnchor(arc: position)
            let center = CGPoint(x: size.width * anchor.x, y: size.height * anchor.y)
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
            let center = CGPoint(x: size.width * position.x, y: size.height * position.y)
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

    /// The silhouette of a swept rectangle has six vertices. Start at the
    /// opposite corner for each sign so the hull never folds over itself.
    static func realtimeShadowQuad(
        x: CGFloat, y: CGFloat, bw: CGFloat, bd: CGFloat, h: CGFloat,
        lighting: CityLighting.Sample, z: CGFloat = CityScale.plotSlabHeight
    ) -> [CGPoint]? {
        guard lighting.shadowOpacity > 0, h > 0, bw > 0, bd > 0 else { return nil }
        let delta = lighting.displacement(height: h)
        let x0 = delta.width < 0 ? x + bw : x, x1 = delta.width < 0 ? x : x + bw
        let y0 = delta.height < 0 ? y + bd : y, y1 = delta.height < 0 ? y : y + bd
        let dx = delta.width, dy = delta.height
        return [IsoProjection.project(x0, y0, z), IsoProjection.project(x1, y0, z),
                IsoProjection.project(x1 + dx, y0 + dy, z), IsoProjection.project(x1 + dx, y1 + dy, z),
                IsoProjection.project(x0 + dx, y1 + dy, z), IsoProjection.project(x0, y1, z)]
    }

    func drawBaseWorld(
        context: inout GraphicsContext,
        size: CGSize,
        sample: CityPalette.Sample,
        camera: CityCamera,
        band: ZoomBand,
        storm: Bool = false,
        roadCondition: CityRoadCondition? = nil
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
        CityGroundPlatePainter(scape: scape, staticPaths: staticPaths, spriteAtlas: spriteAtlas,
                               renderStyle: renderStyle, roadCondition: roadCondition)
            .drawBaseWorld(
                context: &drawing,
                visibleRect: plan.visibleRect,
                sample: sample,
                band: band,
                storm: storm
            )
        drawing.apply(to: &context)
    }

    /// The near rim hides the lower rock, but the deck can rise above the far rim.
    func clipCanyonDepth(_ context: inout GraphicsContext) {
        guard let canyon = staticPaths.canyon else { return }
        context.clip(to: canyon.depthClip)
    }

    func drawPowerChain(context: inout GraphicsContext, pose: SitePose, load: Double, time: TimeInterval) {
        guard pose.powered else { return }
        let socket = pose.tetherSocket, anchor = pose.site.powerAnchor
        let a = IsoProjection.project(socket.x, socket.y, socket.z)
        let b = IsoProjection.project(anchor.x, anchor.y, anchor.z)
        let core = Color(red: 0.39, green: 0.91, blue: 1)
        let links = max(2, Int(hypot(b.x - a.x, b.y - a.y) / 4.5))
        var strand = Path(), rings = Path(), pulses = Path()
        strand.move(to: a)
        strand.addLine(to: b)
        let phase = reduceMotion ? 0 : Int((time * (5 + 7 * load)).truncatingRemainder(dividingBy: 8))
        for i in 0...links {
            let t = CGFloat(i) / CGFloat(links)
            let x = a.x + (b.x - a.x) * t, y = a.y + (b.y - a.y) * t
            let width: CGFloat = i.isMultiple(of: 2) ? 3.9 : 2.25
            let link = CGRect(x: x - width / 2, y: y - 1.3, width: width, height: 2.6)
            rings.addRect(link)
            if ((i - phase) & 7) < 2 { pulses.addRect(link.insetBy(dx: 0.45, dy: 0.48)) }
        }
        context.stroke(strand, with: .color(core.opacity(0.16 + load * 0.16)), lineWidth: 9)
        context.stroke(strand, with: .color(CalmCityStyle.ink.color), lineWidth: 3.3)
        context.stroke(strand, with: .color(core.opacity(0.48 + 0.45 * load)), lineWidth: 1.1)
        context.fill(rings, with: .color(core.opacity(0.70 + 0.30 * load)))
        context.fill(pulses, with: .color(Color.white.opacity(0.82)))
        for end in [a, b] {
            let collar = CGRect(x: end.x - 3.4, y: end.y - 2.7, width: 6.8, height: 5.4)
            context.fill(Path(collar), with: .color(CalmCityStyle.ink.color))
            context.fill(Path(collar.insetBy(dx: 1.2, dy: 1.1)), with: .color(core))
        }
    }

    func drawIslandContact(context: inout GraphicsContext, pose: SitePose) {
        guard !pose.powered else { return }
        let foot = pose.site.contactPoint
        fillSoftRadialEllipse(context: &context, center: IsoProjection.project(foot.x, foot.y, pose.undersideZ),
                              radiusX: 21, radiusY: 10, color: Self.shadowInk.opacity(0.50))
    }

    func drawCivicIsland(context: inout GraphicsContext, plot: CityPlot, pose: SitePose,
                         sample: CityPalette.Sample, time: TimeInterval, load: Double) {
        clipCanyonDepth(&context)
        drawIslandContact(context: &context, pose: pose)
        let texels = CityVoxelProps.islandTexelsPerUnit
        let width = max(1, Int((plot.w * texels).rounded()))
        let depth = max(1, Int((plot.d * texels).rounded()))
        let variant = Self.byteHash(plot.id) & 7
        let surfaceZ = pose.deckZ
        let x = plot.x + plot.w / 2, y = plot.y + plot.d / 2
        let anchor = IsoProjection.project(x, y, surfaceZ)
        func stamp(_ context: inout GraphicsContext, key: String, at point: CGPoint,
                   extraLights: [CityPixelLight] = [], build: () -> CityVoxelStack) {
            if voxelFrame != nil {
                drawVoxel(context: &context, key: key, at: point, surfaceZ: surfaceZ, scale: CityScale.islandScale,
                          extraLights: extraLights, build: build)
            } else {
                let sprite = CityVoxelCache.shared.sprite(key: key, angle: 0, sample: sample, lights: extraLights,
                                                         storm: storm, flash: false,
                                                         modelScale: Float(CityScale.islandScale), stride: 1) { build().rasterize() }
                sprite.draw(in: context, at: point, scale: CityScale.islandScale, frame: nil)
            }
        }
        guard pose.powered else {
            let type = plot.civicArchetype
            stamp(&context, key: "island.talus.\(width).\(depth).\(variant).\(type.rawValue)", at: anchor) {
                CityVoxelProps.settledIsland(width: width, depth: depth, variant: variant, archetype: type)
            }
            return
        }
        let night = (sample.night * 16).rounded() / 16
        let spill = CityVoxelProps.chasmBounce(width: width, depth: depth, night: night)
        let era = runtimeEra(for: plot)
        let waterfall = pose.waterfall != nil
        stamp(&context, key: "island.slate.\(width).\(depth).\(variant).\(waterfall).e\(era.rawValue)", at: anchor, extraLights: spill) {
            CityVoxelProps.floatingIsland(width: width, depth: depth, variant: variant, waterfall: waterfall, era: era)
        }
        drawPowerChain(context: &context, pose: pose, load: load, time: time)
        CityVoxelProps.forEachIslandCrystal(width: width, depth: depth, variant: variant, waterfall: waterfall, era: era) { crystal in
            let p = crystal.glint
            let facet = IsoProjection.project(x + CGFloat(p.x) / texels, y + CGFloat(p.y) / texels, surfaceZ + CGFloat(p.z) / texels)
            CityWeatherFX.drawIslandCrystalGlow(context: &context, at: facet, load: load,
                                               time: reduceMotion ? 0 : time, era: era, crystalBlue: crystal.blue)
        }
        guard let fall = pose.waterfall else { return }
        let lip = IsoProjection.project(fall.lip.x, fall.lip.y, surfaceZ)
        let phase = reduceMotion ? 0 : Int((time * (1 + 1.4 * load) * 4).rounded(.down)) & 3
        let span = CityVoxelProps.islandSpillHalfWidth(depth: depth)
        let drop = fall.dropTexels
        stamp(&context, key: "island.waterfall.\(span).\(drop).\(phase)", at: lip) {
            CityVoxelProps.islandWaterfall(halfWidth: span, drop: drop, phase: phase)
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
