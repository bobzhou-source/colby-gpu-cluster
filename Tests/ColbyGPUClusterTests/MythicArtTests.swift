import XCTest
@testable import ColbyGPUCluster

@MainActor
final class MythicArtTests: XCTestCase {
    func testGiantStatureMatchesTheBuiltCityAndPhysicalHulls() {
        let storey = CityScale.world(CityScale.storeyTexels)
        let pose = KaijuPose(x: 0, y: 0, heading: 1, bob: 0, step: 0, stride: 0, liveliness: 0)
        let monster = CityVoxelKaiju.worldBox(pose, still: true)
        let resting = CityVoxelTitan.resting.worldBox(at: .zero)
        let awake = CityVoxelTitan(wake: 1, load: 1, winking: false, beat: 0, reduceMotion: true)
        let abyss = CityVoxelEldritch.cthulhuModel(0).worldBox(at: .zero)
        XCTAssertEqual(monster.maxZ / storey, 11, accuracy: 0.01)
        XCTAssertEqual(resting.maxZ / storey, 10, accuracy: 0.01)
        XCTAssertEqual(abyss.maxZ / storey, 12, accuracy: 0.01)
        XCTAssertEqual(Float(monster.maxZ), Locomotion.Kind.kaiju.trait.height, accuracy: 0.001)
        XCTAssertEqual(Float(awake.worldBox(at: .zero).maxZ), Locomotion.Kind.golem.trait.height, accuracy: 0.001)
        for variant in 0..<3 { for beat in 0..<4 {
            let limb = CityVoxelEldritch.rimTentacleModel(variant: variant, beat: beat)
            XCTAssertLessThanOrEqual(limb.worldBox(at: .zero).maxZ, 9 * storey + 0.01)
        } }
    }

    func testThermalChargeRunsFromTailToHeadAndTorrentLandsOnSelectedPlot() {
        var pose = KaijuPose(x: 12, y: 18, heading: 1, bob: 0)
        pose.target = CGPoint(x: 12, y: 78)
        pose.dorsalCharge = 0.41
        var rig = KaijuRig(pose, still: true)
        var charge: [Float] = []
        rig.forEachSpine { _, strength, _ in charge.append(strength) }
        XCTAssertGreaterThan(charge[0], 0.6)
        XCTAssertEqual(charge.last, 0)

        pose.dorsalCharge = 1
        pose.skyBeam = 0.85
        rig = KaijuRig(pose, still: true)
        XCTAssertGreaterThan(rig.spinePower(charge.count - 1), 0.15)
        XCTAssertGreaterThan(rig.mouth.y, Float(pose.y), "Muzzle must face the selected district")
        XCTAssertEqual(rig.beamTip.x, 12, accuracy: 0.001)
        XCTAssertEqual(rig.beamTip.y, 78, accuracy: 0.001)
        XCTAssertLessThan(rig.beamTip.z, rig.mouth.z, "Targeted plasma descends to the impact instead of firing into the sky")
    }

    func testKaijuContactHugsFeetAndTailInBothPatrolDirections() {
        for heading in [-1.0, 1.0] as [CGFloat] {
            var pose = KaijuPose(x: 12, y: 18, heading: heading, bob: 0)
            pose.stride = 1.4
            pose.step = 0.37
            let rig = KaijuRig(pose, still: true)
            let contact = rig.groundContact
            func covered(_ x: CGFloat, _ y: CGFloat) -> Bool { contact.contains(IsoProjection.project(rig.world(x, y, 0))) }
            for near in [false, true] {
                let (x, _, lane, _) = rig.step(near)
                let sole = rig.footContact(near: near)
                XCTAssertTrue(contact.contains(IsoProjection.project(sole.x, sole.y, 0)),
                              "The sim's footprint center must lie under the rendered sole")
                XCTAssertTrue(covered(x + 5, lane * 0.5), "The sole contact joins the body shadow")
            }
            XCTAssertTrue(covered(-67, 18))
            XCTAssertTrue(covered(-45, 10))
            XCTAssertTrue(covered(-20, 3))
            XCTAssertFalse(covered(35, 0), "No detached cast in front of the feet")
            XCTAssertFalse(covered(-25, -18), "No detached cast beside the tail")
        }
    }

    func testGolemStrideKeepsHandsRaisedAndAlternatesAtBothDetailLevels() throws {
        func titan(_ gait: CityVoxelTitan.Gait, _ step: Int = 0, braced: Bool = false) -> CityVoxelTitan {
            .init(wake: 1, load: 0, winking: false, beat: 0, reduceMotion: false, yaw: 0, gait: gait, step: step, braced: braced)
        }
        let rest = titan(.rest), stride = titan(.stride, braced: true), kneel = titan(.kneel)
        let reach = stride.worldBox(at: .zero).maxY
        XCTAssertLessThan(reach, rest.worldBox(at: .zero).maxY)
        XCTAssertLessThan(reach, kneel.worldBox(at: .zero).maxY)
        let left = titan(.stride, 1), right = titan(.stride, -1)
        let first = try XCTUnwrap(left.legs), second = try XCTUnwrap(right.legs)
        XCTAssertEqual(left.body.key, right.body.key)
        XCTAssertNotEqual(left.body.key, rest.body.key, "A whole stationary raster must not replace a walking torso")
        XCTAssertNotEqual(stride.body.key, kneel.body.key)
        for lod in [1, 4] {
            func silhouette(_ part: CityVoxelTitan.Part) -> [UInt8] {
                part.model.stack.rasterize(angle: part.model.angle, stride: lod).pixels.map(\.alpha)
            }
            XCTAssertNotEqual(silhouette(first.far), silhouette(second.far))
            XCTAssertNotEqual(silhouette(first.near), silhouette(second.near))
            XCTAssertEqual(silhouette(left.body), silhouette(right.body))
            XCTAssertNotEqual(silhouette(stride.body), silhouette(kneel.body))
        }
    }

    func testGolemNearLegFollowsHeadingAndReducedMotionPlantsBothFeet() throws {
        func pose(_ yaw: Int, step: Int, still: Bool = false) -> CityVoxelTitan {
            .init(wake: 1, load: 0, winking: false, beat: 0, reduceMotion: still, yaw: yaw, gait: .stride, step: step)
        }
        let forward = try XCTUnwrap(pose(0, step: 0).legs)
        let reverse = try XCTUnwrap(pose(8, step: 0).legs)
        XCTAssertEqual(forward.near.key, reverse.far.key)
        XCTAssertEqual(forward.far.key, reverse.near.key)
        for step in [-1, 1] {
            let planted = try XCTUnwrap(pose(0, step: step, still: true).legs)
            XCTAssertEqual(planted.near.key, forward.near.key)
            XCTAssertEqual(planted.far.key, forward.far.key)
        }
    }

    func testUFOOnlyDrawsTheGolemsGazeWhenItIsPresent() {
        let kaiju = KaijuPose(x: 5, y: 9, heading: 1, bob: 0)
        let saucer = CityWorldDirector.UFOEvent(x: 32, y: 54, altitude: 20, beam: 1)
        let lookingAt = CityTitanGaze.target(hover: nil, busyCPU: nil, ufo: saucer, kaiju: kaiju, seconds: 1)
        XCTAssertEqual(lookingAt, saucer.projectedCenter)
        var hidden = saucer
        hidden.visible = false
        let fallback = CityTitanGaze.target(hover: nil, busyCPU: nil, ufo: hidden, kaiju: kaiju, seconds: 1)
        XCTAssertEqual(fallback, IsoProjection.project(kaiju.x, kaiju.y, 12))
    }
}
