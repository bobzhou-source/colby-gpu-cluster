import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityUnifiedShadowsTests: XCTestCase {
    func testDaylightCastsOppositeThePixelLightAndWetWeatherLeavesContact() {
        for t in [0.76, 0.90, 0.05, 0.23, 0.25, 0.32, 0.5, 0.69, 0.75] {
            let sample = CityPalette.sample(t: t)
            let sky = CityPixelLighting.Sky(sample: sample, storm: false).orbit
            let light = CityLighting.sample(palette: sample)
            let ray = light.displacement(height: 20)
            if sample.night < 0.3 && sample.dayAmount > 0 {
                XCTAssertGreaterThan(light.shadowOpacity, 0)
            } else {
                XCTAssertEqual(light.shadowOpacity, 0)
            }
            XCTAssertGreaterThan(light.directionalIntensity, 0)
            XCTAssertLessThanOrEqual(hypot(ray.width, ray.height), 32.00001)
            XCTAssertLessThan(ray.width * CGFloat(sky.x) + ray.height * CGFloat(sky.y), 0)
            XCTAssertEqual(ray.width * CGFloat(sky.y), ray.height * CGFloat(sky.x), accuracy: 0.00001)
            let storm = CityLighting.sample(palette: sample, storm: true)
            let rain = CityLighting.sample(palette: sample, rain: true)
            XCTAssertEqual(storm.shadowOpacity, 0)
            XCTAssertEqual(rain.shadowOpacity, 0)
            XCTAssertGreaterThanOrEqual(storm.contactOpacity, 0.16)
            XCTAssertGreaterThanOrEqual(rain.contactOpacity, 0.16)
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

    func testStreetCastMatchesAnIndependentProjectionToTheLowerReceiver() throws {
        let light = CityLighting.sample(palette: CityPalette.sample(t: 0.38))
        let raised = CityScale.plotSlabHeightTexels
        var stack = CityVoxelStack(baseZ: raised)
        stack.box(7, 13, raised, 35, 22, 92, 0xFFFFFF)
        let podium = try XCTUnwrap(stack.shadow(lighting: light, layer: .opaqueCast))
        let street = try XCTUnwrap(stack.shadow(lighting: light, elevation: raised, layer: .opaqueCast))
        let point = IsoProjection.project(20, 25)
        let translated = CityRenderer.pavementCastAnchor(point, height: CityScale.plotSlabHeight,
                                                         geometry: light.geometryKey)
        let pitch = IsoProjection.s / CityScale.groundTexelsPerWorldUnit
        // The live painter reuses the podium cast stamp. An independently
        // rasterized street cast must agree within a single rounding texel.
        XCTAssertEqual(translated.x - podium.anchor.x * pitch, point.x - street.anchor.x * pitch, accuracy: pitch)
        XCTAssertEqual(translated.y - podium.anchor.y * pitch, point.y - street.anchor.y * pitch, accuracy: pitch)
        XCTAssertGreaterThan(hypot(translated.x - point.x, translated.y - point.y), pitch)
    }

    func testRaisedBridgeCastsOntoTheWaterDatumNotTheRoadGrade() throws {
        let bridge = CityVoxelProps.bridgeWaterCaster()
        let litFromEast = CityLighting.sample(palette: CityPalette.sample(t: 0.29))
        let litFromWest = CityLighting.sample(palette: CityPalette.sample(t: 0.68))
        let stride = 3
        let twilight = CityLighting.sample(palette: CityPalette.sample(t: 0.742))
        XCTAssertNil(bridge.shadow(lighting: twilight, stride: stride, layer: .opaqueCast))
        let east = try XCTUnwrap(bridge.shadow(lighting: litFromEast, stride: stride, layer: .opaqueCast))
        let west = try XCTUnwrap(bridge.shadow(lighting: litFromWest, stride: stride, layer: .opaqueCast))
        XCTAssertGreaterThan(east.anchor.x, west.anchor.x, "morning and evening cast toward opposite banks")
        let eastInk = try XCTUnwrap(east.image.dataProvider?.data) as Data
        let westInk = try XCTUnwrap(west.image.dataProvider?.data) as Data
        XCTAssertNotEqual(eastInk, westInk)

        let density = CityScale.groundTexelsPerWorldUnit
        let drop = Int((-CityWaterline.surfaceZ * density).rounded())
        let higher = try XCTUnwrap(bridge.shadow(lighting: litFromEast, stride: stride,
                                               elevation: -drop, layer: .opaqueCast))
        let pitch = IsoProjection.s * CGFloat(stride) / density
        let water = IsoProjection.project(CityBridge.deck.midX, CityBridge.deck.midY, CityWaterline.surfaceZ)
        let street = IsoProjection.project(CityBridge.deck.midX, CityBridge.deck.midY)
        let delta = CityRenderer.pavementCastAnchor(.zero, height: CGFloat(drop) / density,
                                                    geometry: litFromEast.geometryKey)
        XCTAssertLessThan(delta.x, 0)
        XCTAssertEqual(water.x - east.anchor.x * pitch, street.x - higher.anchor.x * pitch + delta.x, accuracy: pitch)
        XCTAssertEqual(water.y - east.anchor.y * pitch,
                       street.y - higher.anchor.y * pitch + delta.y + CityWaterline.screenDrop, accuracy: pitch)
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

    func testCampAndServicePropsCombineDaylightCastAndKeepOnlyContactAtNight() throws {
        let sun = CityLighting.sample(palette: CityPalette.sample(t: 0.38))
        let moon = CityLighting.sample(palette: CityPalette.sample(t: 0.9))
        let castAlpha = UInt8((sun.shadowOpacity * 255).rounded())
        let models = [("hearth", CityVoxelProps.campHearth()), ("tent", CityVoxelProps.campTent(index: 0)),
                      ("bench", CityVoxelProps.campBench(index: 0)), ("bedroll", CityVoxelProps.campBedroll()),
                      ("thermos", CityVoxelProps.campThermos()), ("pallet", CityVoxelProps.loadingPallet()),
                      ("rack", CityVoxelProps.serverRack())]
        for (name, model) in models {
            func mask(_ layer: CityVoxelStack.ShadowLayer, light: CityLighting.Sample) throws -> [SIMD2<Int>: UInt8] {
                let (image, anchor) = try XCTUnwrap(model.shadow(lighting: light, angle: 3, layer: layer), name)
                let data = image.dataProvider!.data! as Data
                var alphas: [SIMD2<Int>: UInt8] = [:]
                for y in 0..<image.height {
                    for x in 0..<image.width {
                        let alpha = data[y * image.bytesPerRow + x * 4 + 3]
                        if alpha > 0 { alphas[SIMD2(x - Int(anchor.x), y - Int(anchor.y))] = alpha }
                    }
                }
                return alphas
            }
            let cast = try mask(.opaqueCast, light: sun)
            let sole = try mask(.contact, light: sun)
            let combined = try mask(.combined, light: sun)
            XCTAssertFalse(cast.isEmpty, "\(name) casts a shadow")
            XCTAssertFalse(sole.isEmpty, "\(name) has ground contact")
            XCTAssertEqual(Set(combined.keys), Set(cast.keys).union(sole.keys), name)
            // A compact hearth or thermos can cast entirely inside its
            // sole. Require cast-only alpha wherever that region exists,
            // and that both components contribute wherever they overlap.
            for point in cast.keys {
                let alpha = combined[point] ?? 0
                if let contact = sole[point] {
                    XCTAssertGreaterThan(alpha, max(castAlpha, contact), name)
                } else {
                    XCTAssertEqual(alpha, castAlpha, name)
                }
            }
            for (point, alpha) in sole where cast[point] == nil {
                XCTAssertEqual(combined[point], alpha, name)
            }
            XCTAssertNil(model.shadow(lighting: moon, angle: 3, layer: .opaqueCast), name)
            let nightSole = try mask(.contact, light: moon)
            XCTAssertFalse(nightSole.isEmpty, name)
            XCTAssertEqual(try mask(.combined, light: moon), nightSole, name)
        }
    }

    func testIslandShadowTracksPhysicalDeckAndEachReceiverWithoutTimeDrift() throws {
        let date = Date(timeIntervalSince1970: 1_788_998_400)
        let scape = CityScape.build(snapshot: CityRenderHarness.civicSnapshot(date: date))
        let paths = CitySceneStaticPaths(scape: scape)
        let renderer = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: false)
        let plot = try XCTUnwrap(scape.plots.first { $0.isCivic && ($0.cpuFraction ?? 0) > 0 })
        let site = try XCTUnwrap(paths.canyon?.landingSites[plot.id])
        let moon = CityLighting.sample(palette: CityPalette.sample(t: 0.94))
        let sun = CityLighting.sample(palette: CityPalette.sample(t: 0.37))
        let up = site.pose(powered: true), down = site.pose(powered: false)
        let still = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: true)
        for z in [CanyonTerrain.waterZ, site.bedrockContactZ] {
            let projected = renderer.islandShadow(for: up, receiverZ: z, lighting: moon)
            let delta = moon.displacement(height: up.deckZ - z)
            let center = IsoProjection.project(plot.x + plot.w / 2 + delta.width, plot.y + plot.d / 2 + delta.height, z)
            XCTAssertEqual(projected.midX, center.x, accuracy: 0.00001)
            XCTAssertEqual(projected.midY, center.y, accuracy: 0.00001)
            XCTAssertNotEqual(projected.midX, renderer.islandShadow(for: down, receiverZ: z, lighting: moon).midX)
            XCTAssertNotEqual(projected.midX, renderer.islandShadow(for: up, receiverZ: z, lighting: sun).midX)
            XCTAssertEqual(projected, still.islandShadow(for: still.sitePose(for: plot), receiverZ: z, lighting: moon))
        }
    }

    func testCanyonFloorLightsCannotDisplaceARoofEmitterAtTheSameXY() throws {
        let scape = CityDioramaFixture.scape, paths = CityDioramaFixture.paths
        let frame = CityWorldSimulation().frame(scape: scape, staticPaths: paths,
                                                date: Date(timeIntervalSince1970: 1_700_000_000),
                                                band: .street, reduceMotion: false)
        let field = CityVoxelFrame(sample: CityPalette.sample(t: 0.9), frame: frame, time: 0,
                                   flash: 0, cameraScale: 1, interacting: false)
        for i in 0..<5 {
            field.emit(SIMD3(2, 8, -16), 0x00EE00 + UInt32(i), 4, 4)
        }
        field.emit(SIMD3(2, 8, 8), 0xFFDDEE, 2, 1)
        let deck = IsoProjection.project(2, 8, 3.5)
        XCTAssertTrue(field.lights(at: deck, surfaceZ: 3.5).isEmpty)
        XCTAssertEqual(field.lights(at: deck, surfaceZ: 3.5, zRange: 0...5).map(\.color), [0xFFDDEE])
        let below = field.lights(at: IsoProjection.project(2, 8, -16), surfaceZ: -16)
        XCTAssertEqual(below.count, 4)
        XCTAssertFalse(below.contains { $0.color == 0xFFDDEE })
    }

    func testLightCellRevisionTracksChangesWithinAndAcrossFrames() throws {
        let scape = CityDioramaFixture.scape, paths = CityDioramaFixture.paths
        let state = CityWorldSimulation().frame(scape: scape, staticPaths: paths,
                                                date: Date(timeIntervalSince1970: 1_700_000_000),
                                                band: .street, reduceMotion: false)
        func field(at x: Float) -> CityVoxelFrame {
            let frame = CityVoxelFrame(sample: CityPalette.sample(t: 0.9), frame: state, time: 0,
                                       flash: 0, cameraScale: 3.2, interacting: false)
            frame.emit(SIMD3(x, 8, 0), 0xFFFFFF, 4, 1)
            return frame
        }
        let point = IsoProjection.project(2, 8)
        let original = field(at: 2)
        let first = try XCTUnwrap(original.lightQuery(at: point, surfaceZ: 0, around: nil))
        let unchanged = field(at: 2)
        let same = try XCTUnwrap(unchanged.lightQuery(at: point, surfaceZ: 0, around: nil))
        XCTAssertEqual(first.revision, same.revision)

        let changed = field(at: 3)
        let moved = try XCTUnwrap(changed.lightQuery(at: point, surfaceZ: 0, around: nil))
        XCTAssertNotEqual(same.revision, moved.revision)
        let movedLight = try XCTUnwrap(changed.lights(moved, extent: 1.8, zRange: 0...0).first)
        XCTAssertEqual(movedLight.position.x, Float(CityScale.groundTexelsPerWorldUnit), accuracy: 0.001)

        changed.emit(SIMD3(2, 8, 0), 0xFFAA44, 4, 1)
        let added = try XCTUnwrap(changed.lightQuery(at: point, surfaceZ: 0, around: nil))
        XCTAssertNotEqual(added.revision, moved.revision)
        XCTAssertEqual(changed.lights(added, extent: 1.8, zRange: 0...0).map(\.color), [0xFFFFFF, 0xFFAA44])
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
