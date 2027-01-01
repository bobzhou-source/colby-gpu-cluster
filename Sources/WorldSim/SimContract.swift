import simd
import VoxelEngine

// The agreement between the simulation's parts and with the app. World units and seconds; +z is up.

/// A row in the store. The generation makes a stale handle answer "gone" instead of naming a newcomer.
public struct BodyID: Hashable, Sendable, Comparable {
    public let index: UInt32, generation: UInt32
    public init(index: UInt32, generation: UInt32) { (self.index, self.generation) = (index, generation) }
    public static func < (a: Self, b: Self) -> Bool { (a.index, a.generation) < (b.index, b.generation) }
}

public enum BodyKind: UInt8, Sendable, CaseIterable {
    case civilian, worker, dog, zombie, runner, rifle, heavy, hazmat, firefighter, medic
    case car, truck, helicopter, boat, golem, kaiju, saucer, limb, debris, round
    // From here on only the God Box has them. Animals:
    case cat = 32, hen, rabbit, monkey, fox, sheep, cow, armadillo, raccoon, wolf, bear, rhino, buffalo, hyena, rat, alpaca, capybara, goat, penguin, ostrich
    case crab, scorpion, turtle, crocodile, snake, frog, piranha, seal, bee, butterfly, beetle, grasshopper, fly, crow, boar, deer, koi, bat
    // Peoples, who build and quarrel like the townsfolk:
    case orc = 72, elf, dwarf, mossfolk, tidefolk, brassfolk, lanternfolk, ravenfolk, corgifolk
    case catfolk, henfolk, rabbitfolk, monkeyfolk, foxfolk, sheepfolk, cowfolk, armadillofolk, unicornfolk, wolffolk, bearfolk, rhinofolk, buffalofolk, hyenafolk, ratfolk
    case alpacafolk, capybarafolk, goatfolk, penguinfolk, crabfolk, scorpionfolk, turtlefolk, crocodilefolk, snakefolk, frogfolk, piranhafolk, sealfolk, beetlefolk
    case candyfolk, garlicfolk, lemonfolk, etchfolk, petalfolk, crystalfolk
    // Monsters, spirits, the gifted and the wicked:
    case snapbud = 124, prismblade, snailvine, cloveling, marshmaw, etchblob, bandit, snowman, hexer, lamplighter, necromancer, gardener, debugger, frostling, emberling, edgeling, alien, skeleton
    case fleshbeast, manyeyes, pumpkinling, assembler, wyrm, fairy, unicorn, rudeSkull, fireSkull, fireElemental, ghost, antBlue, antGreen, antBlack, antRed, sandSpider, worm, intern
    case handOfGod, giantCrab, giftbot, vampire, werewolf, mummy, banshee, gargoyle, mimic, witch, siren
    // the city's own:
    case mossling, tidespawn, courtier, spark, rustmite, coolantSlug, fanbird, cableSnake, clockGoose, sweeper, drone, inkbeast, paperling, tumbler, walkingTree, walkingHouse, gliderling
    // what an infection makes of somebody:
    case glitched, mycel
    // what walks at night:
    case wendigo, ghoul, shapeshifter, hoppingVampire, foxSpirit, headlessRider, fleshGolem, lich, scarecrow, hag, yeti, kraken, gorgon, mothman, krampus, chupacabra, wraith, plagueDoctor, leech, mosquito
    case fishingBoat, tradeBoat, ferryBoat
    case deepOne, yellowKing
    /// Only in the God Box.
    public var isOfTheRealm: Bool { rawValue >= 32 }
}
/// Who can walk where: one clearance map per class.
public enum SizeClass: UInt8, Sendable, CaseIterable { case person, vehicle, giant }

public enum Posture: UInt8, Sendable { case standing, walking, running, aiming, striking, staggered, grabbed, down, rising, climbing, wading, seated, working, dead
    /// Without a leg to stand on, pulling itself along by the arms. On the ground against its will: held down and struggling
    /// (`phase` runs), or dragged away by a comrade (`phase` stands still).
    case crawling, pinned
    /// One of the horde on its knees over a fallen soldier, facing the body: `phase` runs while it tears and chews, and stands
    /// still while it looks up.
    case feeding
    /// One of the horde going up over the others, bent forward with its hands on whoever is in front.
    case scrambling
    /// In bed, and under way with both arms full.
    case sleeping, carrying }

/// What did the hurting.
public enum Wound: UInt8, Sendable { case bullet, bite, claw, blast, crush
    // Only in the God Box:
    case burn, frost, etch, shock, sickness, drowning, hunger, age, drained, curse, hand }
/// What a body can lose. `waist` is everything above the belt.
public enum Part: UInt8, Sendable, CaseIterable { case head, leftArm, rightArm, leftLeg, rightLeg, waist
    /// Its bit in `CrowdPose.reserved`.
    public var mark: UInt16 { 1 << UInt16(rawValue) } }
/// What a round struck instead of a body.
public enum Stuff: UInt8, Sendable { case stone, wood, metal, glass, soil, water }

/// What the scheduler and the clock tell the world. The simulation may read these and never write them.
public struct Truth: Sendable, Equatable {
    public enum Site: UInt8, Sendable { case busy, partial, free, closed, down, unknown }
    public struct Machine: Sendable, Equatable {
        /// `residents` is the machine's memory in whole gigabytes: one person each. `atWork` is the part in use.
        public var id: UInt32, site: Site, load: Float, residents, atWork: Int, low, high: SIMD3<Float>
        public init(id: UInt32, site: Site, load: Float, residents: Int, atWork: Int, low: SIMD3<Float>, high: SIMD3<Float>) {
            (self.id, self.site, self.load, self.low, self.high) = (id, site, load, low, high)
            (self.residents, self.atWork) = (residents, atWork) }
    }
    /// Memory a job holds on a machine and does nothing with: a zombie for every gigabyte. Only what was measured as idle.
    public struct Held: Sendable, Equatable { public var job: UInt64, machine: UInt32, gigabytes: Int, mine: Bool
        public init(job: UInt64, machine: UInt32, gigabytes: Int, mine: Bool) { (self.job, self.machine, self.gigabytes, self.mine) = (job, machine, gigabytes, mine) } }
    /// Memory a job is waiting for because there is no room or others come first: a soldier for every gigabyte.
    public struct Waiting: Sendable, Equatable { public var job: UInt64, gigabytes: Int, mine: Bool
        public init(job: UInt64, gigabytes: Int, mine: Bool) { (self.job, self.gigabytes, self.mine) = (job, gigabytes, mine) } }
    /// A job that ended badly. Each is acted on once, however long it stays listed.
    public struct Ended: Sendable, Equatable { public enum Kind: UInt8, Sendable { case outOfMemory, crash, timeout }
        public var job: UInt64, machine: UInt32, kind: Kind
        public init(job: UInt64, machine: UInt32, kind: Kind) { (self.job, self.machine, self.kind) = (job, machine, kind) } }
    public var machines: [Machine] = [], night: Float = 0, rain: Float = 0, snow: Float = 0, reduceMotion = false
    /// Empty when nothing fresh was measured: never a guess.
    public var held: [Held] = [], waiting: [Waiting] = [], ended: [Ended] = []
    public init() {}
}

/// Theatre the app may start. Never derived from, and never written back to, a machine's real state.
public enum Cue: Sendable, Equatable {
    case outbreak(at: SIMD3<Float>, count: Int), kaiju(target: UInt32), fire(at: SIMD3<Float>), crash(at: SIMD3<Float>)
    case saucer(at: SIMD3<Float>), soldiers(at: SIMD3<Float>, facing: SIMD2<Float>, count: Int), calm
    /// Whoever lies hurt or dead within `reach` gets up well again, and the city's own sick are cured. Visitors among the sick leave.
    case heal(at: SIMD3<Float>, reach: Float)
}

/// Somebody held up by a hand, and where the hand is. Letting go lets them fly on as the hand moved them.
public struct Hand: Sendable, Equatable { public var row: Int, generation: UInt8, at: SIMD3<Float>
    public init(row: Int, generation: UInt8, at: SIMD3<Float>) { (self.row, self.generation, self.at) = (row, generation, at) } }

public struct SimInput: Sendable { public var truth: Truth, cues: [Cue]
    public init(truth: Truth, cues: [Cue] = []) { (self.truth, self.cues) = (truth, cues) } }

/// One body of the crowd as the GPU reads it: 16 bytes, one buffer per step, interpolated by row and generation.
/// The place in the buffer is the row. A `generation` of zero is an empty row; living bodies never have it.
public struct CrowdPose: Sendable, Equatable {
    /// World position in 1/64 unit; z likewise.
    public var x, y, z: Int16
    public var yaw, phase: UInt8
    public var kind: BodyKind, posture: Posture
    /// Clothing and build, fixed for a body's whole life.
    public var look: UInt16
    /// A row of kind `limb` is a part torn off: `health` holds which `Part` in bits 0-2 and the raw kind of whoever lost it in bits
    /// 4-7, `look` is that body's, `phase` how far it has tumbled.
    public var health, generation: UInt8
    /// Bits 0-5: lost parts, see `Part.mark`; one zombie in eight has no legs from the start. Bits 8-11: how bloody, 0 to 15.
    /// Bits 12-14: how far a fallen soldier is eaten, 0 to 7, never less until it rises whole. The rest is zero.
    public var reserved: UInt16 = 0
    public var blood: Int { Int(reserved >> 8 & 15) }
    public var eaten: Int { Int(reserved >> 12 & 7) }
    public func lost(_ part: Part) -> Bool { reserved & part.mark != 0 }
}

/// Extra detail for the few bodies near the camera or fighting in view.
public struct BodyDetail: Sendable, Equatable {
    public var id: BodyID, aim: SIMD3<Float>?, points: [SIMD3<Float>]
    public init(id: BodyID, aim: SIMD3<Float>? = nil, points: [SIMD3<Float>] = []) { (self.id, self.aim, self.points) = (id, aim, points) }
}

/// Things that happened during a step, for pictures, sound and tooltips.
public enum SimEvent: Sendable, Equatable {
    case shot(from: SIMD3<Float>, to: SIMD3<Float>, hit: Bool), strike(at: SIMD3<Float>, force: Float), fell(BodyID)
    case edit(InstanceID, Edit), splash(at: SIMD3<Float>), step(at: SIMD3<Float>, mass: Float), born(BodyID), gone(BodyID)
    /// `at` is where the body was touched, `along` the unit direction of the blow. The body may already be gone when this is read.
    case wound(BodyID, at: SIMD3<Float>, along: SIMD3<Float>, force: Float, cause: Wound)
    /// The body it came off, not the part, which is a `limb` row of its own. `velocity` in units per second.
    case severed(BodyID, part: Part, at: SIMD3<Float>, velocity: SIMD3<Float>)
    /// A round that met something solid, or the water. `normal` points out of it.
    case impact(at: SIMD3<Float>, normal: SIMD3<Float>, along: SIMD3<Float>, stuff: Stuff)
    case casing(at: SIMD3<Float>, velocity: SIMD3<Float>)
    /// How a window looks from now on, told once per change. The number is its own as long as it is not `whole`.
    case pane(Int, Pane, PaneLook)
}

/// The bricks as the simulation sees them. Implemented by the engine; tests use simple boxes.
public protocol Solids: WorldQuery {
    /// First solid along a segment, its material and the surface normal.
    func trace(from a: SIMD3<Float>, to b: SIMD3<Float>) -> (point: SIMD3<Float>, normal: SIMD3<Float>, material: Material, instance: InstanceID)?
    /// Push a capsule out of solids; nil when it is free already.
    func depenetrate(_ foot: SIMD3<Float>, radius: Float, height: Float) -> SIMD3<Float>?
    /// One look: the way out of whatever presses deepest on the capsule, or nil when it is free. It may not free the body.
    func press(on foot: SIMD3<Float>, radius: Float, height: Float) -> SIMD3<Float>?
    func water(at p: SIMD2<Float>) -> Float?
    /// Rises with every edit; `dirty` lists the regions changed since `revision`.
    var revision: UInt64 { get }
    func dirty(since revision: UInt64) -> [(low: SIMD3<Float>, high: SIMD3<Float>)]
    /// Those of them where something was struck by the simulation itself. Only there may anything come down: what the app moves, swaps or
    /// shows as damaged stands as the app built it, however it seems to hang.
    func struck(since revision: UInt64) -> [(low: SIMD3<Float>, high: SIMD3<Float>)]
}

public extension Solids {
    func press(on foot: SIMD3<Float>, radius: Float, height: Float) -> SIMD3<Float>? { depenetrate(foot, radius: radius, height: height).map { $0 - foot } }
}

/// Changed only between steps. `heading` is asked from several threads at once while nothing else is called.
public protocol Pathing: AnyObject {
    /// Direction to walk from `p` toward `goal`, or nil when there is no way. Shared goals share one field.
    func heading(from p: SIMD3<Float>, goal: GoalID, size: SizeClass) -> SIMD2<Float>?
    func goal(_ points: [SIMD3<Float>]) -> GoalID
    func release(_ goal: GoalID)
    /// Continue building fields and take in edits, visiting at most `work` cells. A count, not a time: a clock would make
    /// two runs of the same input differ.
    func refresh(_ solids: any Solids, work: Int)
}
public struct GoalID: Hashable, Sendable { public let raw: UInt32; public init(raw: UInt32) { self.raw = raw } }

public protocol Simulation: AnyObject {
    /// Advance one fixed step of 1/30 s.
    func step(_ input: SimInput)
    /// Every row up to the last one in use. Valid until the next step.
    func withCrowd<R>(_ body: (UnsafeBufferPointer<CrowdPose>) -> R) -> R
    /// The same rows straight into the renderer's buffer, from several threads, done when it returns. Answers how many rows were
    /// written; empty ones among them get `generation` 0 and nothing else. The buffer needs room for every row in use.
    func writeCrowd(into buffer: UnsafeMutableBufferPointer<CrowdBody>) -> Int
    /// Where to spend detail: the camera's ground window. It may change what is drawn, never what happens.
    var focus: (low: SIMD2<Float>, high: SIMD2<Float>)? { get set }
    var details: [BodyDetail] { get }
    var events: [SimEvent] { get }
    /// Equal for equal histories; the determinism tests compare it every step.
    var stateHash: UInt64 { get }
    /// Move to a plausible present after `seconds` unseen, without replaying them.
    func wake(after seconds: Double, input: SimInput)
}

public extension Solids {
    func struck(since revision: UInt64) -> [(low: SIMD3<Float>, high: SIMD3<Float>)] { dirty(since: revision) }
}
