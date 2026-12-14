import CoreGraphics
import Foundation
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityAgentSystemTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private var gpuPlots: [CityPlot] {
        CityDioramaFixture.scape.plots.filter { !$0.isCivic }.sorted { $0.id < $1.id }
    }

    private func makeSystem() -> CityAgentSystem {
        CityAgentSystem(
            scape: CityDioramaFixture.scape,
            graph: CityDioramaFixture.graph,
            placement: CityDioramaFixture.paths.placement
        )
    }

    func testWalkerFollowsTheContinuousBridgeGradeBetweenNavigationNodes() throws {
        let system = makeSystem()
        let graph = system.navGraph
        let grade = CityBridge.gradeBounds, deck = CityBridge.deck
        let north = CGPoint(x: deck.maxX + 0.4, y: grade.minY - 0.25)
        let curb = try XCTUnwrap(graph.nearestNode(to: north, kinds: [.sidewalk, .apron, .crosswalk]))
        let plot = try XCTUnwrap(gpuPlots.filter { $0.y > grade.maxY }.min { $0.y < $1.y })
        let door = try XCTUnwrap(graph.doorway(forPlot: plot.id))
        let route = try XCTUnwrap(graph.path(from: curb, to: door))
        let width = grade.minX...grade.maxX
        XCTAssertTrue(zip(route, route.dropFirst()).contains { start, end in
            let a = graph.nodes[start], b = graph.nodes[end]
            return width.contains(a.x) && width.contains(b.x) && a.y <= CityBridge.crownY && b.y >= CityBridge.crownY
        }, "walker must take the crossing, not a waterfront shortcut")

        let drivers = CityAgentDrivers()
        system.advance(to: start, drivers: drivers)
        let id = "bridge-test-walker"
        let access = CGPoint(x: graph.nodes[curb].x, y: graph.nodes[curb].y)
        guard case .walking = system.guideParty(id: id, job: "bridge-job", plot: plot.id, own: false, from: access, since: start) else {
            return XCTFail("the party was not dispatched onto the bridge")
        }
        system.retainParties([id])

        var usedNorthRamp = false, crested = false, usedSouthRamp = false
        var betweenNodes = false
        for step in 1...160 {
            system.advance(to: start + Double(step) * 0.10, drivers: drivers)
            let walker = try XCTUnwrap(system.frames.first { $0.id == id })
            let point = CGPoint(x: walker.x, y: walker.y)
            let surface = CityBridge.shared.surfaceZ(at: point)
            guard surface > 0 else { continue }
            XCTAssertEqual(walker.z, surface, accuracy: 0.000_01)
            usedNorthRamp = usedNorthRamp || point.y < deck.minY
            usedSouthRamp = usedSouthRamp || point.y > deck.maxY
            crested = crested || walker.z > 0.85
            if !betweenNodes, let node = graph.nearestNode(to: point, kinds: [.bridge]) {
                betweenNodes = hypot(graph.nodes[node].x - point.x, graph.nodes[node].y - point.y) > 0.2
            }
            if usedNorthRamp && crested && usedSouthRamp && betweenNodes { break }
        }
        XCTAssertTrue(usedNorthRamp && crested && usedSouthRamp && betweenNodes)
    }

    func testHeadingAndSprites() {
        XCTAssertEqual(AgentHeading.from(dx: 2, dy: 0.4), .se)
        XCTAssertEqual(AgentHeading.from(dx: 0.2, dy: 3), .sw)
        XCTAssertEqual(AgentHeading.from(dx: -2, dy: 0.1), .nw)
        XCTAssertEqual(AgentHeading.from(dx: -0.2, dy: -4), .ne)
        XCTAssertEqual(AgentHeading.from(dx: 1, dy: 1), .se)
        XCTAssertEqual(AgentHeading.from(dx: -1, dy: 1), .nw)
        XCTAssertEqual(AgentHeading.from(dx: 1, dy: -1), .se)
        XCTAssertEqual(AgentHeading.from(dx: -1, dy: -1), .nw)
        XCTAssertFalse(AgentHeading.se.isBack)
        XCTAssertFalse(AgentHeading.sw.isBack)
        XCTAssertTrue(AgentHeading.ne.isBack)
        XCTAssertTrue(AgentHeading.nw.isBack)
        XCTAssertFalse(AgentHeading.se.flipX)
        XCTAssertTrue(AgentHeading.sw.flipX)
        XCTAssertFalse(AgentHeading.ne.flipX)
        XCTAssertTrue(AgentHeading.nw.flipX)

        let keys = spriteManifestKeys()
        XCTAssertFalse(keys.isEmpty)
        for archetype in AgentArchetype.allCases {
            for state in AgentState.allCases {
                for heading in AgentHeading.allCases {
                    let sprite = CityAgentSystem.spriteCandidates(archetype: archetype, state: state, heading: heading)
                    XCTAssertFalse(sprite.candidates.isEmpty, "\(archetype) \(state) \(heading)")
                    XCTAssertEqual(sprite.flipX, heading.flipX)
                    XCTAssertEqual(sprite.wantsUmbrellaOverlay, state == .umbrellaWalk)
                    guard let last = sprite.candidates.last else { continue }
                    XCTAssertTrue(keys.contains(last), "\(archetype) \(state) \(heading) ends at missing \(last)")
                }
            }
        }
        let back = CityAgentSystem.spriteCandidates(archetype: .courier, state: .hurry, heading: .nw)
        XCTAssertEqual(back.candidates.first, "actor.courier.walkBack")
        let front = CityAgentSystem.spriteCandidates(archetype: .visitor, state: .walk, heading: .sw)
        XCTAssertEqual(front.candidates.first, "actor.shopper.walk")
        let repair = CityAgentSystem.spriteCandidates(archetype: .worker, state: .repair, heading: .se)
        XCTAssertEqual(repair.candidates.first, "actor.worker.work")
        let umbrella = CityAgentSystem.spriteCandidates(archetype: .researcher, state: .umbrellaWalk, heading: .ne)
        XCTAssertEqual(umbrella.candidates.first, "actor.researcher.umbrella")
        XCTAssertTrue(umbrella.wantsUmbrellaOverlay)
    }

    func testRosterCoversEveryArchetypeAndOwnAgentWorks() {
        let plot = gpuPlots[0]
        var drivers = CityAgentDrivers()
        drivers.ownJobPlotIDs = [plot.id]
        let system = makeSystem()
        system.advance(to: start, drivers: drivers)
        let frames = system.frames
        XCTAssertLessThanOrEqual(frames.count, 60)
        XCTAssertGreaterThan(frames.count, 10)
        XCTAssertEqual(frames.map(\.id), frames.map(\.id).sorted())
        XCTAssertEqual(Set(frames.map(\.archetype)), Set(AgentArchetype.allCases))
        let own = frames.filter { $0.archetype == .own }
        XCTAssertEqual(own.count, 1)
        XCTAssertEqual(own[0].state, .work)
        XCTAssertEqual(own[0].emote, "emote.spark")
        XCTAssertEqual(own[0].plotID, plot.id)
        XCTAssertEqual(own[0].accentHue, 0.11, accuracy: 0.000_1)
        XCTAssertEqual(own[0].speed, 0)
        guard let door = CityDioramaFixture.graph.doorway(forPlot: plot.id) else {
            XCTFail("door")
            return
        }
        let node = CityDioramaFixture.graph.nodes[door]
        XCTAssertLessThan(hypot(own[0].x - node.x, own[0].y - node.y), 0.6)
        let hues = frames.filter { $0.archetype != .own }.map(\.accentHue)
        XCTAssertEqual(Set(hues.map { ($0 * 10_000).rounded() / 10_000 }).count, hues.count)
        for hue in hues {
            XCTAssertGreaterThanOrEqual(hue, 0)
            XCTAssertLessThan(hue, 1)
            XCTAssertGreaterThan(abs(hue - 0.11), 0.01)
        }
        let repeatSystem = makeSystem()
        repeatSystem.advance(to: start, drivers: drivers)
        repeatSystem.advance(to: start.addingTimeInterval(0.4), drivers: drivers)
        system.advance(to: start.addingTimeInterval(0.4), drivers: drivers)
        XCTAssertEqual(system.frames, repeatSystem.frames)
    }

    func testCelebrationPulseStartsARealCafeTripAndRetriggersOnlyAfterFading() throws {
        let system = makeSystem()
        var drivers = CityAgentDrivers()
        system.advance(to: start, drivers: drivers)
        drivers.celebrationPulse = 0.9
        system.advance(to: start, drivers: drivers)
        let dog = try XCTUnwrap(system.frames.first { $0.archetype == .corgi && $0.state == .cheer })
        let worker = try XCTUnwrap(system.frames.first { $0.archetype == .worker && $0.reasonText.contains("celebrat") })
        system.advance(to: start.addingTimeInterval(0.5), drivers: drivers)
        let outbound = try XCTUnwrap(system.frames.first { $0.id == worker.id })
        XCTAssertTrue(system.navGraph.isClear(point: CGPoint(x: outbound.x, y: outbound.y)))
        XCTAssertNotEqual(CGPoint(x: outbound.x, y: outbound.y), CGPoint(x: worker.x, y: worker.y))

        drivers.celebrationPulse = 0.6
        system.advance(to: start.addingTimeInterval(3), drivers: drivers)
        XCTAssertNotEqual(system.frames.first { $0.id == dog.id }?.state, .cheer)
        drivers.celebrationPulse = 0
        system.advance(to: start.addingTimeInterval(3.1), drivers: drivers)
        drivers.celebrationPulse = 1
        system.advance(to: start.addingTimeInterval(3.2), drivers: drivers)
        XCTAssertTrue(system.frames.contains { $0.archetype == .corgi && $0.state == .cheer })
    }

    func testDrainedPlotDrawsARepairWorker() {
        let plot = gpuPlots[min(1, gpuPlots.count - 1)]
        var drivers = CityAgentDrivers()
        drivers.drainedPlotIDs = [plot.id]
        let system = makeSystem()
        system.advance(to: start, drivers: drivers)
        guard let door = CityDioramaFixture.graph.doorway(forPlot: plot.id) else {
            XCTFail("missing doorway")
            return
        }
        let node = CityDioramaFixture.graph.nodes[door]
        let worker = system.frames.first { $0.archetype == .worker && $0.state == .repair }
        XCTAssertNotNil(worker)
        XCTAssertEqual(worker?.emote, "emote.spark")
        XCTAssertEqual(worker?.plotID, plot.id)
        XCTAssertEqual(worker?.speed, 0)
        if let worker {
            XCTAssertLessThan(hypot(worker.x - node.x, worker.y - node.y), 0.6)
            XCTAssertTrue(CityDioramaFixture.graph.isClear(point: CGPoint(x: worker.x, y: worker.y)))
        }
    }

    func testStormChangesWalkersAndPendingWaitsWithoutACampground() {
        var storm = CityAgentDrivers()
        storm.pedestrianUmbrellas = true
        storm.pedestrianHurryFactor = 1.6
        let stormSystem = makeSystem()
        stormSystem.advance(to: start, drivers: storm)
        var umbrellas = 0
        var hurries = 0
        for frame in stormSystem.frames {
            switch frame.state {
            case .umbrellaWalk:
                umbrellas += 1
                XCTAssertTrue([AgentArchetype.researcher, .scholar, .visitor, .own].contains(frame.archetype))
                XCTAssertGreaterThan(frame.speed, 3)
            case .hurry:
                hurries += 1
                XCTAssertTrue(frame.archetype == .courier || frame.archetype == .worker)
                XCTAssertGreaterThan(frame.speed, 2.2)
            case .walk:
                XCTAssertEqual(frame.archetype, .corgi)
                XCTAssertEqual(frame.speed, 2.15, accuracy: 0.02)
            default:
                break
            }
        }
        XCTAssertGreaterThan(umbrellas, 0)
        XCTAssertGreaterThan(hurries, 0)
        let calmCorgi = stormSystem.frames.first { $0.archetype == .corgi && $0.state == .walk }
        XCTAssertNotNil(calmCorgi)

        var queued = CityAgentDrivers()
        queued.pendingGPU = 3
        let queueSystem = makeSystem()
        queueSystem.advance(to: start, drivers: queued)
        let waiting = queueSystem.frames.filter { $0.state == .wait }.sorted { $0.id < $1.id }
        XCTAssertEqual(waiting.map(\.id), ["pend-0", "pend-1", "pend-2"])
        guard let hub = CityDioramaFixture.graph.transitHub else {
            XCTFail("hub")
            return
        }
        let hubNode = CityDioramaFixture.graph.nodes[hub]
        for (index, agent) in waiting.enumerated() {
            XCTAssertEqual(agent.emote, index % 2 == 0 ? "emote.clock" : "emote.coffee")
            XCTAssertLessThan(hypot(agent.x - hubNode.x, agent.y - hubNode.y), 8)
            XCTAssertEqual(agent.speed, 0)
        }
        XCTAssertTrue(queueSystem.frames.contains { $0.archetype == .courier && $0.state == .hurry })
    }

    func testCelebrationCheerAndClickReactions() {
        let plot = gpuPlots[0]
        var drivers = CityAgentDrivers()
        drivers.ownJobPlotIDs = [plot.id]
        drivers.celebrations = [plot.id: start]
        let system = makeSystem()
        system.advance(to: start, drivers: drivers)
        let own = system.frames.first { $0.id == "own-0" }
        XCTAssertEqual(own?.state, .cheer)
        XCTAssertTrue(own?.emote == "emote.heart" || own?.emote == "emote.spark")
        XCTAssertFalse(system.frames.filter { $0.state == .cheer }.isEmpty)
        let cheeredAt = own.map { CGPoint(x: $0.x, y: $0.y) }
        system.advance(to: start.addingTimeInterval(4), drivers: drivers)
        let after = system.frames.first { $0.id == "own-0" }
        XCTAssertEqual(after?.state, .work)
        XCTAssertEqual(after?.emote, "emote.spark")
        if let cheeredAt, let after {
            XCTAssertLessThan(hypot(after.x - cheeredAt.x, after.y - cheeredAt.y), 0.05)
        }

        let calm = makeSystem()
        calm.advance(to: start, drivers: CityAgentDrivers())
        guard let corgi = calm.frames.first(where: { $0.archetype == .corgi }) else {
            XCTFail("corgi")
            return
        }
        calm.react(near: CGPoint(x: corgi.x, y: corgi.y), radius: 0.4, kind: .corgiLeap, at: start)
        let leaping = calm.frames.first { $0.id == corgi.id }
        XCTAssertEqual(leaping?.state, .cheer)
        XCTAssertEqual(leaping?.emote, "emote.heart")
        XCTAssertEqual(leaping?.x ?? -1, corgi.x)
        XCTAssertEqual(calm.agentID(near: CGPoint(x: corgi.x, y: corgi.y), radius: 0.5), corgi.id)
        XCTAssertNil(calm.agentID(near: CGPoint(x: corgi.x + 30, y: corgi.y + 30), radius: 1))
        calm.advance(to: start.addingTimeInterval(0.1), drivers: CityAgentDrivers())
        let still = calm.frames.first { $0.id == corgi.id }
        XCTAssertEqual(still?.state, .cheer)
        XCTAssertEqual(still?.x ?? -1, corgi.x)
        XCTAssertEqual(still?.speed, 0)

        guard let bystander = calm.frames.first(where: { $0.archetype == .visitor }) else {
            XCTFail("visitor")
            return
        }
        calm.react(near: CGPoint(x: bystander.x, y: bystander.y), radius: 0.3, kind: .cheer, at: start.addingTimeInterval(0.1))
        XCTAssertEqual(calm.frames.first { $0.id == bystander.id }?.state, .cheer)
        XCTAssertEqual(calm.frames.first { $0.id == bystander.id }?.emote, "emote.heart")
    }

    func testReduceMotionHoldsPositions() {
        var drivers = CityAgentDrivers()
        let system = makeSystem()
        system.advance(to: start, drivers: drivers)
        let before = system.frames
        XCTAssertTrue(before.contains { $0.state == .walk || $0.state == .hurry })
        drivers.reduceMotion = true
        system.advance(to: start.addingTimeInterval(0.1), drivers: drivers)
        XCTAssertEqual(system.frames.map(\.id), before.map(\.id))
        for (earlier, later) in zip(before, system.frames) {
            XCTAssertEqual(later.x, earlier.x, accuracy: 0.000_1)
            XCTAssertEqual(later.y, earlier.y, accuracy: 0.000_1)
            XCTAssertEqual(later.speed, 0)
            XCTAssertFalse([AgentState.walk, .umbrellaWalk, .hurry].contains(later.state))
        }
    }

    func testMovementStaysContinuousAndClear() {
        var drivers = CityAgentDrivers()
        drivers.ownJobPlotIDs = [gpuPlots[0].id]
        if gpuPlots.count > 1 {
            drivers.drainedPlotIDs = [gpuPlots[1].id]
        }
        let system = makeSystem()
        let graph = CityDioramaFixture.graph
        system.advance(to: start, drivers: drivers)
        for frame in system.frames {
            XCTAssertTrue(graph.isClear(point: CGPoint(x: frame.x, y: frame.y)), frame.id)
            XCTAssertLessThanOrEqual(frame.speed, 4)
        }
        var previous = system.frames
        var date = start
        let step = 0.1
        for _ in 0..<1_200 {
            date = date.addingTimeInterval(step)
            system.advance(to: date, drivers: drivers)
            let next = system.frames
            XCTAssertEqual(next.map(\.id), previous.map(\.id))
            for (before, after) in zip(previous, next) {
                let jump = hypot(after.x - before.x, after.y - before.y)
                XCTAssertLessThanOrEqual(jump, after.speed * CGFloat(step) + 0.05, after.id)
                XCTAssertLessThanOrEqual(after.speed, 4, after.id)
                XCTAssertTrue(graph.isClear(point: CGPoint(x: after.x, y: after.y)), after.id)
            }
            previous = next
        }

        let forwarded = makeSystem()
        forwarded.advance(to: start, drivers: drivers)
        let posed = forwarded.frames
        forwarded.advance(to: start.addingTimeInterval(3), drivers: drivers)
        for (before, after) in zip(posed, forwarded.frames) {
            let jump = hypot(after.x - before.x, after.y - before.y)
            XCTAssertLessThanOrEqual(jump, after.speed * 3 + 0.05, after.id)
            XCTAssertLessThanOrEqual(after.speed, 4, after.id)
            XCTAssertTrue(graph.isClear(point: CGPoint(x: after.x, y: after.y)))
        }
    }

    private func spriteManifestKeys() -> Set<String> {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/ColbyGPUCluster/Resources/Sprites/manifest.json")
        guard let data = try? Data(contentsOf: url),
              let manifest = try? JSONDecoder().decode(SpriteManifest.self, from: data) else {
            XCTFail("manifest missing at \(url.path)")
            return []
        }
        return Set(manifest.sprites.keys)
    }
}

private struct SpriteManifest: Decodable {
    var sprites: [String: SpriteEntry]
    struct SpriteEntry: Decodable {}
}
