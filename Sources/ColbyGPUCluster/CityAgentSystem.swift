import CoreGraphics
import Foundation

/// Scheduler and interaction inputs for the crowd. Geometry stays on
/// the nav graph; only these knobs retarget agents.
struct CityAgentDrivers: Sendable, Equatable {
    var isStorm: Bool = false
    var briskness: Double = 0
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
        case corgi(slot: Int)
        case follow(operatorID: String, plot: String)
        case wander(slot: Int)
        case social(partner: String, slot: Int)
        case research(plot: String, jobID: String?)
        case camp(slot: Int, job: PendingJob?)
        case dispatched(plot: String, jobID: String)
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
        var leapUntil: Date?
        var leapPlotID: String?
        var cheerUntil: Date?
    }

    private let localStreets: [[(CGFloat, CGFloat)]]
    private let campgrounds: [CGPoint]
    private let corgiActivities: [String: CityWhimsy.ActivityScene]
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

    private var drivers = CityAgentDrivers()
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
         campgrounds: [CGPoint] = [], civicChasm: CGRect? = nil) {
        self.graph = graph
        self.campgrounds = campgrounds
        self.corgiActivities = placement.activities.filter { $0.value.kind == .picnic || $0.value.kind == .dogWalk }
        if let civicChasm {
            self.localStreets = scape.localStreets.filter { street in
                !street.contains { CityRenderer.isCivicRoadPoint($0, chasm: civicChasm, gate: scape.worksGate) }
            }
        } else {
            self.localStreets = scape.localStreets
        }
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
    }

    /// Steps every agent to `date`. The first call settles the roster in place.
    /// Later calls integrate `date - last`. Gaps over a couple of seconds fast-forward
    /// along the current polyline instead of teleporting.
    func advance(to date: Date, drivers: CityAgentDrivers) {
        if let lastDate {
            let dt = date.timeIntervalSince(lastDate)
            if dt.isFinite, dt > 0 {
                var retiredCommuter = false
                for id in agentIDs {
                    guard var agent = agents[id] else { continue }
                    let x = agent.x, y = agent.y
                    if !drivers.reduceMotion, !isPaused(agent, at: date) {
                        // A cheer pauses the current trip rather than letting its
                        // whole elapsed interval catch up once the pose ends.
                        let resumes = max(agent.cheerUntil ?? lastDate, agent.leapUntil ?? lastDate, lastDate)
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
        if lastDate == nil || self.drivers != drivers || lastConsumedEventSerial != drivers.eventSerial || campSeatFreed {
            campSeatFreed = false
            let count = max(0, drivers.eventSerial - lastConsumedEventSerial)
            retarget(drivers: drivers, events: drivers.events.suffix(count), at: date)
            lastConsumedEventSerial = drivers.eventSerial
        }
        if lastDate == nil {
            for id in agentIDs {
                guard var agent = agents[id], agent.modeTrip, !isPaused(agent, at: date) else { continue }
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

    struct LocalWalkers {
        let strollers: [Stroller]
        let runners: [WoodlandRunner]
    }

    func localWalkers(runningJobs: Int, at date: Date, reduceMotion: Bool, visible: Bool) -> LocalWalkers {
        guard visible else { return LocalWalkers(strollers: [], runners: []) }
        return LocalWalkers(
            strollers: Self.strollers(localStreets: localStreets, runningJobCount: runningJobs, date: date, reduceMotion: reduceMotion),
            runners: Self.woodlandRunners(centers: campgrounds, date: date, reduceMotion: reduceMotion)
        )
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

    struct WoodlandRunner: Equatable, Sendable {
        let x: CGFloat
        let y: CGFloat
        let headingX: CGFloat
        let headingY: CGFloat
        let bobPhase: Double
        let colorKey: String
    }

    struct Stroller: Equatable, Sendable {
        let x: CGFloat
        let y: CGFloat
        let colorKey: String
        let headingX: CGFloat
        let headingY: CGFloat
    }

    /// City and street: two deterministic runners circle each woodland campground.
    /// Every loop stays within 3.8 world units of its supplied center.
    static func woodlandRunners(
        centers: [CGPoint],
        date: Date,
        reduceMotion: Bool
    ) -> [WoodlandRunner] {
        let seconds = date.timeIntervalSinceReferenceDate
        var runners: [WoodlandRunner] = []
        runners.reserveCapacity(centers.count * 2)

        for (centerIndex, center) in centers.enumerated() {
            for slot in 0..<2 {
                let identity = "woodland-runner-\(centerIndex)-\(slot)"
                let seed = CityWhimsy.unitSeed(identity)
                let radiusSeed = CityWhimsy.positiveRemainder(seed * 7.13 + 0.23, 1)
                let minorRadiusSeed = CityWhimsy.positiveRemainder(seed * 11.17 + 0.37, 1)
                let majorRadius = CGFloat(3 + radiusSeed * 0.8)
                let minorRadius = CGFloat(1.8 + minorRadiusSeed * 0.5)
                let rotation = CityWhimsy.positiveRemainder(seed * 5.19 + 0.41, 1) * .pi * 2
                let direction: Double = slot.isMultiple(of: 2) ? 1 : -1
                let loopSpeed = 0.105 + seed * 0.02
                let phase = reduceMotion
                    ? seed
                    : CityWhimsy.positiveRemainder(seconds * loopSpeed * direction + seed, 1)
                let angle = phase * .pi * 2
                let cosAngle = CGFloat(cos(angle))
                let sinAngle = CGFloat(sin(angle))
                let cosRotation = CGFloat(cos(rotation))
                let sinRotation = CGFloat(sin(rotation))

                let localX = majorRadius * cosAngle
                let localY = minorRadius * sinAngle
                let travelDirection = CGFloat(direction)
                let localTangentX = -majorRadius * sinAngle * travelDirection
                let localTangentY = minorRadius * cosAngle * travelDirection
                let tangentX = localTangentX * cosRotation - localTangentY * sinRotation
                let tangentY = localTangentX * sinRotation + localTangentY * cosRotation
                let tangentLength = hypot(tangentX, tangentY)

                runners.append(WoodlandRunner(
                    x: center.x + localX * cosRotation - localY * sinRotation,
                    y: center.y + localX * sinRotation + localY * cosRotation,
                    headingX: tangentX / tangentLength,
                    headingY: tangentY / tangentLength,
                    bobPhase: reduceMotion
                        ? 0
                        : CityWhimsy.positiveRemainder(seconds * 12 + seed * .pi * 2, .pi * 2),
                    colorKey: identity
                ))
            }
        }
        return runners
    }

    /// Street band only: deterministic sidewalk walkers that ping-pong along local streets.
    static func strollers(
        localStreets: [[(CGFloat, CGFloat)]],
        runningJobCount: Int,
        date: Date,
        reduceMotion: Bool
    ) -> [Stroller] {
        guard !localStreets.isEmpty else { return [] }

        let totalCount = min(4 + max(0, runningJobCount) * 3, 28)
        let seconds = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        var strollers: [Stroller] = []
        strollers.reserveCapacity(totalCount)

        for index in 0..<totalCount {
            let streetIndex = index % localStreets.count
            let slot = index / localStreets.count
            let street = localStreets[streetIndex]
            let length = polylineLength(street)
            guard length > 0 else { continue }

            let seed = CityWhimsy.unitSeed("stroller:\(streetIndex):\(slot)")
            let phase = reduceMotion
                ? seed
                : CityWhimsy.positiveRemainder(seconds * 0.45 / Double(length) + seed, 1)
            let forward = phase < 0.5
            let distance = CGFloat(1 - abs(2 * CityWhimsy.positiveRemainder(phase, 1) - 1)) * length
            let pose = strollerPose(on: street, distance: distance, length: length)
            let side: CGFloat = slot.isMultiple(of: 2) ? 1 : -1
            let offsetX = -pose.pathHeadingY * 0.6 * side
            let offsetY = pose.pathHeadingX * 0.6 * side

            strollers.append(Stroller(
                x: pose.x + offsetX,
                y: pose.y + offsetY,
                colorKey: "stroller-\(streetIndex)-\(slot)",
                headingX: reduceMotion ? 1 : (forward ? pose.pathHeadingX : -pose.pathHeadingX),
                headingY: reduceMotion ? 0 : (forward ? pose.pathHeadingY : -pose.pathHeadingY)
            ))
        }
        return strollers
    }

    private static func polylineLength(_ path: [(CGFloat, CGFloat)]) -> CGFloat {
        zip(path, path.dropFirst()).reduce(0) { total, segment in
            total + hypot(segment.1.0 - segment.0.0, segment.1.1 - segment.0.1)
        }
    }

    private static func strollerPose(
        on path: [(CGFloat, CGFloat)],
        distance: CGFloat,
        length: CGFloat
    ) -> (x: CGFloat, y: CGFloat, pathHeadingX: CGFloat, pathHeadingY: CGFloat) {
        var remaining = min(max(0, distance), length)
        var lastDirection: (x: CGFloat, y: CGFloat)?

        for (start, end) in zip(path, path.dropFirst()) {
            let dx = end.0 - start.0
            let dy = end.1 - start.1
            let segmentLength = hypot(dx, dy)
            guard segmentLength > 0 else { continue }
            let direction = (x: dx / segmentLength, y: dy / segmentLength)
            lastDirection = direction
            if remaining <= segmentLength {
                let fraction = remaining / segmentLength
                return (
                    start.0 + dx * fraction,
                    start.1 + dy * fraction,
                    direction.x,
                    direction.y
                )
            }
            remaining -= segmentLength
        }

        let endpoint = path.last ?? (0, 0)
        let direction = lastDirection ?? (x: 1, y: 0)
        return (endpoint.0, endpoint.1, direction.x, direction.y)
    }

    // MARK: - Sprites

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
        var completed = false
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
            case let .jobCompleted(job, plots, _, isOwn, celebrate):
                removeJob(job.id, from: plots)
                if date.timeIntervalSince(stamped.date) <= 3.5 {
                    completed = completed || celebrate
                    if isOwn { completedOwn.formUnion(plots) }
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

        let drained = knownPlots(next.drainedPlotIDs.filter { !recovered.contains($0) } + eventDrains.sorted(), limit: 5)
        let hoists = knownPlots(next.hoistPlotIDs.filter { !drained.contains($0) }, limit: 5 - drained.count)
        let labor = drained.map { AgentAssignment.repair(plot: $0) } + hoists.map { AgentAssignment.hoist(plot: $0) }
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
            assign("worker-\(slot)", .worker, slot: slot, job, at: origin ?? worksNode(slot))
        }

        for slot in 0..<2 {
            let id = "courier-\(slot)"
            assign(id, .courier, slot: slot, .courier(slot: slot), at: worksNode(slot))
            guard var agent = agents[id], let plot = agent.plotID, !deliveryPlots.contains(plot) else { continue }
            beginCourierLeg(&agent, slot: slot, returnToWorks: false)
            agents[id] = agent
        }
        for slot in 0..<3 {
            assign("visitor-\(slot)", .visitor, slot: slot, .stroll(slot: slot), at: leisureNode(slot))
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
            let id = "corgi-\(slot)"
            assign(id, .corgi, slot: slot, job, at: origin)
            if completed { agents[id]?.leapUntil = date.addingTimeInterval(2.5) }
        }

        updateCampers(pending: next.pendingJobs.isEmpty ? queuedEdges : next.pendingJobs, dispatched: dispatched)
        updateDropoffs(next.recentDropoffs)
        if agents.count != rosterCount { refreshAgentIDs() }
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
        let waitingCount = min(8, max(queue.count, drivers.pendingGPU - (drivers.ownQueuedJob == nil ? 0 : 1)))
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
                  let curb = graph.nearestNode(to: dropoff.position, kinds: [.sidewalk, .apron, .crosswalk]),
                  curb != door else { continue }
            guard agents.count < 60 else { continue }
            let id = "commuter-\(dropoff.jobID)"
            assign(id, .researcher, slot: cityStableByteHash(id) & 7,
                   .dispatched(plot: dropoff.plotID, jobID: dropoff.jobID), at: curb)
        }
    }

    private func assign(_ id: String, _ role: AgentArchetype, slot: Int, _ job: AgentAssignment, at origin: Int?) {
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
        let point = nodeWaypoint(origin)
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
    private func routeOrigin(for agent: Agent) -> Int? {
        guard agent.modeTrip else { return agent.nodeID }
        var remaining = agent.legDist
        for (a, b) in zip(agent.waypoints, agent.waypoints.dropFirst()) {
            let length = hypot(b.x - a.x, b.y - a.y)
            if remaining <= length {
                return (remaining < length * 0.5 ? a.node ?? b.node : b.node ?? a.node) ?? agent.nodeID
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
        partner: String?
    ) -> Bool {
        let path: [Int]
        if origin == goal {
            path = [origin]
        } else if graph.neighbors[origin].contains(goal) {
            path = [origin, goal]
        } else {
            guard let route = graph.path(from: origin, to: goal) else { return false }
            path = route
        }
        var points: [Waypoint] = []
        points.reserveCapacity(path.count + 1)
        let first = graph.nodes[origin]
        if hypot(first.x - agent.x, first.y - agent.y) > 0.000_001 {
            points.append(Waypoint(x: agent.x, y: agent.y, z: agent.z))
        }
        points.append(contentsOf: path.lazy.map(nodeWaypoint))
        let length = polylineLength(points)
        agent.destinationID = goal
        agent.arrivalState = arrival
        agent.arrivalEmote = emote
        agent.arrivalDwell = dwell
        agent.arrivalPartner = partner
        agent.waypoints = points
        agent.legLength = length
        if length <= 0.000_001 {
            arrive(&agent)
            return true
        }
        agent.legDist = 0
        agent.modeTrip = true
        agent.baseState = .walk
        agent.emote = nil
        agent.partnerID = nil
        agent.nodeID = origin
        agent.dwell = 0
        applySample(&agent)
        return true
    }

    private func head(
        _ agent: inout Agent, to goal: Int, plot: String? = nil, reason: String,
        arrivalReason: String? = nil, dwell: TimeInterval = .infinity, state: AgentState = .idle,
        emote: String? = nil, partner: String? = nil
    ) {
        agent.plotID = plot
        agent.reasonText = reason
        agent.arrivalReasonText = arrivalReason ?? reason
        guard let origin = routeOrigin(for: agent),
              startTrip(&agent, from: origin, to: goal, dwell: dwell, arrival: state, emote: emote, partner: partner) else {
            holdIdle(&agent)
            return
        }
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
            case .dispatched: base = 2.9
            case .own: base = 2.6
            default: base = 2.25
            }
        }
        guard drivers.isStorm else { return base }
        let brisk = drivers.briskness.isFinite ? max(0, drivers.briskness) : 0
        return base * CGFloat(1 + 0.6 * brisk)
    }

    private func isPaused(_ agent: Agent, at date: Date) -> Bool {
        if drivers.reduceMotion { return true }
        if agent.archetype == .corgi, let until = agent.leapUntil, date <= until { return true }
        if let until = agent.cheerUntil, date <= until { return true }
        if celebrating(agent, at: date) { return true }
        return false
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
            let speed = walkingSpeed(agent)
            let left = max(0, agent.legLength - agent.legDist)
            let timeToEnd = Double(left / speed)
            if timeToEnd > remaining {
                agent.legDist += speed * CGFloat(remaining)
                applySample(&agent)
                return
            }
            remaining -= timeToEnd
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
        if let destination = agent.destinationID, graph.nodes.indices.contains(destination) {
            let node = graph.nodes[destination]
            agent.x = node.x
            agent.y = node.y
            agent.z = node.z
            agent.nodeID = destination
        } else {
            agent.legDist = agent.legLength
            applySample(&agent)
        }
        agent.legDist = agent.legLength
        agent.modeTrip = false
        agent.baseState = agent.arrivalState
        agent.reasonText = agent.arrivalReasonText
        agent.emote = agent.arrivalEmote
        agent.partnerID = agent.arrivalPartner
        agent.dwell = agent.arrivalDwell
        if agent.arrivalState == .sit {
            if case .camp = agent.assignment,
               let camp = campgrounds.min(by: { hypot($0.x - agent.x, $0.y - agent.y) < hypot($1.x - agent.x, $1.y - agent.y) }) {
                agent.heading = AgentHeading.from(dx: camp.x - agent.x, dy: camp.y - agent.y)
            } else if let node = agent.nodeID, let bench = benches.first(where: { $0.node == node }) {
                agent.heading = AgentHeading.from(dx: bench.x - agent.x, dy: bench.y - agent.y)
            }
        }
    }

    private func beginNextLeg(_ agent: inout Agent) {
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
            head(&agent, to: door, plot: plot, reason: repair ? "Repairing drained \(label(plot))" : "Helping build \(label(plot))",
                 state: repair ? .repair : .work, emote: "emote.spark")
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
            frames.append(CityAgentFrame(
                id: id,
                archetype: agent.archetype,
                state: presented.state,
                heading: agent.heading,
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
                partnerID: presented.partnerID
            ))
        }
    }

    private func presentation(_ agent: Agent, at date: Date) -> (state: AgentState, emote: String?, partnerID: String?, reason: String?) {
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
        if agent.modeTrip {
            if drivers.reduceMotion {
                state = .idle
            } else if drivers.isStorm {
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
        if case .dispatched = agent.assignment { return true }
        return false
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
