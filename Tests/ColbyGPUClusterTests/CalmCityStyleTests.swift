import AppKit
import SwiftUI
import XCTest
@testable import ColbyGPUCluster

final class CalmCityStyleTests: XCTestCase {
    func testRGBClampsEachRenderedChannelIndependently() throws {
        // A bounded conversion to .sRGB would hide out-of-range input.
        let color = try XCTUnwrap(NSColor(RGB(r: 300, g: -5, b: 128).color).usingColorSpace(.extendedSRGB))
        XCTAssertEqual(color.redComponent, 1, accuracy: 0.0001)
        XCTAssertEqual(color.greenComponent, 0, accuracy: 0.0001)
        XCTAssertEqual(color.blueComponent, 128 / 255.0, accuracy: 0.0001)
    }

    func testStatusColorsFollowCityModes() {
        XCTAssertEqual(CalmCityStyle.status(.lit), CalmCityStyle.coral)
        XCTAssertEqual(CalmCityStyle.status(.half), CalmCityStyle.marigold)
        XCTAssertEqual(CalmCityStyle.status(.vacant), CalmCityStyle.spruce)
        XCTAssertEqual(CalmCityStyle.status(.closed), CalmCityStyle.lavender)
    }

    func testPavilionBaseUsesFacadeDominantCreamMix() {
        let facade = RGB(r: 4, g: 84, b: 164)

        let base = CalmCityStyle.pavilionBase(facade: facade)
        XCTAssertEqual(base.r, CalmCityStyle.paper.r * 0.3 + 4 * 0.7, accuracy: 1e-9)
        XCTAssertEqual(base.g, CalmCityStyle.paper.g * 0.3 + 84 * 0.7, accuracy: 1e-9)
        XCTAssertEqual(base.b, CalmCityStyle.paper.b * 0.3 + 164 * 0.7, accuracy: 1e-9)
        // Facade dominance is the design contract: the candy hue must survive the cream wash.
        XCTAssertLessThan(abs(base.g - 84), abs(base.g - CalmCityStyle.paper.g))
    }
}
