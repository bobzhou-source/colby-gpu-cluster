import CoreGraphics
import Foundation
import XCTest
@testable import ColbyGPUCluster

final class CityVoxelActorFootprintTests: XCTestCase {
    func testCarBodiesUseCanonicalEnvelopesAndNarrowBumpers() {
        let color = RGB(r: 80, g: 145, b: 166)
        let designs: [(Int, CityScale.Vehicle)] = [(0, .sedan), (5, .taxi), (7, .van), (9, .serviceTruck)]
        for (seed, style) in designs {
            let car = CityVehicle(id: style.rawValue, x: 0, y: 0, kind: .commute(color), commuteStyleSeed: seed)
            let model = CityVoxelVehicles.appearance(for: car).build()
            let world = model.worldBox(at: .zero)
            XCTAssertEqual(world.footprint.width, style.length, accuracy: 1e-6)
            XCTAssertEqual(world.footprint.height, style.width, accuracy: 1e-6)
            XCTAssertEqual(world.minZ, 0, accuracy: 1e-6)
            let image = model.rasterize()
            let nose = surfaceSamples(image).filter { $0.x >= Double(style.lengthTexels) / 2 - 0.02 }
            XCTAssertFalse(nose.isEmpty)
            XCTAssertLessThan(span(nose.map(\.y)), Double(style.widthTexels) / 2)
        }
    }

    func testConcreteVehicleFootprintsUseTheirRenderedHeading() {
        var truck = CityVehicle(id: "truck", x: 10, y: 20, kind: .service(packing: false), parked: true)
        let stack = CityVoxelVehicles.appearance(for: truck).build()
        let seat = truck.groundFootprint
        XCTAssertEqual(seat.width, CityScale.Vehicle.serviceTruck.length, accuracy: 1e-9)
        XCTAssertEqual(seat.height, CityScale.Vehicle.serviceTruck.width, accuracy: 1e-9)
        XCTAssertEqual(seat.midX, truck.x, accuracy: 1e-9)
        XCTAssertEqual(seat.midY, truck.y, accuracy: 1e-9)

        for direction in [CGVector(dx: 0, dy: -1), CGVector(dx: 0, dy: 1), CGVector(dx: 1, dy: 1)] {
            truck.voxelDirection = direction
            let rendered = stack.worldBox(at: truck.voxelCenter, angle: truck.voxelHeading.angle).footprint
            let footprint = truck.groundFootprint
            XCTAssertTrue(footprint.insetBy(dx: -1e-6, dy: -1e-6).contains(rendered))
            XCTAssertEqual(footprint.midX, truck.x, accuracy: 1e-9)
            XCTAssertEqual(footprint.midY, truck.y, accuracy: 1e-9)
            if direction.dx == 0 {
                XCTAssertEqual(footprint.width, seat.height, accuracy: 1e-9)
                XCTAssertEqual(footprint.height, seat.width, accuracy: 1e-9)
                XCTAssertEqual(footprint.width, rendered.width, accuracy: 1e-9)
                XCTAssertEqual(footprint.height, rendered.height, accuracy: 1e-9)
            } else {
                let diagonal = (seat.width + seat.height) / CGFloat(2).squareRoot()
                XCTAssertEqual(footprint.width, diagonal, accuracy: 1e-9)
                XCTAssertEqual(footprint.height, diagonal, accuracy: 1e-9)
            }
        }
    }

    func testCompactCarCabinIsInsetAndBiasedAwayFromNose() throws {
        let car = CityVehicle(id: "sedan", x: 0, y: 0, kind: .commute(RGB(r: 80, g: 145, b: 166)))
        let stack = CityVoxelVehicles.appearance(for: car).build()
        let style = CityScale.Vehicle.sedan
        let height = Double(style.heightTexels - 8)
        let front = surfaceSamples(stack.rasterize()).filter { $0.material == .glass && $0.z >= height }
        let rear = surfaceSamples(stack.rasterize(angle: 8)).filter { $0.material == .glass && $0.z >= height }
        let longitudinal = front.map(\.x) + rear.map { -$0.x }
        let lateral = front.map(\.y) + rear.map { -$0.y }
        let minX = try XCTUnwrap(longitudinal.min())
        let maxX = try XCTUnwrap(longitudinal.max())

        XCTAssertLessThan(minX + maxX, 0)
        XCTAssertLessThan(span(longitudinal) / Double(style.lengthTexels), 0.58)
        XCTAssertLessThan(span(lateral) / Double(style.widthTexels), 0.74)
    }

    func testTruckShowsBothNearSideWheelsAtEachQuarterTurn() {
        let truck = CityVehicle(id: "truck", x: 0, y: 0, kind: .service(packing: false))
        let stack = CityVoxelVehicles.appearance(for: truck).build()
        for angle in [0, 4, 8, 12] {
            let image = stack.rasterize(angle: angle)
            let rubber = surfaceSamples(image).filter { $0.color == 0x25272D && $0.z <= 11 }
            let axles = rubber.compactMap { sample -> Double? in
                let x = sample.x, y = sample.y
                let (forward, flank) = switch angle {
                case 0: (x, y)
                case 4: (y, x)
                case 8: (-x, y)
                default: (-y, x)
                }
                return flank >= 14 ? forward : nil
            }
            XCTAssertTrue(axles.contains { $0 < -12 }, "rear wheel hidden at turn \(angle)")
            XCTAssertTrue(axles.contains { $0 > 12 }, "front wheel hidden at turn \(angle)")
            XCTAssertFalse(axles.contains { abs($0) < 6 }, "the axles must not merge into an all-length tire sill")
        }
    }

    func testPromotedQueueCarKeepsSedanEnvelopeAtDispatch() {
        let paint = RGB(r: 100, g: 120, b: 140)
        let direction = CGVector(dx: 0, dy: -1)
        let queue = CityVehicle(id: "commuter-94883", x: 78, y: 90, alongX: false, kind: .queued(paint), voxelDirection: direction)
        let dispatch = CityVehicle(id: queue.id, x: queue.x, y: queue.y, alongX: false, kind: .commute(paint), voxelDirection: direction)
        let sedan = CityScale.Vehicle.sedan

        XCTAssertEqual(queue.groundFootprint.width, sedan.width, accuracy: 1e-9)
        XCTAssertEqual(queue.groundFootprint.height, sedan.length, accuracy: 1e-9)
        XCTAssertEqual(dispatch.groundFootprint, queue.groundFootprint)
        let before = CityVoxelVehicles.appearance(for: queue).build().worldBox(at: queue.voxelCenter, angle: queue.voxelHeading.angle)
        let after = CityVoxelVehicles.appearance(for: dispatch).build().worldBox(at: dispatch.voxelCenter, angle: dispatch.voxelHeading.angle)
        XCTAssertEqual(before, after)
    }

    func testKaijuPoseHasOnePlantedFootAndAForwardRaisedHead() throws {
        let stride = CityWorldDirector.KaijuPose(x: 40, y: 30, heading: 1, bob: 0, roar: 1)
        let rig = KaijuRig(stride, still: false)
        let parts = footprints(rig)
        let feet = parts.filter { $0.key == "kaiju.leg" }.map(\.bounds)
        let body = try XCTUnwrap(parts.first { $0.key == "kaiju.trunk" }?.bounds)
        let head = try XCTUnwrap(parts.first { $0.key.hasPrefix("kaiju.head.") }?.bounds)
        let tail = try XCTUnwrap(parts.first { $0.key.hasPrefix("kaiju.tip.") }?.bounds)

        XCTAssertEqual(feet.count, 2)
        XCTAssertEqual(feet.filter { abs($0.minZ) < 1e-6 }.count, 1)
        XCTAssertEqual(feet.filter { $0.minZ > 0.5 }.count, 1)
        XCTAssertGreaterThan(head.maxX - body.maxX, 1.5)
        XCTAssertGreaterThan(head.maxZ, body.maxZ)
        XCTAssertGreaterThan(rig.mouth.x, Float(head.footprint.midX))
        XCTAssertGreaterThan(rig.mouth.z, Float(head.minZ))
        XCTAssertLessThan(rig.mouth.z, Float(head.maxZ))
        XCTAssertLessThan(tail.footprint.midX, body.minX)
    }

    func testKaijuLimbsAndTailStayWeldedAcrossTheWalkCycle() throws {
        for heading: CGFloat in [-1, 1] {
            for fraction in stride(from: 0.0, through: 0.95, by: 0.05) {
                let pose = CityWorldDirector.KaijuPose(x: 40, y: 30, heading: heading, bob: 0.3,
                                                       step: CGFloat(fraction), stride: 0.28,
                                                       tailPhase: CGFloat(fraction) * 2 * .pi, roar: 0.5)
                let parts = footprints(KaijuRig(pose, still: false))
                let body = try XCTUnwrap(parts.first { $0.key == "kaiju.trunk" }?.bounds)
                let tail = try XCTUnwrap(parts.first { $0.key.hasPrefix("kaiju.tail.") }?.bounds)
                let tailTip = try XCTUnwrap(parts.first { $0.key.hasPrefix("kaiju.tip.") }?.bounds)
                let limbs = parts.filter { $0.key == "kaiju.leg" || $0.key.hasPrefix("kaiju.arm.") }
                XCTAssertEqual(limbs.count, 4)
                for limb in limbs {
                    assertOverlap(limb.bounds, body, "\(limb.key), heading \(heading), step \(fraction)")
                }
                assertOverlap(tail, body, "tail root")
                assertOverlap(tailTip, tail, "tail joint")
                XCTAssertTrue(limbs.filter { $0.key == "kaiju.leg" }.allSatisfy { $0.bounds.minZ >= -1e-6 })
            }
        }
    }

    func testKaijuPlantedFeetHoldWorldPositionDuringStraightTravel() {
        let stride: CGFloat = 0.32
        for heading: CGFloat in [-1, 1] {
            func legs(at phase: CGFloat) -> [CityWorldBox] {
                let distance = 4 * stride * phase
                let pose = CityWorldDirector.KaijuPose(x: heading > 0 ? 22 + distance : 22,
                                                       y: heading < 0 ? 22 + distance : 22,
                                                       heading: heading, bob: 0, step: phase, stride: stride)
                return footprints(KaijuRig(pose, still: false)).filter { $0.key == "kaiju.leg" }.map(\.bounds)
            }
            for (foot, phase) in [(0, CGFloat(0.65)), (1, CGFloat(0.15))] {
                let first = legs(at: phase)
                let later = legs(at: phase + 0.2)
                XCTAssertEqual(first.count, 2)
                XCTAssertEqual(later.count, 2)
                guard first.count == 2, later.count == 2 else { return }
                XCTAssertEqual(first[foot].minZ, 0, accuracy: 1e-6)
                XCTAssertEqual(later[foot].minZ, 0, accuracy: 1e-6)
                XCTAssertEqual(later[foot].footprint.midX, first[foot].footprint.midX, accuracy: 1e-5)
                XCTAssertEqual(later[foot].footprint.midY, first[foot].footprint.midY, accuracy: 1e-5)
            }
        }
    }

    func testKaijuBothFeetRemainContinuousAtStepBoundaries() {
        let epsilon: CGFloat = 1e-6
        for heading: CGFloat in [-1, 1] {
            for boundary: CGFloat in [0.5, 1] {
                func legs(_ phase: CGFloat) -> [CityWorldBox] {
                    let pose = CityWorldDirector.KaijuPose(x: 0, y: 0, heading: heading, bob: 0,
                                                           step: phase, stride: 0.5)
                    return footprints(KaijuRig(pose, still: false)).filter { $0.key == "kaiju.leg" }.map(\.bounds)
                }
                let before = legs(boundary - epsilon)
                let after = legs((boundary + epsilon).truncatingRemainder(dividingBy: 1))
                XCTAssertEqual(before.count, 2)
                XCTAssertEqual(after.count, 2)
                for (left, right) in zip(before, after) {
                    XCTAssertEqual(left.footprint.midX, right.footprint.midX, accuracy: 0.0001)
                    XCTAssertEqual(left.footprint.midY, right.footprint.midY, accuracy: 0.0001)
                    XCTAssertEqual(left.minZ, right.minZ, accuracy: 0.0001)
                }
            }
        }
    }

    func testPublishedKaijuPoseDrivesGaitAndReducedMotionFreezesIt() {
        let habitat = CityWorldDirector.KaijuHabitat(bounds: CGRect(x: -20, y: 10, width: 180, height: 120),
                                                     occupancy: CityOccupancy())
        func pose(time: Double, frozen: Bool) -> CityWorldDirector.KaijuPose {
            CityWorldDirector.kaijuRoamer(date: Date(timeIntervalSinceReferenceDate: time), reduceMotion: frozen,
                                          habitat: habitat, patrolAnchor: nil, load: 0, charge: 0,
                                          patrolReason: nil, salute: nil, flash: 0)
        }
        let moving = pose(time: 100, frozen: false)
        let movingLegs = footprints(KaijuRig(moving, still: false)).filter { $0.key == "kaiju.leg" }
        XCTAssertGreaterThan(moving.stride, 0)
        XCTAssertEqual(movingLegs.count, 2)
        XCTAssertTrue(movingLegs.contains { $0.bounds.minZ > 0.05 })
        let frozen = pose(time: 100, frozen: true)
        let later = pose(time: 125, frozen: true)
        XCTAssertEqual(frozen.step, 0)
        XCTAssertEqual(frozen.stride, 0)
        XCTAssertEqual(frozen.bob, 0)
        XCTAssertEqual(frozen.roar, 0)
        let rig = KaijuRig(frozen, still: true)
        let parts = footprints(rig)
        let legs = parts.filter { $0.key == "kaiju.leg" }
        XCTAssertEqual(legs.count, 2)
        XCTAssertEqual(rig.step(false).x, 0)
        XCTAssertEqual(rig.step(true).x, 0)
        for leg in legs {
            XCTAssertEqual(leg.bounds.minZ, 0, accuracy: 1e-6)
        }
        XCTAssertEqual(CityVoxelKaiju.worldBox(frozen, still: true), CityVoxelKaiju.worldBox(later, still: true))
    }

    func testUFOVolumeNestsRaisedCanopyInsideItsDisc() {
        let event = CityWorldDirector.UFOEvent(x: 50, y: 40, altitude: 26, beam: 0)
        let center = CGPoint(x: event.x, y: event.y)
        let hull = CityVoxelAerial.ufoHull().worldBox(at: center, z: event.altitude, scale: CityVoxelAerial.scale)
        let dome = CityVoxelAerial.ufoCanopy().worldBox(at: center, z: event.altitude, scale: CityVoxelAerial.scale)
        let scene = CityVoxelAerial.ufoBox(event)

        XCTAssertEqual(hull.footprint.midX, center.x, accuracy: 1e-6)
        XCTAssertEqual(hull.footprint.midY, center.y, accuracy: 1e-6)
        XCTAssertTrue(hull.footprint.contains(dome.footprint))
        XCTAssertLessThan(dome.footprint.width, hull.footprint.width / 2)
        XCTAssertGreaterThan(dome.maxZ, hull.maxZ)
        XCTAssertLessThan(hull.minZ, event.altitude)
        XCTAssertEqual(scene.maxZ, dome.maxZ, accuracy: 1e-6)
        XCTAssertEqual(scene.minZ, hull.minZ, accuracy: 1e-6)
        XCTAssertEqual(scene.footprint, hull.footprint)
    }

    private func footprints(_ rig: KaijuRig) -> [(key: String, bounds: CityWorldBox)] {
        var pieces: [(String, CityWorldBox)] = []
        rig.forEachPart { name, model, offset in
            let center = CGPoint(x: CGFloat(offset.x), y: CGFloat(offset.y))
            pieces.append((name, model.worldBox(at: center, z: CGFloat(offset.z))))
        }
        return pieces
    }

    private func assertOverlap(_ a: CityWorldBox, _ b: CityWorldBox, _ context: String,
                               file: StaticString = #filePath, line: UInt = #line) {
        let xy = a.footprint.intersection(b.footprint)
        XCTAssertGreaterThan(xy.width, 0.02, context, file: file, line: line)
        XCTAssertGreaterThan(xy.height, 0.02, context, file: file, line: line)
        XCTAssertGreaterThan(min(a.maxZ, b.maxZ) - max(a.minZ, b.minZ), 0.02, context, file: file, line: line)
    }
}
