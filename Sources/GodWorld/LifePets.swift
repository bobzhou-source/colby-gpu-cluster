import Foundation
import simd
import VoxelEngine
import WorldSim

extension Species {
    /// Small and tame enough to share a house with: any land or air animal up to the size of a wolf or a cow.
    public var livesWithPeople: Bool { Lore.byKind[.species]?[id].map { suits(people: $0.tags) } ?? false }
    func suits(people tags: Tags) -> Bool { !isSapient && habitat != .water && rank <= 5 && tags.contains(.beast) }
    /// Takes one person to heart, and the house with them: it barks, defends and mourns.
    public var isFaithful: Bool { livesWithPeople && traits.contains("loyal") }
}

/// How an animal comes to belong to somebody, what it does there, and how it is lost again. Whose it is stands in `LifeKept`.
extension LifeDomain {
    /// Somebody an animal walks behind, and the village it was led away from.
    struct Led { var who: BodyID, from: Ref? = nil }
    /// An animal at the place where its person lies, and who may take it in when it has waited long enough.
    struct Wait: Codable { var at: SIMD2<Float>, until: Double, dead: BodyID, name: String, heirs: [BodyID] }
    private static let names = ["Biscuit", "Button", "Pickle", "Captain", "Doormat", "Turnip", "Sergeant", "Crumb", "Bagel", "Waffles", "Gravy", "Muffin", "Deputy", "Toast", "Socks", "Professor", "Noodle", "Bolt", "Fuse", "Gasket", "Dumpling", "Mister Paws", "Lint", "Radish", "Thursday", "Pudding", "Admiral", "Cashew", "Mop", "Teapot"]
    private static let patience = 4 * Realm.month

    // MARK: Small questions

    func isHerded(_ s: Soul) -> Bool { s.owner != nil || s.keeper != nil }
    private func kind(_ s: Soul) -> String { Words.species(s.species).lowercased() }
    /// The village somebody eats and sleeps in, person or animal.
    private func place(of id: BodyID, _ s: Soul, _ r: Realm) -> Ref { s[.village] != 0 ? s[.village] : r.village(ofKept: id) }
    /// Same village, same house or the person itself: nobody it barks at or bites.
    func isOurs(_ x: BodyID, _ o: Soul, to id: BodyID, _ s: Soul, _ r: Realm) -> Bool { if x == s.owner || o.owner == id || (s.owner != nil && o.owner == s.owner) { return true }; let v = place(of: id, s, r); return v != 0 && place(of: x, o, r) == v }
    func mayOwn(_ p: BodyID, _ id: BodyID, _ r: Realm) -> Bool { guard p != id, r.isAlive(p), r.isAlive(id), let who = r.souls[p], let s = r.souls[id], r.has(p, tag: .person), !isBeast(who), isBeast(s), !s.isEgg, s.turnsBack == nil, beasts[id] == nil, let k = Lore.species[s.species], k.livesWithPeople else { return false }; return k.uplifted != who.species }
    /// Nobody in the house has an animal to come home to, and there would be something for its bowl.
    func misses(_ p: BodyID, _ r: Realm) -> Bool { guard r.isAlive(p), r.has(p, tag: .person), let s = r.souls[p], !s.isEgg, scraps(s[.village], r) != nil else { return false }
        return !([p] + (r.structures[s.home]?.residents ?? [])).contains { o in r.animals(of: o).contains { Lore.species[r.souls[$0]?.species ?? ""]?.isLivestock == false } } }
    /// What a village puts down for an animal: the food it has most of, as long as there is more than one meal for everybody.
    func scraps(_ v: Ref, _ r: Realm, where fits: (Good) -> Bool = \.isFood) -> Good? { guard let g = r.groups[v], g.ended == nil, g.numbers["famine"] == nil else { return nil }
        guard g.goods.reduce(0, { $0 + ($1.key.isFood ? $1.value : 0) }) > r.members[v]?.count ?? 0 else { return nil }
        return g.goods.filter { $0.value > 0 && fits($0.key) }.max { ($0.value, $1.key.rawValue) < ($1.value, $0.key.rawValue) }?.key }
    /// For the herd it is the pen that counts, for a house animal how many already trip people up.
    func mayHaveYoung(_ v: Life, _ r: Realm) -> Bool { if let k = v.s.keeper { return r.part(TownsDomain.self).penRoom(k, r) > 0 }; guard let o = v.s.owner, let s = r.souls[o] else { return false }; return r.animals(of: o).count < 3 && scraps(s[.village], r) != nil }
    private func feed(_ id: BodyID, from v: Ref, _ good: Good, _ r: Realm) { r.groups[v]!.goods[good, default: 1] -= 1; ate(id, 0.5, good, r) }
    /// The door an animal of this person lies at: theirs, or the middle of their village.
    private func home(of p: BodyID, _ r: Realm) -> SIMD2<Float>? { guard let s = r.souls[p] else { return nil }; if let b = r.structures[s.home], b.health > 0 { return r.part(TownsDomain.self).door(b.id, r) }; return r.part(TownsDomain.self).fold(of: s[.village], r) }
    /// Where a kept animal stays and how far it strays from there: the herd round its shepherd by day and at the fold by night, any other round its person.
    func tether(_ s: Soul, _ r: Realm) -> (at: SIMD2<Float>, reach: Float)? { let towns = r.part(TownsDomain.self)
        if let v = s.keeper { guard let f = towns.fold(of: v, r) else { return nil }; if r.isNight { return (f, 3.5) }; if let d = towns.drover(of: v, r), r.isAlive(d), let q = r.place(d) { return (q, 8) }; return (f, 9) }
        guard let o = s.owner, r.isAlive(o), let q = r.place(o) else { return nil }; return (q, 10) }
    /// Ground outside the herd's reach. An empty stomach does not ask how far that is.
    func strays(_ v: Life, to q: SIMD2<Float>, _ r: Realm) -> Bool { guard v.s[.food] >= 0.25, let t = tether(v.s, r) else { return false }; let d = simd_distance(q, t.at); return d > t.reach + 1 && d > simd_distance(v.p, t.at) - 1 }

    // MARK: Coming to somebody

    /// It is theirs from now on and has a name. What gives wool or milk goes with the village's herd.
    func adopt(_ id: BodyID, by p: BodyID, _ thought: (String) -> String, _ r: Realm) { guard let s = r.souls[id], let who = r.souls[p] else { return }; let isStock = Lore.species[s.species]?.isLivestock == true, v = who[.village]
        r.heed(.being(p)); take(id, owner: p, keeper: isStock && v != 0 ? v : nil, r); if isStock, v != 0 { led[id] = Led(who: p) }
        if s.name.isEmpty { let used = Set(r.animals(of: p).compactMap { r.souls[$0]?.name }); r.souls[id]!.name = r.dice.pick(Self.names.filter { !used.contains($0) }) ?? "Another One" }
        let name = r.souls[id]!.name, liked = s.feelings[p] ?? 0; if liked < 0.7 { r.feel(id, for: p, 0.7 - liked) }; r.feel(p, for: id, 0.4)
        r.cheer(p, 0.25, thought(name)); r.remember(p, "\(name) the \(kind(s)) came to live with us", about: id, at: r.place(id), weight: 0.7)
        r.record("\(who.called) took in \(TalesDomain.article(kind(s))) and called it \(name). Nobody asked which of them was adopted.", 0xE9C46A, at: r.place(id), in: .places, of: .being(p), as: .first("pet.\(s.species)")) }
    /// It likes somebody, has been fed or mended by them, and there is a place by the door.
    func befriend(_ id: BodyID, _ p: BodyID, _ r: Realm) { guard let s = r.souls[id], mayOwn(p, id, r) else { return }; let v = r.souls[p]?[.village] ?? 0
        if s[.food] < 0.7, let good = scraps(v, r) { feed(id, from: v, good, r); r.feel(id, for: p, 0.2) }
        guard !r.isKept(id), (r.souls[id]?.feelings[p] ?? 0) >= 0.5, r.regard(p, id) >= 0, hasPlace(for: id, with: p, r) else { return }
        adopt(id, by: p, { "\($0) followed me home. I did very little to stop it." }, r) }
    private func hasPlace(for id: BodyID, with p: BodyID, _ r: Realm) -> Bool { guard let s = r.souls[p] else { return false }; return Lore.species[r.souls[id]?.species ?? ""]?.isLivestock == true ? s[.village] != 0 && r.part(TownsDomain.self).penRoom(s[.village], r) > 0 : misses(p, r) }
    /// Set down beside somebody by a hand from above. False: nobody here could keep it.
    func present(_ id: BodyID, _ r: Realm) -> Bool { guard !r.isKept(id), let p = nearest(id, 1.6, r, { x, _ in self.mayOwn(x, id, r) }) else { return false }; bestow(id, on: p, r); return true }
    func bestow(_ id: BodyID, on p: BodyID, _ r: Realm) { guard let s = r.souls[id] else { return }
        if let o = s.owner, o != p, r.isAlive(o) { r.witness(o, -0.3, "A hand from the sky gave my \(kind(s)) to \(r.say(p))", about: id, at: r.place(id)) }
        adopt(id, by: p, { "\($0) came down from the sky, and it is mine." }, r); r.witness(p, 0.4, "A hand from the sky gave me an animal of my own", about: id, at: r.place(id)); r.part(HandDomain.self).gave(to: p, r) }
    /// From one person to another, with the basket.
    private func hand(_ id: BodyID, from a: BodyID, to b: BodyID, _ thought: (String) -> String, _ r: Realm) { let species = r.souls[id]?.species ?? ""; adopt(id, by: b, thought, r); r.feel(b, for: a, 0.3); r.cheer(a, 0.1, "One fewer to trip over. I miss it already."); r.tell(Tiding(.gave, b, by: a, at: r.place(id), word: species, subject: .being(id))) }
    /// The young ones of somebody's own animal, with the mother's place taken. Animals of the herd are not given away like this.
    private func spare(_ o: BodyID, _ r: Realm) -> [BodyID] { let all = r.animals(of: o).filter { Lore.species[r.souls[$0]?.species ?? ""]?.isLivestock == false }, ids = Set(all); return all.filter { x in guard let s = r.souls[x], !s.isEgg, let m = s.mother else { return false }; return ids.contains(m) } }
    /// Once a month somebody with a litter finds one of them a home: a child of the house first, then whoever nearby is liked and has none.
    private func litters(_ r: Realm) { for o in pets.keys.sorted() where r.isAlive(o) { guard let p = r.place(o), let me = r.souls[o], let pup = spare(o, r).first(where: { r.years - (r.souls[$0]?.born ?? 0) >= 0.3 }) else { continue }
            let all = r.around(p, 20, most: 40).map(\.id).filter { x in x != o && r.souls[x]?[.village] == me[.village] && r.regard(o, x) > 0 && mayOwn(x, pup, r) && misses(x, r) }
            func rank(_ x: BodyID) -> Float { let s = r.souls[x]!; return r.regard(o, x) + (s.isGrown ? 0 : 1) + (s.mother == o || s.father == o ? 1 : 0) }
            if let to = all.max(by: { (rank($0), $1) < (rank($1), $0) }) { hand(pup, from: o, to: to, { "\($0) chose me. It fell asleep in my shoe." }, r) }
            // Nobody wants it, and it can look after itself.
            else if r.souls[pup]?.isGrown == true, r.animals(of: o).count > 3 { release(pup, r) } } }
    private func wedding(_ a: BodyID, _ b: BodyID, _ r: Realm) { guard let v = r.souls[a]?[.village], v != 0, misses(a, r), misses(b, r) else { return }
        for o in pets.keys.sorted() where o != a && o != b && r.souls[o]?[.village] == v && r.isAlive(o) && r.regard(o, a) + r.regard(o, b) > 0 { guard let pup = spare(o, r).first, mayOwn(a, pup, r) else { continue }; hand(pup, from: o, to: a, { "\($0) was the best present. It ate the second best." }, r); return } }

    // MARK: Living with somebody

    /// A house animal: behind its person by day, at the door by night, and at the bowl in between.
    func heel(_ v: Life, _ r: Realm) -> Pursuit { if let w = waits[v.id] { r.souls[v.id]?.task = "Waiting"; if simd_distance(v.p, w.at) > 1.6 { return go(v.id, w.at, r) ? .going : finish(v.id, .failed) }; r.people.order(v.id, r.isNight ? .sleep : .stay); return .going }
        guard v.s.keeper == nil, let o = v.s.owner, r.isAlive(o), let q = r.place(o) else { return finish(v.id, .failed) }; let door = home(of: o, r), d = simd_distance(v.p, q)
        if var a = aims[v.id], a.urge == v.urge { guard r.time < a.until else { return finish(v.id) }
            switch a.phase { case 1: guard simd_distance(v.p, a.at) <= 2 else { return go(v.id, a.at, r) ? .going : finish(v.id, .failed) }; if let v0 = r.souls[o]?[.village], let good = scraps(v0, r) { feed(v.id, from: v0, good, r) }; return finish(v.id)
            case 2: return .going
            case 3: guard let x = a.who, r.isAlive(x), let at = r.place(x) else { return finish(v.id) }; if simd_distance(v.p, at) > 1.2 { return go(v.id, at, run: true, r) ? .going : finish(v.id, .failed) }
                r.cheer(x, 0.12, "\(v.s.displayName) has my stick. \(v.s.displayName) always has my stick."); r.cheer(v.id, 0.1, "Stick."); r.souls[x]?[.company] += 0.3; r.souls[v.id]?[.company] += 0.3; r.feel(x, for: v.id, 0.1); r.feel(v.id, for: x, 0.1); r.souls[v.id]?.rests["life.play"] = r.time + 20; return finish(v.id)
            default: if d < 2.2 { return finish(v.id) }; a.at = q; aims[v.id] = a; return go(v.id, q, run: d > 9, r) ? .going : finish(v.id, .failed) } }
        if v.s[.food] < 0.55, let door, simd_distance(v.p, door) < 40, scraps(r.souls[o]?[.village] ?? 0, r) != nil { aims[v.id] = Aim(urge: v.urge, until: r.time + 25, at: door, phase: 1); return .going }
        // Hungry and nothing in the bowl: it sees to itself.
        if v.s[.food] < 0.3 { return .failed }
        if r.isNight || d > 60, let door { let off = simd_distance(v.p, door); if off > 2.5 { return go(v.id, door, run: off > 15, r) ? .going : .failed }; guard r.isNight else { return .failed }; r.people.order(v.id, .sleep); r.souls[v.id]?[.sleep] += 0.3; aims[v.id] = Aim(urge: v.urge, until: r.time + 6, at: v.p, phase: 2); return .going }
        if d > 4, d < 60 { aims[v.id] = Aim(urge: v.urge, until: r.time + 8, at: q); return go(v.id, q, run: d > 9, r) ? .going : finish(v.id, .failed) }
        if (v.s.rests["life.play"] ?? 0) <= r.time, let x = nearest(v.id, 7, r, { x, s in !s.isGrown && !s.isEgg && s.statuses["asleep"] == nil && r.has(x, tag: .person) && self.isOurs(x, s, to: v.id, v.s, r) }) { aims[v.id] = Aim(urge: v.urge, until: r.time + 9, who: x, phase: 3); return .going }
        return .failed }
    /// An animal of the herd: behind whoever fetches it, round the shepherd by day, at the fold by night. Within reach by day it does as it likes.
    func flock(_ v: Life, _ r: Realm) -> Pursuit { guard let k = v.s.keeper else { return finish(v.id, .failed) }; let fold = r.part(TownsDomain.self).fold(of: k, r)
        if let l = led[v.id] { if let fold, simd_distance(fold, v.p) < 5 { led[v.id] = nil; return finish(v.id) }
            if r.isAlive(l.who), let q = r.place(l.who), case let d = simd_distance(q, v.p), d < 25 { if d < 1.8 { r.people.order(v.id, .stay); return .going }; return go(v.id, q, run: d > 4, r) ? .going : finish(v.id, .failed) }
            led[v.id] = nil }
        if let a = aims[v.id], a.urge == v.urge, a.phase == 1 { return r.time < a.until && r.isNight ? .going : finish(v.id) }
        guard r.isNight || v.s[.food] >= 0.25, let t = tether(v.s, r) else { return finish(v.id, .failed) }; let d = simd_distance(t.at, v.p)
        if d <= t.reach { guard let fold, simd_distance(fold, v.p) < 9 else { return finish(v.id, .failed) }
            // Where nothing grows they eat what was put by, if there is enough of it.
            if v.s[.food] < (r.isNight ? 0.5 : 0.3), let good = scraps(k, r, where: { $0 == .herbs || $0 == .grain }) { feed(v.id, from: k, good, r) }
            guard r.isNight else { return finish(v.id, .failed) }; r.people.order(v.id, .sleep); r.souls[v.id]?[.sleep] += 0.3; aims[v.id] = Aim(urge: v.urge, until: r.time + 8, at: v.p, phase: 1); return .going }
        guard let a = aim(v.id, v.urge, r, { Aim(urge: v.urge, until: r.time + 10, at: about(t.at, t.reach * 0.4, r)) }) else { return .failed }
        if simd_distance(a.at, v.p) < 1 || simd_distance(a.at, t.at) > t.reach { return finish(v.id) }; return go(v.id, a.at, run: d > 14, r) ? .going : finish(v.id, .failed) }
    /// A faithful one of the village fetches whichever of the herd is furthest off.
    func roundUp(_ v: Life, _ r: Realm) -> Pursuit { let village = r.village(ofKept: v.id); guard village != 0, v.s.keeper == nil else { return finish(v.id, .failed) }
        guard let a = aim(v.id, v.urge, r, { var best: BodyID?, most: Float = 0; for x in flocks[village] ?? [] where r.isAlive(x) && led[x] == nil { guard let s = r.souls[x], let t = tether(s, r), let q = r.place(x), simd_distance(q, v.p) < 25, case let d = simd_distance(q, t.at), d > t.reach, d > most else { continue }; most = d; best = x }; return best.map { Aim(urge: v.urge, until: r.time + 15, who: $0) } }),
              let x = a.who, r.isAlive(x), let q = r.place(x), let s = r.souls[x], let t = tether(s, r) else { return finish(v.id, .failed) }
        guard simd_distance(q, v.p) < 2 else { let off = q - t.at, l = simd_length(off); return go(v.id, l > 0.1 ? q + off / l : q, run: true, r) || go(v.id, q, run: true, r) ? .going : finish(v.id, .failed) }
        aims[x] = nil; r.souls[x]!.urge = "life.flock"; r.souls[x]!.task = "Going with the herd"; r.souls[x]!.rests["life.flock"] = nil; r.cheer(v.id, 0.1, "That one counted as two."); return finish(v.id) }

    // MARK: Barking

    /// Whoever has no business here: a monster, a thief at work, or a beast after one of ours.
    private func isIntruder(_ x: BodyID, _ o: Soul, to id: BodyID, _ s: Soul, _ r: Realm) -> Bool { guard x != s.owner, o.statuses["asleep"] == nil, !o.isEgg else { return false }
        // It smells what the neighbours have not noticed.
        if r.has(x, "vampirism"), r.isNight, s.owner.flatMap({ r.souls[$0]?.home }) != o.home || o.home == 0 { return true }
        if isOurs(x, o, to: id, s, r) { return false }
        if r.has(x, tag: .monster), !HorrorDomain.gentle.contains(o.species), !HorrorDomain.vermin.contains(o.species) { return true }
        if ["life.raid", "life.steal", "life.rustle", "gifts.pinch"].contains(o.urge) { return true }
        if o.urge == "life.hunt", let prey = aims[x]?.who, let p = r.souls[prey] { return isOurs(prey, p, to: id, s, r) }; return false }
    private func intruder(_ id: BodyID, _ s: Soul, _ r: Realm) -> Aim? { nearest(id, r.isNight ? 11 : 8, r) { x, o in self.isIntruder(x, o, to: id, s, r) }.map { Aim(urge: "life.bark", until: r.time + 7, who: $0) } }
    /// Called with every look round, asleep or not.
    func listen(_ id: BodyID, _ s: Soul, _ r: Realm) { guard s.owner != nil, s.isGrown, Lore.species[s.species]?.isFaithful == true, (s.rests["life.bark"] ?? 0) <= r.time, s.urge != "life.bark", s.urge != "life.defend", let a = intruder(id, s, r) else { return }
        r.afflict(id, "onguard", for: 8); r.cure(id, "asleep"); aims[id] = a; r.souls[id]!.urge = "life.bark"; r.souls[id]!.task = "Barking" }
    func bark(_ v: Life, _ r: Realm) -> Pursuit { guard let a = aim(v.id, v.urge, r, { intruder(v.id, v.s, r) }), let x = a.who, r.isAlive(x), let q = r.place(x), simd_distance(q, v.p) < 16 else { return finish(v.id) }
        if a.phase == 0 { aims[v.id]!.phase = 1; rouse(v, x, q, r) }
        let d = simd_distance(q, v.p); if d > 4 { return go(v.id, q, run: true, r) ? .going : finish(v.id, .failed) }; r.people.order(v.id, .stay); return .going }
    /// Everybody in earshot is up, looks where it looks, and whoever lives by not being seen thinks again.
    private func rouse(_ v: Life, _ x: BodyID, _ q: SIMD2<Float>, _ r: Realm) { guard let o = r.souls[x] else { return }; let village = r.village(ofKept: v.id), isMonster = r.has(x, tag: .monster) || r.has(x, "vampirism"); var up = 0; r.souls[v.id]!.rests["life.bark"] = r.time + 30
        for (b, _) in r.around(v.p, 10, most: 32) where b != x && r.isAlive(b) && r.has(b, tag: .person) { guard let s = r.souls[b], isOurs(b, s, to: v.id, v.s, r) else { continue }; up += 1
            if s.statuses["asleep"] != nil { r.cheer(b, -0.03, "\(v.s.displayName) is barking. Something is out there.") }; r.afflict(b, "onguard", for: 15); if !isOurs(x, o, to: b, s, r) { r.feel(b, for: x, -0.2) } }
        if isMonster { let horror = r.part(HorrorDomain.self); horror.suspect(x, 0.5, at: q, r)
            // The watch comes to look.
            if village != 0 { for b in (r.members[village] ?? []).sorted() where r.has(status: "sentry", b) && r.isAlive(b) { horror.folk.posts[b] = q } }
            r.record("\(v.s.displayName) barked half the night. In the morning everybody agreed that the \(kind(v.s)) had been right.", 0xE9C46A, at: v.p, in: .horrors, of: .being(v.id), as: .first("dog.bark")); return }
        // One dog is a nuisance. One dog and its people is a bad night's work.
        guard r.dice.roll() < (up > 0 ? 0.85 : 0.45) else { return }; if !o.urge.isEmpty { r.souls[x]!.rests[o.urge] = r.time + 30 }; r.souls[x]!.urge = ""; aims[x] = nil; frights[x] = v.p; r.afflict(x, "afraid", for: 4); r.people.order(x, .flee(SIMD3(v.p, 0))) }

    // MARK: Losing and being lost

    /// What happens to people happens to their animals, and the other way round.
    func belongings(_ t: Tiding, _ r: Realm) { switch t.event {
        case .born: guard t.word != "placed", let id = t.who, let m = r.souls[id]?.mother, let mum = r.souls[m], isHerded(mum), let s = r.souls[id], isBeast(s), !isHerded(s) else { return }; take(id, owner: mum.owner, keeper: mum.keeper, r)
        case .turned, .evolved: guard let id = t.who, let s = r.souls[id], r.isKept(id), !isBeast(s) || Lore.species[s.species]?.livesWithPeople != true else { return }; waits[id] = nil; release(id, r)
        case .healed: guard let id = t.who, let by = t.other, let s = r.souls[id], isBeast(s), mayOwn(by, id, r) else { return }; r.feel(id, for: by, 0.5); befriend(id, by, r)
        case .hurt: guard let id = t.who, let by = t.other, id != by, let s = r.souls[id], let o = r.souls[by], pets[id]?.isEmpty == false || isHerded(s), !isOurs(by, o, to: id, s, r), let p = r.place(id) else { return }
            for (x, _) in r.around(p, 14, most: 40) where x != by && x != id && grudges[x] == nil { guard let d = r.souls[x], d.owner != nil, d.isGrown, Lore.species[d.species]?.isFaithful == true, isOurs(id, s, to: x, d, r) else { continue }; grudge(x, by, r) }
            if isHerded(s) { for x in hurtBy(id, s, r) { r.feel(x, for: by, -0.2) } }
        case .died: guard let id = t.who, let s = r.souls[id], let p = t.at ?? r.place(id) else { return }
            if let mine = pets[id], !mine.isEmpty { let after = heirs(id, s, r); for x in mine where r.souls[x]?.owner == id && r.isAlive(x) { bereave(x, id, s, after, at: p, r) } }
            for x in led.keys.sorted() where led[x]!.who == id { let from = led[x]!.from; led[x] = nil; if let from, r.isAlive(x), let g = r.groups[from], g.ended == nil { take(x, owner: nil, keeper: from, r) } }
            led[id] = nil; waits[id] = nil; if isHerded(s) { miss(id, s, at: p, r) } else if isBeast(s) { orphans(id, s, at: p, r) }
        case .buried: guard let dead = t.who, let p = t.at else { return }; for x in waits.keys.sorted() where waits[x]!.dead == dead { waits[x]!.at = p }
        case .fellInLove: if let a = t.who, let b = t.other { wedding(a, b, r) }
        case .captured: if t.who == nil, case let .group(v)? = t.subject { spoils(v, r) }
        case .ended: guard case let .group(v)? = t.subject, let all = flocks[v], !all.isEmpty else { return }; r.record("Nobody was left to open the gate at \(r.groups[v]?.name ?? "the village"), so the herd opened it.", 0xE9C46A, at: r.groups[v]?.middle, in: .places, of: .group(v), as: .first("herd.wild")); for x in all { ownerOnly(x, r) }
        default: return } }
    private func ownerOnly(_ x: BodyID, _ r: Realm) { guard let o = r.souls[x]?.owner, r.isAlive(o) else { return release(x, r) }; let v = r.souls[o]?[.village] ?? 0; take(x, owner: o, keeper: v != 0 && r.groups[v]?.ended == nil ? v : nil, r) }
    /// Those who take it personally when something is done to this animal.
    private func hurtBy(_ id: BodyID, _ s: Soul, _ r: Realm) -> [BodyID] { if let o = s.owner { return r.isAlive(o) ? [o] : [] }; guard let v = s.keeper else { return [] }; return Set([r.part(TownsDomain.self).drover(of: v, r), r.groups[v]?.leader].compactMap { $0 }).filter { r.isAlive($0) }.sorted() }
    private func miss(_ id: BodyID, _ s: Soul, at p: SIMD2<Float>, _ r: Realm) { let by = r.lastBlow[id]?.by, isStolen = by.flatMap { r.souls[$0].map { o in !isOurs(by!, o, to: id, s, r) } } ?? false
        if isStolen, let by { for x in hurtBy(id, s, r) { r.feel(x, for: by, -0.4) } }
        guard let o = s.owner, r.isAlive(o) else { return }; let isStock = Lore.species[s.species]?.isLivestock == true
        r.cheer(o, isStock ? -0.1 : -0.35, isStock ? "\(s.displayName) was the good one." : "I still step over the place where \(s.displayName) lies."); r.remember(o, isStolen && by != nil ? "\(r.souls[by!]?.called ?? "Somebody") killed my \(kind(s)) \(s.name)" : "My \(kind(s)) \(s.name) died", about: isStolen ? by : id, at: p, weight: 0.8); if !isStock { r.afflict(o, "mourning", for: 10) } }
    /// Whoever would take in the animals of the dead, the closest first.
    private func heirs(_ id: BodyID, _ s: Soul, _ r: Realm) -> [BodyID] { let family = (r.members[s[.family]] ?? []).sorted(), children = family.filter { r.souls[$0]?.mother == id || r.souls[$0]?.father == id }, house = (r.structures[s.home]?.residents ?? []).sorted()
        var all: [BodyID?] = [s.lover]; for x in children { all.append(x) }; all.append(s.mother); all.append(s.father); for x in house { all.append(x) }; for x in family { all.append(x) }; all.append(s.friend)
        var out: [BodyID] = []; for case let x? in all where x != id && !out.contains(x) && r.isAlive(x) && r.has(x, tag: .person) { out.append(x) }; return out }
    private func bereave(_ x: BodyID, _ dead: BodyID, _ s: Soul, _ after: [BodyID], at p: SIMD2<Float>, _ r: Realm) { guard let a = r.souls[x] else { return }
        // What belongs to the herd stays with the herd.
        if a.keeper != nil { let to = after.first { mayOwn($0, x, r) && r.souls[$0]?[.village] == a.keeper }; take(x, owner: to, keeper: a.keeper, r); return }
        take(x, owner: nil, keeper: nil, r); if Lore.species[a.species]?.isFaithful == true { waits[x] = Wait(at: p, until: r.time + Self.patience, dead: dead, name: s.called, heirs: after); r.cheer(x, -0.5, "Any minute now."); return }; _ = inherit(x, after, s.called, r) }
    private func inherit(_ x: BodyID, _ after: [BodyID], _ dead: String, _ r: Realm) -> Bool { guard let p = r.place(x), let to = after.first(where: { mayOwn($0, x, r) }) ?? nearest(x, 14, r, { b, _ in self.mayOwn(b, x, r) && self.misses(b, r) }) else { return false }
        adopt(x, by: to, { "\($0) was \(dead)'s. Now it sleeps on my feet." }, r); return true }
    /// The young of a dead mother go with whoever stands by and has a heart, or at least a pen.
    private func orphans(_ id: BodyID, _ s: Soul, at p: SIMD2<Float>, _ r: Realm) { guard Lore.species[s.species]?.livesWithPeople == true else { return }; var all: [BodyID] = []
        r.people.near(p, 8) { b in if !b.isDead, let o = r.souls[b.id], o.mother == id, !o.isGrown, !o.isEgg, !self.isHerded(o) { all.append(b.id) }; return true }
        for x in all.sorted() { if let to = nearest(x, 12, r, { b, o in o.statuses["asleep"] == nil && self.mayOwn(b, x, r) && self.hasPlace(for: x, with: b, r) }) { adopt(x, by: to, { "\($0) had nobody left, and looked at me." }, r) } } }
    /// Whoever takes a village takes half its herd home, if home is near and has room.
    private func spoils(_ v: Ref, _ r: Realm) { guard let g = r.groups[v], let seat = r.groups[g.parent]?.seat, seat != v, let to = r.groups[seat], to.ended == nil, simd_distance(g.middle, to.middle) < 80 else { return }
        let loose = r.herd(of: v).filter { r.souls[$0]?.owner == nil }; var n = 0; for x in loose.prefix((loose.count + 1) / 2) { guard r.part(TownsDomain.self).penRoom(seat, r) > 0 else { break }; take(x, owner: nil, keeper: seat, r); n += 1 }
        guard n > 0 else { return }; if let l = g.leader { r.cheer(l, -0.1, "They took the herd. The herd waved.") }; r.record("\(to.name) drove off the herd of \(g.name). The animals have no opinion on flags.", 0xC96A5A, at: g.middle, in: .wars, of: .group(v), also: seat) }
    /// Led away by a thief: into the thief's own herd if there is one, else the thief's own.
    func rustled(_ id: BodyID, by v: Life, _ r: Realm) { guard let s = r.souls[id] else { return }; let from = r.village(ofKept: id), mine = v.s[.village], robbed = hurtBy(id, s, r)
        if mine != 0, r.part(TownsDomain.self).penRoom(mine, r) > 0 { take(id, owner: nil, keeper: mine, r) } else { take(id, owner: v.id, keeper: nil, r) }; led[id] = Led(who: v.id, from: s.keeper)
        r.souls[id]!.urge = s.keeper == nil || mine == 0 ? "" : "life.flock"
        for x in robbed { r.cheer(x, -0.15, "I counted them twice. One of them is somewhere else."); r.remember(x, "\(v.s.called) took \(s.name.isEmpty ? "one of our herd" : s.name)", about: v.id, at: v.p, weight: 0.6) }
        r.tell(Tiding(.stole, robbed.first, by: v.id, at: v.p, amount: 1, word: s.species, subject: .group(from)))
        let us = r.groups[from]?.parent ?? 0, them = r.groups[mine]?.parent ?? 0; if us != 0, them != 0, us != them { r.part(StatesDomain.self).grudge(us, against: them, "led our animals away", r) }
        r.record("\(v.s.called) led \(TalesDomain.article(kind(s))) out of \(r.groups[from]?.name ?? "somebody's yard"). It went along without a struggle, which hurt most.", 0xC96A5A, at: v.p, in: .places, of: .group(from), as: .first("rustled.\(from)")) }

    /// Once a month: whoever waited long enough, litters, people who moved, and animals nobody comes for any more.
    func belongingsByMonth(_ r: Realm) { for x in waits.keys.sorted() where waits[x]!.until <= r.time { let w = waits[x]!; waits[x] = nil; guard r.isAlive(x), inherit(x, w.heirs, w.name, r), let s = r.souls[x] else { continue }
            r.record("\(s.displayName) waited where \(w.name) lay, and then went home with \(s.owner.flatMap { r.souls[$0]?.called } ?? "somebody").", 0xE9C46A, at: r.place(x), in: .places, of: .being(x), as: .first("dog.grave")) }
        for v in flocks.keys.sorted() { let g = r.groups[v], fold = r.part(TownsDomain.self).fold(of: v, r)
            for x in flocks[v] ?? [] where r.isAlive(x) { guard g?.ended == nil, g != nil, let s = r.souls[x] else { ownerOnly(x, r); continue }; if let o = s.owner, let now = r.souls[o]?[.village], now != 0, now != v { ownerOnly(x, r); continue }
                // So far off for so long that it has forgotten the way.
                if led[x] == nil, let fold, far(x, fold, r) > 90 { release(x, r) } } }
        for o in pets.keys.sorted() where !r.isAlive(o) { for x in pets[o] ?? [] where r.isAlive(x) && r.souls[x]?.owner == o { take(x, owner: nil, keeper: r.souls[x]?.keeper, r) } }
        litters(r) }
}
