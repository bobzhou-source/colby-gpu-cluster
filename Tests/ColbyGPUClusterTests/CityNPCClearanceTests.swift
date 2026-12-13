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
}
