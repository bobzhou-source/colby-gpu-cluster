import Foundation
import simd
import VoxelEngine
import WorldSim

/// What somebody can do besides hitting. A learned move is a trait of the same name; things and kinds lend theirs by naming "move.x".
enum Moves {
    /// These pursuits deliver blows, rather than simply ordering a journey.
    static func inCombat(_ urge: UrgeID, _ id: BodyID, _ r: Realm) -> Bool {
        switch urge {
        case "body.hitback", "body.fight", "body.tantrum", "states.fight", "towns.hunter",
             "life.defend", "life.guard", "life.hunt", "life.mad", "life.feud", "life.raid",
             "horror.moon", "horror.prowl", "horror.hunt", "horror.frenzy", "horror.stalk", "horror.guard": true
        case "hand.heed": r.part(HandDomain.self).tasks[id]?.kind == .attack
        default: false
        }
    }

    private static func move(_ id: String, _ name: String, _ line: String, _ after: [Rule.Then], _ shape: (inout Entry) -> Void = { _ in }) -> Entry { Entry(.move, id, name, line) { $0.ending = after; shape(&$0); $0.affectedBy += ["status.winded", "status.slowed", "status.stunned"] } }
    static let trained = ["backstep", "block", "dash", "deflect", "dodge"]
    static let all: [Entry] = [
        move("dash", "Lunge", "Arrives slightly before the shout does.", [.afflict("winded", 2.5)]) { $0.affects = ["status.fighting", "status.winded"]; $0.affectedBy = ["quality.quick", "urge.gifts.train"] },
        move("backstep", "Step back", "Remembers something urgent, over there.", [.afflict("winded", 2), .cure("bitten"), .cure("angry")]) { $0.affectedBy = ["item.spear", "item.bow", "urge.gifts.train"] },
        move("dodge", "Sidestep", "Was here. Is here no longer.", [.afflict("winded", 1.5), .cure("startled")]) { $0.affectedBy = ["quality.light", "urge.gifts.train"] },
        move("block", "Block", "Puts something solid where the face was.", [.afflict("winded", 1.5), .other(.afflict("startled", 1))]) { $0.affectedBy = ["item.armour", "item.stick", "urge.gifts.train"] },
        move("deflect", "Return to sender", "The arrow has reconsidered.", [.afflict("winded", 2), .mood(0.05, "Did anybody see that?")]) { $0.affectedBy = ["item.sword", "urge.gifts.train"]; $0.affects = ["move.throwstone"] },
        move("leap", "Leap", "From above, for emphasis.", [.afflict("winded", 3), .other(.afflict("stunned", 1))]) { $0.affectedBy = ["item.hammer", "quality.light"] },
        move("throwbomb", "Throw a parcel bomb", "Handle with care. Then do not.", [.afflict("winded", 5), .afflict("onguard", 5), .tell(.blast)]) { $0.affectedBy = ["item.loudhorn", "status.raging"] },
        move("throwtorch", "Throw a torch", "Sharing warmth, at speed.", [.afflict("winded", 4), .ground(.fire, 0.5, radius: 0), .near(.undead, radius: 5, .afflict("afraid", 5))]) { $0.affectedBy = ["item.boilerstaff", "item.solderingiron"] },
        move("throwstone", "Throw a stone", "The oldest message there is.", [.afflict("winded", 2.5), .other(.afflict("startled", 1))]) { $0.affectedBy = ["move.deflect", "item.stick"] },
        move("throwsnow", "Throw a snowball", "Loses nobody's respect except the target's.", [.afflict("winded", 2), .other(.afflict("slowed", 3)), .other(.need(.warmth, -0.1))]) { $0.affectedBy = ["item.frostmallet", "item.boots"] }]
    static let hostileBlows: Set<Wound> = [.claw, .bite, .bullet, .crush]
}

/// Something thrown or cast that has not landed yet.
struct Flight: Codable { let due: Double, art: String, by: BodyID; var target: BodyID?; let at: SIMD2<Float> }

extension GiftsDomain {
    func skill(_ id: BodyID, _ r: Realm) -> Float { let x = r.stats(id); return 0.08 + x[.warfare] * 0.01 + x[.wits] * 0.005 + Float(r.souls[id]?.level ?? 1) * 0.01 }
    /// Fresh enough for one more trick; then it costs breath.
    func canMove(_ id: BodyID, _ r: Realm) -> Bool { guard let s = r.souls[id], s.puff > 0.12, !s.isEgg, ["winded", "stunned", "frozen", "asleep", "carried"].allSatisfy({ s.statuses[$0] == nil }) else { return false }; return r.stats(id)[.pace] > 0.6 && !s.traits.contains("slow") }
    func did(_ move: String, _ id: BodyID, _ foe: BodyID?, at p: SIMD2<Float>?, _ r: Realm) { r.note("move." + move); r.counts["moves", default: 0] += 1; let cost = 12 / max(20, r.stats(id)[.puff]), puff = r.souls[id]!.puff; r.souls[id]!.puff = max(0, puff - cost); for t in Lore.find(.move, move)?.ending ?? [] { if case .tell(.blast) = t { continue }; if case .ground = t { continue }; r.act(t, Moment(me: id, other: foe, at: p ?? r.place(id), key: "move." + move)) } }
    func apart(_ id: BodyID, _ foe: BodyID, _ r: Realm) -> SIMD2<Float> { guard let a = r.place(id), let b = r.place(foe), simd_distance(a, b) > 0.01 else { return [0, 1] }; return simd_normalize(a - b) }

    /// The way out of a blow, if he has one: which move, or nil.
    func evades(_ id: BodyID, _ cause: Wound, from foe: BodyID, _ r: Realm) -> String? { guard Moves.hostileBlows.contains(cause), canMove(id, r), let arts = r.build(id)?.arts, !arts.isEmpty else { return nil }; let chance = skill(id, r) + 0.1
        if cause == .bullet, arts.contains("deflect"), r.dice.roll() < chance { _ = toss(.arrow, "deflect", id, foe, r); return "deflect" }
        if arts.contains("block"), r.dice.roll() < chance { return "block" }
        if arts.contains("dodge"), r.dice.roll() < chance { let w = apart(id, foe, r); r.people.launch(id, SIMD3(-w.y, w.x, 0.6) * 1.6); return "dodge" }
        return nil }
    /// Every blow struck in the realm passes here first: the victim may be elsewhere by then, and the striker may have hit very well.
    func met(_ id: BodyID, _ amount: Float, _ cause: Wound, by foe: BodyID, _ r: Realm) -> Float { guard amount > 0, id != foe, Moves.hostileBlows.contains(cause), r.isAlive(foe) else { return amount }; judged[id] = r.time
        let a = r.stats(foe); if r.dice.roll() > a[.accuracy] { return 0 }
        if let m = evades(id, cause, from: foe, r) { did(m, id, foe, at: nil, r); if !wasAccident(id, by: foe, r) { engage(id, foe, r) }; return 0 }
        guard r.dice.roll() < a[.critical] else { return amount }; r.counts["critical", default: 0] += 1; return amount * max(1, a[.criticalHit]) }
    /// Blows the crowd strikes by itself are only heard of afterwards. Then the move undoes the harm.
    func react(_ t: Tiding, _ r: Realm) { guard let id = t.who, let foe = t.other, r.isAlive(id), r.isAlive(foe), id != foe, let c = t.cause, Moves.hostileBlows.contains(c) else { return }; if !wasAccident(id, by: foe, r) { engage(id, foe, r); engage(foe, id, r) }
        if r.time - (judged[id] ?? -9) < Realm.duration(0.2) { return }; if t.amount > 0, let m = evades(id, c, from: foe, r) { r.people.heal(id, t.amount); did(m, id, foe, at: nil, r) } }
    func engage(_ id: BodyID, _ foe: BodyID, _ r: Realm) { if isTooHot(foe, for: id, r) { return }; if !r.has(status: "fighting", id) { r.afflict(id, "fighting", for: 6) }; fights[id] = (foe, r.time + 5) }

    /// A shot meant for somebody else, a moment ago.
    func wasAccident(_ id: BodyID, by foe: BodyID, _ r: Realm) -> Bool { slips[id].map { $0.by == foe && r.time - $0.at < 1 } ?? false }
    func areFighting(_ a: BodyID, _ b: BodyID, _ r: Realm) -> Bool { [(a, b), (b, a)].contains { x, y in fights[x].map { $0.foe == y && $0.until > r.time } ?? false } }
    /// Goes for him. Between neighbours with the hands: the bow stays on the shoulder, and with it whoever stands behind stays alive. It comes down again when the quarrel is over, or when it is no longer one.
    func goFor(_ foe: BodyID, _ id: BodyID, _ r: Realm) {
        let isPetty = isQuarrel(id, foe, r); if isPetty != (fists[id] != nil) { r.renew(id) }
        fists[id] = isPetty ? r.time + 3 : nil; _ = r.stats(id); r.people.order(id, .attack(foe)) }
    private func unclench(_ id: BodyID, _ r: Realm) { if fists.removeValue(forKey: id) != nil { r.renew(id) } }

    /// Neither is cruel, and the hatred is not complete. The blows of the quarrel itself do not make it so: it takes a wrong, or a war.
    func isMild(_ id: BodyID, _ foe: BodyID, _ r: Realm) -> Bool { guard !r.has(id, tag: .cruel), !r.has(foe, tag: .cruel), let a = r.souls[id], let b = r.souls[foe] else { return false }
        let blows: Float = r.isAtWar(a[.kingdom], b[.kingdom]) ? 0 : (a.bruises?[foe] ?? 0); return r.regard(id, foe) + blows > -0.95 }
    /// Words and fists between people, not a fight for life: no war, nobody out of his mind, nobody out to eat the other.
    func isQuarrel(_ id: BodyID, _ foe: BodyID, _ r: Realm) -> Bool { guard let a = r.souls[id], let b = r.souls[foe], !r.isAtWar(a[.kingdom], b[.kingdom]), !["body.desperate", "body.sip"].contains(b.urge) else { return false }
        return [id, foe].allSatisfy { r.has($0, tag: .person) && !r.has($0, tag: .monster) && !r.has($0, tag: .undead) && !r.has(status: "mad", $0) && !r.has(status: "raging", $0) } && isMild(id, foe, r) }
    func isBeaten(_ foe: BodyID, by id: BodyID, _ r: Realm) -> Bool { (r.people.being(foe)?.health ?? 0) < 0.45 && isQuarrel(id, foe, r) }
    /// He has made his point, and what the blows alone had stirred up in him is spent.
    func settle(_ id: BodyID, _ foe: BodyID, _ r: Realm) { fights[id] = nil; unclench(id, r); if let sore = r.souls[id]?.bruises?[foe] { r.feel(id, for: foe, sore) }; r.cure(id, "fighting"); r.cure(id, "angry"); r.people.order(id, .stay); if fights[foe]?.foe == id { fights[foe] = nil; r.cure(foe, "fighting") } }

    /// While two are at each other, each looks for an opening three times a second. The hitting itself is the crowd's.
    func brawl(_ r: Realm) { guard r.frames % 10 == 0 else { return }; if !fists.isEmpty { for (id, until) in fists where until < r.time { unclench(id, r) } }; for id in fights.keys.sorted() { guard let (foe, until) = fights[id], until > r.time, r.isAlive(id), r.isAlive(foe), r.souls[id]?.isConfined != true, r.souls[foe]?.isConfined != true, let p = r.place(id), let q = r.place(foe), !isBeaten(foe, by: id, r) else { fights[id] = nil; continue }
        if (r.souls[id]?.statuses["fighting"] ?? 0) < r.time + 1 { r.afflict(id, "fighting", for: 2) }; let d = simd_distance(p, q); guard d < 10, let arts = r.build(id)?.arts, !arts.isEmpty else { continue }
        if r.dice.roll() < 0.12, castInAnger(id, foe, d, arts, r) { continue }
        guard canMove(id, r), r.dice.roll() < skill(id, r) * 1.5 else { continue }; let w = apart(id, foe, r); let onSnow = r.land.index(p).map { r.snowy($0) } ?? false
        let open = arts.filter { switch $0 { case "dash": d > 1.6 && d < 6; case "leap": d > 1.2 && d < 4; case "backstep": d < 1.2 && (r.people.being(id)?.health ?? 1) < 0.6; case "throwbomb": d > 3.5 && d < 8 && !isQuarrel(id, foe, r); case "throwtorch": d > 2 && d < 6 && !isQuarrel(id, foe, r); case "throwstone": d > 1.5 && d < 7; case "throwsnow": onSnow && d > 1.5 && d < 7; default: false } }
        guard let m = r.dice.pick(open) else { continue }
        switch m { case "dash": r.people.launch(id, SIMD3(-w * min(5, d * 1.6), 0.8)); case "leap": r.people.launch(id, SIMD3(-w * d * 1.1, 3)); land("leap", id, foe, q, 0.6, r); case "backstep": r.people.launch(id, SIMD3(w * 3, 0.8))
            default: let shot: Shot = switch m { case "throwbomb": .bomb; case "throwtorch": .fireball; case "throwstone": .stone; default: .snowball }
                guard toss(shot, m, id, foe, r) else { continue } }
        did(m, id, nil, at: p, r) } }
    func toss(_ shot: Shot, _ art: String, _ id: BodyID, _ target: BodyID, _ r: Realm) -> Bool {
        r.send(shot, by: id, at: target, radius: shot == .bomb ? 2 : 0, effect: .art(art))
    }
    func land(_ art: String, _ id: BodyID, _ target: BodyID?, _ at: SIMD2<Float>, _ after: Double, _ r: Realm) { flying.append(Flight(due: r.time + Realm.duration(after), art: art, by: id, target: target, at: at)) }
    func arrivals(_ r: Realm) { guard !flying.isEmpty else { return }; let due = flying.filter { $0.due <= r.time }; guard !due.isEmpty else { return }; flying.removeAll { $0.due <= r.time }
        for f in due { let hit = f.target.flatMap { t in r.isAlive(t) && r.place(t).map { simd_distance($0, f.at) < 1.4 } == true ? t : nil }; arrive(f, hit, r) } }
    func arrive(_ f: Flight, _ hit: BodyID?, _ r: Realm) { let strength = r.stats(f.by)[.damage]
            switch f.art { case "throwbomb": r.tell(Tiding(.blast, nil, by: f.by, at: f.at, amount: 25, radius: 1.5, word: "parcel", subject: f.target.map(Subject.being)))
                case "throwtorch": if let i = r.land.index(f.at) { r.land.edit(i) { $0.fire = max($0.fire, 130) } }; if let hit { r.afflict(hit, "burning", for: 5); r.harm(hit, 4, .burn, by: f.by) }
                case "throwstone": if let hit { r.afflict(hit, "startled", for: 1); r.harm(hit, 5 + strength * 0.2, .bullet, by: f.by) }; case "deflect": if let hit { r.harm(hit, strength * 0.6, .bullet, by: f.by) }
                case "leap": if let hit { r.harm(hit, strength * 0.8, .crush, by: f.by); r.afflict(hit, "stunned", for: 1) }; case "throwsnow": if let hit { r.harm(hit, 1, .frost, by: f.by); r.afflict(hit, "slowed", for: 3); r.souls[hit]?[.warmth] -= 0.1 }
                default: strike(f.art, f.by, hit ?? (Spells.all[f.art]?.isHostile == true ? nil : f.target), f.at, r) } }

    /// Somebody to be angry at: whoever hurt him, or the nearest he cannot stand. The raging take any stranger but know their own, and only the raving take anybody: nobody else lays hands on a child. No beast that he and the neighbours together are no match for.
    func enemy(_ id: BodyID, _ r: Realm) -> BodyID? { let body = r.part(BodyDomain.self); if let f = fights[id]?.foe, r.isAlive(f), body.takesOn(id, f, r) { return f }; guard let p = r.place(id) else { return nil }; let isMad = r.has(status: "mad", id), isRaging = r.has(status: "raging", id) || r.has(status: "tantrum", id), isPerson = r.has(id, tag: .person), v = r.souls[id]?[.village] ?? 0; var best: (BodyID, Float)?
        func isOwn(_ o: BodyID) -> Bool { isPerson && (v != 0 && r.souls[o]?[.village] == v || BodyDomain.isKin(id, o, r)) }
        func isChild(_ o: BodyID) -> Bool { isPerson && r.souls[o]?.isGrown == false && r.has(o, tag: .person) }
        r.people.near(p, 3 + r.stats(id)[.sight] * 0.6) { b in guard b.id != id, !b.isDead, !b.isIndoors, r.isAlive(b.id), !r.has(status: "invisible", b.id) else { return true }; let d = simd_distance(SIMD2(b.place.x, b.place.y), p); if d < best?.1 ?? .infinity, isMad || !isChild(b.id) && (isRaging && !isOwn(b.id) || r.regard(id, b.id) < -0.2 && !isTooHot(b.id, for: id, r) && !isBeaten(b.id, by: id, r) && body.takesOn(id, b.id, r)) { best = (b.id, d) }; return true }
        return best?.0 }
}
