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

struct CityLiveItemDescriptor: Equatable {
    let id: String
    let layer: CityLiveLayer
    let anchor: CityWorldAnchor
    let sortKey: CGFloat
    /// World volume used for topological depth ordering.
    let box: CityWorldBox
    /// Projected (pre-camera) paint bounds; overlap detection uses these.
    let screenBounds: CGRect?

    /// An actor-sized default box sits on the anchor (0.22wu half-size,
    /// 1.3wu tall) so walkers sort correctly against walls and trees.
    init(
        id: String,
        layer: CityLiveLayer,
        anchor: CityWorldAnchor,
        sortKey: CGFloat,
        box: CityWorldBox? = nil,
        screenBounds: CGRect? = nil
    ) {
        self.id = id
        self.layer = layer
        self.anchor = anchor
        self.sortKey = sortKey
        self.box = box ?? .around(x: anchor.x, y: anchor.y, radius: 0.22, z0: anchor.z, z1: anchor.z + 1.3)
        self.screenBounds = screenBounds
    }
}

struct CityLiveItem {
    let descriptor: CityLiveItemDescriptor
    let draw: @MainActor (inout GraphicsContext) -> Void
}

/// Recycled `CityDepthScene` buffers for the per-frame live queue.
private enum CityLiveQueuePool {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var spare: [CityDepthScene<CityLiveItem>] = []

    static func take() -> CityDepthScene<CityLiveItem> {
        lock.lock()
        defer { lock.unlock() }
        if var scene = spare.popLast() {
            scene.reset(keepingCapacity: true)
            return scene
        }
        return CityDepthScene<CityLiveItem>(reservingCapacity: 512)
    }

    static func giveBack(_ scene: inout CityDepthScene<CityLiveItem>) {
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
        var scene: CityDepthScene<CityLiveItem>

        init() {
            scene = CityLiveQueuePool.take()
        }

        init(copying scene: CityDepthScene<CityLiveItem>) {
            self.scene = scene
        }

        deinit {
            // Move the scene out so the pooled buffers stay uniquely owned.
            var recycled = CityDepthScene<CityLiveItem>()
            swap(&recycled, &scene)
            CityLiveQueuePool.giveBack(&recycled)
        }
    }

    private var box = Box()

    private var scene: CityDepthScene<CityLiveItem> { box.scene }

    private mutating func ensureUnique() {
        if !isKnownUniquelyReferenced(&box) {
            box = Box(copying: box.scene)
        }
    }

    var items: [CityLiveItem] { scene.items.map(\.payload) }

    mutating func enqueue(
        _ descriptor: CityLiveItemDescriptor,
        draw: @escaping @MainActor (inout GraphicsContext) -> Void
    ) {
        ensureUnique()
        self.box.scene.add(
            box: descriptor.box,
            screenBounds: descriptor.screenBounds,
            layer: descriptor.layer,
            priority: descriptor.sortKey,
            payload: CityLiveItem(descriptor: descriptor, draw: draw)
        )
    }

    /// Adds a stationary world object (building, tree, lamp, ...).
    mutating func add(
        box: CityWorldBox,
        screenBounds: CGRect?,
        priority: CGFloat,
        draw: @escaping @MainActor (inout GraphicsContext) -> Void
    ) {
        ensureUnique()
        let descriptor = CityLiveItemDescriptor(
            id: "",
            layer: .world,
            anchor: CityWorldAnchor(x: box.maxX, y: box.maxY, z: box.minZ),
            sortKey: priority,
            box: box,
            screenBounds: screenBounds
        )
        self.box.scene.add(
            box: box,
            screenBounds: screenBounds,
            layer: .world,
            priority: priority,
            payload: CityLiveItem(descriptor: descriptor, draw: draw)
        )
    }

    func sortedItems() -> [CityLiveItem] {
        let scene = box.scene
        return scene.paintOrder().map { scene.items[$0].payload }
    }

    @MainActor
    func draw(context: inout GraphicsContext) {
        let scene = box.scene
        let items = scene.items
        for index in scene.paintOrder() {
            items[index].payload.draw(&context)
        }
    }
}
