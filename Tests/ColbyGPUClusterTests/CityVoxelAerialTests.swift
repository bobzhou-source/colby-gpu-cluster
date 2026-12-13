import XCTest
@testable import ColbyGPUCluster

final class CityVoxelAerialTests: XCTestCase {
    func testUFOHasWideMetalDiscAndRaisedGlassCanopy() {
        let hull = CityVoxelAerial.ufoHull().rasterize(stride: 2, modelScale: 2)
        let canopy = CityVoxelAerial.ufoCanopy().rasterize(stride: 2, modelScale: 2)

        // At a two-texel raster stride and scale 2, one output pixel maps
        // back to four ground texels. The plan diameter is roughly 12 units.
        XCTAssertTrue((150...175).contains(hull.width))
        XCTAssertTrue((95...118).contains(hull.height))
        XCTAssertGreaterThan(hull.width, hull.height)
        XCTAssertTrue(hull.pixels.contains { $0.alpha > 0 && $0.material == .metal })
        XCTAssertTrue(hull.pixels.contains { $0.alpha > 0 && $0.material == .metal && $0.emission >= 165 },
                      "the belly shows some of its emissive intake ring or hatch")
        XCTAssertTrue((55...67).contains(canopy.width))
        XCTAssertTrue(canopy.pixels.contains { $0.alpha > 0 && $0.material == .glass && $0.emission >= 170 })
        XCTAssertGreaterThan(canopy.anchor.y, 45, "glass crown rises well above the flight pivot")
    }

    func testUFORimBeaconsChangeEmissionWithoutMoving() {
        let first = CityVoxelAerial.ufoBeacons(frame: 0).rasterize(stride: 2, modelScale: 2)
        let second = CityVoxelAerial.ufoBeacons(frame: 1).rasterize(stride: 2, modelScale: 2)
        XCTAssertEqual(first.anchor, second.anchor)
        XCTAssertEqual(first.width, second.width)
        XCTAssertEqual(first.height, second.height)

        var pulsingColors: Set<UInt32> = []
        for (a, b) in zip(first.pixels, second.pixels) where a.alpha != 0 && a.emission != b.emission {
            XCTAssertEqual(a.color, b.color, "pulsing changes the light, not its socket")
            XCTAssertEqual(a.material, .glass)
            pulsingColors.insert(a.color)
        }
        XCTAssertEqual(pulsingColors.count, 2, "both cyan and amber beacons must pulse")
    }

    func testBalloonHasWideStripedCanvasOverNarrowWickerBasket() {
        let balloon = CityVoxelAerial.balloon(frame: 0).rasterize(stride: 2, modelScale: 2)
        XCTAssertTrue((88...100).contains(balloon.width))
        XCTAssertTrue((125...147).contains(balloon.height))
        XCTAssertTrue(balloon.pixels.contains { $0.alpha > 0 && $0.emission >= 200 }, "visible burner at the throat")

        var lastCanvasRow = 0
        var firstBasketRow = balloon.height
        var canvasColors: Set<UInt32> = []
        for (index, pixel) in balloon.pixels.enumerated() where pixel.alpha > 0 {
            if pixel.material == .wood {
                firstBasketRow = min(firstBasketRow, index / balloon.width)
            }
            if pixel.material == .matte && pixel.z > 27 {
                lastCanvasRow = max(lastCanvasRow, index / balloon.width)
                canvasColors.insert(pixel.color)
            }
        }
        XCTAssertGreaterThanOrEqual(canvasColors.count, 4)
        XCTAssertLessThan(firstBasketRow, balloon.height, "basket shows through the suspension gap")
        XCTAssertGreaterThan(firstBasketRow, lastCanvasRow, "basket hangs entirely below the canvas")
    }

    func testBeaconSpillOnlyReachesCityWhileSaucerIsLow() throws {
        let low = CityWorldDirector.UFOEvent(x: 3, y: 4, altitude: 16, beam: 0)
        let high = CityWorldDirector.UFOEvent(x: 3, y: 4, altitude: 22, beam: 0)
        let brightest = try XCTUnwrap(CityVoxelAerial.ufoBeaconLight(for: low, frame: 0))
        let dimmer = try XCTUnwrap(CityVoxelAerial.ufoBeaconLight(for: low, frame: 3))
        XCTAssertGreaterThan(brightest.intensity, dimmer.intensity)
        XCTAssertLessThan(brightest.position.z, brightest.radius, "glow can reach the ground below")
        XCTAssertNil(CityVoxelAerial.ufoBeaconLight(for: high, frame: 0))
    }
}
