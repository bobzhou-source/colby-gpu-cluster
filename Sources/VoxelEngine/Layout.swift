import Metal
import simd

// Swift side of Shaders/Layout.h. Core owns both; CoreTests check that sizes agree.

/// One 16-byte G-buffer record. See Ray in Layout.h.
struct Ray { var a: UInt32 = 0, b: UInt32 = 0, s: Float = -1e9, info: UInt32 = 0x8000_0000 }

struct FrameConstants {
    var cam = SIMD4<Float>.zero, bins = SIMD4<Float>.zero, sunRay = SIMD4<Float>.zero, sunCells = SIMD4<Float>.zero
    var origin = SIMD4<Int32>.zero, size = SIMD4<UInt32>.zero, look = SIMD4<Float>.zero, ink = SIMD4<Float>.zero
}
struct Slot { var pivot = SIMD4<Float>.zero, rot = SIMD4<Float>.zero, low = SIMD4<Float>.zero, high = SIMD4<Float>.zero, wear = SIMD4<UInt32>.zero }
struct ModelRecord { var origin: SIMD4<Float>, dims, base: SIMD4<UInt32> }
struct Lamp: Hashable { var point, colour, beam: SIMD4<Float> }

/// Pointers to the whole world, in the order of Scene in Layout.h.
struct SceneTable {
    var slots, models, grid, bricks, attrs, indices, viewStart, viewList, viewNear, sunStart, sunList, mirrorStart, mirrorList, lampStart, lamps, lit, ground, paint, skin: UInt64
    var land = SIMD4<Float>.zero, landSize = SIMD4<UInt32>.zero
}

enum Tile { static let side = 16 }

// MARK: - Bricks (EngineBake provides, Core consumes)

/// Bricks of every model at every level. Loading, eviction and edits stay behind this line.
/// `number` is the model's index from `define`; level 0 has one voxel per texel, each level halves it, 5 is the coarsest and always resident.
protocol BrickStore: AnyObject {
    /// Buffers bound through Scene: ModelRecord, grid words, 136-byte bricks, attributes, 16-bit palette indices.
    /// Record 0 is an empty model (dims 0): instances that vanish point there at once.
    var models: MTLBuffer { get }
    var grid: MTLBuffer { get }
    var bricks: MTLBuffer { get }
    var attrs: MTLBuffer { get }
    var indices: MTLBuffer { get }
    var residentBytes: Int { get }

    /// Known baked models may pass nil boxes. Redefining a model replaces it.
    func define(_ id: ModelID, _ boxes: [Box]?) -> Int?
    /// Bounds in level-0 voxels, available as soon as the model is defined.
    func bounds(_ number: Int) -> (low: SIMD3<Float>, high: SIMD3<Float>)

    /// Changes whenever `resolve` could answer differently.
    var version: Int { get }
    /// Finest resident level no finer than `level`, else the nearest finer one: index into `models` and the level it is.
    /// The answer stays valid, and its bricks stay put, until three frames after the last `keep` that named it.
    func resolve(_ number: Int, _ level: Int) -> (record: Int, level: Int)
    /// The same for many at once, and whether each model is still being built. Nil when the store is busy and need not be waited for (`waits`).
    func resolve(_ asked: [(number: Int, level: Int)]) -> [(record: Int, level: Int, building: Bool)]?
    /// Called about once per frame, from any thread but one at a time; may wait for a loader: what is on screen, and what the view would like, most urgent first. Loads in the background.
    func keep(shown: [(number: Int, level: Int)], wanted: [(number: Int, level: Int)], frame: Int)
    /// Bricks one level occupies. 0 when the model is not defined.
    func bricks(_ number: Int, level: Int) -> Int
    /// Six level sizes for each number, read under one lock. Missing numbers are all zeros.
    func brickCounts(_ numbers: [Int]) -> [Int: [Int]]
    /// Brick slots this pool was sized for.
    var brickCapacity: Int { get }
    /// How full the pool's fullest buffer would be with these levels, 1 = full. The level planner stays below that.
    func fill(_ want: [Int: Int]) -> Float
    /// There was no room for this level, or its data is damaged.
    func hasGivenUp(_ number: Int, _ level: Int) -> Bool
    /// The same for many at once. Nil as for `resolve`.
    func haveGivenUp(_ asked: [(number: Int, level: Int)]) -> [Bool]?
    /// The model was in no file and is still being made from its boxes. Until then only a rough stand-in is there.
    func isBuilding(_ number: Int) -> Bool
    /// Load with more threads, because someone is waiting for the first picture.
    func hurry(_ on: Bool)
    /// Whether a question about many models may hold its caller while a model is being loaded.
    var waits: Bool { get set }
    /// Share of the pool in use, 0...1. Cheap.
    var load: Float { get }

    /// Copy-on-write damage. Returns the private model that replaces `number` for this one instance, and the touched box in level-0 voxels.
    /// Runs off the drawing thread; the old bricks stay valid until the new number is used.
    func edit(_ number: Int, _ edit: LocalEdit) -> (number: Int, low: SIMD3<Float>, high: SIMD3<Float>)
    func release(_ number: Int)

    /// Is this voxel of the finest available truth solid? Safe from any thread.
    func isSolid(_ number: Int, _ voxel: SIMD3<Int>) -> Bool
    func sleep()
}
/// An Edit carried into one model's own voxels (yaw, scale and tilt undone).
enum LocalEdit { case sphere(centre: SIMD3<Float>, radius: Float, char: Bool), box(centre: SIMD3<Float>, half: SIMD3<Float>, yaw: Float, char: Bool), restore(fraction: Float) }

// MARK: - Effects (EngineEffects provides, Core calls)

/// Everything a pass may read. Bind `frame` at buffer(0) and `scene` at buffer(1), then call `use` so the pointers inside are resident.
struct PassContext {
    let commands: MTLCommandBuffer, frame: FrameConstants, scene: MTLBuffer, sceneOffset: Int, resources: [MTLResource]
    /// Kept rays, the movers' side layer and the tile table: the arguments of seenAt.
    let rays, layer, tiles: MTLBuffer, tilesOffset: Int
    let sky: Sky, time: Double
    /// Target size in device pixels. The ray torus is larger than the view.
    let viewport: SIMD2<Int>
    /// Tiles whose kept rays changed this frame, absolute tile coordinates.
    let traced: MTLBuffer, tracedOffset: Int, tracedCount: Int
    func use(_ e: MTLComputeCommandEncoder) { e.useResources(resources, usage: .read) }
    func use(_ e: MTLRenderCommandEncoder) { e.useResources(resources, usage: .read, stages: [.vertex, .fragment]) }
}
protocol EnginePass: AnyObject {
    /// After primary rays and sun, before lighting: may rewrite kept rays of `traced` tiles (water stores what it mirrors here).
    func afterTrace(_ c: PassContext)
    /// The lit picture is already in the target of `encoder`: draw translucent things over it, tested against seenAt(...).s.
    /// Called for every frame that is drawn. One encoder is shared by all passes, so leave no state behind that others must undo.
    func overPicture(_ c: PassContext, _ encoder: MTLRenderCommandEncoder)
    /// True while this pass alone needs a new frame. False must mean no GPU work at all.
    var isMoving: Bool { get }
}
extension EnginePass { func afterTrace(_ c: PassContext) {}; func overPicture(_ c: PassContext, _ encoder: MTLRenderCommandEncoder) {} }
