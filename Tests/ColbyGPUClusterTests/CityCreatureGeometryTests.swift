import CoreGraphics
import Foundation
import XCTest
@testable import ColbyGPUCluster

final class CityVoxelCreaturePlacementTests: XCTestCase {
    func testKaijuCullBoundsContainEveryPlacedModelThroughWalkAndRoar() {
        for heading: CGFloat in [-1, 1] {
            for phase in 0..<12 {
                let step = CGFloat(phase) / 12
                let pose = CityWorldDirector.KaijuPose(
                    x: 40, y: 50, heading: heading, bob: 0.3 * sin(step * 2 * .pi),
                    step: step, tailPhase: step * 2 * .pi,
                    roar: phase.isMultiple(of: 3) ? 1 : 0, state: .roarSalute,
                    skyBeam: phase.isMultiple(of: 5) ? 0.8 : 0, glance: phase % 3 - 1
                )
                let world = CityVoxelKaiju.worldBox(pose)
                let projected = CityVoxelKaiju.bounds(pose, still: false)
                XCTAssertGreaterThan(world.footprint.width, 0)
                XCTAssertGreaterThan(world.footprint.height, 0)
                XCTAssertGreaterThan(world.maxZ, 0)
                var pieces = 0
                KaijuRig(pose, still: false).forEachPart { key, model, offset in
                    pieces += 1
                    let center = CGPoint(x: CGFloat(offset.x), y: CGFloat(offset.y))
                    let volume = model.stack.worldBox(at: center, z: CGFloat(offset.z), angle: model.angle, scale: model.scale)
                    let silhouette = model.stack.projectedBounds(at: KaijuRig.screen(offset), angle: model.angle, scale: model.scale)
                    XCTAssertTrue(world.footprint.insetBy(dx: -1e-5, dy: -1e-5).contains(volume.footprint), key)
                    XCTAssertGreaterThanOrEqual(volume.minZ, world.minZ - 1e-5, key)
                    XCTAssertLessThanOrEqual(volume.maxZ, world.maxZ + 1e-5, key)
                    XCTAssertTrue(projected.insetBy(dx: -1e-5, dy: -1e-5).contains(silhouette), key)
                }
                XCTAssertEqual(pieces, 8)
            }
        }
    }

    func testActorScreenBoundsGrowInDirectProportionToCameraScale() {
        let pose = CityWorldDirector.KaijuPose(x: 40, y: 50, heading: 1, bob: 0)
        let event = CityWorldDirector.UFOEvent(x: 70, y: 45, altitude: 26, beam: 0.5)
        let small = CityCamera(scale: 1, translation: .zero)
        let large = CityCamera(scale: 3, translation: CGSize(width: 24, height: -12))
        for bounds in [CityVoxelKaiju.bounds(pose, still: false), CityVoxelAerial.ufoProjectedBounds(event)] {
            let first = size(of: bounds, through: small)
            let second = size(of: bounds, through: large)
            XCTAssertGreaterThan(first.width, 0)
            XCTAssertGreaterThan(first.height, 0)
            XCTAssertEqual(second.width / first.width, 3, accuracy: 0.001)
            XCTAssertEqual(second.height / first.height, 3, accuracy: 0.001)
        }
    }

    func testPoseFootprintsRemainInsideTerrainBounds() {
        let bounds = CGRect(x: -20, y: 10, width: 40, height: 30)
        let habitat = CityWorldDirector.KaijuHabitat(bounds: bounds, occupancy: CityOccupancy())
        for seconds in stride(from: 0.0, through: 72.0, by: 1.0) {
            let date = Date(timeIntervalSinceReferenceDate: seconds)
            let kaiju = CityWorldDirector.kaijuRoamer(date: date, reduceMotion: false, habitat: habitat,
                                                     patrolAnchor: nil, load: 0, charge: 0, patrolReason: nil,
                                                     salute: nil, flash: 0)
            let ufo = CityWorldDirector.ufoEvent(date: date, reduceMotion: false, bounds: bounds)
            XCTAssertTrue(bounds.contains(CityVoxelKaiju.worldBox(kaiju).footprint), "Kaiju at t=\(seconds)")
            XCTAssertTrue(bounds.contains(CityVoxelAerial.ufoBox(ufo).footprint), "UFO at t=\(seconds)")
        }
    }

    private func size(of bounds: CGRect, through camera: CityCamera) -> CGSize {
        let a = camera.apply(CGPoint(x: bounds.minX, y: bounds.minY))
        let b = camera.apply(CGPoint(x: bounds.maxX, y: bounds.maxY))
        return CGSize(width: b.x - a.x, height: b.y - a.y)
    }
}
