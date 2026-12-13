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
}

struct CityBaseFrame {
    let key: CityBaseRenderKey
    let image: CGImage
    /// Device pixels per projected world unit actually used to rasterize.
    let pixelScale: CGFloat
}

enum CityBaseLayerPolicy {
    static let cameraSettleDelay: Duration = .milliseconds(100)
    static let debounceDelay: Duration = .milliseconds(100)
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

    /// Projected bounds of every pixel the ground plate can paint: the
    /// diorama slab with its strata and umbra (up to 64 units below the
    /// lawn), and each mountain's massif plus its full rock sprite.
    static func contentBounds(staticPaths: CitySceneStaticPaths) -> CGRect {
        let ground = staticPaths.ground.boundingRect
        let slab = CGRect(x: ground.minX, y: ground.minY, width: ground.width, height: ground.height + 64)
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

    /// Visible rect plus `panMarginFraction` slack per side, snapped to the
    /// tile grid, then clamped to `content` so the plate never rasterizes
    /// empty sky beyond the diorama.
    static func tileRect(visible: CGRect, content: CGRect) -> CGRect {
        guard !visible.isNull, visible.width > 0, visible.height > 0 else { return .null }
        let margin = max(visible.width, visible.height) * panMarginFraction
        let padded = visible.insetBy(dx: -margin, dy: -margin)
        let grid = tileGrid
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
        guard frameKey.geometrySignature == desired.geometrySignature,
              frameKey.paletteBucket == desired.paletteBucket,
              frameKey.displayScale == desired.displayScale,
              frameKey.band == desired.band,
              frameKey.storm == desired.storm,
              frameKey.renderStyle == desired.renderStyle,
              !visible.isNull else { return false }
        if scaleDiverges(frameKey.scaleBucket, from: scale) { return false }
        let keep = max(visible.width, visible.height) * keepMarginFraction
        let needed = visible.insetBy(dx: -keep, dy: -keep).intersection(frameKey.content)
        guard !needed.isNull, needed.width > 0, needed.height > 0 else { return true }
        // Half a unit of tolerance absorbs float noise on content-clamped sides.
        return frameKey.tile.insetBy(dx: -0.5, dy: -0.5).contains(needed)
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

    /// Stale-while-revalidate: any landed plate stays on screen. Geometry
    /// or palette changes still show the previous plate until the new one
    /// arrives, so drags, polls, and ribbon toggles never blank the city.
    static func canDisplay(_ frameKey: CityBaseRenderKey, for desiredKey: CityBaseRenderKey) -> Bool {
        _ = frameKey
        _ = desiredKey
        return true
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
            renderStyle: request.key.renderStyle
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
    private var task: Task<Void, Never>?
    private var pending: (key: CityBaseRenderKey, render: @Sendable () -> CityBaseFrame?)?
    private var generation = 0
    private(set) var renderStartedOnMainThread: Bool?

    /// Debounces camera churn: a new request resets the settle timer so a
    /// drag coalesces into one plate. The previous frame stays published
    /// until the replacement lands. At most one raster runs at a time;
    /// a newer pending key replaces an older one before the next start.
    func request(
        key: CityBaseRenderKey,
        delay: Duration,
        render: @escaping @Sendable () -> CityBaseFrame?
    ) {
        pending = (key, render)
        generation += 1
        let started = generation
        task?.cancel()
        task = Task { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard let self, !Task.isCancelled, self.generation == started else { return }
            await self.drain(started: started)
            if self.generation == started {
                self.task = nil
            }
        }
    }

    func cancel() {
        pending = nil
        task?.cancel()
        task = nil
        generation += 1
    }

    private func drain(started: Int) async {
        while !Task.isCancelled, generation == started, let next = pending {
            pending = nil
            let render = next.render
            let rendered = await Task.detached(priority: .userInitiated) {
                render()
            }.value
            guard !Task.isCancelled, generation == started else { return }
            if let rendered {
                frame = rendered
            }
            if pending != nil {
                // A request arrived while this raster was in flight. Debounce
                // again so a continuing drag still coalesces.
                try? await Task.sleep(for: CityBaseLayerPolicy.debounceDelay)
                guard !Task.isCancelled, generation == started else { return }
            }
        }
    }
}
