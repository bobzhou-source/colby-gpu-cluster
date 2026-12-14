import CoreGraphics
import Foundation
import Observation
import SwiftUI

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
    /// World-derived paint bounds. A tile edge on this limit needs no more pixels.
    let content: CGRect
    /// Zoom band baked into the plate (hysteresis-resolved by the caller).
    let band: ZoomBand
    /// The plate bakes the storm wash onto the ground, so storm toggles rebuild it.
    let storm: Bool
    var roadConditionID: UUID?

    func hasSamePaint(as other: Self) -> Bool {
        hasSameLayout(as: other) && paletteBucket == other.paletteBucket && displayScale == other.displayScale
            && band == other.band && storm == other.storm
    }

    func hasSameLayout(as other: Self) -> Bool {
        geometrySignature == other.geometrySignature && content == other.content && roadConditionID == other.roadConditionID
    }

    static func make(geometrySignature: String, viewport: CGSize, displayScale: CGFloat, paletteBucket: Int,
                     camera: CityCamera, band: ZoomBand, storm: Bool, content: CGRect = .infinite,
                     roadConditionID: UUID? = nil) -> Self {
        let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: viewport)
        let tile = CityBaseLayerPolicy.tileRect(visible: visible, content: content,
                                                pixelScale: camera.scale * max(displayScale, 1))
        return Self(geometrySignature: geometrySignature, paletteBucket: paletteBucket,
                    displayScale: displayScale, scaleBucket: CityBaseLayerPolicy.scaleBucket(for: camera.scale),
                    tile: tile, content: content, band: band, storm: storm, roadConditionID: roadConditionID)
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
    /// Padding for painted edges and slab shadows.
    static let contentPadding: CGFloat = 16

    /// Geometric ladder (~1.4×). The chosen bucket is the smallest step
    /// greater than or equal to the current camera scale, so a settled
    /// plate is never upscaled past the next rung.
    static func scaleBucket(for scale: CGFloat) -> CGFloat {
        guard scale.isFinite, scale > 0 else { return 1 }
        let threshold = scale - min(0.000_1, scale * 0.5)
        let bucket = pow(scaleDivergence, ceil(log(threshold) / log(scaleDivergence)))
        return bucket.isFinite && bucket > 0 ? bucket : scale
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
        guard let plate else { return false }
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

    static func contentBounds(staticPaths: CitySceneStaticPaths) -> CGRect {
        staticPaths.projectedGroundBounds.insetBy(dx: -contentPadding, dy: -contentPadding)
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
        guard frameKey.hasSamePaint(as: desired), !visible.isNull,
              !scaleDiverges(frameKey.scaleBucket, from: scale) else { return false }
        let padding = tilePadding(visible: visible, pixelScale: scale * max(1, desired.displayScale))
        let keep = padding.margin * (keepMarginFraction / panMarginFraction)
        return coversContent(frameKey, visible: visible.insetBy(dx: -keep, dy: -keep))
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
    /// Never expose the edge of a tile or stale road/terrain geometry.
    static func canDisplay(_ frameKey: CityBaseRenderKey, for desiredKey: CityBaseRenderKey, visible: CGRect) -> Bool {
        frameKey.hasSameLayout(as: desiredKey) && !visible.isNull && coversContent(frameKey, visible: visible)
    }

    private static func coversContent(_ key: CityBaseRenderKey, visible: CGRect) -> Bool {
        let needed = visible.intersection(key.content)
        return needed.isEmpty || key.tile.insetBy(dx: -0.000_001, dy: -0.000_001).contains(needed)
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
            // A focused launch or new layout at street level has no
            // compatible overview yet. Seed one before refining the crop.
            self.scale = fit
            key = CityBaseRenderKey(
                geometrySignature: desired.geometrySignature, paletteBucket: desired.paletteBucket,
                displayScale: desired.displayScale, scaleBucket: CityBaseLayerPolicy.scaleBucket(for: fit),
                tile: desired.content, content: desired.content, band: desired.band, storm: desired.storm,
                roadConditionID: desired.roadConditionID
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
    static func render(_ request: CityGroundPlateRequest) -> CityBaseFrame? {
        let tile = request.key.tile
        guard !tile.isNull, tile.width > 0, tile.height > 0 else { return nil }
        let raster = CityBaseLayerPolicy.rasterSize(
            tile: tile,
            scaleBucket: request.cameraScale,
            displayScale: request.key.displayScale
        )
        let bytesPerRow = raster.width * 4
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        @Sendable func bitmap(_ data: UnsafeMutableRawPointer?, rows: Int) -> CGContext? {
            CGContext(data: data, width: raster.width, height: rows, bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow, space: colorSpace, bitmapInfo: bitmapInfo)
        }
        guard let cg = bitmap(nil, rows: raster.height), let pixels = cg.data else { return nil }
        cg.clear(CGRect(x: 0, y: 0, width: raster.width, height: raster.height))

        // Rasterization is CPU-bound in CoreGraphics, so paint horizontal
        // bands of the shared buffer concurrently. Each band draws the same
        // geometry under the same transform shifted by whole device rows,
        // so seams are bit-identical to a single-pass raster.
        let bands = max(1, min(ProcessInfo.processInfo.activeProcessorCount, maxBands, raster.height / minBandRows))
        let painter = CityGroundPlatePainter(
            scape: request.scape,
            staticPaths: request.staticPaths,
            roadCondition: request.roadCondition
        )
        @Sendable func draw(_ strip: CGContext, top: Int, bottom: Int) {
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
            var context = strip
            // Include stroked edges that straddle the band border.
            painter.drawBaseWorld(
                context: &context,
                visibleRect: bandRect.insetBy(dx: -8, dy: -8),
                sample: request.sample,
                band: request.key.band,
                storm: request.key.storm
            )
        }
        if bands == 1 {
            draw(cg, top: 0, bottom: raster.height)
        } else {
            let buffer = UncheckedPixels(base: pixels)
            DispatchQueue.concurrentPerform(iterations: bands) { band in
                let top = band * raster.height / bands, bottom = (band + 1) * raster.height / bands
                if let strip = bitmap(buffer.base + top * bytesPerRow, rows: bottom - top) {
                    draw(strip, top: top, bottom: bottom)
                }
            }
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

// MARK: - Retained world geometry

struct CitySceneStaticPaths {
    /// Forest trees are cleared within this radius of every camp center.
    static let campClearingRadius: CGFloat = 6.0
    /// The tents, firepit and camper ring fit inside this radius.
    static let campRingRadius: CGFloat = 3.3
    /// Ground-plane radius of the drawn canopy, not a walking obstacle.
    static func treeCanopyRadius(_ tree: Tree) -> CGFloat {
        CityVoxelTree.model(for: tree).canopyRadius(tree)
    }
    /// Extra clearing toward the viewer: a tree standing in front of the camp
    /// projects its crown up over the tents, so the front arc opens wider.
    static let campFrontClearance: CGFloat = 2.5

    /// Whether a forest tree or its crown stands inside a camp's clearing.
    static func campClearingExcludes(_ tree: Tree, camp: CGPoint) -> Bool {
        let dx = tree.x - camp.x, dy = tree.y - camp.y
        let distance = hypot(dx, dy)
        let frontness = distance > 0 ? max(0, (dx + dy) / (distance * 2.squareRoot())) : 0
        let reach = distance - campFrontClearance * frontness
        return reach < campClearingRadius || reach - treeCanopyRadius(tree) < campRingRadius + 0.3
    }
    let agentLayoutID = UUID()
    /// Projected paint of one road layer, filled pass by pass so every
    /// sidewalk sits under every curb, every curb under all asphalt, and the
    /// markings on top: corners and tees then read as one paved surface.
    struct RoadPaint {
        var sidewalk = Path()
        var sidewalkJoints = Path()
        var curb = Path()
        var curbLip = Path()
        var asphalt = Path()
        var goldDashes = Path()
        var goldSolid = Path()
        var streetDashes = Path()
        var zebra = Path()
        var stopBars = Path()
        var cracks = Path()
        var weeds = Path()
        var rubble = Path()
        var tracks = Path()
    }

    struct RoadPaintBatch {
        let layer: CityRoadNetwork.Layer
        let stage: AbandonmentStage
        let paint: RoadPaint
    }

    /// Retained asphalt and curb paint with low raised curbs and wheel stops.
    struct ParkingPaint {
        private(set) var curb = Path()
        private(set) var asphalt = Path()
        private(set) var planting = Path()
        private(set) var aprons = Path()
        private(set) var curbReturns = Path()
        private(set) var curbReturnFeet = Path()
        private(set) var lines = Path()
        private(set) var stalls = Path()
        private(set) var stopBases = Path()
        private(set) var stopEnds = Path()
        private(set) var stopFronts = Path()
        private(set) var stopTops = Path()

        init(lots: [CityParkingLot]) {
            func add(_ rect: CGRect, to path: inout Path) {
                guard rect.width > 0, rect.height > 0 else { return }
                path.addPath(CitySceneStaticPaths.closedPath(CitySceneStaticPaths.projectedCorners(rect)))
            }
            let edge = CityRoadNetwork.curbWidth
            for lot in lots {
                add(lot.rect, to: &curb)
                let inside = lot.rect.insetBy(dx: edge, dy: edge)
                add(inside, to: &asphalt)
                addDriveway(lot, edge: edge)
                for rowHeading: CGFloat in [-1, 1] {
                    let row = lot.stalls.reduce(CGRect.null) { bounds, stall in
                        stall.heading.dy * rowHeading > 0 ? bounds.union(stall.rect) : bounds
                    }
                    guard !row.isNull else { continue }
                    let atNorth = rowHeading < 0
                    let stripStart = atNorth ? inside.minY : row.maxY + 0.12
                    let stripEnd = atNorth ? row.minY - 0.12 : inside.maxY
                    if stripEnd > stripStart {
                        add(CGRect(x: row.minX - 0.27, y: stripStart,
                                   width: row.width + 0.54, height: stripEnd - stripStart), to: &planting)
                    }
                }
                let aisle = lot.aisleRect
                if let start = lot.stalls.first?.rect.minX, let end = lot.stalls.last?.rect.maxX {
                    for y in [aisle.minY + 0.13, aisle.maxY - 0.13] {
                        add(CGRect(x: start, y: y, width: end - start, height: 0.055), to: &lines)
                    }
                }
                for stall in lot.stalls {
                    let rect = stall.rect
                    let pointsNorth = stall.heading.dy < 0
                    let head = pointsNorth ? rect.minY : rect.maxY
                    let stripe: CGFloat = 0.08
                    let markStart = rect.minY + (pointsNorth ? 0 : 0.12)
                    let markLength = rect.height - 0.12
                    for x in [rect.minX, rect.maxX] {
                        add(CGRect(x: x - stripe / 2, y: markStart, width: stripe, height: markLength), to: &stalls)
                    }
                    add(CGRect(x: rect.minX, y: head - stripe / 2, width: rect.width, height: stripe), to: &stalls)
                    let stopWidth = rect.width * 0.58
                    let stopY = head - stall.heading.dy * 0.16
                    let stop = CGRect(x: rect.midX - stopWidth / 2, y: stopY - 0.065, width: stopWidth, height: 0.13)
                    add(stop.insetBy(dx: -0.035, dy: -0.025), to: &stopBases)
                    let base = CitySceneStaticPaths.projectedCorners(stop)
                    let top = CitySceneStaticPaths.projectedCorners(
                        stop.insetBy(dx: 0.035, dy: 0.022), z: CityScale.world(3)
                    )
                    stopEnds.addPath(CitySceneStaticPaths.closedPath([top[1], base[1], base[2], top[2]]))
                    stopFronts.addPath(CitySceneStaticPaths.closedPath([top[3], top[2], base[2], base[3]]))
                    stopTops.addPath(CitySceneStaticPaths.closedPath(top))
                }
            }
        }

        private mutating func addDriveway(_ lot: CityParkingLot, edge: CGFloat) {
            let drive = lot.drivewayRect
            let alongX = drive.maxX <= lot.rect.minX || drive.minX >= lot.rect.maxX
            let road = alongX ? lot.roadAccess.x : lot.roadAccess.y
            let entrance = alongX ? lot.aisleEntrance.x : lot.aisleEntrance.y
            let direction: CGFloat = road < entrance ? 1 : -1
            let start = alongX
                ? (direction > 0 ? drive.minX : drive.maxX)
                : (direction > 0 ? drive.minY : drive.maxY)
            let length = alongX ? drive.width : drive.height
            let half = (alongX ? drive.height : drive.width) / 2
            let radius = min(0.52, length * 0.30)
            func p(_ u: CGFloat, _ v: CGFloat, _ z: CGFloat = 0) -> CGPoint {
                alongX ? IsoProjection.project(start + direction * u, drive.midY + v, z)
                       : IsoProjection.project(drive.midX + v, start + direction * u, z)
            }

            // Keep the authored lane width through the throat; round out both
            // mouths to turn the roadside and lot curbs back into the apron.
            let beyondLot = length + edge + 0.03
            aprons.move(to: p(-0.03, -half - radius))
            aprons.addLine(to: p(0, -half - radius))
            aprons.addQuadCurve(to: p(radius, -half), control: p(0, -half))
            aprons.addLine(to: p(length - radius, -half))
            aprons.addQuadCurve(to: p(length, -half - radius), control: p(length, -half))
            aprons.addLine(to: p(beyondLot, -half - radius))
            aprons.addLine(to: p(beyondLot, half + radius))
            aprons.addLine(to: p(length, half + radius))
            aprons.addQuadCurve(to: p(length - radius, half), control: p(length, half))
            aprons.addLine(to: p(radius, half))
            aprons.addQuadCurve(to: p(0, half + radius), control: p(0, half))
            aprons.addLine(to: p(-0.03, half + radius))
            aprons.closeSubpath()

            func addReturns(z: CGFloat, to path: inout Path) {
                for side: CGFloat in [-1, 1] {
                    let v = side * (half + edge / 2)
                    let mouth = v + side * radius
                    path.move(to: p(0, mouth, z))
                    path.addQuadCurve(to: p(radius, v, z), control: p(0, v, z))
                    path.addLine(to: p(length - radius, v, z))
                    path.addQuadCurve(to: p(length, mouth, z), control: p(length, v, z))
                }
            }
            addReturns(z: 0, to: &curbReturnFeet)
            addReturns(z: CityScale.world(3), to: &curbReturns)
        }
    }

    /// Authored meadow relief sampled by the same voxel field as the ridges.
    struct Hill: Sendable, Equatable {
        let x: CGFloat
        let y: CGFloat
        let radius: CGFloat
        let height: CGFloat
    }

    struct Campground: Sendable, Equatable {
        let center: CGPoint
        let heading: CGFloat
        let seed: Int
    }

    let ground: Path
    /// World-space terrain extent, derived once from the current city geometry.
    let groundWorldBounds: CGRect
    let river: Path
    let roadBatches: [RoadPaintBatch]
    var roadPaint: [CityRoadNetwork.Layer: RoadPaint] {
        Dictionary(uniqueKeysWithValues: roadBatches.map { ($0.layer, $0.paint) })
    }
    let worldLayout: CityWorldLayout
    let roadFrontages: CityRoadFrontages
    let lampFeet: [CGPoint]
    let lampIndex: ProjectedCullIndex
    let asphalt: Path
    let parkingPaint: ParkingPaint
    let puddleAnchors: [CityRoadNetwork.Puddle]
    let puddleInk: [CityWeatherFX.PuddleInk]
    let puddleIndex: ProjectedCullIndex
    let bridgeTop: Path
    let renderBoundsByPlotID: [String: CGRect]
    /// `renderBoundsByPlotID` grown by the reach of the plot's building
    /// lights onto neighbouring receivers, so a light on an off-screen lot
    /// still shades what it touches on screen.
    let lightBoundsByPlotID: [String: CGRect]
    /// World-space placement registry: every static feature's footprint.
    let occupancy: CityOccupancy
    /// Resolved sidewalk props and reserved parking geometry.
    let placement: CityPlacementPlan
    /// Woodland clusters scattered in the terrain margin outside the city
    /// core, far-to-near painter order. Pure scape geometry.
    let forest: [Tree]
    /// Oversized storybook tree anchoring one woodland clearing.
    let giantTree: Tree
    /// Small woodland destinations cut into successful forest clusters.
    let campgrounds: [Campground]
    let terrain: CityTerrainField
    var canyon: CanyonTerrain? { terrain.canyon }
    let kaijuHabitat: CityWorldDirector.KaijuHabitat
    private struct TreeFoot: Hashable { let x: CGFloat; let y: CGFloat }
    private let raisedForest: [TreeFoot: (z: CGFloat, receiver: Path)]
    /// Rolling interior mounds between town and mountain ring, far-to-near
    /// painter order. Pure scape geometry.
    let hills: [Hill]
    /// Default camera frame, computed once from the build scape.
    let framedWorldBounds: CGRect
    let projectedGroundBounds: CGRect
    /// Plot screen bounds of the scape this cache was built from.
    let framedPlotScreenBounds: [CGRect]
    private let forestIndex: ProjectedCullIndex
    private let forestShadowIndex: ProjectedCullIndex
    private let propIndex: ProjectedCullIndex
    private let propShadowIndex: ProjectedCullIndex
    /// Version, road segments, intersections, crosswalks, sidewalk flag,
    /// followed by the retained plot and parking-lot rectangles.
    let geometrySignature: [Int]

    init(scape: CityScape) {
        let terrainBounds = Self.groundBounds(plots: scape.plots)
        self.groundWorldBounds = terrainBounds
        self.ground = Self.closedPath(Self.projectedCorners(terrainBounds))
        let civicPlots = scape.plots.filter(\.isCivic)
        let titan = CityVoxelTitan.center(in: terrainBounds, civicPlots: civicPlots)
        let titanKeepout = CityVoxelTitan.resting.worldBox(at: titan).footprint.insetBy(dx: -2, dy: -2)
        let terrace = CityVoxelGolemTerrace.deckFootprint(center: titan)
        // Woodland: three broad, dense hashed destinations rather than a
        // uniform tree blanket. Every tree and campground center is rejected
        // near terrain edges, plots, streets, the avenue, river, bridge,
        // plazas, and mountains. Pure retained scape geometry.
        let plotKeepouts = scape.plots.map {
            CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.d).insetBy(dx: -4, dy: -4)
        }
        let lotKeepouts = scape.parkingLots.flatMap { [$0.rect, $0.drivewayRect] }
        let worldLayout = scape.worldLayout
        self.worldLayout = worldLayout
        let chasm = worldLayout.valley
        let canyon = chasm.map { CanyonTerrain(rim: $0, plots: civicPlots) }
        let deckKeepout = CityBridge.natureClearance
        func clearsReservedGround(_ rect: CGRect) -> Bool {
            !deckKeepout.intersects(rect) && !(chasm?.intersects(rect) ?? false)
                && !lotKeepouts.contains { $0.intersects(rect) }
        }
        let riverKeepout = Self.closedPath(scape.river.map { CGPoint(x: $0.0, y: $0.1) })
        let streets = [scape.avenue] + scape.localStreets
        // The road grid keeps scenery back by each road's own width.
        func arterialClearance(_ point: CGPoint) -> CGFloat {
            scape.arterials.lazy.map { Self.polylineDistance(from: point, to: $0.points) - $0.halfWidth }.min() ?? .infinity
        }
        // Low meadow knolls yield to the layout and its occupied surfaces.
        var hills: [Hill] = []
        for slot in 0..<22 {
            let slotHash = Self.forestHash("relief-\(slot)")
            let point = Self.seededPoint(in: terrainBounds.insetBy(dx: 5, dy: 5), hash: slotHash)
            let radius = 3.5 + CGFloat((slotHash >> 24) % 5) * 0.7
            let height = 1 + CGFloat((slotHash >> 28) % 4)
            guard !plotKeepouts.contains(where: {
                $0.insetBy(dx: -2, dy: -2).contains(point)
            }),
            streets.allSatisfy({
                Self.polylineDistance(from: point, to: $0) > radius + 2.5
            }),
            arterialClearance(point) > radius + 1,
            Self.polylineDistance(from: point, to: scape.river) > radius + 3,
            clearsReservedGround(Self.square(point, half: radius)),
            !titanKeepout.insetBy(dx: -radius, dy: -radius).contains(point),
            hills.allSatisfy({
                hypot($0.x - point.x, $0.y - point.y)
                    > ($0.radius + radius) * 0.8
            })
            else { continue }
            hills.append(Hill(x: point.x, y: point.y, radius: radius, height: height))
        }
        let forestClusterRadius = (min(terrainBounds.width, terrainBounds.height) * 0.12).clamped(to: 11...15)
        let forestMargin = max(3, forestClusterRadius * 0.45)
        let forestBounds = terrainBounds.insetBy(dx: forestMargin, dy: forestMargin)
        func acceptsWoodlandPoint(_ point: CGPoint) -> Bool {
            terrainBounds.insetBy(dx: 1.5, dy: 1.5).contains(point)
                && !plotKeepouts.contains(where: { $0.contains(point) })
                && clearsReservedGround(Self.square(point, half: 2))
                && !riverKeepout.contains(point)
                && !titanKeepout.contains(point)
                && !terrace.insetBy(dx: -1, dy: -1).contains(point)
                && Self.polylineDistance(from: point, to: scape.river) > 3
                && !scape.plazas.contains(where: {
                    abs($0.x - point.x) < 4 && abs($0.y - point.y) < 4
                })
                && streets.allSatisfy({
                    Self.polylineDistance(from: point, to: $0) > 3.5
                })
                && arterialClearance(point) > 3
        }

        var forest: [Tree] = []
        var successfulClusterCenters: [CGPoint] = []
        // Preserve three dense camp woods, then seed smaller, looser
        // copses in the open valley. Both obey the same canopy keepouts.
        let groveBudget = min(22, Int(terrainBounds.width * terrainBounds.height / 5_000))
        for candidate in 0..<192 {
            guard successfulClusterCenters.count < 3 + groveBudget else { break }
            let copse = successfulClusterCenters.count >= 3
            let clusterHash = Self.forestHash("forest-destination-\(candidate)")
            let center = Self.seededPoint(in: forestBounds, hash: clusterHash)
            // Leave an approach from the eastern meadow to the river.
            // Reserve the whole copse radius, not just its first trunk.
            if copse {
                let station = min(1, max(0, (center.y - 28) / 112))
                let bank = CityScape.riverPoint(station, lateral: CityScape.riverHalfWidth(station)
                                               + CityScape.riverLagoonBulge(station))
                if hypot(center.x - bank.x, center.y - bank.y) < 36 { continue }
            }
            guard acceptsWoodlandPoint(center),
                  successfulClusterCenters.allSatisfy({
                      Self.distance($0, center) >= forestClusterRadius * 2.15
                  })
            else { continue }

            let treeCount = copse ? 6 + Int((clusterHash >> 20) % 9) : 132 + Int((clusterHash >> 20) % 24)
            let reach = copse ? 5 + CGFloat((clusterHash >> 31) % 6) : forestClusterRadius
            let ovalScale = 0.72 + CGFloat((clusterHash >> 26) % 9) / 100
            var clusterTrees: [Tree] = []
            clusterTrees.reserveCapacity(treeCount)
            for index in 0..<treeCount {
                let treeHash = Self.forestHash("forest-tree-\(candidate)-\(index)")
                let angle = CGFloat.pi * 2 * CGFloat(treeHash % 4_091) / 4_091
                let radius = reach * sqrt(CGFloat((treeHash >> 12) % 4_093) / 4_093)
                let point = CGPoint(
                    x: center.x + cos(angle) * radius,
                    y: center.y + sin(angle) * radius * ovalScale
                )
                guard acceptsWoodlandPoint(point) else { continue }
                let sizes = Tree.woodlandSizes
                let size = sizes.lowerBound
                    + CGFloat((treeHash >> 24) % 71) / 71 * (sizes.upperBound - sizes.lowerBound)
                clusterTrees.append(Tree(x: point.x, y: point.y, size: size))
            }
            guard clusterTrees.count >= (copse ? 4 : 68) else { continue }
            successfulClusterCenters.append(center)
            forest.append(contentsOf: clusterTrees)
        }

        let landmarkRadius = Self.treeCanopyRadius(Tree(x: 0, y: 0, size: Tree.landmarkSize))
        var landmarkSeed = Tree(x: terrainBounds.minX + 8, y: terrainBounds.minY + 8, size: 1)
        var maxClearance = -CGFloat.infinity
        for tree in forest {
            let foot = CGPoint(x: tree.x, y: tree.y)
            guard clearsReservedGround(Self.square(foot, half: landmarkRadius)) else { continue }
            let clearance = plotKeepouts.lazy.map { hypot(tree.x - $0.midX, tree.y - $0.midY) }.min() ?? 0
            if clearance > maxClearance {
                landmarkSeed = tree
                maxClearance = clearance
            }
        }
        let landmark = Tree(x: landmarkSeed.x, y: landmarkSeed.y, size: Tree.landmarkSize)
        forest.removeAll { hypot($0.x - landmark.x, $0.y - landmark.y) < 8 }
        forest.append(landmark)

        var campgrounds: [Campground] = []
        for (index, center) in successfulClusterCenters.enumerated() {
            guard campgrounds.count < 2 else { break }
            guard hypot(center.x - landmark.x, center.y - landmark.y) >= max(14, forestClusterRadius * 1.05),
                  clearsReservedGround(Self.square(center, half: 6.5)),
                  !titanKeepout.insetBy(dx: -6.5, dy: -6.5).contains(center),
                  arterialClearance(center) >= 7,
                  campgrounds.allSatisfy({ Self.distance($0.center, center) >= forestClusterRadius * 1.75 }),
                  forest.lazy.filter({ (3.2...9.5).contains(hypot($0.x - center.x, $0.y - center.y)) })
                      .prefix(16).count == 16 else { continue }

            let hash = Self.forestHash("campground-\(index)")
            campgrounds.append(Campground(center: center, heading: CGFloat(hash % 6_283) / 1_000,
                                          seed: Int(hash & UInt(Int.max))))
        }
        // The tents, firepit and camper ring stand in open grass: no trunk
        // inside the clearing and no canopy reaching over the ring. Trees
        // beyond it stay as the clearing's framing ring.
        forest.removeAll { tree in campgrounds.contains { Self.campClearingExcludes(tree, camp: $0.center) } }
        // These trees are intentional fixtures on the landscaped strips.
        // The same retained tree pipeline supplies culling, shadows, and hits.
        let woodlandCount = forest.count
        for lot in scape.parkingLots {
            for point in lot.treePositions {
                forest.append(Tree(x: point.x, y: point.y, size: 0.55))
            }
        }
        self.campgrounds = campgrounds
        self.giantTree = landmark
        let islandPolygon = CityScape.riverIslandPolygon()
        self.river = Self.closedPath(scape.river.map { IsoProjection.project($0.0, $0.1) })

        let roadBatches = Self.makeRoadPaint(scape: scape)
        self.roadBatches = roadBatches
        self.roadFrontages = CityRoadFrontages(scape: scape)
        let lampFeet = scape.lamps.map { IsoProjection.project($0.0, $0.1) }
        self.lampFeet = lampFeet
        self.lampIndex = ProjectedCullIndex(bounds: lampFeet.map {
            CGRect(x: $0.x - 0.05, y: $0.y - 0.05, width: 0.1, height: 0.1)
        })
        self.asphalt = Self.pavedPath(roadBatches, includeCivic: chasm == nil)
        self.parkingPaint = ParkingPaint(lots: scape.parkingLots)
        self.bridgeTop = CityBridgeArtwork.receiver
        var renderBoundsByPlotID: [String: CGRect] = [:]
        var lightBoundsByPlotID: [String: CGRect] = [:]
        for plot in scape.plots {
            var bounds = Self.renderBounds(for: plot)
            if !plot.isCivic {
                for building in plot.buildings {
                    var roof = CityVoxelBuildings.worldBounds(plot: plot, building: building).projectedBounds
                    // The chimney may be offscreen below an eight-unit plume.
                    roof.origin.y -= 8 * IsoProjection.fz
                    roof.size.height += 8 * IsoProjection.fz
                    bounds = bounds.union(roof)
                }
                for tree in plot.trees {
                    let model = CityVoxelTree.model(for: tree)
                    bounds = bounds.union(model.visualBounds(tree, baseZ: CityScale.plotSlabHeight, includeWind: true))
                }
            }
            // Every cast shadow of a lot (towers, crowns, rising shells)
            // is clipped to its own podium, inside these bounds.
            renderBoundsByPlotID[plot.id] = bounds
            lightBoundsByPlotID[plot.id] = CityRenderPlan.lightBounds(for: bounds)
        }
        self.renderBoundsByPlotID = renderBoundsByPlotID
        self.lightBoundsByPlotID = lightBoundsByPlotID

        // Placement awareness: register woodland + campgrounds alongside the
        // scape-derived footprints, then resolve props and parking geometry once.
        var occupancy = CityOccupancy(scape: scape)
        // Forest trees reserve their canopy for placement; feet only route
        // around the trunk.
        for (index, tree) in forest.enumerated() {
            let model = CityVoxelTree.model(for: tree)
            if index < woodlandCount {
                occupancy.register(center: (tree.x, tree.y), half: model.canopyRadius(tree), tag: .woodland)
            }
            occupancy.register(center: (tree.x, tree.y), half: model.trunkRadius(tree), tag: .tree)
        }
        // The clearing is a placement reservation; the equipment inside it
        // (hearth, guy-roped tents, benches, thermos, bedroll) is what
        // blocks feet.
        for campground in self.campgrounds {
            occupancy.register(center: (campground.center.x, campground.center.y), half: 6.5, tag: .campClearing)
            for obstacle in campground.obstacles {
                occupancy.register(rect: obstacle, tag: .campground)
            }
        }
        occupancy.register(rect: titanKeepout, tag: .terrain)
        var placement = CityPlacementResolver.resolve(scape: scape, occupancy: &occupancy, groundBounds: terrainBounds)
        placement.fantasy = CityFantasySites.resolve(
            scape: scape, occupancy: &occupancy, groundBounds: terrainBounds,
            intactMeadow: { worldLayout.surface(for: $0) == .dryMeadowAboveValley }
        )
        self.placement = placement
        // Knolls stand on open meadow only: a candidate whose square touches
        // anything registered so far (props and activities included) is
        // dropped; each kept knoll reserves its square as terrain.
        var keptHills: [Hill] = []
        for hill in hills where CityVoxelTerrain.hillIsClear(hill, occupancy: occupancy) {
            occupancy.register(rect: CityVoxelTerrain.hillFootprint(hill), tag: .terrain)
            keptHills.append(hill)
        }
        self.hills = keptHills.sorted {
            ($0.x + $0.y) != ($1.x + $1.y) ? ($0.x + $0.y) < ($1.x + $1.y) : $0.x < $1.x
        }
        let habitat = CityWorldDirector.KaijuHabitat(bounds: terrainBounds, occupancy: occupancy)
        self.kaijuHabitat = habitat
        let quay = CityVoxelWaterfront.quayBox, booth = CityVoxelWaterfront.boothBox
        let landing = CGRect(x: min(quay.minX, booth.minX), y: min(quay.minY, booth.minY),
                             width: max(quay.maxX, booth.maxX) - min(quay.minX, booth.minX),
                             height: max(quay.maxY, booth.maxY) - min(quay.minY, booth.minY))
        var reserves = [titanKeepout, terrace, deckKeepout, landing]
        // A route's legs are orthogonal. The union of the translated endpoint
        // boxes is the swept footprint, so no frame has to regrade terrain.
        let kaijuFootprint = CityVoxelKaiju.worldBox(.init(x: 0, y: 0, heading: -1, bob: 0), still: true).footprint
        if habitat.corridor.segments.isEmpty {
            let point = habitat.corridor.sample(distance: 0)
            reserves.append(kaijuFootprint.offsetBy(dx: point.x, dy: point.y))
        } else {
            for leg in habitat.corridor.segments {
                reserves.append(kaijuFootprint.offsetBy(dx: leg.startX, dy: leg.startY)
                    .union(kaijuFootprint.offsetBy(dx: leg.endX, dy: leg.endY)))
            }
        }
        let terrain = CityTerrainField(bounds: terrainBounds, roads: scape.roadNetwork, occupancy: occupancy,
                                       reserves: reserves, hills: keptHills, island: islandPolygon, canyon: canyon)
        self.terrain = terrain
        for tree in terrain.foothillPines(avoiding: forest, occupancy: occupancy) {
            occupancy.register(center: (tree.x, tree.y), half: CityVoxelTree.pine.trunkRadius(tree), tag: .tree)
            forest.append(tree)
        }
        let sortedForest = forest.sorted {
            ($0.x + $0.y) != ($1.x + $1.y) ? ($0.x + $0.y) < ($1.x + $1.y) : $0.x < $1.x
        }
        self.forest = sortedForest
        var raised: [TreeFoot: (z: CGFloat, receiver: Path)] = [:]
        var forestProjected: [CGRect] = [], forestShadows: [CGRect] = []
        forestProjected.reserveCapacity(sortedForest.count)
        forestShadows.reserveCapacity(sortedForest.count)
        for tree in sortedForest {
            let z = max(0, terrain.elevation(tree.x, tree.y))
            if z > 0 {
                let radius = CityVoxelTree.model(for: tree).trunkRadius(tree) * 2.5
                raised[TreeFoot(x: tree.x, y: tree.y)] = (z, terrain.contactSurface(x: tree.x, y: tree.y, radius: radius, z: z))
            }
            forestProjected.append(Self.forestTreeProjectedBounds(tree, baseZ: z))
            forestShadows.append(Self.forestTreeShadowBounds(tree, baseZ: z))
        }
        self.raisedForest = raised
        self.forestIndex = ProjectedCullIndex(bounds: forestProjected)
        self.forestShadowIndex = ProjectedCullIndex(bounds: forestShadows)
        self.occupancy = occupancy
        let puddles = scape.roadNetwork.puddles(avoiding: chasm)
        self.puddleAnchors = puddles
        self.puddleInk = puddles.map(CityWeatherFX.puddleInk)
        self.puddleIndex = ProjectedCullIndex(bounds: puddles.map(\.projectedBounds))

        let plotBounds = scape.plots.map(Self.renderBounds)
        self.framedPlotScreenBounds = plotBounds
        var slab = ground.boundingRect
        slab.size.height += 64
        if let rim = canyon?.rim {
            let channel = CityWorldBox(x: rim.minX, y: rim.minY, w: rim.width, d: rim.height,
                                       z0: CanyonTerrain.riverbedZ, z1: 0)
            slab = slab.union(channel.projectedBounds)
        }
        let groundBounds = slab.union(terrain.projectedBounds)
        self.projectedGroundBounds = groundBounds
        self.framedWorldBounds = plotBounds.reduce(groundBounds) { $0.union($1) }
        self.propIndex = ProjectedCullIndex(bounds: placement.props.map(Self.propProjectedBounds))
        self.propShadowIndex = ProjectedCullIndex(bounds: self.placement.props.map(Self.propShadowBounds))
        var signature = [
            2,
            scape.roadNetwork.segments.count,
            scape.roadNetwork.intersections.count,
            scape.roadNetwork.crosswalks.count,
            roadBatches.first { $0.layer == .city }?.paint.sidewalk.isEmpty == false ? 1 : 0,
            scape.plots.count,
            scape.parkingLots.count,
        ]
        func appendRect(_ rect: CGRect) {
            for value in [rect.minX, rect.minY, rect.width, rect.height] {
                signature.append(Int((value * 1000).rounded()))
            }
        }
        for plot in scape.plots { appendRect(CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d)) }
        for lot in scape.parkingLots {
            appendRect(lot.rect)
            appendRect(lot.drivewayRect)
        }
        self.geometrySignature = signature
    }

    func matchesFramedScape(_ scape: CityScape) -> Bool {
        guard scape.plots.count == framedPlotScreenBounds.count else { return false }
        for (plot, cached) in zip(scape.plots, framedPlotScreenBounds) where Self.renderBounds(for: plot) != cached {
            return false
        }
        return true
    }

    func forestIndices(intersecting rect: CGRect) -> [Int] {
        forestIndex.indices(intersecting: rect)
    }

    func forestSurfaceZ(_ tree: Tree) -> CGFloat {
        raisedForest[TreeFoot(x: tree.x, y: tree.y)]?.z ?? 0
    }

    func forestShadowReceiver(_ tree: Tree) -> Path? {
        raisedForest[TreeFoot(x: tree.x, y: tree.y)]?.receiver
    }

    func forestShadowIndices(intersecting rect: CGRect) -> [Int] {
        forestShadowIndex.indices(intersecting: rect)
    }

    func propIndices(intersecting rect: CGRect) -> [Int] {
        propIndex.indices(intersecting: rect)
    }

    func propShadowIndices(intersecting rect: CGRect) -> [Int] {
        propShadowIndex.indices(intersecting: rect)
    }

    static func forestTreeProjectedBounds(_ tree: Tree, baseZ: CGFloat = 0) -> CGRect {
        CityVoxelTree.model(for: tree).visualBounds(tree, baseZ: baseZ, includeWind: true).insetBy(dx: -8, dy: -8)
    }

    /// The crown plus the longest sun shadow it lays on the ground.
    static func forestTreeShadowBounds(_ tree: Tree, baseZ: CGFloat = 0) -> CGRect {
        let foot = IsoProjection.project(tree.x, tree.y, 0)
        let voxel = CityVoxelTree.model(for: tree).visualBounds(tree, includeWind: true)
        let shadow = CityLighting.castShadowMargin(height: voxel.height / IsoProjection.fz)
        return forestTreeProjectedBounds(tree, baseZ: baseZ)
            .union(CGRect(origin: foot, size: .zero).insetBy(dx: -shadow.width - 8, dy: -shadow.height - 8))
    }

    static func propProjectedBounds(_ prop: CityPlacementPlan.Prop) -> CGRect {
        // The voxel stamp's contact shadow falls a few pixels past the box.
        prop.worldBox.projectedBounds.insetBy(dx: -12, dy: -12)
    }

    static func propShadowBounds(_ prop: CityPlacementPlan.Prop) -> CGRect {
        let shadow = CityLighting.castShadowMargin(height: prop.worldBox.maxZ)
        return propProjectedBounds(prop).insetBy(dx: -shadow.width, dy: -shadow.height)
    }

    /// Uniform grid over projected space. Query returns original indices in
    /// ascending order so painter insertion order stays stable.
    struct ProjectedCullIndex: Sendable {
        private struct Grid: Sendable {
            let extent: CGRect
            let pitch: CGSize
            let columns: Int
            let rows: Int

            init(extent: CGRect, minimumPitch: CGFloat) {
                self.extent = extent
                let width = extent.isNull ? 0 : extent.width
                let height = extent.isNull ? 0 : extent.height
                columns = min(128, Int(ceil(width / minimumPitch)) + 1)
                rows = min(128, Int(ceil(height / minimumPitch)) + 1)
                pitch = CGSize(width: max(minimumPitch, width / CGFloat(columns)),
                               height: max(minimumPitch, height / CGFloat(rows)))
            }

            func cells(_ rect: CGRect) -> (x: ClosedRange<Int>, y: ClosedRange<Int>) {
                func column(_ x: CGFloat) -> Int {
                    Int(((x - extent.minX) / pitch.width).rounded(.down)).clamped(to: 0...(columns - 1))
                }
                func row(_ y: CGFloat) -> Int {
                    Int(((y - extent.minY) / pitch.height).rounded(.down)).clamped(to: 0...(rows - 1))
                }
                return (column(rect.minX)...column(rect.maxX), row(rect.minY)...row(rect.maxY))
            }
        }

        private let grid: Grid
        private let buckets: [[Int]]
        private let firstCells: [(x: Int, y: Int)]
        let bounds: [CGRect]

        init(bounds: [CGRect], cellSize: CGFloat = 32) {
            self.bounds = bounds
            let grid = Grid(extent: bounds.reduce(CGRect.null) { $0.union($1) }, minimumPitch: max(8, cellSize))
            self.grid = grid
            var buckets = [[Int]](repeating: [], count: grid.columns * grid.rows)
            var firstCells = [(x: Int, y: Int)](repeating: (0, 0), count: bounds.count)
            for (index, rect) in bounds.enumerated() where !rect.isNull {
                let cells = grid.cells(rect)
                firstCells[index] = (cells.x.lowerBound, cells.y.lowerBound)
                for row in cells.y {
                    for col in cells.x { buckets[row * grid.columns + col].append(index) }
                }
            }
            self.buckets = buckets
            self.firstCells = firstCells
        }

        func indices(intersecting rect: CGRect) -> [Int] {
            let clipped = rect.intersection(grid.extent)
            guard !clipped.isNull else { return [] }
            if clipped == grid.extent { return bounds.indices.filter { !bounds[$0].isNull } }
            let cells = grid.cells(clipped)
            var hits: [Int] = []
            for row in cells.y {
                for col in cells.x {
                    for index in buckets[row * grid.columns + col] {
                        // Emit at the first common cell; no per-query visitation bitmap.
                        let first = firstCells[index]
                        if max(first.x, cells.x.lowerBound) == col, max(first.y, cells.y.lowerBound) == row,
                           bounds[index].intersects(rect) {
                            hits.append(index)
                        }
                    }
                }
            }
            hits.sort()
            return hits
        }

        func intersectsAny(_ rect: CGRect) -> Bool {
            let clipped = rect.intersection(grid.extent)
            guard !clipped.isNull else { return false }
            let cells = grid.cells(clipped)
            for row in cells.y {
                for col in cells.x where buckets[row * grid.columns + col].contains(where: { bounds[$0].intersects(rect) }) {
                    return true
                }
            }
            return false
        }
    }

    func roadCondition(scape: CityScape, stages: [AbandonmentStage], lamps: [CityRoadLampKey: AbandonmentStage],
                       reusing previous: CityRoadClosures?, reclaimedPlots: Set<String> = []) -> CityRoadCondition? {
        guard !lamps.isEmpty || !reclaimedPlots.isEmpty || stages.contains(where: { $0 != .maintained }) else { return nil }
        let paint = Self.makeRoadPaint(scape: scape, wear: Array(zip(roadFrontages.spans, stages)))
        let asphalt = Self.pavedPath(paint, includeCivic: canyon == nil)
        let wet = puddleAnchors.indices.filter { asphalt.contains(puddleAnchors[$0].projected) }
        let puddles = wet.map { puddleAnchors[$0] }
        let detected = roadFrontages.closures(stages: stages)
        let closures = detected.isEmpty ? .empty : previous.flatMap {
            $0.footprints == detected.footprints ? $0 : nil
        } ?? detected
        return CityRoadCondition(paint: paint, lamps: lamps, asphalt: asphalt, puddles: puddles,
                                 puddleInk: wet.map { puddleInk[$0] },
                                 puddleIndex: ProjectedCullIndex(bounds: puddles.map(\.projectedBounds)),
                                 closures: closures, inactivePropSurfaces:
                                    roadFrontages.inactivePropSurfaces(stages: stages, reclaimedPlots: reclaimedPlots))
    }

    private static func pavedPath(_ paint: [RoadPaintBatch], includeCivic: Bool) -> Path {
        var path = Path()
        for batch in paint where batch.stage < .derelict && (includeCivic || batch.layer != .civic) {
            path.addPath(batch.paint.asphalt)
        }
        return path
    }

    /// Projected sidewalk and curb bands, joined asphalt, and markings.
    private static func makeRoadPaint(scape: CityScape, wear: [(CityRoadFrontages.Span, AbandonmentStage)] = []) -> [RoadPaintBatch] {
        struct Style: Hashable {
            let layer: CityRoadNetwork.Layer
            let stage: AbandonmentStage
        }
        let network = scape.roadNetwork
        var paint = Dictionary(uniqueKeysWithValues: CityRoadNetwork.Layer.allCases.map {
            (Style(layer: $0, stage: .maintained), RoadPaint())
        })
        func add(_ corners: [CGPoint], to path: inout Path) {
            guard !corners.isEmpty else { return }
            path.addLines(corners.map { IsoProjection.project($0.x, $0.y) })
            path.closeSubpath()
        }
        // Add round patches only at interior joints; the two exposed ends
        // are square, including the flush seam at the bridge.
        let country = network.segments.filter { $0.layer == .country }
        if let first = country.first {
            var layer = RoadPaint()
            for segment in country {
                add(CityRoadNetwork.quad(segment.a, segment.b, half: segment.half,
                                         startExtension: 0, endExtension: 0), to: &layer.asphalt)
                let start = CityBridge.approach.first
                let trim = start.map { segment.a == CGPoint(x: $0.0, y: $0.1) } == true
                    ? -CityRoadNetwork.countryTurnaround : 0
                add(CityRoadNetwork.quad(segment.a, segment.b, half: 0.08,
                                         startExtension: trim, endExtension: 0), to: &layer.goldSolid)
            }
            for sample in CityBridge.approach.dropFirst().dropLast() {
                func joint(radius: CGFloat) -> [CGPoint] {
                    (0..<24).map { step in
                        let angle = -2 * CGFloat.pi * CGFloat(step) / 24
                        return CGPoint(x: sample.0 + radius * cos(angle), y: sample.1 + radius * sin(angle))
                    }
                }
                add(joint(radius: first.half), to: &layer.asphalt)
                add(joint(radius: 0.08), to: &layer.goldSolid)
            }
            paint[Style(layer: .country, stage: .maintained)] = layer
        }
        let grouped = Dictionary(grouping: wear, by: { $0.0.road })
        let curb = CityRoadNetwork.curbWidth
        for (index, road) in network.segments.enumerated() where road.layer != .country {
            var pieces: [(CGPoint, CGPoint, AbandonmentStage)] = []
            for (span, stage) in grouped[index] ?? [] {
                if let last = pieces.last, last.2 == stage {
                    pieces[pieces.count - 1].1 = span.segment.b
                } else {
                    pieces.append((span.segment.a, span.segment.b, stage))
                }
            }
            if pieces.isEmpty { pieces.append((road.a, road.b, .maintained)) }
            var gaps = network.markingGaps(on: road)
            for lot in scape.parkingLots where cityPointSegmentDistance(lot.roadAccess, road.a, road.b) < 0.0001 {
                let station = road.isHorizontal ? lot.roadAccess.x : lot.roadAccess.y
                gaps.append((station - 1.7)...(station + 1.7))
            }
            for (a, b, stage) in pieces {
                let segment = CityRoadNetwork.Segment(a: a, b: b, half: road.half, marking: road.marking,
                                                      layer: road.layer, hasSidewalks: road.hasSidewalks)
                let style = Style(layer: road.layer, stage: stage)
                var batch = paint[style, default: RoadPaint()]
                let sidewalk = CityRoadNetwork.sidewalkWidth(forHalf: road.half)
                let startCap = a == road.a ? network.capExtension(of: road, atStart: true) : 0
                let endCap = b == road.b ? network.capExtension(of: road, atStart: false) : 0
                if stage < .overgrown, segment.hasSidewalks {
                    let startWalk = a == road.a ? startCap + sidewalk : 0
                    let endWalk = b == road.b ? endCap + sidewalk : 0
                    add(CityRoadNetwork.quad(a, b, half: road.half + sidewalk,
                                             startExtension: startWalk, endExtension: endWalk), to: &batch.sidewalk)
                    add(CityRoadNetwork.quad(a, b, half: road.half + curb,
                                             startExtension: startCap + (a == road.a ? curb : 0),
                                             endExtension: endCap + (b == road.b ? curb : 0)), to: &batch.curb)
                    let lip = curb * 0.42
                    add(CityRoadNetwork.quad(a, b, half: road.half + lip,
                                             startExtension: startCap + (a == road.a ? lip : 0),
                                             endExtension: endCap + (b == road.b ? lip : 0)), to: &batch.curbLip)
                    appendSidewalkJoints(for: segment, sidewalk: sidewalk, startExtension: startWalk,
                                         endExtension: endWalk, to: &batch.sidewalkJoints)
                }
                if stage < .derelict {
                    add(CityRoadNetwork.quad(a, b, half: road.half,
                                             startExtension: startCap, endExtension: endCap), to: &batch.asphalt)
                }
                if stage < .overgrown, segment.half >= 1 {
                    appendMarkings(for: segment, gaps: gaps, to: &batch, add: add)
                }
                if stage != .maintained { appendRoadWear(segment, stage: stage, to: &batch) }
                paint[style] = batch
            }
        }
        func markingStage(at center: CGPoint, horizontal: Bool) -> AbandonmentStage {
            wear.first { span, _ in
                span.segment.layer == .city && span.segment.isHorizontal == horizontal
                    && cityPointSegmentDistance(center, span.segment.a, span.segment.b) < 0.0001
            }?.1 ?? .maintained
        }
        for crosswalk in network.crosswalks {
            let stage = markingStage(at: crosswalk.center, horizontal: crosswalk.crossesHorizontal)
            guard stage < .overgrown else { continue }
            appendZebra(crosswalk, to: &paint[Style(layer: .city, stage: stage), default: RoadPaint()].zebra, add: add)
        }
        for approach in scape.trafficControl.approaches {
            let bar = approach.bar
            let center = CGPoint(x: approach.stopLine.x - approach.right.dx * approach.laneOffset,
                                 y: approach.stopLine.y - approach.right.dy * approach.laneOffset)
            let stage = markingStage(at: center, horizontal: approach.direction.dx != 0)
            guard stage < .overgrown else { continue }
            add([CGPoint(x: bar.minX, y: bar.minY), CGPoint(x: bar.maxX, y: bar.minY),
                 CGPoint(x: bar.maxX, y: bar.maxY), CGPoint(x: bar.minX, y: bar.maxY)],
                to: &paint[Style(layer: .city, stage: stage), default: RoadPaint()].stopBars)
        }
        return CityRoadNetwork.Layer.allCases.flatMap { layer in
            AbandonmentStage.allCases.reversed().compactMap { stage in
                paint[Style(layer: layer, stage: stage)].map { RoadPaintBatch(layer: layer, stage: stage, paint: $0) }
            }
        }
    }

    /// Shared station coordinates for joints, lines and wear.
    private struct RoadAxis {
        let start: CGPoint
        let dx: CGFloat
        let dy: CGFloat
        let length: CGFloat
        var origin: CGFloat { start.x * dx + start.y * dy }

        init(_ road: CityRoadNetwork.Segment) {
            start = road.a
            let x = road.b.x - road.a.x, y = road.b.y - road.a.y
            length = hypot(x, y)
            dx = x / length
            dy = y / length
        }

        func point(_ along: CGFloat, _ across: CGFloat) -> CGPoint {
            CGPoint(x: start.x + along * dx - across * dy, y: start.y + along * dy + across * dx)
        }

        func project(_ along: CGFloat, _ across: CGFloat) -> CGPoint {
            let p = point(along, across)
            return IsoProjection.project(p.x, p.y)
        }
    }

    /// Square world texels preserve the isometric pixel language. Deterioration
    /// is seeded by world station, so it never crawls when the camera pans.
    private static func appendRoadWear(
        _ road: CityRoadNetwork.Segment, stage: AbandonmentStage, to paint: inout RoadPaint
    ) {
        let axis = RoadAxis(road)
        let sidewalk = CityRoadNetwork.sidewalkWidth(forHalf: road.half)
        func tile(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat, into path: inout Path) {
            path.move(to: axis.project(a, c))
            path.addLine(to: axis.project(b, c))
            path.addLine(to: axis.project(b, d))
            path.addLine(to: axis.project(a, d))
            path.closeSubpath()
        }
        let pitch: CGFloat = stage == .weathered ? 2.6 : stage == .overgrown ? 0.92 : 0.57
        let origin = axis.origin
        let crossStation = road.a.x * axis.dy + road.a.y * axis.dx
        let first = Int((origin / pitch).rounded(.down))
        let last = Int(((origin + axis.length) / pitch).rounded(.down))
        for i in first...last {
            let start = max(0, CGFloat(i) * pitch - origin)
            let end = min(axis.length, CGFloat(i + 1) * pitch - origin)
            guard end - start > 0.06 else { continue }
            let seed = i &* 73_856_093 ^ Int((crossStation * 64).rounded()) &* 19_349_663
            let sign: CGFloat = seed & 8 == 0 ? -1 : 1
            let grain = CGFloat((seed >> 4) & 7) / 7
            let center = start + (end - start) * (0.25 + 0.35 * grain)
            let edge = road.half
            switch stage {
            case .maintained: break
            case .weathered, .overgrown:
                let opening: CGFloat = stage == .weathered ? 0.065 : 0.115
                let steps = stage == .weathered ? 5 : 7
                for j in 0..<steps {
                    let along = center + CGFloat(j / 2) * opening * (grain > 0.5 ? 0.74 : -0.74)
                    let across = sign * (edge - CGFloat(j + 1) * opening * 1.6)
                    if along >= start, along + opening < end {
                        tile(along, along + opening, across - opening, across + opening, into: &paint.cracks)
                        if j == 2, along + opening * 3 < end {
                            tile(along + opening, along + opening * 3, across - opening / 2, across + opening / 2,
                                 into: &paint.cracks)
                        }
                    }
                }
                if stage == .overgrown {
                    let verge = edge + sidewalk
                    for side: CGFloat in [-1, 1] {
                        let buckle: CGFloat = (side == sign ? grain - 0.5 : 0.5 - grain) * 0.15
                        let stop = max(start, end - (0.11 + grain * 0.22))
                        let inner = edge + min(0, buckle), outer = verge + buckle
                        if stop > start {
                            tile(start, stop, min(side * inner, side * outer), max(side * inner, side * outer),
                                 into: &paint.sidewalk)
                            let curb = edge + 0.135 + buckle
                            tile(start, stop, min(side * inner, side * curb), max(side * inner, side * curb),
                                 into: &paint.curb)
                        }
                    }
                    if seed & 3 != 0 {
                        let rubble = sign * (edge + grain * sidewalk)
                        tile(start, min(end, start + 0.28), rubble - 0.19, rubble + 0.14, into: &paint.rubble)
                    }
                    let clump = sign * (edge - 0.12 + grain * sidewalk)
                    tile(start, min(end, start + 0.22), clump - 0.11, clump + 0.11, into: &paint.weeds)
                    tile(center, min(end, center + 0.14), clump - 0.22, clump - 0.10, into: &paint.weeds)
                }
            case .derelict, .reclaimed:
                if stage == .derelict {
                    let r = edge * (0.76 + grain * 0.21)
                    tile(start, end, -r, r, into: &paint.asphalt)
                    for side: CGFloat in [-1, 1] {
                        let track = side * edge * (0.40 + grain * 0.09)
                        tile(start, end, track - 0.11, track + 0.11, into: &paint.tracks)
                    }
                    if seed & 3 == 1 {
                        let chip = sign * edge * grain * 0.83
                        tile(center, min(end, center + 0.12), chip - 0.05, chip + 0.055, into: &paint.rubble)
                    }
                }
                let curb = sign * (edge + 0.05 + grain * 0.28)
                if seed & (stage == .reclaimed ? 7 : 3) != 0 {
                    tile(center, min(end, center + 0.10 + grain * 0.17), curb - 0.08, curb + 0.08,
                         into: &paint.rubble)
                }
                if stage == .reclaimed || seed & 3 == 0 {
                    let tufts = sign * edge * (grain - 0.35)
                    tile(start, min(end, start + 0.22), tufts - 0.18, tufts + 0.18, into: &paint.weeds)
                    tile(center, min(end, center + 0.15), curb - 0.14, curb + 0.09, into: &paint.weeds)
                }
            }
        }
    }

    /// Transverse slab joints are laid out on a world grid, including the
    /// extended sidewalk at corners. Later paint passes cover junctions and
    /// driveways exactly as they do the concrete underneath.
    private static func appendSidewalkJoints(
        for segment: CityRoadNetwork.Segment, sidewalk: CGFloat,
        startExtension: CGFloat, endExtension: CGFloat, to path: inout Path
    ) {
        let axis = RoadAxis(segment)
        let origin = axis.origin, pitch: CGFloat = 1.5
        let inner = segment.half + CityRoadNetwork.curbWidth, outer = segment.half + sidewalk
        var station = ((origin - startExtension) / pitch).rounded(.up) * pitch
        while station < origin + axis.length + endExtension {
            let along = station - origin
            path.move(to: axis.project(along, inner))
            path.addLine(to: axis.project(along, outer))
            path.move(to: axis.project(along, -inner))
            path.addLine(to: axis.project(along, -outer))
            station += pitch
        }
    }

    /// Centreline paint. Dash phase is anchored to world coordinates so the
    /// rhythm never restarts at a junction; boulevards carry a gold double
    /// line (one solid line at province zoom), streets a white single dash.
    private static func appendMarkings(
        for segment: CityRoadNetwork.Segment,
        gaps: [ClosedRange<CGFloat>],
        to paint: inout RoadPaint,
        add: (_ corners: [CGPoint], _ path: inout Path) -> Void
    ) {
        let axis = RoadAxis(segment)
        guard axis.length > 1.6 else { return }
        let origin = axis.origin, lo = origin + 0.5, hi = origin + axis.length - 0.5
        func line(_ from: CGFloat, _ to: CGFloat, offset: CGFloat, width: CGFloat, into path: inout Path) {
            add(CityRoadNetwork.quad(axis.point(from - origin, offset), axis.point(to - origin, offset),
                                     half: width / 2, startExtension: 0, endExtension: 0), &path)
        }
        func dashes(_ length: CGFloat, width: CGFloat, offset: CGFloat = 0, into path: inout Path) {
            let period: CGFloat = 2
            var start = (lo / period).rounded(.up) * period
            while start + length <= hi {
                let end = start + length
                if !gaps.contains(where: { $0.lowerBound < end && $0.upperBound > start }) {
                    line(start, end, offset: -offset, width: width, into: &path)
                    if offset != 0 { line(start, end, offset: offset, width: width, into: &path) }
                }
                start += period
            }
        }
        if segment.marking == .boulevard {
            var start = lo
            for gap in gaps.sorted(by: { $0.lowerBound < $1.lowerBound }) where gap.upperBound > lo && gap.lowerBound < hi {
                if gap.lowerBound - start > 0.4 { line(start, gap.lowerBound, offset: 0, width: 0.22, into: &paint.goldSolid) }
                start = max(start, gap.upperBound)
            }
            if hi - start > 0.4 { line(start, hi, offset: 0, width: 0.22, into: &paint.goldSolid) }
            dashes(1.2, width: 2 * (CityRoadNetwork.boulevardPaintHalfWidth - 0.16), offset: 0.16, into: &paint.goldDashes)
        } else {
            dashes(0.9, width: 0.10, into: &paint.streetDashes)
        }
        // Mark the outer edge of the travel strip, leaving a shoulder alongside.
        let lane = CityRoadNetwork.rightLaneBounds(half: segment.half, marking: segment.marking)
        if segment.half - lane.upperBound >= 0.22 {
            dashes(0.72, width: 0.07, offset: lane.upperBound + 0.035, into: &paint.streetDashes)
        }
    }

    /// Zebra bars run along the road, stacked across it curb to curb.
    private static func appendZebra(
        _ crosswalk: CityRoadNetwork.Crosswalk,
        to path: inout Path,
        add: (_ corners: [CGPoint], _ path: inout Path) -> Void
    ) {
        let pitch: CGFloat = 0.6, bar: CGFloat = 0.3, inset: CGFloat = 0.2
        let span = crosswalk.roadHalf * 2 - inset * 2
        let count = Int((span + pitch - bar) / pitch)
        guard count > 0 else { return }
        let first = -(CGFloat(count - 1) * pitch) / 2
        let depth = CityRoadNetwork.crosswalkDepth
        for index in 0..<count {
            let across = first + CGFloat(index) * pitch
            let rect = crosswalk.crossesHorizontal
                ? CGRect(x: crosswalk.center.x - depth / 2, y: crosswalk.center.y + across - bar / 2, width: depth, height: bar)
                : CGRect(x: crosswalk.center.x + across - bar / 2, y: crosswalk.center.y - depth / 2, width: bar, height: depth)
            add([
                CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY),
            ], &path)
        }
    }

    private static func forestHash(_ value: String) -> UInt {
        value.utf8.reduce(2_166_136_261) { ($0 ^ UInt($1)) &* 16_777_619 }
    }

    private static func seededPoint(in rect: CGRect, hash: UInt) -> CGPoint {
        CGPoint(x: rect.minX + CGFloat(hash % 997) / 997 * rect.width,
                y: rect.minY + CGFloat((hash >> 10) % 991) / 991 * rect.height)
    }

    private static func square(_ center: CGPoint, half: CGFloat) -> CGRect {
        CGRect(x: center.x - half, y: center.y - half, width: 2 * half, height: 2 * half)
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }

    private static func polylineDistance(from point: CGPoint, to line: [(CGFloat, CGFloat)]) -> CGFloat {
        guard let first = line.first else { return .infinity }
        if line.count == 1 { return hypot(point.x - first.0, point.y - first.1) }
        var best = CGFloat.infinity
        var previous = CGPoint(x: first.0, y: first.1)
        for (x, y) in line.dropFirst() {
            let next = CGPoint(x: x, y: y)
            best = min(best, cityPointSegmentDistance(point, previous, next))
            previous = next
        }
        return best
    }

    static func groundBounds(plots: [CityPlot]) -> CGRect {
        var bounds = plots.reduce(CityBridge.deck) { bounds, plot in
            bounds.union(CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d))
        }
        for (x, y) in CityBridge.approach + CityScape.riverPolygon() {
            bounds = bounds.union(CGRect(x: x, y: y, width: 0, height: 0))
        }
        var ground = bounds.insetBy(dx: -16, dy: -16)
        // The golem's southern terrace needs solid ground beyond the
        // recessed valley, even on a layout with an incomplete last row.
        let civic = plots.filter(\.isCivic)
        if let rim = CityWorldLayout.valleyBounds(plots: civic, ground: ground, gate: nil) {
            let center = CityVoxelTitan.center(in: ground)
            let terrace = CityVoxelGolemTerrace.deckFootprint(center: center)
            ground.size.height += max(0, ceil(rim.maxY + 2 - terrace.minY))
        }
        return ground
    }

    static func projectedCorners(_ rect: CGRect, z: CGFloat = 0) -> [CGPoint] {
        [IsoProjection.project(rect.minX, rect.minY, z), IsoProjection.project(rect.maxX, rect.minY, z),
         IsoProjection.project(rect.maxX, rect.maxY, z), IsoProjection.project(rect.minX, rect.maxY, z)]
    }

    private static func closedPath(_ points: [CGPoint]) -> Path {
        var path = Path()
        path.addLines(points)
        path.closeSubpath()
        return path
    }

    static func renderBounds(for plot: CityPlot) -> CGRect {
        guard plot.isCivic else { return plot.screenBounds() }
        // Include both extremes even when the deck and rim are off screen:
        // a lower support, waterfall or roof can still project into the view.
        return LandingSite(plot: plot).sweptBounds.projectedBounds.union(plot.screenBounds())
    }
}

// MARK: - World units and projection

/// Shared ruler for voxel models and world placement.
enum CityScale {
    static let groundTexelsPerWorldUnit = CityVoxelStack.groundTexelsPerWorldUnit

    static func world(_ texels: Int) -> CGFloat { CGFloat(texels) / groundTexelsPerWorldUnit }
    static func texels(_ world: CGFloat) -> Int { Int((world * groundTexelsPerWorldUnit).rounded()) }

    static let plotSlabHeightTexels = 6
    static var plotSlabHeight: CGFloat { world(plotSlabHeightTexels) }

    struct Extent {
        let lengthTexels: Int
        let widthTexels: Int
        let heightTexels: Int

        init(_ lengthTexels: Int, _ widthTexels: Int, _ heightTexels: Int) {
            self.lengthTexels = lengthTexels
            self.widthTexels = widthTexels
            self.heightTexels = heightTexels
        }

        var length: CGFloat { CityScale.world(lengthTexels) }
        var width: CGFloat { CityScale.world(widthTexels) }
        var height: CGFloat { CityScale.world(heightTexels) }
    }

    static let humanHeightTexels = 24
    static let humanShoulderTexels = 10
    static let umbrellaHeightTexels = 30
    static let humanSittingHeightTexels = 21
    static let corgiHeightTexels = 7
    static let corgiLengthTexels = 17
    static let corgiWidthTexels = 6
    static let corgiSittingHeightTexels = 7
    static var humanHeight: CGFloat { world(humanHeightTexels) }
    static var humanShoulder: CGFloat { world(humanShoulderTexels) }
    static var umbrellaHeight: CGFloat { world(umbrellaHeightTexels) }
    static var humanSittingHeight: CGFloat { world(humanSittingHeightTexels) }
    static var corgiHeight: CGFloat { world(corgiHeightTexels) }
    static var corgiLength: CGFloat { world(corgiLengthTexels) }
    static var corgiWidth: CGFloat { world(corgiWidthTexels) }
    static var corgiSittingHeight: CGFloat { world(corgiSittingHeightTexels) }

    enum Vehicle: String, CaseIterable {
        case sedan, taxi, van, serviceTruck

        /// The 24-texel pedestrian represents 1.8 m. On that ruler these
        /// bodies read 1.3× the length of a 4.4–4.9 m road vehicle.
        private var extent: Extent {
            switch self {
            case .sedan: Extent(76, 32, 24)
            case .taxi: Extent(76, 32, 28)
            case .van: Extent(82, 34, 31)
            case .serviceTruck: Extent(84, 34, 31)
            }
        }

        /// Largest reach from the pivot at any heading, including turns.
        static let maximumTurningRadius = hypot(serviceTruck.length, serviceTruck.width) / 2

        var lengthTexels: Int { extent.lengthTexels }
        var widthTexels: Int { extent.widthTexels }
        var heightTexels: Int { extent.heightTexels }
        var wheelDiameterTexels: Int { self == .serviceTruck ? 12 : 10 }
        var length: CGFloat { extent.length }
        var width: CGFloat { extent.width }
        var height: CGFloat { extent.height }
        var wheelDiameter: CGFloat { CityScale.world(wheelDiameterTexels) }
    }

    enum Watercraft {
        static let ferry = Extent(120, 40, 60)
        static let rowboat = Extent(60, 28, 14)
        static let duck = Extent(10, 4, 5)
    }

    enum Prop {
        static let hydrant = Extent(10, 10, 10)
        static let mailbox = Extent(14, 10, 18)
        static let bench = Extent(28, 10, 15)
        static let planter = Extent(16, 16, 15)
        static let streetLamp = Extent(16, 16, 94)
        static let serverRack = Extent(20, 20, 32)
        static let loadingPallet = Extent(28, 24, 20)
        static let campTent = Extent(34, 28, 20)
        static let campBackpack = Extent(6, 4, 7)
        static let campThermos = Extent(2, 2, 4)
        static let campLogBench = Extent(22, 8, CityScale.campLogBenchSeatHeightTexels)
        static let campMug = Extent(3, 2, 2)
        static let campBedroll = Extent(14, 10, 3)
        static let campfire = Extent(16, 14, 13)
        static let fountain = Extent(96, 96, 30)
        static let cart = Extent(46, 46, 56)
        static let picnicBlanket = Extent(50, 40, 2)
        static let picnicBasket = Extent(10, 8, 8)
        static let kite = Extent(12, 2, 12)
        static let playBall = Extent(6, 6, 6)
        static let gardenBed = Extent(28, 16, 8)
        static let wateringCan = Extent(8, 6, 6)
        static let bistroTable = Extent(16, 16, 11)
        static let bistroChair = Extent(8, 8, 12)
    }

    static let benchSeatHeightTexels = 7
    static let campLogBenchSeatHeightTexels = benchSeatHeightTexels
    static let bistroChairSeatHeightTexels = benchSeatHeightTexels
    static var benchSeatHeight: CGFloat { world(benchSeatHeightTexels) }
    static var campLogBenchSeatHeight: CGFloat { world(campLogBenchSeatHeightTexels) }
    static let sidewalkWidth: CGFloat = 1

    static let minBuildingDoorHeightTexels = 31
    static let minBuildingDoorWidthTexels = 17
    static var minBuildingDoorHeight: CGFloat { world(minBuildingDoorHeightTexels) }
    static var minBuildingDoorWidth: CGFloat { world(minBuildingDoorWidthTexels) }

    static let plotTreeHeightTexels = 123...165
    static let woodlandTreeHeightTexels = 166...223
    static var minPlotTreeHeight: CGFloat { world(plotTreeHeightTexels.lowerBound) }
    static let giantTreeHeightTexels = 166
    static let giantTreeTrunkRadiusTexels = 13
    static let giantTreeScale: CGFloat = 4
    static var giantTreeHeight: CGFloat { world(giantTreeHeightTexels) * giantTreeScale }
    static var giantTreeTrunkRadius: CGFloat { world(giantTreeTrunkRadiusTexels) * giantTreeScale }
    static let campgroundScale: CGFloat = 1
    static let islandScale: CGFloat = 3
    static let titanScale = 34 * groundTexelsPerWorldUnit / 216
    static let kaijuScale: CGFloat = 6
}

struct CityCamera: Equatable, Sendable {
    var scale: CGFloat
    var translation: CGSize

    static let scaleRange: ClosedRange<CGFloat> = 0.6...8.0
    /// Allows fitted cameras below the interactive range while keeping inversion finite.
    static let minimumScale: CGFloat = 0.000_001

    func apply(_ p: CGPoint) -> CGPoint {
        CGPoint(
            x: p.x * scale + translation.width,
            y: p.y * scale + translation.height
        )
    }

    func invert(_ p: CGPoint) -> CGPoint {
        CGPoint(
            x: (p.x - translation.width) / scale,
            y: (p.y - translation.height) / scale
        )
    }

    mutating func zoom(by factor: CGFloat, anchor: CGPoint, fittedScale: CGFloat? = nil) {
        scale = Self.sanitizedScale(scale)
        let worldAtAnchor = invert(anchor)
        let floor = min(Self.scaleRange.lowerBound, fittedScale.map(Self.sanitizedScale) ?? scale)
        scale = (scale * factor).clamped(to: floor...Self.scaleRange.upperBound)
        translation = CGSize(
            width: anchor.x - worldAtAnchor.x * scale,
            height: anchor.y - worldAtAnchor.y * scale
        )
    }

    private static func sanitizedScale(_ scale: CGFloat) -> CGFloat {
        guard scale.isFinite else { return minimumScale }
        return min(max(scale, minimumScale), scaleRange.upperBound)
    }
    mutating func clampTranslation(worldScreenBounds: CGRect, viewport: CGSize) {
        guard !worldScreenBounds.isNull, !worldScreenBounds.isEmpty,
              viewport.width > 0, viewport.height > 0 else { return }

        let scaled = CGRect(
            x: worldScreenBounds.minX * scale,
            y: worldScreenBounds.minY * scale,
            width: worldScreenBounds.width * scale,
            height: worldScreenBounds.height * scale
        )
        let requiredVisibleWidth = min(scaled.width * 0.2, viewport.width)
        let requiredVisibleHeight = min(scaled.height * 0.2, viewport.height)
        let xRange = (requiredVisibleWidth - scaled.maxX)...(viewport.width - requiredVisibleWidth - scaled.minX)
        let yRange = (requiredVisibleHeight - scaled.maxY)...(viewport.height - requiredVisibleHeight - scaled.minY)
        translation = CGSize(
            width: translation.width.clamped(to: xRange),
            height: translation.height.clamped(to: yRange)
        )
    }

    /// Fits the world bounds into the viewport. `labelInset` reserves extra
    /// screen room below the content for the label stacks that hang beneath
    /// the lowest plots, biasing the chain toward frame center.
    static func fitting(worldScreenBounds: CGRect, in viewport: CGSize, margin: CGFloat, labelInset: CGFloat = 0) -> CityCamera {
        guard !worldScreenBounds.isNull, !worldScreenBounds.isEmpty,
              viewport.width > 0, viewport.height > 0 else {
            return CityCamera(scale: 1, translation: .zero)
        }

        let usableWidth = max(0, viewport.width - margin * 2)
        let usableHeight = max(0, viewport.height - margin * 2 - labelInset)
        let requestedFittingScale = min(
            usableWidth / worldScreenBounds.width,
            usableHeight / worldScreenBounds.height
        )
        let fittingScale = sanitizedScale(requestedFittingScale.nextDown)
        var camera = CityCamera(
            scale: fittingScale,
            translation: CGSize(
                width: viewport.width / 2 - worldScreenBounds.midX * fittingScale,
                height: (viewport.height - labelInset) / 2 - worldScreenBounds.midY * fittingScale
            )
        )
        camera.clampTranslation(worldScreenBounds: worldScreenBounds, viewport: viewport)
        return camera
    }
}

enum ZoomBand: Equatable, Sendable {
    case province
    case city
    case street

    init(scale: CGFloat) {
        switch scale {
        case ..<1.2:
            self = .province
        case ..<2.6:
            self = .city
        default:
            self = .street
        }
    }

    static func next(from current: ZoomBand, scale: CGFloat) -> ZoomBand {
        switch current {
        case .province:
            return ZoomBand(scale: scale)
        case .city:
            if scale >= 2.6 { return .street }
            if scale < 1.08 { return .province }
            return .city
        case .street:
            if scale < 1.08 { return .province }
            if scale < 2.35 { return .city }
            return .street
        }
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

/// Bit-for-bit deterministic random primitives ported from the reference city's JavaScript helpers.
enum CityRandom {
    /// Stateful Mulberry32 pseudo-random generator with JavaScript's UInt32 overflow semantics.
    struct Mulberry32: Sendable {
        private var state: UInt32

        /// Creates a generator from a stable unsigned 32-bit seed.
        init(seed: UInt32) {
            state = seed
        }

        /// Returns the next pseudo-random fraction in the half-open interval `[0, 1)`.
        mutating func next() -> Double {
            state &+= 0x6D2B_79F5
            var value = (state ^ (state >> 15)) &* (1 | state)
            value = (value &+ ((value ^ (value >> 7)) &* (61 | value))) ^ value
            return Double(value ^ (value >> 14)) / 4_294_967_296
        }
    }

    /// FNV-1a hashes UTF-16 code units, exactly matching JavaScript's `strHash` input semantics.
    static func stringHash(_ string: String) -> UInt32 {
        string.utf16.reduce(UInt32(2_166_136_261)) { hash, codeUnit in
            (hash ^ UInt32(codeUnit)) &* 16_777_619
        }
    }

    /// Maps two integer inputs deterministically to a fraction in `[0, 1)`.
    static func hashFraction(_ first: Int, _ second: Int) -> Double {
        var value = UInt32(truncatingIfNeeded: first) &* 374_761_393
        value ^= UInt32(truncatingIfNeeded: second) &* 668_265_263
        value = (value ^ (value >> 13)) &* 1_274_126_177
        value ^= value >> 16
        return Double(value) / 4_294_967_296
    }
}
