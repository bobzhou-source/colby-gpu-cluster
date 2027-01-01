import simd
import VoxelEngine

/// Shot-only volumes. A leaf never becomes a stair, and a boat never becomes a
/// bridge. A segment visits the bins it crosses, not all the trees in the world.
final class ShotCover {
    struct Volume {
        let id: InstanceID, centre, half: SIMD3<Float>, axis: SIMD2<Float>, tile: Int?
        let first, last: SIMD2<Int>
        init(_ id: InstanceID, _ p: SIMD3<Float>, _ h: SIMD3<Float>, _ yaw: UInt8, _ tile: Int?) {
            self.id = id; centre = p; half = h; self.tile = tile
            let angle = Float(yaw & 15) * .pi / 8, u = SIMD2(cos(angle), sin(angle))
            axis = u
            let size = simd_abs(u) * h.x + simd_abs(SIMD2(u.y, u.x)) * h.y
            first = ShotCover.bin(SIMD2(p.x, p.y) - size); last = ShotCover.bin(SIMD2(p.x, p.y) + size)
        }
        func interval(_ p: SIMD3<Float>, _ d: SIMD3<Float>) -> SIMD2<Float>? {
            func local(_ v: SIMD3<Float>) -> SIMD3<Float> { [v.x * axis.x + v.y * axis.y, v.y * axis.x - v.x * axis.y, v.z] }
            let a = local(p - centre), b = local(d)
            var lo: Float = 0, hi: Float = 1
            for n in 0..<3 {
                if abs(b[n]) < 1e-6 { if abs(a[n]) > half[n] { return nil }; continue }
                let x = (-half[n] - a[n]) / b[n], y = (half[n] - a[n]) / b[n]
                lo = max(lo, min(x, y)); hi = min(hi, max(x, y)); if lo >= hi { return nil }
            }
            return [lo, hi]
        }
    }
    private var bins: [SIMD2<Int>: [Volume]] = [:], all: [InstanceID: Volume] = [:]
    private struct Move { var id: InstanceID, from, to, half: SIMD3<Float>, yaw: UInt8, length: Float, age: Float = 0 }
    private var moves: [Move] = []
    func move(_ id: InstanceID, centre: SIMD3<Float>, half: SIMD3<Float>, yaw: UInt8, duration: Float) {
        moves.removeAll { $0.id == id }
        let start = duration > 0 ? all[id]?.centre ?? centre : centre
        put(id, Volume(id, start, half, yaw, nil))
        if start != centre { moves.append(Move(id: id, from: start, to: centre, half: half, yaw: yaw, length: duration)) }
    }
    func advance(_ dt: Float) {
        for i in moves.indices.reversed() {
            moves[i].age += dt; let m = moves[i], u = min(1, m.age / m.length)
            put(m.id, Volume(m.id, m.from + (m.to - m.from) * u, m.half, m.yaw, nil))
            if u == 1 { moves.remove(at: i) }
        }
    }
    static func bin(_ p: SIMD2<Float>) -> SIMD2<Int> { SIMD2(Int(floor(p.x / 2)), Int(floor(p.y / 2))) }
    func put(_ id: InstanceID, _ next: Volume?) {
        if next == nil { moves.removeAll { $0.id == id } }
        if let old = all[id] { for y in old.first.y...old.last.y { for x in old.first.x...old.last.x { bins[[x, y]]?.removeAll { $0.id == id } } } }
        all[id] = next
        if let v = next { for y in v.first.y...v.last.y { for x in v.first.x...v.last.x { bins[[x, y], default: []].append(v) } } }
    }
    func visit(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ body: (Volume, SIMD2<Float>) -> Void) {
        guard !all.isEmpty else { return }
        let p = SIMD2(a.x, a.y), q = SIMD2(b.x, b.y), lo = Self.bin(simd_min(p, q)), hi = Self.bin(simd_max(p, q))
        for y in lo.y...hi.y { for x in lo.x...hi.x {
            guard let list = bins[[x, y]] else { continue }
            for v in list where x == max(lo.x, v.first.x) && y == max(lo.y, v.first.y) {
                if let interval = v.interval(a, b - a) { body(v, interval) }
            }
        } }
    }
}

extension CrowdWorld {
    public func shotCover(_ id: InstanceID, centre: SIMD3<Float> = .zero, half: SIMD3<Float>? = nil, yaw: UInt8 = 0, tree: Int? = nil, duration: Float = 0) {
        if let half, tree == nil { folk.cover.move(id, centre: centre, half: half, yaw: yaw, duration: duration) }
        else if let half { folk.cover.put(id, .init(id, centre, half, yaw, tree)) }
        else { folk.cover.put(id, nil) }
    }
}
