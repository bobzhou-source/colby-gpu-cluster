import AVFoundation
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class NativeCaptureTests: XCTestCase {
    func testVacantPreviewUsesRealIdleAgesOnFirstPoll() throws {
        let snapshot = CityRenderHarness.vacantSnapshot(date: Date(timeIntervalSince1970: 1_788_998_400))
        let world = CityWorldSimulation(), scape = CityScape.build(snapshot: snapshot)
        world.reconcile(scape: scape, date: snapshot.generatedAt, reduceMotion: false, observation: .init(snapshot: snapshot))
        let expected: [String: AbandonmentStage] = ["n8": .weathered, "n2": .overgrown, "n10": .derelict, "n16": .reclaimed]
        for (host, stage) in expected {
            let plot = try XCTUnwrap(scape.plots.first { $0.node.name == host })
            XCTAssertEqual(world.sites[plot.id]?.abandonment, stage, host)
        }
    }

    func testMeteorPreviewHandsOffOneSiteAndLeavesAnotherInOutbreak() throws {
        let now = Date(timeIntervalSince1970: 1_788_998_400), world = CityWorldSimulation()
        var previous: ClusterSnapshot?
        var current = try CityRenderHarness.replay("meteor", at: now, prior: &previous)
        var prior = try XCTUnwrap(previous)
        prior.generatedAt = now - 12
        let map = CityScape.build(snapshot: current), paths = CitySceneStaticPaths(scape: map)
        world.reconcile(scape: map.updatingActivity(from: prior), date: prior.generatedAt, reduceMotion: true, observation: .init(snapshot: prior))
        world.reconcile(scape: map, date: now, reduceMotion: false, observation: .init(snapshot: current))
        let scene = world.frame(scape: map, staticPaths: paths, date: now + 5, band: .city, reduceMotion: false)
        let handoff = try XCTUnwrap(scene.fantasy.meteors.first { $0.handoff }?.plotID)
        let outbreak = try XCTUnwrap(scene.fantasy.meteors.first { !$0.handoff }?.plotID)
        XCTAssertEqual(scene.directives.world.containments[outbreak]?.phase, .spreading)
        XCTAssertNil(scene.directives.world.containments[handoff])
        let waiting = try XCTUnwrap(current.pending.first)
        XCTAssertTrue(CityRenderHarness.promoteHandoff(&current, prior: prior))
        XCTAssertEqual(current.nodes.first { $0.name == "n7" }?.jobs.first?.id, waiting.id)
        XCTAssertFalse(CityRenderHarness.promoteHandoff(&current, prior: prior))
    }

    func testThermalStrikeStopsTrafficAndWaterReachesTheBreach() throws {
        let start = Date(timeIntervalSince1970: 1_788_998_380)
        var previous: ClusterSnapshot?
        let snapshot = try CityRenderHarness.replay("thermal", at: start, prior: &previous)
        let city = CityScape.build(snapshot: snapshot), paths = CitySceneStaticPaths(scape: city), world = CityWorldSimulation()
        world.reconcile(scape: city, date: start, reduceMotion: false, observation: .init(snapshot: snapshot, telemetry: try XCTUnwrap(snapshot.telemetry)))
        func sample(_ t: Double) -> CityFrameState {
            world.frame(scape: city, staticPaths: paths, date: start + t, band: .street, reduceMotion: false,
                        moodOverride: world.mood.withWeatherTier(.calm))
        }
        let warning = sample(0.1)
        let id = try XCTUnwrap(warning.kaiju.strike)
        let call = (plotID: id.plotID, point: try XCTUnwrap(warning.kaiju.target))
        XCTAssertTrue(warning.directives.world.fires.isEmpty)
        XCTAssertNil(warning.agents.first { $0.duty == .fire })
        XCTAssertFalse(warning.vehicles.ambient.contains { $0.response == .fire })
        let sprint = sample(0.5)
        let people = sprint.agents.filter { $0.state == .sprintPanic && CGPoint(x: $0.x, y: $0.y).cityDistance(call.point) < 16 }
        let escape = sample(1.2)
        let escaped = people.filter { a in
            guard let b = escape.agents.first(where: { $0.id == a.id }) else { return false }
            return CGPoint(x: b.x, y: b.y).cityDistance(call.point) > CGPoint(x: a.x, y: a.y).cityDistance(call.point) + 0.25
        }
        XCTAssertGreaterThanOrEqual(escaped.count, 2, "Pedestrians must move away, not just change pose")
        let shot = sample(2.4)
        let fire = try XCTUnwrap(shot.directives.world.fires.first { $0.plotID == call.plotID })
        XCTAssertTrue(shot.directives.world.field.blocksDriving(fire.cell))
        XCTAssertEqual(shot.kaiju.target, fire.point)
        XCTAssertEqual(shot.kaiju.targetZ, fire.z)
        let inbound = try XCTUnwrap(shot.vehicles.ambient.first { $0.response == .fire && $0.incidentPlot == call.plotID })
        XCTAssertFalse(inbound.parked)
        // Remove the lure before the next beam cycle; the damage and response must outlive it.
        var cool = snapshot
        cool.generatedAt = start + 2.5
        cool.telemetry?.sampledAt = cool.generatedAt
        cool.telemetry?.nodes["n2"]?.devices[1].temperatureCelsius = 45
        world.reconcile(scape: city, date: cool.generatedAt, reduceMotion: false,
                        observation: .init(snapshot: cool, telemetry: try XCTUnwrap(cool.telemetry)))
        var scene = shot, t = 2.4
        while t < 12 && !scene.agents.contains(where: { $0.duty == .fire && $0.aim != nil }) {
            t += 0.1
            scene = sample(t)
        }
        let engine = try XCTUnwrap(scene.vehicles.ambient.first { $0.id == inbound.id })
        XCTAssertTrue(engine.parked)
        XCTAssertGreaterThan(engine.worldPosition.cityDistance(inbound.worldPosition), 1)
        XCTAssertLessThan(engine.worldPosition.cityDistance(call.point), 22)
        XCTAssertFalse(city.plots.contains { $0.footprint.intersects(engine.groundFootprint) })
        let crew = scene.agents.filter { $0.duty == .fire && $0.plotID == call.plotID }
        XCTAssertTrue((2...4).contains(crew.count), "Crew: \(crew.count), truck: \(engine.worldPosition)")
        let field = CityVoxelFrame(sample: CityPalette.sample(t: 0.5), frame: scene, time: t, flash: 0, cameraScale: 6, interacting: false)
        for firefighter in crew {
            let aim = try XCTUnwrap(firefighter.aim)
            let cell = try XCTUnwrap(scene.directives.world.field.index(.init(x: aim.x, y: aim.y)))
            XCTAssertGreaterThanOrEqual(scene.directives.world.field.water[cell], 77)
            XCTAssertEqual(scene.directives.world.field.fire[cell], 0)
            XCTAssertFalse(engine.groundFootprint.contains(CGPoint(x: firefighter.x, y: firefighter.y)))
            let model = CityVoxelActors(agent: firefighter, field: field, reduceMotion: false)
            let nozzle = model.waterOutlet(at: .init(x: firefighter.x, y: firefighter.y, z: firefighter.z))
            let jet = CityRenderer.AgentHoseSpray(from: nozzle, to: aim, seed: firefighter.appearanceSeed, clock: 2.4, wind: shot.mood.wind)
            XCTAssertGreaterThan(jet.sample(0.5).z, (nozzle.z + aim.z) / 2 + 0.3)
            var wet = false, risingSteam = false
            jet.forEachWaterParcel(inSpan: jet.spanCount - 1) { point, radius, _ in
                if hypot(point.x - aim.x, point.y - aim.y) < radius && abs(point.z - aim.z) < radius { wet = true }
            }
            jet.forEachSteamParcel { point, radius, heat in
                if heat < 0 && radius > 0.15 && point.z > aim.z + 0.6 { risingSteam = true }
            }
            XCTAssertTrue(wet && risingSteam)
        }
        XCTAssertEqual(KaijuRig(shot.kaiju, still: true).recoil, 0)
        XCTAssertGreaterThan(KaijuRig(shot.kaiju, still: false).recoil, 0)
        func beacon(_ pulse: Bool) -> Set<UInt32> {
            var colors: Set<UInt32> = []
            CityVoxelVehicles.forEachLight(for: engine, headlightsOn: false, hazardOn: pulse) { _, rgb, radius, _, beam in
                if radius > 2, beam == nil { colors.insert(rgb) }
            }
            return colors
        }
        XCTAssertFalse(beacon(false).isEmpty)
        XCTAssertNotEqual(beacon(false), beacon(true))
        while t < 22 && !scene.directives.world.fires.isEmpty { t += 0.25; scene = sample(t) }
        XCTAssertTrue(scene.directives.world.fires.isEmpty)
        XCTAssertGreaterThan(scene.directives.world.field.water[fire.cell], 0)
        XCTAssertFalse(scene.directives.world.field.blocksDriving(fire.cell))
        let held = sample(t + 4.5)
        XCTAssertTrue(held.vehicles.ambient.contains { $0.id == inbound.id && $0.parked })
        let leaving = sample(t + 5.75)
        XCTAssertFalse(leaving.vehicles.ambient.contains { $0.id == inbound.id && $0.parked })
        for i in 24..<48 { _ = sample(t + Double(i) / 4) }
        let clear = sample(t + 12)
        XCTAssertEqual(clear.kaiju.skyBeam, 0)
        XCTAssertEqual(clear.directives.world.building(id)?.breaches.count, 1)
        XCTAssertGreaterThan(clear.directives.world.field.rubble[fire.cell], 0)
        XCTAssertFalse(clear.vehicles.ambient.contains { $0.response == .fire })
        XCTAssertFalse(clear.agents.contains { $0.duty == .fire })
    }

    func testMeteorDispatchFollowsTheDirectSuccessorAndCordonsOnlyTheOutbreak() throws {
        let now = Date(timeIntervalSince1970: 1_788_998_400), world = CityWorldSimulation()
        var previous: ClusterSnapshot?
        let snapshot = try CityRenderHarness.replay("meteor", at: now, prior: &previous)
        var before = try XCTUnwrap(previous)
        before.generatedAt = now - 12
        let city = CityScape.build(snapshot: snapshot), paths = CitySceneStaticPaths(scape: city)
        world.reconcile(scape: city.updatingActivity(from: before), date: before.generatedAt, reduceMotion: true, observation: .init(snapshot: before))
        world.reconcile(scape: city, date: now, reduceMotion: false, observation: .init(snapshot: snapshot))
        func sample(_ t: Double) -> CityFrameState {
            world.frame(scape: city, staticPaths: paths, date: now + t, band: .city, reduceMotion: false)
        }
        let fall = sample(1)
        XCTAssertTrue(fall.directives.world.fires.isEmpty)
        XCTAssertTrue(fall.directives.world.containments.isEmpty)
        let hit = sample(2.5), scene = sample(5)
        let impacts = scene.directives.world.log.events.compactMap { event -> (plotID: String, point: CGPoint, handoff: Bool)? in
            guard case let .impact(point, _, id, handoff) = event else { return nil }
            return (id, point, handoff)
        }
        XCTAssertEqual(impacts.count, 2)
        let rebuild = try XCTUnwrap(impacts.first { $0.handoff })
        let outbreak = try XCTUnwrap(impacts.first { !$0.handoff })
        XCTAssertNotNil(scene.directives.world.containments[outbreak.plotID])
        XCTAssertNil(scene.directives.world.containments[rebuild.plotID])
        XCTAssertEqual(scene.directives.world.craters.count, 2)
        for (plot, unit) in [(rebuild.plotID, CityResponse.supply), (outbreak.plotID, .utility)] {
            XCTAssertTrue(scene.vehicles.ambient.contains { $0.incidentPlot == plot && $0.response == unit && $0.parked }, "\(plot) \(unit)")
            XCTAssertTrue(scene.agents.contains { $0.plotID == plot && $0.duty == unit }, "\(plot) \(unit)")
            XCTAssertTrue(scene.vehicles.ambient.contains { $0.incidentPlot == plot && $0.response == .fire }, plot)
        }
        let from = CGPoint(x: outbreak.point.x + 11, y: outbreak.point.y)
        XCTAssertFalse(scene.directives.hazards.canTraverse(from: from, to: outbreak.point))
        XCTAssertTrue(hit.agents.contains { $0.state == .sprintPanic && CGPoint(x: $0.x, y: $0.y).cityDistance(outbreak.point) < 22 })
    }

    func testSustainedStallDispatchesAmberVanThenTechnician() throws {
        let now = Date(timeIntervalSince1970: 1_788_998_400), world = CityWorldSimulation()
        let city = CityScape.build(snapshot: CityRenderHarness.shiftSnapshot(date: now)), paths = CitySceneStaticPaths(scape: city)
        func sample(_ t: Double) throws -> CityFrameState {
            let snapshot = CityRenderHarness.shiftSnapshot(date: now + t)
            world.reconcile(scape: city, date: now + t, reduceMotion: false, observation: .init(snapshot: snapshot, telemetry: try XCTUnwrap(snapshot.telemetry)))
            return world.frame(scape: city, staticPaths: paths, date: now + t, band: .street, reduceMotion: false)
        }
        let first = try sample(0)
        XCTAssertFalse(first.directives.telemetry.plots.values.contains { $0.isStalled })
        _ = try sample(16)
        let report = try sample(32)
        let id = try XCTUnwrap(report.directives.telemetry.plots.first { $0.value.isStalled }?.key)
        let scene = try sample(35)
        let van = try XCTUnwrap(scene.vehicles.ambient.first { $0.response == .utility && $0.incidentPlot == id && $0.parked })
        let tech = try XCTUnwrap(scene.agents.first { $0.duty == .utility && $0.plotID == id })
        XCTAssertLessThan(van.worldPosition.cityDistance(.init(x: tech.x, y: tech.y)), 8)
        let phases = Set((0..<12).map { van.queueLights(night: false, at: now + Double($0) / 10, still: false).hazards })
        XCTAssertEqual(phases, [true, false])
        var amber = false
        CityVoxelVehicles.forEachLight(for: van, headlightsOn: false, hazardOn: true) { _, rgb, radius, _, beam in
            if beam == nil && radius > 2 && (rgb >> 16) > (rgb >> 8 & 255) && (rgb >> 8 & 255) > (rgb & 255) { amber = true }
        }
        XCTAssertTrue(amber)
    }

    func testRecordedClipHasRequestedTimingAndDecodableFrames() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let args = ["--record-video", url.path, "--city-size", "320x180", "--city-scale", "1",
                    "--city-scenario", "incidents", "--fps", "4", "--duration", "0.5",
                    "--city-t", "0.55", "--city-t-end", "0.95", "--city-night-weather", "rain"]
        XCTAssertEqual(CityRenderHarness.runIfRequested(args), 0)
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let (size, fps) = try await track.load(.naturalSize, .nominalFrameRate)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(size, CGSize(width: 320, height: 180))
        XCTAssertEqual(fps, 4, accuracy: 0.01)
        XCTAssertEqual(duration.seconds, 0.5, accuracy: 0.001)
        let decoder = AVAssetImageGenerator(asset: asset)
        decoder.requestedTimeToleranceBefore = .zero
        decoder.requestedTimeToleranceAfter = .zero
        let day = try await decoder.image(at: .zero).image
        let night = try await decoder.image(at: CMTime(value: 1, timescale: 4)).image
        let first = try XCTUnwrap(day.dataProvider?.data)
        let last = try XCTUnwrap(night.dataProvider?.data)
        XCTAssertNotEqual(first as Data, last as Data)
    }
}
