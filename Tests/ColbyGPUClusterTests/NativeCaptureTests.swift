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
        XCTAssertNotNil(scene.directives.world.containments[outbreak])
        XCTAssertNil(scene.directives.world.containments[handoff])
        let waiting = try XCTUnwrap(current.pending.first)
        XCTAssertTrue(CityRenderHarness.promoteHandoff(&current, prior: prior))
        XCTAssertEqual(current.nodes.first { $0.name == "n7" }?.jobs.first?.id, waiting.id)
        XCTAssertFalse(CityRenderHarness.promoteHandoff(&current, prior: prior))
    }

    func testThermalStrikeDamagesBuildingAndDispatchesAWorldFireCrew() throws {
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
        XCTAssertFalse(warning.directives.world.crews.contains { $0.role == .fire && $0.phase != .idle })
        XCTAssertTrue(warning.directives.hazards.affects(call.point, threat: .thermal))
        _ = sample(0.5)
        _ = sample(1.2)
        let shot = sample(2.4)
        let fire = try XCTUnwrap(shot.directives.world.fires.first { $0.plotID == call.plotID })
        XCTAssertTrue(shot.directives.world.field.blocksDriving(fire.cell))
        XCTAssertTrue(shot.directives.hazards.affects(fire.point, threat: .fire))
        XCTAssertEqual(shot.kaiju.target, fire.point)
        XCTAssertEqual(shot.kaiju.targetZ, fire.z)
        // Remove the lure before the next beam cycle. A distant crew may arrive after the fire burns out.
        var cool = snapshot
        cool.generatedAt = start + 2.5
        cool.telemetry?.sampledAt = cool.generatedAt
        cool.telemetry?.nodes["n2"]?.devices[1].temperatureCelsius = 45
        world.reconcile(scape: city, date: cool.generatedAt, reduceMotion: false,
                        observation: .init(snapshot: cool, telemetry: try XCTUnwrap(cool.telemetry)))
        let dispatch = sample(2.5)
        let inbound = try XCTUnwrap(dispatch.directives.world.crews.first {
            $0.role == .fire && $0.plot == call.plotID && $0.phase != .idle
        })
        let engine = try XCTUnwrap(dispatch.vehicles.ambient.first { $0.id == inbound.id && $0.response == .fire })
        func beaconColors(hazard: Bool) -> Set<UInt32> {
            var colors: Set<UInt32> = []
            CityVoxelVehicles.forEachLight(for: engine, headlightsOn: false, hazardOn: hazard) { _, rgb, _, _, beam in
                if beam == nil { colors.insert(rgb) }
            }
            return colors
        }
        XCTAssertFalse(beaconColors(hazard: false).isEmpty)
        XCTAssertNotEqual(beaconColors(hazard: false), beaconColors(hazard: true))
        let later = sample(5)
        let moving = try XCTUnwrap(later.directives.world.crews.first { $0.id == inbound.id })
        XCTAssertGreaterThan(moving.position(1).cityDistance(inbound.position(1)), 0)
        XCTAssertEqual(KaijuRig(shot.kaiju, still: true).recoil, 0)
        XCTAssertGreaterThan(KaijuRig(shot.kaiju, still: false).recoil, 0)
        let cooled = sample(12)
        XCTAssertEqual(cooled.kaiju.skyBeam, 0)
        XCTAssertFalse(try XCTUnwrap(cooled.directives.world.building(id)).breaches.isEmpty)
        XCTAssertGreaterThan(cooled.directives.world.field.rubble[fire.cell], 0)
    }

    func testMeteorDispatchSendsMilitaryToTheOutbreakAndUtilityToTheHandoff() throws {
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
        let hit = sample(2.5), impacted = hit.directives.world
        let impacts = impacted.log.events.compactMap { event -> (plotID: String, point: CGPoint, handoff: Bool)? in
            guard case let .impact(point, _, id, handoff) = event else { return nil }
            return (id, point, handoff)
        }
        XCTAssertEqual(impacts.count, 2)
        let rebuild = try XCTUnwrap(impacts.first { $0.handoff })
        let outbreak = try XCTUnwrap(impacts.first { !$0.handoff })
        XCTAssertNotNil(impacted.containments[outbreak.plotID])
        XCTAssertNotEqual(impacted.containments[outbreak.plotID]?.phase, .holding)
        XCTAssertNil(impacted.containments[rebuild.plotID])
        XCTAssertEqual(impacted.craters.count, 2)
        let from = CGPoint(x: outbreak.point.x + 11, y: outbreak.point.y)
        XCTAssertFalse(hit.directives.hazards.canTraverse(from: from, to: outbreak.point))
        XCTAssertTrue(hit.directives.hazards.affects(rebuild.point, threat: .impact))
        XCTAssertTrue(hit.directives.hazards.affects(outbreak.point, threat: .outbreak))
        var state = try XCTUnwrap(world.worldState)
        XCTAssertGreaterThanOrEqual(hit.agents.filter { $0.infectionOrigin == outbreak.plotID }.count, 8)
        let held = sample(42)
        let perimeter = try XCTUnwrap(held.directives.world.field.perimeters[outbreak.plotID])
        XCTAssertEqual(held.directives.world.containments[outbreak.plotID]?.phase, .holding)
        let shamblers = held.agents.filter { $0.infectionOrigin == outbreak.plotID && $0.state == .shambleZombie && $0.opacity > 0 && !$0.shelteredIndoors }
        XCTAssertGreaterThanOrEqual(shamblers.count, 10)
        XCTAssertTrue(shamblers.allSatisfy { perimeter.contains(CGPoint(x: $0.x, y: $0.y)) })
        let next = sample(42.2)
        XCTAssertTrue(next.agents.contains { $0.infectionOrigin == outbreak.plotID && $0.speed > 0 && $0.travelled > 0 })

        var dispatchedUtility = false
        for t in stride(from: 2.75, through: 90.0, by: WorldClock.dt) {
            state.advance(to: now + t)
            dispatchedUtility = dispatchedUtility || state.crews.contains {
                $0.role == .utility && $0.plot == rebuild.plotID && $0.phase != .idle
            }
            if state.containments[outbreak.plotID]?.phase == .holding { break }
        }
        XCTAssertTrue(dispatchedUtility)
        let cordon = try XCTUnwrap(state.containments[outbreak.plotID])
        XCTAssertEqual(cordon.phase, .holding)
        XCTAssertTrue(cordon.walls.contains { state.field.flags[$0] & WorldField.barrier != 0 })
        XCTAssertTrue(state.crews.contains { $0.role == .military && $0.plot == outbreak.plotID && $0.deployed })
        XCTAssertNil(state.containments[rebuild.plotID])
    }

    private func actionReplay(_ scenario: String, reclaimWhenHeld: Bool = false) throws -> (Double) -> CityFrameState {
        let start = Date(timeIntervalSince1970: 1_788_998_400), sim = CityWorldSimulation()
        var prior: ClusterSnapshot?
        let snapshot = try CityRenderHarness.replay(scenario, at: start, prior: &prior)
        var before = try XCTUnwrap(prior), city = CityScape.build(snapshot: snapshot)
        let paths = CitySceneStaticPaths(scape: city)
        before.generatedAt = start - 12
        sim.reconcile(scape: city.updatingActivity(from: before), date: before.generatedAt, reduceMotion: true, observation: .init(snapshot: before))
        sim.reconcile(scape: city, date: start, reduceMotion: false, observation: .init(snapshot: snapshot, telemetry: snapshot.telemetry ?? .empty))
        var reclaim = reclaimWhenHeld
        return { t in
            if reclaim, sim.worldState?.containments.values.contains(where: { $0.phase == .holding }) == true {
                reclaim = false
                before.generatedAt = start + t
                city = city.updatingActivity(from: before)
                sim.reconcile(scape: city, date: before.generatedAt, reduceMotion: false, observation: .init(snapshot: before))
            }
            return sim.frame(scape: city, staticPaths: paths, date: start + t, band: .street, reduceMotion: false,
                             moodOverride: sim.mood.withWeatherTier(.calm), fantasyShowcase: scenario == "thermal" ? .kaijuBeam : nil)
        }
    }

    func testTacticalFlightDivertsFromWaterCrisisAndPausesWithWorld() throws {
        let start = Date(timeIntervalSince1970: 1_788_998_400), sim = CityWorldSimulation()
        let s = CityRenderHarness.healthySnapshot(CityRenderHarness.colbySnapshot(date: start))
        let city = CityScape.build(snapshot: s), paths = CitySceneStaticPaths(scape: city)
        sim.reconcile(scape: city, date: start, reduceMotion: false, observation: .init(snapshot: s))
        func sample(_ time: Double) -> CityFrameState {
            sim.frame(scape: city, staticPaths: paths, date: start + time, band: .street, reduceMotion: false, fantasyShowcase: .cthulhu)
        }
        let crisis = sample(0)
        XCTAssertNotNil(crisis.fantasy.cthulhu)
        let first = sample(3).directives.world
        let inbound = try XCTUnwrap(first.crews.first { $0.id == "milHeli" })
        XCTAssertNotNil(inbound.thermal)
        XCTAssertFalse(first.field.depot.contains(inbound.position(1)))
        var copy = try XCTUnwrap(sim.worldState)
        copy.advance(to: start + 33, paused: true)
        XCTAssertEqual(first.beat, copy.snapshot().beat)
        XCTAssertEqual(inbound.position(1), copy.crews[inbound.slot].position(1))
        let island = try XCTUnwrap(first.field.islandCells.first { first.field.flags[$0] & WorldField.walkable != 0 })
        copy.field.infection[island] = 255
        copy.advance(to: start + 33.25)
        let diverted = copy.crews[inbound.slot]
        XCTAssertEqual(diverted.position(0), inbound.position(1))
        XCTAssertNil(diverted.thermal)
        XCTAssertEqual(first.field.ordinal[diverted.plot], first.field.plot[island])
        XCTAssertEqual(diverted.phase, .rolling)
    }

    func testIslandShowcaseSquadEngagesActualZombiesAndSpraysInfectedCells() throws {
        let start = Date(timeIntervalSince1970: 1_788_998_400), sim = CityWorldSimulation()
        let s = CityRenderHarness.healthySnapshot(CityRenderHarness.colbySnapshot(date: start))
        let city = CityScape.build(snapshot: s), paths = CitySceneStaticPaths(scape: city)
        sim.reconcile(scape: city, date: start, reduceMotion: false, observation: .init(snapshot: s))
        func frame(_ t: Double, _ show: CityFantasyShowcase?) -> CityFrameState {
            sim.frame(scape: city, staticPaths: paths, date: start + t, band: .street, reduceMotion: false, fantasyShowcase: show)
        }
        let live = frame(0, nil).directives.world
        XCTAssertTrue(live.fires.isEmpty && live.containments.isEmpty)
        var drop = false, strike = false, spray = false
        for tick in 1...72 {
            let scene = frame(Double(tick) / 4, .zombies), w = scene.directives.world
            XCTAssertFalse(scene.vehicles.ambient.contains { $0.id == "milHeli" || $0.id == "fireHeli" })
            if w.crews.contains(where: { $0.air?.drop != nil }) { drop = true }
            guard let c = w.crews.first(where: { $0.id == "milHeli" && $0.phase == .working }) else { continue }
            for a in scene.agents where a.duty == .military && a.plotID == c.plot {
                if a.hazmat, a.aim != nil, c.decon.contains(where: { w.field.infection[$0] > 0 }) { spray = true }
                if let id = a.partnerID, a.shotAge != nil, w.strikes[id] != nil,
                   scene.agents.contains(where: { $0.id == id && $0.infectionOrigin == c.plot }) { strike = true }
            }
            if drop && strike && spray { return }
        }
        XCTFail("Expected island drops, targeted hits and decon, got \(drop), \(strike), \(spray)")
    }

    func testFleeingCivilianIsChasedBittenAndJoinsTheHorde() throws {
        let sample = try actionReplay("meteor")
        var prior = sample(2)
        for i in 31...90 {
            let t = Double(i) / 15, scene = sample(t)
            for runner in prior.agents where runner.state == .sprintPanic {
                guard let bite = scene.agents.first(where: { $0.id == runner.id && $0.state == .mutateBurst }),
                      let host = bite.infectionOrigin else { continue }
                let hunters = prior.agents.filter { $0.state == .shambleZombie && $0.infectionOrigin == host && $0.partnerID == runner.id }
                guard !hunters.isEmpty else { continue }
                XCTAssertEqual(bite.strain, .outbreak)
                XCTAssertTrue(scene.agents.contains { a in
                    hunters.contains { $0.id == a.id } && hypot(a.x - bite.x, a.y - bite.y) <= 1.4
                })
                func horde(_ frame: CityFrameState) -> [CityAgentFrame] {
                    frame.agents.filter { $0.state == .shambleZombie && $0.infectionOrigin == host }
                }
                let after = horde(sample(t + 10.0 / 15))
                XCTAssertTrue(after.contains { $0.id == runner.id })
                XCTAssertGreaterThan(after.count, horde(prior).count)
                return
            }
            prior = scene
        }
        XCTFail("No shambler caught the civilian it was chasing")
    }

    func testCordonTargetsNearestShamblersAndThinsTheHorde() throws {
        for sweep in [false, true] {
            let sample = try actionReplay("meteor", reclaimWhenHeld: sweep)
            var t = 2.5, held = sample(t)
            let host = try XCTUnwrap(held.directives.world.containments.keys.first)
            while t < 45, held.directives.world.containments[host]?.phase != .holding {
                let inbound = held.directives.world.crews.first { $0.plot == host && $0.role == .military }
                t += inbound.map { $0.phase == .rolling && $0.edge + 2 < $0.route.count } == true ? 0.5 : 1.0 / 15
                held = sample(t)
            }
            let initial = held.directives.world
            let zone = try XCTUnwrap(initial.containments[host])
            XCTAssertEqual(zone.phase, .holding)
            func infection(_ w: WorldSnapshot) -> Int { zone.cells.reduce(0) { $0 + Int(w.field.infection[$1]) } }
            func live(_ frame: CityFrameState) -> [CityAgentFrame] {
                frame.agents.filter { $0.infectionOrigin == host && $0.state == .shambleZombie && $0.hitAge == nil && frame.directives.world.strikes[$0.id] == nil }
            }
            var prior = held, victims = Set<String>(), tracked = false
            for i in 1...(sweep ? 30 : 150) {
                let frame = sample(t + Double(i) / 15), world = frame.directives.world
                defer { prior = frame }
                guard world.step != prior.directives.world.step,
                      world.containments[host]?.phase == (sweep ? .sweeping : .holding) else { continue }
                let targets = live(prior)
                for id in world.strikes.keys where prior.directives.world.strikes[id] == nil {
                    XCTAssertTrue(targets.contains { $0.id == id })
                    XCTAssertTrue(frame.agents.contains { $0.id == id && $0.hitAge != nil })
                    victims.insert(id)
                }
                guard world.crews.contains(where: { $0.deployed && $0.plot == host && $0.role == .military && $0.volley == world.step }) else { continue }
                for soldier in frame.agents where soldier.plotID == host && soldier.duty == .military && !soldier.hazmat && soldier.shotAge != nil {
                    let aim = try XCTUnwrap(soldier.aim)
                    let nearest = try XCTUnwrap(targets.map { hypot($0.x - soldier.x, $0.y - soldier.y) }.min())
                    XCTAssertTrue(targets.contains { $0.x == aim.x && $0.y == aim.y })
                    XCTAssertEqual(hypot(aim.x - soldier.x, aim.y - soldier.y), nearest, accuracy: 0.001)
                    XCTAssertLessThanOrEqual(nearest, 14)
                    tracked = true
                }
            }
            XCTAssertTrue(tracked, sweep ? "No sweeping volley" : "No holding volley")
            if !sweep {
                XCTAssertGreaterThanOrEqual(victims.count, 2)
                XCTAssertTrue(victims.isDisjoint(with: live(prior).map(\.id)))
                XCTAssertLessThan(live(prior).count, live(held).count)
                XCTAssertLessThan(infection(prior.directives.world), infection(initial))
            }
        }
    }

    func testThermalResponseDeploysAtStandoffAndFiresUpwardWithFlares() throws {
        let sample = try actionReplay("thermal")
        let opening = sample(0)
        XCTAssertNotNil(opening.kaiju.strike)
        var shot = false, flare = false
        for second in 1...2 {
            let arrival = sample(Double(second))
            guard let crew = arrival.directives.world.crews.first(where: { $0.deployed && $0.role == .military && $0.thermal != nil }) else { continue }
            XCTAssertTrue((14...20).contains(crew.position(1).cityDistance(.init(x: arrival.kaiju.x, y: arrival.kaiju.y))))
            for i in 0...90 {
                let frame = i == 0 ? arrival : sample(Double(second) + Double(i) / 15)
                for soldier in frame.agents where soldier.duty == .military && soldier.plotID == crew.plot && soldier.shotAge != nil {
                    let aim = try XCTUnwrap(soldier.aim)
                    XCTAssertTrue(soldier.elevatedAim)
                    XCTAssertGreaterThan(aim.z, soldier.z)
                    if soldier.flare { flare = true } else { shot = true }
                }
                if shot && flare { return }
            }
            break
        }
        XCTFail("Expected a deployed thermal patrol with both upward shots and flares")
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
        var t = 32.0
        func technician(_ crews: [Crew]) -> Crew? { crews.first { $0.role == .utility && $0.plot == id && $0.deployed } }
        while t < 90 && technician(world.worldState.crews) == nil {
            t += WorldClock.dt
            world.worldState.advance(to: now + t)
        }
        let deployed = try XCTUnwrap(technician(world.worldState.crews))
        let scene = try sample(t)
        let van = try XCTUnwrap(scene.vehicles.ambient.first { $0.id == deployed.id && $0.parked })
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
