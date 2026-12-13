import SwiftUI
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityVoxelRuinsTests: XCTestCase {
    private func plot(_ status: NodeStatus, state: String, label: String,
                      mode: CityMode = .closed, buildings: [BuildingSpec] = [], used: Int? = nil) -> CityPlot {
        let gpu = GPUResource(gpuType: "h200", profile: "h200", vramGB: 141, count: 1, used: used)
        let node = ClusterNode(name: "test-hall", gres: [gpu], state: state, status: status, stateLabel: label, jobs: [])
        return CityPlot(node: node, gpuIndex: 0, gpuCount: 1, x: 0, y: 0, w: 12, d: 9,
                        mode: mode, buildings: buildings, hasCrane: false)
    }

    func testSchedulerTiersDoNotMistakeUnknownOrReservedLotsForDamage() {
        XCTAssertEqual(RuinTier.tier(for: plot(.drain, state: "drng", label: "Draining")), .quarantined)
        XCTAssertEqual(RuinTier.tier(for: plot(.drain, state: "idle+maint", label: "Maintenance")), .quarantined)
        XCTAssertEqual(RuinTier.tier(for: plot(.drain, state: "mix+drain", label: "Drain", used: 1)), .quarantined)
        XCTAssertEqual(RuinTier.tier(for: plot(.drain, state: "idle+drain", label: "Drain", used: 0)), .abandoned)
        XCTAssertEqual(RuinTier.tier(for: plot(.drain, state: "DRAIN", label: "Draining", used: 0)), .abandoned)
        XCTAssertEqual(RuinTier.tier(for: plot(.drain, state: "drained", label: "Drain")), .abandoned)
        XCTAssertEqual(RuinTier.tier(for: plot(.drain, state: "powered_down", label: "Powered down")), .abandoned)
        XCTAssertEqual(RuinTier.tier(for: plot(.drain, state: "down+not_responding+maint", label: "Maintenance")), .collapsed)
        XCTAssertEqual(RuinTier.tier(for: plot(.unknown, state: "IDLE*", label: "Unknown")), .collapsed)
        XCTAssertEqual(RuinTier.tier(for: plot(.unknown, state: "invalid", label: "Not responding")), .collapsed)
        XCTAssertNil(RuinTier.tier(for: plot(.unknown, state: "unknown", label: "Unknown")))
        XCTAssertNil(RuinTier.tier(for: plot(.unknown, state: "idle", label: "Usage unknown")))
        XCTAssertNil(RuinTier.tier(for: plot(.drain, state: "reserved", label: "Reserved")))
        XCTAssertNil(RuinTier.tier(for: plot(.idle, state: "idle", label: "Idle", mode: .vacant)))
    }

    func testFreshFailuresQuarantineAndOnlyDistinctUnexpectedFaultsCascade() {
        let site = plot(.busy, state: "allocated", label: "Allocated", mode: .lit)
        let date = Date(timeIntervalSinceReferenceDate: 100)
        func failure(_ id: String, _ age: Double, reason: String = "FAILED", plotID: String? = nil) -> StampedWorldEvent {
            let job = ClusterJob(id: id, user: "ops", name: "run", state: "RUNNING", elapsedSeconds: 5,
                                 limitSeconds: nil, remainingSeconds: nil, nodeList: site.node.name, reason: "")
            return StampedWorldEvent(event: .jobFailedOrCancelled(job: job, plotIDs: [plotID ?? site.id], state: reason),
                                     date: date.addingTimeInterval(-age))
        }
        let recent = failure("one", 2)
        XCTAssertEqual(RuinTier.tier(for: site, events: [recent], at: date), .quarantined)
        XCTAssertEqual(RuinTier.tier(for: site, events: [recent, recent, failure("two", 4, reason: "CANCELLED"),
                                                        failure("three", 5, reason: "TIMEOUT")], at: date), .quarantined)
        XCTAssertEqual(RuinTier.tier(for: site, events: [recent, failure("two", 12), failure("three", 27)], at: date), .collapsed)
        XCTAssertNil(RuinTier.tier(for: site, events: [failure("one", 18), failure("two", -1),
                                                      failure("three", 1, plotID: "different")], at: date))
        XCTAssertNil(RuinTier.tier(for: site, events: [failure("one", 30), failure("two", 30), failure("three", 30)], at: date))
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
        let collapsed = CityVoxelBuildings.Activity(state: .allocated, heat: 4, occupancy: 4, owner: true, ruin: .collapsed)
        let abandoned = CityVoxelBuildings.Activity(state: .allocated, heat: 4, occupancy: 4, owner: true, ruin: .abandoned)
        let quarantine = CityVoxelBuildings.Activity(state: .free, heat: 0, occupancy: 1, owner: false,
                                                    ruin: .quarantined, warning: 2)
        let stride = 2
        for slot in 0..<10 {
            let design = CityVoxelBuildings.Design(plot: site, building: building, slot: slot)
            let roof = design.top(building: building)
            let breach = CityVoxelBuildings.ruinBreach(design: design, building: building, height: design.height, complete: true)
            let healthy = CityVoxelBuildings.stack(design: design, building: building, activity: occupied,
                                                   height: design.height, complete: true).rasterize(stride: stride)
            let ruin = CityVoxelBuildings.stack(design: design, building: building, activity: collapsed,
                                                height: design.height, complete: true, era: .citadel).rasterize(stride: stride)
            let blight = CityVoxelBuildings.stack(design: design, building: building, activity: abandoned,
                                                  height: design.height, complete: true).rasterize(stride: stride)
            let warning = CityVoxelBuildings.stack(design: design, building: building, activity: quarantine,
                                                    height: design.height, complete: true).rasterize(stride: stride)
            let x = breach.corner.x - breach.width / 4
            let y = breach.corner.y - breach.depth / 5
            let centerX = (x - y) / stride
            let centerY = Int(CGFloat(x + y) * IsoProjection.fy / IsoProjection.s - CGFloat(roof.z)) / stride
            let radius = max(breach.width, breach.depth) / stride
            var recessedPixels = 0, intactInBoth = 0
            for v in (centerY - radius)...(centerY + radius) {
                for u in (centerX - radius)...(centerX + radius) {
                    guard let original = texel(healthy, x: u, y: v), original.alpha != 0,
                          original.z * Float(stride) >= Float(roof.z - 1) else { continue }
                    let changed = texel(ruin, x: u, y: v)
                    if changed == nil || changed?.alpha == 0 || (changed?.z ?? 0) + 3 < original.z {
                        recessedPixels += 1
                        if let tier2 = texel(blight, x: u, y: v), let tier1 = texel(warning, x: u, y: v),
                           tier2.alpha > 0, tier1.alpha > 0, min(tier1.z, tier2.z) + 3 >= original.z {
                            intactInBoth += 1
                        }
                    }
                }
            }
            XCTAssertGreaterThan(recessedPixels, 8, "Variant \(design.variants) kept its intact near roof")
            XCTAssertGreaterThan(intactInBoth, 8, "Variant \(design.variants) damaged an intact-tier roof")
            XCTAssertTrue(blight.pixels.contains { $0.color == CityVoxelRuins.cavity && $0.material == .matte })
            XCTAssertFalse(blight.pixels.contains { $0.emission > 0 }, "Abandoned hall kept stale lights")
            XCTAssertFalse(warning.pixels.contains { $0.color == CityVoxelRuins.cavity && $0.material == .matte },
                           "Quarantine boarded an intact facade")
            let maxWarning = warning.pixels.map(\.emission).max() ?? 0
            XCTAssertGreaterThan(maxWarning, 0)
            XCTAssertLessThan(maxWarning, 70)
            XCTAssertTrue(ruin.pixels.contains { $0.color == CityVoxelRuins.amberCloth }, "Variant \(design.variants) lost its fabric")
            XCTAssertTrue(ruin.pixels.contains { $0.color == CityVoxelRuins.cavity && $0.material == .matte })
            XCTAssertTrue(ruin.pixels.contains { $0.material == .foliage })
            XCTAssertFalse(ruin.pixels.contains { $0.emission > 0 }, "A drained hall painted operational lights")
        }
    }

    func testCivicRoofShapesAlsoLoseDepthAndStaleGaugesGoDark() {
        let busy = CityVoxelCivic.HallLook(state: .allocated, lit: 4, entrance: .lit)
        let ruin = CityVoxelCivic.HallLook(state: .allocated, lit: 4, entrance: .lit, ruin: .collapsed)
        let stale = CityVoxelCivic.SiloLook(state: .allocated, memory: 4, lantern: 8, ruin: .abandoned)
        let stride = 3
        for type in [CivicArchetype.assembly, .workshop, .courtyard] {
            let occupied = CityVoxelCivic.hall(type, look: busy).rasterize(stride: stride)
            let damaged = CityVoxelCivic.hall(type, look: ruin).rasterize(stride: stride)
            let silo = CityVoxelCivic.silo(type, look: stale).rasterize(stride: stride)
            let pivot = CityVoxelCivic.hallPivot(type)
            let mouth = CityVoxelCivic.ruinAshAnchor(type, tier: .collapsed)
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

    func testRepairTruckUsesAValidatedBerthOnlyDuringQuarantine() throws {
        let scape = CityDioramaFixture.scape
        let placement = CityDioramaFixture.paths.placement
        let id = try XCTUnwrap(placement.commuteSpots.keys.sorted().first)
        let spot = try XCTUnwrap(placement.commuteSpots[id]?.first)
        let date = Date(timeIntervalSinceReferenceDate: 100)
        var vehicles = CityVehicleSystem()
        let quarantined = vehicles.frame(scape: scape, placement: placement, date: date, reduceMotion: true,
                                         drawsQueue: false, drawsCommute: false, riverTempo: 1,
                                         ruinTiers: [id: .quarantined])
        let truck = try XCTUnwrap(quarantined.commuteByPlotID[id]?.first)
        XCTAssertEqual(truck.roadStyle, .serviceTruck)
        XCTAssertTrue(truck.parked)
        XCTAssertEqual(truck.worldPosition, spot.center)
        XCTAssertEqual(truck.groundFootprint, spot.footprint)
        let abandoned = vehicles.frame(scape: scape, placement: placement, date: date, reduceMotion: true,
                                       drawsQueue: false, drawsCommute: false, riverTempo: 1,
                                       ruinTiers: [id: .abandoned])
        XCTAssertNil(abandoned.commuteByPlotID[id])
    }

    func testBarricadeSlidesAlongTheCurbToClearReservedBerths() throws {
        let site = plot(.drain, state: "maint", label: "Maintenance")
        var occupancy = CityOccupancy()
        occupancy.register(rect: CGRect(x: site.x, y: site.y, width: site.w, height: site.d), tag: .plot)
        let center = try XCTUnwrap(CityVoxelRuins.barricadeAnchor(for: site, occupancy: occupancy))
        let berth = CGRect(x: center.x - 0.8, y: center.y - 0.3, width: 1.6, height: 0.6)
        occupancy.register(rect: berth, tag: .parkedCar)
        let shifted = try XCTUnwrap(CityVoxelRuins.barricadeAnchor(for: site, occupancy: occupancy))
        let half = CityScale.world(CityVoxelProps.barricadeLength / 2)
        let right = CityScale.world(CityVoxelProps.barricadeConeX + 6)
        XCTAssertTrue(shifted.x + right <= berth.minX || shifted.x - half >= berth.maxX)
        XCTAssertEqual(shifted.y, center.y)
    }

    func testAshRespectsReduceMotionWithoutDisappearing() throws {
        let sample = CityPalette.sample(t: 0.5)
        func pixels(time: TimeInterval, reduceMotion: Bool) throws -> Data {
            let renderer = CityRenderer(scape: CityDioramaFixture.scape, staticPaths: CityDioramaFixture.paths,
                                        reduceMotion: reduceMotion)
            let view = Canvas { context, _ in
                renderer.drawRuinAsh(context: &context, at: CGPoint(x: 14, y: 18), seed: 27,
                                     sample: sample, time: time, wind: 0.2, tier: .collapsed)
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
