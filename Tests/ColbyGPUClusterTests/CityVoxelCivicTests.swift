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

    private func emissivePixels(_ stack: CityVoxelStack) -> Int {
        stack.rasterize().pixels.reduce(0) { $0 + ($1.alpha > 0 && $1.emission > 0 ? 1 : 0) }
    }
}
