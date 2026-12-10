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
    private let imageCache: NSCache<NSString, CGImage>

    init(directoryURL: URL? = nil, enabled: Bool? = nil) {
        self.explicitDirectoryURL = directoryURL
        self.instanceEnabled = enabled
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 512
        cache.totalCostLimit = 64 * 1024 * 1024
        self.imageCache = cache
        loadManifestLocked(force: true)
    }

    /// Forces a manifest reload and cache flush (useful for live asset iteration).
    func reload(from directoryURL: URL? = nil) {
        lock.lock()
        defer { lock.unlock() }
        if let directoryURL {
            loadedDirectoryURL = directoryURL
        }
        loadManifestLocked(force: true, overrideURL: directoryURL)
    }

    var isEnabled: Bool {
        if let raw = getenv("CGC_DISABLE_SPRITES"), String(cString: raw) == "1" {
            return false
        }
        if let instanceEnabled {
            return instanceEnabled && Self.enabled
        }
        return Self.enabled
    }

    var spriteCount: Int {
        lock.lock()
        defer { lock.unlock() }
        refreshEnvironmentIfNeededLocked()
        return entries.count
    }

    func hasSprite(key: String) -> Bool {
        guard isEnabled else { return false }
        lock.lock()
        defer { lock.unlock() }
        refreshEnvironmentIfNeededLocked()
        return entries[key] != nil
    }

    func firstAvailableKey(_ keys: [String]) -> String? {
        guard isEnabled else { return nil }
        lock.lock()
        defer { lock.unlock() }
        refreshEnvironmentIfNeededLocked()
        for key in keys where entries[key] != nil {
            return key
        }
        return nil
    }

    func entry(forKey key: String) -> SpriteEntry? {
        guard isEnabled else { return nil }
        lock.lock()
        defer { lock.unlock() }
        refreshEnvironmentIfNeededLocked()
        return entries[key]?.entry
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
        guard let resolved = resolvedEntry(forKey: key),
              let baseImage = loadSourceImage(url: resolved.fileURL, cacheKey: "src:\(key)") else {
            return false
        }
        let emissiveImage = resolved.emissiveURL.flatMap {
            loadSourceImage(url: $0, cacheKey: "src-emissive:\(key)")
        }
        let entry = resolved.entry
        let spriteImage: CGImage
        let emissiveSpriteImage: CGImage?
        switch entry.kind {
        case .static:
            spriteImage = baseImage
            emissiveSpriteImage = emissiveImage
        case .sheet:
            let cols = max(1, entry.cols ?? 1)
            let rows = max(1, entry.rows ?? 1)
            spriteImage = sliceImage(baseImage, index: 0, cols: cols, rows: rows, cacheKey: "\(key)#frame:0") ?? baseImage
            emissiveSpriteImage = emissiveImage.flatMap {
                sliceImage($0, index: 0, cols: cols, rows: rows, cacheKey: "\(key)#emissiveFrame:0")
            }
        case .turntable:
            let angles = max(1, entry.angles ?? entry.cols ?? entry.frameCount ?? 16)
            let cols = max(1, entry.cols ?? angles)
            let rows = max(1, entry.rows ?? ((angles + cols - 1) / cols))
            spriteImage = sliceImage(baseImage, index: 0, cols: cols, rows: rows, cacheKey: "\(key)#angle:0") ?? baseImage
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

    /// Draws an animated sprite sheet frame driven by `time`, `fps`, and `phaseOffset`
    /// (frozen at frame 0 when `reduceMotion == true`).
    @discardableResult
    func drawSheetFrame(
        key: String,
        context: inout GraphicsContext,
        at point: CGPoint,
        time: TimeInterval,
        phaseOffset: Double = 0,
        reduceMotion: Bool = false,
        flipX: Bool = false,
        sample: CityPalette.Sample,
        litFraction: Double = 1.0,
        opacity: Double = 1.0,
        scaleMultiplier: CGFloat = 1.0,
        accentColor: Color? = nil
    ) -> Bool {
        guard let resolved = resolvedEntry(forKey: key),
              let sheetImage = loadSourceImage(url: resolved.fileURL, cacheKey: "src:\(key)") else {
            return false
        }
        let entry = resolved.entry
        let emissiveSheet = resolved.emissiveURL.flatMap {
            loadSourceImage(url: $0, cacheKey: "src-emissive:\(key)")
        }

        let cols = max(1, entry.cols ?? entry.frameCount ?? 1)
        let rows = max(1, entry.rows ?? 1)
        let totalFrames = max(1, entry.frameCount ?? (cols * rows))
        let frameIndex: Int
        if reduceMotion || totalFrames <= 1 {
            frameIndex = 0
        } else {
            let fps = max(0, entry.fps ?? 8.0)
            let raw = Int(floor(time * fps + phaseOffset))
            let mod = raw % totalFrames
            frameIndex = mod < 0 ? mod + totalFrames : mod
        }

        guard let frame = sliceImage(
            sheetImage,
            index: frameIndex,
            cols: cols,
            rows: rows,
            cacheKey: "\(key)#frame:\(frameIndex)"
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
        guard let resolved = resolvedEntry(forKey: key),
              let sourceImage = loadSourceImage(url: resolved.fileURL, cacheKey: "src:\(key)") else {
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
            guard let viewImage = sliceImage(
                sourceImage,
                index: bucket,
                cols: cols,
                rows: rows,
                cacheKey: "\(key)#angle:\(bucket)"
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
        reduceMotion: Bool = false,
        sample: CityPalette.Sample,
        litFraction: Double = 1.0,
        opacity: Double = 1.0,
        scaleMultiplier: CGFloat = 1.0,
        accentColor: Color? = nil
    ) -> Bool {
        guard let entry = entry(forKey: key) else { return false }
        switch entry.kind {
        case .static:
            return drawStaticSprite(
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
                key: key,
                context: &context,
                at: point,
                time: time,
                phaseOffset: phaseOffset,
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
        refreshEnvironmentIfNeededLocked()
        return entries[key]
    }

    private func refreshEnvironmentIfNeededLocked() {
        guard explicitDirectoryURL == nil else { return }
        let envDir = getenv("CGC_SPRITE_DIR").map { String(cString: $0) }
        let normalizedEnv = (envDir?.isEmpty == false) ? envDir : nil
        if normalizedEnv != loadedEnvDirectory {
            loadManifestLocked(force: true)
        }
    }

    private func loadManifestLocked(force: Bool, overrideURL: URL? = nil) {
        if !force && loadedDirectoryURL != nil { return }
        entries.removeAll()
        imageCache.removeAllObjects()

        let envDir = getenv("CGC_SPRITE_DIR").map { String(cString: $0) }
        let normalizedEnv = (envDir?.isEmpty == false) ? envDir : nil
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
        if let cached = imageCache.object(forKey: key) {
            return cached
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        let cost = image.width * image.height * 4
        imageCache.setObject(image, forKey: key, cost: cost)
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
        if let cached = imageCache.object(forKey: key) {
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
        imageCache.setObject(cropped, forKey: key, cost: cropped.width * cropped.height * 4)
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
        if let cachedBase = imageCache.object(forKey: cacheKey) {
            let cachedEmissive = emissiveStrip != nil ? imageCache.object(forKey: emissiveCacheKey) : nil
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
        imageCache.setObject(renderedBase, forKey: cacheKey, cost: outW * outH * 4)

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
                imageCache.setObject(renderedEmissive, forKey: emissiveCacheKey, cost: outW * outH * 4)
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

    // MARK: - GraphicsContext Compositing

    private func drawBakedSprite(
        base: CGImage,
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
        let aspect = CGFloat(base.height) / CGFloat(max(1, base.width))
        let widthPoints: CGFloat
        let heightPoints: CGFloat
        if let worldWidth = entry.worldWidth {
            widthPoints = CGFloat(worldWidth) * IsoProjection.s * scaleMultiplier
            if let worldHeight = entry.worldHeight {
                heightPoints = CGFloat(worldHeight) * IsoProjection.fz * scaleMultiplier
            } else {
                heightPoints = widthPoints * aspect
            }
        } else if let worldHeight = entry.worldHeight {
            heightPoints = CGFloat(worldHeight) * IsoProjection.fz * scaleMultiplier
            widthPoints = heightPoints / max(0.000_1, aspect)
        } else {
            widthPoints = CGFloat(base.width) * 0.25 * scaleMultiplier
            heightPoints = CGFloat(base.height) * 0.25 * scaleMultiplier
        }

        let ax = CGFloat(entry.anchorX ?? 0.5)
        let ay = CGFloat(entry.anchorY ?? defaultAnchorY)
        let rect = CGRect(
            x: point.x - ax * widthPoints,
            y: point.y - ay * heightPoints,
            width: widthPoints,
            height: heightPoints
        )

        var drawContext = context
        if flipX {
            drawContext.concatenate(
                CGAffineTransform(translationX: point.x, y: 0)
                    .scaledBy(x: -1, y: 1)
                    .translatedBy(x: -point.x, y: 0)
            )
        }

        let resolvedBase = drawContext.resolve(Image(decorative: base, scale: 1).interpolation(.none))
        let needsAtmosphericTint = sample.tintAmount > 0.01 || sample.night > 0.01

        if needsAtmosphericTint {
            drawContext.drawLayer { layer in
                layer.opacity *= opacity
                layer.draw(resolvedBase, in: rect)
                if sample.tintAmount > 0.01 {
                    var tintLayer = layer
                    tintLayer.blendMode = .sourceAtop
                    tintLayer.fill(
                        Path(rect),
                        with: .color(sample.tint.color.opacity(sample.tintAmount * 0.35))
                    )
                }
                if sample.night > 0.01 {
                    let nightStrength = pow(min(1, max(0, sample.night)), 1.35)
                    var shadeLayer = layer
                    shadeLayer.blendMode = .sourceAtop
                    shadeLayer.fill(
                        Path(rect),
                        with: .color(CalmCityStyle.midnightSky.color.opacity(0.68 * nightStrength))
                    )
                }
            }
        } else {
            var direct = drawContext
            direct.opacity *= opacity
            direct.draw(resolvedBase, in: rect)
        }

        _ = accentColor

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
}
