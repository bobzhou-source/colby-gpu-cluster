import SwiftUI

private func closedPath(_ points: [CGPoint]) -> Path {
    Path { path in
        path.addLines(points)
        path.closeSubpath()
    }
}

/// Off-main painter for the voxel city's base plate and exposed terrain faces.
struct CityGroundPlatePainter: @unchecked Sendable {
    let scape: CityScape
    let staticPaths: CitySceneStaticPaths
    let roadCondition: CityRoadCondition?
    private let parcels: CitySceneStaticPaths.ProjectedCullIndex
    private let woodland: CitySceneStaticPaths.ProjectedCullIndex

    init(scape: CityScape, staticPaths: CitySceneStaticPaths, roadCondition: CityRoadCondition?) {
        self.scape = scape
        self.staticPaths = staticPaths
        self.roadCondition = roadCondition
        let blockers: Set<CityOccupancy.Tag> = [
            .road, .avenue, .bridge, .plotCore, .building, .campground, .campClearing,
            .terrain, .parkingLot, .parkingDriveway,
        ]
        let footprints = staticPaths.occupancy.footprints
        parcels = .init(bounds: footprints.compactMap { blockers.contains($0.tag) ? $0.rect : nil }, cellSize: 16)
        woodland = .init(bounds: footprints.compactMap { $0.tag == .woodland ? $0.rect : nil }, cellSize: 16)
    }

    private func nightified(_ token: RGB, sample: CityPalette.Sample, attenuation: Double = 1) -> Color {
        CityPalette.nightify(token, night: sample.night * attenuation).color
    }

    private static func hash(_ seed: String) -> UInt { UInt(bitPattern: CityRenderer.byteHash(seed)) }

    private func surfaceColor(day: RGB, night: RGB, sample: CityPalette.Sample, attenuation: Double = 1, daylightLift: Double = CityPalette.surfaceDaylightLift) -> Color {
        CityPalette.surface(day: day, night: night, sample: sample, nightAttenuation: attenuation, daylightLift: daylightLift).color
    }

    private func drawWildflowerDrifts(context: inout CGContext, sample: CityPalette.Sample, chasm: CGRect?) {
        let bounds = staticPaths.groundWorldBounds
        let margin = chasm?.insetBy(dx: -1.5, dy: -1.5)
        let colors = [CalmCityStyle.blossom, CalmCityStyle.marigold, CalmCityStyle.paper]
            .map { nightified($0, sample: sample).opacity(0.75) }
        var petalsByColor = Array(repeating: Path(), count: colors.count)
        func clear(_ x: CGFloat, _ y: CGFloat) -> Bool {
            let plot = CGRect(x: x - 0.7, y: y - 0.7, width: 1.4, height: 1.4)
            return margin?.intersects(plot) != true && !parcels.intersectsAny(plot)
                && !staticPaths.occupancy.touchesWater(plot, margin: 0.45)
        }
        for drift in 0..<9 {
            let hash = Self.hash("wildflower-drift-\(drift)")
            let cx = bounds.minX + 8 + CGFloat(hash % 941) / 941 * (bounds.width - 16)
            let cy = bounds.minY + 8 + CGFloat((hash >> 10) % 947) / 947 * (bounds.height - 16)
            guard clear(cx, cy) else { continue }
            for petal in 0..<(7 + Int((hash >> 20) % 6)) {
                let phash = Self.hash("wildflower-\(drift)-\(petal)")
                let x = cx + (CGFloat(phash % 89) / 89 - 0.5) * 9
                let y = cy + (CGFloat((phash >> 7) % 83) / 83 - 0.5) * 9
                guard clear(x, y) else { continue }
                let p = IsoProjection.project(x, y, 0.02)
                let r = 0.55 + CGFloat((phash >> 20) % 3) * 0.2
                let rect = CityPixelGrid.native.rect(p.x - r, p.y - r * 0.62, r * 2, r * 1.24)
                petalsByColor[Int((phash >> 13) % 3)].addRect(rect)
            }
        }
        for (path, color) in zip(petalsByColor, colors) { context.fill(path, with: .color(color)) }
    }

    /// Material already lit for the hour; use the same grade as the ground
    /// wash for cuts and raised masonry that fall outside that wash's path.
    private func gradeCliff(_ lit: RGB, sample: CityPalette.Sample, storm: Bool) -> Color {
        guard storm else { return lit.color }
        return RGB.mix(lit, CityRenderer.stormWashInk, CityRenderer.stormWashOpacity(night: sample.night)).color
    }

    private func drawDioramaBase(context: inout CGContext, sample: CityPalette.Sample, storm: Bool) {
        let bounds = staticPaths.groundWorldBounds
        let corners = [IsoProjection.project(bounds.minX, bounds.maxY),
                       IsoProjection.project(bounds.maxX, bounds.maxY),
                       IsoProjection.project(bounds.maxX, bounds.minY)]
        let fz = IsoProjection.fz
        let lip = 0.9 * fz, soil = 2.6 * fz, middle = 5.8 * fz, lower = 7.9 * fz, foot = 9.5 * fz
        let duskShadow = 0.08 * (0.35 + 0.65 * sample.dayAmount)
        context.fill(staticPaths.ground.offsetBy(dx: 0, dy: foot + 11),
                     with: .color(CalmCityStyle.ink.color.opacity(duskShadow)))
        func material(_ token: RGB) -> Color {
            gradeCliff(CityPalette.nightify(token, night: sample.night), sample: sample, storm: storm)
        }
        let ink = material(CalmCityStyle.ink)
        let turf = RGB.mix(CalmCityStyle.leaf, CalmCityStyle.ground, 0.28)
        for side in 0..<2 {
            let a = corners[side], b = corners[side + 1], shade = Double(side) * 0.18
            func point(_ t: CGFloat, _ drop: CGFloat) -> CGPoint {
                CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t + drop)
            }
            func strip(_ top: CGFloat, _ bottom: CGFloat, from t0: CGFloat = 0, to t1: CGFloat = 1) -> Path {
                closedPath([point(t0, top), point(t1, top), point(t1, bottom), point(t0, bottom)])
            }
            func rock(_ token: RGB) -> RGB { RGB.mix(token, CalmCityStyle.ink, shade) }
            let ochre = rock(RGB(r: 170, g: 126, b: 80))
            let slate = rock(RGB(r: 92, g: 98, b: 118))
            let basalt = rock(RGB(r: 68, g: 74, b: 94)), under = rock(RGB(r: 48, g: 54, b: 72))
            for (top, bottom, tone) in [(soil, middle, slate), (middle, lower, basalt),
                                        (lower, foot, under), (lip, soil, ochre)] {
                context.fill(strip(top, bottom), with: .color(material(tone)))
            }
            let facetDark = material(basalt), facetLight = material(RGB.mix(slate, CalmCityStyle.paper, 0.12))
            let root = material(RGB.mix(ochre, CalmCityStyle.ink, 0.18))
            let moss = material(rock(CalmCityStyle.leafDeep))
            let undercut = material(RGB.mix(under, CalmCityStyle.ink, 0.32))
            for segment in 0..<26 {
                let seed = Self.hash("diorama-cliff-\(side)-\(segment)")
                let lo = CGFloat(segment) / 26, hi = CGFloat(segment + 1) / 26
                if seed % 3 == 0 {
                    let z = soil + CGFloat((seed >> 3) % 4) * 2.2
                    let end = min(foot - 1.5, z + 7.5 + CGFloat((seed >> 6) % 3) * 3)
                    context.fill(strip(z, end, from: lo, to: hi), with: .color(seed % 2 == 0 ? facetDark : facetLight))
                }
                if seed % 4 == 1 { context.fill(strip(lip + 2, soil - 1.5, from: lo, to: hi), with: .color(root)) }
                if seed % 5 == 2 {
                    let end = soil + 2.5 + CGFloat((seed >> 9) % 3) * 1.8
                    context.fill(strip(lip, end, from: lo, to: hi), with: .color(moss))
                }
                if seed % 2 == 0 { context.fill(strip(foot - 2.2, foot + 1.2, from: lo, to: hi), with: .color(undercut)) }
            }
            context.fill(strip(lip, lip + 1.4), with: .color(ink.opacity(0.32)))
            let grass = material(RGB.mix(turf, CalmCityStyle.ink, shade * 0.8))
            var teeth = strip(0, lip)
            for tooth in 0..<32 where tooth % 3 != 0 {
                let extra = CGFloat(1 + Self.hash("turf-tooth-\(side)-\(tooth)") % 2) * 1.4
                teeth.addPath(strip(lip, lip + extra, from: CGFloat(tooth) / 32, to: CGFloat(tooth + 1) / 32))
            }
            context.fill(teeth, with: .color(grass))
            for (drop, alpha, width) in [(foot, 0.68, 1.2), (soil, 0.35, 0.7)] {
                stroke(context: &context, [point(0, drop), point(1, drop)], color: ink.opacity(alpha), width: width)
            }
        }
        for (index, corner) in corners.enumerated() {
            stroke(context: &context, [corner, CGPoint(x: corner.x, y: corner.y + foot)],
                   color: ink.opacity(index == 1 ? 0.75 : 0.45), width: index == 1 ? 1.6 : 1)
        }
    }

    private func drawFieldParcels(
        context: inout CGContext,
        sample: CityPalette.Sample,
        band: ZoomBand,
        visibleRect: CGRect,
        chasm: CGRect?
    ) {
        let bounds = staticPaths.groundWorldBounds
        let visibleGround: CGRect
        if visibleRect.isInfinite {
            visibleGround = bounds
        } else {
            let topLeft = IsoProjection.unproject(CGPoint(x: visibleRect.minX, y: visibleRect.minY))
            let topRight = IsoProjection.unproject(CGPoint(x: visibleRect.maxX, y: visibleRect.minY))
            let bottomLeft = IsoProjection.unproject(CGPoint(x: visibleRect.minX, y: visibleRect.maxY))
            let bottomRight = IsoProjection.unproject(CGPoint(x: visibleRect.maxX, y: visibleRect.maxY))
            visibleGround = CGRect(x: topLeft.x, y: topRight.y,
                                   width: bottomRight.x - topLeft.x, height: bottomLeft.y - topRight.y)
        }
        let contourWindow = visibleGround.insetBy(dx: -11, dy: -11).intersection(bounds)
        guard !contourWindow.isEmpty else { return }

        let chasmMargin = chasm?.insetBy(dx: -1.5, dy: -1.5)

        // Irregular mowing and moisture contours with no parcel outlines.
        // Jitter in world space makes their positions independent of raster
        // tile and view scale; batching each shade keeps paint calls bounded.
        let washColors = [
            RGB.mix(CalmCityStyle.ground, CalmCityStyle.spruce, 0.43),
            RGB.mix(CalmCityStyle.ground, CalmCityStyle.leafDeep, 0.59),
            RGB.mix(CalmCityStyle.ground, CalmCityStyle.paper, 0.53),
        ]
        var washes = [Path](repeating: Path(), count: washColors.count)
        var centers = washes
        var understory = Path(), leaves = Path(), stones = Path()
        let contourCull = visibleRect.insetBy(dx: -92, dy: -62)
        Self.forEachTurfCell(in: contourWindow, step: 12.5) { x, y, seed in
            guard contourCull.contains(IsoProjection.project(x, y)) else { return }
            let site = CGRect(x: x - 3, y: y - 3, width: 6, height: 6)
            guard chasmMargin?.intersects(site) != true else { return }
            let moist = woodland.intersectsAny(site)
                || staticPaths.occupancy.touchesWater(site, margin: CityOccupancy.parcelShoreMargin)
            let radius = 4.4 + CGFloat((seed >> 23) & 15) * 0.29
            let minorRadius = radius * (0.48 + CGFloat((seed >> 28) & 7) * 0.047)
            if !moist {
                guard (seed >> 18) & 3 != 0,
                      !parcels.intersectsAny(site.insetBy(dx: 2 - radius, dy: 2 - radius)) else { return }
            }
            let tone = moist ? 0 : 1 + Int((seed >> 19) & 1)
            let alongX = (seed >> 16) & 1 == 0
            // A small tilt and varying curvature make these read as landforms,
            // not a scatter of identical ellipses.
            let turn = CGFloat((seed >> 20) & 7) * 0.10 - 0.35
            let dx = alongX ? 1 : turn
            let dy = alongX ? turn : 1
            let bend = CGFloat((seed >> 31) & 15) * 0.04 - 0.30
            func contour(scale: CGFloat, into path: inout Path) {
                func p(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
                    let along = u * radius * scale
                    let across = (v * minorRadius + u * u * radius * bend) * scale
                    return IsoProjection.project(x + along * dx - across * dy, y + along * dy + across * dx)
                }
                CityPixelGrid.effect.addPolygon(&path, [
                    p(-1, -0.03), p(-0.78, -0.62), p(-0.14, -1), p(0.55, -0.81),
                    p(1, -0.16), p(0.82, 0.62), p(0.25, 1), p(-0.58, 0.78),
                ])
            }
            contour(scale: 1, into: &washes[tone])
            contour(scale: 0.63, into: &centers[tone])

            // The open contours have a low, uneven understory rather than
            // scattered copies of the larger woodland tree stamp.
            guard !parcels.intersectsAny(site), seed & 3 != 0,
                  !staticPaths.occupancy.touchesWater(site, margin: 0.6),
                  staticPaths.terrain.elevation(x, y) < 0.26 else { return }
            let clusters = moist ? 4 : 2 + Int((seed >> 34) & 1)
            for i in 0..<clusters {
                let salt = seed >> (i * 7 + 5)
                let u = CGFloat(salt & 15) / 15 - 0.55
                let v = CGFloat((salt >> 4) & 7) / 7 - 0.5
                let wx = x + u * radius * 0.7 * dx - v * minorRadius * dy
                let wy = y + u * radius * 0.7 * dy + v * minorRadius * dx
                let w = 0.24 + CGFloat((salt >> 10) & 3) * 0.12
                let root = IsoProjection.project(wx, wy)
                let rx = w * IsoProjection.s, ry = w * IsoProjection.fy
                let top = CGPoint(x: root.x + rx * 0.25, y: root.y - (0.8 + w) * ry)
                understory.addLines([CGPoint(x: root.x - rx, y: root.y - 0.3 * ry), top,
                                     CGPoint(x: root.x + rx, y: root.y - 0.4 * ry), CGPoint(x: root.x, y: root.y + ry)])
                understory.closeSubpath()
                leaves.addLines([CGPoint(x: top.x - rx * 0.44, y: top.y + ry * 0.62),
                                 CGPoint(x: top.x - rx * 0.08, y: top.y - ry * 0.34),
                                 CGPoint(x: top.x + rx * 0.51, y: top.y + ry * 0.56),
                                 CGPoint(x: top.x, y: top.y + ry * 0.87)])
                leaves.closeSubpath()
                if (salt >> 18) & 3 == 0 {
                    stones.addLines([CGPoint(x: root.x + rx, y: root.y + ry),
                                     CGPoint(x: root.x + rx * 1.5, y: root.y + ry * 0.14),
                                     CGPoint(x: root.x + rx * 2.1, y: root.y + ry * 0.56),
                                     CGPoint(x: root.x + rx * 1.67, y: root.y + ry * 1.3)])
                    stones.closeSubpath()
                }
            }
        }

        context.saveGState()
        context.clip(to: staticPaths.ground)
        for tone in washColors.indices where !washes[tone].isEmpty {
            let color = nightified(washColors[tone], sample: sample)
            context.fill(washes[tone], with: .color(color.opacity(tone == 0 ? 0.29 : 0.18)))
            context.fill(centers[tone], with: .color(color.opacity(tone == 0 ? 0.17 : 0.11)))
        }
        context.fill(understory, with: .color(nightified(CalmCityStyle.leafDeep, sample: sample).opacity(0.79)))
        context.fill(leaves, with: .color(nightified(Self.grassLip, sample: sample).opacity(0.93)))
        context.fill(stones, with: .color(nightified(Self.pebble, sample: sample).opacity(0.84)))

        let grainWindow = visibleGround.insetBy(dx: -2, dy: -2).intersection(bounds)
        if !grainWindow.isEmpty {
            var grassTips = Path()
            var grassRoots = Path()
            let step: CGFloat = band == .province ? 4.8 : band == .city ? 2.8 : 1.65
            let grainCull = visibleRect.insetBy(dx: -12, dy: -8)
            Self.forEachTurfCell(in: grainWindow, step: step) { x, y, seed in
                guard seed & 7 != 0 else { return }
                let p = IsoProjection.project(x, y)
                guard grainCull.contains(p) else { return }
                let tip = (seed >> 17) & 1 == 0
                let length = step * (0.13 + CGFloat((seed >> 21) & 7) * 0.038)
                let alongX = (seed >> 24) & 3 != 0
                let q = IsoProjection.project(x + (alongX ? length : 0), y + (alongX ? 0 : length))
                if tip {
                    grassTips.move(to: p)
                    grassTips.addLine(to: q)
                } else {
                    grassRoots.move(to: p)
                    grassRoots.addLine(to: q)
                }
            }
            let highlights = RGB.mix(CalmCityStyle.ground, CalmCityStyle.paper, 0.65)
            let shadows = RGB.mix(CalmCityStyle.ground, CalmCityStyle.spruce, 0.64)
            context.stroke(grassTips, with: .color(nightified(highlights, sample: sample).opacity(0.30)), lineWidth: 0.78)
            context.stroke(grassRoots, with: .color(nightified(shadows, sample: sample).opacity(0.28)), lineWidth: 0.72)
        }
        context.restoreGState()
    }

    private static func forEachTurfCell(
        in bounds: CGRect, step: CGFloat, _ paint: (CGFloat, CGFloat, UInt64) -> Void
    ) {
        let firstColumn = Int(floor(bounds.minX / step))
        let lastColumn = Int(floor(bounds.maxX / step))
        for row in Int(floor(bounds.minY / step))...Int(floor(bounds.maxY / step)) {
            let rowSeed = UInt64(truncatingIfNeeded: row) &* 0x9E37_79B9_7F4A_7C15
            for column in firstColumn...lastColumn {
                var seed = (UInt64(truncatingIfNeeded: column) &* 0xC2B2_AE3D_27D4_EB4F) ^ rowSeed
                seed = (seed ^ (seed >> 30)) &* 0xBF58_476D_1CE4_E5B9
                seed = (seed ^ (seed >> 27)) &* 0x94D0_49BB_1331_11EB
                seed ^= seed >> 31
                let x = (CGFloat(column) + 0.08 + CGFloat(seed & 255) * (0.84 / 255)) * step
                let y = (CGFloat(row) + 0.08 + CGFloat((seed >> 8) & 255) * (0.84 / 255)) * step
                paint(x, y, seed)
            }
        }
    }

    func drawBaseWorld(
        context: inout CGContext,
        visibleRect: CGRect,
        sample: CityPalette.Sample,
        band: ZoomBand,
        storm: Bool
    ) {
        let chasm = staticPaths.canyon?.rim
        drawDioramaBase(context: &context, sample: sample, storm: storm)
        let meadow = RGB.mix(CalmCityStyle.ground, CalmCityStyle.marigold, 0.07)
        context.fill(staticPaths.ground, with: .color(nightified(meadow, sample: sample)))
        drawFieldParcels(context: &context, sample: sample, band: band, visibleRect: visibleRect, chasm: chasm)
        drawWildflowerDrifts(context: &context, sample: sample, chasm: chasm)
        if visibleRect.intersects(staticPaths.river.boundingRect) {
            drawRecessedChannel(context: &context, sample: sample, storm: storm)
            drawWaterSurfaceDetail(context: &context, sample: sample)
        }
        drawRoadNetwork(context: &context, sample: sample, band: band, chasm: chasm)
        drawCityDetail(context: &context, visibleRect: visibleRect, band: band, sample: sample, chasm: chasm)
        if storm {
            // The recessed basin is graded separately below.
            context.fill(staticPaths.ground, with: .color(CityRenderer.stormWash(night: sample.night)))
        }
        if let canyon = staticPaths.canyon, visibleRect.intersects(canyon.opening.boundingRect) {
            drawWorksCanyon(context: &context, canyon: canyon, sample: sample, storm: storm)
        }
    }

    private func markingInk(_ sample: CityPalette.Sample) -> Color {
        nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.75)
    }

    private func asphaltColor(_ sample: CityPalette.Sample) -> Color {
        surfaceColor(day: RGB(r: 84, g: 88, b: 94), night: RGB(r: 30, g: 36, b: 58), sample: sample)
    }

    /// Civic streets stay unpainted over the chasm. Parking aprons cut across
    /// the same sidewalk and curb passes as the rest of the paved network.
    private func drawRoadNetwork(
        context: inout CGContext,
        sample: CityPalette.Sample,
        band: ZoomBand,
        chasm: CGRect?
    ) {
        let layers: [CityRoadNetwork.Layer] = chasm == nil ? [.country, .city, .civic] : [.country, .city]
        let asphalt = asphaltColor(sample)
        // Moonlit value ladder: asphalt sits below the meadow, pale concrete
        // above it and the curb top brightest, so the street plan still
        // reads at midnight without any lamp light.
        let sidewalk = surfaceColor(day: RGB(r: 206, g: 196, b: 178), night: RGB(r: 151, g: 148, b: 165), sample: sample)
        let curb = surfaceColor(day: RGB(r: 236, g: 230, b: 218), night: RGB(r: 188, g: 184, b: 202), sample: sample)
        let joint = nightified(CalmCityStyle.ink, sample: sample).opacity(0.22)
        let curbLip = surfaceColor(day: RGB(r: 172, g: 160, b: 143), night: RGB(r: 111, g: 110, b: 132), sample: sample)
        let gold = surfaceColor(day: RGB(r: 224, g: 182, b: 82), night: RGB(r: 186, g: 150, b: 80), sample: sample)
        // Painted markings dim with the hour instead of glowing paper-white.
        let marking = markingInk(sample)
        let zebraOpacity = 0.85 - 0.25 * sample.night
        let roadPaint = (roadCondition?.paint ?? staticPaths.roadBatches).filter { layers.contains($0.layer) }
        let chippedConcrete = surfaceColor(day: RGB(r: 169, g: 161, b: 140), night: RGB(r: 113, g: 112, b: 121), sample: sample)
        let chalkStone = surfaceColor(day: RGB(r: 184, g: 171, b: 152), night: RGB(r: 132, g: 126, b: 140), sample: sample)
        for batch in roadPaint {
            context.fill(batch.paint.sidewalk, with: .color(batch.stage == .overgrown ? chippedConcrete : sidewalk))
        }
        for batch in roadPaint { context.stroke(batch.paint.sidewalkJoints, with: .color(joint), lineWidth: 0.55) }
        for batch in roadPaint {
            context.fill(batch.paint.curb, with: .color(batch.stage == .overgrown ? chalkStone : curb))
            context.fill(batch.paint.curbLip, with: .color(curbLip))
        }
        for batch in roadPaint {
            let surface: Color = switch batch.stage {
            case .maintained, .reclaimed: asphalt
            case .weathered:
                surfaceColor(day: RGB(r: 99, g: 100, b: 104), night: RGB(r: 44, g: 49, b: 64), sample: sample)
            case .overgrown:
                surfaceColor(day: RGB(r: 87, g: 91, b: 86), night: RGB(r: 41, g: 50, b: 55), sample: sample)
            case .derelict:
                surfaceColor(day: RGB(r: 117, g: 102, b: 78), night: RGB(r: 60, g: 55, b: 53), sample: sample)
            }
            context.fill(batch.paint.asphalt, with: .color(surface))
            context.fill(batch.paint.tracks, with: .color(nightified(RGB(r: 84, g: 72, b: 59), sample: sample)))
            context.fill(batch.paint.cracks, with: .color(nightified(RGB(r: 39, g: 44, b: 49), sample: sample)))
            context.fill(batch.paint.weeds, with: .color(nightified(CalmCityStyle.leafDeep, sample: sample)))
            context.fill(batch.paint.rubble, with: .color(chalkStone))
        }
        let parking = staticPaths.parkingPaint
        if !parking.curb.isEmpty {
            context.fill(parking.curb, with: .color(curb))
            context.fill(parking.asphalt, with: .color(asphalt))
            let planting = RGB.mix(CalmCityStyle.ground, CalmCityStyle.leafDeep, 0.26)
            context.fill(parking.planting, with: .color(nightified(planting, sample: sample)))
            context.fill(parking.aprons, with: .color(asphalt))
            context.stroke(parking.curbReturnFeet, with: .color(curbLip),
                           style: StrokeStyle(lineWidth: 1.30, lineCap: .round, lineJoin: .round))
            context.stroke(parking.curbReturns, with: .color(curb),
                           style: StrokeStyle(lineWidth: 1.08, lineCap: .round, lineJoin: .round))
            context.fill(parking.lines, with: .color(marking.opacity(0.32)))
            context.fill(parking.stalls, with: .color(marking.opacity(0.9)))
            context.fill(parking.stopBases, with: .color(nightified(CalmCityStyle.ink, sample: sample).opacity(0.50)))
            context.fill(parking.stopEnds, with: .color(curbLip))
            context.fill(parking.stopFronts, with: .color(sidewalk))
            context.fill(parking.stopTops, with: .color(curb))
        }
        if band != .province {
            drawParkingBays(context: &context, sample: sample)
        }
        for batch in roadPaint {
            let paint = batch.paint
            let fade = batch.stage == .weathered ? 0.42 : 1.0
            if band == .province || batch.layer == .country {
                context.fill(paint.goldSolid, with: .color(gold.opacity(fade)))
            } else {
                context.fill(paint.goldDashes, with: .color(gold.opacity(fade)))
                context.fill(paint.streetDashes, with: .color(marking.opacity(0.6 * fade)))
            }
            context.fill(paint.zebra, with: .color(marking.opacity(zebraOpacity * fade)))
            if band != .province {
                context.fill(paint.stopBars, with: .color(marking.opacity(min(1, zebraOpacity + 0.08) * fade)))
            }
        }
    }

    private func drawParkingBays(context: inout CGContext, sample: CityPalette.Sample) {
        var brackets = Path()
        for spot in staticPaths.placement.occupiedBays {
            guard roadCondition?.asphalt.contains(IsoProjection.project(spot.roadAccess.x, spot.roadAccess.y)) != false
            else { continue }
            let along = spot.heading
            let across = CGVector(dx: -along.dy, dy: along.dx)
            let halfLength = (abs(along.dx) * spot.footprint.width + abs(along.dy) * spot.footprint.height) / 2 + 0.22
            let halfWidth = (abs(across.dx) * spot.footprint.width + abs(across.dy) * spot.footprint.height) / 2 + 0.06
            func point(_ end: CGFloat, _ side: CGFloat) -> CGPoint {
                IsoProjection.project(spot.center.x + end * along.dx + side * across.dx,
                                      spot.center.y + end * along.dy + side * across.dy)
            }
            for end in [-halfLength, halfLength] {
                brackets.move(to: point(end, -halfWidth))
                brackets.addLine(to: point(end, halfWidth))
                let inner = end > 0 ? end - 0.26 : end + 0.26
                brackets.move(to: point(end, 0))
                brackets.addLine(to: point(inner, 0))
            }
        }
        if !brackets.isEmpty {
            context.stroke(brackets, with: .color(markingInk(sample).opacity(0.46)), lineWidth: 0.55)
        }
    }

    private func drawWorksCanyon(
        context: inout CGContext, canyon: CanyonTerrain, sample: CityPalette.Sample, storm: Bool
    ) {
        func material(_ token: RGB) -> Color {
            gradeCliff(CityPalette.nightify(token, night: sample.night), sample: sample, storm: storm)
        }
        let palette = CanyonArtwork.Tone.allCases.map { material($0.pigment) }
        context.fill(canyon.opening, with: .color(palette[CanyonArtwork.Tone.basalt.rawValue]))
        context.saveGState()
        context.clip(to: canyon.opening)
        for layer in canyon.paint.layers { context.fill(layer.path, with: .color(palette[layer.tone.rawValue])) }
        context.restoreGState()

        if let gate = scape.worksGate {
            let lip = canyon.rim.minX
            let y = gate.y - 2
            // A short asymmetric trailhead reaches the rim; the rest of the
            // valley is exposed turf and fractured rock rather than coping.
            let ledge = Path { p in
                p.addLines([IsoProjection.project(min(gate.x - 1.8, lip), y + 0.25, 0.04),
                            IsoProjection.project(lip + 4.9, y, 0.04),
                            IsoProjection.project(lip + 4.0, canyon.rim.minY - 0.05, 0.04),
                            IsoProjection.project(lip + 0.6, canyon.rim.minY - 0.28, 0.04),
                            IsoProjection.project(min(gate.x - 1.8, lip) - 0.2, y + 1.8, 0.04)])
                p.closeSubpath()
            }
            context.fill(ledge, with: .color(material(Self.pebbleLight)))
            context.stroke(ledge, with: .color(material(Self.bankSlateWet).opacity(0.55)), lineWidth: 0.65)
        }
    }

    private static let bankTurf = RGB(r: 98, g: 128, b: 70)
    private static let bankClay = RGB(r: 178, g: 128, b: 74)
    private static let bankClayDark = RGB(r: 146, g: 100, b: 58)
    private static let bankSlate = RGB(r: 84, g: 90, b: 104)
    private static let bankSlateWet = RGB(r: 58, g: 64, b: 80)
    private static let waterShelf = RGB(r: 92, g: 176, b: 172)
    private static let waterMid = RGB(r: 72, g: 128, b: 162)
    private static let waterDeep = RGB(r: 48, g: 86, b: 130)
    private static let waterFoam = RGB(r: 224, g: 240, b: 234)
    private static let beachSand = RGB(r: 214, g: 192, b: 146)
    private static let beachSandWet = RGB(r: 170, g: 150, b: 114)
    private static let pebble = RGB(r: 146, g: 138, b: 126)
    private static let pebbleLight = RGB(r: 198, g: 190, b: 172)
    private static let grassLip = RGB(r: 88, g: 126, b: 66)
    private static let islandSoil = RGB(r: 124, g: 90, b: 60)
    private static let islandTurf = RGB(r: 132, g: 160, b: 92)
    private static let islandTurfLight = RGB(r: 160, g: 184, b: 110)
    private static let stormSilt = RGB(r: 92, g: 98, b: 100)

    /// One graded strip between two cross-section edges of the channel.
    private func riverLateralBand(z: CGFloat, oppositeZ: CGFloat? = nil,
                                  _ low: (CityScape.RiverStation) -> CGFloat,
                                  _ high: (CityScape.RiverStation) -> CGFloat) -> Path {
        let stations = CityScape.riverStations
        return closedPath(stations.map { IsoProjection.project($0.x + low($0), $0.y, z) }
            + stations.reversed().map { IsoProjection.project($0.x + high($0), $0.y, oppositeZ ?? z) })
    }

    /// The river runs in a channel cut below the meadow. Each stratum of the
    /// exposed far wall is the bank opening pushed down by its depth, so only
    /// a band along the far bank survives each layer: a vertical wall of
    /// turf, ochre clay and wet slate down to the water. The camera-side
    /// wall faces away and stays hidden behind the opening's clip.
    private func drawRecessedChannel(context: inout CGContext, sample: CityPalette.Sample, storm: Bool) {
        let fz = IsoProjection.fz
        let river = staticPaths.river
        let surfaceZ = CityWaterline.surfaceZ
        func tone(_ token: RGB, _ attenuation: Double = 1) -> Color {
            nightified(storm ? RGB.mix(token, Self.stormSilt, 0.3) : token, sample: sample, attenuation: attenuation)
        }
        let clayTop = river.offsetBy(dx: 0, dy: -CityWaterline.turfZ * fz)
        let slateTop = river.offsetBy(dx: 0, dy: -CityWaterline.clayZ * fz)
        let surface = river.offsetBy(dx: 0, dy: CityWaterline.screenDrop)
        context.saveGState()
        context.clip(to: river)
        context.fill(river, with: .color(tone(Self.bankTurf)))
        context.fill(clayTop, with: .color(tone(Self.bankClay)))
        context.fill(slateTop, with: .color(tone(Self.bankSlate)))
        // Seams under the turf and the clay, then texel grit in each band.
        context.stroke(clayTop, with: .color(tone(Self.bankClayDark)), lineWidth: 0.5)
        context.stroke(slateTop, with: .color(tone(Self.bankSlateWet)), lineWidth: 0.5)
        var clayGrit = Path(), slateGrit = Path()
        for station in CityScape.riverStations {
            for index in 0..<3 {
                let hash = Self.hash("bank-grit-\(Int(station.s * 600))-\(index)")
                let along = CGFloat(hash % 97) / 97 * 1.9
                let p = CityScape.riverPoint(station.s, lateral: station.west)
                let clay = (hash >> 8) % 2 == 0
                let z = clay ? CityWaterline.turfZ - 0.05 - CGFloat((hash >> 10) % 3) * 0.05
                             : CityWaterline.clayZ - 0.05 - CGFloat((hash >> 10) % 3) * 0.04
                let point = IsoProjection.project(p.x - along * 0.5, p.y + along * 0.5, z)
                let rect = CGRect(x: point.x.rounded() - 0.5, y: point.y, width: 1 + CGFloat((hash >> 12) % 2), height: 0.45)
                if clay { clayGrit.addRect(rect) } else { slateGrit.addRect(rect) }
            }
        }
        context.fill(clayGrit, with: .color(tone(Self.bankClayDark)))
        context.fill(slateGrit, with: .color(tone(Self.bankSlateWet)))

        // Bathymetry: turquoise shelf on the outer 22% of each side, a
        // slate-blue middle and a deep core over the inner 40%, pinched
        // clear of the island, which wears its own shelf and middle rings.
        context.clip(to: surface)
        context.fill(surface, with: .color(tone(Self.waterShelf, 0.95)))
        func lateral(_ station: CityScape.RiverStation, _ fraction: CGFloat) -> CGFloat {
            station.west + (station.east - station.west) * fraction
        }
        context.fill(riverLateralBand(z: surfaceZ, { lateral($0, 0.22) }, { lateral($0, 0.78) }),
                     with: .color(tone(Self.waterMid)))
        context.fill(riverLateralBand(z: surfaceZ, { lateral($0, 0.30) }, { station in
            let lens = CityScape.riverIslandHalfLens(station.s)
            let core = lateral(station, 0.70)
            return lens > 0 ? max(lateral(station, 0.31), min(core, CityScape.riverIslandLateral - lens - 2.4)) : core
        }), with: .color(tone(Self.waterDeep)))
        context.fill(CityShoreline.islandLens(expand: 2.3, z: surfaceZ), with: .color(tone(Self.waterMid)))
        context.fill(CityShoreline.islandLens(expand: 1.4, z: surfaceZ), with: .color(tone(Self.waterShelf, 0.95)))
        // Texel shimmer over the open water, foam ticks where it laps the
        // far wall and the island apron.
        var glints = Path()
        for station in CityScape.riverStations {
            for index in 0..<4 {
                let hash = Self.hash("water-glint-\(Int(station.s * 600))-\(index)")
                let fraction = 0.12 + CGFloat(hash % 89) / 89 * 0.76
                let p = CityScape.riverPoint(station.s + CGFloat((hash >> 8) % 7) * 0.002, lateral: lateral(station, fraction))
                let point = IsoProjection.project(p.x, p.y, surfaceZ)
                glints.addRect(CGRect(x: point.x.rounded(), y: point.y.rounded(), width: 1 + CGFloat((hash >> 12) % 3), height: 0.5))
            }
        }
        context.fill(glints, with: .color(tone(Self.waterFoam, 0.75).opacity(0.32)))
        let foam = tone(Self.waterFoam, 0.7).opacity(0.85)
        var froth = Path()
        let grid = CityPixelGrid.detail
        for (index, station) in CityScape.riverStations.enumerated() {
            let edge = IsoProjection.project(station.x + station.west, station.y, surfaceZ)
            grid.addCell(&froth, at: edge, cells: index.isMultiple(of: 3) ? 2 : 1)
            let lens = CityScape.riverIslandHalfLens(station.s)
            if lens > 0 {
                let radius = lens + CityShoreline.islandSandStep
                for offset in [-radius, radius] {
                    let x = station.x + CityScape.riverIslandLateral + offset
                    grid.addCell(&froth, at: IsoProjection.project(x, station.y, surfaceZ), cells: 2)
                }
            }
        }
        context.fill(froth, with: .color(foam))
        context.restoreGState()

        // Camera-side bank: a sand and pebble bevel running from the grass
        // lip down to the water, over the shelf.
        context.saveGState()
        context.clip(to: river)
        let run = CityShoreline.bevelRun
        let bevel = riverLateralBand(z: 0, { $0.east }, { $0.east })
        let beach = riverLateralBand(z: 0, oppositeZ: surfaceZ, { $0.east }, { $0.east - run })
        context.fill(beach, with: .color(tone(Self.beachSand)))
        context.stroke(riverLateralBand(z: surfaceZ, { $0.east - run }, { $0.east - run }),
                       with: .color(tone(Self.beachSandWet)), lineWidth: 1.2)
        var pebbles = Path(), lightPebbles = Path()
        for station in CityScape.riverStations {
            for index in 0..<5 {
                let hash = Self.hash("bevel-pebble-\(Int(station.s * 600))-\(index)")
                let t = CGFloat(hash % 61) / 61
                let p = CityScape.riverPoint(station.s + CGFloat((hash >> 6) % 9) * 0.0018,
                                             lateral: station.east - run * t)
                let point = IsoProjection.project(p.x, p.y, surfaceZ * t)
                let rect = CGRect(x: point.x.rounded(), y: point.y.rounded(), width: 1, height: 0.7)
                if (hash >> 10) % 3 == 0 { lightPebbles.addRect(rect) } else { pebbles.addRect(rect) }
            }
        }
        context.fill(pebbles, with: .color(tone(Self.pebble)))
        context.fill(lightPebbles, with: .color(tone(Self.pebbleLight)))
        context.stroke(bevel, with: .color(tone(Self.grassLip)), lineWidth: 1.6)
        context.restoreGState()
        drawRiverIslandBanks(context: &context, tone: tone)
    }

    /// The island steps up out of the water: a wet sand apron, a soil
    /// terrace and a turf crown at meadow height. Each step is its lens swept
    /// from its foot to its top, then capped.
    private func drawRiverIslandBanks(context: inout CGContext, tone: (RGB, Double) -> Color) {
        let steps: [(width: CGFloat, z: CGFloat, wall: RGB, top: RGB)] = [
            (CityShoreline.islandSandStep, CityShoreline.islandSandTopZ, Self.beachSandWet, Self.beachSand),
            (CityShoreline.islandSoilStep, CityShoreline.islandSoilTopZ, Self.bankClay, Self.islandSoil),
            (0, 0, Self.bankTurf, Self.islandTurf),
        ]
        var bottom = CityWaterline.surfaceZ
        for (width, top, wall, cap) in steps {
            let count = max(1, Int(ceil((top - bottom) * IsoProjection.fz * 2)))
            var riser = Path()
            for index in 0..<count {
                let z = bottom + (top - bottom) * CGFloat(index) / CGFloat(count)
                riser.addPath(CityShoreline.islandLens(expand: width, z: z))
            }
            context.fill(riser, with: .color(tone(wall, 1)))
            context.fill(CityShoreline.islandLens(expand: width, z: top), with: .color(tone(cap, 1)))
            bottom = top
        }
        context.fill(CityShoreline.islandLens(expand: -0.9, z: 0), with: .color(tone(Self.islandTurfLight, 1).opacity(0.55)))
    }

    private func lily(at point: CGPoint, rx: CGFloat, ry: CGFloat) -> Path {
        var path = Path()
        CityPixelGrid.detail.addDisc(&path, at: point, rx: rx, ry: ry)
        return path
    }

    private func drawWaterSurfaceDetail(context: inout CGContext, sample: CityPalette.Sample) {
        let waterZ = CityWaterline.surfaceZ
        func spot(_ s: CGFloat, _ lateral: CGFloat) -> CGPoint {
            let world = CityScape.riverPoint(s, lateral: lateral)
            return IsoProjection.project(world.x, world.y, waterZ)
        }
        func bankOffsets(_ s: CGFloat) -> (west: CGFloat, east: CGFloat) {
            (-CityScape.riverHalfWidth(s), CityScape.riverHalfWidth(s) + CityScape.riverLagoonBulge(s))
        }
        context.saveGState()
        context.clip(to: staticPaths.river)
        context.clip(to: staticPaths.river.offsetBy(dx: 0, dy: CityWaterline.screenDrop))
        // Static toy-water ripples / stepped pixel current streaks: pale hashed dashes, no animation cost.
        let rippleWindows: [(s0: CGFloat, s1: CGFloat, f0: CGFloat, f1: CGFloat)] = [
            (0.13, 0.30, -0.65, -0.30),
            (0.36, 0.41, -0.45, 0.45),
            (0.62, 0.67, -0.45, 0.45),
            (0.78, 0.82, -0.45, 0.45),
            (0.83, 0.89, 0.25, 0.70),
        ]
        let ripple = nightified(RGB.mix(CalmCityStyle.water, CalmCityStyle.paper, 0.55), sample: sample)
        let brightFoam = nightified(RGB.mix(CalmCityStyle.water, CalmCityStyle.paper, 0.80), sample: sample)
        var midStreaks = Path()
        var foamStreaks = Path()
        for index in 0..<18 {
            let hash = Self.hash("ripple-\(index)")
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
        // Lily pads cluster on the island fringe and in the lagoon. Full
        // night attenuation so they go dark with the wild water.
        for index in 0..<8 {
            let hash = Self.hash("lily-\(index)")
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
            let world = CityScape.riverPoint(s, lateral: lateral)
            guard !CityRiverLife.isNearBridge(x: world.x, y: world.y) else { continue }
            let point = IsoProjection.project(world.x, world.y, waterZ)
            context.fill(lily(at: point, rx: 2.6, ry: 1.5), with: .color(nightified(CalmCityStyle.leafDeep, sample: sample)))
            context.fill(lily(at: point, rx: 1.6, ry: 1), with: .color(nightified(CalmCityStyle.leaf, sample: sample)))
            if hash % 3 == 0 {
                context.fill(lily(at: point, rx: 0.8, ry: 0.8), with: .color(nightified(CalmCityStyle.blossom, sample: sample)))
            }
        }
        // Reeds and the lagoon rowboat draw in the live river pass.
        drawRiverBankLife(context: &context, sample: sample, padZ: waterZ + 0.02)
        context.restoreGState()
    }

    private func drawRiverBankLife(context: inout CGContext, sample: CityPalette.Sample, padZ: CGFloat) {
        let unit = CityRiverLife.unit
        let padColor = nightified(RGB.mix(CalmCityStyle.leaf, CalmCityStyle.water, 0.25), sample: sample, attenuation: 0.8)
        let blossomColor = nightified(CalmCityStyle.blossom, sample: sample, attenuation: 0.8)
        for station in CityRiverLife.stations {
            let hash = station.hash
            switch hash % 6 {
            case 0, 1, 2:
                // Lily cluster: 2-4 small pads scattered around the station.
                let count = 2 + Int((hash >> 6) % 3)
                let baseLateral = CityRiverLife.openLateral(s: station.s, hash: hash)
                for pad in 0..<count {
                    let padHash = Self.hash("river-life-\(station.index)-pad-\(pad)")
                    let lateral = baseLateral + (CGFloat((padHash >> 4) % 61) / 61 - 0.5) * 1.6
                    let along = (CGFloat((padHash >> 10) % 61) / 61 - 0.5) * 1.8
                    let width = (0.3 + CGFloat((padHash >> 16) % 41) / 41 * 0.2) * unit
                    let world = CityScape.riverPoint(station.s, lateral: lateral)
                    let y = world.y + along
                    guard !CityRiverLife.isNearBridge(x: world.x, y: y) else { continue }
                    let point = IsoProjection.project(world.x, y, padZ)
                    context.fill(
                        lily(at: point, rx: width / 2, ry: width * 0.31),
                        with: .color(padColor)
                    )
                    if padHash % 5 == 0 {
                        let dot = 0.12 * unit
                        context.fill(
                            lily(at: point, rx: dot / 2, ry: dot * 0.31),
                            with: .color(blossomColor)
                        )
                    }
                }
            default:
                break
            }
        }
    }

    private func drawCityDetail(
        context: inout CGContext,
        visibleRect: CGRect,
        band: ZoomBand,
        sample: CityPalette.Sample,
        chasm: CGRect?
    ) {
        guard band == .street else { return }
        let asphalt = roadCondition?.asphalt ?? staticPaths.asphalt
        context.saveGState()
        context.clip(to: asphalt)
        defer { context.restoreGState() }
        let manholeInk = nightified(CalmCityStyle.ink, sample: sample).opacity(0.46)
        let grate = nightified(CalmCityStyle.paper, sample: sample).opacity(0.19)
        for segment in scape.roadNetwork.segments where segment.marking == .street {
            if chasm != nil && segment.layer == .civic { continue }
            let length = hypot(segment.b.x - segment.a.x, segment.b.y - segment.a.y)
            guard length > 4 else { continue }
            let lane = segment.half * 0.5
            let x = (segment.a.x + segment.b.x) / 2 - (segment.b.y - segment.a.y) / length * lane
            let y = (segment.a.y + segment.b.y) / 2 + (segment.b.x - segment.a.x) / length * lane
            let mid = IsoProjection.project(x, y)
            guard visibleRect.contains(mid), asphalt.contains(mid) else { continue }
            let side: CGFloat = 0.26
            let x0 = x - side / 2, y0 = y - side / 2
            fill(context: &context, [IsoProjection.project(x0, y0), IsoProjection.project(x0 + side, y0),
                                     IsoProjection.project(x0 + side, y0 + side), IsoProjection.project(x0, y0 + side)],
                 color: manholeInk)
            for i in [-1, 1] {
                let dy = CGFloat(i) * side / 5
                stroke(context: &context, [IsoProjection.project(x - side * 0.31, y + dy),
                                           IsoProjection.project(x + side * 0.31, y + dy)],
                       color: grate, width: 0.4)
            }
        }
    }

    private func fill(context: inout CGContext, _ points: [CGPoint], color: Color) {
        context.fill(closedPath(points), with: .color(color))
    }

    private func stroke(context: inout CGContext, _ points: [CGPoint], color: Color, width: CGFloat) {
        context.stroke(Path { $0.addLines(points) }, with: .color(color), lineWidth: width)
    }

}

// MARK: - Canyon receivers

/// Projected, palette-independent stamps shared by retained ground tiles and
/// the live receiver pass. No contour tracing or terrain sampling at draw time.
struct CanyonArtwork: Sendable {
    enum Tone: Int, CaseIterable, Sendable {
        case waterDeep, waterJade, waterShallows, foam, whitewater
        case shale, slate, basalt, amber, damp, cleft, gravel, quartz
        case moss, grass, grassLight, coniferDark, conifer, coniferTip, trunk

        var pigment: RGB {
            switch self {
            case .waterDeep: RGB(r: 45, g: 112, b: 134)
            case .waterJade: RGB(r: 58, g: 130, b: 145)
            case .waterShallows: RGB(r: 73, g: 147, b: 150)
            case .foam: RGB(r: 143, g: 198, b: 196)
            case .whitewater: RGB(r: 207, g: 230, b: 220)
            case .shale: RGB(r: 111, g: 111, b: 114)
            case .slate: RGB(r: 89, g: 95, b: 105)
            case .basalt: RGB(r: 73, g: 80, b: 92)
            case .amber: RGB(r: 139, g: 124, b: 99)
            case .damp: RGB(r: 75, g: 103, b: 101)
            case .cleft: RGB(r: 55, g: 64, b: 74)
            case .gravel: RGB(r: 139, g: 141, b: 113)
            case .quartz: RGB(r: 181, g: 172, b: 143)
            case .moss: RGB(r: 108, g: 127, b: 80)
            case .grass: RGB(r: 130, g: 147, b: 82)
            case .grassLight: RGB(r: 162, g: 172, b: 106)
            case .coniferDark: RGB(r: 48, g: 80, b: 65)
            case .conifer: RGB(r: 76, g: 111, b: 71)
            case .coniferTip: RGB(r: 117, g: 144, b: 82)
            case .trunk: RGB(r: 80, g: 67, b: 59)
            }
        }
    }

    let layers: [(tone: Tone, path: Path)]
    let water: Path
    let waterBounds: CGRect
    let lightTerrain: CityPixelLighting.SurfaceField

    init(rim: CGRect, opening: Path, north: [CGPoint], west: [CGPoint], columns: Int, rows: Int,
         dx: CGFloat, dy: CGFloat, levels: [Int8], sites: [LandingSite]) {
        let waterline = CanyonTerrain.waterZ
        var stamps: [Int: Path] = [:], receivers: [Int: [CityPixelLighting.Surface]] = [:]
        var surface = Path(), occluders = Path()
        let paletteStride = Tone.allCases.count
        let strata: [CGFloat] = [-16, -13, -9, -5, -2, 0]
        func key(_ level: CGFloat, _ tone: Tone) -> Int {
            Int((level * 4).rounded()) * paletteStride + tone.rawValue
        }
        func add(_ points: [CGPoint], at level: CGFloat, tone: Tone, occludes: Bool = false, wet: Bool = false) {
            let shape = closedPath(points)
            stamps[key(level, tone), default: Path()].addPath(shape)
            if occludes { occluders.addPath(shape) }
            if wet { surface.addPath(shape) }
        }
        func project(_ p: CityWorldAnchor) -> CGPoint { IsoProjection.project(p.x, p.y, p.z) }
        func addFace(_ vertices: [CityWorldAnchor], at level: CGFloat, tone: Tone, wet: Bool = false) {
            add(vertices.map(project), at: level, tone: tone, occludes: !wet, wet: wet)
            receivers[key(level, tone), default: []].append(CityPixelLighting.Surface(vertices))
        }
        func roll(_ i: Int, _ j: Int) -> Int {
            let hash = (i &* 104729) ^ (j &* 7919) ^ ((i + j) &* 127)
            return (hash ^ (hash >> 9)) & 1023
        }
        func elevation(_ i: Int, _ j: Int) -> CGFloat {
            guard i >= 0, j >= 0, i < columns, j < rows else { return 0 }
            return CGFloat(levels[j * columns + i]) * 0.25
        }
        func inundated(_ i: Int, _ j: Int) -> Bool { elevation(i, j) < waterline }
        func ground(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ d: CGFloat, _ z: CGFloat) -> [CityWorldAnchor] {
            [.init(x: x, y: y, z: z), .init(x: x + w, y: y, z: z),
             .init(x: x + w, y: y + d, z: z), .init(x: x, y: y + d, z: z)]
        }
        // All occluding subpaths must wind the same way so adjacent strata
        // join, rather than punching holes where two rock faces overlap.
        func face(_ x: CGFloat, _ y: CGFloat, _ ex: CGFloat, _ ey: CGFloat, _ low: CGFloat, _ high: CGFloat,
                  shade: CGFloat, seed: Int) {
            var bottom = low
            for seam in strata where seam > bottom {
                let top = min(high, seam)
                let grain = seed % 9
                let color: Tone = if seam <= -16 { .damp }
                else if seam <= -13 { grain <= 2 ? .cleft : .basalt }
                else if seam <= -9 { grain <= 1 ? .shale : .slate }
                else if seam <= -5 && grain <= 1 { .amber }
                else if seam > -5 && (1...3).contains(grain) { .moss }
                else { shade == 0 ? .shale : .slate }
                let a = CityWorldAnchor(x: x, y: y, z: top), b = CityWorldAnchor(x: ex, y: ey, z: top)
                let c = CityWorldAnchor(x: ex, y: ey, z: bottom), d = CityWorldAnchor(x: x, y: y, z: bottom)
                addFace(x - y <= ex - ey ? [a, b, c, d] : [b, a, d, c], at: top, tone: color)
                bottom = top
                if top >= high { break }
            }
        }
        // Ribs run *into* the canyon, not down a single wall plane. Alternating
        // slanted faces and exposed benches carry scree and juniper down the cut.
        let downhill: [(run: CGFloat, z: CGFloat)] = [
            (0, 0), (0.21, -1.35), (0.74, -1.67), (1.10, -3.75),
            (1.68, -4.06), (2.02, -6.35), (2.72, -6.73), (3.15, -9.15),
        ]
        for (side, edge) in [north, west].enumerated() {
            func flight(_ index: Int) -> [CityWorldAnchor] {
                let p = edge[index]
                let bend = 0.26 * sin(CGFloat(index) * 0.64) + 0.19 * sin(CGFloat(index) * 2.02)
                return downhill.map { step in
                    let run = step.run * (1 + bend), z = step.z * (1 + 0.53 * bend)
                    return CityWorldAnchor(x: p.x + (side == 0 ? bend * run : run),
                                           y: p.y + (side == 0 ? run : bend * run), z: z)
                }
            }
            var a = flight(0)
            for i in 1..<edge.count {
                let b = flight(i), seed = roll(i, side + 9)
                for k in 1..<downhill.count {
                    let color: Tone
                    switch k {
                    case 1: color = seed % 3 == 0 ? .slate : .moss
                    case 2: color = seed % 4 == 0 ? .quartz : .grass
                    case 3: color = seed % 5 == 0 ? .amber : side == 0 ? .shale : .slate
                    case 4: color = seed % 3 == 0 ? .grassLight : .gravel
                    case 5: color = seed % 4 == 0 ? .slate : .shale
                    case 6: color = seed % 4 == 0 ? .quartz : .moss
                    default: color = seed % 5 == 0 ? .amber : .slate
                    }
                    let p = a[k - 1], q = b[k - 1]
                    let face = p.x - p.y < q.x - q.y ? [p, q, b[k], a[k]] : [q, p, a[k], b[k]]
                    addFace(face, at: downhill[k - 1].z + 0.22, tone: color)
                }
                a = b
            }
        }

        func category(_ i: Int, _ j: Int, _ h: CGFloat) -> Tone {
            if h < waterline {
                if h == CanyonTerrain.riverbedZ { return sin(CGFloat(i) * 0.47 - CGFloat(j) * 0.31) > 0.23 ? .waterJade : .waterDeep }
                return .waterShallows
            }
            let green = sin(CGFloat(i) * 0.19 + CGFloat(j) * 0.31) + sin(CGFloat(j) * 0.16 - CGFloat(i) * 0.37)
            if h > -16.15 && green > -0.74 { return green > 0.12 ? .grass : .moss }
            if h > -11 && roll(i / 3, j / 3) % 7 == 0 { return .amber }
            return h < -16.85 ? .damp : .gravel
        }
        for j in 0..<rows {
            let y = rim.minY + CGFloat(j) * dy
            var i = 0
            while i < columns {
                let h = elevation(i, j)
                guard h < 0 else { i += 1; continue }
                let tone = category(i, j, h)
                let wet = h < waterline
                let z = wet ? waterline : h
                var end = i + 1
                while end < columns, elevation(end, j) == h, category(end, j, h) == tone { end += 1 }
                addFace(ground(rim.minX + CGFloat(i) * dx, y, CGFloat(end - i) * dx, dy, z),
                        at: z, tone: tone, wet: wet)
                i = end
            }
            for i in 0..<columns {
                let x = rim.minX + CGFloat(i) * dx, h = elevation(i, j)
                let seed = roll(i, j)
                let hx = max(waterline, elevation(i + 1, j)), hy = max(waterline, elevation(i, j + 1))
                if h < 0 && h > hx { face(x + dx, y, x + dx, y + dy, hx, h, shade: 0, seed: seed) }
                if h < 0 && h > hy { face(x, y + dy, x + dx, y + dy, hy, h, shade: 1, seed: seed) }
                guard h < 0 else { continue }
                if h < waterline {
                    guard seed % 17 < 3 else { continue }
                    let yFlow = inundated(i, j + 1) && inundated(i, j - 1)
                    let edge = hx > waterline || hy > waterline || !inundated(i - 1, j) || !inundated(i, j - 1)
                    guard edge || seed % 7 < 2 else { continue }
                    let a = x + dx * 0.28, b = y + dy * 0.34
                    for ripple in 0...1 {
                        let drift = CGFloat(ripple) * 0.21
                        let run = 0.31 + CGFloat(seed % 6) * 0.08
                        let w: CGFloat = yFlow ? 0.095 : run, d: CGFloat = yFlow ? run : 0.095
                        add(ground(a + drift, b - drift * 0.31, w, d, waterline).map(project), at: waterline,
                            tone: ripple == 0 || !edge ? .foam : .whitewater)
                    }
                    if edge && seed % 5 == 0 {
                        rock(x + dx * 0.57, y + dy * 0.56, at: waterline, width: 0.45 + CGFloat(seed % 7) * 0.07,
                             height: 0.42 + CGFloat(seed % 3) * 0.13, seed: seed)
                    }
                } else if seed % 10 < 4 {
                    let a = x + dx * 0.29, b = y + dy * 0.22
                    let coast = inundated(i + 1, j) || inundated(i, j + 1) || inundated(i - 1, j) || inundated(i, j - 1)
                    if coast || (h > -11 && seed % 5 == 0) {
                        rock(a + 0.14, b + 0.08, at: h, width: 0.23 + CGFloat(seed % 7) * 0.045,
                             height: 0.25 + CGFloat(seed % 5) * 0.16, seed: seed)
                    } else {
                        let color: Tone = seed % 3 == 0 ? .grassLight : .moss
                        let p = IsoProjection.project(a, b, h)
                        let q = IsoProjection.project(a + dx * 0.65, b + dy * 0.32, h)
                        add([CGPoint(x: p.x - 1.9, y: p.y + 0.2), CGPoint(x: p.x, y: p.y - 0.83),
                             CGPoint(x: q.x + 1, y: q.y - 0.4), CGPoint(x: q.x - 1.2, y: q.y + 0.65)],
                            at: h, tone: color)
                    }
                }
            }
        }

        func block(_ x: CGFloat, _ y: CGFloat, _ half: CGFloat, _ low: CGFloat, _ high: CGFloat,
                   colors: (top: Tone, east: Tone, south: Tone), terrain: Bool = false) {
            let cap = ground(x - half, y - half, half * 2, half * 2, high)
            func foot(_ p: CityWorldAnchor) -> CityWorldAnchor { .init(x: p.x, y: p.y, z: low) }
            func fill(_ vertices: [CityWorldAnchor], _ tone: Tone) {
                if terrain { addFace(vertices, at: high, tone: tone) }
                else { add(vertices.map(project), at: high, tone: tone, occludes: true) }
            }
            fill(cap, colors.top)
            fill([cap[2], cap[1], foot(cap[1]), foot(cap[2])], colors.east)
            fill([cap[3], cap[2], foot(cap[2]), foot(cap[3])], colors.south)
        }

        func rock(_ x: CGFloat, _ y: CGFloat, at z: CGFloat, width: CGFloat, height: CGFloat, seed: Int) {
            let moss = seed.isMultiple(of: 4)
            let shoulder = z + height * 0.54
            block(x, y, width * 0.73, z, shoulder, colors: (moss ? .moss : .gravel, .basalt, .slate), terrain: true)
            block(x - width * 0.19, y - width * 0.12, width * 0.44, shoulder, z + height,
                  colors: (moss ? .grassLight : .quartz, .slate, .gravel), terrain: true)
        }

        func pine(_ x: CGFloat, _ y: CGFloat, at z: CGFloat, height: CGFloat, width: CGFloat) {
            block(x, y, width * 0.12, z, z + height * 0.22, colors: (.trunk, .trunk, .trunk))
            let tiers: [(radius: CGFloat, low: CGFloat, high: CGFloat)] = [
                (0.49, 0.20, 0.46), (0.37, 0.46, 0.73), (0.25, 0.73, 0.91), (0.13, 0.91, 1),
            ]
            for (radius, low, high) in tiers {
                block(x, y, width * radius, z + low * height, z + high * height,
                      colors: (.coniferTip, .coniferDark, .conifer))
            }
        }
        // Riparian groves occupy the exposed ledges, but the sockets and
        // waterfall approaches remain clear. All feet sample their own step.
        func clear(_ x: CGFloat, _ y: CGFloat) -> Bool {
            let point = CGPoint(x: x, y: y)
            return !sites.contains {
                $0.footprint.insetBy(dx: -0.52, dy: -0.52).contains(point)
                    || $0.receivesSpill(point)
                    || hypot($0.powerAnchor.x - x, $0.powerAnchor.y - y) < 0.93
            }
        }
        for j in stride(from: 1, to: rows - 1, by: 3) {
            for i in stride(from: 1, to: columns - 1, by: 3) {
                let seed = roll(i, j), h = elevation(i, j)
                guard h < -1.6, h > -17, seed % 9 < 7 else { continue }
                let x = rim.minX + (CGFloat(i) + 0.55) * dx
                let y = rim.minY + (CGFloat(j) + 0.51) * dy
                guard clear(x, y) else { continue }
                let grove = sin(CGFloat(i) * 0.20) + sin(CGFloat(j) * 0.17 + CGFloat(i) * 0.12)
                if grove > -0.82 && seed % 7 < 4 {
                    let height = 2.10 + CGFloat(seed % 13) * 0.13
                    pine(x, y, at: h, height: height, width: 0.32 + height * 0.18)
                    for (di, dj) in [(1, 1), (-1, 0)] {
                        let nx = x + CGFloat(di) * dx, ny = y + CGFloat(dj) * dy
                        let floor = elevation(i + di, j + dj)
                        if floor > -17 && floor < -1.6 && clear(nx, ny) {
                            pine(nx, ny, at: floor, height: height * (di < 0 ? 0.62 : 0.78), width: 0.25 + height * 0.14)
                        }
                    }
                } else if seed % 5 < 3 {
                    rock(x, y, at: h, width: 0.31 + CGFloat(seed % 6) * 0.076, height: 0.31 + CGFloat(seed % 4) * 0.13,
                         seed: seed)
                } else {
                    let half = 0.26 + CGFloat(seed % 5) * 0.1
                    block(x, y, half, h, h + 0.20, colors: (.conifer, .coniferDark, .conifer))
                    block(x, y, half * 0.55, h + 0.20, h + 0.38, colors: (.coniferTip, .conifer, .conifer))
                }
            }
        }
        let sorted = stamps.sorted { $0.key < $1.key }
        let tones = Tone.allCases
        layers = sorted.map { (tones[($0.key % paletteStride + paletteStride) % paletteStride], $0.value) }
        lightTerrain = CityPixelLighting.SurfaceField(sorted.flatMap { receivers[$0.key] ?? [] })
        water = surface.intersection(opening).subtracting(occluders)
        waterBounds = water.boundingRect
    }
}

// MARK: - Bridge receivers

/// Receiver and occlusion masks for the voxel bridge and the ferry below it.
enum CityBridgeArtwork {
    private static let bridge = CityBridge.shared
    private static let deck = CityBridge.deck
    private static let width = CityBridge.parapetDepth

    private static let top = closedPath(bridge.projectedSurface(in: deck.insetBy(dx: -width, dy: 0)))
    static let receiverID = "bridge.deck"
    /// Even when the sun projects the cast behind the deck, the vault
    /// occludes the sky. Step the penumbra out past the projecting ribs.
    static let vaultShade: [Path] = [1.55, 0.88, 0.32].map { inset in
        let reach = width + CityBridge.portalRelief + inset
        let footprint = deck.insetBy(dx: -reach, dy: 0)
        return closedPath(CitySceneStaticPaths.projectedCorners(footprint, z: CityWaterline.surfaceZ))
    }
    static let receiver = closedPath(bridge.projectedSurface(in: CityBridge.gradeBounds))

    private static let nearFace = wall(atX: CityBridge.faceX, from: deck.minY, to: deck.maxY, top: bridge.surfaceZ(alongY:)) {
        bridge.soffitZ(alongY: $0) ?? (CityBridge.wetSpan.contains($0) ? CityWaterline.surfaceZ : 0)
    }

    private static let archivolts = [CityBridge.arches.first, CityBridge.arches.second].map { span in
        func intrados(_ y: CGFloat) -> CGFloat { bridge.soffitZ(alongY: y) ?? CityWaterline.surfaceZ }
        return wall(atX: CityBridge.faceX + CityBridge.portalRelief, from: span.lowerBound, to: span.upperBound,
                    top: { min(bridge.surfaceZ(alongY: $0), intrados($0) + CityBridge.portalBand) }, bottom: intrados)
    }

    private static let parapets = [deck.minX - width, deck.maxX + width].map { x in
        wall(atX: x, from: deck.minY, to: deck.maxY,
             top: { bridge.surfaceZ(alongY: $0) + CityBridge.parapetHeight * 0.8 }, bottom: bridge.surfaceZ(alongY:))
    }

    private static let cutwater: Path = {
        let x = CityBridge.faceX, reach = CityBridge.cutwaterReach
        let pier = CityBridge.arches.pier, bottom = CityWaterline.surfaceZ
        let tip = CityBridge.crownY - reach / 4
        let peak = bottom + CityBridge.cutwaterRise
        return closedPath([IsoProjection.project(x, pier.lowerBound, bottom),
                       IsoProjection.project(x + reach, tip, bottom),
                       IsoProjection.project(x, pier.upperBound, bottom),
                       IsoProjection.project(x, pier.upperBound, peak),
                       IsoProjection.project(x + reach, tip, bottom + 0.17),
                       IsoProjection.project(x, pier.lowerBound, peak)])
    }()

    /// The ferry may remain visible through a vault, but never through the
    /// graded road, spandrels or cutwater standing between it and the view.
    static let hull = (parapets + archivolts).reduce(top.union(nearFace).union(cutwater)) { $0.union($1) }

    static let thresholds: (light: Path, dark: Path, riser: Path) = {
        var light = Path(), dark = Path(), riser = Path()
        for (index, ramp) in CityBridge.approachRamps.enumerated() {
            let blockCount = max(1, Int((ramp.width / 0.65).rounded()))
            let blockWidth = ramp.width / CGFloat(blockCount)
            for i in 0..<blockCount {
                let block = CGRect(x: ramp.minX + CGFloat(i) * blockWidth, y: ramp.minY,
                                   width: blockWidth, height: ramp.height)
                let paver = closedPath(bridge.projectedSurface(in: block))
                if (i + index).isMultiple(of: 2) { light.addPath(paver) }
                else { dark.addPath(paver) }
            }
            riser.addPath(wall(atX: ramp.maxX, from: ramp.minY, to: ramp.maxY,
                               top: bridge.surfaceZ(alongY:), bottom: { _ in 0 }))
        }
        return (light, dark, riser)
    }()

    private static func wall(atX x: CGFloat, from start: CGFloat, to end: CGFloat,
                             top: (CGFloat) -> CGFloat, bottom: (CGFloat) -> CGFloat) -> Path {
        var samples = CityBridge.profileStations(in: start...end)
        for y in [CityBridge.wetSpan.lowerBound, CityBridge.arches.first.lowerBound,
                  CityBridge.arches.first.upperBound, CityBridge.arches.second.lowerBound,
                  CityBridge.arches.second.upperBound, CityBridge.wetSpan.upperBound] where y > start && y < end {
            samples.append(y)
        }
        samples.sort()
        return closedPath(samples.map { IsoProjection.project(x, $0, top($0)) }
            + samples.reversed().map { IsoProjection.project(x, $0, bottom($0)) })
    }
}

// MARK: - Province cache

/// The far camera cannot resolve moving leaves or fan blades. Bake stationary
/// solids once at the actual backing resolution, not at the terrain tile's
/// zoom bucket. Moving actors, weather, vehicles and sky stay on the live clock.
@MainActor
final class CityProvincePlate {
    struct Key: Equatable {
        let layout: UUID
        let observation: UUID
        let camera: CityCamera
        let size: CGSize
        let scale: CGFloat
        let sample: CityPalette.Sample
        let weather: WeatherTier
        let flash: Bool
        let still: Bool
        let interactive: Bool
        let stages: [String: Int]
        let sites: [String: SiteLifecycle]
        let telemetry: CityTelemetryDirectives
        let rooms: Set<RoomID>
        let eras: [String: CityRuntimeEra]
    }

    private static var last: CityProvincePlate?
    private let key: Key
    private let image, casts: CGImage
    private let hits: [CitySceneEntity]
    private let occlusion: CityProvinceDepth

    private init(key: Key, image: CGImage, casts: CGImage, hits: [CitySceneEntity], occlusion: CityProvinceDepth) {
        self.key = key
        self.image = image
        self.casts = casts
        self.hits = hits
        self.occlusion = occlusion
    }

    static func render(key: Key, enqueue: (inout CityLiveQueue, CitySceneHitSink?) -> Void,
                       shadows: @escaping @MainActor (inout GraphicsContext, CitySurfaceShadows) -> Void) -> CityProvincePlate? {
        if let last, last.key == key { return last }
        let sink = key.interactive ? CitySceneHitSink() : nil
        sink?.beginFrame(camera: key.camera)
        let depth = CityProvinceDepth()
        var queue = CityLiveQueue()
        enqueue(&queue, sink)
        let solids = queue
        func raster(_ paint: @escaping CityLiveDraw) -> CGImage? {
            let view = Canvas { ctx, _ in
                ctx.translateBy(x: key.camera.translation.width, y: key.camera.translation.height)
                ctx.scaleBy(x: key.camera.scale, y: key.camera.scale)
                paint(&ctx)
            }.frame(width: key.size.width, height: key.size.height).environment(\.displayScale, key.scale)
            let renderer = ImageRenderer(content: view)
            renderer.scale = key.scale
            return renderer.cgImage
        }
        // Keep the cast alpha separate so moving lights can erase it without
        // having to rasterize the entire stationary scene on each tick.
        guard let casts = raster({ shadows(&$0, solids.shadows) }),
              let image = raster({ solids.draw(context: &$0, hitSink: sink, recording: depth, drawGroundShadows: false) })
        else { return nil }
        let plate = CityProvincePlate(key: key, image: image, casts: casts, hits: sink?.entities ?? [], occlusion: depth)
        last = plate
        return plate
    }

    func drawCasts(in context: inout GraphicsContext) { draw(casts, in: &context) }

    private func draw(_ source: CGImage, in context: inout GraphicsContext) {
        let factor = key.scale * key.camera.scale
        let rect = CGRect(origin: key.camera.invert(.zero), size: CGSize(
            width: CGFloat(source.width) / factor, height: CGFloat(source.height) / factor))
        context.draw(Image(decorative: source, scale: 1).interpolation(.none), in: rect)
    }

    func composite(in context: inout GraphicsContext, queue: inout CityLiveQueue, sink: CitySceneHitSink?) {
        draw(image, in: &context)
        sink?.appendProjected(hits)
        queue.provinceDepth = occlusion
    }
}

/// Index the same solids and separating axes as the live Kahn pass. A moving
/// object behind a retained solid is clipped against its projected hull, not
/// its bounding rectangle (which would cut holes in the street at corners).
@MainActor
final class CityProvinceDepth {
    private struct Hull {
        let box: CityWorldBox
        let bounds: CGRect
        let path: Path
    }
    private var cells: [SIMD2<Int>: [Int]] = [:]
    private var solids: [Hull] = []
    private var seen: [Int] = []
    private var stamp = 0
    private func cell(_ value: CGFloat) -> Int { Int(floor(value / 64)) }

    func record(_ box: CityWorldBox) {
        let bounds = box.projectedBounds
        guard !bounds.isEmpty, box.maxZ > box.minZ else { return }
        let a = box.minX, b = box.maxX, c = box.minY, d = box.maxY
        let low = box.minZ, high = box.maxZ
        var path = Path()
        path.addLines([IsoProjection.project(a, c, high), IsoProjection.project(b, c, high),
                       IsoProjection.project(b, c, low), IsoProjection.project(b, d, low),
                       IsoProjection.project(a, d, low), IsoProjection.project(a, d, high)])
        path.closeSubpath()
        let index = solids.count
        solids.append(Hull(box: box, bounds: bounds, path: path))
        seen.append(0)
        for x in cell(bounds.minX)...cell(bounds.maxX) {
            for y in cell(bounds.minY)...cell(bounds.maxY) { cells[SIMD2(x, y), default: []].append(index) }
        }
    }

    func draw(_ entity: CitySceneEntity, in context: GraphicsContext, sink: CitySceneHitSink?, paint: CityLiveDraw) {
        var layer = context
        let bounds = entity.depthBounds
        var hidden = false
        if entity.layer == .world, !bounds.isEmpty, bounds.isFiniteRect {
            stamp &+= 1
            for x in cell(bounds.minX)...cell(bounds.maxX) {
                for y in cell(bounds.minY)...cell(bounds.maxY) {
                    guard let indices = cells[SIMD2(x, y)] else { continue }
                    for i in indices where seen[i] != stamp {
                        seen[i] = stamp
                        let hull = solids[i]
                        guard hull.bounds.intersects(bounds), CityWorldBox.isBehind(entity.box, hull.box) == true else { continue }
                        if hull.path.contains(CGPoint(x: bounds.midX, y: bounds.midY)) { hidden = true }
                        layer.clip(to: hull.path, options: .inverse)
                    }
                }
            }
        }
        if !hidden { sink?.record(entity) }
        paint(&layer)
    }
}

private extension CGRect {
    var isFiniteRect: Bool { !isInfinite && minX.isFinite && minY.isFinite && maxX.isFinite && maxY.isFinite }
}

