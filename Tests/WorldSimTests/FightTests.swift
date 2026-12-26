import XCTest
import simd
import VoxelEngine
@testable import WorldSim

/// A piece of open land with the walls a test puts there. Edits the fight asks for reach the bricks after the step, as in the app.
final class Arena {
    let box = BoxWorld(open: true), w: CrowdWorld
    var c: Columns { w.store.columns }
    var life: Life { w.life }
    private(set) var cuts: [Edit] = [], shots = 0
    init(threads: Int = 1, seed: UInt64 = 41, capacity: Int = 4000, _ walls: (BoxWorld) -> Void = { _ in }) {
        walls(box)
        w = CrowdWorld(solids: box, low: BoxWorld.low, high: BoxWorld.high, streets: [[4, 4, 0]], seed: seed, capacity: capacity, threads: threads)
    }
    func step(_ n: Int = 1, _ cues: [Cue] = [], each: () -> Void = {}) {
        for k in 0..<n {
            w.step(SimInput(truth: Truth(), cues: k == 0 ? cues : []))
            for case let .edit(id, e) in w.events { box.apply(e, to: id); cuts.append(e) }
            for case .shot in w.events { shots += 1 }
            each()
        }
    }
    /// A body exactly here.
    @discardableResult func put(_ kind: BodyKind, _ x: Float, _ y: Float, side: UInt8 = 0) -> Int {
        let i = Int(w.store.spawn(kind, at: [x, y], height: 0)!.index)
        if side != 0 { life.greet(w.frame, i); life.minds[i].side = side }
        // Whole, so that a test may say itself what is missing.
        if kind == .zombie { life.greet(w.frame, i); life.minds[i].marks = 0 }
        return i
    }
    func shoot(from: SIMD3<Float>, at: SIMD3<Float>, side: UInt8 = 0) {
        let v = simd_normalize(at - from) * Arm.speed
        life.rounds[life.roundCount] = Round(x: from.x, y: from.y, z: from.z, vx: v.x, vy: v.y, vz: v.z, owner: 3999, generation: 9, force: 1, life: 14, damage: 100, side: side, fresh: 1)
        life.roundCount += 1
    }
    func rows(_ which: (Int) -> Bool) -> [Int] { (0..<w.store.rows).filter { c.flags[$0].contains(.alive) && which($0) } }
    func standing(_ kinds: BodyKind...) -> [Int] { rows { kinds.contains(c.kind[$0]) && c.posture[$0] != .dead } }
    /// Living bodies whose waist is inside something, or who stand in a wall.
    func inside() -> Int {
        rows { i in Life.isPerson(c.kind[i]) && box.isSolid([c.place[i].x, c.place[i].y, c.height[i] + 0.3]) }.count
    }
}

final class WeaponTests: XCTestCase {
    func testAStoneWallStopsEveryRoundUntilItIsHoled() {
        let a = Arena { $0.place(low: [60, 40, -1], high: [60.6, 60, 3], material: .stone, instance: 1) }
        let z = a.put(.zombie, 61.4, 50); a.step()
        for _ in 0..<60 {
            a.shoot(from: [58, a.c.place[z].y, 0.4], at: [61.4, a.c.place[z].y, 0.4]); a.step()
            for case let .shot(_, to, hit) in a.w.events { XCTAssertFalse(hit); XCTAssertLessThan(to.x, 60.01) }
        }
        XCTAssertEqual(a.c.health[z], 255); XCTAssertEqual(a.life.roundCount, 0)
        a.box.apply(.box(low: [59, 40, 0.1], high: [61, 60, 0.9], char: false), to: 1); a.step()
        let p = a.c.place[z]; a.shoot(from: [58, p.y, 0.56], at: [p.x, p.y, 0.56]); a.step(3)
        XCTAssertEqual(a.c.posture[z], .dead, "a round through the hole and the head")
    }

    /// A car and a window keep those who ride it or hang in it, also when an arm comes off.
    func testALostArmDoesNotTakeAnybodyOffACarOrOutOfAWindow() {
        let a = Arena(); let all = (0..<40).map { a.put(.zombie, 50 + Float($0 % 8) * 2, 40 + Float($0 / 8) * 2) }; a.step(); let f = a.w.frame; var lost = 0
        for (n, z) in all.enumerated() { let act: Act = n % 2 == 0 ? .mount : .hauled, face = f.facing(z), p = a.c.place[z] + SIMD2(-face.y, face.x) * 0.12
            a.life.minds[z].act = act; a.life.minds[z].marks = 0
            a.life.pierce(f, a.w, z, 100, at: [p.x, p.y, a.c.height[z] + 0.37], SIMD3(face.x, face.y, 0) * 40)
            guard a.c.posture[z] != .dead else { continue }
            if a.life.minds[z].marks != 0 { lost += 1 }; XCTAssertEqual(a.life.minds[z].act, act) }
        XCTAssertGreaterThan(lost, 5)
    }

    func testARoundHitsTheFirstBodyInItsWay() {
        let a = Arena(), near = a.put(.zombie, 52, 50), far = a.put(.zombie, 53, 50); a.step()
        a.shoot(from: [51, a.c.place[near].y, 0.4], at: [a.c.place[near].x, a.c.place[near].y, 0.4]); a.step()
        XCTAssertEqual(a.c.health[near], 255 - UInt8(100 * Life.trunk)); XCTAssertEqual(a.c.health[far], 255)
    }

    func testGlassAndLeavesPassARoundWeakerAndWoodWearsThrough() {
        let a = Arena {
            $0.place(low: [60, 20, -1], high: [60.2, 30, 3], material: .glass, instance: 1)
            $0.place(low: [60, 40, -1], high: [60.8, 50, 3], material: .wood, instance: 2)
        }
        let z = a.put(.zombie, 61, 25), b = a.put(.zombie, 61.8, 45); a.step()
        let p = a.c.place[z]; a.shoot(from: [59, p.y, 0.4], at: [p.x, p.y, 0.4]); a.step()
        XCTAssertLessThan(a.c.health[z], 255); XCTAssertGreaterThan(a.c.health[z], 155)
        // Wood 0.8 thick is more than one round gets through. Many in one spot make a hole.
        let q = a.c.place[b]; a.shoot(from: [59, q.y, 0.4], at: [q.x, q.y, 0.4]); a.step()
        XCTAssertEqual(a.c.health[b], 255)
        for _ in 0..<60 { a.shoot(from: [59, 45, 0.4], at: [62, 45, 0.4]); a.step() }
        XCTAssertFalse(a.box.isSolid([60.1, 45, 0.4]), "sixty rounds left no mark"); XCTAssertFalse(a.cuts.isEmpty)
    }

    func testNearMissesKeepHeadsDownAndSpoilTheAim() {
        let a = Arena(), s = a.put(.rifle, 50, 50); a.step()
        for _ in 0..<4 { a.shoot(from: [47, 50.45, 0.4], at: [60, 50.45, 0.4], side: 2) }
        a.step(); XCTAssertGreaterThan(a.life.minds[s].suppression, 200); XCTAssertEqual(a.c.health[s], 255)
        a.step(200); XCTAssertEqual(a.life.minds[s].suppression, 0)
    }

    func testNobodyFiresThroughAFriend() {
        let a = Arena(), s = a.put(.rifle, 50, 50), friend = a.put(.rifle, 51, 50); a.put(.zombie, 60, 50); a.step()
        a.c.kind[friend] = .medic; a.c.flags[friend].insert(.holding)
        var fired = 0
        a.step(40) { for case let .shot(from, _, _) in a.w.events where simd_distance(SIMD2(from.x, from.y), a.c.place[s]) < 0.5 {
            let lane = abs(a.c.place[friend].y - from.y); if lane < 0.15 { fired += 1 } } }
        XCTAssertEqual(fired, 0); XCTAssertEqual(a.c.health[friend], 255)
    }

    func testAMixedLineHitsAlmostNoFriends() {
        var hits = 0, friendly = 0, shots = 0
        for seed in 1...3 {
            let a = Arena(seed: UInt64(seed)); a.step(1, [.soldiers(at: [60, 50, 0], facing: [1, 0], count: 60)])
            for k in 0..<80 { a.put(.civilian, 64 + Float(k % 8), 40 + Float(k / 8) * 2) }
            a.step(1, [.outbreak(at: [84, 50, 0], count: 400)]); a.step(1200)
            let t = a.life.tally; hits += t.hits; friendly += t.friendly; shots += t.shots
            XCTAssertGreaterThan(t.shots, 300)
        }
        print("line: \(shots) shots, \(hits) hits, \(friendly) on friends")
        XCTAssertGreaterThan(hits * 3, shots, "fewer than one in three hits anything")
        XCTAssertLessThanOrEqual(friendly * 100, hits, "more than one hit in a hundred lands on a friend")
    }
}

final class GoreTests: XCTestCase {
    /// Rounds from in front at one height, sideways of the middle, until `done` or there have been thirty.
    private func pepper(_ a: Arena, _ z: Int, height: Float, aside: Float = 0, until done: () -> Bool) -> Int {
        for n in 0..<30 { if done() { return n }; let p = a.c.place[z], f = a.w.frame.facing(z), left = SIMD2(-f.y, f.x), q = p + left * aside, from = q + f * 1.5
            a.shoot(from: [from.x, from.y, height], at: [q.x, q.y, height]); a.step() }
        return 30
    }
    func testAHeadShotDropsAZombieAndTheTrunkTakesManyMore() {
        let a = Arena(), z = a.put(.zombie, 52, 50), y = a.put(.zombie, 70, 50); a.step()
        XCTAssertEqual(pepper(a, z, height: 0.56) { a.c.posture[z] == .dead }, 1)
        let body = pepper(a, y, height: 0.4) { a.c.posture[y] == .dead }
        XCTAssertGreaterThan(body, 3); XCTAssertLessThan(body, 12)
        XCTAssertFalse(a.life.minds[y].has(Part.head.mark)); XCTAssertGreaterThan(a.life.minds[y].marks >> 8 & 15, 8)
    }
    func testOneThatLosesALegCrawlsOnAndStillBites() {
        var crawled = 0, bites = 0
        for seed in 1...6 {
            let a = Arena(seed: UInt64(seed)), z = a.put(.zombie, 52, 50); a.step()
            // Each seed picks a leg; its other places are left alone.
            _ = pepper(a, z, height: 0.15, aside: seed % 2 == 0 ? 0.05 : -0.05) { a.life.minds[z].has(Mind.legs) || a.c.posture[z] == .dead }
            guard a.c.posture[z] != .dead else { continue }
            XCTAssertEqual(a.life.minds[z].marks & Mind.legs, (seed % 2 == 0 ? Part.leftLeg : .rightLeg).mark)
            let from = a.c.place[z], v = a.put(.medic, from.x + 1.2, from.y); a.c.flags[v].insert(.holding); crawled += 1
            a.step(40)      // Until the blow has been absorbed.
            let start = a.c.place[z]; a.step(60)
            XCTAssertGreaterThan(simd_distance(start, a.c.place[z]), 0.3); XCTAssertLessThan(simd_distance(start, a.c.place[z]), 1.2)
            a.step(500) { if a.c.posture[z] != .dead, a.c.flags[z].isDisjoint(with: [.limp, .airborne]) { XCTAssertEqual(a.c.posture[z], .crawling) } }
            bites += a.life.tally.bites
            print("gore: crawler", seed, "ends", simd_distance(a.c.place[z], a.c.place[v]), "from the medic,", a.c.posture[z], a.life.minds[z].act, "velocity", a.c.velocity[z], a.life.tally.bites, "bites")
        }
        XCTAssertGreaterThan(crawled, 2); XCTAssertGreaterThan(bites, 0)
    }
    func testWithoutArmsNobodyIsHeld() {
        for (marks, expected) in [(UInt16(0), true), (Mind.arms, false)] {
            let a = Arena(); var pairs: [(Int, Int)] = []
            for k in 0..<40 { let x = 30 + Float(k % 8) * 4, y = 30 + Float(k / 8) * 4; let v = a.put(.medic, x, y); a.c.flags[v].insert(.holding); pairs.append((a.put(.zombie, x - 0.4, y), v)) }
            a.step(); for (z, _) in pairs { a.life.minds[z].marks |= marks }
            var held = 0; a.step(120) { held += pairs.filter { a.life.minds[$0.1].act == .held }.count }
            XCTAssertEqual(held > 0, expected); if !expected { XCTAssertTrue(pairs.allSatisfy { a.c.health[$0.1] == 255 }) }
        }
        // One arm left: whoever is held stands on that side.
        let a = Arena(); for k in 0..<60 { let v = a.put(.medic, 30 + Float(k % 10) * 4, 30 + Float(k / 10) * 4); a.c.flags[v].insert(.holding); a.put(.zombie, 29.6 + Float(k % 10) * 4, 30 + Float(k / 10) * 4) }
        a.step(); for i in a.standing(.zombie) { a.life.minds[i].marks |= Part.leftArm.mark }
        var was = Set<Int>(), grabs = 0
        a.step(200) { for i in a.standing(.zombie) where a.life.minds[i].act == .grabbing { if was.insert(i).inserted { grabs += 1
            let j = Int(a.life.minds[i].target), f = a.w.frame.facing(i), to = a.c.place[j] - a.c.place[i]; XCTAssertLessThan(f.x * to.y - f.y * to.x, 0.12) } } }
        XCTAssertGreaterThan(grabs, 0)
    }
    func testABlastTearsBodiesApartAndEveryPartIsABodyThatLiesStillAndGoes() {
        let a = Arena(); for k in 0..<60 { a.put(.zombie, 48 + Float(k % 10) * 0.4, 49 + Float(k / 10) * 0.4) }
        a.step(3); a.life.blast(a.w, at: [50, 50, 0], radius: 7, strength: 8); var severed = 0
        for case let .severed(id, part, _, v) in a.w.events { severed += 1; XCTAssertTrue(a.life.minds[Int(id.index)].has(part.mark)); XCTAssertGreaterThan(simd_length(v), 0.5) }
        a.step(0); let dead = a.rows { a.c.kind[$0] == .zombie && a.c.posture[$0] == .dead }, parts = a.rows { a.c.kind[$0] == .limb }
        XCTAssertGreaterThan(dead.count, 5); XCTAssertGreaterThan(severed, 8); XCTAssertEqual(parts.count, a.life.tally.severed); XCTAssertLessThanOrEqual(severed, parts.count)
        for i in parts { let owner = a.c.health[i]; XCTAssertEqual(owner >> 4, BodyKind.zombie.rawValue); XCTAssertNotNil(Part(rawValue: owner & 7)) }
        a.step(240); for i in parts where a.c.kind[i] == .limb { XCTAssertEqual(a.c.velocity[i], .zero); XCTAssertFalse(a.box.isSolid([a.c.place[i].x, a.c.place[i].y, a.c.height[i] + 0.05])); XCTAssertLessThan(a.c.height[i], 0.6) }
        a.step(500); XCTAssertEqual(a.life.limbCount, 0); XCTAssertTrue(a.rows { a.c.kind[$0] == .limb }.isEmpty)
    }
    func testWhatThePictureGetsIsWhatWasLostAndNothingElse() {
        let a = Arena(), z = a.put(.zombie, 52, 50); a.step()
        a.life.sever(a.w.frame, a.w, z, .leftArm, [1, 0, 1]); a.life.minds[z].marks |= Mind.lame | Mind.pinned | Mind.helped
        a.life.sever(a.w.frame, a.w, z, .leftArm, [1, 0, 1]); XCTAssertEqual(a.life.limbCount, 1); a.step()
        a.w.withCrowd { XCTAssertTrue($0[z].lost(.leftArm)); XCTAssertFalse($0[z].lost(.rightArm)); XCTAssertEqual($0[z].blood, 5); XCTAssertEqual($0[z].reserved & 0x80C0, 0) }
    }
    /// The city's own get up again with everything they had.
    func testWhoeverRisesIsWholeAndClean() {
        let a = Arena(), i = a.put(.medic, 52, 50); a.c.home[i] = 0; a.step()
        a.life.hurt(a.w.frame, a.w, i, 400, push: [3, 0], .blast); XCTAssertEqual(a.c.posture[i], .dead); XCTAssertGreaterThan(a.life.minds[i].marks, 0)
        for _ in 0..<1200 where a.c.posture[i] == .dead { a.c.home[i] = 0; a.step() }
        XCTAssertNotEqual(a.c.posture[i], .dead); XCTAssertEqual(a.life.minds[i].marks, 0); XCTAssertEqual(a.c.health[i], 255)
    }
    /// Going down is a struggle one can watch, and the badly hurt are pulled out of it.
    func testSoldiersArePulledDownLimpAndAreDraggedAway() {
        var pulled = 0, dragged = 0, limping = 0, struggles: [Int] = [], moved: Float = 0
        for seed in 1...8 {
            let a = Arena(seed: UInt64(seed)); a.step(1, [.soldiers(at: [60, 50, 0], facing: [1, 0], count: 40), .outbreak(at: [74, 50, 0], count: 260)])
            var down: [Int: Int] = [:], from: [Int: SIMD2<Float>] = [:]
            a.step(1500) { for i in a.standing(.rifle, .heavy) { let m = a.life.minds[i]
                if m.has(Mind.lame) { limping += 1 }
                if a.c.posture[i] == .pinned, m.act == .held { down[i, default: 0] += 1 } else if let n = down.removeValue(forKey: i) { struggles.append(n) }
                if m.act == .dragged { if from[i] == nil { from[i] = a.c.place[i] } } else if let p = from.removeValue(forKey: i) { moved = max(moved, simd_distance(p, a.c.place[i])) } }
            }
            pulled += a.life.tally.pulled; dragged += a.life.tally.dragged; XCTAssertEqual(a.inside(), 0)
        }
        print("gore: \(pulled) pulled down for \(struggles.sorted()) steps, \(dragged) dragged up to \(moved), \(limping) steps limped")
        XCTAssertGreaterThan(pulled, 3); XCTAssertGreaterThan(dragged, 0); XCTAssertGreaterThan(limping, 0); XCTAssertGreaterThan(moved, 1); XCTAssertGreaterThan(struggles.max() ?? 0, 24)
    }
    func testRoundsLeaveCasingsAndMarksOnWhatTheyStrike() {
        let a = Arena { $0.place(low: [66, 40, -1], high: [66.6, 60, 3], material: .metal, instance: 1) }; a.step()
        var stuffs = Set<Stuff>(), casings = 0
        a.shoot(from: [60, 50, 0.4], at: [66, 50, 0.4])
        a.step(6) { for e in a.w.events { if case let .impact(p, n, along, stuff) = e { stuffs.insert(stuff); XCTAssertEqual(p.x, 66, accuracy: 0.02); XCTAssertLessThan(simd_dot(n, along), -0.9) } } }
        XCTAssertEqual(stuffs, [.metal])
        a.put(.rifle, 50, 50); a.put(.zombie, 58, 50); a.step(60) { for case .casing in a.w.events { casings += 1 } }
        XCTAssertEqual(casings, a.life.tally.shots); XCTAssertGreaterThan(casings, 0)
    }
}

final class MeleeTests: XCTestCase {
    func testABlowLandsAtItsMomentAndMissesWhoeverHasLeft() {
        let a = Arena(), z = a.put(.zombie, 50, 50), v = a.put(.civilian, 50.35, 50); a.step(1)
        var raised = -1
        for t in 0..<40 where raised < 0 { a.step(); if a.life.minds[z].act == .windup { raised = t } }
        XCTAssertGreaterThanOrEqual(raised, 0)
        for _ in 0..<5 { a.step(); XCTAssertEqual(a.c.health[v], 255); XCTAssertNotEqual(a.life.minds[v].act, .held) }
        a.c.place[v] = [54, 50]
        a.step(12); XCTAssertEqual(a.c.health[v], 255); XCTAssertEqual(a.life.minds[z].act, .recover)
    }

    /// Every head is counted in exactly one place at every step, whatever happens to it.
    func testTheCountsAlwaysAddUp() {
        let a = Arena(); for k in 0..<300 { a.put(.civilian, 40 + Float(k % 20), 40 + Float(k / 20)) }
        a.step(1, [.soldiers(at: [36, 47, 0], facing: [1, 0], count: 8), .outbreak(at: [70, 47, 0], count: 400)])
        var most = 0
        a.step(3000) {
            let t = a.life.tally, alive = a.rows { Life.isPerson(self.kind(a, $0)) }.count
            // The tally is taken at the start of a step; visitors leave at its end.
            let left = a.w.events.reduce(0) { if case .gone = $1 { $0 + 1 } else { $0 } }
            XCTAssertEqual(t.healthy + t.bitten + t.horde + t.fallen, alive + left)
            XCTAssertLessThanOrEqual(t.turned, t.bites); most = max(most, t.bitten)
        }
        let t = a.life.tally
        print("melee: \(t)")
        XCTAssertGreaterThan(t.bites, 20); XCTAssertGreaterThan(t.turned, 5); XCTAssertGreaterThan(most, 5)
        XCTAssertEqual(a.inside(), 0)
    }
    private func kind(_ a: Arena, _ i: Int) -> BodyKind { a.c.kind[i] }

    func testSomeTearLooseBeforeTheBite() {
        let a = Arena(); for k in 0..<60 { a.put(.civilian, 30 + Float(k % 10) * 3, 30 + Float(k / 10) * 3); a.put(.zombie, 30.3 + Float(k % 10) * 3, 30 + Float(k / 10) * 3) }
        var held = Set<Int>(), free = Set<Int>()
        a.step(240) { for i in 0..<120 { if a.life.minds[i].act == .held { held.insert(i) } else if held.contains(i), a.c.infection[i] == 0, a.c.posture[i] != .dead { free.insert(i) } } }
        XCTAssertGreaterThan(held.count, 20); XCTAssertGreaterThan(free.count, 3); XCTAssertLessThan(free.count, held.count)
    }

    /// Prey in plain hearing behind a wall across the whole land: one of the infected gets nowhere, a crowd breaks in.
    func testACrowdBreaksAWeakWallAndOneDoesNot() {
        func wall(_ count: Int, _ m: Material) -> Arena {
            let a = Arena { $0.place(low: [60, 0, -1], high: [60.3, 97, 2.5], material: m, instance: 5); $0.place(low: [0, 96, -1], high: [60, 97, 2.5], material: .stone, instance: 6) }
            for k in 0..<10 { let i = a.put(.medic, 61.2, 43 + Float(k) * 0.6); a.c.flags[i].insert(.holding) }
            for k in 0..<count { a.put(.zombie, 52 + Float(k % 12) * 0.5, 41 + Float(k / 12) * 0.6) }
            a.step(1800); return a
        }
        XCTAssertTrue(wall(1, .wood).cuts.isEmpty, "one pair of hands broke a wall")
        let crowd = wall(160, .wood); XCTAssertFalse(crowd.cuts.isEmpty, "160 did not get through wood")
        XCTAssertGreaterThan(crowd.rows { crowd.c.place[$0].x > 60.5 && crowd.life.side(crowd.w.frame, $0) == 1 }.count, 0)
        XCTAssertTrue(wall(160, .stone).cuts.isEmpty, "bare hands went through stone")
    }

    func testAPileGoesOverALowWall() {
        let a = Arena { $0.place(low: [60, 0, -1], high: [60.6, 97, 1.2], material: .stone, instance: 5) }
        for k in 0..<10 { let i = a.put(.medic, 62, 43 + Float(k) * 0.6); a.c.flags[i].insert(.holding) }
        for k in 0..<200 { a.put(.zombie, 52 + Float(k % 14) * 0.5, 40 + Float(k / 14) * 0.6) }
        var over = 0
        a.step(1800) { over = max(over, a.standing(.zombie, .runner).filter { a.c.place[$0].x > 60.8 }.count); XCTAssertEqual(a.inside(), 0) }
        XCTAssertGreaterThan(over, 5)
    }

    func testTheFightNeverChangesAMeasuredNumber() {
        let box = BoxWorld(), w = CrowdWorld(solids: box, low: BoxWorld.low, high: BoxWorld.high, streets: [[40, 23, 0], [40, 230, 0]], seed: 41, capacity: 6000)
        var t = Truth(); t.machines = box.plots.enumerated().map { .init(id: UInt32($0.offset), site: .busy, load: 0.5, residents: 40, atWork: 20, low: $0.element.low, high: $0.element.high) }
        var input = SimInput(truth: t, cues: [.outbreak(at: [40, 23, 0], count: 500), .soldiers(at: [40, 45, 0], facing: [0, -1], count: 60), .kaiju(target: 12)])
        for _ in 0..<2400 {
            w.step(input); input.cues = []
            for case let .edit(id, e) in w.events { box.apply(e, to: id) }
            let c = w.store.columns; XCTAssertEqual((0..<w.store.rows).reduce(0) { $0 + (c.flags[$1].contains(.alive) && c.home[$1] != Store.none ? 1 : 0) }, 1600)
        }
        print("city: \(w.life.tally)")
        XCTAssertGreaterThan(w.life.tally.bites, 0); XCTAssertEqual(input.truth, t)
        input.cues = [.calm]; w.step(input); XCTAssertEqual(w.population, 1600)
    }
}

final class SquadTests: XCTestCase {
    /// Six against eight rivals across 14 units, with and without a few low walls. How long the six last, in steps.
    private func stand(_ cover: Bool, seed: UInt64) -> (steps: Int, left: Int) {
        let a = Arena(seed: seed) { b in
            guard cover else { return }
            for k in 0..<4 { let y = 45.5 + Float(k) * 2.4; b.place(low: [61, y, -1], high: [61.3, y + 1.6, 0.4], material: .stone, instance: 9) }
        }
        let ours = (0..<6).map { a.put(.rifle, 60 - Float($0 % 2) * 0.6, 48.4 + Float($0) * 0.6) }
        for k in 0..<8 { let i = a.put(.rifle, 74 + Float(k % 2) * 0.6, 46.5 + Float(k) * 0.9, side: 2); a.c.yaw[i] = 32768 }
        var last = 0
        for t in 1...1800 { a.step(); if ours.contains(where: { a.c.posture[$0] != .dead }) { last = t } else { break } }
        return (last, ours.filter { a.c.posture[$0] != .dead }.count)
    }
    func testCoverLetsTheSameSquadLastLonger() {
        var with = (0, 0), without = (0, 0)
        for seed in 1...8 { let a = stand(true, seed: UInt64(seed)), b = stand(false, seed: UInt64(seed)); with.0 += a.steps; with.1 += a.left; without.0 += b.steps; without.1 += b.left }
        print("cover: with \(with), without \(without)")
        XCTAssertGreaterThan(with.0, without.0 * 5 / 4); XCTAssertGreaterThanOrEqual(with.1, without.1)
    }

    func testAtMostHalfASquadReloadsAtOnceAndEveryoneDoes() {
        let a = Arena(); a.step(1, [.soldiers(at: [60, 50, 0], facing: [1, 0], count: 24), .outbreak(at: [84, 50, 0], count: 300)])
        var reloads = 0
        a.step(1500) {
            var busy = [UInt16: (Int, Int)]()
            for i in a.standing(.rifle, .heavy) { let m = a.life.minds[i]; var b = busy[m.squad] ?? (0, 0); b.0 += 1; if m.act == .reload { b.1 += 1; reloads += 1 }; busy[m.squad] = b }
            for (_, b) in busy where b.0 >= 6 { XCTAssertLessThanOrEqual(b.1, 4) }
        }
        XCTAssertGreaterThan(reloads, 100)
    }

    func testAnOverrunSquadGivesGroundAndAFlankedOneMoves() {
        let a = Arena(); let ours = (0..<6).map { a.put(.rifle, 60, 48 + Float($0) * 0.6) }
        for k in 0..<150 { a.put(.zombie, 70 + Float(k % 10) * 0.5, 44 + Float(k / 10) * 0.7) }
        a.step(300); let s = Int(a.life.minds[ours[0]].squad)
        XCTAssertGreaterThan(a.life.squads[0].moves, 0, "squad \(s)"); XCTAssertLessThan(a.life.squads[0].anchor.x, 58)
        let b = Arena(); for k in 0..<6 { b.put(.rifle, 60, 48 + Float(k) * 0.6) }
        b.step(5); b.put(.zombie, 80, 50); b.step(60)
        for k in 0..<6 { b.put(.rifle, 49, 48 + Float(k), side: 2) }
        b.step(60); XCTAssertGreaterThan(b.life.squads[0].moves, 0, "shot at from behind and stayed")
    }

    /// The count of moves begins again after the last number there is.
    func testASquadMayMoveMoreOftenThanItsCounterCounts() {
        let a = Arena(); for k in 0..<6 { a.put(.rifle, 60, 48 + Float(k) * 0.6) }; a.step(5); for s in 0..<a.life.squadCount { a.life.squads[s].moves = .max }
        for k in 0..<150 { a.put(.zombie, 70 + Float(k % 10) * 0.5, 44 + Float(k / 10) * 0.7) }
        a.step(300); XCTAssertLessThan(a.life.squads[0].moves, 100, "nobody moved, or nothing was counted")
    }

    func testCiviliansRunFromTheShooting() {
        let a = Arena(); a.w.addSpot([20, 50, 0]); a.w.addSpot([100, 50, 0]); a.w.addSpot([180, 50, 0])
        for k in 0..<60 { let i = a.put(.civilian, 70 + Float(k % 10), 47 + Float(k / 10)); a.c.goal[i] = 1 }
        a.step(1, [.soldiers(at: [66, 50, 0], facing: [1, 0], count: 12), .outbreak(at: [84, 50, 0], count: 150)])
        var ran = Set<Int>(); a.step(600) { for i in a.standing(.civilian) where a.c.posture[i] == .running { ran.insert(i) } }
        XCTAssertGreaterThan(ran.count, 20)
    }
}

final class PanicTests: XCTestCase {
    /// The horde comes up the street: those near it run, some of them into their houses, and once it is gone all is as before.
    /// Whether anybody gets home is luck in a single street, in about one of three nobody does, so several are counted.
    func testPeopleRunFromTheHordeHideAtHomeAndComeOutAgain() {
        XCTAssertGreaterThan((1...8).reduce(0) { $0 + horde(UInt64($1), after: $1 == 5) }, 2)
    }
    private func horde(_ seed: UInt64, after: Bool) -> Int {
        let box = BoxWorld(), w = CrowdWorld(solids: box, low: BoxWorld.low, high: BoxWorld.high, streets: [[40, 23, 0], [40, 230, 0]], seed: seed, capacity: 8000)
        var t = Truth(); t.machines = box.plots.enumerated().map { k, p in .init(id: UInt32(k), site: .busy, load: 0.5, residents: 20, atWork: 5, low: p.low, high: p.high) }
        for _ in 0..<900 { w.step(SimInput(truth: t)) }
        func over() -> Int { w.staff.reduce(0) { $0 + max(0, $1.inside - $1.atWork) } }
        XCTAssertLessThanOrEqual(over(), 2); let door = w.spots[w.staff[w.staff.indices.filter { w.staff[$0].door >= 0 }[4]].door].at
        w.step(SimInput(truth: t, cues: [.outbreak(at: [door.x, door.y, door.z], count: 60)]))
        var near = 0, calm = 0, hidden = 0
        for n in 1...900 { w.step(SimInput(truth: t)); if n >= 150, n % 30 == 0 { let q = w.nerves(); near += q.near; calm += q.calm; hidden = max(hidden, q.hidden) } }
        XCTAssertGreaterThan(near, 20); XCTAssertLessThan(calm * 10, near, "\(calm) of \(near) took no notice"); guard after else { return hidden }
        w.step(SimInput(truth: t, cues: [.calm])); for _ in 0..<5400 { w.step(SimInput(truth: t)) }
        XCTAssertLessThanOrEqual(over(), 2); for s in w.staff { XCTAssertGreaterThanOrEqual(s.inside, s.atWork) }; return hidden
    }
}

final class BodyTests: XCTestCase {
    func testTheHeavierTheShorterTheFlight() {
        func thrown(_ kind: BodyKind) -> Float {
            var sum: Float = 0
            for k in 0..<8 {
                let a = Arena(seed: UInt64(k)), i = a.put(kind, 60, 50); a.step()
                a.w.impulse(at: [59, 50, 0], radius: 5.5, strength: 6); a.step(200); sum += simd_distance(a.c.place[i], [60, 50])
            }
            return sum / 8
        }
        let light = thrown(.medic), heavy = thrown(.heavy)
        print("thrown: medic \(light), heavy \(heavy)"); XCTAssertGreaterThan(light, heavy * 1.3); XCTAssertGreaterThan(light, 1.5)
    }

    func testDollsStayOutOfWallsComeToRestAndGetUp() {
        let a = Arena { $0.place(low: [60, 40, -1], high: [61, 60, 3], material: .stone, instance: 1); $0.place(low: [52, 44, -1], high: [54, 46, 0.5], material: .wood, instance: 2) }
        for k in 0..<160 { a.put(.civilian, 54.6 + Float(k % 10) * 0.45, 42 + Float(k / 10) * 0.6) }
        a.step(2); var most = 0, buried = 0
        for _ in 0..<4 {
            a.w.impulse(at: [54, 50, 0], radius: 9, strength: 9)
            a.step(150) {
                most = max(most, a.life.dollCount); buried += a.inside()
                for k in 0..<a.life.dollCount * Doll.points where a.box.isSolid(a.life.joints[k]) { buried += 1 }
            }
        }
        XCTAssertEqual(buried, 0); XCTAssertGreaterThan(most, 40); XCTAssertLessThanOrEqual(most, Life.maxDolls)
        a.step(700)
        XCTAssertEqual(a.life.dollCount, 0); XCTAssertEqual(a.rows { a.c.flags[$0].contains(.limp) || a.c.posture[$0] == .down }.count, 0)
        XCTAssertEqual(a.standing(.civilian).count, 160)
    }

    /// Everything at once, in a city, in three kinds of company.
    private func havoc(threads: Int, steps: Int, watched: Bool = false) -> [UInt64] {
        let box = BoxWorld(), w = CrowdWorld(solids: box, low: BoxWorld.low, high: BoxWorld.high, streets: [[40, 23, 0], [40, 230, 0]], seed: 7, capacity: 6000, threads: threads)
        var t = Truth(); t.machines = box.plots.enumerated().map { .init(id: UInt32($0.offset), site: .busy, load: 0.5, residents: 50, atWork: 20, low: $0.element.low, high: $0.element.high) }
        var out: [UInt64] = []
        for s in 0..<steps {
            var input = SimInput(truth: t)
            if s == 0 { input.cues = [.outbreak(at: [40, 23, 0], count: 600), .soldiers(at: [40, 45, 0], facing: [0, -1], count: 80), .soldiers(at: [80, 60, 0], facing: [0, -1], count: 40)] }
            if s == 300 { input.cues = [.kaiju(target: 7)] }
            if s == 400 { w.life.awaken(w, .golem, near: [80, 23, 0]) }
            if s == 200 { box.apply(.box(low: [0, 0, 1], high: [200, 97, 1.6], char: false), to: 3) }
            if watched { w.focus = s % 5 == 0 ? nil : ([20, 10], [80, 70]) }
            w.step(input); if watched { w.withCrowd { _ in }; _ = w.details }
            for case let .edit(id, e) in w.events { box.apply(e, to: id) }
            out.append(w.stateHash)
        }
        print("havoc \(threads) threads: \(w.life.tally)")
        return out
    }
    func testAFightIsTheSameOnAnyNumberOfThreadsAndUnderAnyEye() {
        let one = havoc(threads: 1, steps: 1200)
        for t in [1, 2, 4] { XCTAssertNil(zip(one, havoc(threads: t, steps: 1200)).enumerated().first { $0.element.0 != $0.element.1 }?.offset, "\(t) threads") }
        XCTAssertNil(zip(one, havoc(threads: 1, steps: 1200, watched: true)).enumerated().first { $0.element.0 != $0.element.1 }?.offset, "the camera changed the outcome")
    }

    func testAWarmFightAllocatesNothing() throws {
        let a = Arena(capacity: 3000); a.step(1, [.soldiers(at: [60, 50, 0], facing: [1, 0], count: 200), .outbreak(at: [95, 50, 0], count: 1500)])
        a.step(700); let input = SimInput(truth: Truth()), before = a.life.tally.shots
        XCTAssertEqual(try Allocations.count { for _ in 0..<200 { a.w.step(input) } }, 0); XCTAssertGreaterThan(a.life.tally.shots, before)
    }
}

final class GiantTests: XCTestCase {
    func testAPlantedFootDoesNotMoveAndTheBodyFitsBetweenHouses() {
        let box = BoxWorld(), w = CrowdWorld(solids: box, low: BoxWorld.low, high: BoxWorld.high, streets: [[40, 23, 0], [40, 230, 0]], seed: 3, capacity: 3000)
        var t = Truth(); t.machines = box.plots.enumerated().map { .init(id: UInt32($0.offset), site: .busy, load: 0.5, residents: 10, atWork: 5, low: $0.element.low, high: $0.element.high) }
        w.step(SimInput(truth: t)); XCTAssertNotNil(w.life.awaken(w, .kaiju, near: [40, 23, 0]))
        var feet = w.life.giants[0], slid: Float = 0, sunk = 0, wedged = 0, rests = 0, cuts = 0
        for _ in 0..<3600 {
            w.step(SimInput(truth: t)); let g = w.life.giants[0]
            for k in 0..<2 where !(g.side == k && g.swing < 1) && !(feet.side == k && feet.swing < 1) { slid = max(slid, simd_distance(g[k], feet[k])) }
            for k in 0..<2 where !(g.side == k && g.swing < 1) && box.isSolid(g[k] + [0, 0, 0.1]) { sunk += 1 }
            if g.swing >= 1 { rests += 1; let m = (g[0] + g[1]) / 2; if box.depenetrate([m.x, m.y, m.z + 2.2], radius: 1.2, height: 7) != nil { wedged += 1 } }
            for case let .edit(id, e) in w.events { box.apply(e, to: id); cuts += 1 }
            feet = g
        }
        print("kaiju: walked \(feet.walked) in 120 s, \(cuts) cuts, wedged \(wedged) of \(rests) rests")
        XCTAssertLessThan(slid, 1e-4); XCTAssertEqual(sunk, 0); XCTAssertGreaterThan(feet.walked, 80); XCTAssertLessThan(wedged * 50, max(50, rests))
    }

    func testAGiantWadesAcrossTheBay() {
        let a = Arena(); a.w.addSpot([100, 60, 0]); a.w.addSpot([100, 200, 0])
        a.life.awaken(a.w, .kaiju, near: [100, 70, 0]); a.life.giants[0].spot = 1; var waded = 0, north: Float = 0
        a.step(4500) { let i = Int(a.life.giants[0].id.index); if a.c.posture[i] == .wading { waded += 1 }; north = max(north, a.c.place[i].y) }
        XCTAssertGreaterThan(waded, 100); XCTAssertGreaterThan(north, 160)
    }

    func testAStompThrowsByDistanceAndAWallInTheWayIsBroken() {
        let a = Arena { $0.place(low: [0, 60, -1], high: [200, 61.5, 6], material: .stone, instance: 4) }
        a.w.addSpot([100, 30, 0]); a.w.addSpot([100, 88, 0])
        a.life.awaken(a.w, .kaiju, near: [100, 40, 0]); a.life.giants[0].spot = 1; var y: Float = 0
        a.step(2400) { y = max(y, a.c.place[Int(a.life.giants[0].id.index)].y) }
        XCTAssertFalse(a.cuts.isEmpty); XCTAssertGreaterThan(y, 66)
    }

    func testTheGolemSweepsTheHordeAndHurtsNobodyElse() {
        let a = Arena(); a.w.addSpot([60, 50, 0]); a.w.addSpot([100, 50, 0])
        a.life.awaken(a.w, .golem, near: [80, 50, 0])
        for k in 0..<200 { a.put(.zombie, 74 + Float(k % 20) * 0.6, 54 + Float(k / 20) * 0.6) }
        let people = (0..<20).map { a.put(.civilian, 60 + Float($0), 30) }
        a.step(1200)
        XCTAssertGreaterThan(a.life.tally.fallen + a.life.tally.removed, 10)
        XCTAssertTrue(people.allSatisfy { a.c.posture[$0] == .dead ? a.c.infection[$0] > 0 : true })
    }
}

final class DebrisTests: XCTestCase {
    private func table(_ legs: [Float]) -> Arena {
        Arena { b in
            for x in legs { b.place(low: [x, 50, -1], high: [x + 1, 51, 3], material: .stone, instance: 8) }
            b.place(low: [57, 48, 3], high: [64, 53, 4], material: .stone, instance: 8)
        }
    }
    func testWhatNothingHoldsFallsAndLiesOnTheGround() {
        let a = table([60]); a.step(5); XCTAssertEqual(a.life.chunkCount, 0)
        a.box.apply(.box(low: [59.5, 49.5, 1], high: [61.5, 51.5, 2], char: false), to: 8)
        var most = 0; a.step(300) { most = max(most, a.life.chunkCount) }
        XCTAssertGreaterThan(most, 3); XCTAssertLessThanOrEqual(most, Life.maxChunks)
        XCTAssertFalse(a.box.isSolid([58, 49, 3.5]), "the slab hangs in the air"); XCTAssertTrue(a.box.isSolid([60.5, 50.5, 0.5]), "the stump is gone")
        for k in 0..<a.life.chunkCount { let c = a.life.chunks[k]; XCTAssertTrue(c.still); XCTAssertLessThan(c.at.z - c.half.z, 1.05); XCTAssertGreaterThan(c.at.z - c.half.z, -0.05) }
        a.step(1000); XCTAssertEqual(a.life.chunkCount, 0)
    }
    func testWhatIsStillHeldStays() {
        let a = table([58, 62]); a.step(5)
        a.box.apply(.box(low: [57.5, 49.5, 1], high: [59.5, 51.5, 2], char: false), to: 8); a.step(200)
        XCTAssertEqual(a.life.chunkCount, 0); XCTAssertTrue(a.box.isSolid([58, 49, 3.5])); XCTAssertTrue(a.cuts.isEmpty)
    }
    func testAFallingPieceHurtsWhoeverStandsUnderIt() {
        let a = table([60]); let i = a.put(.medic, 58.5, 49.5); a.c.flags[i].insert(.holding); a.step(2)
        a.box.apply(.box(low: [59.5, 49.5, 1], high: [61.5, 51.5, 2], char: false), to: 8); a.step(200)
        XCTAssertTrue(a.c.health[i] < 255)
    }
}

final class FeedingTests: XCTestCase {
    /// A dead soldier with `n` of the horde around him, and nobody living for miles.
    private func table(_ n: Int, seed: UInt64 = 41, threads: Int = 1, kind: BodyKind = .rifle) -> (Arena, Int) {
        let a = Arena(threads: threads, seed: seed), v = a.put(kind, 60, 50)
        for k in 0..<n { let t = Float(k) / Float(n) * 2 * .pi; a.put(.zombie, 60 + cos(t) * (2 + Float(k % 3)), 50 + sin(t) * (2 + Float(k % 3))) }
        a.step(); a.life.fell(a.w.frame, a.w, v, push: .zero); a.life.minds[v].rest = 5000; return (a, v)
    }
    private func eaters(_ a: Arena, _ v: Int) -> [Int] { a.rows { a.life.minds[$0].act == .feeding && Int(a.life.minds[$0].target) == v } }

    func testAFewGatherAndABodyIsEatenLevelByLevel() {
        var most = 0, dragged = 0
        for seed in 1...6 {
            let (a, v) = table(12, seed: UInt64(seed)), want = Life.places(a.w.frame.id(v)), from = a.c.place[v]; var level = 0, knelt = 0
            a.step(900) {
                let e = a.life.minds[v].eaten; XCTAssertTrue(e == level || e == level + 1, "\(level) to \(e)"); level = e
                let n = eaters(a, v).count; XCTAssertLessThanOrEqual(n, want); most = max(most, n)
                knelt = max(knelt, a.rows { a.c.posture[$0] == .feeding }.count)
            }
            XCTAssertEqual(level, 7); XCTAssertGreaterThan(knelt, 1); XCTAssertEqual(a.c.posture[v], .dead)
            XCTAssertFalse(a.box.isSolid([a.c.place[v].x, a.c.place[v].y, a.c.height[v] + 0.1]))
            if simd_distance(from, a.c.place[v]) > 1 { dragged += 1 }
            a.w.withCrowd { XCTAssertEqual($0[v].eaten, 7) }
        }
        print("gore: up to \(most) at one body, \(dragged) of 6 bodies dragged off"); XCTAssertGreaterThan(most, 2)
    }
    func testLivingPreyOrARoundCloseByEndsTheMeal() {
        let (a, v) = table(8); a.step(240); XCTAssertFalse(eaters(a, v).isEmpty)
        let p = a.c.place[v]; a.put(.medic, p.x + 3, p.y); a.step(12); XCTAssertTrue(eaters(a, v).isEmpty)
        let (b, u) = table(8); b.step(240); let z = eaters(b, u)[0]
        for _ in 0..<6 { let q = b.c.place[z]; b.shoot(from: [q.x - 1.2, q.y + 0.25, 0.4], at: [q.x + 2, q.y + 0.25, 0.4]); b.step() }
        XCTAssertNotEqual(b.life.minds[z].act, .feeding)
    }
    func testNobodyKneelsWhileThereIsLivingPreyAndTheHordeIsNotEaten() {
        let a = Arena(), v = a.put(.zombie, 60, 50); for k in 0..<8 { a.put(.zombie, 58 + Float(k) * 0.5, 52) }
        a.step(); a.life.fell(a.w.frame, a.w, v, push: .zero); a.step(200); XCTAssertEqual(a.life.minds[v].eaten, 0); XCTAssertTrue(eaters(a, v).isEmpty)
    }
    func testAMealIsTheSameOnAnyNumberOfThreads() {
        let runs = [1, 2, 4].map { n -> [UInt64] in let (a, _) = table(12, threads: n); return (0..<20).map { _ in a.step(20); return a.w.stateHash } }
        XCTAssertEqual(runs[0], runs[1]); XCTAssertEqual(runs[0], runs[2])
    }
    func testOneInEightComesWithoutLegs() {
        let a = Arena(); a.step(1, [.outbreak(at: [60, 50, 0], count: 800)]); a.step(300)
        let all = a.standing(.zombie), low = all.filter { a.life.minds[$0].marks & Mind.legs == Mind.legs }
        XCTAssertGreaterThan(all.count, 400); XCTAssertEqual(Double(low.count) / Double(all.count), 0.125, accuracy: 0.05)
        a.step(30); XCTAssertTrue(low.allSatisfy { a.c.posture[$0] == .crawling || a.c.posture[$0] == .rising || a.c.posture[$0] == .dead || a.life.minds[$0].act != .none })
    }
}

final class BalanceTests: XCTestCase {
    /// How a horde stands as drawn: from each of its bodies on its feet to the next one, sorted; and how much a body in the thick of it jerks from step to step.
    static func order(_ w: CrowdWorld, _ step: () -> Void) -> (gaps: [Float], jerk: Float) {
        let c = w.store.columns, f = w.frame
        let up = (0..<w.store.rows).filter { c.flags[$0].contains(.alive) && w.traits[Int(c.kind[$0].rawValue)].infected && c.flags[$0].isDisjoint(with: [.limp, .airborne, .stray]) && ![.dead, .down, .rising, .feeding, .crawling, .climbing].contains(c.posture[$0]) }
        let at = up.map { c.place[$0] + f.spread($0) }, high = up.map { c.height[$0] }
        let gaps = at.indices.map { a in at.indices.reduce(Float(9)) { b, k in k != a && abs(high[k] - high[a]) < 0.6 ? min(b, simd_distance(at[a], at[k])) : b } }
        let p0 = up.map { c.place[$0] }; step(); let p1 = up.map { c.place[$0] }; step()
        var sum: Float = 0, n: Float = 0
        for (k, i) in up.enumerated() where gaps[k] < 0.5 { let j = simd_length(c.place[i] - 2 * p1[k] + p0[k]); if j < 0.3 { sum += j; n += 1 } }
        return (gaps.sorted(), n > 0 ? sum / n : 0)
    }

    /// Robert's fight: 20 s after the first shot about half to two thirds of the horde still stand, at whichever door it starts,
    /// the fallen are eaten, and nobody goes missing meanwhile.
    ///
    /// One fight is chance: with nothing changed but the seed, the horde at one door has from 48 to 79 % standing (a spread of 7 to 8
    /// points), so a single seed passed or failed whatever was done to the fight. What counts is the mean over ten seeds: below 65 %
    /// for all doors together, and below 70 % at each door. Door 2 is the hardest one for the soldiers.
    static let seeds: [UInt64] = [41, 1, 2, 3, 5, 8, 13, 21, 34, 55], doors = [2, 6, 11, 17]
    func testTheHordeStillStandsAfterTwentySecondsAndEatsTheFallen() {
        var standing = Array(repeating: 0.0, count: Self.doors.count), gaps: [Float] = [], jerk: [Float] = [], meals = 0, bones = 0, near = 0, calm = 0, soldiers = 0, idle = 0
        var calmWho: [String: Int] = [:]
        for seed in Self.seeds { for (at, door) in Self.doors.enumerated() {
            let box = BoxWorld(), w = CrowdWorld(solids: box, low: BoxWorld.low, high: BoxWorld.high, streets: [[40, 23, 0], [40, 230, 0]], seed: seed, capacity: 8000), c = w.store.columns
            var t = Truth(); t.machines = box.plots.enumerated().map { k, p in .init(id: UInt32(k), site: .busy, load: 0.5, residents: 20, atWork: 5, low: p.low, high: p.high) }
            w.step(SimInput(truth: t)); let open = w.staff.indices.filter { w.staff[$0].door >= 0 }
            t.held = [.init(job: 1, machine: UInt32(open[door % open.count]), gigabytes: 584, mine: false)]; t.waiting = [.init(job: 2, gigabytes: 240, mine: true)]
            let people = w.staff.reduce(0) { $0 + $1.residents }; var first = -1, n = 0, missing = 0, line = "", kneeling = 0
            while n < 3000, first < 0 || n - first < 1500 {     // Walls stay whole: boxes cut to pieces only slow the box world.
                w.step(SimInput(truth: t)); n += 1; if first < 0, w.life.tally.shots > 0 { first = n }
                if first >= 0, n == first + 30 || (n - first) % 150 == 0, n - first <= 900, n > first { let q = w.nerves(); near += q.near; calm += q.calm
                    if n - first >= 150 { soldiers += q.soldiers; idle += q.idle }
                    for (who, many) in q.who { calmWho[who, default: 0] += many }
                    print("BALANCE nerves door \(door) after \((n - first) / 30) s: \(q.near) people near the horde, \(q.calm) of them not running, \(q.toward) towards it, \(q.hidden) indoors beyond those at work; \(q.idle) of \(q.soldiers) soldiers idle: \(q.why.sorted { $0.value > $1.value }) calm: \(q.who.sorted { $0.value > $1.value }.prefix(5))") }
                if first >= 0, n > first, n - first <= 600, (n - first) % 150 == 75 { let o = Self.order(w) { w.step(SimInput(truth: t)); n += 1 }; gaps += o.gaps; jerk.append(o.jerk) }
                if n % 10 == 0 { if (0..<w.store.rows).reduce(0, { $0 + (c.flags[$1].contains(.alive) && c.home[$1] != Store.none ? 1 : 0) }) != people { missing += 1 }
                    kneeling = max(kneeling, (0..<w.store.rows).reduce(0) { $0 + (c.flags[$1].contains(.alive) && c.posture[$1] == .feeding ? 1 : 0) }) }
                guard first >= 0, (n - first) % 300 == 0 else { continue }
                let m = w.muster(), z = 100 * Double(m.zombies.shown - m.zombies.lying) / 584, s = 100 * Double(m.soldiers.shown - m.soldiers.lying) / 240
                line += String(format: " %d s %.0f/%.0f", (n - first) / 30, z, s); if n - first == 600 { standing[at] += z / Double(Self.seeds.count) }
                let levels = (0..<w.store.rows).filter { c.flags[$0].contains(.alive) && c.posture[$0] == .dead }.map { w.life.minds[$0].eaten }; bones += levels.filter { $0 >= 4 }.count
            }
            meals += kneeling; XCTAssertEqual(missing, 0)
            print("BALANCE seed \(seed) door \(door):\(line) % standing (horde/soldiers), up to \(kneeling) kneeling at once, \(w.life.tally)")
        } }
        let sum = standing.reduce(0, +) / Double(standing.count)
        for (at, door) in Self.doors.enumerated() { print(String(format: "BALANCE mean at door %d: %.1f %% after 20 s", door, standing[at])); XCTAssertGreaterThan(standing[at], 45, "door \(door)"); XCTAssertLessThan(standing[at], 70, "door \(door)") }
        print("BALANCE: \(sum) % after 20 s, \(meals) kneeling, \(bones) bodies more than half eaten; \(calm) of \(near) near the horde not running, \(idle) of \(soldiers) soldiers idle")
        gaps.sort(); func share(_ d: Float) -> Double { 100 * Double(gaps.filter { $0 < d }.count) / Double(max(1, gaps.count)) }
        print(String(format: "BALANCE: drawn from one zombie to the next: median %.3f, a tenth below %.3f; under 0.2 %.1f %%, under 0.28 %.1f %%, under 0.34 %.1f %% of %d; jerk %.4f a step", gaps[gaps.count / 2], gaps[gaps.count / 10], share(0.2), share(0.28), share(0.34), gaps.count, jerk.reduce(0, +) / Float(jerk.count)))
        XCTAssertGreaterThan(near, 50); XCTAssertLessThan(calm * 50, near, "\(calmWho)"); XCTAssertLessThan(idle * 10, soldiers)
        XCTAssertGreaterThan(sum, 45); XCTAssertLessThan(sum, 65); XCTAssertGreaterThan(meals, 0)
    }
}
