import CoreGraphics
import Foundation
import Metal
import simd

// The one agreement between the app and the engine. Distances are world units unless a name says texels.
// +x runs down-right on screen, +y down-left, +z up. Every view ray is parallel; yaw has 16 steps.

public typealias ModelID = String
public typealias InstanceID = UInt64

public enum Material: UInt8, Sendable, CaseIterable { case matte, stone, wood, glass, metal, slate, foliage, meadow, hardscape }

/// One authored box of a model, in model texels. Later boxes win where faces coincide.
public struct Box: Sendable, Equatable {
    public var low, high: SIMD3<Float>, normal: SIMD3<Float>?
    public var color: UInt32, material: Material, emission: UInt8, emissionGroup: UInt16, ao: UInt8
    public init(low: SIMD3<Float>, high: SIMD3<Float>, normal: SIMD3<Float>? = nil, color: UInt32, material: Material,
                emission: UInt8 = 0, emissionGroup: UInt16 = 0, ao: UInt8 = 0) {
        (self.low, self.high, self.normal, self.color) = (low, high, normal, color)
        (self.material, self.emission, self.emissionGroup, self.ao) = (material, emission, emissionGroup, ao) }
}

/// A model standing in the world. Equal instances share one set of bricks until one of them is edited.
public struct Instance: Sendable, Equatable {
    public var model: ModelID, position: SIMD3<Float>, yaw: UInt8, scale: Float
    /// Deck tilt as dz/dx, dz/dy about `position`; zero on the mainland.
    public var tilt = SIMD2<Float>.zero
    public var opacity: Float = 1, snow: UInt8 = 0
    /// One bit per emission group: which rooms and lamps of this instance are lit. Group n is bit n; group 0 always glows.
    /// A model may use groups 0...255.
    public var lit: [UInt64] = []
    /// Colour the lit glass of this instance takes; nil keeps each pane's own colour.
    public var glow: UInt32?
    public var castsShadow = true, solid = true
    /// Optional physical model in the very same local frame, e.g. a trunk without its leaves.
    /// Drawing, picking and shadows always use `model`.
    public var collision: ModelID?
    /// Ink the model's silhouette with one dark texel. Off for slabs, decals and pads.
    public var outline = true
    /// A podium or deck: its top takes lamp pools and cast shadows as the ground does, even with `shadowsOnBuildings` off.
    public var flat = false
    /// Static masks for calendar lighting. Dormant when the sky has no calendar.
    public var catchesSnow = false, deciduous = false
    /// What a click on this instance selects. Opaque to the engine.
    public var tag: UInt32 = 0
    public init(model: ModelID, position: SIMD3<Float>, yaw: UInt8 = 0, scale: Float = 1) {
        (self.model, self.position, self.yaw, self.scale) = (model, position, yaw, scale) }
}

public struct Light: Sendable, Equatable {
    public var position: SIMD3<Float>, color: UInt32, radius, intensity: Float
    /// Beam heading on the 256-step circle, or nil for a point light.
    public var beam: UInt8?
    public init(position: SIMD3<Float>, color: UInt32, radius: Float, intensity: Float, beam: UInt8? = nil) {
        (self.position, self.color, self.radius, self.intensity, self.beam) = (position, color, radius, intensity, beam) }
}

/// Everything the sky decides. The app fills it from its palette; the engine never invents weather. 0...1 unless noted.
public struct Sky: Sendable, Equatable {
    /// Unit vector toward the sun or moon, for shading.
    public var sun = SIMD3<Float>(0, 0, 1)
    /// How far a shadow reaches across the ground per unit of height. Drawn shadows are longer than `sun` alone would give.
    public var shadow = SIMD2<Float>.zero, shadowOpacity: Float = 0.3
    /// Keep contact at the feet of models and cast the crowd from its posed voxels.
    public var contactShadows = false
    /// Strengths from the app's CityLighting.Sample; `local` scales every lamp.
    public var ambient: Float = 0.54, direct: Float = 1, local: Float = 0.12
    /// The horizon's colour, 0...255, how strongly it tints the scene, and the colour of haze and empty reflections.
    public var horizon = SIMD3<Float>(244, 236, 219), tint: Float = 0, mist = SIMD3<Float>(185, 201, 198)
    public var night: Float = 0, overcast: Float = 0, wet: Float = 0, snow: Float = 0, chill: Float = 0, dread: Float = 0
    /// Lightning, 0...1.
    public var flash: Float = 0
    /// World-space lightning endpoints and individual flash levels. Empty uses the city's sky clock.
    public var bolts: [SIMD4<Float>] = []
    /// Autumn, dormant and blossom shares of the vegetation.
    public var season = SIMD3<Float>.zero
    /// Land with its own seasons: depth of winter, turning leaves, blossom (0...1 each).
    public var calendarTint = SIMD3<Float>.zero
    /// Strength of the lamps' pools on flat ground.
    public var pools: Float = 0
    /// Haze buries everything below roof height.
    public var shroud = false
    public var wind = SIMD2<Float>.zero, rain: Float = 0, snowfall: Float = 0, ash: Float = 0
    /// Whether buildings receive the sun shadows of other buildings, or only the ground does.
    public var shadowsOnBuildings = true
    public init() {}
}

/// Damage and repair. The picture, shadows, solidity and walkability all follow from the same edit.
public enum Edit: Sendable, Equatable {
    case sphere(center: SIMD3<Float>, radius: Float, char: Bool)
    case box(low: SIMD3<Float>, high: SIMD3<Float>, char: Bool)
    /// Give voxels back, lowest first; 1 restores the authored model.
    case restore(fraction: Float)
}

/// A translucent volume: smoke, steam, spray, dust, fire, magic.
public struct Plume: Sendable, Equatable {
    /// `light` is a lamp's cone: `reach` is where it has faded out, `radius` its half width at the lamp and there.
    /// `cloud` floats at `base`, `radius.x` wide, and drifts by `reach` a second between two tellings; its shadow follows below.
    public enum Kind: UInt8, Sendable { case smoke, steam, spray, dust, fire, glow, light, cloud }
    public var id: UInt64, kind: Kind, base: SIMD3<Float>, reach: SIMD3<Float>, radius: SIMD2<Float>, strength: Float, rate: Float
    /// 0 takes the kind's own colours.
    public var color: UInt32 = 0
    /// 0...1 is a single burst at that age, such as an impact; negative loops at `rate`.
    public var age: Float = -1
    /// The share of a light's `reach` after which something solid stands in its way.
    public var stop: Float = 1
    /// The city retains its original puffs. Flowing plumes can also describe a particular fuel, vortex or weather front.
    public enum Style: UInt8, Sendable {
        case classic, flow, spark, trail, whirlwind, waterspout, molten
        case rain, thunder, snow, soot, seed, stray, temper, ember, etch, solder
    }
    public var style: Style
    public init(id: UInt64, kind: Kind, base: SIMD3<Float>, reach: SIMD3<Float>, radius: SIMD2<Float>, strength: Float, rate: Float, color: UInt32 = 0, age: Float = -1, stop: Float = 1, style: Style = .classic) {
        (self.id, self.kind, self.base, self.reach, self.radius, self.strength, self.rate, self.color, self.age, self.stop, self.style) = (id, kind, base, reach, radius, strength, rate, color, age, stop, style) }
}

/// One person, animal or zombie of a crowd: 16 bytes, written by the simulation once per step and read by the GPU as is.
/// The row in the buffer is the body's identity. Crowd bodies are drawn over the kept picture; they are not solid and carry no `tag`.
public struct CrowdBody: Sendable, Equatable {
    /// 1/64 world unit.
    public var x, y, z: Int16
    /// 256 steps to a turn, and to one cycle of the pose.
    public var yaw, phase: UInt8
    /// Raw values of the simulation's own enums; the app maps them to poses.
    public var kind, posture: UInt8
    public var look: UInt16
    /// For the picture of a corpse the app puts its `CorpsePose` here.
    public var health: UInt8
    /// 0 marks an empty row. A row is blended between two steps only while its generation stays the same.
    public var generation: UInt8
    /// What a body has lost and how bloody it is; the same bits as the simulation's `CrowdPose.reserved`.
    public var flags: UInt16
    /// Where the soles are, from the body's place, and how far each is off the ground: 1/64 world unit. Below 0 where it is set lower than the body. `stands` is 0 for whoever is not on two feet, and then the pose has its own legs; bits 1 and 2 say which soles are down.
    public var leftX: Int8 = 0, leftY: Int8 = 0, rightX: Int8 = 0, rightY: Int8 = 0, leftLift: Int8 = 0, rightLift: Int8 = 0, stands: UInt8 = 0
    /// How far its knees bend under a load: 1/64 world unit.
    public var sag: UInt8 = 0
    /// How one body differs from its costume; all 0 is as dressed. Laid over its colours, 0xRRGGBB with the amount in the top byte; its own coat and its own metal, 0xRRGGBB.
    public var tint: UInt32 = 0, coat: UInt32 = 0, metal: UInt32 = 0
    /// 32nds of its usual size, light of its own, and a pale rim for one who is singled out. `spare`, for a part torn off somebody: whose it was, if that kind does not fit into `health`.
    public var size: UInt8 = 0 {
        didSet { if size != 0 { size = FigureSize.code(Float(size) / 32) } }
    }
    public var glow: UInt8 = 0, edge: UInt8 = 0, spare: UInt8 = 0
    public init(x: Int16 = 0, y: Int16 = 0, z: Int16 = 0, yaw: UInt8 = 0, phase: UInt8 = 0, kind: UInt8 = 0, posture: UInt8 = 0, look: UInt16 = 0, health: UInt8 = 255, generation: UInt8 = 0, flags: UInt16 = 0) {
        (self.x, self.y, self.z, self.yaw, self.phase, self.kind, self.posture) = (x, y, z, yaw, phase, kind, posture)
        (self.look, self.health, self.generation, self.flags) = (look, health, generation, flags) }
}

/// The only way the world changes. An empty list means nothing moved and no frame is due.
public enum SceneChange: Sendable {
    /// Defining again replaces the model. An empty list frees it; instances that still name it disappear.
    case define(ModelID, [Box])
    case put(InstanceID, Instance)
    /// Arrive at `to` when `duration` has passed; the GPU moves it at display rate in between.
    case move(InstanceID, to: SIMD3<Float>, yaw: UInt8, duration: Float)
    case remove(InstanceID)
    case edit(InstanceID, Edit)
    case lights([Light])
    case sky(Sky)
    case plumes([Plume])
    /// Ground heights in world units, row-major from `origin`. Paint is unlit: material raw value << 24 | rgb. Water is the surface height; below -1000 is dry.
    case terrain(origin: SIMD2<Float>, cell: Float, columns: Int, heights: [Float], paint: [UInt32], water: [Float])
    /// A rectangle of the terrain anew, in its cells; the rest stays as it is, and only what shows this part is drawn again. Rows run from `low`, `size.x` long.
    /// A height that is not a number gives that cell the height and water it had in `terrain`, and without a pattern also its paint from there. `skin`: what the ground is made of there; with a pattern, the ink laid over the ground (turf, road paint) does not show.
    case patch(low: SIMD2<Int32>, size: SIMD2<Int32>, heights: [Float], paint: [UInt32], water: [Float], skin: [GroundSkin])
}

public struct Camera: Sendable, Equatable {
    /// Screen points = projected units * scale + translation, as in the app's CityCamera.
    public var scale: CGFloat, translation: CGSize, viewport: CGSize, displayScale: CGFloat
    public init(scale: CGFloat, translation: CGSize, viewport: CGSize, displayScale: CGFloat) {
        (self.scale, self.translation, self.viewport, self.displayScale) = (scale, translation, viewport, displayScale) }
}

public struct FrameReport: Sendable {
    public var gpuMilliseconds = 0.0, cpuMilliseconds = 0.0, tracedPixels = 0
    /// True while tiles still show a coarser level; ask for another frame.
    public var refining = false
    /// How much of the view is still missing or blocky, 0...1. In a living city something small is always on its way.
    public var unfinished: Float = 0
    /// True while people on screen are still plain blocks because their figures are not traced yet. Nothing to wait for but in a still picture.
    public var dressing = false
    /// True while water, smoke, weather or a mover is in motion: a frame is due at display rate. Both false means nothing is due.
    public var moving = false
    /// What the main thread did, in order. Empty unless a `PassClock` runs.
    public var phases: [(name: String, ms: Double, busy: Double)] = []
    public init() {}
}

/// Answers for the simulation, pointer and people, from the same bricks the picture is made of.
public protocol WorldQuery: Sendable {
    func isSolid(_ p: SIMD3<Float>) -> Bool
    /// Height of the highest solid at or below `p.z`, with the instance that carries it.
    func support(_ p: SIMD3<Float>) -> (z: Float, instance: InstanceID?)
    func pick(_ point: CGPoint, camera: Camera) -> (tag: UInt32, position: SIMD3<Float>)?
}

/// Road paint, marks and decals from the app, one texture in projected units, unlit.
public struct GroundInk {
    /// bgra8Unorm, premultiplied, encoded sRGB.
    public var texture: MTLTexture
    /// Projected position of texel (0, 0).
    public var origin: CGPoint, texelsPerUnit: CGFloat
    /// The projected area that differs from the ground set before; nil means all of it. Only that part is lit again. Ignored when origin or scale changed.
    public var changed: CGRect?
    public init(texture: MTLTexture, origin: CGPoint, texelsPerUnit: CGFloat, changed: CGRect? = nil) { (self.texture, self.origin, self.texelsPerUnit, self.changed) = (texture, origin, texelsPerUnit, changed) }
}

public protocol VoxelRenderer: AnyObject {
    var query: any WorldQuery { get }
    /// The crowd's steps, safe to fill from the simulation's own thread while `render` runs.
    var crowd: CrowdSteps { get }
    /// How each kind and posture looks. Set once; it survives `sleep()`.
    var costumes: [CrowdCostume] { get set }
    /// Laid over the terrain paint before lighting, wherever the visible surface is terrain. Setting it relights the ground.
    var ground: GroundInk? { get set }
    /// Unpack the models a later `apply` will need, off the drawing thread. `all`: every one of them, before a first picture.
    nonisolated func prepare(_ changes: [SceneChange], all: Bool)
    func apply(_ changes: [SceneChange])
    /// Whether a frame may hold the calling thread until its lists and levels are worked out. True suits still pictures; a view on the main thread turns it off.
    var blocks: Bool { get set }
    /// True until the first picture is shown. Models that still have to be built then stay out of sight instead of standing there as blocks.
    var opening: Bool { get set }
    /// Colours are encoded sRGB in bgra8Unorm and blend in that space. The target is loaded, never cleared: the sky must already be in it.
    /// Only samples that found a surface are written, premultiplied over what is there; ink may follow in the same command buffer.
    /// Draw into `target` within `budget` milliseconds of GPU time. Never leaves a hole: unfinished tiles keep a coarser surface.
    func render(into target: MTLTexture, camera: Camera, time: Double, budget: Double, commands: MTLCommandBuffer) -> FrameReport
    /// Drop everything that can be rebuilt. Called when the popover closes.
    func sleep()
}
