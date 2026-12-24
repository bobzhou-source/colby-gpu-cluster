import CoreGraphics
import Foundation
import simd
struct Census: Sendable, Equatable {
  static let breakShare = 0.4, leisureShare = 0.5, queueParty = 1, strollShare = 0.08
  struct District: Sendable, Equatable {
    let residents, workers, curb: Int, busy: Double
    init(residents: Int, memory: Double, busy: Double) {
      self.residents = residents; self.busy = busy
      workers = memory > 0 ? max(1, Int((Double(residents) * memory).rounded())) : 0
      curb = Census.curb(workers, busy) }
    func leisure(_ day: Double) -> Int { Int((Double(residents - workers) * leisureShare * max(0, 1 - 64 * busy * busy * busy) * day).rounded()) } }
  static func curb(_ workers: Int, _ busy: Double) -> Int { let u = ((busy - 0.2) / 0.4).clamped(to: 0...1)
    return Int(Double(workers) * breakShare * u * u * (3 - 2 * u)) }
  static func shift(_ hour: Double) -> Double { let x = min(abs(hour - 8.5), abs(hour - 17.5)) / 0.75
    return max(0.15, 0.6 * exp(-x * x)) }
  var residents = 0, workers = 0, curb = 0, leisure = 0, queue = 0, couriers = 0, commuters = 0, campers = 0, strollers = 0, pairs = 0, scholars = 0
  var street: Int { curb + leisure + queue + couriers + commuters + campers + strollers + 2 * pairs + scholars }
  init(_ districts: some Sequence<District>, pending: Int, running: Int, failed: Int, day: Double, hour: Double) {
    for d in districts { residents += d.residents; workers += d.workers; curb += d.curb; leisure += d.leisure(day) }
    let h = Double(residents); queue = Self.queueParty * pending; couriers = (running + 1) / 2; campers = 2 * ((failed + 1) / 2)
    commuters = Int((0.12 * Self.shift(hour) * h).rounded()); strollers = Int((Self.strollShare * h * day).rounded())
    pairs = Int((0.02 * h * day).rounded()); scholars = Int((0.05 * h * day).rounded()) } }
struct CityAgentDrivers: Sendable, Equatable { var pedestrianUmbrellas = false, pedestrianHurryFactor = 1.0, pendingGPU = 0, pendingCPU = 0
  var ownJobPlotIDs: [String] = [], activePlotIDs: [String] = [], drainedPlotIDs: [String] = [], civicPlotIDs: [String] = [], celebrations: [String: Date] = [:]
  var arrivals: [String: Date] = [:], busyPlotIDs: [String] = [], events: [StampedWorldEvent] = []
  var eventSerial: Int = 0, reduceMotion: Bool = false, celebrationPulse = 0.0, ruinTiers: [String: RuinTier] = [:]
  var workerPace: [String: Double] = [:], roster = LaborLedger.Camps(), leisureIDs: [String]? = nil }
enum AgentArchetype: String, CaseIterable, Sendable { case own, researcher, scholar, courier, worker, visitor, corgi }
enum AgentState: String, CaseIterable, Sendable { case walk, umbrellaWalk, huddleWalk, hurry, idle, chat, work, wait, sit, cheer, repair
  case sprintPanic, cower, mutateBurst, shambleZombie, shamblePallid, carcosaTrance, studyInspect, workRepair, barkCorgi, climb }
enum CityMutationStrain: Sendable, Equatable { case outbreak, abyssal, pallid }
enum CityAgentEffect: Sendable, Equatable { case mutation(progress: Double, strain: CityMutationStrain) }
enum CityAgentActivity: Sendable, Equatable { case picnic, kite, dogWalk, ballGame, gardening, cafe, lunchBreak, worksQueue, scaffold, telemetry, watercraft }
struct CityActivityActor: Sendable { let kind: CityAgentActivity
  var foot: CityWorldAnchor, state: AgentState, heading: AgentHeading = .se, angle: Int? = nil
  var plotID: String? = nil, partnerID: String? = nil, jobID: String? = nil, emote: String? = nil, opacity = 1.0, reason: String
  var footprint: CGRect? = nil, afloat = false, scaffoldLift: CityRenderer.ScaffoldLift? = nil
  fileprivate var point: CGPoint { foot.cityFoot } }
struct CityActivityCitizen: Sendable { enum Choreography: Sendable { case fixed, orbit(phase: Double, lead: Double, spread: CGFloat), kite(phase: Double) }
  let id: String, role: AgentArchetype
  var pose: CityActivityActor, managedByLedger = false, motion: Choreography = .fixed
  func sample(time: TimeInterval, reduceMotion: Bool) -> CityActivityActor { var next = pose
    switch motion {
    case .fixed: break
    case let .orbit(phase, lead, spread):
      let r = CityRenderer.dogWalkOrbit, hz = 0.45 / (2 * Double.pi)
      let x = Motion.wave(time, hz: hz, phase: phase + lead + .pi / 2), y = Motion.wave(time, hz: hz, phase: phase + lead)
      next.foot = .init(x: pose.foot.x + x * r.width * spread, y: pose.foot.y + y * r.height * spread, z: pose.foot.z)
      let tangent = CGVector(dx: -r.width * y, dy: r.height * x)
      (next.heading, next.angle) = (.from(dx: tangent.dx, dy: tangent.dy), CityVehicleHeading(direction: tangent).angle)
    case let .kite(phase): if !reduceMotion, Motion.wave(time, hz: 0.9 / (2 * .pi), phase: phase) > 0.75 { next.state = .cheer } }
    return next } }
enum AgentHeading: String, CaseIterable, Sendable { case se, sw, ne, nw
  static func from(dx: CGFloat, dy: CGFloat) -> AgentHeading { if abs(dx) < 0.000_001, abs(dy) < 0.000_001 { return .se }
    return abs(dx) >= abs(dy) ? (dx >= 0 ? .se : .nw) : (dy >= 0 ? .sw : .ne) } }
struct CityAgentFrame: Sendable, Equatable { let id: String, archetype: AgentArchetype, state: AgentState, heading: AgentHeading
  var x, y, z: CGFloat
  let appearanceSeed: Int, reasonText: String, carriesLantern: Bool, emote, plotID: String?
  let animationPhase: Double, speed: CGFloat, partnerID: String?, seatedCamper: Bool, pendingJobID: String?
  var effect: CityAgentEffect? = nil, activity: CityAgentActivity? = nil, angle: Int? = nil, opacity = 1.0
  var leisureVisit = false, shelteredIndoors = false, afloat = false, scaffoldLift: CityRenderer.ScaffoldLift? = nil, workPace = 1.0, strain: CityMutationStrain?
  var duty: CityResponse? = nil, aim: CityWorldAnchor? = nil, infectionOrigin: String? = nil, travelled: CGFloat = 0, gaitPhase: Double? = nil
  enum Remains: Int, Sendable { case fresh, withered, ash, carried }
  var hazmat = false, elevatedAim = false, tilt: Float? = nil, wallFace: UInt8? = nil, remains: Remains? = nil
  var laborTeam: UInt8 = 0, laborCarry: UInt8 = 0, lifeAge = -1.0
  var fatigue: Float = 0, standby = false, gaitStrength: CGFloat? = nil, care: CityActorDress? = nil }
enum CityAgentReaction: Sendable { case cheer, corgiLeap }
struct CityTelemetryFrontage: Equatable, Sendable {
  let staging, worker: CityWorldAnchor, workerRun: CGFloat, stationaryCourier: CityWorldAnchor?, stanchions: CityWorldAnchor?, tangent: CGVector }
extension CityPlacementResolver {
  private static let civicBlockers = WorldSpace.Statics.TagTable(CityPathGraph.hardTags.subtracting([.terrain]))
  private static let siteBlockers = WorldSpace.Statics.TagTable(CityPathGraph.hardTags)
  static func cafeSeating(for shop: ShopSpec) -> (table: CGPoint, patrons: [CGPoint]) {
    let x = shop.facingX, table = CGPoint(x: shop.x + (x ? 0 : 0.9), y: shop.y + (x ? 0.9 : 0))
    return (table, [-cafeSeatAxis, cafeSeatAxis].map { CGPoint(x: table.x + (x ? $0 : 0), y: table.y + (x ? 0 : $0)) }) }
  static let cafeTableHalf: CGFloat = 0.24, cafePatronHalf: CGFloat = 0.2, cafeSeatAxis: CGFloat = cafeTableHalf + cafePatronHalf
  static func telemetryFrontage(for plot: CityPlot, scape: CityScape, occupancy: WorldSpace.Statics) -> CityTelemetryFrontage? {
    let slab = plot.footprint, x = slab.midX
    if !plot.isCivic {
      for road in scape.roadNetwork.segments where road.layer == .city && road.isHorizontal && road.range.contains(x) {
        let gap = road.a.y - road.half - slab.maxY
        guard gap >= 0, gap <= road.half * 2 else { continue }
        let passage = CGRect(x: x - 0.5, y: slab.maxY + 0.01, width: 1, height: max(0, gap - 0.02))
        if occupancy.isClear(rect: passage, blockedBy: [.plot, .river, .building]), let site = resolveFrontage(plot, scape, occupancy, road) { return site }
      } }
    return resolveFrontage(plot, scape, occupancy, nil) }
  private static func resolveFrontage(_ plot: CityPlot, _ scape: CityScape, _ occupancy: WorldSpace.Statics, _ front: CityRoadNetwork.Segment?) -> CityTelemetryFrontage? {
    let civic = plot.isCivic, curb: CGPoint, normal: CGVector, slab = plot.footprint
    if civic || front != nil { curb = .init(x: slab.midX, y: front.map { $0.a.y - $0.half } ?? slab.maxY)
      normal = .init(dx: 0, dy: -1) } else { guard let path = scape.entryPath(for: plot.id), path.count >= 2, let end = path.last else { return nil }
      let road = CGPoint(city: path[path.count - 2]), endPoint = CGPoint(city: end)
      guard road != endPoint else { return nil }
      (curb, normal) = (endPoint, road.cityUnit(to: endPoint)) }
    let nx = normal.dx, ny = normal.dy, tangent = CGVector(dx: ny, dy: -nx), podium = slab.cityInset(slabEdgeInset)
    let edge = nx > 0 ? plot.x : nx < 0 ? -plot.x - plot.w : ny > 0 ? plot.y : -plot.y - plot.d
    let setback = edge - curb.x * nx - curb.y * ny, blockers = civic ? civicBlockers : siteBlockers
    let masses = civic ? (plot.civicArchetype.halls + [plot.civicArchetype.silo]).map { $0.footprint.offsetBy(dx: plot.x, dy: plot.y) } : []
    func site(_ along: CGFloat, _ across: CGFloat, _ radius: CGFloat) -> CityWorldAnchor? {
      let p = curb.cityShift(tangent, along).cityShift(normal, across), rect = p.citySquare(radius)
      guard podium.contains(rect), occupancy.isClear(rect, against: blockers), !masses.contains(where: rect.intersects) else { return nil }
      return .init(x: p.x, y: p.y, z: civic ? CivicArchetype.slabHeight : slabZ) }
    var firstClear: CityTelemetryFrontage?
    let reach = (nx == 0 ? plot.w : plot.d) / 2 - slabEdgeInset - 0.49
    for distance: CGFloat in [-2.2, 2.2, -3.5, 3.5, -4.8, 4.8, -1.55, 1.55, -6.1, 6.1, -7.4, 7.4, -8.7, 8.7, -10, 10] where abs(distance) <= reach {
      for inset: CGFloat in [0.94, 1.44, 2.05] { let across = setback + inset
        guard let staging = site(distance, across, 0.49) else { continue }
        let sign: CGFloat = distance < 0 ? -1 : 1, workerDistance = distance - sign * 1.34, movingWorker = site(workerDistance, across, 0.47)
        guard let worker = movingWorker ?? site(workerDistance, across, 0.20) ?? site(distance + sign * 0.96, across, 0.20) else { continue }
        let workerRun: CGFloat = movingWorker == nil ? 0 : 0.28
        func postPair(_ x: CGFloat) -> CityWorldAnchor? { site(x, across, 0.44).flatMap {
          $0.cityFoot.cityDistance(worker.cityFoot) >= 0.64 + workerRun ? $0 : nil } }
        let posts = postPair(-distance) ?? postPair(distance + sign * 1.20)
        func courier() -> CityWorldAnchor? { [CGFloat(0), 0.55, 1.1, 1.65, -0.55].cityFirst { inward in
          [CGFloat(-0.72), 0.72, -1.18, 1.18, -1.72, 1.72].cityFirst { shift in
            guard let p = site(workerDistance + shift, across + inward, 0.2) else { return nil }
            func gap(_ q: CityWorldAnchor) -> CGFloat { p.cityFoot.cityDistance(q.cityFoot) }
            return gap(worker) >= 0.64 && gap(staging) >= 1.02 && (posts.map(gap) ?? 1) >= 0.69 ? p : nil } } }
        let partner = movingWorker == nil ? courier() : nil, hasPair = movingWorker != nil || partner != nil
        let frontage = CityTelemetryFrontage(staging: staging, worker: worker, workerRun: workerRun, stationaryCourier: partner, stanchions: posts, tangent: tangent)
        if posts != nil, hasPair { return frontage }
        if firstClear == nil || (hasPair && firstClear?.workerRun == 0 && firstClear?.stationaryCourier == nil) { firstClear = frontage } } }
    return firstClear } }
struct CrowdLOD: Sendable, Equatable {
  private var viewport = CGRect.infinite, style = CityDetail.Style.full
  private var quiet = 0.0, scale: CGFloat = 0, damped = false
  mutating func update(_ camera: CityCamera, _ size: CGSize, display: CGFloat, dt: Double) {
    let view = CityBaseLayerPolicy.visibleProjectedRect(camera: camera, viewport: size)
    let bounds = view.cityCorners.reduce(CGRect.null) { r, p in let q = IsoProjection.unproject(p)
      return r.union(CGRect(x: q.x, y: q.y, width: 0, height: 0)) }
    guard bounds.width > 0 else { return }
    let next = bounds.insetBy(dx: -0.18 * bounds.width, dy: -0.18 * bounds.height)
    if dt > 0 && scale > 0 { let panVelocity = next.cityCenter.cityDistance(viewport.cityCenter) / (hypot(bounds.width, bounds.height) * dt)
      let zoomRate = abs(log(camera.scale / scale)) / dt
      quiet = panVelocity < 0.5 && zoomRate < 0.4 ? quiet + dt : 0
      damped = panVelocity > 1.5 || zoomRate > 1.2 || damped && quiet < 0.15 }
    viewport = next
    scale = camera.scale
    style = CityDetail(scale: scale, display: display).person
  }
  func stride(at p: CGPoint, hot: Bool) -> UInt8 {
    if hot || style == .full && !damped && viewport.contains(p) { return 1 }
    if style == .hidden { return 4 }
    return viewport.contains(p) || style == .full && viewport.cityDistance(to: p) < viewport.width ? 2 : 4
  }
}
// Steering owns both the aimed course and the last planted stride. Side-steps
// can go around someone, but cannot instantly turn into a backwards walk.
// To double back, brake, look around and pivot on the planted foot first.
struct CityCourse: Sendable {
  private var axis = SIMD2<Float>.zero, last = SIMD2<Float>.zero
  private var planted = -Double.infinity
  private static let yawRate = Float.pi / 4
  private(set) var facing: SIMD2<Float> = .zero
  private var pivot: SIMD2<Float> = .zero
  private var bend, previousBend: SIMD2<Float>?
  private var retracing: SIMD2<Float>?
  mutating func newAssignment() { bend = nil; previousBend = nil; retracing = nil }
  var turning: Bool { pivot != .zero }
  func backsUp(_ v: SIMD3<Float>) -> Bool {
    let d = SIMD2(v.x, v.y)
    return min(simd_dot(axis, d), simd_dot(last, d)) < -0.25 * simd_length(d)
  }
  mutating func turn(at time: Double) -> Bool {
    guard turning else { return false }
    let sweep = Float(time - planted) * Self.yawRate
    if sweep >= abs(pivot.y) {
      pivot = .zero
      return false
    }
    let angle = pivot.x + copysign(sweep, pivot.y)
    facing = .init(cos(angle), sin(angle))
    return true
  }

  mutating func plant(_ d: SIMD3<Float>, at time: Double, yielding: Bool,
                      from foot: SIMD3<Float> = .zero, radius: Float = 0) -> Bool {
    if !yielding { pivot = .zero; newAssignment() }
    let v = SIMD2(d.x, d.y), size = simd_length(v)
    guard size > 0.001 else { return true }
    let desired = v / size, sweep = Float(time - planted) * Self.yawRate
    let here = SIMD2(foot.x, foot.y)
    let dot = min(simd_dot(desired, axis), simd_dot(desired, last))
    if yielding {
      // Two forced about-faces can put the foot back at the entrance to
      // the same blocked corridor. Wait for clearance or take another exit;
      // a fresh assignment or an emergency can legitimately retrace it.
      if let retracing {
        // Clearance that has not come after two long looks round will not come.
        if simd_dot(desired, retracing) > 0.5, sweep < 4 * .pi { return false }
        newAssignment()
      }
      if dot < -0.25 {
        if let bend, let previousBend, simd_distance(here, previousBend) < 4 * radius,
           simd_dot(desired, bend - here) > simd_distance(here, bend) * 0.5 {
          retracing = desired
          return false
        }
        let from = simd_dot(desired, axis) < simd_dot(desired, last) ? axis : last
        let delta = atan2(from.x * desired.y - from.y * desired.x, dot)
        if abs(delta) > sweep {
          pivot = .init(atan2(from.y, from.x), delta)
          _ = turn(at: time)
          return false
        }
        previousBend = bend; bend = here
      }
    }
    // A small corrective step is not a new course. Keep momentum through
    // bends so two consecutive quarter-turns cannot hide a U-turn.
    if sweep >= .pi || !yielding || simd_dot(axis, desired) < -0.25 { axis = desired }
    else { axis = simd_normalize(axis + desired * min(size, 0.25)) }
    (planted, last, facing) = (time, desired, desired)
    return true
  }
}

// A graph hop, a steering vector and a combat aim are not trips. An outing
// cannot displace another trip; an assignment or safety order can.
struct CityIntent<Place: Equatable & Sendable>: Sendable {
  enum Request { case outing, scheduled, emergency }
  // A booked service (a berth or incident cell) needs no personal history
  // or RNG. It shares the same write boundary as a self-directed journey.
  struct Order: Sendable {
    private var assigned: Place?
    var destination: Place? { assigned }
    init(_ place: Place? = nil) { assigned = place }
    mutating func assign(_ place: Place?) { assigned = place }
    mutating func cancel() { assigned = nil }
  }
  private var order = Order()
  var destination: Place? { order.destination }
  private var previous, last: Place?
  private var random = SplitMix64(state: 0)
  private var seeded = false
  private var ready = -Double.infinity

  mutating func draw(seed: UInt64) -> Double {
    if !seeded { random.state = SplitMix64.mix(seed); seeded = true }
    return Double(random.next() >> 11) * 0x1p-53
  }
  mutating func rest(seed: UInt64) -> Double { 15 + 45 * draw(seed: seed) }
  func recent(_ place: Place) -> Bool { place == last || place == previous }
  func nearRecent(_ close: (Place) -> Bool) -> Bool {
    last.map(close) == true || previous.map(close) == true
  }
  @discardableResult mutating func request(_ place: Place, _ kind: Request, at now: Double = 0) -> Bool {
    if destination == place { return true }
    if kind == .outing && (destination != nil || recent(place) || now < ready) { return false }
    order.assign(place)
    return true
  }
  mutating func finish(reached: Place? = nil, at now: Double = 0, dwell: Double = 0) {
    if let place = reached ?? destination, place != last { previous = last; last = place }
    order.cancel()
    ready = now + dwell
  }
  func available(at now: Double) -> Bool { destination == nil && now >= ready }
  mutating func cancel() { order.cancel() }
}

/// World-space poses for every small creature. The camera has no role in
/// choosing a startle source, a perch or a flight path. Build once per
/// published world beat; every render tier reads that same instant.
struct CityWildlife: Sendable {
  private typealias Intent = CityIntent<CGPoint>
  struct Bird: Sendable, Equatable {
    let x, y, z, heading: CGFloat
    let beat: Int
    var opacity = 1.0
  }
  struct Takeoff: Sendable {
    let layout: UUID, start: Date, trees: [Tree]
    init(layout: UUID, start: Date, near source: CGPoint, woods: [Tree]) {
      self.layout = layout
      self.start = start
      var flushingTrees = [Tree]()
      for _ in 0..<3 { var choice: Tree?, closest: CGFloat = 58 * 58
        for tree in woods { let dx = tree.x - source.x, dy = tree.y - source.y, distance = dx * dx + dy * dy
          if distance < closest, !flushingTrees.contains(where: { hypot($0.x - tree.x, $0.y - tree.y) < 4 }) { (closest, choice) = (distance, tree) } }
        guard let choice else { break }
        flushingTrees.append(choice) }
      trees = flushingTrees
    }
  }
  struct Duck: Sendable, Equatable {
    let center, ahead, behind: CGPoint
    let run, bob: CGFloat
    var z = CityWaterline.surfaceZ
  }
  struct Insect: Sendable { let x, y, z, spread: CGFloat }
  struct Mote: Sendable { let x, y, z: CGFloat, bright: Bool }
  var flock: [Bird] = []
  var flushed: [(tree: Int, ordinal: Int, pose: Bird)] = []
  var gulls: [Bird] = [], shoulders: [Bird] = [], swifts: [Bird] = [], ducks: [Duck] = []
  var butterflies: [Insect] = [], fireflies: [Insect] = [], motes: [Mote] = []
  var butterflyLight = 0.0, fireflyLight = 0.0

  init() {}
  init(_ d: CityWorldDirectives, policy: CityWorldPolicy, paths: CitySceneStaticPaths, date: Date, still: Bool,
       riverTempo: Double, takeoff: inout Takeoff?) {
    let time = still ? 0 : d.world.beat, sources = d.panicSources, elapsed = still ? nil : d.panicElapsed
    flock = Intent.flock(in: paths.groundWorldBounds, at: time, still: still, active: policy.birdsActive, alarm: elapsed, sources: sources)
    swim(seconds: time * riverTempo, riverAvoidance: d.hazards.current, panicSources: sources, elapsed: elapsed, still: still, canyon: paths.canyon)
    if !policy.wet, let fairy = d.fantasy.fairy { grove(fairy.center, glow: fairy.glow, night: policy.night, time: time) }
    if let dragon = d.fantasy.dragon, dragon.opacity > 0.02 { escort(dragon, time: time) }
    let f = d.fantasy.golem, perch = f.location ?? f.center
    let startle = Intent.panicWave(elapsed: elapsed, duration: 5)
    let panic = startle > 0 ? Intent.wildlifePanic(at: perch, sources: sources, radius: 100) : nil
    let flight = startle * (panic?.strength ?? 0)
    let birds = f.ward > 0 && policy.golemBirds && flight > 0 ? 2 : f.birds
    for i in 0..<birds {
      if let panic, flight > 0 {
        let heading = panic.heading + (i == 0 ? -0.36 : 0.36), distance = flight * (10 + 2 * CGFloat(i))
        shoulders.append(.init(x: cos(heading) * distance, y: sin(heading) * distance, z: flight * 7,
                               heading: heading, beat: (Int(time * 11) + i) & 3))
      } else {
        let peck = !still && Int(time * 1.3 + Double(i) * 1.7) % 5 == 0
        shoulders.append(.init(x: 0, y: 0, z: 0, heading: 0, beat: peck ? 1 : 0))
      }
    }
    guard let elapsed, elapsed >= 0, let source = sources.first else { takeoff = nil; return }
    if elapsed < 2.6 {
      let start = date - elapsed
      if takeoff?.layout != paths.agentLayoutID || takeoff?.start != start {
        takeoff = Takeoff(layout: paths.agentLayoutID, start: start, near: source, woods: paths.forest)
      }
      if let takeoff { flush(takeoff.trees, near: source, seconds: elapsed, paths: paths) }
    }
    let range = CityScape.riverLagoonRange, lagoon = CityScape.riverPoint((range.lowerBound + range.upperBound) / 2, lateral: 0)
    let site = d.fantasy.cthulhu?.water ?? CGPoint(x: lagoon.x, y: lagoon.y), flightTime = 7.5
    guard elapsed < flightTime, let panic = Intent.wildlifePanic(at: site, sources: sources, radius: 95) else { return }
    let origin = CityFantasyLayout.riverCoordinates(site).s
    for index in 0..<7 { let age = elapsed - Double(index) * 0.115
      guard age > 0 else { continue }
      let s = origin + CGFloat(index - 3) * 0.009, shore = CityScape.riverHalfWidth(s) + CityScape.riverLagoonBulge(s)
      let start = CityScape.riverPoint(s, lateral: shore + 0.15 * CGFloat(index % 3)), heading = panic.heading + CGFloat(index - 3) * 0.2
      let speed = (1.65 + 0.22 * CGFloat(index % 3)) * (0.65 + 0.55 * panic.strength), vx = cos(heading) * speed, vy = sin(heading) * speed
      let x = start.x + vx * CGFloat(age), y = start.y + vy * CGFloat(age), z = CGFloat(0.25 + 6.5 * (1 - exp(-age * 0.64)) + age * 0.55)
      gulls.append(.init(x: x, y: y, z: z, heading: heading, beat: Int(age * 8 + Double(index)) & 3,
                         opacity: min(1, age * 4, (flightTime - elapsed) * 0.8)))
    }
  }
  private mutating func flush(_ trees: [Tree], near source: CGPoint, seconds: Double, paths: CitySceneStaticPaths) {
    for (treeIndex, tree) in trees.enumerated() {
      let dx = tree.x - source.x, dy = tree.y - source.y, heading = atan2(dy, dx), canopy = paths.forestSurfaceZ(tree) + CityVoxelTree.model(for: tree).height(tree) * 0.89
      for bird in 0..<2 { let elapsed = seconds - Double(treeIndex) * 0.15 - Double(bird) * 0.18
        guard elapsed >= 0, elapsed < 2.05 else { continue }
        let u = CGFloat(elapsed / 2.05), spread = CGFloat(treeIndex) * 0.18 + (bird == 0 ? -0.44 : 0.50), angle = heading + spread, distance = 0.7 + u * (12 + CGFloat(bird * 3))
        let x = tree.x + cos(angle) * distance, y = tree.y + sin(angle) * distance, z = canopy + (1 - (1 - u) * (1 - u)) * (8 + CGFloat(bird) * 2)
        let beat = (Int(elapsed * 12) + bird + treeIndex) & 3
        flushed.append((treeIndex, bird, .init(x: x, y: y, z: z, heading: angle, beat: beat,
                                             opacity: min(1, elapsed * 10, (2.05 - elapsed) * 3))))
      }
    }
  }
  private mutating func escort(_ dragon: CityFantasyFrame.Dragon, time: Double) {
    let swiftCount = 5, forward = cos(dragon.heading), right = sin(dragon.heading)
    swifts.reserveCapacity(swiftCount)
    for index in 0..<swiftCount {
      let clock = CGFloat(time), omega = 0.64 + 0.055 * CGFloat(index % 3), theta = clock * omega + CGFloat(index) * 2 * .pi / CGFloat(swiftCount)
      let c = cos(theta), s = sin(theta)
      let localX = -6.4 + 9.2 * c, localY = 14.8 * s, x = dragon.x + localX * forward - localY * right, y = dragon.y + localX * right + localY * forward
      let z = dragon.z - 3.5 + 1.2 * cos(theta + 0.7), heading = dragon.heading + atan2(14.8 * c, 3.2 / omega - 9.2 * s), beat = Int(((clock * 3.8 + CGFloat(index) * 0.57) * 4).rounded(.down)) & 3
      swifts.append(.init(x: x, y: y, z: z, heading: heading, beat: beat))
    }
    motes.reserveCapacity(22)
    for i in 0..<22 {
      let slot = time * 0.48 + Double(i) / 22, u = CGFloat(slot - floor(slot)), x = -1.6 - 11.4 * u
      let y = CGFloat(i % 2 == 0 ? 1 : -1) * (1.3 + 4.0 * u) + sin(CGFloat(i) * 2.4 + u * 5) * 1.7, z = dragon.z + 1.8 - 4.4 * u + 1.2 * cos(CGFloat(i) * 1.7 + u * 4)
      motes.append(.init(x: dragon.x + forward * x - right * y, y: dragon.y + right * x + forward * y,
                         z: z, bright: i.isMultiple(of: 4) && u < 0.68))
    }
  }
  private mutating func grove(_ center: CGPoint, glow: Double, night: Double, time: Double) {
    guard glow > 0 else { return }
    let t = max(0, min(1, (night - 0.30) / 0.40)), dusk = t * t * (3 - 2 * t), level = 0.52 + 0.48 * sqrt(glow), activity = (butterflies: level * (1 - dusk), fireflies: level * dusk)
    guard activity.butterflies > 0.02 || activity.fireflies > 0.02 else { return }
    let clock = CGFloat(time)
    if activity.butterflies > 0.02 {
      butterflyLight = activity.butterflies
      butterflies.reserveCapacity(5)
      for i in 0..<5 {
        let seed = CGFloat(i), a = seed * 2.4 + clock * (i.isMultiple(of: 2) ? 0.82 : -0.63), r = 0.64 + 0.30 * sin(seed * 1.8 + clock * 1.1)
        let z = 0.62 + 0.32 * cos(clock * 1.7 + seed * 2.7)
        butterflies.append(.init(x: center.x + r * cos(a), y: center.y + r * sin(a), z: z,
                                 spread: 1.2 + 3.2 * abs(sin(clock * 16 + seed))))
      }
    }
    if activity.fireflies > 0.02 {
      fireflyLight = activity.fireflies
      fireflies.reserveCapacity(10)
      for i in 0..<10 {
        let seed = CGFloat(i), a = seed * 2.4 + clock * 0.43, r = 0.66 + 0.40 * sin(clock * 0.73 + seed * 1.8)
        let z = 0.43 + 0.40 * (0.5 + 0.5 * sin(clock * 0.91 + seed))
        fireflies.append(.init(x: center.x + r * cos(a), y: center.y + r * sin(a), z: z,
                               spread: sin(clock * 3.6 + seed * 2.3) > 0 ? 1 : 0))
      }
    }
  }
  private static let riverDuckCount = 3
  private static let riverDuckLaneFractions = (0..<riverDuckCount).map { duck in let hash = UInt(bitPattern: cityStableByteHash("river-duck-\(duck)"))
    return CGFloat((hash >> 6) % 81) / 81 - 0.5 }
  private static func duckStation(_ duck: Int, seconds: Double, avoidance: WorldSpace.Hazards.Current?) -> CGFloat { let phase = CGFloat(Motion.cycle(Double(duck) / 3 + seconds * 0.004, period: 1))
    return avoidance?.duckStation(phase) ?? phase }
  /// There and back between the head of the river and open bay; without a bay, the river is all there is.
  private static func duckPosition(_ duck: Int, station: CGFloat, avoidance: WorldSpace.Hazards.Current?, way: CityWaterway?) -> CGPoint {
    guard let way, way.length > 0 else { return duckPosition(duck, station: station, avoidance: avoidance) }
    let l = (1 - abs(2 * station - 1)) * way.length, a = way.point(l), b = way.point(l + 1), p = a.cityShift(a.cityUnit(to: b).cityNormal, riverDuckLaneFractions[duck] * 5)
    return avoidance?.position(p, bankClearance: 1.5) ?? p }
  private static func riverDuckLateral(_ duck: Int, s: CGFloat) -> CGFloat { CityRiverLife.openLane(s, riverDuckLaneFractions[duck] * (CityScape.riverHalfWidth(s) - 2)) }
  private static func duckPosition(_ duck: Int, station: CGFloat, avoidance: WorldSpace.Hazards.Current?) -> CGPoint { let lateral = riverDuckLateral(duck, s: station)
    if let avoidance { return avoidance.position(station: station, lateral: lateral, bankClearance: 1.5) }
    let p = CityScape.riverPoint(station, lateral: lateral)
    return CGPoint(x: p.x, y: p.y) }
  private mutating func swim(seconds: Double, riverAvoidance: WorldSpace.Hazards.Current?, panicSources: [CGPoint],
                             elapsed: Double?, still: Bool, canyon: CanyonTerrain?) {
    let startle = Intent.panicWave(elapsed: elapsed, duration: 4.5)
    ducks.reserveCapacity(Self.riverDuckCount)
    for duck in 0..<Self.riverDuckCount {
      let idleStation = canyon == nil ? Self.duckStation(duck, seconds: seconds, avoidance: riverAvoidance) : Self.duckStation(duck, seconds: seconds * 0.3, avoidance: nil)
      func waterPoint(_ station: CGFloat) -> CGPoint { Self.duckPosition(duck, station: station, avoidance: riverAvoidance, way: canyon?.waterway) }
      let idle = waterPoint(idleStation), panic = startle > 0 ? Intent.wildlifePanic(at: idle, sources: panicSources, radius: 86) : nil
      var run: CGFloat = 0, direction: CGFloat = 1, s = idleStation
      if let panic {
        let next = waterPoint(min(1, idleStation + 0.01)), previous = waterPoint(max(0, idleStation - 0.01)), along = (next.x - previous.x) * cos(panic.heading) + (next.y - previous.y) * sin(panic.heading)
        (direction, run) = (along < 0 ? -1 : 1, startle * panic.strength)
        s = min(1, max(0, idleStation + direction * run * 0.035)) }
      let world = panic == nil ? idle : waterPoint(s)
      let bob = still ? 0 : CGFloat(sin(seconds * 3.2 + Double(duck) * 1.9)) * (0.012 + run * 0.012)
      ducks.append(.init(center: world, ahead: waterPoint(min(1, max(0, s + direction * 0.01))),
                         behind: waterPoint(min(1, max(0, s - direction * 0.01))), run: run, bob: bob, z: canyon?.waterline(at: world) ?? CityWaterline.surfaceZ))
    }
  }
}

extension CityIntent where Place == CGPoint {

  static func flock(in bounds: CGRect, at time: Double, still: Bool, active: Bool,
                    alarm: TimeInterval?, sources: [CGPoint]) -> [CityWildlife.Bird] {
    guard active else { return [] }
    let u = still ? 0.35 : Motion.cycle(time, period: 45) / 45
    let line = 24 + 24 * sin(u * .pi)
    let wave = still ? 0 : panicWave(elapsed: alarm, duration: 4)
    return [0.0, 1, -1, 2, -2].enumerated().map { index, side in
      let x = bounds.minX + (u - 2.2 * abs(side) / 200) * bounds.width
      let y = bounds.minY + (line + 1.6 * side) / 48 * bounds.height
      let panic = wave > 0 ? wildlifePanic(at: .init(x: x, y: y), sources: sources, radius: 115) : nil
      let kick = wave * (panic?.strength ?? 0)
      let heading = panic.map { $0.heading + (CGFloat(index) - 2) * 0.21 } ?? 0
      let flap = still ? 0 : time * 6 + abs(side) + Double(kick) * 2
      return CityWildlife.Bird(x: x + cos(heading) * kick * 13, y: y + sin(heading) * kick * 13,
                    z: 15 - 0.3 * abs(side) + kick * (4 + CGFloat(index % 3)), heading: heading,
                    beat: Int(floor(flap * (2 / Double.pi))) & 3)
    }
  }

  struct WildlifePanic { let heading: CGFloat, strength: CGFloat }
  static func wildlifePanic(at point: CGPoint, sources: [CGPoint], radius: CGFloat) -> WildlifePanic? {
    var nearest = radius * radius, heading: CGFloat?
    for source in sources {
      let dx = point.x - source.x, dy = point.y - source.y, squared = dx * dx + dy * dy
      guard squared < nearest else { continue }
      (nearest, heading) = (squared, atan2(dy, dx))
    }
    return heading.map { .init(heading: $0, strength: 1 - nearest.squareRoot() / radius) }
  }
  static func panicWave(elapsed: TimeInterval?, duration: TimeInterval) -> CGFloat {
    guard let elapsed, elapsed >= 0, elapsed < duration else { return 0 }
    return CGFloat(min(1, elapsed * 5, (duration - elapsed) / (duration * 0.60)))
  }

  // A visibility graph at the scale of a giant. Places are dry shoulders
  // outside the occupied blocks; an edge must admit the *whole* stride.
  // Sample once on departure, not one unbounded field search per display.
  mutating func excursion(from p: CGPoint, along heading: CGVector?, at now: Double,
                          in field: WorldField, motion: Locomotion, seed: UInt64) -> CGPoint? {
    guard available(at: now) else { return nil }
    let r = CityScale.kaijuRadius
    let stride = max(1, Int((r / field.cell).rounded()))
    let bounds = field.groundBounds, width = bounds.width, depth = bounds.height
    let interior = bounds.cityInset(r)
    let reach = min(max(width, depth), 12 * r)
    func open(_ q: CGPoint) -> Bool {
      func obstructs(_ b: borrowing Locomotion.Body) -> Bool {
        guard b.surface == .ground, !b.winching, abs(b.p.z) < 2 else { return false }
        let center = CGPoint(city: b.p), gap = r + CGFloat(b.kind.trait.radius) + Locomotion.giantClearance
        return cityPointSegmentDistance(center, p, q) < min(gap, center.cityDistance(p))
      }
      if motion.table.street.indices.contains(where: { obstructs(motion.table.street[$0]) }) ||
         motion.table.active.indices.contains(where: { obstructs(motion.table.active[$0]) }) { return false }
      return true
    }
    let minLeg = min(5 * r, min(width, depth) / 3)
    // A curb or an occupied apron can hide every long sight line. A shorter
    // shoulder connector is useful only when it opens the way around it.
    let connector = min(minLeg, r * 1.25)
    let pitch = min(stride, max(1, min(field.w, field.h) / 6))
    let start = Int(draw(seed: seed) * Double(pitch))
    var choice: CGPoint?, best = -CGFloat.infinity
    func scan(from start: Int, by pitch: Int, historyRadius: CGFloat) {
      for y in Swift.stride(from: start, to: field.h, by: pitch) {
        for x in Swift.stride(from: start, to: field.w, by: pitch) {
          let i = y * field.w + x, q = field.center(i), d = p.cityDistance(q)
          guard d >= connector, d <= reach, interior.contains(q), field.clearance(i) >= r,
                field.walkerDepth(q) < 0.5, !nearRecent({ $0.cityDistance(q) < historyRadius }) else { continue }
          let forward = heading?.dot(p.cityUnit(to: q)) ?? 0
          let edge = min(q.x - interior.minX, interior.maxX - q.x, q.y - interior.minY, interior.maxY - q.y)
          let shoulder = 1 - min(1, edge / r)
          let score = d / reach + 0.5 * draw(seed: seed) - abs(forward - 0.25) + 0.8 * shoulder
            - (d < minLeg ? 2 : 0) - (forward < -0.75 ? 3 : 0)
          guard score > best, motion.kaijuWalkable(from: p, to: q, field: field), open(q) else { continue }
          let n = Int(ceil(2 * d / field.cell)), delta = p.cityUnit(to: q)
          guard (1...n).allSatisfy({ k in
            let a = p.cityShift(delta, d * CGFloat(k) / CGFloat(n))
            guard let j = field.index(a) else { return false }
            return field.clearance(j) >= r && field.islandOrd[Int(field.plot[j])] == false
          }) else { continue }
          (choice, best) = (q, score)
        }
      }
    }
    scan(from: start, by: pitch, historyRadius: minLeg * 0.5)
    // A crowd can narrow a shoulder to one body length. Search all cells
    // before waiting; keep both past stops excluded, but don't exclude the
    // entire shoulder just because the current foot is the last stop.
    if choice == nil { scan(from: 0, by: 1, historyRadius: connector) }
    guard let choice else {
      finish(at: now, dwell: rest(seed: seed))
      return nil
    }
    request(choice, .outing, at: now)
    return choice
  }
}

final class CityAgentSystem { private typealias Node = CityPathGraph.Node
  var worldSeed: UInt64 = 0
  private typealias Plot = (label: String, bounds: CGRect, civic: Bool, built: Bool, capacity: SiteCapacity)
  private typealias WatchPost = (node: Int, foot: CGPoint)
  private enum Job: Equatable { case hub(Int), courier(Int), promenade(Circuit, Int), jog(Int, Int), portVisitor(Int), ferryArrival(String)
    case deck(Int, Int)
    case camp(Int, CGPoint?)
    case social(String, Int), dispatched(String, String), crewBreak(String), crewExit(String, Int, CGPoint), activity, courtier(Int)
    case relay(Int, Int, String, String)
    case market(ErrandMarket.Venue, Int, String?, AgentState, String), wandering(Int) }
  private struct Stop {
    enum Use: String { case home = "Back at home", work = "Visiting the works", shop = "Browsing the shops", plaza = "Visiting the neighbourhood square",
      park = "Resting in the park", transit = "Checking departures", quay = "Watching the boats" }
    let node: Int, use: Use, capacity: Double
  }
  private final class PublicAccess {
    let stops: [Stop]
    var load: [Float], tick = -1
    init(_ stops: [Stop], count: Int) {
      self.stops = stops; load = Array(repeating: 0, count: count)
    }
    func claim(_ a: Agent) {
      if let i = a.node, i < load.count { load[i] += a.moving ? 1 : 4 }
      if let j = a.walk.next, j < load.count { load[j] += 1 }
      for v in a.walk.nodes where v < load.count { load[v] += 0.25 }
    }
    func update(_ step: Int, _ people: [Agent], count: Int) {
      guard step != tick || load.count != count else { return }
      tick = step
      if load.count == count { load.withUnsafeMutableBufferPointer { $0.update(repeating: 0) } }
      else { load = Array(repeating: 0, count: count) }
      for a in people where a.onStreet { claim(a) }
    }
  }
  private let publicStops: PublicAccess
  private enum Circuit: String { case plaza = "Strolling through the plaza", street = "Strolling the sidewalks"
    case park = "Patrolling parks and campfires", district = "Taking a walk between jobs" }
  private struct Arrival { var reason = "", state: AgentState = .idle, dwell: TimeInterval = .infinity, emote, partner: String? }
  private struct Trip { let goal: Int, reason: String, arrival: Arrival, end: CGPoint? }
  private final class ActivityApproaches {
    let point: CGPoint, footprint: CGRect?
    var candidates: [(node: Int, rejected: Bool)]
    init(_ point: CGPoint, _ footprint: CGRect?, _ nodes: [Int]) {
      (self.point, self.footprint, candidates) = (point, footprint, nodes.map { ($0, false) }) }
  }
  private enum Evacuation: Equatable { case global, stimulus(WorldSpace.Hazards.Threat, CGPoint)
    var reason: String { switch self {
      case .global: "Evacuating the city"
      case let .stimulus(threat, _): threat.reason } } }
  // Detect requested travel that never closes the gap. Odometer changes alone
  // include crowd pushes and oscillation, neither of which advances a trip.
  private struct LegProgress {
    var next: Int?, best = Float.infinity, unmet: Float = 0
    mutating func observe(_ leg: Int, distance: Float, request: Float, radius: Float) -> Bool {
      if next != leg || distance + radius <= best {
        next = leg; best = distance; unmet = 0
      } else { unmet += request }
      return unmet >= 4 * radius
    }
  }
  private final class Agent { let id: String, seed: Int, hasLaborID: Bool
    var role: AgentArchetype
    var job: Job, pose = Arrival(), arrival = Arrival(), heading: AgentHeading = .sw, plotID: String?
    let resident: LaborLedger.Person
    var body: Locomotion.Body {
      _read { yield resident.body }
      _modify { yield &resident.body } }
    var walk = Locomotion.Walk()
    var bypass: [SIMD3<Float>] = []
    var needsPath = false
    var progress = LegProgress()
    var outing = LegProgress(), transfer = LegProgress()
    var outingHop: Int?
    var failedHop: Int?, lastVisit: Int?, previousVisit: Int?
    var lastDeparture: CGPoint?
    var intendedStride: SIMD3<Float> = .zero
    var course = CityCourse()
    var progressOrigin = SIMD3<Float>.zero, unspent: Float = 0
    var needsLanding = true
    var onStreet: Bool { !aboard && !indoors && !courtier && !walk.airborne && !body.riding && !returned }
    var point: CGPoint { get { .init(city: body.p) } set { body.p.x = Float(newValue.x); body.p.y = Float(newValue.y) } }
    var z: CGFloat { get { CGFloat(body.p.z) } set { body.p.z = Float(newValue) } }
    var node: Int? { get { walk.node } set { walk.node = newValue } }
    var goal: Int? { walk.goal }; var waiting: Bool { walk.waiting }
    var speed: CGFloat = 0, previousSpeed: CGFloat = 0, tripIndex = 0, latest, packEnd: Date?, home, spill: Int?
    var leap, cheer: TimeInterval?, deferred: Trip?, review = false
    var site: CGPoint?, studying = false, activity: CityActivityActor?, managed = false, watch: (Stimulus, WatchPost)?
    var leisureDoor: Int?, leavingLeisure = false
    var approaches: ActivityApproaches?
    var pallid: Date?, evacuation: Evacuation?, refuge: Int?, closing: String?, camp: Int?
    var courtier: Bool { if case .courtier = job { true } else { false } }
    var moving: Bool { walk.moving }
    var aboard: Bool { activity?.kind == .watercraft || activity?.scaffoldLift != nil }
    var danger: Bool { courtier || evacuation != nil }
    var free: Bool { !danger }
    var available: Bool { free && deferred == nil && !aboard }
    // An indoor doorway is a transfer point, not a standing-room reservation.
    // A person waiting inside or already back at work must not push the next visitor out.
    var indoors: Bool {
      !moving && (evacuation != nil && refuge != nil && pose.state == .wait
        || closing != nil || leisureDoor != nil && node == leisureDoor && !atHome)
    }
    var dog: Bool { role == .corgi }
    var returned: Bool { pose.state == .work && packEnd != nil }
    func facing(_ p: CGPoint) -> AgentHeading { .from(dx: p.x - point.x, dy: p.y - point.y) }
    var handlerID: String?
    var ownerID: String? { activity?.partnerID ?? handlerID }
    var atHome: Bool { guard let p = activity, !moving, !leavingLeisure, leisureDoor == nil || pose.dwell == .infinity else { return false }
      return home == nil || (node == home && (point == p.point || point.cityDistance(p.point) < (p.kind == .dogWalk ? 2.5 : 0.65))) }
    init(_ id: String, _ role: AgentArchetype, _ job: Job, resident: LaborLedger.Person) {
      (self.id, self.role, self.job, seed) = (id, role, job, cityStableByteHash(id))
      self.resident = resident
      hasLaborID = CityIdentity.worker.contains(resident.body.id) } }
  private var guestSerial: UInt32 = 0
  private func agent(_ id: String, _ role: AgentArchetype, _ job: Job) -> Agent {
    let person = labor?.people[id] ?? LaborLedger.Person(age: 0, kind: role == .corgi ? .dog : .civilian,
                                                        bodyID: CityIdentity.visitor.issue(&guestSerial))
    return Agent(id, role, job, resident: person) }
  private let campgrounds: [CGPoint], traffic: CityTrafficControl, streetIDs: [Int], activities: [String: CityWorldDirector.ActivityScene]
  private struct LeisurePlot {
    let id: String, door: Int, seats: [(citizen: CityActivityCitizen, home: Int)]
    var limit = 0 }
  var lod = CrowdLOD(), districts: [String: Census.District] = [:], population: Census?, crowdOverride: Int?
  private var lastPopulation: Census?, ambient = Set<String>(), leisurePlots: [LeisurePlot] = []
  private var streetStarts = WorldSpace(pitch: 2)
  private var walkers: [Agent] = []
  private var walkerDiscs: [(point: CGPoint, radius: CGFloat)] = [], clearings: [Locomotion.Clearing] = []
  // The world grid contains the *previous* endpoints. Walkers in lockstep
  // can cover a diameter in a tick and never see each other there.
  private var landed = WorldSpace(pitch: 2)
  private var tickCrashes: [Crash] = []
  private let plotByID: [String: Plot], watchPosts: [WatchPost]
  private var watchCandidates: [(distance: CGFloat, post: WatchPost)] = []
  private var takenPosts: [(Stimulus, WatchPost)] = []
  private var graph: CityPathGraph, reviewClosures = false, districtNodes: [Int] = [], vacancies = Set<String>()
  private static let past = Motion.seconds(.distantPast)
  private var stepSeconds = CityAgentSystem.past, startDate: Date?
  private var stepDate = Date.distantPast {
    didSet { stepSeconds = Motion.seconds(stepDate); celebrationsReady = false } }
  private var celebrationsReady = false, celebrationBounds: [CGRect] = []
  private let petNodes: [Int], benchSites: [Int: CGPoint]
  private var campers: [String: [Agent]] = [:], guests: [String: Agent] = [:], campDay = false, shelter = false
  // Activity labels identify seats, never a second population of people.
  private var occupants: [String: String] = [:]
  var indoors: Set<String> { Set(campers.values.compactMap { $0.allSatisfy(\.returned) ? $0.first?.plotID : nil }) }
  private var benches: [Int: CGPoint]
  func updateBenches(_ plan: CityPlacementPlan) {
    let intact = Set(plan.props.lazy.filter { $0.kind == .bench }.map { CityFootKey(.init(x: $0.x, y: $0.y)) })
    benches = benchSites.filter { intact.contains(CityFootKey($0.value)) }
    for a in roster { if let n = a.node, benchSites[n] != nil, benches[n] == nil, a.pose.state == .sit { a.pose.state = .idle }
      if let n = a.goal, benchSites[n] != nil, benches[n] == nil, a.arrival.state == .sit { a.arrival.state = .idle } } }
  // A posting is a use of an existing resident, never a separate population.
  // Store node IDs, not absolute positions: the graph owns the deck and lift.
  private struct DeckShift {
    let plot, landmark: String
    let circuit: [Int], stations: Int
    let resident: AgentArchetype
    init?(_ plot: CityPlot, rail: [Node]) {
      guard !rail.isEmpty else { return nil }
      let r = plot.footprint
      // Keep the shuttle landing clear of the inspection circuit.
      let landing = CivicArchetype.shuttleLanding(on: r)
      let rail = rail.filter { abs($0.point.y - (r.maxY - 2)) >= 0.01 || $0.point.x >= landing.x - 1.5 }
      guard !rail.isEmpty else { return nil }
      var tour = [Int]()
      // Follow the perimeter in order, starting on the side facing the viewer.
      // Inspection and lookout stations alternate; never bounce along one edge.
      for axis in [(0.76, 0.98), (0.12, 0.96), (0.07, 0.10), (0.86, 0.04), (0.98, 0.69)] {
        let p = CGPoint(x: r.minX + axis.0 * r.width, y: r.minY + axis.1 * r.height)
        if let id = rail.min(by: { $0.point.cityDistance(p) < $1.point.cityDistance(p) })?.id, !tour.contains(id) { tour.append(id) }
      }
      guard tour.count >= 3 else { return nil }
      // Put an actual work stop by the landmark, preserving angular order
      // around the island. Tourists take the same route as its resident.
      let form = plot.civicLandform
      let socket = form.sockets.first { $0.role == .landmark }?.center
      let target = socket.map { CGPoint(x: r.minX + $0.x, y: r.minY + $0.y) } ?? r.cityCenter
      let stop = rail.min { $0.point.cityDistance(target) < $1.point.cityDistance(target) }!

      let path = plot.civicLandform.promenade
      let perimeter = rail.filter { n in path.contains { p in
        abs(n.point.x - r.minX - p.x) < 0.01 && abs(n.point.y - r.minY - p.y) < 0.01
      } }
      let ordered = perimeter.count >= tour.count ? perimeter.map(\.id) : tour
      let index = ordered.firstIndex(of: stop.id) ?? 0
      circuit = Array(ordered[index...]) + Array(ordered[..<index])
      self.plot = plot.id; stations = min(plot.capacity.stations, circuit.count)
      resident = switch form.kind {
      case .bastion, .mesa: .worker
      case .atoll, .crag, .survey: .researcher
      case .pier, .cascade: .scholar
      }
      landmark = switch form.kind {
      case .atoll: "lagoon gauge"
      case .cascade: "terrace pools"
      case .bastion: "copper gate"
      case .survey: "survey marker"
      case .pier: "pier lanterns"
      case .mesa: "mesa lookout"
      case .crag: "caldera rim"
      }
    }
  }
  private let decks: [DeckShift], deckIndices: [String: Int]
  let queueStop: CGPoint
  fileprivate let frontages: [String: CityTelemetryFrontage]
  private let chatPairs: [(Int, Int)], worksNodes: [Int], patrolStops: [String: Int], spillouts: [Int], ferryPlot: String?
  private var portOpen = false, portDocked = false, landedThisCall = false, reviewPort = false
  private var drivers = CityAgentDrivers(), stimuli = WorldSpace.Hazards()
  private var reviewCrossings = false, evacuating = false, nextReview = Date.distantPast, handedOff = Set<Int>()
  private(set) var waitingCrosswalks = Set<Int>()
  private var zebraLegs: [Int: (to: Int, stripe: Int)] = [:]
  private var sanctuary: CityFantasyFrame.Golem?
  private var activityIDs = Set<String>(), nextActivityIDs = Set<String>()
  // Keep site wear for the next census, not the power snapshot's entire previous world.
  private var sites: [String: SiteState.Observation] = [:]
  private func shellLost(_ id: String) -> Bool { (sites[id]?.surfaceWear ?? 0).shellLost }
  private var reservedFrontage = WorldSpace()
  private var eventJobs: [String: String] = [:]; private(set) var deliveryPlots: [String] = [], priorityCount = 0
  private var worksStops: [Int] = [], crewWalkers = Set<String>(), firstWalkStep: [String: Date] = [:], crewRosterChanged = false
  private var pendingEntrances: [String: Int] = [:]
  private var agents: [String: Agent] = [:], roster: [Agent] = [], pets: [Agent] = [], lastDate: Date?
  // Labor slots describe work, not identities. Keep the actual person at the last doorway
  // between shifts so a later allocation cannot spawn them at the other end of town.
  private var offDuty: [String: Agent] = [:]
  func unplaced(_ id: String) -> Bool { agents[id] == nil && offDuty[id] == nil }
  func serving(_ id: String, at plot: String, role: AgentArchetype) -> Bool {
    guard let a = agents[id] else { return false }
    return a.role == role && a.activity?.plotID == plot && a.activity?.kind == .telemetry
  }
  private func retire(_ id: String) {
    guard let a = agents.removeValue(forKey: id), labor?.people[id] != nil else { return }
    a.body.p = a.body.position(min(1, Double(clock.step - a.body.lastStep) / Double(a.body.stride)))
    a.body.prev = a.body.p
    offDuty[id] = a }
  private func recall(_ id: String) -> Agent? {
    if let a = agents[id] { return a }
    guard let a = offDuty.removeValue(forKey: id) else { return nil }
    a.body.lastStep = clock.step; a.body.stride = 1; a.body.opacity = 0
    agents[id] = a
    return a }
  private var golemWatch: CGPoint?, twilight = Set<String>(), hasOnlookers = false, nextRecruit = Date.distantPast
  private(set) var closureRevision = 0
  var frames: [CityAgentFrame] { figures(alpha: 1) }
  private var extras = 0, stressNodes: [Int] = []
  var crowdAnchor: CGPoint {
    traffic.controls.lazy.filter { $0.kind == .signal }.map(\.intersection.point).max { $0.x + $0.y < $1.x + $1.y } ?? .zero }
  private func fillStreet(_ target: Int) {
    if stressNodes.isEmpty { let center = crowdAnchor
      stressNodes = streetIDs.filter { graph.permits(nodePoint($0), nodePoint($0)) }.sorted {
        nodePoint($0).cityDistance(center) < nodePoint($1).cityDistance(center) } }
    guard !stressNodes.isEmpty else { return }
    var delta = target - roster.count { !$0.aboard && !$0.indoors && !$0.courtier && !$0.dog }
    guard delta != 0 else { return }
    while delta < 0 && extras > 0 { extras -= 1
      if let a = agents.removeValue(forKey: "crowd-\(extras)"), !a.indoors && !a.aboard { delta += 1 } }
    while delta > 0 {
      let i = extras, n = stressNodes[(i < 56 ? i : i * 137) % stressNodes.count]
      assign("crowd-\(i)", .visitor, .promenade(.street, i), n)
      extras += 1; delta -= 1 }
    refresh() }
  func index(into motion: inout Locomotion) {
    motion.citizens.removeAll(keepingCapacity: true)
    for a in roster where !a.aboard && !a.indoors && !a.courtier && !a.walk.airborne && !a.body.riding && a.body.opacity > 0 { motion.citizens.append(a.body) } }
  fileprivate func relinquishStreet(_ ids: Set<String>) {
    for id in ids {
      agents[id] = nil; offDuty[id] = nil
      activityIDs.remove(id); crewWalkers.remove(id)
      firstWalkStep[id] = nil; pendingEntrances[id] = nil }
    roster.removeAll { ids.contains($0.id) }
    for key in campers.keys { campers[key]?.removeAll { ids.contains($0.id) } }
    guests = guests.filter { !ids.contains($0.value.id) } }
  var visiblePassengers: Int { roster.count { $0.walk.airborne && $0.body.opacity > 0 } }
  var plans = PlanQueue()
  private var flows = FlowCache(), clock = WorldClock()
  private var pathScratch = CityPathGraph.SearchScratch()
  private var walkLinks = CityPathGraph.WalkLinks()
  var navGraph: CityPathGraph { graph }
  fileprivate func apron(for plot: CityPlot) -> CGPoint {
    (graph.islandLanding(forPlot: plot.id) ?? graph.doorway(forPlot: plot.id)).map(nodePoint) ?? plot.footprint.cityCenter }
  func receiveNavigation(_ snapshot: CityPathGraph) {
    graph = snapshot
    walkLinks.invalidateGraph()
    flows.invalidate()
    closureRevision &+= 1
    if hasOnlookers { reviewClosures = true }
    for a in roster {
      if !a.aboard, a.home == nil, let activity = a.activity {
        a.home = access(activity, cachingFor: a)
        if !a.moving && a.node == nil { a.node = a.home } }
      a.bypass.removeAll(keepingCapacity: true)
      if graph.hasClosures, !a.walk.airborne, let next = a.walk.next, !graph.permits(a.point, nodePoint(next), exiting: true) {
        if a.free { if let trip = current(a) { send(a, trip, rerouting: true) } }
        else if a.evacuation != nil { hold(a, .infinity, waiting: true); a.refuge = nil; reviewClosures = true }
      } else if !a.moving, a.free, let trip = a.deferred { if stimuli.isEmpty { send(a, trip) } else { reviewClosures = true } }
      if !a.moving, a.evacuation != nil && a.refuge == nil { reviewClosures = true } } }
  func baselineCensus(_ input: CityAgentDrivers) -> Census {
    Census(plotByID.values.map { .init(residents: $0.capacity.residents, memory: 0.6, busy: 0.6) }, pending: input.pendingCPU + input.pendingGPU, running: input.activePlotIDs.count, failed: 0, day: 1, hour: 12) }
  private func refresh() {
    roster.removeAll(keepingCapacity: true)
    roster.append(contentsOf: agents.values)
    roster.sort { $0.id < $1.id }
    pets.removeAll(keepingCapacity: true)
    for a in roster where a.dog { pets.append(a) } }
  private func nodePoint(_ id: Int) -> CGPoint { graph.nodes[id].point }
  init(scape: CityScape, graph: CityPathGraph, placement: CityPlacementPlan, campgrounds: [CGPoint] = []) {
    (self.graph, self.campgrounds, traffic, activities) = (graph, campgrounds, scape.trafficControl, placement.activities)
    plotByID = Dictionary(uniqueKeysWithValues: scape.plots.lazy.map { ($0.id, ($0.node.name, $0.footprint, $0.isCivic, !$0.buildings.isEmpty, $0.capacity)) })
    let road = scape.roadNetwork, arterials = road.segments.filter { $0.isArterial && $0.hasSidewalks }
    let nodes = graph.nodes, doors = nodes.filter { $0.kind == .doorway }, landing = nodes.compactMap { $0.kind == .islandLanding ? $0.id : nil }
    // The map centre may be a live traffic lane. Stage shared parties on
    // the pedestrian network beside the transit stop, clear of the approach.
    let hub = scape.worksGate ?? graph.transitHub.map { nodes[$0].point } ?? CityVehicleSystem.queueHead
    queueStop = graph.nearestNode(to: hub, kinds: [.sidewalk, .park]).map { nodes[$0].point } ?? hub
    frontages = placement.telemetryFrontages
    let rails = Dictionary(grouping: nodes.filter { $0.kind == .deck && $0.deckOrd != 0 }, by: \.plotID)
    decks = scape.plots.filter(\.isCivic).compactMap { DeckShift($0, rail: rails[$0.id] ?? []) }
    deckIndices = Dictionary(uniqueKeysWithValues: decks.enumerated().map { ($1.plot, $0) })
    for (i, crossing) in road.crosswalks.enumerated() {
      let (a, b) = crossing.landings
      guard let u = graph.nearestNode(to: a, within: 0.001, where: { $0.kind == .crosswalk }),
            let v = graph.nearestNode(to: b, within: 0.001, where: { $0.kind == .crosswalk }) else { continue }
      zebraLegs[u] = (v, i); zebraLegs[v] = (u, i)
    }
    let ground = nodes.compactMap { [.sidewalk, .crosswalk, .bridge, .park].contains($0.kind) ? $0.id : nil }
    streetIDs = ground.filter { id in nodes[id].kind == .sidewalk && !graph.neighbors[id].isEmpty }
    watchPosts = streetIDs.compactMap { id in
      let p = nodes[id].point
      return arterials.cityFirst { r -> WatchPost? in
        let offset = r.cross(p) - r.cross(r.a)
        guard r.range.contains(r.station(p)), (r.half + 0.67...r.verge + 0.15).contains(abs(offset)) else { return nil }
        let q = r.point(along: r.station(p), offset: (offset < 0 ? -1 : 1) * (r.half + 0.24))
        guard graph.isClear(segmentFrom: p, to: q), !road.crosswalks.contains(where: { $0.band.cityDistance(to: q) < 1.25 }),
              !road.intersections.contains(where: { abs($0.point.x - q.x) < $0.verticalHalf + 1.5 && abs($0.point.y - q.y) < $0.horizontalHalf + 1.5 }) else { return nil }
        return (id, q) } }
    let camps = Set(graph.campSeats), parks = ground.filter { nodes[$0].kind == .park && !camps.contains($0) }
    worksNodes = landing.isEmpty ? graph.transitHub.map { [$0] } ?? Array(ground.prefix(1)) : landing
    func near(_ p: CGPoint, _ radius: CGFloat, _ kinds: Set<CityPathGraph.Kind> = [.sidewalk,.apron,.park,.crosswalk,.doorway]) -> Int? {
      graph.nearestNode(to: p, kinds: kinds).flatMap { nodes[$0].point.cityDistance(p) < radius ? $0 : nil } }
    var seats: [Int: CGPoint] = [:], seen = Set<Int>()
    let order = placement.props.compactMap { prop -> Int? in let p = CGPoint(x: prop.x, y: prop.y)
      guard prop.kind == .bench, let i = near(p, 2.5), seats[i] == nil else { return nil }
      seats[i] = p; return i }
    benchSites = seats; benches = seats
    // Address the entire walkable city, not just the active job manifest.
    // One berth per usable park / quay frontage; multiple seats at stations
    // and buildings. Access nodes are on the public side of the footprint.
    var stops: [Stop] = []
    for plot in scape.plots where !plot.isCivic {
      if let door = graph.doorway(forPlot: plot.id), nodes[door].deckOrd == 0 {
        stops.append(.init(node: door, use: .home, capacity: Double(plot.capacity.residents)))
        stops.append(.init(node: door, use: .work, capacity: Double(plot.capacity.stations)))
      }
      for shop in plot.shops {
        if let id = graph.nearestNode(to: CGPoint(x: shop.x, y: shop.y), kinds: [.sidewalk, .apron]) {
          stops.append(.init(node: id, use: .shop, capacity: Double(plot.capacity.waitingPlaces) / Double(plot.shops.count)))
        }
      }
    }
    for n in nodes where n.deckOrd == 0 && !graph.neighbors[n.id].isEmpty && !camps.contains(n.id) {
      let capacity = Double(graph.neighbors[n.id].count)
      if n.kind == .transit || n.kind == .waterfront {
        stops.append(.init(node: n.id, use: n.kind == .transit ? .transit : .quay, capacity: capacity))
      } else if seats[n.id] != nil || n.kind == .park {
        stops.append(.init(node: n.id, use: .park, capacity: seats[n.id] == nil ? 1 : 2))
      } else if n.kind == .sidewalk && graph.neighbors[n.id].count > 2 {
        stops.append(.init(node: n.id, use: .plaza, capacity: capacity - 2))
      }
    }
    publicStops = PublicAccess(stops, count: nodes.count)
    var pets = placement.activities.sorted { $0.key < $1.key }.compactMap { _, scene -> Int? in
      scene.kind.includesPet ? near(.init(x: scene.x, y: scene.y), 10).flatMap { seen.insert($0).inserted ? $0 : nil } : nil }
    if pets.isEmpty, let first = parks.first ?? ground.first { pets = [first] }
    var circuit = pets
    for i in pets { for j in graph.neighbors[i] where seen.insert(j).inserted { circuit.append(j) } }
    for i in graph.campSeats where seen.insert(i).inserted { circuit.append(i) }
    petNodes = circuit.count > 1 ? circuit : parks.isEmpty ? ground : parks
    var pairs: [(Int, Int)] = [], used = Set<Int>()
    for i in order + parks + ground where !used.contains(i) {
      guard let j = graph.neighbors[i].first(where: { !used.contains($0) && (0.35...1.8).contains(nodes[i].point.cityDistance(nodes[$0].point)) }) else { continue }
      pairs.append((i, j)); used.insert(i); used.insert(j)
      }
    chatPairs = pairs
    var patrol: [String: Int] = [:], tables: [String: [CityActivityCitizen]] = [:], plazas: [CGPoint] = []
    for door in doors { guard let plot = door.plotID else { continue }
      let links = graph.neighbors[door.id], local = links.filter { (0.4...5).contains(door.point.cityDistance(nodes[$0].point)) }
      // Prefer a real walk over the nearest graph seam (often inside the doorway crowd).
      let room = local.filter { door.point.cityDistance(nodes[$0].point) >= 2 * CGFloat(Locomotion.Kind.civilian.trait.radius) }
      patrol[plot] = room.first { seats[$0] != nil } ?? room.max { door.point.cityDistance(nodes[$0].point) < door.point.cityDistance(nodes[$1].point) } ?? local.first ?? links.first }
    patrolStops = patrol
    for plot in scape.plots { for (i, shop) in plot.shops.enumerated() where shop.kind == .cafe {
        plazas.append(.init(x: shop.x, y: shop.y))
        guard !plot.isCivic else { continue }
        let seating = CityPlacementResolver.cafeSeating(for: shop), t = seating.table, z = scape.groundZ(x: t.x, y: t.y)
        for (s, p) in seating.patrons.enumerated() where !plot.buildings.contains(where: { $0.footprint(at: plot.footprint.origin).contains(p) }) {
          let dx = t.x - p.x, dy = t.y - p.y, h = CityVehicleHeading(direction: .init(dx: dx, dy: dy))
          tables[plot.id, default: []].append(.init(id: "cafe-\(plot.id)-\(i)-\(s)", role: .researcher, pose: .init(kind: .cafe,
            foot: .init(x: p.x, y: p.y, z: z), state: .sit, heading: .from(dx: dx, dy: dy), angle: h.angle,
            plotID: plot.id, reason: "Sitting outside the café", footprint: p.citySquare(0.42)))) } } }
    seen.removeAll()
    spillouts = (plazas + scape.plazas.map { CGPoint(x: $0.x, y: $0.y) }).compactMap { near($0, 6, [.park, .apron, .sidewalk]) }.filter { seen.insert($0).inserted }
    ferryPlot = graph.waterfront[.pier].flatMap { i in let p = nodes[i].point
      return doors.min { p.cityDistance($0.point) < p.cityDistance($1.point) }?.plotID }
    for plot in scape.plots.sorted(by: { $0.id < $1.id }) {
      if let door = graph.doorway(forPlot: plot.id) { leisurePlots.append(leisurePlot(plot, door, tables[plot.id] ?? [])) }
    } }
  private func leisurePlot(_ plot: CityPlot, _ door: Int, _ patrons: [CityActivityCitizen]) -> LeisurePlot {
    let id = plot.id, prefix = "activity-\(id)-", scene = activities[id]
    var cast: [CityActivityCitizen] = []
    if let scene { let kind = scene.kind
      cast += kind.cast.map { s in .init(id: prefix + s.id, role: s.role, pose: .init(kind: kind.activity,
        foot: .init(x: scene.x + s.x, y: scene.y + s.y, z: scene.z), state: s.state, heading: s.heading, plotID: id,
        partnerID: s.owner.map { prefix + $0 }, reason: s.reason, footprint: scene.footprint), motion: kind.motion(plot: id, role: s.role)) } }
    var seats: [(citizen: CityActivityCitizen, home: Int)] = [], pet: (CityActivityCitizen, Int)?
    for citizen in [cast, patrons].joined() { guard let home = access(citizen.pose) else { continue }
      if citizen.role == .corgi { pet = (citizen, home) } else { seats.append((citizen, home)) } }
    // Small scenes spill onto the walkable frontage. Keep five human spots so 15% busy leaves four outside.
    if seats.count < 5, graph.nodes[door].deckOrd == 0 {
      // A near bank is not a deck's frontage. Civic leisure already has
      // its own walkable promenade; do not invent seats across the water.
      let entry = nodePoint(door), center = scene.map { CGPoint(x: $0.x, y: $0.y) } ?? entry
      let spots = graph.nodes.lazy.filter { [.apron, .park, .sidewalk].contains($0.kind)
          && $0.point.cityDistance(entry) > 1 && plot.footprint.cityDistance(to: $0.point) < 8 }
        .sorted { ($0.point.cityDistance(center), $0.id) < ($1.point.cityDistance(center), $1.id) }
      for n in spots where !seats.contains(where: { $0.citizen.pose.point.cityDistance(n.point) < 0.85 }) {
        let citizen = CityActivityCitizen(id: "\(prefix)break-\(n.id)", role: .visitor, pose: .init(kind: .lunchBreak,
          foot: .init(x: n.x, y: n.y, z: n.z), state: .idle, plotID: id, reason: "Taking a break outside"))
        seats.append((citizen, n.id)); if seats.count == 5 { break } } }
    if let pet, let owner = seats.firstIndex(where: { $0.citizen.id == pet.0.pose.partnerID }) {
      seats.insert(pet, at: max(owner + 1, min(4, seats.count))) }
    return .init(id: id, door: door, seats: seats) }
  func advance(to date: Date, drivers input: CityAgentDrivers, stimuli: WorldSpace.Hazards = .init(),
         ferry: CityVehicleSystem.PortCall? = nil,
         world: WorldSnapshot? = nil, authority: WorldClock? = nil, evacuating: Bool = false, ward: CityFantasyFrame.Golem? = nil,
         vacantPlots: Set<String> = [], power: CityBlockPower = .init(),
         policy: CityWorldPolicy? = nil, activityCitizens: [CityActivityCitizen] = [], vehiclesInCrosswalks: Set<Int> = []) {
    let old = drivers, port = ferry != nil && graph.waterfront.count == CityVoxelWaterfront.Stop.allCases.count
    let damage = old.ruinTiers != input.ruinTiers
    let sanctuary = ward.flatMap { $0.radius > 0 && $0.ward > 0 ? $0 : nil }
    let populationChanged = self.evacuating != evacuating || damage
    let stimuliChanged = self.stimuli != stimuli || old.reduceMotion && !input.reduceMotion || reviewClosures
    let closing = stimuliChanged && !populationChanged && stimuli.onlyAddingWalls(to: self.stimuli)
    if stimuliChanged { walkLinks.invalidateReach() }
    if stimuliChanged && (self.stimuli.isEmpty || stimuli.isEmpty || self.stimuli.king != stimuli.king) { flows.invalidate() }
    let oldCourt = self.stimuli.king?.court
    reviewClosures = false
    let retargeted = lastPopulation != population || old.leisureIDs != input.leisureIDs || lastDate == nil || damage || port != portOpen || old.eventSerial != input.eventSerial || old.arrivals != input.arrivals
      || old.activePlotIDs != input.activePlotIDs || old.ownJobPlotIDs != input.ownJobPlotIDs || old.busyPlotIDs != input.busyPlotIDs
      || old.civicPlotIDs != input.civicPlotIDs || old.pedestrianUmbrellas != input.pedestrianUmbrellas
      || vacancies != vacantPlots || old.drainedPlotIDs != input.drainedPlotIDs
    stepDate = date
    // Shift walkers are staged by the ledger before the frame's collision snapshot
    // exists. Resolve only new doorway spawns, never a returning worker or passenger.
    if !pendingEntrances.isEmpty {
      for (id, door) in pendingEntrances { if let a = agents[id] { emerge(a, at: door, world) } }
      pendingEntrances.removeAll(keepingCapacity: true) }
    var timer = clock
    let feet = world?.motion.planted ?? [], feetRange = feet.reduce(CGRect.null) { $0.union($1.citySquare(8)) }
    let nav = graph, hazard = self.stimuli, previousTick = clock.step
    let calm = hazard.isEmpty
    walkerDiscs.removeAll(keepingCapacity: true)
    clearings = world?.crews.compactMap(\.clearing) ?? []
    tickCrashes.removeAll(keepingCapacity: true)
    if let world {
      for c in world.crews where c.role.isWalker { walkerDiscs.append((c.position(1), CGFloat(c.body.kind.trait.radius) + 4)) }
      for crash in world.wrecks.values where crash.crushed && crash.step == world.step { tickCrashes.append(crash) }
      tickCrashes.sort { $0.id < $1.id } }
    timer.follow(authority, at: date, paused: false) { tick, stamp in
      stepDate = stamp; plans.begin(tick.step); flows.begin()
      landed.reset()
      waitingCrosswalks.removeAll(keepingCapacity: true)
      if let world { for crash in tickCrashes {
        evacuate(at: crash.point ?? world.field.center(crash.cell), count: 2, incident: crash.id) } }
      for a in roster { let crew = !crewWalkers.isEmpty && crewWalkers.contains(a.id)
        defer {
          if world != nil, !a.aboard, !a.indoors, !a.body.riding, a.body.opacity > 0 { landed.insert(a.body) }
        }
        if let trip = a.deferred, a.free && !a.moving { send(a, trip) }
        // Finish the interpolation interval we already promised before choosing a new
        // cadence. A camera change must not compress four ticks into the next one.
        if a.body.lastStep != 0 && tick.step - a.body.lastStep < Int(a.body.stride) {
          if !input.reduceMotion, a.moving, let crossing = a.walk.waitingCrosswalk { waitingCrosswalks.insert(crossing) }
          continue
        }
        guard crew || a.packEnd != nil || !input.reduceMotion && !old.reduceMotion else {
          a.speed = 0; a.body.lastStep = tick.step; a.body.prev = a.body.p; a.body.stride = 1; continue }
        if crew, let start = firstWalkStep.removeValue(forKey: a.id), start >= stamp { continue }
        // A multi-tick chord cuts across corners and skips other pedestrians.
        // Only coalesce a quiet hold that cannot end inside the interval.
        let resting = !a.moving && !crew && a.activity == nil && !a.danger && a.body.panic == 0 && calm && feet.isEmpty
          && a.pose.dwell > 4 * WorldClock.dt && world?.motion.occupancy.overlapsDisc(a.body) != true
        let stride = Int(lod.stride(at: a.point, hot: !resting))
        step(a, Double(stride) * WorldClock.dt, world, feetRange, nav, hazard, calm, vehiclesInCrosswalks)
        if let crossing = a.walk.waitingCrosswalk { waitingCrosswalks.insert(crossing) }
        a.body.lastStep = tick.step; a.body.stride = UInt8(stride) }
      if roster.count != agents.count { refresh() } }
    clock = timer; stepDate = date
    // The clock callback still uses the previous hazards; switch edge epochs only now.
    walkLinks.invalidateHazards()
    (self.stimuli, self.evacuating, self.sanctuary) = (stimuli, evacuating, sanctuary)
    let day = policy.map { $0.night < 0.52 && $0.campersOutside } ?? false
    var leisureChanged = false
    for i in leisurePlots.indices {
      let id = leisurePlots[i].id
      let district = districts[id] ?? (world?.plots[id]).map { Census.District(residents: plotByID[id]?.capacity.residents ?? 0, memory: 0, busy: Double($0.compute)) }
      // Like the deck and doorway rosters, close break seats as soon as
      // service is withdrawn, not only when a prolonged outage destroys them.
      let limit = input.drainedPlotIDs.contains(id) ? 0 : (district?.leisure(1 - 0.65 * (policy?.night ?? 0)) ?? 0)
      if leisurePlots[i].limit != limit { (leisurePlots[i].limit, leisureChanged) = (limit, true) } }
    let campsChanged = old.roster != input.roster || !campers.isEmpty && (day != campDay || retargeted || leisureChanged || sites != power.sites)
    (drivers, portOpen, sites, vacancies) = (input, port, power.sites, vacantPlots)
    celebrationsReady = false
    if retargeted || leisureChanged {
      lastPopulation = population
      retarget(previous: old, events: input.events.suffix(max(0, input.eventSerial - old.eventSerial)), incoming: activityCitizens, world: world) }
    if oldCourt != stimuli.king?.court { replaceCourtiers(oldCourt, with: stimuli.king?.court) }
    if startDate == nil { startDate = date }
    let beat = world?.beat ?? date.timeIntervalSince(startDate ?? date)
    shelter = policy?.campersOutside == false
    if campsChanged { campDay = day; settleCamps(world) }
    let stepped = previousTick != clock.step
    let changed = policy.map { updateActivities($0, activityCitizens, beat: beat, world: world, stepped: stepped, vehiclesInCrosswalks: vehiclesInCrosswalks) } ?? false
    if changed || campsChanged { refresh() }
    if let ferry, port { samplePort(ferry) }
    if populationChanged || stimuliChanged || changed || campsChanged || retargeted || reviewPort || reviewCrossings
      || date >= nextReview && (evacuating || !stimuli.isEmpty) {
      (reviewPort, nextReview) = (false, date + 0.24)
      reviewPopulation(reroute: populationChanged || stimuliChanged, closing: closing)
      reviewOnlookers(recruit: populationChanged || stimuliChanged && !closing || retargeted || date >= nextRecruit, hazardsUnchanged: !stimuliChanged) }
    if !input.reduceMotion, old.celebrationPulse <= 0.2, input.celebrationPulse > 0.2 { celebrate() }
    if lastDate == nil && !input.reduceMotion { for a in roster where a.moving && !paused(a) { a.speed = speed(a) } }
    handedOff.removeAll(keepingCapacity: true)
    if let world { for body in world.motion.bodies where body.camp >= 0 { handedOff.insert(body.camp) } }
    if let crowdOverride { fillStreet(crowdOverride) }
    if let world, stepped || lastDate == nil || changed || retargeted || campsChanged || crewRosterChanged {
      resolveStreet(world, occupied: vehiclesInCrosswalks)
    }
    lastDate = date
    stepDate = date }
  func react(near point: CGPoint, radius: CGFloat, kind: CityAgentReaction, at date: Date) {
    let reach = max(0, radius), until = Motion.seconds(date) + 2.5
    for a in roster where (kind == .cheer || a.dog) && !a.aboard && !a.danger && a.point.cityDistance(point) <= reach {
      if kind == .cheer { a.cheer = until } else { a.leap = until } }
    stepDate = date }
  func reactToActivityCorgi(plotID: String, at date: Date) { guard let scene = activities[plotID], scene.kind.includesPet else { return }
    if lastDate == nil { advance(to: date, drivers: drivers) }
    let p = CGPoint(x: scene.x, y: scene.y)
    guard let a = agents["activity-\(plotID)-corgi"] ?? pets.min(by: { p.cityDistance($0.point) < p.cityDistance($1.point) }) else { return }
    a.leap = Motion.seconds(date) + 2.8
    stepDate = date }
  private func samplePort(_ call: CityVehicleSystem.PortCall) { let docked = portDocked, stops = graph.waterfront
    if case .docked = call { portDocked = true } else { (portDocked, landedThisCall) = (false, false) }
    guard !drivers.reduceMotion else { return }
    if portDocked && !docked, let waiting = stops[.waiting] {
      for a in roster where !a.moving && a.node == waiting && a.pose.state == .wait { (a.pose.reason, a.pose.dwell) = ("Watching the ferry unload", 3) } }
    let id = "commuter-ferry", start = CityVoxelWaterfront.boardingPoint
    guard drivers.leisureIDs == nil, case let .docked(remaining) = call, remaining >= 1, !landedThisCall, agents[id] == nil,
      let pier = stops[.pier], let plot = ferryPlot else { return }
    assign(id, .researcher, .ferryArrival(plot), pier, (start, CityVoxelWaterfront.boardingZ))
    (landedThisCall, reviewPort) = (true, true)
    refresh() }
  private func available(_ i: Int) -> Bool { !drivers.ruinTiers.contains { $0.value != .quarantined && (plotByID[$0.key]?.bounds.cityDistance(to: nodePoint(i)) ?? 2) < 2 } }
  private func celebrate() {
    let until = stepSeconds + 2.5
    for a in pets where !a.danger && !crossing(a) && saucer(a) == nil { a.leap = max(a.leap ?? stepSeconds, until) }
    guard !drivers.pedestrianUmbrellas else { return }
    var taken = Set<Int>()
    for a in roster where a.free && !crossing(a) { guard case .hub = a.job else { continue }
      if let i = a.spill { taken.insert(i); continue }
      let choices = spillouts.lazy.filter { !taken.contains($0) && self.available($0) }
      guard let i = choices.min(by: { a.point.cityDistance(nodePoint($0)) < a.point.cityDistance(nodePoint($1)) }) else { continue }
      a.spill = i; taken.insert(i)
      go(a, i, "Heading out to celebrate at the café and plaza", 9, .idle, "Taking a celebratory café break", emote: "emote.coffee") } }
  private func handler(_ a: Agent) -> Agent? { a.dog ? a.ownerID.flatMap { agents[$0] } : nil }
  func react(to directives: CityWorldDirectives, layout: CityFantasyLayout, wet: Bool, at date: Date) { let f = directives.fantasy
    func visit(_ site: CGPoint?, _ spots: [CityFantasyLayout.StudySpot], _ reason: String, _ linger: Double, pets: Bool = true) {
      guard let site, !spots.isEmpty else { return }
      var taken = roster.lazy.filter { $0.site == site }.count
      for spot in spots.dropFirst(taken) where stimuli.threat(at: spot.spot) == nil && stimuli.canTraverse(from: nodePoint(spot.node), to: spot.spot) {
        guard let a = nearest(170, { a, _ in
          guard a.available, a.activity == nil, !a.studying, a.site != site, a.role == .scholar || a.role == .researcher || (pets && a.dog) else { return nil }
          let d = a.point.cityDistance(site)
          return d < 170 ? d - (taken == 0 && a.dog ? 170 : 0) : nil
        }) else { break }
        go(a, spot.node, reason, linger, .studyInspect, plot: a.plotID, emote: "emote.wonder", end: spot.spot)
        if a.deferred == nil, a.goal == spot.node { (taken, a.site, a.studying) = (taken + 1, site, true) } } }
    visit(f.studySite, layout.studySpots, "Studying the meteor crater", 60, pets: false)
    if f.alien == nil, let c = f.cropCircle, c.opacity > 0.1 { visit(c.center, layout.cropStudySpots, "Inspecting the crop circle", 12) }
    if !wet, let fairy = f.fairy, fairy.glow > 0.4 { visit(fairy.center, layout.fairyStudySpots, "Visiting the glowing Fairy Ring", 18) } }
  func response(directives d: CityWorldDirectives, date: Date, still: Bool, presenting: Bool = true) -> [CityAgentFrame] {
    let closing = d.closing, golem = d.fantasy.golem, watching = golem.heading != nil && golem.gait != .stride ? golem.location : nil
    golemWatch = watching
    if closing != twilight {
      for a in roster where a.closing.map({ !closing.contains($0) }) == true {
        a.closing = nil
        if a.free { begin(a) } }
      if !still && !evacuating { for id in closing.subtracting(twilight).sorted() {
        if let plot = plotByID[id] { departAtTwilight(id, plot.bounds) } } }
      twilight = closing }
    return figures(alpha: d.world.alpha, world: d.world, presenting: presenting) }
  private func departAtTwilight(_ plot: String, _ bounds: CGRect) {
    func depart(_ a: Agent) -> Bool {
      guard let target = graph.transitHub, intent(a, target, .init(reason: "Off shift", state: .wait), flow: .transit) else { return false }
      (a.closing, a.pose.reason, a.leap, a.cheer) = (plot, "Walking away as the block winds down", nil, nil)
      return true }
    var count = 0
    for a in roster where a.available && !a.dog && a.camp == nil && a.closing == nil && !crossing(a)
      && !crewWalkers.contains(a.id) && !a.managed && a.leisureDoor == nil && bounds.cityDistance(to: a.point) < 3 {
      if depart(a) { count += 1; if count == 4 { break } } } }
  static func stagedCitizen(_ entry: QueueLedger.Entry, at foot: CityWorldAnchor, tangent: CGVector, afloat: Bool, own: Bool, date: Date) -> CityActivityCitizen {
    let j = entry.job, wait = entry.wait(at: date)
    let emote: String = switch wait { case .arriving: "question"; case .boarding: "reservation"; case .moderate: "coffee"; case .starved, .locked: "clock"; case .held: "dependency" }
    let state: AgentState = wait == .moderate || wait == .starved ? .sit : wait == .held || wait == .boarding ? .work : wait == .arriving ? .studyInspect : .wait
    return .init(id: "works-queue-\(j.id)", role: own ? .own : wait == .held ? .courier : .researcher,
      pose: .init(kind: .worksQueue, foot: foot, state: state, heading: .from(dx: tangent.dx, dy: tangent.dy), plotID: entry.primaryPlotID,
        jobID: j.id, emote: "emote." + emote, reason: "\(wait == .boarding ? "Ready to board" : afloat ? "Staged at the supply pier" : "Waiting at the curb") · #\(entry.position + 1) · \(j.reason)", afloat: afloat))
  }
  // A graph doorway marks the entrance, not a free footprint. Shop steps, stacked
  // stoops and gateposts can occupy it as the district changes shape.
  private func emerge(_ a: Agent, at i: Int, _ world: WorldSnapshot?) {
    let n = graph.nodes[i], foot = SIMD3(Float(n.x), Float(n.y), Float(n.z))
    a.node = i
    // A visitor already waiting inside has a visible threshold. Shift
    // workers staged together still need distinct starting footprints.
    a.needsLanding = a.leisureDoor == nil
    a.body.p = world.flatMap { $0.motion.standingRoom(foot, $0.field) } ?? foot
    a.body.prev = a.body.p }
  private func settleCamps(_ world: WorldSnapshot?) {
    var next: [String: [Agent]] = [:]
    guests.removeAll(keepingCapacity: true)
    let beds = CityCampgroundLayout.tents.count * 2
    for c in campgrounds.indices where graph.campLoops.indices.contains(c) {
      let entries = drivers.roster.tents(c)
      guard let last = entries.lazy.map(\.slot).max() else { continue }
      let center = campgrounds[c], loop = graph.campLoops[c]
      // The compacted graph stores one fixed block of seats per connected loop.
      // Overflow shares the approach, not a seated resident's exact position.
      func berth(_ slot: Int) -> (Int, CGPoint?) {
        if slot < beds { return (graph.campSeats[c * beds + slot], nil) }
        let fraction = (CGFloat(slot - beds) + 0.5) / CGFloat(2 * (last + 1) - beds)
        let t = fraction * CGFloat(loop.count), i = Int(t), node = loop[i]
        let p = nodePoint(node), q = nodePoint(loop[(i + 1) % loop.count]), u = t - CGFloat(i)
        return (node, CGPoint(x: p.x + (q.x - p.x) * u, y: p.y + (q.y - p.y) * u))
      }
      var lawn = leisurePlots.lazy.filter { self.campDay && !self.vacancies.contains($0.id) && self.drivers.ruinTiers[$0.id]?.dark != true
        && !self.shellLost($0.id) }.flatMap { $0.seats.prefix($0.limit) }.compactMap { seat -> (CGFloat, CityActivityCitizen, Int)? in
        let s = seat.citizen, d = center.cityDistance(s.pose.point)
        guard d <= 25, s.role != .corgi, s.pose.kind == .picnic || s.pose.kind == .ballGame, self.guests[s.id] == nil else { return nil }
        return (d, s, seat.home)
      }.sorted { ($0.0, $0.1.id) > ($1.0, $1.1.id) }
      for e in entries {
        let pair: [Agent] = e.pack != nil && e.checkout == nil ? [] : e.people.enumerated().compactMap { i, name in
          // A packing manifest can outlive the resident's street ownership.
          if name.hasPrefix("p-"), let labor, labor.people[name] == nil { return nil }
          if let a = recall(name) { return a }
          // A pre-existing camp starts occupied. Newly laid-off residents walk from their last post.
          let seat = berth(2 * e.slot + i).0
          let start = e.checkout == nil ? graph.doorway(forPlot: e.plot) ?? seat : seat
          let a = agent(name, .worker, .activity)
          emerge(a, at: start, world)
          agents[a.id] = a
          return a }
        next[e.key] = pair
        for (i, a) in pair.enumerated() { let (node, end) = berth(2 * e.slot + i)
          var job = Job.camp(node, end), guest: CityActivityActor?, home: Int?
          if e.pack != nil { job = .dispatched(e.plot, vacancies.contains(e.plot) ? "Works Quarter" : label(e.plot)) }
          else if let (_, s, n) = lawn.popLast() { (job, guest, home, guests[s.id]) = (.activity, s.pose, n, a) }
          else if campDay, i == 1 { job = .jog(c, e.slot) }
          if crewWalkers.contains(a.id) {
            switch a.job { case .market, .wandering: continue; default: break }
          }
          guard a.camp != c || a.job != job || a.activity?.point != guest?.point else { continue }
          activityIDs.remove(a.id); a.managed = false; a.leisureDoor = nil; a.leavingLeisure = false
          (a.camp, a.job, a.tripIndex, a.activity, a.home, a.deferred, a.plotID, a.packEnd) = (c, job, 0, guest, home, nil, e.plot, e.packEnd)
          if a.free { begin(a) } } } }
    let remaining = Set(next.values.flatMap { $0.map(\.id) })
    for (plot, pair) in campers where next[plot] == nil {
      for a in pair where !remaining.contains(a.id) && a.camp != nil {
        a.camp = nil; a.packEnd = nil
        if !crewWalkers.contains(a.id) && !ambient.contains(a.id) { retire(a.id) } }
    }
    campers = next }
  private static let approachRadius: CGFloat = 12
  private func access(_ pose: CityActivityActor, cachingFor agent: Agent? = nil) -> Int? {
    guard !pose.afloat, pose.scaffoldLift == nil else { return nil }
    let p = pose.point, exit = pose.footprint?.cityInset(-0.26), nav = graph
    func eligible(_ n: Node) -> Bool {
      switch n.kind {
      case .sidewalk, .apron, .park, .doorway, .transit, .islandLanding: true
      default: false } }
    func approach(_ n: Node) -> CGPoint? {
      guard let r = exit, r.contains(p) else { return p }
      func hit(_ u: CGFloat, _ d: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat { d == 0 ? .infinity : ((d > 0 ? hi : lo) - u) / d }
      let dx = n.x - p.x, dy = n.y - p.y, t = min(hit(p.x, dx, r.minX, r.maxX), hit(p.y, dy, r.minY, r.maxY)) + 0.0001
      return t <= 1 ? .init(x: p.x + dx * t, y: p.y + dy * t) : nil }
    guard let agent else {
      return nav.nearestNode(to: p, within: Self.approachRadius) { n in
        eligible(n) && approach(n).map { nav.isClear(segmentFrom: $0, to: n.point) } == true } }
    // Retrying a stranded activity after a closure change must recheck live walls, but never rewalk a static segment.
    let search: ActivityApproaches
    if let prev = agent.approaches, prev.point == p, prev.footprint == exit { search = prev }
    else {
      search = .init(p, exit, nav.candidates(near: p, within: Self.approachRadius, where: eligible))
      agent.approaches = search }
    for i in search.candidates.indices where !search.candidates[i].rejected {
      let n = nav.nodes[search.candidates[i].node]
      if let start = approach(n) {
        guard nav.permits(n.point, n.point), nav.permits(start, n.point) else { continue }
        if nav.isStaticallyClear(segmentFrom: start, to: n.point) { agent.approaches = nil; return n.id } }
      search.candidates[i].rejected = true }
    return nil }
  // Projecting through standingRoom can collapse otherwise distinct counter
  // and line anchors onto the same strip of dry floor. Allocate after projection.
  private func reserveFrontage(_ foot: SIMD3<Float>, world: WorldSnapshot) -> SIMD3<Float> {
    let radius = Locomotion.Kind.civilian.trait.radius, diameter = 2 * radius
    func taken(_ p: SIMD3<Float>) -> Bool {
      let point = CGPoint(city: p)
      if !graph.clearsVehicleLanes(at: point, radius: CGFloat(radius)), world.field.island(at: point) == nil { return true }
      return reservedFrontage.contains(near: point, radius: CGFloat(diameter)) {
        reservedFrontage.positions[$0].cityDistance(point) < CGFloat(diameter)
      }
    }
    if !taken(foot) { reservedFrontage.append(CGPoint(city: foot)); return foot }
    let pitch = diameter * 1.25
    for ring in reservedFrontage.positions.indices {
      let d = Float(ring + 1) * pitch
      for direction: SIMD3<Float> in [.init(1, 0, 0), .init(-1, 0, 0), .init(0, 1, 0), .init(0, -1, 0)] {
        let q = foot + direction * d
        guard !taken(q), graph.permits(CGPoint(city: foot), CGPoint(city: q)),
              world.motion.walkable(from: foot, to: q, field: world.field) else { continue }
        let support = world.motion.support(q, world.field)
        guard support.surface == .ground, abs(support.z - q.z) < 0.01 else { continue }
        reservedFrontage.append(CGPoint(city: q)); return q
      }
    }
    // A narrow alcove need not be a usable line. Take a nearby open frontage
    // before giving up on this site; the usual approach walk still owns travel.
    if let i = graph.nearestNode(to: CGPoint(city: foot), within: 12, where: { n in
      guard n.deckOrd == 0, n.kind == .sidewalk || n.kind == .apron || n.kind == .park else { return false }
      let q = SIMD3(Float(n.x), Float(n.y), Float(n.z))
      return !taken(q) && world.motion.walkable(from: q, to: q, field: world.field)
    }) {
      let n = graph.nodes[i]
      reservedFrontage.append(n.point)
      return .init(Float(n.x), Float(n.y), Float(n.z))
    }
    return foot
  }
  private func updateActivities(_ policy: CityWorldPolicy, _ extras: [CityActivityCitizen], beat: Double, world: WorldSnapshot?, stepped: Bool, vehiclesInCrosswalks: Set<Int>) -> Bool {
    var changed = false
    nextActivityIDs.removeAll(keepingCapacity: true)
    nextActivityIDs.reserveCapacity(max(extras.count, activityIDs.count))
    reservedFrontage.reset()
    let time = drivers.reduceMotion ? 0 : beat, nav = graph, hazard = stimuli
    func stage(_ c: CityActivityCitizen, door: Int? = nil, home: Int? = nil) {
      let id: String
      if door != nil, drivers.leisureIDs != nil, c.role != .corgi {
        guard let resident = occupants[c.id] else { return }; id = resident
      } else { id = c.id }
      if let plot = c.pose.plotID, shellLost(plot) || door != nil && vacancies.contains(plot) { return }
      let current = agents[id], present = current != nil
      let old = current ?? recall(id)
      guard nextActivityIDs.insert(id).inserted, old?.danger != true else { return }
      var p = c.sample(time: time, reduceMotion: drivers.reduceMotion)
      if !p.afloat, p.scaffoldLift == nil, let world {
        let foot = SIMD3(Float(p.foot.x), Float(p.foot.y), Float(p.foot.z))
        if var free = world.motion.standingRoom(foot, world.field) {
          if p.kind == .worksQueue || c.managedByLedger && p.kind == .telemetry && (p.state == .idle || p.state == .wait || p.jobID != nil) {
            free = reserveFrontage(free, world: world)
          }
          p.foot = .init(x: CGFloat(free.x), y: CGFloat(free.y), z: CGFloat(free.z)) } }
      if let owner = p.partnerID {
        if door != nil, drivers.leisureIDs != nil, guests[owner] == nil, occupants[owner] == nil { return }
        p.partnerID = guests[owner]?.id ?? occupants[owner] ?? owner }
      if door != nil { let dark = p.plotID.flatMap { drivers.ruinTiers[$0] }?.dark == true
        p.opacity = dark || (p.kind == .kite && !policy.kitesFlying) ? 0 : p.kind == .cafe ? policy.cafePatronOpacity : policy.lawnLeisureOpacity }
      let a = old ?? agent(id, c.role, .activity)
      let transfer = !present || a.job != .activity || a.activity?.kind != p.kind || a.activity?.plotID != p.plotID
        || (a.activity?.scaffoldLift == nil) != (p.scaffoldLift == nil)
      if transfer {
        a.approaches = nil; a.bypass.removeAll(keepingCapacity: true)
        (a.home, a.leisureDoor, a.role, a.job) = (home ?? access(p), door, c.role, .activity)
        (a.camp, a.packEnd, a.deferred, a.tripIndex) = (nil, nil, nil, 0)
        if old == nil { a.node = a.home; agents[id] = a }
        changed = true }
      // A moving inspection/queue target can leave the arrival radius during the walk.
      // Being on site permits tracking it; proximity determines the pose, not eligibility.
      let onSite = !a.moving && a.deferred == nil && (a.home == nil || a.node == a.home)
        && (a.leisureDoor == nil || a.pose.dwell == .infinity)
      let place = old == nil || a.aboard && !transfer || (a.free && a.closing == nil && onSite && !evacuating && hazard.threat(at: a.point) == nil)
      if let door, lastDate != nil, !drivers.reduceMotion, old == nil || a.leavingLeisure {
        (a.activity, a.leavingLeisure) = (c.pose, false)
        if old == nil {
          emerge(a, at: door, world)
          a.plotID = c.pose.plotID
          hold(a, Double(a.seed & 15) * 0.09)
        } else if !evacuating { begin(a) }
        return }
      a.leavingLeisure = false
      (a.activity, a.managed) = (p, c.managedByLedger)
      // Reduced motion freezes walking, but a changed work assignment still
      // needs its static pose. Never strand recalled staff mid-route forever.
      let stillAssignment = drivers.reduceMotion && c.managedByLedger && !a.danger
      if stillAssignment { a.walk = .init(); a.node = a.home; a.deferred = nil; a.speed = 0 }
      if transfer && old != nil && !a.aboard && !stillAssignment {
        if let ord = world?.field.island(at: a.point), !a.walk.airborne,
           a.node.map({ Int(nav.nodes[$0].deckOrd) }) != ord {
          a.node = nav.nearestNode(to: a.point, within: Self.approachRadius) { Int($0.deckOrd) == ord }
        } else if a.node == nil { a.node = nav.nearestNode(to: a.point, within: Self.approachRadius) { _ in true } }
        if a.home != nil { begin(a); return }
        hold(a, .infinity) }
      // A counter can be inside a shop's static footprint, with no direct
      // sightline to the sidewalk. A reassigned patron is not already there.
      // Travel across town on the street network, then use the local corner
      // solver only for the final approach from the nearest open frontage.
      if place, old != nil, !stillAssignment, !a.aboard,
         a.point.cityDistance(p.point) > Self.approachRadius,
         a.home.map({ nodePoint($0).cityDistance(p.point) > Self.approachRadius }) ?? true,
         let start = a.node.flatMap({ nav.nodes[$0].deckOrd == 0 ? nil : $0 }) ?? curb(a.point),
         let end = curb(p.point), start != end {
        a.node = start; a.home = end
        begin(a)
        return
      }
      if place || stillAssignment {
        let target = SIMD3(Float(p.point.x), Float(p.point.y), Float(p.foot.z))
        if old == nil || a.aboard || stillAssignment {
          a.body.p = target
          if old == nil || stillAssignment { a.body.prev = target }
        } else if stepped, a.body.lastStep == clock.step, a.body.stride == 1 {
          // Queue and inspection targets move. Drop a stale corner as soon as
          // the new position is directly reachable, including after a reversal.
          if !a.bypass.isEmpty, let world, world.motion.walkable(from: a.body.p, to: target, field: world.field, radius: CGFloat(a.body.kind.trait.radius)),
             nav.permits(a.point, p.point, exiting: true), hazard.canTraverse(from: a.point, to: p.point) {
            a.bypass.removeAll(keepingCapacity: true)
          }
          let d = (a.bypass.last ?? target) - a.body.p, length = simd_length(d)
          let budget: Float = length == 0 ? 0 : max(0, Float(speed(a) * WorldClock.dt) - simd_distance(a.body.p, a.body.prev))
          let travel = min(length, budget)
          if p.state == .walk, let world, length > a.body.kind.trait.radius, travel > 0,
             a.progress.observe(-1 - a.bypass.count, distance: length, request: budget, radius: a.body.kind.trait.radius),
             !world.motion.walkable(from: a.body.p, to: target, field: world.field, radius: CGFloat(a.body.kind.trait.radius)) {
            // Unlike a bench, an orbit is not a fixed destination. Recompute for
            // the current phase rather than holding a corner from the old phase.
            detour(a, to: target, world: world)
            a.progress = .init()
          } else if travel > 0 {
            let q = a.body.p + d * (travel / length), end = CGPoint(city: q)
            if let world, !world.motion.walkable(from: a.body.p, to: q, field: world.field, radius: CGFloat(a.body.kind.trait.radius)) {
              detour(a, to: target, world: world)
            } else if nav.permits(a.point, end, exiting: true), hazard.canTraverse(from: a.point, to: end),
                      traffic.permitsStep(from: a.point, to: end, at: stepDate, vehiclesInCrosswalks: vehiclesInCrosswalks) {
              var probe = a.body; probe.p = q
              if world?.motion.occupancy.overlapsDisc(probe) != true {
                a.body.p = q; a.speed = CGFloat(travel) / WorldClock.dt
                if travel == length, !a.bypass.isEmpty { a.bypass.removeLast() }
              } else if let world, p.state == .walk {
                // A corner is a guide, not a single-seat destination. Approach
                // along its free shoulder instead of waiting for perfect alignment.
                let side = SIMD3(-d.y, d.x, 0) * (travel / length)
                for turn in 0..<4 {
                  let tangent = turn.isMultiple(of: 2) ? side : -side
                  let v = turn < 2 ? (q - a.body.p + tangent) * 0.70710677 : tangent
                  probe.p = a.body.p + v
                  let here = CGPoint(city: probe.p)
                  guard !world.motion.occupancy.overlapsDisc(probe), nav.permits(a.point, here, exiting: true),
                        hazard.canTraverse(from: a.point, to: here), world.motion.walkable(from: a.body.p, to: probe.p, field: world.field, radius: CGFloat(a.body.kind.trait.radius)),
                        traffic.permitsStep(from: a.point, to: here, at: stepDate, vehiclesInCrosswalks: vehiclesInCrosswalks) else { continue }
                  let support = world.motion.support(probe.p, world.field)
                  guard support.surface == .ground, abs(support.z - probe.p.z) < 0.01 else { continue }
                  a.body.p = probe.p; a.speed = CGFloat(simd_length(v)) / WorldClock.dt
                  break
                }
              } } }
          else if length == 0, !a.bypass.isEmpty { a.bypass.removeLast() } }
        (a.heading, a.plotID) = (p.heading, p.plotID)
        a.pose = .init(reason: p.reason, state: p.state, emote: p.emote, partner: a.pose.partner) } }
    for plot in leisurePlots { for (citizen, home) in plot.seats.prefix(plot.limit) where guests[citizen.id] == nil {
      stage(citizen, door: plot.door, home: home) } }
    for c in extras { stage(c) }
    // Only the departing seats can request a return route. Their order must
    // not depend on the hash seed when several compete for the last slot.
    for id in activityIDs.lazy.filter({ !self.nextActivityIDs.contains($0) }).sorted() {
      guard let a = agents[id], a.activity != nil else { continue }
      if let door = a.leisureDoor, !drivers.reduceMotion {
        if !a.leavingLeisure { a.leavingLeisure = true; if a.free { begin(a) } }
        if a.danger || a.moving || a.point.cityDistance(nodePoint(door)) > 0.001 { nextActivityIDs.insert(id); continue }
      } else if !a.aboard, a.danger || a.closing != nil && a.moving ||
          (a.activity?.opacity ?? 0) > 0 && (evacuating || hazard.threat(at: a.point) != nil) { a.activity?.opacity = 0
        nextActivityIDs.insert(id); continue }
      retire(id); changed = true }
    swap(&activityIDs, &nextActivityIDs)
    return changed }
  private func retarget(previous: CityAgentDrivers, events: ArraySlice<StampedWorldEvent>, incoming: [CityActivityCitizen], world: WorldSnapshot?) { guard !graph.nodes.isEmpty else { return }
    let next = drivers
    let census = population ?? baselineCensus(next)
    var live = Set<String>()
    for plot in previous.activePlotIDs where !next.activePlotIDs.contains(plot) { eventJobs[plot] = nil }
    let busy = Set(next.busyPlotIDs)
    for stamped in events {
      switch stamped.event {
      case let .jobStarted(job, plots, _, _):
        for plot in plots where plotByID[plot]?.civic == false { eventJobs[plot] = job.id }
      case let .jobCompleted(job, plots, _, _, _), let .jobFailedOrCancelled(job, plots, _):
        for plot in plots where eventJobs[plot] == job.id { eventJobs[plot] = nil }
      default: break } }
    let own = Set(next.ownJobPlotIDs), active = Set(next.activePlotIDs).union(own).union(eventJobs.keys)
    func priority(_ p: String) -> Int { (next.arrivals[p] == nil ? 0 : 4) + (own.contains(p) ? 2 : 0) + (busy.contains(p) ? 1 : 0) }
    deliveryPlots = active.filter { plotByID[$0]?.civic == false }.sorted {
      (priority($0), next.arrivals[$0] ?? .distantPast, $1) > (priority($1), next.arrivals[$1] ?? .distantPast, $0) }
    priorityCount = deliveryPlots.prefix { priority($0) > 0 }.count
    worksStops = next.civicPlotIDs.compactMap { graph.islandLanding(forPlot: $0) }
    if worksStops.isEmpty { worksStops = worksNodes }
    let occupied = plotByID.keys.filter { plotByID[$0]?.built == true && plotByID[$0]?.civic == false
      && !vacancies.contains($0) && next.ruinTiers[$0] == nil && !next.drainedPlotIDs.contains($0) }.sorted()
    let blocks = deliveryPlots.filter(occupied.contains), sites = blocks.isEmpty ? occupied : blocks
    var seeded = Set<Int>()
    // A posting belongs to its incumbent until either disappears. Indexing
    // the shrinking manifest directly used to reassign every later actor
    // (including walkers halfway down a long edge) when ONE person left.
    districtNodes = sites.compactMap { graph.doorway(forPlot: $0) }
    let excess = max(0, census.leisure - leisurePlots.reduce(0) { $0 + min($1.limit, $1.seats.count) })
    let visitors = max(0, census.campers - campers.values.reduce(0) { $0 + $1.count }) + 2
    let count = census.scholars
    let previousSeats = occupants
    occupants.removeAll(keepingCapacity: true)
    var free = Set(next.leisureIDs ?? [])
    let seats = leisurePlots.lazy
      .filter { !self.vacancies.contains($0.id) && !self.shellLost($0.id) }
      .flatMap { $0.seats.prefix($0.limit) }.map(\.citizen).filter { $0.role != .corgi }
    var shifts = [(String, Int)]()
    if let manifest = next.leisureIDs {
      for (i, deck) in decks.enumerated() where !next.drainedPlotIDs.contains(deck.plot) && !shellLost(deck.plot) {
        if (districts[deck.plot]?.busy ?? 0) == 0 { shifts.append(("deck-\(deck.plot)", i)) }
      }
      var postings = shifts.map { $0.0 } + seats.map(\.id)
      func add(_ prefix: String, _ n: Int) {
        for i in 0..<n where postings.count < manifest.count { postings.append("\(prefix)-\(i)") }
      }
      add("stroller", census.strollers + excess); add("worker", census.commuters); add("courier", census.couriers)
      add("visitor", visitors); add("researcher", count / 2); add("scholar", (count + 1) / 2); add("dogwalker", census.pairs)
      for post in postings {
        if let id = previousSeats[post], free.remove(id) != nil { occupants[post] = id }
      }
      var people = manifest.lazy.filter { free.contains($0) }.makeIterator()
      for post in postings where occupants[post] == nil {
        guard let id = people.next() else { break }
        occupants[post] = id
      }
    }
    @discardableResult func cast(_ proposedID: String, _ role: AgentArchetype, _ slot: Int, _ job: Job, _ node: Int?) -> Agent? {
      let id: String
      if role != .corgi, next.leisureIDs != nil {
        guard let person = occupants[proposedID] else { return nil }
        id = person
      } else { id = proposedID }
      live.insert(id)
      if let a = recall(id) { a.role = role; reassign(a, job); return a }
      if let node {
        switch job {
        case .deck: assign(id, role, job, node); return agents[id]
        default: break
        }
      }
      func safe(_ i: Int) -> Bool {
        let p = nodePoint(i)
        guard graph.permits(p, p), stimuli.isRefuge(p, from: p) else { return false }
        guard let world else { return true }
        let q = SIMD3(Float(p.x), Float(p.y), Float(graph.nodes[i].z))
        return world.motion.walkable(from: q, to: q, field: world.field) }
      let pool: [Int]
      if case .promenade = job { pool = streetIDs }
      else { pool = districtNodes.isEmpty || slot.isMultiple(of: 4) ? streetIDs : districtNodes }
      let rotated = (0..<pool.count).lazy.map { pool[(slot * 17 + $0) % pool.count] }
      let preferred = lastDate != nil ? stopOn(districtNodes, slot) ?? graph.transitHub : node
      let start = preferred.flatMap { !seeded.contains($0) && safe($0) ? $0 : nil }
        ?? rotated.first { !seeded.contains($0) && safe($0) }
        ?? streetIDs.first { !seeded.contains($0) && safe($0) }
        ?? rotated.first(where: safe) ?? streetIDs.first(where: safe)
      if let start { seeded.insert(start) }
      assign(id, role, job, start)
      if lastDate != nil { agents[id]?.body.opacity = 0 }; return agents[id] }
    for (post, i) in shifts {
      let deck = decks[i]
      cast(post, deck.resident, 0, .deck(i, 0), deck.circuit[0])
    }
    for i in 0..<(census.strollers + excess) { cast("stroller-\(i)", .visitor, i+40, .promenade(i < excess ? .plaza : .street, i), nil) }
    for i in 0..<census.commuters {
      if let a = cast("worker-\(i)", .worker, i + 23, i < 2 ? .hub(i) : .promenade(.district, i), i < 2 ? stopOn(worksStops, i) : nil), let goal = a.spill, next.pedestrianUmbrellas || !available(goal) { begin(a) } }
    for i in 0..<census.couriers {
      if let a = cast("courier-\(i)", .courier, i + 16, .courier(i), i < 2 ? stopOn(worksStops, i) : nil), let p = a.plotID, !deliveryPlots.contains(p), a.free, !crossing(a) { courier(a, i, false) } }
    for i in 0..<visitors { let port = portOpen && i < 2, stop: CityVoxelWaterfront.Stop = i == 0 ? .bench : .waiting
      cast("visitor-\(i)", .visitor, i + 31, port ? .portVisitor(i) : .promenade(.plaza, i), port ? graph.waterfront[stop] : nil) }
    for role in [AgentArchetype.researcher, .scholar] { let scholar = role == .scholar, partner = scholar ? "researcher" : "scholar"
      for i in 0..<(scholar ? (count + 1) / 2 : count / 2) {
        let social = i < chatPairs.count, job: Job = social ? .social("\(partner)-\(i)", i) : .promenade(.district, i)
        cast("\(role.rawValue)-\(i)", role, i + (scholar ? 54 : 0), job, social ? seat(i, role) : nil) } }
    for i in 0..<census.pairs { let job = Job.promenade(.park, i)
      if let owner = cast("dogwalker-\(i)", .visitor, 42+i, job, stopOn(petNodes, 2*i)) {
        cast("corgi-\(i)", .corgi, i, job, stopOn(petNodes, 2*i+1))?.handlerID = owner.id } }
    let incomingIDs = Set(incoming.lazy.map(\.id))
    for id in ambient where !live.contains(id) && !next.roster.memberIDs.contains(id) && !crewWalkers.contains(id) && !activityIDs.contains(id)
      && !incomingIDs.contains(id) { retire(id) }
    ambient = live; refresh() }
  private func reviewOnlookers(recruit: Bool, hazardsUnchanged: Bool) { guard hasOnlookers || recruit else { return }
    let incidents = evacuating ? [] : stimuli.stimuli.filter { $0.kind == .fire || $0.kind == .wreck || $0.kind == .outbreak }
    guard hasOnlookers || !incidents.isEmpty else { return }
    takenPosts.removeAll(keepingCapacity: true)
    let nav = graph, hazard = stimuli
    func safe(_ p: WatchPost) -> Bool { let start = nav.nodes[p.node].point
      return nav.permits(start, p.foot) && hazard.threat(at: start) == nil
        && hazard.isRefuge(p.foot, from: start) && hazard.canTraverse(from: start, to: p.foot) }
    for a in roster { guard let (s, p) = a.watch else { continue }
      if a.free, a.closing == nil, a.deferred == nil, let live = incidents.first(where: {
        $0.kind == s.kind && $0.center.cityDistance(s.center) < 4
          && (hazardsUnchanged && $0 == s || ($0.radius + 1...$0.radius + 22).contains(p.foot.cityDistance($0.center)) && safe(p))
      }) { a.watch = (live, p); takenPosts.append((live, p)); continue }
      a.watch = nil
      if a.deferred?.end == p.foot { a.deferred = nil }
      if a.free, a.closing == nil, !crossing(a) { begin(a) } else if a.free { a.arrival.dwell = 0 } }
    // Always release unsafe posts, but don't retry unreachable routes on every crosswalk update.
    guard recruit else { hasOnlookers = !takenPosts.isEmpty; return }
    nextRecruit = stepDate + 1
    for s in incidents where !drivers.reduceMotion {
      var needed = SiteState.audienceLimit - takenPosts.count(where: { $0.0 == s })
      guard needed > 0 else { continue }
      let band = s.radius + 1...s.radius + 22
      watchCandidates.removeAll(keepingCapacity: true)
      for p in watchPosts { let d = p.foot.cityDistance(s.center)
        if band.contains(d) { watchCandidates.append((d, p)) } }
      watchCandidates.sort { ($0.distance, $0.post.node) < ($1.distance, $1.post.node) }
      let subject = s.kind == .fire ? "the fire" : s.kind == .wreck ? "the crash" : "the quarantine cordon"
      let going = "Walking over to see \(subject)", watching = "Watching \(subject)"
      for (_, p) in watchCandidates where !takenPosts.contains(where: { $0.1.foot.cityDistance(p.foot) < 1.8 }) && safe(p) {
        if plans.searches == 12 { break }
        guard let a = nearest(56, { a, _ in
          guard a.free, a.watch == nil, a.closing == nil, !a.studying, !a.waiting, case let .promenade(c, _) = a.job, c != .park else { return nil }
          return a.point.cityDistance(p.foot)
        }), plan(a, .init(goal: p.node, reason: going, arrival: .init(reason: watching, emote: "emote.wonder"), end: p.foot)) else { continue }
        (a.watch, a.deferred) = ((s, p), nil); takenPosts.append((s, p)); needed -= 1
        if needed == 0 { break } } }
    hasOnlookers = !takenPosts.isEmpty }
  private func stopOn(_ nodes: [Int], _ i: Int) -> Int? { nodes.isEmpty ? graph.transitHub : nodes[i % nodes.count] }
  private func seat(_ i: Int, _ role: AgentArchetype) -> Int { role == .scholar ? chatPairs[i].1 : chatPairs[i].0 }
  private func curb(_ p: CGPoint) -> Int? { graph.nearestNode(to: p, kinds: [.sidewalk, .apron, .crosswalk]) }
  private func checked(_ p: CGPoint, _ i: Int) -> (CGPoint, CGFloat)? { graph.isClear(segmentFrom: p, to: nodePoint(i)) ? (p, graph.nodes[i].z) : nil }
  func evacuate(at p: CGPoint, count: Int, incident: String) {
    for i in 0..<count { let id = "escape-\(incident)-\(i)"
      let q = p.applying(.init(translationX: (CGFloat(i % 10) - CGFloat(min(10, count) - 1) / 2) * 0.9, y: (CGFloat(i / 10) - CGFloat((count - 1) / 10) / 2) * 0.9))
      guard let n = curb(q), let start = checked(q, n) else { continue }
      assign(id, .visitor, .promenade(.street, i), n, start)
      guard let a = agents[id] else { continue }
      a.body.panic = 2; a.deferred = nil
      if let target = field(.refuge)?.destination(n) { _ = intent(a, target, .init(reason: "Taking cover", dwell: 8), flow: .refuge) } }
    refresh() }
  private func assign(_ id: String, _ role: AgentArchetype, _ job: Job, _ i: Int?, _ start: (CGPoint, CGFloat)? = nil, restart: Bool = false) {
    if let a = recall(id) { a.role = role; return reassign(a, job, restart: restart) }
    guard let i else { return }
    let crew = crewWalkers.contains(id), a = agent(id, role, job), n = graph.nodes[i]
    if crew && start == nil { pendingEntrances[id] = i }
    (a.point, a.z) = start ?? (n.point, n.z)
    (a.node, agents[id]) = (i, a)
    a.body.prev = a.body.p
    if !evacuating || crew { begin(a) } }
  private func reassign(_ a: Agent, _ job: Job, restart: Bool = false) { guard restart || a.job != job else { return }
    activityIDs.remove(a.id)
    (a.activity, a.home, a.approaches, a.managed, a.camp, a.packEnd) = (nil, nil, nil, false, nil, nil)
    (a.job, a.tripIndex, a.speed, a.deferred, a.leisureDoor, a.leavingLeisure) = (job, 0, 0, nil, nil, false)
    if a.free { begin(a) } }
  enum Handoff: Equatable { case walking, arrived, noRoute }
  private func handoff(_ a: Agent, to target: Int) -> Handoff {
    if a.moving || !a.free || a.deferred != nil { return .walking }
    return a.node == target ? .arrived : .noRoute }
  func guideParty(id: String, job: String, plot: String, own: Bool, from access: CGPoint, since date: Date) -> Handoff {
    guide(id, plot, own, date, .dispatched(plot, job), access) }
  func guideBreak(id: String, plot: String, own: Bool, at date: Date) -> Handoff { guide(id, plot, own, date, .crewBreak(plot), nil) }
  func guideExit(id: String, plot: String, own: Bool, to access: CGPoint, since date: Date) -> Handoff {
    if crewWalkers.contains(id), let a = agents[id], case let .crewExit(p, target, destination) = a.job, p == plot, destination == access {
      return handoff(a, to: target) }
    guard let door = graph.doorway(forPlot: plot) ?? graph.islandLanding(forPlot: plot), let target = curb(access) else { return .noRoute }
    if stageParty(id, own, date, .crewExit(plot, target, access), door) { return .walking }
    return agents[id].map { handoff($0, to: target) } ?? .noRoute }
  private func guide(_ id: String, _ plot: String, _ own: Bool, _ date: Date, _ job: Job, _ access: CGPoint?) -> Handoff {
    guard let door = graph.doorway(forPlot: plot) ?? (access == nil ? nil : graph.islandLanding(forPlot: plot)),
        access != nil || patrolStops[plot].map({ $0 != door }) == true else { return .noRoute }
    func matches(_ current: Job) -> Bool { if case let .dispatched(p, _) = current { access != nil && p == plot } else { current == job } }
    if crewWalkers.contains(id), let a = agents[id], matches(a.job) { let held = !a.free || a.moving
      if !held, a.node == door, access != nil || a.tripIndex > 1 { return .arrived }
      return access == nil || held || a.deferred != nil ? .walking : .noRoute }
    guard let i = access == nil ? door : access.flatMap(curb) else { return .noRoute }
    if stageParty(id, own, date, job, i, access.flatMap { checked($0, i) }) { return .walking }
    guard access != nil, let a = agents[id], matches(a.job) else { return .noRoute }
    return handoff(a, to: door) }
  private func stageParty(_ id: String, _ own: Bool, _ date: Date, _ job: Job, _ i: Int, _ start: (CGPoint, CGFloat)? = nil) -> Bool {
    if id.hasPrefix("p-"), let labor, labor.people[id] == nil { return false }
    activityIDs.remove(id)
    crewWalkers.insert(id)
    (firstWalkStep[id], crewRosterChanged) = (date, true)
    // A recalled resident may still hold the completed trip for this very same job.
    assign(id, own ? .own : .researcher, job, i, start, restart: true)
    return agents[id]?.moving == true || agents[id]?.deferred != nil }
  fileprivate var marketCamps: [CGPoint] { campgrounds }

  fileprivate func guideShift(_ id: String, plot: String, slot: Int, own: Bool, at date: Date) -> Bool {
    guard let i = deckIndices[plot], slot < decks[i].stations else { return false }
    let job = Job.deck(i, slot)
    if crewWalkers.contains(id), agents[id]?.job == job { return true }
    let circuit = decks[i].circuit, start = circuit[slot * circuit.count / decks[i].stations]
    _ = stageParty(id, own, date, job, start)
    if !own { agents[id]?.role = slot.isMultiple(of: 3) ? SiteState.inspection.role : SiteState.service.role }
    return agents[id]?.job == job
  }
  fileprivate func campOf(_ id: String) -> Int? { agents[id]?.camp }

  fileprivate func guideMarket(_ id: String, venue: ErrandMarket.Venue, plot: String?, point: CGPoint,
                               state: AgentState, reason: String, at date: Date) -> Handoff {
    let target: Int?
    if case .repair = venue, let plot { target = graph.doorway(forPlot: plot) }
    else { target = curb(point) ?? graph.nearestNode(to: point, kinds: [.park, .sidewalk]) }
    guard let target else { return .noRoute }
    let job = Job.market(venue, target, plot, state, reason)
    if crewWalkers.contains(id), let a = agents[id], a.job == job { return handoff(a, to: target) }
    guard let start = agents[id]?.node ?? agents[id].flatMap({ curb($0.point) }) ?? plot.flatMap({ graph.doorway(forPlot: $0) }) ?? graph.transitHub else { return .noRoute }
    let walking = stageParty(id, false, date, job, start)
    agents[id]?.role = .worker
    return walking ? .walking : agents[id]?.node == target ? .arrived : .noRoute
  }

  fileprivate func repairOnRoof(_ id: String, at plot: CityPlot, index: Int) {
    guard let a = agents[id], a.free, !a.moving,
          let roof = plot.buildings.lazy.map({ CityVoxelBuildings.worldBounds(plot: plot, building: $0) })
            .first(where: { $0.maxX - $0.minX >= 3.2 && $0.maxY - $0.minY >= 3.2 }) else { return }
    let width = roof.maxX - roof.minX - 3, depth = roof.maxY - roof.minY - 3
    let hash = SplitMix64.mix(UInt64(index))
    let x = roof.minX + 1.5 + width * CGFloat(hash & 255) / 256
    let y = roof.minY + 1.5 + depth * CGFloat((hash >> 8) & 255) / 256
    a.point = .init(x: x, y: y); a.z = roof.maxZ
    a.heading = a.facing(.init(x: (roof.minX + roof.maxX) / 2, y: (roof.minY + roof.maxY) / 2))
    a.body.prev = a.body.p
  }

  fileprivate func relay(_ id: String, from source: CityPlot, to destination: CityPlot, reason: String, at date: Date) -> Bool {
    guard let start = graph.islandLanding(forPlot: source.id) ?? graph.doorway(forPlot: source.id),
          let end = graph.islandLanding(forPlot: destination.id) ?? graph.doorway(forPlot: destination.id), start != end else { return false }
    let job = Job.relay(start, end, source.id, reason)
    if crewWalkers.contains(id), agents[id]?.job == job { return true }
    _ = stageParty(id, false, date, job, start)
    guard let a = agents[id], a.job == job else { return false }
    a.role = .courier
    return true
  }

  fileprivate func wander(_ id: String, in camp: Int, at date: Date) -> Bool {
    guard graph.campLoops.indices.contains(camp), let start = agents[id]?.node ?? graph.campLoops[camp].first else { return false }
    if crewWalkers.contains(id), agents[id]?.job == .wandering(camp) { return true }
    return stageParty(id, false, date, .wandering(camp), start)
  }

  fileprivate func retainParties(swapping live: inout Set<String>) { for id in crewWalkers where !live.contains(id) {
      (firstWalkStep[id], pendingEntrances[id], crewRosterChanged) = (nil, nil, true)
      if let a = agents[id], case .market(.repair, _, _, _, _) = a.job, let n = a.node {
        let node = graph.nodes[n]
        a.point = node.point; a.z = node.z; a.body.prev = a.body.p
      }
      if let a = agents[id], a.camp != nil {
        switch a.job {
        case .market, .wandering:
          if let home = a.node ?? curb(a.point) { reassign(a, .camp(home, nil)); continue }
        default: break
        }
      }
      retire(id) }
    swap(&crewWalkers, &live)
    if crewRosterChanged { refresh() }
    crewRosterChanged = false }
  private func healthy(_ n: Node) -> Bool { guard n.kind == .doorway, let p = n.plotID, plotByID[p]?.built == true else { return false }
    return drivers.ruinTiers[p] == nil && !drivers.drainedPlotIDs.contains(p) }
  private func field(_ key: FlowClass) -> FlowCache.Field? {
    if let hit = flows.cached(key) { return hit }
    let graph = graph, hazard = stimuli
    let calm = hazard.isEmpty, closures = graph.closures
    return flows.field(key, graph: graph, sources: {
      switch key {
      case .door(let i): [i]
      case .camp: graph.campSeats
      case .transit: graph.transitHub.map { [$0] } ?? []
      case .waterfront: graph.waterfront.values.sorted()
      case .refuge: graph.nodes.compactMap { n in
        (healthy(n) || warded(n.point) || n.kind == .park) && hazard.isRefuge(n.point, from: n.point) ? n.id : nil }
      }
    }, allowing: { !closures.blocks($0, $1) && (calm || hazard.canTraverse(from: $0, to: $1)) }) }
  private func intent(_ a: Agent, _ goal: Int, _ arrival: Arrival, end: CGPoint? = nil, flow key: FlowClass? = nil) -> Bool {
    guard let start = a.node else { return false }
    let n = graph.nodes[goal], kind = a.needsPath ? nil : key ?? (n.kind == .doorway || n.kind == .islandLanding ? .door(goal) : nil)
    var route: [Int] = []
    if kind == nil && start != goal {
      if graph.neighbors[start].contains(goal) && stimuli.allowsLink(graph.nodes[start], n) { route = [goal] }
      else {
        guard plans.admit(a.body.id) else { return false }
        guard !walkLinks.unreachable(from: start, to: goal),
              let path = graph.waypoints(from: start, to: goal, scratch: &pathScratch, cache: &walkLinks,
                                         hazards: stimuli, rememberExhaustion: true) else { return false }
        route = path } }
    a.needsPath = false
    a.walk.stop(); a.walk.nodes = route; a.walk.intent.request(goal, a.danger ? .emergency : .scheduled); a.walk.end = end
    if let end { let foot = a.activity?.foot
      a.walk.stops = [.init(x: end.x, y: end.y, z: foot?.cityFoot == end ? foot!.z : n.z)] }
    a.arrival = arrival
    a.body.ctl = kind.map(Locomotion.Controller.flow) ?? .seek(.init(Float(n.x), Float(n.y), Float(n.z)))
    if start == goal && a.point.cityDistance(end ?? n.point) < 0.001 { arrive(a) }
    else { walkFrom(a, start) }
    return true }
  private func walkFrom(_ a: Agent, _ start: Int) {
    a.bypass.removeAll(keepingCapacity: true)
    if a.point.cityDistance(nodePoint(start)) > 0.001 {
      // Replanning in the middle of an unchanged edge must not march back
      // to its tail. Retain the current approach wherever it is visible.
      var next = a.walk.nodes.last
      if next == nil, case .flow(let key) = a.body.ctl { next = field(key)?.hop(start) }
      if let next, next != start, graph.traversal(start, next) == .sidewalk,
         graph.nodes[start].kind != .crosswalk, graph.nodes[next].kind != .crosswalk,
         graph.isClear(segmentFrom: a.point, to: nodePoint(next)), stimuli.canTraverse(from: a.point, to: nodePoint(next)) {
        a.walk.next = next
        if a.walk.nodes.last == next { a.walk.nodes.removeLast() }
      } else { a.walk.next = start }
    }
    (a.pose.state, a.pose.dwell) = (.walk, 0) }
  private func go(_ a: Agent, _ goal: Int?, _ reason: String, _ dwell: Double = .infinity, _ state: AgentState = .idle,
          _ rest: String? = nil, plot: String? = nil, emote: String? = nil, partner: String? = nil, end: CGPoint? = nil) { guard let goal else { return hold(a) }
    a.plotID = plot
    let pose = Arrival(reason: rest ?? reason, state: state, dwell: dwell, emote: emote, partner: partner)
    send(a, .init(goal: goal, reason: reason, arrival: pose, end: end)) }
  private func send(_ a: Agent, _ trip: Trip, rerouting: Bool = false) {
    if !rerouting && trip.goal != a.goal { a.course.newAssignment(); a.transfer = .init() }
    a.deferred = trip
    guard a.free else { return }
    if !rerouting && !stimuli.isEmpty && crossing(a) { (a.review, reviewCrossings) = (true, true) }
    else if plan(a, trip) { a.deferred = nil }
    else { hold(a, .infinity, waiting: true) } }
  private func plan(_ a: Agent, _ trip: Trip) -> Bool { let end = nodePoint(trip.goal)
    guard stimuli.threat(at: trip.end ?? end) == nil, trip.end.map({
      graph.permits(end, $0) && stimuli.canTraverse(from: end, to: $0)
    }) != false else { return false }
    a.pose.reason = trip.reason
    return intent(a, trip.goal, trip.arrival, end: trip.end) }
  private func current(_ a: Agent) -> Trip? { a.goal.map { .init(goal: $0, reason: a.pose.reason, arrival: a.arrival, end: a.walk.end) } }
  private func hold(_ a: Agent, _ dwell: Double = 2, waiting: Bool = false) {
    let reason = waiting ? "Waiting for a clear sidewalk" : a.pose.reason
    a.outing = .init()
    a.bypass.removeAll(keepingCapacity: true)
    a.walk.stop(); a.body.ctl = .hold; a.pose = .init(reason: reason, dwell: dwell) }
  private func crossing(_ a: Agent) -> Bool { a.moving && !a.waiting && traffic.isOnCrosswalk(a.point) }
  private func warded(_ p: CGPoint) -> Bool { sanctuary.map { p.cityDistance($0.location ?? $0.center) <= $0.radius } == true }
  private func nearest(_ radius: CGFloat, _ score: (Agent, CGFloat) -> CGFloat?) -> Agent? { var best: Agent?, limit = radius
    for a in roster { if let d = score(a, limit), d < limit, !crossing(a) { (best, limit) = (a, d) } }
    return best }
  private func interrupt(_ a: Agent, preserve: Bool = true) { if preserve, a.deferred == nil, a.activity == nil || a.closing != nil { a.deferred = current(a) }
    hold(a, .infinity)
    (a.speed, a.cheer, a.leap) = (0, nil, nil) }
  private func resume(_ a: Agent) { let trip = a.deferred
    (a.evacuation, a.refuge, a.deferred) = (nil, nil, nil)
    if let trip { send(a, trip) } else { begin(a) } }
  private static let courtLanes = [-17, -8, 8, 17]
  private func replaceCourtiers(_ previous: CityCarcosaCourt?, with court: CityCarcosaCourt?) {
    for (i, lane) in Self.courtLanes.enumerated() { if let previous { agents.removeValue(forKey: "carcosa-\(previous.plotID)-\(i)") }
      guard let court else { continue }
      // These survivors start on the courtyard itself; an island in the canyon has no walkable shore link.
      let id = "carcosa-\(court.plotID)-\(i)", role: AgentArchetype = i == 0 ? .scholar : i == 3 ? .worker : .visitor
      let a = agent(id, role, .courtier(i)), still = drivers.reduceMotion
      (a.point, a.z, a.plotID) = (court.point(still ? 12 + 2 * (i & 1) : 33, lane), still ? court.paving : court.floor, court.plotID)
      a.heading = a.facing(court.throne)
      a.pose = .init(reason: "Drawn across the ruined courtyard", state: still ? .carcosaTrance : .wait, dwell: still ? 0.8 : 0.1 + Double(i) * 0.44)
      if still { (a.pallid, a.tripIndex) = (stepDate - 1, 2) }
      agents[id] = a
      if !still && i == 0 { begin(a) } }
    refresh() }
  private func courtProcession(_ a: Agent, _ i: Int, leg: Int) { guard let court = stimuli.king?.court else { return hold(a, .infinity) }
    if leg == 1 { (a.pallid, a.pose.dwell) = (stepDate, 0.58); return }
    let draw = leg == 0, lane = Self.courtLanes[i], beat = (leg + 3) % 5, bow = beat == 0
    let x = draw ? 23 : bow ? 11 + 2 * (i & 1) : beat == 1 || beat == 4 ? 21 : 35, y = lane + (draw ? 0 : beat == 2 ? 3 : beat == 3 ? -3 : 0)
    a.pose.state = draw ? .walk : .shamblePallid
    a.arrival = draw ? .init(reason: "Drawn to the footlights", state: .wait, dwell: 0) :
      .init(state: bow ? .carcosaTrance : .shamblePallid, dwell: bow ? 1.1 + Double(i) * 0.13 : (beat == 3 ? 0.53 : 0.16))
    a.walk.stop(); a.body.ctl = .script
    func waypoint(_ x: Int, _ y: Int) { let p = court.point(x, y)
      a.walk.stops.insert(.init(x: p.x, y: p.y, z: court.floor + CityVoxelEldritch.theaterRise(at: x)), at: 0) }
    if abs(a.z - court.floor) < 0.00001 && x < 29 { waypoint(33, lane); waypoint(30, lane); waypoint(28, lane) }
    if a.z > court.floor + 0.00001 && x > 33 { waypoint(28, y); waypoint(30, y); waypoint(33, y) }
    waypoint(x, y) }
  private func reviewPopulation(reroute: Bool, closing: Bool) {
    let hazard = stimuli, nav = graph
    func alert(_ a: Agent) -> Evacuation? { if evacuating { return .global }
      if case let .stimulus(kind, origin)? = a.evacuation, hazard.affects(origin, threat: kind) { return a.evacuation }
      return hazard.threat(at: a.point).map { .stimulus($0, a.point) } }
    reviewCrossings = false
    for dog in [false, true] { for a in dog ? pets : roster where a.dog == dog && !a.aboard && !a.courtier && !a.returned {
        let warning = handler(a)?.evacuation ?? alert(a), checked = a.review
        a.review = (checked || warning != nil || a.evacuation != nil) && crossing(a)
        if a.review { reviewCrossings = true; continue }
        guard let warning else { if a.evacuation != nil { resume(a) }
          else if (reroute || checked), let trip = a.deferred, checked || !a.waiting || !closing { send(a, trip) }
          else if reroute, a.waiting, let trip = current(a) { send(a, trip, rerouting: true) }
          continue }
        let new = a.evacuation != warning, goal = handler(a).flatMap { $0.refuge ?? $0.node }
        let stranded = a.refuge == nil || a.waiting || !a.moving && a.node != a.refuge
        guard new || reroute || stranded || goal != nil && goal != a.refuge else { continue }
        if !new, !stranded, let i = a.refuge, goal == nil || goal == i, !a.indoors || healthy(nav.nodes[i]),
           hazard.isRefuge(nav.nodes[i].point, from: a.point) { continue }
        if a.node == nil || stranded {
          let p = a.point
          a.node = nav.nearestNode(to: p, within: 12) { n in
            nav.permits(p, n.point, exiting: true) && hazard.canTraverse(from: p, to: n.point)
              && field(.refuge)?.destination(n.id) != nil } ?? a.node }
        let i = goal ?? a.node.flatMap { field(.refuge)?.destination($0) }
        interrupt(a, preserve: a.evacuation == nil)
        (a.evacuation, a.refuge) = (warning, i)
        if let i {
          let inside = healthy(graph.nodes[i]), reason = inside ? "Sheltering indoors" : warded(nodePoint(i)) ? "Sheltering beside the Golem’s runestones" : "Taking cover away from danger"
          a.pose.reason = warning.reason
          _ = intent(a, i, .init(reason: reason, state: inside ? .wait : .cower), flow: goal == nil ? .refuge : .door(i))
          if a.moving { a.speed = speed(a) } } } } }
  private var rush: Bool { drivers.pendingGPU + drivers.pendingCPU > 0 }
  private func speed(_ a: Agent) -> CGFloat {
    if a.courtier { return a.pallid == nil ? 3.4 : 0.78 + 0.23 * Motion.wave(a.body.travel(at: 1), hz: 6 / .pi, phase: Double(a.seed & 7)) }
    if a.evacuation != nil || a.body.panic > 0 { return a.dog ? 4.2 : 3.6 }
    if a.dog { return 2.15 }
    if case .crewBreak = a.job { return min(2.2, 2.25 * workPace(a)) }
    let base: CGFloat = switch a.job { case .jog: 3.4
    case .dispatched: 2.9
    case .promenade(.street, _): 1.9
    case .promenade(.park, _): 2.15
    default: a.role == .worker ? 2.4 : a.role == .courier ? (rush ? 3.2 : 2.5) : 2.25 }
    let person = a.hasLaborID ? labor?.people[a.id] : nil
    let years = person.map { LaborLedger.seniority($0.body.lifeAge) }
    let pace = years.map { 1.10 - 0.30 * $0 } ?? 1
    let weatherPace = drivers.pedestrianHurryFactor
    let cap: CGFloat = rush || base > 2.5 || weatherPace >= 1.35 ? 2.8 : 2.2 + (2.8 - 2.2) * Curve.ss(1, 1.35, weatherPace)
    let fatigue = Double(person?.body.fatigue ?? 0)
    return min(cap, base * drivers.pedestrianHurryFactor * workPace(a) * pace * (1 + 0.35 * (person?.severity ?? 0)))
      * (1 - 0.35 * Curve.ss(1.5, 3.5, fatigue)) * min(1, CityFootfall.speedFactor(a.seed)) }
  private func workPace(_ a: Agent) -> Double {
    guard let plot = a.plotID, !drivers.workerPace.isEmpty, !a.danger, a.camp == nil, a.managed || a.role == .worker || crewWalkers.contains(a.id) else { return 1 }
    return drivers.workerPace[plot] ?? 1 }
  private func celebrating(_ a: Agent) -> Bool {
    if !celebrationsReady {
      celebrationBounds.removeAll(keepingCapacity: true)
      for (id, date) in drivers.celebrations where (0...3.5).contains(stepDate.timeIntervalSince(date)) {
        if let plot = plotByID[id] { celebrationBounds.append(plot.bounds) }
      }
      celebrationsReady = true
    }
    return celebrationBounds.contains { $0.cityDistance(to: a.point) <= 6 } }
  private func saucer(_ a: Agent) -> CGPoint? {
    a.watch == nil && stimuli.notice?.contains(a.point) == true && !a.aboard && !a.indoors && stimuli.threat(at: a.point) == nil && !crossing(a) ? stimuli.notice?.center : nil }
  private func golem(_ a: Agent) -> CGPoint? {
    guard let p = golemWatch, a.watch == nil, a.available, a.closing == nil, a.point.cityDistance(p) < 15, !crossing(a),
          !crewWalkers.contains(a.id), a.activity?.kind != .scaffold else { return nil }; return p }
  private func paused(_ a: Agent) -> Bool { if a.danger || a.closing != nil || a.packEnd != nil { return false }
    return golem(a) != nil || saucer(a) != nil || a.dog && stepSeconds <= (a.leap ?? Self.past)
      || stepSeconds <= (a.cheer ?? Self.past) || celebrating(a) }
  private func detour(_ a: Agent, to target: SIMD3<Float>, world: WorldSnapshot) {
    a.bypass.removeAll(keepingCapacity: true)
    guard plans.admit(a.body.id) else { return }
    let deck = a.node.map { graph.nodes[$0].deckOrd != 0 } ?? false
    if let path = graph.footDetour(from: a.body.p, to: target, world: world, hazards: stimuli, onDeck: deck) {
      a.bypass = path
    } else if a.moving { reroute(a, world: world) }
  }
  private func reroute(_ a: Agent, world: WorldSnapshot?) {
    guard !a.walk.airborne else { return }
    if !a.free { a.review = true; reviewCrossings = true; return }
    if let goal = a.goal, a.outing.next == goal, !traffic.isOnCrosswalk(a.point) {
      stopAtShoulder(a)
      return
    }
    let nav = graph, hazard = stimuli, foot = a.body.p, p = CGPoint(city: foot)
    let deck = a.node.map { nav.nodes[$0].deckOrd } ?? 0, edges = nav.neighbors
    // A closure can cover the old node. Re-enter the graph on this side of the
    // obstruction via a visible approach; walkFrom traverses it at normal speed.
    if let start = nav.nearestNode(to: p, within: 12, nearFirst: true, where: { n in
      n.deckOrd == deck && !edges[n.id].isEmpty && nav.permits(p, n.point, exiting: true)
        && hazard.canTraverse(from: p, to: n.point)
        && world.map { $0.motion.walkable(from: foot, to: .init(Float(n.x), Float(n.y), foot.z), field: $0.field) } != false
        && (deck != 0 || nav.isStaticallyClear(segmentFrom: p, to: n.point))
    }) { a.node = start }
    if let trip = current(a) {
      a.needsPath = true
      send(a, trip, rerouting: true)
    }
  }
  // Unmarked side-street crossings have no stripe sensor. A stopped car can
  // still span the entire leg. Route around its swept hull, not just one edge,
  // so another link on the same road cannot immediately send the walker back.
  // Street masks see the entire canyon as closed. For a deck use the same
  // plateau and shoulder clearance as route construction, then perform the
  // normal 3D hull, neighbour, surface and threat checks on the candidate.
  private func clearStride(_ p: CGPoint, _ q: CGPoint, deck: Int, field: WorldField) -> Bool {
    guard deck != 0 else { return graph.isStaticallyClear(segmentFrom: p, to: q) }
    guard let form = field.landforms[deck] else { return false }
    let r = field.plotRects[deck], steps = max(1, Int(ceil(p.cityDistance(q) / 0.4)))
    for k in 1...steps {
      let t = CGFloat(k) / CGFloat(steps)
      let local = CGPoint(x: p.x - r.minX + (q.x - p.x) * t, y: p.y - r.minY + (q.y - p.y) * t)
      if !form.plateau(local, margin: 0.35) { return false }
    }
    return true
  }
  private func reviewProgress(_ a: Agent, request: Float, world: WorldSnapshot, occupiedStripe: Int?) {
    guard a.free, let start = a.node, let next = a.walk.next, let goal = a.goal,
          !a.walk.waiting || occupiedStripe != nil,
          graph.nodes[start].deckOrd == graph.nodes[next].deckOrd else { a.progress = .init(); return }
    let radius = a.body.kind.trait.radius, q = graph.nodes[next], deck = Int(q.deckOrd)
    func foot(_ n: Node) -> SIMD3<Float> {
      let height = deck == 0 ? n.z : world.field.deckSurface(deck, n.point)
      return .init(Float(n.x), Float(n.y), Float(height))
    }
    let target = foot(q), p = a.body.p
    let distance = simd_distance(p, target)
    guard a.progress.observe(next, distance: distance, request: request, radius: radius) else { return }
    // The shoulder belongs to this leg. It neither creates a new goal nor
    // zeroes the distance tried. Expire a blocked bypass before another one
    // can be scheduled over the exact same occupied space.
    if !a.bypass.isEmpty {
      guard a.progress.unmet >= 20 * radius else { return }
      a.bypass.removeAll(keepingCapacity: true)
    }
    var obstruction: Locomotion.VehicleHull?
    _ = world.motion.occupancy.visitHulls(near: (p + target) / 2, radius: distance / 2 + radius) { hull, _ in
      guard hull.crosses(p, target, radius: radius) else { return false }
      obstruction = hull; return true
    }
    let crowd = obstruction == nil && occupiedStripe == nil
    if !crowd && !plans.admit(a.body.id) { return }
    if !crowd { a.progress = .init() }
    if let obstruction, occupiedStripe == nil,
       let path = graph.footDetour(from: p, to: target, world: world, hazards: stimuli, onDeck: false, vehicle: obstruction) {
      a.bypass = path
      return
    }
    // Walk nodes mark the route, not a single-file turnstile. A waiting
    // neighbour can own the exact point. Round that corner from the near
    // shoulder only if the continuation really is visible and walkable.
    if occupiedStripe == nil, distance <= 4 * radius || a.outing.next == goal {
      let point = CGPoint(city: p)
      var following = a.walk.nodes.last
      if following == nil, case .flow(let key) = a.body.ctl { following = field(key)?.hop(next) }
      if let following, following != next {
        let n = graph.nodes[following]
        guard n.deckOrd == q.deckOrd else { return }
        let end = foot(n)
        if distance <= 4 * radius || (q.kind != .crosswalk && n.kind != .crosswalk),
           clearStride(point, n.point, deck: deck, field: world.field),
           graph.permits(point, n.point), stimuli.canTraverse(from: point, to: n.point),
           world.motion.walkable(from: p, to: end, field: world.field) {
          a.node = next; a.walk.next = nil
          return
        }
      } else if next == goal && distance <= 2 * radius + 0.01 {
        a.node = next; a.walk.next = nil
        if a.walk.stops.isEmpty { arrive(a) }
        return
      }
    }
    // A deck can host pedestrians but has no alternate road or zebra.
    // Leave the blocked order in place; the shoulder solver uses its unmet stride.
    if deck != 0 { return }
    // A passing pedestrian does not invalidate a street edge. Banning the
    // next hop on every short crowd hold made two parallel approaches take
    // turns being the shortest path, each via the tail of the other.
    if crowd {
      guard a.progress.unmet >= 20 * radius, !crossing(a) else { return }
      guard plans.admit(a.body.id) else { return }
      a.progress = .init()
    }
    guard start != next, start != goal else { return }
    // An occupied exit on the far side is a queue, not a new order to
    // recross the street. Replan only from a physically reachable junction.
    let point = CGPoint(city: p)
    if traffic.isOnCrosswalk(point) || a.outing.next == goal && occupiedStripe != nil { return }
    let points = graph.nodes, band = occupiedStripe.map { traffic.crosswalks[$0].band }
    let leftOrigin = points[start].point.cityDistance(point) > CGFloat(2 * radius)
    guard let path = graph.waypoints(from: start, to: goal, scratch: &pathScratch, cache: &walkLinks,
                                     hazards: stimuli, rememberExhaustion: false, allowingLink: { i, j in
      if i == start && j == next { return false }
      let u = points[i], v = points[j]
      if (crowd || leftOrigin) && i == start {
        // Re-enter a detour from the actual foot, never via the node behind
        // us. Exclude alternate links through the same occupied shoulder.
        let delta = point.cityUnit(to: v.point)
        guard point.cityDistance(v.point) > CGFloat(2 * radius),
          !leftOrigin || delta.dot(point.cityUnit(to: u.point)) < 0.5,
          delta.dot(point.cityUnit(to: q.point)) < 0.85,
          graph.isClear(segmentFrom: point, to: v.point) && graph.permits(point, v.point) &&
          world.motion.walkable(from: p, to: .init(Float(v.x), Float(v.y), Float(v.z)), field: world.field) else { return false }
      }
      if u.deckOrd == 0 && v.deckOrd == 0 {
        if let band, citySegmentIntersects(u.point, v.point, band) { return false }
        if let hull = obstruction, hull.crosses(.init(Float(u.x), Float(u.y), Float(u.z)),
                                              .init(Float(v.x), Float(v.y), Float(v.z)), radius: radius) { return false }
      }
      return true
    }) else { return }
    a.walk.nodes = path
    a.walk.next = nil; a.walk.waitingCrosswalk = nil; a.walk.waiting = false
    let n = points[goal]
    a.body.ctl = .seek(.init(Float(n.x), Float(n.y), Float(n.z)))
    if let next = path.last, graph.isStaticallyClear(segmentFrom: a.point, to: points[next].point),
       world.motion.walkable(from: p, to: .init(Float(points[next].x), Float(points[next].y), Float(points[next].z)), field: world.field) {
      a.walk.next = a.walk.nodes.popLast()
    } else { walkFrom(a, start) }
  }
  private func step(_ a: Agent, _ dt: Double, _ world: WorldSnapshot?, _ feetRange: CGRect, _ nav: CityPathGraph,
                    _ hazard: WorldSpace.Hazards, _ calm: Bool, _ vehiclesInCrosswalks: Set<Int>) {
    guard !a.body.riding else { return }
    if !a.walk.airborne && a.body.opacity < 1 { a.body.opacity = min(1, a.body.opacity + Float(dt / 0.6)) }
    a.previousSpeed = a.speed
    let pace: CityFootfall.Pace = a.evacuation != nil || a.body.panic > 0 ? .run :
      walkingState(a) == .hurry ? .jog : .walk
    a.body.beginStride(standing: !a.walk.airborne && !a.aboard && a.body.opacity > 0, pace: pace, seed: a.seed)
    // Rebase before measuring a stride. Lift is motion of the floor, not
    // distance the passenger must walk to catch up with the floor.
    if !a.walk.airborne, let world, let ord = world.field.island(at: a.point), !a.courtier, !a.aboard {
      a.body.p.z = Float(world.field.deckSurface(ord, a.point))
    }
    let before = a.body.p; a.body.prev = before; a.body.panic = max(0, a.body.panic - Float(dt))
    a.intendedStride = .zero
    var blocked = false
    if a.free && a.body.panic == 0 && a.course.turn(at: stepSeconds) {
      // Hold the route cursor and stall detector while the feet are planted.
      // Consuming the next node here made the recovery planner send the
      // walker to a different shoulder partway through every pivot.
      a.speed = 0; a.body.v = .zero
      a.heading = .from(dx: CGFloat(a.course.facing.x), dy: CGFloat(a.course.facing.y))
      return
    }
    if paused(a) { a.speed = 0 }
    else if a.moving, let q = a.bypass.last {
      let end = CGPoint(city: q), length = CGFloat(simd_distance(before, q))
      if !nav.permits(a.point, end, exiting: true) || !calm && !hazard.canTraverse(from: a.point, to: end) { blocked = true }
      else {
        a.walk.waitingCrosswalk = nil
        let leg = traffic.stepSegment(from: a.point, to: end, length: length, speed: speed(a), time: dt, endingAt: stepDate,
                                      vehiclesInCrosswalks: vehiclesInCrosswalks, onVehicleHold: { a.walk.waitingCrosswalk = $0 })
        a.walk.waiting = leg.waiting
        if leg.distance >= length { a.body.p = q; a.bypass.removeLast() }
        else { a.body.p += (q - before) * Float(leg.distance / length) }
      }
    } else if a.moving { let controller = a.body.ctl
      if a.walk.step(&a.body, graph: nav, traffic: traffic, speed: speed(a), dt: dt, date: stepDate,
                     vehiclesInCrosswalks: vehiclesInCrosswalks, usingShoulders: world != nil, hop: { node in
        guard case .flow(let key) = controller else { return nil }
        guard let field = self.field(key) else { return nil } // build budget; resume next tick
        let next = field.hop(node)
        blocked = next == nil || next == node
        return next }, clear: {
        blocked = !nav.permits($0, $1, exiting: true) || !calm && !hazard.canTraverse(from: $0, to: $1)
        return !blocked }, lift: { o, p in
        guard let f = world?.field, f.plotZ.indices.contains(Int(o)) else { return CivicArchetype.slabHeight }
        return f.deckSurface(Int(o), p) }) { arrive(a); if a.courtier && a.pose.dwell == 0 { begin(a) } }
      else if a.waiting && !stimuli.isEmpty { a.review = true; reviewCrossings = true } } else if a.pose.dwell > dt { a.pose.dwell -= dt }
    else { a.pose.dwell = 0; begin(a) }
    if let world, !a.courtier, !a.aboard, !a.indoors, !a.walk.airborne, a.body.opacity > 0 {
      let active = before != a.body.p || a.moving || feetRange.contains(a.point) && world.motion.planted.contains(where: { a.point.cityDistance($0) < 7 })
        || world.tentacles.contains(where: { a.point.cityDistance($0.point) < 7 })
        || walkerDiscs.contains(where: { a.point.cityDistance($0.point) < $0.radius })
      let intended = a.body.p
      a.intendedStride = intended - before
      let leg = a.node.flatMap { nav.nodes[$0].kind == .crosswalk ? zebraLegs[$0] : nil }
      let stripe = leg?.to == a.walk.next ? leg?.stripe : nil
      if !Self.resolveFooting(&a.body, active: active, motion: world.motion, field: world.field, dt: Float(dt),
                              traffic: traffic, date: stepDate, occupied: vehiclesInCrosswalks, stripe: stripe,
                              landed: landed, pace: a.danger ? nil : Float(speed(a))) { a.walk.waiting = true }
      if let stripe, vehiclesInCrosswalks.contains(stripe), !traffic.isOnCrosswalk(a.point) {
        a.walk.waitingCrosswalk = stripe
      }
      if (!a.moving || blocked) && a.activity == nil { a.progress = .init() }
      if !blocked, a.moving, intended != before, intended != a.body.p,
         !world.motion.walkable(from: before, to: intended, field: world.field) {
        if let i = a.walk.next {
          let n = nav.nodes[i]
          detour(a, to: .init(Float(n.x), Float(n.y), n.deckOrd == 0 ? Float(n.z) : before.z), world: world)
        } else if let anchor = a.walk.stops.last {
          detour(a, to: .init(Float(anchor.x), Float(anchor.y), Float(anchor.z)), world: world)
        }
      }
    }
    if blocked { reroute(a, world: world) }
    a.body.v = (a.body.p - before) / Float(dt); a.speed = CGFloat(hypot(a.body.v.x, a.body.v.y))
    if a.speed > 0.001 { a.heading = .from(dx: CGFloat(a.body.v.x), dy: CGFloat(a.body.v.y)) } }
  // Two opposed queues can repeatedly trade waypoints without ever making a
  // stride. Measure *resolved* progress across replans, then walk out through
  // a free shoulder. The original job and destination survive the manoeuvre.
  private func yieldSpace(_ a: Agent, world: WorldSnapshot) {
    let foot = a.body.p, radius = a.body.kind.trait.radius
    guard a.moving, a.free, !a.waiting, !a.walk.airborne, a.deferred == nil,
          !a.course.turning, a.bypass.isEmpty, let next = a.walk.next,
          !paused(a), a.node.map({ graph.nodes[$0].deckOrd == 0 }) == true else {
      a.unspent = 0; a.progressOrigin = foot; return
    }
    if simd_distance(foot, a.progressOrigin) > radius * 2 { a.progressOrigin = foot; a.unspent = 0; return }
    a.unspent += Float(speed(a) * WorldClock.dt)
    guard a.unspent >= radius * 8, a.progress.unmet < radius * 12 else { return }
    a.unspent = 0
    let p = a.point, spacing = CGFloat(2 * radius)
    let nav = graph
    guard let i = nav.nearestNode(to: p, within: Self.approachRadius, nearFirst: true, where: { n in
      let q = n.point
      guard n.deckOrd == 0, n.kind != .crosswalk, n.id != a.node, n.id != a.walk.next,
            q.cityDistance(p) > spacing, !nav.neighbors[n.id].isEmpty,
            q.cityDistance(nav.nodes[next].point) < p.cityDistance(nav.nodes[next].point),
            !streetStarts.contains(near: q, radius: spacing, where: { j in
              streetStarts.positions[j].cityDistance(q) < spacing
            }), nav.permits(p, q), stimuli.canTraverse(from: p, to: q), nav.isStaticallyClear(segmentFrom: p, to: q)
      else { return false }
      let end = SIMD3(Float(n.x), Float(n.y), Float(n.z))
      return world.motion.walkable(from: foot, to: end, field: world.field)
        && !world.motion.occupancy.visitHulls(near: end, radius: radius) { hull, _ in hull.push(end, radius: radius) != end }
    }) else { return }
    // Yield into a shoulder without changing the anchor of the route. A
    // restart at the neighbouring node often has only one hop: straight back.
    let n = nav.nodes[i]
    if graph.isClear(segmentFrom: n.point, to: nodePoint(next)),
       stimuli.canTraverse(from: n.point, to: nodePoint(next)) {
      a.bypass = [.init(Float(n.x), Float(n.y), Float(n.z))]
    }
  }
  // The tick has two producers (route walking and on-site activity tracking).
  // Reserve the actual visible chord only after both have supplied their pose.
  private func resolveStreet(_ world: WorldSnapshot, occupied: Set<Int>) {
    streetStarts.reset()
    walkers.removeAll(keepingCapacity: true)
    func reserve(_ a: Agent) {
      streetStarts.append(CGPoint(city: a.body.prev))
      walkers.append(a)
    }
    for a in roster where !a.needsLanding && a.onStreet { reserve(a) }
    // A doorway is a route anchor, not space for an entire arriving shift.
    // Never re-seat somebody who was already visible on the preceding frame.
    for a in roster where a.needsLanding && a.onStreet {
      let home = a.body.prev, radius = a.body.kind.trait.radius
      func free(_ q: SIMD3<Float>) -> Bool {
        let point = CGPoint(city: q)
        guard !streetStarts.contains(near: point, radius: CGFloat(radius + Locomotion.Kind.civilian.trait.radius), where: { i in
          let other = walkers[i].body
          return abs(other.prev.z - q.z) < 0.7 && simd_distance(other.prev, q) < radius + other.kind.trait.radius
        }) else { return false }
        return world.motion.walkable(from: q, to: q, field: world.field)
          && !world.motion.occupancy.visitHulls(near: q, radius: radius) { hull, _ in hull.push(q, radius: radius) != q }
      }
      if !free(home) {
        let point = CGPoint(city: home)
        if let i = graph.nearestNode(to: point, within: Self.approachRadius, nearFirst: true, where: { n in
          guard n.kind != .crosswalk, abs(n.z - CGFloat(home.z)) < 0.6 else { return false }
          return free(.init(Float(n.x), Float(n.y), Float(n.z)))
        }) {
          let n = graph.nodes[i]
          a.body.p = .init(Float(n.x), Float(n.y), Float(n.z)); a.body.prev = a.body.p
          a.node = i
          if a.moving { reroute(a, world: world) }
        }
      }
      a.needsLanding = false
      reserve(a)
    }
    let dt = Float(WorldClock.dt)
    for (i, a) in walkers.enumerated() where a.body.lastStep == clock.step {
      defer {
        // Only the accepted chord counts: the proposed foot can hit its
        // waypoint every tick while the person is still behind a queue.
        if a.moving, !paused(a), !recoverBlockedTrip(a, dt), !a.course.turning {
          reviewProgress(a, request: Float(speed(a)) * dt, world: world, occupiedStripe: a.walk.waitingCrosswalk)
          yieldSpace(a, world: world)
        } else if !a.moving { a.unspent = 0; a.progress = .init() }
      }
      let start = a.body.prev, reach = a.body.kind.trait
      // A held truck or titan has the right of way. Even somebody waiting at a
      // fixed post walks off its next step, squeezing past a neighbour if need be.
      if let way = clearings.first(where: { $0.contains(start, radius: reach.radius) }) {
        a.body.p = start
        for exit in way.exits(from: start, radius: reach.radius) {
          let d = exit - start, step = d * min(1, reach.vmax * dt / max(0.001, simd_length(d)))
          var end = start + step
          let floor = world.motion.support(end, world.field)
          guard floor.surface == .ground, abs(floor.z - start.z) <= reach.stepH else { continue }
          end.z = floor.z
          guard world.motion.walkable(from: start, to: end, field: world.field),
                !streetStarts.contains(near: CGPoint(city: end), radius: CGFloat(reach.radius), where: { j in
                  j != i && simd_distance(walkers[j].body.p, end) < reach.radius && simd_distance(walkers[j].body.p, end) < simd_distance(walkers[j].body.p, start) })
          else { continue }
          a.body.p = end; break
        }
        let d = a.body.p - start
        a.body.v = d / dt; a.speed = CGFloat(hypot(d.x, d.y) / dt)
        if a.speed > 0.001 { a.heading = .from(dx: CGFloat(d.x), dy: CGFloat(d.y)) }
        continue
      }
      let proposed = a.body.p, stride = proposed - start
      let retry = a.moving && a.free && a.body.panic == 0 && !a.waiting && !a.walk.airborne &&
        a.progress.unmet > 2 * a.body.kind.trait.radius && !a.course.turning && !paused(a)
      guard proposed != start || retry else { continue }
      let radius = a.body.kind.trait.radius, origin = CGPoint(city: start)
      let ordinary = a.free && a.body.panic == 0 && !a.walk.airborne && !a.needsLanding
      // A body already in a crosswalk owns the passage to its exit, even on
      // an oblique approach link. The sidewalk mask excludes the roadbed.
      let inStripe = traffic.isOnCrosswalk(origin)
      // Nobody may leave the markings to get round a crowd coming the other way. People who
      // have pushed long enough turn their shoulders, until they are past each other.
      let shoulders = inStripe && ordinary && a.moving && !a.course.turning && !paused(a) && (a.progress.unmet >= 20 * radius
        || streetStarts.contains(near: origin, radius: CGFloat(1.9 * radius), where: { $0 != i && abs(walkers[$0].body.prev.z - start.z) < 0.7 }))
      // The longer the push, the narrower they make themselves: no crowd can lock for ever.
      let room = shoulders ? min(0.5, 10 * radius / max(a.progress.unmet, radius)) : 1
      // Compare relative segments at the same interpolation time. Later
      // walkers still own their starting spot until they take their turn.
      func conflicts(_ delta: SIMD3<Float>) -> Bool {
        streetStarts.contains(near: origin, radius: CGFloat(2 * (radius + Locomotion.Kind.dog.trait.vmax * dt))) { j in
          guard i != j else { return false }
          let other = walkers[j].body
          guard abs(other.prev.z - start.z) < 0.7 else { return false }
          let d = start - other.prev, v = j < i ? delta - (other.p - other.prev) : delta
          let l2 = v.x*v.x + v.y*v.y, approach = -(d.x*v.x + d.y*v.y)
          guard approach > 0, l2 > 0 else { return false }
          let q = d + v * min(1, approach / l2), gap = (radius + other.kind.trait.radius) * room
          return q.x*q.x + q.y*q.y < gap*gap
        }
      }
      func entersHull(_ d: SIMD3<Float>) -> Bool {
        let end = start + d
        return world.motion.occupancy.visitHulls(near: start + d * 0.5, radius: radius + simd_length(d) * 0.5) { hull, _ in
          // Whoever stands against a car may always go along it or away from it.
          hull.crosses(start, end, radius: radius + 0.009) && hull.gap(end) < hull.gap(start) && hull.push(start, radius: radius - 0.002) == start
        }
      }
      // Collision separation must not become a heading order. Sweep an
      // alternate chord toward the same exit before considering a pivot.
      // Stepping over to the markings from beside them is part of the way.
      let zebra = a.node.flatMap { zebraLegs[$0] }.flatMap { $0.to == a.walk.next ? $0.stripe : nil }
      let steppingOver = !Self.onStripe(CGPoint(city: start + a.intendedStride), from: origin, zebra, traffic)
      let correcting = ordinary && a.moving && !steppingOver && a.course.backsUp(stride) && !a.course.backsUp(a.intendedStride)
      if correcting || shoulders || retry && proposed == start || conflicts(stride) || entersHull(stride) {
        let stripe = zebra, deck = a.node.map { Int(graph.nodes[$0].deckOrd) } ?? 0
        let recover = deck == 0 && stripe == nil && !a.waiting && a.unspent >= 2 * radius
        let waypoint = a.bypass.last.map(CGPoint.init(city:)) ?? a.walk.next.map(nodePoint)
        // At contact the separation solver may have consumed the entire
        // proposed stride. A zero vector has no tangent. Derive it from the
        // active leg, then sweep each trial against the real neighbours.
        var forward = correcting ? a.intendedStride : stride
        if retry || shoulders, let waypoint, waypoint != origin {
          let dir = origin.cityUnit(to: waypoint)
          forward = SIMD3(Float(dir.dx), Float(dir.dy), 0) * min(Float(speed(a)) * dt, Float(origin.cityDistance(waypoint)))
        }
        let side = SIMD3(-forward.y, forward.x, 0)
        a.body.p = start
        for d in [forward, (forward + side) * 0.70710677, (forward - side) * 0.70710677, forward * 0.5, forward * 0.25, side, -side] {
          if ordinary && !inStripe && a.course.backsUp(d) && (d != forward || !a.course.backsUp(a.intendedStride)) { continue }
          var end = start + d
          let point = CGPoint(city: end)
          if let waypoint, a.free, a.body.panic == 0,
             point.cityDistance(waypoint) >= origin.cityDistance(waypoint), !inStripe && !retry { continue }
          guard !conflicts(d), graph.permits(origin, point, exiting: true),
                inStripe || clearStride(origin, point, deck: deck, field: world.field) || recover && graph.returnsToPavement(from: origin, to: point),
                Self.onStripe(point, from: origin, stripe, traffic), traffic.permitsStep(from: origin, to: point, at: stepDate, vehiclesInCrosswalks: occupied),
                stimuli.canTraverse(from: origin, to: point), !entersHull(d) else { continue }
          // A rotated stride is no longer climbing the original step.
          let floor = world.motion.support(end, world.field)
          guard floor.surface == .ground, abs(floor.z - start.z) <= a.body.kind.trait.stepH else { continue }
          end.z = floor.z
          guard world.motion.walkable(from: start, to: end, field: world.field),
                !world.motion.occupancy.entersGiant(start, end, radius: radius) else { continue }
          a.body.p = end; break
        }
      }
      if !a.course.plant(a.body.p - start, at: stepSeconds, yielding: ordinary && a.moving,
                         from: start, radius: radius),
         !world.motion.occupancy.visitHulls(near: start, radius: radius, { hull, _ in hull.push(start, radius: radius) != start }) {
        let h = a.course.facing
        a.heading = .from(dx: CGFloat(h.x), dy: CGFloat(h.y))
        a.body.p = start
      }
      let d = a.body.p - start
      a.body.v = d / dt
      a.speed = CGFloat(hypot(d.x, d.y) / dt)
      if a.speed > 0.001 { a.heading = .from(dx: CGFloat(d.x), dy: CGFloat(d.y)) }
    }
  }
  // Neither initial steering nor a last-moment sidestep may carry a
  // crossing walker out of the painted band before reaching the curb.
  // Who got onto the road beside it may step over to it, but no further out.
  private static func onStripe(_ p: CGPoint, from o: CGPoint, _ stripe: Int?, _ traffic: CityTrafficControl) -> Bool {
    guard let stripe else { return true }
    let z = traffic.crosswalks[stripe], band = z.band
    let inRoad = z.crossesHorizontal ? p.y > band.minY && p.y < band.maxY : p.x > band.minX && p.x < band.maxX
    guard inRoad, !band.contains(p) else { return true }
    func beside(_ q: CGPoint) -> CGFloat { z.crossesHorizontal ? max(band.minX - q.x, q.x - band.maxX) : max(band.minY - q.y, q.y - band.maxY) }
    func out(_ q: CGPoint) -> CGFloat { z.crossesHorizontal ? min(q.y - band.minY, band.maxY - q.y) : min(q.x - band.minX, band.maxX - q.x) }
    return beside(p) < beside(o) && out(p) <= max(0, out(o)) + 0.001
  }
  // A waiting figure still occupies a disc. Check the local bin even on a hold, without
  // sweeping a stationary body through the whole field when nobody is touching it.
  static func resolveFooting(_ body: inout Locomotion.Body, active: Bool, motion: Locomotion, field: WorldField, dt: Float,
                             traffic: CityTrafficControl, date: Date, occupied: Set<Int>, stripe: Int? = nil,
                             landed: WorldSpace? = nil, pace: Float? = nil) -> Bool {
    let before = body.prev, planned = body.p
    if !active && !motion.occupancy.overlapsDisc(body) && landed?.overlapsDisc(body) != true { return true }
    motion.displace(&body, field, dt: dt, landed: landed, pace: pace)
    let origin = CGPoint(city: before)
    func allowed(_ q: SIMD3<Float>) -> Bool {
      let end = CGPoint(city: q)
      return onStripe(end, from: origin, stripe, traffic) && traffic.permitsStep(from: origin, to: end, at: date, vehiclesInCrosswalks: occupied) }
    guard body.panic == 0, body.p != before, !allowed(body.p) else { return true }
    let trait = body.kind.trait, delta = body.p - before
    func safe(_ q: SIMD3<Float>) -> Bool {
      allowed(q) && simd_distance(before, q) <= min(trait.vmax, pace ?? trait.vmax) * dt && motion.walkable(from: before, to: q, field: field)
        && !motion.occupancy.entersGiant(before, q, radius: trait.radius)
        && !motion.occupancy.visitHulls(near: q, radius: trait.radius) { hull, _ in
          hull.push(q, radius: trait.radius - 0.002) != q && hull.push(before, radius: trait.radius - 0.002) == before } }
    if planned != before, planned != body.p, safe(planned) { body.p = planned; return true }
    // Who reached the kerb beside the markings has to step over to them first: straight on would leave them.
    func ontoStripe() -> SIMD3<Float>? {
      guard let stripe, !onStripe(CGPoint(city: planned), from: origin, stripe, traffic) else { return nil }
      let z = traffic.crosswalks[stripe], band = z.band.cityInset(CGFloat(trait.radius) / 2), reach = min(trait.vmax, pace ?? trait.vmax) * dt
      let side = z.crossesHorizontal ? max(band.minX, min(band.maxX, origin.x)) - origin.x : max(band.minY, min(band.maxY, origin.y)) - origin.y
      let step = max(-reach, min(reach, Float(side)))
      return z.crossesHorizontal ? slide(step, 0) : slide(0, step) }
    // Preserve the lateral component of the push on a closed zebra. A head-on
    // correction has none: rotate it along the curb, trying the clear side first.
    func slide(_ dx: Float, _ dy: Float) -> SIMD3<Float>? {
      guard dx != 0 || dy != 0 else { return nil }
      var q = before + SIMD3(dx, dy, 0)
      let support = motion.support(q, field)
      guard support.surface == .ground, abs(support.z - before.z) <= trait.stepH else { return nil }
      q.z = support.z
      return safe(q) ? q : nil }
    if let q = ontoStripe() ?? slide(delta.x, 0) ?? slide(0, delta.y) ?? slide(-delta.y, delta.x) ?? slide(delta.y, -delta.x) {
      body.p = q
    } else { body.p = before }
    return false }
  private func arrive(_ a: Agent) {
    if let goal = a.goal, a.outing.next == goal, a.lastVisit != goal {
      (a.previousVisit, a.lastVisit) = (a.lastVisit, goal)
    }
    a.node = a.goal; a.walk.intent.finish(); a.walk.stop(); a.outing = .init(); a.pose = a.arrival; a.body.ctl = .hold
    // A completed visit releases its approach. Neither a signal change nor
    // a failed short detour counts as a visit to the destination.
    a.course.newAssignment()
    guard a.pose.state == .sit, let i = a.node else { return }
    let axis = CityVoxelWaterfront.axisY
    if let c = a.camp { a.heading = a.activity?.heading ?? a.facing(campgrounds[c]) }
    else if i == graph.waterfront[.bench] { a.heading = .from(dx: axis.dx, dy: axis.dy) } else if let b = benches[i] { a.heading = a.facing(b) } }
  private func label(_ p: String) -> String { plotByID[p]?.label ?? p }
  private func unit(_ key: String) -> Double { Double(cityStableByteHash(key) & 65535) / 65535 }
  private func courier(_ a: Agent, _ i: Int, _ returning: Bool) { let round = a.tripIndex / 2, even = round.isMultiple(of: 2)
    if !returning, !deliveryPlots.isEmpty { let n = even && priorityCount > 0 ? priorityCount : deliveryPlots.count
      let fresh = deliveryPlots.first { (drivers.arrivals[$0] ?? .distantPast) > (a.latest ?? .distantPast) }
      let p = fresh ?? deliveryPlots[(i + round / 2 + (even ? 0 : 1)) % n]
      if let door = graph.doorway(forPlot: p) { if let fresh { a.latest = drivers.arrivals[fresh] }
        return go(a, door, "Delivering batch → \(label(p))", rest(a), .idle, "Delivering at \(label(p))", plot: p) } }
    // An empty dispatch board is a standby, not a shuttle between depots.
    // Do not send the entire reserve to an occupied loading apron without
    // a manifest. They stay available where they last completed work.
    if deliveryPlots.isEmpty {
      a.plotID = nil
      hold(a, rest(a)); a.pose.reason = "Awaiting dispatch"; a.pose.state = .wait
      return
    }
    let home = stopOn(worksStops, i)
    go(a, home, "Picking up at Works Quarter", rest(a)) }
  private func stream(_ a: Agent) -> UInt64 { worldSeed ^ UInt64(truncatingIfNeeded: a.seed) }
  private func rest(_ a: Agent) -> Double { a.walk.intent.rest(seed: stream(a)) }

  // An outing may end at a shoulder; a booked island shift must still get
  // there. A stalled passenger can call the shuttle to their approach. Keep
  // the actual transfer (travel time, hidden passenger and moving landing)
  // and the whole walking route from the pad. Never advance a street order
  // through an occupied crossing or reroll the destination.
  private func recoverBlockedTrip(_ a: Agent, _ dt: Float) -> Bool {
    guard a.free, a.deferred == nil, let goal = a.goal, !a.walk.airborne, !crossing(a) else { return false }
    let pickup = graph.nodes[goal].deckOrd != 0 && a.node.map { graph.nodes[$0].deckOrd == 0 } == true
    guard pickup || !a.waiting && a.outing.next == goal else { return false }
    let radius = a.body.kind.trait.radius
    // A legal trip around a block or over a bridge can take us *away*
    // from the destination for most of a block. Measure the current leg.
    guard !a.course.turning, let hop = a.walk.next else { return false }
    let distance = Float(a.point.cityDistance(nodePoint(hop)))
    let pace = Float(speed(a)), threshold = max(20 * radius, pace * 2)
    if pickup {
      // Give a signalised approach a complete cycle before requesting a
      // pickup. A passenger already in the road must finish crossing.
      let curb = a.waiting || graph.nodes[hop].kind == .crosswalk
      guard a.transfer.observe(hop, distance: distance, request: pace * dt, radius: radius),
            a.transfer.unmet >= (curb ? pace * Float(CityTrafficControl.cycle) : threshold),
            let index = a.walk.nodes.lastIndex(where: { graph.nodes[$0].kind == .deckPad }),
            !traffic.isOnCrosswalk(a.point), stimuli.threat(at: a.point) == nil else { return false }
      a.walk.next = a.walk.nodes[index]
      a.walk.nodes.removeSubrange(index...)
      a.bypass.removeAll(keepingCapacity: true)
      a.walk.waitingCrosswalk = nil
      a.progress = .init(); a.transfer = .init(); a.unspent = 0
    } else {
      if a.outingHop != hop { a.outingHop = hop; a.outing = .init(next: goal) }
      guard a.outing.observe(goal, distance: distance, request: pace * dt, radius: radius),
            a.outing.unmet >= threshold else { return false }
      stopAtShoulder(a)
    }
    return true
  }

  private func stopAtShoulder(_ a: Agent) {
    a.failedHop = a.walk.next
    // The planner's endpoint can be half a district from where the person
    // actually stopped. Remember the actual corner, not the unvisited bench,
    // and leave from here instead of walking back to the stale edge tail.
    let foot = a.point, old = a.node
    if let here = graph.nearestNode(to: foot, within: Self.approachRadius, nearFirst: false, where: { n in
      n.deckOrd == 0 && !self.graph.neighbors[n.id].isEmpty &&
        (n.kind != .crosswalk || n.id == a.walk.next || n.id == old) &&
        self.graph.isClear(segmentFrom: foot, to: n.point) && self.graph.permits(foot, n.point)
    }) { a.node = here }
    a.walk.previous = old == a.node ? a.walk.next : old
    a.walk.intent.finish(reached: a.node)
    a.outingHop = nil
    hold(a, Double(2 * a.body.kind.trait.radius) / speed(a)); a.pose.reason = "Waiting for a clear sidewalk"
  }

  private func promenade(_ a: Agent, _ circuit: Circuit) {
    guard let start = a.node, a.free else { return hold(a) }
    a.walk.stop(); a.deferred = nil; a.plotID = nil
    guard plans.admit(a.body.id) else { return hold(a, WorldClock.dt) }
    let seed = stream(a), foot = a.point, pace = speed(a)
    let dwell = rest(a)
    // A through trip spans two neighbourhoods and a signal cycle.
    let reach = pace * (dwell + rest(a) + CityTrafficControl.cycle), clearance = min(reach / 4, Self.approachRadius)
    let heading = a.lastDeparture.map { $0.cityUnit(to: foot) }
    let points = graph.nodes
    let access = publicStops
    access.update(clock.step, roster, count: points.count)
    var reason = "Taking a break outside"
    // Pay for the wait at a signal as well as the distance. A full stripe
    // is not an invitation to pile into the back of another district's queue.
    let route = graph.reachable(from: start, within: reach, scratch: &pathScratch, hazards: stimuli, delay: { i, j in
      if j == a.failedHop { return .infinity }
      if i == start, let last = a.lastDeparture, foot.cityDistance(last) > clearance,
         foot.cityUnit(to: last).dot(foot.cityUnit(to: points[j].point)) > 0.85 {
        return reach / 2
      }
      let demand = CGFloat(access.load[j])
      let delay = CGFloat(a.body.kind.trait.radius) * demand * demand
      // A run of crosswalk anchors through a junction is not a shortcut
      // around a signal. Charge each arm its own queue and walk phase.
      if points[i].kind == .crosswalk && points[j].kind == .crosswalk {
        return delay + pace * CityTrafficControl.cycle * (0.5 + demand)
      }
      return delay
    }) { cost in
      var chosen: Int?, mass = 0.0
      for stop in access.stops {
        let distance = cost(stop.node)
        guard distance.isFinite, distance > clearance else { continue }
        let n = points[stop.node], point = n.point, direct = point.cityDistance(foot)
        // A pair of blocked shoulders must not evict the two actual visits.
        func nearby(_ id: Int) -> Bool { points[id].point.cityDistance(point) < clearance }
        guard direct > clearance, !a.walk.intent.nearRecent(nearby),
              a.lastVisit.map(nearby) != true, a.previousVisit.map(nearby) != true,
              self.stimuli.isEmpty || self.stimuli.threat(at: point) == nil else { continue }
        var capacity = stop.capacity
        if stop.use == .home || stop.use == .work, let plot = n.plotID {
          guard !self.vacancies.contains(plot), !self.shellLost(plot) else { continue }
          if let d = self.districts[plot] { capacity = Double(stop.use == .work ? d.workers : d.residents - d.workers) }
        }
        let away = 1 + 0.9 * (heading?.dot(foot.cityUnit(to: point)) ?? 0)
        // Don't send a new visitor to idle in somebody else's approach.
        // The same forecast accounts for the feet already on their way.
        let efficient = direct / distance, crowd = 1 + Double(access.load[stop.node])
        let weight = capacity * away * away * direct * direct * direct * efficient * efficient / (crowd * crowd)
          * (stop.use == .park && circuit == .park ? 2 : 1)
        mass += weight
        if a.walk.intent.draw(seed: seed) * mass < weight { chosen = stop.node; reason = stop.use.rawValue }
      }
      return chosen
    }
    guard let goal = route.first, a.walk.intent.request(goal, .outing) else {
      // Failed exits are temporary, not permanent closures of cul-de-sacs.
      a.failedHop = nil
      hold(a, Double(clearance / pace)); a.pose.reason = "Waiting for a clear sidewalk"
      return
    }
    let sit = !a.dog && benches[goal] != nil
    a.failedHop = nil
    var join = route.count - 1, previous = start
    for index in route.indices.reversed() {
      let next = route[index], end = nodePoint(next)
      guard graph.traversal(previous, next) == .sidewalk,
            graph.isClear(segmentFrom: foot, to: end), stimuli.canTraverse(from: foot, to: end) else { break }
      join = index; previous = next
    }
    a.walk.nodes = route
    a.walk.nodes.removeLast(route.count - join - 1)
    a.body.ctl = .script
    // An obstacle at the first corner doesn't erase how we got here.
    if a.lastDeparture.map({ foot.cityDistance($0) >= clearance }) ?? true { a.lastDeparture = foot }
    a.outing = .init(next: goal); a.outingHop = nil
    access.claim(a)
    // A through traveller checks a square on the way to the next district;
    // a visit to a building, bench or park is a full stationary activity.
    let pause = graph.nodes[goal].kind == .sidewalk && !sit ? 15 + (dwell - 15) / 3 : dwell
    a.arrival = .init(reason: sit ? "Taking a break on a bench" : reason, state: sit ? .sit : .idle, dwell: pause)
    a.pose = .init(reason: circuit.rawValue)
    if let next = a.walk.nodes.last, graph.nodes[next].kind == .crosswalk,
       graph.isClear(segmentFrom: foot, to: nodePoint(next)), stimuli.canTraverse(from: foot, to: nodePoint(next)) {
      a.bypass.removeAll(keepingCapacity: true)
      a.walk.next = a.walk.nodes.popLast()
    } else { walkFrom(a, start) }
  }

  private func begin(_ a: Agent) { let leg = a.tripIndex, first = leg == 0, even = leg.isMultiple(of: 2)
    (a.studying, a.spill, a.tripIndex) = (false, nil, leg + 1)
    switch a.job {
    case let .deck(i, slot):
      let deck = decks[i], count = deck.circuit.count
      let j = (slot * count / deck.stations + leg * max(1, count / 5)) % count
      let station = deck.circuit[j], work = j == 0 || j.isMultiple(of: 2)
      let subject = j == 0 ? "\(label(deck.plot)) · \(deck.landmark)" : "\(label(deck.plot)) promenade"
      let style = a.role == .worker || a.role == .own ? SiteState.service : SiteState.inspection
      let action = style.label
      let reason = work ? "\(action) \(subject)" : "Taking a break at \(subject)"
      let task: AgentState = work ? style.activity : .idle
      go(a, station, "Walking the \(subject) circuit", rest(a), task, reason, plot: deck.plot)
    case let .courtier(i): courtProcession(a, i, leg: leg)
    case let .camp(n, end): go(a, n, "Returning to camp", .infinity, .sit, "Laid off · waiting for work", plot: a.plotID, end: end)
    case let .market(_, target, plot, state, reason):
      go(a, target, reason, .infinity, state, reason, plot: plot)
    case let .wandering(camp):
      let loop = graph.campLoops[camp]
      go(a, stopOn(loop, (a.seed & 255) + leg), "Walking the camp loop", rest(a), .idle, plot: a.plotID)
    case .activity:
      guard let p = a.activity, let i = a.home else { return hold(a, a.activity == nil ? 2 : .infinity) }
      if a.leavingLeisure { go(a, a.leisureDoor, "Heading back to work", plot: p.plotID) }
      else { go(a, i, a.leisureDoor == nil ? p.reason : "Heading out for a break", .infinity, p.state, p.reason, plot: p.plotID, end: p.point) }
    case let .hub(i): go(a, stopOn(worksStops, i), "Returning to Works Quarter", .infinity, .idle, "On standby at Works Quarter")
    case let .courier(i): courier(a, i, a.plotID != nil)
    case let .relay(source, destination, plot, reason):
      go(a, first ? destination : source, reason, first ? rest(a) : .infinity, .work,
         first ? "Unloading job data" : "Monitoring the data link", plot: plot)
    case let .crewBreak(p):
      let text = first ? "Taking a walk outside \(label(p))" : "Returning to work at \(label(p))"
      go(a, first ? patrolStops[p] : graph.doorway(forPlot: p), text, first ? 10 : .infinity, plot: p)
    case let .crewExit(p, target, access):
      go(a, target, "Walking to the parked car from \(label(p))", .infinity, .wait, plot: p, end: checked(access, target)?.0)
    case let .dispatched(p, job):
      if let end = a.packEnd, stepDate < end { hold(a, end.timeIntervalSince(stepDate))
        (a.pose.state, a.pose.reason) = (.workRepair, "Packing up for \(job)"); return }
      let name = a.camp != nil ? job : job.hasPrefix("memory:") ? label(p) : "\(label(p)) · \(job)"
      let door = a.camp != nil && vacancies.contains(p) ? stopOn(worksStops, 0) : graph.doorway(forPlot: p) ?? graph.islandLanding(forPlot: p)
      go(a, door, "Walking to \(name)", .infinity, .work, "Starting work at \(name)", plot: p, emote: "emote.spark")
    case let .portVisitor(i):
      let port = graph.waterfront
      if leg > 1 { promenade(a, .plaza) }
      else if i == 0 && even { go(a, port[.bench], "Walking the quay", 8, .sit, "Sitting on the quay bench") }
      else if i == 0 { go(a, port[.ticketBooth], "Walking to the ferry ticket booth", 3, .idle, "Checking the ferry timetable") }
      else if even { go(a, port[.waiting], "Walking down to the landing", portDocked ? 3 : .infinity, .wait, portDocked ? "Watching the ferry unload" : "Waiting for the ferry") }
      else { go(a, port[.entrance], "Strolling back up the quay", 5) }
    case let .ferryArrival(p):
      if first, let door = graph.doorway(forPlot: p) { go(a, door, "Disembarking from the ferry", 3, .idle, "Arrived by ferry at \(label(p))", plot: p) }
      else { a.job = .promenade(.plaza, 0); begin(a) }
    case let .social(friend, i):
      let n = seat(i, a.role)
      if even { go(a, n, "Meeting a friend", rest(a), .chat, i == 0 ? "Chatting by the benches" : "Catching up in the plaza", partner: friend) }
      else { a.pose = .init(reason: "Taking a coffee break", state: .sit, dwell: rest(a), emote: "emote.coffee") }
    case let .promenade(c, _): promenade(a, c)
    case let .jog(c, i):
      let loop = graph.campLoops[c], n = loop.count, offset = i * n / CityCampgroundLayout.tents.count + (i == 0 ? leg + 1 : -leg - 1)
      go(a, loop[(offset % n + n) % n], "Jogging around the campground", 0, .walk, plot: a.plotID) } }
  weak var labor: LaborLedger?
  fileprivate var laborDeaths: [String] {
    roster.compactMap { a in a.hasLaborID && a.body.hp <= 0 && labor?.people[a.id] != nil ? a.id : nil }
  }
  fileprivate func landLabor(_ admit: () -> String) -> Bool {
    guard let pier = graph.waterfront[.pier], let plot = ferryPlot else { return false }
    let point = CityVoxelWaterfront.boardingPoint, z = CityVoxelWaterfront.boardingZ
    // Keep the vacancy aboard until there is physical room on the gangway.
    guard !roster.contains(where: { !$0.indoors && !$0.aboard && abs($0.z - z) < 0.7 &&
      $0.point.cityDistance(point) < CGFloat($0.body.kind.trait.radius + Locomotion.Kind.civilian.trait.radius) }) else { return false }
    assign(admit(), .researcher, .ferryArrival(plot), pier, (point, z))
    refresh()
    return true
  }
  func figures(alpha: Double, world: WorldSnapshot? = nil, presenting: Bool = true) -> [CityAgentFrame] {
    let date = stepDate, labor = self.labor; var figures: [CityAgentFrame] = []
    if presenting { figures.reserveCapacity(roster.count + (world?.motion.bodies.count ?? 0)) }
    for a in roster where !a.body.riding {
      if let c = a.camp, a.packEnd == nil && handedOff.contains(c) { continue }
      // Chat facing persists into later steps even when this frame is discarded.
      let friend = a.pose.state == .chat ? a.pose.partner.flatMap { agents[occupants[$0] ?? $0] } : nil, talking = friend?.pose.state == .chat
      if talking, let b = friend { a.heading = a.point.cityDistance(b.point) > 0.05 ? a.facing(b.point) : a.role == .scholar ? .nw : .se }
      guard presenting else { continue }
      let rebirth = golem(a), incident = a.free && !a.moving && a.deferred == nil && a.closing == nil ? a.watch?.0.center : nil
      let focus = a.courtier && !a.moving ? stimuli.king?.court.throne : a.danger ? nil : incident ?? rebirth ?? saucer(a)
      let home = a.atHome, activity = home && a.free && a.closing == nil && rebirth == nil ? a.activity : nil
      let mutation = a.pallid.map { max(0, date.timeIntervalSince($0)) / 0.58 }
      let delta = a.body.p - a.body.prev
      let striding = !drivers.reduceMotion && !a.aboard && !a.dog && !a.danger && a.body.lastStep > 0 && alpha < 1
        && delta.x * delta.x + delta.y * delta.y > 0.000001
      let heading = striding ? AgentHeading.from(dx: CGFloat(delta.x), dy: CGFloat(delta.y)) : focus.map(a.facing) ?? a.heading
      var (state, emote, partner, reason) = expression(a, home, focus != nil, incident != nil, talking, mutation, rebirth != nil)
      if striding && (state == .idle || state == .sit || state == .wait || state == .chat) {
        state = drivers.pedestrianUmbrellas ? .umbrellaWalk : .walk
      }
      // Intent is not motion. Plant both feet while yielding, even when
      // the controller still owns a walk leg or an inspection circuit.
      if a.body.lastStep > 0, !a.aboard, !a.danger, delta.x * delta.x + delta.y * delta.y <= 0.000001,
         state == .walk || state == .hurry || state == .umbrellaWalk { state = .idle }
      let walking = state == .walk || state == .hurry || state == .umbrellaWalk
      let effect: CityAgentEffect? = state == .mutateBurst ? mutation.map { .mutation(progress: $0, strain: .pallid) } : nil
      let lit = (a.role == .own && a.plotID != nil) || (a.role == .courier && a.seed & 1 == 0)
      let progress = (Double(clock.step - a.body.lastStep) + alpha) / Double(a.body.stride)
      let phase = a.body.lastStep > 0 ? min(1, progress) : 1, p = a.body.position(phase)
      // Ramp at the same interpolation fraction as the footpoint, not an
      // unrelated wall clock. Keep posing the final planted stride as it settles.
      let blend = Curve.ss(0, 0.8, phase)
      let gaitStrength = drivers.reduceMotion || rebirth != nil || incident != nil ? 0 :
        min(1, a.previousSpeed) * (1 - blend) + min(1, a.speed) * blend
      if state == .idle && gaitStrength > 0 && !a.dog && !a.aboard { state = .walk }
      let n = a.node.map { graph.nodes[$0] }
      let point = n.map { Float($0.x) == p.x && Float($0.y) == p.y ? $0.point : CGPoint(city: p) } ?? CGPoint(city: p)
      // An attached rider and the deck share a texel plane, not a Float body sample.
      var z = activity?.scaffoldLift?.top ?? CGFloat(p.z)
      if let world, !a.walk.airborne, !a.aboard, activity?.kind != .watercraft,
         let ord = world.field.island(at: point) {
        let local = a.courtier ? z - (stimuli.king?.court.floor ?? z) : 0
        z = world.surfaceZ(ordinal: UInt16(ord), at: point) + local
      }
      let person = a.hasLaborID ? labor?.people[a.id] : nil
      figures.append(.init(id: a.id, archetype: a.role, state: state, heading: heading, x: point.x, y: point.y, z: z,
        appearanceSeed: a.seed, reasonText: reason ?? a.pose.reason, carriesLantern: walking && !a.danger && lit,
        emote: emote, plotID: a.plotID, animationPhase: Double(a.seed & 0x3FFF) / 48, speed: drivers.reduceMotion || rebirth != nil || incident != nil ? 0 : a.speed,
        partnerID: talking ? friend?.id : partner ?? activity?.partnerID, seatedCamper: a.camp != nil && activity == nil && state == .sit,
        pendingJobID: a.activity?.jobID, effect: effect, activity: activity?.kind,
        angle: striding ? CityVehicleHeading(direction: .init(dx: CGFloat(delta.x), dy: CGFloat(delta.y))).angle :
          (a.courtier || incident != nil ? focus.map { CityVehicleHeading(direction: .init(dx: $0.x - a.point.x, dy: $0.y - a.point.y)).angle } : nil) ?? activity?.angle,
        opacity: effect != nil ? 1 : Double(a.body.opacity) * (activity?.opacity ?? 1),
        leisureVisit: a.leisureDoor != nil, shelteredIndoors: a.indoors || a.returned || a.camp != nil && shelter && a.free && a.packEnd == nil,
        afloat: a.activity?.afloat == true && !a.moving, scaffoldLift: activity?.scaffoldLift,
        workPace: workPace(a), strain: mutation == nil ? nil : .pallid, infectionOrigin: mutation == nil ? nil : a.plotID,
        travelled: a.body.travel(at: phase), gaitPhase: a.body.gaitPhase(at: phase),
        tilt: person.map { Float($0.severity * 6 + LaborLedger.seniority($0.body.lifeAge) * 3) },
        laborTeam: person?.team ?? 0, laborCarry: person?.carry ?? 0,
        lifeAge: person?.body.lifeAge ?? -1, fatigue: person?.body.fatigue ?? 0,
        standby: { if case .market(.standby, _, _, _, _) = a.job { return true }; return false }(), gaitStrength: gaitStrength)) }
    if presenting, let world {
      Self.appendResponders(&figures, world, alpha)
      world.medicine.publish(into: &figures, beat: world.beat)
    }
    return figures }
  static func figures(world: WorldSnapshot, alpha: Double) -> [CityAgentFrame] { var result: [CityAgentFrame] = []
    result.reserveCapacity(world.motion.bodies.count)
    appendResponders(&result, world, alpha); return result }
  private static func appendResponders(_ figures: inout [CityAgentFrame], _ world: WorldSnapshot, _ alpha: Double) {
  let beat = world.simTime + alpha * WorldClock.dt, step = Double(world.step) + alpha
  // Carried bodies follow their carrier's earlier frame, never one resolved later in body order.
  var priorAngles: [String: Int]?
  for b in world.motion.bodies {
    let crew = b.slot >= 0 ? world.crews[b.slot] : nil
    let p = if b.winching, let crew, let air = crew.air { world.winchPoint(b, crew, air) } else { b.position(alpha) }
    let point = CGPoint(city: p)
    var z = CGFloat(p.z)
    if !b.winching, b.load != 2, b.surface != .air, b.surface != .water,
       b.impactTime <= Float(WorldClock.dt * alpha),
       let ord = world.field.island(at: point) {
      let floor = world.surfaceZ(ordinal: UInt16(ord), at: point)
      if b.surface == .ground || (b.prone && b.box < 0) { z = floor }
      else if b.box >= 0, world.motion.boxes.indices.contains(Int(b.box)), b.surface != .wall {
        z = floor + world.motion.boxes[Int(b.box)].maxZ - world.field.plotZ[ord]
      }
    }
    if b.kind == .civilian && !b.prone {
      let speed = CGFloat(hypot(b.v.x, b.v.y))
      figures.append(.init(id: "civilian-\(b.id)", archetype: .visitor,
        state: speed > 0.1 ? .walk : .idle, heading: .from(dx: CGFloat(b.v.x), dy: CGFloat(b.v.y)),
        x: CGFloat(p.x), y: CGFloat(p.y), z: z, appearanceSeed: Int(b.id), reasonText: "Recovering after care",
        carriesLantern: false, emote: nil, plotID: nil, animationPhase: Double(b.id & 255) / 48,
        speed: speed, partnerID: nil, seatedCamper: false, pendingJobID: nil, travelled: b.travel(at: alpha), gaitPhase: b.gaitPhase(at: alpha)))
      continue
    }
    let zombie = b.kind == .zombie, runner = b.kind == .runner, hazmat = b.kind == .hazmat, worker = b.kind == .worker
    let host = b.plot == 0 ? nil : world.field.plotIDs[Int(b.plot) - 1], id = "combat-\(b.id)"
    let dry = !b.winching && (b.surface == .ground || b.surface == .roof)
    let speed = dry ? CGFloat(hypot(b.v.x, b.v.y)) : 0, thermal = crew?.thermal != nil
    let aim = dry && !zombie && !runner && b.hp > 0 && !(thermal && hazmat) ?
      b.aim.map { CityWorldAnchor(x: CGFloat($0.x), y: CGFloat($0.y), z: CGFloat($0.z)) } : nil
    let wall = b.surface == .wall, mantle = b.surface == .mantle, pounding = b.surface == .ground && b.tactic == .pound
    let d: CGVector = if wall || mantle { .init(dx: b.face == 0 ? -1 : 0, dy: b.face == 1 ? -1 : 0) }
      else if let target = b.aim, aim != nil || pounding { .init(dx: CGFloat(target.x - p.x), dy: CGFloat(target.y - p.y)) }
      else { .init(dx: CGFloat(b.v.x), dy: CGFloat(b.v.y)) }
    let dead = b.surface == .dead, age = beat - b.since, carried = dead && b.load == 2
    let remains: CityAgentFrame.Remains? = !dead ? nil : carried ? .carried : age < 65 ? .fresh : age < 155 ? .withered : .ash
    let progress = (step - Double(b.turn) + 2) / 3, burst = b.hp > 0 && b.turn >= 0 && progress < 1 && (runner || zombie)
    let state: AgentState = dead ? .idle : burst ? .mutateBurst : zombie ? (wall || mantle || pounding ? .climb : .shambleZombie) :
      runner ? .sprintPanic : speed > 0.15 ? .walk : aim == nil ? .idle : b.kind == .fireman ? .work : .workRepair
    let duty: CityResponse? = zombie || runner ? nil : worker ? .utility : b.kind == .fireman ? .fire : .military
    let strain: CityMutationStrain? = zombie || burst ? host.flatMap { world.containments[$0]?.strain } ?? .outbreak : nil
    let effect: CityAgentEffect? = burst ? .mutation(progress: max(0, progress), strain: strain ?? .outbreak) : nil
    let tilt: Float? = dead ? nil : b.surface == .air && b.kind.crew ? 35 :
      b.hp <= 0 ? min(75, Float(max(0, age)) * 240) : b.stagger > 0 ? Float(b.stagger) * 5 : nil
    let partner = worker || b.target < 0 ? nil : "combat-\(b.target)"
    if carried, priorAngles == nil {
      priorAngles = Dictionary(figures.lazy.map { ($0.id, $0.angle ?? 0) }, uniquingKeysWith: { first, _ in first }) }
    let angle = carried ? ((partner.flatMap { priorAngles?[$0] } ?? 0) + 4) & 15 :
      dead ? (Int(b.id) * 7 + 3) & 15 : CityVehicleHeading(direction: d).angle
    if priorAngles?[id] == nil { priorAngles?[id] = angle }
    figures.append(.init(id: id, archetype: runner || b.turn >= 0 ? .visitor : .worker, state: state, heading: .from(dx: d.dx, dy: d.dy),
      x: CGFloat(p.x), y: CGFloat(p.y), z: z, appearanceSeed: Int(b.id),
      reasonText: dead ? (carried ? "Being carried to the truck" : "Fallen") : zombie ? (mantle ? "Pulling onto the roof" : wall ? "Climbing the facade" : pounding ? "Pounding the barricade" : "Hunting the streets") : runner ? "Fleeing quarantine" :
        b.winching ? (crew?.air?.extracting == true ? "Winching back aboard" : "Rappelling to the island") : worker ? (aim == nil ? "Walking to the repair site" : "Repairing the block") :
        hazmat ? "Decontaminating the block" : duty == .fire ? "Putting out the fire" : "Securing the cordon",
      carriesLantern: false, emote: runner && !burst && b.hp > 0 ? "emote.alarm" : nil, plotID: host, animationPhase: beat + Double(b.id & 15) / 16,
      speed: speed, partnerID: partner, seatedCamper: false, pendingJobID: nil,
      effect: effect, angle: angle, afloat: b.winching || b.surface == .water || b.surface == .air, strain: strain,
      duty: duty, aim: aim, infectionOrigin: zombie || burst ? host : nil, travelled: b.travel(at: alpha), gaitPhase: b.gaitPhase(at: alpha),
      hazmat: hazmat, elevatedAim: thermal && !hazmat && aim != nil, tilt: tilt, wallFace: wall ? b.face : nil, remains: remains)) }
  for c in world.crews where c.deployed && c.role == .tow {
    let target = world.field.center(c.target), axis = CityVehicleHeading(direction: c.lane.tangent(c.s)).direction
    let side = c.position(1).cityShift(axis.cityNormal, CityScale.Vehicle.serviceTruck.width / 2 + 0.6)
    for i in 0..<2 {
      let id = "\(c.id):crew:\(i)", p = side.cityShift(axis, (CGFloat(i) - 0.5) * 1.35), dx = target.x - p.x, dy = target.y - p.y
      let z = world.field.index(p).map { world.surfaceZ(ordinal: world.field.plot[$0]) } ?? 0
      figures.append(.init(id: id, archetype: .worker, state: c.phase == .working ? .workRepair : .idle,
        heading: .from(dx: dx, dy: dy), x: p.x, y: p.y, z: max(CityBridge.shared.surfaceZ(at: p), z),
        appearanceSeed: cityStableByteHash(id), reasonText: "Clearing the wreck",
        carriesLantern: false, emote: nil, plotID: c.plot, animationPhase: max(0, beat - c.since) + Double(i) * 0.6,
        speed: 0, partnerID: nil, seatedCamper: false, pendingJobID: nil, angle: CityVehicleHeading(direction: .init(dx: dx, dy: dy)).angle, duty: c.role)) } }
  }
  private func walkingState(_ a: Agent) -> AgentState {
    if drivers.pedestrianUmbrellas { return a.role == .worker || a.role == .courier ? .hurry : a.dog ? .walk : .umbrellaWalk }
    switch a.job {
    case .dispatched, .ferryArrival, .jog: return .hurry
    default: return a.role == .courier && rush ? .hurry : a.pose.state
    }
  }
  private func expression(_ a: Agent, _ home: Bool, _ watching: Bool, _ incident: Bool, _ talking: Bool, _ mutation: Double?, _ rebirth: Bool) -> (AgentState, String?, String?, String?) {
    let alarmIcon = "emote.alarm", heart = "emote.heart", p = a.pose
    if let mutation {
      if p.state == .carcosaTrance { return (.carcosaTrance, nil, nil, "Bowing to the Yellow Sign") }
      return (mutation < 1 ? .mutateBurst : .shamblePallid, nil, nil, "Pallid-masked actor") }
    if a.courtier { return (p.state, a.moving ? "emote.wonder" : nil, nil, p.reason) }
    if a.body.panic > 0 { return (.sprintPanic, alarmIcon, nil, "Fleeing a heavy footfall") }
    if let e = a.evacuation { if a.indoors { return (.wait, nil, nil, "Sheltering indoors") }
      if a.dog { return (.barkCorgi, alarmIcon, a.ownerID, "Barking and staying with their owner") }
      if a.moving { return (a.waiting || drivers.reduceMotion ? .cower : .sprintPanic, alarmIcon, nil, e.reason) }
      return (.cower, alarmIcon, nil, a.refuge == nil ? "Cowering without a clear route" : p.reason) }
    if !a.aboard && a.packEnd == nil {
      if incident { return (.idle, p.emote, nil, nil) }
      if watching { return (a.dog ? .sit : .idle, "emote.wonder", nil, rebirth ? "Watching the Golem" : "Watching the lease tractor beam") }
      if a.closing != nil { return (a.moving && !a.waiting ? .walk : .wait, nil, nil, nil) }
      if a.dog && stepSeconds <= (a.leap ?? Self.past) { return (.cheer, heart, nil, "Leaping for joy") }
      if stepSeconds <= (a.cheer ?? Self.past) { return (.cheer, heart, nil, "Cheering") }
      if celebrating(a) { return (.cheer, a.seed & 1 == 0 ? heart : "emote.spark", nil, "Celebrating a finished job") } }
    if home || a.aboard, let c = a.activity { return (c.state, c.emote, c.partnerID, c.reason) }
    if a.moving { if drivers.reduceMotion { return (.idle, p.emote, nil, nil) }
      if a.waiting { return (.idle, nil, nil, a.walk.waitingCrosswalk == nil ? "Waiting for the walk signal" : "Waiting for the crossing to clear") }
      let state = walkingState(a)
      if state != p.state || state == .hurry { return (state, p.emote, nil, nil) } }
    if talking { return (.chat, a.role == .scholar ? heart : "emote.coffee", p.partner, nil) }
    if p.state == .chat, p.partner != nil { return (.idle, nil, nil, "Waiting for a friend") }
    return (p.state, p.emote, nil, nil) } }
final class LaborLedger {
  // Jobs, shifts, camping and walking reference the same resident, including while indoors.
  final class Person {
    var body: Locomotion.Body
    var team: UInt8 = 0, carry: UInt8 = 0
    init(age: Double, kind: Locomotion.Kind = .civilian, bodyID key: UInt32) {
      body = .init(id: key, kind: kind, plot: 0, p: .zero, hp: kind.health)
      body.owner = .citizen(key); body.ctl = .hold; body.lifeAge = age }
    var severity = 0.0, jobless = DurationIntegrator()
    var releasedFrom: String?
    // W44 burnout strain: the bound slot's burn depth β = log1p(burnAge/3600), set by the integrator.
    var strain = 0.0
    var exposureKnown = false
    var working: Bool { releasedFrom == nil && team != 0 }
  }
  // Night cold in [0, 1] (weather/night). Camp members heat up on cold nights (W44 §6.2 medical coupling).
  var cold = 0.0
  private(set) var people: [String: Person] = [:], ids: [String] = []
  private(set) var cap = 0, arrivals = 0, deaths = 0
  private(set) var hadReleases = false
  private var serial: UInt32 = 0, initial: Int?, arrivalCarry = 0.0
  private var lastBeat: Double?, disembarked = 0

  // The same census pays for the emergency compound, occupied households and
  // the workforce. Reserve full IDs for mobile people only as they emerge.
  private var reserved = 0, unmeteredHomes = 0, fieldDeaths = 0
  static func budget(_ ram: Int) -> Int { Int(SiteCapacity.population(Double(ram)).rounded()) }
  private(set) var households: [UInt16: Int] = [:], seats = 0
  private var opened = false
  func open(_ city: CityScape) {
    guard !opened else { return }
    opened = true
    let ram = city.hostRAM_MB
    var homes = [UInt16: Int](), apportioned = 0, share = 0.0
    unmeteredHomes = 0
    for (i, p) in city.plots.enumerated() {
      let count: Int
      if (p.facts.memory?.total ?? 0) > 0 {
        share += 0.25 * SiteCapacity.population(p.capacity.ramMB)
        let target = Int(share.rounded()); count = target - apportioned; apportioned = target
      } else {
        // A host with no memory telemetry is not a zero-population district.
        count = Locomotion.householdSize; unmeteredHomes += count
      }
      if count > 0 { homes[UInt16(i + 1)] = count }
    }
    households = homes
    // The physical fleet defines the number of actual seats. Leave room for
    // both working and off-duty civilians even on a tiny metered installation.
    let manifest = Crew.stationCapacity
    seats = ram > 0 ? min(manifest, Self.budget(ram) / 4) : manifest
    if ram == 0 { unmeteredHomes += seats }
    reserved = homes.values.reduce(seats, +)
  }
  func configure(ram: Int, unmetered: Int = 0) {
    cap = Self.budget(ram) + unmetered + unmeteredHomes
    guard initial == nil, cap > 0 else { return }
    initial = cap
    let available = max(0, cap - reserved)
    ids.reserveCapacity(available); people.reserveCapacity(available)
    for _ in 0..<available {
      let sample = Double(SplitMix64.mix(UInt64(serial)) >> 11) * 0x1p-53
      mint(age: expm1(sample * 5.5) * 86_400)
    }
  }

  @discardableResult private func mint(age: Double) -> String {
    serial += 1
    let body = CityIdentity.worker.id(serial), id = CityIdentity.workerName(body)
    ids.append(id); people[id] = Person(age: age, bodyID: body)
    return id
  }

  @discardableResult func transferStreet(_ bodies: [UInt32], agents: CityAgentSystem) -> Bool {
    guard !bodies.isEmpty else { return false }
    var moved = Set<String>()
    for body in bodies {
      let id = CityIdentity.workerName(body)
      if people.removeValue(forKey: id) != nil { moved.insert(id) } }
    guard !moved.isEmpty else { return false }
    // The same people are now field bodies, not deaths or arrivals.
    reserved += moved.count; ids.removeAll { moved.contains($0) }
    agents.relinquishStreet(moved)
    return true
  }

  func retired(_ id: String) {
    guard people.removeValue(forKey: id) != nil else { return }
    ids.removeAll { $0 == id }; deaths += 1
  }

  func bind(_ id: String, user: String) {
    guard let person = people[id] else { return }
    person.team = Self.team(user); person.releasedFrom = nil; person.carry = 0; person.severity = 0
  }

  func prop(_ id: String, carry: UInt8) { people[id]?.carry = carry }

  func release(_ id: String, from plot: String, severity: Double) {
    guard let person = people[id] else { return }
    person.releasedFrom = plot; person.severity = severity
    let temperament = Double(person.body.temperament)
    person.carry = temperament < severity ? 2 : temperament < 0.6 ? 1 : 0
  }

  func advance(beat: Double, ferry: CityVehicleSystem.PortCall, agents: CityAgentSystem, fatalities: Int = 0) {
    let dt = min(1, max(0, beat - (lastBeat ?? beat))); lastBeat = beat
    let retention = exp(-dt / 120)
    let gains = (fatigue: Curve.lag(dt, 7_200), heat: Curve.lag(dt, 1_800), morale: Curve.lag(dt, 3_600))
    hadReleases = false
    for p in people.values {
      p.body.lifeAge += dt
      let released = p.releasedFrom != nil
      if released { hadReleases = true }
      p.jobless.step(x: released ? 1 : 0, dt: dt, wake: 60)
      p.severity *= retention
      Self.advanceNeeds(p, dt: dt, cold: cold, gains: gains)
    }
    for id in agents.laborDeaths { retired(id) }
    let lost = max(0, fatalities - fieldDeaths)
    fieldDeaths = fatalities; deaths += lost; reserved -= lost
    let deficit = max(0, cap - reserved - people.count)
    arrivalCarry = min(Double(deficit), arrivalCarry + dt * Double(deficit) / 120)
    if case .docked = ferry {
      if arrivalCarry >= 1, disembarked < 24, agents.landLabor({ mint(age: 0) }) {
        arrivals += 1; disembarked += 1; arrivalCarry -= 1 }
    } else { disembarked = 0 }
    assert(initial == nil || people.count + reserved == (initial ?? 0) + arrivals - deaths)
  }

  // W40 §3.1a needs, continuous first-order laws (sim seconds). Shift load relaxes fatigue toward
  // 1 + 0.6·β, so only burnt-out slots push workers past the exhaustion knee (1.25) of m_b.
  private static func advanceNeeds(_ p: Person, dt: Double, cold: Double, gains: (fatigue: Double, heat: Double, morale: Double)) {
    let target = p.working ? 1 + 0.6 * max(0, p.strain) : 0
    let fatigue = Double(p.body.fatigue)
    p.body.fatigue = Float(max(0, fatigue + (target - fatigue) * gains.fatigue))
    p.body.appetite = Float(Double(p.body.appetite) + dt / 21_600)
    let exposure = cold * (p.releasedFrom == nil ? 0.2 : 1), heat = Double(p.body.heat)
    p.body.heat = Float(max(0, heat + (exposure - heat) * gains.heat))
    let rest = 0.5 - 0.3 * p.jobless.band(300, 86_400), morale = Double(p.body.morale)
    p.body.morale = Float(morale + (rest - morale) * gains.morale)
  }

  // ErrandMarket fit per venue: one continuous score per person, negative = not a candidate.
  func fit(_ id: String, for venue: ErrandMarket.Venue) -> Double {
    guard let p = people[id] else { return -1 }
    let fatigue = p.body.fatigue
    switch venue {
    case .medic, .doctor, .standby: return ErrandMarket.medicFit(fatigue: fatigue) + (p.working ? 0 : 0.3)
    case .clinic: return ErrandMarket.clinicScore(need: CityMedicine.need(p.body), mobility: CityMedicine.mobility(p.body))
    case .snack: return p.working ? Curve.ss(1, 3, Double(fatigue)) : -1
    case .ration: return p.releasedFrom == nil ? -1 : 0.1 + Double(p.body.appetite) + Double(p.body.heat)
    case .volunteer: return p.releasedFrom == nil ? Double(p.body.morale) : -1
    case .wander: return p.releasedFrom == nil ? -1 : 0.1 + log1p(p.jobless.age / 300)
    case .repair: return p.working ? ErrandMarket.medicFit(fatigue: fatigue) : -1
    case .relay: return p.working ? 1.2 - 0.4 * Double(fatigue) : -1
    case .clinicDischarge: return -1
    }
  }

  // A served ration or snack relieves the need it was scored on (no cliff: relief scales with the need).
  func serve(_ id: String, at venue: ErrandMarket.Venue) {
    guard let p = people[id] else { return }
    switch venue {
    case .ration: p.body.appetite *= 0.2; p.body.heat *= 0.5; p.body.morale = min(1, p.body.morale + 0.05)
    case .snack: p.body.fatigue *= 0.92
    case .volunteer: p.body.morale = min(1, p.body.morale + 0.05)
    default: break
    }
  }

  static func team(_ user: String) -> UInt8 {
    let hash = user.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
    return UInt8(hash % 12 + 1)
  }

  static func seniority(_ age: Double) -> Double { Curve.ss(2, 5, log1p(max(0, age) / 86_400)) }

  static func severity(_ state: String) -> Double {
    switch state.uppercased() {
    case "COMPLETED": 0
    case "CANCELLED": 0.6
    case "DRAIN", "DRAINING": 0.8
    case "TIMEOUT": 0.85
    case "FAILED", "OOM", "OUT_OF_MEMORY", "NODE_FAIL": 1
    default: 0.5
    }
  }
}
enum ErrandMarket {
  enum Venue: Hashable, Sendable {
    case medic(String), doctor(Int), clinic(Int), standby(String), snack(String)
    case ration(Int), volunteer(Int), wander(Int), repair(String), relay(String)
    case clinicDischarge
  }

  static func medicWant(urgency: Double) -> Double { 2 * Curve.ss(0, 0.3, urgency + 0.2) }
  static func doctorWant(patients: Int) -> Double { 1 + 0.25 * Double(patients) }
  static func clinicScore(need: Double, mobility: Double) -> Double { 2.2 * need * mobility }
  // Same onset and value at 3 as the old smoothstep, but demand keeps growing beyond 3.
  private static func logDemand(_ value: Double) -> Double {
    let x = max(0, value - 1) / 2
    return log1p(x * x) / log(2)
  }
  static func standbyWant(burnDepth: Double) -> Double { 2 * logDemand(burnDepth) }
  static func snackWant(staff: Int, meanFatigue: Double) -> Double { 0.15 * Double(staff) * logDemand(meanFatigue) }
  static func rationWant(members: Int, meanAppetite: Double) -> Double { Double(members) * Curve.ss(0.3, 1, meanAppetite) }
  static func volunteerWant(members: Int) -> Double { 1 + Double(members) / 12 }
  static func wanderWant(members: Int, age: Double) -> Double { Double(members) * Curve.ss(86_400, 259_200, age) }
  static func repairWant(fault: Double, integrity: Double) -> Double { 0.5 + 2 * fault + 1.5 * (1 - integrity) }
  static func medicFit(fatigue: Float) -> Double { 1 - 0.4 * Double(fatigue) }

  struct Book<ID: Hashable & Comparable & Sendable>: Sendable {
    private(set) var assigned: [ID: Venue] = [:]
    private(set) var crews: [Venue: [ID]] = [:]

    func members(_ venue: Venue) -> [ID] { crews[venue] ?? [] }

    @discardableResult mutating func clear(_ venue: Venue, want: Double, pool: [ID], fit: (ID) -> Double)
      -> (hired: [ID], released: [ID]) {
      let available = Set(pool)
      typealias Candidate = (id: ID, fit: Double)
      func outranks(_ a: Candidate, _ b: Candidate) -> Bool { a.fit == b.fit ? a.id < b.id : a.fit > b.fit }
      var keep = [Candidate](), hired = [ID](), released = [ID]()
      for id in members(venue) {
        let score = available.contains(id) ? fit(id) + 0.5 : -.infinity
        if score > 0 && want > 0 { keep.append((id, score)) }
        else { assigned[id] = nil; released.append(id) }
      }
      keep.sort(by: outranks)
      while Double(keep.count) >= want + 1, let id = keep.popLast()?.id {
        assigned[id] = nil; released.append(id)
      }
      if Double(keep.count) < want {
        let candidates = pool.compactMap { id -> Candidate? in
          guard assigned[id] == nil else { return nil }
          let score = fit(id)
          return score > 0 ? (id, score) : nil
        }.sorted(by: outranks)
        for c in candidates where Double(keep.count) < want {
          keep.append(c); assigned[c.id] = venue; hired.append(c.id)
        }
      }
      crews[venue] = keep.isEmpty ? nil : keep.map(\.id)
      return (hired, released)
    }
  }

  struct RelayOrder: Equatable, Sendable {
    let predecessor, successor: String
    var destinationPlot: String?
  }

  struct Relay: Sendable {
    enum Phase: Equatable, Sendable { case waiting, passing, walking, handedOff }
    let predecessor, successor, holder: String
    let source, destination: CGPoint
    private(set) var phase: Phase = .waiting, elapsed = 0.0
    var blend: Double { Curve.ss(0, 0.5, elapsed) }
    var baton: CGPoint {
      let t = CGFloat(blend)
      return .init(x: source.x + (destination.x - source.x) * t, y: source.y + (destination.y - source.y) * t)
    }
    init(predecessor: String, successor: String, holder: String, source: CGPoint, destination: CGPoint) {
      (self.predecessor, self.successor, self.holder, self.source, self.destination) = (predecessor, successor, holder, source, destination)
    }
    mutating func step(dt: Double, predecessorPresent: Bool, successorCurrent: Bool, arrived: Bool) {
      if phase == .waiting, !predecessorPresent || successorCurrent { phase = .passing }
      if phase == .passing {
        elapsed += dt
        if elapsed >= 0.5 { phase = source == destination ? .handedOff : .walking }
      }
      if phase == .walking, arrived { phase = .handedOff }
    }
  }
  static func links(_ plots: [CityPlot]) -> [(CityPlot, CityPlot)] {
    guard let start = plots.first else { return [] }
    var linked = [start], remaining = Array(plots.dropFirst()), edges: [(CityPlot, CityPlot)] = []
    while !remaining.isEmpty {
      var nearest = CGFloat.infinity, route = (source: 0, target: 0)
      for (i, a) in linked.enumerated() {
        for (j, b) in remaining.enumerated() {
          let d = a.footprint.cityCenter.cityDistance(b.footprint.cityCenter)
          if d < nearest { (nearest, route) = (d, (i, j)) }
        }
      }
      let target = remaining.remove(at: route.target)
      edges.append((linked[route.source], target)); linked.append(target)
    }
    return edges
  }
}
// Residents are moved into these compartments, never spawned. Street is a projection of
// LaborLedger; drainTransfers relinquishes its authoritative IDs when the projection is extracted.
struct CityMedicine: Sendable {
  typealias Body = Locomotion.Body
  typealias Route = (CGPoint, CGPoint, Travel) -> [CGPoint]?
  enum Travel { case foot, ambulance }
  struct Site: Sendable {
    let door, curb, portal: CGPoint
    var beds = 24
    // The ambulance backs in. Its rear transfer point and the chassis
    // centre are distinct, including at mutual-aid stalls along the curb.
    let bay, parked, cell: @Sendable (Int) -> CGPoint
    var along = CGVector(dx: 1, dy: 0)
    static func hospital(_ site: CityHospitalSite, portal: CGPoint) -> Self {
      .init(door: site.door, curb: site.curb, portal: portal, bay: site.bay, parked: { site.stall($0).cityCenter }, cell: site.cell, along: site.along)
    }
    func heading(_ i: Int) -> CGVector { bay(i).cityUnit(to: parked(i)) }
  }

  enum Pose: Sendable { case walk, medic, tend, carry, stretcher, cot, wrapped, doctor, discharge }
  struct Figure: Sendable {
    let body: Body, pose: Pose
    var heading: CGVector = .init(dx: 1, dy: 0)
  }

  struct Patient: Sendable {
    var body: Body
    private var discharge = 0.0
    func need() -> Double { CityMedicine.need(body) }
    mutating func recover(dt: Double, care: Double, seed: UInt64) -> Bool {
      let v = Double(body.vitality), down = body.prone
      let decay = down ? (1 - care) * Curve.ss(0.05, -0.25, v) / 200 : 0
      body.vitality = Float(v + (1 - v) * Curve.lag(dt * care, 600) - dt * decay)
      body.viralLoad *= Float(exp(-dt * care / 480))
      body.trauma *= Float(exp(-dt * care / 900))
      body.fatigue = max(0, body.fatigue - Float(dt * (1 + 2 * care) / 1_200))
      if down && body.vitality >= 0.05 { body.surface = .ground }
      let wellness = 1 - need()
      discharge += dt * 0.004 * wellness * wellness * care
      return discharge >= CityMedicine.threshold(seed ^ UInt64(body.id) ^ 0xD15C)
    }
  }

  struct Ambulance: Sendable {
    enum Phase: Equatable, Sendable { case idle, incoming, outbound, alight, tend, carry, board, returning, unload, outgoing }
    let id: String, serial, bay: Int
    var role: CityResponse { .ambulance }
    var phase: Phase = .idle, p: CGPoint, heading = CGVector(dx: 1, dy: 0)
    var crew: [Body] = [], patient: Body?, claim: UInt32?
    var urgency = 0.0, timer = 0.0, hazard = 0.0, dispatchCount: UInt64 = 0
    var path: Locomotion.Path?, returnPath: Locomotion.Path?, intakePath: Locomotion.Path?
    var skipped = Set<UInt32>()
    var responding: Double { Curve.ss(0.05, 0.4, urgency) }
    var seats: [Body] {
      guard phase == .idle || phase == .outbound || phase == .returning else { return [] }
      var bodies = crew
      if let patient { bodies.append(patient) }
      return bodies
    }
    mutating func seatCrew() {
      for i in crew.indices {
        crew[i].ctl = .ride(host: id, seat: i)
        CityMedicine.place(&crew[i], p)
      }
    }
    mutating func setStretcher(at point: CGPoint, carrying: Bool) {
      let center = CityMedicine.anchor(point)
      let d = SIMD3(Float(heading.dx), Float(heading.dy), 0) * (CityStretcherCarry.bearerSpan / 2)
      for i in crew.indices {
        crew[i].beginStride(standing: carrying && patient?.load == 2, pace: carrying ? .walk : .run)
        crew[i].p = crew.count == 1 ? center : center + (i == 0 ? d : -d)
        crew[i].ctl = .hold
      }
      if var b = patient {
        b.prev = b.p
        if carrying, let first = crew.first, let last = crew.last { b.p = CityStretcherCarry.patientAnchor(first.p, last.p) }
        else { b.p = center }
        b.ctl = .hold; b.load = carrying ? 2 : 0
        b.target = carrying ? Int32(truncatingIfNeeded: crew.first?.id ?? 0) : -1
        patient = b
      }
    }
  }

  struct Hospital: Sendable {
    let site: Site
    var ward: [Patient] = [], staff: [Body] = []
    // The cell index belongs to the booking, not the body's index in an array.
    var cots: [Int: Patient] = [:], walkQueue: [Body] = []
    var ambulances: [Ambulance] = []
    var waiting: [Walker] = []
    var triage = DurationIntegrator()
    private var aid = 0.0, admission = 0.0, admissionCount: UInt64 = 0, vehicleSerial = 0, freeCot = 0
    private(set) var rho = 0.0, lastTransfer = -Double.infinity, tents = 0.0, floodlights = 0.0

    var patients: Int { ward.count + cots.count }
    var vacancies: Int {
      let doctors = Int(ceil(ErrandMarket.doctorWant(patients: patients)))
      var openings = max(0, doctors - staff.count)
      for unit in ambulances where unit.phase == .idle {
        openings += max(0, Int(ceil(ErrandMarket.medicWant(urgency: unit.urgency))) - unit.crew.count)
      }
      for person in waiting {
        if case .clinic = person.destination { continue }
        openings -= 1
      }
      return max(0, openings)
    }
    var omega: Double { log1p(rho) }
    var triageDepth: Double { log1p(triage.age / 600) }
    var triageTint: Double { 0.35 * Curve.ss(0, 1, triageDepth) }
    var spillCount: Int { max((cots.keys.max() ?? -1) + 1, Int(tents.rounded(.up))) }
    var held: Int {
      patients + staff.count + walkQueue.count + waiting.count +
        ambulances.reduce(0) { $0 + $1.crew.count + ($1.patient == nil ? 0 : 1) }
    }

    init(site: Site, index: Int) {
      self.site = site
      for k in 0..<CityHospitalSite.baseBays { addAmbulance(at: k, hospital: index, p: site.parked(k)) }
    }

    private mutating func addAmbulance(at bay: Int, hospital: Int, p: CGPoint) {
      ambulances.append(.init(id: "ambulance-\(hospital)-\(vehicleSerial)", serial: vehicleSerial, bay: bay, p: p, heading: site.heading(bay)))
      vehicleSerial += 1
    }

    mutating func mutualAid(dt: Double, demand: Double, hospital: Int, route: Route, field: inout [Body]) {
      let fleet = ambulances.count { $0.phase != .outgoing }, want = Double(CityHospitalSite.baseBays) + 1.6 * log1p(demand / 1.5)
      aid += dt * (want - Double(fleet)) / 120
      if aid >= 1 {
        let occupied = Set(ambulances.map(\.bay))
        var bay = 0
        while occupied.contains(bay) { bay += 1 }
        let end = site.parked(bay)
        guard let path = Locomotion.Path.planned(from: site.portal, to: end, travel: .ambulance, route: route) else { return }
        addAmbulance(at: bay, hospital: hospital, p: site.portal)
        let i = ambulances.count - 1
        (ambulances[i].phase, ambulances[i].path) = (.incoming, path)
        aid -= 1
      } else if aid <= -1, fleet > CityHospitalSite.baseBays, let i = ambulances.lastIndex(where: { $0.phase == .idle }),
                !waiting.contains(where: { $0.destination == .medic(ambulances[i].id) }),
                let path = Locomotion.Path.planned(from: ambulances[i].p, to: site.portal, travel: .ambulance, route: route) {
        let p = ambulances[i].p
        for b in ambulances[i].crew { CityMedicine.release(b, at: p, field: &field) }
        ambulances[i].crew.removeAll()
        (ambulances[i].phase, ambulances[i].path) = (.outgoing, path)
        aid += 1
      }
    }

    mutating func admit(_ body: Body, now: Double) {
      var b = body
      b.target = -1; b.load = 0; b.ctl = .hold
      if ward.count < site.beds {
        CityMedicine.place(&b, site.door)
        ward.append(.init(body: b))
      } else {
        while cots[freeCot] != nil { freeCot += 1 }
        CityMedicine.place(&b, site.cell(freeCot), lift: Float(CityScale.world(CityScale.Medical.cot)))
        cots[freeCot] = .init(body: b)
      }
      lastTransfer = now
    }

    mutating func processArrivals(dt: Double, now: Double, seed: UInt64, field: inout [Body]) {
      for i in waiting.indices.reversed() {
        if waiting[i].pause > 0 { waiting[i].pause -= dt; continue }
        let arrived = waiting[i].path.advance(CGFloat(2.4 * dt))
        let point = waiting[i].path.p
        waiting[i].body.beginStride()
        CityMedicine.place(&waiting[i].body, point)
        if arrived {
          let walker = waiting.remove(at: i)
          switch walker.destination {
          case .medic(let id):
            if let j = ambulances.firstIndex(where: { $0.id == id && $0.phase == .idle }) {
              ambulances[j].crew.append(walker.body); ambulances[j].seatCrew()
            } else {
              CityMedicine.release(walker.body, at: point, field: &field)
            }
          case .doctor: staff.append(walker.body); lastTransfer = now
          case .clinic: walkQueue.append(walker.body)
          case .clinicDischarge: CityMedicine.release(walker.body, at: site.door, healed: true, field: &field)
          default: preconditionFailure("Only medical walkers enter the hospital")
          }
        }
      }
      if !walkQueue.isEmpty {
        admission += dt * (0.08 + Double(staff.count) * 0.16)
        var throughput = 8
        while throughput > 0, !walkQueue.isEmpty {
          let edge = CityMedicine.threshold(seed ^ admissionCount ^ 0xAD017)
          guard admission >= edge else { break }
          admission -= edge; admissionCount &+= 1; throughput -= 1
          admit(walkQueue.removeFirst(), now: now)
        }
        let direction = site.door == site.curb ? CGVector(dx: 0, dy: 1) : site.door.cityUnit(to: site.curb)
        for i in walkQueue.indices {
          CityMedicine.place(&walkQueue[i], site.curb.cityShift(direction.cityNormal, 0.65 * CGFloat(i)))
        }
      } else { admission = 0 }
    }

    mutating func treat(dt: Double, now: Double, seed: UInt64, field: inout [Body], deaths: inout [Body]) {
      let s = Double(staff.count), care = 4 * s / (4 * s + Double(patients) + 0.5)
      for i in ward.indices.reversed() {
        let discharged = ward[i].recover(dt: dt, care: care, seed: seed)
        if ward[i].body.vitality < Body.recycleVitality { deaths.append(ward.remove(at: i).body) }
        else if discharged {
          CityMedicine.release(ward.remove(at: i).body, at: site.door, healed: true, field: &field)
          lastTransfer = now
        }
      }
      for i in cots.keys.sorted() {
        let discharged = cots[i]!.recover(dt: dt, care: 0.6 * care, seed: seed)
        let dead = cots[i]!.body.vitality < Body.recycleVitality
        guard dead || discharged else { continue }
        let b = cots.removeValue(forKey: i)!.body
        freeCot = min(freeCot, i)
        if dead { deaths.append(b); continue }
        waiting.append(.init(body: b, destination: .clinicDischarge,
                             path: .init(from: CGPoint(city: b.p), to: site.door, via: []), pause: 1.2))
        lastTransfer = now
      }
      let work = Float(dt / 10_800 * (1 + 0.5 * Curve.ss(0.5, 2, rho)))
      for i in staff.indices.reversed() {
        staff[i].fatigue += work
        if CityMedicine.need(staff[i]) > 0 {
          admit(staff.remove(at: i), now: now)
        }
      }
      while let doctor = staff.last, Double(staff.count) >= ErrandMarket.doctorWant(patients: patients) + 1 {
        staff.removeLast(); CityMedicine.release(doctor, at: site.door, field: &field)
      }
    }

    mutating func updateTriage(dt: Double) {
      let bays = ambulances.count { $0.phase == .returning || $0.phase == .unload ? $0.patient != nil : false }
      rho = Double(patients + walkQueue.count + bays) / Double(site.beds)
      triage.step(x: Curve.ss(0.55, 1.05, rho), dt: dt, wake: 900)
      let wanted = 0.17 * Double(cots.count) + 1.5 * triageDepth
      func unfold(_ count: Double, toward target: Double) -> Double {
        let delta = target - count
        return count + delta * min(1, 0.24 * dt / hypot(delta, 0.72))
      }
      tents = unfold(tents, toward: wanted)
      floodlights = unfold(floodlights, toward: (1 + 2 * triageDepth) * Curve.ss(0, 1, wanted))
    }
  }

  struct Walker: Sendable {
    var body: Body
    let destination: ErrandMarket.Venue
    var path: Locomotion.Path, pause = 0.0
  }

  private struct Sample: Sendable {
    let id: UInt32, p: CGPoint, need, mobility, trauma: Double
    func urgency(distance: Double) -> Double { need * (1 - mobility) * (1 + 0.5 * trauma) / (1 + distance / 60) }
  }

  private(set) var hospitals: [Hospital], demand = 0.0
  var ambulances: [Ambulance] { hospitals.flatMap(\.ambulances) }
  var held: Int { hospitals.reduce(0) { $0 + $1.held } }
  /// Authoritative custody, including clinically invisible people. An ambulance claim
  /// does not count: the caller still owns that body until the crew physically takes it.
  func patientOrStaff(_ id: UInt32) -> Body? {
    for hospital in hospitals {
      if let patient = hospital.ward.first(where: { $0.body.id == id }) { return patient.body }
      if let patient = hospital.cots.values.first(where: { $0.body.id == id }) { return patient.body }
      if let patient = hospital.walkQueue.first(where: { $0.id == id }) { return patient }
      if let walker = hospital.waiting.first(where: { $0.body.id == id }) { return walker.body }
      if let staff = hospital.staff.first(where: { $0.id == id }) { return staff }
      for ambulance in hospital.ambulances {
        if let patient = ambulance.patient, patient.id == id { return patient }
        if let medic = ambulance.crew.first(where: { $0.id == id }) { return medic }
      }
    }
    return nil
  }
  private let seed: UInt64
  private var tick = 0, now = 0.0
  private var buckets = Array(repeating: [Sample](), count: 8), walkHazards = [UInt32: Double]()
  private var skippedHires: [ErrandMarket.Venue: Set<UInt32>] = [:]
  private var transfers = [UInt32](), deaths = [Body]()

  init(sites: [Site] = [], seed: UInt64 = 0) {
    self.seed = seed
    hospitals = sites.enumerated().map { Hospital(site: $0.element, index: $0.offset) }
  }

  mutating func drainTransfers() -> [UInt32] { defer { transfers = [] }; return transfers }
  mutating func drainDeaths() -> [Body] { defer { deaths = [] }; return deaths }

  /// Restore a historical intake from existing residents; ownership passes to the ward.
  mutating func intake(_ cohort: [Body], duration: Double) {
    guard !hospitals.isEmpty else { return }
    for b in cohort { hospitals[0].admit(b, now: now) }
    hospitals[0].updateTriage(dt: duration)
  }

  static func need(_ b: Body) -> Double {
    let v = Double(b.vitality), f = Double(b.fatigue)
    let injury = Curve.ss(0.2, 1, 1 - v), exhaustion = Curve.ss(1.25, 3, f)
    let infection = b.kind == .zombie ? 0 : Curve.ss(0, 0.5, Double(b.viralLoad))
    let trauma = Curve.ss(0.1, 0.8, Double(b.trauma))
    let down = b.prone ? Curve.ss(Double(Body.recycleVitality), 0, v) : 0
    return max(injury, exhaustion, infection, trauma, down)
  }

  static func mobility(_ b: Body) -> Double {
    b.prone ? 0 : Curve.ss(0, 0.6, Double(b.vitality)) * (1 - Curve.ss(2, 4, Double(b.fatigue)))
  }

  static func anchor(_ p: CGPoint) -> SIMD3<Float> { .init(Float(p.x), Float(p.y), Locomotion.bridgeSupport(p)) }
  static func place(_ b: inout Body, _ p: CGPoint, lift: Float = 0) {
    b.prev = b.p; b.p = anchor(p) + SIMD3(0, 0, lift); b.floor = b.p.z - lift
  }

  static func release(_ body: Body, at p: CGPoint, healed: Bool = false, field: inout [Body]) {
    var b = body
    place(&b, p); b.prev = b.p; b.v = .zero
    b.kind = .civilian; b.ctl = .combat; b.surface = .ground; b.target = -1; b.load = 0; b.plot = 0
    b.aim = nil; b.desired = .zero; b.turn = -1; b.box = -1; b.tactic = .hold
    if healed { b.morale = min(1, b.morale + 0.10) }
    field.append(b)
  }

  private static func threshold(_ key: UInt64) -> Double {
    -log(Double((SplitMix64.mix(key) >> 11) + 1) * 0x1p-53)
  }

  private static func eligible(_ b: Body) -> Bool {
    // Mobile runners may arrive with genuine injuries or early infection, but a
    // committed evacuation, transformation or crew cannot be pre-empted by pickup.
    (b.kind == .civilian || b.kind == .runner && b.turn < 0 && !b.evacuating || b.kind.crew && b.prone) &&
      (b.surface == .ground || b.prone) && b.vitality > Body.recycleVitality &&
      b.slot < 0 && b.target < 0 && b.load == 0 && !b.winching
  }

  private static func labor(_ b: Body) -> Bool {
    b.kind == .civilian && b.owner == .citizen(b.id) && CityIdentity.worker.contains(b.id)
  }

  private static func take(_ id: UInt32, street: inout [Body], field: inout [Body], transfers: inout [UInt32],
                           asStaff: Bool = false) -> Body? {
    func permitted(_ b: Body) -> Bool {
      eligible(b) && (asStaff ? b.kind == .civilian && !b.prone : need(b) > 0)
    }
    if let i = field.firstIndex(where: { $0.id == id }) {
      guard permitted(field[i]), !field.contains(where: { $0.target == Int32(truncatingIfNeeded: id) }) else { return nil }
      return field.remove(at: i)
    }
    guard let i = street.firstIndex(where: { $0.id == id && labor($0) && permitted($0) }) else { return nil }
    transfers.append(id)
    return street.remove(at: i)
  }

  mutating func step(dt: Double, street: inout [Body], field: inout [Body], route: Route) {
    guard !hospitals.isEmpty, dt > 0 else { return }
    now += dt
    let stride = tick & 7
    tick &+= 1
    var refresh = [Sample]()
    func sample(_ b: Body) {
      guard Int(b.id & 7) == stride, Self.eligible(b) else { return }
      let need = Self.need(b)
      guard need > 0 else { return }
      refresh.append(.init(id: b.id, p: .init(city: b.p), need: need, mobility: Self.mobility(b), trauma: Double(b.trauma)))
    }
    for b in street where Self.labor(b) { sample(b) }
    for b in field { sample(b) }
    buckets[stride] = refresh

    var claims = Set<UInt32>(), idle = [CGPoint]()
    for h in hospitals {
      for a in h.ambulances {
        if let id = a.claim { claims.insert(id) }
        if a.phase == .idle, !a.crew.isEmpty { idle.append(a.p) }
      }
    }
    var demand = 0.0
    for samples in buckets {
      for s in samples {
        let distance = idle.reduce(Double.infinity) { min($0, Double($1.cityDistance(s.p))) }
        demand += s.urgency(distance: distance.isFinite ? distance : 0) + 0.5 * s.need * s.mobility
      }
    }
    self.demand = demand

    // Demand is sampled in eight stripes, but custody changes immediately. A
    // stale sample must never send another crew after a resident already inside.
    // Clinics have no admission capacity cap. Mobility and accumulated need select
    // arrivals; the door processes them at its finite service rate.
    for s in refresh where s.mobility > 0 && !claims.contains(s.id) {
      let score = ErrandMarket.clinicScore(need: s.need, mobility: s.mobility)
      let hazard = (walkHazards[s.id] ?? 0) + 8 * dt * 0.035 * score
      walkHazards[s.id] = hazard
      guard hazard >= Self.threshold(seed ^ UInt64(s.id) ^ 0xC11C) else { continue }
      let nearby = hospitals.indices.sorted { hospitals[$0].site.curb.cityDistance(s.p) < hospitals[$1].site.curb.cityDistance(s.p) }
      for h in nearby {
        guard let path = Locomotion.Path.planned(from: s.p, to: hospitals[h].site.curb, travel: .foot, route: route) else { continue }
        guard let b = Self.take(s.id, street: &street, field: &field, transfers: &transfers) else { break }
        hospitals[h].waiting.append(.init(body: b, destination: .clinic(h), path: path))
        clearSample(b.id); claims.insert(s.id)
        break
      }
    }

    // Keep a stable order for the floating-point drive and deterministic tie breaks.
    if stride == 0, !walkHazards.isEmpty {
      let live = Set(buckets.joined().map(\.id))
      walkHazards = walkHazards.filter { live.contains($0.key) }
    }
    for h in hospitals.indices {
      let salt = seed ^ UInt64(h) &* 0x9E3779B97F4A7C15
      hospitals[h].mutualAid(dt: dt, demand: demand, hospital: h, route: route, field: &field)
      if stride == 0 { recruit(hospital: h, claims: &claims, street: &street, field: &field, route: route) }
      let site = hospitals[h].site
      for a in hospitals[h].ambulances.indices {
        var unit = hospitals[h].ambulances[a]
        var admitted: Body?
        if unit.phase == .idle, !unit.crew.isEmpty, !hospitals[h].waiting.contains(where: { $0.destination == .medic(unit.id) }) {
          Self.dispatch(&unit, site: site, dt: dt, seed: salt, samples: buckets, claims: &claims, route: route)
        } else {
          admitted = Self.drive(&unit, site: site, dt: dt, street: &street, field: &field, transfers: &transfers, route: route)
          if let id = hospitals[h].ambulances[a].claim, unit.claim == nil { clearSample(id) }
        }
        hospitals[h].ambulances[a] = unit
        if let admitted { hospitals[h].admit(admitted, now: now) }
      }
      hospitals[h].ambulances.removeAll { $0.phase == .outgoing && $0.path == nil }
      hospitals[h].processArrivals(dt: dt, now: now, seed: salt, field: &field)
      hospitals[h].treat(dt: dt, now: now, seed: salt, field: &field, deaths: &deaths)
      hospitals[h].updateTriage(dt: dt)
    }
  }

  private mutating func clearSample(_ id: UInt32) {
    buckets[Int(id & 7)].removeAll { $0.id == id }
    walkHazards[id] = nil
  }
  private mutating func recruit(hospital h: Int, claims: inout Set<UInt32>, street: inout [Body], field: inout [Body], route: Route) {
    func fill(_ venue: ErrandMarket.Venue, at point: CGPoint, staffed: Int, want: Double) {
      let expected = staffed + hospitals[h].waiting.count { $0.destination == venue }
      guard Double(expected) < want,
            let walker = Self.hire(venue, to: point, skipped: &skippedHires[venue, default: []], claims: &claims,
                                   street: &street, field: &field, transfers: &transfers, route: route) else { return }
      skippedHires[venue] = nil
      clearSample(walker.body.id)
      hospitals[h].waiting.append(walker)
    }
    fill(.doctor(h), at: hospitals[h].site.door, staffed: hospitals[h].staff.count,
         want: ErrandMarket.doctorWant(patients: hospitals[h].patients))
    for i in hospitals[h].ambulances.indices {
      let a = hospitals[h].ambulances[i]
      if a.phase == .idle { fill(.medic(a.id), at: a.p, staffed: a.crew.count, want: ErrandMarket.medicWant(urgency: a.urgency)) }
    }
  }

  private static func hire(_ venue: ErrandMarket.Venue, to: CGPoint, skipped: inout Set<UInt32>, claims: inout Set<UInt32>,
                           street: inout [Body], field: inout [Body], transfers: inout [UInt32], route: Route) -> Walker? {
    var best: Body?, bestFit = -Double.infinity
    func rank(_ b: Body) {
      guard b.kind == .civilian, eligible(b), !b.prone, !claims.contains(b.id), !skipped.contains(b.id) else { return }
      let fit = ErrandMarket.medicFit(fatigue: b.fatigue) - 2 * need(b) - Double(CGPoint(city: b.p).cityDistance(to)) / 300
      if fit > bestFit || fit == bestFit && b.id < (best?.id ?? .max) { best = b; bestFit = fit }
    }
    for b in street where labor(b) { rank(b) }
    for b in field { rank(b) }
    guard let best, bestFit > 0 else { skipped.removeAll(); return nil }
    let from = CGPoint(city: best.p)
    guard let path = Locomotion.Path.planned(from: from, to: to, travel: .foot, route: route),
          let body = take(best.id, street: &street, field: &field, transfers: &transfers, asStaff: true) else {
      skipped.insert(best.id); return nil }
    claims.insert(best.id)
    return .init(body: body, destination: venue, path: path)
  }

  private static func dispatch(_ a: inout Ambulance, site: Site, dt: Double, seed: UInt64, samples: [[Sample]], claims: inout Set<UInt32>, route: Route) {
    var candidate: Sample?, urgency = 0.0
    for bucket in samples {
      for s in bucket where !claims.contains(s.id) && !a.skipped.contains(s.id) {
        let u = s.urgency(distance: Double(a.p.cityDistance(s.p)))
        if u > urgency || u == urgency && u > 0 && s.id < (candidate?.id ?? .max) { candidate = s; urgency = u }
      }
    }
    guard let candidate else { a.skipped.removeAll(); return }
    a.hazard += dt * 0.5 * urgency
    guard a.hazard >= threshold(seed ^ UInt64(a.serial) ^ a.dispatchCount) else { return }
    // Reserve a complete trip before claiming a patient. RoadTree links are
    // bidirectional; the return follows the approach back to the same bay.
    guard let via = route(a.p, candidate.p, .ambulance) else { a.skipped.insert(candidate.id); return }
    let curb = via.last ?? candidate.p
    guard let intake = Locomotion.Path.planned(from: site.bay(a.bay), to: site.door, travel: .foot, route: route) else { return }
    let path = Locomotion.Path(from: a.p, to: curb, via: via)
    a.returnPath = Locomotion.Path(from: curb, to: a.p, via: Array(via.reversed()))
    a.intakePath = intake
    a.skipped.removeAll()
    (a.phase, a.claim, a.urgency, a.hazard, a.path) = (.outbound, candidate.id, urgency, 0, path)
    a.dispatchCount &+= 1; claims.insert(candidate.id)
  }

  private static func drive(_ a: inout Ambulance, site: Site, dt: Double, street: inout [Body], field: inout [Body],
                            transfers: inout [UInt32], route: Route) -> Body? {
    switch a.phase {
    case .idle: break
    case .incoming, .outbound, .returning, .outgoing:
      guard var path = a.path ?? (a.phase == .returning ? a.returnPath ?? Locomotion.Path.planned(from: a.p, to: site.parked(a.bay), travel: .ambulance, route: route) : nil)
      else { return nil }
      let arrived = path.advance(CGFloat(dt * (6 + 2 * a.responding)))
      a.p = path.p; a.heading = path.heading; a.path = arrived ? nil : path
      a.seatCrew()
      if var b = a.patient { place(&b, a.p); a.patient = b }
      guard arrived else { return nil }
      switch a.phase {
      case .incoming: a.phase = .idle; a.heading = site.heading(a.bay)
      case .outbound: a.phase = .alight; a.timer = 1
      case .returning:
        a.returnPath = nil; a.heading = site.heading(a.bay)
        if a.patient == nil { (a.phase, a.urgency) = (.idle, 0) }
        else { a.phase = .unload; a.path = a.intakePath; a.setStretcher(at: site.bay(a.bay), carrying: true) }
        a.intakePath = nil
      default: break
      }
    case .alight:
      a.timer -= dt
      guard a.timer <= 0 else { return nil }
      // An injured resident may have moved since sampling. A failed stretcher
      // approach must leave them in their original ledger, not stranded in carry.
      guard let id = a.claim, let patient = field.first(where: { $0.id == id }) ?? street.first(where: { $0.id == id }),
            let path = Locomotion.Path.planned(from: .init(city: patient.p), to: a.p, travel: .foot, route: route),
            let b = take(id, street: &street, field: &field, transfers: &transfers) else {
        if let id = a.claim { a.skipped.insert(id) }
        (a.claim, a.phase) = (nil, .returning); return nil
      }
      a.path = path; a.claim = nil; a.patient = b; a.phase = .tend; a.timer = a.crew.count == 1 ? 4.8 : 2.4
      a.setStretcher(at: .init(city: b.p), carrying: false)
    case .tend:
      a.timer -= dt
      if a.timer <= 0, let patient = a.patient {
        a.phase = .carry; a.setStretcher(at: .init(city: patient.p), carrying: true)
      }
    case .carry, .unload:
      guard let patient = a.patient else { return nil }
      let from = CGPoint(city: patient.p), end = a.phase == .carry ? a.p : site.door
      guard var path = a.path ?? Locomotion.Path.planned(from: from, to: end, travel: .foot, route: route) else { return nil }
      let arrived = path.advance(CGFloat(0.7 * 3.6 * dt))
      a.setStretcher(at: path.p, carrying: true)
      a.path = arrived ? nil : path
      guard arrived else { return nil }
      if a.phase == .carry { (a.phase, a.timer) = (.board, 1) }
      else {
        a.patient = nil; a.seatCrew()
        (a.phase, a.urgency) = (.idle, 0)
        return patient
      }
    case .board:
      a.timer -= dt
      if a.timer <= 0, var b = a.patient {
        b.target = -1; b.load = 0; b.ctl = .ride(host: a.id, seat: CityStretcherCarry.patientSeat); place(&b, a.p)
        a.patient = b; a.seatCrew(); a.phase = .returning
      }
    }
    return nil
  }

  // The medical roster owns treatment and attachments, not a second visual
  // person. Publish patients and staff alongside responders and pedestrians.
  func publish(into people: inout [CityAgentFrame], beat: Double) {
    let leaders = Set(ambulances.compactMap { $0.crew.first?.id })
    for figure in visible {
      let body = figure.body, delta = body.p - body.prev
      let heading = CityVoxelStack.angleStep(heading: atan2(figure.heading.dy, figure.heading.dx))
      let dress: CityActorDress
      switch figure.pose {
      case .medic: dress = .init(role: .medic, pose: .rush)
      case .tend: dress = .init(role: .medic, pose: .kneelTend)
      case .carry: dress = .init(role: .medic, pose: .stretcherCarry, leading: leaders.contains(body.id))
      case .stretcher: dress = .init(role: .patient, pose: body.load == 2 ? .stretcherLie : .lieRest)
      case .cot: dress = .init(role: .patient, pose: .cotLie)
      case .wrapped: dress = .init(role: .patient, pose: .sitWrapped)
      case .doctor: dress = .init(role: .doctor, pose: .tendCot)
      case .discharge: dress = .init(role: .patient, pose: .stand)
      case .walk: dress = .init(role: .patient, pose: .stumble)
      }
      let speed = CGFloat(hypot(delta.x, delta.y)) / WorldClock.dt
      let facing = AgentHeading.from(dx: figure.heading.dx, dy: figure.heading.dy)
      people.append(.init(id: "care-\(body.id)", archetype: .worker, state: dress.pose.gait ? .walk : .wait,
        heading: facing, x: CGFloat(body.p.x), y: CGFloat(body.p.y), z: CGFloat(body.p.z),
        appearanceSeed: Int(body.id), reasonText: dress.role.rawValue, carriesLantern: false, emote: nil,
        plotID: nil, animationPhase: beat * 1.8, speed: speed, partnerID: nil, seatedCamper: false, pendingJobID: nil,
        angle: heading, travelled: body.travel(at: 1), gaitPhase: body.gaitPhase(at: 1), care: dress))
    }
  }
  var visible: [Figure] {
    var figures = [Figure]()
    for h in hospitals {
      for i in h.cots.keys.sorted() { if let p = h.cots[i] { figures.append(.init(body: p.body, pose: .cot, heading: h.site.along.cityNormal)) } }
      for b in h.walkQueue { figures.append(.init(body: b, pose: .wrapped)) }
      for w in h.waiting {
        let pose: Pose = w.destination == .clinicDischarge && w.pause > 0 ? .discharge : .walk
        figures.append(.init(body: w.body, pose: pose, heading: w.path.heading))
      }
      let outside = h.staff.count * h.cots.count / max(1, h.patients)
      let cells = outside > 0 ? h.cots.keys.sorted() : []
      for (i, doctor) in h.staff.prefix(outside).enumerated() {
        var b = doctor
        let cot = h.site.cell(cells[i % cells.count])
        Self.place(&b, cot.cityShift(h.site.along, CityScale.world(CityScale.Medical.bedWidth / 2 + 6)))
        figures.append(.init(body: b, pose: .doctor, heading: .init(dx: -h.site.along.dx, dy: -h.site.along.dy)))
      }
      for a in h.ambulances {
        let carrying = a.phase == .carry || a.phase == .unload || a.phase == .board
        let tending = a.phase == .tend
        if carrying || tending || a.phase == .alight {
          for b in a.crew { figures.append(.init(body: b, pose: carrying ? .carry : tending ? .tend : .medic, heading: a.heading)) }
          if let b = a.patient { figures.append(.init(body: b, pose: .stretcher, heading: a.heading)) }
        }
      }
    }
    return figures
  }
}

enum CitizenLocation: Equatable, Sendable {
  case queued(String), travelling(String), walking(String), working(RoomID), repairing(String), sheltered(String), departing }
extension Crew {
  struct Manifest: Equatable, Sendable { let jobID: String, allocations: [Allocation], members: [String], own: Bool }
}
final class CrewLedger { private typealias Places = [String: CitizenLocation]
  let labor = LaborLedger()
  private(set) var leisureIDs: [String] = []
  // A commuter retains their assignment from admission until the corresponding portal exit.
  var drivers = Set<String>()
  private var terminalSeverity: [String: Double] = [:]
  private var reassigned = Set<String>()
  private(set) var errandIDs = Set<String>()
  private var market = ErrandMarket.Book<String>(), marketReview = -Double.infinity
  private var served = [String: ErrandMarket.Venue]()
  private(set) var repairStaff: [String: Int] = [:]
  private(set) var relays: [String: ErrandMarket.Relay] = [:]
  private var relayBeat = 0.0
  func noteTerminal(_ id: String, _ state: String) { terminalSeverity[id] = LaborLedger.severity(state) }
  private typealias Party = (plot: String, members: [String], guides: Int)
  private typealias Break = (plot: String, member: String, phase: Double, interval: Double)
  private struct Landing { let dropoff: CityVehicleSystem.Dropoff
    var arrived = Set<String>(), blocked = Set<String>(), complete = false }
  private struct Roster { var parties: [String: [Party]] = [:], followers: [String: ArraySlice<String>] = [:]
    var members: [String: [String]] = [:], memberPlots: [String: String] = [:], indoor: [String: [String]] = [:], breaks: [Break] = [], operators = Set<String>(), own = Set<String>(), posts: Places = [:]
    var deckDuties: [(plot: String, members: [String])] = []
    var stalls = Set<String>() }
  private(set) var districts: [String: Census.District] = [:]
  private var running = 0, pendingCount = 0, failures: [Date] = []
  func census(at date: Date, night: Double) -> Census {

    failures.removeAll { date.timeIntervalSince($0) >= 86400 }
    return Census(districts.values, pending: pendingCount, running: running, failed: failures.count, day: 1 - 0.65 * night, hour: WorldSky.hour(at: date)) }
  var failuresInDay: Int { failures.count }
  func noteFailure(_ date: Date) { failures.append(date) }
  private var roster = Roster(), outbound: [String: Crew.Manifest] = [:], landings: [String: Landing] = [:]
  private var transit: Places = [:], duty: Places = [:], inVehicles: Places = [:], onFoot: Places = [:], onBreak: [String: String] = [:]
  private static let breakReviewInterval = 2.0
  private var nextBreakReview = -Double.infinity, startDate: Date?
  private weak var previousAgents: CityAgentSystem?
  private var previousClosures = 0
  private(set) var crews: [String: Crew.Manifest] = [:], occupiedRooms = Set<RoomID>(), arrivals = 0, departures = 0, anonymous: [String: [String]] = [:]
  private var memoryTransit: Places = [:], accounted = Set<String>(), presentScratch = Set<String>()
  private var scratchWalkers = Set<String>(), scratchTransport: Places = [:], scratchRoutes: Places = [:]
  private var scratchShifts: Places = [:], scratchMemory: Places = [:]
  private var indexObservation: UUID?, plotIndices: [String: Int] = [:]
  var locations: [String: CitizenLocation] { roster.posts.merging(transit) { $1 }.merging(memoryTransit) { $1 }.merging(duty) { $1 } }
  private func accountLocations() {
    presentScratch.removeAll(keepingCapacity: true)
    presentScratch.formUnion(roster.posts.keys)
    presentScratch.formUnion(transit.keys)
    presentScratch.formUnion(memoryTransit.keys)
    presentScratch.formUnion(duty.keys)
    // Count assignment membership, not transitions between its work, trip,
    // and errand phases. Physical admissions and deaths belong to LaborLedger.
    let retained = accounted.count(where: { presentScratch.contains($0) })
    arrivals += presentScratch.count - retained
    departures += accounted.count - retained
    swap(&accounted, &presentScratch)
  }
  private var budgets: [String: ([BuildingSpec], CityDistrict, Int)] = [:], orders: [String: ([(BuildingID, Int)], [RoomID])] = [:]
  private struct Shift { let plot: String, incoming: Bool, own: Set<String>
    var members: [String], landed: Date? = nil, completed = Set<String>(), blocked = Set<String>() }
  private var shiftsByCar: [String: Shift] = [:], measurements: [String: (fill: Double, jobs: [String])] = [:], commuteSerial = 0
  private(set) var commuteOrders: [String: CityVehicleSystem.CommuteOrder] = [:]
  private(set) var workerPace: [String: Double] = [:], activeCrewByPlot: [String: Int] = [:]
  static func apportion(_ units: Int, weights: [String: Int]) -> [String: Int] { let total = weights.values.reduce(0) { $0 + max(0, $1) }
    guard units > 0, total > 0 else { return [:] }
    var quotas: [String: Int] = [:], residuals: [(Int, String)] = [], left = units
    for (id, w) in weights where w > 0 { let (q, r) = (units * w).quotientAndRemainder(dividingBy: total)
      (quotas[id], left) = (q, left - q)
      residuals.append((-r, id)) }
    if left > 0 { for (_, id) in residuals.sorted(by: <).prefix(left) { quotas[id, default: 0] += 1 } }
    return quotas }
  private func capacity(_ p: CityPlot, _ plans: [BuildingPlan]) -> Int { let d = CityAtlasLayout.kind(for: p.node)
    if let (b, district, count) = budgets[p.id], d == district, b == p.buildings { return count }
    let n = BuildingPlan.completedRoomCount(for: p, visible: plans)
    budgets[p.id] = (p.buildings, d, n)
    return n }
  private static func share(_ p: CityPlot, _ reading: Double?) -> Double { if p.mode == .vacant || p.mode == .unknown { return 0 }
    if let reading { return reading }
    if p.isCivic { return p.facts.allocatedCompute ?? 0 }
    return p.facts.jobs.contains(where: \.holdsAllocation) ? 0.6 : 0 }
  private func refreshPresence() {
    occupiedRooms.removeAll(keepingCapacity: true); activeCrewByPlot.removeAll(keepingCapacity: true)
    for (plot, members) in roster.members { var active = 0
      for id in members where transit[id] == nil && memoryTransit[id] == nil { if duty[id] != nil { active += 1 }
        else if case let .working(room)? = roster.posts[id] { occupiedRooms.insert(room); active += 1 } }
      if active > 0 { activeCrewByPlot[plot] = active } } }
  private func schedule(_ members: [String], at p: CityPlot, incoming: Bool, own: Set<String>, date: Date) {
    for offset in stride(from: 0, to: members.count, by: 4) {
      let reusable = incoming ? nil : commuteOrders.keys.sorted().first {
        commuteOrders[$0]?.plot == p.id && commuteOrders[$0]?.leg == .arrival && shiftsByCar[$0] == nil }
      commuteSerial += 1
      let id = reusable ?? "memory:\(p.id):\(commuteSerial)", group = Array(members[offset..<min(offset + 4, members.count)])
      let paint = carColorRGB(for: p.facts.jobs.first?.user ?? p.node.name)
      commuteOrders[id] = .init(plot: p.id, node: p.node.name, color: paint, leg: incoming ? .arrival : .pickup, since: date)
      shiftsByCar[id] = .init(plot: p.id, incoming: incoming, own: Set(group.filter(own.contains)), members: group) } }
  private func resizeTrips(_ r: Roster, plots: [CityPlot], changed: Set<String>, date: Date?) {
    let live = Set(plots.lazy.filter { $0.facts.occupied || $0.isCivic && $0.mode == .vacant }.map(\.id))
    for (id, order) in commuteOrders where !live.contains(order.plot) { (commuteOrders[id], shiftsByCar[id]) = (nil, nil) }
    for (id, var trip) in shiftsByCar {
      trip.members.removeAll { [incoming = trip.incoming, plot = trip.plot] member in
        let assigned = r.posts[member]
        if incoming, case let .working(room)? = assigned { return room.building.plotID != plot }
        return incoming || assigned != nil }
      trip.completed.formIntersection(trip.members)
      trip.blocked.formIntersection(trip.members)
      if trip.members.isEmpty { shiftsByCar[id] = nil
        if trip.incoming && trip.landed == nil { commuteOrders[id] = nil }
        else if !trip.incoming { commuteOrders[id]?.leg = .arrival } } else { shiftsByCar[id] = trip } }
    guard let date else { return }
    for p in plots where changed.contains(p.id) {
      let before = roster.indoor[p.id] ?? [], after = r.indoor[p.id] ?? [], priorIDs = Set(before), newIDs = Set(after)
      schedule(after.filter { !priorIDs.contains($0) }, at: p, incoming: true, own: r.own, date: date)
      schedule(before.filter { !newIDs.contains($0) && transit[$0] == nil && memoryTransit[$0] == nil },
               at: p, incoming: false, own: roster.own, date: date) } }
  private func orderedRooms(_ plans: [BuildingPlan], _ plot: String) -> [RoomID] { if let (size, rooms) = orders[plot], size.count == plans.count,
       zip(size, plans).allSatisfy({ $0 == ($1.id, $1.roomCapacity) }) { return rooms }
    let seed = UInt64(truncatingIfNeeded: cityStableByteHash(plot)), keyed = plans.lazy.filter(\.operational).flatMap { $0.rooms }.map { room -> (UInt64, RoomID) in
      let k = seed &+ (UInt64(room.id.building.slot) << 32) &+ UInt64(room.id.index)
      return (SplitMix64.mix(k), room.id) }
    let rooms = keyed.sorted(by: <).map(\.1)
    orders[plot] = (plans.map { ($0.id, $0.roomCapacity) }, rooms)
    return rooms }
  func reconcile(scape: CityScape, plans: [String: [BuildingPlan]], pending: [PendingJob],
           identity: ClusterIdentity = ClusterIdentity(), telemetry: CityTelemetryDirectives = .empty,
           commuteAt date: Date? = nil, blockedPlots: Set<String> = []) { let bindings = scape.allocations.byJobID
    var r = Roster(), quotas: [String: [String: Int]] = [:], limits: [String: Int] = [:], next: [String: Crew.Manifest] = [:]
    let totalRAM = scape.hostRAM_MB
    // A missing host RAM reading isn't a zero-capacity machine. Reserve its completed
    // shifts, not just the rooms already visible during construction.
    var unmetered = 0
    for p in scape.plots where (p.facts.memory?.total ?? 0) <= 0 {
      let installed = capacity(p, plans[p.id] ?? [])
      unmetered += p.isCivic ? installed : max(p.capacity.residents, p.capacity.roomLimit(installed) + 1)
    }
    // A queue-only snapshot has no surveyed host memory yet. The residents
    // physically waiting at the portal still belong to the opening census.
    labor.configure(ram: totalRAM, unmetered: totalRAM == 0 ? max(unmetered, pending.count) : unmetered)
    let reserved = Set(crews.values.lazy.flatMap(\.members)).union(anonymous.values.lazy.flatMap { $0 })
    var claimed = drivers
    var available = labor.ids.lazy.filter { !reserved.contains($0) }.makeIterator()
    var pool = labor.ids.makeIterator()
    func allocate(_ count: Int, keeping prior: [String]) -> [String] {
      var result: [String] = []
      result.reserveCapacity(count)
      for id in prior where result.count < count && labor.people[id] != nil {
        if claimed.insert(id).inserted { result.append(id) }
      }
      while result.count < count, let id = available.next() ?? pool.next() {
        if claimed.insert(id).inserted { result.append(id) }
      }
      return result
    }
    var deckDemand = [String: Int]()
    var measurements: [String: (fill: Double, jobs: [String])] = [:], changed = Set<String>(), jobsRunning = Set<String>()
    districts.removeAll(keepingCapacity: true); pendingCount = pending.count
    let previousAnonymous = anonymous
    anonymous.removeAll(keepingCapacity: true); workerPace.removeAll(keepingCapacity: true)
    for p in scape.plots where !blockedPlots.contains(p.id) { let id = p.id, built = plans[id] ?? [], jobs = p.facts.jobs
      let activity = telemetry[id]?.activity ?? SiteActivity(p, slot: nil)
      let load = activity.memory, ids = jobs.map(\.id).sorted()
      let previous = self.measurements[id].flatMap { $0.jobs == ids ? $0.fill : nil }
      let online = p.facts.occupied || p.isCivic && p.mode == .vacant
      if online, let fill = load ?? previous { measurements[id] = (fill, ids) }
      if online, let load, let previous, previous != load { changed.insert(id) }
      if activity.measuredCompute != nil || p.facts.allocatedCompute != nil {
        workerPace[id] = telemetry[id]?.isStalled == true ? 0.55 : 0.65 + 0.75 * activity.demand }
      let ratio = Self.share(p, load ?? previous), busy = activity.demand
      districts[id] = .init(residents: p.capacity.residents, memory: ratio, busy: busy)
      for job in jobs where job.state == "RUNNING" { jobsRunning.insert(job.id) }
      func staffed(_ installed: Int) -> Int {
        let seats: Double
        if (p.facts.memory?.total ?? 0) > 0 {
          seats = SiteCapacity.population(p.capacity.ramMB)
        } else { seats = Double(p.capacity.roomLimit(installed)) }
        return Int((seats * ratio).rounded())
      }
      var unknown = 0
      if p.isCivic { let used = max(0, p.facts.cpu?.allocated ?? 0)
        let filled = staffed(built.reduce(0) { $0 + $1.rooms.count })
        let shift = online && used > 0 ? SiteState.Progression.crew.count(p.capacity, used, jobs: jobs.count { $0.holdsAllocation }) : 0
        // Hosts without RAM counters have only their measured share of
        // completed rooms to staff. Never take a second job's allocation.
        let onDeck = p.capacity.ramMB > 0 ? shift : min(shift, filled)
        let units = max(onDeck, filled)
        if onDeck > 0 { deckDemand[id] = onDeck }
        // W41 §5.2: island halls are worksites too, so their staff take breaks at the lookout benches.
        if units > 0 { limits[id] = units }
        var weights: [String: Int] = [:]
        for j in jobs where bindings[j.id]?.count == 1 && (j.cpus ?? 0) > 0 { weights[j.id] = j.cpus }
        let missing = used - weights.values.reduce(0,+)
        if missing < 0 || used == 0 { unknown = units } else {
          if missing > 0 { weights[""] = missing }
          for (j,n) in Self.apportion(units, weights: weights) where n > 0 {
            if j.isEmpty { unknown = n } else { quotas[j, default: [:]][id] = n } } } } else { guard ratio > 0 else { continue }
        let installed = capacity(p, built), visible = built.reduce(0) { $0 + $1.roomCapacity }
        let units = staffed(installed)
        let limit = min(visible, max(1, Int((Double(units * visible) / Double(max(1, installed))).rounded())))
        guard units > 0 else { continue }
        limits[id] = limit
        let n = units + (telemetry[id]?.isStalled == true && units == limit ? 1 : 0)
        if jobs.count == 1 { quotas[jobs[0].id, default: [:]][id] = n } else { unknown = n } }
      if unknown > 0 { anonymous[id] = allocate(unknown, keeping: previousAnonymous[id] ?? []) } }
    r.members = anonymous
    for j in scape.allocations.jobs { let id = j.id, own = identity.isOwn(j.user)
      outbound[id] = nil
      guard let bindings = bindings[id] else { continue }
      var left = quotas[id] ?? [:]
      let count = left.values.reduce(0,+), old = roster.parties[id] ?? []
      let members = allocate(count, keeping: crews[id]?.members ?? [])
      if members.count < count { left = Self.apportion(members.count, weights: left) }
      let sites = left.keys.sorted().filter { left[$0, default: 0] > 0 }
      for member in members { labor.bind(member, user: j.user) }
      next[id] = Crew.Manifest(jobID: id, allocations: bindings, members: members, own: own)
      if own { r.own.formUnion(members) }
      if old.count == sites.count && old.allSatisfy({ left[$0.plot] == $0.members.count && $0.members.allSatisfy { labor.people[$0] != nil } }) {
        r.parties[id] = old
      } else {
        var free = old.isEmpty ? Set<String>() : Set(members), kept: [String: [String]] = [:]
        for (p, group, _) in old { for m in group where (left[p] ?? 0) > 0 && free.remove(m) != nil {
          kept[p, default: []].append(m)
          left[p, default: 0] -= 1 } }
        var pool = members.lazy.filter { old.isEmpty || free.contains($0) }.makeIterator()
        for p in sites { var group = kept[p] ?? []
          for _ in 0..<(left[p] ?? 0) { if let m = pool.next() { group.append(m) } }
          r.parties[id, default: []].append((p, group, group.count)) } }
      for (p, group, guides) in r.parties[id] ?? [] { r.members[p, default: []].append(contentsOf: group)
        if group.count > guides { r.followers[group[0]] = group.dropFirst(guides) } } }
    // Breaks can share an exact departure beat. Seed the path queue by
    // plot and roster order once, never by Dictionary iteration order.
    for p in r.members.keys.sorted() {
      let members = r.members[p]!, rooms = orderedRooms(plans[p] ?? [], p), limit = min(rooms.count, limits[p] ?? rooms.count)
      // Preserve the first roster match when an existing party is listed at multiple plots.
      for member in members where r.memberPlots[member] == nil { r.memberPlots[member] = p }
      var open = Set(rooms), retained = 0
      for id in members where retained < limit { guard case let .working(room)? = roster.posts[id], open.remove(room) != nil else { continue }
        (r.posts[id], retained) = (.working(room), retained + 1) }
      var vacant = rooms.lazy.filter(open.contains).prefix(limit - retained).makeIterator()
      let workers = members.filter { id in if r.posts[id] == nil { r.posts[id] = vacant.next().map(CitizenLocation.working) ?? .sheltered(p) }
        if case .working? = r.posts[id] { return true }
        return false }
      r.indoor[p] = workers
      if let n = deckDemand[p] { r.deckDuties.append((p, Array(members.suffix(n)))) }
      guard limits[p] != nil else { continue }
      if telemetry[p]?.isStalled == true, let id = workers.first { r.operators.insert(id); r.stalls.insert(p) } else {
        let k = min(workers.count, districts[p]?.curb ?? 0), phase = Double(cityStableByteHash(p) & 255)
        // Give each staffed curb slot one turn per review cycle. A small
        // shift shouldn't leave empty dispatch windows after a missed turn.
        let period = Double(k) * Self.breakReviewInterval
        for (j, id) in workers.suffix(k).enumerated() {
          let start = Motion.cycle(phase + Double(j) * Self.breakReviewInterval, period: period)
          r.breaks.append((p, id, start, period))
        } } }
    running = jobsRunning.count
    for (job, crews) in roster.parties {
      for party in crews {
        for id in party.members where !claimed.contains(id) {
          labor.release(id, from: party.plot, severity: terminalSeverity[job] ?? (blockedPlots.contains(party.plot) ? 0.8 : 0))
        }
      }
    }
    terminalSeverity.removeAll(keepingCapacity: true)
    for job in pending where next[job.id] == nil {
      let members = allocate(1, keeping: crews[job.id]?.members ?? [])
      guard let id = members.first else { continue }
      labor.bind(id, user: job.user)
      next[job.id] = Crew.Manifest(jobID: job.id, allocations: [], members: members, own: identity.isOwn(job.user))
      r.posts[id] = .queued(job.id)
    }
    // A group that arrived by car keeps its people until its car leaves. A
    // reassignment consumes the same people, not duplicate outbound seats.
    // A resident can be listed twice while changing jobs. First claim goes by job, not by hash order.
    for job in crews.keys.sorted() where next[job] == nil && (landings[job] != nil || outbound[job] != nil) { let old = crews[job]!
      let passengers = old.members.filter { labor.people[$0] != nil && claimed.insert($0).inserted }
      guard !passengers.isEmpty else { outbound[job] = nil; continue }
      for member in passengers { r.posts[member] = .departing }
      let crew = Crew.Manifest(jobID: job, allocations: old.allocations, members: passengers, own: old.own)
      outbound[job] = crew; next[job] = crew
    }
    leisureIDs = labor.ids.filter { !claimed.contains($0) }
    reassigned = claimed
    resizeTrips(r, plots: scape.plots, changed: changed, date: date)
    (self.measurements, roster, crews, landings) = (measurements, r, next, landings.filter { bindings[$0.key] != nil })
    (duty, inVehicles, onFoot) = ([:], [:], [:])
    transit = transit.filter { r.posts[$0.key] != nil }
    for id in shiftsByCar.keys.sorted() where shiftsByCar[id]!.incoming { let shift = shiftsByCar[id]!; for member in shift.members where !shift.completed.contains(member) && memoryTransit[member] == nil {
      memoryTransit[member] = .travelling(id) } }
    accountLocations()
    refreshPresence() }
  private func moveShifts(_ assets: [String: CityVehicleAsset], _ agents: CityAgentSystem, _ date: Date, _ still: Bool,
                          _ routes: inout Places, _ walkers: inout Set<String>) {
    for id in shiftsByCar.keys.sorted() {
      guard var shift = shiftsByCar[id] else { continue }
      if commuteOrders[id]?.leg == .departure {
        if assets[id] == nil { (commuteOrders[id], shiftsByCar[id]) = (nil, nil) }
        else { for member in shift.members { routes[member] = .departing } }
        continue }
      guard let asset = assets[id], asset.phase == .parked, let spot = asset.spot else {
        for member in shift.members where !shift.completed.contains(member) {
          routes[member] = shift.incoming ? .travelling(id) : .departing }
        continue }
      let landed = shift.landed ?? date
      shift.landed = landed
      for (index, member) in shift.members.enumerated() where !shift.completed.contains(member) {
        let start = landed + Double(index) * 0.55, plot = shift.plot
        if !still, date < start { routes[member] = .queued(id); continue }
        let own = shift.own.contains(member), access = spot.walkAccess
        let result: CityAgentSystem.Handoff = if still { .arrived } else if shift.blocked.contains(member) { .noRoute }
          else if shift.incoming { agents.guideParty(id: member, job: id, plot: plot, own: own, from: access, since: start) }
          else { agents.guideExit(id: member, plot: plot, own: own, to: access, since: start) }
        switch result {
        case .arrived: shift.completed.insert(member)
        case .walking: routes[member] = .walking(plot); walkers.insert(member)
        case .noRoute: routes[member] = .sheltered(plot); shift.blocked.insert(member) } }
      if shift.completed.count >= shift.members.count {
        if shift.incoming { shiftsByCar[id] = nil; continue }
        commuteOrders[id]?.leg = .departure
        commuteOrders[id]?.since = date
        for member in shift.members { routes[member] = .departing } }
      shiftsByCar[id] = shift } }
  func advance(vehicles: CityVehicleFrame, activities: [CityActivityCitizen], policy: CityWorldPolicy,
         evacuating: Bool = false, agents: CityAgentSystem, at date: Date, beat: Double? = nil, reduceMotion: Bool = false,
         scape: CityScape? = nil, sites: [String: SiteState.Observation] = [:], campers: Set<String> = [],
         campSites: [CGPoint] = [], relayOrders: [String: ErrandMarket.RelayOrder] = [:],
         moduleIntegrity: [String: Double] = [:]) -> [CityActivityCitizen] {
    var visible: [CityActivityCitizen] = [], walkers = Set<String>(), transport: Places = [:], routes: Places = [:], shifts: Places = [:], currentMemory: Places = [:]
    visible.reserveCapacity(duty.count)
    swap(&walkers, &scratchWalkers); walkers.removeAll(keepingCapacity: true)
    swap(&transport, &scratchTransport); transport.removeAll(keepingCapacity: true)
    swap(&routes, &scratchRoutes); routes.removeAll(keepingCapacity: true)
    swap(&shifts, &scratchShifts); shifts.removeAll(keepingCapacity: true)
    swap(&currentMemory, &scratchMemory); currentMemory.removeAll(keepingCapacity: true)
    if agents !== previousAgents || agents.closureRevision != previousClosures {
      for job in landings.keys { landings[job]?.blocked.removeAll() }
      for car in shiftsByCar.keys { shiftsByCar[car]?.blocked.removeAll() }
      if agents !== previousAgents { onBreak.removeAll(); nextBreakReview = -.infinity }
      (previousAgents, previousClosures) = (agents, agents.closureRevision) }
    // One job can own several cars. Read them in a fixed order.
    for a in vehicles.assets.values.filter({ $0.jobID != nil }).sorted(by: { $0.id < $1.id }) { guard let j = a.jobID, commuteOrders[a.id] == nil else { continue }
      if a.phase == .driving || a.phase == .departing { (landings[j], transport[j]) = (nil, a.phase == .driving ? .travelling(a.id) : .departing) }
      else if a.phase == .queued && a.plotID != nil { transport[j] = .queued(a.id) } }
    var retired = false
    for (j, crew) in outbound where transport[j] == nil {
      for id in crew.members where roster.posts.removeValue(forKey: id) != nil { retired = true }
      (outbound[j], crews[j]) = (nil, nil) }
    for s in vehicles.recentDropoffs where s.date <= date && roster.parties[s.jobID] != nil && transport[s.jobID] == nil
      && landings[s.jobID]?.dropoff.date != s.date { landings[s.jobID] = Landing(dropoff: s) }
    for j in landings.keys.sorted() {
      guard let landing = landings[j], !landing.complete else { continue }
      var complete = true, start = landing.dropoff.date
      for (plot, group, guides) in roster.parties[j] ?? [] { for id in group.prefix(guides) {
          defer { start += 1.4 }
          guard !landing.arrived.contains(id), memoryTransit[id] == nil else { continue }
          if date < start { (routes[id], complete) = (.queued(id), false); continue }
          let result = landing.blocked.contains(id) ? CityAgentSystem.Handoff.noRoute : agents.guideParty(id: id, job: j,
            plot: plot, own: roster.own.contains(id), from: landing.dropoff.walkAccess, since: start)
          switch result {
          case .arrived: landings[j]?.arrived.insert(id)
          case .walking: (routes[id], complete) = (.walking(id), false); walkers.insert(id)
          case .noRoute: (routes[id], complete) = (.sheltered(plot), false)
            if !landing.blocked.contains(id) { landings[j]?.blocked.insert(id) } } } }
      if complete { landings[j]?.complete = true } }
    let moving = transport != inVehicles || routes != onFoot
    if moving {
      swap(&inVehicles, &transport); swap(&onFoot, &routes)
      transit.removeAll(keepingCapacity: true)
      for j in inVehicles.keys.sorted() { let state = inVehicles[j]; for id in crews[j]?.members ?? [] where memoryTransit[id] == nil { transit[id] = state } }
      for id in onFoot.keys.sorted() where transit[id] == nil { let state = onFoot[id]; transit[id] = state
        for m in roster.followers[id] ?? [] where transit[m] == nil && memoryTransit[m] == nil { transit[m] = state } } }
    if !shiftsByCar.isEmpty { moveShifts(vehicles.assets, agents, date, reduceMotion, &currentMemory, &walkers) }
    let memoryMoved = currentMemory != memoryTransit
    if memoryMoved { swap(&memoryTransit, &currentMemory) }
    func free(_ id: String) -> Bool { !drivers.contains(id) && labor.people[id]?.body.riding == false && transit[id] == nil && memoryTransit[id] == nil && shifts[id] == nil }
    func show(_ id: String, _ role: AgentArchetype, _ pose: CityActivityActor, _ location: CitizenLocation) {
      visible.append(.init(id: id, role: role, pose: pose, managedByLedger: true))
      shifts[id] = location }
    func walk(_ id: String, _ plot: String) -> Bool {
      guard agents.guideBreak(id: id, plot: plot, own: roster.own.contains(id), at: date) == .walking else { return false }
      shifts[id] = .walking(plot)
      walkers.insert(id)
      return true }
    let open = !evacuating, stroll = open && !reduceMotion
    // Claim required repair sites before optional shop, handover or snack errands consume the shift.
    if open {
      for c in activities where c.pose.kind == .telemetry && c.pose.opacity > 0 {
        guard let plot = c.pose.plotID, let members = roster.members[plot] else { continue }
        func eligible(_ id: String) -> Bool { free(id) && !roster.operators.contains(id) }
        guard let id = members.last(where: { eligible($0) && agents.serving($0, at: plot, role: c.role) })
            ?? members.last(where: { eligible($0) && agents.unplaced($0) }) ?? members.last(where: eligible) else { continue }
        show(id, c.role, c.pose, c.pose.state == .walk ? .walking(c.id) : .repairing(c.id))
      }
    }
    errandIDs.removeAll(keepingCapacity: true)
    repairStaff.removeAll(keepingCapacity: true)
    labor.cold = policy.night * (policy.wet ? 1 : 0.6)
    if open, let scape {
      let time = beat ?? 0
      if indexObservation != scape.observationID {
        indexObservation = scape.observationID
        plotIndices.removeAll(keepingCapacity: true)
        for i in scape.plots.indices { plotIndices[scape.plots[i].id] = i }
      }
      let plots = plotIndices
      func idle(_ id: String) -> Bool { free(id) && !campers.contains(id) && !errandIDs.contains(id) }
      var spare = labor.ids.lazy.filter { !self.reassigned.contains($0) && !campers.contains($0) }.makeIterator()
      func offset(_ p: CGPoint, _ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: p.x + x, y: p.y + y) }
      func nextResident() -> String? {
        while let id = spare.next() { if idle(id) { return id } }
        return nil
      }
      func visit(_ id: String, _ plot: CityPlot?, _ point: CGPoint, _ state: AgentState, _ reason: String,
                 carry: UInt8, role: AgentArchetype = .worker, job: String? = nil, emote: String? = nil) {
        guard idle(id) else { return }
        errandIDs.insert(id); labor.prop(id, carry: carry)
        let level = scape.groundZ(x: point.x, y: point.y)
        let pose = CityActivityActor(kind: .telemetry, foot: .init(x: point.x, y: point.y, z: level),
          state: state, plotID: plot?.id, jobID: job, emote: emote, reason: reason)
        show(id, role, pose, .walking(plot?.id ?? reason))
      }
      func shopDoor(_ p: CityPlot) -> CGPoint {
        guard p.isCivic, let face = CityVoxelCivic.storefront(p.civicArchetype) else {
          // A stationary customer must not occupy the crew's doorway.
          return agents.frontages[p.id]?.worker.cityFoot ?? agents.apron(for: p)
        }
        // Island nav landings can be on the mainland. Work on the terrace,
        // not by the mainland ferry stop. The support pass applies deck tilt.
        return CGPoint(x: p.x + face.x, y: p.y + face.y + CityScale.Block.apron)
      }
      // A customer represents an assigned job, not one of the workers staffed
      // from RAM. The same figure opens the door on a witnessed start.
      for block in scape.blocks {
        guard let primary = block.plotIDs.first, let index = plots[primary], let site = sites[primary],
              !site.customers.isEmpty else { continue }
        let plot = scape.plots[index], door = shopDoor(plot)
        let pitch = 2 * CGFloat(Locomotion.Kind.civilian.trait.radius)
        let columns = max(1, min(Int(plot.w / pitch), Int(ceil(sqrt(Double(site.customers.count))))))
        for (i, customer) in site.customers.enumerated() {
          let opening = site.openingJob == customer.jobID, arriving = site.arrivals.contains(customer.jobID)
          let point = offset(door, CGFloat(i % columns - columns / 2) * pitch, CGFloat(i / columns) * pitch)
          let foot = CityWorldAnchor(x: point.x, y: point.y, z: scape.groundZ(x: point.x, y: point.y))
          let reason = opening ? "Opening the workshop" : arriving ? "Arriving at the workshop" : "Customer at the workshop"
          visible.append(.init(id: customer.id, role: .visitor, pose: .init(kind: .telemetry, foot: foot,
            state: opening ? .workRepair : arriving ? .walk : .idle, plotID: primary, jobID: customer.jobID, reason: reason), managedByLedger: true))
        }
      }
      let dt = max(0, time - relayBeat)
      relayBeat = time
      let review = time >= marketReview || time < marketReview - 2
      if review {
        marketReview = time + 2
        for (id, plot) in roster.memberPlots {
          guard let person = labor.people[id] else { continue }
          let age = sites[plot]?.axes[.burn].age ?? 0
          person.strain = sites[plot]?.depth(.burn) ?? 0
          // Import the first shift's exposure, not a cold-start population with zero needs.
          if !person.exposureKnown {
            person.exposureKnown = true
            if age > 0 { person.body.fatigue = Float((1 + 0.6 * person.strain) * Curve.lag(age, 7_200)) }
          }
        }
      }
      var live = Set<ErrandMarket.Venue>()
      func clearVenue(_ venue: ErrandMarket.Venue, want: Double, pool: [String]) {
        let (hired, released) = market.clear(venue, want: want, pool: pool) { labor.fit($0, for: venue) }
        for id in released { served[id] = nil; labor.prop(id, carry: 0) }
        for id in hired { served[id] = nil }
      }
      func staff(_ venue: ErrandMarket.Venue, want: Double, pool: @autoclosure () -> [String]) -> [String] {
        live.insert(venue)
        if review { clearVenue(venue, want: want, pool: pool()) }
        return market.members(venue).filter { free($0) && !errandIDs.contains($0) }
      }
      func guide(_ id: String, venue: ErrandMarket.Venue, plot: CityPlot? = nil, point: CGPoint,
                 state: AgentState, reason: String, carry: UInt8) -> CityAgentSystem.Handoff {
        let result = agents.guideMarket(id, venue: venue, plot: plot?.id, point: point, state: state, reason: reason, at: date)
        guard result != .noRoute else { return result }
        errandIDs.insert(id); labor.prop(id, carry: carry); walkers.insert(id)
        shifts[id] = .walking(plot?.id ?? reason)
        return result
      }
      func serveAt(_ venue: ErrandMarket.Venue, want: Double, pool: @autoclosure () -> [String],
                   plot: CityPlot? = nil, point: @autoclosure () -> CGPoint, state: AgentState, reason: String,
                   carry: UInt8, relieveNeed: Bool = false) {
        for id in staff(venue, want: want, pool: pool()) {
          let result = guide(id, venue: venue, plot: plot, point: point(), state: state, reason: reason, carry: carry)
          if relieveNeed, result == .arrived, served[id] != venue {
            served[id] = venue
            labor.serve(id, at: venue)
          }
        }
      }

      // A relay order survives the predecessor's disappearance from the feed.
      // Reserve a real member from the successor's waiting party before other jobs claim it.
      let running = Set(scape.runningJobs.map(\.id))
      for key in Set(relays.keys).union(relayOrders.keys).sorted() {
        guard let i = plots[key] else { relays[key] = nil; continue }
        let plot = scape.plots[i], venue = ErrandMarket.Venue.relay(key), start = agents.apron(for: plot)
        if relays[key] == nil, let order = relayOrders[key] {
          let pool = (crews[order.successor]?.members ?? crews[order.predecessor]?.members ?? [])
          if let holder = staff(venue, want: 1, pool: pool.filter(idle)).first {
            let end = order.destinationPlot.flatMap { plots[$0].map { agents.apron(for: scape.plots[$0]) } } ?? start
            relays[key] = .init(predecessor: order.predecessor, successor: order.successor, holder: holder, source: start, destination: end)
          }
        }
        guard var relay = relays[key], free(relay.holder), !errandIDs.contains(relay.holder) else { continue }
        live.insert(venue)
        if relay.phase == .handedOff {
          if relayOrders[key]?.predecessor != relay.predecessor { relays[key] = nil }
          continue
        }
        let walking = relay.phase == .walking
        let result = guide(relay.holder, venue: venue, point: walking ? relay.destination : relay.source,
                           state: .wait, reason: walking ? "Carrying the relay to the next site" : "Waiting for the job handoff", carry: 14)
        relay.step(dt: result == .arrived ? dt : 0,
                   predecessorPresent: running.contains(relay.predecessor) || result != .arrived,
                   successorCurrent: running.contains(relay.successor) && result == .arrived,
                   arrived: walking && result == .arrived)
        relays[key] = relay
      }
      for plot in scape.plots {
        guard let site = sites[plot.id] else { continue }
        let depth = site.depth(.burn), members = roster.members[plot.id] ?? []
        let fault = site.deep.fault, integrity = moduleIntegrity[plot.id] ?? 1
        if fault != nil || integrity < 1 || !market.members(.repair(plot.id)).isEmpty {
          let venue = ErrandMarket.Venue.repair(plot.id)
          for id in staff(venue, want: fault == nil && integrity == 1 ? 0 : ErrandMarket.repairWant(fault: fault ?? 0, integrity: integrity),
                          pool: members.filter { idle($0) && !roster.operators.contains($0) }) {
            let result = guide(id, venue: venue, plot: plot, point: agents.apron(for: plot),
                               state: .workRepair, reason: "Repairing the site equipment", carry: 13)
            if result == .arrived {
              agents.repairOnRoof(id, at: plot, index: repairStaff[plot.id, default: 0])
              repairStaff[plot.id, default: 0] += 1
              shifts[id] = .repairing(plot.id)
            }
          }
        }
        let stand = ErrandMarket.standbyWant(burnDepth: depth)
        let standby = ErrandMarket.Venue.standby(plot.id)
        if stand > 0 || !market.members(standby).isEmpty {
          serveAt(standby, want: stand, pool: labor.ids.filter { idle($0) && labor.people[$0]?.working == false },
                  plot: plot, point: agents.apron(for: plot), state: .idle, reason: "Medical standby at the curb", carry: 13)
        }
        let fatigue = members.reduce(0.0) { $0 + Double(labor.people[$1]?.body.fatigue ?? 0) } / Double(max(1, members.count))
        let snack = ErrandMarket.Venue.snack(plot.id)
        let want = ErrandMarket.snackWant(staff: members.count, meanFatigue: fatigue) * site.axes[.burn].band(7_200, 21_600)
        if want > 0 || !market.members(snack).isEmpty {
          serveAt(snack, want: want, pool: members.filter(idle), plot: plot, point: agents.apron(for: plot),
                  state: .wait, reason: "Queuing for a coffee break", carry: 7, relieveNeed: true)
        }
      }
      let centers = campSites.isEmpty ? agents.marketCamps : campSites
      if !campers.isEmpty {
        let groups = Dictionary(grouping: campers.sorted()) { id in agents.campOf(id) }
        for (c, center) in centers.enumerated() {
          guard let members = groups[c], !members.isEmpty else { continue }
          let n = Double(members.count)
          let age = members.reduce(0.0) { $0 + (labor.people[$1]?.jobless.age ?? 0) } / n
          let appetite = members.reduce(0.0) { $0 + Double(labor.people[$1]?.body.appetite ?? 0) } / n
          let ration = ErrandMarket.Venue.ration(c), volunteer = ErrandMarket.Venue.volunteer(c)
          let supply = Curve.ss(28_800, 86_400, age)
          if supply > 0 {
            serveAt(volunteer, want: supply * ErrandMarket.volunteerWant(members: members.count), pool: labor.ids.filter(idle),
                    point: center, state: .work, reason: "Serving rations at the camp", carry: 9)
            serveAt(ration, want: supply * ErrandMarket.rationWant(members: members.count, meanAppetite: appetite),
                    pool: members.filter(free), point: center, state: .wait, reason: "Waiting for camp rations", carry: 9, relieveNeed: true)
          }
          let wander = ErrandMarket.Venue.wander(c), want = ErrandMarket.wanderWant(members: members.count, age: age)
          if want > 0 {
            for id in staff(wander, want: want, pool: members.filter(free)) where agents.wander(id, in: c, at: date) {
              labor.prop(id, carry: 15); errandIDs.insert(id); walkers.insert(id); shifts[id] = .walking("camp-\(c)")
            }
          }
        }
      }
      if review {
        for venue in market.crews.keys.filter({ !live.contains($0) }) {
          clearVenue(venue, want: 0, pool: [])
        }
      }
      for job in scape.runningJobs {
        guard let crew = crews[job.id], !crew.members.isEmpty else { continue }
        let ids = Set(crew.allocations.lazy.flatMap(\.plotIDs))
        let endpoints = ids.compactMap { plots[$0] }.sorted()
        let legs = endpoints.count > 1 ? ErrandMarket.links(endpoints.map { scape.plots[$0] }) : []
        for (i, leg) in legs.enumerated() where i < crew.members.count {
          let id = crew.members[i], reason = "\(job.user) · delivering job data to \(leg.1.node.name)"
          guard idle(id) else { continue }
          // The straight chord between two aprons can pass through entire buildings.
          // One delivery and receipt per link order, not a perpetual shuttle.
          if !reduceMotion, agents.relay(id, from: leg.0, to: leg.1, reason: reason, at: date) {
            errandIDs.insert(id); labor.prop(id, carry: 6); walkers.insert(id); shifts[id] = .walking(leg.0.id)
          } else {
            visit(id, leg.0, agents.apron(for: leg.0), .idle, reason, carry: 6, role: .courier)
          }
        }
        let setup = job.state == "STARTING" || job.state == "CONFIGURING" ? 1 - Curve.ss(0, 0.05, job.progress ?? 0) : 0
        let swap = job.state == "COMPLETING" ? 1 : job.isFreeingSoon ? Curve.ss(1_800, 300, Double(job.remainingSeconds ?? 1_800)) : 0
        for id in crew.members {
          if !idle(id) { continue }
          let patience = Double(cityStableByteHash(id) & 255) / 256
          guard let location = roster.memberPlots[id], let i = plots[location] else { continue }
          let p = scape.plots[i], door = agents.apron(for: p), site = sites[location]
          if patience < setup * 0.3 {
            visit(id, p, offset(door, patience * 3, 0.7), .work, "Unpacking setup crates", carry: 4)
          } else if patience < swap * 0.25 {
            visit(id, p, offset(door, cos(patience * 30) * 2.5, sin(patience * 30) * 2.5), .chat, "Shift handover", carry: 5)
          } else if let site, patience < site.axes[.burn].band(43_200, 259_200) * 0.16 {
            visit(id, p, offset(door, 1 + patience * 15, 2.5), .sit, "Resting after a long shift", carry: 7)
          } else if let site, patience < site.axes[.parked].band(0, 1_800) * 0.12 {
            visit(id, p, offset(door, patience * 8, 0.8), .sit, "Guarding the idle lease", carry: 7)
          }
        }
      }
      for plot in scape.plots {
        let site = sites[plot.id]
        var apron: CGPoint?
        func door() -> CGPoint { if let apron { return apron }
          let point = agents.apron(for: plot); apron = point; return point }
        let maintenance = plot.node.plannedMaintenance
        if maintenance || site?.occupancy == .reserved {
          for i in 0..<2 {
            guard let id = nextResident() else { break }
            let p = offset(door(), Double(i) * 1.2, 1.1)
            visit(id, plot, p, maintenance ? .workRepair : .idle,
              maintenance ? "Inspecting plant equipment" : "Staffing the reserved block",
              carry: maintenance ? 12 : 11)
          }
        }
        if (SiteState.thermalHistory(plot.node) ?? 0) > 0.6,
           let id = roster.members[plot.id]?.first(where: idle) {
          visit(id, plot, offset(door(), 1.2, 2), .idle, "Checking the hot air vent", carry: 5)
        }
      }
    }
    // Assign existing job holders, not additional ambient copies. Transport,
    // evacuation, an active repair or another required duty wins first.
    if open {
      for assignment in roster.deckDuties {
        for (slot, id) in assignment.members.enumerated() where free(id) {
          if agents.guideShift(id, plot: assignment.plot, slot: slot, own: roster.own.contains(id), at: date) {
            shifts[id] = .walking(assignment.plot); walkers.insert(id)
          }
        }
      }
    }
    // Break walkers share the same finite FIFO as the other shifts.
    for id in onBreak.keys.sorted() {
      if stroll, free(id), let plot = onBreak[id], case let .working(room)? = roster.posts[id],
         room.building.plotID == plot, walk(id, plot) { continue }
      onBreak[id] = nil }
    for c in activities where c.pose.opacity > 0 && (open || c.pose.scaffoldLift != nil) { let p = c.pose
      if p.kind == .worksQueue {
        if let job = p.jobID, let id = crews[job]?.members.first, case .queued? = roster.posts[id], free(id) {
          show(id, c.role, p, .queued(c.id))
        } else { visible.append(c) }
      } else if let plot = p.plotID, p.kind != .telemetry, !roster.stalls.contains(plot),
                let id = roster.members[plot]?.last(where: { free($0) && !roster.operators.contains($0) }) {
        show(id, c.role, p, .repairing(c.id)) } }
    if startDate == nil { startDate = date }
    let time = beat ?? date.timeIntervalSince(startDate ?? date)
    // Each scheduled start belongs to exactly one half-open review window.
    let interval = Self.breakReviewInterval
    if stroll && !policy.zombieHour && !policy.wet && (time >= nextBreakReview || time < nextBreakReview - interval) {
      nextBreakReview = time + interval
      for (p, id, phase, period) in roster.breaks where free(id) {
        if Motion.cycle(time + phase, period: period) < interval, walk(id, p) { onBreak[id] = p } } }
    agents.retainParties(swapping: &walkers)
    if retired || moving || memoryMoved || shifts != duty {
      swap(&duty, &shifts)
      accountLocations()
      refreshPresence() }
    (scratchWalkers, scratchTransport, scratchRoutes, scratchShifts, scratchMemory) = (walkers, transport, routes, shifts, currentMemory)
    return visible } }
extension CityPathGraph {
struct Watercraft { private typealias Craft = CityVoxelWatercraft
  struct Station { let id: String, x, y, z: Int, sternFacing: Bool
    func anchor(center: CGPoint, heading: CGFloat, water: CGFloat = CityWaterline.surfaceZ) -> CityWorldAnchor { let d = Craft.worldOffset(CGFloat(x), CGFloat(y), heading: heading)
      return .init(x: center.x + d.dx, y: center.y + d.dy, z: water + CGFloat(z) / CityScale.density(CityScale.watercraftScale)) } }
  static let port = Station(id: "ferry-passenger-port", x: -24, y: -4, z: Craft.ferryDeckTexels, sternFacing: false)
  static let starboard = Station(id: "ferry-passenger-starboard", x: -21, y: 4, z: Craft.ferryDeckTexels, sternFacing: true)
  static let rowing = Station(id: "lagoon-rower", x: 0, y: 0, z: Craft.rowerFloorTexels, sternFacing: true), passengers = [port, starboard]
  private(set) var portPassenger, starboardPassenger, rower: CityAgentFrame?
  init(agents: [CityAgentFrame] = []) { for a in agents where a.activity == .watercraft {
    switch a.id {
    case Self.port.id: portPassenger = a
    case Self.starboard.id: starboardPassenger = a
    case Self.rowing.id: rower = a
    default: break } } }
  struct RowboatPose: Equatable { let position: CGPoint, angle, frame: Int
    var water = CityWaterline.surfaceZ }
  static func rowboatPose(time: TimeInterval, policy: CityWorldPolicy, riverAvoidance: WorldSpace.Hazards.Current? = nil, canyon: CanyonTerrain? = nil) -> RowboatPose? {
    guard policy.rowboatActive else { return nil }
    // Down the channel to the bay and back again, resting at neither end.
    if let canyon, canyon.waterway.length > canyon.waterway.lagoon { let way = canyon.waterway, run = Double(way.length - way.lagoon), trip = Motion.cycle(time * 0.9 / run, period: 2), out = trip < 1, l = way.lagoon + CGFloat((out ? trip : 2 - trip) * run)
      func at(_ l: CGFloat) -> CGPoint { riverAvoidance?.position(way.point(l), bankClearance: 3) ?? way.point(l) }
      let p = at(l), a = at(l - 1.2), b = at(l + 1.2), heading = out ? atan2(b.y - a.y, b.x - a.x) : atan2(a.y - b.y, a.x - b.x)
      return .init(position: p, angle: CityVoxelStack.angleStep(heading: heading), frame: Int(Motion.cycle(time * 2.5, period: Double(Craft.rowerFrameCount))), water: canyon.waterline(at: p)) }
    let r = CityRenderer.rowboatLoopRadius, a = CityRenderer.rowboatWorldAnchor, hz = 1.0 / 48
    func orbit(_ beat: Double) -> CGPoint { .init(x: Motion.wave(beat, hz: hz, phase: .pi / 2), y: Motion.wave(beat, hz: hz)) }
    func point(_ u: CGPoint) -> CGPoint { let p = CGPoint(x: a.x + r * u.x, y: a.y + 0.8 * r * u.y)
      return riverAvoidance?.position(p, bankClearance: 3) ?? p }
    let u = orbit(time), heading: CGFloat
    if riverAvoidance == nil { heading = atan2(0.8 * u.x, -u.y) }
    else { let dt = 0.025 / (2 * .pi * hz), ahead = point(orbit(time + dt)), behind = point(orbit(time - dt))
      heading = atan2(ahead.y - behind.y, ahead.x - behind.x) }
    let stroke = Int(Motion.cycle(time * 2.5, period: Double(Craft.rowerFrameCount)))
    return .init(position: point(u), angle: CityVoxelStack.angleStep(heading: heading), frame: stroke) } }
}
extension CityVoxelActors { func addAboard(_ s: CityPathGraph.Watercraft.Station, to hull: inout CityVoxelStack, trim: CGFloat = 0) {
    let d = CityVoxelWatercraft.worldOffset(CGFloat(s.x), CGFloat(s.y), heading: trim), unit = Float(CityScale.groundTexelsPerWorldUnit)
    hull.add(build(), at: SIMD3(Float(d.dx) * unit, Float(d.dy) * unit, Float(s.z) * Float(CityVoxelWatercraft.scale)), reversed: s.sternFacing) } }
extension CityAgentSystem {
  static func watercraftCitizens(ferry: CityVehicle, rowboat: CityPathGraph.Watercraft.RowboatPose?, directives: CityWorldDirectives) -> [CityActivityCitizen] {
    let f = directives.fantasy, alert = f.doomsday || f.cthulhu?.stage == .risen, heading = CityVoxelWatercraft.ferryHeading(ferry)
    func rider(_ s: CityPathGraph.Watercraft.Station, _ center: CGPoint, _ yaw: CGFloat, _ state: AgentState, _ text: String, water: CGFloat = CityWaterline.surfaceZ) -> CityActivityCitizen {
      let p = s.anchor(center: center, heading: yaw, water: water), angle = yaw + (s.sternFacing ? .pi : 0), h = CityVoxelStack.angleStep(heading: angle)
      let panic = alert || directives.hazards.threat(at: p.cityFoot) != nil
      return .init(id: s.id, role: .visitor, pose: .init(kind: .watercraft, foot: p, state: panic ? .cower : state,
        heading: .from(dx: cos(angle), dy: sin(angle)), angle: h, emote: panic ? "emote.alarm" : nil, reason: panic ? "Taking cover aboard the boat" : text, afloat: true)) }
    var cast = CityPathGraph.Watercraft.passengers.map { rider($0, ferry.worldPosition, heading, .wait, "Riding the river ferry") }
    if let b = rowboat { cast.append(rider(CityPathGraph.Watercraft.rowing, b.position, CityVoxelStack.heading(angleStep: b.angle), .sit, "Rowing between the river and the bay", water: b.water)) }
    return cast } }
