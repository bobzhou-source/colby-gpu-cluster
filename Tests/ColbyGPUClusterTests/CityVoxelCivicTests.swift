import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityVoxelCivicTests: XCTestCase {
    private let types: [CivicArchetype] = [.assembly, .workshop, .courtyard]
    private let texel = 1 / CityScale.groundTexelsPerWorldUnit

    func testHallStacksFillTheirFootprintUnionAndHeight() {
        for type in types {
            let union = CityVoxelCivic.hallFootprint(type)
            for look in [CityVoxelCivic.HallLook(state: .allocated, lit: 4, entrance: .lit),
                         CityVoxelCivic.HallLook(state: .drained, lit: 0, entrance: .shut),
                         CityVoxelCivic.HallLook(state: .free, lit: 0, entrance: .open)] {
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
            let stack = CityVoxelCivic.silo(type, look: CityVoxelCivic.SiloLook(state: .allocated, memory: 3, lantern: 8))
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

    func testGlazingGlowGrowsWithLoadAndGaugeWithMemory() {
        for type in types {
            let glow = [0, 2, 4].map { lit in
                emissivePixels(CityVoxelCivic.hall(type, look: .init(state: lit == 0 ? .free : .allocated,
                                                                       lit: lit, entrance: .shut)))
            }
            XCTAssertEqual(glow[0], 0, "\(type) idle hall is dark")
            XCTAssertLessThan(glow[0], glow[1], "\(type)")
            XCTAssertLessThan(glow[1], glow[2], "\(type)")
            let gauge = [0, 2, 4].map { memory in
                emissivePixels(CityVoxelCivic.silo(type, look: .init(state: .free, memory: memory, lantern: 0)))
            }
            XCTAssertEqual(gauge[0], 0, "\(type) empty gauge is dark")
            XCTAssertLessThan(gauge[0], gauge[1], "\(type)")
            XCTAssertLessThan(gauge[1], gauge[2], "\(type)")
        }
    }

    func testNoonGlassAndSiloGaugeDoNotEmitAndTwilightHasDistinctCacheEntries() {
        let day = CityWindowLight(darkness: CityPalette.sample(t: 0.50).night)
        let twilight = CityWindowLight(darkness: CityPalette.sample(t: 0.775).night)
        let night = CityWindowLight(darkness: CityPalette.sample(t: 0.96).night)
        for type in types {
            let halls = [day, twilight, night].map {
                CityVoxelCivic.HallLook(state: .allocated, lit: 4, entrance: .lit, windowLight: $0)
            }
            let silos = [day, twilight, night].map {
                CityVoxelCivic.SiloLook(state: .allocated, memory: 4, lantern: $0.bucket * 2, windowLight: $0)
            }
            func checkGlazing(_ models: [CityVoxelStack]) {
                let glass = models.map { $0.rasterize(stride: 2).pixels.filter { $0.alpha > 0 && $0.material == .glass } }
                XCTAssertTrue(glass[0].contains { ($0.color >> 16) < ($0.color & 255) }, "\(type) lost reflective glass")
                let energy = glass.map { $0.reduce(0) { $0 + Int($1.emission) } }
                XCTAssertEqual(energy[0], 0, "\(type) emits in daylight")
                XCTAssertLessThan(energy[0], energy[1], "\(type) stays dark at twilight")
                XCTAssertLessThan(energy[1], energy[2], "\(type) twilight is as bright as full night")
            }
            checkGlazing(halls.map { CityVoxelCivic.hall(type, look: $0) })
            checkGlazing(silos.map { CityVoxelCivic.silo(type, look: $0) })
            XCTAssertEqual(Set(halls.map { $0.key(type) }).count, 3)
            XCTAssertEqual(Set(silos.map { $0.key(type) }).count, 3)
            XCTAssertEqual(halls[0].key(type), CityVoxelCivic.HallLook(state: .allocated, lit: 1, entrance: .lit,
                                                                     windowLight: day).key(type))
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
                                           visible: visible, interactive: true)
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

    func testCitadelCrystalGlowsUseKeelGeometryWithinIslandDepth() throws {
        let scape = CityScape.build(snapshot: CityRenderHarness.civicSnapshot(date: Date(timeIntervalSince1970: 0)))
        let plot = try XCTUnwrap(scape.plots.first { $0.isCivic && $0.civicArchetype == .assembly })
        let density = CityVoxelProps.islandTexelsPerUnit
        let width = Int((plot.w * density).rounded()), depth = Int((plot.d * density).rounded())
        let variant = CityRenderer.byteHash(plot.id) & 7
        let bottom = -CityVoxelProps.islandDepth(for: plot)
        let model = CityVoxelProps.island(width: width, depth: depth, variant: variant, waterfall: true, era: .citadel)
        XCTAssertGreaterThanOrEqual(model.worldBottom * CityScale.islandScale, bottom - 0.0001)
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
