import CoreGraphics
import Foundation
import os
import SwiftUI
import WorldSim

/// Alternate sculpts over the shared service-truck collision hull.
enum RoadStyle: String, Sendable {
  case freightTruck, ambulance
  var paint: UInt32 { self == .freightTruck ? 0xE5E1D8 : 0xF4F4F0 }
  static let ambulanceStripe: UInt32 = 0xD8343C
}
struct CityVehicleHeading: Equatable, Sendable { let angle: Int
  init(direction d: CGVector) { angle = d.dy == 0 && d.dx != 0 ? (d.dx > 0 ? 0 : 8) : d.dx == 0 && d.dy != 0 ? (d.dy > 0 ? 4 : 12)
      : CityVoxelStack.angleStep(heading: atan2(d.dy, d.dx)) }
  var direction: CGVector { Self.directions[angle] }
  private static let directions = CityVoxelStack.directions.enumerated().map { angle, unit in let yaw = CityVoxelStack.heading(angleStep: angle)
    return CGVector(dx: unit.x == 0 ? 0 : cos(yaw), dy: unit.y == 0 ? 0 : sin(yaw)) } }
enum CityResponse: String, Equatable, Sendable { case fire, military, tow, utility, golem, kaiju, ufo, shuttle
  /// W44 M3 `.medical` channel: yields as `.emergency` traffic on the serviceTruck hull with the `RoadStyle.ambulance` paint row.
  case ambulance
  var isWalker: Bool { self == .golem || self == .kaiju }
  var isVehicle: Bool { self == .fire || self == .military || self == .tow || self == .utility || self == .ambulance }
  var style: CityScale.Vehicle { self == .utility ? .van : .serviceTruck }
  var thermalStandoff: ClosedRange<CGFloat> {
    let near = CityScale.kaijuReach + hypot(style.length / 2 + 0.2, style.width / 2)
    return near...(near + 8) }
  fileprivate var label: String { switch self {
    case .fire: "Fire engine"; case .military: "Hazmat truck"; case .tow: "Tow truck"; case .utility: "Utility van"; case .golem: "Moss Golem"
    case .kaiju: "Kaiju"; case .ufo: "UFO"; case .shuttle: "Works shuttle"; case .ambulance: "Ambulance" } } }
struct CityVehicle: Equatable, Identifiable, Sendable { enum Kind: Equatable, Sendable {
    case commute(RGB), pickup, queued(RGB)
    case ambient(direction: CGVector, forward: Bool, brightness: Double)
    case ferry(ahead: CGPoint, behind: CGPoint, station: CGFloat) }
  let id: String, x, y: CGFloat
  var alongX = true
  let kind: Kind
  var voxelDirection: CGVector? = nil, parked = false, reasonText = "", pendingJobID: String? = nil
  var portCall: CityVehicleSystem.PortCall = .crossing, braking = false, commuteStyleSeed: Int? = nil
  var ownAllocation = false, response: CityResponse? = nil, incidentPlot: String? = nil, yieldingToResponse = false
  struct Staging: Equatable, Sendable { let plotID: String?, position: Int, wait: QueueLedger.Wait, imminent, own: Bool, trailers: Int }
  var staging: Staging? = nil
  /// W43/W44 paint row over the serviceTruck hull (freight fleet trucks, ambulances). `loaded` = crates on the bed / patient aboard.
  var paintRow: RoadStyle? = nil, loaded = false
  /// Ambulance light bar for this frame (`CityVoxelVehicles.ambulanceBar`); dark for every other vehicle.
  var lightBar: CityVoxelVehicles.AmbulanceBar = .dark
  var isAmbulance: Bool { response == .ambulance || paintRow == .ambulance }
  func queueLights(night: Bool, at date: Date, still: Bool) -> (headlights: Bool, hazards: Bool) {
    guard let s = staging else {
      let pulse = (response != nil || yieldingToResponse) && CityVoxelVehicles.hazardIsOn(at: date, reduceMotion: still, index: cityStableByteHash(id) & 3)
      return (night || (response != nil && !parked), pulse) }
    let pulse = CityVoxelVehicles.hazardIsOn(at: date, reduceMotion: still, index: s.position)
    if s.wait == .locked { return (false, false) }
    return (s.imminent || s.position == 2 ? pulse : night && s.wait != .held, (s.wait == .starved || yieldingToResponse) && pulse) }
  var isDocked: Bool { switch portCall { case .docked, .halted(berthed: true): true; default: false } }
  var isHalted: Bool { if case .halted = portCall { true } else { false } }
  var worldPosition: CGPoint { .init(x: x, y: y) }
  var roadStyleHash: Int { if paintRow != nil { return 9 }
    if let response { return response == .utility ? 7 : 9 }
    return switch kind {
    case .queued, .commute: commuteStyleSeed ?? 0
    case .pickup: 9; case .ambient: commuteStyleSeed ?? (cityStableByteHash(id) & Int.max)
    case .ferry: preconditionFailure("The ferry is not a road vehicle") } }
  var roadStyle: CityScale.Vehicle { Self.roadStyle(forHash: roadStyleHash) }
  func roadDetail(_ detail: CityDetail) -> CityDetail.Style {
    if response != nil || staging != nil || ownAllocation || kind == .pickup { return .full }
    return detail.style(height: roadStyle.height, seed: roadStyleHash)
  }
  static func commuteSeed(jobID: String, slot: Int) -> Int { (cityStableByteHash(jobID) & 7) * 10 + (slot % 3 == 0 ? 0 : slot % 3 == 1 ? 7 : 9) }
  static func roadStyle(forHash hash: Int) -> CityScale.Vehicle { let i = (hash & Int.max) % 10
    return i < 5 ? .sedan : i < 7 ? .taxi : i < 9 ? .van : .serviceTruck }
  var trailerLength: CGFloat { CGFloat(staging?.trailers ?? 0) * Self.trailerPitch }
  static let trailerPitch = CityScale.world(90) * CityScale.Vehicle.scale
  var roadHull: (length: CGFloat, width: CGFloat, height: CGFloat) {
    if isAmbulance {
      typealias Bar = CityVoxelVehicles.AmbulanceBar
      let scale = CityScale.Vehicle.scale
      return (Bar.length, CityScale.world(Bar.widthTexels) * scale, CityScale.world(Bar.socketZ + 3) * scale)
    }
    let style = roadStyle
    return (style.length, style.width, response == nil ? style.height : CityScale.Vehicle.responseHeight(fire: response == .fire))
  }
  var groundFootprint: CGRect {
    let hull = roadHull
    return CityVoxelVehicles.footprint(center: worldPosition, heading: voxelHeading.direction,
                                       length: hull.length, width: hull.width, trailing: trailerLength)
  }
  private var travelDirection: CGVector? {
    if let voxelDirection { return voxelDirection }
    if case let .ambient(direction, _, _) = kind { return direction }
    return nil
  }
  /// Continuous travel yaw for lamp beams (the sprite itself still uses `voxelHeading`'s 16 views).
  var beamYaw: Double {
    guard let d = travelDirection else { return alongX ? 0 : .pi / 2 }
    return atan2(d.dy, d.dx)
  }
  var voxelHeading: CityVehicleHeading { .init(direction: travelDirection ?? .init(dx: alongX ? 1 : 0, dy: alongX ? 0 : 1)) }
  // Publish the deck sample with the pose. Lamps, body, hit box and
  // contact shadow must use the same height, even on a damaged span.
  var spanZ: Float?
  var surfaceZ: CGFloat {
    if case .ferry = kind { return 0 }
    if let spanZ { return CGFloat(spanZ) }
    return CityBridge.shared.surfaceZ(at: worldPosition)
  }
  var canRunLights: Bool {
    switch kind {
    case .ferry: false
    case .commute, .pickup: !parked
    case .queued, .ambient: true } } }
struct CityVehicleFrame: Sendable {
  let assets: [String: CityVehicleAsset]
  var commuteByPlotID: [String: [CityVehicle]]
  var queue, ambient: [CityVehicle]
  let ferry: CityVehicle, recentDropoffs: [CityVehicleSystem.Dropoff]
  var visitorsShown: [String: Int] = [:]
  mutating func conformToBridge(_ field: WorldField) {
    guard field.bridgeSag.contains(where: { $0 != 0 }) else { return }
    func seat(_ cars: inout [CityVehicle]) {
      for i in cars.indices {
        if let height = field.bridgeSurface(cars[i].worldPosition) { cars[i].spanZ = height }
      }
    }
    seat(&ambient)
    seat(&queue)
    var i = commuteByPlotID.startIndex
    while i != commuteByPlotID.endIndex {
      seat(&commuteByPlotID.values[i])
      commuteByPlotID.formIndex(after: &i)
    }
  }
}
struct CityVehicleAsset: Identifiable, Equatable, Sendable { enum Phase: Equatable, Sendable { case queued, driving, parked, departing, overflow }
  let id: String, jobID: String?, plotID: String?, phase: Phase, position: CGPoint?, spot: CityParkingSpot? }
struct CityParkingLot: Equatable, Sendable { struct Stall: Equatable, Sendable { let center: CGPoint, heading: CGVector, rect: CGRect }
  let id: String, rect, drivewayRect: CGRect, stalls: [Stall], aisleRect: CGRect, lampPositions, treePositions: [CGPoint], roadAccess, sidewalkAccess, aisleEntrance: CGPoint }
struct CityParkingSpot: Equatable, Sendable { enum Target: Equatable, Sendable { case lot(id: String, stall: Int), bay }
  let center: CGPoint, heading: CGVector, target: Target, roadAccess, walkAccess: CGPoint, route: CityPathGraph.RoundTrip
  var surfaceZ: CGFloat { CityBridge.shared.surfaceZ(at: center) }
  var footprint: CGRect { CityVoxelVehicles.footprint(center: center, heading: heading, style: .serviceTruck) } }
/// The garage has one animated frontier. A barricade refuses new reservations, not departures or committed arrivals.
struct CityGarage: Sendable {
  enum Phase: String, Sendable { case open, raising, draining, lowering }
  /// Decks clear the tallest parked body; ramps clear the widest.
  static let bodyHeight = Int((CityScale.Vehicle.serviceTruck.height * CityScale.groundTexelsPerWorldUnit).rounded(.up))
  static let slabDepth = 2, levelHeight = bodyHeight + slabDepth + 1
  static let rampWidth = Int((CityScale.Vehicle.serviceTruck.width * CityScale.groundTexelsPerWorldUnit).rounded(.up)) + 4
  static let buildSeconds = 30.0, rampGrade = 0.08
  private(set) var levels = 1, phase: Phase = .open, progress = 1.0
  private(set) var pressure = DurationIntegrator()
  var openLevels: Int { phase == .open ? levels : levels - 1 }
  var targetLevels: Int { 1 + Int(1.25 * log1p(pressure.age / 7_200)) }

  /// Replay observed demand without advancing every car for hours. A vacant imported
  /// lot has no occupied top deck; construction still follows the same integrator.
  mutating func observePressure(demand: Double, stalls: Int, seconds: Double) {
    var remaining = seconds
    while remaining > 0 {
      let dt = min(remaining, phase == .open ? 60 : 1)
      step(demand: demand, stalls: stalls, topInUse: false, dt: dt)
      remaining -= dt
    }
  }
  mutating func step(demand: Double, stalls: Int, topInUse: Bool, dt: Double) {
    guard stalls > 0 else { return }
    let load = demand / Double(stalls), available = Double(openLevels)
    // DurationIntegrator equilibrates for x < 1. Even a one-stall deficit must keep
    // accumulating time, or a nearly full garage can stall below its next deck forever.
    let pressureBand = Curve.ss(0.85, 1, load / available)
    if pressureBand > 0 || pressure.age > 0 { pressure.step(x: pressureBand, dt: dt, wake: 3_600) }
    // A new deck reduces utilization, not the demand that justified opening it.
    let surplus = levels > 1 && load <= 0.85 * Double(levels - 1) && targetLevels < levels
    switch phase {
    case .open:
      if load > available, targetLevels > levels { levels += 1; phase = .raising; progress = 0 }
      else if surplus { phase = .draining }
    case .raising:
      progress = min(1, progress + dt / Self.buildSeconds)
      if progress == 1 { phase = .open }
    case .draining:
      if !surplus { phase = .open }
      else if !topInUse { phase = .lowering }
    case .lowering:
      if !surplus { phase = .raising }
      else {
        progress = max(0, progress - dt / Self.buildSeconds)
        if progress == 0 { levels -= 1; phase = .open; progress = 1 }
      }
    }
  }

  func deckTexels(level: Int) -> Int {
    guard level > 0 else { return 0 }
    let fraction = level + 1 == levels ? 1 - (1 - progress) * (1 - progress) : 1
    return (level - 1) * Self.levelHeight + Int((Double(Self.levelHeight) * fraction).rounded())
  }
}

/// W43 civilian vehicle state. People, including freight couriers, remain in the world labor ledger.
struct CityFleet: Sendable {
  static let shiftSeconds = 1_800.0, dockSeconds = 40.0, portalSeconds = 2.0
  /// Lane capacity unit for admission. Bumper spacing is `Kind.headway`, and hull checks have the last word.
  static let laneSlot: CGFloat = 1.9
  static func carCount(population: Int) -> Int {
    // ceil(3N/16), in integers so exact multiples never round to an extra car.
    let n = max(0, population)
    return (n / 16) * 3 + (3 * (n % 16) + 15) / 16
  }
  static func truckCount(ioBytesPerSecond: Double) -> Int { 2 + Int(ceil(4 * log1p(max(0, ioBytesPerSecond) / 200_000_000))) }
  static func dispatchRate(band: Double, pulse: Double) -> Double { band * (1 + 2 * pulse) / 90 }
  static func berthCount(depth: Double) -> Int { 1 + Int(max(0, depth)) }
  static func admits(length: CGFloat, occupancy: Int, weight: Int) -> Bool { occupancy + weight <= Int(length / laneSlot) - 1 }

  enum Kind: Int, Sendable {
    case car, truck
    var weight: Int { self == .truck ? 2 : 1 }
    var style: CityScale.Vehicle { self == .truck ? .serviceTruck : .sedan }
    func headway(following lead: Kind) -> CGFloat { (style.length + lead.style.length) / 2 + 0.18 }
    var cruise: CGFloat { self == .truck ? 5 : 7 }
  }
  /// Each case is a distinct destination node in the lane layer, even when stalls share an aisle entrance.
  enum Sink: Hashable, Sendable {
    case stall(lot: Int, level: Int, index: Int), curb(Int), portal(Int)
    var isPortal: Bool { if case .portal = self { return true }; return false }
  }
  struct Slots: Sendable {
    private(set) var holders: [Sink: Int] = [:]
    private var nextStall = [Int: Int]()
    mutating func claim(lot: Int, stalls: Int, levels: Int, for id: Int) -> Sink? {
      guard stalls > 0 else { return nil }
      var cursor = nextStall[lot, default: 0]
      while cursor < levels * stalls {
        let sink = Sink.stall(lot: lot, level: cursor / stalls, index: cursor % stalls)
        cursor += 1
        if reserve(sink, for: id) { nextStall[lot] = cursor; return sink }
      }
      nextStall[lot] = cursor
      return nil
    }
    mutating func reserve(_ sink: Sink, for id: Int) -> Bool {
      guard holders[sink] == nil else { return false }
      holders[sink] = id; return true }
    mutating func release(_ sink: Sink) {
      holders[sink] = nil
      if case let .stall(lot, _, _) = sink { nextStall[lot] = 0 }
    }
  }
  struct Network: Sendable {
    struct Link: Sendable {
      let from, to: Int, length: CGFloat
      let offset: CGFloat
    }
    struct Lot: Sendable {
      let id: String, node: Int
      let stalls: [CityParkingLot.Stall]
      let rect: CGRect
      let aisle: CGPoint
    }
    struct Curb: Sendable { let node: Int, point: CGPoint, heading: CGVector }
    let points: [CGPoint], links: [Link], incoming: [[Int]], portals: [Int], lots: [Lot], curbs: [Curb]
    let docks: [String: [Int]], depot, gate: Int?
    let overflow: [[Int]]
    fileprivate var keepClear: [[ClosedRange<CGFloat>]]
    init(points: [CGPoint], links: [Link], portals: [Int], lots: [Lot], curbs: [Curb] = [],
         docks: [String: [Int]] = [:], depot: Int? = nil, gate: Int? = nil) {
      (self.points, self.links, self.portals, self.lots, self.curbs, self.depot, self.gate) =
        (points, links, portals, lots, curbs, depot, gate)
      var incoming = Array(repeating: [Int](), count: points.count)
      for (i, link) in links.enumerated() { incoming[link.to].append(i) }
      self.incoming = incoming
      // The centreline node itself is never storage. A front bumper waiting
      // on one arm must leave a clear path for a turn from another arm.
      let truck = CityScale.Vehicle.serviceTruck
      let reach = incoming.map { edges in
        let offset = edges.reduce(CGFloat.zero) { max($0, abs(links[$1].offset)) }
        return offset + truck.width / 2 + CityScale.Vehicle.maximumTurningRadius + CityTrafficControl.stopBarGap
      }
      keepClear = links.map { link in
        [0...reach[link.from], max(0, link.length - reach[link.to])...link.length]
      }
      // A curb beside one road may be in the path of the cross street.
      // A stopped truck there could neither leave nor let its blocker pass.
      let usable = curbs.map { curb in
        !links.contains { link in
          let a = points[link.from], b = points[link.to], axis = a.cityUnit(to: b)
          let center = a.cityMid(b).cityShift(axis.cityNormal, link.offset)
          return trafficBodiesOverlap(curb.point, curb.heading, truck.length, truck.width,
                                      center, axis, link.length + truck.length, truck.width, padding: 0.05)
        }
      }
      self.docks = docks.mapValues { $0.filter { usable[$0] } }
      overflow = lots.map { lot in curbs.indices.filter { usable[$0] && lot.aisle.cityDistance(curbs[$0].point) <= 12 }.sorted {
        (lot.aisle.cityDistance(curbs[$0].point), $0) < (lot.aisle.cityDistance(curbs[$1].point), $1) } }
    }
    func node(for sink: Sink) -> Int {
      switch sink { case let .stall(lot, _, _): lots[lot].node; case let .curb(i): curbs[i].node; case let .portal(i): portals[i] }
    }
    func position(for sink: Sink) -> (CGPoint, CGVector) {
      switch sink {
      case let .stall(lot, _, i): (lots[lot].stalls[i].center, lots[lot].stalls[i].heading)
      case let .curb(i): (curbs[i].point, curbs[i].heading)
      case let .portal(i): (points[portals[i]], .init(dx: 0, dy: 1)) }
    }
  }
  struct Freight: Sendable {
    let plotID: String, depth, band, pulse: Double
  }
  enum Event: Equatable, Sendable {
    case added(Int), removed(Int), entered(Int), exited(Int), departed(Int, Sink), arrived(Int, Sink)
  }
  enum Place: Equatable, Sendable {
    case offmap, parked(Sink), lane(Int)

    fileprivate var entryOrder: Int {
      switch self { case .parked: 0; case .offmap: 1; case .lane: 2 }
    }
    fileprivate var onRoad: Bool {
      switch self { case .offmap, .parked(.stall): false; case .lane, .parked: true }
    }
  }
  struct Vehicle: Sendable {
    let id: Int, owner: Int, kind: Kind, host: String
    init(id: Int, owner: Int, kind: Kind) { (self.id, self.owner, self.kind, host) = (id, owner, kind, "fleet-\(id)") }
    var place: Place = .offmap, trip = CityIntent<Sink>.Order()
    var target: Sink? { trip.destination }
    var lot: Int?, via: Int?
    var loaded = false, retiring = false, delivering = false, returning = false
    var dwell = 0.0, stationary = 0.0
    var station: CGFloat = 0, previous: CGFloat = 0, speed: CGFloat = 0
    // Lane ownership changes at a junction before the renderer consumes the tick.
    // Keep its actual starting pose even when the destination station is zero.
    var handoff: (point: CGPoint, heading: CGVector)?
    // A negative first-edge station is the remaining merge from a shoulder berth.
    var approach: CGPoint?
    var home: Sink?
    /// Paint that stays with the car on the road and in its stall.
    fileprivate var coat: Int { owner % CityVoxelVehicles.town.count }
    fileprivate func display(at point: CGPoint, heading: CGVector? = nil) -> CityVehicle {
      let truck = kind == .truck, onRoad = heading != nil
      let moving: Bool = if case .lane = place { onRoad } else { false }
      let heading = heading ?? .init(dx: 0, dy: 1)
      return CityVehicle(id: host, x: point.x, y: point.y, alongX: abs(heading.dx) >= abs(heading.dy),
        kind: onRoad ? .ambient(direction: heading, forward: true, brightness: 1) : .queued(carColorRGB(for: host)),
        parked: !moving, reasonText: onRoad ? (truck ? "Freight truck" : "Commute car") : "Waiting at highway portal",
        braking: moving && speed == 0, commuteStyleSeed: truck ? nil : coat * 10,
        paintRow: truck ? .freightTruck : nil, loaded: onRoad && loaded)
    }
  }
  struct Census: Equatable, Sendable {
    var network = 0, parked = 0, offmap = 0
    var total: Int { network + parked + offmap }
  }
  private struct Lane: Sendable {
    var ids: [Int] = [], weight = 0
    mutating func append(_ id: Int, weight: Int) { ids.append(id); self.weight += weight }
    mutating func pop(weight: Int) { ids.removeFirst(); self.weight -= weight }
  }
  private struct RouteKey: Hashable, Sendable { let goal, weight: Int }
  // A subset of `order`, maintained at place/shoulder transitions. Ordinals
  // survive roster growth and tail retirement; trucks precede cars at a tie.
  private struct OrderedIDs: Sendable {
    var members: [(id: Int, rank: Int)] = []
    mutating func insert(_ v: Vehicle) {
      let rank = 2 * v.owner + (v.kind == .truck ? 0 : 1)
      let index = members.firstIndex { $0.rank > rank } ?? members.count
      members.insert((v.id, rank), at: index)
    }
    mutating func remove(_ id: Int) { members.removeAll { $0.id == id } }
    mutating func transition(_ v: Vehicle, to place: Place) {
      guard v.place.onRoad != place.onRoad else { return }
      if place.onRoad { insert(v) } else { remove(v.id) }
    }
  }
  private var roadIDs = OrderedIDs(), shoulderIDs = OrderedIDs()
  let network: Network
  private(set) var garages: [CityGarage], vehicles: [Int: Vehicle] = [:], slots = Slots(), events: [Event] = []
  private(set) var census = Census(), seconds = 0.0
  private var lanes: [Int: Lane] = [:], order: [Int] = [], nextID = 0
  private var rosters: [[Int]] = [[], []] // Indexed by Kind; ordinals persist across changes in demand.
  private var requested = [0, 0], targetIDs: [Int] = []
  private var wave: [String: Double] = [:], portalReady: [Int: Double] = [:], routes: [RouteKey: [Int?]] = [:]
  private var demand: [Double], assignedWorkplaces: [Int] = [], assignedCars = 0
  private var closures = WorldSpace.Closures.empty, closedLanes = Set<Int>(), nextClosedLanes = Set<Int>()
  private var shoulder = [Int: CGPoint]()
  private var sweeps = WorldSpace(pitch: 6)
  private struct PassagePoint: Sendable {
    let edge: Int, station: CGFloat, hull: Locomotion.VehicleHull
  }
  private var passages: [Int: ArraySlice<PassagePoint>] = [:]
  init(network: Network) {
    self.network = network
    garages = Array(repeating: CityGarage(), count: network.lots.count)
    demand = Array(repeating: 0, count: network.lots.count)
  }

  /// The world calls this once per fixed tick. `workplaces` maps conserved commuter ordinals to lot indices.
  /// Use `crewAvailable` for authorizing departures and `emergencyEdges` for emergency right-of-way.
  mutating func step(dt: Double, population: Int, ioBytesPerSecond: Double, workplaces: [Int], freight: [Freight],
                     closures: WorldSpace.Closures = .empty, emergencyEdges: Set<Int> = [],
                     occupied: (Locomotion.VehicleHull) -> Bool = { _ in false },
                     crewAvailable: (Vehicle) -> Bool = { _ in true }) {
    guard dt > 0 else { return }
    seconds += dt
    events.removeAll(keepingCapacity: true)
    if closures != self.closures {
      self.closures = closures
      nextClosedLanes.removeAll(keepingCapacity: true)
      for (i, link) in network.links.enumerated() {
        if closures.blocks(network.points[link.from], network.points[link.to], exiting: true) { nextClosedLanes.insert(i) }
      }
      // Shoulder staging needs the new closures even when routing sees the same links.
      if nextClosedLanes != closedLanes {
        swap(&closedLanes, &nextClosedLanes)
        routes.removeAll(keepingCapacity: true)
      }
    }
    resize(.car, to: Self.carCount(population: population))
    resize(.truck, to: Self.truckCount(ioBytesPerSecond: ioBytesPerSecond))
    if order.count != vehicles.count {
      // Interleave before reserving stalls as well as before admitting lanes.
      // Otherwise the commuter backlog can claim every truck home and driver.
      let trucks = rosters[Kind.truck.rawValue], cars = rosters[Kind.car.rawValue]
      order.removeAll(keepingCapacity: true)
      order.reserveCapacity(vehicles.count)
      for i in 0..<max(trucks.count, cars.count) {
        if trucks.indices.contains(i) { order.append(trucks[i]) }
        if cars.indices.contains(i) { order.append(cars[i]) }
      }
    }
    updateLots(workplaces: workplaces, dt: dt)
    dispatch(freight, dt: dt, crewAvailable: crewAvailable)
    // Only dispatch and planning add targets. Recheck eligibility in each
    // later priority pass since an arrival may have cleared a target.
    targetIDs.removeAll(keepingCapacity: true)
    for id in order {
      guard var v = vehicles[id] else { continue }
      if case .lane = v.place {
        if v.target != nil { targetIDs.append(id) }
        continue
      }
      if v.retiring, v.place == .offmap {
        if let target = v.target { slots.release(target); v.trip.cancel(); vehicles[id] = v }
        continue
      }
      let dwell = v.dwell, needsTarget = v.target == nil
      if dwell > 0 { v.dwell = max(0, dwell - dt) }
      if needsTarget && v.dwell == 0 && crewAvailable(v) { plan(&v) }
      if dwell != v.dwell || (needsTarget && v.target != nil) { vehicles[id] = v }
      if v.target != nil { targetIDs.append(id) }
    }

    // Reserve each starting footprint before anyone moves. Both simulators
    // then see every committed part of the motion, not just the end pose.
    sweeps.reset()
    for (id, _) in roadIDs.members {
      guard let v = vehicles[id] else { continue }
      if let hull = roadHull(v) { reserve(hull, for: id) }
      if var path = passages[id] {
        guard requiresExit(v), case let .lane(edge) = v.place else { passages[id] = nil; continue }
        // Only the remaining approach is claimed. The previous hull above
        // already covers the rear; keeping the whole path pins followers.
        if let passed = path.lastIndex(where: { $0.edge == edge && $0.station <= v.station }) {
          path = path.suffix(from: path.index(after: passed))
          passages[id] = path
        }
        for point in path { reserve(point.hull, for: id) }
      }
    }
    advance(dt: dt, emergencyEdges: emergencyEdges, occupied: occupied)
    // Release sinks first, then admit egress before through traffic. A driver waits
    // on the approach edge until the exit has room, never inside the box.
    for id in targetIDs {
      guard var v = vehicles[id], v.target != nil, case .lane = v.place,
            let node = readyNode(for: v), let goal = goal(for: &v, at: node), node == goal else { continue }
      if canArrive(v, occupied: occupied) { finish(&v); vehicles[id] = v }
    }
    for priority in 0...2 {
      for id in targetIDs {
        guard var v = vehicles[id], v.target != nil, v.place.entryOrder == priority else { continue }
        enter(&v, emergencyEdges: emergencyEdges, occupied: occupied, crewAvailable: crewAvailable)
        vehicles[id] = v
      }
    }
    retireAtPortal()
  }

  private mutating func resize(_ kind: Kind, to target: Int) {
    let k = kind.rawValue, previous = requested[k]
    guard previous != target else { return }
    // Only the active/retiring boundary moves. Portal removals trim the
    // retiring suffix, never the active prefix; new vehicles start active.
    let end = min(rosters[k].count, max(previous, target))
    for i in min(previous, target)..<end {
      vehicles[rosters[k][i]]?.retiring = i >= target
    }
    requested[k] = target
    while rosters[k].count < target {
      vehicles[nextID] = Vehicle(id: nextID, owner: rosters[k].count, kind: kind)
      rosters[k].append(nextID)
      census.offmap += 1
      events.append(.added(nextID))
      nextID += 1
    }
  }
  private mutating func retireAtPortal() {
    // Remove only contiguous tails so the remaining residents keep their ordinals.
    var removed = Set<Int>()
    for k in rosters.indices where rosters[k].count > requested[k] {
      let count = rosters[k].reversed().prefix { id in
        vehicles[id]?.retiring == true && vehicles[id]?.place == .offmap
      }.count
      guard count > 0 else { continue }
      for id in rosters[k].suffix(count) {
        if let target = vehicles.removeValue(forKey: id)?.target { slots.release(target) }
        census.offmap -= 1
        events.append(.removed(id))
        removed.insert(id)
      }
      rosters[k].removeLast(count)
    }
    if !removed.isEmpty { order.removeAll(where: removed.contains) }
  }
  private func onShift(_ owner: Int) -> Bool {
    let phase = Double(SplitMix64.mix(UInt64(owner)) >> 11) / 0x1.0p53
    return Motion.cycle(seconds + phase * Self.shiftSeconds, period: Self.shiftSeconds) < Self.shiftSeconds * 0.5
  }
  private mutating func updateLots(workplaces: [Int], dt: Double) {
    // Only the active prefix contributes. Removing a retired tail cannot
    // change assignments; shifts, deliveries and garage motion still tick.
    let cars = requested[Kind.car.rawValue]
    if assignedCars != cars || assignedWorkplaces != workplaces {
      assignedCars = cars
      assignedWorkplaces = workplaces
      for lot in demand.indices { demand[lot] = 0 }
      for id in rosters[Kind.car.rawValue] {
        guard let v = vehicles[id] else { continue }
        let lot = v.retiring || workplaces.isEmpty ? nil : workplaces[v.owner % workplaces.count]
        if v.lot != lot { vehicles[id]?.lot = lot }
        if let lot { demand[lot] += 1 }
      }
    }
    var depotDemand: Double = 0
    if let depot = network.depot {
      depotDemand = demand[depot]
      for id in rosters[Kind.truck.rawValue] {
        if let v = vehicles[id], !v.retiring, !v.delivering { depotDemand += 1 }
      }
    }
    for lot in garages.indices {
      let stalls = network.lots[lot].stalls.count, level = garages[lot].levels - 1
      let topInUse = garages[lot].phase == .draining && (0..<stalls).contains {
        slots.holders[.stall(lot: lot, level: level, index: $0)] != nil
      }
      let total = lot == network.depot ? depotDemand : demand[lot]
      garages[lot].step(demand: total, stalls: stalls, topInUse: topInUse, dt: dt)
    }
  }
  private mutating func dispatch(_ freight: [Freight], dt: Double, crewAvailable: (Vehicle) -> Bool) {
    for plot in freight {
      let carry = (wave[plot.plotID] ?? 0) + dt * Self.dispatchRate(band: plot.band, pulse: plot.pulse)
      wave[plot.plotID] = carry
      guard carry >= 1, let berths = network.docks[plot.plotID] else { continue }
      var pending = carry
      for id in rosters[Kind.truck.rawValue] {
        guard pending >= 1 else { break }
        guard var v = vehicles[id], !v.retiring, !v.delivering, !v.returning, v.target == nil,
              case let .parked(sink) = v.place, crewAvailable(v) else { continue }
        for berth in berths.prefix(Self.berthCount(depth: plot.depth)) {
          guard reserve(.curb(berth), for: &v, from: network.node(for: sink)) else { continue }
          v.loaded = true; v.delivering = true; vehicles[id] = v; pending -= 1
          break
        }
      }
      wave[plot.plotID] = pending
    }
  }

  private mutating func plan(_ v: inout Vehicle) {
    guard !network.portals.isEmpty else { return }
    if case .lane = v.place { return }
    guard let origin = readyNode(for: v) else { return }
    let lot = v.kind == .car ? v.lot : network.depot
    let wantsHome = !v.retiring && (v.kind == .truck || onShift(v.owner))
    if wantsHome, let lot {
      if case let .parked(sink) = v.place, v.home == sink, !v.returning {
        switch sink {
        case let .stall(oldLot, level, _):
          if oldLot == lot && level < garages[lot].openLevels { return }
        case let .curb(index) where network.overflow[lot].contains(index):
          // Overflow is pulled back into a stall once one is free.
          _ = reserveStall(lot: lot, for: &v, from: origin)
          return
        case .curb: break
        case .portal: break
        }
      }
      if reserveStall(lot: lot, for: &v, from: origin) { return }
      for i in network.overflow[lot] {
        let sink = Sink.curb(i)
        if sink == v.home { break }
        if reserve(sink, for: &v, from: origin, via: v.returning ? network.gate : nil) { v.home = sink; return }
      }
    }
    guard case .parked = v.place else { return }
    let portal = v.owner % network.portals.count
    for offset in network.portals.indices {
      if reserve(.portal((portal + offset) % network.portals.count), for: &v, from: origin,
                 via: v.returning && !v.retiring ? network.gate : nil) { return }
    }
  }
  private mutating func reserveStall(lot: Int, for v: inout Vehicle, from node: Int) -> Bool {
    let via = v.returning ? network.gate : nil
    guard let goal = reachableDestination(network.lots[lot].node, from: node, via: via, weight: v.kind.weight) else { return false }
    guard let sink = slots.claim(lot: lot, stalls: network.lots[lot].stalls.count, levels: garages[lot].openLevels, for: v.id) else { return false }
    v.trip.assign(sink); v.via = goal; v.home = sink; return true
  }
  private mutating func reserve(_ sink: Sink, for v: inout Vehicle, from node: Int, via: Int? = nil) -> Bool {
    guard slots.holders[sink] == nil,
          let waypoint = reachableDestination(network.node(for: sink), from: node, via: via, weight: v.kind.weight),
          slots.reserve(sink, for: v.id) else { return false }
    v.trip.assign(sink); v.via = waypoint
    return true
  }
  /// Outer optional is route feasibility; inner optional is an unvisited waypoint.
  private mutating func reachableDestination(_ goal: Int, from: Int, via: Int?, weight: Int) -> Int?? {
    if let via, via != from {
      guard canReach(via, from: from, weight: weight), canReach(goal, from: via, weight: weight) else { return nil }
      return .some(via)
    }
    return canReach(goal, from: from, weight: weight) ? .some(nil) : nil
  }
  private mutating func canReach(_ goal: Int, from: Int, weight: Int) -> Bool {
    from == goal || nextEdge(from: from, to: goal, weight: weight) != nil
  }
  private mutating func nextEdge(from: Int, to: Int, weight: Int) -> Int? {
    let key = RouteKey(goal: to, weight: weight)
    if let cached = routes[key] { return cached[from] }
    let tree = network.routeTree(toward: to, weight: weight, closed: closedLanes)
    var next = [Int?](repeating: nil, count: network.points.count)
    for (id, link) in network.links.enumerated() where !closedLanes.contains(id) && tree.parents[link.from] == link.to
      && Self.admits(length: link.length, occupancy: 0, weight: weight)
      && tree.distances[link.from] == tree.distances[link.to] + link.length { next[link.from] = id }
    routes[key] = next
    return next[from]
  }

  private func roadHull(_ v: Vehicle) -> Locomotion.VehicleHull? {
    if case .parked(.stall) = v.place { return nil }
    guard let pose = groundPose(v, alpha: 1) else { return nil }
    return .init(center: pose.point, heading: CityVehicleHeading(direction: pose.heading).direction,
                 style: v.kind.style)
  }
  // The parallel through lane intentionally has a narrower margin on the
  // bridge. Reserve half of its spare width per side, never shrink a hull.
  fileprivate static let shoulderMargin = (CityRoadNetwork.bridgeQueueOffset - CityRoadNetwork.bridgeThroughOffset
                                          - CityScale.Vehicle.serviceTruck.width) / 2
  private static func overlaps(_ a: Locomotion.VehicleHull, _ b: Locomotion.VehicleHull) -> Bool {
    let axis = CityVehicleHeading(direction: b.heading).direction
    let parallel = abs(a.heading.cross(axis)) < 0.001 && CityBridge.deck.contains(a.center)
    return trafficBodiesOverlap(a.center, a.heading, a.style.length, a.style.width,
                                b.center, axis, b.style.length, b.style.width, padding: parallel ? shoulderMargin : 0.05)
  }
  /// Would the car reach somebody of the crowd?
  static func reaches(_ hull: Locomotion.VehicleHull, _ people: [CGPoint]) -> Bool { let side = hull.heading.cityNormal
    return people.contains { p in let d = hull.center.toward(p), along = d.dot(hull.heading); return along > 0 && along < hull.style.length / 2 + 0.4 && abs(d.dot(side)) < hull.style.width / 2 + 0.3 } }
  static func overlaps(_ hull: Locomotion.VehicleHull, in occupancy: WorldSpace) -> Bool {
    let p = SIMD3(Float(hull.center.x), Float(hull.center.y), hull.z)
    return occupancy.visitHulls(near: p, radius: Float(CityScale.Vehicle.maximumTurningRadius)) { other, _ in
      overlaps(hull, other)
    }
  }
  private mutating func reserve(_ hull: Locomotion.VehicleHull, for id: Int) {
    sweeps.insert(hull.center, .init(id: UInt32(id), kind: .car, radius: Float(CityScale.Vehicle.maximumTurningRadius),
                                    heading: hull.heading, style: hull.style))
  }
  private func blocked(_ hull: Locomotion.VehicleHull, for id: Int, occupied: (Locomotion.VehicleHull) -> Bool) -> Bool {
    occupied(hull) || sweeps.contains(near: hull.center, radius: 2 * CityScale.Vehicle.maximumTurningRadius + 0.1) { i in
      let other = sweeps.shapes[i]
      return other.id != UInt32(id) && Self.overlaps(hull, .init(center: sweeps.positions[i], heading: other.heading!, style: other.style!))
    }
  }
  fileprivate func addObstacles(to obstacles: inout WorldSpace) {
    for i in sweeps.positions.indices { obstacles.insert(sweeps.positions[i], sweeps.shapes[i]) }
  }
  private func canArrive(_ v: Vehicle, occupied: (Locomotion.VehicleHull) -> Bool) -> Bool {
    guard case let .curb(i) = v.target else { return true }
    var parking = v
    parking.place = .parked(.curb(i))
    return !blocked(roadHull(parking)!, for: v.id, occupied: occupied)
  }
  private func requiresExit(_ v: Vehicle) -> Bool {
    guard case let .lane(i) = v.place else { return false }
    return network.keepClear[i].contains { $0.contains(v.station) }
  }
  // Claim a continuous path to a legal waiting position *before* the nose
  // enters. A junction node is often between two zebras, not an exit.
  private mutating func passage(_ candidate: Vehicle, emergencyEdges: Set<Int>,
                                occupied: (Locomotion.VehicleHull) -> Bool) -> [PassagePoint]? {
    guard passages[candidate.id] == nil, requiresExit(candidate) else { return [] }
    var probe = candidate, path: [PassagePoint] = []
    while case let .lane(i) = probe.place {
      let link = network.links[i]
      if probe.station < link.length {
        probe.station = min(link.length, probe.station + CityScale.Vehicle.sedan.width / 2)
      } else {
        guard let goal = goal(for: &probe, at: link.to) else { return nil }
        if goal == link.to { return canArrive(probe, occupied: occupied) ? path : nil }
        let weight = probe.kind.weight
        guard let next = nextEdge(from: link.to, to: goal, weight: weight), !emergencyEdges.contains(next),
              Self.admits(length: network.links[next].length, occupancy: lanes[next]?.weight ?? 0, weight: weight) else { return nil }
        probe.place = .lane(next)
        probe.station = 0
      }
      probe.previous = probe.station
      let hull = roadHull(probe)!
      guard !blocked(hull, for: candidate.id, occupied: occupied) else { return nil }
      if case let .lane(edge) = probe.place {
        path.append(.init(edge: edge, station: probe.station, hull: hull))
      }
      if !requiresExit(probe) { break }
    }
    return path
  }
  private mutating func claim(_ path: [PassagePoint], for id: Int) {
    guard !path.isEmpty else { return }
    passages[id] = path[...]
    for point in path { reserve(point.hull, for: id) }
  }
  private mutating func advance(dt: Double, emergencyEdges: Set<Int>, occupied: (Locomotion.VehicleHull) -> Bool) {
    // Resolve competing lanes in the same order every tick, front to back
    // within each lane. Dictionary iteration cannot decide right of way.
    for (lead, _) in roadIDs.members {
      guard case let .lane(edge) = vehicles[lead]?.place, let lane = lanes[edge], lane.ids.first == lead else { continue }
      var leader: (station: CGFloat, kind: Kind)?
      for id in lane.ids {
        guard var v = vehicles[id] else { continue }
        v.previous = v.station
        v.handoff = nil
        let limit = leader.map { $0.station - v.kind.headway(following: $0.kind) } ?? network.links[edge].length
        let end = min(limit, v.station + v.kind.cruise * dt)
        while v.station < end {
          let last = v.station
          v.station = min(end, last + CityScale.Vehicle.sedan.width / 2)
          let hull = roadHull(v)!
          guard !blocked(hull, for: id, occupied: occupied),
                let path = passage(v, emergencyEdges: emergencyEdges, occupied: occupied) else { v.station = last; break }
          claim(path, for: id)
          reserve(hull, for: id)
        }
        v.speed = (v.station - v.previous) / dt
        v.stationary = v.speed == 0 ? v.stationary + dt : 0
        leader = (v.station, v.kind)
        vehicles[id] = v
      }
    }
  }
  private func readyNode(for v: Vehicle) -> Int? {
    switch v.place {
    case .offmap:
      return network.portals.isEmpty ? nil : network.portals[v.owner % network.portals.count]
    case let .parked(sink): return network.node(for: sink)
    case let .lane(i): return lanes[i]?.ids.first == v.id && v.station == network.links[i].length ? network.links[i].to : nil
    }
  }
  private func goal(for v: inout Vehicle, at node: Int) -> Int? {
    guard let target = v.target else { return nil }
    if v.via == node { v.via = nil }
    return v.via ?? network.node(for: target)
  }
  private mutating func enter(_ v: inout Vehicle, emergencyEdges: Set<Int>, occupied: (Locomotion.VehicleHull) -> Bool,
                              crewAvailable: (Vehicle) -> Bool) {
    guard let node = readyNode(for: v), let goal = goal(for: &v, at: node) else { return }
    if node == goal { if canArrive(v, occupied: occupied), crewAvailable(v) { finish(&v) }; return }
    guard let edge = nextEdge(from: node, to: goal, weight: v.kind.weight), !emergencyEdges.contains(edge) else { return }
    let weight = lanes[edge]?.weight ?? 0
    guard Self.admits(length: network.links[edge].length, occupancy: weight, weight: v.kind.weight) else { return }
    if let tail = lanes[edge]?.ids.last, let leader = vehicles[tail], leader.station < v.kind.headway(following: leader.kind) { return }
    if v.place == .offmap {
      guard seconds >= portalReady[node, default: 0] else { return }
      // A dispatched job owns the merge from the first shoulder berth to
      // the portal. Only active driver hulls are published here, not the
      // stationary queue; a waiting job must not starve inbound traffic.
      if network.points[node] == CityRoadNetwork.commuteEntry {
        let head = CityVehicleSystem.queueHead, entry = CityRoadNetwork.commuteLaneEntry
        let heading = CGVector(dx: 0, dy: 1)
        guard !occupied(.init(center: head, heading: heading, style: .serviceTruck)),
              !occupied(.init(center: head.cityMid(entry), heading: heading, style: .serviceTruck)) else { return }
      }
    }
    var entry = v
    entry.place = .lane(edge)
    entry.approach = shoulder[v.id]
    entry.station = 0
    if let origin = entry.approach {
      let link = network.links[edge], from = network.points[link.from]
      let start = from.cityShift(from.cityUnit(to: network.points[link.to]).cityNormal, link.offset)
      entry.station = -(abs(start.x - origin.x) + abs(start.y - origin.y))
    }
    entry.previous = entry.station
    let hull = roadHull(entry)!
    guard !blocked(hull, for: v.id, occupied: occupied),
          let path = passage(entry, emergencyEdges: emergencyEdges, occupied: occupied) else { return }
    // No debit for an unadmitted car: the exit, lane and portal must all
    // have room before a resident can leave their previous assignment.
    switch v.place {
    case .lane: entry.handoff = groundPose(v, alpha: 0)
    case .parked, .offmap:
      guard crewAvailable(v) else { return }
      entry.handoff = nil
    }
    if v.place == .offmap { portalReady[node] = seconds + Self.portalSeconds }
    roadIDs.transition(v, to: entry.place)
    leave(&v)
    lanes[edge, default: Lane()].append(v.id, weight: v.kind.weight)
    if shoulder.removeValue(forKey: v.id) != nil { shoulderIDs.remove(v.id) }
    v = entry
    v.stationary = 0
    claim(path, for: v.id)
    reserve(hull, for: v.id)
    census.network += 1
  }
  private mutating func leave(_ v: inout Vehicle) {
    switch v.place {
    case .offmap: census.offmap -= 1; events.append(.entered(v.id))
    case let .parked(sink): slots.release(sink); census.parked -= 1; events.append(.departed(v.id, sink))
    case let .lane(edge):
      lanes[edge]?.pop(weight: v.kind.weight)
      if lanes[edge]?.ids.isEmpty == true { lanes[edge] = nil }
      census.network -= 1
    }
  }
  private mutating func finish(_ v: inout Vehicle) {
    guard let sink = v.target else { return }
    passages[v.id] = nil
    let destination: Place = sink.isPortal ? .offmap : .parked(sink)
    roadIDs.transition(v, to: destination)
    leave(&v)
    v.place = destination
    v.trip.cancel(); v.speed = 0; v.stationary = 0
    if sink.isPortal {
      slots.release(sink); v.home = nil; v.returning = false
      census.offmap += 1; events.append(.exited(v.id))
    } else {
      census.parked += 1; events.append(.arrived(v.id, sink))
      if let hull = roadHull(v) { reserve(hull, for: v.id) }
      if v.delivering {
        v.dwell = Self.dockSeconds; v.loaded = false; v.delivering = false; v.returning = true
      } else { v.returning = false }
    }
  }

  /// Empty reservations and stale lane membership are conservation failures even when aggregate counts match.
  var isConserved: Bool {
    var observed = Census(), expected: [Sink: Int] = [:], inLane = Set<Int>()
    for (edge, lane) in lanes {
      var occupied = 0
      for id in lane.ids {
        guard let v = vehicles[id], v.place == .lane(edge), v.target != nil, inLane.insert(id).inserted else { return false }
        occupied += v.kind.weight
      }
      guard occupied == lane.weight, Self.admits(length: network.links[edge].length, occupancy: occupied, weight: 0) else { return false }
    }
    for v in vehicles.values {
      if let target = v.target, expected.updateValue(v.id, forKey: target) != nil { return false }
      switch v.place {
      case .offmap: observed.offmap += 1
      case let .parked(sink):
        if expected.updateValue(v.id, forKey: sink) != nil { return false }
        observed.parked += 1
      case .lane:
        guard inLane.contains(v.id) else { return false }
        observed.network += 1
      }
    }
    return observed == census && census.total == vehicles.count && expected == slots.holders
  }

  func pose(_ vehicle: Vehicle, alpha: Double = 1) -> (point: CGPoint, heading: CGVector, z: CGFloat)? {
    guard let (point, heading) = groundPose(vehicle, alpha: alpha) else { return nil }
    let ground = CityBridge.shared.surfaceZ(at: point)
    if case let .parked(.stall(lot, level, _)) = vehicle.place {
      return (point, heading, ground + CityScale.world(garages[lot].deckTexels(level: level)))
    }
    return (point, heading, ground)
  }
  private func groundPose(_ vehicle: Vehicle, alpha: Double) -> (point: CGPoint, heading: CGVector)? {
    switch vehicle.place {
    case let .lane(i):
      let edge = network.links[i], a = network.points[edge.from], b = network.points[edge.to]
      let heading = a.cityUnit(to: b), distance = vehicle.previous + (vehicle.station - vehicle.previous) * alpha
      if distance < 0, let origin = vehicle.approach {
        // Pull out sideways before moving down the through lane, never through the next parked car.
        let start = a.cityShift(heading.cityNormal, edge.offset), corner = CGPoint(x: start.x, y: origin.y)
        let along = abs(start.y - origin.y) + distance
        let h = along < 0 ? origin.cityUnit(to: corner) : corner.cityUnit(to: start)
        return (corner.cityShift(h, along), h)
      }
      let t = distance / edge.length
      let point = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t).cityShift(heading.cityNormal, edge.offset)
      if alpha < 1, let start = vehicle.handoff {
        let p = start.point.cityShift(start.point.toward(point), alpha)
        return (p, start.heading.turning(to: heading, alpha: alpha))
      }
      return (point, heading)
    case let .parked(sink): return network.position(for: sink)
    case .offmap: return nil
    }
  }

  func roadVehicles(alpha: Double = 1) -> [CityVehicle] {
    var result: [CityVehicle] = []
    appendRoadVehicles(alpha: alpha, to: &result)
    return result
  }
  func appendRoadVehicles(alpha: Double, to result: inout [CityVehicle]) {
    guard !roadIDs.members.isEmpty else { return }
    result.reserveCapacity(result.count + roadIDs.members.count)
    for (id, _) in roadIDs.members {
      guard let v = vehicles[id], let pose = groundPose(v, alpha: alpha) else { continue }
      result.append(v.display(at: pose.point, heading: pose.heading))
    }
  }
}

extension CityFleet.Network {
  /// Derive the lane layer from the same road sections as the W42 road tree. Parking
  /// sinks attach to their nearest reachable centerline node; adjacent shoulders
  /// share curb ids with the dock allocator, so freight can't double-book overflow.
  init(scape: CityScape, dockPoints: [String: CGPoint] = [:]) {
    let road = scape.roadNetwork, segments = road.segments
    let portal = CityRoadNetwork.commuteEntry
    let junctions = road.intersections.map(\.point) + segments.flatMap { [$0.a, $0.b] } + [portal]
    var points = [portal], nodes = [CityFootKey(portal): 0], links: [Link] = []
    var pairs = Set<SIMD2<Int>>()
    func node(_ point: CGPoint) -> Int {
      let key = CityFootKey(point)
      if let known = nodes[key] { return known }
      let id = points.count
      points.append(point); nodes[key] = id
      return id
    }
    func connect(_ a: Int, _ b: Int, offset: CGFloat) {
      guard a != b, pairs.insert(.init(min(a, b), max(a, b))).inserted else { return }
      let length = points[a].cityDistance(points[b])
      links.append(.init(from: a, to: b, length: length, offset: offset))
      links.append(.init(from: b, to: a, length: length, offset: offset))
    }
    let access = scape.parkingLots.map(\.roadAccess) + scape.parkingBays.map(\.roadAccess) + [scape.worksGate].compactMap { $0 }
    for segment in segments {
      let length = segment.a.cityDistance(segment.b), heading = segment.a.cityUnit(to: segment.b)
      func station(_ p: CGPoint) -> CGFloat {
        let d = segment.a.toward(p)
        return d.dx * heading.dx + d.dy * heading.dy
      }
      var line = Array(Set(junctions.lazy.filter { cityPointSegmentDistance($0, segment.a, segment.b) < 0.0001 }.map(node)))
      for point in access where cityPointSegmentDistance(point, segment.a, segment.b) < 0.0001 {
        let s = station(point)
        if s > 0 && s < length && !line.contains(where: { abs(station(points[$0]) - s) < 3 * CityFleet.laneSlot }) { line.append(node(point)) }
      }
      line.sort { station(points[$0]) < station(points[$1]) }
      let offset = CityRoadNetwork.rightLaneOffset(half: segment.half, marking: segment.marking)
      for (a, b) in line.cityEdges { connect(a, b, offset: offset) }
    }
    // The bridge deck isn't a street segment. Follow the commuter approach
    // directly to the city join: the short deck stub alone cannot hold a truck.
    connect(node(portal), node(CityBridge.join), offset: CityRoadNetwork.bridgeThroughOffset)
    var paths = Array(repeating: [Int](), count: points.count)
    for link in links where CityFleet.admits(length: link.length, occupancy: 0, weight: 2) { paths[link.from].append(link.to) }
    let reachable = CityPathGraph.search(count: points.count, from: 0, neighbors: { paths[$0] },
                                        cost: { (a: Int, b: Int) in (b, points[a].cityDistance(points[b])) })
    let active = points.indices.filter { reachable.distances[$0].isFinite }
    func nearest(_ p: CGPoint) -> Int {
      active.min { (points[$0].cityDistance(p), $0) < (points[$1].cityDistance(p), $1) } ?? 0
    }
    let lots = scape.parkingLots.map { Lot(id: $0.id, node: nearest($0.roadAccess), stalls: $0.stalls, rect: $0.rect, aisle: $0.aisleEntrance) }
    let curbs = scape.parkingBays.map { Curb(node: nearest($0.roadAccess), point: $0.center, heading: $0.heading) }
    let dockPoints = dockPoints.isEmpty ? Dictionary(uniqueKeysWithValues: scape.plots.filter { !$0.isCivic }.map { ($0.id, $0.footprint.cityCenter) }) : dockPoints
    let docks = dockPoints.mapValues { point in
      curbs.indices.sorted { (curbs[$0].point.cityDistance(point), $0) < (curbs[$1].point.cityDistance(point), $1) }
    }
    let gate = scape.worksGate.map(nearest)
    let depot = lots.indices.min { a, b in
      let p = scape.worksGate ?? portal
      return (lots[a].aisle.cityDistance(p), a) < (lots[b].aisle.cityDistance(p), b)
    }
    self.init(points: points, links: links, portals: [0], lots: lots, curbs: curbs, docks: docks, depot: depot, gate: gate)
    // Inflate by the largest turning hull plus the stop-bar clearance so
    // short gaps cannot masquerade as a waiting space during a turn.
    let clearance = CityScale.Vehicle.maximumTurningRadius + CityTrafficControl.stopBarGap
    let boxes = (road.intersections.map(\.conflictBox) + road.crosswalks.map(\.band)).map { $0.cityInset(-clearance) }
    for (i, link) in links.enumerated() {
      let from = points[link.from], to = points[link.to], side = from.cityUnit(to: to).cityNormal
      let a = from.cityShift(side, link.offset), b = to.cityShift(side, link.offset)
      for box in boxes {
        guard let (lo, hi) = citySegmentInterval(a, b, box) else { continue }
        keepClear[i].append((lo * link.length)...(hi * link.length))
      }
    }
  }

  fileprivate func routeTree(toward node: Int, weight: Int, closed: Set<Int> = []) -> CityPathGraph.SearchResult {
    CityPathGraph.search(count: points.count, from: node, neighbors: { incoming[$0] }, cost: { _, id in
      let link = links[id]
      return !closed.contains(id) && CityFleet.admits(length: link.length, occupancy: 0, weight: weight)
        ? (link.from, link.length) : nil
    })
  }

  /// Resolve a work plot once at layout time; compare actual road lengths, not straight-line lot distance.
  func lot(nearest point: CGPoint) -> Int? {
    guard !lots.isEmpty, let node = points.indices.lazy.filter({ !incoming[$0].isEmpty }).min(by: {
      (points[$0].cityDistance(point), $0) < (points[$1].cityDistance(point), $1)
    }) else { return nil }
    let route = routeTree(toward: node, weight: 1)
    return lots.indices.min { a, b in
      (route.distances[lots[a].node], lots[a].aisle.cityDistance(point), a)
        < (route.distances[lots[b].node], lots[b].aisle.cityDistance(point), b)
    }
  }
}

extension CityFleet {
  /// Renderer snapshot. Animate the top deck in texels; reuse one cached sculpt
  /// per whole lot, keyed by the packed per-stall row occupancy.
  struct LotModel: Sendable {
    /// Rows hold 0 for an empty stall, 1 for a freight truck, 2 + coat for a commuter's car.
    let lot: Network.Lot, garage: CityGarage, rows: [[UInt8]]
    var anchor: CGPoint { lot.rect.cityCenter }
    // Lamps and trees occupy the two planted verges, not the parking bays.
    // Use the same inset for the mesh and its depth tests. Commuter vehicles
    // park on the ground under the first suspended deck, never on its roof.
    var deckBounds: CityWorldBox {
      let top = garage.deckTexels(level: garage.levels - 1)
      let base = garage.levels > 1 ? garage.deckTexels(level: 1) : 0
      let margin = lot.stalls.first.map { max(0, $0.rect.minY - lot.rect.minY) } ?? 0
      let slab = lot.rect.insetBy(dx: 0, dy: margin)
      return slab.cityBox(CityScale.world(base), CityScale.world(top + (garage.phase == .open ? CityGarage.bodyHeight : 50)))
    }
    var cacheKey: String {
      var key = "fleet-lot.\(lot.id).\(garage.phase.rawValue).\(garage.deckTexels(level: garage.levels - 1))"
      key.reserveCapacity(key.utf8.count + rows.count * (lot.stalls.count + 1))
      for row in rows {
        key.append(".")
        for state in row { key.append(String(state)) }
      }
      return key
    }
    func build() -> CityVoxelStack {
      var stack = CityVoxelStack()
      let u = CityScale.groundTexelsPerWorldUnit, p = anchor
      func texels(_ x: CGFloat) -> Int { Int((x * u).rounded()) }
      let slab = deckBounds.footprint
      let x0 = texels(slab.minX - p.x), y0 = texels(slab.minY - p.y)
      let width = texels(slab.width), depth = texels(slab.height)
      let deck: UInt32 = 0x9A9C9E, paint: UInt32 = 0xE8E3D0, stripe: UInt32 = 0xF2C94C
      for level in rows.indices {
        let z = garage.deckTexels(level: level)
        let below = level == 0 ? 0 : (level - 1) * CityGarage.levelHeight
        if level > 0 && z > below {
          // The ramp leads the slab; stall lines are the last pieces installed.
          let rampLength = Int(Double(z - below) / CityGarage.rampGrade)
          // Opposite halves of the drive aisle carry successive ramp flights.
          // Keep both stall rows supported all the way to the end wall.
          let ramp = CityGarage.rampWidth, rampY = y0 + depth / 2 + (level.isMultiple(of: 2) ? -ramp - 2 : 2)
          let start = x0 + width - rampLength, thickness = CityGarage.slabDepth, underside = z - thickness
          for x in stride(from: 0, to: rampLength, by: 12) {
            let h = Int(Double(x) * CityGarage.rampGrade)
            stack.box(start + x, rampY, below + h, min(12, rampLength - x), ramp, thickness, deck)
          }
          if level < garage.openLevels || garage.phase == .draining || z - below >= CityGarage.levelHeight / 3 {
            // Open the slab over the ramp rather than burying it under a solid roof.
            let cut = max(x0, start)
            stack.box(x0, y0, underside, width, rampY - y0, thickness, deck)
            if cut > x0 { stack.box(x0, rampY, underside, cut - x0, ramp, thickness, deck) }
            stack.box(x0, rampY + ramp, underside, width, y0 + depth - rampY - ramp, thickness, deck)
            stack.box(cut, rampY - 2, z, x0 + width - cut, 2, 2, stripe)
            stack.box(cut, rampY + ramp, z, x0 + width - cut, 2, 2, stripe)
            for y in [y0, y0 + depth - 5] {
              func pier(_ x: Int) {
                stack.box(x, y, below, 5, 5, underside - below, 0x656973)
                stack.box(x, y, underside - 5, 5, 5, 5, 0xD1CCBB)
              }
              pier(x0 + 4); pier(x0 + width - 9)
              for (i, stall) in lot.stalls.enumerated() where stall.center.y < p.y && i.isMultiple(of: 2) {
                pier(texels(stall.rect.minX - p.x) - 2)
              }
            }
          }
          if level < garage.openLevels || garage.phase == .draining {
            // The return rail ends at the ramp mouth. A high-contrast bullnose
            // traces the open side of each elevated deck even at overview scale.
            for y in [y0, y0 + depth - 3] {
              stack.box(x0, y, z, width, 3, 3, 0x727577)
              stack.box(x0, y, z + 11, width, 3, 3, paint)
              for x in stride(from: x0, to: x0 + width - 3, by: 52) { stack.box(x, y, z, 3, 3, 12, 0x727577) }
            }
            stack.box(x0, y0, z, 3, depth, 12, 0x858B91)
            for (end, span) in [(y0, rampY - y0), (rampY + ramp, y0 + depth - rampY - ramp)] {
              stack.box(x0 + width - 3, end, z, 3, span, 12, 0x858B91)
              stack.box(x0 + width - 3, end, z + 12, 3, span, 2, paint)
            }
            for y in [rampY - 4, rampY + ramp] {
              stack.box(x0 + width - 4, y, z, 4, 4, 14, stripe)
              stack.box(x0 + width - 4, y, z + 14, 4, 4, 3, 0xFFAC52, material: .glass, emission: 165)
            }
            for stall in lot.stalls {
              stack.box(texels(stall.rect.minX - p.x), texels(stall.rect.minY - p.y), z,
                        2, texels(stall.rect.height), 1, paint)
            }
          }
        }
        for (i, vehicle) in rows[level].enumerated() where vehicle > 0 {
          let stall = lot.stalls[i], along = abs(stall.heading.dx) > abs(stall.heading.dy)
          let body = Self.bodies[Int(vehicle) - 1], at = SIMD3(Float(texels(stall.center.x - p.x)), Float(texels(stall.center.y - p.y)), Float(z))
          stack.add(along ? body.nose : body.turned, at: at, reversed: (along ? stall.heading.dx : stall.heading.dy) < 0)
        }
      }
      if garage.phase != .open {
        let deckZ = garage.deckTexels(level: garage.levels - 1)
        let x = x0 + width - 18, y = y0 + depth / 2
        if garage.phase == .draining {
          for offset in stride(from: -20, to: 20, by: 5) { stack.box(x, y + offset, deckZ + 9, 4, 5, 4, offset.isMultiple(of: 2) ? stripe : 0x303139) }
          for offset in [-20, 16] { stack.box(x, y + offset, deckZ, 4, 4, 9, 0x727577) }
        } else {
          let top = deckZ + 46
          for z in stride(from: 0, to: top, by: 6) { stack.box(x,y,z, 5,5,min(6, top-z), z.isMultiple(of: 12) ? stripe : 0x303139) }
          stack.box(x-36,y,top,52,5,4,stripe)
          stack.box(x-34,y+1,deckZ+6,2,2,40,0x303139)
        }
      }
      return stack
    }
    /// The road models themselves at road scale, so parking never swaps, resizes or repaints a vehicle.
    private static let bodies: [(nose: CityVoxelStack, turned: CityVoxelStack)] = ([nil] + CityVoxelVehicles.town.indices.map(Optional.some)).map { coat in
      let car = CityVehicle(id: "", x: 0, y: 0, kind: .ambient(direction: .init(dx: 1, dy: 0), forward: true, brightness: 0),
                            commuteStyleSeed: coat.map { $0 * 10 }, paintRow: coat == nil ? .freightTruck : nil)
      var body = CityVoxelVehicles.appearance(for: car).build()
      body.magnify(by: Float(CityScale.Vehicle.scale))
      return (body, body.quarterTurned())
    }
  }

  mutating func replayParking(elapsed: Double, population: Int) {
    let demand = Self.carCount(population: population)
    guard let i = network.lots.indices.filter({ !network.lots[$0].stalls.isEmpty && network.lots[$0].stalls.count <= demand / 2 })
      .max(by: { network.lots[$0].stalls.count < network.lots[$1].stalls.count }) else { return }
    let stalls = network.lots[i].stalls.count
    garages[i].observePressure(demand: Double(demand), stalls: stalls, seconds: elapsed)
  }
  func lotModels() -> [LotModel] {
    var rows = network.lots.indices.map { i in
      Array(repeating: Array(repeating: UInt8.zero, count: network.lots[i].stalls.count), count: garages[i].levels)
    }
    for v in vehicles.values {
      if case let .parked(.stall(lot, level, index)) = v.place { rows[lot][level][index] = v.kind == .truck ? 1 : UInt8(2 + v.coat) }
    }
    return network.lots.indices.compactMap { i in
      let garage = garages[i]
      return garage.levels > 1 || rows[i][0].contains(where: { $0 != 0 }) ? LotModel(lot: network.lots[i], garage: garage, rows: rows[i]) : nil
    }
  }

  /// Share the validated W40 shoulder with scheduler trailers. Unrepresented vehicles
  /// remain off map; assigning by queue rank used to move every parked car on each admission.
  mutating func stageOverflow(_ anchors: ArraySlice<CGPoint>) {
    guard !anchors.isEmpty, !network.portals.isEmpty else {
      shoulder.removeAll(keepingCapacity: true)
      shoulderIDs.members.removeAll(keepingCapacity: true)
      return
    }
    func waiting(_ v: Vehicle) -> Bool {
      v.place == .offmap && !v.retiring && (v.kind == .truck ? network.depot != nil : v.lot != nil && onShift(v.owner))
    }
    for (id, point) in shoulder where !anchors.contains(point) || closures.blocks(point, point) || vehicles[id].map(waiting) != true {
      shoulder.removeValue(forKey: id)
      shoulderIDs.remove(id)
    }
    guard shoulder.count < anchors.count else { return }
    // Berths held by a staged car, or still underneath a lane tail that has just pulled out of them.
    var taken = Set(shoulder.values.lazy.map(CityFootKey.init))
    for lane in lanes.values {
      guard let last = lane.ids.last, let car = vehicles[last], let p = car.approach,
            let pose = groundPose(car, alpha: 0), pose.point.cityDistance(p) < CityScale.Vehicle.serviceTruck.width else { continue }
      taken.insert(CityFootKey(p))
    }
    var spots = anchors.makeIterator()
    for id in order where shoulder[id] == nil {
      guard let v = vehicles[id], waiting(v) else { continue }
      while let p = spots.next() {
        if closures.blocks(p, p) || !taken.insert(CityFootKey(p)).inserted { continue }
        shoulder[id] = p
        shoulderIDs.insert(v)
        break
      }
      if shoulder.count == anchors.count || shoulder[id] == nil { break }
    }
  }

  func queueVehicles() -> [CityVehicle] {
    var result: [CityVehicle] = []
    appendQueueVehicles(to: &result)
    return result
  }
  func appendQueueVehicles(to result: inout [CityVehicle]) {
    guard !shoulder.isEmpty else { return }
    result.reserveCapacity(result.count + shoulderIDs.members.count)
    for (id, _) in shoulderIDs.members {
      guard let point = shoulder[id], let v = vehicles[id] else { continue }
      result.append(v.display(at: point))
    }
  }
}

enum CityParkingGeometry { private typealias Road = CityRoadNetwork
  private static let truck = CityScale.Vehicle.serviceTruck
  static func lots(blocks: [CityBlock], plots: [CityPlot], roads: [CityRoad], network: CityRoadNetwork, terrain: CGRect, chasm: CityBay?) -> [CityParkingLot] {
    let asphalt = network.segments.filter { $0.layer != .country }.map(network.asphaltRect(for:)), sites = plots.map(\.footprint), bounds = terrain.cityInset(1)
    let river = WorldSpace.Statics.Polygon(points: CityScape.riverPolygon().map(CGPoint.init(city:)), tag: .river)
    let pitch = max(2.51, truck.width + 0.50), depth = truck.length + 0.57, height = 2 * (depth + 1.4) + 3.2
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
      let roadX = edge.bounds.x + edge.bounds.w + CityRoad.crossStreetVerge, h = row.map { $0.bounds.d }.max() ?? 0
      guard h >= height, let street = roads.first(where: { $0.kind == .crossStreet && $0.points[0].0 == roadX && $0.points[0].1 < y && $0.points[1].1 > y }) else { continue }
      let half = street.halfWidth, x = roadX + half + Road.sidewalkWidth(forHalf: half) + 1.5, w = min(34, max(21, 17 + h * 0.36))
      let west = CGRect(x: x, y: y + (h - height) / 2, width: min(w, bounds.maxX - x), height: height)
      guard bounds.maxX - x >= 20, place(edge.id, west, .init(x: roadX, y: west.midY), half, .init(dx: 1, dy: 0)), h >= 24 else { continue }
      let extra = west.maxX + 4, width = min(w, bounds.maxX - extra)
      guard width >= 20 else { continue }
      for i in 0...1 { let roadY = street.points[i].1, r = CGRect(x: extra, y: i == 0 ? y + 1 : y + h - height - 1, width: width, height: height)
        guard let b = roads.first(where: { $0.kind == .boulevard && $0.points[0].1 == roadY && $0.points[1].1 == roadY && $0.points[1].0 >= extra + 2.8 + 2 }) else { continue }
        if place(edge.id, r, .init(x: extra + 1.8, y: roadY), b.halfWidth, .init(dx: 0, dy: i == 0 ? 1 : -1)) { break } } }
    // Where the shore takes the eastern verge, park on the landward side of the first boulevard.
    if let front = roads.filter({ $0.kind == .boulevard && $0.points[0].1 == $0.points[1].1 }).min(by: { $0.points[0].1 < $1.points[0].1 }) {
      let roadY = front.points[0].1, width: CGFloat = 26, base = roadY - front.halfWidth - Road.sidewalkWidth(forHalf: front.halfWidth) - 1.5
      var x = front.points[1].0 - width
      while result.count < rows.count, x > front.points[0].0 {
        let r = CGRect(x: x, y: base - height, width: width, height: height)
        x -= place("inland-\(result.count)", r, .init(x: x + 1.8, y: roadY), front.halfWidth, .init(dx: 0, dy: -1)) ? width + 3 : 2 } }
    return result }
  static func stalls(in lots: [CityParkingLot], routes: CityPathGraph.RoadTree) -> [CityParkingSpot] { lots.flatMap { lot -> [CityParkingSpot] in
      guard let road = routes.path(to: lot.roadAccess) else { return [] }
      let approach = routes.withBridgeApproach(road)
      return lot.stalls.enumerated().map { i, s in let aisle = CGPoint(x: s.center.x, y: lot.aisleRect.midY)
        return .init(center: s.center, heading: s.heading, target: .lot(id: lot.id, stall: i), roadAccess: lot.roadAccess,
          walkAccess: aisle, route: routes.network.drivingPath(approach, parkingApproach: [lot.aisleEntrance, aisle, s.center])) } } }
  static func bays(network: CityRoadNetwork, lots: [CityParkingLot], routes: CityPathGraph.RoadTree, chasm: CityBay?) -> [CityParkingSpot] {
    let radius = CityScale.Vehicle.maximumTurningRadius, pull = truck.length * 1.75, reach = pull + radius, pitch = reach + truck.length / 2 + 0.10
    let bend: CityLine = [(0.26, 0.14), (0.53, 0.66), (0.71, 0.845), (0.99, 1), (1, 1)]
    let reserved = network.crosswalks.map { $0.band.cityInset(-0.45) } + network.intersections.map { $0.conflictBox.cityInset(-1) } + lots.map { $0.drivewayRect.cityInset(-0.9) }
    let approach = routes.withBridgeApproach
    var result: [CityParkingSpot] = [], paths = routes
    for s in network.segments where s.layer == .city && s.hasSidewalks {
      guard let curb = s.parkingOffset else { continue }
      let mid = Road.rightLaneOffset(half: s.half, marking: s.marking), point = s.point(along:offset:), walk = s.half + Road.landingOffset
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
extension CGPoint { func toward(_ p: CGPoint) -> CGVector { .init(dx: p.x - x, dy: p.y - y) } }
extension CGVector {
  fileprivate var norm: CGFloat { hypot(dx, dy) }
  func dot(_ v: Self) -> CGFloat { dx * v.dx + dy * v.dy }
  func cross(_ v: Self) -> CGFloat { cityNormal.dot(v) }
  fileprivate func turn(to v: Self) -> CGFloat { atan2(cross(v), dot(v)) }
  fileprivate func turning(to end: Self, alpha: CGFloat) -> Self {
    if self == end || alpha == 0 { return self }
    let theta = atan2(dy, dx) + turn(to: end) * alpha
    return Self(dx: cos(theta), dy: sin(theta))
  }
}
extension CityPathGraph { struct RoundTrip: Equatable, Sendable { let inbound, outbound: CityWorldDirector.RouteMetrics
    var length: CGFloat { inbound.length } } }
extension CityRoadNetwork {
  func drivingPath(_ centerline: [CGPoint], parkingApproach: [CGPoint] = [], outboundCenterline: [CGPoint]? = nil, outboundApproach: [CGPoint]? = nil) -> CityPathGraph.RoundTrip {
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
extension CityPathGraph {
struct Edge: Sendable { struct ID: Hashable, Sendable { let dx, dy, offset: Int, turn: Bool
    init(_ a: CGPoint, _ d: CGVector, turn: Bool = false) { func key(_ v: CGFloat) -> Int { Int((v * 1000).rounded()) }
      (dx, dy, offset, self.turn) = (key(d.dx), key(d.dy), key(d.cross(.init(dx: a.x, dy: a.y))), turn) } }
  let start, end: CGPoint, heading: CGVector, length: CGFloat, reversing: Bool, curvature: CGFloat, id: ID, origin: CGFloat
  init(_ a: CGPoint, _ b: CGPoint, reversing: Bool, arc: (CGVector, CGFloat, CGFloat)? = nil) {
    let delta = a.toward(b), len = arc.map { abs($0.1 * $0.2) } ?? delta.norm, h = arc?.0 ?? (len == 0 ? .init(dx: 1, dy: 0) : delta.cityScaled(1 / len))
    (start, end, self.reversing, length, heading) = (a, b, reversing, len, h)
    (id, origin, curvature) = (.init(a, h, turn: arc != nil), arc == nil ? h.dot(.init(dx: a.x, dy: a.y)) : 0, arc.map { ($0.2 < 0 ? -1 : 1) / $0.1 } ?? 0) }
  var surface: Surface { reversing ? .parking : curvature == 0 ? .lane : .turn }
  var speedLimit: CGFloat { curvature == 0 ? surface.speedLimit : min(surface.speedLimit, Locomotion.Lane.maxYawRate / abs(curvature)) }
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
  /// The same stretch driven the other way.
  var reversed: Self { let h = tangent(length)
    return .init(end, start, reversing: reversing, arc: curvature == 0 ? nil : (.init(dx: -h.dx, dy: -h.dy), 1 / abs(curvature), -length * curvature)) }
  /// Joins straight stretches that meet at an angle with the arc a car drives.
  static func rounded(_ edges: [Self], radius: CGFloat = 1.35) -> [Self] { var out: [Self] = []; out.reserveCapacity(edges.count * 2)
    for var edge in edges where edge.length > 0 {
      if let last = out.last, last.curvature == 0, edge.curvature == 0, let arc = last.fillet(to: edge, radius: radius) {
        out[out.count - 1] = .init(last.start, arc.start, reversing: last.reversing); out.append(arc); edge = .init(arc.end, edge.end, reversing: edge.reversing) }
      out.append(edge) }
    return out }
  func fillet(to next: Self, radius: CGFloat) -> Self? { let angle = heading.turn(to: next.heading)
    guard reversing == next.reversing, abs(angle) > 0.001, abs(angle) < .pi - 0.001 else { return nil }
    let run = tan(abs(angle) / 2), trim = min(radius * run, length * 0.48, next.length * 0.48)
    return .init(point(length - trim), next.point(trim), reversing: reversing, arc: (heading, trim / run, angle)) } }
struct Depot: Sendable {
  private typealias Index = CitySceneStaticPaths.ProjectedCullIndex
  static let padWidth: CGFloat = 4.4, shuttlePadWidth: CGFloat = 2.6
  let depot: CGRect, berths: [CityPathGraph.Edge]
  let pads, shuttlePads: [CGPoint]
  let airfieldAprons: [CGRect]
  let canopy: (box: CityWorldBox, underside: SwiftUI.Path, top: SwiftUI.Path)
  let ward: CGPoint
  private let network: CityRoadNetwork, streets: [CityRoadNetwork.Segment], routes: CityPathGraph.RoadTree?
  private let obstructions, stopBounds: Index, valley: CityBay?, gate: CGPoint?
  private let golemKeepouts: [CGRect], ground: CGRect
  private struct Destination: Hashable { let point: CGPoint, role: CityResponse, alternate: Bool, breach: CGPoint? }
  private let recent = OSAllocatedUnfairLock(initialState: [Destination: [CityPathGraph.Edge]]())
  init(scape: CityScape, placement: CityPlacementPlan, occupancy: WorldSpace.Statics, bounds: CGRect,
       valley: CityBay?, keepouts: [CGRect], terrain: CityTerrainField, forestIndex: CitySceneStaticPaths.ProjectedCullIndex) {
    let network = scape.roadNetwork
    let pivot = CityVoxelTitan.center(in: bounds, civicPlots: scape.plots.filter(\.isCivic))
    ward = CityVoxelTitan.resting.worldBox(at: pivot).footprint.cityCenter
    let gate = scape.worksGate
    let streets = network.segments.filter { $0.layer != .country && $0.isGrid && $0.visible(above: valley) }
    // The hospital building, ambulance apron and triage lawn are reserved parcels: the motor pool never squats on them.
    let tags: Set<WorldSpace.Statics.Tag> = [.building, .fixture, .lamp, .prop, .shop, .tree, .hospital, .triageLawn]
    var fixed = occupancy.footprints.compactMap { tags.contains($0.tag) ? $0.rect : nil }
    fixed.append(contentsOf: placement.commuteSpots.values.joined().lazy.map(\.footprint))
    fixed.append(contentsOf: placement.fleetSpots.values.lazy.map(\.footprint))
    fixed.append(contentsOf: scape.parkingLots.lazy.map(\.drivewayRect))
    if let valley { fixed.append(contentsOf: valley.rects) }
    let obstructions = Index(bounds: fixed), stops = Index(bounds: network.crosswalks.map { $0.band.cityInset(-0.14) }
      + network.intersections.map { $0.conflictBox.cityInset(-0.20) })
    let style = CityScale.Vehicle.serviceTruck, pitch = style.length + 0.6
    let length = 2 * pitch + 0.9, width = max(2.51, style.width + 0.35)
    // The fleet serves the town, not the middle of the map, which may be open water.
    let town = scape.plots.lazy.filter { !$0.isCivic }.reduce(CGRect.null) { $0.union($1.footprint) }
    let focus = town.isNull ? bounds.cityCenter : CGPoint(x: town.midX, y: town.maxY)
    // Park the whole fleet on a side lot. The road tree starts at its curb cut,
    // not in the motor pool: neither stopped trucks nor their apron own a through lane.
    let roads = Index(bounds: streets.map { $0.strip(half: $0.half + 0.15) })
    let parcels = Index(bounds: scape.plots.map(\.footprint))
    var apron = CGRect.null, access = focus, score = CGFloat.infinity
    for road in streets {
      let lo = road.range.lowerBound, hi = road.range.upperBound
      let steps = max(1, Int(ceil((hi - lo) / 1.6)))
      for i in 0...steps {
        let along = lo + (hi - lo) * CGFloat(i) / CGFloat(steps), p = road.point(along: along)
        let distance = p.cityDistance(focus)
        guard distance < score, !stops.intersectsAny(p.citySquare(style.width + 0.4)),
              !CityRenderer.isCivicRoadPoint(p.cityPair, chasm: valley, gate: gate) else { continue }
        for side: CGFloat in [-1, 1] {
          let center = road.point(along: along, offset: side * (road.half + width + 1.25))
          let box = CGRect(origin: center, size: .zero).insetBy(dx: -(road.isHorizontal ? length : width), dy: -(road.isHorizontal ? width : length))
          let drive = p.citySquare(style.width + 0.25).union(center.citySquare(style.width + 0.25))
          guard bounds.contains(box), !roads.intersectsAny(box), !parcels.intersectsAny(box),
                !obstructions.intersectsAny(box), !obstructions.intersectsAny(drive) else { continue }
          (apron, access, score) = (box, p, distance); break
        }
      }
    }
    let site = apron.isNull ? focus : apron.cityCenter, alongX = apron.isNull || apron.width >= apron.height
    let axis = alongX ? CGVector(dx: 1, dy: 0) : CGVector(dx: 0, dy: 1)
    let normal = CGVector(dx: -axis.dy, dy: axis.dx)
    // Spread the four bays over the existing apron, retaining a walkable
    // shoulder beyond each bumper without moving the access or the road tree.
    let bayPitch = (2 * length - style.length - 2 * CityScale.world(CityScale.humanShoulderTexels)) / 3
    let rowInset = style.width / 2 + Self.postInset + Self.postRadius + CityScale.world(2)
    berths = (0..<8).map { (i: Int) -> CityPathGraph.Edge in
      let side: CGFloat = i < 4 ? -1 : 1
      let along = (CGFloat(i % 4) - 1.5) * bayPitch
      let across = side * (width - rowInset)
      let p = site.cityShift(axis, along).cityShift(normal, across)
      return CityPathGraph.Edge(p, p.cityShift(axis, side * pitch), reversing: false) }
    // Keep a truck-scale sill. Retract whole bays, not the posts, when a
    // hospital or triage lawn would disappear behind the projected sheet.
    let overhang = berths.reduce(CGRect.null) { $0.union($1.start.citySquare(pitch / 2)) }
    let sill = style.height * 3 + CityScale.world(3), sheet = CityScale.world(10)
    let medical = occupancy.footprints.compactMap { entry -> CityWorldBox? in
      guard entry.tag == .hospital || entry.tag == .triageLawn else { return nil }
      return entry.rect.cityInset(-CityScale.world(4)).cityBox(0, CityHospitalSite.projectedHeight)
    }
    func shelter(_ bays: [CityPathGraph.Edge]) -> CGRect {
      let columns = bays.count / 2
      let rows = alongX ? [0, columns] : [columns, 0]
      func panel(_ first: Int, _ last: Int, _ span: CGFloat) -> CGRect {
        let out: CGFloat = first < columns ? -1 : 1
        let offset = out * (rowInset - span / 2)
        let bank = CGRect.citySpan(bays[first].start, bays[last].start)
          .offsetBy(dx: normal.dx * offset, dy: normal.dy * offset)
        return bank.insetBy(dx: alongX ? -pitch / 2 : -span / 2, dy: alongX ? -span / 2 : -pitch / 2)
      }
      // If neither row fits, use a cantilever from the outside edge
      // to the truck centreline, keeping the posts behind the vehicles.
      let cantilever = rowInset + CityScale.world(1)
      for span in [2 * style.width, cantilever] {
        for count in (1...columns).reversed() {
          for row in rows {
            for first in row...(row + columns - count) {
              let candidate = panel(first, first + count - 1, span)
              let roof = candidate.cityBox(sill, sill + sheet)
              if !medical.contains(where: {
                roof.projectedBounds.intersects($0.projectedBounds) &&
                  !roof.projectedHull.intersection($0.projectedHull).cgPath.isEmpty
              }) { return candidate }
            }
          }
        }
      }
      return panel(rows[0], rows[0], cantilever)
    }
    let panel = shelter(berths), roof = panel.cityBox(sill, sill + sheet)
    canopy = (roof, panel.citySurface(at: roof.minZ), panel.citySurface(at: roof.maxZ))
    let drive = access.citySquare(style.width + 0.25).union(site.citySquare(style.width + 0.25))
    let motorPool = apron.union(overhang).union(drive)
    let protected = [motorPool, CityVoxelGolemMeadow.footprint(center: ward), CityBridge.natureClearance,
                     CityVoxelWaterfront.quayBox.footprint, CityVoxelWaterfront.boothBox.footprint, CityVoxelWaterfront.lanternBox.footprint]
    let exclusions = Index(bounds: [scape.parkingBays, scape.parkingLotSpots].joined().map(\.footprint) + protected)
    let streetTrees = scape.plots.flatMap { plot in
      plot.trees.map { CityVoxelTree.model(for: $0).visualBounds($0, baseZ: CityScale.plotSlabHeight, includeWind: true) }
    }
    let skyline = Index(bounds: streetTrees + [panel.cityBox(0, roof.maxZ).projectedBounds])
    (pads, shuttlePads, airfieldAprons) = Self.airfield(near: site, axis: axis, occupancy: occupancy, terrain: terrain,
                                                       excluding: exclusions, forest: forestIndex, skyline: skyline)
    (self.network, depot, self.streets, self.valley, self.gate) = (network, apron, streets, valley, gate)
    (self.obstructions, stopBounds) = (obstructions, stops)
    (golemKeepouts, ground) = (keepouts, bounds)
    routes = apron.isNull ? nil : .init(network: network, origin: access,
      closures: valley.map { WorldSpace.Closures(footprints: $0.rects) } ?? .empty) }
  private static let postInset: CGFloat = 0.13, postRadius: CGFloat = 0.15
  func canopyPost(_ i: Int) -> CGPoint {
    let panel = canopy.box.footprint, rim = panel.cityInset(Self.postInset)
    let horizontal = panel.width > panel.height
    let cantilever = min(panel.width, panel.height) < CityScale.Vehicle.serviceTruck.width
    let count = cantilever ? berths.count : berths.count / 2
    let t = CGFloat(i % count) / CGFloat(count - 1)
    let outer = horizontal ? panel.midY < depot.midY : panel.midX < depot.midX
    let low = cantilever ? outer : i < count
    return horizontal ? CGPoint(x: rim.minX + t * rim.width, y: low ? rim.minY : rim.maxY)
                      : CGPoint(x: low ? rim.minX : rim.maxX, y: rim.minY + t * rim.height)
  }
  private static func airfield(near site: CGPoint, axis: CGVector, occupancy: WorldSpace.Statics,
                               terrain: CityTerrainField, excluding: Index, forest: Index, skyline: Index) -> ([CGPoint], [CGPoint], [CGRect]) {
    // The static index includes diagonal roads, water, reserved lawns and empty stalls.
    // Woodland claims its crowns; plot and parking trees only register their trunks.
    var gaps = Dictionary(uniqueKeysWithValues: WorldSpace.Statics.Tag.allCases.map { ($0, CGFloat.zero) })
    gaps[.tree] = CityScale.world(CityScale.plotTreeHeightTexels.upperBound) / 2
    gaps[.road] = CityScale.sidewalkWidth
    gaps[.avenue] = CityScale.sidewalkWidth
    let blockers = WorldSpace.Statics.TagTable(gaps)
    let bounds = terrain.bounds, pitch = CityTerrainField.pitch
    var claimed: [CGRect] = []
    func clear(_ rect: CGRect) -> Bool {
      bounds.contains(rect) && !claimed.contains(where: rect.intersects) && !excluding.intersectsAny(rect)
        && occupancy.isClear(rect, against: blockers)
    }
    func visible(_ rect: CGRect) -> Bool {
      let screen = rect.cityBox(0, padWidth / 2).projectedBounds
      guard !forest.intersectsAny(screen), !skyline.intersectsAny(screen) else { return false }
      // Even a ledge *in front* of a level site can hide the landing gear.
      // Back-project the top of every potentially overlapping terrain cell.
      let rise = IsoProjection.raySlope
      let reach = terrain.visibleChunks(intersecting: screen).reduce(CGFloat.zero) { max($0, terrain.chunks[$1].box.maxZ) } * rise
      let x0 = bounds.minX + (floor((rect.minX - bounds.minX) / pitch) + 0.5) * pitch
      let y0 = bounds.minY + (floor((rect.minY - bounds.minY) / pitch) + 0.5) * pitch
      let x1 = rect.maxX + pitch / 2, y1 = rect.maxY + pitch / 2
      for y in stride(from: y0, to: y1 + reach, by: pitch) {
        for x in stride(from: x0, to: x1 + reach, by: pitch) {
          let z = terrain.elevation(x, y)
          if z != 0 && max(x - x1, y - y1) < max(0, z * rise) { return false }
        }
      }
      return true
    }
    // Prefer rotor clearance across the whole plate before reducing gutters.
    // Never shrink the actual landing surfaces.
    let step = CityScale.sidewalkWidth, axes = [axis, axis.cityNormal]
    let gapsByPreference = [padWidth / 2, step, CityScale.world(2)]
    typealias Site = (center: CGPoint, along: CGVector, gap: CGFloat)
    func search(near origin: CGPoint, size: (CGFloat) -> CGSize) -> (Site, CGRect)? {
      let limit = Int(ceil(max(origin.x - bounds.minX, bounds.maxX - origin.x,
                               origin.y - bounds.minY, bounds.maxY - origin.y) / step))
      for gap in gapsByPreference {
        let footprint = size(gap)
        let half = (footprint.width + gap) / 2, side = (footprint.height + gap) / 2
        for ring in 1...limit {
          for edge in axes {
            for sign: CGFloat in [-1, 1] {
              let middle = origin.cityShift(edge.cityNormal, sign * CGFloat(ring) * step)
              for offset in -ring..<ring {
                let center = middle.cityShift(edge, sign * CGFloat(offset) * step)
                guard clear(center.citySquare(side)) else { continue }
                for along in axes {
                  let horizontal = along.dx != 0
                  let rect = CGRect(origin: center, size: .zero).insetBy(dx: horizontal ? -half : -side, dy: horizontal ? -side : -half)
                  if clear(rect), visible(rect) { return ((center, along, gap), rect) }
                }
              }
            }
          }
        }
      }
      return nil
    }
    func row(_ count: Int, width: CGFloat, at base: Site) -> [CGPoint] {
      (0..<count).map { base.center.cityShift(base.along, (CGFloat($0) - CGFloat(count - 1) / 2) * (width + base.gap)) }
    }
    // Prefer a common apron. If the terrain is fragmented, pack each row
    // separately, claiming the larger pads before placing any smaller ones.
    if let (base, rect) = search(near: site, size: { gap in
      CGSize(width: max(2 * padWidth + gap, 3 * shuttlePadWidth + 2 * gap), height: padWidth + shuttlePadWidth + gap)
    }) {
      let heli = base.center.cityShift(base.along.cityNormal, -(shuttlePadWidth + base.gap) / 2)
      let sky = base.center.cityShift(base.along.cityNormal, (padWidth + base.gap) / 2)
      return (row(2, width: padWidth, at: (heli, base.along, base.gap)),
              row(3, width: shuttlePadWidth, at: (sky, base.along, base.gap)), [rect])
    }
    func fit(_ count: Int, width: CGFloat, near origin: CGPoint) -> [CGPoint]? {
      for n in stride(from: count, through: 1, by: -1) {
        guard let (base, rect) = search(near: origin, size: { CGSize(width: CGFloat(n) * (width + $0) - $0, height: width) }) else { continue }
        let points = row(n, width: width, at: base)
        claimed.append(rect)
        if n == count { return points }
        return fit(count - n, width: width, near: base.center).map { points + $0 }
      }
      return nil
    }
    if let heli = fit(2, width: padWidth, near: site),
       let sky = fit(3, width: shuttlePadWidth, near: heli[0].cityMid(heli[1])) { return (heli, sky, claimed) }
    // A saturated plate cannot host the fleet. Keep it operational from the
    // nearest outside edge, beyond even the approach roads, not on a truck.
    var extent = bounds
    for f in occupancy.footprints { extent = extent.union(f.rect) }
    for p in occupancy.polygons { extent = extent.union(p.bounds) }
    let edge = extent.cityInset(-padWidth)
    let west = site.x - edge.minX, east = edge.maxX - site.x, north = site.y - edge.minY, south = edge.maxY - site.y
    let horizontal = min(north, south) <= min(west, east)
    let base = horizontal ? CGPoint(x: site.x, y: north <= south ? edge.minY : edge.maxY)
                          : CGPoint(x: west <= east ? edge.minX : edge.maxX, y: site.y)
    let along = horizontal ? CGVector(dx: 1, dy: 0) : CGVector(dx: 0, dy: 1)
    let sky = base.cityShift(along, padWidth + 1.5 * shuttlePadWidth + 2 * step)
    return (row(2, width: padWidth, at: (base, along, step)), row(3, width: shuttlePadWidth, at: (sky, along, step)), [])
  }
  private func projection(_ p: CGPoint, on road: CityRoadNetwork.Segment) -> CGPoint {
    road.point(along: max(road.range.lowerBound, min(road.range.upperBound, road.station(p)))) }
  func homeLane(near p: CGPoint) -> CityPathGraph.Edge {
    let body = golemKeepouts.isEmpty ? CGRect.null : CityVoxelTitan.resting.silhouette
    let crops = golemKeepouts.map { $0.cityBox(0, CityScale.plotSlabHeight).projectedBounds }
    func overlaps(_ q: CGPoint) -> Bool { guard !crops.isEmpty else { return false }
      let p = q.cityProjection
      return crops.contains(where: body.offsetBy(dx: p.x, dy: p.y).intersects) }
    var a = p, b = p.cityShift(.init(dx: 1, dy: 0), 1), rank = (2, CGFloat.infinity)
    func consider(_ q: CGPoint, toward end: CGPoint) {
      let target = golemKeepouts.isEmpty ? end : q.cityShift(q.cityUnit(to: end), min(1, q.cityDistance(end)))
      guard !golemKeepouts.contains(where: { $0.contains(q) || $0.contains(target) }) else { return }
      let score = (overlaps(q) || overlaps(target) ? 1 : 0, p.cityDistance(q))
      if score < rank { (a, b, rank) = (q, target, score) } }
    for road in streets { let q = projection(p, on: road)
      consider(q, toward: q == road.b ? road.a : road.b)
      if !golemKeepouts.isEmpty { consider(road.a, toward: road.b); consider(road.b, toward: road.a) } }
    // Use the scenic slab margin when every paved berth overlaps a subject.
    if !golemKeepouts.isEmpty, rank.0 > 0 {
      for q in [p] + ground.cityInset(8).cityCorners { consider(q, toward: q.cityShift(.init(dx: 1, dy: 0), 1)) } }
    return .init(a, b, reversing: false) }

  func permitsStop(_ hull: Locomotion.VehicleHull) -> Bool {
    let body = CityVoxelVehicles.footprint(center: hull.center, heading: hull.heading, style: hull.style).cityInset(-0.05)
    return !depot.contains(hull.center) && !stopBounds.intersectsAny(body) && !obstructions.intersectsAny(body) }

  func route(to focus: CGPoint, role: CityResponse, slot: Int, breach: CGPoint? = nil, crews: [Crew] = []) -> [CityPathGraph.Edge] {
    guard !role.isWalker, let routes else { return [] }
    let alternate = slot.isMultiple(of: 2), key = Destination(point: focus, role: role, alternate: alternate, breach: breach)
    let stops = crews.compactMap { c -> CGPoint? in
      guard c.air == nil, c.role.isVehicle, c.deployed || c.phase == .rolling else { return nil }
      return c.route.last?.end ?? c.position(1)
    }
    func free(_ a: CGPoint, _ b: CGPoint) -> Bool {
      !stops.contains { cityPointSegmentDistance($0, a, b) < 2.6 }
    }
    let standoff = role.thermalStandoff
    // A shortest path through the strike disc says nothing about the next street
    // around it. Search the open links once for all standoff shoulders, including
    // the partial link from a junction to a candidate between junctions.
    func open(_ a: CGPoint, _ b: CGPoint) -> Bool {
      (breach == nil || cityPointSegmentDistance(focus, a, b) >= standoff.lowerBound) && free(a, b) }
    if breach != nil, !open(berths[slot].start, routes.origin) { return [] }
    if let cached = recent.withLock({ $0[key] }), !cached.isEmpty,
       cached.allSatisfy({ free($0.start, $0.end) }) { return cached }
    let detour = breach.map { _ in routes.detour(allowing: open) }
    func approach(_ p: CGPoint) -> [CGPoint]? {
      guard let detour else { return routes.path(to: p) }
      return routes.path(to: p, using: detour, allowing: open) }
    func plan(_ stagger: Bool) -> [CGPoint] {
      vehicleRoute(to: focus, role: role, alternate: stagger, breach: breach, standoff: standoff, available: open, approach: approach) }
    var points = plan(alternate)
    // Only one convoy is committed to a strike. Its slot's stagger must not
    // rule out a legal berth on the other side of the approach.
    if points.isEmpty, breach != nil { points = plan(!alternate) }
    let lanes = CityPathGraph.Edge.rounded(points.cityEdges.compactMap { a, b in a == b ? nil : CityPathGraph.Edge(a, b, reversing: false) })
    if lanes.isEmpty && !crews.isEmpty { return lanes }
    recent.withLock { if $0.count >= 128 { $0.removeAll(keepingCapacity: true) }; $0[key] = lanes }
    return lanes }
  private func vehicleRoute(to focus: CGPoint, role: CityResponse, alternate: Bool, breach: CGPoint?, standoff: ClosedRange<CGFloat>,
                            available: (CGPoint, CGPoint) -> Bool, approach: (CGPoint) -> [CGPoint]?) -> [CGPoint] {
    let style = role.style, half = style.length / 2 + 0.2, clearance = standoff.lowerBound
    var best: [CGPoint] = [], score = CGFloat.infinity
    for road in streets { let curb = road.half - style.width / 2 - (road.half >= 1.5 ? 0.24 : 0.10)
      let lo = road.range.lowerBound + half, hi = road.range.upperBound - half
      guard lo <= hi, curb > 0 else { continue }
      let station = road.station(focus) + (alternate ? -1.7 : 1.7), lateral = road.cross(focus) - road.cross(road.a)
      let preferred = min(hi, max(lo, station)), paved = road.strip(half: road.half)
      let aim = road.point(along: station, offset: lateral), axis = road.a.cityUnit(to: road.b), near = lateral < 0 ? -curb : curb
      let shoulders = [near, -near, near * 0.67, -near * 0.67]
      let approachBias: CGFloat = role == .military && lateral < 0 ? (road.isHorizontal ? 4 : 2) : 0
      let reach = breach == nil ? score + approachBias : clearance + 10
      // A second engine must be able to park behind an occupied shoulder,
      // including when the first legal berth is across the next crosswalk.
      let probes = breach == nil ? (role == .fire ? 65 : 25) : Int(ceil(reach / 0.78)) * 2 + 1
      for offset in shoulders where hypot(preferred - station, lateral - offset) < reach { for i in 0..<probes {
        let shift = CGFloat((i + 1) / 2) * 0.78 * (i.isMultiple(of: 2) ? -1 : 1), s = preferred + shift
        guard (lo...hi).contains(s) else { continue }
        let stop = road.point(along: s, offset: offset)
        var rank: CGFloat
        if let breach { let view = focus.toward(stop), range = view.norm
          guard standoff.contains(range) else { continue }
          rank = abs(range - clearance - 3) + 0.45 * stop.cityDistance(breach) - 0.4 * (view.dx + view.dy)
        } else { rank = stop.cityDistance(aim) - (stop.cityDistance(focus) <= 14 ? approachBias : 0) }
        rank += (curb - abs(offset)) * 1.1
        guard rank < score, available(stop, stop), !CityRenderer.isCivicRoadPoint(stop.cityPair, chasm: valley, gate: gate) else { continue }
        guard permitsStop(.init(center: stop, heading: axis, style: style)),
          var points = approach(road.point(along: s)), let end = points.popLast(), let tail = points.last else { continue }
        // The shared center lane stays on the grid in both directions. Only the final straight eases onto the shoulder.
        let reverse = end.cityUnit(to: tail), desired = max(2.65, abs(offset) * 5.3)
        while points.count > 1, points.last!.cityDistance(end) < desired,
          points[points.count - 2].cityUnit(to: points.last!).dot(reverse) < -0.999 { points.removeLast() }
        let previous = points.last!, reach = min(previous.cityDistance(end), desired)
        let start = end.cityShift(reverse, reach), heading = CityVehicleHeading(direction: start.toward(stop)).direction
        let parked = CityVoxelVehicles.footprint(center: stop, heading: heading, style: style).cityInset(-0.05)
        let sweep = parked.union(parked.offsetBy(dx: start.x - stop.x, dy: start.y - stop.y))
        guard paved.contains(sweep), !obstructions.intersectsAny(sweep), !stopBounds.intersectsAny(parked) else { continue }
        if previous.cityDistance(start) > 1e-6 { points.append(start) }
        points.append(stop)
        // Easing onto the shoulder changes the last link; check its actual sweep too.
        if points.cityEdges.contains(where: { !available($0.0, $0.1) }) { continue }
        (best, score) = (points, rank)
      } } }
    return best } }

  static func walkerRoute(from a: CGPoint, to b: CGPoint, role: CityResponse, field f: WorldField,
                          integrity: (BuildingID) -> Float = { _ in 1 }, radius: CGFloat? = nil,
                          kaijuSweep: ((CGPoint, CGPoint) -> Bool)? = nil,
                          exhausted: (([CGFloat], Int) -> Void)? = nil) -> [CityPathGraph.Edge] {
    let crush = role == .kaiju, r = radius ?? (crush ? CityScale.kaijuRadius : CityScale.titanRadius), stepH: Float = crush ? 4 : 1.2
    guard let start = f.index(a), let requested = f.index(b), a != b else { return [] }
    let goal: Int
    if f.clearance(requested) < r {
      guard let clear = f.cells(in: b.citySquare(2 * r + 10)).lazy.filter({ f.clearance($0) >= r && f.walkerDepth(f.center($0)) < 0.5 })
        .min(by: { f.center($0).cityDistance(b) < f.center($1).cityDistance(b) }) else { return [] }
      goal = clear
    } else { goal = requested }
    let end = goal == requested ? b : f.center(goal)
    func point(_ cell: Int) -> CGPoint { cell == start ? a : cell == goal ? end : f.center(cell) }
    func weight(_ j: Int) -> CGFloat {
      let p = f.center(j), k = f.clearance(j), depth = f.walkerDepth(p)
      let terrain = CGFloat(4 * Curve.ss(0.3 * stepH, stepH, depth))
      let deck: CGFloat = crush && CityBridge.gradeBounds.contains(p) ? 8 : 0
      let gate: CGFloat = f.valley?.contains(p) == true && f.flags[j] & WorldField.walkable == 0 && (f.flags[j] & WorldField.riverWater == 0 || f.waterDrop(j) > 4) && deck == 0 && !CityBridge.gradeBounds.contains(p) ? 18 : 0
      let building = CGFloat(f.buildings[j].map { max(0, integrity($0)) } ?? 0)
      let clear: CGFloat = crush ? 0.6 * CGFloat(Curve.ss(Double(r + 2), Double(r - 1), Double(k))) +
        8 * building * CGFloat(Curve.ss(Double(r), 0, Double(k))) : exp((r + 0.4 - k) / 0.35)
      return 1 + clear + terrain + deck + gate + 3 * CGFloat(f.fire[j]) / 255
    }
    let result = CityPathGraph.search(count: f.w * f.h, from: start, neighbors: { i -> [Int] in
      var next: [Int] = []; next.reserveCapacity(8)
      f.walkerNeighbors(of: i, radius: r) { j in
        if f.clearance(j) >= r && kaijuSweep?(point(i), point(j)) != false { next.append(j) }
        return false
      }
      return next
    }, cost: { i, j in (j, f.center(i).cityDistance(f.center(j)) * weight(j)) },
       estimate: { f.center($0).cityDistance(f.center(goal)) }, goal: { $0 == goal })
    guard result.destination != nil else { exhausted?(result.distances, goal); return [] }
    let cells = Array(result.ancestors(from: goal).reversed())
    if cells.count == 1 { return kaijuSweep?(a, end) == false ? [] : [.init(a, end, reversing: false)] }
    func p(_ i: Int) -> CGPoint { i == 0 ? a : i == cells.count - 1 ? end : f.center(cells[i]) }
    var lanes: [CityPathGraph.Edge] = [], i = 0
    while i + 1 < cells.count {
      var next = i + 1
      for j in ((i + 2)..<max(i + 2, cells.count)) {
        let from = p(i), to = p(j), length = from.cityDistance(to), count = max(1, Int(ceil(length / (f.cell * 0.5))))
        if kaijuSweep?(from, to) == false { break }
        let unit = from.cityUnit(to: to)
        var cost: CGFloat = 0, clear = true
        for n in 1...count {
          guard let k = f.index(from.cityShift(unit, length * CGFloat(n) / CGFloat(count))), f.clearance(k) >= r else { clear = false; break }
          cost += weight(k)
        }
        let limit = result.distances[cells[j]] - result.distances[cells[i]]
        guard clear, cost * length / CGFloat(count) <= 1.05 * limit else { break }
        next = j
      }
      if p(i) != p(next) { lanes.append(.init(p(i), p(next), reversing: false)) }
      i = next
    }
    return lanes
  }
  struct Path: Sendable { let edges: [CityPathGraph.Edge], length: CGFloat, loops: Bool, entryManeuverEnd: CGFloat?
    init(edges: [CityPathGraph.Edge], loops: Bool = false) {
      (self.edges, length, self.loops, entryManeuverEnd) = (edges, edges.reduce(0) { $0 + $1.length }, loops, nil) }
    init(_ route: CityWorldDirector.RouteMetrics, loops: Bool = false, reverseLegs: Int = 0, entryRadius: CGFloat? = nil) {
      var legs: [CityPathGraph.Edge] = [], edges: [CityPathGraph.Edge] = [], length: CGFloat = 0, maneuver: CGFloat?
      legs.reserveCapacity(route.segments.count)
      for (i, s) in route.segments.enumerated() { let leg = CityPathGraph.Edge(.init(x: s.startX, y: s.startY), .init(x: s.endX, y: s.endY), reversing: i < reverseLegs)
        if let last = legs.last, last.id == leg.id, last.reversing == leg.reversing, abs(last.heading.cross(leg.heading)) < 1e-8 {
          legs[legs.count - 1] = .init(last.start, leg.end, reversing: leg.reversing)
        } else { legs.append(leg) } }
      let closed = loops && !legs.isEmpty && legs.first?.start == legs.last?.end, seam = closed ? legs.last?.fillet(to: legs[0], radius: 1.35) : nil
      var previous = seam
      edges.reserveCapacity(legs.count * 2)
      for (i, leg) in legs.enumerated() { let next = i + 1 < legs.count ? leg.fillet(to: legs[i+1], radius: i < 2 ? entryRadius ?? 1.35 : 1.35) : seam
        let line = CityPathGraph.Edge(previous?.end ?? leg.start, next?.start ?? leg.end, reversing: leg.reversing)
        edges.append(line)
        if let next { edges.append(next) }
        (length, previous) = (length + line.length + (next?.length ?? 0), next)
        if i == 1, entryRadius != nil { maneuver = length } }
      (self.edges, self.length, self.loops, entryManeuverEnd) = (edges, length, closed, maneuver) } }
  private func blocked(_ edge: CityPathGraph.Edge, from start: CGFloat = 0, halfWidth: CGFloat) -> CGFloat? {
    let sweep = closures.padded(by: halfWidth)
    var s = start
    repeat {
      let end = edge.curvature == 0 ? edge.length : min(s + 0.35, edge.length)
      if let hit = sweep.firstHit(edge.point(s), edge.point(end)) { return s + (end - s) * hit }
      s = end
    } while s < edge.length
    return nil }
  fileprivate func obstruction(_ car: Locomotion.Lane) -> CGFloat? { guard !closures.isEmpty else { return nil }
    let edges = car.path.edges
    var distance = car.distance - car.s, edge = car.edge
    for i in 0..<(car.path.loops ? edges.count + 1 : edges.count - edge) { let lane = edges[edge]
      if let s = blocked(lane, from: i == 0 ? car.s : 0, halfWidth: car.style.width / 2) { return distance + s }
      distance += lane.length
      edge = edge + 1 == edges.count ? 0 : edge + 1 }
    return nil }
  private func checked(_ path: Path, halfWidth: CGFloat = 0) -> Path? {
    path.edges.isEmpty || (!closures.isEmpty && path.edges.contains { blocked($0, halfWidth: halfWidth) != nil }) ? nil : path }
  private func roadPoint(_ p: CGPoint, cityOnly: Bool = false) -> CGPoint? {
    network.segments.lazy.filter { $0.isGrid && (!cityOnly || $0.layer == .city) && $0.strip(half: $0.half).contains(p) }
      .map { $0.point(along: $0.station(p)) }.min { p.cityDistance($0) < p.cityDistance($1) } }
  fileprivate func replan(_ old: Path, edge: Int = 0, station: CGFloat = 0, halfWidth: CGFloat = 0) -> Path? {
    let lanes = old.edges
    guard lanes.indices.contains(edge) else { return nil }
    let p = lanes[edge].point(station)
    guard let start = roadPoint(p), let j = lanes.indices.last(where: { roadPoint(lanes[$0].end) != nil }), j >= edge,
          let end = roadPoint(lanes[j].end), let route = path(from: start, to: end), let first = route.edges.first else { return nil }
    var next = route.edges
    if first.start != p { next.insert(.init(p, first.start, reversing: false), at: 0) }
    if let last = next.last, last.end != lanes[j].end { next.append(.init(last.end, lanes[j].end, reversing: false)) }
    next += lanes[(j+1)...]
    if old.loops { next += lanes[..<edge]; if station > 0 { next.append(lanes[edge].slice(0, station)) } }
    return checked(.init(edges: CityPathGraph.Edge.rounded(next), loops: old.loops), halfWidth: halfWidth) ?? checked(.init(edges: next, loops: old.loops), halfWidth: halfWidth) }
  func permits(_ route: CityPathGraph.RoundTrip) -> Bool { closures.permits(route.inbound) && closures.permits(route.outbound) }
  func path(centerline: [CGPoint]) -> Path? { guard !centerline.cityEdges.contains(where: { closures.blocks($0, $1) }) else { return nil }
    return checked(.init(network.drivingPath(centerline).inbound)) }
  func path(from origin: CGPoint, to target: CGPoint) -> Path? {
    roadCenterline(from: origin, to: target).flatMap(path(centerline:)) }
  fileprivate func parkingPath(_ spot: CityParkingSpot, departing: Bool, from origin: CGPoint?, backfill: Bool) -> Path? {
    let route = departing ? spot.route.outbound : spot.route.inbound, legs = route.segments
    guard let f = legs.first else { return nil }
    func plan(_ path: Path) -> Path? { checked(path) ?? replan(path) }
    if departing, case .lot = spot.target, legs.count > 1 {
      let e = legs[1], x = f.endX, y = f.endY, pivot = (x - (e.endX - x) / e.length * 1.30, y - (e.endY - y) / e.length * 1.30)
      return plan(.init(.init([(f.startX, f.startY), (x, y), pivot] + legs.dropFirst().map { ($0.endX, $0.endY) }), reverseLegs: 2)) }
    guard !departing, let p = origin else { return plan(.init(route)) }
    if abs(p.x - CityVehicleSystem.queueHead.x) > 0.01 { guard let center = roadPoint(p, cityOnly: true) else { return plan(.init(route)) }
      guard let line = roadCenterline(from: center, to: spot.roadAccess),
        let suffix = legs.indices.min(by: { i, j in
          CGPoint(x: legs[i].endX, y: legs[i].endY).cityDistance(spot.roadAccess) < CGPoint(x: legs[j].endX, y: legs[j].endY).cityDistance(spot.roadAccess)
        }) else { return nil }
      let local = network.drivingPath(line).inbound.segments
      let join = CityWorldDirector.RouteMetrics([p.cityPair] + local.prefix(1).map { ($0.startX, $0.startY) }
        + local.map { ($0.endX, $0.endY) } + legs.dropFirst(suffix).map { ($0.endX, $0.endY) })
      return plan(.init(join)) }
    // The head has room for a diagonal merge. A backfill must first clear the
    // shoulder laterally so its nose cannot sweep into the occupied berth ahead.
    let lateral = abs(f.startX - p.x), lead = backfill ? 0.12 : min(0.65, lateral / 2)
    let mergeY = p.y + lead + (backfill ? 0.10 : lateral)
    var points = [p.cityPair, (p.x, p.y + lead), (f.startX, mergeY)]
    if f.startY > mergeY { points.append((f.startX, f.startY)) }
    points.append(contentsOf: legs.lazy.map { ($0.endX, $0.endY) })
    return plan(.init(.init(points), entryRadius: backfill ? 0.12 : 0.75)) } }
extension Locomotion {
struct Lane: Sendable { static let maxYawRate: CGFloat = 2.4
  var path: CityPathGraph.Path
  let style: CityScale.Vehicle, cruise: CGFloat, start: Date
  var edge = 0, s: CGFloat = 0, speed: CGFloat = 0, distance: CGFloat = 0, admitted = false, staging = false, unused: CGFloat = 0
  var stop: Int?, waited: Double = 0, brake: Double = 0, yaw: CGFloat?, yielding = false, obstruction: CGFloat?
  private(set) var prior: (position: CGPoint, yaw: CGFloat, brake: Double)?
  fileprivate mutating func snapshot(at p: CGPoint) { let h = heading; prior = (p, atan2(h.dy, h.dx), brake) }
  func presentedPosition(_ alpha: Double) -> CGPoint {
    let p = position
    guard alpha < 1, distance > 0, !finished, let from = prior?.position else { return p }
    return .init(x: from.x + (p.x - from.x) * alpha, y: from.y + (p.y - from.y) * alpha) }
  fileprivate func presented(_ alpha: Double) -> (heading: CGVector, brake: Double) {
    let h = heading
    guard let prior, alpha < 1 else { return (h, brake) }
    let from = CGVector(dx: cos(prior.yaw), dy: sin(prior.yaw)), yaw = prior.yaw + alpha * from.turn(to: h)
    return (.init(dx: cos(yaw), dy: sin(yaw)), alpha < 0.5 ? prior.brake : brake)
  }
  var roadGap: CGFloat { obstruction.map { max(0, $0 - distance - style.length / 2 - 0.1) } ?? .infinity }
  fileprivate var brakingDistance: CGFloat { speed * speed / 18 }
  mutating func apply(_ graph: CityPathGraph) {
    obstruction = graph.obstruction(self)
    guard obstruction != nil, !staging, let alternative = graph.replan(path, edge: edge, station: s, halfWidth: style.width / 2) else { return }
    let h = heading
    (path, edge, s, distance, obstruction, stop, waited, yaw) = (alternative, 0, 0, 0, nil, nil, 0, atan2(h.dy, h.dx)) }
  var lane: CityPathGraph.Edge { path.edges[edge] }
  var position: CGPoint { lane.point(s) }
  private func facing(_ at: CGFloat) -> CGVector { let leg = lane, h = leg.tangent(at)
    return leg.reversing ? h.cityScaled(-1) : h }
  var heading: CGVector { yaw.map { .init(dx: cos($0), dy: sin($0)) } ?? facing(s) }
  var finished: Bool { !path.loops && distance >= path.length }
  var station: CGFloat { lane.origin + s }
  func pose(_ ahead: CGFloat) -> (CGPoint, CGVector) { if ahead > 0, !finished, ahead < lane.length - s { return (lane.point(s + ahead), facing(s + ahead)) }
    var future = self
    future.advance(ahead)
    return (future.position, future.heading) }
  /// Moves along the lane. A car turns at a bounded rate, so at a joint sharper than one step's turn it stops and turns in place instead of sliding sideways. Bends and slight joints cost no time.
  mutating func advance(_ travel: CGFloat, dt: CGFloat? = nil, grip: CGFloat = 1) { let travel = min(travel, roadGap)
    guard travel > 0, !finished, !path.edges.isEmpty else { return }
    let h = dt == nil ? .zero : heading, maximum = dt.map { $0 * Self.maxYawRate * grip } ?? .infinity
    var left = dt == nil && path.loops ? CGFloat(Motion.cycle(Double(travel), period: Double(path.length))) : travel
    var budget = maximum, moved: CGFloat = 0, shift = false, dir = h
    func face(_ target: CGVector) -> Bool { let need = dir.turn(to: target), angle = abs(need)
      if angle <= budget + 1e-9 { budget = max(0, budget - angle); dir = target; return true }
      let a = atan2(dir.dy, dir.dx) + (need < 0 ? -budget : budget); dir = .init(dx: cos(a), dy: sin(a)); budget = 0; return false }
    while left > 0 { let target = facing(s)
      if dt != nil, dir != target, !face(target) { break }
      let leg = lane, room = leg.length - s, k = abs(leg.curvature), step = Locomotion.consume(&left, upTo: k == 0 ? room : min(room, budget / k))
      (s, distance, moved, budget) = (s + step, distance + step, moved + step, max(0, budget - step * k))
      if dt != nil { dir = facing(s) }
      guard step == room else { break }
      s = leg.length
      if edge + 1 < path.edges.count { edge += 1 } else if path.loops { (edge, distance) = (0, 0); obstruction = obstruction.map { $0 - path.length } } else { (distance, unused) = (path.length, left)
        break }
      (s, shift) = (0, dt != nil && leg.reversing != lane.reversing)
      if shift { break } }
    yaw = nil
    if let dt { let natural = facing(s)
      if dir != natural { yaw = atan2(dir.dy, dir.dx) }
      speed = finished || shift ? 0 : moved / dt
    } }
  /// Back the way it came.
  mutating func backUp(_ travel: CGFloat) { speed = 0
    guard yaw == nil, distance > travel else { return }
    if s <= travel { guard edge > 0, path.edges[edge - 1].reversing == lane.reversing, path.edges[edge - 1].tangent(path.edges[edge - 1].length).dot(lane.tangent(0)) > 0.999 else { return }
      edge -= 1; s += lane.length }
    (s, distance) = (s - travel, distance - travel) }
  mutating func advance(toward limit: CityTrafficControl.Limit, dt: TimeInterval, grip: CGFloat = 1) {
    let t = CGFloat(dt), next = min(limit.gap / t, max(speed - 9 * t * grip, min(limit.speed * grip.squareRoot(), speed + 2.4 * t * grip)))
    (speed, brake) = (next, next < speed - 0.02 * t || (limit.gap.isFinite && next < 0.08) ? 0.25 : max(0, brake - dt))
    advance(next * t, dt: t, grip: grip) }
  var desiredSpeed: CGFloat { var target = path.loops || staging ? cruise : min(cruise, max(0.65, (path.length - distance) * 1.7)), reach = -s
    let reverse = lane.reversing
    for leg in path.edges[edge...] { if reach > 7 { break }
      if leg.reversing != reverse { return min(target, max(0.20, safeSpeed(reach))) }
      if leg.speedLimit < target { target = min(target, safeTurnSpeed(reach, leg.speedLimit)) }
      reach += leg.length }
    return target }
  private func safeTurnSpeed(_ gap: CGFloat, _ speed: CGFloat) -> CGFloat { gap <= 0.01 ? speed : safeSpeed(gap, leader: speed) }
  fileprivate func conflicts(with b: Locomotion.Lane, entering: Bool, at p: CGPoint? = nil, otherAt q: CGPoint? = nil) -> Bool {
    if entering, b.lane.id == lane.id { return abs(station - b.station) < trafficHeadway(style, b.style) + 0.1 }
    let p = p ?? position, q = q ?? b.position
    if !entering, abs(p.x - q.x) >= 4 || abs(p.y - q.y) >= 4 { return false }
    let h = CityVehicleHeading(direction: heading).direction, k = CityVehicleHeading(direction: b.heading).direction
    if !entering, staging || b.staging {
      return CityVoxelVehicles.footprint(center: p, heading: h, style: style).intersects(CityVoxelVehicles.footprint(center: q, heading: k, style: b.style)) }
    return hits((p,h), b, (q,k)) }
  fileprivate func overlaps(_ r: CGRect) -> Bool { trafficBodiesOverlap(position, heading, style.length, style.width, r.cityCenter, .init(dx: 1,dy: 0), r.width, r.height) }
  fileprivate func hits(_ p: (CGPoint,CGVector), _ b: Locomotion.Lane, _ q: (CGPoint,CGVector)) -> Bool {
    let reach = CityScale.Vehicle.maximumTurningRadius * 2 + 0.01
    return abs(p.0.x - q.0.x) <= reach && abs(p.0.y - q.0.y) <= reach
      && trafficBodiesOverlap(p.0, p.1, style.length, style.width, q.0, q.1, b.style.length, b.style.width, padding: 0.004) } }
}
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
  private struct Gate: Sendable { let control: Int, approach: Int?, heading: CGVector, half, setback: CGFloat }
  private typealias Tile = WorldSpace.Tile
  // Freeze each network's buckets in WorldSpace's sparse tile layout. Keep full
  // keys (including off-atlas tiles) and the original order inside each bucket.
  private struct TileTable<Element: Sendable>: Sendable {
    private var bins: [(tile: Tile, entries: [Element])?]
    init(_ source: [Tile: [Element]]) {
      var capacity = 1
      while capacity < source.count * 2 { capacity *= 2 }
      bins = .init(repeating: nil, count: capacity)
      for (tile, entries) in source {
        let i = slot(tile)
        bins[i] = (tile, entries)
      }
    }
    private func slot(_ tile: Tile) -> Int {
      let mask = bins.count - 1
      var i = ((tile.x &* 73_856_093) ^ (tile.y &* 19_349_663)) & mask
      while let bin = bins[i], bin.tile != tile { i = (i + 1) & mask }
      return i
    }
    subscript(_ tile: Tile) -> [Element]? { bins[slot(tile)]?.entries }
  }
  let controls: [Control], approaches: [Approach], crosswalks: [CityRoadNetwork.Crosswalk], walkSignals: [Int?]
  private let gates: TileTable<Gate>, zebras: TileTable<Int>, junctionBoxes, bands: [CGRect]
  private struct StripeHull: Sendable { let center: CGPoint, width, height: CGFloat }
  private let hullTiles: TileTable<StripeHull>
  var stopApproachCount: Int { approaches.lazy.filter(\.stopSign).count }
  static let stopBarWidth: CGFloat = 0.16, stopBarGap: CGFloat = 0.12, curbWait: CGFloat = 0.12, cycle = 18.4, stopSignDwell = 1.0, noseGap: CGFloat = 0.14, backingSpeed: CGFloat = 0.65
  private typealias Road = CityRoadNetwork
  private static let greenEnd = 7.0, yellowEnd = 8.6, zebraReach = Road.crosswalkSetback + Road.crosswalkDepth / 2
  // Walker positions use Float; a route along a stripe edge can round outside it.
  private static let walkEdgeTolerance: CGFloat = 0.001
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
    let bands = walks.map(\.band); (self.bands, junctionBoxes) = (bands, controls.map { $0.intersection.conflictBox })
    (self.controls, self.approaches, crosswalks, walkSignals) = (controls, approaches, walks, signals)
    self.gates = TileTable(gates)
    self.zebras = TileTable(zebras)
    // For boolean probes only: every rotated vehicle fits inside this
    // expansion, so its center tile suffices. Ordered visits keep the old grid.
    var hulls: [Tile: [StripeHull]] = [:]
    for band in bands {
      let hull = StripeHull(center: band.cityCenter, width: band.width, height: band.height)
      Tile.cover(band.cityInset(-CityScale.Vehicle.maximumTurningRadius - 0.01)) {
        hulls[$0, default: []].append(hull)
      }
    }
    hullTiles = TileTable(hulls) }
  private func clock(_ i: Int, _ horizontal: Bool, _ date: Date) -> Double {
    Motion.cycle(Motion.seconds(date) + controls[i].phaseOffset - (horizontal ? Self.cycle / 2 : 0), period: Self.cycle) }
  private func walkPhase(_ i: Int, at date: @autoclosure () -> Date) -> Double? {
    walkSignals[i].map { clock($0, !crosswalks[i].crossesHorizontal, date()) }
  }
  private func forEachCrosswalk(from p: CGPoint, to q: CGPoint, local: (Tile, [Int])? = nil, _ visit: (Int) -> Void) {
    Tile.cover(.citySpan(p, q)) { tile in
      if let local, local.0 == tile { local.1.forEach(visit) }
      else { zebras[tile]?.forEach(visit) }
    }
  }
  func aspect(forApproach i: Int, at date: Date) -> Aspect { let a = approaches[i], t = clock(a.control, a.direction.dx != 0, date)
    return a.stopSign ? .red : t < Self.greenEnd ? .green : t < Self.yellowEnd ? .yellow : .red }
  func permitsStep(from p: CGPoint, to q: CGPoint, at date: Date, vehiclesInCrosswalks: Set<Int> = []) -> Bool {
    for i in zebras[Tile(q)] ?? [] {
      let band = bands[i]
      if vehiclesInCrosswalks.contains(i) {
        let edge = band.cityInset(-Self.walkEdgeTolerance)
        if edge.contains(q) && !edge.contains(p) { return false }
      }
      if band.contains(q), !band.contains(p), let phase = walkPhase(i, at: date), phase >= Self.greenEnd { return false }
    }
    return true }
  func isOnCrosswalk(_ p: CGPoint) -> Bool { zebras[Tile(p)]?.contains { bands[$0].contains(p) } == true }
  func stepSegment(from p: CGPoint, to q: CGPoint, length: CGFloat, speed: CGFloat, time: TimeInterval,
                   endingAt end: Date, checkingSignals: Bool = true, vehiclesInCrosswalks: Set<Int> = [],
                   onVehicleHold: (Int) -> Void = { _ in }) -> (distance: CGFloat, leftover: TimeInterval, waiting: Bool) {
    var travelled: CGFloat = 0, left = time, prior = (CGFloat(0.001), Int.max)
    while true {
      var next = (CGFloat.infinity, Int.max)
      if (checkingSignals || !vehiclesInCrosswalks.isEmpty) && length > 1e-6 {
        forEachCrosswalk(from: p, to: q) { i in
          let occupied = vehiclesInCrosswalks.contains(i)
          guard occupied || (checkingSignals && walkSignals[i] != nil),
            let (lo, hi) = citySegmentInterval(p, q, occupied ? bands[i].cityInset(-Self.walkEdgeTolerance) : bands[i]),
            hi - lo > 1e-6 else { return }
          let key = (lo * length, i)
          if key > prior && key < next { next = key } } }
      let target = min(length, max(travelled, next.0 - Self.curbWait)), room = target - travelled
      var budget = speed * CGFloat(left)
      let step = Locomotion.consume(&budget, upTo: room)
      guard step == room else { return (travelled + step, 0, false) }
      (travelled, left) = (target, speed > 0 ? Double(budget / speed) : left)
      guard next.1 != Int.max else { return (travelled, left, false) }
      if checkingSignals, let t = walkPhase(next.1, at: end - left) {
        let wait = t + Double(max(0, next.0 - travelled) / speed) >= Self.greenEnd ? Self.cycle - t : 0
        if wait > 0, wait >= left { return (travelled, 0, true) }
        left -= wait
      }
      if vehiclesInCrosswalks.contains(next.1) {
        onVehicleHold(next.1)
        return (travelled, 0, true)
      }
      prior = next
    }
  }
  struct RoadState { /// `left`: the way to go until the car must be inside; the claim ends once it is out again.
    struct Owner { let driver: String, slot: Int; var left: CGFloat
      func index(in ids: [String]) -> Int? { ids.indices.contains(slot) && ids[slot] == driver ? slot : ids.firstIndex(of: driver) } }
    var owners: [Int: Owner] = [:], waiting: [String: (Int, Date)] = [:]
    /// Where each car last got on by its own length, and how long ago.
    var spots: [String: (at: CGPoint, time: Double)] = [:] }
  /// No light and no queue in order holds a car this long. From here on it goes by what is really in its way.
  static let patience = 2 * cycle
  struct Limit { var speed: CGFloat, gap: CGFloat = .infinity, committed = false, patient = false, backing = false
    fileprivate var heading: CGVector = .zero, forecast: (CGPoint, CGVector) = (.zero, .zero)
    fileprivate var originOverlap = false, originZebra: Bool?
    mutating func stop(_ d: CGFloat, leader: CGFloat = 0) { (speed, gap) = (min(speed, safeSpeed(d, leader: leader)), min(gap, max(0, d))) } }
  fileprivate func canPause(_ car: Locomotion.Lane) -> Bool { let p = car.position, m = car.style.length / 2 + car.brakingDistance + 0.25
    return gates[Tile(p)]?.contains { junctionBoxes[$0.control].cityInset(-m).contains(p) } != true
      && !Tile.contains(in: p.citySquare(m)) { zebras[$0]?.contains { bands[$0].cityInset(-m).contains(p) } == true } }
  fileprivate func visitCrosswalks(at p: CGPoint, heading: CGVector, style: CityScale.Vehicle, until visit: (Int) -> Bool) -> Bool {
    let h = CityVehicleHeading(direction: heading).direction, r = CityVoxelVehicles.footprint(center: p, heading: h, style: style)
    return Tile.contains(in: r) { zebras[$0]?.contains { i in let band = bands[i]
      return trafficBodiesOverlap(p, h, style.length, style.width, band.cityCenter, .init(dx: 1, dy: 0), band.width, band.height) && visit(i)
    } == true }
  }
  private func onZebra(_ car: Locomotion.Lane, at p: CGPoint, heading: CGVector) -> Bool {
    guard let candidates = hullTiles[Tile(p)] else { return false }
    let h = CityVehicleHeading(direction: heading).direction
    return candidates.contains { band in
      trafficBodiesOverlap(p, h, car.style.length, car.style.width,
                           band.center, .init(dx: 1, dy: 0), band.width, band.height)
    }
  }
  private static let walkerBuffer: CGFloat = 0.6
  func occupyCrosswalks(for car: Locomotion.Lane, in occupied: inout Set<Int>) {
    // Pedestrians take a full fixed step between vehicle publications. A
    // turning nose may already be committed before it reaches the stripe.
    let now = (car.position, car.heading)
    var entry: CGFloat = 0, pose = now
    if !onZebra(car, at: now.0, heading: now.1) {
      // A car on a straight approach can still wait at the bar; do not
      // reserve its crossing early and strand people on the opposite curb.
      guard car.lane.curvature != 0 else { return }
      entry = min(car.roadGap, car.speed * WorldClock.dt)
      guard entry > 0 else { return }
      pose = car.pose(entry)
      guard onZebra(car, at: pose.0, heading: pose.1) else { return }
    }
    _ = visitCrosswalks(at: pose.0, heading: pose.1, style: car.style) { i in
      occupied.insert(i)
      // A narrow exit can leave no waiting room between stripes. Measure
      // along the actual turn until the rear is clear, not the entry tangent.
      let band = bands[i]
      var d = entry
      if abs(crosswalks[i].crossesHorizontal ? pose.1.dx : pose.1.dy) > 0.999 {
        d += pose.0.toward(band.cityCenter).dot(pose.1) + (Road.crosswalkDepth + car.style.length) / 2
      } else {
        let reach = min(car.roadGap, entry + hypot(band.width, band.height) + car.style.length)
        while d < reach {
          d += Self.walkerBuffer / 2
          let q = car.pose(d)
          if !trafficBodiesOverlap(q.0, CityVehicleHeading(direction: q.1).direction, car.style.length, car.style.width,
                                   band.cityCenter, .init(dx: 1, dy: 0), band.width, band.height) { break }
        }
      }
      let exit = car.pose(d + Self.walkerBuffer)
      _ = visitCrosswalks(at: exit.0, heading: exit.1, style: car.style) { j in
        occupied.insert(j)
        return false
      }
      return false
    }
  }
  enum Crossing { case zebra(CGRect, Bool, radius: CGFloat), approaching(CGRect), loose }
  typealias Occupied = (walker: CGPoint, crossing: Crossing)
  // One immutable set of crossings feeds all lane substeps in a frame. Only
  // boolean holds use spatial order; ordered stop reductions still read entries.
  fileprivate struct CrossingIndex {
    var entries: [Occupied] = [], approaching: [Occupied] = []
    var reserved = Set<Int>()
    private var centers = WorldSpace(pitch: 8)
    private var reservesBand: [Bool] = []
    private var reach: CGFloat = 0
    mutating func rebuild() {
      centers.reset()
      reservesBand.removeAll(keepingCapacity: true)
      var extent: CGFloat = 0
      for (walker, crossing) in entries {
        let band: CGRect
        switch crossing {
        case let .zebra(rect, _, _):
          band = rect
          reservesBand.append(rect.cityInset(-CityTrafficControl.walkEdgeTolerance).contains(walker))
          let d = rect.cityCenter.toward(walker)
          extent = max(extent, max(abs(d.dx), abs(d.dy)) + CityTrafficControl.walkerBuffer)
        case let .approaching(rect):
          band = rect
          reservesBand.append(true)
        case .loose:
          centers.append(walker)
          reservesBand.append(false)
          continue
        }
        centers.append(band.cityCenter)
        extent = max(extent, max(band.width, band.height) / 2)
      }
      // Both the buffered walker and the entire band fit this square about
      // the band center. Add the largest rotated hull and roundoff slack.
      reach = extent + CityScale.Vehicle.maximumTurningRadius + 0.01
    }
    func contains(near p: CGPoint, where matches: (Occupied, Bool) -> Bool) -> Bool {
      centers.contains(near: p, radius: reach) { matches(entries[$0], reservesBand[$0]) }
    }
  }
  fileprivate func appendOccupied(_ p: CGPoint, radius: Float = Locomotion.Kind.civilian.trait.radius, stripes: [Int]? = nil, to result: inout [Occupied]) {
    for i in stripes ?? zebras[Tile(p)] ?? [] { let z = crosswalks[i], band = bands[i]
      if band.cityInset(-0.12).contains(p) { result.append((p, .zebra(band, z.crossesHorizontal, radius: CGFloat(radius)))) } } }
  func occupied(_ walkers: [CGPoint]) -> [Occupied] { var result: [Occupied] = []
    for p in walkers { appendOccupied(p, to: &result) }
    return result }
  fileprivate func includeCitizens(_ walkers: [Locomotion.Body], at date: Date, in crossings: inout CrossingIndex) {
    // A vehicle takes time to clear the full marking even after its nose has entered.
    // Reserve it for walkers already heading off the curb in that interval.
    let horizon = 2.0
    crossings.reserved.removeAll(keepingCapacity: true)
    crossings.approaching.removeAll(keepingCapacity: true)
    for walker in walkers where walker.surface == .ground && !walker.winching {
      let p = CGPoint(city: walker.p), v = CGVector(dx: CGFloat(walker.v.x), dy: CGFloat(walker.v.y))
      let tile = Tile(p), stripes = zebras[tile] ?? []
      appendOccupied(p, radius: walker.kind.trait.radius, stripes: stripes, to: &crossings.entries)
      guard v != .zero, v.norm > 0.1 else { continue }
      let q = p.cityShift(v, horizon)
      forEachCrosswalk(from: p, to: q, local: (tile, stripes)) { i in
        guard !crossings.reserved.contains(i) else { return }
        let band = bands[i], horizontal = crosswalks[i].crossesHorizontal
        let across = horizontal ? v.dy : v.dx, along = horizontal ? v.dx : v.dy
        let station = horizontal ? p.y : p.x, lo = horizontal ? band.minY : band.minX, hi = horizontal ? band.maxY : band.maxX
        guard abs(across) >= abs(along), (across > 0 ? station < lo : station > hi),
              let (entry, exit) = citySegmentInterval(p, q, band), exit > entry else { return }
        let eta = Double(entry) * horizon
        if let phase = walkPhase(i, at: date + eta), phase >= Self.greenEnd && eta + Self.cycle - phase >= horizon { return }
        crossings.reserved.insert(i)
        crossings.approaching.append((p, .approaching(band)))
      }
    }
  }
  fileprivate func seedApproach(_ car: inout Locomotion.Lane, ordinal: Int) {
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
  /// The next stop line, except those of the junctions the car already holds.
  private func gateAhead(_ car: Locomotion.Lane, _ p: CGPoint, _ h: CGVector, holds: (Int) -> Bool) -> (Gate, CGFloat)? { guard car.lane.surface.control == .intersection else { return nil }
    var best: (Gate, CGFloat)?
    for g in gates[Tile(p)] ?? [] where h.dot(g.heading) > 0.92 && !holds(g.control) {
      let d = g.heading, reach = p.toward(controls[g.control].intersection.point), side = -d.cross(reach), gap = reach.dot(d) - g.setback - Self.noseGap - car.style.length / 2
      if side > 0.02, side < g.half + 0.15, gap >= -0.05, gap < min(7, best?.1 ?? .infinity), car.pose(max(0, gap)).1.dot(d) >= 0.9 { best = (g, max(0, gap)) } }
    return best }
  func limits(_ ids: [String], _ cars: inout [Locomotion.Lane], state: inout RoadState, nearby: WorldSpace, pedestrians: [Occupied], at date: Date, dt: Double,
              obstacles: WorldSpace? = nil, constrain: (Int, inout Locomotion.Lane, inout Limit) -> Void = { _, _, _ in }) -> [Limit] {
    var result: [Limit] = []
    var crossings = CrossingIndex()
    crossings.entries = pedestrians
    crossings.rebuild()
    fillLimits(ids, &cars, into: &result, state: &state, nearby: nearby, crossings: crossings, at: date, dt: dt, obstacles: obstacles, constrain: constrain)
    return result
  }
  fileprivate func fillLimits(_ ids: [String], _ cars: inout [Locomotion.Lane], into limits: inout [Limit], state: inout RoadState,
                              nearby: WorldSpace, crossings: CrossingIndex, at date: Date, dt: Double, obstacles: WorldSpace?,
                              constrain: (Int, inout Locomotion.Lane, inout Limit) -> Void) {
    let pedestrians = crossings.entries
    limits.removeAll(keepingCapacity: true); limits.reserveCapacity(cars.count)
    for i in cars.indices {
      var limit = Limit(speed: cars[i].desiredSpeed, heading: cars[i].heading)
      constrain(i, &cars[i], &limit)
      let p = nearby.positions[i], spot = state.spots[ids[i]].flatMap { $0.at.cityDistance(p) < cars[i].style.length ? $0 : nil } ?? (at: p, time: 0)
      state.spots[ids[i]] = (spot.at, spot.time + dt); limit.patient = spot.time > Self.patience
      limits.append(limit)
    }
    if state.spots.count > ids.count { let present = Set(ids); state.spots = state.spots.filter { present.contains($0.key) } }
    for (j, var o) in state.owners { if let i = o.index(in: ids) {
        // Whoever was let in and cannot go gives the junction back, behind all who wait for it.
        if limits[i].patient, o.left > 0, !cars[i].overlaps(junctionBoxes[j].cityInset(-0.1)) {
          state.owners[j] = nil; state.spots[ids[i]]?.time = 0; state.waiting[ids[i]] = nil
          continue }
        o.left -= cars[i].speed * dt
        if o.left > -0.5 || cars[i].overlaps(junctionBoxes[j].cityInset(-Self.zebraReach - 0.06)) { limits[i].committed = true; state.owners[j] = o
          continue } }
      state.owners[j] = nil }
    func onOriginZebra(_ i: Int) -> Bool {
      if let cached = limits[i].originZebra { return cached }
      let occupied = onZebra(cars[i], at: nearby.positions[i], heading: limits[i].heading)
      limits[i].originZebra = occupied
      return occupied }
    // A gate only governs its junction. Other zebras (including the far side
    // of a turn) still need space for the entire hull, not just the next pose.
    func crosswalkHold(_ i: Int, _ car: Locomotion.Lane, _ limit: Limit) -> CGFloat? {
      let p = nearby.positions[i], stride: CGFloat = 0.2
      let reach = min(limit.gap, car.roadGap, max(0.4, car.speed * car.speed / 6.4 + car.speed * dt + stride))
      let radius = hypot(car.style.length, car.style.width) / 2
      guard reach > 0, Tile.contains(in: p.citySquare(reach + radius), where: { tile in
        zebras[tile]?.contains { bands[$0].cityDistance(to: p) <= reach + radius } == true
      }), !onOriginZebra(i) else { return nil }

      var d = min(stride, reach), pose = car.pose(d)
      while !onZebra(car, at: pose.0, heading: pose.1) {
        if d >= reach { return nil }
        d = min(reach, d + stride)
        pose = car.pose(d)
      }
      // Adjacent junctions can form a continuous chain of crossings. Stop
      // at the first clear pose, a physical limit, or one full route lap.
      let remaining = car.path.loops ? car.path.length : car.path.length - car.distance
      let entry = d, hold = max(0, d - 2 * stride), end = min(limit.gap, car.roadGap, remaining)
      while true {
        let heading = CityVehicleHeading(direction: pose.1).direction
        let hull = (pose.0, heading)
        // Reserve the first fully clear pose too, including the actual following
        // buffer; testing only poses on the stripe lets a queue block its exit.
        if nearby.contains(near: hull.0, radius: 4, where: { j in
          guard j != i else { return false }
          let other = cars[j], point = nearby.positions[j], direction = CityVehicleHeading(direction: other.heading).direction
          let separation = hull.0.toward(point)
          let following = heading.dot(direction) > 0.92 && abs(separation.cross(heading)) < (car.style.width + other.style.width) / 2
            && (0..<trafficHeadway(car.style, other.style)).contains(separation.dot(heading))
          return following || car.hits(hull, other, (point, direction))
        }) { return hold }
        if crossings.contains(near: hull.0, where: { pedestrian, reservesBand in
          let band: CGRect
          switch pedestrian.crossing {
          case let .zebra(rect, _, _):
            let point = hull.0.toward(pedestrian.walker)
            if hypot(max(0, abs(point.dot(heading)) - car.style.length / 2),
                     max(0, abs(point.cross(heading)) - car.style.width / 2)) < Self.walkerBuffer { return true }
            guard reservesBand, !limit.patient else { return false }
            band = rect
          case let .approaching(rect):
            guard !limit.patient else { return false }
            band = rect
          case .loose: return false
          }
          // Yield before the stripe, not when a pedestrian has reached this lane.
          return trafficBodiesOverlap(hull.0, heading, car.style.length, car.style.width,
                                      band.cityCenter, .init(dx: 1, dy: 0), band.width, band.height)
        }) { return hold }
        if let obstacles {
          let gap = obstacles.gap(car, at: hull.0, heading: heading)
          if gap.overlap || gap.stop <= stride { return hold }
        }
        if d != entry, !onZebra(car, at: pose.0, heading: pose.1) {
          // A sliver between two stripes is not a safe waiting space.
          let exit = car.pose(d + Self.walkerBuffer)
          if !onZebra(car, at: exit.0, heading: exit.1) { return nil }
        }
        // A drive that ends on the stripes has no far side to wait for.
        guard d + stride <= end else { return end == remaining ? nil : hold }
        d += stride
        let next = car.pose(d)
        guard next.0 != pose.0 else { return hold }
        pose = next
      }
    }

    var winners: [Int: (i: Int, gap: CGFloat, since: Date, boxes: [(control: Int, ahead: CGFloat)])] = [:], waiting: [String: (Int, Date)] = [:]
    for (i, id) in ids.enumerated() { let car = cars[i], p = nearby.positions[i], h = limits[i].heading
      let lane = car.lane.id
      if !lane.turn { let station = car.station
        var closest = 7 + car.style.length, leader: Int?
        _ = nearby.contains(near: p, radius: 10) { j in
          guard i != j, cars[j].lane.id == lane else { return false }
          let d = cars[j].station - station
          if d > 0, d < closest { (closest, leader) = (d, j) }
          return false }
        if let j = leader {
          let gap = closest - trafficHeadway(car.style, cars[j].style)
          // A driver already clearing the stripes can use the following buffer,
          // but still leaves clearance between the two physical bodies.
          let clearing = gap < 0.35 && onOriginZebra(i)
          limits[i].stop(gap + (clearing ? 0.25 : 0), leader: cars[j].speed)
        } }
      if !pedestrians.isEmpty {
        for (walker, crossing) in pedestrians { let d = p.toward(walker), ahead = d.dot(h), across = abs(d.cross(h))
          guard ahead > 0, across < 1.3, case let .zebra(band, horizontal, bodyRadius) = crossing else { continue }
          if limits[i].committed || onOriginZebra(i) {
            // A car already crossing must clear the markings, but still yields
            // to a person actually in its path rather than to the whole band.
            let side = max(0, across - car.style.width / 2), radius = Self.walkerBuffer
            // A walker held beside a door by VehicleHull.push cannot step
            // away through a crowd. Straight travel sweeps no new space there.
            // Keep the full stopping margin at the nose, on turns and on entry.
            if car.lane.curvature == 0, ahead <= car.style.length / 2, side >= bodyRadius { continue }
            if ahead < 8, side < radius {
              limits[i].stop(ahead - car.style.length / 2 - sqrt(radius * radius - side * side))
            }
          } else if abs(horizontal ? h.dx : h.dy) > 0.5, !limits[i].patient || across < car.style.width / 2 + Self.walkerBuffer {
            let gap = p.toward(band.cityCenter).dot(h) - (abs(h.dx) * band.width + abs(h.dy) * band.height + car.style.length) / 2 - 0.25
            if gap >= -0.2 && gap < 7 { limits[i].stop(gap) }
          }
        }
      }
      if let hold = crosswalkHold(i, car, limits[i]) { limits[i].stop(hold) }
      guard let (g, gap) = gateAhead(car, p, h, holds: { state.owners[$0]?.driver == id }) else { (cars[i].stop, cars[i].waited) = (nil, 0)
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
         let boxes = passage(car, i, g, gap, cars, nearby, pedestrians, date, taken: { state.owners[$0].map { $0.driver != id } ?? false }) {
        if let old { limits[old.i].stop(old.gap) }
        winners[j] = (i, gap, since, boxes)
      } else { limits[i].stop(gap) } }
    state.waiting = waiting
    var promised: Set<Int> = []
    for win in winners.values.sorted(by: { ($0.since, ids[$0.i]) < ($1.since, ids[$1.i]) }) { let i = win.i, car = cars[i]
      guard promised.isDisjoint(with: win.boxes.lazy.map(\.control)) else { limits[i].stop(win.gap); continue }
      promised.formUnion(win.boxes.lazy.map(\.control))
      guard win.gap <= max(0.1, (car.speed + 2.4 * dt) * dt) else { continue }
      for box in win.boxes { state.owners[box.control] = .init(driver: ids[i], slot: i, left: box.ahead) }
      limits[i].committed = true }
    for i in cars.indices { let car = cars[i]
      limits[i].forecast = car.pose(min(limits[i].gap, max(car.speed * 0.6, car.style.length))) }
    makeRoomForTurns(cars, &limits, nearby)
    for (i,a) in cars.enumerated() { let p = limits[i].forecast, origin = nearby.positions[i], h = limits[i].heading, lane = a.lane.id
      if nearby.contains(near: origin, radius: 8, where: { j in
        guard i != j else { return false }
        let b = cars[j], q = limits[j].forecast, k = limits[j].heading
        if !lane.turn, lane == b.lane.id, h == p.1, k == q.1 { return false }
        let other = nearby.positions[j], blocked = a.hits(p, b, (other,k))
        guard blocked || a.hits(p, b, q) else { return false }
        if onOriginZebra(i) {
          // Once on the stripes, don't stop for an overlap between distant
          // forecasts. Keep checking the actual next step against other hulls.
          let step = min(limits[i].gap, (a.speed + 2.4 * dt) * dt)
          return a.hits(a.pose(step), b, (other,k))
        }
        if onOriginZebra(j) {
          // A vehicle already in the exit path must be allowed to vacate it.
          // Yielding here would pin that blocker and the crossing car in place.
          return blocked || !b.hits(q, a, (origin,h))
        }
        if limits[i].committed != limits[j].committed { return limits[j].committed }
        if blocked != b.hits(q, a, (origin,h)) { return blocked }
        let d = origin.toward(other), my = d.dot(h), theirs = -d.dot(k)
        return my > theirs + 0.01 || (abs(my - theirs) <= 0.01 && ids[i] > ids[j])
      }) { limits[i].stop(0) } }
    for i in cars.indices where limits[i].gap.isFinite && limits[i].gap > 0 {
      let car = cars[i], target = car.pose(limits[i].gap)
      guard onZebra(car, at: target.0, heading: target.1) else { continue }
      let p = car.position, h = car.heading
      let crossing = p == nearby.positions[i] && h == limits[i].heading ? onOriginZebra(i) : onZebra(car, at: p, heading: h)
      guard !crossing else { continue }
      // A stop imposed by a queue or a road obstruction is subject to the same
      // keep-clear rule as a stop signal, even after a junction was reserved.
      var gap = limits[i].gap
      repeat {
        gap = max(0, gap - 0.2)
        let pose = car.pose(gap)
        if !onZebra(car, at: pose.0, heading: pose.1) { break }
      } while gap > 0
      limits[i].stop(gap) }
  }
  /// A turn can need the corner where someone stands who has no right of way. Whoever is there holds back, or backs up, and so do those close behind.
  /// Two that stand in each other's way do the same: the one that has waited long enough goes first, the later of two such cars makes room.
  private func makeRoomForTurns(_ cars: [Locomotion.Lane], _ limits: inout [Limit], _ nearby: WorldSpace) {
    let stride: CGFloat = 0.2, still: CGFloat = 0.08; var backing: [Int] = []
    for (i, car) in cars.enumerated() where limits[i].committed || limits[i].patient {
      let here = (nearby.positions[i], limits[i].heading); var d = stride
      while d < min(2 * car.style.length, car.roadGap) { let q = car.pose(d); d += stride
        guard car.lane.curvature != 0 || q.1.dot(here.1) < 0.999 else { continue }
        _ = nearby.contains(near: q.0, radius: 4) { j in let other = cars[j], h = limits[j].heading, p = nearby.positions[j]
          guard j != i, !limits[j].backing, !other.lane.reversing, q.1.dot(h) < 0.92, car.hits(q, other, (p.cityShift(h, Self.noseGap + Self.stopBarWidth), h)) else { return false }
          let first = limits[i].committed && !limits[j].committed
          guard first || car.speed < still && other.speed < still && limits[i].patient && (i < j || !limits[j].patient)
            && other.hits(other.pose(Self.noseGap), car, here) else { return false }
          limits[j].stop(0)
          if other.speed < still, car.hits(q, other, (p.cityShift(h, Self.noseGap), h)) { limits[j].backing = true; backing.append(j) }
          return false } } }
    while let j = backing.popLast() { let h = limits[j].heading, p = nearby.positions[j]
      _ = nearby.contains(near: p, radius: 4) { k in let h2 = limits[k].heading
        if k != j, !limits[k].backing, cars[k].speed < still, h.dot(h2) > 0.92, cars[j].hits((p.cityShift(h, -Self.noseGap), h), cars[k], (nearby.positions[k], h2)) {
          limits[k].stop(0); limits[k].backing = true; backing.append(k) }
        return false } }
  }
  /// The junctions a car takes in one go from a stop line, with the way to each: those too close together to stop between.
  /// Nil while one of them, or the room behind the last, is taken.
  private func passage(_ car: Locomotion.Lane, _ i: Int, _ gate: Gate, _ gap: CGFloat, _ cars: [Locomotion.Lane], _ nearby: WorldSpace, _ walkers: [Occupied],
                       _ date: Date, taken: (Int) -> Bool) -> [(control: Int, ahead: CGFloat)]? {
    let reach = Self.zebraReach + hypot(car.style.length, car.style.width) / 2 + 0.06, line = Self.zebraReach + Self.stopBarGap + Self.stopBarWidth / 2 + Self.noseGap
    let cap = max(car.roadGap, car.lane.length - car.s)
    var boxes = [(control: gate.control, ahead: gap)], d = gap + gate.setback + car.style.length / 2, exit = car.pose(d), last = 0
    while last < boxes.count { let clear = junctionBoxes[boxes[last].control].cityInset(-reach), maxD = d + clear.width + clear.height
      last += 1
      while true {
        for g in gates[Tile(exit.0)] ?? [] where !boxes.contains(where: { $0.control == g.control }) { let r = junctionBoxes[g.control].cityInset(-line)
          guard trafficBodiesOverlap(exit.0, exit.1, car.style.length, car.style.width, r.cityCenter, .init(dx: 1, dy: 0), r.width, r.height) else { continue }
          // Straight on, the next light counts too. After a turn it is always red, and belongs to this one.
          if g.approach.map({ !approaches[$0].stopSign }) == true, g.heading == gate.heading, exit.1.dot(g.heading) > 0.92,
             clock(g.control, g.heading.dx != 0, date) >= Self.greenEnd { return nil }
          boxes.append((g.control, d)) }
        guard clear.contains(exit.0), d < maxD, d < cap else { break }
        (d, exit) = (d + 0.4, car.pose(d + 0.4)) } }
    for (n, b) in boxes.enumerated() { let box = junctionBoxes[b.control], clear = box.cityInset(-reach)
      if n > 0, taken(b.control) { return nil }
      if nearby.contains(near: box.cityCenter, radius: max(clear.width, clear.height) + 3, where: { $0 != i && cars[$0].overlaps(box.cityInset(-0.1)) }) { return nil }
      if walkers.contains(where: { if case .approaching = $0.crossing { return false }
        return clear.contains($0.walker) && abs(exit.0.toward($0.walker).cross(exit.1)) < 1.2 }) { return nil } }
    // In a narrow street a turn can need the corner where someone waits at the line: they go first.
    var sweep = gap
    while sweep < d { let q = car.pose(sweep)
      if nearby.contains(near: q.0, radius: 4, where: { $0 != i && cars[$0].speed < 0.08 && car.hits(q, cars[$0], (nearby.positions[$0], cars[$0].heading)) }) { return nil }
      sweep += 0.4 }
    return nearby.contains(near: exit.0, radius: 8, where: { j in let b = cars[j], delta = exit.0.toward(nearby.positions[j])
      return j != i && abs(delta.cross(exit.1)) < (car.style.width + b.style.width) / 2 + 0.06 && abs(delta.dot(exit.1)) < trafficHeadway(b.style, car.style)
    }) ? nil : boxes } }
extension WorldSpace {
  struct Gap { var stop = CGFloat.infinity, yield = false, crash = false, overlap = false }
  func gap(_ car: Locomotion.Lane, at p: CGPoint, heading h: CGVector, walkersOnly: Bool = false) -> Gap {
    var result = Gap(stop: car.roadGap)
    if shapes.isEmpty { return result }
    let length = car.style.length, width = car.style.width, brakingDistance = car.brakingDistance
    _ = contains(near: p, radius: 15) { i in
      let shape = shapes[i]
      if walkersOnly && shape.kind != .golem && shape.kind != .kaiju { return false }
      if !shape.panic && (shape.kind == .civilian || shape.kind == .dog) { return false }
      let d = p.toward(positions[i]), along = d.dot(h), across = abs(d.cross(h))
      if let style = shape.style, let k = shape.heading {
        if abs(along) < 4 && across < 4 { result.overlap = result.overlap || trafficBodiesOverlap(p, h, length, width, positions[i], k, style.length, style.width) }
        if (0...8).contains(along), across < 3.4 {
          result.yield = true
          let parallel = abs(h.dot(k)), cross = abs(h.cross(k))
          let margin: CGFloat = cross < 0.001 && CityBridge.deck.contains(p) ? CityFleet.shoulderMargin : 0.12
          if across < (width + style.width * parallel + style.length * cross) / 2 + margin {
            result.stop = min(result.stop, max(0, along - (length + style.length * parallel + style.width * cross) / 2 - 0.3)) } }
      } else {
        let giant = shape.kind == .golem || shape.kind == .kaiju
        let radius = CGFloat(shape.radius) + (giant ? 2 : 0), side = max(0, across - width / 2)
        if shape.kind == .zombie && !shape.loose && car.speed > 1 && d.norm < 1.65 { result.crash = true }
        if giant && hypot(max(0, abs(along) - length / 2), side) < radius { result.overlap = true }
        if (0...(giant ? radius + length / 2 + brakingDistance + 2 : 8)).contains(along), side < radius {
          let stop = max(0, along - length / 2 - sqrt(radius * radius - side * side))
          if shape.loose && stop < brakingDistance { result.crash = true }
          result.stop = min(result.stop, stop) } }
      return false }; return result } }
private extension Dictionary where Key == String, Value == Locomotion.Body {
  var lanes: some Sequence<Locomotion.Lane> { values.lazy.compactMap(\.driver) }
  subscript(lane id: String) -> Locomotion.Lane? {
    get { self[id]?.driver }
    set { guard let car = newValue else { removeValue(forKey: id); return }
      guard let i = index(forKey: id) else { preconditionFailure("A lane update must reference a live vehicle") }
      values[i].ctl = .lane(car)
      values[i].refreshDriverPose()
    }
  }
}
private extension Locomotion.Body {
  var driver: Locomotion.Lane? { if case .lane(let d) = ctl { return d }; return nil }
  mutating func refreshDriverPose() {
    guard let car = driver else { return }
    func foot(_ p: CGPoint) -> SIMD3<Float> { .init(Float(p.x), Float(p.y), Float(CityBridge.shared.surfaceZ(at: p))) }
    let position = car.position, velocity = car.heading.cityScaled(car.speed)
    p = foot(position)
    prev = car.prior.flatMap { $0.position == position ? nil : foot($0.position) } ?? p
    v = .init(Float(velocity.dx), Float(velocity.dy), 0)
  }
}
struct CityVehicleSystem { struct Dropoff: Equatable, Sendable { let jobID, plotID: String, position, walkAccess: CGPoint, date: Date }
  struct CommuteOrder: Equatable { enum Leg: Equatable { case arrival, pickup, departure }
    let plot, node: String, color: RGB
    var leg: Leg, since: Date }
  private var memoryOrders: [String: CommuteOrder] = [:]
  mutating func reconcileCommutes(_ orders: [String: CommuteOrder]) { guard orders != memoryOrders else { return }
    for id in memoryOrders.keys where orders[id] == nil { remove(id) }
    for (id, order) in orders where memoryOrders[id]?.leg != order.leg {
      if trips[id] == nil, order.leg != .departure {
        trips[id] = Trip(id: id, jobID: id, color: order.color, seed: Car.commuteSeed(jobID: id, slot: 0),
          plot: order.plot, label: order.node, phase: order.leg == .pickup ? .parked : .arriving, since: order.since)
        changed = true
        tripOrder = nil }
      if order.leg == .departure { trips[id]?.depart(order.since) } }
    memoryOrders = orders }
  private typealias Car = CityVehicle
  private typealias Spot = CityParkingSpot
  private enum Phase { case waiting, arriving, parked, leaving }
  private struct Trip { let id: String, jobID: String?, color: RGB, seed: Int
    var plot, label: String, phase: Phase, since: Date, origin: CGPoint? = nil
    var parking = CityIntent<Spot>.Order()
    var spot: Spot? { parking.destination }
    var user: String? = nil, overflow = false, release = false, handoff = false, rejectedRoute: WorldSpace.Closures? = nil
    var parked: Bool { phase == .parked }
    var pickup: Bool { jobID == nil }
    func atBerth(_ admitted: @autoclosure () -> Bool) -> Bool { parked || phase == .leaving && !admitted() }
    var parkingStyle: CityScale.Vehicle { pickup ? .serviceTruck : Car.roadStyle(forHash: seed) }
    var reason: String { pickup
      ? "\(parked ? "Loading at the reserved berth" : phase == .leaving ? "Returning to depot" : "Dispatch pickup") · \(label)"
      : "\(parked ? "Parked at" : phase == .leaving ? "Leaving" : "Arriving at") \(label)" }
    mutating func reserve(_ berth: Spot?, overflow: Bool = false) {
      parking.assign(berth); (self.overflow, rejectedRoute) = (overflow, nil)
      if overflow && !id.hasPrefix("memory:") { phase = .parked } }
    mutating func depart(_ date: Date) { if parked { (phase, since, rejectedRoute) = (.leaving, date, nil) }
      (release, handoff) = (true, false) } }
  private struct Berth { let id: String, entry: QueueLedger.Entry, color: RGB, seed: Int, label: String, heading: CGVector, own: Bool
    var jobID: String { entry.job.id }
    var position: CGPoint?
    let staging: CityIntent<CGPoint>.Order
    var target: CGPoint? { staging.destination }
    func footprint(at p: CGPoint) -> CGRect { CityVoxelVehicles.footprint(center: p, heading: heading, style: Car.roadStyle(forHash: seed),
      trailing: CGFloat(entry.trailers) * Car.trailerPitch) }
    func vehicle(at p: CGPoint, brake: Bool, date: Date, yielding: Bool = false) -> Car {
      let wait = entry.wait(at: date)
      let staging = Car.Staging(plotID: entry.primaryPlotID, position: entry.position, wait: wait, imminent: wait == .boarding, own: own, trailers: entry.trailers)
      return .init(id: id, x: p.x, y: p.y, alongX: abs(heading.dx) > abs(heading.dy), kind: .queued(color), voxelDirection: heading,
        reasonText: label, pendingJobID: jobID, braking: wait != .locked && (brake || entry.position > 0), commuteStyleSeed: seed,
        yieldingToResponse: yielding, staging: staging) } }
  private var trips: [String: Trip] = [:], drivers: [String: Locomotion.Body] = [:], jobs: [String: String] = [:], curb: [String: Set<String>] = [:]
  private var driverOrder, tripOrder: [String]?
  private var stepLanes: [Locomotion.Lane?] = [], stepSlots: [Int] = []
  private var nearby = WorldSpace(pitch: 12), ambientCount = 0
  private var crossings = CityTrafficControl.CrossingIndex()
  private var fleetCrossings = Set<Int>()
  private var ambientObservation: UUID?, ambientTarget = 0
  private var queue: [Berth] = [], queueJobs: [QueueLedger.Entry] = [], queueOwner = ClusterIdentity(), anchors: [CGPoint] = [], queueChange: (Date, Bool)?, changed = true
  private var recentDropoffs: [Dropoff] = [], ferryClock: (date: Date, phase: Double, travel: Double, halted: Bool)?
  private var clock = WorldClock(), layout: UUID?, signature: Int?, lastClosures = WorldSpace.Closures.empty, road = CityTrafficControl.RoadState()
  private var trafficEpoch = 0.0, commuteSpots: [String: [Spot]] = [:], fleetSpots: [String: Spot] = [:], fleetFree = Set<String>()
  private var pendingCrash: Crash?
  mutating func takeCrash() -> Crash? { defer { pendingCrash = nil }; return pendingCrash }
  private(set) var lastTrafficSteps = 0
  static let laneSubsteps = 4
  private static let laneEntry = CityRoadNetwork.commuteLaneEntry, queueHeading = CGVector(dx: 0, dy: 1), queueShoulderX = CityBridge.centerX - CityRoadNetwork.bridgeQueueOffset
  fileprivate static let queueTailPitch = trafficHeadway(.serviceTruck, .serviceTruck) + 0.10
  private static func uniqueID(_ base: String, _ preferred: String?, _ available: (String) -> Bool) -> String { var id = preferred ?? base, suffix = 1
    while !available(id) { (id, suffix) = ("\(base)#\(suffix)", suffix + 1) }
    return id }
  private var driverSerial: UInt32 = 0
  private mutating func setDriver(_ id: String, _ driver: Locomotion.Lane?) {
    if drivers[id] == nil {
      guard let driver else { return }
      var body = Locomotion.Body(id: CityIdentity.vehicle.issue(&driverSerial),
                                 kind: driver.style == .serviceTruck ? .truck : .car, plot: 0, p: .zero, hp: 1)
      body.owner = .car(id); body.ctl = .lane(driver); body.refreshDriverPose()
      body.floor = body.p.z; drivers[id] = body
      driverOrder = nil
    } else {
      if driver == nil { driverOrder = nil }
      drivers[lane: id] = driver
    }
  }
  private mutating func remove(_ id: String) { guard let trip = trips.removeValue(forKey: id) else { return }
    if let job = trip.jobID { curb[trip.plot]?.remove(id)
      if jobs[job] == id { jobs[job] = nil } }
    setDriver(id, nil)
    changed = true
    tripOrder = nil }
  mutating func removePlot(_ id: String) { for car in curb[id] ?? [] { remove(car) } }
  static func occupiesCurb(_ job: ClusterJob) -> Bool { job.holdsAllocation }
  mutating func reconcile(plot: CityPlot, previous: Set<String>, current: Set<String>, queuedOrigins: [String: CityVehicle], endedJobs: Set<String>, date: Date, animate: Bool) {
    let p = plot.id, node = plot.node.name, present = plot.facts.occupied ? current.subtracting(endedJobs) : []
    if plot.mode == .unknown { return removePlot(p) }
    for key in curb[p] ?? [] { guard let trip = trips[key], let job = trip.jobID, !present.contains(job) else { continue }
      if animate && !trip.overflow { trips[key]?.depart(date) } else { remove(key) } }
    for j in plot.facts.jobs.sorted(by: { $0.id < $1.id }) where present.contains(j.id) { let id = j.id, label = "\(node) · \(id) · \(j.user)", origin = queuedOrigins[id]
      var t: Trip
      if let prior = jobs[id].flatMap({ trips[$0] }), origin == nil { t = prior } else { if let old = jobs[id] { remove(old) }
        let slot = max(0, plot.gpuIndex - 1) + (curb[p]?.count ?? 0) + (trips["fleet-\(node)"]?.plot == p ? 1 : 0)
        let seed = origin?.roadStyleHash ?? Car.commuteSeed(jobID: id, slot: slot), key = Self.uniqueID("\(p)|\(id)", origin?.id) { trips[$0] == nil }
        t = Trip(id: key, jobID: id, color: carColorRGB(for: id), seed: seed, plot: p, label: label, phase: .parked, since: date, user: j.user) }
      if t.plot != p { curb[t.plot]?.remove(t.id) }
      curb[p, default: []].insert(t.id)
      if !animate { (t.phase, t.handoff) = (.parked, t.handoff || origin != nil) } else if origin != nil || (t.plot == p && !previous.contains(id)) || t.phase == .leaving {
        setDriver(t.id, nil)
        (t.phase, t.since, t.handoff, t.rejectedRoute) = (.arriving, date, true, nil)
        t.origin = origin?.worldPosition == Self.laneEntry ? nil : origin?.worldPosition }
      (t.plot, t.label, t.release) = (p, label, false)
      (trips[t.id], jobs[id]) = (t, t.id) }
    changed = true
    tripOrder = nil }
  mutating func settle(pickup: Bool) { for t in trips.values where t.pickup == pickup {
      if t.release { remove(t.id) } else {
        if !t.parked { trips[t.id]?.phase = .parked }
        setDriver(t.id, nil) } } }
  mutating func setQueue(_ jobs: [QueueLedger.Entry], own: ClusterIdentity = .init(), at date: Date, reduceMotion: Bool) {
    guard jobs != queueJobs || queueOwner != own else { return }
    (queueJobs, queueOwner, queueChange) = (jobs, own, (date, reduceMotion)) }
  mutating func promoteQueuedCars(for events: [ClusterWorldEvent], scape: CityScape, at date: Date, reduceMotion: Bool) -> [String: [String: CityVehicle]] {
    var result: [String: [String: Car]] = [:]
    for case let .jobStarted(job, plots, true, _) in events { guard let i = queue.firstIndex(where: { $0.jobID == job.id }) else { continue }
      let berth = queue.remove(at: i)
      queueChange = (date, reduceMotion)
      setDriver(berth.id, nil)
      queueJobs.removeAll { $0.job.id == job.id }
      guard let p = scape.allocations.primaryPlotID(for: job.id), plots.contains(p) else { continue }
      result[p, default: [:]][job.id] = berth.vehicle(at: berth.position ?? Self.laneEntry, brake: false, date: date) }
    return result }
  private mutating func placeQueue(_ positions: [CGPoint], scape: CityScape, graph: CityPathGraph, reserved: [CGRect], reset: Bool, date: Date) { let same = !reset && positions == anchors
    guard !same || queueChange != nil else { return }
    let (start, still) = queueChange ?? (date, true), clearing = trips.values.compactMap { t in t.origin.map { drivers[lane: t.id]?.position ?? $0 } }
    var tickets = Dictionary(uniqueKeysWithValues: queueJobs.enumerated().lazy.map { ($1.job.id, $0) }), oldBerths: [Int: Berth] = [:]
    func blocked(_ p: CGPoint) -> Bool { clearing.contains { $0.cityDistance(p) < Self.queueTailPitch - 0.01 } }
    var next: [Berth] = [], taken = Set(trips.keys), index = 0
    next.reserveCapacity(queueJobs.count)
    for b in queue { if let i = tickets.removeValue(forKey: b.jobID) { oldBerths[i] = b } }
    var fronts: [String: [QueueFront]] = [:], offsets: [String: CGFloat] = [:]
    var used = trips.values.compactMap { $0.spot?.footprint } + reserved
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
              break }
            distance += 0.75 }
          if target != nil { break } } }
      if let old, same, old.id == id, old.target == target, old.entry == entry, old.own == own { next.append(old); continue }
      var from = same && !still && old?.entry.primaryPlotID == entry.primaryPlotID ? old?.position : nil
      if from == nil, let target, still || !same || (!blocked(target) && !queue.contains { $0.position == target }) {
        from = !still && !entry.isHighway && j.submittedAt != nil && entry.wait(at: date) == .arriving ? target.cityShift(heading, -0.28) : target
      }
      if let from, let target, from != target, abs(from.toward(target).cross(heading)) < 0.1 {
        var car = Locomotion.Lane(path: .init(.init([from.cityPair, target.cityPair])), style: style, cruise: 3.8, start: start, admitted: true, staging: true)
        car.apply(graph)
        setDriver(id, car)
      } else { setDriver(id, nil); if from != nil { from = target } }
      next.append(.init(id: id, entry: entry, color: carColorRGB(for: j.id), seed: seed, label: label, heading: heading, own: own,
        position: target == nil ? nil : from, staging: .init(target))) }
    for old in queue where !taken.contains(old.id) { setDriver(old.id, nil) }
    (queue, queueChange, anchors) = (next, nil, positions) }
  private struct QueueFront { let head: CGPoint, axis: CGVector, length: CGFloat }
  private static func fronts(host: String, scape: CityScape) -> [QueueFront] {
    guard let block = scape.blocks.first(where: { $0.node.name == host }) else { return [] }
    let b = block.footprint, truck = CityScale.Vehicle.serviceTruck
    return scape.roadNetwork.segments.compactMap { r -> (Int, CGFloat, QueueFront)? in
      guard r.layer == .city, r.isGrid, r.hasSidewalks, r.gap(to: b) >= r.half - 0.01 else { return nil }
      let gap = r.gap(to: b), side: CGFloat = r.cross(b.cityCenter) > r.cross(r.a) ? 1 : -1
      guard gap <= r.verge + 4, let curb = r.parkingOffset else { return nil }
      let lo = max(r.range.lowerBound + r.verge + 0.7, r.station(b.origin) + 0.3)
      let hi = min(r.range.upperBound - r.verge - 0.7, r.station(b.cityEnd) - 0.3)
      guard hi - lo >= truck.length else { return nil }
      let sign = r.isHorizontal ? side : -side, axis = CGVector(dx: r.isHorizontal ? sign : 0, dy: r.isHorizontal ? 0 : sign)
      // Prefer the two camera-facing shoulders; towers hide a queue staged behind them.
      let rank = (side < 0 ? 0 : 2) + (r.isHorizontal ? 0 : 1)
      return (rank, gap, QueueFront(head: r.point(along: sign > 0 ? hi : lo, offset: side * curb),
        axis: axis, length: hi - lo))
    }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2) }
  private mutating func assignSpots(_ graph: CityPathGraph, reserved: [CGRect], reset: Bool) { guard changed || reset else { return }
    changed = false
    let ids = trips.values.compactMap { $0.pickup ? nil : $0.id }.sorted(), pools = commuteSpots
    var taken = Set<CityFootKey>(), overflow: [String] = []
    let staging = queue.compactMap { b in b.target.map(b.footprint) }
    func claim(_ s: Spot) -> Bool { let box = s.footprint
      return graph.permits(s.route) && !staging.contains(where: box.intersects)
        && !reserved.contains(where: box.intersects) && taken.insert(CityFootKey(s.center)).inserted }
    for id in ids { if reset || trips[id]?.overflow == true { trips[id]?.reserve(nil) }
      else if let spot = trips[id]?.spot { taken.insert(CityFootKey(spot.center)) } }
    for id in ids { guard let t = trips[id], t.spot == nil, !t.overflow else { continue }
      if let spot = pools[t.plot]?.first(where: claim) { trips[id]?.reserve(spot) } else { overflow.append(id) } }
    guard !overflow.isEmpty else { return }
    var pool = pools.keys.sorted().lazy.flatMap { pools[$0] ?? [] }.filter(claim).makeIterator()
    for id in overflow { let spot = pool.next()
      trips[id]?.reserve(spot, overflow: spot == nil) } }
  private mutating func fleet(_ scape: CityScape, freeing: Set<String>, reset: Bool, date: Date, still: Bool) {
    if reset || freeing != fleetFree {
      fleetFree = freeing
      var desired: [String: Trip] = [:]
      if !freeing.isEmpty { for p in scape.plots where freeing.contains(p.id) { let node = p.node.name, id = "fleet-\(node)"
        guard let spot = fleetSpots[node], desired[id].map({ $0.plot < p.id }) ?? true else { continue }
        var t = trips[id] ?? Trip(id: id, jobID: nil, color: .init(r: 0, g: 0, b: 0), seed: 9, plot: p.id, label: node, phase: .waiting, since: date)
        t.reserve(spot); (t.plot, t.release) = (p.id, false)
        desired[id] = t } }
      for t in trips.values where t.pickup && desired[t.id] == nil {
        if reset || still || t.phase == .waiting { remove(t.id) } else { trips[t.id]?.depart(date) } }
      trips.merge(desired) { $1 }
      tripOrder = nil }
    if still { settle(pickup: true) } }
  // Drivers take their body serial here, so dispatch in a fixed order.
  private mutating func prepare(_ graph: CityPathGraph) { for t in trips.values.sorted(by: { $0.id < $1.id }) where !t.parked && t.rejectedRoute != graph.closures && drivers[lane: t.id] == nil {
      guard let spot = t.spot else { continue }
      let leaving = t.phase == .leaving
      let backfill = !leaving && t.origin.map { start in
        abs(start.x - Self.queueShoulderX) < 0.01 && queue.contains { b in
          b.position.map { abs($0.x - start.x) < 0.01 && $0.y > start.y } == true }
      } == true
      guard let path = graph.parkingPath(spot, departing: leaving, from: t.origin, backfill: backfill) else {
        trips[t.id]?.rejectedRoute = graph.closures; continue }
      setDriver(t.id, .init(path: path, style: Car.roadStyle(forHash: t.seed), cruise: t.pickup ? 4.8 : 6, start: t.since))
      if !leaving { trips[t.id]?.phase = .arriving } } }
  private static func dispatchCorridors(_ world: WorldSnapshot, wrecked: Set<String>) -> [CGRect] {
    var result: [CGRect] = []
    for crew in world.crews where crew.air == nil && (crew.phase == .rolling || crew.phase == .returning) {
      guard !wrecked.contains(crew.id) else { continue }
      let step = crew.phase == .rolling ? 1 : -1, style = crew.role.style
      var i = crew.edge, lane = crew.lane, start = crew.position(world.alpha), reach: CGFloat = crew.role.isWalker ? 12 : 54
      while reach > 0 {
        let body = crew.role.isWalker ? start.citySquare(CGFloat(crew.body.kind.trait.radius) + 1) :
          CityVoxelVehicles.footprint(center: start, heading: CityVehicleHeading(direction: start == lane.start ? lane.heading : lane.tangent(crew.s)).direction, style: style)
        let ahead = start.cityDistance(lane.end), end = ahead > 0 ? start.cityShift(start.cityUnit(to: lane.end), min(reach, ahead)) : start
        result.append(body.union(body.offsetBy(dx: end.x - start.x, dy: end.y - start.y)).cityInset(-0.12))
        reach -= start.cityDistance(end)
        i += step
        guard crew.route.indices.contains(i), reach > 0 else { break }
        let next = crew.route[i]
        lane = step > 0 ? next : next.reversed
        start = lane.start } }
    return result }
  private static func inCorridor(_ pose: (CGPoint, CGVector), style: CityScale.Vehicle, _ corridors: [CGRect]) -> Bool {
    guard !corridors.isEmpty else { return false }
    let body = CityVoxelVehicles.footprint(center: pose.0, heading: CityVehicleHeading(direction: pose.1).direction, style: style)
    return corridors.contains(where: body.intersects) }
  /// Commuter cars on the roads: one per 12 residents of the RAM-sized census.
  /// A host without memory telemetry is not an empty district; each running allocation there brings a household.
  private static func commuterDemand(_ scape: CityScape) -> Double {
    var unmeteredJobs = Set<String>()
    // A plot only carries jobs bound to its site. The block retains the full
    // host load, including jobs whose GPU binding could not be resolved.
    for block in scape.blocks where !block.node.cityOutage && (block.facts.memory?.total ?? 0) <= 0 {
      for job in block.facts.jobs where occupiesCurb(job) { unmeteredJobs.insert(job.id) }
    }
    let commuterRAM = scape.plots.reduce(0.0) { total, plot in
      let share = plot.capacity.ramMB
      return total + share * plot.facts.occupiedRAM
    }
    return (SiteCapacity.population(commuterRAM) + Double(unmeteredJobs.count * Locomotion.householdSize)) / 12 }
  private mutating func prepareAmbient(_ scape: CityScape, _ date: Date, _ still: Bool, _ graph: CityPathGraph, phase: Double,
    wrecked: Set<String>, crews: [Car], corridors: [CGRect], fleetHulls: WorldSpace,
    traction: (CGPoint, CGFloat) -> (speed: CGFloat, grip: CGFloat)) {
    let traffic = scape.ambientTraffic
    if ambientObservation != scape.observationID {
      ambientObservation = scape.observationID
      let capacity = Double(traffic.count)
      // A seed is one admissible slot. Saturate smoothly as the roads fill rather than clipping demand.
      ambientTarget = capacity == 0 ? 0 : Int((-capacity * expm1(-Self.commuterDemand(scape) / capacity)).rounded())
    }
    let count = ambientTarget
    if count < ambientCount { for i in count..<ambientCount { setDriver(traffic.id(i), nil) } }
    ambientCount = count
    if !wrecked.isEmpty {
      for i in 0..<count where wrecked.contains(traffic.id(i)) { setDriver(traffic.id(i), nil) }
    }
    var hulls: [Locomotion.Lane] = [], crewBounds: [CGRect] = [], indexed = false
    for i in 0..<count { let id = traffic.id(i)
      guard drivers[id] == nil, !wrecked.contains(id) else { continue }
      if !indexed {
        indexed = true
        nearby.reset()
        hulls.reserveCapacity(drivers.count)
        for lane in drivers.lanes { hulls.append(lane); nearby.append(lane.position) }
        crewBounds = crews.map(\.groundFootprint)
      }
      var car = traffic.agent(i, at: date, beat: phase, still: still)
      if i.isMultiple(of: 2) { scape.trafficControl.seedApproach(&car, ordinal: i / 2) }
      let reach = max(4, trafficHeadway(.serviceTruck, car.style) + 0.4)
      for _ in 0..<32 { let p = car.position
        if !graph.closures.blocks(p, p), scape.trafficControl.canPause(car),
          !fleetHulls.gap(car, at: p, heading: car.heading).overlap,
          !nearby.contains(near: p, radius: reach, where: { j in
            let other = hulls[j], q = nearby.positions[j], delta = p.toward(q)
            let gap = trafficHeadway(other.style, car.style) + 0.4
            return delta.dot(delta) < gap * gap || car.conflicts(with: other, entering: false, at: p, otherAt: q)
          }),
          !crewBounds.contains(where: car.overlaps), !Self.inCorridor((p, car.heading), style: car.style, corridors),
          corridors.isEmpty || !Self.inCorridor(car.pose(2), style: car.style, corridors) {
          car.apply(graph)
          let point = car.position, surface = traction(point, car.desiredSpeed)
          car.speed = min(surface.speed * surface.grip.squareRoot(), safeSpeed(car.roadGap))
          car.admitted = true
          setDriver(id, car)
          hulls.append(car); nearby.append(point)
          break
        }
        car.advance(2.65)
      }
    }
  }
  mutating func park(_ id: String, at p: CGPoint) {
    setDriver(id, .init(path: .init(edges: [CityPathGraph.Edge(p, .init(x: p.x + 4, y: p.y), reversing: false)]), style: .sedan, cruise: 0, start: .distantPast, admitted: true)) }
  mutating func takeCrushed(_ feet: [CGPoint], field: WorldField) -> [Crash] { guard !feet.isEmpty else { return [] }
    var crashes: [Crash] = []
    func contact(_ id: String, _ p: CGPoint, _ axis: CGVector, _ style: CityScale.Vehicle) -> Bool {
      guard feet.contains(where: { foot in
        let delta = p.toward(foot)
        return hypot(max(0, abs(delta.dot(axis)) - style.length / 2),
                     max(0, abs(delta.cross(axis)) - style.width / 2)) <= CGFloat(CityScale.footRadius)
      }), let cell = field.index(p) else { return false }
      crashes.append(.init(cell: cell, id: id, crushed: true, point: p))
      return true
    }
    for id in driverOrder ?? drivers.keys.sorted() {
      guard let b = drivers[id], Locomotion.Kind.kaiju.trait.crushes(b.kind.trait), let d = b.driver, d.admitted,
            contact(id, d.position, d.heading, d.style) else { continue }
      if trips[id] != nil { remove(id) } else { setDriver(id, nil) }
    }
    // A parked body has relinquished its lane. Use the same hull as the
    // pedestrian collision field, including departures awaiting admission.
    for id in tripOrder ?? trips.keys.sorted() {
      guard let trip = trips[id], trip.atBerth(drivers[lane: id]?.admitted == true), let spot = trip.spot,
            contact(id, spot.center, spot.heading, trip.parkingStyle) else { continue }
      remove(id)
    }
    return crashes }
  private mutating func stepTraffic(_ date: Date, _ control: CityTrafficControl, _ obstacles: WorldSpace,
    _ corridors: [CGRect], _ notice: WorldSpace.Hazards.Notice?, _ steps: Int, traction: (CGPoint, CGFloat) -> (speed: CGFloat, grip: CGFloat)) {
    if driverOrder == nil { driverOrder = drivers.keys.sorted { (trips[$0]?.pickup == true ? 0 : 1, $0) < (trips[$1]?.pickup == true ? 0 : 1, $1) } }
    let ids = driverOrder!
    guard !ids.isEmpty, steps > 0 || ids.contains(where: { drivers[lane: $0].map { !$0.finished && !$0.admitted && $0.start <= date } == true }) else { return }
    let dt = steps == 0 ? 0 : WorldClock.dt / Double(Self.laneSubsteps)
    // Between lane substeps the only driver state consumed is the lane
    // itself. Keep it in driver order until publishing each final body pose.
    stepLanes.reserveCapacity(ids.count)
    stepSlots.reserveCapacity(ids.count)
    for id in ids { stepLanes.append(drivers[lane: id]) }
    defer { stepLanes.removeAll(keepingCapacity: true) }
    var cars: [Locomotion.Lane] = [], names: [String] = [], entering: [Int] = []
    var limits: [CityTrafficControl.Limit] = []
    var merging: [(berthY: CGFloat, movingY: CGFloat)] = []
    cars.reserveCapacity(ids.count); names.reserveCapacity(ids.count)
    for tick in 0..<max(1, steps) { let now = date - dt * Double(steps - tick - 1)
      cars.removeAll(keepingCapacity: true); names.removeAll(keepingCapacity: true)
      merging.removeAll(keepingCapacity: true); entering.removeAll(keepingCapacity: true)
      nearby.reset()
      stepSlots.removeAll(keepingCapacity: true)
      func add(_ slot: Int, _ car: Locomotion.Lane, _ p: CGPoint) {
        var c = car; if tick == 0 && steps > 0 { c.snapshot(at: p) }
        if let end = c.path.entryManeuverEnd, c.distance < end, let first = c.path.edges.first {
          merging.append((first.start.y, p.y)) }
        nearby.append(p)
        cars.append(c)
        stepSlots.append(slot)
        names.append(ids[slot]) }
      for slot in ids.indices { guard let c = stepLanes[slot], !c.finished, c.start <= now else { continue }
        if c.admitted { add(slot, c, c.position) } else { entering.append(slot) } }
      for slot in entering { var c = stepLanes[slot]!
        let p = c.position, h = c.heading
        guard !nearby.contains(near: p, radius: 3, where: { c.conflicts(with: cars[$0], entering: true, at: p, otherAt: nearby.positions[$0]) }),
          !obstacles.gap(c, at: p, heading: h).overlap, !Self.inCorridor((p, h), style: c.style, corridors) else { continue }
        c.admitted = true
        stepLanes[slot] = c
        drivers[lane: ids[slot]] = c
        add(slot, c, p) }
      guard !cars.isEmpty else { continue }
      if dt == 0 { continue }
      let crashID = pendingCrash?.id
      control.fillLimits(names, &cars, into: &limits, state: &road, nearby: nearby, crossings: crossings, at: now, dt: dt, obstacles: obstacles) { [positions = nearby.positions] i, c, limit in
        let p = positions[i], h = limit.heading, gap = obstacles.gap(c, at: p, heading: h), reach = max(2, c.speed * 0.7)
        limit.originOverlap = gap.overlap
        if c.staging, abs(p.x - Self.queueShoulderX) < 0.01, let end = c.path.edges.last?.end.y {
          for merge in merging where p.y < merge.berthY && merge.berthY <= end {
            // Follow the moving chassis at a full berth's clearance, not its vacated anchor.
            limit.stop(merge.movingY - p.y - Self.queueTailPitch) } }
        if gap.stop.isFinite { limit.stop(gap.stop) }
        let yieldApproach = corridors.contains { $0.cityDistance(to: p) <= reach + CityScale.Vehicle.maximumTurningRadius }
          && !Self.inCorridor((p, h), style: c.style, corridors)
          && Self.inCorridor(c.pose(reach), style: c.style, corridors) && control.canPause(c)
        c.yielding = gap.yield || yieldApproach
        if yieldApproach || crashID == names[i] || (notice?.contains(p) == true && control.canPause(c)) { limit.stop(0) }
      }
      for i in cars.indices { var c = cars[i]
        guard c.start < now else { continue }
        let p = nearby.positions[i], surface = traction(p, limits[i].speed)
        limits[i].speed = surface.speed
        if limits[i].backing { c.backUp(CityTrafficControl.backingSpeed * CGFloat(dt)) } else { c.advance(toward: limits[i], dt: dt, grip: surface.grip) }
        if c.edge != cars[i].edge || c.s != cars[i].s || c.yaw != cars[i].yaw { let q = c.position
          func blocked(_ candidate: Locomotion.Lane) -> Bool {
            nearby.contains(near: q, radius: 4) { j in
              i != j && candidate.conflicts(with: cars[j], entering: false, at: q, otherAt: nearby.positions[j])
            } || (!limits[i].originOverlap && obstacles.gap(candidate, at: q, heading: candidate.heading).overlap)
          }
          // A car that cannot face the leg it is about to drive has not moved (Lane.advance turns it in place), so whatever is in the way stops it until there is room.
          let conflict = blocked(c)
          if conflict { c = cars[i]
            (c.speed, c.brake) = (0, 0.25)
          } else { nearby.positions[i] = q } }
        cars[i] = c
        if tick + 1 < steps { stepLanes[stepSlots[i]] = c }
        if tick + 1 == steps || c.finished { drivers[lane: names[i]] = c }
      }
    }
  }
  func occupiedCrosswalks(using control: CityTrafficControl) -> Set<Int> {
    var occupied = fleetCrossings
    for driver in drivers.lanes where driver.admitted && !driver.finished {
      control.occupyCrosswalks(for: driver, in: &occupied)
    }
    return occupied
  }
  func indexHulls(into motion: inout Locomotion) {
    motion.publishVehicles(drivers)
    motion.parked.removeAll(keepingCapacity: true)
    for trip in trips.values where trip.atBerth(drivers[lane: trip.id]?.admitted == true) {
      guard let spot = trip.spot else { continue }
      motion.parked.append(.init(center: spot.center, heading: spot.heading, style: trip.parkingStyle))
    }
  }
  mutating func frame(scape: CityScape, graph: CityPathGraph, placement: CityPlacementPlan, date: Date, reduceMotion: Bool, riverTempo: Double,
            ferry: CityVehicle? = nil, telemetry: CityTelemetryDirectives = .empty, layoutID: UUID? = nil,
            directives: CityWorldDirectives? = nil, authority: WorldClock? = nil, waitingCrosswalks: Set<Int> = []) -> CityVehicleFrame {
    let streets = scape.ambientTraffic, reset = (layout, signature) != (layoutID, streets.signature)
    let world = directives?.world
    let wrecked = world.map { Set($0.wrecks.values.lazy.map(\.id)) } ?? []
    let crews: [Car] = world.map { world in world.crews.compactMap { crew in
      guard crew.role.isVehicle, crew.air == nil, !wrecked.contains(crew.id) else { return nil }
      let p = crew.position(world.alpha)
      // The heading follows the station it is drawn at, so it matches the way it moved this frame even across a corner.
      let h = crew.lane.tangent(crew.prevS + (crew.s - crew.prevS) * world.alpha)
      let parked = crew.phase == .idle || crew.phase == .onScene || crew.phase == .working
      let status = crew.phase == .idle ? "In compound" : crew.phase == .returning ? "Returning to compound" : parked ? "On scene" : "Responding"
      return Car(id: crew.id, x: p.x, y: p.y, alongX: abs(h.dx) >= abs(h.dy),
        kind: .ambient(direction: h, forward: true, brightness: 1), parked: parked,
        reasonText: "\(crew.role.label) · \(status)", braking: parked, response: crew.role, incidentPlot: crew.plot)
    } } ?? []
    let corridors = world.map { Self.dispatchCorridors($0, wrecked: wrecked) } ?? []
    if reset { (layout, signature, anchors, clock, road) = (layoutID, streets.signature, [], .init(), .init())
      drivers.removeAll(keepingCapacity: true)
      (driverOrder, ambientCount) = (nil, 0)
      // Seed the road phase against the same epoch as the signal clock, then let the world beat advance it.
      trafficEpoch = Motion.seconds(date) - (world?.beat ?? 0)
      pendingCrash = nil
      (commuteSpots, fleetSpots) = (placement.commuteSpots, placement.fleetSpots) }
    if graph.closures != lastClosures {
      for id in driverOrder ?? Array(drivers.keys) where drivers[lane: id]?.finished == false { drivers[lane: id]?.apply(graph) }
      if !changed { changed = trips.values.contains { $0.overflow } }
      lastClosures = graph.closures }
    let needsParking = reset || changed || queueChange != nil || placement.queueAnchors != anchors
    let hasVisitors = directives?.sites.values.contains { ($0.economy.visitors ?? 0) > 0 } == true
    var reserved: [CGRect] = []
    if needsParking || hasVisitors {
      reserved = crews.map(\.groundFootprint)
      if let world {
        for foot in world.motion.planted { reserved.append(foot.citySquare(CGFloat(CityScale.footRadius))) }
        if !world.field.depot.isNull { reserved.append(world.field.depot) }
        if let routes = world.field.routes {
          reserved.append(contentsOf: routes.pads.lazy.map { $0.citySquare(CityPathGraph.Depot.padWidth / 2) })
          reserved.append(contentsOf: routes.shuttlePads.lazy.map { $0.citySquare(CityPathGraph.Depot.shuttlePadWidth / 2) })
        }
      }
    }
    if needsParking {
      placeQueue(placement.queueAnchors, scape: scape, graph: graph, reserved: reserved, reset: reset, date: date)
      assignSpots(graph, reserved: reserved, reset: reset) }
    let freeing = directives.map { $0.closing.subtracting($0.ruinTiers.keys) }
      ?? Set(telemetry.plots.lazy.filter { $0.value.freeingSoonSeconds != nil }.map(\.key))
    let air = Float(world?.sky.atmosphere.tempC ?? 22), field = world?.field
    func traction(_ p: CGPoint, _ desired: CGFloat) -> (speed: CGFloat, grip: CGFloat) {
      guard let field, let cell = field.index(p) else { return (desired, 1) }
      let speed = field.rubble[cell] > 0 ? min(1.4, desired) : desired
      return (speed * field.drivingSpeed(p), CGFloat(field.grip(cell, air: air)))
    }
    var obstacles = WorldSpace(pitch: 12)
    world?.fleet?.addObstacles(to: &obstacles)
    fleetCrossings.removeAll(keepingCapacity: true)
    for i in obstacles.positions.indices {
      let shape = obstacles.shapes[i]
      _ = scape.trafficControl.visitCrosswalks(at: obstacles.positions[i], heading: shape.heading!, style: shape.style!) { stripe in
        fleetCrossings.insert(stripe)
        return false
      }
    }
    prepareAmbient(scape, date, reduceMotion, graph, phase: world.map { trafficEpoch + $0.beat } ?? Motion.seconds(date),
      wrecked: wrecked, crews: crews, corridors: corridors, fleetHulls: obstacles, traction: traction)
    fleet(scape, freeing: freeing, reset: reset, date: date, still: reduceMotion)
    prepare(graph)
    let control = scape.trafficControl
    var citizenStart = 0, citizenEnd = 0
    if let world { let field = world.field
      for (i, c) in crews.enumerated() { obstacles.insert(c.worldPosition, .init(id: CityIdentity.convoy.id(UInt32(i)), kind: .truck, radius: Float(c.roadStyle.turningRadius), heading: c.voxelHeading.direction, style: c.roadStyle)) }
      citizenStart = obstacles.positions.count
      for b in world.motion.citizens where b.surface == .ground && !b.winching {
        if b.panic > 0 || (b.kind != .civilian && b.kind != .dog) { obstacles.insert(b) } }
      // Drivers brake for people of the crowd as for anybody who runs into the road.
      for (i, p) in world.motion.people.enumerated() { obstacles.insert(p, .init(id: CityIdentity.pedestrian.id(UInt32(i)), kind: .civilian, radius: 0.35, panic: true)) }
      citizenEnd = obstacles.positions.count
      for c in world.crews where c.role.isWalker { obstacles.insertCrew(c) }
      for (i, tip) in world.tentacles.enumerated() {
        obstacles.insert(tip.point, .init(id: CityIdentity.tip.id(UInt32(i)), kind: .kaiju, radius: 1.4, z: Float(tip.z)))
      }
      for (i, foot) in world.motion.feet.enumerated() { obstacles.insert(foot, .init(id: CityIdentity.foot.id(UInt32(i)), kind: .kaiju, radius: CityScale.footRadius)) }
      for b in world.motion.bodies where b.surface == .ground || ((b.surface == .dead || b.surface == .air) && abs(b.p.z) < 1) {
        let p = CGPoint(city: b.p)
        guard let i = field.index(p), field.flags[i] & (WorldField.road | WorldField.building | WorldField.barrier) == WorldField.road else { continue }
        obstacles.insert(p, .init(id: b.id, kind: b.kind, radius: b.kind.trait.radius + CityScale.trafficBuffer, loose: world.motion.loose(b, field))) }
      if !reduceMotion, pendingCrash == nil {
        for i in 0..<ambientCount { let id = streets.id(i)
          guard let c = drivers[lane: id], c.admitted, c.speed > 0 else { continue }
          let p = c.position
          guard let cell = field.index(p), field.flags[cell] & WorldField.road != 0, !field.blocksDriving(cell) else { continue }
          if obstacles.gap(c, at: p, heading: c.heading).crash ||
             c.speed > 1 && world.motion.sites.contains(where: { p.cityDistance($0) < 6 }) {
            pendingCrash = .init(cell: cell, id: id); break } } } }
    var timer = clock
    lastTrafficSteps = 0
    timer.follow(authority, at: date, paused: reduceMotion) { _, tick in
      if trips.isEmpty && queue.isEmpty && ambientCount == 0 { return }
      if lastTrafficSteps == 0 {
        // Presentation-only frames still need obstacle hulls for crashes and
        // admission, but only moving substeps consume these crossing records.
        crossings.entries.removeAll(keepingCapacity: true)
        if let world {
          for i in 0..<citizenStart {
            control.appendOccupied(obstacles.positions[i], radius: obstacles.shapes[i].radius, to: &crossings.entries)
          }
          control.includeCitizens(world.motion.citizens, at: date, in: &crossings)
          for i in citizenEnd..<obstacles.positions.count {
            control.appendOccupied(obstacles.positions[i], radius: obstacles.shapes[i].radius, to: &crossings.entries)
          }
          crossings.entries.append(contentsOf: crossings.approaching)
        }
        for i in waitingCrosswalks where control.crosswalks.indices.contains(i) {
          let band = control.crosswalks[i].band
          crossings.entries.append((band.cityCenter, .approaching(band)))
        }
        crossings.rebuild()
      }
      lastTrafficSteps += Self.laneSubsteps
      stepTraffic(tick, control, obstacles, corridors, directives?.hazards.notice, Self.laneSubsteps, traction: traction) }
    clock = timer
    if lastTrafficSteps == 0 { stepTraffic(date, control, obstacles, corridors, directives?.hazards.notice, 0, traction: traction) }
    if reduceMotion { for id in driverOrder ?? [] {
      guard var driver = drivers[lane: id], !driver.path.loops else { continue }
      driver.advance(driver.path.length)
      drivers[lane: id] = driver
    } }
    recentDropoffs.removeAll { $0.date < date - 4 }
    let alpha = reduceMotion || authority == nil ? 1 : world?.alpha ?? 1
    var ledger: [String: CityVehicleAsset] = [:], commute: [String: [Car]] = [:], staged: [Car] = [], traffic: [Car] = []
    ledger.reserveCapacity(trips.count + queue.count + ambientCount + crews.count)
    staged.reserveCapacity(queue.count)
    traffic.reserveCapacity(ambientCount + crews.count)
    let gap = Self.queueTailPitch - 0.01
    for i in queue.indices { let b = queue[i]
      var at = b.position, d = drivers[lane: b.id]
      if let driver = d {
        at = driver.admitted || driver.finished ? driver.presentedPosition(alpha) : nil
        if driver.finished { setDriver(b.id, nil); d = nil }
      } else if at == nil, let p = b.target, !queue.contains(where: { $0.position.map { $0.cityDistance(p) < gap } == true }),
        !drivers.lanes.contains(where: { $0.admitted && abs($0.position.x - p.x) < CityScale.Vehicle.serviceTruck.width && abs($0.position.y - p.y) < gap }) {
        at = p }
      if at != b.position { queue[i].position = at }
      ledger[b.id] = .init(id: b.id, jobID: b.jobID, plotID: nil, phase: .queued, position: at, spot: nil)
      if let p = at { staged.append(b.vehicle(at: p, brake: (d?.brake ?? 0) > 0, date: date, yielding: d?.yielding == true)) } }
    if tripOrder == nil {
      func order(_ t: Trip) -> (String, Int, String, String) { (t.plot, t.pickup ? 1 : 0, t.jobID ?? "", t.id) }
      tripOrder = trips.values.sorted { order($0) < order($1) }.map(\.id) }
    for id in tripOrder! { var t = trips[id]!, d = drivers[lane: id], updated = false
      if let finished = d, finished.finished { let leaving = t.phase == .leaving
        if t.release && (leaving || finished.unused >= (t.spot?.route.outbound.length ?? 0)) { remove(id); continue }
        setDriver(id, nil)
        d = nil
        (t.phase, t.origin, t.since, t.rejectedRoute) = (leaving ? .waiting : t.release ? .leaving : .parked, nil, date, nil)
        updated = true }
      let spot = t.spot, p = t.atBerth(d?.admitted == true) ? spot?.center : d.flatMap { $0.admitted ? $0.presentedPosition(alpha) : nil }
      if t.parked, t.handoff, let job = t.jobID {
        let walk = spot?.walkAccess ?? scape.plots.first(where: { $0.id == t.plot }).map { CGPoint(x: $0.x + $0.w / 2, y: $0.y + $0.d + 0.4) } ?? CityBridge.join
        recentDropoffs.append(.init(jobID: job, plotID: t.plot, position: p ?? walk, walkAccess: walk, date: date))
        (t.handoff, updated) = (false, true) }
      if updated { trips[id] = t }
      let phase: CityVehicleAsset.Phase = t.overflow ? .overflow : t.parked ? .parked : t.phase == .leaving ? .departing : p == nil ? .queued : .driving
      ledger[t.id] = .init(id: t.id, jobID: t.jobID, plotID: t.plot, phase: phase, position: p, spot: spot)
      // Preserve the trip and its crew handoff. Once parked, an ordinary
      // commute is not an additional historic visitor.
      guard let p, let spot, directives == nil || !t.parked || t.pickup else { continue }
      let pose = d?.presented(alpha), h = t.parked ? spot.heading : pose?.heading ?? spot.heading, kind: Car.Kind = t.pickup ? .pickup : .commute(t.color)
      commute[t.plot, default: []].append(.init(id: t.id, x: p.x, y: p.y, alongX: abs(h.dx) >= abs(h.dy), kind: kind,
        voxelDirection: h, parked: t.parked, reasonText: t.reason, braking: (pose?.brake ?? 0) > 0, commuteStyleSeed: t.seed,
        ownAllocation: !t.release && t.user.map(queueOwner.isOwn) == true, yieldingToResponse: d?.yielding == true)) }
    for i in 0..<ambientCount { let id = streets.id(i)
      guard let c = drivers[lane: id] else { continue }
      let p = c.admitted ? c.presentedPosition(alpha) : nil
      ledger[id] = .init(id: id, jobID: nil, plotID: nil, phase: c.admitted ? .driving : .queued, position: p, spot: nil)
      if let p {
        var car = streets.vehicle(i, c, at: p, alpha: alpha)
        if pendingCrash?.id == id { car.braking = true; car.yieldingToResponse = true }
        traffic.append(car)
      }
    }
    for car in crews {
      traffic.append(car)
      ledger[car.id] = .init(id: car.id, jobID: nil, plotID: car.incidentPlot, phase: car.parked ? .parked : .driving, position: car.worldPosition, spot: nil)
    }
    var shown: [String: Int] = [:]
    if hasVisitors, let sites = directives?.sites {
      var taken = Set<CityFootKey>()
      for trip in trips.values where trip.pickup || !trip.parked {
        if let spot = trip.spot { taken.insert(CityFootKey(spot.center)) }
      }
      reserved.append(contentsOf: staged.lazy.map(\.groundFootprint))
      for block in scape.blocks {
        guard let primary = block.plotIDs.first, let users = sites[primary]?.economy.visitors, users > 0 else { continue }
        var count = 0
        bays: for plot in block.plotIDs {
          guard let spots = placement.commuteSpots[plot] else { continue }
          for spot in spots {
            guard !taken.contains(CityFootKey(spot.center)), graph.permits(spot.route),
                  !reserved.contains(where: spot.footprint.intersects) else { continue }
            taken.insert(CityFootKey(spot.center))
            let id = "visitor-\(primary)-\(count)", p = spot.center, h = spot.heading
            ledger[id] = .init(id: id, jobID: nil, plotID: plot, phase: .parked, position: p, spot: spot)
            commute[plot, default: []].append(.init(id: id, x: p.x, y: p.y, alongX: abs(h.dx) >= abs(h.dy),
              kind: .commute(cityRGB(Int(SiteState.Pigment.work.enamel))), voxelDirection: h, parked: true,
              reasonText: "\(block.node.name) · one of \(users) distinct users in the last 24 hours"))
            count += 1
            if count == users { break bays }
          }
        }
        shown[block.node.name] = count
      }
    }
    return .init(assets: ledger, commuteByPlotID: commute, queue: staged, ambient: traffic,
      ferry: ferry ?? sampleFerry(date: world.map { Motion.date($0.beat) } ?? date, reduceMotion: reduceMotion, speedMultiplier: riverTempo),
      recentDropoffs: recentDropoffs, visitorsShown: shown) }
  // Rank can change before the vehicles move. Keep both ends of each
  // shoulder tween reserved until the tail (including trailers) has cleared.
  var reservedHighwaySlots: Int {
    var slots = 0
    for trip in trips.values {
      guard let start = trip.origin, start.x == Self.queueShoulderX else { continue }
      let point = drivers[lane: trip.id]?.position ?? start
      if point.y < Self.laneEntry.y {
        slots = max(slots, 1 + Int(round((Self.queueHead.y - start.y) / Self.queueTailPitch)))
      }
    }
    for berth in queue where berth.entry.isHighway {
      let tail = min(berth.position?.y ?? .infinity, berth.target?.y ?? .infinity)
      guard tail.isFinite else { continue }
      let distance = (Self.queueHead.y - tail) / Self.queueTailPitch
      slots = max(slots, Int(ceil(distance - 1e-6)) + 1 + berth.entry.trailers)
    }
    return slots
  }
  static let queueHead = CGPoint(x: queueShoulderX, y: CityRoadNetwork.commuteEntry.y - queueTailPitch)
  static func queueAnchors(count: Int) -> [CGPoint] { (0..<max(0,count)).map { CGPoint(x: queueShoulderX, y: queueHead.y - CGFloat($0) * queueTailPitch) } }
  static func validatedQueueAnchors(occupancy: WorldSpace.Statics) -> [CGPoint] {
    let roads: Set<WorldSpace.Statics.Tag> = [.avenue, .road, .bridge], blocks: Set<WorldSpace.Statics.Tag> = [.prop,.fixture,.parkedCar,.lamp,.building,.shop,.tree,.plot]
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
        return top >= r.maxY } } }
  struct FerryDock: Sendable { static let mooringInset: CGFloat = 4
    let station, side, shoreline: CGFloat
    var anchor: CGPoint { point(0.15) }
    var mooring: CGPoint { point(-Self.mooringInset) }
    private func point(_ offset: CGFloat) -> CGPoint { .init(city: CityScape.riverPoint(station, lateral: side * (shoreline + offset))) } }
  static let ferryDock = FerryDock(station: 0.28, side: 1, shoreline: CityScape.riverHalfWidth(0.28)), ferryDockPause = 3.5
  enum PortCall: Equatable, Sendable { case crossing, docked(remaining: TimeInterval), halted(berthed: Bool) }
  private struct Sailing { let travel, phase, elapsed, approach: Double, from, to: CGFloat
    init(_ beat: Double, _ duration: Double) { let leg = duration + ferryDockPause, cycle = Motion.cycle(beat, period: 2 * leg)
      (travel, phase, elapsed) = (duration, cycle, cycle < leg ? cycle : cycle - leg)
      (from, to) = cycle < leg ? (0.06, 0.94) : (0.94, 0.06)
      approach = duration * Double(abs(ferryDock.station - from) / abs(to - from)) }
    var ferry: Car { let dock = ferryDock.station, depart = approach + ferryDockPause, docked = elapsed >= approach && elapsed < depart
      let station = elapsed < approach ? from + (dock - from) * Curve.ease(elapsed / approach) : dock + (to - dock) * Curve.ease((elapsed - depart) / (travel - approach))
      let p = ferryPath(station), step: CGFloat = from < to ? 0.016 : -0.016
      return .init(id: "river-ferry", x: p.x, y: p.y, kind: .ferry(ahead: ferryPath(station + step), behind: ferryPath(station - step), station: station),
        reasonText: docked ? "Moored at the dock" : "Crossing the river", portCall: docked ? .docked(remaining: depart - elapsed) : .crossing) } }
  static func ferry(date: Date, reduceMotion: Bool, speedMultiplier: Double = 1) -> CityVehicle {
    Sailing(reduceMotion ? 0 : Motion.seconds(date), 20 / max(0.1, speedMultiplier)).ferry }
  mutating func sampleFerry(date: Date, reduceMotion: Bool, speedMultiplier: Double, halted: Bool = false) -> CityVehicle {
    if let last = ferryClock, date < last.date { ferryClock = nil }
    let travel = 20 / max(0.1, speedMultiplier), old = ferryClock ?? (date: date, phase: Motion.seconds(date), travel: travel, halted: false)
    var s = Sailing(old.phase + (old.halted ? 0 : date.timeIntervalSince(old.date)), old.travel)
    if !halted, old.travel != travel { let dwell = min(Self.ferryDockPause, max(0, s.elapsed - s.approach)), leg = s.from < s.to ? 0 : travel + Self.ferryDockPause
      s = Sailing((s.elapsed - dwell) * travel / old.travel + dwell + leg, travel) }
    if ferryClock == nil || halted || old.halted || old.travel != s.travel { ferryClock = (date, s.phase, s.travel, halted) }
    var ferry = (reduceMotion ? Sailing(0, s.travel) : s).ferry
    if halted { ferry.portCall = .halted(berthed: ferry.isDocked)
      ferry.reasonText = "Ferry halted · abyssal surge" }
    return ferry }
  static func ferryPath(_ station: CGFloat) -> CGPoint { if station == ferryDock.station { return ferryDock.mooring }
    let inset = CityScape.riverHalfWidth(station) - FerryDock.mooringInset, blend = Curve.ease(1 - abs(station - ferryDock.station) / 0.11)
    return .init(city: CityScape.riverPoint(station, lateral: ferryDock.side * inset * blend)) }
  struct AmbientTraffic: Sendable { private struct Seed: Sendable { let id: String, route: Int, speed, start, brightness: Double, forward: Bool }
    private let lanes: [(inbound: CityPathGraph.Path, outbound: CityPathGraph.Path, length: Double)], seeds: [Seed]
    let signature: Int
    init(routes: [[(CGFloat, CGFloat)]], network: CityRoadNetwork) {
      let routes = routes.map { network.drivingPath($0.map(CGPoint.init(city:))) }
      let counts = routes.map { $0.length > 0 ? max(1, Int($0.length / 28)) : 0 }
      lanes = routes.map { (.init($0.inbound, loops: true), .init($0.outbound, loops: true), Double($0.length)) }
      var seeds: [Seed] = []
      for slot in 0..<(counts.max() ?? 0) {
        let ordered = routes.indices.filter { counts[$0] > slot }.map { (CityWorldDirector.unitSeed("far-traffic-order:\(slot):\($0)"), $0) }.sorted(by: <)
        for (_,i) in ordered { func unit(_ key: String) -> Double { CityWorldDirector.unitSeed("far-traffic:\(i):\(slot):\(key)") }
          seeds.append(.init(id: "far-traffic-\(seeds.count)", route: i, speed: 2.2 + unit("speed") * 2, start: unit("start") * Double(routes[i].length),
            brightness: 0.4 + unit("brightness") * 0.6, forward: unit("direction") >= 0.5)) } }
      var hash = seeds.count &* 1_000_003 &+ routes.count
      for s in routes.lazy.flatMap({ $0.inbound.segments }) { for n in [s.startX, s.startY, s.length] { hash = hash &* 31 &+ Int((n * 1000).rounded()) } }
      (self.seeds, signature) = (seeds,hash) }
    fileprivate func id(_ i: Int) -> String { seeds[i].id }
    fileprivate var count: Int { seeds.count }
    fileprivate func agent(_ i: Int, at date: Date, beat: Double, still: Bool) -> Locomotion.Lane {
      let s = seeds[i], lane = lanes[s.route], path = s.forward ? lane.inbound : lane.outbound, speed = CGFloat(s.speed), t = still ? 0 : beat
      let station = Motion.cycle(s.start + (s.forward ? s.speed : -s.speed) * t, period: lane.length) / lane.length
      var car = Locomotion.Lane(path: path, style: Car.roadStyle(forHash: cityStableByteHash(id(i))), cruise: speed, start: date, speed: speed)
      car.advance(CGFloat(s.forward ? station : 1 - station) * path.length)
      return car }
    fileprivate func vehicle(_ i: Int, _ car: Locomotion.Lane, at p: CGPoint, alpha: Double) -> CityVehicle {
      let s = seeds[i], pose = car.presented(alpha)
      return .init(id: s.id, x: p.x, y: p.y, kind: .ambient(direction: pose.heading, forward: s.forward, brightness: s.brightness),
        braking: pose.brake > 0, yieldingToResponse: car.yielding) } } }
enum CityVoxelVehicles { private static let unit = CityScale.groundTexelsPerWorldUnit
  private static let base: UInt32 = 0x303139, rubber: UInt32 = 0x25272d, chrome: UInt32 = 0x97a0a3, glass: UInt32 = 0x41616d, brass: UInt32 = 0xcbb477
  private static let head: UInt32 = 0xffe6af, tail: UInt32 = 0xff3028, brake: UInt32 = 0xff1a14, amber: UInt32 = 0xffad47
  private static let fireRed: UInt32 = 0xff3026, fireBlue: UInt32 = 0x438bff, fireWhite: UInt32 = 0xffeee6
  struct AmbulanceBar: Equatable, Sendable {
    static let redRGB: UInt32 = 0xFF3B30, blueRGB: UInt32 = 0x3A7BFF, whiteRGB: UInt32 = 0xF5F1E6
    static let lengthTexels = 126, widthTexels = 42, cabTexels = 32, roofTexels = 45
    static let length = CityScale.world(lengthTexels) * CityScale.Vehicle.scale
    static let socketX = lengthTexels / 2 - cabTexels - 4, socketZ = roofTexels + 2
    static let dark = Self(red: false, blue: false, white: false, responding: 0, night: 0)
    let red, blue, white: Bool
    let responding, night: Double
    var lit: Bool { red || blue || white }
    fileprivate var bits: Int { (red ? 8 : 0) | (blue ? 16 : 0) | (white ? 32 : 0) }
  }
  static func ambulanceBar(seconds: Double, responding: Double, standby: Bool = false, reduceMotion: Bool, night: Double = 1) -> AmbulanceBar {
    if responding > 0 {
      let phase = Motion.cycle(seconds, period: 0.5)
      return .init(red: reduceMotion || phase < 0.25, blue: reduceMotion || phase >= 0.25,
                   white: !reduceMotion && phase < 0.055, responding: responding, night: night) }
    return .init(red: false, blue: false, white: standby && (reduceMotion || Motion.cycle(seconds, period: 4) < 0.15),
                 responding: 0, night: night)
  }
  fileprivate static let town: [UInt32] = [0x508b8c, 0xb85e51, 0xc49b4f, 0xd4ccba, 0x65799e, 0x6a8262]
  private static let marigold: UInt32 = 0xE1A42B
  static func ferryLantern(for ferry: CityVehicle, night: Double) -> CityPixelLight? { guard night > 0.25 else { return nil }
    let p = CityVoxelWatercraft.ferryLanternPoint(ferry)
    return .world(.init(Float(p.x), Float(p.y), Float(p.z)), CityVoxelWatercraft.ferryLanternColor, 4.2, 1.25) }
  static func key(_ w: CarWear) -> String { w.isWhole ? "" : ".wear.\(w.left.rawValue)\(w.right.rawValue)\(w.dents)\(w.door)\(w.isFlat ? 1 : 0)\(w.isDark ? 1 : 0)\(w.isTipped ? 1 : 0)" }
  /// The car itself with what a fight left on it: dents, cracked and broken windows, a door torn off, a flat tire, a burst headlight.
  static func fought(_ body: CityVoxelStack, _ wear: CarWear, _ style: CityScale.Vehicle) -> CityVoxelStack {
    guard !wear.isWhole else { return body }
    let e = style.lengthTexels / 2 - 2, w = style.widthTexels / 2 - 2, h = style.heightTexels, isTruck = style == .serviceTruck
    // The window people reach through: its middle, its lower edge, and how far out the glass is.
    let x = isTruck ? e * 6 / 10 : style == .van ? 14 : 3, z = isTruck ? h - 12 : style == .van ? 19 : 16, glass = isTruck || style == .van ? w - 1 : w - 3, dark: UInt32 = 0x17191F, bare: UInt32 = 0x8D9296, shard: UInt32 = 0xD6E6E8
    let marked = CityVoxelStack.sculpt(body) { s in
      func side(_ n: Int, _ y: Int, _ depth: Int) -> Int { n == 0 ? y - depth : -y } // measured from the outside in
      for (n, look) in [wear.left, wear.right].enumerated() { switch look {
        case .whole: break
        case .cracked: // White veins on the pane.
          for (u, v, a, b) in [(-1, 2, 2, 2), (-5, 3, 4, 1), (1, 4, 5, 1), (-3, 5, 2, 1), (3, 1, 3, 1), (0, 0, 1, 2)] { s.box(x + u, side(n, glass + 1, 1), z + v, a, 1, b, shard, material: .glass) }
        case .broken:
          s.carve(x: x - 7, y: side(n, w + 1, 7), z: z, w: 14, d: 7, h: 6)
          s.box(x - 7, side(n, glass - 5, 1), z, 14, 1, 6, dark)
          for (u, v, a, b) in [(-7, 0, 2, 3), (-4, 0, 1, 1), (0, 0, 2, 2), (4, 0, 1, 1), (6, 0, 1, 4), (-7, 5, 3, 1)] { s.box(x + u, side(n, glass, 1), z + v, a, 1, b, shard, material: .glass) }
        case .boarded: s.box(x - 8, side(n, glass + 2, 1), z, 16, 1, 6, 0x9F7652, material: .wood) } }
      if wear.door > 0 { let n = Int(wear.door) - 1 // The hole down to the sill, the seat inside, and the door on the road.
        s.carve(x: x - 8, y: side(n, w + 2, 8), z: 8, w: 16, d: 8, h: z - 7)
        s.box(x - 8, side(n, w - 6, 1), 8, 16, 1, z - 7, dark); s.box(x - 6, side(n, w - 2, 4), 9, 7, 4, 3, 0x5A4636)
        s.box(x - 12, side(n, w + 18, 11), 0, 16, 11, 1, bare, material: .metal); s.box(x - 9, side(n, w + 17, 4), 1, 10, 4, 1, 0x41616D, material: .glass) }
      if wear.dents > 0 { s.carve(x: e - 5, y: w - 7, z: 12, w: 8, d: 9, h: 3, char: 0x55504C); s.box(-4, -w - 1, 10, 7, 1, 3, 0x55504C, material: .metal) }
      if wear.dents > 1 { s.carve(x: e - 3, y: -w - 1, z: 9, w: 6, d: 11, h: 4, char: 0x4A4440); s.box(-e / 2 - 4, w, 11, 9, 1, 3, bare, material: .metal) }
      if wear.dents > 2 { s.carve(x: e - 14, y: -5, z: isTruck ? h - 14 : 15, w: 9, d: 10, h: 3, char: 0x3A3532); s.carve(x: -e - 1, y: -6, z: 12, w: 4, d: 13, h: 4, char: 0x4A4440) }
      if wear.isDark { s.carve(x: e - 1, y: w - 7, z: 10, w: 4, d: 7, h: 4, char: dark); s.box(e - 1, w - 5, 12, 1, 2, 1, shard, material: .glass) }
      if wear.isFlat { s.box(axle(style) - 7, w, 0, 14, 3, 2, rubber); s.carve(x: axle(style) - 6, y: w + 1, z: 8, w: 12, d: 3, h: 4) } }
    return wear.isTipped ? marked.tipped(half: Float(w + 2)) : marked }
  static func appearance(for car: CityVehicle, headlightsOn: Bool = false, hazardOn: Bool = false, braking: Bool = false) -> Appearance {
    let hash = car.roadStyleHash, style = CityVehicle.roadStyle(forHash: hash), paint: UInt32, jobVehicle: Bool
    let pennant = car.staging?.own == true
    switch car.kind {
    case let .commute(color), let .queued(color):
      paint = pennant || car.ownAllocation ? marigold : CityVoxelCivic.hex(color)
      jobVehicle = true
    case .pickup: (paint, jobVehicle) = (0xc8aa63, false)
    case .ambient:
      let coat = town[(hash / 10) % town.count], civilian = style == .taxi ? CityVoxelCivic.mix(0xdca746, coat, 0.16) : coat
      paint = switch car.response {
      case .fire: 0xc82b25; case .military: 0x5b7541
      case .tow: 0xffbd34; case .utility: 0xf0a628; case .ambulance: RoadStyle.ambulance.paint
      case .golem, .kaiju, .ufo, .shuttle, nil: civilian }
      jobVehicle = false
    case .ferry: preconditionFailure("The ferry is not a road vehicle") }
    let row = car.paintRow ?? (car.response == .ambulance ? .ambulance : nil)
    let lights = car.canRunLights ? (headlightsOn ? 1 : 0) | (hazardOn ? 2 : 0) | (braking ? 4 : 0) | (row == .ambulance ? car.lightBar.bits : 0) : 0
    return .init(paint: row?.paint ?? paint, style: style, lights: lights, packing: car.kind == .pickup || (row != nil && car.loaded), pennant: pennant,
                 trailers: car.staging?.trailers ?? 0, jobVehicle: jobVehicle, response: car.response, row: row) }
  static func hazardIsOn(at date: Date, reduceMotion: Bool, index: Int) -> Bool {
    reduceMotion || Motion.cycle(Motion.seconds(date) + Double(index) * 0.17, period: 0.7) < 0.32 }
  static func forEachLight(for car: CityVehicle, headlightsOn: Bool, hazardOn: Bool = false, lamp: Float = 1, _ visit: (SIMD3<Float>, UInt32, Float, Float, Int?) -> Void) {
    let bar = car.isAmbulance ? car.lightBar : .dark
    guard car.canRunLights, headlightsOn || hazardOn || car.braking || car.response == .fire || bar.lit else { return }
    let s = car.roadStyle, h = car.voxelHeading, d = h.direction, scale = Float(unit / CityScale.Vehicle.scale), surface = Float(car.surfaceZ), power: Float
    // Lamps sit in the sprite's lens sockets; beams follow the true heading, not the 16-step sprite yaw.
    let yaw = car.beamYaw, ahead = CityPixelLight.beamHeading(yaw: yaw), behind = (ahead + CityPixelLight.beamSteps / 2) & (CityPixelLight.beamSteps - 1)
    if case let .ambient(_,_,brightness) = car.kind { power = 0.55 + 0.45 * Float(brightness) } else { power = 1 }
    func light(_ f: Float, _ z: Float, _ color: UInt32, _ radius: Float, _ strength: Float, _ beam: Int? = nil, side: Float = 0) {
      visit(SIMD3(Float(car.x) + (f * Float(d.dx) - side * Float(d.dy)) / scale, Float(car.y) + (f * Float(d.dy) + side * Float(d.dx)) / scale,
        z / scale + surface), color, radius, strength * power, beam) }
    let front = Float((car.isAmbulance ? AmbulanceBar.lengthTexels : s.lengthTexels) / 2 - 2) + 0.5
    let width = car.isAmbulance ? AmbulanceBar.widthTexels : s.widthTexels
    let z: Float = s == .serviceTruck ? 13.5 : 12.5, b = car.braking
    // Two headlamps at the front lens faces (sculpt: x = e…e+1, y = ±(w−4), z = r+6…r+9).
    if headlightsOn { let lens = Float(width / 2 - 6)
      for side in [-lens, lens] { light(front + 0.5, z, 0xffce83, 4.2, 1.22 * lamp, ahead, side: side) } }
    if headlightsOn || b { light(-front - 1, z, b ? brake : tail, b ? 1.05 : 0.75, b ? 0.58 : 0.34, behind) }
    if headlightsOn && s == .serviceTruck && car.response == nil && car.paintRow == nil { light(Float(axle(s) - 11), Float(s.heightTexels - 1), amber, 0.52, 0.38) }
    if headlightsOn && s == .taxi { light(-2, Float(s.heightTexels - 2), head, 0.42, 0.28) }
    if car.isAmbulance { // W44 §5.3 light bar sockets (roof front of the box); point-light radius 2.5·responding u.
      let radius = Float(2.5 * bar.responding), x = Float(AmbulanceBar.socketX), z = Float(AmbulanceBar.socketZ)
      let gain = Float(bar.night * bar.responding)
      if bar.red && gain > 0 { light(x, z, AmbulanceBar.redRGB, radius, 1.7 * gain, side: -8) }
      if bar.blue && gain > 0 { light(x, z, AmbulanceBar.blueRGB, radius, 1.7 * gain, side: 8) }
      if bar.white && bar.night > 0 { light(x, z, AmbulanceBar.whiteRGB, gain > 0 ? radius : 0.5, 1.3 * Float(bar.night) * (bar.responding > 0 ? Float(bar.responding) : 0.2)) }
      if hazardOn { for f in [front, -front] { light(f, z - 20, amber, 0.9, 0.75) } }
    } else if car.response == .fire { let color = hazardOn ? fireRed : fireBlue, side: Float = hazardOn ? -10 : 10
      light(14, 35, color, 4.8, 2.1, side: side)
      light(14, 35, fireWhite, 3.4, 1.42, side: -side)
      light(-front, 23, color, 2.75, 1.5)
    } else if hazardOn { if let response = car.response { light(response == .utility ? 8 : Float(axle(s) - 11), 33, 0xffae35, 4.2, 1.65) }
      else {
        // Direction indicators are corner lenses, not a second pair of
        // headlights. Keep the side spill at the actual sockets and let the
        // directional stop/tail lamp above own the patch behind the car.
        let corner = Float(width / 2 - 3)
        for side in [-corner, corner] {
          light(front, z, amber, 0.44, 0.31, side: side)
          light(-front, z, tail, 0.44, 0.31, side: side)
        }
      }
    } }
  static func footprint(center p: CGPoint, heading h: CGVector, style s: CityScale.Vehicle, trailing: CGFloat = 0) -> CGRect {
    footprint(center: p, heading: h, length: s.length, width: s.width, trailing: trailing)
  }
  static func footprint(center p: CGPoint, heading h: CGVector, length: CGFloat, width: CGFloat, trailing: CGFloat = 0) -> CGRect {
    let x = abs(h.dx), y = abs(h.dy), span = length + trailing, w = x * span + y * width, d = y * span + x * width
    return CGRect(x: p.x - (w + h.dx * trailing) / 2, y: p.y - (d + h.dy * trailing) / 2, width: w, height: d) }
  static func depthBox(for car: CityVehicle) -> CityWorldBox { car.groundFootprint.cityBox(car.surfaceZ, car.surfaceZ + car.roadHull.height) }
  private static func axle(_ s: CityScale.Vehicle) -> Int { (s.lengthTexels * 8 + 12) / 25 }
  // Merged scanlines of the four-, five- and six-texel wheel discs, relative to the axle.
  private static let wheelBands: [[(z: Int, half: Int, height: Int)]] = [
    [(-4,2,1), (-3,3,1), (-2,4,4), (2,3,1), (3,2,1)], [(-5,2,1), (-4,4,2), (-2,5,4), (2,4,2), (4,2,1)], [(-6,2,1), (-5,4,1), (-4,5,2), (-2,6,4), (2,5,2), (4,4,1), (5,2,1)]
  ]
  struct Appearance { let paint: UInt32
    fileprivate let style: CityScale.Vehicle, lights: Int, packing, pennant: Bool, trailers: Int, jobVehicle: Bool, response: CityResponse?, row: RoadStyle?
    var cacheKey: String { "road-vehicle.\(response?.rawValue ?? style.rawValue)\(row.map { ".\($0.rawValue)" } ?? "").\(paint).\(lights)\(packing ? ".cargo" : "")\(pennant ? ".pennant" : "")\(trailers > 0 ? ".\(trailers)bay" : "")\(jobVehicle && style == .serviceTruck ? ".job" : "")" }
    func build() -> CityVoxelStack { var s = CityVoxelStack()
      let ambulance = row == .ambulance
      let e = (ambulance ? AmbulanceBar.lengthTexels : style.lengthTexels) / 2 - 2
      let w = (ambulance ? AmbulanceBar.widthTexels : style.widthTexels) / 2 - 2
      let axle = ambulance ? 37 : CityVoxelVehicles.axle(style), r = style == .serviceTruck ? 6 : 5
      let tire = CityVoxelCivic.mix(rubber, 0x686571, 0.23), sill = CityVoxelCivic.mix(paint, base, 0.43), span = axle - r
      let running = lights & 1 != 0, hazard = lights & 2 != 0, braking = lights & 4 != 0, height = style.heightTexels
      func metal(_ boxes: (Int, Int, Int, Int, Int, Int, UInt32)...) { for (x,y,z,b,d,h,c) in boxes { s.box(x,y,z,b,d,h,c, material: .metal) } }
      func shell(_ x: Int, _ end: Int, _ width: Int, _ z: Int, _ h: Int, _ c: UInt32, bevel b: Int = 2) { let d = (width - b) * 2
        metal((x+b,-width,z,end-x-b*2,width*2,h,c), (x,b-width,z,b,d,h,c), (end-b,b-width,z,b,d,h,c)) }
      func lens(_ x: Int, _ y: Int, _ z: Int, _ a: Int, _ b: Int, _ c: Int, _ rgb: UInt32) {
        s.box(x,y,z,a,b,c,rgb, material: .glass, emission: hazard || response == .fire ? 255 : 0) }
      func wheel(_ x: Int, _ y: Int, _ radius: Int, _ depth: Int, _ c: UInt32) {
        for (z, half, h) in wheelBands[radius - 4] { s.box(x - half, y, r + z, half * 2, depth, h, c, ao: 21) } }
      func cab(_ rear: Int, _ front: Int, _ baseZ: Int, _ width: Int, _ c: UInt32, rake: Bool = false) {
        let shadow = CityVoxelCivic.mix(glass, 0x202e3c, 0.30), windshield = CityVoxelCivic.mix(glass, 0xa1bab9, 0.18), slope = SIMD3<Float>(0.71,0,0.71)
        let roof = CityVoxelCivic.mix(c, 0xf6e2b7, 0.21), frame = CityVoxelCivic.mix(c, base, 0.46), last = rake ? 2 : 3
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
            metal((x+2,1-w,z+3,end-x-4,depth,1,CityVoxelCivic.mix(roof,0xf3e3bf,0.13))) } }
        for y in [-width-3,width+1] { metal((front-4,y,baseZ+1,3,2,2,frame), (front-4,y,baseZ+2,2,2,1,chrome), (front-4,y < 0 ? -width-1 : width,baseZ+1,1,1,1,frame)) } }
      metal((3-e,4-w,r-2,(e-3)*2,(w-4)*2,6,base))
      for sign in [-1,1] { let left = sign < 0, outer = (w + 1) * sign, hub = left ? outer - 1 : outer
        metal((-span,left ? -w : w-2,r+1,span*2,2,3,sill))
        for x in [-axle,axle] { wheel(x, left ? outer : outer - 4, r, 4, rubber)
          wheel(x, hub, r - 1, 1, tire)
          metal((x-2,hub,r-1,4,1,2,chrome), (x-1,hub,r-2,2,1,4,chrome)) } }
      shell(-e, e, w, r * 2 - 1, 4, paint)
      shell(1-e, e-1, w-1, r * 2 + 3, 2, CityVoxelCivic.mix(paint, 0xf2dfbc, 0.18))
      switch style {
      case .sedan, .taxi:
        let taxi = style == .taxi, z = height - (taxi ? 4 : 0), highlight = CityVoxelCivic.mix(paint, 0xe9d5b9, 0.26)
        for (start, end) in [(1-e, -14), (12, e-2)] { shell(start, end, w-1, 14, 2, highlight) }
        metal((16,-5,16,e-22,10,1,CityVoxelCivic.mix(highlight,paint,0.38)))
        cab(-21, 20, z-8, w-3, paint, rake: true)
        for y in [-w-1, w] { metal((-2,y,11,1,1,3,CityVoxelCivic.mix(paint,base,0.40)), (-13,y,13,3,1,1,brass), (4,y,13,3,1,1,brass))
          if taxi { for x in stride(from: 4-e, through: e-6, by: 4) { metal((x,y,11,2,1,1,base), (x+2,y,12,2,1,1,base)) } } }
        if taxi { metal((-7,-3,z,10,6,1,base))
          s.box(-6,-2,z+1,8,4,2,0xf1d692, material: .glass, emission: running ? 160 : 0)
          metal((-5,-1,z+3,6,2,1,0xffeac2)) }
      case .van:
        let warm = CityVoxelCivic.mix(paint, 0xece2c8, 0.72), dark = CityVoxelCivic.mix(paint, 0x34343c, 0.40), roof = CityVoxelCivic.mix(warm, 0xf5efd9, 0.45)
        for (z,h,c,b) in [(14,5,paint,0), (19,height-22,warm,0), (height-3,2,roof,1)] { shell(b-e, 6+b, w-b, z, h, c) }
        metal((3-e,6-w,height-1,1+e,2*(w-6),1,warm))
        shell(5, e-2, w-1, 14, 3, paint)
        cab(5, e-5, 17, w-2, paint)
        for y in [-w-1,w] { metal((4-e,y,17,e,1,1,dark), (7-e,y,19,e-6,1,2,paint), (-6,y,21,1,1,6,CityVoxelCivic.mix(warm,dark,0.40)),
              (-3,y,22,4,1,1,brass), (-19,y,23,6,1,2,CityVoxelCivic.mix(warm,paint,0.68))) }
        metal((-e-1,-9,20,1,18,7,CityVoxelCivic.mix(warm,paint,0.20)), (-e-2,-1,20,1,1,7,dark), (-e-2,-5,22,1,3,1,brass))
        if response == .utility {
          metal((4,-10,30,9,20,1,base), (-26,-9,31,22,2,2,dark), (-26,7,31,22,2,2,dark), (-25,-7,31,4,14,2,dark))
          lens(5,-9,31,7,18,3,amber)
          for y in [-w-1,w] { metal((-24,y,22,12,1,6,0xf5dfac), (-20,y,23,4,1,4,dark), (-23,y,19,15,1,2,0xe98a20)) } }
      case .serviceTruck where row == .ambulance:
        // W44 §5.3: 2.6 u van box and 0.9 u cab, chevrons, cross and a four-lamp bar.
        let stripe = RoadStyle.ambulanceStripe, roof: UInt32 = 0xF7F5EF, cross: UInt32 = 0xE5383B
        let nose = e - AmbulanceBar.cabTexels, top = AmbulanceBar.roofTexels, mid = (nose - e) / 2
        shell(nose, e-2, w, 16, 3, paint)
        cab(nose, e-7, 19, w-1, paint)
        shell(-e, nose, w, 16, top - 16, paint)
        shell(1-e, nose-1, w-1, top, 1, roof)
        metal((mid-9,-3,top+1,18,6,1,cross), (mid-3,-9,top+1,6,18,1,cross))
        for y in [-w-1,w] { metal((1-e,y,21,2*e-3,1,5,stripe), (mid-4,y,28,8,1,2,cross), (mid-1,y,26,2,1,6,cross)) }
        for z in 17..<27 { for y in stride(from: 1-w, to: w-1, by: 3) {
          if ((abs(y) + z) / 3).isMultiple(of: 2) { metal((-e-1,y,z,1,3,1,stripe)) } } }
        s.box(-e-1,-4,top-6,1,8,4,packing ? 0x6C8EBF : glass, material: .glass)
        let bar = AmbulanceBar.socketX - 2, barRed = lights & 8 != 0, barBlue = lights & 16 != 0, barWhite = lights & 32 != 0
        metal((bar-1,-13,top+1,6,26,1,base))
        for (y, red) in [(-13, true), (-8, false), (4, true), (9, false)] {
          s.box(bar,y,top+2,4,4,3,red ? AmbulanceBar.redRGB : AmbulanceBar.blueRGB, material: .glass, emission: (red ? barRed : barBlue) ? 255 : 0) }
        s.box(bar,-3,top+2,4,6,3,AmbulanceBar.whiteRGB, material: .glass, emission: barWhite ? 255 : 0)
      case .serviceTruck where row == .freightTruck:
        // W43 §5.9 freight truck: `truckPaint` flatbed, crates on the bed when loaded.
        let cabPaint = CityVoxelCivic.mix(paint, 0x4f5a63, 0.25), rail = w - 3, x = 2 - e, deck = CityVoxelCivic.mix(paint, base, 0.55), z = height - 2
        shell(1, e-2, w, 16, 3, cabPaint)
        cab(2, e-9, z-10, w-2, cabPaint)
        metal((x,-rail-2,15,1-x,2*(rail+2),2,deck), (-3,-rail-2,17,3,2*(rail+2),10,deck), (x,-rail,17,2,2*rail,4,paint))
        for y in [-rail-2, rail] { metal((x,y,17,-3-x,2,3,paint)) }
        if packing { for (cx, cy) in [(x+3, -11), (x+3, 1), (x+15, -11), (x+15, 1)] { CityVoxelProps.packedCrate(&s, x: cx, y: cy, z: 17, size: 10) } }
        for y in [-w-1,w] { metal((7,y,17,e-15,1,2,deck), (8,y,19,3,1,1,brass)) }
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
          metal((-20,y,21,5,1,5,0xa8977b), (-20,y,23,3,1,1,base)) }
        for y in stride(from: 1-w, to: w-2, by: 4) { metal((-e-1,y,17,1,2,4,stripe), (-e-1,y+2,19,1,2,4,0xec9a3e)) }
        lens(9,-12,33,10,11,4,hazard ? fireRed : fireWhite); lens(9,1,33,10,11,4,hazard ? fireWhite : fireBlue)
        for y in [-w+1,w-4] { lens(-e-1,y,23,1,3,3,hazard ? fireRed : fireBlue) }
      case .serviceTruck:
        let z = height - 2, cabPaint = jobVehicle ? paint : CityVoxelCivic.mix(paint, 0x62715b, 0.45)
        let beacon = axle - 11, x = 2-e, rail = w-3, wood: UInt32 = 0x9f7652, cap: UInt32 = 0xceba8c
        shell(1, e-2, w, 16, 3, cabPaint)
        cab(2, e-9, z-10, w-2, cabPaint)
        metal((beacon-5,-4,z,10,8,1,base))
        if response == .military || response == .tow { lens(beacon-4,-4,z+1,8,8,4,amber) }
        else { s.box(beacon-4,-3,z+1,8,6,1,amber, material: .glass, emission: running ? 202 : 0) }
        metal((x,-rail-2,15,1-x,2*(rail+2),2,base))
        for i in 0..<4 { s.box(x+1,6*i-rail,17,-x-1,5,1,wood, material: .wood) }
        for y in [-rail,rail-2] { s.box(x+1,y,18,-x-3,2,3,wood, material: .wood) }
        metal((x,-rail,18,2,2*rail,4,cabPaint), (-2,-rail,18,2,2*rail,5,cabPaint))
        if response == .tow {
          metal((-11,-6,18,8,12,12,base), (x+1,-2,27,-x-6,4,4,paint), (x+1,-1,17,2,2,10,chrome), (x,-2,16,6,4,2,base))
          for y in [-rail,rail-2] { for i in stride(from: x, to: -6, by: 8) { metal((i,y,19,4,2,3,amber), (i+4,y,19,4,2,3,base)) } }
        } else if response == .military {
          metal((x,-rail,18,-x,2*rail,13,paint), (x+2,2-rail,31,-x-4,2*rail-4,2,cabPaint), (x+6,-6,33,12,12,2,base))
          for y in [-rail-1,rail] { for i in stride(from: x+2, to: -6, by: 8) { metal((i,y,25,6,1,2,base), (i,y,19,6,1,5,cabPaint)) } }
        } else if packing { CityVoxelProps.packedCrate(&s, x: x+5, y: -7, z: 18, size: 12)
          CityVoxelProps.packedCrate(&s, x: -13, y: 1, z: 18, size: 8)
        } else { metal((-16,-7,18,13,14,4,CityVoxelCivic.mix(cabPaint,base,0.22)), (-17,-7,22,14,14,1,cap), (-14,-8,19,2,1,3,brass), (x+12,0,18,8,6,4,base))
          s.box(x+13,1,22,6,4,1,wood, material: .wood) }
        for y in [-w-1,w] { for post in [x,x/2,-2] { metal((post,y < 0 ? -rail-1 : rail-1,17,2,2,5,base)) }
          metal((7,y,17,e-15,1,2,cap), (8,y,19,3,1,1,brass)) }
        for y in stride(from: 1-rail, to: rail, by: 4) { metal((x-1,y,18,1,2,2,cap)) } }
      if pennant { metal((-6,0,height-3,2,2,22,0x574232), (-21,0,height+16,16,2,4,0xFFC43D), (-16,0,height+12,11,2,4,0xFFE78A)) }
      for bay in 0..<trailers { let x = -(bay + 1) * 90
        metal((x-e+2, -2, 6, 96, 4, 4, base), (x-e, -w, 11, 2*e, 2*w, 6, paint))
        for station in [-22,17] { for y in [-w-1,w-3] { wheel(x+station, y, r, 4, rubber) } }
        for load in [-27,-9,9] { CityVoxelProps.packedCrate(&s, x: x+load, y: -w+2, z: 17, size: 15) }
        for y in [-w,w-2] { metal((x-e,y,17,2*e,2,3,sill), (x-6,y,20,12,2,2,amber)) } }
      for front in [true,false] { let x = front ? e : -e-1, z = r+6, lens = front ? head : braking ? brake : tail, lit = running || (!front && braking)
        let trim: UInt32 = front ? 0xb8b4a2 : 0x9e685f
        metal((x,2-w,z-4,1,(w-2)*2,2,chrome), (x,-4,z,1,8,2,base), (x+(front ? 1 : -1),-2,z-3,1,4,1,0xc9c4ad))
        for sign in [-1,1] { s.box(x,sign*(w-4)-2,z,1,4,3,lit ? lens : trim, material: .glass, emission: lit ? (front || braking ? 255 : 220) : 0)
          let siren = response == .fire
          let signal = siren ? (front && sign > 0 ? fireWhite : hazard ? fireRed : fireBlue) : front || response != nil ? amber : tail
          let corner = sign < 0 ? -w : w-2
          s.box(x,corner,z,1,2,1,hazard || siren ? signal : 0xb98347, material: .glass, emission: hazard || siren ? 235 : 0)
          if response == nil {
            // The quarter panel remains visible when the bumper faces away.
            let color: UInt32 = hazard ? signal : front ? 0x85552C : lit ? lens : 0x8B2622
            s.box(front ? x-2 : x, corner, z+1, 3, 2, 2, color, material: .glass,
                  emission: hazard ? 255 : !front && lit ? (braking ? 235 : 180) : 0)
          } }
        if !front && braking && response == nil { s.box(x,-6,z+4,2,12,2,brake, material: .glass, emission: 255) } }
      return s } } }
extension CityRenderer {
  enum RoadBodyRole { case commute(chasm: CityBay?), ambient(CityBay?), queued
    var margin: CGFloat { switch self { case .commute: 19; case .ambient: 16; case .queued: 32 } } }
  func enqueueCommuteCars(queue: inout CityLiveQueue, plan: CityRenderPlan, chasm: CityBay?, frame: CityFrameState,
              sample: CityPalette.Sample, date: Date, hitSink: CitySceneHitSink?) {
    let byPlot = frame.vehicles.commuteByPlotID
    guard !byPlot.isEmpty else { return }
    let caster = shadowPainter(voxelFrame?.lighting ?? CityLighting.sample(palette: sample, grade: frame.atmosphere.grade, sunPeak: frame.atmosphere.sunPeak))
    enqueueRoadBodies(scape.sortedPlots.lazy.flatMap { byPlot[$0.id] ?? [] }, role: .commute(chasm: chasm),
                      depth: .init(visible: plan.visibleRect, sink: hitSink), caster: caster, frame: frame, date: date, beat: frame.beat, into: &queue) }
  func enqueueRoadBodies(_ cars: some Sequence<CityVehicle>, role: RoadBodyRole, depth: CityBodyDepth, caster: CityRenderer,
                         frame: CityFrameState, date: Date, beat: Double, opacity: Double = 1, into queue: inout CityLiveQueue) {
    let view = depth.viewport(role.margin), night = frame.policy.headlightLamp > 0
    let painters = CityBodyDepth.Painters(painter: self, caster: caster)
    for car in cars {
      let at = CityWorldAnchor(x: car.x, y: car.y, z: car.surfaceZ)
      let scene: CitySceneEntity
      guard view.contains(at.cityProjected) else { continue }
      // Fired and queued alerts must remain discoverable. No model, vehicle
      // lights, occlusion stencil or rig lookup for subpixel road traffic.
      if let field = voxelFrame {
        let detail = field.detail, h = car.roadStyle.height
        switch car.roadDetail(detail) {
        case .hidden: continue
        case .mark:
          let id: String, target: CityHitTarget?
          switch role {
          case .commute(let gap):
            guard gap?.contains(at.cityFoot) != true else { continue }
            id = "car-\(car.id)"; target = .commuteCar(car.id)
          case .ambient(let gap):
            guard !isCivicRoadPoint((at.x, at.y), chasm: gap) else { continue }
            id = car.id; target = nil
          case .queued: id = car.id; target = .queuedCar(car.id)
          }
          let tint: RGB
          switch car.kind {
          case .commute(let c), .queued(let c): tint = c
          case .ambient, .pickup, .ferry: tint = cityRGB(0x9BADC0)
          }
          let gain = opacity * detail.opacity(height: h, seed: car.roadStyleHash)
          let body = field.sky.surface(tint, 1).color.opacity(gain)
          let glass = field.sky.surface(cityRGB(0x30404D), 1).color.opacity(gain)
          let p = detail.pitch, a = at.cityProjected
          let rect = CGRect(x: a.x - 1.5 * p, y: a.y - 1.5 * p, width: 3 * p, height: 1.5 * p)
          let entity = depth.entity(id, at, box: CityVoxelVehicles.depthBox(for: car), bounds: rect,
                                    visual: rect, hit: target, radius: 4)
          queue.enqueue(entity) { ink in
            ink.fill(Path(rect), with: .color(body), style: .init(antialiased: false))
            ink.fill(Path(CGRect(x: rect.minX + p, y: rect.minY, width: p, height: p)),
                     with: .color(glass), style: .init(antialiased: false))
          }
          if CityFrameProfiler.isEnabled { CityFrameProfiler.work.roadBodies += 1 }
          continue
        case .full: break
        }
      }
      if case .commute(let chasm) = role {
        guard chasm?.contains(at.cityFoot) != true else { continue }
        // Dispatch and commuter trucks share the same visible hull and depth pass.
        scene = depth.entity("car-\(car.id)", at, box: CityVoxelVehicles.depthBox(for: car), footOrder: true,
                             visual: IsoProjection.bounds(car), hit: .commuteCar(car.id))
      } else {
        let queued: Bool
        if case .ambient(let chasm) = role {
          guard !isCivicRoadPoint((at.x, at.y), chasm: chasm) else { continue }; queued = false
        } else { guard case .queued = car.kind else { continue }; queued = true }
        let bounds = IsoProjection.bounds(car)
        guard view.intersects(bounds) else { continue }
        let anchor = queued ? CityWorldAnchor(x: at.x, y: at.y, z: at.z + 0.5) : at
        scene = depth.entity(car.id, anchor, box: CityVoxelVehicles.depthBox(for: car), bounds: queued ? nil : bounds,
                             visual: queued && depth.sink != nil ? bounds : nil, hit: queued ? .queuedCar(car.id) : nil, radius: queued ? 4 : 0)
      }
      let lights = car.queueLights(night: night, at: date, still: reduceMotion)
      if CityFrameProfiler.isEnabled { CityFrameProfiler.work.roadBodies += 1 }
      painters.paint(&queue, scene, receiver: at.z > 0 ? CityBridgeArtwork.receiverID : nil, opacity: opacity) { painter, ink in
        painter.drawVehicle(context: &ink, car: car, headlightsOn: lights.headlights, hazardOn: lights.hazards)

      }
    } }
  func ferryVisualBounds(for ferry: CityVehicle) -> CGRect {
    CityVoxelWatercraft.ferryBox(center: ferry.worldPosition, angle: CityVoxelWatercraft.ferryAngle(ferry)).projectedBounds.cityInset(-1) }
  func drawFerryFX(context: inout CityInk, lantern: CGPoint, horn: Date?, celebration: Double, celebrationElapsed: TimeInterval?, date: Date) {
    func toot(_ progress: Double, _ intensity: Double, _ offset: CGFloat = 0) {
      let t = reduceMotion ? 0.3 : progress, source = CGPoint(x: lantern.x + offset, y: lantern.y - 4)
      var draw = context
      draw.opacity *= intensity
      for i in 0..<4 { let lag = max(0, t - Double(i) * 0.07), spread = 1.3 + lag * 3, p = CGPoint(x: source.x + Double(i - 1) * lag * 6, y: source.y - lag * 21)
        var steam = Path()
        CityPixelGrid.detail.addDisc(&steam, at: p, rx: spread, ry: spread, fringe: true)
        draw.fill(steam, with: .color(Color.white.opacity((0.46 - Double(i) * 0.07) * (1 - t))), style: FillStyle(antialiased: false)) }
      CityWeatherFX.drawHornSpark(context: &draw, at: source, progress: t) }
    if let manual = CityWorldSimulation.eventProgress(since: horn, duration: 1.2, at: date) { toot(manual, 1) }
    else if let age = celebrationElapsed, celebration > 0.12, (0..<1.25).contains(age) { if age < 0.8 { toot(age / 0.8, celebration) }
      if age >= 0.55 { toot((age - 0.55) / 0.7, celebration, 2.5) } }
} }
