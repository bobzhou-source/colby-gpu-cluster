import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityLightingTests: XCTestCase {
    func testNightKeepsAmbientAndLocalLightUnderTheMoon() {
        let lighting = CityLighting.sample(palette: CityPalette.sample(t: 0))

        XCTAssertGreaterThan(lighting.directionalIntensity, 0)
        XCTAssertEqual(lighting.shadowOpacity, 0)
        XCTAssertGreaterThan(lighting.contactOpacity, 0)
        XCTAssertGreaterThan(lighting.ambientIntensity, 0)
        XCTAssertGreaterThan(lighting.localLightIntensity, 0.9)
    }

    func testMiddayProducesShortBoundedShadowAndStrongRoofLight() {
        let lighting = CityLighting.sample(palette: CityPalette.sample(t: 0.5))

        XCTAssertGreaterThan(lighting.directionalIntensity, 0.9)
        XCTAssertGreaterThan(lighting.shadowLength, 8.5)
        XCTAssertEqual(lighting.shadowOpacity, 0.38, accuracy: 0.01)
        XCTAssertLessThan(lighting.shadowLength, 10)
        XCTAssertLessThanOrEqual(lighting.shadowLength, CityLighting.maximumShadowLength)
        XCTAssertGreaterThan(lighting.topIntensity, lighting.southwestIntensity)
        XCTAssertGreaterThan(lighting.topIntensity, lighting.southeastIntensity)
    }

    func testMorningAndAfternoonReverseShadowAndFacadeEmphasis() {
        let morning = CityLighting.sample(palette: CityPalette.sample(t: 0.34))
        let afternoon = CityLighting.sample(palette: CityPalette.sample(t: 0.73))

        let origin = IsoProjection.project(0, 0)
        let morningTip = IsoProjection.project(
            CGFloat(morning.shadowOffset.width),
            CGFloat(morning.shadowOffset.height)
        )
        let afternoonTip = IsoProjection.project(
            CGFloat(afternoon.shadowOffset.width),
            CGFloat(afternoon.shadowOffset.height)
        )
        XCTAssertLessThan(morningTip.x - origin.x, 0)
        XCTAssertGreaterThan(afternoonTip.x - origin.x, 0)
        XCTAssertLessThan(morningTip.y - origin.y, 0)
        XCTAssertLessThan(afternoonTip.y - origin.y, 0)
        XCTAssertGreaterThan(morning.southeastIntensity, morning.southwestIntensity)
        XCTAssertGreaterThan(afternoon.southwestIntensity, afternoon.southeastIntensity)
    }

    func testNearHorizonShadowIsBoundedAndFades() {
        let sunrise = CityLighting.sample(palette: CityPalette.sample(t: 0.251))
        let morning = CityLighting.sample(palette: CityPalette.sample(t: 0.34))

        XCTAssertLessThanOrEqual(sunrise.shadowLength, CityLighting.maximumShadowLength)
        XCTAssertLessThan(sunrise.shadowOpacity, morning.shadowOpacity)
    }

    func testGeometryKeyReusesSubthresholdDayCycleFrames() {
        let first = CityLighting.sample(palette: CityPalette.sample(t: 0.5000))
        let second = CityLighting.sample(palette: CityPalette.sample(t: 0.5001))

        XCTAssertEqual(first.geometryKey, second.geometryKey)
    }

    func testFacadeShadingTracksTheMovingSunWithoutReplacingMaterialHue() {
        let base = RGB(r: 190, g: 124, b: 112)
        let morningPalette = CityPalette.sample(t: 0.34)
        let afternoonPalette = CityPalette.sample(t: 0.66)
        let morning = CityPalette.faceColors(
            base: base,
            sample: morningPalette,
            lighting: CityLighting.sample(palette: morningPalette)
        )
        let afternoon = CityPalette.faceColors(
            base: base,
            sample: afternoonPalette,
            lighting: CityLighting.sample(palette: afternoonPalette)
        )

        XCTAssertGreaterThan(morning.right.r, morning.left.r)
        XCTAssertGreaterThan(afternoon.left.r, morning.left.r)
        XCTAssertGreaterThan(morning.top.r, morning.left.r)
        XCTAssertGreaterThan(afternoon.top.r, afternoon.right.r)
    }

    func testFullDayPrintedSkyAndLightingHaveContinuousValuesAndTangents() {
        func channels(_ time: Double) -> [Double] {
            let p = CityPalette.sample(t: time)
            let l = CityLighting.sample(palette: p)
            let point = CityRenderer.printedCelestialAnchor(arc: CityLighting.celestialPosition(palette: p))
            return [Double(point.x), Double(point.y), p.sunOpacity, p.moonOpacity,
                    p.skyTop.r / 255, p.skyHorizon.b / 255, p.diffuseLeft, p.diffuseRight,
                    p.dayAmount, l.shadowOpacity, l.altitude, l.screenSide, l.directionalIntensity,
                    l.southeastIntensity, l.southwestIntensity, l.topIntensity,
                    Double(l.shadowOffset.width) / 16, Double(l.shadowOffset.height) / 16]
        }
        // Include every minute and the exact crossings, not just clock hours.
        let h = 1e-7
        for t in (0...1440).map({ Double($0) / 1440 }) + [0.23, 0.27, 0.71, 0.73, 0.77, 0.79] {
            let before = channels(t - h), at = channels(t), after = channels(t + h)
            for i in at.indices {
                let left = (at[i] - before[i]) / h
                let right = (after[i] - at[i]) / h
                XCTAssertLessThan(abs(left), 80, "Jump at \(t), channel \(i)")
                XCTAssertEqual(left, right, accuracy: 0.002, "Cusp at \(t), channel \(i)")
            }
        }
        for t in [0.25, 0.75] {
            let p = CityPalette.sample(t: t)
            XCTAssertEqual(p.sunOpacity, 0.5, accuracy: 1e-10)
            XCTAssertEqual(p.moonOpacity, 0.5, accuracy: 1e-10)
        }
        XCTAssertEqual(CityPalette.sample(t: 0).sunOpacity, 0)
        XCTAssertEqual(CityPalette.sample(t: 0.5).moonOpacity, 0)
    }

    func testMoonTerminatorStaysOnTheSameSideAllNight() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: -18_000)!
        let midnight = Date(timeIntervalSince1970: 18_000)
        var phases = Set<Bool>()
        for day in 0..<31 {
            let date = midnight.addingTimeInterval(Double(day) * 86_400)
            let phase = CityLighting.waxing(at: date, calendar: calendar)
            phases.insert(phase)
            for hour in -6...6 {
                XCTAssertEqual(CityLighting.waxing(at: date.addingTimeInterval(Double(hour) * 3600),
                                                   calendar: calendar), phase)
            }
        }
        XCTAssertEqual(phases, [true, false])
    }

    func testCelestialBodiesFollowOpposingIsometricOrbits() {
        let sunrise = CityLighting.celestialPosition(palette: CityPalette.sample(t: 0.251))
        let noon = CityLighting.celestialPosition(palette: CityPalette.sample(t: 0.5))
        let sunset = CityLighting.celestialPosition(palette: CityPalette.sample(t: 0.749))
        let moonrise = CityLighting.celestialPosition(palette: CityPalette.sample(t: 0.751))
        let midnight = CityLighting.celestialPosition(palette: CityPalette.sample(t: 0))
        let moonset = CityLighting.celestialPosition(palette: CityPalette.sample(t: 0.249))

        XCTAssertGreaterThan(sunrise.x, noon.x)
        XCTAssertGreaterThan(noon.x, sunset.x)
        XCTAssertLessThan(noon.y, sunrise.y)
        XCTAssertLessThan(noon.y, sunset.y)
        XCTAssertLessThan(midnight.y, 0.25, "The moon must be visibly high at midnight")
        XCTAssertLessThan(moonrise.x, midnight.x)
        XCTAssertLessThan(midnight.x, moonset.x)
    }



    func testNoonShadowLeavesTheScreenVertical() {
        let noon = CityLighting.sample(palette: CityPalette.sample(t: 0.5))
        // Equal world x/y would cast straight up the screen, hidden behind
        // the building that casts it.
        XCTAssertGreaterThan(abs(noon.shadowOffset.width - noon.shadowOffset.height), 0.5)
    }

    func testCastShadowShowsBesideOrBehindItsCasterAllDay() {
        // A 10-unit tower's roof sits `fz * 10` above its foot. Its shadow
        // tip must clear the silhouette sideways or rise above the roof.
        let roof = -IsoProjection.fz * 10
        let origin = IsoProjection.project(0, 0)
        for (name, t) in [("dawn", 0.26), ("morning", 0.375), ("noon", 0.5),
                          ("afternoon", 0.625), ("dusk", 0.74), ("night", 0.0)] {
            let lighting = CityLighting.sample(palette: CityPalette.sample(t: t))
            let tip = IsoProjection.project(lighting.shadowOffset.width, lighting.shadowOffset.height)
            let dx = tip.x - origin.x, dy = tip.y - origin.y
            XCTAssertTrue(abs(dx) > 5 || dy < roof - 5, "\(name): shadow tip (\(dx), \(dy)) hides behind its caster")
        }
    }

    func testStormAttenuationIsSharedBySampleAndPixelSky() {
        for t in [0.0, 0.25, 0.3, 0.5, 0.7, 0.75, 0.9] {
            let palette = CityPalette.sample(t: t)
            let clear = CityLighting.sample(palette: palette)
            let storm = CityLighting.sample(palette: palette, storm: true)
            let sky = CityPixelLighting.Sky(sample: palette, storm: true)
            XCTAssertEqual(Double(sky.ambient), storm.ambientIntensity, accuracy: 1e-5, "t=\(t)")
            XCTAssertEqual(Double(sky.directional), storm.directionalIntensity, accuracy: 1e-5, "t=\(t)")
            XCTAssertEqual(sky.orbit, clear.orbit, "A storm dims the source, not its direction at t=\(t)")
            XCTAssertEqual(storm.ambientIntensity, clear.ambientIntensity * CityLighting.stormAmbient, accuracy: 1e-9)
            XCTAssertLessThan(storm.topIntensity, clear.topIntensity, "t=\(t)")
            XCTAssertGreaterThanOrEqual(storm.shadowOpacity, 0, "t=\(t)")
            XCTAssertLessThanOrEqual(storm.shadowOpacity, 0.03, "t=\(t)")
            XCTAssertEqual(storm.contactOpacity, 0.18, accuracy: 1e-9, "t=\(t)")
            XCTAssertEqual(storm.directionalIntensity, clear.directionalIntensity * 0.22, accuracy: 1e-9, "t=\(t)")
        }
        let noon = CityLighting.sample(palette: CityPalette.sample(t: 0.5), storm: true)
        XCTAssertGreaterThan(noon.contactOpacity, noon.shadowOpacity * 6)
    }

    func testPodiumBlocksLowRoadBeamsAndLetsHighLampsClearTheLip() {
        let slab = Float(CityScale.plotSlabHeightTexels)
        func transmission(at height: Float, beam: Bool = true) -> Float {
            CityPixelLighting.podiumTransmission(sourceZ: height, slabZ: slab, beam: beam)
        }

        let beamAtLip = transmission(at: slab)
        XCTAssertLessThan(beamAtLip, 0.1)
        XCTAssertLessThan(beamAtLip, transmission(at: slab, beam: false))
        XCTAssertEqual(transmission(at: slab - 0.01), transmission(at: slab + 0.01), accuracy: 0.001)
        XCTAssertGreaterThan(transmission(at: slab * 2), beamAtLip)
        XCTAssertLessThan(transmission(at: slab * 2), 0.5)
        XCTAssertEqual(transmission(at: slab * 4), 1, accuracy: 0.001)
    }

    func testPoolFalloffDithersGentlyAndRollsOffBrightCores() {
        let strength: Float = 0.29
        let tile = (0..<4).map { CityPixelLighting.poolAlpha(strength, x: $0 % 2, y: $0 / 2) }
        XCTAssertGreaterThan(Set(tile).count, 1)
        XCTAssertLessThanOrEqual(Int(tile.max()!) - Int(tile.min()!), 5)
        let average = tile.reduce(0) { $0 + Double($1) } / 4
        XCTAssertEqual(average, Double(strength) * 255, accuracy: 1.5)
        for x in 0..<2 {
            for y in 0..<2 {
                XCTAssertEqual(CityPixelLighting.poolAlpha(0, x: x, y: y), 0)
                XCTAssertLessThanOrEqual(CityPixelLighting.poolAlpha(0.01, x: x, y: y), 4)
            }
        }
        let medium = CityPixelLighting.poolOpacity(0.7)
        let bright = CityPixelLighting.poolOpacity(1.5)
        XCTAssertGreaterThan(bright, medium)
        XCTAssertLessThan(bright, 0.88)
        XCTAssertLessThan(bright - medium, 0.2)
    }

    func testProvinceNightKeepsStreetLampsLit() throws {
        let scape = CityDioramaFixture.scape
        let paths = CityDioramaFixture.paths
        XCTAssertFalse(scape.lamps.isEmpty)
        let content = CityBaseLayerPolicy.contentBounds(staticPaths: paths)
        let scale: CGFloat = 0.4
        let camera = CityCamera(scale: scale, translation: CGSize(width: -content.minX * scale, height: -content.minY * scale))
        let size = CGSize(width: content.width * scale, height: content.height * scale)
        XCTAssertEqual(ZoomBand(scale: scale), .province)
        let date = Date(timeIntervalSince1970: 1_765_400_000)
        let frame = CityWorldSimulation().frame(scape: scape, staticPaths: paths, date: date, band: .province, reduceMotion: true)
        let plan = CityRenderPlan(scape: scape, staticPaths: paths, camera: camera, size: size, band: .province)
        let renderer = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: true)
        let field = CityVoxelFrame(sample: CityPalette.sample(t: 0), frame: frame,
                                   time: 0, flash: 0, cameraScale: scale, interacting: false)
        renderer.gatherLights(into: field, plan: plan, band: .province, chasm: renderer.worksChasmBounds(), frame: frame, date: date)
        let litLamps = scape.lamps.filter { lamp in
            field.lights(at: IsoProjection.project(lamp.0, lamp.1)).contains { $0.color == 0xffad51 }
        }
        XCTAssertGreaterThan(litLamps.count, scape.lamps.count / 4, "street lamps must stay lit on the full-map view at night")
    }
}
