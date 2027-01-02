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
    struct Task: Codable { enum Kind: String, Codable { case walk, attack, follow, court, befriend, home
            /// Nobody told it to: what it does about something of yours, see `HandStory`.
            case kneel, hide, curse, offer
            /// On the way to where it will kneel and ask for something, see `Prayers`.
            case pray }
        var kind: Kind, goal = SIMD2<Float>.zero, other: BodyID? = nil, until: Double, deed: Int? = nil }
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

    /// Whom to tag along with when nobody was named: whoever is not itself just now, or else the nearest one it does not mind.
    private func company(_ id: BodyID, at p: SIMD2<Float>, _ r: Realm) -> Task? {
        guard let until = r.souls[id]?.statuses["follower"], until > r.time else { return nil }
        var all: [(far: Float, id: BodyID)] = []
        r.people.near(p, 4) { b in if b.id != id { all.append((simd_distance_squared(SIMD2(b.place.x, b.place.y), p), b.id)) }; return all.count < 24 }
        let fit = all.filter { r.isAlive($0.id) && r.has($0.id, tag: .person) && !r.has(status: "follower", $0.id) && !r.has(status: "asleep", $0.id) && r.regard(id, $0.id) > -0.3 }.sorted { ($0.far, $0.id) < ($1.far, $1.id) }
        guard let x = fit.first(where: { r.has(status: "possessed", $0.id) }) ?? fit.first else { return nil }
        return Task(kind: .follow, other: x.id, until: min(until, r.time + 120)) }

    public func pursue(_ urge: UrgeID, _ id: BodyID, _ r: Realm) -> Pursuit { guard let p = r.place(id), var t = tasks[id] ?? (urge == "hand.tag" ? company(id, at: p, r) : nil) else { r.cure(id, urge == "hand.heed" ? "ordered" : "follower"); return .failed }
        func over(_ p: Pursuit) -> Pursuit { tasks[id] = nil; r.cure(id, "ordered"); r.cure(id, "follower"); r.people.order(id, nil); if t.kind == .kneel { r.renew(id) }; return p }
        guard t.until > r.time, urge != "hand.tag" || r.has(status: "follower", id) else { return over(.done) }
        if let way = answer(t, id, at: p, r) { return way == .going ? .going : over(way) }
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
            guard let b = others(1.6).first(where: { (r.souls[$0.id]?.money ?? 0) + (r.souls[$0.id]?.loot ?? 0) > 0 || !(r.souls[$0.id]?.items.isEmpty ?? true) }) else { return }; let y = r.souls[b.id]!; var theft = Tiding(.stole, b.id, by: id, at: p); theft.was = r.build(b.id)?.tags
            if y.money + y.loot > 0 { let m = (y.money + 1) / 2, k = y.loot; r.souls[b.id]!.money -= m; r.souls[b.id]!.loot = 0; r.souls[id]!.money += m + k } else if let s = Item.Slot.allCases.first(where: { y.items[$0] != nil }), r.items[y.items[s]!]?.isClingy == false { r.give(y.items[s]!, to: id) } else { return }
            r.feel(b.id, for: id, -0.4); r.cheer(b.id, -0.15, "\(name(id, r)) robbed me."); r.tell(theft)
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
    enum Cargo: Codable {
        case body(BodyID), part(CrowdWorld.LoosePart), gear(Item), bones(Int)
        func reopened(_ r: Realm) -> Cargo? {
            switch self {
            case let .body(id): return r.reborn[id].map(Cargo.body)
            case let .part(x): return (r.people as? CrowdWorld)?.reopenPart(x).map(Cargo.part)
            default: return self
            }
        }
        func name(_ r: Realm) -> String {
            switch self { case let .body(id): r.say(id).capitalizedFirst; case .part: "A severed limb"; case let .gear(i): i.name; case .bones: "A pile of bones" }
        }
    }
    struct Load: Codable { var cargo: Cargo, offset: SIMD2<Float>, scale: Float? }
    struct Drop: Codable { var load: [Load], from: SIMD2<Float>, velocity: SIMD2<Float>, time: Double }
    struct Flight { var drop: Drop, lift: Realm.Before.Lift }
    static let height: Float = 2.4
    static let fallTime: Float = (height / 2.1).squareRoot()
    static func path(from p: SIMD2<Float>, velocity: SIMD2<Float>, elapsed: Float, land: Land) -> (SIMD2<Float>, Float) {
        let t = min(elapsed, fallTime)
        let high = land.origin + SIMD2(Float(land.width),Float(land.depth))
        return (simd_clamp(p + velocity * t, land.origin + 0.01, high - 0.01), elapsed >= fallTime ? 0 : height - 2.1 * t * t)
    }
    func loose(_ s: Stroke, _ r: Realm) -> [Cargo] {
        let single = s.power == "hand.lift", crowd = r.people as? CrowdWorld
        var out: [Cargo] = []
        func include(_ id: BodyID) {
            guard !r.held.contains(id) else { return }
            if r.souls[id] != nil, r.people.being(id)?.isIndoors == false { out.append(.body(id)) }
            else if let x = crowd?.loosePart(Int(id.index)), x.id == id, crowd?.isHeldPart(id) == false { out.append(.part(x)) }
        }
        if single || !s.chosen.isEmpty {
            for id in s.beings { include(id) }
            if case let .item(n)? = s.hit, let i = r.items[n], case .ground = i.holder { out.append(.gear(i)) }
            if case let .tile(i)? = s.hit, r.land[i].growth == .bones { out.append(.bones(i)) }
            return out
        }
        let tiles = Set(r.land.under(s.at, s.brush, salt: s.salt))
        func under(_ p: SIMD3<Float>) -> Bool { r.land.index([p.x,p.y]).map(tiles.contains) == true }
        var ids = Set(s.beings)
        r.people.near(s.at, Float(s.brush.radius + 1) * 1.42) { b in if under(b.place) { ids.insert(b.id) }; return true }
        for x in r.part(GoreDomain.self).remains where r.land.index(x.at).map(tiles.contains) == true { if let id = x.body { ids.insert(id) } }
        crowd?.parts { if under($0.place) { ids.insert($0.id) } }
        for id in ids.sorted() { include(id) }
        for n in r.items.keys.sorted() { if let i = r.items[n], case let .ground(t) = i.holder, tiles.contains(t) { out.append(.gear(i)) } }
        for i in tiles.sorted() where r.land[i].growth == .bones { out.append(.bones(i)) }
        return out
    }
    private func take(_ x: Cargo, packed: Bool, _ r: Realm) -> SIMD2<Float> {
        switch x {
        case let .body(id):
            let p = r.place(id)!
            r.heed(.being(id)); r.part(GoreDomain.self).lifted(id, r)
            r.held.insert(id); r.people.order(id, .stay)
            if packed { r.people.hide(id, true) } else if r.isAlive(id) { r.afflict(id, "carried", for: 0) }
            r.onUndo { r in r.held.remove(id); if packed { r.people.hide(id, false) }; r.people.order(id, nil) }
            return p
        case let .part(part):
            (r.people as? CrowdWorld)?.movePart(part.id, to: part.place, held: true, hidden: packed)
            r.onUndo { r in (r.people as? CrowdWorld)?.movePart(part.id, to: part.place, held: false) }
            return SIMD2(part.place.x,part.place.y)
        case let .gear(i):
            r.heed(.item(i.id)); r.items[i.id] = nil
            r.onUndo { r in
                if case let .being(id)? = r.items[i.id]?.holder, r.souls[id]?.items[i.slot] == i.id { r.souls[id]?.items[i.slot] = nil; r.renew(id) }
            }
            if case let .ground(t) = i.holder { return r.land.middle(t) }
            preconditionFailure("Only loose gear can be lifted")
        case let .bones(i):
            r.land.edit(i) { $0.growth = .none; $0.stage = 0 }; return r.land.middle(i)
        }
    }
    func magnet(_ s: Stroke, _ r: Realm) -> String? {
        if s.isFirst {
            letGo(.zero, r)
            let found = loose(s, r)
            guard !found.isEmpty else { return "Nothing loose here." }
            let token = Realm.Before.Lift(); lift = token; r.before?.lift = token
            r.onUndo { [weak self] _ in
                if self?.lift === token { self?.hung = []; self?.lift = nil }
                self?.falling.removeAll { $0.lift === token }
            }
            hung = found.map { x in
                switch x {
                case let .part(part): token.parts.append(part.id)
                case let .gear(item): token.gear.append(item.id)
                default: break
                }
                let shape: LooseShape?
                switch x {
                case let .gear(item): shape = r.part(GiftsDomain.self).loose.bounds[item.id]
                case let .bones(i): shape = r.part(GiftsDomain.self).loose.bones[i]
                default: shape = nil
                }
                let p = take(x, packed: false, r)
                let pivot = shape.map { SIMD2($0.at.x, $0.at.y) } ?? p
                return Load(cargo: x, offset: found.count == 1 ? .zero : pivot - s.at, scale: shape?.scale)
            }
        }
        guard !hung.isEmpty else { return nil }
        crane = s.at; pull = s.pull; dangle(r)
        if s.isLast { letGo(s.pull, r) }
        return nil
    }
    func airborne(_ load: [Load], over p: SIMD2<Float>, height: Float, swing: Float, _ r: Realm) {
        let z = r.people.footing(near: p)?.z ?? 0
        for x in load {
            let q = SIMD3(p + x.offset + SIMD2(swing,0), z + height)
            switch x.cargo {
            case let .body(id):
                if let crowd = r.people as? CrowdWorld { crowd.suspend(id, at: q) } else { r.people.place(id, at: q) }
            case let .part(part): (r.people as? CrowdWorld)?.movePart(part.id, to: q, held: true)
            default: break
            }
        }
    }
    func dangle(_ r: Realm) { airborne(hung, over: crane, height: Self.height, swing: Float(sin(r.seconds * 5)) * 0.12, r) }
    func letGo(_ velocity: SIMD2<Float>, _ r: Realm) {
        guard let lift else { return }
        falling.append(Flight(drop: Drop(load: hung, from: crane, velocity: velocity, time: r.seconds), lift: lift))
        hung = []; self.lift = nil
    }
    func flight(_ d: Drop, _ r: Realm) -> (SIMD2<Float>, Float) {
        Self.path(from: d.from, velocity: d.velocity, elapsed: Float(r.seconds - d.time), land: r.land)
    }
    func fall(_ r: Realm) {
        var k = 0
        while k < falling.count {
            let f = falling[k], d = f.drop, (p,h) = flight(d,r)
            if h > 0 { airborne(d.load, over: p, height: h, swing: 0, r); k += 1; continue }
            falling.remove(at: k)
            // Another edit may have been made while the load was falling.
            let stroke = Stroke("hand.lift", at: p)
            r.beforehand(stroke)
            r.before?.lift = f.lift
            // Picking up and setting down are one deed.
            if let deed = r.undone.last(where: { $0.lift === f.lift })?.deed { r.before?.deed = deed }
            let thrown = simd_length_squared(d.velocity) > 4
            for x in d.load { put(x.cargo, at: p + x.offset, thrown: thrown, r) }
            r.afterwards(stroke, landing: f.lift)
        }
    }
    func destination(_ x: Cargo, at point: SIMD2<Float>, _ r: Realm) -> SIMD3<Float> {
        let p = Self.path(from: point, velocity: .zero, elapsed: 0, land: r.land).0
        let i = r.land.index(p)!
        if case let .bones(origin) = x {
            let target = ([i] + r.land.under(p, Brush(radius: 1))).first { j in
                !r.land[j].isBuilt && [.none, .flower, .grass].contains(r.land[j].growth)
            } ?? origin
            return SIMD3(r.land.middle(target), Float(r.land[target].rise) / 4)
        }
        if case .gear = x { return SIMD3(r.land.middle(i), Float(r.land[i].rise) / 4) }
        return SIMD3(p, r.land[i].soil.isSea ? 0 : r.people.footing(near: p)?.z ?? 0)
    }
    func preview(_ x: Load, velocity: SIMD2<Float>, _ r: Realm) -> SIMD3<Float> {
        let p = Self.path(from: crane, velocity: velocity, elapsed: Self.fallTime, land: r.land).0
        let target = destination(x.cargo, at: p + x.offset, r)
        if case let .body(id) = x.cargo, let crowd = r.people as? CrowdWorld { return crowd.landing(id, at: target) ?? target }
        return target
    }
    func put(_ x: Cargo, at point: SIMD2<Float>, thrown: Bool, _ r: Realm) {
        let q = destination(x, at: point, r), i = r.land.index([q.x,q.y])!
        switch x {
        case let .part(part): (r.people as? CrowdWorld)?.movePart(part.id, to: q, held: false)
        case let .gear(item):
            r.items[item.id] = item; r.part(GiftsDomain.self).lay(item.id, .ground(i), r)
        case .bones:
            r.land.edit(i) { $0.growth = .bones; $0.stage = 0; $0.strain = $0.biome }
            r.before?.lift?.bones.append(i)
        case let .body(id):
            r.held.remove(id); guard r.souls[id] != nil else { return }
            r.heed(.being(id)); r.people.place(id, at: q); r.people.order(id, nil); r.cure(id, "carried")
            guard let p = r.place(id), let landed = r.land.index(p) else { return }
            let t = r.land[landed]
            if !r.isAlive(id) { r.part(GoreDomain.self).landed(id, at: p, r); return }
            r.souls[id]?.urge = ""; r.cheer(id, -0.08, "Something large put me here."); r.tell(Tiding(.touched, id, at: p))
            // An animal put down beside somebody is a present.
            if !thrown { _ = r.part(LifeDomain.self).present(id, r) }
            guard !t.soil.isSea, !r.isLaw("hand.unhurt") else { return }
            if r.souls[id]?.isEgg == true, thrown || t.growth.isOre || t.isBuilt { r.harm(id, r.stats(id)[.health] * 2, .crush) }
            else if let k = Lore.species[r.souls[id]?.species ?? ""], k.habitat == .water, r.has(id, tag: .machine) { r.harm(id, r.stats(id)[.health] * 0.6, .crush); r.tell(Tiding(.ruined, id, at: p, word: k.id)) }
        }
    }
    func flick(_ s: Stroke, _ r: Realm) -> String? { guard s.isLast else { return nil }; let ids = meant(s, r, isBrush: false).filter(r.isAlive), l = simd_length(s.pull); guard l > 0.05 else { return ids.isEmpty ? "Pull somebody back and let go." : nil }; guard !ids.isEmpty else { return "Nobody to flick here." }
        let v = s.pull / l * min(16, l * 3); for id in ids { r.heed(.being(id)); if !r.isLaw("hand.unhurt") { r.harm(id, min(16, l * 3), .crush) }; guard r.isAlive(id) else { continue }; r.people.launch(id, SIMD3(v, 3 + min(6, l))); r.afflict(id, "flung", for: 2); r.cheer(id, -0.1, "I flew. I did not ask to.") }; return ids.count == 1 ? "Off goes \(name(ids[0], r))." : "\(ids.count) take to the air." }
    func pack(_ s: Stroke, _ r: Realm) -> String? {
        let found = loose(s, r); guard !found.isEmpty else { return nil }
        for x in found { _ = take(x, packed: true, r); basket.append(x) }
        let n = found.count; r.onUndo { [weak self] _ in self?.basket.removeLast(n) }
        return "\(basket.count) in the basket."
    }
    func unpack(_ s: Stroke, _ r: Realm) -> String? {
        guard !basket.isEmpty else { return "The basket is empty." }
        for p in s.unpacking(r.land, count: basket.count, seed: r.plan.seed) {
            let x = basket.removeFirst()
            if case let .body(id) = x { r.heed(.being(id)); r.part(GoreDomain.self).lifted(id, r); r.people.hide(id, false) }
            put(x, at: p, thrown: false, r)
            r.onUndo { [weak self] r in
                self?.basket.insert(x, at: 0)
                switch x {
                case let .body(id): r.held.insert(id); r.people.order(id, .stay); r.people.hide(id, true)
                case let .part(part): (r.people as? CrowdWorld)?.movePart(part.id, to: part.place, held: true, hidden: true)
                case let .gear(i): r.items[i.id] = nil
                case .bones: break
                }
            }
            if case let .gear(i) = x { r.before?.items[i.id] = nil }
        }
        return basket.isEmpty ? "The basket is empty again." : "\(basket.count) still in the basket."
    }
}
