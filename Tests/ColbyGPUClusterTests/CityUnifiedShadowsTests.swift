import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityUnifiedShadowsTests: XCTestCase {
    func testMoonAndSunCastOppositeThePixelLightAcrossBothHorizons() {
        for t in [0.76, 0.90, 0.05, 0.23, 0.25, 0.32, 0.5, 0.69, 0.75] {
            let sample = CityPalette.sample(t: t)
            let sky = CityPixelLighting.Sky(sample: sample, storm: false).orbit
            let light = CityLighting.sample(palette: sample)
            let ray = light.displacement(height: 20)
            XCTAssertGreaterThan(light.shadowOpacity, 0)
            XCTAssertGreaterThan(light.directionalIntensity, 0)
            XCTAssertLessThanOrEqual(hypot(ray.width, ray.height), 32.00001)
            XCTAssertLessThan(ray.width * CGFloat(sky.x) + ray.height * CGFloat(sky.y), 0)
            XCTAssertEqual(ray.width * CGFloat(sky.y), ray.height * CGFloat(sky.x), accuracy: 0.00001)
            let storm = CityLighting.sample(palette: sample, storm: true)
            XCTAssertLessThan(storm.shadowOpacity, light.shadowOpacity)
            XCTAssertGreaterThanOrEqual(storm.contactOpacity, 0.16)
            XCTAssertNotEqual(storm.geometryKey, light.geometryKey)
        }
        for t in [0.25, 0.75] {
            let a = CityLighting.sample(palette: CityPalette.sample(t: t - 0.00001))
            let b = CityLighting.sample(palette: CityPalette.sample(t: t + 0.00001))
            XCTAssertEqual(a.shadowOpacity, b.shadowOpacity, accuracy: 0.001)
            XCTAssertEqual(a.shadowOffset.width, b.shadowOffset.width, accuracy: 0.01)
            XCTAssertEqual(a.shadowOffset.height, b.shadowOffset.height, accuracy: 0.01)
        }
    }

    private func coverage(_ image: CGImage) -> [UInt8] {
        let data = image.dataProvider!.data! as Data
        return stride(from: 3, to: data.count, by: 4).compactMap { data[$0] == 0 ? nil : data[$0] }
    }

    func testContactAloneShrinksAndFadesAsFeetLift() throws {
        var light = CityLighting.sample(palette: CityPalette.sample(t: 0.5))
        let key = light.geometryKey
        light.shadowOpacity = 0
        XCTAssertNotEqual(key, light.geometryKey)
        var stack = CityVoxelStack(baseZ: 25)
        stack.box(-10, -12, 25, 20, 24, 40, 0xFFFFFF)
        stack.box(-10, -12, 25, 20, 24, 10, 0xFFFFFF)
        let ground = coverage(try XCTUnwrap(stack.shadow(lighting: light)).image)
        let hop = coverage(try XCTUnwrap(stack.shadow(lighting: light, elevation: 12)).image)
        XCTAssertEqual(Set(ground), [UInt8((light.contactOpacity * 255).rounded())])
        XCTAssertGreaterThan(ground.count, hop.count)
        XCTAssertGreaterThan(try XCTUnwrap(ground.first), try XCTUnwrap(hop.first))
        XCTAssertNil(stack.shadow(lighting: light, elevation: 26))
    }

    func testCreasesUseNativeTexelsAndPlinthHasItsOwnDatum() {
        var model = CityVoxelStack(baseZ: 25)
        model.box(-48, -48, 25, 96, 96, 24, 0xFFFFFF)
        model.box(-24, -24, 49, 48, 48, 4, 0xCCCCCC)
        for stride in [1, 3, 6] {
            let pixels = model.rasterize(stride: stride).pixels
            let ledge = pixels.filter { $0.alpha > 0 && $0.normal.z == 1 && abs($0.z * Float(stride) - 49) < 0.01 }
            XCTAssertTrue(ledge.contains { $0.ao >= 42 && $0.rim == 0 }, "stride \(stride)")
            XCTAssertTrue(ledge.contains { $0.ao == 0 })
            if stride == 1 {
                XCTAssertTrue(pixels.contains { $0.alpha > 0 && $0.z < 27 && $0.normal.z == 0 && $0.ao >= 24 })
            }
        }
    }

    func testCampAndServicePropsCastAndGroundAtNight() throws {
        let moon = CityLighting.sample(palette: CityPalette.sample(t: 0.9))
        let models = [CityVoxelProps.campHearth(), CityVoxelProps.campTent(index: 0),
                      CityVoxelProps.campBench(index: 0), CityVoxelProps.campBedroll(),
                      CityVoxelProps.loadingPallet(), CityVoxelProps.serverRack()]
        for (index, model) in models.enumerated() {
            let shadow = try XCTUnwrap(model.shadow(lighting: moon, angle: 3))
            let alpha = coverage(shadow.image)
            XCTAssertTrue(alpha.contains(UInt8((moon.shadowOpacity * 255).rounded())), "cast \(index)")
            XCTAssertGreaterThan(try XCTUnwrap(alpha.max()), UInt8((moon.shadowOpacity * 255).rounded()), "sole \(index)")
        }

        // The two-texel thermos' cast can sit entirely inside its sole.
        let thermos = try XCTUnwrap(CityVoxelProps.campThermos().shadow(lighting: moon, angle: 3))
        XCTAssertGreaterThan(try XCTUnwrap(coverage(thermos.image).max()), UInt8((moon.shadowOpacity * 255).rounded()))
    }

    func testIslandDropTracksBobbingAndLightButFreezesWithReducedMotion() throws {
        let date = Date(timeIntervalSince1970: 1_788_998_400)
        let scape = CityScape.build(snapshot: CityRenderHarness.civicSnapshot(date: date))
        let paths = CitySceneStaticPaths(scape: scape)
        let renderer = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: false)
        let plot = try XCTUnwrap(scape.plots.first { $0.isCivic })
        let moon = CityLighting.sample(palette: CityPalette.sample(t: 0.94))
        let sun = CityLighting.sample(palette: CityPalette.sample(t: 0.37))
        let start = renderer.islandShadow(for: plot, time: 0, lighting: moon)
        let end = renderer.islandShadow(for: plot, time: 2, lighting: moon)
        let lift = renderer.liveCivicIslandFloatZ(for: plot, time: 2) - renderer.liveCivicIslandFloatZ(for: plot, time: 0)
        let delta = moon.displacement(height: lift)
        XCTAssertNotEqual(start.midX, end.midX)
        XCTAssertEqual(end.midX - start.midX, (delta.width - delta.height) * IsoProjection.s, accuracy: 0.00001)
        XCTAssertNotEqual(start.midX, renderer.islandShadow(for: plot, time: 0, lighting: sun).midX)
        let still = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: true)
        XCTAssertEqual(still.islandShadow(for: plot, time: 0, lighting: moon),
                       still.islandShadow(for: plot, time: 2, lighting: moon))
    }

    func testPodiumPointLightLookupReturnsLocalCoordinates() throws {
        let scape = CityDioramaFixture.scape, paths = CityDioramaFixture.paths
        let frame = CityWorldSimulation().frame(scape: scape, staticPaths: paths,
                                                date: Date(timeIntervalSince1970: 1_700_000_000),
                                                band: .street, reduceMotion: false)
        let field = CityVoxelFrame(sample: CityPalette.sample(t: 0.9), frame: frame, time: 0,
                                   flash: 0, cameraScale: 1, interacting: false)
        let slabZ = CityScale.plotSlabHeight
        field.emit(SIMD3(16, -8, Float(slabZ + 1)), 0xFFFFFF, 3, 1)
        let point = IsoProjection.project(16, -8, slabZ)
        let light = try XCTUnwrap(field.lights(at: point, surfaceZ: slabZ).first)
        let unit = Float(CityScale.groundTexelsPerWorldUnit)
        XCTAssertEqual(light.position.x, 0, accuracy: 0.0001)
        XCTAssertEqual(light.position.y, 0, accuracy: 0.0001)
        XCTAssertEqual(light.position.z, unit, accuracy: 0.0001)
        XCTAssertEqual(light.radius, 3 * unit, accuracy: 0.0001)

        // A multipart sprite can rank at its shared footprint even when a
        // lifted piece has a different pivot in all three axes.
        let piece = IsoProjection.project(22, -12, slabZ + 3)
        XCTAssertTrue(field.lights(at: piece, surfaceZ: slabZ + 3).isEmpty)
        let centered = try XCTUnwrap(
            field.lights(at: piece, surfaceZ: slabZ + 3, around: IsoProjection.project(16, -8)).first
        )
        XCTAssertEqual(centered.position.x, -6 * unit, accuracy: 0.0001)
        XCTAssertEqual(centered.position.y, 4 * unit, accuracy: 0.0001)
        XCTAssertEqual(centered.position.z, -2 * unit, accuracy: 0.0001)
    }
}
