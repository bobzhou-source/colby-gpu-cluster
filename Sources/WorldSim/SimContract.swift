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
}
/// Who can walk where: one clearance map per class.
public enum SizeClass: UInt8, Sendable, CaseIterable { case person, vehicle, giant }

public enum Posture: UInt8, Sendable { case standing, walking, running, aiming, striking, staggered, grabbed, down, rising, climbing, wading, seated, working, dead }

/// What the scheduler and the clock tell the world. The simulation may read these and never write them.
public struct Truth: Sendable, Equatable {
    public enum Site: UInt8, Sendable { case busy, partial, free, closed, down, unknown }
    public struct Machine: Sendable, Equatable {
        public var id: UInt32, site: Site, load: Float, residents: Int, low, high: SIMD3<Float>
        public init(id: UInt32, site: Site, load: Float, residents: Int, low: SIMD3<Float>, high: SIMD3<Float>) {
            (self.id, self.site, self.load, self.residents, self.low, self.high) = (id, site, load, residents, low, high) }
    }
    public var machines: [Machine] = [], night: Float = 0, rain: Float = 0, reduceMotion = false
    public init() {}
}

/// Theatre the app may start. Never derived from, and never written back to, a machine's real state.
public enum Cue: Sendable, Equatable {
    case outbreak(at: SIMD3<Float>, count: Int), kaiju(target: UInt32), fire(at: SIMD3<Float>), crash(at: SIMD3<Float>)
    case saucer(at: SIMD3<Float>), calm
}

public struct SimInput: Sendable { public var truth: Truth, cues: [Cue]
    public init(truth: Truth, cues: [Cue] = []) { (self.truth, self.cues) = (truth, cues) } }

/// One body as the view needs it after a step.
public struct BodyPose: Sendable, Equatable {
    public var id: BodyID, kind: BodyKind, posture: Posture, position: SIMD3<Float>, yaw: Float, phase: Float, health: Float
    /// Ragdoll points when down, else empty.
    public var points: [SIMD3<Float>] = []
    public init(id: BodyID, kind: BodyKind, posture: Posture, position: SIMD3<Float>, yaw: Float, phase: Float = 0, health: Float = 1) {
        (self.id, self.kind, self.posture, self.position, self.yaw, self.phase, self.health) = (id, kind, posture, position, yaw, phase, health) }
}

/// Things that happened during a step, for pictures, sound and tooltips.
public enum SimEvent: Sendable, Equatable {
    case shot(from: SIMD3<Float>, to: SIMD3<Float>, hit: Bool), strike(at: SIMD3<Float>, force: Float), fell(BodyID)
    case edit(InstanceID, Edit), splash(at: SIMD3<Float>), step(at: SIMD3<Float>, mass: Float), born(BodyID), gone(BodyID)
}

/// The bricks as the simulation sees them. Implemented by the engine; tests use simple boxes.
public protocol Solids: WorldQuery {
    /// First solid along a segment, its material and the surface normal.
    func trace(from a: SIMD3<Float>, to b: SIMD3<Float>) -> (point: SIMD3<Float>, normal: SIMD3<Float>, material: Material, instance: InstanceID)?
    /// Push a capsule out of solids; nil when it is free already.
    func depenetrate(_ foot: SIMD3<Float>, radius: Float, height: Float) -> SIMD3<Float>?
    func water(at p: SIMD2<Float>) -> Float?
    /// Rises with every edit; `dirty` lists the regions changed since `revision`.
    var revision: UInt64 { get }
    func dirty(since revision: UInt64) -> [(low: SIMD3<Float>, high: SIMD3<Float>)]
}

public protocol Pathing: AnyObject {
    /// Direction to walk from `p` toward `goal`, or nil when there is no way. Shared goals share one field.
    func heading(from p: SIMD3<Float>, goal: GoalID, size: SizeClass) -> SIMD2<Float>?
    func goal(_ points: [SIMD3<Float>]) -> GoalID
    func release(_ goal: GoalID)
    func refresh(_ solids: any Solids, budget: Double)
}
public struct GoalID: Hashable, Sendable { public let raw: UInt32; public init(raw: UInt32) { self.raw = raw } }

public protocol Simulation: AnyObject {
    /// Advance one fixed step of 1/30 s.
    func step(_ input: SimInput)
    var poses: [BodyPose] { get }
    var events: [SimEvent] { get }
    /// Equal for equal histories; the determinism tests compare it every step.
    var stateHash: UInt64 { get }
    /// Move to a plausible present after `seconds` unseen, without replaying them.
    func wake(after seconds: Double, input: SimInput)
}
