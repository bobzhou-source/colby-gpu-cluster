import CoreGraphics
import XCTest
@testable import ColbyGPUCluster

final class CombatPhysicsTests: XCTestCase {
    func testSteppingOffACliffArcsIntoWaterAndSinks() {
        var field = WorldField(w: 8, h: 3), combat = Locomotion()
        for i in field.flags.indices where i % field.w >= 3 { field.flags[i] = 0 }
        let p = SIMD3<Float>(5.75, 3.5, 0)
        combat.spawn(.zombie, 0, p)
        combat.impulses.append(.init(o: p, dir: .init(1, 0), radius: 0.6, force: 8, damage: 0))
        combat.step(&field, step: 1)
        XCTAssertEqual(combat.bodies[0].surface, .air)
        XCTAssertEqual(combat.bodies[0].position(0.5).z, -14 * 0.125 * 0.125, accuracy: 0.0001)
        for step in 2...5 { combat.step(&field, step: step) }
        XCTAssertEqual(combat.bodies.first?.surface, .water)
        XCTAssertEqual(combat.events.last?.kind, .splash)
        XCTAssertEqual(combat.events.last?.to.z, Float(CanyonTerrain.waterZ))
        XCTAssertEqual(combat.alive(0), 0)
        for step in 6...9 { combat.step(&field, step: step) }
        XCTAssertTrue(combat.bodies.isEmpty)
    }

    func testCrewSlidesAlongTheRimWithoutFallingOrExceedingItsSpeedCap() throws {
        var field = WorldField(w: 8, h: 8), combat = Locomotion()
        for i in field.flags.indices where i % field.w >= 3 { field.flags[i] = 0 }
        let start = SIMD3<Float>(5.75, 3.5, 0)
        combat.spawn(.fireman, 0, start)
        for step in 1...8 {
            combat.bodies[0].desired = .init(8, 2)
            combat.step(&field, step: step)
            let b = try XCTUnwrap(combat.bodies.first)
            XCTAssertEqual(b.id, 0)
            XCTAssertEqual(b.surface, .ground)
            XCTAssertLessThan(b.p.x, 6)
            XCTAssertLessThanOrEqual(hypot(b.v.x, b.v.y), 3.2001)
        }
        XCTAssertGreaterThan(combat.bodies[0].p.y, start.y + 0.5)
    }

    func testCrashSitesExcludeNonDamagingAndDirectedShocks() {
        var combat = Locomotion()
        var field = WorldField(w: 8, h: 8)
        combat.impulses = [
            .init(o: .init(1, 2, 0), dir: nil, radius: 4, force: 9, damage: 0),
            .init(o: .init(3, 4, 0), dir: nil, radius: 4, force: 9, damage: 1),
            .init(o: .init(5, 6, 0), dir: .init(1, 0), radius: 4, force: 9, damage: 2, cone: true),
            .init(o: .init(7, 8, 0), dir: nil, radius: 4, force: 9, damage: 2, ward: true),
            .init(o: .init(9, 10, 0), dir: nil, radius: 4, force: 9, damage: 2),
        ]
        combat.step(&field, step: 1)
        XCTAssertEqual(combat.sites, [CGPoint(x: 9, y: 10)])
        combat.step(&field, step: 2)
        XCTAssertTrue(combat.sites.isEmpty)
    }

    func testUtilityEntersRuinThroughItsGateAndBoardsAlive() throws {
        var field = WorldField(w: 10, h: 8)
        let target = 3 * 10 + 4
        var combat = Locomotion(), crew = Crew(slot: 5, role: .utility,
            lane: CityPathGraph.Edge(CGPoint(x: 3, y: 7), CGPoint(x: 5, y: 7), reversing: false))
        crew.phase = .working; crew.target = target
        combat.boxes = [
            .init(x: 6, y: 4, w: 6, d: 0.35, z1: 2),
            .init(x: 6, y: 4, w: 0.35, d: 6.35, z1: 2),
            .init(x: 11.65, y: 4, w: 0.35, d: 6.35, z1: 2),
            .init(x: 6, y: 10, w: 2.4, d: 0.35, z1: 2),
            .init(x: 9.6, y: 10, w: 2.4, d: 0.35, z1: 2),
        ]
        combat.boxRange = [0..<combat.boxes.count]
        let p = field.center(target)
        var crews = [crew]
        combat.staff(crews)
        let riders = try XCTUnwrap(combat.table.seats[crew.slot])
        let workers = riders.filter { $0.kind == .worker }
        XCTAssertEqual(workers.count, 2)
        for step in 1...48 {
            combat.orders(&field, crews: &crews, zones: [:], step: step, seed: 0)
            combat.step(&field, step: step)
            XCTAssertEqual(combat.bodies.map(\.id), workers.map(\.id))
            let bodies = combat.bodies
            XCTAssertTrue(bodies.allSatisfy { $0.surface == .ground && $0.hp == 1 })
            for b in bodies {
                for a in [0.0, 0.5, 1.0] {
                    let q = b.position(a), point = CGPoint(x: CGFloat(q.x), y: CGFloat(q.y))
                    XCTAssertFalse(combat.boxes.contains { $0.footprint.cityInset(-0.28).contains(point) })
                }
            }
        }
        for b in combat.bodies { XCTAssertEqual(b.aim, .init(Float(p.x), Float(p.y), 0)) }
        crews[0].phase = .returning
        for step in 49...96 {
            combat.orders(&field, crews: &crews, zones: [:], step: step, seed: 0)
            combat.step(&field, step: step)
            if combat.bodies.isEmpty { break }
        }
        XCTAssertFalse(combat.awaitingBoarding(crew.slot))
        XCTAssertEqual(try XCTUnwrap(combat.table.seats[crew.slot]).map(\.id).sorted(), riders.map(\.id).sorted())
        for worker in workers {
            let e = try XCTUnwrap(combat.retirements[worker.id])
            let dock = try XCTUnwrap(combat.serviceDock(crew, member: worker.member, field: field))
            XCTAssertEqual(e.kind, .board)
            XCTAssertEqual(e.to, dock)
            XCTAssertLessThan(hypot(e.from.x - dock.x, e.from.y - dock.y), 0.72)
        }
    }

    func testPlotTileIndexMatchesBruteForce() {
        let plots = [CGRect.null, CGRect(x: -24, y: -20, width: 34, height: 50),
                     CGRect(x: 10, y: -10, width: 11, height: 11), CGRect(x: 21, y: -16, width: 27, height: 50)]
        var combat = Locomotion(plotRects: plots)
        combat.boxes = [
            .init(x: 4, y: 16, w: 4, d: 12, z1: 1),
            .init(x: -20, y: -18, w: 24, d: 30, z1: 3),
            .init(x: -16, y: 15, w: 21, d: 4, z1: 2),
            .init(x: 24, y: -16, w: 8, d: 14, z1: 4),
            .init(x: 24, y: -16, w: 8, d: 14, z1: 5),
            .init(x: 32, y: -2, w: 16, d: 34, z1: 5),
        ]
        combat.boxRange = [0..<0, 0..<3, 3..<3, 3..<6]
        func compare(_ rect: CGRect) {
            // Legacy broad-phase order: query tiles row-major, then box array order.
            func first(_ i: Int) -> (CGFloat, CGFloat, Int) {
                let b = combat.boxes[i]
                return (floor(max(b.minY, rect.minY) / 16), floor(max(b.minX, rect.minX) / 16), i)
            }
            let expected = combat.boxes.indices.filter {
                let b = combat.boxes[$0]
                return max(b.minX, rect.minX) <= min(b.maxX, rect.maxX)
                    && max(b.minY, rect.minY) <= min(b.maxY, rect.maxY)
            }.sorted { first($0) < first($1) }
            var actual: [Int] = []
            combat.nearby(rect) { i, _ in actual.append(i) }
            XCTAssertEqual(actual, expected, "\(rect)")
        }
        for p in [CGPoint(x: -16, y: -16), CGPoint(x: 4, y: 16), CGPoint(x: 32, y: -2)] {
            compare(CGRect(origin: p, size: .zero))
        }
        var random = SplitMix64(state: 32)
        for _ in 0..<500 {
            let x = Int(random.next() % 112) - 48, y = Int(random.next() % 112) - 48
            compare(CGRect(x: x, y: y, width: Int(random.next() % 40), height: Int(random.next() % 40)))
        }
    }

    func testSlabContactPrecedesAnEndpointUnderTheWall() {
        var combat = Locomotion()
        combat.boxes = [.init(x: 2, y: 2, w: 2, d: 2, z1: 4)]
        combat.boxRange = [0..<1]
        combat.spawn(.zombie, 0, .init(5, 3, 0.2))
        combat.bodies[0].jump = .init(-6, 0, -2)
        var field = WorldField(w: 5, h: 4)
        combat.step(&field, step: 1)
        XCTAssertEqual(combat.bodies[0].surface, .ground)
        XCTAssertGreaterThan(combat.bodies[0].p.x, 4)
        XCTAssertEqual(combat.bodies[0].p.z, 0)
    }

    func testVisibleClimbGripRoofLeapAndSweptWalls() {
        var field = WorldField(w: 8, h: 5), combat = Locomotion()
        combat.boxes = [.init(x: 2, y: 2, w: 2, d: 2, z1: 2)]
        combat.boxRange = [0..<1]
        let east = SIMD3<Float>(4.4, 3, 0)
        combat.spawn(.zombie, 0, east)
        combat.spawn(.zombie, 0, .init(1.6, 3, 0))
        combat.bodies[0].tactic = .pound; combat.bodies[1].tactic = .pound
        combat.step(&field, step: 1)
        XCTAssertEqual(combat.bodies[0].surface, .wall)
        XCTAssertEqual(combat.bodies[1].surface, .ground)
        combat.impulses.append(.init(o: combat.bodies[0].p, dir: .init(1, 0), radius: 0.6, force: 2, damage: 0))
        for step in 2...5 { combat.step(&field, step: step) }
        XCTAssertEqual(combat.bodies[0].surface, .wall)
        XCTAssertGreaterThan(combat.bodies[0].p.x, 4.28)
        combat.impulses.append(.init(o: combat.bodies[0].p, dir: .init(1, 0), radius: 0.6, force: 2.1, damage: 0))
        combat.step(&field, step: 6)
        XCTAssertEqual(combat.bodies[0].surface, .air)
        XCTAssertGreaterThan(combat.bodies[0].p.x, east.x)
        XCTAssertTrue(combat.blocked(.init(1, 3, 1), .init(5, 3, 1)))
        XCTAssertFalse(combat.blocked(.init(1, 3, 3), .init(5, 3, 3)))

        combat.spawn(.zombie, 0, east)
        combat.bodies[2].tactic = .pound
        for step in 7...15 { combat.step(&field, step: step) }
        let lip = combat.bodies[2]
        XCTAssertEqual(lip.surface, .mantle)
        XCTAssertGreaterThan(lip.p.x, 4)
        combat.step(&field, step: 16)
        let crossing = combat.bodies[2]
        XCTAssertEqual(crossing.surface, .mantle)
        XCTAssertLessThan(crossing.position(0.5).x, lip.p.x)
        XCTAssertGreaterThan(crossing.position(0.5).x, crossing.p.x)
        combat.step(&field, step: 17)
        XCTAssertEqual(combat.bodies[2].surface, .roof)
        XCTAssertEqual(combat.bodies[2].p.x, 3.6, accuracy: 0.0001)
        combat.bodies[2].jump = .init(7, 0, 4)
        combat.step(&field, step: 18)
        XCTAssertEqual(combat.bodies[2].surface, .air)
        XCTAssertGreaterThan(combat.bodies[2].p.x, 4)

        let p = SIMD3<Float>(5, 5, 0)
        field.setWall(2 * field.w + 3, 255); combat.rebuildBarriers(field, changed: field.changedWalls)
        combat.spawn(.zombie, 0, p)
        combat.impulses.append(.init(o: p, dir: .init(1, 0), radius: 0.6, force: 16, damage: 0))
        combat.step(&field, step: 19)
        XCTAssertLessThan(CGFloat(combat.bodies[3].p.x), combat.barriers[0].minX - 0.28, "Stop outside the physical cordon face")
    }

    func testCordonCannotFormThroughCrewAndBlocksSlidingButNotSight() {
        var f = WorldField(w: 8, h: 8), combat = Locomotion()
        let a = 2 * f.w + 2, b = a + 1
        let p = SIMD3<Float>(6, 5, 0)
        f.claim([a, b], towers: [a], ordinal: 0, adding: true)
        f.setWall(a, 255)
        combat.spawn(.fireman, 0, p)
        XCTAssertFalse(combat.canBuild(b, f))
        XCTAssertEqual(combat.bodies[0].p, p)
        combat.bodies[0].p = .init(5.6, 4.02, 0)
        XCTAssertTrue(combat.canBuild(b, f))
        f.setWall(b, 255); combat.rebuildBarriers(f, changed: f.changedWalls)
        XCTAssertFalse(combat.standable(p, f))
        XCTAssertFalse(combat.blocked(.init(5, 4, 0.8), .init(5, 6, 0.8)))
        XCTAssertEqual(combat.support(.init(5, 5, 0), f).surface, .ground)
        for step in 1...3 {
            combat.bodies[0].desired = .init(2, 4)
            combat.step(&f, step: step)
            if step == 1 {
                let b = combat.bodies[0]
                XCTAssertGreaterThan(b.position(0.5).y, (b.prev.y + b.p.y) * 0.5 + 0.02)
            }
        }
        let worker = combat.bodies[0]
        XCTAssertGreaterThan(worker.p.x, 6.3)
        XCTAssertLessThan(worker.p.y, 4.43)
    }

    func testCordonExtensionChecksTheNewLinkOnAnExistingPost() {
        var f = WorldField(w: 8, h: 8), combat = Locomotion()
        let root = 2 * f.w + 2
        let walls = [root, root + f.w]
        for i in walls { f.setWall(i, 255) }
        combat.rebuildBarriers(f, changed: f.changedWalls)
        let p = SIMD3<Float>(5.65, 5, 0)
        XCTAssertTrue(combat.standable(p, f))
        combat.spawn(.worker, 0, p)
        XCTAssertFalse(combat.canBuild(root + 1, f))
        XCTAssertEqual(combat.bodies[0].p, p)
    }

    func testTierClearanceAndOverlappingClaims() {
        var f = WorldField(w: 3, h: 3), combat = Locomotion()
        f.claim([4], towers: [], ordinal: 0, adding: true)
        XCTAssertTrue(f.barrierBases.isEmpty)
        combat.spawn(.worker, 0, .init(3, 3, Float(CityScale.world(16))))
        XCTAssertTrue(combat.canBuild(4, f))
        XCTAssertFalse(combat.canBuild(4, value: 128, f))
        f.setWall(4, 64)
        XCTAssertFalse(combat.canBuild(4, f))
        f.claim([4], towers: [4], ordinal: 0, adding: true)
        combat.rebuildBarriers(f, changed: f.changedWalls)
        XCTAssertEqual(combat.barriers.count, 2)
        f.changedWalls.removeAll()
        f.claim([4], towers: [4], ordinal: 0, adding: false)
        combat.rebuildBarriers(f, changed: f.changedWalls)
        XCTAssertEqual(combat.barriers.map(\.maxZ), [CityScale.world(11)])
        XCTAssertEqual(f.barrierRefs[4], 1)
        for (hp, height) in [(84, 11), (85, 23), (199, 23), (200, 34)] {
            f.setWall(4, UInt8(hp))
            XCTAssertEqual(f.barrierBox(4, lo: -8, hi: 8, axis: 0).maxZ, CityScale.world(height))
        }
        f.setWall(4, 0)
        f.claim([4], towers: [], ordinal: 0, adding: false)
        XCTAssertTrue(f.barrierRefs.isEmpty && f.barrierBounds.isNull)
        XCTAssertEqual(f.flags[4] & WorldField.walled, 0)
    }

    func testPoundBreachAndEngineerNetAtCapacity() {
        var f = WorldField(w: 3, h: 1)
        f.setWall(0, 20)
        XCTAssertFalse(f.pound(0))
        XCTAssertEqual(f.sealed[0], 8)
        XCTAssertFalse(f.pound(0))
        XCTAssertEqual(f.rubble[0], 0)
        f.setWall(1, 255); f.setWall(2, 255)
        for tick in 1...7 {
            XCTAssertFalse(f.pound(1, damage: 5 * 12 - 64))
            XCTAssertEqual(f.sealed[1], 255)
            XCTAssertEqual(f.pound(2, damage: 6 * 12 - 64), tick == 7)
            XCTAssertEqual(f.sealed[2], tick == 7 ? 0 : UInt8(255 - tick * 8))
        }
        XCTAssertEqual(f.rubble[2], 140)
        XCTAssertNotEqual(f.flags[2] & WorldField.walled, 0)
        XCTAssertEqual(f.flags[2] & WorldField.barrier, 0)
        XCTAssertEqual(f.barrierCount, 1)
        f.setWall(2, 12)
        XCTAssertFalse(f.pound(2), "A partial patch cannot breach twice")
        XCTAssertNotEqual(f.flags[2] & WorldField.walled, 0)
    }

    func testBarrierIncrementalMatchesFullRebuild() {
        var f = WorldField(w: 8, h: 7), combat = Locomotion(), random = SplitMix64(state: 32)
        let cells = Array(f.sealed.indices)
        f.claim(cells, towers: cells.filter { _ in random.next() % 3 == 0 }, ordinal: 0, adding: true)
        for step in 0..<500 {
            for _ in 0...Int(random.next() % 5) {
                let i = Int(random.next() % UInt64(f.sealed.count)), hp = UInt8(truncatingIfNeeded: random.next())
                f.setWall(i, hp < 48 ? 0 : hp)
            }
            combat.rebuildBarriers(f, changed: f.changedWalls)
            f.changedWalls.removeAll(keepingCapacity: true)
            XCTAssertEqual(combat.barriers.count, combat.barrierCell.count)
            var actual = Dictionary(grouping: combat.barriers.indices, by: { combat.barrierCell[$0] })
            for i in f.sealed.indices where f.sealed[i] != 0 {
                var expected: [CityWorldBox] = []
                for axis in 0..<2 {
                    if let strip = f.barrierStrip(f.barrierMask(i), axis: axis) {
                        expected.append(f.barrierBox(i, lo: strip.lo, hi: strip.hi, axis: axis))
                    }
                }
                if f.barrierTower(i) { expected.append(f.barrierPoleBox(i)) }
                let boxes = (actual.removeValue(forKey: i) ?? []).map { combat.barriers[$0] }
                XCTAssertTrue(boxes.count == expected.count && expected.allSatisfy(boxes.contains), "step \(step), cell \(i): \(boxes) vs \(expected)")
                let p = f.center(i), q = SIMD3(Float(p.x), Float(p.y), Float(f.barrierZ(i)) + 0.1)
                let hit = combat.contact(q, q, height: { _ in q.z }, field: f)
                XCTAssertEqual(hit.map { combat.barrierCell[Int(-1 - $0.1)] }, i, "step \(step)")
            }
            XCTAssertTrue(actual.isEmpty, "stale barriers at step \(step): \(actual.keys)")
        }
    }

    func testBarrierIncrementalSingleCellMicro() {
        var f = WorldField(w: 32, h: 32), combat = Locomotion()
        let all = f.sealed.indices, wall = 16 * f.w + 16
        for i in all { f.setWall(i, 255) }
        combat.rebuildBarriers(f, changed: f.changedWalls)
        let start = DispatchTime.now().uptimeNanoseconds, changes = 512
        for n in 0..<changes {
            f.changedWalls.removeAll(keepingCapacity: true)
            f.setWall(wall, n.isMultiple(of: 2) ? 0 : 255)
            combat.rebuildBarriers(f, changed: f.changedWalls)
        }
        let mean = Double(DispatchTime.now().uptimeNanoseconds - start) / Double(changes)
        XCTAssertLessThanOrEqual(mean, 50_000, "ns per wall change")
        XCTAssertEqual(combat.barriers.count, 2 * all.count)
    }

    func testFallsInjureAndLethalImpulsesTumbleWithoutRevivingTroopers() {
        var field = WorldField(w: 10, h: 6)
        var combat = Locomotion()
        combat.spawn(.zombie, 0, .init(3, 3, 8))
        combat.bodies[0].jump = .zero
        for step in 1...4 { combat.step(&field, step: step) }
        XCTAssertEqual(combat.bodies[0].stagger, 2)
        XCTAssertEqual(combat.bodies[0].trauma, 0.72, accuracy: 0.001)
        // The landing loads trauma; the next two ticks drain it into vitality.
        for step in 5...6 { combat.step(&field, step: step) }
        XCTAssertEqual(combat.bodies[0].hp, 1)
        XCTAssertEqual(combat.bodies[0].vitality, 0.46, accuracy: 0.001)
        let p = SIMD3<Float>(8, 8, 0)
        combat.spawn(.rifle, 0, p)
        combat.spawn(.fireman, 0, p + SIMD3(0, 2, 0))
        for b in combat.bodies { combat.impulses.append(.init(o: b.p, dir: .init(1, 0), radius: 0.6, force: 5, damage: 2, body: b.id)) }
        combat.step(&field, step: 7)
        XCTAssertTrue(combat.bodies.allSatisfy { $0.surface == .air && $0.p.z > 0 })
        XCTAssertEqual(combat.alive(0), 0)
        combat.step(&field, step: 8)
        XCTAssertTrue(combat.bodies.allSatisfy { $0.surface == .dead })
        let fallen = combat.bodies.suffix(2).map(\.p)
        XCTAssertGreaterThan(fallen[0].x, p.x)
        for step in 9...14 { combat.step(&field, step: step) }
        XCTAssertEqual(combat.bodies.map(\.id), [0, 1, 2])
        XCTAssertEqual(combat.remains.map(\.kind), [.zombie, .rifle, .fireman])
        XCTAssertTrue(combat.remains.allSatisfy { $0.surface == .dead && $0.hp == 0 })
        for step in 15...24 { combat.step(&field, step: step) }
        XCTAssertEqual(combat.bodies.map(\.id), [0, 1, 2])
        XCTAssertTrue(combat.bodies.allSatisfy { $0.prone && $0.hp == 0 })
        XCTAssertEqual(combat.remains.map(\.id), [0, 1, 2])
        XCTAssertEqual(combat.remains.suffix(2).map(\.p), fallen)
    }

    // Stand-down evacuates survivors. A lethal hit must actually tumble and settle
    // the same body before reclamation, decay or a utility pickup is possible.
    private func casualty(_ kind: Locomotion.Kind, at p: SIMD3<Float>, in combat: inout Locomotion) {
        combat.spawn(kind, 0, p)
        let id = combat.bodies[combat.bodies.count - 1].id
        combat.impulses.append(.init(o: p, dir: nil, radius: 0.6, force: 0, damage: 2 * kind.health, body: id))
    }

    func testCorpseLifecycle() throws {
        var field = WorldField(w: 8, h: 6), combat = Locomotion()
        let near = CGPoint(x: 3, y: 3), far = CGPoint(x: 11, y: 3)
        let absorbed = try XCTUnwrap(field.index(near)), decayed = try XCTUnwrap(field.index(far))
        field.moss[decayed] = 10; field.blight[decayed] = 20
        casualty(.zombie, at: .init(3, 3, 0), in: &combat)
        casualty(.runner, at: .init(11, 3, 0), in: &combat)
        combat.bodies[1].turn = 2
        combat.standDown(0)
        combat.step(&field, step: 1)
        XCTAssertTrue(combat.bodies.allSatisfy { $0.hp == 0 && $0.surface == .air })
        XCTAssertTrue(combat.remains.isEmpty)
        combat.step(&field, step: 2)
        XCTAssertEqual(combat.bodies.map(\.id), [0, 1])
        XCTAssertEqual(combat.remains.map(\.kind), [.zombie, .runner])
        for corpse in combat.remains {
            XCTAssertEqual(corpse.slot, -1)
            XCTAssertEqual(corpse.vitality, -1)
            let event = try XCTUnwrap(combat.retirements[corpse.id])
            XCTAssertEqual(event.kind, .settle)
            XCTAssertEqual(event.step, 2)
            XCTAssertEqual(event.to, corpse.p)
        }
        let visit = 2 + Int(60 / WorldClock.dt)
        for step in 3..<visit { combat.step(&field, step: step) }
        XCTAssertEqual(combat.remains.map(\.id), [0, 1])
        XCTAssertEqual(field.moss[absorbed], 0)
        combat.step(&field, step: visit)
        combat.absorb(at: CGPoint(x: 4.7, y: 3), field: &field, step: visit)
        let fringe = try XCTUnwrap(combat.remains.first).reclamation
        XCTAssertGreaterThan(fringe, 0)
        combat.step(&field, step: visit + 1)
        combat.absorb(at: CGPoint(x: 4.5, y: 3), field: &field, step: visit + 1)
        XCTAssertGreaterThan(try XCTUnwrap(combat.remains.first).reclamation - fringe, fringe)
        XCTAssertEqual(combat.remains.map(\.id), [0, 1])
        // Reclamation now integrates proximity and age over sustained contact.
        for step in (visit + 2)...(visit + 5) {
            combat.step(&field, step: step)
            combat.absorb(at: near, field: &field, step: step)
            if step < visit + 5 { XCTAssertEqual(field.moss[absorbed], 0) }
        }
        XCTAssertEqual(combat.retirements[0]?.kind, .absorb)
        XCTAssertEqual(combat.retirements[0]?.step, visit + 5)
        XCTAssertEqual(combat.remains.map(\.id), [1])
        XCTAssertEqual(field.moss[absorbed], 200)
        // At vitality -1, decay drains 1/200 per second to the -1.6 recycling threshold.
        let expectedAge = 120.0
        for step in (visit + 6)...(2 + Int(expectedAge / WorldClock.dt) + 1) {
            combat.step(&field, step: step)
            if combat.bodies.isEmpty {
                let event = try XCTUnwrap(combat.retirements[1])
                XCTAssertEqual(event.kind, .decay)
                XCTAssertEqual(event.step, step)
                XCTAssertEqual(Double(step - 2) * WorldClock.dt, expectedAge, accuracy: WorldClock.dt)
                break
            }
            XCTAssertEqual(combat.remains.map(\.id), [1])
            XCTAssertEqual(field.gore[decayed], 0)
        }
        XCTAssertTrue(combat.bodies.isEmpty && combat.remains.isEmpty)
        XCTAssertGreaterThan(field.gore[decayed], 0)
        XCTAssertGreaterThan(field.blood[decayed], 0)
        XCTAssertEqual(field.moss[decayed], 10)
        XCTAssertEqual(field.blight[decayed], 20)
    }

    func testNewCasualtiesDoNotEvictOlderRemains() {
        var field = WorldField(w: 8, h: 6), combat = Locomotion()
        casualty(.zombie, at: .init(3, 3, 0), in: &combat)
        combat.standDown(0)
        for step in 1...128 { combat.step(&field, step: step) }
        XCTAssertEqual(combat.remains.map(\.id), [0])
        for _ in 0..<40 { casualty(.zombie, at: .init(11, 3, 0), in: &combat) }
        combat.standDown(0)
        for step in 129...136 { combat.step(&field, step: step) }
        XCTAssertEqual(combat.remains.map(\.id), (0...40).map(UInt32.init))
        XCTAssertNil(combat.retirements[0])
        XCTAssertEqual(field.gore[field.w + 1], 0)
        XCTAssertEqual(field.moss[field.w + 1], 0)
        XCTAssertEqual(field.blight[field.w + 1], 0)
    }

    func testUtilityBagsAndHaulsAtBoardingAfterZoneIsGone() throws {
        var field = WorldField(w: 10, h: 8), combat = Locomotion()
        let gate = CGPoint(x: 3, y: 7), site = CGPoint(x: 13, y: 7)
        var crew = Crew(slot: 5, role: .utility, lane: CityPathGraph.Edge(gate, site, reversing: false))
        crew.phase = .working; crew.target = try XCTUnwrap(field.index(site))
        var crews = [crew], carrierID: UInt32?, bagTicks: [UInt32: Int] = [:]
        casualty(.zombie, at: .init(13, 7, 0), in: &combat)
        combat.standDown(0)
        for step in 1...8 { combat.step(&field, step: step) }
        let id = try XCTUnwrap(combat.remains.first?.id), first = 9 + Int(60 / WorldClock.dt)
        for step in first...(first + 91) {
            if carrierID != nil && !combat.hasCargo(crew.slot) { crews[0].phase = .returning }
            for b in combat.bodies where carrierID == nil && b.slot == crew.slot {
                if CGPoint(city: b.p).cityDistance(site) <= 0.5 { bagTicks[b.id, default: 0] += 1 }
                else { bagTicks[b.id] = 0 }
            }
            combat.orders(&field, crews: &crews, zones: [:], step: step, seed: 0)
            combat.step(&field, step: step)
            if combat.remains.isEmpty {
                let carrier = try XCTUnwrap(carrierID), haul = try XCTUnwrap(combat.retirements[id])
                XCTAssertEqual(haul.kind, .haul)
                XCTAssertEqual(haul.step, step)
                XCTAssertEqual(combat.retirements[carrier]?.kind, .board)
                XCTAssertEqual(combat.retirements[carrier]?.step, step)
                let rider = try XCTUnwrap(combat.table.seats[crew.slot]?.first { $0.id == carrier })
                let dock = try XCTUnwrap(combat.serviceDock(crew, member: rider.member, field: field))
                XCTAssertEqual(haul.to, dock)
                XCTAssertLessThan(CGPoint(city: haul.from).cityDistance(CGPoint(city: dock)), 0.72)
                return
            }
            let corpse = try XCTUnwrap(combat.remains.first)
            combat.absorb(at: CGPoint(city: corpse.p), field: &field, step: step)
            XCTAssertEqual(combat.remains.first?.id, id, "Even before bagging has finished, the crew's claim prevents absorption")
            let carriers = combat.bodies.filter { $0.slot == crew.slot && $0.load == 2 }
            if let carrier = carriers.first {
                XCTAssertEqual(carriers.count, 1)
                XCTAssertEqual(carrier.target, Int32(id))
                if carrierID == nil {
                    XCTAssertEqual(bagTicks[carrier.id], 8)
                    carrierID = carrier.id
                }
                XCTAssertEqual(carrier.id, carrierID)
                XCTAssertLessThan(CGPoint(city: corpse.p).cityDistance(CGPoint(city: carrier.p)), 0.5)
                XCTAssertGreaterThan(corpse.p.z, carrier.p.z)
            } else {
                XCTAssertTrue(combat.hasCargo(crew.slot), "Departure must wait for the pickup")
                XCTAssertEqual(CGPoint(city: corpse.p), site)
            }
        }
        XCTFail("Utility never boarded with its cargo")
    }

    func testRipeCorpseCanBeAbsorbedAfterClaimingCrewLeavesWithoutIt() throws {
        var field = WorldField(w: 8, h: 6), combat = Locomotion()
        let site = CGPoint(x: 3, y: 3), cell = try XCTUnwrap(field.index(site))
        var crew = Crew(slot: 0, role: .utility, lane: CityPathGraph.Edge(site, CGPoint(x: 9, y: 3), reversing: false))
        crew.phase = .working; crew.target = cell
        var crews = [crew]
        casualty(.zombie, at: .init(3, 3, 0), in: &combat)
        combat.standDown(0)
        for step in 1...8 { combat.step(&field, step: step) }
        let id = try XCTUnwrap(combat.remains.first?.id), ripe = 9 + Int(60 / WorldClock.dt)
        combat.orders(&field, crews: &crews, zones: [:], step: ripe, seed: 0)
        combat.step(&field, step: ripe)
        let claimed = try XCTUnwrap(combat.remains.first)
        XCTAssertGreaterThanOrEqual(claimed.target, 0)
        XCTAssertEqual(claimed.load, 0)
        combat.absorb(at: site, field: &field, step: ripe)
        XCTAssertEqual(combat.remains.first?.id, id)
        XCTAssertEqual(combat.remains.first?.reclamation, 0)

        crews[0].phase = .returning
        for step in (ripe + 1)...(ripe + 4) {
            combat.orders(&field, crews: &crews, zones: [:], step: step, seed: 0)
            combat.step(&field, step: step)
            XCTAssertEqual(combat.remains.first?.target, -1)
            combat.absorb(at: site, field: &field, step: step)
            if step < ripe + 4 { XCTAssertEqual(combat.remains.first?.id, id) }
        }
        XCTAssertTrue(combat.remains.isEmpty)
        XCTAssertEqual(combat.retirements[id]?.kind, .absorb)
        XCTAssertEqual(combat.retirements[id]?.step, ripe + 4)
        XCTAssertEqual(field.moss[cell], 200)
    }

    func testReinforcementProvenance() throws {
        for airborne in [false, true] {
            var field = WorldField(w: 12, h: 10), combat = Locomotion()
            let gate = CGPoint(x: 7, y: 9), site = CGPoint(x: 17, y: 9)
            var crew = try XCTUnwrap(WorldState(field: field).crews.first { $0.role == .military && ($0.air != nil) == airborne })
            crew.lane = CityPathGraph.Edge(gate, site, reversing: false)
            crew.phase = airborne ? .onScene : .working
            crew.target = try XCTUnwrap(field.index(site))
            if airborne {
                crew.body.p.z = 12; crew.body.prev = crew.body.p
                crew.air = CrewFlight(home: .zero,
                                      stations: (0..<5).map { CGPoint(x: 7, y: 9 + $0) })
            }
            let zones = [crew.plot: SiteState.Zone(strength: 1)]
            var crews = [crew], seen = Set<UInt32>(), step = 0
            combat.staff(crews)
            let roster = try XCTUnwrap(combat.table.seats[crew.slot]).map(\.id).sorted()
            XCTAssertEqual(roster.count, 5 + Int(crew.reserve))
            func deployed(_ member: Int) -> Locomotion.Body? {
                combat.bodies.first { $0.slot == crew.slot && $0.member == member }
            }
            func advance() {
                step += 1
                let now = Double(step) * WorldClock.dt
                if let air = crews[0].air, air.lift(now) == 0 { crews[0].phase = .working }
                combat.orders(&field, crews: &crews, zones: zones, step: step, seed: 32)
                for b in combat.bodies where seen.insert(b.id).inserted {
                    XCTAssertEqual(b.slot, crew.slot)
                    if airborne {
                        XCTAssertTrue(b.winching)
                        XCTAssertEqual(crews[0].phase, .onScene)
                        XCTAssertEqual(crews[0].air?.winch, now)
                        XCTAssertEqual(crews[0].air?.lift(now), 1)
                        XCTAssertEqual(CGPoint(city: b.p), crew.position(1))
                        XCTAssertEqual(b.p.z, 12)
                    } else {
                        XCTAssertFalse(b.winching)
                        guard let dock = combat.serviceDock(crew, member: b.member, field: field),
                              let hull = crew.groundHull(1) else { return XCTFail("No physical tailboard") }
                        XCTAssertLessThanOrEqual(CGPoint(city: b.p).cityDistance(CGPoint(city: dock)), 1.2)
                        XCTAssertEqual(hull.push(b.p, radius: b.kind.trait.radius), b.p)
                    }
                }
                let members = combat.bodies.filter { $0.slot == crew.slot }.map(\.member)
                XCTAssertEqual(Set(members).count, members.count)
                let seats = combat.table.seats[crew.slot]?.map(\.id) ?? []
                XCTAssertEqual((combat.bodies.map(\.id) + seats).sorted(), roster)
                XCTAssertEqual(Int(crews[0].reserve), Int(crew.reserve) - max(0, seen.count - 5))
                combat.step(&field, step: step)
            }
            func lose(_ members: [Int]) throws {
                for member in members {
                    let b = try XCTUnwrap(deployed(member))
                    XCTAssertFalse(b.winching)
                    combat.impulses.append(.init(o: b.p, dir: nil, radius: 0.6, force: 0, damage: 3, body: b.id))
                }
                for _ in 0..<20 { advance() }
            }
            for _ in 0..<8 { advance() }
            XCTAssertEqual(Set(combat.bodies.map(\.member)), Set(0..<5))
            XCTAssertEqual(crew.reserve, airborne ? 2 : 3)
            for member in 0..<(Int(crew.reserve) - 1) {
                let previous = try XCTUnwrap(deployed(member))
                try lose([member])
                let replacement = try XCTUnwrap(deployed(member))
                XCTAssertNotEqual(previous.id, replacement.id)
                XCTAssertEqual(replacement.kind, previous.kind)
                XCTAssertTrue(combat.remains.contains { $0.id == previous.id && $0.slot == -1 })
            }
            XCTAssertEqual(crews[0].reserve, 1)
            try lose([0, 3])
            XCTAssertEqual(crews[0].reserve, 0)
            XCTAssertEqual(Set(combat.bodies.filter { $0.slot == crew.slot }.map(\.member)), [1, 2, 3, 4])
            XCTAssertEqual(deployed(3)?.kind, .heavy)
            let exhausted = seen
            try lose([1, 2, 3, 4])
            XCTAssertFalse(combat.awaitingBoarding(crew.slot))
            XCTAssertEqual(combat.remains.map(\.id).sorted(), roster)
            XCTAssertEqual(seen, exhausted, "Losing the final member must not trigger a new free deployment")
            XCTAssertEqual(crews[0].reserve, 0)
        }
    }

    func testBoundedStoresExpireWithoutRenumbering() {
        var field = WorldField(w: 10, h: 6)
        var combat = Locomotion()
        let p = SIMD3<Float>(3, 3, 0)
        for _ in 0..<60 { combat.spawn(.zombie, 0, p) }
        XCTAssertEqual(combat.bodies.map(\.id), (0..<60).map(UInt32.init))
        for step in 1...30 { combat.emit(.miss, p, p, step, 0) }
        XCTAssertEqual(combat.events.map(\.step), Array(7...30))
        combat.step(&field, step: 30)
        XCTAssertEqual(combat.events.map(\.step), Array(23...30))
        combat.bodies[0].surface = .water
        combat.bodies[0].p.z = Float(CanyonTerrain.waterZ)
        combat.bodies[0].since = 30 * WorldClock.dt
        for step in 31...34 { combat.step(&field, step: step) }
        XCTAssertEqual(combat.retirements[0]?.kind, .decay)
        combat.spawn(.zombie, 0, p)
        XCTAssertEqual(combat.bodies.map(\.id), (1...60).map(UInt32.init))
    }
}

@MainActor
enum CityDioramaFixture {
    static let snapshot = CityScenario.fixture(.demo, date: Date(timeIntervalSinceReferenceDate: 700_000_000))
    static let scape = CityScape.build(snapshot: snapshot)
    static let paths = CitySceneStaticPaths(scape: scape)
    static let graph = CityPathGraph(
        scape: scape,
        occupancy: paths.occupancy,
        groundBounds: paths.groundWorldBounds
    )
}

/// One oriented footprint per prop, shared by occupancy, the nav graph, the
/// depth scene and the renderer; every footprint stands wholly on one surface.
@MainActor
final class CityUnifiedPlacementTests: XCTestCase {
    private struct World {
        let name: String
        let scape: CityScape
        let paths: CitySceneStaticPaths
        let graph: CityPathGraph
        let snapshot: ClusterSnapshot
    }

    private static let colby: World = {
        let snapshot = CityScenario.fixture(.colby, date: Date(timeIntervalSinceReferenceDate: 700_000_000))
        let scape = CityScape.build(snapshot: snapshot)
        let paths = CitySceneStaticPaths(scape: scape)
        let graph = CityPathGraph(scape: scape, occupancy: paths.occupancy, groundBounds: paths.groundWorldBounds, campgrounds: paths.campgrounds)
        return World(name: "colby", scape: scape, paths: paths, graph: graph, snapshot: snapshot)
    }()

    private var worlds: [World] {
        [
            World(name: "demo", scape: CityDioramaFixture.scape, paths: CityDioramaFixture.paths,
                  graph: CityDioramaFixture.graph, snapshot: CityDioramaFixture.snapshot),
            Self.colby,
        ]
    }

    func testClusterStampsClearOfGraph() throws {
        let fixture = CityDioramaFixture.self, graph = fixture.graph
        let plot = try XCTUnwrap(fixture.scape.plots.first(where: { !($0.isCivic) && graph.doorway(forPlot: $0.id) != nil }))
        let doorway = graph.nodes[try XCTUnwrap(graph.doorway(forPlot: plot.id))].point
        var axes = DurationBank()
        for axis in DurationBank.Axis.allCases { axes[axis].seed(14 * 86_400) }
        let input = CityDistrictClusters.Plot(id: plot.id, doorway: doorway, axes: axes)
        let occupancy = fixture.paths.occupancy, before = graph.neighbors
        let placement = try XCTUnwrap(CityDistrictClusters.place([input], in: fixture.paths.groundWorldBounds,
                                                   occupancy: occupancy, graph: graph).first)
        let solids = placement.stamps.filter { !$0.flat }
        XCTAssertFalse(solids.isEmpty)
        var openLegs: [(CGPoint, CGPoint)] = []
        for i in graph.nodes.indices {
            for j in before[i] where j > i && graph.nodes[j].deckOrd == 0 && graph.nodes[i].deckOrd == 0 {
                openLegs.append((graph.nodes[i].point, graph.nodes[j].point))
            }
        }
        for stamp in solids {
            let target = 0.6 + stamp.radius
            XCTAssertGreaterThanOrEqual(graph.clearance(at: stamp.center, upTo: target), target)
            XCTAssertFalse(openLegs.contains { cityPointSegmentDistance(stamp.center, $0.0, $0.1) < target - 1e-8 })
        }
        var occupied = occupancy
        placement.registerSolids(in: &occupied)
        XCTAssertEqual(occupied.footprints.dropFirst(occupancy.footprints.count).map(\.rect), solids.map(\.rect))
        XCTAssertEqual(graph.neighbors, before)
        XCTAssertGreaterThan(placement.model(at: doorway).heightRange.upperBound, 1)
    }

    func testSpillContinuesPastBucketAndPlotPriorityIsOrderIndependent() throws {
        let open = CGRect(x: -60, y: -60, width: 120, height: 120)
        func plot(_ id: String, _ door: CGPoint, _ seed: UInt64, _ depth: Double) -> CityDistrictClusters.Plot {
            var bank = DurationBank()
            for axis in DurationBank.Axis.allCases { bank[axis].seed(LadderKit(axis).tau * expm1(depth)) }
            return .init(id: id, doorway: door, axes: bank, seed: seed)
        }
        func place(_ plots: [CityDistrictClusters.Plot]) -> [CityDistrictClusters.Placement] {
            CityDistrictClusters.place(plots, in: open, isClear: { _ in true }, clearance: { _, target in target })
        }
        let shallow = try XCTUnwrap(place([plot("a", .zero, 71, 8)]).first)
        let deepInput = plot("a", .zero, 71, 12)
        let deep = try XCTUnwrap(place([deepInput]).first)
        XCTAssertGreaterThan(deep.stamps.count, shallow.stamps.count)
        XCTAssertTrue(Set(shallow.stamps.map(\.cell)).isSubset(of: Set(deep.stamps.map(\.cell))))
        XCTAssertNotEqual(shallow.key, deep.key)
        let other = plot("b", CGPoint(x: 3, y: -1), 91, 12)
        let standalone = try XCTUnwrap(place([other]).first)
        let both = place([deepInput, other])
        XCTAssertEqual(both, place([other, deepInput]))
        let a = Set(both[0].stamps.map(\.cell)), b = Set(both[1].stamps.map(\.cell))
        let ac = Set(deep.stamps.map(\.cell)), bc = Set(standalone.stamps.map(\.cell)), shared = ac.intersection(bc)
        XCTAssertFalse(shared.isEmpty)
        XCTAssertTrue(a.isDisjoint(with: b))
        XCTAssertEqual(a.union(b), ac.union(bc))
        for c in shared {
            let aWins = SplitMix64.mix(c.seed ^ deepInput.seed) >= SplitMix64.mix(c.seed ^ other.seed)
            XCTAssertEqual(a.contains(c), aWins)
        }
    }

    func testBurnoutAndShantytownKeepGrowingAndUnwindToZero() {
        let area = CGRect(x: -64, y: -64, width: 128, height: 128)
        for axis in [DurationBank.Axis.burn, .jobless] {
            let ladder = LadderKit(axis)
            var age = DurationIntegrator(), lastCount = 0.0
            var previous = Set<CityDistrictClusters.Cell>()
            let seconds = [0, 600, 3_600, 21_600, 86_400, 259_200, 604_800].map(Double.init)
                          + [ladder.tau * expm1(10), ladder.tau * expm1(13)]
            for time in seconds + seconds.reversed().dropFirst() {
                let rising = time >= age.age
                age.seed(time)
                let amounts = axis == .burn ? CityDistrictRungs.burnout(age) : CityDistrictRungs.shantytown(age, members: 16)
                let count = amounts.reduce(0.0) { $0 + $1.count }
                var axes = DurationBank()
                axes[axis] = age
                let plan = CityDistrictClusters.place([.init(id: "test", doorway: .zero, axes: axes)], in: area,
                                                      isClear: { _ in true }, clearance: { _, target in target })[0]
                let cells = Set(plan.stamps.map(\.cell))
                if rising {
                    XCTAssertGreaterThanOrEqual(count, lastCount)
                    XCTAssertTrue(previous.isSubset(of: cells))
                } else {
                    XCTAssertLessThanOrEqual(count, lastCount)
                    XCTAssertTrue(cells.isSubset(of: previous))
                }
                if time == seconds.last {
                    XCTAssertGreaterThan(count, lastCount)
                    XCTAssertGreaterThan(cells.count, previous.count)
                }
                if time == 0 { XCTAssertTrue(amounts.isEmpty && cells.isEmpty) }
                (lastCount, previous) = (count, cells)
            }
        }
    }

    func testTriageFourHundredSeatsContinuePastLawnAndCloseCurb() throws {
        let site = CityHospitalSite.make(center: .zero, street: .init(dx: 0, dy: 1), hospital: 4,
            lots: [.init(x: 20, y: -4, width: 10, height: 8)], plaza: .init(x: 38, y: -4),
            frontageCurb: (from: .init(x: 5, y: 10), to: .init(x: 35, y: 10)))
        let chain = site.spill, end = (400 - 1) / CityTriageSpill.seatsPerCell
        let cells = (0...end).map(chain.cell)
        XCTAssertEqual(Set(cells.map(\.stage)), [.lawn, .parking, .plaza, .curb])
        XCTAssertEqual(cells.map(\.stage), cells.map(\.stage).sorted())
        XCTAssertEqual(cells.last?.stage, .curb)
        XCTAssertEqual(site.cell(end), chain.cell(end).center)
        XCTAssertEqual(chain.seat(399).cityDistance(chain.cell(end).center), 0.64, accuracy: 1e-8)
        let curb = chain.closures(throughCell: end)
        XCTAssertEqual(curb.count, end - chain.firstCurbCell + 1)
        XCTAssertEqual(curb.first?.key, "triage:4:\(chain.firstCurbCell)")
        XCTAssertEqual(curb.last?.key, "triage:4:\(end)")
        XCTAssertTrue(chain.closures(throughCell: chain.firstCurbCell - 1).isEmpty)
        for (a, b) in zip(curb, curb.dropFirst()) {
            XCTAssertEqual(a.rect.cityCenter.cityDistance(b.rect.cityCenter), 2, accuracy: 1e-8)
        }
        let last = try XCTUnwrap(curb.last?.rect)
        let revisions = WorldSpace.Closures(footprints: curb.map(\.rect))
        XCTAssertTrue(revisions.blocks(last.cityCenter, last.cityCenter))
        XCTAssertFalse(WorldSpace.Closures.empty.blocks(last.cityCenter, last.cityCenter))
        let navigation = WorldNavigation(survey: CityDioramaFixture.graph)
        XCTAssertTrue(navigation.update(revisions))
        XCTAssertFalse(navigation.update(revisions))
        let snapshot = navigation.graph
        XCTAssertFalse(snapshot.permits(last.cityCenter, last.cityCenter))
        XCTAssertTrue(navigation.update(.empty))
        XCTAssertTrue(navigation.graph.permits(last.cityCenter, last.cityCenter))
        XCTAssertFalse(snapshot.permits(last.cityCenter, last.cityCenter), "Reopening must not mutate a retained frame")
        XCTAssertEqual(chain.cell(100_000).center.y, last.midY)
        XCTAssertGreaterThan(chain.cell(100_000).center.x, last.midX)
    }

    func testPlacementAuditWhenEnabled() {
        guard ProcessInfo.processInfo.environment["CITY_PLACEMENT_AUDIT"] == "1" else { return }
        for world in worlds {
            print("placement-audit: \(world.name)")
            let director = CityWorldSimulation()
            director.reconcile(scape: world.scape, date: world.snapshot.generatedAt, reduceMotion: true,
                               observation: .init(snapshot: world.snapshot))
            let fantasy = director.fantasyLayout(scape: world.scape, staticPaths: world.paths)
            let frame = director.frame(scape: world.scape, staticPaths: world.paths, date: world.snapshot.generatedAt, band: .city, reduceMotion: true)
            XCTAssertEqual(CityRenderHarness.auditPlacement(scape: world.scape, staticPaths: world.paths,
                vehicles: frame.vehicles, fantasy: fantasy, carcosa: frame.fantasy.yellowKing, ruinTiers: frame.directives.ruinTiers), 0, world.name)
        }
    }

    func testMainlandFootLinksStayOpenThroughTheRenderedBanks() {
        for world in worlds {
            let graph = world.paths.pathGraph, edges = graph.neighbors
            var banks = WorldSpace.Statics()
            world.paths.terrain.registerBanks(in: &banks)
            let radius = CGFloat(Locomotion.Kind.civilian.trait.radius)
            for node in graph.nodes where node.deckOrd == 0 {
                for j in edges[node.id] where j > node.id && graph.nodes[j].deckOrd == 0 {
                    let end = graph.nodes[j].point
                    XCTAssertTrue(banks.isClear(segmentFrom: node.point, to: end, clearances: [.terrain: radius]),
                                  "\(world.name) bank cuts foot link \(node.id) → \(j)")
                }
            }
        }
    }

    func testCampSeatsAndLoopFitSixTents() throws {
        let paths = Self.colby.paths, city = Self.colby.scape, graph = paths.pathGraph
        let hub = try XCTUnwrap(graph.transitHub)
        var reached: Set<Int> = [hub], stack = [hub]
        while let id = stack.popLast() {
            for next in graph.neighbors[id] where !graph.isAir(id, next) && reached.insert(next).inserted { stack.append(next) }
        }
        // Capacity follows the host census; a full release of one crew per plot
        // must fit, without publishing every empty patch of grass as a campsite.
        XCTAssertEqual(CityCampgroundLayout.tents.count, 6)
        XCTAssertGreaterThanOrEqual(paths.campgrounds.count * 6, city.plots.count)
        XCTAssertLessThanOrEqual(paths.campgrounds.count, (max(2 * city.plots.count, LaborLedger.budget(city.hostRAM_MB)) + 11) / 12)
        XCTAssertEqual(graph.campLoops.count, paths.campgrounds.count)
        XCTAssertEqual(graph.campSeats.count, paths.campgrounds.count * 12)
        for (i, camp) in paths.campgrounds.enumerated() {
            XCTAssertTrue(paths.campgrounds.prefix(i).allSatisfy { $0.center.cityDistance(camp.center) >= 14 })
            let ids = graph.campSeats.dropFirst(i * 12).prefix(12)
            let seats = ids.map { graph.nodes[$0].point }
            XCTAssertEqual(seats.count, 12)
            XCTAssertTrue(ids.allSatisfy(reached.contains))
            XCTAssertTrue(seats.allSatisfy { $0.cityDistance(camp.center) < 4.5 && graph.isClear(point: $0) })
            XCTAssertTrue(seats.indices.allSatisfy { !seats.prefix($0).contains(seats[$0]) })
            for (slot, tent) in CityCampgroundLayout.tents.enumerated() {
                let padded = camp.worldRect(tent).cityInset(-CityCampgroundLayout.guyRopePadding)
                XCTAssertEqual(camp.worldRect(CityCampgroundLayout.ringTent(slot)), camp.worldRect(tent))
                XCTAssertFalse(seats.contains { padded.contains($0) })
            }
            let loop = try XCTUnwrap(graph.campLoops.dropFirst(i).first)
            XCTAssertGreaterThanOrEqual(loop.count, 12)
            XCTAssertEqual(Set(loop).count, loop.count)
            for j in loop.indices {
                let a = loop[j], b = loop[(j + 1) % loop.count], p = graph.nodes[a].point
                XCTAssertTrue(reached.contains(a))
                XCTAssertTrue((4.5..<5.5).contains(p.cityDistance(camp.center)))
                XCTAssertTrue(graph.neighbors[a].contains(b))
                XCTAssertTrue(graph.isClear(segmentFrom: p, to: graph.nodes[b].point))
            }
        }
    }

    func testCampTentsClearHearthAndGearAtEveryStampHeading() {
        typealias Layout = CityCampgroundLayout
        let gear = Layout.benches + [Layout.thermos, Layout.bedroll]
        for heading in 0..<16 {
            let camp = CitySceneStaticPaths.Campground(center: CGPoint(x: 35, y: 80),
                heading: CityVoxelStack.heading(angleStep: heading), seed: 0)
            XCTAssertEqual(camp.headingStep, heading)
            for (slot, tent) in Layout.tents.enumerated() {
                let padded = camp.worldRect(tent).cityInset(-Layout.guyRopePadding)
                let context = "heading \(heading) slot \(slot)"
                XCTAssertGreaterThanOrEqual(camp.tentHearthClearance(padded), Layout.hearthClearance, context)
                for (index, part) in gear.enumerated() {
                    XCTAssertFalse(padded.intersects(camp.worldRect(part)), "\(context) gear \(index)")
                }
                for (other, site) in Layout.tents.enumerated() where other != slot {
                    XCTAssertFalse(padded.intersects(camp.worldRect(site).cityInset(-Layout.guyRopePadding)), "\(context) tent \(other)")
                    let bedroll = Layout.Part(center: site.center, half: Layout.bedroll.half, height: Layout.bedroll.height)
                    XCTAssertFalse(padded.intersects(camp.worldRect(bedroll)), "\(context) bedroll \(other)")
                }
            }
        }
    }

    private func settledVehicles(in world: World) -> CityVehicleFrame {
        let director = CityWorldSimulation()
        let date = world.snapshot.generatedAt
        var snapshot = world.snapshot
        // Exercise real bay limits with more measured visitors than a curb can hold.
        let day = AllocationHistory.Window(status: .complete, coveredSeconds: 86_400, jobs: 80, users: 80, starts: 80)
        let week = AllocationHistory.Window(status: .partial, coveredSeconds: 86_400)
        for i in snapshot.nodes.indices {
            snapshot.nodes[i].allocationHistory = .init(resource: .gpu, asOf: date, coveredFrom: date - 86_400,
                lastAllocStartAt: nil, lastAllocEndAt: nil, day: day, week: week)
        }
        let scape = world.scape.updatingActivity(from: snapshot)
        director.reconcile(scape: scape, date: date, reduceMotion: true, observation: .init(snapshot: snapshot))
        return director.frame(scape: scape, staticPaths: world.paths, date: date, band: .city, reduceMotion: true).vehicles
    }

    private func asphalt(_ world: World, includingParking: Bool = true) -> [CGRect] {
        let tags: Set<WorldSpace.Statics.Tag> = includingParking ? [.road, .avenue, .parkingLot, .parkingDriveway] : [.road, .avenue]
        return world.paths.occupancy.footprints.filter { tags.contains($0.tag) }.map(\.rect)
    }

    private func slabs(_ scape: CityScape) -> [(rect: CGRect, civic: Bool)] {
        scape.plots.map { (CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.d), $0.isCivic) }
    }

    func testNoPropFootprintTouchesRoadOrParkingAsphalt() {
        for world in worlds {
            let roads = asphalt(world)
            XCTAssertGreaterThan(world.paths.placement.props.count, 20, world.name)
            for prop in world.paths.placement.props {
                let rect = prop.rotatedFootprintRect
                XCTAssertFalse(roads.contains { $0.intersects(rect) }, "\(world.name) \(prop.kind) at \(rect) touches asphalt")
            }
        }
    }

    func testEveryPropStandsWhollyOnOneSurface() {
        for world in worlds {
            let slabs = slabs(world.scape)
            var onSlab = 0, onGround = 0
            for prop in world.paths.placement.props {
                let rect = prop.rotatedFootprintRect
                if let slab = slabs.first(where: { $0.rect.contains(rect) }) {
                    XCTAssertFalse(slab.civic, "\(world.name) \(prop.kind) at \(rect) stands on a civic island")
                    XCTAssertEqual(prop.z, CityPlacementResolver.slabZ, "\(world.name) \(prop.kind) at \(rect) floats off its slab")
                    XCTAssertTrue(
                        slab.rect.insetBy(dx: CityPlacementResolver.slabEdgeInset, dy: CityPlacementResolver.slabEdgeInset).contains(rect),
                        "\(world.name) \(prop.kind) at \(rect) hugs the podium wall"
                    )
                    onSlab += 1
                } else {
                    XCTAssertFalse(slabs.contains { $0.rect.intersects(rect) }, "\(world.name) \(prop.kind) at \(rect) straddles a podium wall")
                    XCTAssertEqual(prop.z, 0, "\(world.name) \(prop.kind) at \(rect) hovers over open ground")
                    onGround += 1
                }
            }
            XCTAssertGreaterThan(onSlab, 0, world.name)
            if world.name == "demo" { XCTAssertGreaterThan(onGround, 0, world.name) }
        }
    }

    func testNoNavNodeStandsInsideAnyPropFootprint() {
        for world in worlds {
            let props = world.paths.placement.props
            XCTAssertTrue(props.contains { if case .planter = $0.kind { $0.z > 0 } else { false } }, world.name)
            for node in world.graph.nodes {
                let point = CGPoint(x: node.x, y: node.y)
                for prop in props where prop.rotatedFootprintRect.contains(point) {
                    XCTFail("\(world.name) nav node \(node.id) \(node.kind) inside \(prop.kind) at \(prop.rotatedFootprintRect)")
                }
            }
        }
    }

    func testLampFootsClearStreetsAndPodiumWalls() {
        let foot = CityVoxelProps.lantern(emission: 0).groundFootHalfExtent
        for world in worlds {
            let roads = asphalt(world, includingParking: false)
            XCTAssertFalse(world.scape.lamps.isEmpty)
            let slabs = slabs(world.scape)
            for lamp in world.scape.lamps {
                let rect = CGRect(x: lamp.0 - foot, y: lamp.1 - foot, width: foot * 2, height: foot * 2)
                let surface = world.scape.worldLayout.surface(for: rect)
                XCTAssertTrue(surface == .activeSidewalk || surface == .activePlaza,
                              "Street lamp outside a sidewalk or plaza at \(lamp)")
                XCTAssertFalse(world.paths.canyon?.rim.intersects(rect) == true)
                XCTAssertFalse(roads.contains { $0.intersects(rect) }, "\(world.name) lamp at \(lamp) stands in asphalt")
                XCTAssertFalse(slabs.contains { $0.rect.intersects(rect) }, "\(world.name) lamp at \(lamp) straddles a podium")
            }
        }
    }

    func testRiverTrafficChannelClearsIslandSweeps() {
        let channel = WorldSpace.Statics.Polygon(points: CityScape.riverPolygon().map(CGPoint.init(city:)), tag: .river)
        let ferry = CityScale.Watercraft.ferry, reach = hypot(ferry.length, ferry.width) / 2
        for world in worlds {
            for plot in world.scape.plots where plot.isCivic {
                let pad = LandingSite(plot: plot).sweptFootprint
                XCTAssertFalse(channel.intersects(rect: pad.cityInset(-reach)), "\(world.name) \(plot.id)")
            }
        }
    }

    func testEveryCPUQueueSlotClearsAllIslandSweeps() throws {
        let world = Self.colby, canyon = try XCTUnwrap(world.paths.canyon), owner = ClusterIdentity(clusterUsername: "owner")
        var snapshot = world.snapshot, front = 0
        snapshot.pending = []
        for plot in world.scape.plots where plot.isCivic && plot.node.acceptsAllocations && !plot.node.plannedMaintenance {
            let pad = try XCTUnwrap(canyon.landingSites[plot.id]).sweptFootprint
            snapshot.cpuPending = (0..<12).map { .init(id: "q\($0)", user: "owner", name: "fixture", reason: "Resources",
                                                       limitSeconds: nil, reqNodes: [plot.node.name]) }
            let ledger = QueueLedger(snapshot: snapshot, scape: world.scape, date: snapshot.generatedAt)
            let boats = ledger.moorings(canyon: canyon, time: 0, identity: owner)
            XCTAssertEqual(ledger.cpu.count, 12)
            XCTAssertGreaterThanOrEqual(ledger.stagingDepth(plot.id), 4)
            XCTAssertEqual(boats.map(\.entry.position), [0, 1, 2], plot.id)
            for (index, boat) in boats.enumerated() {
                let hull = boat.hull, point = boat.foot.cityFoot, label = "\(plot.id) slot \(index)"
                XCTAssertEqual(boat.entry.primaryPlotID, plot.id)
                XCTAssertEqual(hull.width, CityScale.Watercraft.rowboat.length, accuracy: 0.0001)
                XCTAssertEqual(hull.height, CityScale.Watercraft.rowboat.width, accuracy: 0.0001)
                XCTAssertFalse(canyon.landingSites.values.contains { hull.intersects($0.sweptFootprint) }, label)
                XCTAssertFalse(boats.prefix(index).contains { hull.intersects($0.hull) }, label)
                if abs(boat.foot.z - CanyonTerrain.waterZ) < 0.06 {
                    front += 1
                    XCTAssertEqual(point.y, pad.maxY + 1.6, accuracy: 0.0001, label)
                    XCTAssertTrue((pad.minX + 2...pad.maxX - 2).contains(point.x), label)
                    XCTAssertTrue(hull.cityCorners.allSatisfy { canyon.waterSurface(at: $0) != nil }, label)
                } else {
                    XCTAssertEqual(boat.foot.z, CityWaterline.surfaceZ, accuracy: 0.06, label)
                    XCTAssertFalse(CityBridge.deck.intersects(hull), label)
                    for p in hull.cityCorners {
                        let projected = IsoProjection.project(p.x, p.y, CityWaterline.surfaceZ)
                        XCTAssertTrue(CityShoreline.wetSurface.contains(projected, eoFill: true), label)
                    }
                }
            }
        }
        XCTAssertGreaterThan(front, 0)
        snapshot.cpuPending = [.init(id: "unplaced", user: "owner", name: "fixture", reason: "Resources",
                                     limitSeconds: nil, reqNodes: ["outside-atlas"])]
        let fallback = QueueLedger(snapshot: snapshot, scape: world.scape, date: snapshot.generatedAt)
        let boat = try XCTUnwrap(fallback.moorings(canyon: canyon, time: 0, identity: owner).first)
        XCTAssertNil(boat.entry.primaryPlotID)
        XCTAssertEqual(boat.foot.z, CityWaterline.surfaceZ, accuracy: 0.06)
        XCTAssertFalse(canyon.landingSites.values.contains { boat.hull.intersects($0.sweptFootprint) })
    }

    func testEveryParkedCarFitsAStreetLevelStallOrBay() throws {
        for world in worlds {
            let plan = world.paths.placement
            let registered = world.paths.occupancy.footprints.filter { $0.tag == .parkedCar }.map(\.rect)
            let slabs = slabs(world.scape).map(\.rect)
            let lots = world.scape.parkingLots
            let bays = world.scape.parkingBays
            let commute = plan.commuteSpots.values.flatMap { $0 }
            let reserved = commute + Array(plan.fleetSpots.values)
            XCTAssertFalse(commute.isEmpty, world.name)
            let footprints = reserved.map(\.footprint)
            XCTAssertEqual(registered.count, footprints.count, "Only physical parking reservations belong in occupancy")
            for (index, footprint) in footprints.enumerated() {
                XCTAssertTrue(registered.contains(footprint), "\(world.name) unregistered \(footprint)")
                XCTAssertFalse(slabs.contains { $0.intersects(footprint) }, "\(world.name) \(footprint) clips a slab")
                XCTAssertFalse(footprints.dropFirst(index + 1).contains { $0.intersects(footprint) },
                               "\(world.name) overlapping parking placements at \(footprint)")
            }
            for spot in reserved {
                XCTAssertEqual(spot.surfaceZ, 0, world.name)
                switch spot.target {
                case let .lot(id, index):
                    let lot = try XCTUnwrap(lots.first { $0.id == id })
                    guard lot.stalls.indices.contains(index) else {
                        XCTFail("\(id) has no stall \(index)")
                        continue
                    }
                    let stall = lot.stalls[index]
                    XCTAssertEqual(spot.center, stall.center)
                    XCTAssertEqual(spot.heading, stall.heading)
                    XCTAssertTrue(stall.rect.contains(spot.footprint))
                case .bay:
                    XCTAssertTrue(bays.contains(spot), "\(world.name) commute target is not a street bay")
                }
            }

            let vehicleFrame = settledVehicles(in: world)
            let settled = vehicleFrame.commuteByPlotID
            XCTAssertTrue(settled.values.joined().contains { $0.id.hasPrefix("visitor-") }, "\(world.name) never showed a visitor")
            for (plotID, cars) in settled {
                for car in cars {
                    XCTAssertTrue(car.parked, car.id)
                    XCTAssertEqual(car.surfaceZ, 0, car.id)
                    XCTAssertEqual(CityVoxelVehicles.depthBox(for: car).minZ, 0, car.id)
                    let asset = try XCTUnwrap(vehicleFrame.assets[car.id])
                    let assigned = try XCTUnwrap(asset.spot)
                    XCTAssertEqual(asset.plotID, plotID)
                    XCTAssertEqual(asset.phase, .parked)
                    XCTAssertTrue(reserved.contains(assigned), "\(car.id) not in the physical parking inventory")
                    XCTAssertEqual(assigned.center, car.worldPosition)
                    XCTAssertEqual(assigned.heading, car.voxelHeading.direction)
                    XCTAssertTrue(assigned.footprint.contains(car.groundFootprint))
                }
            }
        }
    }

    func testActivitiesAndPlazasStandWhollyOnOneSurface() {
        for world in worlds {
            let roads = asphalt(world)
            let slabs = slabs(world.scape)
            for (plotID, scene) in world.paths.placement.activities {
                let rect = scene.footprint
                XCTAssertFalse(roads.contains { $0.intersects(rect) }, "\(world.name) \(plotID) activity on asphalt")
                if scene.z > 0 {
                    XCTAssertTrue(slabs.contains { !$0.civic && $0.rect.contains(rect) }, "\(world.name) \(plotID) plaza activity off its slab")
                } else {
                    XCTAssertFalse(slabs.contains { $0.rect.intersects(rect) }, "\(world.name) \(plotID) meadow activity on a podium wall")
                }
            }
            for plaza in world.scape.plazas {
                let rect = CGRect(x: plaza.x - CityPlaza.fountainRadius, y: plaza.y - CityPlaza.fountainRadius,
                                  width: CityPlaza.fountainRadius * 2, height: CityPlaza.fountainRadius * 2)
                XCTAssertFalse(roads.contains { $0.intersects(rect) }, "\(world.name) plaza fountain at \(plaza.x),\(plaza.y) on asphalt")
                XCTAssertTrue(slabs.contains { !$0.civic && $0.rect.contains(rect) } || !slabs.contains { $0.rect.intersects(rect) },
                              "\(world.name) plaza fountain at \(plaza.x),\(plaza.y) straddles a podium wall")
            }
        }
    }

}

@MainActor
final class CanyonTerrainTests: XCTestCase {
    private let date = Date(timeIntervalSinceReferenceDate: 700_000_000)

    func testRAMResizesAltitudeButNotFootprintOrTetherCapacity() throws {
        func snapshot(_ allocated: Int) -> ClusterSnapshot {
            let node = ClusterNode(name: "c1", gres: [], state: "MIXED", status: .partial, stateLabel: "Mixed", jobs: [],
                                   cpu: .init(total: 64, allocated: 32), memoryMB: .init(total: 524_288, allocated: allocated), kind: .cpu)
            return .init(generatedAt: date, nodes: [], pending: [], cpuNodes: [node])
        }
        let idle = CityScape.build(snapshot: snapshot(0)), half = idle.updatingActivity(from: snapshot(262_144))
        let p = try XCTUnwrap(idle.plots.first), q = try XCTUnwrap(half.plots.first), site = LandingSite(plot: p)
        XCTAssertEqual(p.footprint, q.footprint)
        XCTAssertEqual(p.civicCrystalCount, q.civicCrystalCount)
        XCTAssertGreaterThan(site.pose(for: p, ruin: nil).deckZ, site.restingDeckZ)
        XCTAssertGreaterThan(site.pose(for: q, ruin: nil).deckZ, site.pose(for: p, ruin: nil).deckZ)
        XCTAssertLessThan(site.pose(for: q, ruin: nil).deckZ, site.activeDeckZ)
    }

    func testEveryCivicWingHasAClearVoxelEvenWithFacadeKits() {
        for type in CivicArchetype.allCases {
            let look = CityVoxelCivic.Look(state: .free, entrance: .open)
            for word in [AccretionWord.zero, AccretionWord(rawValue: .max)] {
                var volumes = type.halls.indices.map { wing in
                    CityVoxelCivic.hall(type, look: look, courtyardWing: wing, accretion: word)
                        .worldBox(at: CityVoxelCivic.hallPivot(type)).footprint }
                volumes.append(CityVoxelCivic.silo(type, look: look).worldBox(at: CityVoxelCivic.siloPivot(type)).footprint)
                for i in volumes.indices { for j in 0..<i {
                    let a = volumes[i], b = volumes[j]
                    let gap = max(a.minX-b.maxX, b.minX-a.maxX, a.minY-b.maxY, b.minY-a.maxY)
                    XCTAssertGreaterThanOrEqual(gap, CityScale.world(1) - 1e-8, "\(type) \(i) / \(j): \(a), \(b)") } }
            }
        }
    }
    func testProbedHallFootprintsShareDeckClearancesAndInvalidateTheNeutralPlan() throws {
        func site(_ cores: Int, _ memory: Int) -> ClusterNode {
            var node = ClusterNode(name: "cpu-\(cores)", gres: [], state: "IDLE", status: .idle, stateLabel: "Idle",
                                   jobs: [], cpu: .init(total: cores, allocated: 0), memoryMB: .init(total: memory, allocated: 0), kind: .cpu)
            node.cpuHardware = .init(vendor: "GenuineIntel", model: "Xeon", classLabel: "Xeon", microarchitecture: "",
                                     physicalCores: cores, isa: [])
            return node
        }
        let unreported = ClusterNode(name: "unreported", gres: [], state: "DOWN", status: .drain,
                                     stateLabel: "Down", jobs: [], kind: .cpu)
        let nodes = [site(8, 60_000), site(32, 125_000), site(28, 510_000), site(112, 185_000), unreported]
        var snapshot = ClusterSnapshot(generatedAt: .distantPast, nodes: [], pending: [], cpuNodes: nodes)
        let scape = CityScape.build(snapshot: snapshot), signature = CityScape.geometrySignature(of: snapshot)
        func width(_ cores: Int) throws -> CGFloat {
            let plot = try XCTUnwrap(scape.plots.first { $0.facts.cpu?.total == cores })
            let masses = CityVoxelCivic.massFootprints(plot.civicArchetype)
            XCTAssertTrue(CityVoxelCivic.placementViolations(for: plot).isEmpty)
            for rect in masses {
                let footprint = rect.offsetBy(dx: plot.x, dy: plot.y)
                XCTAssertTrue(plot.footprint.contains(footprint))
                XCTAssertFalse(footprint.contains(CivicArchetype.shuttleLanding(on: plot.footprint)))
            }
            return try XCTUnwrap(masses.first).width
        }
        let smallest = try XCTUnwrap(scape.plots.first { $0.node.name == unreported.name })
        XCTAssertTrue(CityVoxelCivic.placementViolations(for: smallest).isEmpty)
        XCTAssertLessThan(try width(8), try width(32))
        XCTAssertGreaterThan(try width(112), try width(28))
        snapshot.cpuNodes[3].cpuHardware = nil
        XCTAssertNotEqual(signature, CityScape.geometrySignature(of: snapshot))
    }

    func testAllColbyLandingsRemainClearThroughBothExtremes() throws {
        let scape = CityScape.build(snapshot: CityScenario.fixture(.colby, date: date))
        let paths = CitySceneStaticPaths(scape: scape)
        let terrain = try XCTUnwrap(paths.canyon)
        let sites = scape.plots.filter(\.isCivic)
        XCTAssertEqual(sites.count, 21)
        XCTAssertEqual(CanyonTerrain.auditPlacement(plots: sites, terrain: terrain), 0)
        XCTAssertGreaterThan(CanyonTerrain.auditPlacement(plots: sites, terrain: nil), 0)
        let clipped = CanyonTerrain(rim: terrain.rim.insetBy(dx: terrain.rim.width / 4, dy: 0), plots: sites)
        XCTAssertGreaterThan(CanyonTerrain.auditPlacement(plots: sites, terrain: clipped), 0)
        XCTAssertGreaterThan(Set(terrain.landingSites.values.map(\.restingDeckZ)).count, 1)
        let poses = CanyonTerrain.sitePoses(plots: scape.plots, ruinTiers: [:], terrain: terrain)
        XCTAssertEqual(poses.count, sites.count)
        for plot in sites {
            let pose = try XCTUnwrap(poses[plot.id])
            let site = try XCTUnwrap(terrain.landingSites[plot.id])
            let online = plot.mode != .closed && plot.mode != .unknown
            let busy = (plot.facts.cpuFraction ?? 0) > 0 || (plot.facts.ramFraction ?? 0) > 0 || plot.facts.jobs.contains(where: \.holdsAllocation)
            XCTAssertEqual(pose.powered, online && busy, plot.id)
            let idle = site.pose(powered: false), active = site.pose(powered: true)
            XCTAssertTrue((idle.deckZ...active.deckZ).contains(pose.deckZ))
            let contact = try XCTUnwrap(terrain.bedrockZ(at: site.contactPoint))
            XCTAssertEqual(paths.terrain.elevation(site.contactPoint.x, site.contactPoint.y), CanyonTerrain.waterZ, accuracy: 0.0001)
            XCTAssertEqual(idle.undersideZ, contact, accuracy: 0.0001)
            XCTAssertLessThan(contact, CanyonTerrain.waterZ)
            XCTAssertGreaterThan(idle.deckZ, CanyonTerrain.waterZ)
            XCTAssertTrue((CGFloat(1)...2).contains(idle.deckZ - contact), "settled sites crush to a shallow talus skirt")
            XCTAssertLessThan(idle.deckZ, 0)
            XCTAssertGreaterThan(active.deckZ, 0)
            XCTAssertGreaterThan(active.undersideZ, contact)
            XCTAssertEqual(terrain.waterSurface(at: site.contactPoint), CanyonTerrain.waterZ)
            let anchor = site.powerAnchor
            XCTAssertEqual(terrain.bedrockZ(at: CGPoint(x: anchor.x, y: anchor.y)), anchor.z)
            XCTAssertEqual(active.tetherSocket.z - idle.tetherSocket.z, active.deckZ - idle.deckZ, accuracy: 0.0001)
            for other in sites where other.id != plot.id {
                XCTAssertFalse(site.sweptFootprint.intersects(try XCTUnwrap(terrain.landingSites[other.id]).sweptFootprint))
            }
            XCTAssertNil(idle.waterfall)
            if plot.civicArchetype.isAssembly {
                let fall = try XCTUnwrap(active.waterfall)
                let surface = try XCTUnwrap(terrain.waterSurface(at: CGPoint(x: fall.impact.x, y: fall.impact.y)))
                XCTAssertEqual(fall.impact.z, surface)
                XCTAssertEqual(paths.terrain.elevation(fall.impact.x, fall.impact.y), surface)
                XCTAssertEqual(fall.lip.z, active.deckZ)
                let density = CityScale.density(CityScale.islandScale)
                let reach = CGFloat(CityVoxelProps.islandSpillHalfWidth(depth: Int((plot.d * density).rounded()))) / density
                for offset in [-reach, reach] {
                    let splash = CGPoint(x: fall.impact.x + 0.27, y: fall.impact.y + offset)
                    XCTAssertEqual(terrain.waterSurface(at: splash), surface, "\(plot.id) spill sheet should land on water")
                }
            } else { XCTAssertNil(active.waterfall) }
        }
    }

    func testWaterfallGeometryStopsOnWaterAndNeverRunsOnFailedAssembly() throws {
        let snapshot = CityScenario.fixture(.colby, date: date)
        let scape = CityScape.build(snapshot: snapshot)
        let plot = try XCTUnwrap(scape.plots.first { $0.isCivic && $0.civicArchetype == .assembly && $0.mode == .lit })
        let site = LandingSite(plot: plot)
        let pose = site.pose(for: plot, ruin: nil)
        let fall = try XCTUnwrap(pose.waterfall)
        let density = CityScale.density(CityScale.islandScale)
        let span = CityVoxelProps.islandSpillHalfWidth(depth: Int((plot.d * density).rounded()))
        for phase in 0..<4 {
            let water = CityVoxelProps.islandWaterfall(halfWidth: span, drop: fall.dropTexels, phase: phase)
            XCTAssertEqual(pose.deckZ + CGFloat(water.heightRange.lowerBound) / density,
                           CanyonTerrain.waterZ, accuracy: 0.5 / density + 0.0001)
        }
        for tier in [RuinTier.quarantined, .abandoned, .collapsed] {
            let failed = try XCTUnwrap(CanyonTerrain.sitePoses(plots: [plot], ruinTiers: [plot.id: tier])[plot.id])
            XCTAssertFalse(failed.powered)
            XCTAssertNil(failed.waterfall)
            XCTAssertEqual(failed.undersideZ, site.bedrockContactZ, accuracy: 0.1)
        }
        let reclaimed = try XCTUnwrap(CanyonTerrain.sitePoses(plots: [plot], ruinTiers: [:], reclaimed: [plot.id])[plot.id])
        XCTAssertEqual(reclaimed, site.pose(powered: false))
        XCTAssertLessThan(reclaimed.deckZ, 0)
        XCTAssertNil(reclaimed.waterfall)
    }

    func testCanyonWaterIsContinuousBelowTheRimTerraces() throws {
        let scape = CityScape.build(snapshot: CityScenario.fixture(.colby, date: date))
        let paths = CitySceneStaticPaths(scape: scape)
        let canyon = try XCTUnwrap(paths.canyon)
        let interior = canyon.rim.insetBy(dx: 9, dy: 9)
        XCTAssertFalse(interior.isEmpty)
        var terraces = Set<CGFloat>()
        for y in stride(from: canyon.rim.minY + 2, to: canyon.rim.maxY - 2, by: 1.5) {
            for x in stride(from: canyon.rim.minX + 2, to: canyon.rim.maxX - 2, by: 0.5) {
                let point = CGPoint(x: x, y: y)
                if interior.contains(point) {
                    XCTAssertEqual(canyon.waterSurface(at: point), CanyonTerrain.waterZ, "\(point)")
                    XCTAssertEqual(paths.terrain.elevation(x, y), CanyonTerrain.waterZ, "\(point)")
                } else if let bed = canyon.bedrockZ(at: point) {
                    if bed > CanyonTerrain.waterZ { terraces.insert(bed) }
                    XCTAssertEqual(paths.terrain.elevation(x, y), max(bed, CanyonTerrain.waterZ), "\(point)")
                }
            }
        }
        XCTAssertGreaterThan(terraces.count, 8)
        XCTAssertFalse(canyon.paint.water.isEmpty)
    }

    func testSlopedSpanCannotCutAcrossVehiclesOrPeopleOnItsLowerEnd() {
        let bridge = CityBridge.deck, y = bridge.minY + bridge.height / 6
        let through = CityWorldBox(x: bridge.minX, y: y - 1, w: bridge.width, d: 3, z0: -5, z1: -1)
        let span = CityWorldBox(x: bridge.minX, y: y, w: bridge.width, d: 6,
                                z0: -0.5, z1: CityBridge.shared.surfaceZ(alongY: y + 6))
        let wheels = CityBridge.shared.surfaceZ(alongY: y)
        var deck = CitySceneEntity(box: span)
        deck.bridge = .deck
        for radius: CGFloat in [0.3, 1.1] {
            var rider = CitySceneEntity(box: .around(x: bridge.midX, y: y, radius: radius, z0: wheels, z1: wheels + 1.4))
            rider.bridge = .rider
            var scene = CityDepthScene<String>()
            scene.add(rider, payload: "passenger")
            scene.add(deck, payload: "deck")
            scene.add(CitySceneEntity(box: through), payload: "underpass")
            XCTAssertEqual(scene.paintOrder().map { scene.items[$0].payload }, ["underpass", "deck", "passenger"])
        }
    }

    func testFramePoseControlsIslandHitsOccupantsAndEmitters() throws {
        let scape = CityScape.build(snapshot: CityScenario.fixture(.civic, date: date))
        let paths = CitySceneStaticPaths(scape: scape)
        let world = CityWorldSimulation()
        world.reconcile(scape: scape, date: date, reduceMotion: true)
        let frame = world.frame(scape: scape, staticPaths: paths, date: date, band: .street, reduceMotion: true)
        let sample = CityPalette.sample(t: 0.94)
        var renderer = CityRenderer(scape: scape, staticPaths: paths, reduceMotion: true)
        renderer.sitePoses = frame.sitePoses
        renderer.buildingPlans = frame.buildingPlans
        let field = CityVoxelFrame(sample: sample, frame: frame, time: 0, flash: 0, cameraScale: 1, interacting: false)
        let camera = CityCamera(scale: 1, translation: CGSize(width: 5000, height: 5000))
        let plan = CityRenderPlan(scape: scape, staticPaths: paths, camera: camera, size: CGSize(width: 10000, height: 10000), band: .street)
        renderer.voxelFrame = field
        renderer.gatherCivicLights(into: field, plan: plan)
        world.interruptObservations()
        let stale = world.frame(scape: scape, staticPaths: paths, date: date + 1, band: .street, reduceMotion: true)
        XCTAssertTrue(stale.directives.shroud)
        let fog = CityVoxelFrame(sample: sample, frame: stale, time: 0, flash: 0, cameraScale: 1, interacting: false)
        renderer.gatherCivicLights(into: fog, plan: plan)
        func hasSpring(_ lights: CityVoxelFrame, _ anchor: CityWorldAnchor) -> Bool {
            let point = IsoProjection.project(anchor.x, anchor.y, CanyonTerrain.waterZ)
            guard let query = lights.lightQuery(at: point, surfaceZ: CanyonTerrain.waterZ, around: nil) else { return false }
            return lights.lights(query, extent: 1.8, zRange: 0...0).contains {
                let rgb = $0.color
                return (rgb >> 8 & 255) > (rgb & 255) && (rgb & 255) > (rgb >> 16)
            }
        }
        for plot in scape.plots where plot.isCivic {
            let pose = try XCTUnwrap(frame.sitePoses[plot.id])
            var queue = CityLiveQueue()
            renderer.enqueueVoxelCivicPlot(queue: &queue, plot: plot, sample: sample, caster: renderer.shadowPainter(field.lighting),
                                          wind: .init(beat: 0, speed: 1),
                                          cpuLoad: plot.facts.cpuFraction ?? 0, visible: .infinite, clearCourt: false, hitSink: CitySceneHitSink())
            let islandID = "island.\(plot.id)"
            let pieces = queue.entities
            let base = try XCTUnwrap(pieces.first { $0.id == islandID })
            XCTAssertEqual(base.box, pose.islandBox)
            XCTAssertEqual(base.hitTarget, .civicIsland(plot.id))
            let walls = pieces.filter { $0.id.hasPrefix("ruin.\(plot.id).") && $0.id.contains(".wall.") }
            if pose.wreck < 0.5 {
                XCTAssertTrue(pieces.contains { $0.id == "\(islandID).silo" })
                XCTAssertTrue(pieces.contains { $0.id.hasPrefix("\(islandID).hall.") })
                XCTAssertTrue(walls.isEmpty)
            } else {
                XCTAssertEqual(walls.count, 5 * (1 + plot.civicArchetype.halls.count))
                XCTAssertTrue(walls.allSatisfy { $0.box.maxZ - pose.deckZ < plot.civicArchetype.maxHeight })
            }
            for part in pieces where part.id.hasPrefix("\(islandID).hall.") || part.id == "\(islandID).silo" || part.id.contains(".wall.") {
                XCTAssertEqual(part.box.minZ, pose.deckZ, accuracy: 0.0001)
            }
            if pose.wreck >= 0.5 {
                XCTAssertFalse(pieces.contains { $0.id.hasPrefix("\(islandID).tree.") || $0.id == "\(islandID).rack" })
            }
            XCTAssertEqual(hasSpring(field, pose.site.powerAnchor), pose.powered, plot.id)
            XCTAssertFalse(hasSpring(fog, pose.site.powerAnchor), plot.id)
        }
    }
}
