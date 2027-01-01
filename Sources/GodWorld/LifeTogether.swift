import simd
import VoxelEngine
import WorldSim

/// People against what is no person: who is a match for it, alone or with the neighbours.
extension BodyDomain {
    /// What somebody is worth in such a fight. Nothing: too young, too hurt, or not the kind.
    func force(_ id: BodyID, _ r: Realm) -> Float { guard let s = r.souls[id], s.isGrown, !s.traits.contains("peaceful"), !s.traits.contains("dove"), !s.traits.contains("coward"), let me = r.people.being(id), me.health > 0.3 else { return 0 }
        let a = r.stats(id); return me.health * a[.health] * max(1, a[.damage]) * (1 + a[.warfare] / 20) }
    /// The same measure by which one alone dares.
    func isMatch(_ force: Float, for foe: BodyID, _ r: Realm) -> Bool { guard force > 0, let it = r.people.being(foe) else { return false }; let b = r.stats(foe); return force > it.health * b[.health] * max(1, b[.damage]) * 0.6 }
    /// Whether those of the same village who are at the same beast right now make up for what one lacks.
    func together(_ id: BodyID, _ foe: BodyID, _ r: Realm) -> Bool { guard let v = r.souls[id]?[.village], v != 0, !r.has(foe, tag: .person), let p = r.place(id), case let mine = force(id, r), mine > 0, !r.part(GiftsDomain.self).isTooHot(foe, for: id, r) else { return false }
        var others: [BodyID] = []
        r.people.near(p, 8) { b in if b.id != id, !b.isDead, let m = more[b.id], m.foe == foe, m.foeUntil > r.time { others.append(b.id) }; return true }
        var all = mine; for x in others { if let s = r.souls[x], s[.village] == v, s.statuses["asleep"] == nil { all += force(x, r) } }
        return !others.isEmpty && isMatch(all, for: foe, r) }
    /// Whether somebody in his right mind starts or goes on with this one. Between people other things count than strength.
    func takesOn(_ id: BodyID, _ foe: BodyID, _ r: Realm) -> Bool { guard r.has(id, tag: .person), !r.has(foe, tag: .person), !["mad", "raging", "tantrum"].contains(where: { r.has(status: $0, id) }) else { return true }
        return dares(id, foe, r) || together(id, foe, r) }
}
