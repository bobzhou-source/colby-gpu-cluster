import AppKit
import CoreGraphics
import CoreText
import VoxelEngine
import SwiftUI
import simd
private typealias Anchor3D = CityWorldAnchor
private typealias Props = CityVoxelProps
private typealias Units = CityScale
private typealias Buildings = CityVoxelBuildings
private typealias Grid = CityPixelGrid
private typealias Fantasy = CityVoxelFantasy
private typealias Eldritch = CityVoxelEldritch
private typealias FX = CityFantasyFX
private typealias Director = CityWorldDirector
private typealias Weather = CityWeatherFX
private typealias Paint = CalmCityStyle
private typealias Iso = IsoProjection
private typealias Fixture = Units.Prop
private typealias CanvasInk = CityInk
private typealias Stack = CityVoxelStack
private typealias Day = CityPalette.Sample
private typealias Dragon = CityDragonScene
private typealias Civic = CityVoxelCivic
private typealias Bridge = CityBridge
private typealias Signal = CityTelemetryDirectives
private typealias TreeModel = CityVoxelTree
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
private extension CGRect { func padded(_ x: CGFloat, _ y: CGFloat) -> Self { insetBy(dx: -x, dy: -y) } }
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

/// Paint handed to a layer of the engine. A copy carries its own transform and opacity.
struct CityInk {
  enum Shading {
    case color(Color)
    case tiledImage(CGImage, origin: CGPoint, scale: CGFloat)
    case linearGradient(Gradient, startPoint: CGPoint, endPoint: CGPoint)
  }
  private let canvas: InkCanvas
  let displayScale: CGFloat
  var transform = CGAffineTransform.identity, opacity: Double = 1, blendMode = CGBlendMode.normal
  static func engine(_ canvas: InkCanvas, display: CGFloat, _ paint: (inout Self) -> Void) {
    var ink = Self(canvas: canvas, displayScale: display)
    paint(&ink)
  }
  private var pen: InkPen { .init(t: transform, opacity: opacity, blend: blendMode, clip: nil) }
  mutating func scaleBy(x: CGFloat, y: CGFloat) { transform = transform.scaledBy(x: x, y: y) }
  mutating func translateBy(x: CGFloat, y: CGFloat) { transform = transform.translatedBy(x: x, y: y) }
  func fill(_ path: Path, with ink: Shading, style: FillStyle = .init()) {
    guard !path.isEmpty else { return }
    let shape = path.cgPath, eo = style.isEOFilled, aa = style.isAntialiased
    switch ink {
    case .color(let color): canvas.fill(shape, pen, evenOdd: eo, antialias: aa, color: CGContext.Pigment.rgba(color))
    case let .tiledImage(image, origin, scale): canvas.tiled(shape, pen, evenOdd: eo, antialias: aa, image: image, origin: origin, tileScale: scale)
    case let .linearGradient(gradient, start, end):
      canvas.gradient(shape, pen, evenOdd: eo, antialias: aa, from: start, to: end, stops: gradient.stops.map { (CGContext.Pigment.rgba($0.color), $0.location) })
    }
  }
  func draw(_ image: CGImage, in rect: CGRect, interpolation: CGInterpolationQuality = .none) {
    canvas.image(image, in: rect, pen, quality: interpolation)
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
    canvas.quartz([text.string, rect.minX, rect.minY, rect.width, rect.height], covering: rect, pen) { raw in
      raw.textMatrix = .identity
      raw.translateBy(x: rect.minX, y: rect.maxY)
      raw.scaleBy(x: 1, y: -1)
      let area = CGPath(rect: CGRect(origin: .zero, size: rect.size).insetBy(dx: -0.25, dy: -0.25), transform: nil)
      CTFrameDraw(CTFramesetterCreateFrame(text.setter, CFRange(), area, nil), raw)
    }
  }
  func draw(_ text: ResolvedText, at point: CGPoint, anchor: UnitPoint = .center) {
    let size = text.measure(in: CGSize(width: 4096, height: 4096))
    draw(text, in: CGRect(x: point.x - anchor.x * size.width, y: point.y - anchor.y * size.height, width: size.width, height: size.height))
  }
}

private extension CityInk {
  func shaded(_ alpha: Double) -> Self { guard alpha != 1 else { return self }
    var ink = self; ink.opacity *= alpha; return ink }
  func paint(_ path: Path, _ color: Color) { fill(path, with: .color(color), style: .init(antialiased: false)) }
  func paint(_ rect: CGRect, _ color: Color) { paint(Path(rect), color) }
  func outline(_ path: Path, _ color: Color, _ width: CGFloat) {
    canvas.stroke(path.cgPath, pen, width: width, color: CGContext.Pigment.rgba(color)) }
  func pixels(_ color: Color, _ build: (inout Path) -> Void) { paint(Path(build), color) }
  func translated(_ p: CGPoint) -> Self { var ink = self; ink.translateBy(x: p.x, y: p.y); return ink } }
struct Retained<Key: AnyObject, Value: AnyObject> { private let storage = NSCache<Key, Value>()
  init(limit: Int) { storage.countLimit = limit }
  func cached(_ key: Key, _ make: () -> Value) -> Value { if let value = storage.object(forKey: key) { return value }
    let value = make()
    storage.setObject(value, forKey: key)
    return value } }
private extension CityWorldAnchor { init(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat = 0) { self.init(x: x, y: y, z: z) }
  init(_ point: CGPoint, _ z: CGFloat = 0) { self.init(point.x, point.y, z) } }
// MARK: - Frame composition
struct CityRenderer { let scape: CityScape, staticPaths: CitySceneStaticPaths, reduceMotion: Bool
  var densityStages: [String: Int] = [:], isInteracting = false, voxelFrame: CityVoxelFrame?, sitePoses: [String: SitePose] = [:]
  var telemetry: CityTelemetryDirectives?
  var isolateIsland = false, outputScale: CGFloat?, separatePrecipitation = false
  var buildingPlans: [BuildingID: BuildingPlan] = [:], atmosphere = CityAtmosphere.june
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
  /// Names, routes, selection and freshness alone, for the engine: it draws the world, this draws what lies over it.
  func drawTags(context: inout CityInk, size: CGSize, sample: CityPalette.Sample, camera: CityCamera, band: ZoomBand,
                frame: CityFrameState, refreshState: SnapshotRefreshState, selectedPlotID: String?, route: CityRoute?) {
    let time = reduceMotion ? 0 : frame.beat, display = context.displayScale
    let field = Frame(sample: sample, frame: frame, time: time, flash: 0, cameraScale: camera.scale, displayScale: display, outputScale: outputScale)
    let plan = CityRenderPlan(scape: scape, staticPaths: staticPaths, camera: camera, size: size, band: band), renderer = configured(frame, field)
    let stops = route.map { renderer.routeStops(for: $0, camera: camera) } ?? [], pennants = renderer.routePennants(context: context, stops: stops)
    renderer.drawRouteStakes(context: &context, stops: stops)
    var exclusions = pennants.map(\.reach)
    if let king = frame.fantasy.yellowKing {
      let box = king.footprint.cityBox(king.floor, king.z + Eldritch.yellowKingHeight)
      exclusions.append(camera.placing(box.projectedBounds).cityInset(-6)) }
    if let dragon = frame.fantasy.dragon { exclusions.append(camera.placing(Dragon.bounds(at: Iso.project(dragon.x, dragon.y, dragon.z), angle: bearing(dragon.heading)))) }
    renderer.drawLabels(context, plan, camera, detail: field.detail.fittings, avoiding: exclusions)
    renderer.drawRoutePennants(context: &context, pennants: pennants)
    if let selectedPlotID, let selected = scape.plots.first(where: { $0.id == selectedPlotID }) {
      var world = context
      world.translateBy(x: camera.translation.width, y: camera.translation.height); world.scaleBy(x: camera.scale, y: camera.scale)
      renderer.drawSelectionOutline(context: &world, plot: selected) }
    renderer.drawFreshnessOverlay(context: &context, size: size, state: refreshState, shrouded: frame.directives.shroud)
  }
  func configured(_ frame: CityFrameState, _ field: CityVoxelFrame) -> Self {
    var renderer = self
    let directives = frame.directives
    (renderer.telemetry, renderer.power, renderer.atmosphere) = (directives.telemetry, directives.power, frame.atmosphere)
    renderer.buildingPlans = frame.buildingPlans
    (renderer.sitePoses, renderer.roadCondition) = (frame.sitePoses, frame.roadCondition)
    (renderer.ruinTiers, renderer.ruinAprons, renderer.ruinTime) = (directives.ruinTiers, frame.ruinAprons, field.time)
    renderer.voxelFrame = field
    return renderer
  }
  // MARK: - Shared drawing primitives
  struct Model { let key: String, build: () -> CityVoxelStack
    init(_ key: String, _ build: @escaping () -> CityVoxelStack) { (self.key, self.build) = (key, build) }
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
        if crack { for j in 0..<4 { strip((lo + hi) / 2 - 2 + j % 2 * 2, h - 3 * (j + 1), 3, 12, 3, 0x403B37) } } } } } }
  private static func sky(_ sample: Day, _ atmosphere: CityAtmosphere) -> CityPixelLighting.Sky {
    CityVoxelCache.shared.sky(time: CityPixelLighting.Sky.epoch(sample), grade: atmosphere.grade,
                              peak: CityPixelLighting.Sky.peak(atmosphere.sunPeak))
  }
  struct PlazaFixture { enum Kind: String { case fountain, cart }
    let kind: Kind, radius: CGFloat
    func point(in plaza: CityPlaza) -> CGPoint { kind == .fountain ? xy(plaza.x, plaza.y) : plaza.cart } }
  static let plazaFixtures: [PlazaFixture] = [.init(kind: .fountain, radius: CityPlaza.fountainRadius),
    .init(kind: .cart, radius: CityPlaza.cartRadius)]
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
    } } }
struct CityRenderPlan { let visibleRect: CGRect
  // Bodies, local lights and offscreen shadow casters use separate bounds.
  let visiblePlots: [CityPlot], lightPlots: [CityPlot]
  let band: ZoomBand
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
    self.band = band
    Self.last = (staticPaths.agentLayoutID, scape.observationID, self) } }
// MARK: - World materials and effects
extension CityRenderer {
  func densityStage(for plot: CityPlot) -> Int { densityStages[plot.id] ?? 0 }
  func vacantLot(for plot: CityPlot) -> Wear? {
    guard !plot.isCivic, !rebuilding(plot.id), worldSnapshot?.craters[plot.id] == nil, power.sites[plot.id]?.reclaimed == true else { return nil }
    return power.wear(for: plot.id) }
  private func forEachPlotTree(_ plot: CityPlot, stage: Int, court: CGRect?, _ visit: (Tree) -> Void) {
    for tree in plot.trees where CityDensity.isRevealed(tree.revealStage, at: stage) && court?.intersects(xy(tree.x, tree.y).citySquare(TreeModel.model(for: tree).canopyRadius(tree))) != true {
      visit(tree) } }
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
  static let hammererBlockers: [WorldSpace.Statics.Tag: CGFloat] = [.building: 0.2, .shop: 0.25, .tree: 0.2, .lamp: 0.2, .prop: 0.2, .fixture: 0.2, .parkedCar: 0.2, .activity: 0.2, .road: 0.1]
  static func civicCourt(plot: CityPlot, snapshot: WorldSnapshot?, crashed: Bool = false, wear: Wear = 0,
                         intact: (() -> Model)? = nil) -> (trees: [Tree], fountain: Model?) {
    let damaged = crashed || snapshot?.craters[plot.id] != nil, trees = damaged ? [] : plot.trees
    guard plot.civicArchetype.hasCourt, snapshot?.plots[plot.id]?.life != .surveyed else { return (trees, nil) }
    if damaged { return (trees, Model("civic.fountain.broken.\(wear.wearByte)") { Props.brokenIslandFountain(wear: wear) }) }
    return (trees, intact?() ?? fountain(0)) }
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
  static let civicFountainCenter = xy(11, 10.6)
// MARK: - Damaged plots and repair crews
  func ruinTier(for plot: CityPlot) -> RuinTier? { ruinTiers == nil ? RuinTier.tier(for: plot) : ruinTiers?[plot.id] }
  func ruinClearsLeisure(at point: CGPoint) -> Bool { if ruinTiers != nil { return ruinAprons.contains { $0.contains(point) } }
    return scape.plots.contains { CityVoxelRuins.apron(of: $0).contains(point) && ruinTier(for: $0)?.dark == true } }
  private static let warningSteps = [2, 1, 0, 1, 2, 2, 2, 2, 1, 0, 1, 2, 2, 2, 2, 2]
  func ruinWarning(for plot: CityPlot) -> Int { guard !reduceMotion else { return 2 }
    return Self.warningSteps[((Int(ruinTime * 5) &+ Int(CityRandom.stringHash(plot.id))) & 15)] }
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
  func visitCamps(in visible: CGRect, _ visit: (Int, CitySceneStaticPaths.Campground) -> Void) { let keepout = staticPaths.canyon?.bay
    for (i, camp) in staticPaths.campgrounds.enumerated() where visible.contains(camp.center.cityProjection) && keepout?.isWithin(6, of: camp.center) != true { visit(i, camp) } }
  func campState(_ i: Int, _ camp: CitySceneStaticPaths.Campground, _ frame: CityFrameState, _ date: Date) -> CityCampgroundState {
    .init(roster: frame.campground, camp: i, center: camp.center, seed: camp.seed, policy: frame.policy, beat: frame.beat, date: date, stokedAt: frame.campfireStokes[i], reduceMotion: reduceMotion) }
  func gatherDistrictLights(into field: CityVoxelFrame, plan: CityRenderPlan, visible: CGRect) {
    for plot in plan.visiblePlots where !plot.isCivic {
      guard let site = field.directives.sites[plot.id], site.axes[.burn].age > 0,
            let roof = eraHost(for: plot) ?? visiblePavilions(for: plot).first else { continue }
      let anchor = pavilionRoof(plot, roof), beta = site.depth(.burn)
      field.add(CityMedicalLights.burnoutBeacon(at: SIMD3(Float(anchor.x), Float(anchor.y), Float(anchor.z)), beta: beta, scale: beta,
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
    return .init(head: head, direction: n, integrity: x, level: level, abyssal: charged) }
  func engineLantern(at point: CGPoint, lighting: CityLighting.Sample, baseZ: Float = 0) -> (model: Model, angle: Int)? {
    guard let lamp = lampFixture(at: point, baseZ: baseZ) else { return nil }
    let off = lamp.level == 0, abyssal = lamp.abyssal, x = lamp.integrity, n = lamp.direction
    let intensity = lamp.level * max(abyssal ? 0.55 : 0, voxelFrame?.localIntensity ?? lighting.localLightIntensity)
    let step = min(8, Int((intensity * 8).rounded()))
    let b = Int((Structure.bend(x) / 16).rounded()), g = Int((2 * Curve.ss(0.2, 0.6, x)).rounded())
    let angle = b == 0 ? 0 : bearing(CGFloat(atan2(n.y, n.x)))
    let model = Model("prop.lantern.\(step).\(off).\(abyssal).b\(b).g\(g)") {
      Props.lantern(emission: UInt8(step * 30), blackedOut: off, abyssal: abyssal, bend: Float(b) * .pi * 16 / 180, glass: Float(g) / 2) }
    return (model, angle) }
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
  private struct DeckModel: Sendable {
    let key: String, build: @Sendable () -> Stack
    init(_ key: String, _ build: @escaping @Sendable () -> Stack) { self.key = key; self.build = build }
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
  // MARK: - Works quarter and civic islands
  func isCivicRoadPoint(_ point: (CGFloat, CGFloat), chasm: CityBay?) -> Bool { Self.isCivicRoadPoint(point, chasm: chasm, gate: scape.worksGate) }
  nonisolated static func isCivicRoadPoint(_ point: (CGFloat, CGFloat), chasm: CityBay?, gate: CGPoint?) -> Bool { guard let chasm else { return false }
    return chasm.isWithin(0.5, of: xy(point.0, point.1)) || gate.map { point.1 >= $0.y - 1.2 && point.0 >= $0.x - 1.5 } == true }
  nonisolated static func cargoCount(_ pose: SitePose, cpu: Double) -> Int {
    Int(((6 * Double(pose.theta) + 4 * Double(pose.burn)) * Double(pose.h) + 0.5 * min(1, cpu)).rounded())
  }
  nonisolated static let annexVents = [xy(4.6, 13.2), xy(7.4, 13.2)]

}
// MARK: - Golem meadow
enum CityFantasyFX {
  static let texel = Grid.texel
  static func color(_ hex: UInt32) -> Color { tint(Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255) }
  fileprivate struct Particles { var base = Path(), middle = Path(), top = Path()
    typealias Ink = (UInt32, Double)
    func draw(_ context: inout CityInk, _ low: Ink, _ mid: Ink, _ high: Ink? = nil) { fill(&context, base, low.0, low.1)
      fill(&context, middle, mid.0, mid.1)
      if let high { fill(&context, top, high.0, high.1) } } }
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
enum VolumetricPlume {
  static func illuminate(_ field: CityVoxelFrame, _ p: SIMD3<Float>, to q: SIMD3<Float>? = nil, color: UInt32, power: Float) {
    illuminate(p, to: q, color: color, power: power) { field.add($0) } }
  static func illuminate(_ p: SIMD3<Float>, to q: SIMD3<Float>?, color: UInt32, power: Float, _ add: (CityPixelLight) -> Void) {
    add(.world(p, color, 8, power))
    if let q { add(.world((p + q) / 2, color, 5, power * 0.48)); add(.world(q, color, 3, power * 0.48)) } } }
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
      if seen(site.x, site.y, eyeZ) { field.add(.world(world(site.x + Units.world(10) * Eldritch.cthulhuScale, site.y - Units.world(2) * Eldritch.cthulhuScale, eyeZ), 0x9FFFE0, Float(Units.world(12) * Eldritch.cthulhuScale), 2.6 * Float(CitySkyOmens.phi(cthulhu.abyss)))) }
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
  nonisolated static func wreckPose(_ crash: Crash, in snapshot: WorldSnapshot) -> (point: CGPoint, heading: CGVector) {
    if crash.tow >= 0, let crew = snapshot.crews.first(where: { $0.slot == Int(crash.tow) }) {
      let h = crew.lane.tangent(crew.prevS + (crew.s - crew.prevS) * snapshot.alpha)
      return (crew.position(snapshot.alpha).cityShift(h, -1.3), h) }
    return (crash.point ?? snapshot.field.center(crash.cell), .init(dx: 1, dy: 0.57)) }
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
  } }
// Flight culling, picking and sunlight share bounds in coarse sculpt texels.
enum CityDragonScene {
  private static let sculptPitch = CGFloat(Fantasy.skySculptDensity) * Fantasy.dragonScale * FX.texel
  static func bounds(at anchor: CGPoint, angle: Int, rise: CGVector = CGVector(dx: 0, dy: -1)) -> CGRect {
    let axisX = Stack.screenDirection(local: CGVector(dx: 1, dy: 0), angleStep: angle)
    let axisY = Stack.screenDirection(local: CGVector(dx: 0, dy: 1), angleStep: angle), midX = anchor.x - 9 * axisX.dx * sculptPitch + 19.5 * rise.dx * sculptPitch
    let midY = anchor.y - 9 * axisX.dy * sculptPitch + 19.5 * rise.dy * sculptPitch, rx = (43 * abs(axisX.dx) + 36 * abs(axisY.dx) + 19.5 * abs(rise.dx)) * sculptPitch + 3
    let ry = (43 * abs(axisX.dy) + 36 * abs(axisY.dy) + 19.5 * abs(rise.dy)) * sculptPitch + 3
    return region(midX - rx, midY - ry, 2 * rx, 2 * ry) }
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
  private func surfaceZ(_ plot: CityPlot) -> CGFloat { plot.isCivic ? sitePose(for: plot).deckZ : Units.plotSlabHeight }
  // MARK: Cluster mood
  // Match the baked terrain wash on live podiums and decals.
  func plotSnow(_ id: String) -> UInt8 {
    guard let field = worldSnapshot?.field, let i = field.ordinal[id] else { return 0 }
    return field.plotSnow[Int(i)] }

  nonisolated static let dogWalkOrbit = CGSize(width: 0.9, height: 0.6), dogWalkLead = 0.75, dogWalkSpread: CGFloat = 1.1
  nonisolated static let picnicSitters: [(dx: CGFloat, dy: CGFloat, faceX: CGFloat, label: String)] = [(0.44, -0.44, -1, "e"), (-0.44, 0.44, 1, "w")], picnicCorgiOffset = xy(0.25, 0.85)
  static let gardenBedOffset = xy(0.6, 0), wateringCanOffset = xy(0.2, 0.35)
  nonisolated static let ballGameReach: CGFloat = 1.25 }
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
  nonisolated static let riverIslandTrees: [Tree] = { let islandMid = (CityScape.riverIslandRange.lowerBound + CityScape.riverIslandRange.upperBound) / 2
    return [(CGFloat(-1.4), CGFloat(0.8)), (CGFloat(1.6), CGFloat(0.6))].map { offset, size in
      let world = CityScape.riverPoint(islandMid + offset * 0.012, lateral: CityScape.riverIslandLateral + offset)
      return Tree(x: world.x, y: world.y, size: size) } }()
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
    return (world: world, stems: stems, phase: Double(station.index) * 0.62) } }
// MARK: - Bank profile and clipping
enum CityWaterline { static let surfaceZ: CGFloat = -0.55, turfZ: CGFloat = -0.12, clayZ: CGFloat = -0.36
  static var screenDrop: CGFloat { -surfaceZ * Iso.fz } }
extension CityRenderer {
  static func balloonAnchor(model: CityWorldDirector.Balloon, bounds: CGRect) -> CityWorldAnchor { let progress = (model.x + 10) / 180
    return .init(x: bounds.minX + (0.12 + 0.76 * progress) * bounds.width, y: bounds.minY + (0.78 - 0.56 * progress) * bounds.height + model.sway * 1.8, z: model.z + model.bob + 2.2 - 5 * 1.45) }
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
  private static let bridgeSections: [Stack] = {
    let bridge = Props.bridgeSpan(aboveWaterOnly: true), half = Float(Bridge.deck.height * CityScale.density(CityScale.bridgeScale) / 2).rounded()
    return (0..<6).map { i in
      bridge.section(fromY: -half + (2 * half * Float(i) / 6).rounded(), toY: -half + (2 * half * Float(i + 1) / 6).rounded())
    }
  }() }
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
    fillPath() } }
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
  private func drawLabels(_ overlay: CanvasInk, _ plan: CityRenderPlan, _ camera: CityCamera, detail: Double, avoiding exclusionRects: [CGRect]) { let scale = camera.scale, viewport = plan.visibleRect
    let compact = detail < 0.5
    let screen = region(0, 0, viewport.width * scale, viewport.height * scale).cityInset(5), rasterScale = max(1, overlay.displayScale.rounded(.up))
    let layer = overlay.shaded(0.88 + 0.12 * detail)
    // One machine may stand on several plots. It is named once, on the first of them that has room.
    var reserved = exclusionRects, named: Set<String> = []
    reserved.reserveCapacity(reserved.count + plan.visiblePlots.count)

    // A tag must sit on or beside its own machine: "2 free" over a neighbour's block is a wrong answer.
    let grounds = Dictionary(grouping: plan.visiblePlots, by: { $0.isCivic ? $0.id : $0.node.name }).mapValues { plots -> Path in
      let lot = plots.reduce(CGRect.null) { $0.union($1.footprint) }, z = surfaceZ(plots[0])
      return cityClosedPath(IsoProjection.corners(lot, z: z).map { camera.apply($0) }) }
    func rank(_ plot: CityPlot) -> Int { plot.node.freeGPUCount > 0 ? 0 : Self.trouble(plot.node) != nil ? 1 : plot.isCivic ? 3 : 2 }
    let plots = plan.visiblePlots.filter { plot in
      guard compact else { return true }
      // From afar a cold ruin already says "free"; its name returns on hover or on the way in. A broken machine must speak up.
      return plot.gpuIndex == 1 && (!plot.isCivic || plot.facts.load.h > 0 || Self.trouble(plot.node) != nil) }
    for (_, plot) in plots.enumerated().sorted(by: { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }) {
      let z = surfaceZ(plot), own = plot.isCivic ? plot.id : plot.node.name
      guard !named.contains(own) else { continue }
      let lot = compact && !plot.isCivic ? plan.visiblePlots.lazy.filter { !$0.isCivic && $0.node.name == plot.node.name }.reduce(CGRect.null) { $0.union($1.footprint) } : plot.footprint
      let corner = CGPoint(x: lot.maxX, y: lot.maxY)
      var anchor = Iso.project(corner, sitePoses[plot.id]?.plane.height(corner) ?? z)
      if plot.isCivic, z < 0, let canyon = staticPaths.canyon, !canyon.depthClip.contains(anchor) {
        // Moorings can sit well below the near rim; never put their label on the meadow.
        anchor = Iso.project(plot.middle, z)
        guard canyon.depthClip.contains(anchor) else { continue } }
      let foot = camera.apply(anchor)
      guard screen.contains(foot) else { continue }
      let free = compact && plot.node.freeGPUCount > 0, broken = compact && Self.trouble(plot.node) != nil && !plot.node.jobs.contains { $0.state == "RUNNING" }
      guard let plate = Self.nameplate(.init(host: Self.tag(plot, compact: compact), scale: rasterScale, tone: free ? .open : broken ? .broken : .plain)) else { continue }
      let minimum = SiteState.compactNameScale, factor = minimum + (1 - minimum) * detail
      let size = CGSize(width: (plate.size.width * factor).rounded(), height: (plate.size.height * factor).rounded())
      func spot(_ dx: CGFloat, _ dy: CGFloat) -> CGRect { region((foot.x - size.width * 0.5 + dx).rounded(), (foot.y + dy).rounded(), size.width, size.height) }
      var best: CGRect?, tip: CGPoint?
      if !compact {
        // Close in, neighbours stand shoulder to shoulder: the name hangs over its own roof and points at it. When the
        // roof is out of view or taken, it slides down the front of the same building.
        let roof = drawnBuildingSolids(for: plot).max { $0.maxZ < $1.maxZ }.map { Iso.project($0.footprint.cityCenter.x, $0.footprint.cityCenter.y, max(z, $0.maxZ)) } ?? Iso.project(plot.middle, z)
        let top = camera.apply(roof), base = camera.apply(Iso.project(plot.middle, z)), reach = Self.labelPointer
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
