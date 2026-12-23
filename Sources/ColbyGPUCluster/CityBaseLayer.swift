import CoreGraphics
import Foundation
import Observation
import simd
import SwiftUI
func cityRGB(_ hex: Int) -> RGB { RGB(r: Double((hex >> 16) & 255), g: Double((hex >> 8) & 255), b: Double(hex & 255)) }
struct CityBaseRenderKey: Equatable, Sendable { let geometrySignature: String, paletteBucket: Int, displayScale: CGFloat
    fileprivate(set) var scaleBucket: CGFloat, tile: CGRect
    let content: CGRect, band: ZoomBand, grade: Grade, terrain: CityDetail.Terrain
    var snowEpoch: UInt32 = 0
    var roadConditionID: UUID?
    var peak: UInt8 = 16
    func sameLight(as other: Self) -> Bool {
        paletteBucket == other.paletteBucket && peak == other.peak && grade == other.grade && snowEpoch == other.snowEpoch
    }
    private(set) var gridAligned = false
    func hasSamePaint(as other: Self) -> Bool {
        hasSameLayout(as: other) && roadConditionID == other.roadConditionID && sameLight(as: other) && displayScale == other.displayScale && band == other.band && terrain == other.terrain }
    func hasSamePaint(exceptSnow other: Self) -> Bool { var other = other; other.snowEpoch = snowEpoch; return hasSamePaint(as: other) }
    func hasSameLayout(as other: Self) -> Bool { geometrySignature == other.geometrySignature && content == other.content }
    // Keep the outer crop on whole cache-cell boundaries. A shallow
    // diagonal pan then needs one incoming row, not four partial edges.
    func aligned(at scale: CGFloat) -> Self {
        let pitch = max(1, displayScale) * scale
        guard pitch > 0, !tile.isEmpty, !tile.contains(content) else { return self }
        let side = CGFloat(CityGroundPlate.tilePixels) / pitch
        let lo = CGPoint(x: floor(tile.minX / side) * side, y: floor(tile.minY / side) * side)
        let hi = CGPoint(x: ceil(tile.maxX / side) * side, y: ceil(tile.maxY / side) * side)
        let extent = CGRect(x: lo.x, y: lo.y, width: hi.x - lo.x, height: hi.y - lo.y).intersection(content)
        guard !extent.isEmpty, max(extent.width, extent.height) * pitch <= CGFloat(CityBaseLayerPolicy.maxTextureSide) else { return self }
        var key = self
        key.tile = extent
        key.gridAligned = true
        return key
    }
    static func make(geometrySignature: String, viewport: CGSize, displayScale: CGFloat, paletteBucket: Int, camera: CityCamera, band: ZoomBand, grade: Grade = .clear, snowEpoch: UInt32 = 0, content: CGRect = .infinite,
                     roadConditionID: UUID? = nil, sunPeak: Double = 1) -> Self {
        let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: viewport), tile = CityBaseLayerPolicy.tileRect(visible: visible, content: content,
                                                pixelScale: camera.scale * max(displayScale, 1))
        return Self(geometrySignature: geometrySignature, paletteBucket: paletteBucket, displayScale: displayScale, scaleBucket: CityBaseLayerPolicy.scaleBucket(for: camera.scale),
                    tile: tile, content: content, band: band, grade: grade.plate,
                    terrain: CityDetail(scale: camera.scale, display: displayScale).terrain, snowEpoch: snowEpoch, roadConditionID: roadConditionID,
                    peak: CityPixelLighting.Sky.peak(sunPeak)) } }
struct CityBaseFrame { let key: CityBaseRenderKey, image: CGImage, pixelScale: CGFloat
    // Plowing and snow are in field coordinates, independent of the lens.
    var snow: CGImage?
    var display: CityLayerImage?
    /// The lying snow in this picture, and what its change repainted of the picture it follows. Both only for the engine.
    var cover: CitySnowSnapshot?
    var changed: (since: CityLayerImage, area: CGRect)?
    // Use actual pixel dimensions: the ceiled image extends beyond the requested tile.
    var projectedRect: CGRect { image.cityRect(at: key.tile.origin, scale: pixelScale) } }
enum CityBaseLayerPolicy { static let cameraSettleDelay: Duration = .milliseconds(100)
    static let maxTextureSide: Int = 4096, tileGrid: CGFloat = 24, panMarginFraction: CGFloat = 0.25
    static let keepMarginFraction: CGFloat = 0.10, contentPadding: CGFloat = 16
    static func scaleBucket(for scale: CGFloat) -> CGFloat { guard scale.isFinite, scale > 0 else { return 1 }
        let threshold = scale - min(0.000_1, scale * 0.5), bucket = pow(CityDetail.cacheStep, ceil(log(threshold) / log(CityDetail.cacheStep)))
        return bucket.isFinite && bucket > 0 ? bucket : scale }
    static func visibleProjectedRect(camera: CityCamera, viewport: CGSize) -> CGRect {
        guard camera.scale.isFinite, camera.scale > 0, viewport.width.isFinite, viewport.height.isFinite, viewport.width > 0, viewport.height > 0 else { return .null }
        return CGRect(origin: camera.invert(.zero), size: CGSize(width: viewport.width / camera.scale, height: viewport.height / camera.scale)) }
    static func hidesBackdrop(plate: CityBaseFrame?, visible: CGRect, paths: CitySceneStaticPaths) -> Bool { guard let plate else { return false }
        let guardBand = 2 / plate.pixelScale, r = visible.cityInset(-guardBand)
        guard plate.projectedRect.contains(r) else { return false }
        let ground = paths.groundWorldBounds, limits = IsoProjection.groundLimits(r)
        return ground.contains(limits.min) && ground.contains(limits.max) }
    static func contentBounds(staticPaths: CitySceneStaticPaths) -> CGRect { staticPaths.projectedGroundBounds.cityInset(-contentPadding) }
    // Use spare texture capacity for pan slack only after covering the viewport at native density.
    private static func tilePadding(visible: CGRect, pixelScale: CGFloat) -> (margin: CGFloat, grid: CGFloat) {
        let span = max(visible.width, visible.height), slack = max(0, (CGFloat(maxTextureSide) / pixelScale - span) / 2)
        return (min(span * panMarginFraction, max(0, slack - tileGrid)), min(tileGrid, slack)) }
    static func tileRect(visible: CGRect, content: CGRect, pixelScale: CGFloat = 1) -> CGRect { guard !visible.isEmpty else { return .null }
        let (margin, grid) = tilePadding(visible: visible, pixelScale: pixelScale)
        func clipped(_ rect: CGRect) -> CGRect { let area = rect.intersection(content)
            return area.isEmpty ? rect : area }
        guard grid >= 0.001 else { return clipped(visible) }
        let padded = visible.cityInset(-margin)
        func snap(_ lo: CGFloat, _ hi: CGFloat) -> (CGFloat, CGFloat) {
            // Share a pixel lattice even at arbitrary pinch magnifications.
            let step = max(1, floor(grid * pixelScale)) / pixelScale
            let start = floor(lo / step) * step
            return (start, max(step, ceil(hi / step) * step - start)) }
        let (x, w) = snap(padded.minX, padded.maxX), (y, h) = snap(padded.minY, padded.maxY)
        return clipped(CGRect(x: x, y: y, width: w, height: h)) }
    static func scaleDiverges(_ rendered: CGFloat, from current: CGFloat) -> Bool { guard rendered.isFinite, current.isFinite, rendered > 0, current > 0 else { return true }
        let ratio = max(current / rendered, rendered / current)
        return ratio > CityDetail.cacheStep + 0.000_1 }
    static func covers(_ frameKey: CityBaseRenderKey, desired: CityBaseRenderKey, visible: CGRect, scale: CGFloat) -> Bool {
        guard frameKey.hasSamePaint(as: desired), !visible.isNull, !scaleDiverges(frameKey.scaleBucket, from: scale) else { return false }
        let padding = tilePadding(visible: visible, pixelScale: scale * max(1, desired.displayScale)), keep = padding.margin * (keepMarginFraction / panMarginFraction)
        return coversContent(frameKey, visible: visible.cityInset(-keep)) }
    static func needsRequest(displayed: CityBaseRenderKey?, desired: CityBaseRenderKey, visible: CGRect, scale: CGFloat) -> Bool { guard let displayed else { return true }
        return !covers(displayed, desired: desired, visible: visible, scale: scale) }
    static func canDisplay(_ frameKey: CityBaseRenderKey, for desiredKey: CityBaseRenderKey, visible: CGRect) -> Bool {
        frameKey.hasSameLayout(as: desiredKey) && !visible.isNull && coversContent(frameKey, visible: visible) }
    private static func coversContent(_ key: CityBaseRenderKey, visible: CGRect) -> Bool { let needed = visible.intersection(key.content)
        return needed.isEmpty || key.tile.cityInset(-0.000_001).contains(needed) }
    // A cache bucket can survive a zoom, but its raster may still need a one-to-one redraw.
    static func requestDelay(displayed: CityBaseFrame?, desired: CityBaseRenderKey, visible: CGRect, scale: CGFloat, interacting: Bool) -> Duration? {
        guard let displayed, covers(displayed.key, desired: desired, visible: visible, scale: scale) else { return .zero }
        let target = rasterSize(tile: desired.tile, scaleBucket: scale, displayScale: desired.displayScale)
        guard abs(displayed.pixelScale / target.pixelScale - 1) > 0.000_1 else { return nil }
        return interacting ? cameraSettleDelay : .zero }
    static func destinationRect(tile: CGRect, camera: CityCamera) -> CGRect { camera.placing(tile) }
    static func samplesOneToOne(pixelScale: CGFloat, cameraScale: CGFloat, displayScale: CGFloat) -> Bool { let device = cameraScale * max(displayScale, 1)
        return device > 0 && pixelScale > 0 && abs(pixelScale / device - 1) < 0.000_1 }
    static func rasterSize(tile: CGRect, scaleBucket: CGFloat, displayScale: CGFloat) -> (width: Int, height: Int, pixelScale: CGFloat) { let scale = max(scaleBucket, 0.05) * max(displayScale, 1)
        func pixels(_ side: CGFloat, _ density: CGFloat) -> Int {
            let n = side * density
            return max(1, Int(abs(n - n.rounded()) < 1e-8 ? n.rounded() : ceil(n)))
        }
        let w = pixels(tile.width, scale), h = pixels(tile.height, scale)
        guard max(w, h) > maxTextureSide else { return (w, h, scale) }
        let capped = scale * (CGFloat(maxTextureSide) / CGFloat(max(w, h)))
        return (min(maxTextureSide, pixels(tile.width, capped)), min(maxTextureSide, pixels(tile.height, capped)), capped) } }
struct CityBaseDemand: Equatable { let key: CityBaseRenderKey, scale: CGFloat, delay: Duration
    init?(desired: CityBaseRenderKey, visible: CGRect, scale: CGFloat, displayed: CityBaseFrame?, interacting: Bool, fit: CGFloat?) {
        guard !visible.isEmpty, !desired.tile.isEmpty, let delay = CityBaseLayerPolicy.requestDelay(displayed: displayed, desired: desired, visible: visible, scale: scale, interacting: interacting)
        else { return nil }
        if displayed == nil, desired.terrain.ground != .full, let overview = Self(overview: desired, fit: fit) { self = overview }
        else { (self.key, self.scale, self.delay) = (desired, scale, delay) } }
    init?(overview key: CityBaseRenderKey, fit: CGFloat?) {
        guard let fit, !key.content.isInfinite, !key.tile.contains(key.content) else { return nil }
        let overview = CityBaseRenderKey(geometrySignature: key.geometrySignature, paletteBucket: key.paletteBucket, displayScale: key.displayScale,
            scaleBucket: CityBaseLayerPolicy.scaleBucket(for: fit), tile: key.content, content: key.content,
            band: ZoomBand(scale: fit), grade: key.grade, terrain: CityDetail(scale: fit, display: key.displayScale).terrain,
                      snowEpoch: key.snowEpoch, roadConditionID: key.roadConditionID, peak: key.peak)
        (self.key, self.scale, self.delay) = (overview, fit, .zero) } }
struct CitySnowSnapshot: Sendable {
    let snow, water: [UInt8], origin: CGPoint, cell: CGFloat, w, h: Int
    init?(_ field: WorldField) {
        guard field.snowEpoch != 0 else { return nil }
        (snow, water, origin, cell, w, h) = (field.snow, field.water, field.origin, field.cell, field.w, field.h)
    }
    static let samples = 8
    /// Projected bounds of every block of cells whose snow or water differs. Nil: another field altogether.
    func changes(since old: Self) -> [CGRect]? {
        guard (w, h, cell, origin) == (old.w, old.h, old.cell, old.origin) else { return nil }
        let block = 8
        var out: [CGRect] = []
        for y in stride(from: 0, to: h, by: block) { for x in stride(from: 0, to: w, by: block) {
            let columns = x..<min(w, x + block)
            guard (y..<min(h, y + block)).contains(where: { row in columns.contains { let i = row * w + $0; return snow[i] != old.snow[i] || water[i] != old.water[i] } }) else { continue }
            // Cover is interpolated between cells, so a change reaches one cell further.
            let area = CGRect(x: origin.x + CGFloat(x - 1) * cell, y: origin.y + CGFloat(y - 1) * cell, width: CGFloat(block + 2) * cell, height: CGFloat(block + 2) * cell)
            out.append(Path { $0.citySurface(area) }.boundingRect)
        } }
        return out
    }
    // Rasterize the actual road centerlines, not the field's coarse road flags. At a
    // crossing, the clearer of the two passes wins; worn side streets fill back in.
    private func plowing(_ request: CityGroundPlateRequest, width: Int, height: Int) -> [Float] {
        var mask = [Float](repeating: 0, count: width * height)
        let density = CGFloat(Self.samples) / cell
        func clear(_ road: CityRoadNetwork.Segment, _ gain: Float) {
            guard gain > 0 else { return }
            let a = CGPoint(x: (road.a.x - origin.x) * density, y: (road.a.y - origin.y) * density)
            let b = CGPoint(x: (road.b.x - origin.x) * density, y: (road.b.y - origin.y) * density)
            let half = road.half * density, margin = half + 2
            let x0 = max(0, Int(min(a.x, b.x) - margin)), x1 = min(width, Int(max(a.x, b.x) + margin))
            let y0 = max(0, Int(min(a.y, b.y) - margin)), y1 = min(height, Int(max(a.y, b.y) + margin))
            guard x1 > x0, y1 > y0 else { return }
            for y in y0..<y1 { for x in x0..<x1 {
                let p = CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)
                let d = Float(cityPointSegmentDistance(p, a, b) / half)
                let rut = Curve.ss(0.16, 0.035, abs(abs(d - 0.48) - 0.19))
                let swath = Curve.ss(1.05, 0.67, d) * (0.82 + 0.16 * rut)
                let i = y * width + x
                mask[i] = max(mask[i], gain * swath)
            } }
        }
        let wear = request.roadCondition?.frontageWear ?? []
        for (i, span) in request.staticPaths.roadFrontages.spans.enumerated() {
            let gain: Float = span.protected ? 1 : 0.85 * (1 - Curve.ss(0, 0.25, i < wear.count ? wear[i] : Float.zero))
            clear(span.segment, gain)
        }
        for r in request.scape.roadNetwork.segments where !r.isGrid || r.layer == .country { clear(r, 0.56) }
        return mask
    }
    func image(_ request: CityGroundPlateRequest, colorSpace: CGColorSpace, sky: CityPixelLighting.Sky) -> CGImage? {
        let n = Self.samples, width = w * n, height = h * n
        let plow = plowing(request, width: width, height: height)
        func pigment(_ hex: Int) -> SIMD3<Float> {
            let raw = cityRGB(hex), c = request.unlit ? raw : sky.surface(raw)
            return SIMD3(Float(c.r), Float(c.g), Float(c.b)) }
        let bright = pigment(0xCDDCF5), shade = pigment(0x8EA5CC)
        // Wind lays drifts in long ridges. Light their slope toward the sun, in the same
        // stepped tones as the voxel faces, so open snow has form instead of one flat fill.
        func drift(_ x: Float, _ y: Float) -> Float {
            let along = x * 0.82 + y * 0.57, across = y * 0.82 - x * 0.57
            let bend = 2.1 * sin(along * 0.11) + 1.3 * sin(along * 0.043 + across * 0.09)
            let swell = 0.5 + 0.5 * sin(along * 0.061 - across * 0.037 + 1.7)
            return sin((across + 1.6 * bend) * 0.21 + 0.8 * sin(along * 0.09)) * (0.4 + 0.6 * swell) + 0.16 * sin((across - bend) * 0.61 + along * 0.13) * swell }
        let unit = Float(cell) / Float(n)
        // The engine's ground may not follow the hour, so its drifts keep the relief of an early afternoon.
        let sunX: Float = request.unlit ? 0.55 : sky.orbit.x, sunY: Float = request.unlit ? -0.35 : sky.orbit.y
        let slush = pigment(0x86939E), wet = pigment(0x343C46)
        let field = snow.indices.map { i in SIMD2(Curve.psi(LogByte.decode(snow[i]) / 1.5), Curve.ss(36, 145, Float(water[i]))) }
        var data = Data(count: width * height * 4)
        data.withUnsafeMutableBytes { raw in
            nonisolated(unsafe) let pixels = raw.bindMemory(to: UInt8.self).baseAddress!
            // Every row depends only on its own coordinates.
            DispatchQueue.concurrentPerform(iterations: height) { y in
                let fy = max(0, (Float(y) + 0.5) / Float(n) - 0.5), y0 = Int(fy), y1 = min(h - 1, y0 + 1), v = fy - Float(y0)
                for x in 0..<width {
                    let fx = max(0, (Float(x) + 0.5) / Float(n) - 0.5), x0 = Int(fx), x1 = min(w - 1, x0 + 1), u = fx - Float(x0)
                    let a = field[y0 * w + x0] * (1 - u) + field[y0 * w + x1] * u
                    let b = field[y1 * w + x0] * (1 - u) + field[y1 * w + x1] * u
                    let f = a * (1 - v) + b * v
                    guard f.x > 0 || f.y > 0 else { continue }
                    let seed = SplitMix64.mix(UInt64(y) << 32 | UInt64(x))
                    let grain = Float(seed & 255) / 255 - 0.5, lane = plow[y * width + x]
                    let bank = f.x * (1 - lane), depth = bank + grain * 0.24 * bank * (1 - bank)
                    let cover = Curve.ss(0, 0.92, depth), glaze = max(f.y, lane * f.x * 0.36)
                    let alpha = cover + (1 - cover) * glaze * 0.58
                    let wx = Float(origin.x) + Float(x) * unit, wy = Float(origin.y) + Float(y) * unit
                    let slope = drift(wx + 0.6 * sunX, wy + 0.6 * sunY) - drift(wx - 0.6 * sunX, wy - 0.6 * sunY)
                    let relief = (Curve.ss(-0.26, 0.26, slope + 0.05 * grain) * 5).rounded() / 5
                    let ice = bright + (shade - bright) * min(1, 0.04 + 0.05 * grain + 0.46 * relief + 0.40 * (1 - bank))
                    let color = ice + (slush - ice) * min(1, 0.72 * f.y + 0.68 * lane)
                    // Direct sun on snow can exceed white. Clamp at the
                    // premultiplied byte boundary, not in the lighting model.
                    let opacity = alpha * 255, lit = color * cover + wet * (alpha - cover)
                    let rgb = simd_clamp(lit, .zero, SIMD3(repeating: opacity))
                    let j = ((height - 1 - y) * width + x) * 4
                    (pixels[j], pixels[j + 1], pixels[j + 2], pixels[j + 3]) = (UInt8(rgb.z), UInt8(rgb.y), UInt8(rgb.x), UInt8(opacity))
                }
            }
        }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: colorSpace, bitmapInfo: CityRGBABitmap.format, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
struct CityGroundPlateRequest: @unchecked Sendable { let scape: CityScape, staticPaths: CitySceneStaticPaths, sample: CityPalette.Sample, key: CityBaseRenderKey, cameraScale: CGFloat
    var roadCondition: CityRoadCondition?
    var snow: CitySnowSnapshot?
    /// Paint and lying snow alone, for the engine: it lights the ground itself, and draws water and the canyon.
    var unlit = false
    var hospitalSites: [CityHospitalSite] { staticPaths.hospitalSites } }

enum CityHospitalGround {
    fileprivate static func bay(_ rect: CGRect, hatch: inout Path, border: inout Path) {
        let edge: CGFloat = 0.1, inner = rect.insetBy(dx: edge, dy: edge)
        let lo = inner.minX - inner.minY, width: CGFloat = 0.25 * sqrt(2), pitch: CGFloat = 0.6 * sqrt(2)
        // Clip each slanted strip in ground space so line width and pitch hold under projection.
        for stripe in stride(from: lo, to: inner.maxX - inner.minY, by: pitch) {
            let a = max(inner.minY, inner.minX - stripe - width), b = min(inner.maxY, inner.maxX - stripe)
            guard b > a else { continue }
            let middle0 = max(a, min(b, inner.minX - stripe)), middle1 = max(a, min(b, inner.maxX - stripe - width))
            func strip(_ y: CGFloat, _ top: CGFloat) {
                guard top > y else { return }
                hatch.cityQuad(IsoProjection.project(max(inner.minX, y + stripe), y),
                               IsoProjection.project(min(inner.maxX, y + stripe + width), y),
                               IsoProjection.project(min(inner.maxX, top + stripe + width), top),
                               IsoProjection.project(max(inner.minX, top + stripe), top))
            }
            strip(a, middle0)
            strip(middle0, middle1)
            strip(middle1, b)
        }
        border.citySurface(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: edge))
        border.citySurface(CGRect(x: rect.minX, y: inner.maxY, width: rect.width, height: edge))
        border.citySurface(CGRect(x: rect.minX, y: inner.minY, width: edge, height: inner.height))
        border.citySurface(CGRect(x: inner.maxX, y: inner.minY, width: edge, height: inner.height))
    }

    /// Live overlays do not invalidate the cached base plate. `opacity` is the kept scar's release envelope.
    static func drawTriageTint(in context: inout CityInk, site: CityHospitalSite, density: Double,
                               depth: Double, opacity: Double = 1, sky: CityPixelLighting.Sky, visible: CGRect) {
        let strength = 0.35 * Curve.ss(0, 1, depth) * opacity
        guard strength > 0, density > 0 else { return }
        let ink = sky.surface(cityRGB(0xC9C2A8)).color
        let whole = Int(density.rounded(.down))
        var admitted = Path()
        for i in 0..<whole {
            let rect = site.spill.cell(i).rect
            if visible.intersects(rect.cityBox(0, 0).projectedBounds) { admitted.citySurface(rect) }
        }
        if !admitted.isEmpty { context.fill(admitted, with: .color(ink.opacity(strength)), style: crisp) }
        let fringe = Curve.ss(0, 1, density - Double(whole))
        if fringe > 0 {
            let rect = site.spill.cell(whole).rect
            if visible.intersects(rect.cityBox(0, 0).projectedBounds) { context.fill(rect.citySurface(), with: .color(ink.opacity(strength * fringe)), style: crisp) }
        }
    }

    static func drawOverflowBays(in context: inout CityInk, site: CityHospitalSite, additional: Double,
                                 sky: CityPixelLighting.Sky, visible: CGRect) {
        guard additional > 0 else { return }
        let hatch = sky.surface(cityRGB(0xF2C94C), 0.75).color
        let border = sky.surface(cityRGB(0xF7F5EF), 0.75).color
        let whole = Int(additional.rounded(.down))
        var stripes = Path(), edges = Path()
        for i in 0..<whole {
            let rect = site.stall(CityHospitalSite.baseBays + i)
            if visible.intersects(rect.cityBox(0, 0).projectedBounds) { bay(rect, hatch: &stripes, border: &edges) }
        }
        if !stripes.isEmpty {
            context.fill(stripes, with: .color(hatch), style: crisp)
            context.fill(edges, with: .color(border), style: crisp)
        }
        let fringe = Curve.ss(0, 1, additional - Double(whole))
        if fringe > 0 {
            let rect = site.stall(CityHospitalSite.baseBays + whole)
            guard visible.intersects(rect.cityBox(0, 0).projectedBounds) else { return }
            var stripes = Path(), edges = Path()
            bay(rect, hatch: &stripes, border: &edges)
            context.fill(stripes, with: .color(hatch.opacity(fringe)), style: crisp)
            context.fill(edges, with: .color(border.opacity(fringe)), style: crisp)
        }
    }
    /// Live pavement overlays land on the same hard pixel edges as the cached plate beneath them.
    private static var crisp: FillStyle { FillStyle(antialiased: false) }
}
enum CityGroundPlate { static let maxBands = 4
    private struct UncheckedPixels: @unchecked Sendable { let base: UnsafeMutableRawPointer }
    static let tilePixels = 1024
    static func render(_ request: CityGroundPlateRequest, inspectSnow: ((CGImage) -> Void)? = nil) -> CityBaseFrame? {
        render(request, reusing: nil, inspectSnow: inspectSnow)
    }
    static func render(_ request: CityGroundPlateRequest, reusing prior: CityBaseFrame?,
                       live: Bool = false, inspectSnow: ((CGImage) -> Void)? = nil) -> CityBaseFrame? {
        let tile = request.key.tile
        guard !tile.isEmpty, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let raster = CityBaseLayerPolicy.rasterSize(tile: tile, scaleBucket: request.cameraScale, displayScale: request.key.displayScale)
        let size = CGSize(width: raster.width, height: raster.height)
        var snow: CGImage?, area: CGRect?
        func draw(_ cg: CGContext) {
            (snow, area) = paint(request, reusing: prior, in: cg, pitch: raster.pixelScale, colorSpace: space)
            if let snow { inspectSnow?(snow) }
        }
        // The engine reads the surface itself, so its ground always has one.
        if live || request.unlit, let surface = CityLayerImage(size: size, scale: 1, pool: .init(), paint: draw),
           let image = surface.snapshot() {
            return CityBaseFrame(key: request.key, image: image, pixelScale: raster.pixelScale, snow: snow, display: surface,
                                 cover: request.unlit ? request.snow : nil, changed: prior?.display.flatMap { old in area.map { (old, $0) } })
        }
        guard let cg = CGContext(data: nil, width: raster.width, height: raster.height, bitsPerComponent: 8,
            bytesPerRow: raster.width * 4, space: space, bitmapInfo: CityRGBABitmap.format.rawValue) else { return nil }
        draw(cg)
        return cg.makeImage().map { CityBaseFrame(key: request.key, image: $0, pixelScale: raster.pixelScale, snow: snow) }
    }
    private static func paint(_ request: CityGroundPlateRequest, reusing prior: CityBaseFrame?, in cg: CGContext,
                              pitch: CGFloat, colorSpace: CGColorSpace) -> (snow: CGImage?, changed: CGRect?) {
        let tile = request.key.tile, bytesPerRow = cg.bytesPerRow, format = cg.bitmapInfo.rawValue
        let width = cg.width, height = cg.height
        guard let pixels = cg.data else { return (nil, nil) }
        @Sendable func bitmap(_ data: UnsafeMutableRawPointer, width: Int, rows: Int) -> CGContext? {
            CGContext(data: data, width: width, height: rows, bitsPerComponent: 8, bytesPerRow: bytesPerRow, space: colorSpace, bitmapInfo: format) }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        // CoreGraphics rounds clipped diagonals at the *clip* boundary.
        // Always paint the same world tile, never an arbitrary exposed sliver.
        // Only cells with exactly the same clip on both frames can be copied.
        let side = tilePixels
        let sky = CityPixelLighting.Sky(request.sample, grade: request.key.grade, peak: request.key.peak)
        // Snowfall and ploughing leave most of the engine's ground as it was: repaint only the cells they reach.
        let drifts: [CGRect]? = request.unlit && prior?.key.snowEpoch != request.key.snowEpoch
            ? prior?.cover.flatMap { old in request.snow?.changes(since: old) } : nil
        func blit() -> CGRect {
            guard let prior, prior.pixelScale == pitch,
                  request.key.gridAligned && prior.key.gridAligned || request.unlit && !request.key.gridAligned && !prior.key.gridAligned && prior.key.tile == tile,
                  drifts != nil ? request.key.hasSamePaint(exceptSnow: prior.key) : request.key.hasSamePaint(as: prior.key) else { return .null }
            let dx = (prior.key.tile.minX - tile.minX) * pitch, dy = (prior.key.tile.minY - tile.minY) * pitch
            guard abs(dx - dx.rounded()) < 0.00001, abs(dy - dy.rounded()) < 0.00001 else { return .null }
            let frame = CGRect(x: dx.rounded(), y: dy.rounded(), width: CGFloat(prior.image.width), height: CGFloat(prior.image.height))
            guard frame.intersects(bounds) else { return .null }
            cg.setBlendMode(.copy)
            cg.interpolationQuality = .none
            cg.draw(prior.image, in: CGRect(x: frame.minX, y: bounds.height - frame.maxY, width: frame.width, height: frame.height))
            return frame
        }
        let source = blit()
        let stale = source.isNull ? [] : (drifts ?? []).map { CGRect(x: ($0.minX - tile.minX) * pitch, y: ($0.minY - tile.minY) * pitch, width: $0.width * pitch, height: $0.height * pitch).insetBy(dx: -1, dy: -1).integral }
        let snow = request.snow.flatMap { field -> CGImage? in
            if let prior, let image = prior.snow, prior.key.hasSameLayout(as: request.key),
               prior.key.sameLight(as: request.key),
               prior.key.roadConditionID == request.key.roadConditionID { return image }
            return field.image(request, colorSpace: colorSpace, sky: sky)
        }
        func start(_ x: CGFloat) -> Int {
            let pixel = (x * pitch).rounded()
            return Int(floor(pixel / CGFloat(side))) * side - Int(pixel)
        }
        // New zoom levels have no shared texels. Split those by scanline
        // instead of walking all the world's vector paths per cache cell.
        let scroll = request.key.gridAligned, limit = min(maxBands, ProcessInfo.processInfo.activeProcessorCount)
        let x0 = scroll ? start(tile.minX) : 0, y0 = scroll ? start(tile.minY) : 0
        let w = scroll ? side : width
        let h = scroll ? side : max(192, (height + limit - 1) / limit)
        let cols = (width - x0 + w - 1) / w, rows = (height - y0 + h - 1) / h
        let workers = min(rows * cols, limit), buffer = UncheckedPixels(base: pixels)
        DispatchQueue.concurrentPerform(iterations: workers) { worker in
            for i in stride(from: worker, to: rows * cols, by: workers) {
                let cell = CGRect(x: x0 + (i % cols) * w, y: y0 + (i / cols) * h, width: w, height: h)
                let piece = bounds.intersection(cell)
                if !source.isNull, source.intersection(cell) == piece, !stale.contains(where: piece.intersects) { continue }
                let offset = Int(piece.minY) * bytesPerRow + Int(piece.minX) * 4
                guard let ctx = bitmap(buffer.base + offset, width: Int(piece.width), rows: Int(piece.height)) else { continue }
                ctx.clear(CGRect(origin: .zero, size: piece.size))
                ctx.interpolationQuality = .none
                ctx.setAllowsAntialiasing(false)
                ctx.translateBy(x: -piece.minX, y: piece.maxY)
                ctx.scaleBy(x: pitch, y: -pitch)
                ctx.translateBy(x: -tile.minX, y: -tile.minY)
                let visible = CGRect(x: tile.minX + piece.minX / pitch, y: tile.minY + piece.minY / pitch,
                                     width: piece.width / pitch, height: piece.height / pitch)
                CityGroundPlatePainter(request: request, context: ctx, visible: visible.cityInset(-8), pixelScale: pitch, sky: sky).draw(snow: snow)
            }
        }
        guard let drifts, !source.isNull, prior?.key.tile == tile else { return (snow, nil) }
        return (snow, drifts.reduce(CGRect.null) { $0.union($1) })
    }
}
@MainActor
@Observable
final class CityBaseRenderCoordinator {
    private(set) var frame: CityBaseFrame?
    private(set) var overview: CityBaseFrame?
    private struct Request { let key: CityBaseRenderKey, render: @Sendable () -> CityBaseFrame? }
    @ObservationIgnored private var delayTask: Task<Void, Never>?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var pending: Request?
    @ObservationIgnored private var pendingOverview: Request?
    @ObservationIgnored private var activeOverview: CityBaseRenderKey?
    func displayFrame(for key: CityBaseRenderKey, visible: CGRect) -> CityBaseFrame? {
        guard !visible.isNull else { return nil }
        func covering(_ candidate: CityBaseFrame) -> CityBaseFrame? { CityBaseLayerPolicy.canDisplay(candidate.key, for: key, visible: visible) ? candidate : nil }
        func compatible(_ candidate: CityBaseFrame) -> CityBaseFrame? { candidate.key.hasSameLayout(as: key) ? candidate : nil }
        if let frame, let current = covering(frame) { return current }
        // A prefetch may run ahead of the lens. Preserve its high-resolution
        // predecessor until the next window is ready; never replace an entire
        // street with a magnified Fit because one edge crossed a boundary.
        if let frame, let overview, frame.pixelScale * CityDetail.maxMagnification >= key.displayScale * key.scaleBucket,
           overview.pixelScale * CityDetail.maxMagnification < frame.pixelScale, frame.key.tile.intersects(visible),
           frame.key.hasSamePaint(as: key) { return frame }
        return overview.flatMap(covering) ?? overview.flatMap(compatible) ?? frame.flatMap(compatible) }
    // Camera crops coalesce without replacing the one atlas build; both use the same worker slot.
    func request(key: CityBaseRenderKey, delay: Duration, background: Bool = false, render: @escaping @Sendable () -> CityBaseFrame?) {
        let request = Request(key: key, render: render)
        if background {
            guard overview?.key.hasSameLayout(as: key) != true,
                  !(worker?.isCancelled == false && activeOverview?.hasSameLayout(as: key) == true) else { return }
            pendingOverview = request; startIfReady(); return }
        if pendingOverview?.key.hasSameLayout(as: key) == false { pendingOverview = nil }
        delayTask?.cancel()
        delayTask = nil
        pending = request
        if delay > .zero {
            delayTask = Task { [weak self] in
                do { try await Task.sleep(for: delay) } catch { return }
                guard !Task.isCancelled else { return }
                self?.delayTask = nil
                self?.startIfReady() } }
        startIfReady() }
    func cancel(primaryOnly: Bool = false) {
        if !primaryOnly { pendingOverview = nil }
        pending = nil
        delayTask?.cancel()
        delayTask = nil
        if !primaryOnly || activeOverview == nil { worker?.cancel() } }
    private func startIfReady() {
        guard worker == nil, let request = pendingOverview ?? (delayTask == nil ? pending : nil) else { return }
        let background = pendingOverview != nil
        if background { activeOverview = request.key; pendingOverview = nil } else { pending = nil }
        worker = Task { [weak self] in
            defer {
                self?.worker = nil
                self?.activeOverview = nil
                self?.startIfReady() }
            guard !Task.isCancelled else { return }
            let rendered = await Task.detached(priority: .userInitiated, operation: request.render).value
            guard let self, !Task.isCancelled, let rendered, rendered.key == request.key,
                  pending?.key.hasSameLayout(as: request.key) != false else { return }
            // A valid intermediate crop is the source of the next scroll
            // blit. Waiting for the pointer to stop starves long gestures.
            if !background { frame = rendered }
            if rendered.key.tile.contains(rendered.key.content) {
                overview = rendered
                if pendingOverview?.key.hasSameLayout(as: rendered.key) == true { pendingOverview = nil } } } } }
private extension CGImage { func cityRect(at origin: CGPoint, scale: CGFloat) -> CGRect { CGRect(origin: origin, size: CGSize(width: CGFloat(width) / scale, height: CGFloat(height) / scale)) } }
extension CGRect {
    func citySurface(at z: CGFloat = 0) -> Path { Path { $0.citySurface(self, at: z) } }
}
extension Path {
    mutating func citySurface(_ rect: CGRect, at z: CGFloat = 0) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { IsoProjection.project(x, y, z) }
        cityQuad(p(rect.minX, rect.minY), p(rect.maxX, rect.minY), p(rect.maxX, rect.maxY), p(rect.minX, rect.maxY)) }
    mutating func cityFill(_ points: [CGPoint]) {
        addLines(points)
        closeSubpath() }
    mutating func cityLine(_ p: CGPoint, _ q: CGPoint) {
        move(to: p)
        addLine(to: q) }
    mutating func cityQuad(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) {
        cityLine(a, b)
        addLine(to: c)
        addLine(to: d)
        closeSubpath() } }
func cityClosedPath(_ points: [CGPoint]) -> Path { Path { $0.cityFill(points) } }
fileprivate extension CityPixelGrid {
    func addGroundLine(_ marks: inout Path, from a: CGPoint, to b: CGPoint, width: CGFloat) {
        let dx = b.x - a.x, dy = b.y - a.y, major = max(abs(dx), abs(dy))
        guard major > 0 else { return }
        // addLine measures thickness along the minor axis, not perpendicular to the run.
        addLine(&marks, from: a, to: b, cells: max(1, Int((width * hypot(dx, dy) / major / pitch).rounded()))) }
    // The river banks and canyon approach are piecewise-linear projected contours.
    func groundOutline(_ polygon: Path, width: CGFloat) -> Path {
        var marks = Path(), start = CGPoint.zero, pen = CGPoint.zero
        func edge(to p: CGPoint) { addGroundLine(&marks, from: pen, to: p, width: width); pen = p }
        polygon.forEach { element in
            switch element {
            case let .move(to: p): (start, pen) = (p, p)
            case let .line(to: p): edge(to: p)
            case .closeSubpath: edge(to: start)
            default: break
            } }
        return marks } }
// Ground marks are anchored to the deposit, never to the viewport. Keep the low bed and its flecks in separate paint batches.
struct CityGround {
    var bed = Path(), flecks = Path()
    mutating func soil(_ p: CGPoint, _ r: CGFloat) {
        CityPixelGrid.detail.addDisc(&bed, at: p, rx: r, ry: r * 0.38, fringe: r > 1)
        CityPixelGrid.detail.addCell(&flecks, at: CGPoint(x: p.x + r * 0.33, y: p.y - min(0.7, r * 0.3)), cells: r > 1 ? 2 : 1) }
    mutating func moss(_ p: CGPoint, _ r: CGFloat, _ seed: Int) { let grid = CityPixelGrid.detail
        grid.addDisc(&bed, at: p, rx: r, ry: r * 0.43, fringe: true)
        if seed & 3 != 0 { for j in 0..<3 { let x = CGFloat(j - 1), q = CGPoint(x: p.x + x * r * 0.39, y: p.y + CGFloat(seed % 3 - j) * min(1, r * 0.3))
            grid.addLine(&flecks, from: q, to: CGPoint(x: q.x + x * min(1, r * 0.4), y: q.y - min(r, 1.3 + CGFloat(seed & 3) * 0.46))) } } }
    static let greens: [UInt32] = [0x657A42, 0x788F4A, 0x91A254, 0xA6AA65]
    static func clump(_ s: inout Voxels, _ x: Int, _ y: Int, _ z: Int, _ w: Int, _ d: Int, _ tint: UInt32, tuft: Int) {
        s.lay(.leaf(tint), (x + w / 5, y, z, w * 3 / 5, d, 1), (x, y + d / 4, z, w, d / 2, 1))
        if tuft > 0 { CityVoxelRuins.tuft(&s, x: x + w / 2, y: y + d / 2, z: z + 1, size: tuft) } }
    // Distances below the lip. Never carry a moss tongue or stone inclusion past the next landing.
    static func rim(_ seed: Int, drop: Int, green: Bool, _ paint: (Int, Int, Voxels.Paint) -> Void) {
        guard drop >= 6 else { return }
        if green { paint(4 + seed % 2, 3 + seed % 2, .leaf(seed & 2 == 0 ? 0x699043 : greens[0])) }
        let low = min(drop - 1, 12 + seed % 4), stone = (seed >> 6) % 3
        paint(low, min(low - 2, 3 + (seed >> 5) % 3), drop < 13 ? .init(0x555867, .slate) : .stone(stone == 0 ? 0xB19B79 : stone == 1 ? 0x716850 : 0x92856E)) }
    static func ripple(_ run: CGFloat, _ stroke: (CGFloat, CGFloat, CGFloat) -> Void) {
        stroke(0, 0, run); stroke(run * 0.68, run * 0.26, run * 0.52) } }
private struct CityGroundPlatePainter { typealias Style = CalmCityStyle
    typealias Iso = IsoProjection
    typealias Water = CityWaterline
    typealias Shore = CityShoreline
    typealias Life = CityRiverLife
    typealias Map = CityScape
    let request: CityGroundPlateRequest, context: CGContext, visible: CGRect, pixelScale: CGFloat
    let sky: CityPixelLighting.Sky
    var sample: CityPalette.Sample { sky.palette }
    /// Marks step on the texel lattice, coarsened to one device pixel when zoomed out so runs never drop out.
    private var lattice: CityPixelGrid { CityPixelGrid(pitch: max(CityPixelGrid.texel, 1 / pixelScale)) }
    var detail: CityDetail.Terrain { request.key.terrain }
    var grade: Grade { request.key.grade }
    var scape: CityScape { request.scape }
    var paths: CitySceneStaticPaths { request.staticPaths }
    var roadCondition: CityRoadCondition? { request.roadCondition }
    var chasm: CityBay? { paths.canyon?.bay }
    func night(_ token: RGB, _ attenuation: Double = 1) -> Color { request.unlit ? token.color : sky.surface(token, attenuation).color }
    private func paving(_ pigment: Int) -> Color { night(cityRGB(pigment)) }
    private func weathered(_ fresh: Int, _ worn: Int, _ amount: Float) -> Color {
        night(RGB.mix(cityRGB(fresh), cityRGB(worn), Double(amount))) }
    private static let meadow = cityRGB(0x639B47), washColors = [cityRGB(0x446B43), cityRGB(0x6F9650), cityRGB(0xA6BA68)]
    private static let grassColors = [0x3F7845, 0x81A84F, 0xA5BC5D, 0xDBA5B8, 0xDEBC6A, 0xECE3BC]
    private static func hash(_ seed: String) -> UInt { UInt(bitPattern: cityStableByteHash(seed)) }
    private func material(_ token: RGB) -> Color { request.unlit ? token.color : sky.surface(token, material: .stone).color }
    // Seed in world space so tiling and zoom cannot cause texture to swim.
    private func drawFieldParcels() {
        let bounds = paths.groundWorldBounds, world = visible.isInfinite ? bounds : Iso.groundWindow(visible)
        let parcels = world.cityInset(-3).intersection(bounds)
        guard !parcels.isEmpty else { return }
        var washes = [Path](repeating: Path(), count: Self.washColors.count)
        let wash = CityPixelGrid.detail
        forEachTurfCell(in: parcels, step: 2.35, cull: visible.cityInset(-12)) { x, y, seed, p in
            let drift = sin(x * 0.17 + sin(y * 0.19)) + sin(y * 0.13 - x * 0.09), tone = Int((drift + 2 + CGFloat(seed >> 60) / 8) / 2)
            let reach = 3.4 + CGFloat((seed >> 26) & 15) * 0.28, lift = 1.1 + CGFloat((seed >> 12) & 7) * 0.25
            let lean: CGFloat = seed & 8 == 0 ? -1 : 1
            guard paths.terrain.openness(x, y) * 256 > CGFloat(seed >> 48 & 255) else { return }
            wash.addWedge(&washes[tone], .init(x: p.x - reach, y: p.y - lean * lift), .init(x: p.x + reach * 0.35, y: p.y - lift * 0.85),
                          .init(x: p.x + reach, y: p.y + lean * lift), .init(x: p.x - reach * 0.3, y: p.y + lift * 0.7)) }
        let bladeWindow = world.cityInset(-2).intersection(bounds)
        var blades = [Path](repeating: Path(), count: Self.grassColors.count)
        let resolution = detail.ground
        if !bladeWindow.isEmpty {
            let step: CGFloat = resolution == .hidden ? 2.8 : resolution == .mark ? 1.4 : 1, grid = CityPixelGrid.detail
            forEachTurfCell(in: bladeWindow, step: step, cull: visible.cityInset(-7), grain: true) { x, y, seed, p in
                let site = CGPoint(x: x, y: y).citySquare(0.25)
                guard paths.terrain.elevation(x, y) == 0, !paths.groundCover.parcels.intersectsAny(site), chasm?.intersects(site) != true else { return }
                // The hills carry fewer, stouter tussocks: the painted grass thins out towards them.
                guard 0.25 + 0.75 * paths.terrain.openness(x, y) > CGFloat(seed >> 48 & 255) / 256 else { return }
                let height = (2 + CGFloat((seed >> 18) & 3)) * grid.pitch
                let left = CGPoint(x: p.x - height * 0.65, y: p.y - height * 0.68), right = CGPoint(x: p.x + height * 0.55, y: p.y - height * 0.8)
                let tip = CGPoint(x: p.x + height * 0.15, y: p.y - height)
                grid.addLine(&blades[0], from: p, to: left)
                if resolution != .hidden { grid.addLine(&blades[1], from: p, to: right) }
                grid.addLine(&blades[2], from: p, to: tip)
                if resolution != .hidden, (seed >> 22) % 13 == 3 {
                    grid.addCell(&blades[1], at: .init(x: p.x - grid.pitch, y: p.y - grid.pitch))
                    grid.addCell(&blades[1], at: .init(x: p.x + grid.pitch, y: p.y - grid.pitch))
                    grid.addCell(&blades[2], at: .init(x: p.x, y: p.y - 2 * grid.pitch)) } }
            // Same seeded bouquets at every zoom, with room between clusters for grass texture.
            forEachTurfCell(in: bladeWindow, step: 5.5, cull: visible.cityInset(-16)) { x, y, seed, _ in
                guard (seed >> 23) & 3 == 0, !paths.groundCover.woodland.intersectsAny(CGPoint(x: x, y: y).citySquare(1.5)) else { return }
                let flower = 3 + Int((seed >> 27) % 3)
                for i in 0..<6 {
                    let salt = seed >> (i * 7), wx = x + CGFloat(Int(salt & 15) - 7) * 0.20
                    let wy = y + CGFloat(Int((salt >> 4) & 15) - 7) * 0.18, site = CGPoint(x: wx, y: wy).citySquare(0.25)
                    guard paths.terrain.elevation(wx, wy) == 0, !paths.groundCover.parcels.intersectsAny(site), chasm?.intersects(site) != true else { continue }
                    let root = Iso.project(wx, wy), top = CGPoint(x: root.x, y: root.y - 1.8 - CGFloat(i & 1))
                    grid.addLine(&blades[0], from: root, to: top)
                    grid.addLine(&blades[flower], from: CGPoint(x: top.x - grid.pitch, y: top.y), to: CGPoint(x: top.x + grid.pitch, y: top.y))
                    grid.addCell(&blades[i.isMultiple(of: 3) ? 5 : flower], at: CGPoint(x: top.x, y: top.y - grid.pitch)) } } }
        clipped(CollectionOfOne(paths.ground)) {
            for i in washes.indices {
                fill(washes[i], night(request.unlit ? Self.washColors[i] : grade.vegetation(Self.washColors[i])).opacity(0.38 - 0.08 * grade.overcast))
            }
            for i in blades.indices {
                let pigment = grade.vegetation(cityRGB(Self.grassColors[i]))
                fill(blades[i], night(pigment).opacity(resolution == .hidden ? 0.52 : i < 3 ? 0.80 : 0.92))
            }
        }
    }
    private func forEachTurfCell(in bounds: CGRect, step: CGFloat, cull: CGRect, grain: Bool = false, _ paint: (CGFloat, CGFloat, UInt64, CGPoint) -> Void) {
        let firstColumn = Int(floor(bounds.minX / step)), lastColumn = Int(floor(bounds.maxX / step))
        for row in Int(floor(bounds.minY / step))...Int(floor(bounds.maxY / step)) { let rowSeed = UInt64(truncatingIfNeeded: row) &* 0x9E37_79B9_7F4A_7C15
            for column in firstColumn...lastColumn { let key = (UInt64(truncatingIfNeeded: column) &* 0xC2B2_AE3D_27D4_EB4F) ^ rowSeed
                let lo = (key ^ (key >> 30)) &* 0xBF58_476D_1CE4_E5B9, hi = (lo ^ (lo >> 27)) &* 0x94D0_49BB_1331_11EB, seed = hi ^ (hi >> 31)
                guard !grain || seed & 7 != 0 else { continue }
                let x = (CGFloat(column) + 0.08 + CGFloat(seed & 255) * (0.84 / 255)) * step, y = (CGFloat(row) + 0.08 + CGFloat((seed >> 8) & 255) * (0.84 / 255)) * step, p = Iso.project(x, y)
                if cull.contains(p) { paint(x, y, seed, p) } } } }
    func draw(snow: CGImage?) {
        // The engine's terrain is the turf, and it tints the leaves itself.
        if !request.unlit { fill(paths.ground, sky.surface(grade.vegetation(Self.meadow), material: .meadow).color) }
        drawFieldParcels()
        // The engine covers the channel with its own water; the banks and their plants still show.
        if visible.intersects(paths.river.boundingRect) { drawRiver() }
        drawRoadNetwork()
        drawCityDetail()
        drawTrails()
        drawHospitalAprons()
        if let snow, let field = request.snow {
            context.saveGState()
            context.clip(to: paths.ground)
            context.addPath(paths.ground.cgPath)
            context.addPath(paths.river.cgPath)
            context.clip(using: .evenOdd)
            let p = field.cell / CGFloat(CitySnowSnapshot.samples), origin = Iso.project(field.origin.x, field.origin.y)
            context.concatenate(CGAffineTransform(a: Iso.s * p, b: Iso.fy * p, c: -Iso.s * p, d: Iso.fy * p, tx: origin.x, ty: origin.y))
            context.draw(snow, in: CGRect(x: 0, y: 0, width: snow.width, height: snow.height))
            context.restoreGState()
        }
        // The old frame painted the airfield itself, under the landing pads. It is kept swept, so it lies over the snow.
        if request.unlit { drawAirfield() }
        if let canyon = paths.canyon, visible.intersects(canyon.opening.boundingRect) { drawWorksCanyon(canyon) } }
    /// Worn earth from the avenue to both crossings and along the far bank between them.
    private func drawTrails() { let crossings = chasm?.crossings ?? []
        guard let stone = crossings.first else { return }
        let grid = lattice; var earth = Path(), core = Path()
        func trail(_ a: CGPoint, _ b: CGPoint, bow: CGFloat, width: CGFloat) { let n = max(2, Int(a.cityDistance(b) / 0.8))
            for i in 0...n { let t = CGFloat(i) / CGFloat(n), h = Self.hash("trail-\(Int(a.x))-\(Int(b.y))-\(i)"), p = CGPoint(x: a.x + (b.x - a.x) * t - bow * sin(.pi * t), y: a.y + (b.y - a.y) * t + CGFloat(Int(h % 5) - 2) * 0.1)
                guard chasm?.contains(p) != true, !paths.groundCover.parcels.intersectsAny(p.citySquare(0.2)) else { continue }
                let r = width * (0.8 + CGFloat(h >> 4 & 7) * 0.05), at = Iso.project(p.x, p.y)
                grid.addDisc(&earth, at: at, rx: r * Iso.s * 1.3, ry: r * Iso.fy * 1.3, fringe: true); grid.addDisc(&core, at: at, rx: r * Iso.s * 0.8, ry: r * Iso.fy * 0.8) } }
        for c in crossings { trail(CGPoint(x: c.deck.maxX, y: c.deck.midY), CGPoint(x: CityBridge.centerX - 4, y: c.deck.midY), bow: 0, width: c.kind == .stone ? 1.5 : 0.7) }
        if let timber = crossings.last, crossings.count == 2 { trail(CGPoint(x: stone.deck.minX, y: stone.deck.midY), CGPoint(x: timber.deck.minX, y: timber.deck.midY), bow: 5, width: 0.7) }
        fill((earth, night(cityRGB(0x7E7A48)).opacity(0.8)), (core, night(cityRGB(0xA08A5E)).opacity(0.85))) }
    private func drawHospitalAprons() {
        let slab = paving(0xA9A396), yellow = night(cityRGB(0xF2C94C), 0.75), white = night(cityRGB(0xF7F5EF), 0.75)
        for site in request.hospitalSites {
            guard visible.intersects(site.apron.cityBox(0, 0).projectedBounds) else { continue }
            fill(site.apron.citySurface(), slab)
            var hatch = Path(), border = Path()
            for i in site.bays.indices { CityHospitalGround.bay(site.stall(i), hatch: &hatch, border: &border) }
            fill((hatch, yellow), (border, white))
        }
    }
    private func drawAirfield() { let apron = paths.airfield
        guard visible.intersects(apron.bounds) else { return }
        fill((apron.foot, night(cityRGB(0x47545E))), (apron.curb, night(cityRGB(0xCFD0BF))), (apron.concrete, night(cityRGB(0x979FA1))))
        fill((apron.joint, night(cityRGB(0x666F76)).opacity(0.55)), (apron.lane, night(cityRGB(0x7C868E))), (apron.guides, night(cityRGB(0xF4CB5D)))) }
    private func drawRoadNetwork() { let asphalt = paving(0x54585E), sidewalk = paving(0xB6B1A5), curb = paving(0xC8C2B5), curbLip = paving(0x98948B)
        let chippedConcrete = paving(0xA9A18C), chalkStone = paving(0xB8AB98), gold = paving(0xE0B652), marking = night(Style.paper, 0.75)
        let zebraOpacity = 0.85 - 0.25 * (request.unlit ? 0 : sample.night), joint = night(Style.ink).opacity(0.13), batches = roadCondition?.paint ?? paths.roadBatches, valley = chasm
        let roadPaint = valley == nil ? batches : batches.filter { $0.visible(above: valley) }
        for b in roadPaint {
            let t = Curve.ss(0.15, 0.35, b.wear)
            fill(b.paint.sidewalk, t == 0 ? sidewalk : t == 1 ? chippedConcrete : weathered(0xB6B1A5, 0xA9A18C, t)) }
        for batch in roadPaint { fill(batch.paint.sidewalkJoints, joint) }
        for b in roadPaint {
            let t = Curve.ss(0.025, 0.175, b.wear)
            fill((b.paint.curb, t == 0 ? curb : t == 1 ? chalkStone : weathered(0xC8C2B5, 0xB8AB98, t)), (b.paint.curbLip, curbLip)) }
        let track = night(cityRGB(0x54483B)), crack = night(cityRGB(0x42464B)), weed = night(grade.vegetation(Style.leafDeep))
        let mossInk = grade.vegetation(cityRGB(0x575B56))
        for batch in roadPaint {
            let stain = Double(Curve.ss(0, 0.15, batch.wear)), moss = Double(Curve.ss(0.15, 0.35, batch.wear))
            let dirt = Double(Curve.ss(0.35, 0.60, batch.wear))
            let paving = RGB.mix(cityRGB(0x54585E), cityRGB(0x636468), stain)
            let roadColor = night(RGB.mix(RGB.mix(paving, mossInk, moss), cityRGB(0x75664E), dirt))
            let p = batch.paint
            fill((p.asphalt, roadColor), (p.tracks, track), (p.cracks, crack))
            fill((p.weeds, weed), (p.rubble, chalkStone)) }
        let p = paths.parkingPaint
        if !p.curb.isEmpty {
            let planting = night(grade.vegetation(RGB.mix(Style.ground, Style.leafDeep, 0.26))), shadow = night(Style.ink).opacity(0.50)
            fill((p.curb, curb), (p.asphalt, asphalt), (p.planting, planting))
            fill(p.aprons, asphalt)
            fill((p.curbReturnFeet, curbLip), (p.curbReturns, curb))
            fill((p.lines, marking.opacity(0.32)), (p.stalls, marking.opacity(0.9)), (p.stopBases, shadow))
            fill((p.stopEnds, curbLip), (p.stopFronts, sidewalk), (p.stopTops, curb)) }
        let simplified = detail.overview
        if !simplified { drawParkingBays(marking) }
        for batch in roadPaint { let paint = batch.paint, fade = Double(1 - Curve.ss(0, 0.25, batch.wear)), solid = simplified || batch.layer == .country
            fill(solid ? paint.goldSolid : paint.goldDashes, gold.opacity(fade))
            if !solid { fill(paint.streetDashes, marking.opacity(0.6 * fade)) }
            fill(paint.zebra, marking.opacity(zebraOpacity * fade))
            if !simplified { fill(paint.stopBars, marking.opacity(min(1, zebraOpacity + 0.08) * fade)) } } }
    private func drawParkingBays(_ marking: Color) { var brackets = Path()
        let grid = lattice
        for spot in paths.placement.occupiedBays {
            let along = spot.heading, across = along.cityNormal
            func radius(_ axis: CGVector) -> CGFloat { (abs(axis.dx) * spot.footprint.width + abs(axis.dy) * spot.footprint.height) / 2 }
            let halfLength = radius(along) + 0.22, halfWidth = radius(across) + 0.06
            guard visible.intersects(spot.center.citySquare(halfLength + halfWidth).cityBox(0, 0).projectedBounds),
                  roadCondition?.asphalt.contains(spot.roadAccess.cityProjection) != false else { continue }
            func point(_ end: CGFloat, _ side: CGFloat) -> CGPoint { spot.center.cityShift(along, end).cityShift(across, side).cityProjection }
            for end in [-halfLength, halfLength] {
                grid.addGroundLine(&brackets, from: point(end, -halfWidth), to: point(end, halfWidth), width: 0.55)
                grid.addGroundLine(&brackets, from: point(end, 0), to: point(end > 0 ? end - 0.26 : end + 0.26, 0), width: 0.55) } }
        if !brackets.isEmpty { fill(brackets, marking.opacity(0.46)) } }
    private func drawWorksCanyon(_ canyon: CanyonTerrain) {
        // The engine has the canyon itself in stone and water. The rim along its top is paint on the meadow.
        if !request.unlit { drawCanyonFloor(canyon) }
        drawCanyonRim(canyon) }
    private func drawCanyonFloor(_ canyon: CanyonTerrain) {
        // Shallows glow because the sun reaches the sand. After dark only a running machine may light the water around it.
        let deep = CanyonArtwork.Tone.waterDeep.pigment(grade)
        let palette = CanyonArtwork.Tone.allCases.map { tone -> Color in
            let sunk = switch tone { case .waterShallows, .foam, .whitewater: 0.5; case .waterShelf, .waterJade: 0.62; case .waterMid: 0.3; default: 0.0 }
            return material(.mix(tone.pigment(grade), deep, sunk * sample.night)) }
        fill(canyon.opening, palette[CanyonArtwork.Tone.basalt.rawValue])
        clipped(CollectionOfOne(canyon.opening)) { for layer in canyon.paint.layers { fill(layer.path, palette[layer.tone.rawValue]) }
            let frost = max(grade.snow, Curve.ss(0.35, 0.9, grade.chill))
            if frost > 0.05 { fill(canyon.paint.iceSheet, material(cityRGB(0xDCEAF2)).opacity(0.85 * frost)) } } }
    private func drawCanyonRim(_ canyon: CanyonTerrain) {
        // One pale lip along the cliff top keeps the coastline legible from afar and after dark.
        let lip = RGB.mix(cityRGB(0xD9CDA6), cityRGB(0xF1F6FB), grade.snow), width = max(1.1, 1.5 / pixelScale)
        // The channel opens into the river, so no lip runs across its mouth.
        context.saveGState()
        context.addRect(canyon.opening.boundingRect.union(paths.river.boundingRect).cityInset(-20)); context.addPath(paths.river.cgPath); context.clip(using: .evenOdd)
        fill(lattice.groundOutline(canyon.opening, width: width), night(lip, 0.72).opacity(0.85))
        context.restoreGState()
        if let gate = scape.worksGate, let bank = canyon.bay.contour.lazy.filter({ abs($0.y - gate.y) < 6 }).map(\.x).min(), bank < gate.x + 14 {
            let lip = bank, y = gate.y - 2, edge = min(gate.x - 1.8, lip), rim = gate.y - 2.6
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { Iso.project(x, y, 0.04) }
            let ledge = cityClosedPath([p(edge, y + 0.25), p(lip + 4.9, y), p(lip + 4, rim - 0.05), p(lip + 0.6, rim - 0.28), p(edge - 0.2, y + 1.8)])
            let lineWidth: CGFloat = 0.65, extent = ledge.boundingRect.cityInset(-5 * lineWidth)
            guard visible.intersects(extent) else { return }
            var clipped = false
            // This overpaint follows the canyon pass; keep its approach trim off the hospital lot.
            for site in request.hospitalSites where extent.intersects(site.bounds.cityBox(0, 0).projectedBounds) {
                if !clipped { context.saveGState(); clipped = true }
                context.addRect(extent)
                context.addPath(site.bounds.citySurface().cgPath)
                context.clip(using: .evenOdd)
            }
            fill(ledge, material(Self.pebbleLight))
            fill(lattice.groundOutline(ledge, width: lineWidth), material(Self.bankSlateWet).opacity(0.55))
            if clipped { context.restoreGState() } } }
    private static let bankTurf = cityRGB(0x628046), bankClay = cityRGB(0xB2804A), bankClayDark = cityRGB(0x92643A)
    private static let bankSlate = cityRGB(0x545A68), bankSlateWet = cityRGB(0x3A4050), stormSilt = cityRGB(0x5C6264)
    private static let waterShelf = cityRGB(0x56ADAE), waterMid = cityRGB(0x2B7C99), waterDeep = cityRGB(0x205370)
    private static let waterFoam = cityRGB(0xE0F0EA), beachSand = cityRGB(0xD6C092), beachSandWet = cityRGB(0xAA9672)
    private static let pebble = cityRGB(0x928A7E), pebbleLight = cityRGB(0xC6BEAC)
    private static let islandSoil = cityRGB(0x7C5A3C), islandTurf = cityRGB(0x84A05C), islandTurfLight = cityRGB(0xA0B86E)
    private typealias Station = CityScape.RiverStation
    private static func lateral(_ p: Station, _ t: CGFloat) -> CGFloat { p.west + (p.east - p.west) * t }
    private static let middleChannel = Shore.bank(Water.surfaceZ, { lateral($0, 0.22) }, { lateral($0, 0.78) })
    private static let deepChannel = Shore.bank(Water.surfaceZ, { lateral($0, 0.30) }) { p in
        let lens = Map.riverIslandHalfLens(p.s), core = lateral(p, 0.70)
        return lens > 0 ? max(lateral(p, 0.31), min(core, Map.riverIslandLateral - lens - 2.4)) : core }
    private static let beach = Shore.bank(0, to: Water.surfaceZ, \.east) { $0.east - Shore.bevelRun }
    private enum RiverPlant { case none, exposed, snowBearing }
    private typealias RiverInk = (token: RGB, attenuation: Double, alpha: Double, plant: RiverPlant)
    private typealias RiverTile = (path: Path, ink: RiverInk)
    private struct RiverPass: Sendable { let clips: [Path], tiles: [RiverTile], stormWash: Bool }
    // Bake geometry and clipping once. Weather and lighting remain per-frame.
    private static let riverArt: [RiverPass] = {
        let river = Shore.rockyOpening, surfaceZ = Water.surfaceZ, fz = Iso.fz, grid = CityPixelGrid.detail
        var passes: [RiverPass] = [], tiles: [RiverTile] = []
        func commit(_ clips: [Path] = [], wash: Bool = true) {
            passes.append(.init(clips: clips, tiles: tiles, stormWash: wash))
            tiles = [] }
        func tone(_ token: RGB, _ attenuation: Double = 1, alpha: Double = 1, plant: RiverPlant = .none) -> RiverInk {
            (token, attenuation, alpha, plant)
        }
        func fill(_ path: Path, _ ink: RiverInk) { tiles.append((path, ink)) }
        func speckle(_ salt: String, count: Int, _ draw: (Station, UInt) -> Void) { for station in Map.riverStations { let seed = Int(station.s * 600)
                for i in 0..<count { draw(station, Self.hash("\(salt)-\(seed)-\(i)")) } } }
        let clayTop = river.offsetBy(dx: 0, dy: -Water.turfZ * fz), slateTop = river.offsetBy(dx: 0, dy: -Water.clayZ * fz), surface = river.offsetBy(dx: 0, dy: Water.screenDrop)
        fill(river, tone(Self.bankTurf, plant: .exposed))
        fill(clayTop, tone(Self.bankClay))
        fill(slateTop, tone(Self.bankSlate))
        for (rim, ink) in [(clayTop, Self.bankClayDark), (slateTop, Self.bankSlateWet)] { fill(grid.groundOutline(rim, width: 0.5), tone(ink)) }
        var clayGrit = Path(), slateGrit = Path()
        speckle("bank-grit", count: 3) { station, hash in
            let along = CGFloat(hash % 97) / 97 * 1.9, p = Map.riverPoint(station.s, lateral: station.west), clay = (hash >> 8) % 2 == 0
            let z = clay ? Water.turfZ - 0.05 - CGFloat((hash >> 10) % 3) * 0.05
                         : Water.clayZ - 0.05 - CGFloat((hash >> 10) % 3) * 0.04
            let point = Iso.project(p.x - along * 0.5, p.y + along * 0.5, z)
            let width = grid.snap(1 + CGFloat((hash >> 12) % 2)), rect = grid.rect(point.x - 0.5, point.y, width, grid.pitch)
            if clay { clayGrit.addRect(rect) } else { slateGrit.addRect(rect) } }
        fill(clayGrit, tone(Self.bankClayDark))
        fill(slateGrit, tone(Self.bankSlateWet))
        commit([river])
        let shelf = tone(Self.waterShelf, 0.95), mid = tone(Self.waterMid)
        for (face, ink) in [(surface, shelf), (Self.middleChannel, mid), (Self.deepChannel, tone(Self.waterDeep)), (Shore.islandLens(expand: 2.3, z: surfaceZ), mid),
                            (Shore.islandLens(expand: 1.4, z: surfaceZ), shelf)] { fill(face, ink) }
        var glints = Path()
        speckle("water-glint", count: 4) { station, hash in
            let fraction = 0.12 + CGFloat(hash % 89) / 89 * 0.76, p = Map.riverPoint(station.s + CGFloat((hash >> 8) % 7) * 0.002, lateral: Self.lateral(station, fraction))
            let point = Iso.project(p.x, p.y, surfaceZ)
            glints.addRect(grid.rect(point.x, point.y, grid.snap(1 + CGFloat((hash >> 12) % 3)), grid.pitch)) }
        fill(glints, tone(Self.waterFoam, 0.75, alpha: 0.32))
        let foam = tone(Self.waterFoam, 0.7, alpha: 0.85)
        var froth = Path()
        for (index, station) in Map.riverStations.enumerated() { let edge = Iso.project(station.x + station.west, station.y, surfaceZ)
            grid.addCell(&froth, at: edge, cells: index.isMultiple(of: 3) ? 2 : 1)
            let lens = Map.riverIslandHalfLens(station.s)
            if lens > 0 { let radius = lens + Shore.islandSandStep
                for offset in [-radius, radius] { let x = station.x + Map.riverIslandLateral + offset
                    grid.addCell(&froth, at: Iso.project(x, station.y, surfaceZ), cells: 2) } } }
        fill(froth, foam)
        commit([river, surface])
        let run = Shore.bevelRun
        fill(Self.beach, tone(Self.beachSand))
        var beach = CityGround()
        speckle("bevel-pebble", count: 5) { station, hash in
            let t = CGFloat(hash % 61) / 61, p = Map.riverPoint(station.s + CGFloat((hash >> 6) % 9) * 0.0018, lateral: station.east - run * t)
            beach.soil(Iso.project(p.x, p.y, surfaceZ * t), 0.47 + CGFloat((hash >> 10) % 3) * 0.08) }
        fill(beach.bed, tone(Self.pebble)); fill(beach.flecks, tone(Self.pebbleLight))
        commit([river])
        // The flat snow pass cuts out the river, including the island inside it.
        let steps: [(width: CGFloat, z: CGFloat, wall: RiverInk, top: RiverInk)] = [
            (Shore.islandSandStep, Shore.islandSandTopZ, tone(Self.beachSandWet), tone(Self.beachSand)),
            (Shore.islandSoilStep, Shore.islandSoilTopZ, tone(Self.bankClay), tone(Self.islandSoil)),
            (0, 0, tone(Self.bankTurf, plant: .exposed), tone(Self.islandTurf, plant: .snowBearing))]
        var bottom = Water.surfaceZ
        for (width, top, wall, cap) in steps { let count = max(1, Int(ceil((top - bottom) * Iso.fz * 2)))
            let riser = Path { for index in 0..<count { let z = bottom + (top - bottom) * CGFloat(index) / CGFloat(count)
                $0.addPath(Shore.islandLens(expand: width, z: z)) } }
            fill(riser, wall)
            fill(Shore.islandLens(expand: width, z: top), cap)
            bottom = top }
        fill(Shore.islandLens(expand: -0.9, z: 0), tone(Self.islandTurfLight, alpha: 0.55, plant: .snowBearing))
        commit()
        let rippleWindows: [(s0: CGFloat, s1: CGFloat, f0: CGFloat, f1: CGFloat)] = [
            (0.13, 0.30, -0.65, -0.30), (0.36, 0.41, -0.45, 0.45), (0.62, 0.67, -0.45, 0.45), (0.78, 0.82, -0.45, 0.45), (0.83, 0.89, 0.25, 0.70)]
        let ripple = tone(RGB.mix(Style.water, Style.paper, 0.55), alpha: 0.68), brightFoam = tone(RGB.mix(Style.water, Style.paper, 0.80), alpha: 0.72)
        var midStreaks = Path(), foamStreaks = Path()
        for index in 0..<18 { let hash = Self.hash("ripple-\(index)"), window = rippleWindows[index % rippleWindows.count], s = window.s0 + (window.s1 - window.s0) * CGFloat(hash % 89) / 89
            let fraction = window.f0 + (window.f1 - window.f0) * CGFloat((hash >> 8) % 71) / 71, width = fraction < 0 ? Map.riverHalfWidth(s) : Map.riverEastBank(s)
            let p = Map.riverPoint(s, lateral: fraction * (width - 1.2)), point = Iso.project(p.x, p.y, surfaceZ)
            let segW = 2 + CGFloat((hash >> 16) % 2), height = 2 * grid.pitch
            CityGround.ripple(segW * 2) { dx, dy, w in midStreaks.addRect(grid.rect(point.x - segW + dx, point.y - dy, grid.snap(w), height)) }
            if index % 2 == 0 { foamStreaks.addRect(grid.rect(point.x - segW * 0.5, point.y, grid.snap(segW), height)) } }
        fill(midStreaks, ripple); fill(foamStreaks, brightFoam)
        for index in 0..<8 { let hash = Self.hash("lily-\(index)"), station = CGFloat(hash % 83), offset = CGFloat((hash >> 8) % 5), range = Map.riverIslandRange, island = index.isMultiple(of: 2)
            let s = island ? range.lowerBound + (range.upperBound - range.lowerBound) * station / 83 : 0.83 + 0.06 * station / 83
            let lateral = island ? Map.riverIslandLateral + Map.riverIslandHalfLens(s) + 1.4 + offset * 0.35
                                 : Map.riverEastBank(s) * (0.35 + offset * 0.08)
            let world = Map.riverPoint(s, lateral: lateral)
            guard !Life.isNearBridge(x: world.x, y: world.y) else { continue }
            let point = Iso.project(world.x, world.y, surfaceZ)
            fill(lily(at: point, rx: 2.6, ry: 1.5), tone(Style.leafDeep, plant: .exposed))
            fill(lily(at: point, rx: 1.6, ry: 1), tone(Style.leaf, plant: .exposed))
            if hash % 3 == 0 { fill(lily(at: point, rx: 0.8, ry: 0.8), tone(Style.blossom, plant: .exposed)) } }
        let unit = Life.unit, padZ = surfaceZ + 0.02
        let padColor = tone(RGB.mix(Style.leaf, Style.water, 0.25), 0.8, plant: .exposed)
        let blossomColor = tone(Style.blossom, 0.8, plant: .exposed)
        for station in Life.stations { let hash = station.hash
            guard hash % 6 < 3 else { continue }
            let count = 2 + Int((hash >> 6) % 3), baseLateral = Life.openLateral(s: station.s, hash: hash)
            for pad in 0..<count { let padHash = Self.hash("river-life-\(station.index)-pad-\(pad)"), lateral = baseLateral + (CGFloat((padHash >> 4) % 61) / 61 - 0.5) * 1.6
                let along = (CGFloat((padHash >> 10) % 61) / 61 - 0.5) * 1.8, width = (0.3 + CGFloat((padHash >> 16) % 41) / 41 * 0.2) * unit
                let world = Map.riverPoint(station.s, lateral: lateral), y = world.y + along
                guard !Life.isNearBridge(x: world.x, y: y) else { continue }
                let point = Iso.project(world.x, y, padZ)
                fill(lily(at: point, rx: width / 2, ry: width * 0.31), padColor)
                if padHash % 5 == 0 { let dot = 0.12 * unit
                    fill(lily(at: point, rx: dot / 2, ry: dot * 0.31), blossomColor) } } }
        commit([river, surface], wash: false)
        var footprints = Path(), facets = Path(), caps = Path(), seams = Path(), lichen = CityGround()
        func stone(_ s: CGFloat, _ lateral: CGFloat, _ z: CGFloat, _ seed: UInt) {
            let p = Map.riverPoint(s, lateral: lateral)
            guard Shore.isClear(x: p.x, y: p.y, radius: 0.65) else { return }
            let root = Iso.project(p.x, p.y, z), w = 1.5 + CGFloat(seed % 17) * 0.19, h = (0.33 + CGFloat((seed >> 6) % 5) * 0.055) * w
            let top = CGPoint(x: root.x - 0.23 * w, y: root.y - h), rise = h * 0.76
            grid.addDisc(&footprints, at: root, rx: w + 0.45, ry: h, fringe: true)
            grid.addDisc(&facets, at: CGPoint(x: root.x, y: root.y - rise * 0.51), rx: w, ry: h)
            grid.addDisc(&caps, at: top, rx: w * 0.74, ry: rise)
            grid.addLine(&seams, from: CGPoint(x: top.x - w * 0.5, y: top.y), to: CGPoint(x: top.x + w * 0.19, y: top.y - rise * 0.44))
            if (seed >> 10) % 3 == 0 { lichen.moss(CGPoint(x: top.x + w * 0.37, y: top.y + rise * 0.42), w * 0.33, Int(seed & 255)) } }
        for mark in Life.stations where mark.s > 0.015 && mark.s < 0.99 {
            let s = mark.s, seed = mark.hash, half = Map.riverHalfWidth(s), east = Map.riverEastBank(s)
            stone(s, -half + CGFloat(seed % 9) * 0.08, Water.turfZ, seed)
            stone(s + 0.004, east - 0.14 - CGFloat((seed >> 6) % 9) * 0.14, Water.turfZ, seed >> 10)
            if seed % 3 == 0 { stone(s + 0.009, -half + 0.61, Water.clayZ, seed >> 9) } }
        for i in 0..<13 { let s = Map.riverIslandRange.lowerBound + CGFloat(i) * 0.0075, w = Map.riverIslandHalfLens(s) + Shore.islandSandStep * 0.54
            for side: CGFloat in [-1, 1] { stone(s, Map.riverIslandLateral + side * w, Shore.islandSandTopZ, Self.hash("islet-rock-\(i)-\(side)")) } }
        for (path, color) in [(footprints, 0x2A4947), (facets, 0x53616A), (caps, 0x7F8D87), (seams, 0xBFC3AB)] {
            fill(path, tone(cityRGB(color))) }
        fill(lichen.bed, tone(cityRGB(0x5E963F), plant: .snowBearing))
        fill(lichen.flecks, tone(cityRGB(0x96AB5B), plant: .snowBearing))
        commit()
        return passes }()
    private func clipped(_ clips: some Collection<Path>, draw: () -> Void) { if clips.isEmpty { return draw() }
        context.saveGState()
        for clip in clips { context.clip(to: clip) }
        draw()
        context.restoreGState() }
    private func drawRiver() {
        for pass in Self.riverArt {
            clipped(pass.clips) {
                for (path, ink) in pass.tiles {
                    var token = ink.token
                    if ink.plant != .none { token = grade.vegetation(token, top: ink.plant == .snowBearing) }
                    if pass.stormWash { token = .mix(token, Self.stormSilt, 0.3 * grade.overcast) }
                    let color = night(token, ink.attenuation)
                    fill(path, ink.alpha == 1 ? color : color.opacity(ink.alpha))
                }
            }
        }
    }
    private static func lily(at point: CGPoint, rx: CGFloat, ry: CGFloat) -> Path { Path { CityPixelGrid.detail.addDisc(&$0, at: point, rx: rx, ry: ry) } }
    private func drawCityDetail() { guard detail.ground == .full else { return }
        let asphalt = roadCondition?.asphalt ?? paths.asphalt
        let manholeInk = night(Style.ink).opacity(0.46), grate = night(Style.paper).opacity(0.19)
        clipped(CollectionOfOne(asphalt)) {
            for road in scape.roadNetwork.segments where road.marking == .street && road.visible(above: chasm) { let a = road.a, b = road.b, length = a.cityDistance(b)
                guard length > 4 else { continue }
                let point = a.cityMid(b).cityShift(a.cityUnit(to: b).cityNormal, road.half * 0.5), mid = point.cityProjection
                guard visible.contains(mid), asphalt.contains(mid) else { continue }
                let side: CGFloat = 0.26
                fill(point.citySquare(side / 2).citySurface(), manholeInk)
                for i: CGFloat in [-1, 1] { let y = point.y + i * side / 5, width = side * 0.31
                    paintLine(Iso.project(point.x - width, y), Iso.project(point.x + width, y), color: grate, width: 0.4) } } } }
    private typealias Coat = (Path, Color)
    private func fill(_ a: Coat, _ b: Coat, _ c: Coat? = nil) {
        fill(a.0, a.1)
        fill(b.0, b.1)
        if let c { fill(c.0, c.1) } }
    private func fill(_ path: Path, _ color: Color) { context.fill(path, with: .color(color)) }
    private func paintLine(_ a: CGPoint, _ b: CGPoint, color: Color, width: CGFloat) {
        let grid = lattice, padding = width + grid.pitch
        let bounds = CGRect(x: min(a.x, b.x) - padding, y: min(a.y, b.y) - padding,
                            width: abs(a.x - b.x) + 2 * padding, height: abs(a.y - b.y) + 2 * padding)
        guard visible.intersects(bounds) else { return }
        fill(Path { grid.addGroundLine(&$0, from: a, to: b, width: width) }, color) } }
struct CanyonArtwork: Sendable {
    enum Tone: Int, CaseIterable, Sendable { case waterAbyss, waterDeep, waterMid, waterJade, waterShelf, waterShallows, foam, whitewater
        case shale, slate, basalt, amber, damp, cleft, gravel, quartz
        case moss, grass, grassLight, coniferDark, conifer, coniferTip, trunk, coniferCap
        private static let mossInk = cityRGB(0x6C7F50), coniferInk = cityRGB(0x4C6F47)
        private static let minerals = [
            0x20697F, 0x257589, 0x297F90, 0x2D8A97, 0x45A9A8, 0x8AD0C4, 0xBFE6DC, 0xE4F4EC, 0x6F6F72, 0x595F69, 0x49505C, 0x8B7C63, 0x4B6765, 0x37404A, 0x8B8D71, 0xB5AC8F
        ].map(cityRGB)
        func pigment(_ grade: Grade) -> RGB {
            switch self {
            case .moss: grade.vegetation(Self.mossInk, top: true)
            case .grass: grade.vegetation(cityRGB(0x829352), top: true)
            case .grassLight: grade.vegetation(cityRGB(0xA2AC6A), top: true)
            case .coniferDark: grade.vegetation(cityRGB(0x305041))
            case .conifer, .coniferCap: grade.vegetation(Self.coniferInk, top: self == .coniferCap)
            case .coniferTip: grade.vegetation(cityRGB(0x759052), top: true)
            case .trunk: cityRGB(0x50433B)
            // Cold water goes to slate; snowpack weather freezes the shelf along the bank first.
            case .waterAbyss, .waterDeep, .waterMid, .waterJade: .mix(Self.minerals[rawValue], cityRGB(self == .waterAbyss ? 0x2D4860 : 0x35536B), 0.82 * max(grade.chill, grade.snow))
            case .waterShelf: .mix(Self.minerals[rawValue], cityRGB(0x5F86A0), 0.85 * grade.snow)
            case .waterShallows: .mix(Self.minerals[rawValue], cityRGB(0xB9CBD8), 0.92 * grade.snow)
            default: Self.minerals[rawValue]
            }
        }
    }
    let layers: [(tone: Tone, path: Path)], water: Path, waterBounds: CGRect, lightTerrain: CityPixelLighting.SurfaceField
    /// What stands on the ledges, for the voxel engine. The rock itself is its ground.
    struct Growth { enum Kind { case boulder(moss: Bool), shrub, pine }
        let kind: Kind, foot: CityWorldAnchor, width, height: CGFloat }
    private(set) var growths: [Growth] = []
    /// White water and ice of the channel, by square of ground. The engine's own water is one smooth sheet per pool.
    struct Solid { let low, high: SIMD3<Float>, tone: Tone }
    typealias Tiles = [(key: SIMD2<Int>, solids: [Solid])]
    private(set) var whiteTiles: Tiles = [], iceTiles: Tiles = [], iceSheet = Path()
    static let tile: Float = 16
    private var floor: [Tone] = [], east: CityCellAxis, south: CityCellAxis
    /// What the ground is made of here, under the water too.
    func tone(at p: CGPoint) -> Tone { let i = east.cell(p.x), j = south.cell(p.y)
        return i >= 0 && j >= 0 && i < east.count && j < south.count ? floor[j * east.count + i] : .slate }
    // A paint layer and its lighting receivers share one quarter-height and palette key.
    private struct Stamp { let tone: Tone
        var path = Path(), receivers: [CityPixelLighting.Surface] = []
        mutating func append(_ shape: Path, _ receiver: [CityWorldAnchor]?) {
            path.addPath(shape)
            if let receiver { receivers.append(CityPixelLighting.Surface(receiver)) } } }
    init(grid: CanyonGrid, bay: CityBay, sites: [LandingSite]) {
        let east = grid.east, south = grid.south, columns = east.count, rows = south.count, dx = east.pitch, dy = south.pitch, opening = bay.opening
        func waterline(_ i: Int, _ j: Int) -> CGFloat { bay.water(i, j) ?? 0 }
        /// The top of whatever stands here: meadow, rock or water.
        func top(_ i: Int, _ j: Int) -> CGFloat { bay.water(i, j).map { max($0, bay.holds(i, j) ? grid.elevation(i, j) : $0) } ?? 0 }
        var stamps: [Int: Stamp] = [:], surface = Path(), occluders = Path()
        var growths: [Growth] = [], floor = [Tone](repeating: .slate, count: columns * rows)
        var white: [Solid] = [], ice: [Solid] = []
        func solid(_ x0: CGFloat, _ y0: CGFloat, _ z0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ z1: CGFloat, _ tone: Tone) {
            white.append(.init(low: .init(Float(x0), Float(y0), Float(z0)), high: .init(Float(x1), Float(y1), Float(z1)), tone: tone)) }
        // Path subtraction is superlinear. Only faces whose projection can cross the river may join it.
        let bin: CGFloat = 16
        var riverBins = Set<SIMD2<Int>>()
        func bins(_ r: CGRect) -> (x: ClosedRange<Int>, y: ClosedRange<Int>) {
            (Int((r.minX / bin).rounded(.down))...Int((r.maxX / bin).rounded(.down)), Int((r.minY / bin).rounded(.down))...Int((r.maxY / bin).rounded(.down))) }
        for j in 0..<rows { for i in 0..<columns where grid.elevation(i, j) < waterline(i, j) {
            let level = waterline(i, j), cell = CGRect(x: east.position(i), y: south.position(j), width: dx, height: dy), span = bins(cell.cityBox(level, level).projectedBounds)
            for x in span.x { for y in span.y { riverBins.insert(.init(x, y)) } } } }
        func crossesRiver(_ shape: Path) -> Bool { let span = bins(shape.boundingRect)
            return span.x.contains { x in span.y.contains { riverBins.contains(.init(x, $0)) } } }
        let paletteStride = Tone.allCases.count, strata: [CGFloat] = [-16, -14, -12, -10, -9, -7.5, -6, -4.5, -3, -1.5, 0]
        func add(_ points: [CGPoint], at level: CGFloat, tone: Tone, occludes: Bool = false, wet: Bool = false, receiver: [CityWorldAnchor]? = nil) {
            let key = Int((level * 4).rounded()) * paletteStride + tone.rawValue, shape = cityClosedPath(points)
            stamps[key, default: Stamp(tone: tone)].append(shape, receiver)
            if occludes, crossesRiver(shape) { occluders.addPath(shape) }
            if wet { surface.addPath(shape) } }
        // Unlit faces are plants. Their thin crowns may take an island's shadow; cutting each one out is not worth its cost.
        func addFace(_ vertices: [CityWorldAnchor], at level: CGFloat, tone: Tone, wet: Bool = false, lit: Bool = true) {
            add(vertices.map(\.cityProjected), at: level, tone: tone, occludes: !wet && lit, wet: wet, receiver: lit ? vertices : nil) }
        func roll(_ i: Int, _ j: Int) -> Int { let i = i - bay.shift.x, j = j - bay.shift.y, hash = (i &* 104729) ^ (j &* 7919) ^ ((i + j) &* 127)
            return (hash ^ (hash >> 9)) & 1023 }
        func inundated(_ i: Int, _ j: Int) -> Bool { bay.water(i, j).map { !bay.holds(i, j) || grid.elevation(i, j) < $0 } ?? false }
        func ground(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ d: CGFloat, _ z: CGFloat) -> [CityWorldAnchor] {
            [.init(x: x, y: y, z: z), .init(x: x + w, y: y, z: z), .init(x: x + w, y: y + d, z: z), .init(x: x, y: y + d, z: z)] }
        // A geological course crosses adjacent cells at one elevation. Each
        // course is 2–4 half-unit steps thick; neither pigment nor the rim
        // projection depends on which side of the cell emitted the face.
        func face(_ x: CGFloat, _ y: CGFloat, _ ex: CGFloat, _ ey: CGFloat, _ low: CGFloat, _ high: CGFloat) {
            var bottom = low
            let east = x == ex
            for seam in strata where seam > bottom {
                let top = min(high, seam)
                let color: Tone = switch seam {
                case 0, -6, -12: east ? .slate : .basalt
                case -3, -10: east ? .gravel : .amber
                case ...(-15): .damp
                default: east ? .shale : .slate
                }
                let rim = top == 0, reach = rim ? CityScale.world(1) : 0
                let ax = x + (east ? reach : 0), ay = y + (east ? 0 : reach)
                let bx = ex + (east ? reach : 0), by = ey + (east ? 0 : reach)
                let a = CityWorldAnchor(x: ax, y: ay, z: top), b = CityWorldAnchor(x: bx, y: by, z: top)
                let c = CityWorldAnchor(x: bx, y: by, z: bottom), d = CityWorldAnchor(x: ax, y: ay, z: bottom)
                addFace(east ? [b, a, d, c] : [a, b, c, d], at: top, tone: color)
                if rim {
                    // Extend the sod across the full edge, supported by the
                    // attached course. Only horizontal surfaces grow moss.
                    addFace(ground(x, y, east ? reach : dx, east ? dy : reach, top), at: top, tone: .moss)
                }
                bottom = top
                if top >= high { break }
            }
        }
        // Chamfer distance to the nearest bank or site shoal, in cells. Every island sits in its own bright ring of shallows.
        var shore = [CGFloat](repeating: 0, count: columns * rows)
        for j in 0..<rows { for i in 0..<columns where bay.holds(i, j) && inundated(i, j) && grid.elevation(i, j) < waterline(i, j) - CityChannel.depth + 0.3 { shore[j * columns + i] = .greatestFiniteMagnitude } }
        cityChamfer(&shore, columns, rows)
        // Cells since the water last fell, up to six: white where it lands, streaked where it runs out.
        var churn = [UInt8](repeating: 9, count: columns * rows), front: [Int] = []
        for j in 1..<rows - 1 { for i in 1..<columns - 1 { guard let own = bay.pool(i, j), inundated(i, j) else { continue }
            if [(i - 1, j), (i + 1, j), (i, j - 1), (i, j + 1)].contains(where: { a, b in inundated(a, b) && waterline(a, b) > waterline(i, j) && (bay.pool(a, b) ?? 0) < own }) { churn[j * columns + i] = 0; front.append(j * columns + i) } } }
        for step in UInt8(1)...6 { var next: [Int] = []
            for k in front { for n in [k - 1, k + 1, k - columns, k + columns] where churn[n] == 9 && bay.pool(n % columns, n / columns) == bay.pool(k % columns, k / columns) && inundated(n % columns, n / columns) { churn[n] = step; next.append(n) } }
            front = next }
        /// White water gathers in drifts several strides wide; between them the current runs smooth over the same steps.
        func drift(_ x: CGFloat, _ y: CGFloat) -> CGFloat { sin(x * 0.34 + 1.7 * sin(y * 0.19)) + 0.8 * sin(y * 0.41 - x * 0.23 + 0.6) }
        func category(_ i: Int, _ j: Int, _ h: CGFloat) -> Tone {
            if let pool = bay.pool(i, j) { let u = CGFloat(i - bay.shift.x), v = CGFloat(j - bay.shift.y), grain = sin(u * 1.31 + 1.7 * sin(v * 0.77)) + 0.7 * sin(v * 1.93 - u * 0.61)
                guard h < waterline(i, j) else { return h - waterline(i, j) < 0.8 ? .damp : grain > 0.7 && h > -9 ? .moss : grain > -0.3 ? .slate : .basalt }
                let fell = churn[j * columns + i]
                // White only where the fall lands, broken by tongues of green; then a few streaks.
                if fell < 5, drift(east.position(i), south.position(j)) > 0.35 + CGFloat(fell) * 0.12, grain > CGFloat(fell) * 0.55 - 0.45 { return fell < 2 && grain > 0.35 ? .whitewater : .foam }
                let depth = shore[j * columns + i] + 0.6 * grain
                // The upper reach is the river still, and as dark; the rapids turn to the bay's green.
                if pool < 4 { return depth < 1.2 ? .waterShelf : depth < 3 ? .waterMid : depth < 5.5 ? .waterDeep : .waterAbyss }
                return depth < 1.2 ? .waterShallows : depth < 2.4 ? .waterShelf : depth < 5 ? .waterJade : .waterMid }
            if h < waterline(i, j) {
                let u = CGFloat(i - bay.shift.x), v = CGFloat(j - bay.shift.y), bar = 0.9 * sin(u * 0.13 + 1.6 * sin(v * 0.071)) + 0.7 * sin(v * 0.17 - u * 0.05)
                let depth = shore[j * columns + i] + bar
                return depth < 1.6 ? .waterShallows : depth < 3.6 ? .waterShelf : depth < 7 ? .waterJade : {
                    // Broad, slow basins of depth; open water is never one flat fill.
                    let x = u * 0.043, y = v * 0.043, basin = sin(x + 1.7 * sin(y * 0.9)) + 0.8 * sin(y * 1.7 - x * 0.6) + 0.35 * sin((u + v) * 0.19) + (depth - 12) * 0.05
                    return basin > 0.75 ? .waterAbyss : basin > -0.25 ? .waterDeep : .waterMid }() }
            let green = sin(CGFloat(i - bay.shift.x) * 0.19 + CGFloat(j - bay.shift.y) * 0.31) + sin(CGFloat(j - bay.shift.y) * 0.16 - CGFloat(i - bay.shift.x) * 0.37)
            if h > -16.15 && green > -0.74 { return green > 0.12 ? .grass : .moss }
            if h > -11 && roll((i - bay.shift.x) / 3 + bay.shift.x, (j - bay.shift.y) / 3 + bay.shift.y) % 7 == 0 { return .amber }
            return h < -16.85 ? .damp : .gravel }
        /// Falling water: three uneven strands to a cell, the lower half thrown a little forward.
        func fall(_ x: CGFloat, _ y: CGFloat, _ ex: CGFloat, _ ey: CGFloat, _ low: CGFloat, _ high: CGFloat, _ seed: Int) { let east = x == ex, run = east ? ey - y : ex - x
            // Glassy tongues where the water runs thick, white where it breaks; a low riffle hardly whitens.
            for n in 0..<3 { let a = run * CGFloat(n) / 3, b = run * CGFloat(n + 1) / 3, s = east ? y + a : x + a, thick = sin(s * 0.83 + 1.3 * sin((x + y) * 0.21)) + 0.6 * sin(s * 2.1 + x * 0.4) + CGFloat(seed >> (n * 2) & 3) * 0.12 + (high - low < 0.6 ? 0.9 : 0) - 1.3 * min(0.6, drift(x, y)) + 0.35
                let h = thick > 0.75 ? 0 : thick > 0.15 ? 1 : thick > -0.45 ? 2 : 3, reach = 0.10 + CGFloat(h) * 0.05, tone: Tone = h == 0 ? .waterJade : h == 1 ? .waterShelf : h == 2 ? .foam : .whitewater, mid = low + (high - low) * (0.4 + 0.1 * CGFloat(h))
                func at(_ s: CGFloat, _ z: CGFloat) -> CityWorldAnchor { east ? .init(x: x, y: y + s, z: z) : .init(x: x + s, y: y, z: z) }
                addFace([at(a, high), at(b, high), at(b, low), at(a, low)], at: high - 0.01, tone: tone)
                for (z0, z1, out) in [(low, mid, reach * 1.8), (mid, high, reach)] { if east { solid(x, y + a, z0, x + out, y + b, z1, tone) } else { solid(x + a, y, z0, x + b, y + out, z1, tone) } }
                if h == 3 { let z = high - (high - low) * (0.5 + 0.12 * CGFloat(h))
                    ice.append(.init(low: east ? .init(Float(x + reach), Float(y + a), Float(z)) : .init(Float(x + a), Float(y + reach), Float(z)),
                                     high: east ? .init(Float(x + reach + 0.12), Float(y + a + run / 8), Float(high)) : .init(Float(x + a + run / 8), Float(y + reach + 0.12), Float(high)), tone: .foam)) } } }
        /// Between two cells the higher one shows rock where it is rock, and falling water where it is water.
        func drop(_ x: CGFloat, _ y: CGFloat, _ ex: CGFloat, _ ey: CGFloat, _ low: CGFloat, _ high: CGFloat, wet: Bool, seed: Int) {
            if wet { fall(x, y, ex, ey, low, high, seed) } else { face(x, y, ex, ey, low, high) } }
        for j in 0..<rows { let y = south.position(j)
            var start = 0
            while start < columns { let i = start, h = grid.elevation(i, j)
                start += 1
                guard h < 0 else { continue }
                let line = waterline(i, j), tone = category(i, j, h), wet = h < line, z = wet ? line : h
                while start < columns, grid.elevation(start, j) == h, waterline(start, j) == line, category(start, j, h) == tone { start += 1 }
                for k in i..<start { floor[j * columns + k] = wet ? .damp : tone }
                addFace(ground(east.position(i), y, CGFloat(start - i) * dx, dy, z), at: z, tone: tone, wet: wet) }
            // Include the upstream neighbours of the first row and column. A
            // drop from the street into the canyon exposes the same rock as
            // any interior ledge; do not drape a second skin over those cells.
            if j == 0 { for i in 0..<columns {
                let x = east.position(i), bed = top(i, 0)
                if bed < 0 { face(x, y, x + dx, y, bed, 0) }
            } }
            let west = top(0, j)
            if west < 0 { face(east.position(0), y, east.position(0), y + dy, west, 0) }
            for i in 0..<columns { let x = east.position(i), h = grid.elevation(i, j)
                let seed = roll(i, j), waterline = waterline(i, j), hx = top(i + 1, j), hy = top(i, j + 1), here = top(i, j)
                if here > hx, bay.holds(i, j) || bay.holds(i + 1, j) { drop(x + dx, y, x + dx, y + dy, hx, here, wet: inundated(i, j), seed: seed) }
                if here > hy, bay.holds(i, j) || bay.holds(i, j + 1) { drop(x, y + dy, x + dx, y + dy, hy, here, wet: inundated(i, j), seed: seed >> 2) }
                guard h < 0, bay.holds(i, j) else { continue }
                if h < waterline, bay.pool(i, j) != nil { let fell = churn[j * columns + i]
                    // White water breaks the surface in scraps; broken ice lies against the still edges.
                    if fell < 4, drift(x, y) > 0.5, seed % 7 > Int(fell) * 2 + 2 { let w = dx * (0.35 + CGFloat(seed % 7) * 0.08), a = x + (dx - w) * CGFloat(seed >> 4 & 3) / 3, b = y + (dy - w * 0.7) * CGFloat(seed >> 6 & 3) / 3
                        solid(a, b, waterline, a + w, b + w * 0.7, waterline + 0.03 + (fell == 0 ? 0.09 : 0), fell < 2 ? .whitewater : .foam) }
                    let still = fell > 1 && [(i - 1, j), (i + 1, j), (i, j - 1), (i, j + 1)].contains { !inundated($0.0, $0.1) }
                    if still, seed % 8 != 3 { let g = CGFloat(seed % 4) * 0.07
                        ice.append(.init(low: .init(Float(x + g), Float(y + g), Float(waterline)), high: .init(Float(x + dx - g * 0.5), Float(y + dy - g), Float(waterline + 0.05)), tone: .foam))
                        iceSheet.addPath(cityClosedPath(ground(x + g, y + g, dx - g * 1.5, dy - g * 2, waterline).map(\.cityProjected))) } }
                if h < waterline {
                    // Foam is a broken line lying against the bank. Open water stays quiet.
                    let u = CGFloat(i - bay.shift.x), v = CGFloat(j - bay.shift.y), lap = sin(u * 0.61 + v * 0.43) + 0.6 * sin(u * 0.23 - v * 0.37), line: CGFloat = 0.11
                    let west = !inundated(i - 1, j), north = !inundated(i, j - 1), edge = west || north || hx > waterline || hy > waterline
                    if edge && lap > -0.35 {
                        let run = lap > 0.5 ? 1 : 0.62, tone: Tone = lap > 0.8 ? .whitewater : .foam
                        if west { add(ground(x + 0.05, y, line, dy * run, waterline).map(\.cityProjected), at: waterline, tone: tone) }
                        if north { add(ground(x, y + 0.05, dx * run, line, waterline).map(\.cityProjected), at: waterline, tone: tone) }
                        if hx > waterline { add(ground(x + dx - line - 0.05, y, line, dy * run, waterline).map(\.cityProjected), at: waterline, tone: tone) }
                        if hy > waterline { add(ground(x, y + dy - line - 0.05, dx * run, line, waterline).map(\.cityProjected), at: waterline, tone: tone) } }
                    if edge && seed % (bay.pool(i, j) == nil ? 41 : 9) == 0 { rock(x + dx * 0.57, y + dy * 0.56, at: waterline, width: 0.45 + CGFloat(seed % 7) * 0.07, height: 0.42 + CGFloat(seed % 3) * 0.13, seed: seed) }
                } else if seed % 10 < 4 {
                    let a = x + dx * 0.29, b = y + dy * 0.22, coast = inundated(i + 1, j) || inundated(i, j + 1) || inundated(i - 1, j) || inundated(i, j - 1)
                    if coast || (h > -11 && seed % 5 == 0) {
                        rock(a + 0.14, b + 0.08, at: h, width: 0.23 + CGFloat(seed % 7) * 0.045, height: 0.25 + CGFloat(seed % 5) * 0.16, seed: seed)
                    }
                } } }
        func block(_ x: CGFloat, _ y: CGFloat, _ half: CGFloat, _ low: CGFloat, _ high: CGFloat, colors: (top: Tone, east: Tone, south: Tone), terrain: Bool = false) {
            let cap = ground(x - half, y - half, half * 2, half * 2, high)
            func foot(_ p: CityWorldAnchor) -> CityWorldAnchor { .init(x: p.x, y: p.y, z: low) }
            // Rooted details sit on the surveyed shell. Sort them together
            // after it, otherwise a taller backing course paints a horizontal
            // hole through the trunk between two branches of the same tree.
            let layer = high - CanyonTerrain.riverbedZ
            addFace(cap, at: layer, tone: colors.top, lit: terrain)
            addFace([cap[2], cap[1], foot(cap[1]), foot(cap[2])], at: layer, tone: colors.east, lit: terrain)
            addFace([cap[3], cap[2], foot(cap[2]), foot(cap[3])], at: layer, tone: colors.south, lit: terrain) }
        func rock(_ x: CGFloat, _ y: CGFloat, at z: CGFloat, width: CGFloat, height: CGFloat, seed: Int) { let moss = seed.isMultiple(of: 4), shoulder = z + height * 0.54
            growths.append(.init(kind: .boulder(moss: moss), foot: .init(x: x, y: y, z: z), width: width, height: height))
            block(x, y, width * 0.73, z, shoulder, colors: (moss ? .moss : .gravel, .basalt, .slate), terrain: true)
            block(x - width * 0.19, y - width * 0.12, width * 0.44, shoulder, z + height, colors: (moss ? .grassLight : .quartz, .slate, .gravel), terrain: true) }
        func pine(_ x: CGFloat, _ y: CGFloat, at z: CGFloat, height: CGFloat, width: CGFloat) {
            growths.append(.init(kind: .pine, foot: .init(x: x, y: y, z: z), width: width, height: height))
            block(x, y, width * 0.12, z, z + height * 0.22, colors: (.trunk, .trunk, .trunk))
            let tiers: [(radius: CGFloat, low: CGFloat, high: CGFloat)] = [
                (0.49, 0.20, 0.46), (0.37, 0.46, 0.73), (0.25, 0.73, 0.91), (0.13, 0.91, 1),]
            for (radius, low, high) in tiers { block(x, y, width * radius, z + low * height, z + high * height, colors: (.coniferTip, .coniferDark, .conifer)) } }
        func clear(_ x: CGFloat, _ y: CGFloat) -> Bool { let point = CGPoint(x: x, y: y)
            return !sites.contains { $0.footprint.cityInset(-0.52).contains(point) || $0.receivesSpill(point) || hypot($0.powerAnchor.x - x, $0.powerAnchor.y - y) < 0.93 } }
        for j in stride(from: 1 + bay.shift.y % 2, to: rows - 1, by: 2) {
            for i in stride(from: 1 + bay.shift.x % 2, to: columns - 1, by: 2) { let seed = roll(i, j), h = grid.elevation(i, j)
                // Ledges carry pines above the spray, wet boulders below it.
                if bay.pool(i, j) != nil { guard h > waterline(i, j), h < -0.7, seed % 9 < 5, bay.crossing(at: CGPoint(x: east.position(i, 0.5), y: south.position(j, 0.5))) == nil else { continue }
                    let x = east.position(i, 0.5), y = south.position(j, 0.5), high = h - waterline(i, j)
                    if high > 2, seed % 3 == 0 { pine(x, y, at: h, height: 1.5 + CGFloat(seed % 9) * 0.14, width: 0.66) }
                    else { rock(x, y, at: h, width: 0.42 + CGFloat(seed % 6) * 0.09, height: 0.35 + CGFloat(seed % 5) * 0.17, seed: seed | 1) }
                    continue }
                guard h < -1.6, h > -17, seed % 9 < 7 else { continue }
                let x = east.position(i, 0.55), y = south.position(j, 0.51)
                guard clear(x, y) else { continue }
                let grove = sin(CGFloat(i - bay.shift.x) * 0.20) + sin(CGFloat(j - bay.shift.y) * 0.17 + CGFloat(i - bay.shift.x) * 0.12)
                if grove > -0.55 && seed % 7 < 5 { let height = 2.30 + CGFloat(seed % 13) * 0.17 + max(0, grove) * 0.5
                    pine(x, y, at: h, height: height, width: 0.32 + height * 0.18)
                    for (di, dj) in [(1, 1), (-1, 0)] { let nx = x + CGFloat(di) * dx, ny = y + CGFloat(dj) * dy, floor = grid.elevation(i + di, j + dj)
                        if floor > -17 && floor < -1.6 && clear(nx, ny) { pine(nx, ny, at: floor, height: height * (di < 0 ? 0.62 : 0.78), width: 0.25 + height * 0.14) } }
                } else if seed % 5 < 3 {
                    rock(x, y, at: h, width: 0.31 + CGFloat(seed % 6) * 0.076, height: 0.31 + CGFloat(seed % 4) * 0.13, seed: seed)
                } else {
                    let half = 0.26 + CGFloat(seed % 5) * 0.1
                    growths.append(.init(kind: .shrub, foot: .init(x: x, y: y, z: h), width: half * 2, height: 0.38))
                    block(x, y, half, h, h + 0.20, colors: (.coniferCap, .coniferDark, .conifer))
                    block(x, y, half * 0.55, h + 0.20, h + 0.38, colors: (.coniferTip, .conifer, .conifer)) } } }
        let sorted = stamps.sorted { $0.key < $1.key }
        layers = sorted.map { ($0.value.tone, $0.value.path) }
        (self.growths, self.floor, self.east, self.south) = (growths, floor, east, south)
        func tiled(_ all: [Solid]) -> Tiles { Dictionary(grouping: all) { SIMD2(Int(($0.low.x / Self.tile).rounded(.down)), Int(($0.low.y / Self.tile).rounded(.down))) }
            .sorted { ($0.key.y, $0.key.x) < ($1.key.y, $1.key.x) }.map { ($0.key, $0.value) } }
        (whiteTiles, iceTiles) = (tiled(white), tiled(ice))
        lightTerrain = CityPixelLighting.SurfaceField(sorted.flatMap { $0.value.receivers })
        water = surface.intersection(opening).subtracting(occluders)
        waterBounds = water.boundingRect } }
enum CityBridgeArtwork {
    private typealias Bridge = CityBridge
    private static let bridge = Bridge.shared, deck = Bridge.deck, width = Bridge.parapetDepth
    private static let top = cityClosedPath(bridge.projectedSurface(in: deck.insetBy(dx: -width, dy: 0)))
    static let receiverID = "bridge.deck"
    static let receiver = cityClosedPath(bridge.projectedSurface(in: Bridge.gradeBounds))
    static let parapetSpan: ClosedRange<CGFloat> = { let run = CGFloat(CityVoxelProps.BridgeLayout.current.parapetEnd) / CityScale.density(CityScale.bridgeScale)
        return (deck.midY - run)...(deck.midY + run) }()
    static let hull: Path = {
        let b = CityVoxelProps.BridgeLayout.current, t = CityScale.density(CityScale.bridgeScale)
        var mask = top
        func panel(_ x: Int, _ y: Int, _ length: Int, _ bottom: Int, _ high: Int) {
            func p(_ u: Int, _ z: Int) -> CGPoint { IsoProjection.project(Bridge.faceX + CGFloat(x) / t, deck.midY + CGFloat(u) / t, CityWaterline.surfaceZ + CGFloat(z) / t) }
            mask.cityQuad(p(y, high), p(y + length, high), p(y + length, bottom), p(y, bottom)) }
        b.vaultRuns { y, length, z, bed, wedge in
            panel(0, y, length, max(0, bed), z)
            if let wedge { panel(b.relief + (wedge == 0 ? 1 : 0), y, length, bed, min(z, bed + b.band)) } }
        for k in 0..<b.cutwater { let nose = b.prow(k)
            panel(k + 1, b.pierCentre - nose.offset - nose.half, nose.half * 2, 0, nose.top) }
        for x in [deck.minX - width, Bridge.faceX] {
            mask.addPath(wall(atX: x, from: parapetSpan.lowerBound, to: parapetSpan.upperBound, top: { bridge.surfaceZ(alongY: $0) + Bridge.parapetHeight * 0.8 }, bottom: bridge.surfaceZ(alongY:))) }
        return mask }()
    static let approaches: [(surface: Path, riser: Path, street: CGPoint, stone: CGPoint)] = Bridge.approachRamps.enumerated().map { i, ramp in
        let street = IsoProjection.project(deck.midX, i == 0 ? ramp.minY : ramp.maxY), joint = IsoProjection.project(deck.midX, i == 0 ? ramp.maxY : ramp.minY, Bridge.sillZ)
        // The fade runs perpendicular to the projected paving seam, across both lanes equally.
        let x = -IsoProjection.fy, y = IsoProjection.s, t = ((joint.x - street.x) * x + (joint.y - street.y) * y) / (x * x + y * y)
        let riser = wall(atX: ramp.maxX, from: ramp.minY, to: ramp.maxY, top: bridge.surfaceZ(alongY:), bottom: { _ in 0 })
        return (cityClosedPath(bridge.projectedSurface(in: ramp)), riser, street, CGPoint(x: street.x + x * t, y: street.y + y * t)) }
    private static func wall(atX x: CGFloat, from start: CGFloat, to end: CGFloat, top: (CGFloat) -> CGFloat, bottom: (CGFloat) -> CGFloat) -> Path {
        let samples = Bridge.profileStations(in: start...end, wall: true)
        return cityClosedPath(samples.cityRibbon({ IsoProjection.project(x, $0, top($0)) }, { IsoProjection.project(x, $0, bottom($0)) })) } }
final class CityProvincePlate {
    // Road and island decals are drawn live, outside this plate. A revision
    // bump there must not re-stamp the forest and every building on the map.
    struct PodiumInk: Equatable {
        let revision: Int
        private let paths: WorldField.Decals
        private let islands: [Bool]
        init(_ field: WorldField) {
            revision = field.revision
            paths = field.decals
            islands = field.islandOrd
        }
        private func onPlate(_ ordinal: UInt16) -> Bool { ordinal != 0 && !islands[Int(ordinal)] }
        static func == (lhs: Self, rhs: Self) -> Bool {
            if lhs.revision == rhs.revision { return true }
            for (ordinal, values) in lhs.paths where lhs.onPlate(ordinal) {
                guard let other = rhs.paths[ordinal], rhs.onPlate(ordinal), other.count == values.count else { return false }
                for (ink, value) in values where other[ink]?.0 != value.0 { return false }
            }
            for ordinal in rhs.paths.keys where rhs.onPlate(ordinal) {
                if lhs.paths[ordinal] == nil || !lhs.onPlate(ordinal) { return false }
            }
            return true
        }
    }
    // Retain the snapshot's storage. Comparing only the inputs to lighting
    // avoids rebuilding a per-plot dictionary on every frame, including cache hits.
    struct LightPressure: Equatable {
        let plots: [String: SiteState]
        static func == (lhs: Self, rhs: Self) -> Bool {
            guard lhs.plots.count == rhs.plots.count else { return false }
            for (id, a) in lhs.plots {
                guard let b = rhs.plots[id], a.compute == b.compute, a.vram == b.vram, a.thermal == b.thermal else { return false }
            }
            return true
        }
    }
    struct Key: Equatable { let layout, observation: UUID
        var camera: CityCamera
        var size: CGSize
        let scale: CGFloat, sample: CityPalette.Sample, grade: Grade, peak, flash: UInt8, snowEpoch: UInt32, still, interactive: Bool
        let stages: [String: Int], sites: [String: SiteState.Observation], telemetry: CityTelemetryDirectives, rooms: Set<RoomID>, shroud: Bool
        let abyssLampEdge: CGPoint?, carcosa: CityCarcosaCourt?, structureRevision: Int, podiumInk: PodiumInk, powerRevision: UInt64
        let lightPressure: LightPressure
        var visible: CGRect { CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: size) }
        var overview: Bool {
            CityDetail(scale: camera.scale, display: scale).isCoarsest
        }
        var density: CGFloat {
            let limit = CGFloat(CityBaseLayerPolicy.maxTextureSide) / max(1, size.width, size.height)
            return min(limit, scale * (interactive && overview ? CityDetail.cacheStep : 1))
        }
        func covers(_ next: Self, within extent: CGRect = .infinite) -> Bool {
            if camera == next.camera && size == next.size { return self == next }
            // At overview scales the same voxel pitch and the same static
            // scenery are used over multiple stops. Never stretch a low-res tile.
            guard interactive, overview, next.overview,
                  density * camera.scale >= next.scale * next.camera.scale,
                  visible.contains(next.visible.intersection(extent)) else { return false }
            var candidate = next
            candidate.camera = camera
            candidate.size = size
            return self == candidate
        }
    }
    // A centered pan and Fit differ by the label inset. Keep Fit pinned
    // across an arbitrary sequence of crops; still check all material keys.
    private static let _last = CityRasterLocal<CityProvincePlate?> { nil }
    private static var last: CityProvincePlate? { get { _last.value } _modify { yield &_last.value } }
    private static let _fit = CityRasterLocal<CityProvincePlate?> { nil }
    private static var fit: CityProvincePlate? { get { _fit.value } _modify { yield &_fit.value } }
    private let key: Key, image, casts: CGImage, hits: [CitySceneEntity]
    let occlusion: CityProvinceDepth
    private init(key: Key, image: CGImage, casts: CGImage, hits: [CitySceneEntity], occlusion: CityProvinceDepth) {
        (self.key, self.image, self.casts) = (key, image, casts)
        (self.hits, self.occlusion) = (hits, occlusion) }
    static func cached(_ key: Key, within extent: CGRect) -> CityProvincePlate? {
        if let last, last.key.covers(key, within: extent) { return last }
        if let fit, fit.key.covers(key, within: extent) { return fit }
        return nil
    }
    static func render(key: Key, pin: Bool, enqueue: (inout CityLiveQueue, CitySceneHitSink?) -> Void,
                       shadows: @escaping (inout CityInk, CitySurfaceShadows) -> Void) -> CityProvincePlate? {
        if let plate = cached(key, within: .infinite) { return plate }
        let sink = key.interactive ? CitySceneHitSink() : nil
        sink?.beginFrame(camera: key.camera)
        if CityFrameProfiler.isEnabled { CityFrameProfiler.work.plateBuilds += 1 }
        let depth = CityProvinceDepth()
        var queue = CityLiveQueue()
        enqueue(&queue, sink)
        let solids = queue
        func raster(_ paint: CityLiveDraw) -> CGImage? {
            CityInk.image(size: key.size, scale: key.density, display: key.scale) { ctx in
                ctx.translateBy(x: key.camera.translation.width, y: key.camera.translation.height)
                ctx.scaleBy(x: key.camera.scale, y: key.camera.scale)
                paint(&ctx)
            }
        }
        // Separate shadow alpha allows moving lights to clear it without rerasterizing solids.
        guard let casts = raster({ shadows(&$0, solids.shadows) }), let image = raster({ solids.draw(context: &$0, hitSink: sink, recording: depth, drawGroundShadows: false) })
        else { return nil }
        // Decals can invalidate the artwork without moving a single hull.
        // Retain the exact stencil cache only for an identical draw-order sequence.
        let occlusion: CityProvinceDepth
        if let prior = last?.occlusion, prior.matches(depth) {
            occlusion = prior
            if CityFrameProfiler.isEnabled { CityFrameProfiler.work.depthReuses += 1 }
        } else { occlusion = depth }
        let plate = CityProvincePlate(key: key, image: image, casts: casts, hits: sink?.entities ?? [], occlusion: occlusion)
        if pin { fit = plate }
        else if fit?.key.layout != key.layout || fit?.key.observation != key.observation { fit = nil }
        last = plate
        return plate }
    func drawCasts(in context: inout CityInk) { draw(casts, in: &context) }
    private func draw(_ source: CGImage, in context: inout CityInk) { let factor = key.density * key.camera.scale, rect = source.cityRect(at: key.camera.invert(.zero), scale: factor)
        context.draw(source, in: rect) }
    func composite(in context: inout CityInk, sink: CitySceneHitSink?) {
        draw(image, in: &context)
        sink?.appendProjected(hits, from: key.camera) } }
extension CityWorldBox {
    var projectedHull: Path {
        cityClosedPath([IsoProjection.project(minX, minY, maxZ), IsoProjection.project(maxX, minY, maxZ),
                        IsoProjection.project(maxX, minY, minZ), IsoProjection.project(maxX, maxY, minZ),
                        IsoProjection.project(minX, maxY, minZ), IsoProjection.project(minX, maxY, maxZ)])
    }
}
final class CityProvinceDepth {
    fileprivate struct Hull: Sendable {
        static let slope = IsoProjection.fy / IsoProjection.s
        let box: CityWorldBox, bounds: CGRect, path: Path
        let minPlus, maxPlus, minMinus, maxMinus: CGFloat

        init(box: CityWorldBox, bounds: CGRect, top: CGPoint, bottom: CGPoint, path: Path) {
            (self.box, self.bounds, self.path) = (box, bounds, path)
            let k = Self.slope
            (minPlus, maxPlus) = (top.y + k * top.x, bottom.y + k * bottom.x)
            (minMinus, maxMinus) = (top.y - k * top.x, bottom.y - k * bottom.x)
        }

        // AABB axes were checked by the caller. These are the remaining separating axes of an isometric box.
        func overlapsDiagonalAxes(of rect: CGRect) -> Bool {
            let k = Self.slope
            return rect.maxY + k * rect.maxX >= minPlus && rect.minY + k * rect.minX <= maxPlus
                && rect.maxY - k * rect.minX >= minMinus && rect.minY - k * rect.maxX <= maxMinus
        }
    }
    struct Clip: Sendable {
        var path = Path(), hidden = false
        func draw(_ entity: CitySceneEntity, in context: CityInk, sink: CitySceneHitSink?, paint: CityLiveDraw) {
            var layer = context
            if !path.isEmpty { layer.clip(to: path, style: FillStyle(antialiased: false), options: .inverse) }
            if !hidden { sink?.record(entity) }
            paint(&layer)
        }
    }
    struct Index: Sendable {
        fileprivate var cells: [SIMD2<Int>: [Int]] = [:], solids: [Hull] = []
        fileprivate static func visitCells(in bounds: CGRect, _ visit: (SIMD2<Int>) -> Void) {
            func cell(_ value: CGFloat) -> Int { Int(floor(value / 64)) }
            for x in cell(bounds.minX)...cell(bounds.maxX) { for y in cell(bounds.minY)...cell(bounds.maxY) { visit(SIMD2(x, y)) } }
        }
        func clip(_ entity: CitySceneEntity, interactive: Bool, scratch: inout Scratch) -> Clip {
            let bounds = entity.depthBounds
            guard entity.layer != .overlayUI, !bounds.isEmpty, bounds.isFiniteRect else { return Clip() }
            let coverage = bounds.union(entity.projectedVisualBounds)
            let hitCenter = interactive && entity.hitTarget != nil ? bounds.cityCenter : nil
            let cacheable = hitCenter == nil && bounds.width >= 64 && coverage == bounds && bounds == entity.box.projectedBounds
            if cacheable {
                scratch.queries += 1
                if let path = scratch.stencils.value(for: entity.box) {
                    scratch.hits += 1
                    return Clip(path: path)
                }
            }
            var result = Clip(), cost = MemoryLayout<CityWorldBox>.stride
            scratch.stamp &+= 1
            Self.visitCells(in: bounds) { cell in
                guard let indices = cells[cell] else { return }
                for i in indices where scratch.seen[i] != scratch.stamp {
                    scratch.seen[i] = scratch.stamp
                    let hull = solids[i]
                    guard hull.bounds.intersects(bounds), CityWorldBox.isBehind(entity.box, hull.box) == true,
                          hull.overlapsDiagonalAxes(of: coverage) else { continue }
                    if let hitCenter, !result.hidden, hull.path.contains(hitCenter) { result.hidden = true }
                    if result.path.isEmpty { result.path = hull.path } else { result.path.addPath(hull.path) }
                    cost += 6 * MemoryLayout<CGPoint>.stride
                }
            }
            if cacheable { scratch.stencils.insert(result.path, for: entity.box, cost: cost) }
            return result
        }
        func scratch() -> Scratch { Scratch(seen: Array(repeating: 0, count: solids.count)) }
    }
    struct Scratch {
        fileprivate var seen: [Int], stamp = 0, hits = 0, queries = 0
        fileprivate var stencils = CityVoxelCache.CostCache<CityWorldBox, Path>(byteLimit: 2 << 20, countLimit: 1024)
    }
    private(set) var index = Index()
    private var scratch = Scratch(seen: [])
    // The retained plate is immutable once recorded. Large, fixed batches (e.g. street
    // crowds) change their contents every frame but not their projected stencil.
    fileprivate func matches(_ other: CityProvinceDepth) -> Bool {
        index.solids.elementsEqual(other.index.solids) { $0.box == $1.box }
    }
    func record(_ box: CityWorldBox) { let bounds = box.projectedBounds
        guard !bounds.isEmpty, box.maxZ > box.minZ else { return }
        let i = index.solids.count
        index.solids.append(.init(box: box, bounds: bounds, top: IsoProjection.project(box.minX, box.minY, box.maxZ),
                                  bottom: IsoProjection.project(box.maxX, box.maxY, box.minZ), path: box.projectedHull))
        scratch.seen.append(0)
        Index.visitCells(in: bounds) { cell in index.cells[cell, default: []].append(i) }
    }
    func draw(_ entity: CitySceneEntity, in context: CityInk, sink: CitySceneHitSink?, paint: CityLiveDraw) {
        let clip = index.clip(entity, interactive: sink != nil, scratch: &scratch)
        if CityFrameProfiler.isEnabled {
            CityFrameProfiler.work.stencilQueries += scratch.queries; scratch.queries = 0
            CityFrameProfiler.work.stencilHits += scratch.hits; scratch.hits = 0
        }
        clip.draw(entity, in: context, sink: sink, paint: paint)
    }
}
private extension CGRect { var isFiniteRect: Bool { !isInfinite && minX.isFinite && minY.isFinite && maxX.isFinite && maxY.isFinite } }
