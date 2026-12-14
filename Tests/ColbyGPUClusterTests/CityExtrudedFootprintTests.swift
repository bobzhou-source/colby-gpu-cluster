import CoreGraphics
import XCTest
@testable import ColbyGPUCluster

final class CityVoxelVolumeGeometryTests: XCTestCase {
    func testTurnedRaisedSolidBoundsContainAllEightProjectedCorners() {
        var stack = CityVoxelStack()
        stack.box(-3, -1, 2, 9, 6, 7, 0xB98344)
        let base = CGPoint(x: 15, y: 9)
        let altitude: CGFloat = 4
        let scale: CGFloat = 2
        let unit = scale / CityVoxelStack.groundTexelsPerWorldUnit
        let angle = 1
        let bounds = stack.projectedBounds(at: IsoProjection.project(base.x, base.y, altitude), angle: angle, scale: scale)
        let box = stack.worldBox(at: base, z: altitude, angle: angle, scale: scale)
        let radians = CGFloat.pi / 8
        let c = cos(radians), s = sin(radians)
        var projected = CGRect.null
        for x: CGFloat in [-3, 6] {
            for y: CGFloat in [-1, 5] {
                let wx = base.x + (x * c - y * s) * unit
                let wy = base.y + (x * s + y * c) * unit
                for z: CGFloat in [2, 9] {
                    let wz = altitude + z * unit
                    XCTAssertTrue(box.footprint.insetBy(dx: -1e-6, dy: -1e-6).contains(CGPoint(x: wx, y: wy)))
                    XCTAssertGreaterThanOrEqual(wz, box.minZ - 1e-6)
                    XCTAssertLessThanOrEqual(wz, box.maxZ + 1e-6)
                    let point = IsoProjection.project(wx, wy, wz)
                    projected = projected.union(CGRect(origin: point, size: .zero))
                }
            }
        }
        let pixel = unit * IsoProjection.s
        XCTAssertTrue(bounds.insetBy(dx: -1e-6, dy: -1e-6).contains(projected))
        XCTAssertLessThanOrEqual(bounds.width - projected.width, 2 * pixel + 1e-6)
        XCTAssertLessThanOrEqual(bounds.height - projected.height, 2 * pixel + 1e-6)
    }

    func testOpaqueVoxelRendersOnlyTheTwoViewerFacingSidesAndTheTop() {
        var stack = CityVoxelStack()
        stack.box(2, 3, 1, 14, 16, 11, 0x8D653C)
        for turn in [0, 4, 8, 12] {
            let image = stack.rasterize(angle: turn)
            let visible = Set(image.pixels.lazy.filter { $0.alpha > 0 }.map(\.normal))
            XCTAssertEqual(visible, [SIMD3<Float>(1, 0, 0), SIMD3<Float>(0, 1, 0), SIMD3<Float>(0, 0, 1)])
        }
    }

    func testClippedCornersDoNotFillTheBoundingRectangle() throws {
        var stack = CityVoxelStack()
        stack.box(-12, -8, 2, 24, 16, 8, 0x66406E)
        stack.box(-8, -12, 2, 16, 24, 8, 0x66406E)
        let image = stack.rasterize()
        func sample(topAt x: CGFloat, _ y: CGFloat) -> CityVoxelPixel? {
            let px = Int(floor(x - y + image.anchor.x))
            let py = Int(floor((x + y) * IsoProjection.fy / IsoProjection.s
                               - 10 * IsoProjection.fz / IsoProjection.s + image.anchor.y))
            guard (0..<image.width).contains(px), (0..<image.height).contains(py) else { return nil }
            return image.pixels[py * image.width + px]
        }

        let top = try XCTUnwrap(sample(topAt: 0, 0))
        XCTAssertGreaterThan(top.alpha, 0)
        XCTAssertEqual(top.z, 10, accuracy: 1e-6)
        // A rear clipped corner projects above the top face of the cross.
        XCTAssertEqual(sample(topAt: -11, -9)?.alpha ?? 0, 0)
    }
}

struct VoxelSurfaceSample {
    let x: Double
    let y: Double
    let z: Double
    let pixel: CityVoxelPixel

    var color: UInt32 { pixel.color }
    var material: CityVoxelMaterial { pixel.material }
    var emission: UInt8 { pixel.emission }
}

/// Reconstruct the visible surface in the raster's world-aligned model axes.
func surfaceSamples(_ image: CityVoxelBuffer) -> [VoxelSurfaceSample] {
    let pitch = Double(image.stride)
    let yScale = Double(IsoProjection.fy / IsoProjection.s)
    let zScale = Double(IsoProjection.fz / IsoProjection.s)
    return image.pixels.enumerated().compactMap { index, pixel in
        guard pixel.alpha > 0 else { return nil }
        let z = Double(pixel.z) * pitch
        let difference = (Double(index % image.width) + 0.5 - Double(image.anchor.x)) * pitch
        let projectedY = (Double(index / image.width) + 0.5 - Double(image.anchor.y)) * pitch
        let sum = (projectedY + z * zScale) / yScale
        return VoxelSurfaceSample(x: (sum + difference) / 2, y: (sum - difference) / 2, z: z, pixel: pixel)
    }
}

func span(_ values: [Double]) -> Double {
    (values.max() ?? 0) - (values.min() ?? 0)
}
