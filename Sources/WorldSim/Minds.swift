import simd
import VoxelEngine

/// What a body is in the middle of. Everything takes a counted number of steps and happens at a moment, not "during".
enum Act: UInt8 { case none, windup, recover, grabbing, held, stagger, reload, shove, climb, limp, dead, dragging, dragged, feeding, window, hauled, mount }

/// What a row remembers of the fight: 40 bytes without gaps, so its memory can be hashed as it is.
struct Mind {
    /// Where a soldier belongs. `turned`: already counted among the turned. `cover`: something solid shields the crouching.
    var post = SIMD2<Float>.zero, turned: UInt8 = 0, cover: UInt8 = 0
    /// Bits 0-5 lost parts, bits 8-11 how bloody, bits 12-14 how far eaten: what the picture gets. The others are the fight's own, see below.
    var marks: UInt16 = 0
    var generation: UInt32 = 0, target: Int32 = -1, targetGeneration: UInt32 = 0
    /// Steps left lying down; squad slot; ragdoll slot.
    var rest: UInt16 = 0, squad = Store.none, doll = Store.none
    var act = Act.none, clock: UInt8 = 0, magazine: UInt8 = 0, cooldown: UInt8 = 0
    /// Muzzle climb and nerves, both widening the spread. `grip`: how many hold on to this body. `side`: 0 the city, 2 a rival squad.
    var heat: UInt8 = 0, suppression: UInt8 = 0, grip: UInt8 = 0, side: UInt8 = 0
    var stoop: UInt8 = 0, burst: UInt8 = 0

    static let shown: UInt16 = 0x7F3F, arms = Part.leftArm.mark | Part.rightArm.mark, legs = Part.leftLeg.mark | Part.rightLeg.mark
    /// A leg that hurts; pulled down; already brought to safety once.
    static let lame: UInt16 = 1 << 6, pinned: UInt16 = 1 << 7, helped: UInt16 = 1 << 15
    @inline(__always) func has(_ m: UInt16) -> Bool { marks & m != 0 }
    @inline(__always) mutating func rinse() { if marks & 0x0F00 != 0 { marks -= 0x0100 } }
    @inline(__always) mutating func bleed(_ n: Int) { let b = min(15, Int(marks >> 8 & 15) + n); marks = marks & ~0x0F00 | UInt16(b) << 8 }
    @inline(__always) var eaten: Int { Int(marks >> 12 & 7) }
    @inline(__always) mutating func eat() { if eaten < 7 { marks += 1 << 12 } }
}

/// Everything that fights, on top of the crowd: it gives orders before the crowd moves and settles what fell after.
///
///     before: census -> giants -> squads -> aim and fire -> rounds -> melee      after: ragdolls -> limbs -> debris -> the fallen -> edits
///
/// Anything that changes a second body runs on the calling thread in row order. Only tracing is shared out, in fixed chunks
/// that write their own answers.
final class Life {
    static let crowdLimit = 48, maxRounds = 2048, maxCuts = 64, maxSquads = 2048, strains = 1024, mapCell: Float = 4
    let capacity: Int, minds: UnsafeMutablePointer<Mind>
    /// Where the horde goes up to people on the roofs.
    var walls = Walls()
    /// How many are on a wall in this step.
    var onWalls = 0
    let rounds: UnsafeMutablePointer<Round>, strikes: UnsafeMutablePointer<Strike>, strain: UnsafeMutablePointer<Strain>
    var roundCount = 0, cutCount = 0
    let cuts: UnsafeMutablePointer<Cut>
    let squads: UnsafeMutablePointer<Squad>; var squadCount = 0
    /// Rows with a weapon, and rows in a melee or lying down: the only ones the fight looks at each step.
    let armed, busy: UnsafeMutablePointer<Int32>; var armedCount = 0, busyCount = 0
    /// Bodies in the air, and those struck dead in this step.
    let flyers, fresh: UnsafeMutablePointer<Int32>; var flyerCount = 0, freshCount = 0
    let dolls: UnsafeMutablePointer<Doll>, joints: UnsafeMutablePointer<SIMD3<Float>>; var dollCount = 0
    let chunks: UnsafeMutablePointer<Chunk>, collapse = Collapse(); var chunkCount = 0, seenRevision: UInt64
    let limbs: UnsafeMutablePointer<Limb>; var limbCount = 0
    var giants: [Giant] = []
    let map: FoeMap
    var tally = Tally()
    /// Whom the hand holds, and who still falls from it. `top`: the highest they have been.
    private struct Held { let row: Int, generation: UInt32; var top: Float }
    private var held: Held?, falling: [Held] = []
    /// How fast a hand can carry anybody, in units per second.
    private static let haste: Float = 14
    /// One shared goal at the thickest crowds of the living, renewed every few seconds. Two lists take turns, so nothing is copied.
    private(set) var prey: GoalID?
    private var crowds: [SIMD3<Float>] = [], others: [SIMD3<Float>] = []

    /// Everyone is in exactly one of the first four; the rest only ever count up.
    struct Tally: Equatable {
        var healthy = 0, bitten = 0, horde = 0, fallen = 0
        var shots = 0, hits = 0, above = 0, friendly = 0, bites = 0, turned = 0, removed = 0, recovered = 0, held = 0
        var heads = 0, severed = 0, pulled = 0, dragged = 0
        /// The city's own people struck down, and whoever a kind god raised or cured.
        var lost = 0, healed = 0
    }

    init(capacity: Int, low: SIMD2<Float>, high: SIMD2<Float>, revision: UInt64) {
        self.capacity = capacity; seenRevision = revision; giants.reserveCapacity(8)
        flyers = Self.zeroed(capacity); fresh = Self.zeroed(capacity); dolls = Self.zeroed(Self.maxDolls); joints = Self.zeroed(Self.maxDolls * 2 * Doll.points)
        chunks = .allocate(capacity: Self.maxChunks); limbs = Self.zeroed(Self.maxLimbs)
        minds = Self.zeroed(capacity); rounds = Self.zeroed(Self.maxRounds); strikes = Self.zeroed(Self.maxRounds); strain = Self.zeroed(Self.strains)
        cuts = .allocate(capacity: Self.maxCuts); squads = Self.zeroed(Self.maxSquads); armed = Self.zeroed(capacity); busy = Self.zeroed(capacity)
        map = FoeMap(low: low, high: high); crowds.reserveCapacity(Self.crowdLimit); others.reserveCapacity(Self.crowdLimit)
    }
    deinit {
        minds.deallocate(); rounds.deallocate(); strikes.deallocate(); strain.deallocate(); cuts.deallocate(); squads.deallocate(); armed.deallocate(); busy.deallocate()
        flyers.deallocate(); fresh.deallocate(); dolls.deallocate(); joints.deallocate(); chunks.deallocate(); limbs.deallocate()
    }
    static func zeroed<T>(_ n: Int) -> UnsafeMutablePointer<T> {
        let raw = UnsafeMutableRawPointer.allocate(byteCount: n * MemoryLayout<T>.stride, alignment: 64)
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: n * MemoryLayout<T>.stride)
        return raw.bindMemory(to: T.self, capacity: n)
    }

    var bytes: Int {
        capacity * (MemoryLayout<Mind>.stride + 16) + Self.maxRounds * (MemoryLayout<Round>.stride + MemoryLayout<Strike>.stride)
            + Self.strains * MemoryLayout<Strain>.stride + Self.maxSquads * MemoryLayout<Squad>.stride + map.bytes
            + Self.maxDolls * (MemoryLayout<Doll>.stride + 32 * Doll.points) + Self.maxChunks * MemoryLayout<Chunk>.stride + Self.maxLimbs * MemoryLayout<Limb>.stride + collapse.bytes
    }

    func fold(_ hash: UInt64, rows: Int) -> UInt64 {
        var h = WorldSim.fold(hash ^ UInt64(roundCount) << 32 ^ UInt64(squadCount), minds, rows * MemoryLayout<Mind>.stride)
        h = WorldSim.fold(h, rounds, roundCount * MemoryLayout<Round>.stride)
        h = WorldSim.fold(h, strain, Self.strains * MemoryLayout<Strain>.stride)
        return WorldSim.fold(h, squads, squadCount * MemoryLayout<Squad>.stride)
    }

    // MARK: The step

    func before(_ w: CrowdWorld) {
        let f = w.frame
        census(f)
        if f.step % 4 == 0 { map.build(f, minds) }
        if f.step % 152 == 0, tally.horde > 0 { scout(f, w) }
        if !giants.isEmpty { stride(f, w) }
        if armedCount > 0 { command(f, w.sides); aim(f, w) }
        if roundCount > 0 { fly(f, w) }
        w.perils.step(f, w)
        melee(f, w)
        roofs(f, w)
        w.windows.step(f, w)
        if w.movers.count > 0 { w.movers.strike(f, w); w.movers.tend(f, w) }
        w.movers.strand(f, w)
    }

    /// Rain washes everybody clean, a little at a time: each has their turn every eight seconds.
    func rinse(_ f: Frame) { for i in Swift.stride(from: Int(f.step & 255), to: f.rows, by: 256) where minds[i].generation == f.c.generation[i] && Float(draw(f, i, 40) % 100) < 100 * f.wet { minds[i].rinse() } }

    func after(_ w: CrowdWorld) {
        let f = w.frame
        tumble(f, w)
        scatter(f, w)
        crumble(f, w)
        rest(f, w)
        for k in 0..<min(cutCount, 6) { w.note(.edit(cuts[k].instance, cuts[k].edit)); w.sides.wounded(cuts[k].instance, cuts[k].edit, f.step) }
        if cutCount > 0 { let n = min(cutCount, 6); for k in n..<cutCount { cuts[k - n] = cuts[k] }; cutCount -= n }
    }

    private func scout(_ f: Frame, _ w: CrowdWorld) {
        swap(&crowds, &others); crowds.removeAll(keepingCapacity: true)
        let stamp = UInt32(truncatingIfNeeded: f.step) &+ 1
        // The fullest cells, no two side by side; the first living body found there stands for all.
        while crowds.count < Self.crowdLimit {
            var best = -1, most = 0
            for k in 0..<map.width * map.depth {
                let n = map.foes(k, of: 1); guard n > most else { continue }
                if map.taken[k] != stamp { most = n; best = k }
            }
            guard best >= 0 else { break }
            let bx = best % map.width, by = best / map.width
            for y in max(0, by - 2)...min(map.depth - 1, by + 2) { for x in max(0, bx - 2)...min(map.width - 1, bx + 2) { map.taken[y * map.width + x] = stamp } }
            let p = map.low + (SIMD2(Float(best % map.width), Float(best / map.width)) + 0.5) * Self.mapCell; var at: SIMD3<Float>?
            f.grid.near(p, Self.mapCell / 2 - 0.01) { j in
                guard side(f, j) != 1, f.c.flags[j].isDisjoint(with: [.limp, .stray, .airborne]) else { return true }
                // To somebody on a roof the way ends at the door below.
                if RoofView.isUp(f.c.goal[j]) { let door = w.staff[RoofView.roof(f.c.goal[j])].door; at = door >= 0 ? w.spots[door].at : nil; return at == nil }
                at = SIMD3(f.c.place[j].x, f.c.place[j].y, f.c.height[j]); return false
            }
            guard let at else { continue }
            crowds.append(at)
        }
        guard !crowds.isEmpty else { return }
        if let prey { w.paths.move(prey, to: crowds) } else { prey = w.paths.goal(crowds); w.paths.prepare(prey!, .person) }
    }

    /// New rows get a clean mind, and everyone is counted.
    private func census(_ f: Frame) {
        let c = f.c; var t = tally
        t.healthy = 0; t.bitten = 0; t.horde = 0; t.fallen = 0; armedCount = 0; busyCount = 0
        for i in 0..<f.rows {
            let flags = c.flags[i]
            guard flags.contains(.alive), Self.isPerson(c.kind[i]), !f.isOwn(i) else { continue }
            if minds[i].generation != c.generation[i] { greet(f, i) }
            if c.posture[i] == .dead { t.fallen += 1; busy[busyCount] = Int32(i); busyCount += 1; continue }
            let horde = f.traits[Int(c.kind[i].rawValue)].infected
            if horde, c.infection[i] == 255, minds[i].turned == 0 { t.turned += 1; turn(f, i) }
            if horde { t.horde += 1 } else if c.infection[i] > 0 { t.bitten += 1 } else { t.healthy += 1 }
            if !horde, Self.isArmed(c.kind[i]), !flags.contains(.limp) { armed[armedCount] = Int32(i); armedCount += 1 }
            if minds[i].act != .none || (horde && (flags.contains(.fighting) || minds[i].has(Mind.legs))) { busy[busyCount] = Int32(i); busyCount += 1 }
        }
        tally = t
    }

    /// The bite has run its course: whoever this was now belongs to the horde. Their row and home stay.
    private func turn(_ f: Frame, _ i: Int) {
        letGo(f, i)
        let g = minds[i].generation, own = minds[i].side; minds[i] = Mind(); minds[i].generation = g; minds[i].side = own; minds[i].turned = 1
        f.c.flags[i].remove([.ordered, .holding]); f.c.health[i] = 255
    }

    func greet(_ f: Frame, _ i: Int) {
        var m = Mind(); m.generation = f.c.generation[i]; m.post = f.c.place[i]
        m.magazine = Arm.of(f.c.kind[i]).magazine
        // One in eight has lost its legs long ago.
        if f.c.kind[i] == .zombie, Keyed.mix(f.keyed.bits(i, m.generation, 0, .look)) & 7 == 0 { m.marks = Mind.legs }
        minds[i] = m
        if Self.isArmed(f.c.kind[i]) { f.c.flags[i].insert([.holding, .ordered]) }
    }

    @inline(__always) static func isPerson(_ k: BodyKind) -> Bool { k.rawValue <= BodyKind.medic.rawValue }
    @inline(__always) static func isArmed(_ k: BodyKind) -> Bool { k == .rifle || k == .heavy }

    /// Whose side a body is on: 0 the city, 1 the horde, 2 a rival squad.
    @inline(__always) func side(_ f: Frame, _ i: Int) -> UInt8 { f.traits[Int(f.c.kind[i].rawValue)].infected ? 1 : minds[i].side }

    @inline(__always) func draw(_ f: Frame, _ i: Int, _ tag: UInt64) -> UInt64 { Keyed.mix(f.keyed.bits(i, f.c.generation[i], f.step, .stumble) ^ tag &* 0xA24B_AED4_963E_E407) }

    /// The row a mind has its eye on, as long as it is still the same standing body.
    @inline(__always) func target(_ f: Frame, _ i: Int) -> Int? {
        let j = Int(minds[i].target)
        guard j >= 0, f.c.generation[j] == minds[i].targetGeneration, f.c.flags[j].contains(.alive), f.c.posture[j] != .dead else { return nil }
        return j
    }
    @inline(__always) func watch(_ f: Frame, _ i: Int, _ j: Int) { minds[i].target = Int32(j); minds[i].targetGeneration = f.c.generation[j] }

    // MARK: Hurt, down and up again

    /// Takes health and shoves. The caller has already decided that it hits, and where. `along` and `at` are worked out when not given.
    func hurt(_ f: Frame, _ w: CrowdWorld, _ i: Int, _ damage: Int, push: SIMD2<Float>, _ cause: Wound, at: SIMD3<Float>? = nil, along: SIMD3<Float>? = nil, part: Part? = nil) {
        let c = f.c
        guard c.posture[i] != .dead else { return }
        let l = simd_length(push), way = along ?? (l > 1e-3 ? SIMD3(push.x, push.y, 0) / l : SIMD3(0, 0, cause == .crush ? -1 : 1)), force = Float(damage) / 100
        minds[i].bleed(damage < 40 ? 1 : 2 + damage / 80)
        remark(w, .wound(f.id(i), at: at ?? SIMD3(c.place[i].x, c.place[i].y, c.height[i] + tall(i, c) * 0.65), along: way, force: force, cause: cause), 130)
        let left = Int(c.health[i]) - damage
        if left <= 0 { fell(f, w, i, push: push); tear(f, w, i, cause, part, way, force); return }
        c.health[i] = UInt8(left)
        if minds[i].act == .climb { drop(f, i, push); return }
        c.velocity[i] += push / f.traits[Int(c.kind[i].rawValue)].mass
        let living = side(f, i) != 1
        if living, part == .leftLeg || part == .rightLeg || cause == .blast { minds[i].marks |= Mind.lame }
        // Struck hard one reels; the living also flinch from less.
        if minds[i].act != .held, minds[i].act != .hauled, minds[i].act != .mount, damage >= (living ? 20 : 30) { letGo(f, i); reel(f, i, !living && cause == .bullet ? Self.reel : damage >= 40 ? 8 : 4) }
    }

    /// Nobody is deleted: the fallen lie where they fell, and what becomes of them is decided when they have rested.
    func fell(_ f: Frame, _ w: CrowdWorld, _ i: Int, push: SIMD2<Float>) {
        let c = f.c, hung = isOnWall(f, i)
        letGo(f, i); c.health[i] = 0; c.posture[i] = .dead; c.wish[i] = .zero; c.velocity[i] = .zero
        c.flags[i].remove([.fighting, .lingering, .airborne, .stray]); c.flags[i].insert([.limp, .ordered])
        minds[i].act = .dead; minds[i].clock = 0; minds[i].grip = 0; minds[i].heat = 0; minds[i].burst = 0; minds[i].target = -1; minds[i].squad = Store.none; minds[i].marks &= Mind.shown
        if c.home[i] != Store.none, !f.traits[Int(c.kind[i].rawValue)].infected { tally.lost += 1 }
        // The bitten do not lie for long.
        minds[i].rest = UInt16((c.infection[i] > 0 && !f.traits[Int(c.kind[i].rawValue)].infected ? 200 : 600) + draw(f, i, 1) % 300)
        // Those who stand for a gigabyte are back within half a minute.
        if w.sides.group(i, c.generation[i]) != nil { minds[i].rest = UInt16(450 + draw(f, i, 1) % 450) }
        // The blow that killed carries on through the body.
        let share = 1.6 / f.traits[Int(c.kind[i].rawValue)].mass
        c.velocity[i] = push * share; c.lift[i] = simd_length(push) * share * 0.4
        lieDown(f, i, push)
        if hung { slip(f, i) }
        if freshCount < capacity { fresh[freshCount] = Int32(i); freshCount += 1 }
        w.note(.fell(f.id(i)))
    }

    /// Lets go of whoever this body holds.
    func letGo(_ f: Frame, _ i: Int) {
        guard minds[i].act == .grabbing else { return }
        if let j = target(f, i), minds[j].grip > 0 { minds[j].grip -= 1 }
        minds[i].act = .none
    }

    @inline(__always) func begin(_ f: Frame, _ i: Int, _ act: Act, _ steps: Int) { minds[i].act = act; minds[i].clock = UInt8(steps) }

    /// The fight decides where this body wants to go; the crowd still decides where it gets to.
    @inline(__always) func order(_ f: Frame, _ i: Int, _ wish: SIMD2<Float>) {
        f.c.flags[i].insert(.ordered); f.wish(i, wish, simd_length(wish))
    }
    /// Thrown off its stride. Without legs there is no stride: it stays on its belly.
    @inline(__always) func reel(_ f: Frame, _ i: Int, _ steps: Int) {
        begin(f, i, .stagger, steps); order(f, i, .zero); f.c.posture[i] = minds[i].has(Mind.legs) ? .crawling : .staggered
    }
    @inline(__always) func dismiss(_ f: Frame, _ i: Int) {
        minds[i].act = .none; if !Self.isArmed(f.c.kind[i]) { f.c.flags[i].remove(.ordered) }
    }

    /// Visitors leave the stage after a while. The city's own people get up again, cured: combat never changes how many there are.
    private func rest(_ f: Frame, _ w: CrowdWorld) {
        let c = f.c
        for k in 0..<busyCount {
            let i = Int(busy[k])
            guard c.flags[i].contains(.alive), minds[i].generation == c.generation[i], minds[i].act == .dead else { continue }
            if minds[i].rest > 0 { minds[i].rest -= 1; continue }
            if minds[i].doll != Store.none { continue }      // Still tumbling.
            if c.infection[i] > 0, !f.traits[Int(c.kind[i].rawValue)].infected {
                // Died of it, or with it: they get up on the other side.
                tally.turned += 1; let own = minds[i].side, g = c.generation[i]
                c.kind[i] = .zombie; c.infection[i] = 255; c.health[i] = 255
                c.flags[i].remove([.limp, .ordered, .holding]); c.posture[i] = .rising; c.timer[i] = 18
                minds[i] = Mind(); minds[i].generation = g; minds[i].side = own; minds[i].turned = 1
                f.settle(i); continue
            }
            if let g = w.sides.group(i, c.generation[i]) { _ = w.sides.replace(w, i, g); continue }
            if c.home[i] == Store.none { tally.removed += 1; w.remove(f.id(i)); continue }
            tally.recovered += 1
            c.kind[i] = .civilian; c.health[i] = 255; c.infection[i] = 0; c.fear[i] = 0
            c.flags[i].remove([.limp, .ordered, .holding]); c.posture[i] = .rising; c.timer[i] = 18
            let g = c.generation[i], home = minds[i].side; minds[i] = Mind(); minds[i].generation = g; minds[i].side = home
            // Back at the machine they belong to; the day lets them out again.
            if w.hasDoor(i) { w.goIn(i) } else { f.settle(i) }
        }
    }

    /// Everyone within `reach` who lies hurt or dead gets up well, and the sick who live here are themselves again.
    func heal(_ f: Frame, _ w: CrowdWorld, at p: SIMD2<Float>, reach: Float) {
        let c = f.c
        for i in 0..<f.rows where c.flags[i].contains(.alive) && !f.isOwn(i) && Self.isPerson(c.kind[i]) && c.posture[i] != .working && simd_distance_squared(c.place[i], p) < reach * reach {
            let sick = f.traits[Int(c.kind[i].rawValue)].infected, lies = c.posture[i] == .dead
            guard sick || lies || c.infection[i] > 0 || c.health[i] < 255 || minds[i].marks != 0 else { continue }
            if sick, c.home[i] == Store.none { letGo(f, i); w.remove(f.id(i)); continue }
            tally.healed += 1; letGo(f, i)
            if sick { c.kind[i] = .civilian }
            c.health[i] = 255; c.infection[i] = 0; c.fear[i] = 0; minds[i].marks = 0
            if minds[i].doll != Store.none { drop(Int(minds[i].doll)) }
            guard sick || lies || c.flags[i].contains(.limp) else { continue }
            c.flags[i].remove([.limp, .ordered, .holding, .airborne]); c.posture[i] = .rising; c.timer[i] = 18; c.velocity[i] = .zero; c.lift[i] = 0
            let g = c.generation[i], side = minds[i].side, post = minds[i].post; minds[i] = Mind()
            minds[i].generation = g; minds[i].side = side; minds[i].post = post; minds[i].magazine = Arm.of(c.kind[i]).magazine; f.settle(i)
        }
    }

    /// Keeps whom the hand holds under it. Once let go they fly as they were moved, and a deep fall hurts.
    func carry(_ f: Frame, _ w: CrowdWorld, _ hand: Hand?) {
        let c = f.c
        func still(_ h: Held) -> Bool { h.row < f.rows && c.flags[h.row].contains(.alive) && c.generation[h.row] == h.generation && c.posture[h.row] != .dead }
        if let h = held, hand.map({ $0.row != h.row || $0.generation != UInt8(truncatingIfNeeded: h.generation) }) ?? true {
            held = nil; if still(h) { c.posture[h.row] = .down; falling.append(h) } }
        if let hand, hand.row >= 0, hand.row < f.rows { let i = hand.row
            if held == nil, UInt8(truncatingIfNeeded: c.generation[i]) == hand.generation, c.flags[i].contains(.alive), !c.flags[i].contains(.limp), Self.isPerson(c.kind[i]) || f.isOwn(i),
               [.none, .stagger, .grabbing, .windup, .recover].contains(minds[i].act), c.posture[i] != .working, c.posture[i] != .dead {
                letGo(f, i); minds[i].act = .none; held = Held(row: i, generation: c.generation[i], top: c.height[i]) }
            if let h = held, still(h), !c.flags[i].contains(.limp) {
                let way = (hand.at - SIMD3(c.place[i].x, c.place[i].y, c.height[i])) * 8, l = simd_length(way), v = l > Self.haste ? way * (Self.haste / l) : way
                c.velocity[i] = [v.x, v.y]; c.lift[i] = v.z + Frame.gravity * Frame.dt
                c.flags[i].remove([.lingering, .fighting, .stray]); c.flags[i].insert(.airborne); c.posture[i] = .grabbed; c.fear[i] = 255
                held!.top = max(h.top, c.height[i])
            } else { held = nil }
        }
        falling.removeAll { !still($0) }
        for k in falling.indices.reversed() { let i = falling[k].row, at = SIMD3(c.place[i].x, c.place[i].y, c.height[i] + 0.3)
            falling[k].top = max(falling[k].top, c.height[i])
            guard c.height[i] - f.solids.support(at).z < 0.35, c.lift[i] <= 0 else { continue }
            let fall = falling[k].top - c.height[i]; falling.remove(at: k)
            if fall > 2.5 { hurt(f, w, i, Int(min(400, (fall - 2.5) * 70)), push: .zero, .crush) } }
    }

    /// The theatre is over: nobody holds, aims or lies about.
    func calm(_ f: Frame, _ w: CrowdWorld) {
        roundCount = 0; squadCount = 0; cutCount = 0; collapse.clear(); dollCount = 0; chunkCount = 0; limbCount = 0; freshCount = 0
        for g in giants { w.remove(g.id) }; giants.removeAll(keepingCapacity: true)
        strain.withMemoryRebound(to: UInt8.self, capacity: Self.strains * MemoryLayout<Strain>.stride) { $0.update(repeating: 0, count: Self.strains * MemoryLayout<Strain>.stride) }
        if w.folk.isOn {
            for i in 0..<f.rows where f.isOwn(i) && f.c.flags[i].contains(.alive) && minds[i].doll != Store.none { minds[i].doll = Store.none
                if minds[i].act != .dead { minds[i].act = .none; f.c.flags[i] = [.alive, .ordered]; f.c.posture[i] = .down; f.c.timer[i] = 20 } }
        }
        for i in 0..<f.rows where f.c.flags[i].contains(.alive) && f.c.posture[i] != .working && !f.isOwn(i) {
            if f.c.flags[i].contains(.limp) || f.c.posture[i] == .grabbed || f.c.posture[i] == .feeding || f.c.posture[i] == .dead { f.c.posture[i] = .rising; f.c.timer[i] = 18; f.c.health[i] = 255; f.c.flags[i].remove(.limp); f.settle(i) }
            f.c.flags[i].remove([.ordered, .limp]); f.c.health[i] = 255
            let g = f.c.generation[i]; minds[i] = Mind(); minds[i].generation = g; minds[i].post = f.c.place[i]; minds[i].magazine = Arm.of(f.c.kind[i]).magazine
        }
    }
}

extension Frame {
    @inline(__always) func id(_ i: Int) -> BodyID { BodyID(index: UInt32(i), generation: c.generation[i]) }
    /// Direction a body faces.
    @inline(__always) func facing(_ i: Int) -> SIMD2<Float> { let a = Float(c.yaw[i]) * (2 * .pi / 65536); return SIMD2(cos(a), sin(a)) }

    /// Rows whose bins lie within `r` of the segment, bin row by bin row. A body near a bin's edge is visited once.
    @inline(__always) func along(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ r: Float, _ visit: (Int) -> Void) {
        let p = a - grid.origin, q = b - grid.origin
        let y0 = max(0, Int(min(p.y, q.y) - r)), y1 = min(grid.depth - 1, Int(max(0, max(p.y, q.y) + r)))
        guard y0 <= y1 else { return }
        let d = q - p, steep = abs(d.y) > 1e-5 ? d.x / d.y : 0
        for y in y0...y1 {
            // The part of the segment that passes this row of bins, widened by r on both sides.
            var u = min(p.x, q.x), v = max(p.x, q.x)
            if steep != 0 {
                let e = p.x + (Float(y) - r - p.y) * steep, g = p.x + (Float(y) + 1 + r - p.y) * steep
                u = max(u, min(e, g)); v = min(v, max(e, g))
            }
            let x0 = max(0, Int(u - r)), x1 = min(grid.width - 1, Int(max(0, v + r)))
            guard x0 <= x1 else { continue }
            var k = Int(grid.starts[y * grid.width + x0]); let end = Int(grid.starts[y * grid.width + x1 + 1])
            while k < end { visit(Int(grid.order[k])); k += 1 }
        }
    }
}

/// Who is roughly where, on four-unit cells: enough to look for a foe without asking every body.
final class FoeMap {
    let low: SIMD2<Float>, width, depth: Int
    /// Bodies in the cell: (armed of the city, horde, armed rivals, unarmed living).
    let count: UnsafeMutablePointer<SIMD4<UInt16>>
    let taken: UnsafeMutablePointer<UInt32>
    /// See `Dread`: (nearest cell of the horde, bearing away, height of that cell's or `none`), first for the street, then for those
    /// on walls and roofs; and the horde of each cell in the same two layers: (how many, height).
    private let fears: UnsafeMutablePointer<SIMD4<Float>>, horde: UnsafeMutablePointer<SIMD2<Float>>; private var isFeared = false
    var dread: Dread { Dread(low: low, width: width, depth: depth, cells: fears, isThere: isFeared) }
    init(low: SIMD2<Float>, high: SIMD2<Float>) {
        self.low = low; width = Int(((high.x - low.x) / Life.mapCell).rounded(.up)); depth = Int(((high.y - low.y) / Life.mapCell).rounded(.up))
        count = Life.zeroed(width * depth); taken = Life.zeroed(width * depth); fears = Life.zeroed(2 * width * depth); horde = Life.zeroed(2 * width * depth)
    }
    deinit { count.deallocate(); taken.deallocate(); fears.deallocate(); horde.deallocate() }
    var bytes: Int { width * depth * 60 }

    @inline(__always) func cell(_ p: SIMD2<Float>) -> SIMD2<Int> {
        let q = (p - low) / Life.mapCell
        return SIMD2(min(width - 1, max(0, Int(q.x))), min(depth - 1, max(0, Int(q.y))))
    }
    func build(_ f: Frame, _ minds: UnsafeMutablePointer<Mind>) {
        count.update(repeating: .zero, count: width * depth); if isFeared { horde.update(repeating: .zero, count: 2 * width * depth) }
        for i in 0..<f.rows where f.c.flags[i].contains(.alive) && !f.isOwn(i) && Life.isPerson(f.c.kind[i]) && (!f.c.flags[i].contains(.limp) || f.c.posture[i] == .climbing) {
            let q = cell(f.c.place[i]), k = q.y * width + q.x
            if f.traits[Int(f.c.kind[i].rawValue)].infected {
                let e = RoofView.isUp(f.c.goal[i]) || f.c.posture[i] == .climbing ? width * depth + k : k
                count[k].y &+= 1; horde[e] = [horde[e].x + 1, f.c.height[i]]
            }
            else if Life.isArmed(f.c.kind[i]) { if minds[i].side == 2 { count[k].z &+= 1 } else { count[k].x &+= 1 } }
            else { count[k].w &+= 1 }
        }
        frighten()
    }
    private func frighten() {
        let n = width * depth
        if isFeared { fears.update(repeating: .zero, count: 2 * n); isFeared = false }
        // First the sum of the ways away, and the nearest cell by its number; bearings at the end.
        for h in 0..<2 * n where horde[h].x > 0 {
            isFeared = true; let k = h % n, layer = h - k, x = k % width, y = k / width, much = min(12, horde[h].x)
            for v in max(0, y - Dread.reach)...min(depth - 1, y + Dread.reach) { for u in max(0, x - Dread.reach)...min(width - 1, x + Dread.reach) {
                let d = SIMD2(Float(u - x), Float(v - y)), l2 = simd_length_squared(d), e = layer + v * width + u; guard l2 <= Float(Dread.reach * Dread.reach) else { continue }
                let near = SIMD2(Float(Int(fears[e].w) % width), Float(Int(fears[e].w) / width)), own = SIMD2(Float(u), Float(v))
                if fears[e].z == 0 || l2 < simd_length_squared(near - own) { fears[e].w = Float(k) }
                let push = d * (much / (1 + l2 * l2.squareRoot())); fears[e].x += push.x; fears[e].y += push.y; fears[e].z += much
            } }
        }
        guard isFeared else { return }
        for e in 0..<2 * n {
            guard fears[e].z > 0 else { fears[e].w = Dread.none; continue }
            let k = Int(fears[e].w), at = low + (SIMD2(Float(k % width), Float(k / width)) + 0.5) * Life.mapCell
            fears[e] = SIMD4(at.x, at.y, atan2(fears[e].y, fears[e].x), horde[e / n * n + k].y)
        }
    }
    @inline(__always) func foes(_ k: Int, of side: UInt8) -> Int {
        let n = count[k]
        return side == 0 ? Int(n.y) + Int(n.z) : (side == 1 ? Int(n.x) + Int(n.z) + Int(n.w) : Int(n.x) + Int(n.y))
    }
    /// Cells with foes of `side`, nearest ring first. Return false to stop.
    @inline(__always) func search(_ p: SIMD2<Float>, _ side: UInt8, rings: Int, _ visit: (SIMD2<Int>, Int) -> Bool) {
        let c = cell(p)
        for r in 0...rings {
            for y in max(0, c.y - r)...min(depth - 1, c.y + r) {
                let edge = abs(y - c.y) == r
                var x = c.x - r
                while x <= c.x + r {
                    if x >= 0, x < width { let n = foes(y * width + x, of: side); if n > 0, !visit(SIMD2(x, y), r) { return } }
                    x += edge || r == 0 ? 1 : 2 * r
                }
            }
        }
    }
}
