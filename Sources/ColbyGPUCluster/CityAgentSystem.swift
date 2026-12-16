import CoreGraphics
import Foundation
struct CityAgentDrivers: Sendable, Equatable { var pedestrianUmbrellas = false, pedestrianHurryFactor = 1.0, pendingGPU = 0, pendingCPU = 0
  var ownJobPlotIDs: [String] = [], activePlotIDs: [String] = [], drainedPlotIDs: [String] = [], civicPlotIDs: [String] = [], celebrations: [String: Date] = [:]
  var arrivals: [String: Date] = [:], hotPlotIDs: [String] = [], events: [StampedWorldEvent] = []
  var eventSerial: Int = 0, reduceMotion: Bool = false, campJoggersActive = true
  var celebrationPulse = 0.0, ruinTiers: [String: RuinTier] = [:], repairDeployments: [String: CGPoint] = [:]
  var workerPace: [String: Double] = [:], liveMemory = 0.0
  fileprivate var memoryBand: Int { liveMemory.isFinite ? Int((min(1, max(0, liveMemory)) * 3).rounded()) : 0 } }
enum AgentArchetype: String, CaseIterable, Sendable { case own, researcher, scholar, courier, worker, visitor, corgi }
enum AgentState: String, CaseIterable, Sendable { case walk, umbrellaWalk, hurry, idle, chat, work, wait, sit, cheer, repair
  case sprintPanic, cower, mutateBurst, shambleZombie, shamblePallid, carcosaTrance, studyInspect, workRepair, barkCorgi }
enum CityMutationStrain: Sendable, Equatable { case outbreak, abyssal, pallid }
enum CityAgentEffect: Sendable, Equatable { case mutation(progress: Double, strain: CityMutationStrain = .abyssal), restoration(progress: Double) }
enum CityAgentActivity: Sendable, Equatable { case picnic, kite, dogWalk, ballGame, gardening, cafe, worksQueue, scaffold, telemetry, watercraft, egress }
struct CityActivityActor: Sendable { let kind: CityAgentActivity
  var foot: CityWorldAnchor, state: AgentState
  var heading: AgentHeading = .se, angle: Int? = nil
  var plotID: String? = nil, partnerID: String? = nil, jobID: String? = nil, emote: String? = nil
  var opacity = 1.0, reason: String
  var footprint: CGRect? = nil, afloat = false, scaffoldLift: CityRenderer.ScaffoldLift? = nil
  fileprivate var point: CGPoint { foot.cityFoot } }
struct CityActivityCitizen: Sendable { enum Choreography: Sendable { case fixed, orbit(phase: Double, lead: Double, spread: CGFloat), kite(phase: Double) }
  let id: String, role: AgentArchetype, slot: Int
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
struct CityAgentFrame: Sendable, Equatable { let id: String, archetype: AgentArchetype, state: AgentState, heading: AgentHeading, x, y, z: CGFloat
  let accentHue: Double, appearanceSeed: Int, reasonText: String, carriesLantern: Bool, emote, plotID: String?
  let animationPhase: Double, speed: CGFloat, partnerID: String?, seatedCamper: Bool, pendingJobID: String?
  var effect: CityAgentEffect? = nil, activity: CityAgentActivity? = nil, angle: Int? = nil, opacity = 1.0
  var shelteredIndoors = false, afloat = false, scaffoldLift: CityRenderer.ScaffoldLift? = nil
  var workPace = 1.0, strain: CityMutationStrain?
  var duty: CityResponse? = nil, aim: CityWorldAnchor? = nil, infectionOrigin: String? = nil, travelled: CGFloat = 0
  var hazmat = false, elevatedAim = false, hitAge: Double? = nil, shotAge: Double? = nil, flare = false }
func crewFigures(world: WorldSnapshot, alpha: Double) -> [CityAgentFrame] {
  var figures: [CityAgentFrame] = []
  for crew in world.crews where crew.deployed {
    if let air = crew.air, air.stations.isEmpty { continue }
    let working = crew.phase == .working, fire = crew.role == .fire, military = crew.role == .military
    let thermal = crew.thermal != nil, target = world.anchor(crew.target)
    let (work, reason): (AgentState, String) = switch crew.role {
    case .fire: (.work, working ? "Putting out the fire" : "Checking for hotspots")
    case .military: (.workRepair, crew.air != nil ? "Securing the island" : thermal ? "Defending the burning block" : "Securing the quarantine cordon")
    case .tow: (.workRepair, "Clearing the wreck")
    case .utility: (.studyInspect, "Inspecting the utility box") }
    let count = crew.air?.stations.count ?? (military && !thermal ? 5 : fire || military ? 3 : 2), center = crew.position(1)
    let axis = CityVehicleHeading(direction: crew.lane.tangent(crew.s)).direction, beat = world.simTime + alpha * WorldClock.dt
    let age = max(0, beat - crew.since)
    for i in 0..<count {
      let id = "\(crew.id):crew:\(i)", phase = Double(i) * 0.6, hazmat = military && i >= 3
      var p = military ? crew.station(i, world.field, age) : center.cityShift(axis.cityNormal, CityScale.Vehicle.serviceTruck.width / 2 + 0.6)
        .cityShift(axis, (CGFloat(i) - CGFloat(count - 1) / 2) * 1.35)
      let contact = crew.contacts.indices.contains(i) ? crew.contacts[i] : nil
      var aim = fire && working ? target : contact?.aim
      if let monster = crew.thermal {
        let q = monster.cityFoot.cityShift(monster.cityFoot.cityUnit(to: p), 2.7)
        aim = .init(x: q.x, y: q.y, z: monster.z + 1.3 * CGFloat(i - 1))
      } else if hazmat, crew.decon.indices.contains(i - 3) {
        let j = crew.decon[i - 3], q = world.field.center(j).cityShift(axis, 0.76 * sin(beat * 7 + phase))
        aim = .init(x: q.x, y: q.y, z: world.surfaceZ(ordinal: world.field.plot[j]) + 0.12)
      }
      let face = CGVector(dx: (aim ?? target).x - p.x, dy: (aim ?? target).y - p.y)
      let shot = military && !hazmat && aim != nil && crew.volley >= 0 ? beat - Double(crew.volley) * WorldClock.dt - 0.035 * Double(i) : nil
      var z = world.field.index(p).map { world.surfaceZ(ordinal: world.field.plot[$0]) } ?? 0
      if let air = crew.air {
        let lift = air.lift(beat)
        p = CGPoint(x: p.x + (center.x - p.x) * lift, y: p.y + (center.y - p.y) * lift)
        z += (air.altitude(alpha) - z) * lift
      } else { z = max(CityBridge.shared.surfaceZ(at: p), z) }
      figures.append(.init(id: id, archetype: .worker, state: working ? work : .idle, heading: .from(dx: face.dx, dy: face.dy), x: p.x, y: p.y, z: z,
        accentHue: 0.11, appearanceSeed: cityStableByteHash(id), reasonText: hazmat ? (crew.air == nil ? "Decontaminating the street" : "Decontaminating the island") : reason, carriesLantern: false, emote: nil, plotID: crew.plot,
        animationPhase: age + phase, speed: 0, partnerID: contact?.id, seatedCamper: false, pendingJobID: nil,
        angle: CityVehicleHeading(direction: face).angle, afloat: crew.air != nil, duty: crew.role, aim: aim, hazmat: hazmat, elevatedAim: thermal,
        shotAge: shot, flare: thermal && i == 0)) } }
  return figures }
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
      } }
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
            return gap(worker) >= 0.64 && gap(staging) >= 1.02 && (posts.map(gap) ?? 1) >= 0.69 ? p : nil } } }
        let partner = movingWorker == nil ? courier() : nil, hasPair = movingWorker != nil || partner != nil
        let frontage = CityTelemetryFrontage(staging: staging, worker: worker, workerRun: workerRun, stationaryCourier: partner, stanchions: posts, tangent: tangent)
        if posts != nil, hasPair { return frontage }
        if firstClear == nil || (hasPair && firstClear?.workerRun == 0 && firstClear?.stationaryCourier == nil) { firstClear = frontage } }
    }
    return firstClear } }
final class CityAgentSystem { private typealias Node = CityNavGraph.Node
  private typealias Plot = (label: String, bounds: CGRect, civic: Bool, built: Bool)
  private typealias Waypoint = (point: CGPoint, z: CGFloat, node: Int?, station: CGFloat)
  private typealias WatchPost = (node: Int, foot: CGPoint)
  private enum Job: Equatable { case hub(Int), courier(Int), promenade(Circuit, Int), jog(Int, Int), portVisitor(Int), ferryArrival(String)
    case social(String, Int), dispatched(String, String), crewBreak(String), crewExit(String, Int, CGPoint), activity, deployedRepair(String), courtier(Int) }
  private enum Circuit: String { case plaza = "Strolling through the plaza", street = "Strolling the sidewalks"
    case park = "Patrolling parks and campfires", district = "Taking a walk between jobs" }
  private struct Arrival { var reason = "", state: AgentState = .idle, dwell: TimeInterval = .infinity, emote, partner: String? }
  private struct Trip { let goal: Int, reason: String, arrival: Arrival, end: CGPoint? }
  private enum Evacuation: Equatable { case global, shambler, stimulus(StimulusField.Threat, CGPoint)
    var reason: String { switch self {
      case .global: "Evacuating the city"
      case .shambler: "Fleeing from a shambler"
      case let .stimulus(threat, _): threat.reason } } }
  private struct Infection { let origin: String, began: Date, strain: CityMutationStrain
    var target: String? = nil, nextRoute: Date }
  private final class Agent { let id: String, role: AgentArchetype, seed: Int, hue: Double
    var job: Job, pose = Arrival(), arrival = Arrival(), heading: AgentHeading = .sw, plotID: String?
    var point = CGPoint.zero, z: CGFloat = 0, speed: CGFloat = 0, tripIndex = 0, latest: Date?
    var route: [Waypoint] = [], edge = 0, distance: CGFloat = 0, travelled: CGFloat = 0, node, goal, home, spill: Int?
    var crossings: [CityTrafficControl.WalkCrossing] = [], next = 0, waiting = false, leap, cheer: Date?, leapPlot: String?, deferred: Trip?, review = false
    var site: CGPoint?, studying = false, activity: CityActivityActor?, managed = false, watch: (Stimulus, WatchPost)?
    var infection: Infection?, cured: Date?, evacuation: Evacuation?, refuge: Int?, closing: String?
    var hit: Double?
    var courtier: Bool { if case .courtier = job { true } else { false } }
    var moving: Bool { !route.isEmpty }
    var aboard: Bool { activity?.kind == .watercraft || activity?.scaffoldLift != nil }
    var danger: Bool { infection != nil || courtier || evacuation != nil }
    var free: Bool { !danger }
    var available: Bool { free && deferred == nil && !aboard }
    var indoors: Bool { evacuation != nil && !moving && refuge != nil && pose.state == .wait }
    var dog: Bool { role == .corgi }
    var jogger: Bool { if case .jog = job { true } else { false } }
    func facing(_ p: CGPoint) -> AgentHeading { .from(dx: p.x - point.x, dy: p.y - point.y) }
    var ownerID: String? { if dog, case let .promenade(.park, slot) = job { "dogwalker-\(slot)" } else { activity?.partnerID } }
    var onlooker: CGPoint? { free && !moving && deferred == nil && closing == nil ? watch?.0.center : nil }
    var atHome: Bool { guard let p = activity, !moving else { return false }
      return home == nil || (node == home && point.cityDistance(p.point) < (p.kind == .dogWalk ? 2.5 : 0.65)) }
    private static let palette: [AgentArchetype: Int] = [.courier: 1, .corgi: 3, .worker: 7, .visitor: 12, .researcher: 15, .scholar: 27]
    init(_ id: String, _ role: AgentArchetype, _ slot: Int, _ job: Job, _ ledger: Bool) { (self.id, self.role, self.job, seed) = (id, role, job, cityStableByteHash(id))
      let base = role == .researcher && id.hasPrefix("commuter-") ? 41 : Self.palette[role, default: 0]
      let h = Motion.cycle(Double(ledger ? seed & 255 : base + slot) * 0.618033988749895, period: 1)
      hue = role == .own ? 0.11 : abs(h - 0.11) < 0.02 ? h + 0.05 : h } }
  private let campgrounds: [CGPoint], traffic: CityTrafficControl, streetIDs: [Int], activities: [String: CityWorldDirector.ActivityScene]
  struct CafeSeat { let id: String, slot: Int, pose: CityActivityActor }
  let cafeSeats: [String: [CafeSeat]]
  private lazy var leisureCitizens = makeLeisureCitizens()
  private let lamps: [CGPoint], plotByID: [String: Plot], watchPosts: [WatchPost]
  private var graph: CityNavGraph, reviewClosures = false, districtNodes: [Int] = [], vacancies = Set<String>()
  private var warmLamps: [Int: [CGPoint]] = [:], stepDate = Date.distantPast, startDate: Date?
  private let strollIDs, petNodes: [Int], benches: [Int: CGPoint], campNodes: [Int]
  private let chatPairs: [(Int, Int)], worksNodes: [Int], patrolStops: [String: Int], spillouts: [Int], ferryPlot: String?
  private var portOpen = false, portDocked = false, landedThisCall = false, reviewPort = false
  private var drivers = CityAgentDrivers(), stimuli = StimulusField(), ufoNotice: CityUFOGroundNotice?
  private var reviewCrossings = false, evacuating = false, outbreak = false, nextReview = Date.distantPast
  private var sanctuary: CityFantasyFrame.Golem?
  var bites: [String: Int] = [:]
  private var nextEscape: [String: Double] = [:]
  private var activityIDs = Set<String>(), nextActivityIDs = Set<String>(), deployed = Set<String>(), lampPower = CityBlockPower()
  private var eventJobs: [String: String] = [:], deliveryPlots: [String] = [], priorityCount = 0
  private var worksStops: [Int] = [], crewWalkers = Set<String>(), firstWalkStep: [String: Date] = [:], crewRosterChanged = false
  private var agents: [String: Agent] = [:], roster: [Agent] = [], pets: [Agent] = [], lastDate: Date?
  private var golemWatch: CGPoint?, twilight = Set<String>(), hasOnlookers = false
  private(set) var frames: [CityAgentFrame] = [], closureRevision = 0
  var navGraph: CityNavGraph { graph }
  func setDynamicClosures(_ closures: CityRoadClosures) {
    guard graph.setDynamicClosures(closures) else { return }
    closureRevision &+= 1
    if hasOnlookers { reviewClosures = true }
    for a in roster {
      if !a.aboard, a.home == nil, let activity = a.activity {
        a.home = access(activity)
        if !a.moving && a.node == nil { a.node = a.home } }
      if graph.hasClosures, let trip = current(a), !allowsRemaining(a, { graph.permits($0, $1, exiting: $0 == a.point) }) {
        if a.free { send(a, trip, rerouting: true) }
        else if a.evacuation != nil { hold(a, .infinity, waiting: true); a.refuge = nil; reviewClosures = true }
      } else if !a.moving, a.free, let trip = a.deferred { send(a, trip) }
      if !a.moving, a.evacuation != nil && a.refuge == nil { reviewClosures = true } } }
  private func refresh() { roster = agents.values.sorted { $0.id < $1.id }; pets = roster.filter(\.dog) }
  private func nodePoint(_ id: Int) -> CGPoint { graph.nodes[id].point }
  init(scape: CityScape, graph: CityNavGraph, placement: CityPlacementPlan, campgrounds: [CGPoint] = [], roadCondition: CityRoadCondition? = nil) {
    (self.graph, self.campgrounds, traffic, activities) = (graph, campgrounds, scape.trafficControl, placement.activities)
    lamps = scape.lamps.compactMap { let p = CGPoint(city: $0)
      return roadCondition?.permitsLamp(at: p) == false ? nil : p }
    plotByID = Dictionary(uniqueKeysWithValues: scape.plots.lazy.map { ($0.id, ($0.node.name, $0.footprint, $0.isCivic, !$0.buildings.isEmpty)) })
    let road = scape.roadNetwork, arterials = road.segments.filter { $0.isArterial && $0.hasSidewalks }
    let nodes = graph.nodes, doors = nodes.filter { $0.kind == .doorway }, landing = nodes.compactMap { $0.kind == .islandLanding ? $0.id : nil }
    let ground = nodes.compactMap { [.sidewalk, .crosswalk, .bridge, .park].contains($0.kind) ? $0.id : nil }
    streetIDs = ground.filter { id in nodes[id].kind == .sidewalk && !graph.neighbors[id].isEmpty }
    watchPosts = streetIDs.compactMap { id in
      let p = nodes[id].point
      return arterials.cityFirst { r -> WatchPost? in
        let offset = r.cross(p) - r.cross(r.a)
        guard r.range.contains(r.station(p)), (r.half + 0.67...r.verge + 0.15).contains(abs(offset)) else { return nil }
        let q = r.point(along: r.station(p), offset: (offset < 0 ? -1 : 1) * (r.half + 0.24))
        guard graph.isClear(segmentFrom: p, to: q),
              !road.crosswalks.contains(where: { $0.band.cityDistance(to: q) < 1.25 }),
              !road.intersections.contains(where: { abs($0.point.x - q.x) < $0.verticalHalf + 1.5 && abs($0.point.y - q.y) < $0.horizontalHalf + 1.5 }) else { return nil }
        return (id, q) } }
    let camps = Set(graph.campSeats), parks = ground.filter { nodes[$0].kind == .park && !camps.contains($0) }
    let sites = campgrounds.map { p in graph.campSeats.filter { nodes[$0].point.cityDistance(p) < 3 } }
    campNodes = (0..<(sites.map(\.count).max() ?? 0)).flatMap { i in sites.compactMap { $0.indices.contains(i) ? $0[i] : nil } }
    strollIDs = parks.count >= 2 ? parks : ground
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
            plotID: plot.id, reason: "Sitting outside the café", footprint: p.citySquare(0.42)))) } } }
    cafeSeats = tables
    seen.removeAll()
    spillouts = (plazas + scape.plazas.map { CGPoint(x: $0.x, y: $0.y) }).compactMap { near($0, 6, [.park, .apron, .sidewalk]) }.filter { seen.insert($0).inserted }
    ferryPlot = graph.waterfront[.pier].flatMap { i in let p = nodes[i].point
      return doors.min { p.cityDistance($0.point) < p.cityDistance($1.point) }?.plotID } }
  func advance(to date: Date, drivers input: CityAgentDrivers, stimuli: StimulusField = .init(),
         ufoNotice: CityUFOGroundNotice? = nil, ferry: CityVehicleSystem.PortCall? = nil,
         world: WorldSnapshot? = nil, evacuating: Bool = false, ward: CityFantasyFrame.Golem? = nil,
         vacantPlots: Set<String> = [], power: CityBlockPower = .init(),
         policy: CityWorldPolicy? = nil, activityCitizens: [CityActivityCitizen] = []) {
    let old = drivers, port = ferry != nil && graph.waterfront.count == CityVoxelWaterfront.Stop.allCases.count
    let damage = old.ruinTiers != input.ruinTiers
    let outbreak = world?.containments.values.contains { $0.hordeSize > 0 } == true
    let sanctuary = ward.flatMap { $0.radius > 0 && $0.ward > 0 ? $0 : nil }
    let populationChanged = self.evacuating != evacuating || self.outbreak != outbreak ||
      self.sanctuary?.center != sanctuary?.center || self.sanctuary?.radius != sanctuary?.radius || damage
    let stimuliChanged = self.stimuli != stimuli || old.reduceMotion && !input.reduceMotion || reviewClosures
    let lampChange = outbreak && (!self.outbreak || power.revision != lampPower.revision)
    let oldCourt = self.stimuli.king?.court
    reviewClosures = false
    let retargeted = lastDate == nil || damage || port != portOpen || old.eventSerial != input.eventSerial || old.arrivals != input.arrivals
      || old.activePlotIDs != input.activePlotIDs || old.ownJobPlotIDs != input.ownJobPlotIDs || old.hotPlotIDs != input.hotPlotIDs
      || old.civicPlotIDs != input.civicPlotIDs || old.repairDeployments != input.repairDeployments || old.pedestrianUmbrellas != input.pedestrianUmbrellas
      || vacancies != vacantPlots || old.memoryBand != input.memoryBand || old.drainedPlotIDs != input.drainedPlotIDs
    (stepDate, self.ufoNotice) = (date, ufoNotice)
    let dt = date.timeIntervalSince(lastDate ?? date)
    if let world { for (id, time) in world.strikes where agents[id]?.infection?.strain == .outbreak { agents[id]?.hit = time } }
    if let lastDate, dt > 0, dt.isFinite { for a in roster {
        let before = a.point, crew = crewWalkers.contains(a.id)
        if let i = a.infection, i.strain == .outbreak, let world {
          let r = world.huntBounds(i.origin) ?? .null
          if !r.contains(before) || world.beat >= (a.hit ?? .infinity) + 0.45 { reviewCrossings = true }
          if let end = a.route.last?.point, a.hit != nil || !Self.outbreakPath(from: before, to: end, field: world.field, perimeter: r)
            || !stimuli.canTraverse(from: before, to: end, infected: true) || !graph.permits(before, end) { hold(a, .infinity) }
        } else if stimuliChanged, a.moving, !a.aboard, !a.courtier,
                  !allowsRemaining(a, { stimuli.canTraverse(from: $0, to: $1) }) {
          if a.deferred == nil, a.free { a.deferred = current(a) }
          let alternate = origin(a, other: true)
          hold(a, .infinity)
          if let i = a.node, !stimuli.canTraverse(from: before, to: nodePoint(i)) { a.node = alternate }
          a.refuge = nil
        }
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
    (self.stimuli, self.evacuating, self.outbreak, self.sanctuary) = (stimuli, evacuating, outbreak, sanctuary)
    (drivers, portOpen, lampPower, vacancies) = (input, port, power, vacantPlots)
    if lampChange { warmLamps.removeAll(keepingCapacity: true)
      for p in lamps where !lampPower.lampOut(p) { let (x, y) = lampCell(p)
        warmLamps[cell(x, y), default: []].append(p) } }
    if retargeted { retarget(previous: old, events: input.events.suffix(max(0, input.eventSerial - old.eventSerial))) }
    if oldCourt != stimuli.king?.court { replaceCourtiers(oldCourt, with: stimuli.king?.court) }
    if startDate == nil { startDate = date }
    let beat = world?.beat ?? date.timeIntervalSince(startDate ?? date)
    let changed = policy.map { updateActivities($0, activityCitizens, vacantPlots, beat: beat) } ?? false
    if let ferry, port { samplePort(ferry) }
    if populationChanged || stimuliChanged || changed || retargeted || reviewPort || reviewCrossings
      || date >= nextReview && (evacuating || !stimuli.isEmpty || outbreak) {
      (reviewPort, nextReview) = (false, date + 0.24)
      reviewPopulation(world, reroute: populationChanged || stimuliChanged)
      reviewOnlookers() }
    if !input.reduceMotion, old.celebrationPulse <= 0.2, input.celebrationPulse > 0.2 { celebrate() }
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
  private func samplePort(_ call: CityVehicleSystem.PortCall) { let docked = portDocked, stops = graph.waterfront
    if case .docked = call { portDocked = true } else { (portDocked, landedThisCall) = (false, false) }
    guard !drivers.reduceMotion else { return }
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
  func react(to directives: CityWorldDirectives, layout: CityFantasyLayout, wet: Bool, at date: Date) { let f = directives.fantasy
    var changed = false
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
        if a.deferred == nil, a.goal == spot.node { (taken, a.site, a.studying, changed) = (taken + 1, site, true, true) } } }
    visit(f.studySite, layout.studySpots, "Studying the meteor crater", 60, pets: false)
    if f.alien == nil, let c = f.cropCircle, c.opacity > 0.1 { visit(c.center, layout.cropStudySpots, "Inspecting the crop circle", 12) }
    if !wet, let fairy = f.fairy, fairy.glow > 0.4 { visit(fairy.center, layout.fairyStudySpots, "Visiting the glowing Fairy Ring", 18) }
    if changed { publish(date) } }
  func response(directives d: CityWorldDirectives, cars: CityVehicleFrame, date: Date, still: Bool) -> [CityAgentFrame] {
    let closing = d.closing, watching = d.fantasy.golem.location
    let changed = watching != golemWatch || closing != twilight
    golemWatch = watching
    if closing != twilight {
      for a in roster where a.closing.map({ !closing.contains($0) }) == true {
        a.closing = nil
        if a.free { begin(a) } }
      if !still && !evacuating { for id in closing.subtracting(twilight).sorted() {
        if let plot = plotByID[id] { departAtTwilight(id, plot.bounds) } } }
      twilight = closing }
    let hunting = !still && outbreak && chase(cars, d.world)
    if changed || hunting { publish(date, infectedOnly: !changed) }
    if !d.world.strikes.isEmpty {
      for k in frames.indices where frames[k].strain == .outbreak {
        if let t = d.world.strikes[frames[k].id] { frames[k].hitAge = d.world.beat - t } } }
    return frames + crewFigures(world: d.world, alpha: d.world.alpha) }
  private func departAtTwilight(_ plot: String, _ bounds: CGRect) {
    func depart(_ a: Agent) -> Bool {
      guard let start = origin(a), graph.permits(a.point, nodePoint(start), exiting: true),
            stimuli.canTraverse(from: a.point, to: nodePoint(start)),
            let path = graph.pathToRefuge(from: start, allowingEdge: clear, reaching: {
              $0.kind == .sidewalk && bounds.cityDistance(to: $0.point) >= 6 && self.stimuli.threat(at: $0.point) == nil
            }), path.count > 1 else { return false }
      (a.closing, a.pose.reason, a.leap, a.cheer) = (plot, "Walking away as the block winds down", nil, nil)
      install(a, path, .init(reason: "Off shift", state: .wait))
      return true }
    var count = 0
    for a in roster where a.available && !a.dog && a.closing == nil && !crossing(a)
      && !crewWalkers.contains(a.id) && bounds.cityDistance(to: a.point) < 3 && (!a.managed || a.activity?.kind == .cafe) {
      if depart(a) { count += 1; if count == 4 { break } } } }
  static func stagedCitizen(_ entry: QueueLedger.Entry, at foot: CityWorldAnchor, tangent: CGVector, afloat: Bool, own: Bool, date: Date) -> CityActivityCitizen {
    let j = entry.job, wait = entry.wait(at: date)
    let emote: String = switch wait { case .arriving: "question"; case .boarding: "reservation"; case .moderate: "coffee"; case .starved, .locked: "clock"; case .held: "dependency" }
    let state: AgentState = wait == .moderate || wait == .starved ? .sit : wait == .held || wait == .boarding ? .work : wait == .arriving ? .studyInspect : .wait
    return .init(id: "works-queue-\(j.id)", role: own ? .own : wait == .held ? .courier : .researcher, slot: entry.position,
      pose: .init(kind: .worksQueue, foot: foot, state: state, heading: .from(dx: tangent.dx, dy: tangent.dy), plotID: entry.primaryPlotID,
        jobID: j.id, emote: "emote." + emote, reason: "\(wait == .boarding ? "Ready to board" : afloat ? "Staged at the supply pier" : "Waiting at the curb") · #\(entry.position + 1) · \(j.reason)", afloat: afloat))
  }
  func waitingCitizen(_ id: String, job: PendingJob, slot: Int, own: Bool, wait: QueueLedger.Wait?) -> CityActivityCitizen? {
    guard let i = campNodes.indices.contains(slot) ? campNodes[slot] : slot == 0 ? graph.transitHub : nil else { return nil }
    let n = graph.nodes[i], camp = campgrounds.min { n.point.cityDistance($0) < n.point.cityDistance($1) }
    let resource = job.gpuRequests?.first { $0.count > 0 }?.type?.uppercased() ?? "GPU"
    return .init(id: id, role: own ? .own : wait == .held ? .courier : .researcher, slot: slot, pose: .init(kind: .worksQueue, foot: .init(x: n.x, y: n.y, z: n.z),
      state: wait == .held || wait == .boarding ? .work : campNodes.isEmpty || wait == .locked ? .wait : .sit, heading: camp.map { .from(dx: $0.x - n.x, dy: $0.y - n.y) } ?? .se,
      jobID: job.id, emote: wait == .held ? "emote.dependency" : wait == .boarding ? "emote.reservation" : wait == .locked || wait == .starved || slot.isMultiple(of: 2) ? "emote.clock" : "emote.coffee",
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
  private func updateActivities(_ policy: CityWorldPolicy, _ extras: [CityActivityCitizen], _ vacantPlots: Set<String>, beat: Double) -> Bool {
    var changed = false
    nextActivityIDs.removeAll(keepingCapacity: true)
    nextActivityIDs.reserveCapacity(extras.count + leisureCitizens.count)
    let time = drivers.reduceMotion ? 0 : beat
    func stage(_ c: CityActivityCitizen, lawn: Bool) { let id = c.id
      if let plot = c.pose.plotID, lampPower.stage(for: plot).removesBuildings || lawn && vacantPlots.contains(plot) { return }
      guard nextActivityIDs.insert(id).inserted, agents[id]?.danger != true else { return }
      var p = c.sample(time: time, reduceMotion: drivers.reduceMotion)
      if lawn { let dark = p.plotID.flatMap { drivers.ruinTiers[$0] }?.dark == true
        p.opacity = dark || (p.kind == .kite && !policy.kitesFlying) ? 0 : policy.lawnLeisureOpacity }
      let a: Agent, place: Bool
      if let old = agents[id], old.activity?.kind == p.kind, old.role == c.role, (old.activity?.scaffoldLift == nil) == (p.scaffoldLift == nil) { a = old
        place = a.aboard || (a.free && a.closing == nil && a.atHome && !evacuating && stimuli.threat(at: a.point) == nil)
      } else { a = Agent(id, c.role, c.slot, .activity, c.managedByLedger)
        a.home = access(p)
        (a.node, agents[id], place, changed) = (a.home, a, true, true) }
      if place, a.activity != nil, p.state == .walk, let lastDate, stepDate > lastDate {
        let d = a.point.cityDistance(p.point)
        a.travelled += d; a.speed = d / stepDate.timeIntervalSince(lastDate) }
      (a.activity, a.managed) = (p, c.managedByLedger)
      if place {
        (a.point, a.z, a.heading, a.plotID) = (p.point, p.foot.z, p.heading, p.plotID)
        a.pose = .init(reason: p.reason, state: p.state, emote: p.emote, partner: a.pose.partner) } }
    for c in leisureCitizens { stage(c, lawn: true) }
    for c in extras { stage(c, lawn: false) }
    for id in activityIDs where !nextActivityIDs.contains(id) { guard let a = agents[id], a.activity != nil else { continue }
      if !a.aboard, a.danger || a.closing != nil && a.moving ||
          (a.activity?.opacity ?? 0) > 0 && (evacuating || stimuli.threat(at: a.point) != nil) { a.activity?.opacity = 0
        nextActivityIDs.insert(id)
      } else { (agents[id], changed) = (nil, true) } }
    (activityIDs, nextActivityIDs) = (nextActivityIDs, activityIDs)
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
    let occupied = plotByID.keys.filter { plotByID[$0]?.built == true && plotByID[$0]?.civic == false
      && !vacancies.contains($0) && next.ruinTiers[$0] == nil && !next.drainedPlotIDs.contains($0) }.sorted()
    let blocks = deliveryPlots.filter(occupied.contains), sites = blocks.isEmpty ? occupied : blocks
    var seeded = Set<Int>()
    districtNodes = (0..<4).flatMap { corner in sites.compactMap { id in
      plotByID[id].flatMap { graph.nearestNode(to: $0.bounds.cityCorners[corner], within: 10) { $0.kind == .sidewalk && !graph.neighbors[$0.id].isEmpty } }
    } }.filter { seeded.insert($0).inserted }
    seeded.removeAll(keepingCapacity: true)
    let density = min(2, (sites.count + next.memoryBand) / 5)
    func cast(_ id: String, _ role: AgentArchetype, _ slot: Int, _ job: Job, _ node: Int?) {
      if let a = agents[id] { return reassign(a, job) }
      func safe(_ i: Int) -> Bool { let p = nodePoint(i); return graph.permits(p, p) && stimuli.isRefuge(p, from: p) }
      let pool = districtNodes.isEmpty || slot.isMultiple(of: 4) ? streetIDs : districtNodes
      let rotated = (0..<pool.count).lazy.map { pool[(slot * 17 + $0) % pool.count] }
      let start = node.flatMap { safe($0) ? $0 : nil } ?? rotated.first { safe($0) && !seeded.contains($0) }
        ?? rotated.first(where: safe) ?? streetIDs.first(where: safe)
      if let start { seeded.insert(start) }
      assign(id, role, slot, job, start) }
    for i in 0..<(4 + density) {
      cast("worker-\(i)", .worker, i + 23, i < 2 ? .hub(i) : .promenade(.district, i), i < 2 ? stopOn(worksStops, i) : nil)
      if let a = agents["worker-\(i)"], let goal = a.spill, next.pedestrianUmbrellas || !available(goal) { begin(a) }
      cast("courier-\(i)", .courier, i + 16, .courier(i), i < 2 ? stopOn(worksStops, i) : nil)
      if let a = agents["courier-\(i)"], let p = a.plotID, !deliveryPlots.contains(p), a.free, !crossing(a) { courier(a, i, false) } }
    for i in 0..<(6 + density) { let port = portOpen && i < 2, stop: CityVoxelWaterfront.Stop = i == 0 ? .bench : .waiting
      cast("visitor-\(i)", .visitor, i + 31, port ? .portVisitor(i) : .promenade(.plaza, i), port ? graph.waterfront[stop] : nil) }
    for i in 0..<(12 + density * 2) { cast("stroller-\(i)", .visitor, i+40, .promenade(.street, i), nil) }
    for (c, loop) in graph.campLoops.enumerated() { for i in 0..<2 { cast("runner-\(c)-\(i)", .visitor, 60+c*2+i, .jog(c,i), loop[i * loop.count / 2]) } }
    let count = 5 + min(5, occupied.count / 4) + next.memoryBand
    for role in [AgentArchetype.researcher, .scholar] { let scholar = role == .scholar, partner = scholar ? "researcher" : "scholar"
      for i in 0..<(scholar ? (count + 1) / 2 : count) {
        let social = i < chatPairs.count, job: Job = social ? .social("\(partner)-\(i)", i) : .promenade(.district, i)
        cast("\(role.rawValue)-\(i)", role, i + (scholar ? 54 : 0), job, social ? seat(i, role) : nil) } }
    for i in 0..<4 { let job = Job.promenade(.park, i)
      cast("dogwalker-\(i)", .visitor, 42+i, job, stopOn(petNodes, 2*i))
      cast("corgi-\(i)", .corgi, i, job, stopOn(petNodes, 2*i+1)) }
    if agents.count != rosterCount || repairs != previous.repairDeployments { refresh() } }
  private func reviewOnlookers() {
    let incidents = evacuating ? [] : stimuli.stimuli.filter { $0.kind == .fire || $0.kind == .wreck || $0.kind == .outbreak }
    guard hasOnlookers || !incidents.isEmpty else { return }
    var taken: [(Stimulus, WatchPost)] = []
    func safe(_ p: WatchPost, _ s: Stimulus) -> Bool {
      let start = nodePoint(p.node)
      return (s.radius + 1...s.radius + 22).contains(p.foot.cityDistance(s.center)) && graph.permits(start, p.foot)
        && stimuli.threat(at: start) == nil && stimuli.isRefuge(p.foot, from: start) && stimuli.canTraverse(from: start, to: p.foot) }
    for a in roster { guard let (s, p) = a.watch else { continue }
      if a.free, a.closing == nil, a.deferred == nil, let live = incidents.first(where: {
        $0.kind == s.kind && $0.center.cityDistance(s.center) < 4 && safe(p, $0)
      }) { a.watch = (live, p); taken.append((live, p)); continue }
      a.watch = nil
      if a.deferred?.end == p.foot { a.deferred = nil }
      if a.free, a.closing == nil, !crossing(a) { begin(a) } else if a.free { a.arrival.dwell = 0 } }
    for s in incidents where !drivers.reduceMotion && taken.count < 16 {
      var needed = 4 - taken.count(where: { $0.0 == s })
      guard needed > 0 else { continue }
      let posts = watchPosts.lazy.filter { safe($0, s) }
        .map { ($0.foot.cityDistance(s.center), $0.node, $0) }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }
      let subject = s.kind == .fire ? "the fire" : s.kind == .wreck ? "the crash" : "the quarantine cordon"
      for (_, _, p) in posts where !taken.contains(where: { $0.1.foot.cityDistance(p.foot) < 1.8 }) {
        guard let a = nearest(56, { a, _ in
          guard a.free, a.watch == nil, a.closing == nil, !a.studying, !a.waiting, case let .promenade(c, _) = a.job, c != .park else { return nil }
          return a.point.cityDistance(p.foot)
        }), plan(a, .init(goal: p.node, reason: "Walking over to see \(subject)", arrival: .init(reason: "Watching \(subject)", emote: "emote.wonder"), end: p.foot)) else { continue }
        (a.watch, a.deferred) = ((s, p), nil); taken.append((s, p)); needed -= 1
        if needed == 0 || taken.count == 16 { break } } }
    hasOnlookers = !taken.isEmpty }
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
    if !evacuating || crew { begin(a) } }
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
  private func clear(_ p: Node, _ q: Node) -> Bool { stimuli.canTraverse(from: p.point, to: q.point) }
  private func healthy(_ n: Node) -> Bool { guard n.kind == .doorway, let p = n.plotID, plotByID[p]?.built == true else { return false }
    return drivers.ruinTiers[p] == nil && !drivers.drainedPlotIDs.contains(p) }
  private func route(_ a: Agent, goal: Int? = nil, nearby: Bool = false, owner: Int? = nil) -> [Int]? { let foot = a.point, primary = origin(a)
    if let goal, stimuli.isEmpty, !graph.hasClosures { return primary.flatMap { graph.path(from: $0, to: goal) } }
    func search(_ i: Int) -> [Int]? { let start = nodePoint(i)
      guard graph.permits(foot, start, exiting: true), stimuli.canTraverse(from: foot, to: start) else { return nil }
      if let goal { return graph.path(from: i, to: goal, allowingEdge: stimuli.isEmpty ? nil : clear) }
      if let owner, stimuli.isRefuge(nodePoint(owner), from: foot),
         let path = graph.path(from: i, to: owner, allowingEdge: clear) { return path }
      func refuge(_ n: Node) -> Bool { stimuli.isRefuge(n.point, from: foot) && [.sidewalk, .park, .apron, .doorway].contains(n.kind) }
      if !nearby {
        if let w = sanctuary, foot.cityDistance(w.center) <= w.radius + 14,
           let path = graph.pathToRefuge(from: i, allowingEdge: clear, reaching: { refuge($0) && w.center.cityDistance($0.point) <= w.radius }) { return path }
        if let path = graph.pathToRefuge(from: i, allowingEdge: clear, reaching: { refuge($0) && self.healthy($0) }) { return path } }
      return graph.pathToRefuge(from: i, allowingEdge: clear) { refuge($0) && $0.point.cityDistance(foot) > 1 } }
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
    if !rerouting && !stimuli.isEmpty && crossing(a) { (a.review, reviewCrossings) = (true, true) }
    else if plan(a, trip) { a.deferred = nil }
    else if !stimuli.isEmpty || graph.hasClosures { hold(a, .infinity, waiting: true) }
    else { (a.deferred, a.pose.reason) = (nil, trip.reason); hold(a) } }
  private func plan(_ a: Agent, _ trip: Trip) -> Bool { let end = nodePoint(trip.goal)
    guard stimuli.threat(at: trip.end ?? end) == nil, trip.end.map({
      graph.permits(end, $0) && stimuli.canTraverse(from: end, to: $0)
    }) != false, a.infection == nil, let path = route(a, goal: trip.goal) else { return false }
    a.pose.reason = trip.reason
    install(a, path, trip.arrival, trip.end)
    return true }
  private func current(_ a: Agent) -> Trip? { guard let end = a.route.last, let goal = a.goal else { return nil }
    return .init(goal: goal, reason: a.pose.reason, arrival: a.arrival, end: end.node == nil ? end.point : nil) }
  private func hold(_ a: Agent, _ dwell: Double = 2, waiting: Bool = false) {
    let reason = waiting ? "Waiting for a clear sidewalk" : a.pose.reason
    (a.node, a.route, a.pose, a.speed) = (origin(a), [], .init(reason: reason, dwell: dwell), waiting ? 0 : a.speed) }
  private func crossing(_ a: Agent) -> Bool { a.moving && !a.waiting && traffic.crosswalks.contains { $0.band.contains(a.point) } }
  private func allowsRemaining(_ a: Agent, _ allows: (CGPoint, CGPoint) -> Bool) -> Bool { var p = a.point
    for q in a.route.dropFirst(a.edge + 1) { guard allows(p, q.point) else { return false }
      p = q.point }
    return true }
  private func warded(_ p: CGPoint) -> Bool { sanctuary.map { p.cityDistance($0.center) <= $0.radius } == true }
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
    (a.speed, a.cheer, a.leap) = (0, nil, nil) }
  private func resume(_ a: Agent) { let trip = a.deferred
    (a.evacuation, a.refuge, a.deferred) = (nil, nil, nil)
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
    guard let court = stimuli.king?.court else { return hold(a, .infinity) }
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
      a.route.append((p, court.floor + CityVoxelEldritch.theaterRise(at: x), nil, previous.station + previous.point.cityDistance(p))) }
    if a.z == court.floor && x < 29 { waypoint(33, lane); waypoint(30, lane); waypoint(28, lane) }
    if a.z > court.floor && x > 33 { waypoint(28, y); waypoint(30, y); waypoint(33, y) }
    waypoint(x, y)
    sample(a) }
  private func infect(_ a: Agent, _ origin: String, _ strain: CityMutationStrain, turning: Bool = true) {
    interrupt(a, preserve: a.evacuation == nil)
    (a.evacuation, a.refuge) = (nil, nil)
    a.infection = .init(origin: origin, began: turning ? stepDate : .distantPast, strain: strain, nextRoute: turning ? stepDate + 0.58 : stepDate) }
  private static func infectedCell(_ p: CGPoint, _ field: WorldField, _ perimeter: CGRect) -> Int? {
    guard perimeter.contains(p), let i = field.index(p), field.infection[i] > 0, !field.blocksDriving(i) else { return nil }
    let flags = field.flags[i]
    return flags & (WorldField.walkable | WorldField.building | WorldField.riverWater) == WorldField.walkable ? i : nil }
  // Each leg stays in one open cell or crosses a single shared edge, never a diagonal corner.
  private static func outbreakPath(from p: CGPoint, to q: CGPoint, field: WorldField, perimeter: CGRect) -> Bool {
    guard let i = infectedCell(p, field, perimeter), let j = infectedCell(q, field, perimeter) else { return false }
    return abs(i % field.w - j % field.w) + abs(i / field.w - j / field.w) <= 1 }
  static func zombieTarget(from p: CGPoint, citizens: [CityAgentFrame], cars: CityVehicleFrame, field: WorldField, perimeter: CGRect,
                           allowing: (CGPoint) -> Bool) -> (id: String, point: CGPoint)? {
    var best: (String, CGPoint)?, reach: CGFloat = 16
    func consider(_ id: String, _ q: CGPoint, car: CityVehicle? = nil) {
      let d = p.cityDistance(q)
      guard d < reach || d == reach && best.map({ id < $0.0 }) == true, infectedCell(q, field, perimeter) != nil else { return }
      let end = car.map { v in let r = v.groundFootprint.cityInset(-0.25)
        return CGPoint(x: min(r.maxX, max(r.minX, p.x)), y: min(r.maxY, max(r.minY, p.y))) } ?? q
      if outbreakPath(from: p, to: end, field: field, perimeter: perimeter) {
        if allowing(end) { (reach, best) = (d, (id, end)) }; return }
      guard let start = infectedCell(p, field, perimeter), let goal = infectedCell(end, field, perimeter) else { return }
      var queue = [(start, start)], seen: Set<Int> = [start], cursor = 0
      while cursor < queue.count {
        let (cell, first) = queue[cursor]; cursor += 1
        if cell == goal { let step = first == goal ? end : field.center(first)
          if allowing(step) { (reach, best) = (d, (id, step)) }; return }
        field.neighbors(cell) { j in if seen.insert(j).inserted, infectedCell(field.center(j), field, perimeter) != nil {
            queue.append((j, cell == start ? j : first)) } } } }
    for b in citizens where b.state == .sprintPanic { consider(b.id, .init(x: b.x, y: b.y)) }
    func scan(_ vehicles: [CityVehicle]) { for v in vehicles where v.response == nil && (v.braking || v.parked) { consider(v.id, v.worldPosition, car: v) } }
    scan(cars.ambient); scan(cars.queue)
    for group in cars.commuteByPlotID.values { scan(group) }
    return best }
  private func pursue(_ a: Agent, to q: CGPoint, z: CGFloat) {
    (a.edge, a.distance, a.crossings, a.next, a.waiting) = (0, 0, [], 0, false)
    (a.goal, a.arrival, a.heading) = (a.node, .init(), a.facing(q))
    a.route = [(a.point, a.z, a.node, 0), (q, z, nil, a.point.cityDistance(q))] }
  private func gate(_ id: String, _ world: WorldSnapshot, _ r: CGRect) -> CGPoint {
    world.crews.first { $0.plot == id && $0.role == .military && $0.deployed }?.position(1)
      ?? world.containments[id]?.walls.first.map(world.field.center) ?? CGPoint(x: r.midX, y: r.maxY) }
  // Release runners on an open apron edge. Only a pursuing shambler can turn them.
  private func escape(_ id: String, _ world: WorldSnapshot, _ r: CGRect, _ zombies: [Agent]) -> Agent? {
    let f = world.field, checkpoint = gate(id, world, r)
    var best = CGFloat.infinity, run: (CGPoint, CGPoint, Int)?
    for a in zombies where a.infection?.origin == id && a.hit == nil {
      guard let j = f.index(a.point), f.plot[j] == f.ordinal[id] else { continue }
      f.neighbors(j) { k in
        let direction = a.point.cityUnit(to: f.center(k)), q = f.center(k).cityShift(direction, 0.85)
        let p = a.point.cityShift(direction, 2.15)
        guard a.point.cityDistance(q) >= 3, Self.infectedCell(q, f, r) != nil,
          !protected(p), !protected(q), graph.permits(a.point, q), stimuli.canTraverse(from: a.point, to: q) else { return }
        let crowded = zombies.contains { $0.point.cityDistance(p) < 1.45 }
        let cost = p.cityDistance(checkpoint) + (crowded ? 6 : 0) - 0.2 * (p.x + p.y)
        guard cost < best else { return }
        (best, run) = (cost, (p, q, k)) } }
    guard let (p, q, k) = run, let j = f.index(p) else { return nil }
    let a = Agent("evacuee:\(id):\(world.step)", .visitor, k, .activity, false)
    (a.point, a.z, a.plotID, a.evacuation) = (p, world.surfaceZ(ordinal: f.plot[j]), id, .shambler)
    a.activity = .init(kind: .egress, foot: .init(x: p.x, y: p.y, z: a.z), state: .sprintPanic, plotID: id, reason: "Escaping quarantine")
    pursue(a, to: q, z: world.surfaceZ(ordinal: f.plot[k]))
    a.speed = speed(a)
    return a }
  private func chase(_ cars: CityVehicleFrame, _ world: WorldSnapshot) -> Bool { var changed = false
    let f = world.field
    for a in roster {
      guard var i = a.infection, i.strain == .outbreak, a.hit == nil, let r = world.huntBounds(i.origin),
            let cell = Self.infectedCell(a.point, f, r), let zone = world.containments[i.origin] else { continue }
      let hunting = zone.phase == .seeded || zone.phase == .spreading
      func open(_ q: CGPoint) -> Bool { graph.permits(a.point, q) && !protected(q) && stimuli.canTraverse(from: a.point, to: q, infected: true) }
      if hunting, let key = i.target, let b = agents[key], b.evacuation != nil, b.moving, !b.waiting, !b.dog, !b.aboard,
         stepDate.timeIntervalSince(b.cured ?? .distantPast) > 4, a.point.cityDistance(b.point) <= 1.4,
         Self.outbreakPath(from: a.point, to: b.point, field: f, perimeter: r), open(b.point) {
        infect(b, i.origin, .outbreak); bites[i.origin, default: 0] += 1
        interrupt(a, preserve: false)
        (i.target, i.nextRoute) = (nil, stepDate + 0.2)
        a.infection = i; changed = true; continue }
      guard stepDate >= i.nextRoute, !a.moving || hunting || i.target != nil else { continue }
      let target = hunting ? Self.zombieTarget(from: a.point, citizens: frames, cars: cars, field: f, perimeter: r, allowing: open) : nil
      (i.target, i.nextRoute) = (target?.id, stepDate + 0.2); a.infection = i
      var destination = target?.point
      if destination == nil {
        if a.moving && hunting { continue }
        let checkpoint = gate(i.origin, world, r)
        a.tripIndex += 1
        var rng = SplitMix64(state: UInt64(truncatingIfNeeded: a.seed &+ a.tripIndex)), best = -CGFloat.infinity
        func consider(_ j: Int) {
          let p = f.center(j), q = CGPoint(x: p.x + CGFloat(rng.next() % 181) / 100 - 0.9, y: p.y + CGFloat(rng.next() % 181) / 100 - 0.9)
          guard Self.infectedCell(q, f, r) != nil, open(q), !roster.contains(where: { $0 !== a && $0.infection != nil && ($0.route.last?.point ?? $0.point).cityDistance(q) < 0.96 }) else { return }
          let score = CGFloat(rng.next() % 140) / 100 - q.cityDistance(checkpoint)
          if score > best { (best, destination) = (score, q) } }
        f.neighbors(cell, consider); consider(cell) }
      guard let q = destination, let j = f.index(q), a.point.cityDistance(q) > 0.05 else { continue }
      pursue(a, to: q, z: world.surfaceZ(ordinal: f.plot[j]))
      changed = true }
    return changed }
  private func reviewPopulation(_ world: WorldSnapshot?, reroute: Bool) {
    let abyss = stimuli.abyssEdge
    var zombies: [Agent] = [], abyssals = 0, rosterChanged = false
    for a in roster {
      if a.activity?.kind == .egress, a.infection == nil {
        let phase = a.plotID.flatMap { world?.containments[$0]?.phase }
        if !a.moving || !outbreak || phase != .spreading && phase != .seeded { agents[a.id] = nil; rosterChanged = true }
        continue }
      guard let i = a.infection, i.strain != .pallid else { continue }
      let active: Bool
      if i.strain == .abyssal { active = abyss != nil }
      else if let world, let perimeter = world.huntBounds(i.origin) {
        if let hit = a.hit, world.beat < hit + 0.45, perimeter.contains(a.point) { continue }
        active = a.hit == nil && (world.containments[i.origin]?.hordeSize ?? 0) > 0 && Self.infectedCell(a.point, world.field, perimeter) != nil
      } else { active = false }
      guard active && !warded(a.point) else {
        if a.activity?.kind == .egress { agents[a.id] = nil; rosterChanged = true }
        else { hold(a); (a.infection, a.cured, a.hit) = (nil, stepDate, nil); resume(a) }
        continue }
      zombies.append(a)
      if i.strain == .abyssal { abyssals += 1 } }
    func victim(_ a: Agent) -> Bool { a.infection == nil && !a.dog && !a.aboard && !a.courtier && !a.indoors &&
      stepDate.timeIntervalSince(a.cured ?? .distantPast) > 4 && !warded(a.point) }
    if let edge = abyss { while abyssals < 4 {
      guard let a = nearest(24, { a, _ in
        guard victim(a), abs(a.z) < 1.8, stimuli.affects(a.point, threat: .lagoon) else { return nil }
        return min(a.point.cityDistance(edge), stimuli.river.map { a.point.cityDistance($0) } ?? .infinity) + (a.seed & 3 == 1 ? 0 : 3)
      }) else { break }
      infect(a, "Abyss", .abyssal)
      abyssals += 1; zombies.append(a) } }
    if let world, outbreak {
      let f = world.field
      for (id, zone) in world.containments.sorted(by: { $0.key < $1.key }) {
        guard let r = world.huntBounds(id), zone.phase != .sweeping, zone.hordeSize > 0 else { continue }
        let release = max(nextEscape[id] ?? 0, zone.since + 0.5)
        if !drivers.reduceMotion, zone.phase == .seeded || zone.phase == .spreading,
           world.beat >= release, let a = escape(id, world, r, zombies) {
          (agents[a.id], nextEscape[id], rosterChanged) = (a, max(release + 1, world.beat + 0.7), true) }
        var missing = min(28 - zombies.count + abyssals, zone.hordeSize - zombies.count { $0.infection?.origin == id })
        guard missing > 0 else { continue }
        let stop = world.crews.first { $0.plot == id && $0.role == .military }?.route.last?.end ?? gate(id, world, r)
        let exits = zone.cells.filter { f.plot[$0] == f.ordinal[id] && Self.infectedCell(f.center($0), f, r) != nil && !protected(f.center($0)) }
          .sorted { f.center($0).cityDistance(stop) < f.center($1).cityDistance(stop) }
        let departing = zone.phase == .seeded && !zombies.contains { $0.infection?.origin == id } ? world.impacts[id]?.departing : nil
        var party = (departing ?? []).filter { agents[$0] == nil }.makeIterator()
        for k in 0..<(exits.count * 6) {
          if missing == 0 { break }
          let front = min(8, exits.count), cell = exits[k < front * 3 ? k % front : k % exits.count]
          let angle = CGFloat(cell + k / front) * 2.4, p = f.center(cell).cityShift(.init(dx: cos(angle), dy: sin(angle)), 0.91)
          guard r.contains(p), !protected(p), !zombies.contains(where: { $0.point.cityDistance(p) < 0.89 }) else { continue }
          let key = party.next() ?? "egress:\(id):\(world.step):\(k)", a = Agent(key, .researcher, k, .activity, false)
          (a.point, a.z, a.plotID) = (p, world.surfaceZ(ordinal: f.plot[cell]), id)
          a.activity = .init(kind: .egress, foot: .init(x: p.x, y: p.y, z: a.z), state: .shambleZombie, plotID: id, reason: "Displaced from quarantine", afloat: f.islands.contains(id))
          infect(a, id, .outbreak, turning: zone.open)
          agents[key] = a; zombies.append(a); missing -= 1; rosterChanged = true } } }
    if rosterChanged { refresh() }
    func alert(_ a: Agent) -> Evacuation? {
      if evacuating { return .global }
      if case let .stimulus(kind, origin)? = a.evacuation, stimuli.affects(origin, threat: kind) { return a.evacuation }
      if let threat = stimuli.threat(at: a.point) { return .stimulus(threat, a.point) }
      if !zombies.isEmpty, a.evacuation == .shambler, a.moving || a.indoors { return .shambler }
      return zombies.contains { $0.point.cityDistance(a.point) < 4.2 && stimuli.canTraverse(from: $0.point, to: a.point, infected: true) } ? .shambler : nil
    }
    reviewCrossings = false
    for dog in [false, true] { for a in dog ? pets : roster where a.dog == dog && !a.aboard && !a.courtier && a.infection == nil && a.activity?.kind != .egress {
        let warning = handler(a)?.evacuation ?? alert(a), checked = a.review
        a.review = crossing(a) && (checked || warning != nil || a.evacuation != nil)
        if a.review { reviewCrossings = true; continue }
        guard let warning else {
          if a.evacuation != nil { resume(a) }
          else if (reroute || checked), let trip = a.deferred { send(a, trip) }
          continue }
        let new = a.evacuation != warning, goal = handlerGoal(a)
        guard new || reroute || goal != nil && goal != a.refuge else { continue }
        if !new, let i = a.refuge, goal == nil || goal == i, !a.indoors || healthy(graph.nodes[i]),
           stimuli.isRefuge(nodePoint(i), from: a.point) { continue }
        let path = route(a, nearby: warning != .global, owner: goal)
        interrupt(a, preserve: a.evacuation == nil)
        (a.evacuation, a.refuge) = (warning, path?.last)
        if let path, let i = path.last {
          let inside = healthy(graph.nodes[i]), reason = inside ? "Sheltering indoors" : warded(nodePoint(i)) ? "Sheltering beside the Golem’s runestones" : "Taking cover away from danger"
          a.pose.reason = warning.reason
          install(a, path, .init(reason: reason, state: inside ? .wait : .cower))
          if a.moving { a.speed = speed(a) } } } } }
  private var rush: Bool { drivers.pendingGPU + drivers.pendingCPU > 0 }
  private func speed(_ a: Agent) -> CGFloat {
    if a.courtier { return a.infection == nil ? 3.4 : 0.78 + 0.23 * Motion.wave(a.distance, hz: 6 / .pi, phase: Double(a.seed & 7)) }
    if let i = a.infection { return i.strain == .outbreak ? (i.target == nil ? 3.2 : 5.4) : CityFantasyLayout.shambleSpeed * 2.35 }
    if a.activity?.kind == .egress { return 2 }
    if a.evacuation != nil { return a.dog ? 5.2 : 4.7 }
    if a.dog { return 2.15 }
    let base: CGFloat = switch a.job { case .jog: 3.4
    case .dispatched: 2.9
    case .promenade(.street, _): 1.9
    case .promenade(.park, _): 2.15
    default: a.role == .worker ? 2.4 : a.role == .courier ? (rush ? 3.2 : 2.5) : 2.25 }
    return base * drivers.pedestrianHurryFactor * workPace(a) }
  private func workPace(_ a: Agent) -> Double {
    guard let plot = a.plotID, !drivers.workerPace.isEmpty, !a.danger, a.managed || a.role == .worker || crewWalkers.contains(a.id) else { return 1 }
    return drivers.workerPace[plot] ?? 1 }
  private func celebrating(_ a: Agent, _ date: Date) -> Bool {
    drivers.celebrations.contains { (0...3.5).contains(date.timeIntervalSince($0.value)) && (plotByID[$0.key]?.bounds.cityDistance(to: a.point) ?? 7) <= 6 } }
  private func saucer(_ a: Agent) -> CGPoint? {
    a.watch == nil && ufoNotice?.contains(a.point) == true && !a.aboard && !a.indoors && stimuli.threat(at: a.point) == nil && !crossing(a) ? ufoNotice?.center : nil }
  private func golem(_ a: Agent) -> CGPoint? {
    guard let p = golemWatch, a.watch == nil, a.available, a.closing == nil, a.point.cityDistance(p) < 15, !crossing(a),
          !crewWalkers.contains(a.id), a.activity?.kind != .scaffold else { return nil }; return p }
  private func paused(_ a: Agent) -> Bool { if drivers.reduceMotion && !crewWalkers.contains(a.id) { return true }
    if a.danger || a.closing != nil { return false }
    return golem(a) != nil || saucer(a) != nil || a.dog && stepDate <= (a.leap ?? .distantPast)
      || stepDate <= (a.cheer ?? .distantPast) || celebrating(a, stepDate) }
  private func integrate(_ a: Agent, _ dt: Double) { var left = dt
    for _ in 0..<64 { guard left > 1e-7 else { break }
      if let last = a.route.last {
        let start = a.distance
        let walk = traffic.walk(a.crossings, next: &a.next, travelled: &a.distance, length: last.station, speed: speed(a), time: left, endingAt: stepDate)
        a.travelled += a.distance - start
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
          [.sidewalk, .apron].contains($0.kind) && box.cityDistance(to: $0.point) <= 4.5 && self.stimuli.threat(at: $0.point) == nil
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
      if i == 0 && even { go(a, port[.bench], "Walking the quay", 8, .sit, "Sitting on the quay bench") }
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
      let pool = c == .park ? petNodes : districtNodes.isEmpty ? streetIDs : districtNodes
      let salt = "\(c == .park ? "park" : a.id)#\(a.tripIndex)#\(i)", seed = unit(salt), start = (cityStableByteHash(salt) & Int.max) % max(1, pool.count)
      let goal = (0..<min(8, pool.count)).lazy.map { pool[(start + $0) % pool.count] }.filter { $0 != n }
        .min { nodePoint($0).cityDistance(a.point) < nodePoint($1).cityDistance(a.point) }
        ?? (c == .plaza ? stopOn(strollIDs, i + leg) : graph.neighbors[n].first)
      let sit = !a.dog && c != .park && goal.flatMap { benches[$0] } != nil
      let dwell = c == .park ? 0.7 + seed * 0.8 : sit ? 3 + seed * 3 : a.role == .visitor ? 1.1 + seed * 1.4 : 2.2 + seed * 3.2
      go(a, goal, c.rawValue, dwell, sit ? .sit : .idle)
    case let .jog(c, i):
      let loop = graph.campLoops[c], n = loop.count, offset = i * n / 2 + (i == 0 ? leg + 1 : -leg - 1)
      go(a, loop[(offset % n + n) % n], "Jogging around the campground", 0, .walk) } }
  private func publish(_ date: Date, infectedOnly: Bool = false) {
    // Chase changes existing actors in place after advance has published this roster.
    if !infectedOnly { frames.removeAll(keepingCapacity: true); frames.reserveCapacity(roster.count) }
    for (slot, a) in roster.enumerated() where !infectedOnly || a.infection?.strain == .outbreak {
      let rebirth = golem(a), incident = a.onlooker
      let focus = a.courtier && !a.moving ? stimuli.king?.court.throne : a.danger ? nil : incident ?? rebirth ?? saucer(a)
      let home = a.atHome, activity = home && a.free && a.closing == nil && rebirth == nil ? a.activity : nil
      let friend = a.pose.state == .chat ? a.pose.partner.flatMap { agents[$0] } : nil, talking = friend?.pose.state == .chat
      if talking, let b = friend { a.heading = a.point.cityDistance(b.point) > 0.05 ? a.facing(b.point) : a.role == .scholar ? .nw : .se }
      let heading = focus.map(a.facing) ?? a.heading, (state, emote, partner, reason) = presentation(a, date, home, focus != nil, talking)
      let walking = state == .walk || state == .hurry || state == .umbrellaWalk, effect: CityAgentEffect?
      if state == .mutateBurst, let i = a.infection { effect = .mutation(progress: max(0, date.timeIntervalSince(i.began)) / 0.58, strain: i.strain) }
      else if let age = a.cured.map(date.timeIntervalSince), (0..<1.15).contains(age) { effect = .restoration(progress: age / 1.15) } else { effect = nil }
      let lit = (a.role == .own && a.plotID != nil) || (a.role == .courier && a.seed & 1 == 0)
      let frame = CityAgentFrame(id: a.id, archetype: a.role, state: state, heading: heading, x: a.point.x, y: a.point.y, z: a.z,
        accentHue: a.hue, appearanceSeed: a.seed, reasonText: reason ?? a.pose.reason, carriesLantern: walking && !a.danger && lit,
        emote: emote, plotID: a.plotID, animationPhase: Double(a.seed & 0x3FFF) / 48, speed: drivers.reduceMotion || rebirth != nil || incident != nil ? 0 : a.speed,
        partnerID: partner ?? activity?.partnerID, seatedCamper: activity?.kind == .worksQueue && activity?.state == .sit,
        pendingJobID: a.activity?.jobID, effect: effect, activity: activity?.kind,
        angle: (a.courtier || incident != nil ? focus.map { CityVehicleHeading(direction: .init(dx: $0.x - a.point.x, dy: $0.y - a.point.y)).angle } : nil) ?? activity?.angle,
        opacity: effect != nil ? 1 : activity?.opacity ?? 1,
        shelteredIndoors: a.indoors || a.closing != nil && !a.moving, afloat: a.activity?.afloat == true && (!a.moving || a.activity?.kind == .egress), scaffoldLift: activity?.scaffoldLift,
        workPace: workPace(a), strain: a.infection?.strain, infectionOrigin: a.infection?.origin, travelled: a.travelled)
      if infectedOnly { frames[slot] = frame } else { frames.append(frame) } } }
  private func presentation(_ a: Agent, _ date: Date, _ home: Bool, _ watching: Bool, _ talking: Bool) -> (AgentState, String?, String?, String?) {
    let alarmIcon = "emote.alarm", heart = "emote.heart", p = a.pose
    if let i = a.infection {
      let burst = date.timeIntervalSince(i.began) < 0.58
      let text = switch i.strain { case .abyssal: "Abyssal shambler"; case .pallid: "Pallid-masked actor"; case .outbreak: "Shambler · \(label(i.origin))" }
      if i.strain == .pallid && p.state == .carcosaTrance { return (.carcosaTrance, nil, nil, "Bowing to the Yellow Sign") }
      return (burst ? .mutateBurst : i.strain == .pallid ? .shamblePallid : .shambleZombie, nil, i.target, text) }
    if a.courtier { return (p.state, a.moving ? "emote.wonder" : nil, nil, p.reason) }
    if let e = a.evacuation { if a.indoors { return (.wait, nil, nil, "Sheltering indoors") }
      if a.dog { return (.barkCorgi, alarmIcon, a.ownerID, "Barking and staying with their owner") }
      if a.moving { return (a.waiting || drivers.reduceMotion ? .cower : .sprintPanic, alarmIcon, nil, e.reason) }
      return (.cower, alarmIcon, nil, a.refuge == nil ? "Cowering without a clear route" : p.reason) }
    if !a.aboard { if a.jogger && !drivers.campJoggersActive { return (.idle, nil, nil, "Pausing the campground jog") }
      if a.onlooker != nil { return (.idle, p.emote, nil, nil) }
      if watching { return (a.dog ? .sit : .idle, "emote.wonder", nil, golem(a) != nil ? "Watching the Golem rise" : "Watching the lease tractor beam") }
      if a.closing != nil { return (a.moving && !a.waiting ? .walk : .wait, nil, nil, nil) }
      if a.dog && date <= (a.leap ?? .distantPast) { return (.cheer, heart, nil, "Leaping for joy") }
      if date <= (a.cheer ?? .distantPast) { return (.cheer, heart, nil, "Cheering") }
      if celebrating(a, date) { return (.cheer, a.seed & 1 == 0 ? heart : "emote.spark", nil, "Celebrating a finished job") } }
    if home || a.aboard, let c = a.activity { return (c.state, c.emote, c.partnerID, c.reason) }
    if a.moving { if drivers.reduceMotion { return (.idle, p.emote, nil, nil) }
      if a.waiting { return (.idle, nil, nil, "Waiting for the walk signal") }
      if drivers.pedestrianUmbrellas { return (a.role == .worker || a.role == .courier ? .hurry : a.dog ? .walk : .umbrellaWalk, p.emote, nil, nil) }
      switch a.job {
      case .dispatched, .ferryArrival, .jog: return (.hurry, p.emote, nil, nil)
      default: if a.role == .courier && rush { return (.hurry, p.emote, nil, nil) } } }
    if talking { return (.chat, a.role == .scholar ? heart : "emote.coffee", p.partner, nil) }
    if p.state == .chat, p.partner != nil { return (.idle, nil, nil, "Waiting for a friend") }
    return (p.state, p.emote, nil, nil) } }
enum CitizenLocation: Equatable, Sendable {
  case queued(String), travelling(String), walking(String), working(RoomID), cafe(String), repairing(String), sheltered(String), departing }
final class CrewLedger { private typealias Places = [String: CitizenLocation]
  struct Crew: Equatable, Sendable { let jobID: String, allocations: [Allocation], members: [String], own: Bool }
  private typealias Party = (plot: String, members: [String], guides: Int)
  private typealias Break = (plot: String, member: String, phase: Double, interval: Double)
  private struct Landing { let dropoff: CityVehicleSystem.Dropoff
    var arrived = Set<String>(), blocked = Set<String>(), complete = false }
  private struct Roster { var parties: [String: [Party]] = [:], followers: [String: ArraySlice<String>] = [:], queue: [PendingJob] = []
    var members: [String: [String]] = [:], indoor: [String: [String]] = [:], breaks: [Break] = [], operators = Set<String>(), own = Set<String>(), posts: Places = [:]
    var stalls = Set<String>() }
  private var roster = Roster(), outbound: [String: Crew] = [:], landings: [String: Landing] = [:]
  private var transit: Places = [:], duty: Places = [:], inVehicles: Places = [:], onFoot: Places = [:], onBreak: [String: String] = [:]
  private var nextBreakReview = -Double.infinity, startDate: Date?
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
  private(set) var workerPace: [String: Double] = [:], activeCrewByPlot: [String: Int] = [:], liveMemoryFill = 0.0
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
      if unknown > 0 { anonymous[id] = (0..<unknown).map { "capacity:\(id):\($0)" } } }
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
        if group.count > guides { r.followers[group[0]] = group.dropFirst(guides) } } }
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
        r.breaks.append((p, id, Motion.cycle(Double(cityStableByteHash(p) & 255), period: interval), interval)) } }
    for job in pending where next[job.id] == nil { let id = "crew:\(job.id):0"
      if telemetry.ledger.entries[job.id]?.isHighway ?? (job.queueKind == .gpu) { r.queue.append(job) }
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
    liveMemoryFill = measurements.values.reduce(0) { $0 + $1.fill } / Double(max(1, measurements.count))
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
         evacuating: Bool = false, agents: CityAgentSystem, at date: Date, beat: Double? = nil, reduceMotion: Bool = false,
         queueLedger: QueueLedger = .empty) -> [CityActivityCitizen] {
    var visible: [CityActivityCitizen] = [], walkers = Set<String>(), transport: Places = [:], routes: Places = [:], shifts: Places = [:]
    if agents !== previousAgents || agents.closureRevision != previousClosures {
      for job in landings.keys { landings[job]?.blocked.removeAll() }
      for car in shiftsByCar.keys { shiftsByCar[car]?.blocked.removeAll() }
      if agents !== previousAgents { onBreak.removeAll(); nextBreakReview = -.infinity }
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
    let open = !evacuating, stroll = open && !reduceMotion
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
      for j in roster.queue { guard let crew = crews[j.id], let id = crew.members.first, free(id) else { continue }
        guard let c = agents.waitingCitizen(id, job: j, slot: slot, own: crew.own, wait: queueLedger.entries[j.id]?.wait(at: date)) else { break }
        show(id, c.role, slot, c.pose, .queued("camp:\(slot)"))
        slot += 1 }
      for p in openCafes where policy.cafePatronOpacity > 0 && !roster.stalls.contains(p) {
        guard let seats = agents.cafeSeats[p], let group = roster.indoor[p], group.count >= 4 else { continue }
        var pool = group.lazy.filter(spare).makeIterator()
        for s in seats.prefix((group.count + 3) / 7) { guard let id = pool.next() else { break }
          var pose = s.pose
          pose.opacity = policy.cafePatronOpacity
          show(id, roster.own.contains(id) ? .own : .researcher, s.slot, pose, .cafe(s.id)) } } }
    if startDate == nil { startDate = date }
    let time = beat ?? date.timeIntervalSince(startDate ?? date)
    if stroll && !policy.zombieHour && !policy.wet && (time >= nextBreakReview || time < nextBreakReview - 2) { nextBreakReview = time + 2
      for (p, id, phase, period) in roster.breaks where free(id) {
        if Motion.cycle(time + phase, period: period) < 2.5, walk(id, p) { onBreak[id] = p } } }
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
    default: break } } }
  struct RowboatPose: Equatable { let position: CGPoint, angle, frame: Int }
  static func rowboatPose(time: TimeInterval, policy: CityWorldPolicy, riverAvoidance: CityRiverAvoidance? = nil) -> RowboatPose? {
    guard policy.rowboatActive else { return nil }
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
extension CityVoxelActors { func addAboard(_ s: CityWatercraftCrew.Station, to hull: inout CityVoxelStack, trim: CGFloat = 0) {
    let d = CityVoxelWatercraft.worldOffset(CGFloat(s.x), CGFloat(s.y), heading: trim), unit = Float(CityScale.groundTexelsPerWorldUnit)
    hull.add(build(), at: SIMD3(Float(d.dx) * unit, Float(d.dy) * unit, Float(s.z) * Float(CityVoxelWatercraft.scale)), reversed: s.sternFacing) } }
extension CityAgentSystem {
  static func watercraftCitizens(ferry: CityVehicle, rowboat: CityWatercraftCrew.RowboatPose?, directives: CityWorldDirectives) -> [CityActivityCitizen] {
    let f = directives.fantasy, alert = f.doomsday || f.cthulhu?.stage == .risen, heading = CityVoxelWatercraft.ferryHeading(ferry)
    func rider(_ s: CityWatercraftCrew.Station, _ i: Int, _ center: CGPoint, _ yaw: CGFloat, _ state: AgentState, _ text: String) -> CityActivityCitizen {
      let p = s.anchor(center: center, heading: yaw), angle = yaw + (s.sternFacing ? .pi : 0), h = CityVoxelStack.angleStep(heading: angle)
      let panic = alert || directives.hazards.threat(at: p.cityFoot) != nil
      return .init(id: s.id, role: .visitor, slot: i, pose: .init(kind: .watercraft, foot: p, state: panic ? .cower : state,
        heading: .from(dx: cos(angle), dy: sin(angle)), angle: h, emote: panic ? "emote.alarm" : nil, reason: panic ? "Taking cover aboard the boat" : text, afloat: true)) }
    var cast = CityWatercraftCrew.passengers.enumerated().map { rider($1, $0, ferry.worldPosition, heading, .wait, "Riding the river ferry") }
    if let b = rowboat { cast.append(rider(CityWatercraftCrew.rowing, 2, b.position, CityVoxelStack.heading(angleStep: b.angle), .sit, "Rowing around the lagoon")) }
    return cast } }
