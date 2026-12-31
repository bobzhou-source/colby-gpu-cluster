import WorldSim
import VoxelEngine
import simd

extension Realm: ShotWatch {
    public func kindle(_ tile: Int) {
        landings.append { r in if r.land[tile].growth == .tree { r.part(LandDomain.self).ignite(tile, r) } }
    }
    func aim(_ tuning: inout Tuning, _ s: Soul, _ b: Build) {
        tuning.kin = s[.family]; tuning.friend = s.friend ?? s.lover
        tuning.importance = b.tags.contains(.child) ? 3 : b.tags.contains(.royal) ? 2.5 : b.tags.contains(.person) ? 1 : 0.8
        let training = Float(s.level - 1) * 0.035 + b.stats[.warfare] * 0.012
        tuning.accuracy = max(0.2, b.stats[.accuracy] + training)
        let wit = b.stats[.wits] * 0.04
        tuning.care = max(0.25, 0.5 + wit + tuning.accuracy * 0.35 + (b.tags.contains(.kind) ? 0.4 : 0))
        if b.tags.contains(.cruel) { tuning.care *= 0.5 }
        if s.statuses["afraid"] != nil || s.statuses["confused"] != nil || s.statuses["drunk"] != nil || s.statuses["starving"] != nil {
            tuning.care *= 0.38; tuning.accuracy *= 0.65
        }
        if b.tags.contains(.mad) || s.statuses["mad"] != nil || s.statuses["raging"] != nil || (!b.tags.contains(.person) && !b.tags.contains(.mage) && !b.tags.contains(.kind)) { tuning.care = 0 }
    }

    public func protects(_ point: SIMD3<Float>, radius: Float, by id: BodyID?, camp: UInt16) -> Bool {
        let s = id.flatMap { souls[$0] }, home = s?.home ?? 0, village = s?[.village] ?? 0
        guard home != 0 || village != 0 || camp != 0 else { return false }
        let p = SIMD2(point.x, point.y)
        func near(_ n: Ref) -> Bool { guard let b = structures[n], b.health > 0 else { return false }; return simd_distance_squared(p, simd_clamp(p, b.low, b.high)) <= radius * radius }
        if home != 0, near(home) { return true }
        let towns = part(TownsDomain.self)
        if let t = towns.towns[village], t.builds.contains(where: near) { return true }
        if camp != 0 { for (v, t) in towns.towns where v != village && groups[v]?.parent == Ref(camp) { if t.builds.contains(where: near) { return true } } }
        return false
    }

    func sawThrow(_ victim: Being, by id: BodyID) {
        guard let thrower = people.being(id), victim.id != id, isAlive(victim.id), !has(status: "blind", victim.id),
              simd_distance(victim.place, thrower.place) <= 9,
              (people as? CrowdWorld)?.clearShot(from: victim.place + SIMD3(0, 0, 0.5), to: thrower.place + SIMD3(0, 0, 0.5)) != false else { return }
        stray(victim.id, by: id, camp: 0, at: victim.place)
    }

    public func stray(_ victim: BodyID, by id: BodyID?, camp: UInt16, at p: SIMD3<Float>) {
        guard let hurt = souls[victim], victim != id else { return }
        let theirs = hurt[.kingdom], ours = id.flatMap { souls[$0]?[.kingdom] } ?? Ref(camp)
        guard !isAtWar(theirs, ours) else { return }
        let point = SIMD2(p.x, p.y), states = part(StatesDomain.self)
        let name = id == nil ? "A tower" : states.called(id, self), who = states.called(victim, self)
        let border = ours != 0 && theirs != 0 && theirs != ours
        if border { states.grudge(theirs, against: ours, "shot one of ours", self) }
        counts["stray shots", default: 0] += 1
        if let id, souls[id] != nil {
            feel(victim, for: id, border ? -0.4 : -0.18); cheer(victim, -0.17, "I was on their side of the line.")
            remember(victim, Memory(event: .hurt, other: id, name: name, year: years, weight: 0.8))
            tell(Tiding(.betrayed, victim, by: id, at: point, word: "stray shot"))
            let indifferent = has(id, tag: .cruel) || has(id, tag: .mad) || !has(id, tag: .person)
            cheer(id, indifferent ? 0 : -0.24, indifferent ? "They were in the way." : "I should have waited for a clear shot.")
            if hurt[.family] != 0, dice.roll() < 0.12 {
                for kin in members[hurt[.family]] ?? [] where kin != id && kin != victim { feel(kin, for: id, -0.45); remember(kin, Memory(event: .betrayed, other: id, name: name, year: years, weight: 0.7)) }
                record("The family of \(who) has sworn a feud with \(name) over a stray shot.", at: point, in: .houses, of: .being(id)); return
            }
        }
        if border || hurt.isFavourite || !hurt.isGrown || hurt.office == "king" { record("\(name) hit \(who) with a stray shot.", at: point, in: .wars, of: .being(victim)) }
    }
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
