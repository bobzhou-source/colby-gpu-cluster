import CoreGraphics
import Foundation
import Metal
import simd

// Ink is everything flat: the sky behind the world, paint on the ground, and tags above it. The app describes it with the
// operations it already used for Quartz; the result matches Quartz to rounding. A layer keeps its picture until told to redraw.

public struct InkClipStep {
    public let path: CGPath, evenOdd, antialias, inverse: Bool
    public var t: CGAffineTransform
    public init(path: CGPath, t: CGAffineTransform, evenOdd: Bool, antialias: Bool, inverse: Bool) {
        (self.path, self.t, self.evenOdd, self.antialias, self.inverse) = (path, t, evenOdd, antialias, inverse) }
    /// Installed the way Quartz does it, for masks that Quartz itself rasters.
    public func install(_ raw: CGContext) {
        raw.concatenate(t)
        raw.setShouldAntialias(antialias)
        if inverse {
            raw.addRect(raw.boundingBoxOfClipPath.insetBy(dx: -1, dy: -1))
            raw.addPath(evenOdd ? path : path.normalized(using: .winding))
            raw.clip(using: .evenOdd)
        } else {
            raw.addPath(path)
            raw.clip(using: evenOdd ? .evenOdd : .winding)
        }
        raw.concatenate(t.inverted())
    }
}
/// A chain of clips, outermost first. Immutable, and shared by everything drawn through it.
public final class InkClip {
    public let parent: InkClip?, step: InkClipStep
    private(set) lazy var chain: [InkClipStep] = (parent?.chain ?? []) + [step]
    public init(_ parent: InkClip?, _ step: InkClipStep) { (self.parent, self.step) = (parent, step) }
}
/// How one operation is painted. `t` maps ink points to points; the canvas scale takes those to device pixels, origin top left.
public struct InkPen {
    public var t: CGAffineTransform, opacity: Double, blend: CGBlendMode, clip: InkClip?
    public init(t: CGAffineTransform = .identity, opacity: Double = 1, blend: CGBlendMode = .normal, clip: InkClip? = nil) {
        (self.t, self.opacity, self.blend, self.clip) = (t, opacity, blend, clip) }
}

/// Shader sources travel with the package and are compiled here; macOS keeps the result, so only the first launch pays for it.
public enum EngineShaders {
    /// Beside a command line build, inside an installed app, or in a test bundle. Not Bundle.module: that ends the process where it finds nothing,
    /// and its resourceURL points into our own folder named Resources.
    static let folder: URL? = BakeFile.searchRoots.lazy.flatMap { root in
        ["Shaders", "Contents/Resources/Shaders"].map { root.appendingPathComponent("ColbyGPUCluster_VoxelEngine.bundle").appendingPathComponent($0) }
    }.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("Ink.metal").path) }
    /// `name` is a file in Shaders, without its extension. Slow the first time: call it off the main thread.
    public static func library(_ name: String, on device: MTLDevice) throws -> MTLLibrary {
        guard let url = folder?.appendingPathComponent(name + ".metal") else { throw CocoaError(.fileNoSuchFile) }
        let options = MTLCompileOptions(); options.languageVersion = .version3_0
        return try device.makeLibrary(source: String(contentsOf: url, encoding: .utf8), options: options) }
}

/// One picture of ink. It costs a single quad per frame; drawing happens only in `InkRenderer.redraw`.
public final class InkLayer {
    public fileprivate(set) var texture: MTLTexture?
    /// Times it has been drawn, for tests and for the frame log.
    public fileprivate(set) var redraws = 0
    public init() {}
    public func clear() { texture = nil }
}

/// Draws ink layers and lays them over a frame. Use it from one thread.
public final class InkRenderer {
    public struct Refused: Error { public let reason: String }
    struct Pipe: Hashable { var flattens = false; let blend: Int32, depth: Int }
    private struct PipeKey: Hashable { let pipe: Pipe, attachments: Int }
    static let maskSlots = 8, sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    static let format = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    public let device: MTLDevice
    let atlas: InkAtlas, shapes: InkShapes
    var rasters: [[AnyHashable]: (image: CGImage, owner: AnyObject?)] = [:]
    private let queue: MTLCommandQueue, library: MTLLibrary, over: MTLRenderPipelineState, blank: MTLTexture
    private var pipes: [PipeKey: MTLRenderPipelineState] = [:], last: MTLCommandBuffer?
    private lazy var canvas = InkCanvas(self)
    /// `library` holds Shaders/Ink.metal. Frames that show a layer must be committed to the same `queue`, so they wait for its drawing.
    /// `imageBytes` bounds the images kept between redraws; a single picture that needs more is refused.
    public init(queue: MTLCommandQueue, library: MTLLibrary, imageBytes: Int = 24 << 20) throws {
        (self.queue, self.library, device) = (queue, library, queue.device)
        (atlas, shapes) = (InkAtlas(device: queue.device, byteLimit: imageBytes), InkShapes(device: queue.device))
        let d = MTLRenderPipelineDescriptor(), a = d.colorAttachments[0]!
        d.vertexFunction = library.makeFunction(name: "inkLayerCorner"); d.fragmentFunction = library.makeFunction(name: "inkLayer")
        a.pixelFormat = .bgra8Unorm; a.isBlendingEnabled = true
        (a.sourceRGBBlendFactor, a.sourceAlphaBlendFactor, a.destinationRGBBlendFactor, a.destinationAlphaBlendFactor) = (.one, .one, .oneMinusSourceAlpha, .oneMinusSourceAlpha)
        over = try queue.device.makeRenderPipelineState(descriptor: d)
        let one = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: 1, height: 1, mipmapped: false)
        guard let blank = queue.device.makeTexture(descriptor: one) else { throw Refused(reason: "no texture") }
        self.blank = blank }
    public var residentBytes: Int { atlas.bytes + shapes.atlasBytes }

    /// Paint `layer` afresh, `width` by `height` device pixels. `paint` may run twice: images that did not fit get an empty atlas.
    public func redraw(_ layer: InkLayer, width: Int, height: Int, scale: CGFloat, _ paint: (InkCanvas) -> Void) throws {
        guard width > 0, height > 0 else { return layer.clear() }
        // Images and masks are written by the CPU, so the drawing that last read them has to be over.
        last?.waitUntilCompleted(); last = nil
        if layer.texture?.width != width || layer.texture?.height != height {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]; d.storageMode = .private
            layer.texture = device.makeTexture(descriptor: d) }
        guard let texture = layer.texture else { throw Refused(reason: "no texture") }
        for attempt in 0...1 {
            guard let command = queue.makeCommandBuffer() else { throw Refused(reason: "no command buffer") }
            atlas.beginFrame(); shapes.beginFrame()
            canvas.begin(width: width, height: height, scale: scale)
            paint(canvas)
            do { try canvas.encode(into: texture, command) } catch { if attempt == 0 { continue }; layer.clear(); throw error }
            command.commit(); last = command
            layer.redraws += 1
            return } }
    /// Lay a finished layer over `target`, in device pixels. At its own size on whole pixels it is copied exactly.
    public func composite(_ layer: InkLayer, in frame: CGRect, into target: MTLTexture, _ commands: MTLCommandBuffer, clearing: MTLClearColor? = nil) {
        let pass = MTLRenderPassDescriptor(), a = pass.colorAttachments[0]!
        a.texture = target; a.storeAction = .store; a.loadAction = clearing == nil ? .load : .clear
        if let clearing { a.clearColor = clearing }
        guard clearing != nil || layer.texture != nil, let e = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        defer { e.endEncoding() }
        guard let texture = layer.texture else { return }
        let w = CGFloat(target.width), h = CGFloat(target.height)
        var box = SIMD4<Float>(Float(frame.minX / w * 2 - 1), Float(1 - frame.minY / h * 2), Float(frame.width / w * 2), Float(-frame.height / h * 2))
        var exact = frame == frame.integral && Int(frame.width) == texture.width && Int(frame.height) == texture.height
        e.setRenderPipelineState(over)
        e.setVertexBytes(&box, length: 16, index: 0); e.setFragmentBytes(&exact, length: 1, index: 0); e.setFragmentTexture(texture, index: 0)
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4) }
    /// Drop every cached image and mask. Layers keep their pictures.
    public func sleep() { last?.waitUntilCompleted(); last = nil; atlas.empty(); shapes.empty(); rasters.removeAll() }

    func bindTextures(_ e: MTLRenderCommandEncoder) {
        let art = atlas.textures, masks = shapes.pages, n = InkAtlas.slots
        e.setFragmentTextures((0..<n).map { $0 < art.count ? art[$0] ?? blank : blank }, range: 0..<n)
        e.setFragmentTextures((0..<Self.maskSlots).map { $0 < masks.count ? masks[$0] : blank }, range: n..<(n + Self.maskSlots)) }
    func pipeline(_ p: Pipe, attachments: Int) throws -> MTLRenderPipelineState {
        let id = PipeKey(pipe: p, attachments: attachments)
        if let hit = pipes[id] { return hit }
        let mode = CGBlendMode(rawValue: p.blend)!, d = MTLRenderPipelineDescriptor(), k = MTLFunctionConstantValues()
        let fixed: (MTLBlendFactor, MTLBlendFactor)? = switch mode {
            case .normal: (.one, .oneMinusSourceAlpha)
            case .screen: (.one, .oneMinusSourceColor)
            case .destinationOut: (.zero, .oneMinusSourceAlpha)
            case .plusLighter: (.one, .one)
            case .copy, .clear: (.one, .zero)
            case .sourceAtop: (.destinationAlpha, .oneMinusSourceAlpha)
            case .destinationOver: (.oneMinusDestinationAlpha, .one)
            case .destinationIn: (.zero, .sourceAlpha)
            case .sourceIn: (.destinationAlpha, .zero)
            case .sourceOut: (.oneMinusDestinationAlpha, .zero)
            default: nil }
        var target = Int32(p.depth), custom = fixed == nil ? p.blend : -1
        k.setConstantValue(&target, type: .int, index: 0); k.setConstantValue(&custom, type: .int, index: 1)
        d.vertexFunction = library.makeFunction(name: "inkCorner")
        d.fragmentFunction = try library.makeFunction(name: p.flattens ? "inkFlatten" : "inkPaint", constantValues: k)
        for i in 0..<attachments { let a = d.colorAttachments[i]!
            a.pixelFormat = .bgra8Unorm
            guard i == p.depth else { a.writeMask = []; continue }
            if let (s, t) = fixed { a.isBlendingEnabled = true
                (a.sourceRGBBlendFactor, a.sourceAlphaBlendFactor, a.destinationRGBBlendFactor, a.destinationAlphaBlendFactor) = (s, s, t, t) } }
        let state = try device.makeRenderPipelineState(descriptor: d)
        pipes[id] = state
        return state }
}

enum InkCoverage {
  // Rects are disjoint, integer device pixels, x/y/width/height. UVs are normalized x/y/width/height.
  case rects([SIMD4<Float>])
  case mask(page: Int, uv: SIMD4<Float>, rect: SIMD4<Float>)
  case empty
}

// Every instance covers whole device pixels; the fragment decides coverage itself, so Quartz's own rules can be reproduced.
// One pass in painter's order, one instance per quad, no depth buffer.
public final class InkCanvas {
    private struct Instance { var rect, m0, m1, src, color, offsets: SIMD4<Float>, ids: SIMD4<UInt32> }
    private enum Kind: UInt32 { case solid = 0, nearest, averaged, tiled, gradient, composite, clear }
    private struct Item { var i: Instance, pipe: InkRenderer.Pipe, clip: Int }
    static let maximumDepth = 3
    /// Below this an image is a speck, above it a sheet; neither is worth holding to a finer grid.
    static func holdsStill(_ area: CGFloat) -> Bool { area > 256 && area < 1_048_576 }
    private unowned let gpu: InkRenderer
    private var atlas: InkAtlas { gpu.atlas }
    private var shapes: InkShapes { gpu.shapes }
    private var buffer: MTLBuffer?, stopBuffer: MTLBuffer?
    private var instances: [Instance] = [], runs: [(pipe: InkRenderer.Pipe, start: Int, count: Int)] = [], stops: [SIMD4<Float>] = []
    public private(set) var width = 0, height = 0
    private var scale: CGFloat = 1, bounds = CGRect.zero, depth = 0, deepest = 0
    private var list: [Item] = [], clips: [(chain: [InkClipStep], reach: SIMD4<Float>)] = [], clipIDs: [ObjectIdentifier: Int] = [:], clipOwners: [InkClip] = []
    private var refusal: String?
    init(_ gpu: InkRenderer) { self.gpu = gpu }
    func begin(width: Int, height: Int, scale: CGFloat) {
        (self.width, self.height, self.scale, depth, deepest, refusal) = (width, height, scale, 0, 0, nil)
        bounds = CGRect(x: 0, y: 0, width: width, height: height)
        instances.removeAll(keepingCapacity: true); runs.removeAll(keepingCapacity: true); stops.removeAll(keepingCapacity: true); list.removeAll(keepingCapacity: true)
        clips.removeAll(keepingCapacity: true); clipIDs.removeAll(keepingCapacity: true); clipOwners.removeAll(keepingCapacity: true) }

    private func device(_ t: CGAffineTransform) -> CGAffineTransform { t.concatenating(CGAffineTransform(scaleX: scale, y: scale)) }
    /// Resolved in `finish`, once every draw through a clip is known, so a mask never covers more than those draws do.
    private func clipped(_ clip: InkClip?) -> Int {
        guard let clip else { return -1 }
        let id = ObjectIdentifier(clip)
        if let hit = clipIDs[id] { return hit }
        clipIDs[id] = clips.count; clipOwners.append(clip)
        return through(clip.chain) }
    private func through(_ chain: [InkClipStep]) -> Int {
        let to = CGAffineTransform(scaleX: scale, y: scale)
        clips.append((chain.map { var s = $0; s.t = s.t.concatenating(to); return s }, SIMD4(.infinity, .infinity, -.infinity, -.infinity)))
        return clips.count - 1 }
    /// Installing a clip leaves its antialiasing in force, so images, strokes and text drawn through a hard clip get hard outlines too.
    private func softens(_ clip: Int) -> Bool { clip < 0 || clips[clip].chain.last!.antialias }
    private func emit(_ base: Instance, _ blend: CGBlendMode, clip: Int) {
        var i = base
        i.rect = Self.meet(i.rect, SIMD4(0, 0, Float(width), Float(height)))
        guard i.rect.z > 0, i.rect.w > 0 else { return }
        if clip >= 0 { let u = clips[clip].reach
            clips[clip].reach = SIMD4(min(u.x, i.rect.x), min(u.y, i.rect.y), max(u.z, i.rect.x + i.rect.z), max(u.w, i.rect.y + i.rect.w)) }
        list.append(.init(i: i, pipe: .init(blend: blend.rawValue, depth: depth), clip: clip)) }
    /// Turn the list into instances: rectangle clips split quads, the rest become masks.
    private func resolveClips() -> [InkCoverage] {
        let grid: Float = 32
        return clips.map { c in
            guard c.reach.z > c.reach.x else { return .empty }
            // Snapped outward so a mover inside a still clip keeps finding the same mask.
            let lo = (SIMD2(c.reach.x, c.reach.y) / grid).rounded(.down) * grid, hi = (SIMD2(c.reach.z, c.reach.w) / grid).rounded(.up) * grid
            let area = CGRect(x: CGFloat(lo.x), y: CGFloat(lo.y), width: CGFloat(hi.x - lo.x), height: CGFloat(hi.y - lo.y)).intersection(bounds)
            return shapes.clip(c.chain, bounds: area, viewport: bounds) ?? .rects([SIMD4(0, 0, Float(width), Float(height))]) } }
    private func settle() {
        let resolved = resolveClips()
        var layers: [(start: Int, reach: CGRect)] = []
        for item in list {
            func push(_ i: Instance, _ box: SIMD4<Float>) { var i = i
                i.rect = Self.meet(i.rect, box)
                guard i.rect.z > 0, i.rect.w > 0 else { return }
                if !layers.isEmpty { layers[layers.count - 1].reach = layers[layers.count - 1].reach.union(CGRect(x: CGFloat(i.rect.x), y: CGFloat(i.rect.y), width: CGFloat(i.rect.z), height: CGFloat(i.rect.w))) }
                add(i, item.pipe) }
            if item.i.ids.x == Kind.clear.rawValue { layers.append((instances.count, .null)); add(item.i, item.pipe); continue }
            if item.pipe.flattens { let r = layers.removeLast().reach
                guard !r.isNull else { continue }
                if !layers.isEmpty { layers[layers.count - 1].reach = layers[layers.count - 1].reach.union(r) }
                var i = item.i; i.rect = SIMD4(Float(r.minX), Float(r.minY), Float(r.width), Float(r.height)); add(i, item.pipe); continue }
            guard item.clip >= 0 else { push(item.i, item.i.rect); continue }
            switch resolved[item.clip] {
            case .empty: continue
            case let .rects(boxes): for r in boxes { push(item.i, r) }
            case let .mask(page, uv, rect): var i = item.i; i.ids.w = UInt32(page + 1)
                let o = origin(page, uv, rect); (i.offsets.z, i.offsets.w) = (o.x, o.y)
                push(i, rect) } } }
    private static func meet(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<Float> {
        let lo = SIMD2(max(a.x, b.x), max(a.y, b.y)), hi = SIMD2(min(a.x + a.z, b.x + b.z), min(a.y + a.w, b.y + b.w))
        return SIMD4(lo.x, lo.y, max(0, hi.x - lo.x), max(0, hi.y - lo.y)) }
    private func origin(_ page: Int, _ uv: SIMD4<Float>, _ rect: SIMD4<Float>) -> SIMD2<Float> { let p = shapes.pages[page]
        return SIMD2((uv.x * Float(p.width)).rounded() - rect.x, (uv.y * Float(p.height)).rounded() - rect.y) }
    private func add(_ i: Instance, _ pipe: InkRenderer.Pipe) {
        if runs.last?.pipe == pipe { runs[runs.count - 1].count += 1 } else { runs.append((pipe, instances.count, 1)) }
        instances.append(i) }
    /// Paint `ink` wherever the path covers.
    private func cover(_ ink: Instance, _ path: CGPath, _ t: CGAffineTransform, _ evenOdd: Bool, _ antialias: Bool, _ blend: CGBlendMode, _ clip: Int) {
        switch shapes.resolve(path, device(t), evenOdd: evenOdd, antialias: antialias, bounds: bounds) {
        case .empty: return
        case let .rects(list): for r in list { var i = ink; i.rect = r; emit(i, blend, clip: clip) }
        case let .mask(page, uv, rect): var i = ink; i.rect = rect; i.ids.z = UInt32(page + 1)
            let o = origin(page, uv, rect); (i.offsets.x, i.offsets.y) = (o.x, o.y)
            emit(i, blend, clip: clip) } }
    /// Quartz clips to the path before tiling or shading, so the path is the last link of the chain.
    private func shade(_ ink: Instance, _ path: CGPath, _ t: CGAffineTransform, _ evenOdd: Bool, _ antialias: Bool, _ blend: CGBlendMode, _ clip: InkClip?) {
        let box = path.boundingBoxOfPath.applying(device(t)).insetBy(dx: -2, dy: -2).integral.intersection(bounds)
        guard !box.isEmpty else { return }
        let link = through((clip?.chain ?? []) + [.init(path: path, t: t, evenOdd: evenOdd, antialias: antialias, inverse: false)])
        var i = ink; i.rect = SIMD4(Float(box.minX), Float(box.minY), Float(box.width), Float(box.height))
        emit(i, blend, clip: link) }
    private func instance(_ kind: Kind, _ color: SIMD4<Float> = .zero) -> Instance { Instance(rect: .zero, m0: .zero, m1: .zero, src: .zero, color: color, offsets: .zero, ids: SIMD4(kind.rawValue, 0, 0, 0)) }
    private static func premultiplied(_ c: SIMD4<Double>, _ opacity: Double) -> SIMD4<Float> { let a = c.w * opacity
        // Quartz rounds a half up where the GPU rounds it to even.
        return SIMD4(Float(c.x * a), Float(c.y * a), Float(c.z * a), Float(a)) + 0.002 / 255 }

    public func fill(_ path: CGPath, _ pen: InkPen, evenOdd: Bool, antialias: Bool, color: SIMD4<Double>) {
        guard pen.opacity > 0 else { return }
        cover(instance(.solid, Self.premultiplied(color, pen.opacity)), path, pen.t, evenOdd, antialias, pen.blend, clipped(pen.clip)) }
    public func stroke(_ path: CGPath, _ pen: InkPen, width: CGFloat, color: SIMD4<Double>) {
        fill(path.copy(strokingWithWidth: width, lineCap: .butt, lineJoin: .miter, miterLimit: 10), pen, evenOdd: false, antialias: softens(clipped(pen.clip)), color: color) }
    /// `source` is a stamp's serial, or 0.
    public func image(_ image: CGImage, source: UInt64 = 0, in r: CGRect, _ pen: InkPen, quality: CGInterpolationQuality) {
        guard pen.opacity > 0 else { return }
        // Only two filters live in the shader. A rare third one (nameplates, low) keeps Quartz's own.
        guard quality == .none || quality == .medium else {
            return quartz([ObjectIdentifier(image), quality.rawValue, r.minX, r.minY, r.width, r.height], holding: image, covering: r, pen) { c in
                c.interpolationQuality = quality; c.translateBy(x: r.minX, y: r.maxY); c.scaleBy(x: 1, y: -1); c.draw(image, in: CGRect(origin: .zero, size: r.size)) } }
        // Texels, top-left origin, to device pixels.
        let w = CGFloat(image.width), h = CGFloat(image.height)
        var place = CGAffineTransform(a: r.width / w, b: 0, c: 0, d: r.height / h, tx: r.minX, ty: r.minY).concatenating(device(pen.t))
        // Still stamps sit on a 1/256 pixel grid, held by their bottom-left corner.
        if source != 0, Self.holdsStill((abs(place.a) * w + abs(place.c) * h) * (abs(place.b) * w + abs(place.d) * h)) { let foot = CGPoint(x: 0, y: h).applying(place)
            place.tx += (foot.x * 256).rounded() / 256 - foot.x; place.ty += (foot.y * 256).rounded() / 256 - foot.y }
        // Within 1/512 of whole pixels on every side, Quartz takes the image to be whole.
        if quality == .none, place.b == 0, place.c == 0 {
            let d = CGRect(x: 0, y: 0, width: w, height: h).applying(place), x0 = d.minX.rounded(), y0 = d.minY.rounded(), x1 = d.maxX.rounded(), y1 = d.maxY.rounded()
            if x1 > x0, y1 > y0, max(abs(d.minX - x0), abs(d.minY - y0), abs(d.maxX - x1), abs(d.maxY - y1)) < 1 / 512 {
                place = CGAffineTransform(a: (x1 - x0) / w * (place.a < 0 ? -1 : 1), b: 0, c: 0, d: (y1 - y0) / h * (place.d < 0 ? -1 : 1), tx: place.a < 0 ? x1 : x0, ty: place.d < 0 ? y1 : y0) } }
        let box = CGRect(x: 0, y: 0, width: w, height: h).applying(place).insetBy(dx: -1, dy: -1).integral.intersection(bounds)
        guard !box.isEmpty else { return }
        let clip = clipped(pen.clip)
        guard let slot = atlas.slot(image, source: source) else { refusal = "image atlas full"; return }
        let m = place.inverted()
        func copy(_ texels: CGFloat, _ x: CGFloat, _ y: CGFloat) -> Float { Float(min(texels, max(1, (texels * hypot(x, y) - 1 / 256).rounded(.up)))) }
        var i = instance(quality == .medium ? .averaged : .nearest, SIMD4(Float(pen.opacity), copy(w, place.a, place.b), copy(h, place.c, place.d), softens(clip) ? 1 : 0))
        i.rect = SIMD4(Float(box.minX), Float(box.minY), Float(box.width), Float(box.height))
        // Centre the mapping on the quad, keeping single precision exact enough for large plates.
        let c = CGPoint(x: box.minX, y: box.minY).applying(m)
        i.m0 = SIMD4(Float(m.a), Float(m.b), Float(m.c), Float(m.d)); i.m1 = SIMD4(Float(c.x), Float(c.y), Float(w), Float(h))
        i.src = SIMD4(Float(slot.x), Float(slot.y), Float(box.minX), Float(box.minY)); i.ids.y = UInt32(slot.page)
        emit(i, pen.blend, clip: clip) }
    public func tiled(_ path: CGPath, _ pen: InkPen, evenOdd: Bool, antialias: Bool, image: CGImage, origin: CGPoint, tileScale k: CGFloat) {
        guard pen.opacity > 0 else { return }
        guard let slot = atlas.slot(image, source: 0) else { refusal = "image atlas full"; return }
        // Quartz scales the tile to whole pixels once, then repeats it from a whole-pixel origin. Image row 0 is the top of the tile above `origin`.
        let to = device(pen.t), corner = origin.applying(to)
        guard abs(to.b) + abs(to.c) < 1e-9, to.a > 0, to.d > 0 else { refusal = "rotated tiling"; return }
        var i = instance(.tiled, SIMD4(repeating: Float(pen.opacity)))
        i.m0 = SIMD4(Float(corner.x.rounded()), Float(corner.y.rounded()), Float(max(1, (k * to.a * CGFloat(image.width)).rounded())), Float(max(1, (k * to.d * CGFloat(image.height)).rounded())))
        i.m1 = SIMD4(0, 0, Float(image.width), Float(image.height))
        i.src = SIMD4(Float(slot.x), Float(slot.y), 0, 0); i.ids.y = UInt32(slot.page)
        shade(i, path, pen.t, evenOdd, antialias, pen.blend, pen.clip) }
    public func gradient(_ path: CGPath, _ pen: InkPen, evenOdd: Bool, antialias: Bool, from a: CGPoint, to b: CGPoint, stops list: [(color: SIMD4<Double>, at: CGFloat)]) {
        guard pen.opacity > 0, !list.isEmpty else { return }
        let m = device(pen.t).inverted(), d = CGPoint(x: b.x - a.x, y: b.y - a.y), q = d.x * d.x + d.y * d.y
        guard q > 0 else { return }
        var i = instance(.gradient, SIMD4(repeating: Float(pen.opacity)))
        // Position along the ramp is affine in device pixels.
        i.m0 = SIMD4(Float((m.a * d.x + m.b * d.y) / q), Float((m.c * d.x + m.d * d.y) / q), Float(((m.tx - a.x) * d.x + (m.ty - a.y) * d.y) / q), 0)
        i.ids.y = UInt32(stops.count); i.m1.x = Float(list.count)
        for s in list { stops.append(SIMD4(Float(s.color.x), Float(s.color.y), Float(s.color.z), Float(s.color.w))); stops.append(SIMD4(Float(s.at), 0, 0, 0)) }
        shade(i, path, pen.t, evenOdd, antialias, pen.blend, pen.clip) }
    /// Anything only Quartz can draw (text): rastered at its exact device phase, then composited like an image. `what` must name every input.
    public func quartz(_ what: [AnyHashable], holding owner: AnyObject? = nil, covering r: CGRect, _ pen: InkPen, _ paint: (CGContext) -> Void) {
        guard pen.opacity > 0 else { return }
        let to = device(pen.t), box = r.applying(to).insetBy(dx: -4, dy: -4).integral.intersection(bounds)
        guard !box.isEmpty else { return }
        let soft = softens(clipped(pen.clip)), key = what + [soft, to.a, to.b, to.c, to.d, to.tx, to.ty] as [AnyHashable]
        let raster: CGImage
        if let hit = gpu.rasters[key] { raster = hit.image } else {
            guard let c = CGContext(data: nil, width: Int(box.width), height: Int(box.height), bitsPerComponent: 8, bytesPerRow: 0, space: InkRenderer.sRGB,
                                    bitmapInfo: InkRenderer.format) else { refusal = "no raster"; return }
            c.translateBy(x: -box.minX, y: box.maxY); c.scaleBy(x: 1, y: -1); c.concatenate(to)
            c.setShouldAntialias(soft)
            paint(c)
            raster = c.makeImage()!
            if gpu.rasters.count >= 256 { gpu.rasters.removeAll() }
            gpu.rasters[key] = (raster, owner) }
        let unit = InkPen(t: CGAffineTransform(scaleX: 1 / scale, y: 1 / scale), opacity: pen.opacity, blend: pen.blend, clip: pen.clip)
        image(raster, in: box, unit, quality: .none) }

    /// A transparency layer lives in tile memory as another colour attachment: no pass break, no texture.
    public func beginLayer() {
        guard depth < Self.maximumDepth else { refusal = "layers nested deeper than \(Self.maximumDepth)"; return }
        depth += 1; deepest = max(deepest, depth)
        var i = instance(.clear); i.rect = SIMD4(0, 0, Float(width), Float(height))
        list.append(.init(i: i, pipe: .init(blend: CGBlendMode.copy.rawValue, depth: depth), clip: -1)) }
    public func endLayer() {
        depth -= 1
        list.append(.init(i: instance(.composite), pipe: .init(flattens: true, blend: CGBlendMode.normal.rawValue, depth: depth), clip: -1)) }

    // MARK: encoding
    func encode(into texture: MTLTexture, _ command: MTLCommandBuffer) throws {
        guard depth == 0 else { throw InkRenderer.Refused(reason: "unfinished layer") }
        if refusal == nil { settle() }
        if atlas.exhausted { refusal = "image atlas full" } else if shapes.atlasExhausted { refusal = "mask atlas full" } else if shapes.pages.count > InkRenderer.maskSlots { refusal = "too many mask pages" }
        if let refusal { throw InkRenderer.Refused(reason: refusal) }
        // The last frame that read these has finished: `redraw` waited for it.
        func fill<T>(_ b: inout MTLBuffer?, _ values: [T]) { let n = max(256, values.count * MemoryLayout<T>.stride)
            if (b?.length ?? 0) < n { b = gpu.device.makeBuffer(length: n * 3 / 2, options: .storageModeShared) }
            values.withUnsafeBytes { if let from = $0.baseAddress { b?.contents().copyMemory(from: from, byteCount: $0.count) } } }
        fill(&buffer, instances); fill(&stopBuffer, stops)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture; pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        if deepest > 0 { for i in 1...deepest {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
            d.usage = .renderTarget; d.storageMode = .memoryless
            pass.colorAttachments[i].texture = gpu.device.makeTexture(descriptor: d); pass.colorAttachments[i].loadAction = .clear; pass.colorAttachments[i].storeAction = .dontCare } }
        guard let e = command.makeRenderCommandEncoder(descriptor: pass) else { throw InkRenderer.Refused(reason: "no encoder") }
        defer { e.endEncoding() }
        var size = SIMD2<Float>(Float(width), Float(height))
        e.setVertexBytes(&size, length: 8, index: 1)
        e.setVertexBuffer(buffer, offset: 0, index: 0); e.setFragmentBuffer(buffer, offset: 0, index: 0); e.setFragmentBuffer(stopBuffer, offset: 0, index: 1)
        gpu.bindTextures(e)
        for run in runs {
            e.setRenderPipelineState(try gpu.pipeline(run.pipe, attachments: deepest + 1))
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: run.count, baseInstance: run.start) } }
}

/// Image pages. Small images are shelf-packed; a large one has a page of its own.
/// Pages that are mostly dead are dropped, and their few live images uploaded again when next drawn.
final class InkAtlas {
    struct Slot { let page: Int, x, y: Int }
    private struct Shelf { var x: Int; let y, h: Int }
    private struct Page { let texture: MTLTexture; var shelves: [Shelf] = [], top = 0, filled = 0, used: UInt64 = 0, keys: [UInt64] = []
        var bytes: Int { texture.width * texture.height * 4 } }
    private struct Entry { let slot: Slot, image: CGImage?, area: Int; var used: UInt64 }
    static let side = 1024, slots = 64
    /// Redraws an image may sit out before it counts as gone.
    static let memory: UInt64 = 24
    let device: MTLDevice, byteLimit: Int
    private var pages: [Page?] = [], entries: [UInt64: Entry] = [:]
    private var epoch: UInt64 = 0
    private(set) var exhausted = false, bytes = 0
    var textures: [MTLTexture?] { pages.map { $0?.texture } }
    init(device: MTLDevice, byteLimit: Int) { self.device = device; self.byteLimit = byteLimit }
    func beginFrame() {
        epoch += 1
        if exhausted { for i in pages.indices where pages[i] != nil { drop(i) }; exhausted = false }
        for i in pages.indices { if let p = pages[i], p.shelves.isEmpty, p.used + 3 < epoch { drop(i) } }
        guard epoch % 6 == 0 else { return }
        var live = [Int](repeating: 0, count: pages.count)
        for e in entries.values where e.used + Self.memory >= epoch { live[e.slot.page] += e.area }
        for i in pages.indices { if let p = pages[i], !p.shelves.isEmpty, live[i] * 5 < p.filled * 2, p.top * 2 > Self.side || live[i] == 0 { drop(i) } } }
    func empty() { pages = []; entries = [:]; bytes = 0 }
    private func drop(_ i: Int) {
        bytes -= pages[i]!.bytes
        for key in pages[i]!.keys { entries[key] = nil }
        pages[i] = nil }
    private static func address(_ image: CGImage) -> UInt64 { UInt64(UInt(bitPattern: ObjectIdentifier(image))) | 1 }
    /// A stamp has a serial of its own. Any other image goes by its address, and is kept alive so that cannot be reissued.
    func slot(_ image: CGImage, source: UInt64) -> Slot? {
        let key = source != 0 ? source << 1 : Self.address(image)
        if let hit = entries[key] { entries[key]!.used = epoch; pages[hit.slot.page]!.used = epoch; return hit.slot }
        let w = image.width, h = image.height
        guard let slot = place(w, h) else { exhausted = true; return nil }
        entries[key] = Entry(slot: slot, image: source == 0 ? image : nil, area: w * h, used: epoch)
        pages[slot.page]!.keys.append(key); pages[slot.page]!.used = epoch; pages[slot.page]!.filled += w * h
        upload(image, to: pages[slot.page]!.texture, slot, w, h)
        return slot }
    private func add(_ page: Page) -> Int {
        bytes += page.bytes
        if let i = pages.firstIndex(where: { $0 == nil }) { pages[i] = page; return i }
        pages.append(page); return pages.count - 1 }
    private func upload(_ image: CGImage, to texture: MTLTexture, _ slot: Slot, _ w: Int, _ h: Int) {
        let region = MTLRegionMake2D(slot.x, slot.y, w, h)
        let bgra = InkRenderer.format
        if image.bitsPerPixel == 32, image.bitmapInfo.rawValue == bgra, image.colorSpace?.model == .rgb, let data = image.dataProvider?.data {
            texture.replace(region: region, mipmapLevel: 0, withBytes: CFDataGetBytePtr(data), bytesPerRow: image.bytesPerRow)
            return }
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: InkRenderer.sRGB, bitmapInfo: bgra)!
        c.setBlendMode(.copy); c.interpolationQuality = .none
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        texture.replace(region: region, mipmapLevel: 0, withBytes: c.data!, bytesPerRow: w * 4) }
    private func place(_ w: Int, _ h: Int) -> Slot? {
        if w <= Self.side / 2, h <= Self.side / 2 {
            for p in pages.indices where pages[p]?.texture.width == Self.side && pages[p]?.texture.height == Self.side { if let s = shelve(p, w, h) { return s } }
            return page(Self.side, Self.side).flatMap { shelve($0, w, h) } }
        return page(w, h).map { pages[$0]!.top = h; return Slot(page: $0, x: 0, y: 0) } }
    private func shelve(_ p: Int, _ w: Int, _ h: Int) -> Slot? {
        var best = -1
        let tall = (h + 7) & ~7
        for (i, s) in pages[p]!.shelves.enumerated() where s.h >= h && s.h <= tall + tall / 2 && s.x + w <= Self.side && (best < 0 || s.h < pages[p]!.shelves[best].h) { best = i }
        if best < 0 {
            guard pages[p]!.top + tall <= Self.side else { return nil }
            best = pages[p]!.shelves.count
            pages[p]!.shelves.append(Shelf(x: 0, y: pages[p]!.top, h: tall)); pages[p]!.top += tall }
        defer { pages[p]!.shelves[best].x += w }
        return Slot(page: p, x: pages[p]!.shelves[best].x, y: pages[p]!.shelves[best].y) }
    private func page(_ w: Int, _ h: Int) -> Int? {
        guard w <= 16384, h <= 16384 else { return nil }
        while true {
            guard bytes + w * h * 4 > byteLimit || (pages.count == Self.slots && !pages.contains { $0 == nil }) else { break }
            guard let old = pages.indices.filter({ pages[$0] != nil && pages[$0]!.used < epoch }).min(by: { pages[$0]!.used < pages[$1]!.used }) else { return nil }
            drop(old) }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        d.usage = .shaderRead; d.storageMode = .shared
        return device.makeTexture(descriptor: d).map { add(Page(texture: $0)) } }
}

final class InkShapes {
  private typealias Step = InkClipStep
  private enum Operation {
    case fill(Step), clip([Step])
    func hash(into h: inout Hasher, identity: Bool) {
      func step(_ s: Step) {
        if identity { h.combine(ObjectIdentifier(s.path)) }
        else {
          // CGPathApply allocates even with a C callback; use cheap geometry
          // for bucketing and exact CGPath equality to resolve collisions.
          let box = s.path.boundingBox, point = s.path.currentPoint
          h.combine(box.origin.x); h.combine(box.origin.y); h.combine(box.width); h.combine(box.height)
          h.combine(point.x); h.combine(point.y)
        }
        h.combine(s.t); h.combine(s.evenOdd); h.combine(s.antialias); h.combine(s.inverse)
      }
      switch self {
      case .fill(let s): h.combine(0); step(s)
      case .clip(let steps): h.combine(1); h.combine(steps.count); for s in steps { step(s) }
      }
    }
    func equals(_ b: Self, identity: Bool) -> Bool {
      func same(_ a: Step, _ b: Step) -> Bool {
        a.t == b.t && a.evenOdd == b.evenOdd && a.antialias == b.antialias && a.inverse == b.inverse
          && (a.path === b.path || (!identity && a.path == b.path))
      }
      switch (self, b) {
      case (.fill(let a), .fill(let b)): return same(a, b)
      case (.clip(let a), .clip(let b)):
        guard a.count == b.count else { return false }
        for i in a.indices where !same(a[i], b[i]) { return false }
        return true
      default: return false
      }
    }
  }
  private struct Key: Hashable {
    let op: Operation, bounds: CGRect, viewport: CGRect?, digest: Int?
    init(op: Operation, bounds: CGRect, viewport: CGRect? = nil, content: Bool = false) {
      self.op = op; self.bounds = bounds; self.viewport = viewport
      if content {
        var h = Hasher(); op.hash(into: &h, identity: false); digest = h.finalize()
      } else { digest = nil }
    }
    var content: Self { Self(op: op, bounds: bounds, viewport: viewport, content: true) }
    func hash(into h: inout Hasher) {
      if let digest { h.combine(digest) } else { op.hash(into: &h, identity: true) }
      h.combine(bounds.origin.x); h.combine(bounds.origin.y); h.combine(bounds.width); h.combine(bounds.height)
      if let v = viewport { h.combine(v.origin.x); h.combine(v.origin.y); h.combine(v.width); h.combine(v.height) }
    }
    static func == (a: Self, b: Self) -> Bool {
      a.digest == b.digest && a.bounds == b.bounds && a.viewport == b.viewport && a.op.equals(b.op, identity: a.digest == nil)
    }
  }
  private struct Tile {
    var x, y, w, h: Int
    var area: Int { w * h }
  }
  private struct Allocation { var page: Int; var tile: Tile }
  private final class Entry {
    let key: Key, content: Key?
    let coverage: InkCoverage, allocation: Allocation?
    var epoch: UInt64
    // Linked entries are owned by the dictionaries; unlink before removing an entry.
    unowned(unsafe) var newer: Entry?
    var older: Entry?
    init(_ key: Key, _ content: Key?, _ coverage: InkCoverage, _ allocation: Allocation?, _ epoch: UInt64) {
      self.key = key; self.content = content
      self.coverage = coverage; self.allocation = allocation; self.epoch = epoch
    }
  }
  private struct Box { var rect: CGRect; var sign: Int }
  private enum RectResult { case none, single, multiple }
  private let device: MTLDevice
  private let gray = CGColorSpaceCreateDeviceGray()
  private let byteLimit = 16 << 20
  private var free: [[Tile]] = []
  private var used: [Int] = []
  private var entries: [Key: Entry] = [:]
  private var byContent: [Key: Entry] = [:]
  private var newest: Entry?, oldest: Entry?
  private var epoch: UInt64 = 1
  private var outlines: [Box] = []
  private var contour: [CGPoint] = []
  private var scratch: [UInt8] = []
  private var colorScratch: [UInt8] = []
  private(set) var pages: [MTLTexture] = []
  private(set) var atlasExhausted = false
  private(set) var atlasBytes = 0

  init(device: MTLDevice) { self.device = device }

  /// Call after the previous frame's GPU commands finish and before resolving a new frame.
  /// Between calls no tile referenced by the current frame may be overwritten.
  func beginFrame() {
    epoch &+= 1; atlasExhausted = false
    guard epoch % 6 == 0 else { return }
    // What two seconds of frames have not asked for is a pose or a clip that has gone.
    while let e = oldest, e.epoch + InkAtlas.memory < epoch { remove(e) }
    while pages.count > 1, used.last == 0 {
      atlasBytes -= pages[pages.count - 1].width * pages[pages.count - 1].height
      pages.removeLast(); free.removeLast(); used.removeLast()
    }
  }
  func empty() {
    entries = [:]; byContent = [:]; newest = nil; oldest = nil
    pages = []; free = []; used = []; atlasBytes = 0; scratch = []; colorScratch = []
  }
  private func remove(_ e: Entry) {
    if let a = e.allocation { release(a) }
    unlink(e); entries.removeValue(forKey: e.key)
    if let content = e.content { byContent.removeValue(forKey: content) }
  }

  private func unlink(_ e: Entry) {
    if let newer = e.newer { newer.older = e.older } else { newest = e.older }
    if let older = e.older { older.newer = e.newer } else { oldest = e.newer }
  }
  private func push(_ e: Entry) {
    e.newer = nil; e.older = newest; newest?.newer = e; newest = e
    if oldest == nil { oldest = e }
  }
  private func hit(_ e: Entry?) -> InkCoverage? {
    guard let e else { return nil }
    if newest !== e { unlink(e); push(e) }
    e.epoch = epoch
    return e.coverage
  }
  private func store(_ k: Key, _ content: Key?, _ c: InkCoverage, _ a: Allocation? = nil) -> InkCoverage {
    // CPU-only entries need no pin; the returned array owns its storage.
    if entries.count >= 8192 && !evict(maskOnly: false) {
      guard let a else { return c }
      release(a); atlasExhausted = true; return .empty
    }
    let e = Entry(k, content, c, a, epoch)
    entries[k] = e
    if let content { byContent[content] = e }
    push(e)
    return c
  }
  private func evict(maskOnly: Bool) -> Bool {
    var candidate = oldest
    while let e = candidate {
      if e.allocation == nil ? maskOnly : e.epoch == epoch { candidate = e.newer; continue }
      remove(e)
      return true
    }
    return false
  }
  private func release(_ a: Allocation) {
    used[a.page] -= 1
    if used[a.page] == 0 {
      free[a.page].removeAll(keepingCapacity: true)
      free[a.page].append(Tile(x: 0, y: 0, w: pages[a.page].width, h: pages[a.page].height))
      return
    }
    var r = a.tile, i = 0
    while i < free[a.page].count {
      let s = free[a.page][i]
      if r.y == s.y && r.h == s.h && (r.x + r.w == s.x || s.x + s.w == r.x) {
        r.x = min(r.x, s.x); r.w += s.w
      } else if r.x == s.x && r.w == s.w && (r.y + r.h == s.y || s.y + s.h == r.y) {
        r.y = min(r.y, s.y); r.h += s.h
      } else { i += 1; continue }
      free[a.page].swapAt(i, free[a.page].count - 1); free[a.page].removeLast(); i = 0
    }
    free[a.page].append(r)
  }
  private func take(_ w: Int, _ h: Int) -> Allocation? {
    var candidate: (page: Int, index: Int, tile: Tile)?
    for p in free.indices {
      for i in free[p].indices {
        let r = free[p][i]
        if w <= r.w && h <= r.h && (candidate == nil || r.area < candidate!.tile.area) { candidate = (p, i, r) }
      }
    }
    guard let (p, i, r) = candidate else { return nil }
    free[p].swapAt(i, free[p].count - 1); free[p].removeLast()
    if r.w > w { free[p].append(Tile(x: r.x + w, y: r.y, w: r.w - w, h: h)) }
    if r.h > h { free[p].append(Tile(x: r.x, y: r.y + h, w: r.w, h: r.h - h)) }
    used[p] += 1
    return Allocation(page: p, tile: Tile(x: r.x, y: r.y, w: w, h: h))
  }
  private func addPage(_ w: Int, _ h: Int) -> Bool {
    let pw = max(2048, w), ph = max(2048, h)
    guard pw <= 16_384, ph <= 16_384, pw * ph <= byteLimit else { return false }
    // Replace an entirely free page if an unusually wide mask doesn't fit the available pages.
    let replace = atlasBytes + pw * ph > byteLimit ? free.indices.first {
      free[$0].count == 1 && free[$0][0].area == pages[$0].width * pages[$0].height
        && atlasBytes - free[$0][0].area + pw * ph <= byteLimit
    } : nil
    guard atlasBytes + pw * ph <= byteLimit || replace != nil else { return false }
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: pw, height: ph, mipmapped: false)
    d.usage = .shaderRead; d.storageMode = .shared
    guard let texture = device.makeTexture(descriptor: d) else { return false }
    let tile = Tile(x: 0, y: 0, w: pw, h: ph)
    if let p = replace {
      atlasBytes -= free[p][0].area; pages[p] = texture; free[p][0] = tile
    } else { pages.append(texture); free.append([tile]); used.append(0) }
    atlasBytes += tile.area
    return true
  }
  private func allocate(_ w: Int, _ h: Int) -> Allocation? {
    guard w <= 16_384, h <= 16_384, w * h <= byteLimit else { return nil }
    while true {
      if let a = take(w, h) { return a }
      if addPage(w, h) { return take(w, h) }
      guard evict(maskOnly: true) else { return nil }
    }
  }

  private func vec(_ r: CGRect) -> SIMD4<Float> {
    SIMD4(Float(r.minX), Float(r.minY), Float(r.width), Float(r.height))
  }
  private func finite(_ r: CGRect) -> Bool {
    !r.isNull && r.minX.isFinite && r.minY.isFinite && r.maxX.isFinite && r.maxY.isFinite
  }
  private func rectangle(_ r: CGRect) -> InkCoverage { r.isEmpty ? .empty : .rects([vec(r)]) }

  // Detect closed or implicitly closed four-corner subpaths, including after an axis-swapping transform.
  // Do not use approximate axis checks: a sliver can affect Quartz coverage.
  private func readRects(_ path: CGPath, _ t: CGAffineTransform) -> Bool {
    outlines.removeAll(keepingCapacity: true)
    contour.removeAll(keepingCapacity: true)
    var start = CGPoint.zero, valid = true
    func between(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat) -> Bool {
      (a <= b && b <= c) || (c <= b && b <= a)
    }
    func redundant(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> Bool {
      (a.x == b.x && b.x == c.x && between(a.y, b.y, c.y))
        || (a.y == b.y && b.y == c.y && between(a.x, b.x, c.x))
    }
    func finish() {
      defer { contour.removeAll(keepingCapacity: true) }
      if contour.count < 2 { return }
      if contour.last == contour.first { contour.removeLast() }
      var lo = 0, hi = contour.count - 1
      if hi >= 2, redundant(contour[hi], contour[0], contour[1]) { lo = 1 }
      if hi - lo >= 2, redundant(contour[hi - 1], contour[hi], contour[lo]) { hi -= 1 }
      guard hi - lo == 3 else { valid = false; return }
      let a = contour[lo], b = contour[lo + 1], c = contour[lo + 2], d = contour[hi]
      let horizontal = a.y == b.y && b.x == c.x && c.y == d.y && d.x == a.x
      let vertical = a.x == b.x && b.y == c.y && c.x == d.x && d.y == a.y
      let dx = c.x - a.x, dy = c.y - a.y
      guard (horizontal || vertical), dx.isFinite, dy.isFinite, dx != 0, dy != 0 else { valid = false; return }
      outlines.append(Box(rect: CGRect(x: min(a.x, c.x), y: min(a.y, c.y), width: abs(dx), height: abs(dy)),
                          sign: ((dx > 0) == (dy > 0)) == horizontal ? 1 : -1))
    }
    path.applyWithBlock { p in
      guard valid else { return }
      switch p.pointee.type {
      case .moveToPoint:
        finish(); start = p.pointee.points[0].applying(t); contour.append(start)
      case .addLineToPoint:
        let v = p.pointee.points[0].applying(t)
        if v == contour.last { return }
        let n = contour.count
        if n >= 2 && redundant(contour[n - 2], contour[n - 1], v) { contour[n - 1] = v }
        else { contour.append(v) }
        // At most a split start edge and a repeated closing point can be dropped at finish.
        if contour.count > 6 { valid = false }
      case .closeSubpath:
        finish(); contour.append(start)
      default: valid = false
      }
    }
    if valid { finish() }
    return valid
  }

  // Away from the scan converter's fixed-point ties a non-AA rect covers
  // each device cell it intersects. Fractional overlaps with opposing
  // winding or parity must be evaluated before pixels are quantized.
  private func outset(_ r: CGRect) -> CGRect? {
    if r == r.integral { return r }
    guard r.width >= 1.0 / 64, r.height >= 1.0 / 64 else { return nil }
    func stable(_ value: CGFloat) -> Bool {
      let distance = abs(value - value.rounded())
      return distance == 0 || distance >= 1.0 / 128
    }
    guard stable(r.minX), stable(r.minY), stable(r.maxX), stable(r.maxY) else { return nil }
    return r.integral
  }

  private func rectFill(_ bounds: CGRect, evenOdd: Bool) -> InkCoverage? {
    var overlaps = false
    // Complex rectangle arrangements are cheaper in Quartz than repeatedly scanning their y bands.
    guard outlines.count <= 64 else { return nil }
    if outlines.count == 1 {
      return outset(outlines[0].rect).map { rectangle($0.intersection(bounds)) }
    }
    let canOutset = !evenOdd && outlines.allSatisfy { $0.sign == outlines.first?.sign }
    for i in outlines.indices {
      let r = outlines[i].rect
      if r == r.integral { outlines[i].rect = r.intersection(bounds) }
      else if canOutset, let snapped = outset(r) { outlines[i].rect = snapped.intersection(bounds) }
      else { return nil }
      if outlines[i].rect.isEmpty { continue }
      for j in 0..<i where !outlines[i].rect.intersection(outlines[j].rect).isEmpty { overlaps = true; break }
    }
    if !overlaps {
      let rects = outlines.compactMap { $0.rect.isEmpty ? nil : vec($0.rect) }
      return rects.isEmpty ? .empty : .rects(rects)
    }
    let boxes = outlines.filter { !$0.rect.isEmpty }
    let ys = Set(boxes.flatMap { [$0.rect.minY, $0.rect.maxY] }).sorted()
    var edges: [(x: CGFloat, delta: Int)] = []
    edges.reserveCapacity(boxes.count * 2)
    var rects: [SIMD4<Float>] = []
    for i in 1..<ys.count {
      let y = ys[i - 1]
      edges.removeAll(keepingCapacity: true)
      for b in boxes where b.rect.minY <= y && y < b.rect.maxY {
        edges.append((b.rect.minX, b.sign)); edges.append((b.rect.maxX, -b.sign))
      }
      edges.sort { $0.x < $1.x }
      var wind = 0, x0: CGFloat = 0, j = 0
      while j < edges.count {
        let x = edges[j].x, wasInside = evenOdd ? wind % 2 != 0 : wind != 0
        repeat { wind += edges[j].delta; j += 1 } while j < edges.count && edges[j].x == x
        let inside = evenOdd ? wind % 2 != 0 : wind != 0
        if !wasInside && inside { x0 = x }
        if wasInside && !inside { rects.append(vec(CGRect(x: x0, y: y, width: x - x0, height: ys[i] - y))) }
      }
    }
    return rects.isEmpty ? .empty : .rects(rects)
  }

  /// Paths, including all paths in a clip chain, are immutable after submission.
  func resolve(_ path: CGPath, _ t: CGAffineTransform, evenOdd: Bool, antialias: Bool, bounds: CGRect) -> InkCoverage {
    guard finite(bounds), !bounds.isEmpty else { return .empty }
    let bounds = bounds.integral
    let k = Key(op: .fill(.init(path: path, t: t, evenOdd: evenOdd, antialias: antialias, inverse: false)), bounds: bounds)
    if let c = hit(entries[k]) { return c }
    let local = path.boundingBox, box = local.applying(t)
    guard finite(box) else { return store(k, nil, .empty) }
    let area = box.insetBy(dx: -2, dy: -2).integral.intersection(bounds)
    if area.isEmpty { return store(k, nil, .empty) }
    // For paths spanning beyond the viewport in both dimensions, a general
    // scan already covers the whole tile; don't walk every element looking
    // for a rect list or compare full geometry on a same-bounds key collision.
    let large = box.width > bounds.width && box.height > bounds.height
    let content = large ? nil : k.content
    if let content, let c = hit(byContent[content]) { return c }
    var single = CGRect.zero
    if !large, !antialias, (t.b == 0 && t.c == 0 || t.a == 0 && t.d == 0), path.isRect(&single),
       let r = outset(single.applying(t)), !r.isEmpty {
      return store(k, content, rectangle(r.intersection(bounds)))
    }
    let rects = !large && !antialias && readRects(path, t)
    if rects, let c = rectFill(bounds, evenOdd: evenOdd) { return store(k, content, c) }
    return raster(k, content, area, rectResult: rects ? .multiple : .none, bgra: large) { c in
      c.concatenate(t)
      c.setShouldAntialias(antialias)
      c.addPath(path)
      c.fillPath(using: evenOdd ? .evenOdd : .winding)
    }
  }

  /// `bounds` limits the returned coverage; `viewport` preserves the original
  /// Quartz device coordinates and initial clip when only a tile is needed.
  func clip(_ chain: [InkClipStep], bounds: CGRect, viewport: CGRect? = nil) -> InkCoverage? {
    if chain.isEmpty { return nil }
    guard finite(bounds), !bounds.isEmpty else { return .empty }
    let viewport = viewport?.integral ?? bounds.integral
    guard finite(viewport), !viewport.isEmpty else { return .empty }
    let bounds = bounds.integral.intersection(viewport)
    guard !bounds.isEmpty else { return .empty }
    let k = Key(op: .clip(chain), bounds: bounds, viewport: viewport == bounds ? nil : viewport)
    if let c = hit(entries[k]) { return c }
    let content = k.content
    if let c = hit(byContent[content]) { return c }
    var area = bounds, scissor = bounds, simple = true
    for s in chain {
      // Quartz's clip with no current path leaves the clip unchanged.
      if s.path.isEmpty { continue }
      if !s.inverse {
        let box = s.path.boundingBoxOfPath.applying(s.t)
        if finite(box) { area = area.intersection(box.insetBy(dx: -2, dy: -2).integral) }
      }
      if simple {
        if !s.inverse, readRects(s.path, s.t), outlines.count == 1, outlines[0].rect == outlines[0].rect.integral {
          scissor = scissor.intersection(outlines[0].rect)
        } else { simple = false }
      }
    }
    if simple { return store(k, content, rectangle(scissor)) }
    // Install the whole chain in Quartz. Multiplying independent R8 masks rounds differently,
    // and the app defines inverse winding via the normalized path, not an XOR with every contour.
    return raster(k, content, area, rectResult: .single) { c in
      for s in chain { s.install(c) }
      c.setShouldAntialias(false)
      c.fill(area.insetBy(dx: -1, dy: -1))
    }
  }

  private func raster(_ k: Key, _ content: Key?, _ area: CGRect, rectResult: RectResult, bgra: Bool = false, _ paint: (CGContext) -> Void) -> InkCoverage {
    if area.isEmpty { return store(k, content, .empty) }
    let bounds = k.viewport ?? k.bounds
    guard area.width <= 16_382, area.height <= 16_382, bounds.width <= 16_384, bounds.height <= 16_384 else {
      atlasExhausted = true; return .empty
    }
    let w = Int(area.width), h = Int(area.height), bw = Int(bounds.width), bh = Int(bounds.height)
    guard (w + 2) * (h + 2) <= byteLimit else { atlasExhausted = true; return .empty }
    // Quartz's scan conversion can change when the CTM or device clip is
    // rebased onto a tile (including a one-pixel non-AA change in real scenes).
    // Use the original viewport, but clear and upload only the mask tile.
    let row = (bw + 2 + 15) & ~15, count = row * (bh + 2)
    let gutter = Int(area.minY - bounds.minY) * row + Int(area.minX - bounds.minX)
    let tile = gutter + row + 1
    if scratch.count < count { scratch = [UInt8](repeating: 0, count: count) }
    func draw(_ base: UnsafeMutableRawPointer, _ stride: Int, _ space: CGColorSpace, _ info: UInt32) -> Bool {
      guard let c = CGContext(data: base, width: bw, height: bh, bitsPerComponent: 8, bytesPerRow: stride,
                              space: space, bitmapInfo: info) else { return false }
      c.translateBy(x: -bounds.minX, y: bounds.maxY); c.scaleBy(x: 1, y: -1)
      c.setFillColor(gray: 1, alpha: 1)
      paint(c)
      return true
    }
    let ok: Bool
    if bgra && ((bw * 4 + 15) & ~15) * bh <= byteLimit {
      // Quartz has a faster scan converter on its native BGRA surface for
      // large, complex paths. The compositor still only needs its alpha.
      let colorRow = (bw * 4 + 15) & ~15
      if colorScratch.count < colorRow * bh { colorScratch = [UInt8](repeating: 0, count: colorRow * bh) }
      let at = Int(area.minY - bounds.minY) * colorRow + Int(area.minX - bounds.minX) * 4
      ok = colorScratch.withUnsafeMutableBytes { bytes in
        let p = bytes.baseAddress!
        for y in 0..<h { memset(p + at + y * colorRow, 0, w * 4) }
        guard draw(p, colorRow, InkRenderer.sRGB, InkRenderer.format) else { return false }
        scratch.withUnsafeMutableBufferPointer { dst in
          let src = (p + at + 3).assumingMemoryBound(to: UInt8.self)
          for y in 0..<h {
            let a = src + y * colorRow, b = dst.baseAddress! + tile + y * row
            for x in 0..<w { b[x] = a[x * 4] }
          }
        }
        return true
      }
    } else {
      ok = scratch.withUnsafeMutableBytes { bytes in
        let p = bytes.baseAddress!
        for y in 0..<h { memset(p + tile + y * row, 0, w) }
        return draw(p + row + 1, row, gray, CGImageAlphaInfo.none.rawValue)
      }
    }
    guard ok else { atlasExhausted = true; return .empty }
    switch rectResult {
    case .none: break
    case .single: if let c = extractRect(area, row, tile) { return store(k, content, c) }
    case .multiple: return store(k, content, extractRects(area, row, tile))
    }
    guard let a = allocate(w + 2, h + 2) else { atlasExhausted = true; return .empty }
    let p = pages[a.page], r = a.tile
    scratch.withUnsafeMutableBytes { bytes in
      let src = bytes.baseAddress! + gutter
      memset(src, 0, w + 2); memset(src + (h + 1) * row, 0, w + 2)
      for y in 1...h { src.storeBytes(of: UInt8(0), toByteOffset: y * row, as: UInt8.self)
        src.storeBytes(of: UInt8(0), toByteOffset: y * row + w + 1, as: UInt8.self) }
      p.replace(region: MTLRegionMake2D(r.x, r.y, r.w, r.h), mipmapLevel: 0, withBytes: src, bytesPerRow: row)
    }
    let uv = SIMD4(Float(r.x + 1) / Float(p.width), Float(r.y + 1) / Float(p.height), Float(w) / Float(p.width), Float(h) / Float(p.height))
    return store(k, content, .mask(page: a.page, uv: uv, rect: vec(area)), a)
  }

  // Fractional non-AA edges are Quartz's scan conversion, not a pixel-centre
  // test. Run length encode its binary result, coalescing identical scanlines.
  private func extractRects(_ area: CGRect, _ row: Int, _ tile: Int) -> InkCoverage {
    let w = Int(area.width), h = Int(area.height)
    var previous: [Range<Int>] = [], current: [Range<Int>] = []
    var rects: [SIMD4<Float>] = [], y0 = 0
    for y in 0...h {
      if y < h {
        let start = tile + y * row
        var x = 0
        while x < w {
          if scratch[start + x] == 0 { x += 1; continue }
          let lo = x
          repeat { x += 1 } while x < w && scratch[start + x] != 0
          current.append(lo..<x)
        }
      }
      if current != previous {
        for s in previous {
          rects.append(SIMD4(Float(area.minX) + Float(s.lowerBound), Float(area.minY) + Float(y0),
                             Float(s.count), Float(y - y0)))
        }
        swap(&current, &previous); y0 = y
      }
      current.removeAll(keepingCapacity: true)
    }
    return rects.isEmpty ? .empty : .rects(rects)
  }

  private func extractRect(_ area: CGRect, _ row: Int, _ tile: Int) -> InkCoverage? {
    let w = Int(area.width), h = Int(area.height)
    var x0 = -1, x1 = 0, y0 = -1, y1 = 0
    for y in 0..<h {
      let offset = tile + y * row
      var lo = -1, hi = 0
      for x in 0..<w {
        let v = scratch[offset + x]
        if v == 0 { continue }
        guard v == 255 else { return nil }
        if lo == -1 { lo = x } else if x != hi { return nil }
        hi = x + 1
      }
      if lo == -1 { continue }
      if y0 == -1 { x0 = lo; x1 = hi; y0 = y }
      else if lo != x0 || hi != x1 || y != y1 { return nil }
      y1 = y + 1
    }
    if y0 == -1 { return InkCoverage.empty }
    return rectangle(CGRect(x: area.minX + CGFloat(x0), y: area.minY + CGFloat(y0), width: CGFloat(x1 - x0), height: CGFloat(y1 - y0)))
  }
}
