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
    /// 0..<1. Own agents keep a fixed marigold; everyone else is spaced by the golden ratio.
    let accentHue: Double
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
    }

    private struct BenchAnchor {
        var node: Int
        var x: CGFloat
        var y: CGFloat
    }

    private enum Job: Equatable {
        case ownWork
        case repair
        case hoist
        case hubIdle(slot: Int)
        case shuttle(slot: Int)
        case stroll(slot: Int)
        case corgi(slot: Int)
        case wander(slot: Int)
        case chat
        case sit(bench: Int)
        case queue(index: Int)
    }

    private struct Spawn {
        var id: String
        var archetype: AgentArchetype
        var job: Job
        var plotID: String?
        var partnerID: String?
    }

    private struct Agent {
        var id: String
        var archetype: AgentArchetype
        var job: Job
        var heading: AgentHeading
        var animationPhase: Double
        var plotID: String?
        var partnerID: String?
        var x: CGFloat
        var y: CGFloat
        var z: CGFloat
        var baseState: AgentState
        var emote: String?
        var modeTrip: Bool
        var waypoints: [Waypoint]
        var legLength: CGFloat
        var legDist: CGFloat
        var dwell: TimeInterval
        var nodeID: Int?
        var destinationID: Int?
        var tripIndex: Int
        var arrivalState: AgentState
        var arrivalEmote: String?
        var arrivalDwell: TimeInterval
        var arrivalPartner: String?
        var homeState: AgentState
        var homeEmote: String?
        var reportedSpeed: CGFloat
        var leapUntil: Date?
        var leapPlotID: String? = nil
        var cheerUntil: Date?
        var shuttleA: Int?
        var shuttleB: Int?
    }

    private let localStreets: [[(CGFloat, CGFloat)]]
    private let campgrounds: [CGPoint]
    private let corgiActivities: [String: CityWhimsy.ActivityScene]
    private let graph: CityNavGraph
    private let plots: [PlotBox]
    private let plotByID: [String: PlotBox]
    private let gpuIDs: [String]
    private let doorIDs: [Int]
    private let parkIDs: [Int]
    private let strollIDs: [Int]
    private let wanderIDs: [Int]
    private let benches: [BenchAnchor]
    private let benchNodes: Set<Int>
    private let petNodes: [Int]
    private let chatPair: (Int, Int)
    private let bridgeAim: CGPoint

    private var drivers = CityAgentDrivers()
    private var agents: [String: Agent] = [:]
    private var lastDate: Date?
    private var agentIDs: [String] = []
    private var corgiIDs: [String] = []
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
                minX: plot.x,
                minY: plot.y,
                maxX: plot.x + plot.w,
                maxY: plot.y + plot.d,
                civic: plot.isCivic
            )
        }
        plots = boxes
        plotByID = Dictionary(uniqueKeysWithValues: boxes.map { ($0.id, $0) })
        gpuIDs = boxes.filter { !$0.civic }.map(\.id).sorted()
        doorIDs = graph.nodes.compactMap { $0.kind == .doorway ? $0.id : nil }
        parkIDs = graph.nodes.compactMap { $0.kind == .park ? $0.id : nil }
        let ground = graph.nodes.compactMap { node -> Int? in
            switch node.kind {
            case .sidewalk, .bridge, .crosswalk, .park: return node.id
            default: return nil
            }
        }
        strollIDs = parkIDs.count >= 2 ? parkIDs : ground
        var wander = doorIDs
        var seenDoors = Set(doorIDs)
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
        petNodes = pets

        chatPair = CityAgentSystem.chatAnchors(graph: graph, candidates: parkIDs.isEmpty ? ground : parkIDs)
        let deck = scape.bridgeDeck
        bridgeAim = CGPoint(x: deck.max.0, y: (deck.min.1 + deck.max.1) / 2)
    }

    /// Steps every agent to `date`. The first call settles the roster in place.
    /// Later calls integrate `date - last`. Gaps over a couple of seconds fast-forward
    /// along the current polyline instead of teleporting.
    func advance(to date: Date, drivers: CityAgentDrivers) {
        if lastDate == nil || self.drivers != drivers {
            self.drivers = drivers
            reconcile()
        }
        if let lastDate {
            var dt = date.timeIntervalSince(lastDate)
            if !dt.isFinite || dt < 0 { dt = 0 }
            if dt > 0 {
                for id in agentIDs {
                    guard var agent = agents[id] else { continue }
                    let beforeX = agent.x
                    let beforeY = agent.y
                    let cruise = walkingSpeed(agent)
                    if !isPaused(agent, at: date) {
                        integrate(&agent, dt: dt)
                    }
                    let moved = hypot(agent.x - beforeX, agent.y - beforeY)
                    if moved > 0.000_01 {
                        let implied = CGFloat(moved / CGFloat(dt))
                        agent.reportedSpeed = max(cruise, implied)
                        if moved > 0.002 {
                            agent.heading = AgentHeading.from(dx: agent.x - beforeX, dy: agent.y - beforeY)
                        }
                    } else if isPaused(agent, at: date) || !agent.modeTrip {
                        agent.reportedSpeed = 0
                    } else {
                        agent.reportedSpeed = cruise
                    }
                    agents[id] = agent
                }
            }
        } else {
            for id in agents.keys {
                guard var agent = agents[id] else { continue }
                if agent.modeTrip, !isPaused(agent, at: date) {
                    agent.reportedSpeed = walkingSpeed(agent)
                } else {
                    agent.reportedSpeed = 0
                }
                agents[id] = agent
            }
        }
        self.lastDate = date
        fixChatHeadings()
        publish(at: date)
    }

    func react(near point: CGPoint, radius: CGFloat, kind: CityAgentReaction, at date: Date) {
        let radius = max(0, radius)
        for id in agents.keys.sorted() {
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

    private func reconcile() {
        let specs = roster()
        let ids = Set(specs.map(\.id))
        for id in agents.keys where !ids.contains(id) {
            agents.removeValue(forKey: id)
        }
        for spec in specs where agents[spec.id] == nil {
            if let agent = makeAgent(spec) {
                agents[spec.id] = agent
            }
        }
        agentIDs = agents.keys.sorted()
        corgiIDs = agentIDs.filter { agents[$0]?.archetype == .corgi }
    }

    private func roster() -> [Spawn] {
        var specs: [Spawn] = []
        for plot in knownPlots(drivers.ownJobPlotIDs, limit: 4) {
            specs.append(Spawn(id: "own-\(plot)", archetype: .own, job: .ownWork, plotID: plot, partnerID: nil))
        }
        let drained = knownPlots(drivers.drainedPlotIDs, limit: 8)
        let drainedSet = Set(drained)
        let hoist = knownPlots(drivers.hoistPlotIDs, limit: 8).filter { !drainedSet.contains($0) }
        let workerCount = min(5, max(2, drained.count + hoist.count))
        for index in 0..<workerCount {
            if index < drained.count {
                let plot = drained[index]
                specs.append(Spawn(id: "worker-\(index)", archetype: .worker, job: .repair, plotID: plot, partnerID: nil))
            } else if index - drained.count < hoist.count {
                let plot = hoist[index - drained.count]
                specs.append(Spawn(id: "worker-\(index)", archetype: .worker, job: .hoist, plotID: plot, partnerID: nil))
            } else {
                specs.append(Spawn(id: "worker-\(index)", archetype: .worker, job: .hubIdle(slot: index), plotID: nil, partnerID: nil))
            }
        }
        for index in 0..<2 {
            specs.append(Spawn(id: "courier-\(index)", archetype: .courier, job: .shuttle(slot: index), plotID: nil, partnerID: nil))
        }
        for index in 0..<3 {
            specs.append(Spawn(id: "visitor-\(index)", archetype: .visitor, job: .stroll(slot: index), plotID: nil, partnerID: nil))
        }
        let researcherCount = min(12, max(4, gpuIDs.count / 6))
        let scholarCount = min(6, max(2, researcherCount / 2))
        for index in 0..<researcherCount {
            let job: Job
            if index == 0 {
                job = .chat
            } else if index == 1, !benches.isEmpty {
                job = .sit(bench: 0)
            } else {
                job = .wander(slot: index)
            }
            let partner = index == 0 ? "scholar-0" : nil
            specs.append(Spawn(id: "researcher-\(index)", archetype: .researcher, job: job, plotID: nil, partnerID: partner))
        }
        for index in 0..<scholarCount {
            let job: Job
            if index == 0 {
                job = .chat
            } else if index == 1, benches.count > 1 {
                job = .sit(bench: 1)
            } else {
                job = .wander(slot: 100 + index)
            }
            let partner = index == 0 ? "researcher-0" : nil
            specs.append(Spawn(id: "scholar-\(index)", archetype: .scholar, job: job, plotID: nil, partnerID: partner))
        }
        let corgiCount = min(4, max(1, petNodes.count))
        for index in 0..<corgiCount {
            specs.append(Spawn(id: "corgi-\(index)", archetype: .corgi, job: .corgi(slot: index), plotID: nil, partnerID: nil))
        }
        let queueCount = min(8, max(0, drivers.pendingGPU))
        for index in 0..<queueCount {
            specs.append(Spawn(id: "pend-\(index)", archetype: .researcher, job: .queue(index: index), plotID: nil, partnerID: nil))
        }
        if specs.count > 60 {
            specs.removeLast(specs.count - 60)
        }
        return specs
    }

    private func knownPlots(_ ids: [String], limit: Int) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for id in ids {
            guard seen.insert(id).inserted, let plot = plotByID[id], !plot.civic else { continue }
            out.append(id)
            if out.count == limit { break }
        }
        return out
    }

    private func makeAgent(_ spec: Spawn) -> Agent? {
        guard !graph.nodes.isEmpty else { return nil }
        var agent = Agent(
            id: spec.id,
            archetype: spec.archetype,
            job: spec.job,
            heading: .sw,
            animationPhase: Double(cityStableByteHash("phase-\(spec.id)") & 0x3FFF) / 48,
            plotID: spec.plotID,
            partnerID: spec.partnerID,
            x: 0, y: 0, z: 0,
            baseState: .idle,
            emote: nil,
            modeTrip: false,
            waypoints: [],
            legLength: 0,
            legDist: 0,
            dwell: 10_000,
            nodeID: nil,
            destinationID: nil,
            tripIndex: 0,
            arrivalState: .idle,
            arrivalEmote: nil,
            arrivalDwell: 3,
            arrivalPartner: nil,
            homeState: .idle,
            homeEmote: nil,
            reportedSpeed: 0,
            leapUntil: nil,
            cheerUntil: nil,
            shuttleA: nil,
            shuttleB: nil
        )
        switch spec.job {
        case .ownWork:
            guard let plot = spec.plotID, let door = graph.doorway(forPlot: plot) else { return nil }
            post(&agent, at: door, state: .work, emote: "emote.spark", plotID: plot, heading: .sw)
        case .repair:
            guard let plot = spec.plotID, let door = graph.doorway(forPlot: plot) else { return nil }
            post(&agent, at: door, state: .repair, emote: "emote.spark", plotID: plot, heading: .sw)
        case .hoist:
            guard let plot = spec.plotID, let door = graph.doorway(forPlot: plot) else { return nil }
            post(&agent, at: door, state: .work, emote: "emote.spark", plotID: plot, heading: .sw)
        case .hubIdle(let slot):
            guard let spot = linePoint(distance: 7 + CGFloat(slot) * 0.85) ?? hubPoint() else { return nil }
            post(&agent, waypoint: spot.point, node: spot.node, state: .idle, emote: nil, plotID: nil, heading: facingBridge(from: spot.point))
        case .queue(let index):
            guard let spot = linePoint(distance: CGFloat(index) * 0.8) ?? hubPoint() else { return nil }
            let emote = index % 2 == 0 ? "emote.clock" : "emote.coffee"
            post(&agent, waypoint: spot.point, node: spot.node, state: .wait, emote: emote, plotID: nil, heading: facingBridge(from: spot.point))
        case .chat:
            let node = spec.archetype == .scholar ? chatPair.1 : chatPair.0
            guard graph.nodes.indices.contains(node) else { return nil }
            post(&agent, at: node, state: .chat, emote: nil, plotID: graph.nodes[node].plotID, heading: .se)
            agent.dwell = 8
            agent.partnerID = spec.partnerID
        case .sit(let bench):
            guard benches.indices.contains(bench) else { return nil }
            let anchor = benches[bench]
            let node = graph.nodes[anchor.node]
            let heading = AgentHeading.from(dx: anchor.x - node.x, dy: anchor.y - node.y)
            post(&agent, at: anchor.node, state: .sit, emote: nil, plotID: node.plotID, heading: heading)
            agent.dwell = 6
        case .shuttle(let slot):
            guard beginShuttle(&agent, slot: slot) else { return nil }
        case .stroll(let slot):
            guard beginCircuit(&agent, pool: strollIDs, slot: slot, salt: spec.id) else { return nil }
        case .corgi(let slot):
            let pool = corgiPool()
            guard beginCircuit(&agent, pool: pool, slot: slot, salt: spec.id) else { return nil }
        case .wander(let slot):
            guard beginCircuit(&agent, pool: wanderIDs, slot: slot, salt: spec.id) else { return nil }
        }
        return agent
    }

    private func post(
        _ agent: inout Agent,
        at node: Int,
        state: AgentState,
        emote: String?,
        plotID: String?,
        heading: AgentHeading
    ) {
        post(&agent, waypoint: nodeWaypoint(node), node: node, state: state, emote: emote, plotID: plotID, heading: heading)
    }

    private func post(
        _ agent: inout Agent,
        waypoint: Waypoint,
        node: Int,
        state: AgentState,
        emote: String?,
        plotID: String?,
        heading: AgentHeading
    ) {
        agent.x = waypoint.x
        agent.y = waypoint.y
        agent.z = waypoint.z
        agent.waypoints = [waypoint]
        agent.legLength = 0
        agent.legDist = 0
        agent.modeTrip = false
        agent.baseState = state
        agent.emote = emote
        agent.homeState = state
        agent.homeEmote = emote
        agent.nodeID = node
        agent.destinationID = node
        agent.heading = heading
        agent.plotID = plotID
        agent.dwell = 10_000
        agent.arrivalState = state
        agent.arrivalEmote = emote
        agent.arrivalDwell = 10_000
    }

    private func beginShuttle(_ agent: inout Agent, slot: Int) -> Bool {
        guard let hub = graph.transitHub ?? doorIDs.first ?? strollIDs.first else { return false }
        var goal = shuttleGoal(slot: slot, avoiding: hub)
        if goal == hub, let alternate = graph.neighbors[hub].first, alternate != hub {
            goal = alternate
        }
        agent.shuttleA = hub
        agent.shuttleB = goal
        agent.plotID = graph.nodes[goal].plotID
        return startTrip(
            &agent, from: hub, to: goal, dwell: 0,
            arrival: pendingHurry ? .hurry : .walk, emote: nil, partner: nil,
            progress: 0.42, fromStart: false
        )
    }

    private func beginCircuit(_ agent: inout Agent, pool: [Int], slot: Int, salt: String) -> Bool {
        guard !pool.isEmpty else { return false }
        let origin = pool[(cityStableByteHash("\(salt)-from") & Int.max) % pool.count]
        let saltGoal = "\(salt)-to-\(slot)"
        if let goal = pick(pool, salt: saltGoal, excluding: origin),
           startTrip(
            &agent, from: origin, to: goal,
            dwell: dwellSeconds(salt: "\(salt)-dwell", short: agent.archetype == .corgi || agent.archetype == .visitor),
            arrival: .idle, emote: nil, partner: nil, progress: 0.28, fromStart: false
           ) {
            return true
        }
        return startFallback(&agent, from: origin, fromStart: false)
    }

    private func shuttleGoal(slot: Int, avoiding hub: Int) -> Int {
        var doors: [Int] = []
        var seen = Set<Int>()
        for id in drivers.activePlotIDs {
            guard let door = graph.doorway(forPlot: id), seen.insert(door).inserted else { continue }
            doors.append(door)
        }
        if slot == 1 {
            for id in drivers.civicPlotIDs {
                guard let landing = graph.islandLanding(forPlot: id), seen.insert(landing).inserted else { continue }
                doors.insert(landing, at: 0)
            }
        }
        if doors.isEmpty {
            for id in gpuIDs {
                guard let door = graph.doorway(forPlot: id), door != hub, seen.insert(door).inserted else { continue }
                doors.append(door)
                if doors.count == 2 { break }
            }
        }
        if doors.isEmpty { return graph.neighbors[hub].first ?? hub }
        return doors[min(slot, doors.count - 1)]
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
        progress: CGFloat,
        fromStart: Bool
    ) -> Bool {
        guard graph.nodes.indices.contains(origin), graph.nodes.indices.contains(goal) else { return false }
        var points: [Waypoint]
        if origin == goal {
            guard let fallback = fallbackPoints(from: origin) else { return false }
            points = fallback.points
            agent.destinationID = fallback.destination
        } else if let path = graph.path(from: origin, to: goal), path.count >= 2 {
            points = path.map { nodeWaypoint($0) }
            agent.destinationID = goal
        } else if let fallback = fallbackPoints(from: origin) {
            points = fallback.points
            agent.destinationID = fallback.destination
        } else {
            return false
        }
        let length = polylineLength(points)
        guard length > 0.05 else { return false }
        agent.waypoints = points
        agent.legLength = length
        if fromStart {
            agent.legDist = 0
        } else {
            let reserve = walkingSpeed(agent) * 12
            if length > reserve + 0.4 {
                agent.legDist = length - reserve
            } else {
                agent.legDist = min(length * max(progress, 0.15), max(0, length - walkingSpeed(agent) * 0.35))
            }
        }
        agent.modeTrip = true
        agent.baseState = agent.archetype == .courier && pendingHurry ? .hurry : .walk
        agent.emote = nil
        agent.partnerID = nil
        agent.nodeID = origin
        agent.arrivalState = arrival
        agent.arrivalEmote = emote
        agent.arrivalDwell = dwell
        agent.arrivalPartner = partner
        agent.dwell = 0
        applySample(&agent)
        return true
    }

    private func startFallback(_ agent: inout Agent, from origin: Int, fromStart: Bool) -> Bool {
        guard let fallback = fallbackPoints(from: origin) else { return false }
        agent.waypoints = fallback.points
        agent.legLength = polylineLength(fallback.points)
        agent.legDist = fromStart ? 0 : min(agent.legLength * 0.35, max(0, agent.legLength - 0.2))
        agent.destinationID = fallback.destination
        agent.nodeID = origin
        agent.modeTrip = true
        agent.baseState = .walk
        agent.arrivalState = .idle
        agent.arrivalDwell = 2
        agent.arrivalEmote = nil
        agent.arrivalPartner = nil
        applySample(&agent)
        return agent.legLength > 0.05
    }

    private func fallbackPoints(from origin: Int) -> (points: [Waypoint], destination: Int)? {
        guard graph.nodes.indices.contains(origin) else { return nil }
        guard let next = graph.neighbors[origin].first else { return nil }
        return ([nodeWaypoint(origin), nodeWaypoint(next)], next)
    }

    private func corgiPool() -> [Int] {
        var pool = petNodes
        var seen = Set(petNodes)
        for id in petNodes {
            for next in graph.neighbors[id] where seen.insert(next).inserted {
                pool.append(next)
            }
        }
        return pool.count >= 2 ? pool : strollIDs
    }

    private func fixChatHeadings() {
        for id in agents.keys.sorted() {
            guard var agent = agents[id], agent.baseState == .chat, let partnerID = agent.partnerID, let other = agents[partnerID] else { continue }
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
            return 2.15
        case .courier:
            base = pendingHurry ? 3.2 : 2.5
        case .worker:
            base = 2.4
        case .own, .researcher, .scholar, .visitor:
            base = 2.25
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
            if speed < 0.05 || agent.legLength < 0.05 {
                agent.modeTrip = false
                agent.baseState = .idle
                agent.dwell = 1.5
                agent.emote = nil
                continue
            }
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
        agent.emote = agent.arrivalEmote
        agent.partnerID = agent.arrivalPartner
        agent.dwell = agent.arrivalDwell
        if agent.arrivalState == .sit, let node = agent.nodeID, let bench = benches.first(where: { $0.node == node }) {
            let spot = graph.nodes[node]
            agent.heading = AgentHeading.from(dx: bench.x - spot.x, dy: bench.y - spot.y)
        }
    }

    private func beginNextLeg(_ agent: inout Agent) {
        switch agent.job {
        case .ownWork, .repair, .hoist, .hubIdle, .queue:
            agent.modeTrip = false
            agent.baseState = agent.homeState
            agent.emote = agent.homeEmote
            agent.dwell = 10_000
            agent.partnerID = nil
        case .shuttle:
            guard let origin = agent.nodeID, let a = agent.shuttleA, let b = agent.shuttleB else {
                holdIdle(&agent)
                return
            }
            let goal = origin == b ? a : b
            agent.tripIndex += 1
            let state: AgentState = pendingHurry ? .hurry : .walk
            if !startTrip(&agent, from: origin, to: goal, dwell: 0, arrival: state, emote: nil, partner: nil, progress: 0, fromStart: true) {
                holdIdle(&agent)
            }
        case .stroll, .corgi, .wander, .chat, .sit:
            agent.tripIndex += 1
            wander(&agent)
        }
    }

    private func wander(_ agent: inout Agent) {
        guard let origin = agent.nodeID ?? graph.nearestNode(to: CGPoint(x: agent.x, y: agent.y)) else {
            holdIdle(&agent)
            return
        }
        let pool: [Int]
        switch agent.job {
        case .corgi: pool = corgiPool()
        case .stroll: pool = strollIDs
        default: pool = wanderIDs
        }
        for attempt in 0..<5 {
            let salt = "\(agent.id)#\(agent.tripIndex)#\(attempt)"
            guard let goal = pick(pool, salt: salt, excluding: origin) else { break }
            let arrival = arrivalPlan(agent, goal: goal, salt: salt)
            if startTrip(&agent, from: origin, to: goal, dwell: arrival.dwell, arrival: arrival.state, emote: arrival.emote, partner: nil, progress: 0, fromStart: true) {
                return
            }
        }
        if startFallback(&agent, from: origin, fromStart: true) { return }
        holdIdle(&agent)
    }

    private func arrivalPlan(_ agent: Agent, goal: Int, salt: String) -> (state: AgentState, emote: String?, dwell: TimeInterval) {
        if agent.archetype == .corgi {
            return (.idle, nil, 0.7 + unit(salt) * 0.8)
        }
        if benchNodes.contains(goal) {
            return (.sit, nil, 3 + unit(salt) * 3)
        }
        if agent.archetype == .visitor {
            return (.idle, nil, 1.1 + unit(salt) * 1.4)
        }
        return (.idle, nil, 2.2 + unit(salt) * 3.2)
    }

    private func holdIdle(_ agent: inout Agent) {
        agent.modeTrip = false
        agent.baseState = .idle
        agent.emote = nil
        agent.partnerID = nil
        agent.dwell = 2
        agent.homeState = .idle
        agent.homeEmote = nil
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
        let sorted = agents.values.sorted { $0.id < $1.id }
        var slot = 0
        var next: [CityAgentFrame] = []
        next.reserveCapacity(sorted.count)
        for agent in sorted {
            let hue: Double
            if agent.archetype == .own {
                hue = 0.11
            } else {
                hue = spacedHue(slot)
                slot += 1
            }
            let presented = presentation(agent, at: date)
            next.append(CityAgentFrame(
                id: agent.id,
                archetype: agent.archetype,
                state: presented.state,
                heading: agent.heading,
                x: agent.x,
                y: agent.y,
                z: agent.z,
                accentHue: hue,
                emote: presented.emote,
                plotID: agent.plotID,
                animationPhase: agent.animationPhase,
                speed: agent.reportedSpeed,
                partnerID: presented.partnerID
            ))
        }
        frames = next
    }

    private func presentation(_ agent: Agent, at date: Date) -> (state: AgentState, emote: String?, partnerID: String?) {
        if agent.archetype == .corgi, let until = agent.leapUntil, date <= until {
            return (.cheer, "emote.heart", nil)
        }
        if let until = agent.cheerUntil, date <= until {
            return (.cheer, "emote.heart", nil)
        }
        if celebrating(agent, at: date) {
            let emote = (cityStableByteHash(agent.id) & 1) == 0 ? "emote.heart" : "emote.spark"
            return (.cheer, emote, nil)
        }
        var state = agent.baseState
        if drivers.reduceMotion {
            if state == .walk || state == .umbrellaWalk || state == .hurry {
                state = .idle
            }
        } else if agent.modeTrip, drivers.isStorm {
            switch agent.archetype {
            case .courier, .worker:
                state = .hurry
            case .corgi:
                state = .walk
            case .own, .researcher, .scholar, .visitor:
                state = .umbrellaWalk
            }
        } else if agent.modeTrip, agent.archetype == .courier, pendingHurry {
            state = .hurry
        }
        var emote = agent.emote
        var partner = state == .chat ? agent.partnerID : nil
        if state == .chat {
            emote = agent.archetype == .scholar ? "emote.heart" : "emote.coffee"
            partner = agent.partnerID
        }
        if state == .wait, let index = queueIndex(agent.id) {
            emote = index % 2 == 0 ? "emote.clock" : "emote.coffee"
        }
        return (state, emote, partner)
    }

    private func queueIndex(_ id: String) -> Int? {
        guard id.hasPrefix("pend-") else { return nil }
        return Int(id.dropFirst(5))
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
        return Waypoint(x: node.x, y: node.y, z: node.z)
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

    private func dwellSeconds(salt: String, short: Bool) -> TimeInterval {
        let span = unit(salt)
        return short ? 0.8 + span * 1.2 : 2.4 + span * 3
    }

    private func hubPoint() -> (point: Waypoint, node: Int)? {
        guard let hub = graph.transitHub, graph.nodes.indices.contains(hub) else { return nil }
        return (nodeWaypoint(hub), hub)
    }

    private func linePoint(distance: CGFloat) -> (point: Waypoint, node: Int)? {
        guard let hub = graph.transitHub else { return nil }
        var points = [nodeWaypoint(hub)]
        var current = hub
        var previous = -1
        var travelled: CGFloat = 0
        var guardCount = 0
        while travelled < max(distance, 0) + 1.2, guardCount < 28 {
            guardCount += 1
            let options = graph.neighbors[current].filter { $0 != previous }
            guard let next = options.max(by: { lhs, rhs in
                let left = hypot(graph.nodes[lhs].x - bridgeAim.x, graph.nodes[lhs].y - bridgeAim.y)
                let right = hypot(graph.nodes[rhs].x - bridgeAim.x, graph.nodes[rhs].y - bridgeAim.y)
                if left != right { return left < right }
                return lhs > rhs
            }) else { break }
            let step = hypot(graph.nodes[next].x - graph.nodes[current].x, graph.nodes[next].y - graph.nodes[current].y)
            if step < 0.02 { break }
            points.append(nodeWaypoint(next))
            travelled += step
            previous = current
            current = next
        }
        guard let point = point(along: points, distance: distance) else { return nil }
        let node = graph.nearestNode(to: CGPoint(x: point.x, y: point.y)) ?? hub
        if graph.isClear(point: CGPoint(x: point.x, y: point.y)) {
            return (point, node)
        }
        return (nodeWaypoint(hub), hub)
    }

    private func point(along points: [Waypoint], distance: CGFloat) -> Waypoint? {
        guard let first = points.first else { return nil }
        var remaining = max(0, distance)
        for (start, end) in zip(points, points.dropFirst()) {
            let dx = end.x - start.x
            let dy = end.y - start.y
            let len = hypot(dx, dy)
            if remaining <= len {
                let t = len > 0 ? remaining / len : 0
                return Waypoint(x: start.x + dx * t, y: start.y + dy * t, z: start.z + (end.z - start.z) * t)
            }
            remaining -= len
        }
        return points.last ?? first
    }

    private func facingBridge(from point: Waypoint) -> AgentHeading {
        AgentHeading.from(dx: bridgeAim.x - point.x, dy: bridgeAim.y - point.y)
    }

    private static func chatAnchors(graph: CityNavGraph, candidates: [Int]) -> (Int, Int) {
        for id in candidates {
            guard graph.nodes.indices.contains(id) else { continue }
            for other in graph.neighbors[id] where other > id {
                let dx = graph.nodes[id].x - graph.nodes[other].x
                let dy = graph.nodes[id].y - graph.nodes[other].y
                let distance = hypot(dx, dy)
                if distance >= 0.35, distance <= 1.8 { return (id, other) }
            }
        }
        if let first = candidates.first, graph.nodes.indices.contains(first) {
            return (first, graph.neighbors[first].first ?? first)
        }
        if let hub = graph.transitHub { return (hub, hub) }
        return (0, 0)
    }
}
