import CoreGraphics
import os
import Foundation
import SwiftUI
import simd
typealias CityPair = (CGFloat, CGFloat)
typealias CityLine = [CityPair]
extension Sequence { func cityFirst<T>(_ transform: (Element) -> T?) -> T? { for item in self { if let value = transform(item) { return value } }
    return nil } }
extension Array { var cityEdges: Zip2Sequence<Self, ArraySlice<Element>> { zip(self, dropFirst()) }
  func cityRibbon<P>(_ left: (Element) -> P, _ right: (Element) -> P) -> [P] { var points: [P] = []
    points.reserveCapacity(count * 2)
    for step in self { points.append(left(step)) }
    for step in reversed() { points.append(right(step)) }
    return points } }
extension CGVector { var cityNormal: Self { Self(dx: -dy, dy: dx) }
  func cityScaled(_ s: CGFloat) -> Self { Self(dx: dx * s, dy: dy * s) } }
extension CGPoint { func cityMid(_ b: Self) -> Self { Self(x: (x + b.x) / 2, y: (y + b.y) / 2) }
  func cityUnit(to b: Self) -> CGVector { let d = cityDistance(b)
    guard d > 0 else { return .zero }
    return .init(dx: (b.x - x) / d, dy: (b.y - y) / d) }
  init(city pair: CityPair) { self.init(x: pair.0, y: pair.1) }
  init(city p: SIMD3<Float>) { self.init(x: CGFloat(p.x), y: CGFloat(p.y)) }
  var cityPair: CityPair { (x, y) }
  var cityProjection: CGPoint { IsoProjection.project(x, y) }
  func cityDistance(_ p: CGPoint) -> CGFloat { hypot(x - p.x, y - p.y) }
  func cityShift(_ d: CGVector, _ t: CGFloat) -> Self { .init(x: x + d.dx * t, y: y + d.dy * t) }
  func citySquare(_ half: CGFloat) -> CGRect { centered(half, half) }
  fileprivate func centered(_ w: CGFloat, _ h: CGFloat) -> CGRect { .init(x: x - w, y: y - h, width: 2 * w, height: 2 * h) }
  func cityRotated(halfWidth w: CGFloat, halfDepth d: CGFloat, angle: CGFloat) -> CGRect { let c = abs(cos(angle)), s = abs(sin(angle))
    return centered(c * w + s * d, s * w + c * d) } }
extension CGRect { var cityCenter: CGPoint { .init(x: midX, y: midY) }
  var cityEnd: CGPoint { .init(x: maxX, y: maxY) }
  var cityCorners: [CGPoint] { [origin, .init(x: maxX, y: minY), cityEnd, .init(x: minX, y: maxY)] }
  func cityInset(_ d: CGFloat) -> CGRect { insetBy(dx: d, dy: d) }
  func cityDistance(to p: CGPoint) -> CGFloat { hypot(max(0, minX - p.x, p.x - maxX), max(0, minY - p.y, p.y - maxY)) }
  func cityBox(_ low: CGFloat, _ high: CGFloat) -> CityWorldBox { .init(x: minX, y: minY, w: width, d: height, z0: low, z1: high) }
  static func citySpan(_ a: CGPoint, _ b: CGPoint) -> CGRect { .init(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)) } }
// Sampling and culling share a clamped axis; only the requested pitch policy differs.
struct CityCellAxis: Sendable { let base, pitch: CGFloat, count: Int
  init(_ base: CGFloat, count: Int, pitch: CGFloat) { (self.base, self.count, self.pitch) = (base, count, pitch) }
  init(_ base: CGFloat, _ span: CGFloat, minimum: CGFloat) { let count = min(128, Int(ceil(span / minimum)) + 1)
    (self.base, self.count, pitch) = (base, count, max(minimum, span / CGFloat(count))) }
  init(_ base: CGFloat, _ span: CGFloat, maximum: CGFloat) { let count = max(1, Int(ceil(span / maximum)))
    (self.base, self.count, pitch) = (base, count, span / CGFloat(count)) }
  func cell(_ value: CGFloat) -> Int { Int(floor((value - base) / pitch)).clamped(to: 0...(count - 1)) }
  func position(_ i: Int, _ fraction: CGFloat = 0) -> CGFloat { base + (CGFloat(i) + fraction) * pitch } }
// All placement searches break distance ties in world row and column order.
func cityGrid(_ range: ClosedRange<Int>, around center: CGPoint, radius: CGFloat = .infinity, point: (Int, Int) -> CGPoint) -> [CGPoint] {
  var candidates: [(CGFloat, CGFloat, CGFloat)] = []
  for row in range { for col in range { let p = point(col, row), d = p.cityDistance(center)
    if d <= radius { candidates.append((d, p.y, p.x)) } } }
  candidates.sort(by: <)
  return candidates.map { .init(x: $0.2, y: $0.1) } }
struct CityWorldLayout: Sendable { enum Surface: Equatable, Sendable { case activeSidewalk, activePlaza, dryMeadowAboveValley }
  let valley: CityBay?
  private typealias SurfaceIndex = CitySceneStaticPaths.ProjectedCullIndex
  private let slabs, sidewalks, lots, asphalt: SurfaceIndex
  fileprivate let river: WorldSpace.Statics.Polygon
  init(plots: [CityPlot], network: CityRoadNetwork, lots: [CityParkingLot], river: CityLine, valley: CityBay?) {
    func index(_ rects: [CGRect]) -> SurfaceIndex { .init(bounds: rects, cellSize: 8) }
    (self.valley, self.river) = (valley, .init(points: river.map(CGPoint.init(city:)), tag: .river))
    (self.lots, slabs) = (index(lots.map(\.rect)), index(plots.compactMap { $0.isCivic ? nil : $0.footprint }))
    var paved: [CGRect] = [], walks: [CGRect] = []
    for road in network.segments where road.isGrid && road.visible(above: valley) { let rect = network.asphaltRect(for: road)
      paved.append(rect)
      if road.hasSidewalks { walks.append(rect.cityInset(-road.sidewalk)) } }
    (asphalt, sidewalks) = (index(paved), index(walks)) }
  func surface(for rect: CGRect, condition: CityRoadCondition? = nil) -> Surface? { guard valley?.intersects(rect) != true, condition?.permitsProp(rect) != false else { return nil }
    if let plaza = slabs.firstOverlap(rect) ?? lots.firstOverlap(rect) { return plaza.contains(rect) ? .activePlaza : nil }
    guard !CityBridge.gradeBounds.intersects(rect), !river.intersects(rect: rect), !asphalt.intersectsAny(rect) else { return nil }
    return sidewalks.encloses(rect) ? .activeSidewalk : .dryMeadowAboveValley }
  func podiumContains(_ point: CGPoint) -> Bool { slabs.encloses(point) }
  func podiumContains(_ rect: CGRect) -> Bool { slabs.encloses(rect) }
  static let nearBank = ceil(-CanyonTerrain.riverbedZ * IsoProjection.raySlope)
  private static let lampHalf = CityVoxelProps.lantern(emission: 0).groundFootHalfExtent
  static func lampFootprint(_ point: CGPoint) -> CGRect { point.citySquare(lampHalf) } }
extension WorldSpace {
  /// Immutable segment index shared by all graph modes. Compare the actual geometry, not a creation UUID.
  struct Closures: Equatable, Sendable {
    let footprints: [CGRect]
    // Keep the grid out of the frequently copied hazard/graph values. Tiny sets
    // cost less to scan than to index; larger ones share the cull grid's unique-cell walk.
    private final class Index: Sendable {
      let bounds: CGRect, grid: CitySceneStaticPaths.ProjectedCullIndex?
      let low, high: CGPoint
      init(_ rects: [CGRect]) {
        let extent = rects.reduce(CGRect.null) { $1.isEmpty ? $0 : $0.union($1) }
        bounds = extent
        low = .init(x: extent.minX, y: extent.minY); high = extent.cityEnd
        grid = rects.count > 4 && !extent.isNull ? .init(bounds: rects, cellSize: 8) : nil
      }
    }
    private let index: Index?
    private var radius: CGFloat = 0
    // Share the spatial index. Only the query changes with the actor's hull.
    func padded(by radius: CGFloat) -> Self { var copy = self; copy.radius = radius; return copy }
    var bounds: CGRect { index?.bounds.cityInset(-radius) ?? .null }
    static let empty = Self(footprints: [])
    var isEmpty: Bool { bounds.isNull }
    static func == (a: Self, b: Self) -> Bool { a.radius == b.radius && a.footprints == b.footprints }
    init(footprints: [CGRect]) {
      self.footprints = footprints
      index = footprints.isEmpty ? nil : Index(footprints) }
    // Inclusive broad phase: an edge or a stationary foot can just touch a closure.
    @inline(__always) fileprivate func visit(_ a: CGPoint, _ b: CGPoint, normal: CGVector? = nil, _ match: (CGRect) -> Bool) -> Bool {
      guard let index else { return false }
      let x = radius * abs(normal?.dx ?? 1), y = radius * abs(normal?.dy ?? 1)
      let left = min(a.x, b.x) - x, right = max(a.x, b.x) + x, top = min(a.y, b.y) - y, bottom = max(a.y, b.y) + y
      func overlaps(_ r: CGRect) -> Bool { left <= r.maxX && right >= r.minX && top <= r.maxY && bottom >= r.minY }
      guard left <= index.high.x, right >= index.low.x, top <= index.high.y, bottom >= index.low.y else { return false }
      func test(_ i: Int) -> Bool { let r = footprints[i]; return overlaps(r) && !r.isEmpty && match(radius == 0 ? r : r.insetBy(dx: -x, dy: -y)) }
      if let grid = index.grid { return grid.visitCells(left, top, right, bottom, test) }
      return footprints.indices.contains(where: test) }
    func blocks(_ a: CGPoint, _ b: CGPoint, exiting: Bool = false) -> Bool {
      visit(a, b) { r in
        !(exiting && r.contains(a) && !r.contains(b)) && (a.x == b.x || a.y == b.y || citySegmentIntersects(a, b, r)) } }
    func firstHit(_ a: CGPoint, _ b: CGPoint) -> CGFloat? {
      var fraction = CGFloat.infinity
      // The longitudinal clearance is already accounted for by the front bumper.
      _ = visit(a, b, normal: radius > 0 && a != b ? a.cityUnit(to: b).cityNormal : nil) { r in
        if let hit = citySegmentInterval(a, b, r) { fraction = min(fraction, hit.0) }
        return fraction == 0 }
      return fraction.isFinite ? fraction : nil }
    func permits(_ route: CityWorldDirector.RouteMetrics) -> Bool { isEmpty || !route.segments.contains {
      blocks(.init(x: $0.startX, y: $0.startY), .init(x: $0.endX, y: $0.endY)) } } }
}
struct Stimulus: Equatable, Sendable { let kind: WorldSpace.Hazards.Threat, center: CGPoint, radius: CGFloat
  var reason: String { kind.reason }
  func contains(_ p: CGPoint) -> Bool { let x = p.x - center.x, y = p.y - center.y
    return x * x + y * y < radius * radius } }
extension WorldSpace {
// Graph searches share one immutable snapshot, rather than retaining and
// releasing every array and optional payload for each candidate edge.
final class Hazards: Equatable, Sendable {
  enum Threat: Int, Sendable {
    case lagoon, king, thermal, impact, fire, outbreak, wreck, blight
    var reason: String { switch self {
    case .lagoon: "Hurrying inland from the abyss"; case .king: "Keeping clear of the Yellow King"
    case .thermal: "Fleeing the thermal beast"; case .impact: "Fleeing the meteor strike"
    case .fire: "Fleeing the fire"; case .outbreak: "Fleeing the quarantine cordon"
    case .wreck: "Escaping a wreck"; case .blight: "Avoiding the blighted sidewalk" } } }
  struct King: Equatable, Sendable { let court: CityCarcosaCourt, radius: CGFloat
    var center: CGPoint { court.center } }
  let stimuli: [Stimulus], river: CGPoint?, king: King?, notice: Notice?, current: Current?
  private let aprons: Closures
  var blight: [CGRect] { aprons.footprints }
  private func blighted(_ p: CGPoint) -> Bool { aprons.visit(p, p) { $0.contains(p) } }
  private let walls: Closures, wallRevision: Int
  private let bins: StimulusBins?
  static func == (a: Hazards, b: Hazards) -> Bool {
    a.stimuli == b.stimuli && a.river == b.river && a.king == b.king && a.notice == b.notice
      && a.current == b.current && a.aprons == b.aprons && a.wallRevision == b.wallRevision && a.walls == b.walls }
  func onlyAddingWalls(to old: Hazards) -> Bool { guard !walls.isEmpty, old.walls.isEmpty || wallRevision == old.wallRevision + 1 && walls.footprints.count > old.walls.footprints.count else { return false }
    return stimuli == old.stimuli && blight == old.blight && river == old.river && king == old.king }
  init(_ stimuli: [Stimulus] = [], walls: Closures = .empty, wallRevision: Int = 0, river: CGPoint? = nil, king: King? = nil, blight: [CGRect] = [], notice: Notice? = nil, current: Current? = nil) {
    (self.notice, self.current) = (notice, current)
    (self.stimuli, self.river, self.king) = (stimuli, river, king)
    aprons = .init(footprints: blight)
    bins = stimuli.count > 4 ? StimulusBins(stimuli) : nil
    (self.walls, self.wallRevision) = (walls, wallRevision) }
  // Each bit represents a contiguous group in the snapshot. Inclusive cell
  // ranges can admit extras, never drop a touching edge or reorder stimuli.
  // A query borrows one reference rather than projecting two SIMD16 masks
  // from optional storage at every edge of a route search.
  private final class StimulusBins: Sendable {
    let x, y: CityCellAxis, group: Int
    private let columns, rows: SIMD16<UInt64>
    init(_ stimuli: [Stimulus]) {
      var left = CGFloat.infinity, top = left, right = -left, bottom = -left
      for s in stimuli {
        let r = abs(s.radius)
        left = min(left, s.center.x - r); right = max(right, s.center.x + r)
        top = min(top, s.center.y - r); bottom = max(bottom, s.center.y + r) }
      x = .init(left, count: 16, pitch: max(1, (right - left) / 16))
      y = .init(top, count: 16, pitch: max(1, (bottom - top) / 16))
      group = (stimuli.count + 63) / 64
      var columns = SIMD16<UInt64>.zero, rows = SIMD16<UInt64>.zero
      for (i, s) in stimuli.enumerated() {
        let bit = UInt64(1) << (i / group), r = abs(s.radius)
        for j in x.cell(s.center.x - r)...x.cell(s.center.x + r) { columns[j] |= bit }
        for j in y.cell(s.center.y - r)...y.cell(s.center.y + r) { rows[j] |= bit } }
      (self.columns, self.rows) = (columns, rows) }
    func candidates(_ left: CGFloat, _ top: CGFloat, _ right: CGFloat, _ bottom: CGFloat) -> UInt64 {
      var horizontal: UInt64 = 0, vertical: UInt64 = 0
      for i in x.cell(left)...x.cell(right) { horizontal |= columns[i] }
      guard horizontal != 0 else { return 0 }
      for j in y.cell(top)...y.cell(bottom) { vertical |= rows[j] }
      return horizontal & vertical } }
  @inline(__always) private func anyStimulus(_ left: CGFloat, _ top: CGFloat, _ right: CGFloat, _ bottom: CGFloat,
                                             _ matches: (Stimulus) -> Bool) -> Bool {
    guard let bins else { return stimuli.contains(where: matches) }
    var mask = bins.candidates(left, top, right, bottom)
    while mask != 0 {
      let start = mask.trailingZeroBitCount * bins.group
      for i in start..<min(stimuli.count, start + bins.group) where matches(stimuli[i]) { return true }
      mask &= mask - 1 }
    return false }
  var thermal: CGPoint? { stimuli.first { $0.kind == .thermal }?.center }
  var isEmpty: Bool { stimuli.isEmpty && blight.isEmpty && river == nil && walls.isEmpty }
  func threat(at p: CGPoint) -> Threat? { if waterfront(p) { return .lagoon }
    var nearest: Threat?
    _ = anyStimulus(p.x, p.y, p.x, p.y) { s in
      if s.kind.rawValue < (nearest?.rawValue ?? Int.max) && s.contains(p) { nearest = s.kind }
      return false }
    return nearest ?? (blighted(p) ? .blight : nil) }
  func affects(_ p: CGPoint, threat: Threat) -> Bool {
    (threat == .lagoon && waterfront(p)) || (threat == .blight && blighted(p))
      || anyStimulus(p.x, p.y, p.x, p.y) { $0.kind == threat && $0.contains(p) } }
  func canTraverse(from a: CGPoint, to b: CGPoint) -> Bool { if walls.blocks(a, b) { return false }
    let dx = b.x - a.x, dy = b.y - a.y
    guard dx * dx + dy * dy > 1e-9 else { return true }
    let left = min(a.x, b.x), right = max(a.x, b.x), top = min(a.y, b.y), bottom = max(a.y, b.y)
    if anyStimulus(left, top, right, bottom, { s in
      if s.center.x + s.radius < left || s.center.x - s.radius > right
        || s.center.y + s.radius < top || s.center.y - s.radius > bottom { return false }
      if s.contains(a) { return (a.x - s.center.x) * dx + (a.y - s.center.y) * dy < -1e-6 }
      return cityPointSegmentDistance(s.center, a, b) < s.radius
    }) { return false }
    if aprons.visit(a, b, { r in
      if r.contains(a) {
        let w = a.x - r.minX, e = r.maxX - a.x, n = a.y - r.minY, s = r.maxY - a.y, exit = min(w, e, n, s) + 0.001
        return !(w <= exit && dx < 0 || e <= exit && dx > 0 || n <= exit && dy < 0 || s <= exit && dy > 0) }
      guard let (enter, leave) = citySegmentInterval(a, b, r), enter < leave else { return false }
      let t = (enter + leave) / 2, x = a.x + dx * t, y = a.y + dy * t
      return r.minX < x && x < r.maxX && r.minY < y && y < r.maxY
    }) { return false }
    if river == nil { return true }
    if waterfront(a) { return inland(a, b, -0.001) }
    return !waterfront(b) && !waterfront(a.cityMid(b)) }
  func isRefuge(_ p: CGPoint, from a: CGPoint) -> Bool {
    threat(at: p) == nil && !walls.blocks(p, p) && (!waterfront(a) || inland(a, p, 1)) }
  private func inland(_ a: CGPoint, _ b: CGPoint, _ gap: CGFloat) -> Bool { guard let start = bank(a), let end = bank(b) else { return false }
    return start.west == end.west && end.depth >= start.depth + gap }
  private func waterfront(_ p: CGPoint) -> Bool {
    guard let river, abs(p.x - river.x) < 24, abs(p.y - river.y) < 16, let bank = bank(p) else { return false }
    return (-0.15...5.5).contains(bank.depth) }
  private func bank(_ p: CGPoint) -> (west: Bool, depth: CGFloat)? {
    let (s, x) = CityFantasyLayout.riverCoordinates(p)
    return (0...1).contains(s) ? (x < 0, abs(x) - CityScape.riverHalfWidth(s) - (x < 0 ? 0 : CityScape.riverLagoonBulge(s))) : nil }
  }
}
func cityBallistic(_ o: SIMD3<Float>, _ v: SIMD3<Float>, _ t: Float) -> SIMD3<Float> { var p = o + v * t; p.z -= 14 * t * t; return p }
struct WorldSpace: Sendable {
  static func conflicts(_ footprints: [CGRect], clearance: CGFloat) -> [(Int, Int)] {
    var pairs: [(Int, Int)] = []
    for i in footprints.indices {
      let reserved = footprints[i].cityInset(-clearance)
      for j in 0..<i where reserved.intersects(footprints[j]) { pairs.append((j, i)) } }
    return pairs }
  struct Tile: Sendable, Hashable { let x, y: Int
    init(x: Int, y: Int) { (self.x, self.y) = (x, y) }
    init(_ p: CGPoint, pitch: CGFloat = 12) { self.init(x: Int(floor(p.x / pitch)), y: Int(floor(p.y / pitch))) }
    static func cover(_ r: CGRect, _ visit: (Tile) -> Void) { _ = contains(in: r) { visit($0); return false } }
    static func contains(in r: CGRect, pitch: CGFloat = 12, where matches: (Tile) -> Bool) -> Bool {
      let lo = Tile(r.origin, pitch: pitch), hi = Tile(r.cityEnd, pitch: pitch)
      for y in lo.y...hi.y { for x in lo.x...hi.x where matches(Tile(x: x, y: y)) { return true } }
      return false } }
  let pitch: CGFloat
  // An origin-centered dense grid missed most of the atlas. Probe by full tile key;
  // collision order remains world row, column, then start-of-step insertion order.
  private struct Bin: Sendable { var tile = Tile(x: 0, y: 0), first = -1, last = -1 }
  private var bins: [Bin] = [], occupied: [Int] = [], next: [Int] = []
  var positions: [CGPoint] = []
  init(_ positions: [CGPoint] = [], pitch: CGFloat = 3) { self.pitch = pitch; for p in positions { append(p) } }
  @inline(__always) private func slot(_ tile: Tile) -> Int {
    let mask = bins.count - 1
    var i = ((tile.x &* 73_856_093) ^ (tile.y &* 19_349_663)) & mask
    while bins[i].first >= 0 && bins[i].tile != tile { i = (i + 1) & mask }
    return i }
  private mutating func grow() {
    let old = bins
    bins = .init(repeating: Bin(), count: max(32, old.count * 2))
    for k in occupied.indices {
      let bin = old[occupied[k]], i = slot(bin.tile)
      bins[i] = bin; occupied[k] = i } }
  mutating func reset() { for i in occupied { bins[i].first = -1 }
    occupied.removeAll(keepingCapacity: true); oversized.removeAll(keepingCapacity: true)
    maxRadius = 0; discRadius = 0; hullEnd = 0
    hullTiles = .zero; discTiles = .zero
    shapes.removeAll(keepingCapacity: true); positions.removeAll(keepingCapacity: true); next.removeAll(keepingCapacity: true) }
  mutating func append(_ p: CGPoint) { append(p, tile: Tile(p, pitch: pitch)) }
  private mutating func append(_ p: CGPoint, tile: Tile) {
    let i = positions.count
    if occupied.count * 2 >= bins.count { grow() }
    let k = slot(tile)
    positions.append(p); next.append(-1)
    if bins[k].first < 0 { bins[k] = .init(tile: tile, first: i, last: i); occupied.append(k) }
    else { next[bins[k].last] = i; bins[k].last = i } }
  func contains(near p: CGPoint, radius: CGFloat, where includes: (Int) -> Bool) -> Bool {
    visit(p, radius, positions.count, includes) }
  @inline(__always) fileprivate func visit(_ p: CGPoint, _ radius: CGFloat, _ end: Int,
                                           rows: (Int) -> UInt64 = { _ in .max }, _ includes: (Int) -> Bool) -> Bool {
    for i in oversized where i < end && includes(i) { return true }
    guard !occupied.isEmpty else { return false }
    let left = Int(floor((p.x - radius) / pitch)), right = Int(floor((p.x + radius) / pitch))
    for y in Int(floor((p.y - radius) / pitch))...Int(floor((p.y + radius) / pitch)) {
      let row = rows(y & 7)
      if row == 0 { continue }
      for x in left...right {
        if row & (UInt64(1) << (x & 63)) == 0 { continue }
        var i = bins[slot(.init(x: x, y: y))].first
        while i >= 0 && i < end { if includes(i) { return true }; i = next[i] } } }
    return false }
  struct Shape: Sendable { let id: UInt32, kind: Locomotion.Kind; var radius: Float, z: Float = 0, panic = false, loose = false
    var heading: CGVector?, style: CityScale.Vehicle?, carrier: Int?
    var speed: Float = 0
    var zombiePlot: UInt16? }
  private(set) var shapes: [Shape] = [], maxRadius: Float = 0
  private var oversized: [Int] = [], discRadius: Float = 0, hullEnd = 0
  // Fold tile coordinates into a fixed negative filter. Aliases still check
  // the full tile key; oversized shapes are always visited before the grid.
  private var hullTiles = SIMD8<UInt64>.zero, discTiles = SIMD8<UInt64>.zero
  mutating func insert(_ p: CGPoint, _ shape: Shape) {
    // A handful of giant rigs must not inflate every pedestrian's tile search.
    if shape.radius > 4 {
      oversized.append(positions.count); positions.append(p); next.append(-1)
    } else {
      let tile = Tile(p, pitch: pitch)
      append(p, tile: tile); maxRadius = max(maxRadius, shape.radius)
      let bit = UInt64(1) << (tile.x & 63)
      if shape.style == nil {
        discRadius = max(discRadius, shape.radius)
        discTiles[tile.y & 7] |= bit
      } else { hullTiles[tile.y & 7] |= bit } }
    if shape.style != nil { hullEnd = positions.count }
    shapes.append(shape) }
  mutating func insert(_ b: Locomotion.Body) { guard b.surface == .ground, !b.winching else { return }
    // A dismounted responder is a separate disc, not part of the truck.
    insert(.init(city: b.p), .init(id: b.id, kind: b.kind, radius: b.kind.trait.radius, z: b.p.z, panic: b.panic > 0,
                                  zombiePlot: b.kind == .zombie && b.vitality > 0 ? b.plot : nil)) }
  mutating func insert(_ hull: Locomotion.VehicleHull, carrier: Int? = nil, speed: Float = 0) {
    let style = hull.style
    insert(hull.center, .init(id: CityIdentity.hull.id(UInt32(positions.count)), kind: carrier == nil ? .car : .truck, radius: Float(style.turningRadius),
                              z: hull.z, heading: hull.heading, style: style, carrier: carrier, speed: speed)) }
  // Heat dispatch and patrol must reserve the same swept hull as each step.
  // A smoothed A* edge may cross an entire parking row between its endpoints.
  func crossesVehicle(from a: CGPoint, to b: CGPoint, radius: CGFloat) -> Bool {
    guard hullEnd > 0 else { return false }
    let half = max(abs(b.x - a.x), abs(b.y - a.y)) * 0.5
    let mid = CGPoint(x: (a.x + b.x) * 0.5, y: (a.y + b.y) * 0.5)
    let margin = radius + 0.4
    return visit(mid, half + margin + CGFloat(maxRadius), hullEnd, rows: { hullTiles[$0] }) { i in
      guard shapes[i].style != nil else { return false }
      let p = positions[i], gap = margin + CGFloat(shapes[i].radius)
      return cityPointSegmentDistance(p, a, b) < min(gap, p.cityDistance(a))
    }
  }
  func visitHulls(near p: SIMD3<Float>, radius: Float, _ visit: (Locomotion.VehicleHull, Float) -> Bool) -> Bool {
    // Vehicle hulls precede the crowd. Stop each chain before the pedestrian tail.
    guard hullEnd > 0 else { return false }
    // push() expands both local axes. Its diagonal can reach farther than
    // the uninflated circumradius plus one radius at an oblique heading.
    let reach = CGFloat(maxRadius) + (CGFloat(radius) + 0.01) * sqrt(2)
    return self.visit(CGPoint(city: p), reach, hullEnd, rows: { hullTiles[$0] }) { i in
      let shape = shapes[i]
      guard let heading = shape.heading, let style = shape.style, abs(p.z - shape.z) < 0.7 else { return false }
      return visit(.init(center: positions[i], heading: heading, style: style), shape.speed) } }
  mutating func insertCrew(_ c: Crew) {
    c.forEachDisc { p, r in
      insert(p, .init(id: c.body.id, kind: c.body.kind, radius: r, z: c.body.p.z, carrier: c.slot)) }
  }
  func entersGiant(_ from: SIMD3<Float>, _ to: SIMD3<Float>, radius: Float) -> Bool {
    for i in oversized {
      let s = shapes[i]
      guard (s.kind == .golem || s.kind == .kaiju) && abs(s.z - to.z) < 2 else { continue }
      let c = positions[i], delta = c.toward(CGPoint(city: to)), r = CGFloat(s.radius + radius) + Locomotion.giantClearance
      let d2 = delta.dot(delta)
      if d2 < r * r {
        let old = c.toward(CGPoint(city: from))
        if d2 < old.dot(old) { return true }
      }
    }
    return false
  }
  @inline(__always) private func contacts(_ b: borrowing Locomotion.Body, _ visit: (Int, Float) -> Bool) -> Bool {
    guard !shapes.isEmpty else { return false }
    let t = b.kind.trait, p = CGPoint(city: b.p), origin = SIMD2(b.p.x, b.p.y)
    return self.visit(p, CGFloat(t.radius + discRadius), positions.count, rows: { discTiles[$0] }) { i in
      let shape = shapes[i]
      guard shape.style == nil, shape.id != b.id, shape.carrier != b.slot else { return false }
      let q = positions[i], d = origin - SIMD2(Float(q.x), Float(q.y)), d2 = simd_length_squared(d), r = t.radius + shape.radius
      guard d2 < r * r, shape.z < b.p.z + t.height else { return false }
      let trait = shape.kind.trait
      return b.p.z < shape.z + trait.height && !trait.flies && visit(i, d2) } }
  func overlapsDisc(_ b: borrowing Locomotion.Body) -> Bool { contacts(b) { _, _ in true } }
  func separation(_ b: inout Locomotion.Body, dt: Float) -> SIMD2<Float> {
    var nearest = SIMD8<Int32>(repeating: -1), distance = SIMD8<Float>(repeating: .infinity), count = 0
    _ = contacts(b) { i, d2 in
      guard d2 <= distance[7] else { return false }
      let shape = shapes[i]
      var k = count
      while k > 0 {
        let j = k - 1
        if distance[j] < d2 || distance[j] == d2 && shapes[Int(nearest[j])].id < shape.id { break }
        if k < 8 { distance[k] = distance[j]; nearest[k] = nearest[j] }
        k = j }
      if k < 8 { nearest[k] = Int32(i); distance[k] = d2; count = min(8, count + 1) }
      return false }
    guard count > 0 else { return .zero }
    let t = b.kind.trait, origin = SIMD2(b.p.x, b.p.y)
    var correction = SIMD2<Float>.zero, shove = correction
    for k in 0..<count { let i = Int(nearest[k])
      let other = shapes[i], a = other.kind.trait, q = positions[i], d = origin - SIMD2(Float(q.x), Float(q.y)), r = t.radius + other.radius
      let length = sqrt(distance[k]), n: SIMD2<Float>
      if length > 0.001 { n = d / length }
      else {
        // Coincident arrivals have no normal. Pick opposite directions per
        // unordered pair, rather than piling the entire queue onto the x-axis.
        let seed = min(b.id, other.id) &* 0x9E3779B9 ^ max(b.id, other.id) &* 0x85EBCA6B
        let angle = Float(seed >> 8) * (2 * Float.pi / 16_777_216)
        n = SIMD2(cos(angle), sin(angle)) * (b.id < other.id ? -1 : 1)
      }
      if a.mass >= 25 * t.mass { shove += n * (6 * (1 - length / r)) }
      correction += n * ((r - length) * 0.8 * a.mass / (t.mass + a.mass)) }
    if simd_length_squared(shove) >= 1 { b.panic = 2 }
    return Locomotion.limit(correction / dt, t.vmax * 0.5) + Locomotion.limit(shove, 1.5 * t.vmax) }
}
/// W37 progression curves (§0.1): C¹ ramps and asymptotic saturations; `ss` accepts reversed edges.
enum Curve {
  @inline(__always) static func unit<T: BinaryFloatingPoint>(_ x: T) -> T { x.isFinite ? min(1, max(0, x)) : 0 }
  @inline(__always) static func ease<T: BinaryFloatingPoint>(_ x: T) -> T {
    let t = unit(x); return t * t * (3 - 2 * t) }
  @inline(__always) static func ss<T: BinaryFloatingPoint>(_ a: T, _ b: T, _ x: T) -> T { ease((x - a) / (b - a)) }
  // Pixel loops in other files cannot see through the generic form; without these each sample pays for a witness table.
  static func ss(_ a: Float, _ b: Float, _ x: Float) -> Float { ease((x - a) / (b - a)) }
  static func ss(_ a: Double, _ b: Double, _ x: Double) -> Double { ease((x - a) / (b - a)) }
  static func ss(_ a: CGFloat, _ b: CGFloat, _ x: CGFloat) -> CGFloat { ease((x - a) / (b - a)) }
  static func unit(_ x: Float) -> Float { x.isFinite ? min(1, max(0, x)) : 0 }
  static func unit(_ x: Double) -> Double { x.isFinite ? min(1, max(0, x)) : 0 }
  static func unit(_ x: CGFloat) -> CGFloat { x.isFinite ? min(1, max(0, x)) : 0 }
  @inline(__always) static func lag(_ dt: Double, _ tau: Double) -> Double { psi(dt / tau) }
  @inline(__always) static func lag(_ dt: Float, _ tau: Float) -> Float { psi(dt / tau) }
  @inline(__always) static func psi(_ x: Double) -> Double { -expm1(-x) }
  @inline(__always) static func phi(_ x: Float) -> Float { x / (1 + x) }
  @inline(__always) static func psi(_ x: Float) -> Float { -expm1(-x) }
  @inline(__always) static func lg(_ x: Float) -> Float { log1p(max(0, x)) }
  @inline(__always) static func soft(_ x: Float, _ k: Float) -> Float { (1 + k) * x / (1 + k * x) }
  /// C¹ continuation past an old ceiling: identity up to 1, then rising asymptotically toward `1 + headroom`.
  @inline(__always) static func extend(_ x: Double, headroom k: Double) -> Double { x <= 1 ? x : 1 + k * (x - 1) / (k + x - 1) } }
struct LadderKit: Sendable {
  typealias Axis = DurationBank.Axis
  static let ages: [Double] = [600, 3_600, 21_600, 86_400, 259_200, 604_800]
  let axis: Axis, tau: Double, origin: Double, spread: Double

  init(_ axis: Axis) {
    self.axis = axis
    switch axis {
    case .parked: (tau, origin, spread) = (3_600, 1.5, 3.0)
    case .burn: (tau, origin, spread) = (3_600, 2, 3)
    case .calm: (tau, origin, spread) = (1_800, 2, 2.5)
    case .queue: (tau, origin, spread) = (600, 1, 2.2)
    case .down: (tau, origin, spread) = (7_200, 1.5, 3.8)
    case .jobless: (tau, origin, spread) = (300, 2, 2.4)
    case .hazard: (tau, origin, spread) = (600, 2, 3)
    case .sync: (tau, origin, spread) = (1800, 1.5, 2.6)
    case .throttle: (tau, origin, spread) = (1800, 1.5, 2.4)
    case .fault: (tau, origin, spread) = (7200, 1.5, 3)
    case .scar: (tau, origin, spread) = (21600, 1.2, 2.8)
    case .vault, .relay: (tau, origin, spread) = (3600, 1.5, 2.4)
    case .freight: (tau, origin, spread) = (900, 1.5, 2.6)
    case .serve, .train: (tau, origin, spread) = (3600, 2, 3)
    case .eval: (tau, origin, spread) = (600, 1.5, 2.2)
    }
  }

  func radius(_ age: DurationIntegrator) -> Double { origin + spread * age.depth(tau: tau) }
  func weight(_ rung: Int, _ age: DurationIntegrator) -> Double {
    let threshold = Self.ages[rung]
    return age.band(threshold / 3, threshold)
  }

  func density(_ rung: Int, _ age: DurationIntegrator, distance: Double) -> Double {
    let radius = radius(age)
    return weight(rung, age) * (1 - Curve.ss(radius - 2, radius, distance))
  }

  func admits(_ cell: UInt64, density: Double) -> Bool {
    let hash = SplitMix64.mix(cell ^ (UInt64(axis.rawValue) &* 0x9E37_79B9_7F4A_7C15))
    return Double(hash >> 11) * 0x1p-53 < density
  }
}
/// W39 §5: one structure law for every destructible class. `x` integrity ∈ (−∞, 1], `t` trauma (P7), `w` wreck mass.
enum Structure {
  enum Kind: UInt8, Sendable { case tree, pole, furniture, tent, kiosk, cradle, fence, span }
  struct Class: Sendable { let m, s, crush, wf, kappa: Float; let fuel: UInt8 }
  /// §5.1 class table, indexed by `Kind.rawValue`.
  static let rows: [Class] = [
    .init(m: 0.8, s: 0.45, crush: 1.2, wf: 0.020, kappa: 0.8, fuel: 220), .init(m: 0.6, s: 0.70, crush: 2.0, wf: 0.004, kappa: 0, fuel: 0),
    .init(m: 0.4, s: 1.0, crush: 3.0, wf: 0.03, kappa: 0.5, fuel: 160), .init(m: 0.15, s: 2.5, crush: 4.0, wf: 0.12, kappa: 0.6, fuel: 240),
    .init(m: 0.5, s: 0.9, crush: 2.5, wf: 0.05, kappa: 0.5, fuel: 140), .init(m: 0.3, s: 1.5, crush: 3.0, wf: 0.08, kappa: 0.7, fuel: 180),
    .init(m: 0.25, s: 1.2, crush: 3.5, wf: 0.06, kappa: 0.4, fuel: 120), .init(m: 6.0, s: 0.15, crush: 0, wf: 0.002, kappa: 0, fuel: 0)]
  /// One tick of `dx/dt = W − R`: trauma drains half per tick, fire and recovery are continuous, wreck follows integrity loss.
  @inline(__always) static func step(_ x: inout Float16, _ t: inout Float16, _ w: inout Float16, m: Float,
                                     fire: Float, repair: Float, clear: Float, kappa: Float, dt: Float) {
    var xf = Float(x), tf = Float(t), wf = Float(w); let x0 = xf
    let hit = 0.5 * tf; tf -= hit; xf -= hit / m + dt * fire / m
    let gap = 1 - xf; xf += dt * repair * exp(min(0, xf) / 0.3) * gap / (0.05 + gap)
    wf += kappa * max(0, x0 - xf) - dt * clear * wf / (0.05 + wf)
    x = Float16(settle(xf, 1)); t = Float16(settle(tf, 0)); w = Float16(settle(max(0, wf), 0)) } // mass floor, not a cap
  /// A20 label "ulp": a Float16 quantum from rest snaps to rest.
  @inline(__always) static func settle(_ v: Float, _ rest: Float) -> Float { abs(v - rest) < 0x1p-10 ? rest : v }
  /// Crater bowl depth in world units: `0.09·log2(1+G)`.
  @inline(__always) static func depth(_ b: UInt8) -> Float { 0.09 * log2(1 + LogByte.decode(b)) }
  /// Pole bend about the hinge (degrees) and light factor, continuous in integrity.
  static func bend(_ x: Float) -> Float { 80 * Curve.ss(0.75, -0.1, x) }
  static func light(_ x: Float) -> Float { Curve.ss(0.15, 0.7, x) }
  /// Tree standing height fraction and foliage density from integrity and char.
  static func treeHeight(_ x: Float) -> Float { 0.18 + 0.82 * Curve.ss(-0.3, 0.35, x) }
  static func foliage(_ x: Float, char b: Float) -> Float { Curve.ss(0.25, 0.85, x) * (1 - Curve.psi(2 * b)) }
  static func spanSag(_ x: Float) -> Float { 0.5 * (1 - Curve.ss(0.1, 0.9, x)) + 3 * (1 - Curve.ss(-1, -0.2, x)) }
  static func spanSpeed(_ x: Float) -> Float { Curve.ss(-0.3, 0.6, x) } }
/// Log-domain byte for open-ended magnitudes: `b = 32·log1p(G)`.
enum LogByte {
  private static let depths = (0...255).map { expm1(Float($0) / 32) }
  static func decode(_ byte: UInt8) -> Float { depths[Int(byte)] }
  static func encoded(_ value: Float) -> Float { 32 * log1p(max(0, value)) }
  static func encode(_ value: Float) -> UInt8 { UInt8(min(255, encoded(value).rounded())) }
  static func add(_ byte: UInt8, _ value: Float) -> UInt8 { encode(decode(byte) + value) }
}
enum FlowClass: Hashable, Sendable { case door(Int), camp, refuge, transit, waterfront }
extension Locomotion {
  // Consume only the distance reached; stopping at a lane, curb or waypoint
  // retains any unused travel for the next segment in the same tick.
  @inline(__always) static func consume(_ available: inout CGFloat, upTo length: CGFloat) -> CGFloat {
    let step = min(available, length); available -= step; return step }
  struct Path: Sendable {
    private var points: [CGPoint], next = 0
    private(set) var p: CGPoint, heading = CGVector(dx: 1, dy: 0)
    init(from: CGPoint, to: CGPoint, via: [CGPoint]) {
      p = from; points = via
      if points.last != to { points.append(to) }
    }
    static func planned(from: CGPoint, to: CGPoint, travel: CityMedicine.Travel, route: CityMedicine.Route, stopAtRouteEnd: Bool = false) -> Self? {
      guard let via = route(from, to, travel) else { return nil }
      return .init(from: from, to: stopAtRouteEnd ? via.last ?? to : to, via: via)
    }

    mutating func advance(_ distance: CGFloat) -> Bool {
      var available = distance
      while next < points.count {
        let q = points[next], length = p.cityDistance(q)
        let step = Locomotion.consume(&available, upTo: length)
        if length > 0 { heading = p.cityUnit(to: q) }
        if step < length { p = p.cityShift(heading, step); return false }
        p = q; next += 1
      }
      return true
    }
  }

  struct Walk {
    var nodes: [Int] = [], stops: [CityWorldAnchor] = [], end: CGPoint?, waiting = false
    var intent = CityIntent<Int>()
    var goal: Int? { intent.destination }
    var node: Int?, next: Int?, previous: Int?, length: CGFloat = 0
    var airborne = false
    var waitingCrosswalk: Int?
    var moving: Bool { goal != nil || !stops.isEmpty }
    mutating func stop() { nodes.removeAll(keepingCapacity: true); stops.removeAll(keepingCapacity: true); intent.cancel(); next = nil; waiting = false; waitingCrosswalk = nil; end = nil }
    mutating func step(_ b: inout Body, graph: CityPathGraph, traffic: CityTrafficControl, speed: CGFloat, dt: Double,
                       date: Date, vehiclesInCrosswalks: Set<Int>, usingShoulders: Bool,
                       hop: (Int) -> Int?, clear: (CGPoint, CGPoint) -> Bool,
                       lift: (UInt16, CGPoint) -> CGFloat = { _, _ in CivicArchetype.slabHeight }) -> Bool {
      var left = dt; waiting = false; waitingCrosswalk = nil
      while left > 0.00001 && moving {
        let p = CGPoint(city: b.p)
        if next == nil, let node, let goal, node != goal || !nodes.isEmpty { next = nodes.popLast() ?? hop(node); if next == node || next == nil { next = nil; return false } }
        let target: CityWorldAnchor
        let leg = next.flatMap { n in node.map { graph.traversal($0, n) } } ?? .sidewalk
        let air = leg == .air, deck = leg == .deck
        if let next {
          let n = graph.nodes[next]
          var foot = n.point
          // A graph-only trip follows its authored centreline. Only the
          // physical solver can validate shoulder space and correct contact.
          if usingShoulders, leg == .sidewalk, let node, n.kind == .sidewalk, let following = nodes.last {
            let tail = graph.nodes[node].point, ahead = graph.nodes[following].point
            let lane = CGFloat(b.kind.trait.radius) * 1.25
            if tail.cityDistance(ahead) > 2 * lane {
              let heading = tail.cityUnit(to: ahead)
              let shifted = CGPoint(x: foot.x - heading.dy * lane, y: foot.y + heading.dx * lane)
              if graph.isClear(segmentFrom: p, to: shifted), graph.isClear(segmentFrom: shifted, to: ahead) {
                foot = shifted
              }
            }
          }
          // Enter the stripe on our side so opposing queues can get past.
          if usingShoulders, n.kind == .crosswalk {
            let from = node.flatMap { graph.nodes[$0].kind == .crosswalk ? $0 : nil }
            let toward = nodes.last.flatMap { graph.nodes[$0].kind == .crosswalk ? $0 : nil }
            if let across = from ?? toward {
              let other = graph.nodes[across].point
              if n.point.cityDistance(other) > 2 * CityRoadNetwork.crosswalkMinimumHalfWidth {
                let heading = from == nil ? n.point.cityUnit(to: other) : other.cityUnit(to: n.point)
                let lane = (CityRoadNetwork.crosswalkDepth / 2 + CGFloat(b.kind.trait.radius)) / 2
                foot = .init(x: n.x - heading.dy * lane, y: n.y + heading.dx * lane)
              }
            }
          }
          target = .init(x: foot.x, y: foot.y, z: n.deckOrd == 0 ? n.z : lift(n.deckOrd, n.point))
        }
        else if let stop = stops.last, let node, graph.nodes[node].deckOrd != 0 {
          target = .init(x: stop.x, y: stop.y, z: lift(graph.nodes[node].deckOrd, stop.cityFoot))
        } else if let stop = stops.last { target = stop }
        else { return node == goal }
        airborne = air
        let q = target.cityFoot, horizontal = p.cityDistance(q)
        let length = air ? horizontal : hypot(horizontal, target.z - CGFloat(b.p.z))
        guard goal == nil || air || deck || clear(p, q) else { waiting = true; return false }
        let walk = traffic.stepSegment(from: p, to: q, length: length, speed: air ? leg.speedLimit : speed, time: left, endingAt: date,
                                       checkingSignals: goal != nil && leg.control != .unrestricted,
                                       vehiclesInCrosswalks: air || deck ? [] : vehiclesInCrosswalks,
                                       onVehicleHold: { waitingCrosswalk = $0 })
        left = walk.leftover; waiting = walk.waiting
        let fraction = length > 0.00001 ? min(1, walk.distance / length) : 1, dest = SIMD3(Float(target.x), Float(target.y), Float(target.z))
        let from = node.map { graph.nodes[$0] }
        b.p += (dest - b.p) * Float(fraction)
        if air, let from { let span = max(0.001, from.point.cityDistance(q)), f = Float(1 - CGPoint(city: b.p).cityDistance(q) / span)
          let z0 = Float(from.deckOrd == 0 ? from.z : lift(from.deckOrd, from.point))
          b.p.z = z0 + (dest.z - z0) * f + 48 * f * (1 - f); b.opacity = 0; airborne = fraction < 1 }
        if fraction < 1 {
          if !air && !deck {
            let grade = Locomotion.bridgeSupport(CGPoint(city: b.p))
            if grade > 0 { b.p.z = grade } }
          return false }
        b.p = dest
        if let n = next { if node != n { previous = node }; node = n; next = nil } else { stops.removeLast() }
        if stops.isEmpty && nodes.isEmpty && node == goal { return true } }
      return false } }
}
// A flight uses the same interpolated route coordinate as a road crew, but never occupies a traffic lane.
struct CrewFlight: Sendable { let home: CGPoint
  var launchZ: CGFloat = 0, bearing = CGVector.zero, stations: [CGPoint] = [], winch = 0.0, duration = 1.0, extracting = false
  var hoverZ: CGFloat?, beam: CGFloat = 0, previousBeam: CGFloat = 0
  var trigger = 0.0, barrelHeat = 0.0, rounds: UInt64 = 0
  var gunAim: CityWorldAnchor?
  private var skyCruise: CGFloat { max(21, (hoverZ ?? 15) + 8) }
  func beam(_ alpha: Double) -> CGFloat { previousBeam + (beam - previousBeam) * alpha }
  func lift(_ beat: Double) -> Double { let u = ((beat - winch) / duration).clamped(to: 0...1); return extracting ? u : 1 - u }
  func point(_ member: Int, _ c: Crew, _ deck: CGFloat, _ beat: Double) -> SIMD3<Float> {
    let foot = stations[member], socket = c.position(1), u = lift(beat)
    return .init(Float(foot.x + (socket.x - foot.x) * u), Float(foot.y + (socket.y - foot.y) * u), Float(deck + (c.height(1) - deck) * u)) }
  /// Physical heli spot bound (W37 §9.2): horizontal reach and 3D slant length of the beam.
  static let spotReach: CGFloat = 28, spotLength: CGFloat = 36
  static func withinSpot(_ heli: CGPoint, _ target: CGPoint) -> Bool { heli.cityDistance(target) <= spotReach - 6 }
  static func spotReaches(from lens: SIMD3<Float>, to tip: SIMD3<Float>) -> Bool {
    let d = tip - lens, flat = simd_length(SIMD2(d.x, d.y))
    return CGFloat(flat) <= spotReach && CGFloat(simd_length(d)) <= spotLength && d.z < 0 }
  mutating func fly(_ crew: inout Crew, to destination: CGPoint, at now: Double, returning: Bool = false) {
    let p = crew.phase == .idle ? home : crew.position(1)
    if crew.role == .ufo && crew.phase == .idle { crew.body.p.z = Float(skyCruise); crew.body.prev = crew.body.p }
    crew.travel.request(destination, .scheduled)
    crew.lane = .init(p, destination, reversing: false)
    (crew.phase, crew.since, crew.prevS, crew.s) = (returning ? .returning : .rolling, now, 0, 0)
    launchZ = crew.height(1); extracting = false; bearing = crew.lane.heading
    if returning { stations = []; crew.thermal = nil } }
  mutating func advance(_ c: inout Crew, at now: Double, deck: CGFloat) {
    let back = c.phase == .returning, age = now - c.since, sky = c.role == .ufo, ship = c.role == .shuttle
    // W41 §5.4: Works shuttles cruise at 12 u, 14 u/s, and hover 6 u over the deck or drop.
    let hover = sky ? hoverZ ?? max(15, deck + 12) : ship ? deck + 6 : c.thermal != nil ? 17 : max(10, deck + 12)
    let cruise = sky ? max(launchZ, skyCruise) : ship ? max(12, deck + 8) : 21, end = back ? (sky ? skyCruise : 0) : hover
    let liftOff = sky ? max(0.5, (cruise - launchZ) / 12) : launchZ == 0 ? 0.75 : 0.5, settle = sky ? max(0.75, abs(end - cruise) / 12) : 0.75
    let travel = sky ? max(0.75, c.lane.length * 1.5 / 53) : ship ? max(1.5, c.lane.length / 14) : min(2.75, max(0.75, c.lane.length / 53)), descent = age - liftOff - travel
    c.prevS = c.s; c.s = c.lane.length * Curve.ease((age - liftOff) / travel)
    c.body.p.z = Float(launchZ + (cruise - launchZ) * Curve.ease(age / liftOff) + (end - cruise) * Curve.ease(descent / settle))
    // Crab into the drop run parallel to the island frontage as forward speed falls away.
    if c.role == .fire && !back && descent > -0.5 {
      let h = c.lane.heading, turn = atan2(h.dy, abs(h.dx)) * (1 - Curve.ease(descent + 0.5))
      bearing = CGVector(dx: copysign(cos(turn), h.dx), dy: sin(turn)) }
    guard descent >= settle + 0.25 else { return }
    (c.phase, c.since) = (back ? .idle : .onScene, now)
    c.travel.finish(at: now)
    if back { c.plot = ""; return }
    winch = now; duration = ceil((c.height(1) - deck) / 9 * 4) / 4 } }
extension Locomotion {
  static func step(_ c: inout Crew, at now: Double, motion: Locomotion? = nil, field: WorldField? = nil, structureDrag: Float = 0) {
    let returning = c.phase == .returning
    if c.s == c.lane.length && c.phase != .idle && !c.deployed {
      c.edge += returning ? -1 : 1
      guard c.route.indices.contains(c.edge) else {
        (c.phase, c.since, c.prevS) = (returning ? .idle : .onScene, now, c.s); return }
      let e = c.route[c.edge]; c.lane = returning ? .init(e.end, e.start, reversing: false) : e; c.s = 0 }
    c.prevS = c.s
    let speed: CGFloat = c.role == .military && returning ? 3 : CGFloat(c.body.kind.vmax)
    if c.role.isWalker {
      let end = c.lane.end, start = c.position(1), remaining = start.cityDistance(end)
      c.body.ctl = .seek(.init(Float(end.x), Float(end.y), 0))
      let dt = Float(WorldClock.dt), t = c.body.kind.trait, crush = t.crushes
      let depth = field?.walkerDepth(start) ?? 0
      let drag = Curve.ss(0.3 * t.stepH, t.stepH, depth)
      let gait = CGFloat(t.vmax * (1 - 0.6 * drag) / (1 + 2.5 * structureDrag))
      let dir = start.cityUnit(to: end), v = min(gait, remaining / WorldClock.dt)
      c.body.prev = c.body.p
      var advance = SIMD2(Float(dir.dx * v), Float(dir.dy * v)) * dt
      if let motion, let field {
        let p = c.body.p
        if !crush { advance += limit(motion.occupancy.separation(&c.body, dt: dt) * dt, 0.3) }
        var q = p + SIMD3(advance.x, advance.y, 0)
        if !crush {
          let clear = motion.clearVehicleHulls(q, radius: t.radius)
          let delta = limit(SIMD2(clear.x - p.x, clear.y - p.y), t.vmax * dt)
          q = p + SIMD3(delta.x, delta.y, 0) }
        let slid = motion.slideGiant(&c.body, to: q, field)
        c.body.p = slid
        let here = CGPoint(city: c.body.p), support = motion.support(c.body.p, field)
        let bed = field.walkerDepth(here)
        let floor = bed > 0 ? Float(CityWaterline.surfaceZ) - bed : support.box >= 0 ? min(c.body.p.z, 0) : support.z
        c.body.p.z += (floor - c.body.p.z).clamped(to: -(4 * dt)...(4 * dt))
      } else { c.body.p += SIMD3(advance.x, advance.y, 0) }
      let p = CGPoint(city: c.body.p)
      c.s = p.cityDistance(end) < 0.03 ? c.lane.length : min(max(0, c.lane.start.toward(p).dot(c.lane.heading)), max(0, c.lane.length - 0.001))
      c.body.desired = advance / dt
      return
    } else {
      var rail: Lane
      if case .lane(let current) = c.body.ctl, current.lane.start == c.lane.start, current.lane.end == c.lane.end, current.s == c.s {
        rail = current
      } else { rail = .init(path: .init(edges: [c.lane]), style: c.role.style, cruise: speed, start: Motion.date(c.since), s: c.s, distance: c.s) }
      for _ in 0..<4 {
        let p = c.lane.point(rail.s), distance = speed * WorldClock.dt / 4
        let gap = motion?.occupancy.gap(rail, at: p, heading: c.lane.heading, walkersOnly: true).stop ?? .infinity
        rail.advance(min(distance, gap), dt: WorldClock.dt / 4) }
      c.body.ctl = .lane(rail); c.s = rail.s }
    c.syncBody() } }
// The high nibble is a namespace; the low 28 bits are local to one world.
// Routes may reuse serials next step. Live bodies must not reuse a serial.
enum CityIdentity: UInt32, CaseIterable {
  case resident = 0, worker, rider, vehicle, responder, hull, sheltered, tip, foot, convoy, visitor, route = 13
  private static let shift = 28
  private static let mask: UInt32 = (1 << shift) - 1
  func id(_ serial: UInt32) -> UInt32 {
    precondition(serial <= Self.mask)
    return rawValue << Self.shift | serial
  }
  func contains(_ id: UInt32) -> Bool { id >> Self.shift == rawValue }
  func issue(_ next: inout UInt32) -> UInt32 {
    defer { next += 1 }
    return id(next)
  }
  static func workerName(_ id: UInt32) -> String {
    precondition(worker.contains(id))
    return "p-" + String(id & mask, radix: 16)
  }
}
struct Locomotion: Sendable {
  struct Trait: Sendable {
    let radius, mass, vmax, stepH: Float
    var height: Float = Float(CityScale.humanHeight)
    var health: Int8 = 1, crew = false, trooper = false, crushes = false, crushable = false, flies = false
    func crushes(_ other: Trait) -> Bool { crushes && other.crushable && mass >= 25 * other.mass } }
  enum Kind: UInt8, CaseIterable, Sendable { case zombie, rifle, heavy, hazmat, runner, fireman, worker, civilian, dog, golem, kaiju, car, truck, heli, ufo, flyer
    private static let traits = allCases.map(\.definition)
    var trait: Trait { Self.traits[Int(rawValue)] }
    private var vehicle: CityScale.Vehicle { self == .car ? .sedan : .serviceTruck }
    private var definition: Trait { switch self {
    case .civilian: .init(radius: Float(CityScale.walkerRadius), mass: 70, vmax: 3.6, stepH: 0.65)
    case .dog: .init(radius: Float(CityScale.dogRadius), mass: 12, vmax: 4.2, stepH: 0.4, height: Float(CityScale.corgiHeight))
    case .zombie: .init(radius: Float(CityScale.uniformRadius), mass: 70, vmax: 6, stepH: 0.65, health: 2)
    case .runner: .init(radius: Float(CityScale.walkerRadius), mass: 70, vmax: 3.2, stepH: 0.65)
    case .rifle, .hazmat, .fireman, .worker: .init(radius: Float(CityScale.uniformRadius), mass: 90, vmax: 3.2, stepH: 0.65, health: self == .rifle || self == .hazmat ? 2 : 1, crew: true, trooper: self == .rifle || self == .hazmat)
    case .heavy: .init(radius: Float(CityScale.armouredRadius), mass: 110, vmax: 3.2, stepH: 0.65, health: 3, crew: true, trooper: true)
    case .kaiju: .init(radius: Float(CityScale.kaijuRadius), mass: 2e6, vmax: 3.2, stepH: 4, height: Float(CityScale.kaijuHeight), crushes: true)
    case .golem: .init(radius: Float(CityScale.titanRadius), mass: 40000, vmax: CityScale.titanPace, stepH: 1.2, height: Float(CityScale.titanHeight))
    case .car, .truck: .init(radius: Float(vehicle.turningRadius), mass: self == .car ? 1400 : 9000, vmax: 12, stepH: 0, height: Float(vehicle.height), crushable: true)
    case .heli, .ufo, .flyer: .init(radius: self == .ufo ? 4 : self == .heli ? 2 : 3, mass: self == .flyer ? 0 : 5000, vmax: self == .ufo ? 53 / 1.5 : 53, stepH: 0, height: 2.2, flies: true) } }
    var trooper: Bool { trait.trooper }; var crew: Bool { trait.crew }
    var health: Int8 { trait.health }; var vmax: Float { trait.vmax } }
  enum Owner: Equatable, Sendable { case combat, citizen(UInt32), car(String), crew(Int), flyer(Int) }

  enum Controller: Sendable { case flow(FlowClass), seek(SIMD3<Float>), script, hold, combat, ride(host: String, seat: Int); indirect case lane(Locomotion.Lane), air(CrewFlight) }
  static func limit(_ v: SIMD2<Float>, _ cap: Float) -> SIMD2<Float> { let d = simd_length_squared(v); return d > cap * cap ? v * (cap / sqrt(d)) : v }
  // Bodies move between partitions when their controller changes. Seated people have no
  // independent collision hull: their world transform is the carrier's transform.
  struct BodyTable: Sendable {
    var active: [Body] = [], street: [Body] = []
    var vehicles: [String: Body] = [:]
    var seats: [Int: [Body]] = [:]
    // Indoor residents share a home plot and start healthy at tick zero. Store their
    // reserved IDs as ranges until they need individual motion and health state.
    var homes: [UInt16: Range<UInt32>] = [:]
    var nextID: UInt32 = 0, fatalities = 0
  }
  private(set) var table = BodyTable()
  var bodies: [Body] {
    _read { yield table.active }
    _modify { yield &table.active } }
  var citizens: [Body] {
    _read { yield table.street }
    _modify { yield &table.street } }
  var plans = PlanQueue(), occupancy = WorldSpace(), planted: [CGPoint] = []
  private var threats = WorldSpace(pitch: 12)
  private var orderHeads: [Int] = [], orderNext: [Int] = []
  private var streetTransfers: [UInt32] = []
  mutating func attend(_ medicine: inout CityMedicine, graph: CityPathGraph, step: Int) {
    var serial: UInt32 = 0
    plans.begin(step)
    medicine.step(dt: WorldClock.dt, street: &table.street, field: &table.active) { a, b, travel in
      guard plans.admit(CityIdentity.route.issue(&serial)) else { return nil }
      return graph.medicalRoute(from: a, to: b, ambulance: travel == .ambulance)
    }
    streetTransfers.append(contentsOf: medicine.drainTransfers())
    for body in medicine.drainDeaths() {
      table.fatalities += 1
      retire(body, .decay, at: body.p, step: step)
    }
  }
  mutating func takeStreetTransfers() -> [UInt32] {
    let ids = streetTransfers; streetTransfers = []; return ids }
  struct VehicleHull: Sendable {
    let center: CGPoint, heading: CGVector, style: CityScale.Vehicle
    var z: Float { Locomotion.bridgeSupport(center) }
    func crosses(_ a: SIMD3<Float>, _ b: SIMD3<Float>, radius: Float) -> Bool {
      let normal = heading.cityNormal
      func local(_ p: SIMD3<Float>) -> CGPoint {
        let d = center.toward(CGPoint(city: p)); return CGPoint(x: d.dot(heading), y: d.dot(normal)) }
      let length = style.length / 2 + CGFloat(radius), width = style.width / 2 + CGFloat(radius)
      return citySegmentIntersects(local(a), local(b), CGRect(x: -length, y: -width, width: 2 * length, height: 2 * width)) }
    func push(_ p: SIMD3<Float>, radius: Float) -> SIMD3<Float> {
      let point = CGPoint(city: p), x = point.x - center.x, y = point.y - center.y
      let fore = x * heading.dx + y * heading.dy, side = x * heading.dy - y * heading.dx
      guard abs(p.z - z) < 0.7 else { return p }
      let length = style.length / 2 + CGFloat(radius) + 0.01, width = style.width / 2 + CGFloat(radius) + 0.01
      let dx = length - abs(fore), dy = width - abs(side)
      guard dx > 0, dy > 0 else { return p }
      let n = dx < dy ? heading : .init(dx: heading.dy, dy: -heading.dx)
      let signed = dx < dy ? (fore < 0 ? -dx : dx) : (side < 0 ? -dy : dy)
      let moved = point.cityShift(n, signed)
      return .init(Float(moved.x), Float(moved.y), p.z)
    }
  }
  /// Ground a held responder needs next. Anyone standing on it walks off by the shortest open side.
  enum Clearing: Sendable { case hull(VehicleHull), disc(CGPoint, CGFloat)
    func contains(_ p: SIMD3<Float>, radius: Float) -> Bool {
      switch self {
      case let .hull(hull): hull.push(p, radius: radius) != p
      case let .disc(center, reach): CGPoint(city: p).cityDistance(center) < reach + CGFloat(radius) } }
    func exits(from p: SIMD3<Float>, radius: Float) -> [SIMD3<Float>] {
      let foot = CGPoint(city: p), margin = CGFloat(radius) + 0.01
      func at(_ q: CGPoint) -> SIMD3<Float> { .init(Float(q.x), Float(q.y), p.z) }
      switch self {
      case let .hull(hull):
        let d = hull.center.toward(foot), side = hull.heading.cityNormal, x = d.dot(hull.heading), y = d.dot(side)
        let length = hull.style.length / 2 + margin, width = hull.style.width / 2 + margin
        return [(length, y), (-length, y), (x, width), (x, -width)]
          .map { hull.center.cityShift(hull.heading, $0.0).cityShift(side, $0.1) }
          .sorted { $0.cityDistance(foot) < $1.cityDistance(foot) }.map(at)
      case let .disc(center, reach):
        let away = center.cityDistance(foot) > 0.001 ? center.cityUnit(to: foot) : CGVector(dx: 1, dy: 0), bearing = atan2(away.dy, away.dx)
        return [0, 0.3, -0.3, 0.7, -0.7].map { turn in
          at(center.cityShift(.init(dx: cos(bearing + turn), dy: sin(bearing + turn)), reach + margin)) } } } }
  // Only one broad phase. Rectangular hulls use SAT/push rather than the crowd's disc law.
  var parked: [VehicleHull] = []
  private var laneOrder: [String] = [], parkedOrder: [Int] = []
  mutating func publishVehicles(_ bodies: [String: Body]) {
    if table.vehicles.keys != bodies.keys { laneOrder = bodies.keys.sorted() }
    table.vehicles = bodies }
  // Trips arrive in dictionary order. Reuse the deterministic stall permutation
  // while it is still valid; two simultaneous hull pushes are not commutative.
  private mutating func orderStalls() {
    if parkedOrder.count != parked.count { parkedOrder = Array(parked.indices) }
    let stalls = parked
    func precedes(_ i: Int, _ j: Int) -> Bool {
      let a = stalls[i].center, b = stalls[j].center
      return a.y == b.y ? a.x < b.x : a.y < b.y }
    if parkedOrder.cityEdges.contains(where: { precedes($1, $0) }) { parkedOrder.sort(by: precedes) } }
  private func clearVehicleHulls(_ p: SIMD3<Float>, radius: Float) -> SIMD3<Float> {
    var q = p
    _ = occupancy.visitHulls(near: p, radius: radius) { hull, _ in q = hull.push(q, radius: radius); return false }
    return q }
  private func tireTrauma(_ b: Body) -> Float {
    var pressure: Float = 0
    _ = occupancy.visitHulls(near: b.p, radius: b.kind.trait.radius) { hull, speed in
      guard speed > 0 else { return false }
      let depth = simd_length(hull.push(b.p, radius: b.kind.trait.radius) - b.p)
      pressure += depth * Curve.lg(speed * speed * 0.35)
      return false }
    return pressure }
  private mutating func indexFleet(_ crews: [Crew]) {
    occupancy.reset()
    for (i, foot) in planted.enumerated() { occupancy.insert(foot, .init(id: CityIdentity.foot.id(UInt32(i)), kind: .kaiju, radius: CityScale.footRadius)) }
    for c in crews where !c.body.kind.trait.flies {
      if let hull = c.groundHull(1) {
        occupancy.insert(hull, carrier: c.slot)
        // People standing in a held truck's next step are pushed out of it, like any other hull.
        if case let .hull(ahead)? = c.clearing { occupancy.insert(ahead, carrier: c.slot) } }
      else if !c.role.isVehicle { occupancy.insertCrew(c) } }
    orderStalls()
    for i in parkedOrder { occupancy.insert(parked[i]) }
    for id in laneOrder {
      if case let .lane(d) = table.vehicles[id]!.ctl, d.admitted {
        occupancy.insert(.init(center: d.position, heading: d.heading, style: d.style), speed: Float(d.speed)) } } }
  private mutating func indexActive(_ crews: [Crew]) {
    indexFleet(crews)
    for b in table.active { occupancy.insert(b) } }
  mutating func indexBodies(_ crews: [Crew]) {
    indexActive(crews)
    for b in table.street { occupancy.insert(b) } }
  enum Surface: UInt8, Sendable { case ground, wall, roof, air, water, dead, mantle }
  enum Tactic: UInt8, Sendable { case hold, advance, kite, flank, hunt, lunge, climb, pound, build, bag }
  struct Body: Sendable { let id: UInt32
    var owner = Owner.combat, ctl = Controller.combat, stride: UInt8 = 1, opacity: Float = 1, panic: Float = 0, lastStep = 0
    var kind: Kind, plot: UInt16, p, prev: SIMD3<Float>, v: SIMD3<Float> = .zero
    var surface: Surface = .ground, since = 0.0, floor: Float, box: Int32 = -1, face: UInt8 = 0
    // Completed ground travel excludes winches, flights and movement of the support.
    private(set) var groundTravel: Double = 0
    var chord: Float {
      if let bend { return hypot(bend.x - prev.x, bend.y - prev.y) + hypot(p.x - bend.x, p.y - bend.y) }
      return hypot(p.x - prev.x, p.y - prev.y)
    }
    // All controllers integrate only the accepted foot displacement. This
    // includes avoidance, but not attempted routes, deck lift or a missed hop.
    // Track fractional cycles independently of the physical odometer. A
    // pause earns no cadence credit; changing gait keeps the same foot ahead.
    private var cycles: Double = 0, strideLength: CGFloat = 0
    private func swing(_ distance: Float) -> Double {
      guard strideLength > 0 else { return 0 }
      return min(Double(distance) / strideLength, Double(stride) * WorldClock.dt * CityFootfall.maxCyclesPerSecond)
    }
    func gaitPhase(at alpha: Double) -> Double { cycles + alpha * swing(chord) }
    mutating func beginStride(standing: Bool = true, pace: CityFootfall.Pace = .walk, seed: Int? = nil) {
      if standing && !winching && impactTime == 0 && (surface == .ground || surface == .roof) {
        let distance = chord
        groundTravel += Double(distance)
        cycles = (cycles + swing(distance)).truncatingRemainder(dividingBy: 1)
      }
      strideLength = CityFootfall.cycleLength(pace, seed: seed ?? Int(id))
      prev = p; impactTime = 0; bend = nil
    }
    func travel(at alpha: Double) -> CGFloat { groundTravel + alpha * Double(chord) }
    var lifeAge = 0.0
    var temperament: Float { Float(id & 255) / 256 }
    var vitality: Float, trauma: Float = 0
    var fatigue: Float = 0, heat: Float = 0, appetite: Float = 0, morale: Float = 0.5
    var viralLoad: Float = 0
    var burn: UInt8 = 0, flat: UInt8 = 0, smear: UInt8 = 0
    static let recycleVitality: Float = -1.6
    var prone: Bool { surface == .dead }
    var hp: Int8 {
      get { Int8(clamping: Int((max(0, Float(vitality)) * Float(kind.health)).rounded(.up))) }
      set { vitality = Float(newValue) / Float(max(1, kind.health)) }
    }
    var stagger: UInt8 = 0, cooldown: UInt8 = 0, target: Int32 = -1, tactic: Tactic = .hold
    // Street responders route around furnishings. Direct rescue and combat
    // contacts use their own working envelopes at the incident itself.
    var followsStreet: Bool {
      kind == .worker && (tactic == .advance || tactic == .build) || kind == .runner && evacuating && plot == 0
    }
    var slot = -1, member = 0, aim: SIMD3<Float>?, turn = -1, hit = -1, desired: SIMD2<Float> = .zero, jump: SIMD3<Float>?
    var load: UInt8 = 0, camp = -1, winching = false
    var launch: SIMD3<Float> = .zero, launchV: SIMD3<Float> = .zero, flight: Float = 0, impactTime: Float = 0
    fileprivate var relaunch = false, apex: Float = 0
    fileprivate(set) var evacuating = false
    fileprivate var bend: SIMD3<Float>?
    fileprivate var route: [SIMD3<Float>] = [], service = CityIntent<SIMD3<Float>>.Order(), reroute = 0
    var riding: Bool { if case .ride = ctl { return true }; return false }
    mutating func board(host: String, seat: Int, at position: SIMD3<Float>) {
      settleTransfer(at: position)
      ctl = .ride(host: host, seat: seat)
    }
    mutating func alight(at position: SIMD3<Float>) {
      settleTransfer(at: position)
      ctl = .hold
    }
    private mutating func settleTransfer(at position: SIMD3<Float>) {
      (p, prev, floor, v, desired, jump, impactTime, flight) = (position, position, position.z, .zero, .zero, nil, 0, 0)
      route.removeAll(keepingCapacity: true); bend = nil; service.cancel(); reroute = 0
    }
    init(id: UInt32, kind: Kind, plot: UInt16, p: SIMD3<Float>, hp: Int8, slot: Int = -1, member: Int = 0) {
      (self.id, self.kind, self.plot, self.p, prev, vitality, self.slot, self.member, floor) =
        (id, kind, plot, p, p, Float(hp) / Float(max(1, kind.health)), slot, member, p.z)
      viralLoad = kind == .zombie ? 1 : 0
    }
    func arc(_ t: Float) -> SIMD3<Float> { cityBallistic(launch, launchV, t) }
    var reclamation: Float = 0
    var bloodInk: UInt32 {
      switch kind { case .zombie: 0x1F3A1C; case .golem: 0xC98A2E; case .kaiju, .ufo: 0x1FB5A8; default: 0x7A1420 }
    }
    func position(_ alpha: Double) -> SIMD3<Float> { let a = Float(alpha)
      if impactTime == 0 { guard let bend else { return prev + (p - prev) * a }
        let first = simd_distance(prev, bend), last = simd_distance(bend, p), d = a * (first + last)
        return d < first ? prev + (bend - prev) * (d / first) : last > 0 ? bend + (p - bend) * ((d - first) / last) : p }
      let t = min(flight, flight - impactTime + Float(WorldClock.dt) * a); var q = arc(t); q.z = max(q.z, floor); return q }
    fileprivate mutating func lift(_ now: Double) { if surface != .air { surface = .air; since = now; box = -1; apex = p.z }
      (launch, launchV, flight, relaunch) = (p, v, 0, false) } }
  struct Impulse: Sendable { let o: SIMD3<Float>, dir: SIMD2<Float>?, radius, force: Float, damage: Int8
    var cone = false, ward = false, body: UInt32? = nil, inner: Float = 0, energy: Float = 0
    func effect(at p: SIMD3<Float>, id: UInt32, kind: Kind) -> (SIMD3<Float>, Int8)? {
      guard (!ward && !cone || kind == .zombie), body == nil || body == id else { return nil }
      let d = p - o, d2 = simd_length_squared(d)
      if energy > 0 {
        let xy = SIMD2(d.x, d.y), d2 = simd_length_squared(xy)
        guard d2 < radius * radius, d2 >= inner * inner else { return nil }
        let length = sqrt(d2), k = cbrtf(energy), u = length / (1.6 * k), q = k / (1 + u * u * u)
        let radial = length > 0 ? xy / length : SIMD2<Float>(id.isMultiple(of: 2) ? 1 : -1, 0)
        let push = radial * (5 * q)
        return (.init(push.x, push.y, 2 * Curve.psi(q / 3)), Int8(clamping: Int((0.9 * q).rounded()))) }
      guard d2 < radius * radius else { return nil }
      let f = 1 - sqrt(d2) / radius, damage = kind.crew && body == nil ? 0 : Int8((Float(self.damage) * f).rounded())
      if let dir, !cone { let push = dir * (force * f); return (.init(push.x, push.y, 0), damage) }
      let xy = SIMD2(d.x, d.y), length = simd_length(xy)
      let radial = length > 0.0001 ? xy / length : SIMD2<Float>(id.isMultiple(of: 2) ? 1 : -1, 0)
      if cone, let dir, length > 0.0001, simd_dot(dir, radial) < 0.9063078 { return nil }
      let push = radial * (force * f)
      return (.init(push.x, push.y, 0.4 * simd_length(push)), damage) } }
  struct Event: Sendable {
    enum Kind: UInt8, Sendable { case rifle, blast, miss, splash, bite, turn, board, evacuate, settle, haul, absorb, decay, breach, salvage }
    let kind: Kind, from, to: SIMD3<Float>, step: Int, body: UInt32 }
  var events: [Event] = [], impulses: [Impulse] = []
  var remains: LazyFilterSequence<[Body]> { bodies.lazy.filter(\.prone) }
  var bloodDrops: [WorldState.Parcel] = []
  private(set) var retirements: [UInt32: Event] = [:]
  var boxes: [CityWorldBox] = [] { didSet { solidCells = [] } }
  var boxRange: [Range<Int>] = [0..<0], spawned: [UInt16: Int] = [:]
  private var solidCells: [UInt64] = []
  var spawnedAt: [UInt16: Int] = [:], pendingSpills: [UInt16] = []
  private struct PlotTileIndex: Sendable {
    let plotTiles: [[UInt16]], left, top, width, height: Int
    static func tile(_ position: CGFloat) -> Int { Int(floor(position / 16)) }
    // Within each 16-unit plot tile, one bit per 2x2 cell. Both endpoints
    // are inclusive. Only negative answers bypass the ordered box walk.
    static func mask(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ col: Int, _ row: Int) -> UInt64 {
      let left = max(0, Int(floor(x0 / 2)) - 8 * col), right = min(7, Int(floor(x1 / 2)) - 8 * col)
      let top = max(0, Int(floor(y0 / 2)) - 8 * row), bottom = min(7, Int(floor(y1 / 2)) - 8 * row)
      let columns = (UInt64(255) >> (7 - right)) & (UInt64(255) << left)
      let rows = (UInt64.max << (8 * top)) & (UInt64.max >> (8 * (7 - bottom)))
      return (columns * 0x0101_0101_0101_0101) & rows }
    func coverage(_ boxes: [CityWorldBox]) -> [UInt64] {
      guard !plotTiles.isEmpty, !boxes.isEmpty else { return [] }
      var cells = [UInt64](repeating: 0, count: plotTiles.count)
      for b in boxes {
        let x0 = max(left, Self.tile(b.minX)), x1 = min(left + width - 1, Self.tile(b.maxX))
        let y0 = max(top, Self.tile(b.minY)), y1 = min(top + height - 1, Self.tile(b.maxY))
        guard x0 <= x1, y0 <= y1 else { continue }
        for row in y0...y1 { for col in x0...x1 {
          cells[(row - top) * width + col - left] |= Self.mask(b.minX, b.minY, b.maxX, b.maxY, col, row) } } }
      return cells }
    init(_ rects: [CGRect]) { let bounds = rects.dropFirst().reduce(CGRect.null) { $0.union($1) }
      guard !bounds.isNull else { (plotTiles, left, top, width, height) = ([], 0, 0, 0, 0); return }
      let tile = Self.tile, x = tile(bounds.minX), y = tile(bounds.minY), w = tile(bounds.maxX) - x + 1, h = tile(bounds.maxY) - y + 1
      var plots = [[UInt16]](repeating: [], count: w * h)
      for (ord, r) in rects.enumerated().dropFirst() {
        for row in tile(r.minY)...tile(r.maxY) { for col in tile(r.minX)...tile(r.maxX) {
          plots[(row - y) * w + col - x].append(UInt16(ord)) } } }
      (plotTiles, left, top, width, height) = (plots, x, y, w, h) } }
  private let index: PlotTileIndex
  init(plotRects: [CGRect] = []) { index = PlotTileIndex(plotRects) }
  private(set) var barriers: [CityWorldBox] = [], barrierCell: [Int] = []
  private(set) var wallClosures = WorldSpace.Closures.empty
  private var barrierRuns: [[Int]] = []
  mutating func rebuildBarriers(_ f: WorldField, changed: [Int]) { var affected = Set(changed), free = Set<Int>()
    if !changed.isEmpty && barrierRuns.isEmpty { barrierRuns = .init(repeating: [], count: f.w * f.h) }
    for i in changed { f.neighbors(i) { if f.sealed[$0] > 0 { affected.insert($0) } } }
    for i in affected { var run = barrierRuns[i]; barrierRuns[i] = []
      free.formUnion(run)
      guard f.sealed[i] > 0 else { continue }
      run.removeAll(keepingCapacity: true)
      f.barrierSolids(i) { box in
        if let slot = free.popFirst() { barriers[slot] = box; barrierCell[slot] = i; run.append(slot) }
        else { run.append(barriers.count); barriers.append(box); barrierCell.append(i) } }
      barrierRuns[i] = run }
    // Keep the public arrays dense. Moving a tail box only touches its owner's run (at most three slots).
    while !free.isEmpty { let last = barriers.count - 1, box = barriers.removeLast(), i = barrierCell.removeLast()
      if free.remove(last) != nil { continue }
      let slot = free.removeFirst(), k = barrierRuns[i].firstIndex(of: last)!
      barriers[slot] = box; barrierCell[slot] = i; barrierRuns[i][k] = slot }
    // The route graph consumes the exact strips and posts swept by physics, not
    // a second grid of whole sealed cells. Reindex only on topology changes.
    if !changed.isEmpty { wallClosures = WorldSpace.Closures(footprints: barriers.map(\.footprint)).padded(by: CityScale.walkerRadius) } }
  func canBuild(_ solids: [CityWorldBox]) -> Bool { !solids.contains { occupied($0, swept: true) } }
  // Buildings may appear after resolution, but a cordon goes up before motion, at the start of the new segment.
  var hasPedestrians: Bool { !bodies.isEmpty || !citizens.isEmpty }
  private func occupied(_ box: CityWorldBox, swept: Bool = false) -> Bool {
    func intersects(_ b: Body) -> Bool {
      let r = box.footprint.cityInset(-CGFloat(b.kind.trait.radius))
      // Street walkers interpolate a multi-tick stride. The endpoint alone can be
      // clear while a new barrier would enclose their current foot or next step.
      if !swept && b.stride <= 1 { return b.surface != .water && Self.blocksFeet(b.p, box) && r.contains(CGPoint(city: b.p)) }
      guard b.surface != .water, Self.blocksFeet(b.p, box) || Self.blocksFeet(b.prev, box) else { return false }
      let start = CGPoint(city: b.prev), end = CGPoint(city: b.p)
      if let bend = b.bend.map(CGPoint.init(city:)) { return citySegmentIntersects(start, bend, r) || citySegmentIntersects(bend, end, r) }
      return r.contains(start) || r.contains(end) || citySegmentIntersects(start, end, r) }
    return bodies.contains(where: intersects) || citizens.contains(where: intersects) }
  func canBuild(_ i: Int, value: UInt8? = nil, _ f: WorldField) -> Bool { let next = value ?? UInt8(clamping: Int(f.sealed[i]) + 64)
    guard hasPedestrians, f.barrierTier(i, value: next) != f.barrierTier(i) else { return true }
    var clear = true
    func check(_ j: Int) { f.barrierSolids(j, proposed: i, value: next) { clear = clear && !occupied($0) } }
    check(i)
    if clear && f.sealed[i] == 0 { f.neighbors(i) { if f.sealed[$0] > 0 { check($0) } } }
    return clear }
  @inline(__always) private func nearbyBarrier(_ bounds: CGRect, _ f: WorldField, _ visit: (Int, CityWorldBox) -> Void) {
    guard !barriers.isEmpty, f.barrierBounds.cityInset(-0.05).intersects(bounds.cityInset(-0.001)) else { return }
    let (columns, rows) = f.cellRanges(in: bounds.cityInset(-0.05))
    for row in rows { for col in columns { let cell = row * f.w + col
      if f.sealed[cell] > 0 { for i in barrierRuns[cell] { visit(i, barriers[i]) } } } } }
  var feet: [CGPoint] = [], sites: [CGPoint] = []
  private static let dt = Float(WorldClock.dt), water = Float(CanyonTerrain.waterZ)
  func nearby(_ bounds: CGRect, _ visit: (Int, CityWorldBox) -> Void) {
    guard !boxes.isEmpty else { return }
    let x0 = bounds.minX, x1 = bounds.maxX, y0 = bounds.minY, y1 = bounds.maxY
    func overlaps(_ i: Int) -> Bool { let b = boxes[i]
      return x1 >= b.minX && x0 <= b.maxX && y1 >= b.minY && y0 <= b.maxY }
    func scan(_ range: Range<Int>) { for i in range where overlaps(i) { visit(i, boxes[i]) } }
    guard !index.plotTiles.isEmpty else { boxRange.forEach(scan); return }
    let tile = PlotTileIndex.tile, x = index.left, y = index.top, w = index.width
    let col0 = tile(x0), col1 = tile(x1), row0 = tile(y0), row1 = tile(y1)
    let left = max(x, col0), right = min(x + w - 1, col1)
    let top = max(y, row0), bottom = min(y + index.height - 1, row1)
    guard left <= right, top <= bottom else { return }
    if left == right, top == bottom {
      let k = (top - y) * w + left - x
      if !solidCells.isEmpty, col0 == col1, row0 == row1 {
        let bits = solidCells[k]
        if bits == 0 || bits & PlotTileIndex.mask(x0, y0, x1, y1, left, top) == 0 { return } }
      for ord in index.plotTiles[k] { scan(boxRange[Int(ord)]) }
      return }
    // Emit only at the first common tile. Plot ordinals and their contiguous
    // ranges are already in box order, including contacts exactly on a seam.
    for row in top...bottom { for col in left...right {
      let k = (row - y) * w + col - x
      // A clamped first tile can own an outlying box outside the index.
      if !solidCells.isEmpty, left == col0, top == row0 {
        let bits = solidCells[k]
        if bits == 0 || bits & PlotTileIndex.mask(x0, y0, x1, y1, col, row) == 0 { continue } }
      for ord in index.plotTiles[k] {
        for i in boxRange[Int(ord)] where overlaps(i) {
          let b = boxes[i]
          if max(top, tile(b.minY)) == row, max(left, tile(b.minX)) == col { visit(i, b) } } } } } }
  mutating func spawn(_ kind: Kind, _ plot: UInt16, _ p: SIMD3<Float>, slot: Int = -1, member: Int = 0) {
    let id = CityIdentity.resident.issue(&table.nextID)
    bodies.append(.init(id: id, kind: kind, plot: plot, p: p, hp: kind.health, slot: slot, member: member)) }
  mutating func staff(_ crews: [Crew], capacity: Int = Crew.stationCapacity) {
    // Fill active seats across the fleet first; the last residents take relief seats.
    var available = capacity, counts = [Int](repeating: 0, count: crews.count)
    for relief in [false, true] {
      while available > 0 {
        let before = available
        for (i, c) in crews.enumerated() where available > 0 {
          let limit = Crew.capacity(c.role, reserve: relief ? Int(c.reserve) : 0)
          if counts[i] < limit { counts[i] += 1; available -= 1 }
        }
        if before == available { break }
      }
    }
    for (index, c) in crews.enumerated() {
      let squad = Self.squad(c.role)
      guard !squad.isEmpty, table.seats[c.slot] == nil else { continue }
      var riders: [Body] = []
      for i in 0..<counts[index] {
        // A scenario may start mid-call with members already standing on the ground.
        if i < squad.count, bodies.contains(where: { $0.slot == c.slot && $0.member == i }) { continue }
        let kind: Kind = i < squad.count ? squad[i] : .civilian
        let id = CityIdentity.rider.id(UInt32(c.slot) << 8 | UInt32(UInt8(i)))
        var b = Body(id: id, kind: kind, plot: 0, p: c.body.p, hp: kind.health, slot: c.slot, member: i)
        b.ctl = .hold; riders.append(b) }
      table.seats[c.slot] = riders } }
  private mutating func disembark(_ c: Crew, member: Int, as kind: Kind, plot: UInt16, at p: SIMD3<Float>) -> Bool {
    guard let i = table.seats[c.slot]?.firstIndex(where: { $0.member == member }) ??
      table.seats[c.slot]?.firstIndex(where: { $0.kind == .civilian }) else { return false }
    var b = table.seats[c.slot]!.remove(at: i)
    retirements[b.id] = nil
    (b.member, b.kind, b.plot, b.p, b.prev, b.floor, b.ctl) = (member, kind, plot, p, p, p.z, .combat)
    bodies.append(b); return true }
  func awaitingBoarding(_ slot: Int) -> Bool { bodies.contains { $0.slot == slot } }
  func hasCargo(_ slot: Int) -> Bool { bodies.contains { $0.slot == slot && $0.hp > 0 && $0.surface != .water && $0.tactic == .bag } }
  /// A squad stays for the dead of its own district while it still has a medic to send.
  func recovers(_ c: Crew, _ f: WorldField) -> Bool {
    guard c.role == .military, c.air == nil, c.thermal == nil, let ord = f.ordinal[c.plot], needsHaul(ord) else { return false }
    return c.reserve > 0 || bodies.contains { $0.slot == c.slot && $0.kind == .hazmat && $0.hp > 0 } }
  func needsHaul(_ ord: UInt16) -> Bool {
    table.active.indices.contains { table.active[$0].prone && table.active[$0].plot == ord && table.active[$0].load == 0 } }
  private mutating func retire(_ b: Body, _ kind: Event.Kind, at p: SIMD3<Float>, step: Int) {
    if kind == .board, b.load == 2, let cargo = remains.first(where: { Int32($0.id) == b.target }) {
      retire(cargo, .haul, at: p, step: step) }
    if kind == .board {
      var rider = b
      (rider.p, rider.prev, rider.v, rider.ctl, rider.surface) = (p, p, .zero, .hold, .ground)
      (rider.aim, rider.tactic, rider.target, rider.load, rider.winching) = (nil, .hold, -1, 0, false)
      rider.route.removeAll(keepingCapacity: false)
      table.seats[b.slot, default: []].append(rider) }
    retirements[b.id] = .init(kind: kind, from: b.p, to: p, step: step, body: b.id) }
  func alive(_ plot: UInt16) -> Int { bodies.reduce(0) { $0 + ($1.plot == plot && $1.kind == .zombie && $1.hp > 0 && $1.surface != .water ? 1 : 0) } }
  mutating func emit(_ kind: Event.Kind, _ from: SIMD3<Float>, _ to: SIMD3<Float>, _ step: Int, _ body: UInt32) {
    if events.count == 24 { events.removeFirst() }
    events.append(.init(kind: kind, from: from, to: to, step: step, body: body)) }
  mutating func configure(_ plots: [CityPlot], plans: [BuildingID: BuildingPlan], field: inout WorldField, changed: Set<UInt16>? = nil) {
    guard changed?.isEmpty != true else { return }
    assert(plots.lazy.map(\.id).elementsEqual(field.plotIDs))
    let old = boxes, ranges = boxRange, reuse = changed != nil && ranges.count == plots.count + 1
    var solids: [CityWorldBox] = []; solids.reserveCapacity(old.count)
    boxRange = [0..<0]; boxRange.reserveCapacity(plots.count + 1)
    for (offset, p) in plots.enumerated() {
      let ord = offset + 1, start = solids.count, dirty = changed?.contains(UInt16(ord)) != false
      if reuse && !dirty { solids.append(contentsOf: old[ranges[ord]]) }
      else { for slot in 0..<(p.isCivic ? 1 : p.buildings.count) { guard let plan = plans[.init(plotID: p.id, slot: slot)] else { continue }
        assert(plan.solids.first.map { field.perimeterRects[ord].contains($0.footprint) } ?? true)
        solids.append(contentsOf: plan.solids) } }
      let range = start..<solids.count
      boxRange.append(range)
      if dirty { field.stamp(UInt16(ord), solids[range]) } }
    let geometryChanged = ranges != boxRange || old != solids
    let coverage = geometryChanged ? index.coverage(solids) : solidCells
    boxes = solids; solidCells = coverage
    if field.clear.isEmpty || geometryChanged { field.rebuildClearance(boxes: boxes, barriers: barriers) }
    guard !bodies.isEmpty, geometryChanged else { return }
    for i in bodies.indices where bodies[i].box >= 0 {
      let j = Int(bodies[i].box)
      guard old.indices.contains(j) else { bodies[i].box = -1; continue }
      var lo = 0, hi = ranges.count
      while lo < hi { let mid = (lo + hi) / 2
        if ranges[mid].upperBound <= j { lo = mid + 1 } else { hi = mid } }
      bodies[i].box = boxRange[lo].first { boxes[$0] == old[j] }.map(Int32.init) ?? -1 } }
  // Vertical transport doesn't change the XY broad phase or the occupancy
  // mask. A moving hall is not new construction and cannot be deferred.
  mutating func moveDeck(_ ord: Int, to z: CGFloat) {
    guard boxRange.indices.contains(ord), let first = boxRange[ord].first else { return }
    let dz = z - boxes[first].minZ
    guard dz != 0 else { return }
    let cells = solidCells
    for i in boxRange[ord] { boxes[i] = boxes[i].offsetBy(dx: 0, dy: 0, dz: dz) }
    solidCells = cells
  }
  func support(_ p: SIMD3<Float>, _ f: WorldField) -> (z: Float, surface: Surface, box: Int32) { let xy = CGPoint(city: p)
    guard let i = f.index(xy) else { return (Self.water, .air, -1) }
    let sag = f.bridgeSurface(xy), deck = CityBridge.shared.surfaceZ(at: xy)
    let bridge = sag ?? Float(deck)
    if bridge > 0, p.z >= bridge - 0.52 { return (bridge, .ground, -2) }
    let ord = f.exactPlot(xy, i)
    if !boxes.isEmpty, boxRange.indices.contains(ord) { var roof = -Float.infinity, j: Int32 = -1
      for k in boxRange[ord] where boxes[k].footprint.contains(xy) { let z = Float(boxes[k].maxZ)
        if z > roof { (roof, j) = (z, Int32(k)) } }
      if j >= 0 { return (roof, p.z >= roof - 0.1 ? .roof : .wall, j) } }
    return ground(xy, i, ord, f, deck, sag) }
  static func bridgeSupport(_ point: CGPoint, approachingFrom z: Float = .infinity) -> Float {
    let deck = Float(CityBridge.shared.surfaceZ(at: point))
    return z >= deck - 0.52 ? deck : 0
  }
  private func ground(_ xy: CGPoint, _ i: Int, _ ord: Int, _ f: WorldField, _ bridge: CGFloat, _ sag: Float?) -> (z: Float, surface: Surface, box: Int32) {
    for box in f.felledLogs.values where box.footprint.contains(xy) {
      return (Float(box.maxZ), .ground, -1) }
    if let z = sag, z < Float(bridge) {
      return z > Self.water ? (z, .ground, -2) : (Self.water, .air, -1) }
    if bridge > 0 { return (Float(bridge), .ground, -2) }
    if ord != 0 {
      guard let form = f.landforms[ord] else { return (Float(f.plotZ[ord]) - f.gougeDepth(i), .ground, -1) }
      let dz = f.deckRelief(ord, xy), wet = dz < 0 && form.kind != .mesa
      return (Float(f.deck(ord).height(xy) + dz) - f.gougeDepth(i), wet ? .water : .ground, -1) }
    if f.flags[i] & WorldField.walkable != 0 && !f.islandOrd[Int(f.plot[i])] && f.valley?.contains(xy) != true { return (-f.gougeDepth(i), .ground, -1) }
    return (f.drop[i], .air, -1) }
  // Intersect the horizontal slab first, then test the height over that interval.
  func crossings(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ field: WorldField?, radius: CGFloat = 0,
                 _ visit: (Int, CityWorldBox, Float, Float) -> Void) {
    let p = CGPoint(city: a), q = CGPoint(city: b), bounds = CGRect.citySpan(p, q).cityInset(-radius)
    func intersect(_ i: Int, _ box: CityWorldBox) {
      if let (lo, hi) = citySegmentInterval(p, q, box.footprint.cityInset(-radius)) { visit(i, box, Float(lo), Float(hi)) } }
    nearby(bounds, intersect)
    if let field { nearbyBarrier(bounds, field) { intersect(-1 - $0, $1) } } }
  func contact(_ a: SIMD3<Float>, _ b: SIMD3<Float>, height: (Float) -> Float, apex: Float = 0,
               field: WorldField? = nil, radius: CGFloat = 0) -> (Float, Int32, Bool)? {
    var hit: (Float, Int32, Bool)?
    crossings(a, b, field, radius: radius) { i, box, enter, exit in
      // Even a roof hit cannot precede entry into its horizontal footprint.
      if let hit, enter >= hit.0 { return }
      let top = Float(box.maxZ), base = Float(box.minZ), z = height(enter), peak = min(exit, max(enter, apex))
      let roof = z > top || z >= top - 0.0001 && apex > enter
      if roof { let end = height(exit); guard end < top || exit > peak && end == top else { return } }
      else if z < base && height(peak) < base { return }
      var t = roof ? peak : enter
      if roof || z < base { var end = roof ? exit : peak
        for _ in 0..<12 { let m = (t + end) * 0.5
          if roof ? height(m) > top : height(m) < base { t = m } else { end = m } }
        t = end }
      if t == 0, radius > 0, z < top, Self.leaves(CGPoint(city: a), CGPoint(city: b), box.footprint) { return }
      if hit == nil || t < hit!.0 { hit = (t, Int32(i), roof) } }
    return hit }
  func blocked(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Bool {
    // Straight sight lines need only the z interval across each footprint, not a ballistic root search.
    let p = CGPoint(city: a), q = CGPoint(city: b)
    var hit = false
    nearby(.citySpan(p, q)) { _, box in
      guard !hit, let (lo, hi) = citySegmentInterval(p, q, box.footprint) else { return }
      let z = a.z + (b.z - a.z) * Float(lo), end = a.z + (b.z - a.z) * Float(hi)
      hit = max(z, end) >= Float(box.minZ) && min(z, end) <= Float(box.maxZ) }
    return hit }
  func climb(_ b: inout Body, _ step: Int, _ f: WorldField) -> Bool { let p = CGPoint(city: b.p)
    var best: (SIMD3<Float>, Int32, UInt8)?, distance: Float = 3
    nearby(p.citySquare(3)) { i, q in
      guard b.p.z >= Float(q.minZ) - 0.4, b.p.z < Float(q.maxZ) - 0.4, q.footprint.cityDistance(to: p) < 3 else { return }
      func face(_ x: CGFloat, _ y: CGFloat, _ face: UInt8) { let v = SIMD3(Float(x), Float(y), b.p.z), d = simd_distance(b.p, v)
        if d < distance { best = (v, Int32(i), face); distance = d } }
      if p.x >= q.maxX { face(q.maxX + 0.31, min(q.maxY - 0.15, max(q.minY + 0.15, p.y)), 0) }
      if p.y >= q.maxY { face(min(q.maxX - 0.15, max(q.minX + 0.15, p.x)), q.maxY + 0.31, 1) } }
    guard let (q, i, face) = best, sweep(b.p, q, f, inset: CGFloat(b.kind.trait.radius)) == nil else { return false }
    if distance > 0.35 { let d = q - b.p; b.desired = .init(d.x, d.y) / distance * min(3, distance / Self.dt); return false }
    (b.p, b.box, b.face, b.surface, b.tactic, b.since, b.v) = (q, i, face, .wall, .climb, Double(step) * WorldClock.dt, .zero)
    return true }
  private func perimeter(_ b: Body, _ f: WorldField) -> CGRect? { let n = Int(b.plot)
    return b.kind != .zombie || n == 0 ? nil : f.islandOrd[n] ? f.plotRects[n] : f.perimeterRects[n] }
  func loose(_ b: Body, _ f: WorldField) -> Bool {
    b.kind == .zombie && b.hp > 0 && b.surface != .water && b.plot != 0 && !f.islandOrd[Int(b.plot)] && !f.perimeterRects[Int(b.plot)].contains(CGPoint(city: b.p)) }
  func held(_ b: Body, to q: SIMD3<Float>, _ f: WorldField, step: Int) -> Bool {
    guard let r = perimeter(b, f), r.contains(CGPoint(city: b.p)), !r.contains(CGPoint(city: q)) else { return false }
    if f.islandOrd[Int(b.plot)] { return true }
    let a = r.cityInset(f.cell / 2), p = CGPoint(x: CGFloat(q.x).clamped(to: a.minX...a.maxX), y: CGFloat(q.y).clamped(to: a.minY...a.maxY))
    if let i = f.index(p), f.flags[i] & WorldField.walled != 0 { return false }
    return step < (spawnedAt[b.plot] ?? 0) + 180 || bodies.contains { $0.kind.crew && $0.hp > 0 && $0.surface != .water && distance($0.p, q) <= 6 } }
  private static func blocksFeet(_ p: SIMD3<Float>, _ box: CityWorldBox) -> Bool {
    p.z < Float(box.maxZ) - 0.001 && p.z + 0.55 >= Float(box.minZ) }
  private static func leaves(_ a: CGPoint, _ b: CGPoint, _ r: CGRect) -> Bool {
    // A diagonal step can retreat from one face while cutting into the other
    // face's clearance. Only the separating axis may authorize a t=0 escape.
    let x = max(r.minX - a.x, a.x - r.maxX), y = max(r.minY - a.y, a.y - r.maxY)
    return x >= y && (a.x <= r.minX && b.x < a.x || a.x >= r.maxX && b.x > a.x) ||
      y >= x && (a.y <= r.minY && b.y < a.y || a.y >= r.maxY && b.y > a.y) }
  private func sweep(_ p: SIMD3<Float>, _ q: SIMD3<Float>, _ f: WorldField, walls: Bool = true, inset: CGFloat = CityScale.walkerRadius,
                     street: Bool = false) -> (t: Float, axis: Int, box: CityWorldBox, cell: Int)? {
    guard street || !barriers.isEmpty || walls && (!boxes.isEmpty || !gatePiers.isEmpty || !f.districtSolids.footprints.isEmpty) else { return nil }
    let a = CGPoint(city: p), b = CGPoint(city: q), span = CGRect.citySpan(a, b).cityInset(-inset)
    var hit: (Float, Int, CityWorldBox, Int)?
    func test(_ box: CityWorldBox, _ cell: Int, pier: Bool = false) {
      guard hit?.0 != 0, pier || Self.blocksFeet(p, box) else { return }
      let footprint = box.footprint
      // Gate piers already include pedestrian clearance; wider rigs need only the excess.
      let r = pier ? footprint.cityInset(-max(0, inset - 0.31)) : footprint.cityInset(-inset)
      // A stationary segment clips to [0, 1] on either boundary and
      // cannot leave a face. CGRect.contains would exclude the far edges.
      if a == b {
        if a.x >= r.minX, a.x <= r.maxX, a.y >= r.minY, a.y <= r.maxY { hit = (0, 1, box, cell) }
        return }
      guard let (t, exit) = citySegmentInterval(a, b, r), hit == nil || t < CGFloat(hit!.0),
            pier || exit > 0 && (t != 0 || !Self.leaves(a, b, footprint)) else { return }
      let x = a.x + (b.x - a.x) * t, axis = b.x != a.x && abs(x - (b.x > a.x ? r.minX : r.maxX)) < 0.00001 ? 0 : 1
      hit = (Float(t), axis, box, cell) }
    if walls, !boxes.isEmpty { nearby(span) { _, box in test(box, -1) } }
    if hit?.0 == 0 { return hit }
    if street, f.streetSolids.visit(span, { footprint in
      if footprint.rect.intersects(span) { test(footprint.districtBox, -1) }
      return hit?.0 == 0
    }) { return hit }
    if walls, !f.districtSolids.footprints.isEmpty {
      if f.districtSolids.visit(span, { footprint in
        test(footprint.districtBox, -1)
        return hit?.0 == 0
      }) { return hit }
    }
    if walls { for pier in gatePiers where span.maxX >= pier.minX && span.minX <= pier.maxX && span.maxY >= pier.minY && span.minY <= pier.maxY {
      test(pier.cityBox(0, 2.6), -1, pier: true) } }
    nearbyBarrier(span, f) { i, box in test(box, barrierCell[i]) }
    return hit }
  func walkable(from p: SIMD3<Float>, to q: SIMD3<Float>, field: WorldField, radius: CGFloat = CityScale.walkerRadius) -> Bool {
    sweep(p, q, field, inset: radius, street: true) == nil }
  // Market queues and inspections are authored as points, not routes. Pick the nearest
  // free side of the storefront, keeping the requested elevation on an upper deck.
  func standingRoom(_ p: SIMD3<Float>, _ field: WorldField) -> SIMD3<Float>? {
    if walkable(from: p, to: p, field: field) { return p }
    // Every candidate keeps the same elevation. The unexpanded interior
    // of a blocking district remains blocked for this entire ring search.
    var interior: CGRect?
    let foot = CGPoint(city: p)
    if !field.districtSolids.footprints.isEmpty {
      _ = field.districtSolids.visit(.init(origin: foot, size: .zero)) { solid in
        guard solid.rect.contains(foot), Self.blocksFeet(p, solid.districtBox) else { return false }
        interior = solid.rect
        return true } }
    for ring in 1...16 {
      let radius = Float(ring) * 0.4
      for offset in Self.berthDirections {
        let q = p + offset * radius
        if interior?.contains(CGPoint(city: q)) == true { continue }
        if walkable(from: q, to: q, field: field) { return q } } }
    return nil }
  private static let berthDirections = (0..<12).map { i in
    let angle = Float(i) * .pi / 6
    return SIMD3(cos(angle), sin(angle), 0) }
  var gatePiers: [CGRect] = []
  func roofZ(at p: SIMD3<Float>) -> Float {
    let xy = CGPoint(city: p)
    var z: CGFloat = 0
    nearby(xy.citySquare(0.5)) { _, box in if box.footprint.contains(xy) { z = max(z, box.maxZ) } }
    return Float(z)
  }
  func kaijuWalkable(from a: CGPoint, to b: CGPoint, field: WorldField) -> Bool {
    let interior = field.groundBounds.cityInset(CityScale.kaijuRadius)
    if !interior.contains(b) {
      // A resized survey can strand an existing stance outside the margin.
      // Permit only escape edges, including when it takes several cells.
      func deficit(_ p: CGPoint) -> CGFloat {
        max(interior.minX - p.x, p.x - interior.maxX, interior.minY - p.y, p.y - interior.maxY)
      }
      guard deficit(b) < deficit(a) else { return false }
    }
    let p = SIMD3(Float(a.x), Float(a.y), 0), q = SIMD3(Float(b.x), Float(b.y), 0)
    return !occupancy.crossesVehicle(from: a, to: b, radius: CityScale.kaijuRadius) &&
      sweep(p, q, field, inset: CityScale.kaijuRadius) == nil
  }
  func titanWalkable(from a: CGPoint, to b: CGPoint, field: WorldField) -> Bool {
    !occupancy.crossesVehicle(from: a, to: b, radius: CityScale.titanRadius) && titanClears(a, b, z: 0, field)
  }
  /// The titan's envelope is a disc. Squares inflated by its radius would close every wide street corner to it.
  /// Its route and its steps share this test, so a planned leg can always be walked.
  private func titanClears(_ a: CGPoint, _ b: CGPoint, z: Float, slack: CGFloat = 0, _ f: WorldField) -> Bool {
    let r = CityScale.titanRadius - slack
    if gatePiers.isEmpty, let i = f.index(b), f.clearance(i) >= r + a.cityDistance(b) + f.cell { return true }
    let span = CGRect.citySpan(a, b).cityInset(-r), foot = SIMD3(Float(a.x), Float(a.y), z)
    var clear = true
    func test(_ rect: CGRect) {
      guard clear else { return }
      let start = rect.cityDistance(to: a), near = citySegmentIntersects(a, b, rect) ? 0 :
        rect.cityCorners.reduce(min(start, rect.cityDistance(to: b))) { min($0, cityPointSegmentDistance($1, a, b)) }
      // Something may have been built inside the envelope. Walking away from it is allowed.
      if near < r, near < start || rect.cityDistance(to: b) <= start { clear = false } }
    nearby(span) { _, box in if Self.blocksFeet(foot, box) { test(box.footprint) } }
    _ = f.districtSolids.visit(span) { site in if Self.blocksFeet(foot, site.districtBox) { test(site.rect) }; return !clear }
    for pier in gatePiers where pier.intersects(span) { test(pier) }
    nearbyBarrier(span, f) { _, box in if Self.blocksFeet(foot, box) { test(box.footprint) } }
    return clear }
  // Both actors must reserve the same clearance, including during a dwell.
  static let giantClearance: CGFloat = 0.6
  func slideGiant(_ b: inout Body, to q: SIMD3<Float>, _ f: WorldField) -> SIMD3<Float> {
    let r = CGFloat(b.kind.trait.radius), start = CGPoint(city: b.p)
    let candidate: SIMD3<Float>
    if b.kind == .golem {
      let along = [q, .init(q.x, b.p.y, q.z), .init(b.p.x, q.y, q.z)]
      candidate = along.first { titanClears(start, CGPoint(city: $0), z: b.p.z, slack: 0.01, f) } ?? b.p
    } else { candidate = slide(&b, to: q, f) }
    let end = CGPoint(city: candidate)
    guard end != start else { return candidate }
    // A giant cannot rely on pushing the crowd clear: the next pose may already
    // be reserved for a full LOD interval. Yield to the whole interpolated segment.
    func blocks(_ actor: borrowing Body) -> Bool {
      guard actor.surface == .ground, !actor.winching, abs(actor.p.z - candidate.z) < 2 else { return false }
      let gap = r + CGFloat(actor.kind.trait.radius) + Self.giantClearance
      let a = CGPoint(city: actor.prev), p = CGPoint(city: actor.p)
      guard abs(p.x - end.x) < gap + 5, abs(p.y - end.y) < gap + 5 else { return false }
      let d = cityPointSegmentDistance(end, a, p)
      return d < gap && d < cityPointSegmentDistance(start, a, p)
    }
    if table.street.indices.contains(where: { blocks(table.street[$0]) })
      || table.active.indices.contains(where: { blocks(table.active[$0]) }) { return b.p }
    if occupancy.crossesVehicle(from: start, to: end, radius: r) { return b.p }
    return candidate
  }
  private func slide(_ b: inout Body, to q: SIMD3<Float>, _ f: WorldField, street: Bool = false,
                     firstHit: (t: Float, axis: Int, box: CityWorldBox, cell: Int)? = nil) -> SIMD3<Float> {
    let inset = CGFloat(b.kind.trait.radius)
    var p = b.p, d = q - p
    for pass in 0..<2 {
      let end = p + d
      // Reconstructing q can round differently from the original goal.
      let known = pass == 0 && end == q ? firstHit : nil
      guard let h = known ?? sweep(p, end, f, inset: inset, street: street) else { p = end; break }
      let t = max(0, h.t - 0.01)
      p += d * t; d *= 1 - t; d[h.axis] = 0; b.v[h.axis] = 0
      if d == .zero { break }
      if b.bend == nil { b.bend = p } }
    return p }
  private func lift(_ b: inout Body, _ f: WorldField, _ now: Double) {
    let p = b.p, vz = b.v.z, point = CGPoint(city: p)
    if let i = f.index(point) {
      let ord = f.exactPlot(point, i), height = ground(point, i, ord, f, CityBridge.shared.surfaceZ(at: point), f.bridgeSurface(point)).z
      let t = (vz + sqrt(max(0, vz * vz + 56 * (p.z - height)))) / 28
      if t > 0.001 { var end = p + b.v * t; end.z = height
        let r = perimeter(b, f) ?? (ord > 0 ? f.plotRects[ord] : nil)
        if b.kind.crew || support(end, f).surface != .air, let r = r?.cityInset(0.31), !r.isEmpty, r.cityInset(-0.31).contains(point), !r.contains(CGPoint(city: end)) {
          end.x = end.x.clamped(to: Float(r.minX)...Float(r.maxX)); end.y = end.y.clamped(to: Float(r.minY)...Float(r.maxY))
          if dry(end, f, r) == nil { end = berth(end, f, r) ?? p }
          (b.v.x, b.v.y) = ((end.x - p.x) / t, (end.y - p.y) / t) }
        if b.kind.crew, dry(end, f) == nil || support(end, f).z > p.z + vz * vz / 56 { b.v.x = 0; b.v.y = 0 } } }
    b.lift(now) }
  private func fly(_ b: inout Body, _ f: WorldField, _ now: Double) -> Bool { let start = b.flight, p = b.p, q = b.arc(start + Self.dt)
    let vz = b.v.z
    func height(_ fraction: Float) -> Float { let t = fraction * Self.dt; return p.z + vz * t - 14 * t * t }
    let hit = contact(p, q, height: height, apex: vz / (28 * Self.dt), field: f, radius: 0.3)
    var duration = Self.dt, s = support(q, f), side: CityWorldBox?
    if let (t, i, roof) = hit { let box = i >= 0 ? boxes[Int(i)] : barriers[Int(-1 - i)], z = Float(box.maxZ)
      if i >= 0, roof || abs(height(t) - z) < 0.001 && vz <= 0, box.footprint.contains(CGPoint(city: b.arc(start + t * Self.dt))) {
        duration *= t; s = (z, .roof, i)
      } else { duration *= max(0, t - 0.002); side = box } }
    // A descending body can cross the slab before the projected endpoint reaches a wall or a gap.
    let deck = b.kind.crew && !f.islandOrd[Int(b.plot)] ? support(p, f).z : Float(f.plotZ[Int(b.plot)])
    if p.z >= deck, height(duration / Self.dt) < deck, p.z > deck || vz > 0 {
      let t = (vz + sqrt(vz * vz + 56 * (p.z - deck))) / 28, base = support(b.arc(start + t), f)
      if base.surface == .ground, base.z == deck { duration = t; s = base; side = nil } }
    if hit == nil {
      if s.surface == .wall || p.z < s.z - 0.1 && s.surface != .air { s = (f.index(CGPoint(city: q)).map { f.drop[$0] } ?? Self.water, .air, -1) }
      if q.z < s.z, p.z >= s.z { let t = (vz + sqrt(vz * vz + 56 * (p.z - s.z))) / 28
        if s.surface != .air && support(b.arc(start + t), f).surface == .air { s = (f.index(CGPoint(city: q)).map { f.drop[$0] } ?? Self.water, .air, -1)
        } else { duration = min(duration, t) } } }
    b.apex = max(b.apex, height(min(duration, max(0, vz / 28)) / Self.dt))
    b.flight += duration; b.impactTime = duration; b.p = b.arc(b.flight); b.v.z -= 28 * duration
    b.floor = side != nil ? min(p.z, b.p.z) : s.z
    if let box = side { let x = (b.p.x - Float(box.minX + box.maxX) * 0.5) / max(0.15, Float(box.maxX - box.minX) * 0.5 + 0.3)
      let y = (b.p.y - Float(box.minY + box.maxY) * 0.5) / max(0.15, Float(box.maxY - box.minY) * 0.5 + 0.3)
      let axis = abs(x) > abs(y) ? 0 : 1, sign: Float = (axis == 0 ? x : y) < 0 ? -1 : 1
      b.v[axis] = sign * max(1.2, abs(b.v[axis]) * 0.35)
      if b.p.z >= Float(box.maxZ) - 0.001 { b.v.z = max(3, -b.v.z * 0.35) }
      b.relaunch = true; return false }
    guard b.p.z <= s.z + 0.001, b.v.z <= 0 else { return false }
    b.p.z = s.z
    if s.surface != .air { let drop = max(0, b.apex - s.z - 4); b.trauma += 0.045 * drop * drop }
    (b.surface, b.since, b.box, b.v, b.stagger) = (s.surface == .air ? .water : b.hp == 0 ? .dead : s.surface, now, s.box, .zero, 2)
    return b.surface == .water }
  mutating func salvage(_ id: UInt32, at hook: CGPoint, step: Int) {
    guard let i = bodies.firstIndex(where: { $0.id == id && $0.prone && $0.target < 0 }),
          hook.cityDistance(CGPoint(city: bodies[i].p)) < 0.01 else { return }
    let b = bodies.remove(at: i); retire(b, .salvage, at: b.p, step: step)
  }
  mutating func absorb(at p: CGPoint, field f: inout WorldField, step: Int) {
    let now = Double(step) * WorldClock.dt
    for i in bodies.indices.reversed() where bodies[i].prone && bodies[i].target < 0 {
      let proximity = 1 - Curve.ss(0.8, 1.8, Float(p.cityDistance(CGPoint(city: bodies[i].p))))
      let age = Curve.psi(Float(now - bodies[i].since) / 45)
      bodies[i].reclamation += Self.dt * proximity * (0.4 + age)
      if bodies[i].reclamation >= 1 { recycle(i, .absorb, &f, step) } } }
  private mutating func recycle(_ index: Int, _ kind: Event.Kind, _ f: inout WorldField, _ step: Int) {
    let b = bodies.remove(at: index); retire(b, kind, at: b.p, step: step)
    guard let i = f.index(CGPoint(city: b.p)) else { return }
    if kind == .absorb { f.moss[i] = max(f.moss[i], 200) }
    else { f.moss[i] = UInt8(clamping: Int(f.moss[i]) + 96); f.blight[i] = UInt8(clamping: Int(f.blight[i]) + 32) }
    f.markDecals() }
  private mutating func streetContact(_ f: WorldField, step: Int) {
    guard !table.street.isEmpty else { return }
    // Only live, indexed zombies can initiate contact. Transfers add
    // runners, so these rows stay valid until this street pass ends.
    var rows = SIMD8<UInt64>.zero
    for i in occupancy.shapes.indices where occupancy.shapes[i].zombiePlot != nil {
      let tile = WorldSpace.Tile(occupancy.positions[i], pitch: occupancy.pitch)
      rows[tile.y & 7] |= UInt64(1) << (tile.x & 63) }
    let zombies = rows != .zero
    guard zombies || !impulses.isEmpty else { return }
    let reach = Kind.civilian.trait.radius + Kind.zombie.trait.radius
    var kept = 0
    for i in table.street.indices {
      let id = table.street[i].id
      if CityIdentity.worker.contains(id), table.street[i].kind == .civilian, table.street[i].surface == .ground,
         table.street[i].vitality > 0, table.street[i].owner == .citizen(id) {
        // Street bodies can have a multi-tick walk stride. Contact is against the
        // interpolated position, not the scheduled endpoint of that stride.
        let last = table.street[i].lastStep
        let point = last > 0 ? table.street[i].position((Double(step - last) / Double(table.street[i].stride)).clamped(to: 0...1)) : table.street[i].p
        var plot: UInt16?
        if zombies {
          _ = occupancy.visit(CGPoint(city: point), CGFloat(reach), occupancy.positions.count, rows: { rows[$0] }) { j in
            let shape = occupancy.shapes[j], q = occupancy.positions[j]
            guard let ord = shape.zombiePlot, abs(point.z - shape.z) < 0.9,
                  simd_length_squared(SIMD2(Float(q.x) - point.x, Float(q.y) - point.y)) < reach * reach,
                  sweep(point, pos(q, shape.z), f, inset: 0) == nil else { return false }
            plot = ord; return true } }
        if plot != nil || impulses.contains(where: { impulse in
          guard let (dv, damage) = impulse.effect(at: point, id: id, kind: .civilian) else { return false }
          return dv != .zero || damage != 0
        }) {
          var b = table.street[i]; b.p = point
          let ord = plot ?? f.index(CGPoint(city: point)).map { UInt16(f.exactPlot(CGPoint(city: point), $0)) } ?? 0
          (b.kind, b.ctl, b.plot, b.prev, b.floor) = (.runner, .combat, ord, point, point.z)
          table.active.append(b); occupancy.insert(b); streetTransfers.append(b.id)
          continue } }
      if kept != i { table.street[kept] = table.street[i] }
      kept += 1
    }
    if kept < table.street.count { table.street.removeLast(table.street.count - kept) } }
  mutating func step(_ f: inout WorldField, step: Int, crews: [Crew] = []) { let now = Double(step) * WorldClock.dt
    // Only active zombies can initiate contact. Append transfers at their interpolated
    // feet before indexing the surviving street roster, never their obsolete endpoints.
    indexActive(crews)
    streetContact(f, step: step)
    for b in table.street { occupancy.insert(b) }
    events.removeAll { step - $0.step >= 8 }
    sites.removeAll(keepingCapacity: true)
    for impulse in impulses where impulse.damage >= 2 && !impulse.cone && !impulse.ward { sites.append(CGPoint(city: impulse.o)) }
    if retirements.values.contains(where: { step - $0.step >= 8 }) { retirements = retirements.filter { step - $0.value.step < 8 } }
    var expired = false, carrying = false
    for i in bodies.indices { var b = bodies[i]
      b.beginStride(pace: b.kind == .runner ? .run : .walk)
      if b.hp > 0 { b.lifeAge += WorldClock.dt }
      defer { if !b.winching, b.surface == .air, fly(&b, f, now) { emit(.splash, b.p, b.p, step, b.id) }
        if b.hp <= 0 && bodies[i].hp > 0 { table.fatalities += 1 }
        if b.prone && !bodies[i].prone {
          // Street casualties have no host. Dispatch the nearest mainland
          // district to the actual body location; leave the body on the road.
          if b.plot == 0 {
            let p = CGPoint(city: b.p)
            var best = CGFloat.infinity
            for j in 1..<f.plotRects.count where !f.islandOrd[j] {
              let d = f.plotRects[j].cityDistance(to: p)
              if d < best { best = d; b.plot = UInt16(j) } }
          }
          (b.slot, b.target, b.load, b.aim, b.route) = (-1, -1, 0, nil, [])
          retirements[b.id] = .init(kind: .settle, from: b.p, to: b.p, step: step, body: b.id)
        }
        if b.surface == .ground, bodies[i].surface == .ground, loose(b, f), let j = f.index(CGPoint(city: b.p)) {
          let n = f.exactPlot(CGPoint(city: b.p), j)
          if n != 0, !f.islandOrd[n], f.plotRects[n].contains(CGPoint(city: b.prev)) { b.plot = UInt16(n); pendingSpills.append(b.plot) } }
        if b.surface == .ground, b.p != b.prev, let j = f.index(CGPoint(city: b.p)), f.snow[j] > 0 {
          f.compactSnow(j, factor: 0.94, step: step) }
        bodies[i] = b }
      if b.winching { continue }
      // Carry the support before resolving the walk. A descending island
      // isn't a step off a cliff; only leaving its actual footprint is.
      let ord = Int(b.plot)
      if f.islandOrd[ord], b.surface != .air, b.surface != .water, b.load != 2 {
        let p = CGPoint(city: b.p)
        if f.island(at: p) == ord {
          let floor = Float(f.deckSurface(ord, p))
          if (b.surface == .roof || b.surface == .mantle || b.prone), boxes.indices.contains(Int(b.box)) {
            b.floor = Float(boxes[Int(b.box)].maxZ)
            b.p.z = b.floor
          } else {
            if b.surface == .wall { b.p.z += floor - b.floor }
            else { b.p.z = floor }
            b.floor = floor
          }
        }
      }
      if b.surface == .water {
        b.p.z -= 0.65
        if now - b.since >= 1 { retire(b, .decay, at: b.p, step: step); expired = true }
        continue
      }
      let wasProne = b.prone
      if b.surface == .ground || wasProne {
        let pressure = tireTrauma(b)
        if pressure > 0 {
          b.trauma += pressure
          b.flat = UInt8(clamping: Int(b.flat) + Int(36 * pressure))
          b.smear = UInt8(clamping: Int(b.smear) + Int(24 * pressure))
          if let cell = f.index(CGPoint(city: b.p)) {
            f.depositBlood(cell, pressure, ink: b.bloodInk)
            f.gore[cell] = LogByte.encode(LogByte.decode(f.gore[cell]) + pressure * 0.4)
          }
        }
      }
      let attached = b.surface == .wall || b.surface == .mantle
      if b.stagger > 0 { b.stagger -= 1 }
      var push = SIMD3<Float>.zero, grip: Float = 0
      for impulse in impulses {
        if let (dv, damage) = impulse.effect(at: b.p, id: b.id, kind: b.kind),
           !impulse.cone || !blocked(impulse.o + SIMD3(0, 0, 0.75), b.p + SIMD3(0, 0, 0.75)) {
          push += dv
          grip = max(grip, impulse.body == b.id && impulse.damage == 0 ? simd_length(dv) : dv[Int(b.face)])
          let dose = Float(damage) / Float(max(1, b.kind.health))
          // A direct hit takes effect at contact; distributed blast and crush loads drain as trauma.
          if impulse.body == b.id && !wasProne { b.vitality -= dose }
          else { b.trauma += dose }
          if dose > 0, let cell = f.index(CGPoint(city: b.p)) {
            f.depositBlood(cell, dose * 0.35, ink: b.bloodInk)
            if bloodDrops.count < 48 {
              let angle = Float(b.id & 15) * (.pi / 8), start = b.p + SIMD3(0, 0, wasProne ? 0.08 : 0.75)
              let velocity = SIMD3(cos(angle) * 1.8, sin(angle) * 1.8, 2.8) + dv * 0.09
              let flight = (velocity.z + sqrt(velocity.z * velocity.z + 56 * (start.z - b.p.z))) / 28
              let aim = cityBallistic(start, velocity, flight)
              if let landing = f.index(CGPoint(city: aim)) {
                let tick = Int32(step)
                bloodDrops.append(.init(o: start, v: velocity, t0: tick, land: tick + Int32(max(1, ceil(flight / Self.dt))),
                                        cell: Int32(landing), mass: UInt8(clamping: Int(dose * 64)), kind: .blood,
                                        src: -1, flight: flight, aim: aim, ink: b.bloodInk))
              }
            }
          }
          b.hit = step; b.stagger = 2 } }
      let drain = b.trauma < 0.0001 ? b.trauma : b.trauma * 0.5
      b.trauma -= drain; b.vitality -= drain
      if wasProne {
        b.vitality -= Self.dt / 200 * Curve.ss(0.05, -0.25, b.vitality)
        if b.slot >= 0 { (b.slot, b.target, b.load, b.aim, b.route) = (-1, -1, 0, nil, [])
          retirements[b.id] = .init(kind: .settle, from: b.p, to: b.p, step: step, body: b.id) }
        if b.vitality < Body.recycleVitality {
          if let i = f.index(CGPoint(city: b.p)) {
            f.gore[i] = LogByte.encode(LogByte.decode(f.gore[i]) + 0.6); f.depositBlood(i, 0.6, ink: b.bloodInk)
          }
          retire(b, .decay, at: b.p, step: step); expired = true
        } else if b.target >= 0 { carrying = true }
        continue
      }
      if b.surface == .air { if push != .zero || b.relaunch {
        // Sustained spray against a wall cannot restart the bounce and suspend gravity every tick.
        if b.relaunch, push != .zero, let h = sweep(b.p, b.p + (b.v + push) * Self.dt, f, inset: CGFloat(b.kind.trait.radius)), h.t < 0.08 { push[h.axis] = 0 }
        b.v += push; lift(&b, f, now) } }
      else if let jump = b.jump { b.jump = nil; b.v = jump + push; lift(&b, f, now - WorldClock.dt) }
      else if b.hp == 0 || (attached ? grip > 2 : push.z > 0) {
        b.v += push
        if attached { let axis = Int(b.face); b.v[axis] = max(0, push[axis]) }
        if b.hp == 0 || attached { b.v.z = max(b.v.z, 4.2) }
        lift(&b, f, now - WorldClock.dt) }
      if b.surface == .air { continue }
      if attached || b.surface == .roof { let j = Int(b.box)
        guard boxes.indices.contains(j) else { lift(&b, f, now - WorldClock.dt); continue }
        if attached { let box = boxes[j], z = Float(box.maxZ)
          if b.surface == .wall {
            b.v = .init(0, 0, 1.1); b.p.z = min(z, b.p.z + b.v.z * Self.dt)
            if b.p.z >= z { (b.surface, b.since, b.floor) = (.mantle, now, z) } } else {
            let axis = Int(b.face), top = Float(axis == 0 ? box.maxX : box.maxY), low = Float(axis == 0 ? box.minX : box.minY)
            let end = top - min(0.4, (top - low) * 0.5), next = max(end, b.p[axis] - (top + 0.31 - end) * 0.5)
            var q = b.p; q[axis] = next
            q = slide(&b, to: q, f); b.v = (q - b.p) / Self.dt; b.p = q
            if abs(q[axis] - end) < 0.001 { (b.surface, b.since) = (.roof, now) } }
          continue } }
      if b.kind == .zombie && b.surface == .ground && (b.tactic == .pound || b.hit >= 0 && step - b.hit < 4), climb(&b, step, f) { continue }
      if b.surface == .ground { let dv = occupancy.separation(&b, dt: Self.dt); push += SIMD3(dv.x, dv.y, 0) }
      b.v.x += (b.desired.x - b.v.x) * 0.6 + push.x; b.v.y += (b.desired.y - b.v.y) * 0.6 + push.y; b.v.z = 0
      let speed = simd_length_squared(b.v), vmax = b.kind.vmax * (0.2 + 0.8 * Curve.ss(0, 0.65, b.vitality))
      if speed > vmax * vmax { b.v *= vmax / sqrt(speed) }
      var q = b.p + b.v * Self.dt
      if b.surface == .roof { let r = boxes[Int(b.box)]
        q.x = min(Float(r.maxX) - 0.05, max(Float(r.minX) + 0.05, q.x))
        q.y = min(Float(r.maxY) - 0.05, max(Float(r.minY) + 0.05, q.y)) }
      if b.surface == .ground {
        q = clearVehicleHulls(q, radius: b.kind.trait.radius)
        let delta = Self.limit(SIMD2(q.x - b.p.x, q.y - b.p.y), vmax * Self.dt)
        q = b.p + SIMD3(delta.x, delta.y, 0) }
      // A parked truck can project a foot past the cordon. Constrain the
      // resolved step; the final hull check still rejects an occupied landing.
      if held(b, to: q, f, step: step), let r = perimeter(b, f), support(q, f).surface != .air {
        q.x = q.x.clamped(to: Float(r.minX + 0.01)...Float(r.maxX - 0.01))
        q.y = q.y.clamped(to: Float(r.minY + 0.01)...Float(r.maxY - 0.01)) }
      if q != b.p { q = slide(&b, to: q, f, street: b.followsStreet) }
      var s = support(q, f)
      if s.surface == .air || s.z < b.p.z - b.kind.trait.stepH {
        if !b.kind.crew {
          if let bend = b.bend, let foot = dry(bend, f), abs(foot.z - b.p.z) < 0.02 { b.p = foot; b.bend = nil }
          else { b.v = (q - b.p) / Self.dt; lift(&b, f, now - WorldClock.dt) }
          continue }
        b.bend = nil
        for axis in (0...1).reversed() { var edge = q; edge[axis] = b.p[axis]
          guard let foot = dry(edge, f), foot.z >= b.p.z - b.kind.trait.stepH, sweep(b.p, edge, f, inset: CGFloat(b.kind.trait.radius), street: b.followsStreet) == nil else { continue }
          q = foot; s = (foot.z, .ground, -1); b.v[axis] = 0; break }
        if s.surface != .ground || s.z < b.p.z - b.kind.trait.stepH { b.v = .zero; continue } }
      if s.surface != .wall {
        if b.surface != s.surface { b.since = now }
        q.z = s.z
        if q.z != b.p.z, simd_distance_squared(q, b.p) > (vmax * Self.dt + 0.02) * (vmax * Self.dt + 0.02) {
          let d = q - b.p, xy = simd_length_squared(SIMD2(d.x, d.y)), maxXY = (vmax * Self.dt + 0.01) * (vmax * Self.dt + 0.01) - d.z * d.z
          guard maxXY > 0, xy > 0 else { b.bend = nil; continue }
          q = b.p + SIMD3(d.x * sqrt(maxXY / xy), d.y * sqrt(maxXY / xy), d.z)
          let at = support(q, f)
          guard at.z == s.z, at.box == s.box, b.bend == nil else { b.bend = nil; continue } }
        if b.surface == .ground, occupancy.visitHulls(near: q, radius: b.kind.trait.radius, { hull, _ in
          hull.push(q, radius: b.kind.trait.radius - 0.002) != q }) {
          b.bend = nil; b.v = .zero; continue }
        (b.p, b.surface, b.floor, b.box) = (q, s.surface, s.z, s.box)
      } else { b.bend = nil } }
    // Carry constraints run after integration, so roster order cannot put a bag
    // one tick behind its carrier. Leave prev at the last actual contact point.
    if carrying {
      for i in bodies.indices where bodies[i].prone && bodies[i].target >= 0 {
        let target = bodies[i].target, id = bodies[i].id
        if let carrier = bodies.first(where: { $0.id == target && $0.target == id && $0.vitality > 0 && $0.surface != .water }) {
          if bodies[i].load == 2 { bodies[i].p = carrier.p + Self.chest; bodies[i].floor = carrier.p.z }
        } else {
          bodies[i].target = -1; bodies[i].load = 0; bodies[i].p.z = bodies[i].floor; bodies[i].prev = bodies[i].p
        }
      }
    }
    if expired { table.active.removeAll { if let e = retirements[$0.id] { return e.kind != .settle }; return false } }
    impulses.removeAll(keepingCapacity: true) } }
struct WorldField: Sendable {
  static let maxCells = 160
  static let road: UInt8 = 1, walkable: UInt8 = 2, riverWater: UInt8 = 4, building: UInt8 = 8, lowGround: UInt8 = 16, depotApron: UInt8 = 32
  struct PowerCircuit: Sendable { let plotID: String, station: BuildingID, stationCells, cells: [Int] }
  struct Hardware: Sendable {
    var x: Float16 = 1, trauma: Float16 = 0, wreck: Float16 = 0
    var drive: Float = 0, carry: Float = 0
    mutating func step(_ kind: Structure.Kind, fire: Float, techs: Int, dt: Double) {
      let row = Structure.rows[Int(kind.rawValue)]
      // Batch sub-ulp stress before passing it to the shared half-precision structure law.
      carry += Float(dt)
      guard carry >= 1 || fire > 0 else { return }
      Structure.step(&x, &trauma, &wreck, m: row.m, fire: fire + drive, repair: 0.02 * Float(techs),
                     clear: row.wf, kappa: row.kappa, dt: carry)
      carry = 0
    }
  }
  struct Conduit: Sendable {
    let a, b: Int, fabric: Bool, conductance: Double
    var speed = 9.0, target = 9.0, phase = 0.0, hops = 1, sag = 0.0
    var integrity = Hardware(), trench: [CGPoint]?
    var id: UInt64 { UInt64(a) << 32 | UInt64(b) }
    mutating func advance(dt: Double) {
      speed += (target - speed) * Curve.lag(dt, 1.5 * Double(hops))
      phase += dt * speed * Double(Structure.spanSpeed(Float(integrity.x)))
    }
    static func links(scape: CityScape, sites: [String: SiteState.Observation], telemetry: GPUTelemetrySnapshot) -> [Self] {
      var edges = [Self](), seen = Set<UInt64>()
      let plots = scape.plots, indices = Dictionary(uniqueKeysWithValues: plots.enumerated().map { ($1.id, $0) })
      func join(_ lhs: String, _ rhs: String, fabric: Bool) {
        guard let i = indices[lhs], let j = indices[rhs], i != j, let l = sites[lhs], let r = sites[rhs] else { return }
        let strength = min((fabric ? l.deep.fabric : l.deep.nv) ?? 0, (fabric ? r.deep.fabric : r.deep.nv) ?? 0)
        guard strength > 0 || min(l.axes[.sync].age, r.axes[.sync].age) > 0 else { return }
        let edge = Self(a: min(i, j), b: max(i, j), fabric: fabric, conductance: strength)
        if seen.insert(edge.id).inserted { edges.append(edge) }
      }
      for name in telemetry.nodes.keys.sorted() {
        guard let peers = telemetry.nodes[name]?.peers, let ids = scape.allocations.plotIDsByHost[name] else { continue }
        for peer in peers where ids.indices.contains(peer.a) && ids.indices.contains(peer.b) { join(ids[peer.a], ids[peer.b], fabric: false) }
      }
      for job in scape.allocations.jobs where job.state == "RUNNING" {
        let anchors = scape.allocations.anchors(for: job.id).sorted()
        for (a, b) in zip(anchors, anchors.dropFirst()) { join(a, b, fabric: true) }
      }
      guard !edges.isEmpty else { return [] }
      var neighbors = [[Int]](repeating: [], count: plots.count)
      for e in edges { neighbors[e.a].append(e.b); neighbors[e.b].append(e.a) }
      var seenPlots = Set<Int>(), speeds = [Int: Double](), sag = [Int: Double](), hops = [Int: Int]()
      for start in neighbors.indices where !neighbors[start].isEmpty && !seenPlots.contains(start) {
        var group = [start], head = 0, slowest = start, speed = 9.0, fault = 0.0
        seenPlots.insert(start)
        while head < group.count {
          let i = group[head]; head += 1
          if let site = sites[plots[i].id] {
            let f = Curve.ss(0.5, 2, site.depth(.fault)), t = Curve.ss(0.5, 2, site.depth(.throttle))
            let v = 9 * (1 - 0.8 * t) * (1 - f)
            if v < speed { speed = v; slowest = i }
            fault = max(fault, f)
          }
          for j in neighbors[i] where seenPlots.insert(j).inserted { group.append(j) }
        }
        group = [slowest]; hops[slowest] = 0; head = 0
        while head < group.count {
          let i = group[head]; head += 1
          speeds[i] = speed; sag[i] = 0.35 * fault
          for j in neighbors[i] where hops[j] == nil { hops[j] = (hops[i] ?? 0) + 1; group.append(j) }
        }
      }
      for i in edges.indices {
        let a = edges[i].a, b = edges[i].b
        edges[i].target = speeds[a] ?? 9; edges[i].sag = sag[a] ?? 0
        edges[i].hops = max(1, hops[a] ?? 0, hops[b] ?? 0)
      }
      return edges
    }
  }
  var conduits = [Conduit](), hardware = [Int: Hardware](), circuitGain = [String: Double]()
  var hospitalSites = [CityHospitalSite](), repairStaff = [String: Int]()
  // Geometry shared by landing, swept movement and local detours. Keep it
  // separate from combat walls and from replaceable district extensions.
  private(set) var streetSolids = WorldSpace.Statics()
  var districtSolids = WorldSpace.Statics(), districts = [CityDistrictClusters.Placement]()
  private var districtWords = [UInt64]()
  mutating func growDistricts(_ plots: [CityPlot], sites: [String: SiteState.Observation], paths: CitySceneStaticPaths) {
    let graph = paths.pathGraph
    let inputs = plots.compactMap { p -> CityDistrictClusters.Plot? in
      guard !p.isCivic, let site = sites[p.id] else { return nil }
      let door = graph.doorway(forPlot: p.id).map { graph.nodes[$0].point } ?? p.footprint.cityCenter
      return .init(id: p.id, doorway: door, axes: site.axes)
    }
    let words = inputs.map(\.word)
    guard districtWords != words else { return }
    districtWords = words
    districts = CityDistrictClusters.place(inputs, in: paths.groundWorldBounds, occupancy: paths.occupancy, graph: graph)
    districtSolids = .init()
    for site in hospitalSites { districtSolids.register(rect: site.building, tag: .hospital) }
    for district in districts { district.registerSolids(in: &districtSolids) }
    districtSolids.freezeTiles()
  }
  static func exchangeHeat(_ heat: inout [Double], edges: [Conduit], dt: Double) {
    for edge in edges {
      let q = 0.08 * edge.conductance * (heat[edge.a] - heat[edge.b]) * dt
      heat[edge.a] -= q; heat[edge.b] += q
    }
  }
  mutating func configureConduits(_ links: [Conduit], sites: [String: SiteState.Observation]) {
    let previous = Dictionary(uniqueKeysWithValues: conduits.map { ($0.id, $0) })
    conduits = links; circuitGain.removeAll(keepingCapacity: true)
    for (i, id) in plotIDs.enumerated() {
      guard let site = sites[id] else { continue }
      let drive = Curve.ss(0.5, 2, site.depth(.throttle)) + 2 * Curve.ss(0.5, 2, site.depth(.fault))
      if drive > 0 || (hardware[i]?.x ?? 1) < 1 { hardware[i, default: .init()].drive = Float(0.003 * drive) }
      else { hardware.removeValue(forKey: i) }
    }
    for i in conduits.indices {
      var e = conduits[i]
      if let old = previous[e.id] {
        (e.speed, e.phase, e.integrity, e.trench) = (old.speed, old.phase, old.integrity, old.trench)
      }
      e.integrity.drive = max(hardware[e.a]?.drive ?? 0, hardware[e.b]?.drive ?? 0)
      for k in [e.a, e.b] {
        if let j = circuitByPlot[plotIDs[k]] {
          let key = circuits[j].plotID
          circuitGain[key] = min(circuitGain[key] ?? 1, 1 - e.sag)
        }
      }
      conduits[i] = e
    }
  }
  mutating func stepInfrastructure(dt: Double, motion: inout Locomotion) {
    func workers(_ k: Int) -> Int {
      let area = plotRects[k + 1].cityInset(-1)
      return (repairStaff[plotIDs[k]] ?? 0) + motion.bodies.count { $0.kind == .worker && $0.hp > 0 && area.contains(CGPoint(city: $0.p)) }
    }
    for k in hardware.keys {
      let thermal = index(plotRects[k + 1].cityCenter).map { Float(fire[$0]) / 255 } ?? 0
      let count = workers(k)
      hardware[k]?.step(.kiosk, fire: thermal, techs: count, dt: dt)
    }
    for i in conduits.indices {
      var edge = conduits[i]
      edge.advance(dt: dt)
      let count = edge.integrity.x == 1 ? 0 : workers(edge.a) + workers(edge.b)
      edge.integrity.step(.span, fire: 0, techs: count, dt: dt)
      let a = plotRects[edge.a + 1].cityCenter, b = plotRects[edge.b + 1].cityCenter
      if edge.trench == nil, a.cityDistance(b) > 40, let graph = pathGraph,
         let route = graph.conduit(from: a, to: b, request: 0xE000_0000 | UInt32(i), queue: &motion.plans) {
        if case .trench(let path, _) = route { edge.trench = path } else { edge.trench = [] }
      }
      conduits[i] = edge
    }
  }
  static let barrier: UInt8 = 64, walled: UInt8 = 128
  enum DecalLevel: Hashable, Sendable { case scorch(Bool), rubble(Bool), blight(Bool), moss(Bool), infection(Bool), flood(Bool), wet(Bool), gouge(Int), blood(UInt32, Bool) }
  // The last navigation cells are padded to full pitch. They are not extra
  // land: a hull centred there can step off the survey and get trapped.
  let groundBounds: CGRect
  let origin: CGPoint, cell: CGFloat, w, h: Int, plot, block: [UInt16], plotIDs: [String], buildings: [Int: BuildingID]
  let circuits: [PowerCircuit], circuitByPlot: [String: Int], ordinal: [String: UInt16], bounds: [String: CGRect]
  private let roadCells: [Int], roads: [CityRoadNetwork.Segment]
  let perimeters: [String: CGRect], depot: CGRect
  var pathGraph: CityPathGraph?
  let kaijuCorridor: CityWorldDirector.RouteMetrics?
  var routes: CityPathGraph.Depot? { pathGraph?.depotRoutes }
  let plotRects, perimeterRects: [CGRect], islandOrd: [Bool]
  // Physical owner, including the closest street frontage. The electrical
  // circuit can serve many buildings and cannot identify an idle sibling.
  let frontage: [UInt16]
  let landforms: [CivicLandform?]
  var plotZ: [CGFloat], flags: [UInt8], drop: [Float]
  private(set) var clear: [UInt8] = [], clearanceRevision = 0
  func clearance(_ i: Int) -> CGFloat { clear.isEmpty ? (flags[i] & Self.building == 0 && sealed[i] == 0 ? 63.75 : 0) : CGFloat(clear[i]) * 0.25 }
  func walkerDepth(_ p: CGPoint) -> Float {
    guard let i = index(p), flags[i] & Self.riverWater != 0 else { return 0 }
    return 1.2
  }
  mutating func rebuildClearance(boxes: [CityWorldBox], barriers: [CityWorldBox]) {
    let diagonal = Int((cell * sqrt(2) * 4).rounded()), stride = Int((cell * 4).rounded())
    var distances = flags.indices.map { flags[$0] & Self.building != 0 || sealed[$0] > 0 ? UInt8(0) : 255 }
    func seed(_ box: CityWorldBox) {
      guard box.maxZ >= 0.55 else { return }
      for i in cells(in: box.footprint.cityInset(-cell * 2)) {
        let d = UInt8(clamping: Int((4 * box.footprint.cityDistance(to: center(i))).rounded(.down)))
        distances[i] = min(distances[i], d)
      }
    }
    for b in boxes { seed(b) }; for b in barriers { seed(b) }
    for site in districtSolids.footprints { seed(site.districtBox) }
    func relax(_ i: Int, _ j: Int, _ step: Int) { distances[i] = min(distances[i], UInt8(clamping: Int(distances[j]) + step)) }
    for i in distances.indices {
      let x = i % w
      if x > 0 { relax(i, i - 1, stride) }
      if i >= w { relax(i, i - w, stride)
        if x > 0 { relax(i, i - w - 1, diagonal) }
        if x + 1 < w { relax(i, i - w + 1, diagonal) } }
    }
    for i in distances.indices.reversed() {
      let x = i % w
      if x + 1 < w { relax(i, i + 1, stride) }
      if i + w < distances.count { relax(i, i + w, stride)
        if x > 0 { relax(i, i + w - 1, diagonal) }
        if x + 1 < w { relax(i, i + w + 1, diagonal) } }
    }
    if clear != distances { clear = distances; clearanceRevision &+= 1 }
  }
  /// Deck plane gradient `dz/dx, dz/dy` per plot (W41 §7.1); zero on the mainland.
  var plotTilt: [SIMD2<Float>] = []
  let valley: CityBay?, islands: Set<String>, islandCells: [Int]
  /// Planar deck tilt about the plot centre: props, walkers and the court share one shear.
  func deck(_ ord: Int) -> DeckPlane {
    .init(center: plotRects[ord].cityCenter, z: plotZ[ord], slope: plotTilt[ord])
  }
  func island(at p: CGPoint) -> Int? {
    guard valley?.contains(p) == true, let cell = index(p) else { return nil }
    let ord = exactPlot(p, cell)
    return islandOrd[ord] ? ord : nil
  }
  var infectionChanged = false
  private var dirtyRoads = false
  private(set) var barrierRevision = 0, barrierBounds = CGRect.null, barrierBases: [Int: CGFloat] = [:], barrierRefs: [Int: UInt8] = [:]
  private(set) var barrierTowers: [Int: UInt8] = [:], barrierOwner: [Int: UInt16] = [:]
  var barrierCount: Int { barrierBases.count }
  var changedWalls: [Int] = []
  var heat, fuel, fire, water, scorch, rubble, blight, moss, power, waterLevel, sealed: [UInt8]
  /// W39: crater/pock depth (log byte, `Structure.depth`) and cumulative char that only succession recovers.
  var gouge: [UInt8], burnt: [UInt8]
  let structureFootprints: [BuildingID: CGRect]
  var bridgeSag: [Float], bridgeSpeed: [Float]
  private(set) var felledLogs: [Int: CityWorldBox] = [:], closedSpans: Set<Int> = []
  mutating func setLogs(from fixtures: Fixtures) {
    var changed = false
    for i in felledLogs.keys where fixtures.w[i] == 0 { felledLogs[i] = nil; changed = true }
    for raw in fixtures.active { let i = Int(raw), f = fixtures.entries[i]
      if f.kind == .span {
        let closed = Structure.spanSpeed(Float(fixtures.x[i])) < 0.10
        if closed { changed = closedSpans.insert(f.source).inserted || changed }
        else { changed = closedSpans.remove(f.source) != nil || changed }
      }
      guard f.kind == .tree else { continue }
      let n = fixtures.direction(i), a = f.point, length = f.height * 0.82 * CGFloat(Curve.psi(1.2 * Float(fixtures.w[i])))
      let width = 0.22 * min(1, length), b = a.cityShift(.init(dx: CGFloat(n.x), dy: CGFloat(n.y)), length)
      let box = length >= 0.4 ? CGRect.citySpan(a, b).cityInset(-width).cityBox(f.z, f.z + 0.30) : nil
      if felledLogs[i] != box { felledLogs[i] = box; changed = true } }
    dirtyRoads = dirtyRoads || changed }
  func bridgeSurface(_ p: CGPoint) -> Float? {
    let deck = CityBridge.deck
    guard !bridgeSag.isEmpty, deck.contains(p) else { return nil }
    let u = min(Float(bridgeSag.count - 1), Float((p.y - deck.minY) / deck.height) * Float(bridgeSag.count) - 0.5)
    let l = max(0, Int(floor(u))), r = min(bridgeSag.count - 1, l + 1), f = max(0, u - Float(l))
    return Float(CityBridge.shared.surfaceZ(alongY: p.y)) - (bridgeSag[l] + (bridgeSag[r] - bridgeSag[l]) * f) }
  func drivingSpeed(_ p: CGPoint) -> CGFloat {
    let gouge = index(p).map { LogByte.decode(self.gouge[$0]) } ?? 0
    let deck = CityBridge.deck
    let span = !bridgeSpeed.isEmpty && deck.contains(p)
      ? bridgeSpeed[min(bridgeSpeed.count - 1, Int((p.y - deck.minY) * CGFloat(bridgeSpeed.count) / deck.height))] : 1
    return CGFloat(span * (1 - 0.6 * Curve.ss(0.5, 24, gouge))) }
  func gougeDepth(_ i: Int) -> Float { Structure.depth(gouge[i]) }
  func structureWeather(_ id: BuildingID) -> (Float, Float) {
    guard !active.isEmpty, let bounds = structureFootprints[id] else { return (0, 0) }
    var char: Int = 0, flame: Int = 0, n = 0
    for i in cells(in: bounds) where buildings[i] == id { char += Int(burnt[i]); flame += Int(fire[i]); n += 1 }
    guard n > 0 else { return (0, 0) }
    return (Float(char) / (255 * Float(n)), Float(flame) / Float(n)) }
  var roof, snow, spores: [UInt8]
  var snowEpoch: UInt32 = 0
  var plotSnow: [UInt8], meltSteam: [Float]
  var blood, gore, noise: [UInt8]
  var bloodInk: [UInt32]
  mutating func depositBlood(_ i: Int, _ intensity: Float, ink: UInt32) {
    let next = LogByte.add(blood[i], intensity)
    if next > blood[i] { blood[i] = next; bloodInk[i] = ink; activate(i); markDecals() }
  }
  var infection: [UInt8] { didSet { infectionChanged = true } }
  var active: [Int32] = [], activeBits: [UInt64], powerRevision: UInt64 = 0
  private(set) var revision = 0, closures = WorldSpace.Closures.empty
  typealias Decals = [UInt16: [DecalLevel: (Path, CGRect)]]
  private final class DecalFrame: Sendable {
    private let build: @Sendable () -> Decals
    private let cached = OSAllocatedUnfairLock(initialState: Decals?.none)
    init(_ build: @escaping @Sendable () -> Decals) { self.build = build }
    var paths: Decals { cached.withLock { value in
      if let value { return value }
      let paths = build(); value = paths; return paths
    } }
  }
  private var decalFrame: DecalFrame?
  var decals: Decals { decalFrame?.paths ?? [:] }
  private var lastDecals = -Double.infinity, dirtyDecals = false
  private static func pitch(_ r: CGRect) -> CGFloat { max(2, ceil(max(r.width, r.height) / CGFloat(maxCells) * 4) / 4) }
  func matches(_ scape: CityScape, _ paths: CitySceneStaticPaths) -> Bool { let r = paths.groundWorldBounds
    return r == groundBounds &&
      scape.plots.elementsEqual(plotIDs, by: { $0.id == $1 }) && scape.plots.elementsEqual(plotRects.dropFirst(), by: { $0.footprint == $1 }) }
  mutating func stamp(_ ord: UInt16, _ solids: ArraySlice<CityWorldBox>) {
    for i in cells(in: plotRects[Int(ord)]) where plot[i] == ord {
      let p = center(i)
      var height: CGFloat = 0
      // A negative world elevation must not make a docked hall walkable.
      for solid in solids where solid.footprint.contains(p) { height = max(height, solid.maxZ - (islandOrd[Int(ord)] ? solid.minZ : 0)) }
      roof[i] = UInt8(clamping: Int((4 * height).rounded(.up)))
      let occupied = height > 0
      guard occupied != (flags[i] & Self.building != 0) else { continue }
      flags[i] = occupied ? (flags[i] | Self.building) & ~Self.walkable : (flags[i] | Self.walkable) & ~Self.building
      if fire[i] == 0 { fuel[i] = occupied ? 255 : 0 } } }
  init(scape: CityScape, paths: CitySceneStaticPaths) { let r = paths.groundWorldBounds, pitch = Self.pitch(r)
    self.init(w: Int(ceil(r.width / pitch)), h: Int(ceil(r.height / pitch)), origin: r.origin, cell: pitch, layout: (scape, paths)) }
  init(w: Int, h: Int) { self.init(w: w, h: h, origin: .zero, cell: 2, layout: nil) }
  private init(w: Int, h: Int, origin: CGPoint, cell: CGFloat, layout: (CityScape, CitySceneStaticPaths)?) { precondition((1...Self.maxCells).contains(w) && (1...Self.maxCells).contains(h))
    groundBounds = layout?.1.groundWorldBounds ?? CGRect(origin: origin, size: .init(width: CGFloat(w) * cell, height: CGFloat(h) * cell))
    (self.w, self.h, self.origin, self.cell) = (w, h, origin, cell)
    pathGraph = layout?.1.pathGraph
    if let paths = layout?.1 {
      for f in paths.occupancy.footprints {
        switch f.tag {
        case .tree, .lamp, .fixture, .shop, .prop, .parkedCar, .campground:
          streetSolids.register(rect: f.rect, tag: f.tag)
        default: break
        }
      }
      paths.terrain.registerBanks(in: &streetSolids)
      streetSolids.freezeTiles()
    }
    hospitalSites = layout?.1.hospitalSites ?? []
    kaijuCorridor = layout?.1.kaijuHabitat.corridor
    valley = layout?.1.worldLayout.valley
    depot = pathGraph?.depotRoutes.flatMap { $0.depot.isNull ? nil : $0.depot } ?? origin.citySquare(cell)
    let count = w * h, zero = [UInt8](repeating: 0, count: count), plots = layout?.0.plots ?? []
    (heat, fire, water, scorch, rubble, infection, blight, moss, waterLevel, sealed) = (zero, zero, zero, zero, zero, zero, zero, zero, zero, zero)
    (gouge, burnt) = (zero, zero)
    let spanCount = layout == nil ? 0 : max(4, Int(ceil(CityBridge.deck.height / 3)))
    bridgeSag = .init(repeating: 0, count: spanCount); bridgeSpeed = .init(repeating: 1, count: spanCount)
    var footprints: [BuildingID: CGRect] = [:]
    for p in plots {
      if p.isCivic { footprints[.init(plotID: p.id, slot: 0)] = p.footprint }
      else { for (slot, b) in p.buildings.enumerated() {
        footprints[.init(plotID: p.id, slot: slot)] = b.footprint(at: p.footprint.origin) } } }
    structureFootprints = footprints
    (roof, snow, spores, blood, gore, noise) = (zero, zero, zero, zero, zero, zero)
    plotSnow = [UInt8](repeating: 0, count: plots.count + 1)
    meltSteam = [Float](repeating: 0, count: plots.count + 1)
    bloodInk = [UInt32](repeating: 0x7A1420, count: count)
    (power, activeBits) = ([UInt8](repeating: 255, count: count), [UInt64](repeating: 0, count: (count + 63) / 64))
    var flags = [UInt8](repeating: Self.walkable, count: count), plot = [UInt16](repeating: 0, count: count), block = plot, masses: [Int: BuildingID] = [:]
    var drop = [Float](repeating: Float(CanyonTerrain.waterZ), count: count)
    var stations: [BuildingID] = [], circuitBounds: [CGRect] = [], circuitByPlot: [String: Int] = [:], deckCells: [Int] = []
    func center(_ i: Int) -> CGPoint { Self.cellCenter(i, w, cell, origin) }
    func paint(_ r: CGRect, _ visit: (Int, CGPoint) -> Void) {
      let left = max(0, Int(floor((r.minX - origin.x) / cell))), right = min(w, Int(ceil((r.maxX - origin.x) / cell)))
      let top = max(0, Int(floor((r.minY - origin.y) / cell))), bottom = min(h, Int(ceil((r.maxY - origin.y) / cell)))
      for y in top..<max(top, bottom) { for x in left..<max(left, right) { let i = y * w + x; visit(i, center(i)) } } }
    if let (scape, paths) = layout { let valley = paths.worldLayout.valley, bridge = CityBridge.gradeBounds
      for road in scape.roadNetwork.segments where road.visible(above: valley) {
        if road.isGrid { paint(scape.roadNetwork.asphaltRect(for: road)) { i, _ in flags[i] |= Self.road } }
        else { let strip = WorldSpace.Statics.Polygon(points: road.diagonalCorners, tag: .road)
          paint(strip.bounds) { i, p in if strip.intersects(rect: p.citySquare(cell / 2)) { flags[i] |= Self.road } } } }
      for lot in scape.parkingLots { paint(lot.drivewayRect) { i, _ in flags[i] |= Self.road } }
      if let valley { paint(valley.bounds) { i, p in if valley.contains(p) { flags[i] &= ~Self.walkable } } }
      if let river = paths.occupancy.polygons.first(where: { $0.tag == .river }) { paint(river.bounds.cityInset(-cell * 1.5)) { i, p in
        guard !bridge.contains(p), river.isWithin(cell * 1.5, of: p) else { return }
        let z = paths.terrain.elevation(p.x, p.y)
        if z == CityWaterline.surfaceZ, valley?.contains(p) != true { flags[i] = Self.riverWater; drop[i] = Float(CityWaterline.surfaceZ) }
        else if z <= 0.35 { flags[i] |= Self.lowGround } } }
      paint(depot) { i, _ in flags[i] |= Self.depotApron }
      for (slot, site) in plots.enumerated() { let r = site.footprint
        paint(r) { i, p in if r.contains(p) {
          if let form = site.landform, !form.outline.contains(CGPoint(x: p.x - site.x, y: p.y - site.y)) { return }
          plot[i] = UInt16(slot + 1)
          if site.isCivic { deckCells.append(i); flags[i] = Self.walkable } else { flags[i] = (flags[i] | Self.walkable) & ~Self.lowGround } } }
        func mass(_ r: CGRect, _ id: BuildingID?) { paint(r) { i, p in
          guard r.contains(p) else { return }
          flags[i] = (flags[i] | Self.building) & ~(Self.walkable | Self.depotApron)
          if let id { masses[i] = id } } }
        if site.isCivic { let type = site.civicArchetype, id = BuildingID(plotID: site.id, slot: 0)
          for hall in type.halls { mass(hall.footprint.offsetBy(dx: site.x, dy: site.y), id) }
          mass(type.silo.footprint.offsetBy(dx: site.x, dy: site.y), nil)
          if let chimney = type.chimney { mass(chimney.footprint.offsetBy(dx: site.x, dy: site.y), nil) }
          for socket in site.civicLandform.sockets { mass(socket.rect.offsetBy(dx: site.x, dy: site.y), nil) } }
        else { for (slot, spec) in site.buildings.enumerated() { mass(spec.footprint(at: r.origin), .init(plotID: site.id, slot: slot)) } } }
      let byID = Dictionary(uniqueKeysWithValues: plots.map { ($0.id, $0) })
      for host in scape.blocks { guard let id = host.plotIDs.first(where: { byID[$0]?.buildings.isEmpty == false && byID[$0]?.isCivic == false }) else { continue }
        for member in host.plotIDs { circuitByPlot[member] = stations.count }
        let r = host.footprint
        stations.append(.init(plotID: id, slot: 0)); circuitBounds.append(r)
        paint(r.cityInset(-CityScale.Block.curbReach)) { i, p in let old = Int(block[i]) - 1
          if old < 0 || r.cityDistance(to: p) < circuitBounds[old].cityDistance(to: p) { block[i] = UInt16(stations.count) } } }
      for (i, ordinal) in plot.enumerated() where ordinal != 0 { block[i] = circuitByPlot[plots[Int(ordinal) - 1].id].map { UInt16($0 + 1) } ?? 0 } }
    var street = plot
    if let (scape, _) = layout {
      for (slot, site) in plots.enumerated() where !site.isCivic {
        let footprint = site.footprint
        paint(footprint.cityInset(-CityScale.Block.curbReach)) { i, p in
          let previous = Int(street[i]) - 1
          if previous < 0 || (plot[i] == 0 && footprint.cityDistance(to: p) < plots[previous].footprint.cityDistance(to: p)) {
            street[i] = UInt16(slot + 1)
          }
        }
      }
      for lot in scape.parkingLots {
        let point = lot.rect.cityCenter
        guard let slot = plots.indices.lazy.filter({ !plots[$0].isCivic }).min(by: {
          plots[$0].footprint.cityDistance(to: point) < plots[$1].footprint.cityDistance(to: point)
        }) else { continue }
        paint(lot.rect) { i, _ in if plot[i] == 0 { street[i] = UInt16(slot + 1) } }
      }
    }
    frontage = street
    var stationCells = [[Int]](repeating: [], count: stations.count), owned = stationCells
    for (i, ordinal) in block.enumerated() where ordinal != 0 { let j = Int(ordinal) - 1; owned[j].append(i) }
    for (i, id) in masses where id.slot == 0 { if let j = circuitByPlot[id.plotID], stations[j] == id { stationCells[j].append(i) } }
    circuits = stations.indices.map { .init(plotID: stations[$0].plotID, station: stations[$0], stationCells: stationCells[$0].sorted(), cells: owned[$0]) }
    (self.flags, self.plot, self.block, self.buildings, self.circuitByPlot) = (flags, plot, block, masses, circuitByPlot)
    self.drop = drop
    (plotIDs, plotZ) = (plots.map(\.id), [0] + plots.map { $0.isCivic ? CivicArchetype.slabHeight : CityScale.plotSlabHeight })
    plotTilt = Array(repeating: .zero, count: plots.count + 1)
    ordinal = Dictionary(uniqueKeysWithValues: plots.enumerated().map { ($1.id, UInt16($0 + 1)) })
    islands = Set(plots.lazy.filter(\.isCivic).map(\.id)); islandCells = deckCells
    plotRects = [.null] + plots.map(\.footprint); perimeterRects = [.null] + plotRects.dropFirst().map { $0.cityInset(-1) }
    bounds = Dictionary(uniqueKeysWithValues: zip(plotIDs, plotRects.dropFirst()))
    perimeters = Dictionary(uniqueKeysWithValues: zip(plotIDs, perimeterRects.dropFirst()))
    islandOrd = [false] + plots.map(\.isCivic)
    landforms = [nil] + plots.map(\.landform)
    roads = layout.map { scape, paths in scape.roadNetwork.segments.filter { $0.isGrid && $0.visible(above: paths.worldLayout.valley) } } ?? []
    roadCells = flags.indices.filter { flags[$0] & Self.road != 0 }
    fuel = layout == nil ? zero : flags.map { $0 & Self.building != 0 ? 255 : 0 }
    if layout != nil { _ = Self.decalStamps } }
  func roofHeight(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
    let p = CGPoint(x: x, y: y)
    guard let i = index(p), roof[i] != 0 else { return 0 }
    let o = Int(plot[i])
    return CGFloat(roof[i]) * 0.25 + (islandOrd[o] ? deck(o).height(p) : 0) }
  func columnHeat(_ i: Int) -> Float {
    var adjacent: UInt8 = 0
    neighbors(i) { adjacent = max(adjacent, heat[$0]) }
    return max(Float(heat[i]), 0.5 * Float(adjacent)) / 255 }
  func columnTemperature(_ i: Int, air: Float) -> Float {
    air + 16 * columnHeat(i) + 6 * Curve.lg(LogByte.decode(fire[i]) / 8) }
  func snowCover(_ i: Int) -> Float { Curve.psi(LogByte.decode(snow[i]) / 1.5) }
  func surfaceSnow(at point: CGPoint, grade: Grade) -> Double {
    guard let i = index(point) else { return grade.snow }
    return Double(snowCover(i))
  }
  func ice(_ i: Int, air: Float) -> Float {
    Curve.ss(0.5, -2, columnTemperature(i, air: air)) * max(Float(water[i]) / 255, 0.6 * snowCover(i)) }
  func grip(_ i: Int, air: Float) -> Float {
    (1 - 0.40 * ice(i, air: air)) * (1 - 0.25 * snowCover(i)) * (1 - 0.08 * Float(water[i]) / 255) }
  mutating func compactSnow(_ i: Int, factor: Float, step: Int) {
    let old = snow[i]
    guard old > 0 else { return }
    let next = Self.dither(LogByte.encoded(LogByte.decode(old) * factor), column: i % w, row: i / w, epoch: step)
    if old != next { snow[i] = next } }
  static func dither(_ x: Float, column: Int, row: Int, epoch: Int) -> UInt8 {
    let rank = CityBayer.rank(column, row) ^ ((5 &* epoch) & 15)
    return UInt8(clamping: Int(floor(x + (Float(rank) + 0.5) / 16))) }
  private static func cellCenter(_ i: Int, _ w: Int, _ cell: CGFloat, _ origin: CGPoint) -> CGPoint {
    origin.cityShift(.init(dx: CGFloat(i % w) + 0.5, dy: CGFloat(i / w) + 0.5), cell) }
  func center(_ i: Int) -> CGPoint { Self.cellCenter(i, w, cell, origin) }
  func inHoseRange(_ a: CGPoint, _ b: CGPoint) -> Bool { a.cityDistance(b) <= 6 * cell }
  func unpowered(_ id: String) -> Bool { circuitByPlot[id].flatMap { circuits[$0].cells.first }.map { power[$0] == 0 } ?? false }
  func index(_ p: CGPoint) -> Int? { let x = (p.x - origin.x) / cell, y = (p.y - origin.y) / cell
    return x >= 0 && x < CGFloat(w) && y >= 0 && y < CGFloat(h) ? Int(y) * w + Int(x) : nil }
  func deckSurface(_ ord: Int, _ p: CGPoint) -> CGFloat { deck(ord).height(p) + deckRelief(ord, p) }
  func deckRelief(_ ord: Int, _ p: CGPoint) -> CGFloat {
    let r = plotRects[ord]
    return landforms[ord]?.level(CGPoint(x: p.x - r.minX, y: p.y - r.minY)) ?? 0 }
  func exactPlot(_ p: CGPoint, _ i: Int) -> Int { let ord = Int(plot[i])
    func inside(_ k: Int) -> Bool {
      let r = plotRects[k]
      return r.contains(p) && (landforms[k]?.outline.contains(CGPoint(x: p.x - r.minX, y: p.y - r.minY)) ?? true) }
    if ord != 0, inside(ord) { return ord }
    let x = i % w, y = i / w
    var missed = 0
    for row in max(0, y - 1)...min(h - 1, y + 1) { for col in max(0, x - 1)...min(w - 1, x + 1) {
      let n = Int(plot[row * w + col])
      if n != 0, n != ord, n != missed {
        if inside(n) { return n }
        missed = n } } }
    return 0 }
  private static func cardinalMask(_ i: Int, _ x: Int, _ y: Int, _ w: Int, _ h: Int, occupied: (Int) -> Bool) -> Int {
    (x > 0 && occupied(i - 1) ? 1 : 0) | (x + 1 < w && occupied(i + 1) ? 2 : 0)
      | (y > 0 && occupied(i - w) ? 4 : 0) | (y + 1 < h && occupied(i + w) ? 8 : 0) }
  func barrierMask(_ i: Int, proposed: Int = -1) -> Int {
    Self.cardinalMask(i, i % w, i / w, w, h) { sealed[$0] > 0 || proposed == $0 } }
  func barrierStrip(_ mask: Int, axis: Int) -> (lo: Int, hi: Int)? {
    // Dropping the last link only shrinks the existing solid.
    if mask == 0 { return axis == 0 ? (-8, 8) : nil }
    let ends = (mask >> (axis * 2)) & 3, span = CityScale.texels(cell)
    guard ends != 0 else { return nil }
    return (ends & 1 != 0 ? -span / 2 : -8, ends & 2 != 0 ? span - span / 2 + 1 : 8) }
  func barrierTower(_ i: Int) -> Bool { barrierTowers[i, default: 0] > 0 }
  func barrierZ(_ i: Int) -> CGFloat { if let base = barrierBases[i] { return base }
    let ord = Int(barrierOwner[i] ?? 0)
    return plotZ[ord > 0 && perimeterRects[ord].contains(center(i)) ? ord : Int(plot[i])] }
  func barrierTier(_ i: Int, value: UInt8? = nil) -> Int { let hp = value ?? sealed[i]
    return hp == 0 ? 0 : hp < 85 ? 1 : hp < 200 ? 2 : 3 }
  func barrierBox(_ i: Int, lo: Int, hi: Int, axis: Int, value: UInt8? = nil) -> CityWorldBox {
    let p = center(i), a = CityScale.world(lo), b = CityScale.world(hi), half = CityScale.world(hi - lo == 16 ? 8 : 10)
    let z = barrierZ(i), top = z + CityScale.world([0, 11, 23, 34][barrierTier(i, value: value)])
    return axis == 0 ? .init(minX: p.x + a, maxX: p.x + b, minY: p.y - half, maxY: p.y + half, minZ: z, maxZ: top)
      : .init(minX: p.x - half, maxX: p.x + half, minY: p.y + a, maxY: p.y + b, minZ: z, maxZ: top) }
  func barrierPoleBox(_ i: Int) -> CityWorldBox { let p = center(i), z = barrierZ(i)
    return .around(x: p.x, y: p.y, radius: CityScale.world(5), z0: z, z1: z + CityVoxelFrame.floodlightHeight) }
  fileprivate func barrierSolids(_ i: Int, proposed: Int = -1, value: UInt8? = nil, _ visit: (CityWorldBox) -> Void) {
    let mask = barrierMask(i, proposed: proposed)
    for axis in 0..<2 { if let (lo, hi) = barrierStrip(mask, axis: axis) { visit(barrierBox(i, lo: lo, hi: hi, axis: axis, value: i == proposed ? value : nil)) } }
    if barrierTower(i) { visit(barrierPoleBox(i)) } }
  func neighbors(_ i: Int, _ body: (Int) -> Void) { Self.visitNeighbors(i, width: w, count: w * h, body) }
  // Also permits testing incoming edges to a clear target. The start can
  // itself be squeezed by a new obstacle, so only check diagonal corners here.
  @discardableResult
  func walkerNeighbors(of i: Int, radius r: CGFloat, where matches: (Int) -> Bool) -> Bool {
    let x = i % w, y = i / w
    for dy in -1...1 where (0..<h).contains(y + dy) {
      for dx in -1...1 where (dx != 0 || dy != 0) && (0..<w).contains(x + dx) {
        if dx != 0 && dy != 0 && min(clearance(i + dx), clearance(i + dy * w)) < r { continue }
        if matches(i + dy * w + dx) { return true }
      }
    }
    return false
  }
  @inline(__always) static func visitNeighbors(_ i: Int, width w: Int, count: Int, _ body: (Int) -> Void) { let x = i % w
    if x > 0 { body(i - 1) }; if x + 1 < w { body(i + 1) }; if i >= w { body(i - w) }; if i + w < count { body(i + w) } }
  fileprivate func cellRanges(in r: CGRect) -> (ClosedRange<Int>, ClosedRange<Int>) {
    let x = CityCellAxis(origin.x, count: w, pitch: cell), y = CityCellAxis(origin.y, count: h, pitch: cell)
    return (x.cell(r.minX)...x.cell(r.maxX), y.cell(r.minY)...y.cell(r.maxY)) }
  func cells(in r: CGRect) -> [Int] {
    let (columns, rows) = cellRanges(in: r)
    var result: [Int] = []; result.reserveCapacity(rows.count * columns.count)
    for row in rows { for col in columns { result.append(row * w + col) } }; return result }
  func cordon(_ id: String, stop: CGPoint, heading: CGVector) -> ([Int], [Int]) { guard let r = perimeters[id] else { return ([], []) }
    let inner = r.cityInset(cell), middle = r.cityCenter
    var walls = cells(in: r).filter { let p = center($0); return r.contains(p) && !inner.contains(p) }.sorted { a, b in
      let p = center(a), q = center(b)
      return atan2(p.y - middle.y, p.x - middle.x) < atan2(q.y - middle.y, q.x - middle.x) }
    let towers = r.cityCorners.compactMap { p in walls.min { center($0).cityDistance(p) < center($1).cityDistance(p) } }
    let alongX = abs(heading.dx) >= abs(heading.dy), bumper = stop.cityShift(heading, CityScale.Vehicle.serviceTruck.length / 2 + 0.8)
    if let road = roads.first(where: { $0.isHorizontal == alongX && $0.strip(half: $0.half).contains(stop) }) {
      let edge = road.cross(road.a), side: CGFloat = road.cross(middle) < edge ? -1 : 1
      let outward = alongX ? CGVector(dx: 0, dy: -side) : CGVector(dx: -side, dy: 0)
      var checkpoint: (root: Int, first: Int, end: Int, rank: CGFloat)?
      for (k, i) in walls.enumerated() { let p = center(i), q = p.cityShift(outward, cell)
        guard !r.contains(q), let first = index(q), plot[first] == 0, flags[first] & Self.walkable != 0 else { continue }
        for reach in 1...2 { let tip = p.cityShift(outward, CGFloat(reach) * cell), offset = side * (road.cross(tip) - edge)
          guard offset > 0.26, road.range.contains(road.station(tip)), let end = index(tip), plot[end] == 0,
                flags[end] & (Self.road | Self.walkable) == (Self.road | Self.walkable) else { continue }
          let rank = tip.cityDistance(bumper) + 2 * max(0, offset - road.half)
          if rank < (checkpoint?.rank ?? .infinity) { checkpoint = (k, first, end, rank) }
          break } }
      if let c = checkpoint { walls.insert(c.first, at: c.root + 1)
        if c.end != c.first { walls.insert(c.end, at: c.root + 2) } } }
    return (walls, towers) }
  mutating func claim(_ walls: [Int], towers: [Int], ordinal: UInt16, adding: Bool) {
    func adjust(_ counts: inout [Int: UInt8], _ i: Int) { let n = counts[i, default: 0]
      counts[i] = adding ? n + 1 : n == 1 ? nil : n - 1 }
    for i in towers { adjust(&barrierTowers, i); if sealed[i] > 0 { changedWalls.append(i) } }
    for i in walls { adjust(&barrierRefs, i)
      if adding && barrierRefs[i] == 1 { barrierOwner[i] = ordinal }
      if barrierRefs[i] == nil { barrierOwner[i] = nil; flags[i] &= ~Self.walled; setWall(i, 0) } } }
  mutating func setWall(_ i: Int, _ value: UInt8) { let old = sealed[i]; guard old != value else { return }
    sealed[i] = value; changedWalls.append(i)
    if value >= 200 { flags[i] |= Self.walled }
    guard old == 0 || value == 0 else { return }
    barrierRevision &+= 1
    if flags[i] & Self.road != 0 { dirtyRoads = true }
    if value > 0 { barrierBases[i] = barrierZ(i); flags[i] |= Self.barrier
      barrierBounds = barrierBounds.union(center(i).citySquare(cell / 2)) }
    else { barrierBases[i] = nil; flags[i] &= ~(Self.barrier | Self.walled)
      if barrierCount == 0 { barrierBounds = .null } } }
  // Net damage is signed: a repair and all blows land before saturation or collapse.
  mutating func pound(_ i: Int, damage: Int = 12) -> Bool {
    let next = UInt8(clamping: Int(sealed[i]) - damage), breach = sealed[i] >= 200 && next < 200, marker = flags[i] & Self.walled
    setWall(i, breach ? 0 : next); flags[i] |= marker
    if breach { depositRubble(i, 140) }; return breach }
  private func roadHazard(_ i: Int) -> Float { max(Float(max(fire[i], rubble[i])), 1.6 * LogByte.decode(gouge[i])) }
  func blocksDriving(_ i: Int) -> Bool { flags[i] & Self.barrier != 0 || roadHazard(i) >= 128 }
  mutating func setGouge(_ i: Int, _ b: UInt8) {
    let prior = gouge[i], blocked = blocksDriving(i)
    guard prior != b else { return }
    gouge[i] = b
    if WorldField.gougeLevel(prior) != WorldField.gougeLevel(b) { markDecals() }
    if flags[i] & Self.road != 0, blocked != blocksDriving(i) { dirtyRoads = true } }
  static func gougeLevel(_ b: UInt8) -> Int {
    switch b { case 0..<13: 0; case 13..<37: 1; case 37..<74: 2; case 74..<123: 3; case 123..<173: 4; default: 5 } }
  mutating func setFire(_ i: Int, _ level: UInt8) { guard fire[i] != level else { return }
    if flags[i] & Self.road != 0, rubble[i] < 128, (fire[i] >= 128) != (level >= 128) { dirtyRoads = true }
    fire[i] = level }
  func isActive(_ i: Int) -> Bool { activeBits[i >> 6] & (1 << (i & 63)) != 0 }
  mutating func activate(_ i: Int) { if !isActive(i) { activeBits[i >> 6] |= 1 << (i & 63); active.append(Int32(i)) } }
  static func decalLevel(_ value: UInt8) -> Int { value < 32 ? 0 : value < 128 ? 1 : 2 }
  mutating func markDecals() { dirtyDecals = true }
  mutating func depositRubble(_ i: Int, _ level: UInt8) { if level == 0 || level > rubble[i] { setRubble(i, level) } }
  mutating func clearRubble(_ i: Int, by amount: UInt8) { setRubble(i, rubble[i] - min(rubble[i], amount)) }
  private mutating func setRubble(_ i: Int, _ level: UInt8) { let old = rubble[i]
    guard old != level else { return }
    if (old >= 128) != (level >= 128), flags[i] & Self.road != 0 { dirtyRoads = true }
    if Self.decalLevel(old) != Self.decalLevel(level) { markDecals() }
    rubble[i] = level }
  // Join occupied sides; only exposed edges lose ink to the jittered Bayer ramp.
  // Append projected rect runs directly: CGPath.addPath repeatedly copies the
  // accumulated destination when a storm wets thousands of adjoining cells.
  private static let decalStamps: [[CGRect]] = (0..<128).map { style in
    let sides = style & 15, phase = style >> 4, n = 12
    if sides == 15 { return [CGRect(x: 0, y: 0, width: 1, height: 1)] }
    var stamp: [CGRect] = []
    var rng = SplitMix64(state: UInt64(phase))
    for y in 0..<n { let dy = min(sides & 4 == 0 ? y : n, sides & 8 == 0 ? n - 1 - y : n)
      var start: Int?
      for x in 0...n { let dx = min(sides & 1 == 0 ? x : n, sides & 2 == 0 ? n - 1 - x : n)
        let ripple = Int(2.3 * sin(Double((dx < dy ? y : x) + phase * 4) * 0.48))
        let coverage = 10 + 5 * (min(dx, dy) - 3 + ripple) - 4 * max(0, 6 - max(dx, dy)) + Int(rng.next() & 7) - 3
        if x < n && coverage > CityBayer.rank(x + phase, y + phase / 2) { if start == nil { start = x } }
        else if let left = start { let pitch = 1 / CGFloat(n)
          stamp.append(CGRect(x: CGFloat(left) * pitch, y: CGFloat(y) * pitch, width: CGFloat(x - left) * pitch, height: pitch))
          start = nil } } }
    return stamp }
  mutating func refresh(at time: Double) {
    if dirtyRoads {
      dirtyRoads = false
      let deck = CityBridge.deck, pitch = deck.height / CGFloat(max(1, bridgeSpeed.count))
      let spans = closedSpans.sorted().map { CGRect(x: deck.minX, y: deck.minY + CGFloat($0) * pitch, width: deck.width, height: pitch) }
      let logs = felledLogs.keys.sorted().compactMap { felledLogs[$0]?.footprint }
      closures = .init(footprints: roadCells.compactMap { i in
        guard blocksDriving(i) else { return nil }
        let p = center(i)
        if roadHazard(i) >= 128 { return p.citySquare(cell / 2) }
        // A curb barricade closes its shoulder, never the arterial centerline.
        let half = roads.reduce(min(0.8, cell / 2)) { half, road in
          let s = road.station(p)
          guard (s - half...s + half).overlaps(road.range) else { return half }
          return min(half, abs(road.cross(p) - road.cross(road.a)) * 0.75) }
        return half > 0 ? p.citySquare(half) : nil } + logs + spans) }
    guard dirtyDecals, time - lastDecals >= 0.5 else { return }
    (dirtyDecals, lastDecals, revision) = (false, time, revision + 1)
    // Share one immutable revision; catch-up ticks that never paint need no CoreGraphics paths.
    decalFrame = DecalFrame { [scorch, rubble, blight, moss, infection, waterLevel, water, gouge, blood, bloodInk, plot, origin, cell, w, h] in
    var paths: [UInt16: [DecalLevel: CGMutablePath]] = [:]
    let channels: [([UInt8], (Bool) -> DecalLevel)] = [(scorch, DecalLevel.scorch), (rubble, DecalLevel.rubble), (blight, DecalLevel.blight),
      (moss, DecalLevel.moss), (infection, DecalLevel.infection), (waterLevel, DecalLevel.flood), (water, DecalLevel.wet)]
    let minimum = SIMD8<UInt8>(32, 32, 32, 32, 32, 32, 1, 13), base = origin.cityProjection, sx = cell * IsoProjection.s, sy = cell * IsoProjection.fy
    let gougeGrid = CityPixelGrid.detail
    for i in plot.indices { let levels = SIMD8(scorch[i], rubble[i], blight[i], moss[i], infection[i], waterLevel[i], water[i], gouge[i]), present = levels .>= minimum
      guard any(present) || blood[i] >= 4 else { continue }
      let x = i % w, y = i / w, owner = plot[i]
      let shift = CGAffineTransform(a: sx, b: sy, c: -sx, d: sy, tx: base.x + CGFloat(x - y) * sx, ty: base.y + CGFloat(x + y) * sy)
      if present[7] {
        let level = Self.gougeLevel(gouge[i]), key = DecalLevel.gouge(level), path = paths[owner]?[key] ?? CGMutablePath()
        if path.isEmpty { paths[owner, default: [:]][key] = path }
        let center = CGPoint(x: shift.tx, y: shift.ty + sy), size = CGFloat(level)
        if level < 3 {
          for j in 0..<(level + 2) {
            let v = CGFloat((i * 13 + j * 7) & 7) - 3.5
            let rx = (4 + size) / 2, ry = (2 + size) / 2
            let p = CGPoint(x: center.x + v * sx * 0.15 + rx, y: center.y + CGFloat(j - 1) * sy * 0.18 + ry)
            gougeGrid.discSpans(at: p, rx: rx, ry: ry) { path.addRect($0) }
          }
        } else {
          let rx = sx * (0.35 + 0.08 * size), ry = sy * (0.35 + 0.08 * size)
          gougeGrid.discSpans(at: center, rx: rx, ry: ry) { path.addRect($0) }
        } }
      for j in channels.indices where present[j] { let (bytes, key) = channels[j], t = minimum[j], level = key(levels[j] >= 128)
        let sides = Self.cardinalMask(i, x, y, w, h) { bytes[$0] >= t }
        let stamp = Self.decalStamps[16 * ((x ^ (3 * y) ^ (5 * j) ^ (x >> 3)) & 7) + sides], path = paths[owner]?[level] ?? CGMutablePath()
        if path.isEmpty { paths[owner, default: [:]][level] = path }
        path.addRects(stamp, transform: shift) }
      if blood[i] >= 4 {
        let level = DecalLevel.blood(bloodInk[i], blood[i] >= 21), path = paths[owner]?[level] ?? CGMutablePath()
        if path.isEmpty { paths[owner, default: [:]][level] = path }
        let sides = Self.cardinalMask(i, x, y, w, h) { blood[$0] >= 4 && bloodInk[i] == bloodInk[$0] }
        let stamp = Self.decalStamps[((x ^ (y * 3)) & 7) * 16 + sides], size: CGFloat = blood[i] >= 21 ? 0.85 : 0.53
        path.addRects(stamp, transform: shift.scaledBy(x: size, y: size))
      } }
    return paths.mapValues { $0.mapValues { let path = Path($0); return (path, path.boundingRect) } } } } }
struct CityFootKey: Hashable, Sendable { let x, y: CGFloat
  init(_ point: CGPoint) { (x, y) = point.cityPair } }
// Cut only at frontage and junction boundaries. Protected mouths preserve through traffic.
struct CityRoadFrontages: Sendable { struct Span: Sendable { let road: Int, segment: CityRoadNetwork.Segment, plots: [String], protected: Bool }
  let spans: [Span], crosswalkSpans, stopSpans: [Int]
  private let lampFrontages: [CityFootKey: (span: Int, site: String?)], podiums: [String: CGRect]
  init(scape: CityScape) { let roads = scape.roadNetwork.segments, arterials = Dictionary(grouping: roads.lazy.filter { $0.isArterial && $0.isGrid }, by: \.isHorizontal)
    var spans: [Span] = [], alongRoad = [Range<Int>](repeating: 0..<0, count: roads.count)
    for (index, road) in roads.enumerated() where road.layer != .country && road.isGrid { let start = spans.count, fixed = road.cross(road.a)
      var cuts: Set<CGFloat> = [road.range.lowerBound, road.range.upperBound], sites: [(ClosedRange<CGFloat>, String)] = [], mouths: [ClosedRange<CGFloat>] = []
      func interval(_ a: CGFloat, _ b: CGFloat, minimum: CGFloat = 0) -> ClosedRange<CGFloat>? { let lo = max(road.range.lowerBound, a), hi = min(road.range.upperBound, b)
        guard hi - lo > minimum else { return nil }
        cuts.insert(lo)
        cuts.insert(hi)
        return lo...hi }
      for plot in scape.plots where plot.isCivic == (road.layer == .civic) { let r = plot.footprint, gap = road.gap(to: r)
        guard gap >= road.half - 0.01, gap <= (plot.isCivic ? 6.05 : 4.05) else { continue }
        let start = road.station(r.origin) - 1.25, end = road.station(r.cityEnd) + 1.25
        if let span = interval(start, end, minimum: 0.001) { sites.append((span, plot.id)) } }
      for arm in road.isArterial ? [] : arterials[!road.isHorizontal, default: []] { let x = arm.cross(arm.a), clearance = arm.verge + 0.28
        if arm.range.contains(fixed), let mouth = interval(x - clearance, x + clearance) { mouths.append(mouth) } }
      for (lo, hi) in cuts.sorted().cityEdges where hi - lo > 0.001 { let mid = (lo + hi) / 2
        let section = road.slice(road.point(along: lo), road.point(along: hi)), plots = sites.compactMap { $0.lowerBound < mid && mid < $0.upperBound ? $1 : nil }
        spans.append(.init(road: index, segment: section, plots: plots, protected: road.isArterial || mouths.contains { $0.contains(mid) })) }
      alongRoad[index] = start..<spans.count }
    let lots = Dictionary(uniqueKeysWithValues: scape.plots.map { ($0.id, $0.footprint) })
    // Cache ownership in road order, including the first span at a shared endpoint.
    func owner(_ p: CGPoint, _ horizontal: Bool) -> Int { roads.indices.cityFirst { i in let road = roads[i]
      guard road.layer == .city, road.isHorizontal == horizontal, abs(road.cross(p) - road.cross(road.a)) < 0.0001 else { return nil }
      return alongRoad[i].first { spans[$0].segment.distance(p) < 0.0001 } } ?? spans.count }
    crosswalkSpans = scape.roadNetwork.crosswalks.map { owner($0.center, $0.crossesHorizontal) }
    stopSpans = scape.trafficControl.approaches.map { owner($0.stopLine.cityShift($0.right, -$0.laneOffset), $0.direction.dx != 0) }
    var lamps: [CityFootKey: (Int, String?)] = [:]
    for point in scape.lamps.lazy.map(CGPoint.init(city:)) { var nearest: (distance: CGFloat, index: Int)?
      for (r, road) in roads.enumerated() where !alongRoad[r].isEmpty { let distance = road.distance(point)
        guard distance <= road.verge + 0.03, distance >= road.half - 0.03, distance < (nearest?.distance ?? .infinity) else { continue }
        let along = road.station(point)
        if let i = alongRoad[r].first(where: { spans[$0].segment.range.contains(along) }) { nearest = (distance, i) } }
      guard let i = nearest?.index else { continue }
      func rank(_ id: String) -> (CGFloat, String) { (lots[id]!.cityDistance(to: point), id) }
      lamps[CityFootKey(point)] = (i, spans[i].plots.min { rank($0) < rank($1) }) }
    (self.spans, podiums, lampFrontages) = (spans, lots, lamps) }
  // The worst frontage stains shared paving, but a healthy neighbor keeps a way through.
  func wear(_ sites: [String: Wear]) -> [Wear] { spans.map { span in
    let (best, worst) = span.plots.reduce((Wear.infinity, Wear.zero)) { let w = sites[$1] ?? 0
      return (min($0.0, w), max($0.1, w)) }
    return min(worst, span.protected ? 0.25 : max(best, 0.25 + 0.20 * Curve.ss(0, 0.45, best))) } }
  func lampWear(_ sites: [String: Wear], roads: [Wear]) -> [CityFootKey: Wear] {
    lampFrontages.compactMapValues { let local = min(0.45, $0.site.flatMap { sites[$0] } ?? 0), w = max(roads[$0.span], local)
      return w > 0 ? w : nil } }
  func closures(wear: [Wear]) -> WorldSpace.Closures {
    let radius = CGFloat(Locomotion.Kind.civilian.trait.radius)
    return .init(footprints: zip(spans, wear).compactMap { span, w in
      let walk = span.segment, clearance = walk.sidewalk * 0.5 * CGFloat(w.walkScale)
      return !span.protected && clearance < radius ? walk.strip(half: walk.verge) : nil }) }
  func inactivePropSurfaces(wear: [Wear], reclaimedPlots: Set<String>) -> [CGRect] {
    zip(spans, wear).compactMap { $1 >= 0.25 ? $0.segment.strip(half: $0.segment.verge) : nil } + reclaimedPlots.sorted().compactMap { podiums[$0] } } }
struct CityRoadCondition: @unchecked Sendable { let id = UUID(), paint: [CitySceneStaticPaths.RoadPaintBatch], lamps: [CityFootKey: Wear], asphalt: Path
  let puddles: [CityRoadNetwork.Puddle], puddleInk: [CityWeatherFX.PuddleInk], puddleIndex: CitySceneStaticPaths.ProjectedCullIndex
  var closures: WorldSpace.Closures, inactivePropSurfaces: [CGRect] = [], frontageWear: [Wear] = []
  func permitsProp(_ rect: CGRect, attachedTo road: CGPoint? = nil) -> Bool {
    !inactivePropSurfaces.contains { patch in patch.intersects(rect) || road.map { patch.contains($0) } == true } }
}
struct CityRoad: Sendable { enum Kind: Sendable, Equatable { case boulevard, crossStreet, connector }
  let points: CityLine, halfWidth: CGFloat, kind: Kind
  private static let body = CityScale.Vehicle.serviceTruck.width, lane = CityRoadNetwork.travelLaneWidth
  /// Clear asphalt between a parked body and the kerb, and between it and the through lane.
  private static let curbGap: CGFloat = 0.22, parkingGap: CGFloat = 0.07
  /// The narrowest road with a through lane and a kerb bay on each side.
  static let curbsideHalfWidth = CityRoadNetwork.boulevardPaintHalfWidth + lane + parkingGap + body + curbGap
  /// The bridge carries a through lane, the dispatch queue beside it and a walkway.
  private static let bridgeHalfWidth = CityRoadNetwork.bridgeQueueOffset + body / 2 + CityBridge.walkwayWidth + 0.03
  /// Boulevards run onto the bridge at one width, on whole texels.
  static let boulevardHalfWidth = (max(curbsideHalfWidth, bridgeHalfWidth) * CityScale.groundTexelsPerWorldUnit).rounded(.up) / CityScale.groundTexelsPerWorldUnit
  static let civicSouthHalfWidth = lane + 0.27, crossStreetHalfWidth = lane + 0.47
  static let boulevardVerge = boulevardHalfWidth + CityScale.sidewalkWidth, crossStreetVerge = crossStreetHalfWidth + CityScale.sidewalkWidth
  static func parkingOffset(half: CGFloat, marking: CityRoadNetwork.Marking) -> CGFloat? {
    let offset = half - body / 2 - curbGap, lane = CityRoadNetwork.rightLaneBounds(half: half, marking: marking)
    return offset - body / 2 >= lane.upperBound + parkingGap ? offset : nil
  } }
enum CityLocalStreetRole: Sendable, Equatable { case block, civic
  /// Two opposing trucks pass with a sliver of asphalt either side of each body.
  static let width = 2 * CityScale.Vehicle.serviceTruck.width + 0.092
  var halfWidth: CGFloat { Self.width / 2 } }
struct CityRoadNetwork: Sendable { static func sidewalkWidth(forHalf half: CGFloat) -> CGFloat { half >= 1.5 ? CityScale.sidewalkWidth : 0.6 }
  static let curbWidth: CGFloat = 0.14, crosswalkDepth: CGFloat = 0.9, crosswalkSetback: CGFloat = 0.6, landingOffset: CGFloat = 0.33, crosswalkMinimumHalfWidth: CGFloat = 1.5
  enum Marking: Sendable, Hashable { case boulevard, street }
  enum Layer: Sendable, Hashable, CaseIterable { case city, civic, country }
  struct Segment: Sendable, Equatable { let a, b: CGPoint, half: CGFloat, marking: Marking, layer: Layer, hasSidewalks: Bool
    var isHorizontal: Bool { a.y == b.y && a.x != b.x }
    var isVertical: Bool { a.x == b.x && a.y != b.y }
    func station(_ p: CGPoint) -> CGFloat { isHorizontal ? p.x : p.y }
    func cross(_ p: CGPoint) -> CGFloat { isHorizontal ? p.y : p.x }
    var range: ClosedRange<CGFloat> { station(a)...station(b) }
    var isGrid: Bool { isHorizontal || isVertical }
    func visible(above valley: CityBay?) -> Bool { valley == nil || layer != .civic }
    var sidewalk: CGFloat { CityRoadNetwork.sidewalkWidth(forHalf: half) }
    var verge: CGFloat { half + sidewalk }
    var parkingOffset: CGFloat? { CityRoad.parkingOffset(half: half, marking: marking) }
    func gap(to rect: CGRect) -> CGFloat { max(cross(rect.origin) - cross(a), cross(a) - cross(rect.cityEnd)) }
    func slice(_ p: CGPoint, _ q: CGPoint) -> Segment { .init(a: p, b: q, half: half, marking: marking, layer: layer, hasSidewalks: hasSidewalks) }
    fileprivate func distance(_ p: CGPoint) -> CGFloat { cityPointSegmentDistance(p, a, b) }
    func contains(_ p: CGPoint, tolerance t: CGFloat = 0.000_01) -> Bool { p.x >= a.x - t && p.x <= b.x + t && p.y >= a.y - t && p.y <= b.y + t }
    func point(along: CGFloat, offset: CGFloat = 0) -> CGPoint { isHorizontal ? CGPoint(x: along, y: a.y + offset) : CGPoint(x: a.x + offset, y: along) }
    func strip(half width: CGFloat, start: CGFloat = 0, end: CGFloat = 0) -> CGRect {
      let length = range.upperBound - range.lowerBound + start + end, size = isHorizontal ? CGSize(width: length, height: width * 2) : CGSize(width: width * 2, height: length)
      return .init(origin: point(along: station(a) - start, offset: -width), size: size) }
    var isArterial: Bool { layer == .city && half >= CityRoadNetwork.crosswalkMinimumHalfWidth }
    var diagonalCorners: [CGPoint] { let n = a.cityUnit(to: b).cityNormal
      return [a.cityShift(n, half), b.cityShift(n, half), b.cityShift(n, -half), a.cityShift(n, -half)] } }
  struct Intersection: Sendable, Equatable { let point: CGPoint, horizontalHalf, verticalHalf: CGFloat }
  struct Crosswalk: Sendable, Equatable { let center: CGPoint, crossesHorizontal: Bool, roadHalf: CGFloat
    func across(_ distance: CGFloat) -> CGPoint { crossesHorizontal ? CGPoint(x: center.x, y: center.y + distance) : CGPoint(x: center.x + distance, y: center.y) }
    var landings: (CGPoint, CGPoint) { let reach = roadHalf + CityRoadNetwork.landingOffset
      return (across(-reach), across(reach)) }
    var band: CGRect { stripe(at: 0, width: 2 * roadHalf) }
    func stripe(at offset: CGFloat, width: CGFloat) -> CGRect { let d = CityRoadNetwork.crosswalkDepth
      return across(offset).centered((crossesHorizontal ? d : width) / 2, (crossesHorizontal ? width : d) / 2) } }
  let segments: [Segment], intersections: [Intersection], crosswalks: [Crosswalk]
  static let empty = CityRoadNetwork()
  private init() { (segments, intersections, crosswalks) = ([], [], []) }
  init(avenue: CityLine, arterials: [CityRoad], localStreets: [CityLine], localStreetRoles: [CityLocalStreetRole]) {
    // Keep the exact layout coordinates: snapping only the cross axis disconnects endpoints.
    struct Key: Hashable { let horizontal: Bool, fixed, half: CGFloat, marking: Marking, layer: Layer, sidewalks: Bool
      func point(_ u: CGFloat) -> CGPoint { horizontal ? .init(x: u, y: fixed) : .init(x: fixed, y: u) } }
    var order: [Key] = [], groups: [Key: CityLine] = [:], diagonal: [Segment] = []
    func append(_ line: CityLine, _ half: CGFloat, _ marking: Marking, _ layer: Layer, _ walks: Bool) { for (a, b) in line.cityEdges where a != b { let horizontal = a.1 == b.1
        if horizontal || a.0 == b.0 {
          let key = Key(horizontal: horizontal, fixed: horizontal ? a.1 : a.0, half: half, marking: marking, layer: layer, sidewalks: walks)
          let (u, v) = horizontal ? (a.0, b.0) : (a.1, b.1)
          if groups[key] == nil { order.append(key) }
          groups[key, default: []].append((min(u, v), max(u, v)))
        } else { diagonal.append(.init(a: .init(city: a), b: .init(city: b), half: half, marking: marking, layer: layer, hasSidewalks: walks)) } }
    }
    append(CityBridge.approach, CityBridge.halfWidth, .boulevard, .country, false)
    append(CityBridge.stub, CityBridge.halfWidth, .boulevard, .city, false)
    if let end = avenue.last, end.1 > CityBridge.join.y { let spineEnd = arterials.lazy.filter { $0.kind == .boulevard && $0.points.allSatisfy { $0.0 == CityBridge.centerX } }
        .flatMap(\.points).map(\.1).max() ?? CityBridge.join.y
      if end.1 > spineEnd { append([(CityBridge.centerX, spineEnd), end], CityRoad.civicSouthHalfWidth, .street, .city, false) } }
    for road in arterials { append(road.points, road.halfWidth, road.kind == .boulevard ? .boulevard : .street, .city, true) }
    for (line, role) in zip(localStreets, localStreetRoles) { append(line, role.halfWidth, .street, role == .civic ? .civic : .city, role == .block) }
    var segments: [Segment] = []
    for key in order { groups[key]!.sort { $0.0 < $1.0 }
      let first = segments.count
      for (lo, hi) in groups[key]! { if segments.count > first, let old = segments.last, lo <= old.station(old.b) + 1e-6 {
          if hi > old.station(old.b) { segments[segments.count - 1] = old.slice(old.a, key.point(hi)) }
        } else { segments.append(.init(a: key.point(lo), b: key.point(hi), half: key.half, marking: key.marking, layer: key.layer, hasSidewalks: key.sidewalks)) } }
    }
    segments.append(contentsOf: diagonal)
    var intersections: [Intersection] = [], intersectionIndex: [Int64: Int] = [:], crosswalks: [Crosswalk] = [], crosswalkKeys = Set<Int64>()
    let horizontals = segments.lazy.filter(\.isHorizontal), verticals = segments.filter(\.isVertical)
    for h in horizontals { for v in verticals { let p = CGPoint(x: v.a.x, y: h.a.y), key = Self.pointKey(p)
        guard h.contains(p, tolerance: 1e-6), v.contains(p, tolerance: 1e-6) else { continue }
        if let i = intersectionIndex[key] { let old = intersections[i]
          intersections[i] = .init(point: p, horizontalHalf: max(old.horizontalHalf, h.half), verticalHalf: max(old.verticalHalf, v.half))
        } else { intersectionIndex[key] = intersections.count
          intersections.append(.init(point: p, horizontalHalf: h.half, verticalHalf: v.half)) }
        guard h.layer == .city, v.layer == .city, h.hasSidewalks, v.hasSidewalks else { continue }
        for (road, other) in [(h, v), (v, h)] where road.half >= Self.crosswalkMinimumHalfWidth { let reach = other.half + Self.crosswalkSetback, along = road.station(p)
          for side: CGFloat in [-1, 1] { let station = along + side * reach, arm = road.station(side < 0 ? road.a : road.b), center = road.point(along: station)
            if (arm - station) * side >= Self.crosswalkDepth / 2 + 0.2, crosswalkKeys.insert(Self.pointKey(center)).inserted {
              crosswalks.append(.init(center: center, crossesHorizontal: road.isHorizontal, roadHalf: road.half)) } }
      } } }
    (self.segments, self.intersections, self.crosswalks) = (segments, intersections, crosswalks) }
  fileprivate static func pointKey(_ point: CGPoint) -> Int64 { let qx = Int64((point.x * 100).rounded()), qy = Int64((point.y * 100).rounded())
    return qx &* 1_000_003 &+ qy }
  func asphaltRect(for segment: Segment) -> CGRect { segment.strip(half: segment.half, start: capExtension(of: segment, atStart: true), end: capExtension(of: segment, atStart: false)) }
  struct Puddle: Equatable, Sendable { let center: CGPoint, radius, z: CGFloat
    var projected: CGPoint { IsoProjection.project(center.x, center.y, z) }
    var projectedBounds: CGRect { projected.centered(radius * IsoProjection.s * sqrt(2) + 1, radius * IsoProjection.fy * sqrt(2) + 1) } }
  func puddles(avoiding chasm: CityBay?) -> [Puddle] { var puddles: [Puddle] = []
    for (index, road) in segments.enumerated() where road.layer == .city && road.half >= 0.7 {
      let rect = asphaltRect(for: road), lo = road.station(rect.origin), hi = road.station(rect.cityEnd)
      let radius = min(0.94, road.half * 0.68), lateral = (road.half - radius) * 0.68, start = lo + 1.2 + CGFloat((index * 13) % 17) * 0.31
      for (step, along) in stride(from: start, through: hi - radius - 0.15, by: 6.4).enumerated() {
        let side: CGFloat = (index + step).isMultiple(of: 2) ? 1 : -1, center = road.point(along: along, offset: side * lateral), bounds = center.citySquare(radius)
        guard rect.contains(bounds.cityInset(-0.08)), chasm?.intersects(bounds) != true else { continue }
        puddles.append(.init(center: center, radius: radius, z: 0)) } }
    return puddles }
  static let boulevardPaintHalfWidth: CGFloat = 0.22
  private static let streetPaintHalfWidth: CGFloat = 0.05
  static let travelLaneWidth = CityScale.Vehicle.serviceTruck.width + 0.35, countryTurnaround: CGFloat = 2.0, bridgeThroughOffset = boulevardPaintHalfWidth + CityScale.Vehicle.serviceTruck.width / 2 + 0.05
  static let bridgeQueueOffset = bridgeThroughOffset + CityScale.Vehicle.serviceTruck.width + 0.04, commuteEntry = CGPoint(x: CityBridge.centerX, y: CityBridge.join.y - 8)
  static var commuteLaneEntry: CGPoint { .init(x: commuteEntry.x - bridgeThroughOffset, y: commuteEntry.y) }
  static func rightLaneBounds(half: CGFloat, marking: Marking) -> ClosedRange<CGFloat> {
    let paint = marking == .boulevard ? boulevardPaintHalfWidth : streetPaintHalfWidth, available = max(0, half - 0.02)
    let inner = min(available, half < crosswalkMinimumHalfWidth ? 0.02 : paint)
    return inner...min(available, inner + travelLaneWidth) }
  static func rightLaneOffset(half: CGFloat, marking: Marking) -> CGFloat { let lane = rightLaneBounds(half: half, marking: marking)
    return (lane.lowerBound + lane.upperBound) / 2 }
  func capExtension(of segment: Segment, atStart: Bool) -> CGFloat { let p = atStart ? segment.a : segment.b
    return intersections.reduce(0) { maxReach, hit in guard abs(hit.point.x - p.x) < 1e-6, abs(hit.point.y - p.y) < 1e-6 else { return maxReach }
      return max(maxReach, segment.isHorizontal ? hit.verticalHalf : hit.horizontalHalf) } }
  func markingGaps(on road: Segment) -> [ClosedRange<CGFloat>] { guard road.isGrid else { return [] }
    let pad = Self.crosswalkSetback + Self.crosswalkDepth / 2 + 0.3, fixed = road.cross(road.a), range = road.range
    return intersections.compactMap { hit in let p = hit.point, u = road.station(p), reach = (road.isHorizontal ? hit.verticalHalf : hit.horizontalHalf) + pad
      return abs(road.cross(p) - fixed) < 1e-6 && u >= range.lowerBound - 1e-6 && u <= range.upperBound + 1e-6 ? (u - reach)...(u + reach) : nil } }
}
extension CityPathGraph {
  struct RoadTree: Sendable { let network: CityRoadNetwork
    private let vertices: [CGPoint], sections: [(CityRoadNetwork.Segment, [Int])]
    private typealias Edge = SIMD2<Int>
    private typealias Tree = CityPathGraph.SearchResult
    private let originID: Int, closures: WorldSpace.Closures, links: [[(Int, CGFloat)]], shortest: Tree
    private var aroundEdge: [Edge: Tree] = [:]
    var origin: CGPoint { vertices[originID] }
    init(network: CityRoadNetwork, origin: CGPoint, closures: WorldSpace.Closures = .empty) { let segments = network.segments.filter { $0.layer != .country && $0.isGrid }
      var vertices: [CGPoint] = [], indices: [Int64: Int] = [:]
      func vertex(_ p: CGPoint) -> Int { let key = CityRoadNetwork.pointKey(p), id = vertices.count
        if let known = indices[key] { return known }
        indices[key] = id
        vertices.append(p)
        return id }
      let originID = vertex(origin), junctions = network.intersections.map(\.point) + segments.flatMap { [$0.a, $0.b] } + [origin], sections = segments.map { segment in
        return (segment, Set(junctions.lazy.filter { segment.contains($0) }.map(vertex)).sorted { segment.station(vertices[$0]) < segment.station(vertices[$1]) }) }
      var links = [[(Int, CGFloat)]](repeating: [], count: vertices.count)
      for (_, line) in sections { for (a, b) in line.cityEdges where !closures.blocks(vertices[a], vertices[b]) { let length = Self.distance(vertices[a], vertices[b])
          links[a].append((b, length))
          links[b].append((a, length)) } }
      (self.network, self.vertices, self.sections, self.originID, self.closures, self.links) = (network, vertices, sections, originID, closures, links)
      shortest = Self.tree(links: links, originID: originID, avoiding: nil) }
    private static func tree(links: [[(Int, CGFloat)]], originID: Int, avoiding: Edge?) -> Tree {
      CityPathGraph.search(count: links.count, from: originID, neighbors: { links[$0] }, cost: { i, link in
        avoiding == Edge(min(i, link.0), max(i, link.0)) ? nil : link }) }
    func detour(allowing open: (CGPoint, CGPoint) -> Bool) -> CityPathGraph.SearchResult {
      CityPathGraph.search(count: links.count, from: originID, neighbors: { links[$0] }, cost: { i, link in
        open(vertices[i], vertices[link.0]) ? link : nil }) }
    func path(to point: CGPoint) -> [CGPoint]? { path(to: point, using: shortest, allowing: { _, _ in true }) }
    func path(to point: CGPoint, using tree: CityPathGraph.SearchResult, allowing open: (CGPoint, CGPoint) -> Bool) -> [CGPoint]? {
      var best: (cost: CGFloat, id: Int)?
      for (segment, line) in sections where segment.contains(point) {
        for id in line where tree.distances[id].isFinite && !closures.blocks(vertices[id], point) && open(vertices[id], point) {
          let cost = tree.distances[id] + Self.distance(vertices[id], point)
          if best == nil || cost < best!.cost { best = (cost, id) } } }
      return best.map { buildPath(to: point, via: $0.id, tree: tree) } }
    mutating func path(to point: CGPoint, approachedAlong heading: CGVector) -> [CGPoint]? {
      for (segment, line) in sections where segment.contains(point) { guard segment.isHorizontal ? heading.dx != 0 : heading.dy != 0 else { continue }
        let target = segment.station(point)
        for (a, b) in line.cityEdges where segment.station(vertices[a]) < target && target < segment.station(vertices[b]) {
          let increasing = heading.dx + heading.dy > 0, (near, far) = increasing ? (a, b) : (b, a)
          guard shortest.distances[near].isFinite, !closures.blocks(vertices[near], point) else { return nil }
          if shortest.parents[near] != far { return buildPath(to: point, via: near, tree: shortest) }
          let edge = Edge(min(a, b), max(a, b)), alternate = aroundEdge[edge] ?? Self.tree(links: links, originID: originID, avoiding: edge)
          aroundEdge[edge] = alternate
          return alternate.distances[near].isFinite ? buildPath(to: point, via: near, tree: alternate) : nil } }
      return nil }
    private func buildPath(to point: CGPoint, via id: Int, tree: Tree) -> [CGPoint] { var route = [point]
      for node in tree.ancestors(from: id) where vertices[node] != route.last { route.append(vertices[node]) }
      route.reverse()
      return route }
    func withBridgeApproach(_ path: [CGPoint]) -> [CGPoint] { path.first == CityBridge.join ? [CityRoadNetwork.commuteEntry] + path : path }
    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { abs(a.x - b.x) + abs(a.y - b.y) } }
}
func cityStableByteHash(_ value: String) -> Int { value.utf8.reduce(2_166_136_261) { ($0 ^ Int($1)) &* 16_777_619 } }
func cityPolylineDistance(_ point: CityPair, _ polyline: CityLine) -> CGFloat { let p = CGPoint(city: point)
  return polyline.cityEdges.reduce(CGFloat.greatestFiniteMagnitude) { min($0, cityPointSegmentDistance(p, .init(city: $1.0), .init(city: $1.1))) } }
func cityRoadStations(_ line: CityLine, spacing: CGFloat, first: CGFloat? = nil, endClearance: CGFloat = 0, visit: (CGPoint, CGVector) -> Void) { var next = first ?? spacing
  for (a, b) in line.cityEdges { let dx = b.0 - a.0, dy = b.1 - a.1, length = hypot(dx, dy)
    guard length > 0 else { continue }
    let normal = CGVector(dx: -dy / length, dy: dx / length)
    var travelled: CGFloat = 0
    while travelled + next <= length { (travelled, next) = (travelled + next, spacing)
      if travelled >= endClearance, length - travelled >= endClearance { let t = travelled / length
        visit(.init(x: a.0 + dx * t, y: a.1 + dy * t), normal) } }
    next -= length - travelled } }
@inline(__always) func citySegmentIntersects(_ a: CGPoint, _ b: CGPoint, _ rect: CGRect) -> Bool {
  citySegmentInterval(a, b, rect) != nil }
func citySegmentInterval(_ a: CGPoint, _ b: CGPoint, _ r: CGRect) -> CityPair? { var lo: CGFloat = 0, hi: CGFloat = 1
  @inline(__always) func clip(_ p: CGFloat, _ q: CGFloat, _ near: CGFloat, _ far: CGFloat) -> Bool {
    if p < near {
      if q < near { return false }
      lo = max(lo, (near - p) / (q - p))
    } else if p > far {
      if q > far { return false }
      lo = max(lo, (far - p) / (q - p)) }
    if q < near { hi = min(hi, (near - p) / (q - p)) }
    else if q > far { hi = min(hi, (far - p) / (q - p)) }
    return lo <= hi }
  return clip(a.x, b.x, r.minX, r.maxX) && clip(a.y, b.y, r.minY, r.maxY) ? (lo, hi) : nil }
func citySegmentCrossing(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> CGPoint? {
  let rx = b.x - a.x, ry = b.y - a.y, sx = d.x - c.x, sy = d.y - c.y, denominator = rx * sy - ry * sx
  if abs(denominator) < 0.000_000_1 { return nil }
  let qx = c.x - a.x, qy = c.y - a.y, t = (qx * sy - qy * sx) / denominator, u = (qx * ry - qy * rx) / denominator
  return t >= 0 && t <= 1 && u >= 0 && u <= 1 ? .init(x: a.x + t * rx, y: a.y + t * ry) : nil }
func cityPointSegmentDistance(_ point: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
  let dx = b.x - a.x, dy = b.y - a.y, lengthSquared = dx * dx + dy * dy, t = lengthSquared > 0 ? max(0, min(1, ((point.x - a.x) * dx + (point.y - a.y) * dy) / lengthSquared)) : 0
  return hypot(a.x + dx * t - point.x, a.y + dy * t - point.y) }
extension WorldSpace {
struct Statics: Sendable, Equatable {
  enum Tag: String, Sendable, Hashable, CaseIterable { case road, avenue, river, bridge, parkingLot, parkingDriveway, parkingStall, plot, plotCore
    case building, shop, tree, lamp, intersection, lotCorner, campground, campClearing, woodland, terrain, prop, parkedCar, activity, fixture
    case accretion, hospital, triageLawn
    private static let slots = Dictionary(uniqueKeysWithValues: allCases.enumerated().map { ($0.element, UInt8($0.offset)) })
    fileprivate var slot: UInt8 { Self.slots[self]! }
    var ordinal: Int { Int(slot) } }
  // Resolve tag-specific margins once before scanning the footprint array.
  struct TagTable: Sendable { private static let count = Tag.allCases.count
    private var clearance = [CGFloat?](repeating: nil, count: count)
    private(set) var margin: CGFloat = 0
    init(_ clearances: [Tag: CGFloat]) { for (tag, value) in clearances { clearance[tag.ordinal] = value; margin = max(margin, abs(value)) } }
    init(_ tags: Set<Tag>) { for tag in tags { clearance[tag.ordinal] = 0 } }
    subscript(slot: UInt8) -> CGFloat? { clearance[Int(slot)] } }
  struct Footprint: Sendable, Equatable { let rect: CGRect, tag: Tag, slot: UInt8, mainland: UInt16
    fileprivate var districtBox: CityWorldBox { rect.cityBox(0, tag == .hospital ? 8.4 : 1.5) }
    init(rect: CGRect, tag: Tag, mainland: UInt16 = 0) { (self.rect, self.tag, slot, self.mainland) = (rect, tag, tag.slot, mainland) } }
  struct Polygon: Sendable, Equatable { let points: [CGPoint], tag: Tag, slot: UInt8, bounds: CGRect
    private let bands: [[Int]]
    init(points: [CGPoint], tag: Tag) { (self.points, self.tag, slot) = (points, tag, tag.slot)
      var low = points.first ?? .zero, high = low
      for p in points.dropFirst() { low = .init(x: min(low.x, p.x), y: min(low.y, p.y))
        high = .init(x: max(high.x, p.x), y: max(high.y, p.y)) }
      bounds = .citySpan(low, high)
      let count = max(1, Int(ceil(bounds.height / 2)) + 1), base = bounds.minY
      var bands = [[Int]](repeating: [], count: count)
      for i in points.indices { let a = points[i].y, b = points[(i + 1) % points.count].y
        for index in Self.band(min(a, b), base, count)...Self.band(max(a, b), base, count) { bands[index].append(i) } }
      self.bands = bands }
    static func == (lhs: Polygon, rhs: Polygon) -> Bool { lhs.tag == rhs.tag && lhs.points == rhs.points }
    private static func band(_ y: CGFloat, _ base: CGFloat, _ count: Int) -> Int { Int(floor((y - base) / 2)).clamped(to: 0...(count - 1)) }
    private func band(_ y: CGFloat) -> Int { Self.band(y, bounds.minY, bands.count) }
    private func edges(minY: CGFloat, maxY: CGFloat, _ visit: (CGPoint, CGPoint) -> Bool) -> Bool {
      maxY >= bounds.minY && minY <= bounds.maxY && (band(minY)...band(maxY)).contains { row in
        bands[row].contains { visit(points[$0], points[($0 + 1) % points.count]) } } }
    func contains(_ p: CGPoint) -> Bool { guard bounds.contains(p) else { return false }
      var inside = false
      for i in bands[band(p.y)] { let a = points[i], b = points[(i + 1) % points.count]
        if (a.y > p.y) != (b.y > p.y), p.x < a.x + (p.y - a.y) / (b.y - a.y) * (b.x - a.x) { inside.toggle() } }
      return inside }
    func isWithin(_ d: CGFloat, of p: CGPoint) -> Bool { contains(p) || (d > 0 && bounds.cityInset(-d).contains(p) &&
      edges(minY: p.y - d, maxY: p.y + d) { cityPointSegmentDistance(p, $0, $1) <= d }) }
    func intersects(rect r: CGRect) -> Bool { bounds.intersects(r) && (r.cityCorners.contains(where: contains) || points.first.map(r.contains) == true ||
      edges(minY: r.minY, maxY: r.maxY) { citySegmentIntersects($0, $1, r) }) }
    func intersects(segmentFrom a: CGPoint, to b: CGPoint, clearance gap: CGFloat = 0) -> Bool { let box = CGRect.citySpan(a, b)
      guard bounds.cityInset(-gap).intersects(box) else { return false }
      func near(_ p: CGPoint, _ u: CGPoint, _ v: CGPoint) -> Bool { cityPointSegmentDistance(p, u, v) <= gap }
      return contains(a) || contains(b) || edges(minY: box.minY - gap, maxY: box.maxY + gap) { c, d in
        citySegmentCrossing(a, b, c, d) != nil || (gap > 0 && (near(c, a, b) || near(d, a, b) || near(a, c, d) || near(b, c, d))) } } }
  private(set) var footprints: [Footprint] = [], polygons: [Polygon] = []
  private var tiles: [Tile: [Int]] = [:], mainlandIDs: [String] = [], extent = CGRect.null
  private static let pitch: CGFloat = 4
  // Registration is sparse. Collision layers become read-only when published;
  // flatten just their occupied extent so a swept turn does not hash every tile.
  private struct DenseTiles: Sendable, Equatable {
    let lo: Tile, hi: Tile, width: Int, cells: [[Int]]
    init(_ bounds: CGRect, _ tiles: [Tile: [Int]]) {
      let first = Tile(bounds.origin, pitch: Statics.pitch), last = Tile(bounds.cityEnd, pitch: Statics.pitch)
      let w = last.x - first.x + 1
      var bins = [[Int]](repeating: [], count: w * (last.y - first.y + 1))
      for (tile, entries) in tiles { bins[(tile.y - first.y) * w + tile.x - first.x] = entries }
      (lo, hi, width, cells) = (first, last, w, bins)
    }
    subscript(tile: Tile) -> [Int]? {
      guard tile.x >= lo.x, tile.x <= hi.x, tile.y >= lo.y, tile.y <= hi.y else { return nil }
      return cells[(tile.y - lo.y) * width + tile.x - lo.x]
    }
  }
  private var dense: DenseTiles?
  fileprivate mutating func freezeTiles() {
    guard !tiles.isEmpty else { return }
    dense = DenseTiles(extent, tiles)
    tiles.removeAll()
  }
  private func entries(_ tile: Tile) -> [Int]? {
    if let dense { return dense[tile] }
    return tiles[tile]
  }
  private mutating func index(_ i: Int) {
    if dense != nil {
      dense = nil
      for j in 0..<i { index(j) }
    }
    let rect = footprints[i].rect
    extent = extent.union(rect)
    _ = Tile.contains(in: rect, pitch: Self.pitch) { tiles[$0, default: []].append(i); return false } }
  @discardableResult func visit(_ area: CGRect, _ include: (Footprint) -> Bool) -> Bool {
    guard area.maxX >= extent.minX, area.minX <= extent.maxX, area.maxY >= extent.minY, area.minY <= extent.maxY else { return false }
    let lo = Tile(area.origin, pitch: Self.pitch), hi = Tile(area.cityEnd, pitch: Self.pitch)
    if lo == hi { return entries(lo)?.contains { include(footprints[$0]) } == true }
    for y in lo.y...hi.y { for x in lo.x...hi.x {
      guard let candidates = entries(Tile(x: x, y: y)) else { continue }
      for i in candidates {
        let f = footprints[i]
        if x > lo.x && f.rect.minX < CGFloat(x) * Self.pitch || y > lo.y && f.rect.minY < CGFloat(y) * Self.pitch { continue }
        if include(f) { return true } } } }
    return false }
  mutating func register(polygon: CityLine, tag: Tag) { if polygon.count >= 3 { polygons.append(.init(points: polygon.map(CGPoint.init(city:)), tag: tag)) } }
  mutating func register(rect: CGRect, tag: Tag) { if rect.width > 0, rect.height > 0 { footprints.append(.init(rect: rect, tag: tag)); index(footprints.count - 1) } }
  mutating func register(center: (CGFloat, CGFloat), half: CGFloat, tag: Tag) { register(rect: CGPoint(city: center).citySquare(half), tag: tag) }
  private func isClear(_ table: TagTable, in bounds: CGRect, rect: (CGRect) -> Bool, polygon: (Polygon, CGFloat) -> Bool) -> Bool {
    let area = bounds.cityInset(-table.margin)
    if visit(area, { f in table[f.slot].map { rect(f.rect.cityInset(-$0)) } == true }) { return false }
    return !polygons.contains { p in table[p.slot].map { polygon(p, $0) } == true } }
  // The path graph borrows this same tile index. Do not stamp a second expanded
  // world: yards and the quarter-unit civic buffer are query-time clearances.
  struct Hit: OptionSet, Sendable { let rawValue: Int
    static let solid = Self(rawValue: 1), road = Self(rawValue: 2), river = Self(rawValue: 4), all: Self = [.solid, .road, .river] }
  private static let walk = TagTable(CityPathGraph.blockers)
  private static let walkMargin = max(walk.margin, 0.75 + (walk[Tag.building.slot] ?? 0))
  private static let walkHits: [Hit] = Tag.allCases.map { tag in
    if tag == .river { return .river }
    return tag == .plot || CityPathGraph.hardTags.contains(tag) ? .solid : .road }
  func plot(_ p: CGPoint) -> String? {
    guard let index = entries(Tile(p, pitch: Self.pitch))?.first(where: { i in
      footprints[i].mainland > 0 && footprints[i].rect.contains(p) }) else { return nil }
    return mainlandIDs[Int(footprints[index].mainland) - 1] }
  func blocks(_ a: CGPoint, _ b: CGPoint, by mask: Hit = .all) -> Bool { !hit(a, b, blockedBy: mask).isEmpty }
  func hit(_ a: CGPoint, _ b: CGPoint, blockedBy mask: Hit? = nil) -> Hit {
    let point = a == b, wanted = mask ?? .all
    var result = Hit()
    func record(_ slot: UInt8, when intersects: @autoclosure () -> Bool) -> Bool {
      let hit = Self.walkHits[Int(slot)]
      guard wanted.contains(hit), !result.contains(hit), intersects() else { return false }
      result.formUnion(hit); return mask != nil || hit == .solid }
    func intersects(_ r: CGRect) -> Bool { point ? r.contains(a) : citySegmentIntersects(a, b, r) }
    // A yard extends 0.75 beyond a building and carries its walk margin.
    let area = CGRect.citySpan(a, b).cityInset(-Self.walkMargin)
    _ = visit(area) { f in
      if f.tag == .plot { return f.mainland == 0 && record(f.slot, when: intersects(f.rect.cityInset(-0.25))) }
      guard let gap = Self.walk[f.slot] else { return false }
      return record(f.slot, when: intersects(f.rect.cityInset(-gap)) ||
        (f.tag == .building && intersects(CityPathGraph.buildingYard(f.rect).cityInset(-gap))))
    } || polygons.indices.contains { i in
      let slot = polygons[i].slot
      guard let gap = Self.walk[slot] else { return false }
      return record(slot, when: point ? polygons[i].isWithin(gap, of: a) : polygons[i].intersects(segmentFrom: a, to: b, clearance: gap)) }
    return result }
  func keepingIntactProps(_ condition: CityRoadCondition?) -> Self { guard let condition, !condition.inactivePropSurfaces.isEmpty else { return self }
    var occupancy = self
    occupancy.footprints.removeAll { [.lamp, .prop, .fixture, .tree].contains($0.tag) && !condition.permitsProp($0.rect) }
    if occupancy.footprints.count != footprints.count {
      occupancy.tiles.removeAll(keepingCapacity: true); occupancy.extent = .null
      for i in occupancy.footprints.indices { occupancy.index(i) } }
    return occupancy }
  func isClear(point: CityPair, clearances: [Tag: CGFloat]) -> Bool { isClear(CGPoint(city: point), against: .init(clearances)) }
  func isClear(_ point: CGPoint, against table: TagTable) -> Bool { isClear(table, in: .init(origin: point, size: .zero), rect: { $0.contains(point) }, polygon: { $0.isWithin($1, of: point) }) }
  func isClear(_ rect: CGRect, against table: TagTable) -> Bool { isClear(table, in: rect, rect: rect.intersects, polygon: { $0.intersects(rect: rect.cityInset(-$1)) }) }
  func isClear(rect: CGRect, clearances: [Tag: CGFloat]) -> Bool { isClear(rect, against: .init(clearances)) }
  func isClear(rect: CGRect, blockedBy tags: Set<Tag>) -> Bool { isClear(rect, against: .init(tags)) }
  func touchesWater(_ rect: CGRect, margin: CGFloat) -> Bool { let grown = rect.cityInset(-margin)
    return polygons.contains { $0.tag == .river && $0.intersects(rect: grown) } }
  func isClear(segmentFrom a: CGPoint, to b: CGPoint, clearances: [Tag: CGFloat]) -> Bool {
    isClear(TagTable(clearances), in: .citySpan(a, b), rect: { citySegmentIntersects(a, b, $0) }, polygon: { $0.intersects(segmentFrom: a, to: b, clearance: $1) }) } }
}
extension WorldSpace.Statics { static let propBlockers: [Tag: CGFloat] = [
    .road: 0.2, .avenue: 0.3, .river: 0.25, .bridge: 0.25, .parkingLot: 0.25, .parkingDriveway: 0.25, .building: 0.15, .shop: 0.3, .tree: 0.25, .woodland: 0.25,
    .lamp: 0.3, .intersection: 0.3, .lotCorner: 0.2, .campground: 0.2, .campClearing: 0.2, .terrain: 0.5, .prop: 0.4, .parkedCar: 0.4, .activity: 0.3, .fixture: 0.25,]
  static let parkedCarBlockers: [Tag: CGFloat] = [
    .plot: 0.05, .building: 0.1, .shop: 0.15, .tree: 0.1, .woodland: 0.1, .lamp: 0.1, .intersection: 0.25, .river: 0.15, .bridge: 0.15,
    .campground: 0.2, .campClearing: 0.2, .terrain: 0.25, .prop: 0.15, .parkedCar: 0.15, .activity: 0.15, .fixture: 0.15, .parkingDriveway: 0.1,]
  init(scape: CityScape) { self.init()
    for road in scape.roadNetwork.segments { let tag: Tag = road.half > 1 ? .avenue : .road
      if road.isGrid { register(rect: scape.roadNetwork.asphaltRect(for: road), tag: tag) } else { polygons.append(.init(points: road.diagonalCorners, tag: tag)) } }
    polygons.append(scape.worldLayout.river)
    for rect in scape.worldLayout.valley?.rects ?? [] { register(rect: rect, tag: .terrain) }
    for lot in scape.parkingLots { register(rect: lot.rect, tag: .parkingLot)
      register(rect: lot.drivewayRect, tag: .parkingDriveway)
      for stall in lot.stalls { register(rect: stall.rect, tag: .parkingStall) }
      for tree in lot.treePositions { register(center: (tree.x, tree.y), half: 0.3, tag: .tree) } }
    for plot in scape.plots { let slab = plot.footprint
      if plot.isCivic { register(rect: slab.cityInset(-4.5), tag: .plot) }
      else { mainlandIDs.append(plot.id)
        footprints.append(.init(rect: slab, tag: .plot, mainland: UInt16(mainlandIDs.count))); index(footprints.count - 1) }
      register(rect: slab.cityInset(0.8), tag: .plotCore)
      for (slot, mass) in plot.buildings.enumerated() {
        register(rect: mass.footprint(at: slab.origin), tag: .building)
        if !plot.isCivic { let design = Pavilion.Design(plot: plot, building: mass, slot: slot, construction: false)
          for solid in design.frontage(at: Pavilion.origin(plot: plot, building: mass)) { register(rect: solid.footprint, tag: .fixture) } } }
      for shop in plot.shops { register(center: (shop.x, shop.y), half: 0.4, tag: .shop) }
      for tree in plot.trees { register(center: (tree.x, tree.y), half: 0.3, tag: .tree) }
      register(center: (plot.lotCorner.x, plot.lotCorner.y), half: 0.5, tag: .lotCorner) }
    register(rect: scape.bridgeDeck, tag: .bridge)
    for p in scape.lamps { register(rect: CityWorldLayout.lampFootprint(.init(city: p)), tag: .lamp) }
    for plaza in scape.plazas { register(center: (plaza.x, plaza.y), half: CityPlaza.fountainRadius, tag: .prop)
      register(center: (plaza.cart.x, plaza.cart.y), half: CityPlaza.cartRadius, tag: .prop) }
    typealias Props = CityPlacementResolver
    for plot in scape.plots { for shop in plot.shops where shop.kind == .cafe { let seating = Props.cafeSeating(for: shop)
        register(center: seating.table.cityPair, half: Props.cafeTableHalf, tag: .fixture)
        for p in seating.patrons { register(center: p.cityPair, half: Props.cafePatronHalf, tag: .fixture) } }
      if !plot.isCivic { for p in Props.festivalPoleBases(for: plot) { register(center: p.cityPair, half: Props.festivalPoleHalf, tag: .fixture) } }
    }
    if let gate = scape.worksGate { for pier in Props.worksGatePiers(gate: gate) { register(rect: pier, tag: .fixture) } }
    let corners = (scape.localStreets + scape.arterials.map(\.points)).flatMap { $0 } + scape.roadNetwork.intersections.map(\.point.cityPair)
    for point in corners { register(center: point, half: 0.5, tag: .intersection) } } }
struct CityPlacementPlan: Sendable, Equatable { private typealias Model = CityVoxelProps
  struct Prop: Sendable, Equatable { typealias Extent = (halfX: CGFloat, halfY: CGFloat, height: CGFloat)
    static let bench = Model.bench().worldExtent, hydrant = Model.hydrant().worldExtent, mailbox = Model.mailbox().worldExtent
    static let planter: Extent = (0..<4).reduce((0, 0, 0)) { size, variant in let e = Model.planter(variant: variant).worldExtent
      return (max(size.0, e.halfX), max(size.1, e.halfY), max(size.2, e.height)) }
    enum Kind: Sendable, Equatable { case bench, planter(seed: Int), hydrant, mailbox
      var extent: Extent { switch self {
      case .bench: Prop.bench; case .planter: Prop.planter
      case .hydrant: Prop.hydrant; case .mailbox: Prop.mailbox } } }
    let x, y, z: CGFloat, angleStep: Int, kind: Kind, roadAnchor: CGPoint?
    init(x: CGFloat, y: CGFloat, z: CGFloat, angleStep: Int, kind: Kind, roadAnchor: CGPoint? = nil) {
      (self.x, self.y, self.z, self.angleStep, self.kind, self.roadAnchor) = (x, y, z, angleStep & 15, kind, roadAnchor) }
    var extent: Extent { kind.extent }
    var heading: CGFloat { CityVoxelStack.heading(angleStep: angleStep) }
    static func angleStep(rear: CGVector) -> Int { CityVoxelStack.angleStep(heading: atan2(rear.dy, rear.dx) - .pi / 2) }
    var rotatedFootprintRect: CGRect { CGPoint(x: x, y: y).cityRotated(halfWidth: extent.halfX, halfDepth: extent.halfY, angle: heading) }
    var worldBox: CityWorldBox { rotatedFootprintRect.cityBox(z, z + extent.height) } }
  struct TrafficSignalPost: Sendable, Equatable { static let footHalf = CityScale.world(Model.signalFootTexels) / 2
    let approach: Int, position: CGPoint, armDirection: CGVector, armLength: CGFloat
    var footprint: CGRect { position.citySquare(Self.footHalf) }
    var leftMounted = false
    var approachDirection: CGVector { armDirection.cityNormal.cityScaled(leftMounted ? -1 : 1) }
    var angleStep: Int { CityVoxelStack.angleStep(heading: atan2(armDirection.dy, armDirection.dx)) }
    var armTexels: Int { CityScale.texels(armLength) }
    func world(_ x: CGFloat, _ y: CGFloat) -> CGPoint { position.cityShift(armDirection, CityScale.world(1) * x).cityShift(approachDirection, CityScale.world(1) * y) }
    var headPoint: CGPoint { world(CGFloat(armTexels) - CGFloat(Model.signalHousingWidthTexels) / 2, -5) }
    var mastBox: CityWorldBox { footprint.cityBox(0, CityScale.world(Model.signalMastTopTexels + 1)) }
    var armBox: CityWorldBox { let a = world(2, -7), b = world(CGFloat(armTexels) + 2, 3)
      return CGRect.citySpan(a, b).cityBox(CityScale.world(Model.signalHousingBottomTexels - 2), CityScale.world(Model.signalArmZTexels + 3)) } }
  struct StopSignPost: Sendable, Equatable { static let footHalf = CityScale.world(Model.stopFootTexels) / 2
    let approach: Int, position: CGPoint, facing: CGVector
    var footprint: CGRect { position.citySquare(Self.footHalf) }
    var angleStep: Int { Prop.angleStep(rear: facing.cityScaled(-1)) }
    var worldBox: CityWorldBox { let half = CityScale.world(Model.stopFaceTexels) / 2, along = facing.cityNormal, plate = CityScale.world(5)
      let face = CGRect.citySpan(position.cityShift(along, half), position.cityShift(along, -half))
      let base = CGRect.citySpan(position.cityShift(facing, plate), position.cityShift(facing, -Self.footHalf)), bounds = face.union(base), d = Self.footHalf * 2
      return CGRect(origin: bounds.origin, size: .init(width: max(bounds.width, d), height: max(bounds.height, d))).cityBox(0, CityScale.world(Model.stopSignTopTexels)) } }
  var activities: [String: CityWorldDirector.ActivityScene] = [:], props: [Prop]
  fileprivate(set) var commuteSpots: [String: [CityParkingSpot]], fleetSpots: [String: CityParkingSpot], occupiedBays: [CityParkingSpot]
  var queueAnchors: [CGPoint] = [], telemetryFrontages: [String: CityTelemetryFrontage] = [:], trafficSignals: [TrafficSignalPost] = []
  var stopSigns: [StopSignPost] = [], fantasy = CityFantasySites()
  func keepingIntactProps(_ condition: CityRoadCondition?, scape: CityScape) -> Self { guard let condition, !condition.inactivePropSurfaces.isEmpty else { return self }
    var plan = self
    plan.props = props.filter { condition.permitsProp($0.rotatedFootprintRect, attachedTo: $0.roadAnchor) }
    func intact(_ r: CGRect, _ i: Int) -> Bool { condition.permitsProp(r, attachedTo: scape.trafficControl.approaches[i].stopLine) }
    plan.trafficSignals = trafficSignals.filter { intact($0.footprint, $0.approach) }
    plan.stopSigns = stopSigns.filter { intact($0.footprint, $0.approach) }
    plan.queueAnchors = queueAnchors.filter { !condition.closures.blocks($0, $0) }
    plan.telemetryFrontages = telemetryFrontages.filter { condition.permitsProp($0.value.staging.cityFoot.citySquare(0.49)) }
    return plan } }
enum CityPlacementResolver { static let slabZ: CGFloat = CityWorldDirector.plotSlabHeight, slabEdgeInset: CGFloat = 0.35
  static let roadClearance: CGFloat = 0.20, slabClearance: CGFloat = 0.25, festivalPoleHalf: CGFloat = 0.14
  static func festivalPoleBases(for plot: CityPlot) -> [CGPoint] { CityRenderer.festivalSpans(for: plot).flatMap { $0.closes ? [$0.a, $0.b] : [$0.a] } }
  static func worksGatePiers(gate: CGPoint) -> [CGRect] { [-1.6, 1.2].map { CGRect(x: gate.x + $0, y: gate.y - 0.2, width: 0.4, height: 0.4) } }
  private static let propSurfaceGaps: [WorldSpace.Statics.Tag: CGFloat] = [
    .road: roadClearance, .avenue: roadClearance, .parkingLot: roadClearance, .parkingDriveway: roadClearance, .bridge: slabClearance, .river: slabClearance]
  private typealias Mask = WorldSpace.Statics.TagTable
  private typealias Index = CitySceneStaticPaths.ProjectedCullIndex
  private static let slab = Mask([.plot: slabClearance]), surface = Mask(propSurfaceGaps)
  private static let furniture = Mask(propSurfaceGaps.merging(WorldSpace.Statics.propBlockers, uniquingKeysWith: max))
  private static let posts = Mask(propSurfaceGaps.merging(trafficPostBlockers, uniquingKeysWith: max))
  static func surfaceZ(of rect: CGRect, scape: CityScape, occupancy: WorldSpace.Statics) -> CGFloat? { surfaceZ(rect, in: scape.worldLayout, occupancy, surface) }
  private static func surfaceZ(_ rect: CGRect, in world: CityWorldLayout, _ occupancy: WorldSpace.Statics, _ mask: Mask) -> CGFloat? {
    guard occupancy.isClear(rect, against: mask), world.surface(for: rect) != nil else { return nil }
    if occupancy.isClear(rect, against: slab) { return 0 }
    return world.podiumContains(rect.cityInset(-slabEdgeInset)) ? slabZ : nil }
  static func buildingDressing(_ r: CGRect) -> [CGRect] {
    [r, CityPathGraph.buildingYard(r), .init(x: r.midX - 0.9, y: r.maxY, width: 1.8, height: 1.2)] }
  private typealias Prop = CityPlacementPlan.Prop
  // Claim in priority order: intersection equipment, activities, furniture, fleet, commuters.
  static func resolve(scape: CityScape, occupancy: inout WorldSpace.Statics, groundBounds: CGRect? = nil) -> CityPlacementPlan {
    let gap = WorldSpace.Statics.propBlockers[.building] ?? 0, buildings = occupancy.footprints.lazy.filter { $0.tag == .building }
    let dressing = Index(bounds: buildings.flatMap { buildingDressing($0.rect).map { $0.cityInset(-gap) } }, cellSize: 8)
    var plan = CityPlacementPlan(props: [], commuteSpots: [:], fleetSpots: [:], occupiedBays: [])
    (plan.trafficSignals, plan.stopSigns) = trafficPosts(scape: scape, occupancy: &occupancy, dressing: dressing)
    for plot in scape.plots where !plot.isCivic { if let scene = CityWorldDirector.activityScene(for: plot, occupancy: occupancy, groundBounds: groundBounds) {
        occupancy.register(rect: scene.footprint, tag: .activity)
        plan.activities[plot.id] = scene } }
    func place(_ kind: Prop.Kind, _ count: Int, _ road: CGPoint? = nil, candidate: (Int) -> (CGPoint, Int)) {
      for rank in 0..<count { let (p, angle) = candidate(rank), probe = Prop(x: p.x, y: p.y, z: 0, angleStep: angle, kind: kind), rect = probe.rotatedFootprintRect
        guard !dressing.intersectsAny(rect), let z = surfaceZ(rect, in: scape.worldLayout, occupancy, furniture) else { continue }
        plan.props.append(.init(x: p.x, y: p.y, z: z, angleStep: angle, kind: kind, roadAnchor: road))
        occupancy.register(rect: rect, tag: .prop)
        return } }
    let planter = Prop.planter, mailbox = Prop.mailbox
    for plot in scape.plots where !plot.isCivic { let inset = slabEdgeInset + planter.halfX + 0.02, front = plot.y + plot.d - slabEdgeInset - planter.halfY - 0.02
      for corner in 0..<4 { let seed = cityStableByteHash("\(plot.id)-planter-\(corner)") & Int.max
        guard seed % 3 != 0 else { continue }
        let left = corner.isMultiple(of: 2), x = left ? plot.x + inset : plot.x + plot.w - inset, y = corner < 2 ? front : plot.y + inset, inward: CGFloat = left ? 1 : -1
        place(.planter(seed: seed), 8) { (.init(x: x + inward * CGFloat($0) * 0.5, y: y), 0) } } }
    let streets = scape.localStreets.enumerated().lazy.filter { scape.localStreetRoles[$0.offset] != .civic || scape.worldLayout.valley == nil }
    func roadside(_ kind: Prop.Kind, _ center: CGPoint, _ rear: CGVector, _ offset: CGFloat, _ count: Int, _ step: CGFloat) {
      let opposite = rear.cityScaled(-1), a = kind == .bench ? Prop.angleStep(rear: rear) : 0, b = kind == .bench ? Prop.angleStep(rear: opposite) : 0
      place(kind, 2 * count, center) { i in let reach = offset + CGFloat(i % count) * step
        return (center.cityShift(i < count ? rear : opposite, reach), i < count ? a : b) } }
    let setback = max(roadClearance, CityRoadNetwork.landingOffset + (CityPathGraph.blockers[.prop] ?? 0) + 0.1)
    for (i, street) in streets where street.count > 1 { let half = scape.localStreetHalfWidth(i)
      var slot = 0
      cityRoadStations(street, spacing: 3.5) { center, normal in let seed = cityStableByteHash("street-prop-\(i)-\(slot)") & Int.max
        let kind: Prop.Kind = slot.isMultiple(of: 2) ? .bench : .planter(seed: seed), rear = normal.cityScaled(seed.isMultiple(of: 2) ? 1 : -1)
        slot += 1
        roadside(kind, center, rear, half + setback + kind.extent.halfY + 0.02, 14, 0.1) } }
    for (i, street) in streets { let half = scape.localStreetHalfWidth(i)
      for (j, vertex) in street.enumerated() where cityStableByteHash("hydrant-\(i)-\(j)") & 1 == 0 { var nx: CGFloat = 0, ny: CGFloat = 0
        for leg in max(0, j - 1)..<min(j + 1, street.count - 1) { let a = street[leg], b = street[leg + 1], dx = b.0 - a.0, dy = b.1 - a.1, length = max(0.001, hypot(dx, dy))
          (nx, ny) = (nx - dy / length, ny + dx / length) }
        let scale: CGFloat = nx + ny > 0 ? -1 : 1, length = max(0.001, hypot(nx, ny)), normal = CGVector(dx: nx / length * scale, dy: ny / length * scale)
        roadside(.hydrant, CGPoint(city: vertex), normal, half + 0.3, 10, 0.15) } }
    for plot in scape.plots { let seed = cityStableByteHash("mailbox-\(plot.id)") & Int.max
      guard seed % 2 == 0 else { continue }
      place(.mailbox, 8) { rank in let corner = ((seed >> 3) + rank / 2) % 4, right = corner.isMultiple(of: 2), front = corner < 2, x = right ? plot.x + plot.w : plot.x
        let y = front ? plot.y + plot.d : plot.y, outside = rank.isMultiple(of: 2), gap = outside ? slabClearance : slabEdgeInset
        let dx = (gap + mailbox.halfX + 0.05) * (outside == right ? 1 : -1), dy = (gap + mailbox.halfY + 0.05) * (outside == front ? 1 : -1)
        return (.init(x: x + dx, y: y + dy), 0) } }
    // All earlier claims are fixed. On reservation only the parked-car exclusion changes.
    let clearance = WorldSpace.Statics.parkedCarBlockers, parking = Mask(clearance), gapToCar = clearance[.parkedCar]!
    var free = [scape.parkingLotSpots, scape.parkingBays].joined().compactMap { spot -> (spot: CityParkingSpot, rect: CGRect)? in let rect = spot.footprint
      return occupancy.isClear(rect, against: parking) ? (spot, rect) : nil }
    func takeSpot(_ plot: CityPlot) -> CityParkingSpot? { let p = plot.footprint.cityCenter
      var best: Int?, score = CGFloat.infinity
      for i in free.indices { let spot = free[i].spot
        let dx = spot.center.x - p.x, dy = spot.center.y - p.y, distance = dx * dx + dy * dy
        if distance < score { (best, score) = (i, distance) } }
      guard let best else { return nil }
      let (spot, rect) = free[best], reserved = rect.cityInset(-gapToCar)
      free.removeAll { reserved.intersects($0.rect) || spot.center.cityDistance($0.spot.center) < 2.5 }
      occupancy.register(rect: rect, tag: .parkedCar)
      if spot.target == .bay { plan.occupiedBays.append(spot) }
      return spot }
    for plot in scape.plots where plan.fleetSpots[plot.node.name] == nil { guard let spot = takeSpot(plot) else { break }
      plan.fleetSpots[plot.node.name] = spot }
    let destinations = scape.plots.sorted { ($0.x, $0.y, $0.id) < ($1.x, $1.y, $1.id) }
    allocation: while !destinations.isEmpty && !free.isEmpty { for plot in destinations {
        guard let spot = takeSpot(plot) else { break allocation }
        plan.commuteSpots[plot.id, default: []].append(spot) } }
    for plot in scape.plots { plan.telemetryFrontages[plot.id] = telemetryFrontage(for: plot, scape: scape, occupancy: occupancy) }
    plan.queueAnchors = CityVehicleSystem.validatedQueueAnchors(occupancy: occupancy)
    return plan }
  static let trafficPostWalkGap: CGFloat = (CityPathGraph.blockers[.lamp] ?? 0) + 0.06, trafficPostBlockers: [WorldSpace.Statics.Tag: CGFloat] = WorldSpace.Statics.propBlockers
    .filter { ![.activity, .prop, .parkedCar].contains($0.key) }.merging([.avenue: roadClearance]) { _, curbside in curbside }
  private typealias Signal = CityPlacementPlan.TrafficSignalPost
  private typealias Stop = CityPlacementPlan.StopSignPost
  private static let signalOffsets: [CityPair] = { let curb = roadClearance + Signal.footHalf + 0.002
    func error(_ pair: CityPair) -> CGFloat { abs(pair.0 - 0.5) + abs(pair.1 - 0.5) }
    return stride(from: curb, through: 3, by: 0.08).flatMap { along in stride(from: curb, through: 1.2, by: 0.08).map { (along, $0) }
    }.sorted { error($0) < error($1) } }()
  private static let signGaps: [CGFloat] = [0.36, 0.42, 0.5, 0.6, 0.72, 0.86, 1.0, roadClearance + Stop.footHalf + 0.002]
  private static func trafficPosts(scape: CityScape, occupancy: inout WorldSpace.Statics, dressing: Index) -> (signals: [Signal], stops: [Stop]) { let control = scape.trafficControl
    guard !control.approaches.isEmpty else { return ([], []) }
    let landings = scape.roadNetwork.crosswalks.flatMap { [ $0.landings.0, $0.landings.1 ] }
    var walks: [(CGPoint, CGPoint)] = []
    for (i, a) in landings.enumerated() { for b in landings.dropFirst((i / 2 + 1) * 2) where a.cityDistance(b) < 1.8 { walks.append((a, b)) } }
    func fits(_ point: CGPoint, _ half: CGFloat) -> Bool { let rect = point.citySquare(half), reach = rect.cityInset(-trafficPostWalkGap)
      guard !dressing.intersectsAny(rect), surfaceZ(rect, in: scape.worldLayout, occupancy, posts) == 0 else { return false }
      return !landings.contains { reach.contains($0) } && !walks.contains { citySegmentIntersects($0.0, $0.1, reach) } }
    let asphalt = Index(bounds: occupancy.footprints.compactMap { $0.tag == .road || $0.tag == .avenue ? $0.rect : nil }, cellSize: 8)
    var signals: [Signal] = [], stops: [Stop] = []
    for item in control.controls where item.kind == .signal { let center = item.intersection.point
      for index in item.approaches { let approach = control.approaches[index], r = approach.right, lane = approach.laneOffset
        func mount(_ p: CGPoint, _ side: CGFloat) -> Signal? { guard fits(p, Signal.footHalf) else { return nil }
          let reach = side * ((p.x - center.x) * r.dx + (p.y - center.y) * r.dy - lane), arm = 2 * Int((reach * CityScale.groundTexelsPerWorldUnit / 2).rounded())
          let post = Signal(approach: index, position: p, armDirection: r.cityScaled(-side), armLength: CityScale.world(arm), leftMounted: side < 0)
          return asphalt.encloses(post.headPoint) ? post : nil }
        let preferred = approach.farRightCorner(of: center), post = mount(preferred, 1) ?? [CGFloat(1), -1].cityFirst { side in signalOffsets.cityFirst { along, across in
            let lateral = side * (approach.roadHalf + across), run = approach.crossHalf + along
            return [run, -run].cityFirst { mount(center.cityShift(approach.direction, $0).cityShift(r, lateral), side) } } }
        if let post { occupancy.register(rect: post.footprint, tag: .lamp)
          signals.append(post) } } }
    for (index, arm) in control.approaches.enumerated() where arm.stopSign {
      let d = arm.direction, r = arm.right, preferred = arm.curbsideBeforeBar, curb = arm.roadHalf + CityRoadNetwork.sidewalkWidth(forHalf: arm.roadHalf) * 0.5
      let center = preferred.cityShift(r, -curb)
      func candidate(_ shift: CGFloat, _ side: CGFloat, _ gap: CGFloat) -> CGPoint? { let p = center.cityShift(d, shift).cityShift(r, side * (arm.roadHalf + gap))
        return fits(p, Stop.footHalf) ? p : nil }
      func stand() -> CGPoint? { if fits(preferred, Stop.footHalf) { return preferred }
        for i in 0...45 { let back = CGFloat(i) * 0.1
          for shift in [-back, back] where shift <= 1.6 { for side: CGFloat in [1, -1] {
            if let p = signGaps.cityFirst({ candidate(shift, side, $0) }) { return p } }
        } }
        let ahead = CityTrafficControl.stopDistance(crossHalf: arm.crossHalf) - arm.crossHalf, minimum = roadClearance + Stop.footHalf + 0.002
        return [CGFloat(1), -1].cityFirst { side in stride(from: CGFloat(1.05), through: 3, by: 0.05).cityFirst { reach in
          stride(from: minimum, through: 0.95, by: 0.05).cityFirst { candidate(ahead - $0, side, reach) } }
      } }
      if let p = stand() { occupancy.register(rect: p.citySquare(Stop.footHalf), tag: .lamp)
        stops.append(.init(approach: index, position: p, facing: d.cityScaled(-1))) } }
    return (signals, stops) } }
private extension Tree { var worldFoot: CGPoint { CGPoint(x: x, y: y) } }
struct CitySceneStaticPaths { static let campClearingRadius: CGFloat = 6.0
  private typealias Road = CityRoadNetwork
  static func treeCanopyRadius(_ tree: Tree) -> CGFloat { CityVoxelTree.model(for: tree).canopyRadius(tree) }
  let agentLayoutID = UUID(), pathGraph: CityPathGraph
  let hospitalSites: [CityHospitalSite]
  let airfield: AirfieldPaint
  struct AirfieldPaint {
    let bounds: CGRect
    private(set) var foot = Path(), concrete = Path(), joint = Path(), curb = Path(), lane = Path(), guides = Path()
    init(_ depot: CityPathGraph.Depot?, streets: CityRoadNetwork, terrain: CityTerrainField, occupancy: WorldSpace.Statics) {
      let grid = CityPixelGrid.detail, lip = CityScale.world(3)
      let blockers = WorldSpace.Statics.TagTable(Set(WorldSpace.Statics.Tag.allCases).subtracting([.road, .avenue]))
      if let depot {
        foot.citySurface(depot.depot)
        let slab = depot.depot.cityInset(Road.curbWidth)
        concrete.citySurface(slab, at: lip)
        for berth in depot.berths {
          let h = berth.heading, p = berth.start, edge = h.cityNormal
          for side: CGFloat in [-1, 1] {
            let q = p.cityShift(edge, side * CityScale.Vehicle.serviceTruck.width * 0.72)
            let a = q.cityShift(h, -CityScale.Vehicle.serviceTruck.length / 2)
            let b = q.cityShift(h, CityScale.Vehicle.serviceTruck.length / 2)
            grid.addLine(&joint, from: a.cityProjection, to: b.cityProjection, cells: 2)
          }
        }
      }
      for slab in depot?.airfieldAprons ?? [] {
        // Cast a short service walk from the apron to the nearest clear
        // road frontage. Never paint across a raised meadow or another lot.
        var link = CGRect.null, nearest = CGFloat.infinity, horizontal = false
        let half = CityScale.sidewalkWidth / 2
        for road in streets.segments where road.isGrid {
          let axis = road.isHorizontal, center = slab.cityCenter
          let station = road.station(center), point = road.point(along: station)
          let distance = slab.cityDistance(to: point) - road.half
          guard distance > 0, distance < nearest, road.range.contains(station) else { continue }
          let width = (axis ? slab.width : slab.height) / 2 - half
          for shift in [0, -width, width] where road.range.contains(station + shift) {
            let edge = road.point(along: station + shift)
            let x = axis ? edge.x - half : (edge.x < center.x ? edge.x + road.half : slab.maxX)
            let y = axis ? (edge.y < center.y ? edge.y + road.half : slab.maxY) : edge.y - half
            let walk = CGRect(x: x, y: y, width: axis ? 2 * half : distance, height: axis ? distance : 2 * half)
            guard occupancy.isClear(walk, against: blockers) else { continue }
            let flat = stride(from: CGFloat.zero, to: distance, by: CityTerrainField.pitch).allSatisfy { t in
              terrain.elevation(axis ? walk.midX : x + t, axis ? y + t : walk.midY) == 0 }
            if flat { link = walk; nearest = distance; horizontal = !axis; break }
          }
        }
        foot.citySurface(slab)
        let rim = IsoProjection.corners(slab.cityInset(Road.curbWidth / 2), z: lip)
        grid.addPolyline(&curb, rim, closed: true, cells: 3)
        let floor = slab.cityInset(Road.curbWidth)
        concrete.citySurface(floor, at: lip)
        let pitch = CityPathGraph.Depot.padWidth / 2
        for x in stride(from: floor.minX + pitch, to: floor.maxX, by: pitch) {
          grid.addLine(&joint, from: IsoProjection.project(x, floor.minY, lip), to: IsoProjection.project(x, floor.maxY, lip)) }
        for y in stride(from: floor.minY + pitch, to: floor.maxY, by: pitch) {
          grid.addLine(&joint, from: IsoProjection.project(floor.minX, y, lip), to: IsoProjection.project(floor.maxX, y, lip)) }
        if !link.isNull {
          lane.citySurface(link)
          let length = horizontal ? link.width : link.height
          for t in stride(from: CGFloat.zero, to: length, by: pitch / 2) {
            let dash = min(pitch / 4, length - t)
            guides.citySurface(horizontal
              ? CGRect(x: link.minX + t, y: link.midY - lip, width: dash, height: 2 * lip)
              : CGRect(x: link.midX - lip, y: link.minY + t, width: 2 * lip, height: dash)) }
        }
      }
      bounds = foot.boundingRect.union(lane.boundingRect).cityInset(-2)
    }
  }
  struct RoadPaint { var sidewalk = Path(), sidewalkJoints = Path(), curb = Path(), curbLip = Path(), asphalt = Path()
    var goldDashes = Path(), goldSolid = Path(), streetDashes = Path(), zebra = Path(), stopBars = Path(), cracks = Path(), weeds = Path(), rubble = Path(), tracks = Path() }
  struct RoadPaintBatch { let layer: CityRoadNetwork.Layer, wear: Wear, paint: RoadPaint
    func visible(above valley: CityBay?) -> Bool { valley == nil || layer != .civic } }
  struct ParkingPaint { private(set) var curb = Path(), asphalt = Path(), planting = Path(), aprons = Path()
    private(set) var curbReturns = Path(), curbReturnFeet = Path(), lines = Path(), stalls = Path()
    private(set) var stopBases = Path(), stopEnds = Path(), stopFronts = Path(), stopTops = Path()
    init(lots: [CityParkingLot]) { func add(_ rect: CGRect, _ path: inout Path) { if !rect.isEmpty { path.citySurface(rect) } }
      let edge = Road.curbWidth
      for lot in lots { let inside = lot.rect.cityInset(edge)
        add(lot.rect, &curb)
        add(inside, &asphalt)
        addDriveway(lot, edge: edge)
        for heading: CGFloat in [-1, 1] { let row = lot.stalls.reduce(CGRect.null) { bounds, stall in
            stall.heading.dy * heading > 0 ? bounds.union(stall.rect) : bounds }
          guard !row.isNull else { continue }
          let atNorth = heading < 0, stripStart = atNorth ? inside.minY : row.maxY + 0.12, stripEnd = atNorth ? row.minY - 0.12 : inside.maxY
          if stripEnd > stripStart { add(.init(x: row.minX - 0.27, y: stripStart, width: row.width + 0.54, height: stripEnd - stripStart), &planting) } }
        let aisle = lot.aisleRect
        if let x = lot.stalls.first?.rect.minX, let end = lot.stalls.last?.rect.maxX { for y in [aisle.minY + 0.13, aisle.maxY - 0.13] {
          add(.init(x: x, y: y, width: end - x, height: 0.055), &lines) } }
        for stall in lot.stalls { let rect = stall.rect, north = stall.heading.dy < 0, head = north ? rect.minY : rect.maxY, stripe: CGFloat = 0.08
          let markStart = rect.minY + (north ? 0 : 0.12), markLength = rect.height - 0.12
          for x in [rect.minX, rect.maxX] { add(.init(x: x - stripe / 2, y: markStart, width: stripe, height: markLength), &stalls) }
          add(.init(x: rect.minX, y: head - stripe / 2, width: rect.width, height: stripe), &stalls)
          let stopWidth = rect.width * 0.58, stopY = head - stall.heading.dy * 0.16
          let stop = CGRect(x: rect.midX - stopWidth / 2, y: stopY - 0.065, width: stopWidth, height: 0.13)
          add(stop.insetBy(dx: -0.035, dy: -0.025), &stopBases)
          let base = IsoProjection.corners(stop), top = IsoProjection.corners(stop.insetBy(dx: 0.035, dy: 0.022), z: CityScale.world(3))
          stopEnds.cityQuad(top[1], base[1], base[2], top[2])
          stopFronts.cityQuad(top[3], top[2], base[2], base[3])
          stopTops.cityFill(top) } } }
    private mutating func addDriveway(_ lot: CityParkingLot, edge: CGFloat) {
      let drive = lot.drivewayRect, alongX = drive.maxX <= lot.rect.minX || drive.minX >= lot.rect.maxX, axis: KeyPath<CGPoint, CGFloat> = alongX ? \.x : \.y
      let direction: CGFloat = lot.roadAccess[keyPath: axis] < lot.aisleEntrance[keyPath: axis] ? 1 : -1, start = (direction > 0 ? drive.origin : drive.cityEnd)[keyPath: axis]
      let length = alongX ? drive.width : drive.height, half = (alongX ? drive.height : drive.width) / 2, radius = min(0.52, length * 0.30)
      func p(_ u: CGFloat, _ v: CGFloat, _ z: CGFloat = 0) -> CGPoint { alongX ? IsoProjection.project(start + direction * u, drive.midY + v, z)
             : IsoProjection.project(drive.midX + v, start + direction * u, z) }
      func throat(_ side: CGFloat, offset: CGFloat = 0, z: CGFloat = 0, reverse: Bool = false) -> [CGPoint] {
        let v = side * (half + offset), flare = side * radius
        let begin = reverse ? length : 0, end = reverse ? 0 : length, run = reverse ? -radius : radius
        // Sample the two original fillets, then rasterize the entire apron and its raised curb on the city lattice.
        var points: [CGPoint] = []
        points.reserveCapacity(10)
        for i in 0...4 { let t = CGFloat(i) / 4, s = 1 - t
          points.append(p(begin + run * t * t, v + flare * s * s, z)) }
        for i in 0...4 { let t = CGFloat(i) / 4, s = 1 - t
          points.append(p(end - run * s * s, v + flare * t * t, z)) }
        return points }
      let beyond = length + edge + 0.03, mouth = half + radius, grid = CityPixelGrid.detail
      var outline = [p(-0.03, -mouth)]
      outline += throat(-1)
      outline.append(p(beyond, -mouth))
      outline.append(p(beyond, mouth))
      outline += throat(1, reverse: true)
      outline.append(p(-0.03, mouth))
      grid.addPolygon(&aprons, outline)
      let curbGrid = CityPixelGrid(pitch: 2 * CityPixelGrid.texel)
      for side: CGFloat in [-1, 1] {
        curbGrid.addPolyline(&curbReturnFeet, throat(side, offset: edge / 2), cells: 4)
        curbGrid.addPolyline(&curbReturns, throat(side, offset: edge / 2, z: CityScale.world(3)), cells: 3) } } }
  struct Hill: Sendable, Equatable { let x, y, radius, height: CGFloat }
  struct Campground: Sendable, Equatable { let center: CGPoint, heading: CGFloat, seed: Int }
  let ground: Path, groundCG: CachedCGPath, groundWorldBounds: CGRect, river: Path, roadBatches: [RoadPaintBatch], worldLayout: CityWorldLayout, roadFrontages: CityRoadFrontages, lampFeet: [CGPoint]
  let lampIndex: ProjectedCullIndex, asphalt: Path, parkingPaint: ParkingPaint, puddleAnchors: [CityRoadNetwork.Puddle], puddleInk: [CityWeatherFX.PuddleInk]
  let puddleIndex: ProjectedCullIndex, bridgeTop: Path, renderBoundsByPlotID, lightBoundsByPlotID: [String: CGRect], occupancy: WorldSpace.Statics
  let groundCover: GroundCover, placement: CityPlacementPlan, forest: [Tree], campgrounds: [Campground], terrain: CityTerrainField
  var canyon: CanyonTerrain? { terrain.canyon }
  let kaijuHabitat: CityWorldDirector.KaijuHabitat, golemKeepouts: [CGRect]
  private let raisedForest: [CityFootKey: (z: CGFloat, receiver: Path)]
  let hills: [Hill], framedWorldBounds, projectedGroundBounds: CGRect
  private let layoutID: UUID, forestIndex, forestShadowIndex, propIndex: ProjectedCullIndex, propShadowIndex: ProjectedCullIndex
  init(scape: CityScape, subjectPlots: Set<String> = [], subjectCamp: Bool = false) { let land = scape.groundBounds
    let groundPath = land.citySurface()
    (groundWorldBounds, ground, groundCG) = (land, groundPath, CachedCGPath(cg: groundPath.cgPath))
    let civicPlots = scape.plots.filter(\.isCivic), titan = CityVoxelTitan.center(in: land, civicPlots: civicPlots)
    let titanZone = CityVoxelTitan.resting.worldBox(at: titan).footprint.cityInset(-2)
    let meadow = CityVoxelGolemMeadow.footprint(center: titanZone.cityCenter)
    let plotBuffer = ProjectedCullIndex(bounds: scape.plots.map { $0.footprint.cityInset(-4) }, cellSize: 12), worldLayout = scape.worldLayout, chasm = worldLayout.valley
    let canyon = chasm.map { CanyonTerrain(bay: $0, plots: civicPlots) }, deck = CityBridge.natureClearance
    var occupancy = WorldSpace.Statics(scape: scape)
    let town = scape.plots.lazy.filter { !$0.isCivic }.reduce(CGRect.null) { $0.union($1.footprint) }
    let habitat = CityWorldDirector.KaijuHabitat(bounds: land, occupancy: occupancy,
      around: town.isNull ? land.cityCenter : town.cityCenter, excluding: [titanZone, meadow, deck])
    var reserved = [deck] + (chasm?.rects ?? []) + [habitat.reserve].compactMap { $0 }
    reserved.appendParking(scape.parkingLots)
    let selected = CityHospitalSite.choose(scape: scape, land: land, occupancy: occupancy, excluding: reserved + [meadow, titanZone])
    hospitalSites = selected.map { [$0] } ?? []
    for site in hospitalSites {
      reserved.append(site.bounds)
      occupancy.register(rect: site.building, tag: .hospital)
      occupancy.register(rect: site.apron, tag: .triageLawn)
      occupancy.register(rect: site.lawn, tag: .triageLawn)
    }
    func unreserved(_ r: CGRect) -> Bool { !reserved.contains(where: r.intersects) }
    let riverKeepout = cityClosedPath(worldLayout.river.points), streets = [scape.avenue] + scape.localStreets
    func distance(_ p: CGPoint, _ line: CityLine) -> CGFloat { guard let start = line.first else { return .infinity }
      return line.count == 1 ? p.cityDistance(CGPoint(city: start)) : cityPolylineDistance(p.cityPair, line) }
    func clearsArterials(_ p: CGPoint, _ margin: CGFloat, inclusive: Bool = false) -> Bool { scape.arterials.allSatisfy {
      let gap = distance(p, $0.points) - $0.halfWidth
      return inclusive ? gap >= margin : gap > margin } }
    var hills: [Hill] = []
    for slot in 0..<22 { let seed = Self.forestHash("relief-\(slot)"), point = Self.seededPoint(in: land.cityInset(5), hash: seed)
      let radius = 3.5 + CGFloat((seed >> 24) % 5) * 0.7, height = 1 + CGFloat((seed >> 28) % 4)
      guard !plotBuffer.bounds.contains(where: { $0.cityInset(-2).contains(point) }),
          streets.allSatisfy({ distance(point, $0) > radius + 2.5 }), clearsArterials(point, radius + 1),
          distance(point, scape.river) > radius + 3, unreserved(point.citySquare(radius)), !titanZone.cityInset(-radius).contains(point),
          hills.allSatisfy({ hypot($0.x - point.x, $0.y - point.y) > ($0.radius + radius) * 0.8 }) else { continue }
      hills.append(.init(x: point.x, y: point.y, radius: radius, height: height)) }
    let groveRadius = (min(land.width, land.height) * 0.12).clamped(to: 11...15), forestMargin = max(3, groveRadius * 0.45), forestBounds = land.cityInset(forestMargin)
    let woodland = land.cityInset(1.5), meadowMargin = meadow.cityInset(-1)
    // Keep all roots outside the reserved valley, bridge, road and meadow margins.
    func canPlant(_ p: CGPoint) -> Bool { woodland.contains(p) && !plotBuffer.encloses(p) && unreserved(p.citySquare(2))
        && !riverKeepout.contains(p) && !titanZone.contains(p) && !meadowMargin.contains(p)
        && distance(p, scape.river) > 3 && !scape.plazas.contains { abs($0.x - p.x) < 4 && abs($0.y - p.y) < 4 }
        && streets.allSatisfy { distance(p, $0) > 3.5 } && clearsArterials(p, 3) }
    var forest: [Tree] = [], centers: [CGPoint] = []
    let groveBudget = min(22, Int(land.width * land.height / 5_000))
    for candidate in 0..<192 { guard centers.count < 3 + groveBudget else { break }
      let copse = centers.count >= 3, groveSeed = Self.forestHash("forest-destination-\(candidate)"), center = Self.seededPoint(in: forestBounds, hash: groveSeed)
      if copse { let station = min(1, max(0, (center.y - 28) / 112)), bank = CityScape.riverPoint(station, lateral: CityScape.riverEastBank(station))
        if center.cityDistance(CGPoint(city: bank)) < 36 { continue } }
      guard canPlant(center), centers.allSatisfy({ $0.cityDistance(center) >= groveRadius * 2.15 }) else { continue }
      let treeCount = copse ? 6 + Int((groveSeed >> 20) % 9) : 132 + Int((groveSeed >> 20) % 24), reach = copse ? 5 + CGFloat((groveSeed >> 31) % 6) : groveRadius
      let ovalScale = 0.72 + CGFloat((groveSeed >> 26) % 9) / 100, before = forest.count
      for index in 0..<treeCount { let seed = Self.forestHash("forest-tree-\(candidate)-\(index)"), angle = CGFloat.pi * 2 * CGFloat(seed % 4_091) / 4_091
        let radius = reach * sqrt(CGFloat((seed >> 12) % 4_093) / 4_093), point = CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius * ovalScale)
        guard canPlant(point) else { continue }
        let sizes = Tree.woodlandSizes, size = sizes.lowerBound + CGFloat((seed >> 24) % 71) / 71 * (sizes.upperBound - sizes.lowerBound)
        forest.append(.init(x: point.x, y: point.y, size: size)) }
      if forest.count - before >= (copse ? 4 : 68) { centers.append(center) } else { forest.removeSubrange(before...) } }
    let landmarkRadius = Self.treeCanopyRadius(Tree(x: 0, y: 0, size: Tree.landmarkSize))
    var best = CGPoint(x: land.minX + 8, y: land.minY + 8), score = -CGFloat.infinity
    for tree in forest where unreserved(tree.worldFoot.citySquare(landmarkRadius)) {
      let gap = plotBuffer.bounds.lazy.map { tree.worldFoot.cityDistance($0.cityCenter) }.min() ?? 0
      if gap > score { (best, score) = (tree.worldFoot, gap) } }
    forest.removeAll { $0.worldFoot.cityDistance(best) < 8 }
    forest.append(.init(x: best.x, y: best.y, size: Tree.landmarkSize))
    for tree in forest { let model = CityVoxelTree.model(for: tree)
      occupancy.register(center: (tree.x, tree.y), half: model.canopyRadius(tree), tag: .woodland)
      occupancy.register(center: (tree.x, tree.y), half: model.trunkRadius(tree), tag: .tree) }
    occupancy.register(rect: titanZone, tag: .terrain)
    // Reserve one pair per plot even for an unmetered host. Size the district from
    // installed capacity, not current layoffs: job churn must not move a campsite.
    let beds = CityCampgroundLayout.tents.count * 2, demand = max(scape.plots.count * 2, LaborLedger.budget(scape.hostRAM_MB))
    let needed = (demand + beds - 1) / beds, radius = Self.campClearingRadius + 0.5
    let blocked = ProjectedCullIndex(bounds: occupancy.footprints.map(\.rect) + [deck, meadow]
      + [habitat.reserve].compactMap { $0 } + hills.map(CityVoxelTerrain.hillFootprint), cellSize: 12)
    let streetside = ProjectedCullIndex(bounds: occupancy.footprints.compactMap { $0.tag == .road || $0.tag == .avenue ? $0.rect : nil }, cellSize: 16)
    var candidates: [(rank: Int, seed: UInt, center: CGPoint)] = []
    for y in stride(from: land.minY + radius, to: land.maxY - radius, by: 4) {
      for x in stride(from: land.minX + radius, to: land.maxX - radius, by: 4) {
        let center = CGPoint(x: x, y: y), clearing = center.citySquare(radius)
        guard !blocked.intersectsAny(clearing), !occupancy.polygons.contains(where: { $0.intersects(rect: clearing) }) else { continue }
        let rank = plotBuffer.intersectsAny(center.citySquare(16)) ? 0 : streetside.intersectsAny(center.citySquare(18)) ? 1 : 2
        candidates.append((rank, Self.forestHash("camp-site-\(Int(x))-\(Int(y))"), center)) } }
    candidates.sort { ($0.rank, $0.seed) < ($1.rank, $1.seed) }
    var campgrounds: [Campground] = [], sites = WorldSpace.Grid(14)
    for (_, hash, center) in candidates {
      guard campgrounds.count < needed else { break }
      guard !sites.visit(center, center, margin: 14, until: { campgrounds[$0].center.cityDistance(center) < 14 }) else { continue }
      let camp = Campground(center: center, heading: CGFloat(hash % 6_283) / 1_000, seed: Int(hash & UInt(Int.max)))
      sites.insert(campgrounds.count, at: center)
      campgrounds.append(camp)
      occupancy.register(center: center.cityPair, half: radius, tag: .campClearing)
      for obstacle in camp.obstacles { occupancy.register(rect: obstacle, tag: .campground) } }
    golemKeepouts = scape.plots.compactMap { subjectPlots.contains($0.id) ? CityVoxelRuins.apron(of: $0) : nil }
      + (subjectCamp ? campgrounds.map { $0.center.citySquare(6.5) } : [])
    for lot in scape.parkingLots { for point in lot.treePositions { let tree = Tree(x: point.x, y: point.y, size: 0.55)
      forest.append(tree)
      occupancy.register(center: (tree.x, tree.y), half: CityVoxelTree.model(for: tree).trunkRadius(tree), tag: .tree) } }
    (river, lampFeet) = (Path { CityPixelGrid.effect.addPolygon(&$0, IsoProjection.project(scape.river)) }, IsoProjection.project(scape.lamps))
    (lampIndex, roadFrontages) = (.init(bounds: lampFeet.map { $0.citySquare(0.05) }), .init(scape: scape))
    roadBatches = Self.makeRoadPaint(scape: scape, frontages: roadFrontages)
    (asphalt, parkingPaint, bridgeTop) = (Self.pavedPath(roadBatches, valley: chasm), .init(lots: scape.parkingLots), CityBridgeArtwork.receiver)
    var framedPlots = CGRect.null, render: [String: CGRect] = [:], lights: [String: CGRect] = [:]
    for plot in scape.plots {
      let roofs = plot.projectedRoofs
      var bounds = Self.renderBounds(for: plot, roofs: roofs, canyon: canyon)
      framedPlots = framedPlots.union(bounds)
      if !plot.isCivic {
        if !roofs.isNull { bounds = bounds.union(roofs.offsetBy(dx: 0, dy: -8 * IsoProjection.fz)) }
        for t in plot.trees { bounds = bounds.union(CityVoxelTree.model(for: t).visualBounds(t, baseZ: CityScale.plotSlabHeight, includeWind: true)) } }
      (render[plot.id], lights[plot.id]) = (bounds, CityRenderPlan.lightBounds(for: bounds)) }
    (renderBoundsByPlotID, lightBoundsByPlotID) = (render, lights)
    var placement = CityPlacementResolver.resolve(scape: scape, occupancy: &occupancy, groundBounds: land)
    placement.fantasy = CityFantasySites.resolve(scape: scape, occupancy: &occupancy, groundBounds: land,
      intactMeadow: { habitat.reserve?.intersects($0) != true && worldLayout.surface(for: $0) == .dryMeadowAboveValley })
    var keptHills: [Hill] = []
    for hill in hills where CityVoxelTerrain.hillIsClear(hill, occupancy: occupancy) { occupancy.register(rect: CityVoxelTerrain.hillFootprint(hill), tag: .terrain)
      keptHills.append(hill) }
    self.hills = keptHills.sorted { ($0.x + $0.y, $0.x) < ($1.x + $1.y, $1.x) }
    // Grade the clinic and ambulance turnaround as one continuous parcel.
    // Grading the three rectangles separately left spurs between their skirts.
    let reserves = [titanZone, meadow, deck, CityVoxelWaterfront.quayBox.footprint.union(CityVoxelWaterfront.boothBox.footprint)]
      + [habitat.reserve].compactMap { $0 } + hospitalSites.map { $0.bounds.cityInset(-CityScale.sidewalkWidth) }
    let navigation = WorldNavigation(scape: scape, occupancy: occupancy, land: land, camps: campgrounds, hospitals: hospitalSites)
    let terrain = CityTerrainField(bounds: land, roads: scape.roadNetwork, walks: navigation.graph, occupancy: occupancy,
                     reserves: reserves, hills: keptHills, island: CityScape.riverIslandPolygon(), canyon: canyon)
    let ward = selected?.building.cityBox(0, CityHospitalSite.projectedHeight).projectedBounds
    for tree in terrain.foothillPines(avoiding: forest, occupancy: occupancy) {
      if let ward, ward.intersects(Self.forestTreeProjectedBounds(tree, baseZ: terrain.elevation(tree.x, tree.y))) { continue }
      occupancy.register(center: (tree.x, tree.y), half: CityVoxelTree.pine.trunkRadius(tree), tag: .tree)
      forest.append(tree) }
    forest.sort { ($0.x + $0.y, $0.x) < ($1.x + $1.y, $1.x) }
    (self.worldLayout, self.placement, kaijuHabitat, self.terrain, self.forest) = (worldLayout, placement, habitat, terrain, forest)
    var raised: [CityFootKey: (z: CGFloat, receiver: Path)] = [:], shadows: [CGRect] = []
    shadows.reserveCapacity(forest.count)
    let solids = forest.map { tree in let z = max(0, terrain.elevation(tree.x, tree.y))
      if z > 0 { let radius = CityVoxelTree.model(for: tree).trunkRadius(tree) * 2.5
        raised[CityFootKey(tree.worldFoot)] = (z, terrain.contactSurface(x: tree.x, y: tree.y, radius: radius, z: z)) }
      let bounds = Self.forestTreeProjectedBounds(tree, baseZ: z)
      shadows.append(Self.treeShadow(tree, bounds))
      return bounds }
    (raisedForest, forestIndex, forestShadowIndex) = (raised, .init(bounds: solids), .init(bounds: shadows))
    (self.occupancy, groundCover) = (occupancy, .init(occupancy))
    (puddleAnchors, layoutID) = (scape.roadNetwork.puddles(avoiding: chasm), scape.layoutID)
    (puddleInk, puddleIndex) = (puddleAnchors.map(CityWeatherFX.puddleInk), .init(bounds: puddleAnchors.map(\.projectedBounds)))
    let graph = navigation.finish(occupancy, depot: .init(scape: scape, placement: placement, occupancy: occupancy,
      bounds: land, valley: chasm, keepouts: golemKeepouts, terrain: terrain, forestIndex: forestIndex))
    pathGraph = graph
    airfield = AirfieldPaint(graph.depotRoutes, streets: scape.roadNetwork, terrain: terrain, occupancy: occupancy)
    // Graph compaction retains loops in candidate order. Never allocate a crew
    // to a clearing cut off from the mainland by the river or an impassable ridge.
    var connected = graph.campLoops.makeIterator(), loop = connected.next()
    self.campgrounds = campgrounds.filter { camp in
      guard let first = loop?.first, graph.nodes[first].point.cityDistance(camp.center) < Self.campClearingRadius else { return false }
      loop = connected.next()
      return true }
    var slab = ground.boundingRect
    slab.size.height += CityTerrainField.cutDepth * IsoProjection.fz
    if let rim = canyon?.rim { slab = slab.union(rim.cityBox(CanyonTerrain.riverbedZ, 0).projectedBounds) }
    projectedGroundBounds = slab.union(terrain.projectedBounds)
    // Fit the machines and their guardian. River, bay and countryside run on past the edge of the panel.
    framedWorldBounds = canyon == nil ? framedPlots.union(meadow.citySurface().boundingRect) : framedPlots.union(CityVoxelTitan.resting.worldBox(at: titan).projectedBounds)
    (propIndex, propShadowIndex) = (.init(bounds: placement.props.map(Self.propProjectedBounds)), .init(bounds: placement.props.map(Self.propShadowBounds))) }
  func matchesFramedScape(_ scape: CityScape) -> Bool { layoutID == scape.layoutID }
  func forestIndices(intersecting rect: CGRect) -> [Int] { forestIndex.indices(intersecting: rect) }
  func forestSurfaceZ(_ tree: Tree) -> CGFloat { raisedForest[CityFootKey(tree.worldFoot)]?.z ?? 0 }
  func forestShadowReceiver(_ tree: Tree) -> Path? { raisedForest[CityFootKey(tree.worldFoot)]?.receiver }
  func forestShadowIndices(intersecting rect: CGRect) -> [Int] { forestShadowIndex.indices(intersecting: rect) }
  func propIndices(intersecting rect: CGRect) -> [Int] { propIndex.indices(intersecting: rect) }
  func propShadowIndices(intersecting rect: CGRect) -> [Int] { propShadowIndex.indices(intersecting: rect) }
  static func forestTreeProjectedBounds(_ tree: Tree, baseZ: CGFloat = 0) -> CGRect { CityVoxelTree.model(for: tree).visualBounds(tree, baseZ: baseZ, includeWind: true).cityInset(-8) }
  static func forestTreeShadowBounds(_ tree: Tree, baseZ: CGFloat = 0) -> CGRect { treeShadow(tree, forestTreeProjectedBounds(tree, baseZ: baseZ)) }
  private static func treeShadow(_ tree: Tree, _ bounds: CGRect) -> CGRect {
    let foot = IsoProjection.project(tree.x, tree.y, 0), voxel = CityVoxelTree.model(for: tree).visualBounds(tree, includeWind: true)
    let shadow = CityLighting.castShadowMargin(height: voxel.height / IsoProjection.fz)
    return bounds.union(CGRect(origin: foot, size: .zero).insetBy(dx: -shadow.width - 8, dy: -shadow.height - 8)) }
  static func propProjectedBounds(_ prop: CityPlacementPlan.Prop) -> CGRect { prop.worldBox.projectedBounds.cityInset(-12) }
  static func propShadowBounds(_ prop: CityPlacementPlan.Prop) -> CGRect { let shadow = CityLighting.castShadowMargin(height: prop.worldBox.maxZ)
    return propProjectedBounds(prop).insetBy(dx: -shadow.width, dy: -shadow.height) }
  struct GroundCover { let parcels, woodland: ProjectedCullIndex
    init(_ occupancy: WorldSpace.Statics) { let blockers: Set<WorldSpace.Statics.Tag> = [
        .road, .avenue, .bridge, .plotCore, .building, .campground, .campClearing, .terrain, .parkingLot, .parkingDriveway,]
      let footprints = occupancy.footprints, parcels = footprints.compactMap { blockers.contains($0.tag) ? $0.rect : nil }
      self.parcels = .init(bounds: parcels, cellSize: 16)
      woodland = .init(bounds: footprints.compactMap { $0.tag == .woodland ? $0.rect : nil }, cellSize: 16) } }
  struct ProjectedCullIndex: Sendable { private let extent: CGRect, x, y: CityCellAxis, buckets: [[Int]], starts: [SIMD2<Int>]
    let bounds: [CGRect]
    init(bounds: [CGRect], cellSize: CGFloat = 32) { (self.bounds, extent) = (bounds, bounds.reduce(CGRect.null) { $0.union($1) })
      let pitch = max(8, cellSize)
      (x, y) = (.init(extent.minX, extent.isNull ? 0 : extent.width, minimum: pitch), .init(extent.minY, extent.isNull ? 0 : extent.height, minimum: pitch))
      var bins = [[Int]](repeating: [], count: x.count * y.count), starts = [SIMD2<Int>](repeating: .zero, count: bounds.count)
      for (i, r) in bounds.enumerated() where !r.isNull { let first = SIMD2(x.cell(r.minX), y.cell(r.minY)), last = SIMD2(x.cell(r.maxX), y.cell(r.maxY))
        starts[i] = first
        for row in first.y...last.y { for col in first.x...last.x { bins[row * x.count + col].append(i) } } }
      (buckets, self.starts) = (bins, starts) }
    // Only the first common cell owns a hit. No visited set, even for early-out tests.
    private func visit(_ rect: CGRect, _ matches: (Int) -> Bool) -> Bool { let r = rect.intersection(extent)
      guard !r.isNull else { return false }
      return visitCells(r.minX, r.minY, r.maxX, r.maxY, matches) }
    fileprivate func visitCells(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ matches: (Int) -> Bool) -> Bool {
      let left = x.cell(x0), top = y.cell(y0), right = x.cell(x1), bottom = y.cell(y1)
      if left == right, top == bottom { return buckets[top * x.count + left].contains(where: matches) }
      for row in top...bottom { for col in left...right {
        for i in buckets[row * x.count + col] { let start = starts[i]
          if max(start.x, left) == col, max(start.y, top) == row, matches(i) { return true } } } }
      return false }
    func indices(intersecting rect: CGRect) -> [Int] { if rect.contains(extent) { return bounds.indices.filter { !bounds[$0].isNull } }
      var hits: [Int] = []
      _ = visit(rect) { if bounds[$0].intersects(rect) { hits.append($0) }
        return false }
      hits.sort()
      return hits }
    func intersectsAny(_ rect: CGRect) -> Bool { visit(rect) { bounds[$0].intersects(rect) } }
    func firstOverlap(_ rect: CGRect) -> CGRect? { var first = Int.max
      _ = visit(rect) { index in if index < first, bounds[index].intersects(rect) { first = index }
        return first == 0 }
      return first == Int.max ? nil : bounds[first] }
    func encloses(_ rect: CGRect) -> Bool { extent.contains(rect) && visit(rect) { bounds[$0].contains(rect) } }
    func encloses(_ point: CGPoint) -> Bool { extent.contains(point) && buckets[y.cell(point.y) * x.count + x.cell(point.x)].contains { bounds[$0].contains(point) } }
  }
  static func roadCondition(_ scape: CityScape, _ roadFrontages: CityRoadFrontages, _ puddleAnchors: [CityRoadNetwork.Puddle], _ puddleInk: [CityWeatherFX.PuddleInk],
                            _ wear: [String: Wear], _ reclaimedPlots: Set<String>, _ previous: WorldSpace.Closures?) -> CityRoadCondition? {
    guard !wear.isEmpty || !reclaimedPlots.isEmpty else { return nil }
    let frontageWear = roadFrontages.wear(wear), lamps = roadFrontages.lampWear(wear, roads: frontageWear)
    let paint = makeRoadPaint(scape: scape, frontages: roadFrontages, frontageWear: frontageWear), asphalt = pavedPath(paint, valley: scape.worldLayout.valley)
    var puddles: [CityRoadNetwork.Puddle] = [], ink: [CityWeatherFX.PuddleInk] = []
    for i in puddleAnchors.indices where asphalt.contains(puddleAnchors[i].projected) { puddles.append(puddleAnchors[i]); ink.append(puddleInk[i]) }
    let current = roadFrontages.closures(wear: frontageWear)
    let closures = previous.flatMap { $0 == current ? $0 : nil } ?? current
    return CityRoadCondition(paint: paint, lamps: lamps, asphalt: asphalt, puddles: puddles, puddleInk: ink, puddleIndex: .init(bounds: puddles.map(\.projectedBounds)),
      closures: closures, inactivePropSurfaces: roadFrontages.inactivePropSurfaces(wear: frontageWear, reclaimedPlots: reclaimedPlots), frontageWear: frontageWear) }
  private static func pavedPath(_ paint: [RoadPaintBatch], valley: CityBay?) -> Path { var path = Path()
    for batch in paint where !batch.wear.shellLost && batch.visible(above: valley) { path.addPath(batch.paint.asphalt) }
    return path }
  private static func makeRoadPaint(scape: CityScape, frontages: CityRoadFrontages, frontageWear: [Wear] = []) -> [RoadPaintBatch] {
    struct Style: Hashable { let layer: CityRoadNetwork.Layer, wear: Wear }
    let network = scape.roadNetwork, spans = frontages.spans
    var paint = Dictionary(uniqueKeysWithValues: Road.Layer.allCases.map { (Style(layer: $0, wear: 0), RoadPaint()) })
    func add(_ corners: [CGPoint], _ path: inout Path) { path.cityFill(corners.map(\.cityProjection)) }
    let country = network.segments.lazy.filter { $0.layer == .country }
    if let first = country.first { var layer = RoadPaint()
      let start = CityBridge.approach.first.map(CGPoint.init(city:))
      for segment in country { let axis = RoadAxis(segment), half = segment.half, trim = segment.a == start ? Road.countryTurnaround : 0
        axis.tile(0, axis.length, half, -half, &layer.asphalt)
        axis.tile(trim, axis.length, 0.08, -0.08, &layer.goldSolid) }
      for sample in CityBridge.approach.dropFirst().dropLast() { func joint(_ radius: CGFloat) -> [CGPoint] { (0..<24).map {
        let angle = -2 * CGFloat.pi * CGFloat($0) / 24
        return CGPoint(x: sample.0 + radius * cos(angle), y: sample.1 + radius * sin(angle)) } }
        add(joint(first.half), &layer.asphalt)
        CityPixelGrid.native.addPolygon(&layer.goldSolid, joint(0.08).map(\.cityProjection)) }
      paint[Style(layer: .country, wear: 0)] = layer }
    let curb = Road.curbWidth, count = min(spans.count, frontageWear.count)
    // Spans are already in road and station order. Merge equal-wear runs without reindexing.
    var cursor = 0
    for (index, road) in network.segments.enumerated() where road.layer != .country { var gaps = network.markingGaps(on: road)
      for lot in scape.parkingLots where road.distance(lot.roadAccess) < 0.0001 { let station = road.station(lot.roadAccess)
        gaps.append((station - 1.7)...(station + 1.7)) }
      let first = network.capExtension(of: road, atStart: true), last = network.capExtension(of: road, atStart: false)
      func emit(_ a: CGPoint, _ b: CGPoint, _ wear: Wear) { let axis = RoadAxis(road.slice(a, b)), style = Style(layer: road.layer, wear: wear)
        func start(_ pad: CGFloat) -> CGFloat { a == road.a ? first + pad : 0 }
        func end(_ pad: CGFloat) -> CGFloat { b == road.b ? last + pad : 0 }
        func strip(_ pad: CGFloat, _ path: inout Path) { let w = road.half + pad
          axis.tile(-start(pad), axis.length + end(pad), w, -w, &path) }
        func append(to batch: inout RoadPaint) { if wear < 0.25, road.hasSidewalks {
            strip(road.sidewalk, &batch.sidewalk)
            strip(curb, &batch.curb)
            strip(curb * 0.42, &batch.curbLip)
            axis.joints(start(road.sidewalk), end(road.sidewalk), &batch.sidewalkJoints) }
          if !wear.shellLost { strip(0, &batch.asphalt) }
          if wear < 0.25, road.half >= CityRoadNetwork.crosswalkMinimumHalfWidth { axis.markings(gaps, &batch) }
          if wear > 0 { axis.wear(wear, &batch) } }
        append(to: &paint[style, default: RoadPaint()]) }
      guard cursor < count, spans[cursor].road == index else { emit(road.a, road.b, 0)
        continue }
      while cursor < count, spans[cursor].road == index { let start = spans[cursor].segment.a, wear = frontageWear[cursor]
        repeat { cursor += 1 } while cursor < count && spans[cursor].road == index && frontageWear[cursor] == wear
        emit(start, spans[cursor - 1].segment.b, wear) } }
    func markingWear(_ owner: Int) -> Wear { owner < count ? frontageWear[owner] : 0 }
    for (crosswalk, owner) in zip(network.crosswalks, frontages.crosswalkSpans) { let wear = markingWear(owner)
      guard wear < 0.25 else { continue }
      let pitch: CGFloat = 0.6, bar: CGFloat = 0.3, span = crosswalk.roadHalf * 2 - 0.4, count = Int((span + pitch - bar) / pitch), first = -CGFloat(count - 1) * pitch / 2
      let style = Style(layer: .city, wear: wear)
      for i in 0..<max(0, count) { let stripe = crosswalk.stripe(at: first + CGFloat(i) * pitch, width: bar)
        add(stripe.cityCorners, &paint[style, default: RoadPaint()].zebra) } }
    for (approach, owner) in zip(scape.trafficControl.approaches, frontages.stopSpans) { let wear = markingWear(owner)
      guard wear < 0.25 else { continue }
      add(approach.bar.cityCorners, &paint[Style(layer: .city, wear: wear), default: RoadPaint()].stopBars) }
    return Road.Layer.allCases.flatMap { layer in
      paint.keys.filter { $0.layer == layer }.sorted { $0.wear > $1.wear }.map { style in
        RoadPaintBatch(layer: layer, wear: style.wear, paint: paint[style]!) }
  } }
  private struct RoadAxis { let road: CityRoadNetwork.Segment, axis: CGVector, length: CGFloat
    var origin: CGFloat { road.a.x * axis.dx + road.a.y * axis.dy }
    init(_ road: CityRoadNetwork.Segment) { let d = road.a.cityDistance(road.b)
      (self.road, length, axis) = (road, d, CGVector(dx: (road.b.x - road.a.x) / d, dy: (road.b.y - road.a.y) / d)) }
    func roadPoint(_ u: CGFloat, _ v: CGFloat) -> CGPoint { (u == length ? road.b : road.a.cityShift(axis, u)).cityShift(axis.cityNormal, v).cityProjection }
    func tile(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat, _ path: inout Path) { path.cityQuad(roadPoint(a, c), roadPoint(b, c), roadPoint(b, d), roadPoint(a, d)) }
    func joints(_ start: CGFloat, _ end: CGFloat, _ path: inout Path) {
      let inner = road.half + Road.curbWidth, grid = CityPixelGrid.native
      for station in Int(ceil(origin - start))..<Int(ceil(origin + length + end)) {
        for side: CGFloat in [1, -1] { let u = CGFloat(station) - origin
          grid.addLine(&path, from: roadPoint(u, side * inner), to: roadPoint(u, side * road.verge), cells: 2)
          let seed = station &* 73_856_093 ^ Int(side * inner * 64) &* 19_349_663
          if seed & 3 == 0 { let v = side * (inner + 0.15 + CGFloat((seed >> 7) & 7) * 0.03)
            grid.addLine(&path, from: roadPoint(u, v), to: roadPoint(min(u + 0.12, length + end), v + 0.05), cells: 2) } } } }
    // Anchor dash phases to world space rather than each condition boundary.
    func markings(_ gaps: [ClosedRange<CGFloat>], _ paint: inout RoadPaint) { guard length > 1.6 else { return }
      let lo = origin + 0.5, hi = origin + length - 0.5
      func line(_ from: CGFloat, _ to: CGFloat, _ offset: CGFloat, _ width: CGFloat, _ path: inout Path) {
        tile(from - origin, to - origin, offset + width / 2, offset - width / 2, &path) }
      func dashes(_ length: CGFloat, width: CGFloat, offset: CGFloat = 0, _ path: inout Path) { let period: CGFloat = 2
        var start = (lo / period).rounded(.up) * period
        while start + length <= hi { let end = start + length
          if !gaps.contains(where: { $0.lowerBound < end && $0.upperBound > start }) { line(start, end, -offset, width, &path)
            if offset != 0 { line(start, end, offset, width, &path) } }
          start += period } }
      if road.marking == .boulevard { var start = lo
        for gap in gaps.sorted(by: { $0.lowerBound < $1.lowerBound }) where gap.upperBound > lo && gap.lowerBound < hi {
          if gap.lowerBound - start > 0.4 { line(start, gap.lowerBound, 0, 0.22, &paint.goldSolid) }
          start = max(start, gap.upperBound) }
        if hi - start > 0.4 { line(start, hi, 0, 0.22, &paint.goldSolid) }
        dashes(1.2, width: 2 * (Road.boulevardPaintHalfWidth - 0.16), offset: 0.16, &paint.goldDashes)
      } else { dashes(0.9, width: 0.10, &paint.streetDashes) }
      let lane = Road.rightLaneBounds(half: road.half, marking: road.marking)
      if road.half - lane.upperBound >= 0.22 { dashes(0.72, width: 0.07, offset: lane.upperBound + 0.035, &paint.streetDashes) } }
    func wear(_ wear: Wear, _ paint: inout RoadPaint) {
      let weathering = CGFloat(Curve.ss(0, 0.45, wear)), growth = CGFloat(Curve.ss(0.18, 0.45, wear))
      let pitch: CGFloat = 0.57 + 2.6 * (1 - weathering), crossStation = road.a.x * axis.dy + road.a.y * axis.dx, sidewalk = road.sidewalk
      let first = Int((origin / pitch).rounded(.down)), last = Int(((origin + length) / pitch).rounded(.down))
      for i in first...last { let start = max(0, CGFloat(i) * pitch - origin), end = min(length, CGFloat(i + 1) * pitch - origin)
        guard end - start > 0.06 else { continue }
        let seed = i &* 73_856_093 ^ Int((crossStation * 64).rounded()) &* 19_349_663, sign: CGFloat = seed & 8 == 0 ? -1 : 1
        let grain = CGFloat((seed >> 4) & 7) / 7, center = start + (end - start) * (0.25 + 0.35 * grain), edge = road.half
        if !wear.shellLost { let opening = 0.115 * sqrt(weathering), steps = 3 + Int((4 * weathering).rounded())
          for j in 0..<steps { let along = center + CGFloat(j / 2) * opening * (grain > 0.5 ? 0.74 : -0.74), across = sign * (edge - CGFloat(j + 1) * opening * 1.6)
            if along >= start, along + opening < end { tile(along, along + opening, across - opening, across + opening, &paint.cracks)
              if j == 2, along + opening * 3 < end { tile(along + opening, along + opening * 3, across - opening / 2, across + opening / 2, &paint.cracks) } }
          }
          guard growth > grain * 0.9 else { continue }
          let stop = max(start, end - (0.11 + grain * 0.22))
          for side: CGFloat in [-1, 1] where stop > start { let buckle = (side == sign ? grain - 0.5 : 0.5 - grain) * 0.15, inner = side * (edge + min(0, buckle))
            func strip(_ width: CGFloat, _ path: inout Path) { let outer = side * (edge + width + buckle)
              tile(start, stop, min(inner, outer), max(inner, outer), &path) }
            strip(sidewalk, &paint.sidewalk)
            strip(0.135, &paint.curb) }
          if seed & 3 != 0 { let rubble = sign * (edge + grain * sidewalk)
            tile(start, min(end, start + 0.28), rubble - 0.19, rubble + 0.14, &paint.rubble) }
          let clump = sign * (edge - 0.12 + grain * sidewalk)
          tile(start, min(end, start + 0.22), clump - 0.11, clump + 0.11, &paint.weeds)
          tile(center, min(end, center + 0.14), clump - 0.22, clump - 0.10, &paint.weeds)
          } else { if wear.walkScale > 0 { let r = edge * (0.76 + grain * 0.21) * CGFloat(wear.walkScale)
            tile(start, end, -r, r, &paint.asphalt)
            for j in 0..<6 where seed & 3 == 0 { let across = sign * r * (0.93 - CGFloat(j) * 0.26)
              let shift = min(end - 0.04, center + CGFloat((seed >> j) & 3) * 0.04)
              tile(shift, min(end, shift + 0.10), across - 0.15, across + 0.15, &paint.cracks) }
            for side: CGFloat in [-1, 1] { let track = side * edge * (0.40 + grain * 0.09)
              tile(start, end, track - 0.11, track + 0.11, &paint.tracks) }
            if seed & 3 == 1 { let chip = sign * edge * grain * 0.83
              tile(center, min(end, center + 0.12), chip - 0.05, chip + 0.055, &paint.rubble) } }
          let curb = sign * (edge + 0.05 + grain * 0.28)
          if seed & (wear.footingsOnly ? 7 : 3) != 0 { tile(center, min(end, center + 0.10 + grain * 0.17), curb - 0.08, curb + 0.08, &paint.rubble) }
          if wear.footingsOnly || seed & 3 == 0 { let tufts = sign * edge * (grain - 0.35)
            tile(start, min(end, start + 0.22), tufts - 0.18, tufts + 0.18, &paint.weeds)
            tile(center, min(end, center + 0.15), curb - 0.14, curb + 0.09, &paint.weeds) } }
    } } }
  private static func forestHash(_ value: String) -> UInt { UInt(bitPattern: cityStableByteHash(value)) }
  private static func seededPoint(in rect: CGRect, hash: UInt) -> CGPoint {
    CGPoint(x: rect.minX + CGFloat(hash % 997) / 997 * rect.width, y: rect.minY + CGFloat((hash >> 10) % 991) / 991 * rect.height) }
  static func groundBounds(plots: [CityPlot], bay: CityBay?) -> CGRect { var bounds = plots.reduce(CityBridge.deck) { $0.union($1.footprint) }
    for line in [CityBridge.approach, CityScape.riverPolygon()] {
      for (x, y) in line { bounds = bounds.union(CGRect(x: x, y: y, width: 0, height: 0)) } }
    var ground = bounds.cityInset(-16)
    let civic = plots.filter(\.isCivic)
    if let bay {
      let home = CityVoxelTitan.resting.worldBox(at: CityVoxelTitan.center(in: ground, civicPlots: civic)).footprint.cityCenter
      return ground.union(bay.bounds.cityInset(-9)).union(CityVoxelGolemMeadow.footprint(center: home).cityInset(-7)) }
    let pivot = CityVoxelTitan.center(in: ground), home = CityVoxelTitan.resting.worldBox(at: pivot).footprint.cityCenter
    // A province without a canyon still needs room for the entire ward. On
    // short blocks a point-sized margin parked the guardian on the exit road.
    if civic.isEmpty {
      let clearance = CityScale.titanRadius + 10
      let height = ground.height
      for plot in plots where plot.x - clearance < home.x && plot.x + plot.w + clearance > home.x {
        ground.size.height = max(ground.height, height + ceil(plot.footprint.maxY + clearance - home.y)) }
    }
    return ground }
  static func renderBounds(for plot: CityPlot) -> CGRect {
    renderBounds(for: plot, roofs: plot.projectedRoofs, canyon: nil) }
  private static func renderBounds(for plot: CityPlot, roofs: CGRect, canyon: CanyonTerrain?) -> CGRect {
    let bounds = plot.screenBounds(roofs: roofs)
    guard plot.isCivic else { return bounds }
    let site = canyon?.landingSites[plot.id] ?? LandingSite(plot: plot)
    return site.sweptBounds.projectedBounds.union(bounds) } }

extension Locomotion {
  private static let chest = SIMD3<Float>(0, 0, 0.8)
  private func xy(_ p: SIMD3<Float>) -> SIMD2<Float> { .init(p.x, p.y) }
  private func pos(_ p: CGPoint, _ z: Float) -> SIMD3<Float> { .init(Float(p.x), Float(p.y), z) }
  private func unit(_ v: SIMD2<Float>) -> SIMD2<Float> { v / max(simd_length(v), 0.001) }
  private func distance(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { simd_length(xy(a - b)) }
  func standable(_ p: SIMD3<Float>, _ f: WorldField) -> Bool { dry(p, f) != nil }
  func displace(_ b: inout Body, _ field: WorldField, dt: Float, landed: WorldSpace? = nil, pace: Float? = nil) {
    let mode = b.kind.trait
    var cleared = b.prev, dryFoot: SIMD3<Float>?
    defer {
      // The slide and vehicle escape are part of this tick's travel, even on early returns.
      let d = b.p - b.prev, length = simd_length(d), budget = mode.vmax * dt
      if length > budget { b.p = b.prev + d * (budget / length) }
      // A final slide or a clamped step can cut a corner at a different height.
      if b.p != b.prev, occupancy.entersGiant(b.prev, b.p, radius: mode.radius)
         || b.p != cleared && (!walkable(from: b.prev, to: b.p, field: field)
            || occupancy.visitHulls(near: b.p, radius: mode.radius) { hull, _ in
              hull.push(b.p, radius: mode.radius - 0.002) != b.p && hull.push(b.prev, radius: mode.radius - 0.002) == b.prev })
         || b.p.z != b.prev.z && dryFoot != b.p && !walkable(from: b.p, to: b.p, field: field) { b.p = b.prev }
      b.bend = nil }
    b.p = clearVehicleHulls(b.p, radius: mode.radius)
    if let first = sweep(b.prev, b.p, field, inset: CGFloat(b.kind.trait.radius), street: true) {
      let goal = b.p; b.p = b.prev; b.p = slide(&b, to: goal, field, street: true, firstHit: first) }
    else { cleared = b.p }
    if b.p.z < b.prev.z {
      if !walkable(from: b.p, to: b.p, field: field) { b.p = b.prev }
      else { dryFoot = b.p } }
    let here = SIMD2(b.p.x, b.p.y), previous = SIMD2(b.prev.x, b.prev.y)
    // A previously resolved neighbour cannot move again this tick. Apply
    // the whole pair correction on our side instead of splitting it twice.
    let current = landed?.separation(&b, dt: dt) ?? .zero
    let separation = current == .zero ? occupancy.separation(&b, dt: dt) : current * 2
    var displacement = here - previous + separation * dt
    for foot in planted { let d = previous - SIMD2(Float(foot.x), Float(foot.y)), distance = simd_length(d)
      let warning = Float(CityScale.kaijuRadius)
      guard distance < warning else { continue }
      let n = distance > 0.0001 ? d / distance : SIMD2<Float>(1, 0)
      displacement = n * max(CityScale.footRadius + mode.radius - distance, 6 * dt * (1 - distance / warning)); b.panic = 2 }
    // Separation consumes the walker's stride, not an extra sprint on top of it.
    // Vehicle escape and panic still get the full physical speed budget.
    let speed = b.panic > 0 ? mode.vmax : min(mode.vmax, pace ?? mode.vmax)
    let delta = previous + Self.limit(displacement, speed * dt) - here
    // Keep resolving contact down to the same sub-millimetre precision as
    // the hull checks, rather than leaving a stationary pair interpenetrating.
    guard simd_length_squared(delta) > 0.00025 * 0.00025 else { return }
    let start = b.p
    func trial(_ offset: SIMD2<Float>) -> SIMD3<Float>? {
      guard let end = dry(start + SIMD3(offset.x, offset.y, 0), field),
            abs(end.z - start.z) <= mode.stepH, walkable(from: start, to: end, field: field) else { return nil }
      dryFoot = end
      return end }
    if let end = trial(delta) { b.p = end; return }
    // At a curb, cliff or wall retain the free component. For a head-on squeeze
    // the normal is entirely blocked; opposing pushes then slide opposite ways.
    let x = SIMD2<Float>(delta.x, 0), y = SIMD2<Float>(0, delta.y)
    if abs(delta.x) > 0.001 && abs(delta.y) > 0.001 {
      let alongX = abs(delta.x) >= abs(delta.y)
      if let end = trial(alongX ? x : y) ?? trial(alongX ? y : x) { b.p = end; return }
    }
    let tangent = SIMD2(-delta.y, delta.x)
    if let end = trial(tangent) ?? trial(-tangent) { b.p = end } }
  private func dry(_ p: SIMD3<Float>, _ f: WorldField, _ r: CGRect? = nil) -> SIMD3<Float>? {
    guard r?.contains(CGPoint(city: p)) != false else { return nil }
    let (z, surface, _) = support(p, f), q = SIMD3(p.x, p.y, z)
    return surface == .ground && sweep(q, q, f) == nil ? q : nil }
  private func berth(_ p: SIMD3<Float>, _ f: WorldField, _ r: CGRect?) -> SIMD3<Float>? { if let q = dry(p, f, r) { return q }
    for d in [Float(0.45), 0.75, 1.5, 3, 6] { for y in [-d, 0, d] { for x in [-d, 0, d] where x != 0 || y != 0 {
      if let q = dry(p + SIMD3(x, y, 0), f, r) { return q } } } }
    if let r { return f.cells(in: r).lazy.compactMap { dry(pos(f.center($0), p.z), f, r) }
      .min { simd_length_squared($0 - p) < simd_length_squared($1 - p) } }
    return nil }
  static let householdSize = 18
  mutating func seedHomes(_ households: [UInt16: Int]?, field f: WorldField) {
    // Detached worlds use one full-strength outbreak (14 infected, one runner)
    // and up to three spill residents per plot. Live worlds supply their budget.
    var next = CityIdentity.sheltered.id(0)
    for ord in f.plotRects.indices.dropFirst() {
      let key = UInt16(ord), count = households.map { $0[key] ?? 0 } ?? Self.householdSize
      guard count > 0 else { continue }
      let end = next + UInt32(count)
      precondition(CityIdentity.sheltered.contains(end - 1))
      table.homes[key] = next..<end; next = end } }
  private mutating func emerge(_ ord: UInt16, as kind: Kind, at p: SIMD3<Float>, step: Int, camp: Int = -1) {
    let ids = table.homes[ord]!, id = ids.lowerBound
    table.homes[ord] = id + 1 == ids.upperBound ? nil : (id + 1)..<ids.upperBound
    var b = Body(id: id, kind: .civilian, plot: ord, p: p, hp: Kind.civilian.health)
    b.lifeAge = Double(step) * WorldClock.dt; b.camp = camp
    // The index cases turn indoors before emerging; runners keep their existing load.
    if kind == .zombie { b.viralLoad = 1 }
    b.kind = kind; bodies.append(b) }
  mutating func residents(_ ord: UInt16, at p: CGPoint, count: Int, camp: Int = -1, field f: WorldField, step: Int = 0) {
    let n = min(count, table.homes[ord]?.count ?? 0)
    guard n > 0 else { return }
    let r = camp < 0 ? f.plotRects[Int(ord)] : nil
    for j in 0..<n { let a = Float(j) * 2.399963, d = sqrt(Float(j)) * 0.61
      if let q = berth(pos(p, 0) + SIMD3(cos(a) * d, sin(a) * d, 0), f, r) { emerge(ord, as: .runner, at: q, step: step, camp: camp) } } }
  mutating func standDown(_ ord: UInt16) {
    spawned[ord] = nil; spawnedAt[ord] = nil
    // Nothing is killed by a clock (W37 §11.3): standing down only evacuates.
    // The infected cannot walk out through the evacuation; responders still have to clear them.
    for i in bodies.indices where bodies[i].plot == ord && bodies[i].kind == .runner && bodies[i].turn < 0 && bodies[i].hp > 0 && bodies[i].surface != .water && !bodies[i].evacuating {
      bodies[i].evacuating = true; bodies[i].aim = nil } }
  mutating func outbreak(_ ord: UInt16, strength: Double, field: WorldField, step: Int) {
    standDown(ord)
    guard strength > 0, ord > 0 else { return }
    let housed = table.homes[ord]?.count ?? 0
    guard housed > 0 else { spawned[ord] = 0; spawnedAt[ord] = step; return }
    let count = max(1, Int(min(Double(housed), ceil(14 * (log1p(strength) / log(2))))))
    let r = field.plotRects[Int(ord)], z = Float(field.plotZ[Int(ord)])
    guard let center = berth(pos(CGPoint(x: r.midX, y: max(r.midY, r.maxY - 3)), z), field, r) else { return }
    var rng = SplitMix64(state: UInt64(step) ^ UInt64(ord)), n = 0
    for i in 0..<(count * 5) where n < count { let angle = Float(i) * 2.399963 + Float(rng.next() & 15) * 0.01, radius = sqrt(Float(i)) * 0.61
      guard let p = dry(center + SIMD3(cos(angle) * radius, sin(angle) * radius, 0), field, r) else { continue }
      emerge(ord, as: .zombie, at: p, step: step); n += 1 }
    for _ in n..<count { emerge(ord, as: .zombie, at: center, step: step) }
    spawned[ord] = count; spawnedAt[ord] = step
    if housed > count { emerge(ord, as: .runner, at: dry(center + SIMD3(0.45, 0.12, 0), field, r) ?? center, step: step) } }
  static func squad(_ role: CityResponse) -> [Kind] { if role == .military { return [.rifle, .rifle, .rifle, .heavy, .hazmat] }
    return role == .fire ? [.fireman, .fireman, .fireman] : role == .utility ? [.worker, .worker] : [] }
  func gate(_ c: Crew, _ f: WorldField, _ r: CGRect?) -> SIMD3<Float> {
    let stop = c.position(1), z = Float(f.plotZ[Int(f.ordinal[c.plot] ?? 0)])
    if let p = c.air?.stations.first { return pos(p, z) }
    guard let r else { return pos(stop, 0) }
    let pad = r.cityInset(min(1.3, min(r.width, r.height) / 4))
    return pos(CGPoint(x: stop.x.clamped(to: pad.minX...pad.maxX), y: stop.y.clamped(to: pad.minY...pad.maxY)), z) }
  // The same tailboard geometry governs dismounting, material pickup and boarding.
  func serviceDock(_ c: Crew, member: Int, field f: WorldField) -> SIMD3<Float>? {
    guard let hull = c.groundHull(1) else { return nil }
    let middle: CGFloat = c.role == .military ? 2 : c.role == .fire ? 1 : 0.5
    let tail = hull.center.cityShift(hull.heading, -(hull.style.length / 2 + 0.62))
    let p = pos(tail.cityShift(hull.heading.cityNormal, (CGFloat(member) - middle) * 0.67), hull.z)
    func open(_ q: SIMD3<Float>) -> Bool {
      walkable(from: q, to: q, field: f) && hull.push(q, radius: 0.32) == q &&
        !occupancy.visitHulls(near: q, radius: 0.32) { other, _ in other.push(q, radius: 0.32) != q } }
    if let q = dry(p, f), open(q) { return q }
    for d in Self.berthDirections {
      if let q = dry(p + d * 0.85, f), open(q) { return q }
    }
    return nil }
  /// Where a crew member climbs in. The tailboard comes first; once the truck is ready to leave, any reachable door will do.
  private func boardingDoor(_ c: Crew, _ b: Body, field f: WorldField, now: Double) -> SIMD3<Float>? {
    let dock = serviceDock(c, member: b.member, field: f)
    guard c.phase == .returning, now - c.since >= 4, let hull = c.groundHull(1) else { return dock }
    let radius = b.kind.trait.radius, side = hull.heading.cityNormal
    // Boxed in against their own truck, they climb in where they stand.
    if hull.push(b.p, radius: radius + 0.4) != b.p { return b.p }
    let length = hull.style.length / 2 + 0.62, width = hull.style.width / 2 + 0.42
    var best = dock, score = Float.infinity
    func consider(_ q: SIMD3<Float>) {
      let blocked = sweep(b.p, q, f, street: b.followsStreet) != nil || occupancy.visitHulls(
        near: (b.p + q) * 0.5, radius: distance(b.p, q) * 0.5 + radius) { other, _ in other.crosses(b.p, q, radius: radius) }
      let rank = distance(b.p, q) + (blocked ? 20 : 0)
      if rank < score { (best, score) = (q, rank) } }
    if let dock { consider(dock) }
    for (x, y) in [(-0.3, 1), (0.3, 1), (-0.3, -1), (0.3, -1), (1, 0), (-1, 0)] as [(CGFloat, CGFloat)] {
      let door = hull.center.cityShift(hull.heading, x * length).cityShift(side, y * width)
      guard let q = dry(pos(door, hull.z), f), walkable(from: q, to: q, field: f),
            !occupancy.visitHulls(near: q, radius: radius, { other, _ in other.push(q, radius: radius) != q }) else { continue }
      consider(q) }
    return best }
  func utilityStance(_ cell: Int, from origin: CGPoint, member: Int = 0, field f: WorldField) -> SIMD3<Float>? {
    let center = f.center(cell), p = pos(center, Float(f.plotZ[Int(f.plot[cell])]))
    let u = unit(xy(p - pos(origin, 0))), side: Float = member.isMultiple(of: 2) ? -1 : 1
    let lateral = SIMD3(-u.y, u.x, 0) * side
    func open(_ point: SIMD3<Float>) -> SIMD3<Float>? {
      guard let q = dry(point, f), walkable(from: q, to: q, field: f) else { return nil }
      return q
    }
    if let q = open(p + lateral * 0.42) { return q }
    for radius in [Float(0.48), 0.84] {
      for d in Self.berthDirections where simd_dot(d, lateral) >= 0 {
        if let q = open(p + d * radius) { return q }
      }
      for d in Self.berthDirections where simd_dot(d, lateral) < 0 {
        if let q = open(p + d * radius) { return q }
      }
    }
    return open(p) }
  private func station(_ p: SIMD3<Float>, center: SIMD3<Float>, member: Int) -> SIMD3<Float> {
    let u = unit(xy(center - p)), side = Float(member == 0 ? 0 : member.isMultiple(of: 2) ? (member + 1) / 2 : -(member + 1) / 2)
    return p + SIMD3(-u.y, u.x, 0) * (side * 0.78) - SIMD3(u.x, u.y, 0) * (member < 3 ? 0 : 0.7) }
  func steer(_ b: Body, to p: SIMD3<Float>, speed: Float, _ f: WorldField, _ r: CGRect? = nil) -> SIMD2<Float> {
    let delta = xy(p - b.p), length = simd_length(delta)
    guard length > 0.001 else { return .zero }
    let dir = delta / length, side = SIMD2(-dir.y, dir.x) * (b.id.isMultiple(of: 2) ? 1 : -1)
    for k in 0..<5 {
      let v = switch k { case 0: dir; case 1: (dir + side) * 0.7071068; case 2: (dir - side) * 0.7071068; case 3: side; default: -side }
      let q = b.p + SIMD3(v.x, v.y, 0) * min(0.55, length), floor = support(q, f)
      if k == 0, b.kind == .zombie, floor.surface != .air { return dir * min(speed, length / Self.dt) }
      if b.tactic == .kite && b.plot != 0 && !f.perimeterRects[Int(b.plot)].contains(CGPoint(city: q)) { continue }
      if floor.surface == .ground, floor.z >= b.p.z - b.kind.trait.stepH, r?.contains(CGPoint(city: q)) != false,
         sweep(b.p, q, f, inset: CGFloat(b.kind.trait.radius), street: b.followsStreet) == nil {
        return v * min(speed, length / Self.dt) } }
    return .zero }
  private func exit(_ b: Body, _ f: WorldField) -> SIMD3<Float>? {
    // A blast can transfer a passerby on a public road: plot zero has no
    // perimeter. Seek a physical, reachable sidewalk instead of seeking
    // CGRect.null forever in front of an emergency vehicle.
    if b.plot == 0, let graph = f.pathGraph {
      let p = CGPoint(city: b.p)
      guard let i = graph.nearestNode(to: p, within: f.cell * 6, nearFirst: true, where: { n in
        guard n.kind == .sidewalk || n.kind == .apron, n.deckOrd == 0,
              graph.permits(p, n.point, exiting: true), let q = dry(pos(n.point, b.p.z), f),
              walkable(from: b.p, to: q, field: f) else { return false }
        return !occupancy.visitHulls(near: q, radius: b.kind.trait.radius) { hull, _ in
          hull.push(q, radius: b.kind.trait.radius) != q
        }
      }) else { return nil }
      return dry(pos(graph.nodes[i].point, b.p.z), f)
    }
    let ord = Int(b.plot), r = (f.islandOrd[ord] ? f.plotRects[ord] : f.perimeterRects[ord]).cityInset(0.5)
    guard !r.isEmpty else { return nil }
    let p = CGPoint(city: b.p), x = p.x.clamped(to: r.minX...r.maxX), y = p.y.clamped(to: r.minY...r.maxY)
    return [CGPoint(x: x, y: r.minY), .init(x: x, y: r.maxY), .init(x: r.minX, y: y), .init(x: r.maxX, y: y)]
      .lazy.compactMap { dry(pos($0, b.p.z), f) }.min { distance($0, b.p) < distance($1, b.p) } }
  private mutating func serviceMove(_ b: inout Body, to p: SIMD3<Float>, _ f: WorldField, _ r: CGRect?, _ step: Int, speed: Float = 3.2) -> SIMD2<Float> {
    b.ctl = .seek(p)
    if b.service.destination != p { b.service.assign(p); b.route.removeAll(keepingCapacity: true); b.reroute = step }
    let radius = b.kind.trait.radius
    // Use the same oriented hulls as the contact solver. A tailboard approached
    // from the cab side requires a walk around the vehicle, not a straight seek.
    func blocked(_ a: SIMD3<Float>, _ z: SIMD3<Float>) -> Bool {
      if sweep(a, z, f, street: b.followsStreet) != nil { return true }
      return occupancy.visitHulls(near: (a + z) * 0.5, radius: distance(a, z) * 0.5 + radius) { hull, _ in
        hull.crosses(a, z, radius: radius) } }
    // Two responders sharing a corner can balance their separation against
    // steering just outside the old point-arrival tolerance. Once the body
    // reaches the corner and can see the next leg, walk through it.
    while let last = b.route.last, distance(last, b.p) <= radius {
      let next = b.route.dropLast().last ?? p
      guard !blocked(b.p, next) else { break }
      b.route.removeLast()
    }
    if let last = b.route.last, blocked(b.p, last) { b.route.removeAll(keepingCapacity: true); b.reroute = step }
    if b.route.isEmpty, step >= b.reroute, blocked(b.p, p) { guard plans.admit(b.id) else { return .zero }
      let start = b.p, bounds = b.kind.crew && !barriers.isEmpty ? f.perimeterRects[Int(b.plot)] : .null
      let search = CGRect.citySpan(CGPoint(city: start), CGPoint(city: p)).union(bounds).cityInset(-6)
      var nodes = [start, p]
      func corners(_ box: CityWorldBox) { for q in box.footprint.cityInset(-0.42).cityCorners {
        if let n = dry(pos(q, start.z), f, r) { nodes.append(n) } } }
      _ = occupancy.visitHulls(near: (start + p) * 0.5, radius: distance(start, p) * 0.5 + 3) { hull, _ in
        let u = hull.heading, v = u.cityNormal, margin = CGFloat(radius) + 0.18
        for fore: CGFloat in [-1, 1] { for side: CGFloat in [-1, 1] {
          let corner = hull.center.cityShift(u, fore * (hull.style.length / 2 + margin)).cityShift(v, side * (hull.style.width / 2 + margin))
          if let q = dry(pos(corner, start.z), f, r) { nodes.append(q) } } }
        return false }
      if b.followsStreet {
        f.streetSolids.visit(search) { site in
          if site.rect.intersects(search) { corners(site.districtBox) }
          return false
        }
      }
      for pier in gatePiers where pier.intersects(search) { corners(pier.cityBox(0, 2.6)) }
      nearby(search) { _, box in corners(box) }; nearbyBarrier(search, f) { i, box in
        let mask = f.barrierMask(barrierCell[i]); if mask != 3 && mask != 12 { corners(box) } }
      let indices = Array(nodes.indices)
      let tree = CityPathGraph.search(count: nodes.count, from: 0, neighbors: { _ in indices }, cost: { i, j in
        i != j && abs(nodes[i].z - nodes[j].z) <= b.kind.trait.stepH ? (j, CGFloat(distance(nodes[i], nodes[j]))) : nil
      }, estimate: { CGFloat(distance(nodes[$0], p)) }, goal: { $0 == 1 }, allowed: { !blocked(nodes[$0], nodes[$1]) })
      if tree.destination != nil { b.route = tree.ancestors(from: 1).dropLast().map { nodes[$0] } }; b.reroute = step + 8 }
    let next = b.route.last ?? p
    if !b.route.isEmpty, distance(next, b.p) <= b.kind.vmax * Self.dt { return (xy(next - b.p) / Self.dt - xy(b.v) * 0.4) / 0.6 }
    return steer(b, to: next, speed: min(speed, 3 * distance(b.p, p)), f, r) }
  private typealias WallWork = [Int: (damage: Int, body: UInt32, removing: Bool)]
  private mutating func build(_ b: inout Body, _ c: Crew, _ z: SiteState.Zone, _ f: WorldField, _ step: Int, _ work: inout WallWork) -> Bool {
    guard !z.blueprint.isEmpty, c.thermal == nil, c.air == nil, b.surface == .ground,
          b.kind == .worker ? z.strength == 0 : (b.kind == .heavy || b.kind == .hazmat) && z.strength > 0 &&
            !bodies.contains(where: { $0.kind == .zombie && $0.hp > 0 && $0.surface != .water && distance(b.p, $0.p) <= 5 }) else { return false }
    let phase = z.phase(b.plot, f, self), removing = phase == .cleared
    if phase == .sweeping && b.kind == .hazmat { return false }
    let center = pos(b.plot == 0 ? f.center(c.target) : f.perimeterRects[Int(b.plot)].cityCenter, b.p.z)
    let hull = c.groundHull(1)
    var best = Int.max, score: Float = 0, goal = b.p, checkpoint = false
    for i in z.blueprint where removing ? f.sealed[i] > 0 && f.barrierRefs[i] == 1 : f.sealed[i] < 255 {
      let p = pos(f.center(i), b.p.z)
      var risk = 0
      if !removing {
        _ = threats.contains(near: CGPoint(city: p), radius: 6) { j in
          if distance(p, pos(threats.positions[j], p.z)) <= 6 { risk += 1 }
          return false } }
      let rank = Float(1 + risk) * (f.flags[i] & WorldField.walled != 0 && f.sealed[i] < 200 ? 2 : 1) / (1 + distance(b.p, p))
      // A reservation closes the road first. A nearer occupied frontage
      // must not monopolize both builders while the gate remains open.
      let gate = b.kind == .worker && f.flags[i] & WorldField.road != 0
      guard gate != checkpoint ? gate : rank > score || rank == score && i < best else { continue }
      if b.kind == .worker, !removing, !canBuild(i, f) { continue }
      // The outer diagonals clear both wall strips and leave room to wield a block.
      let outward = p - center, x: Float = outward.x < 0 ? -0.61 : 0.61, y: Float = outward.y < 0 ? -0.61 : 0.61
      for corner in 0..<4 {
        let shift = SIMD3(corner & 1 == 0 ? x : -x, corner & 2 == 0 ? y : -y, 0)
        guard removing || simd_dot(xy(outward), xy(shift)) >= 0,
              let q = dry(p + shift, f), b.kind != .worker || walkable(from: q, to: q, field: f),
              hull.map({ $0.push(q, radius: b.kind.trait.radius) == q }) != false else { continue }
        (best, score, goal, checkpoint) = (i, rank, q, gate)
        break
      }
    }
    guard best != Int.max else { return false }
    b.tactic = .build; b.aim = nil
    b.target = -1; if removing { b.load = 0 }
    let p = pos(f.center(best), b.p.z)
    if !removing && b.load == 0 {
      guard let dock = serviceDock(c, member: b.member, field: f) else { return true }
      goal = dock
      if simd_distance(goal, b.p) <= 0.6, walkable(from: b.p, to: goal, field: f) { b.load = 1; return true }
    } else if distance(p, b.p) <= 0.9, abs(b.p.z - goal.z) <= b.kind.trait.stepH,
              removing || simd_dot(xy(p - center), xy(b.p - p)) >= 0 && canBuild(best, f) {
      b.aim = p; work[best, default: (0, b.id, false)].damage += removing ? 128 : -64
      if removing { work[best]?.removing = true }; return true }
    b.desired = serviceMove(&b, to: goal, f, nil, step); return true }
  private mutating func bag(_ b: inout Body, _ f: WorldField, _ bounds: CGRect?, _ step: Int) -> Bool {
    var next: Int?, best = Float.infinity
    for i in bodies.indices where bodies[i].prone && bodies[i].plot == b.plot && bodies[i].load == 0 { if bodies[i].target == Int32(b.id) { next = i; break }
      let d = simd_distance_squared(bodies[i].p, b.p)
      if bodies[i].target < 0, d < best, abs(bodies[i].p.z - b.p.z) <= 0.5, dry(bodies[i].p, f, bounds) != nil { (next, best) = (i, d) } }
    guard let i = next else { return false }
    let p = bodies[i].p, id = Int32(bodies[i].id)
    if b.target != id || b.tactic != .bag { b.aim = nil }
    (b.tactic, b.load, b.target, bodies[i].target) = (.bag, 0, id, Int32(b.id))
    if simd_distance_squared(b.p, p) > 0.25 {
      b.aim = nil; b.desired = serviceMove(&b, to: p, f, bounds, step)
      if b.desired == .zero { (b.target, bodies[i].target) = (-1, -1); return false } } else if b.aim == nil { b.aim = p; b.cooldown = 7 }
    else if b.cooldown == 0 { b.aim = nil; b.load = 2; bodies[i].load = 2 }
    return true }
  mutating func orders(_ f: inout WorldField, crews: inout [Crew], zones: [String: SiteState.Zone], step: Int, seed: UInt64) {
    plans.begin(step)
    if table.seats.isEmpty { staff(crews) }
    var deployed: UInt64 = 0, recovering: UInt64 = 0, occupied = SIMD64<UInt8>.zero, leaving = false, indexedDocks = false
    let now = Double(step) * WorldClock.dt
    for i in table.active.indices where table.active[i].slot >= 0 {
      occupied[table.active[i].slot] |= 1 << table.active[i].member }
    for j in crews.indices where crews[j].deployed { let c = crews[j], squad = Self.squad(c.role)
      guard !squad.isEmpty, c.air.map({ !$0.extracting && $0.stations.count == squad.count }) ?? (c.phase == .working),
            c.role != .military || c.thermal != nil || (zones[c.plot]?.strength ?? 0) > 0 || recovers(c, f) else { continue }
      var missing = ((UInt8(1) << squad.count) - 1) & ~occupied[c.slot]
      if c.role != .military || c.thermal != nil || (zones[c.plot]?.strength ?? 0) > 0 { deployed |= 1 << c.slot }
      else {
        // The fight is over. Only the medics go back out, one bag per trip.
        recovering |= 1 << c.slot
        for (i, kind) in squad.enumerated() where kind != .hazmat { missing &= ~(1 << i) } }
      guard missing != 0, c.air == nil || !bodies.contains(where: { $0.slot == c.slot && $0.winching }) else { continue }
      let ord = f.ordinal[c.plot] ?? 0, r = f.islandOrd[Int(ord)] && c.role == .utility ? f.plotRects[Int(ord)] : nil
      // Routes just advanced, but the published index still describes the previous
      // segment. Sample tailboards against the same hulls as the ensuing body step.
      if c.air == nil && r == nil && !indexedDocks { indexFleet(crews); indexedDocks = true }
      let start = gate(c, f, r), center = pos(r?.cityCenter ?? f.center(c.target), start.z)
      while missing != 0 {
        let i = missing & c.deployedMask & 8 != 0 ? 3 : missing.trailingZeroBitCount, bit = UInt8(1) << i
        let replacement = c.deployedMask & bit != 0
        missing &= ~bit
        // Leave time to reach the pile, bag and return before the utility tour ends.
        guard !replacement || crews[j].reserve > 0 && (c.role != .utility || now - c.since < Crew.loadWindow) else { continue }
        if c.air != nil {
          guard disembark(c, member: i, as: squad[i], plot: ord, at: pos(c.position(1), c.body.p.z)) else { continue }
          bodies[bodies.count - 1].winching = true; crews[j].phase = .onScene; crews[j].air?.winch = now
        } else {
          let p: SIMD3<Float>
          if r == nil {
            guard let dock = serviceDock(c, member: i, field: f) else { continue }
            p = dock
          } else { p = replacement ? start : station(start, center: center, member: i) }
          // The tailboard can be boxed in by a second truck approaching at an angle.
          // Wait for a free dismount rather than ejecting the squad through its hull.
          let radius = squad[i].trait.radius
          func available(_ q: SIMD3<Float>) -> Bool {
            if crews.contains(where: { other in
              guard let hull = other.groundHull(1) else { return false }
              return hull.push(q, radius: radius) != q || other.groundHull(0)?.push(q, radius: radius) != q
            }) { return false }
            return !bodies.contains { $0.slot == c.slot && $0.surface == .ground && distance($0.p, q) < radius + $0.kind.trait.radius } }
          var candidate = berth(p, f, r)
          if let q = candidate, !available(q) {
            candidate = nil
            for offset in Self.berthDirections {
              if let side = dry(p + offset * 0.85, f, r), available(side) { candidate = side; break } } }
          guard let q = candidate, distance(q, p) <= 1.2 else { continue }
          guard disembark(c, member: i, as: squad[i], plot: ord, at: q) else { continue } }
        if replacement { crews[j].reserve -= 1 } else { crews[j].deployedMask |= bit } } }
    var work = WallWork()
    indexOrders(includeThreats: deployed != 0 && !zones.isEmpty)
    for i in bodies.indices { var b = bodies[i]
      defer { bodies[i] = b }
      b.desired = .zero
      if b.cooldown > 0 { b.cooldown -= 1 }
      guard b.hp > 0, b.surface != .air, b.surface != .water, b.surface != .dead else { if b.tactic == .bag { b.aim = nil }; continue }
      let slot = b.slot
      let crew = slot < 0 ? nil : crews.indices.contains(slot) && crews[slot].slot == slot ? slot : crews.indices.first { crews[$0].slot == slot }
      if let j = crew, let air = crews[j].air, b.winching || air.extracting {
        let c = crews[j]
        if c.phase == .returning { retire(b, .board, at: pos(c.position(1), c.body.p.z), step: step); leaving = true; continue }
        let o = Int(b.plot), z = f.islandOrd[o] ? f.deck(o).height(air.stations[b.member]) : f.plotZ[o]
        b.p = air.point(b.member, c, z, now); b.winching = air.extracting || air.lift(now) > 0
        if b.winching { b.aim = nil; continue } }
      if !b.kind.crew {
        if b.evacuating, b.turn < 0 {
          b.aim = b.aim ?? exit(b, f); b.target = -1
          if let p = b.aim {
            if distance(b.p, p) < 0.54 { retire(b, .evacuate, at: p, step: step); leaving = true }
            else { b.desired = serviceMove(&b, to: p, f, nil, step) } } } else { swarm(&b, field: f, step: step, work: &work) }
      } else if let j = crew {
        let c = crews[j]
        let ord = Int(b.plot), z = zones[c.plot], active = (deployed | (b.kind == .hazmat ? recovering : 0)) & (1 << b.slot) != 0, bounds = f.islandOrd[ord] ? f.plotRects[ord] : nil
        if b.load == 2 && !remains.contains(where: { Int32($0.id) == b.target }) { b.load = 0; b.target = -1 }
        if b.load != 2, c.thermal == nil, c.phase == .working, b.kind == .worker || b.kind == .hazmat,
           active || b.tactic == .bag, !remains.isEmpty, (z?.phase(b.plot, f, self) ?? .cleared) == .cleared,
           bag(&b, f, bounds, step) { continue }
        // A loaded carrier must finish its physical return before taking a
        // construction order. Haul and boarding are one witnessed transfer.
        if active, b.load != 2, let z, build(&b, c, z, f, step, &work) { continue }
        if !active || b.load == 2 {
          b.aim = nil; b.tactic = .hold
          if b.load != 2 { b.target = -1 }
          if c.air == nil, let p = bounds == nil ? boardingDoor(c, b, field: f, now: now) : berth(gate(c, f, bounds), f, bounds) {
            if distance(b.p, p) < 0.72, sweep(b.p, p, f) == nil {
              retire(b, .board, at: p, step: step); leaving = true
            } else { b.desired = serviceMove(&b, to: p, f, bounds, step); if b.load == 2 { b.tactic = .bag } } } } else if b.kind == .worker {
          let p = pos(f.center(c.target), b.p.z)
          let goal = utilityStance(c.target, from: c.position(1), member: b.member, field: f) ?? berth(p, f, bounds)
          b.target = -1; b.aim = goal.map { distance($0, b.p) <= 0.24 } == true ? p : nil; b.tactic = b.aim == nil ? .advance : .hold
          if let goal, b.aim == nil { b.desired = serviceMove(&b, to: goal, f, bounds, step, speed: 2.8) } } else if b.kind == .fireman {
          b.plot = f.ordinal[c.plot] ?? 0
          let x = c.target % f.w, y = c.target / f.w
          var near = Float.infinity
          b.aim = nil; b.tactic = .hold
          for row in max(0, y - 2)...min(f.h - 1, y + 2) { for col in max(0, x - 2)...min(f.w - 1, x + 2) {
            let j = row * f.w + col
            if f.fire[j] > 0 { let p = pos(f.center(j), Float(f.plotZ[Int(f.plot[j])]) + 0.12), d = distance(b.p, p)
              if d < near { (near, b.aim) = (d, p) } } } }
          if let p = b.aim { let d = distance(p, b.p), retreat = d < 2.4
            b.tactic = retreat ? .kite : d > 3 ? .advance : .hold
            if b.tactic != .hold { b.desired = steer(b, to: retreat ? 2 * b.p - p : p, speed: d < 1.2 ? 2.4 : 1.2, f) } }
        } else { soldier(&b, crew: c, field: f, bounds: ord == 0 ? nil : f.plotRects[ord], zone: zones[c.plot], step: step, seed: seed) } } }
    var placed = Set<Int>()
    for i in work.keys.sorted() { let (damage, id, removing) = work[i]!, value = UInt8(clamping: Int(f.sealed[i]) - damage)
      if removing { f.setWall(i, value) }
      else if damage >= 0 || canBuild(i, value: value, f) {
        if damage < 0 { placed.insert(i) }
        if f.pound(i, damage: damage) {
          let p = pos(f.center(i), Float(f.barrierZ(i))); emit(.breach, p, p, step, id) } } }
    if !placed.isEmpty { for i in bodies.indices where bodies[i].tactic == .build && bodies[i].load == 1 {
      if let p = bodies[i].aim, let j = f.index(CGPoint(city: p)), placed.contains(j) { bodies[i].load = 0 } } }
    if leaving { table.active.removeAll { if let e = retirements[$0.id] { return e.kind != .settle }; return false } } }
  // Keep a stable list per outbreak, merging in crews (which can change plots
  // during orders). Reading live bodies preserves same-tick turns and winches.
  private mutating func indexOrders(includeThreats: Bool) {
    threats.reset()
    let end = table.active.count
    orderHeads.removeAll(keepingCapacity: true)
    if orderNext.count < end { orderNext.append(contentsOf: repeatElement(end, count: end - orderNext.count)) }
    for i in table.active.indices.reversed() {
      let kind = table.active[i].kind, key = kind.crew ? 0 : Int(table.active[i].plot) + 1
      if key >= orderHeads.count { orderHeads.append(contentsOf: repeatElement(end, count: key + 1 - orderHeads.count)) }
      orderNext[i] = orderHeads[key]; orderHeads[key] = i
      if includeThreats, kind == .zombie, table.active[i].hp > 0, table.active[i].surface != .water {
        threats.append(CGPoint(city: table.active[i].p)) } } }
  private func visitOutbreak(_ plot: Int, loose: Bool, _ visit: (Int) -> Void) {
    if loose { for i in table.active.indices { visit(i) }; return }
    var local = orderHeads[plot + 1], crew = orderHeads[0]
    while min(local, crew) < table.active.count {
      if local < crew { visit(local); local = orderNext[local] }
      else { visit(crew); crew = orderNext[crew] } } }
  private mutating func swarm(_ b: inout Body, field f: WorldField, step: Int, work: inout WallWork) {
    if b.kind == .runner, b.turn >= 0 { b.viralLoad = max(b.viralLoad, 1 - Float(b.turn - step) * 0.4) }
    if b.kind == .runner, b.viralLoad >= 1 {
      b.kind = .zombie
      emit(.turn, b.p, b.p + Self.chest, step, b.id)
    }
    let zombie = b.kind == .zombie, ord = Int(b.plot)
    let free = loose(b, f), limit = ord == 0 || free ? nil : f.islandOrd[ord] ? f.plotRects[ord] : f.perimeterRects[ord]
    var prey: Int?, rank = Float.infinity, runnerFirst = false, pack = SIMD2<Float>.zero, neighbors: Float = 0
    visitOutbreak(ord, loose: free) { i in
      guard table.active[i].id != b.id, table.active[i].hp > 0, !table.active[i].winching, table.active[i].surface != .water,
            table.active[i].plot == b.plot || free && distance(b.p, table.active[i].p) <= 8 else { return }
      let o = table.active[i]
      let delta = xy(o.p - b.p), d2 = simd_length_squared(delta)
      if zombie && o.kind == .zombie {
        if d2 < 9 { pack += delta; neighbors += 1 }
      } else if zombie || o.kind == .zombie { let runner = o.kind == .runner
        if (runner == runnerFirst && d2 < rank) || (runner && !runnerFirst) { (prey, rank, runnerFirst) = (i, d2, runner) } } }
    let goal: SIMD3<Float>
    if let prey { goal = bodies[prey].p; b.target = Int32(bodies[prey].id) }
    else {
      let foot = CGPoint(city: b.p)
      if !zombie && b.turn < 0 {
        b.evacuating = true; b.aim = nil; b.target = -1
        return }
      guard zombie, ord > 0, !f.islandOrd[ord], free || step >= (spawnedAt[b.plot] ?? 0) + 180 else { b.tactic = .hold; return }
      var nearest: Int?, best = CGFloat.infinity
      for i in f.plotRects.indices.dropFirst() where i != ord && !f.islandOrd[i] {
        let d = f.plotRects[i].cityDistance(to: foot)
        if nearest == nil || d < best {
          nearest = i; best = d
          if d == 0 { break } } }
      guard let n = nearest else { b.tactic = .hold; return }
      let r = f.plotRects[n].cityInset(0.8)
      goal = pos(.init(x: foot.x.clamped(to: r.minX...r.maxX), y: foot.y.clamped(to: r.minY...r.maxY)), Float(f.plotZ[n])); b.target = -1 }
    let d = distance(b.p, goal), dir = unit(xy(goal - b.p)); b.aim = goal + Self.chest
    if !zombie { b.tactic = .hunt; b.desired = steer(b, to: 2 * b.p - goal, speed: 3.2, f, limit); return }
    if b.surface == .wall || b.surface == .mantle { return }
    if b.surface == .roof, goal.z < b.p.z - 0.4, prey == nil || d < 4 || distance(b.prev, b.p) < 0.1 {
      b.jump = .init(dir.x * 4, dir.y * 4, 2); b.tactic = .lunge; return }
    if let i = sweep(b.p, b.p + SIMD3(dir.x, dir.y, 0) * min(2.2, d), f, walls: false)?.cell, f.sealed[i] > 0 {
      b.tactic = .pound; work[i, default: (0, b.id, false)].damage += 12; work[i]?.body = b.id; return }
    let close = prey != nil && d < 2.2 && abs(goal.z - b.p.z) < 0.9 && !blocked(b.p + Self.chest, goal + Self.chest)
    let lunging = b.tactic == .lunge && b.cooldown == 3
    if let prey, close && d < 0.7 && (b.cooldown == 0 || lunging || (b.tactic == .lunge && b.impactTime > 0)) {
      let o = bodies[prey]; b.cooldown = 4
      if o.kind == .runner && o.turn < 0 {
        // Schedule on contact so the burst starts this tick regardless of iteration order.
        bodies[prey].viralLoad = 0.2; bodies[prey].turn = step + 2
        bodies[prey].evacuating = false
        emit(.bite, b.p + Self.chest, o.p + Self.chest, step, o.id)
      }
      if o.kind.crew { impulses.append(.init(o: o.p, dir: dir, radius: 0.6, force: 3, damage: 1, body: o.id)) }
    } else if close && b.cooldown == 0 { b.tactic = .lunge; b.cooldown = 4; b.desired = dir * min(6, (d - 0.5) / Self.dt); return }
    b.tactic = blocked(b.p + Self.chest, b.p + SIMD3(dir.x, dir.y, 0) * min(2, d) + Self.chest) ? .pound : .hunt
    let speed: Float = close ? min(3, max(0, d - 0.5) / Self.dt) : 3
    b.desired = b.surface == .roof ? dir * 1.4 : steer(b, to: goal, speed: speed, f, limit) + pack * (0.15 / max(1, neighbors)) }
  private mutating func soldier(_ b: inout Body, crew c: Crew, field f: WorldField, bounds r: CGRect?, zone z: SiteState.Zone?, step: Int, seed: UInt64) {
    let muzzle = b.p + Self.chest, ord = b.plot
    var victim: (id: UInt32, p: SIMD3<Float>, surface: Surface)?
    var near = b.p, nearest = Float.infinity, score = Float.infinity, alive = 0, packed = 0
    for i in table.active.indices where table.active[i].kind == .zombie && table.active[i].hp > 0 {
      let surface = table.active[i].surface
      guard surface != .water, surface != .dead else { continue }
      let point = table.active[i].p, d = hypot(distance(b.p, point), point.z - b.p.z)
      guard table.active[i].plot == ord || d <= 8 else { continue }
      let rank = d - (surface == .wall || surface == .roof ? 2 : 0) - (table.active[i].tactic == .pound ? 2 : 0)
      if rank < score { victim = (table.active[i].id, point, surface); score = rank }
      if d < nearest { (nearest, near) = (d, point) }
      alive += 1; if d < 5 { packed += 1 } }
    let thermal = c.thermal.map { pos($0.cityFoot, Float($0.z)) }
    b.aim = b.kind == .hazmat ? nil : thermal ?? victim.map { $0.p + Self.chest }
    b.target = thermal == nil && b.kind != .hazmat ? victim.map { Int32($0.id) } ?? -1 : -1
    let from = gate(c, f, thermal == nil ? r : nil), center = r.map { pos($0.cityCenter, from.z) } ?? from
    let formation = station(from, center: center, member: b.member) + (center - from) * max(0, 1 - Float(alive) / Float(max(1, spawned[ord] ?? alive)))
    let finish = z?.recovered == true, target = thermal ?? victim?.p
    let p = target ?? formation, shot = thermal ?? p + Self.chest, dir = unit(xy(p - b.p)), range = hypot(distance(b.p, p), shot.z - muzzle.z)
    let cover = target != nil && blocked(muzzle, shot), kite = thermal == nil && nearest < 0.7 + (3 + 2.4) * Self.dt && !blocked(muzzle, near + Self.chest)
    b.tactic = kite ? .kite : cover ? .flank : nearest > 5 || finish ? .advance : .hold
    if kite { b.desired = steer(b, to: 2 * b.p - near, speed: 2.4, f) }
    else if let thermal {
      // The aim point is eight units in the air. Do not route a ground squad
      // through the titan to reach it. Fan out along the near edge of its hull.
      let radial = unit(xy(from - thermal)), tangent = SIMD2(-radial.y, radial.x)
      let stand = xy(thermal) + radial * Float(CityScale.kaijuReach + 0.6)
      let side: Float = b.member.isMultiple(of: 2) ? 1 : -1
      for i in 0..<(cover ? 6 : 1) {
        let offset = side * (Float(b.member / 2 + 1) * 1.2 + Float(i) * 1.8)
        let point = stand + tangent * offset
        guard let q = dry(.init(point.x, point.y, b.p.z), f),
              !blocked(q + Self.chest, thermal), sweep(b.p, q, f, inset: CGFloat(b.kind.trait.radius)) == nil else { continue }
        if distance(b.p, q) > 0.25 { b.desired = steer(b, to: q, speed: 1.8, f) }
        break
      }
    } else if cover || b.tactic == .advance {
      let goal = cover || (finish || distance(b.p, formation) < 0.7) && alive > 0 ? p : formation
      // A formation marker or wall-climbing target may lie inside masonry. Route
      // to the accessible side instead of exhausting a graph with no legal last edge.
      if let pad = berth(.init(goal.x, goal.y, b.p.z), f, nil), distance(b.p, pad) > 0.25 {
        b.desired = serviceMove(&b, to: pad, f, nil, step, speed: cover ? 1.5 : 1.8) } }
    guard target != nil, !cover, b.cooldown == 0, b.kind != .hazmat else { return }
    if b.kind == .heavy { guard thermal != nil || packed >= 3 && range <= 5 else { return }
      emit(.blast, muzzle, shot, step, b.id); b.cooldown = 6
      if thermal == nil { impulses.append(.init(o: b.p, dir: dir, radius: 5, force: 11, damage: 2, cone: true)) }
    } else if range <= 14 || thermal != nil { var rng = SplitMix64(state: seed ^ UInt64(step) ^ UInt64(b.id))
      let hit = Float(rng.next() >> 40) / 16_777_216 < (0.85 - 0.04 * min(range, 14) - (victim?.surface == .wall ? 0.15 : 0)) * (kite ? 0.5 : 1)
      emit(hit ? .rifle : .miss, muzzle, shot + (hit ? .zero : SIMD3(dir.x, dir.y, 0.24) * 1.4), step, b.id)
      b.cooldown = 2
      if hit, let victim, thermal == nil { impulses.append(.init(o: victim.p, dir: dir, radius: 0.6, force: 6, damage: 1, body: victim.id)) } } } }
