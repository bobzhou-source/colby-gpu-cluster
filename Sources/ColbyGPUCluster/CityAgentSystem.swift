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
    var hoistPlotIDs: [String] = []
    var civicPlotIDs: [String] = []
    var celebrations: [String: Date] = [:]
    var arrivals: [String: Date] = [:]
    var hotPlotIDs: [String] = []
    var ownJobIDsByPlot: [String: String] = [:]
    var pendingJobs: [PendingJob] = []
    var ownQueuedJob: PendingJob? = nil
    var events: [StampedWorldEvent] = []
    var eventSerial: Int = 0
    var recentDropoffs: [CityVehicleSystem.Dropoff] = []
    var reduceMotion: Bool = false
    /// Running jobs; more work brings more strollers onto the sidewalks.
    var runningJobs: Int = 0
    var campJoggersActive = true
    var celebrationPulse = 0.0
    var ruinTiers: [String: RuinTier] = [:]
}

enum AgentArchetype: String, CaseIterable, Sendable {
    case own, researcher, scholar, courier, worker, visitor, corgi
}

enum AgentState: String, CaseIterable, Sendable {
    case walk, umbrellaWalk, hurry, idle, chat, work, wait, sit, cheer, repair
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
        case hoist(plot: String)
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
    private var celebrationOn = false

    private var drivers = CityAgentDrivers()
    private var hazards = CityPedestrianHazards()
    private var ufoNotice: CityUFOGroundNotice?
    private var hazardReviewPending = false
    private var lastConsumedEventSerial = 0
    private var eventOwnJobs: [String: String] = [:]
    private var eventJobs: [String: String] = [:]
    private var eventDrains = Set<String>()
    private var deliveryPlots: [String] = []
    private var priorityDeliveryCount = 0
    private var worksDestinations: [Int] = []
    private var handledDropoffs: [String: Date] = [:]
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
        self.streetIDs = graph.nodes.compactMap { $0.kind == .sidewalk || $0.kind == .crosswalk ? $0.id : nil }
        let boxes = scape.plots.map { plot in
            PlotBox(
                id: plot.id,
                label: plot.node.name,
                minX: plot.x,
                minY: plot.y,
                maxX: plot.x + plot.w,
                maxY: plot.y + plot.d,
                civic: plot.isCivic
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
                 ufoNotice: CityUFOGroundNotice? = nil, ferry: CityVehicleSystem.PortCall? = nil) {
        // The continuous envelope drives effects; only its rising edge
        // starts new crowd actions or changes the roster.
        let celebrationBegan = !celebrationOn && input.celebrationPulse > 0.2
        celebrationOn = input.celebrationPulse > 0.2
        var drivers = input
        drivers.celebrationPulse = 0
        stepDate = date
        let hazardChanged = self.hazards != hazards || (self.drivers.reduceMotion && !drivers.reduceMotion)
        self.ufoNotice = ufoNotice
        if let lastDate {
            let dt = date.timeIntervalSince(lastDate)
            if dt.isFinite, dt > 0 {
                var retiredCommuter = false
                for id in agentIDs {
                    guard var agent = agents[id] else { continue }
                    let x = agent.x, y = agent.y
                    if !drivers.reduceMotion,
                       !agent.isJogger || (self.drivers.campJoggersActive && drivers.campJoggersActive),
                       !isPaused(agent, at: date) {
                        // A cheer pauses the current trip rather than letting its
                        // whole elapsed interval catch up once the pose ends.
                        let resumes = agent.shelter == nil
                            ? max(agent.cheerUntil ?? lastDate, agent.leapUntil ?? lastDate, lastDate) : lastDate
                        integrate(&agent, dt: min(dt, max(0, date.timeIntervalSince(resumes))))
                    }
                    if case .stroll = agent.assignment, id.hasPrefix("commuter-") {
                        agents.removeValue(forKey: id)
                        retiredCommuter = true
                        continue
                    }
                    let moved = hypot(agent.x - x, agent.y - y)
                    agent.reportedSpeed = moved > 0.000_01 ? max(walkingSpeed(agent), moved / CGFloat(dt)) : 0
                    agents[id] = agent
                }
                if retiredCommuter { refreshAgentIDs() }
            }
        }
        self.hazards = hazards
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
        if !drivers.reduceMotion {
            reviewHazards(at: date, changed: hazardChanged || (needsRetarget && !hazards.isEmpty))
            if celebrationBegan { celebrate(at: date) }
        }
        if let ferry, portOpen { samplePort(ferry, at: date) }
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
            guard var agent = agents[id] else { continue }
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
        refreshAgentIDs()
    }

    private func celebrate(at date: Date) {
        for id in corgiIDs {
            guard var agent = agents[id], !isCrossing(agent), noticedUFO(agent) == nil else { continue }
            agent.leapUntil = max(agent.leapUntil ?? date, date.addingTimeInterval(2.5))
            agents[id] = agent
        }
        guard !drivers.pedestrianUmbrellas else { return }
        var occupied = Set<Int>()
        for id in agentIDs {
            guard var agent = agents[id], case .hub = agent.assignment,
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

    /// The sidewalk graph the crowd walks; fantasy shamblers share it.
    var navGraph: CityNavGraph { graph }

    /// Walkers (never corgis) within `radius` of `threat` flash a "!" and
    /// hurry along the graph to a sidewalk node farther from it.
    func startle(awayFrom threat: CGPoint, radius: CGFloat, reason: String, at date: Date) {
        var changed = false
        for id in agentIDs {
            guard var agent = agents[id], agent.archetype != .corgi,
                  agent.shelter == nil, agent.deferredTrip == nil, !isCrossing(agent) else { continue }
            if let until = agent.alarmUntil, date < until { continue }
            let distance = hypot(agent.x - threat.x, agent.y - threat.y)
            guard distance <= radius else { continue }
            agent.alarmUntil = date.addingTimeInterval(4)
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
                guard let agent = agents[id], agent.shelter == nil, agent.deferredTrip == nil, !agent.studyTrip,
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
                 state: .idle, emote: "emote.wonder", finalPoint: spot.spot)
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
        for frame in frames {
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
        case .walk, .hurry:
            return CityAgentSprite(candidates: walk, flipX: heading.flipX, wantsUmbrellaOverlay: false)
        case .umbrellaWalk:
            return CityAgentSprite(
                candidates: ["actor.researcher.umbrella"] + walk,
                flipX: heading.flipX,
                wantsUmbrellaOverlay: true
            )
        case .idle, .chat:
            return pose(archetype, action: "idle", heading: heading)
        case .sit:
            return pose(archetype, action: "sit", heading: heading)
        case .wait:
            return pose(archetype, action: "wait", heading: heading)
        case .work, .repair:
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
        let ownPlots = knownPlots(next.ownJobPlotIDs + eventOwnJobs.keys.sorted(), limit: 4)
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
        operatorCount = max(operatorCount, ownPlots.count)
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
        let repairs = knownPlots(quarantined + drains.filter {
            !recovered.contains($0) && next.ruinTiers[$0] == nil
        }, limit: 5)
        let hoists = knownPlots(next.hoistPlotIDs.filter {
            !repairs.contains($0) && next.ruinTiers[$0] == nil
        }, limit: 5 - repairs.count)
        let labor = repairs.map { AgentAssignment.repair(plot: $0) } + hoists.map { AgentAssignment.hoist(plot: $0) }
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
        let strollerCount = streetIDs.isEmpty ? 0 : Self.strollerCount(runningJobs: next.runningJobs)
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
        let peerPlots = deliveryPlots.filter { !own.contains($0) }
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

        updateCampers(pending: next.pendingJobs.isEmpty ? queuedEdges : next.pendingJobs, dispatched: dispatched)
        updateDropoffs(next.recentDropoffs)
        if agents.count != rosterCount || retiredStroller { refreshAgentIDs() }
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

    private func updateDropoffs(_ dropoffs: [CityVehicleSystem.Dropoff]) {
        for jobID in handledDropoffs.keys where !dropoffs.contains(where: { $0.jobID == jobID }) {
            handledDropoffs.removeValue(forKey: jobID)
        }
        for dropoff in dropoffs where handledDropoffs[dropoff.jobID] != dropoff.date {
            handledDropoffs[dropoff.jobID] = dropoff.date
            let alreadyWalking = agents.values.contains {
                switch $0.assignment {
                case let .dispatched(_, jobID): jobID == dropoff.jobID
                case let .own(plot, _): plot == dropoff.plotID
                default: false
                }
            }
            guard !alreadyWalking, let door = graph.doorway(forPlot: dropoff.plotID),
                  let curb = graph.nearestNode(to: dropoff.walkAccess, kinds: [.sidewalk, .apron, .crosswalk]),
                  curb != door else { continue }
            guard agents.count < 100 else { continue }
            let id = "commuter-\(dropoff.jobID)"
            assign(id, .researcher, slot: cityStableByteHash(id) & 7,
                   .dispatched(plot: dropoff.plotID, jobID: dropoff.jobID), at: curb)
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
        let identity = Identity(id: id, archetype: role, appearanceSeed: seed,
                                accentHue: role == .own ? 0.11 : spacedHue(base + slot),
                                animationPhase: Double(seed & 0x3FFF) / 48)
        var agent = Agent(identity: identity, assignment: job)
        let point = starting ?? nodeWaypoint(origin)
        agent.x = point.x; agent.y = point.y; agent.z = point.z
        agent.nodeID = origin
        beginNextLeg(&agent)
        agents[id] = agent
    }

    private func reassign(_ agent: inout Agent, _ job: AgentAssignment) {
        agent.assignment = job
        agent.tripIndex = 0
        agent.reportedSpeed = 0
        beginNextLeg(&agent)
    }

    private func targetPlot(_ job: AgentAssignment) -> String? {
        switch job {
        case let .own(plot, _), let .repair(plot), let .hoist(plot),
             let .follow(_, plot), let .research(plot, _), let .dispatched(plot, _): plot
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
        let checkHazards = agent.archetype != .corgi && !hazards.isEmpty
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
            points.append(Waypoint(x: finalPoint.x, y: finalPoint.y, z: last.z))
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
        if agent.shelter != nil {
            agent.deferredTrip = trip
            return
        }
        if agent.archetype != .corgi, !hazards.isEmpty, isCrossing(agent) {
            agent.deferredTrip = trip
            agent.reviewAfterCrossing = true
            hazardReviewPending = true
        } else if route(&agent, toward: trip) {
            agent.deferredTrip = nil
        } else if !hazards.isEmpty, agent.archetype != .corgi {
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
            guard var agent = agents[id], agent.archetype != .corgi,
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
        let path = origin.flatMap(localPath) ?? (origin == opposite ? nil : opposite.flatMap(localPath))
        guard let path else { waitOutHazard(&agent); return }
        agent.reasonText = reason
        agent.arrivalReasonText = reason
        installTrip(&agent, path: path, dwell: .infinity, arrival: .idle, emote: nil, partner: nil)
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
        let base: CGFloat
        switch agent.archetype {
        case .corgi:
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
        if drivers.reduceMotion { return true }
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
        case let .own(plot, jobID):
            guard let door = graph.doorway(forPlot: plot) else { holdIdle(&agent); return }
            let goal = leg.isMultiple(of: 2) ? door : plotPatrolNodes[plot] ?? door
            let atDoor = goal == door
            let suffix = jobSuffix(jobID)
            head(&agent, to: goal, plot: plot,
                 reason: leg == 0 ? "Walking to \(label(plot))\(suffix)" : "Checking on \(label(plot))\(suffix)",
                 arrivalReason: atDoor ? "Working at \(label(plot))\(suffix)" : "Patrolling \(label(plot))\(suffix)",
                 dwell: atDoor ? 5 : 2.2, state: atDoor ? .work : .idle, emote: atDoor ? "emote.spark" : nil)
        case let .repair(plot), let .hoist(plot):
            guard let door = graph.doorway(forPlot: plot) else { holdIdle(&agent); return }
            let repair = agent.assignment == .repair(plot: plot)
            let reason = if repair {
                drivers.ruinTiers[plot] == .quarantined ? "Repairing quarantined \(label(plot))" : "Repairing drained \(label(plot))"
            } else {
                "Helping build \(label(plot))"
            }
            head(&agent, to: door, plot: plot, reason: reason, state: repair ? .repair : .work, emote: "emote.spark")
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
        case let .dispatched(plot, jobID):
            guard let door = graph.doorway(forPlot: plot) else { holdIdle(&agent); return }
            if leg == 0 {
                head(&agent, to: door, plot: plot, reason: "Walking to \(label(plot))\(jobSuffix(jobID))",
                     arrivalReason: "Starting work at \(label(plot))\(jobSuffix(jobID))", dwell: 6,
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
                return (previous.x + dx * t, previous.y + dy * t, previous.z + (point.z - previous.z) * t, dx, dy)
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
            let ownLantern = agent.archetype == .own && agent.plotID != nil
            let courierLantern = agent.archetype == .courier && agent.identity.appearanceSeed & 1 == 0
            let seatedCamper = if case .camp = agent.assignment { agent.baseState == .sit } else { false }
            let pendingJobID: String? = if case let .camp(_, job) = agent.assignment { job?.id } else { nil }
            let heading = noticedUFO(agent).map { AgentHeading.from(dx: $0.x - agent.x, dy: $0.y - agent.y) }
                ?? agent.heading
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
                reasonText: presented.reason ?? agent.reasonText,
                carriesLantern: walking && (ownLantern || courierLantern),
                emote: presented.emote,
                plotID: agent.plotID,
                animationPhase: agent.identity.animationPhase,
                speed: !walking && isPaused(agent, at: date) ? 0 : agent.reportedSpeed,
                partnerID: presented.partnerID,
                seatedCamper: seatedCamper,
                pendingJobID: pendingJobID
            ))
        }
    }

    private func presentation(_ agent: Agent, at date: Date) -> (state: AgentState, emote: String?, partnerID: String?, reason: String?) {
        if agent.isJogger, !drivers.campJoggersActive {
            return (.idle, nil, nil, "Pausing the campground jog")
        }
        if noticedUFO(agent) != nil {
            return (.sit, "emote.alarm", nil, "Watching the low-flying saucer")
        }
        if !drivers.reduceMotion,
           (agent.shelter != nil && agent.modeTrip) || (agent.alarmUntil.map { date <= $0 } ?? false) {
            return (agent.modeTrip && !agent.waitingForSignal ? .hurry : .idle, "emote.alarm", nil, agent.reasonText)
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
