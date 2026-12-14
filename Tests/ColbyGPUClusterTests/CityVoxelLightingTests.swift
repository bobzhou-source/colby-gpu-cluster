import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityVoxelLightingTests: XCTestCase {
    private func block() -> CityVoxelStack {
        var stack = CityVoxelStack()
        stack.box(-12, -12, 0, 24, 24, 42, 0xBAA892, material: .stone)
        return stack
    }

    private func pixels(_ buffer: CityVoxelBuffer, at t: Double, lights: [CityPixelLight] = [],
                        storm: Bool = false, flash: Bool = false) -> Data {
        let image = CityPixelLighting.shade(buffer, sample: CityPalette.sample(t: t), lights: lights,
                                            storm: storm, flash: flash)
        return image.dataProvider!.data! as Data
    }

    func testDeterministicSurfaceAndOcclusion() {
        var stack = block()
        stack.box(-15, -15, 42, 30, 30, 3, 0x5E7493, material: .slate, normal: SIMD3(0, 1, 1))
        let buffer = stack.rasterize()
        let first = pixels(buffer, at: 0.34)
        XCTAssertEqual(first, pixels(stack.rasterize(), at: 0.34))
        XCTAssertTrue(buffer.pixels.contains { $0.material == .slate && $0.normal.y > 0.7 && $0.normal.z > 0.7 })
        XCTAssertTrue(buffer.pixels.contains { $0.material == .stone && $0.ao > 0 && $0.z < 2 })
        XCTAssertTrue(buffer.pixels.contains { $0.rim > 0 && $0.alpha == 255 })
        XCTAssertTrue(buffer.pixels.contains { $0.material == .stone && $0.z > 2 && $0.ao > 0 })
    }

    func testLargeStampsReduceOnlyTheRimAndCreaseCoverage() {
        var stack = block()
        stack.box(-15, -15, 42, 30, 30, 3, 0x5E7493, material: .slate)
        let normal = stack.rasterize()
        let large = stack.rasterize(modelScale: 6)
        XCTAssertTrue(zip(normal.pixels, large.pixels).contains { pixel, scaled in
            pixel.z > 2 && pixel.ao > 0 && scaled.ao < pixel.ao
        })
        XCTAssertTrue(zip(normal.pixels, large.pixels).contains { pixel, scaled in
            pixel.z < 2 && pixel.ao > 0 && scaled.ao == pixel.ao
        })

        func renderedRim(_ rim: UInt8, modelScale: Float) -> Data {
            let pixel = CityVoxelPixel(color: 0xBAA892, alpha: 255, normal: SIMD3(0, 1, 0), z: 20,
                                       material: .stone, ao: 0, emission: 0, rim: rim)
            return pixels(CityVoxelBuffer(width: 1, height: 1, anchor: .zero, pixels: [pixel],
                                         modelScale: modelScale), at: 0.55)
        }
        let face = renderedRim(0, modelScale: 1)
        XCTAssertEqual(face, renderedRim(0, modelScale: 6))
        XCTAssertLessThan(renderedRim(220, modelScale: 1)[0], renderedRim(220, modelScale: 6)[0])
        XCTAssertLessThan(renderedRim(220, modelScale: 6)[0], face[0])
    }

    func testLitFaceSwapsAcrossOrbit() throws {
        let buffer = block().rasterize()
        func brightness(_ data: Data, normal: SIMD3<Float>) throws -> Double {
            let face = buffer.pixels.indices.filter {
                let p = buffer.pixels[$0]
                return p.normal == normal && p.ao == 0 && p.rim == 0
            }
            XCTAssertFalse(face.isEmpty)
            let total = face.reduce(0) { $0 + Int(data[$1 * 4 + 1]) }
            return Double(total) / Double(face.count)
        }
        let sw = SIMD3<Float>(0, 1, 0), se = SIMD3<Float>(1, 0, 0)
        let morning = pixels(buffer, at: 0.36), afternoon = pixels(buffer, at: 0.73)
        XCTAssertGreaterThan(try brightness(morning, normal: se), try brightness(morning, normal: sw))
        XCTAssertGreaterThan(try brightness(afternoon, normal: sw), try brightness(afternoon, normal: se))
    }

    func testSunlitFaceOpposesCastShadowThroughoutTheDayAndNight() {
        func brightness(_ normal: SIMD3<Float>, at t: Double, ao: UInt8 = 0) -> Int {
            let pixel = CityVoxelPixel(color: 0xBCBCBC, alpha: 255, normal: normal, z: 0,
                                       material: .matte, ao: ao, emission: 0, rim: 0)
            let buffer = CityVoxelBuffer(width: 1, height: 1, anchor: .zero, pixels: [pixel])
            return pixels(buffer, at: t).prefix(3).reduce(0) { $0 + Int($1) }
        }

        for hour in 0..<24 {
            let t = Double(hour) / 24
            let light = CityLighting.sample(palette: CityPalette.sample(t: t))
            let orbit = light.orbit
            // Pick the stronger horizontal component; sunrise also lights a
            // negative-Y face, which a positive-axis fill would miss.
            let normal: SIMD3<Float> = abs(orbit.x) > abs(orbit.y)
                ? SIMD3(orbit.x > 0 ? 1 : -1, 0, 0) : SIMD3(0, orbit.y > 0 ? 1 : -1, 0)
            let shadow = light.displacement(height: 10)
            XCTAssertLessThan(shadow.width * CGFloat(normal.x) + shadow.height * CGFloat(normal.y), 0)
            XCTAssertGreaterThan(brightness(normal, at: t), brightness(-normal, at: t), "hour \(hour)")
        }

        let top = SIMD3<Float>(0, 0, 1), towardSun = SIMD3<Float>(1, 0, 0), away = SIMD3<Float>(0, 1, 0)
        XCTAssertGreaterThan(brightness(top, at: 0.5), brightness(towardSun, at: 0.5))
        XCTAssertGreaterThan(brightness(towardSun, at: 0.5), brightness(away, at: 0.5))
        XCTAssertGreaterThan(brightness(towardSun, at: 0.5), brightness(towardSun, at: 0.5, ao: 220))
    }

    func testWorldLightStrikesTheSameRoofAcrossRasterStridesAndModelScales() {
        let lamp = CityPixelLight(position: SIMD3(62, -41, 74), color: 0x459FFF, radius: 40, intensity: 1)
        for modelScale in [1, 2, 4] {
            // Author the same physical roof at three different model densities.
            let half = 96 / modelScale
            var stack = CityVoxelStack()
            stack.box(-half, -half, 0, 2 * half, 2 * half, 48 / modelScale, 0x614745)
            for rasterStride in [1, 2, 3, 6] {
                let buffer = stack.rasterize(stride: rasterStride, modelScale: Float(modelScale))
                let plain = pixels(buffer, at: 0)
                let lit = pixels(buffer, at: 0, lights: [lamp])
                func blueIndex(_ x: CGFloat, _ y: CGFloat) -> Int {
                    let projected = IsoProjection.project(x, y, 48)
                    let zero = IsoProjection.project(0, 0)
                    let pitch = CGFloat(rasterStride * modelScale) * IsoProjection.s
                    let col = Int(floor(buffer.anchor.x + (projected.x - zero.x) / pitch))
                    let row = Int(floor(buffer.anchor.y + (projected.y - zero.y) / pitch))
                    return (row * buffer.width + col) * 4 + 2
                }
                let underLamp = blueIndex(62, -41), far = blueIndex(0, 0)
                XCTAssertEqual(plain[underLamp + 1], 255)
                XCTAssertEqual(plain[far + 1], 255)
                XCTAssertGreaterThan(Int(lit[underLamp]) - Int(plain[underLamp]), 25,
                                     "stride \(rasterStride), scale \(modelScale)")
                XCTAssertEqual(lit[far], plain[far], "stride \(rasterStride), scale \(modelScale)")
            }
        }
    }

    func testPointLightUsesExactGroundDistanceAndRejectsBackFaces() {
        let lamp = CityPixelLight(position: SIMD3(130, -20, 95), color: 0x459FFF, radius: 42, intensity: 1)
        var expectedGain: Int?
        for modelScale in [1, 2, 4] {
            for stride in [1, 2, 3, 6] {
                let pitch = Float(stride * modelScale)
                func surface(_ normal: SIMD3<Float>) -> CityVoxelBuffer {
                    let pixel = CityVoxelPixel(color: 0x614745, alpha: 255, normal: normal, z: 76 / pitch,
                                               material: .matte, ao: 0, emission: 0, rim: 0)
                    let position = IsoProjection.project(117, -31, 76)
                    let zero = IsoProjection.project(0, 0)
                    let projectedPitch = CGFloat(pitch) * IsoProjection.s
                    let anchor = CGPoint(x: 0.5 - (position.x - zero.x) / projectedPitch,
                                         y: 0.5 - (position.y - zero.y) / projectedPitch)
                    return CityVoxelBuffer(width: 1, height: 1, anchor: anchor, pixels: [pixel],
                                           stride: stride, modelScale: Float(modelScale))
                }
                let front = surface(SIMD3(0, 0, 1)), back = surface(SIMD3(0, 0, -1))
                let gain = Int(pixels(front, at: 0, lights: [lamp])[2]) - Int(pixels(front, at: 0)[2])
                XCTAssertGreaterThan(gain, 35)
                // One level of rounding can differ with the anchored dither.
                XCTAssertEqual(Double(gain), Double(expectedGain ?? gain), accuracy: 1)
                expectedGain = expectedGain ?? gain
                XCTAssertEqual(pixels(back, at: 0, lights: [lamp]), pixels(back, at: 0))
            }
        }
    }

    func testNightEmissionFalloffAndLightning() {
        func surface(emission: UInt8 = 0, rim: UInt8 = 0) -> CityVoxelBuffer {
            let pixel = CityVoxelPixel(color: 0xE4A353, alpha: 255, normal: SIMD3(0, 0, 1), z: 0,
                                       material: .glass, ao: 0, emission: emission, rim: rim)
            return CityVoxelBuffer(width: 1, height: 1, anchor: CGPoint(x: 0.5, y: 0.5), pixels: [pixel])
        }
        let plain = pixels(surface(), at: 0)
        let lit = pixels(surface(emission: 255), at: 0)
        XCTAssertGreaterThan(lit[0], 225)
        XCTAssertGreaterThan(lit[1], plain[1] + 70)
        XCTAssertGreaterThan(lit[0], lit[2])
        func bounce(_ z: Float) -> Data {
            pixels(surface(), at: 0, lights: [CityPixelLight(position: SIMD3(0, 0, z), color: 0x459FFF, radius: 40, intensity: 1)])
        }
        XCTAssertGreaterThan(bounce(4)[2], bounce(27)[2])
        XCTAssertGreaterThan(bounce(27)[2], plain[2])
        XCTAssertEqual(bounce(41), plain)
        let edge = surface(rim: 255)
        XCTAssertGreaterThan(pixels(edge, at: 0, storm: true, flash: true)[2], pixels(edge, at: 0, storm: true)[2])
    }

    func testHeadlightDoesNotIlluminateWallsBehindOrBesideCar() {
        let wall = CityVoxelPixel(color: 0xA79886, alpha: 255, normal: SIMD3(-1, 0, 0), z: 0,
                                  material: .stone, ao: 0, emission: 0, rim: 0)
        let surface = CityVoxelBuffer(width: 1, height: 1, anchor: CGPoint(x: 0.5, y: 0.5), pixels: [wall])
        let dark = pixels(surface, at: 0)
        func beam(_ heading: Int) -> Data {
            let light = CityPixelLight(position: SIMD3(-12, 0, 0), color: 0xFFCA81,
                                       radius: 40, intensity: 1, beamHeading: heading)
            return pixels(surface, at: 0, lights: [light])
        }
        XCTAssertGreaterThan(beam(0)[0], dark[0] + 40)
        XCTAssertEqual(beam(4), dark)
        XCTAssertEqual(beam(8), dark)
        XCTAssertEqual(beam(12), dark)
    }

    func testVehicleHasSixteenDistinctViewsAndWraps() {
        let car = CityVehicle(id: "commuter", x: 0, y: 0, kind: .queued(RGB(r: 202, g: 71, b: 43)))
        let stack = CityVoxelVehicles.appearance(for: car, headlightsOn: true).build()
        let views = (0..<16).map { pixels(stack.rasterize(angle: $0), at: 0.95) }
        XCTAssertEqual(Set(views).count, 16)
        XCTAssertEqual(views[0], pixels(stack.rasterize(angle: 16), at: 0.95))
        XCTAssertEqual(views[15], pixels(stack.rasterize(angle: -1), at: 0.95))
        let front = stack.rasterize(angle: 2).pixels.filter { $0.emission > 0 }
        let rear = stack.rasterize(angle: 10).pixels.filter { $0.emission > 0 }
        XCTAssertTrue(front.contains { ($0.color & 255) > 140 })
        XCTAssertTrue(rear.contains { ($0.color & 255) < 100 })
    }

    func testCastShadowChangesDirectionAndLengthWithHeight() throws {
        func centroid(_ t: Double, height: Int) throws -> Double {
            var stack = CityVoxelStack()
            stack.box(-5, -5, 0, 10, 10, height, 0xCCCCCC)
            let mask = try XCTUnwrap(stack.shadow(lighting: CityLighting.sample(palette: CityPalette.sample(t: t))))
            let bytes = mask.image.dataProvider!.data! as Data
            var count = 0, sum = 0.0
            for i in 0..<(mask.image.width * mask.image.height) where bytes[4 * i + 3] != 0 {
                sum += Double(i % mask.image.width) + 0.5 - mask.anchor.x
                count += 1
            }
            XCTAssertGreaterThan(count, 0)
            return sum / Double(count)
        }
        let morning = try centroid(0.31, height: 60), evening = try centroid(0.73, height: 60)
        XCTAssertLessThan(morning, 0)
        XCTAssertGreaterThan(evening, 0)
        XCTAssertGreaterThan(evening, try centroid(0.73, height: 30) * 1.8)
        XCTAssertNotNil(block().shadow(lighting: CityLighting.sample(palette: CityPalette.sample(t: 0))))
    }

    func testZoomSamplingPreservesPivotAndDepthUnits() throws {
        let model = block()
        let full = model.rasterize()
        for pitch in [2, 3, 6] {
            let small = model.rasterize(stride: pitch)
            XCTAssertEqual(small.anchor.x * CGFloat(pitch), full.anchor.x, accuracy: CGFloat(pitch))
            XCTAssertEqual(small.anchor.y * CGFloat(pitch), full.anchor.y, accuracy: CGFloat(pitch))
            XCTAssertEqual(try XCTUnwrap(small.pixels.map(\.z).max()) * Float(pitch), 42, accuracy: 0.01)
        }
    }

    func testHeroReliefKeepsSilhouetteAndMirrorsNormals() throws {
        let shape = block().rasterize()
        let source = CityPixelLighting.shade(shape, sample: CityPalette.sample(t: 0.5),
                                             lights: [], storm: false, flash: false)
        let relief = try XCTUnwrap(CityHeroRelief(source: source, emissive: nil, anchor: shape.anchor, profile: .actor))
        let a = relief.buffer(mirrored: false, accentImage: nil, emissionStep: 0)
        let b = relief.buffer(mirrored: true, accentImage: nil, emissionStep: 0)
        XCTAssertEqual(a.pixels.map(\.alpha), shape.pixels.map(\.alpha))
        XCTAssertTrue(a.pixels.contains { $0.rim > 0 && $0.z > 0 })
        let edge = try XCTUnwrap(a.pixels.indices.first {
            let pixel = a.pixels[$0]
            return pixel.alpha > 0 && abs(pixel.normal.x - pixel.normal.y) > 0.1
        })
        let opposite = edge / a.width * a.width + a.width - 1 - edge % a.width
        let n = a.pixels[edge].normal
        XCTAssertEqual(b.pixels[opposite].normal, SIMD3(n.y, n.x, n.z))
        XCTAssertEqual(b.pixels[opposite].z, a.pixels[edge].z)
    }

    func testRunningWindowsAndOwnerBeaconRespondToState() throws {
        let scape = CityScape.build(snapshot: CityRenderHarness.demoSnapshot())
        let plot = try XCTUnwrap(scape.plots.first { !$0.isCivic && !$0.buildings.isEmpty })
        let building = try XCTUnwrap(plot.buildings.first)
        let design = CityVoxelBuildings.Design(plot: plot, building: building, slot: 0)
        let plan = try XCTUnwrap(BuildingPlan.plans(for: plot, stage: 10, ruin: nil).first)
        let idle = CityVoxelBuildings.Activity(state: .free, heat: 0, owner: false)
        let mask = RoomEmissionMask(plan: plan, occupied: Set(plan.rooms.map(\.id)), powered: true,
                                    light: .night, material: .init(heat: 4, owner: true, running: true))
        let busy = CityVoxelBuildings.Activity(state: .allocated, heat: 4, owner: true, emission: mask)
        let abandoned = CityVoxelBuildings.Activity(state: .allocated, heat: 4, owner: true, ruin: .abandoned, emission: mask)
        func emittingGlass(_ state: CityVoxelBuildings.Activity) -> Int {
            let buffer = CityVoxelBuildings.stack(design: design, building: building, activity: state,
                                                  height: design.height, complete: true).rasterize()
            return buffer.pixels.count {
                $0.material == .glass && state.emission.emission(Int($0.emissionGroup), maximum: $0.emission) > 0
            }
        }
        let running = emittingGlass(busy)
        XCTAssertGreaterThan(running, emittingGlass(idle))
        XCTAssertEqual(emittingGlass(abandoned), 0)
        let lamps = CityVoxelBuildings.lights(design, building: building, activity: busy, night: 1)
        XCTAssertTrue(lamps.contains { $0.position.z > Float(design.height) })
        XCTAssertTrue(CityVoxelBuildings.lights(design, building: building, activity: abandoned, night: 1).isEmpty)
    }

    func testCacheReusesImageAndSeparatesGeometryFromLighting() {
        let cache = CityVoxelCache()
        var builds = 0
        func render(_ t: Double, angle: Int = 0, lights: [CityPixelLight] = []) -> CGImage {
            cache.sprite(key: "facade", angle: angle, sample: CityPalette.sample(t: t), lights: lights,
                         storm: false, flash: false) {
                builds += 1
                return block().rasterize(angle: angle)
            }.image
        }
        let noon = render(0.5)
        XCTAssertTrue(noon === render(0.50001))
        let night = render(0)
        XCTAssertFalse(night === noon)
        let lamp = CityPixelLight(position: SIMD3(12, 18, 20), color: 0xFFB943, radius: 50, intensity: 1)
        let illuminated = render(0, lights: [lamp])
        XCTAssertFalse(illuminated === night)
        XCTAssertTrue(illuminated === render(0, lights: [lamp]))
        XCTAssertEqual(builds, 1)
        XCTAssertFalse(render(0, angle: 1) === night)
        XCTAssertEqual(builds, 2)
    }

    func testRoomAndMaterialLayersShadeOnlyTaggedPixelsWithoutRebuildingGeometry() throws {
        var inventory = MasonryInventory()
        for bay in 0..<257 {
            inventory.add(mass: 0, floor: 0, side: false, distanceFromCorner: bay,
                          position: SIMD3(bay, 12, 10), width: 1, height: 8)
        }
        let plan = BuildingPlan(id: BuildingID(plotID: "layered facade", slot: 0), inventory: inventory,
                                origin: CityWorldAnchor(x: 0, y: 0, z: 0), operational: true,
                                entrances: [], roofSockets: [],
                                physicalBounds: CityWorldBox(x: 0, y: 0, w: 8, d: 1, z1: 1))
        let room = try XCTUnwrap(plan.rooms.last)
        let occupied = RoomEmissionMask(plan: plan, occupied: [room.id], powered: true, light: .night)
        let vacant = RoomEmissionMask(plan: plan, occupied: [], powered: true, light: .night)
        let heated = RoomEmissionMask(plan: plan, occupied: [], powered: true, light: .night, material: .init(heat: 4))
        var stack = block()
        stack.box(0, 12, 10, 5, 1, 8, 0x253044, material: .glass, emission: 255, emissionGroup: 1)
        stack.box(-8, 12, 10, 5, 1, 8, 0x253044, material: .glass, emission: 255, emissionGroup: 257)
        stack.box(0, 12, 24, 5, 1, 8, 0x253044, material: .metal, emissionGroup: RoomEmissionMask.fins)
        let buffer = stack.rasterize()
        let cache = CityVoxelCache()
        var builds = 0
        func render(_ emission: RoomEmissionMask) -> CGImage {
            cache.sprite(key: "layered facade", angle: 0, sample: CityPalette.sample(t: 0), lights: [],
                         storm: false, flash: false, emission: emission) {
                builds += 1
                return buffer
            }.image
        }

        let off = render(vacant)
        let on = render(occupied)
        let hot = render(heated)
        XCTAssertTrue(off === render(vacant))
        XCTAssertTrue(on === render(occupied))
        XCTAssertTrue(hot === render(heated))
        XCTAssertEqual(builds, 1)
        let dark = [UInt8](try XCTUnwrap(off.dataProvider?.data) as Data)
        let light = [UInt8](try XCTUnwrap(on.dataProvider?.data) as Data)
        let warm = [UInt8](try XCTUnwrap(hot.dataProvider?.data) as Data)
        XCTAssertTrue(buffer.pixels.contains(where: { $0.emissionGroup == 1 }))
        var changedRoom = false, changedMaterial = false
        for index in buffer.pixels.indices {
            let start = index * 4
            let rgb = start..<start + 3
            let group = buffer.pixels[index].emissionGroup
            if dark[rgb] != light[rgb] {
                XCTAssertEqual(group, 257, "room state must only affect its own aperture")
                changedRoom = true
            }
            if dark[rgb] != warm[rgb] {
                XCTAssertEqual(group, RoomEmissionMask.fins, "heat must only affect the designated material")
                changedMaterial = true
            }
            XCTAssertEqual(dark[start + 3], light[start + 3], "emission preserves silhouette")
            XCTAssertEqual(dark[start + 3], warm[start + 3], "material preserves silhouette")
        }
        XCTAssertTrue(changedRoom)
        XCTAssertTrue(changedMaterial)
    }

    func testSubNativePlacementScaleReusesGeometryButKeepsWorldSpaceLighting() throws {
        let cache = CityVoxelCache()
        var builds = 0
        func render(_ scale: Float, _ lights: [CityPixelLight] = []) -> CGImage {
            cache.sprite(key: "scaled block", angle: 0, sample: CityPalette.sample(t: 0), lights: lights,
                         storm: false, flash: false, modelScale: scale) {
                builds += 1
                return block().rasterize(modelScale: scale)
            }.image
        }
        XCTAssertTrue(render(0.5) === render(0.75))
        let lamp = CityPixelLight(position: SIMD3(10, 12, 28), color: 0xFFB943, radius: 25, intensity: 1)
        let small = render(0.5, [lamp])
        let larger = render(0.75, [lamp])
        let smallPixels = try XCTUnwrap(small.dataProvider?.data) as Data
        let largerPixels = try XCTUnwrap(larger.dataProvider?.data) as Data
        XCTAssertNotEqual(smallPixels, largerPixels)
        XCTAssertEqual(builds, 1)
    }
}
