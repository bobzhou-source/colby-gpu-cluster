import CoreGraphics
import Foundation
import XCTest
@testable import ColbyGPUCluster

/// Walkers, loiterers and campers never stand inside the props the renderer
/// paints, and those props sort against actors with tight depth boxes.
@MainActor
final class CityNPCClearanceTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)
    private var scape: CityScape { CityDioramaFixture.scape }
    private var paths: CitySceneStaticPaths { CityDioramaFixture.paths }

    private func plazaFootprints() -> [CGRect] {
        scape.plazas.flatMap { plaza in
            [CGRect(x: plaza.x - CityPlaza.fountainRadius, y: plaza.y - CityPlaza.fountainRadius,
                    width: CityPlaza.fountainRadius * 2, height: CityPlaza.fountainRadius * 2),
             CGRect(x: plaza.cart.x - CityPlaza.cartRadius, y: plaza.cart.y - CityPlaza.cartRadius,
                    width: CityPlaza.cartRadius * 2, height: CityPlaza.cartRadius * 2)]
        }
    }

    func testNoNavNodeOrCampSeatStandsInFountainCartHearthTentOrBench() {
        XCTAssertFalse(scape.plazas.isEmpty)
        XCTAssertFalse(paths.campgrounds.isEmpty)
        let graph = CityNavGraph(scape: scape, occupancy: paths.occupancy, groundBounds: paths.groundWorldBounds,
                                 campgrounds: paths.campgrounds)
        XCTAssertFalse(graph.campSeats.isEmpty)
        let campRects = paths.campgrounds.flatMap(\.obstacles)
        XCTAssertEqual(campRects.count, paths.campgrounds.count * 11, "hearth, 3 tents + packs, 2 logs, thermos, bedroll")
        let blocked = plazaFootprints() + campRects
        for node in graph.nodes {
            let point = CGPoint(x: node.x, y: node.y)
            XCTAssertNil(blocked.first { $0.contains(point) }, "node \(node.id) \(node.kind) at \(point)")
        }
        for seat in graph.campSeats {
            let point = CGPoint(x: graph.nodes[seat].x, y: graph.nodes[seat].y)
            XCTAssertFalse(campRects.contains { $0.insetBy(dx: -0.1, dy: -0.1).contains(point) })
        }
        let parks = graph.nodes.filter { node in
            node.kind == .park && scape.plazas.contains { hypot(node.x - $0.x, node.y - $0.y) < 3 }
        }
        XCTAssertFalse(parks.isEmpty, "Plaza loiterers lost their ring")
    }

    func testCampgroundHeadingIsQuantizedToSixteenStampAngles() {
        for (heading, step) in [(0.0, 0), (0.2, 1), (CGFloat.pi, 8), (-0.2, 15), (2 * CGFloat.pi, 0)] as [(CGFloat, Int)] {
            let camp = CitySceneStaticPaths.Campground(center: .zero, heading: heading, seed: 0)
            XCTAssertEqual(camp.headingStep, step)
            XCTAssertEqual(camp.quantizedHeading, CGFloat(step) * .pi / 8, accuracy: 1e-9)
        }
    }

    func testPlazaPropsStandOnTheirPlotSlab() throws {
        let slabbed = scape.plazas.filter { scape.groundZ(x: $0.x, y: $0.y) == CityScale.plotSlabHeight }
        let plaza = try XCTUnwrap(slabbed.first, "Demo plazas sit on GPU plot slabs")
        let index = try XCTUnwrap(scape.plazas.firstIndex(of: plaza))
        let world = CityWorldSimulation()
        let frame = world.frame(scape: scape, staticPaths: paths, date: start, band: .street, reduceMotion: false)
        let at = IsoProjection.project(plaza.x, plaza.y)
        let camera = CityCamera(scale: 1, translation: CGSize(width: 100 - at.x, height: 100 - at.y))
        let plan = CityRenderPlan(scape: scape, staticPaths: paths, camera: camera,
                                  size: CGSize(width: 200, height: 200), band: .street)
        let renderer = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: false)
        var queue = CityLiveQueue()
        renderer.enqueuePlazas(queue: &queue, plan: plan, band: .street, vitals: frame.vitals,
                               sample: CityPalette.sample(t: 0.5), date: start, opacity: 1)
        let items = queue.sortedItems()
        let cart = try XCTUnwrap(items.first { $0.id == "plaza-cart-\(index)" })
        XCTAssertEqual(cart.anchor.z, CityScale.plotSlabHeight)
        XCTAssertEqual(cart.box.minZ, CityScale.plotSlabHeight)
        let fountain = try XCTUnwrap(items.first { $0.id == "plaza-fountain-\(index)" })
        XCTAssertEqual(fountain.anchor.z, CityScale.plotSlabHeight)
        XCTAssertEqual(fountain.box.minZ, CityScale.plotSlabHeight)
        for fixture in [cart, fountain] {
            let depth = fixture.depthBounds.insetBy(dx: -1e-9, dy: -1e-9)
            XCTAssertTrue(depth.contains(fixture.box.projectedBounds))
            XCTAssertTrue(depth.contains(fixture.projectedVisualBounds))
        }
    }

    func testCampPartsSortSeparatelyAndCamperBehindFrontTentPaintsFirst() throws {
        let world = CityWorldSimulation()
        let pending = (0..<6).map {
            PendingJob(id: "q\($0)", user: "alice", name: "train", reason: "Resources", limitSeconds: 3600,
                       partition: "gpu")
        }
        world.reconcile(scape: scape, date: start, reduceMotion: false, pending: pending)
        let frame = world.frame(scape: scape, staticPaths: paths, date: start, band: .street, reduceMotion: false)
        XCTAssertEqual(frame.campground.tentCount, 3)
        let camp = try XCTUnwrap(paths.campgrounds.first)
        let at = IsoProjection.project(camp.center.x, camp.center.y)
        let camera = CityCamera(scale: 1, translation: CGSize(width: 200 - at.x, height: 200 - at.y))
        let plan = CityRenderPlan(scape: scape, staticPaths: paths, camera: camera,
                                  size: CGSize(width: 400, height: 400), band: .street)
        var renderer = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: false, renderStyle: .voxel)
        renderer.voxelFrame = CityVoxelFrame(sample: CityPalette.sample(t: 0), frame: frame, time: 0, flash: 0,
                                             cameraScale: 1, interacting: false)
        var queue = CityLiveQueue()
        renderer.enqueueCampgrounds(queue: &queue, plan: plan, chasm: nil, frame: frame,
                                    sample: CityPalette.sample(t: 0), band: .street, date: start)
        let parts = queue.sortedItems().filter { $0.id.hasPrefix("campground-0-") }
        let fire = try XCTUnwrap(parts.first { $0.id == "campground-0-fire" })
        let fireExtent = CityScale.Prop.campfire
        XCTAssertLessThanOrEqual(fire.box.maxX - fire.box.minX, hypot(fireExtent.length, fireExtent.width) + 1e-9)
        let tents = parts.filter { $0.id.hasPrefix("campground-0-tent-") }
        XCTAssertEqual(tents.count, 3)
        XCTAssertEqual(parts.filter { $0.id.hasPrefix("campground-0-bench-") }.count, 2)
        XCTAssertTrue(parts.allSatisfy { $0.hitTarget == .campground(0) })

        let front = try XCTUnwrap(tents.max { $0.box.centroidKey < $1.box.centroidKey })
        let x = (front.box.minX + front.box.maxX) / 2, y = front.box.minY - 0.3
        let foot = IsoProjection.project(x, y)
        let camper = CitySceneEntity(
            id: "camper", anchor: CityWorldAnchor(x: x, y: y, z: 0), sortKey: IsoProjection.sortKey(x: x, y: y),
            box: .around(x: x, y: y, radius: 0.22, z0: 0, z1: 1.9),
            screenBounds: CGRect(x: foot.x - 4.5, y: foot.y - 10.5, width: 9, height: 12)
        )
        XCTAssertTrue(camper.depthBounds.intersects(front.depthBounds))
        queue.enqueue(camper) { _ in }
        let order = queue.sortedItems().map(\.id)
        let camperAt = try XCTUnwrap(order.firstIndex(of: "camper"))
        let tentAt = try XCTUnwrap(order.firstIndex(of: front.id))
        XCTAssertLessThan(camperAt, tentAt, "Camper behind the tent paints before it")
    }

    func testAgentDepthUsesVoxelActorBoundsAndHeight() throws {
        let graph = CityDioramaFixture.graph
        let system = CityAgentSystem(scape: scape, graph: graph, placement: paths.placement)
        system.advance(to: start, drivers: CityAgentDrivers())
        let agent = try XCTUnwrap(system.frames.first)
        let world = CityWorldSimulation()
        let sample = CityPalette.sample(t: 0.5)
        let frame = world.frame(scape: scape, staticPaths: paths, date: start, band: .street, reduceMotion: false, sample: sample)
        let foot = IsoProjection.project(agent.x, agent.y, agent.z)
        let camera = CityCamera(scale: 1, translation: CGSize(width: 100 - foot.x, height: 100 - foot.y))
        let plan = CityRenderPlan(scape: scape, staticPaths: paths, camera: camera,
                                  size: CGSize(width: 200, height: 200), band: .street)
        var renderer = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: false, renderStyle: .voxel)
        let field = CityVoxelFrame(sample: sample, frame: frame, time: 0, flash: 0,
                                   cameraScale: 1, interacting: false)
        renderer.voxelFrame = field
        var queue = CityLiveQueue()
        renderer.enqueueAgents(queue: &queue, frames: [agent], plan: plan, sample: sample, date: start, policy: frame.policy)
        let entity = try XCTUnwrap(queue.sortedItems().first { $0.id == "agent-\(agent.id)" })
        let actor = CityVoxelActors(agent: agent, field: field, reduceMotion: false)
        XCTAssertEqual(entity.depthBounds, actor.bounds(at: foot))
        XCTAssertEqual(entity.box.maxZ, agent.z + actor.height, accuracy: 1e-9)
    }

    func testLawnPropsSortSeparatelyFromTheirParticipants() throws {
        let sample = CityPalette.sample(t: 0.5)
        let frame = CityWorldSimulation().frame(scape: scape, staticPaths: paths, date: start,
                                                band: .street, reduceMotion: true, sample: sample)
        let field = CityVoxelFrame(sample: sample, frame: frame, time: 0, flash: 0,
                                   cameraScale: 2, interacting: false)
        var renderer = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: true, renderStyle: .voxel)
        renderer.voxelFrame = field
        let caster = renderer.shadowPainter(field.lighting)
        let plan = CityRenderPlan(scape: scape, staticPaths: paths,
                                  camera: CityCamera(scale: 2, translation: CGSize(width: -380, height: 0)),
                                  size: CGSize(width: 600, height: 600), band: .street)
        func actor(_ id: String, _ x: CGFloat, _ y: CGFloat, _ activity: CityAgentActivity) -> CityAgentFrame {
            CityAgentFrame(id: id, archetype: .visitor, state: .idle, heading: .se, x: x, y: y, z: 0,
                           accentHue: 0, appearanceSeed: 0, reasonText: id, carriesLantern: false, emote: nil,
                           plotID: nil, animationPhase: 0, speed: 0, partnerID: nil,
                           seatedCamper: false, pendingJobID: nil, activity: activity)
        }

        let players = [actor("west", 3 - CityRenderer.ballGameReach, 3, .ballGame),
                       actor("east", 3 + CityRenderer.ballGameReach, 3, .ballGame)]
        let flyer = actor("flyer", 8, 3, .kite)
        var queue = CityLiveQueue()
        renderer.enqueueAgents(queue: &queue, frames: players + [flyer], plan: plan,
                               sample: sample, date: start, policy: frame.policy)
        renderer.enqueueLeisureActivity(queue: &queue, plotID: "ball", scene: .init(kind: .ballGame, x: 3, y: 3),
                                        participants: players, time: 0, sample: sample, caster: caster,
                                        opacity: 1, windAllocation: 0.5)
        renderer.enqueueLeisureActivity(queue: &queue, plotID: "kite", scene: .init(kind: .kite, x: 8, y: 3),
                                        participants: [flyer], time: 0, sample: sample, caster: caster,
                                        opacity: 1, windAllocation: 0.5)
        renderer.enqueueLeisureActivity(queue: &queue, plotID: "picnic", scene: .init(kind: .picnic, x: 12, y: 3),
                                        participants: [], time: 0, sample: sample, caster: caster,
                                        opacity: 1, windAllocation: 0.5)
        let items = queue.sortedItems()
        let ball = try XCTUnwrap(items.first { $0.id == "activity-ball" })
        XCTAssertEqual(ball.layer, .world)
        let order = items.map(\.id)
        let westIndex = try XCTUnwrap(order.firstIndex(of: "agent-west"))
        let ballIndex = try XCTUnwrap(order.firstIndex(of: ball.id))
        let eastIndex = try XCTUnwrap(order.firstIndex(of: "agent-east"))
        XCTAssertLessThan(westIndex, ballIndex)
        XCTAssertLessThan(ballIndex, eastIndex)
        XCTAssertEqual(items[westIndex].box.minZ, 0, "Player soles meet the lawn")

        let kite = try XCTUnwrap(items.first { $0.id == "activity-kite" })
        XCTAssertEqual(kite.layer, .aerial)
        XCTAssertTrue((4.2...5.0).contains(kite.anchor.z))
        XCTAssertEqual(kite.box.maxZ - kite.box.minZ,
                       CityScale.world(CityVoxelProps.kiteTailTexels) + CityScale.Prop.kite.height, accuracy: 1e-9)

        // A stale participant list must not leave a cyan kite/string
        // hanging over the street when rain grounds the flyer.
        let rainy = CityWorldSimulation().frame(scape: scape, staticPaths: paths, date: start,
                                                band: .street, reduceMotion: true,
                                                moodOverride: frame.mood.withWeatherTier(.surge), sample: sample)
        renderer.voxelFrame = CityVoxelFrame(sample: sample, frame: rainy, time: 0, flash: 0,
                                             cameraScale: 2, interacting: false)
        var rainyQueue = CityLiveQueue()
        renderer.enqueueLeisureActivity(queue: &rainyQueue, plotID: "kite", scene: .init(kind: .kite, x: 8, y: 3),
                                        participants: [flyer], time: 0, sample: sample, caster: caster,
                                        opacity: 1, windAllocation: 0.5)
        XCTAssertTrue(rainyQueue.sortedItems().isEmpty)

        let blanket = try XCTUnwrap(items.first { $0.id == "activity-picnic" })
        let basket = try XCTUnwrap(items.first { $0.id == "activity-picnic-basket" })
        XCTAssertEqual(basket.box.minZ, blanket.box.maxZ, accuracy: 1e-9)
    }
}
