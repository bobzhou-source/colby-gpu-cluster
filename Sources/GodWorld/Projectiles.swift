import WorldSim
import VoxelEngine
import simd

extension Realm {
    /// The crowd finishes its step before spells, wounds or building changes can
    /// spawn new bodies. Never keep the old realm alive across a world switch.
    @discardableResult func send(_ shot: Shot, by id: BodyID?, at target: BodyID?, from origin: SIMD3<Float>? = nil, to point: SIMD3<Float>? = nil, camp: Ref = 0, radius: Float = 0, _ effect: @escaping (Realm, BodyID?, SIMD2<Float>, InstanceID?) -> Void) -> Bool {
        func centre(_ id: BodyID?, _ fraction: Float) -> SIMD3<Float>? {
            guard let id, let b = people.being(id), !b.isIndoors, !b.isDead else { return nil }
            let height = BodyRoom(b.kind, size: stats(id)[.size]).height
            return b.place + SIMD3(0, 0, height * fraction)
        }
        guard let start = origin ?? centre(id, 0.78), let end = point ?? centre(target, 0.55) else { return false }
        return people.send(shot, from: start, to: end, by: id, target: target, camp: UInt16(truncatingIfNeeded: camp), radius: radius) { [weak self] hit, p, object in
            self?.landings.append { r in effect(r, hit, SIMD2(p.x, p.y), object) }
        }
    }
}
