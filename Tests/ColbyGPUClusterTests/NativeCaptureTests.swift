import AVFoundation
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class NativeCaptureTests: XCTestCase {
    func testSiteSignRastersDoNotAliasWhenTheSameHostChangesState() throws {
        for scale: CGFloat in [1, 2] {
            var pixels = Set<Data>()
            for mark in CityStateStyle.Code.allCases {
                let key = CityRenderer.BadgeKey(host: "n12", ordinal: 1, count: 1, mark: mark, extra: nil, charge: nil, scale: scale)
                let image = try XCTUnwrap(CityRenderer.badge(key)?.image)
                let data = try XCTUnwrap(image.dataProvider?.data)
                XCTAssertTrue(pixels.insert(data as Data).inserted, "Duplicate badge at \(scale)x: \(mark)")
            }
        }
    }
    func testSiteSignsRemainDistinctWithoutColorAndFillIsMonotone() {
        typealias Style = CityStateStyle
        let codes = Style.Code.allCases, signs = codes.map(\.sign)
        XCTAssertEqual(Set(Style.Marks.order), Set(codes))
        XCTAssertEqual(Style.Marks.order.count, codes.count)
        XCTAssertEqual(Set(signs.map(\.bits)).count, signs.count, "Conflicting monochrome glyphs")
        XCTAssertEqual(Set(signs.filter { $0.pigment == .fault }.map(\.bits)),
                       Set([Style.Code.failed.sign.bits, Style.Code.fault.sign.bits, Style.Code.wreck.sign.bits]))
        var summary = Style.Marks()
        summary.add(.idle); summary.add(.hot); summary.add(.fault)
        XCTAssertEqual(summary.first, .fault)
        XCTAssertEqual(Style.Code.ticket(.locked), .locked)
        XCTAssertNotEqual(Style.Gate.blocked.pigment, Style.Gate.fortified.pigment)
        XCTAssertNil(Style.charge(nil, steps: Style.gaugeSteps))
        let fill = (0...4).map { Style.charge(Double($0) / 4, steps: Style.gaugeSteps)! }
        XCTAssertEqual(fill, fill.sorted()); XCTAssertEqual(Set(fill).count, fill.count)
        XCTAssertEqual(fill.last, Style.gaugeSteps)
        XCTAssertEqual((1...4).map { Style.louvres(Double($0) / 4) }, [1, 2, 3, 4])
    }
    func testConvoyGateClearsPeopleAndUsesTheSameWorldHullForBothJobs() {
        for gate in CityStateStyle.Gate.allCases where gate.lamp {
            let box = CityVoxelProps.reservationStanchions(gate, lit: true).worldBox(at: .zero)
            XCTAssertEqual(box.minZ, 0, accuracy: 0.001)
            XCTAssertEqual(box.maxZ, CityScale.world(CityScale.gateHeight), accuracy: 0.001)
            XCTAssertLessThanOrEqual(box.maxZ, CityScale.humanHeight * 1.2)
            XCTAssertLessThanOrEqual(max(abs(box.minX), abs(box.maxX)), CityScale.gateRadius)
            XCTAssertGreaterThanOrEqual(CityScale.world(2 * CityScale.gateHalfSpan - 4), CityScale.world(CityScale.humanShoulderTexels))
        }
    }
    // Opt-in on a physical host. The observer brackets every awake main-loop
    // turn, not just successful renders or display-link callbacks. Requiring
    // all phases prevents a short or idle-only capture from passing.
    #if NATIVE_GESTURE_GATE
    func testTwoMinuteNativeGestureDeadline() throws {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["TURN_LOG"])
        let trace = try String(contentsOfFile: path, encoding: .utf8)
        var phases = Set<Substring>(), last = 0.0, worst = 0.0, slow = 0
        for line in trace.split(separator: "\n") {
            let fields = line.split(separator: "\t")
            guard fields.count == 4, let at = Double(fields[0]), at.isFinite, at >= last,
                  let wall = Double(fields[2]), wall.isFinite, wall >= 0 else { return XCTFail("Invalid native turn: \(line)") }
            phases.insert(fields[1]); last = at
            worst = max(worst, wall)
            if wall >= 33 { slow += 1 }
        }
        XCTAssertGreaterThanOrEqual(last, 120 - 1.0 / 60)
        XCTAssertTrue(phases.isSuperset(of: ["idleFit", "pinchIn", "idleStreet", "dragSlow", "dragFast", "wheelOut", "idleProvince", "buttons", "pinchPan", "fit"]))
        XCTAssertEqual(slow, 0, "Worst main-thread turn: \(worst) ms")
    }
    #endif
    func testDemoCycleHaulsBodiesAndPreservesParcelWrites() {
        let report = CityRenderBenchmark.demoCycle()
        XCTAssertEqual(report["parcelsAnalytic"] as? UInt32, 0)
        XCTAssertGreaterThanOrEqual(report["haulRatio"] as? Double ?? 0, 0.30)
        XCTAssertEqual(report["violations"] as? [String], [])
    }

    func testVacantPreviewUsesRealIdleAgesOnFirstPoll() throws {
        let snapshot = CityScenario.vacantSnapshot(date: Date(timeIntervalSince1970: 1_788_998_400))
        let world = CityWorldSimulation(), scape = CityScape.build(snapshot: snapshot)
        world.reconcile(scape: scape, date: snapshot.generatedAt, reduceMotion: false, observation: .init(snapshot: snapshot))
        let expected: [String: (Double, WearBand)] = ["n8": (0.5, .weathered), "n2": (6, .overgrown), "n10": (24, .derelict), "n16": (168, .reclaimed)]
        for (host, sample) in expected {
            let plot = try XCTUnwrap(scape.plots.first { $0.node.name == host })
            XCTAssertEqual(world.sites[plot.id]?.verifiedIdle, sample.0 * 3600, host)
            XCTAssertEqual(world.sites[plot.id]?.wear.band, sample.1, host)
        }
    }

    func testSuccessionCapturesUseRealPlotsAndKeepLeisureOnAllocatedWork() throws {
        let now = Date(timeIntervalSince1970: 1_788_998_400)
        for scenario in ["w32-green-continuum", "w32-down-curve", "w32-allocated-underused"] {
            let sim = CityWorldSimulation()
            var prior: ClusterSnapshot?
            let snapshot = try CityScenario.replay(scenario, at: now, prior: &prior, ledger: sim.siteLedger)
            let city = CityScape.build(snapshot: snapshot)
            sim.reconcile(scape: city, date: now, reduceMotion: false, observation: .init(snapshot: snapshot, telemetry: snapshot.telemetry ?? .empty))
            let sites = try city.plots.map { try XCTUnwrap(sim.sites[$0.id]) }
            if scenario == "w32-green-continuum" {
                XCTAssertEqual(sites.map(\.verifiedIdle), [1_800, 7_200, 21_600, 86_400, 604_800, 1_209_600])
                XCTAssertTrue(sites.allSatisfy { $0.occupancy == .free && $0.green > 0 })
                continue
            }
            let frame = sim.frame(scape: city, staticPaths: .init(scape: city), date: now, band: .street, reduceMotion: false,
                                  moodOverride: sim.mood.withWeatherTier(.calm), sample: CityPalette.sample(t: 0.55))
            XCTAssertTrue(sites.allSatisfy { $0.green == 0 })
            if scenario == "w32-down-curve" {
                XCTAssertEqual(sites.map(\.downFor), [3_600, 21_600, 86_400])
                XCTAssertEqual(frame.fantasy.yellowKing?.plotID, "n3")
            } else {
                XCTAssertEqual(sites.map(\.occupancy), [.allocated])
                XCTAssertEqual(frame.directives.telemetry["n1"]?.utilizationPercent, 3)
                let leisure = frame.agents.filter {
                    $0.leisureVisit && $0.plotID == "n1"
                        && $0.archetype != .corgi && $0.activity != nil && !$0.shelteredIndoors && $0.opacity > 0
                }
                XCTAssertGreaterThanOrEqual(leisure.count, 4)
            }
        }
    }

    func testBusyShiftWalksLeisureCastOutAndBackThroughItsDoorway() throws {
        let now = Date(timeIntervalSince1970: 1_788_998_400)
        var previous: ClusterSnapshot?
        let snapshot = try CityScenario.replay("w32-allocated-underused", at: now, prior: &previous, ledger: CityWorldSimulation().siteLedger)
        let city = CityScape.build(snapshot: snapshot), paths = CitySceneStaticPaths(scape: city)
        let plot = try XCTUnwrap(city.plots.first), agents = CityWorldSimulation.makeAgentSystem(scape: city, staticPaths: paths)
        let doorway = try XCTUnwrap(agents.navGraph.doorway(forPlot: plot.id)), door = agents.navGraph.nodes[doorway].point
        var world = WorldState(field: .init(scape: city, paths: paths)), plotState = PlotState()
        plotState.pressure.allocated = true
        let day = CityWorldPolicy(night: 0, weatherTier: .calm, storm: false, wind: 0)
        func sample(_ time: Double, busy: Float) -> [String: CityAgentFrame] {
            plotState.pressure.busy = busy
            world.plots[plot.id] = plotState
            agents.advance(to: now + time, drivers: .init(), world: world.snapshot(), policy: day)
            return Dictionary(uniqueKeysWithValues: agents.frames.lazy.filter {
                $0.leisureVisit && $0.plotID == plot.id
            }.map { ($0.id, $0) })
        }
        func point(_ actor: CityAgentFrame) -> CGPoint { .init(x: actor.x, y: actor.y) }
        XCTAssertTrue(sample(0, busy: 0.95).isEmpty)
        var cast = sample(0.25, busy: 0.05)
        XCTAssertGreaterThanOrEqual(cast.count, 4)
        XCTAssertTrue(cast.values.allSatisfy { point($0) == door && $0.shelteredIndoors })
        var time = 0.25
        func follow(busy: Float, until done: ([String: CityAgentFrame]) -> Bool) {
            for _ in 0..<200 {
                time += 0.25
                let next = sample(time, busy: busy)
                for (id, actor) in cast {
                    XCTAssertLessThanOrEqual(point(actor).cityDistance(next[id].map(point) ?? door), 0.65, id)
                }
                cast = next
                if done(cast) { break }
            }
        }
        func peopleOutside(_ cast: [String: CityAgentFrame]) -> Int {
            cast.values.count(where: { $0.archetype != .corgi && $0.activity != nil && !$0.shelteredIndoors && $0.opacity > 0 })
        }
        follow(busy: 0.05) { peopleOutside($0) >= 4 }
        XCTAssertGreaterThanOrEqual(peopleOutside(cast), 4)
        let leaving = sample(time, busy: 0.95)
        XCTAssertEqual(leaving.mapValues(point), cast.mapValues(point), "A busy change must not move people before they walk")
        follow(busy: 0.95, until: \.isEmpty)
        XCTAssertTrue(cast.isEmpty)
    }

    func testMeteorPreviewHandsOffOneSiteAndLeavesAnotherInOutbreak() throws {
        let now = Date(timeIntervalSince1970: 1_788_998_400), world = CityWorldSimulation()
        var previous: ClusterSnapshot?
        var current = try CityScenario.replay("meteor", at: now, prior: &previous, ledger: world.siteLedger)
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
        XCTAssertTrue(CityScenario.promoteHandoff(&current, prior: prior))
        XCTAssertEqual(current.nodes.first { $0.name == "n7" }?.jobs.first?.id, waiting.id)
        XCTAssertFalse(CityScenario.promoteHandoff(&current, prior: prior))
    }

    func testThermalStrikeDamagesBuildingAndDispatchesAWorldFireCrew() throws {
        let start = Date(timeIntervalSince1970: 1_788_998_380), world = CityWorldSimulation()
        var previous: ClusterSnapshot?
        let snapshot = try CityScenario.replay("thermal", at: start, prior: &previous, ledger: world.siteLedger)
        let city = CityScape.build(snapshot: snapshot), paths = CitySceneStaticPaths(scape: city)
        world.reconcile(scape: city, date: start, reduceMotion: false, observation: .init(snapshot: snapshot, telemetry: try XCTUnwrap(snapshot.telemetry)))
        func sample(_ t: Double) -> CityFrameState {
            world.frame(scape: city, staticPaths: paths, date: start + t, band: .street, reduceMotion: false,
                        moodOverride: world.mood.withWeatherTier(.calm))
        }
        var arrival = 0.0, warning = sample(0)
        XCTAssertNil(warning.kaiju.strike, "A hot start must not place the beast at the wall")
        while warning.kaiju.strike == nil && arrival < 180 {
            XCTAssertEqual(warning.kaiju.skyBeam, 0)
            arrival += WorldClock.dt
            warning = sample(arrival)
        }
        let beast = try XCTUnwrap(warning.directives.world.crews.first { $0.role == .kaiju })
        let id = try XCTUnwrap(warning.kaiju.strike, "Kaiju \(beast.phase) at \(beast.position(1)), route \(beast.edge)/\(beast.route.count) to \(String(describing: beast.route.last?.end))")
        XCTAssertTrue(warning.directives.world.crews.contains { $0.role == .kaiju && $0.deployed })
        XCTAssertEqual(warning.directives.world.beamPhase, 0)
        func afterArrival(_ t: Double) -> CityFrameState { sample(arrival + t) }
        let call = (plotID: id.plotID, point: try XCTUnwrap(warning.kaiju.target))
        XCTAssertTrue(warning.directives.world.fires.isEmpty)
        XCTAssertNil(warning.agents.first { $0.duty == .fire })
        XCTAssertFalse(warning.directives.world.crews.contains { $0.role == .fire && $0.phase != .idle })
        XCTAssertTrue(warning.directives.hazards.affects(call.point, threat: .thermal))
        _ = afterArrival(0.5)
        _ = afterArrival(1.2)
        let frames = stride(from: 1.25, through: 2.25, by: WorldClock.dt).lazy.map { afterArrival($0).directives.world }
        let strike = try XCTUnwrap(frames.first { $0.parcels.contains { $0.kind == .debris } })
        let masonry = try XCTUnwrap(strike.parcels.first { $0.kind == .debris }), apron = try XCTUnwrap(masonry.aim)
        XCTAssertTrue(strike.motion.standable(apron, strike.field))
        XCTAssertEqual(strike.field.rubble[Int(masonry.cell)], 0)
        let shot = afterArrival(2.4)
        let fire = try XCTUnwrap(shot.directives.world.fires.first { $0.plotID == call.plotID })
        XCTAssertTrue(shot.directives.world.field.blocksDriving(fire.cell))
        XCTAssertTrue(shot.directives.hazards.affects(fire.point, threat: .fire))
        XCTAssertEqual(shot.kaiju.target, fire.point)
        XCTAssertEqual(shot.kaiju.targetZ, fire.z)
        // Remove the lure before the next beam cycle. A distant crew may arrive after the fire burns out.
        var cool = snapshot
        cool.generatedAt = start + arrival + 2.5
        cool.telemetry?.sampledAt = cool.generatedAt
        cool.telemetry?.nodes["n2"]?.devices[1].temperatureCelsius = 45
        world.reconcile(scape: city, date: cool.generatedAt, reduceMotion: false,
                        observation: .init(snapshot: cool, telemetry: try XCTUnwrap(cool.telemetry)))
        let dispatch = afterArrival(2.5)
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
        let later = afterArrival(5)
        let moving = try XCTUnwrap(later.directives.world.crews.first { $0.id == inbound.id })
        XCTAssertGreaterThan(moving.position(1).cityDistance(inbound.position(1)), 0)
        XCTAssertEqual(KaijuRig(shot.kaiju, still: true).recoil, 0)
        XCTAssertGreaterThan(KaijuRig(shot.kaiju, still: false).recoil, 0)
        let cooled = afterArrival(12)
        XCTAssertEqual(cooled.kaiju.skyBeam, 0)
        XCTAssertFalse(try XCTUnwrap(cooled.directives.world.building(id)).breaches.isEmpty)
        let landing = CGPoint(city: masonry.position(Double(masonry.land)))
        XCTAssertLessThanOrEqual(landing.cityDistance(CGPoint(city: apron)), 1.5)
        XCTAssertGreaterThan(later.directives.world.field.rubble[Int(masonry.cell)], 0)
    }

    func testMeteorDispatchSendsMilitaryToTheOutbreakAndUtilityToTheHandoff() throws {
        let now = Date(timeIntervalSince1970: 1_788_998_400), world = CityWorldSimulation()
        var previous: ClusterSnapshot?
        let snapshot = try CityScenario.replay("meteor", at: now, prior: &previous, ledger: world.siteLedger)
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
        XCTAssertNotEqual(impacted.phase(outbreak.plotID), .holding)
        XCTAssertNil(impacted.containments[rebuild.plotID])
        XCTAssertEqual(impacted.craters.count, 2)
        let from = CGPoint(x: outbreak.point.x + 11, y: outbreak.point.y)
        XCTAssertFalse(hit.directives.hazards.canTraverse(from: from, to: outbreak.point))
        XCTAssertTrue(hit.directives.hazards.affects(rebuild.point, threat: .impact))
        XCTAssertTrue(hit.directives.hazards.affects(outbreak.point, threat: .outbreak))
        let ord = try XCTUnwrap(impacted.field.ordinal[outbreak.plotID])
        var scene = hit, sceneTick = 10
        for tick in 11...24 {
            sceneTick = tick
            scene = sample(Double(tick) * WorldClock.dt)
            let frame = scene.directives.world
            if frame.motion.bodies.contains(where: { $0.kind == .zombie && $0.plot == ord && $0.p != $0.prev }) { break }
        }
        let w = scene.directives.world
        let moving = try XCTUnwrap(w.motion.bodies.first { $0.kind == .zombie && $0.plot == ord && $0.p != $0.prev })
        XCTAssertTrue(scene.agents.contains { $0.id == "combat-\(moving.id)" && $0.infectionOrigin == outbreak.plotID })
        var state = try XCTUnwrap(world.worldState), dispatchedUtility = false, deployed = false
        for t in stride(from: Double(sceneTick + 1) * WorldClock.dt, through: 90.0, by: WorldClock.dt) {
            state.advance(to: now + t)
            dispatchedUtility = dispatchedUtility || state.crews.contains {
                $0.role == .utility && $0.plot == rebuild.plotID && $0.phase != .idle
            }
            deployed = deployed || state.motion.bodies.contains { $0.plot == ord && $0.kind.trooper }
            if dispatchedUtility && deployed { break }
        }
        XCTAssertTrue(dispatchedUtility)
        XCTAssertTrue(deployed)
        XCTAssertNil(state.containments[rebuild.plotID])
    }

    private func actionReplay(_ scenario: String) throws -> (Double) -> CityFrameState {
        let start = Date(timeIntervalSince1970: 1_788_998_400), sim = CityWorldSimulation()
        var prior: ClusterSnapshot?
        let snapshot = try CityScenario.replay(scenario, at: start, prior: &prior, ledger: sim.siteLedger)
        var before = try XCTUnwrap(prior)
        let city = CityScape.build(snapshot: snapshot), paths = CitySceneStaticPaths(scape: city)
        before.generatedAt = start - 12
        sim.reconcile(scape: city.updatingActivity(from: before), date: before.generatedAt, reduceMotion: true, observation: .init(snapshot: before))
        sim.reconcile(scape: city, date: start, reduceMotion: false, observation: .init(snapshot: snapshot, telemetry: snapshot.telemetry ?? .empty))
        return { t in
            sim.frame(scape: city, staticPaths: paths, date: start + t, band: .street, reduceMotion: false,
                             moodOverride: sim.mood.withWeatherTier(.calm), fantasyShowcase: scenario == "thermal" ? .kaijuBeam : nil)
        }
    }

    func testTacticalFlightDivertsFromWaterCrisisAndPausesWithWorld() throws {
        let start = Date(timeIntervalSince1970: 1_788_998_400), sim = CityWorldSimulation()
        let s = CityScenario.healthySnapshot(CityScenario.fixture(.colby, date: start))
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
        let s = CityScenario.healthySnapshot(CityScenario.fixture(.colby, date: start))
        let city = CityScape.build(snapshot: s), paths = CitySceneStaticPaths(scape: city)
        sim.reconcile(scape: city, date: start, reduceMotion: false, observation: .init(snapshot: s))
        func frame(_ t: Double, _ show: CityFantasyShowcase?) -> CityFrameState {
            sim.frame(scape: city, staticPaths: paths, date: start + t, band: .street, reduceMotion: false, fantasyShowcase: show)
        }
        let live = frame(0, nil).directives.world
        XCTAssertTrue(live.fires.isEmpty && live.containments.isEmpty)
        var drop = false, strike = false, spray = false, before = live
        for tick in 1...112 {
            let scene = frame(Double(tick) * WorldClock.dt, .zombies), w = scene.directives.world
            defer { before = w }
            XCTAssertFalse(scene.vehicles.ambient.contains { $0.id == "milHeli" || $0.id == "fireHeli" })
            drop = drop || w.crews.contains { crew in
                crew.id == "fireHeli" && crew.phase == .working && w.parcels.contains { $0.kind == .water && $0.src == -Int16(crew.slot + 1) }
            }
            guard let c = w.crews.first(where: { $0.id == "milHeli" && $0.phase == .working }) else { continue }
            for b in w.motion.bodies where b.slot == c.slot {
                let actor = try XCTUnwrap(scene.agents.first { $0.id == "combat-\(b.id)" })
                XCTAssertEqual(actor.duty, .military)
                if b.kind == .hazmat, let hit = w.landed.first(where: { $0.kind == .decon && $0.src == Int16(truncatingIfNeeded: b.id) && $0.land == Int32(w.step) }) {
                    let j = Int(hit.cell)
                    func cleaned(_ i: Int) { if before.field.infection[i] > w.field.infection[i] { spray = true } }
                    cleaned(j); w.field.neighbors(j, cleaned)
                }
                if w.motion.events.contains(where: { $0.step == w.step && $0.body == b.id && ($0.kind == .rifle || $0.kind == .blast) }) {
                    strike = true
                }
            }
            if drop && strike && spray { return }
        }
        XCTFail("Expected island drops, live squad fire and decon, got \(drop), \(strike), \(spray)")
    }

    func testFleeingRunnerTurnsOnTheSameBodyTwoTicksAfterBite() throws {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        var state = WorldState(field: .init(w: 8, h: 8))
        state.motion.spawn(.zombie, 0, .init(4, 4, 0))
        state.motion.spawn(.runner, 0, .init(4.4, 4, 0))
        let runner = state.motion.bodies[1].id, id = "combat-\(runner)"
        state.advance(to: start)
        for tick in 1...3 {
            state.advance(to: start + Double(tick) * WorldClock.dt)
            let w = state.snapshot(), b = try XCTUnwrap(w.motion.bodies.first { $0.id == runner })
            let actor = try XCTUnwrap(CityAgentSystem.figures(world: w, alpha: 0.5).first { $0.id == id })
            let bite = try XCTUnwrap(w.motion.events.first { $0.kind == .bite && $0.body == runner })
            XCTAssertEqual(bite.step, 1)
            XCTAssertLessThan(hypot(bite.to.x - bite.from.x, bite.to.y - bite.from.y), 0.7)
            XCTAssertEqual(w.motion.bodies[0].target, Int32(runner))
            XCTAssertEqual(actor.state, .mutateBurst)
            XCTAssertEqual(actor.strain, .outbreak)
            XCTAssertEqual(b.kind, tick < 3 ? .runner : .zombie)
            XCTAssertEqual(w.motion.alive(0), tick < 3 ? 1 : 2)
            XCTAssertEqual(w.motion.events.first { $0.kind == .turn && $0.body == runner }?.step, tick < 3 ? nil : 3)
        }
    }

    func testRemainsAreGroundedPosesNotUprightActors() {
        let date = Date(timeIntervalSinceReferenceDate: 60), sample = CityPalette.sample(t: 0.5)
        let city = CityScape.build(snapshot: CityScenario.fixture(.demo, date: date)), world = CityWorldSimulation()
        world.reconcile(scape: city, date: date, reduceMotion: true)
        let frame = world.frame(scape: city, staticPaths: .init(scape: city), date: date, band: .city, reduceMotion: true, sample: sample)
        let field = CityVoxelFrame(sample: sample, frame: frame, time: 0, flash: 0, cameraScale: 1, interacting: false)
        for (duty, suit, infected) in [(CityResponse.military, false, false), (.military, true, false), (nil, false, true), (nil, false, false)] as [(CityResponse?, Bool, Bool)] {
            func model(_ stage: CityAgentFrame.Remains?) -> CityVoxelActors {
                CityVoxelActors(role: .visitor, state: infected && stage == nil ? .shambleZombie : .idle, angle: 0, seed: 7, phase: 0,
                                field: field, reduceMotion: true, strain: infected ? .outbreak : nil, duty: duty, hazmat: suit, remains: stage)
            }
            let standing = model(nil), fresh = model(.fresh), lying = fresh.worldBox(at: .zero, surfaceZ: 0)
            XCTAssertLessThan(standing.height, 1)
            XCTAssertEqual(lying.minZ, 0)
            XCTAssertLessThan(lying.maxZ, standing.height / 2)
            XCTAssertGreaterThan(lying.footprint.width, standing.height * 0.8)
            XCTAssertLessThan(model(.ash).height, fresh.height)
            XCTAssertLessThan(model(.withered).height, fresh.height)
            XCTAssertFalse(fresh.build().rasterize().pixels.contains { $0.emission > 0 })
        }
    }

    func testRifleShotKnocksDownAndSettlesARealZombie() throws {
        let a = CGPoint(x: 4, y: 4), q = CGPoint(x: 10, y: 4)
        var state = WorldState(field: .init(w: 16, h: 8))
        var crews = [Crew(slot: 2, role: .military, reserve: 0, deployedMask: 0b11111,
                          phase: .working, lane: .init(a, q, reversing: false))]
        let zone = Containment(strength: 1)
        state.motion.spawn(.rifle, 0, .init(4, 4, 0), slot: crews[0].slot)
        state.motion.spawn(.zombie, 0, .init(10, 4, 0))
        state.motion.bodies[1].hp = 1
        let rifle = state.motion.bodies[0].id, victim = state.motion.bodies[1].id
        state.motion.orders(&state.field, crews: &crews, zones: ["": zone], step: 1, seed: 0)
        let shot = try XCTUnwrap(state.motion.events.first { $0.body == rifle })
        XCTAssertEqual(shot.kind, .rifle)
        XCTAssertEqual(shot.from.x, 4)
        XCTAssertEqual(shot.to.x, 10)
        XCTAssertEqual(state.motion.alive(0), 1)
        state.motion.step(&state.field, step: 1)
        let body = try XCTUnwrap(state.motion.bodies.first { $0.id == victim })
        XCTAssertEqual(body.surface, .air)
        XCTAssertGreaterThan(body.p.x, 10)
        XCTAssertEqual(state.motion.alive(0), 0)
        let blood = try XCTUnwrap(state.motion.bloodDrops.first)
        let aim = try XCTUnwrap(blood.aim), landed = blood.position(Double(blood.land))
        XCTAssertEqual(landed, aim)
        XCTAssertEqual(state.field.index(CGPoint(city: landed)), Int(blood.cell))
        state.clock.simTime = WorldClock.dt
        let flying = try XCTUnwrap(CityAgentSystem.figures(world: state.snapshot(), alpha: 0.5).first { $0.id == "combat-\(victim)" })
        XCTAssertGreaterThan(try XCTUnwrap(flying.tilt), 0)
        for tick in 2...12 { state.motion.step(&state.field, step: tick) }
        let corpse = try XCTUnwrap(state.motion.bodies.first { $0.id == victim })
        XCTAssertEqual(corpse.surface, .dead)
        XCTAssertEqual(corpse.hp, 0)
        XCTAssertEqual(corpse.p.z, corpse.floor, accuracy: 0.001)
        XCTAssertEqual(corpse.v, .zero)
        state.clock.simTime = 12 * WorldClock.dt
        let fallen = try XCTUnwrap(CityAgentSystem.figures(world: state.snapshot(), alpha: 1).first { $0.id == flying.id })
        XCTAssertNil(fallen.tilt)
        XCTAssertEqual(fallen.remains, .fresh)
        XCTAssertNil(fallen.effect)
        XCTAssertNotEqual(fallen.state, .shambleZombie)
        state.clock.simTime = corpse.since + 175
        XCTAssertEqual(CityAgentSystem.figures(world: state.snapshot(), alpha: 0).first { $0.id == flying.id }?.remains, .ash)
        XCTAssertEqual(CGPoint(x: fallen.x, y: fallen.y), CGPoint(city: corpse.p))
    }

    func testThermalResponseDeploysAtStandoffAndFiresUpward() throws {
        let sample = try actionReplay("thermal")
        let opening = sample(0)
        XCTAssertNotNil(opening.kaiju.strike)
        var rifle = false, blast = false
        // Only the ground convoy dismounts a rifle squad. The helicopter can arrive
        // first and has a different standoff; the truck drives all the way from base.
        var last: Crew?
        for tick in 1...240 {
            let scene = sample(Double(tick) * WorldClock.dt), w = scene.directives.world
            guard let c = w.crews.first(where: { $0.air == nil && $0.role == .military && $0.thermal != nil }),
                  let aim = c.thermal else { continue }
            last = c
            guard c.phase == .working else { continue }
            let style = c.role.style
            let offset = c.position(1).cityDistance(aim.cityFoot) - CityScale.kaijuReach - hypot(style.length / 2 + 0.2, style.width / 2)
            XCTAssertGreaterThanOrEqual(offset, -0.001)
            XCTAssertLessThanOrEqual(offset, 8.001)
            for event in w.motion.events where event.step == w.step {
                guard w.motion.bodies.contains(where: { $0.id == event.body && $0.slot == c.slot }) else { continue }
                let actor = try XCTUnwrap(scene.agents.first { $0.id == "combat-\(event.body)" })
                let aim = try XCTUnwrap(actor.aim)
                XCTAssertTrue(actor.elevatedAim)
                XCTAssertGreaterThan(aim.z, actor.z)
                XCTAssertGreaterThan(event.to.z, event.from.z)
                rifle = rifle || event.kind == .rifle || event.kind == .miss
                blast = blast || event.kind == .blast
            }
            if rifle && blast { return }
        }
        XCTFail("Expected upward rifle and heavy shots; convoy \(String(describing: last?.phase)) on edge \(last?.edge ?? -1)/\(last?.route.count ?? 0) at \(String(describing: last?.position(1)))")
    }

    func testSustainedStallDispatchesAmberVanThenTechnician() throws {
        let now = Date(timeIntervalSince1970: 1_788_998_400), world = CityWorldSimulation()
        let city = CityScape.build(snapshot: CityScenario.shiftSnapshot(date: now)), paths = CitySceneStaticPaths(scape: city)
        func sample(_ t: Double) throws -> CityFrameState {
            let snapshot = CityScenario.shiftSnapshot(date: now + t)
            world.reconcile(scape: city, date: now + t, reduceMotion: false, observation: .init(snapshot: snapshot, telemetry: try XCTUnwrap(snapshot.telemetry)))
            return world.frame(scape: city, staticPaths: paths, date: now + t, band: .street, reduceMotion: false)
        }
        let first = try sample(0)
        XCTAssertFalse(first.directives.telemetry.plots.values.contains { $0.isStalled })
        _ = try sample(16)
        let report = try sample(32)
        let id = try XCTUnwrap(report.directives.telemetry.plots.first { $0.value.isStalled }?.key)
        var t = 32.0
        func technician(_ crews: [Crew]) -> Crew? { crews.first { $0.role == .utility && $0.plot == id && $0.phase == .working } }
        while t < 90 && technician(world.worldState.crews) == nil {
            t += WorldClock.dt
            _ = world.frame(scape: city, staticPaths: paths, date: now + t, band: .street, reduceMotion: false)
        }
        let deployed = try XCTUnwrap(technician(world.worldState.crews))
        let scene = try sample(t)
        let van = try XCTUnwrap(scene.vehicles.ambient.first { $0.id == deployed.id && $0.parked })
        let workers = scene.agents.filter { $0.duty == .utility && $0.plotID == id }
        XCTAssertEqual(workers.count, 2)
        let tech = try XCTUnwrap(workers.first)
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
