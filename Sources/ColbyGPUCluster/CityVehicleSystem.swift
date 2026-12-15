import CoreGraphics
import Foundation
import SwiftUI
func ambientTrafficCount(runningJobs j: [ClusterJob]) -> Int { j.isEmpty ? 0 : min(CityVehicleSystem.AmbientTraffic.maximumDrivers, 4 + j.count * 2) }
struct CityVehicleHeading: Equatable, Sendable { let angle: Int
  init(direction: CGVector) { angle = CityVoxelStack.angleStep(heading: atan2(direction.dy, direction.dx)) }
  var direction: CGVector { Self.directions[angle] }
  private static let directions = CityVoxelStack.directions.enumerated().map { angle, unit in let yaw = CityVoxelStack.heading(angleStep: angle)
    return CGVector(dx: unit.x == 0 ? 0 : cos(yaw), dy: unit.y == 0 ? 0 : sin(yaw)) } }
enum CityResponse: String, Equatable, Sendable { case fire, tow, utility, supply
  fileprivate var style: CityScale.Vehicle { self == .utility ? .van : .serviceTruck }
  fileprivate var emergency: Bool { self == .fire || self == .tow }
  fileprivate var label: String { switch self {
    case .fire: "Fire engine"; case .tow: "Tow truck"; case .utility: "Utility van"; case .supply: "Supply flatbed" } } }
struct CityVehicle: Equatable, Identifiable, Sendable { enum Kind: Equatable, Sendable {
    case commute(RGB), service(packing: Bool), queued(RGB)
    case ambient(direction: CGVector, forward: Bool, brightness: Double)
    case ferry(ahead: CGPoint, behind: CGPoint, station: CGFloat) }
  let id: String, x, y: CGFloat
  var alongX = true
  let kind: Kind
  var voxelDirection: CGVector? = nil, parked = false, reasonText = "", pendingJobID: String? = nil
  var portCall: CityVehicleSystem.PortCall = .crossing, braking = false, commuteStyleSeed: Int? = nil
  var ownAllocation = false
  var response: CityResponse? = nil, incidentPlot: String? = nil, hoseTarget: CityWorldAnchor? = nil
  var yieldingToResponse = false
  struct Staging: Equatable, Sendable { let plotID: String?, position: Int, wait: QueueLedger.Wait, imminent, own: Bool, trailers: Int }
  var staging: Staging? = nil
  func queueLights(night: Bool, at date: Date, still: Bool) -> (headlights: Bool, hazards: Bool) {
    guard let s = staging else {
      let pulse = (response != nil || yieldingToResponse) && CityVoxelVehicles.hazardIsOn(at: date, reduceMotion: still, index: cityStableByteHash(id) & 3)
      return (night || (response != nil && !parked), pulse)
    }
    let pulse = CityVoxelVehicles.hazardIsOn(at: date, reduceMotion: still, index: s.position)
    if s.wait == .locked { return (false, false) }
    return (s.imminent || s.position == 2 ? pulse : night && s.wait != .held, (s.wait == .starved || yieldingToResponse) && pulse)
  }
  var isDocked: Bool { switch portCall { case .docked, .halted(berthed: true): true; default: false } }
  var isHalted: Bool { if case .halted = portCall { true } else { false } }
  var remainingDockTime: TimeInterval { if case let .docked(t) = portCall { t } else { 0 } }
  var worldPosition: CGPoint { .init(x: x, y: y) }
  var roadStyleHash: Int {
    if let response { return response == .utility ? 7 : 9 }
    return switch kind {
    case .queued, .commute: commuteStyleSeed ?? 0
    case .service: 9
    case .ambient: cityStableByteHash(id) & Int.max
    case .ferry: preconditionFailure("The ferry is not a road vehicle") } }
  var roadStyle: CityScale.Vehicle { Self.roadStyle(forHash: roadStyleHash) }
  static func commuteSeed(jobID: String, slot: Int) -> Int { (cityStableByteHash(jobID) & 7) * 10 + (slot % 3 == 0 ? 0 : slot % 3 == 1 ? 7 : 9) }
  static func roadStyle(forHash hash: Int) -> CityScale.Vehicle { let i = (hash & Int.max) % 10
    return i < 5 ? .sedan : i < 7 ? .taxi : i < 9 ? .van : .serviceTruck }
  var trailerLength: CGFloat { CGFloat(staging?.trailers ?? 0) * Self.trailerPitch }
  static let trailerPitch = CityScale.world(90)
  var groundFootprint: CGRect { CityVoxelVehicles.footprint(center: worldPosition, heading: voxelHeading.direction, style: roadStyle, trailing: trailerLength) }
  var voxelHeading: CityVehicleHeading { if let voxelDirection { return .init(direction: voxelDirection) }
    if case let .ambient(direction, _, _) = kind { return .init(direction: direction) }
    return .init(direction: .init(dx: alongX ? 1 : 0, dy: alongX ? 0 : 1)) }
  var voxelCenter: CGPoint { worldPosition }
  var surfaceZ: CGFloat { if case .ferry = kind { 0 } else { CityBridge.shared.surfaceZ(at: worldPosition) } }
  var canRunLights: Bool {
    switch kind {
    case .ferry: false
    case .commute, .service: !parked
    case .queued, .ambient: true } }
}
struct CityVehicleFrame: Sendable { let assets: [String: CityVehicleAsset], commuteByPlotID: [String: [CityVehicle]], queue, ambient: [CityVehicle]
  let ferry: CityVehicle, recentDropoffs: [CityVehicleSystem.Dropoff], repairDeployments: [String: CGPoint] }
struct CityVehicleAsset: Identifiable, Equatable, Sendable { enum Phase: Equatable, Sendable { case queued, driving, parked, departing, overflow }
  let id: String, jobID: String?, plotID: String?, phase: Phase, position: CGPoint?, spot: CityParkingSpot? }
struct CityParkingLot: Equatable, Sendable { struct Stall: Equatable, Sendable { let center: CGPoint, heading: CGVector, rect: CGRect }
  let id: String, rect, drivewayRect: CGRect, stalls: [Stall], aisleRect: CGRect, lampPositions, treePositions: [CGPoint], roadAccess, sidewalkAccess, aisleEntrance: CGPoint }
struct CityParkingSpot: Equatable, Sendable { enum Target: Equatable, Sendable { case lot(id: String, stall: Int), bay }
  let center: CGPoint, heading: CGVector, target: Target, roadAccess, walkAccess: CGPoint, route: CityRoadNetwork.DrivingPath
  var surfaceZ: CGFloat { CityBridge.shared.surfaceZ(at: center) }
  var footprint: CGRect { CityVoxelVehicles.footprint(center: center, heading: heading, style: .serviceTruck) } }
enum CityParkingGeometry { private typealias Road = CityRoadNetwork
  private static let truck = CityScale.Vehicle.serviceTruck
  static func lots(blocks: [CityBlock], plots: [CityPlot], roads: [CityRoad], network: CityRoadNetwork, terrain: CGRect, chasm: CGRect?) -> [CityParkingLot] {
    let asphalt = network.segments.filter { $0.layer != .country }.map(network.asphaltRect(for:)), sites = plots.map(\.footprint), bounds = terrain.cityInset(1)
    let river = CityOccupancy.Polygon(points: CityScape.riverPolygon().map(CGPoint.init(city:)), tag: .river)
    let pitch = truck.width + 0.50, depth = truck.length + 0.57, height = 2 * (depth + 1.4) + 3.2
    var result: [CityParkingLot] = []
    func fits(_ r: CGRect) -> Bool { bounds.contains(r) && !river.intersects(rect: r) && !CityBridge.natureClearance.intersects(r) && chasm?.intersects(r) != true
        && !sites.contains(where: { $0.intersects(r) }) && !asphalt.contains { road in let clip = road.intersection(r)
          return !clip.isNull && min(clip.width, clip.height) > 1e-5
        } && !result.contains { $0.rect.intersects(r) || $0.drivewayRect.intersects(r) } }
    func place(_ id: String, _ r: CGRect, _ access: CGPoint, _ half: CGFloat, _ d: CGVector) -> Bool {
      let west = d.dx != 0, edge = access.cityShift(d, half), entry = CGPoint(x: west ? r.minX : access.x, y: r.midY)
      let far = west ? entry : CGPoint(x: entry.x, y: d.dy > 0 ? r.minY : r.maxY), drive = CGRect.citySpan(edge, far).insetBy(dx: west ? 0 : -1.4, dy: west ? -1.4 : 0)
      guard fits(r), fits(drive) else { return false }
      let count = Int((r.width - 7.2) / pitch), start = r.midX - CGFloat(count) * pitch / 2, aisle = CGRect(x: r.minX, y: r.midY - 1.6, width: r.width, height: 3.2)
      let stalls = (0..<count*2).map { i -> CityParkingLot.Stall in
        let side: CGFloat = i < count ? -1 : 1, x = start + CGFloat(i % count) * pitch, y = r.midY + side * 1.6 + side * depth / 2
        return .init(center: .init(x: x + pitch / 2, y: y), heading: .init(dx: 0, dy: side), rect: CGRect(x: x, y: y - depth / 2, width: pitch, height: depth)) }
      func row(_ y: CGFloat, _ mid: CGFloat) -> [CGPoint] { [.init(x: r.minX + 4, y: y), .init(x: r.midX, y: mid), .init(x: r.maxX - 4, y: y)] }
      let n = r.minY + 0.7, s = r.maxY - 0.7
      result.append(.init(id: "parking-\(id)-\(west ? "west" : "boulevard")", rect: r, drivewayRect: drive, stalls: stalls, aisleRect: aisle,
        lampPositions: row(n, s), treePositions: row(s, n), roadAccess: access, sidewalkAccess: edge.cityShift(d, Road.landingOffset), aisleEntrance: entry))
      return true }
    let rows = Dictionary(grouping: blocks.filter { $0.district != .civic }, by: { $0.bounds.y })
    for (y, row) in rows.sorted(by: { $0.key < $1.key }) { guard let edge = row.max(by: { $0.bounds.x + $0.bounds.w < $1.bounds.x + $1.bounds.w }) else { continue }
      let roadX = edge.bounds.x + edge.bounds.w + 3, h = row.map { $0.bounds.d }.max() ?? 0
      guard h >= height, let street = roads.first(where: { $0.kind == .crossStreet && $0.points[0].0 == roadX && $0.points[0].1 < y && $0.points[1].1 > y }) else { continue }
      let half = street.halfWidth, x = roadX + half + Road.sidewalkWidth(forHalf: half) + 1.5, w = min(34, max(21, 17 + h * 0.36))
      let west = CGRect(x: x, y: y + (h - height) / 2, width: min(w, bounds.maxX - x), height: height)
      guard bounds.maxX - x >= 20, place(edge.id, west, .init(x: roadX, y: west.midY), half, .init(dx: 1, dy: 0)), h >= 24 else { continue }
      let extra = west.maxX + 4, width = min(w, bounds.maxX - extra)
      guard width >= 20 else { continue }
      for i in 0...1 { let roadY = street.points[i].1, r = CGRect(x: extra, y: i == 0 ? y + 1 : y + h - height - 1, width: width, height: height)
        guard let b = roads.first(where: { $0.kind == .boulevard && $0.points[0].1 == roadY && $0.points[1].1 == roadY && $0.points[1].0 >= extra + 2.8 + 2 }) else { continue }
        if place(edge.id, r, .init(x: extra + 1.8, y: roadY), b.halfWidth, .init(dx: 0, dy: i == 0 ? 1 : -1)) { break } }
    }
    return result }
  static func stalls(in lots: [CityParkingLot], routes: CityRoadNetwork.DrivingRoutes) -> [CityParkingSpot] { lots.flatMap { lot -> [CityParkingSpot] in
      guard let road = routes.path(to: lot.roadAccess) else { return [] }
      let approach = routes.withBridgeApproach(road)
      return lot.stalls.enumerated().map { i, s in let aisle = CGPoint(x: s.center.x, y: lot.aisleRect.midY)
        return .init(center: s.center, heading: s.heading, target: .lot(id: lot.id, stall: i), roadAccess: lot.roadAccess,
          walkAccess: aisle, route: routes.network.drivingPath(approach, parkingApproach: [lot.aisleEntrance, aisle, s.center])) } }
  }
  static func bays(network: CityRoadNetwork, lots: [CityParkingLot], routes: CityRoadNetwork.DrivingRoutes, chasm: CGRect?) -> [CityParkingSpot] {
    let radius = CityScale.Vehicle.maximumTurningRadius, pull = truck.length * 1.75, reach = pull + radius, pitch = reach + truck.length / 2 + 0.10
    let bend: CityLine = [(0.26, 0.14), (0.53, 0.66), (0.71, 0.845), (0.99, 1), (1, 1)]
    let reserved = network.crosswalks.map { $0.band.cityInset(-0.45) } + network.intersections.map { $0.conflictBox.cityInset(-1) } + lots.map { $0.drivewayRect.cityInset(-0.9) }
    let approach = routes.withBridgeApproach
    var result: [CityParkingSpot] = [], paths = routes
    for s in network.segments where s.layer == .city && s.hasSidewalks && s.half >= 2.5 {
      let lane = Road.rightLaneBounds(half: s.half, marking: s.marking), curb = s.half - truck.width / 2 - 0.22
      guard curb - truck.width / 2 >= lane.upperBound + 0.07 else { continue }
      let mid = (lane.lowerBound + lane.upperBound) / 2, point = s.point(along:offset:), walk = s.half + Road.landingOffset
      for side: CGFloat in [-1, 1] { let d = s.isHorizontal ? side : -side, h = s.isHorizontal ? CGVector(dx: d, dy: 0) : CGVector(dx: 0, dy: d)
        for t in stride(from: s.range.lowerBound + reach, through: s.range.upperBound - reach, by: pitch) {
          let box = CGRect.citySpan(point(t - reach, side * (mid - radius)), point(t + reach, side * s.half)), access = point(t - d * pull, 0)
          guard !CityBridge.natureClearance.intersects(box), chasm?.intersects(box) != true, !reserved.contains(where: { $0.intersects(box) }),
              let road = paths.path(to: access, approachedAlong: h), let out = paths.path(to: point(t + d * pull, 0), approachedAlong: h.cityScaled(-1)) else { continue }
          func turn(_ sign: CGFloat) -> [CGPoint] { bend.map { point(t + sign * d * (1 - $0.0) * pull, side * (mid + (curb - mid) * $0.1)) } }
          let route = network.drivingPath(approach(road), parkingApproach: turn(-1), outboundCenterline: approach(out), outboundApproach: turn(1))
          result.append(.init(center: point(t, side * curb), heading: h, target: .bay, roadAccess: access, walkAccess: point(t, side * walk), route: route)) } }
    }
    return result } }
private extension CityRoadNetwork.Intersection { var conflictBox: CGRect { CGRect(origin: point, size: .zero).insetBy(dx: -verticalHalf, dy: -horizontalHalf) } }
private extension CGPoint { func toward(_ p: CGPoint) -> CGVector { .init(dx: p.x - x, dy: p.y - y) } }
private extension CGVector { var norm: CGFloat { hypot(dx, dy) }
  func dot(_ v: Self) -> CGFloat { dx * v.dx + dy * v.dy }
  func cross(_ v: Self) -> CGFloat { cityNormal.dot(v) }
  func turn(to v: Self) -> CGFloat { atan2(cross(v), dot(v)) } }
extension CityRoadNetwork { struct DrivingPath: Equatable, Sendable { let inbound, outbound: CityWorldDirector.RouteMetrics
    var length: CGFloat { inbound.length } }
  func drivingPath(_ centerline: [CGPoint], parkingApproach: [CGPoint] = [], outboundCenterline: [CGPoint]? = nil, outboundApproach: [CGPoint]? = nil) -> DrivingPath {
    let inbound = offsetRoad(centerline) + parkingApproach, outbound = Array((outboundApproach ?? parkingApproach).reversed())
      + offsetRoad(Array((outboundCenterline ?? centerline).reversed()))
    return .init(inbound: .init(inbound.map(\.cityPair)), outbound: .init(outbound.map(\.cityPair))) }
  // Intersect shifted axes at corners. At hairpins, turn across the trimmed apron.
  private func offsetRoad(_ points: [CGPoint]) -> [CGPoint] { typealias Leg = (a: CGPoint, b: CGPoint, axis: CGVector)
    let legs: [Leg] = points.cityEdges.compactMap { a, b in
      guard a != b else { return nil }
      let axis = a.cityUnit(to: b), mid = a.cityMid(b), bridge = CityBridge.deck.contains(mid), road = segments.lazy.filter { road in
        let rx = road.b.x - road.a.x, ry = road.b.y - road.a.y
        return abs(rx * axis.dy - ry * axis.dx) < 0.0001 && cityPointSegmentDistance(mid, road.a, road.b) < 0.0001
      }.max { $0.half < $1.half }
      let half = road?.half ?? (bridge ? CityBridge.halfWidth : CityLocalStreetRole.block.halfWidth), marking = road?.marking ?? (bridge ? Marking.boulevard : .street)
      let inbound = a.x == CityBridge.centerX && b.x == a.x && axis.dy > 0 && a.y < CityBridge.join.y
      let d = inbound ? Self.bridgeThroughOffset : Self.rightLaneOffset(half: half, marking: marking)
      return (a.cityShift(axis.cityNormal, d), b.cityShift(axis.cityNormal, d), axis) }
    guard let first = legs.first, let last = legs.last else { return points }
    let closed = points.first == points.last
    var result = closed ? [] : [first.a]
    result.reserveCapacity(legs.count + 1)
    func join(_ left: Leg, _ right: Leg) { let a = left.b, b = right.a, u = left.axis, v = right.axis, cross = u.dx * v.dy - u.dy * v.dx
      if abs(cross) >= 0.0001 { result.append(a.cityShift(u, ((b.x - a.x) * v.dy - (b.y - a.y) * v.dx) / cross)) }
      else if u.dx * v.dx + u.dy * v.dy > 0 { result.append(a.cityMid(b)) } else { let trim = CityScale.Vehicle.serviceTruck.length / 2 + 0.08
        result.append(a.cityShift(u, -trim))
        result.append(b.cityShift(v, trim)) } }
    for (left, right) in legs.cityEdges { join(left, right) }
    if closed { join(last, first) }
    result.append(closed ? result[0] : last.b)
    return result } }
struct LaneEdge: Sendable { struct ID: Hashable, Sendable {
    let dx, dy, offset: Int, turn: Bool
    init(_ a: CGPoint, _ d: CGVector, turn: Bool = false) { func key(_ v: CGFloat) -> Int { Int((v * 1000).rounded()) }
      (dx, dy, offset, self.turn) = (key(d.dx), key(d.dy), key(d.cross(.init(dx: a.x, dy: a.y))), turn) } }
  let start, end: CGPoint, heading: CGVector, length: CGFloat, reversing: Bool, curvature: CGFloat, id: ID, origin: CGFloat
  init(_ a: CGPoint, _ b: CGPoint, reversing: Bool, arc: (CGVector, CGFloat, CGFloat)? = nil) {
    let delta = a.toward(b), len = arc.map { abs($0.1 * $0.2) } ?? delta.norm, h = arc?.0 ?? delta.cityScaled(1 / len)
    (start, end, self.reversing, length, heading) = (a, b, reversing, len, h)
    (id, origin, curvature) = (.init(a, h, turn: arc != nil), arc == nil ? h.dot(.init(dx: a.x, dy: a.y)) : 0, arc.map { ($0.2 < 0 ? -1 : 1) / $0.1 } ?? 0) }
  func slice(_ a: CGFloat, _ b: CGFloat) -> Self {
    let arc = curvature == 0 ? nil : (tangent(a), 1 / abs(curvature), (b - a) * curvature)
    return .init(point(a), point(b), reversing: reversing, arc: arc) }
  func tangent(_ s: CGFloat) -> CGVector { guard curvature != 0 else { return heading }
    let a = s * curvature, c = cos(a), d = sin(a), h = heading
    return .init(dx: h.dx * c - h.dy * d, dy: h.dy * c + h.dx * d) }
  func point(_ s: CGFloat) -> CGPoint { if s <= 0 || s >= length { return s <= 0 ? start : end }
    guard curvature != 0 else { return start.cityShift(heading, s) }
    let h = tangent(s)
    return start.cityShift(.init(dx: h.dy - heading.dy, dy: heading.dx - h.dx), 1 / curvature) }
  func fillet(to next: Self, radius: CGFloat) -> Self? { let angle = heading.turn(to: next.heading)
    guard reversing == next.reversing, abs(angle) > 0.001, abs(angle) < .pi - 0.001 else { return nil }
    let run = tan(abs(angle) / 2), trim = min(radius * run, length * 0.48, next.length * 0.48)
    return .init(point(length - trim), next.point(trim), reversing: reversing, arc: (heading, trim / run, angle)) } }
struct CityMobilityGraph: Sendable { let network: CityRoadNetwork
  private(set) var closures: CityRoadClosures = .empty
  private var closureMask: [CityTrafficControl.Tile: [CGRect]] = [:]
  init(network: CityRoadNetwork, closures: CityRoadClosures = .empty) { self.network = network; setDynamicClosures(closures) }
  mutating func setDynamicClosures(_ closures: CityRoadClosures) {
    guard closures.id != self.closures.id else { return }
    self.closures = closures
    closureMask.removeAll(keepingCapacity: true)
    for box in closures.footprints { CityTrafficControl.Tile.cover(box) { closureMask[$0, default: []].append(box) } }
  }
  struct Path: Sendable { let edges: [LaneEdge], length: CGFloat, loops: Bool, entryManeuverEnd: CGFloat?
    init(edges: [LaneEdge], loops: Bool = false) {
      (self.edges, length, self.loops, entryManeuverEnd) = (edges, edges.reduce(0) { $0 + $1.length }, loops, nil) }
    init(_ route: CityWorldDirector.RouteMetrics, loops: Bool = false, reverseLegs: Int = 0, entryRadius: CGFloat? = nil) {
      var legs: [LaneEdge] = [], edges: [LaneEdge] = [], length: CGFloat = 0, maneuver: CGFloat?
      legs.reserveCapacity(route.segments.count)
      for (i, s) in route.segments.enumerated() { let leg = LaneEdge(.init(x: s.startX, y: s.startY), .init(x: s.endX, y: s.endY), reversing: i < reverseLegs)
        if let last = legs.last, last.id == leg.id, last.reversing == leg.reversing, abs(last.heading.cross(leg.heading)) < 1e-8 {
          legs[legs.count - 1] = .init(last.start, leg.end, reversing: leg.reversing)
        } else { legs.append(leg) } }
      let closed = loops && !legs.isEmpty && legs.first?.start == legs.last?.end, seam = closed ? legs.last?.fillet(to: legs[0], radius: 1.35) : nil
      var previous = seam
      edges.reserveCapacity(legs.count * 2)
      for (i, leg) in legs.enumerated() { let next = i + 1 < legs.count ? leg.fillet(to: legs[i+1], radius: i < 2 ? entryRadius ?? 1.35 : 1.35) : seam
        let line = LaneEdge(previous?.end ?? leg.start, next?.start ?? leg.end, reversing: leg.reversing)
        edges.append(line)
        if let next { edges.append(next) }
        (length, previous) = (length + line.length + (next?.length ?? 0), next)
        if i == 1, entryRadius != nil { maneuver = length } }
      (self.edges, self.length, self.loops, entryManeuverEnd) = (edges, length, closed, maneuver) } }
  private func blocked(_ edge: LaneEdge, from start: CGFloat = 0) -> CGFloat? {
    var s = start
    repeat {
      let end = edge.curvature == 0 ? edge.length : min(s + 0.35, edge.length), a = edge.point(s), b = edge.point(end)
      var fraction = CGFloat.infinity
      CityTrafficControl.Tile.cover(.citySpan(a, b)) { tile in
        for box in closureMask[tile] ?? [] { if let interval = citySegmentInterval(a, b, box) { fraction = min(fraction, interval.0) } } }
      if fraction.isFinite { return s + (end - s) * fraction }
      s = end
    } while s < edge.length
    return nil
  }
  fileprivate func obstruction(_ car: Driver) -> CGFloat? {
    guard !closureMask.isEmpty else { return nil }
    let edges = car.path.edges
    var distance = car.distance - car.s
    for i in car.edge..<(car.path.loops ? car.edge + edges.count + 1 : edges.count) {
      let edge = edges[i % edges.count]
      if let s = blocked(edge, from: i == car.edge ? car.s : 0) { return distance + s }
      distance += edge.length }
    return nil
  }
  private func checked(_ path: Path) -> Path? {
    path.edges.isEmpty || (!closureMask.isEmpty && path.edges.contains { blocked($0) != nil }) ? nil : path }
  private func center(_ p: CGPoint, parallel h: CGVector? = nil, cityOnly: Bool = false) -> CGPoint? {
    func gap(_ r: CityRoadNetwork.Segment) -> CGFloat { abs(r.cross(p) - r.cross(r.a)) }
    return network.segments.lazy.filter { r in (cityOnly ? r.layer == .city : r.layer != .country) && r.isGrid && r.range.contains(r.station(p))
      && gap(r) <= r.half && (h.map { r.isHorizontal ? abs($0.dx) : abs($0.dy) } ?? 1) > 0.99
    }.min { gap($0) < gap($1) }.map { $0.point(along: $0.station(p)) } }
  // Rejoin the original lane beyond the closure so the parking or loop destination does not change.
  fileprivate func detour(_ path: Path, edge: Int = 0, station: CGFloat = 0) -> Path? {
    let edges = path.edges
    guard !edges.isEmpty else { return nil }
    var prefix: [LaneEdge] = [], startEdge = edge, s = station
    while startEdge < edges.count {
      let lane = edges[startEdge], p = lane.point(s), h = lane.heading
      if lane.curvature == 0, !lane.reversing, let origin = center(p, parallel: h) {
        return bypass(path, from: origin, point: p, heading: h, prefix: prefix, first: startEdge, oldEdge: edge, oldStation: station)
      }
      guard blocked(lane, from: s) == nil else { return nil }
      if s < lane.length { prefix.append(s == 0 ? lane : lane.slice(s, lane.length)) }
      (startEdge, s) = (startEdge + 1, 0)
    }
    return nil }
  private func bypass(_ path: Path, from origin: CGPoint, point p: CGPoint, heading h: CGVector, prefix: [LaneEdge],
    first: Int, oldEdge: Int, oldStation: CGFloat) -> Path? {
    let edges = path.edges
    var routes = CityRoadNetwork.DrivingRoutes(network: network, origin: origin, closures: closures)
    for j in (path.loops ? 0 : first)..<edges.count {
      let lane = edges[j], s = lane.length / 2, q = lane.point(s)
      guard lane.curvature == 0, !lane.reversing, let target = center(q, parallel: lane.heading),
        let route = routes.path(to: target, approachedAlong: lane.heading), route.count > 1,
        route[0].cityUnit(to: route[1]).dot(h) > 0.99 else { continue }
      let legs = network.drivingPath(route).inbound
      var patch = prefix + Path(.init([p.cityPair] + legs.segments.dropLast().map { ($0.endX, $0.endY) } + [q.cityPair])).edges
      patch.append(.init(q, lane.end, reversing: false))
      patch += edges[(j+1)...]
      if path.loops {
        patch += edges[..<oldEdge]
        if oldStation > 0 { patch.append(edges[oldEdge].slice(0, oldStation)) } }
      if let path = checked(.init(edges: patch, loops: path.loops)) { return path }
    }
    return nil
  }
  fileprivate static func responseCurb(_ street: CityRoadNetwork.Segment, _ style: CityScale.Vehicle) -> CGFloat {
    street.half - style.width / 2 - (street.half >= 1.5 ? 0.24 : 0.10)
  }
  func permits(_ route: CityRoadNetwork.DrivingPath) -> Bool { closures.permits(route.inbound) && closures.permits(route.outbound) }
  func path(centerline: [CGPoint]) -> Path? { guard !centerline.cityEdges.contains(where: { closures.blocks($0, $1) }) else { return nil }
    return checked(.init(network.drivingPath(centerline).inbound)) }
  func path(from origin: CGPoint, to target: CGPoint) -> Path? {
    CityRoadNetwork.DrivingRoutes(network: network, origin: origin, closures: closures).path(to: target).flatMap(path(centerline:)) }
  func parkingPath(_ spot: CityParkingSpot, departing: Bool, from origin: CGPoint?) -> Path? {
    let route = departing ? spot.route.outbound : spot.route.inbound, legs = route.segments
    guard let f = legs.first else { return nil }
    func plan(_ path: Path) -> Path? { checked(path) ?? detour(path) }
    if departing, case .lot = spot.target, legs.count > 1 {
      let e = legs[1], x = f.endX, y = f.endY, pivot = (x - (e.endX - x) / e.length * 1.30, y - (e.endY - y) / e.length * 1.30)
      return plan(.init(.init([(f.startX, f.startY), (x, y), pivot] + legs.dropFirst().map { ($0.endX, $0.endY) }), reverseLegs: 2)) }
    guard !departing, let p = origin else { return plan(.init(route)) }
    if abs(p.x - CityVehicleSystem.queueHead.x) > 0.01 {
      guard let center = center(p, cityOnly: true) else { return plan(.init(route)) }
      guard let line = CityRoadNetwork.DrivingRoutes(network: network, origin: center, closures: closures).path(to: spot.roadAccess),
        let suffix = legs.indices.min(by: { i, j in
          CGPoint(x: legs[i].endX, y: legs[i].endY).cityDistance(spot.roadAccess) < CGPoint(x: legs[j].endX, y: legs[j].endY).cityDistance(spot.roadAccess)
        }) else { return nil }
      let local = network.drivingPath(line).inbound.segments
      let join = CityWorldDirector.RouteMetrics([p.cityPair] + local.prefix(1).map { ($0.startX, $0.startY) }
        + local.map { ($0.endX, $0.endY) } + legs.dropFirst(suffix).map { ($0.endX, $0.endY) })
      return plan(.init(join))
    }
    let y = p.y + 0.16
    var points = [p.cityPair, (p.x, p.y + 0.12), (f.startX, y)]
    if f.startY > y { points.append((f.startX, f.startY)) }
    points.append(contentsOf: legs.lazy.map { ($0.endX, $0.endY) })
    return plan(.init(.init(points), entryRadius: 0.12)) } }
struct Driver: Sendable { static let maxYawRate: CGFloat = 2.4
  var path: CityMobilityGraph.Path
  let style: CityScale.Vehicle, cruise: CGFloat, start: Date
  var edge = 0, s: CGFloat = 0, speed: CGFloat = 0, distance: CGFloat = 0, admitted = false, staging = false, unused: CGFloat = 0
  var stop: Int?, waited: Double = 0, brake: Double = 0, yaw: CGFloat?
  var yielding = false, obstruction: CGFloat?
  var roadGap: CGFloat { obstruction.map { max(0, $0 - distance - style.length / 2 - 0.1) } ?? .infinity }
  mutating func apply(_ graph: CityMobilityGraph) {
    obstruction = graph.obstruction(self)
    guard obstruction != nil, !staging, let alternative = graph.detour(path, edge: edge, station: s) else { return }
    let h = heading
    (path, edge, s, distance, obstruction, stop, waited, yaw) = (alternative, 0, 0, 0, nil, nil, 0, atan2(h.dy, h.dx))
  }
  var lane: LaneEdge { path.edges[edge] }
  var position: CGPoint { lane.point(s) }
  private func facing(_ at: CGFloat) -> CGVector { lane.tangent(at).cityScaled(lane.reversing ? -1 : 1) }
  var heading: CGVector { yaw.map { .init(dx: cos($0), dy: sin($0)) } ?? facing(s) }
  var finished: Bool { !path.loops && distance >= path.length }
  var station: CGFloat { lane.origin + s }
  func pose(_ ahead: CGFloat) -> (CGPoint, CGVector) { if ahead > 0, !finished, ahead < lane.length - s { return (lane.point(s + ahead), facing(s + ahead)) }
    var future = self
    future.advance(ahead)
    return (future.position, future.heading) }
  mutating func advance(_ travel: CGFloat, dt: CGFloat? = nil) { let travel = min(travel, roadGap)
    guard travel > 0, !finished, !path.edges.isEmpty else { return }
    let h = heading, maximum = dt.map { $0 * Self.maxYawRate } ?? .infinity
    var left = dt == nil && path.loops ? travel.truncatingRemainder(dividingBy: path.length) : travel, budget = maximum, moved: CGFloat = 0, shift = false
    while left > 0 { let room = lane.length - s, k = abs(lane.curvature), step = min(left, room, k == 0 ? .infinity : budget / k)
      (s, distance, left, moved, budget) = (s + step, distance + step, left - step, moved + step, max(0, budget - step * k))
      guard step == room else { break }
      let reverse = lane.reversing
      if edge + 1 < path.edges.count { edge += 1 } else if path.loops { (edge, distance) = (0, 0); obstruction = obstruction.map { $0 - path.length } } else { (distance, unused) = (path.length, left)
        break }
      (s, shift) = (0, dt != nil && reverse != lane.reversing)
      if shift { break } }
    let angle = dt == nil ? 0 : h.turn(to: facing(s))
    yaw = abs(angle) > maximum + 1e-9 ? atan2(h.dy, h.dx) + min(maximum, max(-maximum, angle)) : nil
    if let dt { speed = finished || shift ? 0 : moved / dt } }
  mutating func advance(toward limit: CityTrafficControl.Limit, dt: TimeInterval) {
    let t = CGFloat(dt), next = min(limit.gap / t, max(speed - 9 * t, min(limit.speed, speed + 2.4 * t)))
    (speed, brake) = (next, next < speed - 0.02 * t || (limit.gap.isFinite && next < 0.08) ? 0.25 : max(0, brake - dt))
    advance(next * t, dt: t) }
  var desiredSpeed: CGFloat { var target = path.loops || staging ? cruise : min(cruise, max(0.65, (path.length - distance) * 1.7)), reach = -s
    for leg in path.edges[edge...] { if reach > 7 { break }
      if leg.reversing != lane.reversing { return min(target, max(0.20, safeSpeed(reach))) }
      if leg.curvature != 0 { target = min(target, safeTurnSpeed(reach, Self.maxYawRate / abs(leg.curvature))) }
      reach += leg.length }
    return target }
  private func safeTurnSpeed(_ gap: CGFloat, _ speed: CGFloat) -> CGFloat { gap <= 0.01 ? speed : safeSpeed(gap, leader: speed) }
  fileprivate func conflicts(with b: Driver, entering: Bool) -> Bool {
    if entering, b.lane.id == lane.id { return abs(station - b.station) < trafficHeadway(style, b.style) + 0.1 }
    let p = position, q = b.position
    if !entering, abs(p.x - q.x) >= 4 || abs(p.y - q.y) >= 4 { return false }
    let h = CityVehicleHeading(direction: heading).direction, k = CityVehicleHeading(direction: b.heading).direction
    if !entering, staging || b.staging {
      return CityVoxelVehicles.footprint(center: p, heading: h, style: style).intersects(CityVoxelVehicles.footprint(center: q, heading: k, style: b.style)) }
    return hits((p,h), b, (q,k)) }
  fileprivate func overlaps(_ r: CGRect) -> Bool { trafficBodiesOverlap(position, heading, style.length, style.width, r.cityCenter, .init(dx: 1,dy: 0), r.width, r.height) }
  fileprivate func hits(_ p: (CGPoint,CGVector), _ b: Driver, _ q: (CGPoint,CGVector)) -> Bool {
    trafficBodiesOverlap(p.0, p.1, style.length, style.width, q.0, q.1, b.style.length, b.style.width, padding: 0.004) } }
private func safeSpeed(_ gap: CGFloat, leader: CGFloat = 0) -> CGFloat { gap > 0.01 ? sqrt(leader * leader + 6.4 * gap) : 0 }
func trafficHeadway(_ a: CityScale.Vehicle, _ b: CityScale.Vehicle) -> CGFloat { (a.length + b.length) / 2 + 0.3 }
func trafficBodiesOverlap(_ a: CGPoint, _ ha: CGVector, _ la: CGFloat, _ wa: CGFloat, _ b: CGPoint, _ hb: CGVector, _ lb: CGFloat, _ wb: CGFloat, padding: CGFloat = 0) -> Bool {
  let d = a.toward(b), dot = abs(ha.dot(hb)), cross = abs(ha.cross(hb))
  func fits(_ h: CGVector, _ length: CGFloat, _ width: CGFloat, _ otherLength: CGFloat, _ otherWidth: CGFloat) -> Bool {
    abs(d.dot(h)) <= (length + dot * otherLength + cross * otherWidth) / 2 + padding && abs(d.cross(h)) <= (width + cross * otherLength + dot * otherWidth) / 2 + padding }
  return fits(ha, la, wa, lb, wb) && fits(hb, lb, wb, la, wa) }
struct CityTrafficControl: Sendable { enum Kind: Equatable, Sendable { case signal, stopSign }
  enum Aspect: Equatable, Sendable { case green, yellow, red }
  struct Control: Sendable { let intersection: CityRoadNetwork.Intersection, kind: Kind, phaseOffset: Double, approaches: [Int] }
  struct Approach: Sendable { let control: Int, direction: CGVector, roadHalf, crossHalf: CGFloat, stopLine: CGPoint, laneOffset: CGFloat, bar: CGRect, stopSign: Bool
    var right: CGVector { direction.cityNormal }
    var curbsideBeforeBar: CGPoint { stopLine.cityShift(right, roadHalf + CityRoadNetwork.sidewalkWidth(forHalf: roadHalf) * 0.5 - laneOffset) }
    func farRightCorner(of p: CGPoint) -> CGPoint { let pad = CityScale.sidewalkWidth * 0.5
      return p.cityShift(direction, crossHalf + pad).cityShift(right, roadHalf + pad) } }
  struct WalkCrossing: Sendable, Equatable { let start, end: CGFloat, crosswalk: Int }
  private struct Gate: Sendable { let control: Int, approach: Int?, heading: CGVector, half, setback: CGFloat }
  struct Tile: Sendable, Hashable { let x, y: Int
    init(x: Int, y: Int) { (self.x, self.y) = (x, y) }
    init(_ p: CGPoint) { self.init(x: Int(floor(p.x / 12)), y: Int(floor(p.y / 12))) }
    static func cover(_ r: CGRect, _ visit: (Tile) -> Void) { let lo = Tile(r.origin), hi = Tile(r.cityEnd)
      for y in lo.y...hi.y { for x in lo.x...hi.x { visit(Tile(x: x, y: y)) } }
  } }
  let controls: [Control], approaches: [Approach], crosswalks: [CityRoadNetwork.Crosswalk], walkSignals: [Int?]
  private let gates: [Tile: [Gate]], zebras: [Tile: [Int]], signalledBands: [(Int, CGRect)]
  var stopApproachCount: Int { approaches.lazy.filter(\.stopSign).count }
  static let stopBarWidth: CGFloat = 0.16, stopBarGap: CGFloat = 0.12, curbWait: CGFloat = 0.12, cycle = 18.4, stopSignDwell = 1.0
  private typealias Road = CityRoadNetwork
  private static let greenEnd = 7.0, yellowEnd = 8.6, zebraReach = Road.crosswalkSetback + Road.crosswalkDepth / 2
  static func stopDistance(crossHalf: CGFloat) -> CGFloat { crossHalf + Road.crosswalkSetback + Road.crosswalkDepth / 2 + stopBarGap + stopBarWidth / 2 }
  init(network: CityRoadNetwork) { var controls: [Control] = [], approaches: [Approach] = [], gates: [Tile: [Gate]] = [:], zebras: [Tile: [Int]] = [:]
    let roads = network.segments.filter(\.isGrid), threshold = Road.crosswalkMinimumHalfWidth, walks = network.crosswalks
    let headings: [CGVector] = [.init(dx: 1, dy: 0), .init(dx: -1, dy: 0), .init(dx: 0, dy: 1), .init(dx: 0, dy: -1)]
    junction: for j in network.intersections { let p = j.point, h = j.horizontalHalf, v = j.verticalHalf, index = controls.count, start = approaches.count
      var arms = [(CGFloat, Road.Segment?)](repeating: (0, nil), count: 4), incoming: [Gate] = []
      for road in roads where road.contains(p, tolerance: 1e-4) { guard road.layer == .city else { continue junction }
        let i = road.isHorizontal ? 0 : 2, s = road.station(p), a = s - road.range.lowerBound, b = road.range.upperBound - s
        if a > arms[i].0 { arms[i] = (a, road) }
        if b > arms[i+1].0 { arms[i+1] = (b, road) } }
      let major = h >= threshold, stop = min(h, v) < threshold
      let usable = arms.indices.filter { arms[$0].0 >= Self.stopDistance(crossHalf: $0 < 2 ? v : h) + 0.6 && arms[$0].1?.hasSidewalks == true }
      guard stop ? max(h,v) >= threshold && usable.contains(where: { ($0 < 2) != major })
        && arms.indices.contains(where: { arms[$0].0 > 0 && ($0 < 2) == major }) : usable.count >= 3 else { continue }
      for (i,d) in headings.enumerated() { let x = i < 2, cross = x ? v : h, setback = Self.stopDistance(crossHalf: cross)
        if stop && x == major { incoming.append(.init(control: index, approach: nil, heading: d, half: x ? h : v, setback: setback)) }
        else if usable.contains(i), let road = arms[i].1 {
          let lane = Road.rightLaneBounds(half: road.half, marking: road.marking), mid = (lane.lowerBound + lane.upperBound) / 2
          let center = p.cityShift(d, -setback).cityShift(d.cityNormal, mid), w = lane.upperBound - lane.lowerBound, t = Self.stopBarWidth
          let bar = CGRect(origin: center, size: .zero).insetBy(dx: -(x ? t : w) / 2, dy: -(x ? w : t) / 2)
          incoming.append(.init(control: index, approach: approaches.count, heading: d, half: road.half, setback: setback))
          approaches.append(.init(control: index, direction: d, roadHalf: road.half, crossHalf: cross, stopLine: center, laneOffset: mid, bar: bar, stopSign: stop)) } }
      let key = "traffic-signal:\(Int((p.x * 100).rounded())):\(Int((p.y * 100).rounded()))"
      controls.append(.init(intersection: j, kind: stop ? .stopSign : .signal, phaseOffset: CityWorldDirector.unitSeed(key) * 2.4, approaches: Array(start..<approaches.count)))
      Tile.cover(j.conflictBox.cityInset(-11)) { gates[$0, default: []].append(contentsOf: incoming) } }
    let signals = walks.enumerated().map { i, z -> Int? in Tile.cover(z.band.cityInset(-0.12)) { zebras[$0, default: []].append(i) }
      return gates[Tile(z.center)]?.first { g in let c = controls[g.control], d = c.intersection.point.toward(z.center), h = z.crossesHorizontal
        let half = h ? c.intersection.verticalHalf : c.intersection.horizontalHalf
        return c.kind == .signal && abs(h ? d.dy : d.dx) < 1e-4 && abs(abs(h ? d.dx : d.dy) - half - Road.crosswalkSetback) < 0.01
      }?.control }
    signalledBands = signals.indices.compactMap { signals[$0] == nil ? nil : ($0, walks[$0].band) }
    (self.controls, self.approaches, crosswalks, walkSignals, self.gates, self.zebras) = (controls, approaches, walks, signals, gates, zebras) }
  private func clock(_ i: Int, _ horizontal: Bool, _ date: Date) -> Double {
    CityWorldDirector.positiveRemainder(date.timeIntervalSinceReferenceDate + controls[i].phaseOffset - (horizontal ? Self.cycle / 2 : 0), Self.cycle) }
  func aspect(forApproach i: Int, at date: Date) -> Aspect { let a = approaches[i], t = clock(a.control, a.direction.dx != 0, date)
    return a.stopSign ? .red : t < Self.greenEnd ? .green : t < Self.yellowEnd ? .yellow : .red }
  func walkAllowed(crosswalk i: Int, at date: Date) -> Bool { walkSignals[i].map { clock($0, !crosswalks[i].crossesHorizontal, date) < Self.greenEnd } ?? true }
  func walkCrossings(along points: some Collection<CGPoint>) -> [WalkCrossing] { var result: [WalkCrossing] = [], travelled: CGFloat = 0, entered: Int?
    for (a, b) in zip(points, points.dropFirst()) { let length = a.cityDistance(b)
      defer { travelled += length }
      guard length > 1e-6 else { continue }
      for (i, r) in signalledBands { guard let (lo, hi) = citySegmentInterval(a, b, r), hi - lo > 1e-6 else { continue }
        let start = travelled + lo * length, end = travelled + hi * length
        if let last = result.last, last.crosswalk == i, abs(last.end - start) < 0.01 { result[result.count-1] = .init(start: last.start, end: end, crosswalk: i) }
        else if start <= 0.001 || (lo < 1e-6 && entered == i) { entered = i } else { result.append(.init(start: start, end: end, crosswalk: i)) } }
    }
    return result.sorted { $0.start < $1.start } }
  func walk(_ crossings: [WalkCrossing], next: inout Int, travelled: inout CGFloat, length: CGFloat,
        speed: CGFloat, time: TimeInterval, endingAt end: Date) -> (leftover: TimeInterval, waiting: Bool) { var left = time
    while true { let crossing = next < crossings.count ? crossings[next] : nil, target = crossing.map { max(travelled, $0.start - Self.curbWait) } ?? length
      let needed = Double(max(0, target - travelled) / speed)
      guard needed <= left else { travelled += speed * CGFloat(left)
        return (0, false) }
      (travelled, left) = (target, left - needed)
      guard let c = crossing else { return (left, false) }
      if let signal = walkSignals[c.crosswalk] { let t = clock(signal, !crosswalks[c.crosswalk].crossesHorizontal, end - left)
        let wait = t + Double(max(0, c.start - travelled) / speed) >= Self.greenEnd ? Self.cycle - t : 0
        if wait > 0, wait >= left { return (0, true) }
        left -= wait }
      next += 1 } }
  struct RoadState { struct Owner {
      let driver: String, entry: CGPoint, direction: CGVector, gap: CGFloat
      var slot = 0
      func index(in ids: [String]) -> Int? { ids.indices.contains(slot) && ids[slot] == driver ? slot : ids.firstIndex(of: driver) } }
    var owners: [Int: Owner] = [:], waiting: [String: (Int, Date)] = [:] }
  struct Limit { var speed: CGFloat, gap: CGFloat = .infinity, committed = false, forecast: (CGPoint, CGVector) = (.zero, .zero)
    mutating func stop(_ d: CGFloat, leader: CGFloat = 0) { (speed, gap) = (min(speed, safeSpeed(d, leader: leader)), min(gap, max(0, d))) } }
  fileprivate func canPause(_ car: Driver) -> Bool { let p = car.position, m = car.style.length / 2 + car.speed * car.speed / 18 + 0.25
    return gates[Tile(p)]?.contains { controls[$0.control].intersection.conflictBox.cityInset(-m).contains(p) } != true
      && !crosswalks.contains { $0.band.cityInset(-m).contains(p) } }
  typealias Occupied = (crosswalk: CityRoadNetwork.Crosswalk, walker: CGPoint)
  func occupied(_ walkers: [CGPoint]) -> [Occupied] { var result: [Occupied] = []
    for p in walkers { for i in zebras[Tile(p)] ?? [] where crosswalks[i].band.cityInset(-0.12).contains(p) { result.append((crosswalks[i], p)) } }
    return result }
  fileprivate func seedApproach(_ car: inout Driver, ordinal: Int) {
    let back = car.style.length / 2 + 1.5 + CGFloat(ordinal % 5) * (trafficHeadway(.serviceTruck, .serviceTruck) + 0.7)
    for offset in controls.indices { let j = controls[(ordinal + offset) % controls.count]
      guard j.kind == .signal else { continue }
      var prefix: CGFloat = 0
      for edge in car.path.edges { defer { prefix += edge.length }
        guard edge.curvature == 0 else { continue }
        for i in j.approaches { let a = approaches[i], d = edge.start.toward(a.stopLine), station = d.dot(a.direction)
          guard edge.heading.dot(a.direction) > 0.999, station >= back, station < edge.length, abs(d.cross(a.direction)) < a.roadHalf / 2 else { continue }
          let move = prefix + station - back - car.distance
          return car.advance(move < 0 ? move + car.path.length : move) } }
  } }
  private func gateAhead(_ car: Driver, _ p: CGPoint, _ h: CGVector) -> (Gate, CGFloat)? { guard !car.lane.reversing else { return nil }
    var best: (Gate, CGFloat)?
    for g in gates[Tile(p)] ?? [] where h.dot(g.heading) > 0.92 {
      let d = g.heading, reach = p.toward(controls[g.control].intersection.point), side = -d.cross(reach), gap = reach.dot(d) - g.setback - 0.14 - car.style.length / 2
      if side > 0.02, side < g.half + 0.15, gap >= -0.05, gap < min(7, best?.1 ?? .infinity), car.pose(max(0, gap)).1.dot(d) >= 0.9 { best = (g, max(0, gap)) } }
    return best }
  func limits(_ ids: [String], _ cars: inout [Driver], state: inout RoadState, nearby: [Tile: [Int]], pedestrians: [Occupied], at date: Date, dt: Double) -> [Limit] {
    var limits = cars.map { Limit(speed: $0.desiredSpeed, forecast: $0.pose(max($0.speed, 1) * 0.5)) }
    for (j,o) in state.owners { if let i = o.index(in: ids) {
        let car = cars[i], moved = o.entry.toward(car.position).dot(o.direction), zone = controls[j].intersection.conflictBox
        if (0..<o.gap + 0.5).contains(moved) || car.overlaps(zone.cityInset(-Self.zebraReach - 0.06)) { limits[i].committed = true
          continue } }
      state.owners[j] = nil }
    var winners: [Int: (i: Int, gap: CGFloat, since: Date)] = [:], waiting: [String: (Int, Date)] = [:]
    for (i, id) in ids.enumerated() { let car = cars[i], p = car.position, h = car.heading
      if !car.lane.id.turn { var leader: (CGFloat, Int)?
        _ = nearby.contains(near: p, radius: 10) { j in let b = cars[j], d = b.station - car.station
          if b.lane.id == car.lane.id, d > 0, d < min(7 + car.style.length, leader?.0 ?? .infinity) { leader = (d,j) }
          return false }
        if let (d,j) = leader { limits[i].stop(d - trafficHeadway(car.style, cars[j].style), leader: cars[j].speed) } }
      for (z,walker) in pedestrians { let d = p.toward(walker), band = z.band
        guard abs(z.crossesHorizontal ? h.dx : h.dy) > 0.5, d.dot(h) > 0, abs(d.cross(h)) < 1.3 else { continue }
        let gap = p.toward(band.cityCenter).dot(h) - (abs(h.dx) * band.width + abs(h.dy) * band.height + car.style.length) / 2 - 0.25
        if gap >= -0.2 && gap < 7 { limits[i].stop(gap) } }
      guard !limits[i].committed, let (g, gap) = gateAhead(car, p, h) else { (cars[i].stop, cars[i].waited) = (nil, 0)
        continue }
      let stopping = car.speed * car.speed / 6.4, j = g.control, eligible = g.approach.map { a in
        if !approaches[a].stopSign { return clock(j, g.heading.dx != 0, date) < (gap < stopping ? Self.yellowEnd : Self.greenEnd) }
        let dwell = (car.stop == a ? car.waited : 0) + (gap < 0.15 && car.speed < 0.08 ? dt : 0)
        (cars[i].stop, cars[i].waited) = (a, dwell)
        return dwell >= Self.stopSignDwell
      } ?? true
      guard gap <= max(0.4, stopping + car.speed * dt + 0.15) else { if !eligible { limits[i].stop(gap) }
        continue }
      let since = state.waiting[id].flatMap { $0.0 == j ? $0.1 : nil } ?? date, old = winners[j]
      waiting[id] = (j, since)
      if eligible, state.owners[j] == nil, limits[i].gap > gap + 0.1, old.map({ (since,id) < ($0.since,ids[$0.i]) }) != false,
         clearExit(car, i, g, gap, cars, nearby, pedestrians) { if let old { limits[old.i].stop(old.gap) }
        winners[j] = (i, gap, since)
      } else { limits[i].stop(gap) } }
    state.waiting = waiting
    for (j, win) in winners { let i = win.i, car = cars[i]
      guard win.gap <= max(0.1, (car.speed + 2.4 * dt) * dt) else { continue }
      state.owners[j] = .init(driver: ids[i], entry: car.position, direction: car.heading, gap: win.gap, slot: i)
      limits[i].committed = true }
    for (i,a) in cars.enumerated() { let p = limits[i].forecast, origin = a.position, h = a.heading
      if nearby.contains(near: origin, radius: 8, where: { j in
        guard i != j else { return false }
        let b = cars[j], q = limits[j].forecast, k = b.heading
        if !a.lane.id.turn, a.lane.id == b.lane.id, h == p.1, k == q.1 { return false }
        let other = b.position
        guard a.hits(p, b, (other,k)) || a.hits(p, b, q) else { return false }
        if limits[i].committed != limits[j].committed { return limits[j].committed }
        let d = origin.toward(other), my = d.dot(h), theirs = -d.dot(k)
        return my > theirs + 0.01 || (abs(my - theirs) <= 0.01 && ids[i] > ids[j])
      }) { limits[i].stop(0) } }
    return limits }
  private func clearExit(_ car: Driver, _ i: Int, _ gate: Gate, _ gap: CGFloat, _ cars: [Driver], _ nearby: [Tile: [Int]], _ walkers: [Occupied]) -> Bool {
    let box = controls[gate.control].intersection.conflictBox, clear = box.cityInset(-Self.zebraReach - hypot(car.style.length, car.style.width) / 2 - 0.06)
    var d = gap + gate.setback + car.style.length / 2, exit = car.pose(d)
    let maxD = d + clear.width + clear.height
    while clear.contains(exit.0), d < maxD { (d, exit) = (d + 0.4, car.pose(d + 0.4)) }
    return !nearby.contains(near: box.cityCenter, radius: max(clear.width, clear.height) + 3, where: { j in
      guard j != i else { return false }
      let b = cars[j], delta = exit.0.toward(b.position)
      return b.overlaps(box.cityInset(-0.1)) || (abs(delta.cross(exit.1)) < (car.style.width + b.style.width) / 2 + 0.06
        && abs(delta.dot(exit.1)) < trafficHeadway(b.style, car.style))
    }) && !walkers.contains { clear.contains($0.1) && abs(exit.0.toward($0.1).cross(exit.1)) < 1.2 } }
}
private extension Dictionary where Key == CityTrafficControl.Tile, Value == [Int] { func contains(near p: CGPoint, radius: CGFloat, where includes: (Int) -> Bool) -> Bool {
    let lo = Key(.init(x: p.x - radius, y: p.y - radius)), hi = Key(.init(x: p.x + radius, y: p.y + radius))
    return (lo.y...hi.y).contains { y in (lo.x...hi.x).contains { x in self[Key(x: x, y: y)]?.contains(where: includes) == true } }
} }
struct CityVehicleSystem { struct Dropoff: Equatable, Sendable { let jobID, plotID: String, position, walkAccess: CGPoint, date: Date }
  struct CommuteOrder: Equatable { enum Leg: Equatable { case arrival, pickup, departure }
    let plot, node: String, color: RGB
    var leg: Leg, since: Date }
  private var memoryOrders: [String: CommuteOrder] = [:]
  mutating func reconcileCommutes(_ orders: [String: CommuteOrder]) {
    guard orders != memoryOrders else { return }
    for id in memoryOrders.keys where orders[id] == nil { remove(id) }
    for (id, order) in orders where memoryOrders[id]?.leg != order.leg {
      if trips[id] == nil, order.leg != .departure {
        trips[id] = Trip(id: id, jobID: id, color: order.color, seed: Car.commuteSeed(jobID: id, slot: 0),
          node: order.node, plot: order.plot, label: order.node, phase: order.leg == .pickup ? .parked : .arriving, since: order.since)
        changed = true }
      if order.leg == .departure { trips[id]?.depart(order.since) } }
    memoryOrders = orders }
  private typealias Tile = CityTrafficControl.Tile
  private typealias Car = CityVehicle
  private typealias Spot = CityParkingSpot
  private enum Phase { case waiting, arriving, parked, leaving }
  private struct Trip { let id: String, jobID: String?, color: RGB, seed: Int, node: String
    var plot, label: String, phase: Phase, since: Date, origin: CGPoint? = nil, spot: Spot? = nil
    var user: String? = nil
    var overflow = false, release = false, handoff = false, fleetRank: Int?, packing = false
    var parked: Bool { phase == .parked }
    var service: Bool { jobID == nil }
    var reason: String { if !service { return "\(parked ? "Parked at" : phase == .leaving ? "Leaving" : "Arriving at") \(label)" }
      let work = packing ? (parked ? "Loading at the reserved berth" : "Dispatch pickup") : (parked ? "Repair crew deployed" : "Repair crew en route")
      return "\(phase == .leaving ? "Returning to depot" : work) · \(node)" }
    mutating func reserve(_ berth: Spot?, overflow: Bool = false) { (spot, self.overflow) = (berth, overflow)
      if overflow && !id.hasPrefix("memory:") { phase = .parked } }
    mutating func depart(_ date: Date) { if parked { (phase, since) = (.leaving, date) }
      (release, handoff) = (true, false) } }
  private struct Berth { let id: String, entry: QueueLedger.Entry, color: RGB, seed: Int, label: String, heading: CGVector, own: Bool
    var jobID: String { entry.job.id }
    var position, target: CGPoint?
    func footprint(at p: CGPoint) -> CGRect { CityVoxelVehicles.footprint(center: p, heading: heading, style: Car.roadStyle(forHash: seed),
      trailing: CGFloat(entry.trailers) * Car.trailerPitch) }
    func vehicle(at p: CGPoint, brake: Bool, date: Date, imminent: Bool = false, yielding: Bool = false) -> Car {
      let wait = entry.wait(at: date)
      let staging = Car.Staging(plotID: entry.primaryPlotID, position: entry.position, wait: wait, imminent: imminent && entry.position == 0, own: own, trailers: entry.trailers)
      return .init(id: id, x: p.x, y: p.y, alongX: abs(heading.dx) > abs(heading.dy), kind: .queued(color), voxelDirection: heading,
        reasonText: label, pendingJobID: jobID, braking: wait != .locked && (brake || entry.position > 0), commuteStyleSeed: seed,
        yieldingToResponse: yielding, staging: staging) }
  }
  private var trips: [String: Trip] = [:], drivers: [String: Driver] = [:], jobs: [String: String] = [:], curb: [String: Set<String>] = [:]
  private var queue: [Berth] = [], queueJobs: [QueueLedger.Entry] = [], queueOwner = ClusterIdentity(), anchors: [CGPoint] = [], queueChange: (Date, Bool)?, changed = true
  private var recentDropoffs: [Dropoff] = [], ferryClock: (date: Date, phase: Double, travel: Double, halted: Bool)?
  private var clock: Date?, layout: UUID?, signature: Int?, mobility: CityMobilityGraph?, road = CityTrafficControl.RoadState()
  private var commuteSpots: [String: [Spot]] = [:], fleetSpots: [String: Spot] = [:]
  private var rubble: [Tile: [CGRect]] = [:], lastRuins: [String: RuinTier] = [:], fleetFree = Set<String>(), fleetRepair = Set<String>()
  private var responses: [String: Response] = [:], responseIDs: [String] = [], responseNodes = Set<String>()
  private var proposal: Crash?, panic = false, lastTick = 0.0
  private struct Response { let id: String, kind: CityResponse, plot: String, corridor: CGRect, cell: Int?
    var driver: Driver, target: CityWorldAnchor? = nil, clearSince: Double? = nil, prevDistance: CGFloat = 0, departing = false
    var goal: CGPoint { driver.lane.end }
    var parked: Bool { driver.finished && !departing && (!kind.emergency || prevDistance == driver.distance) }
    mutating func backOut(_ dt: Double) {
      driver.distance = max(0, driver.distance - driver.cruise * dt)
      driver.s = driver.distance }
    func vehicle(alpha: Double) -> Car {
      let h = driver.heading, p = kind.emergency ? driver.lane.point(prevDistance + (driver.distance - prevDistance) * alpha) : driver.position
      return .init(id: id, x: p.x, y: p.y, alongX: abs(h.dx) >= abs(h.dy),
        kind: .ambient(direction: h, forward: true, brightness: 1), parked: parked,
        reasonText: "\(kind.label) · \(departing ? "Leaving" : parked ? "On scene" : "Responding")", braking: parked || driver.brake > 0,
        response: kind, incidentPlot: plot, hoseTarget: target) }
    func distance(at date: Date, still: Bool) -> CGFloat {
      let t = still ? 1 : CGFloat(min(1, max(0, date.timeIntervalSince(driver.start) / 1.36)))
      return driver.path.length * t * (1.25 - 0.25 * t * t * t * t) }
    mutating func advance(to distance: CGFloat, blocked: (Driver) -> Bool) {
      let reach = min(driver.path.length, distance)
      while driver.distance < reach {
        var next = driver
        let left = reach - driver.distance
        next.advance(min(0.19, left + (reach == driver.path.length ? 1e-8 : 0)))
        guard next.distance > driver.distance, !blocked(next) else { break }
        driver = next }
      driver.brake = driver.distance < reach || reach > driver.path.length * 0.82 ? 0.25 : 0 }
  }
  private static func fireReach(_ field: WorldField, from p: CGPoint, to i: Int) -> Int {
    guard let j = field.index(p) else { return .max }
    let dx = j % field.w - i % field.w, dy = j / field.w - i / field.w
    return dx * dx + dy * dy }
  private static func fireAt(_ field: WorldField, near p: CGPoint) -> (target: Int?, clear: Bool) {
    guard let cell = field.index(p) else { return (nil, true) }
    let x = cell % field.w, y = cell / field.w
    var target: Int?, peak: UInt8 = 0, clear = true
    for dy in max(-8, -y)...min(8, field.h - 1 - y) { for dx in max(-8, -x)...min(8, field.w - 1 - x) {
      let d = dx * dx + dy * dy
      if d > 64 { continue }
      let i = cell + dy * field.w + dx, fire = field.fire[i]
      if fire >= 13 { clear = false }
      if d <= 36, fire > peak { (target, peak) = (i, fire) }
    } }
    return (target, clear) }
  // Emergency routes reserve their own corridors. Only the fixed-step field can interrupt them.
  mutating func inputs(in world: WorldSnapshot, scape: CityScape, placement: CityPlacementPlan) -> WorldInputs {
    let field = world.field, now = world.simTime, dt = now - lastTick
    if dt <= 0 { responses.removeAll(); responseIDs.removeAll(); proposal = nil; panic = false }
    lastTick = now
    var inputs = WorldInputs(crashes: proposal.map { [$0] } ?? [])
    proposal = nil
    for id in responseIDs { guard var r = responses[id], r.kind.emergency else { continue }
      r.prevDistance = r.driver.distance
      if r.departing {
        if r.prevDistance == 0 { responses[id] = nil; continue }
        r.backOut(dt)
      } else if !r.driver.finished {
        let reach = min(r.driver.path.length, r.prevDistance + r.driver.cruise * dt)
        r.advance(to: reach) { field.index($0.position).map(field.blocksDriving) == true }
        r.departing = r.driver.distance + 1e-6 < reach
      } else if r.kind == .tow, let i = r.cell {
        r.clearSince = r.clearSince ?? now
        if let since = r.clearSince, now - since >= 8, field.fire[i] == 0 { inputs.clears.append(i); r.departing = true }
      } else {
        let fire = Self.fireAt(field, near: r.goal)
        r.clearSince = fire.clear ? r.clearSince ?? now : nil
        // Keep cooling the last hot spot while the crew checks for re-ignition.
        if let i = fire.target { r.target = world.anchor(i) }
        if let since = r.clearSince, now - since >= 5 { r.departing = true; r.target = nil }
        else if let i = fire.target ?? r.target.flatMap({ field.index(CGPoint(x: $0.x, y: $0.y)) }) { inputs.hoses.append(i) } }
      if dt > WorldClock.dt { r.prevDistance = r.driver.distance }
      responses[id] = r }
    var calls: [String: ServiceCall] = [:]
    for fire in world.fires where !responses.values.contains(where: { $0.kind == .fire && !$0.departing && Self.fireReach(field, from: $0.goal, to: fire.cell) <= 36 }) {
      calls["response-fire-\(fire.id)"] = .init(kind: .fire, plotID: fire.plotID, point: fire.point, age: 0) }
    for (cell, crash) in world.wrecks where responses["response-tow-\(cell)"] == nil {
      calls["response-tow-\(cell)"] = .init(kind: .tow, plotID: crash.id, point: field.center(cell), age: 0) }
    if !calls.isEmpty { dispatch(calls, scape, placement, field.closures, field: field) }
    return inputs }
  private(set) var lastTrafficSteps = 0
  static let maxTrafficSteps = 8
  private static let laneEntry = CityRoadNetwork.commuteLaneEntry, queueHeading = CGVector(dx: 0, dy: 1), queueShoulderX = CityBridge.centerX - CityRoadNetwork.bridgeQueueOffset
  private static let queueTailPitch = trafficHeadway(.serviceTruck, .serviceTruck) + 0.10
  private static func uniqueID(_ base: String, _ preferred: String?, _ available: (String) -> Bool) -> String { var id = preferred ?? base, suffix = 1
    while !available(id) { (id, suffix) = ("\(base)#\(suffix)", suffix + 1) }
    return id }
  private mutating func remove(_ id: String) { guard let trip = trips.removeValue(forKey: id) else { return }
    if let job = trip.jobID { curb[trip.plot]?.remove(id)
      if jobs[job] == id { jobs[job] = nil } }
    (drivers[id], changed) = (nil, true) }
  mutating func removePlot(_ id: String) { for car in curb[id] ?? [] { remove(car) } }
  static func occupiesCurb(_ job: ClusterJob) -> Bool { job.holdsAllocation }
  mutating func reconcile(plot: CityPlot, previous: Set<String>, current: Set<String>, queuedOrigins: [String: CityVehicle], endedJobs: Set<String>, date: Date, animate: Bool) {
    let p = plot.id, node = plot.node.name, present = plot.mode == .lit || plot.mode == .half ? current.subtracting(endedJobs) : []
    if plot.mode == .unknown { return removePlot(p) }
    for key in curb[p] ?? [] { guard let trip = trips[key], let job = trip.jobID, !present.contains(job) else { continue }
      if animate && !trip.overflow { trips[key]?.depart(date) } else { remove(key) } }
    for j in plot.node.jobs.sorted(by: { $0.id < $1.id }) where present.contains(j.id) { let id = j.id, label = "\(node) · \(id) · \(j.user)", origin = queuedOrigins[id]
      var t: Trip
      if let prior = jobs[id].flatMap({ trips[$0] }), origin == nil { t = prior } else { if let old = jobs[id] { remove(old) }
        let slot = max(0, plot.gpuIndex - 1) + (curb[p]?.count ?? 0) + (trips["fleet-\(node)"]?.plot == p ? 1 : 0)
        let seed = origin?.roadStyleHash ?? Car.commuteSeed(jobID: id, slot: slot), key = Self.uniqueID("\(p)|\(id)", origin?.id) { trips[$0] == nil }
        t = Trip(id: key, jobID: id, color: carColorRGB(for: id), seed: seed, node: node, plot: p, label: label, phase: .parked, since: date, user: j.user) }
      if t.plot != p { curb[t.plot]?.remove(t.id) }
      curb[p, default: []].insert(t.id)
      if !animate { (t.phase, t.handoff) = (.parked, t.handoff || origin != nil) } else if origin != nil || (t.plot == p && !previous.contains(id)) || t.phase == .leaving {
        (drivers[t.id], t.phase, t.since, t.handoff) = (nil, .arriving, date, true)
        t.origin = origin?.worldPosition == Self.laneEntry ? nil : origin?.worldPosition }
      (t.plot, t.label, t.release) = (p, label, false)
      (trips[t.id], jobs[id]) = (t, t.id) }
    changed = true }
  mutating func settle(at date: Date, reduceMotion: Bool) { if reduceMotion { settle(service: false) } }
  private mutating func settle(service: Bool) { for t in trips.values where t.service == service {
      if t.release || (!service && t.phase == .leaving) { remove(t.id) } else { trips[t.id]?.phase = .parked
        drivers[t.id] = nil } }
  }
  mutating func setQueue(_ jobs: [QueueLedger.Entry], own: ClusterIdentity = .init(), at date: Date, reduceMotion: Bool) {
    guard jobs != queueJobs || queueOwner != own else { return }
    (queueJobs, queueOwner, queueChange) = (jobs, own, (date, reduceMotion))
  }
  mutating func promoteQueuedCars(for events: [ClusterWorldEvent], scape: CityScape, at date: Date, reduceMotion: Bool) -> [String: [String: CityVehicle]] {
    var result: [String: [String: Car]] = [:]
    for case let .jobStarted(job, plots, true, _) in events { guard let i = queue.firstIndex(where: { $0.jobID == job.id }) else { continue }
      let berth = queue.remove(at: i)
      (queueChange, drivers[berth.id]) = ((date, reduceMotion), nil)
      queueJobs.removeAll { $0.job.id == job.id }
      guard let p = scape.allocations.primaryPlotID(for: job.id), plots.contains(p) else { continue }
      result[p, default: [:]][job.id] = berth.vehicle(at: berth.position ?? Self.laneEntry, brake: false, date: date) }
    return result }
  private mutating func placeQueue(_ positions: [CGPoint], scape: CityScape, graph: CityMobilityGraph, reset: Bool, date: Date) { let same = !reset && positions == anchors
    guard !same || queueChange != nil else { return }
    let (start, still) = queueChange ?? (date, true), clearing = trips.values.compactMap { t in t.origin.map { drivers[t.id]?.position ?? $0 } }
    var tickets = Dictionary(uniqueKeysWithValues: queueJobs.enumerated().lazy.map { ($1.job.id, $0) }), oldBerths: [Int: Berth] = [:]
    func blocked(_ p: CGPoint) -> Bool { clearing.contains { $0.cityDistance(p) < Self.queueTailPitch - 0.01 } }
    var next: [Berth] = [], taken = Set(trips.keys), index = 0
    next.reserveCapacity(queueJobs.count)
    for b in queue { if let i = tickets.removeValue(forKey: b.jobID) { oldBerths[i] = b } }
    var fronts: [String: [QueueFront]] = [:], offsets: [String: CGFloat] = [:]
    var used = trips.values.compactMap { $0.spot?.footprint } + responses.values.map(\.corridor)
    for (slot, entry) in queueJobs.enumerated() {
      let old = oldBerths[slot], j = entry.job, own = queueOwner.isOwn(j.user), id = Self.uniqueID("commuter-\(j.id)", old?.id) { taken.insert($0).inserted }
      let seed = entry.size != .single ? 9 : j.requestedGPUCount != nil ? (own ? 0 : 7) : old?.seed ?? Car.commuteSeed(jobID: j.id, slot: slot)
      let size = entry.size == .distributed ? "Multi-node" : "\(j.requestedGPUCount ?? 1)g"
      let label = "Queued · \(j.id) · \(entry.scope) · #\(entry.position + 1) · \(size) · \(j.reason.isEmpty ? "Waiting for resources" : j.reason)"
      let trailers = entry.trailers, style = Car.roadStyle(forHash: seed), trailing = CGFloat(trailers) * Car.trailerPitch
      let length = style.length + trailing
      var heading = Self.queueHeading, target: CGPoint?
      if entry.isHighway {
        while old?.position == nil, index + 1 < positions.count, blocked(positions[index]) { index += 1 }
        if positions.indices.contains(index + trailers) { target = positions[index] }
        index += 1 + trailers
      } else if let host = entry.primaryHost, entry.primaryPlotID != nil {
        if fronts[host] == nil { fronts[host] = Self.fronts(host: host, scape: scape) }
        var prefix: CGFloat = 0
        for f in fronts[host] ?? [] {
          defer { prefix += f.length }
          var distance = max(0, offsets[host, default: 0] - prefix)
          while distance + length <= f.length {
            let nose = f.head.cityShift(f.axis, -distance), point = nose.cityShift(f.axis, -style.length / 2)
            let box = CityVoxelVehicles.footprint(center: point, heading: f.axis, style: style, trailing: trailing)
            if !used.contains(where: box.intersects), !scape.roadNetwork.crosswalks.contains(where: { $0.band.intersects(box) }),
               !scape.parkingLots.contains(where: { $0.drivewayRect.intersects(box) }) {
              used.append(box)
              (target, heading, offsets[host]) = (point, f.axis, prefix + distance + length + 0.33)
              break
            }
            distance += 0.75
          }
          if target != nil { break }
        }
      }
      if let old, same, old.id == id, old.target == target, old.entry == entry, old.own == own { next.append(old); continue }
      var from = same && !still && old?.entry.primaryPlotID == entry.primaryPlotID ? old?.position : nil
      if from == nil, let target, still || !same || (!blocked(target) && !queue.contains { $0.position == target }) {
        from = !still && !entry.isHighway && j.submittedAt != nil && entry.wait(at: date) == .arriving ? target.cityShift(heading, -0.28) : target
      }
      if let from, let target, from != target, abs(from.toward(target).cross(heading)) < 0.1 {
        var car = Driver(path: .init(.init([from.cityPair, target.cityPair])), style: style, cruise: 3.8, start: start, admitted: true, staging: true)
        car.apply(graph)
        drivers[id] = car
      } else { drivers[id] = nil; if from != nil { from = target } }
      next.append(.init(id: id, entry: entry, color: carColorRGB(for: j.id), seed: seed, label: label, heading: heading, own: own,
        position: target == nil ? nil : from, target: target)) }
    for old in queue where !taken.contains(old.id) { drivers[old.id] = nil }
    (queue, queueChange, anchors) = (next, nil, positions) }
  private struct QueueFront { let head: CGPoint, axis: CGVector, length: CGFloat }
  private static func fronts(host: String, scape: CityScape) -> [QueueFront] {
    guard let block = scape.blocks.first(where: { $0.node.name == host }) else { return [] }
    let b = block.footprint, truck = CityScale.Vehicle.serviceTruck
    return scape.roadNetwork.segments.compactMap { r -> (Int, CGFloat, QueueFront)? in
      guard r.layer == .city, r.isGrid, r.hasSidewalks, r.gap(to: b) >= r.half - 0.01 else { return nil }
      let gap = r.gap(to: b), side: CGFloat = r.cross(b.cityCenter) > r.cross(r.a) ? 1 : -1
      guard gap <= r.verge + 4, r.half * 2 >= truck.width + 2 else { return nil }
      let lo = max(r.range.lowerBound + r.verge + 0.7, r.station(b.origin) + 0.3)
      let hi = min(r.range.upperBound - r.verge - 0.7, r.station(b.cityEnd) - 0.3)
      guard hi - lo >= truck.length else { return nil }
      let sign = r.isHorizontal ? side : -side, axis = CGVector(dx: r.isHorizontal ? sign : 0, dy: r.isHorizontal ? 0 : sign)
      // Prefer the two camera-facing shoulders; towers hide a queue staged behind them.
      let rank = (side < 0 ? 0 : 2) + (r.isHorizontal ? 0 : 1)
      return (rank, gap, QueueFront(head: r.point(along: sign > 0 ? hi : lo, offset: side * (r.half - truck.width / 2 - 0.08)),
        axis: axis, length: hi - lo))
    }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
  }
  private mutating func assignSpots(_ graph: CityMobilityGraph, reset: Bool) { guard changed || reset else { return }
    changed = false
    let ids = trips.values.compactMap { $0.service ? nil : $0.id }.sorted(), pools = commuteSpots
    var taken = Set<CityFootKey>(), overflow: [String] = []
    let staging = queue.compactMap { b in b.target.map(b.footprint) }
    let units = responses.values
    func claim(_ s: Spot) -> Bool { graph.permits(s.route) && !staging.contains(where: s.footprint.intersects)
      && !units.contains { $0.corridor.intersects(s.footprint) } && taken.insert(CityFootKey(s.center)).inserted }
    for id in ids { if reset || trips[id]?.overflow == true { trips[id]?.reserve(nil) }
      else if let spot = trips[id]?.spot { taken.insert(CityFootKey(spot.center)) } }
    for id in ids { guard let t = trips[id], t.spot == nil, !t.overflow else { continue }
      if let spot = pools[t.plot]?.first(where: claim) { trips[id]?.spot = spot } else { overflow.append(id) } }
    guard !overflow.isEmpty else { return }
    var pool = pools.keys.sorted().lazy.flatMap { pools[$0] ?? [] }.filter(claim).makeIterator()
    for id in overflow { let spot = pool.next()
      trips[id]?.reserve(spot, overflow: spot == nil) } }
  private mutating func fleet(_ scape: CityScape, _ ruins: [String: RuinTier], _ freeing: Set<String>, _ repairs: Set<String>,
    avoiding responding: Set<String>, _ reset: Bool, _ date: Date, _ still: Bool) {
    if reset || ruins != lastRuins || freeing != fleetFree || repairs != fleetRepair || responding != responseNodes {
      (lastRuins, fleetFree, fleetRepair, responseNodes) = (ruins, freeing, repairs, responding)
      rubble.removeAll(keepingCapacity: true)
      var desired: [String: Trip] = [:]
      for p in scape.plots { let ruin = ruins[p.id], node = p.node.name, id = "fleet-\(node)", repair = repairs.contains(p.id)
        if ruin == .collapsed, !p.isCivic { let r = p.footprint.cityInset(-4.2)
          Tile.cover(r) { rubble[$0, default: []].append(r) } }
        let packing = ruin == nil && !repair && freeing.contains(p.id)
        guard packing || !responding.contains(node) && (repair || ruin != nil), let spot = fleetSpots[node] else { continue }
        let rank = ruin.map { $0.rawValue + 1 } ?? (repair ? 1 : 0)
        if let old = desired[id], (old.fleetRank ?? 0, p.id) > (rank, old.plot) { continue }
        var t = trips[id] ?? Trip(id: id, jobID: nil, color: .init(r: 0, g: 0, b: 0), seed: 9, node: node, plot: p.id, label: "", phase: .waiting, since: date)
        (t.plot, t.spot, t.fleetRank, t.release, t.packing) = (p.id, spot, rank, false, packing)
        desired[id] = t }
      for t in trips.values where t.service && desired[t.id] == nil {
        if reset || still || t.phase == .waiting || (!t.packing && responding.contains(t.node)) { remove(t.id) } else { trips[t.id]?.depart(date) } }
      trips.merge(desired) { $1 } }
    if still { settle(service: true) } }
  private mutating func prepare(_ graph: CityMobilityGraph) { for t in trips.values where !t.parked && drivers[t.id] == nil {
      let leaving = t.phase == .leaving
      guard let spot = t.spot, let path = graph.parkingPath(spot, departing: leaving, from: t.origin) else { continue }
      drivers[t.id] = .init(path: path, style: Car.roadStyle(forHash: t.seed), cruise: t.service ? 4.8 : 6, start: t.since, admitted: leaving || t.origin != nil)
      if !leaving { trips[t.id]?.phase = .arriving } }
  }
  private mutating func prepareAmbient(_ scape: CityScape, _ date: Date, _ still: Bool, _ graph: CityMobilityGraph, _ world: WorldSnapshot?) {
    let traffic = scape.ambientTraffic, count = ambientTrafficCount(runningJobs: scape.runningJobs)
    for i in traffic.indices { let id = traffic.id(i)
      if i >= count || world?.wrecks.values.contains(where: { $0.id == id }) == true { drivers[id] = nil }
      else if drivers[id] == nil { var car = traffic.agent(i, at: date, still: still)
        if i.isMultiple(of: 2) { scape.trafficControl.seedApproach(&car, ordinal: i / 2) }
        for _ in 0..<32 { let p = car.position
          if !graph.closures.blocks(p, p), scape.trafficControl.canPause(car),
            !drivers.values.contains(where: { p.cityDistance($0.position) < trafficHeadway($0.style, car.style) + 0.4 }),
            !responses.values.contains(where: { $0.corridor.intersects(CityVoxelVehicles.footprint(center: p, heading: car.heading, style: car.style)) }) {
            car.admitted = true
            break }
          car.advance(2.65) }
        car.apply(graph)
        drivers[id] = car } }
  }
  private mutating func dispatch(_ calls: [String: ServiceCall], _ scape: CityScape, _ placement: CityPlacementPlan, _ closures: CityRoadClosures,
    field: WorldField? = nil, date: Date = .distantPast, walkers: [CGPoint] = []) {
    let missing = calls.keys.filter { responses[$0] == nil }.sorted()
    guard !missing.isEmpty else { return }
    let network = scape.roadNetwork
    var obstacles = closures.footprints + network.crosswalks.map { $0.band.cityInset(-0.14) } + network.intersections.map { $0.conflictBox.cityInset(-0.20) }
    obstacles += scape.parkingLots.map(\.drivewayRect) + placement.fleetSpots.values.map(\.footprint)
    obstacles += placement.trafficSignals.map(\.footprint) + placement.stopSigns.map(\.footprint)
    if field != nil {
      obstacles += placement.commuteSpots.values.flatMap { $0.map(\.footprint) }
      obstacles += responses.values.compactMap { $0.kind.emergency ? $0.corridor : nil }
    } else {
      obstacles += trips.values.compactMap { $0.spot?.footprint } + responses.values.map(\.corridor)
      obstacles += queue.compactMap { b in b.target.map { b.footprint(at: $0).union(b.footprint(at: b.position ?? $0)) } }
    }
    for id in missing {
        let call = calls[id]!, style = call.kind.style, focus = call.point
        let site = scape.plots.first(where: { $0.id == call.plotID })?.footprint ?? CGRect(origin: focus, size: .zero)
        let cell = field?.index(focus)
        var best: (score: CGFloat, lane: LaneEdge, corridor: CGRect)?
        for street in network.segments where street.isGrid && (street.layer == .city && street.hasSidewalks || call.kind == .tow && street.visible(above: scape.worldLayout.valley)) {
          let curb = CityMobilityGraph.responseCurb(street, style), lane = CityRoadNetwork.rightLaneOffset(half: street.half, marking: street.marking)
          let offset = street.cross(street.a), near = street.cross(site.cityCenter) < offset ? -curb : curb
          for frontage in [near, -near] {
          let side: CGFloat = frontage < 0 ? -1 : 1, towardCamera = offset + frontage >= street.cross(site.cityCenter)
          let crossGap = abs(street.cross(focus) - offset - frontage)
          guard curb > 0, crossGap < 25 else { continue }
          let half = style.length / 2 + 0.20, lo = street.range.lowerBound + half, hi = street.range.upperBound - half
          guard lo <= hi else { continue }
          let paved = street.strip(half: street.half), preferred = min(hi, max(lo, street.station(focus)))
          guard abs(preferred - street.station(focus)) < 15 else { continue }
          for i in 0..<25 { let shift = CGFloat((i + 1) / 2) * 0.78 * (i.isMultiple(of: 2) ? -1 : 1), s = preferred + shift
            guard (lo...hi).contains(s) else { continue }
            let p = street.point(along: s, offset: frontage), distance = p.cityDistance(focus)
            if call.kind == .fire, let field, let cell, Self.fireReach(field, from: p, to: cell) > 36 { continue }
            let base = call.kind == .tow ? distance : distance + (frontage == near ? 0 : 12) + (towardCamera ? 0 : 8) + (curb - lane >= style.width + 0.06 ? 0 : 4)
            for reach in [CGFloat(4.45), 2.65] {
              let score = base + (4.45 - reach)
              guard score < (best?.score ?? .infinity) else { break }
              // Shallow pull-in: one quantized heading, so the endpoint union covers the entire sweep.
              let shift = min(reach * 0.13, max(0, curb - lane)), axis = street.isHorizontal ? side : -side
              let start = street.point(along: s - axis * reach, offset: frontage - side * shift)
              let edge = LaneEdge(start, p, reversing: false), h = CityVehicleHeading(direction: edge.heading).direction
              let body = CityVoxelVehicles.footprint(center: p, heading: h, style: style)
              let corridor = body.union(body.offsetBy(dx: start.x - p.x, dy: start.y - p.y)).cityInset(-0.05)
              guard paved.contains(corridor), !obstacles.contains(where: corridor.intersects),
                field != nil || !drivers.values.contains(where: { $0.admitted && !$0.finished && $0.overlaps(corridor) }),
                !walkers.contains(where: corridor.cityInset(-0.14).contains) else { continue }
              best = (score, edge, corridor)
              break
            }
          } }
        }
        guard let best else { continue }
        responses[id] = .init(id: id, kind: call.kind, plot: call.plotID, corridor: best.corridor, cell: cell,
          driver: .init(path: .init(edges: [best.lane]), style: style, cruise: 5, start: date - call.age, admitted: true))
        obstacles.append(best.corridor)
    }
    responseIDs = responses.keys.sorted() }
  private mutating func moveServices(at now: Date, dt: Double, still: Bool, cars: [Driver], walkers: [CGPoint]) {
    for id in responseIDs { guard var r = responses[id], !r.kind.emergency, r.driver.start <= now else { continue }
      if r.departing {
        r.backOut(still ? .infinity : dt)
        responses[id] = r.driver.distance == 0 ? nil : r
        continue }
      guard !r.driver.finished else { continue }
      let target = r.distance(at: now, still: still)
      r.advance(to: dt > 0 ? min(target, r.driver.distance + r.driver.cruise * dt) : target) { car in
        let h = CityVehicleHeading(direction: car.heading).direction
        let foot = CityVoxelVehicles.footprint(center: car.position, heading: h, style: car.style).cityInset(-0.19)
        return walkers.contains(where: foot.contains) || cars.contains { car.conflicts(with: $0, entering: false) } }
      responses[id] = r } }
  private func responseGap(for car: Driver, at date: Date) -> CGFloat? {
    let p = car.position, h = car.heading, ownRadius = car.style.length / 2
    var gap: CGFloat?
    for response in responses.values {
      let r = response.driver, reach = p.toward(r.position), along = reach.dot(h), across = abs(reach.cross(h))
      guard along > -2.8, along < 8, across < 3.4 else { continue }
      // A driver ahead of the apparatus clears the lane; it must not yield in place.
      if !r.finished, along < 0, h.dot(r.heading) > 0.8, across < 1.25 { continue }
      let blocking = across < (car.style.width + r.style.width) / 2 + 0.12
      // Hold the adjacent approach only while equipment and crew are moving into position.
      let turnout = abs(h.dot(r.heading)) > 0.85 && across < 2.2
        && (response.kind.emergency ? !response.parked : date.timeIntervalSince(r.start) < 4.5)
      if along > 0 && (blocking || turnout) {
        let stop = max(0, along - ownRadius - r.style.length / 2 - 0.30)
        gap = min(gap ?? .infinity, stop)
      } else if gap == nil { gap = .infinity }
    }
    return gap
  }
  private mutating func advance(_ date: Date, _ control: CityTrafficControl, _ walkers: [CGPoint], _ ufo: CityUFOGroundNotice?,
    _ fleeing: [CGPoint], _ still: Bool) {
    let previous = clock ?? min(date, drivers.values.lazy.map(\.start).min() ?? date), elapsed = date.timeIntervalSince(previous)
    let ids = drivers.keys.sorted { (-(trips[$0]?.fleetRank ?? -1), $0) < (-(trips[$1]?.fleetRank ?? -1), $1) }
    let jump = still || elapsed > 1.25 || elapsed < 0, duration = jump ? 0 : elapsed, steps = min(Self.maxTrafficSteps, Int(ceil(duration * 30)))
    (clock, lastTrafficSteps) = (date, steps)
    if jump { road = .init()
      for id in ids { guard var c = drivers[id], !c.path.loops else { continue }
        let d = still ? c.path.length : max(0, date.timeIntervalSince(max(c.start, previous))) * c.cruise
        guard d > 0 else { continue }
        let before = c
        c.advance(d)
        if responses.values.contains(where: { c.conflicts(with: $0.driver, entering: false) }) { c = before }
        (c.admitted, c.speed, c.brake) = (false, 0, 0)
        drivers[id] = c } }
    let dt = duration / Double(max(1, steps)), pedestrians = control.occupied(walkers), fugitives = Dictionary(grouping: fleeing, by: Tile.init)
    var cars: [Driver] = [], names: [String] = [], merging: [CGFloat] = [], nearby: [Tile: [Int]] = [:]
    cars.reserveCapacity(ids.count)
    names.reserveCapacity(ids.count)
    for tick in 0..<max(1, steps) { let now = date - dt * Double(steps - tick - 1)
      cars.removeAll(keepingCapacity: true)
      names.removeAll(keepingCapacity: true)
      nearby.removeAll(keepingCapacity: true)
      merging.removeAll(keepingCapacity: true)
      for admitted in [true, false] { for id in ids {
          guard var c = drivers[id], c.admitted == admitted, !c.finished, c.start <= now else { continue }
          let p = c.position
          if !admitted { guard !nearby.contains(near: p, radius: 3, where: { c.conflicts(with: cars[$0], entering: true) }),
            !responses.values.contains(where: { c.conflicts(with: $0.driver, entering: false) }) else { continue }
            c.admitted = true
            drivers[id] = c }
          if let end = c.path.entryManeuverEnd, c.distance < end, let first = c.path.edges.first { merging.append(first.start.y) }
          nearby[Tile(p), default: []].append(cars.count)
          cars.append(c)
          names.append(id) } }
      moveServices(at: now, dt: dt, still: still, cars: cars, walkers: walkers)
      guard !cars.isEmpty else { continue }
      if dt == 0 {
        for i in cars.indices { let gap = responseGap(for: cars[i], at: now), stop = min(gap ?? .infinity, cars[i].roadGap)
          drivers[names[i]]?.yielding = gap != nil
          if stop < 5 { drivers[names[i]]?.brake = 0.25 }
          if stop == 0 { drivers[names[i]]?.speed = 0 } }
        continue
      }
      var limits = control.limits(names, &cars, state: &road, nearby: nearby, pedestrians: pedestrians, at: now, dt: dt)
      for i in cars.indices { var c = cars[i]
        let delta = min(dt, now.timeIntervalSince(c.start)), p = c.position
        guard delta > 0 else { continue }
        if c.staging, abs(p.x - Self.queueShoulderX) < 0.01, let end = c.path.edges.last?.end.y {
          for y in merging where p.y < y && y <= end { limits[i].stop(y - p.y - Self.queueTailPitch) } }
        if c.roadGap.isFinite { limits[i].stop(c.roadGap) }
        let responseGap = responseGap(for: c, at: now)
        c.yielding = responseGap != nil
        if let responseGap { limits[i].speed = min(limits[i].speed, 1.2)
          if responseGap.isFinite { limits[i].stop(responseGap) } }
        if ufo?.contains(p) == true, control.canPause(c) { limits[i].stop(0) }
        if rubble[Tile(p)]?.contains(where: { $0.contains(p) }) == true { limits[i].speed = min(1.4, limits[i].speed) }
        if !fugitives.isEmpty { Tile.cover(p.citySquare(8)) { tile in
            for person in fugitives[tile] ?? [] { let d = p.toward(person), h = c.lane.tangent(c.s), along = d.dot(h), across = abs(d.cross(h)) - c.style.width / 2
              guard along >= 0, along <= 7, across < 1.2 else { continue }
              if across < 0.4 { limits[i].stop(along - c.style.length / 2 - 0.6) } else { limits[i].speed = min(1.65, limits[i].speed) } }
        } }
        c.advance(toward: limits[i], dt: delta)
        if c.distance != cars[i].distance,
          nearby.contains(near: c.position, radius: 4, where: { i != $0 && c.conflicts(with: cars[$0], entering: false) })
          || responses.values.contains(where: { c.conflicts(with: $0.driver, entering: false) ||
            (c.overlaps($0.corridor) && !cars[i].overlaps($0.corridor)) }) { c = cars[i]
          (c.speed, c.brake, c.yielding) = (0, 0.25, responseGap != nil) }
        (cars[i], drivers[names[i]]) = (c, c) } }
  }
  private mutating func finish(_ scape: CityScape, _ date: Date) { recentDropoffs.removeAll { date.timeIntervalSince($0.date) > 4 }
    let gap = Self.queueTailPitch - 0.01
    for i in queue.indices { let b = queue[i]
      if let d = drivers[b.id] { queue[i].position = d.admitted || d.finished ? d.position : nil
        if d.finished { drivers[b.id] = nil }
      } else if b.position == nil, let p = b.target, !queue.contains(where: { $0.position.map { $0.cityDistance(p) < gap } == true }),
            !drivers.values.contains(where: { $0.admitted && abs($0.position.x - p.x) < CityScale.Vehicle.serviceTruck.width && abs($0.position.y - p.y) < gap }) {
        queue[i].position = p } }
    for var t in trips.values where drivers[t.id]?.finished == true || (t.parked && t.handoff) { if let d = drivers[t.id], d.finished {
        drivers[t.id] = nil
        let leaving = t.phase == .leaving
        if t.release && (leaving || d.unused >= (t.spot?.route.outbound.length ?? 0)) { remove(t.id)
          continue }
        (t.phase, t.origin, t.since) = (leaving ? .waiting : t.release ? .leaving : .parked, nil, date) }
      if t.parked, t.handoff, let job = t.jobID {
        let walk = t.spot?.walkAccess ?? scape.plots.first(where: { $0.id == t.plot }).map { CGPoint(x: $0.x + $0.w / 2, y: $0.y + $0.d + 0.4) } ?? CityBridge.join
        recentDropoffs.append(.init(jobID: job, plotID: t.plot, position: t.spot?.center ?? walk, walkAccess: walk, date: date))
        t.handoff = false }
      trips[t.id] = t } }
  mutating func frame(scape: CityScape, placement: CityPlacementPlan, date: Date, reduceMotion: Bool, riverTempo: Double, walkers: [CGPoint] = [],
            ufoNotice: CityUFOGroundNotice? = nil, ferry: CityVehicle? = nil, ruinTiers: [String: RuinTier] = [:], telemetry: CityTelemetryDirectives = .empty,
            fleeing: [CGPoint] = [], shamblers: [CGPoint] = [], layoutID: UUID? = nil, repairPlots: Set<String> = [], roadClosures: CityRoadClosures? = nil,
            directives: CityWorldDirectives? = nil) -> CityVehicleFrame {
    let streets = scape.ambientTraffic, reset = mobility == nil || (layout, signature) != (layoutID, streets.signature)
    let closures = roadClosures ?? directives?.world.field.closures ?? .empty
    var graph = (reset ? nil : mobility) ?? CityMobilityGraph(network: scape.roadNetwork)
    if reset { (layout, signature, anchors, clock, road) = (layoutID, streets.signature, [], nil, .init())
      drivers.removeAll(keepingCapacity: true)
      responses = responses.filter { $0.value.kind.emergency }
      (commuteSpots, fleetSpots) = (placement.commuteSpots, placement.fleetSpots) }
    if graph.closures.id != closures.id { graph.setDynamicClosures(closures)
      for id in drivers.keys where drivers[id]?.finished == false { drivers[id]?.apply(graph) }
      for (id, r) in responses where !r.kind.emergency && closures.footprints.contains(where: r.corridor.intersects) { responses[id]?.departing = true }
      changed = true }
    mobility = graph
    placeQueue(placement.queueAnchors, scape: scape, graph: graph, reset: reset, date: date)
    assignSpots(graph, reset: reset)
    let freeing = Set(telemetry.plots.lazy.filter { $0.value.freeingSoonSeconds != nil }.map(\.key))
    prepareAmbient(scape, date, reduceMotion, graph, directives?.world)
    var calls: [String: ServiceCall] = [:], responding = Set<String>()
    for call in directives?.services ?? [] {
      let id = "response-\(call.kind.rawValue)-\(call.plotID)"
      if call.age >= (calls[id]?.age ?? -.infinity) { calls[id] = call } }
    for (id, r) in responses where !r.kind.emergency && !r.departing &&
      (calls[id] == nil || responses.values.contains { $0.kind.emergency && $0.corridor.intersects(r.corridor) }) { responses[id]?.departing = true }
    if !calls.isEmpty { dispatch(calls, scape, placement, closures, date: date, walkers: walkers) }
    if responses.isEmpty { responseIDs.removeAll(keepingCapacity: true) }
    else { let plots = Set(responses.values.lazy.filter { !$0.departing && $0.kind != .tow }.map(\.plot))
      responding = Set(scape.plots.lazy.filter { plots.contains($0.id) }.map { $0.node.name }) }
    fleet(scape, ruinTiers, freeing, repairPlots, avoiding: responding, reset, date, reduceMotion)
    prepare(graph)
    advance(date, scape.trafficControl, walkers, ufoNotice, fleeing, reduceMotion)
    finish(scape, date)
    var ledger: [String: CityVehicleAsset] = [:], commute: [String: [Car]] = [:], deployments: [String: CGPoint] = [:], staged: [Car] = [], traffic: [Car] = []
    func order(_ t: Trip) -> (String, Int, String, String) { (t.plot, t.service ? 1 : 0, t.jobID ?? "", t.id) }
    for t in trips.values.sorted(by: { order($0) < order($1) }) {
      let d = drivers[t.id], spot = t.spot, p = t.parked ? spot?.center : d?.admitted == true ? d?.position : nil
      let phase: CityVehicleAsset.Phase = t.overflow ? .overflow : t.parked ? .parked : t.phase == .leaving ? .departing : p == nil ? .queued : .driving
      ledger[t.id] = .init(id: t.id, jobID: t.jobID, plotID: t.plot, phase: phase, position: p, spot: spot)
      guard let p, let spot else { continue }
      let h = t.parked ? spot.heading : d?.heading ?? spot.heading, kind: Car.Kind = t.service ? .service(packing: t.packing) : .commute(t.color)
      commute[t.plot, default: []].append(.init(id: t.id, x: p.x, y: p.y, alongX: abs(h.dx) >= abs(h.dy), kind: kind,
        voxelDirection: h, parked: t.parked, reasonText: t.reason, braking: (d?.brake ?? 0) > 0, commuteStyleSeed: t.seed,
        ownAllocation: !t.release && t.user.map(queueOwner.isOwn) == true, yieldingToResponse: d?.yielding == true))
      if t.service, t.parked, !t.packing { deployments[t.plot] = spot.walkAccess } }
    for b in queue { ledger[b.id] = .init(id: b.id, jobID: b.jobID, plotID: nil, phase: .queued, position: b.position, spot: nil)
      if let p = b.position { staged.append(b.vehicle(at: p, brake: (drivers[b.id]?.brake ?? 0) > 0, date: date,
        imminent: b.entry.plotIDs.contains(where: telemetry.ledger.handoff), yielding: drivers[b.id]?.yielding == true)) } }
    for i in streets.indices { let id = streets.id(i)
      guard let c = drivers[id] else { continue }
      ledger[id] = .init(id: id, jobID: nil, plotID: nil, phase: c.admitted ? .driving : .queued, position: c.admitted ? c.position : nil, spot: nil)
      if c.admitted { traffic.append(streets.vehicle(i, c)) } }
    if let d = directives, proposal == nil {
      let f = d.fantasy, field = d.world.field, monster = CGPoint(x: d.kaiju.x, y: d.kaiju.y)
      let roar = d.panicSources.contains(monster)
      var danger = false
      if roar || f.kaiju.skyBeam > 0 || !f.meteors.isEmpty || !shamblers.isEmpty {
        for car in traffic {
          let p = car.worldPosition
          guard let c = drivers[car.id], c.speed > 1, let i = field.index(p), field.flags[i] & WorldField.road != 0,
            !field.blocksDriving(i), (roar && p.cityDistance(monster) < 10) ||
            (f.kaiju.skyBeam > 0 && f.kaiju.target.map { p.cityDistance($0) < 9 } == true) ||
            f.meteors.contains(where: { $0.impact != nil && p.cityDistance($0.site) < 10 }) ||
            shamblers.contains(where: { p.cityDistance($0) < 1.65 }) else { continue }
          danger = true
          if !panic { proposal = .init(cell: i, id: car.id) }
          break } }
      panic = danger }
    for id in responseIDs { guard let response = responses[id], response.driver.start <= date else { continue }
      let car = response.vehicle(alpha: directives?.world.alpha ?? 1)
      traffic.append(car)
      ledger[id] = .init(id: id, jobID: nil, plotID: response.plot, phase: car.parked ? .parked : .driving, position: car.worldPosition, spot: nil)
    }
    return .init(assets: ledger, commuteByPlotID: commute, queue: staged, ambient: traffic,
      ferry: ferry ?? sampleFerry(date: date, reduceMotion: reduceMotion, speedMultiplier: riverTempo), recentDropoffs: recentDropoffs, repairDeployments: deployments) }
  static let queueHead = CGPoint(x: queueShoulderX, y: CityRoadNetwork.commuteEntry.y - queueTailPitch)
  static func queueAnchors(count: Int) -> [CGPoint] { (0..<max(0,count)).map { CGPoint(x: queueShoulderX, y: queueHead.y - CGFloat($0) * queueTailPitch) } }
  static func validatedQueueAnchors(occupancy: CityOccupancy) -> [CGPoint] {
    let roads: Set<CityOccupancy.Tag> = [.avenue, .road, .bridge], blocks: Set<CityOccupancy.Tag> = [.prop,.fixture,.parkedCar,.lamp,.building,.shop,.tree,.plot]
    let pavement = occupancy.footprints.lazy.filter { roads.contains($0.tag) }.map(\.rect), obstacles = occupancy.footprints.filter { blocks.contains($0.tag) }.map(\.rect)
    let polygons = occupancy.polygons.filter { blocks.contains($0.tag) }, usable = queueHead.y - CityBridge.deck.minY - CityScale.Vehicle.serviceTruck.length / 2
    func box(_ p: CGPoint) -> CGRect { CityVoxelVehicles.footprint(center: p, heading: queueHeading, style: .serviceTruck) }
    let merge = box(laneEntry)
    return queueAnchors(count: 1 + Int(floor(usable / queueTailPitch))).filter { p in let r = box(p).union(merge)
      guard !obstacles.contains(where: { $0.intersects(r) }), !polygons.contains(where: { $0.intersects(rect: r) }) else { return false }
      var clips: [CGRect] = []
      for road in pavement where road.intersects(r) { if road.contains(r) { return true }
        let clip = road.intersection(r)
        if !clip.isEmpty { clips.append(clip) } }
      let edges = Set(clips.flatMap { [$0.minX, $0.maxX] }).sorted()
      guard edges.first == r.minX, edges.last == r.maxX else { return false }
      clips.sort { $0.minY < $1.minY }
      return zip(edges, edges.dropFirst()).allSatisfy { left, right in var top = r.minY
        for c in clips where c.minX <= left && c.maxX >= right && c.minY <= top { top = max(top,c.maxY) }
        return top >= r.maxY } }
  }
  struct FerryDock: Sendable { static let mooringInset: CGFloat = 4
    let station, side, shoreline: CGFloat
    var anchor: CGPoint { point(0.15) }
    var mooring: CGPoint { point(-Self.mooringInset) }
    private func point(_ offset: CGFloat) -> CGPoint { .init(city: CityScape.riverPoint(station, lateral: side * (shoreline + offset))) } }
  static let ferryDock = FerryDock(station: 0.28, side: 1, shoreline: CityScape.riverHalfWidth(0.28)), ferryDockPause = 3.5
  enum PortCall: Equatable, Sendable { case crossing, docked(remaining: TimeInterval), diverted, halted(berthed: Bool) }
  private struct Sailing { let travel, phase, elapsed, approach: Double, from, to: CGFloat
    init(_ t: Double, _ duration: Double) { let leg = duration + ferryDockPause, cycle = CityWorldDirector.positiveRemainder(t, 2 * leg)
      (travel, phase, elapsed) = (duration, cycle, cycle < leg ? cycle : cycle - leg)
      (from, to) = cycle < leg ? (0.06, 0.94) : (0.94, 0.06)
      approach = duration * Double(abs(ferryDock.station - from) / abs(to - from)) }
    var ferry: Car { let dock = ferryDock.station, depart = approach + ferryDockPause, docked = elapsed >= approach && elapsed < depart
      let station = elapsed < approach ? from + (dock - from) * ease(elapsed / approach) : dock + (to - dock) * ease((elapsed - depart) / (travel - approach))
      let p = ferryPath(station), step: CGFloat = from < to ? 0.016 : -0.016
      return .init(id: "river-ferry", x: p.x, y: p.y, kind: .ferry(ahead: ferryPath(station + step), behind: ferryPath(station - step), station: station),
        reasonText: docked ? "Moored at the dock" : "Crossing the river", portCall: docked ? .docked(remaining: depart - elapsed) : .crossing) } }
  static func ferry(date: Date, reduceMotion: Bool, speedMultiplier: Double = 1) -> CityVehicle {
    Sailing(reduceMotion ? 0 : date.timeIntervalSinceReferenceDate, 20 / max(0.1, speedMultiplier)).ferry }
  mutating func sampleFerry(date: Date, reduceMotion: Bool, speedMultiplier: Double, halted: Bool = false) -> CityVehicle {
    let travel = 20 / max(0.1, speedMultiplier), old = ferryClock ?? (date: date, phase: date.timeIntervalSinceReferenceDate, travel: travel, halted: false)
    var s = Sailing(old.phase + (old.halted ? 0 : date.timeIntervalSince(old.date)), old.travel)
    if !halted, old.travel != travel { let dwell = min(Self.ferryDockPause, max(0, s.elapsed - s.approach)), leg = s.from < s.to ? 0 : travel + Self.ferryDockPause
      s = Sailing((s.elapsed - dwell) * travel / old.travel + dwell + leg, travel) }
    if ferryClock == nil || halted || old.halted || old.travel != s.travel { ferryClock = (date, s.phase, s.travel, halted) }
    var ferry = (reduceMotion ? Sailing(0, s.travel) : s).ferry
    if halted { ferry.portCall = .halted(berthed: ferry.isDocked)
      ferry.reasonText = "Ferry halted · abyssal surge" }
    return ferry }
  static func divertFerry(_ ferry: CityVehicle, around avoidance: CityRiverAvoidance?) -> CityVehicle {
    guard let avoidance, !ferry.isDocked, !ferry.isHalted, case let .ferry(a,b,s) = ferry.kind else { return ferry }
    func steer(_ p: CGPoint) -> CGPoint { avoidance.position(p, bankClearance: FerryDock.mooringInset) }
    let p = steer(ferry.worldPosition)
    return p == ferry.worldPosition ? ferry : Car(id: ferry.id, x: p.x, y: p.y, kind: .ferry(ahead: steer(a), behind: steer(b), station: s),
      reasonText: "Steering clear of the lagoon", portCall: .diverted) }
  static func ferryPath(_ station: CGFloat) -> CGPoint { if station == ferryDock.station { return ferryDock.mooring }
    let inset = CityScape.riverHalfWidth(station) - FerryDock.mooringInset, blend = ease(1 - abs(station - ferryDock.station) / 0.11)
    return .init(city: CityScape.riverPoint(station, lateral: ferryDock.side * inset * blend)) }
  private static func ease(_ fraction: CGFloat) -> CGFloat { let t = max(0, min(1, fraction))
    return t * t * (3 - 2 * t) }
  struct AmbientTraffic: Sendable { private struct Seed: Sendable { let id: String, route: Int, speed, start, brightness: Double, forward: Bool }
    private let routes: [CityRoadNetwork.DrivingPath], lanes: [(CityMobilityGraph.Path, CityMobilityGraph.Path)], seeds: [Seed]
    let signature: Int
    static let maximumDrivers = 40
    init(routes: [[(CGFloat, CGFloat)]], network: CityRoadNetwork) {
      let routes = routes.map { network.drivingPath($0.map(CGPoint.init(city:))) }, counts = routes.map { $0.length > 0 ? min(3, max(1, Int($0.length / 50))) : 0 }
      (self.routes, lanes) = (routes, routes.map { (.init($0.inbound, loops: true), .init($0.outbound, loops: true)) })
      var seeds: [Seed] = []
      for slot in 0..<(counts.max() ?? 0) {
        let ordered = routes.indices.filter { counts[$0] > slot }.map { (CityWorldDirector.unitSeed("far-traffic-order:\(slot):\($0)"), $0) }.sorted(by: <)
        for (_,i) in ordered where seeds.count < Self.maximumDrivers { func unit(_ key: String) -> Double { CityWorldDirector.unitSeed("far-traffic:\(i):\(slot):\(key)") }
          seeds.append(.init(id: "far-traffic-\(seeds.count)", route: i, speed: 2.2 + unit("speed") * 2, start: unit("start") * Double(routes[i].length),
            brightness: 0.4 + unit("brightness") * 0.6, forward: unit("direction") >= 0.5)) } }
      var hash = seeds.count &* 1_000_003 &+ routes.count
      for s in routes.lazy.flatMap({ $0.inbound.segments }) { for n in [s.startX, s.startY, s.length] { hash = hash &* 31 &+ Int((n * 1000).rounded()) } }
      (self.seeds, signature) = (seeds,hash) }
    fileprivate func id(_ i: Int) -> String { seeds[i].id }
    fileprivate var indices: Range<Int> { seeds.indices }
    fileprivate func agent(_ i: Int, at date: Date, still: Bool) -> Driver {
      let s = seeds[i], lane = lanes[s.route], length = Double(routes[s.route].length), path = s.forward ? lane.0 : lane.1
      let speed = CGFloat(s.speed), t = still ? 0 : date.timeIntervalSinceReferenceDate
      let station = CityWorldDirector.positiveRemainder(s.start + (s.forward ? s.speed : -s.speed) * t, length) / length
      var car = Driver(path: path, style: Car.roadStyle(forHash: cityStableByteHash(id(i))), cruise: speed, start: date, speed: speed)
      car.advance(CGFloat(s.forward ? station : 1 - station) * path.length)
      return car }
    fileprivate func vehicle(_ i: Int, _ car: Driver) -> CityVehicle { let s = seeds[i], p = car.position
      return .init(id: id(i), x: p.x, y: p.y, kind: .ambient(direction: car.heading, forward: s.forward, brightness: s.brightness),
        braking: car.brake > 0, yieldingToResponse: car.yielding) } }
}
enum CityVoxelVehicles { private static let unit = CityScale.groundTexelsPerWorldUnit
  private static let base: UInt32 = 0x303139, rubber: UInt32 = 0x25272d, chrome: UInt32 = 0x97a0a3, glass: UInt32 = 0x41616d, brass: UInt32 = 0xcbb477
  private static let head: UInt32 = 0xffe6af, tail: UInt32 = 0xff3028, brake: UInt32 = 0xff1a14, amber: UInt32 = 0xffad47
  private static let fireRed: UInt32 = 0xff3026, fireBlue: UInt32 = 0x438bff, fireWhite: UInt32 = 0xffeee6
  private static let town: [UInt32] = [0x508b8c, 0xb85e51, 0xc49b4f, 0xd4ccba, 0x65799e, 0x6a8262]
  private static let marigold: UInt32 = 0xE1A42B
  static func ferryLantern(for ferry: CityVehicle, night: Double) -> CityPixelLight? { guard night > 0.25 else { return nil }
    let p = CityVoxelWatercraft.ferryLanternPoint(ferry), u = Float(unit)
    return .init(position: SIMD3(Float(p.x), Float(p.y), Float(p.z)) * u, color: CityVoxelWatercraft.ferryLanternColor, radius: 4.2 * u, intensity: 1.25) }
  static func appearance(for car: CityVehicle, headlightsOn: Bool = false, hazardOn: Bool = false, braking: Bool = false) -> Appearance {
    let hash = car.roadStyleHash, style = car.roadStyle, paint: UInt32, jobVehicle: Bool
    let pennant = car.staging?.own == true
    switch car.kind {
    case let .commute(color), let .queued(color):
      paint = pennant || car.ownAllocation ? marigold : UInt32(color.r.rounded()) << 16 | UInt32(color.g.rounded()) << 8 | UInt32(color.b.rounded())
      jobVehicle = true
    case let .service(loading):
      (paint, jobVehicle) = (loading ? 0xc8aa63 : 0x829b6b, false)
    case .ambient:
      let coat = town[(hash / 10) % town.count], civilian = style == .taxi ? mix(0xdca746, coat, 0.16) : coat
      (paint, jobVehicle) = (car.response == .fire ? 0xc82b25 : car.response == .tow ? 0xffbd34 : car.response == .utility ? 0xf0a628 : car.response == .supply ? 0xb87c32 : civilian, false)
    case .ferry: preconditionFailure("The ferry is not a road vehicle") }
    let lights = car.canRunLights ? (headlightsOn ? 1 : 0) | (hazardOn ? 2 : 0) | (braking ? 4 : 0) : 0
    return .init(paint: paint, style: style, lights: lights, packing: car.response == .supply || car.kind == .service(packing: true), pennant: pennant,
                 trailers: car.staging?.trailers ?? 0, jobVehicle: jobVehicle, response: car.response) }
  static func hazardIsOn(at date: Date, reduceMotion: Bool, index: Int) -> Bool {
    reduceMotion || CityWorldDirector.positiveRemainder(date.timeIntervalSinceReferenceDate + Double(index) * 0.17, 0.7) < 0.32 }
  static func forEachLight(for car: CityVehicle, headlightsOn: Bool, hazardOn: Bool = false, _ visit: (SIMD3<Float>, UInt32, Float, Float, Int?) -> Void) {
    guard car.canRunLights, headlightsOn || hazardOn || car.braking || car.response == .fire else { return }
    let s = car.roadStyle, h = car.voxelHeading, d = h.direction, scale = Float(unit), surface = Float(car.surfaceZ), power: Float
    if case let .ambient(_,_,brightness) = car.kind { power = 0.55 + 0.45 * Float(brightness) } else { power = 1 }
    func light(_ f: Float, _ z: Float, _ color: UInt32, _ radius: Float, _ strength: Float, _ beam: Int? = nil, side: Float = 0) {
      visit(SIMD3(Float(car.x) + (f * Float(d.dx) - side * Float(d.dy)) / scale, Float(car.y) + (f * Float(d.dy) + side * Float(d.dx)) / scale,
        z / scale + surface), color, radius, strength * power, beam) }
    let front = Float(s.lengthTexels / 2 - 2) + 0.5, z: Float = s == .serviceTruck ? 13.5 : 12.5, b = car.braking
    if headlightsOn { light(front, z, 0xffce83, 4.2, 1.42, h.angle) }
    if headlightsOn || b { light(-front - 1, z, b ? brake : tail, b ? 1.05 : 0.75, b ? 0.58 : 0.34, (h.angle + 8) & 15) }
    if car.yieldingToResponse && b { light(-front - 3, z, brake, 1.88, 1.6) }
    if headlightsOn && s == .serviceTruck && car.response == nil { light(Float(axle(s) - 11), Float(s.heightTexels - 1), amber, 0.52, 0.38) }
    if headlightsOn && s == .taxi { light(-2, Float(s.heightTexels - 2), head, 0.42, 0.28) }
    if car.response == .fire {
      let color = hazardOn ? fireRed : fireBlue, side: Float = hazardOn ? -10 : 10
      light(14, 35, color, 4.8, 2.1, side: side)
      light(14, 35, fireWhite, 3.4, 1.42, side: -side)
      light(-front, 23, color, 2.75, 1.5)
    } else if hazardOn {
      if let response = car.response { light(response == .utility ? 8 : Float(axle(s) - 11), 33, 0xffae35, 4.2, 1.65) }
      else { for f in [front, -front] { light(f, z, amber, car.yieldingToResponse ? 1.44 : 0.90, car.yieldingToResponse ? 1.25 : 0.75) } }
    }
  }
  static func footprint(center p: CGPoint, heading h: CGVector, style s: CityScale.Vehicle, trailing: CGFloat = 0) -> CGRect {
    let x = abs(h.dx), y = abs(h.dy), length = s.length + trailing, w = x * length + y * s.width, d = y * length + x * s.width
    return CGRect(x: p.x - (w + h.dx * trailing) / 2, y: p.y - (d + h.dy * trailing) / 2, width: w, height: d) }
  private static func height(of car: CityVehicle) -> CGFloat { car.response == nil ? car.roadStyle.height : CityScale.world(car.response == .fire ? 37 : 34) }
  static func depthBox(for car: CityVehicle) -> CityWorldBox { car.groundFootprint.cityBox(car.surfaceZ, car.surfaceZ + height(of: car)) }
  static func projectedBounds(for car: CityVehicle) -> CGRect { let s = car.roadStyle, d = car.voxelHeading.direction, p = IsoProjection.project(car.x, car.y, car.surfaceZ)
    let slope = abs(d.dx + d.dy), rise = abs(d.dx - d.dy), x = (rise * s.length + slope * s.width) * IsoProjection.s / 2
    let y = (slope * s.length + rise * s.width) * IsoProjection.fy / 2, h = height(of: car) * IsoProjection.fz
    let bounds = CGRect(x: p.x - x, y: p.y - y - h, width: x * 2, height: y * 2 + h).cityInset(-IsoProjection.s / unit)
    guard car.staging != nil else { return bounds }
    let end = IsoProjection.project(car.x - d.dx * car.trailerLength, car.y - d.dy * car.trailerLength, car.surfaceZ)
    return bounds.union(bounds.offsetBy(dx: end.x - p.x, dy: end.y - p.y)).insetBy(dx: 0, dy: -IsoProjection.fz * CityScale.world(car.staging?.own == true ? 20 : 10))
  }
  private static func axle(_ s: CityScale.Vehicle) -> Int { (s.lengthTexels * 8 + 12) / 25 }
  // Merged scanlines of the four-, five- and six-texel wheel discs, relative to the axle.
  private static let wheelBands: [[(z: Int, half: Int, height: Int)]] = [
    [(-4,2,1), (-3,3,1), (-2,4,4), (2,3,1), (3,2,1)], [(-5,2,1), (-4,4,2), (-2,5,4), (2,4,2), (4,2,1)], [(-6,2,1), (-5,4,1), (-4,5,2), (-2,6,4), (2,5,2), (4,4,1), (5,2,1)]
  ]
  private static func mix(_ a: UInt32, _ b: UInt32, _ t: Double) -> UInt32 { func channel(_ shift: Int) -> UInt32 {
      let c = Double((a >> shift) & 255), d = Double((b >> shift) & 255)
      return UInt32((c + (d - c) * t).rounded()) << shift }
    return channel(16) | channel(8) | channel(0) }
  struct Appearance { let paint: UInt32
    fileprivate let style: CityScale.Vehicle, lights: Int, packing, pennant: Bool, trailers: Int, jobVehicle: Bool, response: CityResponse?
    var cacheKey: String { "road-vehicle.\(response?.rawValue ?? style.rawValue).\(paint).\(lights)\(packing ? ".cargo" : "")\(pennant ? ".pennant" : "")\(trailers > 0 ? ".\(trailers)bay" : "")\(jobVehicle && style == .serviceTruck ? ".job" : "")" }
    func build() -> CityVoxelStack { var s = CityVoxelStack()
      let e = style.lengthTexels / 2 - 2, w = style.widthTexels / 2 - 2, axle = CityVoxelVehicles.axle(style), r = style == .serviceTruck ? 6 : 5
      let tire = mix(rubber, 0x686571, 0.23), sill = mix(paint, base, 0.43), span = axle - r
      let running = lights & 1 != 0, hazard = lights & 2 != 0, braking = lights & 4 != 0, height = style.heightTexels
      func metal(_ boxes: (Int, Int, Int, Int, Int, Int, UInt32)...) { for (x,y,z,b,d,h,c) in boxes { s.box(x,y,z,b,d,h,c, material: .metal) } }
      func shell(_ x: Int, _ end: Int, _ width: Int, _ z: Int, _ h: Int, _ c: UInt32, bevel b: Int = 2) { let d = (width - b) * 2
        metal((x+b,-width,z,end-x-b*2,width*2,h,c), (x,b-width,z,b,d,h,c), (end-b,b-width,z,b,d,h,c)) }
      func lens(_ x: Int, _ y: Int, _ z: Int, _ a: Int, _ b: Int, _ c: Int, _ rgb: UInt32) {
        s.box(x,y,z,a,b,c,rgb, material: .glass, emission: hazard || response == .fire ? 255 : 0)
      }
      func wheel(_ x: Int, _ y: Int, _ radius: Int, _ depth: Int, _ c: UInt32) {
        for (z, half, h) in wheelBands[radius - 4] { s.box(x - half, y, r + z, half * 2, depth, h, c, ao: 21) } }
      func cab(_ rear: Int, _ front: Int, _ baseZ: Int, _ width: Int, _ c: UInt32, rake: Bool = false) {
        let shadow = mix(glass, 0x202e3c, 0.30), windshield = mix(glass, 0xa1bab9, 0.18), slope = SIMD3<Float>(0.71,0,0.71)
        let roof = mix(c, 0xf6e2b7, 0.21), frame = mix(c, base, 0.46), last = rake ? 2 : 3
        for i in 0...last { let x = rear + (rake ? i : 0), end = front - i * 2, z = baseZ + i * 2, w = width - (i == last ? 1 : 0), m = (x + end) / 2, depth = (w - 1) * 2
          s.box(x+1,1-w,z,end-x-2,depth,2,shadow, material: .glass)
          s.box(x,1-w,z,1,depth,2,rake ? shadow : frame, material: rake ? .glass : .metal, normal: rake ? .init(-0.86,0,0.51) : nil)
          s.box(end-1,1-w,z,1,depth,2,windshield, material: .glass, normal: slope)
          for y in [-w,w-1] { let shade = y < 0 ? shadow : glass
            metal((x,y,z,1,1,2,frame), (end-1,y,z,1,1,2,frame))
            s.box(x+1,y,z,(rake ? m : end-1)-x-1,1,2,shade, material: .glass)
            if rake { metal((m,y,z,1,1,2,frame))
              s.box(m+1,y,z,end-m-2,1,2,shade, material: .glass) } }
          if i == last { s.box(end,2-w,z+1,1,3,1,0x94b2b3, material: .glass, normal: slope)
            shell(x, end, w, z + 2, 1, roof, bevel: 1)
            metal((x+2,1-w,z+3,end-x-4,depth,1,mix(roof,0xf3e3bf,0.13))) } }
        for y in [-width-3,width+1] { metal((front-4,y,baseZ+1,3,2,2,frame), (front-4,y,baseZ+2,2,2,1,chrome), (front-4,y < 0 ? -width-1 : width,baseZ+1,1,1,1,frame)) } }
      metal((3-e,4-w,r-2,(e-3)*2,(w-4)*2,6,base))
      for sign in [-1,1] { let left = sign < 0, outer = (w + 1) * sign, hub = left ? outer - 1 : outer
        metal((-span,left ? -w : w-2,r+1,span*2,2,3,sill))
        for x in [-axle,axle] { wheel(x, left ? outer : outer - 4, r, 4, rubber)
          wheel(x, hub, r - 1, 1, tire)
          metal((x-2,hub,r-1,4,1,2,chrome), (x-1,hub,r-2,2,1,4,chrome)) } }
      shell(-e, e, w, r * 2 - 1, 4, paint)
      shell(1-e, e-1, w-1, r * 2 + 3, 2, mix(paint, 0xf2dfbc, 0.18))
      switch style {
      case .sedan, .taxi:
        let taxi = style == .taxi, z = height - (taxi ? 4 : 0), highlight = mix(paint, 0xe9d5b9, 0.26)
        for (start, end) in [(1-e, -14), (12, e-2)] { shell(start, end, w-1, 14, 2, highlight) }
        metal((16,-5,16,e-22,10,1,mix(highlight,paint,0.38)))
        cab(-21, 20, z-8, w-3, paint, rake: true)
        for y in [-w-1, w] { metal((-2,y,11,1,1,3,mix(paint,base,0.40)), (-13,y,13,3,1,1,brass), (4,y,13,3,1,1,brass))
          if taxi { for x in stride(from: 4-e, through: e-6, by: 4) { metal((x,y,11,2,1,1,base), (x+2,y,12,2,1,1,base)) } }
        }
        if taxi { metal((-7,-3,z,10,6,1,base))
          s.box(-6,-2,z+1,8,4,2,0xf1d692, material: .glass, emission: running ? 160 : 0)
          metal((-5,-1,z+3,6,2,1,0xffeac2)) }
      case .van:
        let warm = mix(paint, 0xece2c8, 0.72), dark = mix(paint, 0x34343c, 0.40), roof = mix(warm, 0xf5efd9, 0.45)
        for (z,h,c,b) in [(14,5,paint,0), (19,height-22,warm,0), (height-3,2,roof,1)] { shell(b-e, 6+b, w-b, z, h, c) }
        metal((3-e,6-w,height-1,1+e,2*(w-6),1,warm))
        shell(5, e-2, w-1, 14, 3, paint)
        cab(5, e-5, 17, w-2, paint)
        for y in [-w-1,w] { metal((4-e,y,17,e,1,1,dark), (7-e,y,19,e-6,1,2,paint), (-6,y,21,1,1,6,mix(warm,dark,0.40)),
              (-3,y,22,4,1,1,brass), (-19,y,23,6,1,2,mix(warm,paint,0.68))) }
        metal((-e-1,-9,20,1,18,7,mix(warm,paint,0.20)), (-e-2,-1,20,1,1,7,dark), (-e-2,-5,22,1,3,1,brass))
        if response == .utility {
          metal((4,-10,30,9,20,1,base), (-26,-9,31,22,2,2,dark), (-26,7,31,22,2,2,dark), (-25,-7,31,4,14,2,dark))
          lens(5,-9,31,7,18,3,amber)
          for y in [-w-1,w] { metal((-24,y,22,12,1,6,0xf5dfac), (-20,y,23,4,1,4,dark), (-23,y,19,15,1,2,0xe98a20)) }
        }
      case .serviceTruck where response == .fire:
        let stripe: UInt32 = 0xf5e7cd, panel: UInt32 = 0x59606a, roof: UInt32 = 0xf04735
        shell(2,e-2,w,16,4,paint)
        cab(2,e-7,20,w-1,paint)
        shell(2-e,0,w,16,12,paint)
        shell(3-e,0,w-1,28,3,roof)
        metal((5,-12,32,18,24,1,base), (-34,-6,31,32,2,4,chrome), (-34,4,31,32,2,4,chrome))
        for x in stride(from: -33, through: -3, by: 5) { metal((x,-4,33,2,8,2,stripe)) }
        for y in [-w-1,w] {
          metal((2-e,y,17,2*e-4,1,3,stripe), (6,y,23,2,1,1,chrome), (e-13,y,19,4,1,2,base))
          for x in [6-e,20-e,32-e] { metal((x,y,21,10,1,7,panel), (x+2,y,25,6,1,1,chrome)) }
          metal((-20,y,21,5,1,5,0xa8977b), (-20,y,23,3,1,1,base))
        }
        for y in stride(from: 1-w, to: w-2, by: 4) { metal((-e-1,y,17,1,2,4,stripe), (-e-1,y+2,19,1,2,4,0xec9a3e)) }
        lens(9,-12,33,10,11,4,hazard ? fireRed : fireWhite); lens(9,1,33,10,11,4,hazard ? fireWhite : fireBlue)
        for y in [-w+1,w-4] { lens(-e-1,y,23,1,3,3,hazard ? fireRed : fireBlue) }
      case .serviceTruck:
        let z = height - 2, cabPaint = jobVehicle || response == .supply ? paint : mix(paint, 0x62715b, 0.45)
        let beacon = axle - 11, x = 2-e, rail = w-3, wood: UInt32 = 0x9f7652, cap: UInt32 = 0xceba8c
        shell(1, e-2, w, 16, 3, cabPaint)
        cab(2, e-9, z-10, w-2, cabPaint)
        metal((beacon-5,-4,z,10,8,1,base))
        if response == .supply || response == .tow { lens(beacon-4,-4,z+1,8,8,4,amber) }
        else { s.box(beacon-4,-3,z+1,8,6,1,amber, material: .glass, emission: running ? 202 : 0) }
        metal((x,-rail-2,15,1-x,2*(rail+2),2,base))
        for i in 0..<4 { s.box(x+1,6*i-rail,17,-x-1,5,1,wood, material: .wood) }
        for y in [-rail,rail-2] { s.box(x+1,y,18,-x-3,2,3,wood, material: .wood) }
        metal((x,-rail,18,2,2*rail,4,cabPaint), (-2,-rail,18,2,2*rail,5,cabPaint))
        if response == .tow {
          metal((-11,-6,18,8,12,12,base), (x+1,-2,27,-x-6,4,4,paint), (x+1,-1,17,2,2,10,chrome), (x,-2,16,6,4,2,base))
          for y in [-rail,rail-2] { for i in stride(from: x, to: -6, by: 8) { metal((i,y,19,4,2,3,amber), (i+4,y,19,4,2,3,base)) } }
        } else if packing { CityVoxelProps.packedCrate(&s, x: x+5, y: -7, z: 18, size: 12)
          CityVoxelProps.packedCrate(&s, x: -13, y: 1, z: 18, size: 8)
          if response == .supply { metal((x+1,-rail,20,-x-3,2,1,0xe2bd72), (x+1,rail-2,20,-x-3,2,1,0xe2bd72))
            s.box(-15,-8,18,13,8,11,0x54797f, material: .metal)
            for y in [-8,-2] { metal((-15,y,28,13,2,2,0xdec884)) } }
        } else { metal((-16,-7,18,13,14,4,mix(cabPaint,base,0.22)), (-17,-7,22,14,14,1,cap), (-14,-8,19,2,1,3,brass), (x+12,0,18,8,6,4,base))
          s.box(x+13,1,22,6,4,1,wood, material: .wood) }
        for y in [-w-1,w] { for post in [x,x/2,-2] { metal((post,y < 0 ? -rail-1 : rail-1,17,2,2,5,base)) }
          metal((7,y,17,e-15,1,2,cap), (8,y,19,3,1,1,brass)) }
        for y in stride(from: 1-rail, to: rail, by: 4) { metal((x-1,y,18,1,2,2,cap)) } }
      if pennant { metal((-6,0,height-3,2,2,22,0x574232), (-21,0,height+16,16,2,4,0xFFC43D), (-16,0,height+12,11,2,4,0xFFE78A)) }
      for bay in 0..<trailers {
        let x = -(bay + 1) * 90
        metal((x-e+2, -2, 6, 96, 4, 4, base), (x-e, -w, 11, 2*e, 2*w, 6, paint))
        for station in [-22,17] { for y in [-w-1,w-3] { wheel(x+station, y, r, 4, rubber) } }
        for load in [-27,-9,9] { CityVoxelProps.packedCrate(&s, x: x+load, y: -w+2, z: 17, size: 15) }
        for y in [-w,w-2] { metal((x-e,y,17,2*e,2,3,sill), (x-6,y,20,12,2,2,amber)) }
      }
      for front in [true,false] { let x = front ? e : -e-1, z = r+6, lens = front ? head : braking ? brake : tail, lit = running || (!front && braking)
        let trim: UInt32 = front ? 0xb8b4a2 : 0x9e685f
        metal((x,2-w,z-4,1,(w-2)*2,2,chrome), (x,-4,z,1,8,2,base), (x+(front ? 1 : -1),-2,z-3,1,4,1,0xc9c4ad))
        for sign in [-1,1] { s.box(x,sign*(w-4)-2,z,1,4,3,lit ? lens : trim, material: .glass, emission: lit ? (front || braking ? 255 : 220) : 0)
          let siren = response == .fire, signal = siren ? (front && sign > 0 ? fireWhite : hazard ? fireRed : fireBlue) : amber
          s.box(x,sign < 0 ? -w : w-2,z,1,2,1,hazard || siren ? signal : 0xb98347, material: .glass, emission: hazard || siren ? 235 : 0)
          if hazard && response == nil { s.box(front ? x-4 : x,sign < 0 ? -w : w-2,z+3,5,2,2,amber, material: .glass, emission: 255) } }
        if !front && braking && response == nil { s.box(x,-6,z+4,2,12,2,brake, material: .glass, emission: 255) } }
      return s } }
}
extension CityRenderer { func enqueueCommuteCars(queue: inout CityLiveQueue, plan: CityRenderPlan, chasm: CGRect?, frame: CityFrameState,
              sample: CityPalette.Sample, band: ZoomBand, date: Date, hitSink: CitySceneHitSink?) { guard !frame.vehicles.commuteByPlotID.isEmpty else { return }
    let caster = shadowPainter(voxelFrame?.lighting ?? CityLighting.sample(palette: sample, storm: storm)), cull = plan.visibleRect.cityInset(-19)
    for plot in scape.sortedPlots {
      for car in frame.vehicles.commuteByPlotID[plot.id] ?? [] where cull.contains(IsoProjection.project(car.x, car.y, car.surfaceZ)) && chasm?.contains(car.worldPosition) != true {
        queue.shadows.add(on: car.surfaceZ > 0 ? CityBridgeArtwork.receiverID : nil) { caster.drawVehicle(context: &$0, car: car, sample: sample) }
        let box = vehicleDepthBox(car), sort = IsoProjection.sortKey(x: car.x, y: car.y), pickup = band != .province && car.kind == .service(packing: true)
        let hit = hitSink.map { _ in CitySceneEntity(id: "car-\(car.id)", anchor: .init(x: car.x, y: car.y, z: car.surfaceZ),
          sortKey: sort, box: box, projectedVisualBounds: pickup ? nil : vehicleVisualBounds(car), hitTarget: .commuteCar(car.id)) }
        let lights = car.queueLights(night: frame.policy.vehicleHeadlightsOn, at: date, still: reduceMotion)
        queue.enqueue(pickup ? .init(sortKey: sort, box: box) : hit ?? .init(sortKey: sort, box: box)) { [self] ctx in
          drawVehicle(context: &ctx, car: car, sample: sample, headlightsOn: lights.headlights, hazardOn: lights.hazards, hitSink: pickup ? hitSink : nil,
                hit: hit, locator: pickup && car.parked ? .pickup : nil) }
        if let t = CityWorldSimulation.eventProgress(since: frame.carHonks[car.id], duration: CityWorldSimulation.carHonkDuration, at: date) {
          enqueueHonk(queue: &queue, id: car.id, x: car.x, y: car.y, alongX: car.alongX, progress: t, surfaceZ: car.surfaceZ) } }
  } }
  func ferryVisualBounds(for ferry: CityVehicle) -> CGRect {
    CityVoxelWatercraft.ferryBox(center: ferry.worldPosition, angle: CityVoxelWatercraft.ferryAngle(ferry)).projectedBounds.cityInset(-1) }
  func drawFerryFX(context: inout GraphicsContext, lantern: CGPoint, horn: Date?, celebration: Double, celebrationElapsed: TimeInterval?, date: Date, sample: CityPalette.Sample) {
    func toot(_ progress: Double, _ intensity: Double, _ offset: CGFloat = 0) {
      let t = reduceMotion ? 0.3 : progress, source = CGPoint(x: lantern.x + offset, y: lantern.y - 4)
      var draw = context
      draw.opacity *= intensity
      for i in 0..<4 { let lag = max(0, t - Double(i) * 0.07), spread = 1.3 + lag * 3, p = CGPoint(x: source.x + Double(i - 1) * lag * 6, y: source.y - lag * 21)
        var steam = Path()
        CityPixelGrid.detail.addDisc(&steam, at: p, rx: spread, ry: spread, fringe: true)
        draw.fill(steam, with: .color(Color.white.opacity((0.46 - Double(i) * 0.07) * (1 - t)))) }
      CityWeatherFX.drawHornSpark(context: &draw, at: source, progress: t) }
    if let manual = CityWorldSimulation.eventProgress(since: horn, duration: 1.2, at: date) { toot(manual, 1) }
    else if let age = celebrationElapsed, celebration > 0.12, (0..<1.25).contains(age) { if age < 0.8 { toot(age / 0.8, celebration) }
      if age >= 0.55 { toot((age - 0.55) / 0.7, celebration, 2.5) } }
} }
