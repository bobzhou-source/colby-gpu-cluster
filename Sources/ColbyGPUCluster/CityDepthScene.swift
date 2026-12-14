import CoreGraphics
import SwiftUI

/// Axis-aligned world volume of one vertical object (x/y ground plane, z up).
struct CityWorldBox: Equatable, Sendable {
    var minX: CGFloat
    var maxX: CGFloat
    var minY: CGFloat
    var maxY: CGFloat
    var minZ: CGFloat
    var maxZ: CGFloat

    init(minX: CGFloat, maxX: CGFloat, minY: CGFloat, maxY: CGFloat, minZ: CGFloat, maxZ: CGFloat) {
        self.minX = min(minX, maxX)
        self.maxX = max(minX, maxX)
        self.minY = min(minY, maxY)
        self.maxY = max(minY, maxY)
        self.minZ = min(minZ, maxZ)
        self.maxZ = max(minZ, maxZ)
    }

    init(x: CGFloat, y: CGFloat, w: CGFloat, d: CGFloat, z0: CGFloat = 0, z1: CGFloat) {
        self.init(minX: x, maxX: x + w, minY: y, maxY: y + d, minZ: z0, maxZ: z1)
    }

    /// Square footprint of half-size `radius` centred on (x, y).
    static func around(x: CGFloat, y: CGFloat, radius: CGFloat, z0: CGFloat = 0, z1: CGFloat) -> Self {
        Self(minX: x - radius, maxX: x + radius, minY: y - radius, maxY: y + radius, minZ: z0, maxZ: z1)
    }

    /// Ground-plane depth of the centroid; larger = nearer the camera.
    var centroidKey: CGFloat { (minX + maxX) / 2 + (minY + maxY) / 2 }

    /// Projected (pre-camera) bounds of the eight corners.
    var projectedBounds: CGRect {
        var minPX = CGFloat.infinity, minPY = CGFloat.infinity
        var maxPX = -CGFloat.infinity, maxPY = -CGFloat.infinity
        for x in [minX, maxX] {
            for y in [minY, maxY] {
                for z in [minZ, maxZ] {
                    let p = IsoProjection.project(x, y, z)
                    minPX = min(minPX, p.x); maxPX = max(maxPX, p.x)
                    minPY = min(minPY, p.y); maxPY = max(maxPY, p.y)
                }
            }
        }
        return CGRect(x: minPX, y: minPY, width: maxPX - minPX, height: maxPY - minPY)
    }

    /// Painter relation from separating axes. The camera looks down from
    /// +x, +y, +z: `a` is strictly behind `b` only when `a` lies on the
    /// lower side of at least one axis and `b` does not lie on the lower
    /// side of any other axis (diagonal side-by-side boxes cannot occlude
    /// each other and return `nil`, preventing false topological cycles).
    static func isBehind(_ a: Self, _ b: Self) -> Bool? {
        let aBehind = a.maxX <= b.minX || a.maxY <= b.minY || a.maxZ <= b.minZ
        let bBehind = b.maxX <= a.minX || b.maxY <= a.minY || b.maxZ <= a.minZ
        if aBehind && !bBehind { return true }
        if bBehind && !aBehind { return false }
        return nil
    }
}

/// Persistent scratch for `CityDepthScene.paintOrder`. The scene itself is a
/// value rebuilt every frame; this pool keeps the 256×256 bucket grid,
/// successor lists, and Kahn buffers alive across frames.
final class CityDepthScratch: @unchecked Sendable {
    static let shared = CityDepthScratch()

    let lock = NSLock()
    var buckets: [[Int32]] = []
    var successors: [[Int32]] = []
    var indegree: [Int] = []
    var lastSeen: [Int] = []
    var emitted: [Bool] = []
    var extents: [CGFloat] = []
    var order: [Int] = []
    var heapStorage: [Int] = []
    var fallback: [Int] = []

    func prepareBuckets(count: Int) {
        if buckets.count < count {
            buckets.reserveCapacity(count)
            while buckets.count < count {
                buckets.append([])
            }
        }
        for index in 0..<count {
            buckets[index].removeAll(keepingCapacity: true)
        }
    }

    func prepareNodes(count: Int) {
        if successors.count < count {
            successors.reserveCapacity(count)
            while successors.count < count {
                successors.append([])
            }
        }
        for index in 0..<count {
            successors[index].removeAll(keepingCapacity: true)
        }
        if indegree.count < count {
            indegree.append(contentsOf: repeatElement(0, count: count - indegree.count))
        }
        if lastSeen.count < count {
            lastSeen.append(contentsOf: repeatElement(-1, count: count - lastSeen.count))
        }
        if emitted.count < count {
            emitted.append(contentsOf: repeatElement(false, count: count - emitted.count))
        }
        for index in 0..<count {
            indegree[index] = 0
            lastSeen[index] = -1
            emitted[index] = false
        }
        extents.removeAll(keepingCapacity: true)
        order.removeAll(keepingCapacity: true)
        heapStorage.removeAll(keepingCapacity: true)
        fallback.removeAll(keepingCapacity: true)
    }
}

enum CityTelemetryProp: String, Equatable {
    case dispatchCrates, reservationStanchions, releaseBeacon, vramTank, ownPennant
}

enum CityTelemetryLocator {
    case reservation, pickup
}

enum CityHitTarget: Equatable {
    case plot(String)
    case agent(String)
    case kaiju
    case titan
    case ufo
    case balloon
    case ferry
    case duck(Int)
    case campground(Int)
    case worksGate
    case tree(x: CGFloat, y: CGFloat, z: CGFloat, bloomingCherry: Bool = false)
    case commuteCar(String)
    case queuedCar(String)
    case picnic(String)
    case activity(CityWorldDirector.ActivityKind)
    case civicIsland(String)
    case telemetryProp(CityTelemetryProp, plotID: String)
    case telemetryLink(String)
    case ferryPier
    case ferryTicketBooth
    case abyssMonolith
    case fantasy(CityFantasyKind)

    var plotID: String? {
        switch self {
        case let .plot(id), let .civicIsland(id): id
        default: nil
        }
    }
}

/// Last completed paint pass, independent of SwiftUI observation. Only
/// interactive regions are retained and capacity is reused across frames.
@MainActor
final class CitySceneHitSink {
    private(set) var entities: [CitySceneEntity] = []
    func appendProjected(_ items: [CitySceneEntity]) { entities.append(contentsOf: items) }
    private var camera = CityCamera(scale: 1, translation: .zero)
    private var canyonRim: CGRect?
    private var hitCurves: [String: CityHitCurve] = [:]
    private var hitStamps: [String: CityVoxelCache.Stamp] = [:]
    private var locatorCandidates: [(CitySceneEntity, CityTelemetryLocator)] = []
    private var locatorRevision: UUID?
    private var locatorVisibility: [String: (position: CGPoint, exposed: Bool)] = [:]

    var hasLocatorCandidates: Bool { !locatorCandidates.isEmpty }

    func beginFrame(camera: CityCamera, canyonRim: CGRect? = nil) {
        self.camera = camera
        self.canyonRim = canyonRim
        entities.removeAll(keepingCapacity: true)
        hitCurves.removeAll(keepingCapacity: true)
        hitStamps.removeAll(keepingCapacity: true)
        locatorCandidates.removeAll(keepingCapacity: true)
    }

    func record(_ entity: CitySceneEntity, curve: CityHitCurve? = nil, stamp: CityVoxelCache.Stamp? = nil,
                locator: CityTelemetryLocator? = nil) {
        guard entity.hitTarget != nil, !entity.projectedVisualBounds.isEmpty else { return }
        let projected = entity.onScreen(camera: camera)
        entities.append(projected)
        if let curve { hitCurves[entity.id] = curve }
        if let stamp { hitStamps[entity.id] = stamp }
        if let locator { locatorCandidates.append((projected, locator)) }
    }

    /// Only stable sites (a stanchion or a parked pickup) register here.
    /// Resolve painted exposure once per observation/position, not every tick.
    /// A clipped sprite cannot establish whether the rest of it is visible.
    func forEachHiddenLocator(revision: UUID, viewport: CGRect,
                              _ draw: (CitySceneEntity, CityTelemetryLocator, CGPoint) -> Void) {
        guard !locatorCandidates.isEmpty else { return }
        if locatorRevision != revision {
            locatorRevision = revision
            locatorVisibility.removeAll(keepingCapacity: true)
        }
        for (entity, style) in locatorCandidates {
            let bounds = entity.visualBounds
            guard viewport.contains(bounds) else { continue }
            let site = entity.anchor
            let position = CGPoint(x: site.x, y: site.y)
            let exposed: Bool
            if let cached = locatorVisibility[entity.id], cached.position == position {
                exposed = cached.exposed
            } else {
                exposed = hasPaintedExposure(entity, in: bounds)
                locatorVisibility[entity.id] = (position, exposed)
            }
            if !exposed {
                draw(entity, style, camera.apply(IsoProjection.project(site.x, site.y, site.z)))
            }
        }
    }

    private func hasPaintedExposure(_ candidate: CitySceneEntity, in bounds: CGRect) -> Bool {
        for row in 0..<5 {
            for column in 0..<5 {
                let point = CGPoint(x: bounds.minX + (CGFloat(column) + 0.5) * bounds.width / 5,
                                    y: bounds.minY + (CGFloat(row) + 0.5) * bounds.height / 5)
                if entity(at: point)?.id == candidate.id { return true }
            }
        }
        return false
    }

    func recordLocator(for entity: CitySceneEntity, in screenRect: CGRect) {
        let projectedRect = CGRect(origin: camera.invert(screenRect.origin),
                                   size: CGSize(width: screenRect.width / camera.scale,
                                                height: screenRect.height / camera.scale))
        record(.init(id: "locator-\(entity.id)", layer: .overlayUI, anchor: entity.anchor, sortKey: entity.sortKey,
                     box: entity.box, projectedVisualBounds: projectedRect, hitTarget: entity.hitTarget))
    }

    /// Roof markers are painted inside their host's depth item. Record them
    /// at the same moment rather than giving them an independent depth order.
    func recordRoofProp(_ prop: CityTelemetryProp, plotID: String, at anchor: CityWorldAnchor) {
        let extents: (x: Int, y: Int, width: Int, depth: Int, bottom: Int, top: Int)
        switch prop {
        case .releaseBeacon: extents = (-9, -9, 18, 18, 0, 37)
        case .vramTank: extents = (-21, -15, 42, 30, 0, 42)
        case .ownPennant: extents = (-6, -10, 48, 24, 0, 55)
        case .dispatchCrates, .reservationStanchions: preconditionFailure("Not a roof prop")
        }
        let box = CityWorldBox(x: anchor.x + CityScale.world(extents.x), y: anchor.y + CityScale.world(extents.y),
                               w: CityScale.world(extents.width), d: CityScale.world(extents.depth),
                               z0: anchor.z + CityScale.world(extents.bottom), z1: anchor.z + CityScale.world(extents.top))
        record(.init(id: "telemetry-\(plotID)-\(prop.rawValue)", anchor: anchor, sortKey: box.centroidKey, box: box,
                     hitTarget: .telemetryProp(prop, plotID: plotID), hitsProjectedBox: true))
    }

    func target(at point: CGPoint) -> CityHitTarget? {
        entity(at: point)?.hitTarget
    }

    func entity(at point: CGPoint) -> CitySceneEntity? {
        var padded: CitySceneEntity?
        for entity in entities.reversed() where entity.hitBounds.contains(point) {
            if case .telemetryLink = entity.hitTarget, let curve = hitCurves[entity.id],
               !curve.contains(camera.invert(point), scale: camera.scale) {
                continue
            }
            if let stamp = hitStamps[entity.id], entity.visualBounds.contains(point),
               !stamp.paints(point, in: entity.visualBounds) { continue }
            if entity.hitsProjectedBox {
                // Along the isometric sightline, increasing z increases
                // x and y equally. One shared offset must intersect all three
                // world-axis intervals, not just the screen bounding rect.
                let p = IsoProjection.unproject(camera.invert(point))
                // At z=0 the sightline has already crossed the near wall.
                // The island's hidden underside cannot win a hit on the rim.
                if case .civicIsland = entity.hitTarget, let rim = canyonRim,
                   p.x > rim.maxX || p.y > rim.maxY { continue }
                let box = entity.box
                let zToXY = IsoProjection.fz / (2 * IsoProjection.fy)
                let far = max(box.minX - p.x, box.minY - p.y, box.minZ * zToXY)
                let near = min(box.maxX - p.x, box.maxY - p.y, box.maxZ * zToXY)
                if far > near { continue }
            }
            // A neighbor's minimum-size halo helps on bare backdrop; it
            // must not steal the painted body of another nearby small actor.
            if entity.minimumHitRadius == 0 { return padded ?? entity }
            if entity.visualBounds.contains(point) { return entity }
            if padded == nil { padded = entity }
        }
        return padded
    }

    func bubbleAnchor(for target: CityHitTarget, entityID: String, viewport: CGRect) -> CGPoint? {
        guard let entity = entities.last(where: { $0.hitTarget == target && $0.id == entityID }),
              viewport.intersects(entity.visualBounds) else { return nil }
        if let curve = hitCurves[entityID] {
            return camera.apply(curve.point(at: 0.5))
        }
        return CGPoint(x: entity.visualBounds.midX, y: entity.visualBounds.minY)
    }
}

/// One frame's vertical world: every building, tree, prop, vehicle, actor
/// and landmark is added with its world box and projected screen bounds,
/// then drawn once in a topological back-to-front order. Pairs are related
/// only when their screen bounds overlap (spatial bucket grid), and Kahn's
/// algorithm pops the lowest (layer, priority, insertion) ready item, so
/// the order is deterministic and degrades to the centroid key on cycles.
struct CityDepthScene<Payload> {
    struct Item {
        let entity: CitySceneEntity
        let payload: Payload

        var box: CityWorldBox { entity.box }
        var screenBounds: CGRect { entity.depthBounds }
        var layer: CityLiveLayer { entity.layer }
        var priority: CGFloat { entity.sortKey }
    }

    private(set) var items: [Item] = []

    init(reservingCapacity capacity: Int = 0) {
        items.reserveCapacity(capacity)
    }

    var count: Int { items.count }

    mutating func reset(keepingCapacity: Bool = true) {
        items.removeAll(keepingCapacity: keepingCapacity)
    }

    mutating func add(
        box: CityWorldBox,
        screenBounds: CGRect? = nil,
        layer: CityLiveLayer = .world,
        priority: CGFloat? = nil,
        payload: Payload
    ) {
        add(CitySceneEntity(
            layer: layer,
            sortKey: priority ?? box.centroidKey,
            box: box,
            screenBounds: screenBounds
        ), payload: payload)
    }

    mutating func add(_ entity: CitySceneEntity, payload: Payload) {
        items.append(Item(entity: entity, payload: payload))
    }

    /// Item indices in paint order.
    func paintOrder() -> [Int] {
        let n = items.count
        guard n > 1 else { return Array(0..<n) }
        guard items.contains(where: { $0.layer == .world }) else {
            return (0..<n).sorted {
                let lhs = items[$0], rhs = items[$1]
                if lhs.layer != rhs.layer { return lhs.layer < rhs.layer }
                if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
                return $0 < $1
            }
        }

        let scratch = CityDepthScratch.shared
        scratch.lock.lock()
        defer { scratch.lock.unlock() }
        scratch.prepareNodes(count: n)

        // Move the persistent buffers into locals for the hot loops (no
        // class-property exclusivity checks, unique buffers, no COW), and
        // hand them back at the end so their capacity survives the frame.
        var buckets: [[Int32]] = []
        var successors: [[Int32]] = []
        var indegree: [Int] = []
        var lastSeen: [Int] = []
        var emitted: [Bool] = []
        var extents: [CGFloat] = []
        var order: [Int] = []
        var heapStorage: [Int] = []
        var fallback: [Int] = []
        swap(&successors, &scratch.successors)
        swap(&indegree, &scratch.indegree)
        swap(&lastSeen, &scratch.lastSeen)
        swap(&emitted, &scratch.emitted)
        swap(&extents, &scratch.extents)
        swap(&order, &scratch.order)
        swap(&heapStorage, &scratch.heapStorage)
        swap(&fallback, &scratch.fallback)
        defer {
            swap(&buckets, &scratch.buckets)
            swap(&successors, &scratch.successors)
            swap(&indegree, &scratch.indegree)
            swap(&lastSeen, &scratch.lastSeen)
            swap(&emitted, &scratch.emitted)
            swap(&extents, &scratch.extents)
            swap(&order, &scratch.order)
            swap(&heapStorage, &scratch.heapStorage)
            swap(&fallback, &scratch.fallback)
        }

        // Bucket screen bounds into a coarse grid sized from the median
        // item extent, so overlap candidates stay local.
        var union = CGRect.null
        extents.reserveCapacity(n)
        for item in items where item.layer == .world {
            union = union.union(item.screenBounds)
            extents.append(max(item.screenBounds.width, item.screenBounds.height))
        }
        extents.sort()
        let cell = max(4, extents[extents.count / 2] * 2)
        let cols = max(1, min(256, Int(ceil(union.width / cell)) + 1))
        let rows = max(1, min(256, Int(ceil(union.height / cell)) + 1))
        let cellW = max(cell, union.width / CGFloat(cols))
        let cellH = max(cell, union.height / CGFloat(rows))
        let bucketCount = cols * rows
        scratch.prepareBuckets(count: bucketCount)
        swap(&buckets, &scratch.buckets)
        func span(_ rect: CGRect) -> (c0: Int, c1: Int, r0: Int, r1: Int) {
            let c0 = max(0, min(cols - 1, Int((rect.minX - union.minX) / cellW)))
            let c1 = max(0, min(cols - 1, Int((rect.maxX - union.minX) / cellW)))
            let r0 = max(0, min(rows - 1, Int((rect.minY - union.minY) / cellH)))
            let r1 = max(0, min(rows - 1, Int((rect.maxY - union.minY) / cellH)))
            return (c0, c1, r0, r1)
        }
        // Insert in reverse order so buckets only contain higher indices.
        // This visits each pair in one direction, preserving the tie-break
        // for coincident boxes without a separate grid population pass.
        for i in items.indices.reversed() where items[i].layer == .world {
            let item = items[i]
            let s = span(item.screenBounds)
            for r in s.r0...s.r1 {
                for c in s.c0...s.c1 {
                    let bucket = r * cols + c
                    for j32 in buckets[bucket] {
                        let j = Int(j32)
                        guard lastSeen[j] != i else { continue }
                        lastSeen[j] = i
                        let other = items[j]
                        guard item.screenBounds.intersects(other.screenBounds),
                              let behind = CityWorldBox.isBehind(item.box, other.box)
                        else { continue }
                        if behind {
                            successors[i].append(Int32(j)); indegree[j] += 1
                        } else {
                            successors[j].append(Int32(i)); indegree[i] += 1
                        }
                    }
                    buckets[bucket].append(Int32(i))
                }
            }
        }

        func precedes(_ a: Int, _ b: Int) -> Bool {
            let lhs = items[a], rhs = items[b]
            if lhs.layer != rhs.layer { return lhs.layer < rhs.layer }
            if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
            return a < b
        }

        var heap = MinHeap(storage: heapStorage, precedes: precedes)
        heapStorage = []
        var worldCount = 0
        for index in 0..<n {
            if items[index].layer == .world {
                worldCount += 1
                if indegree[index] == 0 { heap.push(index) }
            } else {
                emitted[index] = true
            }
        }
        order.reserveCapacity(n)
        // Cycle breaking: remaining items by priority, consumed lazily.
        var fallbackReady = false
        var fallbackCursor = 0
        while order.count < worldCount {
            let next: Int
            if let popped = heap.pop() {
                guard !emitted[popped] else { continue }
                next = popped
            } else {
                if !fallbackReady {
                    for index in 0..<n where items[index].layer == .world {
                        fallback.append(index)
                    }
                    fallback.sort(by: precedes)
                    fallbackReady = true
                }
                while emitted[fallback[fallbackCursor]] { fallbackCursor += 1 }
                next = fallback[fallbackCursor]
            }
            emitted[next] = true
            order.append(next)
            for s32 in successors[next] {
                let s = Int(s32)
                indegree[s] -= 1
                if indegree[s] == 0, !emitted[s] { heap.push(s) }
            }
        }
        heapStorage = heap.storage
        // Aerial and UI layers paint above the whole world, by priority.
        if worldCount < n {
            order += (0..<n).filter { items[$0].layer != .world }.sorted(by: precedes)
        }
        return order
    }
}

private struct MinHeap {
    var storage: [Int]
    let precedes: (Int, Int) -> Bool

    init(storage: [Int] = [], precedes: @escaping (Int, Int) -> Bool) {
        self.storage = storage
        self.precedes = precedes
    }

    mutating func push(_ value: Int) {
        storage.append(value)
        var child = storage.count - 1
        while child > 0 {
            let parent = (child - 1) / 2
            guard precedes(storage[child], storage[parent]) else { break }
            storage.swapAt(child, parent)
            child = parent
        }
    }

    mutating func pop() -> Int? {
        guard let first = storage.first else { return nil }
        let last = storage.removeLast()
        if !storage.isEmpty {
            storage[0] = last
            var parent = 0
            while true {
                let left = parent * 2 + 1, right = left + 1
                var best = parent
                if left < storage.count, precedes(storage[left], storage[best]) { best = left }
                if right < storage.count, precedes(storage[right], storage[best]) { best = right }
                guard best != parent else { break }
                storage.swapAt(parent, best)
                parent = best
            }
        }
        return first
    }
}
