import simd
import XCTest
@testable import ColbyGPUCluster

@MainActor
final class CityWorldDirectorTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 700_000_000)

    private typealias Fixture = (name: String, scape: CityScape, paths: CitySceneStaticPaths, layout: CityFantasyLayout, gpuPlot: CityPlot)

    private func fixture(_ name: String, _ snapshot: ClusterSnapshot) -> Fixture {
        let scape = CityScape.build(snapshot: snapshot)
        let paths = CitySceneStaticPaths(scape: scape)
        let layout = CityWorldSimulation().fantasyLayout(scape: scape, staticPaths: paths)
        return (name, scape, paths, layout, scape.plots.first { !$0.isCivic }!)
    }

    private lazy var colby = fixture("Colby", CityRenderHarness.fixture(.colby, date: now))
    private lazy var demo = fixture("Demo", CityRenderHarness.fixture(.demo, date: now))
    private let quietWorld = WorldState(field: .init(w: 1, h: 1)).snapshot()

    /// Half of 16 GPUs free, nothing queued, no faults: a healthy cluster.
    private func healthy(tier: WeatherTier = .calm) -> CityMythicSignals {
        CityMythicSignals(totalGPUs: 16, usedGPUs: 8, pendingGPU: 0, tier: tier)
    }

    private func frame(_ f: Fixture, at offset: TimeInterval, t: Double, night: Double,
                       tier: WeatherTier = .calm, signals: CityMythicSignals = CityMythicSignals(),
                       showcase: CityFantasyShowcase? = nil, world: WorldSnapshot? = nil) -> CityFantasyFrame {
        let date = now.addingTimeInterval(offset)
        let policy = CityWorldPolicy(night: night, weatherTier: tier, storm: tier == .storm, wind: 0.2)
        let bounds = f.paths.groundWorldBounds
        let sky = CityWorldDirector.Sky(policy: policy, signals: signals, date: date, showcase: showcase, reduceMotion: false)
        var snapshot = world ?? quietWorld
        if world == nil, sky.omens.abyss != nil || sky.omens.carcosa {
            var state = WorldState(field: quietWorld.field)
            state.advance(to: date - 2 * WorldClock.dt)
            state.advance(to: date) { state, _ in state.omens(sky, f.layout, showcase); return .init() }
            snapshot = state.snapshot()
        }
        return CityWorldDirector.vignettes(
            layout: f.layout, sky: sky, showcase: showcase,
            reduceMotion: false,
            kaiju: CityWorldDirector.KaijuPose(x: bounds.midX, y: bounds.midY, heading: -1, bob: 0),
            plots: f.scape.plots, world: snapshot
        )
    }

    func testInteractiveClockCoalescesOnlyWakeGapsAndFollowersShareTheBound() {
        var clock = WorldClock(), follower = WorldClock(), visited: [Int] = []
        clock.advance(to: now, paused: false, coalescingWake: true) { _, _ in }
        follower.follow(clock, at: now, paused: false) { _, _ in }
        clock.advance(to: now + 60, paused: false, coalescingWake: true) { tick, _ in visited.append(tick.step) }
        XCTAssertEqual(visited, Array(1...240))
        follower.follow(clock, at: now + 60, paused: false) { _, _ in }

        let wake = now + 120.125
        visited.removeAll()
        clock.advance(to: wake, paused: false, coalescingWake: true) { tick, _ in visited.append(tick.step) }
        XCTAssertEqual(visited, Array(473...480))
        XCTAssertEqual(clock.beat(at: wake), 120.125)
        visited.removeAll()
        follower.follow(clock, at: wake, paused: false) { tick, _ in visited.append(tick.step) }
        XCTAssertEqual(visited, Array(473...480))
        XCTAssertEqual(follower.beat(at: wake), 120.125)
        let recovery = now + 210
        visited.removeAll()
        clock.advance(to: recovery, paused: false) { tick, _ in visited.append(tick.step) }
        XCTAssertEqual(visited, Array(481...840))
        visited.removeAll()
        follower.follow(clock, at: recovery, paused: false) { tick, _ in visited.append(tick.step) }
        XCTAssertEqual(visited, Array(833...840))
    }

    func testQuietClusterOnACalmDayStaysSerene() {
        for f in [colby, demo] {
            for offset in stride(from: 0.0, to: 3_600, by: 7) {
                let out = frame(f, at: offset, t: 0.55, night: 0)
                XCTAssertTrue(out.alien == nil && !out.hasEldritch && out.meteors.isEmpty && !out.doomsday && out.kaiju.skyBeam == 0 && out.golem.ward == 0 && out.dragon == nil, "\(f.name) +\(offset)s: a vignette fired with no cluster signal")
                XCTAssertNil(out.studySite, f.name)
                XCTAssertEqual(out.fairy?.glow ?? 0, 0, f.name)
                XCTAssertNotNil(out.fairy, "\(f.name): the mushroom ring is a quiet daytime detail")
            }
        }
    }

    func testHealthyIdleHasNoEldritchABrightFairyRingAndCalmRunes() {
        for f in [colby, demo] {
            for (t, night) in [(0.55, 0.0), (0.0, 1.0)] {
                for offset in stride(from: 0.0, to: 1_800, by: 9) {
                    let out = frame(f, at: offset, t: t, night: night, signals: healthy())
                    XCTAssertFalse(out.hasEldritch, "\(f.name) t \(t) +\(offset)s: eldritch on a healthy cluster")
                    XCTAssertNil(out.cthulhu)
                    XCTAssertNil(out.yellowKing)
                    XCTAssertEqual(out.golem.ward, 0)
                    XCTAssertEqual(out.golem.runes, 0, "No CPU load leaves the golem asleep")
                    XCTAssertEqual(out.golem.reasonText, "Moss Golem · slumbering")
                    XCTAssertGreaterThanOrEqual(out.fairy?.glow ?? 0, night > 0.5 ? 0.99 : 0.35,
                                                "Half the GPUs free lights the fairy ring")
                    XCTAssertEqual(out.fairy?.reasonText, "Fairy Ring · 8 GPUs free")
                }
            }
        }
        // The glow follows headroom: a full cluster leaves the ring dark.
        var full = healthy()
        full.usedGPUs = 16
        let dim = frame(colby, at: 0, t: 0, night: 1, signals: full)
        XCTAssertEqual(dim.fairy?.glow ?? 1, 0)
        XCTAssertEqual(dim.fairy?.reasonText, "Fairy Ring · dormant · every GPU busy")
    }

    func testAbyssNeedsBothSaturationAndBacklogAndActsAtTheRim() throws {
        var s = healthy(tier: .storm)
        s.usedGPUs = 15
        XCTAssertNil(frame(colby, at: 0, t: 0.55, night: 0, signals: s).cthulhu)
        s.usedGPUs = 14
        s.pendingGPU = 4
        XCTAssertNil(frame(colby, at: 0, t: 0.55, night: 0, signals: s).cthulhu)
        s.usedGPUs = 15
        let risen = frame(colby, at: 0, t: 0.55, night: 0, signals: s)
        let c = try XCTUnwrap(risen.cthulhu)
        XCTAssertEqual(c.stage, .risen)
        XCTAssertGreaterThan(c.site.y, colby.paths.groundWorldBounds.maxY)
        XCTAssertEqual(c.edge?.y, colby.paths.groundWorldBounds.maxY)
        XCTAssertNotEqual(c.water, c.site)
        XCTAssertEqual(risen.golem.ward, 1)
        XCTAssertFalse(risen.doomsday)
    }

    func testDownCurve() throws {
        let plot = colby.gpuPlot, other = try XCTUnwrap(colby.scape.plots.last { $0.id != plot.id && colby.layout.carcosaCourts[$0.id] != nil })
        var state = WorldState(field: .init(scape: colby.scape, paths: colby.paths))
        state.reconcile(colby.scape.plots, [plot.id: .init(health: .quarantined, downFor: 3_600)], .empty, healthy())
        XCTAssertEqual(state.containments[plot.id]?.strength, 1)
        XCTAssertEqual(frame(colby, at: 0, t: 0.55, night: 0, world: state.snapshot()).golem.threat, plot.footprint.cityCenter)
        // The spore source fades smoothly through the old 2 h cliff (W37 §11.3).
        var last = 1.0
        for downFor in stride(from: 3_700.0, through: 7_800, by: 100) {
            state.reconcile(colby.scape.plots, [plot.id: .init(health: .quarantined, downFor: downFor)], .empty, healthy())
            let s = try XCTUnwrap(state.containments[plot.id]?.strength)
            XCTAssertLessThan(s, last); XCTAssertLessThan(last - s, 0.03); last = s }
        state.reconcile(colby.scape.plots, [plot.id: .init(health: .quarantined, downFor: 10_800)], .empty, healthy())
        state.advance(to: now)
        state.advance(to: now + WorldClock.dt)
        XCTAssertEqual(state.containments[plot.id]?.strength, 0)
        XCTAssertTrue(state.motion.spawned.isEmpty)
        func scene(_ hours: Double, _ second: Double) -> CityFantasyFrame {
            let signals = CityMythicSignals.make(scape: colby.scape, vitals: .init(), sites: [
                plot.id: .init(health: .abandoned, downFor: hours * 3600), other.id: .init(health: .collapsed, downFor: second * 3600)])
            return frame(colby, at: 0, t: 0.55, night: 0, signals: signals)
        }
        XCTAssertNil(scene(11, 0).yellowKing)
        let dawn = scene(12, 11), both = scene(12, 24)
        XCTAssertEqual(dawn.yellowKing?.plotID, plot.id)
        XCTAssertEqual(dawn.yellowKing?.intensity, 0.6)
        XCTAssertEqual(dawn.golem.threat, dawn.yellowKing?.court.center)
        XCTAssertFalse(dawn.doomsday)
        XCTAssertTrue(both.doomsday)
        XCTAssertNil(both.cthulhu)
        XCTAssertEqual(both.yellowKing?.plotID, other.id)
        XCTAssertEqual(try XCTUnwrap(both.yellowKing?.intensity), 0.6 + 0.4 * log1p(1.0) / log1p(27.0), accuracy: 1e-12)
        XCTAssertGreaterThan(try XCTUnwrap(scene(12, 48).yellowKing?.intensity), try XCTUnwrap(both.yellowKing?.intensity))
    }

    func testHealthyStartHasNoMeteorAndIndependentJobsHaveSeparateImpacts() throws {
        let plots = Array(colby.scape.plots.filter { !$0.isCivic }.prefix(2))
        var s = healthy()
        let job = CityMythicSignals.JobBeat(jobID: "42", user: "alex", gpus: 2, own: false, plotIDs: plots.map(\.id), at: now)
        s.started = job
        XCTAssertTrue(frame(colby, at: 1, t: 0, night: 1, signals: s).meteors.isEmpty)
        XCTAssertTrue(frame(colby, at: 3, t: 0.55, night: 0, signals: s).meteors.isEmpty, "No impact without a world tick")
        var state = WorldState(field: .init(scape: colby.scape, paths: colby.paths))
        state.reconcile(colby.scape.plots, [:], .empty, s)
        state.advance(to: now)
        state.schedule(plots[0].id, .init(job: job.jobID, grand: true, handoff: true))
        state.schedule(plots[1].id, .init(job: "43", grand: false, handoff: false))
        state.advance(to: now + 1.125)
        let fall = frame(colby, at: 1, t: 0.55, night: 0, signals: s, world: state.snapshot()).meteor?.fall
        state.advance(to: now + 11.125, paused: true)
        XCTAssertEqual(try XCTUnwrap(fall), 0.5, accuracy: 0.0001)
        XCTAssertEqual(frame(colby, at: 11, t: 0.55, night: 0, signals: s, world: state.snapshot()).meteor?.fall, fall)
        state.advance(to: now + 13)
        let world = state.snapshot(), impacts = frame(colby, at: 3, t: 0.55, night: 0, signals: s, world: world).meteors
        XCTAssertEqual(world.impactText(plots[0].id), "job 42 finished · handoff impact")
        XCTAssertEqual(world.impactText(plots[1].id), "job 43 finished · outbreak impact")
        for m in impacts { XCTAssertEqual(m.reasonText, world.impactText(try XCTUnwrap(m.plotID))) }
        XCTAssertEqual(Set(impacts.compactMap(\.plotID)), Set(plots.map(\.id)))
        XCTAssertEqual(impacts.first { $0.handoff }?.site, plots[0].footprint.cityCenter)
        XCTAssertTrue(impacts.allSatisfy { $0.impact != nil })
        XCTAssertNil(frame(colby, at: 3, t: 0.55, night: 0, signals: s).dragon)
        state.advance(to: now + 10 + CityWorldDirector.handoffDelay + 2)
        let settled = frame(colby, at: CityWorldDirector.handoffDelay + 2, t: 0.55, night: 0, signals: s, world: state.snapshot())
        XCTAssertTrue(settled.meteors.isEmpty)
        XCTAssertEqual(world.craters[plots[1].id], plots[1].footprint.cityCenter)
        XCTAssertGreaterThan(try XCTUnwrap(settled.dragon).opacity, 0)
        state.advance(to: now + 10 + CityWorldDirector.handoffDelay + 4.3)
        let crossing = try XCTUnwrap(frame(colby, at: CityWorldDirector.handoffDelay + 4.3, t: 0.55, night: 0, signals: s, world: state.snapshot()).dragon)
        XCTAssertTrue(plots[0].footprint.contains(CGPoint(x: crossing.x, y: crossing.y)))
        XCTAssertNil(frame(colby, at: 20, t: 0.55, night: 0, signals: s).dragon)
    }

    func testActorsCannotRewriteDestinationsOutsideTheIntentAPI() {
        // Swift preserves the actual key path type when it is upcast. This
        // fails if a trip acquires a bypass setter, including under @testable.
        func readOnly<Actor, Place>(_ key: KeyPath<Actor, Place>, line: UInt = #line) {
            XCTAssertFalse(key is WritableKeyPath<Actor, Place>, "Direct destination mutation bypasses the order owner", line: line)
        }
        readOnly(\CityIntent<Int>.destination)
        readOnly(\CityIntent<CGPoint>.Order.destination)
        readOnly(\Locomotion.Walk.goal)
        readOnly(\Crew.goal)
        readOnly(\Crew.travel.destination)
        readOnly(\CityFleet.Vehicle.target)
        readOnly(\CityFleet.Vehicle.trip.destination)
        readOnly(\Locomotion.Walk.intent.destination)
    }

    func testOpposingStrideRequiresPlantingAndTurningButAnEvacuationCanBreakAway() {
        var course = CityCourse()
        let east = SIMD3<Float>(1, 0, 0)
        XCTAssertTrue(course.plant(east, at: 1, yielding: true))
        XCTAssertFalse(course.plant(-east, at: 1.25, yielding: true))
        XCTAssertTrue(course.turn(at: 2))
        XCTAssertGreaterThan(course.facing.x, 0)
        XCTAssertGreaterThan(abs(course.facing.y), 0)
        XCTAssertFalse(course.turn(at: 6))
        XCTAssertTrue(course.plant(-east, at: 6, yielding: true))
        XCTAssertTrue(course.plant(east, at: 6.25, yielding: false))
        XCTAssertEqual(course.facing.x, 1)
    }

    func testIntentChangesRequireARealEventAndIndependentHistory() {
        var actor = CityIntent<Int>(), unrelated = CityIntent<Int>()
        let first = actor.rest(seed: 71), old = actor
        XCTAssertTrue(actor.request(3, .outing, at: 1))
        XCTAssertFalse(actor.request(9, .outing, at: 10))
        XCTAssertEqual(actor.destination, 3)
        actor.finish(at: 12, dwell: first)
        XCTAssertFalse(actor.request(9, .outing, at: 13))
        XCTAssertTrue(actor.request(9, .outing, at: 12 + first))
        actor.finish(at: 72)
        XCTAssertFalse(actor.request(3, .outing, at: 73), "Do not oscillate between two recent stops")
        XCTAssertTrue(actor.request(4, .outing, at: 73))
        XCTAssertTrue(actor.request(3, .emergency, at: 74))
        XCTAssertEqual(actor.destination, 3)
        var replay = old
        for _ in 0..<30 { _ = unrelated.rest(seed: 22) }
        XCTAssertEqual(actor.rest(seed: 71), replay.rest(seed: 71), "Traffic elsewhere cannot re-roll this actor's break")
    }

    func testBlockedCorridorCannotSpinAnActorBetweenTheSameTwoCorners() {
        var course = CityCourse()
        let east = SIMD3<Float>(1, 0, 0), b = east * 5
        func step(_ v: SIMD3<Float>, from p: SIMD3<Float>, at time: Double) -> Bool {
            course.plant(v, at: time, yielding: true, from: p, radius: 0.3)
        }
        XCTAssertTrue(step(east, from: .zero, at: 0))
        XCTAssertTrue(step(-east, from: b, at: 10))
        XCTAssertTrue(step(east, from: .zero, at: 20))
        XCTAssertFalse(step(-east, from: b, at: 30))
        XCTAssertFalse(step(-east, from: b, at: 60), "Time alone cannot make a failed detour viable")
        XCTAssertTrue(step(.init(0, 1, 0), from: b, at: 61))
        course.newAssignment()
        XCTAssertTrue(step(-east, from: b, at: 70))
    }

    func testBlockedDepartureDoesNotPoisonTheNextDistrictChoice() {
        let landing = CGPoint(x: 245.45199584960938, y: 133.13200378417969)
        let stalled = landing.cityUnit(to: landing)
        let exit = landing.cityUnit(to: CGPoint(x: landing.x + 4, y: landing.y - 3))
        XCTAssertEqual(stalled, .zero, "A stopped actor has no heading preference")
        XCTAssertEqual(stalled.dot(exit), 0)
        XCTAssertEqual(exit.dx, 0.8, accuracy: 1e-8)
        XCTAssertEqual(exit.dy, -0.6, accuracy: 1e-8)
    }

    func testStoppedOutingRemembersTheShoulderInsteadOfTheUnreachedBench() {
        var walk = CityIntent<Int>()
        XCTAssertTrue(walk.request(1, .outing))
        walk.finish()
        XCTAssertTrue(walk.request(9, .outing))
        walk.finish(reached: 2)
        XCTAssertFalse(walk.request(1, .outing))
        XCTAssertFalse(walk.request(2, .outing))
        XCTAssertTrue(walk.request(9, .outing), "The unvisited bench is still an option once the route clears")
    }

    func testKaijuKeepsItsRoamLegThroughRepeatedLightningAndRestsAfterArrival() throws {
        let bank = CityWorldDirector.RouteMetrics([(5, 8), (5, 13)])
        var state = WorldState(field: .init(w: 24, h: 16), seed: 31, kaijuHome: bank)
        state.advance(to: now)
        let slot = try XCTUnwrap(state.crews.firstIndex { $0.role == .kaiju })
        var last = state.crews[slot].position(1), heading: CGVector?, turns = 0, starts = 0
        var wasStartled = false, distance: CGFloat = 0, goal: CGPoint?, landed: Int?
        for tick in 1...156 {
            let date = now + Double(tick) * WorldClock.dt
            // Two pulses, then a sustained flash crossing the refractory boundary.
            let bright = tick == 10 || tick == 12 || (20...134).contains(tick) || tick == 144
            state.advance(to: date) { world, _ in
                _ = world.stepKaiju(date: date, flash: bright ? 1 : 0)
                return .init()
            }
            let pose = state.kaijuPose(date: date, alpha: 1)
            let p = CGPoint(x: pose.x, y: pose.y), step = p.cityDistance(last)
            if step > 0.001 {
                let next = last.cityUnit(to: p)
                if let heading, next.dot(heading) < cos(.pi * 5 / 6) { turns += 1 }
                heading = next
                distance += step
            }
            if tick == 1 { goal = try XCTUnwrap(state.crews[slot].travel.destination) }
            if landed == nil {
                if let target = state.crews[slot].travel.destination { XCTAssertEqual(target, goal) }
                else {
                    XCTAssertLessThan(p.cityDistance(try XCTUnwrap(goal)), 0.03)
                    landed = tick
                }
            } else if let landed, Double(tick - landed) * WorldClock.dt <= 15 {
                XCTAssertEqual(p, last, "A new flash cannot cut the minimum rest short")
            }
            let startled = pose.state == .stormFlinch
            if startled && !wasStartled { starts += 1 }
            if tick == 10 { XCTAssertTrue(startled) }
            if tick == 20 { XCTAssertFalse(startled) }
            if tick == 40 {
                XCTAssertLessThanOrEqual(turns, 1, "One committed stride, not a new destination after each flash")
                XCTAssertGreaterThan(distance, 4, "A reaction must still move a resting giant")
            }
            last = p
            wasStartled = startled
        }
        XCTAssertLessThan(try XCTUnwrap(landed), 96, "Witness the entire 15-second minimum rest")
        XCTAssertEqual(starts, 2, "A held lightning signal must not rearm itself")
        XCTAssertFalse(wasStartled)
    }

    func testKaijuCrewWalksToHeatChargesThenReturnsToItsBank() throws {
        let plot = demo.gpuPlot, bank = CityWorldDirector.RouteMetrics([(5, 8), (5, 12)])
        let id = BuildingID(plotID: plot.id, slot: 0), target = CGPoint(x: 27, y: 10)
        let strike = KaijuPose(x: 18, y: 10, heading: 1, bob: 0, target: target, strike: id, targetZ: 5)
        let lure = CityWorldDirector.KaijuLure(plotID: plot.id, reasonText: "Thermal test")
        let sky = CityWorldDirector.Sky(policy: .init(night: 0, weatherTier: .calm, storm: false, wind: 0),
                                       signals: .init(), date: now, showcase: nil, reduceMotion: true)
        var state = WorldState(field: .init(w: 24, h: 16), kaijuHome: bank)
        state.plots[plot.id] = .init(buildings: [.init(id: id)])
        state.advance(to: now)
        let initial = try XCTUnwrap(state.crews.first { $0.role == .kaiju })
        var previous = initial.position(1), sawApproach = false, sawBeam = false, sawReturn = false
        for step in 1...110 {
            let date = now + Double(step) * WorldClock.dt
            let heat: Float = step < 3 ? 0.5 : step < 18 ? 0.76 : step < 42 ? 0.66 : 0.5
            state.advance(to: date) { state, _ in
                state.plots[plot.id]?.pressure.thermal = heat
                let pose = state.stepKaiju(toward: heat >= 0.74 ? strike : nil, lure: heat >= 0.74 ? lure : nil, date: date, still: true)
                state.latch(pose: pose, plots: [plot], showcase: nil, crater: nil)
                return .init()
            }
            let w = state.snapshot(), c = w.crews[initial.slot], p = c.position(1)
            let k = state.kaijuPose(date: date, still: true, alpha: w.alpha)
            let f = CityWorldDirector.vignettes(layout: demo.layout, sky: sky, showcase: nil, reduceMotion: true, kaiju: k, plots: [], world: w)
            XCTAssertEqual(k.x, c.position(w.alpha).x)
            XCTAssertEqual(k.y, c.position(w.alpha).y)
            XCTAssertLessThanOrEqual(p.cityDistance(previous), 1.2, "step \(step)")
            XCTAssertLessThanOrEqual(c.position(0).cityDistance(previous), 0.001, "substep continuity")
            if !c.deployed { XCTAssertNil(k.strike); XCTAssertEqual(f.kaiju.skyBeam, 0) }
            if !sawBeam && f.kaiju.skyBeam == 0 { XCTAssertFalse(w.log.events.contains(.thermalStrike(id, target))) }
            if c.phase == .rolling || c.phase == .returning { XCTAssertNotNil(k.travelYaw) }
            if f.kaiju.skyBeam > 0 {
                XCTAssertEqual(k.strike, id); XCTAssertEqual(p, CGPoint(x: strike.x, y: strike.y))
                XCTAssertGreaterThanOrEqual(w.beamPhase, 8); sawBeam = true
            }
            sawApproach = sawApproach || c.phase == .rolling
            sawReturn = sawReturn || c.phase == .returning
            previous = p
        }
        XCTAssertTrue(sawApproach && sawBeam && sawReturn)
        XCTAssertEqual(state.log.events.filter { $0 == .thermalStrike(id, target) }.count, 1)
        XCTAssertEqual(state.crews[initial.slot].phase, .idle)
        XCTAssertEqual(previous, initial.position(1))
    }

    func testEldritchRiseInterpolatesAndTheOldCourtSinksBeforeRetargeting() throws {
        let courts = colby.layout.carcosaCourts.keys.sorted()
        let a = try XCTUnwrap(courts.first), b = try XCTUnwrap(courts.last)
        XCTAssertNotEqual(a, b)
        var state = WorldState(field: quietWorld.field)
        state.advance(to: now)
        var previous = (abyss: 0.0, king: 0.0), reachedNewCourt = false
        for tick in 1...70 {
            let date = now + Double(tick) * WorldClock.dt
            var signals = healthy()
            if tick < 26 { signals.usedGPUs = 16; signals.pendingGPU = 4 }
            if tick < 53 {
                let id = tick < 26 ? a : b
                signals.faults = [.init(plotID: id, host: id, downFor: 86_400)]
            }
            let sky = CityWorldDirector.Sky(policy: .init(night: 0, weatherTier: .calm, storm: false, wind: 0),
                                           signals: signals, date: date, showcase: nil, reduceMotion: true)
            state.advance(to: date) { state, _ in state.omens(sky, self.colby.layout, nil); return .init() }
            let w = state.snapshot(), current = (abyss: w.cthulhuRise, king: w.carcosaRise)
            XCTAssertLessThanOrEqual(abs(current.abyss - previous.abyss), 0.12)
            XCTAssertLessThanOrEqual(abs(current.king - previous.king), 0.12)
            if tick == 25 { XCTAssertEqual(current.abyss, 1); XCTAssertEqual(current.king, 1) }
            if w.court?.plotID == b && !reachedNewCourt { XCTAssertEqual(current.king, 0); reachedNewCourt = true }
            if tick >= 26 && !reachedNewCourt && current.king > 0 { XCTAssertEqual(w.court?.plotID, a) }
            previous = current
        }
        XCTAssertTrue(reachedNewCourt)
        XCTAssertEqual(previous.abyss, 0)
        XCTAssertEqual(previous.king, 0)
        XCTAssertNil(state.court)
    }

    func testWeatherAndHeadroomDoNotInventTrafficFromSpace() {
        for tier in [WeatherTier.calm, .storm] {
            var s = healthy(tier: tier)
            s.pendingGPU = 3
            s.cpuLoad = 0.75
            for offset in stride(from: 0.0, to: 100, by: 8) {
                let out = frame(colby, at: offset, t: 0, night: 1, tier: tier, signals: s)
                XCTAssertNil(out.alien)
                XCTAssertNil(out.meteor)
                XCTAssertNil(out.dragon)
                XCTAssertEqual(out.golem.ward, 0)
                XCTAssertGreaterThan(out.golem.runes, 0.5)
            }
        }
    }

    func testFantasySitesAreClearOnColbyAndDemo() {
        for f in [colby, demo] {
            let sites = f.layout.sites
            XCTAssertNotNil(sites.fairyRing, f.name)
            XCTAssertNotNil(sites.crater, f.name)
            XCTAssertNotNil(sites.landing, f.name)
            let bounds = f.paths.groundWorldBounds
            var violations: [String] = []
            for site in sites.footprints {
                let padded = site.rect.insetBy(dx: -CityFantasySites.siteGap, dy: -CityFantasySites.siteGap)
                XCTAssertTrue(bounds.contains(padded), "\(f.name) \(site.name) leaves the ground plate")
                for footprint in f.paths.occupancy.footprints
                where CityWorldDirector.meadowActivityBlockers.contains(footprint.tag) && footprint.rect != site.rect
                    && footprint.rect.intersects(padded) {
                    violations.append("\(site.name) x \(footprint.tag)")
                }
                if f.paths.occupancy.touchesWater(site.rect, margin: CityFantasySites.siteGap) {
                    violations.append("\(site.name) x water")
                }
            }
            XCTAssertEqual(violations, [], f.name)
            let fairy = sites.fairyRing!
            let wood = f.paths.occupancy.footprints.filter { $0.tag == .woodland }.map { footprint in
                hypot(max(footprint.rect.minX - fairy.x, 0, fairy.x - footprint.rect.maxX),
                      max(footprint.rect.minY - fairy.y, 0, fairy.y - footprint.rect.maxY))
            }.min()
            XCTAssertLessThan(wood ?? .infinity, 4, "\(f.name): the fairy ring sits in a woodland meadow")
        }
    }

    func testAbyssBodyAndMonolithsStayBeyondSlabOnBothLayouts() throws {
        for f in [colby, demo] {
            let bounds = f.paths.groundWorldBounds
            XCTAssertGreaterThan(try XCTUnwrap(f.layout.abyss).y, bounds.maxY)
            XCTAssertEqual(f.layout.abyssMonoliths.count, 4)
            XCTAssertTrue(f.layout.abyssMonoliths.allSatisfy { $0.center.y > bounds.maxY })
        }
    }

    func testCarcosaShowcaseDoesNotSubstituteAnUndrainedSite() {
        XCTAssertNil(frame(colby, at: 0, t: 0, night: 1, showcase: .yellowKing).yellowKing)
        var s = healthy()
        s.faults = [.init(plotID: "unmapped", host: "Unmapped", downFor: 0)]
        XCTAssertNil(frame(colby, at: 0, t: 0, night: 1, signals: s, showcase: .yellowKing).yellowKing)
    }

    func testEveryShowcaseProducesItsVignette() throws {
        let broken = try CityRenderHarness.drainedSnapshot(CityRenderHarness.fixture(.colby, date: now), node: colby.gpuPlot.node.name)
        let drained = fixture("Drained showcase", broken)
        let host = drained.gpuPlot
        for showcase in CityFantasyShowcase.allCases {
            let world = CityWorldSimulation()
            world.reconcile(scape: drained.scape, date: now, reduceMotion: false, observation: .init(snapshot: broken))
            let scene = world.frame(scape: drained.scape, staticPaths: drained.paths, date: now, band: .city, reduceMotion: false, fantasyShowcase: showcase)
            let out = scene.fantasy
            switch showcase {
            case .alien:
                XCTAssertNotNil(out.alien)
                XCTAssertTrue((1...2).contains(out.alien?.scouts.count ?? 0))
            case .meteor: XCTAssertNotNil(out.meteor)
            case .zombies: XCTAssertGreaterThan(scene.directives.world.containments[host.id]?.strength ?? 0, 0)
            case .kaijuBeam: XCTAssertGreaterThan(out.kaiju.skyBeam, 0)
            case .golemWard: XCTAssertGreaterThan(out.golem.ward, 0)
            case .dragon:
                let dragon = try XCTUnwrap(out.dragon)
                let escort = scene.wildlife.swifts
                XCTAssertFalse(escort.isEmpty)
                XCTAssertTrue(escort.allSatisfy { hypot($0.x - dragon.x, $0.y - dragon.y) < 21 && $0.z < dragon.z })
                let street = world.frame(scape: drained.scape, staticPaths: drained.paths, date: now,
                                         band: .street, reduceMotion: false, fantasyShowcase: showcase)
                XCTAssertEqual(street.wildlife.swifts, escort, "A camera change cannot advance the escort")
                XCTAssertEqual(street.wildlife.ducks, scene.wildlife.ducks)
            case .cthulhu:
                XCTAssertEqual(out.cthulhu?.stage, .risen)
                XCTAssertNil(out.yellowKing)
            case .yellowKing:
                XCTAssertEqual(out.yellowKing?.plotID, host.id)
                XCTAssertNil(out.cthulhu)
            case .eldritch:
                XCTAssertEqual(out.cthulhu?.stage, .risen)
                XCTAssertEqual(out.yellowKing?.plotID, host.id)
                XCTAssertEqual(out.golem.ward, 1)
                XCTAssertGreaterThan(out.kaiju.skyBeam, 0)
            }
        }
    }

}

@MainActor
final class WorldEventsTests: XCTestCase {
    func testConduitCascadeAndRecoveryRespectHopDistance() {
        var near = WorldField.Conduit(a: 0, b: 1, fabric: true, conductance: 1, target: 1.8)
        var far = WorldField.Conduit(a: 2, b: 3, fabric: true, conductance: 1, target: 1.8, hops: 3)
        for _ in 0..<30 { near.advance(dt: 0.05); far.advance(dt: 0.05) }
        XCTAssertLessThan(near.speed, far.speed)
        XCTAssertLessThan(near.phase, far.phase)
        for _ in 0..<540 { near.advance(dt: 0.05); far.advance(dt: 0.05) }
        XCTAssertEqual(near.speed, 1.8, accuracy: 0.036)
        XCTAssertEqual(far.speed, 1.8, accuracy: 0.036)
        near.target = 9; far.target = 9
        for _ in 0..<30 { near.advance(dt: 0.05); far.advance(dt: 0.05) }
        XCTAssertGreaterThan(near.speed, far.speed)
    }
    func testConduitHeatConservedAndHardwareRepaired() {
        var heat = [0.1, 0.3, 1.2, 0.0]
        let edges = (0..<3).map { WorldField.Conduit(a: $0, b: $0 + 1, fabric: true, conductance: 0.9) }
        for _ in 0..<600 {
            WorldField.exchangeHeat(&heat, edges: edges, dt: WorldClock.dt)
            XCTAssertEqual(heat.reduce(0, +), 1.6, accuracy: 1e-8)
        }
        XCTAssertGreaterThan(heat[3], 0.2)
        var rig = WorldField.Hardware(drive: 0.006)
        for _ in 0..<20 { rig.step(.kiosk, fire: 0, techs: 0, dt: 1) }
        XCTAssertLessThan(rig.x, 0.8)
        rig.drive = 0
        for _ in 0..<100 { rig.step(.kiosk, fire: 0, techs: 1, dt: 1) }
        XCTAssertEqual(rig.x, 1)
    }
    private let now = Date(timeIntervalSinceReferenceDate: 710_000_000)
    private static let city = CityScape.build(snapshot: CityRenderHarness.fixture(.demo, date: Date(timeIntervalSinceReferenceDate: 710_000_000)))
    private static let paths = CitySceneStaticPaths(scape: city)
    private static let field = WorldField(scape: city, paths: paths)

    func testLoadedCitySharesTheBridgeBetweenFreightAndCommuters() throws {
        var prior: ClusterSnapshot?
        let snapshot = try CityRenderHarness.replay("w43-freight-1w", at: now, prior: &prior, ledger: CityWorldSimulation().siteLedger)
        let network = CityFleet.Network(scape: CityScape.build(snapshot: snapshot))
        let depot = try XCTUnwrap(network.depot)
        var fleet = CityFleet(network: network)
        let work = Array(network.lots.indices)
        func step(blocked: Bool) {
            fleet.step(dt: WorldClock.dt, population: 1_419, ioBytesPerSecond: 16e9, workplaces: work,
                       freight: [], occupied: { _ in blocked })
            XCTAssertTrue(fleet.isConserved)
        }
        step(blocked: true)
        XCTAssertEqual(fleet.census.offmap, fleet.census.total)
        XCTAssertFalse(network.portals.contains(network.lots[depot].node))
        step(blocked: false)
        let truck = try XCTUnwrap(fleet.roadVehicles().first { $0.paintRow == .freightTruck })
        XCTAssertEqual(truck.worldPosition.cityDistance(CityRoadNetwork.commuteLaneEntry), 0, accuracy: 0.001)
        step(blocked: true)
        XCTAssertEqual(fleet.roadVehicles().first { $0.id == truck.id }?.worldPosition, truck.worldPosition)
        step(blocked: false)
        let moved = try XCTUnwrap(fleet.roadVehicles().first { $0.id == truck.id })
        XCTAssertGreaterThan(moved.y, truck.y)
        XCTAssertLessThanOrEqual(moved.y - truck.y, CityFleet.Kind.truck.cruise * WorldClock.dt)
        for _ in 0..<Int(10 * CityFleet.portalSeconds / WorldClock.dt) {
            step(blocked: false)
            if fleet.roadVehicles().contains(where: { $0.paintRow == nil }) { return }
        }
        XCTFail("No commuter admitted alongside freight")
    }

    func testVanReservesBothStripesWhenItCannotWaitBetweenThem() throws {
        let city = CityScape.build(snapshot: CityRenderHarness.fixture(.colby, date: now))
        let traffic = city.trafficControl, style = CityScale.Vehicle.van
        let stripes = traffic.crosswalks.filter(\.crossesHorizontal)
        for entry in stripes {
            guard let exit = stripes.first(where: {
                $0.center.y == entry.center.y && $0.band.minX > entry.band.maxX &&
                    $0.band.minX - entry.band.maxX < style.length + CityTrafficControl.stopBarGap
            }) else { continue }
            let p = entry.center, q = exit.center
            let route = CityWorldDirector.RouteMetrics([p.cityPair, (q.x + style.length, q.y)])
            var van = Locomotion.Lane(path: .init(route), style: style, cruise: 3, start: now, admitted: true)
            var occupied = Set<Int>()
            traffic.occupyCrosswalks(for: van, in: &occupied)
            let curb = exit.landings.0
            XCTAssertTrue(occupied.contains { traffic.crosswalks[$0] == exit })
            XCTAssertFalse(traffic.permitsStep(from: curb, to: q, at: now, vehiclesInCrosswalks: occupied))
            van.advance(q.x - p.x + style.length)
            occupied.removeAll()
            traffic.occupyCrosswalks(for: van, in: &occupied)
            XCTAssertFalse(occupied.contains { traffic.crosswalks[$0] == exit })
            return
        }
        XCTFail("Expected a narrow Colby junction")
    }

    func testCarClearsCrossingBesideCrowdButStopsForWalkerAhead() throws {
        let traffic = Self.city.trafficControl
        let zebra = try XCTUnwrap(traffic.crosswalks.first { $0.crossesHorizontal && $0.band.height > 2 })
        let p = zebra.band.cityCenter, heading = CGVector(dx: 1, dy: 0)
        let style = CityScale.Vehicle.sedan
        let route = CityWorldDirector.RouteMetrics([p.cityPair, p.cityShift(heading, 2 * style.length).cityPair])
        let car = Locomotion.Lane(path: .init(route), style: style, cruise: 3, start: now, admitted: true)
        let hull = Locomotion.VehicleHull(center: p, heading: heading, style: style)
        let shoulder = p.cityShift(heading, min(zebra.band.width, style.length) / 4).cityShift(heading.cityNormal, style.width / 2)
        let beside = CGPoint(city: hull.push(SIMD3(Float(shoulder.x), Float(shoulder.y), hull.z), radius: Locomotion.Kind.civilian.trait.radius))
        XCTAssertTrue(zebra.band.contains(beside))
        func step(_ start: Locomotion.Lane, walker: CGPoint) -> CGFloat {
            var drivers = [start], state = CityTrafficControl.RoadState()
            let limits = traffic.limits(["car"], &drivers, state: &state, nearby: WorldSpace([start.position]),
                                        pedestrians: traffic.occupied([walker]), at: now, dt: WorldClock.dt)
            drivers[0].advance(toward: limits[0], dt: WorldClock.dt)
            return drivers[0].distance
        }
        XCTAssertGreaterThan(step(car, walker: beside), 0)
        let nose = p.cityShift(heading, -(style.length / 2 + CGFloat(Locomotion.Kind.civilian.trait.radius)))
        let approach = CityWorldDirector.RouteMetrics([nose.cityPair, p.cityShift(heading, 2 * style.length).cityPair])
        XCTAssertEqual(step(.init(path: .init(approach), style: style, cruise: 3, start: now, admitted: true), walker: p), 0)
    }

    func testDepotAirfieldClearance() throws {
        func check(_ name: String, _ city: CityScape, _ paths: CitySceneStaticPaths) throws {
            let depot = try XCTUnwrap(paths.pathGraph.depotRoutes, name)
            XCTAssertEqual(depot.pads.count, 2, name)
            XCTAssertEqual(depot.shuttlePads.count, 3, name)
            for (a, b) in depot.pads.cityEdges {
                XCTAssertLessThan(a.cityDistance(b), 2 * CityPathGraph.Depot.padWidth, "\(name) split helicopter compound")
            }
            let helipads = depot.pads.map { $0.citySquare(CityPathGraph.Depot.padWidth / 2) }
            let shuttles = depot.shuttlePads.map { $0.citySquare(CityPathGraph.Depot.shuttlePadWidth / 2) }
            let skiff = CityVoxelSkiff(beat: 0, still: true, crates: 0).sculpt()
            let skiffs = depot.shuttlePads.map { skiff.worldBox(at: $0, z: 0, angle: 0, scale: CityVoxelSkiff.scale) }
            for (i, hull) in skiffs.enumerated() {
                XCTAssertFalse(skiffs.prefix(i).contains { hull.footprint.intersects($0.footprint) }, "\(name) skiff \(i) ducts collide")
                XCTAssertFalse(depot.canopy.box.projectedBounds.intersects(hull.projectedBounds), "\(name) skiff \(i) behind canopy")
                XCTAssertTrue(paths.forestIndices(intersecting: hull.projectedBounds).isEmpty, "\(name) skiff \(i) behind tree")
            }
            let pads = helipads + shuttles
            let trees = paths.forest + city.plots.flatMap(\.trees)
            let trucks = depot.berths.map { CityVoxelVehicles.footprint(center: $0.start, heading: $0.heading, style: .serviceTruck) }
            let cars = city.parkingBays + city.parkingLotSpots
            let truck = CityScale.Vehicle.serviceTruck, awning = depot.canopy.box
            XCTAssertGreaterThan(awning.minZ, truck.height, name)
            XCTAssertLessThan(awning.minZ, 4 * truck.height, name)
            XCTAssertTrue(depot.berths.contains { awning.footprint.contains($0.start) }, name)
            for i in depot.berths.indices {
                let post = depot.canopyPost(i)
                XCTAssertTrue(awning.footprint.contains(post), name)
                XCTAssertFalse(trucks.contains { $0.intersects(post.citySquare(0.15)) }, name)
            }
            for (index, pad) in pads.enumerated() {
                let label = "\(name) pad \(index) at \(pad.cityCenter)"
                XCTAssertTrue(paths.groundWorldBounds.contains(pad), label)
                XCTAssertTrue(depot.airfieldAprons.contains { $0.cityInset(-1e-6).contains(pad) }, "\(label) outside pavement")
                XCTAssertFalse(pads.prefix(index).contains(where: pad.intersects), label)
                XCTAssertFalse(pad.intersects(depot.depot), label)
                XCTAssertFalse(trucks.contains(where: pad.intersects), label)
                XCTAssertFalse(cars.contains { pad.intersects($0.footprint) }, label)
                XCTAssertFalse(trees.contains { tree in
                    pad.cityDistance(to: CGPoint(x: tree.x, y: tree.y)) < CitySceneStaticPaths.treeCanopyRadius(tree)
                }, label)
                for obstacle in paths.occupancy.footprints where pad.intersects(obstacle.rect) {
                    XCTFail("\(label) intersects \(obstacle.tag) at \(obstacle.rect)")
                }
                for obstacle in paths.occupancy.polygons where obstacle.intersects(rect: pad) {
                    XCTFail("\(label) intersects \(obstacle.tag)")
                }
                for p in pad.cityCorners + [pad.cityCenter] {
                    XCTAssertEqual(paths.terrain.elevation(p.x, p.y), 0, label)
                }
            }
        }
        try check("Demo", Self.city, Self.paths)
        let colby = CityScape.build(snapshot: CityRenderHarness.fixture(.colby, date: now))
        try check("Colby", colby, .init(scape: colby))
        let civic = CityScape.build(snapshot: CityRenderHarness.fixture(.civic, date: now))
        try check("Civic", civic, .init(scape: civic))
        let live = CityScape.build(snapshot: LocomotionTests.liveColby)
        try check("Live Colby", live, .init(scape: live))
    }

    private func completion(civic: Bool, partial: Bool, terminal: String = "COMPLETED") throws -> (CityPlot, CityFrameState, WorldSnapshot) {
        let name = civic ? "c1" : "n1"
        func poll(_ ids: [String], _ date: Date) -> ClusterSnapshot {
            let jobs = ids.map { ClusterJob(id: $0, user: "alex", name: "compute", state: "RUNNING", elapsedSeconds: 10,
                limitSeconds: 600, remainingSeconds: 590, nodeList: name, reason: "",
                gpuRequests: civic ? nil : [.init(type: "H200", count: 1)]) }
            let node = ClusterNode(name: name, gres: civic ? [] : [.init(gpuType: "H200", profile: "h200", vramGB: 141, count: 2, used: jobs.count)],
                state: jobs.isEmpty ? "idle" : "allocated", status: jobs.isEmpty ? .idle : .busy, stateLabel: jobs.isEmpty ? "Idle" : "Allocated",
                jobs: jobs, cpu: civic ? .init(total: 128, allocated: jobs.count * 16) : nil, kind: civic ? .cpu : .gpu)
            var snapshot = ClusterSnapshot(generatedAt: date, nodes: civic ? [] : [node], pending: [])
            if civic { snapshot.cpuNodes = [node] }
            return snapshot
        }
        let before = poll(partial ? ["100", "101"] : ["100"], now), after = poll(partial ? ["101"] : [], now + 1)
        let simulation = CityWorldSimulation(), original = CityScape.build(snapshot: before)
        let id = try XCTUnwrap(original.allocations.primaryPlotID(for: "100")), paths = CitySceneStaticPaths(scape: original)
        let plot = try XCTUnwrap(original.plots.first { $0.id == id }), changed = original.updatingActivity(from: after)
        simulation.reconcile(scape: original, date: now, reduceMotion: true, observation: .init(snapshot: before))
        _ = simulation.frame(scape: original, staticPaths: paths, date: now, band: .city, reduceMotion: true)
        simulation.reconcile(scape: changed, date: now + 1, reduceMotion: false,
            observation: .init(snapshot: after, hubEvents: [.init(type: .jobTerminal, jobID: "100", state: terminal)]))
        func frame(_ t: Double) -> CityFrameState {
            simulation.frame(scape: changed, staticPaths: paths, date: now + t, band: .city, reduceMotion: false)
        }
        return (plot, frame(1), frame(5).directives.world)
    }

    func testPartialCompletionOnlyShowsGentleExit() throws {
        for civic in [true, false] {
            let (plot, exit, world) = try completion(civic: civic, partial: true)
            XCTAssertNotNil(exit.gentlePuffsByPlot[plot.id])
            XCTAssertTrue(exit.fantasy.meteors.isEmpty)
            XCTAssertTrue(world.craters.isEmpty)
            XCTAssertNil(world.impactText(plot.id))
            XCTAssertNil(world.containments[plot.id])
            XCTAssertEqual(world.building(.init(plotID: plot.id, slot: 0))?.integrity, 1)
        }
    }

    func testVacatingLastJobImpactsTheReleasedPlot() throws {
        for civic in [true, false] {
            let (plot, exit, world) = try completion(civic: civic, partial: false)
            XCTAssertEqual(exit.fantasy.meteor?.fall, 0)
            XCTAssertNil(exit.directives.world.impactText(plot.id))
            XCTAssertEqual(world.craters[plot.id], plot.footprint.cityCenter)
            XCTAssertGreaterThan(world.field.index(plot.footprint.cityCenter).map { world.field.gougeDepth($0) } ?? 0, 0)
            XCTAssertLessThan(world.building(.init(plotID: plot.id, slot: 0))?.integrity ?? 1, 1)
            XCTAssertEqual(world.impactText(plot.id), "job 100 finished · outbreak impact")
            XCTAssertTrue(world.log.events.contains(.impact(plot.footprint.cityCenter, job: "100", plot: plot.id, handoff: false)))
        }
    }

    func testOnlyViolentDeathsSeedFullStrengthOutbreaks() throws {
        for code in ["FAILED", "OUT_OF_MEMORY", "NODE_FAIL", "TIMEOUT", "CANCELLED", "PREEMPTED"] {
            let (plot, exit, world) = try completion(civic: false, partial: false, terminal: code)
            if code == "CANCELLED" || code == "PREEMPTED" {
                XCTAssertNotNil(exit.gentlePuffsByPlot[plot.id], code)
                XCTAssertTrue(world.craters.isEmpty && world.containments.isEmpty, code)
            } else {
                XCTAssertEqual(world.containments[plot.id]?.strength, 1, code)
                let ord = try XCTUnwrap(world.field.ordinal[plot.id])
                XCTAssertEqual(world.motion.spawned[ord], 14, code)
                XCTAssertGreaterThan(world.motion.alive(ord), 0, code)
            }
        }
    }

    func testEightDeviceFinishLeavesOneBoundedEpisodeThenVerifiedIdleDecay() throws {
        for distributed in [false, true] {
            let hosts = distributed ? ["n1", "n2"] : ["n1"], count = 8 / hosts.count
            let job = ClusterJob(id: "42", user: "alex", name: "train", state: "RUNNING", elapsedSeconds: 20,
                limitSeconds: 50, remainingSeconds: 30, nodeList: hosts.joined(separator: ","), reason: "",
                gpuRequests: [.init(type: "h200", count: count)])
            func poll(_ offset: Double) -> ClusterSnapshot {
                let busy = offset == 0, date = now + offset
                let nodes = hosts.map { name in
                    ClusterNode(name: name, gres: [.init(gpuType: "H200", profile: "h200", vramGB: 141, count: count, used: busy ? count : 0)],
                        state: busy ? "ALLOCATED" : "IDLE", status: busy ? .busy : .idle, stateLabel: busy ? "Allocated" : "Idle", jobs: busy ? [job] : [])
                }
                let devices = (0..<count).map { GPUDeviceTelemetry(index: $0, name: "H200", utilizationPercent: busy ? 90 : 0) }
                let sensors = Dictionary(uniqueKeysWithValues: hosts.map { ($0, GPUNodeTelemetry(name: $0, devices: devices)) })
                return .init(generatedAt: date, nodes: nodes, pending: [], telemetry: .init(sampledAt: date, nodes: sensors),
                             terminalStates: busy ? [:] : ["42": "COMPLETED"])
            }
            let sim = CityWorldSimulation(), city = CityScape.build(snapshot: poll(0)), paths = CitySceneStaticPaths(scape: city)
            let anchor = try XCTUnwrap(city.allocations.primaryPlotID(for: "42"))
            func observe(_ t: Double) -> CityScape {
                let snapshot = poll(t), next = city.updatingActivity(from: snapshot)
                sim.reconcile(scape: next, date: now + t, reduceMotion: false, observation: .init(snapshot: snapshot, telemetry: snapshot.telemetry!))
                return next
            }
            func frame(_ map: CityScape, _ t: Double) -> CityFrameState {
                sim.frame(scape: map, staticPaths: paths, date: now + t, band: .city, reduceMotion: false)
            }
            _ = frame(observe(0), 0)
            let idle = observe(1), entry = frame(idle, 1)
            XCTAssertEqual(entry.fantasy.meteors.compactMap(\.plotID), [anchor])
            var hit = entry.directives.world
            for tick in 5...16 where hit.craters[anchor] == nil { hit = frame(idle, Double(tick) / 4).directives.world }
            XCTAssertEqual(Set(hit.craters.keys), [anchor])
            XCTAssertEqual(Set(hit.containments.keys), [anchor])
            XCTAssertLessThan(try XCTUnwrap(hit.containments[anchor]?.strength), 1)
            for p in idle.plots where p.id != anchor {
                let center = p.footprint.cityCenter, cell = try XCTUnwrap(hit.field.index(center))
                XCTAssertEqual(hit.field.scorch[cell], 0)
                XCTAssertTrue(hit.parcels.contains { $0.kind == .debris && $0.mass == 160 && $0.aim.map { CGPoint(city: $0).cityDistance(center) < 0.001 } == true })
            }
            var paused = try XCTUnwrap(sim.worldState)
            paused.advance(to: now + 500, paused: true)
            XCTAssertEqual(paused.phase(anchor), hit.phase(anchor))
            let clean = frame(idle, 180).directives.world
            let phases: [ContainmentPhase] = clean.log.events.compactMap {
                if case let .containment(id, phase) = $0, id == anchor { return phase }
                return nil
            }
            XCTAssertEqual(phases.first, .spreading)
            XCTAssertEqual(phases.last, .cleared)
            XCTAssertTrue(clean.containments.isEmpty && clean.craters.isEmpty)
            XCTAssertTrue(clean.field.infection.allSatisfy { $0 == 0 })
            XCTAssertEqual(clean.plots[anchor]?.life, .vacant)
            XCTAssertNil(clean.craters[anchor])
            for offset in stride(from: 61, through: 1621, by: 60) { _ = observe(Double(offset)) }
            XCTAssertEqual(sim.sites[anchor]?.wear.band, .maintained)
            _ = observe(1681)
            XCTAssertEqual(sim.sites[anchor]?.wear.band, .weathered)
        }
    }
    func testTierQueueCanTakeEitherHostWithoutStartingAnOutbreak() throws {
        var prior: ClusterSnapshot?
        let before = try CityRenderHarness.replay("maintenance", at: now, prior: &prior, ledger: .init())
        let city = CityScape.build(snapshot: before), paths = CitySceneStaticPaths(scape: city)
        for host in ["n1", "n2"] {
            let sim = CityWorldSimulation()
            sim.reconcile(scape: city, date: now, reduceMotion: false, observation: .init(snapshot: before))
            let first = sim.frame(scape: city, staticPaths: paths, date: now, band: .street, reduceMotion: false)
            let queue = first.directives.telemetry.ledger
            XCTAssertNil(queue.stagingBadge("n1"))
            XCTAssertEqual(queue.stagingBadge("n2"), "4+")
            XCTAssertEqual(queue.depth("c1-cpu"), 12)
            XCTAssertEqual(queue.stagingBadge("c1-cpu"), "4+")
            XCTAssertNil(queue.stagingBadge("c2-cpu"))
            XCTAssertEqual(queue.moorings(canyon: paths.canyon, time: 0, identity: .init()).count, 3)
            var after = before
            let index = try XCTUnwrap(after.nodes.firstIndex { $0.name == host })
            let old = after.nodes[index], gpu = try XCTUnwrap(old.gres.first)
            after.nodes[index] = .init(name: host, gres: [.init(gpuType: gpu.gpuType, profile: gpu.profile, vramGB: gpu.vramGB, count: 1, used: 0)],
                state: "IDLE", status: .idle, stateLabel: "Idle", jobs: [])
            after.generatedAt = now + 1
            after.terminalStates = [try XCTUnwrap(old.jobs.first?.id): "COMPLETED"]
            let changed = city.updatingActivity(from: after)
            sim.reconcile(scape: changed, date: now + 1, reduceMotion: false, observation: .init(snapshot: after))
            let frame = sim.frame(scape: changed, staticPaths: paths, date: now + 6, band: .street, reduceMotion: false)
            let world = frame.directives.world
            XCTAssertEqual(world.impacts[host]?.handoff, true)
            XCTAssertNotNil(world.craters[host])
            XCTAssertNil(world.containments[host])
            XCTAssertEqual(world.containments["n3"]?.strength, 0, "The maintenance cordon stays up without an outbreak")
            XCTAssertTrue(world.field.infection.allSatisfy { $0 == 0 })
            XCTAssertFalse(frame.agents.contains { $0.infectionOrigin != nil })
        }
    }

    private func impact(reclaim: Bool = false, kaijuHome: ((CityPlot) -> CityWorldDirector.RouteMetrics)? = nil) throws -> (WorldState, CityPlot) {
        let plot = try XCTUnwrap(Self.city.plots.first { !$0.isCivic && !$0.buildings.isEmpty })
        let ward = reclaim ? CGPoint(x: plot.footprint.minX - 20, y: plot.footprint.midY) : nil
        var state = WorldState(field: Self.field, wardCenter: ward, kaijuHome: kaijuHome?(plot))
        state.advance(to: now)
        state.advance(to: now + 0.25) { state, _ in
            state.reconcile(Self.city.plots, [:], .empty, .init())
            // A localized impact no longer demolishes a sound hall. Preload
            // structural wear so the shock itself must cause the collapse.
            if reclaim { state.damage(.init(plotID: plot.id, slot: 0), by: 0.9) }
            state.impact(plot.footprint.cityCenter, plot: plot.id, handoff: false, radius: min(plot.w, plot.d) * 0.48)
            return .init()
        }
        return (state, plot)
    }

    func testEachCordonEnclosesOnlyItsOwnPlotOnSharedHosts() throws {
        let city = CityScape.build(snapshot: CityRenderHarness.fixture(.colby, date: now))
        let field = WorldField(scape: city, paths: CitySceneStaticPaths(scape: city))
        let shared = city.blocks.filter { $0.plotIDs.count > 1 }
        XCTAssertFalse(shared.isEmpty)
        for block in shared {
            for id in block.plotIDs {
                let plot = try XCTUnwrap(field.bounds[id]), ring = try XCTUnwrap(field.perimeters[id])
                XCTAssertTrue(ring.contains(plot))
                XCTAssertTrue(plot.cityInset(-1).contains(ring))
                for other in block.plotIDs where id != other {
                    XCTAssertFalse(ring.intersects(try XCTUnwrap(field.bounds[other])), "\(id) sweeps in \(other)")
                }
            }
        }
    }

    func testSporeTicksDepositDiffuseAndDecayLocally() throws {
        let city = CityScape.build(snapshot: CityRenderHarness.fixture(.colby, date: now))
        let field = WorldField(scape: city, paths: .init(scape: city)), plot = try XCTUnwrap(city.plots.first(where: \.isCivic))
        let id = plot.id, ord = try XCTUnwrap(field.ordinal[id]), r = plot.footprint
        let cells = field.cells(in: r).filter { field.plot[$0] == ord && field.flags[$0] & WorldField.walkable != 0 }
        func neighbors(_ i: Int) -> [Int] {
            var free: [Int] = []
            field.neighbors(i) { if cells.contains($0) { free.append($0) } }
            return free }
        let source = try XCTUnwrap(cells.first { neighbors($0).count >= 2 })
        let adjacent = neighbors(source), sealed = adjacent[0], exposed = adjacent[1], p = field.center(source)
        let remote = try XCTUnwrap(cells.first { field.center($0).cityDistance(p) > 2 * field.cell })
        var state = WorldState(field: field)
        state.advance(to: now)
        state.advance(to: now + WorldClock.dt, inputs: { w, _ in
            w.reconcile(city.plots, [:], .empty, .init())
            w.seedZone(id, strength: 1)
            w.motion.spawn(.zombie, ord, .init(Float(p.x), Float(p.y), Float(field.plotZ[Int(ord)])))
            w.motion.spawned[ord] = 1
            w.field.claim([sealed], towers: [], ordinal: ord, adding: true)
            w.field.setWall(sealed, 255)
            w.field.infection[remote] = 17
            return .init() })
        XCTAssertEqual(state.field.infection[source], 0)
        state.advance(to: now + 2 * WorldClock.dt)
        XCTAssertEqual(state.field.infection[source], 48)
        XCTAssertEqual(state.field.infection[exposed], 0)
        XCTAssertEqual(state.field.infection[remote], 16)
        state.advance(to: now + 3 * WorldClock.dt)
        XCTAssertEqual(state.field.infection[source], 48)
        state.advance(to: now + 4 * WorldClock.dt)
        XCTAssertEqual(state.field.infection[source], 96)
        XCTAssertEqual(state.field.infection[sealed], 0)
        XCTAssertEqual(state.field.infection[exposed], 8)
        XCTAssertEqual(state.field.infection[remote], 0)
        state.advance(to: now + 5 * WorldClock.dt, inputs: { w, _ in
            w.motion.bodies[0].hp = 0
            return .init() })
        XCTAssertEqual(state.phase(id), .sweeping)
        XCTAssertEqual(state.snapshot().phase(id), .sweeping)
        XCTAssertTrue(state.log.events.contains(.containment(id, .sweeping)))
    }

    func testMilitaryHoldsTheLineBeforeConstruction() throws {
        var (state, plot) = try impact()
        XCTAssertEqual(state.phase(plot.id), .spreading)
        for i in 2...160 {
            state.advance(to: now + Double(i) / 4)
            if state.phase(plot.id) == .holding { break }
        }

        let unit = try XCTUnwrap(state.crews.first { $0.deployed && $0.role == .military && $0.plot == plot.id })
        let truck = unit.position(1)
        let zone = try XCTUnwrap(state.containments[plot.id])
        XCTAssertEqual(state.phase(plot.id), .holding)
        XCTAssertEqual(state.snapshot().phase(plot.id), .holding)
        XCTAssertTrue((1...4).contains(zone.towers.count))
        XCTAssertTrue(zone.towers.allSatisfy(zone.blueprint.contains))
        XCTAssertTrue(zone.blueprint.contains { state.field.flags[$0] & WorldField.road != 0 })
        XCTAssertTrue(zone.blueprint.allSatisfy { state.field.sealed[$0] == 0 && state.field.flags[$0] & WorldField.barrier == 0 })
        // Keep the call live without forcing the two engineers to fight at the truck.
        let ord = try XCTUnwrap(state.field.ordinal[plot.id])
        let p = try XCTUnwrap(plot.footprint.cityInset(1).cityCorners.max { $0.cityDistance(truck) < $1.cityDistance(truck) })
        state.motion.bodies.removeAll { !$0.kind.crew }
        state.motion.spawn(.zombie, ord, .init(Float(p.x), Float(p.y), Float(state.field.plotZ[Int(ord)])))
        state.motion.spawned[ord] = 1
        for tick in (state.clock.step + 1)...480 {
            let builders = state.motion.bodies.filter { ($0.kind == .heavy || $0.kind == .hazmat) && $0.load == 1 && $0.hp > 0 }
            state.advance(to: now + Double(tick) * WorldClock.dt)
            for b in state.motion.bodies where b.load == 1 && !builders.contains(where: { $0.id == b.id }) {
                let dock = try XCTUnwrap(state.motion.serviceDock(unit, member: b.member, field: state.field))
                XCTAssertLessThanOrEqual(CGPoint(city: b.prev).cityDistance(CGPoint(city: dock)), 0.60001)
            }
            if let i = zone.blueprint.first(where: { state.field.sealed[$0] > 0 }) {
                XCTAssertTrue(builders.contains { CGPoint(city: $0.p).cityDistance(state.field.center(i)) <= 0.90001 })
                return
            }
            if state.containments[plot.id] == nil { break }
        }
        XCTFail("The squad held the perimeter but never delivered a block")
    }

    func testWallBuildRequiresLoadedWorkersAtTheCell() throws {
        let lots = Self.city.plots.filter { !$0.isCivic }, a = try XCTUnwrap(lots.first?.id), b = try XCTUnwrap(lots.last?.id)
        var state = WorldState(field: Self.field)
        state.reconcile(Self.city.plots, [a: .init(fortified: true), b: .init(fortified: true)], .empty, .init())
        state.advance(to: now)
        var complete = false
        for tick in 1...480 {
            let old = state.field.sealed, crew = state.motion.bodies.filter { $0.kind == .worker && $0.load == 1 && $0.hp > 0 }
            state.advance(to: now + Double(tick) * WorldClock.dt)
            var built = 0
            for (id, zone) in state.containments {
                for i in zone.blueprint where state.field.sealed[i] > 0 {
                    built += 1
                    let hp = state.field.sealed[i], p = state.field.center(i)
                    guard hp != old[i] else { continue }
                    let builders = crew.count { $0.plot == state.field.ordinal[id] && CGPoint(city: $0.p).cityDistance(p) <= 0.90001 }
                    let blocks = (Int(hp) - Int(old[i]) + 63) / 64
                    XCTAssertGreaterThan(blocks, 0)
                    XCTAssertLessThanOrEqual(blocks, builders, "\(id) cell \(i) on tick \(tick)")
                    XCTAssertEqual(hp, UInt8(clamping: Int(old[i]) + 64 * blocks))
                    if hp == 255 { complete = true; XCTAssertNotEqual(state.field.flags[i] & WorldField.walled, 0) }
                }
            }
            XCTAssertEqual(built, state.field.barrierCount)
            if complete { break }
        }
        XCTAssertTrue(complete)

        let truck = try XCTUnwrap(state.crews.first { $0.role == .utility && $0.deployed })
        let waiting = try XCTUnwrap(state.containments[truck.plot == a ? b : a])
        XCTAssertFalse(waiting.blueprint.isEmpty)
        XCTAssertTrue(waiting.blueprint.allSatisfy { state.field.sealed[$0] == 0 })
    }

    func testSpillRarity() throws {
        XCTAssertEqual(CityRenderBenchmark.Cycle().frame(360).directives.world.spillCount, 0)
        let snapshot = CityRenderHarness.healthySnapshot(CityRenderHarness.fixture(.colby, date: now))
        let city = CityScape.build(snapshot: snapshot), paths = CitySceneStaticPaths(scape: city), sim = CityWorldSimulation()
        sim.reconcile(scape: city, date: now, reduceMotion: false, observation: .init(snapshot: snapshot))
        let scene = sim.frame(scape: city, staticPaths: paths, date: now, band: .city, reduceMotion: false, fantasyShowcase: .kaijuBeam)
        let field = WorldField(scape: city, paths: paths)
        func outbreak(_ ids: [String], seed: UInt64 = 0, thermal: Bool = false) throws -> WorldState {
            var state = WorldState(field: field, seed: seed)
            state.reconcile(city.plots, Dictionary(uniqueKeysWithValues: ids.map { ($0, SiteLifecycle(health: .quarantined)) }), .empty, .init())
            state.motion.configure(city.plots, plans: scene.buildingPlans, field: &state.field)
            if thermal { state.latch(pose: scene.kaiju, plots: city.plots, showcase: .kaijuBeam, crater: nil) }
            state.advance(to: now)
            state.advance(to: now + WorldClock.dt)
            for id in ids { XCTAssertGreaterThan(state.motion.alive(try XCTUnwrap(field.ordinal[id])), 0, id) }
            return state
        }
        let lots = city.plots.filter { !$0.isCivic }
        for seed in 0..<30 {
            let id = lots[seed % lots.count].id
            var state = try outbreak([id], seed: UInt64(seed))
            while state.clock.simTime < 120, let phase = state.phase(id), phase == .spreading || phase == .holding {
                state.advance(to: now + state.clock.simTime + WorldClock.dt)
            }
            XCTAssertEqual(state.spillCount, 0, "\(id) seed \(seed)")
        }
        // Two separate ground calls leave n8, across the street from n7, without a fire line.
        let ids = try ["n15", "n16", "n8"].map { try XCTUnwrap(city.allocations.plotIDsByHost[$0]?.first) }
        var overwhelmed = try outbreak(ids)
        overwhelmed.advance(to: now + 120)
        XCTAssertGreaterThan(overwhelmed.spillCount, 0)
        overwhelmed.advance(to: now + 300)
        XCTAssertTrue(overwhelmed.containments.isEmpty, "\(overwhelmed.containments.keys.sorted())")
        var diverted = try outbreak(Array(ids.suffix(2)), thermal: true)
        diverted.advance(to: now + 120)
        XCTAssertTrue(diverted.crews.contains { $0.role == .military && $0.air == nil && $0.deployed && $0.thermal != nil })
        XCTAssertGreaterThan(diverted.spillCount, 0)
    }

    func testUtilityWorkersClearTheStrikeBeforeHealingItsBreach() throws {
        let plot = try XCTUnwrap(Self.city.plots.first { !$0.isCivic && $0.mode != .vacant && !$0.buildings.isEmpty })
        let id = BuildingID(plotID: plot.id, slot: 0)
        let cell = try XCTUnwrap(Self.field.buildings.filter { $0.value == id }.keys.min())
        let point = Self.field.center(cell)
        var state = WorldState(field: Self.field), shoveled = false, gained = false
        state.advance(to: now)
        state.advance(to: now + 0.25) { w, _ in
            w.reconcile(Self.city.plots, [plot.id: .init(occupancy: .allocated)], .empty, .init())
            w.strike(id, at: point, z: 2, origin: plot.footprint.origin)
            w.field.water[cell] = 255
            return .init()
        }
        for tick in 2...600 {
            let debris = state.field.rubble[cell], before = try XCTUnwrap(state.plots[plot.id]?.buildings.first)
            state.advance(to: now + Double(tick) * WorldClock.dt)
            let after = try XCTUnwrap(state.plots[plot.id]?.buildings.first)
            let workers = state.motion.bodies.filter { $0.kind == .worker && $0.surface == .ground }
            if state.field.rubble[cell] < debris {
                XCTAssertEqual(workers.count, 2)
                XCTAssertEqual(debris - state.field.rubble[cell], min(64, debris))
                XCTAssertTrue(workers.contains { point.cityDistance(CGPoint(x: CGFloat($0.p.x), y: CGFloat($0.p.y))) <= 1 })
                shoveled = true
            }
            if after.integrity > before.integrity {
                XCTAssertTrue(shoveled && !workers.isEmpty)
                XCTAssertEqual(state.field.rubble[cell], 0)
                XCTAssertEqual(after.integrity, min(1, before.integrity + 0.05), accuracy: 0.0001)
                gained = true
            }
            if after.integrity == 1 { XCTAssertTrue(after.breaches.isEmpty); break }
        }

        XCTAssertTrue(shoveled && gained)
        XCTAssertEqual(state.plots[plot.id]?.buildings.first?.integrity, 1)
    }

    func testReclamationSweepsBeforeSurveyAndRebuild() throws {
        var (state, plot) = try impact(reclaim: true)
        let id = plot.id, p = plot.footprint.cityCenter, cell = try XCTUnwrap(state.field.index(p))
        XCTAssertEqual(state.craters[id], p)
        state.advance(to: now + 1.5)
        XCTAssertEqual(state.plots[id]?.life, .infested)
        let zone = try XCTUnwrap(state.containments[id])
        XCTAssertTrue(zone.cells.contains { state.field.infection[$0] > 0 })
        let ord = try XCTUnwrap(state.field.ordinal[id])
        XCTAssertGreaterThan(state.motion.alive(ord), 0)
        // A containment line exists only once a truck arrives from the compound.
        var holdTime = now + 1.5
        while holdTime < now + 45 && state.containments[id]?.blueprint.isEmpty == true {
            holdTime += WorldClock.dt
            state.advance(to: holdTime)
        }
        state.reconcile(Self.city.plots, [id: .init(occupancy: .allocated)], .empty, .init())
        XCTAssertTrue(state.containments[id]?.recovered == true)
        XCTAssertNotEqual(state.phase(id), .sweeping)
        var sweep = holdTime
        while sweep < now + 90 && state.phase(id) != .sweeping {
            sweep += WorldClock.dt
            state.advance(to: sweep)
        }
        XCTAssertEqual(state.motion.alive(ord), 0)
        let walls = try XCTUnwrap(state.containments[id]?.blueprint)
        XCTAssertFalse(walls.isEmpty)
        XCTAssertEqual(state.phase(id), .sweeping)
        XCTAssertEqual(state.plots[id]?.life, .swept)
        XCTAssertEqual(state.craters[id], p)
        state.field.blight[cell] = 255
        XCTAssertEqual(state.plots[id]?.buildings.first?.integrity, 0)
        let layout = CityWorldSimulation().fantasyLayout(scape: Self.city, staticPaths: Self.paths)
        let policy = CityWorldPolicy(night: 0, weatherTier: .calm, storm: false, wind: 0)
        let sky = CityWorldDirector.Sky(policy: policy, signals: .init(), date: now, showcase: nil, reduceMotion: false)
        var t = sweep, walking = false, clearing = false
        while t < sweep + 180 && state.plots[id]?.life == .swept {
            let old = state.field.rubble[cell]
            t += WorldClock.dt
            state.advance(to: t)
            let g = try XCTUnwrap(state.crews.first { $0.role == .golem })
            if g.phase == .rolling && g.s > g.prevS { walking = true }
            if old > state.field.rubble[cell] {
                XCTAssertEqual(state.field.rubble[cell], 0)
                let hand = g.handContact(in: state.field)
                XCTAssertTrue(g.deployed)
                XCTAssertLessThanOrEqual(g.position(1).cityDistance(hand), CityScale.titanReach + 3)
                XCTAssertLessThanOrEqual(hand.cityDistance(state.field.center(cell)), 3)
                clearing = true
            }
        }
        XCTAssertTrue(walking && clearing)
        let golem = CityWorldDirector.vignettes(layout: layout, sky: sky, showcase: nil, reduceMotion: false,
            kaiju: .init(x: 0, y: 0, heading: 0, bob: 0), plots: Self.city.plots, world: state.snapshot()).golem
        XCTAssertEqual(golem.recoverySite, p)
        XCTAssertGreaterThan(golem.restoration, 0.95)
        let golemCrew = try XCTUnwrap(state.crews.first { $0.role == .golem })
        let debris = state.field.rubble.indices.filter { state.field.rubble[$0] > 0 }.map { state.field.center($0) }
        XCTAssertEqual(state.plots[id]?.life, .surveyed, "Golem \(golemCrew.phase) at \(golemCrew.position(1)), rest \(golemCrew.lane.end); debris \(debris)")
        XCTAssertTrue(debris.isEmpty)
        XCTAssertNil(state.craters[id])
        XCTAssertNil(state.phase(id))
        XCTAssertTrue(state.log.events.contains(.containment(id, .cleared)))
        XCTAssertTrue(walls.allSatisfy { state.field.flags[$0] & WorldField.barrier == 0 })
        XCTAssertEqual(state.field.infection[cell], 0)
        XCTAssertEqual(state.field.blight[cell], 0)
        XCTAssertEqual(state.field.rubble[cell], 0)
        XCTAssertEqual(state.field.moss[cell], 0)
        state.advance(to: t + 3)
        XCTAssertEqual(state.plots[id]?.life, .foundations)
        XCTAssertTrue((0.01..<1).contains(try XCTUnwrap(state.plots[id]?.progress)))
        state.advance(to: t + 7)
        XCTAssertEqual(state.plots[id]?.life, .occupied)
        XCTAssertEqual(state.plots[id]?.buildings.first?.integrity, 1)
    }

    private func roadCells() -> [Int] {
        Self.field.flags.indices.filter { Self.field.flags[$0] & WorldField.road != 0 }
    }

    func testFireCrewsLeaveTheApronOneBodyApartForTheSameCall() throws {
        var state = WorldState(field: Self.field)
        // A midblock fire west of the depot is beyond hose range and has two curbside berths.
        let depot = state.field.depot.cityCenter
        let west = CGPoint(x: depot.x - 14 * state.field.cell, y: depot.y)
        let cell = try XCTUnwrap(roadCells().min {
            state.field.center($0).cityDistance(west) < state.field.center($1).cityDistance(west)
        })
        XCTAssertNotEqual(state.field.flags[cell] & WorldField.road, 0)
        state.field.fuel[cell] = 255
        state.ignite(cell)
        state.advance(to: now)
        let engines = state.crews.filter { $0.role == .fire && $0.air == nil }.map(\.slot)
        XCTAssertEqual(engines.count, 3, "The compound has three ground engines")
        guard engines.count >= 2 else { return XCTFail("The call needs a pair of engines") }
        for step in 1...120 {
            state.advance(to: now + Double(step) * WorldClock.dt)
            let lead = state.crews[engines[0]], rear = state.crews[engines[1]]
            guard lead.phase != .idle, rear.phase != .idle else { continue }
            XCTAssertEqual(lead.goal, cell)
            XCTAssertEqual(rear.goal, cell)
            XCTAssertGreaterThanOrEqual(lead.position(1).cityDistance(rear.position(1)), 2.6, "step \(step)")
            // onScene is a single arrival tick. The lead truck must still be
            // deployed at the same fire when the second one reaches its berth.
            if lead.deployed && rear.deployed {
                for engine in [lead, rear] {
                    XCTAssertTrue(state.field.inHoseRange(engine.position(1), state.field.center(cell)))
                    XCTAssertEqual(engine.s, engine.lane.length)
                }
                return
            }
        }
        XCTFail("Both engines must reach the fire")
    }

    func testWrecksPersistUntilClearedAndCapAtSixteen() throws {
        var state = WorldState(field: Self.field)
        let crashes = roadCells().prefix(17).map { Crash(cell: $0, id: "car-\($0)") }
        let first = try XCTUnwrap(crashes.first), i = first.cell, point = state.field.center(i)
        state.advance(to: now)
        state.advance(to: now + 0.25) { _, _ in .init(crashes: crashes) }
        XCTAssertEqual(state.wrecks.count, 16)
        XCTAssertEqual(state.wrecks[i], first)
        XCTAssertEqual(state.field.rubble[i], 160)
        XCTAssertTrue(state.field.closures.blocks(point, point))
        var t = now + 0.25
        while t < now + 90 && state.wrecks[i]?.tow == -1 { t += WorldClock.dt; state.advance(to: t) }
        let truck = try XCTUnwrap(state.crews.first { $0.role == .tow })

        XCTAssertEqual(state.wrecks[i]?.tow, Int8(truck.slot))
        XCTAssertEqual(truck.phase, .returning)
        XCTAssertFalse(state.field.blocksDriving(i))
        while t < now + 180 && state.wrecks[i] != nil { t += WorldClock.dt; state.advance(to: t) }
        XCTAssertEqual(state.crews[truck.slot].phase, .idle)
        XCTAssertNil(state.wrecks[i])
        XCTAssertEqual(state.field.rubble[i], 0)
        XCTAssertFalse(state.field.blocksDriving(i))
        XCTAssertFalse(state.field.closures.blocks(point, point))
    }

    func testCombatAndFootfallsDoNotDependOnDisplayCadence() throws {
        let (start, plot) = try impact { p in
            let site = p.footprint.cityCenter
            return .init([(site.x - 8, site.y + 4), (site.x + 12, site.y + 4)])
        }
        var fine = start
        let site = plot.footprint.cityCenter
        fine.motion.residents(try XCTUnwrap(fine.field.ordinal[plot.id]), at: site, count: 2, field: fine.field)
        var caughtUp = fine
        XCTAssertFalse(fine.motion.bodies.isEmpty)
        func step(_ state: inout WorldState, _ tick: Date) -> WorldInputs {
            let moving = state.stepKaiju(date: tick)
            state.latch(pose: moving, plots: Self.city.plots, showcase: nil, crater: nil)
            return .init()
        }
        for n in 7...168 { fine.advance(to: now + Double(n) / 24, inputs: step) }
        caughtUp.advance(to: now + 7, inputs: step)
        XCTAssertEqual(fine.motion.remains.map(\.id), caughtUp.motion.remains.map(\.id))
        XCTAssertEqual(fine.motion.remains.map(\.p), caughtUp.motion.remains.map(\.p))
        XCTAssertEqual(fine.motion.bodies.map(\.id), caughtUp.motion.bodies.map(\.id))
        XCTAssertEqual(fine.motion.bodies.map(\.p), caughtUp.motion.bodies.map(\.p))
        XCTAssertEqual(fine.motion.bodies.map(\.hp), caughtUp.motion.bodies.map(\.hp))
        XCTAssertEqual(fine.motion.events.map(\.kind), caughtUp.motion.events.map(\.kind))
        XCTAssertGreaterThanOrEqual(fine.field.scorch.filter { $0 > 0 }.count, 2)
        XCTAssertEqual(fine.field.scorch, caughtUp.field.scorch)
    }

    func testLoggedWorldInputsReplayAtDifferentFrameCadence() throws {
        let cells = roadCells(), a = try XCTUnwrap(cells.first), b = try XCTUnwrap(cells.last)
        var live = WorldState(field: Self.field, seed: 31)
        live.advance(to: now)
        var replay = live
        let changes: [Int: WorldInputs] = [
            1: .init(crashes: [.init(cell: a, id: "first", ignites: true)], campers: [2, 4], wind: .init(0.25, -0.12)),
            3: .init(crashes: [.init(cell: b, id: "second")]),
            5: .init(wind: .init(0.75, -0.36)), 7: .init(campers: [4, 0])]
        live.advance(to: now + 10) { state, _ in changes[state.clock.step] ?? .init() }
        var history = live.log
        for i in 0..<300 { history.append(.ignite(Int32(i))) }
        let inputs = history.inputs
        XCTAssertEqual(inputs, changes)
        for frame in 1...240 {
            replay.advance(to: now + Double(frame) / 24) { state, _ in inputs[state.clock.step] ?? .init() }
        }
        XCTAssertEqual(replay.log.inputs, changes)
        XCTAssertEqual(replay.wind, SIMD2<Float>(0.75, -0.36))
        XCTAssertEqual(replay.campers, [4, 0])
        XCTAssertEqual(replay.parcels, live.parcels)
        XCTAssertEqual(replay.landed, live.landed)
        XCTAssertEqual(replay.log.events, live.log.events)
        XCTAssertEqual(replay.wrecks[b], Crash(cell: b, id: "second"))
        XCTAssertEqual(replay.wrecks, live.wrecks)
        XCTAssertEqual(replay.field.closures.footprints, live.field.closures.footprints)
        let x = replay.field, y = live.field
        XCTAssertEqual([x.flags, x.fuel, x.fire, x.heat, x.scorch, x.rubble, x.water, x.power],
                       [y.flags, y.fuel, y.fire, y.heat, y.scorch, y.rubble, y.water, y.power])
        XCTAssertEqual([x.infection, x.blight, x.moss, x.sealed, x.waterLevel], [y.infection, y.blight, y.moss, y.sealed, y.waterLevel])
        XCTAssertEqual(x.activeBits, y.activeBits)
        XCTAssertEqual(x.active, y.active)
    }
}

final class CityWorldPolicyTests: XCTestCase {
    func testDaylightAndWeatherMatrix() {
        let scenarios: [(name: String, night: Double, tier: WeatherTier, storm: Bool,
                         lawn: Double, cafe: Double, fire: Double, birds: Bool, headlamps: Bool, pace: Double)] = [
            ("Clear day", 0, .calm, false, 1, 1, 0.55, true, false, 1),
            ("Early dusk", 0.30, .calm, false, 1, 1, 2.0 / 3, true, true, 1),
            ("Late dusk", 0.60, .calm, false, 0.648, 1, 1, false, true, 1),
            ("Midnight", 1, .calm, false, 0, 0.25, 1, false, true, 1),
            ("Day rain", 0, .surge, false, 0, 0, 0.22, false, true, 1.35),
            ("Day storm flag", 0, .calm, true, 0, 0, 0.22, false, true, 1.6),
            ("Night storm", 1, .storm, true, 0, 0, 0.22, false, true, 1.6),
        ]
        for scenario in scenarios {
            let p = CityWorldPolicy(night: scenario.night, weatherTier: scenario.tier, storm: scenario.storm, wind: 0.3)
            let wet = scenario.pace > 1
            XCTAssertEqual(p.night, scenario.night, scenario.name)
            XCTAssertEqual(p.wet, wet, scenario.name)
            XCTAssertEqual(p.lawnLeisureOpacity, scenario.lawn, accuracy: 1e-9, scenario.name)
            XCTAssertEqual(p.cafePatronOpacity, scenario.cafe, accuracy: 1e-9, scenario.name)
            XCTAssertEqual(p.campfireIntensity, scenario.fire, accuracy: 1e-9, scenario.name)
            XCTAssertEqual(p.campersOutside, !wet, scenario.name)
            XCTAssertEqual(p.balloonsFlying, !wet, scenario.name)
            XCTAssertEqual(p.kitesFlying, scenario.lawn > 0, scenario.name)
            XCTAssertEqual(p.birdsActive, scenario.birds, scenario.name)
            XCTAssertEqual(p.rowboatActive, !wet, scenario.name)
            XCTAssertEqual(p.headlightLamp >= 0.25, scenario.headlamps, scenario.name)
            XCTAssertEqual(p.pedestrianUmbrellas, wet, scenario.name)
            XCTAssertEqual(p.pedestrianHurryFactor, scenario.pace, accuracy: 1e-9, scenario.name)
            XCTAssertEqual(p.permitsScaffoldWork(brownout: false), !scenario.storm && scenario.night < 0.6, scenario.name)
            XCTAssertFalse(p.permitsScaffoldWork(brownout: true), scenario.name)
            XCTAssertEqual(p.scaffoldWorkLampsOn, scenario.night >= 0.25 || scenario.storm, scenario.name)
        }
    }

    func testStormTierSuspendsWorkEvenWithoutAFlashFlag() {
        let storm = CityWorldPolicy(night: 0, weatherTier: .storm, storm: false, wind: 0.6)
        XCTAssertFalse(storm.kitesFlying, "Storm weather grounds kites even between flashes.")
        XCTAssertFalse(storm.permitsScaffoldWork(brownout: false))
        XCTAssertTrue(storm.scaffoldWorkLampsOn)
    }

    func testHighWindGroundsBalloonsWithoutMakingTheCityWet() {
        func policy(at wind: Double) -> CityWorldPolicy {
            CityWorldPolicy(night: 0, weatherTier: .active, storm: false, wind: wind)
        }
        XCTAssertTrue(policy(at: 0.85).balloonsFlying)
        XCTAssertTrue(policy(at: 0.85).kitesFlying)
        let gust = policy(at: 0.86)
        XCTAssertFalse(gust.balloonsFlying)
        XCTAssertFalse(gust.kitesFlying)
        XCTAssertTrue(gust.birdsActive)
        XCTAssertTrue(gust.rowboatActive)
        XCTAssertEqual(gust.lawnLeisureOpacity, 1)
    }

    func testLawnLeisureFadeIsStrictlyMonotonicBetweenDuskEndpoints() {
        let fade = (52...72).map { night in
            CityWorldPolicy(night: Double(night) / 100, weatherTier: .calm, storm: false, wind: 0).lawnLeisureOpacity
        }
        XCTAssertEqual(fade[0], 1)
        XCTAssertEqual(fade[20], 0)
        XCTAssertEqual(fade[10], 0.5, accuracy: 1e-9)
        for (earlier, later) in zip(fade, fade.dropFirst()) {
            XCTAssertGreaterThan(earlier, later)
        }
    }

    func testHeadlightRampIsContinuous() {
        func lamp(_ night: Double, _ tier: WeatherTier = .calm) -> Double {
            CityWorldPolicy(night: night, weatherTier: tier, storm: false, wind: 0).headlightLamp }
        var last = lamp(0)
        XCTAssertEqual(last, 0)
        for k in 1...1000 { let next = lamp(Double(k) / 1000)
            XCTAssertGreaterThanOrEqual(next, last); XCTAssertLessThan(next - last, 0.01, "no headlight switch at night \(k)"); last = next }
        XCTAssertEqual(last, 1)
        XCTAssertGreaterThanOrEqual(0.66 * Curve.ss(0.15, 0.55, CityWorldPolicy(night: 0.3, weatherTier: .calm, storm: false, wind: 0).darkness), 0.18)
        XCTAssertGreaterThanOrEqual(lamp(0, .surge), 0.25, "rain keeps a floor of lamp")
    }

    func testHeadlampsAreTwoLensBeamsOnTheTrueHeading() throws {
        for yaw in stride(from: 0.0, to: 2 * Double.pi, by: 0.37) {
            let direction = CGVector(dx: cos(yaw), dy: sin(yaw))
            let car = CityVehicle(id: "queued", x: 30, y: 30, kind: .commute(CalmCityStyle.ink), voxelDirection: direction)
            func lensBeams(lamp: Float) -> [(SIMD3<Float>, Float, Int)] {
                var heads: [(SIMD3<Float>, Float, Int)] = []
                CityVoxelVehicles.forEachLight(for: car, headlightsOn: true, lamp: lamp) { p, color, _, power, beam in
                    if color == 0xffce83, let beam { heads.append((p, power, beam)) } }
                return heads
            }
            let heads = lensBeams(lamp: 0.5), full = lensBeams(lamp: 1)
            XCTAssertEqual(heads.count, 2, "one beam per lens")
            XCTAssertEqual(full.count, 2, "one beam per lens at full power")
            for (dim, bright) in zip(heads, full) {
                XCTAssertGreaterThan(bright.1, 0)
                XCTAssertEqual(dim.1, bright.1 / 2, accuracy: 0.01, "half lamp level halves each beam's power")
            }
            guard heads.count == 2 else { continue }
            let error = abs(remainder(Double(heads[0].2) / Double(CityPixelLight.beamSteps) * 2 * .pi - yaw, 2 * .pi))
            XCTAssertLessThan(error, 3 * .pi / 180, "beam follows the true heading, not 22.5° steps")
            XCTAssertEqual(heads[0].2, heads[1].2)
            let sprite = car.voxelHeading.direction, mid = (heads[0].0 + heads[1].0) / 2, gap = heads[0].0 - heads[1].0
            let lateral = SIMD2(Float(-sprite.dy), Float(sprite.dx))
            XCTAssertEqual(abs(simd_dot(SIMD2(gap.x, gap.y), lateral)), simd_length(SIMD2(gap.x, gap.y)), accuracy: 1e-3, "lenses sit side by side")
            let ahead = simd_dot(SIMD2(mid.x - 30, mid.y - 30), SIMD2(Float(sprite.dx), Float(sprite.dy)))
            XCTAssertEqual(CGFloat(ahead), CGFloat(car.roadStyle.lengthTexels / 2 - 1) / CityScale.groundTexelsPerWorldUnit, accuracy: 1e-3, "beam starts at the bumper lens face")
        }
    }

    func testHeliSpotNeverCrossesMapToDistantTarget() {
        let cthulhu = CGPoint(x: 20, y: 90), kaiju = CGPoint(x: 70, y: 40), lens = SIMD3<Float>(Float(cthulhu.x), Float(cthulhu.y), 17)
        XCTAssertGreaterThan(cthulhu.cityDistance(kaiju), 40)
        XCTAssertFalse(CrewFlight.withinSpot(cthulhu, kaiju), "a distant threat is flown to, not lit from here")
        XCTAssertFalse(CrewFlight.spotReaches(from: lens, to: SIMD3(Float(kaiju.x), Float(kaiju.y), 8)))
        XCTAssertTrue(CrewFlight.spotReaches(from: lens, to: SIMD3(Float(cthulhu.x) + 6, Float(cthulhu.y) - 3, 8)))
        XCTAssertFalse(CrewFlight.spotReaches(from: lens, to: SIMD3(Float(cthulhu.x) + 4, Float(cthulhu.y), 20)), "the gimbal only aims downward")
        for d in stride(from: 0.0, through: 60, by: 0.5) { let tip = SIMD3<Float>(lens.x + Float(d), lens.y, 0)
            if CrewFlight.spotReaches(from: lens, to: tip) { XCTAssertLessThanOrEqual(simd_distance(lens, tip), Float(CrewFlight.spotLength)) } }
    }
}

@MainActor
final class CityReactivityCampVehiclesTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 100)

    private func pending(_ id: String) -> PendingJob {
        PendingJob(id: id, user: "alice", name: "train", reason: "Resources", limitSeconds: 3600, partition: "gpu")
    }

    private func job(_ id: String) -> ClusterJob {
        ClusterJob(id: id, user: "alice", name: "train", state: "RUNNING", elapsedSeconds: 10,
                   limitSeconds: 3600, remainingSeconds: 3590, nodeList: "n15", reason: "")
    }

    private func snapshot(jobs: [ClusterJob] = [], queue: [PendingJob] = [], drained: Bool = false,
                          date: Date) -> ClusterSnapshot {
        let status: NodeStatus = drained ? .drain : jobs.isEmpty ? .idle : .busy
        let node = ClusterNode(name: "n15",
                               gres: [GPUResource(gpuType: "H200", profile: "h200", vramGB: 141,
                                                 count: 1, used: jobs.isEmpty ? 0 : 1)],
                               state: drained ? "drain" : jobs.isEmpty ? "idle" : "allocated",
                               status: status, stateLabel: drained ? "Draining" : status.rawValue, jobs: jobs)
        return ClusterSnapshot(generatedAt: date, nodes: [node], pending: queue)
    }

    func testCampRosterCapsNearestCrewsAndKeepsSlotsThroughStrike() throws {
        let node = try XCTUnwrap(snapshot(date: now).nodes.first)
        let camps = [CGPoint.zero, CGPoint(x: 100, y: 0)]
        let plots = [13, 12, 9, 7, 5, 4, 3, 2, 1].map { n in
            CityPlot(node: node, gpuIndex: 1, gpuCount: 1, plotID: "n\(n)", x: n < 6 ? 95 : 3, y: 1,
                     w: 2, d: 2, mode: .vacant, buildings: [], hasCrane: false)
        }
        var sites = Dictionary(uniqueKeysWithValues: plots.map { ($0.id, SiteLifecycle(occupancy: .free, lastConfirmedBusyAt: now - 60)) })
        sites["n1"]?.lastConfirmedBusyAt = nil
        sites["n2"]?.lastConfirmedBusyAt = now - 43_200
        sites["n3"]?.lastConfirmedBusyAt = now + 60
        sites["n4"]?.occupancy = .reserved
        var roster = LaborLedger.Camps(), reversed = LaborLedger.Camps()
        roster.reconcile(plots, sites: sites, camps: camps, date: now)
        reversed.reconcile(Array(plots.reversed()), sites: sites, camps: camps, date: now)
        XCTAssertEqual(roster, reversed)
        XCTAssertEqual(roster.count(0), 8)
        XCTAssertEqual(roster.tents(0).map(\.slot), [0, 1, 2, 3])
        XCTAssertEqual(roster.reasonText(0), "4 crews laid off · n7, n9, n12, n13 · waiting for work")
        XCTAssertEqual(roster.tents(1).map(\.plot), ["n5"])
        XCTAssertEqual(roster.count(1), 2)
        sites["n9"]?.occupancy = .allocated
        let strike = now + 1
        roster.reconcile(plots, sites: sites, camps: camps, date: strike)
        let policy = CityWorldPolicy(night: 1, weatherTier: .calm, storm: false, wind: 0)
        let state = CityCampgroundState(roster: roster, camp: 0, center: camps[0], seed: 0, policy: policy, beat: 1, date: strike)
        XCTAssertEqual(state.tentCount, 3)
        XCTAssertEqual(roster.count(0), 6)
        let bedroll = try XCTUnwrap(state.entries.first { $0.packing(at: strike) })
        XCTAssertEqual(bedroll.plot, "n9")
        XCTAssertEqual(bedroll.since, now - 60)
        XCTAssertTrue(bedroll.packing(at: strike + 2.99))
        XCTAssertFalse(bedroll.packing(at: strike + 3))
        roster.reconcile(plots, sites: sites, camps: camps, date: strike + 3)
        XCTAssertEqual(roster.tents(0).first { $0.plot == "n9" }, bedroll)
        XCTAssertEqual(bedroll.slot, 1)
        XCTAssertEqual(roster.tents(0).first { $0.plot == "n13" }?.slot, 3)
        XCTAssertEqual(roster.tents(0).first { $0.plot == "n12" }?.slot, 2)
        roster.finish(["n9"])
        XCTAssertEqual(roster.tents(0).map(\.plot), ["n7", "n12", "n13"])
        let arrival = CityPlot(node: node, gpuIndex: 1, gpuCount: 1, plotID: "n14", x: 2, y: 2,
                               w: 2, d: 2, mode: .vacant, buildings: [], hasCrane: false)
        sites[arrival.id] = SiteLifecycle(occupancy: .free, lastConfirmedBusyAt: now - 60)
        roster.reconcile(plots + [arrival], sites: sites, camps: camps, date: strike + 4)
        XCTAssertEqual(roster.tents(0).first { $0.plot == arrival.id }?.slot, 1)
        let expiry = now + 43_140
        roster.reconcile(plots + [arrival], sites: sites, camps: camps, date: expiry)
        XCTAssertEqual(roster.count(0), 0)
        XCTAssertEqual(roster.tents(0).count { $0.packing(at: expiry) }, 4)
    }

    func testCampSpillsToNextNearest() throws {
        let node = try XCTUnwrap(snapshot(date: now).nodes.first)
        let camps = [CGPoint.zero, CGPoint(x: 10, y: 0), CGPoint(x: 30, y: 0)]
        let plots = (1...7).map { n in
            CityPlot(node: node, gpuIndex: 1, gpuCount: 1, plotID: "n\(n)", x: 2, y: 1,
                     w: 2, d: 2, mode: .vacant, buildings: [], hasCrane: false)
        }
        var sites = Dictionary(uniqueKeysWithValues: plots.map { ($0.id, SiteLifecycle(occupancy: .free, lastConfirmedBusyAt: now)) })
        var roster = LaborLedger.Camps()
        roster.reconcile(plots.reversed(), sites: sites, camps: camps, date: now)
        XCTAssertEqual(roster.tents(0).map(\.slot), Array(0...5))
        XCTAssertEqual(roster.tents(1).map(\.plot), ["n7"])
        XCTAssertEqual(roster.tents(1).map(\.slot), [0])
        sites["n1"]?.occupancy = .allocated
        roster.reconcile(plots, sites: sites, camps: camps, date: now + 1)
        roster.finish(["n1"])
        roster.reconcile(plots, sites: sites, camps: camps, date: now + 5)
        XCTAssertEqual(roster.count(0), 10)
        XCTAssertEqual(roster.tents(1).map(\.plot), ["n7"])
        XCTAssertEqual(roster.tents(1).map(\.slot), [0])
    }

    func testCampfireLightUsesBeatAndOnlyBurnsWithCampers() throws {
        let center = CGPoint(x: 10, y: 20)
        let plot = try XCTUnwrap(CityScape.build(snapshot: snapshot(date: now)).plots.first)
        var crew = LaborLedger.Camps()
        crew.reconcile([plot], sites: [plot.id: .init(occupancy: .free, lastConfirmedBusyAt: now)], camps: [center], date: now)
        let night = CityPalette.sample(t: 0).night
        let day = CityPalette.sample(t: 0.5).night
        func sample(_ time: TimeInterval, night: Double, tier: WeatherTier = .calm, still: Bool = false,
                    roster: LaborLedger.Camps = crew, stokedAt: Date? = nil) -> CityCampgroundState {
            let policy = CityWorldPolicy(night: night, weatherTier: tier, storm: tier == .storm, wind: 0)
            return CityCampgroundState(roster: roster, camp: 0, center: center, seed: 42, policy: policy, beat: time,
                                       date: now.addingTimeInterval(time), stokedAt: stokedAt, reduceMotion: still)
        }
        XCTAssertNil(sample(0, night: night, tier: .storm, roster: .init()).light)
        let daytime = try XCTUnwrap(sample(0, night: day).light)
        let rainy = try XCTUnwrap(sample(0, night: day, tier: .surge).light)
        let a = try XCTUnwrap(sample(0, night: night).light)
        XCTAssertLessThan(daytime.intensity, a.intensity)
        XCTAssertLessThan(rainy.intensity, daytime.intensity)
        XCTAssertLessThan(rainy.position.z, daytime.position.z)
        let b = try XCTUnwrap(sample(0.15, night: night).light)
        XCTAssertEqual(a.position, b.position)
        XCTAssertNotEqual(a.intensity, b.intensity)
        XCTAssertEqual(sample(0, night: night, still: true).light, sample(0.15, night: night, still: true).light)
        let stoked = sample(0.2, night: night, stokedAt: now)
        XCTAssertNotNil(stoked.stokeProgress)
        XCTAssertGreaterThan(try XCTUnwrap(stoked.light).intensity, try XCTUnwrap(sample(0.2, night: night).light).intensity)
        XCTAssertNil(sample(1.2, night: night, stokedAt: now).stokeProgress)
    }

    func testQueueCarKeepsPoseOnDispatchAndDropsPassengerAtItsParkingSpot() throws {
        let waiting = snapshot(queue: [pending("94883"), pending("94884")], date: now)
        let scape = CityScape.build(snapshot: waiting)
        let paths = CitySceneStaticPaths(scape: scape)
        let director = CityWorldSimulation()
        director.reconcile(scape: scape, date: now, reduceMotion: false, observation: .init(snapshot: waiting))
        let dispatch = now.addingTimeInterval(3)
        let queued = director.frame(scape: scape, staticPaths: paths, date: dispatch, band: .city, reduceMotion: false).vehicles.queue
        let anchors = paths.placement.queueAnchors
        XCTAssertGreaterThanOrEqual(anchors.count, 2)
        XCTAssertEqual(queued.map(\.worldPosition), Array(anchors.prefix(2)))

        let active = snapshot(jobs: [job("94883")], queue: [pending("94884")], date: dispatch)
        let running = scape.updatingActivity(from: active)
        director.reconcile(scape: running, date: dispatch, reduceMotion: false, observation: .init(snapshot: active))
        func frame(_ time: TimeInterval, band: ZoomBand = .city) -> CityFrameState {
            director.frame(scape: running, staticPaths: paths, date: dispatch.addingTimeInterval(time), band: band, reduceMotion: false)
        }
        let initial = frame(0)
        let plotID = try XCTUnwrap(running.plots.first?.id)
        let car = try XCTUnwrap(initial.vehicles.commuteByPlotID[plotID]?.first)
        XCTAssertEqual(car.id, queued.first?.id)
        XCTAssertEqual(car.worldPosition, queued.first?.worldPosition)
        XCTAssertEqual(car.voxelHeading, queued.first?.voxelHeading)
        XCTAssertEqual(car.groundFootprint, queued.first?.groundFootprint)
        XCTAssertEqual(car.roadStyleHash, queued.first?.roadStyleHash)
        XCTAssertTrue(car.reasonText.hasPrefix("Arriving at n15 · 94883"))
        let atCar = IsoProjection.project(car.x, car.y)
        let camera = CityCamera(scale: 1, translation: CGSize(width: 40 - atCar.x, height: 40 - atCar.y))
        let plan = CityRenderPlan(scape: running, staticPaths: paths, camera: camera, size: CGSize(width: 80, height: 80), band: .city)
        let renderer = CityRenderer(scape: running, staticPaths: paths, reduceMotion: false)
        var depth = CityLiveQueue()
        renderer.enqueueCommuteCars(queue: &depth, plan: plan, chasm: nil, frame: initial,
                                     sample: CityPalette.sample(t: 0.5), band: .city, date: dispatch, hitSink: CitySceneHitSink())
        XCTAssertTrue(depth.entities.contains { $0.hitTarget == .commuteCar(car.id) })
        let follower = try XCTUnwrap(initial.vehicles.queue.first)
        XCTAssertEqual(follower.id, queued.last?.id)
        XCTAssertEqual(follower.worldPosition, queued.last?.worldPosition, "The follower does not snap to the head")
        XCTAssertEqual(follower.voxelHeading, queued.last?.voxelHeading)
        XCTAssertEqual(follower.staging?.position, 0, "Rank changes before the car rolls forward")
        let drivable = paths.occupancy.footprints.filter { [.road, .avenue, .bridge, .parkingLot, .parkingDriveway].contains($0.tag) }
        let spots = try XCTUnwrap(paths.placement.commuteSpots[plotID])
        let spot = try XCTUnwrap(spots.first)
        let slabs = paths.occupancy.footprints.filter { $0.tag == .plot }.map(\.rect)
        func assertDrivable(_ vehicle: CityVehicle, at time: TimeInterval) {
            XCTAssertTrue(drivable.contains { $0.rect.insetBy(dx: -0.001, dy: -0.001).contains(vehicle.worldPosition) },
                          "\(time): \(vehicle.worldPosition) is off asphalt")
            XCTAssertFalse(slabs.contains { $0.intersects(vehicle.groundFootprint) }, "\(time): \(vehicle.id) clips a podium")
            XCTAssertEqual(vehicle.surfaceZ, CityBridge.shared.surfaceZ(at: vehicle.worldPosition), accuracy: 1e-8)
        }
        let rear = try XCTUnwrap(queued.last)
        var sawFollowerRolling = false
        var lastY = rear.y
        var advanceTime: TimeInterval = 0
        for sample in 1...100 {
            advanceTime = Double(sample) * 0.04
            let live = frame(advanceTime).vehicles
            let moving = try XCTUnwrap(live.commuteByPlotID[plotID]?.first)
            let follower = try XCTUnwrap(live.queue.first)
            assertDrivable(moving, at: advanceTime)
            XCTAssertEqual(follower.id, rear.id)
            XCTAssertGreaterThanOrEqual(follower.y, lastY)
            XCTAssertLessThanOrEqual(follower.y, anchors[0].y)
            XCTAssertFalse(follower.groundFootprint.intersects(moving.groundFootprint), "Queue must wait for the head to clear")
            if follower.worldPosition == anchors[0] { break }
            if follower.y > lastY { sawFollowerRolling = true }
            lastY = follower.y
        }
        XCTAssertTrue(sawFollowerRolling, "Once the departing body clears, the follower rolls rather than snapping into the head berth")
        let acrossZoom = frame(advanceTime, band: .province).vehicles
        XCTAssertEqual(acrossZoom.queue.first?.worldPosition, anchors.first)
        XCTAssertEqual(acrossZoom.commuteByPlotID[plotID]?.first?.id, car.id)
        XCTAssertTrue(initial.vehicles.recentDropoffs.isEmpty)

        var parkTime = advanceTime
        while frame(parkTime).vehicles.commuteByPlotID[plotID]?.first?.parked != true, parkTime < 60 { parkTime += 0.1 }
        let curb = frame(parkTime).vehicles
        let parked = try XCTUnwrap(curb.commuteByPlotID[plotID]?.first)
        XCTAssertTrue(parked.parked, "parks within a minute of dispatch")
        XCTAssertEqual(parked.id, car.id)
        XCTAssertEqual(parked.worldPosition, spot.center)
        XCTAssertEqual(parked.voxelHeading.direction, spot.heading)
        XCTAssertEqual(parked.surfaceZ, 0)
        XCTAssertEqual(CityVoxelVehicles.depthBox(for: parked).minZ, 0)
        XCTAssertTrue(spot.footprint.contains(parked.groundFootprint))
        XCTAssertEqual(curb.recentDropoffs.map(\.position), [parked.worldPosition])
        XCTAssertEqual(curb.recentDropoffs.map(\.jobID), ["94883"])
        XCTAssertEqual(frame(parkTime + 0.6).vehicles.recentDropoffs, curb.recentDropoffs)

        let exitDate = dispatch.addingTimeInterval(parkTime + 1.6)
        let drained = snapshot(jobs: [job("94883")], queue: [pending("94884")], drained: true, date: exitDate)
        let closed = running.updatingActivity(from: drained)
        director.reconcile(scape: closed, date: exitDate, reduceMotion: false, observation: .init(snapshot: drained))
        let leavingFrame = director.frame(scape: closed, staticPaths: paths, date: exitDate, band: .city, reduceMotion: false)
        let leaving = try XCTUnwrap(leavingFrame.vehicles.commuteByPlotID[plotID]?.first)
        XCTAssertEqual(leaving.worldPosition, parked.worldPosition)
        XCTAssertTrue(leaving.reasonText.hasPrefix("Leaving n15 · 94883"))
        for sample in 1..<60 {
            let step = Double(sample) * 0.04
            let moving = try XCTUnwrap(director.frame(scape: closed, staticPaths: paths, date: exitDate + step,
                                                     band: .city, reduceMotion: false).vehicles.commuteByPlotID[plotID]?.first)
            assertDrivable(moving, at: step)
        }
        var phase: ContainmentPhase?
        for step in 10...160 {
            let w = director.frame(scape: closed, staticPaths: paths, date: exitDate + Double(step) * 0.25, band: .city, reduceMotion: false).directives.world
            phase = w.phase(plotID)
            if phase == .holding {
                let plan = try XCTUnwrap(w.containments[plotID]?.blueprint)
                XCTAssertFalse(plan.isEmpty)
                for cell in plan where w.field.flags[cell] & WorldField.road != 0 {
                    XCTAssertEqual(w.field.blocksDriving(cell), w.field.sealed[cell] > 0 || max(w.field.fire[cell], w.field.rubble[cell]) >= 128)
                }
                break
            }
        }
        XCTAssertEqual(phase, .holding, "Expected containment to reach holding")
        let open = snapshot(queue: [pending("94884")], date: exitDate + 41)
        let reopened = closed.updatingActivity(from: open)
        director.reconcile(scape: reopened, date: open.generatedAt, reduceMotion: false, observation: .init(snapshot: open))
        func reopenedFrame(_ time: TimeInterval) -> CityFrameState {
            director.frame(scape: reopened, staticPaths: paths, date: open.generatedAt + time, band: .city, reduceMotion: false)
        }
        var departure = reopenedFrame(0)
        for sample in 1...600 {
            guard departure.vehicles.assets[car.id] != nil else { break }
            departure = reopenedFrame(Double(sample) * 0.1)
        }
        let departing = departure.vehicles.assets[car.id]
        let visible = departure.vehicles.commuteByPlotID[plotID]?.first { $0.id == car.id }
        func departureContext() -> String {
            let world = departure.directives.world
            let crews = world.crews.filter { $0.phase == .rolling || $0.phase == .returning }
                .map { "\($0.id): \($0.position(world.alpha)) → \(String(describing: $0.route.last?.end))" }
            guard let p = departing?.position ?? visible?.worldPosition else { return "responders: \(crews)" }
            let closures = world.field.closures.footprints.filter { $0.cityDistance(to: p) < 8 }
            let bodies = world.motion.bodies.filter { CGPoint(city: $0.p).cityDistance(p) < 8 }
                .map { "\($0.kind)/\($0.surface) \(CGPoint(city: $0.p))" }
            return "car: \(p), heading: \(String(describing: visible?.voxelHeading.direction)), yielding: \(String(describing: visible?.yieldingToResponse)), nearby closures: \(closures), bodies: \(bodies), responders: \(crews)"
        }
        XCTAssertTrue(departing == nil && visible == nil, "departs within a minute after quarantine is lifted; \(departureContext())")
    }

    func testAmbientTrafficRespondsToRunningLoads() {
        let idle = CityScape.build(snapshot: snapshot(date: now))
        let paths = CitySceneStaticPaths(scape: idle)
        var vehicles = CityVehicleSystem()
        func population(_ jobs: [ClusterJob]) -> Int {
            let scape = idle.updatingActivity(from: snapshot(jobs: jobs, date: now))
            return vehicles.frame(scape: scape, graph: paths.pathGraph, placement: paths.placement, date: now, reduceMotion: false,
                                  riverTempo: 1).ambient.count
        }
        XCTAssertEqual(population([]), 0)
        let low = population([job("1")])
        let high = population((1...9).map { job(String($0)) })
        XCTAssertGreaterThan(low, 0)
        XCTAssertGreaterThan(high, low)
    }

    func testFerryMoorsAtTheDockOnBothLegsForThreeAndAHalfSeconds() throws {
        func ferry(_ seconds: TimeInterval, speed: Double = 1) -> CityVehicle {
            CityVehicleSystem.ferry(date: Date(timeIntervalSinceReferenceDate: seconds),
                                    reduceMotion: false, speedMultiplier: speed)
        }
        let mooring = CityVehicleSystem.ferryDock.mooring
        for (start, speed) in [(5.0, 1.0), (38.5, 1.0), (2.5, 2.0)] {
            XCTAssertFalse(ferry(start - 0.02, speed: speed).isDocked)
            let moored = ferry(start + 0.02, speed: speed)
            XCTAssertTrue(moored.isDocked)
            XCTAssertEqual(moored.worldPosition, mooring)
            let departing = ferry(start + 3.48, speed: speed)
            guard case .docked(let begin) = moored.portCall, case .docked(let end) = departing.portCall else { return XCTFail("Missing dock interval") }
            XCTAssertEqual(begin, 3.48, accuracy: 1e-8)
            XCTAssertEqual(end, 0.02, accuracy: 1e-8)
            XCTAssertEqual(departing.kind, moored.kind)
            XCTAssertEqual(departing.worldPosition, mooring)
            XCTAssertTrue(departing.isDocked)
            XCTAssertFalse(ferry(start + 3.52, speed: speed).isDocked)
        }
        let boat = ferry(6)
        let light = try XCTUnwrap(CityVoxelVehicles.ferryLantern(for: boat, night: 1))
        XCTAssertGreaterThan(light.position.z, 0)
        XCTAssertNil(CityVoxelVehicles.ferryLantern(for: boat, night: 0))
    }

    func testFerryLoadChangePreservesCurrentMooringPause() {
        let scape = CityScape.build(snapshot: snapshot(date: now))
        let paths = CitySceneStaticPaths(scape: scape)
        var vehicles = CityVehicleSystem()
        func pose(_ seconds: TimeInterval, speed: Double) -> CityVehicle {
            vehicles.frame(scape: scape, graph: paths.pathGraph, placement: paths.placement, date: Date(timeIntervalSinceReferenceDate: seconds),
                           reduceMotion: false, riverTempo: speed).ferry
        }
        let docked = pose(5.25, speed: 1)
        XCTAssertTrue(docked.isDocked)
        for time in [6.0, 8.49] {
            let stationary = pose(time, speed: 2.2)
            XCTAssertEqual(stationary.kind, docked.kind)
            XCTAssertEqual(stationary.worldPosition, docked.worldPosition)
            XCTAssertTrue(stationary.isDocked)
            guard case .docked(let remaining) = stationary.portCall else { return XCTFail("Departed early") }
            XCTAssertEqual(remaining, 8.5 - time, accuracy: 1e-8)
        }
        XCTAssertFalse(pose(8.51, speed: 2.2).isDocked)
    }
}

@MainActor
final class CityReactivityCreaturesTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 700_000_000)
    private let identity = ClusterIdentity(clusterUsername: "alex", localUsername: "local-test")

    private func gpu(_ name: String, jobs: [ClusterJob] = [], drained: Bool = false) -> ClusterNode {
        ClusterNode(name: name, gres: [.init(gpuType: "H200", profile: "h200", vramGB: 141,
                                              count: 2, used: jobs.isEmpty ? 0 : 2)],
                    state: drained ? "drain" : jobs.isEmpty ? "idle" : "allocated",
                    status: drained ? .drain : jobs.isEmpty ? .idle : .busy,
                    stateLabel: drained ? "Drained" : jobs.isEmpty ? "Idle" : "Allocated", jobs: jobs)
    }

    private func cpu(_ name: String, allocated: Int, total: Int) -> ClusterNode {
        ClusterNode(name: name, gres: [], state: "mixed", status: .partial, stateLabel: "Mixed", jobs: [],
                    cpu: .init(total: total, allocated: allocated), kind: .cpu)
    }

    private func snapshot(_ nodes: [ClusterNode], at date: Date) -> ClusterSnapshot {
        ClusterSnapshot(generatedAt: date, nodes: nodes, pending: [])
    }

    private func tick(_ world: CityWorldSimulation, _ scape: CityScape, _ paths: CitySceneStaticPaths,
                      _ date: Date, reduceMotion: Bool = false, flash: Double = 0) -> CityFrameState {
        world.frame(scape: scape, staticPaths: paths, date: date, band: .city,
                    reduceMotion: reduceMotion, lightningFlashOverride: flash)
    }

    func testShowcaseHitsVisibleUpperWallFromDryBroadside() throws {
        let snapshot = CityRenderHarness.fixture(.demo, date: now), scape = CityScape.build(snapshot: snapshot)
        let paths = CitySceneStaticPaths(scape: scape), world = CityWorldSimulation()
        world.reconcile(scape: scape, date: now, reduceMotion: false, observation: .init(snapshot: snapshot))
        let frame = world.frame(scape: scape, staticPaths: paths, date: now, band: .city, reduceMotion: false, fantasyShowcase: .kaijuBeam)
        let k = frame.kaiju, rig = KaijuRig(k, still: false), worldBox = rig.geometry.world, body = worldBox.footprint
        let target = try XCTUnwrap(k.target), plan = try XCTUnwrap(frame.buildingPlans[try XCTUnwrap(k.strike)])
        XCTAssertEqual(target, frame.fantasy.kaiju.target)
        XCTAssertTrue(paths.groundWorldBounds.contains(body) && !paths.occupancy.touchesWater(body, margin: 0))
        XCTAssertTrue(scape.plots.allSatisfy { !body.intersects($0.footprint) })
        XCTAssertTrue(frame.buildingPlans.values.allSatisfy { !body.intersects($0.physicalBounds.footprint) })
        let legs = rig.strikeLegs
        for roof in frame.buildingPlans.values.lazy.map(\.physicalBounds) where CityWorldBox.isBehind(roof, worldBox) != true {
            XCTAssertFalse(roof.projectedBounds.intersects(legs.0) || roof.projectedBounds.intersects(legs.1))
        }
        XCTAssertTrue(plan.physicalBounds.footprint.contains(target))
        XCTAssertTrue(plan.apertures.contains { abs($0.side ? $0.anchor.x - target.x : $0.anchor.y - target.y) < CityScale.world(2) })
        XCTAssertGreaterThan(k.targetZ, CityScale.world(try XCTUnwrap(plan.pavilion).height) * 0.65)
        XCTAssertGreaterThan(k.targetZ, CityScale.plotSlabHeight + 2)
        XCTAssertEqual(rig.beamTip, .init(Float(target.x), Float(target.y), Float(k.targetZ)))
        XCTAssertGreaterThan(rig.beam, 0.95)
        XCTAssertGreaterThan(KaijuRig.screen(rig.mouth).cityDistance(KaijuRig.screen(rig.beamTip)), 10)
        let muzzle = CGPoint(x: CGFloat(rig.mouth.x), y: CGFloat(rig.mouth.y))
        XCTAssertLessThan(muzzle.cityDistance(target), 9)
        XCTAssertEqual(cityPointSegmentDistance(muzzle, target, .init(x: k.x, y: k.y)), 0, accuracy: 0.001)
        for other in frame.buildingPlans.values where other.id != plan.id && other.physicalBounds.maxZ >= min(k.targetZ, CGFloat(rig.mouth.z)) {
            XCTAssertFalse(citySegmentIntersects(muzzle, target, other.physicalBounds.footprint)) }

        let plot = try XCTUnwrap(scape.plots.first { $0.id == plan.id.plotID }), host = plot.node.name
        let read = GPUDeviceTelemetry(index: plot.gpuIndex - 1, name: "GPU", utilizationPercent: 96, temperatureCelsius: 85)
        let telemetry = GPUTelemetrySnapshot(sampledAt: now, nodes: [host: .init(name: host, devices: [read])])
        let liveWorld = CityWorldSimulation()
        liveWorld.reconcile(scape: scape, date: now, reduceMotion: false, observation: .init(snapshot: snapshot, telemetry: telemetry))
        let live = tick(liveWorld, scape, paths, now)
        XCTAssertEqual(live.directives.world.crews.first { $0.role == .kaiju }?.plot, plot.id)
        XCTAssertNil(live.kaiju.strike)
        XCTAssertEqual(live.kaijuReasonText, "Thermal beast · \(host) · 85°C")
    }

    func testKaijuReactsToTelemetryOwnCompletionStormAndClick() {
        let fixture = snapshot([gpu("n1"), gpu("n16")], at: now)
        let world = CityWorldSimulation()
        let scape = CityScape.build(snapshot: fixture)
        let paths = CitySceneStaticPaths(scape: scape)
        world.reconcile(scape: scape, date: now, reduceMotion: false, identity: identity,
                        observation: .init(snapshot: fixture))
        let quiet = tick(world, scape, paths, now)
        XCTAssertEqual(quiet.kaijuReasonText, "Lounging by the river")

        let read = GPUDeviceTelemetry(index: 0, name: "H200", utilizationPercent: 96,
                                      memoryUsedMiB: nil, memoryTotalMiB: nil, powerDrawWatts: 360, temperatureCelsius: 78)
        var hot = WorldObservation(snapshot: fixture)
        let hotDate = now.addingTimeInterval(5)
        hot.telemetry = .init(sampledAt: hotDate, nodes: ["n16": .init(name: "n16", devices: [read])])
        world.reconcile(scape: scape, date: hotDate, reduceMotion: false, identity: identity, observation: hot)
        let patrol = tick(world, scape, paths, hotDate.addingTimeInterval(60))
        XCTAssertEqual(patrol.kaiju.state, .heatPatrol)
        XCTAssertEqual(patrol.kaijuReasonText, "Thermal beast · n16 · 78°C · 360 W")
        XCTAssertNil(patrol.kaiju.strike, "An idle, cleared lot has no wall to burn")
        XCTAssertNil(patrol.fantasy.kaiju.target)
        XCTAssertEqual(tick(world, scape, paths, hotDate.addingTimeInterval(60), reduceMotion: true).kaiju.skyBeam, 0)

        let start = now.addingTimeInterval(70)
        let job = ClusterJob(id: "77", user: "alex", name: "train", state: "RUNNING", elapsedSeconds: 3,
                             limitSeconds: 300, remainingSeconds: 297, nodeList: "n1", reason: "",
                             gpuRequests: [.init(type: "H200", count: 2)])
        let running = snapshot([gpu("n1", jobs: [job]), gpu("n16")], at: start)
        let active = scape.updatingActivity(from: running)
        world.reconcile(scape: active, date: start, reduceMotion: false, identity: identity, observation: .init(snapshot: running))
        let saluting = tick(world, active, paths, start.addingTimeInterval(0.7))
        XCTAssertEqual(saluting.kaiju.state, .meadowLounge)
        XCTAssertNil(saluting.fantasy.meteor)

        let finish = start.addingTimeInterval(8)
        world.reconcile(scape: scape, date: finish, reduceMotion: false, identity: identity,
                        observation: .init(snapshot: fixture, hubEvents: [.init(type: .jobTerminal, jobID: job.id, state: "COMPLETED")]))
        XCTAssertNotNil(tick(world, scape, paths, finish).fantasy.meteor?.fall)
        let flash = tick(world, scape, paths, finish.addingTimeInterval(0.3), flash: 1)
        XCTAssertEqual(flash.kaiju.state, .stormFlinch)
        XCTAssertEqual(flash.kaiju.roar, 0)
        XCTAssertEqual(flash.kaijuReasonText, "Startled by lightning")

        let click = finish.addingTimeInterval(4)
        world.triggerKaijuRoar(at: click)
        let visitor = tick(world, scape, paths, click.addingTimeInterval(0.4))
        XCTAssertEqual(visitor.kaijuReasonText, "Saluting a visitor")
        XCTAssertEqual(visitor.directives.panicElapsed ?? -1, 0.4, accuracy: 0.001)
        XCTAssertEqual(tick(world, scape, paths, click.addingTimeInterval(3)).kaiju.state, .meadowLounge)

        let stormDate = click.addingTimeInterval(12)
        var surge = fixture
        surge.pending = (0..<6).map { .init(id: String($0), user: "alex", name: "train", reason: "Resources", limitSeconds: 900) }
        world.reconcile(scape: scape, date: stormDate, reduceMotion: false, identity: identity, observation: .init(snapshot: surge))
        XCTAssertEqual(tick(world, scape, paths, stormDate).kaiju.state, .meadowLounge)
    }

    func testTitanWakesAtMidLoadAndLooksAtBusiestCPUIsland() throws {
        XCTAssertEqual(CityWorldSimulation.titanWakeTarget(cpuFraction: 0.5), 0)
        XCTAssertEqual(CityWorldSimulation.titanWakeTarget(cpuFraction: 0.8), 1)

        var fixture = snapshot([gpu("n1")], at: now)
        fixture.cpuNodes = [cpu("c1", allocated: 320, total: 512), cpu("c2", allocated: 11, total: 480)]
        let world = CityWorldSimulation()
        let scape = CityScape.build(snapshot: fixture)
        let paths = CitySceneStaticPaths(scape: scape)
        world.reconcile(scape: scape, date: now, reduceMotion: false, observation: .init(snapshot: fixture))
        let start = tick(world, scape, paths, now)
        let settled = tick(world, scape, paths, now.addingTimeInterval(2))
        XCTAssertEqual(start.titanWake, 0)
        XCTAssertGreaterThan(settled.titanWake, 0)
        XCTAssertLessThan(settled.titanWake, 0.5)
        XCTAssertGreaterThan(settled.fantasy.golem.runes, 0)
        XCTAssertEqual(settled.titanReasonText, "Guarding 331/992 CPU cores")
        let island = try XCTUnwrap(scape.plots.first { $0.node.name == "c1" })
        let target = try XCTUnwrap(settled.titanWatchPoint)
        XCTAssertEqual(target, CGPoint(x: island.x + island.w / 2, y: island.y + island.d / 2))
        let projected = CityTitanGaze.target(hover: nil, busyCPU: target, ufo: settled.ufo, kaiju: settled.kaiju, seconds: 2)
        XCTAssertEqual(projected, IsoProjection.project(target.x, target.y, CivicArchetype.slabHeight))
        let pointer = CGPoint(x: 420, y: 570)
        XCTAssertEqual(CityTitanGaze.target(hover: pointer, busyCPU: target, ufo: settled.ufo,
                                           kaiju: settled.kaiju, seconds: 2), pointer)
    }

    func testUFOBelongsOnlyToLiveMappedLeasesAndShroudUsesFeedAge() throws {
        var live = snapshot([gpu("n1"), gpu("n2")], at: now)
        let scape = CityScape.build(snapshot: live), paths = CitySceneStaticPaths(scape: scape), world = CityWorldSimulation()
        func observe(_ state: String, _ offset: Double, until: Double) -> CityFrameState {
            let date = now + offset
            live.generatedAt = date
            live.leases = [.init(id: "first", profile: "h200", state: state, jobID: nil, jobState: nil,
                                 node: "n1", expiresAt: now + until)]
            world.reconcile(scape: scape, date: date, reduceMotion: true, observation: .init(snapshot: live))
            return tick(world, scape, paths, date, reduceMotion: true)
        }
        XCTAssertFalse(observe("held", 0, until: 2000).ufo.visible)
        world.triggerUFOInvestigate(at: now + 1)
        XCTAssertFalse(tick(world, scape, paths, now + 1).ufo.visible)
        XCTAssertEqual(observe("acquiring", 2, until: 2000).ufo.beam, 0)
        let acquired = tick(world, scape, paths, now + 14, reduceMotion: true)
        let plot = try XCTUnwrap(scape.plots.first { $0.node.name == "n1" && $0.footprint.contains(acquired.ufo.worldCenter) })
        XCTAssertFalse(plot.buildings.contains { $0.footprint(at: plot.footprint.origin).contains(acquired.ufo.worldCenter) })
        XCTAssertEqual(acquired.directives.hazards.notice?.center, acquired.ufo.worldCenter)
        XCTAssertTrue(observe("active", 15, until: 2000).ufo.visible)
        XCTAssertEqual(observe("expiring", 16, until: 20).ufo.tint, .amber)
        XCTAssertTrue(tick(world, scape, paths, now + 20).ufo.visible)
        XCTAssertFalse(tick(world, scape, paths, now + 32).ufo.visible)
        XCTAssertFalse(tick(world, scape, paths, now + 166).directives.shroud)
        XCTAssertTrue(tick(world, scape, paths, now + 166.01).directives.shroud)
    }

    func testLeaseUFOFliesContinuouslyAcrossAcquisitionRetargetAndRelease() throws {
        let base = snapshot([gpu("n1"), gpu("n2")], at: now)
        let city = CityScape.build(snapshot: base), paths = CitySceneStaticPaths(scape: city), sim = CityWorldSimulation()
        let a = try XCTUnwrap(city.plots.first { $0.node.name == "n1" }), b = try XCTUnwrap(city.plots.first { $0.node.name == "n2" })
        var scape = city
        func observe(_ census: ClusterSnapshot, at date: Date) {
            var stamped = census; stamped.generatedAt = date
            scape = city.updatingActivity(from: stamped)
            sim.reconcile(scape: scape, date: date, reduceMotion: true, observation: .init(snapshot: stamped))
        }
        observe(base, at: now)
        let initial = tick(sim, scape, paths, now, reduceMotion: true)
        let slot = try XCTUnwrap(initial.directives.world.crews.first { $0.role == .ufo }).slot
        let home = try XCTUnwrap(initial.directives.world.crews[slot].air).home
        XCTAssertFalse(initial.ufo.visible)
        XCTAssertFalse(paths.groundWorldBounds.contains(home))
        var previous = home, previousBeam: CGFloat = 0, previousZ: CGFloat?
        var arrivedA = false, arrivedB = false, sawGlide = false, sawReturn = false
        let switchAt = 64, endAt = 100
        for step in 1...165 {
            let date = now + Double(step) * WorldClock.dt
            if step == 1 { observe(base.leasing(a), at: date) }
            if step == switchAt { observe(base.leasing(b), at: date) }
            if step == endAt { observe(base, at: date) }
            let f = tick(sim, scape, paths, date, reduceMotion: true), w = f.directives.world, c = w.crews[slot]
            let air = try XCTUnwrap(c.air), p = c.position(1)
            XCTAssertLessThanOrEqual(p.cityDistance(previous), 13.26)
            XCTAssertLessThanOrEqual(c.position(0).cityDistance(previous), 0.001)
            XCTAssertLessThanOrEqual(abs(air.beam - previousBeam), 0.351)
            if let previousZ { XCTAssertLessThanOrEqual(abs(c.height(1) - previousZ), 4.51) }
            if c.phase == .rolling || c.phase == .returning {
                XCTAssertEqual(air.beam, 0)
                XCTAssertEqual(f.ufo.beam, 0)
                XCTAssertGreaterThanOrEqual(c.height(1), 15)
                if p != previous { XCTAssertEqual(previousBeam, 0) }
            }
            if f.ufo.visible { XCTAssertEqual(f.ufo.worldCenter, c.position(w.alpha)); XCTAssertEqual(f.ufo.altitude, c.height(w.alpha)) }
            if step < switchAt && c.plot == a.id && air.beam == 1 { arrivedA = true; XCTAssertEqual(p, a.leaseCourt) }
            if step >= switchAt && step < endAt && c.plot == b.id {
                sawGlide = sawGlide || (c.phase == .rolling && p != previous)
                if air.beam == 1 { arrivedB = true; XCTAssertEqual(p, b.leaseCourt) } }
            sawReturn = sawReturn || c.phase == .returning
            if step >= endAt && c.phase == .idle {
                XCTAssertFalse(f.ufo.visible); XCTAssertEqual(p, home); XCTAssertTrue(arrivedA && arrivedB && sawGlide && sawReturn)
                return
            }
            (previous, previousBeam, previousZ) = (p, air.beam, c.height(1))
        }
        XCTFail("UFO did not return to its off-screen home")
    }

    func testDisappearingAllocationWithoutTerminalEvidenceDoesNotStrike() {
        let job = ClusterJob(id: "17", user: "alex", name: "train", state: "RUNNING", elapsedSeconds: 90,
                             limitSeconds: 100, remainingSeconds: 10, nodeList: "n1", reason: "",
                             gpuRequests: [.init(type: "H200", count: 2)])
        let old = snapshot([gpu("n1", jobs: [job])], at: now), new = snapshot([gpu("n1")], at: now + 15)
        let scape = CityScape.build(snapshot: old), paths = CitySceneStaticPaths(scape: scape), world = CityWorldSimulation()
        world.reconcile(scape: scape, date: now, reduceMotion: true, observation: .init(snapshot: old))
        let empty = scape.updatingActivity(from: new)
        world.reconcile(scape: empty, date: new.generatedAt, reduceMotion: true, observation: .init(snapshot: new))
        let after = tick(world, empty, paths, now + 18, reduceMotion: true)
        XCTAssertTrue(after.fantasy.meteors.isEmpty)
        XCTAssertTrue(after.directives.world.containments.isEmpty)
    }

    func testRecoveryClearsCarcosaWithoutInventingABuildOnAnIdleSite() throws {
        let broken = snapshot([gpu("n1", drained: true)], at: now)
        let world = CityWorldSimulation(), scape = CityScape.build(snapshot: broken), paths = CitySceneStaticPaths(scape: scape)
        let plot = try XCTUnwrap(scape.plots.first { !$0.isCivic })
        for site in scape.plots { world.siteLedger.inject(site.id, down: 43_200) }
        world.reconcile(scape: scape, date: now, reduceMotion: false, observation: .init(snapshot: broken))
        let silent = tick(world, scape, paths, now + WorldClock.dt).fantasy
        XCTAssertEqual(silent.yellowKing?.plotID, plot.id)
        XCTAssertTrue(silent.doomsday, "Two silent GPU sites on a single host")
        let date = now + 5, healthy = snapshot([gpu("n1")], at: date), online = scape.updatingActivity(from: healthy)
        world.reconcile(scape: online, date: date, reduceMotion: false, observation: .init(snapshot: healthy))
        let recovered = tick(world, online, paths, date + 1)
        XCTAssertNotNil(recovered.fantasy.yellowKing, "The old court has started to sink")
        XCTAssertNil(tick(world, online, paths, date + 4).fantasy.yellowKing)
        XCTAssertNil(recovered.directives.ruinTiers[plot.id])
        XCTAssertNotNil(recovered.fantasy.golem.location)
        XCTAssertEqual(recovered.directives.world.plots[plot.id]?.life, .swept)
        XCTAssertNotNil(recovered.fantasy.golem.heading)
        XCTAssertEqual(tick(world, online, paths, date + 120).directives.world.plots[plot.id]?.life, .vacant)
    }

    func testPeakPowerAloneCannotLureKaijuButThermalHistoryCanAndShroudDoesNotInventOtherThreats() {
        let job = ClusterJob(id: "91", user: "alex", name: "train", state: "RUNNING", elapsedSeconds: 30, limitSeconds: 300,
                             remainingSeconds: 270, nodeList: "n1", reason: "", gpuRequests: [.init(type: "H200", count: 2)])
        let fixture = snapshot([gpu("n1", jobs: [job])], at: now)
        let world = CityWorldSimulation(), scape = CityScape.build(snapshot: fixture), paths = CitySceneStaticPaths(scape: scape)
        let sensor = GPUDeviceTelemetry(index: 0, name: "H200", utilizationPercent: 100,
                                        memoryUsedMiB: nil, memoryTotalMiB: nil, powerDrawWatts: 670, temperatureCelsius: 68)
        func observe(_ offset: Double, measured: Double) -> CityFrameState {
            var s = fixture
            s.generatedAt = now + offset
            s.nodes[0].trend = NodeTrend(thermal30m: measured >= 21 ? 0.8 : 0.55)
            let map = scape.updatingActivity(from: s)
            let telemetry = GPUTelemetrySnapshot(sampledAt: now + measured, nodes: ["n1": .init(name: "n1", devices: [sensor])])
            world.reconcile(scape: map, date: s.generatedAt, reduceMotion: true, observation: .init(snapshot: s, telemetry: telemetry))
            return tick(world, map, paths, s.generatedAt, reduceMotion: true)
        }
        XCTAssertNil(observe(0, measured: 0).fantasy.kaiju.target)
        XCTAssertNil(observe(20, measured: 20).fantasy.kaiju.target)
        let warning = observe(21, measured: 21)
        XCTAssertNil(warning.fantasy.kaiju.target)
        XCTAssertEqual(warning.fantasy.kaiju.skyBeam, 0)
        XCTAssertEqual(warning.directives.world.crews.first { $0.role == .kaiju }?.phase, .rolling)
        XCTAssertTrue(warning.kaijuReasonText.contains("30m heat 80%"))
        let preview = world.frame(scape: scape, staticPaths: paths, date: now + 22, band: .city, reduceMotion: false, fantasyShowcase: .kaijuBeam)
        XCTAssertEqual(preview.kaiju.strike?.plotID, scape.plots.first?.id)
        XCTAssertGreaterThan(preview.fantasy.kaiju.skyBeam, 0.95)
        XCTAssertEqual(preview.kaijuReasonText, warning.kaijuReasonText)
        world.interruptObservations()
        let shrouded = tick(world, scape, paths, now + 22, reduceMotion: true)
        XCTAssertTrue(shrouded.directives.shroud)
        XCTAssertNil(shrouded.fantasy.cthulhu)
        XCTAssertFalse(shrouded.ufo.visible)
    }

    func testBalloonWindAndBurnerChangeTheVisibleFlight() {
        let date = now.addingTimeInterval(14)
        let still = CityWorldDirector.balloon(date: date, beat: 14, reduceMotion: false)
        let wind = CityWorldDirector.balloon(date: date, beat: 14, reduceMotion: false, wind: 0.95)
        let climbing = CityWorldDirector.balloon(date: date, beat: 14, reduceMotion: false, wind: 0.95, burnerSince: date.addingTimeInterval(-1.2))
        XCTAssertNotEqual(still.x, wind.x)
        XCTAssertNotEqual(still.sway, wind.sway)
        XCTAssertEqual(wind.celebration, 0, "Wind is not a celebration")
        XCTAssertGreaterThan(climbing.z, wind.z + 3)
        XCTAssertGreaterThan(climbing.burner, 0.5)
        XCTAssertEqual(CityWorldDirector.balloon(date: date, beat: 14, reduceMotion: false, wind: 0.95, burnerSince: date.addingTimeInterval(-4)), wind)
    }

}
