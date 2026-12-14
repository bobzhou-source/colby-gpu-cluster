import CoreGraphics
import Foundation
import XCTest
@testable import ColbyGPUCluster

/// Walkers share the street with the voxel fleet, so their texel scale is
/// pinned against the real car models, and the depth/hit bounds the renderer
/// sorts with must cover every pose's rasterized silhouette.
@MainActor
final class CityVoxelActorScaleTests: XCTestCase {
    private static let field: CityVoxelFrame = {
        let scape = CityDioramaFixture.scape
        let frame = CityWorldSimulation().frame(scape: scape, staticPaths: CityDioramaFixture.paths,
                                                date: Date(timeIntervalSince1970: 1_700_000_000),
                                                band: .street, reduceMotion: false)
        return CityVoxelFrame(sample: CityPalette.sample(t: 0.5), frame: frame, time: 0, flash: 0,
                              cameraScale: 1, interacting: false)
    }()

    private func texels(_ stack: CityVoxelStack) -> CGFloat {
        stack.worldExtent.height * CityVoxelStack.groundTexelsPerWorldUnit
    }

    private func vehicleHeight(hash: Int) -> CGFloat {
        let car = CityVehicle(id: "scale-\(hash)", x: 0, y: 0, kind: .commute(carColorRGB(for: "p")),
                              parked: true, commuteStyleSeed: hash)
        return texels(CityVoxelVehicles.appearance(for: car).build())
    }

    /// Every distinct animation frame of one role/state across all headings.
    private func poses(_ role: AgentArchetype, _ state: AgentState, nightWalk: Bool = false) -> [CityVoxelActors] {
        var seen = Set<String>(), result: [CityVoxelActors] = []
        for seed in 0..<16 {
            for step in 0..<24 {
                let actor = CityVoxelActors(role: role, state: state, angle: 0, seed: seed, phase: Double(step) * 0.07,
                                            field: Self.field, reduceMotion: false, nightWalk: nightWalk)
                if seen.insert(actor.key).inserted { result.append(actor) }
            }
        }
        return result
    }

    func testPeopleAndCorgisAreScaledBelowTheRoadFleet() {
        let sedan = vehicleHeight(hash: 0), van = vehicleHeight(hash: 7)
        XCTAssertEqual(sedan, 24)
        XCTAssertEqual(van, 31)
        for role in [AgentArchetype.own, .worker, .courier, .scholar, .visitor, .researcher] {
            for actor in poses(role, .idle) + poses(role, .wait) + poses(role, .chat) {
                let stack = actor.build()
                XCTAssertTrue((23...25).contains(texels(stack)), "\(actor.key) stands \(texels(stack)) texels")
                XCTAssertLessThan(texels(stack), van)
                let width = 2 * stack.worldExtent.halfY * CityVoxelStack.groundTexelsPerWorldUnit
                XCTAssertTrue((9...11).contains(width), "\(actor.key) is \(width) texels wide")
            }
            for actor in poses(role, .sit) {
                XCTAssertLessThan(texels(actor.build()), sedan, actor.key)
            }
            for actor in poses(role, .umbrellaWalk) {
                XCTAssertLessThanOrEqual(texels(actor.build()), 32, actor.key)
            }
        }
        for state in [AgentState.walk, .sit, .cheer, .barkCorgi] {
            for actor in poses(.corgi, state) {
                let stack = actor.build()
                let length = 2 * stack.worldExtent.halfX * CityVoxelStack.groundTexelsPerWorldUnit
                XCTAssertLessThan(texels(stack), sedan, actor.key)
                if state != .cheer {
                    XCTAssertEqual(texels(stack), 7, "\(actor.key) should be a seven-texel corgi")
                }
                XCTAssertLessThanOrEqual(length, 20, actor.key)
            }
        }
    }

    func testEmergencyPosesAnimateWithDistinctSilhouettesAndColors() {
        func sampled(_ state: AgentState, role: AgentArchetype = .visitor) -> [CityVoxelActors] {
            poses(role, state).filter { $0.variant == 0 }
        }
        func raster(_ actor: CityVoxelActors) -> CityVoxelBuffer { actor.build().rasterize(angle: 0) }
        let states: [AgentState] = [.sprintPanic, .cower, .mutateBurst, .shambleZombie, .carcosaTrance, .studyInspect, .workRepair]
        for state in states + [.barkCorgi] {
            let role: AgentArchetype = state == .barkCorgi ? .corgi : .visitor
            let actors = sampled(state, role: role)
            let silhouettes = Set(actors.map { actor in
                let image = raster(actor)
                return image.pixels.map { $0.alpha == 0 ? UInt32.max : $0.color }
            })
            XCTAssertGreaterThan(silhouettes.count, 1, "\(state) needs actual changes, not just frame keys")
            for actor in actors {
                let stack = actor.build()
                XCTAssertEqual(stack.worldExtent.height, actor.height, accuracy: 1e-9, actor.key)
                let pitch = IsoProjection.s / CityScale.groundTexelsPerWorldUnit
                for angle in [0, 4, 8, 12] {
                    let image = stack.rasterize(angle: angle)
                    let pose = CityVoxelActorModel(stack, angle: angle)
                    let visual = pose.projectedBounds(at: .zero).insetBy(dx: -pitch, dy: -pitch)
                    XCTAssertGreaterThanOrEqual(-image.anchor.x * pitch, visual.minX, actor.key)
                    XCTAssertLessThanOrEqual((CGFloat(image.width) - image.anchor.x) * pitch, visual.maxX, actor.key)
                    XCTAssertGreaterThanOrEqual(-image.anchor.y * pitch, visual.minY, actor.key)
                }
            }
        }
        let standing = sampled(.idle).first!
        XCTAssertGreaterThan(sampled(.sprintPanic).map(\.height).min()!, standing.height, "Upraised hands clear the crown")
        XCTAssertLessThan(sampled(.cower).map(\.height).max()!, standing.height, "Cowering lowers the entire silhouette")
        XCTAssertTrue(sampled(.shambleZombie).allSatisfy { actor in
            raster(actor).pixels.contains { $0.alpha > 0 && $0.color == 0xA0B878 }
        }, "Shamblers have exposed sage-green skin")
        XCTAssertTrue(sampled(.carcosaTrance).allSatisfy { actor in
            raster(actor).pixels.contains { $0.alpha > 0 && $0.color == 0xC59745 }
        }, "The trance is readable from the saffron hood")
        XCTAssertLessThanOrEqual(sampled(.sit, role: .corgi).map(\.height).max()!,
                                 sampled(.walk, role: .corgi).map(\.height).min()!)
    }

    func testSeatedCafePatronDoesNotFloatAboveChairOrTowerOverStandingCitizen() {
        let chair = CityVoxelProps.bistroChairSeat()
        let seated = CityVoxelActors(role: .visitor, state: .sit, angle: 0, seed: 0, phase: 0,
                                    field: Self.field, reduceMotion: true, chair: true).build()
        XCTAssertEqual(chair.worldExtent.height, CityScale.world(7), accuracy: 1e-9)
        XCTAssertEqual(seated.worldBottom, 0, accuracy: 1e-9, "Shoes remain on the ground")
        XCTAssertLessThan(seated.worldExtent.height, CityScale.humanHeight)
        XCTAssertGreaterThan(seated.groundFootHalfExtent, chair.groundFootHalfExtent,
                             "Shoes land beyond the chair's front legs rather than intersecting them")
    }

    /// `height` anchors emote bubbles and depth boxes, and `bounds` is the
    /// screen box the sorter and hit tester use: both must hug each pose.
    func testHeightAndBoundsCoverEveryRasterizedPose() {
        let pitch = IsoProjection.s / CityVoxelStack.groundTexelsPerWorldUnit
        let states: [AgentState] = [.walk, .hurry, .umbrellaWalk, .idle, .chat, .sit, .wait, .work, .cheer]
        var actors: [CityVoxelActors] = poses(.own, .walk, nightWalk: true) + poses(.courier, .hurry, nightWalk: true)
        for role in [AgentArchetype.own, .worker, .courier, .scholar, .visitor, .researcher] {
            for state in states { actors += poses(role, state) }
        }
        for state in [AgentState.walk, .sit, .cheer] { actors += poses(.corgi, state) }
        for actor in actors {
            let stack = actor.build()
            XCTAssertEqual(stack.worldExtent.height, actor.height, accuracy: 1e-9, actor.key)
            for angle in 0..<16 {
                let box = CityVoxelActorModel(stack, angle: angle).projectedBounds(at: .zero)
                if angle == actor.angle { XCTAssertEqual(actor.bounds(at: .zero), box) }
                let raster = stack.rasterize(angle: angle)
                let left = -raster.anchor.x * pitch, right = (CGFloat(raster.width) - raster.anchor.x) * pitch
                let top = -raster.anchor.y * pitch
                XCTAssertGreaterThanOrEqual(left, box.minX - pitch, "\(actor.key) @\(angle)")
                XCTAssertLessThanOrEqual(right, box.maxX + pitch, "\(actor.key) @\(angle)")
                XCTAssertGreaterThanOrEqual(top, box.minY - pitch, "\(actor.key) @\(angle)")
                XCTAssertLessThanOrEqual(box.width, 6, "\(actor.key) bounds must stay tight")
            }
        }
    }
}
