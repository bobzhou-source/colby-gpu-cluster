import SwiftUI

/// Off-main ground painter. Holds immutable scene inputs and draws the z == 0
/// plate into a `CityDrawingContext` (SwiftUI adapter or background CGContext).
struct CityGroundPlatePainter: @unchecked Sendable {
    let scape: CityScape
    let staticPaths: CitySceneStaticPaths
    let spriteAtlas: CitySpriteAtlas
    var renderStyle: CityRenderStyle = .voxel

    private func nightified(_ token: RGB, sample: CityPalette.Sample, attenuation: Double = 1) -> Color {
        CityPalette.nightify(token, night: sample.night * attenuation).color
    }

    private func nightColor(_ r: Double, _ g: Double, _ b: Double, sample: CityPalette.Sample, attenuation: Double = 1) -> Color {
        CityPalette.nightify(RGB(r: r, g: g, b: b), night: sample.night * attenuation).color
    }

    private func surfaceColor(day: RGB, night: RGB, sample: CityPalette.Sample, attenuation: Double = 1, daylightLift: Double = CityPalette.surfaceDaylightLift) -> Color {
        CityPalette.surface(day: day, night: night, sample: sample, nightAttenuation: attenuation, daylightLift: daylightLift).color
    }

    private func drawWildflowerDrifts(context: inout CityDrawingContext, sample: CityPalette.Sample, chasm: CGRect?) {
        let bounds = staticPaths.groundWorldBounds
        let polylines = [scape.avenue] + scape.localStreets + [scape.river]
        let pixelArtActive = renderStyle == .voxel || (spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0)
        func clearOfInfrastructure(_ x: CGFloat, _ y: CGFloat) -> Bool {
            let point = CGPoint(x: x, y: y)
            if let chasm, chasm.insetBy(dx: -1.5, dy: -1.5).contains(point) { return false }
            if CityRiverLife.isNearBridge(x: x, y: y)
                || scape.parkingLots.contains(where: {
                    $0.rect.insetBy(dx: -0.4, dy: -0.4).contains(point)
                        || $0.drivewayRect.insetBy(dx: -0.4, dy: -0.4).contains(point)
                }) { return false }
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
            let hash = UInt(bitPattern: CityRenderer.byteHash("wildflower-drift-\(drift)"))
            let cx = bounds.minX + 8 + CGFloat(hash % 941) / 941 * (bounds.width - 16)
            let cy = bounds.minY + 8 + CGFloat((hash >> 10) % 947) / 947 * (bounds.height - 16)
            guard clearOfInfrastructure(cx, cy) else { continue }
            let petals = 7 + Int((hash >> 20) % 6)
            for petal in 0..<petals {
                let phash = UInt(bitPattern: CityRenderer.byteHash("wildflower-\(drift)-\(petal)"))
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

    /// Material already lit for the hour; use the same grade as the ground
    /// wash for cuts and raised masonry that fall outside that wash's path.
    private func gradeCliff(_ lit: RGB, sample: CityPalette.Sample, storm: Bool) -> Color {
        guard storm else { return lit.color }
        return CityRenderer.mixed(lit, CityRenderer.stormWashInk, CityRenderer.stormWashOpacity(night: sample.night)).color
    }

    private func drawDioramaBase(context: inout CityDrawingContext, sample: CityPalette.Sample, storm: Bool) {
        func material(_ token: RGB) -> Color {
            gradeCliff(CityPalette.nightify(token, night: sample.night), sample: sample, storm: storm)
        }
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

        guard renderStyle == .voxel || (spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0) else {
            let depth: CGFloat = 10
            context.fill(
                staticPaths.ground.offsetBy(dx: 0, dy: depth * 1.7),
                with: .color(CalmCityStyle.ink.color.opacity(0.07 * shadowStrength))
            )
            for (a, b, shade) in [(southwest, near, 0.0), (near, southeast, 0.16)] as [(CGPoint, CGPoint, Double)] {
                let lip = CityRenderer.mixed(CalmCityStyle.ground, CalmCityStyle.ink, 0.22 + shade)
                let board = CityRenderer.mixed(CalmCityStyle.soilTop, CalmCityStyle.ink, shade)
                let core = CityRenderer.mixed(CalmCityStyle.soilDeep, CalmCityStyle.ink, shade)
                context.fill(band(a, b, 0, 1.6), with: .color(material(lip)))
                context.fill(band(a, b, 1.6, depth * 0.62), with: .color(material(board)))
                context.fill(band(a, b, depth * 0.62, depth), with: .color(material(core)))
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

        let turfLight = CityRenderer.mixed(CalmCityStyle.leaf, CalmCityStyle.ground, 0.28)
        let soilOchre = RGB(r: 170, g: 126, b: 80)
        let slateUpper = RGB(r: 92, g: 98, b: 118)
        let slateMid = RGB(r: 68, g: 74, b: 94)
        let slateDeep = RGB(r: 48, g: 54, b: 72)

        for (faceIdx, (a, b, shade)) in [(southwest, near, 0.0), (near, southeast, 0.18)].enumerated() {
            let turfTone = CityRenderer.mixed(turfLight, CalmCityStyle.ink, shade * 0.8)
            let soilTone = CityRenderer.mixed(soilOchre, CalmCityStyle.ink, shade)
            let rockTopTone = CityRenderer.mixed(slateUpper, CalmCityStyle.ink, shade)
            let rockMidTone = CityRenderer.mixed(slateMid, CalmCityStyle.ink, shade)
            let rockDeepTone = CityRenderer.mixed(slateDeep, CalmCityStyle.ink, shade)

            // Bedrock strata (2.6..9.5 wu) + stepped rock crag blocks
            context.fill(band(a, b, soilBottom, bedrockMid), with: .color(material(rockTopTone)))
            context.fill(band(a, b, bedrockMid, bedrockLower), with: .color(material(rockMidTone)))
            context.fill(band(a, b, bedrockLower, bedrockBottom), with: .color(material(rockDeepTone)))
            context.fill(band(a, b, lipBottom, soilBottom), with: .color(material(soilTone)))

            // Stepped bedrock masonry/crag facets & moss pockets along the cliff wall
            let segmentCount = 26
            for seg in 0..<segmentCount {
                let h = UInt(bitPattern: CityRenderer.byteHash("diorama-cliff-\(faceIdx)-\(seg)"))
                let t0 = CGFloat(seg) / CGFloat(segmentCount)
                let t1 = CGFloat(seg + 1) / CGFloat(segmentCount)
                let p0 = CGPoint(x: a.x + (b.x - a.x) * t0, y: a.y + (b.y - a.y) * t0)
                let p1 = CGPoint(x: a.x + (b.x - a.x) * t1, y: a.y + (b.y - a.y) * t1)
                if h % 3 == 0 {
                    let topOff = soilBottom + CGFloat((h >> 3) % 4) * 2.2
                    let botOff = min(bedrockBottom - 1.5, topOff + 7.5 + CGFloat((h >> 6) % 3) * 3.0)
                    let facetShade = h % 2 == 0 ? rockMidTone : CityRenderer.mixed(rockTopTone, CalmCityStyle.paper, 0.12)
                    context.fill(band(p0, p1, topOff, botOff), with: .color(material(facetShade)))
                }
                // Warm ochre soil root/pebble notch
                if h % 4 == 1 {
                    context.fill(
                        band(p0, p1, lipBottom + 2.0, soilBottom - 1.5),
                        with: .color(material(CityRenderer.mixed(soilTone, CalmCityStyle.ink, 0.18)))
                    )
                }
                // Hanging green moss tufts below the turf overhang
                if h % 5 == 2 {
                    let tuftDrop = soilBottom + 2.5 + CGFloat((h >> 9) % 3) * 1.8
                    context.fill(band(p0, p1, lipBottom, tuftDrop), with: .color(material(CityRenderer.mixed(CalmCityStyle.leafDeep, CalmCityStyle.ink, shade))))
                }
                // Stepped crisp dark rock under-lip along bottom edge
                if h % 2 == 0 {
                    context.fill(
                        band(p0, p1, bedrockBottom - 2.2, bedrockBottom + 1.2),
                        with: .color(material(CityRenderer.mixed(rockDeepTone, CalmCityStyle.ink, 0.32)))
                    )
                }
            }

            context.fill(
                band(a, b, lipBottom, lipBottom + 1.4),
                with: .color(material(CalmCityStyle.ink).opacity(0.32))
            )

            // Crisp green turf overhanging lip (0..0.9 wu) with stepped grass teeth
            let turfColor = material(turfTone)
            context.fill(band(a, b, 0, lipBottom), with: .color(turfColor))
            for tooth in 0..<32 where tooth % 3 != 0 {
                let th = UInt(bitPattern: CityRenderer.byteHash("turf-tooth-\(faceIdx)-\(tooth)"))
                let t0 = CGFloat(tooth) / 32.0
                let t1 = CGFloat(tooth + 1) / 32.0
                let p0 = CGPoint(x: a.x + (b.x - a.x) * t0, y: a.y + (b.y - a.y) * t0)
                let p1 = CGPoint(x: a.x + (b.x - a.x) * t1, y: a.y + (b.y - a.y) * t1)
                let extra = CGFloat(1 + th % 2) * 1.4
                context.fill(band(p0, p1, lipBottom, lipBottom + extra), with: .color(turfColor))
            }

            // Crisp stratum divider lines & outer keyline
            stroke(
                context: &context,
                [CGPoint(x: a.x, y: a.y + bedrockBottom), CGPoint(x: b.x, y: b.y + bedrockBottom)],
                color: material(CalmCityStyle.ink).opacity(0.68),
                width: 1.2
            )
            stroke(
                context: &context,
                [CGPoint(x: a.x, y: a.y + soilBottom), CGPoint(x: b.x, y: b.y + soilBottom)],
                color: material(CalmCityStyle.ink).opacity(0.35),
                width: 0.7
            )
        }

        // Dark shaded corner seam at near vertex + outer corner lines
        let seamInk = material(CalmCityStyle.ink).opacity(0.75)
        for corner in [southwest, near, southeast] {
            stroke(
                context: &context,
                [corner, CGPoint(x: corner.x, y: corner.y + bedrockBottom)],
                color: corner == near ? seamInk : seamInk.opacity(0.6),
                width: corner == near ? 1.6 : 1.0
            )
        }
    }

    private func drawFieldParcels(
        context: inout CityDrawingContext,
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

        let blockers: Set<CityOccupancy.Tag> = [
            .road, .avenue, .bridge, .plotCore, .building, .campground, .campClearing,
            .terrain, .parkingLot, .parkingDriveway,
        ]
        let parcelGrid = FootprintGrid(
            rects: staticPaths.occupancy.footprints.compactMap { blockers.contains($0.tag) ? $0.rect : nil },
            bounds: bounds, cell: 16
        )
        let woods = FootprintGrid(
            rects: staticPaths.occupancy.footprints.compactMap { $0.tag == .woodland ? $0.rect : nil },
            bounds: bounds, cell: 16
        )
        let chasmMargin = chasm?.insetBy(dx: -1.5, dy: -1.5)
        let hasPastureSprite = renderStyle == .sprites && spriteAtlas.hasSprite(key: "ground.pasture")

        // Irregular mowing and moisture contours with no parcel outlines.
        // Jitter in world space makes their positions independent of raster
        // tile and view scale; batching each shade keeps paint calls bounded.
        let washColors = [
            CityRenderer.mixed(CalmCityStyle.ground, CalmCityStyle.spruce, 0.43),
            CityRenderer.mixed(CalmCityStyle.ground, CalmCityStyle.leafDeep, 0.59),
            CityRenderer.mixed(CalmCityStyle.ground, CalmCityStyle.paper, 0.53),
        ]
        var washes = [Path](repeating: Path(), count: washColors.count)
        var centers = washes
        let contourCull = visibleRect.insetBy(dx: -92, dy: -62)
        Self.forEachTurfCell(in: contourWindow, step: 12.5) { x, y, seed in
            guard contourCull.contains(IsoProjection.project(x, y)) else { return }
            let site = CGRect(x: x - 3, y: y - 3, width: 6, height: 6)
            guard chasmMargin?.intersects(site) != true else { return }
            let moist = woods.intersectsAny(site)
                || staticPaths.occupancy.touchesWater(site, margin: CityOccupancy.parcelShoreMargin)
            let radius = 4.4 + CGFloat((seed >> 23) & 15) * 0.29
            let minorRadius = radius * (0.48 + CGFloat((seed >> 28) & 7) * 0.047)
            if !moist {
                guard (seed >> 18) & 3 != 0,
                      !parcelGrid.intersectsAny(site.insetBy(dx: 2 - radius, dy: 2 - radius)) else { return }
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
                path.move(to: p(-1, -0.03))
                path.addCurve(to: p(-0.14, -1), control1: p(-0.94, -0.72), control2: p(-0.56, -1.09))
                path.addCurve(to: p(1, -0.16), control1: p(0.34, -0.90), control2: p(0.95, -0.72))
                path.addCurve(to: p(0.25, 1), control1: p(1.08, 0.34), control2: p(0.63, 0.93))
                path.addCurve(to: p(-1, -0.03), control1: p(-0.27, 1.04), control2: p(-0.99, 0.52))
                path.closeSubpath()
            }
            contour(scale: 1, into: &washes[tone])
            contour(scale: 0.63, into: &centers[tone])
        }

        context.saveGState()
        context.clip(to: staticPaths.ground)
        for tone in washColors.indices where !washes[tone].isEmpty {
            let color = nightified(washColors[tone], sample: sample)
            if tone != 0 && hasPastureSprite {
                _ = spriteAtlas.drawTiledTexture(key: "ground.pasture", context: &context, in: washes[tone],
                                                sample: sample, opacity: 0.20)
            } else {
                context.fill(washes[tone], with: .color(color.opacity(tone == 0 ? 0.29 : 0.18)))
            }
            context.fill(centers[tone], with: .color(color.opacity(tone == 0 ? 0.17 : 0.11)))
        }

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
            let highlights = CityRenderer.mixed(CalmCityStyle.ground, CalmCityStyle.paper, 0.65)
            let shadows = CityRenderer.mixed(CalmCityStyle.ground, CalmCityStyle.spruce, 0.64)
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
        context: inout CityDrawingContext,
        visibleRect: CGRect,
        sample: CityPalette.Sample,
        band: ZoomBand,
        storm: Bool
    ) {
        let chasm = CityRenderer.worksChasmBounds(
            scape: scape, groundWorldBounds: staticPaths.groundWorldBounds, spriteAtlas: spriteAtlas, renderStyle: renderStyle
        )
        drawDioramaBase(context: &context, sample: sample, storm: storm)
        if renderStyle == .voxel || !spriteAtlas.drawTiledTexture(
            key: "ground.meadow",
            context: &context,
            in: staticPaths.ground,
            sample: sample
        ) {
            // Aerial perspective baked into the lawn itself: the far rim washes
            // toward the horizon sky while the near rim settles a half-step
            // deeper, so the diorama reads depth before any object is drawn.
            let worldBounds = staticPaths.groundWorldBounds
            let farCorner = IsoProjection.project(worldBounds.minX, worldBounds.minY)
            let nearCorner = IsoProjection.project(worldBounds.maxX, worldBounds.maxY)
            let horizonWash = CityRenderer.mixed(sample.skyHorizon, sample.skyTop, 0.3)
            let farGround = CityRenderer.mixed(CalmCityStyle.ground, horizonWash, 0.26)
            let middleGround = CityRenderer.mixed(CalmCityStyle.ground, CalmCityStyle.marigold, 0.07)
            let nearGround = CityRenderer.mixed(CalmCityStyle.ground, CalmCityStyle.ink, 0.07)
            context.fill(
                staticPaths.ground,
                with: .linearGradient(
                    Gradient(colors: [
                        nightified(farGround, sample: sample, attenuation: 0.85),
                        nightified(middleGround, sample: sample),
                        nightified(nearGround, sample: sample),
                    ]),
                    startPoint: farCorner,
                    endPoint: nearCorner
                )
            )
        }
        drawFieldParcels(context: &context, sample: sample, band: band, visibleRect: visibleRect, chasm: chasm)
        drawWildflowerDrifts(context: &context, sample: sample, chasm: chasm)
        drawHills(context: &context, sample: sample, visibleRect: visibleRect, chasm: chasm)
        drawMountains(context: &context, sample: sample, visibleRect: visibleRect)

        drawWater(context: &context, sample: sample, storm: storm)
        drawRoadNetwork(context: &context, sample: sample, band: band, chasm: chasm)
        drawBridge(context: &context, sample: sample)
        drawCityDetail(context: &context, visibleRect: visibleRect, band: band, sample: sample, chasm: chasm)
        if storm {
            // Terrain only: the chasm sky and the paper margins stay clear.
            context.fill(staticPaths.ground, with: .color(CityRenderer.stormWash(night: sample.night)))
        }
        if let chasm {
            drawWorksSkyChasm(context: &context, chasm: chasm, sample: sample, band: band, storm: storm)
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
        context: inout CityDrawingContext,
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
        let roadPaint = layers.compactMap { layer in staticPaths.roadPaint[layer].map { (layer, $0) } }
        for (_, paint) in roadPaint { context.fill(paint.sidewalk, with: .color(sidewalk)) }
        for (_, paint) in roadPaint { context.stroke(paint.sidewalkJoints, with: .color(joint), lineWidth: 0.55) }
        for (_, paint) in roadPaint { context.fill(paint.curb, with: .color(curb)) }
        for (_, paint) in roadPaint { context.fill(paint.curbLip, with: .color(curbLip)) }
        for (_, paint) in roadPaint { context.fill(paint.asphalt, with: .color(asphalt)) }
        let parking = staticPaths.parkingPaint
        if !parking.curb.isEmpty {
            context.fill(parking.curb, with: .color(curb))
            context.fill(parking.asphalt, with: .color(asphalt))
            let planting = CityRenderer.mixed(CalmCityStyle.ground, CalmCityStyle.leafDeep, 0.26)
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
        for (layer, paint) in roadPaint {
            if band == .province || layer == .country {
                context.fill(paint.goldSolid, with: .color(gold))
            } else {
                context.fill(paint.goldDashes, with: .color(gold))
                context.fill(paint.streetDashes, with: .color(marking.opacity(0.6)))
            }
            context.fill(paint.zebra, with: .color(marking.opacity(zebraOpacity)))
        }
        guard band != .province else { return }
        // Solid stop bars across each controlled approach's right-hand lane.
        var bars = Path()
        for approach in scape.trafficControl.approaches {
            let bar = approach.bar
            if chasm?.intersects(bar) == true { continue }
            bars.addLines([
                IsoProjection.project(bar.minX, bar.minY), IsoProjection.project(bar.maxX, bar.minY),
                IsoProjection.project(bar.maxX, bar.maxY), IsoProjection.project(bar.minX, bar.maxY),
            ])
            bars.closeSubpath()
        }
        context.fill(bars, with: .color(marking.opacity(min(1, zebraOpacity + 0.08))))
    }

    private func drawParkingBays(context: inout CityDrawingContext, sample: CityPalette.Sample) {
        var brackets = Path()
        for spot in staticPaths.placement.occupiedBays {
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

    private func drawBridge(context: inout CityDrawingContext, sample: CityPalette.Sample) {
        let deck = scape.bridgeDeck
        // Same-grade underlay closes the subpixel seam against the two roads.
        fill(context: &context, CitySceneStaticPaths.projectedCorners(deck), color: asphaltColor(sample))
        // The voxel span, arches and parapets render live over the river.
        guard renderStyle == .sprites else { return }
        let key = "prop.bridge"
        if let sprite = spriteAtlas.projectedSpriteBounds(key: key, at: .zero, flipX: true),
           let entry = spriteAtlas.entry(forKey: key),
           let width = entry.pixelWidth, let height = entry.pixelHeight {
            // Art landmarks in source pixels: deck centre (160, 93), long
            // edge (227, 91), short edge (58, -29). The art is not true
            // 2:1 iso, so map both deck edges exactly onto the projected
            // deck (flipped: long edge runs +y, short edge runs -x).
            let kx = sprite.width / CGFloat(width), ky = sprite.height / CGFloat(height)
            let u1 = CGVector(dx: -227 * kx, dy: 91 * ky), u2 = CGVector(dx: -58 * kx, dy: -29 * ky)
            let v1 = CGVector(dx: -IsoProjection.s * deck.height, dy: IsoProjection.fy * deck.height)
            let v2 = CGVector(dx: -IsoProjection.s * deck.width, dy: -IsoProjection.fy * deck.width)
            let det = u1.dx * u2.dy - u2.dx * u1.dy
            let a = (v1.dx * u2.dy - v2.dx * u1.dy) / det, c = (v2.dx * u1.dx - v1.dx * u2.dx) / det
            let b = (v1.dy * u2.dy - v2.dy * u1.dy) / det, d = (v2.dy * u1.dx - v1.dy * u2.dx) / det
            let sx = a * kx, sy = d * ky
            let center = IsoProjection.project(deck.midX, deck.midY, CityBridge.deckZ)
            let anchorX = sprite.minX + CGFloat(width - 160) * kx
            let anchorY = sprite.minY + 93 * ky
            let transform = CGAffineTransform(a: a, b: b, c: c, d: d,
                                              tx: center.x - a * anchorX - c * anchorY,
                                              ty: center.y - b * anchorX - d * anchorY)

            // The deck's upward screen-space sweep includes lamps and
            // parapets. Below the deck, the near arch face hangs straight
            // down from the near parapet edge wherever that edge spans
            // water and enters each bank on a vertical line. It reaches
            // just past the shore onto the bank footing where the arch feet
            // stand, then the ground covers it; the face over the dry
            // approaches stays buried, so both road ends stay flush.
            // Parapets stand just outside the paved deck edges.
            let corners = CitySceneStaticPaths.projectedCorners(deck.insetBy(dx: -0.8, dy: 0), z: CityBridge.deckZ)
            let lift = 55 * sy // include both lamps and their posts
            func raised(_ index: Int) -> CGPoint {
                CGPoint(x: corners[index].x, y: corners[index].y - lift)
            }
            let northPost = CGPoint(x: corners[1].x + 9 * sx, y: corners[1].y - 8 * sy)
            var sweep = Path()
            sweep.addLines([corners[3], corners[2], corners[1], northPost,
                            CGPoint(x: northPost.x, y: raised(1).y), raised(0), raised(3)])
            sweep.closeSubpath()
            let nearX = deck.maxX + 0.8
            let wet = stride(from: deck.minY, through: deck.maxY, by: 0.1).filter {
                staticPaths.river.contains(IsoProjection.project(nearX, $0, CityBridge.deckZ))
            }
            var clip = staticPaths.river.union(sweep)
            if let north = wet.first, let south = wet.last {
                let top = IsoProjection.project(nearX, north, CityBridge.deckZ)
                let bottom = IsoProjection.project(nearX, south, CityBridge.deckZ)
                let drop = max(0, sprite.applying(transform).maxY - top.y)
                var skirt = Path()
                skirt.addLines([bottom, top, CGPoint(x: top.x, y: top.y + drop), CGPoint(x: bottom.x, y: bottom.y + drop)])
                skirt.closeSubpath()
                let footing = staticPaths.river.strokedPath(StrokeStyle(lineWidth: 2 * Self.bridgeFootingReach))
                clip = clip.union(skirt.intersection(footing.union(staticPaths.river)))
            }
            context.saveGState()
            context.clip(to: clip)
            context.concatenate(transform)
            let drewSprite = spriteAtlas.drawStaticSprite(
                key: key, context: &context, at: .zero, sample: sample,
                litFraction: sample.night > 0.2 ? 1.0 : 0.35, flipX: true
            )
            context.restoreGState()
            if drewSprite { return }
        }
        let parapet = nightified(DistrictStyle.Civic.limestone, sample: sample)
        for x in [deck.minX, deck.maxX] {
            stroke(context: &context, [IsoProjection.project(x, deck.minY, CityBridge.deckZ),
                                        IsoProjection.project(x, deck.maxY, CityBridge.deckZ)], color: parapet, width: 1.3)
        }
    }

    /// Screen units the arch feet sit below the river's shore line in the
    /// `prop.bridge` art.
    private static let bridgeFootingReach: CGFloat = 13

    private func drawWorksSkyChasm(
        context: inout CityDrawingContext,
        chasm: CGRect,
        sample: CityPalette.Sample,
        band: ZoomBand,
        storm: Bool
    ) {
        func material(_ token: RGB, attenuation: Double = 1) -> Color {
            gradeCliff(CityPalette.nightify(token, night: sample.night * attenuation), sample: sample, storm: storm)
        }
        let nw = IsoProjection.project(chasm.minX, chasm.minY, 0)
        let ne = IsoProjection.project(chasm.maxX, chasm.minY, 0)
        let se = IsoProjection.project(chasm.maxX, chasm.maxY, 0)
        let sw = IsoProjection.project(chasm.minX, chasm.maxY, 0)
        var chasmPath = Path()
        chasmPath.addLines([nw, ne, se, sw])
        chasmPath.closeSubpath()

        // 1. Recessed sky-chasm basin (lighter than island rock undersides at night)
        let dayChasmTop = CityRenderer.mixed(sample.skyTop, CalmCityStyle.water, 0.22)
        let dayChasmBottom = CityRenderer.mixed(sample.skyHorizon, CalmCityStyle.skyTop, 0.52)
        let nightChasmTop = RGB(r: 44, g: 60, b: 106)
        let nightChasmBottom = RGB(r: 62, g: 82, b: 134)
        let chasmTop = CityRenderer.mixed(dayChasmTop, nightChasmTop, sample.night).color
        let chasmBottom = CityRenderer.mixed(dayChasmBottom, nightChasmBottom, sample.night).color
        context.fill(
            chasmPath,
            with: .linearGradient(
                Gradient(colors: [chasmTop, chasmBottom]),
                startPoint: nw,
                endPoint: se
            )
        )

        // 2. Interior stepped cut-limestone cliff rim & bedrock walls (north & west faces)
        context.saveGState()
        context.clip(to: chasmPath)
        let fz = IsoProjection.fz
        let corniceH = 0.65 * fz
        let ashlarH = 2.1 * fz
        let cliffBottom = -CityRenderer.worksChasmFloorZ * fz

        func wallQuad(_ a: CGPoint, _ b: CGPoint, _ top: CGFloat, _ bottom: CGFloat) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: a.x, y: a.y + top))
            p.addLine(to: CGPoint(x: b.x, y: b.y + top))
            p.addLine(to: CGPoint(x: b.x, y: b.y + bottom))
            p.addLine(to: CGPoint(x: a.x, y: a.y + bottom))
            p.closeSubpath()
            return p
        }

        for (faceIdx, (a, b, shade)) in [(nw, ne, 0.0), (nw, sw, 0.16)].enumerated() {
            let cornice = CityRenderer.mixed(DistrictStyle.Civic.limestone, CalmCityStyle.ink, shade * 0.7)
            let ashlar = CityRenderer.mixed(DistrictStyle.Civic.limestone, CalmCityStyle.soilDeep, 0.25 + shade)
            let rockUpper = CityRenderer.mixed(RGB(r: 86, g: 92, b: 112), CalmCityStyle.ink, shade)
            let rockLower = CityRenderer.mixed(RGB(r: 62, g: 68, b: 88), CalmCityStyle.ink, shade)

            context.fill(wallQuad(a, b, ashlarH, cliffBottom * 0.72), with: .color(material(rockUpper)))
            context.fill(wallQuad(a, b, cliffBottom * 0.72, cliffBottom), with: .color(material(rockLower)))
            context.fill(wallQuad(a, b, corniceH, ashlarH), with: .color(material(ashlar)))
            context.fill(wallQuad(a, b, 0, corniceH), with: .color(material(cornice)))

            let blocks = 18
            for idx in 0..<blocks {
                let bh = UInt(bitPattern: CityRenderer.byteHash("chasm-wall-\(faceIdx)-\(idx)"))
                let t0 = CGFloat(idx) / CGFloat(blocks)
                let t1 = CGFloat(idx + 1) / CGFloat(blocks)
                let p0 = CGPoint(x: a.x + (b.x - a.x) * t0, y: a.y + (b.y - a.y) * t0)
                let p1 = CGPoint(x: a.x + (b.x - a.x) * t1, y: a.y + (b.y - a.y) * t1)
                if bh % 3 == 0 {
                    context.fill(
                        wallQuad(p0, p1, ashlarH, cliffBottom - CGFloat(bh % 4) * 2.5),
                        with: .color(material(CityRenderer.mixed(rockUpper, CalmCityStyle.ink, 0.22)))
                    )
                }
                if bh % 4 == 1 {
                    context.fill(
                        wallQuad(p0, p1, corniceH, corniceH + 2.4),
                        with: .color(material(CalmCityStyle.leafDeep))
                    )
                }
            }
            stroke(
                context: &context,
                [CGPoint(x: a.x, y: a.y + corniceH), CGPoint(x: b.x, y: b.y + corniceH)],
                color: material(CalmCityStyle.ink).opacity(0.35),
                width: 0.7
            )
            stroke(
                context: &context,
                [CGPoint(x: a.x, y: a.y + ashlarH), CGPoint(x: b.x, y: b.y + ashlarH)],
                color: material(CalmCityStyle.ink).opacity(0.45),
                width: 0.8
            )
        }
        stroke(
            context: &context,
            [nw, CGPoint(x: nw.x, y: nw.y + cliffBottom)],
            color: material(CalmCityStyle.ink).opacity(0.55),
            width: 1.2
        )

        // The diffuse sea stays on the plate; individual banks drift in the live pass.
        let cloudBody = CityRenderer.mixed(CalmCityStyle.paper, sample.skyHorizon, 0.45)
        let veilColor = CityRenderer.mixed(dayChasmBottom, cloudBody, 0.50)
        context.fill(
            chasmPath,
            with: .linearGradient(
                Gradient(colors: [
                    veilColor.color.opacity(0.06),
                    nightified(veilColor, sample: sample, attenuation: 0.45).opacity(0.38 * (1 - 0.48 * sample.night)),
                ]),
                startPoint: nw,
                endPoint: se
            )
        )
        context.restoreGState()

        // 4. Stone landing terrace cleanly meeting the WORKS gate outside the chasm coping
        if let gate = scape.worksGate {
            let landing = CGRect(
                x: min(gate.x - 2.2, chasm.minX),
                y: gate.y - 2.0,
                width: max(3.5, (chasm.minX + 5.5) - min(gate.x - 2.2, chasm.minX)),
                height: max(1.8, chasm.minY - (gate.y - 2.0))
            )
            let landingPath = Path { p in
                p.addLines([
                    IsoProjection.project(landing.minX, landing.minY, 0.04),
                    IsoProjection.project(landing.maxX, landing.minY, 0.04),
                    IsoProjection.project(landing.maxX, landing.maxY, 0.04),
                    IsoProjection.project(landing.minX, landing.maxY, 0.04),
                ])
                p.closeSubpath()
            }
            if renderStyle == .voxel || !spriteAtlas.drawTiledTexture(
                key: "ground.plaza",
                context: &context,
                in: landingPath,
                sample: sample
            ) {
                context.fill(landingPath, with: .color(material(DistrictStyle.Civic.plazaTop)))
            } else if storm {
                context.fill(landingPath, with: .color(CityRenderer.stormWash(night: sample.night)))
            }
            context.stroke(
                landingPath,
                with: .color(material(CalmCityStyle.ink).opacity(0.24)),
                lineWidth: 0.9
            )
        }

        let copingTone = material(DistrictStyle.Civic.limestone)
        let copingInk = material(CalmCityStyle.ink).opacity(0.45)
        context.stroke(chasmPath, with: .color(copingInk), style: StrokeStyle(lineWidth: 4.8, lineJoin: .miter))
        context.stroke(chasmPath, with: .color(copingTone), style: StrokeStyle(lineWidth: 3.2, lineJoin: .miter))

        // The voxel balustrade joins the live depth queue over this coping.
        guard renderStyle == .sprites else { return }
        // Stone overlook balustrade along North (minY) and East (maxX) borders
        let postSpacing: CGFloat = 4.0
        let railTopZ: CGFloat = 0.72
        let northRailStart = IsoProjection.project(chasm.minX, chasm.minY, railTopZ)
        let northRailEnd = IsoProjection.project(chasm.maxX, chasm.minY, railTopZ)
        let eastRailEnd = IsoProjection.project(chasm.maxX, chasm.maxY, railTopZ)
        let railColor = material(DistrictStyle.Civic.trimPaper, attenuation: 0.88)
        let railShadow = material(CityRenderer.mixed(DistrictStyle.Civic.limestone, CalmCityStyle.ink, 0.25))

        for (p0, p1) in [(northRailStart, northRailEnd), (northRailEnd, eastRailEnd)] {
            stroke(
                context: &context,
                [CGPoint(x: p0.x, y: p0.y + 1.4), CGPoint(x: p1.x, y: p1.y + 1.4)],
                color: railShadow.opacity(0.85),
                width: 1.5
            )
            stroke(context: &context, [p0, p1], color: railColor, width: 1.2)
        }

        let pillarFaces = CityPalette.faceColors(base: DistrictStyle.Civic.limestone, sample: sample, nightAttenuation: 0.92)
        let pillarTop = gradeCliff(pillarFaces.top, sample: sample, storm: storm)
        let pillarRight = gradeCliff(pillarFaces.right, sample: sample, storm: storm)
        let pillarLeft = gradeCliff(pillarFaces.left, sample: sample, storm: storm)
        let stepX = max(1, Int((chasm.width / postSpacing).rounded()))
        for i in 0...stepX {
            let px = chasm.minX + chasm.width * CGFloat(i) / CGFloat(stepX)
            box(
                context: &context,
                x: px - 0.22,
                y: chasm.minY - 0.22,
                w: 0.44,
                d: 0.44,
                h: band == .province ? 0.85 : 0.95,
                z0: 0,
                top: pillarTop,
                se: pillarRight,
                sw: pillarLeft,
                topStroke: copingInk
            )
        }
        let stepY = max(1, Int((chasm.height / postSpacing).rounded()))
        for j in 1...stepY {
            let py = chasm.minY + chasm.height * CGFloat(j) / CGFloat(stepY)
            box(
                context: &context,
                x: chasm.maxX - 0.22,
                y: py - 0.22,
                w: 0.44,
                d: 0.44,
                h: band == .province ? 0.85 : 0.95,
                z0: 0,
                top: pillarTop,
                se: pillarRight,
                sw: pillarLeft,
                topStroke: copingInk
            )
        }
    }

    private func drawWater(context: inout CityDrawingContext, sample: CityPalette.Sample, storm: Bool) {
        let recessed = renderStyle == .voxel
        if recessed {
            drawRecessedChannel(context: &context, sample: sample, storm: storm)
        } else {
            drawFlatChannel(context: &context, sample: sample)
        }
        drawWaterSurfaceDetail(context: &context, sample: sample, recessed: recessed)
    }

    // MARK: Recessed channel (voxel style)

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

    /// Projected strip between two lateral offsets of the river at height `z`.
    private func riverLateralBand(z: CGFloat, _ low: (CityScape.RiverStation) -> CGFloat,
                                  _ high: (CityScape.RiverStation) -> CGFloat) -> Path {
        let stations = CityScape.riverStations
        var path = Path()
        path.addLines(stations.map { IsoProjection.project($0.x + low($0), $0.y, z) }
            + stations.reversed().map { IsoProjection.project($0.x + high($0), $0.y, z) })
        path.closeSubpath()
        return path
    }

    /// The river runs in a channel cut below the meadow. Each stratum of the
    /// exposed far wall is the bank opening pushed down by its depth, so only
    /// a band along the far bank survives each layer: a vertical wall of
    /// turf, ochre clay and wet slate down to the water. The camera-side
    /// wall faces away and stays hidden behind the opening's clip.
    private func drawRecessedChannel(context: inout CityDrawingContext, sample: CityPalette.Sample, storm: Bool) {
        let fz = IsoProjection.fz
        let river = staticPaths.river
        let surfaceZ = CityWaterline.surfaceZ
        func tone(_ token: RGB, _ attenuation: Double = 1) -> Color {
            nightified(storm ? CityRenderer.mixed(token, Self.stormSilt, 0.3) : token, sample: sample, attenuation: attenuation)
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
                let hash = UInt(bitPattern: CityRenderer.byteHash("bank-grit-\(Int(station.s * 600))-\(index)"))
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
                let hash = UInt(bitPattern: CityRenderer.byteHash("water-glint-\(Int(station.s * 600))-\(index)"))
                let fraction = 0.12 + CGFloat(hash % 89) / 89 * 0.76
                let p = CityScape.riverPoint(station.s + CGFloat((hash >> 8) % 7) * 0.002, lateral: lateral(station, fraction))
                let point = IsoProjection.project(p.x, p.y, surfaceZ)
                glints.addRect(CGRect(x: point.x.rounded(), y: point.y.rounded(), width: 1 + CGFloat((hash >> 12) % 3), height: 0.5))
            }
        }
        context.fill(glints, with: .color(tone(Self.waterFoam, 0.75).opacity(0.32)))
        let foam = tone(Self.waterFoam, 0.7).opacity(0.85)
        context.stroke(surface, with: .color(foam), style: StrokeStyle(lineWidth: 1, lineCap: .butt, dash: [1.4, 2.6]))
        context.stroke(CityShoreline.islandLens(expand: CityShoreline.islandSandStep, z: surfaceZ), with: .color(foam),
                       style: StrokeStyle(lineWidth: 1.1, lineCap: .butt, dash: [1.2, 2.2]))
        context.restoreGState()

        // Camera-side bank: a sand and pebble bevel running from the grass
        // lip down to the water, over the shelf.
        context.saveGState()
        context.clip(to: river)
        let run = CityShoreline.bevelRun
        let bevel = riverLateralBand(z: 0, { $0.east }, { $0.east })
        var beach = Path()
        let stations = CityScape.riverStations
        beach.addLines(stations.map { IsoProjection.project($0.x + $0.east, $0.y, 0) }
            + stations.reversed().map { IsoProjection.project($0.x + $0.east - run, $0.y, surfaceZ) })
        beach.closeSubpath()
        context.fill(beach, with: .color(tone(Self.beachSand)))
        context.stroke(riverLateralBand(z: surfaceZ, { $0.east - run }, { $0.east - run }),
                       with: .color(tone(Self.beachSandWet)), lineWidth: 1.2)
        var pebbles = Path(), lightPebbles = Path()
        for station in stations {
            for index in 0..<5 {
                let hash = UInt(bitPattern: CityRenderer.byteHash("bevel-pebble-\(Int(station.s * 600))-\(index)"))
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
    private func drawRiverIslandBanks(context: inout CityDrawingContext, tone: (RGB, Double) -> Color) {
        func step(expand: CGFloat, from z0: CGFloat, to z1: CGFloat, wall: RGB, top: RGB) {
            let count = max(1, Int(((z1 - z0) * IsoProjection.fz / 0.5).rounded(.up)))
            for index in 0..<count {
                let z = z0 + (z1 - z0) * CGFloat(index) / CGFloat(count)
                context.fill(CityShoreline.islandLens(expand: expand, z: z), with: .color(tone(wall, 1)))
            }
            context.fill(CityShoreline.islandLens(expand: expand, z: z1), with: .color(tone(top, 1)))
        }
        step(expand: CityShoreline.islandSandStep, from: CityWaterline.surfaceZ, to: CityShoreline.islandSandTopZ,
             wall: Self.beachSandWet, top: Self.beachSand)
        step(expand: CityShoreline.islandSoilStep, from: CityShoreline.islandSandTopZ, to: CityShoreline.islandSoilTopZ,
             wall: Self.bankClay, top: Self.islandSoil)
        step(expand: 0, from: CityShoreline.islandSoilTopZ, to: 0, wall: Self.bankTurf, top: Self.islandTurf)
        context.fill(CityShoreline.islandLens(expand: -0.9, z: 0), with: .color(tone(Self.islandTurfLight, 1).opacity(0.55)))
    }

    // MARK: Flat channel (sprite style)

    private func drawFlatChannel(context: inout CityDrawingContext, sample: CityPalette.Sample) {
        let pixelArtActive = spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0
        // Shore band first: a widened warm stroke reads as sandy banks.
        let shore = CityRenderer.mixed(CalmCityStyle.paper, CalmCityStyle.marigold, 0.16)
        context.stroke(
            staticPaths.river,
            with: .color(nightified(shore, sample: sample)),
            style: StrokeStyle(lineWidth: 7, lineCap: pixelArtActive ? .square : .round, lineJoin: pixelArtActive ? .miter : .round)
        )
        context.fill(staticPaths.river, with: .color(nightified(CalmCityStyle.water, sample: sample)))
        // Shallow rim: a light, sand-warmed band hugging the banks inside the
        // fill, so the water ramps shore -> shallow -> open -> deep channel
        // instead of reading as one flat sticker.
        context.saveGState()
        context.clip(to: staticPaths.river)
        if pixelArtActive {
            let shelfOuter = CityRenderer.mixed(CalmCityStyle.water, CalmCityStyle.paper, 0.38)
            let shelfInner = CityRenderer.mixed(CalmCityStyle.water, CalmCityStyle.paper, 0.20)
            context.stroke(
                staticPaths.river,
                with: .color(nightified(shelfOuter, sample: sample).opacity(0.88)),
                style: StrokeStyle(lineWidth: 6.5, lineCap: .square, lineJoin: .miter)
            )
            context.stroke(
                staticPaths.river,
                with: .color(nightified(shelfInner, sample: sample).opacity(0.76)),
                style: StrokeStyle(lineWidth: 3.4, lineCap: .square, lineJoin: .miter)
            )
        } else {
            let shallow = CityRenderer.mixed(CalmCityStyle.water, CalmCityStyle.paper, 0.36)
            context.stroke(
                staticPaths.river,
                with: .color(nightified(shallow, sample: sample).opacity(0.85)),
                style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round)
            )
        }
        context.restoreGState()
        let stations = CityScape.riverStations
        guard stations.count > 2 else { return }
        func spot(_ s: CGFloat, _ lateral: CGFloat) -> CGPoint {
            let world = CityScape.riverPoint(s, lateral: lateral)
            return IsoProjection.project(world.x, world.y, 0)
        }
        // Deep channel: follows the meander down the middle and pinches
        // around the island's west shore, so the water reads as depth
        // instead of a flat sticker.
        let deep = nightified(CityRenderer.mixed(CalmCityStyle.water, CalmCityStyle.ink, 0.24), sample: sample)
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
            with: .color(nightified(CityRenderer.mixed(CalmCityStyle.water, CalmCityStyle.ink, 0.35), sample: sample)),
            lineWidth: 1.2
        )
        // Braided island: sand ring, meadow center, and a couple of trees.
        context.fill(staticPaths.riverIsland, with: .color(nightified(shore, sample: sample)))
        context.stroke(
            staticPaths.riverIsland,
            with: .color(nightified(CityRenderer.mixed(CalmCityStyle.water, CalmCityStyle.ink, 0.35), sample: sample)),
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
    }

    /// Ripples, lily pads and bank life float on the water surface: z = 0
    /// for the flat sprite river, `CityWaterline.surfaceZ` in the channel.
    private func drawWaterSurfaceDetail(context: inout CityDrawingContext, sample: CityPalette.Sample, recessed: Bool) {
        let pixelArtActive = spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0
        let waterZ: CGFloat = recessed ? CityWaterline.surfaceZ : 0
        func spot(_ s: CGFloat, _ lateral: CGFloat) -> CGPoint {
            let world = CityScape.riverPoint(s, lateral: lateral)
            return IsoProjection.project(world.x, world.y, waterZ)
        }
        func bankOffsets(_ s: CGFloat) -> (west: CGFloat, east: CGFloat) {
            (-CityScape.riverHalfWidth(s), CityScape.riverHalfWidth(s) + CityScape.riverLagoonBulge(s))
        }
        context.saveGState()
        if recessed {
            context.clip(to: staticPaths.river)
            context.clip(to: staticPaths.river.offsetBy(dx: 0, dy: CityWaterline.screenDrop))
        }
        // Static toy-water ripples / stepped pixel current streaks: pale hashed dashes, no animation cost.
        let rippleWindows: [(s0: CGFloat, s1: CGFloat, f0: CGFloat, f1: CGFloat)] = [
            (0.13, 0.30, -0.65, -0.30),
            (0.36, 0.41, -0.45, 0.45),
            (0.62, 0.67, -0.45, 0.45),
            (0.78, 0.82, -0.45, 0.45),
            (0.83, 0.89, 0.25, 0.70),
        ]
        let ripple = nightified(CityRenderer.mixed(CalmCityStyle.water, CalmCityStyle.paper, 0.55), sample: sample)
        if pixelArtActive {
            let brightFoam = nightified(CityRenderer.mixed(CalmCityStyle.water, CalmCityStyle.paper, 0.80), sample: sample)
            var midStreaks = Path()
            var foamStreaks = Path()
            for index in 0..<18 {
                let hash = UInt(bitPattern: CityRenderer.byteHash("ripple-\(index)"))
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
                let hash = UInt(bitPattern: CityRenderer.byteHash("ripple-\(index)"))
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
            let hash = UInt(bitPattern: CityRenderer.byteHash("lily-\(index)"))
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
            context.fill(Path(ellipseIn: CGRect(x: point.x - 2.6, y: point.y - 1.5, width: 5.2, height: 3)), with: .color(nightified(CalmCityStyle.leafDeep, sample: sample)))
            context.fill(Path(ellipseIn: CGRect(x: point.x - 1.6, y: point.y - 1.1, width: 3.2, height: 1.9)), with: .color(nightified(CalmCityStyle.leaf, sample: sample)))
            if hash % 3 == 0 {
                context.fill(Path(ellipseIn: CGRect(x: point.x - 0.8, y: point.y - 0.9, width: 1.6, height: 1.6)), with: .color(nightified(CalmCityStyle.blossom, sample: sample)))
            }
        }
        // Reeds and the lagoon rowboat draw in the live river pass.
        drawRiverBankLife(context: &context, sample: sample, padZ: waterZ + 0.02)
        context.restoreGState()
    }

    private func drawRiverBankLife(context: inout CityDrawingContext, sample: CityPalette.Sample, padZ: CGFloat) {
        let unit = CityRiverLife.unit
        let padColor = nightified(CityRenderer.mixed(CalmCityStyle.leaf, CalmCityStyle.water, 0.25), sample: sample, attenuation: 0.8)
        let blossomColor = nightified(CalmCityStyle.blossom, sample: sample, attenuation: 0.8)
        for station in CityRiverLife.stations {
            let hash = station.hash
            switch hash % 6 {
            case 0, 1, 2:
                // Lily cluster: 2-4 small pads scattered around the station.
                let count = 2 + Int((hash >> 6) % 3)
                let baseLateral = CityRiverLife.openLateral(s: station.s, hash: hash)
                for pad in 0..<count {
                    let padHash = UInt(bitPattern: CityRenderer.byteHash("river-life-\(station.index)-pad-\(pad)"))
                    let lateral = baseLateral + (CGFloat((padHash >> 4) % 61) / 61 - 0.5) * 1.6
                    let along = (CGFloat((padHash >> 10) % 61) / 61 - 0.5) * 1.8
                    let width = (0.3 + CGFloat((padHash >> 16) % 41) / 41 * 0.2) * unit
                    let world = CityScape.riverPoint(station.s, lateral: lateral)
                    let y = world.y + along
                    guard !CityRiverLife.isNearBridge(x: world.x, y: y) else { continue }
                    let point = IsoProjection.project(world.x, y, padZ)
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
            default:
                break
            }
        }
        drawRiverDock(context: &context, sample: sample)
    }

    /// The ferry and the retained shoreline use the same mooring geometry.
    private func drawRiverDock(context: inout CityDrawingContext, sample: CityPalette.Sample) {
        // The voxel landing stands in the live scene (`enqueueVoxelWaterfront`).
        guard renderStyle != .voxel else { return }
        let dock = CityVehicleSystem.ferryDock
        let side = dock.side
        // The sprite jetty reaches 2.3 units from its anchor to the ferry, so
        // it stands that far from the mooring; a plank walk links it to the bank.
        let anchor = CGPoint(x: dock.mooring.x + side * 2.3, y: dock.mooring.y)
        let walkStart = min(anchor.x, dock.anchor.x), walkLength = abs(dock.anchor.x - anchor.x)
        for post in [0.2, walkLength - 0.3] where walkLength > 0.5 {
            box(context: &context, x: walkStart + post, y: anchor.y - 0.3, w: 0.1, d: 0.6, h: 0.13, z0: 0,
                top: nightColor(120, 90, 56, sample: sample, attenuation: 0.8),
                se: nightColor(96, 72, 45, sample: sample, attenuation: 0.8),
                sw: nightColor(80, 60, 38, sample: sample, attenuation: 0.8))
        }
        box(context: &context, x: walkStart, y: anchor.y - 0.35, w: walkLength, d: 0.7, h: 0.12, z0: 0.13,
            top: nightColor(150, 112, 70, sample: sample, attenuation: 0.8),
            se: nightColor(120, 90, 56, sample: sample, attenuation: 0.8),
            sw: nightColor(100, 75, 47, sample: sample, attenuation: 0.8))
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

    private func drawHills(context: inout CityDrawingContext, sample: CityPalette.Sample, visibleRect: CGRect, chasm: CGRect?) {
        // Voxel knolls stand in the live overlay (`enqueueVoxelTerrain`).
        if renderStyle == .voxel || spriteAtlas.hasSprite(key: "ground.meadow") { return }
        let sunward = CityRenderer.mixed(CalmCityStyle.ground, CalmCityStyle.paper, 0.07)
        let middle = CityRenderer.mixed(CalmCityStyle.ground, CalmCityStyle.spruce, 0.08)
        let shaded = CityRenderer.mixed(CalmCityStyle.ground, CalmCityStyle.ink, 0.035)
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

    private func drawMountains(context: inout CityDrawingContext, sample: CityPalette.Sample, visibleRect: CGRect) {
        // Voxel massifs stand in the live overlay (`enqueueVoxelTerrain`).
        guard renderStyle == .sprites else { return }
        // Distant ranges are indigo, the far-blue of a landscape print.
        let range = CityRenderer.mixed(CalmCityStyle.tile, CalmCityStyle.water, 0.4)
        let leftColor = CityRenderer.mixed(range, CalmCityStyle.ink, 0.12)
        let rightColor = CityRenderer.mixed(range, CalmCityStyle.paper, 0.40)
        let leftSnow = CityRenderer.mixed(CalmCityStyle.paper, CalmCityStyle.tile, 0.12)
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
        let horizon = CityRenderer.mixed(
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
            // Rock sprites overhang the massif geometry; cull on their full
            // extent so no band or tile edge clips a peak.
            guard visibleRect.insetBy(dx: -8, dy: -8).intersects(CityBaseLayerPolicy.mountainPaintBounds(mountain)) else {
                continue
            }

            if !rockPool.isEmpty {
                let mHash = UInt(bitPattern: CityRenderer.byteHash("mountain-\(mountain.x)-\(mountain.y)"))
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
                    CityRenderer.mixed(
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
                let leftTop = nightified(CityRenderer.mixed(leftColor, horizon, haze), sample: sample)
                let leftBottom = nightified(
                    CityRenderer.mixed(CityRenderer.mixed(leftColor, CalmCityStyle.ink, 0.30), horizon, haze),
                    sample: sample
                )
                let rightTop = nightified(CityRenderer.mixed(rightColor, horizon, haze), sample: sample)
                let rightBottom = nightified(
                    CityRenderer.mixed(CityRenderer.mixed(rightColor, CalmCityStyle.ink, 0.16), horizon, haze),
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
                    with: .color(nightified(CityRenderer.mixed(leftSnow, horizon, haze * 0.6), sample: sample, attenuation: 0.72))
                )
                context.fill(
                    rightCap,
                    with: .color(nightified(CityRenderer.mixed(rightSnow, horizon, haze * 0.6), sample: sample, attenuation: 0.72))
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
        context: inout CityDrawingContext,
        visibleRect: CGRect,
        band: ZoomBand,
        sample: CityPalette.Sample,
        chasm: CGRect?
    ) {
        // Manhole dots in the lane beside each street's midpoint: the
        // smallest street-furniture mark, only worth its ink at street zoom.
        if band == .street {
            let manholeInk = nightified(CalmCityStyle.ink, sample: sample).opacity(0.22)
            for segment in scape.roadNetwork.segments where segment.marking == .street {
                if chasm != nil && segment.layer == .civic { continue }
                let length = hypot(segment.b.x - segment.a.x, segment.b.y - segment.a.y)
                guard length > 4 else { continue }
                let lane = segment.half * 0.5
                let mid = IsoProjection.project(
                    (segment.a.x + segment.b.x) / 2 - (segment.b.y - segment.a.y) / length * lane,
                    (segment.a.y + segment.b.y) / 2 + (segment.b.x - segment.a.x) / length * lane
                )
                guard visibleRect.contains(mid) else { continue }
                context.fill(
                    Path(ellipseIn: CGRect(x: mid.x - 1.1, y: mid.y - 0.55, width: 2.2, height: 1.1)),
                    with: .color(manholeInk)
                )
            }
        }
    }

    private func box(context: inout CityDrawingContext, x: CGFloat, y: CGFloat, w: CGFloat, d: CGFloat, h: CGFloat, z0: CGFloat = 0, top: Color, se: Color, sw: Color, topStroke: Color? = nil) {
        let a = IsoProjection.project(x, y, h), b = IsoProjection.project(x + w, y, h), c = IsoProjection.project(x + w, y + d, h), e = IsoProjection.project(x, y + d, h)
        let b0 = IsoProjection.project(x + w, y, z0), c0 = IsoProjection.project(x + w, y + d, z0), e0 = IsoProjection.project(x, y + d, z0)
        fill(context: &context, [a, b, c, e], color: top); fill(context: &context, [b, b0, c0, c], color: se); fill(context: &context, [e, c, c0, e0], color: sw)
        if let topStroke { stroke(context: &context, [a, b, c, e, a], color: topStroke, width: 0.6) }
    }

    func fill(context: inout CityDrawingContext, _ points: [CGPoint], color: Color) { var path = Path(); path.addLines(points); path.closeSubpath(); context.fill(path, with: .color(color)) }
    func stroke(context: inout CityDrawingContext, _ points: [CGPoint], color: Color, width: CGFloat) { var path = Path(); path.addLines(points); context.stroke(path, with: .color(color), lineWidth: width) }

}

/// Uniform-grid index over footprint rects for "does anything block this
/// rect" queries. Rects beyond `bounds` clamp into the edge cells, so a
/// query matches exactly the footprints a linear scan would.
private struct FootprintGrid {
    private let origin: CGPoint
    private let cell: CGFloat
    private let columns: Int
    private let rows: Int
    private var buckets: [[CGRect]]

    init(rects: [CGRect], bounds: CGRect, cell: CGFloat) {
        origin = bounds.origin
        self.cell = cell
        columns = max(1, Int(ceil(bounds.width / cell)))
        rows = max(1, Int(ceil(bounds.height / cell)))
        buckets = Array(repeating: [], count: columns * rows)
        for rect in rects {
            let span = cells(covering: rect)
            for row in span.rows {
                for column in span.columns {
                    buckets[row * columns + column].append(rect)
                }
            }
        }
    }

    func intersectsAny(_ rect: CGRect) -> Bool {
        let span = cells(covering: rect)
        for row in span.rows {
            for column in span.columns where buckets[row * columns + column].contains(where: { $0.intersects(rect) }) {
                return true
            }
        }
        return false
    }

    private func cells(covering rect: CGRect) -> (columns: ClosedRange<Int>, rows: ClosedRange<Int>) {
        func index(_ value: CGFloat, _ start: CGFloat, _ count: Int) -> Int {
            min(count - 1, max(0, Int(floor((value - start) / cell))))
        }
        return (
            index(rect.minX, origin.x, columns)...index(rect.maxX, origin.x, columns),
            index(rect.minY, origin.y, rows)...index(rect.maxY, origin.y, rows)
        )
    }
}
