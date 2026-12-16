import XCTest
@testable import ColbyGPUCluster

final class BuildingEffectsTests: XCTestCase {
    func testLowLiftIslandCrystalsDoNotExtendBelowBedrock() {
        let thickness = CityVoxelProps.settledIslandDepth + 0.04
        let rock = CityVoxelProps.islandRockHeight(thickness)
        for waterfall in [false, true] {
            let model = CityVoxelProps.floatingIsland(width: 264, depth: 216, variant: 3, waterfall: waterfall,
                                                      era: .campus, crystalCount: 7, rockHeight: rock)
            let box = model.worldBox(at: .zero, scale: CityScale.islandScale)
            XCTAssertGreaterThanOrEqual(box.minZ, -thickness)
        }
    }

    @MainActor func testCivicCraterRazesCourtAndFireUsesDeckHeight() throws {
        let city = CityScape.build(snapshot: CityRenderHarness.colbySnapshot(date: epoch))
        let plot = try XCTUnwrap(city.plots.first { $0.isCivic && $0.civicArchetype == .courtyard })
        let deck = LandingSite(plot: plot).pose(powered: true), center = plot.footprint.cityCenter
        var state = WorldState(field: .init(scape: city, paths: .init(scape: city)))
        state.reconcile(city.plots, [:], .empty, .init(), decks: [plot.id: deck])
        let radius = min(plot.w, plot.d) * 0.48
        func inside(_ tree: Tree) -> Bool { CGPoint(x: tree.x, y: tree.y).cityDistance(center) <= radius }
        XCTAssertTrue(plot.trees.contains(where: inside))
        state.impact(center, plot: plot.id, handoff: false, radius: radius)
        state.stepField(wet: false)
        let world = state.snapshot(), court = CityRenderer.civicCourt(plot: plot, snapshot: world)
        XCTAssertFalse(court.trees.contains(where: inside))
        XCTAssertTrue(try XCTUnwrap(court.fountain).key.hasPrefix("civic.fountain.broken"))
        let fire = try XCTUnwrap(world.fires.first { $0.plotID == plot.id })
        XCTAssertEqual(fire.z, deck.deckZ)
        XCTAssertEqual(world.anchor(fire.cell).z, deck.deckZ)
    }

    @MainActor func testWaterBomberCrossesCanyonAndSavesFuelOnAnIsland() throws {
        let city = CityScape.build(snapshot: CityRenderHarness.colbySnapshot(date: epoch))
        let plot = try XCTUnwrap(city.plots.first(where: \.isCivic)), deck = LandingSite(plot: plot).pose(powered: true)
        var state = WorldState(field: .init(scape: city, paths: .init(scape: city)))
        state.reconcile(city.plots, [:], .empty, .init(), decks: [plot.id: deck])
        let cell = try XCTUnwrap(state.field.islandCells.first { state.field.plot[$0] == state.field.ordinal[plot.id] && state.field.fuel[$0] > 0 })
        state.ignite(cell)
        state.advance(to: epoch)
        var airborne = false, hit = false, returning = false
        for tick in 1...160 {
            state.advance(to: epoch + Double(tick) * WorldClock.dt)
            let crew = try XCTUnwrap(state.crews.first { $0.id == "fireHeli" }), air = try XCTUnwrap(crew.air)
            XCTAssertFalse(state.crews.contains { $0.role == .fire && $0.air == nil && $0.plot == plot.id })
            if crew.phase == .rolling && !state.field.depot.contains(crew.position(1)) { airborne = true }
            if air.drop != nil {
                XCTAssertGreaterThan(air.altitude(0), deck.deckZ + plot.civicArchetype.maxHeight)
                XCTAssertEqual(crew.position(1), try XCTUnwrap(air.drop).cityFoot)
                if crew.target == cell && state.field.water[cell] > 0 && state.field.fire[cell] == 0 && state.field.fuel[cell] > 0 {
                    hit = true
                }
            }
            if crew.phase == .returning { returning = true }
            if returning && crew.phase == .idle {
                XCTAssertTrue(state.field.depot.contains(crew.position(1)))
                XCTAssertEqual(air.z, 0, accuracy: 0.001)
                XCTAssertTrue(airborne && hit)
                return
            }
        }
        XCTFail("Water bomber did not recover to its apron")
    }

    @MainActor func testIslandSquadDescendsDecontaminatesAndExtractsDeterministically() throws {
        let city = CityScape.build(snapshot: CityRenderHarness.colbySnapshot(date: epoch))
        let plot = try XCTUnwrap(city.plots.first(where: \.isCivic)), deck = LandingSite(plot: plot).pose(powered: true)
        var state = WorldState(field: .init(scape: city, paths: .init(scape: city)), seed: 127)
        state.reconcile(city.plots, [:], .empty, .init(), decks: [plot.id: deck])
        let first = try XCTUnwrap(state.field.islandCells.first {
            state.field.plot[$0] == state.field.ordinal[plot.id] && state.field.flags[$0] & WorldField.walkable != 0
        })
        state.field.infection[first] = 255
        state.advance(to: epoch)
        let ordinal = try XCTUnwrap(state.field.ordinal[plot.id])
        var replay = state, descending = false, deployed = false, ascending = false, reduced = false, swept = false
        var fired = false, previous = 0, squadIDs: [UInt32] = []
        for tick in 1...320 {
            let date = epoch + Double(tick) * WorldClock.dt
            state.advance(to: date)
            if tick.isMultiple(of: 8) {
                replay.advance(to: date)
                XCTAssertEqual(replay.field.infection, state.field.infection)
                XCTAssertEqual(replay.crews.map { $0.position(1) }, state.crews.map { $0.position(1) })
                XCTAssertEqual(replay.crews.map { $0.air?.z }, state.crews.map { $0.air?.z })
                XCTAssertEqual(replay.combat.bodies.map(\.id), state.combat.bodies.map(\.id))
                XCTAssertEqual(replay.combat.bodies.map(\.p), state.combat.bodies.map(\.p))
                XCTAssertEqual(replay.combat.bodies.map(\.hp), state.combat.bodies.map(\.hp))
            }
            let snap = state.snapshot(), crew = try XCTUnwrap(snap.crews.first { $0.id == "milHeli" })
            let air = try XCTUnwrap(crew.air)
            let figures = combatFigures(world: snap, alpha: 0.5).filter { $0.plotID == plot.id && $0.duty == .military }
            let squad = snap.combat.bodies.filter { $0.slot == crew.slot }
            let infected = snap.field.islandCells.count { snap.field.plot[$0] == ordinal && snap.field.infection[$0] > 0 }
            if crew.phase == .working, !squad.isEmpty {
                if !deployed {
                    XCTAssertEqual(squad.map(\.kind), [.rifle, .rifle, .rifle, .heavy, .hazmat])
                    squadIDs = squad.map(\.id)
                    XCTAssertEqual(figures.count, squad.count)
                    XCTAssertGreaterThan(air.altitude(0), deck.deckZ + plot.civicArchetype.maxHeight)
                }
                deployed = true
                fired = fired || snap.combat.events.contains { e in
                    (e.kind == .rifle || e.kind == .blast) && squad.contains { $0.id == e.body }
                }
                reduced = reduced || infected > 0 && infected < previous
            } else if let a = figures.first, a.z > deck.deckZ && a.z < air.z {
                if air.extracting {
                    XCTAssertEqual(squad.map(\.id), squadIDs)
                    XCTAssertEqual(Set(figures.map(\.id)), Set(squadIDs.map { "combat-\($0)" }))
                    ascending = true
                } else { XCTAssertTrue(squad.isEmpty); descending = true }
            }
            if snap.containments[plot.id]?.phase == .sweeping {
                XCTAssertEqual(snap.combat.alive(ordinal), 0)
                swept = true
            }
            previous = infected
            if ascending && crew.phase == .idle {
                XCTAssertTrue(descending && deployed && reduced && fired && swept)
                XCTAssertEqual(infected, 0)
                XCTAssertTrue(figures.isEmpty)
                XCTAssertTrue(state.field.depot.contains(crew.position(1)))
                return
            }
        }
        XCTFail("Island squad failed to complete the full sortie")
    }

    @MainActor func testIslandEdgeFallRendersBallisticArcAndSplashesInCanyon() throws {
        let city = CityScape.build(snapshot: CityRenderHarness.colbySnapshot(date: epoch))
        let plot = try XCTUnwrap(city.plots.first(where: \.isCivic)), deck = LandingSite(plot: plot).pose(powered: true)
        var state = WorldState(field: .init(scape: city, paths: .init(scape: city)))
        state.reconcile(city.plots, [:], .empty, .init(), decks: [plot.id: deck])
        let ord = try XCTUnwrap(state.field.ordinal[plot.id]), r = plot.footprint, water = Float(CanyonTerrain.waterZ)
        // The near rim opens onto a narrow channel, not twelve units of unobstructed ocean.
        let p = SIMD3(Float(r.midX), Float(r.maxY - 0.15), Float(deck.deckZ))
        XCTAssertEqual(state.combat.support(p, state.field).surface, .ground)
        XCTAssertEqual(state.combat.support(p + SIMD3(0, 0.16, 0), state.field).surface, .air)
        state.combat.spawn(.zombie, ord, p)
        let id = state.combat.bodies[0].id
        let responderPoint = p + SIMD3(3.5, 0, 0)
        state.combat.spawn(.fireman, ord, responderPoint)
        let responder = state.combat.bodies[1].id
        // Drive both bodies outward. The stronger crew shock stays aloft for more than one tick.
        state.combat.impulses.append(.init(o: p - SIMD3(0, 2.45, 0), dir: nil, radius: 3.5, force: 9, damage: 2))
        state.combat.impulses.append(.init(o: responderPoint - SIMD3(0, 0.55, 0), dir: nil, radius: 3.5, force: 12, damage: 2))
        state.advance(to: epoch)
        state.advance(to: epoch + WorldClock.dt)
        let body = try XCTUnwrap(state.combat.bodies.first)
        XCTAssertEqual(body.surface, .air)
        let crew = try XCTUnwrap(state.combat.bodies.first { $0.id == responder })
        XCTAssertEqual(crew.surface, .air)
        let landing = crew.arc(crew.launchV.z / 14)
        XCTAssertLessThanOrEqual(CGFloat(landing.y), r.maxY - 0.29)
        let actor = try XCTUnwrap(combatFigures(world: state.snapshot(), alpha: 0.5).first)
        let t = Float(WorldClock.dt) / 2
        XCTAssertEqual(Float(actor.z), body.launch.z + body.launchV.z * t - 14 * t * t, accuracy: 0.05)
        var splash: Combat.Event?
        for tick in 2...12 {
            state.advance(to: epoch + Double(tick) * WorldClock.dt)
            let crew = try XCTUnwrap(state.combat.bodies.first { $0.id == responder })
            XCTAssertNotEqual(crew.surface, .water)
            XCTAssertEqual(crew.hp, 1)
            if let event = state.combat.events.first(where: { $0.body == id && $0.kind == .splash }) { splash = event; break }
        }
        XCTAssertEqual(try XCTUnwrap(splash).to.z, water, accuracy: 0.01)
        XCTAssertEqual(state.combat.alive(ord), 0)
    }

    @MainActor func testStandDownLetsTheRunnerEvacuateButKeepsBodiesUntilTimeout() throws {
        let city = CityScape.build(snapshot: CityRenderHarness.colbySnapshot(date: epoch))
        let plot = try XCTUnwrap(city.plots.first(where: \.isCivic)), r = plot.footprint
        let field = WorldField(scape: city, paths: .init(scape: city))
        let ord = try XCTUnwrap(field.ordinal[plot.id]), deck = Float(field.plotZ[Int(ord)])
        let p = SIMD3(Float(r.midX), Float(r.maxY - 1.65), deck)
        var combat = Combat()
        combat.spawn(.runner, ord, p)
        combat.spawn(.zombie, ord, p)
        combat.spawn(.zombie, ord, p)
        combat.bodies[1].surface = .dead; combat.bodies[1].hp = 0
        combat.bodies[2].surface = .water; combat.bodies[2].p.z = Float(CanyonTerrain.waterZ)
        combat.standDown(ord)
        XCTAssertEqual(combat.bodies.map(\.id), [0, 1, 2])
        for step in 1...8 {
            combat.orders(field, crews: [], zones: [:], step: step, seed: 0)
            combat.resolve(field, step: step)
            if step < 4 { XCTAssertTrue(combat.bodies.contains { $0.id == 2 && $0.surface == .water }) }
            if step < 6 { XCTAssertTrue(combat.bodies.contains { $0.id == 1 && $0.surface == .dead }) }
        }
        XCTAssertTrue(combat.bodies.isEmpty)
        let exit = try XCTUnwrap(combat.retirements[0])
        XCTAssertEqual(exit.kind, .evacuate)
        XCTAssertGreaterThan(exit.from.y, p.y + 0.4)
        XCTAssertEqual(combat.retirements[1]?.kind, .expire)
        XCTAssertEqual(combat.retirements[2]?.kind, .expire)
    }

    func testStrikeDamagePersistsAcrossCycles() throws {
        let node = ClusterNode(name: "tower", gres: [], state: "allocated", status: .busy, stateLabel: "Allocated", jobs: [])
        let building = BuildingSpec(ox: 1, oy: 2, bw: 4, bd: 4, h: 8, crackSeed: false, facade: RGB(r: 198, g: 175, b: 147),
                                    tiers: [.init(f0: 0, f1: 1, inset: 0)])
        let plot = CityPlot(node: node, gpuIndex: 0, gpuCount: 1, x: 9, y: 12, w: 12, d: 9, mode: .lit, buildings: [building], hasCrane: false)
        let design = Pavilion.Design(plot: plot, building: building, slot: 0), id = BuildingID(plotID: plot.id, slot: 0)
        let origin = Pavilion.origin(plot: plot, building: building), hit = CGPoint(x: origin.x + 4, y: origin.y + 2)
        let pose = KaijuPose(x: hit.x + 12, y: hit.y, heading: -1, bob: 0, target: hit, strike: id, targetZ: 6.5)
        var activity = CityVoxelBuildings.Activity(state: .allocated, heat: 4, owner: false)
        var tower: CityRenderer.VoxelPavilion { .init(design: design, activity: activity, height: design.height, complete: true) }
        func render() -> CityVoxelBuffer { tower.stack(building: building).rasterize(stride: 2) }
        func depth(_ image: CityVoxelBuffer) -> Float {
            let point = IsoProjection.project(4, 2, pose.targetZ), scale = CityScale.groundTexelsPerWorldUnit / (2 * IsoProjection.s)
            let x = Int(image.anchor.x + (point.x - IsoProjection.ox) * scale)
            let y = Int(image.anchor.y + (point.y - IsoProjection.oy) * scale)
            return image.pixels[y * image.width + x].z * 2 }
        let healthy = render(), intact = tower.silhouetteKey(plotID: plot.id)
        let other = BuildingID(plotID: plot.id, slot: 1)
        var state = WorldState(field: .init(w: 20, h: 20))
        state.plots[plot.id] = .init(buildings: [.init(id: id), .init(id: other)])
        let start = Date(timeIntervalSinceReferenceDate: 0)
        state.advance(to: start)
        func beam(_ state: inout WorldState, _ date: Date) -> WorldInputs {
            state.latch(pose: pose, plots: [plot], showcase: nil, crater: nil)
            return .init()
        }
        state.advance(to: start + 3, inputs: beam)
        let first = state.snapshot()
        activity.breaches = try XCTUnwrap(first.building(other)).breaches
        XCTAssertEqual(tower.silhouetteKey(plotID: plot.id), intact)
        activity.breaches = try XCTUnwrap(first.building(id)).breaches
        XCTAssertEqual(activity.breaches.count, 1)
        let blasted = render(), silhouette = tower.silhouetteKey(plotID: plot.id)
        XCTAssertNotEqual(silhouette, intact)
        XCTAssertFalse(tower.separateFittings)
        XCTAssertLessThan(depth(blasted), depth(healthy) - 12, "The ray through the targeted facade must reach the recessed interior")
        XCTAssertTrue(blasted.pixels.contains { $0.z > 70 && $0.color == CityVoxelRuins.char && $0.material == .slate })
        XCTAssertTrue(blasted.pixels.contains { $0.z > 70 && $0.color == CityVoxelRuins.emberCore && $0.emission > 180 })
        state.advance(to: start + 12, inputs: beam)
        let damaged = try XCTUnwrap(state.snapshot().building(id))
        XCTAssertEqual(damaged.breaches.count, 2)
        XCTAssertEqual(damaged.integrity, 0.4, accuracy: 0.001)
        state.advance(to: start + 312)
        let cooled = try XCTUnwrap(state.snapshot().building(id))
        XCTAssertEqual(state.log.events.filter { $0 == .thermalStrike(id, hit) }.count, 2)
        XCTAssertEqual(cooled.integrity, damaged.integrity)
        XCTAssertEqual(cooled.breaches.map(\.texel), damaged.breaches.map(\.texel))
        XCTAssertTrue(cooled.breaches.allSatisfy { $0.burn == 0 })
        XCTAssertEqual(first.building(id)?.breaches.first?.burn, 255)
        activity.breaches = cooled.breaches
        XCTAssertFalse(tower.separateFittings)
        XCTAssertLessThan(depth(render()), depth(healthy) - 12)
    }

    private let epoch = Date(timeIntervalSinceReferenceDate: 0)
    private func strip() -> WorldState {
        var state = WorldState(field: .init(w: 20, h: 1), seed: 32)
        for i in 0..<10 { state.field.fuel[i] = 255 }
        state.ignite(0)
        state.advance(to: epoch)
        return state
    }

    func testFireBurnsOutByFuelNotTime() {
        var state = strip()
        state.advance(to: epoch + 600)
        let ignitions = state.log.events.compactMap { if case .ignite(let cell) = $0 { return Int(cell) }; return nil }
        XCTAssertEqual(ignitions.first, 0)
        XCTAssertEqual(ignitions.count, state.log.events.filter { if case .extinguished = $0 { true } else { false } }.count)
        XCTAssertTrue(state.field.fuel[0..<10].allSatisfy { $0 == 0 })
        XCTAssertTrue(state.field.fire.allSatisfy { $0 == 0 })
        XCTAssertTrue(state.field.scorch[0..<10].allSatisfy { $0 > 0 })
        XCTAssertTrue(state.field.scorch[10...].allSatisfy { $0 == 0 })
    }

    @MainActor func testHoseBeatsBurnout() throws {
        let city = CityScape.build(snapshot: CityRenderHarness.demoSnapshot(date: epoch))
        var state = WorldState(field: .init(scape: city, paths: .init(scape: city)))
        let i = try XCTUnwrap(state.field.index(state.field.depot.cityCenter))
        state.field.fuel[i] = 255
        state.ignite(i)
        state.advance(to: epoch)
        var liveHose = false
        for step in 1...48 where state.field.fire[i] != 0 {
            state.advance(to: epoch + Double(step) * WorldClock.dt)
            let snapshot = state.snapshot()
            liveHose = liveHose || combatFigures(world: snapshot, alpha: 0.5).contains {
                $0.duty == .fire && $0.id.hasPrefix("combat-") && $0.aim.map { state.field.index($0.cityFoot) == i } == true
            }
        }
        XCTAssertTrue(liveHose)
        XCTAssertEqual(state.field.fire[i], 0)
        XCTAssertGreaterThan(state.field.fuel[i], 0)
        XCTAssertGreaterThan(state.field.water[i], 128)
        XCTAssertTrue(state.crews.contains { $0.role == .fire && $0.phase == .working })
    }

    func testRainSuppressesSpread() {
        func reached(_ wet: Bool) -> Int {
            var state = strip()
            state.advance(to: epoch + 60, wet: wet)
            return state.field.scorch.filter { $0 > 0 }.count
        }
        XCTAssertLessThan(reached(true), reached(false))
    }

    private func digest(_ state: WorldState) -> Int {
        var hash = Hasher()
        let f = state.field
        for channel in [f.heat, f.fire, f.fuel, f.water, f.scorch, f.rubble, f.infection, f.blight, f.moss, f.power, f.waterLevel, f.sealed] {
            hash.combine(channel)
        }
        hash.combine(f.active)
        hash.combine(f.activeBits)
        return hash.finalize()
    }

    func testFixedStepDeterminism() {
        var jump = strip()
        jump.advance(to: epoch + 10)
        XCTAssertEqual(jump.clock.step, 40)
        XCTAssertLessThan(jump.field.fuel[0], 100)
        for fps in [60, 24] {
            var state = strip()
            for frame in 1...(10 * fps) { state.advance(to: epoch + Double(frame) / Double(fps)) }
            XCTAssertEqual(state.clock.simTime, 10)
            XCTAssertEqual(digest(state), digest(jump))
        }
    }

    func testPausedClockFreezesState() {
        var state = strip()
        state.advance(to: epoch + 2)
        let before = digest(state)
        state.advance(to: epoch + 602, paused: true)
        XCTAssertEqual(state.clock.simTime, 2)
        XCTAssertEqual(digest(state), before)
        state.advance(to: epoch + 602.25)
        XCTAssertEqual(state.clock.simTime, 2.25)
        XCTAssertNotEqual(digest(state), before)
    }

    func testExhaustOnlyThrowsSparksAtTheHotThreshold() {
        XCTAssertEqual(CityWeatherFX.ExhaustHeat(temperature: nil), .cool)
        XCTAssertEqual(CityWeatherFX.ExhaustHeat(temperature: 64.9), .cool)
        XCTAssertEqual(CityWeatherFX.ExhaustHeat(temperature: 65), .warm)
        XCTAssertEqual(CityWeatherFX.ExhaustHeat(temperature: 77.9), .warm)
        XCTAssertEqual(CityWeatherFX.ExhaustHeat(temperature: 78), .ember)
    }
}
