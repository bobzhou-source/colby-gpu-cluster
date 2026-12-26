import simd

/// What a row is up to, one bit each.
struct Flags: OptionSet {
    let rawValue: UInt8
    /// Several at once. A list in brackets may be put on the heap, and the steps of the crowd allocate nothing.
    @inline(__always) static func | (a: Flags, b: Flags) -> Flags { Flags(rawValue: a.rawValue | b.rawValue) }
    static let alive = Flags(rawValue: 1)
    /// Its contacts are solved exactly wherever it is, because they decide something.
    static let fighting = Flags(rawValue: 2)
    static let airborne = Flags(rawValue: 4)
    /// Off the walkable surface (a roof, the bay) and heading for the nearest way back.
    static let stray = Flags(rawValue: 8)
    /// Keeps its post instead of wandering.
    static let holding = Flags(rawValue: 16)
    /// Has reached its goal and lingers there.
    static let lingering = Flags(rawValue: 32)
    /// Its wish, posture and facing come from the fight; it still moves by the crowd's law.
    static let ordered = Flags(rawValue: 64)
    /// Lies dead or flies as a ragdoll: `Life` carries it, the crowd leaves it alone.
    static let limp = Flags(rawValue: 128)
}

/// The columns of the body table: plain pointers, so a phase copies this struct and touches no reference count.
/// A row costs `Columns.rowBytes`; the crowd's 16 GPU bytes come on top.
struct Columns: @unchecked Sendable {
    let place: UnsafeMutablePointer<SIMD2<Float>>, height: UnsafeMutablePointer<Float>
    let velocity: UnsafeMutablePointer<SIMD2<Float>>, lift: UnsafeMutablePointer<Float>
    /// Written by the contact phase, spent by the move phase.
    let push: UnsafeMutablePointer<SIMD2<Float16>>
    /// The velocity it would like, in 1/4096 unit per second. Made up its mind every few steps, steers by it on each.
    let wish: UnsafeMutablePointer<SIMD2<Int16>>
    let generation: UnsafeMutablePointer<UInt32>
    /// Slot in the goal table, machine it lives in, steps left in the present posture or errand.
    let goal, home, timer: UnsafeMutablePointer<UInt16>
    /// Heading and stride on a 65,536-step circle.
    let yaw, stride: UnsafeMutablePointer<UInt16>
    let look: UnsafeMutablePointer<UInt16>
    /// Its number at the place it is at or bound for, or one of `Seat`.
    let seat: UnsafeMutablePointer<UInt16>
    /// Slot of the few bodies with a fight, a ragdoll or a load to remember; `Store.none` for everyone else.
    let detail: UnsafeMutablePointer<UInt16>
    let kind: UnsafeMutablePointer<BodyKind>, posture: UnsafeMutablePointer<Posture>, flags: UnsafeMutablePointer<Flags>
    let health, fear, infection: UnsafeMutablePointer<UInt8>
    /// Where its feet are.
    let gait: UnsafeMutablePointer<Gait>

    static let rowBytes = 8 + 4 + 8 + 4 + 4 + 4 + 4 + 8 * 2 + 6 + MemoryLayout<Gait>.stride
}

/// Every body in the world, by row. Rows are reused in a fixed order; a row's generation rises each time.
final class Store {
    static let none = UInt16.max
    let capacity: Int, columns: Columns
    /// Rows ever used: everything at or above is empty.
    private(set) var rows = 0, live = 0
    private let arena: UnsafeMutableRawPointer, free: UnsafeMutablePointer<UInt32>
    private var freeCount = 0

    init(capacity: Int) {
        self.capacity = capacity
        let bytes = capacity * Columns.rowBytes + 32 * 64
        arena = .allocate(byteCount: bytes, alignment: 64)
        arena.initializeMemory(as: UInt8.self, repeating: 0, count: bytes)
        var at = arena
        func column<T>(_ type: T.Type) -> UnsafeMutablePointer<T> {
            let p = at.bindMemory(to: T.self, capacity: capacity)
            at += (capacity * MemoryLayout<T>.stride + 63) & ~63
            return p
        }
        columns = Columns(place: column(SIMD2<Float>.self), height: column(Float.self), velocity: column(SIMD2<Float>.self),
                          lift: column(Float.self), push: column(SIMD2<Float16>.self), wish: column(SIMD2<Int16>.self), generation: column(UInt32.self),
                          goal: column(UInt16.self), home: column(UInt16.self), timer: column(UInt16.self), yaw: column(UInt16.self),
                          stride: column(UInt16.self), look: column(UInt16.self), seat: column(UInt16.self), detail: column(UInt16.self),
                          kind: column(BodyKind.self), posture: column(Posture.self), flags: column(Flags.self),
                          health: column(UInt8.self), fear: column(UInt8.self), infection: column(UInt8.self), gait: column(Gait.self))
        free = .allocate(capacity: capacity)
        columns.generation.update(repeating: 1, count: capacity)
    }

    deinit { arena.deallocate(); free.deallocate() }

    /// A new row, or nil when the table is full. The caller fills in what differs from a healthy standing body.
    func spawn(_ kind: BodyKind, at place: SIMD2<Float>, height: Float) -> BodyID? {
        let row: Int
        if freeCount > 0 { freeCount -= 1; row = Int(free[freeCount]) } else if rows < capacity { row = rows; rows += 1 } else { return nil }
        let c = columns
        c.place[row] = place; c.height[row] = height; c.velocity[row] = .zero; c.lift[row] = 0; c.push[row] = .zero; c.wish[row] = .zero
        c.goal[row] = Self.none; c.home[row] = Self.none; c.timer[row] = 0; c.yaw[row] = 0; c.stride[row] = 0; c.look[row] = 0; c.seat[row] = Seat.none
        c.detail[row] = Self.none; c.kind[row] = kind; c.posture[row] = .standing; c.flags[row] = .alive
        c.health[row] = 255; c.fear[row] = 0; c.infection[row] = 0; c.gait[row] = Gait()
        live += 1
        return BodyID(index: UInt32(row), generation: c.generation[row])
    }

    /// Empties a row. Handles to it answer "gone" from now on.
    func remove(_ id: BodyID) {
        guard contains(id) else { return }
        let row = Int(id.index)
        columns.flags[row] = []
        // The GPU sees eight bits of the generation, and zero there means an empty row.
        var g = columns.generation[row] &+ 1
        if g & 255 == 0 { g &+= 1 }
        columns.generation[row] = g
        free[freeCount] = id.index; freeCount += 1; live -= 1
    }

    func contains(_ id: BodyID) -> Bool {
        let row = Int(id.index)
        return row < rows && columns.generation[row] == id.generation && columns.flags[row].contains(.alive)
    }

    func id(_ row: Int) -> BodyID { BodyID(index: UInt32(row), generation: columns.generation[row]) }

    var bytes: Int { capacity * (Columns.rowBytes + 4) }
}

/// Bodies by one-unit bin, rebuilt every step by counting sort, without those inside buildings: rows stay in order within a bin.
final class SpatialGrid {
    let origin: SIMD2<Float>, width, depth: Int
    let starts, order: UnsafeMutablePointer<Int32>
    /// Bins with somebody in them who does not stand: there, feet have to look where they tread.
    let rough: UnsafeMutablePointer<Bool>
    private let capacity: Int

    init(low: SIMD2<Float>, high: SIMD2<Float>, capacity: Int) {
        origin = low; width = Int((high.x - low.x).rounded(.up)); depth = Int((high.y - low.y).rounded(.up)); self.capacity = capacity
        starts = .allocate(capacity: width * depth + 2); order = .allocate(capacity: capacity)
        rough = .allocate(capacity: width * depth); rough.initialize(repeating: false, count: width * depth)
        starts.initialize(repeating: 0, count: width * depth + 2); order.initialize(repeating: 0, count: capacity)
    }
    deinit { starts.deallocate(); order.deallocate(); rough.deallocate() }

    var bytes: Int { (width * depth + 2) * 4 + width * depth + capacity * 4 }

    func build(_ c: Columns, rows: Int) {
        let bins = width * depth, starts = starts, order = order
        let origin = origin, top = SIMD2(Float(width) - 1, Float(depth) - 1), width = width
        @inline(__always) func bin(_ i: Int) -> Int { let q = simd_int(simd_clamp(c.place[i] - origin, .zero, top)); return Int(q.y) &* width &+ Int(q.x) }
        starts.update(repeating: 0, count: bins + 2); rough.update(repeating: false, count: bins)
        // Counting two slots ahead leaves `starts` correct once the rows are dealt out.
        for i in 0..<rows where c.flags[i].contains(.alive) && c.posture[i] != .working { starts[bin(i) &+ 2] &+= 1 }
        var sum: Int32 = 0
        for k in 2..<(bins + 2) { sum &+= starts[k]; starts[k] = sum }
        for i in 0..<rows where c.flags[i].contains(.alive) && c.posture[i] != .working {
            let k = bin(i) &+ 1
            order[Int(starts[k])] = Int32(truncatingIfNeeded: i); starts[k] &+= 1
            switch c.posture[i] { case .dead, .down, .pinned, .crawling, .feeding: rough[k &- 1] = true; default: break }
        }
    }

    var view: View { View(origin: origin, width: width, depth: depth, starts: starts, order: order, rough: rough) }

    struct View: @unchecked Sendable {
        let origin: SIMD2<Float>, width, depth: Int
        let starts, order: UnsafeMutablePointer<Int32>, rough: UnsafeMutablePointer<Bool>

        /// Whether anybody lies in a bin within `r` of `p`.
        @inline(__always) func isRough(_ p: SIMD2<Float>, _ r: Float) -> Bool {
            let q = p - origin, x0 = max(0, Int(q.x - r)), x1 = min(width - 1, Int(max(0, q.x + r))), y0 = max(0, Int(q.y - r)), y1 = min(depth - 1, Int(max(0, q.y + r)))
            guard x0 <= x1, y0 <= y1 else { return false }
            for y in y0...y1 { for x in x0...x1 where rough[y &* width &+ x] { return true } }
            return false
        }

        /// Every row whose bin touches the square of half-width `r` about `p`, in a fixed order. Return false to stop.
        @inline(__always) func near(_ p: SIMD2<Float>, _ r: Float, _ visit: (Int) -> Bool) {
            let q = p - origin
            let x0 = max(0, Int(q.x - r)), x1 = min(width - 1, Int(max(0, q.x + r)))
            let y0 = max(0, Int(q.y - r)), y1 = min(depth - 1, Int(max(0, q.y + r)))
            guard x0 <= x1, y0 <= y1 else { return }
            for y in y0...y1 {
                var k = Int(starts[y * width + x0]); let end = Int(starts[y * width + x1 + 1])
                while k < end { if !visit(Int(order[k])) { return }; k += 1 }
            }
        }
    }
}
