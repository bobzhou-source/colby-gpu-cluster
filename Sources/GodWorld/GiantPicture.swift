import simd
import VoxelEngine
import WorldSim

/// The city owns the joints. The realm supplies the actor, including bodies still lying on the ground.
public struct GiantPose {
    public let body: Being, species: String, yaw: Float, walked: Float, moving: Bool, asleep: Bool, meat: Float
    public let time: Double, night: Bool, chargeAge: Double?, target: SIMD3<Float>?, warmth: Float, roaring: Bool, carrying: Bool
    public static let stride: Float = 2.4, windup = 2.0, recovery = 7.0
    public static func portrait(_ species: String) -> Self {
        let b = Being(id: BodyID(index: 0, generation: 1), kind: Lore.species[species]!.kind, place: .zero)
        // The Great Dragon guards its hoard at rest; the young one spreads its wings in flight.
        let resting = species == "greatWyrm"
        return GiantPose(body: b, species: species, yaw: resting ? .pi / 2 : 0, walked: 0, moving: false, asleep: resting, meat: 1,
                         time: 0, night: false, chargeAge: nil, target: nil, warmth: 0, roaring: false, carrying: false)
    }
    public static func usesRig(_ species: String) -> Bool {
        switch species { case "kaiju", "golem", "saucer", "deepOne", "yellowKing", "wyrm", "greatWyrm", "kraken": true; default: false }
    }
}

public protocol GiantArt: AnyObject {
    func draw(_ pose: GiantPose, in realm: Realm)
    func finish(_ realm: Realm, whole: Bool)
    func mouth(_ pose: GiantPose) -> SIMD3<Float>
    func foot(_ pose: GiantPose, near: Bool) -> (SIMD2<Float>, Float)
    func sound(at: SIMD2<Float>, roar: Bool)
}

struct GiantWalk: Codable {
    var last: SIMD2<Float>?, yaw: Float = 0, walked: Float = 0, moving = false
    var began: Double?, target: SIMD3<Float>?, fired = false, roar: Double?
}

extension LifeDomain {
    func pose(_ id: BodyID, _ r: Realm) -> GiantPose? {
        guard let s = r.souls[id], GiantPose.usesRig(s.species), let b = r.people.being(id), !b.isIndoors else { return nil }
        let beast = beasts[id], walk = beast?.walk ?? GiantWalk(), down = b.isDead || beast?.isAsleep == true || b.posture == .sleeping || r.has(status: "asleep", id)
        let meat = b.isDead ? r.part(GoreDomain.self).remains.first { $0.body == id }?.meat ?? 1 : 1
        return GiantPose(body: b, species: s.species, yaw: walk.yaw, walked: walk.walked,
                         moving: walk.moving && !down, asleep: down, meat: meat, time: r.seconds, night: r.isNight,
                         chargeAge: down ? nil : walk.began.map { r.seconds - $0 }, target: down ? nil : walk.target,
                         warmth: min(1, (beast?.hoard ?? 0) / 45), roaring: !down && (walk.roar ?? -1) > r.seconds, carrying: beast?.away.isEmpty == false)
    }

    func drawGiants(_ r: Realm, whole: Bool) {
        guard let art = r.giantArt else { return }
        for id in r.large.sorted() {
            guard let s = r.souls[id], GiantPose.usesRig(s.species) else { r.large.remove(id); continue }
            if let p = pose(id, r) { art.draw(p, in: r) }
        }
        art.finish(r, whole: whole)
    }
}
