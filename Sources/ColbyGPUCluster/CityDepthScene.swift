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

    var footprint: CGRect {
        CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    var centroidKey: CGFloat { (minX + maxX + minY + maxY) / 2 }

    func offsetBy(dx: CGFloat, dy: CGFloat, dz: CGFloat = 0) -> Self {
        Self(minX: minX + dx, maxX: maxX + dx, minY: minY + dy, maxY: maxY + dy,
             minZ: minZ + dz, maxZ: maxZ + dz)
    }

    func union(_ other: Self) -> Self {
        Self(minX: min(minX, other.minX), maxX: max(maxX, other.maxX),
             minY: min(minY, other.minY), maxY: max(maxY, other.maxY),
             minZ: min(minZ, other.minZ), maxZ: max(maxZ, other.maxZ))
    }

    var projectedBounds: CGRect {
        let top = IsoProjection.project(minX, minY, maxZ).y
        let bottom = IsoProjection.project(maxX, maxY, minZ).y
        let left = IsoProjection.project(minX, maxY).x
        let right = IsoProjection.project(maxX, minY).x
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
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
    private var hitStamps: [Int: CityVoxelCache.Stamp] = [:]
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
        if let stamp { hitStamps[entities.count] = stamp }
        entities.append(projected)
        if let curve { hitCurves[entity.id] = curve }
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

    private static let roofBoxes: [CityTelemetryProp: CityWorldBox] = {
        func bounds(_ stack: CityVoxelStack) -> CityWorldBox { stack.worldBox(at: .zero) }
        let pennant = (1..<8).reduce(bounds(CityVoxelProps.ownJobPennant(phase: 0))) { box, phase in
            box.union(bounds(CityVoxelProps.ownJobPennant(phase: phase)))
        }
        return [
            .releaseBeacon: bounds(CityVoxelProps.releaseBeacon(emission: 235)),
            .vramTank: bounds(CityVoxelProps.vramTank(level: 12, pigment: 0x399ED5, emission: 154)),
            .ownPennant: pennant,
        ]
    }()

    // Record rooftop props within their host's depth item, after the roof.
    func recordRoofProp(_ prop: CityTelemetryProp, plotID: String, at anchor: CityWorldAnchor) {
        let box = Self.roofBoxes[prop]!.offsetBy(dx: anchor.x, dy: anchor.y, dz: anchor.z)
        record(.init(id: "telemetry-\(plotID)-\(prop.rawValue)", anchor: anchor, sortKey: box.centroidKey,
                     box: box, hitTarget: .telemetryProp(prop, plotID: plotID), hitsProjectedBox: true))
    }

    func target(at point: CGPoint) -> CityHitTarget? {
        entity(at: point)?.hitTarget
    }

    func entity(at point: CGPoint) -> CitySceneEntity? {
        var padded: CitySceneEntity?
        let projected = camera.invert(point)
        for index in entities.indices.reversed() {
            let entity = entities[index]
            guard entity.hitBounds.contains(point) else { continue }
            if case .telemetryLink = entity.hitTarget, let curve = hitCurves[entity.id],
               !curve.contains(projected, scale: camera.scale) {
                continue
            }
            if let stamp = hitStamps[index], entity.visualBounds.contains(point),
               !stamp.paints(point, in: entity.visualBounds) { continue }
            if entity.hitsProjectedBox {
                // Along the isometric sightline, increasing z increases
                // x and y equally. One shared offset must intersect all three
                // world-axis intervals, not just the screen bounding rect.
                let p = IsoProjection.unproject(projected)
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

    func paintOrder() -> [Int] {
        guard items.count > 1 else { return Array(items.indices) }
        return DepthScratch.withBuffers { buffers in
            paintOrder(using: &buffers)
        }
    }

    private func paintOrder(using buffers: inout DepthScratch) -> [Int] {
        func precedes(_ a: Int, _ b: Int) -> Bool {
            let lhs = items[a], rhs = items[b]
            if lhs.layer != rhs.layer { return lhs.layer < rhs.layer }
            if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
            return a < b
        }
        guard items.contains(where: { $0.layer == .world }) else { return items.indices.sorted(by: precedes) }
        let n = items.count
        buffers.prepare(n)

        // Bucket screen bounds into a coarse grid sized from the median
        // item extent, so overlap candidates stay local.
        var union = CGRect.null
        for item in items where item.layer == .world {
            let bounds = item.screenBounds
            union = union.union(bounds)
            buffers.extents.append(max(bounds.width, bounds.height))
        }
        buffers.extents.sort()
        let cell = max(4, buffers.extents[buffers.extents.count / 2] * 2)
        let cols = max(1, min(256, Int(ceil(union.width / cell)) + 1))
        let rows = max(1, min(256, Int(ceil(union.height / cell)) + 1))
        let cellW = max(cell, union.width / CGFloat(cols))
        let cellH = max(cell, union.height / CGFloat(rows))
        DepthScratch.clear(&buffers.buckets, count: cols * rows)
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
                    for j32 in buffers.buckets[bucket] {
                        let j = Int(j32)
                        guard buffers.nodes[j].seen != i else { continue }
                        buffers.nodes[j].seen = i
                        let other = items[j]
                        guard item.screenBounds.intersects(other.screenBounds),
                              let behind = CityWorldBox.isBehind(item.box, other.box)
                        else { continue }
                        let (from, to) = behind ? (i, j) : (j, i)
                        buffers.successors[from].append(Int32(to))
                        buffers.nodes[to].indegree += 1
                    }
                    buffers.buckets[bucket].append(Int32(i))
                }
            }
        }

        var worldCount = 0
        for i in items.indices where items[i].layer == .world {
            worldCount += 1
            if buffers.nodes[i].indegree == 0 { buffers.heap.push(i, by: precedes) }
        }
        var order: [Int] = []
        order.reserveCapacity(n)
        var fallbackCursor = 0
        while order.count < worldCount {
            let next: Int
            if let ready = buffers.heap.pop(by: precedes) {
                next = ready
            } else {
                // Break the cycle deterministically, then resume normal ordering.
                if buffers.fallback.isEmpty {
                    buffers.fallback = items.indices.filter { items[$0].layer == .world }.sorted(by: precedes)
                }
                while buffers.nodes[buffers.fallback[fallbackCursor]].emitted { fallbackCursor += 1 }
                next = buffers.fallback[fallbackCursor]
            }
            buffers.nodes[next].emitted = true
            order.append(next)
            for s32 in buffers.successors[next] {
                let s = Int(s32)
                buffers.nodes[s].indegree -= 1
                if buffers.nodes[s].indegree == 0, !buffers.nodes[s].emitted { buffers.heap.push(s, by: precedes) }
            }
        }
        if worldCount < n {
            order += items.indices.filter { items[$0].layer != .world }.sorted(by: precedes)
        }
        return order
    }
}

/// Spatial buckets and Kahn scratch survive frame boundaries without COW.
private struct DepthScratch {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var shared = Self()

    struct Node {
        var indegree = 0
        var seen = -1
        var emitted = false
    }

    var buckets: [[Int32]] = []
    var successors: [[Int32]] = []
    var nodes: [Node] = []
    var extents: [CGFloat] = []
    var fallback: [Int] = []
    var heap = MinHeap()

    static func withBuffers<T>(_ work: (inout Self) -> T) -> T {
        lock.withLock { work(&shared) }
    }

    static func clear(_ lists: inout [[Int32]], count: Int) {
        lists.reserveCapacity(count)
        while lists.count < count { lists.append([]) }
        for i in 0..<count { lists[i].removeAll(keepingCapacity: true) }
    }

    mutating func prepare(_ n: Int) {
        Self.clear(&successors, count: n)
        if nodes.count < n { nodes.append(contentsOf: repeatElement(Node(), count: n - nodes.count)) }
        for i in 0..<n { nodes[i] = Node() }
        extents.removeAll(keepingCapacity: true)
        fallback.removeAll(keepingCapacity: true)
        heap.storage.removeAll(keepingCapacity: true)
    }
}

private struct MinHeap {
    var storage: [Int] = []

    mutating func push(_ value: Int, by precedes: (Int, Int) -> Bool) {
        storage.append(value)
        var child = storage.count - 1
        while child > 0 {
            let parent = (child - 1) / 2
            guard precedes(storage[child], storage[parent]) else { break }
            storage.swapAt(child, parent)
            child = parent
        }
    }

    mutating func pop(by precedes: (Int, Int) -> Bool) -> Int? {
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
