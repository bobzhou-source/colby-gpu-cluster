import AppKit
import SwiftUI

extension CityRenderer {
    // MARK: - Live river and shared geometry

    private static var cachedWaterShimmer: (step: Int, values: [(distribution: Double, opacity: Double)])?


    private static func waterShimmerValues(for date: Date) -> [(distribution: Double, opacity: Double)] {
        let step = Int(floor(date.timeIntervalSinceReferenceDate / 0.3))
        if let cachedWaterShimmer, cachedWaterShimmer.step == step { return cachedWaterShimmer.values }
        let values = (0..<36).map { index in
            (
                Double(Self.byteHash("shimmer-\(index)-\(step)") & 0xffff) / 65_535,
                Double(Self.byteHash("shimmer-alpha-\(index)-\(step)") & 0xffff) / 65_535
            )
        }
        cachedWaterShimmer = (step, values)
        return values
    }

    /// The two trees on the braided river island, which stand on the water
    /// layer's sand ring.
    nonisolated static let riverIslandTrees: [Tree] = {
        let islandMid = (CityScape.riverIslandRange.lowerBound + CityScape.riverIslandRange.upperBound) / 2
        return [(CGFloat(-1.4), CGFloat(0.8)), (CGFloat(1.6), CGFloat(0.6))].map { offset, size in
            let world = CityScape.riverPoint(islandMid + offset * 0.012, lateral: CityScape.riverIslandLateral + offset)
            return Tree(x: world.x, y: world.y, size: size)
        }
    }()

    /// One quiet-life sample station on the river centerline. Stations are
    /// spaced 2.5 world units apart along the polyline; the station index
    /// hash picks the feature (0-2 lily cluster, 3 reeds, 4 ripple ring,
    /// 5 none), so the static base pass and the live overlay agree on
    /// placement.
    private func riverLifeStations() -> [(index: Int, s: CGFloat, x: CGFloat, y: CGFloat)] {
        let stations = CityScape.riverStations
        var result: [(index: Int, s: CGFloat, x: CGFloat, y: CGFloat)] = []
        var nextMark: CGFloat = 0
        var travelled: CGFloat = 0
        var index = 0
        for (a, b) in zip(stations, stations.dropFirst()) {
            let segment = ((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y)).squareRoot()
            while segment > 0, travelled + segment >= nextMark {
                let t = (nextMark - travelled) / segment
                result.append((
                    index: index,
                    s: a.s + (b.s - a.s) * t,
                    x: a.x + (b.x - a.x) * t,
                    y: a.y + (b.y - a.y) * t
                ))
                index += 1
                nextMark += 2.5
            }
            travelled += segment
        }
        return result
    }

    /// The bridge deck hides the river beneath it: nothing is placed within
    /// 6 world units of the deck centerline.
    private func riverLifeNearBridge(x: CGFloat, y: CGFloat) -> Bool {
        let deck = scape.bridgeDeck
        let midY = (deck.min.1 + deck.max.1) / 2
        let clampedX = min(max(x, deck.min.0), deck.max.0)
        let dx = x - clampedX, dy = y - midY
        return dx * dx + dy * dy < 36
    }

    /// Projected length of one ground-plane world unit (pre-camera), for
    /// sizing screen-space sprites in world terms.
    private var riverLifeUnit: CGFloat {
        (IsoProjection.s * IsoProjection.s + IsoProjection.fy * IsoProjection.fy).squareRoot()
    }

    /// Hash-jittered open-water lateral offset that stays clear of the
    /// braided island lens (same clamp as the sparkle pass).
    private func riverLifeOpenLateral(s: CGFloat, hash: UInt) -> CGFloat {
        let fraction = CGFloat((hash >> 12) % 101) / 101
        var lateral = (fraction - 0.5) * 2 * (CityScape.riverHalfWidth(s) - 1.5)
        let lens = CityScape.riverIslandHalfLens(s)
        if lens > 0, lateral > CityScape.riverIslandLateral - lens - 1 {
            lateral = CityScape.riverIslandLateral - lens - 1.5
        }
        return lateral
    }

    func drawWaterShimmer(
        context: inout GraphicsContext,
        date: Date,
        sample: CityPalette.Sample,
        speedMultiplier: Double = 1.0
    ) {
        guard CityRenderPolicies.canDrawWaterShimmer(scape.river) else { return }
        let tempoDate = reduceMotion ? date : Date(timeIntervalSinceReferenceDate: date.timeIntervalSinceReferenceDate * max(0.1, speedMultiplier))
        for (index, value) in Self.waterShimmerValues(for: tempoDate).enumerated() {
            let hash = value.distribution
            guard hash >= 0.5 else { continue }
            let s = (CGFloat(Double(index % 9)) / 9 + CGFloat(hash) * 0.08).truncatingRemainder(dividingBy: 1)
            // The bridge deck hides the corridor stretch; skip unseen sparkle.
            if (0.46...0.62).contains(s) { continue }
            var lateral = (CGFloat(hash) - 0.5) * 2 * (CityScape.riverHalfWidth(s) - 1.5)
            // Keep sparkle off the island lens.
            let lens = CityScape.riverIslandHalfLens(s)
            if lens > 0, lateral > CityScape.riverIslandLateral - lens - 1 {
                lateral = CityScape.riverIslandLateral - lens - 1.5
            }
            let world = CityScape.riverPoint(s, lateral: lateral)
            let point = IsoProjection.project(world.x, world.y, 0.02)
            context.fill(Path(CGRect(x: point.x, y: point.y, width: 1.8 + 3.2 * hash, height: 1.1)), with: .color(Color(red: 0.745, green: 0.839, blue: 1).opacity(0.08 + 0.26 * value.opacity)))
        }
        drawRiverRippleRings(context: &context, date: tempoDate)
        drawRiverDucks(context: &context, date: date, sample: sample, speedMultiplier: speedMultiplier)
    }

    /// Expanding-fading ripple rings at the hash-picked ripple stations:
    /// two concentric ink rings per station, radius looping 0.3 -> 0.9
    /// world units over 3 s, phased by the station hash. Reduced motion
    /// swaps the loop for a pair of static faint rings.
    private func drawRiverRippleRings(context: inout GraphicsContext, date: Date) {
        let seconds = date.timeIntervalSinceReferenceDate
        let ink = CalmCityStyle.ink.color
        for station in riverLifeStations() {
            let hash = UInt(bitPattern: Self.byteHash("river-life-\(station.index)"))
            guard hash % 6 == 4, !riverLifeNearBridge(x: station.x, y: station.y) else { continue }
            let world = CityScape.riverPoint(station.s, lateral: riverLifeOpenLateral(s: station.s, hash: hash))
            let center = IsoProjection.project(world.x, world.y, 0.02)
            if reduceMotion {
                for (radius, opacity) in [(0.5, 0.05), (0.85, 0.03)] as [(CGFloat, Double)] {
                    context.stroke(
                        Path(ellipseIn: riverLifeRingRect(center: center, radius: radius)),
                        with: .color(ink.opacity(opacity)),
                        lineWidth: 0.6
                    )
                }
            } else {
                let phase = seconds / 3 + Double((hash >> 8) % 97) / 97
                for ring in 0..<2 {
                    let progress = CGFloat((phase + Double(ring) * 0.5).truncatingRemainder(dividingBy: 1))
                    let radius = 0.3 + 0.6 * progress
                    let opacity = (ring == 0 ? 0.10 : 0.06) * Double(1 - progress * 0.75)
                    context.stroke(
                        Path(ellipseIn: riverLifeRingRect(center: center, radius: radius)),
                        with: .color(ink.opacity(opacity)),
                        lineWidth: 0.6
                    )
                }
            }
        }
    }

    /// Ground-plane circle of `radius` world units as a screen-space ellipse rect.
    private func riverLifeRingRect(center: CGPoint, radius: CGFloat) -> CGRect {
        let rx = radius * IsoProjection.s * 1.414_213_562
        let ry = radius * IsoProjection.fy * 1.414_213_562
        return CGRect(x: center.x - rx, y: center.y - ry, width: rx * 2, height: ry * 2)
    }

    /// Three toy ducks drifting slowly down-river, each on its own hashed
    /// lane: paper body, head dot ahead along the travel direction, tiny
    /// marigold beak, and a soft fading V wake. The drift loops the river
    /// in ~250 s; reduced motion freezes the flock at evenly spaced
    /// stations. The bridge deck hides the corridor stretch, so a duck
    /// under it is skipped like the sparkle. Ducks darken slightly toward
    /// dusk (ink mix scaled by the night amount).
    private func drawRiverDucks(
        context: inout GraphicsContext,
        date: Date,
        sample: CityPalette.Sample,
        speedMultiplier: Double = 1.0
    ) {
        let tempo = max(0.1, speedMultiplier)
        let seconds = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate * tempo
        let unit = riverLifeUnit
        let duskMix = 0.15 * sample.night
        let bodyColor = Self.mixed(CalmCityStyle.paper, CalmCityStyle.ink, duskMix).color
        let headColor = Self.mixed(Self.mixed(CalmCityStyle.paper, CalmCityStyle.marigold, 0.2), CalmCityStyle.ink, duskMix).color
        let beakColor = Self.mixed(CalmCityStyle.marigold, CalmCityStyle.ink, duskMix).color
        let wakeColor = Self.mixed(CalmCityStyle.water, CalmCityStyle.paper, 0.5).color
        let duckKey = spriteAtlas.firstAvailableKey(["prop.duck.anim"])
        for duck in 0..<3 {
            let hash = UInt(bitPattern: Self.byteHash("river-duck-\(duck)"))
            let phase = reduceMotion
                ? Double(duck) / 3
                : (Double(duck) / 3 + seconds * 0.004).truncatingRemainder(dividingBy: 1)
            let s = CGFloat(phase)
            var lateral = (CGFloat((hash >> 6) % 81) / 81 - 0.5) * (CityScape.riverHalfWidth(s) - 2)
            let lens = CityScape.riverIslandHalfLens(s)
            if lens > 0, lateral > CityScape.riverIslandLateral - lens - 1 {
                lateral = CityScape.riverIslandLateral - lens - 1.5
            }
            let world = CityScape.riverPoint(s, lateral: lateral)
            guard !riverLifeNearBridge(x: world.x, y: world.y) else { continue }
            let point = IsoProjection.project(world.x, world.y, 0.02)
            // Screen-space heading from the flow direction at this station.
            let aheadWorld = CityScape.riverPoint(min(1, s + 0.01), lateral: lateral)
            let behindWorld = CityScape.riverPoint(max(0, s - 0.01), lateral: lateral)
            let ahead = IsoProjection.project(aheadWorld.x, aheadWorld.y, 0.02)
            let behind = IsoProjection.project(behindWorld.x, behindWorld.y, 0.02)
            let rawDir = CGPoint(x: ahead.x - behind.x, y: ahead.y - behind.y)
            let dirLen = (rawDir.x * rawDir.x + rawDir.y * rawDir.y).squareRoot()
            guard dirLen > 0.001 else { continue }
            let dir = CGPoint(x: rawDir.x / dirLen, y: rawDir.y / dirLen)
            let perp = CGPoint(x: -dir.y, y: dir.x)
            // Soft V wake trailing from the rear, fading outward.
            let rear = CGPoint(x: point.x - dir.x * 0.2 * unit, y: point.y - dir.y * 0.2 * unit)
            for side in [-1.0, 1.0] as [Double] {
                let sign = CGFloat(side)
                let mid = CGPoint(
                    x: rear.x - dir.x * 0.25 * unit + perp.x * sign * 0.07 * unit,
                    y: rear.y - dir.y * 0.25 * unit + perp.y * sign * 0.07 * unit
                )
                let tip = CGPoint(
                    x: rear.x - dir.x * 0.5 * unit + perp.x * sign * 0.18 * unit,
                    y: rear.y - dir.y * 0.5 * unit + perp.y * sign * 0.18 * unit
                )
                stroke(context: &context, [rear, mid], color: wakeColor.opacity(0.5), width: 0.8)
                stroke(context: &context, [mid, tip], color: wakeColor.opacity(0.2), width: 0.7)
            }
            if let duckKey {
                let bob = reduceMotion ? 0 : CGFloat(sin(date.timeIntervalSinceReferenceDate * 3.2 + Double(duck) * 1.9)) * 0.45
                if spriteAtlas.drawAnySprite(
                    key: duckKey,
                    context: &context,
                    at: CGPoint(x: point.x, y: point.y + bob),
                    flipX: dir.x > 0,
                    time: date.timeIntervalSinceReferenceDate,
                    phaseOffset: Double(duck) * 0.85,
                    speedMultiplier: tempo,
                    reduceMotion: reduceMotion,
                    sample: sample,
                    litFraction: 0.0
                ) {
                    continue
                }
            }
            // Body, head, beak.
            let bodyW = 0.4 * unit, bodyH = 0.25 * unit
            context.fill(
                Path(ellipseIn: CGRect(x: point.x - bodyW / 2, y: point.y - bodyH / 2, width: bodyW, height: bodyH)),
                with: .color(bodyColor)
            )
            let head = CGPoint(x: point.x + dir.x * 0.28 * unit, y: point.y + dir.y * 0.28 * unit - 0.05 * unit)
            let headR = 0.08 * unit
            context.fill(
                Path(ellipseIn: CGRect(x: head.x - headR, y: head.y - headR * 0.9, width: headR * 2, height: headR * 1.8)),
                with: .color(headColor)
            )
            var beak = Path()
            let beakBase = CGPoint(x: head.x + dir.x * headR * 0.8, y: head.y + dir.y * headR * 0.8)
            let beakTip = CGPoint(x: head.x + dir.x * (headR + 0.08 * unit), y: head.y + dir.y * (headR + 0.08 * unit))
            beak.move(to: CGPoint(x: beakBase.x + perp.x * 0.03 * unit, y: beakBase.y + perp.y * 0.03 * unit))
            beak.addLine(to: CGPoint(x: beakBase.x - perp.x * 0.03 * unit, y: beakBase.y - perp.y * 0.03 * unit))
            beak.addLine(to: beakTip)
            beak.closeSubpath()
            context.fill(beak, with: .color(beakColor))
        }
    }

    // MARK: - Legacy riverbed and bridge drawing

    private func drawBridge(context: inout GraphicsContext, sample: CityPalette.Sample, roadFill: Color) {
        let deck = scape.bridgeDeck
        if spriteAtlas.hasSprite(key: "prop.bridge") {
            let bridgeCenter = IsoProjection.project(78, 81.2, 0.05)
            if spriteAtlas.drawStaticSprite(
                key: "prop.bridge",
                context: &context,
                at: bridgeCenter,
                sample: sample,
                litFraction: sample.night > 0.2 ? 1.0 : 0.35,
                scaleMultiplier: 1.50,
                flipX: true
            ) {
                return
            }
        }
        let bridgeCenter = IsoProjection.project(
            (deck.min.0 + deck.max.0) / 2,
            (deck.min.1 + deck.max.1) / 2,
            0.05
        )
        if !spriteAtlas.drawStaticSprite(
            key: "prop.bridge",
            context: &context,
            at: bridgeCenter,
            sample: sample,
            litFraction: sample.night > 0.2 ? 1.0 : 0.35,
            flipX: true
        ) {
            context.fill(staticPaths.bridgeTop, with: .color(nightified(CalmCityStyle.paper, sample: sample)))
            context.fill(staticPaths.bridgeSoutheast, with: .color(roadFill))
            context.fill(staticPaths.bridgeSouthwest, with: .color(roadFill))
        }
    }

    /// Designed toy water for the meandering river: sandy shore ring under
    /// the fill, a darker deep channel tracing the thalweg, a braided island
    /// with its own trees, a downstream lagoon, hashed ripple dashes, lily
    /// pads, one moored rowboat, and station-hashed quiet life (lily
    /// clusters, reed clumps, one small wooden dock). Pure scape geometry
    /// + palette sample,
    /// so the retained base stays byte-identical when jobs change. Props
    /// keep to along-flow windows clear of the bridge corridor
    /// (s ~ 0.38...0.66) and >= 0.03 in s away from the pinned
    /// river-separation sample stations.
    private func drawWater(context: inout GraphicsContext, sample: CityPalette.Sample, band: ZoomBand = .province) {
        let pixelArtActive = spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0
        // Shore band first: a widened warm stroke reads as sandy banks.
        let shore = Self.mixed(CalmCityStyle.paper, CalmCityStyle.marigold, 0.16)
        context.stroke(
            staticPaths.river,
            with: .color(nightified(shore, sample: sample)),
            style: StrokeStyle(lineWidth: 7, lineCap: pixelArtActive ? .square : .round, lineJoin: pixelArtActive ? .miter : .round)
        )
        context.fill(staticPaths.river, with: .color(nightified(CalmCityStyle.water, sample: sample)))
        // Shallow rim: a light, sand-warmed band hugging the banks inside the
        // fill, so the water ramps shore -> shallow -> open -> deep channel
        // instead of reading as one flat sticker.
        var shallowLayer = context
        shallowLayer.clip(to: staticPaths.river)
        if pixelArtActive {
            let shelfOuter = Self.mixed(CalmCityStyle.water, CalmCityStyle.paper, 0.38)
            let shelfInner = Self.mixed(CalmCityStyle.water, CalmCityStyle.paper, 0.20)
            shallowLayer.stroke(
                staticPaths.river,
                with: .color(nightified(shelfOuter, sample: sample).opacity(0.88)),
                style: StrokeStyle(lineWidth: 6.5, lineCap: .square, lineJoin: .miter)
            )
            shallowLayer.stroke(
                staticPaths.river,
                with: .color(nightified(shelfInner, sample: sample).opacity(0.76)),
                style: StrokeStyle(lineWidth: 3.4, lineCap: .square, lineJoin: .miter)
            )
        } else {
            let shallow = Self.mixed(CalmCityStyle.water, CalmCityStyle.paper, 0.36)
            shallowLayer.stroke(
                staticPaths.river,
                with: .color(nightified(shallow, sample: sample).opacity(0.85)),
                style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round)
            )
        }
        let stations = CityScape.riverStations
        guard stations.count > 2 else { return }
        func spot(_ s: CGFloat, _ lateral: CGFloat) -> CGPoint {
            let world = CityScape.riverPoint(s, lateral: lateral)
            return IsoProjection.project(world.x, world.y, 0)
        }
        func bankOffsets(_ s: CGFloat) -> (west: CGFloat, east: CGFloat) {
            (-CityScape.riverHalfWidth(s), CityScape.riverHalfWidth(s) + CityScape.riverLagoonBulge(s))
        }
        // Deep channel: follows the meander down the middle and pinches
        // around the island's west shore, so the water reads as depth
        // instead of a flat sticker.
        let deep = nightified(Self.mixed(CalmCityStyle.water, CalmCityStyle.ink, 0.24), sample: sample)
        func channelEast(_ station: CityScape.RiverStation) -> CGFloat {
            min(-station.west * 0.45, CityScape.riverIslandLateral - CityScape.riverIslandHalfLens(station.s) - 0.9)
        }
        var channel = Path()
        channel.move(to: spot(stations[0].s, stations[0].west * 0.45))
        for station in stations.dropFirst() {
            channel.addLine(to: spot(station.s, station.west * 0.45))
        }
        for station in stations.reversed() {
            channel.addLine(to: spot(station.s, channelEast(station)))
        }
        channel.closeSubpath()
        context.fill(channel, with: .color(deep.opacity(0.85)))
        context.stroke(
            staticPaths.river,
            with: .color(nightified(Self.mixed(CalmCityStyle.water, CalmCityStyle.ink, 0.35), sample: sample)),
            lineWidth: 1.2
        )
        // Braided island: sand ring, meadow center, and a couple of trees.
        context.fill(staticPaths.riverIsland, with: .color(nightified(shore, sample: sample)))
        context.stroke(
            staticPaths.riverIsland,
            with: .color(nightified(Self.mixed(CalmCityStyle.water, CalmCityStyle.ink, 0.35), sample: sample)),
            lineWidth: 1
        )
        let islandMid = (CityScape.riverIslandRange.lowerBound + CityScape.riverIslandRange.upperBound) / 2
        let meadowCenter = spot(islandMid, CityScape.riverIslandLateral)
        context.fill(
            Path(ellipseIn: CGRect(x: meadowCenter.x - 9, y: meadowCenter.y - 4, width: 18, height: 8)),
            with: .color(nightified(CalmCityStyle.ground, sample: sample).opacity(0.9))
        )
        // The island's two trees stand in the world depth pass
        // (`riverIslandTrees`); their shadows join the ground layer's.
        // Static toy-water ripples / stepped pixel current streaks: pale hashed dashes, no animation cost.
        let rippleWindows: [(s0: CGFloat, s1: CGFloat, f0: CGFloat, f1: CGFloat)] = [
            (0.13, 0.30, -0.65, -0.30),
            (0.36, 0.41, -0.45, 0.45),
            (0.62, 0.67, -0.45, 0.45),
            (0.78, 0.82, -0.45, 0.45),
            (0.83, 0.89, 0.25, 0.70),
        ]
        let ripple = nightified(Self.mixed(CalmCityStyle.water, CalmCityStyle.paper, 0.55), sample: sample)
        if pixelArtActive {
            let brightFoam = nightified(Self.mixed(CalmCityStyle.water, CalmCityStyle.paper, 0.80), sample: sample)
            var midStreaks = Path()
            var foamStreaks = Path()
            for index in 0..<18 {
                let hash = UInt(bitPattern: Self.byteHash("ripple-\(index)"))
                let window = rippleWindows[index % rippleWindows.count]
                let s = window.s0 + (window.s1 - window.s0) * CGFloat(hash % 89) / 89
                let fraction = window.f0 + (window.f1 - window.f0) * CGFloat((hash >> 8) % 71) / 71
                let offsets = bankOffsets(s)
                let lateral = fraction * ((fraction < 0 ? -offsets.west : offsets.east) - 1.2)
                let point = spot(s, lateral)
                let px = point.x.rounded()
                let py = point.y.rounded()
                let segW: CGFloat = 2.0 + CGFloat((hash >> 16) % 2)
                midStreaks.addRect(CGRect(x: px - segW, y: py, width: segW * 2, height: 1.0))
                midStreaks.addRect(CGRect(x: px + segW * 0.6, y: py - 0.8, width: segW, height: 1.0))
                if index % 2 == 0 {
                    foamStreaks.addRect(CGRect(x: px - segW * 0.5, y: py, width: segW, height: 1.0))
                }
            }
            context.fill(midStreaks, with: .color(ripple.opacity(0.68)))
            context.fill(foamStreaks, with: .color(brightFoam.opacity(0.72)))
        } else {
            var dashes = Path()
            for index in 0..<12 {
                let hash = UInt(bitPattern: Self.byteHash("ripple-\(index)"))
                let window = rippleWindows[index % rippleWindows.count]
                let s = window.s0 + (window.s1 - window.s0) * CGFloat(hash % 89) / 89
                let fraction = window.f0 + (window.f1 - window.f0) * CGFloat((hash >> 8) % 71) / 71
                let offsets = bankOffsets(s)
                let lateral = fraction * ((fraction < 0 ? -offsets.west : offsets.east) - 1.2)
                let point = spot(s, lateral)
                let half = 2.2 + CGFloat((hash >> 16) % 5) * 0.55
                dashes.move(to: CGPoint(x: point.x - half, y: point.y))
                dashes.addLine(to: CGPoint(x: point.x + half, y: point.y))
            }
            context.stroke(dashes, with: .color(ripple.opacity(0.7)), style: StrokeStyle(lineWidth: 1.1, lineCap: .round))
        }
        // Lily pads cluster on the island fringe and in the lagoon. Full
        // night attenuation so they go dark with the wild water.
        for index in 0..<8 {
            let hash = UInt(bitPattern: Self.byteHash("lily-\(index)"))
            let s: CGFloat
            let lateral: CGFloat
            if index % 2 == 0 {
                s = CityScape.riverIslandRange.lowerBound
                    + (CityScape.riverIslandRange.upperBound - CityScape.riverIslandRange.lowerBound)
                    * CGFloat(hash % 83) / 83
                lateral = CityScape.riverIslandLateral + CityScape.riverIslandHalfLens(s) + 1.4 + CGFloat((hash >> 8) % 5) * 0.35
            } else {
                s = 0.83 + 0.06 * CGFloat(hash % 83) / 83
                lateral = bankOffsets(s).east * (0.35 + CGFloat((hash >> 8) % 5) * 0.08)
            }
            let point = spot(s, lateral)
            context.fill(Path(ellipseIn: CGRect(x: point.x - 2.6, y: point.y - 1.5, width: 5.2, height: 3)), with: .color(nightified(CalmCityStyle.leafDeep, sample: sample)))
            context.fill(Path(ellipseIn: CGRect(x: point.x - 1.6, y: point.y - 1.1, width: 3.2, height: 1.9)), with: .color(nightified(CalmCityStyle.leaf, sample: sample)))
            if hash % 3 == 0 {
                context.fill(Path(ellipseIn: CGRect(x: point.x - 0.8, y: point.y - 0.9, width: 1.6, height: 1.6)), with: .color(nightified(CalmCityStyle.blossom, sample: sample)))
            }
        }
        // One moored rowboat rests in the lagoon.
        let boatHash = UInt(bitPattern: Self.byteHash("rowboat"))
        let boatS = 0.85 + CGFloat(boatHash % 5) * 0.008
        let boat = spot(boatS, bankOffsets(boatS).east * 0.55)
        if let boatKey = spriteAtlas.firstAvailableKey(["vehicle.rowboat"]),
           spriteAtlas.drawAnySprite(
               key: boatKey,
               context: &context,
               at: boat,
               headingRadians: Double.pi / 4,
               sample: sample,
               litFraction: 0.0
           ) {
            // Rendered via sprite atlas.
        } else {
            let hull = CGRect(x: boat.x - 4.6, y: boat.y - 2.1, width: 9.2, height: 4.2)
            context.fill(Path(ellipseIn: hull), with: .color(nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.85)))
            context.stroke(Path(ellipseIn: hull), with: .color(nightified(CalmCityStyle.coral, sample: sample, attenuation: 0.85)), lineWidth: 1)
            var bench = Path()
            bench.move(to: CGPoint(x: boat.x - 2.2, y: boat.y))
            bench.addLine(to: CGPoint(x: boat.x + 2.2, y: boat.y))
            context.stroke(bench, with: .color(nightified(CalmCityStyle.ink, sample: sample).opacity(0.7)), lineWidth: 1)
        }
        // Station-hashed quiet life: lily clusters, reed clumps, one dock.
        drawRiverBankLife(context: &context, sample: sample)
    }

    /// Static station life for the base pass: lily clusters on open water
    /// and reed clumps leaning on the banks, then one small dock. All
    /// placement is station-hash derived, so the retained base stays
    /// byte-identical when jobs change; tones dim with the night palette.
    private func drawRiverBankLife(context: inout GraphicsContext, sample: CityPalette.Sample) {
        let unit = riverLifeUnit
        let padColor = nightified(Self.mixed(CalmCityStyle.leaf, CalmCityStyle.water, 0.25), sample: sample, attenuation: 0.8)
        let blossomColor = nightified(CalmCityStyle.blossom, sample: sample, attenuation: 0.8)
        let reedColor = nightified(CalmCityStyle.spruce, sample: sample, attenuation: 0.8).opacity(0.8)
        let cattailColor = nightified(Self.mixed(CalmCityStyle.marigold, CalmCityStyle.ink, 0.3), sample: sample, attenuation: 0.8)
        // Reed tips lean 0.08 down-sun: west at sunrise, east at sunset.
        let lean = (x: 0.08 * CGFloat(sample.sunProgress * 2 - 1), y: CGFloat(0.03))
        for station in riverLifeStations() {
            guard !riverLifeNearBridge(x: station.x, y: station.y) else { continue }
            let hash = UInt(bitPattern: Self.byteHash("river-life-\(station.index)"))
            switch hash % 6 {
            case 0, 1, 2:
                // Lily cluster: 2-4 small pads scattered around the station.
                let count = 2 + Int((hash >> 6) % 3)
                let baseLateral = riverLifeOpenLateral(s: station.s, hash: hash)
                for pad in 0..<count {
                    let padHash = UInt(bitPattern: Self.byteHash("river-life-\(station.index)-pad-\(pad)"))
                    let lateral = baseLateral + (CGFloat((padHash >> 4) % 61) / 61 - 0.5) * 1.6
                    let along = (CGFloat((padHash >> 10) % 61) / 61 - 0.5) * 1.8
                    let width = (0.3 + CGFloat((padHash >> 16) % 41) / 41 * 0.2) * unit
                    let world = CityScape.riverPoint(station.s, lateral: lateral)
                    let point = IsoProjection.project(world.x, world.y + along, 0.02)
                    context.fill(
                        Path(ellipseIn: CGRect(x: point.x - width / 2, y: point.y - width * 0.31, width: width, height: width * 0.62)),
                        with: .color(padColor)
                    )
                    if padHash % 5 == 0 {
                        let dot = 0.12 * unit
                        context.fill(
                            Path(ellipseIn: CGRect(x: point.x - dot / 2, y: point.y - dot * 0.31, width: dot, height: dot * 0.62)),
                            with: .color(blossomColor)
                        )
                    }
                }
            case 3:
                // Reed clump: 4 thin stems on the hash-picked bank, some
                // tipped with a cattail.
                let side: CGFloat = (hash >> 9) % 2 == 0 ? -1 : 1
                let bankLateral = side * (CityScape.riverHalfWidth(station.s) + 0.15)
                let world = CityScape.riverPoint(station.s, lateral: bankLateral)
                for stem in 0..<4 {
                    let stemHash = UInt(bitPattern: Self.byteHash("river-life-\(station.index)-reed-\(stem)"))
                    let spread = (CGFloat((stemHash >> 4) % 61) / 61 - 0.5) * 0.7
                    let height = 0.6 + CGFloat((stemHash >> 10) % 41) / 41 * 0.4
                    let base = IsoProjection.project(world.x, world.y + spread, 0)
                    let tip = IsoProjection.project(world.x + lean.x * height, world.y + spread + lean.y * height, height)
                    stroke(context: &context, [base, tip], color: reedColor, width: 0.7)
                    if stemHash % 10 < 3 {
                        context.fill(
                            Path(ellipseIn: CGRect(x: tip.x - 0.55, y: tip.y - 2.1, width: 1.1, height: 2.2)),
                            with: .color(cattailColor)
                        )
                    }
                }
            default:
                break
            }
        }
        drawRiverDock(context: &context, stations: riverLifeStations(), sample: sample)
    }

    /// One small wooden dock on a hash-picked station: a 1.6 x 1.0 plank
    /// platform on four posts, reaching from the bank into the water
    /// perpendicular to the shore. Wood tones match the tree trunks.
    private func drawRiverDock(
        context: inout GraphicsContext,
        stations: [(index: Int, s: CGFloat, x: CGFloat, y: CGFloat)],
        sample: CityPalette.Sample
    ) {
        let eligible = stations.filter { !riverLifeNearBridge(x: $0.x, y: $0.y) }
        guard !eligible.isEmpty else { return }
        let hash = UInt(bitPattern: Self.byteHash("river-life-dock"))
        let station = eligible[Int(hash % UInt(eligible.count))]
        let side: CGFloat = (hash >> 8) % 2 == 0 ? -1 : 1
        // The lagoon bulge widens the east bank; the dock must meet dry land.
        let bulge = side > 0 ? CityScape.riverLagoonBulge(station.s) : 0
        let bankLateral = side * (CityScape.riverHalfWidth(station.s) + bulge + 0.15)
        let anchor = CityScape.riverPoint(station.s, lateral: bankLateral)
        if let dockKey = spriteAtlas.firstAvailableKey(["prop.dock"]),
           spriteAtlas.drawAnySprite(
               key: dockKey,
               context: &context,
               at: IsoProjection.project(anchor.x, anchor.y, 0),
               headingRadians: side > 0 ? 0 : Double.pi,
               flipX: side < 0,
               sample: sample,
               litFraction: 0.0
           ) {
            return
        }
        let length: CGFloat = 1.6, width: CGFloat = 1.0
        let px = side > 0 ? anchor.x - length + 0.25 : anchor.x - 0.25
        let py = anchor.y - width / 2
        let postTop = nightColor(120, 90, 56, sample: sample, attenuation: 0.8)
        let postSE = nightColor(96, 72, 45, sample: sample, attenuation: 0.8)
        let postSW = nightColor(80, 60, 38, sample: sample, attenuation: 0.8)
        for (ox, oy) in [(0.05, 0.05), (0.05, 0.85), (1.45, 0.05), (1.45, 0.85)] as [(CGFloat, CGFloat)] {
            box(context: &context, x: px + ox, y: py + oy, w: 0.1, d: 0.1, h: 0.13, z0: 0, top: postTop, se: postSE, sw: postSW)
        }
        box(
            context: &context, x: px, y: py, w: length, d: width, h: 0.25, z0: 0.13,
            top: nightColor(150, 112, 70, sample: sample, attenuation: 0.8),
            se: nightColor(120, 90, 56, sample: sample, attenuation: 0.8),
            sw: nightColor(100, 75, 47, sample: sample, attenuation: 0.8)
        )
        // Three plank seam lines across the deck.
        let seamColor = nightified(CalmCityStyle.ink, sample: sample, attenuation: 0.8).opacity(0.15)
        for seam in 1...3 {
            let sx = px + length * CGFloat(seam) / 4
            stroke(
                context: &context,
                [IsoProjection.project(sx, py + 0.05, 0.26), IsoProjection.project(sx, py + width - 0.05, 0.26)],
                color: seamColor,
                width: 0.5
            )
        }
    }
}
