import simd
import VoxelEngine

// What a second mind beside the city may know of the living and do to them. `CrowdWorld` answers it; `GodWorld` asks.
// Everything here is called on the simulation's queue, between two steps.

/// One living or dead body as the companion sees it.
public struct Being: Sendable {
    public var id: BodyID, kind: BodyKind, place, velocity: SIMD3<Float>, health: Float, posture: Posture, look: UInt16
    /// Its machine's place in `Truth.machines`, for whoever lives in one.
    public var home: Int?
    /// Indoors it is not drawn and cannot be touched.
    public var isIndoors = false
    public var isDead: Bool { posture == .dead }
    public init(id: BodyID, kind: BodyKind, place: SIMD3<Float>, velocity: SIMD3<Float> = .zero, health: Float = 1, posture: Posture = .standing, look: UInt16 = 0, home: Int? = nil) {
        (self.id, self.kind, self.place, self.velocity, self.health, self.posture, self.look, self.home) = (id, kind, place, velocity, health, posture, look, home) }
}
/// What a body is told to do instead of what it would do by itself.
public enum Errand: Sendable, Equatable {
    case go(SIMD3<Float>, run: Bool), stay, sleep, follow(BodyID), attack(BodyID), flee(SIMD3<Float>)
    /// Goes there and strikes whatever stands there: a wall, a nest, a door.
    case strike(SIMD3<Float>)
    /// Kneels over a body and feeds on it; holds somebody and drinks.
    case feed(BodyID), drink(BodyID)
    /// Under somebody's hand: walk this way, in units per second.
    case steer(SIMD2<Float>)
}
/// How one body differs from its kind. 1 is as usual.
public struct Tuning: Sendable, Equatable { public var pace: Float = 1, strength: Float = 1, armour: Float = 1, isShielded = false, size: Float = 1
    /// Size within the current age's model. The child already has shorter limbs.
    public var modelSize: Float = 1
    /// Texels covered by one drawn walk and run cycle. Zero for swimmers, flyers and the live city.
    public var travel = SIMD2<Float>.zero, hops = false
    /// Arm's length of its blows, and what flies when it strikes from afar.
    public var reach: Float = 1, shot: Shot?
    public func weapon(for kind: BodyKind) -> Shot? { shot ?? Nature.all[Int(kind.rawValue)].shot }
    public var accuracy: Float = 1, care: Float = 1, importance: Float = 1, distance: Float = 0
    public var kin: UInt32 = 0, friend: BodyID?
    /// Laid over its colours, 0xRRGGBB, and how much of it, 0...1; and light of its own.
    public var tint: UInt32 = 0xFFFFFF, tinted: Float = 0, glow: Float = 0
    /// What it wears and what is forged on it, 0xRRGGBB; 0 leaves both to its cloth. And what its hands are at while nothing else is going on: working or seated in place, carrying under way.
    public var coat: UInt32 = 0, metal: UInt32 = 0, manner: Posture?
    /// Leaves the ground.
    public var hover: Float = 0
    /// How much more it takes to kill it by the crowd's own blows and shots: its full health in hundreds.
    public var life: Float = 1
    public init(pace: Float = 1, strength: Float = 1, armour: Float = 1, isShielded: Bool = false, size: Float = 1) { (self.pace, self.strength, self.armour, self.isShielded, self.size, self.modelSize) = (pace, strength, armour, isShielded, size, size) } }

/// What can fly from somebody to somewhere.
public enum Shot: UInt8, Sendable, Codable, CaseIterable { case arrow, stone, bolt, fireball, ice, orb, spark, acid, web, nut, bubble, cog, beam, snowball, bone, bottle, bullet, shell, spear, bomb }

public protocol Populace: AnyObject {
    /// Who struck this one last, if the crowd knows: it fights by itself, and its wounds do not say.
    func striker(of id: BodyID) -> BodyID?
    /// How much of the blood is shown and how much comes off: 0 nothing, 1 some, 2 everything.
    func setGore(_ level: UInt8)
    /// Rows in use, some of them empty.
    var rows: Int { get }
    func being(_ row: Int) -> Being?
    /// Nil once it is gone. The dead stay for a while.
    func being(_ id: BodyID) -> Being?
    /// Everybody out of doors within `r`, in a fixed order. Return false to stop.
    func near(_ p: SIMD2<Float>, _ r: Float, _ visit: (Being) -> Bool)
    /// Where somebody could stand, at or near this point. Nil: water, wall or the edge of the world.
    func footing(near p: SIMD2<Float>) -> SIMD3<Float>?
    func spawn(_ kind: BodyKind, at p: SIMD3<Float>, look: UInt16) -> BodyID?
    /// A saved body already has its height and health. Do not search for a new home.
    func reopen(_ kind: BodyKind, at p: SIMD3<Float>, look: UInt16, health: Float) -> BodyID?
    /// Gone at once, without a trace.
    func remove(_ id: BodyID)
    /// It becomes another kind and stays the same body.
    func turn(_ id: BodyID, into kind: BodyKind, look: UInt16)
    /// `amount`: the share of a full life. `push` in units per second.
    func hurt(_ id: BodyID, _ amount: Float, push: SIMD3<Float>, cause: Wound)
    /// Raises the dead as well, if `amount` is more than 0.
    func heal(_ id: BodyID, _ amount: Float)
    /// Takes a part off, with everything that shows of it. Brass can replace it: `restore`.
    func sever(_ id: BodyID, _ part: Part, velocity: SIMD3<Float>)
    func restore(_ id: BodyID, _ part: Part)
    /// Parts that are gone, by `Part.mark`.
    func lost(_ id: BodyID) -> UInt16
    /// Something flies; whoever it meets is hurt by `harm`, and `SimEvent.impact` tells where it ended.
    func shoot(_ shot: Shot, from a: SIMD3<Float>, to b: SIMD3<Float>, by id: BodyID?, harm: Float)
    /// Scripted payloads travel with the missile, not a timer or target lock.
    func send(_ shot: Shot, from a: SIMD3<Float>, to b: SIMD3<Float>, by id: BodyID?, target: BodyID?, camp: UInt16, radius: Float, land: any Landing) -> Bool
    /// Out of sight and reach: indoors, aboard, buried.
    func hide(_ id: BodyID, _ isHidden: Bool)
    func place(_ id: BodyID, at p: SIMD3<Float>)
    func launch(_ id: BodyID, _ velocity: SIMD3<Float>)
    /// Nil gives it back its own will.
    func order(_ id: BodyID, _ errand: Errand?)
    func tune(_ id: BodyID, _ tuning: Tuning)
    /// Bodies of two camps at war attack each other on sight. 0 is nobody's camp.
    func enlist(_ id: BodyID, camp: UInt16)
    func setWar(_ a: UInt16, _ b: UInt16, _ on: Bool)
    /// A new building or tower, or its ruin: solid and walked around like any other. Goes through `CompanionNews.scene`; this only asks whether the place is free.
    func isFree(_ low: SIMD2<Float>, _ high: SIMD2<Float>) -> Bool
}

/// What the companion wants shown and done after a step.
public struct CompanionNews: Sendable {
    /// Models and instances of its own, numbered from `CompanionNews.numbers`, and patches of ground.
    public var scene: [SceneChange] = [], cues: [Cue] = []
    /// All there are now; nil: as before. The app's own are kept apart and drawn with them.
    public var plumes: [Plume]?, lights: [Light]?
    public static let numbers: ClosedRange<InstanceID> = 0xFFFE_0000_0000_0000...0xFFFE_FFFF_FFFF_FFFF
    public init() {}
}
/// Lives beside the crowd and is stepped with it, on the same queue.
public protocol Companion: AnyObject, Sendable {
    /// Seconds of the city that pass each second: 0 stands still, up to 10.
    var haste: Double { get }
    /// After every step of the crowd. `events` are that step's.
    func step(_ people: any Populace, truth: Truth, events: [SimEvent], dt: Double) -> CompanionNews
}
public extension Populace { func striker(of id: BodyID) -> BodyID? { nil }; func setGore(_ level: UInt8) {} }
public extension Populace {
    func reopen(_ kind: BodyKind, at p: SIMD3<Float>, look: UInt16, health: Float) -> BodyID? {
        guard let id = spawn(kind, at: p, look: look) else { return nil }
        if health < 1 { hurt(id, 1 - health, push: .zero, cause: .hand) }
        return id
    }
}
