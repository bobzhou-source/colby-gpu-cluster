import SwiftUI

/// Voxel plaza furniture (fountains, vendor carts, café candles) and the
/// warm lights they register with the pixel-lighting field at night.
extension CityRenderer {
    /// Café candles and fountain rim lamps light up from this `night` level.
    static let cafeCandleNight = 0.35
    static let fountainGlowNight = 0.3
    static let fountainShadowKey = "prop.fountain.voxel.0"

    static func fountainFrame(date: Date, speed: Double, phase: Double, reduceMotion: Bool) -> Int {
        guard !reduceMotion else { return 0 }
        let tick = (date.timeIntervalSinceReferenceDate * 3 * speed + phase * 4).rounded(.down)
        return Int(CityWorldDirector.positiveRemainder(tick, Double(CityVoxelProps.fountainFrames)))
    }

    /// Carts alternate between facing along x and along y, plaza by plaza.
    static func cartAngle(plazaIndex: Int) -> Int { plazaIndex.isMultiple(of: 2) ? 0 : 4 }

    func drawVoxelFountain(context: inout GraphicsContext, at foot: CGPoint, surfaceZ: CGFloat, frame: Int,
                           sample: CityPalette.Sample, pressure: Int = 2) {
        let lit = shadowLighting == nil && sample.night >= Self.fountainGlowNight
        let key = frame == 0 && !lit && pressure == 2 ? Self.fountainShadowKey
            : "prop.fountain.voxel.\(frame).\(pressure)\(lit ? ".lit" : "")"
        drawVoxel(context: &context, key: key, at: foot, surfaceZ: surfaceZ) {
            CityVoxelProps.fountain(frame: frame, glow: lit ? 235 : 0, pressure: pressure)
        }
    }

    func drawVoxelCart(context: inout GraphicsContext, at foot: CGPoint, angle: Int, surfaceZ: CGFloat, frame: Int,
                       sample: CityPalette.Sample, bounce: Int = 0) {
        let lit = shadowLighting == nil && sample.night >= Self.cafeCandleNight
        drawVoxel(context: &context, key: "prop.cart.voxel.\(frame).\(bounce)\(lit ? ".lit" : "")", at: foot, angle: angle,
                  surfaceZ: surfaceZ) {
            CityVoxelProps.vendorCart(frame: frame, lantern: lit ? 240 : 0, bounce: bounce)
        }
    }

    /// Fountain basins, cart lanterns, café candles and the bridge lamps.
    func gatherLeisureLights(into field: CityVoxelFrame, visible: CGRect) {
        let night = field.sample.night
        for (index, plaza) in scape.plazas.enumerated() {
            let baseZ = scape.groundZ(x: plaza.x, y: plaza.y)
            if visible.contains(IsoProjection.project(plaza.x, plaza.y, baseZ)) {
                field.emit(SIMD3(Float(plaza.x), Float(plaza.y), Float(baseZ + CityVoxelProps.fountainLightHeight)),
                           CityVoxelProps.fountainLightColor, 4.2, 1.35)
            }
            guard night >= Self.cafeCandleNight,
                  visible.contains(IsoProjection.project(plaza.cart.x, plaza.cart.y, baseZ)) else { continue }
            // The lantern hangs under the awning's front edge, 12.5 texels off the axle.
            let facing = Double(Self.cartAngle(plazaIndex: index)) * .pi / 8
            let reach = CityScale.world(12) + CityScale.world(1) / 2
            let lx = plaza.cart.x - CGFloat(sin(facing)) * reach
            let ly = plaza.cart.y + CGFloat(cos(facing)) * reach
            field.emit(SIMD3(Float(lx), Float(ly), Float(baseZ + CityVoxelProps.cartLanternHeight)),
                       0xFFB860, 3.4, 1.25)
        }
        if night >= Self.cafeCandleNight {
            for plot in scape.plots where (plot.mode == .lit || plot.mode == .half) && ruinTier(for: plot)?.dark != true {
                for shop in plot.shops where shop.kind == .cafe {
                    let table = CityPlacementResolver.cafeSeating(for: shop).table
                    guard !ruinClearsLeisure(at: table) else { continue }
                    let baseZ = scape.groundZ(x: table.x, y: table.y)
                    guard visible.contains(IsoProjection.project(table.x, table.y, baseZ)) else { continue }
                    field.emit(SIMD3(Float(table.x), Float(table.y + CityScale.world(2)),
                                     Float(baseZ + CityScale.Prop.bistroTable.height - CityScale.world(1) / 2)),
                               0xFFB45E, 2.6, 1.05)
                }
            }
        }
        for socket in CityBridge.lampSockets
        where visible.contains(IsoProjection.project(CGFloat(socket.x), CGFloat(socket.y), CGFloat(socket.z))) {
            field.emit(socket, CityBridge.lampLightColor, Float(CityBridge.lampLightRadius),
                       Float(CityBridge.lampLightPower))
        }
        gatherWaterfrontLights(into: field, visible: visible)
    }

    // MARK: Voxel stone bridge

    /// Screen silhouette of the bridge masonry: both parapets, the deck and
    /// the near face down to the water. The ferry is hidden inside it while
    /// it passes behind or under the span.
    static let bridgeHull: Path = {
        let deck = CityBridge.deck
        let x0 = deck.minX - CityBridge.parapetDepth, x1 = CityBridge.faceX + 5 / CityBridge.modelTexelsPerWorldUnit
        let y0 = deck.minY, y1 = deck.maxY
        let z0 = CityWaterline.surfaceZ, z1 = CityBridge.deckZ + CityBridge.parapetHeight
        var path = Path()
        path.addLines([
            IsoProjection.project(x0, y0, z1), IsoProjection.project(x1, y0, z1), IsoProjection.project(x1, y0, z0),
            IsoProjection.project(x1, y1, z0), IsoProjection.project(x0, y1, z0), IsoProjection.project(x0, y1, z1),
        ])
        path.closeSubpath()
        return path
    }()

    /// The bridge lamps as fixed model-texel lights around a bridge model
    /// pivot, so passing headlights never re-rasterize the long stamps.
    private static func bridgeLampLights(pivot: SIMD3<Float>) -> [CityPixelLight] {
        let t = Float(CityBridge.modelTexelsPerWorldUnit)
        return CityBridge.lampSockets.map { socket in
            CityPixelLight(position: (socket - pivot) * t, color: CityBridge.lampLightColor,
                           radius: Float(CityBridge.lampLightRadius) * t, intensity: Float(CityBridge.lampLightPower))
        }
    }

    /// Two shallow granite wedges, divided into alternating pavers. The
    /// short lip joins the deck exactly and the opposite edge is road grade.
    private static let bridgeThresholds: (light: Path, dark: Path, riser: Path) = {
        var light = Path(), dark = Path(), riser = Path()
        let z = CityBridge.deckZ
        for (index, ramp) in CityBridge.approachRamps.enumerated() {
            let (roadY, deckY) = index == 0 ? (ramp.minY, ramp.maxY) : (ramp.maxY, ramp.minY)
            let blockCount = max(1, Int((ramp.width / 0.65).rounded()))
            let blockWidth = ramp.width / CGFloat(blockCount)
            for i in 0..<blockCount {
                let x0 = ramp.minX + CGFloat(i) * blockWidth
                let x1 = x0 + blockWidth
                let points = [IsoProjection.project(x0, roadY), IsoProjection.project(x1, roadY),
                              IsoProjection.project(x1, deckY, z), IsoProjection.project(x0, deckY, z)]
                if (i + index).isMultiple(of: 2) {
                    light.addLines(points)
                    light.closeSubpath()
                } else {
                    dark.addLines(points)
                    dark.closeSubpath()
                }
            }
            riser.addLines([IsoProjection.project(ramp.maxX, roadY), IsoProjection.project(ramp.maxX, deckY),
                            IsoProjection.project(ramp.maxX, deckY, z)])
            riser.closeSubpath()
        }
        return (light, dark, riser)
    }()

    private static let bridgeSpanTop: Path = {
        let footprint = CityBridge.deck.insetBy(dx: -CityBridge.parapetDepth, dy: 0)
        var top = Path()
        top.addLines(CitySceneStaticPaths.projectedCorners(footprint, z: CityBridge.deckZ))
        top.closeSubpath()
        return top
    }()

    /// Cobbled deck, near spandrel face and arches. Painted on the ground
    /// layer: the deck top within the paved deck (plus parapet footings),
    /// the face only where it hangs over the river. Like the roads, the deck
    /// takes its lamp light from the ground pools drawn over it, so the
    /// stamp itself is unlit and never re-rasterizes for passing headlights.
    func drawVoxelBridgeSpan(context: inout GraphicsContext, visibleRect: CGRect) {
        guard let voxelFrame, visibleRect.insetBy(dx: -16, dy: -16).intersects(Self.bridgeHull.boundingRect) else { return }
        let deck = CityBridge.deck
        let deckZ = CityBridge.deckZ
        let origin = IsoProjection.project(deck.midX, deck.midY, deckZ)
        let opening = staticPaths.river
        var water = context
        water.clip(to: opening)
        water.clip(to: opening.offsetBy(dx: 0, dy: CityWaterline.screenDrop))
        drawVoxelShadow(context: &water, key: "prop.bridge.span",
                        at: IsoProjection.project(deck.midX, deck.midY, CityWaterline.surfaceZ),
                        scale: CityBridge.modelScale, build: CityVoxelProps.bridgeSpan)

        func granite(_ color: RGB) -> Color {
            let stone = voxelFrame.storm ? Self.mixed(color, CalmCityStyle.ink, 0.32) : color
            return nightified(stone, sample: voxelFrame.sample)
        }
        let thresholds = Self.bridgeThresholds
        context.fill(thresholds.riser, with: .color(granite(RGB(r: 115, g: 106, b: 96))))
        context.fill(thresholds.light, with: .color(granite(RGB(r: 174, g: 165, b: 151))))
        context.fill(thresholds.dark, with: .color(granite(RGB(r: 151, g: 144, b: 135))))

        let top = Self.bridgeSpanTop
        for pass in 0..<2 {
            var ctx = context
            if pass == 0 {
                ctx.clip(to: top)
            } else {
                ctx.clip(to: opening)
                ctx.clip(to: top, options: .inverse)
            }
            drawVoxel(context: &ctx, key: "prop.bridge.span", at: origin, surfaceZ: deckZ, scale: CityBridge.modelScale,
                      nearbyLights: false, build: CityVoxelProps.bridgeSpan)
        }
    }

    /// Parapets and the twin lamps over the pier, depth-sorted with the
    /// traffic on the deck and the ferry below.
    func enqueueVoxelBridge(queue: inout CityLiveQueue, visibleRect: CGRect, lighting: CityLighting.Sample) {
        guard let voxelFrame else { return }
        let deck = CityBridge.deck
        let pd = CityBridge.parapetDepth, deckZ = CityBridge.deckZ
        let capZ = deckZ + CityBridge.parapetHeight
        let caster = shadowPainter(lighting)
        let emissionStep = min(8, Int((voxelFrame.localIntensity * 8).rounded()))
        let lampKey = "prop.lantern.\(emissionStep)"
        let lamp = CityScale.Prop.streetLamp
        for (index, cx) in [deck.minX - pd / 2, CityBridge.faceX - pd / 2].enumerated() {
            let box = CityWorldBox(minX: cx - pd / 2, maxX: cx + pd / 2, minY: deck.minY, maxY: deck.maxY,
                                   minZ: deckZ, maxZ: capZ)
            let bounds = box.projectedBounds.insetBy(dx: -2, dy: -2)
            if visibleRect.intersects(bounds) {
                let foot = IsoProjection.project(cx, deck.midY, deckZ)
                let lights = Self.bridgeLampLights(pivot: SIMD3(Float(cx), Float(deck.midY), Float(deckZ)))
                queue.shadows.add { ctx in
                    caster.drawVoxel(context: &ctx, key: "prop.bridge.parapet", at: foot, surfaceZ: deckZ,
                                     scale: CityBridge.modelScale, build: CityVoxelProps.bridgeParapet)
                }
                queue.enqueue(CitySceneEntity(
                    id: "bridge-parapet-\(index)", layer: .world, anchor: CityWorldAnchor(x: cx, y: deck.midY, z: deckZ),
                    sortKey: box.centroidKey, box: box, screenBounds: bounds, projectedVisualBounds: bounds
                )) { [self] ctx in
                    drawVoxel(context: &ctx, key: "prop.bridge.parapet", at: foot, surfaceZ: deckZ,
                              scale: CityBridge.modelScale, extraLights: lights, nearbyLights: false,
                              build: CityVoxelProps.bridgeParapet)
                }
            }
            let socket = CityBridge.lampSockets[index]
            let lx = CGFloat(socket.x), ly = CGFloat(socket.y)
            let lampBox = CityWorldBox.around(x: lx, y: ly, radius: lamp.width / 2, z0: capZ, z1: capZ + lamp.height)
            let lampBounds = lampBox.projectedBounds.insetBy(dx: -2, dy: -2)
            guard visibleRect.intersects(lampBounds) else { continue }
            let lampFoot = IsoProjection.project(lx, ly, capZ)
            queue.shadows.add { ctx in
                caster.drawVoxel(context: &ctx, key: lampKey, at: lampFoot, surfaceZ: capZ) {
                    CityVoxelProps.lantern(emission: UInt8(emissionStep * 30))
                }
            }
            queue.enqueue(CitySceneEntity(
                id: "bridge-lamp-\(index)", layer: .world, anchor: CityWorldAnchor(x: lx, y: ly, z: capZ),
                sortKey: lampBox.centroidKey, box: lampBox, screenBounds: lampBounds, projectedVisualBounds: lampBounds
            )) { [self] ctx in
                drawVoxel(context: &ctx, key: lampKey, at: lampFoot, surfaceZ: capZ) {
                    CityVoxelProps.lantern(emission: UInt8(emissionStep * 30))
                }
            }
        }
    }
}
