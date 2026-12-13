import AppKit
import SwiftUI

/// One shared station field for retained lily pads and live reeds/ripples.
enum CityRiverLife {
    static let stations: [(index: Int, s: CGFloat, x: CGFloat, y: CGFloat, hash: UInt)] = {
        let river = CityScape.riverStations
        var result: [(index: Int, s: CGFloat, x: CGFloat, y: CGFloat, hash: UInt)] = []
        var nextMark: CGFloat = 0
        var travelled: CGFloat = 0
        for (a, b) in zip(river, river.dropFirst()) {
            let segment = hypot(b.x - a.x, b.y - a.y)
            while segment > 0, travelled + segment >= nextMark {
                let t = (nextMark - travelled) / segment
                let index = result.count
                result.append((
                    index: index,
                    s: a.s + (b.s - a.s) * t,
                    x: a.x + (b.x - a.x) * t,
                    y: a.y + (b.y - a.y) * t,
                    hash: UInt(bitPattern: CityRenderer.byteHash("river-life-\(index)"))
                ))
                nextMark += 2.5
            }
            travelled += segment
        }
        return result
    }()

    /// World-space exclusion for the deck and both dry-land abutments.
    static func isNearBridge(x: CGFloat, y: CGFloat) -> Bool {
        CityBridge.natureClearance.contains(CGPoint(x: x, y: y))
    }

    static let unit = (IsoProjection.s * IsoProjection.s + IsoProjection.fy * IsoProjection.fy).squareRoot()

    /// Hash-jittered open-water lateral offset that stays clear of the island.
    static func openLateral(s: CGFloat, hash: UInt) -> CGFloat {
        let fraction = CGFloat((hash >> 12) % 101) / 101
        var lateral = (fraction - 0.5) * 2 * (CityScape.riverHalfWidth(s) - 1.5)
        let lens = CityScape.riverIslandHalfLens(s)
        if lens > 0, lateral > CityScape.riverIslandLateral - lens - 1 {
            lateral = CityScape.riverIslandLateral - lens - 1.5
        }
        return lateral
    }
}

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

    func drawWaterShimmer(
        context: inout GraphicsContext,
        date: Date,
        sample: CityPalette.Sample,
        speedMultiplier: Double,
        mood: ClusterMood,
        policy: CityWorldPolicy,
        visibleRect: CGRect,
        hitSink: CitySceneHitSink?,
        riverAvoidance: CityRiverAvoidance?,
        cthulhu: CityFantasyFrame.Cthulhu?
    ) {
        guard CityRenderPolicies.canDrawWaterShimmer(scape.river) else { return }
        let time = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        let tempoDate = Date(timeIntervalSinceReferenceDate: time * max(0.1, speedMultiplier))
        let visible = visibleRect.insetBy(dx: -6, dy: -3)
        // Voxel water lies in its recessed channel; the camera-side bank
        // hides the strip right under it.
        let voxel = renderStyle == .voxel
        let waterZ = voxel ? CityWaterline.surfaceZ : 0
        var water = context
        if voxel { water.clip(to: waterlineVisibleRegion(height: CityWaterline.surfaceZ + 0.3)) }
        if let cthulhu {
            drawAbyssWater(context: &water, cthulhu: cthulhu, time: tempoDate.timeIntervalSinceReferenceDate,
                           sample: sample, wind: mood.wind, visible: visible)
            drawAbyssShoreFog(context: &context, cthulhu: cthulhu, time: time, wind: mood.wind, visible: visible)
        } else {
            drawCalmRiverSurface(context: &water, tempoDate: tempoDate, z: waterZ, visibleRect: visible)
            if voxel { drawVoxelPortRipples(context: &water, time: time, visibleRect: visible) }
            if policy.wet {
                drawRiverRain(context: &water, storm: mood.tier == .storm, time: time, z: waterZ + 0.03, sample: sample,
                              visibleRect: visible)
            }
        }
        if let pose = Self.rowboatPose(time: time, policy: policy, riverAvoidance: riverAvoidance) {
            if voxel {
                let origin = IsoProjection.project(pose.position.x, pose.position.y, CityWaterline.surfaceZ)
                if visibleRect.insetBy(dx: -18, dy: -12).contains(origin) {
                    var boat = context
                    boat.clip(to: waterlineVisibleRegion(height: CityWaterline.surfaceZ + 0.9))
                    drawVoxelRowboat(context: &boat, at: pose.position, angle: pose.angle, frame: pose.frame)
                }
            } else {
                let mooring = riverAvoidance?.position(Self.rowboatWorldAnchor, bankClearance: 3) ?? Self.rowboatWorldAnchor
                drawMooredRowboat(context: &context, at: mooring, time: time, wind: mood.wind,
                                  sample: sample, visibleRect: visibleRect)
            }
        }
        drawRiverReeds(context: &context, time: time, wind: mood.wind, sample: sample, visibleRect: visibleRect)
        drawRiverDucks(context: &water, date: date, z: waterZ + 0.02, sample: sample, speedMultiplier: speedMultiplier,
                       riverAvoidance: riverAvoidance, hitSink: hitSink)
    }

    private func drawCalmRiverSurface(context: inout GraphicsContext, tempoDate: Date, z: CGFloat, visibleRect: CGRect) {
        for (index, value) in Self.waterShimmerValues(for: tempoDate).enumerated() {
            let hash = value.distribution
            guard hash >= 0.5 else { continue }
            let s = (CGFloat(Double(index % 9)) / 9 + CGFloat(hash) * 0.08).truncatingRemainder(dividingBy: 1)
            var lateral = (CGFloat(hash) - 0.5) * 2 * (CityScape.riverHalfWidth(s) - 1.5)
            // Keep sparkle off the island lens.
            let lens = CityScape.riverIslandHalfLens(s)
            if lens > 0, lateral > CityScape.riverIslandLateral - lens - 1 {
                lateral = CityScape.riverIslandLateral - lens - 1.5
            }
            let world = CityScape.riverPoint(s, lateral: lateral)
            guard !CityRiverLife.isNearBridge(x: world.x, y: world.y) else { continue }
            let point = IsoProjection.project(world.x, world.y, z + 0.02)
            guard visibleRect.contains(point) else { continue }
            let glint = Path(CGRect(x: point.x, y: point.y, width: 1.8 + 3.2 * hash, height: 1.1))
            context.fill(glint, with: .color(Color(red: 0.745, green: 0.839, blue: 1).opacity(0.08 + 0.26 * value.opacity)))
        }
        drawRiverRippleRings(context: &context, date: tempoDate, z: z + 0.02, visibleRect: visibleRect)
    }

    /// Expanding-fading ripple rings at the hash-picked ripple stations:
    /// two concentric ink rings per station, radius looping 0.3 -> 0.9
    /// world units over 3 s, phased by the station hash. Reduced motion
    /// swaps the loop for a pair of static faint rings.
    private func drawRiverRippleRings(context: inout GraphicsContext, date: Date, z: CGFloat, visibleRect: CGRect) {
        let seconds = date.timeIntervalSinceReferenceDate
        let ink = CalmCityStyle.ink.color
        for station in CityRiverLife.stations {
            let hash = station.hash
            guard hash % 6 == 4 else { continue }
            let world = Self.waterStations[station.index]
            guard !CityRiverLife.isNearBridge(x: world.x, y: world.y) else { continue }
            let center = IsoProjection.project(world.x, world.y, z)
            guard visibleRect.contains(center) else { continue }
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

    private static let waterStations = CityRiverLife.stations.map { station in
        let lateral = CityRiverLife.openLateral(s: station.s, hash: station.hash)
        return CityScape.riverPoint(station.s, lateral: lateral)
    }

    private func drawRiverRain(context: inout GraphicsContext, storm: Bool, time: TimeInterval, z: CGFloat,
                               sample: CityPalette.Sample, visibleRect: CGRect) {
        let color = nightified(Self.mixed(CalmCityStyle.water, CalmCityStyle.paper, 0.68), sample: sample, attenuation: 0.55)
        let visible = visibleRect.insetBy(dx: -5, dy: -3)
        for station in CityRiverLife.stations {
            let hash = station.hash
            guard storm || hash % 3 == 0 else { continue }
            let world = Self.waterStations[station.index]
            let center = IsoProjection.project(world.x, world.y, z)
            guard visible.contains(center), !CityRiverLife.isNearBridge(x: world.x, y: world.y) else { continue }
            let period = 0.78 + Double((hash >> 4) % 11) * 0.045
            let cycle = time / period + Double((hash >> 12) % 71) / 71
            let phase = cycle - floor(cycle)
            let radius = CGFloat(0.13 + 0.52 * phase)
            let opacity = (storm ? 0.50 : 0.35) * (1 - phase)
            context.stroke(Path(ellipseIn: riverLifeRingRect(center: center, radius: radius)),
                           with: .color(color.opacity(opacity)), lineWidth: 0.65)
        }
    }

    /// Lagoon water the dinghy keeps to, in world units.
    static let rowboatWorldAnchor: CGPoint = {
        let hash = UInt(bitPattern: Self.byteHash("rowboat"))
        let s = 0.85 + CGFloat(hash % 5) * 0.008
        let water = CityScape.riverPoint(s, lateral: (CityScape.riverHalfWidth(s) + CityScape.riverLagoonBulge(s)) * 0.55)
        return CGPoint(x: water.x, y: water.y)
    }()
    static let rowboatLapSeconds: TimeInterval = 48
    static let rowboatLoopRadius: CGFloat = 1.1

    struct RowboatPose: Equatable {
        let position: CGPoint
        let angle: Int
        let frame: Int
    }

    /// The dinghy rows a slow oval around its lagoon anchor, bow along the
    /// loop, and stays ashore whenever the weather turns wet.
    static func rowboatPose(time: TimeInterval, policy: CityWorldPolicy, riverAvoidance: CityRiverAvoidance? = nil) -> RowboatPose? {
        guard policy.rowboatActive else { return nil }
        let theta = 2 * Double.pi * time / rowboatLapSeconds
        let r = rowboatLoopRadius
        let anchor = rowboatWorldAnchor
        func oval(_ theta: Double) -> CGPoint {
            CGPoint(x: anchor.x + r * CGFloat(cos(theta)), y: anchor.y + 0.8 * r * CGFloat(sin(theta)))
        }
        let position: CGPoint
        let heading: CGFloat
        if let avoidance = riverAvoidance {
            position = avoidance.position(oval(theta), bankClearance: 3)
            let ahead = avoidance.position(oval(theta + 0.025), bankClearance: 3)
            let behind = avoidance.position(oval(theta - 0.025), bankClearance: 3)
            heading = atan2(ahead.y - behind.y, ahead.x - behind.x)
        } else {
            position = oval(theta)
            heading = atan2(0.8 * CGFloat(cos(theta)), -CGFloat(sin(theta)))
        }
        let stroke = Int((time * 2.5).rounded(.down))
        let frame = ((stroke % CityVoxelWatercraft.rowerFrameCount) + CityVoxelWatercraft.rowerFrameCount)
            % CityVoxelWatercraft.rowerFrameCount
        return RowboatPose(position: position, angle: CityVoxelStack.angleStep(heading: heading), frame: frame)
    }

    private func drawMooredRowboat(context: inout GraphicsContext, at mooring: CGPoint, time: TimeInterval, wind: Double,
                                  sample: CityPalette.Sample, visibleRect: CGRect) {
        let anchor = IsoProjection.project(mooring.x, mooring.y)
        guard visibleRect.insetBy(dx: -18, dy: -12).contains(anchor) else { return }
        let wave = CGFloat(sin(time * 2.1))
        let boat = CGPoint(x: anchor.x + 0.45 * wave, y: anchor.y + CGFloat(0.6 + 0.65 * wind) * wave)
        if spriteAtlas.drawAnySprite(key: "vehicle.rowboat", context: &context, at: boat,
                                     headingRadians: Double.pi / 4, sample: sample, litFraction: 0) {
            return
        }
        let rowboat = CityScale.Watercraft.rowboat
        let width = rowboat.length * IsoProjection.s
        let height = rowboat.width * IsoProjection.fy + rowboat.height * IsoProjection.fz
        let hull = Path(ellipseIn: CGRect(x: boat.x - width / 2, y: boat.y - height / 2, width: width, height: height))
        context.fill(hull, with: .color(nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.85)))
        context.stroke(hull, with: .color(nightified(CalmCityStyle.coral, sample: sample, attenuation: 0.85)), lineWidth: 1)
        stroke(context: &context, [CGPoint(x: boat.x - width / 4, y: boat.y), CGPoint(x: boat.x + width / 4, y: boat.y)],
               color: nightified(CalmCityStyle.ink, sample: sample).opacity(0.7), width: 1)
    }

    private static let riverReeds = CityRiverLife.stations.filter { $0.hash % 6 == 3 }.map { station in
        let side: CGFloat = (station.hash >> 9) % 2 == 0 ? -1 : 1
        let bulge = side > 0 ? CityScape.riverLagoonBulge(station.s) : 0
        let world = CityScape.riverPoint(station.s, lateral: side * (CityScape.riverHalfWidth(station.s) + bulge + 0.15))
        let stems = (0..<4).map { index in
            let hash = UInt(bitPattern: Self.byteHash("river-life-\(station.index)-reed-\(index)"))
            let spread = (CGFloat((hash >> 4) % 61) / 61 - 0.5) * 0.7
            let height = 0.6 + CGFloat((hash >> 10) % 41) / 41 * 0.4
            return (point: CGPoint(x: world.x, y: world.y + spread), height: height, cattail: hash % 10 < 3)
        }.filter { !CityRiverLife.isNearBridge(x: $0.point.x, y: $0.point.y) }
        return (world: world, stems: stems, phase: Double(station.index) * 0.62)
    }

    private func drawRiverReeds(context: inout GraphicsContext, time: TimeInterval, wind: Double,
                                sample: CityPalette.Sample, visibleRect: CGRect) {
        let reed = nightified(CalmCityStyle.spruce, sample: sample, attenuation: 0.8).opacity(0.8)
        let cattail = nightified(Self.mixed(CalmCityStyle.marigold, CalmCityStyle.ink, 0.30), sample: sample, attenuation: 0.8)
        let visible = visibleRect.insetBy(dx: -5, dy: -8)
        var stems = Path(), heads = Path()
        for clump in Self.riverReeds {
            let world = clump.world
            guard visible.contains(IsoProjection.project(world.x, world.y)) else { continue }
            let breeze = reduceMotion ? 0.6 : 0.63 + 0.37 * sin(time * 2.2 + clump.phase)
            let lean = CGFloat(0.035 + (0.09 + 0.38 * wind) * breeze)
            for stem in clump.stems {
                let point = stem.point, height = stem.height
                let tip = IsoProjection.project(point.x + lean * height, point.y + 0.035 * height, height)
                stems.move(to: IsoProjection.project(point.x, point.y))
                stems.addLine(to: tip)
                if stem.cattail {
                    heads.addEllipse(in: CGRect(x: tip.x - 0.55, y: tip.y - 2.1, width: 1.1, height: 2.2))
                }
            }
        }
        if !stems.isEmpty { context.stroke(stems, with: .color(reed), lineWidth: 0.7) }
        if !heads.isEmpty { context.fill(heads, with: .color(cattail)) }
    }

    /// Ground-plane circle of `radius` world units as a screen-space ellipse rect.
    private func riverLifeRingRect(center: CGPoint, radius: CGFloat) -> CGRect {
        let rx = radius * IsoProjection.s * 1.414_213_562
        let ry = radius * IsoProjection.fy * 1.414_213_562
        return CGRect(x: center.x - rx, y: center.y - ry, width: rx * 2, height: ry * 2)
    }

    static let riverDuckCount = 3

    /// Duck `duck`'s hashed lane at flow `s`: its share of the channel
    /// width, kept off the island. Fantasy placement keeps clear of it.
    nonisolated static func riverDuckLateral(_ duck: Int, s: CGFloat) -> CGFloat {
        let hash = UInt(bitPattern: byteHash("river-duck-\(duck)"))
        var lateral = (CGFloat((hash >> 6) % 81) / 81 - 0.5) * (CityScape.riverHalfWidth(s) - 2)
        let lens = CityScape.riverIslandHalfLens(s)
        if lens > 0, lateral > CityScape.riverIslandLateral - lens - 1 {
            lateral = CityScape.riverIslandLateral - lens - 1.5
        }
        return lateral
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
        z: CGFloat,
        sample: CityPalette.Sample,
        speedMultiplier: Double,
        riverAvoidance: CityRiverAvoidance?,
        hitSink: CitySceneHitSink?
    ) {
        let tempo = max(0.1, speedMultiplier)
        let seconds = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate * tempo
        let unit = CityRiverLife.unit
        let duskMix = 0.15 * sample.night
        let bodyColor = Self.mixed(CalmCityStyle.paper, CalmCityStyle.ink, duskMix).color
        let headColor = Self.mixed(Self.mixed(CalmCityStyle.paper, CalmCityStyle.marigold, 0.2), CalmCityStyle.ink, duskMix).color
        let beakColor = Self.mixed(CalmCityStyle.marigold, CalmCityStyle.ink, duskMix).color
        let wakeColor = Self.mixed(CalmCityStyle.water, CalmCityStyle.paper, 0.5).color
        let duckKey = spriteAtlas.firstAvailableKey(["prop.duck.anim"])
        for duck in 0..<Self.riverDuckCount {
            let phase = reduceMotion
                ? Double(duck) / 3
                : (Double(duck) / 3 + seconds * 0.004).truncatingRemainder(dividingBy: 1)
            let s = riverAvoidance?.duckStation(CGFloat(phase)) ?? CGFloat(phase)
            let lateral = Self.riverDuckLateral(duck, s: s)
            func waterPoint(_ station: CGFloat) -> CGPoint {
                if let avoidance = riverAvoidance {
                    return avoidance.position(station: station, lateral: Self.riverDuckLateral(duck, s: station),
                                              bankClearance: 1.5)
                }
                let p = CityScape.riverPoint(station, lateral: lateral)
                return CGPoint(x: p.x, y: p.y)
            }
            let world = waterPoint(s)
            guard !CityRiverLife.isNearBridge(x: world.x, y: world.y) else { continue }
            let point = IsoProjection.project(world.x, world.y, z)
            // Follow the detour with the same sampled heading as the wake.
            let aheadWorld = waterPoint(min(1, s + 0.01))
            let behindWorld = waterPoint(max(0, s - 0.01))
            let ahead = IsoProjection.project(aheadWorld.x, aheadWorld.y, z)
            let behind = IsoProjection.project(behindWorld.x, behindWorld.y, z)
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
            func recordDuck(_ bounds: CGRect) {
                hitSink?.record(.init(id: "river-duck-\(duck)", anchor: .init(x: world.x, y: world.y, z: z),
                                      sortKey: IsoProjection.sortKey(x: world.x, y: world.y), projectedVisualBounds: bounds,
                                      hitTarget: .duck(duck), minimumHitRadius: 5))
            }
            if let duckKey {
                let bob = reduceMotion ? 0 : CGFloat(sin(date.timeIntervalSinceReferenceDate * 3.2 + Double(duck) * 1.9)) * 0.45
                let spritePoint = CGPoint(x: point.x, y: point.y + bob)
                if spriteAtlas.drawAnySprite(
                    key: duckKey,
                    context: &context,
                    at: spritePoint,
                    flipX: dir.x > 0,
                    time: date.timeIntervalSinceReferenceDate,
                    phaseOffset: Double(duck) * 0.85,
                    speedMultiplier: tempo,
                    reduceMotion: reduceMotion,
                    sample: sample,
                    litFraction: 0.0
                ) {
                    if hitSink != nil, let bounds = spriteAtlas.projectedSpriteBounds(key: duckKey, at: spritePoint, flipX: dir.x > 0) {
                        recordDuck(bounds)
                    }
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
            if hitSink != nil {
                recordDuck(CGRect(x: point.x - bodyW / 2, y: point.y - bodyH / 2, width: bodyW, height: bodyH)
                    .union(CGRect(x: head.x - headR * 2, y: head.y - headR, width: headR * 4, height: headR * 2)))
            }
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

}
