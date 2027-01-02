import WorldSim
import VoxelEngine
import simd

/// A contact waits only until crowd iteration ends. Its effects and any shots
/// still in the air survive a save, without serializing closures or store rows.
struct Impact: Codable {
    enum Effect: Codable {
        case art(String), arrow(Float), naval, tower(Float, String?, Double), hunt(Float, Wound)
        case curse, snow, brew, ray(Float), breath(Bool), spit, kindle(Int), play
    }
    var effect: Effect, shot: Shot, by, target: BodyID?
    var hit: BodyID?, point: SIMD2<Float> = .zero, hull: Ref?

    func remap(_ ids: [BodyID: BodyID]) -> Self {
        var copy = self
        copy.by = by.flatMap { ids[$0] }; copy.target = target.flatMap { ids[$0] }; copy.hit = hit.flatMap { ids[$0] }
        return copy
    }
    func apply(_ r: Realm) {
        switch effect {
        case .art(let name):
            if let by { r.part(GiftsDomain.self).arrive(Flight(due: r.time, art: name, by: by, target: target, at: point), hit, r) }
        case .arrow(let damage): if let hit { r.harm(hit, damage, .bullet, by: by) }
        case .naval:
            if let hit { r.harm(hit, 14, .bullet) }
            else if let hull { r.batter(hull, 0.12) }
        case let .tower(harm, status, duration):
            if let hit { r.harm(hit, harm, shot == .fireball ? .burn : shot == .ice ? .frost : .shock); if let status { r.afflict(hit, status, for: duration) } }
            if shot == .fireball, let i = r.land.index(point) { r.part(LandDomain.self).ignite(i, r) }
        case let .hunt(damage, cause):
            guard let hit else { return }; let life = r.part(LifeDomain.self)
            life.hit(shot, hit, r); r.harm(hit, damage, cause, by: by)
            if let by, hit == target, !r.isAlive(hit), r.isAlive(by), life.aims[by]?.who == hit, life.aims[by]?.urge == "life.hunt" {
                let prey = life.creature(hit, r)
                life.ate(by, 0.35 + Float(prey?.s.rank ?? 1) * 0.15, prey?.e.tags.contains(.fish) == true ? .fish : .meat, by: hit, r)
                life.aims[by]?.phase = 1; life.aims[by]?.next = r.time + 2.5; life.aims[by]?.until = r.time + 5
            }
        case .curse:
            if let hit { r.harm(hit, 9, .frost, by: by); if r.dice.roll() < 0.2 { r.afflict(hit, "cursed", for: 40) } }
        case .snow:
            if let hit { r.afflict(hit, "slowed", for: 8); r.cheer(hit, -0.03, "It throws very well.") }
        case .brew:
            guard let hit, let by else { return }; var n = r.dice.below(6)
            if n == 0, let frog = Lore.species["frog"], !r.hasRoom(for: frog) { n = 1 }
            if n == 0 { r.turn(hit, into: "frog", forSeconds: 25, by: by); r.cheer(hit, -0.2, "I was a frog. It was fine. It was not fine.") }
            else { r.afflict(hit, ["slowed", "confused", "asleep", "hasty", "cursed"][n - 1], for: 12) }
            r.tell(Tiding(.spell, hit, by: by, at: point, word: "potion"))
        case .ray(let harm):
            guard let by else { return }; let life = r.part(LifeDomain.self), floor = r.people.footing(near: point)?.z ?? 0
            if life.beasts[by]?.walk?.fired == true { if life.beasts[by] != nil { life.beasts[by]!.walk?.target = SIMD3(point, floor) } }
            life.show(.fire, SIMD3(point, floor), SIMD3(point, floor + 2), 1, 0, 1.5, r)
            life.scorch(point, 1, 90, r); life.splash(by, point, 1.8, harm, .burn, 0.12, r)
        case .breath(let great):
            guard let by else { return }; let life = r.part(LifeDomain.self)
            life.scorch(point, great ? 2 : 1, 130, r); life.splash(by, point, 1.8, 25, .burn, 0.08, r)
        case .spit:
            guard let by else { return }
            if let i = r.land.index(point), !r.land[i].isBuilt { r.land.edit(i) { $0.cover = .etchant; $0.depth = 2 } }
            r.part(LifeDomain.self).splash(by, point, 1.1, 35, .etch, 0, r)
        case .play: if let hit, let by { r.part(BodyDomain.self).snowed(hit, by: by, r) }
        case .kindle(let tile): if r.land.tiles.indices.contains(tile), r.land[tile].growth == .tree { r.part(LandDomain.self).ignite(tile, r) }
        }
    }
}

struct Delivery: Landing {
    weak var realm: Realm?
    var impact: Impact
    func callAsFunction(_ victim: BodyID?, _ p: SIMD3<Float>, _ object: InstanceID?) {
        guard let realm else { return }
        var landed = impact; landed.hit = victim; landed.point = SIMD2(p.x, p.y); landed.hull = object.flatMap { realm.hulls[$0] }
        realm.landings.append(landed)
    }
}

extension Realm: ShotWatch {
    public func kindle(_ tile: Int) {
        landings.append(Impact(effect: .kindle(tile), shot: .fireball, by: nil, target: nil))
    }
    func aim(_ tuning: inout Tuning, _ s: Soul, _ b: Build) {
        tuning.kin = s[.family]; tuning.friend = s.friend ?? s.lover
        // Somebody's cow is nearly a neighbour. The next deer in the herd is the next deer.
        let isGame = b.tags.contains(.beast) && !b.tags.contains(.person) && s[.village] == 0 && !s.isFavourite
        tuning.importance = isGame ? 0.25 : b.tags.contains(.child) ? 3 : b.tags.contains(.royal) ? 2.5 : b.tags.contains(.person) ? 1 : 0.8
        let training = Float(s.level - 1) * 0.035 + b.stats[.warfare] * 0.012
        tuning.accuracy = max(0.2, b.stats[.accuracy] + training)
        let wit = b.stats[.wits] * 0.04
        tuning.care = max(0.25, 0.5 + wit + tuning.accuracy * 0.35 + (b.tags.contains(.kind) ? 0.4 : 0))
        // Fear and hunger make the hand shake. They do not make the neighbours invisible.
        let isClouded = s.statuses["confused"] != nil || s.statuses["drunk"] != nil
        if isClouded || s.statuses["afraid"] != nil || s.statuses["starving"] != nil { tuning.accuracy *= 0.65 }
        if b.tags.contains(.cruel) { tuning.care *= 0.5 }
        else if b.tags.contains(.person), !isClouded { tuning.care = max(1, tuning.care) }
        if isClouded { tuning.care *= 0.38 }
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
        // A snowball thrown in fun is no stray shot, whoever it finds.
        if let id, souls[id]?.urge == "body.snow" { return }
        // Nobody apologises to a wild boar, and who is at somebody's throat has no stray shots for him.
        guard let hurt = souls[victim], victim != id, has(victim, tag: .person) || hurt.isFavourite || hurt[.village] != 0 else { return }
        let theirs = hurt[.kingdom], ours = id.flatMap { souls[$0]?[.kingdom] } ?? Ref(camp), gifts = part(GiftsDomain.self)
        guard !isAtWar(theirs, ours), id.map({ gifts.areFighting(victim, $0, self) }) != true else { return }
        let point = SIMD2(p.x, p.y), states = part(StatesDomain.self)
        let name = id == nil ? "a tower" : states.called(id, self), who = hurt.called
        let border = ours != 0 && theirs != 0 && theirs != ours
        if border { states.grudge(theirs, against: ours, "shot one of ours", self) }
        counts["stray shots", default: 0] += 1
        // Once is an accident: he is hurt and angry, the archer is ashamed, and nobody takes up arms. Again within the year is another matter.
        let isAgain = hurt.memories.contains { $0.event == .hurt && $0.other == id && years - $0.year < 1 }
        if let id, souls[id] != nil, !isAgain, has(id, tag: .person), !has(id, tag: .cruel), !has(id, tag: .mad), !has(status: "mad", id), !has(status: "raging", id) {
            gifts.slips[victim] = (id, time)
            feel(victim, for: id, border ? -0.2 : -0.1); cheer(victim, -0.17, "An accident, they say. It is in my leg all the same."); afflict(victim, "swearing", for: 4)
            remember(victim, Memory(event: .hurt, other: id, name: name, year: years, weight: 0.8))
            feel(id, for: victim, 0.15); cheer(id, -0.24, "I should have waited for a clear shot.")
        } else if let id, souls[id] != nil {
            gifts.slips[victim] = nil
            feel(victim, for: id, border ? -0.4 : -0.18); cheer(victim, -0.17, "I was on their side of the line.")
            remember(victim, Memory(event: .hurt, other: id, name: name, year: years, weight: 0.8))
            tell(Tiding(.betrayed, victim, by: id, at: point, word: "stray shot"))
            let indifferent = has(id, tag: .cruel) || has(id, tag: .mad) || !has(id, tag: .person)
            cheer(id, indifferent ? 0 : -0.24, indifferent ? "They were in the way." : "I should have waited for a clear shot.")
            // A herd does not keep accounts, and nobody can swear anything against a tower or a beast.
            if hurt[.family] != 0, has(victim, tag: .person), has(id, tag: .person), dice.roll() < 0.12 {
                for kin in members[hurt[.family]] ?? [] where kin != id && kin != victim { feel(kin, for: id, -0.45); remember(kin, Memory(event: .betrayed, other: id, name: name, year: years, weight: 0.7)) }
                record("The family of \(who) has sworn a feud with \(name) over a stray shot.", at: point, in: .houses, of: .being(id)); return
            }
        }
        // A grown person keeps it as a memory. Between kingdoms it is news; a child has it written down.
        let isNews = border || hurt.office == "king"
        guard hurt.isFavourite || has(victim, tag: .person) && (isNews || !hurt.isGrown) else { return }
        record("\(name) hit \(who) with a stray shot.", at: point, in: .wars, of: .being(victim), as: isNews ? .world : .own)
    }
    /// The crowd finishes its step before spells, wounds or building changes can
    /// spawn new bodies. Never keep the old realm alive across a world switch.
    func shotRoom(_ body: Being) -> BodyRoom {
        (people as? CrowdWorld)?.bodyRoom(body) ?? BodyRoom(body.kind, size: build(body.id)?.stature ?? 1, posture: body.posture)
    }
    func resolveShots() {
        guard !landings.isEmpty else { return }; let impacts = landings; landings = []
        for hit in impacts { hit.apply(self) }
    }
    @discardableResult func send(_ shot: Shot, by id: BodyID?, at target: BodyID?, from origin: SIMD3<Float>? = nil, to point: SIMD3<Float>? = nil, camp: Ref = 0, radius: Float = 0, effect: Impact.Effect) -> Bool {
        func centre(_ id: BodyID?, _ fraction: Float) -> SIMD3<Float>? {
            guard let id, let b = people.being(id), !b.isIndoors, !b.isDead else { return nil }
            let room = shotRoom(b)
            return b.place + SIMD3(0, 0, room.offset + room.height * fraction)
        }
        guard let start = origin ?? centre(id, 0.78), let end = point ?? centre(target, 0.55) else { return false }
        let payload = Impact(effect: effect, shot: shot, by: id, target: target)
        return people.send(shot, from: start, to: end, by: id, target: target, camp: UInt16(truncatingIfNeeded: camp), radius: radius, land: Delivery(realm: self, impact: payload))
    }
}
