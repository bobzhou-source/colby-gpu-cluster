import CoreGraphics
import XCTest
@testable import ColbyGPUCluster

final class CityVoxelBalloonGeometryTests: XCTestCase {
    func testCanvasBulgesAboveAndBelowTheEquator() {
        let canvas = balloonSamples().filter { $0.material == .matte && $0.z >= 54 }
        let mouthZ = 54.0, equatorZ = 162.0, crownZ = 234.0
        let mouth = width(canvas, at: mouthZ)
        let equator = width(canvas, at: equatorZ)
        let crown = width(canvas, at: crownZ)

        XCTAssertGreaterThan(mouth, 0)
        XCTAssertGreaterThan(crown, 0)
        XCTAssertLessThan(mouth, equator / 2)
        XCTAssertLessThan(crown, equator / 3)
        for (z, tipZ, tipWidth) in [(110.0, mouthZ, mouth), (197.0, crownZ, crown)] {
            let fraction = (z - tipZ) / (equatorZ - tipZ)
            let chord = tipWidth + fraction * (equator - tipWidth)
            XCTAssertGreaterThan(width(canvas, at: z), chord, "Canvas must bulge beyond the cone at z=\(z)")
        }
    }

    func testEnvelopeOccupiesThreeDimensionalWorldSpace() {
        let canvas = balloonSamples().filter { $0.material == .matte && (157...167).contains($0.z) }
        XCTAssertGreaterThan(span(canvas.map(\.x)), 90)
        XCTAssertGreaterThan(span(canvas.map(\.y)), 90)
        XCTAssertGreaterThan(span(canvas.map { $0.x + $0.y }), 40,
                             "The sail must curve out of its silhouette plane at the equator")
    }

    func testBasketIsAProportionallySmallSuspendedLoad() throws {
        let samples = balloonSamples()
        let basket = samples.filter { $0.material == .wood }
        let canvas = samples.filter { $0.material == .matte && $0.z >= 54 }
        let basketRim = try XCTUnwrap(basket.map(\.z).max())
        let mouth = try XCTUnwrap(canvas.map(\.z).min())
        let burner = try XCTUnwrap(samples.first { $0.emission >= 205 && $0.material == .matte })

        XCTAssertLessThan(basketRim, burner.z)
        XCTAssertLessThan(burner.z, mouth)
        XCTAssertLessThan(span(basket.map { $0.x - $0.y }), width(canvas, at: 162) / 3)
    }

    func testWorldPlacementPreservesVolumeAndCoversTheProjectedSail() {
        let first = CityVoxelAerial.balloonBox(x: 0, y: 0, altitude: 30, frame: 0)
        let second = CityVoxelAerial.balloonBox(x: 10, y: 20, altitude: 37, frame: 0)
        XCTAssertEqual(second.minX - first.minX, 10, accuracy: 1e-6)
        XCTAssertEqual(second.maxX - first.maxX, 10, accuracy: 1e-6)
        XCTAssertEqual(second.minY - first.minY, 20, accuracy: 1e-6)
        XCTAssertEqual(second.maxY - first.maxY, 20, accuracy: 1e-6)
        XCTAssertEqual(second.minZ - first.minZ, 7, accuracy: 1e-6)
        XCTAssertEqual(second.maxZ - first.maxZ, 7, accuracy: 1e-6)
        XCTAssertGreaterThan(first.footprint.width, 0)
        XCTAssertGreaterThan(first.footprint.height, 0)
        XCTAssertGreaterThan(first.maxZ - first.minZ, first.footprint.width)

        let scale = CityVoxelAerial.scale
        let anchor = IsoProjection.project(0, 0, 30)
        let projected = CityVoxelAerial.balloonProjectedBounds(at: anchor, frame: 0)
        let pixel = scale * IsoProjection.s / CityVoxelStack.groundTexelsPerWorldUnit
        XCTAssertTrue(first.projectedBounds.insetBy(dx: -pixel, dy: -pixel).contains(projected))

        let pixels = CityVoxelAerial.balloon(frame: 0).rasterize(stride: 2, modelScale: Float(scale))
        let repeatPixels = CityVoxelAerial.balloon(frame: 0).rasterize(stride: 2, modelScale: Float(scale))
        XCTAssertEqual(pixels.anchor, repeatPixels.anchor)
        XCTAssertEqual(pixels.width, repeatPixels.width)
        XCTAssertEqual(pixels.height, repeatPixels.height)
        XCTAssertTrue(zip(pixels.pixels, repeatPixels.pixels).allSatisfy { a, b in
            a.alpha == b.alpha && a.z == b.z && a.color == b.color && a.material == b.material
        })
    }

    private func balloonSamples() -> [VoxelSurfaceSample] {
        surfaceSamples(CityVoxelAerial.balloon(frame: 0).rasterize(stride: 2))
    }

    private func width(_ canvas: [VoxelSurfaceSample], at z: Double) -> Double {
        span(canvas.filter { abs($0.z - z) <= 4 }.map { $0.x - $0.y })
    }
}
