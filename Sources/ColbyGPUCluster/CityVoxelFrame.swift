import SwiftUI
import simd

/// World-space emitters live only for the duration of the depth pass. Keep their
/// coordinates in texels, and translate to the exact sprite pivot at lookup.
@MainActor
final class CityVoxelFrame {
    let cameraScale: CGFloat
    private var resolvedStamps: [ObjectIdentifier: (CityVoxelCache.Stamp, GraphicsContext.ResolvedImage)] = [:]
    let sample: CityPalette.Sample
    let lighting: CityLighting.Sample
    let localIntensity: Double
    let mood: ClusterMood
    let policy: CityWorldPolicy
    let identity: ClusterIdentity
    let time: TimeInterval
    let flash: Bool
    /// Sample the same surfaces less densely when several native texels
    /// fall inside one display pixel. Zoom never changes the model itself.
    let rasterStride: Int

    /// A scaled-up model's texels already cover more pixels. Decimating
    /// them like unscaled masonry erases eyes, runes and wing ribs.
    func stride(for scale: CGFloat) -> Int {
        scale <= 1 ? rasterStride : max(1, Int((CGFloat(rasterStride) / scale).rounded()))
    }
    let interacting: Bool
    /// Visible runtime era and festival-light strength per plot id.
    let runtimeEras: [String: CityRuntimeEra]
    let festivalLights: [String: Double]
    let directives: CityWorldDirectives
    let construction: [String: CityWorldSimulation.DensityTransition]
    var pavilions: [CityRenderer.PavilionSlot: CityRenderer.VoxelPavilion] = [:]
    var pavilionRoofs: [CityRenderer.PavilionSlot: CityVoxelBuildings.RoofLayout] = [:]
    var storm: Bool { mood.tier == .storm }
    private static let density = Float(CityScale.groundTexelsPerWorldUnit)
    private static let cellSize = density * 8
    static let maximumReceiverExtent: Float = 4
    private var cells: [SIMD2<Int>: [CityPixelLight]] = [:]
    var hasSurfaceLights: Bool { !cells.isEmpty }
    private struct Pool {
        let light: CityPixelLight
        let bounds: CGRect
    }
    private var pools: [Pool] = []
    // Index each emitter once. A podium queries only its own rows plus
    // the largest pool radius, rather than scanning the entire city.
    private static let rowHeight: CGFloat = 32
    private var poolRows: [Int: [Int]] = [:]
    private var maxPoolRadius: CGFloat = 0

    init(sample: CityPalette.Sample, frame: CityFrameState, time: TimeInterval, flash: Double,
         cameraScale: CGFloat, interacting: Bool) {
        self.cameraScale = cameraScale
        self.interacting = interacting
        rasterStride = cameraScale < 0.8 ? 6 : cameraScale < 1.6 ? 3 : cameraScale < 3 ? 2 : 1
        self.sample = sample
        lighting = CityLighting.sample(palette: sample, storm: frame.mood.tier == .storm)
        mood = frame.mood
        policy = frame.policy
        localIntensity = CityPixelLighting.localIntensity(lighting, storm: frame.mood.tier == .storm)
        identity = frame.identity
        runtimeEras = frame.runtimeEras
        festivalLights = frame.festivalLights
        directives = frame.directives
        construction = frame.construction
        self.time = time
        self.flash = flash > 0.04
    }

    /// Keep context-bound images only for this overlay Canvas. Retain the
    /// stamps so an eviction cannot recycle an identity during the frame.
    func resolve(_ stamp: CityVoxelCache.Stamp, image: Image, in context: GraphicsContext) -> GraphicsContext.ResolvedImage {
        let key = ObjectIdentifier(stamp)
        if let hit = resolvedStamps[key] { return hit.1 }
        let image = context.resolve(image)
        resolvedStamps[key] = (stamp, image)
        return image
    }

    private func cell(_ v: Float) -> Int { Int(floor(v / Self.cellSize)) }

    func emit(_ position: SIMD3<Float>, _ color: UInt32, _ radius: Float, _ power: Float, castsPool: Bool = true) {
        add(CityPixelLight(position: position * Self.density, color: color,
                           radius: radius * Self.density, intensity: power), castsPool: castsPool)
    }

    func add(_ light: CityPixelLight, castsPool: Bool = true) {
        let p = light.position, r = light.radius
        // An unattenuated light below the surface rank cutoff cannot
        // affect any stamp; its ground pool has a separate cutoff.
        if light.intensity * Float(localIntensity) > 0.05 {
            let reach = r + Self.maximumReceiverExtent * Self.density
            for y in cell(p.y - reach)...cell(p.y + reach) {
                for x in cell(p.x - reach)...cell(p.x + reach) {
                    cells[SIMD2(x, y), default: []].append(light)
                }
            }
        }
        if castsPool && p.z < r + Self.density && Double(light.intensity) * localIntensity * 0.66 > 0.012 {
            let unit = CGFloat(Self.density)
            let bounds = CGRect(x: CGFloat(p.x - r) / unit, y: CGFloat(p.y - r) / unit,
                                width: CGFloat(2 * r) / unit, height: CGFloat(2 * r) / unit)
            let row = Int(floor(bounds.midY / Self.rowHeight))
            poolRows[row, default: []].append(pools.count)
            maxPoolRadius = max(maxPoolRadius, bounds.height / 2)
            pools.append(Pool(light: light, bounds: bounds))
        }
    }

    /// Rank lights near the footprint center, but return them relative to
    /// the exact 3D stamp pivot. Both results and radii are 1× ground texels.
    func lights(at point: CGPoint, surfaceZ: CGFloat = 0, around groundCenter: CGPoint? = nil,
                extent: Float = 1.8) -> [CityPixelLight] {
        guard !cells.isEmpty else { return [] }
        let w = IsoProjection.unproject(CGPoint(x: point.x, y: point.y + surfaceZ * IsoProjection.fz))
        let pivot = SIMD3(Float(w.x), Float(w.y), Float(surfaceZ)) * Self.density
        let center = groundCenter.map { point in
            let ground = IsoProjection.unproject(point)
            return SIMD2(Float(ground.x), Float(ground.y)) * Self.density
        } ?? SIMD2(pivot.x, pivot.y)
        guard let nearby = cells[SIMD2(cell(center.x), cell(center.y))] else { return [] }
        var result: [CityPixelLight] = []
        var scores = SIMD4<Float>(repeating: 0)
        let margin = extent * Self.density
        for source in nearby {
            let delta = SIMD2(source.position.x, source.position.y) - center
            let reach = source.radius + margin
            let distance2 = simd_length_squared(delta)
            guard distance2 < reach * reach else { continue }
            if let heading = source.beamHeading {
                let beam = CityPixelLighting.beamDirections[heading]
                let forward = -simd_dot(beam, delta)
                let offset = abs(beam.x * delta.y - beam.y * delta.x)
                guard forward > -margin,
                      offset < 0.12 * source.radius + 0.42 * forward + 1.1 * margin else { continue }
            }
            let score = source.intensity * (1 - distance2 / (reach * reach))
            guard score * Float(localIntensity) > 0.05 else { continue }
            let slot = result.count < 4 ? result.count : scores.indices.min { scores[$0] < scores[$1] }!
            guard score > scores[slot] else { continue }
            scores[slot] = score
            let relative = CityPixelLight(position: source.position - pivot, color: source.color, radius: source.radius,
                                          intensity: source.intensity, beamHeading: source.beamHeading)
            if slot == result.count { result.append(relative) } else { result[slot] = relative }
        }
        return result
    }

    /// Cross-section of a spherical light at the receiver's height. The
    /// squared falloff factors into a scalar and a reusable pixel stamp.
    /// Podiums supply the same top-face clip used for their shadow pass.
    func drawPools(context: inout GraphicsContext, on plot: CityPlot? = nil) {
        guard !pools.isEmpty else { return }
        var canvas = context
        canvas.blendMode = .screen
        let receiverOpacity = canvas.opacity
        let z = plot == nil ? 0 : CityScale.plotSlabHeight
        let slabTexels = Float(z) * Self.density
        let pad = plot.map { CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.d) }
        func draw(_ pool: Pool) {
            let light = pool.light, bounds = pool.bounds
            let vertical = (light.position.z - slabTexels) / light.radius
            let section = 1 - vertical * vertical
            guard section > 0 else { return }
            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            let transmission: Float
            if let pad, !pad.contains(center) {
                transmission = CityPixelLighting.podiumTransmission(sourceZ: light.position.z, slabZ: slabTexels,
                                                                   beam: light.beamHeading != nil)
            } else {
                transmission = 1
            }
            let opacity = Double(section * section * light.intensity * transmission) * localIntensity * 0.66
            guard opacity > 0.012 else { return }
            let radius = bounds.width * 0.5 * CGFloat(sqrt(2 * section))
            let cx = IsoProjection.project(center.x, center.y, z)
            let rx = radius * IsoProjection.s, ry = radius * IsoProjection.fy
            canvas.opacity = receiverOpacity * CityPixelLighting.poolOpacity(opacity)
            canvas.draw(Self.stamp(light.color, heading: light.beamHeading),
                        in: CGRect(x: cx.x - rx, y: cx.y - ry, width: 2 * rx, height: 2 * ry))
        }
        guard let pad else {
            for pool in pools { draw(pool) }
            return
        }
        let first = Int(floor((pad.minY - maxPoolRadius) / Self.rowHeight))
        let last = Int(floor((pad.maxY + maxPoolRadius) / Self.rowHeight))
        for row in first...last {
            guard let indices = poolRows[row] else { continue }
            for index in indices where pools[index].bounds.intersects(pad) {
                draw(pools[index])
            }
        }
    }

    private struct StampKey: Hashable {
        let color: UInt32
        let heading: Int?
    }
    private static var stamps: [StampKey: Image] = [:]

    private static func stamp(_ color: UInt32, heading: Int?) -> Image {
        let key = StampKey(color: color, heading: heading)
        if let image = stamps[key] { return image }
        let beam = heading.map { CityPixelLighting.beamDirections[$0] }
        let n = 65
        var bytes = [UInt8](repeating: 0, count: n * n * 4)
        for y in 0..<n {
            for x in 0..<n {
                let dx = Float(x - 32) / 32, dy = Float(y - 32) / 32
                let f = max(0, 1 - dx * dx - dy * dy)
                var strength = f * f
                if let beam {
                    // Inverse of the diamond projection, normalized by the
                    // light radius. The two hot cores spread into a soft fan.
                    let u = (dy + dx) * 0.70710677, v = (dy - dx) * 0.70710677
                    let forward = u * beam.x + v * beam.y
                    guard forward > 0 else { continue }
                    let cross = abs(u * beam.y - v * beam.x)
                    let lateral = (cross - 0.052) / (0.066 + 0.40 * forward)
                    let aperture = max(0, 1 - lateral * lateral)
                    strength = f * aperture * aperture * min(1, forward * 14)
                }
                let alpha = UInt32(CityPixelLighting.poolAlpha(strength, x: x, y: y))
                let i = (y * n + x) * 4
                for channel in 0..<3 {
                    bytes[i + channel] = UInt8(((color >> (16 - 8 * channel)) & 255) * alpha / 255)
                }
                bytes[i + 3] = UInt8(alpha)
            }
        }
        let image = CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                            provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil,
                            shouldInterpolate: false, intent: .defaultIntent)!
        let stamp = Image(decorative: image, scale: 1).interpolation(.none)
        stamps[key] = stamp
        return stamp
    }
}

extension CityRenderer {
    func gatherLights(into field: CityVoxelFrame, plan: CityRenderPlan, band: ZoomBand, chasm: CGRect?,
                      frame: CityFrameState, date: Date) {
        let density = Float(CityScale.groundTexelsPerWorldUnit)
        let visible = plan.visibleRect.insetBy(dx: -55, dy: -55)
        let headlightsOn = field.policy.vehicleHeadlightsOn
        func carLights(_ car: CityVehicle, hazard: Bool = false) {
            guard headlightsOn || hazard, visible.contains(IsoProjection.project(car.x, car.y)) else { return }
            CityVoxelVehicles.forEachLight(for: car, headlightsOn: headlightsOn,
                                          hazardOn: hazard) { point, color, radius, power, beam in
                field.add(CityPixelLight(position: point * density, color: color, radius: radius * density,
                                         intensity: power, beamHeading: beam))
            }
        }
        for agent in frame.agents where visible.contains(IsoProjection.project(agent.x, agent.y, agent.z)) {
            CityVoxelActors.forEachLight(for: agent, field: field, reduceMotion: reduceMotion) {
                field.emit($0, $1, $2, $3)
            }
        }
        // Streets stay lit at every zoom. The full-map view thins the lamp
        // rows to every other post so its light count stays flat.
        let lampStride = band == .province ? 2 : 1
        for (index, lamp) in scape.lamps.enumerated()
        where index % lampStride == 0 && visible.contains(IsoProjection.project(lamp.0, lamp.1))
            && !isCivicRoadPoint(lamp, chasm: chasm) {
            guard !power.lampOut(CGPoint(x: lamp.0, y: lamp.1)) else { continue }
            field.emit(SIMD3(Float(lamp.0), Float(lamp.1), CityVoxelProps.lanternLightHeight),
                       0xffad51, 6.6, 1.72)
        }
        // Signal heads cast their aspect onto the arm and the asphalt after
        // dusk and in the wet, at the bands that draw the masts.
        if headlightsOn, band != .province {
            let control = scape.trafficControl
            for post in staticPaths.placement.trafficSignals {
                let head = post.headPoint
                guard visible.contains(IsoProjection.project(head.x, head.y)),
                      !isCivicRoadPoint((post.position.x, post.position.y), chasm: chasm) else { continue }
                let aspect = control.aspect(forApproach: post.approach, at: date)
                field.emit(SIMD3(Float(head.x), Float(head.y), CityVoxelProps.signalLightHeight),
                           CityVoxelProps.signalColor(aspect), 2.6, 1.25)
            }
        }
        for (index, car) in frame.vehicles.queue.enumerated() {
            carLights(car, hazard: CityVoxelVehicles.hazardIsOn(at: date, reduceMotion: reduceMotion, index: index))
        }
        if field.sample.night > 0.02 || field.policy.scaffoldWorkLampsOn {
            for plot in plan.lightPlots where !plot.isCivic && !power.brownout(plot.id) {
                gatherRisingScaffoldLights(into: field, plot: plot, date: date)
                for building in visiblePavilions(for: plot) {
                    let lights = voxelBuildingLights(for: plot, building: building, sample: field.sample, date: date)
                    guard !lights.isEmpty else { continue }
                    let p = CityVoxelBuildings.origin(plot: plot, building: building)
                    let base = SIMD3(Float(p.x), Float(p.y), 0) * density
                    for light in lights {
                        field.add(CityPixelLight(position: base + light.position, color: light.color,
                                                 radius: light.radius, intensity: light.intensity))
                    }
                }
            }
        }
        gatherFestivalLights(into: field, plan: plan)
        gatherCivicLights(into: field, plan: plan, date: date)
        if !frame.vehicles.commuteByPlotID.isEmpty {
            for plot in scape.sortedPlots {
                guard let cars = frame.vehicles.commuteByPlotID[plot.id] else { continue }
                for car in cars where chasm?.contains(car.worldPosition) != true { carLights(car) }
            }
        }
        if frame.campground.tentCount > 0 {
            let campKeepout = chasm?.insetBy(dx: -6, dy: -6)
            for (index, camp) in staticPaths.campgrounds.enumerated()
            where campKeepout?.contains(camp.center) != true && visible.contains(IsoProjection.project(camp.center.x, camp.center.y)) {
                let state = frame.campgroundState(index: index, center: camp.center, seed: camp.seed,
                                                  date: date, reduceMotion: reduceMotion)
                if let light = state.light { field.add(light) }
            }
        }
        let ferry = frame.vehicles.ferry
        if let light = CityVoxelVehicles.ferryLantern(for: ferry, night: field.sample.night) {
            let unit = Float(CityScale.groundTexelsPerWorldUnit)
            let lantern = IsoProjection.project(CGFloat(light.position.x / unit), CGFloat(light.position.y / unit),
                                                CGFloat(light.position.z / unit))
            if visible.contains(lantern), !staticPaths.bridgeTop.contains(lantern) { field.add(light) }
        }
        for car in frame.vehicles.ambient where !isCivicRoadPoint((car.x, car.y), chasm: chasm) { carLights(car) }
        let kaiju = frame.kaiju
        if visible.insetBy(dx: -50, dy: -75).contains(IsoProjection.project(kaiju.x, kaiju.y)) {
            gatherKaijuLights(into: field, pose: kaiju)
        }
        let ufo = frame.ufo
        if visible.contains(IsoProjection.project(ufo.x, ufo.y)) {
            // The cone already paints the beam. Light receiving surfaces,
            // but leave the pressed meadow readable below it.
            field.add(ufo.groundLight, castsPool: false)
            let phase = CityVoxelAerial.ufoFrame(at: date, reduceMotion: reduceMotion)
            if let beacon = CityVoxelAerial.ufoBeaconLight(for: ufo, frame: phase) { field.add(beacon) }
        }
        gatherLeisureLights(into: field, visible: visible)
        gatherShoreLights(into: field, visible: visible)
        gatherFantasyLights(into: field, frame: frame.fantasy, visible: visible)
    }
}
