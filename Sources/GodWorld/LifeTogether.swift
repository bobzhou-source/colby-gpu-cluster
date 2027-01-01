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
    func together(_ id: BodyID, _ foe: BodyID, _ r: Realm) -> Bool { guard let v = r.souls[id]?[.village], v != 0, !r.has(foe, tag: .person), let p = r.place(foe), case let mine = force(id, r), mine > 0, !r.part(GiftsDomain.self).isTooHot(foe, for: id, r) else { return false }
        var others: [BodyID] = []
        r.people.near(p, Self.cry) { b in if b.id != id, !b.isDead, let m = more[b.id], m.foe == foe, m.foeUntil > r.time { others.append(b.id) }; return true }
        var all = mine; for x in others { if let s = r.souls[x], s[.village] == v, s.statuses["asleep"] == nil { all += force(x, r) } }
        return !others.isEmpty && isMatch(all, for: foe, r) }
    /// Whether somebody in his right mind starts or goes on with this one. Between people other things count than strength.
    func takesOn(_ id: BodyID, _ foe: BodyID, _ r: Realm) -> Bool { guard r.has(id, tag: .person), !r.has(foe, tag: .person), !["mad", "raging", "tantrum"].contains(where: { r.has(status: $0, id) }) else { return true }
        return dares(id, foe, r) || together(id, foe, r) }

    /// How far a child's scream carries, and from how far they come running for it.
    static let cry: Float = 14
    /// The small ones who see it do not wait until they are bitten too.
    func callIn(near p: SIMD2<Float>, from foe: BodyID, of village: Ref, _ r: Realm) {
        for (id, _) in r.around(p, 9) { guard id != foe, let s = r.souls[id], !s.isGrown, !s.isEgg, s[.village] == village, r.isAlive(id), r.has(id, tag: .person), !r.driven.contains(id), !r.held.contains(id), r.people.being(id)?.isIndoors == false else { continue }
            if let m = more[id], let f = m.foe, m.foeUntil > r.time, r.isAlive(f) { continue }
            more[id, default: More()].foe = foe; more[id]!.foeUntil = r.time + 12; r.souls[id]![.safety] = min(s[.safety], 0.3) } }
    /// Where somebody runs who is no match for it: the nearest door of the village, a child also to its parents. Never past the beast. Nil: nowhere but away.
    func shelter(_ id: BodyID, _ s: Soul, _ p: SIMD2<Float>, from foe: SIMD2<Float>, _ r: Realm) -> (at: SIMD2<Float>, house: Ref?)? {
        guard s[.village] != 0, r.has(id, tag: .person), !r.has(id, tag: .monster) else { return nil }
        let towns = r.part(TownsDomain.self), far = simd_distance(foe, p); var best: (at: SIMD2<Float>, house: Ref?)?, least: Float = 25
        func weigh(_ q: SIMD2<Float>, _ house: Ref?) { let way = q - p, d = simd_length(way); guard d < least, d < 1.5 || simd_dot(way / d, foe - p) < 0.5 * far else { return }; best = (q, house); least = d }
        for h in towns.towns[s[.village]]?.builds ?? [] { guard let x = r.structures[h], x.kind == "house" || x.kind == "hall", x.fire == 0, towns.works(h, r) else { continue }; weigh(towns.door(h, r), h) }
        if !s.isGrown { for m in [s.mother, s.father].compactMap({ $0 }) where r.isAlive(m) && r.souls[m]?.urge != "body.flee" { if let q = r.place(m) { weigh(q, nil) } } }
        return best }
    /// Where a child plays: where it is, as long as the fire or its own door is in sight, otherwise on the way back there.
    func yard(_ s: Soul, _ p: SIMD2<Float>, _ r: Realm) -> SIMD2<Float> { guard !s.isGrown, let fire = r.groups[s[.village]]?.middle else { return p }
        let home = r.structures[s.home]?.middle ?? fire, far = min(simd_distance(fire, p), simd_distance(home, p)); return far > 8 && far < 45 ? home : p }
    /// Nobody takes a child along to the hunt or into the woods: it follows its parents about the village, and those without a village anywhere.
    func mayTrail(_ s: Soul, _ parent: BodyID, _ r: Realm) -> Bool { guard let q = r.place(parent) else { return false }; return s[.village] == 0 || r.land.index(q).map { r.land.owner[$0] == s[.village] } ?? false }
    /// A couple, or two who could become one.
    func mightPair(_ a: BodyID, _ b: BodyID, _ r: Realm) -> Bool { guard let s = r.souls[a], let x = r.souls[b] else { return false }; return s.lover == b || s.species == x.species && s.isGrown && x.isGrown && !Self.isKin(a, b, r) && suits(a, s, b, x, r) }
}
