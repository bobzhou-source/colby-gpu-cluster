import CoreGraphics
import Foundation
import Metal
import simd

/// Translucent weather does not replace a solid in the depth buffer. Inspect it
/// separately so brushes and powers still reach the land underneath.
public protocol CloudQuery: Sendable {
    func cloud(above ground: SIMD3<Float>, zoom: Float) -> (id: UInt64, shadow: Bool)?
}

/// Answers from the same bricks and the same rays the picture is made of. Safe from any thread.
final class EngineQuery: WorldQuery, CloudQuery, @unchecked Sendable {
    private struct Solid { let id: InstanceID, number: Int, tag: UInt32, instance: Instance, box: Extent, cos, sin: Float }
    private struct Picture { let camera: Camera, view: View, torus: SIMD2<Int>, rays, layer: MTLBuffer, table: [UInt16], clouds: [Plume] }
    private let store: BrickStore, lock = NSLock(); private static let cell: Float = 8 * texels
    private var owner: [Int: UInt32] = [:], solids: [Solid] = [], cells: [SIMD2<Int32>: [Int]] = [:], terrain = Terrain(), picture: Picture?
    init(_ store: BrickStore) { self.store = store }

    /// Which rays are on screen. Every frame.
    func show(_ camera: Camera, _ view: View, torus: SIMD2<Int>, rays: MTLBuffer, layer: MTLBuffer, table: [UInt16], clouds: [Plume]) { lock.withLock { picture = Picture(camera: camera, view: view, torus: torus, rays: rays, layer: layer, table: table, clouds: clouds) } }

    func cloud(above ground: SIMD3<Float>, zoom: Float) -> (id: UInt64, shadow: Bool)? {
        guard let clouds = lock.withLock({ picture?.clouds }), !clouds.isEmpty else { return nil }
        let at = VolumesPass.project(ground), cover = WeatherBank.cover(zoom)
        var front: (Float, UInt64)?, shade: UInt64?
        for p in clouds where p.style != .classic {
            let d = (at - VolumesPass.project(p.base)) / (7.5 * p.radius.x)
            let b = WeatherBank.shadow(p), q = ground.xy - SIMD2(b.x, b.y)
            let s = SIMD2((q.x - q.y) * b.z, (-q.x - q.y) * b.w)
            let body = cover > 0 && abs(d.x) < 1.2 && abs(d.y) < 1.12
            let shadow = cover < 1 && ground.z < p.base.z && abs(s.x) < 1.32 && abs(s.y) < 1.32
            guard body || shadow else { continue }
            WeatherBank.each(p) { c in
                let v = SIMD2(c.x, c.y), rr = c.z * c.z
                if body && simd_distance_squared(SIMD2(d.x, -d.y), v) < rr {
                    let key = (p.base.x + p.base.y + p.base.z, p.id)
                    if front == nil || key > front! { front = key }
                }
                if shadow && simd_distance_squared(s, v) < rr { shade = p.id }
            }
        }
        if let front { return (front.1, false) }
        return shade.map { ($0, true) }
    }
    /// What stands where. When something settled changed, and a few times a second for movers.
    private var describing = false
    var isBusy: Bool { lock.withLock { describing } }
    /// Take the world as it is now. False when the last description is still being made; ask again next frame.
    func describe(_ w: World, on queue: DispatchQueue) -> Bool { guard lock.withLock({ if describing { return false }; describing = true; return true }) else { return false }
        let bodies = w.bodies, terrain = w.terrain; queue.async { self.make(bodies, terrain) }; return true }
    private func make(_ bodies: [Body], _ terrain: Terrain) {
        var s: [Solid] = [], c: [SIMD2<Int32>: [Int]] = [:], owner: [Int: UInt32] = [:]; s.reserveCapacity(bodies.count)
        for b in bodies { owner[b.slot] = b.instance.tag; guard b.instance.solid else { continue }; let a = Float(b.instance.yaw & 15) * .pi / 8; for y in Int32((b.box.low.y / Self.cell).rounded(.down))...Int32((b.box.high.y / Self.cell).rounded(.down)) { for x in Int32((b.box.low.x / Self.cell).rounded(.down))...Int32((b.box.high.x / Self.cell).rounded(.down)) { c[SIMD2(x, y), default: []].append(s.count) } }
            s.append(Solid(id: b.id, number: b.number, tag: b.instance.tag, instance: b.instance, box: b.box, cos: cos(a), sin: sin(a))) }
        lock.withLock { (solids, cells, self.terrain) = (s, c, terrain); describing = false; self.owner = owner } }

    private func voxel(_ s: Solid, _ p: SIMD3<Float>) -> SIMD3<Int> { var q = p - s.instance.position * texels; q.z -= simd_dot(q.xy, s.instance.tilt); let v = SIMD3(s.cos * q.x + s.sin * q.y, s.cos * q.y - s.sin * q.x, q.z) / s.instance.scale; return SIMD3(Int(v.x.rounded(.down)), Int(v.y.rounded(.down)), Int(v.z.rounded(.down))) }
    private func near(_ p: SIMD3<Float>) -> ([Solid], Terrain) { lock.withLock { ((cells[SIMD2(Int32((p.x / Self.cell).rounded(.down)), Int32((p.y / Self.cell).rounded(.down)))] ?? []).map { solids[$0] }, terrain) } }
    private func holds(_ s: Solid, _ p: SIMD3<Float>) -> Bool { all(p .>= s.box.low) && all(p .<= s.box.high) && store.isSolid(s.number, voxel(s, p)) }

    func isSolid(_ p: SIMD3<Float>) -> Bool { let q = p * texels, (s, land) = near(q); if let g = land.height(q.xy), q.z < g.x { return true }; return s.contains { holds($0, q) } }
    func support(_ p: SIMD3<Float>) -> (z: Float, instance: InstanceID?) { let q = p * texels, (s, land) = near(q); var best = land.height(q.xy)?.x ?? -.infinity, who: InstanceID?; if best > q.z { best = -.infinity }
        for b in s where q.x >= b.box.low.x && q.x <= b.box.high.x && q.y >= b.box.low.y && q.y <= b.box.high.y && b.box.low.z <= q.z { let step = b.instance.scale, floor = max(best, b.box.low.z - step); var z = min(q.z, b.box.high.z) - 0.01
            while z > floor { let v = voxel(b, SIMD3(q.xy, z)); if store.isSolid(b.number, v) { let top = min(q.z, (Float(v.z) + 1) * step + b.instance.position.z * texels + simd_dot(q.xy - b.instance.position.xy * texels, b.instance.tilt)); if top > best { best = top; who = b.id }; break }; z -= step } }
        return (best / texels, who) }
    /// The pixel's own ray: what is picked is what is seen there.
    func pick(_ point: CGPoint, camera: Camera) -> (tag: UInt32, position: SIMD3<Float>)? { let (picture, owner) = lock.withLock { (picture, owner) }; guard let p = picture, p.camera == camera else { return nil }; let v = p.view
        let q = v.origin &+ SIMD2(Int(point.x * camera.displayScale), Int(point.y * camera.displayScale)) &* v.side; guard all(q .>= v.origin), all(q .< v.origin &+ v.size) else { return nil }
        let n = SIMD2(p.torus.x / 16, p.torus.y / 16), t = Int(p.table[(q.y / 16 % n.y) * n.x + q.x / 16 % n.x]), r = t > 0 ? p.layer.contents().assumingMemoryBound(to: Ray.self)[(t - 1) * 256 + (q.y & 15) * 16 + (q.x & 15)] : p.rays.contents().assumingMemoryBound(to: Ray.self)[(q.y % p.torus.y) * p.torus.x + q.x % p.torus.x]
        guard r.s > -1e8 else { return nil }; let at = View.base + (SIMD2<Float>(q) + 0.5) * v.sample, a = (at.x - 250) / 5.5, b = (at.y - 30) / 3.4, rise: Float = 2 * 3.4 / 5.5
        return (r.b != 0 && r.info & 0x4000_0000 == 0 ? owner[Int((r.info & 0x3FFF_FFFF) >> 3)] ?? 0 : 0, SIMD3((a + b) / 2, (b - a) / 2, 0) + r.s / texels * SIMD3(1, 1, rise)) }
}
