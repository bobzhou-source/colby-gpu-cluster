import CoreGraphics
import SwiftUI

enum CityLiveLayer: Int, Comparable {
    case world = 0
    case aerial = 1
    case overlayUI = 2

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

struct CityWorldAnchor: Equatable, Sendable {
    let x: CGFloat
    let y: CGFloat
    let z: CGFloat
}

/// The packet arc's stroke, not the empty rectangle between its rooftops.
struct CityHitCurve: Equatable {
    let start: CGPoint
    let control: CGPoint
    let end: CGPoint

    func point(at t: CGFloat) -> CGPoint {
        let s = 1 - t
        return CGPoint(x: s * s * start.x + 2 * s * t * control.x + t * t * end.x,
                       y: s * s * start.y + 2 * s * t * control.y + t * t * end.y)
    }

    func contains(_ point: CGPoint, scale: CGFloat) -> Bool {
        let tolerance = max(4 / scale, 1.5)
        var a = start
        for step in 1...16 {
            let b = self.point(at: CGFloat(step) / 16)
            let dx = b.x - a.x, dy = b.y - a.y
            let lengthSquared = dx * dx + dy * dy
            let t = lengthSquared > 0
                ? min(1, max(0, ((point.x - a.x) * dx + (point.y - a.y) * dy) / lengthSquared)) : 0
            let x = point.x - a.x - t * dx, y = point.y - a.y - t * dy
            if x * x + y * y <= tolerance * tolerance { return true }
            a = b
        }
        return false
    }
}

struct CitySceneEntity: Equatable {
    let id: String
    let layer: CityLiveLayer
    let anchor: CityWorldAnchor
    let sortKey: CGFloat
    let box: CityWorldBox
    /// Conservative pre-camera rectangle for depth overlap (including overhangs).
    let depthBounds: CGRect
    /// Pre-camera rectangle of the interactive artwork, excluding effects like shadows.
    let projectedVisualBounds: CGRect
    let hitTarget: CityHitTarget?
    let hitsProjectedBox: Bool
    let minimumHitRadius: CGFloat
    /// View-local rectangles under the camera of the recorded paint pass.
    private(set) var visualBounds: CGRect = .null
    private(set) var hitBounds: CGRect = .null

    init(
        id: String = "",
        layer: CityLiveLayer = .world,
        anchor: CityWorldAnchor = CityWorldAnchor(x: 0, y: 0, z: 0),
        sortKey: CGFloat,
        box: CityWorldBox? = nil,
        screenBounds: CGRect? = nil,
        projectedVisualBounds: CGRect? = nil,
        hitTarget: CityHitTarget? = nil,
        hitsProjectedBox: Bool = false,
        minimumHitRadius: CGFloat = 0
    ) {
        self.id = id
        self.layer = layer
        self.anchor = anchor
        self.sortKey = sortKey
        self.box = box ?? .around(x: anchor.x, y: anchor.y, radius: 0.22, z0: anchor.z, z1: anchor.z + 1.3)
        self.depthBounds = screenBounds.flatMap { $0.isNull ? nil : $0 } ?? self.box.projectedBounds
        self.projectedVisualBounds = projectedVisualBounds ?? depthBounds
        self.hitTarget = hitTarget
        self.hitsProjectedBox = hitsProjectedBox
        self.minimumHitRadius = minimumHitRadius
    }

    func onScreen(camera: CityCamera) -> Self {
        var entity = self
        entity.visualBounds = CGRect(
            origin: camera.apply(projectedVisualBounds.origin),
            size: CGSize(width: projectedVisualBounds.width * camera.scale, height: projectedVisualBounds.height * camera.scale)
        )
        entity.hitBounds = entity.visualBounds.insetBy(
            dx: -max(0, minimumHitRadius - entity.visualBounds.width / 2),
            dy: -max(0, minimumHitRadius - entity.visualBounds.height / 2)
        )
        return entity
    }
}

typealias CityLiveDraw = @MainActor (inout GraphicsContext) -> Void

/// Recycled `CityDepthScene` buffers for the per-frame live queue.
private enum CityLiveQueuePool {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var spare: [CityDepthScene<CityLiveDraw>] = []

    static func take() -> CityDepthScene<CityLiveDraw> {
        lock.lock()
        defer { lock.unlock() }
        if var scene = spare.popLast() {
            scene.reset(keepingCapacity: true)
            return scene
        }
        return CityDepthScene<CityLiveDraw>(reservingCapacity: 512)
    }

    static func giveBack(_ scene: inout CityDepthScene<CityLiveDraw>) {
        scene.reset(keepingCapacity: true)
        lock.lock()
        if spare.count < 4 {
            spare.append(scene)
        }
        lock.unlock()
    }
}

/// One frame's depth pass. Static world objects and live actors are added
/// with their world boxes; `CityDepthScene` orders them topologically
/// (layer first, then separating-axis relations among overlapping items,
/// then sort key, then enqueue order). Nothing is clipped or skipped:
/// nearer objects simply paint later.
struct CityLiveQueue {
    private final class Box {
        var scene: CityDepthScene<CityLiveDraw>

        init() {
            scene = CityLiveQueuePool.take()
        }

        init(copying scene: CityDepthScene<CityLiveDraw>) {
            self.scene = scene
        }

        deinit {
            // Move the scene out so the pooled buffers stay uniquely owned.
            var recycled = CityDepthScene<CityLiveDraw>()
            swap(&recycled, &scene)
            CityLiveQueuePool.giveBack(&recycled)
        }
    }

    private var box = Box()
    var provinceDepth: CityProvinceDepth?
    let shadows = CitySurfaceShadows()

    private mutating func ensureUnique() {
        if !isKnownUniquelyReferenced(&box) {
            box = Box(copying: box.scene)
        }
    }

    mutating func enqueue(_ entity: CitySceneEntity, draw: @escaping CityLiveDraw) {
        ensureUnique()
        box.scene.add(entity, payload: draw)
    }

    /// Adds a stationary world object (building, tree, lamp, ...).
    mutating func add(
        box: CityWorldBox,
        screenBounds: CGRect?,
        priority: CGFloat,
        draw: @escaping CityLiveDraw
    ) {
        enqueue(CitySceneEntity(sortKey: priority, box: box, screenBounds: screenBounds), draw: draw)
    }

    func sortedItems() -> [CitySceneEntity] {
        let scene = box.scene
        return scene.paintOrder().map { scene.items[$0].entity }
    }

    /// Appends to the current hit frame, after ground-layer targets such as ducks.
    @MainActor
    func draw(context: inout GraphicsContext, hitSink: CitySceneHitSink?, recording: CityProvinceDepth? = nil) {
        let shadowStart = CityFrameProfiler.start()
        shadows.drawGround(in: &context)
        CityFrameProfiler.stop(.groundShadows, shadowStart)
        let scene = box.scene
        let items = scene.items
        let sortStart = CityFrameProfiler.start()
        let order = scene.paintOrder()
        CityFrameProfiler.stop(.depthSort, sortStart)
        let drawStart = CityFrameProfiler.start()
        for index in order {
            let item = items[index]
            if let provinceDepth {
                provinceDepth.draw(item.entity, in: context, sink: hitSink, paint: item.payload)
            } else {
                recording?.record(item.entity.box)
                hitSink?.record(item.entity)
                item.payload(&context)
            }
        }
        CityFrameProfiler.stop(.depthDraw, drawStart)
    }
}
