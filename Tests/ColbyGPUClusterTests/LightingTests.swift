import SwiftUI
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityLightingTests: XCTestCase {
    func testFrameTargetAndCampusHourAreIndependentOfHostClockZone() throws {
        let wall = try XCTUnwrap(ISO8601Parsing.date("2026-03-08T06:59:59Z"))
        let frame = FrameTime(target: 201, mediaNow: 200, wallNow: wall)
        XCTAssertEqual(frame.date, wall + 1)
        XCTAssertEqual(WorldSky.hour(at: wall), 2 - 1.0 / 3600, accuracy: 1e-8)
        XCTAssertEqual(WorldSky.hour(at: frame.date), 3, accuracy: 1e-8)
        var clock = WorldClock(), elapsed = 0.0
        clock.advance(to: wall, paused: false) { _, _ in XCTFail("No prior frame") }
        clock.advance(to: wall + 90, paused: false, coalescingWake: true) { step, _ in elapsed += step.tickDuration }
        XCTAssertEqual(elapsed, 90)
        let blend = Curve.lag(0.5 as Double, 6)
        XCTAssertEqual(Curve.lag(1 as Double, 6), 1 - (1 - blend) * (1 - blend), accuracy: 1e-12)
    }
    func testDepthPreservesExplicitOverridesAndPhysicalSupports() {
        let box = CityWorldBox(x: 3, y: 4, w: 6, d: 8, z1: 20)
        let support = CGPoint(x: 5, y: 5)
        let ground = CitySceneEntity(box: box, support: support)
        let smoke = IsoProjection.sortKey(x: support.x, y: support.y, z: 20)
        XCTAssertEqual(ground.sortKey, 10)
        XCTAssertGreaterThan(smoke, box.centroidKey)
        XCTAssertEqual(CitySceneEntity(sortKey: smoke, box: box, support: support).sortKey, smoke)
        XCTAssertEqual(CitySceneEntity(box: box).sortKey, 14)
        let lifted = box.offsetBy(dx: 0, dy: 0, dz: 7)
        XCTAssertEqual(CitySceneEntity(box: lifted).sortKey, IsoProjection.sortKey(x: 6, y: 8, z: 7))
        XCTAssertEqual(CitySceneEntity(box: lifted, support: support).sortKey, IsoProjection.sortKey(support, z: 7))
        XCTAssertEqual(lifted.projectedBounds.minY, box.projectedBounds.minY - 7 * IsoProjection.fz, accuracy: 1e-8)
        XCTAssertEqual(IsoProjection.socket(.zero, scale: 1, at: support), support)
    }
    func testOccupiedRoomsIgnoreTimeOfDay() throws {
        let city = CityScape.build(snapshot: CityScenario.decaySnapshot(date: .distantPast, used: 1))
        let plot = try XCTUnwrap(city.plots.first)
        let plan = try XCTUnwrap(BuildingPlan.plans(for: plot, stage: CityDensity.stageCount, ruin: nil)
            .first { $0.pavilion != nil && $0.rooms.count > 3 })
        let reflective: UInt32 = 0x516075
        for busy: Float in [0.15, 0.6, 1] {
            let day = RoomEmissionMask(plan: plan, powered: true, light: .init(darkness: 0), busy: busy)
            let night = RoomEmissionMask(plan: plan, powered: true, light: .night, busy: busy)
            XCTAssertEqual(day.litCount, night.litCount)
            XCTAssertEqual(day.litCount, Int(ceil(Float(plan.rooms.count) * busy)))
            for group in 1...plan.rooms.count {
                let occupied = night.contains(group)
                let color = day.color(group, reflective: reflective)
                XCTAssertEqual(color != reflective, occupied)
                let expected = CityWindowLight(darkness: 0.5).color(reflective: reflective, warm: night.roomTint)
                XCTAssertEqual(color, occupied ? expected : reflective)
                let boost = 51 + Int((48 * busy).rounded())
                XCTAssertEqual(day.emission(group, maximum: 100), occupied ? UInt8((100 + boost) / 4) : 0)
            }
            var lights = [CityPixelLight]()
            plan.appendLights(to: &lights, emission: day)
            XCTAssertTrue(lights.isEmpty)
        }
    }

    func testSolarClockColby() {
        func solar(_ unix: Double) -> Double { CityPalette.solarDayFraction(Date(timeIntervalSince1970: unix)) }
        for (unix, t) in [(1_765_887_000.0, 0.2506), (1_765_902_900, 0.5005), (1_765_918_800, 0.7503),
                          (1_765_924_860, 0.8149), (1_782_088_080, 0.7507), (1_782_060_060, 0.5003)] {
            XCTAssertEqual(solar(unix), t, accuracy: 0.004, "\(unix)")
        }
        let dusk = Date(timeIntervalSince1970: 1_765_924_860), frame = CityPalette.frame(date: dusk, demo: false)
        XCTAssertEqual(frame.key, 78)
        XCTAssertGreaterThanOrEqual(frame.sample.night, 0.70)
        XCTAssertEqual(CityWindowLight(darkness: frame.sample.night).bucket, 3)
        XCTAssertEqual(CityPalette.skySample(date: dusk, demo: false, beat: 0).t, solar(1_765_924_860), accuracy: 1e-8)
        XCTAssertLessThan(CityPalette.sample(t: solar(1_765_904_400)).night, 0.01)
        XCTAssertEqual(CityPalette.frame(date: dusk, demo: false, dayFraction: 0.55).key, 7_500)
        var last = solar(1_767_225_600)
        for day in 0..<365 {
            var wraps = 0
            for step in 1...144 {
                let next = solar(1_767_225_600 + Double(day * 144 + step) * 600)
                if next < last {
                    XCTAssertGreaterThan(last - next, 0.98)
                    wraps += 1
                } else if last > 0.18 && next < 0.88 { XCTAssertLessThanOrEqual(next - last, 0.011) }
                last = next
            }
            XCTAssertEqual(wraps, 1, "UTC day \(day)")
        }
    }

    func testBlockPowerFollowsSubstationIntegrity() throws {
        let date = Date(timeIntervalSinceReferenceDate: 700_000_000)
        let city = CityScape.build(snapshot: CityScenario.fixture(.colby, date: date))
        let grid = WorldField(scape: city, paths: .init(scape: city))
        var state = WorldState(field: grid)
        state.reconcile(city.plots, [:], .empty, .init())
        let lamp = try XCTUnwrap(city.lamps.map { CGPoint(x: $0.0, y: $0.1) }.first {
            guard let i = grid.index($0), grid.block[i] > 0 else { return false }
            return !grid.circuits[Int(grid.block[i]) - 1].stationCells.isEmpty
        })
        let station = grid.circuits[Int(grid.block[try XCTUnwrap(grid.index(lamp))]) - 1]
        let i = try XCTUnwrap(station.stationCells.first)
        func power() -> CityBlockPower {
            state.updatePower()
            return .init(world: state.snapshot(), ruinTiers: [:], events: [], date: date, notice: nil,
                         reduceMotion: false, sites: [:])
        }
        XCTAssertFalse(power().lampOut(lamp))
        state.plots[station.plotID]?.buildings[station.station.slot].integrity = 0.3
        let dark = power()
        XCTAssertTrue(dark.lampOut(lamp))
        XCTAssertTrue(dark.brownout(station.plotID))
        state.plots[station.plotID]?.buildings[station.station.slot].integrity = 1
        XCTAssertFalse(power().lampOut(lamp))
        state.field.fire[i] = 128
        XCTAssertTrue(power().lampOut(lamp))
        state.field.fire[i] = 127
        XCTAssertFalse(power().lampOut(lamp))
        let day = CityPalette.sample(t: 0.5)
        XCTAssertLessThan(CityLighting.sample(palette: day, smoke: 1).directionalIntensity,
                          CityLighting.sample(palette: day).directionalIntensity)
    }

    func testNightKeepsAmbientAndLocalLightUnderTheMoon() {
        let lighting = CityLighting.sample(palette: CityPalette.sample(t: 0))

        XCTAssertGreaterThan(lighting.directionalIntensity, 0)
        XCTAssertEqual(lighting.shadowOpacity, 0)
        XCTAssertGreaterThan(lighting.contactOpacity, 0)
        XCTAssertGreaterThan(lighting.ambientIntensity, 0)
        XCTAssertGreaterThan(lighting.localLightIntensity, 0.9)
    }

    func testMiddayCastsAShorterButStrongerShadowThanLowSun() {
        let noon = CityLighting.sample(palette: CityPalette.sample(t: 0.5))
        let lowSun = CityLighting.sample(palette: CityPalette.sample(t: 0.72))
        let middayCast = noon.displacement(height: 10)
        let eveningCast = lowSun.displacement(height: 10)

        XCTAssertGreaterThan(hypot(middayCast.width, middayCast.height), 0)
        XCTAssertLessThan(hypot(middayCast.width, middayCast.height), hypot(eveningCast.width, eveningCast.height))
        XCTAssertGreaterThan(noon.shadowOpacity, lowSun.shadowOpacity)
        XCTAssertGreaterThan(lowSun.shadowOpacity, 0)
    }

    func testMorningAndAfternoonCastTowardOppositeSidesOfTheScreen() {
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
    }

    func testFullDayPrintedSkyAndLightingHaveContinuousValuesAndTangents() {
        func channels(_ time: Double) -> [Double] {
            let p = CityPalette.sample(t: time)
            let l = CityLighting.sample(palette: p)
            let point = CityRenderer.printedCelestialAnchor(arc: CityLighting.celestialPosition(palette: p))
            return [Double(point.x), Double(point.y), p.sunOpacity, p.moonOpacity,
                    p.skyTop.r / 255, p.skyHorizon.b / 255, p.tintAmount, p.night,
                    p.dayAmount, l.shadowOpacity, l.altitude, l.screenSide, l.directionalIntensity,
                    l.ambientIntensity, l.localLightIntensity, l.contactOpacity,
                    Double(l.shadowOffset.width) / 16, Double(l.shadowOffset.height) / 16]
        }
        // Sample the clock seam, palette stops, and the eased orbit's joins exactly.
        let h = 1e-7
        let joins = [0.18, 0.23, 0.24, 0.25, 0.27, 0.285, 0.34, 0.66, 0.71, 0.73,
                     0.735, 0.75, 0.77, 0.775, 0.79, 0.82, 0.88]
        for t in (0...1440).map({ Double($0) / 1440 }) + joins {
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

    func testStormDimsAmbientAndDirectLightWithoutMovingItsSource() {
        for t in [0.0, 0.25, 0.3, 0.5, 0.7, 0.75, 0.9] {
            let palette = CityPalette.sample(t: t)
            let clear = CityLighting.sample(palette: palette)
            let storm = CityLighting.sample(palette: palette, grade: Grade(o: 11, w: 3, s: 0, k: 0, d: 0, f: 0))
            XCTAssertEqual(storm.orbit, clear.orbit, "t=\(t)")
            XCTAssertLessThan(storm.ambientIntensity, clear.ambientIntensity, "t=\(t)")
            XCTAssertLessThan(storm.directionalIntensity, clear.directionalIntensity, "t=\(t)")
        }
    }

    func testPodiumBlocksLowRoadBeamsAndLetsHighLampsClearTheLip() throws {
        let sample = CityPalette.sample(t: 0)
        let state = CityWorldSimulation().frame(scape: CityDioramaFixture.scape,
            staticPaths: CityDioramaFixture.paths, date: CityDioramaFixture.snapshot.generatedAt,
            band: .street, reduceMotion: true, sample: sample)
        let slab = CityScale.plotSlabHeight
        let footprint = CGRect(x: -1, y: -1, width: 2, height: 2)

        func brightness(sourceHeight: CGFloat, material: LightReceiver.Material) throws -> Int {
            let field = CityVoxelFrame(sample: sample, frame: state, time: 0, flash: 0,
                                       cameraScale: 1, interacting: false)
            field.add(.world(SIMD3(-1.5, 0, Float(sourceHeight)), 0xFFFFFF, 4, 1, beam: 0))
            let receiver = LightReceiver(footprint: footprint, elevation: slab, material: material)
            let pixels = try renderGrayscale(center: IsoProjection.project(0, 0, slab), side: 16) { context in
                context.clip(to: receiver.path)
                field.drawPools(context: &context, receiver: receiver)
            }
            return Int(pixels.max() ?? 0)
        }

        let open = try brightness(sourceHeight: slab, material: .pavement)
        let blocked = try brightness(sourceHeight: slab, material: .podium)
        let cleared = try brightness(sourceHeight: 4 * slab, material: .podium)
        XCTAssertGreaterThan(open, 32)
        XCTAssertLessThan(blocked, open / 4)
        XCTAssertGreaterThan(cleared, open / 2)
    }

    func testProvinceNightKeepsStreetLampsLit() {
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
        renderer.gatherLights(into: field, plan: plan, frame: frame, date: date)
        let height = CGFloat(CityVoxelProps.lanternLightHeight)
        let litLamps = scape.lamps.filter { lamp in
            let anchor = IsoProjection.project(lamp.0, lamp.1, height)
            guard let query = field.lightQuery(at: anchor, surfaceZ: height, around: nil) else { return false }
            return field.lights(query, extent: 0, zRange: 0...0).contains { $0.color == 0xffad51 }
        }
        XCTAssertGreaterThan(litLamps.count, scape.lamps.count / 4, "street lamps must stay lit on the full-map view at night")
    }

    func testDaytimeSirenLeavesAsphaltAndSunShadowsIntact() throws {
        let truck = CityVehicle(id: "fire", x: 0, y: 0, kind: .ambient(direction: .init(dx: 1, dy: 0), forward: true, brightness: 1), response: .fire)
        let center = IsoProjection.project(0, 0), ground = CGRect(x: -8, y: -8, width: 16, height: 16)
        let state = CityWorldSimulation().frame(scape: CityDioramaFixture.scape, staticPaths: CityDioramaFixture.paths,
            date: CityDioramaFixture.snapshot.generatedAt, band: .street, reduceMotion: true, sample: CityPalette.sample(t: 0.5))
        func render(_ t: Double, siren: Bool, maskOnly: Bool = false) throws -> [UInt8] {
            let field = CityVoxelFrame(sample: CityPalette.sample(t: t), frame: state, time: 0, flash: 0, cameraScale: 3.2, interacting: false)
            if siren { CityVoxelVehicles.forEachLight(for: truck, headlightsOn: false) { p, color, radius, power, beam in
                field.add(.world(p, maskOnly ? 0 : color, radius, power, beam: beam)) } }
            return try renderGrayscale(center: center, side: 64) { context in
                context.fill(Path(center.citySquare(32)), with: .color(.gray))
                field.drawGround(in: &context, footprint: ground, canyon: nil) {
                    $0.fill(Path(center.citySquare(12)), with: .color(.black.opacity(0.5))) } }
        }
        let base = try render(0.5, siren: false), day = try render(0.5, siren: true), night = try render(0, siren: true)
        XCTAssertEqual(base, day)
        XCTAssertEqual(try render(0.285, siren: true, maskOnly: true), base)
        XCTAssertGreaterThan(Int(try XCTUnwrap(night.max())) - Int(try XCTUnwrap(day.max())), 24)
    }

    func testLocalPoolReducesCastShadowContrastOnlyWithinReach() throws {
        let sample = CityPalette.sample(t: 0.269)
        XCTAssertGreaterThan(sample.night, 0.25)
        let state = CityWorldSimulation().frame(scape: CityDioramaFixture.scape,
            staticPaths: CityDioramaFixture.paths, date: CityDioramaFixture.snapshot.generatedAt,
            band: .street, reduceMotion: true, sample: sample)
        let center = IsoProjection.project(0, 0)
        let side = 96, middle = side / 2

        func render(lamp: Bool) throws -> [UInt8] {
            let field = CityVoxelFrame(sample: sample, frame: state, time: 0, flash: 0,
                                       cameraScale: 1, interacting: false)
            // Black changes the cast mask but adds no light under screen blending.
            if lamp { field.add(.world(SIMD3(0, 0, 0.3), 0x000000, 2, 8)) }
            let area = CGRect(x: center.x - CGFloat(middle), y: center.y - CGFloat(middle),
                              width: CGFloat(side), height: CGFloat(side))
            let shade = CGRect(x: area.minX, y: area.minY, width: CGFloat(middle), height: area.height)
            return try renderGrayscale(center: center, side: side) { context in
                context.fill(Path(area), with: .color(.white))
                field.drawGround(in: &context, footprint: CGRect(x: -6, y: -6, width: 12, height: 12), canyon: nil) {
                    // Use an exact 8-bit alpha: a half-step rounds differently in the mask layer.
                    $0.fill(Path(shade), with: .color(.black.opacity(128.0 / 255)))
                }
            }
        }

        let unlit = try render(lamp: false), lit = try render(lamp: true)
        let row = middle * side + middle
        let nearShadow = row - 3, nearClear = row + 3, farShadow = row - 32, farClear = row + 32
        let unlitContrast = Int(unlit[nearClear]) - Int(unlit[nearShadow])
        let litContrast = Int(lit[nearClear]) - Int(lit[nearShadow])
        XCTAssertGreaterThan(unlitContrast, 32)
        XCTAssertLessThan(litContrast, unlitContrast - 16)
        XCTAssertEqual(lit[nearClear], unlit[nearClear])
        XCTAssertEqual(lit[farShadow], unlit[farShadow])
        XCTAssertEqual(lit[farClear], unlit[farClear])
    }

    private func renderGrayscale(center: CGPoint, side: Int,
                                 draw: @escaping (inout CityInk) -> Void) throws -> [UInt8] {
        let size = CGFloat(side)
        let canvas = CityInk.image(size: CGSize(width: size, height: size), scale: 1) { context in
            context.translateBy(x: size / 2 - center.x, y: size / 2 - center.y)
            draw(&context)
        }
        let image = try XCTUnwrap(canvas)
        var bytes = [UInt8](repeating: 0, count: side * side)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: side, height: side,
                bitsPerComponent: 8, bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
            context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        }
        return bytes
    }

}

@MainActor
final class CityUnifiedShadowsTests: XCTestCase {
    func testDaylightCastsOppositeThePixelLightAndWetWeatherLeavesContact() {
        for t in [0.76, 0.90, 0.05, 0.23, 0.25, 0.32, 0.5, 0.69, 0.75] {
            let sample = CityPalette.sample(t: t)
            let light = CityLighting.sample(palette: sample)
            let sky = light.orbit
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
            let storm = CityLighting.sample(palette: sample, grade: Grade(o: 11, w: 3, s: 0, k: 0, d: 0, f: 0))
            let rain = CityLighting.sample(palette: sample, grade: Grade(o: 11, w: 2, s: 0, k: 0, d: 0, f: 0))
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

    func testSunCastHasSolidCoverageAndFadesWithLighting() throws {
        let day = CityPalette.sample(t: 0.5), clear = CityLighting.sample(palette: day)
        var slab = CityVoxelStack()
        slab.box(-60, -60, 0, 120, 120, 10, 0xFFFFFF)
        func assertCast(_ light: CityLighting.Sample, layer: CityVoxelStack.ShadowLayer, alpha: UInt8,
                        file: StaticString = #filePath, line: UInt = #line) throws {
            // At this elevation the contact layer contributes no ink.
            let cast = try XCTUnwrap(slab.shadow(lighting: light, elevation: 24, layer: layer), file: file, line: line)
            let image = cast.image, data = try XCTUnwrap(image.dataProvider?.data, file: file, line: line) as Data
            let ax = Int(cast.anchor.x), ay = Int(cast.anchor.y)
            for offset in [0, 4] {
                let tile = (0..<16).map { i in
                    data[(ay + offset + i / 4) * image.bytesPerRow + (ax + offset + i % 4) * 4 + 3]
                }
                XCTAssertEqual(tile, Array(repeating: alpha, count: 16), "No gaps inside the cast", file: file, line: line)
            }
            XCTAssertEqual(data[3], 0, "The corner outside the projected silhouette stays clear", file: file, line: line)
        }

        let smoky = CityLighting.sample(palette: day, smoke: 1)
        let clearAlpha = UInt8((clear.shadowOpacity * 255).rounded())
        let smokyAlpha = UInt8((smoky.shadowOpacity * 255).rounded())
        XCTAssertGreaterThan(smokyAlpha, 0)
        XCTAssertLessThan(smokyAlpha, clearAlpha)
        try assertCast(clear, layer: .opaqueCast, alpha: 255)
        try assertCast(smoky, layer: .opaqueCast, alpha: 255)
        try assertCast(clear, layer: .combined, alpha: clearAlpha)
        try assertCast(smoky, layer: .combined, alpha: smokyAlpha)
        XCTAssertNil(slab.shadow(lighting: CityLighting.sample(palette: day, grade: Grade(o: 11, w: 2, s: 0, k: 0, d: 0, f: 0)), layer: .opaqueCast))
        XCTAssertNil(slab.shadow(lighting: CityLighting.sample(palette: CityPalette.sample(t: 0)), layer: .opaqueCast))
    }

    func testShroudBuriesLowMasonryWithoutTintingACapAboveTheFog() throws {
        let sample = CityPalette.sample(t: 0.5)
        var stack = CityVoxelStack()
        stack.box(-12, -12, 0, 24, 24, 16, 0x8D4231)
        stack.box(-12, -12, 320, 24, 24, 16, 0x8D4231)
        func render(_ fog: Int?) throws -> (CGImage, Data) {
            let image = CityVoxelCache.shared.sprite(key: "shroud-test-masonry", angle: 0, sample: sample,
                lights: [], grade: .clear, flash: 0, fogDatum: fog) { stack.rasterize() }.image
            return (image, try XCTUnwrap(image.dataProvider?.data) as Data)
        }
        let (clear, original) = try render(nil), (_, mist) = try render(0)
        let split = clear.height / 2 * clear.bytesPerRow
        XCTAssertEqual(original.prefix(split), mist.prefix(split), "roof above the fog stays clear")
        for i in stride(from: split + 3, to: mist.count, by: 4) { XCTAssertEqual(original[i], mist[i]) }
        let buried = stride(from: split, to: mist.count, by: 4).filter { original[$0 + 3] != 0 }
        XCTAssertFalse(buried.isEmpty)
        XCTAssertGreaterThan(buried.filter { Int(mist[$0 + 2]) - Int(original[$0 + 2]) > 20 }.count, buried.count * 3 / 4)
    }

    func testContactAloneShrinksAndFadesAsFeetLift() throws {
        let light = CityLighting.sample(palette: CityPalette.sample(t: 0.5))
        var stack = CityVoxelStack(baseZ: 25)
        stack.box(-10, -12, 25, 20, 24, 40, 0xFFFFFF)
        stack.box(-10, -12, 25, 20, 24, 10, 0xFFFFFF)
        let ground = coverage(try XCTUnwrap(stack.shadow(lighting: light, layer: .contact)).image)
        let hop = coverage(try XCTUnwrap(stack.shadow(lighting: light, elevation: 12, layer: .contact)).image)
        XCTAssertGreaterThan(ground.count, hop.count)
        XCTAssertGreaterThan(try XCTUnwrap(ground.first), try XCTUnwrap(hop.first))
        XCTAssertNil(stack.shadow(lighting: light, elevation: 26, layer: .contact))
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

    func testLateHeadlightsReachPreviouslyQueriedCellsWithoutRelightingDistantRows() throws {
        let frame = CityWorldSimulation().frame(scape: CityDioramaFixture.scape, staticPaths: CityDioramaFixture.paths,
                                                date: Date(timeIntervalSince1970: 1_700_000_000),
                                                band: .province, reduceMotion: false)
        let field = CityVoxelFrame(sample: CityPalette.sample(t: 0.9), frame: frame, time: 0,
                                   flash: 0, cameraScale: 1, interacting: false)
        let east = IsoProjection.project(64, -8), west = IsoProjection.project(-8, -8)
        field.add(.world(SIMD3(64, -8, 0), 0xFFEEDD, 3, 2))
        let lamp = try XCTUnwrap(field.lightQuery(at: east, surfaceZ: 0, around: nil))
        XCTAssertNil(field.lightQuery(at: west, surfaceZ: 0, around: nil))
        field.add(.world(SIMD3(-8, -8, 0), 0xFFDDEE, 3, 2))
        let westQuery = try XCTUnwrap(field.lightQuery(at: west, surfaceZ: 0, around: nil))
        XCTAssertEqual(field.lights(westQuery, extent: 0, zRange: 0...0).map(\.color), [0xFFDDEE])
        field.add(.world(SIMD3(-8, -8, 0), 0xDDFFEE, 3, 2))
        let lit = try XCTUnwrap(field.lightQuery(at: west, surfaceZ: 0, around: nil))
        XCTAssertEqual(field.lights(lit, extent: 0, zRange: 0...0).map(\.color), [0xFFDDEE, 0xDDFFEE])
        XCTAssertNotEqual(lit.revision, westQuery.revision)
        XCTAssertEqual(field.lightQuery(at: east, surfaceZ: 0, around: nil)?.revision, lamp.revision)
    }

    func testCanyonFloorLightsCannotDisplaceARoofEmitterAtTheSameXY() throws {
        let scape = CityDioramaFixture.scape, paths = CityDioramaFixture.paths
        let frame = CityWorldSimulation().frame(scape: scape, staticPaths: paths,
                                                date: Date(timeIntervalSince1970: 1_700_000_000),
                                                band: .street, reduceMotion: false)
        let field = CityVoxelFrame(sample: CityPalette.sample(t: 0.9), frame: frame, time: 0,
                                   flash: 0, cameraScale: 1, interacting: false)
        for i in 0..<5 {
            field.add(.world(SIMD3(2, 8, -16), 0x00EE00 + UInt32(i), 4, 4))
        }
        field.add(.world(SIMD3(2, 8, 8), 0xFFDDEE, 2, 1))
        let deck = try XCTUnwrap(field.lightQuery(at: IsoProjection.project(2, 8, 3.5), surfaceZ: 3.5, around: nil))
        XCTAssertTrue(field.lights(deck, extent: 0, zRange: 0...0).isEmpty)
        XCTAssertEqual(field.lights(deck, extent: 0, zRange: 0...5).map(\.color), [0xFFDDEE])
        let floor = try XCTUnwrap(field.lightQuery(at: IsoProjection.project(2, 8, -16), surfaceZ: -16, around: nil))
        let below = field.lights(floor, extent: 0, zRange: 0...0)
        XCTAssertEqual(below.count, 4)
        XCTAssertFalse(below.contains { $0.color == 0xFFDDEE })
    }

}

@MainActor
final class CityVoxelLightingTests: XCTestCase {
    private func block() -> CityVoxelStack {
        var stack = CityVoxelStack()
        stack.box(-12, -12, 0, 24, 24, 42, 0xBAA892, material: .stone)
        return stack
    }

    private let cache = CityVoxelCache()
    private var spriteID = 0

    private func pixels(_ buffer: CityVoxelBuffer, at t: Double, lights: [CityPixelLight] = [],
                        storm: Bool = false, flash: Bool = false) -> Data {
        spriteID += 1
        let stamp = cache.sprite(key: "test.\(spriteID)", angle: 0, sample: CityPalette.sample(t: t),
                                 lights: lights, grade: .fixture(storm: storm), flash: flash ? 2 : 0,
                                 modelScale: buffer.modelScale, stride: buffer.stride) { buffer }
        return stamp.image.dataProvider!.data! as Data
    }

    func testFlatReceiverMatchesVoxelAtEveryRasterPitchAndInRain() {
        let chip = CityVoxelPixel(color: 0xA79886, alpha: 255, normal: SIMD3(0, 0, 1), z: 0,
                                  material: .hardscape, ao: 0, emission: 0, rim: 0)
        for (t, storm) in [(0.5, false), (0.765, false), (0.92, false), (0.92, true)] {
            let sample = CityPalette.sample(t: t), grade = Grade.fixture(storm: storm)
            let ink = CityPixelLighting.Sky(sample, grade: grade.plate, peak: 16).surface(cityRGB(Int(chip.color)))
            let channels = [ink.r, ink.g, ink.b].map { UInt8(clamping: Int($0.rounded())) }
            for pitch in [1, 2, 4] {
                let stamp = cache.sprite(key: "material", angle: 0, sample: sample, lights: [], grade: grade, flash: 0, stride: pitch) {
                    CityVoxelBuffer(width: 1, height: 1, anchor: .zero, pixels: [chip], stride: pitch)
                }
                XCTAssertEqual(Array((stamp.image.dataProvider!.data! as Data).prefix(3)), channels,
                               "t=\(t), storm=\(storm), stride=\(pitch)")
            }
        }
    }

    func testChangingSolarAltitudeOrChillInvalidatesBothGroundTiers() throws {
        let camera = CityCamera(scale: 1.25, translation: .zero)
        func plate(_ sunPeak: Double, chill: Int = 0) -> CityBaseRenderKey {
            .make(geometrySignature: "city", viewport: CGSize(width: 460, height: 403), displayScale: 2,
                  paletteBucket: 48, camera: camera, band: .street,
                  grade: Grade(o: 0, w: 0, s: 0, k: chill, d: 0, f: 0),
                  content: CGRect(x: -4000, y: -4000, width: 8000, height: 8000), sunPeak: sunPeak)
        }
        let noon = plate(1), low = plate(0.5), cold = plate(0.5, chill: 3)
        XCTAssertFalse(noon.hasSamePaint(as: low))
        XCTAssertFalse(low.hasSamePaint(as: cold))
        let overview = try XCTUnwrap(CityBaseDemand(overview: cold, fit: 0.15))
        XCTAssertTrue(overview.key.sameLight(as: cold))
        XCTAssertFalse(overview.key.sameLight(as: noon))
    }

    func testSnowRecolorsCachedMeadowAndFoliageAtDayAndNight() {
        func grade(_ day: Double, snow: Double) -> Grade {
            let f = CityPalette.foliage(dayOfYear: day)
            return Grade.clear.approach(0, 0, snow, 0, 0, max(f.autumn, f.dormant * 2 / 3), dayOfYear: day)
        }
        let summer = grade(200, snow: 0), winter = grade(15, snow: 1)
        for material in [CityVoxelMaterial.meadow, .foliage] {
            let pixel = CityVoxelPixel(color: 0x6E994D, alpha: 255, normal: SIMD3(0, 0, 1), z: 0,
                                       material: material, ao: 0, emission: 0, rim: 0)
            let buffer = CityVoxelBuffer(width: 1, height: 1, anchor: CGPoint(x: 0.5, y: 0.5), pixels: [pixel])
            for t in [0.5, 0.95] {
                func top(_ grade: Grade) -> [Int] {
                    let stamp = cache.sprite(key: "verge.\(material)", angle: 0, sample: CityPalette.sample(t: t),
                                             lights: [], grade: grade, flash: 0, modelScale: buffer.modelScale,
                                             stride: buffer.stride) { buffer }
                    return (stamp.image.dataProvider!.data! as Data).prefix(3).map(Int.init)
                }
                let grass = top(summer), snow = top(winter)
                XCTAssertGreaterThan(snow.reduce(0, +), grass.reduce(0, +))
                XCTAssertLessThanOrEqual(snow[1], max(snow[0], snow[2]) + 8)
                XCTAssertEqual(top(summer), grass)
            }
        }
    }

    func testDaylightFavorsTheRoofAtNoonAndChangesTheLitFacade() {
        func surface(_ normal: SIMD3<Float>) -> CityVoxelBuffer {
            let pixel = CityVoxelPixel(color: 0xA79886, alpha: 255, normal: normal, z: 0,
                                       material: .matte, ao: 0, emission: 0, rim: 0)
            return CityVoxelBuffer(width: 1, height: 1, anchor: CGPoint(x: 0.5, y: 0.5), pixels: [pixel])
        }
        func brightness(_ surface: CityVoxelBuffer, at t: Double, storm: Bool = false) -> Int {
            pixels(surface, at: t, storm: storm).prefix(3).reduce(0) { $0 + Int($1) }
        }

        let roof = surface(SIMD3(0, 0, 1)), east = surface(SIMD3(1, 0, 0)), south = surface(SIMD3(0, 1, 0))
        XCTAssertGreaterThan(brightness(roof, at: 0.5), brightness(east, at: 0.5))
        XCTAssertGreaterThan(brightness(roof, at: 0.5), brightness(south, at: 0.5))
        XCTAssertLessThan(brightness(roof, at: 0.5, storm: true), brightness(roof, at: 0.5))
        XCTAssertGreaterThan(brightness(east, at: 0.34), brightness(south, at: 0.34))
        XCTAssertGreaterThan(brightness(south, at: 0.735), brightness(east, at: 0.735))
    }

    func testPointLightUsesWorldDistanceAcrossRasterScalesAndRejectsBackFaces() {
        // Keep the emitter on the cache's position grid; only the raster scale changes.
        let lamp = CityPixelLight(position: SIMD3(128, -24, 96), color: 0x459FFF, radius: 40, intensity: 1)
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
        XCTAssertGreaterThan(Int(lit[1]), Int(plain[1]) + 70)
        XCTAssertGreaterThan(lit[0], lit[2])
        func bounce(_ z: Float) -> Data {
            pixels(surface(), at: 0, lights: [CityPixelLight(position: SIMD3(0, 0, z), color: 0x459FFF, radius: 40, intensity: 1)])
        }
        XCTAssertGreaterThan(bounce(4)[2], bounce(28)[2])
        XCTAssertGreaterThan(bounce(28)[2], plain[2])
        XCTAssertEqual(bounce(40), plain)
        let edge = surface(rim: 255)
        XCTAssertGreaterThan(pixels(edge, at: 0, storm: true, flash: true)[2], pixels(edge, at: 0, storm: true)[2])
    }

    func testBusyPavilionWindowsPrintWarmAtProvinceStride() throws {
        let scape = CityDioramaFixture.scape, sample = CityPalette.sample(t: 0.86)
        let candidates = scape.plots.lazy.filter { !$0.isCivic && ($0.mode == .lit || $0.mode == .half) }.compactMap { plot in
            BuildingPlan.plans(for: plot, stage: CityDensity.stageCount, ruin: nil)
                .filter { $0.operational && $0.id.slot != 0 && plot.buildings[$0.id.slot].revealStage == 0 }
                .max { $0.rooms.count < $1.rooms.count }.map { (plot, $0) }
        }
        let (plot, plan) = try XCTUnwrap(candidates.max { $0.1.rooms.count < $1.1.rooms.count })
        let slot = plan.id.slot, building = plot.buildings[slot], paths = CityDioramaFixture.paths
        let other = try XCTUnwrap(scape.plots.first { !$0.isCivic && $0.mode == .vacant && $0.buildings.indices.contains(slot) })
        let world = CityWorldSimulation(), date = CityDioramaFixture.snapshot.generatedAt
        world.reconcile(scape: scape, date: date, reduceMotion: true)
        var renderer = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: true)
        renderer.buildingPlans = Dictionary(uniqueKeysWithValues: [plot, other].flatMap {
            BuildingPlan.plans(for: $0, stage: CityDensity.stageCount, ruin: nil).map { ($0.id, $0) }
        })
        func frame(busy: Float, after age: TimeInterval) -> CityVoxelFrame {
            world.benchmarkInputs = { state, _ in state.plots[plot.id]?.pressure.busy = busy; state.plots[plot.id]?.pressure.vram = busy }
            let state = world.frame(scape: scape, staticPaths: paths, date: date + age,
                                    band: .province, reduceMotion: true, sample: sample)
            renderer.power = state.directives.power
            return CityVoxelFrame(sample: sample, frame: state, time: 0, flash: 0, cameraScale: 0.5, interacting: false)
        }
        renderer.voxelFrame = frame(busy: 0.95, after: 1)
        // The cached plan is for another reveal stage, but the building must still resolve to its own slot.
        let active = renderer.voxelPavilion(plot, building, sample, 0)
        XCTAssertEqual(active.plan.id, plan.id)
        XCTAssertEqual(active.activity.emission.litCount, plan.rooms.count)
        let neighbor = renderer.voxelPavilion(other, other.buildings[slot], sample, 0)
        XCTAssertEqual(neighbor.plan.id, BuildingID(plotID: other.id, slot: slot))
        XCTAssertEqual(neighbor.activity.emission.litCount, 0, "A busy pavilion must not light an adjacent slot with the same index")
        let lights = renderer.voxelBuildingLights(for: plot, building: building, sample: sample)
        XCTAssertTrue(lights.dropFirst().contains { $0.position.z < $0.radius && $0.intensity > 0.20 },
                      "A busy room should cast a warm pool down to the sidewalk")
        let idle = try XCTUnwrap(scape.plots.first { !$0.isCivic && $0.mode == .vacant && !$0.buildings.isEmpty })
        XCTAssertTrue(renderer.voxelBuildingLights(for: idle, building: idle.buildings[0], sample: sample).isEmpty)
        renderer.voxelFrame = frame(busy: 0, after: 2)
        let underused = renderer.voxelPavilion(plot, building, sample, 0)
        XCTAssertEqual(underused.activity.emission.litCount, plan.rooms.count, "Low utilization must not turn off an allocation")
        let shell = active.stack(building: building, layer: .shell), model = shell.rasterize(stride: 6)

        func render(_ id: String) -> Data {
            let economy = renderer.power.economy(id)
            var stack = shell
            stack.tenancy(economy)
            return cache.sprite(key: "pavilion-night" + economy.key, angle: 0, sample: sample, lights: [], grade: .clear, flash: 0,
                                stride: model.stride, emission: .empty) { stack.rasterize(stride: 6) }.image.dataProvider!.data! as Data
        }
        let on = render(plot.id), off = render(other.id)
        let panes = model.pixels.indices.filter {
            let p = model.pixels[$0]
            return p.material == .glass && p.emissionGroup > 0 && Int(p.emissionGroup) <= plan.rooms.count
        }
        XCTAssertGreaterThan(panes.count, 12)
        let warm = panes.filter { i in
            let r = i * 4
            return on[r] > 180 && Int(on[r]) - Int(on[r + 2]) > 35 && Int(on[r]) - Int(off[r]) > 75
        }
        XCTAssertGreaterThan(warm.count, panes.count / 3, "Busy volumes must read warmly at full-map LOD")
        XCTAssertFalse(panes.contains { off[$0 * 4] > 140 }, "Vacant glazing must remain dark")
        XCTAssertEqual(render(plot.id), on, "The same shell must retain distinct active and vacant stamps")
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
        XCTAssertGreaterThan(Int(beam(0)[0]), Int(dark[0]) + 40)
        XCTAssertEqual(beam(64), dark)
        XCTAssertEqual(beam(128), dark)
        XCTAssertEqual(beam(192), dark)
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

    func testRelightingVoxelFacesPreservesSilhouetteAcrossHeadings() {
        var model = block()
        model.box(3, -9, 42, 6, 18, 7, 0x5E7493, material: .slate)
        let lamp = CityPixelLight(position: SIMD3(20, 14, 46), color: 0x459FFF, radius: 32, intensity: 1)
        for heading in [0, 4, 8, 12] {
            let buffer = model.rasterize(angle: heading)
            let day = pixels(buffer, at: 0.5)
            let night = pixels(buffer, at: 0, lights: [lamp])
            XCTAssertNotEqual(day, night)
            XCTAssertTrue(buffer.pixels.contains { $0.alpha > 0 && $0.rim > 0 && $0.z > 0 })
            let alpha = buffer.pixels.map(\.alpha)
            XCTAssertEqual(stride(from: 3, to: day.count, by: 4).map { day[$0] }, alpha)
            XCTAssertEqual(stride(from: 3, to: night.count, by: 4).map { night[$0] }, alpha)
        }
    }

}

extension Grade {
    static func fixture(storm: Bool) -> Grade { storm ? Grade(o: 11, w: 3, s: 0, k: 0, d: 0, f: 0) : .clear }
}

@MainActor
final class HospitalLightingTests: XCTestCase {
    func testHospitalFitsBundledDistrictsWithoutTouchingReservedGround() throws {
        let epoch = CityDioramaFixture.snapshot.generatedAt
        for fixture: CityScenario.Fixture in [.colby, .demo, .civic] {
            let scape = CityScape.build(snapshot: CityScenario.fixture(fixture, date: epoch))
            let land = scape.groundBounds, occupancy = WorldSpace.Statics(scape: scape)
            let titan = CityVoxelTitan.center(in: land, civicPlots: scape.plots.filter(\.isCivic))
            let titanZone = CityVoxelTitan.resting.worldBox(at: titan).footprint.cityInset(-6)
            let blocked = [titanZone, CityVoxelGolemMeadow.footprint(center: titanZone.cityCenter)]
            let site = try XCTUnwrap(CityHospitalSite.choose(scape: scape, land: land, occupancy: occupancy, excluding: blocked), fixture.rawValue)
            XCTAssertTrue(land.contains(site.bounds))
            XCTAssertFalse(blocked.contains(where: site.bounds.intersects))
            XCTAssertTrue(occupancy.isClear(rect: site.bounds, blockedBy: [.road, .avenue, .river, .bridge, .building, .terrain]))
        }
    }

    func testDepotCanopyStaysOffHospitalAndTriageGround() throws {
        for fixture: CityScenario.Fixture in [.colby, .demo, .civic] {
            let scape = CityScape.build(snapshot: CityScenario.fixture(fixture, date: CityDioramaFixture.snapshot.generatedAt))
            let paths = CitySceneStaticPaths(scape: scape)
            let hospital = try XCTUnwrap(paths.hospitalSites.first, fixture.rawValue)
            let routes = try XCTUnwrap(paths.pathGraph.depotRoutes), depot = routes.depot
            if let gate = scape.worksGateBox {
                let silhouette = hospital.bounds.cityBox(0, CityHospitalSite.projectedHeight).projectedBounds
                XCTAssertFalse(gate.projectedBounds.cityInset(-2).intersects(silhouette), fixture.rawValue)
            }
            XCTAssertFalse(depot.isNull, fixture.rawValue)
            let canopy = routes.canopy
            // A SwiftUI Path wrapping a disjoint boolean operation isn't itself
            // empty; the resulting Core Graphics path has zero elements.
            XCTAssertFalse(canopy.top.cgPath.isEmpty || canopy.underside.cgPath.isEmpty)
            for area in [hospital.lawn, hospital.building, hospital.apron] {
                XCTAssertFalse(depot.intersects(area), "\(fixture) depot overlaps \(area)")
                let projection = area.cityBox(0, CityHospitalSite.projectedHeight).projectedHull
                XCTAssertTrue(canopy.top.intersection(projection).cgPath.isEmpty, "\(fixture) canopy projects over \(area)")
                XCTAssertTrue(canopy.underside.intersection(projection).cgPath.isEmpty, "\(fixture) canopy underside projects over \(area)")
            }
        }
    }

    func testFrontageFollowsStreetAndTriageSpillsWithoutRepeatingSeats() {
        for street in [CGVector(dx: 0, dy: 1), CGVector(dx: -1, dy: 0), CGVector(dx: 0, dy: -1), CGVector(dx: 1, dy: 0)] {
            let site = CityHospitalSite.make(center: CGPoint(x: 51, y: -37), street: street, hospital: 7)
            let apron = site.apron.cityCenter, building = site.buildingCenter
            XCTAssertGreaterThan((apron.x - building.x) * street.dx + (apron.y - building.y) * street.dy, 0)
            XCTAssertTrue(site.bounds.contains(site.building))
            XCTAssertTrue(site.bounds.contains(site.lawn))
            XCTAssertTrue(site.bounds.contains(site.apron))
            XCTAssertEqual(site.bays.count, 3)
            for i in site.bays.indices { XCTAssertTrue(site.apron.contains(site.stall(i))) }
            let fleet = CityMedicine(sites: [.hospital(site, portal: .zero)], seed: 0).ambulances
            for a in fleet {
                let hull = CityVoxelVehicles.footprint(center: a.p, heading: a.heading,
                    length: CityScale.world(CityVoxelVehicles.AmbulanceBar.lengthTexels),
                    width: CityScale.world(CityVoxelVehicles.AmbulanceBar.widthTexels))
                XCTAssertTrue(site.stall(a.bay).contains(hull), "Parked chassis must stay inside its own painted stall")
                XCTAssertGreaterThan(a.heading.dx * street.dx + a.heading.dy * street.dy, 0.99)
            }
            let centers = (0...400).map(site.cell)
            XCTAssertEqual(Set(centers.map { SIMD2(Double($0.x), Double($0.y)) }).count, centers.count)
            XCTAssertTrue(site.lawn.contains(centers[0]))
            XCTAssertFalse(site.bounds.contains(centers[400]))
            XCTAssertEqual(site.spill.cell(400).closure, "triage:7:400")
        }
    }

    func testHospitalHasAnEmissiveSideCrossFromEveryQuarterTurn() {
        let hospital = CityVoxelCivic.hospital(.init(occupancy: 0.6))
        for angle in [0, 4, 8, 12] {
            let sprite = hospital.rasterize(angle: angle, stride: 3)
            XCTAssertTrue(sprite.pixels.contains {
                $0.color == CityVoxelCivic.Hospital.crossRed && $0.emission > 0 && $0.normal.z == 0
            }, "quarter turn \(angle) must show an emissive cross on a side, not just on the top")
        }
    }

    func testLanternNeverBlacksOutAndStopsPulsingUnderReduceMotion() {
        func intensity(_ night: Double, _ overload: Double, _ time: Double, still: Bool = false) -> Float {
            CityMedicalLights.lantern(at: .zero, night: night, overload: overload, time: time, reduceMotion: still).intensity
        }
        XCTAssertEqual(intensity(0, 1, 0.75), 0.25 * 0.85, accuracy: 0.0001)
        XCTAssertEqual(intensity(1, 0, 0.4), 1.08, accuracy: 0.0001)
        XCTAssertEqual(intensity(1, 1, 0.25), 1.15, accuracy: 0.0001)
        XCTAssertEqual(intensity(0.5, 1, 0.75, still: true), intensity(0.5, 1, 0.25, still: true))
        XCTAssertEqual(intensity(0.5 - 0.00001, 1, 0.75), intensity(0.5 + 0.00001, 1, 0.75), accuracy: 0.0001)
    }

    func testFloodlightAimsAtLawnAndUsesNarrowerConeThanHeadlights() throws {
        let target = CGPoint(x: 10, y: 0)
        let light = CityMedicalLights.floodlight(at: .zero, toward: target, level: 0.5, night: 1)
        let beam = CityPixelLight.direction(beam: try XCTUnwrap(light.beamHeading))
        let offAxis = SIMD3<Float>(-2, -0.8, 0) // 22°: inside the default 28° half-angle, outside the 19° floodlight.
        XCTAssertEqual(CityPixelLighting.aperture(beam, offAxis, 4, slope: light.coneSlope), 0)
        XCTAssertGreaterThan(CityPixelLighting.aperture(beam, offAxis, 4), 0)
        XCTAssertGreaterThan(CityPixelLighting.aperture(beam, SIMD3(-2, 0, 0), 4, slope: light.coneSlope), 0)
        XCTAssertEqual(light.intensity, 0.5)
        XCTAssertEqual(CityMedicalLights.floodlight(at: .zero, toward: target, level: 0.5, night: 0.2).intensity, 0)
    }

    func testBurnoutDeepensBeaconWithoutResettingPulseAndHearthCanHoldStill() {
        func beacon(_ depth: Double) -> CityPixelLight {
            CityMedicalLights.burnoutBeacon(at: .zero, beta: depth, scale: depth, time: 137.13, night: 1, reduceMotion: false)
        }
        XCTAssertEqual(beacon(1).color, 0xFFB020)
        XCTAssertEqual(beacon(4).color, 0xFF3B30)
        XCTAssertLessThan(beacon(2.5).color, beacon(1).color)
        XCTAssertGreaterThan(beacon(2.5).color, beacon(4).color)
        XCTAssertEqual(beacon(2 - 0.00001).intensity, beacon(2 + 0.00001).intensity, accuracy: 0.0001)

        func hearth(_ time: Double, still: Bool = false) -> CityPixelLight {
            CityMedicalLights.hearth(at: .zero, flame: 0.7, time: time, night: 1, reduceMotion: still)
        }
        XCTAssertGreaterThan(hearth(1.0 / 24).intensity, hearth(3.0 / 24).intensity)
        XCTAssertEqual(hearth(1.0 / 24).intensity, hearth(5.0 / 24).intensity, accuracy: 0.0001)
        XCTAssertEqual(hearth(1.0 / 24, still: true), hearth(3.0 / 24, still: true))
    }
}

@MainActor
final class BrakeLightTests: XCTestCase {
    func testYieldingHazardsLeaveTheRearRedAndDoNotDoubleTheBrakePool() {
        for angle in 0..<16 {
            let yaw = CGFloat(angle) * .pi / 8
            let d = CGVector(dx: cos(yaw), dy: sin(yaw))
            let car = CityVehicle(id: "yield", x: 0, y: 0, kind: .commute(CalmCityStyle.ink),
                                  voxelDirection: d, braking: true, yieldingToResponse: true)
            var headlights = 0, indicators = 0
            CityVoxelVehicles.forEachLight(for: car, headlightsOn: true, hazardOn: true) { p, rgb, radius, _, beam in
                let forward = CGFloat(p.x) * d.dx + CGFloat(p.y) * d.dy
                if forward < 0 {
                    XCTAssertGreaterThan((rgb >> 16) & 255, 3 * ((rgb >> 8) & 255))
                    if beam == nil {
                        indicators += 1
                        XCTAssertLessThan(radius, Float(car.roadStyle.width / 2))
                    }
                } else if beam != nil { headlights += 1 }
            }
            XCTAssertEqual(headlights, 2)
            XCTAssertEqual(indicators, 2)
        }
    }
    func testRoadLampsProjectOppositeBeamsAndBrakingIntensifiesOnlyTheRear() throws {
        var car = CityVehicle(id: "car", x: 0, y: 0, kind: .commute(RGB(r: 120, g: 150, b: 160)),
                              voxelDirection: CGVector(dx: 1, dy: 1))
        let front = CityPixelLight.beamSteps / 8 // (1, 1) is a 45° heading.
        let rear = front + CityPixelLight.beamSteps / 2
        func beams(_ car: CityVehicle, headlightsOn: Bool) -> [Int: SIMD2<Float>] {
            var result: [Int: SIMD2<Float>] = [:]
            CityVoxelVehicles.forEachLight(for: car, headlightsOn: headlightsOn) { _, _, radius, power, heading in
                if let heading { result[heading] = SIMD2(radius, power) }
            }
            return result
        }
        let cruising = beams(car, headlightsOn: true)
        XCTAssertEqual(Set(cruising.keys), [front, rear])
        let tail = try XCTUnwrap(cruising[rear])
        let head = try XCTUnwrap(cruising[front])
        XCTAssertLessThan(tail.x, head.x)
        XCTAssertLessThan(tail.y, head.y)

        car.braking = true
        let braking = beams(car, headlightsOn: true)
        let brake = try XCTUnwrap(braking[rear])
        XCTAssertEqual(braking[front], head)
        XCTAssertGreaterThan(brake.x, tail.x)
        XCTAssertGreaterThan(brake.y, tail.y)
        XCTAssertEqual(beams(car, headlightsOn: false), [rear: brake])
    }
}
