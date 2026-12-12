import SwiftUI

/// Off-main ground painter. Holds immutable scene inputs and draws the z == 0
/// plate into a `CityDrawingContext` (SwiftUI adapter or background CGContext).
struct CityGroundPlatePainter: @unchecked Sendable {
    let scape: CityScape
    let staticPaths: CitySceneStaticPaths
    let spriteAtlas: CitySpriteAtlas

    private func nightified(_ token: RGB, sample: CityPalette.Sample, attenuation: Double = 1) -> Color {
        CityPalette.nightify(token, night: sample.night * attenuation).color
    }

    private func nightColor(_ r: Double, _ g: Double, _ b: Double, sample: CityPalette.Sample, attenuation: Double = 1) -> Color {
        CityPalette.nightify(RGB(r: r, g: g, b: b), night: sample.night * attenuation).color
    }

    private func surfaceColor(day: RGB, night: RGB, sample: CityPalette.Sample, attenuation: Double = 1, daylightLift: Double = CityPalette.surfaceDaylightLift) -> Color {
        CityPalette.surface(day: day, night: night, sample: sample, nightAttenuation: attenuation, daylightLift: daylightLift).color
    }

    private func civicIslandFloatZ(for plot: CityPlot) -> CGFloat {
        1.9 - 0.14 * CGFloat(plot.cpuBucket ?? 0)
    }

    private func worksChasmBounds() -> CGRect? {
        let floatingCivic = scape.plots.filter { $0.isCivic && civicIslandSpriteKey(for: $0) != nil }
        guard !floatingCivic.isEmpty else { return nil }
        let civicBounds = floatingCivic.reduce(CGRect.null) { rect, plot in
            rect.union(CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d))
        }
        let safeTerrain = staticPaths.groundWorldBounds.insetBy(dx: 3.5, dy: 3.5)
        let gateMinX = scape.worksGate.map { $0.x + 2.8 } ?? (civicBounds.minX - 4.0)
        let minX = max(safeTerrain.minX, max(gateMinX, civicBounds.minX - 4.5))
        let minY = max(safeTerrain.minY, civicBounds.minY - 2.6)
        let maxX = min(safeTerrain.maxX, civicBounds.maxX + 4.5)
        let maxY = min(safeTerrain.maxY, civicBounds.maxY + 3.0)
        guard maxX > minX, maxY > minY else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private func isCivicRoadPoint(_ point: (CGFloat, CGFloat), chasm: CGRect?) -> Bool {
        guard let chasm else { return false }
        if chasm.insetBy(dx: -0.5, dy: -0.5).contains(CGPoint(x: point.0, y: point.1)) {
            return true
        }
        if let gate = scape.worksGate, point.1 >= gate.y - 1.2, point.0 >= gate.x - 1.5 {
            return true
        }
        return false
    }

    private func civicIslandSpriteKey(for plot: CityPlot) -> String? {
        CityRenderer.civicIslandSpriteKey(for: plot, spriteAtlas: spriteAtlas)
    }

    private func drawWildflowerDrifts(context: inout CityDrawingContext, sample: CityPalette.Sample, chasm: CGRect?) {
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

    private func drawDioramaBase(context: inout CityDrawingContext, sample: CityPalette.Sample) {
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
                let lip = CityRenderer.mixed(CalmCityStyle.ground, CalmCityStyle.ink, 0.22 + shade)
                let board = CityRenderer.mixed(CalmCityStyle.soilTop, CalmCityStyle.ink, shade)
                let core = CityRenderer.mixed(CalmCityStyle.soilDeep, CalmCityStyle.ink, shade)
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
            context.fill(band(a, b, soilBottom, bedrockMid), with: .color(nightified(rockTopTone, sample: sample)))
            context.fill(band(a, b, bedrockMid, bedrockLower), with: .color(nightified(rockMidTone, sample: sample)))
            context.fill(band(a, b, bedrockLower, bedrockBottom), with: .color(nightified(rockDeepTone, sample: sample)))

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
                    context.fill(band(p0, p1, topOff, botOff), with: .color(nightified(facetShade, sample: sample)))
                }
                // Warm ochre soil root/pebble notch
                if h % 4 == 1 {
                    context.fill(
                        band(p0, p1, lipBottom + 2.0, soilBottom - 1.5),
                        with: .color(nightified(CityRenderer.mixed(soilTone, CalmCityStyle.ink, 0.18), sample: sample))
                    )
                }
                // Hanging green moss tufts below the turf overhang
                if h % 5 == 2 {
                    let tuftDrop = soilBottom + 2.5 + CGFloat((h >> 9) % 3) * 1.8
                    context.fill(band(p0, p1, lipBottom, tuftDrop), with: .color(nightified(CityRenderer.mixed(CalmCityStyle.leafDeep, CalmCityStyle.ink, shade), sample: sample)))
                }
                // Stepped crisp dark rock under-lip along bottom edge
                if h % 2 == 0 {
                    context.fill(
                        band(p0, p1, bedrockBottom - 2.2, bedrockBottom + 1.2),
                        with: .color(nightified(CityRenderer.mixed(rockDeepTone, CalmCityStyle.ink, 0.32), sample: sample))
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
                let th = UInt(bitPattern: CityRenderer.byteHash("turf-tooth-\(faceIdx)-\(tooth)"))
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

    private func drawFieldParcels(
        context: inout CityDrawingContext,
        sample: CityPalette.Sample,
        band: ZoomBand,
        visibleRect: CGRect,
        chasm: CGRect?
    ) {
        let bounds = staticPaths.groundWorldBounds.insetBy(dx: 4, dy: 4)
        let blockers: Set<CityOccupancy.Tag> = [
            .road, .entryPath, .avenue, .river, .bridge, .plotCore, .building, .campground, .terrain, .tree,
        ]
        // The cadastre probes ~2k parcels; a linear occupancy scan per parcel
        // dominated the whole plate, so bin the blockers once per render.
        let blockerGrid = FootprintGrid(
            rects: staticPaths.occupancy.footprints.compactMap { blockers.contains($0.tag) ? $0.rect : nil },
            bounds: bounds,
            cell: 16
        )
        let hasPastureSprite = spriteAtlas.hasSprite(key: "ground.pasture")
        let pixelArtActive = hasPastureSprite || (spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0)
        let washes = [
            CityRenderer.mixed(CalmCityStyle.ground, CalmCityStyle.leaf, 0.42),
            CityRenderer.mixed(CalmCityStyle.ground, CalmCityStyle.paper, 0.46),
            CityRenderer.mixed(CalmCityStyle.ground, CalmCityStyle.marigold, 0.30),
            CityRenderer.mixed(CalmCityStyle.ground, CalmCityStyle.leafDeep, 0.26),
            CityRenderer.mixed(CalmCityStyle.ground, CalmCityStyle.paper, 0.22),
        ]
        let softWashes = [
            CityRenderer.mixed(CalmCityStyle.ground, CalmCityStyle.leaf, 0.22),
            CityRenderer.mixed(CalmCityStyle.ground, CalmCityStyle.leafDeep, 0.16),
            CityRenderer.mixed(CalmCityStyle.ground, CalmCityStyle.marigold, 0.14),
            CityRenderer.mixed(CalmCityStyle.ground, CalmCityStyle.paper, 0.16),
            CityRenderer.mixed(CalmCityStyle.ground, CalmCityStyle.spruce, 0.12),
        ]
        let rule = nightified(CityRenderer.mixed(CalmCityStyle.ground, CalmCityStyle.ink, 0.42), sample: sample)
        let lineOpacity = 0.55 - 0.2 * sample.night
        let balk: CGFloat = 0.9
        var y = bounds.minY
        var row = 0
        while y < bounds.maxY - 5 {
            let rowHash = UInt(bitPattern: CityRenderer.byteHash("field-row-\(row)"))
            let d = min(6 + CGFloat(rowHash % 3) * 2.5, bounds.maxY - y)
            var x = bounds.minX + CGFloat((rowHash >> 5) % 6)
            var column = 0
            while x < bounds.maxX - 6 {
                let hash = UInt(bitPattern: CityRenderer.byteHash("field-parcel-\(row)-\(column)"))
                let w = min(8 + CGFloat((hash >> 4) % 12), bounds.maxX - x)
                let rect = CGRect(x: x, y: y, width: w, height: d)
                x += w + balk
                column += 1
                // Fallow gaps keep the cadastre from tiling the whole sheet.
                // Projected diamond bounds of the parcel; off-plate parcels skip the probe.
                let projected = CGRect(
                    x: (rect.minX - rect.maxY) * IsoProjection.s + IsoProjection.ox,
                    y: (rect.minX + rect.minY) * IsoProjection.fy + IsoProjection.oy - 1,
                    width: (rect.width + rect.height) * IsoProjection.s,
                    height: (rect.width + rect.height) * IsoProjection.fy + 2
                )
                guard (hash >> 17) % 100 < 58,
                      projected.intersects(visibleRect),
                      !blockerGrid.intersectsAny(rect.insetBy(dx: -1.2, dy: -1.2)) else { continue }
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

    func drawBaseWorld(
        context: inout CityDrawingContext,
        visibleRect: CGRect,
        sample: CityPalette.Sample,
        band: ZoomBand
    ) {
        let lighting = CityLighting.sample(palette: sample)
        let chasm = worksChasmBounds()
        let pixelArtActive = spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0
        drawDioramaBase(context: &context, sample: sample)
        if !spriteAtlas.drawTiledTexture(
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
            let farGround = CityRenderer.mixed(CalmCityStyle.ground, horizonWash, 0.34)
            let nearGround = CityRenderer.mixed(CalmCityStyle.ground, CalmCityStyle.ink, 0.06)
            context.fill(
                staticPaths.ground,
                with: .linearGradient(
                    Gradient(colors: [
                        nightified(farGround, sample: sample, attenuation: 0.85),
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

        let hasBridgeSprite = spriteAtlas.hasSprite(key: "prop.bridge")
        if hasBridgeSprite || pixelArtActive {
            drawMainlandRoads(context: &context, sample: sample, chasm: chasm, cleanBridgeApproach: hasBridgeSprite)
            drawWater(context: &context, sample: sample, band: band)
            drawBridge(context: &context, sample: sample, roadFill: nightified(CalmCityStyle.road, sample: sample))
        } else {
            drawWater(context: &context, sample: sample, band: band)
            drawMainlandRoads(context: &context, sample: sample, chasm: chasm, cleanBridgeApproach: false)
            drawBridge(context: &context, sample: sample, roadFill: nightified(CalmCityStyle.road, sample: sample))
        }
        drawCityDetail(context: &context, visibleRect: visibleRect, band: band, sample: sample, chasm: chasm)
        if band != .province {
            drawStreetLampPools(
                context: &context,
                visibleRect: visibleRect,
                lighting: lighting,
                multiplier: band == .street ? 1 : 0.7,
                chasm: chasm
            )
        }
        if let chasm {
            drawWorksSkyChasm(context: &context, chasm: chasm, sample: sample, band: band)
        }
        drawWorldGroundShadows(context: &context, visibleRect: visibleRect, sample: sample, chasm: chasm)
    }

    private func visiblePlots(in visibleRect: CGRect) -> [CityPlot] {
        scape.sortedPlots.filter {
            staticPaths.renderBoundsByPlotID[$0.id, default: .null].intersects(visibleRect)
        }
    }

    private func drawWorldGroundShadows(
        context: inout CityDrawingContext,
        visibleRect: CGRect,
        sample: CityPalette.Sample,
        chasm: CGRect?
    ) {
        let forestCullRect = visibleRect.insetBy(dx: -24, dy: -24)
        for tree in staticPaths.forest + CityRenderer.riverIslandTrees {
            if let chasm, chasm.insetBy(dx: -1.5, dy: -1.5).contains(CGPoint(x: tree.x, y: tree.y)) { continue }
            guard forestCullRect.contains(IsoProjection.project(tree.x, tree.y, 0)) else { continue }
            drawTreeShadow(context: &context, tree: tree, sample: sample)
        }
        for plot in visiblePlots(in: visibleRect) where plot.isCivic && civicIslandSpriteKey(for: plot) != nil {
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
        let titan = CityRenderer.sleepingTitanGeometry(worldBounds: staticPaths.groundWorldBounds)
        if !CityRenderer.hasTitanSprite(in: spriteAtlas) && visibleRect.intersects(titan.renderBounds) {
            drawTitanContacts(context: &context, geometry: titan)
        }
    }

    private func drawMainlandRoads(
        context: inout CityDrawingContext,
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
            let mossyShoulder = nightified(CityRenderer.mixed(CalmCityStyle.leafDeep, CalmCityStyle.ground, 0.42), sample: sample)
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

    private func drawBridge(context: inout CityDrawingContext, sample: CityPalette.Sample, roadFill: Color) {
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

    private func drawWorksSkyChasm(
        context: inout CityDrawingContext,
        chasm: CGRect,
        sample: CityPalette.Sample,
        band: ZoomBand
    ) {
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
        let cliffBottom = 5.4 * fz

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

            context.fill(wallQuad(a, b, ashlarH, cliffBottom * 0.72), with: .color(nightified(rockUpper, sample: sample)))
            context.fill(wallQuad(a, b, cliffBottom * 0.72, cliffBottom), with: .color(nightified(rockLower, sample: sample)))
            context.fill(wallQuad(a, b, corniceH, ashlarH), with: .color(nightified(ashlar, sample: sample)))
            context.fill(wallQuad(a, b, 0, corniceH), with: .color(nightified(cornice, sample: sample)))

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
                        with: .color(nightified(CityRenderer.mixed(rockUpper, CalmCityStyle.ink, 0.22), sample: sample))
                    )
                }
                if bh % 4 == 1 {
                    context.fill(
                        wallQuad(p0, p1, corniceH, corniceH + 2.4),
                        with: .color(nightified(CalmCityStyle.leafDeep, sample: sample))
                    )
                }
            }
            stroke(
                context: &context,
                [CGPoint(x: a.x, y: a.y + corniceH), CGPoint(x: b.x, y: b.y + corniceH)],
                color: nightified(CalmCityStyle.ink, sample: sample).opacity(0.35),
                width: 0.7
            )
            stroke(
                context: &context,
                [CGPoint(x: a.x, y: a.y + ashlarH), CGPoint(x: b.x, y: b.y + ashlarH)],
                color: nightified(CalmCityStyle.ink, sample: sample).opacity(0.45),
                width: 0.8
            )
        }
        stroke(
            context: &context,
            [nw, CGPoint(x: nw.x, y: nw.y + cliffBottom)],
            color: nightified(CalmCityStyle.ink, sample: sample).opacity(0.55),
            width: 1.2
        )

        // 3. Layered stepped-pixel chasm mist / cloud-sea banks underneath the Sky Islands
        let mistKeys = ["chasm.mist.0", "chasm.mist.1"].filter { spriteAtlas.hasSprite(key: $0) }
        if !mistKeys.isEmpty {
            let cols = 4
            let rows = 3
            for r in 0..<rows {
                for c in 0..<cols {
                    let mh = UInt(bitPattern: CityRenderer.byteHash("chasm-mist-\(r)-\(c)"))
                    let mx = chasm.minX + chasm.width * (CGFloat(c) + 0.5 + (CGFloat(mh % 41) / 41 - 0.5) * 0.35) / CGFloat(cols)
                    let my = chasm.minY + chasm.height * (CGFloat(r) + 0.55 + (CGFloat((mh >> 6) % 41) / 41 - 0.5) * 0.30) / CGFloat(rows)
                    let key = mistKeys[Int(mh % UInt(mistKeys.count))]
                    _ = spriteAtlas.drawStaticSprite(
                        key: key,
                        context: &context,
                        at: IsoProjection.project(mx, my, -0.6),
                        sample: sample,
                        litFraction: 0.15,
                        opacity: 0.74 - 0.32 * sample.night,
                        scaleMultiplier: 1.05 + CGFloat((mh >> 12) % 5) * 0.10,
                        flipX: (mh >> 16) % 2 == 1
                    )
                }
            }
        } else {
            // Soft layered pixel cloud-sea fallback underneath the Sky Islands
            let cloudShadow = CityRenderer.mixed(sample.skyTop, CalmCityStyle.lavender, 0.45)
            let cloudBody = CityRenderer.mixed(CalmCityStyle.paper, sample.skyHorizon, 0.45)
            let cloudHighlight = CityRenderer.mixed(CalmCityStyle.paper, sample.skyHorizon, 0.15)
            let nightFade = 1.0 - 0.48 * sample.night

            let veilColor = CityRenderer.mixed(dayChasmBottom, cloudBody, 0.50)
            context.fill(
                chasmPath,
                with: .linearGradient(
                    Gradient(colors: [
                        veilColor.color.opacity(0.06),
                        nightified(veilColor, sample: sample, attenuation: 0.45).opacity(0.38 * nightFade),
                    ]),
                    startPoint: nw,
                    endPoint: se
                )
            )

            let bankRows = 3
            let bankCols = 3
            let px: CGFloat = 2.0
            func snap(_ v: CGFloat) -> CGFloat { (v / px).rounded() * px }
            for r in 0..<bankRows {
                for c in 0..<bankCols {
                    let bh = UInt(bitPattern: CityRenderer.byteHash("chasm-cloud-bank-\(r)-\(c)"))
                    let wx = chasm.minX + chasm.width * (CGFloat(c) + 0.5 + (CGFloat(bh % 47) / 47 - 0.5) * 0.46) / CGFloat(bankCols)
                    let wy = chasm.minY + chasm.height * (0.28 + 0.64 * (CGFloat(r) + 0.4 + (CGFloat((bh >> 7) % 43) / 43 - 0.5) * 0.36) / CGFloat(bankRows))
                    let origin = IsoProjection.project(wx, wy, -0.5)
                    let puffCount = 3 + Int((bh >> 11) % 3)
                    var shadowPath = Path()
                    var bodyPath = Path()
                    var hiPath = Path()
                    for p in 0..<puffCount {
                        let ph = UInt(bitPattern: CityRenderer.byteHash("chasm-puff-\(r)-\(c)-\(p)"))
                        let lobeDX = snap((CGFloat(ph % 41) / 41 - 0.5) * 64.0)
                        let lobeDY = snap((CGFloat((ph >> 6) % 29) / 29 - 0.5) * 14.0)
                        let rx = snap(18.0 + CGFloat((ph >> 12) % 5) * 5.0)
                        let ry = snap(5.0 + CGFloat((ph >> 15) % 3) * 2.0)
                        var yOff: CGFloat = -ry
                        while yOff <= ry {
                            let norm = max(-1.0, min(1.0, yOff / ry))
                            let halfW = snap(rx * sqrt(max(0.0, 1.0 - norm * norm)))
                            if halfW >= px {
                                let rowX = snap(origin.x + lobeDX) - halfW
                                let rowY = snap(origin.y + lobeDY + yOff)
                                let rowW = halfW * 2
                                bodyPath.addRect(CGRect(x: rowX, y: rowY, width: rowW, height: px))
                                if yOff >= ry * 0.25 {
                                    shadowPath.addRect(CGRect(x: rowX + px, y: rowY + px, width: rowW, height: px))
                                } else if yOff <= -ry * 0.45 {
                                    hiPath.addRect(CGRect(x: rowX + px, y: rowY, width: max(px, rowW - px * 2), height: px))
                                }
                            }
                            yOff += px
                        }
                    }
                    context.fill(shadowPath, with: .color(nightified(cloudShadow, sample: sample, attenuation: 0.48).opacity(0.32 * nightFade)))
                    context.fill(bodyPath, with: .color(nightified(cloudBody, sample: sample, attenuation: 0.42).opacity(0.42 * nightFade)))
                    context.fill(hiPath, with: .color(nightified(cloudHighlight, sample: sample, attenuation: 0.36).opacity(0.36 * nightFade)))
                }
            }
        }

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
            if !spriteAtlas.drawTiledTexture(
                key: "ground.plaza",
                context: &context,
                in: landingPath,
                sample: sample
            ) {
                context.fill(landingPath, with: .color(nightified(DistrictStyle.Civic.plazaTop, sample: sample)))
            }
            context.stroke(
                landingPath,
                with: .color(nightified(CalmCityStyle.ink, sample: sample).opacity(0.24)),
                lineWidth: 0.9
            )
        }

        let copingTone = nightified(DistrictStyle.Civic.limestone, sample: sample)
        let copingInk = nightified(CalmCityStyle.ink, sample: sample).opacity(0.45)
        context.stroke(chasmPath, with: .color(copingInk), style: StrokeStyle(lineWidth: 4.8, lineJoin: .miter))
        context.stroke(chasmPath, with: .color(copingTone), style: StrokeStyle(lineWidth: 3.2, lineJoin: .miter))

        // Stone overlook balustrade along North (minY) and East (maxX) borders
        let postSpacing: CGFloat = 4.0
        let railBaseZ: CGFloat = 0.48
        let railTopZ: CGFloat = 0.72
        let northRailStart = IsoProjection.project(chasm.minX, chasm.minY, railTopZ)
        let northRailEnd = IsoProjection.project(chasm.maxX, chasm.minY, railTopZ)
        let eastRailEnd = IsoProjection.project(chasm.maxX, chasm.maxY, railTopZ)
        let railColor = nightified(DistrictStyle.Civic.trimPaper, sample: sample, attenuation: 0.88)
        let railShadow = nightified(CityRenderer.mixed(DistrictStyle.Civic.limestone, CalmCityStyle.ink, 0.25), sample: sample)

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
                top: pillarFaces.top.color,
                se: pillarFaces.right.color,
                sw: pillarFaces.left.color,
                topStroke: copingInk
            )
            _ = railBaseZ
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
                top: pillarFaces.top.color,
                se: pillarFaces.right.color,
                sw: pillarFaces.left.color,
                topStroke: copingInk
            )
        }
    }

    private func drawWater(context: inout CityDrawingContext, sample: CityPalette.Sample, band: ZoomBand = .province) {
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
        func bankOffsets(_ s: CGFloat) -> (west: CGFloat, east: CGFloat) {
            (-CityScape.riverHalfWidth(s), CityScape.riverHalfWidth(s) + CityScape.riverLagoonBulge(s))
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
            let point = spot(s, lateral)
            context.fill(Path(ellipseIn: CGRect(x: point.x - 2.6, y: point.y - 1.5, width: 5.2, height: 3)), with: .color(nightified(CalmCityStyle.leafDeep, sample: sample)))
            context.fill(Path(ellipseIn: CGRect(x: point.x - 1.6, y: point.y - 1.1, width: 3.2, height: 1.9)), with: .color(nightified(CalmCityStyle.leaf, sample: sample)))
            if hash % 3 == 0 {
                context.fill(Path(ellipseIn: CGRect(x: point.x - 0.8, y: point.y - 0.9, width: 1.6, height: 1.6)), with: .color(nightified(CalmCityStyle.blossom, sample: sample)))
            }
        }
        // One moored rowboat rests in the lagoon.
        let boatHash = UInt(bitPattern: CityRenderer.byteHash("rowboat"))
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

    private func drawRiverBankLife(context: inout CityDrawingContext, sample: CityPalette.Sample) {
        let unit = riverLifeUnit
        let padColor = nightified(CityRenderer.mixed(CalmCityStyle.leaf, CalmCityStyle.water, 0.25), sample: sample, attenuation: 0.8)
        let blossomColor = nightified(CalmCityStyle.blossom, sample: sample, attenuation: 0.8)
        let reedColor = nightified(CalmCityStyle.spruce, sample: sample, attenuation: 0.8).opacity(0.8)
        let cattailColor = nightified(CityRenderer.mixed(CalmCityStyle.marigold, CalmCityStyle.ink, 0.3), sample: sample, attenuation: 0.8)
        // Reed tips lean 0.08 down-sun: west at sunrise, east at sunset.
        let lean = (x: 0.08 * CGFloat(sample.sunProgress * 2 - 1), y: CGFloat(0.03))
        for station in riverLifeStations() {
            guard !riverLifeNearBridge(x: station.x, y: station.y) else { continue }
            let hash = UInt(bitPattern: CityRenderer.byteHash("river-life-\(station.index)"))
            switch hash % 6 {
            case 0, 1, 2:
                // Lily cluster: 2-4 small pads scattered around the station.
                let count = 2 + Int((hash >> 6) % 3)
                let baseLateral = riverLifeOpenLateral(s: station.s, hash: hash)
                for pad in 0..<count {
                    let padHash = UInt(bitPattern: CityRenderer.byteHash("river-life-\(station.index)-pad-\(pad)"))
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
                    let stemHash = UInt(bitPattern: CityRenderer.byteHash("river-life-\(station.index)-reed-\(stem)"))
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
        context: inout CityDrawingContext,
        stations: [(index: Int, s: CGFloat, x: CGFloat, y: CGFloat)],
        sample: CityPalette.Sample
    ) {
        let eligible = stations.filter { !riverLifeNearBridge(x: $0.x, y: $0.y) }
        guard !eligible.isEmpty else { return }
        let hash = UInt(bitPattern: CityRenderer.byteHash("river-life-dock"))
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

    private func drawHills(context: inout CityDrawingContext, sample: CityPalette.Sample, visibleRect: CGRect, chasm: CGRect?) {
        if spriteAtlas.hasSprite(key: "ground.meadow") { return }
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

    /// Contact patches belong below every world-depth primitive; otherwise a
    /// nearer tree or structure can be darkened by a later titan mass.
    /// Only masses that actually rest on the ground in every pose bake a
    /// patch here — elevated joint cores would otherwise leave a shadow
    /// floating under thin air, and the posed masses paint their own
    /// patches live so nothing stale is left behind when they move.
    private func drawTitanContacts(
        context: inout CityDrawingContext,
        geometry: CityIsometricTitanGeometry
    ) {
        for solid in geometry.groundedSolids where solid.baseZ <= 0.001 {
            drawTitanContactPatch(context: &context, solid: solid, opacity: 0.08)
        }
    }

    /// One ground patch under a golem mass, at the mass's current posed
    /// footprint so a moving mass never leaves its shadow behind.
    private func drawTitanContactPatch(
        context: inout CityDrawingContext,
        solid: CityTitanSolid,
        opacity: Double
    ) {
        let points = solid.worldFootprint.map {
            CityWorldPoint3D(x: $0.x, y: $0.y, z: 0.02)
        }
        var contact = Path()
        if let first = points.first?.projected {
            contact.move(to: first)
            for point in points.dropFirst() {
                contact.addLine(to: point.projected)
            }
            contact.closeSubpath()
        }
        context.fill(contact, with: .color(Color.black.opacity(opacity)))
    }

    private func drawMountains(context: inout CityDrawingContext, sample: CityPalette.Sample, visibleRect: CGRect) {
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
        let pixelArtActive = spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0
        let asphalt = pixelArtActive
            ? surfaceColor(day: RGB(r: 126, g: 124, b: 122), night: RGB(r: 36, g: 42, b: 64), sample: sample)
            : surfaceColor(day: RGB(r: 166, g: 160, b: 152), night: RGB(r: 38, g: 44, b: 68), sample: sample)
        let curbStone = surfaceColor(day: RGB(r: 196, g: 192, b: 184), night: RGB(r: 54, g: 60, b: 86), sample: sample)
        let curbInk = nightified(CalmCityStyle.ink, sample: sample).opacity(0.28)
        let laneMarkingOpacity = band == .province ? 0.45 : 0.85
        for (street, laneMarkings) in zip(staticPaths.localStreets, staticPaths.laneMarkings) where street.bounds.intersects(visibleRect) {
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
        if pixelArtActive && band != .province {
            let fleckLight = surfaceColor(day: RGB(r: 164, g: 160, b: 154), night: RGB(r: 58, g: 66, b: 96), sample: sample).opacity(0.55)
            let fleckDark = nightified(CalmCityStyle.ink, sample: sample).opacity(0.20)
            var lightFlecks = Path()
            var darkFlecks = Path()
            for (streetIndex, street) in scape.localStreets.enumerated() where street.count > 1 {
                if chasm != nil && street.contains(where: { isCivicRoadPoint($0, chasm: chasm) }) { continue }
                for segIndex in 0..<(street.count - 1) {
                    let a = street[segIndex], b = street[segIndex + 1]
                    let len = hypot(b.0 - a.0, b.1 - a.1)
                    guard len > 1 else { continue }
                    let count = min(12, max(2, Int(len / 3.2)))
                    for i in 0..<count {
                        let fh = UInt(bitPattern: CityRenderer.byteHash("asphalt-fleck-\(streetIndex)-\(segIndex)-\(i)"))
                        let t = CGFloat(fh % 97) / 97.0
                        let lat = (CGFloat((fh >> 7) % 100) / 100.0 - 0.5) * 0.65
                        let dx = (b.0 - a.0) / len
                        let dy = (b.1 - a.1) / len
                        let wx = a.0 + (b.0 - a.0) * t - dy * lat
                        let wy = a.1 + (b.1 - a.1) * t + dx * lat
                        let p = IsoProjection.project(wx, wy, 0.05)
                        guard visibleRect.contains(p) else { continue }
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
        if band == .street {
            let manholeInk = nightified(CalmCityStyle.ink, sample: sample).opacity(0.16)
            for street in scape.localStreets where street.count > 1 {
                if chasm != nil && street.contains(where: { isCivicRoadPoint($0, chasm: chasm) }) { continue }
                for index in 0..<(street.count - 1) {
                    let a = street[index], b = street[index + 1]
                    let mid = IsoProjection.project((a.0 + b.0) / 2, (a.1 + b.1) / 2, 0.04)
                    guard visibleRect.contains(mid) else { continue }
                    context.fill(
                        Path(ellipseIn: CGRect(x: mid.x - 1.1, y: mid.y - 0.55, width: 2.2, height: 1.1)),
                        with: .color(manholeInk)
                    )
                }
            }
        }
    }

    private func fillSoftRadialEllipse(
        context: inout CityDrawingContext,
        center: CGPoint,
        radiusX: CGFloat,
        radiusY: CGFloat,
        color: Color
    ) {
        guard radiusX > 0, radiusY > 0 else { return }
        context.saveGState()
        context.concatenate(
            CGAffineTransform(translationX: center.x, y: center.y)
                .scaledBy(x: 1, y: radiusY / radiusX)
                .translatedBy(x: -center.x, y: -center.y)
        )
        context.fill(
            Path(
                ellipseIn: CGRect(
                    x: center.x - radiusX,
                    y: center.y - radiusX,
                    width: radiusX * 2,
                    height: radiusX * 2
                )
            ),
            with: .radialGradient(
                Gradient(colors: [color, .clear]),
                center: center,
                startRadius: 0,
                endRadius: radiusX
            )
        )
        context.restoreGState()
    }

    private func drawStreetLampPools(
        context: inout CityDrawingContext,
        visibleRect: CGRect,
        lighting: CityLighting.Sample,
        multiplier: Double,
        chasm: CGRect?
    ) {
        let usesPixelPools = spriteAtlas.hasSprite(key: "prop.lantern")
        let poolColor = Color(red: 1, green: 0.80, blue: 0.47)
        for lamp in scape.lamps {
            if isCivicRoadPoint(lamp, chasm: chasm) { continue }
            let ground = IsoProjection.project(lamp.0, lamp.1, 0)
            guard visibleRect.insetBy(dx: -8, dy: -8).contains(ground) else { continue }
            let poolOpacity = CityLighting.streetLampPoolOpacity(
                for: lighting,
                detailScale: multiplier
            )
            if usesPixelPools {
                let outerRX = 5.5 * multiplier
                let outerRY = 3.0 * multiplier
                context.fill(
                    Path(ellipseIn: CGRect(
                        x: ground.x - outerRX,
                        y: ground.y - outerRY,
                        width: outerRX * 2,
                        height: outerRY * 2
                    )),
                    with: .color(poolColor.opacity(poolOpacity * 0.45))
                )
                let innerRX = 2.8 * multiplier
                let innerRY = 1.5 * multiplier
                context.fill(
                    Path(ellipseIn: CGRect(
                        x: ground.x - innerRX,
                        y: ground.y - innerRY,
                        width: innerRX * 2,
                        height: innerRY * 2
                    )),
                    with: .color(poolColor.opacity(poolOpacity * 0.85))
                )
            } else {
                fillSoftRadialEllipse(
                    context: &context,
                    center: ground,
                    radiusX: 8 * multiplier,
                    radiusY: 4 * multiplier,
                    color: poolColor.opacity(poolOpacity)
                )
            }
        }
    }

    private func drawTreeShadow(context: inout CityDrawingContext, tree: Tree, sample: CityPalette.Sample, z: CGFloat = 0.02) {
        let canopySize = 0.65 + tree.size * 0.6
        let plumpness = CGFloat(CityRenderer.voxelTreeCanopyCount(x: tree.x, y: tree.y))
        let sunSkew = (0.5 - sample.sunProgress) * 2 * sample.dayAmount
        let nightShrink = 1 - 0.45 * sample.night
        let shadowLean = 0.22 * nightShrink
        let shadowCenter = IsoProjection.project(
            tree.x + shadowLean * (1 - 0.7 * sunSkew),
            tree.y + shadowLean * (1 + 0.7 * sunSkew),
            z
        )
        let shadowR = canopySize * (2.0 + plumpness * 0.35) * nightShrink
        context.fill(
            Path(ellipseIn: CGRect(x: shadowCenter.x - shadowR, y: shadowCenter.y - shadowR * 0.5, width: shadowR * 2, height: shadowR)),
            with: .color(CalmCityStyle.ink.color.opacity(0.07 + 0.12 * sample.dayAmount))
        )
    }

    private func box(context: inout CityDrawingContext, x: CGFloat, y: CGFloat, w: CGFloat, d: CGFloat, h: CGFloat, z0: CGFloat = 0, top: Color, se: Color, sw: Color, topStroke: Color? = nil) {
        let a = IsoProjection.project(x, y, h), b = IsoProjection.project(x + w, y, h), c = IsoProjection.project(x + w, y + d, h), e = IsoProjection.project(x, y + d, h)
        let b0 = IsoProjection.project(x + w, y, z0), c0 = IsoProjection.project(x + w, y + d, z0), e0 = IsoProjection.project(x, y + d, z0)
        fill(context: &context, [a, b, c, e], color: top); fill(context: &context, [b, b0, c0, c], color: se); fill(context: &context, [e, c, c0, e0], color: sw)
        if let topStroke { stroke(context: &context, [a, b, c, e, a], color: topStroke, width: 0.6) }
    }

    private func dashedPlot(context: inout CityDrawingContext, plot: CityPlot) {
        let corners = [IsoProjection.project(plot.x, plot.y, 0.8), IsoProjection.project(plot.x + plot.w, plot.y, 0.8), IsoProjection.project(plot.x + plot.w, plot.y + plot.d, 0.8), IsoProjection.project(plot.x, plot.y + plot.d, 0.8)]
        var path = Path(); path.addLines(corners + [corners[0]])
        context.stroke(path, with: .color(Color(red: 0.32, green: 0.90, blue: 0.58).opacity(0.6)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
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
