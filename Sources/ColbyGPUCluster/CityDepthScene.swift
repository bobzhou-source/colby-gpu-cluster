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

/// One frame's vertical world: every building, tree, prop, vehicle, actor
/// and landmark is added with its world box and projected screen bounds,
/// then drawn once in a topological back-to-front order. Pairs are related
/// only when their screen bounds overlap (spatial bucket grid), and Kahn's
/// algorithm pops the lowest (layer, priority, insertion) ready item, so
/// the order is deterministic and degrades to the centroid key on cycles.
struct CityDepthScene<Payload> {
    struct Item {
        let box: CityWorldBox
        let screenBounds: CGRect
        let layer: CityLiveLayer
        /// Tie-break key among unrelated or interpenetrating items.
        let priority: CGFloat
        let payload: Payload
    }

    private(set) var items: [Item] = []

    init(reservingCapacity capacity: Int = 0) {
        items.reserveCapacity(capacity)
    }

    var count: Int { items.count }

    mutating func add(
        box: CityWorldBox,
        screenBounds: CGRect? = nil,
        layer: CityLiveLayer = .world,
        priority: CGFloat? = nil,
        payload: Payload
    ) {
        let bounds = screenBounds ?? box.projectedBounds
        items.append(Item(
            box: box,
            screenBounds: bounds.isNull ? box.projectedBounds : bounds,
            layer: layer,
            priority: priority ?? box.centroidKey,
            payload: payload
        ))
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

        // Bucket screen bounds into a coarse grid sized from the median
        // item extent, so overlap candidates stay local.
        var union = CGRect.null
        var extents: [CGFloat] = []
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
        var buckets = [[Int32]](repeating: [], count: cols * rows)
        func span(_ rect: CGRect) -> (c0: Int, c1: Int, r0: Int, r1: Int) {
            let c0 = max(0, min(cols - 1, Int((rect.minX - union.minX) / cellW)))
            let c1 = max(0, min(cols - 1, Int((rect.maxX - union.minX) / cellW)))
            let r0 = max(0, min(rows - 1, Int((rect.minY - union.minY) / cellH)))
            let r1 = max(0, min(rows - 1, Int((rect.maxY - union.minY) / cellH)))
            return (c0, c1, r0, r1)
        }
        for (index, item) in items.enumerated() where item.layer == .world {
            let s = span(item.screenBounds)
            for r in s.r0...s.r1 {
                for c in s.c0...s.c1 {
                    buckets[r * cols + c].append(Int32(index))
                }
            }
        }

        var successors = [[Int32]](repeating: [], count: n)
        var indegree = [Int](repeating: 0, count: n)
        var lastSeen = [Int](repeating: -1, count: n)
        for (i, item) in items.enumerated() where item.layer == .world {
            let s = span(item.screenBounds)
            for r in s.r0...s.r1 {
                for c in s.c0...s.c1 {
                    for j32 in buckets[r * cols + c] {
                        let j = Int(j32)
                        // Each unordered pair once, from its lower index.
                        guard j > i, lastSeen[j] != i else { continue }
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
                }
            }
        }

        func precedes(_ a: Int, _ b: Int) -> Bool {
            let lhs = items[a], rhs = items[b]
            if lhs.layer != rhs.layer { return lhs.layer < rhs.layer }
            if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
            return a < b
        }

        var heap = MinHeap(precedes: precedes)
        var emitted = [Bool](repeating: false, count: n)
        var worldCount = 0
        for index in 0..<n {
            if items[index].layer == .world {
                worldCount += 1
                if indegree[index] == 0 { heap.push(index) }
            } else {
                emitted[index] = true
            }
        }
        var order: [Int] = []
        order.reserveCapacity(n)
        // Cycle breaking: remaining items by priority, consumed lazily.
        var fallback: [Int]?
        var fallbackCursor = 0
        while order.count < worldCount {
            let next: Int
            if let popped = heap.pop() {
                guard !emitted[popped] else { continue }
                next = popped
            } else {
                if fallback == nil { fallback = (0..<n).filter { items[$0].layer == .world }.sorted(by: precedes) }
                while emitted[fallback![fallbackCursor]] { fallbackCursor += 1 }
                next = fallback![fallbackCursor]
            }
            emitted[next] = true
            order.append(next)
            for s32 in successors[next] {
                let s = Int(s32)
                indegree[s] -= 1
                if indegree[s] == 0, !emitted[s] { heap.push(s) }
            }
        }
        // Aerial and UI layers paint above the whole world, by priority.
        order += (0..<n).filter { items[$0].layer != .world }.sorted(by: precedes)
        return order
    }
}

private struct MinHeap {
    private var storage: [Int] = []
    let precedes: (Int, Int) -> Bool

    init(precedes: @escaping (Int, Int) -> Bool) {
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
