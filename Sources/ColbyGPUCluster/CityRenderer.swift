import AppKit
import CoreGraphics
import CoreText
import VoxelEngine
import SwiftUI
import simd
private typealias Anchor3D = CityWorldAnchor
private typealias WorldBox = CityWorldBox
private typealias Entity = CitySceneEntity
private typealias Props = CityVoxelProps
private typealias Units = CityScale
private typealias Buildings = CityVoxelBuildings
private typealias Grid = CityPixelGrid
private typealias Fantasy = CityVoxelFantasy
private typealias Eldritch = CityVoxelEldritch
private typealias FX = CityFantasyFX
private typealias Meadow = CityVoxelGolemMeadow
private typealias Director = CityWorldDirector
private typealias Weather = CityWeatherFX
private typealias Aerial = CityVoxelAerial
private typealias Paint = CalmCityStyle
private typealias Iso = IsoProjection
private typealias Simulation = CityWorldSimulation
private typealias Fixture = Units.Prop
private typealias CanvasInk = CityInk
private typealias Stack = CityVoxelStack
private typealias Day = CityPalette.Sample
private typealias Light = CityLighting.Sample
private typealias DrawQueue = CityLiveQueue
private typealias HitSink = CitySceneHitSink
private typealias Dragon = CityDragonScene
private typealias Titan = CityVoxelTitan
private typealias Civic = CityVoxelCivic
private typealias Bridge = CityBridge
private typealias Water = CityWaterline
private typealias Signal = CityTelemetryDirectives
private typealias TreeModel = CityVoxelTree
private typealias Policy = CityRenderPolicies
private typealias Gulls = CityBirdModels
private typealias Frame = CityVoxelFrame
private func world(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat) -> SIMD3<Float> { SIMD3(Float(x), Float(y), Float(z)) }
private func bearing(_ heading: CGFloat) -> Int { Stack.angleStep(heading: heading) }

private func inkRGB(_ r: Double, _ g: Double, _ b: Double) -> RGB { RGB(r: r, g: g, b: b) }
private func xy(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
private func region(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect { CGRect(x: x, y: y, width: width, height: height) }
private func tint(_ r: Double, _ g: Double, _ b: Double) -> Color { Color(red: r, green: g, blue: b) }
private extension CGPoint {
  func shifted(_ dx: CGFloat, _ dy: CGFloat) -> CGPoint { xy(x + dx, y + dy) }
  func centered(_ w: CGFloat, _ h: CGFloat) -> CGRect { region(x - w / 2, y - h / 2, w, h) }
  func along(_ end: CGPoint, _ t: CGFloat) -> CGPoint { shifted((end.x - x) * t, (end.y - y) * t) } }
private extension CGRect { func padded(_ x: CGFloat, _ y: CGFloat) -> Self { insetBy(dx: -x, dy: -y) }
  func expanded(_ size: CGSize, by extra: CGFloat = 0) -> Self { padded(size.width + extra, size.height + extra) } }
private extension Path { static func bars(_ bars: [(CGFloat, CGFloat, CGFloat, CGFloat)]) -> Self { Path { p in for (x, y, w, h) in bars { p.addRect(region(x, y, w, h)) } } }
  static func line(_ a: CGPoint, _ b: CGPoint) -> Self { Path { $0.cityLine(a, b) } } }
private extension CityPlot {
  func footprint(of b: BuildingSpec) -> CGRect { region(x + b.ox, y + b.oy, b.bw, b.bd) }
  var middle: CGPoint { xy(x + w / 2, y + d / 2) }
}
import CoreVideo
import Metal

// A pool keeps the uploadable backing alive until both our callback and
// WindowServer release it. Never overwrite a frame a layer is still reading.
final class CityLayerImage: @unchecked Sendable {
  final class Pool {
    private var size = CGSize.zero, pool: CVPixelBufferPool?
    func acquire(_ width: Int, _ height: Int) -> CVPixelBuffer? {
      let desired = CGSize(width: width, height: height)
      if pool == nil || size != desired {
        size = desired
        let settings: [String: Any] = [
          kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
          kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
          kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
          kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]
        guard CVPixelBufferPoolCreate(nil, nil, settings as CFDictionary, &pool) == kCVReturnSuccess else { return nil }
      }
      guard let pool else { return nil }
      var buffer: CVPixelBuffer?
      guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess else { return nil }
      return buffer
    }
  }
  private let buffer: CVPixelBuffer
  let contents: IOSurface
  /// Unpainted. A recycled buffer still holds an old picture, so whoever asks must fill every pixel.
  init?(width: Int, height: Int, pool: Pool) {
    guard width > 0, height > 0, let buffer = pool.acquire(width, height),
          let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue() else { return nil }
    self.buffer = buffer
    self.contents = surface
  }
  /// The same pixels as a render target. No copy.
  func texture(_ device: MTLDevice) -> MTLTexture? {
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer), mipmapped: false)
    d.usage = [.renderTarget, .shaderRead]; d.storageMode = .shared
    return device.makeTexture(descriptor: d, iosurface: contents, plane: 0)
  }
  convenience init?(size: CGSize, scale: CGFloat, pool: Pool, paint: (CGContext) -> Void) {
    let w = Int(ceil(size.width * scale)), h = Int(ceil(size.height * scale))
    self.init(width: w, height: h, pool: pool)
    guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { return nil }
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    guard let base = CVPixelBufferGetBaseAddress(buffer),
          let raw = CGContext(data: base, width: w, height: h, bitsPerComponent: 8,
              bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
              bitmapInfo: Self.format) else { return nil }
    raw.clear(CGRect(x: 0, y: 0, width: w, height: h))
    paint(raw)
    raw.flush()
  }
}

extension CityLayerImage {
  static let format = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
  // Ground scrolling can read last frame's immutable texels directly. Map them
  // only for the provider's read, without keeping a second 4K bitmap alive.
  func snapshot() -> CGImage? {
    let bytes = CVPixelBufferGetBytesPerRow(buffer), height = CVPixelBufferGetHeight(buffer)
    var hooks = CGDataProviderDirectCallbacks(version: 0, getBytePointer: { info in
      let frame = Unmanaged<CityLayerImage>.fromOpaque(info!).takeUnretainedValue()
      guard CVPixelBufferLockBaseAddress(frame.buffer, .readOnly) == kCVReturnSuccess else { return nil }
      return UnsafeRawPointer(CVPixelBufferGetBaseAddress(frame.buffer))
    }, releaseBytePointer: { info, _ in
      let frame = Unmanaged<CityLayerImage>.fromOpaque(info!).takeUnretainedValue()
      CVPixelBufferUnlockBaseAddress(frame.buffer, .readOnly)
    }, getBytesAtPosition: nil, releaseInfo: { Unmanaged<CityLayerImage>.fromOpaque($0!).release() })
    let owner = Unmanaged.passRetained(self)
    guard let provider = CGDataProvider(directInfo: owner.toOpaque(), size: off_t(bytes * height), callbacks: &hooks) else {
      owner.release()
      return nil
    }
    return CGImage(width: CVPixelBufferGetWidth(buffer), height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                   bytesPerRow: bytes, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: Self.format),
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
  }
}

// The native compositor and the synchronous capture harness each own their
// own renderer. The worker is a persistent thread, not a pool of GCD jobs:
// geometry, scratch buffers and the current draw state never cross lanes.
final class CityRasterLocal<Value>: Sendable {
  private final class Box { var value: Value; init(_ value: Value) { self.value = value } }
  private let key: pthread_key_t, make: @Sendable () -> Value
  init(_ make: @escaping @Sendable () -> Value) {
    self.make = make
    var slot = pthread_key_t()
    let created = pthread_key_create(&slot, { raw in
      Unmanaged<AnyObject>.fromOpaque(raw).release()
    })
    precondition(created == 0)
    key = slot
  }
  private var box: Box {
    if let raw = pthread_getspecific(key) { return Unmanaged<Box>.fromOpaque(raw).takeUnretainedValue() }
    let result = Box(make())
    let installed = pthread_setspecific(key, Unmanaged.passRetained(result).toOpaque())
    precondition(installed == 0)
    return result
  }
  var value: Value {
    get { box.value }
    _modify { yield &box.value }
  }
}

// Value-semantic paint state over one immediate-mode Quartz bitmap. Sibling
// sprites share clips without rasterizing or replaying a SwiftUI display list.
// The sorter remains the sole painter. Capture a moving item's actual paint
// (including its clips, light and pose), not a second approximation of its rig.
// All moving items in a keyframe share a single, pooled texture. The WindowServer
// interpolates their subrectangles between publications without another raster.
struct CityMotionSheet: Sendable {
  struct Slice: Sendable {
    let id: String, rect: CGRect, uv: CGRect, anchor: CGPoint, previous: CGPoint
  }
  let image: CityLayerImage, slices: [Slice]
}

final class CityMotionPacker {
  private struct Tile {
    let slice: CityMotionSheet.Slice, x: Int, y: Int, w: Int, h: Int, offset: Int
  }
  private let pool = CityLayerImage.Pool()
  private var prior: [String: CGPoint] = [:], current: [String: CGPoint] = [:]
  private var patches: [Tile] = [], under: [UInt32] = []
  private var sheet: CGContext?, left = 0, top = 0, nextRow = 0
  private static let side = 1024
  private var port = CGRect.zero, scale: CGFloat = 1
  private(set) var result: CityMotionSheet?
  func capture(_ ink: inout CityInk, viewport: CGRect, enabled: Bool, draw: (inout CityInk) -> Void) {
    result = nil
    guard enabled else { prior.removeAll(keepingCapacity: true); draw(&ink); return }
    scale = ink.displayScale
    port = viewport.insetBy(dx: -viewport.width * 0.18, dy: -viewport.height * 0.18)
    left = 0; top = 0; nextRow = 0
    patches.removeAll(keepingCapacity: true); under.removeAll(keepingCapacity: true)
    current.removeAll(keepingCapacity: true)
    let image = CityLayerImage(size: CGSize(width: Self.side, height: Self.side), scale: 1, pool: pool) { bitmap in
      sheet = bitmap
      bitmap.interpolationQuality = .none
      bitmap.translateBy(x: 0, y: CGFloat(Self.side)); bitmap.scaleBy(x: scale, y: -scale)
      ink.motion = self
      draw(&ink)
      ink.motion = nil
      sheet = nil
    }
    if image == nil { draw(&ink) }
    if let image, !patches.isEmpty { result = .init(image: image, slices: patches.map(\.slice)) }
    swap(&current, &prior)
  }
  func paint(_ entity: CitySceneEntity, ink: CityInk, _ draw: (inout CityInk) -> Void) -> Bool {
    let id = entity.id
    guard !id.isEmpty, entity.anchor != .init(x: 0, y: 0, z: 0), let sheet else { return false }
    let anchor = entity.anchor.cityProjected
    guard current.updateValue(anchor, forKey: id) == nil, let prev = prior[id], anchor != prev else { return false }
    let world = ink.transform, delta = hypot(anchor.x - prev.x, anchor.y - prev.y)
    // Do not interpolate respawns across the map, or spend atlas space on
    // offscreen prefetch. Overflow retains the exact normal depth draw.
    guard delta <= 100, delta * abs(world.a) * scale > 0.02 else { return false }
    let margin: CGFloat = id.hasPrefix("agent-") ? 7 : 13
    let raw = ink.bitmap, device = CGAffineTransform(scaleX: scale, y: scale)
    let extent = entity.projectedVisualBounds.union(entity.depthBounds).insetBy(dx: -margin, dy: -margin).applying(world)
    guard port.intersects(extent) else { return false }
    let dst = extent.applying(device).integral.intersection(CGRect(x: 0, y: 0, width: raw.width, height: raw.height))
    guard !dst.isEmpty, patches.count < 192 else { return false }
    let w = Int(dst.width), h = Int(dst.height), side = Self.side
    guard w <= side, h <= side else { return false }
    let x = left + w > side ? 0 : left, y = x == 0 ? nextRow : top
    guard y + h <= side else { return false }
    left = x + w; top = y; nextRow = max(nextRow, y + h)
    let tile = CGRect(x: x, y: y, width: w, height: h), rect = dst.applying(device.inverted())
    let uv = tile.applying(.init(scaleX: 1 / CGFloat(side), y: 1 / CGFloat(side)))
    let slice = CityMotionSheet.Slice(id: id, rect: rect, uv: uv, anchor: anchor, previous: prev)
    let offset = under.count, stride = raw.bytesPerRow / 4
    let origin = raw.data!.assumingMemoryBound(to: UInt32.self) + Int(dst.minY) * stride + Int(dst.minX)
    for row in 0..<h { under.append(contentsOf: UnsafeBufferPointer(start: origin + row * stride, count: w)) }
    patches.append(.init(slice: slice, x: x, y: y, w: w, h: h, offset: offset))
    sheet.saveGState()
    sheet.clip(to: tile.applying(device.inverted()))
    sheet.translateBy(x: (tile.minX - dst.minX) / scale, y: (tile.minY - dst.minY) / scale)
    ink.redirect(sheet, draw)
    sheet.restoreGState()
    return true
  }
  // Static paint added later in the same depth pass must stay in front (a
  // roof, foliage, label, etc). Compare only each occupied stamp, never the
  // viewport. This runs before fog, weather and translucent postprocessing.
  func maskForeground(_ raw: CGContext) {
    guard let sheet, !patches.isEmpty else { return }
    let stride = raw.bytesPerRow / 4, pitch = sheet.bytesPerRow / 4
    let base = raw.data!.assumingMemoryBound(to: UInt32.self), dst = sheet.data!.assumingMemoryBound(to: UInt32.self)
    for tile in patches {
      let frame = tile.slice.rect
      let x = Int((frame.minX * scale).rounded()), y = Int((frame.minY * scale).rounded())
      for row in 0..<tile.h {
        let back = base + (row + y) * stride + x, front = dst + (row + tile.y) * pitch + tile.x
        let start = tile.offset + row * tile.w
        for i in 0..<tile.w where front[i] != 0 && back[i] != under[start + i] {
          front[i] = 0
        }
      }
    }
  }
}

struct CityInk {
  fileprivate var motion: CityMotionPacker?
  /// The engine's canvas, when it draws this ink. Every operation is then handed on, and nothing below touches Quartz.
  private var canvas: InkCanvas? { surface.canvas }
  fileprivate var bitmap: CGContext { surface.raw }
  fileprivate func redirect(_ target: CGContext, _ draw: (inout Self) -> Void) {
    var tile = Self(surface: Surface(target), displayScale: displayScale, transform: transform, opacity: opacity, blendMode: blendMode)
    tile.mask = mask
    draw(&tile)
    tile.surface.apply(nil)
  }
  func paintEntity(_ entity: CitySceneEntity, _ paint: (inout Self) -> Void) -> Bool {
    motion?.paint(entity, ink: self, paint) == true
  }
  func sealMotion() { motion?.maskForeground(surface.raw) }
  private final class Clip {
    let parent: Clip?, link: InkClip
    init(_ parent: Clip?, _ shape: CGPath, _ transform: CGAffineTransform, _ style: FillStyle, _ inverse: Bool) {
      self.parent = parent
      link = InkClip(parent?.link, InkClipStep(path: shape, t: transform, evenOdd: style.isEOFilled, antialias: style.isAntialiased, inverse: inverse))
    }
    func matches(_ other: Clip?) -> Bool {
      guard let other else { return false }
      if self === other { return true }
      let a = link.step, b = other.link.step
      return a.inverse == b.inverse && a.evenOdd == b.evenOdd && a.antialias == b.antialias && a.t == b.t
        && (a.path === b.path || a.path == b.path)
        && (parent == nil ? other.parent == nil : parent!.matches(other.parent))
    }
    func install(_ raw: CGContext) {
      parent?.install(raw)
      raw.saveGState()
      link.step.install(raw)
    }
  }
  private final class Surface {
    let raw: CGContext!, canvas: InkCanvas?
    private var current: Clip?
    init(_ raw: CGContext) { self.raw = raw; canvas = nil }
    init(_ canvas: InkCanvas) { raw = nil; self.canvas = canvas }
    func apply(_ target: Clip?) {
      if target == nil && current == nil { return }
      if let target, target.matches(current) { return }
      while let active = current { raw.restoreGState(); current = active.parent }
      target?.install(raw)
      current = target
    }
  }
  enum Shading {
    case color(Color)
    case tiledImage(CGImage, origin: CGPoint, scale: CGFloat)
    case linearGradient(Gradient, startPoint: CGPoint, endPoint: CGPoint)
  }
  struct Options: OptionSet { let rawValue: Int; static let inverse = Self(rawValue: 1) }
  private static let displayRGB = CGColorSpace(name: CGColorSpace.sRGB)!
  private let surface: Surface
  private var mask: Clip?
  let displayScale: CGFloat
  var transform = CGAffineTransform.identity, opacity: Double = 1, blendMode = CGBlendMode.normal
  static func image(size: CGSize, scale: CGFloat, display: CGFloat? = nil, _ paint: (inout Self) -> Void) -> CGImage? {
    guard size.width > 0, size.height > 0, scale > 0,
          let raw = CGContext(data: nil, width: Int(ceil(size.width * scale)), height: Int(ceil(size.height * scale)),
              bitsPerComponent: 8, bytesPerRow: 0, space: displayRGB,
              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
    paintBitmap(raw, scale: scale, display: display, paint)
    return raw.makeImage()
  }
  static func layer(size: CGSize, scale: CGFloat, pool: CityLayerImage.Pool, _ paint: (inout Self) -> Void) -> CityLayerImage? {
    CityLayerImage(size: size, scale: scale, pool: pool) { paintBitmap($0, scale: scale, display: scale, paint) }
  }
  /// Paint into an engine layer instead of a bitmap.
  static func engine(_ canvas: InkCanvas, display: CGFloat, _ paint: (inout Self) -> Void) {
    var ink = Self(surface: Surface(canvas), displayScale: display)
    paint(&ink)
  }
  private var pen: InkPen { .init(t: transform, opacity: opacity, blend: blendMode, clip: mask?.link) }
  private static func paintBitmap(_ raw: CGContext, scale: CGFloat, display: CGFloat?, _ paint: (inout Self) -> Void) {
    raw.interpolationQuality = .none
    raw.translateBy(x: 0, y: CGFloat(raw.height))
    raw.scaleBy(x: scale, y: -scale)
    var ink = Self(surface: Surface(raw), displayScale: display ?? scale)
    paint(&ink)
    ink.surface.apply(nil)
  }
  mutating func scaleBy(x: CGFloat, y: CGFloat) { transform = transform.scaledBy(x: x, y: y) }
  mutating func translateBy(x: CGFloat, y: CGFloat) { transform = transform.translatedBy(x: x, y: y) }
  mutating func rotate(by angle: Angle) { transform = transform.rotated(by: angle.radians) }
  mutating func concatenate(_ matrix: CGAffineTransform) { transform = matrix.concatenating(transform) }
  mutating func clip(to path: Path, style: FillStyle = .init(), options: Options = []) {
    mask = Clip(mask, path.cgPath, transform, style, options.contains(.inverse))
  }
  mutating func clip(to shape: CGPath, style: FillStyle = .init(), options: Options = []) {
    mask = Clip(mask, shape, transform, style, options.contains(.inverse))
  }
  private func render(_ draw: (CGContext) -> Void) {
    guard opacity > 0 else { return }
    surface.apply(mask)
    let raw = surface.raw!
    raw.saveGState()
    raw.concatenate(transform)
    if opacity != 1 { raw.setAlpha(opacity) }
    if blendMode != .normal { raw.setBlendMode(blendMode) }
    draw(raw)
    raw.restoreGState()
  }
  func drawLayer(_ paint: (inout Self) -> Void) {
    if let canvas {
      canvas.beginLayer()
      var nested = self
      paint(&nested)
      return canvas.endLayer()
    }
    surface.apply(nil)
    surface.raw.beginTransparencyLayer(auxiliaryInfo: nil)
    var nested = self
    paint(&nested)
    surface.apply(nil)
    surface.raw.endTransparencyLayer()
  }
  func fill(_ path: Path, with ink: Shading, style: FillStyle = .init()) {
    guard !path.isEmpty else { return }
    if let canvas {
      let shape = path.cgPath, eo = style.isEOFilled, aa = style.isAntialiased
      switch ink {
      case .color(let color): canvas.fill(shape, pen, evenOdd: eo, antialias: aa, color: CGContext.Pigment.rgba(color))
      case let .tiledImage(image, origin, scale): canvas.tiled(shape, pen, evenOdd: eo, antialias: aa, image: image, origin: origin, tileScale: scale)
      case let .linearGradient(gradient, start, end):
        canvas.gradient(shape, pen, evenOdd: eo, antialias: aa, from: start, to: end, stops: gradient.stops.map { (CGContext.Pigment.rgba($0.color), $0.location) })
      }
      return
    }
    render { raw in
      raw.setShouldAntialias(style.isAntialiased)
      raw.addPath(path.cgPath)
      let rule: CGPathFillRule = style.isEOFilled ? .evenOdd : .winding
      switch ink {
      case .color(let color):
        raw.setFillColor(CGContext.Pigment.color(color).value)
        raw.fillPath(using: rule)
      case let .tiledImage(image, origin, scale):
        raw.clip(using: rule)
        raw.translateBy(x: origin.x, y: origin.y)
        raw.scaleBy(x: scale, y: -scale)
        raw.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), byTiling: true)
      case let .linearGradient(gradient, start, end):
        raw.clip(using: rule)
        let colors = gradient.stops.map { CGContext.Pigment.color($0.color).value }
        if let ramp = CGGradient(colorsSpace: CityRGBABitmap.deviceRGB, colors: colors as CFArray, locations: gradient.stops.map(\.location)) {
          raw.drawLinearGradient(ramp, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
      }
    }
  }
  func draw(_ image: CGImage, in rect: CGRect, interpolation: CGInterpolationQuality = .none) {
    if let canvas { return canvas.image(image, in: rect, pen, quality: interpolation) }
    render { raw in
      if interpolation != .none { raw.interpolationQuality = interpolation }
      raw.translateBy(x: rect.minX, y: rect.maxY)
      raw.scaleBy(x: 1, y: -1)
      raw.draw(image, in: CGRect(origin: .zero, size: rect.size))
    }
  }
  private struct ResampleKey: Hashable { let source: UInt64, across, up: SIMD2<Float>, x, y: UInt8, filtered: Bool }
  // A nil entry is a pose seen once. Something still comes back on the same pixels and earns a copy;
  // something moving lands on a new subpixel phase each frame and is never worth baking.
  private static let _resampled = CityRasterLocal<CityVoxelCache.CostCache<ResampleKey, CGImage?>> { .init(byteLimit: 48 << 20, countLimit: 16_384) }
  /// Same pixels as `draw(_:in:interpolation:)`, but an image that holds still is resampled only once.
  func draw(_ image: CGImage, source: UInt64, in rect: CGRect, interpolation: CGInterpolationQuality) {
    guard opacity > 0 else { return }
    if let canvas { return canvas.image(image, source: source, in: rect, pen, quality: interpolation) }
    surface.apply(mask)
    // The image's bottom-left corner and its two edges in device pixels. Tilted decks are sheared, so keep both components.
    let raw = surface.raw!, device = transform.concatenating(raw.ctm), foot = CGPoint(x: rect.minX, y: rect.maxY).applying(device)
    let across = CGVector(dx: device.a * rect.width, dy: device.b * rect.width), up = CGVector(dx: -device.c * rect.height, dy: -device.d * rect.height)
    // Specks and sheets larger than a panel gain nothing from a second copy.
    let area = (abs(across.dx) + abs(up.dx)) * (abs(across.dy) + abs(up.dy))
    guard area > 256, area < 1_048_576 else { return draw(image, in: rect, interpolation: interpolation) }
    func snap(_ v: CGFloat) -> (pixel: CGFloat, phase: CGFloat) { let q = (v * 256).rounded() / 256, p = q.rounded(.down); return (p, q - p) }
    let x = snap(foot.x), y = snap(foot.y)
    let left = (x.phase + min(0, across.dx) + min(0, up.dx)).rounded(.down) - 1, bottom = (y.phase + min(0, across.dy) + min(0, up.dy)).rounded(.down) - 1
    let key = ResampleKey(source: source, across: SIMD2(Float(across.dx), Float(across.dy)), up: SIMD2(Float(up.dx), Float(up.dy)),
                          x: UInt8(x.phase * 256), y: UInt8(y.phase * 256), filtered: interpolation != .none)
    func resample(into target: CGContext, _ x: CGFloat, _ y: CGFloat) {
      target.interpolationQuality = interpolation
      target.concatenate(CGAffineTransform(a: device.a, b: device.b, c: -device.c, d: -device.d, tx: x, ty: y))
      target.draw(image, in: CGRect(origin: .zero, size: rect.size))
    }
    // Snap the first draw exactly like the copy that replaces it, or a still pose would shift when its copy arrives.
    func direct() {
      raw.saveGState()
      raw.concatenate(raw.ctm.inverted())
      if opacity != 1 { raw.setAlpha(opacity) }
      if blendMode != .normal { raw.setBlendMode(blendMode) }
      resample(into: raw, x.pixel + x.phase, y.pixel + y.phase)
      raw.restoreGState()
    }
    guard let seen = Self._resampled.value.value(for: key) else {
      Self._resampled.value.insert(nil, for: key, cost: MemoryLayout<ResampleKey>.stride)
      return direct() }
    let copy: CGImage
    if let seen { copy = seen } else {
      let right = (x.phase + max(0, across.dx) + max(0, up.dx)).rounded(.up) + 1, top = (y.phase + max(0, across.dy) + max(0, up.dy)).rounded(.up) + 1
      guard let tile = CGContext(data: nil, width: Int(right - left), height: Int(top - bottom), bitsPerComponent: 8, bytesPerRow: 0,
                                 space: Self.displayRGB, bitmapInfo: CityLayerImage.format) else { return direct() }
      resample(into: tile, x.phase - left, y.phase - bottom)
      guard let baked = tile.makeImage() else { return direct() }
      Self._resampled.value.insert(baked, for: key, cost: baked.bytesPerRow * baked.height)
      copy = baked
    }
    stamp(copy, at: CGPoint(x: x.pixel + left, y: y.pixel + bottom))
  }
  /// Composite device pixels one to one. The caller has installed the clip.
  private func stamp(_ copy: CGImage, at pixel: CGPoint) {
    let raw = surface.raw!
    raw.saveGState()
    raw.concatenate(raw.ctm.inverted())
    if opacity != 1 { raw.setAlpha(opacity) }
    if blendMode != .normal { raw.setBlendMode(blendMode) }
    raw.draw(copy, in: CGRect(origin: pixel, size: CGSize(width: copy.width, height: copy.height)))
    raw.restoreGState()
  }
  private struct GroupKey: Hashable { let parts: AnyHashable, scale: SIMD2<Double>, origin: SIMD2<Int>, tile: CGRect }
  private static let _groups = CityRasterLocal<CityVoxelCache.CostCache<GroupKey, CGImage?>> { .init(byteLimit: 48 << 20, countLimit: 32) }
  /// Paint a group whose `parts` name every input. From its second identical frame the finished layer is replayed.
  func still(_ parts: AnyHashable, covering area: CGRect, _ paint: (inout Self) -> Void) {
    guard opacity > 0 else { return }
    func direct() { var ink = self; paint(&ink) }
    if canvas != nil { return direct() }
    surface.apply(mask)
    let raw = surface.raw!, device = transform.concatenating(raw.ctm)
    guard abs(device.b) + abs(device.c) < 1e-9, opacity == 1, blendMode == .normal else { return direct() }
    let tile = area.applying(device).insetBy(dx: -1, dy: -1).integral.intersection(CGRect(x: 0, y: 0, width: raw.width, height: raw.height))
    guard !tile.isEmpty else { return }
    let key = GroupKey(parts: parts, scale: SIMD2(device.a, device.d), origin: SIMD2(Int((device.tx * 256).rounded()), Int((device.ty * 256).rounded())), tile: tile)
    guard let seen = Self._groups.value.value(for: key) else {
      Self._groups.value.insert(nil, for: key, cost: MemoryLayout<GroupKey>.stride)
      return direct() }
    let copy: CGImage
    if let seen { copy = seen } else {
      guard let layer = CGContext(data: nil, width: Int(tile.width), height: Int(tile.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: Self.displayRGB, bitmapInfo: CityLayerImage.format) else { return direct() }
      layer.interpolationQuality = .none
      layer.translateBy(x: -tile.minX, y: -tile.minY)
      layer.concatenate(raw.ctm)
      var ink = Self(surface: Surface(layer), displayScale: displayScale, transform: transform)
      paint(&ink)
      ink.surface.apply(nil)
      guard let baked = layer.makeImage() else { return direct() }
      Self._groups.value.insert(baked, for: key, cost: baked.bytesPerRow * baked.height)
      copy = baked
    }
    stamp(copy, at: tile.origin)
  }
  struct ResolvedText {
    let setter: CTFramesetter, string: NSAttributedString
    func measure(in size: CGSize) -> CGSize {
      CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil, size, nil)
    }
  }
  func label(_ value: String, _ font: NSFont, _ color: Color) -> ResolvedText {
    let string = NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: NSColor(color)])
    return ResolvedText(setter: CTFramesetterCreateWithAttributedString(string), string: string)
  }
  func draw(_ text: ResolvedText, in rect: CGRect) {
    func write(_ raw: CGContext) {
      raw.textMatrix = .identity
      raw.translateBy(x: rect.minX, y: rect.maxY)
      raw.scaleBy(x: 1, y: -1)
      let area = CGPath(rect: CGRect(origin: .zero, size: rect.size).insetBy(dx: -0.25, dy: -0.25), transform: nil)
      CTFrameDraw(CTFramesetterCreateFrame(text.setter, CFRange(), area, nil), raw)
    }
    if let canvas { return canvas.quartz([text.string, rect.minX, rect.minY, rect.width, rect.height], covering: rect, pen, write) }
    render(write)
  }
  func draw(_ text: ResolvedText, at point: CGPoint, anchor: UnitPoint = .center) {
    let size = text.measure(in: CGSize(width: 4096, height: 4096))
    draw(text, in: CGRect(x: point.x - anchor.x * size.width, y: point.y - anchor.y * size.height, width: size.width, height: size.height))
  }
}

private extension CityInk {
  func shaded(_ alpha: Double) -> Self { guard alpha != 1 else { return self }
    var ink = self; ink.opacity *= alpha; return ink }
  func clipped(_ path: Path) -> Self { var ink = self; ink.clip(to: path); return ink }
  func paint(_ path: Path, _ color: Color) { fill(path, with: .color(color), style: .init(antialiased: false)) }
  func paint(_ rect: CGRect, _ color: Color) { paint(Path(rect), color) }
  func outline(_ path: Path, _ color: Color, _ width: CGFloat) {
    if let canvas { return canvas.stroke(path.cgPath, pen, width: width, color: CGContext.Pigment.rgba(color)) }
    render { $0.stroke(path, with: .color(color), lineWidth: width) } }
  func pixels(_ color: Color, _ build: (inout Path) -> Void) { paint(Path(build), color) }
  var brightened: Self { var ink = self; ink.blendMode = .screen; return ink }
  func translated(_ p: CGPoint) -> Self { var ink = self; ink.translateBy(x: p.x, y: p.y); return ink } }
struct Retained<Key: AnyObject, Value: AnyObject> { private let storage = NSCache<Key, Value>()
  init(limit: Int) { storage.countLimit = limit }
  func cached(_ key: Key, _ make: () -> Value) -> Value { if let value = storage.object(forKey: key) { return value }
    let value = make()
    storage.setObject(value, forKey: key)
    return value } }
private extension CityWorldAnchor { init(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat = 0) { self.init(x: x, y: y, z: z) }
  init(_ point: CGPoint, _ z: CGFloat = 0) { self.init(point.x, point.y, z) }
  init(_ p: SIMD3<Float>) { self.init(CGFloat(p.x), CGFloat(p.y), CGFloat(p.z)) }
  func footprint(_ radius: CGFloat, _ height: CGFloat) -> WorldBox { .around(x: x, y: y, radius: radius, z0: z, z1: z + height) }
  func above(_ lift: CGFloat) -> CGPoint { Iso.project(x, y, z + lift) }
  func moved(_ p: CGPoint) -> Self { .init(x + p.x, y + p.y, z) } }
private extension CitySceneEntity { init(_ name: String, _ at: Anchor3D, _ plane: CityLiveLayer = .world, box: WorldBox, order: CGFloat? = nil, bounds: CGRect? = nil,
     visual: CGRect? = nil, target: CityHitTarget? = nil, radius: CGFloat = 0) {
    self.init(id: name, layer: plane, anchor: at, sortKey: order, box: box, screenBounds: bounds, projectedVisualBounds: visual, hitTarget: target, minimumHitRadius: radius)
  } }
private extension CityWorldBox { init(_ rect: CGRect, z: CGFloat = 0, height: CGFloat) { self.init(x: rect.minX, y: rect.minY, w: rect.width, d: rect.height, z0: z, z1: z + height) } }
// Body painters supply their silhouette; the pass owns projection, visibility and depth registration.
struct CityBodyDepth {
  let visible: CGRect, sink: CitySceneHitSink?
  func viewport(_ x: CGFloat, _ y: CGFloat? = nil) -> CGRect { visible.padded(x, y ?? x) }
  func entity(_ id: String, _ at: CityWorldAnchor, _ layer: CityLiveLayer = .world, box: CityWorldBox,
              bounds: CGRect? = nil, footOrder: Bool = false, visual: CGRect? = nil, hit: CityHitTarget? = nil, radius: CGFloat = 0) -> CitySceneEntity {
    .init(id: id, layer: layer, anchor: at, sortKey: footOrder ? Iso.sortKey(x: at.x, y: at.y, z: at.z) : nil, box: box,
          screenBounds: bounds, projectedVisualBounds: visual, hitTarget: hit, minimumHitRadius: radius) }
  func sees(_ hull: CGRect, padX: CGFloat, padY: CGFloat) -> Bool { visible.intersects(hull.padded(padX, padY)) }
  func clipped(_ id: String, _ at: CityWorldAnchor, _ layer: CityLiveLayer = .world, box: @autoclosure () -> CityWorldBox,
               coverage: CGRect, bounds: CGRect? = nil, hit: CityHitTarget? = nil) -> CitySceneEntity? {
    guard visible.intersects(coverage) else { return nil }
    return entity(id, at, layer, box: box(), bounds: bounds, hit: hit) }
  typealias Paint = (CityRenderer, inout CityInk) -> Void
  fileprivate static func paintLayer(_ painter: CityRenderer, _ context: inout CityInk, _ opacity: Double, _ draw: Paint) {
    if opacity == 1 { draw(painter, &context) } else { var ink = context.shaded(opacity); draw(painter, &ink) } }
  // Retain a single pair of scene-sized renderers, not two copies per body.
  class Painters {
    let painter, caster: CityRenderer
    init(painter: CityRenderer, caster: CityRenderer) { self.painter = painter; self.caster = caster }
    final func paint(_ queue: inout CityLiveQueue, _ entity: CitySceneEntity, casts: Bool = true,
                     receiver: String? = nil, opacity: Double = 1, draw: @escaping Paint) {
      if casts { queue.shadows.add(on: receiver) { CityBodyDepth.paintLayer(self.caster, &$0, opacity, draw) } }
      var body = entity
      if receiver == CityBridgeArtwork.receiverID { body.bridge = .rider }
      queue.enqueue(body) { CityBodyDepth.paintLayer(self.painter, &$0, opacity, draw) } }
  }
}
// MARK: - Frame composition
struct CityRenderer { let scape: CityScape, staticPaths: CitySceneStaticPaths, reduceMotion: Bool
  var densityStages: [String: Int] = [:], isInteracting = false, voxelFrame: CityVoxelFrame?, sitePoses: [String: SitePose] = [:]
  var shadowLighting: CityLighting.Sample?, telemetry: CityTelemetryDirectives?
  var isolateIsland = false, outputScale: CGFloat?, separatePrecipitation = false
  var buildingPlans: [BuildingID: BuildingPlan] = [:], occupiedRooms: Set<RoomID> = [], atmosphere = CityAtmosphere.june
  var ruinTiers: [String: RuinTier]?, ruinAprons: [CGRect] = [], ruinTime: TimeInterval = 0, power = CityBlockPower()
  var roadCondition: CityRoadCondition?
  var worldSnapshot: WorldSnapshot? { voxelFrame?.directives.world }
  static func impactCamera(_ camera: CityCamera, size: CGSize, display: CGFloat, fantasy: CityFantasyFrame, reduceMotion: Bool, interacting: Bool) -> CityCamera {
    guard !reduceMotion, !interacting, !CityDetail(scale: camera.scale, display: display).overview else { return camera }
    let viewport = CGRect(origin: .zero, size: size), center = viewport.cityCenter
    var result = camera, peak = 0.0
    func shake(_ site: CGPoint, _ z: CGFloat, _ t: Double) { guard (0..<0.34).contains(t) else { return }
      let point = camera.apply(Iso.project(site, z)), force = min(1, t * 32) * exp(-9 * t) * (1 - t / 0.34)
      guard force > peak, viewport.padded(22, 22).contains(point) else { return }
      let dx = center.x - point.x, dy = center.y - point.y, span = max(25, hypot(dx, dy))
      result.translation = .init(width: camera.translation.width + (0.3 + 3.1 * dx / span) * force * cos(t * 25),
                                 height: camera.translation.height + (2.8 + 0.6 * dy / span) * force * cos(t * 22))
      peak = force }
    if let target = fantasy.kaiju.target { shake(target, fantasy.kaiju.targetZ, fantasy.kaiju.elapsed) }
    for meteor in fantasy.meteors where meteor.impact != nil { shake(meteor.site, meteor.z, meteor.elapsed - Director.meteorFallDuration) }
    return result }
  func drawLiveOverlay(context: inout CityInk, size: CGSize, date: Date, sample: CityPalette.Sample, palette: AppPalette, camera inputCamera: CityCamera, band: ZoomBand, frame: CityFrameState,
    refreshState: SnapshotRefreshState, hoverPoint: CGPoint?, selectedPlotID: String?, bubble: CityWhyBubble?, route: CityRoute? = nil, hitSink: CitySceneHitSink? = nil, tooltipHUD: [CGRect] = [], window: CGRect? = nil) {
    let displayScale = context.displayScale
    let time = reduceMotion ? 0 : frame.beat
    // Live hosts resolve shake once, before adding raster margins. Direct
    // renders have no separate presentation crop and resolve it here.
    let camera = window == nil ? Self.impactCamera(inputCamera, size: size, display: displayScale, fantasy: frame.directives.fantasy,
                                                   reduceMotion: reduceMotion, interacting: isInteracting) : inputCamera
    let flash = frame.lightningFlash(reduceMotion: reduceMotion)
    CityVoxelCache.shared.beginFrame()
    Self.accretion.begin(layout: staticPaths.agentLayoutID, reduced: reduceMotion)
    let field = Frame(sample: sample, frame: frame, time: time, flash: flash, cameraScale: camera.scale, interacting: isInteracting, displayScale: displayScale, outputScale: outputScale)
    let renderer = configured(frame, field)
    let profile = CityFrameProfiler.start()
    defer { CityFrameProfiler.stop(.overlay, profile) }
    let plan = CityRenderPlan(scape: scape, staticPaths: staticPaths, camera: camera, size: size, band: band), speed = (0.55 + 2 * frame.vitals.allocationFraction) * frame.mood.windSpeedMultiplier
    let pass = Pass(frame: frame, field: field, plan: plan, camera: camera, size: size, flash: flash, hover: hoverPoint.map(camera.invert), date: date,
            wind: .init(beat: time, speed: speed, gust: frame.mood.wind), painter: renderer, sink: hitSink,
            opacity: field.detail.fittings)
    let (titanBounds, draw) = renderer.compose(pass, displayScale: displayScale)
    renderer.prepareDecks(pass)
    var overlay = context
    draw(&context, &overlay)
    renderer.finishOverlay(context: &context, overlay: &overlay, pass: pass, titanBounds: titanBounds, palette: palette,
                           refreshState: refreshState, hoverPoint: hoverPoint, selectedPlotID: selectedPlotID,
                           bubble: bubble, route: route, tooltipHUD: tooltipHUD, window: window ?? CGRect(origin: .zero, size: size))
  }
  /// Names, routes, selection and freshness alone, for the engine: it draws the world, this draws what lies over it.
  func drawTags(context: inout CityInk, size: CGSize, date: Date, sample: CityPalette.Sample, palette: AppPalette, camera: CityCamera, band: ZoomBand,
                frame: CityFrameState, refreshState: SnapshotRefreshState, selectedPlotID: String?, route: CityRoute?) {
    let time = reduceMotion ? 0 : frame.beat, display = context.displayScale
    let field = Frame(sample: sample, frame: frame, time: time, flash: 0, cameraScale: camera.scale, interacting: isInteracting, displayScale: display, outputScale: outputScale)
    let plan = CityRenderPlan(scape: scape, staticPaths: staticPaths, camera: camera, size: size, band: band), renderer = configured(frame, field)
    let pass = Pass(frame: frame, field: field, plan: plan, camera: camera, size: size, flash: 0, hover: nil, date: date,
                    wind: .init(beat: time, speed: 0, gust: 0), painter: renderer, sink: nil, opacity: field.detail.fittings)
    var world = context, overlay = context
    world.translateBy(x: camera.translation.width, y: camera.translation.height); world.scaleBy(x: camera.scale, y: camera.scale)
    renderer.finishOverlay(context: &world, overlay: &overlay, pass: pass, titanBounds: .null, palette: palette, refreshState: refreshState, hoverPoint: nil,
                           selectedPlotID: selectedPlotID, bubble: nil, route: route, tooltipHUD: [], window: CGRect(origin: .zero, size: size))
  }
  private func finishOverlay(context: inout CanvasInk, overlay: inout CanvasInk, pass: Pass, titanBounds: CGRect, palette: AppPalette,
                             refreshState: SnapshotRefreshState, hoverPoint: CGPoint?, selectedPlotID: String?,
                             bubble: CityWhyBubble?, route: CityRoute?, tooltipHUD: [CGRect], window: CGRect) {
    let renderer = self, camera = pass.camera, size = pass.size, band = pass.plan.band
    let frame = pass.frame, hitSink = pass.sink, date = pass.date, labelsStart = CityFrameProfiler.start()
    defer { CityFrameProfiler.stop(.labels, labelsStart) }
    let routeStops = route.map { renderer.routeStops(for: $0, camera: camera) } ?? [], pennants = renderer.routePennants(context: overlay, stops: routeStops)
    renderer.drawRouteStakes(context: &overlay, stops: routeStops)
    var exclusions = pennants.map(\.reach)

    exclusions.append(camera.placing(titanBounds).cityInset(-8))
    if let king = frame.fantasy.yellowKing {
      let box = king.footprint.cityBox(king.floor, king.z + Eldritch.yellowKingHeight)
      exclusions.append(camera.placing(box.projectedBounds).cityInset(-6)) }
    if let dragon = frame.fantasy.dragon { exclusions.append(camera.placing(Dragon.bounds(at: Iso.project(dragon.x, dragon.y, dragon.z), angle: bearing(dragon.heading)))) }
    renderer.drawLabels(overlay, pass, avoiding: exclusions)
    renderer.drawRoutePennants(context: &overlay, pennants: pennants)
    if let selectedPlotID, let selected = scape.plots.first(where: { $0.id == selectedPlotID }) { renderer.drawSelectionOutline(context: &context, plot: selected) }
    renderer.drawFreshnessOverlay(context: &overlay, size: size, state: refreshState, shrouded: frame.directives.shroud)
    guard refreshState != .unavailable, let hitSink else { return }
    let opacity = bubble.map { CityBubbleTiming.opacity(shownAt: $0.shownAt, now: date) } ?? 0
    func why(_ target: CityHitTarget) -> String? { CityWhyText.text(for: target, frame: frame, scape: scape, band: band) }
    func tip(_ title: String, at p: CGPoint, opacity: Double = 1, pointer: Bool = false) {
      var local = overlay
      local.translateBy(x: window.minX, y: window.minY)
      let anchor = CGPoint(x: p.x - window.minX, y: p.y - window.minY)
      renderer.drawWhyBubble(context: &local, text: title, at: anchor, size: window.size,
          avoiding: tooltipHUD.map { $0.offsetBy(dx: -window.minX, dy: -window.minY) }, opacity: opacity, pointer: pointer)
    }
    if let p = hoverPoint, !tooltipHUD.contains(where: { $0.contains(p) }), let entity = hitSink.entity(at: p), let target = entity.hitTarget,
      opacity == 0 || bubble?.target != target || bubble?.entityID != entity.id, let title = why(target) {
      tip(title, at: p)
    } else if let bubble, opacity > 0, let p = hitSink.bubbleAnchor(for: bubble.target, entityID: bubble.entityID, viewport: window), let title = why(bubble.target) {
      tip(title, at: p, opacity: opacity, pointer: true) } }
  func configured(_ frame: CityFrameState, _ field: CityVoxelFrame) -> Self {
    var renderer = self
    let directives = frame.directives
    (renderer.telemetry, renderer.power, renderer.atmosphere) = (directives.telemetry, directives.power, frame.atmosphere)
    (renderer.buildingPlans, renderer.occupiedRooms) = (frame.buildingPlans, frame.occupiedRooms)
    (renderer.sitePoses, renderer.roadCondition) = (frame.sitePoses, frame.roadCondition)
    (renderer.ruinTiers, renderer.ruinAprons, renderer.ruinTime) = (directives.ruinTiers, frame.ruinAprons, field.time)
    renderer.voxelFrame = field
    return renderer
  }
  // Plan from the same frame as the retained view. Only immutable recipes leave
  // the main actor; no SwiftUI drawing context or mutable light grid crosses.
  func warmup(_ world: CityScenePublication, camera: CityCamera, viewport: CGSize, scale: CGFloat) -> [CityVoxelCache.Bake] {
    let frame = world.frame, sample = world.palette.sample
    let field = Frame(sample: sample, frame: frame, time: reduceMotion ? 0 : frame.beat,
                      flash: frame.lightningFlash(reduceMotion: reduceMotion), cameraScale: camera.scale,
                      interacting: false, displayScale: scale, preparing: true)
    let painter = configured(frame, field), cache = CityVoxelCache.shared
    let visible = CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: viewport).cityInset(-8)
    var jobs: [CityVoxelCache.Bake] = []
    let terrain = staticPaths.terrain
    for i in terrain.visibleChunks(intersecting: visible) {
      let tile = terrain.chunks[i]
      cache.schedule(&jobs, key: tile.key, frame: field, snow: 0, emission: .empty,
                     scale: CityTerrainField.scale) { tile.stack }
    }
    for plot in scape.plots where !plot.isCivic {
      for building in painter.visiblePavilions(for: plot) {
        let p = painter.voxelPavilion(plot, building, sample)
        guard p.plan.physicalBounds.projectedBounds.intersects(visible) else { continue }
        switch p.plan.form {
        case .shell, .rubble: continue
        case .intact, .scaffold: break
        }
        let mask = p.activity.emission
        cache.schedule(&jobs, key: p.key(plotID: plot.id), frame: field, snow: painter.plotSnow(plot.id),
                       emission: p.separateFittings ? mask.glazingOnly : mask) {
          p.stack(building: building, layer: p.separateFittings ? .shell : .combined)
        }
      }
    }
    return jobs
  }
  /// Passes never own their queues: a retained draw can safely capture a pass.
  private final class Pass: CityBodyDepth.Painters {
    let frame: CityFrameState, field: Frame, plan: CityRenderPlan, camera: CityCamera, size: CGSize, flash: Double, hover: CGPoint?, date: Date, wind: TreeWind
    let sink: HitSink?, opacity: Double
    init(frame: CityFrameState, field: Frame, plan: CityRenderPlan, camera: CityCamera, size: CGSize, flash: Double, hover: CGPoint?, date: Date, wind: TreeWind, painter: CityRenderer, sink: HitSink?, opacity: Double) {
      (self.frame, self.field, self.plan, self.camera) = (frame, field, plan, camera)
      (self.size, self.flash, self.wind, self.hover, self.date) = (size, flash, wind, hover, date)
      (self.sink, self.opacity) = (sink, opacity)
      super.init(painter: painter, caster: painter.shadowPainter(field.lighting)) }
    func phase(since start: Date?, duration: TimeInterval, still: Double) -> Double? {
      Simulation.eventProgress(since: start, duration: duration, at: date).map { caster.reduceMotion ? still : $0 } }
    var sprites: Sprites { .init(field: field, lighting: lighting, sink: sink) }
    var sample: Day { field.sample }
    var lighting: Light { field.lighting }
    var time: TimeInterval { field.time }
    var visible: CGRect { plan.visibleRect }
    var bodies: CityBodyDepth { .init(visible: visible, sink: sink) }
    var chasm: CityBay? { painter.staticPaths.canyon?.bay } }
  private typealias CompositeDraw = (inout CanvasInk, inout CanvasInk) -> Void
  private func compose(_ pass: Pass, displayScale: CGFloat) -> (CGRect, CompositeDraw) {
    let plan = pass.plan, visible = pass.visible, frame = pass.frame, camera = pass.camera, size = pass.size, date = pass.date, sample = pass.sample, lighting = pass.lighting, voxelFrame = pass.field
    let chasm = pass.chasm, hitSink = pass.sink, mood = frame.mood, kaiju = frame.kaiju, ufo = frame.ufo, vitals = frame.vitals, fxTime = pass.time
    let transform = CGAffineTransform(translationX: camera.translation.width, y: camera.translation.height).scaledBy(x: camera.scale, y: camera.scale)
    (voxelFrame.viewport, voxelFrame.worldTransform) = (pass.visible.cityInset(-1), transform)
    let golem = frame.fantasy.golem, warden = frame.warden(in: scape, at: date)
    let center = warden.pose.foot.cityFoot, titanZ = warden.pose.foot.z, titanAnchor = warden.pose.foot.projected
    let angle = warden.pose.angle, wink = warden.wink, titanWake = warden.wake, focus = warden.focus
    let titan = Titan(wake: titanWake, load: max(frame.titanLoad, golem.runes), winking: wink != nil, beat: frame.beat, reduceMotion: reduceMotion,
                      yaw: angle, gait: golem.gait, step: warden.pose.phase, braced: golem.ward > 0)
    let titanBounds = Iso.bounds(titan.silhouette, at: titanAnchor), paintTitan = visible.intersects(titanBounds.cityInset(-2))
    if paintTitan { let stride = voxelFrame.stride(for: Titan.scale), cache = CityVoxelCache.shared
      cache.prepare(titan.body, stride: stride)
      if let legs = titan.legs { cache.prepare(legs.far, stride: stride); cache.prepare(legs.near, stride: stride) } }
    var queue = DrawQueue(), ground: [CityLiveDraw] = []
    let boatCrew = CityPathGraph.Watercraft(agents: frame.agents), bounds = staticPaths.groundWorldBounds
    enqueueDistricts(pass, into: &queue)
    enqueueMedical(pass, into: &queue)
    if let fleet = frame.directives.world.fleet {
      for model in fleet.lotModels() {
        let box = model.deckBounds, visual = model.lot.rect.cityBox(0, box.maxZ).projectedBounds
        guard pass.visible.intersects(visual) else { continue }
        pass.sprites.put(&queue, .init(model.lot.id, Anchor3D(model.anchor), box: box, bounds: visual), .init(model.cacheKey, model.build))
      }
    }
    let canyon = staticPaths.canyon.flatMap { visible.intersects($0.opening.boundingRect) ? $0 : nil }
    let snapshot = frame.directives.world
    func stationary(queue: inout DrawQueue, sink: HitSink?) { let start = CityFrameProfiler.start()
      enqueueStaticWorld(pass, into: &queue, sink: sink)
      let field = staticPaths.terrain, sprites = pass.sprites
      for i in field.visibleChunks(intersecting: pass.visible) { let tile = field.chunks[i], box = tile.box
        let item = Entity("\(tile.key).\(i)", .init(tile.origin), box: box, order: Iso.sortKey(x: box.minX, y: box.minY, z: box.minZ, plane: .floor), bounds: tile.screenBounds)
        let center = Iso.project((box.minX + box.maxX) / 2, (box.minY + box.maxY) / 2)
        sprites.put(&queue, item, .init(tile.key) { tile.stack }, scale: CityTerrainField.scale, lightCenter: center, casts: false) }
      CityFrameProfiler.stop(.staticWorld, start) }
    func lights(stationary: Bool?) { let start = CityFrameProfiler.start()
      gatherLights(into: voxelFrame, plan: plan, frame: frame, date: date, stationary: stationary)
      if stationary != true, !reduceMotion, !frame.directives.shroud { for event in snapshot.motion.events where Self.isShot(event.kind) {
        let age = Self.combatAge(event, snapshot), at = Anchor3D(event.from)
        if (0..<0.09).contains(age), visible.padded(32, 32).contains(at.projected) {
          voxelFrame.add(.world(event.from, 0xFFA93B, 4.5, Float(2.2 * (1 - age / 0.09)))) } } }
      CityFrameProfiler.stop(.lights, start) }
    func staticShadows(_ ink: inout CanvasInk, shadows: CitySurfaceShadows) { var pavement = groundReceiver(ink, chasm: canyon?.bay)
      drawPlotStreetShadows(pavement, pass)
      drawBridgeWaterCast(context: &pavement, visible: visible, lighting: lighting)
      shadows.drawGround(in: &pavement) }
    lights(stationary: true)
    var retained: CityProvincePlate?
    if voxelFrame.detail.overview, (!isInteracting || hitSink != nil), !snapshot.plots.values.contains(where: { $0.life == .foundations ||
      $0.life == .occupied && $0.allocated && $0.health == nil && $0.renovating }),
       max(size.width, size.height) * displayScale <= CGFloat(CityBaseLayerPolicy.maxTextureSide) {
      let key = CityProvincePlate.Key(layout: staticPaths.agentLayoutID, observation: scape.observationID, camera: camera,
        size: size, scale: displayScale, sample: sample, grade: voxelFrame.grade, peak: voxelFrame.peak, flash: voxelFrame.flash, snowEpoch: snapshot.field.snowEpoch,
        still: reduceMotion, interactive: hitSink != nil, stages: densityStages, sites: power.sites, telemetry: frame.directives.telemetry, rooms: occupiedRooms,
        shroud: frame.directives.shroud, abyssLampEdge: frame.fantasy.cthulhu?.energizedRim, carcosa: frame.fantasy.yellowKing?.court,
        structureRevision: snapshot.structureRevision, podiumInk: .init(snapshot.field), powerRevision: power.revision,
        lightPressure: .init(plots: snapshot.plots))
      let pin = hitSink != nil && camera == CitySceneView.fitCamera(to: staticPaths.framedWorldBounds, in: size)
      if isInteracting {
        // A gesture can consume a denser, correctly lit plate, never trigger
        // a blocking build of one. Outside the city only the sky is exposed.
        retained = CityProvincePlate.cached(key, within: staticPaths.projectedGroundBounds)
      } else { retained = CityProvincePlate.render(key: key, pin: pin, enqueue: stationary, shadows: staticShadows) }
    }
    lights(stationary: false)
    if retained == nil { stationary(queue: &queue, sink: hitSink) }
    // The province plate may survive many simulation ticks. Islands (like
    // their riders and water casts) live entirely in the current frame.
    for plot in plan.visiblePlots where plot.isCivic {
      enqueueVoxelCivicPlot(queue: &queue, plot: plot, sample: sample, caster: pass.caster,
        wind: pass.wind, cpuLoad: frame.mood.cpuLoadByPlotID[plot.id] ?? 0, visible: visible,
        clearCourt: frame.fantasy.yellowKing?.plotID == plot.id, hitSink: hitSink)
    }
    enqueueVoxelBridge(queue: &queue, visibleRect: visible)
    enqueueCrossings(queue: &queue, visibleRect: visible) { queue, entity, model, at, z, scale in
      pass.sprites.put(&queue, entity, model, at: at, z: z, scale: scale, nearby: false, casts: false) }
    enqueueShoreline(queue: &queue, visibleRect: visible, lighting: lighting)
    // Keep bodies interleaved with their scenery at the existing insertion points: depth ties use queue order.
    let bodies = pass.bodies
    if let pose = frame.rowboat, let rower = boatCrew.rower { enqueueVoxelRowboat(queue: &queue, pose: pose, rower: rower, depth: bodies, lighting: lighting) }
    enqueueNodeMoodFX(pass, into: &queue)
    enqueueTelemetry(queue: &queue, plan: plan, frame: frame, sample: sample, date: date, hitSink: hitSink)
    let enqueueStart = CityFrameProfiler.start()
    enqueueAgents(pass, into: &queue)
    CityFrameProfiler.stop(.enqueueAgents, enqueueStart)
    enqueueCampgrounds(pass, into: &queue)
    enqueueFestivalLights(pass, into: &queue)
    let vehicleClock = Motion.date(frame.beat)
    enqueueCommuteCars(queue: &queue, plan: plan, chasm: chasm, frame: frame, sample: sample, date: vehicleClock, hitSink: hitSink)
    enqueueRoadBodies(frame.vehicles.ambient, role: .ambient(chasm), depth: bodies, caster: pass.caster, frame: frame, date: vehicleClock, beat: fxTime, into: &queue)
    let actors = pass.opacity, leisure = actors * frame.policy.lawnLeisureOpacity * voxelFrame.detail.opacity(height: Units.humanHeight)
    var players: [String: [CityAgentFrame]] = [:]
    for actor in (leisure > 0 ? frame.agents : []) where !actor.shelteredIndoors && actor.opacity > 0 {
      if let id = actor.plotID, actor.activity == .kite || actor.activity == .dogWalk || actor.activity == .ballGame { players[id, default: []].append(actor) } }
    for plot in plan.visiblePlots { if vacantLot(for: plot) != nil { continue }
      if plot.isCivic { enqueueCivicMachinery(queue: &queue, plot: plot, phase: fxTime, sample: sample, pose: sitePose(for: plot), visible: visible) }
      if leisure > 0, !plot.isCivic, plot.mode != .closed, ruinTier(for: plot)?.dark != true, !power.wear(for: plot.id).shellLost,
        let scene = staticPaths.placement.activities[plot.id], !ruinClearsLeisure(at: xy(scene.x, scene.y)),
        staticPaths.worldLayout.surface(for: scene.footprint, condition: roadCondition) == (scene.z > 0 ? .activePlaza : .dryMeadowAboveValley) {
        enqueueLeisureActivity(pass, into: &queue, plotID: plot.id, scene: scene, participants: players[plot.id] ?? [], opacity: leisure) }
      if voxelFrame.detail.visible(6 * Weather.fxTexel), !frame.policy.wet, !plot.isCivic, sample.night > 0.3, plot.facts.jobs.isEmpty, plot.node.totalGPUCount > 0, plot.node.freeGPUCount == plot.node.totalGPUCount {
        let flies = Director.fireflies(plotID: plot.id, anchor: plot.middle.cityPair, count: 2, beat: frame.beat, reduceMotion: reduceMotion)
        for (i, fly) in flies.enumerated() { let at = Anchor3D(fly.x, fly.y, fly.z), point = at.projected
          queue.enqueue(.init("firefly-\(plot.id)-\(i)", at, box: at.footprint(0.16, 0.18), bounds: point.citySquare(3 * Weather.fxTexel))) {
            Parcels.drawFirefly(&$0, at: point, tint: fly.tint.color, alpha: fly.opacity) } } }
      guard actors > 0 else { continue }
      let lock = kaiju.strike != nil && plot.middle.cityDistance(xy(kaiju.x, kaiju.y)) < 31
      if !frame.directives.shroud, !plot.isCivic, plot.mode == .lit, lock || !frame.policy.wet && GPUTier(rawValue: plot.node.profile) == .h200,
        !power.brownout(plot.id), frame.directives.telemetry[plot.id]?.isStalled != true, let tallest = eraHost(for: plot) {
        let angle = Director.searchlightAngle(plotID: plot.id, beat: fxTime), roof = pavilionRoof(plot, tallest)
        enqueueSearchlight("searchlight-\(plot.id)", roof: roof, angle: angle,
                           target: lock ? Iso.project(kaiju.x, kaiju.y, Units.kaijuAimZ) : pass.frame.directives.focalPoint,
                           targetZ: lock ? Units.kaijuAimZ : roof.z + 6, opacity: actors, pass, &queue)
      }
      for hazard in [true, false] { let start = hazard ? frame.hazardSighsByPlot[plot.id] : frame.gentlePuffsByPlot[plot.id]
        if let t = pass.phase(since: start, duration: Simulation.exitPuffDuration, still: 0.32) {
          enqueueExitPuff(&queue, plot, t, hazard: hazard, opacity: actors) } } }
    if actors > 0 {
      cafes(in: pass.visible.padded(16, 24), lift: 0.15) { shopIndex, table, patrons, z in
        let surface = receiver(x: table.x, y: table.y, z: z, plan: plan), lit = !ruinClearsLeisure(at: table) && sample.night >= Self.cafeCandleNight, anchor = Anchor3D(table, z)
        let box = anchor.footprint(CityPlacementResolver.cafeTableHalf, Fixture.bistroTable.height), plain = Model("prop.bistro.table") { Props.bistroTable() }
        let model = lit ? Model("prop.bistro.table.lit") { Props.bistroTable(candle: 230) } : plain
        pass.sprites.put(&queue, .init("cafe-table-\(shopIndex)", anchor, box: box), model, opacity: actors, receiver: surface, silhouette: plain)
        let size = Fixture.bistroChair, unit = Units.world(1)
        for (seat, point) in patrons.enumerated() {
          let heading = CityVehicleHeading(direction: CGVector(dx: table.x - point.x, dy: table.y - point.y)), dx = heading.direction.dx, dy = heading.direction.dy, foot = Anchor3D(point, z)
          let seatBox = foot.footprint(size.width / 2, Units.world(Units.bistroChairSeatHeightTexels)), offset = (size.length - unit) / 2
          let back = Anchor3D(point.cityShift(heading.direction, -offset), z), w = abs(dy) * size.width + abs(dx) * unit, d = abs(dx) * size.width + abs(dy) * unit
          let backBox = WorldBox(x: back.x - w / 2, y: back.y - d / 2, w: w, d: d, z0: z, z1: z + size.height)
          func chair(_ part: String, _ anchor: Anchor3D, _ box: WorldBox, _ plane: Iso.Plane, _ build: @escaping () -> Stack) {
            let entity = Entity("cafe-\(part)-\(shopIndex)-\(seat)", anchor, box: box, order: Iso.sortKey(box, plane: plane))
            pass.sprites.put(&queue, entity, .init("prop.bistro.chair.\(part)", build), at: foot.projected, angle: heading.angle, opacity: actors, receiver: surface) }
          chair("seat", foot, seatBox, .seat, Props.bistroChairSeat)
          chair("back", back, backBox, .body, Props.bistroChairBack) } }
      enqueuePlazas(pass, into: &queue) }
    if actors > 0 {
      enqueueRoadBodies(frame.vehicles.queue, role: .queued, depth: bodies, caster: pass.caster, frame: frame, date: vehicleClock, beat: fxTime, opacity: actors, into: &queue) }
    if let gate = scape.worksGate, let box = scape.worksGateBox { enqueueWorksEntrance(gate, box, pass, into: &queue) }
    let ferry = frame.vehicles.ferry
    enqueueVoxelWaterfront(queue: &queue, visibleRect: visible, lighting: lighting, ferryDocked: ferry.isDocked)
    enqueueVoxelFerry(queue: &queue, ferry: ferry, crew: boatCrew, depth: bodies, load: CGFloat(vitals.allocationFraction), horn: frame.ferryHorn, celebration: frame.directives.celebrationPulse,
                     celebrationElapsed: frame.directives.celebrationElapsed, beat: frame.beat, date: date, sample: sample, lighting: lighting)
    for (tree, index, bird) in frame.wildlife.flushed {
      guard pass.visible.cityInset(-8).contains(bird.pose.foot.projected) else { continue }
      pass.sprites.bird(&queue, "forest.flushed-bird.\(tree).\(index)", bird, .woodBird(bird.beat), Units.woodBirdScale)
    }
    let rig = KaijuRig(kaiju, still: reduceMotion), kaijuBox = rig.geometry.world, kaijuBounds = kaijuBox.projectedBounds
    if visible.intersects(kaijuBounds.padded(30, 46)) {
      let a = rig.footContact(near: true), b = rig.footContact(near: false)
      let entity = Entity(id: "kaiju", anchor: .init(kaiju.x, kaiju.y), box: kaijuBox,
                          support: Iso.sortKey(a) > Iso.sortKey(b) ? a : b, screenBounds: kaijuBounds, hitTarget: .kaiju)
      pass.paint(&queue, entity) { painter, ink in painter.drawVoxelKaiju(context: &ink, pose: kaiju, hitSink: painter.shadowLighting == nil ? hitSink : nil, hit: entity) } }
    let ufoBox = Aerial.ufoBox(ufo), ufoBounds = Aerial.ufoProjectedBounds(ufo)
    func aircraft(_ entity: Entity, _ model: Model, pad: CGFloat = 0, scale: CGFloat = Aerial.scale, effects: @escaping CityLiveDraw) {
      let anchor = entity.anchor, reach = CityLighting.castShadowMargin(height: anchor.z + 10), foot = Iso.project(anchor.x, anchor.y)
      if lighting.shadowOpacity > 0, pass.visible.expanded(reach, by: 50).contains(foot) { let stamp = model.stamp(foot, 0, scale, voxelFrame)
        queue.shadows.add { stamp.cast(in: $0.shaded(lighting.shadowOpacity), lighting: lighting, elevation: Units.texels(anchor.z / scale), layer: .opaqueCast, build: model.build) } }
      if bodies.sees(entity.depthBounds, padX: pad, padY: pad) { pass.sprites.put(&queue, entity, model, scale: scale, nearby: false, casts: false,
        bodyVisible: bodies.sees(entity.depthBounds, padX: 2, padY: 2), after: effects) } }
    let beamBox = WorldBox.around(x: ufo.x, y: ufo.y, radius: Aerial.beamRadius, z0: 0, z1: max(1, ufoBox.minZ))
    if ufo.visible {
      if ufo.beam > 0, visible.intersects(beamBox.projectedBounds.padded(50, 12)) {
        queue.enqueue(.init("ufo-beam", .init(ufo.x, ufo.y), .aerial, box: beamBox)) { ctx in
          tractorVortex(&ctx, ufo, pass) } }
      let saucer = bodies.entity("ufo-hull", .init(ufo.x, ufo.y, ufo.altitude), .aerial, box: ufoBox, bounds: ufoBounds, hit: .ufo, radius: 4)
      aircraft(saucer, .init("ufo-voxel-hull", Aerial.ufoHull), scale: Aerial.ufoScale) { ink in saucerLights(&ink, event: ufo, beat: frame.beat, sample: sample) } }
    let titanBox = titan.worldBox(at: center, surfaceZ: titanZ)
    let reach = CityLighting.castShadowMargin(height: titanBox.maxZ), titanVisible = pass.visible.intersects(titanBounds.expanded(reach))
    if titanVisible { let scale = Titan.scale, elevation = Int((max(0, titanZ) * CityScale.density(scale)).rounded())
      let hit = bodies.entity("titan", .init(center, titanZ), box: titanBox, bounds: titanBounds, hit: .titan)
      let lights = titan.lights
      func layer(_ part: Titan.Part, after: CityLiveDraw? = nil) -> CityLiveDraw {
        let ground = Stamp(part.key, center.cityProjection, angle, scale, voxelFrame), stamp = Stamp(part.key, titanAnchor, angle, scale, voxelFrame)
        let pick = stamp.pick(hitSink, hit)
        queue.shadows.add { stamp.cast(in: $0, lighting: lighting, layer: .contact) { part.model.stack } }
        queue.shadows.add { ground.cast(in: $0.shaded(lighting.shadowOpacity), lighting: lighting, elevation: elevation, layer: .opaqueCast) { part.model.stack } }
        return { ctx in after?(&ctx)
          stamp.paint(in: ctx, z: titanZ, center: nil, lights: lights, nearby: true, pick: pick) { part.model.stack } } }
      let body = layer(titan.body, after: titan.legs.map { layer($0.far) }), paint = titan.legs.map { layer($0.near, after: body) } ?? body
      queue.enqueue(.init("titan-ward", hit.anchor, box: titanBox, bounds: titanBounds)) { ctx in
        if paintTitan { paint(&ctx) }
        guard let wink else { return }
        let head = titan.headSocket(at: titanAnchor)
        drawTitanFallingLeaves(context: &ctx, from: Titan.shoulderCanopy(at: titanAnchor, wake: titanWake, winking: true, angle: angle), progress: wink, sample: sample)
        Weather.drawHeartBurst(context: &ctx, at: head, progress: wink) } }
    if frame.policy.balloonsFlying {
      let balloon = frame.balloon, anchor = Self.balloonAnchor(model: balloon, bounds: bounds), phase = Aerial.balloonFrame(at: frame.beat, burner: balloon.burner, reduceMotion: reduceMotion)
      let box = Aerial.balloonBox(x: anchor.x, y: anchor.y, altitude: anchor.z, frame: phase)
      let entity = bodies.entity("balloon", anchor, .aerial, box: box, hit: .balloon, radius: 6), envelope = Model("balloon-voxel-\(phase)") { Aerial.balloon(frame: phase) }
      aircraft(entity, envelope, pad: 64) { ink in balloonEffects(&ink, balloon: balloon, anchor: anchor, beat: fxTime, sample: sample) } }
    arrivals(pass, &queue)
    enqueueFantasy(pass, into: &queue, ground: &ground, titan: (.init(center, titanZ), titanWake, angle, wink != nil, titanVisible))
    for (birdIndex, bird) in frame.wildlife.flock.enumerated() {
      guard visible.cityInset(-2).contains(bird.pose.foot.projected) else { continue }
      pass.sprites.bird(&queue, "bird-\(birdIndex)", bird, .swift(bird.beat), Fantasy.dragonSwiftScale) }
    enqueueBridgeDeck(queue: &queue, visibleRect: visible)
    queue.provinceDepth = retained?.occlusion
    return (titanBounds, { [self, queue, ground, plate = retained] context, screen in
    context.concatenate(transform)
    voxelFrame.worldTransform = context.transform
    hitSink?.beginFrame(camera: camera, nearBank: canyon?.depthClip)
    river(&context, pass)
    ducks(&context, pass, in: visible.padded(6, 3))
    drawCampgroundClearings(&context, pass)
    drawMedicalPavement(&context, pass)
    drawConduits(&context, pass, trench: true)
    var pavement = groundReceiver(context, chasm: canyon?.bay)
    drawMoodGround(&pavement, pass)
    drawMeadowWind(&pavement, frame: frame, detail: voxelFrame.detail, visible: visible, sample: sample)
    drawGolemMeadow(pavement, pass)
    drawWorldDecals(pavement, field: snapshot.field, visible: visible, ordinal: 0, sample: sample)
    drawLandingPads(pavement, pass)
    for paint in ground { paint(&context) }
    var surface = context
    surface.clip(to: staticPaths.groundCG.cg, style: FillStyle(antialiased: false))
    let casts = queue.shadows
    voxelFrame.drawGround(in: &surface, footprint: bounds, canyon: canyon) { ink in
      if lighting.shadowOpacity > 0 { var pavement = groundReceiver(ink, chasm: canyon?.bay)
        Weather.drawCloudShadows(Weather.cloudShadows(time: fxTime, cloud: frame.atmosphere.cloud, wind: mood.wind, worldBounds: bounds), in: &pavement, sample: sample, visible: visible) }
      if let plate {
        plate.drawCasts(in: &ink)
        var pavement = groundReceiver(ink, chasm: canyon?.bay)
        casts.drawGround(in: &pavement)
      } else { staticShadows(&ink, shadows: casts) }
      if let canyon {
        drawCurrent(context: &ink, canyon: canyon, visible: visible, sample: sample, scale: camera.scale, time: fxTime)
        drawBayGlints(context: &ink, canyon: canyon, visible: visible, sample: sample, scale: camera.scale, time: fxTime, wind: mood.wind)
        drawCanyonReceivers(context: &ink, canyon: canyon, plan: plan, lighting: lighting) } }
    if frame.directives.shroud { Weather.drawShroud(in: context, ground: staticPaths.ground, visible: visible, sky: voxelFrame.sky, time: fxTime) }
    drawBridgeApproaches(context: &context, visibleRect: visible)
    plate?.composite(in: &context, sink: hitSink)
    if !frame.directives.shroud, let canyon { drawChasmMist(context: &context, canyon: canyon, visibleRect: visible, sample: sample, travel: frame.cloudTravel) }
    queue.draw(context: &context, hitSink: hitSink, drawGroundShadows: false)
    context.sealMotion()
    drawConduits(&context, pass, trench: false)
    let skyStart = CityFrameProfiler.start()
    drawMoodSky(pass, world: &context, screen: &screen, titan: titanBounds)
    CityFrameProfiler.stop(.skyFX, skyStart)
    })
  }
  private static let decalInks: [(WorldField.DecalLevel, UInt32, Double)] = [
    (.scorch(false), 0x473532, 0.35), (.scorch(true), 0x382A2B, 0.46), (.rubble(false), 0x7B6E60, 0.35), (.rubble(true), 0x6F6255, 0.46),
    (.blight(false), 0x69563A, 0.34), (.blight(true), 0x75643B, 0.44), (.moss(false), 0x657745, 0.28), (.moss(true), 0x667D49, 0.40),
    (.infection(false), 0x789144, 0.48), (.infection(true), 0x355E38, 0.71), (.flood(false), 0x436F6B, 0.35), (.flood(true), 0x385F63, 0.45),
    (.wet(false), 0x435454, 0.31), (.wet(true), 0x3B494B, 0.40),
    (.gouge(1), 0x2B2C30, 0.66), (.gouge(2), 0x17181B, 0.78), (.gouge(3), 0x373437, 0.84),
    (.gouge(4), 0x2B2C30, 0.94), (.gouge(5), 0x211D22, 0.98)] +
    [UInt32(0x7A1420), 0x1F3A1C, 0xC98A2E, 0x1FB5A8].flatMap { ink in
      [(WorldField.DecalLevel.blood(ink, false), ink, 0.8), (.blood(ink, true), ink, 0.96)] }
  private func drawWorldDecals(_ ink: CanvasInk, field: WorldField, visible: CGRect, ordinal: UInt16, sample: CityPalette.Sample, z: CGFloat = 0) {
    guard let bucket = field.decals[ordinal] else { return }
    let shift = z * Iso.fz, view = visible.offsetBy(dx: 0, dy: shift), surface = shift == 0 ? ink : ink.translated(xy(0, -shift))
    for (level, color, opacity) in Self.decalInks { guard let (path, bounds) = bucket[level], view.intersects(bounds) else { continue }
      let pigment = nightified(cityRGB(Int(color)), sample: sample, attenuation: 0.78)
      surface.fill(path, with: .color(pigment.opacity(opacity)), style: FillStyle(antialiased: false)) } }
  // MARK: - Shared drawing primitives
  struct Model { let key: String, build: () -> CityVoxelStack
    init(_ key: String, _ build: @escaping () -> CityVoxelStack) { (self.key, self.build) = (key, build) }
    static func swift(_ beat: Int) -> Self { .init(Fantasy.dragonSwiftKey(beat: beat)) { Fantasy.dragonSwift(beat: beat) } }
    static func woodBird(_ beat: Int) -> Self { .init("kaiju.wood-bird.\(beat)") { Gulls.woodBird(beat: beat) } }
    static func gull(_ beat: Int) -> Self { .init(Gulls.keys[beat]) { Gulls.stack(beat: beat) } }
    static func wall(_ field: WorldField, _ i: Int, _ box: CityWorldBox, axis: Int, lo: Int, hi: Int, checkpoint: Bool) -> Self {
      let tier = field.barrierTier(i), crack = tier == 3 && field.sealed[i] < 240
      return .init("cordon.wall.\(axis).\(lo).\(hi).\(checkpoint).\(tier).\(crack)") { .sculpt { s in
        let w = Units.texels(axis == 0 ? box.maxY - box.minY : box.maxX - box.minX), h = Units.texels(box.maxZ - box.minZ)
        func strip(_ x: Int, _ z: Int, _ length: Int, _ thickness: Int, _ height: Int, _ color: UInt32) {
          if axis == 0 { s.box(x, -thickness / 2, z, length, thickness, height, color) }
          else { s.box(-thickness / 2, x, z, thickness, length, height, color) } }
        let a = lo == -8 ? lo + 5 : lo, b = hi == 8 ? hi - 5 : hi, yellow: UInt32 = checkpoint ? 0xFFA632 : 0xFFCE48
        strip(lo, 0, hi - lo, w, 5, 0x64666B); strip(lo, 5, hi - lo, w - 4, 3, 0x92928B)
        strip(a, 8, b - a, 8, h - 8, 0xB6B3A9)
        for x in [lo, b] where x == lo && a != lo || x == b && b != hi {
          strip(x, 7, 4, 6, h / 3, 0x7F796E); strip(x + 1, 8, 2, 2, h - 10, 0x563D32); strip(x + 2, 0, 3, w, 6, 0xA8A392) }
        if tier > 1 { strip(a, h - 9, b - a, 10, 7, 0x252B30)
          for x in stride(from: a, to: b - 7, by: 11) { for j in -1...1 { strip(x + 3 - abs(j) * 2, h - 7 + j * 2, 4, 12, 2, yellow) } } }
        if tier == 3 { strip(a, h - 2, b - a, 10, 2, 0xDA692D) }
        if crack { for j in 0..<4 { strip((lo + hi) / 2 - 2 + j % 2 * 2, h - 3 * (j + 1), 3, 12, 3, 0x403B37) } } } } }
    fileprivate func stamp(_ p: CGPoint, _ angle: Int, _ scale: CGFloat, _ field: Frame?) -> Stamp { .init(key, p, angle, scale, field) } }
  // A sprite can be retained; its queue is always borrowed.
  private struct Sprites { let field: Frame?, lighting: Light?, sink: HitSink?
    func put(_ queue: inout DrawQueue, _ entity: Entity, _ model: Model, at pivot: CGPoint? = nil, z: CGFloat? = nil, angle: Int = 0, scale: CGFloat = 1,
         nearby: Bool = true, lights: [CityPixelLight] = [], lightCenter: CGPoint? = nil, opacity: Double = 1,
         casts: Bool = true, receiver: String? = nil, silhouette: Model? = nil, ground: CGPoint? = nil, lift: Int = 0, hit: Entity? = nil,
         bodyVisible: Bool = true, before: CityLiveDraw? = nil, after: CityLiveDraw? = nil) {
      if let field, hit == nil, entity.hitTarget == nil, before == nil, after == nil, lights.isEmpty {
        let bounds = entity.projectedVisualBounds
        guard field.detail.visible(max(bounds.width, bounds.height)) else { return }
      }
      let point = pivot ?? entity.anchor.projected, elevation = z ?? entity.anchor.z, stamp = model.stamp(point, angle, scale, field), pick = stamp.pick(sink, hit)
      if casts, let lighting { let shadow = silhouette ?? model, shade = shadow.stamp(ground ?? point, angle, scale, field)
        queue.shadows.add(on: receiver) { shade.cast(in: $0.shaded(opacity), lighting: lighting, elevation: lift, build: shadow.build) } }
      queue.enqueue(entity) { [build = model.build] ctx in var ink = ctx.shaded(opacity)
        before?(&ink)
        if bodyVisible { stamp.paint(in: ink, z: elevation, center: lightCenter, lights: lights, nearby: nearby, pick: pick, build: build) }
        after?(&ink) } }
    // Suppress the queue's rectangular pick: the painted stamp supplies the actual hit mask.
    func masked(_ queue: inout DrawQueue, _ name: String, _ anchor: Anchor3D, box: WorldBox, target: CityHitTarget, model: Model, angle: Int = 0, scale: CGFloat = 1, nearby: Bool = true, opacity: Double = 1,
          casts: Bool = true, receiver: String? = nil, radius: CGFloat = 0, bounds: CGRect? = nil, before: CityLiveDraw? = nil, after: CityLiveDraw? = nil) {
      let depth = Entity(name, anchor, box: box, bounds: bounds)
      let hit = sink.map { _ in Entity(name, anchor, box: box, order: depth.sortKey, bounds: depth.depthBounds, target: target, radius: radius) }
      put(&queue, depth, model, angle: angle, scale: scale, nearby: nearby, opacity: opacity, casts: casts, receiver: receiver, hit: hit, before: before, after: after)
    }
    func bird(_ queue: inout DrawQueue, _ name: String, _ bird: CityWildlife.Bird, _ model: Model, _ scale: CGFloat, visual: CGRect? = nil) {
      let pose = bird.pose, at = pose.foot
      if let field {
        let h = Units.world(8) * scale
        switch field.detail.style(height: h) {
        case .hidden: return
        case .mark:
          let p = field.detail.pitch, a = at.projected, color = field.sky.surface(cityRGB(0x52473D), 1).color.opacity(bird.opacity * field.detail.opacity(height: h))
          queue.enqueue(.init(name, at, box: at.footprint(h, h))) { $0.paint(region(a.x - p, a.y - p, 2 * p, p), color) }
          return
        case .full: break
        }
      }
      let stack = CityStackLibrary.shared.model(model.key, build: model.build)
      let box = stack.worldBox(at: at.cityFoot, z: at.z, angle: pose.angle, scale: scale)
      put(&queue, .init(name, at, box: box, visual: visual), model, at: at.projected, angle: pose.angle, scale: scale, nearby: false, opacity: bird.opacity, casts: false) } }
  func outlineInk(_ sample: CityPalette.Sample) -> Color { nightified(Paint.ink, sample: sample).opacity(0.66) }
  private static func sky(_ sample: Day, _ atmosphere: CityAtmosphere) -> CityPixelLighting.Sky {
    CityVoxelCache.shared.sky(time: CityPixelLighting.Sky.epoch(sample), grade: atmosphere.grade,
                              peak: CityPixelLighting.Sky.peak(atmosphere.sunPeak))
  }
  func nightified(_ token: RGB, sample: CityPalette.Sample, attenuation: Double = 1) -> Color {
    (voxelFrame?.sky ?? Self.sky(sample, atmosphere)).surface(token, attenuation).color
  }
  private func enqueueExitPuff(_ queue: inout DrawQueue, _ plot: CityPlot, _ t: Double, hazard: Bool, opacity: Double) {
    let fade = reduceMotion ? 0.72 : min(1, t * 12) * (1 - t), spec = hazard ? Parcels.hazardSigh : Parcels.exitPuff
    let anchor = Anchor3D(plot.x + plot.w * 0.82, plot.y + plot.d * 0.84, surfaceZ(plot))
    queue.enqueue(.init(hazard ? "hazard-sigh-\(plot.id)" : "exit-puff-\(plot.id)", anchor, box: anchor.footprint(hazard ? 4.2 : 2.8, 3.8))) {
      spec.draw($0, at: anchor.xyz, t: t, strength: fade * 0.9 * opacity) } }
  struct PlazaFixture { enum Kind: String { case fountain, cart }
    let kind: Kind, radius, height: CGFloat
    func point(in plaza: CityPlaza) -> CGPoint { kind == .fountain ? xy(plaza.x, plaza.y) : plaza.cart } }
  static let plazaFixtures: [PlazaFixture] = [.init(kind: .fountain, radius: CityPlaza.fountainRadius, height: Fixture.fountain.height),
    .init(kind: .cart, radius: CityPlaza.cartRadius, height: Fixture.cart.height)]
  private func cafes(in visible: CGRect, lift: CGFloat, visit: (Int, CGPoint, [CGPoint], CGFloat) -> Void) { var index = 0
    for plot in scape.plots where (plot.facts.occupied) && ruinTier(for: plot)?.dark != true { for shop in plot.shops {
        defer { index += 1 }
        guard shop.kind == .cafe else { continue }
        let (table, patrons) = CityPlacementResolver.cafeSeating(for: shop), z = scape.groundZ(x: table.x, y: table.y)
        if visible.contains(Iso.project(table.x, table.y, z + lift)) { visit(index, table, patrons, z) } }
    } }
  private func plazaFixtures(in visible: CGRect, plots: [CityPlot], court: CGRect?, carts: Bool = true, visit: (Int, PlazaFixture, Anchor3D, CGPoint) -> Void) {
    for (i, plaza) in scape.plazas.enumerated() {
      let center = xy(plaza.x, plaza.y), z = scape.groundZ(x: plaza.x, y: plaza.y)
      if let plot = plots.first(where: { $0.footprint.contains(center) }), vacantLot(for: plot) != nil { continue }
      for fixture in Self.plazaFixtures where carts || fixture.kind != .cart { let at = Anchor3D(fixture.point(in: plaza), z), foot = at.projected
        if visible.contains(foot), court?.intersects(xy(at.x, at.y).citySquare(fixture.radius)) != true { visit(i, fixture, at, foot) } }
    } }
  private func enqueuePlazas(_ pass: Pass, into queue: inout DrawQueue) {
    let plan = pass.plan, time = pass.time, sample = pass.sample, load = pass.frame.vitals.allocationFraction, opacity = pass.opacity, celebration = pass.frame.directives.celebrationPulse
    plazaFixtures(in: plan.visibleRect.cityInset(-24), plots: plan.visiblePlots, court: pass.frame.fantasy.yellowKing?.footprint) { i, fixture, at, foot in
      let box = at.footprint(fixture.radius, fixture.height), entity = Entity("plaza-\(fixture.kind.rawValue)-\(i)", at, box: box), surface = receiver(x: at.x, y: at.y, z: at.z, plan: plan)
      let model: Model, shade: Model, angle: Int
      switch fixture.kind {
      case .fountain:
        let frame = Self.fountainFrame(beat: time, speed: 0.6 + 1.8 * load, phase: Double(i) * 0.45, reduceMotion: reduceMotion)
        (model, shade, angle) = (Self.fountain(frame, lit: sample.night >= Self.fountainGlowNight), Self.fountain(0), 0)
      case .cart:
        let frame = reduceMotion ? 0 : Int(time * 2.2 + Double(i)) & 3, bounce = reduceMotion || celebration == 0 ? 0 : Int((celebration * (0.5 + 0.5 * Motion.wave(time, hz: 7 / (2 * .pi), phase: Double(i) * 0.9)) * 6).rounded())
        model = Self.cart(frame, bounce: bounce, lit: sample.night >= Self.cafeCandleNight)
        (shade, angle) = (Self.cart(0), Self.cartAngle(plazaIndex: i)) }
      pass.sprites.put(&queue, entity, model, at: foot, angle: angle, opacity: opacity, receiver: surface, silhouette: shade) } } }
struct CityRenderPlan { let visibleRect: CGRect
  // Bodies, local lights and offscreen shadow casters use separate bounds.
  let visiblePlots: [CityPlot], lightPlots: [CityPlot], visibleForest: [Tree], visibleProps: [CityPlacementPlan.Prop]
  let shadowForest: [Tree], shadowProps: [CityPlacementPlan.Prop], band: ZoomBand
  nonisolated static func lightBounds(for bounds: CGRect) -> CGRect {
    let reach = (5 + CGFloat(Frame.maximumReceiverExtent)) * CGFloat(2).squareRoot(), rise = (CityRenderer.maxBuildingWorldHeight + Buildings.maximumCourseRise + 4) * Iso.fz
    var lit = bounds.insetBy(dx: -reach * Iso.s, dy: -reach * Iso.fy)
    lit.origin.y -= rise
    lit.size.height += rise
    return lit }
  private static let _last = CityRasterLocal<(layout: UUID, observation: UUID, plan: CityRenderPlan)?> { nil }
  private static var last: (layout: UUID, observation: UUID, plan: CityRenderPlan)? { get { _last.value } _modify { yield &_last.value } }
  init(scape: CityScape, staticPaths: CitySceneStaticPaths, camera: CityCamera, size: CGSize, band: ZoomBand) {
    let visibleRect = region(-camera.translation.width / camera.scale, -camera.translation.height / camera.scale, size.width / camera.scale, size.height / camera.scale)
    if let last = Self.last, last.layout == staticPaths.agentLayoutID, last.observation == scape.observationID,
       last.plan.visibleRect == visibleRect, last.plan.band == band { self = last.plan; return }
    self.visibleRect = visibleRect
    func plots(_ bounds: [String: CGRect], _ rect: CGRect) -> [CityPlot] { scape.sortedPlots.filter { bounds[$0.id, default: .null].intersects(rect) } }
    visiblePlots = plots(staticPaths.renderBoundsByPlotID, visibleRect.padded(12, 24 + Buildings.maximumCourseRise * Iso.fz))
    lightPlots = plots(staticPaths.lightBoundsByPlotID, visibleRect)
    self.visibleForest = staticPaths.forestIndices(intersecting: visibleRect).map { staticPaths.forest[$0] }
    self.visibleProps = staticPaths.propIndices(intersecting: visibleRect).map { staticPaths.placement.props[$0] }
    self.shadowForest = staticPaths.forestShadowIndices(intersecting: visibleRect).map { staticPaths.forest[$0] }
    self.shadowProps = staticPaths.propShadowIndices(intersecting: visibleRect).map { staticPaths.placement.props[$0] }
    self.band = band
    Self.last = (staticPaths.agentLayoutID, scape.observationID, self) } }
// MARK: - World materials and effects
extension CityRenderer {
  private func treeHit(_ tree: Tree, _ screen: CGRect, local: Tree? = nil, formal: Bool = false) -> CityHitTarget {
    let specimen = local ?? tree, z = (Iso.project(tree.x, tree.y).y - screen.midY) / Iso.fz
    return .tree(x: tree.x, y: tree.y, z: z, bloomingCherry: specimen.isBlooming(speciesKey: specimen.speciesKey(lollipop: formal))) }
  private func enqueueStaticWorld(_ pass: Pass, into queue: inout DrawQueue, sink hitSink: HitSink?) {
    let plan = pass.plan, sample = pass.sample, chasm = pass.chasm, lighting = pass.lighting, caster = pass.caster, keepout = chasm
    func cullForest(_ trees: [Tree], _ bounds: (Tree) -> CGRect) -> [Tree] { func permitted(_ tree: Tree) -> Bool {
        let p = xy(tree.x, tree.y)
        return keepout?.isWithin(1.5, of: p) != true && roadCondition?.permitsProp(p.citySquare(TreeModel.model(for: tree).trunkRadius(tree))) != false }
      var forest = keepout == nil && roadCondition == nil ? trees : trees.filter(permitted)
      for tree in Self.riverIslandTrees where bounds(tree).intersects(plan.visibleRect) && permitted(tree) { forest.append(tree) }
      return forest }
    let forest = cullForest(plan.visibleForest) { CitySceneStaticPaths.forestTreeProjectedBounds($0) }, shadowForest = cullForest(plan.shadowForest) { CitySceneStaticPaths.forestTreeShadowBounds($0) }
    queue.shadows.add { ctx in for tree in shadowForest where pass.painter.staticPaths.forestSurfaceZ(tree) == 0 { pass.caster.drawVoxelTreeShadow(context: &ctx, tree: tree, lollipop: false, z: 0) } }
    let shadows = queue.shadows, visible = plan.visibleRect, bodies = visible.cityInset(-8), interactive = hitSink != nil, detail = pass.opacity
    func enqueueTree(_ tree: Tree, z: CGFloat, forest: Bool, id: String = "", in queue: inout DrawQueue) {
      let model = TreeModel.model(for: tree), screen = model.visualBounds(tree, baseZ: z, includeWind: true)
      guard bodies.intersects(screen) else { return }
      // Only the trunk separates in depth, but the crown determines overlap.
      let box = Anchor3D(tree.x, tree.y, z).footprint(model.trunkRadius(tree), model.height(tree)), body = interactive ? model.visualBounds(tree).offsetBy(dx: 0, dy: -z * Iso.fz) : nil
      let target = body.map { treeHit(tree, $0) }
      queue.enqueue(.init(id: id, box: box, screenBounds: screen, projectedVisualBounds: body, hitTarget: target)) { ctx in
        if forest, z > 0, let surface = pass.painter.staticPaths.forestShadowReceiver(tree) { var shelf = ctx.clipped(surface)
          let pad = xy(tree.x, tree.y).citySquare(6)
          pass.field.drawPools(context: &shelf, receiver: .init(footprint: pad, elevation: z, material: .bedrock)) {
            pass.caster.drawVoxelTreeShadow(context: &$0, tree: tree, lollipop: false, z: z) } }
        var canopy = ctx
        if !forest {
          // Cut a local, stepped sightline through the leaves, never fade an entire tree.
          var openings = Path()
          for crew in pass.frame.directives.world.crews where crew.role == .military && crew.deployed {
            let point = crew.position(1).cityProjection
            guard screen.padded(9, 8).contains(point) else { continue }
            Grid.screen.addDisc(&openings, at: point.shifted(0, -4), rx: 5, ry: 7, fringe: true)
          }
          if !openings.isEmpty { canopy.clip(to: openings, style: FillStyle(antialiased: false), options: .inverse) }
        }
        pass.painter.drawVoxelTree(context: &canopy, tree: tree, lollipop: false, surfaceZ: z, wind: pass.wind) } }
    for plot in plan.visiblePlots where !plot.isCivic {
      let king = pass.frame.fantasy.yellowKing, court = king?.plotID == plot.id ? king?.footprint : nil, vacant = vacantLot(for: plot)
      let z = court == nil && power.wear(for: plot.id).footingsOnly ? 0 : Units.plotSlabHeight
      let trees = vacant == nil ? [] : CitySiteSuccession.trees(for: plot, green: power.sites[plot.id]?.green ?? 0)
      let slab = WorldBox(x: plot.x, y: plot.y, w: plot.w, d: plot.d, z1: vacant == nil ? z : CitySiteSuccession.vacantHeight)
      // Plot visibility includes tall roofs. Don't shade a podium entirely below the viewport.
      if bodies.intersects(slab.projectedBounds) {
        queue.enqueue(Entity(sortKey: Iso.sortKey(x: plot.x, y: plot.y, z: slab.minZ), box: slab, hitTarget: interactive ? .plot(plot.id) : nil, hitsProjectedBox: interactive)) { ink in
          if let vacant { pass.painter.drawVacantLot(&ink, plot, vacant)
            pass.painter.drawPlotDecals(ink, plot, pass, z: 0)
            if !trees.isEmpty { var ground = ink.clipped(plot.footprint.citySurface())
              for tree in trees { caster.drawVoxelTreeShadow(context: &ground, tree: tree, lollipop: false, z: 0) } } }
          else { pass.painter.drawPlotSlab(&ink, plot, pass, shadows: shadows, court: court) } } }
      for (i, tree) in trees.enumerated() { enqueueTree(tree, z: 0, forest: false, id: "succession.tree.\(plot.id).\(i)", in: &queue) }
      guard vacant == nil, !isSurveyed(plot.id) else { continue }
      for building in visiblePavilions(for: plot) {
        let pavilion = voxelPavilion(plot, building, sample), model = pavilion.plan, box = model.physicalBounds
        guard bodies.intersects(box.projectedBounds.cityInset(-8)) else { continue }
        switch model.form {
        case .shell, .rubble:
          enqueueRuin(&queue, model.id, footprint: box.footprint, floorZ: box.minZ, walls: model.solids, cold: ruinTier(for: plot) == nil, visible: bodies, target: interactive ? .plot(plot.id) : nil)
        case .intact, .scaffold:
          let body = interactive && pass.field.detail.overview ? box.projectedBounds : nil
          let entity = Entity(id: "pavilion.\(plot.id).\(model.id.slot)", box: box, screenBounds: box.projectedBounds.cityInset(-4), projectedVisualBounds: body, hitTarget: body.map { _ in .plot(plot.id) })
          queue.enqueue(entity) { pass.painter.drawPlotBuilding($0, plot, building, pass, hitSink: hitSink) } } }
      forEachPlotTree(plot, stage: densityStage(for: plot), court: court) { enqueueTree($0, z: z, forest: false, in: &queue) } }
    for tree in forest { enqueueTree(tree, z: staticPaths.forestSurfaceZ(tree), forest: true, in: &queue) }
    guard detail > 0 else { return }
    let lamp = Fixture.streetLamp, control = scape.trafficControl, feet = visible.cityInset(-8).union(visible.offsetBy(dx: 0, dy: lamp.height * Iso.fz + 8))
    let reach = CityLighting.castShadowMargin(height: lamp.height), lampView = feet.expanded(reach)
    var street: [(model: Model, foot: CGPoint, angle: Int)] = []
    func place(_ model: Model, _ at: Anchor3D, _ box: WorldBox, angle: Int = 0, pad: CGFloat = 3, light: CGPoint? = nil, after: CityLiveDraw? = nil) {
      let screen = box.projectedBounds.cityInset(-pad)
      guard bodies.intersects(screen) else { return }
      pass.sprites.put(&queue, .init(box: box, screenBounds: screen), model, at: at.projected, z: at.z, angle: angle, lightCenter: light, opacity: detail, casts: false, after: after) }
    for i in staticPaths.lampIndex.indices(intersecting: lampView) { let p = scape.lamps[i], point = xy(p.0, p.1)
      guard !isCivicRoadPoint(p, chasm: chasm),
         let fixture = lantern(at: point, lighting: lighting) else { continue }
      let foot = Anchor3D(point)
      street.append((fixture.model, foot.projected, fixture.angle))
      if feet.contains(staticPaths.lampFeet[i]) { place(fixture.model, foot, foot.footprint(lamp.width / 2, lamp.height), angle: fixture.angle, pad: 12, after: fixture.sparks) } }
    func permits(_ p: CGPoint, _ rect: CGRect, _ approach: Int, _ bounds: CGRect, _ height: CGFloat) -> Bool {
      guard !isCivicRoadPoint((p.x, p.y), chasm: chasm), roadCondition?.permitsProp(rect, attachedTo: control.approaches[approach].stopLine) != false else { return false }
      return bounds.expanded(CityLighting.castShadowMargin(height: height), by: 4).intersects(visible) }
    for post in staticPaths.placement.trafficSignals {
      let arm = post.armBox, mast = post.mastBox, at = Anchor3D(post.position), bounds = arm.projectedBounds.union(mast.projectedBounds)
      guard permits(post.position, post.footprint, post.approach, bounds, max(arm.maxZ, mast.maxZ)) else { continue }
      let n = post.armTexels, left = post.leftMounted, angle = post.angleStep, silhouette = Model("prop.signal.\(n).\(left)") { Props.signalSilhouette(armTexels: n).reflectingY(left) }
      street.append((silhouette, at.projected, angle))
      guard bounds.intersects(bodies) else { continue }
      let aspect = control.aspect(forApproach: post.approach, at: pass.date), head = Model("prop.signal.arm.\(n).\(aspect).\(left)") { Props.signalArm(armTexels: n, aspect: aspect).reflectingY(left) }
      place(.init("prop.signal.mast", Props.signalMast), at, mast, angle: angle)
      place(head, at, arm, angle: angle, light: Anchor3D(post.world(CGFloat(n) / 2, 0)).projected) }
    for post in staticPaths.placement.stopSigns { let box = post.worldBox, bounds = box.projectedBounds
      guard permits(post.position, post.footprint, post.approach, bounds, box.maxZ) else { continue }
      let at = Anchor3D(post.position), model = Model("prop.stop", Props.stopSign)
      street.append((model, at.projected, post.angleStep))
      place(model, at, box, angle: post.angleStep) }
    // Ground casts share one pass; a signal's arm and mast sort separately above it.
    shadows.add { [street] ink in var shade = ink.shaded(detail)
      for (model, foot, angle) in street { pass.caster.drawVoxelShadow(context: &shade, key: model.key, at: foot, angle: angle, build: model.build) } }
    func scenery(_ props: [CityPlacementPlan.Prop], _ visit: (CityPlacementPlan.Prop, String?) -> Void) { for prop in props where !isCivicRoadPoint((prop.x, prop.y), chasm: chasm) {
        guard roadCondition?.permitsProp(prop.rotatedFootprintRect, attachedTo: prop.roadAnchor) != false else { continue }
        let plot = receivingPlot(x: prop.x, y: prop.y, z: prop.z, plan: plan)
        if let plot, power.wear(for: plot.id).shellLost || vacantLot(for: plot) != nil { continue }
        if pass.frame.fantasy.yellowKing?.footprint.intersects(prop.rotatedFootprintRect) == true { continue }
        visit(prop, plot?.id) } }
    scenery(plan.shadowProps) { prop, id in if id == nil, prop.z >= Units.plotSlabHeight, scape.sortedPlots.contains(where: { plot in
        !plot.isCivic && prop.x >= plot.x && prop.x < plot.x + plot.w && prop.y >= plot.y && prop.y < plot.y + plot.d
      }) { return }
      let model = furniture(prop), foot = Iso.project(prop.x, prop.y, prop.z)
      shadows.add(on: id) { [angle = prop.angleStep] ink in var shade = ink.shaded(detail)
        pass.caster.drawVoxelShadow(context: &shade, key: model.key, at: foot, angle: angle, build: model.build) } }
    scenery(plan.visibleProps) { prop, _ in place(furniture(prop), .init(prop.x, prop.y, prop.z), prop.worldBox, angle: prop.angleStep, pad: 6) } }
  func densityStage(for plot: CityPlot) -> Int { densityStages[plot.id] ?? 0 }
  func vacantLot(for plot: CityPlot) -> Wear? {
    guard !plot.isCivic, !rebuilding(plot.id), worldSnapshot?.craters[plot.id] == nil, power.sites[plot.id]?.reclaimed == true else { return nil }
    return power.wear(for: plot.id) }
  private func forEachPlotTree(_ plot: CityPlot, stage: Int, court: CGRect?, _ visit: (Tree) -> Void) {
    for tree in plot.trees where CityDensity.isRevealed(tree.revealStage, at: stage) && court?.intersects(xy(tree.x, tree.y).citySquare(TreeModel.model(for: tree).canopyRadius(tree))) != true {
      visit(tree) } }
  private func drawVacantLot(_ ink: inout CanvasInk, _ plot: CityPlot, _ wear: Wear) {
    let scale = CitySiteSuccession.scale, w = Units.texels(plot.w / scale), d = Units.texels(plot.d / scale), seed = cityStableByteHash(plot.id) & 3
    let site = power.sites[plot.id], growth = CitySiteSuccession.Growth(site?.green ?? 0, area: w * d)
    // Cross-fade the two cached foundation meshes as the cold slab settles.
    let settling = Curve.ss(0.5, 1.5, (site?.downFor ?? 0) / LadderKit(.down).tau)
    func slab(_ down: Bool, _ weight: Double) { guard weight > 0 else { return }
      var layer = ink.shaded(weight)
      drawVoxel(context: &layer, key: "site.vacant.\(w).\(d).\(wear.wearByte).\(down).\(seed).\(growth.weeds).\(growth.moss).\(growth.saplings)", at: Iso.project(plot.x, plot.y),
                scale: scale, nearbyLights: false, snow: plotSnow(plot.id)) { CitySiteSuccession.vacant(width: w, depth: d, wear: wear, down: down, variant: seed, growth: growth) } }
    slab(false, 1 - settling); slab(true, settling) }
  func visiblePavilions(for plot: CityPlot) -> [BuildingSpec] {
    guard !power.wear(for: plot.id).footingsOnly, vacantLot(for: plot) == nil, !isSurveyed(plot.id) else { return [] }
    // Healthy sites share the installed array across lighting, shadows and
    // walls. Only a missing plan (e.g. a cleared court) needs a filtered copy.
    guard worldSnapshot != nil else { return plot.buildings }
    func installed(_ slot: Int) -> Bool { buildingPlans[.init(plotID: plot.id, slot: slot)] != nil }
    guard let missing = plot.buildings.indices.first(where: { !installed($0) }) else { return plot.buildings }
    var result = Array(plot.buildings.prefix(missing))
    for slot in plot.buildings.indices.dropFirst(missing + 1) where installed(slot) { result.append(plot.buildings[slot]) }
    return result }
  func drawnBuildingSolids(for plot: CityPlot) -> [CityWorldBox] {
    if plot.isCivic { return civicPlan(for: plot)?.masses.flatMap(\.solids) ?? [] }
    let sample = voxelFrame?.sample ?? CityPalette.sample(t: 0.5)
    return visiblePavilions(for: plot).flatMap { voxelPavilion(plot, $0, sample).plan.solids } }
  private func ruinWall(_ context: inout CanvasInk, _ box: CityWorldBox, cold: Bool, street: CGRect? = nil, snow: UInt8 = 0) {
    let foot = xy(box.minX, box.minY), variant = (Units.texels(box.minX) &* 7 &+ Units.texels(box.minY) &* 13) & (CityVoxelRuins.wallVariants - 1)
    let key = "shell.wall.\(Units.texels(box.maxX - box.minX)).\(Units.texels(box.maxY - box.minY)).\(Units.texels(box.maxZ - box.minZ)).\(cold).\(variant)"
    if let lighting = shadowLighting {
      guard lighting.shadowOpacity > 0 else { return }
      let anchor = street == nil ? Iso.project(foot, box.minZ) : Self.pavementCastAnchor(foot.cityProjection, height: box.minZ, geometry: lighting.geometryKey)
      var cast = context.shaded(lighting.shadowOpacity)
      drawVoxelShadow(context: &cast, key: key, at: anchor, layer: .opaqueCast, minimumStride: 2, visibleRect: street) { CityVoxelRuins.wall(box, cold: cold, variant: variant) }
    } else { drawVoxel(context: &context, key: key, at: Iso.project(foot, box.minZ), surfaceZ: box.minZ, snow: snow) { CityVoxelRuins.wall(box, cold: cold, variant: variant) } } }
  private func enqueueRuin(_ queue: inout DrawQueue, _ id: BuildingID, footprint: CGRect, floorZ: CGFloat,
                           walls: [CityWorldBox], cold: Bool, visible: CGRect, target: CityHitTarget?, part: Int = 0,
                           transform: CGAffineTransform = .identity) {
    guard !footprint.isNull else { return }
    // Paving is a receiver, not a volume that can occlude someone standing in the courtyard.
    let floor = footprint.cityBox(floorZ, floorZ), seed = UInt32(truncatingIfNeeded: cityStableByteHash(id.plotID) &+ id.slot &+ part), prefix = "ruin.\(id.plotID).\(id.slot).\(part)"
    let snow = plotSnow(id.plotID)
    if visible.intersects(floor.projectedBounds) {
      queue.enqueue(Entity(id: prefix, sortKey: Iso.sortKey(x: floor.minX, y: floor.minY, z: floor.minZ), box: floor, hitTarget: target, hitsProjectedBox: target != nil)) { [self] ctx in
        var ink = ctx
        ink.concatenate(transform)
        let at = Iso.project(xy(footprint.minX, footprint.minY), floorZ)
        drawVoxel(context: &ink, key: "\(prefix).floor.\(Units.texels(footprint.width)).\(Units.texels(footprint.height))", at: at, surfaceZ: floorZ, snow: snow) {
          CityVoxelRuins.floor(footprint, seed: seed) } } }
    for (i, wall) in walls.enumerated() where visible.intersects(wall.projectedBounds) {
      queue.enqueue(Entity(id: "\(prefix).wall.\(i)", box: wall, hitTarget: target, hitsProjectedBox: target != nil)) { [self] in
        var ink = $0
        ink.concatenate(transform)
        // Broken courses shed most of their snow. A ruin stays darker than the living city in any season.
        ruinWall(&ink, wall, cold: cold, snow: snow / 3) } } }
  private func pavilionIndex(_ plot: CityPlot) -> BuildingPlan.PavilionIndex? { let id = BuildingID(plotID: plot.id, slot: 0)
    return buildingPlans[id].flatMap { $0.id == id ? $0.index : nil } }
  private func pavilionSlot(_ plot: CityPlot, _ building: BuildingSpec) -> Int { pavilionIndex(plot)?.slot(for: building) ?? plot.buildings.firstIndex(of: building) ?? 0 }
  private func pavilionRoof(_ plot: CityPlot, _ building: BuildingSpec) -> Anchor3D {
    let slot = pavilionSlot(plot, building), plan = buildingPlans[.init(plotID: plot.id, slot: slot)]
    let design = plan?.pavilion?.design ?? Buildings.Design(plot: plot, building: building, slot: slot, construction: false)
    if design.course > 0, let roof = plan?.roofSockets.first { return roof.anchor }
    return Anchor3D(Buildings.origin(plot: plot, building: building)).offset(texels: design.roofPeak(on: design.top(building: building))) }
  func eraHost(for plot: CityPlot) -> BuildingSpec? {
    guard power.wear(for: plot.id) < 0.10, vacantLot(for: plot) == nil, !rebuilding(plot.id) else { return nil }
    if let index = pavilionIndex(plot) { return index.eraHost.map { plot.buildings[$0] } }
    return plot.buildings.max { $0.h < $1.h } }
  nonisolated static let maxBuildingWorldHeight: CGFloat = 20
  func isSurveyed(_ id: String) -> Bool { worldSnapshot?.plots[id]?.life == .surveyed }
  func rebuilding(_ id: String) -> Bool { let life = worldSnapshot?.plots[id]?.life
    return life == .surveyed || life == .foundations }
  func civicCollapsed(_ plot: CityPlot) -> Bool {
    guard !isSurveyed(plot.id) else { return false }
    let plan = plot.isCivic ? civicPlan(for: plot) : buildingPlans[.init(plotID: plot.id, slot: 0)]
    switch plan?.form {
    case .shell?, .rubble?: return true
    default: return false } }
  func civicPlan(for plot: CityPlot) -> BuildingPlan? { guard plot.isCivic, !isSurveyed(plot.id) else { return nil }
    if let plan = buildingPlans[.init(plotID: plot.id, slot: 0)] {
      if plan.matches(civicPlot: plot) { return plan }
    } else if worldSnapshot != nil { return nil }
    let pose = sitePose(for: plot)
    return Civic.plan(for: plot, condition: .init(ruin: ruinTier(for: plot), decay: power.wear(for: plot.id), deckZ: pose.deckZ, crashed: pose.wreck > 0.5)) }
  private func drawConstructionProps(_ context: inout CanvasInk, _ plot: CityPlot, _ building: BuildingSpec) {
    let x = plot.x + building.ox, y = plot.y + building.oy, z = Units.plotSlabHeight, pallet = Fixture.loadingPallet
    let px = min(x + building.bw + 0.95, plot.x + plot.w - pallet.length / 2), py = y + building.bd * 0.35
    drawVoxel(context: &context, key: "prop.loading-pallet", at: Iso.project(px, py, z), surfaceZ: z) { Props.loadingPallet() }
    let foot = Units.world(Props.constructionCraneFoot), gap = foot / 2 + 0.26, slab = plot.footprint, u = x + building.bw * 0.82, v = y + building.bd * 0.82
    for side in 0..<4 {
      let cx = side == 0 ? x + building.bw + gap : side == 2 ? x - gap : u, cy = side == 1 ? y + building.bd + gap : side == 3 ? y - gap : v, footprint = region(cx - foot / 2, cy - foot / 2, foot, foot)
      guard slab.contains(footprint), staticPaths.occupancy.isClear(rect: footprint, clearances: Self.hammererBlockers) else { continue }
      return drawVoxel(context: &context, key: "prop.crane.voxel", at: Iso.project(cx, cy, z), angle: ((side + 2) % 4) * 4, surfaceZ: z, build: Props.constructionCrane) } }
  static let hammererBlockers: [WorldSpace.Statics.Tag: CGFloat] = [.building: 0.2, .shop: 0.25, .tree: 0.2, .lamp: 0.2, .prop: 0.2, .fixture: 0.2, .parkedCar: 0.2, .activity: 0.2, .road: 0.1]
  static func civicCourt(plot: CityPlot, snapshot: WorldSnapshot?, crashed: Bool = false, wear: Wear = 0,
                         intact: (() -> Model)? = nil) -> (trees: [Tree], fountain: Model?) {
    let damaged = crashed || snapshot?.craters[plot.id] != nil, trees = damaged ? [] : plot.trees
    guard plot.civicArchetype.hasCourt, snapshot?.plots[plot.id]?.life != .surveyed else { return (trees, nil) }
    if damaged { return (trees, Model("civic.fountain.broken.\(wear.wearByte)") { Props.brokenIslandFountain(wear: wear) }) }
    return (trees, intact?() ?? fountain(0)) }
  func enqueueVoxelCivicPlot(queue: inout CityLiveQueue, plot: CityPlot, sample: CityPalette.Sample, caster: CityRenderer,
    wind: TreeWind, cpuLoad: Double, visible: CGRect, clearCourt: Bool, hitSink: CitySceneHitSink?) {
    let type = plot.civicArchetype, time = wind.beat, pose = sitePose(for: plot), crashed = pose.wreck > 0.5
    let civic = civicPlan(for: plot), cleared = civic == nil, hallCollapsed = civicCollapsed(plot), working = pose.powered && !hallCollapsed && !rebuilding(plot.id)
    let slabZ = pose.deckZ, offset = xy((plot.x - plot.y) * Iso.s, (plot.x + plot.y) * Iso.fy), islandID = "island.\(plot.id)"
    let decay = power.wear(for: plot.id), interactive = hitSink != nil, target: CityHitTarget? = interactive ? .civicIsland(plot.id) : nil
    let failure = power.failure(plot.id)
    let civicWord = AccretionWord(axes: voxelFrame?.directives.sites[plot.id]?.axes ?? .zero)
    let detail = voxelFrame?.detail.fittings ?? 1
    let ownPennant = working && telemetry?[plot.id]?.isOwn == true && decay < 0.10
    let (trees, fountain) = Self.civicCourt(plot: plot, snapshot: worldSnapshot, crashed: crashed, wear: decay) {
      let load = working ? Curve.unit(cpuLoad) : 0, frame = Self.fountainFrame(beat: time, speed: 0.35 + 2.15 * load, phase: 0, reduceMotion: reduceMotion)
      return Self.fountain(frame, lit: sample.night >= Self.fountainGlowNight, pressure: Int((load * 2).rounded()), water: load > 0) }
    let fixture: (name: String, point: CGPoint, size: Units.Extent, model: Model)?
    if let fountain, !clearCourt, !power.economy(plot.id).dark { fixture = ("fountain", Self.civicFountainCenter, Fixture.fountain, fountain) }
    else if working && type == .workshop && decay < 0.10 && !power.economy(plot.id).dark { fixture = ("rack", Civic.workshopRackSpot, Fixture.serverRack, Model("prop.server-rack", Props.serverRack)) }
    else { fixture = nil }
    let deckShear = tiltShear(pose, plot.middle), shadows = queue.shadows
    func deckContext(_ ink: CanvasInk) -> CanvasInk {
      var context = ink
      if pose.tilt != .zero { context.concatenate(deckShear) }
      return context.translated(offset.shifted(0, -slabZ * Iso.fz)) }
    func box(_ r: CGRect, height: CGFloat) -> WorldBox { .init(x: plot.x + r.minX, y: plot.y + r.minY, w: r.width, d: r.height, z0: slabZ, z1: slabZ + height) }
    func localTree(_ tree: Tree) -> Tree { Tree(x: tree.x - plot.x, y: tree.y - plot.y, size: tree.size) }
    let relic = crashed && !decay.footingsOnly ? IslandRelic(plot: plot) : nil
    func paintRelic(_ context: inout CityInk, _ relic: IslandRelic, cast: Bool) {
      let kind = plot.civicLandform.kind, key = "island.relic.\(kind.rawValue).\(relic.order).\(Units.texels(relic.radius))", at = relic.center.cityProjection
      if cast { return caster.drawVoxelShadow(context: &context, key: key, at: at) { Civic.relic(kind, relic) } }
      drawVoxel(context: &context, key: key, at: at, snow: plotSnow(plot.id) / 3) { Civic.relic(kind, relic) } }
    func paintFixture(_ context: inout CityInk, cast: Bool) { guard let (name, point, _, model) = fixture else { return }
      if cast { return caster.drawVoxelShadow(context: &context, key: model.key, at: point.cityProjection, build: model.build) }
      drawVoxel(context: &context, key: model.key, at: point.cityProjection, build: model.build)
      if name == "fountain" { DrawQueue.courtAudit?(plot.id, hallCollapsed, model.key, civicLampCount(plot, sample, powered: pose.powered)) }
      else { rackLEDs(&context, x: point.x, y: point.y, load: cpuLoad, time: time) } }
    let islandBox = pose.islandBox, bodyScreen = islandBox.projectedBounds.padded(14, 18), islandScreen = bodyScreen.union(pose.site.sweptBounds.projectedBounds)
    if visible.intersects(islandScreen) {
      queue.enqueue(Entity(id: islandID, sortKey: Iso.sortKey(x: plot.x, y: plot.y, z: pose.deckZ), box: islandBox, screenBounds: islandScreen, projectedVisualBounds: bodyScreen,
                     hitTarget: target, hitsProjectedBox: interactive)) { [self] ctx in
        var ground = ctx
        drawCivicIsland(context: &ground, plot: plot, pose: pose, sample: sample, time: time, load: cpuLoad)
        guard let field = voxelFrame else { return }
        let deck = LightReceiver(footprint: pose.site.footprint, elevation: slabZ, material: .deck), tiles = field.directives.world.field
        if !crashed && !cleared { drawSuccession(context: &ground, plot: plot, z: slabZ, wear: decay, site: power.sites[plot.id]) }
        let clip = plot.civicLandform.deckClip.applying(.init(translationX: offset.x, y: offset.y - slabZ * Iso.fz))
        var lit = ground.clipped(clip)
        if !tiles.decals.isEmpty, let ordinal = tiles.ordinal[plot.id], tiles.decals[ordinal] != nil {
          drawWorldDecals(lit, field: tiles, visible: visible, ordinal: ordinal, sample: sample, z: slabZ)
          DrawQueue.decalAudit?(plot.id, ordinal) }
        guard let civic else { return }
        field.drawPools(context: &lit, receiver: deck) { ink in
          // The island receiver already includes the deck transform.
          var receiver = ink.translated(offset.shifted(0, -slabZ * Iso.fz))
          for (index, mass) in civic.masses.enumerated() where !mass.footprint.isNull { switch mass.form {
            case .shell, .rubble:
              for wall in mass.solids { caster.ruinWall(&ink, wall, cold: crashed || ruinTier(for: plot) == nil) }
            case .intact, .scaffold:
              caster.drawVoxelCivicMass(&receiver, plot, sample, shadow: true, index: index, mass: mass, look: civic.look, accretion: civicWord) } }
          for tree in trees { caster.drawVoxelTreeShadow(context: &receiver, tree: localTree(tree), lollipop: tree.y >= plot.y + 12, z: 0) }
          if let relic { paintRelic(&receiver, relic, cast: true) }
          paintFixture(&receiver, cast: true) }
        var contacts = ctx.clipped(clip.applying(deckShear))
        clipCanyonDepth(&contacts)
        shadows.drawSurface(plot.id, in: &contacts)
      } }
    guard let civic else { return }
    func part(_ name: String, _ box: CityWorldBox, bounds: CGRect? = nil, target: CityHitTarget? = nil, projected: Bool = false,
         finish: ((inout CityInk, inout CityInk) -> Void)? = nil, paint: @escaping CityLiveDraw) {
      let entity = Entity(id: "\(islandID).\(name)", box: box, screenBounds: bounds, hitTarget: target, hitsProjectedBox: projected && interactive)
      queue.enqueue(entity) { [self] world in
        var receiver = world
        if slabZ < 0 { clipCanyonDepth(&receiver) }
        var body = deckContext(receiver)
        Stack.withHeroLightOriginOffset(offset, worldZ: slabZ) { paint(&body) }
        finish?(&body, &world) } }
    for (index, mass) in civic.masses.enumerated() {
      switch mass.form {
      case .shell, .rubble:
        enqueueRuin(&queue, civic.id, footprint: mass.footprint, floorZ: slabZ, walls: mass.solids, cold: crashed || ruinTier(for: plot) == nil, visible: visible, target: target, part: index, transform: deckShear)
      case .intact, .scaffold:
        guard let shape = mass.bounds else { continue }
        let bounds = shape.offsetBy(dx: 0, dy: 0, dz: slabZ - shape.minZ)
        guard visible.intersects(bounds.projectedBounds.padded(12, 8)) else { continue }
        let civicPart = mass.civicPart ?? Civic.untaggedPart(at: index, for: plot), silo = civicPart == .silo
        let wing: Int?
        if case .hall(let hall)? = civicPart, type.halls.indices.contains(hall) { wing = hall } else { wing = nil }
        part(silo ? "silo" : "hall.\(wing ?? index)", bounds, bounds: bounds.projectedBounds.padded(12, 8), target: target, projected: true, finish: { _, ctx in
          if working, let failure, wing == 0, let peak = type.halls.max(by: { $0.roofH < $1.roofH }) {
            let roof = Anchor3D(plot.x + peak.footprint.midX, plot.y + peak.footprint.midY, slabZ + peak.roofH)
            drawRoofEvent(ctx, at: roof, failure: failure) }
        }) { body in
          drawVoxelCivicMass(&body, plot, sample, shadow: false, index: index, mass: mass, look: civic.look, accretion: civicWord)
          if let wing, let entrance = Civic.storefront(type, mass: wing) {
            drawStorefront(&body, plot, entrance, origin: .zero)
          }
          if silo && ownPennant { let pivot = Civic.siloPivot(type), roof = Anchor3D(pivot.x, pivot.y, type.silo.roofH - 0.12)
            var pennant = body.shaded(detail); drawOwnPennant(&pennant, plot, roof: roof, stalled: false)
            hitSink?.recordRoofProp(.ownPennant, plotID: plot.id, at: .init(x: plot.x + roof.x, y: plot.y + roof.y, z: slabZ + roof.z)) } } } }
    for (index, tree) in trees.enumerated() { let formal = tree.y >= plot.y + 12, local = localTree(tree), model = TreeModel.model(for: local, lollipop: formal)
      let treeBox = Anchor3D(tree.x, tree.y, slabZ).footprint(model.trunkRadius(local), model.height(local))
      let screen = model.visualBounds(local, baseZ: slabZ, includeWind: true).offsetBy(dx: offset.x, dy: offset.y)
      guard visible.intersects(screen) else { continue }
      let treeTarget = interactive ? treeHit(tree, screen, local: local, formal: formal) : nil
      part("tree.\(index)", treeBox, bounds: screen, target: treeTarget) { body in drawVoxelTree(context: &body, tree: local, lollipop: formal, wind: wind) } }
    if let relic { let prop = box(relic.rect, height: IslandRelic.height)
      part("relic", prop, bounds: prop.projectedBounds.cityInset(-6), target: target, projected: true) { paintRelic(&$0, relic, cast: false) } }
    if let fixture { let size = fixture.size, prop = box(fixture.point.centered(size.length, size.width), height: size.height), bounds = prop.projectedBounds.cityInset(-6)
      if visible.intersects(bounds) { part(fixture.name, prop, bounds: bounds) { paintFixture(&$0, cast: false) } } } }
  private func rackLEDs(_ context: inout CanvasInk, x: CGFloat, y: CGFloat, load: Double, time: TimeInterval) { let texels = CityScale.groundTexelsPerWorldUnit, pitch = Iso.s / texels
    for row in 0..<5 { let level = min(1, max(0, load * 5 - Double(row)))
      guard level > 0 else { break }
      let pulse = reduceMotion ? 0.86 : 0.75 + 0.25 * Motion.wave(time, hz: (3.5 + 8 * load) / (2 * .pi), phase: Double(row) * 2.7), point = Iso.project(x + 4 / texels, y + 11 / texels, CGFloat(6 + row * 5) / texels)
      let color = row == 1 ? Paint.marigold.color : tint(0.50, 1, 0.83), alpha = (0.3 + 0.7 * level) * pulse
      context.paint(point.centered(pitch * 4, pitch * 2.4), color.opacity(alpha * 0.24))
      context.paint(point.centered(pitch * 2, pitch), color.opacity(alpha)) } }
  /// The slab and street are separate shadow receivers.
  private func drawPlotDecals(_ ink: CanvasInk, _ plot: CityPlot, _ pass: Pass, z: CGFloat) {
    let field = pass.field.directives.world.field
    guard !field.decals.isEmpty, let ordinal = field.ordinal[plot.id], field.decals[ordinal] != nil else { return }
    drawWorldDecals(ink.clipped(plot.footprint.citySurface(at: z)), field: field, visible: pass.visible, ordinal: ordinal, sample: pass.sample, z: z) }
  private func drawPlotSlab(_ context: inout CanvasInk, _ plot: CityPlot, _ pass: Pass, shadows: CitySurfaceShadows, court: CGRect?) {
    let sample = pass.sample, caster = pass.caster, decay = power.wear(for: plot.id), stage = densityStage(for: plot)
    func treeCasts(_ ink: inout CanvasInk, _ z: CGFloat) { forEachPlotTree(plot, stage: stage, court: court) { caster.drawVoxelTreeShadow(context: &ink, tree: $0, lollipop: false, z: z) } }
    if decay.footingsOnly, court == nil { drawPlotDecals(context, plot, pass, z: 0)
      var meadow = context.clipped(plot.footprint.citySurface())
      return treeCasts(&meadow, 0) }
    let tier = ruinTier(for: plot), cleared = isSurveyed(plot.id), ruined = court != nil || tier?.dark == true || decay.shellLost || worldSnapshot?.craters[plot.id] != nil
    let slabZ = Units.plotSlabHeight, w = Units.texels(plot.w), d = Units.texels(plot.d), h = Units.texels(slabZ), detailed = !ruined && !cleared
    let economy = detailed ? power.economy(plot.id) : .none
    decal(context, "plot.podium.\(w).\(d).\(h).\(ruined).\(detailed)" + economy.key, Iso.project(plot.x, plot.y), snow: plotSnow(plot.id)) {
      Stack.sculpt(Props.plotPodium(width: w, depth: d, height: h, ruined: ruined, detailed: detailed)) {
        $0.tenancy(economy, ground: true)
      }
    }
    drawVerge(context, plot.footprint, slabZ, economy: economy)
    if !cleared, let ruin = court != nil ? .collapsed : tier, court != nil || ruin.dark && decay < 0.25 {
      drawRuinPodium(&context, plot: plot, z: slabZ, tier: ruin, sample: sample) }
    let plazaTop = plot.footprint.citySurface(at: slabZ)
    guard pass.visible.cityInset(-1).intersects(plazaTop.boundingRect) else { return }
    var receiver = context.clipped(plazaTop)
    drawPlotDecals(context, plot, pass, z: slabZ)
    if cleared { return }
    let ufo = pass.frame.ufo
    if ufo.visible, ufo.beam > 0, plot.footprint.contains(ufo.worldCenter) {
      drawCourtWind(&receiver, center: plot.leaseCourt, ufo: ufo, time: pass.time, sample: sample) }
    let surface = LightReceiver(footprint: plot.footprint, elevation: slabZ, material: .podium)
    func cast(_ ctx: inout CanvasInk) { shadows.drawSurface(plot.id, in: &ctx)
      for building in visiblePavilions(for: plot) {
        let pavilion = voxelPavilion(plot, building, sample), box = pavilion.plan.physicalBounds
        let reach = pass.lighting.shadowOpacity > 0 ? CityLighting.castShadowMargin(height: box.maxZ) : .zero
        guard pass.visible.cityInset(-8).intersects(box.projectedBounds.expanded(reach)) else { continue }
        switch pavilion.plan.form {
        case .shell, .rubble:
          for wall in pavilion.plan.solids { caster.ruinWall(&ctx, wall, cold: ruinTier(for: plot) == nil) }
        case .intact, .scaffold: caster.drawVoxelPavilion(&ctx, plot, building, pavilion) } }
      treeCasts(&ctx, slabZ) }
    pass.field.drawPools(context: &receiver, receiver: surface, shadows: cast) }
  private func drawPlotStreetShadows(_ context: CanvasInk, _ pass: Pass) {
    let lighting = pass.lighting, sample = pass.sample, plan = pass.plan, caster = pass.caster
    guard lighting.shadowOpacity > 0 else { return }
    let slabZ = Units.plotSlabHeight, visible = pass.visible, reach = Self.pavementCastAnchor(.zero, height: Self.maxBuildingWorldHeight + Buildings.maximumCourseRise + slabZ + 10, geometry: lighting.geometryKey)
    let casterRect = visible.union(visible.offsetBy(dx: -reach.x, dy: -reach.y)).cityInset(-3), streetRect = visible.cityInset(-1)
    var street = context, pads = Path()
    for plot in plan.visiblePlots where !plot.isCivic && vacantLot(for: plot) == nil && !power.wear(for: plot.id).footingsOnly { pads.citySurface(plot.footprint) }
    if !pads.isEmpty { street.clip(to: pads, options: .inverse) }
    let casterCandidates = casterRect.padded(0, Buildings.maximumCourseRise * Iso.fz)
    for plot in scape.sortedPlots where !plot.isCivic && staticPaths.renderBoundsByPlotID[plot.id, default: .null].intersects(casterCandidates) {
      for building in visiblePavilions(for: plot) {
        let pavilion = voxelPavilion(plot, building, sample)
        guard casterRect.intersects(pavilion.plan.physicalBounds.projectedBounds.cityInset(-8)) else { continue }
        switch pavilion.plan.form {
        case .shell, .rubble:
          for wall in pavilion.plan.solids { caster.ruinWall(&street, wall, cold: ruinTier(for: plot) == nil, street: streetRect) }
        case .intact, .scaffold: caster.drawPavilionCast(&street, plot, building, pavilion, lighting: lighting, streetRect: streetRect) } } } }
  private func drawPlotBuilding(_ parent: CanvasInk, _ plot: CityPlot, _ building: BuildingSpec, _ pass: Pass, hitSink: HitSink?) {
    let sample = pass.sample, decay = power.wear(for: plot.id)
    var context = parent
    let pavilion = voxelPavilion(plot, building, sample)
    drawVoxelPavilion(&context, plot, building, pavilion, hitSink: pass.field.detail.overview ? nil : hitSink)
    if case .intact = pavilion.plan.form, pavilion.plan.id.slot == 0 {
      drawStorefront(&context, plot, pavilion.design.storefront, origin: Buildings.origin(plot: plot, building: building))
    }
    if pavilion.telemetryRoof, let block = telemetry?[plot.id], block.isOwn || block.freeingSoonSeconds != nil {
      drawTelemetryRoof(&context, plot, building, pavilion, block: block, hitSink: hitSink) }
    // A physical collapse has field-driven flames. Only scheduler ruins use a symbolic vent.
    if let tier = pavilion.activity.ruin { if shadowLighting == nil, decay < 0.10, ruinTier(for: plot) != nil {
        let design = pavilion.design, origin = Buildings.origin(plot: plot, building: building)
        let mouth: Anchor3D
        if tier == .abandoned { let span = pavilion.complete ? design.top(building: building) : Buildings.stalledRoof(design, building: building, height: pavilion.height)
          mouth = .init(origin.x + Units.world(span.x + span.w / 5), origin.y + Units.world(span.y + span.d + 5), Units.world(span.z - 4)) } else {
          let local = tier == .collapsed ? Buildings.collapse(design: design, height: pavilion.height).ashMouth : Buildings.warningVent(
              design: design, building: building, height: pavilion.height, complete: pavilion.complete, layout: pavilion.complete ? voxelRoofLayout(plot, building, pavilion) : nil)
          mouth = .init(origin.x + Units.world(local.x), origin.y + Units.world(local.y), Units.world(local.z)) }
        ruinOverlay(&context, at: mouth, seed: design.seed, time: ruinTime, tier: tier, visible: pass.visible) }
    } else if pavilion.separateFittings && pavilion.activity.state != .drained && !power.brownout(plot.id) && !power.economy(plot.id).dark { pavilionLights(&context, plot, building, pavilion, sample) }
    if let site = pavilion.plan.scaffold {
      drawVoxelScaffold(&context, plot, building, site: site)
      if worldSnapshot?.plots[plot.id]?.life == .foundations, building == plot.buildings.first { drawConstructionProps(&context, plot, building) } } }
  /// Share the admission budget between districts and fittings. Only visible callers request a turn;
  /// the previous frame's nearest waiting caller of each kind competes for the next frame.
  private static let _accretion = CityRasterLocal<AccretionQueue> { AccretionQueue() }
  private static var accretion: AccretionQueue { _accretion.value }
  private final class AccretionQueue {
    enum Key: Hashable { case fittings(BuildingID), district(String) }
    enum Model: Equatable {
      case bare, fittings(AccretionWord, Int), district(CityDistrictClusters.Placement)
      static func == (a: Self, b: Self) -> Bool {
        switch (a, b) {
        case (.bare, .bare): true
        case let (.fittings(x, a), .fittings(y, b)): x == y && a == b
        case let (.district(x), .district(y)): x.word == y.word && x.stamps == y.stamps
        default: false
        }
      }
    }
    struct Blend { var base: Model, overlay: Model = .bare, alpha = 0.0 }
    var layers = [Key: Blend]()
    // Sockets depend on the building and roof plan, not changing duration buckets.
    private var roofs: [BuildingID: (key: String, sockets: AccretionSockets)] = [:]
    func sockets(_ pavilion: VoxelPavilion, _ building: BuildingSpec, layout: @autoclosure () -> Buildings.RoofLayout) -> AccretionSockets {
      let id = pavilion.plan.id, key = pavilion.fittingsKey(plotID: id.plotID)
      if let cached = roofs[id], cached.key == key { return cached.sockets }
      let sockets = AccretionSockets.make(design: pavilion.design, building: building, base: layout())
      roofs[id] = (key, sockets)
      return sockets
    }
    private var layout: UUID?, chosen: Key?, next: [(key: Key, distance: CGFloat)?] = [nil, nil]
    private var turn = 0, fades = 0, increment = 1.0 / 17
    func begin(layout: UUID, reduced: Bool) {
      if self.layout != layout { layers.removeAll(keepingCapacity: true); roofs.removeAll(keepingCapacity: true); self.layout = layout; next = [nil, nil] }
      chosen = next[turn]?.key ?? next[1 - turn]?.key
      next[0] = nil; next[1] = nil; turn = 1 - turn
      fades = 0; increment = reduced ? 1.0 / 6 : 1.0 / 17
    }
    func present(_ key: Key, _ target: Model, next fractional: Model = .bare, fraction: Double = 0, distance: CGFloat) -> Blend {
      // A cold, already populated scene has no previous model to rebuild or fade out.
      var layer = layers[key] ?? Blend(base: target)
      if layer.alpha >= 1 { layer = Blend(base: layer.overlay) }
      let changing = layer.base != target
      let wanted = changing ? target : fractional
      if wanted != layer.overlay && wanted != .bare && layer.alpha == 0 {
        if chosen == key { chosen = nil; layer.overlay = wanted }
        else {
          let kind: Int = if case .district = key { 1 } else { 0 }
          if distance < next[kind]?.distance ?? .infinity { next[kind] = (key, distance) }
        }
      }
      if layer.overlay != .bare && fades < 40 {
        let goal = layer.overlay == wanted ? (changing ? 1 : fraction) : 0
        if goal != layer.alpha {
          layer.alpha += (goal - layer.alpha).clamped(to: -increment...increment)
          fades += 1
        }
        if layer.alpha == 0 { layer.overlay = .bare }
      }
      layers[key] = layer
      return layer
    }
  }
  struct PavilionSlot: Hashable { let building: BuildingID, course: UInt8, remodel: Bool }
  struct VoxelPavilion { let design: CityVoxelBuildings.Design, activity: CityVoxelBuildings.Activity, height: Int, complete: Bool, plan: BuildingPlan
    var era: SiteState.Era { plan.era }
    var telemetryRoof: Bool { plan.telemetryRoof }
    var separateFittings: Bool { complete && activity.intact && activity.integrity == 1 }
    func silhouetteKey(plotID: String) -> String {
      let damage = activity.ruin?.rawValue ?? -1, phase = activity.state == .building && !complete ? "rising" : activity.state == .unknown ? "unknown" : "settled"
      let envelope = design.course == 0 && !activity.remodel ? "" : ":course\(design.course):remodel\(activity.remodel)"
      return "pavilion:\(plotID):\(design.slot):\(design.district.rawValue):\(design.w)x\(design.d)x\(height):\(complete):\(phase):r\(damage):d\(activity.decay.wearByte):\(plan.pavilion?.tierKey ?? "")" + envelope + ":cut\(activity.integrity):e\(activity.embers)" + StructuralDamage.breachKey(activity.breaches) }
    func key(plotID: String) -> String { "\(silhouetteKey(plotID: plotID)):paint\(design.facade):soot\(activity.soot / 16)" }
    func fittingsKey(plotID: String, word: AccretionWord = .zero) -> String {
      "\(key(plotID: plotID)):kit:\(era.rawValue):\(telemetryRoof):\(activity.state == .building):acc\(String(word.rawValue, radix: 16))" }
    func stack(building: BuildingSpec, layout: CityVoxelBuildings.RoofLayout? = nil, layer: CityVoxelBuildings.Layer = .combined,
               accretion: AccretionWord = .zero, sockets: AccretionSockets? = nil, burnOverflow: Int = 0) -> CityVoxelStack {
      Buildings.stack(design: design, building: building, activity: activity, height: height, complete: complete, era: era,
                      layout: layout ?? plan.roof, masonry: plan.pavilion, layer: layer, accretion: accretion,
                      accretionSockets: sockets, burnOverflow: burnOverflow) } }
  func runtimeEra(for plot: CityPlot) -> SiteState.Era { power.sites[plot.id]?.era ?? .idle }
  private func voxelRoofLayout(_ plot: CityPlot, _ building: BuildingSpec, _ pavilion: VoxelPavilion) -> Buildings.RoofLayout {
    if let layout = pavilion.plan.roof { return layout }
    let key = PavilionSlot(building: pavilion.plan.id, course: pavilion.design.course, remodel: pavilion.plan.look.remodel)
    if let layout = voxelFrame?.pavilionRoofs[key] { return layout }
    let layout = Buildings.roofLayout(design: pavilion.design, building: building, activity: pavilion.activity, era: pavilion.era, telemetry: pavilion.telemetryRoof)
    voxelFrame?.pavilionRoofs[key] = layout
    return layout }
  private func pavilionStack(_ plot: CityPlot, _ building: BuildingSpec, _ pavilion: VoxelPavilion) -> Stack {
    let layout = !pavilion.separateFittings && pavilion.complete && pavilion.activity.ruin != .collapsed && !pavilion.activity.decay.shellLost ? voxelRoofLayout(plot, building, pavilion) : nil
    return pavilion.stack(building: building, layout: layout, layer: pavilion.separateFittings ? .shell : .combined) }
  func voxelPavilion(_ plot: CityPlot, _ building: BuildingSpec, _ sample: CityPalette.Sample) -> VoxelPavilion {
    let id = BuildingID(plotID: plot.id, slot: pavilionSlot(plot, building))
    let installed = buildingPlans[id], key = PavilionSlot(building: id, course: installed?.pavilion?.design.course ?? 0, remodel: installed?.look.remodel == true)
    if let pavilion = voxelFrame?.pavilions[key] { return pavilion }
    let result = makePavilion(plot: plot, building: building, id: id, sample: sample)
    voxelFrame?.pavilions[key] = result
    return result }
  private func makePavilion(plot: CityPlot, building: BuildingSpec, id: BuildingID, sample: Day) -> VoxelPavilion {
    let slot = id.slot, damage = worldSnapshot?.building(id)
    let plan = buildingPlans[id].flatMap { $0.id == id && $0.pavilion != nil ? $0 : nil }
      ?? Buildings.plan(for: plot, building: building, slot: slot, condition: .init(ruin: ruinTier(for: plot), decay: power.wear(for: plot.id)),
                        era: runtimeEra(for: plot), host: building == eraHost(for: plot))
    let model = plan.pavilion!, design = model.design, height = model.height, complete = model.complete, decay = plan.look.decay, windowLight = CityWindowLight(darkness: sample.night)
    func shell(_ look: Buildings.Activity) -> VoxelPavilion { var activity = look
      let soot = Float(worldSnapshot?.plots[plot.id]?.soot ?? 0) / 255
      let state = worldSnapshot?.field.structureWeather(id) ?? (0, 0)
      let ash = state.0 == 0 ? soot : Curve.psi(1.2 * state.0 + soot)
      // Accumulate exhaust on remaining clean wall; the burn clock itself recedes on recovery.
      let exposure = power.sites[plot.id]?.depth(.burn) ?? 0
      let deposit = Curve.psi(0.18 * max(0, exposure - 2))
      activity.soot = UInt8((255 * (ash + (1 - ash) * Float(deposit))).rounded()) & 0xF0
      activity.embers = UInt8((255 * Curve.phi(state.1 / 20)).rounded()) & 0xE0
      let x = damage?.integrity ?? 1
      activity.integrity = x == 1 ? 1 : max(0, floor(8 * x)) / 8
      activity.breaches = damage?.breaches ?? []
      activity.remodel = plan.look.remodel
      return .init(design: design, activity: activity, height: height, complete: complete, plan: plan) }
    let ruin: RuinTier?
    switch plan.form {
    case .rubble: return shell(.init(state: .drained, heat: 0, owner: false, ruin: .collapsed, decay: decay))
    case let .shell(tier, _): ruin = tier
    case .intact, .scaffold: ruin = plan.look.ruin }
    if let tier = ruin { let warning = tier == .quarantined ? ruinWarning(for: plot) : 0
      let mask = RoomEmissionMask(plan: nil, powered: warning > 0 && !power.brownout(plot.id), light: windowLight, material: .init(warning: warning))
      return shell(.init(state: tier.dark ? .drained : .free, heat: 0, owner: false, ruin: tier, decay: decay, warning: warning, windowLight: windowLight, emission: mask)) }
    if decay >= 0.10 { return shell(.init(state: .free, heat: 0, owner: false, decay: decay)) }
    // Roof heat and occupancy are separate channels.
    let busy = worldSnapshot?.plots[plot.id]?.compute ?? 0, state = SiteState.buildingUse(plot)
    let assignedState = plan.look.state, brownout = power.brownout(plot.id)
    // An outage darkens the allocated rooms but preserves the worksite.
    let pavilionState: SiteState.BuildingUse = brownout && assignedState == .allocated ? .free : assignedState
    let allocated = state == .allocated && !brownout, stalled = allocated && telemetry?[plot.id]?.isStalled == true
    let heat = Int((busy * 4).rounded()), ownsJob = telemetry?[plot.id]?.isOwn == true
    let owner = allocated && !stalled && complete && ownsJob && building == eraHost(for: plot)
    let mask = RoomEmissionMask(plan: plan, powered: pavilionState == .allocated, light: windowLight,
      material: .init(heat: heat, stalled: stalled, owner: owner, running: allocated), busy: Float(power.economy(plot.id).panes?.share ?? 0))
    return shell(.init(state: pavilionState, heat: heat, owner: owner, isStalled: stalled, windowLight: windowLight, emission: mask)) }
  func voxelBuildingLights(for plot: CityPlot, building: BuildingSpec, sample: CityPalette.Sample) -> [CityPixelLight] { let field = voxelFrame
    guard vacantLot(for: plot) == nil, !power.economy(plot.id).dark, !power.brownout(plot.id), !isSurveyed(plot.id),
          CityWindowLight(darkness: sample.night).isOn || field?.policy.scaffoldWorkLampsOn == true else { return [] }
    let pavilion = voxelPavilion(plot, building, sample)
    let layout = pavilion.complete && pavilion.activity.windowLight.isOn && (pavilion.activity.owner || pavilion.era == .citadel) ? voxelRoofLayout(plot, building, pavilion) : nil
    var lights = pavilion.activity.state == .building ? [] : Buildings.lights(pavilion.design, building: building, activity: pavilion.activity,
                   night: sample.night, era: pavilion.era, layout: layout, plan: pavilion.plan, complete: pavilion.complete)
    if field?.policy.scaffoldWorkLampsOn == true, let site = pavilion.plan.scaffold { let p = site.lamp, point = site.localPoint(p.x, p.y + 1)
      lights.append(.init(position: SIMD3(Float(point.x), Float(point.y), Float(Units.plotSlabHeightTexels + p.z)),
                          color: 0xffbe73, radius: Float(Units.groundTexelsPerWorldUnit) * 1.65, intensity: 1.05)) }
    return lights }
  private func drawPavilionCast(_ context: inout CanvasInk, _ plot: CityPlot, _ building: BuildingSpec, _ pavilion: VoxelPavilion, lighting: Light, streetRect: CGRect? = nil) {
    guard lighting.shadowOpacity > 0 else { return }
    let origin = Buildings.origin(plot: plot, building: building), slab = Units.plotSlabHeight
    let anchor = streetRect == nil ? Iso.project(origin, slab) : Self.pavementCastAnchor(origin.cityProjection, height: slab, geometry: lighting.geometryKey)
    var cast = context.shaded(lighting.shadowOpacity)
    drawVoxelShadow(context: &cast, key: pavilion.silhouetteKey(plotID: plot.id), at: anchor, layer: .opaqueCast,
            minimumStride: 2, modelKey: pavilion.key(plotID: plot.id), visibleRect: streetRect) { pavilionStack(plot, building, pavilion) } }
  private func drawVoxelPavilion(_ context: inout CanvasInk, _ plot: CityPlot, _ building: BuildingSpec, _ pavilion: VoxelPavilion, hitSink: HitSink? = nil) {
    let anchor = Buildings.origin(plot: plot, building: building), point = anchor.cityProjection, key = pavilion.key(plotID: plot.id)
    func shell() -> Stack { pavilionStack(plot, building, pavilion) }
    if let lighting = shadowLighting { drawPavilionCast(&context, plot, building, pavilion, lighting: lighting)
      drawVoxelShadow(context: &context, key: pavilion.silhouetteKey(plotID: plot.id), at: Iso.project(anchor, Units.plotSlabHeight), layer: .contact, modelKey: key, build: shell) } else {
      let center = Iso.project(anchor.x + building.bw / 2, anchor.y + building.bd / 2), emission = pavilion.activity.emission
      func layer(_ key: String, _ mask: RoomEmissionMask, _ build: () -> Stack) {
        let base = Anchor3D(anchor)
        let hit = hitSink.map { _ in Entity(key, base, box: pavilion.plan.physicalBounds, target: .plot(plot.id)) }
        let economy = power.brownout(plot.id) ? SiteState.Economy.none : power.economy(plot.id)
        let suffix = economy.key
        drawVoxel(context: &context, key: key + suffix, at: point, lightCenter: center, emission: mask,
                  snow: plotSnow(plot.id), hitSink: hitSink, hit: hit) {
          Stack.sculpt(build()) { $0.tenancy(economy) }
        } }
      layer(key, pavilion.separateFittings ? emission.glazingOnly : emission, shell)
      if pavilion.separateFittings {
        let site = voxelFrame?.directives.sites[plot.id], axes = site?.axes ?? .zero
        let word = AccretionWord(axes: axes, pips: site?.deep.pips ?? 0, verdict: site?.deep.verdict ?? 0, mixVault: site?.deep.mixVault ?? 0)
        let (next, fraction) = word.next(axes: axes), depth = site?.depth(.burn) ?? 0
        let overflow = BurnoutFittings.overflow(depth: depth), excess = max(0, depth * 2 - 15) - Double(overflow)
        let distance = point.cityDistance(voxelFrame?.viewport?.cityCenter ?? point)
        let upcoming: AccretionQueue.Model = excess > fraction ? .fittings(word, overflow + 1) : fraction > 0 ? .fittings(next, overflow) : .bare
        let state = Self.accretion.present(.fittings(pavilion.plan.id), .fittings(word, overflow),
          next: upcoming, fraction: max(fraction, excess), distance: distance)
        let original = context.opacity
        func kit(_ model: AccretionQueue.Model, _ opacity: Double) {
          guard opacity > 0, case let .fittings(variant, overflow) = model else { return }
          context.opacity = original * opacity
          layer(pavilion.fittingsKey(plotID: plot.id, word: variant) + ":burn\(overflow)", emission.hardwareOnly) {
            let layout = voxelRoofLayout(plot, building, pavilion)
            let sockets = variant == .zero ? nil : Self.accretion.sockets(pavilion, building, layout: layout)
            return pavilion.stack(building: building, layout: layout, layer: .fittings, accretion: variant, sockets: sockets, burnOverflow: overflow)
          }
        }
        kit(state.base, 1 - state.alpha); kit(state.overlay, state.alpha)
        context.opacity = original
      }
    }
    guard let field = voxelFrame, pavilion.separateFittings, building.fixtures.contains(where: { if case .radarDish = $0 { true } else { false } }) else { return }
    let layout = voxelRoofLayout(plot, building, pavilion)
    for mount in layout.mounts where mount.kind == .radar {
      let point = mount.point, x = anchor.x + Units.world(point.x), y = anchor.y + Units.world(point.y), height = point.z + Buildings.radarPedestalHeight, z = Units.world(height), socket = Iso.project(x, y, z)
      let powerless = !power.economy(plot.id).powered || power.brownout(plot.id) || telemetry?[plot.id]?.isStalled == true
      let heading: CGFloat
      if !powerless, let focal = field.directives.focalGroundPoint { heading = atan2(focal.y - y, focal.x - x) } else {
        let rotation = powerless || reduceMotion ? 0 : Motion.cycle(field.time, period: 9) / 9
        heading = 2 * .pi * (CGFloat(rotation) + CGFloat(pavilion.design.seed % 17) / 17) }
      let angle = bearing(heading), key = "roof.radar.head"
      if shadowLighting != nil {
        drawVoxelShadow(context: &context, key: key, at: Iso.project(x, y, Units.plotSlabHeight), angle: angle, elevation: height - Units.plotSlabHeightTexels, build: Buildings.radarHead)
      } else { drawVoxel(context: &context, key: key, at: socket, angle: angle, surfaceZ: z, build: Buildings.radarHead) } } }
  struct ScaffoldLift: Equatable, Sendable { let deck: CGRect, deckTexels, cableHeight, angle: Int
    var width: Int { Units.texels(angle == 0 ? deck.width : deck.height) }
    var depth: Int { Units.texels(angle == 0 ? deck.height : deck.width) }
    var shaft: SIMD2<Int> { SIMD2(Units.texels(deck.midX), Units.texels(deck.midY)) }
    var top: CGFloat { Units.world(Units.plotSlabHeightTexels + deckTexels) }
    var foot: CityWorldAnchor { Anchor3D(deck.midX, deck.midY, top) } }
  struct ScaffoldWorkerPlacement: Equatable { let foot: CityWorldAnchor, seed: Int, onLift: Bool }
  nonisolated static func scaffoldLift(for site: CityVoxelBuildings.Scaffold, origin: CGPoint, time: TimeInterval, reduceMotion: Bool, working: Bool = true) -> ScaffoldLift? {
    guard site.hasLift else { return nil }
    let phase = Double(site.design.seed % 251) / 251 * 2 * .pi, travel = !working ? 0 : reduceMotion ? 0.42 : 0.5 - 0.5 * cos(time * 1.4 + phase)
    let low = 4, deckTexels = low + Int((travel * Double(site.workDeckTop - low)).rounded())
    return ScaffoldLift(deck: site.worldRect(origin: origin, site.liftX, site.deckY, site.liftWidth, site.liftDepth),
      deckTexels: deckTexels, cableHeight: site.hoistBeamBottom - deckTexels, angle: site.design.scaffoldFace.alongX ? 0 : 4) }
  nonisolated static func scaffoldWorkerPlacements(for site: CityVoxelBuildings.Scaffold?, origin: CGPoint, lift: ScaffoldLift?) -> [ScaffoldWorkerPlacement] {
    guard let site else { return [] }
    let seed = Int(site.design.seed), z = Units.world(Units.plotSlabHeightTexels + site.workDeckTop)
    func deckWorker(at fraction: Int, seed: Int) -> ScaffoldWorkerPlacement { let point = site.worldPoint(origin: origin, site.deckX + site.deckWidth * fraction / 100, site.workerY)
      return ScaffoldWorkerPlacement(foot: Anchor3D(point.x, point.y, z), seed: seed, onLift: false) }
    let twoWorkers = seed & 1 == 0 && site.deckWidth >= 48
    var workers: [ScaffoldWorkerPlacement] = []
    workers.reserveCapacity((twoWorkers ? 2 : 1) + (lift == nil ? 0 : 1))
    if let lift { workers.append(ScaffoldWorkerPlacement(foot: lift.foot, seed: seed + 13, onLift: true)) }
    workers.append(deckWorker(at: twoWorkers ? 27 : 50, seed: seed))
    if twoWorkers { workers.append(deckWorker(at: 73, seed: seed + 7)) }
    return workers }
  private func drawVoxelScaffold(_ context: inout CanvasInk, _ plot: CityPlot, _ building: BuildingSpec, site: Buildings.Scaffold) {
    guard shadowLighting == nil, let field = voxelFrame else { return }
    let origin = Buildings.origin(plot: plot, building: building), lamp = site.lamp, lampZ = Units.world(Units.plotSlabHeightTexels + lamp.z)
    let point = site.worldPoint(origin: origin, lamp.x, lamp.y), lampFoot = Iso.project(point.x, point.y, lampZ)
    let lampAngle: Int = switch site.design.scaffoldFace {
    case .front: 0; case .right: 12
    case .back: 8; case .left: 4 }
    let brownout = power.brownout(plot.id), lit = field.policy.scaffoldWorkLampsOn && !brownout
    drawVoxel(context: &context, key: lit ? "scaffold:lamp-lit" : "scaffold:lamp", at: lampFoot, angle: lampAngle, surfaceZ: lampZ) { Self.scaffoldLamp(lit: lit) }
    if let parked = Self.scaffoldLift(for: site, origin: origin, time: 0, reduceMotion: true, working: false) {
      let occupied = field.occupiedHoists[parked.shaft], lift = occupied ?? parked, foot = lift.foot, height = lift.cableHeight - Props.hoistHeadroom
      if height > 0 { let z = foot.z + Units.world(Props.hoistHeadroom)
        drawVoxel(context: &context, key: "scaffold:cables:\(lift.width):\(height)", at: Iso.project(foot.x, foot.y, z), angle: lift.angle, surfaceZ: z) { Props.scaffoldCables(width: lift.width, height: height) } }
      if occupied == nil { drawScaffoldCradle(context: &context, lift: lift, rider: nil) } } }
  func drawScaffoldCradle(context: inout CityInk, lift: ScaffoldLift, rider: CityVoxelActors?) {
    let foot = lift.foot, key = "scaffold:cradle:\(lift.width):\(lift.depth):\(rider?.key ?? "empty")"
    let model = damagedFixture(.init(key) { Props.scaffoldCradle(width: lift.width, depth: lift.depth, rider: rider?.build()) }, at: foot.cityFoot)
    drawVoxel(context: &context, key: model.key, at: foot.projected, angle: lift.angle, surfaceZ: foot.z, build: model.build) }
  // Already inside the mass pass, including deck pitch and building occlusion.
  private func drawVerge(_ context: CanvasInk, _ rect: CGRect, _ z: CGFloat, economy: SiteState.Economy,
                         form: CivicLandform? = nil) {
    guard let fraction = economy.verge, fraction > 0 else { return }
    let scale = Units.successionScale, w = Units.texels(rect.width / scale), d = Units.texels(rect.height / scale)
    let key = "verge.\(w).\(d).\(form.map { String(describing: $0.kind) } ?? "street").\(fraction)"
    decal(context, key, Iso.project(rect.origin, z), z: z, scale: scale) {
      Props.verge(width: w, depth: d, form: form, fraction: fraction)
    }
  }
  private func drawStorefront(_ context: inout CanvasInk, _ plot: CityPlot, _ face: CityScale.ShopFront, origin: CGPoint) {
    let economy = power.economy(plot.id)
    guard let share = economy.aperture, !power.brownout(plot.id), shadowLighting == nil else { return }
    let foot = Iso.project(origin.x + face.x, origin.y + face.y, face.z)
    decal(context, "shop.\(share).\(economy.boards ?? 0).\(face.width).\(face.height)", foot, z: face.z) {
      Props.storefront(economy, width: face.width, height: face.height)
    }
  }
  // Stamp telemetry fixtures on their host, after its roof.
  private func drawTelemetryRoof(_ context: inout CanvasInk, _ plot: CityPlot, _ building: BuildingSpec, _ pavilion: VoxelPavilion, block: Signal.Plot, hitSink: HitSink?) {
    guard shadowLighting == nil, let voxelFrame else { return }
    let mounts = voxelRoofLayout(plot, building, pavilion), origin = Buildings.origin(plot: plot, building: building), time = voxelFrame.time, seed = Double(cityStableByteHash(plot.id) & 31) / 8
    func anchor(for kind: Buildings.RoofLayout.Kind) -> Anchor3D? { mounts.point(for: kind).map { .init(origin.x + Units.world($0.x), origin.y + Units.world($0.y), Units.world($0.z)) } }
    func stamp(_ prop: CityTelemetryProp, _ at: Anchor3D, _ key: String, _ build: () -> Stack) { decal(context, key, at.projected, z: at.z, build: build)
      hitSink?.recordRoofProp(prop, plotID: plot.id, at: at) }
    if block.freeingSoonSeconds != nil, let beacon = anchor(for: .beacon) { let glow: UInt8 = reduceMotion || Motion.wave(time, hz: 4 / (2 * .pi), phase: seed) > -0.2 ? 235 : 145
      stamp(.releaseBeacon, beacon, "telemetry.beacon.\(glow)") { Props.releaseBeacon(emission: glow) } }
    if block.isOwn, let pennant = anchor(for: .pennant) { drawOwnPennant(&context, plot, roof: pennant, stalled: block.isStalled)
      hitSink?.recordRoofProp(.ownPennant, plotID: plot.id, at: pennant) } }
  private func drawOwnPennant(_ context: inout CanvasInk, _ plot: CityPlot, roof: Anchor3D, stalled: Bool) { guard let voxelFrame else { return }
    let seed = Double(cityStableByteHash(plot.id) & 31) / 8, waveTime = voxelFrame.time * (3.5 + voxelFrame.mood.wind * 2) + seed, wave = reduceMotion || stalled ? 0 : Int(floor(waveTime)) & 7
    decal(context, "telemetry.own-pennant.\(wave)", roof.projected, z: roof.z) { Props.ownJobPennant(phase: wave) } }
  private func pavilionLights(_ context: inout CanvasInk, _ plot: CityPlot, _ building: BuildingSpec, _ pavilion: VoxelPavilion, _ sample: Day) {
    let design = pavilion.design, activity = pavilion.activity, origin = Buildings.origin(plot: plot, building: building)
    let seed = Double(design.seed % 251) / 251, time = reduceMotion ? 0 : voxelFrame?.time ?? 0, texels = Buildings.texels
    guard voxelFrame?.detail.isCoarsest != true else { return }
    let running = power.economy(plot.id).panes?.allocated == 1 && !power.brownout(plot.id)
    func local(_ x: Int, _ y: Int, _ z: Int) -> CGPoint { Iso.project(origin.x + CGFloat(x) / texels, origin.y + CGFloat(y) / texels, CGFloat(z) / texels) }
    let phase = time * (activity.state == .allocated ? 4 + Double(activity.heat) * 1.15 : 2.5) + seed * 11
    let lit = activity.isStalled ? 0.42 : reduceMotion ? 0.72 : 0.48 + 0.44 * sin(phase), pixel = Iso.s / texels
    let diode = SiteState.Enamel.diode(activity.state, stalled: activity.isStalled, heat: telemetry?[plot.id]?.activity.heat ?? 0)
    if let diode { context.paint(local(design.diodeX, design.d + 10, design.diodeZ).centered(6 * pixel, 4 * pixel), diode.opacity(max(0.28, lit) * (0.82 + sample.night * 0.18))) }
    let rotor = Buildings.fanPhase(time: time, utilization: 1, running: running)
    for mount in voxelRoofLayout(plot, building, pavilion).mounts where mount.kind == .cooler { let p = mount.point, z = p.z + 15
      decal(context, "roof.cooler.rotors.\(rotor)", local(p.x, p.y, z), z: Units.world(z)) { Buildings.coolerRotors(phase: rotor) }
      if running { let lens = local(p.x + 7, p.y + 10, p.z + 5)
        context.paint(lens.centered(4 * pixel, 2 * pixel), SiteState.Pigment.work.color.opacity(lit)) } } }
  static let civicFountainCenter = xy(11, 10.6)
// MARK: - Damaged plots and repair crews
  func ruinTier(for plot: CityPlot) -> RuinTier? { ruinTiers == nil ? RuinTier.tier(for: plot) : ruinTiers?[plot.id] }
  func ruinClearsLeisure(at point: CGPoint) -> Bool { if ruinTiers != nil { return ruinAprons.contains { $0.contains(point) } }
    return scape.plots.contains { CityVoxelRuins.apron(of: $0).contains(point) && ruinTier(for: $0)?.dark == true } }
  private static let warningSteps = [2, 1, 0, 1, 2, 2, 2, 2, 1, 0, 1, 2, 2, 2, 2, 2]
  func ruinWarning(for plot: CityPlot) -> Int { guard !reduceMotion else { return 2 }
    return Self.warningSteps[((Int(ruinTime * 5) &+ Int(CityRandom.stringHash(plot.id))) & 15)] }
  private final class FractureInk { let fissures, rock, voids: Path
    init(fissures: Path, rock: Path, voids: Path = Path()) { (self.fissures, self.rock, self.voids) = (fissures, rock, voids) } }
  private static let _fractureCache = CityRasterLocal<Retained<NSString, FractureInk>> { .init(limit: 128) }
  private static var fractureCache: Retained<NSString, FractureInk> { _fractureCache.value }
  // Cache only fracture geometry. Paint rock over cracks, then voids over collapsed rock.
  private func drawRuinPodium(_ context: inout CanvasInk, plot: CityPlot, z: CGFloat, tier: RuinTier, sample: Day) {
    let seed = CityRandom.stringHash(plot.id), collapsed = tier == .collapsed, key = "\(plot.id):\(plot.x):\(plot.y):\(plot.w):\(plot.d):\(z):\(collapsed)" as NSString
    let ink = Self.fractureCache.cached(key) { collapsed ? collapseGroundInk(plot: plot, z: z, seed: seed) : abandonedGroundInk(plot: plot, z: z, seed: seed) }
    if !collapsed { context.paint(ink.fissures, nightified(inkRGB(71, 66, 69), sample: sample, attenuation: 0.72).opacity(0.84))
      context.paint(ink.rock, nightified(inkRGB(114, 107, 95), sample: sample))
      return }
    let fracture = nightified(inkRGB(53, 41, 41), sample: sample, attenuation: 0.65)
    context.paint(ink.rock, nightified(inkRGB(137, 105, 84), sample: sample))
    context.paint(ink.voids, fracture)
    context.paint(ink.fissures, fracture.opacity(0.88))
    for side in [false, true] { let length = side ? plot.d : plot.w, offset = CGFloat((side ? seed >> 7 : seed) % 19) / 100
      let along = length * ((side ? 0.29 : 0.55) + offset), spill = side ? xy(plot.x + plot.w, plot.y + along) : xy(plot.x + along, plot.y + plot.d)
      let scale = Units.texels(min(1.32, length * 0.15)), drop = Units.texels(z), at = Iso.project(spill.x, spill.y, z)
      let hash = (seed &+ (side ? 819 : 0)) & 31, key = "ruin.fallout.\(hash).\(side).\(drop).\(scale)", build = { CityVoxelRuins.fallout(seed: hash, side: side, drop: drop, scale: scale) }
      decal(context, key, at, z: z, build: build) } }
  private func abandonedGroundInk(plot: CityPlot, z: CGFloat, seed: UInt32) -> FractureInk { var seams = Path(), gravel = CityGround()
    for side in [false, true] { let length = side ? plot.d : plot.w, depth = side ? plot.w : plot.d
      let fraction = CGFloat(side ? (seed >> 7) % 15 : seed % 17) / 100, start = length * ((side ? 0.28 : 0.54) + fraction), scale = min(1.0, length * 0.14, depth * 0.18)
      func point(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
        side ? Iso.project(plot.x + plot.w - v * scale, plot.y + start + u * scale, z) : Iso.project(plot.x + start + u * scale, plot.y + plot.d - v * scale, z) }
      Grid.detail.addPolyline(&seams, [point(0.32, 0.26), point(0.06, 0.75), point(0.33, 1.10), point(-0.14, 1.55), point(-0.02, 1.96)])
      Grid.detail.addPolyline(&seams, [point(0.33, 1.10), point(0.72, 1.28), point(0.85, 1.61)])
      for chip in -1...1 { gravel.soil(point(CGFloat(chip) * 0.37, chip == 0 ? 0.75 : 0.33), (chip == 0 ? 0.8 : 0.44) * scale) } }
    seams.addPath(gravel.bed)
    return FractureInk(fissures: seams, rock: gravel.flecks) }
  private func collapseGroundInk(plot: CityPlot, z: CGFloat, seed: UInt32) -> FractureInk {
    var voids = Path(), rock = Path(), branches = Path()
    // Shattered joints radiate out from the subsidence, not just from the curb.
    let center = plot.footprint.cityCenter
    for ray in 0..<13 {
      let angle = Double(ray) * 2.39996 + Double(seed % 31), dx = cos(angle), dy = sin(angle)
      let reach = min(plot.w / max(0.1, abs(dx)), plot.d / max(0.1, abs(dy))) * 0.46
      var last = Iso.project(center, z)
      for i in 1...12 { let r = reach * CGFloat(i) / 12, jitter = sin(Double(i * 71 + ray * 23)) * 0.31
        let x = center.x + r * dx - jitter * dy, y = center.y + r * dy + jitter * dx, p = Iso.project(x, y, z)
        Grid.detail.addPolyline(&branches, [last, p])
        if (i + ray) % 3 == 0 {
          Grid.detail.addPolyline(&branches, [p, Iso.project(x - dy * 0.43, y + dx * 0.43, z), Iso.project(x - dy * 0.7 + dx * 0.38, y + dx * 0.38, z)])
          Grid.detail.addCell(&voids, at: p, cells: 3) }
        Grid.detail.addCell(&rock, at: Iso.project(x + 0.17, y, z), cells: 1 + i % 3)
        last = p
      } }
    for side in [false, true] {
      let length = side ? plot.d : plot.w, depth = side ? plot.w : plot.d, offset = CGFloat((side ? seed >> 7 : seed) % 19) / 100, along = length * ((side ? 0.29 : 0.55) + offset)
      let breadth = min(1.6, length * 0.14, depth * 0.18), run = min(5.2, depth * 0.40)
      func world(_ u: CGFloat, _ v: CGFloat) -> CGPoint { side ? xy(plot.x + plot.w - v, plot.y + along + u) : xy(plot.x + along + u, plot.y + plot.d - v) }
      func point(_ u: CGFloat, _ v: CGFloat, _ height: CGFloat? = nil) -> CGPoint { Iso.project(world(u * breadth, v * run), height ?? z) }
      let lip = point(0, 0), fork = point(0.16, 0.40), tip = point(-0.64, 0.98)
      Grid.detail.addPolygon(&voids, [point(-0.38, 0), point(-0.30, 0.20), point(-0.03, 0.31), point(-0.25, 0.52), point(-0.18, 0.66), tip, point(-0.01, 0.63), point(-0.04, 0.51), fork,
                   point(0.19, 0.27), point(0.05, 0.15), point(0.22, 0)])
      let footZ = z * 0.08
      Grid.detail.addPolygon(&voids, [point(-0.38, 0), point(0.22, 0), point(0.10, 0, footZ), point(-0.18, 0, footZ)])
      Grid.detail.addPolygon(&rock, [point(-0.38, 0), point(-0.30, 0.20), point(-0.03, 0.31), point(-0.25, 0.52),
                  point(-0.18, 0.66), tip, point(-0.28, 0.67), point(-0.43, 0.53), point(-0.19, 0.31), point(-0.43, 0.21), point(-0.48, 0)])
      Grid.detail.addPolyline(&branches, [fork, point(0.65, 0.43), point(0.89, 0.69), point(1.51, 0.76)])
      Grid.detail.addPolyline(&branches, [point(-0.25, 0.52), point(-0.83, 0.50), point(-1.05, 0.65), point(-1.54, 0.65)])
      let breakGround = point(0.04, -0.09, 0)
      Grid.detail.addPolygon(&voids, [point(-0.17, 0, footZ), lip, point(0.10, 0, footZ), point(0.19, -0.07, 0), point(0.51, -0.23, 0), breakGround])
      Grid.detail.addPolyline(&branches, [breakGround, point(-0.33, -0.15, 0), point(-0.54, -0.25, 0)]) }
    return FractureInk(fissures: branches, rock: rock, voids: voids) }
  private func ruinOverlay(_ context: inout CanvasInk, at anchor: Anchor3D, seed: UInt32, time: TimeInterval, tier: RuinTier, visible: CGRect) {
    let wind = voxelFrame?.mood.wind ?? 0, mouth = anchor.projected, clock = reduceMotion ? 0 : time
    if tier == .abandoned { let phase = (Int(clock * (3 + 4 * wind)) &+ Int(anchor.x + anchor.y)) & 3
      decal(context, "ruin.ribbon.\(phase)", mouth, z: anchor.z) { CityVoxelRuins.ribbon(phase: phase) } }
    let plume = VolumetricPlume(clock + Double(seed % 89), wind)
    // A scheduler outage is not a field fire. Let a few vents smoulder, leaving the
    // bright flame silhouette to active combustion and the response crews.
    if tier.dark && seed % 5 == 0 { plume.fire(context, anchor, size: 0.46 + Double(seed % 7) * 0.065, strength: 0.68, visible: visible) }
    else if !tier.dark || seed % 3 == 0 { plume.vapor(context, anchor, rise: 1.6 + Double(seed % 9) * 0.16, strength: 0.38, heat: .warm, seed: UInt64(seed)) } }
  private func damagedFixture(_ model: Model, at p: CGPoint) -> Model {
    guard let world = worldSnapshot, let i = world.fixtures.fixture(at: p) else { return model }
    let x = Float(world.fixtures.x[i]), b = Float(world.field.burnt[world.fixtures.entries[i].cell]) / 255
    let cut = Int((6 * Curve.ss(0.85, -0.35, x)).rounded()), char = Int((7 * b).rounded())
    guard cut > 0 || char > 0 else { return model }
    return .init("\(model.key).damage.\(cut).\(char)") {
      model.build().scorched(char: Float(char) / 7, top: .infinity)
        .bent(hinge: 0, angle: Float(cut) * 0.12, flatten: 1 - Float(cut) / 7, axis: 1) } }
  private func furniture(_ prop: CityPlacementPlan.Prop) -> Model {
    let model: Model
    switch prop.kind {
    case .bench: model = .init("prop.bench", Props.bench)
    case .hydrant: model = .init("prop.hydrant", Props.hydrant)
    case .mailbox: model = .init("prop.mailbox", Props.mailbox)
    case .planter(let seed):
      let variant = (seed >> 8) & 3, wilted = ruinClearsLeisure(at: xy(prop.x, prop.y))
      model = .init("prop.planter.\(variant).\(wilted)") { Props.planter(variant: variant, wilted: wilted) } }
    return damagedFixture(model, at: xy(prop.x, prop.y)) }
  private static let campTentVoxelKeys = ["camp-tent-0", "camp-tent-1", "camp-tent-2"]
  private static let occupiedCampTentVoxelKeys = ["camp-tent-0.occupied", "camp-tent-1.occupied", "camp-tent-2.occupied"]
  private static let campBenchVoxelKeys = ["camp-bench-0", "camp-bench-1"]
  func visitCamps(in visible: CGRect, _ visit: (Int, CitySceneStaticPaths.Campground) -> Void) { let keepout = staticPaths.canyon?.bay
    for (i, camp) in staticPaths.campgrounds.enumerated() where visible.contains(camp.center.cityProjection) && keepout?.isWithin(6, of: camp.center) != true { visit(i, camp) } }
  func campState(_ i: Int, _ camp: CitySceneStaticPaths.Campground, _ frame: CityFrameState, _ date: Date) -> CityCampgroundState {
    .init(roster: frame.campground, camp: i, center: camp.center, seed: camp.seed, policy: frame.policy, beat: frame.beat, date: date, stokedAt: frame.campfireStokes[i], reduceMotion: reduceMotion) }
  private func drawCampgroundClearings(_ context: inout CanvasInk, _ pass: Pass) {
    let clearing = atmosphere.grade.vegetation(RGB.mix(Paint.ground, Paint.paper, 0.14), top: true)
    let color = pass.field.sky.surface(clearing, material: .meadow).color.opacity(0.74)
    visitCamps(in: pass.visible.padded(44, 24)) { index, camp in
      guard !pass.frame.campground.tents(index).isEmpty else { return }
      Grid.wash(&context, at: camp.center.cityProjection, rx: 40, ry: 20, color: color) } }
  private func drawConduits(_ context: inout CanvasInk, _ pass: Pass, trench: Bool) {
    let field = pass.frame.directives.world.field, scale = pass.field.detail.density
    guard !field.conduits.isEmpty else { return }
    var jacket = Path(), wire = Path(), holes = Path()
    func riser(_ plot: CityPlot) -> SIMD3<Double>? {
      guard !plot.isCivic, let roof = eraHost(for: plot) ?? visiblePavilions(for: plot).first else { return nil }
      return pavilionRoof(plot, roof).xyz + SIMD3(0, 0, 0.48)
    }
    for edge in field.conduits {
      let a = scape.plots[edge.a], b = scape.plots[edge.b]
      let length = a.footprint.cityCenter.cityDistance(b.footprint.cityCenter)
      guard (length > 40) == trench else { continue }
      let life = Float(edge.integrity.x), health = Double(Curve.ss(-0.1, 0.3, life))
      guard health > 0 else { continue }
      let seed = Parcels.unit(edge.id), phase = (reduceMotion ? 0 : edge.phase) + 3 * seed
      var distance = 0.0, dots = Path()
      func segment(_ start: SIMD3<Double>, _ end: SIMD3<Double>) {
        let l = simd_length(end - start)
        guard l > 1e-6 else { return }
        defer { distance += l }
        let p = Iso.project(start.x, start.y, start.z), q = Iso.project(end.x, end.y, end.z)
        guard CGRect.citySpan(p, q).cityInset(-4).intersects(pass.visible) else { return }
        Grid.screen.addLine(&jacket, from: p, to: q, cells: trench ? 1 : 2)
        Grid.detail.addLine(&wire, from: p.shifted(0, -Grid.native.pitch), to: q.shifted(0, -Grid.native.pitch))
        func mark(_ interval: Double, _ offset: Double, _ paint: (CGPoint) -> Void) {
          var d = offset + interval * ceil((distance - offset) / interval) - distance
          while d < l { paint(.init(x: p.x + (q.x - p.x) * d / l, y: p.y + (q.y - p.y) * d / l)); d += interval }
        }
        if trench { mark(6, 0) { Grid.detail.addDisc(&holes, at: $0, rx: 1.75, ry: 0.9) } }
        mark(3, phase) { Grid.native.addCell(&dots, at: $0, cells: max(1, Int((2.2 / (scale * Grid.native.pitch)).rounded()))) }
      }
      if trench {
        guard let path = edge.trench, path.count >= 2 else { continue }
        for i in 1..<path.count { let p = path[i - 1], q = path[i]; segment(.init(p.x, p.y, 0.02), .init(q.x, q.y, 0.02)) }
      } else if let start = riser(a), let end = riser(b) {
        let sag = 0.04 * length + Double(Structure.spanSag(life))
        var last = start
        for i in 1...16 {
          let u = Double(i) / 16, next = start + (end - start) * u - SIMD3(0, 0, 4 * sag * u * (1 - u))
          segment(last, next); last = next
        }
      }
      let intensity = (0.35 + 0.65 * edge.conductance) * health * (1 - edge.sag)
      context.paint(jacket, FX.color(0x243348).opacity(0.88 * health))
      context.paint(wire, FX.color(0x7690A2).opacity(0.8 * health))
      context.paint(dots, FX.color(edge.fabric ? 0xFFCE65 : 0x6FEAFF).opacity(intensity))
      jacket = Path(); wire = Path()
    }
    if trench { context.paint(holes, FX.color(0x334655)) }
  }
  private func drawMedicalPavement(_ pavement: inout CanvasInk, _ pass: Pass) {
    let visible = pass.visible.padded(36, 36)
    for (site, h) in zip(staticPaths.hospitalSites, pass.frame.directives.world.medicine.hospitals) {
      CityHospitalGround.drawOverflowBays(in: &pavement, site: site, additional: Double(h.ambulances.count - site.bays.count), sky: pass.field.sky, visible: visible)
      if h.spillCount > 0 {
        CityHospitalGround.drawTriageTint(in: &pavement, site: site, density: h.tents, depth: h.triageDepth, sky: pass.field.sky, visible: visible)
      }
    }
  }
  private func enqueueMedical(_ pass: Pass, into queue: inout DrawQueue) {
    let world = pass.frame.directives.world, still = reduceMotion, visible = pass.visible.padded(36, 36)
    for (index, pair) in zip(staticPaths.hospitalSites, world.medicine.hospitals).enumerated() {
      let (site, h) = pair, prefix = "hospital-\(index)"
      let box = site.building.cityBox(0, 9), c = Anchor3D(site.buildingCenter)
      if visible.intersects(box.projectedBounds) {
        let load = Double(h.ward.count) / Double(h.site.beds), door = 1 - Curve.ss(0.15, 0.65, world.beat - h.lastTransfer)
        pass.paint(&queue, .init(prefix, c, box: box)) { painter, ink in
          painter.drawHospital(&ink, site: site, look: .init(occupancy: load, doorOpen: door), sample: pass.sample,
            powered: !pass.painter.power.lampOut(site.center, publicSafety: true), load: h.omega, shadow: painter.shadowLighting != nil)
        }
      }
      guard h.spillCount > 0 else { continue }
      func prop(_ id: String, _ point: CGPoint, _ key: String, _ opacity: Double, _ build: @escaping () -> Stack) {
        guard visible.contains(point.cityProjection) else { return }
        let geometry = CityStackLibrary.shared.model(key, build: build)
        let entity = Entity(prefix + id, Anchor3D(point), box: geometry.worldBox(at: point, z: 0, angle: site.angle))
        pass.sprites.put(&queue, entity, Model(key, build), angle: site.angle, opacity: opacity)
      }
      for i in h.cots.keys.sorted() { prop("-cot-\(i)", site.cell(i), "triage.cot", 1) { Props.triageCot() } }
      for i in 0..<Int(ceil(h.tents)) {
        let level = min(1, h.tents - Double(i))
        prop("-tent-\(i)", site.cell(i), "triage.tent", level) { Props.triageTent() }
      }
      let strobes = h.tents * 0.25 * Curve.ss(1, 2, h.omega)
      for i in 0..<Int(ceil(strobes)) {
        let blue = still || Motion.cycle(pass.time + Double(i) * 0.5, period: 1) < 0.5
        let p = site.cell(i * 4).cityShift(site.street, 0.88)
        prop("-strobe-\(i)", p, "triage.strobe.\(blue)", min(1, strobes - Double(i))) {
          Props.strobe(blue ? 0x428AFF : 0xF4F8FF)
        }
      }
      for i in 0..<Int(ceil(h.floodlights)) {
        prop("-light-\(i)", site.mast(i), "triage.light", min(1, h.floodlights - Double(i))) { Props.triageFloodlight() }
      }
    }
  }
  func gatherDistrictLights(into field: CityVoxelFrame, plan: CityRenderPlan, visible: CGRect) {
    for plot in plan.visiblePlots where !plot.isCivic {
      guard let site = field.directives.sites[plot.id], site.axes[.burn].age > 0,
            let roof = eraHost(for: plot) ?? visiblePavilions(for: plot).first else { continue }
      let anchor = pavilionRoof(plot, roof), beta = site.depth(.burn)
      field.add(CityMedicalLights.burnoutBeacon(at: SIMD3<Float>(anchor.xyz), beta: beta, scale: beta,
          time: field.time, night: field.sample.night, reduceMotion: reduceMotion))
    }
    for district in field.directives.world.field.districts {
      for stamp in district.stamps where stamp.kit == .vending || stamp.kit == .barrel {
        guard visible.contains(stamp.center.cityProjection) else { continue }
        let source = stamp.kit == .barrel ? Units.world(Units.barrelHeight + 2) : 0.6
        let p = SIMD3(Float(stamp.center.x), Float(stamp.center.y), Float(staticPaths.terrain.elevation(stamp.center.x, stamp.center.y) + source))
        if stamp.kit == .vending { field.add(CityMedicalLights.vending(at: p, level: 1, night: field.sample.night)) }
        else { field.add(CityMedicalLights.hearth(at: p, flame: 1, time: field.time, night: field.sample.night, reduceMotion: reduceMotion)) }
      }
    }
  }
  private func enqueueDistricts(_ pass: Pass, into queue: inout DrawQueue) {
    let world = pass.frame.directives.world

    for d in world.field.districts {
      guard let area = world.field.bounds[d.id] else { continue }
      let foot = area.cityCenter, anchor = Anchor3D(foot)
      let key = AccretionQueue.Key.district(d.id)
      let distance = anchor.projected.cityDistance(pass.visible.cityCenter)
      guard !d.stamps.isEmpty || Self.accretion.layers[key] != nil else { continue }
      let state = Self.accretion.present(key, .district(d), distance: distance)
      func enqueue(_ model: AccretionQueue.Model, _ opacity: Double) {
        guard opacity > 0, case let .district(district) = model, !district.stamps.isEmpty else { return }
        let bounds = district.stamps.reduce(CGRect.null) { $0.union($1.rect) }
        let box = bounds.cityBox(0, district.visualHeight)
        guard pass.visible.intersects(box.projectedBounds) else { return }
        let name = district.key
        let entity = Entity(name, anchor, box: box, order: Iso.sortKey(x: bounds.minX, y: bounds.minY, z: box.minZ), target: .plot(d.id))
        pass.paint(&queue, entity, casts: false, opacity: opacity) { painter, ink in
          painter.drawVoxel(context: &ink, key: name, at: anchor.projected, nearbyLights: false) {
            district.model(at: foot) { max(0, staticPaths.terrain.elevation($0.x, $0.y)) }
          }
        }
      }
      enqueue(state.base, 1 - state.alpha); enqueue(state.overlay, state.alpha)
    }
  }
  nonisolated private static let logCamps = ProcessInfo.processInfo.environment["CITY_CAPTURE_MAP"] == "1"
  // Sort tents, logs and hearth independently so campers can sit behind them.
  private func enqueueCampgrounds(_ pass: Pass, into queue: inout DrawQueue) {
    typealias Layout = CityCampgroundLayout
    visitCamps(in: pass.visible.padded(48, 42)) { index, camp in
      let frame = pass.frame, state = campState(index, camp, frame, pass.date), angle = camp.headingStep, prefix = "campground-\(index)-"
      guard !state.entries.isEmpty else { return }
      let clearance = Self.logCamps ? Layout.tents.lazy.map { camp.tentHearthClearance(camp.worldRect($0).cityInset(-Layout.guyRopePadding)) }.min()! : 0
      func loggedID(_ id: String, _ key: String) -> String {
        let name = prefix + id
        if Self.logCamps {
          print("campground.parts \(name) -> \(key) heading=\(angle) minTentClearance=\(clearance)")
          precondition(!id.hasPrefix("bench-") || key == "camp-\(id)", "\(name) has model key \(key)") }
        return name }
      func part(_ id: String, _ piece: Layout.Part, _ model: Model, pack: Bool = false, shadow: Model? = nil) {
        let base = camp.worldRect(piece), rect = pack ? base.union(camp.worldRect(piece.backpack)) : base
        let box = WorldBox(rect, height: piece.height), entity = Entity(loggedID(id, model.key), .init(rect.midX, rect.midY),
          box: box, visual: box.projectedBounds.cityInset(-2), target: .campground(index))
        let damaged = damagedFixture(model, at: base.cityCenter)
        pass.sprites.put(&queue, entity, damaged, at: base.cityCenter.cityProjection, angle: angle, scale: Units.campgroundScale, silhouette: damaged.key == model.key ? shadow : nil) }
      // Residents own the clearing. Resolve the surrounding belt from their actual ages,
      // not from the number of plots or a snapshot-wide idle flag.
      let members = state.entries.reduce(0.0) { $0 + Double($1.people.count) * ($1.pack.map { 1 - Curve.ss(0, 3, $0.distance(to: pass.date)) } ?? 1) }
      if members > 0, let age = state.entries.map(\.age).max(), age > 0 {
        let amounts = CityDistrictRungs.shantytown(.init(age: age), members: members)
        var cell = 8
        let seed = UInt64(truncatingIfNeeded: camp.seed)
        for amount in amounts where amount.kit != .bedroll && amount.kit != .mat && amount.kit != .planks {
          let recipe = amount.kit.recipe, radius = recipe.radius
          for i in amount.slots {
            let p = CityDistrictRungs.shackSite(cell, around: camp.center, seed: seed)
            cell += 1
            guard pass.visible.padded(12, 18).contains(p.cityProjection), staticPaths.groundWorldBounds.contains(p),
                  staticPaths.pathGraph.clearance(at: p, upTo: radius + 0.34) >= radius + 0.34,
                  staticPaths.occupancy.isClear(rect: p.citySquare(radius), clearances: Self.hammererBlockers) else { continue }
            let ground = staticPaths.terrain, z = ground.elevation(p.x, p.y)
            let x = recipe.halfX, y = recipe.halfY
            guard ground.elevation(p.x - x, p.y - y) == z, ground.elevation(p.x - x, p.y + y) == z,
                  ground.elevation(p.x + x, p.y - y) == z, ground.elevation(p.x + x, p.y + y) == z else { continue }
            let anchor = Anchor3D(p, z)
            let box = p.citySquare(radius).cityBox(z, z + 2.2), name = "belt-\(amount.kit.rawValue)"
            let entity = Entity(prefix + name + "-\(i)", anchor, box: box, target: .campground(index))
            let fraction = amount.fraction(i)
            pass.sprites.put(&queue, entity, .init(name) { recipe.model }, angle: angle, opacity: fraction)
          }
        }
      }
      let hearth = Model("camp-hearth", Props.campHearth)
      part("fire", Layout.hearth, state.fireIntensity > 0 ? Model("campfire-coals", Props.campfireCoals) : hearth, shadow: hearth)
      for entry in state.entries {
        let i = entry.slot, tent = Layout.ringTent(i)
        let pitched = entry.people.isEmpty || entry.age >= 60 + Double(cityStableByteHash(entry.key) & 255) * 0.70
        if entry.packing(at: pass.date) || !pitched {
          part("bedroll-\(i)", .init(center: tent.center, half: Layout.bedroll.half, height: Layout.bedroll.height), .init("camp-bedroll", Props.campBedroll))
        } else if entry.pack == nil { let plain = Model(Self.campTentVoxelKeys[i % 3]) { Props.campTent(index: i) }
          let model = frame.policy.campersOutside ? plain : Model(Self.occupiedCampTentVoxelKeys[i % 3]) { Props.campTent(index: i, occupied: true) }
          part("tent-\(i)", tent, model, pack: true, shadow: plain) } }
      if state.tentCount > 0 {
        for (i, bench) in Layout.benches.enumerated() { part("bench-\(i)", bench, .init(Self.campBenchVoxelKeys[i]) { Props.campBench(index: i) }) }
        part("thermos", Layout.thermos, .init("camp-thermos", Props.campThermos)) }
      if state.fireIntensity >= Props.campfireCoalsThreshold {
        let seconds = pass.time + Double(camp.seed % 251) / 29, ember = Anchor3D(camp.center, Props.campfireCoalHeight)
        let plume = VolumetricPlume(reduceMotion ? 0 : seconds, frame.mood.wind), flash = sin((state.stokeProgress ?? 0) * .pi)
        let box = camp.worldRect(Layout.hearth).cityBox(0.4, 1.6)
        queue.enqueue(.init(loggedID("plume", "campfire-plume"), ember, box: box, bounds: box.projectedBounds.padded(10, 10))) {
          plume.fire($0, ember, size: 0.39 + flash * 0.13, strength: Curve.unit(state.fireIntensity * 1.35 + flash * 0.18)) } }
      if Self.logCamps {
        let tentPrefix = prefix + "tent-", rendered = queue.entities.lazy.map(\.id).filter { $0.hasPrefix(tentPrefix) }.sorted()
        let expected = state.entries.filter { $0.pack == nil && ($0.people.isEmpty || $0.age >= 60 + Double(cityStableByteHash($0.key) & 255) * 0.70) }
          .map { tentPrefix + "\($0.slot)" }.sorted()
        precondition(rendered == expected && clearance >= Layout.hearthClearance, "\(prefix) tents \(rendered), expected \(expected); clearance \(clearance)") } } }
  func lampFixture(at point: CGPoint, baseZ: Float = 0) -> CityPixelLight.Lamp? {
    let wear = roadCondition?.lamps[CityFootKey(point)] ?? 0
    guard !wear.footingsOnly, roadCondition?.closures.blocks(point, point) != true else { return nil }
    let fixtures = worldSnapshot?.fixtures, fixture = fixtures?.fixture(at: point)
    let x = fixture.flatMap { fixtures?.x[$0] }.map { Float($0) } ?? 1
    let n = fixture.flatMap { fixtures?.direction($0) } ?? SIMD2<Float>(1, 0)
    let arc = fixture.map { i in fixtures?.arcs.contains { $0.fixture == i } == true } ?? false
    let level = wear >= 0.25 || power.lampOut(point) ? 0 : Double(1 - Curve.ss(0, 0.25, wear)) * Double(Structure.light(x)) * (arc ? 0.4 : 1)
    let angle = Structure.bend(x) * .pi / 180, h = Props.lanternLightHeight - 3 / Float(Units.groundTexelsPerWorldUnit)
    let head = SIMD3(Float(point.x) + n.x * h * sin(angle), Float(point.y) + n.y * h * sin(angle), baseZ + Props.lanternLightHeight + h * (cos(angle) - 1))
    let charged = level > 0 && CityPixelLight.Lamp.charged(at: point, rim: voxelFrame?.directives.fantasy.cthulhu?.energizedRim)
    return .init(head: head, direction: n, integrity: x, level: level, abyssal: charged, arcing: arc) }
  private func lantern(at point: CGPoint, lighting: Light, baseZ: Float = 0) -> (model: Model, angle: Int, sparks: CityLiveDraw?)? {
    guard let lamp = lampFixture(at: point, baseZ: baseZ) else { return nil }
    let off = lamp.level == 0, abyssal = lamp.abyssal, x = lamp.integrity, n = lamp.direction
    let intensity = lamp.level * max(abyssal ? 0.55 : 0, voxelFrame?.localIntensity ?? lighting.localLightIntensity)
    let step = min(8, Int((intensity * 8).rounded()))
    let b = Int((Structure.bend(x) / 16).rounded()), g = Int((2 * Curve.ss(0.2, 0.6, x)).rounded())
    let angle = b == 0 ? 0 : bearing(CGFloat(atan2(n.y, n.x)))
    let model = Model("prop.lantern.\(step).\(off).\(abyssal).b\(b).g\(g)") {
      Props.lantern(emission: UInt8(step * 30), blackedOut: off, abyssal: abyssal, bend: Float(b) * .pi * 16 / 180, glass: Float(g) / 2) }
    guard let world = worldSnapshot, lamp.arcing else { return (model, angle, nil) }
    let head = lamp.head, age = world.alpha, still = reduceMotion
    return (model, angle, { context in
      let p = Iso.project(head)
      var sparks = Path()
      for i in 0..<(still ? 1 : 6) {
        let t = CGFloat(age) + CGFloat(i) * 0.06
        sparks.spark(xy(p.x + CGFloat(i - 3) * t * 3, p.y - 6 * t + 13 * t * t), 2) }
          if !still { context.pixels(FX.color(0xCFE8FF).opacity(0.40 * (1 - age))) { Grid.detail.addDisc(&$0, at: p, rx: 5, ry: 5, fringe: true) } }
      FX.fill(&context, sparks, 0xFFE889, 1 - 0.7 * age) }) }
  // MARK: - Trees
  struct TreeWind { let beat, speed: Double
    var gust: Double = 0 }
  func drawVehicle(context: inout CityInk, car: CityVehicle, headlightsOn: Bool = false, hazardOn: Bool = false) {
    let pose = car.pose, appearance = CityVoxelVehicles.appearance(for: car, headlightsOn: headlightsOn && shadowLighting == nil,
                           hazardOn: hazardOn && shadowLighting == nil, braking: car.braking && shadowLighting == nil)
    drawVoxel(context: &context, key: appearance.cacheKey, at: pose.foot.projected,
         angle: pose.angle, surfaceZ: pose.foot.z, scale: Units.Vehicle.scale) { appearance.build() } }
  // MARK: - Backdrop
  private static let starPositions: [(x: CGFloat, y: CGFloat, radius: CGFloat)] = (0..<46).map { index in let hash = UInt(bitPattern: cityStableByteHash("atlas-star-\(index)"))
    return (CGFloat(hash % 997) / 997, CGFloat((hash >> 10) % 991) / 991, 0.0011 + CGFloat((hash >> 20) % 3) * 0.0005) }
  private static let _cachedStarTwinkles = CityRasterLocal<(step: Int, values: [Double])> { (.min, [Double](repeating: 0, count: starPositions.count)) }
  private static var cachedStarTwinkles: (step: Int, values: [Double]) { get { _cachedStarTwinkles.value } _modify { yield &_cachedStarTwinkles.value } }
  private static let backdropCloudRows: [(seed: Double, y: CGFloat, pace: Double, scale: CGFloat, opacity: Double)] = [(0.14, 0.10, 0.85, 0.85, 0.80),
    (0.78, 0.14, 1.05, 0.95, 0.85), (0.34, 0.22, 0.95, 0.75, 0.72),
    (0.20, 0.83, 0.70, 1.30, 0.90), (0.92, 0.88, 0.62, 1.20, 0.88), (0.46, 0.95, 0.80, 1.55, 0.95)]
  func drawBackdrop(context: inout CityInk, size: CGSize, sample: CityPalette.Sample,
    beat: Double, date: Date, atmosphere: CityAtmosphere = .june, wind: Double = ClusterMood.calm.wind, cloudTravel: Double? = nil,
    shootingStars: [CityFantasyFrame.ShootingStar] = [], omens: CitySkyOmens = CitySkyOmens(frame: .empty)) {
    Self.drawBackdropPaper(context: &context, size: size, sample: sample, dread: omens.dread, atmosphere: atmosphere)
    drawBackdropSky(context: &context, size: size, sample: sample, beat: beat, date: date, atmosphere: atmosphere, wind: wind, cloudTravel: cloudTravel, shootingStars: shootingStars, omens: omens)
  }
  static func drawBackdropPaper(context: inout CityInk, size: CGSize, sample: CityPalette.Sample, dread: Double, atmosphere: CityAtmosphere = .june) {
    let sky = Self.sky(sample, atmosphere), overcast = 0.7 * sky.grade.overcast
    let top = RGB.mix(sky.palette.skyTop, sky.surface(cityRGB(0x7E8794)), overcast)
    let grey = RGB.mix(sky.palette.skyHorizon, sky.mist, overcast)
    let horizon = RGB.mix(grey, cityRGB(0xE3E8EE), 0.25 * atmosphere.frozen * (1 - sample.night))
    // The world floats: below the horizon there is only brighter haze.
    let sheet = RGB.mix(horizon, cityRGB(0xEEF4F8), 0.55 * (1 - sample.night))
    let normal = [top, RGB.mix(top, horizon, 0.58), horizon, sheet, sheet]
    let doom = [inkRGB(30, 21, 42), inkRGB(119, 36, 61), inkRGB(177, 67, 71), inkRGB(69, 34, 55), inkRGB(33, 23, 43)]
    let stops = zip([0.0, 0.22, 0.44, 0.7, 1], zip(normal, doom)).map { ($0.0, RGB.mix($0.1.0, $0.1.1, dread)) }
    var upper = 1
    for row in 0..<40 { let f = (Double(row) + 0.5) / 40
      while f > stops[upper].0 { upper += 1 }
      let (a, from) = stops[upper - 1], (b, to) = stops[upper], ink = RGB.mix(from, to, (f - a) / (b - a))
      let y = (size.height * CGFloat(row) / 40).rounded(.up), end = (size.height * CGFloat(row + 1) / 40).rounded(.up)
      context.paint(region(0, y, size.width, end - y), ink.color) } }
  func drawBackdropSky(context: inout CityInk, size: CGSize, sample: CityPalette.Sample, beat: Double, date: Date,
    atmosphere: CityAtmosphere, wind: Double, cloudTravel: Double?, shootingStars: [CityFantasyFrame.ShootingStar], omens: CitySkyOmens) {
    let unit = min(size.width, size.height), time = reduceMotion ? 0 : beat, celestialVisibility = Weather.celestialVisibility(overcast: atmosphere.overcast)
    let travel = reduceMotion ? 0 : cloudTravel ?? time * Weather.cloudDriftSpeed(wind: wind)
    if sample.night > 0.3 { let step = Int(floor(time * 8))
      if Self.cachedStarTwinkles.step != step { Self.cachedStarTwinkles.step = step
        for index in Self.starPositions.indices { Self.cachedStarTwinkles.values[index] = Weather.starTwinkle(index: index, time: Double(step) / 8) } }
      let strength = 0.62 * min(1, (sample.night - 0.3) / 0.5) * celestialVisibility * (1 - omens.dread), pigment = Paint.moon.color
      for (index, star) in Self.starPositions.enumerated() { let r = unit * star.radius, center = xy(star.x * size.width, star.y * size.height * 0.46), fade = 1 - Double(star.y) * 0.6
        context.paint(center.centered(2 * r, 2 * r), pigment.opacity(strength * fade * Self.cachedStarTwinkles.values[index])) }
      let pixel = max(1, (unit / 320).rounded())
      for star in shootingStars { FX.drawShootingStar(context: &context, star: star, size: size, pixel: pixel, alpha: min(1, strength * 1.6)) } }
    if !reduceMotion { let pulse = omens.lightning(time) * max(omens.abyssLevel, CitySkyOmens.phi(omens.storm)) * Curve.ss(0.35, 0.9, omens.storm), step = (size.height / 40).rounded(.up)
      if pulse > 0 { for row in 0..<13 {
        FX.fill(&context, Path(region(0, CGFloat(row) * step, size.width, step)), 0x97FFDA, (0.26 - 0.02 * Double(row)) * pulse)
      } } }
    drawPixelBackdropClouds(context, size: size, sample: sample, travel: travel, overcast: atmosphere.overcast)

    if sample.sunOpacity > 0 { drawPixelSun(context.shaded(sample.sunOpacity * celestialVisibility * (1 - omens.dread)), size: size, sample: sample) }
    let blackStars = omens.blackStarVisibility(night: sample.night)
    if blackStars > 0 { let presence = blackStars
      for (index, moon) in CitySkyOmens.moons.enumerated() {
        let diameter = (index == 0 ? 0.079 : 0.050) * unit, center = xy(size.width * moon.x, size.height * moon.y)
        Grid.wash(&context, at: center, rx: diameter * 0.78, ry: diameter * 0.72, color: FX.color(0xE27D67).opacity(0.37 * omens.dread))
        drawPixelMoon(context, center: center, diameter: diameter, presence: presence * 0.86, waxing: index == 0) }
      var eclipse = FX.Particles()
      for (index, star) in CitySkyOmens.blackStars.enumerated() {
        let p = max(1, (unit * (index % 3 == 0 ? 0.0022 : 0.0015)).rounded()), x = (star.x * size.width / p).rounded() * p, y = (star.y * size.height / p).rounded() * p
        for row in -3...3 { let w = CGFloat([2, 1, 0, 0][abs(row)]), strip = region(x - w * p, y + CGFloat(row) * p, p * (2 * w + 1), p)
          eclipse.base.addRect(strip.insetBy(dx: -p * 0.6, dy: -p * 0.6))
          eclipse.middle.addRect(strip) } }
      eclipse.draw(&context, (0xF4D895, presence * 0.68), (0x100F20, presence))
    }
    let presence = sample.moonOpacity * celestialVisibility * (1 - blackStars)
    guard presence > 0 else { return }
    let center = Self.printedCelestialAnchor(arc: CityLighting.celestialPosition(palette: sample))
    drawPixelMoon(context, center: xy(size.width * center.x, size.height * center.y), diameter: unit * 0.11, presence: presence, waxing: CityLighting.waxing(at: date)) }
  static func printedCelestialAnchor(arc position: CGPoint) -> CGPoint { xy(0.5 + 0.37 * tanh(3 * ((position.x - 0.48) / 0.30)), 0.075 + 0.065 * position.y) }
  private func drawPixelBackdropClouds(_ context: CanvasInk, size: CGSize, sample: Day, travel: Double, overcast: Double) {
    let q = Curve.ss(0.3, 0.8, overcast), body = RGB.mix(sample.skyHorizon, RGB.mix(Paint.paper, sample.skyTop, q), 0.52 + 0.17 * q)
    let base = RGB.mix(body, Paint.ink, 0.17 + 0.20 * q), rim = RGB.mix(body, Paint.paper, 0.36 - 0.24 * q)
    let unit = min(size.width, size.height), scale = max(1, unit / (390 - 135 * q))
    for (index, row) in Self.backdropCloudRows.enumerated() {
      let x = Weather.wrappedCloudX(seed: row.seed, travel: travel * row.pace, padding: 0.43), point = xy((size.width * CGFloat(x)).rounded(), (size.height * row.y).rounded())
      let alpha = row.opacity * (0.58 + 0.24 * q) * (1 - 0.38 * sample.night)
      cloud(context.shaded(alpha), at: point, scale: scale, flip: !index.isMultiple(of: 2), inks: (base.color, body.color, rim.color.opacity(0.64))) } }
  func islandShadow(for pose: SitePose, receiverZ: CGFloat, lighting: CityLighting.Sample) -> CGRect {
    let r = pose.site.footprint, gap = pose.deckZ - receiverZ, delta = lighting.displacement(height: gap)
    let center = Iso.project(r.midX + delta.width, r.midY + delta.height, receiverZ), span = (r.width + r.height) * max(0.30, 0.53 - 0.008 * gap)
    return center.centered(2 * (span * Iso.s), 2 * (span * Iso.fy)) }
  /// Sunlight catching the ripples. The lattice coarsens with distance, so the bay carries the same calm sparkle at any zoom.
  func drawBayGlints(context: inout CityInk, canyon: CanyonTerrain, visible: CGRect, sample: CityPalette.Sample, scale: CGFloat, time: Double, wind: Double) {
    guard visible.intersects(canyon.paint.waterBounds) else { return }
    let pitch = 3 * pow(2, max(0, ceil(log2(0.62 / max(scale, 0.01))))), rim = canyon.rim, unit = max(0.5, 1 / max(0.01, scale * context.displayScale))
    let window = Iso.groundWindow(visible.offsetBy(dx: 0, dy: CanyonTerrain.waterZ * Iso.fz)).union(Iso.groundWindow(visible)).intersection(rim), clock = reduceMotion ? 0 : time
    guard !window.isNull, pitch.isFinite else { return }
    var faint = Path(), bright = Path()
    let columns = Int(((window.minX - rim.minX) / pitch).rounded(.down))...Int(((window.maxX - rim.minX) / pitch).rounded(.up))
    let rows = Int(((window.minY - rim.minY) / pitch).rounded(.down))...Int(((window.maxY - rim.minY) / pitch).rounded(.up))
    for row in rows { for column in columns {
      let hash = UInt64(bitPattern: Int64(column &* 73_856_093 ^ row &* 19_349_663)) &* 0x9E37_79B9_7F4A_7C15, period = 3.6 + Double(hash >> 60) * 0.22
      let phase = (clock / period + Double((hash >> 40) & 1023) / 1024).truncatingRemainder(dividingBy: 1), swell = sin(phase * .pi)
      // Ripples travel in wind lanes; most of the bay stays glassy.
      let u = Double(column) * Double(pitch), v = Double(row) * Double(pitch), lane = sin(u * 0.052 + 1.4 * sin(v * 0.031) - clock * 0.05) + 0.8 * sin(v * 0.083 - u * 0.027)
      guard phase < 0.62, swell > 0.42, lane > 0.35 else { continue }
      let x = rim.minX + (CGFloat(column) + CGFloat((hash >> 20) & 255) / 255) * pitch + CGFloat(phase * (0.5 + wind)) * pitch * 0.3
      let point = CGPoint(x: x, y: rim.minY + (CGFloat(row) + CGFloat((hash >> 28) & 255) / 255) * pitch)
      guard let level = canyon.waterSurface(at: point) else { continue }
      let foot = Iso.project(point.x, point.y, level), run = unit * CGFloat(3 + (hash >> 36) & 3) * (swell > 0.8 ? 1.4 : 1)
      let origin = xy((foot.x / unit).rounded() * unit, (foot.y / unit).rounded() * unit)
      // A ripple is a short family of lines that widens as it settles, never one stray dash.
      for line in 0..<3 { let reach = run * [1.3, 0.8, 0.45][line], drift = CGFloat((hash >> (UInt64(line) * 5)) & 7) - 3.5
        faint.addRect(region((origin.x - reach + drift * unit).rounded(.down), origin.y - CGFloat(line) * 3 * unit, reach * 2, unit)) }
      if swell > 0.86 { bright.addRect(region(origin.x - run * 0.3, origin.y - 3 * unit, run * 0.6, unit)) } } }
    let ink = nightified(cityRGB(0xE9FFF6), sample: sample, attenuation: 0.5)
    context.paint(faint, ink.opacity(0.17 - 0.07 * sample.night))
    context.paint(bright, ink.opacity(0.34 - 0.16 * sample.night)) }
  /// Foam carried down the channel. It is what shows which way the water runs.
  func drawCurrent(context: inout CityInk, canyon: CanyonTerrain, visible: CGRect, sample: CityPalette.Sample, scale: CGFloat, time: Double) {
    guard let channel = canyon.bay.channel else { return }
    let clock = reduceMotion ? 0 : time, unit = max(CityPixelGrid.texel * 2, 1 / max(0.01, scale * context.displayScale)), grid = CityPixelGrid(pitch: unit), brink = channel.brink
    var slow = Path(), fast = Path()
    for n in 0..<Int(channel.length * 2.2) { let seed = UInt64(n) &* 0x9E37_79B9_7F4A_7C15, home = CGFloat(seed >> 48) / 65_536, rapid = n % 5 < 3
      let from = rapid ? brink - 4 : 6, run = rapid ? channel.foot - brink : brink - 6, speed = rapid ? 5.5 : 1.8, t = Motion.cycle(Double(home) * Double(run) + clock * speed, period: Double(run))
      let l = from + CGFloat(t), across = (CGFloat(seed >> 32 & 0xFFFF) / 65_536 - 0.5) * 2 * (CityChannel.clearHalf + 0.6), p = channel.point(along: l, across: across), q = channel.point(along: l + (rapid ? 1.3 : 0.8), across: across)
      guard canyon.bay.crossing(at: p) == nil, let z = canyon.waterSurface(at: p), let end = canyon.waterSurface(at: q) else { continue }
      let a = Iso.project(p, z), b = Iso.project(q, end)
      guard visible.contains(a) else { continue }
      if rapid { grid.addLine(&fast, from: a, to: b) } else { grid.addLine(&slow, from: a, to: b) } }
    let ink = nightified(cityRGB(0xF2FFFB), sample: sample, attenuation: 0.55)
    context.paint(slow, ink.opacity(0.34)); context.paint(fast, ink.opacity(0.7)) }
  func drawCanyonReceivers(context: inout CityInk, canyon: CanyonTerrain, plan: CityRenderPlan, lighting: CityLighting.Sample) {
    guard lighting.shadowOpacity > 0, plan.visibleRect.intersects(canyon.paint.waterBounds) else { return }
    // The bay's outline is a long path to clip against, while the islands and the sun hold still between polls.
    struct Cast: Hashable { let source: UInt64, x, y, opacity: Double }
    let z = CanyonTerrain.waterZ, scale = Units.islandScale, alpha = lighting.shadowOpacity * 0.5
    var casts: [(stamp: CityVoxelCache.Stamp, pivot: CGPoint)] = [], reach = CGRect.null
    for plot in plan.lightPlots where plot.isCivic { let pose = sitePose(for: plot)
      guard pose.powered, plan.visibleRect.intersects(islandShadow(for: pose, receiverZ: z, lighting: lighting)),
            let cast = voxelFrame?.decks[plot.id]?.cast else { continue }
      let pivot = Iso.project(plot.middle, z)
      casts.append((cast, pivot)); reach = reach.union(Iso.bounds(cast.silhouette, at: pivot, scale: scale)) }
    guard !casts.isEmpty else { return }
    context.still([AnyHashable(scape.layoutID)] + casts.map { AnyHashable(Cast(source: $0.stamp.id, x: $0.pivot.x, y: $0.pivot.y, opacity: alpha)) }, covering: reach.intersection(canyon.paint.waterBounds)) { ink in
      let water = ink.clipped(canyon.paint.water).shaded(alpha)
      for (stamp, pivot) in casts { stamp.draw(in: water, at: pivot, scale: scale, frame: voxelFrame) } } }
  private static let chasmMistBanks: [(x: Double, y: CGFloat, pace: Double, scale: CGFloat, flip: Bool)] = (0..<9).map { index in
      let row = index / 3, column = index % 3, hash = UInt(bitPattern: cityStableByteHash("chasm-cloud-bank-\(row)-\(column)"))
      return ((Double(column) + 0.5 + (Double(hash % 47) / 47 - 0.5) * 0.46) / 3, 0.22 + 0.62 * (CGFloat(row) + 0.5) / 3, 0.54 + 0.20 * Double(row), 1.0 + CGFloat((hash >> 12) % 5) * 0.1, (hash >> 16) % 2 == 1)
    }
  private static let chasmMistStamp: (body: Path, shadow: Path, highlight: Path) = { var body = Path(), shadow = Path(), highlight = Path()
    for lobe in 0..<4 { let hash = UInt(bitPattern: cityStableByteHash("chasm-mist-lobe-\(lobe)")), x = CGFloat(lobe * 20 - 30), y = CGFloat(Int(hash % 5) - 2) * 2
      let rx = CGFloat(17 + (hash >> 6) % 15), ry = CGFloat(6 + (hash >> 12) % 5)
      for dy in stride(from: -ry + 1, to: ry, by: 2) { let half = (rx * sqrt(1 - dy * dy / (ry * ry)) / 2).rounded() * 2, rect = region(x - half, y + dy, half * 2, 2)
        body.addRect(rect)
        if dy > ry * 0.28 { shadow.addRect(rect.offsetBy(dx: 2, dy: 2)) }
        if dy < -ry * 0.42 { highlight.addRect(rect.insetBy(dx: 2, dy: 0)) } } }
    return (body, shadow, highlight) }()
  private func cloud(_ canvas: CanvasInk, at point: CGPoint, scale: CGFloat, flip: Bool, inks: (Color, Color, Color)) { var ink = canvas.translated(point)
    ink.scaleBy(x: flip ? -scale : scale, y: scale)
    let stamp = Self.chasmMistStamp
    ink.paint(stamp.shadow, inks.0)
    ink.paint(stamp.body, inks.1)
    ink.paint(stamp.highlight, inks.2) }
  func drawChasmMist(context: inout CityInk, canyon: CanyonTerrain, visibleRect: CGRect, sample: CityPalette.Sample, travel: Double) { let interior = canyon.rim.cityInset(0.23)
    guard !interior.isEmpty else { return }
    let rect = interior.cityBox(0, 0).projectedBounds, width = rect.width, height = rect.height
    guard rect.intersects(visibleRect) else { return }
    let mist = context.clipped(canyon.opening), opacity = 0.17 - 0.08 * sample.night, radiusX: CGFloat = 88, radiusY: CGFloat = 22
    let visible = visibleRect.padded(radiusX, radiusY), padding = Double(radiusX / width), body = nightified(RGB.mix(Paint.paper, sample.skyHorizon, 0.45), sample: sample, attenuation: 0.42)
    let shade = nightified(RGB.mix(sample.skyTop, Paint.lavender, 0.45), sample: sample, attenuation: 0.48)
    let rim = nightified(RGB.mix(Paint.paper, sample.skyHorizon, 0.15), sample: sample, attenuation: 0.36)
    for bank in Self.chasmMistBanks {
      let x = Weather.wrappedCloudX(seed: bank.x, travel: travel * bank.pace, padding: padding), point = xy(rect.minX + CGFloat(x) * width, rect.minY + bank.y * height)
      guard visible.contains(point) else { continue }
      cloud(mist, at: point, scale: bank.scale, flip: bank.flip, inks: (shade.opacity(opacity * 0.48), body.opacity(opacity * 0.65), rim.opacity(opacity * 0.56))) } }
  func lightningTargets(mood: ClusterMood, plan: CityRenderPlan, camera: CityCamera, size: CGSize, kaiju: CityWorldDirector.KaijuPose, titan: CGRect, time: TimeInterval) -> (CGPoint?, CGPoint?) {
    func visible(_ projected: CGPoint) -> CGPoint? { let point = camera.apply(projected)
      return CGRect(origin: .zero, size: size).contains(point) ? point : nil }
    var hotRoof: CGPoint?, hottest: Float = 0
    for plot in plan.visiblePlots where mood.nodesByPlotID[plot.id]?.isHot == true {
      let thermal = worldSnapshot?.plots[plot.id]?.thermal ?? 0
      guard thermal > hottest, let host = eraHost(for: plot) ?? visiblePavilions(for: plot).first else { continue }
      let roof = pavilionRoof(plot, host)
      if let point = visible(roof.projected) { (hotRoof, hottest) = (point, thermal) } }
    let monster = visible(Iso.project(kaiju.x, kaiju.y, 2)), golem = visible(xy(titan.midX, titan.minY + titan.height * 0.22))
    if let hotRoof { return (hotRoof, Weather.lightningPrefersTitan(time: time) ? golem ?? monster : monster ?? golem) }
    return (monster ?? golem, monster == nil ? nil : golem) }
  private func drawPixelSun(_ context: CanvasInk, size: CGSize, sample: Day) {
    let diameter = min(size.width, size.height) * 0.064, position = Self.printedCelestialAnchor(arc: CityLighting.celestialPosition(palette: sample))
    let center = xy(size.width * position.x, size.height * position.y), pigment = RGB.mix(Paint.sun, Paint.coral, min(0.9, sample.tintAmount * 2.6)), step = max(2, (diameter / 12).rounded())
    func disc(_ center: CGPoint, _ diameter: CGFloat) -> Path { let radius = diameter * 0.5, halfCells = max(1, Int((radius / step).rounded(.down)))
      var path = Path()
      for row in -halfCells...halfCells { let dy = (CGFloat(row) + 0.0) * step, sq = max(0, radius * radius - dy * dy), spanSteps = Int((sq.squareRoot() / step).rounded())
        guard spanSteps > 0 else { continue }
        let halfW = min(radius, CGFloat(spanSteps) * step), topY = center.y + dy - step * 0.5, clampedTop = max(center.y - radius, topY), clampedBottom = min(center.y + radius, topY + step)
        guard clampedBottom > clampedTop else { continue }
        path.addRect(region(center.x - halfW, clampedTop, halfW * 2, clampedBottom - clampedTop)) }
      return path }
    context.paint(disc(center, diameter), pigment.color)
    context.paint(disc(center.shifted(-step, -step), diameter * 0.58), Paint.paper.color.opacity(0.26)) }
  // Build both integer-cell masks once. The display transform only snaps and scales the stamp.
  private static let moonPlates: [[(Path, Color, Double)]] = [false, true].map { waxing in
    let maria: Set<Int> = [89, 90, 106, 149, 150, 166, 186, 69, 199, 200]
    var halo = Path(), aura = Path(), lit = Path(), seas = Path(), shade = Path(), rim = Path(), glint = Path()
    for j in -3..<19 { for i in -3..<19 {
        let x = CGFloat(i) - 7.5, y = CGFloat(j) - 7.5, d = (x * x + y * y).squareRoot()
        guard d <= 11 else { continue }
        let cell = region(CGFloat(i), CGFloat(j), 1, 1)
        if d > 9.5 { halo.addRect(cell) }
        else if d > 8 { aura.addRect(cell) }
        else if d > 7 { rim.addRect(cell) }
        else if (waxing ? -x : x) > 8 * 0.52 - abs(y) * 0.18 { shade.addRect(cell) }
        else if maria.contains(j * 16 + i) { seas.addRect(cell) }
        else if (j == 3 && (i == 6 || i == 7)) || (j == 4 && i == 4) { glint.addRect(cell) }
        else { lit.addRect(cell) } } }
    return [(halo, tint(0.78, 0.80, 0.95), 0.07), (aura, tint(0.86, 0.87, 0.97), 0.14), (lit, tint(0.96, 0.93, 0.81), 1),
        (seas, tint(0.84, 0.81, 0.70), 1), (shade, tint(0.74, 0.73, 0.70), 1), (rim, tint(0.82, 0.80, 0.72), 1), (glint, tint(1, 0.99, 0.93), 1)] }
  private func drawPixelMoon(_ context: CanvasInk, center: CGPoint, diameter: CGFloat, presence: Double, waxing: Bool) { let pixel = max(2, (diameter / 16).rounded())
    var moon = context.translated(xy(((center.x / pixel).rounded() - 8) * pixel, ((center.y / pixel).rounded() - 8) * pixel))
    moon.scaleBy(x: pixel, y: pixel)
    for (path, ink, strength) in Self.moonPlates[waxing ? 1 : 0] { moon.paint(path, ink.opacity(strength * presence)) } }
  func clipCanyonDepth(_ context: inout CityInk) { if !isolateIsland, let canyon = staticPaths.canyon { context.clip(to: canyon.depthClipCG.cg, style: FillStyle(antialiased: false)) } }
  private struct DeckModel: Sendable {
    let key: String, build: @Sendable () -> Stack
    init(_ key: String, _ build: @escaping @Sendable () -> Stack) { self.key = key; self.build = build }
  }
  private func prepareDecks(_ pass: Pass) {
    let field = pass.field, z = CanyonTerrain.waterZ
    for plot in pass.plan.lightPlots where plot.isCivic {
      let pose = sitePose(for: plot)
      let cast = pose.powered && field.lighting.shadowOpacity > 0 &&
        pass.visible.intersects(islandShadow(for: pose, receiverZ: z, lighting: field.lighting))
      guard cast || pass.visible.intersects(pose.islandBox.projectedBounds.padded(14, 18).union(pose.site.sweptBounds.projectedBounds)) else { continue }
      let recipe = islandRecipe(plot, pose, waterfall: (pose.waterfall?.dropTexels ?? 0) > 0)
      let spill = pose.powered && power.economy(plot.id).powered ? Props.chasmBounce(width: recipe.w, depth: recipe.d, night: (pass.sample.night * 16).rounded() / 16) : []
      field.decks[plot.id] = CityVoxelCache.shared.prepareDeck(name: recipe.model.key, build: recipe.model.build,
        frame: field, at: Iso.project(plot.middle, pose.deckZ), z: pose.deckZ, spill: spill, cast: cast)
    }
  }
  private func islandRecipe(_ plot: CityPlot, _ pose: SitePose, waterfall: Bool) -> (model: DeckModel, w: Int, d: Int, variant: Int, era: SiteState.Era, rock: Int) {
    func count(_ length: CGFloat) -> Int { max(1, Int((length * CityScale.density(CityScale.islandScale)).rounded())) }
    let form = plot.civicLandform, kind = form.kind
    let w = count(plot.w), d = count(plot.d), variant = cityStableByteHash(plot.id) & 7
    let dimensions = "\(w).\(d).\(variant).k\(kind.rawValue).\(form.banks).\(form.modules)"
    if pose.wreck8 >= 4 {
      let type = plot.civicArchetype, wear = power.wear(for: plot.id), water = Int(((CanyonTerrain.waterZ - pose.deckZ) * CityScale.density(CityScale.islandScale)).rounded())
      // The floor breaks away only once the halls that stood on it are gone.
      let relic = IslandRelic(plot: plot), fallen = pose.wreck > 0.5
      let wreck = DeckModel("island.crashed.\(dimensions).\(type.rawValue).\(wear.wearByte).\(water).b\(relic.order).\(fallen)") {
        Props.crashedIsland(width: w, depth: d, variant: variant, archetype: type, wear: wear, waterZ: water, landform: form, relic: relic, fallen: fallen) }
      return (wreck, w, d, variant, .idle, 0) }
    let era = runtimeEra(for: plot), wreck = pose.wreck8, crystals = Int(ceil(Double(plot.civicCrystalCount) * (1 - Double(wreck) / 8)))
    let rock = Props.islandRockHeight(pose.deckZ - pose.undersideZ)
    let charge = Int((pose.h * 16).rounded())
    let fill = kind == .crag || kind == .cascade ? Int(((plot.facts.ramFraction ?? 0) * 7).rounded()) : 0
    let heat = kind == .crag ? Int((pose.theta * 3).rounded()) : 0
    let water = kind.skirt == 0 ? 0 : max(-28, Int(((CanyonTerrain.waterZ - pose.deckZ) * CityScale.density(CityScale.islandScale)).rounded()))
    // One container on the quay for every busy core.
    let freight = kind == .pier ? max(0, plot.facts.cpu?.allocated ?? 0) : 0
    let economy = power.economy(plot.id)
    let slate = DeckModel("island.slate.\(dimensions).\(waterfall).e\(era.rawValue).c\(crystals).r\(rock).w\(wreck).p\(charge).f\(fill).t\(heat).s\(water).q\(freight)" + economy.key) {
      Stack.sculpt(Props.floatingIsland(width: w, depth: d, variant: variant, waterfall: waterfall, era: era,
          crystalCount: crystals, rockHeight: rock, wreck: wreck, charge: charge, landform: form, fill: fill, heat: heat, water: water, freight: freight)) {
        $0.tenancy(economy, ground: true)
      }
    }
    return (slate, w, d, variant, era, rock) }
  func drawCivicIsland(context: inout CityInk, plot: CityPlot, pose: SitePose, sample: CityPalette.Sample, time: TimeInterval, load: Double) {
    clipCanyonDepth(&context)
    context.concatenate(tiltShear(pose, plot.footprint.cityCenter))
    if pose.wreck > 0.5 { let foot = pose.site.contactPoint
      let eddy = 1 + Double(pose.drown), foam = Iso.project(foot.x, foot.y, CanyonTerrain.waterZ)
      context.pixels(FX.color(0xDDF6F5).opacity(0.55 / eddy)) { Grid.screen.addRing(&$0, at: foam, rx: 24 * eddy, ry: 9 * eddy, width: 1) }
      context.pixels(FX.color(0x5C784A).opacity(min(0.45, 0.2 * Double(pose.drown)))) {
        Grid.effect.addDisc(&$0, at: foam.shifted(0, -15), rx: 18, ry: 7, fringe: true) }
      Grid.wash(&context, at: Iso.project(foot.x, foot.y, pose.undersideZ), rx: 21, ry: 10, color: Self.shadowInk.opacity(0.50)) }
    let fall = pose.waterfall, waterfall = (fall?.dropTexels ?? 0) > 0
    let (model, width, depth, variant, era, rock) = islandRecipe(plot, pose, waterfall: waterfall), surfaceZ = pose.deckZ, center = plot.middle
    let economy = power.economy(plot.id)
    if economy.powered, !isolateIsland, pose.powered, let frame = voxelFrame, !frame.directives.shroud {
      let tap = pose.site.powerAnchor, power = frame.directives.fantasy.golem.runes
      VolumetricPlume(reduceMotion ? 0 : time, 0).spring(context, Iso.project(tap.x, tap.y, CanyonTerrain.waterZ), 0.32 + 0.24 * pose.load + 0.26 * power) }
    if let deck = voxelFrame?.decks[plot.id] {
      deck.surface.draw(in: context, at: Iso.project(center, surfaceZ), scale: Units.islandScale, frame: voxelFrame)
    } else {
      let spill = pose.powered && economy.powered ? Props.chasmBounce(width: width, depth: depth, night: (sample.night * 16).rounded() / 16) : []
      drawVoxel(context: &context, key: model.key, at: Iso.project(center, surfaceZ), surfaceZ: surfaceZ, scale: Units.islandScale, extraLights: spill, build: model.build)
    }
    if economy.dark {
      drawVerge(context, plot.footprint, surfaceZ, economy: economy, form: plot.civicLandform)
      return
    }
    // Recess the cargo lift into the actual tilted receiver, behind passengers and cargo.
    if !civicCollapsed(plot), !rebuilding(plot.id) {
      if plot.civicLandform.kind == .survey {
        drawCivicSignal(&context, plot, sample, at: Iso.project(plot.x + plot.w - 2.4, plot.y + 2.4, surfaceZ)) }
      drawDeckBelt(context, plot, pose, time: time)
      if let pallet = plot.civicLandform.pallet, civicPlan(for: plot) != nil {
        let count = Self.cargoCount(pose, cpu: plot.facts.cpuFraction ?? 0)
        if count > 0 {
          let center = pallet.cityCenter.shifted(plot.x, plot.y)
          decal(context, "island.pallet.\(count)", Iso.project(center, surfaceZ), z: surfaceZ) { Props.cargoPallet(count) }
        }
      }
      let pad = CivicArchetype.shuttleLanding(on: plot.footprint)
      decal(context, "deck.freight-lift", Iso.project(pad, surfaceZ), z: surfaceZ) { Self.freightLift() }
    }
    let fan = Units.flightDeckFan
    if pose.wreck8 < 4, !plot.civicLandform.vents.isEmpty, voxelFrame?.detail.visible(fan.width * Iso.s * Units.flightDeckFanScale) == true {
      // Walkable, recessed air intakes occupy the extra apron on larger machines.
      // Keep the rotor animation separate from the island's much larger cached mesh.
      let running = economy.powered && pose.powered && !reduceMotion
      let phase = Buildings.fanPhase(time: time, utilization: 1, running: running)
      for (i, vent) in plot.civicLandform.vents.enumerated() {
        let x = plot.x + vent.x, y = plot.y + vent.y
        let point = Iso.project(x, y, surfaceZ)
        let rotor = running ? (phase + i) & 3 : 0
        decal(context, "deck.vent", point, z: surfaceZ, scale: Units.flightDeckFanScale) { Self.deckVent() }
        let z = surfaceZ + fan.height * Units.flightDeckFanScale
        decal(context, "roof.cooler.rotors.\(rotor)", Iso.project(x, y, z), z: z, scale: Units.flightDeckFanScale) { Buildings.coolerRotors(phase: rotor) }
      } }
    guard pose.powered else { return }
    let texels = CityScale.density(CityScale.islandScale), x = center.x, y = center.y, rise = Double(pose.load)
    let fill = Double(Curve.psi(Float(3 * pose.h))) * (0.16 + 0.62 * rise + 0.22 * Double(pose.theta))
    Props.forEachIslandCrystal(width: width, depth: depth, variant: variant, waterfall: waterfall, rockHeight: rock, count: plot.civicLandform.kind.crystals ? plot.civicCrystalCount : 0) { crystal in
      let p = crystal.glint, facet = Iso.project(x + CGFloat(p.x) / texels, y + CGFloat(p.y) / texels, surfaceZ + CGFloat(p.z) / texels)
      Weather.drawIslandCrystalGlow(context: &context, at: facet, load: fill, time: reduceMotion ? 0 : time * (1 + 4 * Double(pose.theta)), era: era, crystalBlue: crystal.blue) }
    guard let fall, waterfall else { return }
    let lip = Iso.project(fall.lip.x, fall.lip.y, surfaceZ), phase = reduceMotion ? 0 : Int((time * (1 + 1.4 * load) * 4).rounded(.down)) & 3, span = Props.islandSpillHalfWidth(depth: depth), drop = fall.dropTexels
    drawVoxel(context: &context, key: "island.waterfall.\(span).\(drop).\(phase)", at: lip, surfaceZ: surfaceZ, scale: Units.islandScale) { Props.islandWaterfall(halfWidth: span, drop: drop, phase: phase) } }
  /// Exact screen-space affine shear for a planar deck tilt `z = t·(p − c)` (W41 §7.5).
  func tiltShear(_ pose: SitePose, _ center: CGPoint) -> CGAffineTransform { let t = pose.tilt
    guard t != .zero else { return .identity }
    let o = Iso.project(0, 0, 0), px = Iso.project(1, 0, 0), py = Iso.project(0, 1, 0), pz = Iso.project(0, 0, 1)
    let ax = CGPoint(x: px.x - o.x, y: px.y - o.y), ay = CGPoint(x: py.x - o.x, y: py.y - o.y), bz = CGPoint(x: pz.x - o.x, y: pz.y - o.y)
    let det = ax.x * ay.y - ay.x * ax.y; guard abs(det) > 1e-6 else { return .identity }
    // gᵀ = tᵀ·A⁻¹, then M = I + b·gᵀ about the projected deck centre.
    let gx = (CGFloat(t.x) * ay.y - CGFloat(t.y) * ax.y) / det, gy = (-CGFloat(t.x) * ay.x + CGFloat(t.y) * ax.x) / det
    let m = CGAffineTransform(a: 1 + bz.x * gx, b: bz.y * gx, c: bz.x * gy, d: 1 + bz.y * gy, tx: 0, ty: 0), c = Iso.project(center.x, center.y, pose.deckZ)
    return CGAffineTransform(translationX: -c.x, y: -c.y).concatenating(m).concatenating(CGAffineTransform(translationX: c.x, y: c.y)) }
  func drawTitanFallingLeaves(context: inout CityInk, from canopy: CGPoint, progress: Double, sample: CityPalette.Sample) { for index in 0..<7 {
      let t = max(0, min(1, progress * 1.65 - Double(index) * 0.10))
      guard t > 0, t < 1 else { continue }
      let x = canopy.x + (CGFloat(index) - 3) * (2 + t * 3) + CGFloat(sin(t * .pi * 3 + Double(index))) * 4 * t, y = canopy.y + 34 * t
      let pigment = atmosphere.grade.vegetation(index.isMultiple(of: 2) ? Paint.leaf : Paint.spruce)
      context.paint(region(x - 1, y - 0.7, 2, 1.4), nightified(pigment, sample: sample).opacity(sin(t * .pi) * 0.9)) } }
  // MARK: - Works quarter and civic islands
  func isCivicRoadPoint(_ point: (CGFloat, CGFloat), chasm: CityBay?) -> Bool { Self.isCivicRoadPoint(point, chasm: chasm, gate: scape.worksGate) }
  nonisolated static func isCivicRoadPoint(_ point: (CGFloat, CGFloat), chasm: CityBay?, gate: CGPoint?) -> Bool { guard let chasm else { return false }
    return chasm.isWithin(0.5, of: xy(point.0, point.1)) || gate.map { point.1 >= $0.y - 1.2 && point.0 >= $0.x - 1.5 } == true }
  /// Run only across open deck. Drawing in the deck pass makes the silo and
  /// hall occlude the cargo, and applies the same tilt as the landing pad.
  private func drawDeckBelt(_ context: CanvasInk, _ plot: CityPlot, _ pose: SitePose, time: TimeInterval) {
    let type = plot.civicArchetype, origin = type.silo.footprint.cityCenter, end = type.halls[0].footprint.cityCenter
    let axis = origin.cityUnit(to: end), length = origin.cityDistance(end)
    var limit = length
    for hall in type.halls {
      if let hit = citySegmentInterval(origin, end, hall.footprint) { limit = min(limit, length * hit.0) }
    }
    let start = type.silo.w / 2, base = origin.shifted(plot.x, plot.y)
    func at(_ u: CGFloat) -> CGPoint { Iso.project(base.cityShift(axis, u), pose.deckZ + 0.4) }
    context.pixels(FX.color(0x454D61)) { Grid.detail.addLine(&$0, from: at(start), to: at(limit)) }
    guard power.economy(plot.id).powered else { return }
    let offset = power.brownout(plot.id) || reduceMotion ? 0 : (time * 0.6).truncatingRemainder(dividingBy: 1.2)
    context.pixels(FX.color(0xB8864B)) { path in
      for u in stride(from: start + offset, to: limit, by: 1.2) { path.addRect(at(u).citySquare(1)) }
    }
  }
  nonisolated static func cargoCount(_ pose: SitePose, cpu: Double) -> Int {
    Int(((6 * Double(pose.theta) + 4 * Double(pose.burn)) * Double(pose.h) + 0.5 * min(1, cpu)).rounded())
  }
  nonisolated static let annexVents = [xy(4.6, 13.2), xy(7.4, 13.2)]
  /// W41-C4 deck machinery for every archetype. Each element is a continuous function of heat θ, lift health h and CPU:
  /// idle decks read still, white and cold; slammed decks read lit, steaming, spinning and stacked with crates.
  private func enqueueCivicMachinery(queue: inout DrawQueue, plot: CityPlot, phase: TimeInterval, sample: Day, pose: SitePose, visible: CGRect) {
    guard !civicCollapsed(plot), !rebuilding(plot.id) else { return }
    let theta = Double(pose.theta), h = Double(pose.h), archetype = plot.civicArchetype, deck = pose.deckZ
    let islandSortKey = Iso.sortKey(x: plot.x + plot.w, y: plot.y + plot.d, z: deck, plane: .trim), t = reduceMotion ? 0 : phase
    let running = power.economy(plot.id).powered && !power.brownout(plot.id)
    let drive = running ? h : 0, ink = outlineInk(sample)
    let plane = pose.plane
    @Sendable func z(_ x: CGFloat, _ y: CGFloat) -> CGFloat { plane.height(CGPoint(x: x, y: y)) }
    @Sendable func rgb(_ hex: UInt32, _ a: Double) -> Color { Color(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255).opacity(a) }
    func put(_ name: String, _ x: CGFloat, _ y: CGFloat, _ zz: CGFloat, _ w: CGFloat, _ hh: CGFloat, _ draw: @escaping CityLiveDraw) {
      let at = Anchor3D(x, y, zz), bounds = Iso.project(x, y, zz).centered(w, hh); guard visible.intersects(bounds) else { return }
      queue.enqueue(.init("\(name)-\(plot.id)", at, box: at.footprint(0.35, 0.2), order: islandSortKey, bounds: bounds), draw: draw) }
    // Open the actual vents in sequence, fading the leading edge rather than rounding demand.
    let chimney = archetype.chimney, halls = archetype.halls, count = halls.count + (chimney == nil ? 1 : 2)
    let pressure = Double(count + 2) * Curve.ss(0.04, 0.95, theta), lift = Curve.ss(0, 0.04, drive)
    for i in 0..<count where lift > 0 && pressure > Double(i) {
      let j = i - (chimney == nil ? 0 : 1), stack = j < 0 ? chimney! : j == 0 ? archetype.silo : halls[j - 1]
      let form = plot.civicLandform, cool = form.kind == .cascade, kiln = form.kind == .mesa
      let vent = (cool || kiln) && i < form.sockets.count && form.sockets[i].role == .landmark ? form.sockets[i] : nil
      let x = plot.x + (vent?.center.x ?? stack.x + stack.w / 2), y = plot.y + (vent?.center.y ?? stack.y + stack.d / 2)
      guard plot.facts.status == .partial || plot.facts.status == .busy else { continue }
      enqueueSmoke(queue: &queue, id: i == 0 ? plot.id : "\(plot.id)-vent\(i)", x: x, y: y,
             z: z(x,y) + (vent?.height ?? stack.roofH), period: 3.6 - 2.1 * theta, phase: phase + Double(i) * 0.7, sample: sample,
             sortKeyOverride: islandSortKey, visible: visible, opacity: lift * Curve.ss(0, 1, pressure - Double(i)),
             rise: cool && vent != nil ? 1.2 : 3.2, soot: kiln && vent != nil && theta > 0.6) }
    // Work motors switch with the live circuit. Cooling and heat are independent.
    let hz = running ? 1.0 : 0
    for (i, hall) in archetype.halls.enumerated() { for side in 0..<2 {
      let x = plot.x + hall.x + hall.w * (side == 0 ? 0.3 : 0.7), y = plot.y + hall.y + hall.d * 0.5, zz = z(x, y) + hall.roofH + 0.15
      let a = t * 2 * .pi * hz + Double(i * 2 + side), dx = 0.34 * CGFloat(cos(a)), dy = 0.34 * CGFloat(sin(a))
      put("fan\(i).\(side)", x, y, zz, 10, 8) { ctx in
        ctx.pixels(ink) { Grid.detail.addLine(&$0, from: Iso.project(x - dx, y - dy, zz), to: Iso.project(x + dx, y + dy, zz))
          Grid.detail.addLine(&$0, from: Iso.project(x + dy, y - dx, zz), to: Iso.project(x - dy, y + dx, zz)) } } } }

    let soot = Curve.psi(0.6 * Double(pose.burn))
    for (i, hall) in archetype.halls.enumerated() { let x = plot.x + hall.x + hall.w * 0.5, y = plot.y + hall.y + hall.d * 0.5, zz = z(x, y) + hall.roofH + 0.1
      if soot > 0.02 { put("soot\(i)", x, y, zz, 12, 8) { ctx in let q = Iso.project(x, y, zz)
        ctx.pixels(rgb(0x2B2620, soot)) { Grid.detail.addDisc(&$0, at: q, rx: 4, ry: 2, fringe: true) } } }
    }
    let sx = plot.x + archetype.silo.x + archetype.silo.w / 2, sy = plot.y + archetype.silo.y + archetype.silo.d / 2, sz = z(sx, sy) + archetype.silo.roofH + 0.3
    let burn = Double(pose.burn), drown = Double(pose.drown), r = plot.footprint
    let embers = Int((4 * max(0, burn - 0.7)).rounded())
    let arcs = Int((2 * max(0, burn - 1.4)).rounded()), slick = 30 * drown
    if embers + arcs > 0 || slick > 1 {
      put("season", r.midX, r.midY, deck, r.width * 14, r.height * 14 + 60) { ctx in
        for k in 0..<embers { let x = r.minX + r.width * CGFloat(k * 41 % 83) / 83, fall = (t * (1.5 + Double(k % 4) * 0.4) + Double(k) * 0.37).truncatingRemainder(dividingBy: 1)
          let q = Iso.project(x, r.midY, pose.undersideZ - CGFloat(fall) * 3)
          ctx.pixels(rgb(k % 2 == 0 ? 0xFF6A2B : 0xFFB547, 0.9 * (1 - fall))) { $0.addRect(CGRect(x: q.x, y: q.y, width: 1.5, height: 1.5)) } }
        for k in 0..<arcs where reduceMotion || (Int(t * 9) + k) % 3 == 0 { let hall = archetype.halls[k % max(1, archetype.halls.count)]
          let x = plot.x + hall.x + hall.w / 2, y = plot.y + hall.y, q = Iso.project(x, y, z(x, y) + hall.roofH + 0.4)
          ctx.pixels(rgb(0x9FE8FF, 0.95)) { path in Grid.detail.addLine(&path, from: q, to: CGPoint(x: q.x + 3, y: q.y - 3)); Grid.detail.addLine(&path, from: CGPoint(x: q.x + 3, y: q.y - 3), to: CGPoint(x: q.x + 1, y: q.y - 6)) } }
        if slick > 1 { let foot = pose.site.contactPoint, o = Iso.project(foot.x, foot.y, CanyonTerrain.waterZ)
          ctx.pixels(rgb(0x8A5A3B, min(0.5, 0.15 * drown))) { Grid.detail.addDisc(&$0, at: o.shifted(slick / 2, 0), rx: 6 + slick / 2, ry: 3, fringe: true) } } } }
    // Long-drowned decks show snapped fans: a fixed crooked blade instead of a spinning rotor.
    if pose.wreck > 0.5 { for (i, hall) in archetype.halls.enumerated() { let x = plot.x + hall.x + hall.w * 0.3, y = plot.y + hall.y + hall.d * 0.5, zz = z(x, y) + hall.roofH
      put("snapped\(i)", x, y, zz, 8, 8) { ctx in ctx.pixels(ink) { Grid.detail.addLine(&$0, from: Iso.project(x, y, zz), to: Iso.project(x + 0.3, y - 0.1, zz + 0.35)) } } } }

    // The silo cap is the socket, not a flat alert rectangle in screen space.
    if civicPlan(for: plot) != nil, pose.wreck < 0.5 {
      let health = Int((h * 8).rounded()).clamped(to: 0...8)
      let flash = reduceMotion || (t * (0.4 + 0.6 * (1-h))).truncatingRemainder(dividingBy: 1) < 0.25
      let roof = sz - 0.3
      put("beacon", sx, sy, roof, 8, 8) { [self] ctx in
        decal(ctx, "lift.lamp.\(health).\(flash)", Iso.project(sx,sy,roof), z: roof) {
          Props.liftLantern(health: health, flashing: flash)
        }
      }
    }
    let lamp = running ? 0.35 + 0.65 * sample.night : 0
    if lamp > 0.02 { for (i, hall) in archetype.halls.enumerated() {
      let x = plot.x + hall.x + hall.w / 2, y = plot.y + hall.y + hall.d + 0.5, zz = z(x, y) + 2.2
      put("lamp\(i)", x, y, zz, 14, 14) { ctx in let q = Iso.project(x, y, zz)
        ctx.pixels(rgb(0xFFB547, 0.25 * lamp)) { Grid.detail.addDisc(&$0, at: q, rx: 5, ry: 3) }
        ctx.pixels(rgb(0xFFB547, min(1, 0.4 + lamp))) { $0.addRect(CGRect(x: q.x - 1, y: q.y - 1, width: 2, height: 2)) }
        ctx.pixels(rgb(0x454D61, 1)) { $0.addRect(CGRect(x: q.x, y: q.y + 1, width: 1, height: 6)) } } } }

  }
  private func enqueueWorksEntrance(_ gate: CGPoint, _ gateBox: WorldBox, _ pass: Pass, into queue: inout DrawQueue) {
    let camera = pass.camera, detail = pass.opacity, sample = pass.sample, visibleRect = pass.visible, x = gate.x, y = gate.y, p = Iso.project(x, y), bounds = region(p.x - 32, p.y - 40, 75, 50)
    guard visibleRect.intersects(bounds) else { return }
    let build = { Self.worksGate() }
    let sign = Iso.project(x, gateBox.maxY, 2.8)
    let gateHitBounds = detail == 0 ? gateBox.projectedBounds : gateBox.projectedBounds.union(sign.centered(44 / camera.scale, 14 / camera.scale))
    let entity = Entity("works-gate", .init(gate), box: gateBox, bounds: bounds, visual: gateHitBounds, target: .worksGate, radius: 5)
    pass.sprites.put(&queue, entity, .init("works-gate", build), at: p, after: { ctx in guard detail > 0 else { return }
      var plate = ctx.shaded(detail)
      plate.concatenate(CGAffineTransform(translationX: sign.x, y: sign.y).scaledBy(x: 1 / camera.scale, y: 1 / camera.scale))
      Self.stencil("WORKS", in: plate, at: .zero, pitch: 1.7, paper: nightified(Paint.paper, sample: sample, attenuation: 0.7),
                   ink: nightified(Paint.ink, sample: sample)) }) }

  // Five-row enamel lettering for the gate, queue counts and reservation timers.
  private static let glyphs: [Character: [Int]] = [
    "0": [7,5,5,5,7], "1": [2,6,2,2,7], "2": [7,1,7,4,7], "3": [7,1,7,1,7], "4": [5,5,7,1,1],
    "5": [7,4,7,1,7], "6": [7,4,7,5,7], "7": [7,1,2,2,2], "8": [7,5,7,5,7], "9": [7,5,7,1,7],
    "+": [0,2,7,2,0], ".": [0,0,0,0,2], "s": [3,4,2,1,6], "m": [0,0,7,7,5], "h": [4,4,6,5,5], "d": [1,1,3,5,7],
    "W": [5,5,5,7,5], "O": [2,5,5,5,2], "R": [6,5,6,5,5], "K": [5,5,6,5,5], "S": [3,4,2,1,6]]
  private static func stencil(_ text: String, in ctx: CanvasInk, at p: CGPoint, pitch: CGFloat, paper: Color, ink: Color) {
    let grid = Grid(pitch: pitch), width = CGFloat(4 * text.count - 1) * pitch
    let x = grid.snap(p.x - width / 2), y = grid.snap(p.y - 2.5 * pitch)
    ctx.paint(region(x - 2 * pitch, y - pitch, width + 4 * pitch, 7 * pitch), paper)
    ctx.pixels(ink) { path in
      for (i, key) in text.enumerated() { guard let glyph = glyphs[key] else { continue }
        for (row, mask) in glyph.enumerated() { for col in 0..<3 where mask & (4 >> col) != 0 {
          path.addRect(region(x + CGFloat(i * 4 + col) * pitch, y + CGFloat(row) * pitch, pitch, pitch)) } } } }
  }
}
private struct CitySearchlightGeometry { let tip: CGPoint, halfWidth: CGVector }
extension CityRenderPolicies {
  private static let searchlightMaximumScreenLength: CGFloat = 80, searchlightMaximumScreenHalfWidth: CGFloat = 5.5
  fileprivate static func searchlightGeometry(apex: CGPoint, angle: Angle, cameraScale: CGFloat, target: CGPoint?) -> CitySearchlightGeometry {
    let radians = angle.radians, dx = CGFloat(cos(radians)), dy = CGFloat(sin(radians)), origin = Iso.project(0, 0, 0)
    let baseTip = Iso.project(dx * 26, dy * 26, 6), baseLeft = Iso.project(dx * 26 - dy * 1.5, dy * 26 + dx * 1.5, 6)
    var tipOffset = CGSize(width: baseTip.x - origin.x, height: baseTip.y - origin.y), halfWidthOffset = CGSize(width: baseLeft.x - baseTip.x, height: baseLeft.y - baseTip.y)
    let baseLength = hypot(tipOffset.width, tipOffset.height), baseHalfWidth = hypot(halfWidthOffset.width, halfWidthOffset.height), scale = max(cameraScale, 0.000_001)
    var length = min(baseLength, searchlightMaximumScreenLength / scale)
    let halfWidth = min(baseHalfWidth, searchlightMaximumScreenHalfWidth / scale)
    if let target { let tx = target.x - apex.x, ty = target.y - apex.y, reach = hypot(tx, ty)
      if reach > 0.01 { length = min(length, reach)
        tipOffset = CGSize(width: tx * baseLength / reach, height: ty * baseLength / reach)
        halfWidthOffset = CGSize(width: -ty * baseHalfWidth / reach, height: tx * baseHalfWidth / reach) } }
    let tip = apex.shifted(tipOffset.width * length / baseLength, tipOffset.height * length / baseLength)
    return .init(tip: tip, halfWidth: .init(dx: halfWidthOffset.width * halfWidth / baseHalfWidth, dy: halfWidthOffset.height * halfWidth / baseHalfWidth)) } }
// MARK: - Golem meadow
extension CityRenderer {
  private static let meadowInk: [(Int, Path)] = {
    func surface(_ p: CGPoint) -> CGPoint { Iso.project(p, Meadow.elevation(p)) }
    func contour(_ r: CGFloat, roughness: CGFloat, phase: CGFloat) -> Path { Path { path in Grid.detail.addPolygon(&path, (0..<64).map {
      let a = CGFloat($0) * .pi / 32, irregularity = sin(5 * a + phase) * 0.74 + sin(17 * a - phase) * 0.26
      return surface(Meadow.point(angle: a, radius: r + roughness * irregularity)) }) } }
    let grid = Grid.detail
    var turf = CityGround(), loam = CityGround(), roots = Path(), bark = Path(), seep = Path(), reflection = Path()
    for i in 0..<250 { let r = sqrt(CGFloat((i * 73) % 251) / 251), w = CGFloat(2 + (i * 17) % 9)
      let p = surface(Meadow.point(angle: CGFloat(i) * 2.39996, radius: r * 1.04))
      if r > 0.71 && i % 5 < 3 || i % 11 == 0 { loam.soil(p, w * 0.82) } else { turf.moss(p, w, i) } }
    for i in 0..<9 { let width = CGFloat(2 + i % 4) * 1.2
      let p = surface(Meadow.point(angle: CGFloat(i) * 2.39996 + 0.35, radius: 0.49 + CGFloat(i % 4) * 0.1))
      grid.addDisc(&seep, at: p, rx: width, ry: width * 0.3, fringe: true)
      if i.isMultiple(of: 2) { CityGround.ripple(width * 0.74) { dx, dy, w in
          reflection.addRect(grid.rect(p.x - width * 0.55 + dx, p.y - 0.7 + dy, w, grid.pitch)) } } }
    for a: CGFloat in [0.32, 0.93, 2.27, 2.43, 3.82, 5.79] {
      var p = surface(Meadow.point(angle: a, radius: 1.01))
      for i in 1...5 {
        let u = CGFloat(i), q = surface(Meadow.point(angle: a + sin(u * 1.3) * 0.065, radius: 1.01 - 0.078 * u))
        grid.addLine(&roots, from: p, to: q, cells: 6 - i)
        grid.addLine(&bark, from: p.shifted(0, -0.6), to: q.shifted(0, -0.6), cells: i < 3 ? 2 : 1)
        if i == 2 || i == 3 { let tip = surface(Meadow.point(angle: a + (i == 2 ? 0.16 : -0.13), radius: 0.89 - 0.07 * u))
          grid.addLine(&roots, from: q, to: tip, cells: 2) }
        p = q } }
    return [(0x7F994C, contour(1.005, roughness: 0.012, phase: 0)), (0x645E42, contour(0.942, roughness: 0.031, phase: 1)),
      (0x596B42, contour(0.815, roughness: 0.105, phase: 2.2)), (0x695844, loam.bed), (0x888163, loam.flecks), (0x698347, turf.bed), (0x96AB5B, turf.flecks),
      (0x475744, seep), (0x8C9874, reflection), (0x493C31, roots), (0x8E7751, bark)]
  }()
  private func drawGolemMeadow(_ context: CanvasInk, _ pass: Pass) {
    let center = pass.frame.fantasy.golem.center, patch = WorldBox(Meadow.footprint(center: center), z: Meadow.floorZ, height: -Meadow.floorZ)
    guard pass.visible.intersects(patch.projectedBounds) else { return }
    let ink = context.translated(center.cityProjection.shifted(-Iso.ox, -Iso.oy))
    let cover = pass.frame.directives.world.field.surfaceSnow(at: center, grade: atmosphere.grade)
    let inks = Self.meadowInk.enumerated().map { index, layer in
      let ground = RGB.mix(atmosphere.grade.vegetation(cityRGB(layer.0)), CityPalette.snowAlbedo, cover)
      let color = nightified(ground, sample: pass.sample)
      return index == 0 ? color.opacity(0.72) : color }
    ink.still(inks, covering: Self.meadowInk.reduce(CGRect.null) { $0.union($1.1.boundingRect) }) { layer in
      for (row, color) in zip(Self.meadowInk, inks) { layer.paint(row.1, color) } }
    guard !pass.frame.directives.shroud else { return }
    let glow = VolumetricPlume(reduceMotion ? 0 : pass.time, 0)
    for i in [0, 3, 6, 8] {
      let p = Meadow.point(angle: CGFloat(i) * 2.39996 + 0.35, radius: 0.49 + CGFloat(i % 4) * 0.1)
      glow.spring(ink, Iso.project(p, Meadow.elevation(p)), 0.18 + 0.39 * pass.frame.fantasy.golem.runes) } }
  private func enqueueGolemFern(_ pass: Pass, into queue: inout DrawQueue, at site: Anchor3D, index: Int, vigor: Double,
                                scale: CGFloat, opacity: Double = 1) {
    guard pass.visible.padded(10, 18).contains(site.projected) else { return }
    let wave = reduceMotion ? 0.61 : 0.5 + 0.5 * sin(pass.time * 1.95 + Double(index) * 2.13)
    let stage = min(2, Int((1.25 + 1.9 * vigor) * wave)), variant = index % 3
    let plant = Model("golem.fern.\(variant).\(stage)") { Meadow.fern(variant: variant, stage: stage) }
    let entity = Entity("golem.fern.\(index)", site, box: site.footprint(Units.world(22) * scale, Units.world(34) * scale))
    pass.sprites.put(&queue, entity, plant, angle: index * 3 & 15, scale: scale, nearby: false, opacity: opacity, casts: site.z == 0) }
  private func enqueueGolemDust(_ pass: Pass, into queue: inout DrawQueue, id: String, at anchor: Anchor3D, spread: CGSize, strength: Double) {
    let box = anchor.footprint(max(spread.width, spread.height) + 1.5, 7), time = reduceMotion ? 0 : pass.time, wind = pass.field.mood.wind
    guard !pass.frame.directives.shroud, strength > 0.025, pass.visible.intersects(box.projectedBounds) else { return }
    let seed = Parcels.seed(id)
    queue.enqueue(.init(id, anchor, box: box)) { Parcels.golemDust.draw($0, at: anchor.xyz, t: time, wind: wind, strength: strength, seed: seed, spread: spread) } }
  private typealias TitanPose = (foot: Anchor3D, wake: Double, angle: Int, winking: Bool, visible: Bool)
  private func enqueueGolemMeadow(_ pass: Pass, into queue: inout DrawQueue, titan: TitanPose) {
    let f = pass.frame.fantasy.golem, visible = pass.visible, bloom = f.bloom
    let x = f.center.x, y = f.center.y
    func ground(_ p: CGPoint) -> Anchor3D { .init(x + p.x, y + p.y, Meadow.elevation(p)) }
    for (index, offset) in Meadow.stones.enumerated() { let site = ground(offset)
      guard visible.padded(12, 14).contains(site.projected) else { continue }
      let stone = Model("golem.ground-rune.\(index)") { Meadow.runestone(index) }, scale = 1.95 + CGFloat(index % 3) * 0.26
      pass.sprites.put(&queue, .init("golem.ground-rune.\(index)", site, box: site.footprint(Units.world(24) * scale, Units.world(15) * scale)),
                       stone, angle: index * 5 & 15, scale: scale, nearby: false)
      for i in 0..<(2 + index % 2) { let variant = (index + i) % 3, shift = CGFloat(i + 1)
        let chip = ground(offset.shifted((index.isMultiple(of: 2) ? -0.8 : 0.7) * shift, 0.8 + shift * 0.46))
        let fragment = Model("golem.fragment.\(variant)") { Meadow.fragment(variant) }
        pass.sprites.put(&queue, .init("golem.fragment.\(index).\(i)", chip, box: chip.footprint(0.66, 0.42)),
                         fragment, angle: (index * 3 + i * 7) & 15, scale: Units.screeScale(shift), nearby: false) } }
    for (i, offset) in Meadow.beds.enumerated() {
      enqueueGolemFern(pass, into: &queue, at: ground(offset), index: i, vigor: bloom, scale: Units.fernScale(i)) }
    enqueueGolemDust(pass, into: &queue, id: "golem.meadow-dust", at: ground(xy(1.6, 6.5)), spread: .init(width: 10.5, height: 4.2),
                     strength: 0.48 + 0.52 * bloom)
    let clash = pass.field.directives.world.giantClash
    let aura = CitySkyOmens.phi(log1p(2 * f.restoration + 18 * clash))
    let halo = titan.foot.footprint(Units.titanRadius, Units.titanHeight)
    if aura > 0.02, visible.intersects(halo.projectedBounds) {
      queue.enqueue(.init("golem.rune-aura", titan.foot, box: halo)) { ctx in
        ctx.pixels(FX.color(CityVoxelCivic.mix(0x5EFFA2, 0xFFC34A, clash)).opacity(aura)) { path in
          for i in 0..<11 { let t = Double(i), h = Units.titanHeight * (0.04 + t * 0.028), d = Units.titanRadius * (0.3 + 0.14 * sin(t))
            path.spark(Iso.project(titan.foot.x + d * sin(t), titan.foot.y + d * cos(t), titan.foot.z + h), 5.5 * aura)
          }
        }
      }
    }
    if f.heading != nil {
      enqueueGolemDust(pass, into: &queue, id: "golem.trail-dust", at: titan.foot, spread: .init(width: Units.titanRadius, height: Units.titanRadius * 0.6),
                       strength: !reduceMotion && f.gait == .stride ? 0.33 : f.restoration * 0.57) }
    let perchWorld = titan.foot.cityFoot, perchPivot = titan.foot.projected, birds = pass.frame.wildlife.shoulders
    guard titan.visible, !birds.isEmpty, visible.padded(95, 120).contains(perchPivot) else { return }
    queue.enqueue(.init("fantasy-golem-life", titan.foot, box: halo, order: Iso.sortKey(x: perchWorld.x, y: perchWorld.y, z: titan.foot.z, plane: .trim))) { [self] ctx in
      let perches = Titan.shoulderPerches(at: perchPivot, wake: titan.wake, winking: titan.winking, angle: titan.angle)
      for (index, perch) in perches.prefix(birds.count).enumerated() {
        let bird = birds[index]
        if bird.z > 0 {
          let point = Iso.project(perchWorld.x + bird.x, perchWorld.y + bird.y, titan.foot.z + bird.z)
          let anchor = xy(perch.x + point.x - perchPivot.x, perch.y + point.y - perchPivot.y), model = Model.woodBird(bird.beat)
          decal(ctx, model.key, anchor, angle: bearing(bird.heading), scale: Units.woodBirdScale, build: model.build)
        } else {
          decal(ctx, Fantasy.birdKey(beat: bird.beat), perch, angle: index == 0 ? 3 : 13, scale: Units.woodBirdScale) { Fantasy.bird(beat: bird.beat) }
        }
      }
    }
  }
}
private extension Path { mutating func spark(_ point: CGPoint, _ size: CGFloat = 1) { guard point.x.isFinite, point.y.isFinite else { return }
    let side = size * FX.texel
    addRect(Grid.native.rect(point.x - side / 2, point.y - side / 2, side, side)) } }
enum CityFantasyFX {
  static let texel = Grid.texel
  static func color(_ hex: UInt32) -> Color { tint(Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255) }
  static func snap(_ value: CGFloat) -> CGFloat { Grid.native.snap(value) }
  fileprivate struct Particles { var base = Path(), middle = Path(), top = Path()
    mutating func dot(_ point: CGPoint, _ side: CGFloat, middle useMiddle: Bool) {
      if useMiddle { middle.spark(point, side) } else { base.spark(point, side) } }
    typealias Ink = (UInt32, Double)
    func draw(_ context: inout CityInk, _ low: Ink, _ mid: Ink, _ high: Ink? = nil) { fill(&context, base, low.0, low.1)
      fill(&context, middle, mid.0, mid.1)
      if let high { fill(&context, top, high.0, high.1) } } }
  fileprivate static func scatter(_ context: inout CityInk, _ count: Int, _ base: Particles.Ink, _ middle: Particles.Ink, _ top: Particles.Ink? = nil, _ emit: (inout Particles, Int) -> Void) {
    var batch = Particles()
    for i in 0..<count { emit(&batch, i) }
    batch.draw(&context, base, middle, top) }
  private static let cloud: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [(-1, -3, 3, 1), (-2, -2, 5, 1), (-4, -1, 7, 1), (-4, 0, 8, 2), (-3, 2, 6, 1), (-2, 3, 2, 1)]
  static func addBillow(_ path: inout Path, _ point: CGPoint, _ size: CGFloat) { let pitch = max(1, (size / 8).rounded()) * texel, x = snap(point.x), y = snap(point.y)
    for (start, row, w, h) in cloud { path.addRect(region(x + start * pitch, y + row * pitch, w * pitch, h * pitch)) } }
  static func fill(_ context: inout CityInk, _ path: Path, _ hex: UInt32, _ alpha: Double) { guard alpha > 0.02, !path.isEmpty else { return }
    context.paint(path, color(hex).opacity(min(1, alpha))) }
  // MARK: Particles
  static func drawShootingStar(context: inout CityInk, star: CityFantasyFrame.ShootingStar, size: CGSize, pixel: CGFloat, alpha: Double) {
    let p = CGFloat(star.progress), start = xy(star.start.x * size.width, star.start.y * size.height), end = xy(star.end.x * size.width, star.end.y * size.height), head = start.along(end, p)
    let trail = min(p, 0.55), tail = xy(head.x - (end.x - start.x) * trail, head.y - (end.y - start.y) * trail)
    let fade = Double(min(1, (1 - p) * 4)) * alpha, dx = head.x - tail.x, dy = head.y - tail.y, steps = max(1, Int(hypot(dx, dy) / pixel))
    var bright = Path(), dim = Path()
    for index in 0...steps {
      let u = CGFloat(index) / CGFloat(steps), x = ((tail.x + dx * u) / pixel).rounded() * pixel, y = ((tail.y + dy * u) / pixel).rounded() * pixel, rect = region(x, y, pixel, pixel)
      if u > 0.7 { bright.addRect(rect) } else if index % (u > 0.35 ? 1 : 2) == 0 { dim.addRect(rect) } }
    let hx = (head.x / pixel).rounded() * pixel, hy = (head.y / pixel).rounded() * pixel
    bright.addRect(region(hx - pixel, hy, 3 * pixel, pixel))
    bright.addRect(region(hx, hy - pixel, pixel, 3 * pixel))
    context.paint(dim, color(0xA9C8FF).opacity(fade * 0.55))
    context.paint(bright, color(0xFFFCEB).opacity(fade)) } }
// Integrate turbulent parcels in world space on a bounded, local pixel grid.
struct VolumetricPlume {
  typealias P = SIMD3<Double>
  private let time, wind: Double
  init(_ time: Double, _ wind: Double) { (self.time, self.wind) = (time, wind) }
  static func illuminate(_ field: CityVoxelFrame, _ p: SIMD3<Float>, to q: SIMD3<Float>? = nil, color: UInt32, power: Float) {
    field.add(.world(p, color, 8, power))
    if let q { field.add(.world((p + q) / 2, color, 5, power * 0.48), castsPool: false); field.add(.world(q, color, 3, power * 0.48), castsPool: false) } }
  fileprivate func flow(_ age: Double, _ phase: Double) -> P {
    let swirl = 8 * age + phase, drift = wind * age * age
    return P(drift + age * 0.21 * sin(swirl), -0.48 * drift + age * 0.19 * cos(swirl * 1.37), age) }
  fileprivate func age(_ i: Int, _ rate: Double) -> Double { let t = time * rate + Double(i) * 0.61803399; return t - floor(t) }
  struct Field {
    private struct Parcel { let at: CGPoint, depth, radius, heat: Double }
    private var cells: [Parcel] = [], edges = SIMD4<Double>(repeating: .infinity), hasSmoke = false
    init(capacity: Int = 0) { cells.reserveCapacity(capacity) }
    private static let grain = (0..<256).map { i -> Double in let x = i & 15, y = i >> 4; return Double((x * 31 ^ y * 71 ^ x * (y * 7)) & 15) / 15 }
    mutating func add(_ p: P, _ r: Double, _ heat: Double) {
      let at = Iso.project(p.x, p.y, p.z), radius = r * 7.5
      cells.append(.init(at: at, depth: Iso.sortKey(x: p.x, y: p.y, z: p.z), radius: radius, heat: heat))
      hasSmoke = hasSmoke || heat < 0
      edges = simd_min(edges, SIMD4<Double>(at.x, at.y, -at.x, -at.y) - radius) }
    private var bounds: CGRect { region(edges.x, edges.y, -edges.z - edges.x, -edges.w - edges.y) }
    private func step(for pitch: Double) -> Double { max(pitch, max(-edges.z - edges.x, -edges.w - edges.y) / 360) }
    mutating func raster(_ palette: [UInt32], pitch: Double, clip: CGRect? = nil, diffuse: Bool = false) -> (CGImage, CGRect) {
      let step = step(for: pitch), bounds = self.bounds
      // Smoke seals a texel in depth order. Pure emission is a maximum, so visit hot cores first.
      if hasSmoke { cells.sort { $0.depth < $1.depth } }
      else if cells.count > 64, let first = cells.first, first.radius > 4 * step { cells.sort { $0.heat < $1.heat } }
      let x0 = floor(bounds.minX / step) * step, y0 = floor(bounds.minY / step) * step
      let tile = region(0, 0, ceil(bounds.width / step) + 2, ceil(bounds.height / step) + 2)
      let window = clip.map { region(($0.minX - x0) / step, ($0.minY - y0) / step, $0.width / step, $0.height / step).integral.intersection(tile) } ?? tile
      let ox = Int(window.minX), oy = Int(window.minY), w = Int(window.width), h = Int(window.height)
      let stride = (w + 7) & ~7, pixels = UnsafeMutablePointer<UInt32>.allocate(capacity: w * h)
      let high: UInt64 = 0x8080808080808080, rim = diffuse ? 0 : 1, grainWeight = diffuse ? -3.1 : 0.76
      withUnsafeTemporaryAllocation(of: UInt8.self, capacity: stride * h) { density in
        density.initialize(repeating: 0)
        Self.grain.withUnsafeBufferPointer { gritTable in
          for cell in cells.reversed() {
            let cx = (cell.at.x - x0) / step, cy = (cell.at.y - y0) / step, r = max(0.8, cell.radius / step)
            let smoke = cell.heat < 0, scale = 1 / r, noise = smoke ? 0.21 : 0.29
            let ceiling = smoke ? 8 : min(8, max(1, Int(cell.heat + 0.76))), bias = UInt64(ceiling) * 0x0101010101010101
            let left = max(0, Int(cx - r) - ox), right = min(w - 1, Int(cx + r) - ox)
            let top = max(0, Int(cy - r) - oy), bottom = min(h - 1, Int(cy + r) - oy)
            guard left <= right, top <= bottom else { continue }
            let first = left & ~7, last = right & ~7, lo = UInt64.max << ((left & 7) * 8), hi = UInt64.max >> ((7 - (right & 7)) * 8)
            for y in top...bottom {
              let sy = y + oy, dy = (Double(sy) - cy) * scale, yy = dy * dy, row = density.baseAddress! + y * stride
              let grain = gritTable.baseAddress! + ((sy & 15) << 4)
              var block = first
              while block <= last {
                // Byte-local subtraction marks only lanes this parcel can still improve.
                let word = UnsafeRawPointer(row + block).loadUnaligned(as: UInt64.self).littleEndian
                var active = ~((word | high) - bias) & high & (block == first ? lo : .max) & (block == last ? hi : .max)
                while active != 0 { let x = block + active.trailingZeroBitCount / 8, sx = x + ox
                  active &= active - 1
                  let old = Int(row[x]), dx = (Double(sx) - cx) * scale, rr = dx * dx + yy, grit = grain[sx & 15]
                  guard rr + grit * noise < 1 else { continue }
                  if smoke { let light = old == 0 ? Int(1.8 - 1.65 * dx - 2.25 * dy + 1.25 * sqrt(1 - rr) + grit - 1) : 0
                    row[x] = old == 0 ? UInt8(9 + min(4, max(0, light))) : UInt8(old | 16) }
                  else { row[x] = UInt8(max(old, min(8, max(rim, Int(cell.heat - rr * 4.8 + grit * grainWeight))))) } }
                block += 8 } } } }
        withUnsafeTemporaryAllocation(of: UInt32.self, capacity: 16) { rgba in
          // Density is indexed independently of the palette. Short arc and mist
          // ramps used to read uninitialised texels above their last colour.
          for k in 0...(hasSmoke ? 13 : 8) {
            let rgb = palette[min(k, palette.count - 1)], a = diffuse ? UInt32(min(k, 8) * 31) : 255
            let premultiplied = diffuse ? (((rgb & 0xFF00FF) * a / 256) & 0xFF00FF) | (((rgb & 0xFF00) * a / 256) & 0xFF00) : rgb
            rgba[k] = k == 0 ? 0 : (premultiplied | (a << 24)).littleEndian }
          for y in 0..<h { let src = density.baseAddress! + y * stride, dst = pixels + y * w
            for x in 0..<w { dst[x] = rgba.baseAddress![Int(src[x] & 15)] } } } }
      let image = CityRGBABitmap.image(owning: pixels, width: w, height: h, space: CityRGBABitmap.sRGB)
      return (image, region(x0 + Double(ox) * step, y0 + Double(oy) * step, step * Double(w), step * Double(h))) }
    mutating func draw(_ ctx: CityInk, _ ramp: [UInt32], _ pitch: Double, _ opacity: Double, visible: CGRect? = nil, diffuse: Bool = false) {
      guard !cells.isEmpty, opacity > 0.015 else { return }
      let clip = visible?.cityInset(-3 * step(for: pitch) - 1)
      if let clip, !clip.intersects(bounds) { return }
      let (image, rect) = raster(ramp, pitch: pitch, clip: clip, diffuse: diffuse)
      ctx.shaded(min(1, opacity)).draw(image, in: rect) } }
  static let flame: [UInt32] = [0, 0x671925, 0xB71D18, 0xE33B10, 0xFF6B12, 0xFFAD28, 0xFFDD58, 0xFFF799, 0xFFFFE8,
                               0x100F15, 0x1C191E, 0x28232A, 0x37313A, 0x4C4449]
  private static let plasma: [UInt32] = [0, 0x2350A5, 0x137CE2, 0x069FFD, 0x17D4FF, 0x54F4FF, 0xAAFCFF, 0xE0FFFF, 0xFFFFFF]
  fileprivate static let jade: [UInt32] = [0, 0x194F49, 0x267D65, 0x29AF84, 0x39D9AB, 0x65F3CC, 0x98FFD6, 0xD5FFBC, 0xFFFDD7]
  static let hose: [UInt32] = [0, 0x759AB5, 0x92B5CE, 0xACCCE3, 0xBEDCF1, 0xD4EBFA, 0xE6F4FD, 0xF3FBFF, 0xFFFFFF]
  private static let tongues: [(Double, Double, Double, Double)] = [
    (-0.31, 0.28, 0.19, 1.03), (-0.39, -0.14, 0.27, 1.86), (0.13, -0.33, 0.23, 1.43), (0.36, -0.17, 0.16, 0.83),
    (-0.05, 0.04, 0.35, 2.35), (0.07, 0.34, 0.22, 1.19), (0.34, 0.13, 0.18, 0.72)]
  private static let tongueSamples = (0...20).map { j in let t = Double(j) / 20
    return (t, basis(8 * t), basis(19 * t), basis(12 * t)) }
  private static func basis(_ angle: Double) -> SIMD2<Double> { .init(sin(angle), cos(angle)) }
  func tongues(_ base: P, _ size: Double, sampleStride: Int) -> Field { var field = Field(capacity: 154 / sampleStride)
    for (i, v) in Self.tongues.enumerated() { let (x, y, width, length) = v, phase = time * 6 + Double(i) * 2.4 + base.x - base.y
      let wave = Self.basis(phase), twice = Self.basis(phase * 2), height = length * (1 + 0.21 * wave.x + 0.08 * cos(phase * 1.83))
      for j in stride(from: 0, to: Self.tongueSamples.count, by: sampleStride) {
        let (t, roll, flicker, heat) = Self.tongueSamples[j], curl = wave.x * roll.y - wave.y * roll.x
        let r = width * (1 + 0.18 * curl) * (1 - t) + 0.021, bend = t * (0.14 * curl + 0.06 * simd_dot(twice, flicker) + 0.29 * wind * t)
        field.add(base + P(x + bend, y - bend * 0.63, height * t + width * 0.47) * size, r * size, 8.9 - t * 7.6 + 0.58 * simd_dot(wave, heat)) } }
    return field }
  static let soot: [UInt32] = [0, 0x86909D, 0x697281, 0x555967, 0x414250, 0x32303B, 0x3C3138, 0x783F35, 0xB35128]
  func billows(_ base: P, _ size: Double, sampleStride: Int) -> Field { var smoke = Field(capacity: 56 / sampleStride)
    for i in stride(from: 0, to: 28, by: sampleStride) {
      let u = Double(i) / 28, a = 15 * u - time * 2.7 + base.x, bend = wind * 1.7 * u * u + 0.32 * u * sin(a)
      let p = P(bend, -0.55 * bend + 0.23 * cos(a), 0.74 + 5.1 * u), r = (0.55 + 0.52 * u + 0.16 * sin(a * 2)) * min(1, (1 - u) * 5)
      let density = 5.5 + 2.8 * max(0, 1 - 4 * u) - 3.4 * u * u
      smoke.add(base + p * size, r * size, density)
      smoke.add(base + (p + P(cos(a), sin(a * 1.4), 0.32) * r) * size, r * size * 0.69, density - 0.8) }
    return smoke } }
private extension VolumetricPlume {
  func exhaust(_ ctx: CanvasInk, _ mouth: Anchor3D, _ size: Double, _ strength: Double, _ viewport: CGRect) {
    var plume = billows(mouth.xyz, size, sampleStride: 1)
    plume.draw(ctx, Self.soot, max(0.22, 0.24 * size), strength, visible: viewport, diffuse: true)
  }
  func fire(_ ctx: CanvasInk, _ anchor: Anchor3D, size: Double, strength: Double, visible: CGRect? = nil, coarse: Bool = false) {
    let base = anchor.xyz, pitch = max(0.12, (coarse ? 0.28 : 0.18) * size), sampleStride = coarse ? 2 : 1
    var smoke = billows(base, size, sampleStride: sampleStride), fire = tongues(base, size, sampleStride: sampleStride), sparks = Path(), gold = Path(), bed = Path(), coals = Path()
    for i in stride(from: 0, to: 34, by: sampleStride) {
      let a = Double(i) * 2.39996, r = Double(3 + i % 5) * size, p = anchor.projected.shifted(cos(a) * r, sin(a) * r * 0.56)
      bed.addRect(region(p.x - size * 2, p.y - size, 4 * size, 2 * size)); if i % 3 == 0 { coals.addRect(region(p.x, p.y, size, size * 0.66)) }
      let t = age(i, 0.52 + 0.09 * Double(i % 4)), c = flow(t, Double(i)) * P(1.4, 0.75, 3.55)
      let q = base + (c + P(cos(Double(i)) * 0.66, sin(Double(i)) * 0.57, 0.44)) * size, point = Iso.project(q.x, q.y, q.z)
      Grid.native.addLine(&sparks, from: point, to: point.shifted(-wind * size * t, size * (1 - t)), cells: 2)
      if t < 0.57 { gold.spark(point, 2) } }
    ctx.paint(bed, FX.color(0x261A22).opacity(strength * 0.88)); ctx.paint(coals, FX.color(0xFB5917).opacity(strength))
    smoke.draw(ctx, Self.soot, pitch * 1.55, strength, visible: visible, diffuse: true)
    fire.draw(ctx, Self.flame, pitch, strength * 1.5, visible: visible)
    ctx.paint(sparks, FX.color(0xFF6922).opacity(strength)); ctx.paint(gold, FX.color(0xFFF69A).opacity(strength)) }
  func torrent(_ from: P, _ to: P, coarse: Bool) -> (CGImage, CGRect) {
    // Depth cuts partition one moving jet. Restarting the phase, head and impact
    // in each cut produced a string of explosive rings all the way to the mouth.
    let delta = to - from, side = P(-delta.y, delta.x, 0) / max(0.01, hypot(delta.x, delta.y))
    let length = max(0.01, simd_length(delta)), up = simd_cross(delta / length, side)
    let samples = max(1, Int(ceil(length * (coarse ? 6 : 10))))
    var jet = Field(capacity: 3 * (samples + 1))
    for i in 0...samples {
      let u = Double(i) / Double(samples)
      let swell = 0.96 + 0.21 * sin(19 * u - time * 12) + 0.13 * sin(37 * u - time * 17)
      let r = (0.52 + 0.68 * u) * swell, arc = u * (1 - u)
      let sway = arc * (1.7 * sin(10 * u - time * 6) + wind), lift = arc * sin(15 * u - time * 9), p = from + delta * u + side * sway + up * lift
      jet.add(p, r, 6.2 + swell)
      jet.add(p, r * 0.63, 10.4 + 0.67 * sin(25 * u - time * 15))
      if i < samples, i % 2 == 0 { let a = u * length * 9.7 + time * 8
        jet.add(p + (side * sin(a) + up * cos(a)) * (r * 0.86), r * (0.49 + 0.22 * sin(3 * a)), 5.1) } }
    // Three expanding shells peel backward off the moving front.
    for i in 0..<3 { let t = age(i, 1.7)
      for j in 0..<54 { let v = Double(j % 3) / 2, a = Double(j / 3) * (.pi / 9) + t * 3
        let u = t - v * 0.125
        guard u > 0 else { continue }
        let r = (0.35 + 1.2 * t + 1.05 * v) * (1 + 0.07 * sin(a * 5 - time * 16))
        jet.add(from + delta * u + (side * cos(a) + up * sin(a)) * r, 0.12 + 0.09 * (1 - v), 6.4 - 2 * v) } }
    jet.add(from, 0.9, 10); jet.add(to, 1.1 + 0.15 * Motion.wave(time, hz: 19 / (2 * .pi)), 10.8)
    for i in 0..<26 { let t = age(i, 1.7), a = Double(i) * 2.4
      jet.add(to + P(2.4 * cos(a), 2.4 * sin(a), 6 * (1 - t)) * t, 0.42 - t * 0.24, 8.8 - t * 5) }
    let (image, rect) = jet.raster(Self.plasma, pitch: coarse ? 0.56 : 0.24)
    return (image, rect) }
  func bolide(_ ctx: CanvasInk, _ head: P, _ tail: P, size: Double) { let delta = tail - head
    var smoke = Field(), body = Field()
    for i in 0...44 { let u = Double(i) / 44, a = u * 22 - time * 11, p = head + delta * u
      let r = size * (0.16 + 1.02 * (1 - u)) * (0.94 + 0.16 * sin(a)), eddy = P(cos(a) * r * 0.55, sin(a) * r, cos(a * 1.7) * r * 0.68)
      if u > 0.18 { smoke.add(p + eddy + P(wind * u, 0, 1.2 * u), r * (1 + u * 3), -1) }
      body.add(p + eddy * u, r, 8.5 - 6 * u)
      if u < 0.48 { body.add(p, r * 0.66, 11 - 7 * u) } }
    smoke.draw(ctx, Self.flame, 0.53, 0.83)
    body.draw(ctx, Self.flame, 0.25, 1) }
  static let dust: [UInt32] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0x57493E, 0x786552, 0x978168, 0xB39B79, 0xD5BE9A]
  func dustWave(_ ctx: CanvasInk, _ base: P, age u: Double, spread: Double, strength: Double) {
    guard (0..<1).contains(u) else { return }
    Parcels.dust(spread: spread).draw(ctx, at: base, t: u, wind: wind, strength: strength * min(1, u * 18) * pow(1 - u, 0.78)) }
  func spring(_ ctx: CanvasInk, _ p: CGPoint, _ strength: Double) {
    let phase = time * 1.6 + p.x * 0.12, pulse = strength * (0.72 + 0.24 * sin(phase))
    var ink = ctx
    Grid.wash(&ink, at: p, rx: 12, ry: 5, color: FX.color(0x39D7AA).opacity(pulse * 0.38))
    FX.scatter(&ink, 9, (0x5CE7B2, pulse * 0.72), (0xB4FFDD, pulse)) { b, i in
      let a = Double(i) * 2.4 + phase * 0.12, t = age(i, 0.23)
      if i < 2 { let r = 4 + 4.5 * Double(i) + 1.24 * sin(phase)
        Grid.detail.addRing(&b.base, at: p, rx: r, ry: r * 0.43, phase: i * 2) }
      b.middle.spark(p.shifted(6 * cos(a), 2 * sin(a) - 13 * t), 6 * sin(.pi * t)) } }
  func stream(_ ctx: CanvasInk, _ a: P, _ b: P, strength: Double, scale: CGFloat, radius: Double = 0) {
    let delta = b - a, projectedLen = hypot((delta.x - delta.y) * Iso.s, (delta.x + delta.y) * Iso.fy - delta.z * Iso.fz) * scale
    let steps = min(128, max(8, Int(projectedLen / 4), radius == 0 ? 0 : Int(ceil(hypot(simd_length(delta), 6.5 * abs(radius)) / 0.19))))
    var field = Field()
    for i in 0...steps { let u = Double(i) / Double(steps), phase = u * 13 - time * 3.8, r = radius * (1 - u)
      let p = a + delta * u + P(cos(phase) * r, sin(phase) * r, radius == 0 ? sin(u * .pi) * 1.8 : 0)
      field.add(p, 0.19 + abs(r) * 0.15, 5.4 + 2.2 * sin(phase * 3)) }
    field.draw(ctx, Self.jade, 0.29, strength) }
  func vapor(_ ctx: CanvasInk, _ anchor: Anchor3D, rise: Double, strength: Double, heat: Weather.ExhaustHeat, shimmer: Double = 0, seed: UInt64 = 0) {
    Parcels.vapor(heat).draw(ctx, at: anchor.xyz, t: time, wind: wind, strength: strength * 0.72, seed: seed, rise: rise)
    guard shimmer > 0 else { return }
    // Heat shimmer: a few short wavering strands where the column leaves the vent, never an area fill.
    var ink = ctx
    FX.scatter(&ink, 6, (0xE09565, 1.6 * shimmer), (0xFFD190, 2 * shimmer)) { batch, i in
      let t = age(i, 0.47), sway = 0.22 * Motion.wave(time, hz: 6.1 / (2 * .pi), phase: Double(i) * 2.4 + 9 * t)
      let p = anchor.xyz + P(Double(i % 3 - 1) * 0.32 + sway, Double(i % 2) * 0.3 - 0.15, rise * (0.25 + 0.75 * t))
      let a = Iso.project(p.x, p.y, p.z), b = Iso.project(p.x - 0.4 * sway, p.y, p.z + 0.2 + 0.35 * (1 - t))
      Grid.native.addLine(&batch.base, from: a, to: b, cells: 1)
      if i % 3 == 0 { batch.middle.spark(b, 1) } } }
  static let warm: [UInt32] = [0, 0x827271, 0x997D74, 0xAC8A7C, 0xC49279, 0xE09565, 0xFFB775, 0xFFD190, 0xFFEBD0]
  static let steam: [UInt32] = [0, 0xA5B7BB, 0xB3C2C5, 0xC0CFD1, 0xCDD7DA, 0xD8E5E7, 0xE9F3F7, 0xEEF8FD, 0xFFFFFF]
  func mist(_ ctx: CanvasInk, _ at: P) { var field = Field()
    for i in 0..<48 { let a = Double(i) * 2.4, t = age(i, 0.073)
      let p = at + P(32 * cos(a), 7 * sin(a), 3 * Motion.wave(time, hz: 0.5 / (2 * .pi), phase: a)) + flow(t, a) * 4
      field.add(p, (4 + 2 * sin(a)) * sin(.pi * t), 3 + 2 * t) }
    field.draw(ctx, [0, 0x15292F, 0x1E383F, 0x25464B, 0x365B5E, 0x56847C, 0x61918D], 1.2, 0.47) }
}
// Looping plumes share one age and flow; one-shot bursts use the event's normalized age.
enum Parcels {
  fileprivate typealias P = VolumetricPlume.P
  fileprivate enum Kind: Sendable { case billow, vapor, motes, spray, dust, impact }
  fileprivate struct Spec: Sendable {
    let kind: Kind, count: Int, reach: P, radius: SIMD2<Double>, palette: [UInt32]
    var rate = 0.0, heat = SIMD2(7.6, 3.6), pitch = 0.24, diffuse = true
    func draw(_ ctx: CityInk, at base: P, t: Double, wind: Double = 0, strength: Double, seed: UInt64 = 0,
              rise: Double = 1, spread: CGSize = .zero, visible: CGRect? = nil, marks: (P) -> Void = { _ in }) {
      guard strength > 0.015 else { return }
      let plume = VolumetricPlume(t, wind)
      var field = VolumetricPlume.Field(capacity: kind == .billow ? 0 : count), light = Path(), dark = Path()
      for i in 0..<count {
        let u = rate > 0 ? plume.age(i, rate) : t, a = Double(i) * 2.39996 + Double(seed & 7)
        let eased = Curve.ss(0, 1, u)
        var p: P, r = radius.x + (radius.y - radius.x) * eased
        switch kind {
        case .billow:
          let o = Double(i) - Double(count - 1) / 2, drift = o * (reach.x + reach.y * u)
          p = base + P(drift, -0.35 * drift, 0.35 + reach.z * u - 0.16 * abs(o))
          let at = Iso.project(p.x, p.y, p.z)
          if i.isMultiple(of: 2) { FX.addBillow(&light, at, r / FX.texel) } else { FX.addBillow(&dark, at, r / FX.texel) }
          continue
        case .vapor, .motes:
          let phi = Parcels.unit(seed ^ UInt64(i)) * 2 * .pi
          p = base + plume.flow(u, phi) * P(reach.x, reach.y, reach.z * rise)
          if kind == .motes { p += P(cos(a) * spread.width, sin(a * 3) * spread.height, 0); r *= sin(.pi * u) }
        case .spray:
          let d = reach.x * u * (0.5 + Double(i % 4) * 0.18)
          let rise = reach.y == 0 ? u : u * (1 - u) * (0.5 + Double(i % 5) * 0.12)
          p = base + P(cos(a) * d, sin(a) * d, reach.z * rise)
        case .dust:
          let grit = sin(a * 6.8), d = (0.16 + 0.84 * sqrt(u)) * reach.x * (0.57 + 0.43 * grit)
          p = base + P(cos(a) * d + 0.8 * wind * u, sin(a) * d, u * (0.65 + 0.44 * grit))
          r += 0.11 * grit
        case .impact:
          let d = reach.x + reach.y * u, x = cos(a) * d, y = sin(a) * d
          marks(base + P(x, y, u * (1 - u) * (1 + 0.3 * Double(i))))
          p = base + P(0.62 * x + 0.45 * wind * u * u, 0.62 * y, 0.12 + u * (0.74 + 0.13 * Double(i))) }
        field.add(p, r, heat.x + (heat.y - heat.x) * eased)
        if kind == .spray { marks(p) } }
      if kind == .billow { var ink = ctx
        FX.fill(&ink, dark, palette[0], strength); FX.fill(&ink, light, palette[1], strength) }
      else { field.draw(ctx, palette, pitch, strength, visible: visible, diffuse: diffuse) } } }
  fileprivate static func seed(_ id: String) -> UInt64 { UInt64(UInt(bitPattern: cityStableByteHash(id))) }
  fileprivate static func unit(_ seed: UInt64) -> Double {
    var rng = SplitMix64(state: seed)
    return Double(rng.next() >> 11) * 0x1p-53 }
  fileprivate static let faultArc = Spec(kind: .spray, count: 6, reach: .init(0.45, 1, 0.9), radius: .init(0.08, 0.03),
    palette: [0xFFFFFF, 0x9FD8FF], rate: 4, pitch: 0.09, diffuse: false)
  fileprivate static let throttleMist = Spec(kind: .vapor, count: 14, reach: .init(1.1, 0.8, 1.44), radius: .init(0.08, 0.35),
    palette: [0xDCEEFF, 0xDCEEFF], rate: 1 / 2.4, pitch: 0.21)
  fileprivate static let trainPulse = Spec(kind: .vapor, count: 9, reach: .init(1.8, 0.9, 2.8), radius: .init(0.22, 0.76),
    palette: [0, 0x4A4440, 0x3A3632, 0x554844, 0x895034, 0xBD602C, 0xEB7422, 0xFF8D31, 0xFFC15D], rate: 0.18, pitch: 0.28)
  fileprivate static let exitPuff = Spec(kind: .billow, count: 3, reach: .init(0.42, 0.9, 2.1), radius: .init(0.75, 1.45), palette: [0xC9E0DB, 0xF5F7E0])
  fileprivate static let hazardSigh = Spec(kind: .billow, count: 5, reach: .init(0.42, 0.9, 3.1), radius: .init(0.95, 1.65), palette: [0xFA694D, 0xFFBA4D])
  fileprivate static func vapor(_ heat: Weather.ExhaustHeat, soot: Bool = false) -> Spec {
    Spec(kind: .vapor, count: 5, reach: .init(1.7, 0.8, 1), radius: .init(0.11, 0.29),
         palette: soot ? [0,0x302D2A,0x383431,0x403B39,0x4A4440,0x56504C,0x665D58,0x746963,0x847974] : heat == .cool ? VolumetricPlume.steam : heat == .warm ? VolumetricPlume.warm : VolumetricPlume.flame,
         rate: 0.39, heat: .init(heat == .ember ? 8 : 6, heat == .ember ? 4 : 2), pitch: 0.22, diffuse: heat == .cool) }
  /// Exhaust of one working machine, broad enough to count from the fitted view.
  fileprivate static let stack = Spec(kind: .vapor, count: 11, reach: .init(9, 3.4, 1), radius: .init(0.5, 1.9),
                                      palette: VolumetricPlume.steam, rate: 0.17, heat: .init(6, 2), pitch: 0.4, diffuse: true)
  fileprivate static let golemDust = Spec(kind: .motes, count: 32, reach: .init(2, 1.1, 5), radius: .init(0.22, 0.22),
                                          palette: VolumetricPlume.jade, rate: 0.29, heat: .init(7.5, 7.5), pitch: 0.31, diffuse: false)
  fileprivate static func contact(splash: Bool, heavy: Bool) -> Spec {
    Spec(kind: .spray, count: splash || heavy ? 18 : 12, reach: .init(splash ? 1.6 : heavy ? 1.2 : 0.55, splash ? 1 : 0, splash ? 6 : 0.65),
         radius: .init(0.10, 0.38), palette: splash ? VolumetricPlume.hose : VolumetricPlume.steam) }
  fileprivate static func dust(spread: Double) -> Spec {
    Spec(kind: .dust, count: 13, reach: .init(spread, 0, 0), radius: .init(0.27, 0.82),
         palette: VolumetricPlume.dust, heat: .init(repeating: -1), pitch: 0.44, diffuse: false) }
  fileprivate static func impact(hot: Bool) -> Spec {
    Spec(kind: .impact, count: 6, reach: .init(0.16, 0.62, 0), radius: .init(0.13, 0.35),
         palette: hot ? VolumetricPlume.steam : VolumetricPlume.hose, heat: .init(8, 5), pitch: hot ? 0.36 : 0.27) }
}
private extension CityWorldAnchor { var xyz: VolumetricPlume.P { .init(x, y, z) } }
extension CityRenderer {
  func gatherFantasyLights(into field: CityVoxelFrame, frame f: CityFantasyFrame, visible: CGRect) {
    func seen(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat = 0) -> Bool { visible.cityInset(-30).contains(Iso.project(x, y, z)) }
    if let visit = f.alien, seen(visit.landing.center.x, visit.landing.center.y) {
      for scout in visit.scouts where scout.opacity > 0.3 { field.add(.world(world(scout.x, scout.y, scout.z + 0.55), 0x9CFFB8, 0.9, Float(0.45 * scout.opacity))) } }
    if !field.directives.shroud, let target = f.golem.location, f.golem.restoration > 0.02, let cell = field.directives.world.field.index(target) {
      let z = field.directives.world.surfaceZ(ordinal: field.directives.world.field.plot[cell], at: target) + 1.6
      if seen(target.x, target.y, z) { VolumetricPlume.illuminate(field, world(target.x, target.y, z), color: 0x80DE8E, power: Float(0.37 * f.golem.restoration)) } }
    if let cthulhu = f.cthulhu {
      let site = cthulhu.site, eyeZ = cthulhu.elevation + Units.world(48) * Eldritch.cthulhuScale
      if seen(site.x, site.y, eyeZ) { field.add(.world(world(site.x + Units.world(10) * Eldritch.cthulhuScale, site.y - Units.world(2) * Eldritch.cthulhuScale, eyeZ), 0x9FFFE0, Float(Units.world(12) * Eldritch.cthulhuScale), 2.6 * Float(CitySkyOmens.phi(cthulhu.abyss))), castsPool: false) }
      for p in cthulhu.tentacles where seen(p.point.x, p.point.y, p.z) {
        field.add(.world(world(p.point.x, p.point.y, p.z + 1.1), 0x53BDA7, 2.1, Float(0.32 * Double(p.rise) * CitySkyOmens.phi(cthulhu.abyss / 0.6))))
      }
    }
    if let king = f.yellowKing, seen(king.x, king.y, king.floor) { let sign = king.court.point(13, 0)
      let flame = king.intensity * king.rise
      field.add(.world(world(sign.x, sign.y, king.floor(at: sign) + Eldritch.theaterDeckHeight + 0.19), 0xFFE385, 2.7, Float(0.86 * flame)))
      for side in [-1, 1] { let p = king.court.point(Eldritch.brazierX, side * Eldritch.brazierY)
        let beat = (king.theaterPhase + (side < 0 ? 0 : 2)) & 3
        field.add(.world(world(p.x, p.y, king.floor(at: p) + Units.world(15) * Eldritch.theaterScale), 0xFFBB61, 3, Float((1 + 0.09 * Double(beat)) * flame)))
      } } }
  private func enqueueBlast(_ b: Blast, pass: Pass, ground: CanvasInk) {
    let world = pass.frame.directives.world, p = CGPoint(city: b.o), z = CGFloat(b.o.z), a = Float(world.alpha)
    let age = max(0, b.age + Float(WorldClock.dt) * (a - 1))
    let r = reduceMotion ? b.rMax * 0.5 : b.rPrev + (b.r - b.rPrev) * a
    let alpha = reduceMotion ? 0.3 * (1 - Curve.ss(0.3, 0.5, age)) : 0.55 * (1 - Curve.ss(0, b.rMax, r))
    let center = Iso.project(p.x, p.y, z), radius = CGFloat(r)
    let rx = radius * Iso.s * sqrt(2), ry = radius * Iso.fy * sqrt(2)
    let box = CGRect(x: center.x - rx, y: center.y - ry, width: 2 * rx, height: 2 * ry)
    guard pass.visible.intersects(box.cityInset(-10)) else { return }
    if alpha > 0, r > 0 { ground.pixels(FX.color(0xE8E2D0).opacity(Double(alpha))) {
      Grid.screen.addRing(&$0, at: center, rx: rx, ry: ry, width: 2 + 0.4 * CGFloat(cbrtf(b.e))) } }
    let flash = Double((1 - Curve.ss(0, 0.35, age)) * Curve.phi(b.e * 0.35))
    if flash > 0 {
      var ink = ground
      let reach = CGFloat(12 + 13 * cbrtf(b.e))
      Grid.wash(&ink, at: center, rx: reach, ry: reach * 0.55, color: FX.color(b.heat > 0.7 ? 0xB5F2FF : 0xFFC98E).opacity(flash)) }
    if !reduceMotion {
      let fade = Double(0.5 * (1 - Curve.ss(b.rMax / 24, b.rMax / 24 + 1.6, age)))
      for i in 0..<Int(12 + 5 * cbrtf(b.e)) {
        let theta = Double(i) * 2.39996, d = Double(r) * 0.85 * (0.82 + Double(i % 11) * 0.036)
        let q = Iso.project(p.x + cos(theta) * d, p.y + sin(theta) * d, z + CGFloat(age) * 0.18)
        ground.pixels(FX.color(0x8C8274).opacity(fade)) { Grid.screen.addDisc(&$0, at: q, rx: CGFloat(1 + i % 3), ry: CGFloat(1 + i % 3), fringe: true) } } }
    guard b.heat > 0 else { return }
    let f = world.field
    for raw in f.active { let i = Int(raw)
      guard f.heat[i] >= 160, WorldField.gougeLevel(f.gouge[i]) >= 3 else { continue }
      let q = f.center(i)
      guard q.cityDistance(p) < CGFloat(b.bowl) else { continue }
      let theta = Double(i & 15) * .pi / 8, d = f.cell * 0.38
      let vein = [Iso.project(q.x - d * cos(theta), q.y - d * sin(theta), z), Iso.project(q.x + d * 0.13, q.y - d * 0.22, z),
                  Iso.project(q.x + d * cos(theta), q.y + d * sin(theta), z)]
      let glow = Double(Curve.phi((Float(f.heat[i]) - 160) / 60))
      ground.pixels(FX.color(0xFF7A2A).opacity(glow)) { Grid.detail.addPolyline(&$0, vein, cells: 3) }
      ground.pixels(FX.color(0xFFD08A).opacity(glow)) { Grid.detail.addPolyline(&$0, vein) } }
  }
  private func enqueueMythicWork(_ pass: Pass, into queue: inout DrawQueue, ground: inout [CityLiveDraw], plume: VolumetricPlume) {
    let f = pass.frame.fantasy, strike = f.kaiju
    if let target = strike.target, (-2..<3.5).contains(strike.elapsed) {
      let at = Anchor3D(target, strike.targetZ), rig = KaijuRig(pass.frame.kaiju, still: reduceMotion, night: pass.sample.night)
      if strike.elapsed < 0, !reduceMotion {
        for near in [false, true] { let (x, _, lane, _) = rig.step(near), p = VolumetricPlume.P(rig.world(x + 8, lane, 0))
          if pass.visible.padded(28, 28).contains(Iso.project(p.x, p.y, p.z)) {
            ground.append { plume.dustWave($0, p, age: Curve.unit((strike.elapsed + (near ? 1.55 : 2)) / 1.65),
              spread: 3.1, strength: pass.field.policy.wet ? 0.38 : 0.83) } } } }
      if strike.skyBeam > 0.025 { let mouth = rig.mouth, bounds = CGRect.citySpan(Iso.project(mouth), at.projected).padded(36, 36)
        let visible = pass.visible
        let start = Anchor3D(CGFloat(mouth.x), CGFloat(mouth.y), CGFloat(mouth.z))
        if visible.intersects(bounds) {
          let (jet, rect) = plume.torrent(start.xyz, at.xyz, coarse: !pass.field.detail.fineFX)
          let a = start.projected, b = at.projected
          let horizontal = abs(b.x - a.x) >= abs(b.y - a.y)
          let origin = horizontal ? a.x : a.y, end = horizontal ? b.x : b.y
          let lo = horizontal ? rect.minX : rect.minY, hi = horizontal ? rect.maxX : rect.maxY
          enqueueVolume("kaiju.plasma", start, at, 2.4, visible: visible, into: &queue) { ink, _, _, u, v in
            let left = u == 0 ? (origin < end ? lo : hi) : origin + (end - origin) * u
            let right = v == 1 ? (origin < end ? hi : lo) : origin + (end - origin) * v
            var clip = rect
            if horizontal { clip.origin.x = min(left, right); clip.size.width = abs(right - left) }
            else { clip.origin.y = min(left, right); clip.size.height = abs(right - left) }
            ink.clip(to: Path(clip), style: FillStyle(antialiased: false))
            ink.shaded(min(1, strike.skyBeam * 1.25)).draw(jet, in: rect) } } }
    }
    let snapshot = pass.frame.directives.world, field = snapshot.field, coarse = !pass.field.detail.fineFX
    func fire(_ id: Int, cell: Int, radius: CGFloat, height: CGFloat, strength: @autoclosure () -> Double, size: @autoclosure () -> Double) {
      let at = snapshot.anchor(cell), box = at.footprint(radius, height)
      guard pass.visible.intersects(box.projectedBounds.padded(22, 36)) else { return }
      let phase = Double(SplitMix64.mix(UInt64(truncatingIfNeeded: cell)) & 255) / 255
      let power = strength(), plumeSize = size() * (0.48 + 0.29 * phase) * sqrt(power)
      let front = VolumetricPlume((reduceMotion ? 0 : pass.time) + phase * 3.73, pass.field.mood.wind)
      queue.enqueue(.init("field.fire.\(id)", at, box: box)) { front.fire($0, at, size: plumeSize, strength: power, visible: pass.visible, coarse: coarse) } }
    for front in snapshot.fires where front.intensity > 0.025 && !field.islands.contains(front.plotID) {
      fire(front.id, cell: front.cell, radius: 2.2, height: 11, strength: front.intensity, size: 1.35 + 0.62 * Curve.unit(front.mass / 3)) }
    // On an island show individual fronts, not a single plume jumping to the next cell after each drop.
    for raw in field.active { let i = Int(raw)
      guard field.fire[i] > 6, field.plot[i] != 0, field.islands.contains(field.plotIDs[Int(field.plot[i]) - 1]) else { continue }
      fire(i, cell: i, radius: 1.6, height: 8, strength: Double(field.fire[i]) / 255, size: 1.25 - 0.55 * Curve.unit(Double(field.water[i]) / 72)) }
    let strength = f.golem.restoration
    guard strength > 0.025, let point = f.golem.location, let target = f.golem.recoverySite,
          let plot = pass.plan.visiblePlots.first(where: { $0.footprint.contains(target) }) else { return }
    let z = surfaceZ(plot)
    for i in 0..<7 { let angle = CGFloat(i) * 2.39996, radius = CGFloat(17 + i % 3 * 5) / 10
      let patch = point.shifted(radius * cos(angle), radius * sin(angle))
      if plot.footprint.contains(patch) {
        enqueueGolemFern(pass, into: &queue, at: .init(patch, z), index: i + 12, vigor: strength, scale: Units.scorchedFernScale, opacity: strength) } } }
  private func enqueueFantasy(_ pass: Pass, into queue: inout DrawQueue, ground: inout [CityLiveDraw], titan: TitanPose) {
    let state = pass.frame, f = state.fantasy, sample = pass.sample, time = pass.time, visible = pass.visible.cityInset(-24)
    func seen(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat = 0) -> Bool { visible.contains(Iso.project(x, y, z)) }
    if let fairy = f.fairy, seen(fairy.center.x, fairy.center.y) {
      let c = fairy.center, lush = fairy.glow > 0, base = Anchor3D(c), box = base.footprint(CityFantasySites.fairyHalf, lush ? 0.66 : 0.30)
      let model = Model(Fantasy.fairyKey(lush: lush)) { Fantasy.fairyRing(lush: lush) }
      pass.sprites.put(&queue, .init("fantasy-fairy", base, box: box, target: .fantasy(.fairyRing), radius: 6), model, after: { [wildlife = state.wildlife] ctx in
        if pass.field.detail.visible(6 * Weather.fxTexel) { FX.drawInsects(context: &ctx, wildlife: wildlife) } }) }
    let plume = VolumetricPlume(reduceMotion ? 0 : time, pass.field.mood.wind)
    for meteor in f.meteors {
      let site = meteor.site, z = meteor.z, id = meteor.plotID ?? "", size: Double = meteor.grand ? 1.6 : 1.12
      if let fall = meteor.fall {
        let p = Director.meteorPosition(site: site, fall: fall), start = Director.meteorPosition(site: site, fall: 0), at = Anchor3D(p.x, p.y, p.z + z)
        let tail = at.xyz + VolumetricPlume.P(start.x - site.x, start.y - site.y, start.z) * (size * (0.18 + fall * 0.22))
        let head = at.projected, bounds = CGRect.citySpan(head, Iso.project(tail.x, tail.y, tail.z)).padded(23, 23)
        if pass.visible.intersects(bounds) {
          pass.sprites.put(&queue, Entity("fantasy-meteor-\(id)", at, box: at.footprint(size, 2 * size), bounds: bounds, visual: head.citySquare(10), target: .meteor(id), radius: 8),
              .init(Fantasy.meteorKey, Fantasy.meteor), angle: Int(time * 6) & 15, scale: size * Units.meteorScale, casts: false,
              bodyVisible: seen(at.x, at.y, at.z), before: { plume.bolide($0, at.xyz, tail, size: size) }) } } }
    for b in state.directives.world.blasts { ground.append { enqueueBlast(b, pass: pass, ground: $0) } }
    enqueueMythicWork(pass, into: &queue, ground: &ground, plume: plume)
    enqueueIncidents(pass, into: &queue)
    // The crop imprint outlives the UFO and its scouts.
    if let crop = f.cropCircle, crop.opacity > 0.02, seen(crop.center.x, crop.center.y) {
      ground.append { context in decal(context.shaded(crop.opacity), "fantasy.crop-circle", crop.center.cityProjection) { Self.cropCircle() } } }
    if let visit = f.alien {
      for (index, scout) in visit.scouts.enumerated() where scout.opacity > 0.02 && seen(scout.x, scout.y) {
        let beat = Int((scout.phase * 4).rounded(.down)) & 3, scanning = scout.emote != nil, key = Fantasy.scoutKey(beat: beat, walking: scout.walking, scanning: scanning)
        let angle = bearing(scout.heading), build = { Fantasy.scout(beat: beat, walking: scout.walking, scanning: scanning) }
        let anchor = Anchor3D(scout.x, scout.y, scout.z), foot = anchor.projected, target = visit.landing.target
        let box = anchor.footprint(0.2, Units.world(Director.scoutTexels)), entity = Entity("fantasy-scout-\(index)", anchor, box: box, target: .fantasy(.alien), radius: 6)
        pass.sprites.put(&queue, entity, .init(key, build), at: foot, angle: angle, opacity: scout.opacity, ground: Iso.project(scout.x, scout.y),
            lift: Units.texels(scout.z), after: { [wet = state.policy.wet] context in
          if scanning, index == 0, !wet {
            VolumetricPlume(time, 0).stream(context, anchor.xyz + .init(0, 0, 0.28), Anchor3D(target, 0.2).xyz, strength: 0.75, scale: pass.field.detail.density) }
        }) } }
    enqueueEldritch(pass, into: &queue, ground: &ground)
    for (index, bird) in state.wildlife.gulls.enumerated() where seen(bird.x, bird.y, bird.z) {
      pass.sprites.bird(&queue, "abyss-gull-\(index)", bird, .gull(bird.beat), Gulls.scale, visual: bird.pose.foot.projected.centered(10, 8))
    }
    enqueueGolemMeadow(pass, into: &queue, titan: titan)
    // A dragon's shadow can enter before the flock or its body.
    if let dragon = f.dragon, dragon.opacity > 0.02 {
      let lighting = pass.lighting, viewport = pass.visible, scale = Fantasy.dragonScale
      let flight = dragon.pose(still: reduceMotion), angle = flight.angle, wing = flight.phase
      let anchor = flight.foot, body = anchor.projected, model = Model(Fantasy.dragonKey(wing: wing)) { Fantasy.dragon(wing: wing) }
      let shadow = Dragon.shadowProjection(dragon, lighting: lighting)
      if lighting.shadowOpacity > 0, viewport.intersects(Dragon.bounds(at: shadow.anchor, angle: angle, rise: shadow.rise)) {
        let stamp = model.stamp(shadow.anchor, angle, scale, pass.field)
        queue.shadows.add { stamp.cast(in: $0.shaded(lighting.shadowOpacity * dragon.opacity), lighting: lighting, layer: .opaqueCast, build: model.build) } }
      let bounds = Dragon.bounds(at: body, angle: angle)
      if viewport.intersects(bounds.cityInset(-80)) {
        let visibleSwifts = viewport.cityInset(-14)
        let dragonBox = WorldBox.around(x: anchor.x, y: anchor.y, radius: 3, z0: anchor.z - 1, z1: anchor.z + 3)
        let entity = Entity("fantasy-dragon", anchor, .aerial, box: dragonBox, visual: bounds, target: dragon.opacity > 0.3 ? .fantasy(.dragon) : nil, radius: 10)
        pass.sprites.put(&queue, entity, model, at: body, angle: angle, scale: scale, nearby: false, opacity: dragon.opacity, casts: false, bodyVisible: bounds.intersects(viewport), before: { [self] context in
          Dragon.drawSunbeams(context: &context, at: body, lighting: lighting, daylight: sample.dayAmount)
          Dragon.drawMotes(context: &context, motes: state.wildlife.motes)
          for swift in state.wildlife.swifts {
            let flight = swift.pose, point = flight.foot.projected
            guard visibleSwifts.contains(point) else { continue }
            let bird = Model.swift(flight.phase)
            decal(context, bird.key, point, z: flight.foot.z, angle: flight.angle, scale: Fantasy.dragonSwiftScale, build: bird.build)
          } })
      } } }
  private func enqueueEldritch(_ pass: Pass, into queue: inout DrawQueue, ground: inout [CityLiveDraw]) {
    let f = pass.frame.fantasy, visible = pass.visible.cityInset(-12)
    if let cthulhu = f.cthulhu {
      let site = cthulhu.site, clock = reduceMotion ? 0 : cthulhu.clock
      let pose = cthulhu.pose(still: reduceMotion), beat = pose.phase, z = pose.foot.z, at = pose.foot, presence = CitySkyOmens.phi(cthulhu.abyss / 0.1)
      let stirring = false
      let surge = CitySkyOmens.phi(log1p(cthulhu.abyss / 0.2))
      for (i, limb) in cthulhu.tentacles.enumerated() where limb.rise > 0.02 { let p = limb.point
        let foot = Anchor3D(p, limb.z), v = (i * 2 + 1) % 3, b = (beat + i) & 3
        let scale = CGFloat(2.1 + 5.3 * surge - 0.6 * CitySkyOmens.phi(cthulhu.flinch)) * limb.rise, inBay = staticPaths.canyon?.bay.contains(p) == true
        guard visible.intersects(foot.footprint(5, 8).projectedBounds) else { continue }
        let model = Model("abyss.river.\(v).\(b)") { Eldritch.riverTendril(variant: v, beat: b) }
        let stack = CityStackLibrary.shared.model(model.key, build: model.build)
        let box = stack.worldBox(at: p, z: foot.z, scale: scale)
        let wave = Anchor3D(p, foot.z + 0.03)
        queue.enqueue(.init("abyss-brine-\(i)", wave, box: wave.footprint(4, 1))) { [self] ctx in
          let t = Motion.cycle(clock * (0.48 + 0.04 * Double(i)) + Double(i) * 0.39, period: 1)
          var water = ctx.shaded(presence)
          if inBay, let canyon = staticPaths.canyon { water.clip(to: canyon.opening) } else { water.clip(to: CityShoreline.wetSurface, style: FillStyle(eoFill: true)) }
          let radius = Iso.s * scale * 0.22
          for u in [t, (t + 0.5).truncatingRemainder(dividingBy: 1)] {
            let r = radius * (0.86 + u)
            water.pixels(FX.color(0x89CEBF).opacity(0.65 * (1 - u))) {
              Grid.detail.addRing(&$0, at: wave.projected, rx: r, ry: r * 0.46, phase: i) }
          }
          for j in 0..<7 {
            let angle = Double(j) * 2.4, u = (t + Double(j) * 0.31).truncatingRemainder(dividingBy: 1)
            let r = radius * (0.74 + u * 0.7)
            let q = wave.projected.shifted(r * cos(angle), 0.44 * r * sin(angle) - 1.5 * radius * u * (1 - u))
            water.pixels(FX.color(j.isMultiple(of: 3) ? 0x9CCFC6 : 0x266962).opacity(0.72 * (1 - u))) {
              Grid.detail.addCell(&$0, at: q) }
          }
        }
        pass.sprites.masked(&queue, "abyss-river-limb-\(i)", foot, box: box, target: .fantasy(.cthulhu),
          model: model, scale: scale, nearby: false, opacity: presence, casts: false)
      }
      for (index, rock) in cthulhu.monoliths.enumerated() { let box = WorldBox(rock.footprint, z: Eldritch.abyssBaseZ, height: rock.height)
        guard visible.intersects(box.projectedBounds) else { continue }
        pass.sprites.masked(&queue, "abyss-monolith-\(index)", .init(rock.center, Eldritch.abyssBaseZ), box: box, target: .abyssMonolith,
          model: .init(rock.stackKey, CityAbyssBasalt.shapes[rock.variant].stack), scale: CityAbyssBasalt.scale, nearby: false, opacity: presence, casts: false) }
      if visible.intersects(at.footprint(Units.world(75) * Eldritch.cthulhuScale, Eldritch.cthulhuHeight).projectedBounds) {
        let body = Eldritch.cthulhuModel(beat, stirring: stirring), box = body.worldBox(at: site, z: z)
        if visible.intersects(box.projectedBounds) {
          pass.sprites.masked(&queue, "fantasy-cthulhu", at, box: box, target: .fantasy(.cthulhu),
            model: .init(Eldritch.cthulhuKey(beat, stirring: stirring)) { body.stack }, angle: body.angle, scale: body.scale, nearby: false, opacity: presence, casts: false) } }
      if let edge = cthulhu.edge {
        if visible.intersects(WorldBox(x: edge.x - 61, y: edge.y - 25, w: 122, d: 100, z0: -20, z1: 1).projectedBounds) {
          ground.append { let ground = $0.shaded(presence)
          abyssVeil(ground, at: Iso.project(edge.x, edge.y + 23, -8), span: 60, reach: 51, ink: .shelf, opacity: 0.99)
          abyssVeil(ground, at: Iso.project(edge.x, edge.y + 5, -3), span: 48, reach: 28, ink: .deep, opacity: 0.96)
          abyssVeil(ground, at: Iso.project(edge.x, edge.y - 6, 0), span: 35, reach: 16, ink: .tide, opacity: 0.75) } }
        let basalt = CityAbyssBasalt.rimShapes
        for i in -6...6 { let p = xy(edge.x + CGFloat(i) * 4.6, edge.y + CGFloat((i + 6) % 3) * 0.24)
          let rock = basalt[(i + 8) % basalt.count], at = Anchor3D(p, CityAbyssBasalt.rimZ), box = rock.model.worldBox(at: p, z: at.z)
          guard visible.intersects(box.projectedBounds) else { continue }
          pass.sprites.put(&queue, .init("abyss-cliff-\(i)", at, box: box), .init(rock.key, rock.stack),
            scale: rock.model.scale, nearby: false, opacity: presence * (abs(i) == 6 ? 0.34 : abs(i) == 5 ? 0.72 : 1), casts: false) }
        let seam = Anchor3D(edge.x, edge.y + 9, -6), mist = seam.footprint(44, 8)
        if visible.intersects(mist.projectedBounds) { queue.enqueue(.init("abyss-rim-mist", seam, box: mist)) { ctx in
            abyssVeil(ctx, at: seam.projected, span: 46, reach: 15, ink: .seam, opacity: 0.85 * presence)
            VolumetricPlume(clock, pass.field.mood.wind).mist(ctx.shaded(presence), seam.xyz) } }
        for (i, lane) in Eldritch.rimTentacleLanes.enumerated() {
          let root = Eldritch.rimTentacleRoot(on: edge, lane: lane), foot = Anchor3D(root, Eldritch.abyssBaseZ)
          guard visible.intersects(foot.footprint(18, 12).projectedBounds) else { continue }
          let v = i % 3, b = (beat + i) & 3, limb = Eldritch.rimTentacleModel(variant: v, beat: b), box = limb.worldBox(at: root, z: foot.z)
          guard visible.intersects(box.projectedBounds) else { continue }
          let grip = Eldritch.rimTentacleGrip(at: root, variant: v, beat: b)
          ground.append { abyssVeil($0.shaded(presence), at: grip.cityProjection, span: 1.8, reach: 2.8, ink: .grip, opacity: 0.68) }
          pass.sprites.masked(&queue, "fantasy-tentacle-\(i)", foot, box: box, target: .fantasy(.cthulhu),
            model: .init(Eldritch.cthulhuTentacleKey(variant: v, beat: b)) { limb.stack }, angle: limb.angle, scale: limb.scale, nearby: false, opacity: presence, casts: false)
        } } }
    guard let king = f.yellowKing, king.rise > 0 else { return }
    let center = king.court.center, floor = king.floor, clock = king.clock, throne = king.court.throne
    guard visible.intersects(king.footprint.cityBox(floor, king.z + Eldritch.yellowKingHeight).projectedBounds) else { return }
    let beat = king.theaterPhase, theater = Eldritch.theaterModel(beat), stage = Anchor3D(center, floor)
    let stageBox = theater.worldBox(at: center, z: floor), model = Model(Eldritch.theaterKey(beat)) { theater.stack }
    let pose = king.pose, body = pose.foot, sculpt = Eldritch.yellowKingModel(pose.phase), kingBox = sculpt.worldBox(at: throne, z: king.z)
    let shear = sitePoses[king.plotID].map { tiltShear($0, $0.plane.center) } ?? .identity
    pass.sprites.put(&queue, .init("carcosa-theater", stage, box: stageBox), model, angle: theater.angle, scale: theater.scale,
      opacity: king.rise, casts: false, before: { $0.concatenate(shear) }, after: { ctx in
        // The king and the flames are upright and already world-positioned.
        ctx.concatenate(shear.inverted())
        let entity = Entity("fantasy-yellow-king", body, box: kingBox, target: .fantasy(.yellowKing), radius: 8)
        let stamp = Stamp(Eldritch.yellowKingKey(beat: Int(clock * 1.7)), body.projected, sculpt.angle, sculpt.scale, pass.field)
        stamp.paint(in: ctx, z: king.z, center: nil, lights: [], nearby: true, pick: stamp.pick(pass.sink, entity)) { sculpt.stack }
        let regalia = CitySkyOmens.phi(log1p(king.rise * king.intensity * 5))
        let crown = Iso.project(throne.x, throne.y, king.z + Eldritch.yellowKingHeight * 0.78)
        ctx.pixels(FX.color(0xFFE388).opacity(regalia)) { path in
          path.spark(crown, 11 + 12 * regalia)
          for i in 0..<4 { let t = Double(i + 1), drift = 2 + 5 * regalia
            let end = xy(crown.x + t * drift, crown.y + t * (4 + Motion.wave(clock, hz: 0.3, phase: t)))
            Grid.detail.addLine(&path, from: crown, to: end, cells: 2) } }
        for side in [-1, 1] { let p = king.court.point(Eldritch.brazierX, side * Eldritch.brazierY)
          let brazier = Anchor3D(p, king.floor(at: p) + Units.world(13) * Eldritch.theaterScale)
          VolumetricPlume(clock + Double(side), pass.field.mood.wind).fire(ctx, brazier, size: 0.54, strength: king.intensity) } }) }
  private static let spores: [UInt32] = [0, 0x263D2A, 0x3B5A31, 0x526B36, 0x778A42, 0x94A954, 0xB5C96D, 0xC7D987, 0xE1E9AB]
  private static func contagion(_ ctx: CanvasInk, _ at: Anchor3D, _ t: Double, burst: Double? = nil) {
    let gain = burst.map { min(1, (1 - $0) * 2) } ?? 0.35
    guard gain > 0.02 else { return }
    let bank = at.xyz, seed = at.x * 0.22 - at.y * 0.16
    var cloud = VolumetricPlume.Field(), faint = Path(), bright = Path()
    for i in 0..<(burst == nil ? 4 : 18) {
      let k = Double(i), u = burst ?? Motion.cycle(t * (0.36 + 0.04 * Double(i % 3)) + k * 0.618, period: 1)
      let a = k * 2.39996 + seed, curl = a + 4 * u, breath = sin(.pi * u), r = (0.12 + u * (burst == nil ? 0.39 : 1.78)) * (0.7 + 0.3 * cos(a))
      let p = bank + SIMD3(r * cos(a) + u * u * 0.34, r * sin(a) + u * 0.19 * cos(curl), 0.08 + u * (0.94 + 0.24 * sin(a)))
      cloud.add(p, (0.28 + u * 0.39) * (0.78 + 0.22 * sin(curl)), 2 + (burst == nil ? 5.8 * breath : 6.6 - 4 * u))
      if u > 0.14 && u < 0.91, i % 3 != 1 {
        let q = p + SIMD3(0.19 * sin(curl), 0.12 * cos(curl), 0.16 + u * 0.48), point = Iso.project(q.x, q.y, q.z)
        if i.isMultiple(of: 4) { bright.spark(point, 2 + 2 * breath) } else { faint.spark(point, 1 + 1.6 * breath) } } }
    if let burst { cloud.add(bank + .init(0, 0, 0.28), 0.73 * (1 - burst), 7.5 - 4 * burst) }
    cloud.draw(ctx, spores, 0.32, gain, diffuse: true)
    ctx.paint(faint, FX.color(0x9ABC58).opacity(gain * 0.48)); ctx.paint(bright, FX.color(0xDCE89D).opacity(gain * 0.78)) }
  nonisolated static func wreckPose(_ crash: Crash, in snapshot: WorldSnapshot) -> (point: CGPoint, heading: CGVector) {
    if crash.tow >= 0, let crew = snapshot.crews.first(where: { $0.slot == Int(crash.tow) }) {
      let h = crew.lane.tangent(crew.prevS + (crew.s - crew.prevS) * snapshot.alpha)
      return (crew.position(snapshot.alpha).cityShift(h, -1.3), h) }
    return (crash.point ?? snapshot.field.center(crash.cell), .init(dx: 1, dy: 0.57)) }
  private func enqueueIncidents(_ pass: Pass, into queue: inout DrawQueue) {
    enqueueCompound(pass, into: &queue)
    enqueueAirCrews(pass, into: &queue)
    let snapshot = pass.field.directives.world, field = snapshot.field
    if !pass.frame.directives.shroud {
      volley(pass, into: &queue); enqueueParcels(pass, snapshot, into: &queue) }
    if !pass.frame.directives.shroud, pass.frame.kaiju.strike != nil {
      for crew in snapshot.crews where crew.deployed && crew.air == nil {
        let roof = Anchor3D(crew.position(1), 1.25)
        guard let target = crew.thermal, CGPoint(x: roof.x, y: roof.y).cityDistance(CGPoint(x: target.x, y: target.y)) <= 24 else { continue }
        enqueueSearchlight("spot.\(crew.id)", roof: roof, angle: .zero, target: target.projected, targetZ: target.z,
                           opacity: 1, pass, &queue) } }
    for (i, base) in field.barrierBases {
        let p = field.center(i), at = Anchor3D(p, base), mask = field.barrierMask(i), r = field.perimeterRects[Int(field.barrierOwner[i] ?? 0)]
        for axis in 0..<2 { guard let (lo, hi) = field.barrierStrip(mask, axis: axis) else { continue }
          let box = field.barrierBox(i, lo: lo, hi: hi, axis: axis)
          guard pass.visible.intersects(box.projectedBounds) else { continue }
          let model = Model.wall(field, i, box, axis: axis, lo: lo, hi: hi, checkpoint: !r.contains(p))
          pass.sprites.put(&queue, .init("cordon.\(i).\(axis)", at, box: box), model, nearby: false, casts: at.z == 0) }
        guard field.barrierTower(i) else { continue }
        let box = field.barrierPoleBox(i), bounds = box.projectedBounds.padded(42, 42)
        guard pass.visible.intersects(bounds) else { continue }
        let h = Units.texels(box.maxZ - box.minZ), w = Units.texels(box.maxX - box.minX)
        let model = Model("cordon.pole") { Self.cordonPole(height: h, width: w) }
        pass.sprites.put(&queue, .init("cordon.\(i).pole", at, box: box, bounds: bounds), model, nearby: false, casts: at.z == 0)
        let gain = 0.82 * pass.sample.night
        guard gain > 0.01 else { continue }
        let apex = Anchor3D(p, box.maxZ), tip = Anchor3D(p.cityShift(p.cityUnit(to: r.cityCenter), 7), at.z + 0.14)
        let width = CGVector(dx: (apex.projected.y - tip.projected.y) * 0.12, dy: (tip.projected.x - apex.projected.x) * 0.12)
        enqueueVolume("cordon.\(i).light", apex, tip, 2, visible: pass.visible, into: &queue) { ctx, _, _, u, v in
          var ink = ctx.brightened.shaded(gain)
          Grid.effect.fillShaft(&ink, from: apex.projected, to: tip.projected, near: .zero, far: width,
                                color: FX.color(Frame.floodlightColor), bands: [0.36, 0.25, 0.16, 0.065], slice: u...v) } }
    let bodies = pass.bodies
    for (i, crash) in snapshot.wrecks {
      let (hitch, heading) = Self.wreckPose(crash, in: snapshot), hauling = crash.tow >= 0
      let nose = CityVehicle.roadStyle(forHash: cityStableByteHash(crash.id)).lengthTexels / 2
      let p = hauling ? hitch.cityShift(heading, -Units.world(nose) * Units.Vehicle.scale) : hitch
      let car = CityVehicle(id: crash.id, x: p.x, y: p.y, kind: .ambient(direction: heading, forward: true, brightness: 0))
      let box = CityVoxelVehicles.depthBox(for: car), at = Anchor3D(p, car.surfaceZ)
      guard let entity = bodies.clipped("wreck.\(i)", at, box: box, coverage: box.projectedBounds.padded(10, 30)) else { continue }
      let paint = CityVoxelVehicles.appearance(for: car), wreck = Model("wreck.\(paint.cacheKey).\(hauling)") { Self.wreck(of: paint.build(), hauling: hauling, nose: nose) }
      pass.sprites.put(&queue, entity, wreck, angle: car.voxelHeading.angle, scale: Units.Vehicle.scale)
      if !hauling { enqueueSmoke(queue: &queue, id: crash.id, x: p.x + 0.5, y: p.y + 0.2, z: at.z + 0.36, period: 1.8, phase: pass.time, sample: pass.sample) } } }
}
private extension CityRenderer {
  // Compose both landing surfaces in ground texels. Low relief keeps the
  // landing gear in contact and the painted H foreshortens with the pad.
  private static func landingPad(radius: CGFloat, rescue: Bool) -> Model {
    let r = Units.texels(radius)
    return Model("landing.\(r).\(rescue)") {
      let band = Units.texels(0.11), inset = band * 2
      var pad = Stack(silhouetteInk: false)
      let rim: UInt32 = radius < CityPathGraph.Depot.padWidth / 2 ? 0xF3D36B : 0xF2C94C
      for y in -r..<r {
        func reach(_ radius: Int) -> Int { Int(sqrt(max(0, Double(radius * radius) - pow(Double(y) + 0.5, 2))).rounded()) }
        let half = reach(r), line = reach(r - inset), inner = reach(r - inset - band)
        pad.box(-half, y, 0, half * 2, 1, 2, 0x303A46, material: .metal)
        pad.box(-half, y, 2, half * 2, 1, 1, y % 12 == 0 ? 0x485360 : 0x565F69, material: .stone)
        if line > inner {
          pad.box(-line, y, 3, line - inner, 1, 1, rim)
          pad.box(inner, y, 3, line - inner, 1, 1, rim) }
      }
      let h = r / 2, w = r / 3, stroke = max(band, r / 7), paint: UInt32 = rescue ? 0xFF5854 : 0xFFF4D8
      for x in [-w, w - stroke] { pad.box(x, -h, 3, stroke, h * 2, 1, paint) }
      pad.box(-w, -stroke / 2, 3, 2 * w, stroke, 1, paint)
      for x in [-1, 1] { for y in [-1, 1] {
        pad.box(x * (r - band) * 7 / 10 - band, y * (r - band) * 7 / 10 - band, 3, 2 * band, 2 * band, 2, rim, material: .glass, emission: 165) } }
      return pad
    }
  }
  // Every landing surface is recessed into the pavement. Paint it in the
  // ground pass, before even the nearest aircraft, traffic and contact shadows.
  private func drawLandingPads(_ ink: CanvasInk, _ pass: Pass) {
    let world = pass.field.directives.world, apron = staticPaths.airfield
    if pass.visible.intersects(apron.bounds) {
      ink.paint(apron.foot, FX.color(0x47545E))
      ink.paint(apron.curb, FX.color(0xCFD0BF))
      ink.paint(apron.concrete, FX.color(0x979FA1))
      ink.paint(apron.joint, FX.color(0x666F76).opacity(0.55))
      ink.paint(apron.lane, FX.color(0x7C868E))
      ink.paint(apron.guides, FX.color(0xF4CB5D))
    }
    for crew in world.crews where crew.role != .ufo {
      guard let home = crew.air?.home else { continue }
      let width = crew.role == .shuttle ? CityPathGraph.Depot.shuttlePadWidth : CityPathGraph.Depot.padWidth
      let at = Anchor3D(home, -Units.world(3))
      guard pass.visible.intersects(at.footprint(width / 2, Units.world(5)).projectedBounds) else { continue }
      let pad = Self.landingPad(radius: width / 2, rescue: crew.role == .fire)
      let snow = world.field.surfaceSnow(at: home, grade: atmosphere.grade)
      decal(ink, pad.key, at.projected, z: at.z, snow: UInt8((15 * snow).rounded()), build: pad.build)
    }
  }
  private func enqueueCompound(_ pass: Pass, into queue: inout DrawQueue) {
    let world = pass.field.directives.world
    guard let site = world.field.routes, let first = site.berths.first else { return }
    let canopy = site.canopy, bounds = canopy.box.footprint
    if pass.visible.intersects(bounds.union(site.depot).cityInset(-1).cityBox(0, canopy.box.maxZ).projectedBounds) {
      let at = Anchor3D(bounds.cityCenter, canopy.box.minZ), horizontal = abs(first.heading.dx) > abs(first.heading.dy)
      let w = Units.texels(bounds.width), d = Units.texels(bounds.height), depth = Units.texels(canopy.box.maxZ - at.z)
      queue.enqueue(.init("compound.canopy", at, box: canopy.box)) { ctx in
        var roof = ctx
        roof.clip(to: canopy.top, style: .init(antialiased: false))
        drawVoxel(context: &roof, key: "compound.awning.\(w).\(d).\(depth).\(horizontal)", at: at.projected, surfaceZ: at.z) { Self.compoundAwning(w, d, depth: depth, horizontal: horizontal) }
        var fascia = ctx
        fascia.clip(to: canopy.top, style: .init(antialiased: false), options: .inverse)
        fascia.paint(canopy.underside, FX.color(0x333B47)) }
      // Anchor uprights to the actual roof edges, not the truck centres:
      // the cantilever retracts at the edge of the hospital's sight line.
      let height = Units.texels(canopy.box.minZ) + 3
      for i in site.berths.indices {
        let c = world.crews[i], hex: UInt32 = c.role == .fire ? 0xEE4852 : c.role == .military ? 0x9BB16E : 0xFFD36B
        let edge = site.canopyPost(i)
        let post = Anchor3D(edge), box = post.footprint(0.15, Units.world(height))
        queue.enqueue(.init("compound.post.\(i)", post, box: box)) { ctx in
          let top = Iso.project(edge.x, edge.y, box.maxZ)
          drawVoxel(context: &ctx, key: "compound.column.\(height)", at: post.projected, surfaceZ: 0) { Self.compoundColumn(height: height) }
          let pulse = 0.76 + 0.24 * Motion.wave(world.beat, hz: 0.4 + 1.6 * c.commit)
          ctx.pixels(FX.color(hex).opacity((0.35 + 0.65 * c.commit) * pulse)) { $0.spark(top, 8) }
        }
      }
    }
  }
  private func enqueueAirCrews(_ pass: Pass, into queue: inout DrawQueue) {
    let w = pass.field.directives.world, beat = reduceMotion ? 0 : w.beat
    for c in w.crews where c.role != .ufo { guard let air = c.air else { continue }
      let p = c.position(w.alpha), at = Anchor3D(p, c.height(w.alpha)), h = air.bearing, yaw = bearing(atan2(h.dy, h.dx))
      if c.role == .shuttle { enqueueShuttle(c, air, at, yaw, pass, into: &queue); continue }
      let rotor = c.phase == .idle ? Curve.ss(0.15, 0.55, c.commit) : 1
      let recoil = CGFloat(CitySkyOmens.phi(air.barrelHeat)) * 0.11 * sin(beat * 86)
      let pose = CityVoxelHelicopter(fire: c.role == .fire, beat: beat * rotor, still: reduceMotion, hover: c.deployed), id = c.id
      enqueueAirShadow(id, at, h, pass, into: &queue)
      if !pose.fire, c.deployed {
        let ord = w.field.ordinal[c.plot] ?? 0
        let zombie = w.motion.bodies.first { $0.plot == ord && $0.kind == .zombie && $0.hp > 0 && $0.surface != .water }
        let lens = pose.socket(13, 0, 4, at: at, angle: yaw)
        if let tip = [air.gunAim, c.thermal, zombie.map({ Anchor3D($0.position(w.alpha) + SIMD3(0, 0, 0.55)) })].lazy.compactMap({ $0 }).first(where: {
             CrewFlight.spotReaches(from: SIMD3(Float(lens.x), Float(lens.y), Float(lens.z)), to: SIMD3(Float($0.x), Float($0.y), Float($0.z))) }) {
          DrawQueue.spotAudit?(hypot(hypot(tip.x - lens.x, tip.y - lens.y), tip.z - lens.z))
          let start = lens.projected, end = tip.projected
          let cone = CGVector(dx: start.y - end.y, dy: end.x - start.x), light = 0.35 + 0.65 * pass.sample.night
          let width = cone.cityScaled(9 / max(1, hypot(cone.dx, cone.dy)))
          enqueueVolume("\(id).cone", lens, tip, 2, visible: pass.visible, into: &queue) { ink, _, _, u, v in
            var glow = ink.shaded(light)
            Grid.effect.fillShaft(&glow, from: start, to: end, near: .zero, far: width,
                                  color: FX.color(0xFCFFD1), bands: [0.39, 0.32, 0.26, 0.16], slice: u...v)
            if v == 1 { Grid.wash(&glow, at: end, rx: 10, ry: 5, color: FX.color(0xFFFDB9).opacity(0.7)) } } }
        for b in w.motion.bodies where b.slot == c.slot && b.winching {
          let lower = Anchor3D(w.winchPoint(b, c, air))
          enqueueAirSpan("\(id).rope.\(b.member)", at, lower, 0.09, pass, into: &queue) { ink, a, b in
            ink.pixels(FX.color(0x282B36).opacity(0.90)) { Grid.native.addLine(&$0, from: a, to: b, cells: 3) }
            ink.pixels(FX.color(0xE2C691).opacity(0.80)) { Grid.detail.addLine(&$0, from: a, to: b, dash: 2, gap: 1) } } } }
      enqueueAirHull(id, at, yaw, scale: CityVoxelHelicopter.scale, reach: (10, 7), recoil: recoil, pass, into: &queue) { Model(pose.key, pose.sculpt) }
    } }
  /// W41 §5.6: the Works shuttle — skiff voxel, landing pad decal at home, the sling line to its crate stack over a GPU
  /// doorway (winch lowered by `CrewFlight.lift`), and the taut tether cable on a re-lift.
  private func enqueueShuttle(_ c: Crew, _ air: CrewFlight, _ at: Anchor3D, _ yaw: Int, _ pass: Pass, into queue: inout DrawQueue) {
    let w = pass.field.directives.world, id = c.id
    if c.phase != .idle { enqueueAirShadow(id, at, air.bearing, pass, into: &queue) }
    if c.deployed, let foot = air.stations.first {
      let deck = w.surfaceZ(ordinal: w.field.ordinal[c.plot] ?? 0, at: foot), u = c.job == 1 && c.crates > 0 ? air.lift(w.beat) : 1
      let lower = Anchor3D(foot, deck + (at.z - deck) * u), tether = c.job == 3
      if c.job == 1 && c.crates > 0 || tether {
        enqueueAirSpan("\(id).sling", at, tether ? Anchor3D(foot, deck - 1) : lower, 0.09, pass, into: &queue) { ink, a, b in
          ink.pixels(FX.color(0x282B36).opacity(0.9)) { Grid.native.addLine(&$0, from: a, to: b, cells: tether ? 2 : 1) }
          if !tether { ink.pixels(FX.color(0xB98A52)) { $0.addRect(CGRect(x: b.x - 3, y: b.y - 4, width: 6, height: 5)) } } } } }
    enqueueAirHull(id, at, yaw, scale: CityVoxelSkiff.scale, reach: (8, 6), pass, into: &queue) {
      let pose = CityVoxelSkiff(beat: reduceMotion ? 0 : w.beat, still: reduceMotion, crates: c.job == 1 && !c.deployed ? Int(c.crates) : 0)
      return Model(pose.key, pose.sculpt) } }
  private func enqueueAirHull(_ id: String, _ at: Anchor3D, _ yaw: Int, scale: CGFloat, reach: (CGFloat, CGFloat), recoil: CGFloat = 0,
                              _ pass: Pass, into queue: inout DrawQueue, model: () -> Model) {
    let depth = pass.bodies
    guard depth.visible.intersects(at.footprint(reach.0, reach.1).projectedBounds) else { return }
    let model = model(), stack = CityStackLibrary.shared.model(model.key, build: model.build)
    let bounds = Iso.bounds(stack.silhouette(angle: yaw, scale: scale), at: at.projected)
    guard let entity = depth.clipped(id, at, .aerial, box: stack.worldBox(at: at.cityFoot, z: at.z, angle: yaw, scale: scale),
                                    coverage: bounds, bounds: bounds) else { return }
    pass.sprites.put(&queue, entity, model, at: at.above(recoil), angle: yaw, scale: scale, nearby: false, casts: false) }
  static func airPoint(_ a: Anchor3D, _ b: Anchor3D, _ u: CGFloat) -> Anchor3D {
    .init(a.x + (b.x - a.x) * u, a.y + (b.y - a.y) * u, a.z + (b.z - a.z) * u) }
  private func enqueueVolume(_ id: String, _ a: Anchor3D, _ b: Anchor3D, _ width: CGFloat, visible: CGRect,
                             layer: CityLiveLayer = .aerial, into queue: inout DrawQueue,
                             paint: @escaping (inout CanvasInk, CGPoint, CGPoint, CGFloat, CGFloat) -> Void) {
    let distance = hypot(hypot(b.x - a.x, b.y - a.y), b.z - a.z), n = max(1, Int(ceil(distance / 1.5)))
    for i in 0..<n {
      let u = CGFloat(i) / CGFloat(n), v = CGFloat(i + 1) / CGFloat(n)
      let p = Self.airPoint(a, b, u), q = Self.airPoint(a, b, v), mid = Self.airPoint(p, q, 0.5)
      let box = p.footprint(width, width).union(q.footprint(width, width)), bounds = box.projectedBounds.padded(2, 3)
      guard visible.intersects(bounds) else { continue }
      queue.enqueue(.init(n == 1 ? id : "\(id).\(i)", mid, layer, box: box, bounds: bounds)) { ctx in
        var ink = ctx
        if box.minZ < 0, staticPaths.canyon?.bay.contains(mid.cityFoot) == true { clipCanyonDepth(&ink) }
        paint(&ink, p.projected, q.projected, u, v) } }
  }
  private func enqueueAirSpan(_ id: String, _ a: Anchor3D, _ b: Anchor3D, _ width: CGFloat, _ pass: Pass, into queue: inout DrawQueue,
                              paint: @escaping (inout CanvasInk, CGPoint, CGPoint) -> Void) {
    enqueueVolume(id, a, b, width, visible: pass.visible, into: &queue) { ctx, p, q, _, _ in paint(&ctx, p, q) }
  }
  private func enqueueSearchlight(_ id: String, roof: Anchor3D, angle: Angle, target: CGPoint?, targetZ: CGFloat,
                                  opacity: Double, _ pass: Pass, _ queue: inout DrawQueue) {
    let geometry = Policy.searchlightGeometry(apex: roof.projected, angle: angle, cameraScale: pass.camera.scale, target: target)
    let xy = Iso.unproject(geometry.tip.shifted(0, targetZ * Iso.fz)), tip = Anchor3D(xy.x, xy.y, targetZ)
    let width = geometry.halfWidth, worldWidth = hypot(width.dx, width.dy) / Iso.fy
    enqueueVolume(id, roof, tip, worldWidth, visible: pass.visible, into: &queue) { ctx, _, _, u, v in
      var ink = ctx.shaded(opacity * (0.35 + 0.65 * pass.sample.night))
      Grid.effect.fillShaft(&ink, from: roof.projected, to: tip.projected, near: .zero, far: width,
                            color: tint(0.31, 0.89, 0.76), bands: [0.31, 0.22, 0.13, 0.05], slice: u...v)
    }
  }
  private func enqueueAirShadow(_ id: String, _ at: Anchor3D, _ h: CGVector, _ pass: Pass, into queue: inout DrawQueue) {
    let light = pass.lighting, canyon = staticPaths.canyon, p = at.cityFoot
    let snapshot = pass.frame.directives.world
    let support = snapshot.motion.support(.init(Float(at.x), Float(at.y), Float(at.z)), snapshot.field)
    let floor = Anchor3D(p, snapshot.field.island(at: p).map { o in
      snapshot.surfaceZ(ordinal: UInt16(o), at: p) + max(0, CGFloat(support.z) - snapshot.field.plotZ[o]) * (support.surface == .roof ? 1 : 0)
    } ?? CGFloat(support.z))
    let mask: Path? = support.box == -2 ? staticPaths.bridgeTop
      : canyon?.bay.contains(p) == true ? canyon?.depthClip
      : floor.z == Water.surfaceZ ? CityShoreline.wetSurface : nil
    let gap = max(0, at.z - floor.z), alpha = (light.shadowOpacity + light.contactOpacity / (1 + gap)) / (1 + gap * 0.028)
    guard floor.z.isFinite, alpha > 0.02 else { return }
    let r = 1.8 + 0.045 * gap, box = floor.footprint(r + 0.8, 0), bounds = box.projectedBounds
    guard pass.visible.intersects(bounds) else { return }
    queue.enqueue(.init("\(id).shadow", floor, box: box, bounds: bounds)) { ctx in
      var ink = ctx
      if let mask { ink.clip(to: mask, style: FillStyle(eoFill: floor.z == Water.surfaceZ)) }
      let color = Self.shadowInk.opacity(alpha), tail = Iso.project(floor.cityFoot.cityShift(h, -0.88), floor.z)
      Grid.wash(&ink, at: tail, rx: r * Iso.s * 0.78, ry: r * Iso.fy * 0.64, color: color.opacity(0.58))
      Grid.wash(&ink, at: floor.projected, rx: r * Iso.s, ry: r * Iso.fy * 0.78, color: color) } } }
// Flight culling, picking and sunlight share bounds in coarse sculpt texels.
enum CityDragonScene {
  private static let sculptPitch = CGFloat(Fantasy.skySculptDensity) * Fantasy.dragonScale * FX.texel
  static func bounds(at anchor: CGPoint, angle: Int, rise: CGVector = CGVector(dx: 0, dy: -1)) -> CGRect {
    let axisX = Stack.screenDirection(local: CGVector(dx: 1, dy: 0), angleStep: angle)
    let axisY = Stack.screenDirection(local: CGVector(dx: 0, dy: 1), angleStep: angle), midX = anchor.x - 9 * axisX.dx * sculptPitch + 19.5 * rise.dx * sculptPitch
    let midY = anchor.y - 9 * axisX.dy * sculptPitch + 19.5 * rise.dy * sculptPitch, rx = (43 * abs(axisX.dx) + 36 * abs(axisY.dx) + 19.5 * abs(rise.dx)) * sculptPitch + 3
    let ry = (43 * abs(axisX.dy) + 36 * abs(axisY.dy) + 19.5 * abs(rise.dy)) * sculptPitch + 3
    return region(midX - rx, midY - ry, 2 * rx, 2 * ry) }
  // Translate the cached cast by altitude along the same bucketed ray.
  static func shadowProjection(_ dragon: CityFantasyFrame.Dragon, lighting: CityLighting.Sample) -> (anchor: CGPoint, rise: CGVector) {
    let geometry = lighting.geometryKey, dx = CGFloat(geometry.shadowXQuarterUnits) / 40, dy = CGFloat(geometry.shadowYQuarterUnits) / 40
    return (Iso.project(dragon.x + dx * dragon.z, dragon.y + dy * dragon.z), CGVector(dx: dx - dy, dy: (dx + dy) * Iso.fy / Iso.s)) }
  static func drawSunbeams(context: inout CityInk, at anchor: CGPoint, lighting: CityLighting.Sample, daylight: Double) {
    let opacity = daylight * (0.11 + (1 - lighting.altitude) * 0.20)
    guard opacity > 0.025 else { return }
    let towardShade = CGFloat(-lighting.screenSide), down: CGFloat = 0.8, length = hypot(towardShade, down)
    let dx = towardShade / length, dy = down / length, gold = FX.color(0xFFDA94), bands = [0.18, 0.48, 0.78, 1, 0.68, 0.35, 0.13].map { $0 * opacity }
    var beams = context.brightened
    for (lane, reach, width) in [(-33.0, 68.0, 7.0), (-12.0, 54.0, 4.0), (25.0, 62.0, 9.0)] as [(CGFloat, CGFloat, CGFloat)] {
      let cx = anchor.x - dy * lane, cy = anchor.y + dx * lane, start = xy(cx - dx * reach, cy - dy * reach), end = xy(cx + dx * reach, cy + dy * reach), edge = CGVector(dx: -dy * width, dy: dx * width)
      Grid.effect.fillShaft(&beams, from: start, to: end, near: CGVector(dx: edge.dx * 0.38, dy: edge.dy * 0.38), far: edge, color: gold, bands: bands) } }
  static func drawMotes(context: inout CityInk, motes: [CityWildlife.Mote]) {
    FX.scatter(&context, motes.count, (0xF7BC62, 0.56), (0xFFE5A2, 0.87)) { ink, i in
      let mote = motes[i], point = Iso.project(mote.x, mote.y, mote.z)
      if mote.bright { ink.middle.spark(point, 5) } else { ink.base.spark(point, 3) }
    }
  }
}
private extension CityFantasyFX {
  static func drawInsects(context: inout CityInk, wildlife: CityWildlife) {
    if !wildlife.butterflies.isEmpty {
      let b = texel, fade = wildlife.butterflyLight
      scatter(&context, wildlife.butterflies.count, (0xFFBF5C, fade), (0x86DDEC, fade), (0x532F36, fade)) { butterflies, i in
        let insect = wildlife.butterflies[i], p = Iso.project(insect.x, insect.y, insect.z), width = insect.spread * b
        butterflies.dot(p.shifted(-width, -b), 4, middle: !i.isMultiple(of: 2))
        butterflies.dot(p.shifted(width, -b), 4, middle: !i.isMultiple(of: 2))
        butterflies.top.spark(p, 2)
      }
    }
    if !wildlife.fireflies.isEmpty {
      let fade = wildlife.fireflyLight
      scatter(&context, wildlife.fireflies.count, (0xDDE982, 0.22 * fade), (0xCFEA80, 0.58 * fade), (0xF6FFA2, fade)) { flies, i in
        let insect = wildlife.fireflies[i], p = Iso.project(insect.x, insect.y, insect.z)
        guard insect.spread > 0 else { return flies.middle.spark(p, 3) }
        flies.base.spark(p, 7)
        flies.top.spark(p, 4)
      }
    }
  }
}
extension CityRenderer {
  // A fixed ground lattice keeps the undersea shadow grain attached to the
  // tide, not to the screen. Four interleaved ranks break up each density step.
  private enum AbyssInk: UInt32, CaseIterable {
    case shelf = 0x132832, deep = 0x0A191D, tide = 0x143737, seam = 0x10262D, grip = 0x0C2427
    // This is a texture, not 13k independently transformed polygons. Bake
    // once at the lattice pitch, sharing the alpha ranks between pigments.
    static let stamps: [Self: CGImage] = {
      let n = 64, size = 2 * n
      var grain = [Int](repeating: 0, count: size * size)
      for y in -n..<n { for x in -n..<n {
        let radius = hypot(CGFloat(x) + 0.5, CGFloat(y) + 0.5) / CGFloat(n)
        guard radius < 1 else { continue }
        let bayer = ((x ^ y) & 1) * 2 + (y & 1)
        let rank = Int((1 - Curve.ss(0.1, 1, radius)) * 12 + (CGFloat(bayer) + 0.5) / 4)
        grain[(y + n) * size + x + n] = (rank * 255 + 6) / 12
      } }
      return Dictionary(uniqueKeysWithValues: allCases.map { ink in
        let pixels = UnsafeMutablePointer<UInt32>.allocate(capacity: grain.count)
        for (i, alpha) in grain.enumerated() {
          let a = UInt32(alpha)
          func channel(_ shift: Int) -> UInt32 { (((ink.rawValue >> shift) & 255) * a + 127) / 255 }
          pixels[i] = channel(0) | (channel(8) << 8) | (channel(16) << 16) | (a << 24)
        }
        return (ink, CityRGBABitmap.image(owning: pixels, width: size, height: size, space: CityRGBABitmap.sRGB))
      })
    }()
  }
  private func abyssVeil(_ context: CanvasInk, at p: CGPoint, span: CGFloat, reach: CGFloat, ink: AbyssInk, opacity: Double) {
    guard opacity > 0, let stamp = AbyssInk.stamps[ink] else { return }
    var layer = context.shaded(opacity)
    layer.concatenate(.init(a: Iso.s * span, b: Iso.fy * span, c: -Iso.s * reach, d: Iso.fy * reach, tx: p.x, ty: p.y))
    layer.draw(stamp, in: region(-1, -1, 2, 2))
  }
}
// MARK: - Roof events
extension CityRenderer {
  nonisolated static func coolingStack() -> CityVoxelStack { var stack = Stack()
    stack.box(-21, -16, -6, 42, 32, 7, 0x353443, material: .metal)
    stack.box(-18, -13, 1, 36, 26, 20, 0x423942, material: .metal)
    for z in stride(from: 3, through: 15, by: 4) { for x in [-15, 1] { stack.box(x, 13, z, 14, 2, 2, 0xFF892E, material: .metal, emission: 245) }
      stack.box(18, -10, z, 2, 20, 2, 0xFFB14D, material: .metal, emission: 242) }
    stack.box(-20, -15, 20, 40, 30, 3, 0x877677, material: .metal)
    stack.box(-16, -11, 23, 32, 22, 1, 0x302838, material: .metal)
    for x in stride(from: -14, through: 14, by: 5) { stack.box(x, -11, 24, 2, 22, 1, 0xAD8C73, material: .metal) }
    return stack }
  private func drawRoofEvent(_ context: CityInk, at anchor: Anchor3D, failure: CityBlockPower.Failure?) {
    let point = anchor.projected
    if let failure { return decal(context.shaded(failure.strength), "roof.service.\(failure.arc)", point, z: anchor.z) { CityVoxelRuins.serviceBeacon(arc: failure.arc) } }
    decal(context, "roof.cooler", point, z: anchor.z, build: Self.coolingStack) }
  private func surfaceZ(_ plot: CityPlot) -> CGFloat { plot.isCivic ? sitePose(for: plot).deckZ : Units.plotSlabHeight }
  private func arrivals(_ pass: Pass, _ queue: inout DrawQueue) { let frame = pass.frame
    guard !frame.arrivalsByPlot.isEmpty else { return }
    for plot in scape.plots where !plot.isCivic { let id = plot.id
      guard let t = pass.phase(since: frame.arrivalsByPlot[id], duration: Simulation.arrivalDuration, still: 0.35) else { continue }
      let x = plot.x + plot.w * 0.5, y = plot.y + plot.d, z = Units.plotSlabHeight, box = WorldBox(x: plot.x, y: y, w: plot.w, d: 0.8, z1: 1.6)
      queue.enqueue(.init("arrival-\(id)", .init(x, y, z), box: box)) { [wet = frame.policy.wet] ctx in
        for i in 0..<3 where !wet { Weather.drawArrivalDust(context: &ctx, at: Iso.project(plot.x + plot.w * ((CGFloat(i) + 0.5) / 3), y + 0.3, z), progress: t) }
        Weather.drawEntranceFlare(context: &ctx, at: Iso.project(x, y + 0.2, z), progress: t) } } }
  // MARK: Cluster mood
  // Match the baked terrain wash on live podiums and decals.
  func plotSnow(_ id: String) -> UInt8 {
    guard let field = worldSnapshot?.field, let i = field.ordinal[id] else { return 0 }
    return field.plotSnow[Int(i)] }
  private func drawMoodGround(_ context: inout CanvasInk, _ pass: Pass) { let a = pass.frame.atmosphere, time = pass.time, sample = pass.sample
    let field = pass.frame.directives.world.field
    for (i, plot) in scape.plots.enumerated() where field.meltSteam.indices.contains(i + 1) {
      let strength = Double(Curve.phi(field.meltSteam[i + 1] / 0.18)), p = plot.footprint.cityCenter
      if strength > 0.01, pass.visible.padded(32, 40).contains(p.cityProjection) {
        VolumetricPlume(time + Double(i), pass.field.mood.wind).vapor(context, Anchor3D(p, Units.plotSlabHeight),
          rise: 0.35 + log1p(Double(field.meltSteam[i + 1])), strength: strength, heat: .cool) }
    }
    let intensity = CityAtmosphere.phi(3 * a.liquid + 2 * a.wetness)
    guard intensity > 0 else { return }
    let index = roadCondition?.puddleIndex ?? staticPaths.puddleIndex, visible = index.indices(intersecting: pass.visible)
    guard !visible.isEmpty else { return }
    let anchors = roadCondition?.puddles ?? staticPaths.puddleAnchors
    let road = visible.map { anchors[$0] }.filter { p in
      guard let i = field.index(p.center) else { return true }
      return field.ice(i, air: Float(a.tempC)) < 0.35 }
    var pavement = context.clipped(roadCondition?.asphalt ?? staticPaths.asphalt)
    Weather.drawPuddles(roadCondition?.puddleInk ?? staticPaths.puddleInk, visible: visible, in: &pavement, sample: sample, intensity: intensity)
    Weather.drawPuddleRipples(Weather.puddleRipples(time: time, anchors: road, intensity: CityAtmosphere.phi(3 * a.liquid)), in: &pavement, sample: sample)
    let puddles = roadCondition?.puddleInk ?? staticPaths.puddleInk
    for j in visible {
      guard let i = field.index(anchors[j].center) else { continue }
      let ice = Double(field.ice(i, air: Float(a.tempC)))
      // A frozen puddle remains translucent over the lane, not an opaque white road marking.
      if ice > 0 {
        let sheen = ice * (0.18 + 0.1 * Double((i &* 37) & 15) / 15)
        pavement.paint(puddles[j].surface, nightified(cityRGB(0xA6C1D4), sample: sample).opacity(sheen))
        pavement.paint(puddles[j].glints, nightified(cityRGB(0xD6E8F9), sample: sample).opacity(1.6 * sheen)) } } }

  func enqueueTelemetry(queue: inout CityLiveQueue, plan: CityRenderPlan, frame: CityFrameState, sample: CityPalette.Sample, date: Date, hitSink: CitySceneHitSink? = nil) {
    let data = frame.directives.telemetry, time = reduceMotion ? 0 : frame.beat, blinkClock = Motion.date(frame.beat)
    let lighting = voxelFrame?.lighting ?? CityLighting.sample(palette: sample, grade: frame.atmosphere.grade, sunPeak: frame.atmosphere.sunPeak)
    let sprites = Sprites(field: voxelFrame, lighting: lighting, sink: hitSink)
    let ledger = data.ledger, frontages = staticPaths.placement.telemetryFrontages, detail = voxelFrame?.detail.fittings ?? 1
    let reservedByJob = data.queueReservationPlotIDs
    if detail > 0 {
      for e in ledger.convoys { let boarding = e.wait(at: date) == .boarding
        if !boarding, e.size == .heavy, let block = scape.blocks.first(where: { $0.node.name == e.primaryHost }) {
          // The staging chain spans the entire host, not just the first device's curb.
          let rect = block.footprint, n = block.node.totalGPUCount, free = block.node.freeGPUCount
          let blink = CityVoxelVehicles.hazardIsOn(at: blinkClock, reduceMotion: reduceMotion, index: 0), y = rect.maxY - 0.32, count = max(n, 1)
          let spacing = rect.width / CGFloat(count), half = Units.world(Units.gateHalfSpan)
          let rail = Units.plotSlabHeight + Units.world(Units.tapeHeightTexels)
          var left = rect.minX + 0.4
          for i in 0...count {
            let x = rect.minX + spacing * (CGFloat(i) + 0.5)
            let right = i == count ? rect.maxX - 0.4 : x - half
            // The crossbar between posts is already part of the gate. Only draw
            // uncovered runs, on the same one-texel section and socket elevation.
            let stripe = Units.tapeStripeTexels
            enqueueVolume("convoy-chain-\(block.id)-\(i)", .init(left, y, rail), .init(right, y, rail), Units.world(1), visible: plan.visibleRect, layer: .world, into: &queue) { ctx, a, b, _, _ in
              ctx.pixels(Color(hex: SiteState.Pigment.queue.inks.paper).opacity(detail)) { Grid.native.addLine(&$0, from: a, to: b) }
              ctx.pixels(SiteState.Pigment.queue.color.opacity(detail)) { Grid.native.addLine(&$0, from: a, to: b, dash: stripe, gap: stripe) } }
            if i == count { break }
            left = x + half
            let at = Anchor3D(x, y, Units.plotSlabHeight), gate: SiteState.Gate = i >= free ? .blocked : .waiting
            let box = at.footprint(Units.gateRadius, Units.world(Units.gateHeight))
            guard plan.visibleRect.intersects(box.projectedBounds.cityInset(-6)) else { continue }
            sprites.put(&queue, .init("convoy-bay-\(block.id)-\(i)", at, box: box),
              .init("convoy.gate.\(gate.rawValue).\(blink)") { Props.reservationStanchions(gate, lit: blink) }, opacity: detail) } }
      }
    }
    for boat in ledger.moorings(canyon: staticPaths.canyon, time: time, identity: frame.identity, avoidance: frame.directives.hazards.current) {
        let at = boat.foot, box = boat.hull.cityBox(at.z, at.z + Units.Watercraft.rowboat.height), own = boat.own
        guard plan.visibleRect.intersects(box.projectedBounds.padded(8, 12)) else { continue }
        let model = Model(own ? "queue.supply.gold" : "queue.supply") { Self.supplyBoat(own: own) }
        sprites.masked(&queue, "supply-\(boat.entry.job.id)", at, box: box, target: .worksGate, model: model,
          scale: CityVoxelWatercraft.scale, nearby: false, casts: false, radius: 4, before: at.z < Water.surfaceZ - 1 ? clipCanyonDepth : nil) }
    for plot in plan.visiblePlots { guard let site = frontages[plot.id] else { continue }
      let id = plot.id, lead = ledger.stagingLeads[id], reservation = ledger.reservations[id], wait = lead?.wait(at: date)
      let boarding = wait == .boarding, freeing = (boarding || data[id]?.freeingSoonSeconds != nil) && ruinTier(for: plot)?.dark != true
      let fortified = frame.directives.sites[id]?.fortified == true
      let reserved = fortified || reservation != nil || (!boarding && reservedByJob.contains(id))
      let floating = plot.isCivic, plane = frame.sitePoses[id]?.plane
      let angle = CityVehicleHeading(direction: site.tangent).angle
      guard freeing || reserved || lead != nil else { continue }
      func prop(_ kind: CityTelemetryProp, _ name: String, _ site: CityWorldAnchor, radius: CGFloat, height: Int, angle: Int = 0,
                modelKey: String? = nil, after: CityLiveDraw? = nil,
                build: @escaping () -> CityVoxelStack) {
        let at = Anchor3D(site.x, site.y, plane?.height(site.cityFoot) ?? site.z), box = at.footprint(radius, Units.world(height)), bounds = box.projectedBounds
        guard plan.visibleRect.intersects(bounds.padded(10, 14)) else { return }

        sprites.masked(&queue, "telemetry-\(plot.id)-\(name)", at, box: box, target: .telemetryProp(kind, plotID: plot.id), model: .init("telemetry." + (modelKey ?? name), build), angle: angle, nearby: !floating, opacity: 1,
            receiver: plot.id, radius: 4, bounds: bounds, after: after) }
      let at = site.stanchions ?? site.staging
      if reserved {
        let lit = CityVoxelVehicles.hazardIsOn(at: blinkClock, reduceMotion: reduceMotion, index: 0)

        let gate: SiteState.Gate = reservation?.phase == .upcoming ? .reservationDue : reservation?.phase == .active ? .reserved : fortified ? .fortified : .reserved
        prop(.reservationStanchions, "reserved", at, radius: Units.gateRadius, height: Units.gateHeight, angle: angle, modelKey: "reserved-\(gate.rawValue)-\(lit)") {
          Props.reservationStanchions(gate, lit: lit) } } else if let wait {
        let gate = SiteState.Gate(wait), lit = CityVoxelVehicles.hazardIsOn(at: blinkClock, reduceMotion: reduceMotion, index: 1)
        prop(.releaseBeacon, "staging-\(gate.rawValue)-\(lit)", at, radius: Units.gateRadius, height: Units.gateHeight, angle: angle) {
          Props.reservationStanchions(gate, lit: lit) }
        let crowded = ledger.stagingDepth(id) >= 3
        if !floating, !freeing, crowded || wait == .locked || wait == .starved || wait == .moderate || wait == .held {
          let shelter = crowded || wait == .locked || wait == .starved, fire = wait == .starved && !frame.policy.wet
          var flame: CityLiveDraw?
          if fire { let socket = Stack.rotated(Props.campfireSocket, angle: angle), base = site.staging
            let density = Units.groundTexelsPerWorldUnit
            let p = Anchor3D(base.x + CGFloat(socket.x) / density, base.y + CGFloat(socket.y) / density, base.z + CGFloat(socket.z) / density)
            let plume = VolumetricPlume(reduceMotion ? 0 : time, frame.mood.wind)
            flame = { plume.fire($0, p, size: 0.39, strength: 1) } }
          prop(.releaseBeacon, "waiting-\(shelter)-\(wait == .held)-\(fire)", site.staging, radius: 1.1, height: 34, angle: angle, after: flame) {
            if !shelter { return wait == .moderate ? .sculpt(Props.bistroChairSeat()) { $0.add(Props.bistroChairBack(), at: .zero, reversed: false) } : Props.dispatchCrates() }
            return .sculpt(Props.campTent(index: 0)) { s in
              if fire { s.add(Props.campfireCoals(), at: SIMD3<Float>(Props.campfireSocket.x, Props.campfireSocket.y, 0), reversed: false) }
            } } } }
      if freeing { prop(.dispatchCrates, "dispatch-crates", site.staging, radius: 0.49, height: 34, build: Props.dispatchCrates) } }
    if !data.links.isEmpty { enqueueTelemetryLinks(queue: &queue, plan: plan, data: data, crew: frame.activeCrewByPlot,
                                                  time: time, light: .init(darkness: sample.night), hitSink: hitSink) } }

  private static let captureMap = ProcessInfo.processInfo.environment["CITY_CAPTURE_MAP"] != nil
  private func enqueueTelemetryLinks(queue: inout DrawQueue, plan: CityRenderPlan, data: Signal, crew: [String: Int], time: Double,
                                     light: CityWindowLight, hitSink: HitSink?) { guard let field = voxelFrame else { return }
    typealias Bridge = Buildings.Skybridge
    var docks: [String: [Bridge.Dock]] = [:], blocks: [WorldBox] = []
    func host(_ id: String) -> String? { scape.plots.first { $0.id == id }?.node.name }
    for link in data.links { for id in [link.sourcePlotID, link.destinationPlotID] { if let name = host(id) { docks[name] = [] } } }
    for plot in scape.plots where vacantLot(for: plot) == nil && !rebuilding(plot.id) && !civicCollapsed(plot) {
      let name = plot.node.name
      let live = docks[name] != nil && power.wear(for: plot.id) < 0.10 && ruinTier(for: plot) == nil && !power.brownout(plot.id)
      if plot.isCivic { let pose = sitePose(for: plot), type = plot.civicArchetype
        blocks.append(pose.islandBox)
        for mass in type.halls + [type.silo] { let box = mass.footprint.offsetBy(dx: plot.x, dy: plot.y).cityBox(pose.deckZ, pose.deckZ + mass.roofH)
          blocks.append(box)
          if live && pose.powered { docks[name]?.append(.init(box: box, eave: pose.deckZ + Units.world(Units.texels(mass.h) - 6))) } }
        continue }
      for (i, b) in plot.buildings.enumerated() {
        let model = buildingPlans[.init(plotID: plot.id, slot: i)]?.pavilion, design = model?.design ?? Buildings.Design(plot: plot, building: b, slot: i, construction: false)
        let z = design.wing.z, top = design.maximumZ(on: design.top(building: b), fixtures: b.fixtures, era: runtimeEra(for: plot))
        let box = b.footprint(at: plot.footprint.origin).cityBox(Units.plotSlabHeight, Units.world(top))
        blocks.append(box)
        if live && SiteState.buildingUse(plot, slot: i) == .allocated {
          docks[name]?.append(.init(box: box, eave: Units.world(z - Bridge.corniceDrop), design: design, tiers: b.tiers)) } } }
    let detail = field.detail.fittings, visible = plan.visibleRect.padded(8, 12)
    for link in data.links {
      guard let source = host(link.sourcePlotID), let target = host(link.destinationPlotID), let a = docks[source], let b = docks[target],
            let bridge = Bridge.route(from: a, to: b, past: blocks) else { continue }
      blocks.append(bridge.bounds)
      if Self.captureMap { print("gallery \(source) → \(target) \(bridge.start) to \(bridge.end)") }
      guard visible.intersects(bridge.bounds.projectedBounds) else { continue }
      let seed = cityStableByteHash(link.jobID), phase = Double(seed & 31) / 32, stalled = data[link.sourcePlotID]?.isStalled == true || data[link.destinationPlotID]?.isStalled == true
      let utilization = max(data[link.sourcePlotID]?.activity.measuredCompute ?? 0, data[link.destinationPlotID]?.activity.measuredCompute ?? 0)
      let moving = !reduceMotion && !stalled, speed = 1.25 + 1.05 * utilization, workerCount = detail == 0 || stalled ? 0
        : min(bridge.length > 7 ? 2 : 1, crew[link.sourcePlotID, default: 0] + crew[link.destinationPlotID, default: 0])
      let heading = bearing(atan2(bridge.end.y - bridge.start.y, bridge.end.x - bridge.start.x)), chunks = max(1, Int(ceil(bridge.length / 18)))
      let sync = max(AccretionWord(axes: field.directives.sites[link.sourcePlotID]?.axes ?? .zero).bucket(.sync),
                     AccretionWord(axes: field.directives.sites[link.destinationPlotID]?.axes ?? .zero).bucket(.sync))
      let id = "telemetry-link-\(link.jobID)-\(link.sourcePlotID)-\(link.destinationPlotID)"
      for index in 0..<chunks {
        let from = CGFloat(index) / CGFloat(chunks), to = CGFloat(index + 1) / CGFloat(chunks)
        let part = chunks == 1 ? bridge : bridge.section(index, of: chunks), box = part.bounds, bounds = box.projectedBounds
        guard visible.intersects(bounds) else { continue }
        let key = "skybridge.\(part.alongX).\(part.run).\(part.drop).\(light.bucket)"
        let a = part.foot(0, height: 16).projected, b = part.foot(1, height: 16).projected
        let curve = CityHitCurve(start: a, control: a.cityMid(b), end: b)
        let entity = Entity(chunks == 1 ? id : "\(id).\(index)", part.start, box: box, bounds: bounds, target: .telemetryLink(link.jobID))
        queue.enqueue(entity) { ctx in
          hitSink?.record(entity, curve: curve)
          decal(ctx, key, part.start.projected, z: part.start.z) { part.stack(front: false, light: light) }
          for worker in 0..<workerCount {
            let t = Motion.cycle(moving ? time * speed / (2 * bridge.length) + phase + Double(worker) * 0.5 : 0.18 + Double(worker) * 0.48, period: 1)
            let u = CGFloat(min(1 - 0.000_001, 1 - abs(2 * t - 1)))
            guard (from..<to).contains(u) else { continue }
            let foot = part.foot((u - from) / (to - from), lane: worker == 0 ? -5 : 5)
            let cycle = CityFootfall.cycleLength(.walk, seed: seed &+ worker)
            let rate = min(speed / cycle, CityFootfall.maxCyclesPerSecond)
            let actor = CityVoxelActors(role: .worker, state: moving ? .walk : .wait, angle: (heading + (t >= 0.5 ? 8 : 0)) & 15, seed: seed &+ worker,
                                        phase: phase + Double(worker), field: field, reduceMotion: !moving, gaitPhase: time * rate + phase + Double(worker) * 0.5)
            var ink = ctx.shaded(detail)
            drawVoxel(context: &ink, key: actor.key, at: foot.projected, angle: actor.angle, surfaceZ: foot.z, build: actor.build) }
          if sync > 0 { decal(ctx, "\(key).tray.\(sync)", part.start.projected, z: part.start.z) { part.conduitTray(syncBucket: sync) } }
          decal(ctx, "\(key).vault", part.start.projected, z: part.start.z) { part.stack(front: true, light: light) } } } } }
  /// One plume per busy GPU or CPU machine, straight from the scheduler. Counting plumes counts working hardware.
  private func enqueueStacks(_ pass: Pass, into queue: inout DrawQueue) {
    for plot in pass.plan.visiblePlots {
      let top: Anchor3D
      if plot.isCivic { let pose = sitePose(for: plot), silo = plot.civicArchetype.silo
        guard pose.powered, power.economy(plot.id).powered, plot.facts.load.h > 0 else { continue }
        top = .init(plot.x + silo.footprint.midX, plot.y + silo.footprint.midY, pose.deckZ + silo.roofH)
      } else {
        guard SiteState.buildingUse(plot) == .allocated, ruinTier(for: plot)?.dark != true, vacantLot(for: plot) == nil,
              let tower = visiblePavilions(for: plot).max(by: { $0.h < $1.h }) else { continue }
        top = pavilionRoof(plot, tower) }
      let at = top.projected, bounds = region(at.x - 40, at.y - 84, 80, 92)
      guard pass.visible.intersects(bounds) else { continue }
      let seed = Parcels.seed("stack-" + plot.id), t = reduceMotion ? 0 : pass.time + 5 * Parcels.unit(seed), wind = pass.field.mood.wind, strength = 0.85 - 0.30 * pass.sample.night
      queue.enqueue(.init("stack-\(plot.id)", top, box: top.footprint(1.2, 7), order: Iso.sortKey(x: top.x, y: top.y, z: top.z, plane: .trim), bounds: bounds)) {
        Parcels.stack.draw($0, at: top.xyz, t: t, wind: 0.25 + wind, strength: strength, seed: seed) } } }
  private func enqueueNodeMoodFX(_ pass: Pass, into queue: inout DrawQueue) { let mood = pass.field.mood, sample = pass.sample, time = pass.time
    enqueueStacks(pass, into: &queue)
    for plot in pass.plan.visiblePlots where !plot.isCivic {
      let tier = ruinTier(for: plot), reading = telemetry?[plot.id], stalled = tier == nil && reading?.isStalled == true
      if stalled {
        if let curb = CityVoxelRuins.barricadeAnchor(for: plot, occupancy: staticPaths.occupancy) {
          enqueueStallBarrier(queue: &queue, x: curb.x, y: curb.y, sample: sample, time: time)
        } else if let site = staticPaths.placement.telemetryFrontages[plot.id],
                  let foot = site.stanchions ?? (reading?.freeingSoonSeconds == nil ? site.staging : nil) {
          let angle = CityVehicleHeading(direction: site.tangent).angle, beacon = Weather.hazardBeaconOn(at: foot.projected, time: time, reduceMotion: reduceMotion)
          let box = foot.footprint(0.44, Units.world(21))
          queue.enqueue(.init(id: "roof-dressing-\(plot.id)", box: box)) { ctx in
            let model = damagedFixture(.init("stall.barricade.\(beacon)") { Buildings.repairBarrier(beacon: beacon) }, at: foot.cityFoot)
            decal(ctx, model.key, foot.projected, z: foot.z, angle: angle, build: model.build) }
        } }
      guard vacantLot(for: plot) == nil, !rebuilding(plot.id), tier?.dark != true else { continue }
      if let site = pass.frame.directives.sites[plot.id], let tower = eraHost(for: plot) ?? visiblePavilions(for: plot).first {
        let burn = site.depth(.burn), train = Curve.ss(0, 1, site.depth(.train))
        let mist = Curve.ss(0, 1, site.depth(.throttle)), arc = Curve.ss(0, 1, site.depth(.fault))
        if burn + train + mist + arc > 0 {
          let base = pavilionRoof(plot, tower), seed = Parcels.seed(plot.id), t = reduceMotion ? 0 : time
          let haze = Curve.ss(0, 0.7, burn), stress = BurnoutFittings.exhaust(depth: burn)
          // Emit at each installed flue, not just the site's tallest building
          // (often off camera at street zoom). Split each roof's flow between
          // its mouths so adding a fitting doesn't double the district's smoke.
          let viewport = pass.visible, growth = 0.48 * burn
          var hostVented = false
          if burn >= 0.5 {
            let word = AccretionWord(axes: site.axes)
            var outlets: [Anchor3D] = []
            for building in visiblePavilions(for: plot) {
              let pavilion = voxelPavilion(plot, building, sample)
              guard pavilion.separateFittings, pavilion.activity.state != .drained else { continue }
              let sockets = Self.accretion.sockets(pavilion, building, layout: voxelRoofLayout(plot, building, pavilion))
              let origin = Anchor3D(Buildings.origin(plot: plot, building: building))
              outlets.removeAll(keepingCapacity: true)
              Accretion.visitBurnStacks(sockets, word: word, burnOverflow: BurnoutFittings.overflow(depth: burn)) {
                outlets.append(origin.offset(texels: $0))
              }
              guard !outlets.isEmpty else { continue }
              let host = building == tower
              hostVented = hostVented || host
              let column = (host ? 0.32 : 0.19) * burn / sqrt(Double(outlets.count))
              let phase = t + 12 * Parcels.unit(UInt64(pavilion.design.seed))
              for (i, mouth) in outlets.enumerated() {
                let box = mouth.footprint(column, column * 6)
                let bounds = box.projectedBounds.padded(22 * column, 10 * column)
                guard viewport.intersects(bounds) else { continue }
                let id = "flue-\(plot.id)-\(pavilion.design.slot)-\(i)"
                queue.enqueue(.init(id, mouth, box: box, order: Iso.sortKey(pavilion.plan.physicalBounds, plane: .trim), bounds: bounds)) { ctx in
                  VolumetricPlume(phase + Double(i), mood.wind).exhaust(ctx, mouth, column, haze * stress, viewport)
                }
              }
            }
          }
          let box = base.footprint(1.6 + 0.32 * burn, max(5 + growth * 3, 1.92 * burn))
          queue.enqueue(.init("hardware-\(plot.id)", base, box: box)) { [hostVented] ctx in
            let phase = t + Parcels.unit(seed) * 12
            let puff = 0.55 + 0.45 * sin(.pi * phase / 6)
            let pressure = max(haze, train * (0.3 + 0.7 * site.utilization) * puff * (1 + 1.5 * site.deep.pulse))
            if !hostVented && burn > 0 {
              VolumetricPlume(phase, mood.wind).exhaust(ctx, base, 0.32 * burn, haze * stress, viewport)
            }
            Parcels.trainPulse.draw(ctx, at: base.xyz, t: phase, wind: mood.wind, strength: 0.55 * pressure,
                                    seed: seed, rise: 1 + growth, visible: viewport)
            Parcels.throttleMist.draw(ctx, at: base.xyz, t: phase, wind: mood.wind, strength: mist * 0.45, seed: seed)
            Parcels.faultArc.draw(ctx, at: base.xyz, t: phase, strength: arc, seed: seed)
            if haze > 0 {
              let blink = reduceMotion ? 1 : 0.65 + 0.35 * sin(2 * .pi * phase * (1 + 0.3 * burn) / 1.2)
              let light = base.projected.shifted(0, -3)
              Grid.wash(&ctx, at: light, rx: 3 + growth, ry: 2 + growth,
                        color: FX.color(0xFFB020).opacity(haze * blink))
              Grid.wash(&ctx, at: light, rx: 3 + growth, ry: 2 + growth,
                        color: FX.color(0xFF3B30).opacity(haze * stress * blink))
            }
          }
        }
      }
      if let exhaust = Weather.Exhaust(thermal: pass.frame.directives.world.plots[plot.id]?.thermal ?? 0) {
        for building in visiblePavilions(for: plot) { let pavilion = voxelPavilion(plot, building, sample)
          guard pavilion.separateFittings, pavilion.activity.state != .drained,
                let vent = voxelRoofLayout(plot, building, pavilion).point(for: .chimney) else { continue }
          let anchor = Anchor3D(Buildings.origin(plot: plot, building: building)).offset(texels: vent)
          let box = anchor.footprint(0.4, exhaust.rise), bounds = box.projectedBounds.padded(16, 8)
          guard pass.visible.intersects(bounds) else { continue }
          let seed = UInt64(pavilion.design.seed), plume = VolumetricPlume(time * exhaust.rate + 4 * Parcels.unit(seed), mood.wind)
          let order = Iso.sortKey(pavilion.plan.physicalBounds, plane: .trim)
          queue.enqueue(.init("smoke-\(plot.id)-\(pavilion.design.slot)", anchor, box: box, order: order, bounds: bounds)) {
            plume.vapor($0, anchor, rise: exhaust.rise, strength: exhaust.strength * (1 - exhaust.warmMix), heat: .cool, seed: seed)
            plume.vapor($0, anchor, rise: exhaust.rise, strength: exhaust.strength * (exhaust.warmMix - exhaust.emberMix), heat: .warm, seed: seed)
            plume.vapor($0, anchor, rise: exhaust.rise, strength: exhaust.strength * exhaust.emberMix, heat: .ember, shimmer: exhaust.shimmer, seed: seed) } } }
      guard !power.brownout(plot.id), let node = mood.nodesByPlotID[plot.id] else { continue }
      let failure = power.failure(plot.id), cooling = tier == nil && node.isHot
      guard cooling || failure != nil, let tower = eraHost(for: plot) ?? visiblePavilions(for: plot).first else { continue }
      let roofBase = pavilionRoof(plot, tower), z = roofBase.z, box = WorldBox(plot.footprint(of: tower), z: z, height: 8), dome = node.hasDome && cooling && failure == nil
      queue.enqueue(.init(id: "roof-event-\(plot.id)", box: box)) { ctx in
        drawRoofEvent(ctx, at: roofBase, failure: failure)
        if dome { Weather.drawDomeArcs(context: &ctx, center: roofBase.projected.shifted(0, -4), radius: 14 + 8 * pass.opacity, time: time) } }
    } }
  private static let coats: [UInt32] = [0xc45738, 0x418f93, 0x637eb5, 0x99456a, 0x66965d, 0xe08d43, 0x8b66a1, 0x4ea0b9, 0xff8f2b, 0x637745, 0xffd328, 0xb7d77e]
  private func enqueueAgents(_ pass: Pass, into queue: inout CityLiveQueue) {
    let bodies = pass.bodies, voxelFrame = pass.field, plan = pass.plan, hitSink = bodies.sink, beat = pass.time
    let detail = voxelFrame.detail, height = Units.humanHeight, world = pass.frame.directives.world
    guard detail.style(height: height) != .hidden else { return }
    let visible = bodies.viewport(18, 30)
    pass.frame.forEachFigure(in: visible) { frame, foot in
      guard frame.activity != .watercraft, !frame.shelteredIndoors, frame.opacity > 0 else { return }
      if frame.seatedCamper && frame.state == .sit && !voxelFrame.policy.campersOutside { return }
      let h = frame.archetype == .corgi ? height * 0.42 : height
      let opacity = frame.opacity * detail.opacity(height: h, seed: frame.appearanceSeed)
      guard opacity > 0 else { return }
      let at = frame.pose.foot, center = at.cityFoot
      if detail.style(height: h, seed: frame.appearanceSeed) == .mark {
        let shade = frame.strain != nil ? 11 : frame.hazmat ? 10 : frame.duty == .military ? 9 : frame.archetype == .worker ? 8 : frame.appearanceSeed & 7
        let color = voxelFrame.sky.surface(cityRGB(Int(Self.coats[shade])), 1).color.opacity(opacity)
        let p = detail.pitch, rect = region(foot.x - 0.5 * p, foot.y - 2 * p, p, 2 * p)
        let entity = bodies.entity("agent-\(frame.id)", at, box: at.footprint(h * 0.22, h), bounds: rect, visual: rect, hit: .agent(frame.id), radius: 4)
        queue.enqueue(entity) { $0.paint(rect, color) }
        if CityFrameProfiler.isEnabled { CityFrameProfiler.work.crowdSamples += 1 }
        return
      }
      let actor = CityVoxelActors(agent: frame, field: voxelFrame, reduceMotion: reduceMotion), poseKey = actor.key
      let alarm = frame.state == .barkCorgi || frame.state == .sprintPanic || frame.state == .cower || frame.emote == "emote.alarm"
      let island = world.field.island(at: center)
      let elevated = frame.activity == .scaffold || frame.afloat && (island == nil || frame.activity != .telemetry) || frame.state == .climb
      let support = world.motion.support(.init(Float(frame.x), Float(frame.y), Float(frame.z)), world.field)
      let id: String? = if elevated { nil } else if let island { world.field.plotIDs[island - 1] }
        else if support.box == -2 { CityBridgeArtwork.receiverID } else { receiver(x: frame.x, y: frame.y, z: frame.z, plan: plan) }
      let floorZ = island.map { world.surfaceZ(ordinal: UInt16($0), at: center) }
        ?? (support.surface == .wall || support.surface == .air ? frame.z : CGFloat(support.z))
      let lift = max(0, frame.z - floorZ), cradle = frame.scaffoldLift
      let tilt = frame.tilt.map { Angle.degrees(Double($0)) }
      let box: CityWorldBox, bounds: CGRect
      if let cradle { voxelFrame.occupiedHoists[cradle.shaft] = cradle
        let extent = max(cradle.deck.width, cradle.deck.height) / 2
        box = .around(x: frame.x, y: frame.y, radius: extent, z0: frame.z - Units.world(4), z1: frame.z + Units.world(Props.hoistHeadroom))
        bounds = box.projectedBounds
      } else {
        let model = actor.model(for: poseKey), sprite = Iso.bounds(model.silhouette, at: foot)
        box = model.worldBox(at: center, z: frame.z)
        let rotation = tilt.map { CGAffineTransform(translationX: foot.x, y: foot.y).rotated(by: CGFloat($0.radians)).translatedBy(x: -foot.x, y: -foot.y) }
        bounds = rotation.map { sprite.applying($0) } ?? sprite }
      // A climber's arms overlap the façade; its support point is outside the visible face.
      var depth = box
      if let face = frame.wallFace { if face == 0 { depth.minX = frame.x } else { depth.minY = frame.y } }
      let entity = bodies.entity("agent-\(frame.id)", at, box: depth, bounds: bounds, visual: bounds, hit: .agent(frame.id), radius: 8)
      let canyon = frame.z < 0 && staticPaths.canyon?.bay.contains(center) == true
      pass.paint(&queue, entity, casts: !elevated && tilt == nil, receiver: id, opacity: opacity) { painter, ink in
        var ctx = ink
        if canyon && island == nil { painter.clipCanyonDepth(&ctx) }
        if frame.afloat, frame.id.hasPrefix("combat-") {
          let water = canyon ? staticPaths.canyon!.level(at: center) : Water.surfaceZ
          if frame.z <= water { let line = Iso.project(center, water).y
            ctx.clip(to: Path(region(bounds.minX, bounds.minY, bounds.width, max(0, line - bounds.minY)))) } }
        if painter.shadowLighting != nil { return painter.drawVoxelActor(actor, key: poseKey, context: &ctx, at: foot, beat: beat, surfaceZ: floorZ, lift: lift) }
        if let cradle { painter.drawScaffoldCradle(context: &ctx, lift: cradle, rider: actor)
        } else { var body = ctx
          if frame.care?.pose == .stretcherLie {
            painter.drawVoxel(context: &body, key: "triage.stretcher", at: foot, angle: (actor.angle + 4) & 15, surfaceZ: frame.z) { Props.stretcher() }
          }
          if let tilt { body.translateBy(x: foot.x, y: foot.y); body.rotate(by: tilt); body.translateBy(x: -foot.x, y: -foot.y) }
          painter.drawVoxelActor(actor, key: poseKey, context: &body, at: foot, beat: beat, surfaceZ: frame.z, hitSink: tilt == nil ? hitSink : nil, hit: entity)
          if tilt != nil { hitSink?.record(entity) } }
        guard frame.remains == nil, tilt == nil, !pass.frame.directives.shroud else { return }
        let cold = pass.frame.atmosphere.chill
        if cold > 0.05, detail.ground == .full, frame.archetype != .corgi {
          let u = Motion.cycle(beat * 0.62 + frame.animationPhase, period: 1)
          let steam = cold * Curve.ss(0.48, 0, u)
          if steam > 0.02 {
            let mouth = Anchor3D(center, frame.z + actor.height * 0.83)
            VolumetricPlume(beat + frame.animationPhase, pass.field.mood.wind).vapor(ctx, mouth,
              rise: 0.18 + 0.42 * cold, strength: steam, heat: .cool) } }
        if case let .mutation(progress, .outbreak) = frame.effect { Self.contagion(ctx, at, progress * 2, burst: min(1, progress)) }
        else if frame.strain == .outbreak, frame.state == .shambleZombie, frame.appearanceSeed % 4 == 0 { Self.contagion(ctx, at, painter.reduceMotion ? 0 : beat + frame.animationPhase) }
        Self.drawAgentEffect(frame.effect, in: &ctx, at: foot, seed: frame.appearanceSeed)
    } }
  }
  private static func combatAge(_ event: Locomotion.Event, _ world: WorldSnapshot) -> Double {
    (Double(world.step - event.step) + world.alpha) * WorldClock.dt }
  private static func isShot(_ kind: Locomotion.Event.Kind) -> Bool { kind == .rifle || kind == .blast || kind == .miss }
  private func volley(_ pass: Pass, into queue: inout DrawQueue) { let world = pass.field.directives.world
    for (i, event) in world.motion.events.enumerated() where event.kind != .turn {
      let age = Self.combatAge(event, world), shot = Self.isShot(event.kind), heavy = event.kind == .blast, splash = event.kind == .splash
      let duration = splash ? 0.76 : heavy ? 0.54 : 0.35
      guard (0..<duration).contains(age) else { continue }
      var from = Anchor3D(event.from)
      let to = Anchor3D(event.to), id = "combat-fx.\(i)"
      guard pass.visible.intersects(CGRect.citySpan(from.projected, to.projected).padded(32, 28)) else { continue }
      if shot, !reduceMotion {
        let shooter = "combat-\(event.body)"
        if let a = pass.frame.agents.last(where: { $0.id == shooter && $0.remains == nil }) {
          from = CityVoxelActors(agent: a, field: pass.field, reduceMotion: false).muzzle(at: .init(a.x, a.y, a.z)) }
        let dx = to.x - from.x, dy = to.y - from.y, distance = max(hypot(dx, dy), 0.001)
        let h = CGVector(dx: dx / distance, dy: dy / distance), side = CGVector(dx: -h.dy, dy: h.dx)
        let travel = min(0.14, Double(distance) / 28)
        if age < travel {
          let head = CGFloat(age / travel), length = min(head, (heavy ? 3.8 : 2.6) / distance)
          for (j, color) in [UInt32(0xFF6B1A), 0xFFE87A, 0xFFFFFF].enumerated() {
            let a = Self.airPoint(from, to, head - length * (1 - CGFloat(j) / 3))
            let b = Self.airPoint(from, to, head - length * (1 - CGFloat(j + 1) / 3))
            enqueueAirSpan("\(id).tracer.\(j)", a, b, 0.12, pass, into: &queue) { ctx, a, b in
              ctx.pixels(FX.color(color)) { Grid.detail.addLine(&$0, from: a, to: b, cells: heavy ? 4 : 2) } } }
        }
        if age < 0.08 {
          let glow = 1 - age / 0.08, reach: CGFloat = heavy ? 1.15 : 0.72
          let origin = from, tip = origin.cityFoot.cityShift(h, reach)
          enqueueAirSpan("\(id).muzzle", origin, Anchor3D(tip, origin.z), 0.55, pass, into: &queue) { ctx, p, q in
            let cross = CGVector(dx: q.y - p.y, dy: p.x - q.x).cityScaled(0.55)
            ctx.pixels(FX.color(0xFF6B1A).opacity(glow)) { path in for j in [CGFloat(-1), 1] {
              Grid.detail.addLine(&path, from: p, to: p.along(q, 0.62).cityShift(cross, j), cells: 3) } }
            ctx.pixels(FX.color(0xFFD447).opacity(glow)) { Grid.detail.addLine(&$0, from: p, to: q, cells: heavy ? 6 : 4) }
            ctx.pixels(FX.color(0xFFFFFF).opacity(glow)) { $0.spark(p, heavy ? 10 : 7) } }
        }
        if age < 0.24 {
          let u = CGFloat(age / 0.24), origin = from
          let p = origin.cityFoot.cityShift(side, u * 0.95).cityShift(h, -0.31 * u)
          let casing = Anchor3D(p, origin.z + 0.68 * 4 * u * (1 - u) - 0.36 * u)
          let smoke = Anchor3D(origin.cityFoot.cityShift(h, 0.3 + u * 0.46), origin.z + u * 0.9)
          enqueueAirSpan("\(id).casing", casing, casing, 0.08, pass, into: &queue) { ctx, p, _ in
            ctx.pixels(FX.color(0xF2C14E).opacity(1 - u)) { Grid.detail.addCell(&$0, at: p, cells: 2) } }
          enqueueAirSpan("\(id).muzzle-smoke", smoke, smoke, 0.25 + u * 0.2, pass, into: &queue) { ctx, p, _ in
            Grid.wash(&ctx, at: p, rx: 2.2 + 4 * u, ry: 1.4 + 2 * u, color: FX.color(0xB8ABA1).opacity(0.42 * (1 - u))) }
        }
        if age < travel { continue }
      }
      let u = reduceMotion ? 0.35 : age / duration, fade = 1 - age / duration
      let spread = splash ? 1.6 : heavy ? 1.2 : 0.55, box = to.footprint(spread + 0.3, splash ? 2.1 : 0.95)
      guard pass.visible.intersects(box.projectedBounds) else { continue }
      queue.enqueue(.init("\(id).contact", to, box: box)) { ctx in
        if to.z < 0, staticPaths.canyon?.bay.contains(to.cityFoot) == true { clipCanyonDepth(&ctx) }
        if event.kind == .miss || event.kind == .breach {
          VolumetricPlume(0, 0).dustWave(ctx, to.xyz, age: u, spread: 0.7, strength: fade)
          return }
        let color: UInt32 = splash ? 0xC0F9FF : heavy ? 0xFF8F32 : shot ? 0xFFE78A : 0x9ECE66
        var sparks = Path()
        if splash { let p = to.projected, r = 0.45 + 1.3 * u, rx = r * Iso.s, ry = r * Iso.fy
          ctx.pixels(FX.color(color).opacity(fade * 0.66)) { Grid.detail.addRing(&$0, at: p, rx: rx, ry: ry) } }
        Parcels.contact(splash: splash, heavy: heavy).draw(ctx, at: to.xyz, t: u, strength: fade, seed: UInt64(truncatingIfNeeded: event.body)) { p in
          sparks.spark(Iso.project(p.x, p.y, p.z), splash || heavy ? 5 : 3) }
        FX.fill(&ctx, sparks, color, fade) } } }
  private struct ParcelSpan { let key: SIMD3<Int32>, ink: (streak: UInt32, tip: UInt32, cells: Int)
    var box: WorldBox, tip = Path(), streak = Path() }
  private func enqueueParcels(_ pass: Pass, _ world: WorldSnapshot, into queue: inout DrawQueue) {
    guard !world.parcels.isEmpty || !world.landed.isEmpty else { return }
    let step = Double(world.step) + world.alpha, lag = 0.04 / WorldClock.dt, visible = pass.visible
    var slots: [SIMD3<Int32>: Int] = [:], spans: [ParcelSpan] = []
    for p in world.parcels { let a = Anchor3D(p.position(step)), b = Anchor3D(p.position(step - lag))
      let box = a.footprint(0.14, 0.14).union(b.footprint(0.14, 0.14))
      guard visible.intersects(box.projectedBounds) else { continue }
      let depth = Iso.sortKey(x: a.x, y: a.y, z: a.z)
      let key = SIMD3(Int32(p.src), Int32(floor(depth / 3)), Int32(p.kind.rawValue)), index = slots[key] ?? spans.count
      if index == spans.count {
        let ink: (UInt32, UInt32, Int) = switch p.kind {
        case .water: (0x86DFF1, 0xE9FFFC, p.src < 0 ? 3 : 2)
        case .decon: (0x21DDEB, 0xBFFFFF, p.src < 0 ? 3 : 2)
        case .ember: (0xFF681B, 0xFFB037, 2)
        case .debris: (0x62656A, 0xADB0B4, 3)
        case .blood: (p.ink, p.ink, 2) }
        slots[key] = index; spans.append(.init(key: key, ink: ink, box: box))
      } else { spans[index].box = spans[index].box.union(box) }
      let cells = spans[index].ink.cells, head = a.projected
      Grid.detail.addCell(&spans[index].tip, at: head, cells: cells)
      Grid.detail.addLine(&spans[index].streak, from: b.projected, to: head, cells: cells) }
    for span in spans {
      let b = span.box, at = Anchor3D((b.minX + b.maxX) / 2, (b.minY + b.maxY) / 2, (b.minZ + b.maxZ) / 2)
      queue.enqueue(.init("parcel.\(span.key.x).\(span.key.y).\(span.key.z)", at, box: b)) { ctx in
        if b.minZ < 0, staticPaths.canyon?.bay.contains(at.cityFoot) == true { clipCanyonDepth(&ctx) }
        FX.fill(&ctx, span.streak, span.ink.streak, 0.72)
        FX.fill(&ctx, span.tip, span.ink.tip, 0.94) } }
    let wind = reduceMotion ? 0 : pass.field.mood.wind
    var arrivals: [Int: Int] = [:]
    for p in world.landed.reversed() where p.kind == .water || p.kind == .decon { let i = Int(p.cell), count = arrivals[i, default: 0]
      guard count < 2 else { continue }
      let at = Anchor3D(p.position(Double(p.land))), box = at.footprint(0.85, 1.65)
      guard visible.intersects(box.projectedBounds) else { continue }
      arrivals[i] = count + 1
      let u = Curve.unit((step - Double(p.land)) / 2), fade = 1 - u, hot = world.field.heat[i] > 0
      let color: UInt32 = p.kind == .decon ? 0x8CFFFF : 0xDCF9FF
      queue.enqueue(.init("parcel.impact.\(i).\(count)", at, box: box)) { ctx in
        if at.z < 0, staticPaths.canyon?.bay.contains(at.cityFoot) == true { clipCanyonDepth(&ctx) }
        var foam = Path()
        let r = 0.16 + 0.62 * u
        Grid.detail.addRing(&foam, at: at.projected, rx: r * Iso.s, ry: r * Iso.fy)
        Parcels.impact(hot: hot).draw(ctx, at: at.xyz, t: u, wind: wind, strength: fade * 0.82, seed: UInt64(truncatingIfNeeded: p.src), visible: visible) { p in
          Grid.detail.addCell(&foam, at: Iso.project(p.x, p.y, p.z)) }
        FX.fill(&ctx, foam, color, fade * 0.86) } } }
  private static func drawAgentEffect(_ effect: CityAgentEffect?, in canvas: inout CanvasInk, at foot: CGPoint, seed: Int) {
    guard case let .mutation(progress, strain)? = effect else { return }
    let p = CGFloat(min(max(progress, 0), 1))
    guard p < 1 else { return }
    let ink: (UInt32, UInt32) = switch strain {
    case .outbreak: (0x64D028, 0xE6FF5A); case .abyssal: (0x367764, 0x90FFD0)
    case .pallid: (0xAC6334, 0xFFF0BC) }
    let life = Double(1 - p)
    FX.scatter(&canvas, 12, (ink.0, life * 0.82), (ink.1, life * 0.94)) { mist, i in
      let a = CGFloat(i) * (2 * .pi / 12) + CGFloat(seed & 7) * 0.45 + 2 * p, radius = 0.6 + 3.9 * p
      let point = xy(foot.x + cos(a) * radius, foot.y - (0.7 + sin(a) * 0.32) * radius - p * CGFloat(i % 3))
      mist.base.spark(point, i & 1 == 0 ? 4 : 3)
      mist.middle.spark(point.shifted(0, -0.7), strain == .pallid ? 3 : 2) } }
  private static let _precipitation = CityRasterLocal<PrecipBatch> { PrecipBatch() }
  private static var precipitation: PrecipBatch { get { _precipitation.value } _modify { yield &_precipitation.value } }
  static func drawWeather(in ink: inout CityInk, frame: CityFrameState, time: Double, visible: CGRect,
                          scale: CGFloat, terrain: CityTerrainField, sky: CityPixelLighting.Sky, still: Bool) {
    let a = frame.atmosphere, detail = CityDetail(scale: scale, display: ink.displayScale)
    guard Weather.showsParticles(a, detail) else { return }
    let top = visible.offsetBy(dx: 0, dy: PrecipKernel.column * Iso.fz)
    let bottom = visible.offsetBy(dx: 0, dy: CanyonTerrain.waterZ * Iso.fz)
    let window = Iso.groundWindow(top.union(bottom)), world = frame.directives.world
    Weather.precipitation(time: time, atmosphere: a, window: window, field: world.field,
                          scale: scale, reduceMotion: still, world: world, terrain: terrain,
                          viewport: visible, detail: detail, into: &Self.precipitation)
    Weather.drawPrecipitation(Self.precipitation, in: &ink, atmosphere: a, sky: sky, reduceMotion: still)
  }
  private func drawMoodSky(_ pass: Pass, world worldContext: inout CanvasInk, screen screenContext: inout CanvasInk, titan: CGRect) {
    let size = pass.size, time = pass.time, mood = pass.field.mood, plan = pass.plan, targets: (CGPoint?, CGPoint?) = pass.flash > 0.02
      ? lightningTargets(mood: mood, plan: plan, camera: pass.camera, size: size, kaiju: pass.frame.kaiju, titan: titan, time: time) : (nil, nil)
    if !pass.frame.directives.shroud {
      let anchors = plan.visibleForest.lazy.map { xy($0.x, $0.y + 0.6) }.filter { plan.visibleRect.contains(Iso.project($0.x, $0.y)) }.prefix(40)
      Parcels.drawAmbient(&worldContext, time: time, atmosphere: pass.frame.atmosphere, sky: pass.field.sky, anchors: anchors) }
    let a = pass.frame.atmosphere, screen = CGRect(origin: .zero, size: size)
    if !separatePrecipitation {
      Self.drawWeather(in: &worldContext, frame: pass.frame, time: time, visible: plan.visibleRect,
                       scale: pass.camera.scale, terrain: staticPaths.terrain, sky: pass.field.sky, still: reduceMotion)
    }
    if a.veil > 0 { screenContext.paint(screen, Paint.ink.color.opacity(a.veil)) }
    if a.whiteout > 0 { screenContext.paint(screen, cityRGB(0xE6ECF2).color.opacity(a.whiteout)) }
    let eldritch = a.strikeRate > 0 ? a.dread * (1 + 3 * a.dread) / (13.7 * a.strikeRate) : 0
    Weather.drawLightningScreen(context: &screenContext, size: size, flash: pass.flash, time: time, targets: targets, eldritch: eldritch) }
  func enqueueSmoke(queue: inout CityLiveQueue, id: String, x: CGFloat, y: CGFloat, z: CGFloat, period: TimeInterval, phase: TimeInterval, sample: CityPalette.Sample, sortKeyOverride: CGFloat? = nil, visible: CGRect? = nil, opacity: Double = 1, rise: Double = 3.2, soot: Bool = false) {
    let anchor = Anchor3D(x, y, z), tip = anchor.projected, bounds = region(tip.x - 9, tip.y - 32, 15, 37)
    guard visible?.intersects(bounds.cityInset(-6)) != false else { return }
    let seed = Parcels.seed(id), order = sortKeyOverride ?? Iso.sortKey(x: x, y: y, z: z, plane: .trim)
    let time = reduceMotion ? 0 : phase / period + 3 * Parcels.unit(seed), wind = voxelFrame?.mood.wind ?? 0
    queue.enqueue(.init("smoke-\(id)", anchor, box: anchor.footprint(0.3, 3.2), order: order, bounds: bounds)) {
      Parcels.vapor(.cool, soot: soot).draw($0, at: anchor.xyz, t: time, wind: wind, strength: (0.50 - 0.22 * sample.night) * 0.72 * opacity, seed: seed, rise: rise) } }
  nonisolated static let dogWalkOrbit = CGSize(width: 0.9, height: 0.6), dogWalkLead = 0.75, dogWalkSpread: CGFloat = 1.1
  nonisolated static let picnicSitters: [(dx: CGFloat, dy: CGFloat, faceX: CGFloat, label: String)] = [(0.44, -0.44, -1, "e"), (-0.44, 0.44, 1, "w")], picnicCorgiOffset = xy(0.25, 0.85)
  static let gardenBedOffset = xy(0.6, 0), wateringCanOffset = xy(0.2, 0.35)
  nonisolated static let ballGameReach: CGFloat = 1.25
  // Only props are painted here. People and corgis sort independently.
  private func enqueueLeisureActivity(_ pass: Pass, into queue: inout DrawQueue, plotID: String, scene: Director.ActivityScene, participants: [CityAgentFrame], opacity: Double) {
    let anchor = Anchor3D(scene.x, scene.y, scene.z), sample = pass.sample, time = pass.time, id = "activity-\(plotID)", receiver = scene.z >= Units.plotSlabHeight ? plotID : nil
    let target: CityHitTarget = scene.kind == .picnic ? .picnic(plotID) : .activity(scene.kind)
    func prop(_ name: String, _ stackKey: String, _ at: Anchor3D, _ size: Units.Extent, angle: Int = 0, hit: CityHitTarget? = nil, build: @escaping () -> Stack) {
      let span: CGFloat? = angle == 0 ? nil : hypot(size.length, size.width) / 2, x = span ?? size.length / 2, y = span ?? size.width / 2
      let box = WorldBox(x: at.x - x, y: at.y - y, w: x * 2, d: y * 2, z0: at.z, z1: at.z + size.height), entity = Entity(name, at, box: box, target: hit, radius: hit == nil ? 0 : 4)
      pass.sprites.put(&queue, entity, .init(stackKey, build), angle: angle, opacity: opacity, receiver: receiver, ground: Iso.project(at.x, at.y, scene.z), lift: Units.texels(at.z - scene.z)) }
    switch scene.kind {
    case .picnic:
      let blanket = Fixture.picnicBlanket
      prop(id, "prop.picnic.blanket.voxel", anchor, blanket, hit: target, build: Props.picnicBlanket)
      let basket = Anchor3D(scene.x, scene.y, scene.z + blanket.height)
      prop("\(id)-basket", "prop.picnic.basket.voxel", basket, Fixture.picnicBasket, angle: 1, hit: target, build: Props.picnicBasket)
    case .kite:
      guard pass.field.policy.kitesFlying, let flyer = participants.first(where: { $0.activity == .kite }) else { return }
      let wind = 0.65 + 1.6 * pass.field.mood.wind, hz = wind / (2 * .pi), seed = Double(cityStableByteHash("\(plotID)-kite") & 7)
      let x = scene.x + 1.6 + 1.1 * CGFloat(Motion.wave(time, hz: 0.8 * hz, phase: seed)), y = scene.y - 0.6
      let z = scene.z + 4.6 + 0.4 * CGFloat(Motion.wave(time, hz: 1.7 * hz, phase: seed)), size = Fixture.kite, bottom = z - Units.world(Props.kiteTailTexels) - size.height / 2, extent = size.length / 2
      let box = WorldBox.around(x: x, y: y, radius: extent, z0: bottom, z1: z + size.height / 2), visual = box.projectedBounds, index = Int(time * 5 * wind) & 3, key = "prop.kite.voxel.\(index)"
      let entity = Entity(id, .init(x, y, z), .aerial, box: box, bounds: visual, target: target, radius: 4)
      pass.sprites.put(&queue, entity, .init(key) { Props.kite(frame: index) }, at: Iso.project(x, y, bottom), z: bottom, angle: 14,
        opacity: opacity, receiver: receiver, ground: Iso.project(x, y, scene.z), lift: Units.texels(bottom - scene.z), before: { ctx in
        let hand = Iso.project(flyer.x, flyer.y + Units.world(4), flyer.z + Units.world(11)), knot = Iso.project(x, y, z - Units.world(1))
        ctx.pixels(outlineInk(sample).opacity(0.75)) { Grid(pitch: 2 * Grid.texel).addLine(&$0, from: hand, to: knot) }
      })
    case .dogWalk:
      guard let dog = participants.first(where: { $0.archetype == .corgi }), let owner = participants.first(where: { $0.id == dog.partnerID }) else { return }
      let facing = CGFloat(dog.angle ?? 0) * .pi / 8, neck = Units.world(2), jump = CityVoxelActors(agent: dog, field: pass.field, reduceMotion: reduceMotion).height - Units.corgiHeight
      let hand = Anchor3D(owner.x, owner.y, owner.z + Units.humanHeight * 0.55)
      let collar = Anchor3D(dog.x + cos(facing) * neck, dog.y + sin(facing) * neck, dog.z + jump + Units.world(3))
      enqueueVolume("\(id)-leash", hand, collar, 0.05, visible: pass.visible, layer: .world, into: &queue) { ctx, a, b, _, _ in
        ctx.pixels(outlineInk(sample).opacity(0.8 * opacity)) { Grid.native.addLine(&$0, from: a, to: b) } }
    case .ballGame:
      guard participants.count == 2 else { return }
      let cycle = Motion.cycle(time * 0.55, period: 1), t = reduceMotion ? 0.5 : CGFloat(1 - abs(2 * cycle - 1)), a = participants[0], b = participants[1], west = a.x < b.x ? a : b
      let east = a.x < b.x ? b : a, x = west.x + t * (east.x - west.x), y = west.y + t * (east.y - west.y), z = scene.z + 0.36 + 5 * t * (1 - t), radius = Fixture.playBall.height / 2, bottom = z - radius
      prop(id, "prop.playball", .init(x: x, y: y, z: bottom), Fixture.playBall, hit: target, build: Props.playBall)
    case .gardening:
      prop("\(id)-can", "prop.wateringcan", anchor.moved(Self.wateringCanOffset), Fixture.wateringCan, angle: 1, build: Props.wateringCan)
      prop(id, "prop.gardenbed", anchor.moved(Self.gardenBedOffset), Fixture.gardenBed, hit: target, build: Props.gardenBed) } } }
enum CityRiverLife {
  static let stations: [(index: Int, s: CGFloat, x: CGFloat, y: CGFloat, hash: UInt)] = { let river = CityScape.riverStations
    var result: [(index: Int, s: CGFloat, x: CGFloat, y: CGFloat, hash: UInt)] = [], nextMark: CGFloat = 0, travelled: CGFloat = 0
    for (a, b) in zip(river, river.dropFirst()) { let segment = hypot(b.x - a.x, b.y - a.y)
      while segment > 0, travelled + segment >= nextMark { let t = (nextMark - travelled) / segment, index = result.count
        result.append((index: index, s: a.s + (b.s - a.s) * t, x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t, hash: UInt(bitPattern: cityStableByteHash("river-life-\(index)"))))
        nextMark += 2.5 }
      travelled += segment }
    return result }()
  static func isNearBridge(x: CGFloat, y: CGFloat) -> Bool { Bridge.natureClearance.contains(xy(x, y)) }
  static let unit = (Iso.s * Iso.s + Iso.fy * Iso.fy).squareRoot()
  static func openLateral(s: CGFloat, hash: UInt) -> CGFloat { openLane(s, (CGFloat((hash >> 12) % 101) / 101 - 0.5) * 2 * (CityScape.riverHalfWidth(s) - 1.5)) }
  static func openLane(_ s: CGFloat, _ lateral: CGFloat) -> CGFloat { let lens = CityScape.riverIslandHalfLens(s), edge = CityScape.riverIslandLateral - lens
    return lens > 0 && lateral > edge - 1 ? edge - 1.5 : lateral } }
extension CityRenderer {
  // MARK: - Live river and shared geometry
  private typealias CurrentGlint = (dx: CGFloat, dy: CGFloat, phase: Double, width: CGFloat)
  private static let waterStations = CityRiverLife.stations.compactMap { mark -> (hash: UInt, point: CGPoint, glint: CurrentGlint?)? in
    let lateral = CityRiverLife.openLateral(s: mark.s, hash: mark.hash), a = CityScape.riverPoint(mark.s, lateral: lateral)
    guard !CityRiverLife.isNearBridge(x: a.x, y: a.y) else { return nil }
    let point = Iso.project(a.x, a.y, Water.surfaceZ)
    guard mark.hash & 3 != 0 else { return (mark.hash, point, nil) }
    let b = CityScape.riverPoint(mark.s + 0.009, lateral: lateral), end = Iso.project(b.x, b.y, Water.surfaceZ)
    return (mark.hash, point, (end.x - point.x, end.y - point.y, Double((mark.hash >> 8) % 97) / 97, 2.4 + CGFloat((mark.hash >> 17) % 6) * 0.7)) }
  nonisolated static let riverIslandTrees: [Tree] = { let islandMid = (CityScape.riverIslandRange.lowerBound + CityScape.riverIslandRange.upperBound) / 2
    return [(CGFloat(-1.4), CGFloat(0.8)), (CGFloat(1.6), CGFloat(0.6))].map { offset, size in
      let world = CityScape.riverPoint(islandMid + offset * 0.012, lateral: CityScape.riverIslandLateral + offset)
      return Tree(x: world.x, y: world.y, size: size) } }()
  private func river(_ context: inout CanvasInk, _ pass: Pass) { guard Policy.canDrawWaterShimmer(scape.river), pass.visible.intersects(CityShoreline.rockyOpening.boundingRect.cityInset(-14)) else { return }
    let frame = pass.frame, time = pass.time, mood = frame.mood, sample = pass.sample
    let tempo = time * frame.vitals.riverTempo, visible = pass.visible.padded(6, 3)
    var water = context.clipped(CityShoreline.rockyOpening)
    water.clip(to: CityShoreline.wetSurface, style: FillStyle(eoFill: true))
    glints(&water, time: tempo, visible: visible, sample: sample)
    drawVoxelPortRipples(context: &water, time: time, visibleRect: visible)
    if frame.policy.wet { let ink = nightified(RGB.mix(Paint.water, Paint.paper, 0.68), sample: sample, attenuation: 0.55), storm = mood.tier == .storm
      var fresh = Path(), fading = Path()
      for (hash, center, _) in Self.waterStations where (storm || hash % 3 == 0) && visible.contains(center) {
        let period = 0.78 + Double((hash >> 4) % 11) * 0.045, phase = Motion.cycle(time / period + Double((hash >> 12) % 71) / 71, period: 1)
        let r = CGFloat(0.13 + 0.52 * phase) * 1.414213562, rx = r * Iso.s, ry = r * Iso.fy
        if phase < 0.38 { Grid.detail.addRing(&fresh, at: center, rx: rx, ry: ry, phase: Int(hash & 3)) }
        else { Grid.detail.addRing(&fading, at: center, rx: rx, ry: ry, phase: Int(hash & 3)) } }
      water.paint(fresh, ink.opacity(storm ? 0.44 : 0.31))
      water.paint(fading, ink.opacity(storm ? 0.19 : 0.13)) }
    let surface = CityShoreline.wetSurface
    let bright = nightified(cityRGB(0xD0EEDC), sample: sample, attenuation: 0.70), trench = nightified(cityRGB(0x163B58), sample: sample)
    func disturbed(_ source: CGPoint, period: Double, size: CGFloat, strength: Double, clock: Double? = nil, drift: CGVector = .zero) {
      let anchor = Iso.project(source, Water.surfaceZ), reach = size * CityRiverLife.unit
      guard strength > 0.05, visible.cityInset(-reach).contains(anchor), surface.contains(anchor, eoFill: true) else { return }
      let phase = reduceMotion ? 0.52 : (clock ?? time) / period, grid = size > 5 ? Grid.effect : Grid.detail
      for ring in 0..<3 {
        let u = Motion.cycle(phase + Double(ring) / 3, period: 1), radius = size * (0.13 + 0.87 * u)
        let center = anchor.shifted(drift.dx * u, drift.dy * u), alpha = sqrt(1 - u) * strength
        let rx = radius * Iso.s * 1.414213562, ry = radius * Iso.fy * 1.414213562
        var shadow = Path(), crest = Path()
        grid.addRing(&shadow, at: center.shifted(0, grid.pitch), rx: rx, ry: ry, phase: ring)
        grid.addRing(&crest, at: center, rx: rx, ry: ry, phase: ring)
        water.paint(shadow, trench.opacity(alpha * 0.54))
        water.paint(crest, bright.opacity(min(1, alpha * 1.32))) } }
    let ferry = frame.vehicles.ferry
    if !ferry.isHalted, !ferry.isDocked, case let .ferry(ahead, _, _) = ferry.kind {
      let heading = ferry.worldPosition.cityUnit(to: ahead), rear = ferry.worldPosition.cityShift(heading, -1.7)
      let root = Iso.project(rear, Water.surfaceZ), trail = Iso.project(rear.cityShift(heading, -2.5), Water.surfaceZ)
      disturbed(rear, period: 1.55, size: 3.4, strength: 0.8, drift: .init(dx: trail.x - root.x, dy: trail.y - root.y)) }
    if let boat = frame.rowboat {
      let axis = Stack.directions[boat.angle & 15], oar = CGVector(dx: -CGFloat(axis.y), dy: CGFloat(axis.x))
      disturbed(boat.position.cityShift(oar, boat.frame & 4 == 0 ? 0.48 : -0.48), period: 1.42, size: 3.1, strength: 0.91) }
    if let dragon = frame.fantasy.dragon, dragon.z < 34 {
      disturbed(xy(dragon.x, dragon.y), period: 1.29, size: 4.7, strength: dragon.opacity * 0.72) }
    let ufo = frame.ufo
    if ufo.beam > 0.07 { disturbed(ufo.worldCenter, period: 1.62, size: 4.9, strength: Double(ufo.beam)) }
    if let abyss = frame.fantasy.cthulhu, let contact = abyss.water {
      disturbed(contact, period: 2.65, size: 10.8, strength: 0.62 + 0.35 * abyss.rise, clock: abyss.clock) }
    drawRiverReeds(context, pass) }
  private func glints(_ context: inout CanvasInk, time: TimeInterval, visible: CGRect, sample: Day) {
    let grid = Grid.detail
    var shimmer = Path(), sparks = Path()
    for (_, point, glint) in Self.waterStations where visible.contains(point) { guard let glint else { continue }
      let u = reduceMotion ? glint.phase : Motion.cycle(time * 0.64 + glint.phase, period: 1)
      let flare = sin(.pi * u), p = point.shifted(glint.dx * u, glint.dy * u)
      guard flare > 0.23 else { continue }
      let w = glint.width * flare
      shimmer.addRect(grid.rect(p.x - w / 2, p.y, w, grid.pitch))
      if flare > 0.83 {
        sparks.addRect(grid.rect(p.x - w / 4, p.y - grid.pitch, w * 0.48, grid.pitch))
        grid.addCell(&shimmer, at: p.shifted(w * 0.76, grid.pitch)) } }
    context.paint(shimmer, nightified(cityRGB(0xA4D5DC), sample: sample, attenuation: 0.66).opacity(0.48))
    context.paint(sparks, nightified(cityRGB(0xDEF4D9), sample: sample, attenuation: 0.67).opacity(0.76)) }
  nonisolated static let rowboatWorldAnchor: CGPoint = {
    let hash = UInt(bitPattern: cityStableByteHash("rowboat")), s = 0.85 + CGFloat(hash % 5) * 0.008, water = CityScape.riverPoint(s, lateral: (CityScape.riverHalfWidth(s) + CityScape.riverLagoonBulge(s)) * 0.55)
    return xy(water.x, water.y) }()
  nonisolated static let rowboatLoopRadius: CGFloat = 1.1
  private static let riverReeds = CityRiverLife.stations.filter { $0.hash % 6 == 3 }.map { station in
    let side: CGFloat = (station.hash >> 9) % 2 == 0 ? -1 : 1, bulge = side > 0 ? CityScape.riverLagoonBulge(station.s) : 0, inset: CGFloat = side > 0 ? CityShoreline.bevelRun + 0.45 : 0.55
    let world = CityScape.riverPoint(station.s, lateral: side * (CityScape.riverHalfWidth(station.s) + bulge - inset))
    let stems = (0..<4).map { index in
      let hash = UInt(bitPattern: cityStableByteHash("river-life-\(station.index)-reed-\(index)")), spread = (CGFloat((hash >> 4) % 61) / 61 - 0.5) * 0.7, height = 0.6 + CGFloat((hash >> 10) % 41) / 41 * 0.4
      return (point: xy(world.x, world.y + spread), height: height, cattail: hash % 10 < 3)
    }.filter { CityShoreline.isClear(x: $0.point.x, y: $0.point.y, radius: 0.2) }
    return (world: world, stems: stems, phase: Double(station.index) * 0.62) }
  private func drawRiverReeds(_ context: CanvasInk, _ pass: Pass) { let sample = pass.sample, time = pass.time, wind = pass.frame.mood.wind, waterZ = Water.surfaceZ
    func reedInk(_ color: RGB) -> Color { nightified(color, sample: sample, attenuation: 0.8) }
    let reed = reedInk(Paint.spruce).opacity(0.8), cattail = reedInk(RGB.mix(Paint.marigold, Paint.ink, 0.30)), visible = pass.visible.padded(5, 8)
    var stems = Path(), heads = Path()
    for clump in Self.riverReeds { let world = clump.world
      guard visible.contains(Iso.project(world.x, world.y, waterZ)) else { continue }
      let breeze = reduceMotion ? 0.6 : 0.63 + 0.37 * Motion.wave(time, hz: 2.2 / (2 * .pi), phase: clump.phase), lean = CGFloat(0.035 + (0.09 + 0.38 * wind) * breeze)
      for stem in clump.stems { let point = stem.point, height = stem.height, tip = Iso.project(point.x + lean * height, point.y + 0.035 * height, waterZ + height)
        Grid.detail.addLine(&stems, from: Iso.project(point.x, point.y, waterZ), to: tip)
        if stem.cattail { Grid.detail.addLine(&heads, from: tip, to: tip.shifted(0, -1.9)) } } }
    if !stems.isEmpty { context.paint(stems, reed) }
    if !heads.isEmpty { context.paint(heads, cattail) } }
  private func ducks(_ context: inout CanvasInk, _ pass: Pass, in visibleRect: CGRect) {
    let unit = CityRiverLife.unit
    let wakeColor = RGB.mix(Paint.water, Paint.paper, 0.5).color, duckSize = Units.Watercraft.duck, tail = duckSize.length / 2
    let detail = pass.field.detail
    guard detail.style(height: duckSize.height) != .hidden else { return }
    for (duck, pose) in pass.frame.wildlife.ducks.enumerated() {
      let world = pose.center, run = pose.run, bob = pose.bob, z = pose.z
      guard !CityRiverLife.isNearBridge(x: world.x, y: world.y), staticPaths.canyon?.bay.crossing(at: world) == nil else { continue }
      let point = Iso.project(world.x, world.y, z)
      guard visibleRect.contains(point) else { continue }
      if detail.style(height: duckSize.height, seed: duck) == .mark {
        let pitch = detail.pitch
        context.paint(region(point.x - pitch, point.y - pitch, pitch * 2, pitch), pass.field.sky.surface(Paint.paper, 1).color.opacity(detail.opacity(height: duckSize.height, seed: duck)))
        continue
      }
      let aheadWorld = pose.ahead, behindWorld = pose.behind, ahead = Iso.project(aheadWorld, z), behind = Iso.project(behindWorld, z)
      let rawDir = xy(ahead.x - behind.x, ahead.y - behind.y), dirLen = (rawDir.x * rawDir.x + rawDir.y * rawDir.y).squareRoot()
      guard dirLen > 0.001 else { continue }
      let dir = xy(rawDir.x / dirLen, rawDir.y / dirLen), perp = xy(-dir.y, dir.x), rear = xy(point.x - dir.x * tail * unit, point.y - dir.y * tail * unit), wakeRun = 1 + run * 1.4
      for sign in [-1, 1] as [CGFloat] { func edge(_ distance: CGFloat, _ spread: CGFloat, _ speed: CGFloat = 1) -> CGPoint {
          xy(rear.x - dir.x * distance * unit * speed + perp.x * sign * spread * unit, rear.y - dir.y * distance * unit * speed + perp.y * sign * spread * unit) }
        let mid = edge(0.25, 0.07), tip = edge(0.5, 0.18, wakeRun)
        context.pixels(wakeColor.opacity(0.5)) { Grid.detail.addLine(&$0, from: rear, to: mid) }
        context.pixels(wakeColor.opacity(0.2)) { Grid.detail.addLine(&$0, from: mid, to: tip) } }
      let heading = atan2(aheadWorld.y - behindWorld.y, aheadWorld.x - behindWorld.x), angle = bearing(heading)
      let anchor = Iso.project(world.x, world.y, z + bob), drake = duck.isMultiple(of: 2)
      decal(context, drake ? "river.duck.drake" : "river.duck.hen", anchor, z: z + bob, angle: angle) { CityVoxelWatercraft.duck(drake: drake) }
      if let hitSink = pass.sink { let size = hypot(duckSize.length, duckSize.width) / 2, at = Anchor3D(world, z + bob)
        hitSink.record(.init("river-duck-\(duck)", at, box: at.footprint(size, duckSize.height), target: .duck(duck), radius: 5)) } } } }
// MARK: - Bank profile and clipping
enum CityWaterline { static let surfaceZ: CGFloat = -0.55, turfZ: CGFloat = -0.12, clayZ: CGFloat = -0.36
  static var screenDrop: CGFloat { -surfaceZ * Iso.fz } }
extension CityRenderer {
  /// Sweep the river upward by the object height to clip against the near bank.
  func waterlineVisibleRegion(height: CGFloat) -> Path { let rise = (height - Water.surfaceZ) * Iso.fz, steps = max(1, Int((rise / 1.5).rounded(.up)))
    var region = Path()
    for step in 0...steps { region.addPath(CityShoreline.rockyOpening.offsetBy(dx: 0, dy: -rise * CGFloat(step) / CGFloat(steps))) }
    return region }
  private func tractorVortex(_ context: inout CanvasInk, _ event: Director.UFOEvent, _ pass: Pass) {
    let foot = Anchor3D(event.x, event.y, scape.groundZ(x: event.x, y: event.y) + 0.04)
    let crown = Anchor3D(event.x, event.y, max(foot.z + 1, Aerial.ufoBox(event).minZ))
    let clock = reduceMotion ? 1.3 : pass.time, strength = Double(event.beam), stage = Motion.cycle(clock * 0.28, period: 1), azimuth = clock * 2.7
    let plume = VolumetricPlume(clock, pass.field.mood.wind)
    Grid.wash(&context, at: foot.projected, rx: 17, ry: 10, color: event.tint.pigment.color.opacity(strength * 0.36))
    let w = Aerial.beamRadius * 1.414 * Iso.s, tint = event.tint.pigment.color, from = crown.projected, to = foot.projected
    for (k, color, bands) in [(1.0, tint, [0.30, 0.24, 0.18, 0.12]), (0.42, FX.color(0xB4FFDD), [0.34, 0.26, 0.18, 0.10])] { Grid.effect.fillShaft(&context, from: from, to: to, near: .init(dx: 0.55 * w * k, dy: 0), far: .init(dx: w * k, dy: 0), color: color, bands: bands.map { $0 * strength }) }
    plume.stream(context, foot.xyz, crown.xyz, strength: strength * 0.64, scale: pass.field.detail.density, radius: 0.7 * Aerial.beamRadius)
    let payload = Anchor3D(event.x + cos(azimuth) * 0.65, event.y + sin(azimuth) * 0.65, foot.z + (crown.z - foot.z) * stage)
    let alpha = strength * min(1, stage * 12, (1 - stage) * 12)
    guard alpha > 0.015 else { return }
    decal(context.shaded(alpha), "ufo.tractor.crystal", payload.projected, z: payload.z, angle: bearing(azimuth), scale: Units.tractorCrystalScale) { Self.tractorCrystal() } }
  private func saucerLights(_ context: inout CanvasInk, event: Director.UFOEvent, beat: Double, sample: Day) {
    let phase = Aerial.ufoFrame(at: beat, reduceMotion: reduceMotion), origin = Iso.project(event.x, event.y, event.altitude)
    decal(context, "ufo-voxel-beacons-\(phase)", origin, z: event.altitude, scale: Aerial.ufoScale) { Aerial.ufoBeacons(frame: phase) }
    let nightGlow = Curve.ss(0.24, 0.82, sample.night), tinted = context.shaded(0.70 + 0.14 * nightGlow)
    decal(tinted, "ufo-voxel-canopy", origin, z: event.altitude, scale: Aerial.ufoScale, build: Aerial.ufoCanopy)
    guard nightGlow > 0 else { return }
    var glow = context.brightened
    Grid.wash(&glow, at: Iso.project(event.x, event.y, event.altitude + Aerial.ufoWorld(65)), rx: 12, ry: 10, color: tint(0.23, 0.81, 0.94).opacity(0.31 * nightGlow))
    let beaconZ = event.altitude + Aerial.ufoWorld(Aerial.ufoBeaconZ)
    for (index, socket) in Aerial.ufoSockets.enumerated() where socket.x + socket.y >= 0 {
      let center = Iso.project(event.x + Aerial.ufoWorld(socket.x), event.y + Aerial.ufoWorld(socket.y), beaconZ)
      let pigment = index.isMultiple(of: 2) ? Director.UFOBeamTint.cyan : .amber, pulse = Double(Aerial.beaconPulse(index, frame: phase)) / 255
      Grid.wash(&glow, at: center, rx: 2.8, ry: 2.2, color: pigment.pigment.color.opacity((0.18 + 0.44 * pulse) * nightGlow)) } }
  static func balloonAnchor(model: CityWorldDirector.Balloon, bounds: CGRect) -> CityWorldAnchor { let progress = (model.x + 10) / 180
    return .init(x: bounds.minX + (0.12 + 0.76 * progress) * bounds.width, y: bounds.minY + (0.78 - 0.56 * progress) * bounds.height + model.sway * 1.8, z: model.z + model.bob + 2.2 - 5 * 1.45) }
  private func balloonEffects(_ context: inout CanvasInk, balloon: Director.Balloon, anchor: Anchor3D, beat: Double, sample: Day) {
    let glow = Curve.ss(0.22, 0.70, sample.night) * (0.30 + 0.24 * balloon.burner), burner = anchor.above(Aerial.world(Aerial.balloonBurnerZ))
    if glow > 0 { Grid.wash(&context, at: burner, rx: 4.5, ry: 6.5, color: tint(1, 0.65, 0.28).opacity(glow)) }
    let basket = anchor.above(Aerial.world(12)), grid = Grid.detail
    if let progress = balloon.burnerProgress { let t = reduceMotion ? 0.45 : progress, lift = sin(t * .pi)
      for index in 0..<9 { let fraction = Double(index) / 8, x = basket.x + CGFloat((fraction - 0.5) * t * 46 + balloon.wind * t * 15 + sin(fraction * 20 + t * 15) * 3)
        let y = basket.y + CGFloat(t * t * (14 + 20 * fraction) - lift * 8), color = index.isMultiple(of: 2) ? Paint.coral : Paint.marigold
        context.paint(grid.rect(x, y, grid.pitch * 3, grid.pitch * 2), color.color.opacity(lift * 0.95)) } }
    guard balloon.celebration > 0.01 else { return }
    let hz = 2.1 * (1 + balloon.wind) / (2 * .pi), tints = [Paint.coral, Paint.marigold, Paint.spruce, Paint.lavender, Paint.water]
    func pennant(_ index: CGFloat) -> CGPoint { let t = index / CGFloat(tints.count), flutter = CGFloat(Motion.wave(beat, hz: hz, phase: Double(index) * 0.9)) * (0.8 + 2.5 * balloon.wind) * t
      return .init(x: basket.x - t * (24 + 13 * balloon.wind), y: basket.y + 2 + t * (8.5 - 4.5 * balloon.wind) + flutter) }
    context.pixels(nightified(Paint.ink, sample: sample).opacity(0.55 * balloon.celebration)) { grid.addPolyline(&$0, (0...tints.count).map { pennant(CGFloat($0)) }) }
    for (index, tint) in tints.enumerated() { let p = pennant(CGFloat(index) + 0.5), tip = xy(p.x, p.y + 4.2)
      context.pixels(nightified(tint, sample: sample).opacity(0.92 * balloon.celebration)) { grid.addWedge(&$0, xy(p.x - 2.2, p.y), xy(p.x + 2.2, p.y), tip, tip) } } }
  nonisolated static let festivalPoleHeight: CGFloat = 2.3, festivalSag: CGFloat = 0.42, festivalNightThreshold = 0.25, festivalPoleInset: CGFloat = 0.28
  nonisolated static func festivalSpans(for plot: CityPlot) -> [(a: CGPoint, b: CGPoint, closes: Bool)] {
    let inset = festivalPoleInset, left = plot.x + inset, right = plot.x + plot.w - inset
    let back = plot.y + inset, front = plot.y + plot.d - inset, corner = xy(right, front), frontMiddle = xy((left + right) / 2, front), sideMiddle = xy(right, (back + front) / 2)
    return [(xy(left, front), frontMiddle, false), (frontMiddle, corner, true), (xy(right, back), sideMiddle, false), (sideMiddle, corner, false)] }
  private func festivals(_ plots: [CityPlot], _ strengths: [String: Double], night: Double, _ paint: (CityPlot, Double) -> Void) {
    guard night > Self.festivalNightThreshold, !strengths.isEmpty else { return }
    for plot in plots where !plot.isCivic && !power.brownout(plot.id) { guard let strength = strengths[plot.id] else { continue }
      let glow = Curve.unit(strength) * Curve.unit((night - Self.festivalNightThreshold) / 0.2)
      if glow > 0.01 { paint(plot, glow) } } }
  private func enqueueFestivalLights(_ pass: Pass, into queue: inout DrawQueue) { guard pass.opacity > 0 else { return }
    let plan = pass.plan, plotZ = Units.plotSlabHeight, top = plotZ + Self.festivalPoleHeight, celebration = pass.frame.directives.celebrationPulse, beat = reduceMotion || celebration == 0 ? 0 : pass.time * 6.5
    festivals(plan.visiblePlots, pass.frame.festivalLights, night: pass.sample.night) { plot, glow in let seed = Int(CityRandom.stringHash(plot.id) % 2)
      for (index, span) in Self.festivalSpans(for: plot).enumerated() {
        let box = CGRect.citySpan(span.a, span.b).cityInset(-0.12).cityBox(plotZ, top + 0.2), bounds = box.projectedBounds.cityInset(-2)
        guard plan.visibleRect.intersects(bounds) else { continue }
        let phase = beat + Double(seed + index) * 1.6, twinkle = celebration == 0 ? 0 : celebration * (0.5 + 0.5 * sin(phase))
        let length = Units.texels(abs(span.b.x - span.a.x) + abs(span.b.y - span.a.y)), angle = span.a.x == span.b.x ? 4 : 0
        let phaseIndex = (seed + index) & 1, amber = Int((glow * (1 - 0.35 * twinkle) * 4).rounded()), gold = Int((min(1, glow * (1 + 0.45 * twinkle)) * 4).rounded())
        let key = "festival:\(length):\(span.closes):\(phaseIndex):\(amber):\(gold)", model = Model(key) { Self.festivalSpan(length: length, closes: span.closes, phase: phaseIndex, amber: amber, gold: gold) }
        pass.sprites.put(&queue, Entity("festival-\(plot.id)-\(index)", .init(span.a, plotZ), box: box, visual: bounds), model, angle: angle, nearby: false, opacity: pass.opacity, casts: false) } }
  }
  func gatherFestivalLights(into field: CityVoxelFrame, plan: CityRenderPlan) { let detail = field.detail.fittings
    guard detail > 0 else { return }
    festivals(plan.lightPlots, field.festivalLights, night: field.sample.night) { plot, glow in
      let z = Float(Units.plotSlabHeight + Self.festivalPoleHeight - Self.festivalSag), inset = Self.festivalPoleInset, intensity = Float(detail * glow * (0.85 + 0.30 * field.directives.celebrationPulse))
      field.add(.world(SIMD3(Float(plot.x + plot.w / 2), Float(plot.y + plot.d - inset), z), 0xffc46a, 3.6, intensity))
      field.add(.world(SIMD3(Float(plot.x + plot.w - inset), Float(plot.y + plot.d / 2), z), 0xffc46a, 3.6, intensity)) } }
  nonisolated private static let festivalPost: [CityVoxelStack.Block] = { let top = Units.texels(festivalPoleHeight)
    return [.init(-3, -3, 0, 6, 6, top + 2, 0x885942, .wood), .init(-4, -4, 0, 8, 8, 6, 0x554C48, .metal),
        .init(-3, 2, 6, 1, 1, top - 8, 0xA47750, .wood), .init(-3, -3, top - 2, 6, 6, 3, 0x715845, .metal), .init(-3, -3, top + 2, 6, 6, 2, 0xC59156, .wood)] }()
  nonisolated static func festivalSpan(length: Int, closes: Bool, phase: Int, amber: Int, gold: Int) -> CityVoxelStack {
    var stack = Stack()
    let top = Units.texels(festivalPoleHeight), sag = Units.texels(festivalSag)
    stack.stamp(festivalPost)
    if closes { stack.stamp(festivalPost, x: length) }
    func height(_ x: Int) -> Int { let t = Double(x) / Double(length)
      return top - 2 * Int((Double(sag * 2) * t * (1 - t)).rounded()) }
    var start = 0
    while start < length { let z = height(start)
      var end = start + 1
      while end < length && height(end) == z { end += 1 }
      stack.box(start, -1, z - 1, end - start + (end < length ? 1 : 0), 2, 3, 0x41363A, material: .metal)
      start = end }
    let count = max(2, length / Units.texels(0.42))
    for index in 1..<count { let x = length * index / count, z = height(x), warm = (index + phase).isMultiple(of: 2), emission = UInt8((warm ? amber : gold) * 255 / 4)
      stack.box(x - 1, -1, z - 4, 2, 2, 4, 0x675044, material: .metal)
      stack.box(x - 3, -3, z - 8, 6, 6, 4, warm ? 0xFFAF45 : 0xFFDA74, material: .glass, emission: emission)
      stack.box(x - 2, -2, z - 10, 4, 4, 2, warm ? 0xFFC877 : 0xFFF4BB, material: .glass, emission: emission) }
    return stack }
  static let cafeCandleNight = 0.35, fountainGlowNight = 0.3, fountainShadowKey = "prop.fountain.voxel.0"
  private static func fountainFrame(beat: Double, speed: Double, phase: Double, reduceMotion: Bool) -> Int { guard !reduceMotion else { return 0 }
    return Int(Motion.cycle(beat * 3 * speed + phase * 4, period: Double(Props.fountainFrames))) }
  static func cartAngle(plazaIndex: Int) -> Int { plazaIndex.isMultiple(of: 2) ? 0 : 4 }
  private static func fountain(_ frame: Int, lit: Bool = false, pressure: Int = 2, water: Bool = true) -> Model {
    guard water else { return .init("prop.fountain.dry") { Props.fountain(frame: 0, waterOn: false) } }
    let key = frame == 0 && !lit && pressure == 2 ? fountainShadowKey : "prop.fountain.voxel.\(frame).\(pressure)\(lit ? ".lit" : "")"
    return .init(key) { Props.fountain(frame: frame, glow: lit ? 235 : 0, pressure: pressure) } }
  private static func cart(_ frame: Int, bounce: Int = 0, lit: Bool = false) -> Model {
    Model("prop.cart.voxel.\(frame).\(bounce)\(lit ? ".lit" : "")") { Props.vendorCart(frame: frame, lantern: lit ? 240 : 0, bounce: bounce) } }
  func gatherLeisureLights(into field: CityVoxelFrame, visible: CGRect, plan: CityRenderPlan) {
    let night = field.sample.night
    plazaFixtures(in: visible, plots: plan.lightPlots, court: field.directives.fantasy.yellowKing?.footprint,
                  carts: night >= Self.cafeCandleNight) { index, fixture, point, _ in let z = point.z
      switch fixture.kind {
      case .fountain: field.add(.world(world(point.x, point.y, z + Props.fountainLightHeight), Props.fountainLightColor, 4.2, 1.35))
      case .cart:
        let facing = Double(Self.cartAngle(plazaIndex: index)) * .pi / 8, reach = Units.world(12) + Units.world(1) / 2, x = point.x - CGFloat(sin(facing)) * reach, y = point.y + CGFloat(cos(facing)) * reach
        field.add(.world(world(x, y, z + Props.cartLanternHeight), 0xFFB860, 3.4, 1.25)) } }
    if night >= Self.cafeCandleNight { cafes(in: visible, lift: 0) { _, table, _, baseZ in
        guard !ruinClearsLeisure(at: table) else { return }
        let flame = baseZ + Fixture.bistroTable.height - Units.world(1) / 2
        field.add(.world(world(table.x, table.y + Units.world(2), flame), 0xFFB45E, 2.6, 1.05)) } }
    for socket in Bridge.lampSockets where visible.contains(Iso.project(CGFloat(socket.x), CGFloat(socket.y), CGFloat(socket.z))) {
      if let source = lampFixture(at: CGPoint(city: socket), baseZ: Float(Bridge.lampBaseZ))?.source() { field.add(source) } }
    gatherWaterfrontLights(into: field, visible: visible) }
  // MARK: Voxel stone bridge
  // Keep moving headlights out of the long bridge raster stamps.
  private func bridgeLampLights(pivot: SIMD3<Float>) -> [CityPixelLight] {
    Bridge.lampSockets.compactMap { lampFixture(at: CGPoint(city: $0), baseZ: Float(Bridge.lampBaseZ))?.source(relativeTo: pivot, scale: CityScale.bridgeScale) } }
  // Clip the whole cast to both banks, not the deck footprint.
  private func drawBridgeWaterCast(context: inout CityInk, visible: CGRect, lighting: Light) {
    guard lighting.shadowOpacity > 0 else { return }
    let deck = Bridge.deck, waterZ = Water.surfaceZ, margin = CityLighting.castShadowMargin(height: Bridge.lampBaseZ + Fixture.streetLamp.height - waterZ)
    guard visible.expanded(margin).intersects(CityBridgeArtwork.hull.boundingRect) else { return }
    var water = context.clipped(staticPaths.river).shaded(lighting.shadowOpacity)
    water.clip(to: staticPaths.river.offsetBy(dx: 0, dy: Water.screenDrop))
    drawVoxelShadow(context: &water, key: "prop.bridge.water", at: Iso.project(deck.midX, deck.midY, waterZ),
                    layer: .opaqueCast, minimumStride: Int(Bridge.modelScale), build: Props.bridgeWaterCaster) }
  private static let bridgeSpanBounds = CityBridgeArtwork.approaches.reduce(CityBridgeArtwork.hull.boundingRect) {
    $0.union($1.surface.boundingRect).union($1.riser.boundingRect) }.cityInset(-4)
  func drawBridgeApproaches(context: inout CityInk, visibleRect: CGRect) {
    guard let voxelFrame, visibleRect.intersects(Self.bridgeSpanBounds) else { return }
    let sky = voxelFrame.sky, asphalt = sky.surface(cityRGB(0x54585E)), stone = sky.surface(cityRGB(0x776F63))
    func vein(_ color: RGB) -> Color {
      (voxelFrame.directives.shroud ? RGB.mix(color, sky.mist, 0.90) : color).color }
    for (ramp, bands) in zip(CityBridgeArtwork.approaches, Self.bridgePaving) {
      context.paint(ramp.riser, vein(sky.surface(cityRGB(0x655E55))))
      for (index, band) in bands.enumerated() {
        let t = Double(index + 1) / Double(bands.count)
        context.paint(band, vein(RGB.mix(asphalt, stone, max(0, (t - 0.3) / 0.7))).opacity(min(1, t / 0.3))) }
    }
  }
  private static let bridgePaving: [[Path]] = CityBridgeArtwork.approaches.map { ramp in
    let grid = Grid.detail, bounds = ramp.surface.boundingRect
    let dx = ramp.stone.x - ramp.street.x, dy = ramp.stone.y - ramp.street.y, square = dx * dx + dy * dy
    var bands = [Path](repeating: Path(), count: 12)
    for y in Int(floor(bounds.minY / grid.pitch))..<Int(ceil(bounds.maxY / grid.pitch)) {
      for x in Int(floor(bounds.minX / grid.pitch))..<Int(ceil(bounds.maxX / grid.pitch)) {
        let p = xy((CGFloat(x) + 0.5) * grid.pitch, (CGFloat(y) + 0.5) * grid.pitch)
        guard ramp.surface.contains(p) else { continue }
        let t = ((p.x - ramp.street.x) * dx + (p.y - ramp.street.y) * dy) / square
        let rank = ((x ^ y) & 1) * 2 + (y & 1)
        let band = Int(floor(t * CGFloat(bands.count) + (CGFloat(rank) + 0.5) / 4))
        if band > 0 { grid.addCell(&bands[min(band, bands.count) - 1], at: p) }
      }
    }
    return bands
  }
  private static let bridgeSections: [Stack] = {
    let bridge = Props.bridgeSpan(aboveWaterOnly: true), half = Float(Bridge.deck.height * CityScale.density(CityScale.bridgeScale) / 2).rounded()
    return (0..<6).map { i in
      bridge.section(fromY: -half + (2 * half * Float(i) / 6).rounded(), toY: -half + (2 * half * Float(i + 1) / 6).rounded())
    }
  }()
  func enqueueBridgeDeck(queue: inout CityLiveQueue, visibleRect: CGRect) {
    guard let voxelFrame, visibleRect.intersects(Self.bridgeSpanBounds) else { return }
    let deck = Bridge.deck, z = Water.surfaceZ, root = deck.cityCenter, point = Iso.project(root, z), lights = bridgeLampLights(pivot: world(root.x, root.y, z))
    let shadows = queue.shadows, field = voxelFrame.directives.world.field
    let spans = field.bridgeSag.map { Int(($0 / 0.12).rounded()) }
    let pitch = Float(deck.height * CityScale.density(CityScale.bridgeScale)) / Float(max(1, spans.count))
    let sagKey = spans.contains(where: { $0 != 0 }) ? ".\(spans)" : ""
    func support(_ p: CGPoint) -> CGFloat { CGFloat(field.bridgeSurface(p) ?? Locomotion.bridgeSupport(p)) }
    for (i, section) in Self.bridgeSections.enumerated() {
      guard visibleRect.intersects(section.worldBox(at: root, z: z, scale: Bridge.modelScale).projectedBounds.padded(0, 24)) else { continue }
      let mesh = section.saggingBridge(spans, pitch: pitch), box = mesh.worldBox(at: root, z: z, scale: Bridge.modelScale)
      let p = box.footprint.cityCenter, floor = support(p), tag = "bridge-deck-\(i)"
      let r = box.footprint.intersection(deck)
      let top = cityClosedPath([xy(r.minX, r.minY), xy(r.maxX, r.minY), xy(r.maxX, r.maxY), xy(r.minX, r.maxY)].map { Iso.project($0, support($0)) })
      var sectionEntity = Entity(tag, .init(p, floor), box: box)
      sectionEntity.bridge = .deck
      queue.enqueue(sectionEntity) { ink in
        drawVoxel(context: &ink, key: tag + sagKey, at: point, surfaceZ: z, scale: Bridge.modelScale, extraLights: lights, nearbyLights: false) { mesh }
        var receiver = ink.clipped(top)
        voxelFrame.drawPools(context: &receiver, receiver: .init(footprint: r, elevation: floor, material: .deck)) {
          shadows.drawSurface(CityBridgeArtwork.receiverID, in: &$0) }
      } }
  }
  // Parapets and lamps sort against both traffic and the ferry.
  func enqueueVoxelBridge(queue: inout CityLiveQueue, visibleRect: CGRect) { guard let voxelFrame else { return }
    let sprites = Sprites(field: voxelFrame, lighting: nil, sink: nil), deck = Bridge.deck, pd = Bridge.parapetDepth, waterZ = Water.surfaceZ, capZ = Bridge.lampBaseZ
    let lamp = Fixture.streetLamp
    for (index, cx) in [deck.minX - pd / 2, Bridge.faceX - pd / 2].enumerated() {
      let run = CityBridgeArtwork.parapetSpan, lip = pd / 2 + 2 / CityScale.density(CityScale.bridgeScale)
      let box = WorldBox(minX: cx - lip, maxX: cx + lip, minY: run.lowerBound, maxY: run.upperBound, minZ: Bridge.sillZ, maxZ: capZ), bounds = box.projectedBounds.cityInset(-5)
      if visibleRect.intersects(bounds) { let foot = Iso.project(cx, deck.midY, waterZ), lights = bridgeLampLights(pivot: world(cx, deck.midY, waterZ))
        let entity = Entity("bridge-parapet-\(index)", .init(cx, deck.midY, Bridge.deckCrownZ), box: box, bounds: bounds, visual: bounds)
        sprites.put(&queue, entity, .init("prop.bridge.parapet", Props.bridgeParapet), at: foot, z: waterZ, scale: CityBridge.modelScale, nearby: false, lights: lights) }
      let socket = Bridge.lampSockets[index], lx = CGFloat(socket.x), ly = CGFloat(socket.y)
      let lampBox = WorldBox.around(x: lx, y: ly, radius: lamp.width / 2, z0: capZ, z1: capZ + lamp.height), lampBounds = lampBox.projectedBounds.cityInset(-5)
      guard visibleRect.intersects(lampBounds) else { continue }
      let entity = Entity("bridge-lamp-\(index)", .init(lx, ly, capZ), box: lampBox, bounds: lampBounds, visual: lampBounds)
      if let fixture = lantern(at: xy(lx, ly), lighting: voxelFrame.lighting, baseZ: Float(capZ)) {
        sprites.put(&queue, entity, fixture.model, angle: fixture.angle, after: fixture.sparks) } } } }
// Keep reusable geometry separate from the larger raster cache.
private final class CityStackLibrary {
  private static let _shared = CityRasterLocal<CityStackLibrary> { CityStackLibrary() }
  static var shared: CityStackLibrary { _shared.value }
  final class Model { let stack: Stack
    init(_ stack: Stack) { self.stack = stack } }
  typealias Stamp = CityVoxelCache.Stamp
  private let models = Retained<NSString, Model>(limit: 384)
  private struct ShadowKey: Hashable { let model: String, angle, stride, elevation: Int, layer: Stack.ShadowLayer, lighting: CityLighting.GeometryKey }
  private var shadows = CityVoxelCache.CostCache<ShadowKey, Stamp>(byteLimit: 96 << 20, countLimit: 1536)
  private struct PlacementKey: Hashable { let asset: String, angle, stride: Int, modelScale: Float, groundX, groundY, zBucket, timeBucket: Int, grade: Grade, peak, flash, snow: UInt8, fogDatum: Int?, smoke: UInt8 }
  private struct Receiver: Equatable { let revision: UInt64, pivot: SIMD3<Float>, center: SIMD2<Float>, extent: Float, localIntensity: Float }
  private final class Placement { weak var stamp: Stamp?
    var zRange: ClosedRange<Float>?, receiver: Receiver?, relit: Double?
    var emission = RoomEmissionMask.empty, extraLights: [CityPixelLight] = [] }
  // The shaded cache owns the stamp; aliases retain only the last verified inputs.
  private var recent = CityVoxelCache.CostCache<PlacementKey, Placement>(byteLimit: 3 << 20, countLimit: 8192)
  private static let placementCost = MemoryLayout<PlacementKey>.stride + MemoryLayout<Receiver>.stride + MemoryLayout<RoomEmissionMask>.stride + 64
  private init() {}
  var misses: [String: Int] { ["shaded": CityVoxelCache.shared.shadedMisses, "shadow": shadows.misses, "placement": recent.misses] }
  func model(_ key: String, build: () -> Stack) -> Stack { models.cached(key as NSString) { Model(build()) }.stack }
  func shadow(key: String, angle: Int, lighting: Light, stride: Int, elevation: Int, layer: Stack.ShadowLayer, modelKey: String?, build: () -> Stack) -> Stamp? {
    let g = lighting.geometryKey, contact = layer == .contact
    let keyLighting = CityLighting.GeometryKey(shadowXQuarterUnits: contact ? 0 : g.shadowXQuarterUnits, shadowYQuarterUnits: contact ? 0 : g.shadowYQuarterUnits,
      castAlpha: layer == .combined ? g.castAlpha : 0, contactAlpha: contact || layer == .combined ? g.contactAlpha : 0)
    let id = ShadowKey(model: key, angle: angle & 15, stride: stride, elevation: elevation, layer: layer, lighting: keyLighting)
    if let hit = shadows.value(for: id) { return hit }
    guard let projection = model(modelKey ?? key, build: build).shadow(lighting: lighting, angle: angle, stride: stride, elevation: elevation, layer: layer) else { return nil }
    let result = Stamp(image: projection.image, anchor: projection.anchor, stride: stride)
    shadows.insert(result, for: id, cost: result.byteCost)
    return result }
  /// Freeze local lights while panning; room occupancy remains live.
  func sprite(key: String, angle: Int, origin: CGPoint, surfaceZ: CGFloat, frame: Frame, lightCenter: CGPoint?, scale: CGFloat, extraLights: [CityPixelLight], nearbyLights: Bool,
        emission: RoomEmissionMask, snow: UInt8 = 0, build: () -> Stack) -> Stamp {
    let stride = frame.stride(for: scale), modelScale = Float(scale), shroud = frame.directives.shroud
    let offset = Stack.heroLightOffset, elevation = surfaceZ + offset.worldZ
    let x = origin.x + offset.projected.x, y = origin.y + offset.projected.y, pivot = xy(x, y - offset.worldZ * Iso.fz)
    let fog = shroud ? Int((elevation * 2).rounded()) : nil, smoke = frame.smoke(at: pivot, surfaceZ: elevation)
    var refining = false
    func shade(_ lights: [CityPixelLight]) -> Stamp {
      CityVoxelCache.shared.sprite(key: key, angle: angle, sample: frame.sample, lights: lights, grade: frame.grade,
        flash: frame.flash, snow: snow, peak: frame.peak, modelScale: modelScale, stride: stride, emission: emission,
        fogDatum: fog, smoke: smoke, extraLights: extraLights, stack: { model(key, build: build) }, onProxy: { refining = true }) {
          model(key, build: build).rasterize(angle: angle, stride: stride, modelScale: max(1, modelScale)) } }
    guard nearbyLights, frame.hasSurfaceLights else { return shade([]) }
    let zBucket = Int((elevation * Units.groundTexelsPerWorldUnit).rounded()), id = PlacementKey(asset: key, angle: angle & 15, stride: stride, modelScale: modelScale, groundX: Int(x),
               groundY: Int(y + surfaceZ * Iso.fz), zBucket: zBucket, timeBucket: CityPixelLighting.Sky.epoch(frame.sample), grade: frame.grade, peak: frame.peak, flash: frame.flash, snow: snow, fogDatum: fog, smoke: smoke)
    let previous = recent.value(for: id), placement = previous ?? Placement(), cache = CityVoxelCache.shared
    let reusable = placement.emission == emission && placement.extraLights == extraLights ? placement.stamp : nil
    // Stagger nearby light updates only; changes to emission, weather, smoke or sun are immediate.
    let bucket = floor(frame.time * (stride > 1 ? 3 : 4) + Double((id.groundX &* 37 ^ id.groundY &* 11) & 63) / 64)
    if let reusable, frame.interacting || (reusable.byteCost > 65536 / (stride * stride) && placement.relit == bucket), cache.keepAlive(reusable) { return reusable }
    let center = lightCenter.map { xy($0.x + offset.projected.x, $0.y + offset.projected.y) }, maxExtent = Frame.maximumReceiverExtent
    let extent = center.map { point in
      let dx = (point.x - x) / Iso.s, dy = (point.y - y) / Iso.fy
      return min(maxExtent, Float(hypot(dx, dy) * 0.70711) + 0.35) } ?? min(maxExtent, 1.8 * max(1, modelScale))
    let query = frame.lightQuery(at: pivot, surfaceZ: elevation, around: center)
    let receiver = query.map { Receiver(revision: $0.revision, pivot: $0.pivot, center: $0.center, extent: extent, localIntensity: Float(frame.localIntensity)) }
    placement.relit = bucket // An unchanged receiver still consumes its refresh slot.
    if let reusable, placement.receiver == receiver, cache.keepAlive(reusable) { return reusable }
    var lights: [CityPixelLight] = []
    if let query { if placement.zRange == nil {
        let height = model(key, build: build).heightRange, unit = modelScale / Float(Units.groundTexelsPerWorldUnit)
        placement.zRange = (height.lowerBound * unit)...(height.upperBound * unit) }
      if let range = placement.zRange { lights = frame.lights(query, extent: extent, zRange: range) } }
    let stamp = shade(lights), extraCountChanged = placement.extraLights.count != extraLights.count
    // A temporary pitch must not become a permanent receiver-cache hit.
    if refining { placement.stamp = nil; return stamp }
    (placement.stamp, placement.receiver, placement.emission, placement.extraLights) = (stamp, receiver, emission, extraLights)
    if previous == nil || extraCountChanged { recent.insert(placement, for: id, cost: Self.placementCost + extraLights.count * MemoryLayout<CityPixelLight>.stride) }
    return stamp }
}
extension CityRenderer {
  static var voxelCacheMisses: [String: Int] { CityStackLibrary.shared.misses }
  // Keep immediate, queued and batched models lazy until a stamp misses.
  fileprivate struct Stamp {
    typealias Pick = (CityVoxelCache.Stamp) -> Void
    let key: String, point: CGPoint, angle: Int, scale: CGFloat, frame: Frame?
    init(_ key: String, _ point: CGPoint, _ angle: Int, _ scale: CGFloat, _ frame: Frame?) { (self.key, self.point, self.angle, self.scale, self.frame) = (key, point, angle, scale, frame) }
    func cast(in ink: CanvasInk, lighting: Light, elevation: Int = 0, layer: Stack.ShadowLayer = .combined, minimumStride: Int = 1, modelKey: String? = nil, visible: CGRect? = nil, build: () -> Stack) {
      if (layer == .opaqueCast || layer == .waterCast) && lighting.geometryKey.castAlpha == 0 { return }
      let stride = max(minimumStride, frame?.stride(for: scale) ?? 1)
      let shade = CityStackLibrary.shared.shadow(key: key, angle: angle, lighting: lighting, stride: stride, elevation: elevation, layer: layer, modelKey: modelKey, build: build)
      shade?.draw(in: ink, at: point, scale: scale, frame: frame, visibleRect: visible) }
    func paint(in ink: CanvasInk, z: CGFloat, center: CGPoint?, lights: [CityPixelLight], nearby: Bool, emission: RoomEmissionMask = .empty, snow: UInt8 = 0, pick: Pick?, build: () -> Stack) {
      guard let frame else { return }
      let sprite = CityStackLibrary.shared.sprite(key: key, angle: angle, origin: point, surfaceZ: z,
        frame: frame, lightCenter: center, scale: scale, extraLights: lights, nearbyLights: nearby, emission: emission, snow: snow, build: build)
      sprite.draw(in: ink, at: point, scale: scale, frame: frame)
      pick?(sprite) }
    func pick(_ sink: HitSink?, _ hit: Entity?) -> Pick? { guard let sink, let hit else { return nil }
      return { [point, scale] sprite in let visual = Iso.bounds(sprite.silhouette, at: point, scale: scale)
        sink.record(.init(hit.id, hit.anchor, hit.layer, box: hit.box, order: hit.sortKey, bounds: hit.depthBounds, visual: visual, target: hit.hitTarget, radius: hit.minimumHitRadius),
              stamp: sprite) } } }
  func drawVoxelShadow(context: inout CityInk, key: String, at origin: CGPoint, angle: Int = 0, scale: CGFloat = 1, elevation: Int = 0, layer: CityVoxelStack.ShadowLayer = .combined,
             minimumStride: Int = 1, modelKey: String? = nil, visibleRect: CGRect? = nil, build: () -> CityVoxelStack) {
    guard let lighting = shadowLighting ?? voxelFrame?.lighting else { return }
    Stamp(key, origin, angle, scale, voxelFrame).cast(in: context, lighting: lighting, elevation: elevation, layer: layer, minimumStride: minimumStride, modelKey: modelKey, visible: visibleRect, build: build)
  }
  private func decal(_ ink: CanvasInk, _ key: String, _ pivot: CGPoint, z: CGFloat = 0, angle: Int = 0, scale: CGFloat = 1, snow: UInt8 = 0, build: () -> Stack) { var layer = ink
    drawVoxel(context: &layer, key: key, at: pivot, angle: angle, surfaceZ: z, scale: scale, nearbyLights: false, snow: snow, build: build) }
  func drawVoxel(context: inout CityInk, key: String, at origin: CGPoint, angle: Int = 0,
          surfaceZ: CGFloat = 0, lightCenter: CGPoint? = nil, scale: CGFloat = 1, extraLights: [CityPixelLight] = [], nearbyLights: Bool = true,
          emission: RoomEmissionMask = .empty, snow: UInt8 = 0, hitSink: CitySceneHitSink? = nil, hit: CitySceneEntity? = nil, build: () -> CityVoxelStack) {
    let stamp = Stamp(key, origin, angle, scale, voxelFrame)
    if let shadowLighting { return stamp.cast(in: context, lighting: shadowLighting, build: build) }
    stamp.paint(in: context, z: surfaceZ, center: lightCenter, lights: extraLights, nearby: nearbyLights, emission: emission, snow: snow, pick: stamp.pick(hitSink, hit), build: build)
  } }
// MARK: - Screen-space artwork and HUD
extension CGContext {
  struct Pigment { let value: CGColor
    static func rgba(_ color: Color) -> SIMD4<Double> { let c = color.resolve(in: EnvironmentValues())
      return SIMD4(Double(c.red), Double(c.green), Double(c.blue), Double(c.opacity)) }
    static func color(_ color: Color) -> Self { let c = rgba(color)
      return .init(value: CGColor(srgbRed: c.x, green: c.y, blue: c.z, alpha: c.w)) } }
  func clip(to shape: Path) { addPath(shape.cgPath)
    clip() }
  func fill(_ shape: Path, with pigment: Pigment) { setFillColor(pigment.value)
    addPath(shape.cgPath)
    fillPath() }
  func stroke(_ shape: Path, with pigment: Pigment, lineWidth: CGFloat) { stroke(shape, with: pigment, style: StrokeStyle(lineWidth: lineWidth)) }
  func stroke(_ shape: Path, with pigment: Pigment, style: StrokeStyle) { setStrokeColor(pigment.value)
    setLineWidth(style.lineWidth)
    setLineCap(style.lineCap)
    setLineJoin(style.lineJoin)
    setMiterLimit(style.miterLimit)
    setLineDash(phase: style.dashPhase, lengths: style.dash)
    addPath(shape.cgPath)
    strokePath() } }
struct CityWhyBubble { let target: CityHitTarget, entityID: String, shownAt: Date }
enum CityWhyText {
  static func text(for target: CityHitTarget, frame: CityFrameState, scape: CityScape, band: ZoomBand) -> String? {
    let data = frame.directives.telemetry, fleet = frame.vehicles
    func plot(_ id: String) -> CityPlot? { scape.plots.first { $0.id == id } }
    func queued(_ reason: String, _ id: String?) -> String { guard let id, let cue = data.queue[id] else { return reason }
      return reason + queueTargetText(cue, scape: scape) }
    switch target {
    case let .plot(id), let .civicIsland(id): return plot(id).map { plotTooltipText($0, frame) }
    case let .telemetryProp(prop, id): return plot(id).flatMap { telemetryPropText(prop, plot: $0, frame: frame) }
    case let .telemetryLink(jobID): return data.links.contains(where: { $0.jobID == jobID }) ? "Skybridge · Distributed job \(jobID)" : nil
    case let .agent(id): guard let agent = frame.agents.first(where: { $0.id == id }) else { return nil }
      if agent.activity == .telemetry, let id = agent.plotID, let plot = plot(id) {
        if agent.archetype == .worker, agent.state == .repair { return "Stalled worker · \(plotName(plot)) · Sustained low GPU utilization" }
        if agent.archetype == .courier, agent.emote == "emote.dependency" { return "Dependency courier · \(plotName(plot))" + targetedJobs(.dependency, at: plot.id, frame: frame) } }
      return queued(agent.reasonText, agent.pendingJobID)
    case let .commuteCar(id):
      guard let plotID = fleet.assets[id]?.plotID, let car = fleet.commuteByPlotID[plotID]?.first(where: { $0.id == id }) else { return nil }
      if car.kind == .pickup, let seconds = data[plotID]?.freeingSoonSeconds { return (car.parked ? "Dispatch pickup · " : "") + car.reasonText + " · " + releaseText(seconds) }
      return car.reasonText
    case let .queuedCar(id): return fleet.queue.first { $0.id == id }.map { queued($0.reasonText, $0.pendingJobID) }
    case let .campground(i): return frame.campground.reasonText(i) + " · \(frame.campground.count(i)) residents · \(frame.failuresInDay) failures across the city in 24h"
    case .kaiju: return frame.kaijuReasonText
    case .titan: return frame.titanReasonText; case .ufo: return frame.ufo.reasonText
    case .ferry: return fleet.ferry.reasonText
    case .ferryPier, .ferryTicketBooth: let place = target == .ferryPier ? "Ferry pier" : "Ferry ticket booth"
      let status = switch fleet.ferry.portCall {
      case .docked: "Ferry boarding at the pier"; case .crossing: "Ferry crossing the river"
      case .halted: "Ferry halted by an abyssal surge" }
      return "\(place) · \(status)"
    case .abyssMonolith: return frame.fantasy.cthulhu.map { "Abyss monolith · " + $0.reasonText }
    case .balloon: if frame.balloon.burnerProgress != nil { return "Balloon · firing the burner" }
      if frame.mood.tier == .storm { return "Balloon · buffeted by storm winds" }
      if frame.balloon.celebration > 0.5 { return "Balloon · flying the festival pennants" }
      return "Balloon · drifting with the wind"
    case .duck: return "Duck · drifting downriver"
    case let .resident(host): guard let node = scape.blocks.first(where: { $0.node.name == host })?.node, let memory = node.memoryMB, let total = memory.total else { return nil }
      func gb(_ mb: Int) -> Int { Int((Double(mb) / 1024).rounded()) }
      return "Resident of \(host) · 1 of its \(gb(total)) GB of memory" + (memory.allocated.map { " · \(gb($0)) GB allocated" } ?? "")
    case let .fighter(f): return f.text
    case .worksGate: guard let first = frame.cpuPending.first else { return "Works Gate · no CPU jobs queued" }
      let count = frame.cpuPending.count
      return "\(count) CPU \(count == 1 ? "job" : "jobs") queued · \(first.reason)"
    case let .picnic(id): return activityText[Director.activityKind(plotID: id) == .dogWalk ? .dogWalk : .picnic]
    case let .activity(kind): return activityText[kind]
    case let .meteor(id):
      let world = frame.directives.world
      let text = world.craters[id] != nil ? world.impactText(id) : frame.fantasy.meteors.first { ($0.plotID ?? "") == id && $0.fall != nil }?.reasonText
      return text.map { "Meteor · " + $0 }
    case let .fantasy(kind): return frame.fantasy.reasonText(for: kind)
    case .tree: return nil } }
  private static let activityText: [Director.ActivityKind: String] = [.picnic: "Picnic · taking a break", .kite: "Kite · catching the breeze", .dogWalk: "Corgi · out for a walk",
    .ballGame: "Ball game · playing catch", .gardening: "Gardening · tending the sprouts"]
  private static func plotName(_ plot: CityPlot) -> String { plot.gpuCount > 1 ? "\(plot.node.name) · GPU plot \(plot.gpuIndex)/\(plot.gpuCount)" : plot.node.name }
  private static func releaseText(_ seconds: Int) -> String { "Opening soon (~\(DurationText.compact(seconds)))" }
  private static func start(_ cue: Signal.QueueCue) -> String { cue.startEstimate.map { " · Expected start \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "" }
  private static func targetedJobs(_ kind: Signal.QueueCue.Kind, at id: String, frame: CityFrameState) -> String { let cues = frame.directives.telemetry.queue
    var first: String?, count = 0
    for (jobID, cue) in cues where cue.kind == kind && cue.targetPlotIDs.contains(id) { count += 1
      if first.map({ jobID < $0 }) ?? true { first = jobID } }
    guard let first, let cue = cues[first] else { return "" }
    let more = count > 1 ? " (+\(count - 1) more)" : ""
    return " · Job \(first)\(more) · \(cue.reason)\(start(cue))" }
  private static func telemetryPropText(_ prop: CityTelemetryProp, plot: CityPlot, frame: CityFrameState) -> String? {
    let reading = frame.directives.telemetry[plot.id], host = plotName(plot)
    switch prop {
    case .dispatchCrates, .releaseBeacon:
      let ledger = frame.directives.telemetry.ledger, depth = ledger.stagingDepth(plot.id)
      if prop == .releaseBeacon, depth > 0 { return "Staging post · \(host) · \(depth) queued here" }
      if let job = ledger.stagingLeads[plot.id], job.boarding, reading?.freeingSoonSeconds == nil {
        return "Dispatch crates · \(host) · Job \(job.job.id) ready to board" }
      guard let seconds = reading?.freeingSoonSeconds else { return nil }
      return "\(prop == .dispatchCrates ? "Dispatch crates" : "Release beacon") · \(host) · \(releaseText(seconds))"
    case .reservationStanchions:
      if let r = frame.directives.telemetry.ledger.reservations[plot.id] {
        let title = r.locksSite ? r.title : "Upcoming reservation"
        return "\(title) · \(host) · \(r.name) · \(DurationText.compact(Int(r.end.timeIntervalSince(r.start))))" }
      if frame.directives.sites[plot.id]?.fortified == true { return "Scheduler hold · \(host) · \(plot.node.stateLabel)" }
      return "Reservation stanchions · \(host)" + targetedJobs(.reservation, at: plot.id, frame: frame)
    case .ownPennant:
      guard let reading, reading.isOwn else { return nil }
      return reading.leases.reduce("Own job pennant · \(host)") { $0 + "\n" + leaseLine($1, node: plot.node) } } }
  static func leaseLine(_ lease: CityTelemetryDirectives.Lease, node: ClusterNode) -> String {
    func clean(_ text: String?) -> String? {
      guard let words = text?.split(whereSeparator: \.isWhitespace), !words.isEmpty else { return nil }
      return words.joined(separator: " ")
    }
    let id = lease.id.hasPrefix("lease-") ? lease.id.dropFirst(6) : lease.id[...]
    let label = clean(lease.jobLabel) ?? clean(node.jobs.first { $0.state == "RUNNING" }?.name) ?? "Lease \(id.prefix(8))"
    let suffix = [clean(lease.owner), clean(lease.state)].compactMap { $0 }.map { " · " + $0 }.joined()
    let available = max(1, 48 - suffix.count)
    return (label.count > available ? String(label.prefix(available - 1)) + "…" : label) + suffix
  }
  private static func queueTargetText(_ cue: Signal.QueueCue, scape: CityScape) -> String { let arrival = start(cue)
    guard !cue.targetPlotIDs.isEmpty else { return arrival }
    var seen = Set<String>()
    let names = cue.targetPlotIDs.compactMap { id -> String? in guard let name = scape.plots.first(where: { $0.id == id })?.node.name, seen.insert(name).inserted else { return nil }
      return name }
    return (names.isEmpty ? "" : " · \(names.joined(separator: ", "))") + arrival }
  static func allocationText(_ site: SiteState.Observation, node: ClusterNode, rooms: Int, shown: Int, queue: String? = nil) -> String {
    let history = node.allocationHistory
    var facts: [String] = [], lines: [String] = []
    if node.kind != .cpu, let units = site.economy.units { facts.append("\(units.allocated)/\(units.total) GPUs") }
    if let jobs = site.activeJobs { facts.append("\(jobs) " + (jobs == 1 ? "job" : "jobs")) }
    func userCount(_ count: Int) -> String { "\(count) " + (count == 1 ? "user" : "users") }
    if let users = site.activeUsers { facts.append(userCount(users)) }
    facts.append("\(rooms) " + (rooms == 1 ? "room" : "rooms"))
    if let visitors = site.economy.visitors, visitors > 0, (site.activeJobs ?? 0) > 0 {
      facts.append("\(shown)/\(visitors) cars")
    } else if shown > 0 { facts.append("\(shown) parked") }
    lines.append(facts.joined(separator: " · "))
    func hours(_ seconds: Int) -> String { String(format: "%.1fh", Double(seconds) / 3600) }
    func window(_ title: String, _ window: AllocationHistory.Window, tail: Bool = false) {
      guard let w = window.complete else {
        lines.append(title + (window.status == .partial ? " · partial" : " · no history")); return
      }
      var row = title
      if let jobs = w.jobs { row += " · \(jobs) " + (jobs == 1 ? "job" : "jobs") }
      if let users = w.users { row += " · " + userCount(users) }
      if let seconds = w.allocatedUnitSeconds { row += " · " + hours(seconds) }
      if let seconds = w.idleSeconds { row += " · " + hours(seconds) + " idle" }
      if tail, let seconds = w.idleTailSeconds, site.economy.verge != nil {
        row += " · cont. idle " + (seconds >= AllocationHistory.weekSeconds ? "168h+" : hours(seconds))
      }
      lines.append(row)
    }
    if let history { window("24h", history.day); window("7d", history.week, tail: true) }
    else { lines.append("No accounting history") }
    if let queue { lines.append(queue) }
    let last = [site.latestObservedStart, node.lastJobEnd, history?.lastAllocStartAt, history?.lastAllocEndAt].compactMap { $0 }.max()
    if let last {
      let clock = Calendar.current.dateComponents([.hour, .minute], from: last)
      if let h = clock.hour, let m = clock.minute {
        let live = history.map { last > $0.asOf } == true
        lines.append(String(format: "Last job · %02d:%02d", h, m) + (live ? " · live" : ""))
      }
    }
    return lines.joined(separator: "\n")
  }
  private static func plotTooltipText(_ plot: CityPlot, _ frame: CityFrameState) -> String {
    let node = plot.node, info = frame.directives, site = info.sites[plot.id] ?? .init()
    let reading = info.telemetry[plot.id], ledger = info.telemetry.ledger
    var header = node.name, hardware: [String] = []
    if plot.isCivic {
      if let units = site.economy.units ?? SiteFacts.units(node) { header += " · \(units.allocated)/\(units.total) CPUs" } else { header += " · CPU" }
      if let chip = plot.facts.chip { header += " · \(chip.manufacturer) \(chip.classLabel)" }
      if let pose = frame.sitePoses[plot.id] { hardware.append(pose.wreck > 0.5 ? "Crashed CPU site" : pose.powered ? "Floating CPU site" : "Docked CPU site") }
      if let ram = plot.facts.memory, let total = ram.total, total > 0 {
        let used = ram.allocated.map { String(format: "%.1f/", Double($0) / 1024) } ?? ""
        hardware.append(used + String(format: "%.1f GB RAM", Double(total) / 1024))
      }
      if let load = plot.facts.hostTelemetry?.loadAverage { hardware.append(String(format: "Load %.1f", load)) }
    } else {
      header += " · GPU \(plot.gpuIndex)/\(plot.gpuCount) · "
      switch plot.mode {
      case .closed: header += node.stateLabel
      case .unknown: header += "Unknown"
      case .vacant: header += site.occupancy == .reserved || reading?.leases.isEmpty == false ? "Reserved" : "Vacant"
      case .lit, .half: header += "Allocated · " + plot.bindingConfidence.label
      }
      if let reading, reading.isStale { hardware.append("GPU telemetry stale") }
      else if let reading, let slot = reading.activity.slot {
        if reading.isHostReading { hardware.append("Host") }
        if let util = slot.utilizationPercent { hardware.append(String(format: "%.0f%% util", util)) }
        if let temp = slot.temperatureCelsius { hardware.append(String(format: "%.0f°C", temp)) }
        if let used = slot.memoryUsedMiB, let total = slot.memoryTotalMiB, total > 0 {
          hardware.append(String(format: "%.0f/%.0f GB VRAM", used / 1024, total / 1024))
        }
        if let watts = slot.powerWattsPerDevice {
          let limit = slot.limitWattsPerDevice.map { String(format: "/%.0f", $0) } ?? ""
          hardware.append(String(format: "%.0f", watts) + limit + " W")
        } else if let limit = slot.limitWattsPerDevice { hardware.append(String(format: "%.0f W limit", limit)) }
        if reading.vramBand == .critical { hardware.append("OOM risk") }
        if reading.isStalled { hardware.append("Stalled") }
      }
    }
    if site.uncertain { header += " · Last known" }
    var lines = [header]
    if !hardware.isEmpty { lines.append(hardware.joined(separator: " · ")) }
    // Scheduler and lease labels are unbounded user input, not additional card rows.
    func brief(_ label: String) -> String {
      let single = label.prefix(49).split(whereSeparator: \.isNewline).joined(separator: " ")
      return single.count > 48 ? String(single.prefix(47)) + "…" : single
    }
    if let lease = reading?.leases.first {
      lines.append(brief(leaseLine(lease, node: node)))
    } else if let job = node.jobs.first(where: { $0.state == "RUNNING" }) {
      let remaining = job.remainingSeconds.map { " · \(DurationText.compact($0)) left" } ?? ""
      lines.append(brief("\(job.name) · \(job.user)" + remaining))
    }
    let depth = ledger.depth(plot.id), shared = ledger.sharedStop(for: plot)?.rows ?? 0
    var queue: [String] = []
    if let blocker = ledger.fullNodeBlocker(for: plot) { queue.append("\(blocker.queued) (\(blocker.requested)g)") }
    else if depth > 0 { queue.append(String(depth)) }
    if shared > 0 { queue.append("\(shared) shared") }
    let rooms = frame.occupiedRooms.count { $0.building.plotID == plot.id }
    lines.append(allocationText(site, node: node, rooms: rooms, shown: frame.vehicles.visitorsShown[node.name] ?? 0,
                                queue: queue.isEmpty ? nil : "Queue · " + queue.joined(separator: " · ")))
    return lines.joined(separator: "\n")
  }
}
extension CityRenderer {
  nonisolated static func hardwareSignText(gpuIndex: Int, gpuCount: Int, gpuType: String, vramGB: Double) -> String {
    let hardware = vramGB > 0 ? "\(gpuType) · POP \(Int(vramGB)) GB" : "\(gpuType) · POP unknown"
    return gpuCount > 1 ? "GPU \(gpuIndex)/\(gpuCount) · \(hardware)" : hardware }
  func drawFreshnessOverlay(context: inout CityInk, size: CGSize, state: SnapshotRefreshState, shrouded: Bool) {
    let dimming: Double = switch state {
    case .fresh, .refreshing: 0
    case .stale: shrouded ? 0 : 0.35; case .unavailable: 1 }
    guard dimming > 0 else { return }
    context.paint(CGRect(origin: .zero, size: size), tint(0.02, 0.04, 0.07).opacity(dimming))
    if state == .unavailable { context.draw(context.label("PROVINCE UNAVAILABLE", NSFont.monospacedSystemFont(ofSize: 10, weight: .bold), Paint.paper.color.opacity(0.72)), at: xy(size.width / 2, size.height / 2)) } }
  fileprivate struct SlipLayout { var rows: [(text: CityInk.ResolvedText, size: CGSize, y: CGFloat, mark: Color?, alpha: Double)] = [], width: CGFloat = 0, height: CGFloat = 0
    static let markSide: CGFloat = 5.5, markGap: CGFloat = 4
    func frame(at anchor: CGPoint) -> CGRect { region(anchor.x - width / 2 - 6, anchor.y - 3, width + 12, height + 7) }
    mutating func append(_ context: CityInk, _ title: String, _ font: NSFont, _ alpha: Double, _ mark: Color?) {
      let text = context.label(title, font, Paint.ink.color.opacity(alpha)), size = text.measure(in: CGSize(width: 420, height: 24))
      rows.append((text, size, height, mark, alpha))
      width = max(width, size.width + (mark == nil ? 0 : Self.markSide + Self.markGap))
      height += size.height - 1 } }
  private func drawSlip(_ context: CanvasInk, at anchor: CGPoint, layout: SlipLayout) {
    let origin = xy(anchor.x - layout.width / 2, anchor.y), shape = Path(roundedRect: layout.frame(at: anchor), cornerRadius: 2.5)
    context.paint(shape, Paint.paper.color)
    context.outline(shape, Paint.ink.color.opacity(0.34), 0.5)
    for row in layout.rows { var x = origin.x
      if let mark = row.mark { let side = SlipLayout.markSide, square = region(x, origin.y + row.y + (row.size.height - side) / 2, side, side)
        context.paint(square, mark.opacity(row.alpha))
        x += side + SlipLayout.markGap }
      context.draw(row.text, at: xy(x, origin.y + row.y), anchor: .topLeading) } }
  static func labelFont(size: CGFloat = 10, weight: NSFont.Weight) -> NSFont { .monospacedDigitSystemFont(ofSize: size, weight: weight) }
  private struct NameKey: Hashable { let host: String, scale: CGFloat, tone: Tone
    enum Tone { case plain, open, broken
      var ink: Color { switch self { case .plain: Paint.ink.color; case .open: cityRGB(0x0E5A45).color; case .broken: cityRGB(0x8A2230).color } }
      var paper: Color { switch self { case .plain: Paint.paper.color; case .open: cityRGB(0xC9F2DE).color; case .broken: cityRGB(0xFBD9D3).color } } } }
  private struct Nameplate { let image: CGImage, size: CGSize }
  private static let nameplates = CityRasterLocal<CityVoxelCache.CostCache<NameKey, Nameplate>> { .init(byteLimit: 4 << 20, countLimit: 512) }
  private static func nameplate(_ key: NameKey) -> Nameplate? {
    if let cached = nameplates.value.value(for: key) { return cached }
    let font = NSFont.systemFont(ofSize: 10, weight: .semibold), ink = NSColor(key.tone.ink)
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: key.host, attributes: [.font: font, .foregroundColor: ink]))
    let left: CGFloat = 5
    let width = ceil(CTLineGetTypographicBounds(line, nil, nil, nil)) + left + 5, size = CGSize(width: width, height: 17), pixels = Int(width * key.scale), height = Int(size.height * key.scale)
    guard pixels <= 2048, let canvas = CGContext(data: nil, width: pixels, height: height, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    canvas.scaleBy(x: key.scale, y: key.scale)
    canvas.setFillColor(NSColor(key.tone.paper).withAlphaComponent(0.94).cgColor)
    canvas.setStrokeColor(ink.withAlphaComponent(0.3).cgColor)
    canvas.setLineWidth(0.5)
    canvas.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: size).cityInset(0.5), cornerWidth: 3, cornerHeight: 3, transform: nil))
    canvas.drawPath(using: .fillStroke)

    canvas.textPosition = xy(left, 5)
    CTLineDraw(line, canvas)
    guard let bitmap = canvas.makeImage() else { return nil }
    let plate = Nameplate(image: bitmap, size: size)
    nameplates.value.insert(plate, for: key, cost: bitmap.bytesPerRow * bitmap.height)
    return plate }
  /// The scheduler's reason a machine takes no work, in plain words.
  private static func trouble(_ node: ClusterNode) -> String? {
    guard !node.acceptsAllocations else { return nil }
    let label = node.stateLabel.lowercased()
    return label.isEmpty || label.hasPrefix("drain") ? "closed" : label }
  /// From afar a tag answers the first question in words; closer in, the buildings do.
  private static func tag(_ plot: CityPlot, compact: Bool) -> String { let node = plot.node, free = node.freeGPUCount
    guard compact else { return node.name }
    if let trouble = trouble(node) { return "\(node.name)  \(trouble)" }
    return free > 0 && !plot.isCivic ? "\(node.name)  \(free) free" : node.name }
  private static let labelPointer: CGFloat = 6
  private func drawLabels(_ overlay: CanvasInk, _ pass: Pass, avoiding exclusionRects: [CGRect]) { let scale = pass.camera.scale, viewport = pass.visible
    let compact = pass.opacity < 0.5
    let screen = region(0, 0, viewport.width * scale, viewport.height * scale).cityInset(5), rasterScale = max(1, overlay.displayScale.rounded(.up))
    let layer = overlay.shaded(0.88 + 0.12 * pass.opacity)
    // One machine may stand on several plots. It is named once, on the first of them that has room.
    var reserved = exclusionRects, named: Set<String> = []
    reserved.reserveCapacity(reserved.count + pass.plan.visiblePlots.count)

    // A tag must sit on or beside its own machine: "2 free" over a neighbour's block is a wrong answer.
    let grounds = Dictionary(grouping: pass.plan.visiblePlots, by: { $0.isCivic ? $0.id : $0.node.name }).mapValues { plots -> Path in
      let lot = plots.reduce(CGRect.null) { $0.union($1.footprint) }, z = surfaceZ(plots[0])
      return cityClosedPath(IsoProjection.corners(lot, z: z).map { pass.camera.apply($0) }) }
    func rank(_ plot: CityPlot) -> Int { plot.node.freeGPUCount > 0 ? 0 : Self.trouble(plot.node) != nil ? 1 : plot.isCivic ? 3 : 2 }
    let plots = pass.plan.visiblePlots.filter { plot in
      guard compact else { return true }
      // From afar a cold ruin already says "free"; its name returns on hover or on the way in. A broken machine must speak up.
      return plot.gpuIndex == 1 && (!plot.isCivic || plot.facts.load.h > 0 || Self.trouble(plot.node) != nil) }
    for (_, plot) in plots.enumerated().sorted(by: { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }) {
      let z = surfaceZ(plot), own = plot.isCivic ? plot.id : plot.node.name
      guard !named.contains(own) else { continue }
      let lot = compact && !plot.isCivic ? pass.plan.visiblePlots.lazy.filter { !$0.isCivic && $0.node.name == plot.node.name }.reduce(CGRect.null) { $0.union($1.footprint) } : plot.footprint
      let corner = CGPoint(x: lot.maxX, y: lot.maxY)
      var anchor = Iso.project(corner, sitePoses[plot.id]?.plane.height(corner) ?? z)
      if plot.isCivic, z < 0, let canyon = staticPaths.canyon, !canyon.depthClip.contains(anchor) {
        // Moorings can sit well below the near rim; never put their label on the meadow.
        anchor = Iso.project(plot.middle, z)
        guard canyon.depthClip.contains(anchor) else { continue } }
      let foot = pass.camera.apply(anchor)
      guard screen.contains(foot) else { continue }
      let free = compact && plot.node.freeGPUCount > 0, broken = compact && Self.trouble(plot.node) != nil && !plot.node.jobs.contains { $0.state == "RUNNING" }
      guard let plate = Self.nameplate(.init(host: Self.tag(plot, compact: compact), scale: rasterScale, tone: free ? .open : broken ? .broken : .plain)) else { continue }
      let minimum = SiteState.compactNameScale, factor = minimum + (1 - minimum) * pass.opacity
      let size = CGSize(width: (plate.size.width * factor).rounded(), height: (plate.size.height * factor).rounded())
      func spot(_ dx: CGFloat, _ dy: CGFloat) -> CGRect { region((foot.x - size.width * 0.5 + dx).rounded(), (foot.y + dy).rounded(), size.width, size.height) }
      var best: CGRect?, tip: CGPoint?
      if !compact {
        // Close in, neighbours stand shoulder to shoulder: the name hangs over its own roof and points at it. When the
        // roof is out of view or taken, it slides down the front of the same building.
        let roof = drawnBuildingSolids(for: plot).max { $0.maxZ < $1.maxZ }.map { Iso.project($0.footprint.cityCenter.x, $0.footprint.cityCenter.y, max(z, $0.maxZ)) } ?? Iso.project(plot.middle, z)
        let top = pass.camera.apply(roof), base = pass.camera.apply(Iso.project(plot.middle, z)), reach = Self.labelPointer
        let first = max(top.y, screen.minY + size.height + reach)
        for step in 0..<6 where best == nil && first <= max(top.y, base.y) {
          let y = (first + (max(first, base.y) - first) * CGFloat(step) / 5).rounded(), x = top.x + (base.x - top.x) * CGFloat(step) / 5
          let left = min(max((x - size.width / 2).rounded(), screen.minX), screen.maxX - size.width), frame = region(left, y - reach - size.height, size.width, size.height)
          guard x > frame.minX + 6, x < frame.maxX - 6, screen.contains(frame), !reserved.contains(where: { $0.intersects(frame) }) else { continue }
          (best, tip) = (frame, xy(x, y)) }
      } else {
        let ground = grounds[own], others = grounds.filter { $0.key != own }.values, step = size.height * 0.75
        var score = CGFloat.infinity
        for row in -5...2 { for column in -2...2 {
          let frame = spot(CGFloat(column) * size.width * 0.35, CGFloat(row) * step), middle = frame.cityCenter
          guard screen.contains(frame), !reserved.contains(where: { $0.intersects(frame) }) else { continue }
          let ends = [middle, CGPoint(x: frame.minX, y: middle.y), CGPoint(x: frame.maxX, y: middle.y)]
          let astray = CGFloat(ends.count { p in others.contains { $0.contains(p) } }), home = CGFloat(ends.count { ground?.contains($0) == true })
          let cost = astray * 60 - home * 14 + abs(CGFloat(column)) * 5 + abs(CGFloat(row) + 1) * 4
          if cost < score { (best, score) = (frame, cost) } } } }
      guard let frame = best, screen.contains(frame), !reserved.contains(where: { $0.intersects(frame) }) else { continue }
      reserved.append(frame.padded(compact ? 3 : 6, compact ? 2 : 3)); named.insert(own)
      if let tip { layer.pixels(Paint.paper.color.opacity(0.94)) { $0.addLines([xy(tip.x - 4, frame.maxY - 1), xy(tip.x + 4, frame.maxY - 1), tip]); $0.closeSubpath() } }
      layer.draw(plate.image, in: frame, interpolation: compact ? .low : .none) } }

  func drawWhyBubble(context: inout CityInk, text: String, at anchor: CGPoint, size: CGSize, avoiding hud: [CGRect], opacity: Double = 1, pointer: Bool = false) {
    guard !text.isEmpty else { return }
    let parts = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
    let title = context.label(String(parts[0]), Self.labelFont(size: 11, weight: .semibold), Paint.paper.color)
    let body = parts.count > 1 ? context.label(String(parts[1]), Self.labelFont(size: 9.5, weight: .regular), Paint.paper.color) : nil
    func measure(_ width: CGFloat) -> CGSize {
      let limit = CGSize(width: width - 14, height: .infinity), top = title.measure(in: limit)
      let detail = body?.measure(in: limit) ?? .zero, height = ceil(top.height) + 1
      return CGSize(width: min(width, ceil(max(top.width, detail.width)) + 15),
                    height: height + 8 + (body == nil ? 0 : ceil(detail.height) + 8))
    }
    guard let plate = CityTooltipLayout.plate(anchoredAt: anchor, canvasSize: size, avoiding: hud,
                                             measure: measure) else { return }
    let layer = context.shaded(opacity), paper = Paint.ink.color.opacity(0.96), rim = Paint.paper.color.opacity(0.28)
    let outline = Path(roundedRect: plate, cornerRadius: 5)
    layer.paint(outline, paper)
    layer.outline(outline, rim, 0.5)
    if pointer, plate.maxY < anchor.y, anchor.y - plate.maxY <= 20 {
      let x = min(max(plate.minX + 7, anchor.x), plate.maxX - 7), y = plate.maxY, left = min(x - 4, anchor.x), bounds = region(left, y, max(x + 4, anchor.x) - left, anchor.y - y)
      if abs(x - anchor.x) <= 20, !hud.contains(where: { $0.intersects(bounds) }) { layer.pixels(paper) { tail in
          tail.addLines([xy(x - 4, y), xy(x + 4, y), anchor])
          tail.closeSubpath() } } }
    let inset = plate.insetBy(dx: 7, dy: 4)
    let height = ceil(title.measure(in: CGSize(width: inset.width, height: .infinity)).height) + 1
    layer.draw(title, in: region(inset.minX, inset.minY, inset.width, height))
    if let body {
      let y = inset.minY + height
      layer.paint(Path(region(inset.minX, y + 3, inset.width, 1 / layer.displayScale)), rim)
      layer.draw(body, in: region(inset.minX, y + 7, inset.width, inset.maxY - y - 7))
    } }
  func drawSelectionOutline(context: inout CityInk, plot: CityPlot) {
    let pose = sitePoses[plot.id]
    let shear = pose.map { tiltShear($0, plot.middle) } ?? .identity
    let corners = IsoProjection.corners(plot.footprint, z: (pose?.deckZ ?? 0) + 0.06).map { $0.applying(shear) }
    context.pixels(Paint.ink.color.opacity(0.9)) { Grid.detail.addPolyline(&$0, corners, closed: true, cells: 4) }
    context.pixels(Paint.marigold.color) { Grid.detail.addPolyline(&$0, corners, closed: true, cells: 2) } }
  struct RouteStop { fileprivate let stop: CityRoute.Stop, hasGap: Bool, ground: [CGPoint], roof: CGPoint }
  func routeStops(for route: CityRoute, camera: CityCamera) -> [RouteStop] {
    struct Node { let stop: CityRoute.Stop
      var minX = CGFloat.infinity, minY = CGFloat.infinity, maxX = -CGFloat.infinity, maxY = -CGFloat.infinity, peak: CGPoint?, height: CGFloat = -1 }
    var order: [String] = [], nodes: [String: Node] = [:]
    for plot in scape.plots where !plot.isCivic { guard let stop = route.stop(profile: plot.gres?.profile ?? plot.node.profile) else { continue }
      let name = plot.node.name, existing = nodes[name]
      if existing == nil { order.append(name) }
      var node = existing ?? Node(stop: stop)
      (node.minX, node.maxX) = (min(node.minX, plot.x - 0.3), max(node.maxX, plot.x + plot.w + 0.3))
      (node.minY, node.maxY) = (min(node.minY, plot.y - 0.3), max(node.maxY, plot.y + plot.d + 0.3))
      for building in visiblePavilions(for: plot) where building.h > node.height { (node.height, node.peak) = (building.h, Iso.project(plot.footprint(of: building).cityCenter, building.h)) }
      nodes[name] = node }
    return order.compactMap { name -> RouteStop? in guard let n = nodes[name] else { return nil }
      let x = n.minX, y = n.minY, roof = n.peak ?? Iso.project((x + n.maxX) / 2, (y + n.maxY) / 2), ground = [(x, y), (n.maxX, y), (n.maxX, n.maxY), (x, n.maxY)].map { camera.apply(Iso.project($0.0, $0.1, 0.06)) }
      return RouteStop(stop: n.stop, hasGap: route.gapNodes.contains(name), ground: ground, roof: camera.apply(roof))
    }.sorted { $0.stop.rank > $1.stop.rank } }
  func drawRouteStakes(context: inout CityInk, stops: [RouteStop]) { for stop in stops {
      let pick = stop.stop.rank == 1, grid = Grid.screen, marked = pick || stop.stop.isRacer
      if marked { context.pixels(Paint.ink.color.opacity(pick ? 0.85 : 0.6)) { grid.addPolyline(&$0, stop.ground, closed: true, cells: 3) } }
      context.pixels(marked ? Paint.marigold.color : Paint.paper.color.opacity(0.75)) { grid.addPolyline(&$0, stop.ground, closed: true, dash: pick ? 6 : 2, gap: 3) }
      if pick { func pins(_ side: Int, _ ink: Color) { context.pixels(ink) { path in for p in stop.ground { grid.addCell(&path, at: p, cells: side) } } }
        pins(5, Paint.ink.color)
        pins(3, Paint.marigold.color) } } }
  struct RoutePennant { fileprivate let stop: RouteStop, slip: SlipLayout
    fileprivate var foot: CGPoint
    fileprivate var anchor: CGPoint { xy(foot.x, foot.y - slip.height - 3) }
    fileprivate var frame: CGRect { slip.frame(at: anchor) }
    var reach: CGRect { region(frame.minX, frame.minY, frame.width, max(frame.height, stop.roof.y - frame.minY)).cityInset(-3) } }
  func routePennants(context: CityInk, stops: [RouteStop]) -> [RoutePennant] {
    var planted: [Int: RouteStop] = [:]
    for stop in stops { let rank = stop.stop.rank, existing = planted[rank]
      if existing == nil || (stop.hasGap && existing?.hasGap == false) { planted[rank] = stop } }
    var pennants: [RoutePennant] = []
    for stop in planted.values.sorted(by: { $0.stop.rank < $1.stop.rank }) { let rank = stop.stop.rank, pick = rank == 1, name = stop.stop.name
      var slip = SlipLayout()
      slip.append(context, name, Self.labelFont(size: pick ? 11 : 10, weight: .bold), pick || stop.stop.isRacer ? 1 : 0.72, pick ? Paint.marigold.color : nil)
      var pennant = RoutePennant(stop: stop, slip: slip, foot: stop.roof.shifted(0, -11))
      for _ in pennants { guard let blocker = pennants.first(where: { $0.frame.cityInset(-3).intersects(pennant.frame) }) else { break }
        pennant.foot.y = blocker.frame.minY - 5 }
      pennants.append(pennant) }
    return pennants }
  func drawRoutePennants(context: inout CityInk, pennants: [RoutePennant]) { for pennant in pennants.reversed() {
      context.pixels(Paint.ink.color.opacity(0.9)) { Grid.screen.addLine(&$0, from: pennant.stop.roof, to: pennant.foot) }
      drawSlip(context, at: pennant.anchor, layout: pennant.slip) } }
}
// MARK: - Depth and picking
struct CityWorldBox: Hashable, Sendable { var minX, maxX, minY, maxY, minZ, maxZ: CGFloat
  init(minX: CGFloat, maxX: CGFloat, minY: CGFloat, maxY: CGFloat, minZ: CGFloat, maxZ: CGFloat) { (self.minX, self.maxX) = (min(minX, maxX), max(minX, maxX))
    (self.minY, self.maxY) = (min(minY, maxY), max(minY, maxY))
    (self.minZ, self.maxZ) = (min(minZ, maxZ), max(minZ, maxZ)) }
  init(x: CGFloat, y: CGFloat, w: CGFloat, d: CGFloat, z0: CGFloat = 0, z1: CGFloat) { self.init(minX: x, maxX: x + w, minY: y, maxY: y + d, minZ: z0, maxZ: z1) }
  static func around(x: CGFloat, y: CGFloat, radius: CGFloat, z0: CGFloat = 0, z1: CGFloat) -> Self { Self(minX: x - radius, maxX: x + radius, minY: y - radius, maxY: y + radius, minZ: z0, maxZ: z1) }
  var footprint: CGRect { region(minX, minY, maxX - minX, maxY - minY) }
  func offsetBy(dx: CGFloat, dy: CGFloat, dz: CGFloat = 0) -> Self { Self(minX: minX + dx, maxX: maxX + dx, minY: minY + dy, maxY: maxY + dy, minZ: minZ + dz, maxZ: maxZ + dz) }
  func union(_ other: Self) -> Self {
    Self(minX: min(minX, other.minX), maxX: max(maxX, other.maxX), minY: min(minY, other.minY), maxY: max(maxY, other.maxY), minZ: min(minZ, other.minZ), maxZ: max(maxZ, other.maxZ)) }
  static func isBehind(_ a: Self, _ b: Self) -> Bool? {
    let aBehind = a.maxX <= b.minX || a.maxY <= b.minY || a.maxZ <= b.minZ, bBehind = b.maxX <= a.minX || b.maxY <= a.minY || b.maxZ <= a.minZ
    return aBehind == bBehind ? nil : aBehind } }
enum CityTelemetryProp: String, Equatable { case dispatchCrates, reservationStanchions, releaseBeacon, ownPennant }

enum CityHitTarget: Equatable {
  case plot(String), agent(String), kaiju, titan, ufo, balloon, ferry
  case duck(Int), campground(Int), worksGate
  case tree(x: CGFloat, y: CGFloat, z: CGFloat, bloomingCherry: Bool = false)
  case commuteCar(String), queuedCar(String), picnic(String), activity(CityWorldDirector.ActivityKind)
  case civicIsland(String), telemetryProp(CityTelemetryProp, plotID: String), telemetryLink(String)
  case ferryPier, ferryTicketBooth, abyssMonolith, fantasy(CityFantasyKind), meteor(String)
  /// One of the simulated people, by the host whose memory they stand for.
  case resident(String)
  /// A zombie or a soldier, by the job whose gigabytes they stand for.
  case fighter(Fighter)
  struct Fighter: Equatable { let job, host: String?, waits: Bool, gigabytes, perBody: Int, mine: Bool
    var text: String { let whose = mine ? "your job" : "somebody else's job", name = job.map { "\(whose) \($0)" } ?? "jobs the hub did not name"
      return (waits ? "Soldier · \(name) \(job == nil ? "wait" : "waits") for \(gigabytes) GB" : "Zombie · \(name) holds \(gigabytes) GB\(host.map { " on \($0)" } ?? "") and does not use it")
        + (perBody > 1 ? " · one figure for \(perBody) GB" : " · one figure for each GB") } }
  var plotID: String? { switch self {
    case let .plot(id), let .civicIsland(id): id
    default: nil } } }
// Reuse paint-order storage without publishing every frame to SwiftUI.
final class CitySceneHitSink {
  private(set) var entities: [CitySceneEntity] = []
  func appendProjected(_ items: [CitySceneEntity], from origin: CityCamera) {
    if camera == origin { entities.append(contentsOf: items) }
    else { for item in items { entities.append(item.onScreen(camera: camera)) } } }
  private var camera = CityCamera(scale: 1, translation: .zero)
  private var nearBank: Path?
  private var hitCurves: [String: CityHitCurve] = [:], hitStamps: [Int: CityVoxelCache.Stamp.Coverage] = [:]
  struct Picks: Sendable {
    fileprivate let camera: CityCamera, nearBank: Path?, entities: [CitySceneEntity], curves: [String: CityHitCurve]
    fileprivate let stamps: [Int: CityVoxelCache.Stamp.Coverage]
  }
  var picks: Picks { Picks(camera: camera, nearBank: nearBank, entities: entities, curves: hitCurves, stamps: hitStamps) }
  func present(_ picks: Picks) {
    camera = picks.camera; nearBank = picks.nearBank
    entities = picks.entities; hitCurves = picks.curves; hitStamps = picks.stamps
  }

  func beginFrame(camera: CityCamera, nearBank: Path? = nil) { (self.camera, self.nearBank) = (camera, nearBank)
    entities.removeAll(keepingCapacity: true)
    hitCurves.removeAll(keepingCapacity: true)
    hitStamps.removeAll(keepingCapacity: true) }
  func record(_ entity: CitySceneEntity, curve: CityHitCurve? = nil, stamp: CityVoxelCache.Stamp? = nil) {
    guard entity.hitTarget != nil, !entity.projectedVisualBounds.isEmpty else { return }
    let projected = entity.onScreen(camera: camera)
    if let stamp { hitStamps[entities.count] = stamp.coverage }
    entities.append(projected)
    if let curve { hitCurves[entity.id] = curve }
  }
  private static let roofBoxes: [CityTelemetryProp: CityWorldBox] = { func bounds(_ stack: CityVoxelStack) -> CityWorldBox { stack.worldBox(at: .zero) }
    let pennant = (1..<8).reduce(bounds(Props.ownJobPennant(phase: 0))) { box, phase in box.union(bounds(Props.ownJobPennant(phase: phase))) }
    return [.releaseBeacon: bounds(Props.releaseBeacon(emission: 235)), .ownPennant: pennant] }()
  // Record rooftop props within their host's depth item, after the roof.
  func recordRoofProp(_ prop: CityTelemetryProp, plotID: String, at anchor: CityWorldAnchor) { let box = Self.roofBoxes[prop]!.offsetBy(dx: anchor.x, dy: anchor.y, dz: anchor.z)
    record(.init(id: "telemetry-\(plotID)-\(prop.rawValue)", anchor: anchor, box: box, hitTarget: .telemetryProp(prop, plotID: plotID), hitsProjectedBox: true)) }
  func target(at point: CGPoint) -> CityHitTarget? { entity(at: point)?.hitTarget }
  func entity(at point: CGPoint) -> CitySceneEntity? {
    var padded: CitySceneEntity?
    let projected = camera.invert(point)
    for index in entities.indices.reversed() { let entity = entities[index]
      guard entity.hitBounds.contains(point) else { continue }
      if case .telemetryLink = entity.hitTarget, let curve = hitCurves[entity.id], !curve.contains(projected, scale: camera.scale) { continue }
      if let stamp = hitStamps[index], entity.visualBounds.contains(point), !stamp.paints(point, in: entity.visualBounds) { continue }
      if entity.hitsProjectedBox { let p = Iso.unproject(projected)
        // The sightline crossed the near rim before reaching the island underside.
        if case .civicIsland = entity.hitTarget, let nearBank, !nearBank.contains(projected) { continue }
        let box = entity.box, zToXY = Iso.raySlope, far = max(box.minX - p.x, box.minY - p.y, box.minZ * zToXY)
        if far > min(box.maxX - p.x, box.maxY - p.y, box.maxZ * zToXY) { continue } }
      if entity.minimumHitRadius == 0 { return padded ?? entity }
      if entity.visualBounds.contains(point) { return entity }
      if padded == nil { padded = entity } }
    return padded }
  func bubbleAnchor(for target: CityHitTarget, entityID: String, viewport: CGRect) -> CGPoint? {
    guard let entity = entities.last(where: { $0.hitTarget == target && $0.id == entityID }), viewport.intersects(entity.visualBounds) else { return nil }
    if let curve = hitCurves[entityID] { return camera.apply(curve.point(at: 0.5)) }
    return xy(entity.visualBounds.midX, entity.visualBounds.minY) } }
struct CityDepthScene<Payload> {
  struct Item { let entity: CitySceneEntity, payload: Payload }
  private(set) var items: [Item] = []
  init(reservingCapacity capacity: Int = 0) { items.reserveCapacity(capacity) }
  mutating func reset(keepingCapacity: Bool = true) { items.removeAll(keepingCapacity: keepingCapacity) }
  mutating func add(_ entity: CitySceneEntity, payload: Payload) { items.append(Item(entity: entity, payload: payload)) }
  func paintOrder() -> [Int] { items.count > 1 ? DepthScratch.withBuffers { paintOrder(using: &$0) } : Array(items.indices) }
  private func paintOrder(using buffers: inout DepthScratch) -> [Int] {
    func precedes(_ a: Int, _ b: Int) -> Bool { let lhs = items[a].entity, rhs = items[b].entity
      if lhs.layer != rhs.layer { return lhs.layer < rhs.layer }
      if lhs.sortKey != rhs.sortKey { return lhs.sortKey < rhs.sortKey }
      return a < b }
    // Sweep once in projected X. A pair occurs exactly once, even for a
    // giant crossing hundreds of old grid cells. Airborne effects join the
    // graph only if a taller world object intersects their projected hull.
    let n = items.count
    buffers.prepare(n)
    for i in items.indices {
      let e = items[i].entity
      if e.layer == .world { buffers.nodes[i].grounded = true }
      if e.layer == .world || e.layer == .aerial, !e.depthBounds.isNull {
        buffers.spans.append(.init(i, e.depthBounds))
      }
    }
    buffers.spans.sort { $0.left < $1.left }
    for (k, span) in buffers.spans.enumerated() {
      let i = span.index, a = items[i].entity
      for other in buffers.spans[(k + 1)...] {
        if other.left > span.right { break }
        if other.top > span.bottom || other.bottom < span.top { continue }
        let j = other.index, b = items[j].entity
        guard a.depthBounds.intersects(b.depthBounds) else { continue }
        if a.layer == .world && a.box.maxZ > b.box.minZ { buffers.nodes[j].grounded = true }
        if b.layer == .world && b.box.maxZ > a.box.minZ { buffers.nodes[i].grounded = true }
        if a.bridge == .deck && b.bridge == .rider {
          buffers.edges.append((i, j))
        } else if b.bridge == .deck && a.bridge == .rider {
          buffers.edges.append((j, i))
        } else if let behind = WorldBox.isBehind(a.box, b.box) {
          buffers.edges.append(behind ? (i, j) : (j, i))
        }
      }
    }
    for (from, to) in buffers.edges where buffers.nodes[from].grounded && buffers.nodes[to].grounded {
      buffers.successors[from].append(Int32(to))
      buffers.nodes[to].indegree += 1
    }
    var worldCount = 0
    for i in items.indices where buffers.nodes[i].grounded {
      worldCount += 1
      if buffers.nodes[i].indegree == 0 { buffers.heap.push(i, by: precedes) }
    }
    var order: [Int] = [], fallbackCursor = 0
    order.reserveCapacity(n)
    // In a cycle cut incoming edges to grounded effects first, never the tower hiding them.
    func breakCycle() -> Int { if buffers.fallback.isEmpty { buffers.fallback = items.indices.filter { buffers.nodes[$0].grounded }.sorted { a, b in
          items[a].entity.layer == items[b].entity.layer ? precedes(a, b) : items[a].entity.layer == .aerial } }
      while buffers.nodes[buffers.fallback[fallbackCursor]].emitted { fallbackCursor += 1 }
      return buffers.fallback[fallbackCursor] }
    while order.count < worldCount { let next = buffers.heap.pop(by: precedes) ?? breakCycle()
      buffers.nodes[next].emitted = true
      order.append(next)
      for s32 in buffers.successors[next] { let s = Int(s32)
        buffers.nodes[s].indegree -= 1
        if buffers.nodes[s].indegree == 0, !buffers.nodes[s].emitted { buffers.heap.push(s, by: precedes) } } }
    if worldCount < n { order += items.indices.filter { !buffers.nodes[$0].grounded }.sorted(by: precedes) }
    return order } }
extension CityDepthScene.Item: Sendable where Payload: Sendable {}
extension CityDepthScene: Sendable where Payload: Sendable {}
private struct DepthScratch {
  private static let lock = NSLock()
  nonisolated(unsafe) private static var shared = Self()
  struct Span {
    let index: Int, left, right, top, bottom: CGFloat
    init(_ index: Int, _ r: CGRect) { (self.index, left, right, top, bottom) = (index, r.minX, r.maxX, r.minY, r.maxY) }
  }
  struct Node { var indegree = 0, grounded = false, emitted = false }
  var spans: [Span] = [], edges: [(Int, Int)] = [], successors: [[Int32]] = [], nodes: [Node] = [], fallback: [Int] = [], heap = MinHeap()
  static func withBuffers<T>(_ work: (inout Self) -> T) -> T { lock.withLock { work(&shared) } }
  static func clear(_ lists: inout [[Int32]], count: Int) { lists.reserveCapacity(count)
    while lists.count < count { lists.append([]) }
    for i in 0..<count { lists[i].removeAll(keepingCapacity: true) } }
  mutating func prepare(_ n: Int) { Self.clear(&successors, count: n)
    if nodes.count < n { nodes.append(contentsOf: repeatElement(Node(), count: n - nodes.count)) }
    for i in 0..<n { nodes[i] = Node() }
    spans.removeAll(keepingCapacity: true)
    edges.removeAll(keepingCapacity: true)
    fallback.removeAll(keepingCapacity: true)
    heap.storage.removeAll(keepingCapacity: true) } }
private struct MinHeap { var storage: [Int] = []
  mutating func push(_ value: Int, by precedes: (Int, Int) -> Bool) { storage.append(value)
    var child = storage.count - 1
    while child > 0 { let parent = (child - 1) / 2
      guard precedes(storage[child], storage[parent]) else { break }
      storage.swapAt(child, parent)
      child = parent } }
  mutating func pop(by precedes: (Int, Int) -> Bool) -> Int? { guard let first = storage.first else { return nil }
    let last = storage.removeLast()
    guard !storage.isEmpty else { return first }
    storage[0] = last
    var parent = 0
    while true { let left = parent * 2 + 1, right = left + 1
      var best = parent
      if left < storage.count, precedes(storage[left], storage[best]) { best = left }
      if right < storage.count, precedes(storage[right], storage[best]) { best = right }
      guard best != parent else { break }
      storage.swapAt(parent, best)
      parent = best }
    return first } }
// MARK: - Builders shared with CityEngineFeed
extension CityRenderer {
  // Art first drawn inline above; the feed names the same boxes instead of copying them.
  static func worksGate() -> CityVoxelStack { var stack = Stack()
      for pier in CityPlacementResolver.worksGatePiers(gate: .zero) {
        stack.box(Units.texels(pier.minX), Units.texels(pier.minY), 0, Units.texels(pier.width), Units.texels(pier.height), Units.texels(2.6), 0xAA7158) }
      stack.box(Units.texels(-1.6), Units.texels(-0.25), Units.texels(2.6), Units.texels(3.2), Units.texels(0.5), Units.texels(0.4), 0x454D61)
      return stack }
  static func scaffoldLamp(lit: Bool) -> CityVoxelStack { var stack = Stack()
      stack.box(-3, -2, -3, 6, 3, 6, 0x53535b, material: .metal)
      stack.box(-2, 1, -2, 4, 1, 4, lit ? 0xffd18b : 0x9b8e75, material: .glass, emission: lit ? 255 : 0)
      return stack }
  static func freightLift() -> CityVoxelStack {
        var lift = Stack(silhouetteInk: false)
        let r = Units.texels(1.3), side = r * 2
        lift.box(-r, -r, -1, side, side, 2, 0x303A46, material: .metal)
        for x in [-r + 2, 1] {
          lift.box(x, -r + 2, 1, r - 3, side - 4, 1, 0x677380, material: .metal)
          for y in stride(from: 6 - r, to: r - 3, by: 5) {
            lift.box(x + 2, y, 2, r - 7, 1, 1, 0x505C66, material: .metal)
          }
        }
        for s in [-1, 1] {
          let edge = s < 0 ? -r : r - 2
          for i in stride(from: 4 - r, to: r - 5, by: 7) {
            lift.box(i, edge, 1, 4, 2, 2, 0xE7B348)
            lift.box(edge, i, 1, 2, 4, 2, 0xE7B348)
          }
          for t in [-1, 1] {
            lift.box(s * (r - 2) - 1, t * (r - 2) - 1, 1, 3, 3, 3, 0xFFE18B, material: .glass, emission: 170)
          }
        }
        return lift }
  static func deckVent() -> CityVoxelStack { let fan = Units.flightDeckFan
         
          var stack = Stack()
          stack.box(-fan.lengthTexels / 2, -fan.widthTexels / 2, -1, fan.lengthTexels, fan.widthTexels, fan.heightTexels, 0x9BA39E, material: .metal)
          stack.box(-13, -7, 1, 26, 14, 1, 0x34454B, material: .metal)
          for side in [-14, 13] { stack.box(side, -5, 1, 1, 10, 1, 0xDAB778, material: .metal) }
          return stack }
  static func cordonPole(height h: Int, width w: Int) -> CityVoxelStack { .sculpt { s in
          let r = w / 2 + 2, rail: UInt32 = 0x53616D
          for side in [-1, 1] { for leg in [-1, 1] { s.box(r * side - 1, r * leg - 1, 0, 3, 3, h - 13, rail, material: .metal) }
            for i in 0..<3 { s.box(-14 + i * 9, side * 12 - 3, 0, 8, 7, i == 1 ? 9 : 6, 0xB39B70) } }
          for z in stride(from: 12, to: h - 20, by: 19) { s.box(-r, -r, z, 2 * r, 2 * r, 2, rail, material: .metal)
            for i in 0..<9 { let u = 2 * r * i / 8 - r
              s.box(u, r, z + 2 * i, 2, 2, 4, 0x8B999B, material: .metal); s.box(r, -u, z + 2 * i, 2, 2, 4, 0x83949B, material: .metal) } }
          s.joint(.init(7, 5, 0, 12, 10, 14, 0x5F6A56, .metal), .init(9, 15, 6, 8, 1, 5, 0x263340), .init(-19, -3, h - 16, 38, 6, 4, rail, .metal))
          for i in -1...1 { let x = i * 15 - 6, y = abs(i) * 3, z = h - 13 - abs(i)
            s.joint(.init(x, y - 5, z, 13, 10, 12, 0x394455, .metal), .init(x - 1, y - 4, z + 11, 15, 12, 2, 0x8C999E, .metal))
            for j in 0..<3 { s.box(x + 1, y + 3 + j, z + 1 + j * 3, 11, 3, 3, Frame.floodlightColor, material: .glass, emission: 235) } } } }
  static func supplyBoat(own: Bool) -> CityVoxelStack { .sculpt(CityVoxelWatercraft.rowboatHull()) { s in
          Props.packedCrate(&s, x: 1, y: -4, z: 2, size: 8)
          if own { s.box(-9, 0, 3, 1, 1, 11, 0x724F32); s.box(-8, 0, 11, 5, 1, 3, SiteState.Enamel.owner) }
        } }
  static func wreck(of body: CityVoxelStack, hauling: Bool, nose: Int) -> CityVoxelStack { .sculpt(body) { s in
        s.carve(x: 12, y: -18, z: 8, w: 32, d: 36, h: 28, char: 0x493831)
        s.carve(x: 18, y: -6, z: 12, w: 26, d: 24, h: 25)
        if hauling { s.box(nose - 4, -2, 8, 11, 4, 4, 0x9EA4AD, material: .metal) } } }
  static func compoundAwning(_ w: Int, _ d: Int, depth: Int, horizontal: Bool) -> CityVoxelStack {
          var sheet = Stack()
          sheet.box(-w / 2, -d / 2, 0, w, d, depth - 2, 0x485569, material: .metal)
          let run = horizontal ? w : d, span = horizontal ? d : w, rib = Units.texels(0.48)
          for i in stride(from: 0, to: run, by: rib) {
            let edge = min(rib, run - i), offset = i - run / 2
            sheet.box(horizontal ? offset : -span / 2, horizontal ? -span / 2 : offset, depth - 2,
                      horizontal ? edge : span, horizontal ? span : edge, 1, 0x788C97, material: .metal)
            sheet.box(horizontal ? offset : -span / 2, horizontal ? -span / 2 : offset, depth - 1,
                      horizontal ? 2 : span, horizontal ? span : 2, 1, 0xA3B0AC, material: .metal) }
          let rail = Units.texels(0.11)
          for side in [-span / 2, span / 2 - rail] {
            sheet.box(horizontal ? -run / 2 : side, horizontal ? side : -run / 2, depth - 1,
                      horizontal ? run : rail, horizontal ? rail : run, 1, 0x34495F, material: .metal)
          }
          return sheet }
  static func compoundColumn(height: Int) -> CityVoxelStack {
            var column = Stack(silhouetteInk: false)
            column.box(-4, -4, 0, 8, 8, 8, 0x404D5C, material: .metal)
            column.box(-2, -2, 8, 4, 4, height - 8, 0x94A7AF, material: .metal)
            column.box(-3, -3, height - 8, 6, 6, 5, 0xEFC05A, material: .metal)
            return column }
  static func cropCircle() -> CityVoxelStack {
        var s = Stack(baseZ: 1)
        let cell = 3
        for x in stride(from: -54, to: 54, by: cell) { for y in stride(from: -54, to: 54, by: cell) {
            let cx = x + 1, cy = y + 1, r2 = cx * cx + cy * cy, inner = (11 * 11..<19 * 19).contains(r2) || (27 * 27..<36 * 36).contains(r2)
            guard inner || (43 * 43..<54 * 54).contains(r2) else { continue }
            let dark: UInt32 = inner ? 0x646C42 : 0x545F37
            s.box(x, y, 0, cell, cell, 1, dark, material: .foliage)
            let grain = ((x / cell * 13) ^ (y / cell * 7)) & 7, straw: UInt32 = grain < 3 ? 0xA69C69 : 0x7E8050
            if abs(cx) > abs(cy) { s.box(x + grain % cell, y, 0, 1, cell, 1, straw, material: .foliage) } else { s.box(x, y + grain % cell, 0, cell, 1, 1, straw, material: .foliage) } }
        }
        return s }
  static func tractorCrystal() -> CityVoxelStack {
      Stack.sculpt { s in
        s.box(-9, -9, -4, 18, 18, 7, 0x426660, material: .metal)
        s.box(-7, -7, 3, 14, 14, 6, 0x39C8A9, material: .glass, emission: 178)
        s.box(-5, -5, 9, 10, 10, 6, 0x8CFFCC, material: .glass, emission: 239)
        s.box(-2, -2, 15, 4, 4, 3, 0xF5FFCE, emission: 255) } }
  // One-line doors to private helpers, so there is one owner per rule.
  func engineIsland(_ p: CityPlot, _ pose: SitePose, waterfall: Bool) -> (model: Model, w: Int, d: Int, variant: Int, era: SiteState.Era, rock: Int) { let r = islandRecipe(p, pose, waterfall: waterfall); return (.init(r.model.key, r.model.build), r.w, r.d, r.variant, r.era, r.rock) }
  func engineLantern(at p: CGPoint, lighting: CityLighting.Sample, baseZ: Float = 0) -> (model: Model, angle: Int)? { lantern(at: p, lighting: lighting, baseZ: baseZ).map { ($0.model, $0.angle) } }
  func engineRoof(_ p: CityPlot, _ b: BuildingSpec, _ v: VoxelPavilion) -> CityVoxelBuildings.RoofLayout { voxelRoofLayout(p, b, v) }
  func enginePavilion(_ p: CityPlot, _ b: BuildingSpec, _ v: VoxelPavilion) -> CityVoxelStack { pavilionStack(p, b, v) }
  func engineRoofAnchor(_ p: CityPlot, _ b: BuildingSpec) -> CityWorldAnchor { pavilionRoof(p, b) }
  func enginePlotTrees(_ p: CityPlot, stage: Int, court: CGRect?, _ visit: (Tree) -> Void) { forEachPlotTree(p, stage: stage, court: court, visit) }
  func engineFixture(_ m: Model, at p: CGPoint) -> Model { damagedFixture(m, at: p) }
  func engineFurniture(_ p: CityPlacementPlan.Prop) -> Model { furniture(p) }
  func engineCafes(_ visit: (Int, CGPoint, [CGPoint], CGFloat) -> Void) { cafes(in: .infinite, lift: 0, visit: visit) }
  func enginePlazas(_ plots: [CityPlot], court: CGRect?, _ visit: (Int, PlazaFixture, CityWorldAnchor) -> Void) { plazaFixtures(in: .infinite, plots: plots, court: court) { i, f, at, _ in visit(i, f, at) } }
  func engineFestivals(_ plots: [CityPlot], _ strengths: [String: Double], night: Double, _ visit: (CityPlot, Double) -> Void) { festivals(plots, strengths, night: night, visit) }
  func engineSurfaceZ(_ p: CityPlot) -> CGFloat { surfaceZ(p) }
  static func engineFountain(_ frame: Int, lit: Bool = false, pressure: Int = 2, water: Bool = true) -> Model { fountain(frame, lit: lit, pressure: pressure, water: water) }
  static func engineFountainFrame(beat: Double, speed: Double, phase: Double, still: Bool) -> Int { fountainFrame(beat: beat, speed: speed, phase: phase, reduceMotion: still) }
  static func engineCart(_ frame: Int, bounce: Int, lit: Bool) -> Model { cart(frame, bounce: bounce, lit: lit) }
  static func engineLandingPad(radius: CGFloat, rescue: Bool) -> Model { landingPad(radius: radius, rescue: rescue) }
  static var engineBridge: [CityVoxelStack] { bridgeSections }
  static var engineReeds: [(world: CGPoint, height: CGFloat)] { riverReeds.compactMap { clump in clump.stems.map(\.height).max().map { (CGPoint(x: clump.world.x, y: clump.world.y), $0) } } }
}
