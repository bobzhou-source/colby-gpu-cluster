import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityVoxelCivicTests: XCTestCase {
    private let types: [CivicArchetype] = [.assembly, .workshop, .courtyard]
    private let texel = 1 / CityScale.groundTexelsPerWorldUnit

    func testHallStacksFillTheirFootprintUnionAndHeight() {
        for type in types {
            let union = CityVoxelCivic.hallFootprint(type)
            for look in [CityVoxelCivic.HallLook(state: .allocated, entrance: .open),
                         CityVoxelCivic.HallLook(state: .drained, entrance: .shut),
                         CityVoxelCivic.HallLook(state: .free, entrance: .open)] {
                let stack = CityVoxelCivic.hall(type, look: look)
                XCTAssertFalse(stack.isEmpty, "\(type)")
                let extent = stack.worldExtent
                XCTAssertEqual(extent.halfX * 2, union.width, accuracy: texel, "\(type) width")
                XCTAssertEqual(extent.halfY * 2, union.height, accuracy: texel, "\(type) depth")
                XCTAssertEqual(extent.height, type.maxHeight, accuracy: texel, "\(type) height")
                XCTAssertEqual(stack.worldBottom, 0, "\(type) stands on the plinth")
            }
        }
    }

    func testSiloStackFillsItsFootprintAndRoofHeight() {
        for type in types {
            let stack = CityVoxelCivic.silo(type, look: CityVoxelCivic.SiloLook(state: .allocated))
            XCTAssertFalse(stack.isEmpty)
            let extent = stack.worldExtent
            XCTAssertEqual(extent.halfX * 2, type.silo.w, accuracy: texel, "\(type) silo width")
            XCTAssertEqual(extent.halfY * 2, type.silo.d, accuracy: texel, "\(type) silo depth")
            XCTAssertEqual(extent.height, type.silo.roofH, accuracy: texel, "\(type) silo height")
        }
    }

    func testDoorsAdmitAPersonAndSitInsideTheirWall() {
        for type in types {
            for door in CityVoxelCivic.doors(type) {
                let mass = type.halls[door.mass]
                XCTAssertGreaterThanOrEqual(door.height, CityScale.minBuildingDoorHeightTexels, "\(type)")
                XCTAssertGreaterThan(CityScale.world(door.height), CityScale.humanHeight, "\(type)")
                XCTAssertGreaterThanOrEqual(door.width, CityScale.minBuildingDoorWidthTexels, "\(type)")
                let half = CityScale.world(door.width / 2 + 4)
                XCTAssertGreaterThanOrEqual(door.centerX - half, mass.x, "\(type) door inside its wall")
                XCTAssertLessThanOrEqual(door.centerX + half, mass.x + mass.w, "\(type) door inside its wall")
            }
        }
        let silo = CityVoxelCivic.siloDoor
        XCTAssertGreaterThanOrEqual(silo.height, CityScale.minBuildingDoorHeightTexels)
        XCTAssertGreaterThanOrEqual(silo.width, CityScale.minBuildingDoorWidthTexels)
    }

    func testOccupiedGlazingAndGaugeUseIndependentMasksOnFixedGeometry() throws {
        for type in types {
            let cores = type == .assembly ? 128 : type == .workshop ? 64 : 32
            let node = ClusterNode(name: "offices", gres: [], state: "ALLOCATED", status: .busy, stateLabel: "Running",
                                   jobs: [], cpu: SchedulerAllocation(total: cores, allocated: cores), kind: .cpu)
            let site = CityPlot(node: node, gpuIndex: 0, gpuCount: 0, x: 3, y: 7, w: 22,
                                d: 17, mode: .lit, buildings: [], hasCrane: false)
            let plan = CityVoxelCivic.plan(for: site, ruin: nil)
            XCTAssertEqual(plan.entrances.count, CityVoxelCivic.doors(type).count)
            XCTAssertEqual(plan.roofSockets.count, type.halls.count)
            XCTAssertEqual(plan.rooms.count, type == .assembly ? 9 : type == .workshop ? 7 : 5)
            XCTAssertEqual(plan.apertures.count, type == .assembly ? 11 : plan.rooms.count)
            XCTAssertTrue(CityVoxelCivic.plan(for: site, ruin: .quarantined).operationalRooms.isEmpty)
            let active = CityVoxelCivic.HallLook(state: .allocated, entrance: .open)
            let free = CityVoxelCivic.HallLook(state: .free, entrance: .open)
            XCTAssertEqual(active.key(type), free.key(type))
            XCTAssertEqual(active.silhouetteKey(type), free.silhouetteKey(type))
            let hall = CityVoxelCivic.hall(type, look: active)
            let silo = CityVoxelCivic.silo(type, look: .init(state: .allocated)).rasterize(stride: 2)
            // Look into the gap between sheds as well as at the street frontage.
            let windows = [0, 15].flatMap { angle in
                hall.rasterize(angle: angle, stride: 2).pixels.filter {
                    $0.emissionGroup > 0 && $0.emissionGroup < RoomEmissionMask.gauge
                }
            }
            XCTAssertEqual(Set(windows.map { Int($0.emissionGroup) - 1 }), Set(plan.rooms.indices))
            let tube = silo.pixels.filter { (RoomEmissionMask.gauge..<RoomEmissionMask.transom).contains($0.emissionGroup) }
            func energy(_ pixels: [CityVoxelPixel], count: Int, memory: Int, darkness: Double = 1) -> Int {
                let mask = RoomEmissionMask(plan: plan, occupied: Set(plan.rooms.prefix(count).map(\.id)), powered: true,
                                            light: .init(darkness: darkness), material: .init(memory: memory))
                return pixels.reduce(0) { $0 + Int(mask.emission(Int($1.emissionGroup), maximum: $1.emission)) }
            }
            for (pixels, isHall) in [(windows, true), (tube, false)] {
                let count = plan.rooms.count
                let empty = energy(pixels, count: isHall ? 0 : count, memory: isHall ? 4 : 0)
                let half = energy(pixels, count: count / 2, memory: 2)
                let full = energy(pixels, count: count, memory: 4)
                XCTAssertEqual(empty, 0)
                XCTAssertLessThan(empty, half)
                XCTAssertLessThan(half, full)
                let day = energy(pixels, count: count, memory: 4, darkness: 0)
                let dusk = energy(pixels, count: count, memory: 4, darkness: 0.5)
                XCTAssertEqual(day, 0)
                XCTAssertLessThan(day, dusk)
                XCTAssertLessThan(dusk, full)
                XCTAssertTrue(pixels.contains { ($0.color >> 16) < ($0.color & 255) })
            }
        }
    }

    func testCivicMassesClearTreesFountainAndRack() {
        let date = Date(timeIntervalSince1970: 1_788_998_400)
        for snapshot in [CityRenderHarness.colbySnapshot(date: date), CityRenderHarness.civicSnapshot(date: date)] {
            let civic = CityScape.build(snapshot: snapshot).sortedPlots.filter(\.isCivic)
            XCTAssertFalse(civic.isEmpty)
            for plot in civic {
                XCTAssertEqual(CityVoxelCivic.placementViolations(for: plot), [])
            }
        }
    }

    func testIslandFoundationAndCourtyardOccupantsInterleaveInWorldDepth() throws {
        let date = Date(timeIntervalSince1970: 1_788_998_400)
        let scape = CityScape.build(snapshot: CityRenderHarness.civicSnapshot(date: date))
        let renderer = CityRenderer(scape: scape, staticPaths: CitySceneStaticPaths(scape: scape), reduceMotion: true)
        let sample = CityPalette.sample(t: 0.5)
        let light = CityLighting.sample(palette: sample)
        let caster = renderer.shadowPainter(light)
        let wind = CityRenderer.TreeWind(date: date, speed: 1)
        let visible = CGRect(x: -10_000, y: -10_000, width: 20_000, height: 20_000)
        let court = try XCTUnwrap(scape.plots.first { $0.isCivic && $0.civicArchetype == .courtyard })
        let shop = try XCTUnwrap(scape.plots.first { $0.isCivic && $0.civicArchetype == .workshop })
        var queue = CityLiveQueue()
        for plot in [court, shop] {
            renderer.enqueueVoxelCivicPlot(queue: &queue, plot: plot, sample: sample, caster: caster,
                                           lighting: light, band: .street, wind: wind, cpuLoad: 0.5,
                                           visible: visible, hitSink: CitySceneHitSink())
        }
        let items = queue.sortedItems()
        let courtID = "island.\(court.id)", shopID = "island.\(shop.id)"
        let island = try XCTUnwrap(items.firstIndex { $0.id == courtID })
        let back = try XCTUnwrap(items.firstIndex { $0.id == "\(courtID).hall.0" })
        let fountain = try XCTUnwrap(items.firstIndex { $0.id == "\(courtID).fountain" })
        let nearWing = try XCTUnwrap(items.firstIndex { $0.id == "\(courtID).hall.2" })
        XCTAssertLessThan(island, back)
        XCTAssertLessThan(back, fountain)
        XCTAssertLessThan(fountain, nearWing)
        let occupants = items.filter { $0.id.hasPrefix("\(courtID).") }
        XCTAssertEqual(occupants.filter { $0.id.contains(".tree.") }.count, court.trees.count)
        for piece in occupants {
            XCTAssertEqual(piece.box.minZ, items[island].box.maxZ, accuracy: 0.0001)
        }
        let rack = try XCTUnwrap(items.firstIndex { $0.id == "\(shopID).rack" })
        let silo = try XCTUnwrap(items.firstIndex { $0.id == "\(shopID).silo" })
        XCTAssertLessThan(rack, silo)
    }

    func testCitadelCrystalGlowsStayWithinFracturedIslandDepth() throws {
        let scape = CityScape.build(snapshot: CityRenderHarness.civicSnapshot(date: Date(timeIntervalSince1970: 0)))
        let plot = try XCTUnwrap(scape.plots.first { $0.isCivic && $0.civicArchetype == .assembly })
        let density = CityVoxelProps.islandTexelsPerUnit
        let width = Int((plot.w * density).rounded()), depth = Int((plot.d * density).rounded())
        let variant = CityRenderer.byteHash(plot.id) & 7
        let site = LandingSite(plot: plot)
        let model = CityVoxelProps.floatingIsland(width: width, depth: depth, variant: variant, waterfall: true, era: .citadel)
        let bottom = model.worldBottom * CityScale.islandScale
        let active = site.pose(powered: true)
        XCTAssertEqual(active.deckZ + bottom, active.undersideZ, accuracy: 0.0001)
        let grounded = CityVoxelProps.settledIsland(width: width, depth: depth, variant: variant, archetype: .assembly)
        let settled = site.pose(powered: false)
        XCTAssertEqual(settled.deckZ + grounded.worldBottom * CityScale.islandScale, site.bedrockContactZ, accuracy: 0.0001)
        XCTAssertGreaterThan(grounded.worldBottom * CityScale.islandScale, bottom / 3)
        XCTAssertEqual(emissivePixels(grounded), 0)
        XCTAssertGreaterThan(emissivePixels(model), 0)
        var idle: [SIMD3<Int>] = [], citadel: [SIMD3<Int>] = []
        CityVoxelProps.forEachIslandCrystal(width: width, depth: depth, variant: variant, waterfall: true, era: .idle) {
            idle.append($0.glint)
        }
        CityVoxelProps.forEachIslandCrystal(width: width, depth: depth, variant: variant, waterfall: true, era: .citadel) {
            citadel.append($0.glint)
        }
        XCTAssertGreaterThan(citadel.count, idle.count)
        XCTAssertEqual(Set(citadel).count, citadel.count)
        for glow in citadel {
            XCTAssertGreaterThanOrEqual(CGFloat(glow.z) / density, bottom)
            XCTAssertLessThan(CGFloat(glow.z) / density, -1)
        }
        for glow in idle {
            XCTAssertTrue(citadel.contains { $0.x == glow.x && $0.y == glow.y && $0.z < glow.z })
        }
    }

    private func emissivePixels(_ stack: CityVoxelStack) -> Int {
        stack.rasterize().pixels.reduce(0) { $0 + ($1.alpha > 0 && $1.emission > 0 ? 1 : 0) }
    }
}
