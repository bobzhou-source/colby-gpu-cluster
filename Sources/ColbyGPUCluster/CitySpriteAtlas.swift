import AppKit
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI

/// Thread-safe, lazy-decoding sprite atlas supporting static isometric plates,
/// multi-frame animated sheets, pre-baked turntables, and CoreGraphics
/// voxel sprite-stacks with seamless fallback when keys are absent.
final class CitySpriteAtlas: @unchecked Sendable {
    static let shared = CitySpriteAtlas()

    private final class GlobalState: @unchecked Sendable {
        let lock = NSLock()
        var enabled = true
    }

    private static let globalState = GlobalState()

    /// Global toggle for sprite rendering; when `false`, `hasSprite(key:)`
    /// always returns `false` and all draws fall back to procedural rendering.
    static var enabled: Bool {
        get {
            globalState.lock.lock()
            defer { globalState.lock.unlock() }
            return globalState.enabled
        }
        set {
            globalState.lock.lock()
            globalState.enabled = newValue
            globalState.lock.unlock()
        }
    }

    enum SpriteKind: String, Codable, Sendable {
        case `static`
        case sheet
        case turntable
        case stack
    }

    struct SpriteEntry: Codable, Equatable, Sendable {
        let kind: SpriteKind
        let file: String
        let emissiveFile: String?
        let pixelWidth: Int?
        let pixelHeight: Int?
        let anchorX: Double?
        let anchorY: Double?
        let worldWidth: Double?
        let worldHeight: Double?
        let footprintWidth: Double?
        // Sheet fields
        let cols: Int?
        let rows: Int?
        let frameCount: Int?
        let fps: Double?
        let supportsHorizontalFlip: Bool?
        // Turntable / Stack fields
        let angles: Int?
        let sliceCount: Int?
        let sliceWidth: Int?
        let sliceHeight: Int?
        let sliceSpacing: Double?
        let squash: Double?
        let angleOffset: Double?

        func projectedRect(
            key: Substring, at point: CGPoint, pixelWidth: Int, pixelHeight: Int,
            scaleMultiplier: CGFloat, defaultAnchorY: Double = 1, flipX: Bool = false
        ) -> CGRect {
            let aspect = CGFloat(pixelHeight) / CGFloat(max(1, pixelWidth))
            let width: CGFloat
            let height: CGFloat
            if let dimensions = CitySpriteAtlas.canonicalDimensions(for: key, aspect: aspect) {
                width = dimensions.width * scaleMultiplier
                height = dimensions.height * scaleMultiplier
            } else if let worldWidth {
                width = CGFloat(worldWidth) * IsoProjection.s * scaleMultiplier
                height = worldHeight.map { CGFloat($0) * IsoProjection.fz * scaleMultiplier } ?? width * aspect
            } else if let worldHeight {
                height = CGFloat(worldHeight) * IsoProjection.fz * scaleMultiplier
                width = height / max(0.000_1, aspect)
            } else {
                width = CGFloat(pixelWidth) * 0.25 * scaleMultiplier
                height = CGFloat(pixelHeight) * 0.25 * scaleMultiplier
            }
            let ax = CGFloat(anchorX ?? 0.5)
            return CGRect(
                x: point.x - (flipX ? 1 - ax : ax) * width,
                y: point.y - CGFloat(anchorY ?? defaultAnchorY) * height,
                width: width,
                height: height
            )
        }
    }

    /// Sprite entries describe one drawable frame, not the whole sheet.
    func projectedSpriteBounds(
        key: String, at point: CGPoint, scaleMultiplier: CGFloat = 1, flipX: Bool = false
    ) -> CGRect? {
        guard let entry = entry(forKey: key), entry.kind != .stack,
              let width = entry.pixelWidth, let height = entry.pixelHeight else { return nil }
        return entry.projectedRect(
            key: key[...], at: point, pixelWidth: width, pixelHeight: height, scaleMultiplier: scaleMultiplier,
            flipX: flipX && (entry.kind == .static || (entry.kind == .sheet && entry.supportsHorizontalFlip != false))
        )
    }

    /// Prefer scene geometry to old atlas metadata for assets that have a
    /// world-space counterpart. Keep the manifest pivot and frame indexing.
    private static func canonicalDimensions(for key: Substring, aspect: CGFloat) -> CGSize? {
        func box(_ length: CGFloat, _ width: CGFloat, _ height: CGFloat, round: Bool = false) -> CGSize {
            let span = round ? hypot(length, width) : length + width
            return CGSize(width: span * IsoProjection.s, height: span * IsoProjection.fy + height * IsoProjection.fz)
        }
        switch key {
        case "prop.fountain", "prop.fountain.anim":
            let prop = CityScale.Prop.fountain
            return box(prop.length, prop.width, prop.height, round: true)
        case "prop.cart":
            let prop = CityScale.Prop.cart
            return box(prop.length, prop.width, prop.height)
        case "prop.campfire.anim":
            let prop = CityScale.Prop.campfire
            return box(prop.length, prop.width, prop.height, round: true)
        case "prop.lantern":
            let height = CityScale.Prop.streetLamp.height * IsoProjection.fz
            return CGSize(width: height / aspect, height: height)
        case "prop.corgi.anim":
            return box(CityScale.corgiLength, CityScale.corgiWidth, CityScale.corgiHeight)
        case "vehicle.ferry":
            let ferry = CityScale.Watercraft.ferry
            return box(ferry.length, ferry.width, ferry.height)
        case "vehicle.rowboat":
            let rowboat = CityScale.Watercraft.rowboat
            return CGSize(width: rowboat.length * IsoProjection.s,
                          height: rowboat.width * IsoProjection.fy + rowboat.height * IsoProjection.fz)
        default:
            if key.hasPrefix("actor.") {
                let worldHeight = key.hasSuffix(".umbrella") ? CityScale.umbrellaHeight
                    : key.hasSuffix(".sit") ? CityScale.humanSittingHeight : CityScale.humanHeight
                let height = worldHeight * IsoProjection.fz
                return CGSize(width: max(CityScale.humanShoulder * IsoProjection.s, height / aspect), height: height)
            }
            if key.hasPrefix("vehicle."), let vehicle = CityScale.Vehicle(rawValue: String(key.dropFirst(8))) {
                return box(vehicle.length, vehicle.width, vehicle.height)
            }
            return nil
        }
    }

    struct SpriteManifest: Codable, Equatable, Sendable {
        let schemaVersion: Int
        let sprites: [String: SpriteEntry]
    }

    private struct ResolvedEntry {
        let entry: SpriteEntry
        let fileURL: URL
        let emissiveURL: URL?
    }

    private let lock = NSLock()
    private let explicitDirectoryURL: URL?
    private let instanceEnabled: Bool?
    private var loadedDirectoryURL: URL?
    private var loadedEnvDirectory: String?
    private var entries: [String: ResolvedEntry] = [:]
    /// Decoded source PNGs. Kept separate so tint/recolor churn cannot evict them.
    private let sourceCache: NSCache<NSString, CGImage>
    /// Tints, hue recolors, mosaics, slices, and stack bakes.
    private let variantCache: NSCache<NSString, CGImage>
    private let heroReliefCache: NSCache<NSString, CityHeroRelief> = {
        let cache = NSCache<NSString, CityHeroRelief>()
        cache.countLimit = 160
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    @MainActor private static var heroFrame: CityVoxelFrame?
    @MainActor private(set) static var heroLightOffset: (projected: CGPoint, worldZ: CGFloat) = (.zero, 0)

    /// Relight only eligible hero sprites drawn synchronously in this frame.
    /// The detached Core Graphics plate retains its original atlas path.
    @MainActor
    static func withHeroLighting<Result>(_ frame: CityVoxelFrame?, _ draw: () throws -> Result) rethrows -> Result {
        let previous = heroFrame
        let previousOffset = heroLightOffset
        heroFrame = frame
        heroLightOffset = (.zero, 0)
        defer {
            heroFrame = previous
            heroLightOffset = previousOffset
        }
        return try draw()
    }

    /// A translated composite can keep drawing at its local coordinates while
    /// querying lights at its actual world-XY ground point and elevation.
    @MainActor
    static func withHeroLightOriginOffset<Result>(
        _ projected: CGPoint, worldZ: CGFloat, _ draw: () throws -> Result
    ) rethrows -> Result {
        guard heroFrame != nil else { return try draw() }
        let previous = heroLightOffset
        heroLightOffset = (
            CGPoint(x: previous.projected.x + projected.x, y: previous.projected.y + projected.y),
            previous.worldZ + worldZ
        )
        defer { heroLightOffset = previous }
        return try draw()
    }

    /// Process-wide sprite env snapshot. Hot paths read these; they refresh
    /// only from `refreshEnvironment()` / `reload()`.
    private static let envLock = NSLock()
    nonisolated(unsafe) private static var cachedDisableSprites = false
    nonisolated(unsafe) private static var cachedSpriteDir: String?
    nonisolated(unsafe) private static var envSnapshotReady = false
    private let onDraw: (@Sendable (String) -> Void)?

    /// Ground-plate tiles pre-resampled to their device-pixel size. Entries
    /// keep their source so a recycled image address can never alias.
    private let resampledTileCache: NSCache<NSString, ResampledTile> = {
        let cache = NSCache<NSString, ResampledTile>()
        cache.countLimit = 64
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    private final class ResampledTile {
        let source: CGImage
        let image: CGImage

        init(source: CGImage, image: CGImage) {
            self.source = source
            self.image = image
        }
    }

    /// The observer sees every public draw attempt, even missing keys or
    /// empty paths. It is called on the drawing thread, including plate workers.
    init(directoryURL: URL? = nil, enabled: Bool? = nil, onDraw: (@Sendable (String) -> Void)? = nil) {
        self.explicitDirectoryURL = directoryURL
        self.instanceEnabled = enabled
        self.onDraw = onDraw
        let sources = NSCache<NSString, CGImage>()
        sources.countLimit = 512
        sources.totalCostLimit = 128 * 1024 * 1024
        self.sourceCache = sources
        let variants = NSCache<NSString, CGImage>()
        // A full frame's working set (tints + accents + mosaics + slices)
        // stays well under this, so NSCache does not evict mid-frame.
        variants.countLimit = 8192
        variants.totalCostLimit = 256 * 1024 * 1024
        self.variantCache = variants
        Self.refreshEnvironment()
        loadManifestLocked(force: true)
    }

    /// Snapshot `CGC_DISABLE_SPRITES` / `CGC_SPRITE_DIR`. Tests that `setenv`
    /// must call this (or `reload()`) before the next atlas lookup.
    static func refreshEnvironment() {
        envLock.lock()
        if let raw = getenv("CGC_DISABLE_SPRITES"), raw[0] == 49 /* '1' */, raw[1] == 0 {
            cachedDisableSprites = true
        } else {
            cachedDisableSprites = false
        }
        if let raw = getenv("CGC_SPRITE_DIR"), raw[0] != 0 {
            cachedSpriteDir = String(cString: raw)
        } else {
            cachedSpriteDir = nil
        }
        envSnapshotReady = true
        envLock.unlock()
    }

    /// Re-read env flags and, for the shared atlas, reload if the sprite
    /// directory changed. Instance atlases with an explicit directory only
    /// pick up the disable flag.
    func refreshEnvironment() {
        Self.refreshEnvironment()
        lock.lock()
        defer { lock.unlock() }
        if explicitDirectoryURL == nil {
            loadManifestLocked(force: true)
        }
    }

    /// Forces a manifest reload and cache flush (useful for live asset iteration).
    func reload(from directoryURL: URL? = nil) {
        Self.refreshEnvironment()
        lock.lock()
        defer { lock.unlock() }
        if let directoryURL {
            loadedDirectoryURL = directoryURL
        }
        loadManifestLocked(force: true, overrideURL: directoryURL)
    }

    var isEnabled: Bool {
        if let instanceEnabled, !instanceEnabled {
            return false
        }
        guard Self.enabled else { return false }
        if !Self.envSnapshotReady {
            Self.refreshEnvironment()
        }
        return !Self.cachedDisableSprites
    }

    var spriteCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    func hasSprite(key: String) -> Bool {
        guard isEnabled else { return false }
        lock.lock()
        defer { lock.unlock() }
        return entries[key] != nil
    }

    func firstAvailableKey(_ keys: [String]) -> String? {
        guard isEnabled else { return nil }
        lock.lock()
        defer { lock.unlock() }
        for key in keys where entries[key] != nil {
            return key
        }
        return nil
    }

    func entry(forKey key: String) -> SpriteEntry? {
        guard isEnabled else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return entries[key]?.entry
    }

    private static func imageCost(_ image: CGImage) -> Int {
        image.width * image.height * 4
    }

    // MARK: - Public Draw APIs

    /// Draws a static isometric sprite (or frame 0 of another kind) anchored at
    /// `point` in world-projected `IsoProjection` coordinates.
    @discardableResult
    func drawStaticSprite(
        key: String,
        context: inout GraphicsContext,
        at point: CGPoint,
        sample: CityPalette.Sample,
        litFraction: Double = 1.0,
        opacity: Double = 1.0,
        scaleMultiplier: CGFloat = 1.0,
        flipX: Bool = false,
        accentColor: Color? = nil
    ) -> Bool {
        onDraw?(key)
        guard let resolved = resolvedEntry(forKey: key) else {
            return false
        }
        return drawStaticSprite(
            resolved: resolved,
            key: key,
            context: &context,
            at: point,
            sample: sample,
            litFraction: litFraction,
            opacity: opacity,
            scaleMultiplier: scaleMultiplier,
            flipX: flipX,
            accentColor: accentColor
        )
    }

    @discardableResult
    private func drawStaticSprite(
        resolved: ResolvedEntry,
        key: String,
        context: inout GraphicsContext,
        at point: CGPoint,
        sample: CityPalette.Sample,
        litFraction: Double,
        opacity: Double,
        scaleMultiplier: CGFloat,
        flipX: Bool,
        accentColor: Color?
    ) -> Bool {
        guard let baseImage = loadSourceImage(url: resolved.fileURL, cacheKey: "src:\(key)") else {
            return false
        }
        let emissiveImage = resolved.emissiveURL.flatMap {
            loadSourceImage(url: $0, cacheKey: "src-emissive:\(key)")
        }
        let entry = resolved.entry
        let spriteImage: CGImage
        let emissiveSpriteImage: CGImage?
        let baseCacheKey: String
        switch entry.kind {
        case .static:
            spriteImage = baseImage
            emissiveSpriteImage = emissiveImage
            baseCacheKey = "\(key)#static"
        case .sheet:
            let cols = max(1, entry.cols ?? 1)
            let rows = max(1, entry.rows ?? 1)
            baseCacheKey = "\(key)#frame:0"
            spriteImage = sliceImage(baseImage, index: 0, cols: cols, rows: rows, cacheKey: baseCacheKey) ?? baseImage
            emissiveSpriteImage = emissiveImage.flatMap {
                sliceImage($0, index: 0, cols: cols, rows: rows, cacheKey: "\(key)#emissiveFrame:0")
            }
        case .turntable:
            let angles = max(1, entry.angles ?? entry.cols ?? entry.frameCount ?? 16)
            let cols = max(1, entry.cols ?? angles)
            let rows = max(1, entry.rows ?? ((angles + cols - 1) / cols))
            baseCacheKey = "\(key)#angle:0"
            spriteImage = sliceImage(baseImage, index: 0, cols: cols, rows: rows, cacheKey: baseCacheKey) ?? baseImage
            emissiveSpriteImage = emissiveImage.flatMap {
                sliceImage($0, index: 0, cols: cols, rows: rows, cacheKey: "\(key)#emissiveAngle:0")
            }
        case .stack:
            let baked = renderStackView(
                entry: entry,
                strip: baseImage,
                emissiveStrip: emissiveImage,
                key: key,
                bucket: 0,
                bucketCount: max(1, entry.angles ?? 24)
            )
            guard let baked else { return false }
            drawBakedSprite(
                base: baked.base,
                baseCacheKey: "\(key)#stack:0",
                emissive: baked.emissive,
                entry: entry,
                context: &context,
                at: point,
                sample: sample,
                litFraction: litFraction,
                opacity: opacity,
                scaleMultiplier: scaleMultiplier,
                flipX: flipX,
                defaultAnchorY: baked.defaultAnchorY,
                accentColor: accentColor
            )
            return true
        }

        drawBakedSprite(
            base: spriteImage,
            baseCacheKey: baseCacheKey,
            emissive: emissiveSpriteImage,
            entry: entry,
            context: &context,
            at: point,
            sample: sample,
            litFraction: litFraction,
            opacity: opacity,
            scaleMultiplier: scaleMultiplier,
            flipX: flipX,
            defaultAnchorY: 1.0,
            accentColor: accentColor
        )
        return true
    }

    /// Draws an animated sprite sheet frame driven by `time`, `fps` (or `fpsOverride`),
    /// `speedMultiplier`, and `phaseOffset` (frozen at frame 0 when `reduceMotion == true`).
    @discardableResult
    func drawSheetFrame(
        key: String,
        context: inout GraphicsContext,
        at point: CGPoint,
        time: TimeInterval,
        phaseOffset: Double = 0,
        fpsOverride: Double? = nil,
        speedMultiplier: Double = 1.0,
        reduceMotion: Bool = false,
        flipX: Bool = false,
        sample: CityPalette.Sample,
        litFraction: Double = 1.0,
        opacity: Double = 1.0,
        scaleMultiplier: CGFloat = 1.0,
        accentColor: Color? = nil
    ) -> Bool {
        onDraw?(key)
        guard let resolved = resolvedEntry(forKey: key) else {
            return false
        }
        return drawSheetFrame(
            resolved: resolved,
            key: key,
            context: &context,
            at: point,
            time: time,
            phaseOffset: phaseOffset,
            fpsOverride: fpsOverride,
            speedMultiplier: speedMultiplier,
            reduceMotion: reduceMotion,
            flipX: flipX,
            sample: sample,
            litFraction: litFraction,
            opacity: opacity,
            scaleMultiplier: scaleMultiplier,
            accentColor: accentColor
        )
    }

    @discardableResult
    private func drawSheetFrame(
        resolved: ResolvedEntry,
        key: String,
        context: inout GraphicsContext,
        at point: CGPoint,
        time: TimeInterval,
        phaseOffset: Double,
        fpsOverride: Double?,
        speedMultiplier: Double,
        reduceMotion: Bool,
        flipX: Bool,
        sample: CityPalette.Sample,
        litFraction: Double,
        opacity: Double,
        scaleMultiplier: CGFloat,
        accentColor: Color?
    ) -> Bool {
        guard let sheetImage = loadSourceImage(url: resolved.fileURL, cacheKey: "src:\(key)") else {
            return false
        }
        let entry = resolved.entry
        let emissiveSheet = resolved.emissiveURL.flatMap {
            loadSourceImage(url: $0, cacheKey: "src-emissive:\(key)")
        }

        let cols = max(1, entry.cols ?? entry.frameCount ?? 1)
        let rows = max(1, entry.rows ?? 1)
        let totalFrames = max(1, entry.frameCount ?? (cols * rows))
        let frameIndex = Self.sheetFrameIndex(
            time: time,
            defaultFPS: entry.fps ?? 8.0,
            fpsOverride: fpsOverride,
            speedMultiplier: speedMultiplier,
            phaseOffset: phaseOffset,
            totalFrames: totalFrames,
            reduceMotion: reduceMotion
        )

        let baseCacheKey = "\(key)#frame:\(frameIndex)"
        guard let frame = sliceImage(
            sheetImage,
            index: frameIndex,
            cols: cols,
            rows: rows,
            cacheKey: baseCacheKey
        ) else {
            return false
        }
        let emissiveFrame = emissiveSheet.flatMap {
            sliceImage(
                $0,
                index: frameIndex,
                cols: cols,
                rows: rows,
                cacheKey: "\(key)#emissiveFrame:\(frameIndex)"
            )
        }
        let allowFlip = entry.supportsHorizontalFlip ?? true
        drawBakedSprite(
            base: frame,
            baseCacheKey: baseCacheKey,
            emissive: emissiveFrame,
            entry: entry,
            context: &context,
            at: point,
            sample: sample,
            litFraction: litFraction,
            opacity: opacity,
            scaleMultiplier: scaleMultiplier,
            flipX: allowFlip && flipX,
            defaultAnchorY: 1.0,
            accentColor: accentColor
        )
        return true
    }

    /// Draws a turntable or sprite-stacked 3D asset quantized to the nearest
    /// heading bucket for screen-plane heading `theta` (radians).
    @discardableResult
    func drawRotatedSprite(
        key: String,
        context: inout GraphicsContext,
        at point: CGPoint,
        headingRadians theta: Double,
        sample: CityPalette.Sample,
        litFraction: Double = 1.0,
        opacity: Double = 1.0,
        scaleMultiplier: CGFloat = 1.0,
        accentColor: Color? = nil
    ) -> Bool {
        onDraw?(key)
        guard let resolved = resolvedEntry(forKey: key) else {
            return false
        }
        return drawRotatedSprite(
            resolved: resolved,
            key: key,
            context: &context,
            at: point,
            headingRadians: theta,
            sample: sample,
            litFraction: litFraction,
            opacity: opacity,
            scaleMultiplier: scaleMultiplier,
            accentColor: accentColor
        )
    }

    @discardableResult
    private func drawRotatedSprite(
        resolved: ResolvedEntry,
        key: String,
        context: inout GraphicsContext,
        at point: CGPoint,
        headingRadians theta: Double,
        sample: CityPalette.Sample,
        litFraction: Double,
        opacity: Double,
        scaleMultiplier: CGFloat,
        accentColor: Color?
    ) -> Bool {
        guard let sourceImage = loadSourceImage(url: resolved.fileURL, cacheKey: "src:\(key)") else {
            return false
        }
        let entry = resolved.entry
        let emissiveSource = resolved.emissiveURL.flatMap {
            loadSourceImage(url: $0, cacheKey: "src-emissive:\(key)")
        }
        let adjustedTheta = theta + (entry.angleOffset ?? 0)

        switch entry.kind {
        case .turntable:
            let bucketCount = max(1, entry.angles ?? entry.frameCount ?? entry.cols ?? 16)
            let bucket = Self.quantizeAngle(adjustedTheta, bucketCount: bucketCount)
            let cols = max(1, entry.cols ?? bucketCount)
            let rows = max(1, entry.rows ?? ((bucketCount + cols - 1) / cols))
            let baseCacheKey = "\(key)#angle:\(bucket)"
            guard let viewImage = sliceImage(
                sourceImage,
                index: bucket,
                cols: cols,
                rows: rows,
                cacheKey: baseCacheKey
            ) else {
                return false
            }
            let emissiveView = emissiveSource.flatMap {
                sliceImage(
                    $0,
                    index: bucket,
                    cols: cols,
                    rows: rows,
                    cacheKey: "\(key)#emissiveAngle:\(bucket)"
                )
            }
            drawBakedSprite(
                base: viewImage,
                baseCacheKey: baseCacheKey,
                emissive: emissiveView,
                entry: entry,
                context: &context,
                at: point,
                sample: sample,
                litFraction: litFraction,
                opacity: opacity,
                scaleMultiplier: scaleMultiplier,
                flipX: false,
                defaultAnchorY: 1.0,
                accentColor: accentColor
            )
            return true

        case .stack:
            let bucketCount = max(1, entry.angles ?? 24)
            let bucket = Self.quantizeAngle(adjustedTheta, bucketCount: bucketCount)
            guard let baked = renderStackView(
                entry: entry,
                strip: sourceImage,
                emissiveStrip: emissiveSource,
                key: key,
                bucket: bucket,
                bucketCount: bucketCount
            ) else {
                return false
            }
            drawBakedSprite(
                base: baked.base,
                baseCacheKey: "\(key)#stack:\(bucket)",
                emissive: baked.emissive,
                entry: entry,
                context: &context,
                at: point,
                sample: sample,
                litFraction: litFraction,
                opacity: opacity,
                scaleMultiplier: scaleMultiplier,
                flipX: false,
                defaultAnchorY: baked.defaultAnchorY,
                accentColor: accentColor
            )
            return true

        case .static, .sheet:
            let mirror = cos(adjustedTheta) < 0
            return drawStaticSprite(
                resolved: resolved,
                key: key,
                context: &context,
                at: point,
                sample: sample,
                litFraction: litFraction,
                opacity: opacity,
                scaleMultiplier: scaleMultiplier,
                flipX: mirror,
                accentColor: accentColor
            )
        }
    }

    /// Dispatches to the appropriate renderer based on the sprite's manifest kind.
    @discardableResult
    func drawAnySprite(
        key: String,
        context: inout GraphicsContext,
        at point: CGPoint,
        headingRadians theta: Double = Double.pi / 4,
        flipX: Bool = false,
        time: TimeInterval = 0,
        phaseOffset: Double = 0,
        fpsOverride: Double? = nil,
        speedMultiplier: Double = 1.0,
        reduceMotion: Bool = false,
        sample: CityPalette.Sample,
        litFraction: Double = 1.0,
        opacity: Double = 1.0,
        scaleMultiplier: CGFloat = 1.0,
        accentColor: Color? = nil
    ) -> Bool {
        onDraw?(key)
        guard let resolved = resolvedEntry(forKey: key) else { return false }
        switch resolved.entry.kind {
        case .static:
            return drawStaticSprite(
                resolved: resolved,
                key: key,
                context: &context,
                at: point,
                sample: sample,
                litFraction: litFraction,
                opacity: opacity,
                scaleMultiplier: scaleMultiplier,
                flipX: flipX,
                accentColor: accentColor
            )
        case .sheet:
            return drawSheetFrame(
                resolved: resolved,
                key: key,
                context: &context,
                at: point,
                time: time,
                phaseOffset: phaseOffset,
                fpsOverride: fpsOverride,
                speedMultiplier: speedMultiplier,
                reduceMotion: reduceMotion,
                flipX: flipX,
                sample: sample,
                litFraction: litFraction,
                opacity: opacity,
                scaleMultiplier: scaleMultiplier,
                accentColor: accentColor
            )
        case .turntable, .stack:
            return drawRotatedSprite(
                resolved: resolved,
                key: key,
                context: &context,
                at: point,
                headingRadians: theta,
                sample: sample,
                litFraction: litFraction,
                opacity: opacity,
                scaleMultiplier: scaleMultiplier,
                accentColor: accentColor
            )
        }
    }

    /// Tiled ground textures use the same grain as the voxel models.
    static var groundTexelsPerWorldUnit: CGFloat { CityScale.groundTexelsPerWorldUnit }

    /// World size of one tile of a ground texture `pixelWidth` texels wide.
    static func groundTileWorldSize(pixelWidth: Int) -> CGFloat {
        CGFloat(max(1, pixelWidth)) / groundTexelsPerWorldUnit
    }

    /// Most tile draws one call may issue before tiles are pre-merged into
    /// a larger mosaic image.
    static let maxTileDrawsPerCall = 192

    /// Tiles a seamless pixel-art texture inside `path` using the cached
    /// atmospheric pre-tinter. Tile size defaults to the shared ground texel
    /// density (`groundTexelsPerWorldUnit`); `tileWorldSize` overrides it.
    /// Fine tiles are batched into a cached k×k mosaic so a whole-world
    /// fill stays a few hundred draws. Texels at least half a device pixel
    /// wide sample nearest-neighbor; smaller ones (far zoom) filter so the
    /// grain does not alias into noise.
    @discardableResult
    func drawTiledTexture(
        key: String,
        context: inout GraphicsContext,
        in path: Path,
        sample: CityPalette.Sample,
        tileWorldSize: CGFloat? = nil,
        opacity: Double = 1.0,
        origin: CGPoint = .zero
    ) -> Bool {
        onDraw?(key)
        guard opacity > 0.001,
              !path.isEmpty,
              let resolved = resolvedEntry(forKey: key),
              let baseImage = loadSourceImage(url: resolved.fileURL, cacheKey: "src:\(key)") else {
            return false
        }
        let spriteImage: CGImage
        let cacheKey: String
        switch resolved.entry.kind {
        case .static, .stack:
            spriteImage = baseImage
            cacheKey = "\(key)#static"
        case .sheet:
            let cols = max(1, resolved.entry.cols ?? 1)
            let rows = max(1, resolved.entry.rows ?? 1)
            cacheKey = "\(key)#frame:0"
            spriteImage = sliceImage(baseImage, index: 0, cols: cols, rows: rows, cacheKey: cacheKey) ?? baseImage
        case .turntable:
            let angles = max(1, resolved.entry.angles ?? resolved.entry.cols ?? resolved.entry.frameCount ?? 16)
            let cols = max(1, resolved.entry.cols ?? angles)
            let rows = max(1, resolved.entry.rows ?? ((angles + cols - 1) / cols))
            cacheKey = "\(key)#angle:0"
            spriteImage = sliceImage(baseImage, index: 0, cols: cols, rows: rows, cacheKey: cacheKey) ?? baseImage
        }

        let bounds = path.boundingRect
        guard !bounds.isNull, bounds.width > 0, bounds.height > 0 else { return false }

        let tinted = tintedSpriteImage(base: spriteImage, cacheKey: cacheKey, sample: sample)
        let worldSize = tileWorldSize ?? Self.groundTileWorldSize(pixelWidth: spriteImage.width)
        let unitW = max(1.0, worldSize * IsoProjection.s)
        let unitH = max(1.0, unitW * CGFloat(tinted.height) / CGFloat(max(1, tinted.width)))
        let unitCount = ceil(bounds.width / unitW + 1) * ceil(bounds.height / unitH + 1)
        let mosaic = Self.mosaicFactor(tileCount: unitCount)
        let tileImage = mosaic > 1 ? mosaicImage(tinted, factor: mosaic) : tinted
        let tileW = unitW * CGFloat(mosaic)
        let tileH = unitH * CGFloat(mosaic)

        let startCol = Int(floor((bounds.minX - origin.x) / tileW))
        let endCol = Int(ceil((bounds.maxX - origin.x) / tileW))
        let startRow = Int(floor((bounds.minY - origin.y) / tileH))
        let endRow = Int(ceil((bounds.maxY - origin.y) / tileH))
        guard endCol > startCol, endRow > startRow, (endCol - startCol) <= 256, (endRow - startRow) <= 256 else {
            return false
        }

        var clipped = context
        clipped.clip(to: path)
        clipped.opacity *= opacity
        let transform = context.transform
        let screenScale = sqrt(abs(transform.a * transform.d - transform.b * transform.c))
        let texelPoints = unitW / CGFloat(max(1, tinted.width)) * screenScale
        let interpolation: Image.Interpolation = texelPoints >= 0.5 ? .none : .medium
        // Issue only the tiles that reach the visible part of the path; the
        // mosaic choice above still follows the whole path, so every drawn
        // tile matches the unculled fill.
        let visible = CityRenderPolicies.viewportCulling ? clipped.clipBoundingRect : bounds
        guard !visible.isNull, !visible.isEmpty else { return true }
        let firstCol = max(startCol, Int(floor((visible.minX - origin.x) / tileW)))
        let lastCol = min(endCol, Int(ceil((visible.maxX - origin.x) / tileW)))
        let firstRow = max(startRow, Int(floor((visible.minY - origin.y) / tileH)))
        let lastRow = min(endRow, Int(ceil((visible.maxY - origin.y) / tileH)))
        guard lastCol > firstCol, lastRow > firstRow else { return true }
        let resolvedTile = clipped.resolve(Image(decorative: tileImage, scale: 1).interpolation(interpolation))
        for row in firstRow..<lastRow {
            let ty = origin.y + CGFloat(row) * tileH
            for col in firstCol..<lastCol {
                let tx = origin.x + CGFloat(col) * tileW
                clipped.draw(resolvedTile, in: CGRect(x: tx, y: ty, width: tileW, height: tileH))
            }
        }
        return true
    }

    /// Ground-plate overload: same tile math as the SwiftUI path, targeting
    /// either a `GraphicsContext` adapter or a background `CGContext`.
    @discardableResult
    func drawTiledTexture(
        key: String,
        context: inout CityDrawingContext,
        in path: Path,
        sample: CityPalette.Sample,
        tileWorldSize: CGFloat? = nil,
        opacity: Double = 1.0,
        origin: CGPoint = .zero
    ) -> Bool {
        onDraw?(key)
        guard opacity > 0.001,
              !path.isEmpty,
              let resolved = resolvedEntry(forKey: key),
              let baseImage = loadSourceImage(url: resolved.fileURL, cacheKey: "src:\(key)") else {
            return false
        }
        let spriteImage: CGImage
        let cacheKey: String
        switch resolved.entry.kind {
        case .static, .stack:
            spriteImage = baseImage
            cacheKey = "\(key)#static"
        case .sheet:
            let cols = max(1, resolved.entry.cols ?? 1)
            let rows = max(1, resolved.entry.rows ?? 1)
            cacheKey = "\(key)#frame:0"
            spriteImage = sliceImage(baseImage, index: 0, cols: cols, rows: rows, cacheKey: cacheKey) ?? baseImage
        case .turntable:
            let angles = max(1, resolved.entry.angles ?? resolved.entry.cols ?? resolved.entry.frameCount ?? 16)
            let cols = max(1, resolved.entry.cols ?? angles)
            let rows = max(1, resolved.entry.rows ?? ((angles + cols - 1) / cols))
            cacheKey = "\(key)#angle:0"
            spriteImage = sliceImage(baseImage, index: 0, cols: cols, rows: rows, cacheKey: cacheKey) ?? baseImage
        }

        let bounds = path.boundingRect
        guard !bounds.isNull, bounds.width > 0, bounds.height > 0 else { return false }

        let tinted = tintedSpriteImage(base: spriteImage, cacheKey: cacheKey, sample: sample)
        let worldSize = tileWorldSize ?? Self.groundTileWorldSize(pixelWidth: spriteImage.width)
        let unitW = max(1.0, worldSize * IsoProjection.s)
        let unitH = max(1.0, unitW * CGFloat(tinted.height) / CGFloat(max(1, tinted.width)))
        let unitCount = ceil(bounds.width / unitW + 1) * ceil(bounds.height / unitH + 1)
        let mosaic = Self.mosaicFactor(tileCount: unitCount)
        let tileImage = mosaic > 1 ? mosaicImage(tinted, factor: mosaic) : tinted
        let tileW = unitW * CGFloat(mosaic)
        let tileH = unitH * CGFloat(mosaic)

        let startCol = Int(floor((bounds.minX - origin.x) / tileW))
        let endCol = Int(ceil((bounds.maxX - origin.x) / tileW))
        let startRow = Int(floor((bounds.minY - origin.y) / tileH))
        let endRow = Int(ceil((bounds.maxY - origin.y) / tileH))
        guard endCol > startCol, endRow > startRow, (endCol - startCol) <= 256, (endRow - startRow) <= 256 else {
            return false
        }

        let transform = context.transform
        let transformScale = sqrt(abs(transform.a * transform.d - transform.b * transform.c))
        let screenScale = context.logicalScreenScale ?? transformScale
        let texelPoints = unitW / CGFloat(max(1, tinted.width)) * screenScale
        let interpolation: CGInterpolationQuality = texelPoints >= 0.5 ? .none : .medium
        // A bitmap CGContext re-filters the whole source on every minified
        // draw; resample the tile to its device size once so each draw is a
        // near-1:1 blit instead.
        var drawImage = tileImage
        if interpolation != .none, context.isBitmapBacked {
            let pixelW = Int((tileW * transformScale).rounded())
            let pixelH = Int((tileH * transformScale).rounded())
            if pixelW >= 1, pixelH >= 1, pixelW < tileImage.width, pixelH < tileImage.height {
                drawImage = resampledTile(tileImage, width: pixelW, height: pixelH)
            }
        }
        let previousOpacity = context.opacity
        context.saveGState()
        context.clip(to: path)
        context.opacity = previousOpacity * opacity
        // Skip tiles outside the clip (plate bands, off-tile path extents).
        let clip = context.clipBoundingBox
        func span(_ start: Int, _ end: Int, _ lo: CGFloat, _ hi: CGFloat, _ base: CGFloat, _ step: CGFloat) -> Range<Int> {
            guard !clip.isNull else { return start..<end }
            let first = max(start, Int(floor((lo - base) / step)))
            return first..<max(first, min(end, Int(ceil((hi - base) / step))))
        }
        let rows = span(startRow, endRow, clip.minY, clip.maxY, origin.y, tileH)
        let cols = span(startCol, endCol, clip.minX, clip.maxX, origin.x, tileW)
        for row in rows {
            let ty = origin.y + CGFloat(row) * tileH
            for col in cols {
                let tx = origin.x + CGFloat(col) * tileW
                context.draw(drawImage, in: CGRect(x: tx, y: ty, width: tileW, height: tileH), interpolation: interpolation)
            }
        }
        context.restoreGState()
        context.opacity = previousOpacity
        return true
    }

    @discardableResult
    func drawStaticSprite(
        key: String,
        context: inout CityDrawingContext,
        at point: CGPoint,
        sample: CityPalette.Sample,
        litFraction: Double = 1.0,
        opacity: Double = 1.0,
        scaleMultiplier: CGFloat = 1.0,
        flipX: Bool = false,
        accentColor: Color? = nil
    ) -> Bool {
        onDraw?(key)
        guard let resolved = resolvedEntry(forKey: key) else { return false }
        return drawPlateSprite(
            resolved: resolved,
            key: key,
            context: &context,
            at: point,
            sample: sample,
            litFraction: litFraction,
            opacity: opacity,
            scaleMultiplier: scaleMultiplier,
            flipX: flipX,
            accentColor: accentColor
        )
    }

    @discardableResult
    func drawAnySprite(
        key: String,
        context: inout CityDrawingContext,
        at point: CGPoint,
        headingRadians theta: Double = Double.pi / 4,
        flipX: Bool = false,
        sample: CityPalette.Sample,
        litFraction: Double = 1.0,
        opacity: Double = 1.0,
        scaleMultiplier: CGFloat = 1.0
    ) -> Bool {
        onDraw?(key)
        guard let resolved = resolvedEntry(forKey: key) else { return false }
        switch resolved.entry.kind {
        case .static, .sheet:
            return drawPlateSprite(
                resolved: resolved,
                key: key,
                context: &context,
                at: point,
                sample: sample,
                litFraction: litFraction,
                opacity: opacity,
                scaleMultiplier: scaleMultiplier,
                flipX: flipX,
                accentColor: nil
            )
        case .turntable, .stack:
            let mirror = cos(theta + (resolved.entry.angleOffset ?? 0)) < 0
            return drawPlateSprite(
                resolved: resolved,
                key: key,
                context: &context,
                at: point,
                sample: sample,
                litFraction: litFraction,
                opacity: opacity,
                scaleMultiplier: scaleMultiplier,
                flipX: mirror,
                accentColor: nil
            )
        }
    }

    @discardableResult
    private func drawPlateSprite(
        resolved: ResolvedEntry,
        key: String,
        context: inout CityDrawingContext,
        at point: CGPoint,
        sample: CityPalette.Sample,
        litFraction: Double,
        opacity: Double,
        scaleMultiplier: CGFloat,
        flipX: Bool,
        accentColor: Color?
    ) -> Bool {
        guard let baseImage = loadSourceImage(url: resolved.fileURL, cacheKey: "src:\(key)") else {
            return false
        }
        let emissiveImage = resolved.emissiveURL.flatMap {
            loadSourceImage(url: $0, cacheKey: "src-emissive:\(key)")
        }
        let entry = resolved.entry
        let spriteImage: CGImage
        let emissiveSpriteImage: CGImage?
        let baseCacheKey: String
        switch entry.kind {
        case .static:
            spriteImage = baseImage
            emissiveSpriteImage = emissiveImage
            baseCacheKey = "\(key)#static"
        case .sheet:
            let cols = max(1, entry.cols ?? 1)
            let rows = max(1, entry.rows ?? 1)
            baseCacheKey = "\(key)#frame:0"
            spriteImage = sliceImage(baseImage, index: 0, cols: cols, rows: rows, cacheKey: baseCacheKey) ?? baseImage
            emissiveSpriteImage = emissiveImage.flatMap {
                sliceImage($0, index: 0, cols: cols, rows: rows, cacheKey: "\(key)#emissiveFrame:0")
            }
        case .turntable:
            let angles = max(1, entry.angles ?? entry.cols ?? entry.frameCount ?? 16)
            let cols = max(1, entry.cols ?? angles)
            let rows = max(1, entry.rows ?? ((angles + cols - 1) / cols))
            baseCacheKey = "\(key)#angle:0"
            spriteImage = sliceImage(baseImage, index: 0, cols: cols, rows: rows, cacheKey: baseCacheKey) ?? baseImage
            emissiveSpriteImage = emissiveImage.flatMap {
                sliceImage($0, index: 0, cols: cols, rows: rows, cacheKey: "\(key)#emissiveAngle:0")
            }
        case .stack:
            let baked = renderStackView(
                entry: entry,
                strip: baseImage,
                emissiveStrip: emissiveImage,
                key: key,
                bucket: 0,
                bucketCount: max(1, entry.angles ?? 24)
            )
            guard let baked else { return false }
            drawPlateBakedSprite(
                base: baked.base,
                baseCacheKey: "\(key)#stack:0",
                emissive: baked.emissive,
                entry: entry,
                context: &context,
                at: point,
                sample: sample,
                litFraction: litFraction,
                opacity: opacity,
                scaleMultiplier: scaleMultiplier,
                flipX: flipX,
                defaultAnchorY: baked.defaultAnchorY,
                accentColor: accentColor
            )
            return true
        }
        drawPlateBakedSprite(
            base: spriteImage,
            baseCacheKey: baseCacheKey,
            emissive: emissiveSpriteImage,
            entry: entry,
            context: &context,
            at: point,
            sample: sample,
            litFraction: litFraction,
            opacity: opacity,
            scaleMultiplier: scaleMultiplier,
            flipX: flipX,
            defaultAnchorY: 1.0,
            accentColor: accentColor
        )
        return true
    }

    private func drawPlateBakedSprite(
        base: CGImage,
        baseCacheKey: String,
        emissive: CGImage?,
        entry: SpriteEntry,
        context: inout CityDrawingContext,
        at point: CGPoint,
        sample: CityPalette.Sample,
        litFraction: Double,
        opacity: Double,
        scaleMultiplier: CGFloat,
        flipX: Bool,
        defaultAnchorY: Double,
        accentColor: Color?
    ) {
        guard opacity > 0.001 else { return }
        let rect = entry.projectedRect(
            key: baseCacheKey.prefix { $0 != "#" }, at: point, pixelWidth: base.width, pixelHeight: base.height,
            scaleMultiplier: scaleMultiplier, defaultAnchorY: defaultAnchorY
        )
        var source = base
        var sourceKey = baseCacheKey
        if let accentColor,
           baseCacheKey.hasPrefix(Self.accentRecolorKeyPrefix),
           let bucket = Self.accentHueBucket(accentColor) {
            sourceKey = "\(baseCacheKey)#accent:\(bucket)"
            source = accentRecoloredImage(base, cacheKey: sourceKey, hueBucket: bucket)
        }
        let tintedBase = tintedSpriteImage(base: source, cacheKey: sourceKey, sample: sample)
        let previousOpacity = context.opacity
        context.opacity = previousOpacity * opacity
        context.draw(tintedBase, in: rect, interpolation: .none, flipX: flipX, flipAroundX: point.x)
        if let emissive {
            let clampedLit = min(1, max(0, litFraction))
            let emissiveAlpha = (0.15 + 0.85 * min(1, max(0, sample.night))) * clampedLit
            if emissiveAlpha > 0.005 {
                let previousBlend = context.blendMode
                context.opacity = previousOpacity * opacity * emissiveAlpha
                context.blendMode = .plusLighter
                context.draw(emissive, in: rect, interpolation: .none, flipX: flipX, flipAroundX: point.x)
                context.blendMode = previousBlend
            }
        }
        context.opacity = previousOpacity
    }

    /// k for a k×k mosaic that keeps `tileCount` unit tiles within
    /// `maxTileDrawsPerCall` draws (capped at 8, i.e. a 2048px mosaic).
    static func mosaicFactor(tileCount: CGFloat) -> Int {
        guard tileCount > CGFloat(maxTileDrawsPerCall) else { return 1 }
        return min(8, Int(ceil(sqrt(tileCount / CGFloat(maxTileDrawsPerCall)))))
    }

    /// `image` filtered down to `width`×`height` pixels, cached per source.
    private func resampledTile(_ image: CGImage, width: Int, height: Int) -> CGImage {
        let key = "\(ObjectIdentifier(image).hashValue):\(width)x\(height)" as NSString
        if let cached = resampledTileCache.object(forKey: key), cached.source === image {
            return cached.image
        }
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: width * 4,
                  space: colorSpace,
                  bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return image }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let resampled = ctx.makeImage() else { return image }
        resampledTileCache.setObject(ResampledTile(source: image, image: resampled), forKey: key, cost: width * height * 4)
        return resampled
    }

    /// `image` repeated k×k at 1:1 texels, cached per tinted source.
    private func mosaicImage(_ image: CGImage, factor: Int) -> CGImage {
        let key = "mosaic:\(ObjectIdentifier(image).hashValue):\(factor)" as NSString
        if let cached = variantCache.object(forKey: key) { return cached }
        let w = image.width, h = image.height
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: w * factor,
                  height: h * factor,
                  bitsPerComponent: 8,
                  bytesPerRow: w * factor * 4,
                  space: colorSpace,
                  bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return image }
        ctx.interpolationQuality = .none
        ctx.setAllowsAntialiasing(false)
        for row in 0..<factor {
            for col in 0..<factor {
                ctx.draw(image, in: CGRect(x: col * w, y: row * h, width: w, height: h))
            }
        }
        guard let merged = ctx.makeImage() else { return image }
        variantCache.setObject(merged, forKey: key, cost: Self.imageCost(merged))
        return merged
    }

    // MARK: - Accent Recolor

    /// Sprite families whose baked jacket takes the actor's accent colour.
    /// Every researcher sheet is drawn in one rust jacket, so without this
    /// pairs read as clones; other families keep their authored colours.
    static let accentRecolorKeyPrefix = "actor.researcher."
    static let accentHueBuckets = 24

    /// The baked rust jacket: saturated red-orange cloth. Skin (s ≲ 0.5),
    /// dark hair and outlines (v < 0.25) and highlights stay untouched.
    static func isAccentJacketPixel(hueDegrees: Double, saturation: Double, value: Double) -> Bool {
        (hueDegrees <= 28 || hueDegrees >= 340) && saturation >= 0.55 && value >= 0.25 && value <= 0.92
    }

    /// Hue bucket (`accentHueBuckets` per turn) of `color`; nil for greys.
    static func accentHueBucket(_ color: Color) -> Int? {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB),
              rgb.saturationComponent >= 0.15 else { return nil }
        return Int((rgb.hueComponent * Double(accentHueBuckets)).rounded()) % accentHueBuckets
    }

    /// `image` with its jacket pixels rotated to the bucket's hue, keeping
    /// each pixel's saturation and value so the baked shading survives.
    func accentRecoloredImage(_ image: CGImage, cacheKey: String, hueBucket: Int) -> CGImage {
        let key = cacheKey as NSString
        if let cached = variantCache.object(forKey: key) { return cached }
        let w = image.width, h = image.height
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: w,
                  height: h,
                  bitsPerComponent: 8,
                  bytesPerRow: w * 4,
                  space: colorSpace,
                  bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
              ),
              let data = ctx.data else { return image }
        ctx.interpolationQuality = .none
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let pixels = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        let targetHue = Double(hueBucket) / Double(Self.accentHueBuckets)
        for index in stride(from: 0, to: w * h * 4, by: 4) {
            let alpha = Double(pixels[index + 3]) / 255
            guard alpha > 0.04 else { continue }
            // Premultiplied channels share hue and saturation with the
            // straight colour; only value scales with alpha.
            let r = Double(pixels[index]) / 255
            let g = Double(pixels[index + 1]) / 255
            let b = Double(pixels[index + 2]) / 255
            let maxC = max(r, g, b), minC = min(r, g, b)
            guard maxC > 0 else { continue }
            let delta = maxC - minC
            let saturation = delta / maxC
            guard delta > 0 else { continue }
            var hue: Double
            if maxC == r {
                hue = (g - b) / delta
            } else if maxC == g {
                hue = (b - r) / delta + 2
            } else {
                hue = (r - g) / delta + 4
            }
            hue = (hue * 60).truncatingRemainder(dividingBy: 360)
            if hue < 0 { hue += 360 }
            guard Self.isAccentJacketPixel(hueDegrees: hue, saturation: saturation, value: maxC / alpha) else { continue }
            let (nr, ng, nb) = Self.hsvToRGB(hue: targetHue, saturation: saturation, value: maxC)
            pixels[index] = UInt8(max(0, min(255, (nr * 255).rounded())))
            pixels[index + 1] = UInt8(max(0, min(255, (ng * 255).rounded())))
            pixels[index + 2] = UInt8(max(0, min(255, (nb * 255).rounded())))
        }
        guard let recolored = ctx.makeImage() else { return image }
        variantCache.setObject(recolored, forKey: key, cost: Self.imageCost(recolored))
        return recolored
    }

    private static func hsvToRGB(hue: Double, saturation: Double, value: Double) -> (Double, Double, Double) {
        let h = (hue - floor(hue)) * 6
        let sector = Int(h) % 6
        let f = h - floor(h)
        let p = value * (1 - saturation)
        let q = value * (1 - saturation * f)
        let t = value * (1 - saturation * (1 - f))
        switch sector {
        case 0: return (value, t, p)
        case 1: return (q, value, p)
        case 2: return (p, value, t)
        case 3: return (p, q, value)
        case 4: return (t, p, value)
        default: return (value, p, q)
        }
    }

    // MARK: - Geometry & Quantization Helpers

    static func quantizeAngle(_ theta: Double, bucketCount: Int) -> Int {
        guard bucketCount > 1 else { return 0 }
        let twoPi = Double.pi * 2.0
        var wrapped = theta.truncatingRemainder(dividingBy: twoPi)
        if wrapped < 0 { wrapped += twoPi }
        let step = twoPi / Double(bucketCount)
        let bucket = Int((wrapped / step).rounded()) % bucketCount
        return bucket < 0 ? bucket + bucketCount : bucket
    }

    /// Converts a world-space vector `(dx, dy)` into the pre-squash isometric
    /// screen-plane heading angle in radians (`0` = right, `π/4` = world `+x`).
    static func headingRadians(dx: CGFloat, dy: CGFloat) -> Double {
        Double(atan2(dx + dy, dx - dy))
    }

    // MARK: - Internal Loading & Caching

    private func resolvedEntry(forKey key: String) -> ResolvedEntry? {
        guard isEnabled else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return entries[key]
    }

    private func loadManifestLocked(force: Bool, overrideURL: URL? = nil) {
        if !force && loadedDirectoryURL != nil { return }
        entries.removeAll()
        sourceCache.removeAllObjects()
        variantCache.removeAllObjects()
        resampledTileCache.removeAllObjects()
        heroReliefCache.removeAllObjects()

        if !Self.envSnapshotReady {
            Self.refreshEnvironment()
        }
        let normalizedEnv = Self.cachedSpriteDir
        loadedEnvDirectory = normalizedEnv

        let baseDir: URL?
        if let overrideURL {
            baseDir = overrideURL
        } else if let explicitDirectoryURL {
            baseDir = explicitDirectoryURL
        } else if let normalizedEnv {
            baseDir = URL(fileURLWithPath: normalizedEnv, isDirectory: true)
        } else {
            baseDir = Self.defaultBundleDirectoryURL()
        }
        loadedDirectoryURL = baseDir

        guard let baseDir else { return }
        let manifestURL = baseDir.appendingPathComponent("manifest.json")
        guard FileManager.default.fileExists(atPath: manifestURL.path),
              let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(SpriteManifest.self, from: data) else {
            return
        }

        for (key, entry) in manifest.sprites {
            let fileURL = baseDir.appendingPathComponent(entry.file)
            guard FileManager.default.fileExists(atPath: fileURL.path) else { continue }
            let emissiveURL = entry.emissiveFile.flatMap { path -> URL? in
                let candidate = baseDir.appendingPathComponent(path)
                return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
            }
            entries[key] = ResolvedEntry(entry: entry, fileURL: fileURL, emissiveURL: emissiveURL)
        }
    }

    private static func defaultBundleDirectoryURL() -> URL? {
        if let url = Bundle.module.url(forResource: "manifest", withExtension: "json", subdirectory: "Resources/Sprites") {
            return url.deletingLastPathComponent()
        }
        if let url = Bundle.module.url(forResource: "manifest", withExtension: "json", subdirectory: "Sprites") {
            return url.deletingLastPathComponent()
        }
        return nil
    }

    private func loadSourceImage(url: URL, cacheKey: String) -> CGImage? {
        let key = cacheKey as NSString
        if let cached = sourceCache.object(forKey: key) {
            return cached
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        sourceCache.setObject(image, forKey: key, cost: Self.imageCost(image))
        return image
    }

    private func sliceImage(
        _ sheet: CGImage,
        index: Int,
        cols: Int,
        rows: Int,
        cacheKey: String
    ) -> CGImage? {
        let key = cacheKey as NSString
        if let cached = variantCache.object(forKey: key) {
            return cached
        }
        let cellWidth = sheet.width / max(1, cols)
        let cellHeight = sheet.height / max(1, rows)
        guard cellWidth > 0, cellHeight > 0 else { return nil }
        let col = index % max(1, cols)
        let row = index / max(1, cols)
        let rect = CGRect(
            x: col * cellWidth,
            y: row * cellHeight,
            width: cellWidth,
            height: cellHeight
        )
        guard rect.maxX <= CGFloat(sheet.width),
              rect.maxY <= CGFloat(sheet.height),
              let cropped = sheet.cropping(to: rect) else {
            return nil
        }
        variantCache.setObject(cropped, forKey: key, cost: Self.imageCost(cropped))
        return cropped
    }

    private func renderStackView(
        entry: SpriteEntry,
        strip: CGImage,
        emissiveStrip: CGImage?,
        key: String,
        bucket: Int,
        bucketCount: Int
    ) -> (base: CGImage, emissive: CGImage?, defaultAnchorY: Double)? {
        let sliceCount = max(1, entry.sliceCount ?? max(1, strip.width / max(1, entry.sliceWidth ?? strip.height)))
        let sliceWidth = max(1, entry.sliceWidth ?? (strip.width / sliceCount))
        let sliceHeight = max(1, entry.sliceHeight ?? strip.height)
        let spacing = max(0.25, entry.sliceSpacing ?? 1.0)
        let squash = max(0.1, min(2.0, entry.squash ?? Double(IsoProjection.fy / IsoProjection.s)))

        let diag = ceil(hypot(Double(sliceWidth), Double(sliceHeight)))
        let outW = max(1, Int(diag) + 4)
        let baseCenterY = ceil(diag * squash * 0.5) + 2.0
        let outH = max(1, Int(ceil(diag * squash + Double(sliceCount - 1) * spacing)) + 4)
        let defaultAnchorY = (Double(outH) - baseCenterY) / Double(outH)

        let cacheKey = "\(key)#stack:\(bucket)" as NSString
        let emissiveCacheKey = "\(key)#stackEmissive:\(bucket)" as NSString
        if let cachedBase = variantCache.object(forKey: cacheKey) {
            let cachedEmissive = emissiveStrip != nil ? variantCache.object(forKey: emissiveCacheKey) : nil
            return (cachedBase, cachedEmissive, defaultAnchorY)
        }

        let theta = (Double.pi * 2.0 * Double(bucket) / Double(max(1, bucketCount))) + (entry.angleOffset ?? 0)
        guard let renderedBase = bakeStackCGImage(
            strip: strip,
            sliceCount: sliceCount,
            sliceWidth: sliceWidth,
            sliceHeight: sliceHeight,
            spacing: spacing,
            squash: squash,
            theta: theta,
            outW: outW,
            outH: outH,
            baseCenterY: baseCenterY
        ) else {
            return nil
        }
        variantCache.setObject(renderedBase, forKey: cacheKey, cost: outW * outH * 4)

        var renderedEmissive: CGImage?
        if let emissiveStrip {
            renderedEmissive = bakeStackCGImage(
                strip: emissiveStrip,
                sliceCount: sliceCount,
                sliceWidth: sliceWidth,
                sliceHeight: sliceHeight,
                spacing: spacing,
                squash: squash,
                theta: theta,
                outW: outW,
                outH: outH,
                baseCenterY: baseCenterY
            )
            if let renderedEmissive {
                variantCache.setObject(renderedEmissive, forKey: emissiveCacheKey, cost: outW * outH * 4)
            }
        }
        return (renderedBase, renderedEmissive, defaultAnchorY)
    }

    private func bakeStackCGImage(
        strip: CGImage,
        sliceCount: Int,
        sliceWidth: Int,
        sliceHeight: Int,
        spacing: Double,
        squash: Double,
        theta: Double,
        outW: Int,
        outH: Int,
        baseCenterY: Double
    ) -> CGImage? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: outW,
                  height: outH,
                  bitsPerComponent: 8,
                  bytesPerRow: outW * 4,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }
        ctx.clear(CGRect(x: 0, y: 0, width: outW, height: outH))
        ctx.interpolationQuality = .none
        ctx.setAllowsAntialiasing(false)

        let cx = Double(outW) * 0.5
        let sliceDrawRect = CGRect(
            x: -Double(sliceWidth) * 0.5,
            y: -Double(sliceHeight) * 0.5,
            width: Double(sliceWidth),
            height: Double(sliceHeight)
        )

        for sliceIndex in 0..<sliceCount {
            let cropRect = CGRect(
                x: sliceIndex * sliceWidth,
                y: 0,
                width: sliceWidth,
                height: sliceHeight
            )
            guard cropRect.maxX <= CGFloat(strip.width),
                  cropRect.maxY <= CGFloat(strip.height),
                  let slice = strip.cropping(to: cropRect) else {
                continue
            }
            ctx.saveGState()
            ctx.translateBy(x: cx, y: baseCenterY + Double(sliceIndex) * spacing)
            ctx.scaleBy(x: 1.0, y: squash)
            ctx.rotate(by: -theta)
            ctx.draw(slice, in: sliceDrawRect)
            ctx.restoreGState()
        }
        return ctx.makeImage()
    }

    // MARK: - CoreGraphics Atmospheric Pre-Tinter & Compositing

    func tintedSpriteImage(
        base: CGImage,
        cacheKey: String,
        sample: CityPalette.Sample
    ) -> CGImage {
        let nightClamped = min(1, max(0, sample.night))
        let tintClamped = min(1, max(0, sample.tintAmount))
        let nightBucket = Int((nightClamped * 24).rounded())
        let tintBucket = Int((tintClamped * 12).rounded())
        if nightBucket == 0 && tintBucket == 0 {
            return base
        }

        let trQ = Int(min(15, max(0, (sample.tint.r / 16.0).rounded(.down))))
        let tgQ = Int(min(15, max(0, (sample.tint.g / 16.0).rounded(.down))))
        let tbQ = Int(min(15, max(0, (sample.tint.b / 16.0).rounded(.down))))
        let tintRGBHash = (trQ << 8) | (tgQ << 4) | tbQ
        let fullKey = "\(cacheKey)#atm:\(nightBucket):\(tintBucket):\(tintRGBHash)" as NSString
        if let cached = variantCache.object(forKey: fullKey) {
            return cached
        }

        let w = max(1, base.width)
        let h = max(1, base.height)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: w,
                  height: h,
                  bitsPerComponent: 8,
                  bytesPerRow: w * 4,
                  space: colorSpace,
                  bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return base
        }

        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.clear(bounds)
        ctx.interpolationQuality = .none
        ctx.setAllowsAntialiasing(false)
        ctx.draw(base, in: bounds)

        if tintBucket > 0 {
            let effTint = Double(tintBucket) / 12.0
            let tintAlpha = CGFloat(effTint * 0.35)
            let tr = CGFloat(min(1, max(0, sample.tint.r / 255.0)))
            let tg = CGFloat(min(1, max(0, sample.tint.g / 255.0)))
            let tb = CGFloat(min(1, max(0, sample.tint.b / 255.0)))
            if let color = CGColor(colorSpace: colorSpace, components: [tr, tg, tb, tintAlpha]) {
                ctx.setBlendMode(.sourceAtop)
                ctx.setFillColor(color)
                ctx.fill(bounds)
            }
        }

        if nightBucket > 0 {
            let effNight = Double(nightBucket) / 24.0
            let nightStrength = pow(effNight, 1.35)
            let shadeAlpha = CGFloat(0.68 * nightStrength)
            let sky = CalmCityStyle.midnightSky
            if let color = CGColor(
                colorSpace: colorSpace,
                components: [CGFloat(sky.r / 255.0), CGFloat(sky.g / 255.0), CGFloat(sky.b / 255.0), shadeAlpha]
            ) {
                ctx.setBlendMode(.sourceAtop)
                ctx.setFillColor(color)
                ctx.fill(bounds)
            }
        }

        guard let tinted = ctx.makeImage() else {
            return base
        }
        variantCache.setObject(tinted, forKey: fullKey, cost: w * h * 4)
        return tinted
    }

    private func drawBakedSprite(
        base: CGImage,
        baseCacheKey: String,
        emissive: CGImage?,
        entry: SpriteEntry,
        context: inout GraphicsContext,
        at point: CGPoint,
        sample: CityPalette.Sample,
        litFraction: Double,
        opacity: Double,
        scaleMultiplier: CGFloat,
        flipX: Bool,
        defaultAnchorY: Double,
        accentColor: Color?
    ) {
        guard opacity > 0.001 else { return }
        let rect = entry.projectedRect(
            key: baseCacheKey.prefix { $0 != "#" }, at: point, pixelWidth: base.width, pixelHeight: base.height,
            scaleMultiplier: scaleMultiplier, defaultAnchorY: defaultAnchorY
        )

        var source = base
        var sourceKey = baseCacheKey
        if let accentColor,
           baseCacheKey.hasPrefix(Self.accentRecolorKeyPrefix),
           let bucket = Self.accentHueBucket(accentColor) {
            sourceKey = "\(baseCacheKey)#accent:\(bucket)"
            source = accentRecoloredImage(base, cacheKey: sourceKey, hueBucket: bucket)
        }
        if let shaded = heroLitImage(
            base: base, baseCacheKey: baseCacheKey, emissive: emissive,
            source: source, sourceKey: sourceKey, rect: rect, point: point,
            mirrored: flipX, litFraction: litFraction
        ) {
            var direct = context
            direct.opacity *= opacity
            let destination = flipX ? rect.offsetBy(dx: 2 * (point.x - rect.midX), dy: 0) : rect
            let image = direct.resolve(Image(decorative: shaded, scale: 1).interpolation(.none))
            direct.draw(image, in: destination)
            return
        }

        var drawContext = context
        if flipX {
            drawContext.concatenate(
                CGAffineTransform(translationX: point.x, y: 0)
                    .scaledBy(x: -1, y: 1)
                    .translatedBy(x: -point.x, y: 0)
            )
        }
        let tintedBase = tintedSpriteImage(base: source, cacheKey: sourceKey, sample: sample)
        let resolvedBase = drawContext.resolve(Image(decorative: tintedBase, scale: 1).interpolation(.none))
        var direct = drawContext
        direct.opacity *= opacity
        direct.draw(resolvedBase, in: rect)

        if let emissive {
            let clampedLit = min(1, max(0, litFraction))
            let emissiveAlpha = (0.15 + 0.85 * min(1, max(0, sample.night))) * clampedLit
            if emissiveAlpha > 0.005 {
                let resolvedEmissive = drawContext.resolve(Image(decorative: emissive, scale: 1).interpolation(.none))
                var glowContext = drawContext
                glowContext.opacity *= opacity * emissiveAlpha
                glowContext.blendMode = .plusLighter
                glowContext.draw(resolvedEmissive, in: rect)
            }
        }
    }

    private func heroLitImage(
        base: CGImage, baseCacheKey: String, emissive: CGImage?,
        source: CGImage, sourceKey: String, rect: CGRect, point: CGPoint,
        mirrored: Bool, litFraction: Double
    ) -> CGImage? {
        guard let profile = CityHeroRelief.Profile(cacheKey: baseCacheKey),
              Thread.isMainThread, rect.width > 0, rect.height > 0 else { return nil }
        // The atlas remains callable off-main for retained and legacy draws.
        // Only the synchronous Canvas entry point can install a hero frame.
        return MainActor.assumeIsolated {
            guard let frame = Self.heroFrame else { return nil }
            // A camera gesture moves the viewport, not the local light field.
            // Pin the last shade per pose and world cell until the gesture ends.
            let offset = Self.heroLightOffset
            let ground = CGPoint(x: point.x + offset.projected.x, y: point.y + offset.projected.y)
            let modelScale = Float(rect.width * CityScale.groundTexelsPerWorldUnit / (IsoProjection.s * CGFloat(base.width)))
            let phase = Int((frame.sample.t * 192).rounded())
            let emission = Int((max(0, min(1, litFraction)) * 8).rounded())
            let alias = "gesture:\(sourceKey):\(mirrored):\(emission):\(modelScale):\(Int(ground.x)):\(Int(ground.y)):\(offset.worldZ):\(phase):\(frame.storm):\(frame.flash)" as NSString
            if frame.interacting, let image = variantCache.object(forKey: alias) { return image }
            let key = baseCacheKey as NSString
            let relief: CityHeroRelief
            if let cached = heroReliefCache.object(forKey: key), cached.source === base {
                relief = cached
            } else {
                let anchor = CGPoint(
                    x: (point.x - rect.minX) * CGFloat(base.width) / rect.width,
                    y: (point.y - rect.minY) * CGFloat(base.height) / rect.height
                )
                guard let baked = CityHeroRelief(source: base, emissive: emissive, anchor: anchor, profile: profile)
                else { return nil }
                relief = baked
                heroReliefCache.setObject(baked, forKey: key, cost: baked.cost)
            }
            // Authored relief has its own texel density, independent of zoom.
            let extent = min(CityVoxelFrame.maximumReceiverExtent, max(1.8, Float(rect.width / (4 * IsoProjection.s))))
            let pivot = CGPoint(x: ground.x, y: ground.y - offset.worldZ * IsoProjection.fz)
            let lights = frame.lights(at: pivot, surfaceZ: offset.worldZ, extent: extent)
            let step = relief.emits ? emission : 0
            let image = CityVoxelCache.shared.sprite(
                key: "hero:\(relief.cacheID):\(sourceKey):\(step)", angle: mirrored ? 1 : 0,
                sample: frame.sample, lights: lights, storm: frame.storm, flash: frame.flash, modelScale: modelScale
            ) {
                relief.buffer(mirrored: mirrored, accentImage: source === base ? nil : source, emissionStep: step,
                              modelScale: modelScale)
            }.image
            variantCache.setObject(image, forKey: alias, cost: image.bytesPerRow * image.height)
            return image
        }
    }

    static func sheetFrameIndex(
        time: TimeInterval,
        defaultFPS: Double,
        fpsOverride: Double?,
        speedMultiplier: Double,
        phaseOffset: Double,
        totalFrames: Int,
        reduceMotion: Bool
    ) -> Int {
        guard !reduceMotion, totalFrames > 1 else { return 0 }
        let safeDefault = defaultFPS.isFinite ? max(0.25, min(60.0, defaultFPS)) : 8.0
        let rawBase: Double
        if let fpsOverride {
            if fpsOverride.isFinite {
                rawBase = fpsOverride
            } else if fpsOverride == .infinity {
                rawBase = 60.0
            } else {
                rawBase = 0.25
            }
        } else {
            rawBase = safeDefault
        }
        let safeSpeed: Double
        if speedMultiplier.isFinite {
            safeSpeed = max(0.0, speedMultiplier)
        } else if speedMultiplier == .infinity {
            safeSpeed = 60.0
        } else {
            safeSpeed = 0.0
        }
        let product = rawBase * safeSpeed
        let effectiveFPS = product.isFinite ? min(60.0, max(0.25, product)) : 60.0
        let safeTime = time.isFinite ? time : 0.0
        let safePhase = phaseOffset.isFinite ? phaseOffset : 0.0
        let total = Double(totalFrames)
        let cyclePeriod = total / effectiveFPS
        guard cyclePeriod.isFinite, cyclePeriod > 0 else { return 0 }
        let wrappedTime = safeTime.truncatingRemainder(dividingBy: cyclePeriod)
        let wrappedPhase = safePhase.truncatingRemainder(dividingBy: total)
        let scaled = wrappedTime * effectiveFPS + wrappedPhase
        guard scaled.isFinite else { return 0 }
        let mod = Int(floor(scaled)) % totalFrames
        return mod < 0 ? mod + totalFrames : mod
    }
}
