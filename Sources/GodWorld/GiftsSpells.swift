import Foundation
import simd
import VoxelEngine
import WorldSim

/// What a spell costs, how far it goes and how it flies. What it does is the `ending` of its entry, with the caster as "me"; the rest is in `strike`.
/// `isDeadly`: nothing for a quarrel among neighbours.
struct Spell { var cost: Float, range: Float = 6, shot: Shot? = nil, isHostile = false, inFights = true, isDeadly = false }

enum Spells {
    static let all: [String: Spell] = [
        "teleport": Spell(cost: 8), "fire": Spell(cost: 6, shot: .fireball, isHostile: true, isDeadly: true), "bloodrain": Spell(cost: 9, range: 4), "curse": Spell(cost: 7, shot: .orb, isHostile: true, isDeadly: true), "silence": Spell(cost: 5, shot: .orb, isHostile: true), "shield": Spell(cost: 8), "lightning": Spell(cost: 12, range: 8, isHostile: true, isDeadly: true), "tornado": Spell(cost: 14, isHostile: true, isDeadly: true),
        "skeleton": Spell(cost: 12, range: 4), "cure": Spell(cost: 6, range: 4), "seedlings": Spell(cost: 4, range: 3, inFights: false), "grass": Spell(cost: 3, range: 3, inFights: false), "frost": Spell(cost: 6, shot: .ice, isHostile: true), "snare": Spell(cost: 4, shot: .web, isHostile: true), "lamp": Spell(cost: 8, range: 5)]
    private static func spell(_ id: String, _ name: String, _ line: String, _ does: [Rule.Then], _ shape: (inout Entry) -> Void = { _ in }) -> Entry { Entry(.spell, id, name, line) { $0.tags = [.mage]; $0.urges = ["gifts.cast": 1]; $0.ending = does; $0.affectedBy = ["status.silenced", "status.sparkling", "status.spent"]; shape(&$0) } }
    static let entries: [Entry] = [
        spell("teleport", "Somewhere else", "Leaves a small, surprised gust of wind.", [.cure("slowed"), .ground(.magic, 0.2, radius: 0)]),
        spell("fire", "Ember dart", "Small, fast and very keen to meet you.", [.other(.afflict("burning", 6)), .other(.health(-10, .burn)), .other(.ground(.fire, 0.3, radius: 0))]),
        spell("bloodrain", "Mending rain", "Red, warm and good for the knees. Bring a hat.", [.health(30, .hand), .near(.living, radius: 3, .health(12, .hand)), .ground(.blood, 0.25, radius: 2), .cure("rusting")]) { $0.affectedBy.append("item.mosscrook") },
        spell("curse", "Butterside", "From now on everything lands the wrong way up.", [.other(.afflict("cursed", 60))]) { $0.affectedBy.append("item.bonerattle") },
        spell("silence", "Hush", "Takes the words out of somebody's mouth and keeps them.", [.other(.afflict("silenced", 20))]),
        spell("shield", "Bubble", "Unpoppable, for about as long as you need it.", [.afflict("shielded", 6), .cure("burning")]),
        spell("lightning", "Loose wire", "The sky has bad wiring; this one knows where.", [.other(.health(-28, .shock)), .other(.tell(.struck)), .other(.ground(.fire, 0.3, radius: 0))]) { $0.affectedBy.append("item.lanternstaff") },
        spell("tornado", "Pocket whirl", "Pocket size. The pocket did not survive.", [.other(.afflict("confused", 4)), .other(.afflict("flung", 1))]) { $0.affectedBy.append("item.boilerstaff") },
        spell("skeleton", "Encore", "The late are asked back for one more song.", [.ground(.magic, 0.2, radius: 1), .mood(0.05, "They remember all the steps.")]) { $0.tags = [.mage, .cursed]; $0.affectedBy.append("item.bonerattle") },
        spell("cure", "Good as new", "Tastes of peppermint and authority.", [.other(.health(25, .hand)), .other(.cure("poisoned"))]) { $0.affects = Illnesses.all.map { "illness." + $0.entry.id }; $0.urges["gifts.nurse"] = 5 },
        spell("seedlings", "Green thumb", "Says something nice to the ground, and the ground answers.", [.ground(.water, 0.05, radius: 1), .mood(0.03, "Hello, little ones.")]) { $0.affectedBy.append("item.mosscrook") },
        spell("grass", "Carpet", "Rolls out the lawn, edges and all.", [.ground(.char, -0.5, radius: 1), .mood(0.02, "Much better underfoot.")]) { $0.affectedBy.append("item.stick") },
        spell("frost", "Cold shoulder", "Meant exactly the way it feels.", [.other(.afflict("frozen", 4)), .other(.health(-6, .frost)), .other(.ground(.frost, 0.3, radius: 0))]),
        spell("snare", "Loose thread", "Pull it and somebody trips.", [.other(.afflict("slowed", 8)), .other(.cure("hasty"))]) { $0.affectedBy.append("item.mosscrook") },
        spell("lamp", "True light", "Shows things as they are. Some of them mind.", [.near(.undead, radius: 4, .health(-25, .burn)), .near(.undead, radius: 4, .afflict("afraid", 6)), .near(.person, radius: 4, .cure("mad")), .ground(.taint, -0.5, radius: 2)]) { $0.tags = [.mage, .holy]; $0.affectedBy.append("item.lanternstaff") }]
}

extension GiftsDomain {
    func spells(of id: BodyID, _ r: Realm) -> [String] { (r.build(id)?.arts ?? []).filter { Spells.all[$0] != nil } }
    /// Tries a spell. False: he could not even begin.
    @discardableResult public func cast(_ spell: String, by id: BodyID, on target: BodyID?, at p: SIMD2<Float>? = nil, _ r: Realm) -> Bool { guard let x = Spells.all[spell], let s = r.souls[id], r.isAlive(id), !s.traits.contains("mute"), s.statuses["silenced"] == nil, s.statuses["spent"] == nil, s.statuses["stunned"] == nil, let from = r.people.being(id)?.place else { return false }
        let here = SIMD2(from.x, from.y), aim = target.flatMap(r.place) ?? p ?? here; guard target.map(r.isAlive) ?? !x.isHostile, simd_distance(here, aim) <= x.range + 0.5 else { return false }
        // Stray magic in the ground pays for part of it.
        let n = r.stats(id), tile = r.land.index(here), stray = tile.map { Float(r.land[$0].magic) / 255 } ?? 0, price = x.cost * (1 - stray * 0.5) / max(5, n[.spark]); guard s.spark >= price else { return false }
        if spell == "tornado" || spell == "lightning", let target, let loc = r.people.being(target)?.place,
           (r.people as? CrowdWorld)?.safeArea(loc, radius: spell == "tornado" ? 2.2 : 0.8, by: id, target: target) == false { return false }
        let works = r.dice.roll() < 0.65 + n[.wits] * 0.02 + Float(s.level) * 0.01 + (s.statuses["sparkling"] != nil ? 0.3 : 0)
        if works, let shot = x.shot, let t = target, !toss(shot, spell, id, t, r) { return false }
        r.souls[id]!.spark -= price; if stray > 0.05, let tile { r.land.edit(tile) { $0.magic = UInt8(max(0, Int($0.magic) - 12)) } }
        r.afflict(id, "spent", for: s.traits.contains("quickspark") ? 2 : 4); r.counts["spells", default: 0] += 1
        guard works else { r.cheer(id, -0.03, "It worked at home."); return true }
        r.note("spell." + spell); r.tell(Tiding(.spell, target ?? id, by: id, at: aim, word: spell))
        if x.shot == nil { strike(spell, id, target, aim, r) }
        return true }

    /// The spell arrives.
    func strike(_ spell: String, _ id: BodyID, _ target: BodyID?, _ at: SIMD2<Float>, _ r: Realm) { guard let e = Lore.find(.spell, spell), let x = Spells.all[spell], r.souls[id] != nil else { return }
        if x.isHostile, let t = target { if r.has(status: "shielded", t) { return }; if x.shot != nil, r.build(t)?.arts.contains("deflect") == true, canMove(t, r), r.dice.roll() < skill(t, r) { did("deflect", t, id, at: nil, r); if let shot = x.shot { _ = toss(shot, spell, t, id, r) }; return } }
        if let struck = x.isHostile || spell == "cure" ? target : nil { r.changes.show(.spell, struck, r) }
        else if ["shield", "cure", "lamp", "bloodrain"].contains(spell) { r.changes.show(.spell, id, r) }
        if !x.isHostile || target != nil { let me = Moment(me: id, other: spell == "cure" ? target ?? id : target, at: spell == "teleport" ? r.place(id) : at, key: "spell." + spell); for t in e.ending { r.act(t, me) } }
        if x.isHostile, let t = target, r.isAlive(t) { r.feel(t, for: id, -0.4, isBlow: true); engage(t, id, r) }
        switch spell { case "teleport": jump(id, r)
            case "cure": let who = target ?? id; if cleanse(who, [Ailment.illness], r) > 0 { r.cheer(who, 0.2, "I had forgotten what well feels like.") }; if who != id { r.feel(who, for: id, 0.3) }
            case "bloodrain": r.people.near(at, 3) { if !$0.isDead, r.has(status: "rusting", $0.id) { r.cure($0.id, "rusting") }; return true }
            case "lightning": poof(at, .glow, 0x5FC9D6, r); if let i = r.land.index(at) { r.land.edit(i) { $0.char = UInt8(min(255, Int($0.char) + 60)) } }
            case "tornado": var close: [BodyID] = []; r.people.near(at, 2.2) { if $0.id != id, !$0.isDead { close.append($0.id) }; return close.count < 12 }
                for o in close where !r.has(status: "shielded", o) { guard let pos = r.place(o), r.isAlive(o) else { continue }; let q = pos - at, l = simd_length(q), out = l > 0.05 ? q / l : SIMD2(1, 0); r.people.launch(o, SIMD3(out.x * 2 - out.y * 3, out.y * 2 + out.x * 3, 4)); r.afflict(o, "flung", for: 1); r.harm(o, 6, .crush, by: id) }; poof(at, .dust, 0, r); for i in r.land.under(at, Brush(radius: 1)) { if r.land[i].growth != .tree, r.land[i].growth != .none { r.land.edit(i) { $0.growth = .none } }; if r.land[i].fire > 0 { r.land.edit(i) { $0.fire = 0 } } }
            case "skeleton": encore(id, at, r)
            case "seedlings": for i in r.land.under(at, Brush(radius: 1)) { let t = r.land[i]; guard t.isOpen, t.soil.isFertile, t.cover == .none, t.biome != .none else { continue }; if t.growth == .none || t.growth == .grass { if r.dice.roll() < 0.4 { r.land.edit(i) { $0.growth = r.dice.roll() < 0.3 ? .tree : .flower; $0.stage = 0; $0.strain = $0.biome } } } else if t.growth.rawValue <= Growth.wheat.rawValue { r.land.edit(i) { if $0.stage < Tile.ripe { $0.stage = min(Tile.ripe, $0.stage + 20) } } } }
            case "grass": for i in r.land.under(at, Brush(radius: 1)) { let t = r.land[i]; guard t.isOpen, t.soil.isFertile, t.cover == .none else { continue }; var b = t.biome; r.land.around(i) { if b == .none { b = r.land[$0].biome } }; r.land.edit(i) { $0.biome = b == .none ? .meadow : b; $0.isTouched = true; if $0.growth == .none { $0.growth = .grass; $0.stage = 0; $0.strain = .none } } }
            default: break } }
    /// Away from whoever is after him, or home.
    private func jump(_ id: BodyID, _ r: Realm) { guard let p = r.place(id) else { return }; var to = p; if let f = fights[id]?.foe { let w = apart(id, f, r); to = p + w * 9 } else if let m = r.structures[r.souls[id]?.home ?? 0]?.middle { to = m } else { let a = r.dice.roll() * 6.28; to = p + SIMD2(cos(a), sin(a)) * 8 }
        guard let q = r.people.footing(near: to) ?? r.people.footing(near: p + (p - to) * 0.7) else { return }; poof(p, .dust, 0xA35BC9, r); r.people.place(id, at: q); poof(SIMD2(q.x, q.y), .dust, 0xA35BC9, r); fights[id] = nil }
    /// One of the dead gets up, on the caster's side. Five at most follow one caster.
    private func encore(_ id: BodyID, _ at: SIMD2<Float>, _ r: Realm) {
        // It follows the one who asked. It does not move into the village, join the army or learn the hymns, and with them this spell.
        guard let c = late(for: id, near: at, 5, r), r.part(GoreDomain.self).raise(c.id, into: "skeleton", by: id, r) else { return }
        r.souls[c.id]!.friend = id; r.souls[c.id]!.feelings = [id: 1]; r.afflict(c.id, "encore", for: 240) }

    /// Somebody who can be asked back: had bones, and has not been back before. Whoever was asked back does not ask others.
    private func late(for id: BodyID, near p: SIMD2<Float>, _ far: Float, _ r: Realm) -> Being? {
        guard let me = r.souls[id], !HorrorDomain.lesser.contains(me.species), r.part(HorrorDomain.self).band(of: id) < 5 else { return nil }; var found: Being?
        r.people.near(p, far) { b in
            guard b.isDead, !r.held.contains(b.id), let s = r.souls[b.id], let tags = Lore.find(.species, s.species)?.tags,
                  tags.contains(.living), !tags.meets([.undead, .spirit, .plant, .machine, .mechanical, .stone, .tiny]) else { return true }
            found = b; return false }
        return found }

    /// In a fight: the first spell of his that helps now.
    func castInAnger(_ id: BodyID, _ foe: BodyID, _ d: Float, _ arts: [String], _ r: Realm) -> Bool { guard r.souls[id]?.statuses["spent"] == nil else { return false }; let health = r.people.being(id)?.health ?? 1, isPetty = isQuarrel(id, foe, r)
        let open = arts.filter { a in guard let x = Spells.all[a], x.inFights, d <= x.range || !x.isHostile, !x.isDeadly || !isPetty else { return false }; switch a { case "teleport": return health < 0.35; case "bloodrain", "cure": return health < 0.6; case "shield": return health < 0.8; case "lamp": return r.has(foe, tag: .undead) || r.has(foe, tag: .monster); case "silence": return !spells(of: foe, r).isEmpty; case "curse": return !r.has(status: "cursed", foe); case "skeleton": return r.place(id).flatMap { late(for: id, near: $0, 5, r) } != nil; default: return true } }
        guard let a = r.dice.pick(open) else { return false }; return cast(a, by: id, on: Spells.all[a]!.isHostile ? foe : a == "cure" || a == "bloodrain" ? id : nil, r) }
    /// In peace: whatever here could do with a little help. Nil: nothing.
    func errand(for id: BodyID, _ r: Realm) -> (spell: String, on: BodyID?, at: SIMD2<Float>)? { guard let p = r.place(id), let s = r.souls[id], s.spark > 0.4 else { return nil }
        for a in spells(of: id, r) { switch a {
            case "cure", "bloodrain": var who: BodyID?; r.people.near(p, 7) { b in guard !b.isDead, r.isAlive(b.id) else { return true }; if a == "cure" ? r.has(b.id, tag: .infected) : b.health < 0.6, b.id == id || r.regard(id, b.id) > -0.1 { who = b.id }; return who == nil }; if let who { return (a, who, r.place(who) ?? p) }
            case "skeleton": if r.isNight, let x = late(for: id, near: p, 7, r) { return (a, nil, SIMD2(x.place.x, x.place.y)) }
            case "seedlings", "grass": if let i = r.land.index(p) { let t = r.land[i]; if t.isOpen, t.soil.isFertile, t.cover == .none, a == "grass" ? t.biome == .none || t.char > 80 : t.biome != .none && t.growth == .none { return (a, nil, p) } }
            case "lamp": if let i = r.land.index(p), r.land[i].taint > 90 { return (a, nil, p) }; case "teleport": if r.isNight, let m = r.structures[s.home]?.middle, simd_distance(m, p) > 14 { return (a, nil, p) }
            default: break } }
        return nil }
    /// Watching closely is half of knowing how.
    func study(_ t: Tiding, _ r: Realm) { guard let by = t.other, let p = t.at, Spells.all[t.word] != nil else { return }; var seen = 0
        r.people.near(p, 5) { b in guard b.id != by, !b.isDead, let s = r.souls[b.id], s.isGrown, !s.spells.contains(t.word), !s.traits.contains("mute") else { return true }; let wits = r.stats(b.id)[.wits]; if wits > 6, r.has(b.id, tag: .person), r.dice.roll() < (wits - 5) * 0.004 { learn(t.word, b.id, r) }; seen += 1; return seen < 12 } }
    func learn(_ art: String, _ id: BodyID, _ r: Realm) { guard r.souls[id] != nil else { return }; if Lore.find(.trait, art) != nil { r.gain(id, art) } else { r.souls[id]!.spells.insert(art); r.renew(id) }; r.tell(Tiding(.learned, id, at: r.place(id), word: art)); r.counts["learned", default: 0] += 1; r.cheer(id, 0.15, "So that is how it is done.") }
    func poof(_ p: SIMD2<Float>, _ kind: Plume.Kind, _ colour: UInt32, _ r: Realm) { guard puffs.count < 40, let q = r.people.footing(near: p) else { return }; plumeCount &+= 1; let x = Plume(id: 0x61F7_0000_0000 + plumeCount, kind: kind, base: q, reach: [0, 0, 1.2], radius: [0.25, 0.7], strength: 1, rate: 1, color: colour, style: .flow); puffs.append((x, r.time + Realm.duration(1.2))) }
}
