import Foundation
import simd
import VoxelEngine
import WorldSim

// The god's own hands on somebody: becoming them, sending them, carrying them about, flicking them.

extension Value { /// One thing chosen, however the window sent it; and several.
    var pick: String? { switch self { case let .text(x): x; case let .list(x): x.first; case let .cell(_, x): x; default: nil } }
    var picks: [String]? { switch self { case let .list(x): x; case let .text(x): x.isEmpty ? [] : [x]; case let .cell(_, x): [x]; default: nil } } }

extension HandDomain {
    /// What somebody was told to do, until when of `Realm.time`.
    struct Task: Codable { enum Kind: String, Codable { case walk, attack, follow, court, befriend, home }
        var kind: Kind, goal = SIMD2<Float>.zero, other: BodyID? = nil, until: Double }
    static let urgesOfHand: [Urge] = [
        Urge("hand.heed", "Following a sudden conviction", "Something nice is over there. It is quite sure.", .now, rest: 0, if: [.status("ordered")]),
        Urge("hand.tag", "Tagging along", "That one talked so well that it has to see how it ends.", .pressing, rest: 1, if: [.status("follower")])]
    static let entriesOfUrges: [Entry] = [
        Entry(.urge, "hand.heed", "Following a sudden conviction", "Something nice is over there. It is quite sure.") { $0.affectedBy = ["status.ordered", "status.possessed"]; $0.affects = ["status.ordered", "status.newcomer"] },
        Entry(.urge, "hand.tag", "Tagging along", "It has to see how this ends.") { $0.affectedBy = ["status.follower", "trait.strongminded"]; $0.affects = ["status.follower", "status.ordered"] }]

    func tell(_ ids: [BodyID], _ t: Task, _ r: Realm) { for id in ids where r.isAlive(id) && !r.driven.contains(id) { r.heed(.being(id)); let old = tasks[id]; r.onUndo { [weak self] r in self?.tasks[id] = old; r.people.order(id, nil) }; if let urge = r.souls[id]?.urge, !urge.isEmpty { r.souls[id]!.rests[urge] = r.time + 1 }; r.souls[id]!.urge = ""; r.souls[id]!.rests["hand.heed"] = nil; tasks[id] = t; r.afflict(id, "ordered", for: t.until - r.time) } }
    /// A loop, or one, sent to where the god points: over there, at somebody's throat, or after a friend.
    func send(_ s: Stroke, _ r: Realm) -> String? { let ids = s.chosen.filter(r.isAlive); guard !ids.isEmpty else { return "Choose somebody first." }
        if case let .being(o)? = s.hit, !ids.contains(o), r.isAlive(o) { let foes = ids.filter { r.regard($0, o) < -0.2 }, friends = ids.filter { r.regard($0, o) >= -0.2 }
            tell(foes, Task(kind: .attack, other: o, until: r.time + 90), r); tell(friends, Task(kind: .follow, other: o, until: r.time + 120), r)
            return foes.isEmpty ? "They follow \(name(o, r))." : friends.isEmpty ? "They go for \(name(o, r))." : "\(foes.count) attack \(name(o, r)), \(friends.count) only follow." }
        // Side by side, not all on one spot.
        let side = max(1, Int(Double(ids.count).squareRoot().rounded(.up))); for (n, id) in ids.enumerated() { let o = SIMD2(Float(n % side), Float(n / side)) - Float(side - 1) / 2; tell([id], Task(kind: .walk, goal: s.at + o * 0.7, until: r.time + 90), r); r.cheer(id, -0.03, "I had to go somewhere and forgot why.") }
        return ids.count == 1 ? "\(name(ids[0], r)) sets off." : "\(ids.count) set off." }

    public func pursue(_ urge: UrgeID, _ id: BodyID, _ r: Realm) -> Pursuit { guard let p = r.place(id), var t = tasks[id] else { r.cure(id, urge == "hand.heed" ? "ordered" : "follower"); return .failed }
        func over(_ p: Pursuit) -> Pursuit { tasks[id] = nil; r.cure(id, "ordered"); r.cure(id, "follower"); r.people.order(id, nil); return p }
        guard t.until > r.time else { return over(.done) }
        if t.kind == .walk || t.kind == .home { if simd_distance(p, t.goal) < 0.7 { return over(.done) }; guard let q = r.people.footing(near: t.goal) else { return over(.failed) }; if simd_distance(SIMD2(q.x, q.y), p) < 0.7 { return over(.done) }; r.people.order(id, .go(q, run: t.kind == .walk)); return .going }
        guard let o = t.other, r.isAlive(o), let q = r.place(o) else { return over(t.kind == .attack ? .done : .failed) }; let d = simd_distance(p, q)
        switch t.kind {
        case .attack: r.people.order(id, .attack(o)); if d < 1.3 * max(1, r.stats(id)[.reach]), r.time - (blows[id] ?? -9) > Realm.duration(0.9) / Double(max(0.2, r.stats(id)[.haste])) { blows[id] = r.time; r.harm(o, r.stats(id)[.damage], .claw, by: id) }
        case .follow: if d > 1.6 { r.people.order(id, .follow(o)) } else { r.people.order(id, .stay) }
        case .court, .befriend: if d > 1.1 { r.people.order(id, .follow(o)) } else { if t.kind == .court { r.fallInLove(id, o) } else { r.befriend(id, o) }; tasks[o] = nil; r.cure(o, "ordered"); return over(.done) }
        default: break }
        t.goal = q; tasks[id] = t; return .going }

    // MARK: Becoming somebody
    func possess(_ ids: [BodyID], _ r: Realm) -> String? { leave(r); var taken: [BodyID] = [], stubborn: [BodyID] = []
        for id in ids where r.isAlive(id) { if r.has(id, "strongminded") || r.stats(id)[.will] >= 10 { stubborn.append(id) } else { taken.append(id) } }
        for id in stubborn { r.cheer(id, -0.05, "Somebody tried to drive me. I gave them a parking ticket.") }
        guard !taken.isEmpty else { return stubborn.isEmpty ? "Nobody is there to become." : "\(name(stubborn[0], r)) is too stubborn and hands you a parking ticket." }
        for id in taken { r.heed(.being(id)); tasks[id] = nil; r.souls[id]!.urge = ""; r.souls[id]!.task = "under your hand"; r.cure(id, "asleep"); r.people.order(id, .steer(.zero)); r.afflict(id, "possessed", for: 0) }
        r.driven = taken; r.drive = Drive(); r.onUndo { [weak self] r in self?.leave(r) }; r.tell(Tiding(.possessed, taken[0], at: r.place(taken[0]))); return taken.count == 1 ? "You are \(name(taken[0], r)) now." : "You are \(taken.count) people now." }
    /// It has its own mind again, and a gap in its memory.
    func leave(_ r: Realm) { let was = r.driven; r.driven = []; r.drive = Drive(); for id in was where r.souls[id] != nil { r.cure(id, "possessed"); r.people.order(id, nil); r.souls[id]!.task = ""; guard r.isAlive(id) else { continue }
        r.afflict(id, "confused", for: 5); r.cheer(id, -0.1, "I was not myself just now. What year is it?"); r.remember(id, Memory(event: .possessed, other: nil, name: "", year: r.years, weight: 0.9)) } }
    func steer(_ r: Realm) { guard !r.driven.isEmpty else { return }; for id in r.driven where !r.isAlive(id) { r.cure(id, "possessed"); r.souls[id]?.task = "" }; r.driven.removeAll { !r.isAlive($0) }; let d = r.drive; if d.deeds.contains(.leave) { leave(r); return }
        for id in r.driven { let l = simd_length(d.walk); r.people.order(id, .steer(l > 0 ? d.walk / max(1, l) * 2 * r.stats(id)[.pace] : .zero)); for x in d.deeds { act(x, id, r) } } }
    private func ready(_ id: BodyID, _ wait: Double, _ r: Realm) -> Bool { guard r.time - (blows[id] ?? -9) >= Realm.duration(wait) else { return false }; blows[id] = r.time; return true }
    func shot(of id: BodyID, _ r: Realm) -> Shot { var t = Tuning(); for p in r.parts { p.dress(id, &t, r) }; return r.people.being(id).flatMap { t.weapon(for: $0.kind) } ?? .stone }
    private func act(_ x: Drive.Deed, _ id: BodyID, _ r: Realm) {
        if x == .strike || x == .shoot || x == .shout, let kind = r.souls[id]?.species, LifeDomain.giants.contains(kind) { return }
        guard let me = r.people.being(id), let p = r.place(id) else { return }; let st = r.stats(id), to = r.drive.aim - p, l = simd_length(to), walk = simd_length(r.drive.walk) > 0.01 ? simd_normalize(r.drive.walk) : l > 0.01 ? to / l : SIMD2(1, 0), way = l > 0.01 ? to / l : walk
        func others(_ reach: Float) -> [Being] { var a: [Being] = []; r.people.near(p, reach) { if $0.id != id, r.isAlive($0.id) { a.append($0) }; return a.count < 24 }; return a.sorted { (simd_distance_squared(SIMD2($0.place.x, $0.place.y), p), $0.id) < (simd_distance_squared(SIMD2($1.place.x, $1.place.y), p), $1.id) } }
        switch x {
        case .strike: guard ready(id, 0.5 / Double(max(0.2, st[.haste])), r) else { return }; let reach = 1.3 * max(1, st[.reach]) * (r.build(id)?.stature ?? 1)
            // Whoever stands before it, not behind its back.
            let hit = others(reach).filter { b in let d = SIMD2(b.place.x, b.place.y) - p, n = simd_length(d); return n < 0.3 || simd_dot(d / n, way) > 0.3 }.prefix(max(1, Int(st[.targets])))
            for b in hit { let hard: Float = r.dice.roll() < st[.critical] ? st[.criticalHit] : 1; r.harm(b.id, st[.damage] * hard, .claw, by: id, push: SIMD3(way * (1 + st[.push]), 0.6)); if r.isAlive(b.id) { r.afflict(b.id, "stunned", for: 1) } }
            if hit.isEmpty { let q = p + way * reach * 0.8; r.people.order(id, .strike(SIMD3(q, me.place.z))); if let s = r.structures.values.filter({ all(q .>= $0.low - 0.3) && all(q .<= $0.high + 0.3) && $0.health > 0 }).min(by: { $0.id < $1.id }) { r.batter(s.id, st[.damage] / 400, by: id) } }
        case .shoot: guard ready(id, 0.7, r) else { return }
            let far = min(max(l, 2), st[.sight] * 1.5), body = r.shotRoom(me), base = me.place.z + body.offset
            r.people.shoot(shot(of: id, r), from: SIMD3(p + way * 0.4, base + 0.78 * body.height), to: SIMD3(p + way * far, base + 0.55 * body.height), by: id, harm: st[.damage] * 0.8 / 100)
        case .jump: guard me.place.z < 0.6 || me.velocity.z == 0 else { return }; r.people.launch(id, SIMD3(r.drive.walk * 2, 4))
        case .dash: guard (r.souls[id]?.puff ?? 0) > 0.15 else { return }; r.souls[id]!.puff -= 0.15; r.people.launch(id, SIMD3(walk * 7, 0.8))
        case .back: guard (r.souls[id]?.puff ?? 0) > 0.1 else { return }; r.souls[id]!.puff -= 0.1; r.people.launch(id, SIMD3(way * -5, 0.8))
        case .talk: var n = 0; for b in others(4) where n < 6 && r.regard(b.id, id) > -0.3 && !r.has(b.id, "strongminded") && !r.driven.contains(b.id) { n += 1; tasks[b.id] = Task(kind: .follow, other: id, until: r.time + 120); r.afflict(b.id, "follower", for: 120)
                for k in [GroupKind.culture, .language, .religion] { let g = r.souls[id]![k]; if g != 0, r.souls[b.id]![k] != g, r.dice.roll() < 0.5 { r.join(b.id, k, g); r.tell(Tiding(.converted, b.id, by: id, at: p, subject: .group(g))) } }; r.tell(Tiding(.talked, b.id, by: id, at: p)) }
        case .take: if let i = r.items.values.filter({ if case let .ground(t) = $0.holder { simd_distance(r.land.middle(t), p) < 1.6 } else { false } }).min(by: { $0.id < $1.id }) { r.give(i.id, to: id); return }
            guard let b = others(1.6).first(where: { (r.souls[$0.id]?.money ?? 0) + (r.souls[$0.id]?.loot ?? 0) > 0 || !(r.souls[$0.id]?.items.isEmpty ?? true) }) else { return }; let y = r.souls[b.id]!
            if y.money + y.loot > 0 { let m = (y.money + 1) / 2, k = y.loot; r.souls[b.id]!.money -= m; r.souls[b.id]!.loot = 0; r.souls[id]!.money += m + k } else if let s = Item.Slot.allCases.first(where: { y.items[$0] != nil }), r.items[y.items[s]!]?.isClingy == false { r.give(y.items[s]!, to: id) } else { return }
            r.feel(b.id, for: id, -0.4); r.cheer(b.id, -0.15, "\(name(id, r)) robbed me."); r.tell(Tiding(.stole, b.id, by: id, at: p))
        case .shout: for b in others(6) { r.feel(b.id, for: id, -0.05); r.cheer(b.id, r.has(b.id, tag: .child) ? 0.1 : -0.05, r.has(b.id, tag: .child) ? "I learned a new word." : "There is no need to shout."); if r.stats(b.id)[.will] < 5 { r.afflict(b.id, "afraid", for: 3) } }
        case .spell: guard let known = spells(of: id, r).first else { return }; let all = spells(of: id, r), n = all.firstIndex(of: chosenSpell) ?? 0; var s = Stroke("gifts.cast", at: r.drive.aim, from: .being(id), hit: others(max(2, l + 1)).first { simd_distance(SIMD2($0.place.x, $0.place.y), r.drive.aim) < 1.2 }.map { .being($0.id) }, value: .text(all.indices.contains(n) ? all[n] : known)); s.isLast = true; if let why = r.ask(s) { r.cheer(id, 0, why) }
        case .leave: break } }
    /// Those it learned, and those that something it is or wears knows.
    func spells(of id: BodyID, _ r: Realm) -> [String] { (r.build(id)?.arts ?? []).filter { Lore.find(.spell, $0) != nil } }

    // MARK: Crane magnet, rubber band, basket
    /// Those in the loop, the one under the pointer, or everybody under the brush.
    func meant(_ s: Stroke, _ r: Realm, isBrush: Bool = true) -> [BodyID] {
        if !s.chosen.isEmpty { return s.chosen.filter { r.souls[$0] != nil } }
        var ids = s.beings.filter { r.souls[$0] != nil }
        if (!isBrush || s.isFirst && s.isLast), !ids.isEmpty { return ids }
        let tiles = isBrush ? Set(r.land.under(s.at, s.brush)) : []
        let hit = ids.first
        r.people.near(s.at, isBrush ? Float(s.brush.radius + 1) * 1.42 : 0.9) { b in
            if b.id != hit, r.souls[b.id] != nil, !isBrush || r.land.index(SIMD2(b.place.x, b.place.y)).map(tiles.contains) == true { ids.append(b.id) }
            return isBrush || ids.isEmpty
        }
        return ids.sorted()
    }
    func magnet(_ s: Stroke, _ r: Realm) -> String? { if s.isFirst { letGo(r); for id in meant(s, r) where r.isAlive(id) && !basket.contains(id) { r.heed(.being(id)); guard let p = r.place(id) else { continue }; r.onUndo { [weak self] r in if self?.hung.removeValue(forKey: id) != nil { r.held.remove(id); r.people.order(id, nil) } }; hung[id] = simd_clamp(p - s.at, [-2, -2], [2, 2]) * 0.4; r.held.insert(id); r.people.order(id, .stay); r.afflict(id, "carried", for: 0) } }
        crane = s.at; dangle(r); if s.isLast { let n = hung.count; letGo(r); return n == 0 ? "Nobody to pick up here." : n == 1 ? "Put down." : "\(n) put down." }; return s.isFirst && !hung.isEmpty ? "\(hung.count) dangling." : nil }
    func dangle(_ r: Realm) { guard !hung.isEmpty else { return }; let z = r.people.footing(near: crane)?.z ?? 0; for id in hung.keys.sorted() { let o = hung[id]!, swing = Float(sin(r.seconds * 5 + Double(id.index))) * 0.12; r.people.place(id, at: SIMD3(crane + o + SIMD2(swing, 0), z + 2.4)) } }
    func letGo(_ r: Realm) { for id in hung.keys.sorted() { guard r.isAlive(id) else { r.held.remove(id); continue }; let p = crane + hung[id]!; put(id, at: p, r); r.cure(id, "carried"); r.cheer(id, -0.08, "Something large put me here."); r.tell(Tiding(.touched, id, at: p)) }; hung = [:] }
    /// Down on the ground wherever that is, even in the sea. A ship on dry land breaks its back.
    func put(_ id: BodyID, at p: SIMD2<Float>, _ r: Realm) { r.held.remove(id); let isSea = r.land.index(p).map { r.land[$0].soil.isSea } ?? false, q = isSea ? SIMD3(p, 0) : r.people.footing(near: p) ?? SIMD3(p, 0); r.people.place(id, at: q); r.people.order(id, nil); r.souls[id]?.urge = ""
        if !isSea, !r.isLaw("hand.unhurt"), let k = Lore.species[r.souls[id]?.species ?? ""], k.habitat == .water, r.has(id, tag: .machine) { r.harm(id, r.stats(id)[.health] * 0.6, .crush); r.tell(Tiding(.ruined, id, at: p, word: k.id)) } }
    func flick(_ s: Stroke, _ r: Realm) -> String? { guard s.isLast else { return nil }; let ids = meant(s, r, isBrush: false).filter(r.isAlive), l = simd_length(s.pull); guard l > 0.05 else { return ids.isEmpty ? "Pull somebody back and let go." : nil }; guard !ids.isEmpty else { return "Nobody to flick here." }
        let v = s.pull / l * min(16, l * 3); for id in ids { r.heed(.being(id)); if !r.isLaw("hand.unhurt") { r.harm(id, min(16, l * 3), .crush) }; guard r.isAlive(id) else { continue }; r.people.launch(id, SIMD3(v, 3 + min(6, l))); r.afflict(id, "flung", for: 2); r.cheer(id, -0.1, "I flew. I did not ask to.") }; return ids.count == 1 ? "Off goes \(name(ids[0], r))." : "\(ids.count) take to the air." }
    func pack(_ s: Stroke, _ r: Realm) -> String? { let ids = meant(s, r).filter { r.isAlive($0) && !basket.contains($0) }; for id in ids { r.heed(.being(id)); r.held.insert(id); basket.append(id); r.people.order(id, .stay); r.people.hide(id, true) }; if !ids.isEmpty { r.onUndo { [weak self] r in for id in ids { self?.basket.removeAll { $0 == id }; r.held.remove(id); r.people.hide(id, false); r.people.order(id, nil) } } }; return ids.isEmpty ? nil : "\(basket.count) in the basket." }
    /// One per stroke, or as many as the amount says.
    func unpack(_ s: Stroke, _ r: Realm) -> String? { basket.removeAll { !r.isAlive($0) }; guard !basket.isEmpty else { return "The basket is empty." }
        for p in s.unpacking(r.land, count: basket.count, seed: r.plan.seed) { let id = basket.removeFirst(); r.heed(.being(id)); r.onUndo { [weak self] r in guard r.isAlive(id), let self, !self.basket.contains(id) else { return }; self.basket.insert(id, at: 0); r.held.insert(id); r.people.order(id, .stay); r.people.hide(id, true) }; r.people.hide(id, false); put(id, at: p, r); r.cheer(id, -0.02, "It was dark, and it smelled of picnic.") }
        return basket.isEmpty ? "The basket is empty again." : "\(basket.count) still in the basket." }
}
