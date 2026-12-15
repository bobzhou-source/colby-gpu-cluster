import CoreGraphics
import Foundation
struct CityAgentDrivers: Sendable, Equatable { var pedestrianUmbrellas = false, pedestrianHurryFactor = 1.0, pendingGPU = 0, pendingCPU = 0
  var ownJobPlotIDs: [String] = [], activePlotIDs: [String] = [], drainedPlotIDs: [String] = [], civicPlotIDs: [String] = [], celebrations: [String: Date] = [:]
  var arrivals: [String: Date] = [:], hotPlotIDs: [String] = [], events: [StampedWorldEvent] = []
  var eventSerial: Int = 0, reduceMotion: Bool = false, campJoggersActive = true
  var celebrationPulse = 0.0, ruinTiers: [String: RuinTier] = [:], repairDeployments: [String: CGPoint] = [:]
  var workerPace: [String: Double] = [:] }
enum AgentArchetype: String, CaseIterable, Sendable { case own, researcher, scholar, courier, worker, visitor, corgi }
enum AgentState: String, CaseIterable, Sendable { case walk, umbrellaWalk, hurry, idle, chat, work, wait, sit, cheer, repair
  case sprintPanic, cower, mutateBurst, shambleZombie, shamblePallid, carcosaTrance, studyInspect, workRepair, barkCorgi }
enum CityMutationStrain: Sendable, Equatable { case outbreak, abyssal, pallid }
enum CityAgentEffect: Sendable, Equatable { case mutation(progress: Double, strain: CityMutationStrain = .abyssal), restoration(progress: Double) }
enum CityAgentActivity: Sendable, Equatable { case picnic, kite, dogWalk, ballGame, gardening, cafe, worksQueue, scaffold, telemetry, watercraft }
struct CityActivityActor: Sendable { let kind: CityAgentActivity
  var foot: CityWorldAnchor, state: AgentState
  var heading: AgentHeading = .se, angle: Int? = nil
  var plotID: String? = nil, partnerID: String? = nil, jobID: String? = nil, emote: String? = nil
  var opacity = 1.0
  var reason: String
  var footprint: CGRect? = nil, afloat = false, scaffoldLift: CityRenderer.ScaffoldLift? = nil
  fileprivate var point: CGPoint { foot.cityFoot } }
struct CityActivityCitizen: Sendable { enum Motion: Sendable { case fixed, orbit(phase: Double, lead: Double, spread: CGFloat), kite(phase: Double) }
  let id: String, role: AgentArchetype, slot: Int
  var pose: CityActivityActor, managedByLedger = false, motion: Motion = .fixed
  func sample(time: TimeInterval, reduceMotion: Bool) -> CityActivityActor { var next = pose
    switch motion {
    case .fixed: break
    case let .orbit(phase, lead, spread):
      let t = time * 0.45 + phase + lead, r = CityRenderer.dogWalkOrbit, x = CGFloat(cos(t)), y = CGFloat(sin(t))
      next.foot = .init(x: pose.foot.x + x * r.width * spread, y: pose.foot.y + y * r.height * spread, z: pose.foot.z)
      let tangent = CGVector(dx: -r.width * y, dy: r.height * x)
      (next.heading, next.angle) = (.from(dx: tangent.dx, dy: tangent.dy), CityVehicleHeading(direction: tangent).angle)
    case let .kite(phase): if !reduceMotion, sin(time * 0.9 + phase) > 0.75 { next.state = .cheer } }
    return next } }
struct CityPopulationConditions { var evacuating = false, ward: CityFantasyFrame.Golem?, world: WorldSnapshot?
  var outbreak: Bool { world?.containments.values.contains { $0.hordeSize > 0 } == true }
  var vacantPlots: Set<String> = []
  var sanctuary: CityFantasyFrame.Golem? { ward.flatMap { $0.radius > 0 && $0.ward > 0 ? $0 : nil } }
}
private extension Containment {
  var hordeSize: Int { phase == .cleared || phase == .sweeping ? 0 : Int(ceil(strength * 5)) } }
enum AgentHeading: String, CaseIterable, Sendable { case se, sw, ne, nw
  static func from(dx: CGFloat, dy: CGFloat) -> AgentHeading { if abs(dx) < 0.000_001, abs(dy) < 0.000_001 { return .se }
    return abs(dx) >= abs(dy) ? (dx >= 0 ? .se : .nw) : (dy >= 0 ? .sw : .ne) } }
struct CityAgentFrame: Sendable, Equatable { let id: String, archetype: AgentArchetype, state: AgentState, heading: AgentHeading, x, y, z: CGFloat
  let accentHue: Double, appearanceSeed: Int, reasonText: String, carriesLantern: Bool, emote, plotID: String?
  let animationPhase: Double, speed: CGFloat, partnerID: String?, seatedCamper: Bool, pendingJobID: String?
  var effect: CityAgentEffect? = nil, activity: CityAgentActivity? = nil, angle: Int? = nil, opacity = 1.0
  var shelteredIndoors = false, afloat = false, scaffoldLift: CityRenderer.ScaffoldLift? = nil
  var workPace = 1.0, strain: CityMutationStrain?
  var duty: CityResponse? = nil, aim: CityWorldAnchor? = nil }
enum CityAgentReaction: Sendable { case cheer, corgiLeap }
struct CityTelemetryFrontage: Equatable, Sendable {
  let staging, worker: CityWorldAnchor, workerRun: CGFloat, stationaryCourier: CityWorldAnchor?, stanchions: CityWorldAnchor?, tangent: CGVector }
extension CityPlacementResolver {
  private static let civicBlockers = CityOccupancy.TagTable(CityNavGraph.hardTags.subtracting([.terrain]))
  private static let siteBlockers = CityOccupancy.TagTable(CityNavGraph.hardTags)
  static func cafeSeating(for shop: ShopSpec) -> (table: CGPoint, patrons: [CGPoint]) {
    let x = shop.facingX, table = CGPoint(x: shop.x + (x ? 0 : 0.9), y: shop.y + (x ? 0.9 : 0))
    return (table, [-cafeSeatAxis, cafeSeatAxis].map { CGPoint(x: table.x + (x ? $0 : 0), y: table.y + (x ? 0 : $0)) }) }
  static let cafeTableHalf: CGFloat = 0.24, cafePatronHalf: CGFloat = 0.2, cafeSeatAxis: CGFloat = cafeTableHalf + cafePatronHalf
  static func telemetryFrontage(for plot: CityPlot, scape: CityScape, occupancy: CityOccupancy) -> CityTelemetryFrontage? {
    let slab = plot.footprint, x = slab.midX
    if !plot.isCivic {
      for road in scape.roadNetwork.segments where road.layer == .city && road.isHorizontal && road.range.contains(x) {
        let gap = road.a.y - road.half - slab.maxY
        guard gap >= 0, gap <= road.half * 2 else { continue }
        let passage = CGRect(x: x - 0.5, y: slab.maxY + 0.01, width: 1, height: max(0, gap - 0.02))
        if occupancy.isClear(rect: passage, blockedBy: [.plot, .river, .building]), let site = resolveFrontage(plot, scape, occupancy, road) { return site }
      }
    }
    return resolveFrontage(plot, scape, occupancy, nil) }
  private static func resolveFrontage(_ plot: CityPlot, _ scape: CityScape, _ occupancy: CityOccupancy, _ front: CityRoadNetwork.Segment?) -> CityTelemetryFrontage? {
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
            return gap(worker) >= 0.64 && gap(staging) >= 1.02 && (posts.map(gap) ?? 1) >= 0.69 ? p : nil } }
        }
        let partner = movingWorker == nil ? courier() : nil, hasPair = movingWorker != nil || partner != nil
        let frontage = CityTelemetryFrontage(staging: staging, worker: worker, workerRun: workerRun, stationaryCourier: partner, stanchions: posts, tangent: tangent)
        if posts != nil, hasPair { return frontage }
        if firstClear == nil || (hasPair && firstClear?.workerRun == 0 && firstClear?.stationaryCourier == nil) { firstClear = frontage } }
    }
    return firstClear }
}
final class CityAgentSystem { private typealias Node = CityNavGraph.Node
  private typealias Plot = (label: String, bounds: CGRect, civic: Bool, built: Bool)
  private typealias Waypoint = (point: CGPoint, z: CGFloat, node: Int?, station: CGFloat)
  private enum Job: Equatable { case hub(Int), courier(Int), promenade(Circuit, Int), jog(Int, Int), portVisitor(Int), ferryArrival(String)
    case social(String, Int), dispatched(String, String), crewBreak(String), crewExit(String, Int, CGPoint), activity, deployedRepair(String), courtier(Int) }
  private enum Circuit: String { case plaza = "Strolling through the plaza", street = "Strolling the sidewalks"
    case park = "Patrolling parks and campfires", district = "Taking a walk between jobs" }
  private struct Arrival { var reason = "", state: AgentState = .idle, dwell: TimeInterval = .infinity, emote, partner: String? }
  private struct Trip { let goal: Int, reason: String, arrival: Arrival, end: CGPoint? }
  private enum Evacuation: String { case global = "Evacuating the city", king = "Keeping clear of the Yellow King", shambler = "Fleeing from a shambler"
    case abyss = "Fleeing inland from the abyss", thermal = "Fleeing the thermal beast", meteor = "Fleeing the meteor strike"
    case outbreak = "Fleeing the quarantine cordon", wreck = "Escaping a wreck" }
  private struct IncidentAlarm: Equatable { let key: String, warning: Evacuation, point: CGPoint, radius: CGFloat }
  private struct ResponseCrew { let center: CGPoint, deployed: Date, stations: [CityWorldAnchor], trail: [Waypoint] }
  private struct Infection { let origin: String, began: Date, strain: CityMutationStrain
    var target: String? = nil, nextRoute: Date }
  private final class Agent { let id: String, role: AgentArchetype, seed: Int, hue: Double
    var job: Job, pose = Arrival(), arrival = Arrival(), heading: AgentHeading = .sw, plotID: String?
    var point = CGPoint.zero, z: CGFloat = 0, speed: CGFloat = 0, tripIndex = 0, latest: Date?
    var route: [Waypoint] = [], edge = 0, distance: CGFloat = 0, node, goal, home, spill: Int?
    var crossings: [CityTrafficControl.WalkCrossing] = [], next = 0, waiting = false, leap, cheer, alarm: Date?, leapPlot: String?, deferred: Trip?, review = false
    var shelter: (threat: CityPedestrianHazards.Threat, point: CGPoint)?, site: CGPoint?, studying = false, activity: CityActivityActor?, managed = false
    var infection: Infection?, cured: Date?, evacuation: Evacuation?, refuge: Int?
    var incidentAlarm: IncidentAlarm?, closing: String?
    var courtier: Bool { if case .courtier = job { true } else { false } }
    var moving: Bool { !route.isEmpty }
    var aboard: Bool { activity?.kind == .watercraft || activity?.scaffoldLift != nil }
    var danger: Bool { infection != nil || courtier || evacuation != nil }
    var free: Bool { !danger && shelter == nil }
    var available: Bool { free && deferred == nil && !aboard }
    var indoors: Bool { evacuation != nil && !moving && refuge != nil && pose.state == .wait }
    var dog: Bool { role == .corgi }
    var jogger: Bool { if case .jog = job { true } else { false } }
    func facing(_ p: CGPoint) -> AgentHeading { .from(dx: p.x - point.x, dy: p.y - point.y) }
    private static let handlers = [1: "researcher-0", 2: "scholar-0", 3: "visitor-2"]
    var ownerID: String? { if case let .promenade(.park, slot) = job { Self.handlers[slot] } else { activity?.partnerID } }
    var atHome: Bool { guard let p = activity, !moving else { return false }
      return home == nil || (node == home && point.cityDistance(p.point) < (p.kind == .dogWalk ? 2.5 : 0.65)) }
    private static let palette: [AgentArchetype: Int] = [.courier: 1, .corgi: 3, .worker: 7, .visitor: 12, .researcher: 15, .scholar: 27]
    init(_ id: String, _ role: AgentArchetype, _ slot: Int, _ job: Job, _ ledger: Bool) { (self.id, self.role, self.job, seed) = (id, role, job, cityStableByteHash(id))
      let base = role == .researcher && id.hasPrefix("commuter-") ? 41 : Self.palette[role, default: 0]
      let h = (Double(ledger ? seed & 255 : base + slot) * 0.618033988749895).truncatingRemainder(dividingBy: 1)
      hue = role == .own ? 0.11 : abs(h - 0.11) < 0.02 ? h + 0.05 : h } }
  private let campgrounds: [CGPoint], traffic: CityTrafficControl, streetIDs: [Int], activities: [String: CityWorldDirector.ActivityScene]
  struct CafeSeat { let id: String, slot: Int, pose: CityActivityActor }
  let cafeSeats: [String: [CafeSeat]]
  private lazy var leisureCitizens = makeLeisureCitizens()
  private let layout: CityWorldLayout, lamps: [CGPoint], plotByID: [String: Plot], gpuCount: Int
  private var graph: CityNavGraph, reviewClosures = false, detourResponders = false
  private var warmLamps: [Int: [CGPoint]] = [:], stepDate = Date.distantPast
  private let strollIDs, wanderIDs, petNodes: [Int], benches: [Int: CGPoint], campNodes, restStops: [Int]
  private let chatPairs: [(Int, Int)], worksNodes: [Int], patrolStops: [String: Int], spillouts: [Int], ferryPlot: String?
  private var portOpen = false, portDocked = false, portDiverted = false, landedThisCall = false, reviewPort = false
  private var drivers = CityAgentDrivers(), hazards = CityPedestrianHazards(), ufoNotice: CityUFOGroundNotice?
  private var reviewCrossings = false, conditions = CityPopulationConditions(), nextReview = Date.distantPast
  private var activityIDs = Set<String>(), deployed = Set<String>(), lampPower = CityBlockPower()
  private var eventJobs: [String: String] = [:], deliveryPlots: [String] = [], priorityCount = 0
  private var worksStops: [Int] = [], crewWalkers = Set<String>(), firstWalkStep: [String: Date] = [:], crewRosterChanged = false
  private var agents: [String: Agent] = [:], roster: [Agent] = [], pets: [Agent] = [], lastDate: Date?
  private var incidentAlarms: [IncidentAlarm] = [], witnesses: [String: [String]] = [:], responders: [String: ResponseCrew] = [:]
  private var golemWatch: CGPoint?, twilight = Set<String>()
  private(set) var frames: [CityAgentFrame] = [], closureRevision = 0
  var navGraph: CityNavGraph { graph }
  func setDynamicClosures(_ closures: CityRoadClosures) {
    guard graph.setDynamicClosures(closures) else { return }
    closureRevision &+= 1
    detourResponders = true
    for a in roster {
      if !a.aboard, a.home == nil, let activity = a.activity {
        a.home = access(activity)
        if !a.moving && a.node == nil { a.node = a.home } }
      if graph.hasClosures, let trip = current(a), !allowsRemaining(a, { graph.permits($0, $1, exiting: $0 == a.point) }) {
        if a.free { send(a, trip, rerouting: true) }
        else if !plan(a, trip) { hold(a, .infinity, waiting: true); a.refuge = nil }
      } else if !a.moving, a.free, let trip = a.deferred { send(a, trip) }
      // Retry interrupted evacuations and shelter routes when the geometry changes again.
      if !a.moving, a.shelter != nil || a.evacuation != nil && a.refuge == nil { reviewClosures = true } } }
  private func refresh() { roster = agents.values.sorted { $0.id < $1.id }; pets = roster.filter(\.dog) }
  private func nodePoint(_ id: Int) -> CGPoint { graph.nodes[id].point }
  init(scape: CityScape, graph: CityNavGraph, placement: CityPlacementPlan, campgrounds: [CGPoint] = [], roadCondition: CityRoadCondition? = nil) {
    (self.graph, self.campgrounds, traffic, activities) = (graph, campgrounds, scape.trafficControl, placement.activities)
    layout = scape.worldLayout
    lamps = scape.lamps.compactMap { let p = CGPoint(city: $0)
      return roadCondition?.permitsLamp(at: p) == false ? nil : p }
    plotByID = Dictionary(uniqueKeysWithValues: scape.plots.lazy.map { ($0.id, ($0.node.name, $0.footprint, $0.isCivic, !$0.buildings.isEmpty)) })
    gpuCount = scape.plots.lazy.filter { !$0.isCivic }.count
    let nodes = graph.nodes, doors = nodes.filter { $0.kind == .doorway }, landing = nodes.compactMap { $0.kind == .islandLanding ? $0.id : nil }
    let ground = nodes.compactMap { [.sidewalk, .crosswalk, .bridge, .park].contains($0.kind) ? $0.id : nil }
    streetIDs = ground.filter { [.sidewalk, .crosswalk].contains(nodes[$0].kind) }
    let camps = Set(graph.campSeats), parks = ground.filter { nodes[$0].kind == .park && !camps.contains($0) }
    let sites = campgrounds.map { p in graph.campSeats.filter { nodes[$0].point.cityDistance(p) < 3 } }
    campNodes = (0..<(sites.map(\.count).max() ?? 0)).flatMap { i in sites.compactMap { $0.indices.contains(i) ? $0[i] : nil } }
    (strollIDs, wanderIDs) = (parks.count >= 2 ? parks : ground, doors.isEmpty && parks.isEmpty ? ground : doors.map(\.id) + parks)
    worksNodes = landing.isEmpty ? graph.transitHub.map { [$0] } ?? Array(ground.prefix(1)) : landing
    func near(_ p: CGPoint, _ radius: CGFloat, _ kinds: Set<CityNavGraph.Kind> = [.sidewalk,.apron,.park,.crosswalk,.doorway]) -> Int? {
      graph.nearestNode(to: p, kinds: kinds).flatMap { nodes[$0].point.cityDistance(p) < radius ? $0 : nil } }
    var seats: [Int: CGPoint] = [:], seen = Set<Int>()
    let order = placement.props.compactMap { prop -> Int? in let p = CGPoint(x: prop.x, y: prop.y)
      guard prop.kind == .bench, let i = near(p, 2.5), seats[i] == nil else { return nil }
      seats[i] = p; return i }
    benches = seats
    var pets = placement.activities.sorted { $0.key < $1.key }.compactMap { _, scene -> Int? in
      scene.kind.includesPet ? near(.init(x: scene.x, y: scene.y), 10).flatMap { seen.insert($0).inserted ? $0 : nil } : nil }
    if pets.isEmpty, let first = parks.first ?? ground.first { pets = [first] }
    var circuit = pets
    for i in pets { for j in graph.neighbors[i] where seen.insert(j).inserted { circuit.append(j) } }
    for i in campNodes where seen.insert(i).inserted { circuit.append(i) }
    petNodes = circuit.count > 1 ? circuit : parks.isEmpty ? ground : parks
    let river = Set(pets + parks).map { i -> (CGFloat, Int) in let p = nodes[i], center = CityScape.riverCenter(min(1, max(0, (p.y - 28) / 112)))
      return (abs(p.x - center.x), i) }
    restStops = river.isEmpty ? ground : river.sorted(by: <).prefix(12).map(\.1)
    var pairs: [(Int, Int)] = [], used = Set<Int>()
    for i in order + parks + ground where !used.contains(i) {
      guard let j = graph.neighbors[i].first(where: { !used.contains($0) && (0.35...1.8).contains(nodes[i].point.cityDistance(nodes[$0].point)) }) else { continue }
      pairs.append((i, j)); used.formUnion([i, j])
      if pairs.count == 2 { break } }
    chatPairs = pairs
    var patrol: [String: Int] = [:], tables: [String: [CafeSeat]] = [:], plazas: [CGPoint] = []
    for door in doors { guard let plot = door.plotID else { continue }
      let links = graph.neighbors[door.id], local = links.filter { (0.4...5).contains(door.point.cityDistance(nodes[$0].point)) }
      patrol[plot] = local.first { seats[$0] != nil } ?? local.first ?? links.first }
    patrolStops = patrol
    for plot in scape.plots { for (i, shop) in plot.shops.enumerated() where shop.kind == .cafe {
        plazas.append(.init(x: shop.x, y: shop.y))
        guard !plot.isCivic else { continue }
        let seating = CityPlacementResolver.cafeSeating(for: shop), t = seating.table, z = scape.groundZ(x: t.x, y: t.y)
        for (s, p) in seating.patrons.enumerated() { let dx = t.x - p.x, dy = t.y - p.y, h = CityVehicleHeading(direction: .init(dx: dx, dy: dy))
          tables[plot.id, default: []].append(.init(id: "cafe-\(plot.id)-\(i)-\(s)", slot: s, pose: .init(kind: .cafe,
            foot: .init(x: p.x, y: p.y, z: z), state: .sit, heading: .from(dx: dx, dy: dy), angle: h.angle,
            plotID: plot.id, reason: "Sitting outside the café", footprint: p.citySquare(0.42)))) } }
    }
    cafeSeats = tables
    seen.removeAll()
    spillouts = (plazas + scape.plazas.map { CGPoint(x: $0.x, y: $0.y) }).compactMap { near($0, 6, [.park, .apron, .sidewalk]) }.filter { seen.insert($0).inserted }
    ferryPlot = graph.waterfront[.pier].flatMap { i in let p = nodes[i].point
      return doors.min { p.cityDistance($0.point) < p.cityDistance($1.point) }?.plotID } }
  func advance(to date: Date, drivers input: CityAgentDrivers, hazards: CityPedestrianHazards = .init(),
         ufoNotice: CityUFOGroundNotice? = nil, ferry: CityVehicleSystem.PortCall? = nil,
         population: CityPopulationConditions = .init(), power: CityBlockPower = .init(),
         policy: CityWorldPolicy? = nil, activityCitizens: [CityActivityCitizen] = []) {
    let old = drivers, port = ferry != nil && graph.waterfront.count == CityVoxelWaterfront.Stop.allCases.count
    let damage = old.ruinTiers != input.ruinTiers
    let outbreak = population.outbreak, populationChanged = conditions.evacuating != population.evacuating || conditions.outbreak != outbreak ||
      conditions.sanctuary?.center != population.sanctuary?.center || damage || outbreak && power.revision != lampPower.revision
    let hazardsChanged = self.hazards != hazards || (old.reduceMotion && !input.reduceMotion) || reviewClosures, oldCourt = self.hazards.king?.court
    reviewClosures = false
    let retargeted = lastDate == nil || damage || port != portOpen || old.eventSerial != input.eventSerial || old.arrivals != input.arrivals
      || old.activePlotIDs != input.activePlotIDs || old.ownJobPlotIDs != input.ownJobPlotIDs || old.hotPlotIDs != input.hotPlotIDs
      || old.civicPlotIDs != input.civicPlotIDs || old.repairDeployments != input.repairDeployments || old.pedestrianUmbrellas != input.pedestrianUmbrellas
    (stepDate, self.ufoNotice) = (date, ufoNotice)
    let dt = date.timeIntervalSince(lastDate ?? date)
    if let lastDate, dt > 0, dt.isFinite { for a in roster {
        let before = a.point, crew = crewWalkers.contains(a.id)
        if crew || !input.reduceMotion, !a.jogger || a.danger || (old.campJoggersActive && input.campJoggersActive), !paused(a) {
          let start = crew ? firstWalkStep.removeValue(forKey: a.id) ?? lastDate : lastDate, resume = a.free ? max(a.cheer ?? start, a.leap ?? start, start) : start
          integrate(a, min(dt, max(0, date.timeIntervalSince(resume)))) }
        let d = before.cityDistance(a.point)
        a.speed = d > 1e-5 ? max(speed(a), d / dt) : 0
        switch a.job {
        case .promenade(.plaza, _) where a.id.hasPrefix("commuter-"): agents[a.id] = nil
        case .hub where a.id.hasPrefix("repair-crew-") && !a.moving && !a.danger: agents[a.id] = nil
        default: break } }
      if roster.count != agents.count { refresh() } }
    (self.hazards, conditions, drivers, portOpen, lampPower) = (hazards, population, input, port, power)
    if retargeted { retarget(previous: old, events: input.events.suffix(max(0, input.eventSerial - old.eventSerial))) }
    if oldCourt != hazards.king?.court { replaceCourtiers(oldCourt, with: hazards.king?.court) }
    let changed = policy.map { updateActivities($0, activityCitizens) } ?? false
    if let ferry, port { samplePort(ferry) }
    if populationChanged || hazardsChanged || changed || retargeted || reviewPort
      || date >= nextReview && (population.evacuating || !hazards.isEmpty || outbreak || !incidentAlarms.isEmpty) {
      (reviewPort, nextReview) = (false, date + 0.24)
      reviewPopulation(populationChanged || hazardsChanged) }
    if !input.reduceMotion { reviewHazards(hazardsChanged || (retargeted && !hazards.isEmpty))
      if old.celebrationPulse <= 0.2, input.celebrationPulse > 0.2 { celebrate() } }
    if lastDate == nil { for a in roster where a.moving && !paused(a) && (input.campJoggersActive || !a.jogger) { a.speed = speed(a) } }
    lastDate = date
    publish(date) }
  func react(near point: CGPoint, radius: CGFloat, kind: CityAgentReaction, at date: Date) {
    for a in roster where !a.aboard && !a.danger && a.point.cityDistance(point) <= max(0, radius) {
      if kind == .cheer { a.cheer = date + 2.5 } else if a.dog { (a.leap, a.leapPlot) = (date + 2.5, nil) } }
    publish(date) }
  func reactToActivityCorgi(plotID: String, at date: Date) { guard let scene = activities[plotID], scene.kind.includesPet else { return }
    if lastDate == nil { advance(to: date, drivers: drivers) }
    let p = CGPoint(x: scene.x, y: scene.y)
    guard let a = agents["activity-\(plotID)-corgi"] ?? pets.min(by: { p.cityDistance($0.point) < p.cityDistance($1.point) }) else { return }
    (a.leap, a.leapPlot) = (date + 2.8, plotID)
    publish(date) }
  func corgiLeapingPlotIDs(at date: Date) -> Set<String> { Set(pets.compactMap { date < ($0.leap ?? .distantPast) ? $0.leapPlot : nil }) }
  private func samplePort(_ call: CityVehicleSystem.PortCall) { let docked = portDocked, diverted = portDiverted, stops = graph.waterfront
    portDiverted = call == .diverted
    if case .docked = call { portDocked = true } else { (portDocked, landedThisCall) = (false, false) }
    guard !drivers.reduceMotion else { return }
    if portDiverted && !diverted, let entrance = stops[.entrance] {
      for a in roster where a.shelter == nil && !crossing(a) && origin(a).map({ graph.nodes[$0].kind }) == .waterfront
        && a.point.cityDistance(CityVoxelWaterfront.pivot) < 3 { (a.alarm, a.cheer) = (stepDate + 4, nil)
        go(a, entrance, "Ferry diverted by the lagoon surge", 3, .wait) } }
    if portDocked && !docked, let waiting = stops[.waiting] {
      for a in roster where !a.moving && a.node == waiting && a.pose.state == .wait { (a.pose.reason, a.pose.dwell) = ("Watching the ferry unload", 3) } }
    let id = "commuter-ferry", start = CityVoxelWaterfront.boardingPoint
    guard case let .docked(remaining) = call, remaining >= 1, !landedThisCall, agents[id] == nil, let pier = stops[.pier], let plot = ferryPlot else { return }
    assign(id, .researcher, 80, .ferryArrival(plot), pier, (start, CityVoxelWaterfront.boardingZ))
    (landedThisCall, reviewPort) = (true, true)
    refresh() }
  private func available(_ i: Int) -> Bool { !drivers.ruinTiers.contains { $0.value != .quarantined && (plotByID[$0.key]?.bounds.cityDistance(to: nodePoint(i)) ?? 2) < 2 } }
  private func celebrate() { for a in pets where !a.danger && !crossing(a) && saucer(a) == nil { a.leap = max(a.leap ?? stepDate, stepDate + 2.5) }
    guard !drivers.pedestrianUmbrellas else { return }
    var taken = Set<Int>()
    for a in roster where a.free && !crossing(a) { guard case .hub = a.job else { continue }
      if let i = a.spill { taken.insert(i); continue }
      let choices = spillouts.lazy.filter { !taken.contains($0) && self.available($0) }
      guard let i = choices.min(by: { a.point.cityDistance(nodePoint($0)) < a.point.cityDistance(nodePoint($1)) }) else { continue }
      a.spill = i; taken.insert(i)
      go(a, i, "Heading out to celebrate at the café and plaza", 9, .idle, "Taking a celebratory café break", emote: "emote.coffee") } }
  private func handler(_ a: Agent) -> Agent? { a.dog ? a.ownerID.flatMap { agents[$0] } : nil }
  private func handlerGoal(_ a: Agent) -> Int? { handler(a).flatMap { $0.refuge ?? origin($0) } }
  private static func warns(_ meteor: CityFantasyFrame.Meteor) -> Bool { meteor.elapsed < CityWorldDirector.meteorFallDuration + 6 }
  func react(to directives: CityWorldDirectives, layout: CityFantasyLayout, wet: Bool, at date: Date) { let f = directives.fantasy
    var changed = false
    func visit(_ site: CGPoint?, _ spots: [CityFantasyLayout.StudySpot], _ reason: String, _ linger: Double, pets: Bool = true) {
      guard let site, !spots.isEmpty else { return }
      var taken = roster.lazy.filter { $0.site == site }.count
      for spot in spots.dropFirst(taken) where hazards.threat(at: spot.spot) == nil && hazards.canTraverse(from: nodePoint(spot.node), to: spot.spot) {
        guard let a = nearest(170, { a, _ in
          guard a.available, a.activity == nil, !a.studying, a.site != site, a.role == .scholar || a.role == .researcher || (pets && a.dog) else { return nil }
          let d = a.point.cityDistance(site)
          return d < 170 ? d - (taken == 0 && a.dog ? 170 : 0) : nil
        }) else { break }
        go(a, spot.node, reason, linger, .studyInspect, plot: a.plotID, emote: "emote.wonder", end: spot.spot)
        if a.deferred == nil, a.goal == spot.node { (taken, a.site, a.studying, changed) = (taken + 1, site, true, true) } }
    }
    visit(f.studySite, layout.studySpots, "Studying the meteor crater", 60, pets: false)
    if f.alien == nil, let c = f.cropCircle, c.opacity > 0.1 { visit(c.center, layout.cropStudySpots, "Inspecting the crop circle", 12) }
    if !wet, let fairy = f.fairy, fairy.glow > 0.4 { visit(fairy.center, layout.fairyStudySpots, "Visiting the glowing Fairy Ring", 18) }
    if changed { publish(date) } }
  func response(directives d: CityWorldDirectives, cars: CityVehicleFrame, date: Date, still: Bool) -> [CityAgentFrame] {
    let f = d.fantasy, closing = d.closing, watching = f.golem.location
    var alarms: [IncidentAlarm] = []
    func alarm(_ warning: Evacuation, _ id: String, _ point: CGPoint, _ radius: CGFloat = 12) {
      alarms.append(.init(key: "\(warning.rawValue):\(id)", warning: warning, point: point, radius: radius)) }
    if let point = f.kaiju.target, let strike = d.kaiju.strike, f.kaiju.elapsed < 10 { alarm(.thermal, strike.plotID, point) }
    for m in f.meteors where Self.warns(m) { let id = m.plotID ?? ""
      alarm(.meteor, id, m.fall == nil ? d.world.craters[id] ?? m.site : m.site) }
    for (id, zone) in d.world.containments.sorted(by: { $0.key < $1.key }) where zone.hordeSize > 0 {
      if let r = plotByID[id]?.bounds { alarm(.outbreak, id, r.cityCenter, max(r.width, r.height) / 2 + 5) } }
    for crash in d.world.wrecks.values.sorted(by: { $0.cell < $1.cell }) { alarm(.wreck, crash.id, d.world.field.center(crash.cell), 8) }
    let changed = alarms != incidentAlarms || watching != golemWatch || closing != twilight
    if alarms != incidentAlarms || (watching == nil) != (golemWatch == nil) {
      let keys = Set(alarms.map(\.key)), expired = witnesses.keys.filter { !keys.contains($0) && ($0 != "golem" || watching == nil) }
      for key in expired { for id in witnesses.removeValue(forKey: key) ?? [] { agents[id] = nil } }
      incidentAlarms = alarms
      for a in alarms where witnesses[a.key] == nil { seedWitnesses(a.key, at: a.point, radius: a.radius, count: a.warning == .wreck ? 2 : 5, fleeing: a) }
      if let watching, witnesses["golem"] == nil {
        let nearby = roster.lazy.filter { $0.available && $0.point.cityDistance(watching) < 15 }.prefix(2).count
        seedWitnesses("golem", at: watching, radius: 15, count: 2 - nearby) }
      refresh()
      reviewPopulation(true) }
    golemWatch = watching
    if closing != twilight {
      for a in roster where a.closing.map({ !closing.contains($0) }) == true {
        a.closing = nil
        if a.id.hasPrefix("closing:") { agents[a.id] = nil } else if a.free { begin(a) } }
      if !still && !conditions.evacuating { for id in closing.subtracting(twilight).sorted() {
        if let plot = plotByID[id] { departAtTwilight(id, plot.bounds) } } }
      twilight = closing; refresh() }
    let hunting = !still && conditions.outbreak && chase(cars, d.world)
    if changed || hunting { publish(date) }
    var out = frames, parked = Set<String>()
    for car in cars.ambient where car.parked {
      guard let duty = car.response, let id = car.incidentPlot else { continue }
      parked.insert(car.id)
      let staged = responders[car.id]
      if staged?.center != car.worldPosition || duty == .supply && detourResponders {
        responders[car.id] = stageResponders(car, duty, id, staged?.center == car.worldPosition ? staged?.deployed ?? date : date) }
      guard let crew = responders[car.id] else { continue }
      for (i, site) in crew.stations.enumerated() {
        let age = date.timeIntervalSince(crew.deployed) - Double(i) * 1.1
        if duty == .supply && !still && age < 0 { continue }
        out.append(specialist(car, crew.trail, site, i, duty, id, car.hoseTarget, still ? 0 : max(0, age), still)) } }
    detourResponders = false
    for id in responders.keys where !parked.contains(id) { responders[id] = nil }
    return out }
  private func seedWitnesses(_ key: String, at point: CGPoint, radius: CGFloat, count: Int, fleeing alarm: IncidentAlarm? = nil) {
    guard count > 0 else { witnesses[key] = []; return }
    let wreck = alarm?.warning == .wreck, prefix = wreck ? "occupant" : "witness"
    let near = graph.nodes.compactMap { n -> (CGFloat, Int)? in
      let p = n.point, d = p.cityDistance(point)
      guard d < radius, [.sidewalk, .park, .apron].contains(n.kind), alarm != nil || d >= 4 && hazards.threat(at: p) == nil else { return nil }
      return (d + (alarm != nil && !wreck && p.x + p.y < point.x + point.y ? 4 : 0), n.id) }.sorted(by: <)
    var ids: [String] = []
    for (_, index) in near.prefix(24) where ids.count < count { let n = graph.nodes[index]
      guard !agents.values.contains(where: { $0.point.cityDistance(n.point) < (ids.contains($0.id) ? 1.15 : 0.8) }) else { continue }
      let i = ids.count, id = "\(prefix):\(key):\(i)", a = Agent(id, [.visitor, .scholar, .researcher, .worker, .courier][i], i, .promenade(.street, i), false)
      (a.node, a.point, a.z, a.incidentAlarm) = (n.id, n.point, n.z, alarm)
      if let alarm, escape(a, alarm) == nil && (!wreck || route(a) == nil) { continue }
      agents[id] = a; ids.append(id) }
    witnesses[key] = ids }
  private func accessible(_ a: Agent, _ i: Int) -> Bool { let foot = a.point, node = nodePoint(i)
    return hazards.canTraverse(from: foot, to: node) &&
      (a.atHome ? graph.permits(foot, node, exiting: true) : graph.isClear(segmentFrom: foot, to: node)) }
  private func escape(_ a: Agent, _ alarm: IncidentAlarm) -> [Int]? {
    let foot = a.point, distance = foot.cityDistance(alarm.point)
    func from(_ i: Int) -> [Int]? {
      guard accessible(a, i) else { return nil }
      return graph.pathToRefuge(from: i, allowingEdge: { p, q in
        q.point.cityDistance(foot) < 26 && self.clear(p, q) &&
          q.point.cityDistance(alarm.point) + 0.25 >= min(alarm.radius, p.point.cityDistance(alarm.point))
      }) { [.sidewalk, .park, .apron].contains($0.kind) &&
        $0.point.cityDistance(alarm.point) >= max(alarm.radius + 1, distance + 8) && self.hazards.isRefuge($0.point, from: foot) } }
    let start = a.atHome ? a.activity.flatMap(access) : origin(a), other = origin(a, other: true)
    return start.flatMap(from) ?? (a.atHome || other == start ? nil : other.flatMap(from))
  }
  private func departAtTwilight(_ plot: String, _ bounds: CGRect) {
    let point = bounds.cityCenter
    func depart(_ a: Agent) -> Bool {
      guard let start = a.atHome ? a.activity.flatMap(access) : origin(a), accessible(a, start),
            let path = graph.pathToRefuge(from: start, allowingEdge: clear, reaching: {
              $0.kind == .sidewalk && bounds.cityDistance(to: $0.point) >= 6 && self.hazards.threat(at: $0.point) == nil
            }), path.count > 1 else { return false }
      (a.closing, a.pose.reason, a.leap, a.cheer) = (plot, "Walking away as the block winds down", nil, nil)
      install(a, path, .init(reason: "Off shift", state: .wait))
      return true }
    var feet: [CGPoint] = []
    for a in roster where feet.count < 4 && a.available && !a.dog && a.closing == nil && !crossing(a)
      && !crewWalkers.contains(a.id) && bounds.cityDistance(to: a.point) < 3 && (!a.managed || a.activity?.kind == .cafe) {
      if depart(a) { feet.append(a.point) } }
    for i in 0..<max(0, 2 - feet.count) {
      guard let j = graph.nearestNode(to: point, within: 15, where: { n in
        [.sidewalk, .apron].contains(n.kind) && bounds.cityDistance(to: n.point) < 5 && !feet.contains { $0.cityDistance(n.point) < 1.1 }
          && !self.roster.contains { $0.point.cityDistance(n.point) < 0.8 }
      }) else { break }
      let id = "closing:\(plot):\(i)", a = Agent(id, .worker, i, .promenade(.street, i), false), n = graph.nodes[j]
      (a.node, a.point, a.z, a.plotID) = (j, n.point, n.z, plot)
      if depart(a) { agents[id] = a }
      feet.append(n.point) } }
  private func stageResponders(_ car: CityVehicle, _ duty: CityResponse, _ plot: String, _ date: Date) -> ResponseCrew {
    let center = car.worldPosition, axis = car.voxelHeading.direction, normal = axis.cityNormal, box = car.groundFootprint.cityInset(-0.32)
    let curb = (box.width * abs(normal.dx) + box.height * abs(normal.dy)) / 2 + 0.55
    var stations: [CityWorldAnchor] = [], trail: [Waypoint] = []
    if duty == .fire {
      // Test the whole boot print against painted paving, not just a nav point beside the road.
      for side: CGFloat in [1, -1] {
        for along: CGFloat in [-1.45, 0, 1.45, -2.65, 2.65, -3.85, 3.85] where stations.count < 3 {
          let base = center.cityShift(axis, along)
          for step in 0...38 {
            let q = base.cityShift(normal, side * (curb - 0.45 + CGFloat(step) * 0.14))
            guard layout.surface(for: q.citySquare(0.22)) == .activeSidewalk, graph.isClear(point: q),
                  !box.contains(q), !hazards.affects(q, threat: .blight), !stations.contains(where: { $0.cityFoot.cityDistance(q) < 0.85 }) else { continue }
            stations.append(.init(x: q.x, y: q.y, z: 0)); break } } }
      return .init(center: center, deployed: date, stations: stations, trail: []) }
    let p = center.cityShift(axis, duty == .supply ? -0.8 : -2.15).cityShift(normal, curb)
    if let i = graph.nearestNode(to: p, within: 6, where: { n in
      (n.kind == .sidewalk || n.kind == .apron) && (n.x - center.x) * normal.dx + (n.y - center.y) * normal.dy > 0
        && !box.contains(n.point) && !self.hazards.affects(n.point, threat: .blight)
    }) { let n = graph.nodes[i], start = CityWorldAnchor(x: n.x, y: n.y, z: n.z)
      stations.append(start)
      if duty == .supply, let bounds = plotByID[plot]?.bounds {
        let site = frames.first { $0.plotID == plot && $0.activity == .scaffold }.map { CGPoint(x: $0.x, y: $0.y) } ?? bounds.cityCenter
        if let j = graph.nearestNode(to: site, within: 14, where: { n in
          [.sidewalk, .apron, .doorway].contains(n.kind) && !box.contains(n.point) && self.hazards.threat(at: n.point) == nil
        }), let path = graph.path(from: i, to: j, allowingEdge: {
          $1.kind != .crosswalk && self.clear($0, $1) && !citySegmentIntersects($0.point, $1.point, box)
        }) {
          for k in path { let q = graph.nodes[k], station = trail.last.map { $0.station + $0.point.cityDistance(q.point) } ?? 0
            trail.append((q.point, q.z, q.id, station)) }
          if (trail.last?.station ?? 0) > 1.8 { stations.append(start) } } } }
    return .init(center: center, deployed: date, stations: stations, trail: trail) }
  private func specialist(_ car: CityVehicle, _ trail: [Waypoint], _ site: CityWorldAnchor, _ slot: Int, _ duty: CityResponse, _ plot: String,
                          _ aim: CityWorldAnchor?, _ age: Double, _ still: Bool) -> CityAgentFrame {
    let id = "\(car.id):crew:\(slot)", seed = cityStableByteHash(id)
    var p = site, target = aim?.cityFoot ?? car.worldPosition, speed: CGFloat = 0
    var state: AgentState = duty == .utility ? .studyInspect : duty == .fire ? .work : .workRepair
    if let end = trail.last, trail.count > 1 {
      let limit = end.station - CGFloat(slot) * 0.85, d = still ? limit * (slot == 0 ? 1 : 0.55) : min(limit, CGFloat(age) * 2.1)
      if let i = trail.indices.dropFirst().first(where: { d <= trail[$0].station }) {
        let a = trail[i - 1], b = trail[i], t = (d - a.station) / max(0.001, b.station - a.station)
        p = .init(x: a.point.x + (b.point.x - a.point.x) * t, y: a.point.y + (b.point.y - a.point.y) * t, z: a.z + (b.z - a.z) * t)
        target = d < b.station ? b.point : i + 1 < trail.count ? trail[i + 1].point : CGPoint(x: 2 * b.point.x - a.point.x, y: 2 * b.point.y - a.point.y)
        if d < limit { (state, speed) = (.walk, still ? 0 : 2.1) } }
    }
    let dx = target.x - p.x, dy = target.y - p.y
    let text = switch duty { case .fire: aim == nil ? "Checking for hotspots" : "Putting out the fire"; case .utility: "Inspecting the utility box"
    case .tow: "Clearing the wreck"; case .supply: state == .walk ? "Hauling supplies to the scaffold" : "Delivering supplies to the scaffold" }
    return .init(id: id, archetype: .worker, state: state, heading: .from(dx: dx, dy: dy), x: p.x, y: p.y, z: p.z,
      accentHue: 0.11, appearanceSeed: seed, reasonText: text, carriesLantern: false, emote: nil, plotID: plot, animationPhase: Double(slot) * 0.3,
      speed: speed, partnerID: nil, seatedCamper: false, pendingJobID: nil, angle: CityVehicleHeading(direction: .init(dx: dx, dy: dy)).angle, duty: duty, aim: aim)
  }
  static func stagedCitizen(_ entry: QueueLedger.Entry, at foot: CityWorldAnchor, tangent: CGVector, afloat: Bool, own: Bool, date: Date) -> CityActivityCitizen {
    let j = entry.job, wait = entry.wait(at: date)
    let emote: String = switch wait { case .arriving: "question"; case .moderate: "coffee"; case .starved, .locked: "clock"; case .held: "dependency" }
    let state: AgentState = wait == .moderate || wait == .starved ? .sit : wait == .held ? .work : wait == .arriving ? .studyInspect : .wait
    return .init(id: "works-queue-\(j.id)", role: own ? .own : wait == .held ? .courier : .researcher, slot: entry.position,
      pose: .init(kind: .worksQueue, foot: foot, state: state, heading: .from(dx: tangent.dx, dy: tangent.dy), plotID: entry.primaryPlotID,
        jobID: j.id, emote: "emote." + emote, reason: "\(afloat ? "Staged at the supply pier" : "Waiting at the curb") · #\(entry.position + 1) · \(j.reason)", afloat: afloat))
  }
  func waitingCitizen(_ id: String, job: PendingJob, slot: Int, own: Bool, wait: QueueLedger.Wait?) -> CityActivityCitizen? {
    guard let i = campNodes.indices.contains(slot) ? campNodes[slot] : slot == 0 ? graph.transitHub : nil else { return nil }
    let n = graph.nodes[i], camp = campgrounds.min { n.point.cityDistance($0) < n.point.cityDistance($1) }
    let resource = job.gpuRequests?.first { $0.count > 0 }?.type?.uppercased() ?? "GPU"
    return .init(id: id, role: own ? .own : wait == .held ? .courier : .researcher, slot: slot, pose: .init(kind: .worksQueue, foot: .init(x: n.x, y: n.y, z: n.z),
      state: wait == .held ? .work : campNodes.isEmpty || wait == .locked ? .wait : .sit, heading: camp.map { .from(dx: $0.x - n.x, dy: $0.y - n.y) } ?? .se,
      jobID: job.id, emote: wait == .held ? "emote.dependency" : wait == .locked || wait == .starved || slot.isMultiple(of: 2) ? "emote.clock" : "emote.coffee",
      reason: "Waiting for \(resource)" + (job.reason.isEmpty ? "" : " · \(job.reason)"))) }
  private func makeLeisureCitizens() -> [CityActivityCitizen] { var cast: [CityActivityCitizen] = []
    for (plot, scene) in activities.sorted(by: { $0.key < $1.key }) { let kind = scene.kind, prefix = "activity-\(plot)-"
      for s in kind.cast { let pose = CityActivityActor(kind: kind.activity, foot: .init(x: scene.x + s.x, y: scene.y + s.y, z: scene.z),
          state: s.state, heading: s.heading, plotID: plot, partnerID: s.owner.map { prefix + $0 }, reason: s.reason, footprint: scene.footprint)
        cast.append(.init(id: prefix + s.id, role: s.role, slot: cast.count, pose: pose, motion: kind.motion(plot: plot, role: s.role))) } }
    return cast }
  private func access(_ pose: CityActivityActor) -> Int? { guard !pose.afloat, pose.scaffoldLift == nil else { return nil }
    let p = pose.point, exit = pose.footprint?.cityInset(-0.26)
    return graph.nearestNode(to: p, within: 12) { n in
      guard [.sidewalk, .apron, .park, .doorway, .transit, .islandLanding].contains(n.kind) else { return false }
      guard let r = exit, r.contains(p) else { return graph.isClear(segmentFrom: p, to: n.point) }
      func hit(_ u: CGFloat, _ d: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat { d == 0 ? .infinity : ((d > 0 ? hi : lo) - u) / d }
      let dx = n.x - p.x, dy = n.y - p.y, t = min(hit(p.x, dx, r.minX, r.maxX), hit(p.y, dy, r.minY, r.maxY)) + 0.0001
      return t <= 1 && graph.isClear(segmentFrom: .init(x: p.x + dx * t, y: p.y + dy * t), to: n.point) } }
  private func updateActivities(_ policy: CityWorldPolicy, _ extras: [CityActivityCitizen]) -> Bool { var changed = false, live = Set<String>(minimumCapacity: extras.count)
    let time = drivers.reduceMotion ? 0 : stepDate.timeIntervalSinceReferenceDate
    func stage(_ c: CityActivityCitizen, lawn: Bool) { let id = c.id
      if let plot = c.pose.plotID, lampPower.stage(for: plot).removesBuildings || lawn && conditions.vacantPlots.contains(plot) {
        if lawn, agents.removeValue(forKey: id) != nil { changed = true }
        return }
      guard lawn || live.insert(id).inserted else { return }
      var p = c.sample(time: time, reduceMotion: drivers.reduceMotion)
      if lawn { let dark = p.plotID.flatMap { drivers.ruinTiers[$0] }?.dark == true
        p.opacity = dark || (p.kind == .kite && !policy.kitesFlying) ? 0 : policy.lawnLeisureOpacity }
      let a: Agent, place: Bool
      if let old = agents[id], old.activity?.kind == p.kind, old.role == c.role, (old.activity?.scaffoldLift == nil) == (p.scaffoldLift == nil) { a = old
        place = a.aboard || (a.free && a.closing == nil && (a.alarm ?? .distantPast) <= stepDate && a.atHome)
      } else { a = Agent(id, c.role, c.slot, .activity, c.managedByLedger)
        a.home = access(p)
        (a.node, agents[id], place, changed) = (a.home, a, true, true) }
      (a.activity, a.managed) = (p, c.managedByLedger)
      if place { (a.point, a.z, a.heading, a.plotID) = (p.point, p.foot.z, p.heading, p.plotID)
        a.pose = .init(reason: p.reason, state: p.state, emote: p.emote, partner: a.pose.partner) } }
    for c in leisureCitizens { stage(c, lawn: true) }
    for c in extras { stage(c, lawn: false) }
    for id in activityIDs where !live.contains(id) { guard let a = agents[id], a.activity != nil else { continue }
      if !a.aboard, a.incidentAlarm != nil || a.closing != nil && a.moving ||
          !a.managed && (a.danger || conditions.evacuating || nearKing(a) || hazards.threat(at: a.point) != nil) { a.activity?.opacity = 0
        live.insert(id)
      } else { (agents[id], changed) = (nil, true) } }
    activityIDs = live
    if changed { refresh() }
    return changed }
  private func retarget(previous: CityAgentDrivers, events: ArraySlice<StampedWorldEvent>) { guard !graph.nodes.isEmpty else { return }
    let next = drivers, rosterCount = agents.count
    for plot in previous.activePlotIDs where !next.activePlotIDs.contains(plot) { eventJobs[plot] = nil }
    var hot = Set(next.hotPlotIDs)
    for stamped in events {
      switch stamped.event {
      case let .jobStarted(job, plots, _, _):
        for plot in plots where plotByID[plot]?.civic == false { eventJobs[plot] = job.id }
      case let .jobCompleted(job, plots, _, _, _), let .jobFailedOrCancelled(job, plots, _):
        for plot in plots where eventJobs[plot] == job.id { eventJobs[plot] = nil }
      case let .nodeThermalHot(plot, _, _): hot.insert(plot)
      default: break } }
    let own = Set(next.ownJobPlotIDs), active = Set(next.activePlotIDs).union(own).union(eventJobs.keys)
    func priority(_ p: String) -> Int { (next.arrivals[p] == nil ? 0 : 4) + (own.contains(p) ? 2 : 0) + (hot.contains(p) ? 1 : 0) }
    deliveryPlots = active.filter { plotByID[$0]?.civic == false }.sorted {
      (priority($0), next.arrivals[$0] ?? .distantPast, $1) > (priority($1), next.arrivals[$1] ?? .distantPast, $0) }
    priorityCount = deliveryPlots.prefix { priority($0) > 0 }.count
    worksStops = next.civicPlotIDs.compactMap { graph.islandLanding(forPlot: $0) }
    if worksStops.isEmpty { worksStops = worksNodes }
    let repairs = next.repairDeployments
    for plot in deployed where repairs[plot] == nil { if let a = agents["repair-crew-\(plot)"] { reassign(a, .hub(a.seed & 3)) } }
    for (plot, point) in repairs.sorted(by: { $0.key < $1.key }) where !deployed.contains(plot) { guard let i = curb(point) else { continue }
      assign("repair-crew-\(plot)", .worker, cityStableByteHash(plot) & 7, .deployedRepair(plot), i, checked(point, i)) }
    deployed = Set(repairs.keys)
    for i in 0..<2 { assign("worker-\(i)", .worker, i, .hub(i), stopOn(worksStops, i))
      if let a = agents["worker-\(i)"], let goal = a.spill, next.pedestrianUmbrellas || !available(goal) { begin(a) } }
    for i in 0..<2 { assign("courier-\(i)", .courier, i, .courier(i), stopOn(worksStops, i))
      if let a = agents["courier-\(i)"], let p = a.plotID, !deliveryPlots.contains(p) { courier(a, i, false) } }
    for i in 0..<3 { let port = portOpen && i < 2, stop: CityVoxelWaterfront.Stop = i == 0 ? .bench : .waiting
      assign("visitor-\(i)", .visitor, i, port ? .portVisitor(i) : .promenade(.plaza, i), port ? graph.waterfront[stop] : stopOn(restStops, i)) }
    for i in 0..<4 where !streetIDs.isEmpty { assign("stroller-\(i)", .visitor, i+40, .promenade(.street, i), streetIDs[i*7919 % streetIDs.count]) }
    for (c, loop) in graph.campLoops.enumerated() { for i in 0..<2 { assign("runner-\(c)-\(i)", .visitor, 60+c*2+i, .jog(c,i), loop[i * loop.count / 2]) } }
    let count = min(12, max(4, gpuCount / 6))
    for role in [AgentArchetype.researcher, .scholar] { let scholar = role == .scholar, partner = scholar ? "researcher" : "scholar"
      for i in 0..<(scholar ? count / 2 : count) {
        let social = i < chatPairs.count, job: Job = social ? .social("\(partner)-\(i)", i) : .promenade(.district, i + (scholar ? 100 : 0))
        assign("\(role.rawValue)-\(i)", role, i, job, social ? seat(i, role) : stopOn(restStops, i + (scholar ? 5 : 0))) } }
    for i in 0..<min(4, max(1, petNodes.count)) { assign("corgi-\(i)", .corgi, i, .promenade(.park, i), petNodes.isEmpty ? stopOn(restStops, i) : petNodes[i]) }
    if agents.count != rosterCount || repairs != previous.repairDeployments { refresh() } }
  private func stopOn(_ nodes: [Int], _ i: Int) -> Int? { nodes.isEmpty ? graph.transitHub : nodes[i % nodes.count] }
  private func seat(_ i: Int, _ role: AgentArchetype) -> Int { role == .scholar ? chatPairs[i].1 : chatPairs[i].0 }
  private func curb(_ p: CGPoint) -> Int? { graph.nearestNode(to: p, kinds: [.sidewalk, .apron, .crosswalk]) }
  private func checked(_ p: CGPoint, _ i: Int) -> (CGPoint, CGFloat)? { graph.isClear(segmentFrom: p, to: nodePoint(i)) ? (p, graph.nodes[i].z) : nil }
  private func assign(_ id: String, _ role: AgentArchetype, _ slot: Int, _ job: Job, _ i: Int?, _ start: (CGPoint, CGFloat)? = nil) {
    if let a = agents[id] { return reassign(a, job) }
    guard let i else { return }
    let crew = crewWalkers.contains(id), a = Agent(id, role, slot, job, crew), n = graph.nodes[i]
    (a.point, a.z) = start ?? (n.point, n.z)
    (a.node, agents[id]) = (i, a)
    if !conditions.evacuating || crew { begin(a) } }
  private func reassign(_ a: Agent, _ job: Job) { guard a.job != job else { return }
    (a.job, a.tripIndex, a.speed) = (job, 0, 0)
    begin(a) }
  enum Handoff: Equatable { case walking, arrived, noRoute }
  func guideParty(id: String, job: String, plot: String, own: Bool, from access: CGPoint, since date: Date) -> Handoff {
    guide(id, plot, own, date, .dispatched(plot, job), access) }
  func guideBreak(id: String, plot: String, own: Bool, at date: Date) -> Handoff { guide(id, plot, own, date, .crewBreak(plot), nil) }
  func guideExit(id: String, plot: String, own: Bool, to access: CGPoint, since date: Date) -> Handoff {
    if crewWalkers.contains(id), let a = agents[id], case let .crewExit(p, target, destination) = a.job, p == plot, destination == access {
      if a.moving || !a.free || a.deferred != nil { return .walking }
      return a.node == target ? .arrived : .noRoute }
    guard let door = graph.doorway(forPlot: plot) ?? graph.islandLanding(forPlot: plot), let target = curb(access) else { return .noRoute }
    return stageParty(id, own, date, .crewExit(plot, target, access), door) ? .walking : door == target ? .arrived : .noRoute }
  private func guide(_ id: String, _ plot: String, _ own: Bool, _ date: Date, _ job: Job, _ access: CGPoint?) -> Handoff {
    guard let door = graph.doorway(forPlot: plot) ?? (access == nil ? nil : graph.islandLanding(forPlot: plot)),
        access != nil || patrolStops[plot].map({ $0 != door }) == true else { return .noRoute }
    func matches(_ current: Job) -> Bool { if case let .dispatched(p, _) = current { access != nil && p == plot } else { current == job } }
    if crewWalkers.contains(id), let a = agents[id], matches(a.job) { let held = !a.free || a.moving
      if !held, a.node == door, access != nil || a.tripIndex > 1 { return .arrived }
      return access == nil || held || a.deferred != nil ? .walking : .noRoute }
    guard let i = access == nil ? door : access.flatMap(curb) else { return .noRoute }
    return stageParty(id, own, date, job, i, access.flatMap { checked($0, i) }) ? .walking : .noRoute }
  private func stageParty(_ id: String, _ own: Bool, _ date: Date, _ job: Job, _ i: Int, _ start: (CGPoint, CGFloat)? = nil) -> Bool {
    activityIDs.remove(id)
    crewWalkers.insert(id)
    (agents[id], firstWalkStep[id], crewRosterChanged) = (nil, date, true)
    assign(id, own ? .own : .researcher, cityStableByteHash(id) & 7, job, i, start)
    return agents[id]?.moving == true || agents[id]?.deferred != nil }
  func retainParties(_ live: Set<String>) { for id in crewWalkers where !live.contains(id) { (firstWalkStep[id], agents[id], crewRosterChanged) = (nil, nil, true) }
    crewWalkers = live
    if crewRosterChanged { refresh() }
    crewRosterChanged = false }
  private func origin(_ a: Agent, other: Bool = false) -> Int? { guard a.moving else { return a.node }
    let p = a.route[a.edge], q = a.route[a.edge + 1], near = a.distance < (p.station + q.station) / 2
    let first = (near ? p.node ?? q.node : q.node ?? p.node) ?? a.node
    let second = (near ? q.node ?? p.node : p.node ?? q.node) ?? a.node
    let blocked = graph.hasClosures && first.map { !graph.permits(a.point, nodePoint($0), exiting: true) } == true
    return other != blocked ? second : first }
  private func clear(_ p: Node, _ q: Node) -> Bool { hazards.canTraverse(from: p.point, to: q.point) }
  private func healthy(_ n: Node) -> Bool { guard n.kind == .doorway, let p = n.plotID, plotByID[p]?.built == true else { return false }
    return drivers.ruinTiers[p] == nil && !drivers.drainedPlotIDs.contains(p) }
  private func route(_ a: Agent, goal: Int? = nil, nearby: Bool = false, owner: Int? = nil) -> [Int]? { let foot = a.point, primary = origin(a)
    if let goal, hazards.isEmpty, !graph.hasClosures { return primary.flatMap { graph.path(from: $0, to: goal) } }
    func search(_ i: Int) -> [Int]? { let start = nodePoint(i)
      guard graph.permits(foot, start, exiting: true) else { return nil }
      guard hazards.canTraverse(from: foot, to: start) else { return nil }
      if let goal { return graph.path(from: i, to: goal, allowingEdge: hazards.isEmpty ? nil : clear) }
      if let owner, !nearby || i == primary, nearby ? hazards.isRefuge(nodePoint(owner), from: foot) : hazards.threat(at: nodePoint(owner)) == nil,
         let path = graph.path(from: i, to: owner, allowingEdge: clear) { return path }
      func refuge(_ n: Node) -> Bool { hazards.isRefuge(n.point, from: foot) && [.sidewalk, .park, .apron, .doorway].contains(n.kind) }
      func local() -> [Int]? { graph.pathToRefuge(from: i, allowingEdge: { $1.point.cityDistance(foot) < 18 && self.clear($0, $1) }) {
        refuge($0) && $0.point.cityDistance(foot) > 1 } }
      if nearby { return local() }
      if let w = conditions.sanctuary, foot.cityDistance(w.center) <= w.radius + 14,
         let path = graph.pathToRefuge(from: i, allowingEdge: clear, reaching: { refuge($0) && w.center.cityDistance($0.point) <= w.radius }) { return path }
      return graph.pathToRefuge(from: i, allowingEdge: clear) { refuge($0) && self.healthy($0) } ?? local() }
    if let path = primary.flatMap(search) { return path }
    let alt = origin(a, other: true)
    return alt == primary ? nil : alt.flatMap(search) }
  private func install(_ a: Agent, _ path: [Int], _ arrival: Arrival, _ end: CGPoint? = nil) { var points: [Waypoint] = []
    points.reserveCapacity(path.count + 2)
    if nodePoint(path[0]).cityDistance(a.point) > 1e-6 { points.append((a.point, a.z, nil, 0)) }
    for i in path { let n = graph.nodes[i], last = points.last, distance = last.map { $0.station + $0.point.cityDistance(n.point) } ?? 0
      points.append((n.point, n.z, i, distance)) }
    if let end, let last = points.last, end.cityDistance(last.point) > 1e-6 { let z = CityBridge.gradeBounds.contains(end) ? CityBridge.shared.surfaceZ(at: end) : last.z
      points.append((end, z, nil, last.station + end.cityDistance(last.point))) }
    (a.goal, a.arrival, a.route, a.edge, a.next, a.waiting, a.distance) = (path.last, arrival, points, 0, 0, false, 0)
    guard (points.last?.station ?? 0) > 1e-6 else { return arrive(a) }
    (a.crossings, a.node) = (traffic.walkCrossings(along: points.lazy.map(\.point)), path.first)
    a.pose = .init(reason: a.pose.reason, state: .walk, dwell: 0)
    sample(a) }
  private func go(_ a: Agent, _ goal: Int?, _ reason: String, _ dwell: Double = .infinity, _ state: AgentState = .idle,
          _ rest: String? = nil, plot: String? = nil, emote: String? = nil, partner: String? = nil, end: CGPoint? = nil) { guard let goal else { return hold(a) }
    a.plotID = plot
    let pose = Arrival(reason: rest ?? reason, state: state, dwell: dwell, emote: emote, partner: partner)
    send(a, .init(goal: goal, reason: reason, arrival: pose, end: end)) }
  private func send(_ a: Agent, _ trip: Trip, rerouting: Bool = false) {
    a.deferred = trip
    guard a.free else { return }
    if !rerouting && !hazards.isEmpty && crossing(a) { (a.review, reviewCrossings) = (true, true) }
    else if plan(a, trip) { a.deferred = nil }
    else if !hazards.isEmpty || graph.hasClosures { hold(a, .infinity, waiting: true) }
    else { (a.deferred, a.pose.reason) = (nil, trip.reason); hold(a) } }
  private func plan(_ a: Agent, _ trip: Trip) -> Bool { let end = nodePoint(trip.goal)
    guard hazards.threat(at: trip.end ?? end) == nil, trip.end.map({
      graph.permits(end, $0) && hazards.canTraverse(from: end, to: $0)
    }) != false, a.infection == nil, let path = route(a, goal: trip.goal) else { return false }
    a.pose.reason = trip.reason
    install(a, path, trip.arrival, trip.end)
    return true }
  private func current(_ a: Agent) -> Trip? { guard let end = a.route.last, let goal = a.goal else { return nil }
    return .init(goal: goal, reason: a.pose.reason, arrival: a.arrival, end: end.node == nil ? end.point : nil) }
  private func hold(_ a: Agent, _ dwell: Double = 2, waiting: Bool = false) {
    let reason = waiting ? a.shelter?.threat.reason ?? "Waiting for a clear sidewalk" : a.pose.reason
    (a.node, a.route, a.pose, a.speed) = (origin(a), [], .init(reason: reason, dwell: dwell), waiting ? 0 : a.speed) }
  private func crossing(_ a: Agent) -> Bool { a.moving && !a.waiting && traffic.crosswalks.contains { $0.band.contains(a.point) } }
  private func allowsRemaining(_ a: Agent, _ allows: (CGPoint, CGPoint) -> Bool) -> Bool { var p = a.point
    for q in a.route.dropFirst(a.edge + 1) { guard allows(p, q.point) else { return false }
      p = q.point }
    return true }
  private func clear(_ a: Agent) -> Bool {
    allowsRemaining(a, { hazards.canTraverse(from: $0, to: $1) }) && hazards.threat(at: a.route.last?.point ?? a.point) == nil }
  private func reviewHazards(_ changed: Bool) { guard changed || reviewCrossings else { return }
    reviewCrossings = false
    for a in roster where !a.aboard && !a.danger && (changed || a.review) { a.review = crossing(a)
      if a.review { reviewCrossings = true } else if let threat = hazards.threat(at: a.point) { guard a.shelter == nil || !a.moving || !clear(a) else { continue }
        if a.shelter == nil, a.deferred == nil { a.deferred = current(a) }
        (a.shelter, a.alarm, a.cheer) = ((threat, a.point), stepDate + 5, nil)
        if let path = route(a, nearby: true, owner: handlerGoal(a)) { a.pose.reason = threat.reason
          install(a, path, .init(reason: threat.reason))
        } else { hold(a, .infinity, waiting: true) }
      } else if let s = a.shelter { if !hazards.affects(s.point, threat: s.threat) || (a.moving && !clear(a)) { (a.shelter, a.alarm) = (nil, nil)
          if let trip = a.deferred { send(a, trip) } else { begin(a) } }
      } else if let trip = a.deferred ?? (hazards.isEmpty || clear(a) ? nil : current(a)) { send(a, trip) } }
  }
  private func nearKing(_ a: Agent) -> Bool { hazards.king.map { a.point.cityDistance($0.center) <= $0.radius + 3.5 } == true }
  private func warded(_ p: CGPoint) -> Bool { conditions.sanctuary.map { p.cityDistance($0.center) <= $0.radius } == true }
  private func lampCell(_ p: CGPoint) -> (Int, Int) { (Int(floor(p.x / 4)), Int(floor(p.y / 4))) }
  private func cell(_ x: Int, _ y: Int) -> Int { x &* 73_856_093 ^ y &* 19_349_663 }
  private func protected(_ p: CGPoint) -> Bool { if warded(p) { return true }
    let (i, j) = lampCell(p)
    for x in i-1...i+1 { for y in j-1...j+1 where warmLamps[cell(x, y)]?.contains(where: { $0.cityDistance(p) <= CityFantasyLayout.lampKeepAway }) == true { return true } }
    return false }
  private func nearest(_ radius: CGFloat, _ score: (Agent, CGFloat) -> CGFloat?) -> Agent? { var best: Agent?, limit = radius
    for a in roster { if let d = score(a, limit), d < limit, !crossing(a) { (best, limit) = (a, d) } }
    return best }
  private func interrupt(_ a: Agent, preserve: Bool = true) { if preserve, a.deferred == nil, a.activity == nil || a.closing != nil { a.deferred = current(a) }
    hold(a, .infinity)
    (a.shelter, a.speed, a.cheer, a.leap, a.alarm) = (nil, 0, nil, nil, nil) }
  private func resume(_ a: Agent) { let trip = a.deferred
    (a.evacuation, a.refuge, a.deferred, a.incidentAlarm) = (nil, nil, nil, nil)
    if let trip { send(a, trip) } else { begin(a) } }
  private static let courtLanes = [-17, -8, 8, 17]
  private func replaceCourtiers(_ previous: CityCarcosaCourt?, with court: CityCarcosaCourt?) {
    for (i, lane) in Self.courtLanes.enumerated() {
      if let previous { agents.removeValue(forKey: "carcosa-\(previous.plotID)-\(i)") }
      guard let court else { continue }
      // These survivors start on the courtyard itself; an island in the canyon has no walkable shore link.
      let id = "carcosa-\(court.plotID)-\(i)", role: AgentArchetype = i == 0 ? .scholar : i == 3 ? .worker : .visitor
      let a = Agent(id, role, i, .courtier(i), false)
      let still = drivers.reduceMotion
      (a.point, a.z, a.plotID) = (court.point(still ? 12 + 2 * (i & 1) : 35, lane), still ? court.paving : court.floor, court.plotID)
      a.heading = a.facing(court.throne)
      a.pose = .init(reason: "Drawn across the ruined courtyard", state: still ? .carcosaTrance : .wait, dwell: still ? 0.8 : 0.1 + Double(i) * 0.44)
      if still { a.infection = .init(origin: court.plotID, began: stepDate - 1, strain: .pallid, nextRoute: .distantFuture)
        a.tripIndex = 2 }
      agents[id] = a }
    refresh() }
  private func courtProcession(_ a: Agent, _ i: Int, leg: Int) {
    guard let court = hazards.king?.court else { return hold(a, .infinity) }
    if leg == 1 { a.infection = .init(origin: court.plotID, began: stepDate, strain: .pallid, nextRoute: .distantFuture)
      a.pose.dwell = 0.58; return }
    let draw = leg == 0, lane = Self.courtLanes[i], beat = (leg + 3) % 5, bow = beat == 0
    let x = draw ? 23 : bow ? 11 + 2 * (i & 1) : beat == 1 || beat == 4 ? 21 : 35
    let y = lane + (draw ? 0 : beat == 2 ? 3 : beat == 3 ? -3 : 0)
    a.pose.state = draw ? .walk : .shamblePallid
    a.arrival = draw ? .init(reason: "Drawn to the footlights", state: .wait, dwell: 0) :
      .init(state: bow ? .carcosaTrance : .shamblePallid, dwell: bow ? 1.1 + Double(i) * 0.13 : (beat == 3 ? 0.53 : 0.16))
    (a.edge, a.next, a.distance, a.waiting) = (0, 0, 0, false)
    a.route.append((a.point, a.z, nil, 0))
    func waypoint(_ x: Int, _ y: Int) {
      let p = court.point(x, y), previous = a.route[a.route.count - 1]
      a.route.append((p, court.floor + CityVoxelEldritch.theaterRise(at: x), nil, previous.station + previous.point.cityDistance(p)))
    }
    if a.z == court.floor && x < 29 { waypoint(33, lane); waypoint(30, lane); waypoint(28, lane) }
    if a.z > court.floor && x > 33 { waypoint(28, y); waypoint(30, y); waypoint(33, y) }
    waypoint(x, y)
    sample(a) }
  private func infect(_ a: Agent, _ origin: String, _ strain: CityMutationStrain) {
    interrupt(a)
    (a.evacuation, a.refuge, a.incidentAlarm) = (nil, nil, nil)
    a.infection = .init(origin: origin, began: stepDate, strain: strain, nextRoute: stepDate + 0.58) }
  static func zombieTarget(from p: CGPoint, citizens: [CityAgentFrame], cars: CityVehicleFrame, field: WorldField) -> (id: String, point: CGPoint)? {
    var best: (String, CGPoint)?, reach: CGFloat = 16
    func consider(_ id: String, _ q: CGPoint, car: CityVehicle? = nil) {
      let d = p.cityDistance(q)
      guard d < reach else { return }
      let n = max(1, Int(ceil(d * 2)))
      for k in 0...n { let t = CGFloat(k) / CGFloat(n)
        guard let j = field.index(.init(x: p.x + (q.x - p.x) * t, y: p.y + (q.y - p.y) * t)),
              field.infection[j] > 0, !field.blocksDriving(j), field.flags[j] & (WorldField.walkable | WorldField.road) != 0 else { return } }
      reach = d
      if let box = car?.groundFootprint.cityInset(-0.25) {
        best = (id, .init(x: min(box.maxX, max(box.minX, p.x)), y: min(box.maxY, max(box.minY, p.y))))
      } else { best = (id, q) } }
    for b in citizens where b.state == .sprintPanic { consider(b.id, .init(x: b.x, y: b.y)) }
    func scan(_ vehicles: [CityVehicle]) { for v in vehicles where v.response == nil && (v.braking || v.parked) { consider(v.id, v.worldPosition, car: v) } }
    scan(cars.ambient); scan(cars.queue)
    for group in cars.commuteByPlotID.values { scan(group) }
    return best }
  private func chase(_ cars: CityVehicleFrame, _ world: WorldSnapshot) -> Bool { var changed = false
    for a in roster {
      guard var i = a.infection, i.strain == .outbreak, stepDate >= i.nextRoute else { continue }
      if a.moving || a.pose.dwell.isFinite { hold(a, .infinity); changed = true }
      if i.target != nil { changed = true }
      (i.target, i.nextRoute) = (nil, stepDate + 0.25)
      defer { a.infection = i }
      guard let (id, q) = Self.zombieTarget(from: a.point, citizens: frames, cars: cars, field: world.field),
            graph.permits(a.point, q), !protected(q), hazards.canTraverse(from: a.point, to: q) else { continue }
      changed = true
      let d = a.point.cityDistance(q)
      i.target = id
      if d <= 1.05, let b = agents[id], b.infection == nil, let zone = world.containments[i.origin],
         roster.count(where: { $0.infection?.origin == i.origin }) < zone.hordeSize { infect(b, i.origin, .outbreak) }
      else if d > 0.05 {
        (a.edge, a.distance, a.crossings, a.next, a.waiting) = (0, 0, [], 0, false)
        (a.goal, a.arrival, a.heading) = (curb(q), .init(), a.facing(q))
        a.route = [(a.point, a.z, a.node, 0), (q, layout.podiumContains(q) ? CityScale.plotSlabHeight : 0, a.goal, d)] } }
    return changed }
  private func reviewPopulation(_ changed: Bool) { guard changed || conditions.outbreak || conditions.evacuating || !hazards.isEmpty || !incidentAlarms.isEmpty else { return }
    if changed {
      warmLamps.removeAll(keepingCapacity: true)
      if conditions.outbreak { for p in lamps where !lampPower.lampOut(p) { let (x, y) = lampCell(p)
          warmLamps[cell(x, y), default: []].append(p) } } }
    let king = hazards.king, abyss = hazards.abyssEdge != nil
    var zombies: [Agent] = [], abyssals = 0
    for a in roster { guard let i = a.infection, i.strain != .pallid else { continue }
      let active = i.strain == .abyssal ? abyss : (conditions.world?.containments[i.origin]?.hordeSize ?? 0) > 0
      guard active && !warded(a.point) else { (a.infection, a.cured) = (nil, stepDate); resume(a); continue }
      zombies.append(a)
      if i.strain == .abyssal { abyssals += 1 } }
    func victim(_ a: Agent) -> Bool { a.infection == nil && !a.dog && !a.aboard && !a.courtier && !a.indoors && abs(a.z) < 1.8 &&
      stepDate.timeIntervalSince(a.cured ?? .distantPast) > 4 && !warded(a.point) }
    if let edge = hazards.abyssEdge { while abyssals < 4 {
      guard let a = nearest(24, { a, _ in
        guard victim(a), hazards.affects(a.point, threat: .lagoon) else { return nil }
        return min(a.point.cityDistance(edge), hazards.river.map { a.point.cityDistance($0) } ?? .infinity) + (a.seed & 3 == 1 ? 0 : 3)
      }) else { break }
      infect(a, "Abyss", .abyssal)
      abyssals += 1; zombies.append(a) } }
    if let world = conditions.world, conditions.outbreak {
      for (id, zone) in world.containments.sorted(by: { $0.key < $1.key }) where zombies.count - abyssals < 12 {
        guard let box = plotByID[id]?.bounds, zombies.count(where: { $0.infection?.origin == id }) < zone.hordeSize,
              let a = nearest(8, { a, _ in
                guard victim(a), let cell = world.field.index(a.point), world.field.infection[cell] > 0,
                      !world.field.blocksDriving(cell), !protected(a.point) else { return nil }
                return box.cityDistance(to: a.point)
              }) else { continue }
        infect(a, id, .outbreak)
        zombies.append(a) } }
    func alert(_ a: Agent, _ incident: IncidentAlarm?) -> Evacuation? {
      if conditions.evacuating { return .global }
      if king != nil, a.evacuation == .king || nearKing(a) { return .king }
      if let incident { return incident.warning }
      if hazards.thermal != nil, a.evacuation == .thermal || hazards.affects(a.point, threat: .thermal) { return .thermal }
      if !hazards.impacts.isEmpty, a.evacuation == .meteor || hazards.affects(a.point, threat: .impact) { return .meteor }
      if abyss, a.evacuation == .abyss || hazards.affects(a.point, threat: .lagoon) { return .abyss }
      if !zombies.isEmpty, a.evacuation == .shambler, a.moving || a.indoors { return .shambler }
      return zombies.contains { $0.point.cityDistance(a.point) < 4.2 } ? .shambler : nil
    }
    for dog in [false, true] { for a in dog ? pets : roster where (dog || (!a.dog && !a.aboard && !a.courtier && a.infection == nil)) && !crossing(a) {
        let owner = handler(a)
        let alarm = owner?.incidentAlarm ?? a.incidentAlarm.flatMap { incidentAlarms.contains($0) ? $0 : nil }
          ?? incidentAlarms.first { a.point.cityDistance($0.point) < $0.radius }
        guard let warning = owner?.evacuation ?? alert(a, alarm) else { if a.evacuation != nil { resume(a) }
          continue }
        let incident = alarm.flatMap { $0.warning == warning ? $0 : nil }
        let new = a.evacuation != warning || a.incidentAlarm != incident, refresh = new || changed, goal = owner.flatMap { $0.refuge ?? (a.moving && !refresh ? a.refuge : origin($0)) }
        if !refresh && (goal == nil || goal == a.refuge) { continue }
        if a.indoors, let i = a.refuge, healthy(graph.nodes[i]) { continue }
        let path = (goal == nil ? incident.flatMap { escape(a, $0) } : nil) ?? route(a, owner: goal)
        if new { interrupt(a) }
        (a.evacuation, a.refuge, a.incidentAlarm) = (warning, path?.last, incident)
        if let path, let i = path.last {
          let inside = healthy(graph.nodes[i]), reason = inside ? "Sheltering indoors" : warded(nodePoint(i)) ? "Sheltering beside the Golem’s runestones" : "Taking cover away from danger"
          a.pose.reason = warning.rawValue
          install(a, path, .init(reason: reason, state: inside ? .wait : .cower))
          if a.moving { a.speed = speed(a) }
        } else { interrupt(a, preserve: false) } }
  } }
  private var rush: Bool { drivers.pendingGPU + drivers.pendingCPU > 0 }
  private func alarm(_ a: Agent, _ date: Date) -> Bool { (a.shelter != nil && a.moving) || date <= (a.alarm ?? .distantPast) }
  private func speed(_ a: Agent) -> CGFloat {
    if a.courtier { return a.infection == nil ? 3.4 : 0.78 + 0.23 * sin(a.distance * 12 + CGFloat(a.seed & 7)) }
    if a.infection != nil { return CityFantasyLayout.shambleSpeed * 2.35 }
    if a.evacuation != nil { return a.dog ? 5.2 : 4.7 }
    if a.dog { return stepDate <= (a.alarm ?? .distantPast) ? 4.6 : 2.15 }
    let base: CGFloat = switch a.job { case .jog: 3.4
    case .dispatched: 2.9
    case .promenade(.street, _): 1.9
    default: a.role == .worker ? 2.4 : a.role == .courier ? (rush ? 3.2 : 2.5) : 2.25 }
    return base * drivers.pedestrianHurryFactor * (alarm(a, stepDate) ? 1.7 : workPace(a)) }
  private func workPace(_ a: Agent) -> Double {
    guard !a.danger, a.managed || crewWalkers.contains(a.id) || a.role == .worker, let plot = a.plotID else { return 1 }
    return drivers.workerPace[plot] ?? 1 }
  private func celebrating(_ a: Agent, _ date: Date) -> Bool {
    drivers.celebrations.contains { (0...3.5).contains(date.timeIntervalSince($0.value)) && (plotByID[$0.key]?.bounds.cityDistance(to: a.point) ?? 7) <= 6 } }
  private func saucer(_ a: Agent) -> CGPoint? {
    !a.aboard && !a.indoors && hazards.threat(at: a.point) == nil && ufoNotice?.contains(a.point) == true && !crossing(a) ? ufoNotice?.center : nil }
  private func golem(_ a: Agent) -> CGPoint? {
    a.available && !crossing(a) && a.closing == nil && !crewWalkers.contains(a.id) && a.activity?.kind != .scaffold
      ? golemWatch.flatMap { a.point.cityDistance($0) < 15 ? $0 : nil } : nil }
  private func paused(_ a: Agent) -> Bool { if drivers.reduceMotion && !crewWalkers.contains(a.id) { return true }
    if a.danger || a.closing != nil { return false }
    return (golem(a) != nil || saucer(a) != nil || a.dog && stepDate <= (a.leap ?? .distantPast))
      || (a.shelter == nil && (stepDate <= (a.cheer ?? .distantPast) || celebrating(a, stepDate))) }
  private func integrate(_ a: Agent, _ dt: Double) { var left = dt
    for _ in 0..<64 { guard left > 1e-7 else { break }
      if let last = a.route.last {
        let walk = traffic.walk(a.crossings, next: &a.next, travelled: &a.distance, length: last.station, speed: speed(a), time: left, endingAt: stepDate)
        (a.waiting, left) = (walk.waiting, walk.leftover)
        guard left > 0 else { return sample(a) }
        arrive(a)
      } else if dt > 30 { if a.pose.dwell.isFinite { a.pose.dwell = Double(a.seed & 255) / 256 }
        return
      } else if a.pose.dwell > left { (a.pose.dwell, left) = (a.pose.dwell - left, 0) } else { (left, a.pose.dwell) = (left - max(0, a.pose.dwell), 0)
        begin(a) } }
    if a.moving { sample(a) } }
  private func sample(_ a: Agent) { while a.edge + 2 < a.route.count, a.distance > a.route[a.edge+1].station { a.edge += 1 }
    let p = a.route[a.edge], q = a.route[a.edge+1], length = q.station - p.station
    let dx = q.point.x - p.point.x, dy = q.point.y - p.point.y, t = length > 1e-6 ? min(1, (a.distance - p.station) / length) : 0
    let point = CGPoint(x: p.point.x + dx * t, y: p.point.y + dy * t), grade = CityBridge.shared.surfaceZ(at: point)
    (a.point, a.z) = (point, grade > 0 ? grade : p.z + (q.z - p.z) * t)
    if length > 0.001 { a.heading = .from(dx: dx, dy: dy) } }
  private func arrive(_ a: Agent) { if let end = a.route.last { (a.point, a.z) = (end.point, end.z) }
    (a.node, a.waiting, a.crossings, a.route, a.pose) = (a.goal, false, [], [], a.arrival)
    guard a.pose.state == .sit, let i = a.node else { return }
    let axis = CityVoxelWaterfront.axisY
    if i == graph.waterfront[.bench] { a.heading = .from(dx: axis.dx, dy: axis.dy) } else if let b = benches[i] { a.heading = a.facing(b) } }
  private func label(_ p: String) -> String { plotByID[p]?.label ?? p }
  private func unit(_ key: String) -> Double { Double(cityStableByteHash(key) & 65535) / 65535 }
  private func courier(_ a: Agent, _ i: Int, _ returning: Bool) { let round = a.tripIndex / 2, even = round.isMultiple(of: 2)
    if !returning, !deliveryPlots.isEmpty { let n = even && priorityCount > 0 ? priorityCount : deliveryPlots.count
      let fresh = deliveryPlots.first { (drivers.arrivals[$0] ?? .distantPast) > (a.latest ?? .distantPast) }
      let p = fresh ?? deliveryPlots[(i + round / 2 + (even ? 0 : 1)) % n]
      if let door = graph.doorway(forPlot: p) { if let fresh { a.latest = drivers.arrivals[fresh] }
        return go(a, door, "Delivering batch → \(label(p))", 2 + unit(a.id) * 0.9, .idle, "Delivering at \(label(p))", plot: p) } }
    var home = stopOn(worksStops, i + round)
    if deliveryPlots.isEmpty, let n = origin(a), n == home { home = worksStops.first { $0 != n } ?? graph.neighbors[n].first ?? n }
    go(a, home, "Picking up at Works Quarter", deliveryPlots.isEmpty ? 4 : 1.6) }
  private func begin(_ a: Agent) { let leg = a.tripIndex, first = leg == 0, even = leg.isMultiple(of: 2)
    (a.studying, a.spill, a.tripIndex) = (false, nil, leg + 1)
    switch a.job {
    case let .courtier(i): courtProcession(a, i, leg: leg)
    case .activity:
      guard let p = a.activity, let i = a.home else { return hold(a, a.activity == nil ? 2 : .infinity) }
      go(a, i, p.reason, .infinity, p.state, plot: p.plotID, end: p.point)
    case let .deployedRepair(p):
      guard let i = origin(a) else { return hold(a) }
      var goal = graph.doorway(forPlot: p)
      if drivers.ruinTiers[p]?.dark == true, let box = plotByID[p]?.bounds { goal = graph.pathToRefuge(from: i, allowingEdge: clear) {
          [.sidewalk, .apron].contains($0.kind) && box.cityDistance(to: $0.point) <= 4.5 && self.hazards.threat(at: $0.point) == nil
        }?.last }
      go(a, goal ?? i, "Repairing \(label(p))", .infinity, .workRepair, plot: p, emote: "emote.spark")
    case let .hub(i): go(a, stopOn(worksStops, i), "Returning to Works Quarter", .infinity, .idle, "On standby at Works Quarter")
    case let .courier(i): courier(a, i, a.plotID != nil)
    case let .crewBreak(p):
      let text = first ? "Taking a walk outside \(label(p))" : "Returning to work at \(label(p))"
      go(a, first ? patrolStops[p] : graph.doorway(forPlot: p), text, first ? 5 : .infinity, plot: p)
    case let .crewExit(p, target, access):
      go(a, target, "Walking to the parked car from \(label(p))", .infinity, .wait, plot: p, end: checked(access, target)?.0)
    case let .dispatched(p, job):
      let name = job.hasPrefix("memory:") ? label(p) : "\(label(p)) · \(job)"
      go(a, graph.doorway(forPlot: p) ?? graph.islandLanding(forPlot: p), "Walking to \(name)", .infinity, .work, "Starting work at \(name)", plot: p, emote: "emote.spark")
    case let .portVisitor(i):
      let port = graph.waterfront
      if portDiverted, let gate = port[.entrance] { go(a, gate, "Keeping clear of the diverted ferry", 3, .wait) }
      else if i == 0 && even { go(a, port[.bench], "Walking the quay", 8, .sit, "Sitting on the quay bench") }
      else if i == 0 { go(a, port[.ticketBooth], "Walking to the ferry ticket booth", 3, .idle, "Checking the ferry timetable") }
      else if even { go(a, port[.waiting], "Walking down to the landing", portDocked ? 3 : .infinity, .wait, portDocked ? "Watching the ferry unload" : "Waiting for the ferry") }
      else { go(a, port[.entrance], "Strolling back up the quay", 5) }
    case let .ferryArrival(p):
      if first, let door = graph.doorway(forPlot: p) { go(a, door, "Disembarking from the ferry", 3, .idle, "Arrived by ferry at \(label(p))", plot: p) }
      else { (a.job, a.pose.dwell) = (.promenade(.plaza, 0), .infinity) }
    case let .social(friend, i):
      let n = seat(i, a.role), pair = chatPairs[i]
      if even { go(a, n, "Meeting a friend", 9, .chat, i == 0 ? "Chatting by the benches" : "Catching up in the plaza", partner: friend) } else {
        let next = graph.neighbors[n].first { $0 != pair.0 && $0 != pair.1 && nodePoint(n).cityDistance(nodePoint($0)) < 3.5 }
        go(a, next ?? n, "Taking a coffee break", 6, .sit, emote: "emote.coffee") }
    case let .promenade(c, i):
      guard let n = origin(a) else { return hold(a) }
      let pool = c == .plaza ? strollIDs : c == .street ? streetIDs : c == .park ? petNodes : wanderIDs
      let salt = "\(a.id)#\(a.tripIndex)#\(i)", seed = unit(salt), start = (cityStableByteHash(salt) & Int.max) % max(1, pool.count)
      let goal = (0..<min(8, pool.count)).lazy.map { pool[(start + $0) % pool.count] }.first { $0 != n } ?? graph.neighbors[n].first
      let sit = !a.dog && goal.flatMap { benches[$0] } != nil
      let dwell = a.dog ? 0.7 + seed * 0.8 : sit ? 3 + seed * 3 : a.role == .visitor ? 1.1 + seed * 1.4 : 2.2 + seed * 3.2
      go(a, goal, c.rawValue, dwell, sit ? .sit : .idle)
    case let .jog(c, i):
      let loop = graph.campLoops[c], n = loop.count, offset = i * n / 2 + (i == 0 ? leg + 1 : -leg - 1)
      go(a, loop[(offset % n + n) % n], "Jogging around the campground", 0, .walk) } }
  private func publish(_ date: Date) { frames.removeAll(keepingCapacity: true)
    frames.reserveCapacity(roster.count)
    for a in roster { let rebirth = golem(a), focus = a.courtier && !a.moving ? hazards.king?.court.throne : a.danger ? nil : rebirth ?? saucer(a)
      let home = a.atHome, activity = home && a.free && a.closing == nil && rebirth == nil ? a.activity : nil
      let friend = a.pose.state == .chat ? a.pose.partner.flatMap { agents[$0] } : nil, talking = friend?.pose.state == .chat
      if talking, let b = friend { a.heading = a.point.cityDistance(b.point) > 0.05 ? a.facing(b.point) : a.role == .scholar ? .nw : .se }
      let heading = focus.map(a.facing) ?? a.heading, (state, emote, partner, reason) = presentation(a, date, home, focus != nil, talking)
      let walking = state == .walk || state == .hurry || state == .umbrellaWalk, effect: CityAgentEffect?
      if state == .mutateBurst, let i = a.infection { effect = .mutation(progress: max(0, date.timeIntervalSince(i.began)) / 0.58, strain: i.strain) }
      else if let age = a.cured.map(date.timeIntervalSince), (0..<1.15).contains(age) { effect = .restoration(progress: age / 1.15) } else { effect = nil }
      let lit = (a.role == .own && a.plotID != nil) || (a.role == .courier && a.seed & 1 == 0)
      frames.append(.init(id: a.id, archetype: a.role, state: state, heading: heading, x: a.point.x, y: a.point.y, z: a.z,
        accentHue: a.hue, appearanceSeed: a.seed, reasonText: reason ?? a.pose.reason, carriesLantern: walking && !a.danger && lit,
        emote: emote, plotID: a.plotID, animationPhase: Double(a.seed & 0x3FFF) / 48, speed: drivers.reduceMotion || rebirth != nil ? 0 : a.speed,
        partnerID: partner ?? activity?.partnerID, seatedCamper: activity?.kind == .worksQueue && activity?.state == .sit,
        pendingJobID: a.activity?.jobID, effect: effect, activity: activity?.kind,
        angle: (a.courtier ? focus.map { CityVehicleHeading(direction: .init(dx: $0.x - a.point.x, dy: $0.y - a.point.y)).angle } : nil) ?? activity?.angle,
        opacity: effect != nil ? 1 : activity?.opacity ?? 1,
        shelteredIndoors: a.indoors || a.closing != nil && !a.moving, afloat: a.activity?.afloat == true && !a.moving, scaffoldLift: activity?.scaffoldLift,
        workPace: workPace(a), strain: a.infection?.strain)) } }
  private func presentation(_ a: Agent, _ date: Date, _ home: Bool, _ watching: Bool, _ talking: Bool) -> (AgentState, String?, String?, String?) {
    let alarmIcon = "emote.alarm", heart = "emote.heart", p = a.pose
    if let i = a.infection {
      let burst = date.timeIntervalSince(i.began) < 0.58
      let text = switch i.strain { case .abyssal: "Abyssal shambler"; case .pallid: "Pallid-masked actor"; case .outbreak: "Shambler · \(label(i.origin))" }
      if i.strain == .pallid && p.state == .carcosaTrance { return (.carcosaTrance, nil, nil, "Bowing to the Yellow Sign") }
      return (burst ? .mutateBurst : i.strain == .pallid ? .shamblePallid : .shambleZombie, nil, i.target, text)
    }
    if a.courtier { return (p.state, a.moving ? "emote.wonder" : nil, nil, p.reason) }
    if let e = a.evacuation { if a.indoors { return (.wait, nil, nil, "Sheltering indoors") }
      if a.dog { return (.barkCorgi, alarmIcon, a.ownerID, "Barking and staying with their owner") }
      if a.moving { return (a.waiting || drivers.reduceMotion ? .cower : .sprintPanic, alarmIcon, nil, e.rawValue) }
      return (.cower, alarmIcon, nil, a.refuge == nil ? "Cowering without a clear route" : p.reason) }
    if !a.aboard { if a.jogger && !drivers.campJoggersActive { return (.idle, nil, nil, "Pausing the campground jog") }
      if watching { return (a.dog ? .sit : .idle, "emote.wonder", nil, golem(a) != nil ? "Watching the Golem rise" : "Watching the lease tractor beam") }
      if a.closing != nil { return (a.moving && !a.waiting ? .walk : .wait, nil, nil, nil) }
      if !drivers.reduceMotion && alarm(a, date) { return (a.dog ? .barkCorgi : a.moving && !a.waiting ? .hurry : .idle, alarmIcon, a.dog ? a.ownerID : nil, nil) }
      if a.dog && date <= (a.leap ?? .distantPast) { return (.cheer, heart, nil, "Leaping for joy") }
      if date <= (a.cheer ?? .distantPast) { return (.cheer, heart, nil, "Cheering") }
      if celebrating(a, date) { return (.cheer, a.seed & 1 == 0 ? heart : "emote.spark", nil, "Celebrating a finished job") } }
    if home || a.aboard, let c = a.activity { return (c.state, c.emote, c.partnerID, c.reason) }
    if a.moving { if drivers.reduceMotion { return (.idle, p.emote, nil, nil) }
      if a.waiting { return (.idle, nil, nil, "Waiting for the walk signal") }
      if drivers.pedestrianUmbrellas { return (a.role == .worker || a.role == .courier ? .hurry : a.dog ? .walk : .umbrellaWalk, p.emote, nil, nil) }
      switch a.job {
      case .dispatched, .ferryArrival, .jog: return (.hurry, p.emote, nil, nil)
      default: if a.role == .courier && rush { return (.hurry, p.emote, nil, nil) } }
    }
    if talking { return (.chat, a.role == .scholar ? heart : "emote.coffee", p.partner, nil) }
    if p.state == .chat, p.partner != nil { return (.idle, nil, nil, "Waiting for a friend") }
    return (p.state, p.emote, nil, nil) } }
struct Crew: Equatable, Sendable { let jobID: String, allocations: [Allocation], members: [String], own: Bool }
enum CitizenLocation: Equatable, Sendable {
  case queued(String), travelling(String), walking(String), working(RoomID), cafe(String), repairing(String), sheltered(String), departing }
final class CrewLedger { private typealias Places = [String: CitizenLocation]
  private typealias Party = (plot: String, members: [String], guides: Int)
  private typealias Break = (plot: String, member: String, phase: Double, interval: Double)
  private struct Landing { let dropoff: CityVehicleSystem.Dropoff
    var arrived = Set<String>(), blocked = Set<String>(), complete = false }
  private struct Roster { var parties: [String: [Party]] = [:], followers: [String: ArraySlice<String>] = [:], queue: [PendingJob] = []
    var members: [String: [String]] = [:], indoor: [String: [String]] = [:], breaks: [Break] = [], operators = Set<String>(), own = Set<String>(), posts: Places = [:]
    var stalls = Set<String>() }
  private var roster = Roster(), outbound: [String: Crew] = [:], landings: [String: Landing] = [:]
  private var transit: Places = [:], duty: Places = [:], inVehicles: Places = [:], onFoot: Places = [:], onBreak: [String: String] = [:], nextBreakReview = Date.distantPast
  private weak var previousAgents: CityAgentSystem?
  private var previousClosures = 0
  private(set) var crews: [String: Crew] = [:], occupiedRooms = Set<RoomID>(), arrivals = 0, departures = 0, anonymous: [String: [String]] = [:]
  private var memoryTransit: Places = [:]
  var locations: [String: CitizenLocation] { roster.posts.merging(transit) { $1 }.merging(memoryTransit) { $1 }.merging(duty) { $1 } }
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
  private static func share(_ p: CityPlot, _ reading: Double?) -> Double {
    if p.mode == .vacant || p.mode == .unknown { return 0 }
    if let reading { return reading }
    if p.isCivic { return min(1, max(0, p.cpuFraction ?? 0)) }
    return p.node.jobs.contains(where: \.holdsAllocation) ? 0.6 : 0 }
  private func refreshPresence() {
    occupiedRooms.removeAll(keepingCapacity: true); activeCrewByPlot.removeAll(keepingCapacity: true)
    for (plot, members) in roster.members { var active = 0
      for id in members where transit[id] == nil && memoryTransit[id] == nil {
        if let place = duty[id] { if case .cafe = place { continue }; active += 1 }
        else if case let .working(room)? = roster.posts[id] { occupiedRooms.insert(room); active += 1 } }
      if active > 0 { activeCrewByPlot[plot] = active } } }
  private func schedule(_ members: [String], at p: CityPlot, incoming: Bool, own: Set<String>, date: Date) {
    for offset in stride(from: 0, to: members.count, by: 6) {
      let reusable = incoming ? nil : commuteOrders.keys.sorted().first {
        commuteOrders[$0]?.plot == p.id && commuteOrders[$0]?.leg == .arrival && shiftsByCar[$0] == nil }
      commuteSerial += 1
      let id = reusable ?? "memory:\(p.id):\(commuteSerial)", group = Array(members[offset..<min(offset + 6, members.count)])
      let paint = carColorRGB(for: p.node.jobs.first?.user ?? p.node.name)
      commuteOrders[id] = .init(plot: p.id, node: p.node.name, color: paint, leg: incoming ? .arrival : .pickup, since: date)
      shiftsByCar[id] = .init(plot: p.id, incoming: incoming, own: Set(group.filter(own.contains)), members: group) } }
  private func resizeTrips(_ r: Roster, plots: [CityPlot], changed: Set<String>, date: Date?) {
    let live = Set(plots.lazy.filter { $0.mode == .lit || $0.mode == .half || $0.isCivic && $0.mode == .vacant }.map(\.id))
    for (id, order) in commuteOrders where !live.contains(order.plot) {
      (commuteOrders[id], shiftsByCar[id]) = (nil, nil) }
    for (id, var trip) in shiftsByCar {
      trip.members.removeAll { [incoming = trip.incoming, plot = trip.plot] member in
        let assigned = r.posts[member]
        if incoming, case let .working(room)? = assigned { return room.building.plotID != plot }
        return incoming || assigned != nil }
      if trip.members.isEmpty { shiftsByCar[id] = nil
        if trip.incoming && trip.landed == nil { commuteOrders[id] = nil }
        else if !trip.incoming { commuteOrders[id]?.leg = .arrival }
      } else { shiftsByCar[id] = trip } }
    guard let date else { return }
    for p in plots where changed.contains(p.id) {
      let before = roster.indoor[p.id] ?? [], after = r.indoor[p.id] ?? []
      let priorIDs = Set(before), newIDs = Set(after)
      schedule(after.filter { !priorIDs.contains($0) }, at: p, incoming: true, own: r.own, date: date)
      schedule(before.filter { !newIDs.contains($0) && transit[$0] == nil && memoryTransit[$0] == nil },
               at: p, incoming: false, own: roster.own, date: date) } }
  private func orderedRooms(_ plans: [BuildingPlan], _ plot: String) -> [RoomID] { if let (size, rooms) = orders[plot], size.count == plans.count,
       zip(size, plans).allSatisfy({ $0 == ($1.id, $1.roomCapacity) }) { return rooms }
    let seed = UInt64(truncatingIfNeeded: cityStableByteHash(plot)), keyed = plans.lazy.filter(\.operational).flatMap { $0.rooms }.map { room -> (UInt64, RoomID) in
      var k = seed &+ (UInt64(room.id.building.slot) << 32) &+ UInt64(room.id.index)
      k = (k ^ (k >> 30)) &* 0xbf58476d1ce4e5b9
      k = (k ^ (k >> 27)) &* 0x94d049bb133111eb
      return (k ^ (k >> 31), room.id) }
    let rooms = keyed.sorted(by: <).map(\.1)
    orders[plot] = (plans.map { ($0.id, $0.roomCapacity) }, rooms)
    return rooms }
  func reconcile(scape: CityScape, plans: [String: [BuildingPlan]], pending: [PendingJob],
           identity: ClusterIdentity = ClusterIdentity(), telemetry: CityTelemetryDirectives = .empty,
           commuteAt date: Date? = nil, blockedPlots: Set<String> = []) { let bindings = scape.allocations.byJobID
    var r = Roster(), quotas: [String: [String: Int]] = [:], limits: [String: Int] = [:], next: [String: Crew] = [:]
    var measurements: [String: (fill: Double, jobs: [String])] = [:], changed = Set<String>()
    anonymous.removeAll(keepingCapacity: true); workerPace.removeAll(keepingCapacity: true)
    for p in scape.plots where !blockedPlots.contains(p.id) { let id = p.id, built = plans[id] ?? [], jobs = p.node.jobs
      let load = p.isCivic ? p.ramFraction : telemetry[id]?.vramFraction, ids = jobs.map(\.id).sorted()
      let previous = self.measurements[id].flatMap { $0.jobs == ids ? $0.fill : nil }
      let online = p.mode == .lit || p.mode == .half || p.isCivic && p.mode == .vacant
      if online, let fill = load ?? previous { measurements[id] = (fill, ids) }
      if online, let load, let previous, previous != load { changed.insert(id) }
      if let util = p.isCivic ? p.cpuFraction : telemetry[id]?.utilizationPercent.map({ $0 / 100 }), util.isFinite {
        workerPace[id] = telemetry[id]?.isStalled == true ? 0.55 : 0.65 + 0.75 * min(1, max(0, util)) }
      let ratio = Self.share(p, load ?? previous)
      func staffed(_ n: Int) -> Int { n == 0 || ratio <= 0 ? 0 : max(1, Int((Double(n) * ratio).rounded())) }
      var unknown = 0
      if p.isCivic { let used = max(0, p.node.cpu?.allocated ?? 0)
        let units = staffed(BuildingPlan.staffingCapacity(for: p, installed: built.reduce(0) { $0 + $1.rooms.count }))
        var weights: [String: Int] = [:]
        for j in jobs where bindings[j.id]?.count == 1 && (j.cpus ?? 0) > 0 { weights[j.id] = j.cpus }
        let missing = used - weights.values.reduce(0,+)
        if missing < 0 || used == 0 { unknown = units } else {
          if missing > 0 { weights[""] = missing }
          for (j,n) in Self.apportion(units, weights: weights) where n > 0 {
            if j.isEmpty { unknown = n } else { quotas[j, default: [:]][id] = n } } }
      } else {
        guard ratio > 0 else { continue }
        let installed = capacity(p, built), visible = built.reduce(0) { $0 + $1.roomCapacity }
        let units = staffed(BuildingPlan.staffingCapacity(for: p, installed: installed))
        let limit = min(visible, max(1, Int((Double(units * visible) / Double(max(1, installed))).rounded())))
        guard units > 0 else { continue }
        limits[id] = limit
        let n = units + (telemetry[id]?.isStalled == true && units == limit ? 1 : 0)
        if jobs.count == 1 { quotas[jobs[0].id, default: [:]][id] = n } else { unknown = n } }
      if unknown > 0 { anonymous[id] = (0..<unknown).map { "capacity:\(id):\($0)" } }
    }
    r.members = anonymous
    for j in scape.allocations.jobs { let id = j.id, own = identity.isOwn(j.user)
      guard let bindings = bindings[id] else { continue }
      var left = quotas[id] ?? [:]
      let count = left.values.reduce(0,+), sites = left.keys.sorted(), old = roster.parties[id] ?? []
      let members = crews[id].flatMap { $0.members.count == count ? $0.members : nil } ?? (0..<count).map { "crew:\(id):\($0)" }
      next[id] = Crew(jobID: id, allocations: bindings, members: members, own: own)
      if own { r.own.formUnion(members) }
      if old.count == sites.count && old.allSatisfy({ left[$0.plot] == $0.members.count }) { r.parties[id] = old } else {
        var free = old.isEmpty ? Set<String>() : Set(members), kept: [String: [String]] = [:]
        for (p, group, _) in old { for m in group where (left[p] ?? 0) > 0 && free.remove(m) != nil {
          kept[p, default: []].append(m)
          left[p, default: 0] -= 1 } }
        var pool = members.lazy.filter { old.isEmpty || free.contains($0) }.makeIterator()
        for p in sites { var group = kept[p] ?? []
          for _ in 0..<(left[p] ?? 0) { if let m = pool.next() { group.append(m) } }
          r.parties[id, default: []].append((p, group, sites.count > 1 ? 1 : min(3, 1 + (group.count - 1) / 10))) } }
      for (p, group, guides) in r.parties[id] ?? [] { r.members[p, default: []].append(contentsOf: group)
        if group.count > guides { r.followers[group[0]] = group.dropFirst(guides) } }
    }
    for (p, members) in r.members { let rooms = orderedRooms(plans[p] ?? [], p), limit = min(rooms.count, limits[p] ?? rooms.count)
      var open = Set(rooms), retained = 0
      for id in members where retained < limit { guard case let .working(room)? = roster.posts[id], open.remove(room) != nil else { continue }
        (r.posts[id], retained) = (.working(room), retained + 1) }
      var vacant = rooms.lazy.filter(open.contains).prefix(limit - retained).makeIterator()
      let workers = members.filter { id in if r.posts[id] == nil { r.posts[id] = vacant.next().map(CitizenLocation.working) ?? .sheltered(p) }
        if case .working? = r.posts[id] { return true }
        return false }
      r.indoor[p] = workers
      guard limits[p] != nil else { continue }
      if telemetry[p]?.isStalled == true, let id = workers.first { r.operators.insert(id); r.stalls.insert(p) } else if workers.count >= 6, let id = workers.last {
        let interval: Double = workers.count >= 15 ? 56 : 84
        r.breaks.append((p, id, Double(cityStableByteHash(p) & 255).truncatingRemainder(dividingBy: interval), interval)) } }
    for job in pending where next[job.id] == nil { let id = "crew:\(job.id):0"
      r.queue.append(job)
      next[job.id] = Crew(jobID: job.id, allocations: [], members: [id], own: identity.isOwn(job.user))
      r.posts[id] = .queued(job.id) }
    for (id, crew) in crews where next[id] == nil { outbound[id] = crew }
    for id in next.keys { outbound[id] = nil }
    for (id, crew) in outbound { next[id] = crew
      for m in crew.members { r.posts[m] = .departing } }
    for id in roster.posts.keys where r.posts[id] == nil { departures += 1 }
    for id in r.posts.keys where roster.posts[id] == nil { arrivals += 1 }
    resizeTrips(r, plots: scape.plots, changed: changed, date: date)
    (self.measurements, roster, crews, landings) = (measurements, r, next, landings.filter { bindings[$0.key] != nil })
    (duty, inVehicles, onFoot) = ([:], [:], [:])
    transit = transit.filter { r.posts[$0.key] != nil }
    for (id, shift) in shiftsByCar where shift.incoming { for member in shift.members where !shift.completed.contains(member) && memoryTransit[member] == nil {
      memoryTransit[member] = .travelling(id) } }
    refreshPresence() }
  private func moveShifts(_ assets: [String: CityVehicleAsset], _ agents: CityAgentSystem, _ date: Date, _ still: Bool,
                          _ routes: inout Places, _ walkers: inout Set<String>) {
    for (id, var shift) in shiftsByCar {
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
  func advance(vehicles: CityVehicleFrame, activities: [CityActivityCitizen], openCafes: Set<String>, policy: CityWorldPolicy,
         population: CityPopulationConditions, agents: CityAgentSystem, at date: Date, reduceMotion: Bool = false,
         queueLedger: QueueLedger = .empty) -> [CityActivityCitizen] {
    var visible: [CityActivityCitizen] = [], walkers = Set<String>(), transport: Places = [:], routes: Places = [:], shifts: Places = [:]
    if agents !== previousAgents || agents.closureRevision != previousClosures {
      for job in landings.keys { landings[job]?.blocked.removeAll() }
      for car in shiftsByCar.keys { shiftsByCar[car]?.blocked.removeAll() }
      if agents !== previousAgents { onBreak.removeAll() }
      (previousAgents, previousClosures) = (agents, agents.closureRevision) }
    for a in vehicles.assets.values { guard let j = a.jobID, commuteOrders[a.id] == nil else { continue }
      if a.phase == .driving || a.phase == .departing { (landings[j], transport[j]) = (nil, a.phase == .driving ? .travelling(a.id) : .departing) }
      else if a.phase == .queued && a.plotID != nil { transport[j] = .queued(a.id) } }
    for (j, crew) in outbound where transport[j] == nil { for id in crew.members where roster.posts.removeValue(forKey: id) != nil { departures += 1 }
      (outbound[j], crews[j]) = (nil, nil) }
    for s in vehicles.recentDropoffs where s.date <= date && roster.parties[s.jobID] != nil && transport[s.jobID] == nil
      && landings[s.jobID]?.dropoff.date != s.date { landings[s.jobID] = Landing(dropoff: s) }
    for (j, landing) in landings where !landing.complete { var complete = true, start = landing.dropoff.date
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
      (inVehicles, onFoot, transit) = (transport, routes, [:])
      for (j, state) in transport { for id in crews[j]?.members ?? [] where memoryTransit[id] == nil { transit[id] = state } }
      for (id, state) in routes where transit[id] == nil { transit[id] = state
        for m in roster.followers[id] ?? [] where transit[m] == nil && memoryTransit[m] == nil { transit[m] = state } } }
    var currentMemory: Places = [:]
    moveShifts(vehicles.assets, agents, date, reduceMotion, &currentMemory, &walkers)
    let memoryMoved = currentMemory != memoryTransit
    if memoryMoved { memoryTransit = currentMemory }
    func free(_ id: String) -> Bool { transit[id] == nil && memoryTransit[id] == nil && shifts[id] == nil }
    func spare(_ id: String) -> Bool { free(id) && !roster.operators.contains(id) }
    func show(_ id: String, _ role: AgentArchetype, _ slot: Int, _ pose: CityActivityActor, _ location: CitizenLocation) {
      visible.append(.init(id: id, role: role, slot: slot, pose: pose, managedByLedger: true))
      shifts[id] = location }
    func walk(_ id: String, _ plot: String) -> Bool {
      guard agents.guideBreak(id: id, plot: plot, own: roster.own.contains(id), at: date) == .walking else { return false }
      shifts[id] = .walking(plot)
      walkers.insert(id)
      return true }
    let open = !population.evacuating, stroll = open && !reduceMotion
    for (id, plot) in onBreak { if stroll, free(id), case let .working(room)? = roster.posts[id], room.building.plotID == plot, walk(id, plot) { continue }
      onBreak[id] = nil }
    for c in activities where c.pose.opacity > 0 && (open || c.pose.scaffoldLift != nil) { let p = c.pose
      if p.kind == .worksQueue {
        guard let job = p.jobID, let id = crews[job]?.members.first, case .queued? = roster.posts[id], free(id) else { continue }
        show(id, c.role, c.slot, p, .queued(c.id))
      } else if let plot = p.plotID, (p.kind == .telemetry || !roster.stalls.contains(plot)),
                let id = roster.members[plot]?.last(where: spare) {
        show(id, c.role, c.slot, p, p.kind == .telemetry && p.state == .walk ? .walking(c.id) : .repairing(c.id)) } }
    if open { var slot = 0
      for j in roster.queue { guard queueLedger.entries[j.id]?.isHighway != false, let crew = crews[j.id], let id = crew.members.first, free(id) else { continue }
        guard let c = agents.waitingCitizen(id, job: j, slot: slot, own: crew.own, wait: queueLedger.entries[j.id]?.wait(at: date)) else { break }
        show(id, c.role, slot, c.pose, .queued("camp:\(slot)"))
        slot += 1 }
      for p in openCafes where policy.cafePatronOpacity > 0 && !roster.stalls.contains(p) {
        guard let seats = agents.cafeSeats[p], let group = roster.indoor[p], group.count >= 4 else { continue }
        var pool = group.lazy.filter(spare).makeIterator()
        for s in seats.prefix((group.count + 3) / 7) { guard let id = pool.next() else { break }
          var pose = s.pose
          pose.opacity = policy.cafePatronOpacity
          show(id, roster.own.contains(id) ? .own : .researcher, s.slot, pose, .cafe(s.id)) } }
    }
    if stroll && !policy.zombieHour && !policy.wet && date >= nextBreakReview { nextBreakReview = date + 2
      for (p, id, phase, period) in roster.breaks where free(id) { let t = (date.timeIntervalSinceReferenceDate + phase).truncatingRemainder(dividingBy: period)
        if (0..<2.5).contains(t), walk(id, p) { onBreak[id] = p } }
    }
    agents.retainParties(walkers)
    if moving || memoryMoved || shifts != duty {
      duty = shifts
      refreshPresence() }
    return visible } }
struct CityWatercraftCrew { private typealias Craft = CityVoxelWatercraft
  struct Station { let id: String, x, y, z: Int, sternFacing: Bool
    func anchor(center: CGPoint, heading: CGFloat) -> CityWorldAnchor { let d = Craft.worldOffset(CGFloat(x), CGFloat(y), heading: heading)
      return .init(x: center.x + d.dx, y: center.y + d.dy, z: CityWaterline.surfaceZ + CGFloat(z) / Craft.texelsPerWorldUnit) } }
  static let port = Station(id: "ferry-passenger-port", x: -24, y: -4, z: Craft.ferryDeckTexels, sternFacing: false)
  static let starboard = Station(id: "ferry-passenger-starboard", x: -21, y: 4, z: Craft.ferryDeckTexels, sternFacing: true)
  static let rowing = Station(id: "lagoon-rower", x: 0, y: 0, z: Craft.rowerFloorTexels, sternFacing: true), passengers = [port, starboard]
  private(set) var portPassenger, starboardPassenger, rower: CityAgentFrame?
  init(agents: [CityAgentFrame] = []) { for a in agents where a.activity == .watercraft {
    switch a.id {
    case Self.port.id: portPassenger = a
    case Self.starboard.id: starboardPassenger = a
    case Self.rowing.id: rower = a
    default: break } }
  }
  struct RowboatPose: Equatable { let position: CGPoint, angle, frame: Int }
  static func rowboatPose(time: TimeInterval, policy: CityWorldPolicy, riverAvoidance: CityRiverAvoidance? = nil) -> RowboatPose? {
    guard policy.rowboatActive else { return nil }
    let t = 2 * Double.pi * time / 48, r = CityRenderer.rowboatLoopRadius, a = CityRenderer.rowboatWorldAnchor
    func point(_ t: Double) -> CGPoint { let p = CGPoint(x: a.x + r * cos(t), y: a.y + 0.8 * r * sin(t))
      return riverAvoidance?.position(p, bankClearance: 3) ?? p }
    let heading: CGFloat
    if riverAvoidance == nil { heading = atan2(0.8 * CGFloat(cos(t)), -CGFloat(sin(t))) } else { let ahead = point(t + 0.025), behind = point(t - 0.025)
      heading = atan2(ahead.y - behind.y, ahead.x - behind.x) }
    let stroke = Int(floor(time * 2.5)), n = Craft.rowerFrameCount
    return .init(position: point(t), angle: CityVoxelStack.angleStep(heading: heading), frame: ((stroke % n) + n) % n) } }
extension CityVoxelActors { func addAboard(_ s: CityWatercraftCrew.Station, to hull: inout CityVoxelStack, trim: CGFloat = 0) {
    let d = CityVoxelWatercraft.worldOffset(CGFloat(s.x), CGFloat(s.y), heading: trim), unit = Float(CityScale.groundTexelsPerWorldUnit)
    hull.add(build(), at: SIMD3(Float(d.dx) * unit, Float(d.dy) * unit, Float(s.z) * Float(CityVoxelWatercraft.scale)), reversed: s.sternFacing) } }
extension CityAgentSystem {
  static func watercraftCitizens(ferry: CityVehicle, rowboat: CityWatercraftCrew.RowboatPose?, directives: CityWorldDirectives) -> [CityActivityCitizen] {
    let f = directives.fantasy, alert = f.doomsday || f.cthulhu?.stage == .risen, heading = CityVoxelWatercraft.ferryHeading(ferry)
    func rider(_ s: CityWatercraftCrew.Station, _ i: Int, _ center: CGPoint, _ yaw: CGFloat, _ state: AgentState, _ text: String) -> CityActivityCitizen {
      let p = s.anchor(center: center, heading: yaw), t = yaw + (s.sternFacing ? .pi : 0), h = CityVoxelStack.angleStep(heading: t)
      let panic = alert || (state == .wait && ferry.portCall == .diverted) || directives.hazards.threat(at: .init(x: p.x, y: p.y)) != nil
      return .init(id: s.id, role: .visitor, slot: i, pose: .init(kind: .watercraft, foot: p, state: panic ? .cower : state,
        heading: .from(dx: cos(t), dy: sin(t)), angle: h, emote: panic ? "emote.alarm" : nil, reason: panic ? "Taking cover aboard the boat" : text, afloat: true)) }
    var cast = CityWatercraftCrew.passengers.enumerated().map { rider($1, $0, ferry.worldPosition, heading, .wait, "Riding the river ferry") }
    if let b = rowboat { cast.append(rider(CityWatercraftCrew.rowing, 2, b.position, CityVoxelStack.heading(angleStep: b.angle), .sit, "Rowing around the lagoon")) }
    return cast } }
