import CoreGraphics
import XCTest
@testable import ColbyGPUCluster

final class CityDepthSceneTests: XCTestCase {
    private func order(_ scene: CityDepthScene<String>) -> [String] {
        scene.paintOrder().map { scene.items[$0].payload }
    }

    func testWideBuildingPaintsOverActorBehindItsFarEnd() {
        // A long building along x: the actor stands just north of its far
        // (east) end. Its centroid key (19 + 9) exceeds the building's
        // (15 + 11), so a centroid sort would paint the actor over the wall.
        var scene = CityDepthScene<String>()
        scene.add(box: CityWorldBox(x: 10, y: 10, w: 10, d: 2, z0: 0.7, z1: 8), payload: "building")
        scene.add(box: .around(x: 19, y: 9.4, radius: 0.2, z0: 0, z1: 1.3), payload: "actor")
        XCTAssertEqual(order(scene), ["actor", "building"])
    }

    func testActorInFrontOfWideBuildingPaintsAfterIt() {
        var scene = CityDepthScene<String>()
        scene.add(box: .around(x: 11, y: 12.6, radius: 0.2, z0: 0.7, z1: 2.0), payload: "actor")
        scene.add(box: CityWorldBox(x: 10, y: 10, w: 10, d: 2, z0: 0.7, z1: 8), payload: "building")
        XCTAssertEqual(order(scene), ["building", "actor"])
    }

    func testActorOnPodiumApronPaintsAfterTheSlab() {
        var scene = CityDepthScene<String>()
        scene.add(box: .around(x: 15, y: 15, radius: 0.2, z0: 0.7, z1: 2.0), payload: "actor")
        scene.add(box: CityWorldBox(x: 10, y: 10, w: 12, d: 12, z0: 0, z1: 0.7), payload: "slab")
        XCTAssertEqual(order(scene), ["slab", "actor"])
    }

    func testTreeBehindSlabAndTreeInFrontInterleave() {
        var scene = CityDepthScene<String>()
        scene.add(box: .around(x: 25, y: 25, radius: 0.3, z1: 4), payload: "front-tree")
        scene.add(box: CityWorldBox(x: 10, y: 10, w: 12, d: 12, z0: 0, z1: 0.7), payload: "slab")
        scene.add(box: .around(x: 9, y: 9, radius: 0.3, z1: 4), payload: "back-tree")
        XCTAssertEqual(order(scene), ["back-tree", "slab", "front-tree"])
    }

    func testTransitiveChainHoldsAcrossNonOverlappingEnds() {
        // a < b < c along x; a and c are far apart on screen, so only the
        // b-relations exist, but the result must still be a < b < c.
        var scene = CityDepthScene<String>()
        scene.add(box: CityWorldBox(x: 20, y: 0, w: 1, d: 1, z1: 1), payload: "c")
        scene.add(box: CityWorldBox(x: 0, y: 0, w: 1, d: 1, z1: 1), payload: "a")
        scene.add(box: CityWorldBox(x: 1, y: -10, w: 19, d: 11, z1: 30), payload: "b")
        XCTAssertEqual(order(scene), ["a", "b", "c"])
    }

    func testInterpenetratingItemsFallBackToPriorityAndNeverDropItems() {
        var scene = CityDepthScene<String>()
        for index in 0..<40 {
            let offset = CGFloat(index % 7) * 0.1
            scene.add(box: CityWorldBox(x: offset, y: offset, w: 3, d: 3, z1: 2), priority: CGFloat(40 - index), payload: "\(index)")
        }
        let painted = scene.paintOrder()
        XCTAssertEqual(painted.count, 40)
        XCTAssertEqual(Set(painted).count, 40)
        XCTAssertEqual(scene.items[painted[0]].payload, "39", "Lowest priority first when nothing separates the boxes.")
    }

    @MainActor
    func testTowerInFrontOfRearPlotWinsAboveItsFootprint() {
        let camera = CityCamera(scale: 2, translation: CGSize(width: -350, height: 34))
        let tower = CityWorldBox(x: 12, y: 12, w: 2, d: 2, z1: 12)
        let rearSlab = CityWorldBox(x: 7.5, y: 7.5, w: 2, d: 2, z1: 0.7)
        var scene = CityDepthScene<Void>()
        // Enqueue the near object first to check paint order, not insertion.
        scene.add(CitySceneEntity(sortKey: 26, box: tower, hitTarget: .plot("tower"), hitsProjectedBox: true), payload: ())
        scene.add(CitySceneEntity(sortKey: 17, box: rearSlab, hitTarget: .plot("rear"), hitsProjectedBox: true), payload: ())
        let sink = record(scene, camera: camera)
        let overlap = camera.apply(IsoProjection.project(13, 13, 6))
        XCTAssertEqual(sink.target(at: overlap), .plot("tower"))
        // With no tower in the next frame, the exact same point selects the rear slab.
        sink.beginFrame(camera: camera)
        sink.record(scene.items[1].entity)
        XCTAssertEqual(sink.target(at: overlap), .plot("rear"))
    }

    @MainActor
    func testFloatingIslandUsesItsLiftedVisualBounds() {
        let camera = CityCamera(scale: 1.6, translation: CGSize(width: 28, height: -40))
        let lift: CGFloat = 7
        let box = CityWorldBox(x: 7, y: 10, w: 6, d: 6, z0: lift - 1, z1: lift + 1)
        let island = IsoProjection.project(10, 13, lift)
        let bounds = CGRect(x: island.x - 17, y: island.y - 11, width: 34, height: 22)
        var scene = CityDepthScene<Void>()
        scene.add(CitySceneEntity(sortKey: 23, box: box, projectedVisualBounds: bounds, hitTarget: .civicIsland("cpu")), payload: ())
        let sink = record(scene, camera: camera)
        XCTAssertEqual(sink.target(at: camera.apply(island)), .civicIsland("cpu"))
        XCTAssertNil(sink.target(at: camera.apply(IsoProjection.project(10, 13))))
    }

    @MainActor
    func testCanyonRimBlocksOnlyTheHiddenPartOfAnIsland() {
        let camera = CityCamera(scale: 2, translation: CGSize(width: 12, height: -30))
        let sink = CitySceneHitSink()
        sink.beginFrame(camera: camera, canyonRim: CGRect(x: 0, y: 0, width: 20, height: 20))
        let box = CityWorldBox(x: 10, y: 10, w: 8, d: 8, z0: -16, z1: -2)
        sink.record(CitySceneEntity(sortKey: 20, box: box, hitTarget: .civicIsland("cpu"), hitsProjectedBox: true))
        XCTAssertEqual(sink.target(at: camera.apply(IsoProjection.project(14, 14, -2))), .civicIsland("cpu"))
        XCTAssertNil(sink.target(at: camera.apply(IsoProjection.project(17, 17, -14))))
    }

    @MainActor
    func testCommuteCarHitsUntilPaintedOverByBuilding() {
        let camera = CityCamera(scale: 3, translation: CGSize(width: -520, height: -115))
        let vehicle = CityVehicle(id: "node", x: 19, y: 9.5, kind: .commute(carColorRGB(for: "node")), parked: true)
        let car = CityVoxelVehicles.depthBox(for: vehicle)
        let wall = CityWorldBox(x: 10, y: 10, w: 10, d: 4, z1: 8)
        let illuminatedCar = CitySceneEntity(sortKey: 28.5, box: car, hitTarget: .commuteCar("node|job"))
        let point = camera.apply(IsoProjection.project(19, 9.5, 0.3))
        var scene = CityDepthScene<Void>()
        scene.add(illuminatedCar, payload: ())
        XCTAssertEqual(record(scene, camera: camera).target(at: point), .commuteCar("node|job"))
        scene.add(CitySceneEntity(sortKey: 27, box: wall, hitTarget: .plot("wall"), hitsProjectedBox: true), payload: ())
        let sink = record(scene, camera: camera)
        XCTAssertEqual(sink.target(at: point), .plot("wall"))
        let exposedNose = camera.apply(IsoProjection.project(car.maxX - 0.05, car.minY + 0.06, 0.3))
        XCTAssertEqual(sink.target(at: exposedNose), .commuteCar("node|job"))
    }

    @MainActor
    func testReverseOrderFindsForegroundTreeInsteadOfBuilding() {
        let camera = CityCamera(scale: 1, translation: .zero)
        let point = IsoProjection.project(12, 12.7, 2)
        let tree = CityRenderer.treeDepthBox(Tree(x: 12, y: 12.7, size: 1.3), baseZ: 0)
        let wall = CityWorldBox(x: 10, y: 10, w: 4, d: 2, z1: 7)
        let treeTarget = CityHitTarget.tree(x: 12, y: 12.7, z: 2)
        var scene = CityDepthScene<Void>()
        scene.add(CitySceneEntity(sortKey: 10, box: tree.box, screenBounds: tree.screen, hitTarget: treeTarget), payload: ())
        scene.add(CitySceneEntity(sortKey: 100, box: wall, hitTarget: .plot("wall")), payload: ())
        XCTAssertEqual(record(scene, camera: camera).target(at: point), treeTarget)
    }

    @MainActor
    func testAgentGetsSmallScreenSpacePickAreaAndFrameResetClearsIt() {
        let camera = CityCamera(scale: 0.2, translation: CGSize(width: -50, height: 12))
        let projectedBody = CGRect(x: 250, y: 30, width: 2, height: 4)
        let center = camera.apply(CGPoint(x: projectedBody.midX, y: projectedBody.midY))
        var scene = CityDepthScene<Void>()
        scene.add(CitySceneEntity(
            sortKey: 0, projectedVisualBounds: projectedBody, hitTarget: .agent("walker"), minimumHitRadius: 8
        ), payload: ())
        let sink = record(scene, camera: camera)
        XCTAssertEqual(sink.target(at: CGPoint(x: center.x + 7, y: center.y)), .agent("walker"))
        XCTAssertNil(sink.target(at: CGPoint(x: center.x + 9, y: center.y)))
        sink.beginFrame(camera: camera)
        XCTAssertNil(sink.target(at: center))
    }

    @MainActor
    private func record(_ scene: CityDepthScene<Void>, camera: CityCamera) -> CitySceneHitSink {
        let sink = CitySceneHitSink()
        sink.beginFrame(camera: camera)
        for index in scene.paintOrder() {
            sink.record(scene.items[index].entity)
        }
        return sink
    }

    func testAerialLayerPaintsAfterEveryWorldItem() {
        var scene = CityDepthScene<String>()
        scene.add(box: .around(x: 0, y: 0, radius: 1, z0: 30, z1: 32), layer: .aerial, payload: "balloon")
        scene.add(box: .around(x: 50, y: 50, radius: 1, z1: 2), payload: "near-tree")
        scene.add(box: .around(x: 0, y: 0, radius: 1, z1: 2), payload: "far-tree")
        XCTAssertEqual(order(scene).last, "balloon")
    }

    func testOrderIsDeterministicForLargeScenes() {
        var scene = CityDepthScene<String>()
        for index in 0..<600 {
            let hash = cityStableByteHash("depth-\(index)") & Int.max
            let x = CGFloat(hash % 997) / 10
            let y = CGFloat((hash >> 10) % 991) / 10
            scene.add(box: .around(x: x, y: y, radius: 0.3, z1: 3), payload: "\(index)")
        }
        let first = scene.paintOrder()
        XCTAssertEqual(first, scene.paintOrder())
        // Every overlapping, separated pair keeps its painter relation.
        var position = [Int](repeating: 0, count: first.count)
        for (rank, index) in first.enumerated() { position[index] = rank }
        for i in 0..<scene.items.count {
            for j in (i + 1)..<scene.items.count {
                let a = scene.items[i], b = scene.items[j]
                guard a.screenBounds.intersects(b.screenBounds),
                      let behind = CityWorldBox.isBehind(a.box, b.box) else { continue }
                XCTAssertEqual(position[i] < position[j], behind, "pair \(i),\(j)")
            }
        }
    }
}
