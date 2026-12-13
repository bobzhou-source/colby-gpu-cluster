import AppKit
import SwiftUI

extension CityRenderer {
    // MARK: - UFO

    func drawUFOBeam(
        context: inout GraphicsContext,
        event: CityWhimsy.UFOEvent,
        sample: CityPalette.Sample,
        detail: CityCreatureDetail
    ) {
        if voxelFrame != nil {
            drawVoxelTractorBeam(context: &context, event: event, sample: sample, detail: detail)
            return
        }

        let policy = CityCreatureRenderPolicy.ufo(detail: detail, night: sample.night)
        let center = CGPoint(x: event.x, y: event.y)
        let pixelArtActive = spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0

        func drawBeamFrustum(
            topSize: CGFloat,
            groundSize: CGFloat,
            color: Color,
            opacity: Double
        ) {
            let top = CityActorFootprints.orientedRectangle(
                center: center,
                heading: CGVector(dx: 1, dy: 0),
                length: topSize,
                width: topSize
            )
            let bottom = CityActorFootprints.orientedRectangle(
                center: center,
                heading: CGVector(dx: 1, dy: 0),
                length: groundSize,
                width: groundSize
            )
            fill(
                context: &context,
                bottom.map { point in
                    IsoProjection.project(point.x, point.y, 0.04)
                },
                color: color.opacity(opacity * 0.72)
            )
            for edge in [1, 2] {
                let next = (edge + 1) % 4
                fill(
                    context: &context,
                    [
                        IsoProjection.project(top[edge].x, top[edge].y, event.altitude - 1.45),
                        IsoProjection.project(top[next].x, top[next].y, event.altitude - 1.45),
                        IsoProjection.project(bottom[next].x, bottom[next].y, 0.04),
                        IsoProjection.project(bottom[edge].x, bottom[edge].y, 0.04),
                    ],
                    color: color.opacity(opacity)
                )
            }
        }

        if policy.drawBeam {
            let maxGroundSize = (detail == .silhouette ? 10.5 : 6.2) * (0.75 + 0.5 * event.beam)
            let beamColor = nightified(
                event.tint.pigment,
                sample: sample,
                attenuation: 0.05
            )
            let baseOpacity = detail == .silhouette
                ? 0.24
                : event.beam * (0.16 + 0.11 * sample.night)

            if pixelArtActive {
                // Crisp 3-step pixel bands descending from UFO emitter to ground pool
                let zTop = max(1.0, event.altitude - 1.45)
                let zBot: CGFloat = 0.04
                let steps: [(z0: CGFloat, z1: CGFloat, w0: CGFloat, w1: CGFloat, alphaScale: Double)] = [
                    (zTop, zTop * 0.66 + zBot * 0.34, 2.0, 2.0 + (maxGroundSize - 2.0) * 0.32, 1.05),
                    (zTop * 0.66 + zBot * 0.34, zTop * 0.32 + zBot * 0.68, 2.0 + (maxGroundSize - 2.0) * 0.38, 2.0 + (maxGroundSize - 2.0) * 0.68, 0.75),
                    (zTop * 0.32 + zBot * 0.68, zBot, 2.0 + (maxGroundSize - 2.0) * 0.72, maxGroundSize, 0.48),
                ]
                for step in steps {
                    let topRect = CityActorFootprints.orientedRectangle(center: center, heading: CGVector(dx: 1, dy: 0), length: step.w0, width: step.w0)
                    let botRect = CityActorFootprints.orientedRectangle(center: center, heading: CGVector(dx: 1, dy: 0), length: step.w1, width: step.w1)
                    let bandColor = beamColor.opacity(baseOpacity * step.alphaScale)
                    for edge in [1, 2] {
                        let next = (edge + 1) % 4
                        fill(
                            context: &context,
                            [
                                IsoProjection.project(topRect[edge].x, topRect[edge].y, step.z0),
                                IsoProjection.project(topRect[next].x, topRect[next].y, step.z0),
                                IsoProjection.project(botRect[next].x, botRect[next].y, step.z1),
                                IsoProjection.project(botRect[edge].x, botRect[edge].y, step.z1),
                            ],
                            color: bandColor
                        )
                    }
                }
                let poolOuter = CityActorFootprints.orientedRectangle(center: center, heading: CGVector(dx: 1, dy: 0), length: maxGroundSize, width: maxGroundSize)
                fill(context: &context, poolOuter.map { IsoProjection.project($0.x, $0.y, 0.04) }, color: beamColor.opacity(baseOpacity * 0.65))
                if policy.drawBeamCore {
                    let coreColor = nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.08)
                    let corePool = CityActorFootprints.orientedRectangle(center: center, heading: CGVector(dx: 1, dy: 0), length: 2.6, width: 2.6)
                    fill(context: &context, corePool.map { IsoProjection.project($0.x, $0.y, 0.05) }, color: coreColor.opacity(min(event.beam * (0.14 + 0.08 * sample.night), 0.20)))
                }
                return
            }

            drawBeamFrustum(
                topSize: 2.2,
                groundSize: maxGroundSize,
                color: beamColor,
                opacity: baseOpacity
            )
            if policy.drawBeamCore {
                drawBeamFrustum(
                    topSize: 0.9,
                    groundSize: 2.8,
                    color: nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.08),
                    opacity: min(event.beam * (0.12 + 0.08 * sample.night), 0.18)
                )
            }
        }
    }

    /// The transmitter and ground pool define two projected circular rims.
    /// Two continuous translucent cels give the cone a lit core without
    /// the horizontal gaps of the sprite-era stepped beam.
    private func drawVoxelTractorBeam(context: inout GraphicsContext, event: CityWhimsy.UFOEvent,
                                     sample: CityPalette.Sample, detail: CityCreatureDetail) {
        guard event.beam > 0 else { return }
        let receiver = IsoProjection.project(event.x, event.y, 0.04)
        let emitterZ = max(1, event.altitude + CityVoxelAerial.world(CityVoxelAerial.ufoKeel))
        let emitter = IsoProjection.project(event.x, event.y, emitterZ)
        let width = (detail == .silhouette ? 10.5 : 6.2) * (0.75 + 0.5 * event.beam)
        let flattening = IsoProjection.fy / IsoProjection.s
        let bottomRadius = width * IsoProjection.s / CGFloat(2).squareRoot()
        let topRadius = IsoProjection.s * 0.8
        let strength = Double(event.beam) * (0.34 + 0.21 * sample.night)
        let tint = event.tint.pigment.color

        func cone(top: CGFloat, bottom: CGFloat) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: emitter.x - top, y: emitter.y))
            path.addQuadCurve(to: CGPoint(x: emitter.x + top, y: emitter.y),
                              control: CGPoint(x: emitter.x, y: emitter.y - 2 * top * flattening))
            path.addLine(to: CGPoint(x: receiver.x + bottom, y: receiver.y))
            path.addQuadCurve(to: CGPoint(x: receiver.x - bottom, y: receiver.y),
                              control: CGPoint(x: receiver.x, y: receiver.y + 2 * bottom * flattening))
            path.closeSubpath()
            return path
        }

        fillSoftRadialEllipse(context: &context, center: receiver,
                              radiusX: bottomRadius, radiusY: bottomRadius * flattening,
                              color: tint.opacity(strength * 0.88))
        let top = CGPoint(x: emitter.x, y: emitter.y - topRadius * flattening)
        let bottom = CGPoint(x: receiver.x, y: receiver.y + bottomRadius * flattening)
        context.fill(cone(top: topRadius, bottom: bottomRadius), with: .linearGradient(
            Gradient(colors: [tint.opacity(strength), tint.opacity(strength * 0.46), tint.opacity(strength * 0.16)]),
            startPoint: top, endPoint: bottom
        ))
        context.fill(cone(top: topRadius * 0.48, bottom: bottomRadius * 0.47), with: .linearGradient(
            Gradient(colors: [CalmCityStyle.paper.color.opacity(strength * 0.70), tint.opacity(strength * 0.16), .clear]),
            startPoint: top, endPoint: bottom
        ))
    }

    /// Saucer built as a stack of octagonal rings that shrink away from a
    /// widest equator: the belly slopes down to a small underside plate, the
    /// upper hull slopes in to a collar, and a faceted glass canopy steps up
    /// from it. Ring scales and heights stay inside the culled dome height.
    func drawUFOHull(
        context: inout GraphicsContext,
        event: CityWhimsy.UFOEvent,
        date: Date,
        sample: CityPalette.Sample,
        detail: CityCreatureDetail,
        clay: Bool = false
    ) {
        if !clay, voxelFrame != nil {
            let phase = CityVoxelAerial.ufoFrame(at: date, reduceMotion: reduceMotion)
            let origin = IsoProjection.project(event.x, event.y, event.altitude)
            drawVoxel(context: &context, key: "ufo-voxel-hull", at: origin, surfaceZ: event.altitude,
                      scale: CityVoxelAerial.scale, nearbyLights: false, build: CityVoxelAerial.ufoHull)
            drawVoxel(context: &context, key: "ufo-voxel-beacons-\(phase)", at: origin, surfaceZ: event.altitude,
                      scale: CityVoxelAerial.scale, nearbyLights: false) {
                CityVoxelAerial.ufoBeacons(frame: phase)
            }
            let nightGlow = CityWorldPolicy.smoothstep(0.24, 0.82, sample.night)
            var tinted = context
            tinted.opacity *= 0.70 + 0.14 * nightGlow
            drawVoxel(context: &tinted, key: "ufo-voxel-canopy", at: origin, surfaceZ: event.altitude,
                      scale: CityVoxelAerial.scale, nearbyLights: false, build: CityVoxelAerial.ufoCanopy)
            if nightGlow > 0 {
                var glow = context
                glow.blendMode = .screen
                let dome = IsoProjection.project(event.x, event.y, event.altitude + CityVoxelAerial.world(65))
                fillSoftRadialEllipse(context: &glow, center: dome, radiusX: 20, radiusY: 16,
                                      color: Color(red: 0.23, green: 0.81, blue: 0.94).opacity(0.31 * nightGlow))
                let beaconZ = event.altitude + CityVoxelAerial.world(CityVoxelAerial.ufoBeaconZ)
                for (index, socket) in CityVoxelAerial.ufoSockets.enumerated() where socket.x + socket.y >= 0 {
                    let center = IsoProjection.project(event.x + CityVoxelAerial.world(socket.x),
                                                       event.y + CityVoxelAerial.world(socket.y), beaconZ)
                    let pigment = index.isMultiple(of: 2) ? CityWhimsy.UFOBeamTint.cyan : .amber
                    let pulse = Double(CityVoxelAerial.beaconPulse(index, frame: phase)) / 255
                    fillSoftRadialEllipse(context: &glow, center: center, radiusX: 2.8, radiusY: 2.2,
                                          color: pigment.pigment.color.opacity((0.18 + 0.44 * pulse) * nightGlow))
                }
            }
            return
        }

        if !clay, let ufoKey = spriteAtlas.firstAvailableKey(["landmark.ufo"]),
           spriteAtlas.drawAnySprite(
               key: ufoKey,
               context: &context,
               at: IsoProjection.project(event.x, event.y, event.altitude),
               headingRadians: reduceMotion ? 0 : date.timeIntervalSinceReferenceDate * 0.8,
               time: date.timeIntervalSinceReferenceDate,
               reduceMotion: reduceMotion,
               sample: sample,
               litFraction: max(0.3, Double(event.beam))
           ) {
            return
        }
        let policy = CityCreatureRenderPolicy.ufo(detail: detail, night: sample.night)
        let center = CGPoint(x: event.x, y: event.y)
        let diameter = CityCreatureGeometry.UFO.diameter * 0.86
        let rig = CityActorFootprints.ufo(center: center, diameter: diameter)
        let ink = nightified(CalmCityStyle.ink, sample: sample)
        let hullBase = Self.mixed(CalmCityStyle.lavender, CalmCityStyle.paper, 0.12)
        let clayPalette: (top: RGB, left: RGB, right: RGB) = (
            top: RGB(r: 232, g: 228, b: 222),
            left: RGB(r: 148, g: 142, b: 136),
            right: RGB(r: 192, g: 186, b: 178)
        )
        let hullFaces = clay ? clayPalette : CityPalette.faceColors(
            base: hullBase,
            sample: sample,
            nightAttenuation: detail == .silhouette ? 0.62 : 0.74
        )
        let deckFaces = clay ? clayPalette : CityPalette.faceColors(
            base: Self.mixed(hullBase, CalmCityStyle.paper, 0.16),
            sample: sample,
            nightAttenuation: detail == .silhouette ? 0.60 : 0.72
        )
        let undersideFaces = clay ? clayPalette : CityPalette.faceColors(
            base: Self.mixed(CalmCityStyle.lavender, CalmCityStyle.ink, 0.48),
            sample: sample,
            nightAttenuation: detail == .silhouette ? 0.72 : 0.82
        )
        let keelFaces = clay ? clayPalette : CityPalette.faceColors(
            base: Self.mixed(CalmCityStyle.lavender, CalmCityStyle.ink, 0.66),
            sample: sample,
            nightAttenuation: detail == .silhouette ? 0.76 : 0.86
        )
        let collarFaces = clay ? clayPalette : CityPalette.faceColors(
            base: Self.mixed(CalmCityStyle.lavender, CalmCityStyle.ink, 0.58),
            sample: sample,
            nightAttenuation: detail == .silhouette ? 0.74 : 0.84
        )
        let cockpitFaces = clay ? (top: RGB(r: 220, g: 216, b: 210), left: RGB(r: 162, g: 156, b: 150), right: RGB(r: 198, g: 192, b: 184)) : CityPalette.faceColors(
            base: CalmCityStyle.water,
            sample: sample,
            nightAttenuation: 0.72
        )

        /// Octagonal ring concentric with the hull, scaled about the center.
        func ring(_ scale: CGFloat) -> [CGPoint] {
            rig.lowerHull.map { point in
                CGPoint(
                    x: center.x + (point.x - center.x) * scale,
                    y: center.y + (point.y - center.y) * scale
                )
            }
        }
        func band(
            _ vertices: [CGPoint],
            _ lowerZ: CGFloat,
            _ upperZ: CGFloat,
            _ faces: (top: RGB, left: RGB, right: RGB),
            rimWidth: CGFloat = 0.35,
            opacity: Double = 1,
            top: [CGPoint]? = nil
        ) {
            let upper = top ?? vertices
            let facets = vertices.indices.map { index in
                let next = (index + 1) % vertices.count
                let edgeX = (vertices[index].x + vertices[next].x) / 2 - center.x
                let edgeY = (vertices[index].y + vertices[next].y) / 2 - center.y
                return CityProjectedFacet(
                    worldPoints: [
                        CityWorldPoint3D(x: vertices[index].x, y: vertices[index].y, z: event.altitude + lowerZ),
                        CityWorldPoint3D(x: vertices[next].x, y: vertices[next].y, z: event.altitude + lowerZ),
                        CityWorldPoint3D(x: upper[next].x, y: upper[next].y, z: event.altitude + upperZ),
                        CityWorldPoint3D(x: upper[index].x, y: upper[index].y, z: event.altitude + upperZ),
                    ],
                    panel: index, light: edgeX >= edgeY ? .right : .left
                )
            }.sorted { $0.depth < $1.depth }
            for facet in facets {
                let color = facet.light == .right ? faces.right : faces.left
                context.fill(facet.path, with: .color(color.color.opacity(opacity)))
            }
            let lid = upper.map { IsoProjection.project($0.x, $0.y, event.altitude + upperZ) }
            fill(context: &context, lid, color: faces.top.color.opacity(opacity))
            if rimWidth > 0 {
                stroke(context: &context, lid + [lid[0]], color: ink.opacity(0.24), width: rimWidth)
            }
        }

        // Belly: three rings sloping down and in from the equator.
        band(ring(0.42), -1.55, -1.18, keelFaces, rimWidth: 0.20, top: ring(0.70))
        band(ring(0.70), -1.18, -0.74, keelFaces, rimWidth: 0.26, top: ring(0.90))
        band(ring(0.90), -0.74, -0.30, undersideFaces, rimWidth: 0.34, top: rig.lowerHull)
        // Equator: the widest ring, the ledge the whole profile hangs off.
        band(rig.lowerHull, -0.30, 0.25, undersideFaces, rimWidth: 0.45)
        // Upper hull: two rings sloping in toward the canopy collar.
        band(rig.lowerHull, 0.25, 0.72, hullFaces, rimWidth: 0.42, top: ring(0.88))
        band(ring(0.88), 0.72, 1.10, deckFaces, rimWidth: 0.40, top: rig.upperHull)
        band(ring(0.46), 1.10, 1.32, collarFaces, rimWidth: 0.28)
        // True sloping glass surfaces, not nested vertical-sided blocks.
        // The collar must stay behind the dome: painting its opaque lid last
        // would flatten the entire canopy back into a cyan plate.
        let glassFaces = clay ? (
            top: RGB(r: 224, g: 220, b: 214),
            left: RGB(r: 160, g: 154, b: 148),
            right: RGB(r: 196, g: 190, b: 182)
        ) : (
            top: Self.mixed(cockpitFaces.top, CalmCityStyle.paper, 0.48 * sample.dayAmount),
            left: Self.mixed(cockpitFaces.left, CalmCityStyle.ink, 0.28),
            right: Self.mixed(cockpitFaces.right, CalmCityStyle.paper, 0.14 * sample.dayAmount)
        )
        let canopyOpacity: Double = clay ? 0.96 : (detail == .silhouette ? 0.90 : 0.82)
        band(rig.cockpit, 1.32, 1.74, glassFaces, rimWidth: 0.25, opacity: canopyOpacity, top: ring(0.25))
        band(ring(0.25), 1.74, 2.03, glassFaces, rimWidth: 0.20, opacity: canopyOpacity, top: ring(0.16))
        band(ring(0.16), 2.03, 2.22, glassFaces, rimWidth: 0.15, opacity: canopyOpacity, top: ring(0.08))
        band(ring(0.08), 2.22, 2.36, glassFaces, rimWidth: 0.10, opacity: canopyOpacity, top: ring(0.015))

        if detail != .silhouette {
            // Crew read at distance: when the actual pilot figures are too
            // small to draw, two ink pits on the canopy's sunny face stand in.
            let canopyFrontY = center.y + diameter / 2 * 0.30
            for side in policy.drawAlien ? [] : [-1.0, 1.0] {
                let eyeX = center.x + CGFloat(side) * 0.24
                fill(
                    context: &context,
                    [
                        IsoProjection.project(eyeX - 0.08, canopyFrontY + 0.02, event.altitude + 1.62),
                        IsoProjection.project(eyeX + 0.08, canopyFrontY + 0.02, event.altitude + 1.62),
                        IsoProjection.project(eyeX + 0.08, canopyFrontY + 0.02, event.altitude + 1.84),
                        IsoProjection.project(eyeX - 0.08, canopyFrontY + 0.02, event.altitude + 1.84),
                    ],
                    color: ink
                )
            }
            // One crisp glass shine along the canopy's lit shoulder.
            stroke(
                context: &context,
                [
                    IsoProjection.project(center.x - 0.46, canopyFrontY, event.altitude + 2.06),
                    IsoProjection.project(center.x + 0.46, canopyFrontY, event.altitude + 2.06),
                ],
                color: nightified(CalmCityStyle.paper, sample: sample).opacity(0.55),
                width: 0.45
            )
        }

        guard !clay, detail != .silhouette else { return }

        let lightTokens = [
            CalmCityStyle.marigold,
            CalmCityStyle.coral,
            CalmCityStyle.spruce,
        ]
        if policy.drawLights {
            // Lamps recessed just under the equator ledge, where the belly
            // slope shades them.
            let lightIndices = [0, 1, 2, 4, 5, 6]
            for (index, vertexIndex) in lightIndices.enumerated() {
                let hullPoint = rig.lowerHull[vertexIndex]
                let inset = CGPoint(
                    x: center.x + (hullPoint.x - center.x) * 0.80,
                    y: center.y + (hullPoint.y - center.y) * 0.80
                )
                drawExtrudedFootprint(
                    context: &context,
                    vertices: CityActorFootprints.orientedRectangle(
                        center: inset,
                        heading: CGVector(dx: 1, dy: 0),
                        length: 0.58,
                        width: 0.58
                    ),
                    lowerZ: event.altitude - 0.62,
                    upperZ: event.altitude - 0.18,
                    top: nightified(lightTokens[index % lightTokens.count], sample: sample),
                    right: nightified(lightTokens[index % lightTokens.count], sample: sample, attenuation: 0.18),
                    left: nightified(lightTokens[index % lightTokens.count], sample: sample, attenuation: 0.28),
                    rimWidth: 0.18
                )
            }
        }

        if policy.drawAlien {
            let animSeconds = reduceMotion ? 0.0 : date.timeIntervalSinceReferenceDate
            // Cockpit crew: two small mint pilots standing on the canopy
            // floor inside the glass; the left one waves when its arm cycle
            // swings high. Sized so their antenna tips stay under the culled
            // canopy ceiling.
            let bobA = CGFloat(sin(animSeconds * 2.1)) * 0.05
            let bobB = CGFloat(sin(animSeconds * 2.1 + 2.4)) * 0.05
            let wave = max(0, CGFloat(sin(animSeconds * 3.2)))
            drawAlienFigure(
                context: &context,
                sample: sample,
                ink: ink,
                wx: center.x - 0.46,
                wy: center.y + 0.26,
                z0: event.altitude + 1.36 + bobA,
                size: 0.86,
                wave: wave,
                rider: false,
                seconds: animSeconds
            )
            drawAlienFigure(
                context: &context,
                sample: sample,
                ink: ink,
                wx: center.x + 0.54,
                wy: center.y - 0.04,
                z0: event.altitude + 1.34 + bobB,
                size: 0.78,
                wave: 0,
                rider: false,
                seconds: animSeconds
            )
            // Beam rider: a third alien floats down the beam and back while
            // the beam is strong enough to surf.
            if event.beam > 0.42 {
                let rideRaw = (animSeconds / 7.5).truncatingRemainder(dividingBy: 1)
                let rideWrapped = rideRaw < 0 ? rideRaw + 1 : rideRaw
                let ride = CGFloat(1 - abs(2 * rideWrapped - 1))
                let riderZ = (event.altitude - 3.1) * (1 - ride) + 1.3 * ride
                drawAlienFigure(
                    context: &context,
                    sample: sample,
                    ink: ink,
                    wx: center.x + CGFloat(sin(animSeconds * 1.3)) * 0.35,
                    wy: center.y + CGFloat(cos(animSeconds * 1.1)) * 0.25,
                    z0: riderZ,
                    size: 1.5,
                    wave: 0,
                    rider: true,
                    seconds: animSeconds
                )
            }
        }

        let rawPhase = reduceMotion
            ? 0.35
            : date.timeIntervalSinceReferenceDate / 3
        let remainder = rawPhase.truncatingRemainder(dividingBy: 1)
        let phase = remainder < 0 ? remainder + 1 : remainder
        for index in 0..<policy.particleCount {
            let fraction = CGFloat(
                (phase + Double(index) * 0.5).truncatingRemainder(dividingBy: 1)
            )
            let moteCenter = CGPoint(
                x: center.x + CGFloat(index - 1) * 0.80,
                y: center.y + (fraction - 0.5) * 2.2
            )
            drawExtrudedFootprint(
                context: &context,
                vertices: CityActorFootprints.orientedRectangle(
                    center: moteCenter,
                    heading: CGVector(dx: 1, dy: 0),
                    length: 0.24,
                    width: 0.24
                ),
                lowerZ: event.altitude - 5.0 - fraction * 4.0,
                upperZ: event.altitude - 4.65 - fraction * 4.0,
                top: nightified(CalmCityStyle.paper, sample: sample).opacity(0.72),
                right: nightified(CalmCityStyle.marigold, sample: sample).opacity(0.62),
                left: nightified(CalmCityStyle.coral, sample: sample).opacity(0.54)
            )
        }
    }

    /// A lil mint alien in the voxel grammar: body, big head, ink eyes on
    /// the sunny face, and a marigold antenna bulb that glows after dark.
    /// `wave` raises one arm (0..1); `rider` adds outstretched flapping arms
    /// and kicking legs for the beam-surfing pose.
    private func drawAlienFigure(
        context: inout GraphicsContext,
        sample: CityPalette.Sample,
        ink: Color,
        wx: CGFloat,
        wy: CGFloat,
        z0: CGFloat,
        size s: CGFloat,
        wave: CGFloat,
        rider: Bool,
        seconds: Double
    ) {
        let mint = Self.mixed(CalmCityStyle.leaf, CalmCityStyle.paper, 0.42)
        let faces = CityPalette.faceColors(
            base: mint,
            sample: sample,
            nightAttenuation: 0.3
        )
        let forward = CGVector(dx: 1, dy: 0)
        func box(
            _ cx: CGFloat,
            _ cy: CGFloat,
            _ length: CGFloat,
            _ width: CGFloat,
            _ lowerZ: CGFloat,
            _ upperZ: CGFloat,
            rimWidth: CGFloat = 0.14
        ) {
            drawExtrudedFootprint(
                context: &context,
                vertices: CityActorFootprints.orientedRectangle(
                    center: CGPoint(x: cx, y: cy),
                    heading: forward,
                    length: length,
                    width: width
                ),
                lowerZ: lowerZ,
                upperZ: upperZ,
                top: faces.top.color,
                right: faces.right.color,
                left: faces.left.color,
                rimWidth: rimWidth
            )
        }

        box(wx, wy, 0.34 * s, 0.30 * s, z0, z0 + 0.42 * s) // body
        box(wx, wy, 0.42 * s, 0.38 * s, z0 + 0.40 * s, z0 + 0.82 * s) // head

        // Eyes on the +y (viewer-facing) head face.
        let face = wy + 0.19 * s + 0.01
        for side in [-1.0, 1.0] {
            let eyeX = wx + CGFloat(side) * 0.10 * s
            fill(
                context: &context,
                [
                    IsoProjection.project(eyeX - 0.045 * s, face, z0 + 0.56 * s),
                    IsoProjection.project(eyeX + 0.045 * s, face, z0 + 0.56 * s),
                    IsoProjection.project(eyeX + 0.045 * s, face, z0 + 0.68 * s),
                    IsoProjection.project(eyeX - 0.045 * s, face, z0 + 0.68 * s),
                ],
                color: ink
            )
        }

        // Antenna: dark stem, marigold bulb, soft glow at night.
        box(wx, wy, 0.05 * s, 0.05 * s, z0 + 0.82 * s, z0 + 0.97 * s, rimWidth: 0.05)
        drawExtrudedFootprint(
            context: &context,
            vertices: CityActorFootprints.orientedRectangle(
                center: CGPoint(x: wx, y: wy),
                heading: forward,
                length: 0.12 * s,
                width: 0.12 * s
            ),
            lowerZ: z0 + 0.97 * s,
            upperZ: z0 + 1.09 * s,
            top: nightified(CalmCityStyle.marigold, sample: sample, attenuation: 0.08),
            right: nightified(CalmCityStyle.marigold, sample: sample, attenuation: 0.20),
            left: nightified(CalmCityStyle.marigold, sample: sample, attenuation: 0.30),
            rimWidth: 0.05
        )
        if sample.night > 0.25 {
            let tip = IsoProjection.project(wx, wy, z0 + 1.12 * s)
            let glowRadius = 1.3 * s
            context.fill(
                Path(ellipseIn: CGRect(
                    x: tip.x - glowRadius,
                    y: tip.y - glowRadius,
                    width: glowRadius * 2,
                    height: glowRadius * 2
                )),
                with: .radialGradient(
                    Gradient(colors: [
                        Color(red: 1, green: 0.72, blue: 0.35).opacity(0.5 * sample.night),
                        .clear,
                    ]),
                    center: tip,
                    startRadius: 0,
                    endRadius: glowRadius
                )
            )
        }

        if wave > 0 {
            let lift = wave * 0.28 * s
            box(
                wx + 0.26 * s,
                wy + 0.06 * s,
                0.20 * s,
                0.09 * s,
                z0 + 0.44 * s + lift,
                z0 + 0.58 * s + lift,
                rimWidth: 0.08
            )
        }
        if rider {
            let flap = CGFloat(sin(seconds * 4.2)) * 0.06 * s
            box(wx - 0.30 * s, wy + 0.02 * s, 0.24 * s, 0.09 * s, z0 + 0.38 * s + flap, z0 + 0.50 * s + flap, rimWidth: 0.08)
            box(wx + 0.30 * s, wy + 0.02 * s, 0.24 * s, 0.09 * s, z0 + 0.38 * s - flap, z0 + 0.50 * s - flap, rimWidth: 0.08)
            let kick = CGFloat(sin(seconds * 3.4)) * 0.05 * s
            box(wx - 0.09 * s, wy - 0.01 * s + kick, 0.10 * s, 0.10 * s, z0 - 0.14 * s, z0 + 0.02 * s, rimWidth: 0.06)
            box(wx + 0.09 * s, wy - 0.01 * s - kick, 0.10 * s, 0.10 * s, z0 - 0.14 * s, z0 + 0.02 * s, rimWidth: 0.06)
        }
    }

    // MARK: - Balloon

    static func balloonGeometry(
        model: CityWhimsy.Balloon,
        bounds: CGRect
    ) -> CityIsometricBalloonGeometry {
        let flightProgress = (model.x + 10) / 180
        return CityIsometricBalloonGeometry(
            x: bounds.minX + (0.12 + 0.76 * flightProgress) * bounds.width,
            y: bounds.minY + (0.78 - 0.56 * flightProgress) * bounds.height + model.sway * 1.8,
            z: model.z + model.bob + 2.2,
            radius: 5.0
        )
    }

    func drawAerialShadow(context: inout GraphicsContext, x: CGFloat, y: CGFloat, z: CGFloat, radius: CGFloat,
                          lighting: CityLighting.Sample, visibleRect: CGRect) {
        let offset = lighting.displacement(height: z)
        let center = IsoProjection.project(x + offset.width, y + offset.height)
        guard visibleRect.insetBy(dx: -radius, dy: -radius).contains(center) else { return }
        fillSoftRadialEllipse(context: &context, center: center, radiusX: radius, radiusY: radius * 0.5,
                              color: Self.shadowInk.opacity(lighting.shadowOpacity * 0.85))
    }

    /// Warm hot-air balloon on its endless crossing. The envelope is five
    /// vertical gore panels shaded by sun azimuth — gores facing the sun
    /// (which crosses upper-right to lower-left through the day) lift toward
    /// lit paper while opposite gores sink toward ink — under a vertical
    /// gradient that keeps the silhouette round. At night every gore deepens
    /// toward ink, a warm burner glow blooms under the envelope mouth, and a
    /// soft pool of light gathers inside the basket rim. A soft ink shadow
    /// rides the terrain beneath, and the basket sways like a pendulum on
    /// four rim tension lines. Flight path, culling, and band behavior are
    /// unchanged.
    func drawHotAirBalloon(
        context: inout GraphicsContext,
        visibleRect: CGRect,
        date: Date,
        sample: CityPalette.Sample,
        lighting: CityLighting.Sample,
        band: ZoomBand,
        celebration: Double = 0,
        liveModel: CityWhimsy.Balloon? = nil,
        liveGeometry: CityIsometricBalloonGeometry? = nil,
        clayGeometry: CityIsometricBalloonGeometry? = nil
    ) {
        let clay = clayGeometry != nil
        let ink = nightified(CalmCityStyle.ink, sample: sample).opacity(0.90)
        let bounds = staticPaths.groundWorldBounds
        let balloon = liveModel ?? CityWhimsy.balloon(date: date, reduceMotion: reduceMotion, celebration: celebration)
        let geometry = clayGeometry ?? liveGeometry ?? Self.balloonGeometry(model: balloon, bounds: bounds)

        guard clay || visibleRect.insetBy(dx: -64, dy: -64).intersects(geometry.projectedBounds) else { return }

        if !clay, voxelFrame != nil {
            drawVoxelBalloon(context: &context, balloon: balloon, geometry: geometry, date: date, sample: sample)
            return
        }

        if !clay, let balloonKey = spriteAtlas.firstAvailableKey(["landmark.balloon"]) {
            let basketBottomZ = geometry.z - geometry.radius * 1.45
            if spriteAtlas.drawAnySprite(
                key: balloonKey,
                context: &context,
                at: IsoProjection.project(geometry.x, geometry.y, basketBottomZ),
                time: date.timeIntervalSinceReferenceDate,
                reduceMotion: reduceMotion,
                sample: sample,
                litFraction: max(0.25, balloon.celebration, balloon.burner)
            ) {
                drawBalloonReactions(context: &context, balloon: balloon,
                                     burner: geometry.burnerCenter.projected,
                                     basket: geometry.basketTopCenter.projected,
                                     sample: sample, date: date)
                return
            }
        }

        let basket = Self.mixed(CalmCityStyle.road, CalmCityStyle.coral, 0.1)
        let directionalBasketFaces = CityPalette.faceColors(
            base: basket,
            sample: sample,
            lighting: lighting,
            nightAttenuation: 0.70
        )
        let basketFaces = clay ? (
            top: RGB(r: 232, g: 228, b: 222),
            left: RGB(r: 148, g: 142, b: 136),
            right: RGB(r: 192, g: 186, b: 178)
        ) : (
            top: Self.mixed(basket, directionalBasketFaces.top, 0.62),
            left: Self.mixed(basket, directionalBasketFaces.left, 0.62),
            right: Self.mixed(basket, directionalBasketFaces.right, 0.62)
        )
        let closeDetail = band == .city || band == .street

        // Envelope silhouette rows run crown -> mouth. Each row is a real
        // horizontal circle on the envelope and its ends are that circle's
        // exact screen extremes, so seams and tapes can follow the inflated
        // profile instead of three straight anchor chords.
        let rows = geometry.envelopeRows
        guard let crownRow = rows.first, let mouthRow = rows.last else { return }
        /// Recovers the world circle behind a silhouette row: the ends sit at
        /// theta = 135 deg and theta = -45 deg on that circle.
        func circle(
            _ row: CityWorldSegment3D
        ) -> (cx: CGFloat, cy: CGFloat, radius: CGFloat, z: CGFloat) {
            (
                cx: (row.start.x + row.end.x) / 2,
                cy: (row.start.y + row.end.y) / 2,
                radius: max(0, (row.end.x - row.start.x) / 1.414_213_6),
                z: row.start.z
            )
        }
        /// Screen point at `theta` radians on a row circle. The camera-facing
        /// half spans -pi/4 (right extreme) to 3pi/4 (left extreme).
        func rowPoint(_ row: CityWorldSegment3D, _ theta: CGFloat) -> CGPoint {
            let ring = circle(row)
            return IsoProjection.project(
                ring.cx + ring.radius * cos(theta),
                ring.cy + ring.radius * sin(theta),
                ring.z
            )
        }
        let crownRing = circle(crownRow)
        let mouthRing = circle(mouthRow)
        let crown = IsoProjection.project(crownRing.cx, crownRing.cy, crownRing.z)
        let mouth = IsoProjection.project(mouthRing.cx, mouthRing.cy, mouthRing.z)
        let neckL = mouthRow.start.projected
        let neckR = mouthRow.end.projected

        // Sun-azimuth panel response: a gore's horizontal position against
        // the sun's side of the sky picks lit paper or ink shade; at night
        // all gores deepen uniformly toward ink.
        let tint = RGB(r: balloon.tint.red * 255, g: balloon.tint.green * 255, b: balloon.tint.blue * 255)
        let panelBase = Self.mixed(tint, CalmCityStyle.paper, 0.38)
        let sunH = 1 - sample.sunProgress
        let daylight = sample.dayAmount
        let panelCount = 8
        func panelColor(_ litFactor: Double) -> RGB {
            var dayPanel = Self.mixed(panelBase, CalmCityStyle.ink, 0.30 * (1 - litFactor))
            dayPanel = Self.mixed(dayPanel, CalmCityStyle.paper, 0.25 * litFactor)
            let nightPanel = Self.mixed(panelBase, CalmCityStyle.ink, 0.45 + 0.25 * sample.night)
            return Self.mixed(nightPanel, dayPanel, daylight)
        }
        func panelLit(_ panel: Int) -> Double {
            let across = (Double(panel) + 0.5) / Double(panelCount)
            return max(0, min(1, 1 - abs(across - sunH) * 1.8))
        }

        // Rear veil sits behind the complete envelope.
        if !clay && closeDetail {
            let cloud = geometry.cloudBackBounds
            context.fill(
                Path(ellipseIn: CGRect(
                    x: cloud.minX,
                    y: cloud.minY + cloud.height * 0.36,
                    width: cloud.width * 0.56,
                    height: cloud.height * 0.44
                )),
                with: .color(nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.35).opacity(0.14))
            )
            context.fill(
                Path(ellipseIn: CGRect(
                    x: cloud.minX + cloud.width * 0.27,
                    y: cloud.minY + cloud.height * 0.13,
                    width: cloud.width * 0.58,
                    height: cloud.height * 0.59
                )),
                with: .color(nightified(CalmCityStyle.lavender, sample: sample, attenuation: 0.28).opacity(0.10))
            )
            context.fill(
                Path(ellipseIn: CGRect(
                    x: cloud.minX + cloud.width * 0.61,
                    y: cloud.minY + cloud.height * 0.34,
                    width: cloud.width * 0.39,
                    height: cloud.height * 0.43
                )),
                with: .color(nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.38).opacity(0.11))
            )
        }

        // Envelope skin: the geometry's camera-facing quads, already sorted
        // far -> near. Panel index picks the gore's sun response; the facet's
        // own light picks how far that gore turns away from the camera.
        for facet in geometry.facets {
            let shade: Double
            switch facet.light {
            case .top:
                shade = 0
            case .right:
                shade = 0.10
            case .left:
                shade = 0.20
            }
            let fillRGB: RGB
            if clay {
                switch facet.light {
                case .top: fillRGB = RGB(r: 232, g: 228, b: 222)
                case .right: fillRGB = RGB(r: 192, g: 186, b: 178)
                case .left: fillRGB = RGB(r: 148, g: 142, b: 136)
                }
            } else {
                fillRGB = Self.mixed(panelColor(panelLit(facet.panel)), CalmCityStyle.ink, shade)
            }
            context.fill(
                facet.path,
                with: .color(fillRGB.color)
            )
        }

        // Vertical wash from the lit crown to the shaded mouth ties the
        // faceted gores into one inflated volume. The wash covers the union
        // of the painted facets, not a chord polygon, so it still fits when
        // upper back meridians project above the crown apex.
        if !clay {
            let mouthShade = panelColor(0)
            var envelopeOutline = Path()
            for facet in geometry.facets {
                envelopeOutline.addPath(facet.path)
            }
            context.fill(
                envelopeOutline,
                with: .linearGradient(
                    Gradient(colors: [
                        panelColor(1).color.opacity(0.20),
                        RGB(r: mouthShade.r * 0.9, g: mouthShade.g * 0.9, b: mouthShade.b * 0.9).color.opacity(0.26)
                    ]),
                    startPoint: crown,
                    endPoint: mouth
                )
            )
        }

        // Stitched fabric definition: ink seams run crown to mouth along the
        // panel meridians, and two load tapes ride the near half of their
        // row circles, so both curve with the envelope.
        if closeDetail {
            let stitch = nightified(CalmCityStyle.ink, sample: sample)
            for panel in 1..<panelCount {
                let theta = -CGFloat.pi / 4 + .pi * CGFloat(panel) / CGFloat(panelCount)
                stroke(
                    context: &context,
                    rows.map { rowPoint($0, theta) },
                    color: stitch.opacity(0.20),
                    width: 0.5
                )
            }
            for rowIndex in [rows.count / 3, (rows.count * 2) / 3] where rowIndex < rows.count {
                let row = rows[rowIndex]
                let arc = (0...8).map { step -> CGPoint in
                    rowPoint(row, -CGFloat.pi / 4 + .pi * CGFloat(step) / 8)
                }
                stroke(
                    context: &context,
                    arc,
                    color: stitch.opacity(0.16),
                    width: 0.6
                )
            }
        }

        if !clay && closeDetail {
            let cloud = geometry.cloudFrontBounds
            context.fill(
                Path(ellipseIn: CGRect(
                    x: cloud.minX,
                    y: cloud.minY + cloud.height * 0.34,
                    width: cloud.width * 0.62,
                    height: cloud.height * 0.47
                )),
                with: .color(nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.30).opacity(0.17))
            )
            context.fill(
                Path(ellipseIn: CGRect(
                    x: cloud.minX + cloud.width * 0.36,
                    y: cloud.minY + cloud.height * 0.10,
                    width: cloud.width * 0.64,
                    height: cloud.height * 0.64
                )),
                with: .color(nightified(CalmCityStyle.lavender, sample: sample, attenuation: 0.25).opacity(0.14))
            )
        }

        guard let basketTopFacet = geometry.basket.first(where: { $0.light == .top }) else { return }
        let topCorners = basketTopFacet.worldPoints

        // Pendulum sway: the basket and everything it carries slides
        // laterally along world x on a slow sine, frozen under reduceMotion.
        let swayPhase: CGFloat = reduceMotion ? 0 : CGFloat(sin(date.timeIntervalSinceReferenceDate * 0.7)) + balloon.sway * 1.8
        let sway = CGSize(
            width: 0.3 * swayPhase * IsoProjection.s,
            height: 0.3 * swayPhase * IsoProjection.fy
        )
        func swayed(_ point: CGPoint) -> CGPoint {
            CGPoint(x: point.x + sway.width, y: point.y + sway.height)
        }

        // Four tension lines fan from the narrow neck row down to every
        // basket top corner.
        let rigging: [(anchor: CGPoint, corner: CGPoint)] = [
            (neckL, topCorners[3].projected),
            (neckL, topCorners[0].projected),
            (neckR, topCorners[1].projected),
            (neckR, topCorners[2].projected)
        ]
        for line in rigging {
            stroke(
                context: &context,
                [line.anchor, swayed(line.corner)],
                color: nightified(CalmCityStyle.ink, sample: sample).opacity(0.55),
                width: 0.45
            )
        }

        // Cross-brace across the basket mouth stiffens the suspension
        // read: the rim reads framed, not just outlined.
        for brace in [(0, 2), (1, 3)] {
            stroke(
                context: &context,
                [
                    swayed(topCorners[brace.0].projected),
                    swayed(topCorners[brace.1].projected)
                ],
                color: nightified(CalmCityStyle.ink, sample: sample).opacity(0.35),
                width: 0.4
            )
        }

        // Burner glow: a warm radial light under the envelope mouth that
        // blooms as night falls.
        if !clay, sample.night > 0.02 {
            let glowRadius = 1.2 * IsoProjection.s
            context.fill(
                Path(ellipseIn: CGRect(
                    x: mouth.x - glowRadius,
                    y: mouth.y - glowRadius,
                    width: glowRadius * 2,
                    height: glowRadius * 2
                )),
                with: .radialGradient(
                    Gradient(colors: [
                        Color(red: 1, green: 0.62, blue: 0.25).opacity(0.35 * sample.night),
                        .clear
                    ]),
                    center: mouth,
                    startRadius: 0,
                    endRadius: glowRadius
                )
            )
        }

        let burner = swayed(geometry.burnerCenter.projected)
        let basketTop = swayed(geometry.basketTopCenter.projected)
        let localLight = lighting.localLightIntensity
        let haloOpacity = 0.04 + 0.20 * localLight
        fill(
            context: &context,
            [
                CGPoint(x: burner.x, y: burner.y - 3.0),
                CGPoint(x: burner.x + 2.15, y: burner.y),
                CGPoint(x: burner.x, y: burner.y + 2.35),
                CGPoint(x: burner.x - 2.15, y: burner.y)
            ],
            color: nightified(CalmCityStyle.marigold, sample: sample, attenuation: 0.20).opacity(haloOpacity)
        )
        let housing = CGRect(x: burner.x - 1.45, y: burner.y - 0.25, width: 2.9, height: 1.55)
        context.fill(
            Path(roundedRect: housing, cornerRadius: 0.35),
            with: .color(nightified(CalmCityStyle.ink, sample: sample).opacity(0.88))
        )
        fill(
            context: &context,
            [
                CGPoint(x: burner.x, y: burner.y - 2.05),
                CGPoint(x: burner.x + 0.92, y: burner.y - 0.28),
                CGPoint(x: burner.x, y: burner.y + 0.78),
                CGPoint(x: burner.x - 0.92, y: burner.y - 0.28)
            ],
            color: nightified(CalmCityStyle.marigold, sample: sample, attenuation: 0.15).opacity(0.32 + 0.68 * localLight)
        )
        if closeDetail {
            let phase = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
            let travel = geometry.radius * 0.42
            for index in 0..<2 {
                let offset = Double(index) * 1.7
                let rise = CGFloat((sin(phase * 1.15 + offset) + 1) * 0.5) * travel
                let start = CGPoint(
                    x: burner.x + CGFloat(sin(phase * 0.7 + offset)) * 0.55,
                    y: burner.y - 2.35 - rise
                )
                let middle = CGPoint(x: start.x + 0.52, y: start.y - 1.05)
                let end = CGPoint(x: middle.x - 0.30, y: middle.y - 0.86)
                let wispColor = index == 0
                    ? nightified(CalmCityStyle.marigold, sample: sample, attenuation: 0.30)
                    : nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.35)
                stroke(
                    context: &context,
                    [start, middle, end],
                    color: wispColor.opacity(0.14 + 0.30 * localLight),
                    width: 0.38
                )
            }
        }

        context.fill(
            basketTopFacet.path.offsetBy(dx: sway.width, dy: sway.height),
            with: .color(basketFaces.top.color)
        )
        context.fill(
            basketTopFacet.path.offsetBy(dx: sway.width, dy: sway.height),
            with: .color(nightified(CalmCityStyle.marigold, sample: sample, attenuation: 0.25).opacity(0.05 + 0.19 * localLight))
        )

        // A small pool of burner light gathers inside the basket rim.
        if !clay, sample.night > 0.02 {
            let poolRadius: CGFloat = 4.0
            context.fill(
                Path(ellipseIn: CGRect(
                    x: basketTop.x - poolRadius,
                    y: basketTop.y - poolRadius,
                    width: poolRadius * 2,
                    height: poolRadius * 2
                )),
                with: .radialGradient(
                    Gradient(colors: [
                        Color(red: 1, green: 0.62, blue: 0.25).opacity(0.25 * sample.night),
                        .clear
                    ]),
                    center: basketTop,
                    startRadius: 0,
                    endRadius: poolRadius
                )
            )
        }
        if closeDetail {
            for (index, offset) in [-1.00, 0.94].enumerated() {
                let x = basketTop.x + offset
                let body = CGRect(x: x - 0.48, y: basketTop.y - 1.55, width: 0.96, height: 2.55)
                context.fill(
                    Path(roundedRect: body, cornerRadius: 0.35),
                    with: .color(ink.opacity(0.82))
                )
                let head = CGRect(x: x - 0.58, y: basketTop.y - 2.55 - CGFloat(index) * 0.14, width: 1.16, height: 1.16)
                context.fill(
                    Path(ellipseIn: head),
                    with: .color(nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.50).opacity(0.86))
                )
            }
        }
        for facet in geometry.basket where facet.light != .top {
            let color: RGB
            switch facet.light {
            case .top:
                color = basketFaces.top
            case .left:
                color = basketFaces.left
            case .right:
                color = basketFaces.right
            }
            context.fill(
                facet.path.offsetBy(dx: sway.width, dy: sway.height),
                with: .color(color.color)
            )
            // Woven wicker: pale horizontal weave lines across each
            // visible side, interpolated between the bottom edge and the
            // top rim of the facet quad.
            if closeDetail {
                let points = facet.projectedPoints
                guard points.count >= 4 else { continue }
                let weave = nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.50).opacity(0.45)
                for fraction in [0.38, 0.72] {
                    let bottomA = points[0]
                    let bottomB = points[1]
                    let topA = points[3]
                    let topB = points[2]
                    stroke(
                        context: &context,
                        [
                            CGPoint(
                                x: bottomA.x + (topA.x - bottomA.x) * CGFloat(fraction),
                                y: bottomA.y + (topA.y - bottomA.y) * CGFloat(fraction)
                            ),
                            CGPoint(
                                x: bottomB.x + (topB.x - bottomB.x) * CGFloat(fraction),
                                y: bottomB.y + (topB.y - bottomB.y) * CGFloat(fraction)
                            ),
                        ],
                        color: weave,
                        width: 0.45
                    )
                }
            }
        }

        // Darker rim band crowning the wood basket's visible top edges.
        let rimDrop = geometry.radius * 0.05
        let rimColor = nightified(
            Self.mixed(CalmCityStyle.road, CalmCityStyle.ink, 0.45),
            sample: sample,
            attenuation: 0.7
        )
        func rimBand(_ a: CityWorldPoint3D, _ b: CityWorldPoint3D) {
            fill(
                context: &context,
                [
                    swayed(a.projected),
                    swayed(b.projected),
                    swayed(IsoProjection.project(b.x, b.y, b.z - rimDrop)),
                    swayed(IsoProjection.project(a.x, a.y, a.z - rimDrop))
                ],
                color: rimColor
            )
        }
        rimBand(topCorners[3], topCorners[2])
        rimBand(topCorners[1], topCorners[2])

        if closeDetail {
            stroke(
                context: &context,
                [
                    swayed(geometry.basketFrontBand.start.projected),
                    swayed(geometry.basketFrontBand.end.projected)
                ],
                color: nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.40).opacity(0.50),
                width: 0.76
            )
        }

        if !clay {
            drawBalloonReactions(context: &context, balloon: balloon, burner: burner,
                                 basket: basketTop, sample: sample, date: date)
        }
    }

    private func drawVoxelBalloon(context: inout GraphicsContext, balloon: CityWhimsy.Balloon,
                                  geometry: CityIsometricBalloonGeometry, date: Date, sample: CityPalette.Sample) {
        let floorZ = geometry.z - geometry.radius * 1.45
        let phase = CityVoxelAerial.balloonFrame(at: date, burner: balloon.burner, reduceMotion: reduceMotion)
        let origin = IsoProjection.project(geometry.x, geometry.y, floorZ)
        drawVoxel(context: &context, key: "balloon-voxel-\(phase)", at: origin, surfaceZ: floorZ,
                  scale: CityVoxelAerial.scale, nearbyLights: false) {
            CityVoxelAerial.balloon(frame: phase)
        }
        let glow = CityWorldPolicy.smoothstep(0.22, 0.70, sample.night) * (0.30 + 0.24 * balloon.burner)
        if glow > 0 {
            let burnerZ = floorZ + CityVoxelAerial.world(CityVoxelAerial.balloonBurnerZ)
            let burner = IsoProjection.project(geometry.x, geometry.y, burnerZ)
            fillSoftRadialEllipse(context: &context, center: burner, radiusX: 4.5, radiusY: 6.5,
                                  color: Color(red: 1, green: 0.65, blue: 0.28).opacity(glow))
        }
        drawBalloonReactions(context: &context, balloon: balloon, burner: nil,
                             basket: geometry.basketTopCenter.projected, sample: sample, date: date)
    }

    private func drawBalloonReactions(context: inout GraphicsContext, balloon: CityWhimsy.Balloon,
                                      burner: CGPoint?, basket: CGPoint, sample: CityPalette.Sample, date: Date) {
        if let progress = balloon.burnerProgress {
            if let burner {
                let flame = 5 + 13 * balloon.burner
                var fire = Path()
                fire.addLines([CGPoint(x: burner.x - 2.1, y: burner.y), CGPoint(x: burner.x + 1, y: burner.y - flame),
                               CGPoint(x: burner.x + 3.8, y: burner.y), CGPoint(x: burner.x - 2.1, y: burner.y)])
                context.fill(fire, with: .color(CalmCityStyle.marigold.color.opacity(balloon.burner * 0.9)))
            }
            let t = reduceMotion ? 0.45 : progress
            for index in 0..<9 {
                let fraction = Double(index) / 8
                let wind = balloon.wind * t * 15
                let x = basket.x + CGFloat((fraction - 0.5) * t * 46 + wind + sin(fraction * 20 + t * 15) * 3)
                let y = basket.y + CGFloat(t * t * (14 + 20 * fraction) - sin(t * .pi) * 8)
                let color = index.isMultiple(of: 2) ? CalmCityStyle.coral : CalmCityStyle.marigold
                context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 2.1, height: 1.25)),
                             with: .color(color.color.opacity(sin(t * .pi) * 0.95)))
            }
        }
        if balloon.celebration > 0.01 {
            let phase = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate * (1 + balloon.wind)
            let anchor = basket
            let trail = 24 + 13 * balloon.wind
            let sag = 8.5 - 4.5 * balloon.wind
            let amplitude = 0.8 + 2.5 * balloon.wind
            let tints = [
                CalmCityStyle.coral, CalmCityStyle.marigold, CalmCityStyle.spruce,
                CalmCityStyle.lavender, CalmCityStyle.water, CalmCityStyle.paper,
            ]
            let flags = 5
            func pennantPoint(_ index: Int) -> CGPoint {
                let t = CGFloat(index) / CGFloat(flags)
                let flutter = CGFloat(sin(phase * 2.1 + Double(index) * 0.9)) * amplitude * t
                return CGPoint(
                    x: anchor.x - t * trail,
                    y: anchor.y + 2.0 + t * sag + flutter
                )
            }
            stroke(
                context: &context,
                (0...flags).map(pennantPoint),
                color: nightified(CalmCityStyle.ink, sample: sample).opacity(0.55 * balloon.celebration),
                width: 1.1
            )
            for index in 0..<flags {
                let t = (CGFloat(index) + 0.5) / CGFloat(flags)
                let flutter = CGFloat(sin(phase * 2.1 + Double(index) * 0.9 + 0.45)) * amplitude * t
                let cx = anchor.x - t * trail
                let cy = anchor.y + 2.0 + t * sag + flutter
                fill(
                    context: &context,
                    [
                        CGPoint(x: cx - 2.2, y: cy),
                        CGPoint(x: cx + 2.2, y: cy),
                        CGPoint(x: cx, y: cy + 4.2),
                    ],
                    color: nightified(tints[index % tints.count], sample: sample).opacity(0.92 * balloon.celebration)
                )
            }
        }
    }
}
