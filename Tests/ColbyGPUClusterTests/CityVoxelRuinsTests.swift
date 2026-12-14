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
        XCTAssertEqual(RuinTier.tier(for: plot(.unknown, state: "IDLE, NO_RESP", label: "Unknown")), .collapsed)
        XCTAssertEqual(RuinTier.tier(for: plot(.unknown, state: "invalid", label: " Not responding ")), .collapsed)
        XCTAssertNil(RuinTier.tier(for: plot(.unknown, state: "unknown", label: "Unknown")))
        XCTAssertNil(RuinTier.tier(for: plot(.unknown, state: "idle", label: "Usage unknown")))
        XCTAssertNil(RuinTier.tier(for: plot(.drain, state: "reserved", label: "Reserved")))
        XCTAssertNil(RuinTier.tier(for: plot(.idle, state: "idle", label: "Idle", mode: .vacant)))
    }

    func testRepeatedWorkloadFailuresOnlyDispatchLocalService() {
        let site = plot(.busy, state: "allocated", label: "Allocated", mode: .lit)
        let date = Date(timeIntervalSinceReferenceDate: 100)
        func failure(_ id: String, _ age: Double, reason: String = "FAILED", plotID: String? = nil) -> StampedWorldEvent {
            let job = ClusterJob(id: id, user: "ops", name: "run", state: "RUNNING", elapsedSeconds: 5,
                                 limitSeconds: nil, remainingSeconds: nil, nodeList: site.node.name, reason: "")
            return StampedWorldEvent(event: .jobFailedOrCancelled(job: job, plotIDs: [plotID ?? site.id], state: reason),
                                     date: date.addingTimeInterval(-age))
        }
        let events = [failure("one", 2), failure("two", 12), failure("three", 27),
                      failure("four", 3, reason: "cancelled by 1102", plotID: "other"),
                      failure("five", 2, reason: "PREEMPTED", plotID: "other"),
                      failure("six", 2, reason: "TIMEOUT 10:00", plotID: "other")]
        let signals = CityMythicSignals(tier: .storm).applying(events: events, date: date)
        XCTAssertEqual(signals.repairPlots, [site.id])
        XCTAssertTrue(signals.ruinTiers.isEmpty)
        XCTAssertTrue(signals.faults.allSatisfy { $0.kind == .failedJob })
        let sky = CitySkyOmens(signals: signals, showcase: nil)
        XCTAssertFalse(sky.carcosa)
        XCTAssertFalse(sky.doomsday)
        let power = CityBlockPower(plots: [site], ruinTiers: signals.ruinTiers, events: events,
                                   date: date, notice: nil, reduceMotion: false, repairPlots: signals.repairPlots)
        XCTAssertEqual(power.repairPlots, [site.id])
        XCTAssertNotNil(power.failure(site.id))
        XCTAssertNil(power.failure("other"))
        XCTAssertFalse(power.brownout(site.id))
        XCTAssertFalse(power.lampFallen(.zero))
        XCTAssertTrue(CityMythicSignals().applying(events: events, date: date.addingTimeInterval(120)).repairPlots.isEmpty)
    }

    @MainActor
    func testSchedulerDamageAndJobRepairDispatchCanCoexistOnDifferentHosts() throws {
        let date = Date(timeIntervalSinceReferenceDate: 700_000_000)
        let snapshot = CityRenderHarness.decaySnapshot(date: date, used: 1)
        let scape = CityScape.build(snapshot: snapshot)
        let faulty = try XCTUnwrap(scape.plots.first { $0.node.name == "n2" })
        let healthy = try XCTUnwrap(scape.plots.first { !$0.node.jobs.isEmpty })
        let job = try XCTUnwrap(healthy.node.jobs.first)
        let events = (1...3).map { age in
            StampedWorldEvent(event: .jobFailedOrCancelled(job: job, plotIDs: [healthy.id], state: "FAILED"),
                              date: date - Double(age))
        }
        let vitals = ClusterVitals.build(scape: scape, pendingCount: 0)
        let signals = CityMythicSignals.make(scape: scape, mood: .calm, vitals: vitals, identity: ClusterIdentity(),
                                             events: events, date: date)
        XCTAssertEqual(Set(signals.ruinTiers.keys), [faulty.id])
        XCTAssertEqual(signals.repairPlots, [healthy.id])
        XCTAssertEqual(signals.ruinAprons.count, 1)
        XCTAssertEqual(signals.busiestHost, healthy.node.name)
        let placement = CitySceneStaticPaths(scape: scape).placement
        var vehicles = CityVehicleSystem()
        let fleet = vehicles.frame(scape: scape, placement: placement, date: date, reduceMotion: true,
                                   riverTempo: 1, ruinTiers: signals.ruinTiers, repairPlots: signals.repairPlots)
        XCTAssertNotNil(fleet.repairDeployments[healthy.id])
        XCTAssertEqual(fleet.repairDeployments[healthy.id], placement.fleetSpots[healthy.node.name]?.walkAccess)
        XCTAssertTrue(fleet.repairDeployments.keys.allSatisfy { $0 == faulty.id || $0 == healthy.id })
    }

    func testEachRoofVariantLosesItsUpperMassAndOnlyCoalsEmitAtOverviewStride() {
        // Ten slots exercise all ten roof designs, including the monitor roof,
        // crossed gables, gambrel, mansard, verge orientations and towers.
        let building = BuildingSpec(ox: 2, oy: 2, bw: 4.9, bd: 3.9, h: 5.4, crackSeed: true,
                                    facade: RGB(r: 198, g: 175, b: 147),
                                    tiers: [.init(f0: 0, f1: 0.62, inset: 0), .init(f0: 0.62, f1: 1, inset: 0.16)])
        let site = plot(.drain, state: "drain", label: "Drain", buildings: [building])
        let occupied = CityVoxelBuildings.Activity(state: .allocated, heat: 4, owner: false)
        // A delayed utilization poll may still say hot/owned; damage wins.
        let collapsed = CityVoxelBuildings.Activity(state: .allocated, heat: 4, owner: true, ruin: .collapsed)
        let abandoned = CityVoxelBuildings.Activity(state: .allocated, heat: 4, owner: true, ruin: .abandoned)
        let quarantine = CityVoxelBuildings.Activity(state: .free, heat: 0, owner: false,
                                                    ruin: .quarantined, warning: 2)
        let warningMask = RoomEmissionMask(plan: nil, occupied: [], powered: true, light: .night, material: .init(warning: 2))
        let stride = 2
        for slot in 0..<10 {
            let design = CityVoxelBuildings.Design(plot: site, building: building, slot: slot)
            let collapse = CityVoxelBuildings.collapse(design: design, height: design.height)
            let healthy = CityVoxelBuildings.stack(design: design, building: building, activity: occupied,
                                                   height: design.height, complete: true).rasterize(stride: stride)
            let ruin = CityVoxelBuildings.stack(design: design, building: building, activity: collapsed,
                                                height: design.height, complete: true, era: .citadel).rasterize(stride: stride)
            let blight = CityVoxelBuildings.stack(design: design, building: building, activity: abandoned,
                                                  height: design.height, complete: true).rasterize(stride: stride)
            let warning = CityVoxelBuildings.stack(design: design, building: building, activity: quarantine,
                                                    height: design.height, complete: true).rasterize(stride: stride)
            let upper = Float(collapse.bottom + (collapse.span.z - collapse.bottom) * 3 / 4) / Float(stride)
            func upperPixels(_ buffer: CityVoxelBuffer) -> Int {
                buffer.pixels.count { $0.alpha > 0 && $0.z >= upper }
            }
            let intact = upperPixels(healthy)
            XCTAssertGreaterThan(intact, 500)
            XCTAssertLessThan(upperPixels(ruin), intact / 3, "Variant \(design.variants) kept its upper mass")
            XCTAssertGreaterThan(upperPixels(blight), intact * 3 / 4)
            XCTAssertGreaterThan(upperPixels(warning), intact * 3 / 4)
            XCTAssertTrue(blight.pixels.contains { $0.color == CityVoxelRuins.cavity && $0.material == .matte })
            XCTAssertFalse(blight.pixels.contains { $0.emission > 0 }, "Abandoned hall kept stale lights")
            XCTAssertFalse(warning.pixels.contains { $0.color == CityVoxelRuins.cavity && $0.material == .matte },
                           "Quarantine boarded an intact facade")
            let maxWarning = warning.pixels.map {
                warningMask.emission(Int($0.emissionGroup), maximum: $0.emission)
            }.max() ?? 0
            XCTAssertGreaterThan(maxWarning, 0)
            XCTAssertLessThan(maxWarning, 70)
            XCTAssertTrue(ruin.pixels.contains { $0.material == .wood })
            XCTAssertTrue(ruin.pixels.contains { $0.material == .metal })
            XCTAssertFalse(ruin.pixels.contains { $0.material == .glass || $0.material == .foliage })
            assertOnlyCoalsEmit(ruin)
        }
    }

    func testIdlePavilionsLoseRoofDepthBeforeTheWallsCollapse() {
        let building = BuildingSpec(ox: 2, oy: 2, bw: 4.9, bd: 3.9, h: 5.4, crackSeed: true,
                                    facade: RGB(r: 198, g: 175, b: 147),
                                    tiers: [.init(f0: 0, f1: 0.62, inset: 0), .init(f0: 0.62, f1: 1, inset: 0.16)])
        let site = plot(.idle, state: "idle", label: "Idle", mode: .vacant, buildings: [building])
        let stride = 3
        for slot in 0..<10 {
            let design = CityVoxelBuildings.Design(plot: site, building: building, slot: slot)
            func model(_ decay: AbandonmentStage, ruin: RuinTier? = nil) -> CityVoxelStack {
                CityVoxelBuildings.stack(design: design, building: building,
                    activity: .init(state: .free, heat: 0, owner: false, ruin: ruin, decay: decay),
                    height: design.height, complete: true)
            }
            let eave = design.top(building: building).z
            let intact = model(.maintained).rasterize(stride: stride)
            let weathered = model(.weathered).rasterize(stride: stride)
            let overgrown = model(.overgrown).rasterize(stride: stride)
            let derelict = model(.derelict)
            let reclaimed = model(.reclaimed, ruin: .collapsed)
            let weatheredDepth = lostDepth(from: intact, to: weathered, above: eave - 8)
            let overgrownDepth = lostDepth(from: intact, to: overgrown, above: eave - 8)
            XCTAssertGreaterThan(weatheredDepth, 5, "Roof stayed solid for variant \(design.variants)")
            XCTAssertGreaterThan(overgrownDepth, weatheredDepth, "Cave-in did not enlarge the missing roof")
            XCTAssertTrue(overgrown.pixels.contains { $0.alpha > 0 && $0.material == .foliage })
            XCTAssertTrue(overgrown.pixels.contains { $0.alpha > 0 && $0.color == CityVoxelRuins.cavity })
            XCTAssertLessThan(derelict.heightRange.upperBound, Float(eave - 15))
            let shell = derelict.rasterize(stride: stride)
            XCTAssertTrue(shell.pixels.contains { $0.alpha > 0 && $0.material == .wood })
            XCTAssertTrue(shell.pixels.contains { $0.alpha > 0 && $0.material == .foliage })
            XCTAssertFalse(shell.pixels.contains { $0.alpha > 0 && ($0.material == .glass || $0.emission > 0) })
            XCTAssertLessThanOrEqual(reclaimed.heightRange.upperBound, Float(CityScale.plotSlabHeightTexels + 12))
        }
    }

    func testCivicMassesLoseDepthAndAgedCrashesStopSmoldering() {
        let stride = 5
        for type in [CivicArchetype.assembly, .workshop, .courtyard] {
            for isSilo in [false, true] {
                func model(_ decay: AbandonmentStage, ruin: RuinTier? = nil) -> CityVoxelStack {
                    if isSilo { return CityVoxelCivic.silo(type, look: .init(state: .free, ruin: ruin, decay: decay)) }
                    return CityVoxelCivic.hall(type, look: .init(state: .free, entrance: .shut, ruin: ruin, decay: decay))
                }
                let intact = model(.maintained)
                let baseline = intact.rasterize(stride: stride)
                let eave = CityScale.texels(isSilo ? type.silo.h : type.halls[0].h)
                let roofBottom = isSilo ? eave + 2 : eave - 8
                let weathered = model(.weathered).rasterize(stride: stride)
                let weatheredDepth = lostDepth(from: baseline, to: weathered, above: roofBottom)
                let overgrown = model(.overgrown).rasterize(stride: stride)
                XCTAssertGreaterThan(weatheredDepth, 1, "\(type) silo=\(isSilo) retained a solid roof")
                XCTAssertGreaterThan(lostDepth(from: baseline, to: overgrown, above: roofBottom), weatheredDepth)
                let firstCrash = model(.maintained, ruin: .collapsed)
                let oldCrash = model(.derelict, ruin: .collapsed)
                XCTAssertLessThan(oldCrash.heightRange.upperBound, firstCrash.heightRange.upperBound)
                let shell = oldCrash.rasterize(stride: stride)
                XCTAssertTrue(shell.pixels.contains { $0.alpha > 0 && $0.material == .foliage })
                XCTAssertFalse(shell.pixels.contains { $0.emission > 0 })
                let foundation = model(.reclaimed, ruin: .collapsed)
                XCTAssertLessThanOrEqual(foundation.heightRange.upperBound, 12)
                XCTAssertTrue(foundation.rasterize(stride: 2).pixels.contains { $0.alpha > 0 && $0.material == .stone })
            }
        }
    }

    private func lostDepth(from intact: CityVoxelBuffer, to damaged: CityVoxelBuffer, above z: Int) -> Int {
        let stride = Float(intact.stride)
        var missing = 0
        for y in 0..<intact.height {
            for x in 0..<intact.width {
                let original = intact.pixels[y * intact.width + x]
                guard original.alpha > 0, original.z * stride >= Float(z) else { continue }
                let shifted = texel(damaged, x: x - Int(intact.anchor.x), y: y - Int(intact.anchor.y))
                if shifted == nil || shifted?.alpha == 0 || (shifted?.z ?? 0) + 2 < original.z { missing += 1 }
            }
        }
        return missing
    }

    func testBlowoutsRevealDepthBehindBothStreetWalls() {
        let w = 216, d = 176, bottom = 25, h = 180
        let ruin = CityVoxelRuins.Collapse(span: .init(x: 0, y: 0, w: w, d: d, z: bottom + h),
                                          bottom: bottom, seed: 310)
        var shell = CityVoxelStack()
        ruin.dress(&shell, details: false)
        let raster = shell.rasterize(stride: 2)
        let z = bottom + h * 28 / 100
        func depth(x: Int, y: Int) -> Float {
            let u = Int(floor(Double(x - y) / 2))
            let v = Int(floor((Double(x + y) * Double(IsoProjection.fy / IsoProjection.s) - Double(z)) / 2))
            guard let pixel = texel(raster, x: u, y: v), pixel.alpha != 0 else { return -.infinity }
            return pixel.z * 2
        }
        XCTAssertEqual(depth(x: w * 8 / 100, y: d - 3), Float(z), accuracy: 7, "Intact front shoulder")
        XCTAssertEqual(depth(x: w - 3, y: d * 8 / 100), Float(z), accuracy: 7, "Intact side shoulder")
        XCTAssertLessThan(depth(x: w * 35 / 100, y: d - 3), Float(z - 15), "Front opening remained a surface decal")
        XCTAssertLessThan(depth(x: w - 3, y: d * 59 / 100), Float(z - 15), "Side opening remained a surface decal")
    }

    func testCurbFalloutFallsBelowThePodiumAndStillSmolders() {
        for side in [false, true] {
            let podium = CityVoxelRuins.fallout(seed: 29, side: side, drop: 0, scale: 45).rasterize(stride: 2)
            let curb = CityVoxelRuins.fallout(seed: 29, side: side, drop: 18, scale: 45).rasterize(stride: 2)
            XCTAssertFalse(podium.pixels.contains { $0.alpha > 0 && $0.z < -1 })
            XCTAssertGreaterThan(curb.pixels.count { $0.alpha > 0 && $0.z < -1 }, 20)
            XCTAssertTrue(curb.pixels.contains { $0.alpha > 0 && $0.z > 9 })
            assertOnlyCoalsEmit(podium)
            assertOnlyCoalsEmit(curb)
        }
    }

    func testCivicRoofShapesAlsoLoseDepthAndStaleGaugesGoDark() {
        let busy = CityVoxelCivic.HallLook(state: .allocated, entrance: .open)
        let ruin = CityVoxelCivic.HallLook(state: .allocated, entrance: .open, ruin: .collapsed)
        let stale = CityVoxelCivic.SiloLook(state: .allocated, ruin: .abandoned)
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
            XCTAssertTrue(damaged.pixels.contains { $0.material == .metal })
            XCTAssertFalse(damaged.pixels.contains { $0.material == .glass })
            assertOnlyCoalsEmit(damaged)
            XCTAssertFalse(silo.pixels.contains { $0.emission > 0 }, "\(type) silo still emits with a stale memory reading")
        }
    }

    func testAllRuinTiersUseTheSameValidatedBerthAndDeployARepairCrew() throws {
        let scape = CityDioramaFixture.scape
        let placement = CityDioramaFixture.paths.placement
        let plot = try XCTUnwrap(scape.plots.first { placement.fleetSpots[$0.node.name] != nil })
        let spot = try XCTUnwrap(placement.fleetSpots[plot.node.name])
        let date = Date(timeIntervalSinceReferenceDate: 100)
        var vehicles = CityVehicleSystem()
        var truckID: String?
        for tier: RuinTier in [.quarantined, .abandoned, .collapsed] {
            let damaged = vehicles.frame(scape: scape, placement: placement, date: date, reduceMotion: true,
                                         riverTempo: 1, ruinTiers: [plot.id: tier])
            let truck = try XCTUnwrap(damaged.commuteByPlotID[plot.id]?.first)
            if let truckID { XCTAssertEqual(truck.id, truckID) }
            truckID = truck.id
            XCTAssertEqual(truck.roadStyle, .serviceTruck)
            XCTAssertTrue(truck.parked)
            XCTAssertEqual(truck.worldPosition, spot.center)
            XCTAssertEqual(truck.groundFootprint, spot.footprint)
            XCTAssertEqual(damaged.repairDeployments, [plot.id: spot.walkAccess])
        }
        let restored = vehicles.frame(scape: scape, placement: placement, date: date, reduceMotion: true,
                                      riverTempo: 1)
        XCTAssertNil(restored.commuteByPlotID[plot.id])
        XCTAssertTrue(restored.repairDeployments.isEmpty)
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
        func footprint(time: TimeInterval, reduceMotion: Bool, tier: RuinTier = .collapsed) throws -> [Bool] {
            let renderer = CityRenderer(scape: CityDioramaFixture.scape, staticPaths: CityDioramaFixture.paths,
                                        reduceMotion: reduceMotion)
            let view = Canvas { context, _ in
                renderer.drawRuinAsh(context: &context, at: CGPoint(x: 25, y: 75), seed: 27,
                                     sample: sample, time: time, wind: 0.2, tier: tier)
            }.frame(width: 80, height: 80)
            let imageRenderer = ImageRenderer(content: view)
            imageRenderer.scale = 1
            let image = try XCTUnwrap(imageRenderer.cgImage)
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            var rgba = [UInt8](repeating: 0, count: image.width * image.height * 4)
            try rgba.withUnsafeMutableBytes { bytes in
                let context = try XCTUnwrap(CGContext(
                    data: bytes.baseAddress, width: image.width, height: image.height,
                    bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
                    bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
                ))
                context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            // SwiftUI can dither RGB between renders. Alpha coverage measures
            // where the smoke actually went, independent of color quantization.
            return stride(from: 3, to: rgba.count, by: 4).map { rgba[$0] > 12 }
        }
        func changed(_ a: [Bool], _ b: [Bool]) -> Int {
            XCTAssertEqual(a.count, b.count)
            return zip(a, b).count { $0.0 != $0.1 }
        }
        let pinned = try footprint(time: 0, reduceMotion: true)
        let warning = try footprint(time: 0, reduceMotion: true, tier: .quarantined)
        XCTAssertGreaterThan(pinned.count { $0 }, warning.count { $0 } * 3)
        XCTAssertLessThanOrEqual(changed(pinned, try footprint(time: 1.14, reduceMotion: true)), 5)
        XCTAssertGreaterThan(changed(pinned, try footprint(time: 1.14, reduceMotion: false)), 20)
    }

    private func assertOnlyCoalsEmit(_ raster: CityVoxelBuffer, file: StaticString = #filePath, line: UInt = #line) {
        let glowing = raster.pixels.filter { $0.alpha > 0 && $0.emission > 0 }
        XCTAssertFalse(glowing.isEmpty, "Coals are missing at overview stride", file: file, line: line)
        XCTAssertTrue(glowing.allSatisfy { $0.color == CityVoxelRuins.ember || $0.color == CityVoxelRuins.emberCore },
                      "Stale operational lights lit the ruin", file: file, line: line)
    }

    private func texel(_ buffer: CityVoxelBuffer, x: Int, y: Int) -> CityVoxelPixel? {
        let u = x + Int(buffer.anchor.x), v = y + Int(buffer.anchor.y)
        guard (0..<buffer.width).contains(u), (0..<buffer.height).contains(v) else { return nil }
        return buffer.pixels[v * buffer.width + u]
    }
}
