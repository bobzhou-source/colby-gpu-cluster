import SwiftUI
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityVoxelRuinsTests: XCTestCase {
    private func plot(_ status: NodeStatus, state: String, label: String,
                      mode: CityMode = .closed, buildings: [BuildingSpec] = []) -> CityPlot {
        let gpu = GPUResource(gpuType: "h200", profile: "h200", vramGB: 141, count: 1, used: nil)
        let node = ClusterNode(name: "test-hall", gres: [gpu], state: state, status: status, stateLabel: label, jobs: [])
        return CityPlot(node: node, gpuIndex: 0, gpuCount: 1, x: 0, y: 0, w: 12, d: 9,
                        mode: mode, buildings: buildings, hasCrane: false)
    }

    func testExplicitFaultRuinsTheLotButClosedUnknownDoesNot() {
        XCTAssertTrue(CityVoxelRuins.affects(plot(.drain, state: "drng", label: "Draining")))
        XCTAssertTrue(CityVoxelRuins.affects(plot(.unknown, state: "DOWN*", label: "Unknown")))
        XCTAssertTrue(CityVoxelRuins.affects(plot(.unknown, state: "not_responding", label: "Unavailable")))
        XCTAssertTrue(CityVoxelRuins.affects(plot(.unknown, state: "invalid", label: "Not responding")))
        XCTAssertFalse(CityVoxelRuins.affects(plot(.unknown, state: "unknown", label: "Unknown")))
        XCTAssertFalse(CityVoxelRuins.affects(plot(.unknown, state: "idle", label: "Usage unknown")))
        XCTAssertFalse(CityVoxelRuins.affects(plot(.idle, state: "idle", label: "Idle", mode: .vacant)))
    }

    func testEachRoofVariantLosesRealDepthAndKeepsUnlitDamageAtOverviewStride() {
        // Ten slots exercise all ten roof designs, including the monitor roof,
        // crossed gables, gambrel, mansard, verge orientations and towers.
        let building = BuildingSpec(ox: 2, oy: 2, bw: 4.9, bd: 3.9, h: 5.4, crackSeed: true,
                                    facade: RGB(r: 198, g: 175, b: 147),
                                    tiers: [.init(f0: 0, f1: 0.62, inset: 0), .init(f0: 0.62, f1: 1, inset: 0.16)])
        let site = plot(.drain, state: "drain", label: "Drain", buildings: [building])
        let occupied = CityVoxelBuildings.Activity(state: .allocated, heat: 4, occupancy: 4, owner: false)
        // A delayed utilization poll may still say hot/owned; damage wins.
        let drained = CityVoxelBuildings.Activity(state: .drained, heat: 4, occupancy: 4, owner: true)
        let stride = 2
        for slot in 0..<10 {
            let design = CityVoxelBuildings.Design(plot: site, building: building, slot: slot)
            let roof = design.top(building: building)
            let breach = CityVoxelBuildings.ruinBreach(design: design, building: building, height: design.height, complete: true)
            let healthy = CityVoxelBuildings.stack(design: design, building: building, activity: occupied,
                                                   height: design.height, complete: true).rasterize(stride: stride)
            let ruin = CityVoxelBuildings.stack(design: design, building: building, activity: drained,
                                                height: design.height, complete: true, era: .citadel).rasterize(stride: stride)
            let x = breach.corner.x - breach.width / 4
            let y = breach.corner.y - breach.depth / 5
            let centerX = (x - y) / stride
            let centerY = Int(CGFloat(x + y) * IsoProjection.fy / IsoProjection.s - CGFloat(roof.z)) / stride
            let radius = max(breach.width, breach.depth) / stride
            var recessedPixels = 0
            for v in (centerY - radius)...(centerY + radius) {
                for u in (centerX - radius)...(centerX + radius) {
                    guard let original = texel(healthy, x: u, y: v), original.alpha != 0,
                          original.z * Float(stride) >= Float(roof.z - 1) else { continue }
                    let changed = texel(ruin, x: u, y: v)
                    if changed == nil || changed?.alpha == 0 || (changed?.z ?? 0) + 3 < original.z {
                        recessedPixels += 1
                    }
                }
            }
            XCTAssertGreaterThan(recessedPixels, 8, "Variant \(design.variants) kept its intact near roof")
            XCTAssertTrue(ruin.pixels.contains { $0.color == CityVoxelRuins.amberCloth }, "Variant \(design.variants) lost its fabric")
            XCTAssertTrue(ruin.pixels.contains { $0.color == CityVoxelRuins.cavity && $0.material == .matte })
            XCTAssertTrue(ruin.pixels.contains { $0.material == .foliage })
            XCTAssertFalse(ruin.pixels.contains { $0.emission > 0 }, "A drained hall painted operational lights")
        }
    }

    func testCivicRoofShapesAlsoLoseDepthAndStaleGaugesGoDark() {
        let busy = CityVoxelCivic.HallLook(state: .allocated, lit: 4, entrance: .lit)
        let ruin = CityVoxelCivic.HallLook(state: .drained, lit: 4, entrance: .lit)
        let stale = CityVoxelCivic.SiloLook(state: .drained, memory: 4, lantern: 8)
        let stride = 3
        for type in [CivicArchetype.assembly, .workshop, .courtyard] {
            let occupied = CityVoxelCivic.hall(type, look: busy).rasterize(stride: stride)
            let damaged = CityVoxelCivic.hall(type, look: ruin).rasterize(stride: stride)
            let silo = CityVoxelCivic.silo(type, look: stale).rasterize(stride: stride)
            let pivot = CityVoxelCivic.hallPivot(type)
            let mouth = CityVoxelCivic.ruinAshAnchor(type)
            let x = CGFloat(CityScale.texels(mouth.x - pivot.x))
            let y = CGFloat(CityScale.texels(mouth.y - pivot.y))
            let z = CityScale.texels(mouth.z)
            let u = Int(x - y) / stride
            let v = Int((x + y) * IsoProjection.fy / IsoProjection.s - CGFloat(z)) / stride
            var drops = 0
            for row in (v - 35)...(v + 18) {
                for column in (u - 35)...(u + 35) {
                    guard let old = texel(occupied, x: column, y: row), old.alpha > 0,
                          old.z * Float(stride) > Float(z + 9) else { continue }
                    let new = texel(damaged, x: column, y: row)
                    if new == nil || new?.alpha == 0 || (new?.z ?? 0) + 2 < old.z { drops += 1 }
                }
            }
            XCTAssertGreaterThan(drops, 12, "\(type) did not lose structural depth above the opening")
            XCTAssertTrue(damaged.pixels.contains { $0.material == .foliage })
            XCTAssertFalse(damaged.pixels.contains { $0.emission > 0 }, "\(type) hall still emits with a stale CPU reading")
            XCTAssertFalse(silo.pixels.contains { $0.emission > 0 }, "\(type) silo still emits with a stale memory reading")
        }
    }

    func testAshRespectsReduceMotionWithoutDisappearing() throws {
        let sample = CityPalette.sample(t: 0.5)
        func pixels(time: TimeInterval, reduceMotion: Bool) throws -> Data {
            let renderer = CityRenderer(scape: CityDioramaFixture.scape, staticPaths: CityDioramaFixture.paths,
                                        reduceMotion: reduceMotion)
            let view = Canvas { context, _ in
                renderer.drawRuinAsh(context: &context, at: CGPoint(x: 14, y: 18), seed: 27,
                                     sample: sample, time: time, wind: 0.2)
            }.frame(width: 32, height: 24)
            let image = try XCTUnwrap(ImageRenderer(content: view).cgImage)
            return try XCTUnwrap(image.dataProvider?.data) as Data
        }
        let pinned = try pixels(time: 0, reduceMotion: true)
        XCTAssertTrue(pinned.contains { $0 != 0 })
        XCTAssertEqual(pinned, try pixels(time: 1.4, reduceMotion: true))
        XCTAssertNotEqual(pinned, try pixels(time: 1.4, reduceMotion: false))
    }

    private func texel(_ buffer: CityVoxelBuffer, x: Int, y: Int) -> CityVoxelPixel? {
        let u = x + Int(buffer.anchor.x), v = y + Int(buffer.anchor.y)
        guard (0..<buffer.width).contains(u), (0..<buffer.height).contains(v) else { return nil }
        return buffer.pixels[v * buffer.width + u]
    }
}
