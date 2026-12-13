import CoreFoundation
import CoreGraphics
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityDragonAndGroveTests: XCTestCase {
    func testScarletGroveRisesOutOfTheSameClearingAsTheDormantCaps() {
        let lush = CityVoxelFantasy.fairyRing(lush: true)
        let dormant = CityVoxelFantasy.fairyRing(lush: false)
        XCTAssertGreaterThan(lush.worldExtent.height, dormant.worldExtent.height * 2)
        XCTAssertEqual(lush.groundFootHalfExtent, dormant.groundFootHalfExtent)
        XCTAssertLessThanOrEqual(max(lush.worldExtent.halfX, lush.worldExtent.halfY), CityFantasySites.fairyHalf)

        func isScarlet(_ texel: CityVoxelPixel) -> Bool {
            let r = (texel.color >> 16) & 255, g = (texel.color >> 8) & 255
            return texel.alpha > 0 && r > 155 && r > 2 * g
        }
        XCTAssertTrue(lush.rasterize(stride: 3).pixels.contains(where: isScarlet))
        XCTAssertFalse(dormant.rasterize(stride: 3).pixels.contains(where: isScarlet))
    }

    func testSparseHeadroomStillBringsTheRightInsectsForTheTimeOfDay() {
        let day = CityFairyGroveFX.insectActivity(glow: 0.000001, night: 0)
        let twilight = CityFairyGroveFX.insectActivity(glow: 0.000001, night: 0.5)
        let night = CityFairyGroveFX.insectActivity(glow: 0.000001, night: 1)
        XCTAssertGreaterThan(day.butterflies, 0.4)
        XCTAssertEqual(day.fireflies, 0)
        XCTAssertGreaterThan(twilight.butterflies, 0.2)
        XCTAssertGreaterThan(twilight.fireflies, 0.2)
        XCTAssertEqual(night.butterflies, 0)
        XCTAssertGreaterThan(night.fireflies, 0.4)
        for darkness in [0.0, 0.5, 1.0] {
            let empty = CityFairyGroveFX.insectActivity(glow: 0, night: darkness)
            XCTAssertEqual(empty.butterflies, 0)
            XCTAssertEqual(empty.fireflies, 0)
        }
    }

    func testFlightBoundsHoldBothWingbeatsAndTheirDistinctGroundSilhouettes() throws {
        let dragon = CityFantasyFrame.Dragon(x: 4, y: -3, z: 18, heading: 0, wing: 0, opacity: 1)
        let lighting = CityLighting.sample(palette: CityPalette.sample(t: 0.58))
        let body = IsoProjection.project(dragon.x, dragon.y, dragon.z)
        let shadow = CityDragonScene.shadowProjection(dragon, lighting: lighting)
        let stride = 6
        let scale = CityFantasyFX.texel * CityVoxelFantasy.dragonScale * CGFloat(stride)

        func rect(at origin: CGPoint, anchor: CGPoint, width: Int, height: Int) -> CGRect {
            CGRect(x: origin.x - anchor.x * scale, y: origin.y - anchor.y * scale,
                   width: CGFloat(width) * scale, height: CGFloat(height) * scale)
        }

        let up = CityVoxelFantasy.dragon(wing: CityVoxelFantasy.dragonWing(phase: 0.27))
        let down = CityVoxelFantasy.dragon(wing: CityVoxelFantasy.dragonWing(phase: 0.78))
        for angle in [0, 3, 11] {
            for pose in [up, down] {
                let sprite = pose.rasterize(angle: angle, stride: stride, modelScale: Float(CityVoxelFantasy.dragonScale))
                let mask = try XCTUnwrap(pose.shadow(lighting: lighting, angle: angle, stride: stride, layer: .opaqueCast))
                XCTAssertTrue(CityDragonScene.bounds(at: body, angle: angle).contains(
                    rect(at: body, anchor: sprite.anchor, width: sprite.width, height: sprite.height)))
                XCTAssertTrue(CityDragonScene.bounds(at: shadow.anchor, angle: angle, rise: shadow.rise).contains(
                    rect(at: shadow.anchor, anchor: mask.anchor, width: mask.image.width, height: mask.image.height)))
            }
        }
        let a = try XCTUnwrap(up.shadow(lighting: lighting, stride: stride, layer: .opaqueCast)?.image.dataProvider?.data)
        let b = try XCTUnwrap(down.shadow(lighting: lighting, stride: stride, layer: .opaqueCast)?.image.dataProvider?.data)
        XCTAssertFalse(CFEqual(a, b), "the sails must change the cast even at province stride")
    }
}
