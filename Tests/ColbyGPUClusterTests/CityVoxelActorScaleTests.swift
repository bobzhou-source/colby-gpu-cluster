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
        stack.worldExtent.height * CitySpriteAtlas.groundTexelsPerWorldUnit
    }

    private func vehicleHeight(hash: Int) -> CGFloat {
        let car = CityVehicle(id: "scale-\(hash)", x: 0, y: 0, kind: .curb(plotID: "p", hash: hash))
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
                let width = 2 * stack.worldExtent.halfY * CitySpriteAtlas.groundTexelsPerWorldUnit
                XCTAssertTrue((9...11).contains(width), "\(actor.key) is \(width) texels wide")
            }
            for actor in poses(role, .sit) {
                XCTAssertLessThan(texels(actor.build()), sedan, actor.key)
            }
            for actor in poses(role, .umbrellaWalk) {
                XCTAssertLessThanOrEqual(texels(actor.build()), 32, actor.key)
            }
        }
        for state in [AgentState.walk, .sit, .cheer] {
            for actor in poses(.corgi, state) {
                let stack = actor.build()
                let length = 2 * stack.worldExtent.halfX * CitySpriteAtlas.groundTexelsPerWorldUnit
                XCTAssertLessThan(texels(stack), sedan, actor.key)
                if state != .cheer {
                    XCTAssertTrue((10...12).contains(texels(stack)), "\(actor.key) is \(texels(stack)) texels tall")
                }
                XCTAssertLessThanOrEqual(length, 20, actor.key)
            }
        }
    }

    /// `height` anchors emote bubbles and depth boxes, and `bounds` is the
    /// screen box the sorter and hit tester use: both must hug each pose.
    func testHeightAndBoundsCoverEveryRasterizedPose() {
        let pitch = IsoProjection.s / CitySpriteAtlas.groundTexelsPerWorldUnit
        let states: [AgentState] = [.walk, .hurry, .umbrellaWalk, .idle, .chat, .sit, .wait, .work, .cheer]
        var actors: [CityVoxelActors] = poses(.own, .walk, nightWalk: true) + poses(.courier, .hurry, nightWalk: true)
        for role in [AgentArchetype.own, .worker, .courier, .scholar, .visitor, .researcher] {
            for state in states { actors += poses(role, state) }
        }
        for state in [AgentState.walk, .sit, .cheer] { actors += poses(.corgi, state) }
        for actor in actors {
            let stack = actor.build()
            XCTAssertEqual(stack.worldExtent.height, actor.height, accuracy: 1e-9, actor.key)
            let box = actor.bounds(at: .zero)
            for angle in 0..<16 {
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
