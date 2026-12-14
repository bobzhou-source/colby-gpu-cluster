import CoreGraphics
import Foundation
import Observation

/// Camera-independent retained ground plate key. Raw camera, occupancy,
/// density, and viewport size are intentionally absent: job polls and ribbon
/// height changes must not blank or rebuild the plate.
struct CityBaseRenderKey: Equatable, Sendable {
    let geometrySignature: String
    let paletteBucket: Int
    let displayScale: CGFloat
    let scaleBucket: CGFloat
    /// Projected world rect (iso screen at scale 1) covered by the plate.
    /// Already clamped to `content`.
    let tile: CGRect
    /// Projected bounds of everything the plate can paint (diorama slab,
    /// strata, umbra, mountain sprites). Geometry-derived, so the key stays
    /// camera-independent; tile sides lying on it never need more pixels.
    let content: CGRect
    /// Zoom band baked into the plate (hysteresis-resolved by the caller).
    let band: ZoomBand
    /// The plate bakes the storm wash onto the ground, so storm toggles rebuild it.
    let storm: Bool
    /// Voxel plates leave the bridge to the live voxel model; sprite plates bake its art.
    var renderStyle: CityRenderStyle = .voxel
    var roadConditionID: UUID?

    func hasSamePaint(as other: Self) -> Bool {
        geometrySignature == other.geometrySignature && content == other.content
            && paletteBucket == other.paletteBucket && displayScale == other.displayScale
            && band == other.band && storm == other.storm && renderStyle == other.renderStyle
            && roadConditionID == other.roadConditionID
    }
}

struct CityBaseFrame {
    let key: CityBaseRenderKey
    let image: CGImage
    /// Device pixels per projected world unit actually used to rasterize.
    let pixelScale: CGFloat

    /// The image is ceiled to complete device pixels. Compressing it back
    /// into `key.tile` shears the ground away from the live overlay.
    var projectedRect: CGRect {
        CGRect(origin: key.tile.origin,
               size: CGSize(width: CGFloat(image.width) / pixelScale, height: CGFloat(image.height) / pixelScale))
    }
}

enum CityBaseLayerPolicy {
    static let cameraSettleDelay: Duration = .milliseconds(100)
    static let scaleDivergence: CGFloat = 1.4
    /// Longest plate side in device pixels. Clamped default-fit plates at 2×
    /// stay well inside it; larger tiles drop pixel density instead of
    /// allocating a bigger texture (4096² RGBA = 64 MB worst case).
    static let maxTextureSide: Int = 4096
    static let tileGrid: CGFloat = 24
    /// Pan slack rendered beyond each side of the visible rect, as a fraction
    /// of the visible rect's longest side.
    static let panMarginFraction: CGFloat = 0.25
    /// Margin the visible rect must keep from a non-clamped tile side, as a
    /// fraction of the visible rect's longest side. With the 0.25 pan margin
    /// this leaves 0.15 × max(visible) (60% of the margin) of free pan or
    /// viewport growth on every side before the plate is re-requested.
    static let keepMarginFraction: CGFloat = 0.10
    /// Padding around the content bounds so antialiased edges, shadows, and
    /// sprite fringes are never clipped by a clamped tile side.
    static let contentPadding: CGFloat = 16

    /// Geometric ladder (~1.4×). The chosen bucket is the smallest step
    /// greater than or equal to the current camera scale, so a settled
    /// plate is never upscaled past the next rung.
    static func scaleBucket(for scale: CGFloat) -> CGFloat {
        guard scale.isFinite, scale > 0 else { return 1 }
        let step = scaleDivergence
        var bucket: CGFloat = 1
        if scale >= 1 {
            while bucket < scale - 0.000_1 { bucket *= step }
        } else {
            while bucket / step >= scale - 0.000_1 { bucket /= step }
        }
        return bucket
    }

    static func visibleProjectedRect(camera: CityCamera, viewport: CGSize) -> CGRect {
        guard camera.scale.isFinite, camera.scale > 0,
              viewport.width.isFinite, viewport.height.isFinite,
              viewport.width > 0, viewport.height > 0 else {
            return .null
        }
        return CGRect(
            x: -camera.translation.width / camera.scale,
            y: -camera.translation.height / camera.scale,
            width: viewport.width / camera.scale,
            height: viewport.height / camera.scale
        )
    }

    /// The opaque meadow is convex. All four viewport corners must be
    /// strictly inside both it and the retained bitmap, including a texel
    /// of guard space, before the paper and animated sky can be omitted.
    static func hidesBackdrop(plate: CityBaseFrame?, visible: CGRect, paths: CitySceneStaticPaths) -> Bool {
        guard let plate, plate.key.renderStyle == .voxel else { return false }
        let guardBand = 2 / plate.pixelScale
        let r = visible.insetBy(dx: -guardBand, dy: -guardBand)
        guard plate.projectedRect.contains(r) else { return false }
        func covered(_ x: CGFloat, _ y: CGFloat) -> Bool {
            let world = IsoProjection.unproject(CGPoint(x: x, y: y))
            return paths.groundWorldBounds.contains(CGPoint(x: world.x, y: world.y))
        }
        return covered(r.minX, r.minY) && covered(r.maxX, r.minY)
            && covered(r.maxX, r.maxY) && covered(r.minX, r.maxY)
    }

    /// Projected bounds of every pixel the ground plate can paint: the
    /// diorama slab with its strata and umbra (up to 64 units below the
    /// lawn), and each mountain's massif plus its full rock sprite.
    static func contentBounds(staticPaths: CitySceneStaticPaths) -> CGRect {
        let ground = staticPaths.ground.boundingRect
        var slab = CGRect(x: ground.minX, y: ground.minY, width: ground.width, height: ground.height + 64)
        if let rim = staticPaths.canyon?.rim {
            let channel = CityWorldBox(x: rim.minX, y: rim.minY, w: rim.width, d: rim.height,
                                       z0: CanyonTerrain.riverbedZ, z1: 0)
            slab = slab.union(channel.projectedBounds)
        }
        return staticPaths.mountains
            .reduce(slab) { $0.union(mountainPaintBounds($1)) }
            .insetBy(dx: -contentPadding, dy: -contentPadding)
    }

    /// Conservative projected rect for a mountain: its massif geometry and
    /// the largest rock sprite it can stamp (19.5 × 32.6 world-height units
    /// at anchorY ≤ 0.88, scaled by `height / 10` with ≤ 1.136 jitter).
    static func mountainPaintBounds(_ mountain: CitySceneStaticPaths.Mountain) -> CGRect {
        let unit = mountain.height / 10 * 1.14 * IsoProjection.fz
        let anchor = IsoProjection.project(mountain.x, mountain.y, 0)
        let sprite = CGRect(
            x: anchor.x - 16.5 * unit,
            y: anchor.y - 17.5 * unit,
            width: 33 * unit,
            height: 20.5 * unit
        )
        return sprite.union(mountain.projectedBounds)
    }

    /// Spend excess texture capacity on pan slack, not the other way
    /// around. A 1920 pt Retina window fits at native density, but a fixed
    /// 25% margin on both sides would force even its visible pixels blurry.
    private static func tilePadding(visible: CGRect, pixelScale: CGFloat) -> (margin: CGFloat, grid: CGFloat) {
        let span = max(visible.width, visible.height)
        let slack = max(0, (CGFloat(maxTextureSide) / pixelScale - span) / 2)
        return (min(span * panMarginFraction, max(0, slack - tileGrid)), min(tileGrid, slack))
    }

    static func tileRect(visible: CGRect, content: CGRect, pixelScale: CGFloat = 1) -> CGRect {
        guard !visible.isNull, visible.width > 0, visible.height > 0 else { return .null }
        let (margin, grid) = tilePadding(visible: visible, pixelScale: pixelScale)
        if grid < 0.001 {
            let clipped = visible.intersection(content)
            return clipped.isEmpty ? visible : clipped
        }
        let padded = visible.insetBy(dx: -margin, dy: -margin)
        let minX = floor(padded.minX / grid) * grid
        let minY = floor(padded.minY / grid) * grid
        let maxX = ceil(padded.maxX / grid) * grid
        let maxY = ceil(padded.maxY / grid) * grid
        let snapped = CGRect(x: minX, y: minY, width: max(grid, maxX - minX), height: max(grid, maxY - minY))
        let clamped = snapped.intersection(content)
        return clamped.isNull || clamped.width <= 0 || clamped.height <= 0 ? snapped : clamped
    }

    static func scaleDiverges(_ rendered: CGFloat, from current: CGFloat) -> Bool {
        guard rendered.isFinite, current.isFinite, rendered > 0, current > 0 else { return true }
        let ratio = max(current / rendered, rendered / current)
        return ratio > scaleDivergence + 0.000_1
    }

    /// True when the live view still sits inside the cached tile with the
    /// keep margin and the camera scale is within 1.4× of the plate bucket.
    /// Only the part of the view that overlaps the content bounds needs
    /// plate pixels, so tile sides clamped to the content edge always cover.
    static func covers(
        _ frameKey: CityBaseRenderKey,
        desired: CityBaseRenderKey,
        visible: CGRect,
        scale: CGFloat
    ) -> Bool {
        guard frameKey.hasSamePaint(as: desired), !visible.isNull else { return false }
        if scaleDiverges(frameKey.scaleBucket, from: scale) { return false }
        let padding = tilePadding(visible: visible, pixelScale: scale * max(1, desired.displayScale))
        let keep = padding.margin * (keepMarginFraction / panMarginFraction)
        let needed = visible.insetBy(dx: -keep, dy: -keep).intersection(frameKey.content)
        guard !needed.isNull, needed.width > 0, needed.height > 0 else { return true }
        return frameKey.tile.insetBy(dx: -0.000_001, dy: -0.000_001).contains(needed)
    }

    static func needsRequest(
        displayed: CityBaseRenderKey?,
        desired: CityBaseRenderKey,
        visible: CGRect,
        scale: CGFloat
    ) -> Bool {
        guard let displayed else { return true }
        return !covers(displayed, desired: desired, visible: visible, scale: scale)
    }

    /// Transient palette/LOD differences are safe while a replacement lands.
    /// Never expose a tile edge, a different canyon, or a baked sprite bridge
    /// beneath a second, live voxel bridge.
    static func canDisplay(_ frameKey: CityBaseRenderKey, for desiredKey: CityBaseRenderKey, visible: CGRect) -> Bool {
        guard frameKey.geometrySignature == desiredKey.geometrySignature,
              frameKey.content == desiredKey.content, frameKey.renderStyle == desiredKey.renderStyle,
              frameKey.roadConditionID == desiredKey.roadConditionID,
              !visible.isNull else { return false }
        let needed = visible.intersection(desiredKey.content)
        return needed.isEmpty || frameKey.tile.insetBy(dx: -0.000_001, dy: -0.000_001).contains(needed)
    }

    /// A ladder rung is not the resolution of an image. Even a tiny zoom
    /// inside that rung needs a new, device-sharp raster once motion stops.
    static func requestDelay(displayed: CityBaseFrame?, desired: CityBaseRenderKey, visible: CGRect,
                             scale: CGFloat, interacting: Bool) -> Duration? {
        guard let displayed, displayed.key.hasSamePaint(as: desired),
              canDisplay(displayed.key, for: desired, visible: visible) else { return .zero }
        if needsRequest(displayed: displayed.key, desired: desired, visible: visible, scale: scale) {
            return .zero
        }
        let target = rasterSize(tile: desired.tile, scaleBucket: scale, displayScale: desired.displayScale)
        guard abs(displayed.pixelScale / target.pixelScale - 1) > 0.000_1 else { return nil }
        return interacting ? cameraSettleDelay : .zero
    }

    static func screenTransform(from rendered: CityCamera, to displayed: CityCamera) -> CGAffineTransform {
        guard rendered.scale.isFinite,
              displayed.scale.isFinite,
              rendered.scale > 0,
              displayed.scale > 0 else {
            return .identity
        }

        let ratio = displayed.scale / rendered.scale
        guard ratio.isFinite else { return .identity }
        return CGAffineTransform(
            a: ratio,
            b: 0,
            c: 0,
            d: ratio,
            tx: displayed.translation.width - ratio * rendered.translation.width,
            ty: displayed.translation.height - ratio * rendered.translation.height
        )
    }

    static func destinationRect(tile: CGRect, camera: CityCamera) -> CGRect {
        CGRect(
            x: tile.minX * camera.scale + camera.translation.width,
            y: tile.minY * camera.scale + camera.translation.height,
            width: tile.width * camera.scale,
            height: tile.height * camera.scale
        )
    }

    /// True when the plate maps one texel to one device pixel. Only then is
    /// nearest-neighbour sampling exact; during zoom the density differs by
    /// up to 1.4× and nearest sampling shimmers, so callers filter instead.
    static func samplesOneToOne(pixelScale: CGFloat, cameraScale: CGFloat, displayScale: CGFloat) -> Bool {
        let device = cameraScale * max(displayScale, 1)
        guard device > 0, pixelScale > 0 else { return false }
        return abs(pixelScale / device - 1) < 0.000_1
    }

    static func rasterSize(tile: CGRect, scaleBucket: CGFloat, displayScale: CGFloat) -> (width: Int, height: Int, pixelScale: CGFloat) {
        var pixelScale = max(scaleBucket, 0.05) * max(displayScale, 1)
        var width = max(1, Int(ceil(tile.width * pixelScale)))
        var height = max(1, Int(ceil(tile.height * pixelScale)))
        if width > maxTextureSide || height > maxTextureSide {
            let shrink = min(CGFloat(maxTextureSide) / CGFloat(width), CGFloat(maxTextureSide) / CGFloat(height))
            pixelScale *= shrink
            width = max(1, min(maxTextureSide, Int(ceil(tile.width * pixelScale))))
            height = max(1, min(maxTextureSide, Int(ceil(tile.height * pixelScale))))
        }
        return (width, height, pixelScale)
    }
}

/// The observation dependency includes exact scale and coverage, not just
/// a snapped tile. Panning across an edge inside one grid cell must wake it.
struct CityBaseDemand: Equatable {
    let key: CityBaseRenderKey
    let scale: CGFloat
    let delay: Duration

    init?(desired: CityBaseRenderKey, visible: CGRect, scale: CGFloat,
          displayed: CityBaseFrame?, interacting: Bool, fit: CGFloat?) {
        guard !visible.isEmpty, !desired.tile.isEmpty,
              let delay = CityBaseLayerPolicy.requestDelay(displayed: displayed, desired: desired,
                                                            visible: visible, scale: scale, interacting: interacting)
        else { return nil }
        self.delay = delay
        if displayed == nil, !desired.content.isInfinite, !desired.tile.contains(desired.content), let fit {
            // A focused launch or a style switch at street level has no
            // compatible overview yet. Seed one before refining the crop.
            self.scale = fit
            key = CityBaseRenderKey(
                geometrySignature: desired.geometrySignature, paletteBucket: desired.paletteBucket,
                displayScale: desired.displayScale, scaleBucket: CityBaseLayerPolicy.scaleBucket(for: fit),
                tile: desired.content, content: desired.content, band: desired.band, storm: desired.storm,
                renderStyle: desired.renderStyle
            )
        } else {
            key = desired
            self.scale = scale
        }
    }
}

/// Immutable inputs for an off-main plate raster. `CitySceneStaticPaths`
/// stores SwiftUI paths, so the bundle is unchecked-Sendable; callers only
/// pass values that are not mutated after the request is issued.
struct CityGroundPlateRequest: @unchecked Sendable {
    let scape: CityScape
    let staticPaths: CitySceneStaticPaths
    let sample: CityPalette.Sample
    let key: CityBaseRenderKey
    /// Camera scale the plate was requested for. Raster resolution follows
    /// this scale so a settled frame matches the live camera 1:1; the key
    /// still stores the quantized bucket used to decide when to re-render.
    let cameraScale: CGFloat
    var roadCondition: CityRoadCondition?
}

enum CityGroundPlate {
    static let maxBands = 4
    static let minBandRows = 192

    /// Base address of the plate buffer handed to band workers; each worker
    /// writes a disjoint row range.
    private struct UncheckedPixels: @unchecked Sendable {
        let base: UnsafeMutableRawPointer
    }

    /// Rasterize the ground plate into a CGImage. Safe to call off the main actor.
    static func render(_ request: CityGroundPlateRequest, spriteAtlas: CitySpriteAtlas = .shared) -> CityBaseFrame? {
        let tile = request.key.tile
        guard !tile.isNull, tile.width > 0, tile.height > 0 else { return nil }
        let raster = CityBaseLayerPolicy.rasterSize(
            tile: tile,
            scaleBucket: request.cameraScale,
            displayScale: request.key.displayScale
        )
        let bytesPerRow = raster.width * 4
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let cg = CGContext(
                data: nil,
                width: raster.width,
                height: raster.height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: bitmapInfo
              ),
              let pixels = cg.data else { return nil }
        cg.clear(CGRect(x: 0, y: 0, width: raster.width, height: raster.height))

        // Rasterization is CPU-bound in CoreGraphics, so paint horizontal
        // bands of the shared buffer concurrently. Each band draws the same
        // geometry under the same transform shifted by whole device rows,
        // so seams are bit-identical to a single-pass raster.
        let bands = max(1, min(ProcessInfo.processInfo.activeProcessorCount, maxBands, raster.height / minBandRows))
        let painter = CityGroundPlatePainter(
            scape: request.scape,
            staticPaths: request.staticPaths,
            spriteAtlas: spriteAtlas,
            renderStyle: request.key.renderStyle,
            roadCondition: request.roadCondition
        )
        let buffer = UncheckedPixels(base: pixels)
        DispatchQueue.concurrentPerform(iterations: bands) { band in
            let top = band * raster.height / bands
            let bottom = (band + 1) * raster.height / bands
            guard bottom > top,
                  let strip = CGContext(
                    data: buffer.base + top * bytesPerRow,
                    width: raster.width,
                    height: bottom - top,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                  ) else { return }
            strip.interpolationQuality = .none
            strip.setShouldAntialias(true)
            strip.setAllowsAntialiasing(true)
            // Match SwiftUI canvas coordinates: origin top-left, y down,
            // with device row `top` of the full plate at this band's row 0.
            strip.translateBy(x: 0, y: CGFloat(bottom))
            strip.scaleBy(x: 1, y: -1)
            strip.scaleBy(x: raster.pixelScale, y: raster.pixelScale)
            strip.translateBy(x: -tile.minX, y: -tile.minY)

            let bandRect = CGRect(
                x: tile.minX,
                y: tile.minY + CGFloat(top) / raster.pixelScale,
                width: tile.width,
                height: CGFloat(bottom - top) / raster.pixelScale
            )
            var context = CityDrawingContext(cgContext: strip, logicalScreenScale: request.cameraScale)
            // Cull with the band plus a small pad so stroked edges and sprite
            // fringes that straddle the band border still land.
            painter.drawBaseWorld(
                context: &context,
                visibleRect: bandRect.insetBy(dx: -8, dy: -8),
                sample: request.sample,
                band: request.key.band,
                storm: request.key.storm
            )
        }
        guard let image = cg.makeImage() else { return nil }
        return CityBaseFrame(key: request.key, image: image, pixelScale: raster.pixelScale)
    }
}

@MainActor
@Observable
final class CityBaseRenderCoordinator {
    private(set) var frame: CityBaseFrame?
    /// A single whole-world plate is the fallback for a jump beyond the
    /// current detail tile. Never composite two independently scaled crops.
    private(set) var overview: CityBaseFrame?

    private struct Request {
        let key: CityBaseRenderKey
        let render: @Sendable () -> CityBaseFrame?
    }

    @ObservationIgnored private var delayTask: Task<Void, Never>?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var pending: Request?

    func displayFrame(for key: CityBaseRenderKey, visible: CGRect) -> CityBaseFrame? {
        if let frame, CityBaseLayerPolicy.canDisplay(frame.key, for: key, visible: visible) { return frame }
        if let overview, CityBaseLayerPolicy.canDisplay(overview.key, for: key, visible: visible) { return overview }
        return nil
    }

    /// Only the settle timer is replaceable. A cancelled worker keeps its
    /// slot through the detached raster's completion, even across hide/show.
    func request(
        key: CityBaseRenderKey,
        delay: Duration,
        render: @escaping @Sendable () -> CityBaseFrame?
    ) {
        delayTask?.cancel()
        delayTask = nil
        pending = Request(key: key, render: render)
        if delay > .zero {
            delayTask = Task { [weak self] in
                do { try await Task.sleep(for: delay) } catch { return }
                guard !Task.isCancelled else { return }
                self?.delayTask = nil
                self?.startIfReady()
            }
        }
        startIfReady()
    }

    func cancel() {
        pending = nil
        delayTask?.cancel()
        delayTask = nil
        worker?.cancel()
    }

    private func startIfReady() {
        guard worker == nil, delayTask == nil, let request = pending else { return }
        pending = nil
        worker = Task { [weak self] in
            defer {
                self?.worker = nil
                self?.startIfReady()
            }
            guard !Task.isCancelled else { return }
            let rendered = await Task.detached(priority: .userInitiated) {
                request.render()
            }.value
            guard let self else { return }
            if !Task.isCancelled, pending == nil, let rendered, rendered.key == request.key {
                frame = rendered
                if rendered.key.tile.contains(rendered.key.content) { overview = rendered }
            }
        }
    }
}
