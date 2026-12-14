import CoreGraphics
import Foundation

/// Scheduler and interaction inputs for the crowd. Geometry stays on
/// the nav graph; only these knobs retarget agents.
struct CityAgentDrivers: Sendable, Equatable {
    var pedestrianUmbrellas = false
    var pedestrianHurryFactor = 1.0
    var pendingGPU: Int = 0
    var pendingCPU: Int = 0
    var ownJobPlotIDs: [String] = []
    var activePlotIDs: [String] = []
    var drainedPlotIDs: [String] = []
    var civicPlotIDs: [String] = []
    var celebrations: [String: Date] = [:]
    var arrivals: [String: Date] = [:]
    var hotPlotIDs: [String] = []
    var ownJobIDsByPlot: [String: String] = [:]
    var pendingJobs: [PendingJob] = []
    var ownQueuedJob: PendingJob? = nil
    var events: [StampedWorldEvent] = []
    var eventSerial: Int = 0
    var reduceMotion: Bool = false
    /// Running jobs; more work brings more strollers onto the sidewalks.
    var runningJobs: Int = 0
    var campJoggersActive = true
    var celebrationPulse = 0.0
    var ruinTiers: [String: RuinTier] = [:]
    var repairDeployments: [String: CGPoint]? = nil
    /// The world ledger supplies job residents; autonomous park and municipal
    /// staff remain independent of scheduler population.
    var coupledCrew = false
}

enum AgentArchetype: String, CaseIterable, Sendable {
    case own, researcher, scholar, courier, worker, visitor, corgi
}

enum AgentState: String, CaseIterable, Sendable {
    case walk, umbrellaWalk, hurry, idle, chat, work, wait, sit, cheer, repair
    case sprintPanic, cower, mutateBurst, shambleZombie, carcosaTrance, studyInspect, workRepair, barkCorgi
}

enum CityAgentEffect: Sendable, Equatable {
    case mutation(progress: Double)
    case restoration(progress: Double)
}

enum CityAgentActivity: Sendable, Equatable {
    case picnic, kite, dogWalk, ballGame, gardening, cafe, worksQueue, scaffold, telemetry, watercraft
}

struct CityActivityActor: Sendable {
    let kind: CityAgentActivity
    var foot: CityWorldAnchor
    var state: AgentState
    var heading: AgentHeading = .se
    var angle: Int? = nil
    var plotID: String? = nil
    var partnerID: String? = nil
    var jobID: String? = nil
    var emote: String? = nil
    var opacity = 1.0
    var reason: String
    var footprint: CGRect? = nil
    var afloat = false
    var scaffoldLift: CityRenderer.ScaffoldLift? = nil
}

struct CityActivityCitizen: Sendable {
    let id: String
    let role: AgentArchetype
    let slot: Int
    var pose: CityActivityActor
}

struct CityPopulationConditions: Equatable {
    var dark = false
    var evacuating = false
    var ward: CityFantasyFrame.Golem? = nil

    var sanctuary: CityFantasyFrame.Golem? {
        guard let ward, ward.radius > 0, ward.ward > 0 || ward.runes > 0 else { return nil }
        return ward
    }
}

enum AgentHeading: String, CaseIterable, Sendable {
    case se, sw, ne, nw

    var isBack: Bool { self == .ne || self == .nw }

    /// Sprites are drawn facing screen-right. SW and NW look the other way.
    var flipX: Bool { self == .sw || self == .nw }

    /// World delta to the dominant isometric heading. +x is SE, +y is SW,
    /// -x is NW, -y is NE. An equal absolute tie follows x.
    static func from(dx: CGFloat, dy: CGFloat) -> AgentHeading {
        if abs(dx) < 0.000_001, abs(dy) < 0.000_001 { return .se }
        if abs(dx) >= abs(dy) {
            return dx >= 0 ? .se : .nw
        }
        return dy >= 0 ? .sw : .ne
    }
}

struct CityAgentFrame: Sendable, Equatable {
    let id: String
    let archetype: AgentArchetype
    let state: AgentState
    let heading: AgentHeading
    let x: CGFloat
    let y: CGFloat
    let z: CGFloat
    /// Appearance is independent of the villager's current assignment.
    let accentHue: Double
    let appearanceSeed: Int
    let reasonText: String
    let carriesLantern: Bool
    /// "emote.coffee" | "emote.heart" | "emote.spark" | "emote.clock" | nil
    let emote: String?
    let plotID: String?
    /// Seconds offset for sprite-sheet frame selection.
    let animationPhase: Double
    /// Current world units / s. Zero when the agent is not travelling this frame.
    let speed: CGFloat
    let partnerID: String?
    let seatedCamper: Bool
    let pendingJobID: String?
    var effect: CityAgentEffect? = nil
    var activity: CityAgentActivity? = nil
    var angle: Int? = nil
    var opacity = 1.0
    var shelteredIndoors = false
    var afloat = false
    var scaffoldLift: CityRenderer.ScaffoldLift? = nil
}

struct CityAgentSprite: Equatable {
    let candidates: [String]
    let flipX: Bool
    let wantsUmbrellaOverlay: Bool
}

enum CityAgentReaction: Sendable {
    case cheer
    case corgiLeap
}

/// Main-thread crowd. One agent is a small state machine: walk a graph polyline,
/// dwell, then pick the next leg from the current drivers. Seeds are the agent
/// id plus a leg counter — no clock and no global RNG.
final class CityAgentSystem {
    private struct PlotBox {
        var id: String
        var label: String
        var minX: CGFloat
        var minY: CGFloat
        var maxX: CGFloat
        var maxY: CGFloat
        var civic: Bool
        var hasBuilding: Bool
    }

    private struct Waypoint {
        var x: CGFloat
        var y: CGFloat
        var z: CGFloat
        var node: Int? = nil
    }

    private struct BenchAnchor {
        var node: Int
        var x: CGFloat
        var y: CGFloat
    }

    private struct Identity {
        let id: String
        let archetype: AgentArchetype
        let appearanceSeed: Int
        let accentHue: Double
        let animationPhase: Double
    }

    private enum AgentAssignment: Equatable {
        case own(plot: String, jobID: String?)
        case repair(plot: String)
        case hub(slot: Int)
        case courier(slot: Int)
        case stroll(slot: Int)
        /// Street stroller: wanders between sidewalk and crosswalk nodes.
        case sidewalkStroll(slot: Int)
        /// Camp jogger: laps the clearing loop `camp` of the nav graph.
        case jog(camp: Int, slot: Int)
        case portVisitor(slot: Int)
        case ferryArrival(plot: String)
        case corgi(slot: Int)
        case follow(operatorID: String, plot: String)
        case wander(slot: Int)
        case social(partner: String, slot: Int)
        case research(plot: String, jobID: String?)
        case camp(slot: Int, job: PendingJob?)
        case dispatched(plot: String, jobID: String)
        case crewBreak(plot: String)
        case activity
        case deployedRepair(plot: String)
    }

    private struct TripTarget {
        let goal: Int
        let reason: String
        let arrivalReason: String
        let dwell: TimeInterval
        let state: AgentState
        let emote: String?
        let partner: String?
        var finalPoint: CGPoint? = nil
    }

    private struct Shelter {
        let threat: CityPedestrianHazards.Threat
        let point: CGPoint

        var reason: String { threat.reason }
    }

    private enum Evacuation: Equatable {
        case global, king, shambler

        var reason: String {
            switch self {
            case .global: "Evacuating the city"
            case .king: "Keeping clear of the Yellow King"
            case .shambler: "Fleeing from a shambler"
            }
        }
    }

    private struct Infection {
        let origin: String
        let began: Date
        var target: String?
        var nextRoute: Date
    }

    private struct Agent {
        let identity: Identity
        var id: String { identity.id }
        var archetype: AgentArchetype { identity.archetype }
        var assignment: AgentAssignment
        var reasonText = ""
        var arrivalReasonText = ""
        var heading: AgentHeading = .sw
        var plotID: String?
        var partnerID: String?
        var x: CGFloat = 0
        var y: CGFloat = 0
        var z: CGFloat = 0
        var baseState: AgentState = .idle
        var emote: String?
        var modeTrip = false
        var waypoints: [Waypoint] = []
        var legLength: CGFloat = 0
        var legDist: CGFloat = 0
        var dwell: TimeInterval = .infinity
        var nodeID: Int?
        var destinationID: Int?
        var tripIndex = 0
        var latestCourierArrival: Date?
        var arrivalState: AgentState = .idle
        var arrivalEmote: String?
        var arrivalDwell: TimeInterval = .infinity
        var arrivalPartner: String?
        var reportedSpeed: CGFloat = 0
        /// Signalized crosswalk bands along the current trip, as distances
        /// along `waypoints` where the walker steps off and back on a curb.
        var crossings: [CityTrafficControl.WalkCrossing] = []
        var nextCrossing = 0
        var waitingForSignal = false
        var leapUntil: Date?
        var leapPlotID: String?
        var cheerUntil: Date?
        /// Startled by a shambler or scout: hurries off with a "!".
        var alarmUntil: Date?
        var deferredTrip: TripTarget?
        var shelter: Shelter?
        var reviewAfterCrossing = false
        /// The phenomenon this villager last set out to study.
        var studySite: CGPoint?
        var studyTrip = false
        var spilloutGoal: Int?
        var activity: CityActivityActor?
        var homeNode: Int?
        var infection: Infection?
        var curedAt: Date?
        var trance = false
        var evacuation: Evacuation?
        var evacuationGoal: Int?
        // A boat or elevated cradle carries its rider. A street path from
        // that foot position would teleport the rider over the gunwale/rail.
        var isAboard: Bool { activity?.kind == .watercraft || activity?.scaffoldLift != nil }
        var ignoresPopulationDangers: Bool { infection != nil || trance || evacuation != nil }
        var isIndoors: Bool { evacuation != nil && !modeTrip && evacuationGoal != nil && baseState == .wait }

        var isJogger: Bool {
            if case .jog = assignment { return true }
            return false
        }
    }

    private let campgrounds: [CGPoint]
    private let traffic: CityTrafficControl
    /// Clock of the step being integrated, for walk-signal checks.
    private var stepDate = Date.distantPast
    /// Sidewalk and crosswalk nodes strollers wander between.
    private let streetIDs: [Int]
    private let corgiActivities: [String: CityWorldDirector.ActivityScene]
    private let placementActivities: [String: CityWorldDirector.ActivityScene]
    struct CafeSeat {
        let id: String
        let slot: Int
        let pose: CityActivityActor
    }
    let cafeSeats: [String: [CafeSeat]]
    private lazy var leisureCitizens = makeLeisureCitizens()
    private let lamps: [CGPoint]
    private var warmLamps: [Int: [CGPoint]] = [:]
    private let graph: CityNavGraph
    private let plotByID: [String: PlotBox]
    private let gpuIDs: [String]
    private let strollIDs: [Int]
    private let wanderIDs: [Int]
    private let benches: [BenchAnchor]
    private let benchNodes: Set<Int>
    private let petNodes: [Int]
    private let campNodes: [Int]
    private let relaxationNodes: [Int]
    private let chatPairs: [(Int, Int)]
    private let worksNodes: [Int]
    private let plotPatrolNodes: [String: Int]
    private let spilloutNodes: [Int]
    private let ferryDestination: String?
    private var portOpen = false
    private var portDocked = false
    private var portDiverted = false
    private var landedThisCall = false
    private var portReviewPending = false
    private var celebrationOn = false

    private var drivers = CityAgentDrivers()
    private var hazards = CityPedestrianHazards()
    private var ufoNotice: CityUFOGroundNotice?
    private var hazardReviewPending = false
    private var conditions = CityPopulationConditions()
    private var nextPopulationReview = Date.distantPast
    private var outbreakSources: [String] = []
    private var seededSources = Set<String>()
    private var activityIDs = Set<String>()
    private var deployedRepairIDs = Set<String>()
    private var lampPower = CityBlockPower()
    private var lastConsumedEventSerial = 0
    private var eventOwnJobs: [String: String] = [:]
    private var eventJobs: [String: String] = [:]
    private var eventDrains = Set<String>()
    private var deliveryPlots: [String] = []
    private var priorityDeliveryCount = 0
    private var worksDestinations: [Int] = []
    private var crewWalkers = Set<String>()
    private var firstWalkStep: [String: Date] = [:]
    private var crewRosterChanged = false
    private var agents: [String: Agent] = [:]
    private var lastDate: Date?
    private var agentIDs: [String] = []
    private var corgiIDs: [String] = []
    private var workerCount = 2
    private var operatorCount = 1
    private var campSeatFreed = false
    private(set) var frames: [CityAgentFrame] = []

    init(scape: CityScape, graph: CityNavGraph, placement: CityPlacementPlan,
         campgrounds: [CGPoint] = []) {
        self.graph = graph
        self.campgrounds = campgrounds
        self.traffic = scape.trafficControl
        self.corgiActivities = placement.activities.filter { $0.value.kind == .picnic || $0.value.kind == .dogWalk }
        self.placementActivities = placement.activities
        self.lamps = scape.lamps.map { CGPoint(x: $0.0, y: $0.1) }
        self.cafeSeats = Self.makeCafeSeats(scape: scape)
        self.streetIDs = graph.nodes.compactMap { $0.kind == .sidewalk || $0.kind == .crosswalk ? $0.id : nil }
        let boxes = scape.plots.map { plot in
            PlotBox(
                id: plot.id,
                label: plot.node.name,
                minX: plot.x,
                minY: plot.y,
                maxX: plot.x + plot.w,
                maxY: plot.y + plot.d,
                civic: plot.isCivic,
                hasBuilding: !plot.buildings.isEmpty
            )
        }
        plotByID = Dictionary(uniqueKeysWithValues: boxes.map { ($0.id, $0) })
        gpuIDs = boxes.filter { !$0.civic }.map(\.id).sorted()
        let doors = graph.nodes.compactMap { $0.kind == .doorway ? $0.id : nil }
        let campSeatSet = Set(graph.campSeats)
        let seatingBySite = campgrounds.map { center in
            graph.campSeats.filter { id in
                let node = graph.nodes[id]
                return hypot(node.x - center.x, node.y - center.y) < 3
            }
        }
        var campSeats: [Int] = []
        for slot in 0..<(seatingBySite.map(\.count).max() ?? 0) {
            for site in seatingBySite where site.indices.contains(slot) {
                campSeats.append(site[slot])
            }
        }
        let parkIDs = graph.nodes.compactMap { $0.kind == .park && !campSeatSet.contains($0.id) ? $0.id : nil }
        let ground = graph.nodes.compactMap { node -> Int? in
            switch node.kind {
            case .sidewalk, .bridge, .crosswalk, .park: return node.id
            default: return nil
            }
        }
        strollIDs = parkIDs.count >= 2 ? parkIDs : ground
        var wander = doors
        var seenDoors = Set(doors)
        for id in parkIDs where seenDoors.insert(id).inserted {
            wander.append(id)
        }
        wanderIDs = wander.isEmpty ? ground : wander

        var benchList: [BenchAnchor] = []
        var benchSet = Set<Int>()
        for prop in placement.props {
            guard case .bench = prop.kind else { continue }
            let point = CGPoint(x: prop.x, y: prop.y)
            guard let id = graph.nearestNode(to: point, kinds: [.sidewalk, .apron, .park, .crosswalk, .doorway]) else { continue }
            let node = graph.nodes[id]
            guard hypot(node.x - prop.x, node.y - prop.y) < 2.5 else { continue }
            if benchSet.insert(id).inserted {
                benchList.append(BenchAnchor(node: id, x: prop.x, y: prop.y))
            }
        }
        benches = benchList
        benchNodes = benchSet

        var pets: [Int] = []
        var petSeen = Set<Int>()
        for key in placement.activities.keys.sorted() {
            guard let scene = placement.activities[key] else { continue }
            guard scene.kind == .picnic || scene.kind == .dogWalk else { continue }
            let point = CGPoint(x: scene.x, y: scene.y)
            guard let id = graph.nearestNode(to: point, kinds: [.park, .sidewalk, .apron, .doorway, .crosswalk]) else { continue }
            let node = graph.nodes[id]
            guard hypot(node.x - scene.x, node.y - scene.y) < 10 else { continue }
            if petSeen.insert(id).inserted { pets.append(id) }
        }
        if pets.isEmpty, let park = parkIDs.first ?? ground.first {
            pets = [park]
        }
        campNodes = campSeats
        var petCircuit = pets
        for id in pets {
            for next in graph.neighbors[id] where petSeen.insert(next).inserted {
                petCircuit.append(next)
            }
        }
        for id in campSeats where petSeen.insert(id).inserted { petCircuit.append(id) }
        petNodes = petCircuit.count >= 2 ? petCircuit : (parkIDs.isEmpty ? ground : parkIDs)
        var relaxation: [(id: Int, distance: CGFloat)] = []
        for id in Set(pets + parkIDs) {
            let node = graph.nodes[id]
            let station: CGFloat = min(1, max(0, (node.y - 28) / 112))
            let river = CityScape.riverCenter(station)
            relaxation.append((id, abs(node.x - river.x)))
        }
        relaxation.sort { lhs, rhs in
            if lhs.distance != rhs.distance { return lhs.distance < rhs.distance }
            return lhs.id < rhs.id
        }
        relaxationNodes = relaxation.isEmpty ? ground : relaxation.prefix(12).map { $0.id }
        chatPairs = Self.chatAnchors(graph: graph, candidates: benchList.map(\.node) + parkIDs + ground)
        let landings = graph.nodes.compactMap { $0.kind == .islandLanding ? $0.id : nil }
        worksNodes = landings.isEmpty ? (graph.transitHub.map { [$0] } ?? Array(ground.prefix(1))) : landings

        var patrol: [String: Int] = [:]
        for door in doors {
            let node = graph.nodes[door]
            guard let plot = node.plotID else { continue }
            let local = graph.neighbors[door].filter {
                let other = graph.nodes[$0]
                let distance = hypot(other.x - node.x, other.y - node.y)
                return distance >= 0.4 && distance <= 5
            }
            patrol[plot] = local.first(where: benchSet.contains) ?? local.first
                ?? graph.neighbors[door].first
        }
        plotPatrolNodes = patrol

        let gatheringKinds: Set<CityNavGraph.Kind> = [.park, .apron, .sidewalk]
        let cafes = scape.plots.flatMap(\.shops).filter { $0.kind == .cafe }.map { CGPoint(x: $0.x, y: $0.y) }
        let plazas = scape.plazas.map { CGPoint(x: $0.x, y: $0.y) }
        var gathering = Set<Int>()
        spilloutNodes = (cafes + plazas).compactMap { point in
            guard let target = graph.nearestNode(to: point, kinds: gatheringKinds) else { return nil }
            let node = graph.nodes[target]
            guard hypot(node.x - point.x, node.y - point.y) < 6, gathering.insert(target).inserted else { return nil }
            return target
        }
        ferryDestination = graph.waterfront[.pier].flatMap { id in
            let pier = graph.nodes[id]
            return doors.min { lhs, rhs in
                let a = graph.nodes[lhs], b = graph.nodes[rhs]
                return hypot(a.x - pier.x, a.y - pier.y) < hypot(b.x - pier.x, b.y - pier.y)
            }.flatMap { graph.nodes[$0].plotID }
        }
    }

    /// Steps every agent to `date`. The first call settles the roster in place.
    /// Later calls integrate `date - last`. Gaps over a couple of seconds fast-forward
    /// along the current polyline instead of teleporting.
    func advance(to date: Date, drivers input: CityAgentDrivers, hazards: CityPedestrianHazards = .init(),
                 ufoNotice: CityUFOGroundNotice? = nil, ferry: CityVehicleSystem.PortCall? = nil,
                 population: CityPopulationConditions = .init(), power: CityBlockPower = .init(),
                 policy: CityWorldPolicy? = nil, activityCitizens: [CityActivityCitizen] = []) {
        // The continuous envelope drives effects; only its rising edge
        // starts new crowd actions or changes the roster.
        let celebrationBegan = !celebrationOn && input.celebrationPulse > 0.2
        celebrationOn = input.celebrationPulse > 0.2
        var drivers = input
        drivers.celebrationPulse = 0
        stepDate = date
        let hazardChanged = self.hazards != hazards || (self.drivers.reduceMotion && !drivers.reduceMotion)
        let populationChanged = conditions != population || drivers.ruinTiers != self.drivers.ruinTiers
            || drivers.drainedPlotIDs != self.drivers.drainedPlotIDs
        let hadOutbreak = !outbreakSources.isEmpty
        self.ufoNotice = ufoNotice
        if let lastDate {
            let dt = date.timeIntervalSince(lastDate)
            if dt.isFinite, dt > 0 {
                var retiredAgent = false
                for id in agentIDs {
                    guard var agent = agents[id] else { continue }
                    let x = agent.x, y = agent.y
                    if !drivers.reduceMotion || crewWalkers.contains(id),
                       !agent.isJogger || agent.ignoresPopulationDangers || (self.drivers.campJoggersActive && drivers.campJoggersActive),
                       !isPaused(agent, at: date) {
                        // A cheer pauses the current trip rather than letting its
                        // whole elapsed interval catch up once the pose ends.
                        let start = crewWalkers.contains(id) ? firstWalkStep.removeValue(forKey: id) ?? lastDate : lastDate
                        let resumes = agent.shelter == nil && !agent.ignoresPopulationDangers
                            ? max(agent.cheerUntil ?? start, agent.leapUntil ?? start, start) : start
                        integrate(&agent, dt: min(dt, max(0, date.timeIntervalSince(resumes))))
                    }
                    let retire: Bool = switch agent.assignment {
                    case .stroll: id.hasPrefix("commuter-")
                    case .hub: id.hasPrefix("repair-crew-") && !agent.modeTrip && !agent.ignoresPopulationDangers
                    default: false
                    }
                    if retire {
                        agents.removeValue(forKey: id)
                        retiredAgent = true
                        continue
                    }
                    let moved = hypot(agent.x - x, agent.y - y)
                    agent.reportedSpeed = moved > 0.000_01 ? max(walkingSpeed(agent), moved / CGFloat(dt)) : 0
                    agents[id] = agent
                }
                if retiredAgent { refreshAgentIDs() }
            }
        }
        self.hazards = hazards
        conditions = population
        let hasPort = ferry != nil && graph.waterfront.count == CityVoxelWaterfront.Stop.allCases.count
        let needsRetarget = lastDate == nil || self.drivers != drivers || hasPort != portOpen
            || lastConsumedEventSerial != drivers.eventSerial || campSeatFreed
        portOpen = hasPort
        if needsRetarget {
            campSeatFreed = false
            let count = max(0, drivers.eventSerial - lastConsumedEventSerial)
            retarget(drivers: drivers, events: drivers.events.suffix(count), at: date)
            lastConsumedEventSerial = drivers.eventSerial
        }
        lampPower = power
        let activityRosterChanged = policy.map {
            updateActivities(policy: $0, extras: activityCitizens, at: date)
        } ?? false
        if let ferry, portOpen { samplePort(ferry, at: date) }
        if populationChanged || needsRetarget { updateOutbreakSources() }
        if populationChanged || hazardChanged || activityRosterChanged || needsRetarget || portReviewPending
            || (date >= nextPopulationReview && (conditions.evacuating || hazards.king != nil || !outbreakSources.isEmpty)) {
            portReviewPending = false
            reviewPopulation(at: date, changed: populationChanged || hazardChanged || (hadOutbreak && outbreakSources.isEmpty))
            nextPopulationReview = date.addingTimeInterval(0.24)
        }
        if !drivers.reduceMotion {
            reviewHazards(at: date, changed: hazardChanged || (needsRetarget && !hazards.isEmpty))
            if celebrationBegan { celebrate(at: date) }
        }
        if lastDate == nil {
            for id in agentIDs {
                guard var agent = agents[id], agent.modeTrip, !isPaused(agent, at: date),
                      drivers.campJoggersActive || !agent.isJogger else { continue }
                agent.reportedSpeed = walkingSpeed(agent)
                agents[id] = agent
            }
        }
        self.lastDate = date
        fixChatHeadings()
        publish(at: date)
    }

    func react(near point: CGPoint, radius: CGFloat, kind: CityAgentReaction, at date: Date) {
        let radius = max(0, radius)
        for id in agentIDs {
            guard var agent = agents[id], !agent.isAboard, !agent.ignoresPopulationDangers else { continue }
            let distance = hypot(agent.x - point.x, agent.y - point.y)
            guard distance <= radius else { continue }
            switch kind {
            case .corgiLeap:
                guard agent.archetype == .corgi else { continue }
                agent.leapUntil = date.addingTimeInterval(2.5)
                agent.leapPlotID = nil
            case .cheer:
                agent.cheerUntil = date.addingTimeInterval(2.5)
            }
            agents[id] = agent
        }
        publish(at: date)
    }

    private func samplePort(_ call: CityVehicleSystem.PortCall, at date: Date) {
        let wasDocked = portDocked
        let wasDiverted = portDiverted
        portDiverted = call == .diverted
        if case .docked = call { portDocked = true } else { portDocked = false }
        if !portDocked { landedThisCall = false }

        guard !drivers.reduceMotion else { return }
        if portDiverted && !wasDiverted, let entrance = graph.waterfront[.entrance] {
            for id in agentIDs {
                guard var agent = agents[id], agent.shelter == nil, !isCrossing(agent),
                      let node = routeOrigin(for: agent), graph.nodes[node].kind == .waterfront,
                      hypot(agent.x - CityVoxelWaterfront.pivot.x, agent.y - CityVoxelWaterfront.pivot.y) < 3
                else { continue }
                agent.alarmUntil = date.addingTimeInterval(4)
                agent.cheerUntil = nil
                head(&agent, to: entrance, reason: "Ferry diverted by the lagoon surge", dwell: 3, state: .wait)
                agents[id] = agent
            }
        }
        if portDocked && !wasDocked, let waiting = graph.waterfront[.waiting] {
            for id in agentIDs {
                guard var agent = agents[id], !agent.modeTrip, agent.nodeID == waiting, agent.baseState == .wait else { continue }
                agent.reasonText = "Watching the ferry unload"
                agent.dwell = 3
                agents[id] = agent
            }
        }

        // A service call admits one landside commuter. Starting at the
        // gate makes the first leg cross the gangway while it still exists.
        let passenger = "commuter-ferry"
        guard case let .docked(remaining) = call, remaining >= 1, !landedThisCall,
              agents[passenger] == nil, let pier = graph.waterfront[.pier], let plot = ferryDestination else { return }
        let start = CityVoxelWaterfront.boardingPoint
        assign(passenger, .researcher, slot: 80, .ferryArrival(plot: plot), at: pier,
               starting: Waypoint(x: start.x, y: start.y, z: CityVoxelWaterfront.boardingZ))
        landedThisCall = true
        portReviewPending = true
        refreshAgentIDs()
    }

    private func celebrate(at date: Date) {
        for id in corgiIDs {
            guard var agent = agents[id], !agent.ignoresPopulationDangers,
                  !isCrossing(agent), noticedUFO(agent) == nil else { continue }
            agent.leapUntil = max(agent.leapUntil ?? date, date.addingTimeInterval(2.5))
            agents[id] = agent
        }
        guard !drivers.pedestrianUmbrellas else { return }
        var occupied = Set<Int>()
        for id in agentIDs {
            guard var agent = agents[id], case .hub = agent.assignment, !agent.ignoresPopulationDangers,
                  agent.shelter == nil, !isCrossing(agent) else { continue }
            if let existing = agent.spilloutGoal { occupied.insert(existing); continue }
            var best: (node: Int, distance: CGFloat)?
            for node in spilloutNodes where !occupied.contains(node) && spilloutAllowed(at: node, tiers: drivers.ruinTiers) {
                let target = graph.nodes[node]
                let distance = hypot(target.x - agent.x, target.y - agent.y)
                if distance < (best?.distance ?? .infinity) { best = (node, distance) }
            }
            guard let goal = best?.node else { continue }
            occupied.insert(goal)
            agent.spilloutGoal = goal
            head(&agent, to: goal, reason: "Heading out to celebrate at the café and plaza",
                 arrivalReason: "Taking a celebratory café break", dwell: 9, state: .idle, emote: "emote.coffee")
            agents[id] = agent
        }
    }

    private func spilloutAllowed(at id: Int, tiers: [String: RuinTier]) -> Bool {
        let node = graph.nodes[id]
        for (plotID, tier) in tiers where tier != .quarantined {
            if let plot = plotByID[plotID], distance(plot, x: node.x, y: node.y) < 2 { return false }
        }
        return true
    }

    /// The checked sidewalk graph shared by every pedestrian.
    var navGraph: CityNavGraph { graph }

    /// Citizens within `radius` of `threat` flash a "!" and
    /// hurry along the graph to a sidewalk node farther from it.
    func startle(awayFrom threat: CGPoint, radius: CGFloat, reason: String, at date: Date) {
        var changed = false
        for id in agentIDs {
            guard var agent = agents[id], !agent.isAboard, !agent.ignoresPopulationDangers,
                  agent.shelter == nil, agent.deferredTrip == nil, !isCrossing(agent) else { continue }
            if let until = agent.alarmUntil, date < until { continue }
            let distance = hypot(agent.x - threat.x, agent.y - threat.y)
            guard distance <= radius else { continue }
            agent.alarmUntil = date.addingTimeInterval(4)
            if agent.archetype == .corgi {
                if let owner = agents[ownerID(for: agent)],
                   let goal = owner.evacuationGoal ?? routeOrigin(for: owner) {
                    head(&agent, to: goal, plot: agent.plotID, reason: "Barking and running to their owner", dwell: 4, state: .sit)
                }
                agents[id] = agent
                changed = true
                continue
            }
            var refuge: Int?
            var refugeDistance = distance + 1
            for node in streetIDs {
                let candidate = graph.nodes[node]
                let reach = hypot(candidate.x - agent.x, candidate.y - agent.y)
                guard reach >= 3, reach <= 9 else { continue }
                let away = hypot(candidate.x - threat.x, candidate.y - threat.y)
                if away > refugeDistance + 0.000_01 {
                    refuge = node
                    refugeDistance = away
                }
            }
            if let refuge {
                head(&agent, to: refuge, plot: agent.plotID, reason: reason, dwell: 3, state: .idle)
            }
            agents[id] = agent
            changed = true
        }
        if changed { publish(at: date) }
    }

    /// Villagers walk the graph to checked viewpoints around a phenomenon,
    /// never across the ring, impact site or other reserved ground.
    func gather(at site: CGPoint, spots: [CityFantasyLayout.StudySpot], radius: CGFloat,
                reason: String, at date: Date, archetypes: Set<AgentArchetype> = [.scholar, .researcher],
                linger: TimeInterval = 60) {
        var changed = false
        var taken = Set(agentIDs.compactMap { agents[$0]?.studySite == site ? $0 : nil })
        for spot in spots.dropFirst(taken.count) {
            let node = graph.nodes[spot.node]
            guard hazards.threat(at: spot.spot) == nil,
                  hazards.canTraverse(from: CGPoint(x: node.x, y: node.y), to: spot.spot) else { continue }
            var best: (id: String, score: CGFloat)?
            for id in agentIDs where !taken.contains(id) {
                guard let agent = agents[id], !agent.ignoresPopulationDangers, agent.activity == nil,
                      agent.shelter == nil, agent.deferredTrip == nil, !agent.studyTrip,
                      !isCrossing(agent), archetypes.contains(agent.archetype) else { continue }
                let distance = hypot(agent.x - site.x, agent.y - site.y)
                guard distance < radius else { continue }
                // Save the first viewpoint for an inquisitive corgi when
                // invited; later slots are shared by the nearest walkers.
                let score = distance - (taken.isEmpty && agent.archetype == .corgi ? radius : 0)
                if score < (best?.score ?? radius) { best = (id, score) }
            }
            guard let id = best?.id, var agent = agents[id] else { break }
            head(&agent, to: spot.node, plot: agent.plotID, reason: reason, dwell: linger,
                 state: .studyInspect, emote: "emote.wonder", finalPoint: spot.spot)
            guard agent.deferredTrip == nil, agent.destinationID == spot.node else { continue }
            taken.insert(id)
            agent.studySite = site
            agent.studyTrip = true
            agents[id] = agent
            changed = true
        }
        if changed { publish(at: date) }
    }

    func agentID(near point: CGPoint, radius: CGFloat) -> String? {
        let radius = max(0, radius)
        var best: String?
        var bestDistance = radius
        for frame in frames where frame.opacity > 0 && !frame.shelteredIndoors {
            let distance = hypot(frame.x - point.x, frame.y - point.y)
            guard distance <= radius + 0.000_01 else { continue }
            if distance < bestDistance - 0.000_01 || (abs(distance - bestDistance) <= 0.000_01 && (best == nil || frame.id < best!)) {
                bestDistance = distance
                best = frame.id
            }
        }
        return best
    }

    func reactToActivityCorgi(plotID: String, at date: Date) {
        guard let scene = corgiActivities[plotID] else { return }
        if lastDate == nil { advance(to: date, drivers: drivers) }
        var nearest: String?
        var best = CGFloat.infinity
        for id in agentIDs {
            guard let agent = agents[id], agent.archetype == .corgi else { continue }
            let distance = hypot(agent.x - scene.x, agent.y - scene.y)
            if id == "activity-\(plotID)-corgi" { nearest = id; break }
            if distance < best { best = distance; nearest = id }
        }
        guard let nearest, var agent = agents[nearest] else { return }
        agent.leapUntil = date.addingTimeInterval(2.8)
        agent.leapPlotID = plotID
        agents[nearest] = agent
        publish(at: date)
    }

    func corgiLeapingPlotIDs(at date: Date) -> Set<String> {
        var result = Set<String>()
        for id in corgiIDs {
            guard let agent = agents[id], let until = agent.leapUntil, date < until,
                  let plotID = agent.leapPlotID else { continue }
            result.insert(plotID)
        }
        return result
    }

    static func spriteCandidates(
        archetype: AgentArchetype,
        state: AgentState,
        heading: AgentHeading
    ) -> CityAgentSprite {
        if archetype == .corgi {
            let overlay = state == .umbrellaWalk
            let keys = overlay ? ["actor.researcher.umbrella", "prop.corgi.anim"] : ["prop.corgi.anim"]
            return CityAgentSprite(candidates: keys, flipX: heading.flipX, wantsUmbrellaOverlay: overlay)
        }
        let walk = walkKeys(archetype, back: heading.isBack)
        switch state {
        case .walk, .hurry, .sprintPanic, .shambleZombie, .barkCorgi:
            return CityAgentSprite(candidates: walk, flipX: heading.flipX, wantsUmbrellaOverlay: false)
        case .umbrellaWalk:
            return CityAgentSprite(
                candidates: ["actor.researcher.umbrella"] + walk,
                flipX: heading.flipX,
                wantsUmbrellaOverlay: true
            )
        case .idle, .chat, .mutateBurst, .carcosaTrance, .studyInspect:
            return pose(archetype, action: "idle", heading: heading)
        case .sit, .cower:
            return pose(archetype, action: "sit", heading: heading)
        case .wait:
            return pose(archetype, action: "wait", heading: heading)
        case .work, .repair, .workRepair:
            return pose(archetype, action: "work", heading: heading)
        case .cheer:
            return pose(archetype, action: "cheer", heading: heading)
        }
    }

    /// Walk sheets face the camera on SE/SW. NE/NW try a back cycle, then the front cycle.
    private static func walkKeys(_ archetype: AgentArchetype, back: Bool) -> [String] {
        switch archetype {
        case .own:
            return back
                ? ["actor.own.walkBack", "actor.own.walk", "actor.researcher.walk"]
                : ["actor.own.walk", "actor.researcher.walk"]
        case .researcher:
            return back
                ? ["actor.researcher.walkBack", "actor.researcher.walk"]
                : ["actor.researcher.walk"]
        case .scholar:
            return back
                ? ["actor.scholar.walkBack", "actor.researcher.walkBack", "actor.researcher.walk"]
                : ["actor.scholar.walk", "actor.researcher.walk"]
        case .courier:
            return back
                ? ["actor.courier.walkBack", "actor.agent.walk", "actor.researcher.walk"]
                : ["actor.courier.walk", "actor.agent.walk", "actor.researcher.walk"]
        case .worker:
            return back
                ? ["actor.worker.walkBack", "actor.worker.walk", "actor.researcher.walk"]
                : ["actor.worker.walk", "actor.researcher.walk"]
        case .visitor:
            return back
                ? ["actor.shopper.walkBack", "actor.shopper.walk", "actor.researcher.walk"]
                : ["actor.shopper.walk", "actor.researcher.walk"]
        case .corgi:
            return ["prop.corgi.anim"]
        }
    }

    /// Non-walk poses mirror `CityRenderer.actorSpriteCandidates`, with scholar,
    /// worker, and courier keys in front of the researcher fallbacks.
    private static func pose(_ archetype: AgentArchetype, action: String, heading: AgentHeading) -> CityAgentSprite {
        let keys: [String]
        switch archetype {
        case .own:
            keys = ["actor.own.\(action)", "actor.researcher.\(action)", "actor.own.walk", "actor.researcher.walk"]
        case .researcher:
            keys = ["actor.researcher.\(action)", "actor.researcher.walk"]
        case .scholar:
            keys = ["actor.scholar.\(action)", "actor.researcher.\(action)", "actor.researcher.walk"]
        case .courier:
            keys = ["actor.courier.\(action)", "actor.researcher.\(action)", "actor.agent.walk", "actor.researcher.walk"]
        case .worker where action == "work":
            keys = ["actor.worker.work", "actor.researcher.work", "actor.researcher.walk"]
        case .worker:
            keys = ["actor.worker.\(action)", "actor.researcher.\(action)", "actor.researcher.walk"]
        case .visitor:
            keys = ["actor.shopper.\(action)", "actor.researcher.\(action)", "actor.shopper.walk", "actor.researcher.walk"]
        case .corgi:
            keys = ["prop.corgi.anim"]
        }
        return CityAgentSprite(candidates: keys, flipX: heading.flipX, wantsUmbrellaOverlay: false)
    }

    // MARK: - Roster

    private static func makeCafeSeats(scape: CityScape) -> [String: [CafeSeat]] {
        var seats: [String: [CafeSeat]] = [:]
        for plot in scape.plots where !plot.isCivic {
            for (shopIndex, shop) in plot.shops.enumerated() where shop.kind == .cafe {
                let seating = CityPlacementResolver.cafeSeating(for: shop)
                let z = scape.groundZ(x: seating.table.x, y: seating.table.y)
                for (seat, point) in seating.patrons.enumerated() {
                    let dx = seating.table.x - point.x, dy = seating.table.y - point.y
                    seats[plot.id, default: []].append(.init(id: "cafe-\(plot.id)-\(shopIndex)-\(seat)", slot: seat,
                                          pose: .init(kind: .cafe, foot: .init(x: point.x, y: point.y, z: z), state: .sit,
                                                      heading: .from(dx: dx, dy: dy),
                                                      angle: CityVehicleHeading(direction: CGVector(dx: dx, dy: dy)).angle,
                                                      plotID: plot.id, reason: "Sitting outside the café",
                                                      footprint: CGRect(x: point.x - 0.42, y: point.y - 0.42,
                                                                        width: 0.84, height: 0.84))))
                }
            }
        }
        return seats
    }

    func waitingCitizen(_ id: String, job: PendingJob, slot: Int, own: Bool) -> CityActivityCitizen? {
        let target = campNodes.indices.contains(slot) ? campNodes[slot] : (slot == 0 ? graph.transitHub : nil)
        guard let target else { return nil }
        let node = graph.nodes[target]
        let camp = campgrounds.min { hypot($0.x - node.x, $0.y - node.y) < hypot($1.x - node.x, $1.y - node.y) }
        return .init(id: id, role: own ? .own : .researcher, slot: slot,
                     pose: .init(kind: .worksQueue, foot: .init(x: node.x, y: node.y, z: node.z),
                                 state: campNodes.isEmpty ? .wait : .sit,
                                 heading: camp.map { .from(dx: $0.x - node.x, dy: $0.y - node.y) } ?? .se,
                                 jobID: job.id, emote: slot.isMultiple(of: 2) ? "emote.clock" : "emote.coffee",
                                 reason: waitingReason(job)))
    }

    private func makeLeisureCitizens() -> [CityActivityCitizen] {
        var citizens: [CityActivityCitizen] = []
        for plot in placementActivities.keys.sorted() {
            guard let scene = placementActivities[plot] else { continue }
            let prefix = "activity-\(plot)"
            func add(_ part: String, _ kind: CityAgentActivity, _ state: AgentState, _ reason: String,
                     x: CGFloat = 0, y: CGFloat = 0, heading: AgentHeading = .se,
                     role: AgentArchetype = .visitor, owner: String? = nil) {
                citizens.append(.init(id: "\(prefix)-\(part)", role: role, slot: citizens.count,
                                      pose: .init(kind: kind, foot: .init(x: scene.x + x, y: scene.y + y, z: scene.z),
                                                  state: state, heading: heading, plotID: plot, partnerID: owner,
                                                  reason: reason, footprint: scene.footprint)))
            }
            switch scene.kind {
            case .picnic:
                for (slot, sitter) in CityRenderer.picnicSitters.enumerated() {
                    add("sitter-\(slot)", .picnic, .sit, "Picnicking on the lawn", x: sitter.dx, y: sitter.dy,
                        heading: .from(dx: sitter.faceX, dy: -sitter.dy))
                }
                let dog = CityRenderer.picnicCorgiOffset
                add("corgi", .picnic, .sit, "Sitting beside the picnic", x: dog.x, y: dog.y,
                    role: .corgi, owner: "\(prefix)-sitter-0")
            case .kite:
                add("flyer", .kite, .idle, "Flying a kite")
            case .ballGame:
                let reach = CityRenderer.ballGameReach
                add("player-0", .ballGame, .idle, "Playing catch", x: -reach)
                add("player-1", .ballGame, .idle, "Playing catch", x: reach, heading: .nw)
            case .gardening:
                add("gardener", .gardening, .work, "Tending the garden")
            case .dogWalk:
                add("owner", .dogWalk, .walk, "Walking the corgi")
                add("corgi", .dogWalk, .walk, "Trotting beside their owner", role: .corgi, owner: "\(prefix)-owner")
            }
        }
        return citizens
    }

    /// The short connector from an authored activity to a checked walkway.
    /// Own seating and lawn footprints can be left, never other hard geometry.
    private func activityAccess(_ pose: CityActivityActor) -> Int? {
        guard !pose.afloat else { return nil }
        let foot = CGPoint(x: pose.foot.x, y: pose.foot.y)
        let exit = pose.footprint?.insetBy(dx: -0.26, dy: -0.26)
        let kinds: Set<CityNavGraph.Kind> = [.sidewalk, .apron, .park, .doorway, .transit, .islandLanding]
        func connects(_ node: CityNavGraph.Node) -> Bool {
            let target = CGPoint(x: node.x, y: node.y)
            guard hypot(target.x - foot.x, target.y - foot.y) <= 12 else { return false }
            var origin = foot
            if let exit, exit.contains(foot) {
                let dx = target.x - foot.x, dy = target.y - foot.y
                let tx = dx == 0 ? .infinity : ((dx > 0 ? exit.maxX : exit.minX) - foot.x) / dx
                let ty = dy == 0 ? .infinity : ((dy > 0 ? exit.maxY : exit.minY) - foot.y) / dy
                let t = min(tx, ty) + 0.0001
                guard t <= 1 else { return false }
                origin = CGPoint(x: foot.x + dx * t, y: foot.y + dy * t)
            }
            return graph.isClear(segmentFrom: origin, to: target)
        }
        if let nearest = graph.nearestNode(to: foot, kinds: kinds), connects(graph.nodes[nearest]) { return nearest }
        var nearest: (id: Int, distance: CGFloat)?
        for node in graph.nodes where kinds.contains(node.kind) {
            let dx = node.x - foot.x, dy = node.y - foot.y
            let distance = dx * dx + dy * dy
            if distance < (nearest?.distance ?? 144), connects(node) { nearest = (node.id, distance) }
        }
        return nearest?.id
    }

    private func hasActivityPose(_ agent: Agent) -> Bool {
        guard let pose = agent.activity, !agent.modeTrip else { return false }
        if agent.homeNode == nil { return true }
        return agent.nodeID == agent.homeNode
            && hypot(agent.x - pose.foot.x, agent.y - pose.foot.y) < (pose.kind == .dogWalk ? 2.5 : 0.65)
    }

    private func updateActivities(policy: CityWorldPolicy, extras: [CityActivityCitizen], at date: Date) -> Bool {
        var changed = false
        let time = drivers.reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        func update(_ citizen: CityActivityCitizen) {
            let id = citizen.id
            var pose = citizen.pose
            if pose.kind == .dogWalk, let plot = pose.plotID {
                let phase = time * 0.45 + Double(cityStableByteHash("\(plot)-dog") % 13)
                let dog = citizen.role == .corgi
                let angle = phase + (dog ? CityRenderer.dogWalkLead : 0)
                let spread = dog ? CityRenderer.dogWalkSpread : 1
                let orbit = CityRenderer.dogWalkOrbit
                pose.foot = .init(x: pose.foot.x + CGFloat(cos(angle)) * orbit.width * spread,
                                  y: pose.foot.y + CGFloat(sin(angle)) * orbit.height * spread, z: pose.foot.z)
                let dx = -orbit.width * CGFloat(sin(angle)), dy = orbit.height * CGFloat(cos(angle))
                pose.heading = .from(dx: dx, dy: dy)
                pose.angle = CityVehicleHeading(direction: CGVector(dx: dx, dy: dy)).angle
            } else if pose.kind == .kite, !drivers.reduceMotion, let plot = pose.plotID,
                      sin(time * 0.9 + Double(cityStableByteHash("\(plot)-kite").magnitude % 7)) > 0.75 {
                pose.state = .cheer
            }
            if var agent = agents[id], agent.activity?.kind == pose.kind, agent.archetype == citizen.role,
               (agent.activity?.scaffoldLift == nil) == (pose.scaffoldLift == nil) {
                let atHome = hasActivityPose(agent)
                agent.activity = pose
                if agent.isAboard || (atHome && !agent.ignoresPopulationDangers && agent.shelter == nil
                    && agent.alarmUntil.map({ $0 <= date }) != false) {
                    placeAtActivity(&agent, pose: pose)
                }
                agents[id] = agent
            } else {
                let access = pose.scaffoldLift == nil ? activityAccess(pose) : nil
                let identity = makeIdentity(id, role: citizen.role, slot: citizen.slot)
                var agent = Agent(identity: identity, assignment: .activity)
                agent.activity = pose
                agent.homeNode = access
                agent.nodeID = access
                placeAtActivity(&agent, pose: pose)
                agents[id] = agent
                changed = true
            }
        }
        for var citizen in leisureCitizens {
            if let plot = citizen.pose.plotID, lampPower.stage(for: plot).removesBuildings {
                if agents.removeValue(forKey: citizen.id) != nil { changed = true }
                continue
            }
            citizen.pose.opacity = citizen.pose.kind == .kite && !policy.kitesFlying ? 0 : policy.lawnLeisureOpacity
            if citizen.pose.plotID.flatMap({ drivers.ruinTiers[$0] })?.dark == true { citizen.pose.opacity = 0 }
            update(citizen)
        }
        var live = Set<String>()
        live.reserveCapacity(extras.count)
        for citizen in extras {
            if let plot = citizen.pose.plotID, lampPower.stage(for: plot).removesBuildings { continue }
            if live.insert(citizen.id).inserted { update(citizen) }
        }
        for id in activityIDs where !live.contains(id) {
            guard var agent = agents[id], agent.activity != nil else { continue }
            let point = CGPoint(x: agent.x, y: agent.y)
            let nearbyKing = hazards.king.map { king in
                hypot(point.x - king.center.x, point.y - king.center.y) <= king.radius + Self.kingReach
            } ?? false
            if !drivers.coupledCrew && !agent.isAboard && (agent.ignoresPopulationDangers || conditions.evacuating || nearbyKing || hazards.threat(at: point) != nil) {
                agent.activity?.opacity = 0
                live.insert(id)
                agents[id] = agent
            } else {
                agents.removeValue(forKey: id)
                changed = true
            }
        }
        activityIDs = live
        if changed { refreshAgentIDs() }
        return changed
    }

    private func placeAtActivity(_ agent: inout Agent, pose: CityActivityActor) {
        agent.x = pose.foot.x
        agent.y = pose.foot.y
        agent.z = pose.foot.z
        agent.heading = pose.heading
        agent.baseState = pose.state
        agent.plotID = pose.plotID
        agent.emote = pose.emote
        agent.reasonText = pose.reason
        agent.dwell = .infinity
    }

    private func updateRepairDeployments(_ deployments: [String: CGPoint]) {
        for plot in deployedRepairIDs where deployments[plot] == nil {
            let id = "repair-crew-\(plot)"
            if var agent = agents[id] {
                reassign(&agent, .hub(slot: agent.identity.appearanceSeed & 3))
                agents[id] = agent
            }
        }
        for plot in deployments.keys.sorted() where !deployedRepairIDs.contains(plot) {
            guard let access = deployments[plot],
                  let origin = graph.nearestNode(to: access, kinds: [.sidewalk, .apron, .crosswalk]) else { continue }
            let id = "repair-crew-\(plot)"
            let node = graph.nodes[origin]
            let point = graph.isClear(segmentFrom: access, to: CGPoint(x: node.x, y: node.y))
                ? Waypoint(x: access.x, y: access.y, z: node.z) : nodeWaypoint(origin)
            assign(id, .worker, slot: cityStableByteHash(plot) & 7, .deployedRepair(plot: plot),
                   at: origin, starting: point)
        }
        deployedRepairIDs = Set(deployments.keys)
    }

    private func retarget(drivers next: CityAgentDrivers, events: ArraySlice<StampedWorldEvent>, at date: Date) {
        let previous = drivers
        drivers = next
        guard !graph.nodes.isEmpty else { return }
        let rosterCount = agents.count

        // The snapshot is authoritative when a formerly listed plot drops out.
        // Edges also cover the interval before the next complete snapshot.
        for plot in previous.ownJobPlotIDs where !next.ownJobPlotIDs.contains(plot) {
            eventOwnJobs.removeValue(forKey: plot)
        }
        for plot in previous.activePlotIDs where !next.activePlotIDs.contains(plot) {
            eventJobs.removeValue(forKey: plot)
        }
        var dispatched: [(ClusterJob, String)] = []
        var completedOwn = Set<String>()
        var queuedEdges: [PendingJob] = []
        for plot in previous.drainedPlotIDs where !next.drainedPlotIDs.contains(plot) {
            eventDrains.remove(plot)
        }
        var recovered = Set<String>()
        var hotEdges: [String] = []
        for stamped in events {
            switch stamped.event {
            case let .jobQueued(job) where job.queueKind != .cpu:
                queuedEdges.append(job)
            case let .jobStarted(job, plots, fromQueue, isOwn):
                let known = knownPlots(plots, limit: plots.count)
                for plot in known {
                    eventJobs[plot] = job.id
                    if isOwn { eventOwnJobs[plot] = job.id }
                }
                if fromQueue, !isOwn, let plot = known.first {
                    dispatched.append((job, plot))
                }
            case let .jobCompleted(job, plots, _, isOwn, _):
                removeJob(job.id, from: plots)
                if isOwn, date.timeIntervalSince(stamped.date) <= 3.5 {
                    completedOwn.formUnion(plots)
                }
            case let .jobFailedOrCancelled(job, plots, _):
                removeJob(job.id, from: plots)
            case let .nodeStateChanged(plot, _, _, _) where stamped.event.isRecovery:
                recovered.insert(plot)
                eventDrains.remove(plot)
            case let .nodeStateChanged(plot, _, to, _) where to == .drain:
                recovered.remove(plot)
                if plotByID[plot]?.civic == false { eventDrains.insert(plot) }
            case let .nodeThermalHot(plot, _, _):
                hotEdges.append(plot)
            default: break
            }
        }
        let activePlots = knownPlots(next.activePlotIDs + next.ownJobPlotIDs + eventJobs.keys.sorted(), limit: gpuIDs.count)
        let ownPlots = next.coupledCrew ? [] : knownPlots(next.ownJobPlotIDs + eventOwnJobs.keys.sorted(), limit: 4)
        let hot = Set(next.hotPlotIDs + hotEdges)
        let own = Set(ownPlots)
        deliveryPlots = activePlots.sorted { lhs, rhs in
            let l = deliveryPriority(lhs, hot: hot, own: own)
            let r = deliveryPriority(rhs, hot: hot, own: own)
            if l != r { return l > r }
            let left = next.arrivals[lhs] ?? .distantPast
            let right = next.arrivals[rhs] ?? .distantPast
            return left != right ? left > right : lhs < rhs
        }
        priorityDeliveryCount = deliveryPlots.prefix {
            deliveryPriority($0, hot: hot, own: own) > 0
        }.count
        worksDestinations = next.civicPlotIDs.compactMap { graph.islandLanding(forPlot: $0) }
        if worksDestinations.isEmpty { worksDestinations = worksNodes }

        let settled = lastDate == nil && events.isEmpty
        operatorCount = next.coupledCrew ? 0 : max(operatorCount, ownPlots.count)
        var unclaimed = ownPlots
        var stableOwnPlots: [Int: String] = [:]
        for slot in 0..<operatorCount {
            if let existing = agents["own-\(slot)"], case let .own(plot, _) = existing.assignment,
               let index = unclaimed.firstIndex(of: plot) {
                stableOwnPlots[slot] = unclaimed.remove(at: index)
            }
        }
        let ownQueued = next.ownQueuedJob
        var followed: (id: String, plot: String)?
        for slot in 0..<operatorCount {
            let id = "own-\(slot)"
            let oldPlot = agents[id].flatMap { targetPlot($0.assignment) }
            let plot = stableOwnPlots[slot] ?? (unclaimed.isEmpty ? nil : unclaimed.removeFirst())
            if let plot {
                let assignment = AgentAssignment.own(plot: plot, jobID: next.ownJobIDsByPlot[plot] ?? eventOwnJobs[plot])
                assign(id, .own, slot: slot, assignment, at: settled ? graph.doorway(forPlot: plot) : leisureNode(slot))
                if followed == nil { followed = (id, plot) }
            } else if slot == 0, let ownQueued {
                assign(id, .own, slot: slot, .camp(slot: 0, job: ownQueued), at: campNodes.first ?? campNode(0))
            } else {
                assign(id, .own, slot: slot, .stroll(slot: slot), at: leisureNode(slot))
            }
            if let oldPlot, completedOwn.contains(oldPlot) {
                agents[id]?.cheerUntil = date.addingTimeInterval(2.5)
            }
        }

        let quarantined = next.ruinTiers.keys.filter { next.ruinTiers[$0] == .quarantined }.sorted()
        let drains = next.drainedPlotIDs + eventDrains.sorted()
        // Standalone crowds without a fleet still accept scheduler drain edges.
        // A coupled world waits for the truck's actual curb/stall handoff.
        let repairs = next.repairDeployments == nil ? knownPlots(quarantined + drains.filter {
            !recovered.contains($0) && next.ruinTiers[$0] == nil
        }, limit: 5) : []
        updateRepairDeployments(next.repairDeployments ?? [:])
        let labor = repairs.map { AgentAssignment.repair(plot: $0) }
        workerCount = max(workerCount, labor.count)
        var remainingLabor = labor
        var stableLabor: [Int: AgentAssignment] = [:]
        for slot in 0..<workerCount {
            if let job = agents["worker-\(slot)"]?.assignment, let index = remainingLabor.firstIndex(of: job) {
                stableLabor[slot] = remainingLabor.remove(at: index)
            }
        }
        for slot in 0..<workerCount {
            let job = stableLabor[slot] ?? (remainingLabor.isEmpty ? .hub(slot: slot) : remainingLabor.removeFirst())
            let origin = settled ? targetPlot(job).flatMap { graph.doorway(forPlot: $0) } : nil
            let id = "worker-\(slot)"
            assign(id, .worker, slot: slot, job, at: origin ?? worksNode(slot))
            if var agent = agents[id], let goal = agent.spilloutGoal,
               next.pedestrianUmbrellas || !spilloutAllowed(at: goal, tiers: next.ruinTiers) {
                beginNextLeg(&agent)
                agents[id] = agent
            }
        }

        for slot in 0..<2 {
            let id = "courier-\(slot)"
            assign(id, .courier, slot: slot, .courier(slot: slot), at: worksNode(slot))
            guard var agent = agents[id], let plot = agent.plotID, !deliveryPlots.contains(plot) else { continue }
            beginCourierLeg(&agent, slot: slot, returnToWorks: false)
            agents[id] = agent
        }
        for slot in 0..<3 {
            if portOpen, slot < 2 {
                let stop: CityVoxelWaterfront.Stop = slot == 0 ? .bench : .waiting
                assign("visitor-\(slot)", .visitor, slot: slot, .portVisitor(slot: slot), at: graph.waterfront[stop])
            } else {
                assign("visitor-\(slot)", .visitor, slot: slot, .stroll(slot: slot), at: leisureNode(slot))
            }
        }
        // Street strollers walk the same checked sidewalks as everyone else;
        // the crowd thickens with running work.
        var retiredStroller = false
        let strollerCount = streetIDs.isEmpty ? 0 : Self.strollerCount(runningJobs: next.coupledCrew ? 0 : next.runningJobs)
        for slot in 0..<Self.maximumStrollers {
            let id = "stroller-\(slot)"
            if slot < strollerCount {
                assign(id, .visitor, slot: slot + 40, .sidewalkStroll(slot: slot),
                       at: streetIDs[(slot * 7_919) % streetIDs.count])
            } else if agents.removeValue(forKey: id) != nil {
                retiredStroller = true
            }
        }
        // Two joggers lap each camp clearing in opposite directions.
        for (camp, loop) in graph.campLoops.enumerated() {
            for slot in 0..<2 {
                assign("runner-\(camp)-\(slot)", .visitor, slot: 60 + camp * 2 + slot, .jog(camp: camp, slot: slot),
                       at: loop[(slot * loop.count / 2) % loop.count])
            }
        }
        let researcherCount = min(12, max(4, gpuIDs.count / 6))
        let scholarCount = min(6, max(2, researcherCount / 2))
        let peerPlots = next.coupledCrew ? [] : deliveryPlots.filter { !own.contains($0) }
        for slot in 0..<researcherCount {
            let job: AgentAssignment
            if slot < scholarCount, slot < chatPairs.count, slot < 2 {
                job = .social(partner: "scholar-\(slot)", slot: slot)
            } else if !peerPlots.isEmpty {
                let plot = peerPlots[slot % peerPlots.count]
                job = .research(plot: plot, jobID: eventJobs[plot])
            } else {
                job = .wander(slot: slot)
            }
            let origin = socialSeat(job, archetype: .researcher) ?? leisureNode(slot)
            assign("researcher-\(slot)", .researcher, slot: slot, job, at: origin)
        }
        for slot in 0..<scholarCount {
            let job: AgentAssignment
            if slot < chatPairs.count, slot < 2 {
                job = .social(partner: "researcher-\(slot)", slot: slot)
            } else {
                job = .wander(slot: slot + 100)
            }
            let origin = socialSeat(job, archetype: .scholar) ?? leisureNode(slot + 5)
            assign("scholar-\(slot)", .scholar, slot: slot, job, at: origin)
        }

        let petCount = min(4, max(1, petNodes.count))
        for slot in 0..<petCount {
            var job = AgentAssignment.corgi(slot: slot)
            var origin = petNodes.isEmpty ? leisureNode(slot) : petNodes[slot % petNodes.count]
            if slot == 0, let followed {
                job = .follow(operatorID: followed.id, plot: followed.plot)
                if let owner = agents[followed.id] { origin = routeOrigin(for: owner) }
            }
            assign("corgi-\(slot)", .corgi, slot: slot, job, at: origin)
        }

        if !next.coupledCrew {
            updateCampers(pending: next.pendingJobs.isEmpty ? queuedEdges : next.pendingJobs, dispatched: dispatched)
        }
        if agents.count != rosterCount || retiredStroller || next.repairDeployments != previous.repairDeployments {
            refreshAgentIDs()
        }
    }

    private func refreshAgentIDs() {
        agentIDs = agents.keys.sorted()
        corgiIDs = agentIDs.filter { agents[$0]?.archetype == .corgi }
    }

    private func removeJob(_ job: String, from plots: [String]) {
        for plot in plots {
            if eventOwnJobs[plot] == job { eventOwnJobs.removeValue(forKey: plot) }
            if eventJobs[plot] == job { eventJobs.removeValue(forKey: plot) }
        }
    }

    private func deliveryPriority(_ plot: String, hot: Set<String>, own: Set<String>) -> Int {
        (drivers.arrivals[plot] == nil ? 0 : 4) + (own.contains(plot) ? 2 : 0) + (hot.contains(plot) ? 1 : 0)
    }

    private func knownPlots(_ ids: [String], limit: Int) -> [String] {
        guard limit > 0 else { return [] }
        var seen = Set<String>()
        var out: [String] = []
        for id in ids {
            guard seen.insert(id).inserted, let plot = plotByID[id], !plot.civic else { continue }
            out.append(id)
            if out.count == limit { break }
        }
        return out
    }

    private func updateCampers(pending: [PendingJob], dispatched: [(ClusterJob, String)]) {
        let ids = (0..<8).map { "pend-\($0)" }
        for (job, plot) in dispatched {
            let waiting = ids.first {
                guard case let .camp(_, pending)? = agents[$0]?.assignment else { return false }
                return pending?.id == job.id
            } ?? ids.first {
                if case .camp(_, nil)? = agents[$0]?.assignment { return true }
                return false
            }
            if let waiting, var camper = agents[waiting] {
                reassign(&camper, .dispatched(plot: plot, jobID: job.id))
                agents[waiting] = camper
            }
        }

        let promoted = Set(dispatched.map { $0.0.id })
        var queue = pending.filter { $0.id != drivers.ownQueuedJob?.id && !promoted.contains($0.id) }
        let waitingCount = min(8, max(queue.count, drivers.pendingGPU + drivers.pendingCPU - (drivers.ownQueuedJob == nil ? 0 : 1)))
        var seats: [Int: PendingJob] = [:]
        for (slot, id) in ids.enumerated() {
            if case let .camp(_, job)? = agents[id]?.assignment, let job,
               let index = queue.firstIndex(where: { $0.id == job.id }) {
                seats[slot] = queue.remove(at: index)
            }
        }
        var openSeats = waitingCount - seats.count
        for (slot, id) in ids.enumerated() {
            if case .dispatched? = agents[id]?.assignment { continue }
            if let job = seats[slot] {
                assign(id, slot.isMultiple(of: 2) ? .researcher : .scholar, slot: slot,
                       .camp(slot: slot, job: job), at: campNode(slot))
            } else if openSeats > 0 {
                openSeats -= 1
                let job = queue.isEmpty ? nil : queue.removeFirst()
                assign(id, slot.isMultiple(of: 2) ? .researcher : .scholar, slot: slot,
                       .camp(slot: slot, job: job), at: campNode(slot))
            } else if var camper = agents[id], case .camp = camper.assignment {
                reassign(&camper, .stroll(slot: slot + 3))
                agents[id] = camper
            }
        }
    }

    /// The representative of each party walks the real signal-controlled
    /// graph. The ledger holds that party out of workrooms until arrival.
    enum Handoff: Equatable { case walking, arrived, noRoute }

    func guideParty(id: String, job: String, plot: String, own: Bool, from access: CGPoint, since date: Date) -> Handoff {
        guard let door = graph.doorway(forPlot: plot) ?? graph.islandLanding(forPlot: plot) else { return .noRoute }
        if crewWalkers.contains(id), let agent = agents[id],
           case let .dispatched(destination, _) = agent.assignment, destination == plot {
            if agent.nodeID == door && !agent.modeTrip && !agent.ignoresPopulationDangers && agent.shelter == nil {
                return .arrived
            }
            return agent.modeTrip || agent.deferredTrip != nil || agent.ignoresPopulationDangers || agent.shelter != nil
                ? .walking : .noRoute
        }
        guard let curb = graph.nearestNode(to: access, kinds: [.sidewalk, .apron, .crosswalk]) else { return .noRoute }
        guard curb != door else { return .arrived }
        // A fast dispatch may go from a camp seat to a drop-off in one tick.
        activityIDs.remove(id)
        agents.removeValue(forKey: id)
        crewWalkers.insert(id)
        firstWalkStep[id] = date
        crewRosterChanged = true
        assign(id, own ? .own : .researcher, slot: cityStableByteHash(id) & 7,
               .dispatched(plot: plot, jobID: job), at: curb)
        return agents[id]?.modeTrip == true || agents[id]?.deferredTrip != nil ? .walking : .noRoute
    }

    func guideBreak(id: String, plot: String, own: Bool, at date: Date) -> Handoff {
        guard let door = graph.doorway(forPlot: plot), let stop = plotPatrolNodes[plot], stop != door else {
            return .noRoute
        }
        let assignment = AgentAssignment.crewBreak(plot: plot)
        if crewWalkers.contains(id), let agent = agents[id], agent.assignment == assignment {
            if agent.tripIndex > 1, agent.nodeID == door, !agent.modeTrip,
               !agent.ignoresPopulationDangers, agent.shelter == nil { return .arrived }
            return .walking
        }
        activityIDs.remove(id)
        agents.removeValue(forKey: id)
        crewWalkers.insert(id)
        firstWalkStep[id] = date
        crewRosterChanged = true
        assign(id, own ? .own : .researcher, slot: cityStableByteHash(id) & 7, assignment, at: door)
        return agents[id]?.modeTrip == true || agents[id]?.deferredTrip != nil ? .walking : .noRoute
    }

    func retainParties(_ live: Set<String>) {
        for id in crewWalkers where !live.contains(id) {
            firstWalkStep[id] = nil
            agents.removeValue(forKey: id)
            crewRosterChanged = true
        }
        crewWalkers = live
        if crewRosterChanged {
            refreshAgentIDs()
            crewRosterChanged = false
        }
    }

    private func assign(_ id: String, _ role: AgentArchetype, slot: Int, _ job: AgentAssignment, at origin: Int?,
                        starting: Waypoint? = nil) {
        if var agent = agents[id] {
            if agent.assignment != job {
                reassign(&agent, job)
                agents[id] = agent
            }
            return
        }
        guard let origin else { return }
        let identity = makeIdentity(id, role: role, slot: slot)
        var agent = Agent(identity: identity, assignment: job)
        let point = starting ?? nodeWaypoint(origin)
        agent.x = point.x; agent.y = point.y; agent.z = point.z
        agent.nodeID = origin
        // An incoming street alarm will route fresh residents to shelter
        // during this same tick. Do not first plan a throwaway journey.
        if !conditions.evacuating || crewWalkers.contains(id) {
            beginNextLeg(&agent)
        }
        agents[id] = agent
    }

    private func makeIdentity(_ id: String, role: AgentArchetype, slot: Int) -> Identity {
        let base: Int = switch role {
        case .own: 0
        case .courier: 1
        case .corgi: 3
        case .worker: 7
        case .visitor: 12
        case .researcher: id.hasPrefix("pend-") ? 33 : id.hasPrefix("commuter-") ? 41 : 15
        case .scholar: id.hasPrefix("pend-") ? 33 : 27
        }
        let seed = cityStableByteHash(id)
        return Identity(id: id, archetype: role, appearanceSeed: seed,
                        accentHue: role == .own ? 0.11 : spacedHue(base + slot),
                        animationPhase: Double(seed & 0x3FFF) / 48)
    }

    private func reassign(_ agent: inout Agent, _ job: AgentAssignment) {
        agent.assignment = job
        agent.tripIndex = 0
        agent.reportedSpeed = 0
        beginNextLeg(&agent)
    }

    private func targetPlot(_ job: AgentAssignment) -> String? {
        switch job {
        case let .own(plot, _), let .repair(plot), let .deployedRepair(plot),
             let .follow(_, plot), let .research(plot, _), let .dispatched(plot, _), let .crewBreak(plot): plot
        default: nil
        }
    }

    private func worksNode(_ slot: Int) -> Int? {
        worksDestinations.isEmpty ? graph.transitHub : worksDestinations[slot % worksDestinations.count]
    }

    private func leisureNode(_ slot: Int) -> Int? {
        relaxationNodes.isEmpty ? graph.transitHub : relaxationNodes[slot % relaxationNodes.count]
    }

    private func campNode(_ slot: Int) -> Int? {
        guard !campNodes.isEmpty else { return graph.transitHub ?? leisureNode(slot) }
        // Keep the first seat for the familiar marigold operator so a newly
        // queued own job does not reshuffle colleagues already by the fire.
        return campNodes[(slot + 1) % campNodes.count]
    }

    private func beginCourierLeg(_ agent: inout Agent, slot: Int, returnToWorks: Bool) {
        if !returnToWorks, !deliveryPlots.isEmpty {
            // Alternate priority and general rounds so one hot plot doesn't
            // starve the rest of the district.
            let round = agent.tripIndex / 2
            let count = round.isMultiple(of: 2) && priorityDeliveryCount > 0
                ? priorityDeliveryCount : deliveryPlots.count
            let index = (slot + round / 2 + (round.isMultiple(of: 2) ? 0 : 1)) % count
            let fresh = deliveryPlots.first { plot in
                guard let start = drivers.arrivals[plot] else { return false }
                return start > (agent.latestCourierArrival ?? .distantPast)
            }
            let plot = fresh ?? deliveryPlots[index]
            if let door = graph.doorway(forPlot: plot) {
                if let fresh, let arrival = drivers.arrivals[fresh] { agent.latestCourierArrival = arrival }
                head(&agent, to: door, plot: plot, reason: "Delivering batch → \(label(plot))",
                     arrivalReason: "Delivering at \(label(plot))", dwell: 2 + unit(agent.id) * 0.9)
                return
            }
        }
        if var landing = worksNode(slot + agent.tripIndex / 2) {
            if deliveryPlots.isEmpty, let origin = routeOrigin(for: agent), origin == landing {
                landing = worksDestinations.first(where: { $0 != origin }) ?? graph.neighbors[origin].first ?? landing
            }
            head(&agent, to: landing, reason: "Picking up at Works Quarter", dwell: deliveryPlots.isEmpty ? 4 : 1.6)
        } else {
            holdIdle(&agent)
        }
    }

    /// If a scheduler edge interrupts a trip, turn around on its current edge.
    /// Segment endpoints are legal graph nodes; never snap or cut a corner.
    private func routeOrigin(for agent: Agent, opposite: Bool = false) -> Int? {
        guard agent.modeTrip else { return agent.nodeID }
        var remaining = agent.legDist
        for (a, b) in zip(agent.waypoints, agent.waypoints.dropFirst()) {
            let length = hypot(b.x - a.x, b.y - a.y)
            if remaining <= length {
                let towardA = (remaining < length * 0.5) != opposite
                return (towardA ? a.node ?? b.node : b.node ?? a.node) ?? agent.nodeID
            }
            remaining -= length
        }
        return agent.destinationID
    }

    @discardableResult
    private func startTrip(
        _ agent: inout Agent,
        from origin: Int,
        to goal: Int,
        dwell: TimeInterval,
        arrival: AgentState,
        emote: String?,
        partner: String?,
        finalPoint: CGPoint?
    ) -> Bool {
        let checkHazards = !hazards.isEmpty
        if checkHazards {
            let node = graph.nodes[origin]
            let end = CGPoint(x: graph.nodes[goal].x, y: graph.nodes[goal].y)
            guard hazards.threat(at: finalPoint ?? end) == nil,
                  hazards.canTraverse(from: CGPoint(x: agent.x, y: agent.y), to: CGPoint(x: node.x, y: node.y)),
                  finalPoint.map({ hazards.canTraverse(from: end, to: $0) }) ?? true
            else { return false }
        }
        let path: [Int]
        if origin == goal {
            path = [origin]
        } else if graph.neighbors[origin].contains(goal), !checkHazards || allowsHazardEdge(graph.nodes[origin], graph.nodes[goal]) {
            path = [origin, goal]
        } else {
            guard let route = graph.path(from: origin, to: goal, allowingEdge: checkHazards ? allowsHazardEdge : nil)
            else { return false }
            path = route
        }
        installTrip(&agent, path: path, dwell: dwell, arrival: arrival, emote: emote,
                    partner: partner, finalPoint: finalPoint)
        return true
    }

    private func allowsHazardEdge(_ a: CityNavGraph.Node, _ b: CityNavGraph.Node) -> Bool {
        hazards.canTraverse(from: CGPoint(x: a.x, y: a.y), to: CGPoint(x: b.x, y: b.y))
    }

    private func installTrip(_ agent: inout Agent, path: [Int], dwell: TimeInterval, arrival: AgentState,
                             emote: String?, partner: String?, finalPoint: CGPoint? = nil) {
        let origin = path[0]
        var points: [Waypoint] = []
        points.reserveCapacity(path.count + (finalPoint == nil ? 1 : 2))
        let first = graph.nodes[origin]
        if hypot(first.x - agent.x, first.y - agent.y) > 0.000_001 {
            points.append(Waypoint(x: agent.x, y: agent.y, z: agent.z))
        }
        points.append(contentsOf: path.lazy.map(nodeWaypoint))
        if let finalPoint, let last = points.last, hypot(finalPoint.x - last.x, finalPoint.y - last.y) > 0.000_001 {
            let z = CityBridge.gradeBounds.contains(finalPoint) ? CityBridge.shared.surfaceZ(at: finalPoint) : last.z
            points.append(Waypoint(x: finalPoint.x, y: finalPoint.y, z: z))
        }
        let length = polylineLength(points)
        agent.destinationID = path.last
        agent.arrivalState = arrival
        agent.arrivalEmote = emote
        agent.arrivalDwell = dwell
        agent.arrivalPartner = partner
        agent.waypoints = points
        agent.legLength = length
        agent.crossings = traffic.walkCrossings(along: points.map { CGPoint(x: $0.x, y: $0.y) })
        agent.nextCrossing = 0
        agent.waitingForSignal = false
        if length <= 0.000_001 {
            arrive(&agent)
            return
        }
        agent.legDist = 0
        agent.modeTrip = true
        agent.baseState = .walk
        agent.emote = nil
        agent.partnerID = nil
        agent.nodeID = origin
        agent.dwell = 0
        applySample(&agent)
    }

    private func head(
        _ agent: inout Agent, to goal: Int, plot: String? = nil, reason: String,
        arrivalReason: String? = nil, dwell: TimeInterval = .infinity, state: AgentState = .idle,
        emote: String? = nil, partner: String? = nil, finalPoint: CGPoint? = nil
    ) {
        agent.plotID = plot
        head(&agent, toward: TripTarget(goal: goal, reason: reason, arrivalReason: arrivalReason ?? reason,
                                       dwell: dwell, state: state, emote: emote, partner: partner, finalPoint: finalPoint))
    }

    private func head(_ agent: inout Agent, toward trip: TripTarget) {
        if agent.shelter != nil || agent.ignoresPopulationDangers {
            agent.deferredTrip = trip
            return
        }
        if !hazards.isEmpty, isCrossing(agent) {
            agent.deferredTrip = trip
            agent.reviewAfterCrossing = true
            hazardReviewPending = true
        } else if route(&agent, toward: trip) {
            agent.deferredTrip = nil
        } else if !hazards.isEmpty {
            agent.deferredTrip = trip
            waitOutHazard(&agent)
        } else {
            agent.reasonText = trip.reason
            holdIdle(&agent)
        }
    }

    private func route(_ agent: inout Agent, toward trip: TripTarget) -> Bool {
        let origin = routeOrigin(for: agent)
        func start(_ id: Int) -> Bool {
            startTrip(&agent, from: id, to: trip.goal, dwell: trip.dwell, arrival: trip.state,
                      emote: trip.emote, partner: trip.partner, finalPoint: trip.finalPoint)
        }
        if let origin, start(origin) {
            agent.reasonText = agent.modeTrip ? trip.reason : trip.arrivalReason
        } else if !hazards.isEmpty, let alternate = routeOrigin(for: agent, opposite: true),
                  alternate != origin, start(alternate) {
            agent.reasonText = agent.modeTrip ? trip.reason : trip.arrivalReason
        } else {
            return false
        }
        agent.arrivalReasonText = trip.arrivalReason
        return true
    }

    private func currentTrip(_ agent: Agent) -> TripTarget? {
        guard agent.modeTrip, let goal = agent.destinationID else { return nil }
        let last = agent.waypoints.last
        let finalPoint = last.flatMap { $0.node == nil ? CGPoint(x: $0.x, y: $0.y) : nil }
        return TripTarget(goal: goal, reason: agent.reasonText, arrivalReason: agent.arrivalReasonText,
                          dwell: agent.arrivalDwell, state: agent.arrivalState, emote: agent.arrivalEmote,
                          partner: agent.arrivalPartner, finalPoint: finalPoint)
    }

    private func waitOutHazard(_ agent: inout Agent) {
        holdIdle(&agent)
        agent.dwell = .infinity
        agent.reportedSpeed = 0
        agent.reasonText = agent.shelter?.reason ?? "Waiting for a clear sidewalk"
    }

    private func isCrossing(_ agent: Agent) -> Bool {
        guard agent.modeTrip, !agent.waitingForSignal else { return false }
        let point = CGPoint(x: agent.x, y: agent.y)
        return traffic.crosswalks.contains { $0.band.contains(point) }
    }

    private func routeIsClear(_ agent: Agent) -> Bool {
        var remaining = agent.legDist
        var a = CGPoint(x: agent.x, y: agent.y)
        for (from, to) in zip(agent.waypoints, agent.waypoints.dropFirst()) {
            let length = hypot(to.x - from.x, to.y - from.y)
            if remaining >= length {
                remaining -= length
                continue
            }
            remaining = 0
            let b = CGPoint(x: to.x, y: to.y)
            guard hazards.canTraverse(from: a, to: b) else { return false }
            a = b
        }
        return hazards.threat(at: a) == nil
    }

    private func reviewHazards(at date: Date, changed: Bool) {
        guard changed || hazardReviewPending else { return }
        hazardReviewPending = false
        for id in agentIDs {
            guard var agent = agents[id], !agent.isAboard, !agent.ignoresPopulationDangers,
                  changed || agent.reviewAfterCrossing else { continue }
            if isCrossing(agent) {
                agent.reviewAfterCrossing = true
                hazardReviewPending = true
                agents[id] = agent
                continue
            }
            agent.reviewAfterCrossing = false
            let point = CGPoint(x: agent.x, y: agent.y)
            if let threat = hazards.threat(at: point) {
                if agent.shelter == nil || !agent.modeTrip || !routeIsClear(agent) {
                    if agent.shelter == nil, agent.deferredTrip == nil { agent.deferredTrip = currentTrip(agent) }
                    agent.shelter = Shelter(threat: threat, point: point)
                    agent.alarmUntil = date.addingTimeInterval(5)
                    agent.cheerUntil = nil
                    flee(&agent, from: point, reason: threat.reason)
                }
            } else if let shelter = agent.shelter {
                // Finish the evac and stay inland until the original hazard
                // is gone, unless another hazard now blocks the refuge.
                if !hazards.affects(shelter.point, threat: shelter.threat) || (agent.modeTrip && !routeIsClear(agent)) {
                    agent.shelter = nil
                    agent.alarmUntil = nil
                    if let trip = agent.deferredTrip { head(&agent, toward: trip) }
                    else { beginNextLeg(&agent) }
                }
            } else if let trip = agent.deferredTrip {
                head(&agent, toward: trip)
            } else if !hazards.isEmpty, let trip = currentTrip(agent), !routeIsClear(agent) {
                head(&agent, toward: trip)
            } else {
                agents[id]?.reviewAfterCrossing = false
                continue
            }
            agents[id] = agent
        }
    }

    private func flee(_ agent: inout Agent, from point: CGPoint, reason: String) {
        func localPath(from origin: Int) -> [Int]? {
            let first = graph.nodes[origin]
            guard hazards.canTraverse(from: point, to: CGPoint(x: first.x, y: first.y)) else { return nil }
            return graph.pathToRefuge(from: origin, allowingEdge: { a, b in
                let dx = b.x - point.x, dy = b.y - point.y
                return dx * dx + dy * dy < 324 && allowsHazardEdge(a, b)
            }, reaching: { node in
                switch node.kind {
                case .sidewalk, .park, .apron, .doorway:
                    let position = CGPoint(x: node.x, y: node.y)
                    return hypot(position.x - point.x, position.y - point.y) > 1
                        && hazards.isRefuge(position, from: point)
                default: return false
                }
            })
        }
        let origin = routeOrigin(for: agent)
        let opposite = routeOrigin(for: agent, opposite: true)
        var retreat: [Int]?
        if agent.archetype == .corgi, let origin, let owner = agents[ownerID(for: agent)],
           let goal = owner.evacuationGoal ?? routeOrigin(for: owner),
           hazards.isRefuge(CGPoint(x: graph.nodes[goal].x, y: graph.nodes[goal].y), from: point),
           hazards.canTraverse(from: point, to: CGPoint(x: graph.nodes[origin].x, y: graph.nodes[origin].y)) {
            retreat = graph.path(from: origin, to: goal, allowingEdge: allowsHazardEdge)
        }
        let path = retreat ?? origin.flatMap(localPath) ?? (origin == opposite ? nil : opposite.flatMap(localPath))
        guard let path else { waitOutHazard(&agent); return }
        agent.reasonText = reason
        agent.arrivalReasonText = reason
        installTrip(&agent, path: path, dwell: .infinity, arrival: .idle, emote: nil, partner: nil)
    }

    // MARK: - Population incidents

    private static let mutationDuration = 0.58
    private static let restorationDuration = 1.15
    private static let infectionContact: CGFloat = 1.05
    private static let kingReach: CGFloat = 3.5

    private func ownerID(for agent: Agent) -> String {
        if let owner = agent.activity?.partnerID { return owner }
        if case let .follow(operatorID, _) = agent.assignment { return operatorID }
        if case let .corgi(slot) = agent.assignment {
            switch slot {
            case 1: return "researcher-0"
            case 2: return "scholar-0"
            case 3: return "visitor-2"
            default: break
            }
        }
        return "own-0"
    }

    private func updateOutbreakSources() {
        guard conditions.dark else {
            outbreakSources.removeAll(keepingCapacity: true)
            seededSources.removeAll(keepingCapacity: true)
            return
        }
        var faults = Set(drivers.drainedPlotIDs).union(eventDrains)
        for (plot, tier) in drivers.ruinTiers where tier.dark { faults.insert(plot) }
        seededSources.formIntersection(faults)
        outbreakSources = faults.filter { plotByID[$0] != nil }.sorted()
    }

    private func lampCell(_ x: Int, _ y: Int) -> Int { x &* 73_856_093 ^ y &* 19_349_663 }

    private func refreshWarmLamps() {
        warmLamps.removeAll(keepingCapacity: true)
        for lamp in lamps where !lampPower.lampOut(lamp) {
            warmLamps[lampCell(Int(floor(lamp.x / 4)), Int(floor(lamp.y / 4))), default: []].append(lamp)
        }
    }

    private func protected(_ point: CGPoint) -> Bool {
        if let ward = conditions.sanctuary, hypot(point.x - ward.center.x, point.y - ward.center.y) <= ward.radius { return true }
        let cx = Int(floor(point.x / 4)), cy = Int(floor(point.y / 4))
        for x in (cx - 1)...(cx + 1) {
            for y in (cy - 1)...(cy + 1) {
                guard let lights = warmLamps[lampCell(x, y)] else { continue }
                for lamp in lights where hypot(lamp.x - point.x, lamp.y - point.y) <= CityFantasyLayout.lampKeepAway { return true }
            }
        }
        return false
    }

    private func isSusceptible(_ agent: Agent, at date: Date) -> Bool {
        agent.archetype != .corgi && !agent.isAboard && agent.infection == nil && !agent.trance && !agent.isIndoors
            && agent.curedAt.map { date.timeIntervalSince($0) > 4 } != false
            && !protected(CGPoint(x: agent.x, y: agent.y))
    }

    private func interrupt(_ agent: inout Agent, preservingTrip: Bool = true) {
        if preservingTrip, agent.deferredTrip == nil, agent.activity == nil { agent.deferredTrip = currentTrip(agent) }
        holdIdle(&agent)
        agent.shelter = nil
        agent.dwell = .infinity
        agent.reportedSpeed = 0
        agent.cheerUntil = nil
        agent.leapUntil = nil
        agent.alarmUntil = nil
    }

    private func resumeAssignment(_ agent: inout Agent) {
        agent.trance = false
        agent.evacuation = nil
        agent.evacuationGoal = nil
        let trip = agent.deferredTrip
        agent.deferredTrip = nil
        if let trip { head(&agent, toward: trip) }
        else { beginNextLeg(&agent) }
    }

    private func turn(_ agent: inout Agent, origin: String, at date: Date) {
        interrupt(&agent)
        agent.evacuation = nil
        agent.evacuationGoal = nil
        agent.infection = Infection(origin: origin, began: date, nextRoute: date.addingTimeInterval(Self.mutationDuration))
    }

    private func reviewPopulation(at date: Date, changed: Bool) {
        let hasOutbreak = !outbreakSources.isEmpty
        if hasOutbreak { refreshWarmLamps() }
        else { warmLamps.removeAll(keepingCapacity: true) }
        guard hasOutbreak || conditions.evacuating || hazards.king != nil || changed else { return }
        // Recovery, dawn and the Golem act on the existing identity.
        for id in agentIDs {
            guard var agent = agents[id] else { continue }
            if let infection = agent.infection {
                let point = CGPoint(x: agent.x, y: agent.y)
                let warded = conditions.sanctuary.map {
                    hypot(point.x - $0.center.x, point.y - $0.center.y) <= $0.radius
                } ?? false
                if !outbreakSources.contains(infection.origin) || warded {
                    agent.infection = nil
                    agent.curedAt = date
                    resumeAssignment(&agent)
                    agents[id] = agent
                }
            } else if agent.trance, hazards.king == nil {
                resumeAssignment(&agent)
                agents[id] = agent
            }
        }
        if let king = hazards.king { drawIntoTrance(king) }

        var zombies = agentIDs.filter { agents[$0]?.infection != nil }
        // Only one source case per newly haunted block. Later cases are
        // produced by its citizens reaching other people, not by spawning.
        for plot in outbreakSources where !seededSources.contains(plot) && zombies.count < 12 {
            guard let bounds = plotByID[plot] else { continue }
            var candidate: (id: String, distance: CGFloat)?
            for id in agentIDs {
                guard let agent = agents[id], !isCrossing(agent), agent.activity?.afloat != true,
                      abs(agent.z) < 1.8 else { continue }
                let d = distance(bounds, x: agent.x, y: agent.y)
                guard d < (candidate?.distance ?? 6), isSusceptible(agent, at: date) else { continue }
                candidate = (id, d)
            }
            guard let id = candidate?.id, var agent = agents[id] else { continue }
            turn(&agent, origin: plot, at: date)
            agents[id] = agent
            seededSources.insert(plot)
            zombies.append(id)
        }
        // Newly contacted victims are not contagious until their mutation ends.
        var infectedCount = zombies.count
        for id in zombies {
            guard var shambler = agents[id], var infection = shambler.infection, !isCrossing(shambler),
                  date >= infection.nextRoute else { continue }
            let origin = CGPoint(x: shambler.x, y: shambler.y)
            var target: Agent?
            var reach: CGFloat = 16
            for otherID in agentIDs {
                guard let other = agents[otherID], abs(other.z - shambler.z) < 0.8 else { continue }
                let d = hypot(other.x - origin.x, other.y - origin.y)
                if d < reach, isSusceptible(other, at: date), !isCrossing(other) {
                    target = other
                    reach = d
                }
            }
            infection.nextRoute = date.addingTimeInterval(0.72)
            infection.target = target?.id
            shambler.infection = infection
            if let target {
                let foot = CGPoint(x: target.x, y: target.y)
                if reach <= Self.infectionContact && infectedCount < 12,
                   reach < 0.15 || graph.isClear(segmentFrom: origin, to: foot) {
                    // Contact does not require an exit onto the sidewalk: a
                    // stranded citizen can still be reached on their own site.
                    var victim = target
                    turn(&victim, origin: infection.origin, at: date)
                    agents[victim.id] = victim
                    infectedCount += 1
                } else if let goal = routeOrigin(for: target),
                          shambler.destinationID != goal || !shambler.modeTrip {
                    pursue(&shambler, goal: goal, foot: foot)
                }
            }
            if !shambler.modeTrip, let node = routeOrigin(for: shambler) {
                let neighbors = graph.neighbors[node]
                let start = shambler.tripIndex % max(1, neighbors.count)
                if let next = neighbors.indices.lazy.map({ neighbors[(start + $0) % neighbors.count] })
                    .first(where: { shamblerEdge(graph.nodes[node], graph.nodes[$0]) }) {
                    shambler.tripIndex += 1
                    installTrip(&shambler, path: [node, next], dwell: .infinity, arrival: .idle, emote: nil, partner: nil)
                }
            }
            agents[id] = shambler
        }

        // Human destinations are resolved before pets, so corgis can run to
        // their actual owner, including a seated picnicker or a dog walker.
        for id in agentIDs {
            guard var agent = agents[id], agent.archetype != .corgi, !agent.isAboard,
                  !agent.trance, agent.infection == nil else { continue }
            let alert = alertFor(agent, zombies: zombies)
            updateEvacuation(&agent, alert: alert, refresh: changed)
            agents[id] = agent
        }
        for id in corgiIDs {
            guard var agent = agents[id] else { continue }
            let owner = agents[ownerID(for: agent)]
            let alert = owner?.evacuation ?? alertFor(agent, zombies: zombies)
            updateEvacuation(&agent, alert: alert, refresh: changed, owner: owner)
            agents[id] = agent
        }
    }

    private func drawIntoTrance(_ king: CityPedestrianHazards.King) {
        let existing = agentIDs.lazy.filter { self.agents[$0]?.trance == true }.count
        guard existing < 2 else { return }
        var nearest: (String, CGFloat)?
        var second: (String, CGFloat)?
        for id in agentIDs {
            // The edge captures people before they flee. Don't seize a
            // runner just because their escape route traverses that ring.
            guard let agent = agents[id], agent.archetype != .corgi, !agent.isAboard,
                  agent.evacuation == nil, !agent.trance, agent.infection == nil,
                  !isCrossing(agent), abs(agent.z) < 1.8 else { continue }
            let distance = hypot(agent.x - king.center.x, agent.y - king.center.y)
            let edge = abs(distance - king.radius)
            guard distance > king.radius * 0.60, edge < Self.kingReach else { continue }
            if edge < (nearest?.1 ?? .infinity) {
                second = nearest
                nearest = (id, edge)
            } else if edge < (second?.1 ?? .infinity) {
                second = (id, edge)
            }
        }
        for candidate in [nearest, existing == 0 ? second : nil] {
            guard let id = candidate?.0, var agent = agents[id] else { continue }
            interrupt(&agent)
            agent.evacuation = nil
            agent.evacuationGoal = nil
            agent.trance = true
            agents[id] = agent
        }
    }

    private func alertFor(_ agent: Agent, zombies: [String]) -> Evacuation? {
        if conditions.evacuating { return .global }
        if let king = hazards.king, agent.evacuation == .king
            || hypot(agent.x - king.center.x, agent.y - king.center.y) <= king.radius + Self.kingReach { return .king }
        if !zombies.isEmpty {
            if agent.evacuation == .shambler && (agent.modeTrip || agent.isIndoors) { return .shambler }
            if zombies.contains(where: { id in
                guard let zombie = agents[id], agent.archetype == .corgi || zombie.infection?.target == agent.id else { return false }
                return hypot(zombie.x - agent.x, zombie.y - agent.y) < 4.2
            }) { return .shambler }
        }
        return nil
    }

    private func updateEvacuation(_ agent: inout Agent, alert: Evacuation?, refresh: Bool, owner: Agent? = nil) {
        guard !isCrossing(agent) else { return }
        guard let alert else {
            if agent.evacuation != nil { resumeAssignment(&agent) }
            return
        }
        let newAlert = agent.evacuation != alert
        let ownerGoal = owner.flatMap { owner in
            owner.evacuationGoal ?? (agent.modeTrip && !newAlert && !refresh ? agent.evacuationGoal : routeOrigin(for: owner))
        }
        if !newAlert && !refresh && (ownerGoal == nil || ownerGoal == agent.evacuationGoal) { return }
        let point = CGPoint(x: agent.x, y: agent.y)
        let origin = routeOrigin(for: agent)
        let opposite = routeOrigin(for: agent, opposite: true)
        if newAlert { interrupt(&agent) }
        agent.evacuation = alert
        if agent.isIndoors, let goal = agent.evacuationGoal, isHealthyDoor(graph.nodes[goal]) { return }
        agent.evacuationGoal = nil

        func sanctuary(_ node: CityNavGraph.Node) -> Bool {
            guard let ward = conditions.sanctuary else { return false }
            let d = hypot(node.x - ward.center.x, node.y - ward.center.y)
            return d <= ward.radius && d >= ward.radius * 0.55
        }
        func path(from origin: Int) -> [Int]? {
            let first = graph.nodes[origin]
            guard hazards.canTraverse(from: point, to: CGPoint(x: first.x, y: first.y)) else { return nil }
            if let ownerGoal {
                let goal = graph.nodes[ownerGoal]
                if hazards.threat(at: CGPoint(x: goal.x, y: goal.y)) == nil,
                   let ownerPath = graph.path(from: origin, to: ownerGoal, allowingEdge: allowsHazardEdge) {
                    return ownerPath
                }
            }
            return graph.pathToRefuge(from: origin, allowingEdge: allowsHazardEdge, reaching: { node in
                guard node.kind != .bridge, node.kind != .crosswalk, node.kind != .waterfront,
                      self.hazards.isRefuge(CGPoint(x: node.x, y: node.y), from: point) else { return false }
                return self.isHealthyDoor(node) || sanctuary(node)
            })
        }

        let route = origin.flatMap(path) ?? (opposite == origin ? nil : opposite.flatMap(path))
        guard let route, let goal = route.last else {
            interrupt(&agent, preservingTrip: false)
            return
        }
        let indoors = isHealthyDoor(graph.nodes[goal])
        let reason = indoors ? "Sheltering indoors" : "Sheltering beside the Golem’s runestones"
        agent.evacuationGoal = goal
        agent.reasonText = alert.reason
        agent.arrivalReasonText = reason
        installTrip(&agent, path: route, dwell: .infinity, arrival: indoors ? .wait : .cower, emote: nil, partner: nil)
    }

    private func isHealthyDoor(_ node: CityNavGraph.Node) -> Bool {
        guard node.kind == .doorway, let plot = node.plotID, plotByID[plot]?.hasBuilding == true else { return false }
        return drivers.ruinTiers[plot] == nil && !drivers.drainedPlotIDs.contains(plot)
            && !eventDrains.contains(plot)
    }

    private func shamblerEdge(_ a: CityNavGraph.Node, _ b: CityNavGraph.Node) -> Bool {
        shamblerSegment(from: CGPoint(x: a.x, y: a.y), to: CGPoint(x: b.x, y: b.y))
    }

    private func shamblerSegment(from a: CGPoint, to b: CGPoint) -> Bool {
        guard hazards.canTraverse(from: a, to: b) else { return false }
        let dx = b.x - a.x, dy = b.y - a.y
        let samples = max(1, Int(ceil(hypot(dx, dy) / CityFantasyLayout.lampKeepAway)))
        for index in 1...samples {
            let t = CGFloat(index) / CGFloat(samples)
            if protected(CGPoint(x: a.x + dx * t, y: a.y + dy * t)) { return false }
        }
        return true
    }

    private func pursue(_ agent: inout Agent, goal: Int, foot: CGPoint) {
        let last = CGPoint(x: graph.nodes[goal].x, y: graph.nodes[goal].y)
        guard !protected(last) else { return }
        let origin = routeOrigin(for: agent)
        let opposite = routeOrigin(for: agent, opposite: true)
        let point = CGPoint(x: agent.x, y: agent.y)
        func path(from node: Int) -> [Int]? {
            let start = CGPoint(x: graph.nodes[node].x, y: graph.nodes[node].y)
            guard shamblerSegment(from: point, to: start) else { return nil }
            return graph.path(from: node, to: goal, allowingEdge: shamblerEdge)
        }
        guard let route = origin.flatMap(path) ?? (origin == opposite ? nil : opposite.flatMap(path)) else { return }
        let finalPoint = graph.isClear(segmentFrom: last, to: foot) && shamblerSegment(from: last, to: foot) ? foot : nil
        installTrip(&agent, path: route, dwell: .infinity, arrival: .idle, emote: nil, partner: nil, finalPoint: finalPoint)
    }

    private func fixChatHeadings() {
        for id in agentIDs {
            guard var agent = agents[id], agent.baseState == .chat, let partnerID = agent.partnerID,
                  let other = agents[partnerID], other.baseState == .chat else { continue }
            let dx = other.x - agent.x
            let dy = other.y - agent.y
            if hypot(dx, dy) > 0.05 {
                agent.heading = AgentHeading.from(dx: dx, dy: dy)
            } else {
                agent.heading = agent.archetype == .scholar ? .nw : .se
            }
            agents[id] = agent
        }
    }

    // MARK: - Integrate

    private var pendingHurry: Bool { drivers.pendingGPU + drivers.pendingCPU > 0 }

    private func walkingSpeed(_ agent: Agent) -> CGFloat {
        if agent.infection != nil { return CityFantasyLayout.shambleSpeed * 2.35 }
        if agent.evacuation != nil { return agent.archetype == .corgi ? 5.2 : 4.7 }
        let base: CGFloat
        switch agent.archetype {
        case .corgi:
            if agent.alarmUntil.map({ stepDate <= $0 }) == true { return 4.6 }
            if case .follow = agent.assignment { return 2.65 }
            return 2.15
        case .courier:
            base = pendingHurry ? 3.2 : 2.5
        case .worker:
            base = 2.4
        case .own, .researcher, .scholar, .visitor:
            switch agent.assignment {
            case .jog: base = 3.4
            case .dispatched: base = 2.9
            case .own: base = 2.6
            case .sidewalkStroll: base = 1.9
            default: base = 2.25
            }
        }
        let alarmed = (agent.shelter != nil && agent.modeTrip)
            || (agent.alarmUntil.map { stepDate <= $0 } ?? false)
        return base * CGFloat(drivers.pedestrianHurryFactor) * (alarmed ? 1.7 : 1)
    }

    private func isPaused(_ agent: Agent, at date: Date) -> Bool {
        if drivers.reduceMotion && !crewWalkers.contains(agent.id) { return true }
        if agent.ignoresPopulationDangers { return false }
        if agent.archetype == .corgi {
            if noticedUFO(agent) != nil { return true }
            if let until = agent.leapUntil, date <= until { return true }
        }
        if agent.shelter != nil { return false }
        if let until = agent.cheerUntil, date <= until { return true }
        return celebrating(agent, at: date)
    }

    private func noticedUFO(_ agent: Agent) -> CGPoint? {
        guard agent.archetype == .corgi, let ufoNotice,
              ufoNotice.contains(CGPoint(x: agent.x, y: agent.y)), !isCrossing(agent) else { return nil }
        return ufoNotice.center
    }

    private func celebrating(_ agent: Agent, at date: Date) -> Bool {
        for (plotID, start) in drivers.celebrations {
            let age = date.timeIntervalSince(start)
            guard age >= 0, age <= 3.5, let plot = plotByID[plotID] else { continue }
            if distance(plot, x: agent.x, y: agent.y) <= 6 { return true }
        }
        return false
    }

    private func distance(_ plot: PlotBox, x: CGFloat, y: CGFloat) -> CGFloat {
        let cx = min(max(x, plot.minX), plot.maxX)
        let cy = min(max(y, plot.minY), plot.maxY)
        return hypot(x - cx, y - cy)
    }

    private func integrate(_ agent: inout Agent, dt: TimeInterval) {
        // After suspension finish the one committed trip. Do not plan and
        // integrate dozens of hypothetical strolls nobody could observe.
        if drivers.coupledCrew && dt > 30 {
            if agent.modeTrip {
                let walked = traffic.walk(agent.crossings, next: &agent.nextCrossing, travelled: &agent.legDist,
                                          length: agent.legLength, speed: walkingSpeed(agent), time: dt, endingAt: stepDate)
                agent.waitingForSignal = walked.waiting
                guard walked.leftover > 0 else { applySample(&agent); return }
                arrive(&agent)
            }
            if agent.dwell.isFinite {
                // Stagger new decisions over one second instead of sending
                // the entire crowd through pathfinding on the next frame.
                agent.dwell = Double(agent.identity.appearanceSeed & 255) / 256
            }
            return
        }
        var remaining = dt
        var hops = 0
        while remaining > 0.000_000_1, hops < 64 {
            hops += 1
            if !agent.modeTrip {
                if agent.dwell > remaining {
                    agent.dwell -= remaining
                    return
                }
                remaining -= max(0, agent.dwell)
                agent.dwell = 0
                beginNextLeg(&agent)
                continue
            }
            // Walkers wait on the curb for a red crossing ahead; one already
            // on the zebra always finishes it.
            let walked = traffic.walk(agent.crossings, next: &agent.nextCrossing, travelled: &agent.legDist,
                                      length: agent.legLength, speed: walkingSpeed(agent),
                                      time: remaining, endingAt: stepDate)
            agent.waitingForSignal = walked.waiting
            guard walked.leftover > 0 else {
                applySample(&agent)
                return
            }
            remaining = walked.leftover
            arrive(&agent)
            if !agent.modeTrip, agent.dwell <= 0 {
                beginNextLeg(&agent)
            }
        }
        if agent.modeTrip {
            applySample(&agent)
        }
    }

    private func arrive(_ agent: inout Agent) {
        if let destination = agent.destinationID, let end = agent.waypoints.last {
            agent.x = end.x
            agent.y = end.y
            agent.z = end.z
            agent.nodeID = destination
        } else {
            agent.legDist = agent.legLength
            applySample(&agent)
        }
        agent.legDist = agent.legLength
        agent.modeTrip = false
        agent.waitingForSignal = false
        agent.crossings = []
        agent.baseState = agent.arrivalState
        agent.reasonText = agent.arrivalReasonText
        agent.emote = agent.arrivalEmote
        agent.partnerID = agent.arrivalPartner
        agent.dwell = agent.arrivalDwell
        if agent.arrivalState == .sit {
            if case .camp = agent.assignment,
               let camp = campgrounds.min(by: { hypot($0.x - agent.x, $0.y - agent.y) < hypot($1.x - agent.x, $1.y - agent.y) }) {
                agent.heading = AgentHeading.from(dx: camp.x - agent.x, dy: camp.y - agent.y)
            } else if agent.nodeID == graph.waterfront[.bench], agent.nodeID != nil {
                let axis = CityVoxelWaterfront.axisY
                agent.heading = AgentHeading.from(dx: axis.dx, dy: axis.dy)
            } else if let node = agent.nodeID, let bench = benches.first(where: { $0.node == node }) {
                agent.heading = AgentHeading.from(dx: bench.x - agent.x, dy: bench.y - agent.y)
            }
        }
    }

    private func beginNextLeg(_ agent: inout Agent) {
        agent.studyTrip = false
        agent.spilloutGoal = nil
        let leg = agent.tripIndex
        agent.tripIndex += 1
        switch agent.assignment {
        case .activity:
            guard let pose = agent.activity else { holdIdle(&agent); return }
            if let home = agent.homeNode {
                head(&agent, to: home, plot: pose.plotID, reason: pose.reason,
                     state: pose.state, finalPoint: CGPoint(x: pose.foot.x, y: pose.foot.y))
            } else {
                holdIdle(&agent)
                agent.dwell = .infinity
            }
        case let .deployedRepair(plot):
            guard let origin = routeOrigin(for: agent) else { holdIdle(&agent); return }
            let goal: Int
            if drivers.ruinTiers[plot]?.dark == true, let bounds = plotByID[plot] {
                goal = graph.pathToRefuge(from: origin, allowingEdge: allowsHazardEdge, reaching: {
                    ($0.kind == .sidewalk || $0.kind == .apron)
                        && self.distance(bounds, x: $0.x, y: $0.y) <= 4.5
                        && self.hazards.threat(at: CGPoint(x: $0.x, y: $0.y)) == nil
                })?.last ?? origin
            } else {
                goal = graph.doorway(forPlot: plot) ?? origin
            }
            head(&agent, to: goal, plot: plot, reason: "Repairing \(label(plot))", state: .workRepair, emote: "emote.spark")
        case let .own(plot, jobID):
            guard let door = graph.doorway(forPlot: plot) else { holdIdle(&agent); return }
            let goal = leg.isMultiple(of: 2) ? door : plotPatrolNodes[plot] ?? door
            let atDoor = goal == door
            let suffix = jobSuffix(jobID)
            head(&agent, to: goal, plot: plot,
                 reason: leg == 0 ? "Walking to \(label(plot))\(suffix)" : "Checking on \(label(plot))\(suffix)",
                 arrivalReason: atDoor ? "Working at \(label(plot))\(suffix)" : "Patrolling \(label(plot))\(suffix)",
                 dwell: atDoor ? 5 : 2.2, state: atDoor ? .work : .idle, emote: atDoor ? "emote.spark" : nil)
        case let .repair(plot):
            guard let door = graph.doorway(forPlot: plot) else { holdIdle(&agent); return }
            let reason = drivers.ruinTiers[plot] == .quarantined
                ? "Repairing quarantined \(label(plot))" : "Repairing drained \(label(plot))"
            head(&agent, to: door, plot: plot, reason: reason, state: .repair, emote: "emote.spark")
        case let .hub(slot):
            guard let home = worksNode(slot) else { holdIdle(&agent); return }
            head(&agent, to: home, reason: "Returning to Works Quarter", arrivalReason: "On standby at Works Quarter")
        case let .courier(slot):
            beginCourierLeg(&agent, slot: slot, returnToWorks: agent.plotID != nil)
        case let .follow(operatorID, plot):
            guard let door = graph.doorway(forPlot: plot) else { holdIdle(&agent); return }
            let ownerAtWork = agents[operatorID].map { !$0.modeTrip || $0.tripIndex > 1 } ?? false
            let goal = ownerAtWork ? plotPatrolNodes[plot] ?? door : door
            head(&agent, to: goal, plot: plot, reason: "Following operator → \(label(plot))",
                 arrivalReason: "Waiting outside \(label(plot))", dwell: ownerAtWork ? .infinity : 1.2,
                 state: .sit)
        case let .research(plot, jobID):
            guard let door = graph.doorway(forPlot: plot) else { holdIdle(&agent); return }
            let goal = leg.isMultiple(of: 2) ? door : plotPatrolNodes[plot] ?? door
            head(&agent, to: goal, plot: plot, reason: "Visiting \(label(plot))\(jobSuffix(jobID))",
                 arrivalReason: "Checking a running job at \(label(plot))\(jobSuffix(jobID))",
                 dwell: goal == door ? 5.5 : 4, state: goal == door ? .work : .idle)
        case let .crewBreak(plot):
            let destination = leg == 0 ? plotPatrolNodes[plot] : graph.doorway(forPlot: plot)
            guard let destination else { holdIdle(&agent); return }
            head(&agent, to: destination, plot: plot,
                 reason: leg == 0 ? "Taking a walk outside \(label(plot))" : "Returning to work at \(label(plot))",
                 dwell: leg == 0 ? 5 : .infinity)
        case let .dispatched(plot, jobID):
            guard let door = graph.doorway(forPlot: plot) ?? graph.islandLanding(forPlot: plot) else { holdIdle(&agent); return }
            if leg == 0 || crewWalkers.contains(agent.id) {
                head(&agent, to: door, plot: plot, reason: "Walking to \(label(plot))\(jobSuffix(jobID))",
                     arrivalReason: "Starting work at \(label(plot))\(jobSuffix(jobID))", dwell: crewWalkers.contains(agent.id) ? .infinity : 6,
                     state: .work, emote: "emote.spark")
            } else {
                // The handoff is over. Retain the villager, freeing its queue
                // slot for another pending job without replaying the promotion.
                agent.assignment = .stroll(slot: agent.identity.appearanceSeed & 7)
                if agent.id.hasPrefix("commuter-") {
                    agent.dwell = .infinity
                } else {
                    campSeatFreed = true
                    beginNextLeg(&agent)
                }
            }
        case let .portVisitor(slot):
            if portDiverted, let inland = graph.waterfront[.entrance] {
                head(&agent, to: inland, reason: "Keeping clear of the diverted ferry",
                     dwell: 3, state: .wait)
                return
            }
            let stop: CityVoxelWaterfront.Stop = if slot == 0 {
                leg.isMultiple(of: 2) ? .bench : .ticketBooth
            } else {
                leg.isMultiple(of: 2) ? .waiting : .entrance
            }
            guard let goal = graph.waterfront[stop] else { holdIdle(&agent); return }
            switch stop {
            case .bench:
                head(&agent, to: goal, reason: "Walking the quay", arrivalReason: "Sitting on the quay bench",
                     dwell: 8, state: .sit)
            case .waiting:
                head(&agent, to: goal, reason: "Walking down to the landing",
                     arrivalReason: portDocked ? "Watching the ferry unload" : "Waiting for the ferry",
                     dwell: portDocked ? 3 : .infinity, state: .wait)
            case .ticketBooth:
                head(&agent, to: goal, reason: "Walking to the ferry ticket booth",
                     arrivalReason: "Checking the ferry timetable", dwell: 3, state: .idle)
            case .entrance, .pier:
                head(&agent, to: goal, reason: "Strolling back up the quay", dwell: 5)
            }
        case let .ferryArrival(plot):
            if leg == 0, let goal = graph.doorway(forPlot: plot) {
                head(&agent, to: goal, plot: plot, reason: "Disembarking from the ferry",
                     arrivalReason: "Arrived by ferry at \(label(plot))", dwell: 3, state: .idle)
            } else {
                agent.assignment = .stroll(slot: 0)
                agent.dwell = .infinity
            }
        case let .camp(slot, job):
            let target = agent.archetype == .own ? campNodes.first ?? campNode(slot) : campNode(slot)
            guard let target else { holdIdle(&agent); return }
            let state: AgentState = campNodes.isEmpty ? .wait : .sit
            head(&agent, to: target, reason: "Heading to camp", arrivalReason: waitingReason(job),
                 state: state, emote: slot.isMultiple(of: 2) ? "emote.clock" : "emote.coffee")
        case let .social(partner, slot):
            guard let seat = socialSeat(agent.assignment, archetype: agent.archetype) else { holdIdle(&agent); return }
            if leg.isMultiple(of: 2) {
                let arrival = slot == 0 ? "Chatting by the benches" : "Catching up in the plaza"
                head(&agent, to: seat, reason: "Meeting a friend", arrivalReason: arrival,
                     dwell: 9, state: .chat, partner: partner)
            } else {
                let pair = chatPairs[slot]
                let nearby = graph.neighbors[seat].first { id in
                    guard id != pair.0, id != pair.1 else { return false }
                    let a = graph.nodes[seat], b = graph.nodes[id]
                    return hypot(a.x - b.x, a.y - b.y) < 3.5
                } ?? seat
                head(&agent, to: nearby, reason: "Taking a coffee break", dwell: 6, state: .sit, emote: "emote.coffee")
            }
        case let .stroll(slot):
            let own = agent.archetype == .own
            wander(&agent, pool: own ? relaxationNodes : strollIDs, slot: slot,
                   reason: own ? "Relaxing by the river" : "Strolling through the plaza")
        case let .sidewalkStroll(slot):
            wander(&agent, pool: streetIDs, slot: slot, reason: "Strolling the sidewalks")
        case let .jog(camp, slot):
            let loop = graph.campLoops[camp]
            let start = slot * loop.count / 2
            let step = slot.isMultiple(of: 2) ? leg + 1 : -(leg + 1)
            let index = ((start + step) % loop.count + loop.count) % loop.count
            head(&agent, to: loop[index], reason: "Jogging around the campground", dwell: 0, state: .walk)
        case let .corgi(slot):
            wander(&agent, pool: petNodes, slot: slot, reason: "Patrolling parks and campfires")
        case let .wander(slot):
            wander(&agent, pool: wanderIDs, slot: slot, reason: "Taking a walk between jobs")
        }
    }

    private func label(_ plot: String) -> String { plotByID[plot]?.label ?? plot }

    private func jobSuffix(_ job: String?) -> String { job.map { " · \($0)" } ?? "" }

    private func waitingReason(_ job: PendingJob?) -> String {
        let resource = job?.gpuRequests?.first(where: { $0.count > 0 })?.type?.uppercased() ?? "GPU"
        let reason = job?.reason ?? ""
        return reason.isEmpty ? "Waiting for \(resource)" : "Waiting for \(resource) · \(reason)"
    }

    private func socialSeat(_ assignment: AgentAssignment, archetype: AgentArchetype) -> Int? {
        guard case let .social(_, slot) = assignment, chatPairs.indices.contains(slot) else { return nil }
        let pair = chatPairs[slot]
        return archetype == .scholar ? pair.1 : pair.0
    }

    private func wander(_ agent: inout Agent, pool: [Int], slot: Int, reason: String) {
        guard let origin = routeOrigin(for: agent) else { holdIdle(&agent); return }
        let salt = "\(agent.id)#\(agent.tripIndex)#\(slot)"
        guard let goal = pick(pool, salt: salt, excluding: origin) ?? graph.neighbors[origin].first else {
            holdIdle(&agent)
            return
        }
        let arrival = arrivalPlan(agent, goal: goal, salt: salt)
        head(&agent, to: goal, reason: reason, dwell: arrival.dwell, state: arrival.state, emote: arrival.emote)
    }

    private func arrivalPlan(_ agent: Agent, goal: Int, salt: String) -> (state: AgentState, emote: String?, dwell: TimeInterval) {
        if agent.archetype == .corgi {
            return (.idle, nil, 0.7 + unit(salt) * 0.8)
        }
        if benchNodes.contains(goal) || (agent.archetype == .own && unit(salt) < 0.5) {
            return (.sit, nil, 3 + unit(salt) * 3)
        }
        if agent.archetype == .visitor {
            return (.idle, nil, 1.1 + unit(salt) * 1.4)
        }
        return (.idle, nil, 2.2 + unit(salt) * 3.2)
    }

    private func holdIdle(_ agent: inout Agent) {
        agent.nodeID = routeOrigin(for: agent)
        agent.modeTrip = false
        agent.baseState = .idle
        agent.emote = nil
        agent.partnerID = nil
        agent.dwell = 2
    }

    private func applySample(_ agent: inout Agent) {
        let pose = sample(agent.waypoints, distance: agent.legDist)
        agent.x = pose.x
        agent.y = pose.y
        agent.z = pose.z
        if agent.modeTrip, hypot(pose.dx, pose.dy) > 0.001 {
            agent.heading = AgentHeading.from(dx: pose.dx, dy: pose.dy)
        }
    }

    private func sample(_ points: [Waypoint], distance: CGFloat) -> (x: CGFloat, y: CGFloat, z: CGFloat, dx: CGFloat, dy: CGFloat) {
        guard let first = points.first else { return (0, 0, 0, 1, 0) }
        if points.count == 1 { return (first.x, first.y, first.z, 1, 0) }
        var remaining = max(0, distance)
        for (index, point) in points.enumerated().dropFirst() {
            let previous = points[index - 1]
            let dx = point.x - previous.x
            let dy = point.y - previous.y
            let len = hypot(dx, dy)
            if remaining <= len || index == points.count - 1 {
                let t = len > 0.000_001 ? min(1, remaining / len) : 0
                let p = CGPoint(x: previous.x + dx * t, y: previous.y + dy * t)
                let grade = CityBridge.shared.surfaceZ(at: p)
                let z = grade > 0 ? grade : previous.z + (point.z - previous.z) * t
                return (p.x, p.y, z, dx, dy)
            }
            remaining -= len
        }
        let last = points[points.count - 1]
        let previous = points[points.count - 2]
        return (last.x, last.y, last.z, last.x - previous.x, last.y - previous.y)
    }

    // MARK: - Publish

    private func publish(at date: Date) {
        frames.removeAll(keepingCapacity: true)
        frames.reserveCapacity(agentIDs.count)
        for id in agentIDs {
            guard let agent = agents[id] else { continue }
            let presented = presentation(agent, at: date)
            let walking = presented.state == .walk || presented.state == .hurry || presented.state == .umbrellaWalk
            let atActivity = hasActivityPose(agent) && !agent.ignoresPopulationDangers && agent.shelter == nil
            let activity = atActivity ? agent.activity : nil
            let restorationAge = agent.curedAt.map { date.timeIntervalSince($0) }
            let effect: CityAgentEffect?
            if presented.state == .mutateBurst, let began = agent.infection?.began {
                effect = .mutation(progress: max(0, date.timeIntervalSince(began)) / Self.mutationDuration)
            } else if let age = restorationAge, (0..<Self.restorationDuration).contains(age) {
                effect = .restoration(progress: age / Self.restorationDuration)
            } else {
                effect = nil
            }
            let ownLantern = agent.archetype == .own && agent.plotID != nil
            let courierLantern = agent.archetype == .courier && agent.identity.appearanceSeed & 1 == 0
            let seatedCamper = if case .camp = agent.assignment { agent.baseState == .sit }
                else { activity?.kind == .worksQueue && activity?.state == .sit }
            var reason = presented.reason ?? agent.reasonText
            let pendingJobID: String?
            if case let .camp(_, job) = agent.assignment {
                pendingJobID = job?.id
                if agent.shelter != nil || agent.ignoresPopulationDangers, let job {
                    reason += " · " + waitingReason(job)
                }
            } else {
                pendingJobID = agent.activity?.jobID
            }
            let attention = agent.trance ? hazards.king?.center
                : agent.ignoresPopulationDangers ? nil : noticedUFO(agent)
            let heading = attention.map { AgentHeading.from(dx: $0.x - agent.x, dy: $0.y - agent.y) } ?? agent.heading
            frames.append(CityAgentFrame(
                id: id,
                archetype: agent.archetype,
                state: presented.state,
                heading: heading,
                x: agent.x,
                y: agent.y,
                z: agent.z,
                accentHue: agent.identity.accentHue,
                appearanceSeed: agent.identity.appearanceSeed,
                reasonText: reason,
                carriesLantern: walking && !agent.ignoresPopulationDangers && (ownLantern || courierLantern),
                emote: presented.emote,
                plotID: agent.plotID,
                animationPhase: agent.identity.animationPhase,
                // The sampled interval may end in a wait, work, or sit pose.
                // Keep the travel already integrated before that pose began.
                speed: drivers.reduceMotion ? 0 : agent.reportedSpeed,
                partnerID: presented.partnerID ?? activity?.partnerID,
                seatedCamper: seatedCamper,
                pendingJobID: pendingJobID,
                effect: effect,
                activity: activity?.kind,
                angle: activity?.angle,
                opacity: effect != nil ? 1 : activity?.opacity ?? 1,
                shelteredIndoors: agent.isIndoors,
                afloat: agent.activity?.afloat == true && !agent.modeTrip,
                scaffoldLift: activity?.scaffoldLift
            ))
        }
    }

    private func presentation(_ agent: Agent, at date: Date) -> (state: AgentState, emote: String?, partnerID: String?, reason: String?) {
        if let infection = agent.infection {
            let transforming = date.timeIntervalSince(infection.began) < Self.mutationDuration
            let reason = transforming ? "Turning near \(label(infection.origin))" : "Shambling from \(label(infection.origin))"
            return (transforming ? .mutateBurst : .shambleZombie, nil, infection.target, reason)
        }
        if agent.trance { return (.carcosaTrance, nil, nil, "Entranced by the Yellow Sign") }
        if let evacuation = agent.evacuation {
            if agent.isIndoors { return (.wait, nil, nil, "Sheltering indoors") }
            if agent.archetype == .corgi { return (.barkCorgi, "emote.alarm", ownerID(for: agent), "Barking and staying with their owner") }
            if agent.modeTrip { return (agent.waitingForSignal ? .cower : .sprintPanic, "emote.alarm", nil, evacuation.reason) }
            let reason = agent.evacuationGoal != nil ? "Sheltering beside the Golem’s runestones" : "Cowering without a clear route"
            return (.cower, "emote.alarm", nil, reason)
        }
        if agent.isAboard, let activity = agent.activity {
            return (activity.state, activity.emote, activity.partnerID, activity.reason)
        }
        if agent.isJogger, !drivers.campJoggersActive {
            return (.idle, nil, nil, "Pausing the campground jog")
        }
        if noticedUFO(agent) != nil {
            return (.sit, "emote.alarm", nil, "Watching the low-flying saucer")
        }
        if !drivers.reduceMotion,
           (agent.shelter != nil && agent.modeTrip) || (agent.alarmUntil.map { date <= $0 } ?? false) {
            let state: AgentState = agent.archetype == .corgi ? .barkCorgi
                : agent.modeTrip && !agent.waitingForSignal ? .hurry : .idle
            return (state, "emote.alarm", agent.archetype == .corgi ? ownerID(for: agent) : nil, agent.reasonText)
        }
        if agent.archetype == .corgi, let until = agent.leapUntil, date <= until {
            return (.cheer, "emote.heart", nil, "Leaping for joy")
        }
        if let until = agent.cheerUntil, date <= until {
            return (.cheer, "emote.heart", nil, "Cheering")
        }
        if celebrating(agent, at: date) {
            let emote = agent.identity.appearanceSeed & 1 == 0 ? "emote.heart" : "emote.spark"
            return (.cheer, emote, nil, "Celebrating a finished job")
        }
        if hasActivityPose(agent), let activity = agent.activity {
            return (activity.state, activity.emote, activity.partnerID, activity.reason)
        }
        var state = agent.baseState
        if agent.modeTrip, agent.waitingForSignal, !drivers.reduceMotion {
            return (.idle, nil, nil, "Waiting for the walk signal")
        }
        if agent.modeTrip {
            if drivers.reduceMotion {
                state = .idle
            } else if drivers.pedestrianUmbrellas {
                switch agent.archetype {
                case .courier, .worker: state = .hurry
                case .corgi: state = .walk
                case .own, .researcher, .scholar, .visitor: state = .umbrellaWalk
                }
            } else if (agent.archetype == .courier && pendingHurry) || isDispatching(agent) {
                state = .hurry
            }
        }
        if state == .chat, let partnerID = agent.partnerID {
            guard agents[partnerID]?.baseState == .chat else {
                return (.idle, nil, nil, "Waiting for a friend")
            }
            return (.chat, agent.archetype == .scholar ? "emote.heart" : "emote.coffee", partnerID, nil)
        }
        return (state, agent.emote, nil, nil)
    }

    private func isDispatching(_ agent: Agent) -> Bool {
        switch agent.assignment {
        case .dispatched, .ferryArrival, .jog: true
        default: false
        }
    }

    static let maximumStrollers = 28

    static func strollerCount(runningJobs: Int) -> Int {
        min(4 + max(0, runningJobs) * 3, maximumStrollers)
    }

    private func spacedHue(_ slot: Int) -> Double {
        let golden = 0.618033988749895
        var hue = (Double(slot) * golden).truncatingRemainder(dividingBy: 1)
        if hue < 0 { hue += 1 }
        if abs(hue - 0.11) < 0.02 {
            hue = (hue + 0.05).truncatingRemainder(dividingBy: 1)
        }
        if hue < 0 { hue += 1 }
        if hue >= 1 { hue = 0 }
        return hue
    }

    // MARK: - Geometry helpers

    private func nodeWaypoint(_ id: Int) -> Waypoint {
        let node = graph.nodes[id]
        return Waypoint(x: node.x, y: node.y, z: node.z, node: id)
    }

    private func polylineLength(_ points: [Waypoint]) -> CGFloat {
        var total: CGFloat = 0
        for (start, end) in zip(points, points.dropFirst()) {
            total += hypot(end.x - start.x, end.y - start.y)
        }
        return total
    }

    private func pick(_ pool: [Int], salt: String, excluding: Int) -> Int? {
        guard !pool.isEmpty else { return nil }
        let start = (cityStableByteHash(salt) & Int.max) % pool.count
        for offset in 0..<min(pool.count, 8) {
            let id = pool[(start + offset) % pool.count]
            if id != excluding { return id }
        }
        return nil
    }

    private func unit(_ salt: String) -> Double {
        Double(cityStableByteHash(salt) & 0xFFFF) / 65535
    }

    private static func chatAnchors(graph: CityNavGraph, candidates: [Int]) -> [(Int, Int)] {
        var pairs: [(Int, Int)] = []
        for id in candidates {
            guard !pairs.contains(where: { $0.0 == id || $0.1 == id }) else { continue }
            for other in graph.neighbors[id] {
                guard !pairs.contains(where: { $0.0 == other || $0.1 == other }) else { continue }
                let dx = graph.nodes[id].x - graph.nodes[other].x
                let dy = graph.nodes[id].y - graph.nodes[other].y
                let distance = hypot(dx, dy)
                if distance >= 0.35, distance <= 1.8 {
                    pairs.append((id, other))
                    break
                }
            }
            if pairs.count == 2 { break }
        }
        return pairs
    }
}
