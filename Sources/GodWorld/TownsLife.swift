import Foundation
import simd
import VoxelEngine
import WorldSim

// What happens to a village by itself: its months, its plans, its homes, its fires.

extension Realm {
    // Capture this before a corpse or its attacker can be forgotten. The live
    // membership test is after removal; a later resettlement gets its own end.
    func lastResident(_ village: Ref, _ reason: @autoclosure () -> String) {
        guard village != 0, groups[village]?.ended == nil, members[village]?.contains(where: isAlive) != true else { return }
        heed(.group(village))
        groups[village]?.finalLoss = reason()
    }
    func finalLoss(_ victim: BodyID, _ killer: BodyID?, _ wound: Wound?) -> String {
        if let killer, killer != victim, let s = souls[killer] {
            return "\(s.called) killed its last resident"
        }
        switch wound {
        case .burn: return "its last resident died in a fire"
        case .hunger: return "its last resident starved"
        case .sickness: return "its last resident died of sickness"
        case .none: return "its last resident died"
        case let cause?: return "its last resident died " + GoreDomain.word(cause.rawValue)
        }
    }
}

extension TownsDomain {
    /// What keeps this village from being bigger or happier, in one line; nil: nothing worth mentioning.
    func lack(_ t: Town, _ r: Realm) -> String? { guard let g = r.groups[t.id] else { return nil }; let folk = people(t.id, r), adults = folk.filter { r.souls[$0]?.isGrown == true }.count, years = lasts(t.id, eaters(folk, r), r)
        guard let first = folk.first, let s = r.souls[first] else { return "People. All of them are gone" }
        if !sows(r), years < 1 { return r.hasSeasons ? "Light for the fields. What is sown now would hardly fill a hat by autumn" : "Light for the fields. Sown now, it would be ripe in four years" }
        if g.numbers["famine"] != nil { return folk.filter { r.souls[$0]?.job == "soldier" }.count * 3 > adults ? "Food. The hands that should bring it carry spears" : "Food. Everybody who can walk is looking for some" }
        let mouths = eaters(folk, r); if years < (hasHarvest(t, mouths, r) ? untilHarvest(t, r) * max(0, 1 - besides(t.id, mouths, r)) : 0.5) { return t.isReaping ? "Hands for the harvest. The shelves are bare and the wheat is ripe" : "Food. The store will not see the next harvest" }
        if r.part(GiftsDomain.self).isShut(t.id, r) { return "Health. The gate is shut until the coughing stops" }
        if t.beds < adults { if t.isFull { return "Room. There is no space left for another house" }
            if t.builds.contains(where: { r.structures[$0].map { $0.kind == "house" && $0.health > 0 && $0.done < 1 } ?? false }) { return "Beds. The next house is on its way up" }
            return pays(t.id, Blueprint.all["house"]!.tiers[0].cost, r) ? "Beds. Somebody sleeps by the fire" : "Wood. Without it there is no next house" }
        if t.beds == adults { return "A free bed. Without one nobody moves in" }
        if let kind = Lore.species[s.species], !r.hasRoom(for: kind) { return "New faces. There is nobody left in the world who could come" }
        return nil }

    // MARK: What is told
    func listen(_ r: Realm) { for t in r.tidings { switch t.event {
        case .ruined: if case let .structure(s)? = t.subject { fall(s, t.who, r) }
        case .blast: let reach = t.radius > 0 ? t.radius : 2, share = (t.amount > 0 ? t.amount : 60) / 400; guard let at = t.at else { continue }; let breaks: Float = t.force.contains(.ground) ? 1 : 0.3
            for s in all { guard let x = r.structures[s], isMine(x) || boats[s] != nil else { continue }; let d = max(0, simd_distance(x.middle, at) - (x.high.x - x.low.x) / 2); guard d < reach else { continue }; let near = 1 - d / reach
                if t.force.contains(.erase), near > 0.3 { clear(s, r); continue }; if t.force.contains(.fire) { ignite(s, t.other ?? t.who, r) }; r.batter(s, share * near * breaks, by: t.other ?? t.who) }
        case .struck: guard let at = t.at else { continue }; for s in all { if let x = r.structures[s], isMine(x) || boats[s] != nil, simd_distance(x.middle, at) < 1.6 { ignite(s, t.who, r); r.batter(s, 0.08, by: t.who) } }
        case .burnt:
            if let p = t.at {
                if case let .structure(s)? = t.subject, let x = r.structures[s], x.fire > 0, let town = towns[x.group] {
                    setAlarm(true, town, r)
                    warnBystanders(at: p, r)
                } else { alarm(at: p, r) }
            }
        case .hurt, .hunted:
            // A beast that has picked one of them out is seen before it bites.
            guard let victim = t.who, let attacker = t.other, let p = t.event == .hunted ? r.place(victim) : t.at, victim != attacker, t.event == .hurt || r.has(victim, tag: .person),
                  let v = r.souls[victim]?[.village], v != 0, r.isAlive(attacker), r.thinker != nil,
                  r.has(attacker, tag: .monster) || !r.has(attacker, tag: .person) && r.souls[attacker]?[.village] != v || t.cause == .drained || r.souls[attacker]?.urge == "body.desperate" else { continue }
            let body = r.part(BodyDomain.self)
            body.callIn(near: p, from: attacker, of: v, r)
            // A wolf at the fire is everybody's wolf, and the scream wakes those who sleep out there. A child's is heard across the village.
            let isSmall = r.souls[victim]?.isGrown == false && r.has(victim, tag: .person)
            let near = r.around(p, isSmall ? BodyDomain.cry - 2 : 5).map(\.id).filter { id in
                guard id != victim, id != attacker, let s = r.souls[id], s[.village] == v,
                      r.isAlive(id), !r.driven.contains(id), !r.held.contains(id), !s.hushed.contains("body.hitback") else { return false }
                return s.statuses["asleep"] != nil || Lore.urge[s.urge]?.layer != .now
            }
            guard !near.isEmpty else { continue }
            // What nobody would take on alone, several do, if together they are a match for it.
            let all = near.reduce(body.force(victim, r)) { $0 + body.force($1, r) }, isEnough = !r.has(attacker, tag: .person) && body.isMatch(all, for: attacker, r)
            for id in near {
                guard body.dares(id, attacker, r) || isEnough && body.force(id, r) > 0 && !r.part(GiftsDomain.self).isTooHot(attacker, for: id, r) else { continue }
                if r.souls[id]?.statuses["asleep"] != nil { r.cure(id, "asleep") }
                leave(id, r)
                body.more[id, default: BodyDomain.More()].foe = attacker
                body.more[id]!.foeUntil = r.time + 12
                r.souls[id]!.urge = "body.hitback"; r.souls[id]!.task = "Defending a neighbour"
                r.cheer(id, -0.05, "Someone attacked my neighbour!")
            }
        case .died: if let id = t.who { loads[id] = nil; tended[id] = nil; origin[id] = nil; asked[id] = nil; if let i = inside.removeValue(forKey: id) { occupants[i.thing]?.remove(id) }; for j in [doing[id], paused[id]] { if let j, taken[j.tile] == id { taken[j.tile] = nil } }; doing[id] = nil; paused[id] = nil }
        case .left: if let id = t.who, case let .group(v)? = t.subject, r.groups[v]?.kind == .village, r.souls[id]?[.village] == 0 { origin[id] = v }
        default: break } } }

    // MARK: Indoors
    func enter(_ id: BodyID, _ s: Ref, _ urge: UrgeID, _ r: Realm) { if let was = inside[id] { occupants[was.thing]?.remove(id) }; inside[id] = (s, urge); occupants[s, default: []].insert(id); r.people.hide(id, true); r.people.order(id, .stay) }
    func leave(_ id: BodyID, _ r: Realm) { guard let i = inside.removeValue(forKey: id) else { return }; occupants[i.thing]?.remove(id); if r.structures[i.thing] != nil { if let q = r.people.footing(near: door(i.thing, r)) { r.people.place(id, at: q) } }; r.people.hide(id, false) }
    /// Fast asleep behind a door, or at work there because it could not wait. Sleep takes the wish to go to bed out of the mind, but nobody is carried out into the street for it.
    private func isAbed(_ id: BodyID, _ r: Realm) -> Bool { guard let s = r.souls[id] else { return false }; return (s.statuses["asleep"] ?? 0) > r.time || s.urge == "towns.needed" && inside[id]?.urge == "towns." + s.job }
    /// Whoever was called away lets go of the tile, the boat and the bed.
    func tidy(_ r: Realm) { for id in inside.keys.sorted() where r.structures[inside[id]!.thing] == nil || r.souls[id]?.urge != inside[id]!.urge && !isAbed(id, r) { if doing[id]?.phase == 1, doing[id]!.urge == inside[id]!.urge { doing[id]!.phase = 0 }; leave(id, r) }
        // Work waits for whoever only stopped to talk, to eat or to grieve; anything else is forgotten.
        for id in doing.keys where r.time - doing[id]!.seen > (Self.trades.contains(doing[id]!.urge) ? 30 : 3) { let d = doing.removeValue(forKey: id)!; if taken[d.tile] == id { taken[d.tile] = nil } }
        for id in paused.keys where r.time - paused[id]!.seen > 30 { let d = paused.removeValue(forKey: id)!; if taken[d.tile] == id { taken[d.tile] = nil } }
        let night = r.isNight; for s in all { guard let x = r.structures[s], x.kind == "house" || x.kind == "hall", x.done >= 1 else { continue }; let lit = night && Dice.hash(UInt64(s), UInt64(r.time / 40)) % 8 != 0 && x.residents.contains { r.isAlive($0) && !r.has($0, tag: .undead) }; if lit != x.isAwake { r.structures[s]!.isAwake = lit } } }
    /// What a building does to those in it and beside it.
    func visit(_ s: Ref, _ r: Realm) { guard let x = r.structures[s], x.health > 0, x.done >= 1, x.fire == 0, isMine(x), let e = Lore.find(.building, x.kind), !e.rules.isEmpty else { return }
        for id in occupants[s]?.sorted() ?? [] { serve(id, e, x, isIn: true, r) }; let reach = (x.high.x - x.low.x) / 2 + (x.kind == "tower" ? 6 : 1.8); for id in near(x.middle, reach, r) where inside[id] == nil { serve(id, e, x, isIn: false, r) } }
    private func serve(_ id: BodyID, _ e: Entry, _ x: Structure, isIn: Bool, _ r: Realm) { let wasWell = x.kind == "well" && !r.has(status: "sick", id), m = Moment(me: id, other: nil, at: x.middle, key: e.key); for rule in e.rules where rule.when == .always { if isIn { let rest = rule.ifs.filter { if case .indoors = $0 { false } else { true } }; var q = rule; q.ifs = rest; r.follow(q, m) } else { r.follow(rule, m) } }
        if wasWell, r.has(status: "sick", id), let i = r.land.index(x.middle) { r.part(GiftsDomain.self).blame(id, i, r) } }

    // MARK: Calendar ticks
    func tick(_ t: Town, _ r: Realm) { let v = t.id; guard r.groups[v]?.ended == nil, r.groups[v] != nil else { return }; t.beat += 1; if r.members[v]?.contains(where: r.isAlive) != true { fade(t, r); return }
        burn(t, r); watch(t, r); if t.beat % 4 == 0 { survey(t, r) }; if t.beat % 6 == 0 { grow(t, r) }; turn(t, r); if t.beat % 5 == 0 { month(t, r) } }
    /// An empty village: the land goes tile by tile, then the name.
    private func fade(_ t: Town, _ r: Realm) { guard t.beat % 5 == 0 else { return }; for i in t.zone.sorted(by: { a, b in let m = r.groups[t.id]!.middle; return (simd_distance_squared(r.land.middle(a), m), a) > (simd_distance_squared(r.land.middle(b), m), b) }).prefix(max(8, t.zone.count / 20)) { r.land.owner[i] = 0 }
        for s in t.builds { decay(s, r) }
        if t.zone.count <= 8 {
            let g = r.groups[t.id]!
            for s in t.builds + t.boats { r.structures[s]?.numbers["of"] = Double(t.id); r.structures[s]?.group = 0 }
            let story = g.finalLoss.map { "\(g.name) vanished after \($0)." } ?? "\(g.name) stands empty."
            r.record(story, at: g.middle, in: .places, of: .group(t.id))
            r.end(t.id); towns[t.id] = nil; order.removeAll { $0 == t.id }
        }
    }

    /// Once a month, for every wall nobody lives behind any more.
    func weather(_ r: Realm) { for s in wild { decay(s, r) } }
    /// Roofs go first, then the walls, then nettles and young trees stand where the house was. Wood takes some fifteen years, stone longer.
    private func decay(_ s: Ref, _ r: Realm) {
        guard let x = r.structures[s], isMine(x), x.fire == 0, !x.isFavourite, x.group != 0 || x.numbers["of"] != nil, !x.residents.contains(where: r.isAlive) else { return }
        let rot: Float = isBurnable(x) ? 1 : 0.5, green = max(0.3, min(2, r.age.climate.growth))
        guard x.health <= 0 else { if r.dice.roll() < 0.5 { r.batter(s, 0.02 * rot) }; return }
        let down = r.years - (x.numbers["fell"] ?? r.years), tiles = covers(x, r)
        if down > 1, r.dice.roll() < 0.08 * green {
            var rim: [Int] = []
            for i in tiles { r.land.around(i) { n in let g = r.land[n]; if !g.isBuilt, g.soil == .soil, g.cover == .none, g.growth == .none || g.growth == .grass { rim.append(n) } } }
            if let i = r.dice.pick(rim) { r.land.plant(i, r.dice.roll() < 0.3 ? .tree : .bush, stage: 60) }
        }
        guard down > 6, r.dice.roll() < 0.02 * rot * green else { return }
        let v = x.group != 0 ? x.group : Ref(x.numbers["of"]!)
        clear(s, r)
        for i in tiles where r.land[i].soil == .soil { r.land.plant(i, r.dice.roll() < 0.25 ? .tree : .bush, stage: 60) }
        if let g = r.groups[v], g.ended != nil, !all.contains(where: { r.structures[$0].map { isMine($0) && ($0.group == v || $0.numbers["of"] == Double(v)) } ?? false }) {
            r.record("Nothing is left of \(g.name). The nettles have the last wall.", at: x.middle, in: .places, of: .group(v))
        }
    }

    /// Towers shoot at enemies at war and at whatever hunts people.
    private func watch(_ t: Town, _ r: Realm) { let k = r.groups[t.id]!.parent; for s in t.builds { guard let x = r.structures[s], x.kind == "tower", x.done >= 1, x.health > 0, x.fire == 0 else { continue }
        // A neighbour who has turned into a wolf is a wolf, unless he had himself tied up for the night.
        guard let o = near(x.middle, 9, r).first(where: { o in let y = r.souls[o]!; if y[.kingdom] != 0, k != 0, r.isAtWar(y[.kingdom], k) { return true }
            return (y[.village] != t.id || y.species == "werewolf") && r.has(o, tag: .monster) && !r.has(status: "tethered", o) && !y.isFavourite }) else { continue }
        let top = SIMD3(x.middle, (r.people.footing(near: x.middle)?.z ?? 0) + 2.6)
        r.send(.arrow, by: nil, at: o, from: top, camp: k, effect: .arrow(14)) }
        guard k != 0 else { return }; for b in t.boats { guard let x = r.structures[b], x.health > 0.3, boats[b]?.kind != "fishingBoat", let foe = boats.keys.sorted().first(where: { o in guard let y = r.structures[o], y.health > 0, let q = r.groups[y.group]?.parent, q != 0 else { return false }; return r.isAtWar(k, q) && simd_distance(y.middle, x.middle) < 7 }) else { continue }
            let y = r.structures[foe]!, start = SIMD3(x.middle, (r.people.footing(near: x.middle)?.z ?? 0) + 1), end = SIMD3(y.middle, r.people.footing(near: y.middle)?.z ?? 0)
            r.send(.arrow, by: nil, at: nil, from: start, to: end, camp: k, effect: .naval) } }

    // MARK: Fire
    // A witness can report fire beyond the last fence. Keep that tile until the fire is out.
    func alarm(at p: SIMD2<Float>, _ r: Realm) {
        guard r.laws["hand.run.towns"] != false, let i = r.land.index(p), r.land[i].fire > 0 else { return }
        var village = towns[r.land.owner[i]]
        if village == nil {
            var best = Float.infinity
            for j in r.land.under(p, Brush(radius: 4)) {
                guard let t = towns[r.land.owner[j]] else { continue }
                let distance = simd_distance_squared(r.land.middle(j), p)
                if distance < best { best = distance; village = t }
            }
        }
        guard let t = village else { return }
        if !t.flames.contains(i) { t.flames.append(i) }
        setAlarm(true, t, r)
    }
    private func warnBystanders(at source: SIMD2<Float>, _ r: Realm) {
        guard r.isLaw("hand.run.gifts") else { return }
        let gifts = r.part(GiftsDomain.self)
        for (id, _) in r.around(source, 5) {
            guard let s = r.souls[id], r.isAlive(id), r.has(id, tag: .person),
                  !s.isGrown || s.traits.contains("coward") || (r.people.being(id)?.health ?? 0) < 0.4 else { continue }
            leave(id, r)
            gifts.escapeFire(id, from: source, r)
        }
    }
    private func setAlarm(_ on: Bool, _ t: Town, _ r: Realm) {
        guard on != t.isAlarmed, let g = r.groups[t.id], g.ended == nil else { return }
        t.isAlarmed = on
        if on {
            // The same fire flaring up again is no news.
            if r.years - t.cried > 0.5 { r.record("Fire in \(g.name)! The cry goes up for buckets.", 0xE8632B, at: g.middle, in: .disasters, of: .group(t.id), as: .own) }; t.cried = r.years
            r.groups[t.id]!.numbers["standing"] = Double(houses(t, r))
            if let i = t.flames.first { warnBystanders(at: r.land.middle(i), r) }
        } else if let was = r.groups[t.id]!.numbers.removeValue(forKey: "standing") {
            // A cry for buckets is soon forgotten. What the fire took is not.
            let gone = Int(was) - houses(t, r)
            if gone > 1 { r.record("The fire in \(g.name) is out. \(gone) houses are gone.", 0xD1493F, at: g.middle, in: .disasters, of: .group(t.id)) }
        }
        hire(t, r)
    }
    private func houses(_ t: Town, _ r: Realm) -> Int { t.builds.reduce(0) { n, s in r.structures[s].map { $0.kind == "house" && $0.health > 0 } == true ? n + 1 : n } }
    func ignite(_ s: Ref, _ by: BodyID?, _ r: Realm) { guard r.isLaw("towns.fires"), let x = r.structures[s], x.health > 0, x.fire == 0, isBurnable(x), !protectedRoof(x, r) else { return }; r.heed(.structure(s)); r.structures[s]!.fire = 0.2; r.tell(Tiding(.burnt, by, at: x.middle, word: x.kind, subject: .structure(s))); for id in occupants[s]?.sorted() ?? [] { leave(id, r); r.cheer(id, -0.1, "Woke up in smoke.") } }
    func burn(_ t: Town, _ r: Realm) { var alarm = false; for s in t.builds + t.boats { guard let x = r.structures[s], x.health > 0 else { continue }; let tiles = covers(x, r)
            if protectedRoof(x, r) { if x.fire > 0 { r.structures[s]?.fire = 0 }; continue }
            if x.fire == 0 { guard isBurnable(x) else { continue }; var hot: UInt8 = 0; for i in tiles { hot = max(hot, r.land[i].fire); if boats[s] == nil { r.land.around(i) { hot = max(hot, r.land[$0].fire) } } }; if hot > 50, r.dice.roll() < 0.35 { ignite(s, nil, r); alarm = alarm || (r.structures[s]?.fire ?? 0) > 0 }; continue }
            alarm = true; let wet = tiles.reduce(0) { $0 + Float(r.land[$1].water) } / Float(max(1, tiles.count)) / 255; r.structures[s]!.fire = min(1, max(0, x.fire + 0.035 - wet * 0.5)); if boats[s] == nil { for i in tiles { r.land.edit(i) { $0.char = UInt8(min(255, Int($0.char) + 8)); $0.heat = max($0.heat, Int8(x.fire * 100)) } } }
            if x.fire > 0.35 { for o in t.builds where o != s { if let y = r.structures[o], y.fire == 0, simd_distance(y.middle, x.middle) < 1.8 + (y.high.x - y.low.x + x.high.x - x.low.x) / 2, r.dice.roll() < 0.045 * x.fire { ignite(o, nil, r) } }; if r.dice.roll() < 0.08, let i = tiles.first { r.land.around(i) { n in if !r.land[n].isBuilt, r.land[n].growth != .none { r.land.edit(n) { $0.fire = max($0.fire, 120) } } } } }
            r.batter(s, 0.03 * x.fire) }
        if t.beat % 2 == 0 || alarm || t.isAlarmed {
            t.flames.removeAll { r.land[$0].fire == 0 || r.land.owner[$0] == t.id }
            for i in t.zone where r.land[i].fire > 0 { t.flames.append(i) }
        }
        setAlarm(alarm || !t.flames.isEmpty, t, r) }

    // MARK: Months
    private func month(_ t: Town, _ r: Realm) { let v = t.id, folk = people(v, r); lodge(t, folk, r); let eaters = eaters(folk, r), food = meals(v, eaters, r), n = folk.count, month = t.beat / 5
        // The land around leaves something at the fire. Nobody fetched it, so it is no harvest in the books.
        if month % 2 == 0, let i = r.land.index(r.groups[v]!.middle), r.land[i].biome != .none, n < 30 { let got = t.got; stock(v, r.land[i].biome == .toadstool ? .mushrooms : .fruit, 1, r); t.got = got }
        for s in t.builds { if let x = r.structures[s], x.kind == "house", x.done >= 1, !x.residents.isEmpty { let wealth = r.land.index(x.middle).map { r.land[$0].biome.info.wealth } ?? 1; for id in x.residents where r.dice.roll() < 0.1 * Float(1 + x.tier) * wealth { earn(id, 1, r) } } }
        // Muck: carried off it feeds the fields, left lying it makes people sick. Who eats nothing leaves nothing.
        let muck = (r.groups[v]!.numbers["muck"] ?? 0) + Double(eaters.values.reduce(0, +)) * 0.06; r.groups[v]!.numbers["muck"] = muck; if muck > 6 + Double(n) * 0.5, let h = r.dice.pick(t.builds.filter { r.structures[$0]?.kind == "house" }), let i = r.land.index(door(h, r)) { r.land.edit(i) { $0.taint = UInt8(min(255, Int($0.taint) + 25)) } }
        reckon(t, folk, r); countPens(t, r); keepWarm(t, folk, r)
        // Burning grass stops nobody from planning a roof; a burning house does.
        if !t.builds.contains(where: { (r.structures[$0]?.fire ?? 0) > 0 }) { t.hasFoes = foes(t, r); if !t.hasFoes { plan(t, folk, r) } }; hire(t, r); save(t, folk, eaters, r); hunger(t, folk, food, r); remnant(t, folk, r); table(t, folk, r)
        // Settlers leave in spring, while there is still time to sow.
        if r.hasSeasons ? r.season == .spring && r.untilSeason(.summer) <= Realm.month : month % 12 == 0 { send(t, folk, r) }
        if month % 12 == 0 { newcomers(t, folk, food, r); lend(t, r); for (k, x) in [("people", Float(n)), ("land", Float(t.zone.count)), ("food", Float(food)), ("money", Float(r.groups[v]!.money)), ("houses", Float(t.builds.filter { r.structures[$0]?.kind == "house" && works($0, r) }.count))] { var y = r.groups[v]!.years["towns." + k] ?? []; y.append(x); r.groups[v]!.years["towns." + k] = Array(y.suffix(300)) } }
        if month % 3 == 0 { launch(t, r) }; if r.isLaw("towns.homeground"), let home = r.groups[v]?.leader.flatMap({ r.souls[$0] }).flatMap({ Lore.species[$0.species]?.biomes.first }), t.builds.contains(where: { r.structures[$0]?.kind == "hall" && works($0, r) }), let i = r.dice.pick(t.zone), r.land[i].soil == .soil { r.land.edit(i) { $0.biome = home } } }
    func stock(_ v: Ref, _ g: Good, _ n: Int, _ r: Realm) { guard n > 0, r.groups[v] != nil else { return }; let t = towns[v], stores = t?.builds.reduce(0) { r.structures[$1]?.kind == "store" && works($1, r) ? $0 + 1 : $0 } ?? 0, have = r.groups[v]!.goods[g] ?? 0, now = max(have, min(have + n, 60 + stores * 60)); r.groups[v]!.goods[g] = now; t?.got += Self.feeds(g, now - have) }

    // MARK: Bread
    /// How many people this much food keeps for a year. Somebody up and about empties in two years.
    static func feeds(_ g: Good, _ n: Int) -> Float { g.isFood && n != 0 ? BodyFoods.worth(g.rawValue) * Float(n) / 0.45 : 0 }
    static func feeds(_ goods: [Good: Int]) -> Float { Good.allCases.reduce(Float(0)) { sum, g in goods[g].map { sum + feeds(g, $0) } ?? sum } }
    /// Who comes to supper, counted by what they can eat. The dead do not come.
    func eaters(_ folk: [BodyID], _ r: Realm) -> [Diet: Int] { var out: [Diet: Int] = [:]; for id in folk { let d = r.diet(id).intersection([.grain, .fruit, .nectar, .mushrooms, .meat, .fish]); if !d.isEmpty { out[d, default: 0] += 1 } }; return out }
    /// The part of the table that can eat this. A shelf full of meat feeds no elf.
    static func share(_ g: Good, _ eaters: [Diet: Int]) -> Float { var all = 0, fed = 0; for (diet, n) in eaters { all += n; if BodyFoods.suits(g, diet) { fed += n } }; return all > 0 ? Float(fed) / Float(all) : 0 }
    /// How many years the store lasts for these mouths.
    func lasts(_ v: Ref, _ eaters: [Diet: Int], _ r: Realm) -> Float { guard !eaters.isEmpty, r.isLaw("body.hunger"), let goods = r.groups[v]?.goods else { return .infinity }
        var fed: Float = 0; for g in Good.allCases where g.isFood { if let n = goods[g], n > 0 { fed += Self.feeds(g, n) * Self.share(g, eaters) } }; return fed / Float(eaters.values.reduce(0, +)) }
    /// What is on the shelves that somebody here can eat.
    func meals(_ v: Ref, _ eaters: [Diet: Int], _ r: Realm) -> Int { guard !eaters.isEmpty, let goods = r.groups[v]?.goods else { return food(v, r) }; var n: Float = 0; for g in Good.allCases where g.isFood { if let k = goods[g], k > 0 { n += Float(k) * Self.share(g, eaters) } }; return Int(n) }
    /// How many years of bread let a village sleep. After a famine the shelves are never full enough for a while.
    func putBy(_ v: Ref, _ r: Realm) -> Float { r.groups[v]?.numbers["starved"].map { r.years - $0 < 15 } ?? false ? 3 : 2 }
    private static let feeders: Set<String> = ["farmer", "gatherer", "fisher", "hunter", "cook", "shepherd"]
    /// The month's books: what came in, with how many hands. Where there is one harvest a year, the farmers and their grain are not in them: a few weeks say nothing about what a pair of hands brings home in spring.
    private func reckon(_ t: Town, _ folk: [BodyID], _ r: Realm) { let v = t.id, got = Double(t.got), isYearly = r.hasSeasons, hands = Double(folk.reduce(0) { let j = r.souls[$1]!.job; return Self.feeders.contains(j) && !(isYearly && j == "farmer") ? $0 + 1 : $0 }); t.got = 0
        let was = r.groups[v]!.numbers["reapers"] ?? max(1, hands); r.groups[v]!.numbers["reaped"] = (r.groups[v]!.numbers["reaped"] ?? was * 6) * 11 / 12 + max(0, got); r.groups[v]!.numbers["reapers"] = was * 11 / 12 + hands / 12
        if isYearly { r.groups[v]!.numbers["besides"] = (r.groups[v]!.numbers["besides"] ?? 0) * 11 / 12 + max(0, got); r.groups[v]!.numbers["besides.months"] = min(120, (r.groups[v]!.numbers["besides.months"] ?? 0) + 1) }
        for id in folk { let j = r.souls[id]!.job; if Self.tradeIDs.contains(j) { r.practise(id, j, 1.0 / 12) } } }
    /// How many hands it takes to feed everybody and to fill the shelves again, going by what a pair of hands really brought home here last year.
    func feedersWanted(_ v: Ref, _ eaters: [Diet: Int], ahead: Float = 0, _ r: Realm) -> Int { let lasting = lasts(v, eaters, r); var short = putBy(v, r) + ahead - lasting
        // What stands in the fields need not be fetched twice. What is missing until it is ripe has to come from elsewhere.
        if let t = towns[v], hasHarvest(t, eaters, r) { short = max(untilHarvest(t, r) - lasting, short - t.standing / Float(max(1, eaters.values.reduce(0, +)))) }
        short = min(2, short); guard short > 0 else { return 0 }
        let n = r.groups[v]?.numbers, each = n?["reaped"].map { Float($0 / max(0.5, n?["reapers"] ?? 1)) } ?? 6
        return Int((Float(eaters.values.reduce(0, +)) * short / max(1, each)).rounded(.up)) }
    /// How many more grown people could go away, to war or to new land, and leave enough hands for the bread and the roofs here. Below zero: so many soldiers are missed at home.
    public func canSpare(_ v: Ref, _ r: Realm) -> Int { guard let g = r.groups[v], g.ended == nil else { return 0 }; var hands = 0, soldiers = 0; let folk = people(v, r)
        for id in folk { guard let s = r.souls[id], !s.isConfined else { continue }; if s.job == "soldier" { soldiers += 1 } else if s.isGrown, s.office.isEmpty, isThinker(id, r) { hands += 1 } }
        let mouths = eaters(folk, r), needed = max(feedersWanted(v, mouths, ahead: 1, r), reapers(v, mouths, r)) + (towns[v]?.roofers ?? 0), spare = hands - needed
        return max(-soldiers, g.numbers["famine"] == nil ? spare : min(0, spare)) }
    /// Where food can be had here today that somebody here eats, and for how many hands.
    private func larder(_ t: Town, _ residents: [BodyID], _ eaters: [Diet: Int], _ r: Realm) -> [(job: String, room: Int)] { var out: [(job: String, room: Int)] = [], ripe = 0, bare = 0; func isEaten(_ g: Good) -> Bool { Self.share(g, eaters) > 0 }
        for i in t.fields { let g = r.land[i]; if g.growth != .wheat { if g.isFirm, !g.isIced { bare += 1 } } else if g.stage >= 200 { ripe += 1 } }
        let sow = !r.hasSeasons && sowsNow(r) && isEaten(.grain) ? bare + max(0, min(t.tillable.count, t.wantFields - t.fields.count)) : 0, seed = (job: "farmer", room: (sow + 7) / 8)
        // Seed that is late goes before everything else: picking and hunting fill today's pot and leave next year's empty.
        let isLate = isSeedLate(t, eaters, r); if sow > 0, isLate { out.append(seed) }
        if ripe > 0, !t.isReaping, isEaten(.grain) { out.append(("farmer", (ripe + 3) / 4)) }; if let what = recipe(t.id, r), what.to == .bread || what.to == .stew { out.append(("cook", 1 + t.builds.filter { r.structures[$0]?.kind == "bakery" && works($0, r) }.count)) }
        // The neighbours have bread: somebody goes and asks what it costs.
        if isShort(t.id, eaters, r), pantry(for: t.id, eaters, r) != nil { out.append(("carter", 1 + residents.count / 20)) }
        if !t.fruit.isEmpty { out.append(("gatherer", (t.fruit.count + 2) / 3)) }
        let milk = r.herd(of: t.id).reduce(0) { due($1, r).map { $0.good.isFood && isEaten($0.good) } == true ? $0 + 1 : $0 }; if milk > 0 { out.append(("shepherd", (milk + 3) / 4)) }
        var seas = Set<Int>(); if isEaten(.fish) { for i in t.shore where hasFish(at: r.land.middle(i)) { seas.insert(shoal(r.land.middle(i))) } }; if !seas.isEmpty { out.append(("fisher", seas.count * 3)) }
        if isEaten(.meat) { let best = residents.filter { r.souls[$0]?.isGrown == true }.map { might($0, r) }.max() ?? 0
            let game = near(r.groups[t.id]!.middle, 22, r).filter { r.has($0, tag: .beast) && r.souls[$0]?[.village] ?? 0 == 0 && r.souls[$0]?.isGrown == true && !r.isKept($0) }.filter { best > might($0, r) * 0.6 }.count; if game > 0 { out.append(("hunter", (game + 1) / 2)) } }
        if sow > 0, !isLate { out.append(seed) }
        return out }
    /// What grows outside has to last these mouths for a year, and for as many more as the shelves are short of.
    private func isSeedLate(_ t: Town, _ eaters: [Diet: Int], _ r: Realm) -> Bool { let growing = t.fields.reduce(0) { r.land[$1].growth == .wheat ? $0 + 1 : $0 }
        return Self.feeds(.grain, growing * (r.hasSeasons ? 5 : Self.sheaf)) < Float(eaters.values.reduce(0, +)) * max(1, putBy(t.id, r) - lasts(t.id, eaters, r)) }
    /// How long somebody lasts in a fight times how hard they hit, the way courage counts it.
    func might(_ id: BodyID, _ r: Realm) -> Float { guard let b = r.people.being(id) else { return 0 }; let s = r.stats(id); return b.health * s[.health] * max(1, s[.damage]) * (1 + max(0, s[.warfare]) / 20) }
    /// What people make of their shelves: a worry, a feast, or a field nobody sows.
    private func table(_ t: Town, _ folk: [BodyID], _ r: Realm) { let v = t.id, name = r.groups[v]!.name, years = lasts(v, eaters(folk, r), r), isSown = sows(r)
        if r.groups[v]!.numbers["famine"] == nil, years < 0.4 { for id in folk where r.souls[id]!.isGrown && r.dice.roll() < 0.1 { r.cheer(id, -0.05, "Counted the sacks. Counted them again. Same number.") } }
        if !isSown, r.groups[v]!.numbers["fallow"] == nil, !t.fields.isEmpty { r.groups[v]!.numbers["fallow"] = r.years; r.record("Nobody in \(name) sows any more. It would not be ripe before the sower is.", at: r.groups[v]!.middle, in: .places, of: .group(v), as: .first("fallow")) }
        else if isSown, r.groups[v]!.numbers["fallow"] != nil { r.groups[v]!.numbers["fallow"] = nil; r.record("They are sowing in \(name) again.", 0x6FBF73, at: r.groups[v]!.middle, in: .places, of: .group(v), as: .own) }
        judge(t, folk, years, r)
        // The feast of the year is when the last sheaf is in and there is bread until the next one, by daylight or by the fire. Without seasons it is whenever the shelves are full.
        let isTime = r.hasSeasons ? (r.season == .autumn || r.season == .winter) && !t.isReaping && years >= 1
            && (r.groups[v]!.numbers["harvest"] ?? 0) > 0 && r.groups[v]!.numbers["lost wheat"] == nil
            && !t.fields.contains { r.land[$0].growth == .wheat } : t.sheaves >= 20 && years >= putBy(v, r) - 0.5 && !r.isNight
        guard years.isFinite, isTime, folk.count > 4, !t.isAlarmed, !t.hasFoes, r.years - (r.groups[v]!.numbers["feast"] ?? -9) >= (r.hasSeasons ? 0.6 : 1) else { return }
        if r.groups[v]!.numbers["feast"] == nil { r.record("The harvest is in, and \(name) held its first feast. There were speeches. There was also food.", 0xF3CF55, at: r.groups[v]!.middle, in: .places, of: .group(v), as: .first("feast")) }
        feast(t, folk, "The shelves are full. I looked twice, for pleasure.", r) }
    /// Whoever is free comes to the fire and eats as if there were no tomorrow.
    private func feast(_ t: Town, _ folk: [BodyID], _ thought: String, _ r: Realm) { r.groups[t.id]!.numbers["feast"] = r.years; t.sheaves = 0
        for id in folk { r.cheer(id, 0.12, thought); guard let s = r.souls[id], !r.has(status: "asleep", id), !r.driven.contains(id), !r.held.contains(id), !awaitingPassage(id), !r.has(id, tag: .undead), !s.hushed.contains("towns.feast"), Lore.urge[s.urge].map({ $0.layer == .daily || $0.layer == .idle }) ?? true else { continue }
            leave(id, r); r.souls[id]!.urge = "towns.feast"; r.souls[id]!.task = "Feasting at the fire" } }
    private func foes(_ t: Town, _ r: Realm) -> Bool { let k = r.groups[t.id]!.parent, m = r.groups[t.id]!.middle; return k != 0 && near(m, 9, r).contains { r.souls[$0]?[.kingdom] ?? 0 != 0 && r.isAtWar(r.souls[$0]![.kingdom], k) } }
    /// Beds are shared out: families together, the best house first.
    private func lodge(_ t: Town, _ folk: [BodyID], _ r: Realm) {
        // Reserve existing adult beds first. Children share a parent's bed; when
        // they grow up they stay under that roof until a bed becomes available.
        let here = Set(folk)
        var free: [Ref: Int] = [:], waiting: [BodyID] = [], kids: [BodyID] = []
        t.beds = 0
        for h in t.builds {
            let n = beds(h, r)
            guard let x = r.structures[h], n > 0 || !x.residents.isEmpty else { continue }
            t.beds += n
            if n > 0 { free[h] = n }
            let stay = x.residents.filter { id in
                guard here.contains(id), let s = r.souls[id], s.home == h, n > 0 else { return false }
                if s.isGrown {
                    if free[h]! > 0 { free[h]! -= 1 } else { waiting.append(id) }
                }
                return true
            }
            if stay.count != x.residents.count { r.structures[h]!.residents = stay }
        }
        var adults = 0, without = 0
        for id in folk {
            let s = r.souls[id]!
            if s.isGrown { adults += 1 } else { kids.append(id); continue }
            if free[s.home] == nil { waiting.append(id) }
        }
        func move(_ id: BodyID, to h: Ref) {
            let old = r.souls[id]!.home
            guard old != h else { return }
            r.structures[old]?.residents.removeAll { $0 == id }
            r.souls[id]!.home = h
            if h != 0 { r.structures[h]!.residents.append(id); r.cheer(id, 0.1, "A roof over my head.") }
        }
        func home(_ id: BodyID?) -> Ref? {
            guard let id, here.contains(id), let h = r.souls[id]?.home, free[h] != nil else { return nil }
            return h
        }
        var spare = free.keys.filter { free[$0]! > 0 }.sorted { (r.structures[$0]!.tier, $0) < (r.structures[$1]!.tier, $1) }
        for id in waiting {
            let s = r.souls[id]!
            while let h = spare.last, free[h] == 0 { spare.removeLast() }
            let kin = [s.lover, s.mother, s.father].compactMap(home)
            if let h = kin.first(where: { free[$0]! > 0 }) ?? spare.last {
                move(id, to: h); free[h]! -= 1
            } else if let h = home(id) ?? kin.first {
                move(id, to: h)
                if let other = r.structures[h]?.residents.first(where: { $0 != id && r.souls[$0]?.isGrown == true }) {
                    r.souls[id]![.sleep] -= 0.08; r.feel(id, for: other, -0.03)
                    r.cheer(id, -0.04, "Another night on the floor. We need a bigger house.")
                }
            } else { move(id, to: 0); without += 1; if r.dice.roll() < 0.08 { r.cheer(id, -0.08, "No roof of my own.") } }
        }
        let foster = kids.isEmpty ? nil : free.keys.min()
        for id in kids {
            let s = r.souls[id]!
            let h = home(s.mother) ?? home(s.father) ?? home(id) ?? foster ?? 0
            move(id, to: h); if h == 0 { without += 1 }
        }
        r.groups[t.id]!.numbers["beds"] = Double(t.beds)
        r.groups[t.id]!.numbers["adults"] = Double(adults)
        r.groups[t.id]!.numbers["homeless"] = Double(without)
        r.groups[t.id]!.numbers["room"] = meals(t.id, eaters(folk, r), r) > 0 ? Double(max(0, t.beds - adults)) : 0
    }
    /// Is there a free bed, and something to put into another mouth?
    public func hasRoom(_ v: Ref, _ r: Realm) -> Bool { (r.groups[v]?.numbers["room"] ?? 0) > 0 }
    private func hunger(_ t: Town, _ folk: [BodyID], _ food: Int, _ r: Realm) { let v = t.id, thin = folk.reduce(0) { $0 + (r.souls[$1]!.needs[Need.food.rawValue] < 0.25 ? 1 : 0) }, was = r.groups[v]!.numbers["famine"], name = r.groups[v]!.name
        // Since when there is not a supper left for every third: the neighbours notice that before anybody calls it a famine.
        r.groups[v]!.numbers["short"] = food * 3 < folk.count ? r.groups[v]!.numbers["short"] ?? r.years : nil
        if was == nil, food < max(1, folk.count / 6), thin * 4 > folk.count { r.groups[v]!.numbers["famine"] = r.years; r.record("Famine in \(name). The store has been swept twice, in case.", 0xD1493F, at: r.groups[v]!.middle, in: .disasters, of: .group(v)) }
        else if let was { for id in folk where r.dice.roll() < 0.1 { r.cheer(id, -0.1, "Soup made of the idea of soup.") }; if food >= folk.count / 2, thin * 8 < folk.count { r.groups[v]!.numbers["famine"] = nil; r.groups[v]!.numbers["starved"] = r.years; r.record("There is bread in \(name) again. They are eating it together, at the fire, all of them.", 0x6FBF73, at: r.groups[v]!.middle, in: .places, of: .group(v)); feast(t, folk, "A full plate. I had forgotten how loud that is.", r) }
            else if r.years - was > 0.6, folk.count > 4, r.dice.roll() < 0.4, let id = r.dice.pick(folk.filter { r.souls[$0]!.isGrown && r.souls[$0]!.isCivicFree && r.souls[$0]!.office.isEmpty && r.souls[$0]!.needs[Need.food.rawValue] < 0.3 }) { let other = haven(for: id, r); r.join(id, .village, 0); origin[id] = v; asked[id] = other; r.cheer(id, -0.1, other.flatMap { r.groups[$0]?.name }.map { "They say there is soup in \($0)." } ?? "There had to be soup somewhere else."); r.remember(id, "Left \(name) hungry", about: nil, at: r.place(id), weight: 0.8) } } }

    /// The nearest other village on foot with a bed and bread for one more, and a door that opens: to relatives first, and theirs opens to anybody of the family.
    private func haven(for id: BodyID, beds: Int = 1, _ r: Realm) -> Ref? { guard let s = r.souls[id], let p = r.place(id) else { return nil }; let map = charted(r), here = r.land.index(p).map { map.land[$0] }, family = s[.family]; var kin = Set<Ref>()
        let open = order.filter { w in guard w != s[.village], let g = r.groups[w], g.ended == nil, g.numbers["famine"] == nil, r.land.index(g.middle).map({ map.land[$0] }) == here, !r.part(GiftsDomain.self).isShut(w, r) else { return false }
            let folk = people(w, r), coming = asked.values.reduce(0) { $1 == w ? $0 + 1 : $0 }; if family != 0, folk.contains(where: { r.souls[$0]?[.family] == family }) { kin.insert(w) }
            // A child sleeps in somebody's bed, and hardly anybody asks it whose people it is.
            let isOpen = kin.contains(w) || welcomes(s, to: w, among: folk, r, id: id) || !s.isGrown && !r.isAtWar(s[.kingdom], g.parent) && folk.first.map { r.regard($0, id) > -0.2 } ?? true
            return Int(g.numbers["room"] ?? 0) >= coming + beds && food(w, r) > folk.count && isOpen }
        return open.min { a, b in (kin.contains(a) ? 0 : 1, simd_distance(r.groups[a]!.middle, p), a) < (kin.contains(b) ? 0 : 1, simd_distance(r.groups[b]!.middle, p), b) } }

    /// A handful with no bread, or with nobody left to start a family with, does not sit and wait for the end: they lock up and go together to where there are people. Strangers get time to turn up first; children without one grown-up are fetched within the season.
    private func remnant(_ t: Town, _ folk: [BodyID], _ r: Realm) { let v = t.id, all = folk.filter { r.souls[$0]?[.village] == v && r.souls[$0]?.isEgg == false && r.isAlive($0) }, grown = all.filter { r.souls[$0]!.isGrown }, body = r.part(BodyDomain.self)
        let isStarving = r.groups[v]!.numbers["famine"].map { r.years - $0 > 0.6 } ?? false
        guard let first = grown.first ?? all.first, grown.count <= 4, !r.part(GiftsDomain.self).isShut(v, r), isStarving || !grown.contains(where: { a in grown.contains { a < $0 && body.mightPair(a, $0, r) } }) else { r.groups[v]!.numbers["alone"] = nil; return }
        let since = r.groups[v]!.numbers["alone"] ?? r.years; r.groups[v]!.numbers["alone"] = since
        guard r.years - since >= (grown.isEmpty ? 0.25 : isStarving ? 0 : 1.5), !all.contains(where: { r.driven.contains($0) || r.held.contains($0) }), let to = haven(for: first, beds: grown.count, r), let old = r.groups[v], let new = r.groups[to] else { return }
        let who = grown.isEmpty ? all.count == 1 ? "\(new.name) took in \(r.say(first)), the last child of \(old.name)." : "\(new.name) took in the children of \(old.name). There was nobody else left to ask."
            : all.count == 1 ? "\(r.say(first)) locked up \(old.name) and moved to \(new.name)." : "The last of \(old.name) locked up and moved to \(new.name), all \(all.count) of them."
        r.record(who, 0xC9B98A, at: old.middle, in: .places, of: .group(v), also: to)
        for id in all { leave(id, r); let s = r.souls[id]!
            // A king of nobody is a neighbour with a hat.
            if !s.office.isEmpty, s.office != "king" || new.parent != s[.kingdom] { r.part(StatesDomain.self).office(id, "", r); r.join(id, .kingdom, new.parent) }
            if s.home != 0 { r.structures[s.home]?.residents.removeAll { $0 == id }; r.souls[id]!.home = 0 }
            r.souls[id]!.job = ""; r.join(id, .village, to); r.remember(id, "Left \(old.name), and there was nobody to wave", about: nil, at: old.middle, weight: 0.8) } }

    // MARK: Plans
    private func heaviest(_ w: [(kind: String, weight: Float)], _ r: Realm) -> (kind: String, weight: Float)? { var x = r.dice.roll() * w.reduce(0) { $0 + $1.weight }; for a in w { x -= a.weight; if x < 0 { return a } }; return w.last }
    func count(_ kind: String, _ t: Town, _ r: Realm) -> Int { t.builds.reduce(0) { r.structures[$1].map { $0.kind == kind && $0.health > 0 } ?? false ? $0 + 1 : $0 } }
    func pays(_ v: Ref, _ cost: [Good: Int], _ r: Realm) -> Bool { r.isLaw("towns.free") || cost.allSatisfy { (r.groups[v]?.goods[$0.key] ?? 0) >= $0.value } }
    func pay(_ v: Ref, _ cost: [Good: Int], _ r: Realm) { guard !r.isLaw("towns.free") else { return }; for (g, n) in cost { r.groups[v]!.goods[g, default: 0] -= n } }
    /// How many of a kind this many people want.
    func wanted(_ kind: String, _ n: Int, _ v: Ref, _ r: Realm) -> Int { let b = Blueprint.all[kind]!; guard n >= b.from else { return 0 }; let more = kind == "tower" ? custom(v, "towers", r) : kind == "statue" ? custom(v, "statues", r) : nil; return 1 + (n - b.from) / b.per + Int(more ?? 0) }
    /// One thing at a time: whatever is missed most among what can be paid.
    private func plan(_ t: Town, _ folk: [BodyID], _ r: Realm) { let v = t.id, n = folk.count, adults = Int(r.groups[v]!.numbers["adults"] ?? Double(n)), dense = custom(v, "dense", r) ?? 1; t.grove = []
        var open = 0, rising = 0; for s in t.builds { if let x = r.structures[s], x.health > 0, x.done < 1 { open += 1; if x.kind == "house", !works(s, r) { rising += Blueprint.all["house"]!.tiers[x.tier].beds } } }
        func space() -> Bool { Double(count("house", t, r)) < Double(t.zone.count) / 14 * dense }
        // Who sleeps outside does not wait for the neighbour's roof: as many houses at once as there are hands and wood for.
        // What is begun is finished before anything else is begun: never more at once than there are hammers.
        t.isFull = !space(); let most = max(1, min(1 + n / 20, folk.reduce(0) { r.souls[$1]?.job == "builder" ? $0 + 1 : $0 })); var hasBegun = false
        if count("fire", t, r) > 0 { while t.beds + rising < adults, open < max(most, Self.crew(n)) {
            if !t.builds.contains(where: { r.structures[$0].map { $0.kind == "house" && $0.health <= 0 } ?? false }), !space() { t.isFull = true; break }
            guard begin("house", t, r) else { if open == 0, pays(v, Blueprint.all["house"]!.tiers[0].cost, r) { t.grove = grove("house", t, r); t.isFull = t.grove.isEmpty }; break }
            hasBegun = true; open += 1; rising += Blueprint.all["house"]!.tiers[0].beds } }
        guard !hasBegun, open < most else { return }
        // Reuse condemned housing before spending the same wood on new buildings.
        if let ruin = t.builds.first(where: { r.structures[$0]?.kind == "house" && (r.structures[$0]?.health ?? 1) <= 0 }), revive(ruin, r) { return }
        var wants: [(kind: String, weight: Float)] = []; let hall = t.builds.compactMap { r.structures[$0] }.first { $0.kind == "hall" && $0.done >= 1 }
        if count("fire", t, r) == 0 { wants = [("fire", 99)] } else {
            // A fallen temple or smithy comes before anything new: half the price, and everybody knows where it stood.
            for s in t.builds { if let x = r.structures[s], x.health <= 0, x.kind != "house", count(x.kind, t, r) < wanted(x.kind, n, v, r), revive(s, r) { return } }
            if t.beds >= adults, t.beds < adults + 3, space() { wants.append(("house", 5)) }
            for k in Blueprint.all.keys.sorted() where k != "house" && k != "fire" && count(k, t, r) < wanted(k, n, v, r) && Blueprint.all[k]!.after.allSatisfy({ count($0, t, r) > 0 }) && (k != "fold" || hasFlock(t, r)) { wants.append((k, ["hall": 6, "store": 5, "mill": 5, "dock": 4, "mine": 5, "well": 3, "fold": 3][k] ?? 1.5)) } }
        while let w = heaviest(wants, r) { wants.removeAll { $0.kind == w.kind }; if begin(w.kind, t, r) { return } }
        // Who has lost a house to fire builds the next ones of stone, hall or no hall.
        if hasLearntFire(v, r), let s = t.builds.first(where: { s in guard let x = r.structures[s] else { return false }; return x.kind == "house" && x.health > 0 && x.done >= 1 && x.fire == 0 && isBurnable(x) }), enlarge(s, to: Blueprint.all["house"]!.stoneFrom, r) { return }
        // Nothing is missing: make what there is bigger.
        let level = hall?.tier ?? -1; for s in t.builds.filter({ s in guard let x = r.structures[s], x.health > 0, x.done >= 1, x.fire == 0, let b = Blueprint.all[x.kind], x.tier + 1 < b.tiers.count else { return false }; return x.kind == "house" ? x.tier < [1, 3, 4, 5][level + 1] : true }).sorted(by: { (r.structures[$0]!.tier, $0) < (r.structures[$1]!.tier, $1) }).prefix(6) where enlarge(s, r) { return } }
    /// How many hands put up roofs as long as somebody sleeps outside.
    static func crew(_ n: Int) -> Int { min(6, 1 + n / 4) }
    func isOpen(_ t: Town, _ r: Realm) -> Bool { t.builds.contains { r.structures[$0].map { $0.health > 0 && $0.fire == 0 && ($0.done < 1 || $0.health < 0.85) } ?? false } }
    /// First stones of something new, or of a ruin of the same kind, which costs half.
    @discardableResult func begin(_ kind: String, _ t: Town, _ r: Realm) -> Bool { let b = Blueprint.all[kind]!, v = t.id
        if let s = t.builds.first(where: { r.structures[$0].map { $0.kind == kind && $0.health <= 0 } ?? false }), revive(s, r) { return true }; guard pays(v, b.tiers[0].cost, r), let c = spot(kind, t, r), raise(kind, c, v, done: r.isLaw("towns.instant") ? 1 : 0, r) != nil else { return false }; pay(v, b.tiers[0].cost, r); return true }
    func revive(_ s: Ref, _ r: Realm, isFree: Bool = false) -> Bool { guard let x = r.structures[s], let b = Blueprint.all[x.kind], covers(x, r).allSatisfy({ r.land[$0].isFirm }) else { return false }; r.heed(.structure(s)); let tier = max(0, x.tier - 1), cost = b.tiers[tier].cost.mapValues { ($0 + 1) / 2 }; if !isFree { guard pays(x.group, cost, r) else { return false }; pay(x.group, cost, r) }
        for i in covers(x, r) { r.land.edit(i) { $0.isBuilt = true; $0.char = 0 } }; r.structures[s]!.tier = tier; r.structures[s]!.health = 1; r.structures[s]!.done = 0.3; r.structures[s]!.numbers["fell"] = nil; r.structures[s]!.numbers["again"] = (x.numbers["again"] ?? 0) + 1; if isFree || r.isLaw("towns.instant") { finish(s, nil, r) }; return true }
    private func hasLearntFire(_ v: Ref, _ r: Realm) -> Bool { r.groups[v]?.numbers["lesson.fire"].map { r.years - $0 < 30 } ?? false }
    func enlarge(_ s: Ref, to size: Int? = nil, _ r: Realm, isFree: Bool = false) -> Bool { guard let x = r.structures[s], x.health > 0, x.done >= 1, let b = Blueprint.all[x.kind], x.tier + 1 < b.tiers.count else { return false }; r.heed(.structure(s)); let next = max(x.tier + 1, size ?? 0), cost = b.tiers[next].cost; if !isFree { guard pays(x.group, cost, r) else { return false }; pay(x.group, cost, r) }
        r.structures[s]!.tier = next; if isFree || r.isLaw("towns.instant") { r.structures[s]!.health = 1; finish(s, nil, r) } else { r.structures[s]!.done = 0.35; r.structures[s]!.numbers["open"] = 1 }; return true }

    // MARK: Trades
    /// Who does what. A trade is kept while it is needed; soldiers and offices belong to others.
    func canFightFire(_ id: BodyID, _ s: Soul, _ r: Realm) -> Bool {
        s.isGrown && !s.traits.contains("coward") && (r.people.being(id)?.health ?? 0) >= 0.4 && !r.has(status: "burning", id) && !r.has(status: "stunned", id)
    }
    func hire(_ t: Town, _ r: Realm) { let v = t.id, residents = people(v, r), workAge = custom(v, "workAge", r) ?? 0; var free: [BodyID] = [], held: [String: [BodyID]] = [:], n = 0, young: [(id: BodyID, isAble: Bool)] = []
        for id in residents { var s = r.souls[id]!
            if s.isConfined { continue }
            if s.job == "firefighter", !t.isAlarmed || !canFightFire(id, s, r) { r.souls[id]!.job = ""; s.job = ""; r.renew(id) }
            if t.isReaping, !t.isAlarmed, !canWorkFields(id, s, r) { continue }
            guard workAge > 0 ? r.years - s.born >= workAge : s.isGrown, s.office.isEmpty || residents.count < 5 && s.office != "captain", isThinker(id, r), s.job.isEmpty || Self.tradeIDs.contains(s.job), s.urge != "towns.board", s.urge != "towns.settle" else {
                if !s.isGrown, !s.isEgg, s.office.isEmpty || residents.count < 5, isThinker(id, r), s.job.isEmpty || Self.tradeIDs.contains(s.job) { young.append((id, r.years - s.born >= BodyDomain.grownAt(Double(r.stats(id)[.lifespan])) / 2)) }
                continue }; n += 1; if s.job.isEmpty { free.append(id) } else { held[s.job, default: []].append(id) } }
        // Where the custom says who may work, that holds, unless there is no one else left to fetch supper.
        let helpers = workAge == 0 || n == 0 ? young.reduce(0) { $1.isAble ? $0 + 1 : $0 } : 0
        guard n > 0 || helpers > 0 else { for (id, _) in young where !r.souls[id]!.job.isEmpty { r.souls[id]!.job = ""; r.renew(id) }; t.needed = []; t.roofers = 0; return }; let eaters = eaters(residents, r), folk = eaters.values.reduce(0, +), g = r.groups[v]!.goods, food = food(v, r), gifts = r.part(GiftsDomain.self); func has(_ k: String) -> Int { t.builds.reduce(0) { r.structures[$1]?.kind == k && works($1, r) ? $0 + 1 : $0 } }
        let lean = lasts(v, eaters, r), crops = r.age.climate.crops; var want: [(String, Int)] = []; let work = isOpen(t, r) || !t.grove.isEmpty, isRoofless = r.groups[v]!.numbers["homeless", default: 0] > 0
        // Those who sleep on a relative's floor are not homeless, but their village stays as small as it is until somebody fells a tree and builds.
        let isCramped = isRoofless || Double(t.beds) < r.groups[v]!.numbers["adults", default: 0]; t.standing = standing(t, eaters, r)
        // Keep the fields already cleared. Break new ground for the mouths a normal crop cannot feed, after seed and the village's reserve.
        let eatsGrain = Self.share(.grain, eaters) > 0
        if r.hasSeasons {
            let sacks = Float(Self.sheaf) * max(0.5, min(1, crops)) - 1 / Float(Self.sowings)
            let fields = Float(folk) * putBy(v, r) / (sacks * Self.feeds(.grain, 1))
            t.wantFields = max(t.fields.count, min(70, Int(fields.rounded(.up))))
        } else { t.wantFields = min(70, Int(Float(lean > 6 ? folk / 2 + 4 : folk + 6) / max(0.5, min(1, crops)))) }
        let ripe = t.fields.contains { r.land[$0].growth == .wheat && r.land[$0].isRipe }
        let bare = eatsGrain && !t.isReaping ? sowingsLeft(t, r) : 0
        if r.hasSeasons, bare > 0 { reserveSeed(v, for: bare, r) }
        let sow = r.hasSeasons ? min(bare, Int(r.groups[v]!.numbers["seed"] ?? 0)) : bare
        // Reserve the brigade before ordinary trades take all the hands. Let emergencies
        // interrupt daily work, but never preempt a person's own escape.
        if t.isAlarmed {
            var brigade = held.removeValue(forKey: "firefighter") ?? []
            let need = max(3, n / 3)
            if brigade.count < need {
                // Idle hands first, and whoever is putting up a roof last.
                let available: [(BodyID, Int)] = free.map { ($0, 0) } + held.keys.sorted().flatMap { j in held[j]!.map { ($0, j == "builder" ? 2 : 1) } }
                let candidates = available.filter { canFightFire($0.0, r.souls[$0.0]!, r) }.map { ($0.0, $0.1, suits($0.0, "firefighter", r)) }
                for (id, _, _) in candidates.sorted(by: { ($0.1, $1.2, $0.0) < ($1.1, $0.2, $1.0) }).prefix(need - brigade.count) {
                    let old = r.souls[id]!.job
                    if old.isEmpty { free.removeAll { $0 == id } } else { held[old]?.removeAll { $0 == id } }
                    r.souls[id]!.job = "firefighter"; r.renew(id); brigade.append(id)
                }
            }
            n -= brigade.count
        }
        if work { want.append(("builder", min(4, 1 + n / 8))) }
        if lean < 3, !ripe, !t.fruit.isEmpty { want.append(("gatherer", 1)) }
        if ripe && eatsGrain || sow > 0 { want.append(("farmer", max(1, min(n / 2 + 1, t.wantFields / 7 + 1)))) }; if wantsMuckCarried(t, folk, r) { want.append(("mucker", max(1, (folk + 19) / 20))) }; if g[.wood, default: 0] < woodWanted(t, n, r), !t.trees.isEmpty { want.append(("woodcutter", min(3, 1 + n / 10))) }
        if g[.stone, default: 0] < (hasLearntFire(v, r) ? 60 : 40) { if has("mine") > 0 { want.append(("miner", 1 + n / 14)) }; if !t.ores.isEmpty { want.append(("digger", 1 + n / 20)) } }; if lean < 5, !t.shore.isEmpty, Self.share(.fish, eaters) > 0 { want.append(("fisher", 1 + n / 12)) }; if lean < 5, n > 5, Self.share(.meat, eaters) > 0 { want.append(("hunter", 1 + n / 20)) }
        if r.isLaw("body.hunger"), has("bakery") > 0 || food > 10 && n > 8 { want.append(("cook", max(1, has("bakery")))) }; if has("smithy") > 0 { want.append(("smith", has("smithy"))) }; if !t.herbs.isEmpty, n > 9, g[.herbs, default: 0] < gifts.herbsWanted(v, r) { want.append(("herbalist", gifts.isShut(v, r) ? 2 : 1)) }
        if has("fold") > 0 { let flock = r.herd(of: v).count; if flock > 0 || penRoom(v, r) > 0 && stray(near: r.groups[v]!.middle, 30, t, r) != nil { want.append(("shepherd", 1 + flock / 12)) } }
        if has("apiary") > 0, t.flowers > 0 { want.append(("beekeeper", has("apiary"))) }; if n > 9, !roadsWanted(t, r).isEmpty { want.append(("roadmaker", 1)) }; if !rubble(t, r).isEmpty || treasure(t, near: r.groups[v]!.middle, r) != nil { want.append(("cleaner", 1)) }; if has("infirmary") > 0 { want.append(("healer", has("infirmary"))) }; if has("market") > 0 || n > 16, r.isLaw("towns.trade") { want.append(("carter", 1 + has("market"))) }
        if lean < 5, !t.fruit.isEmpty, lean >= 3 { want.append(("gatherer", 1)) }
        // A roof is a few hours' work and keeps the wolves out for years, so it comes even before the second year's bread. When the shelves are bare one pair of hands has to do.
        let isBare = lean < 0.5 || r.groups[v]!.numbers["famine"] != nil
        // The same goes for whatever has been begun: the wood is paid for, and half a house helps nobody. Only hunger and the harvest come first.
        let isBegun = t.builds.contains { r.structures[$0].map { $0.health > 0 && $0.fire == 0 && $0.done < 1 } ?? false }
        t.roofers = isRoofless && work ? isBare ? (n > 2 ? 1 : 0) : min(n, Self.crew(n)) : n > 2 && (isCramped && work || isBegun && !isBare && !t.isReaping) ? 1 : 0
        // Nobody minds the roof for the few hours it takes to reap. Even with full shelves, next year's crop is worth bringing in.
        if t.isReaping && ripe { t.roofers = 0 }
        var seats: [String: Int] = t.roofers > 0 ? ["builder": t.roofers] : [:], left = n - t.roofers
        let carriers = t.isReaping && ripe ? helpers : 0
        if t.isReaping && ripe { seats["farmer"] = left; left = 0 }
        if isCramped, g[.wood, default: 0] < 6, !t.trees.isEmpty, left > 2 { seats["woodcutter"] = 1; left -= 1 }
        // Ten daylight units from dawn to the end of spring. Walking, working and moving on takes about three per field.
        if r.hasSeasons, sow > 0 {
            let hands = min(max(0, left - (isBare && n > 1 ? 1 : 0)), (sow + 2) / 3)
            if hands > 0 { seats["farmer"] = hands; left -= hands }
        }
        // Then bread: as many hands as it takes, each where food can really be had today. Everybody else's trade waits for that.
        let feeders = feedersWanted(v, eaters, r); var hungry = min(left, feeders), tables = feeders > 0 ? larder(t, residents, eaters, r) : []; var short = feeders - hungry
        while hungry > 0, tables.contains(where: { $0.room > 0 }) { for k in tables.indices where hungry > 0 && tables[k].room > 0 { tables[k].room -= 1; seats[tables[k].job, default: 0] += 1; hungry -= 1; left -= 1 } }
        // What the grown hands cannot manage the older children do: fruit, sheaves and the pot, nothing with teeth.
        var chores: [String: Int] = carriers > 0 ? ["farmer": carriers] : [:]; short = min(short + hungry, helpers - carriers)
        while short > 0, tables.contains(where: { $0.room > 0 && Self.light.contains($0.job) }) { for k in tables.indices where short > 0 && tables[k].room > 0 && Self.light.contains(tables[k].job) { tables[k].room -= 1; chores[tables[k].job, default: 0] += 1; short -= 1 } }
        // A short store or a missing roof makes a trade pressing. With food and beds it is a job like any other. Seed takes most of a year to ripen: whoever waits for the last sack to sow eats nothing in between.
        // So what is ripe and what should have been sown by now cannot wait either, as long as the shelves are not full.
        let isUrgent = t.isReaping || (r.hasSeasons ? lean < putBy(v, r) + 1 : feeders > 0) && eatsGrain && (ripe || sow > 0 && isSeedLate(t, eaters, r))
        t.needed = isShort(v, eaters, r) ? Set(seats.keys).union(chores.keys) : []; if isUrgent { t.needed.insert("farmer") }
        if isCramped { if work { t.needed.insert("builder") }; if g[.wood, default: 0] < 6, !t.trees.isEmpty { t.needed.insert("woodcutter") } }
        for j in seats.keys.sorted() where !want.contains(where: { $0.0 == j }) { want.append((j, 0)) }
        // Then everybody once in order of need, then the rest.
        var going = true; while going, left > 0 { going = false; for (j, k) in want where left > 0 && seats[j, default: 0] < k { seats[j, default: 0] += 1; left -= 1; going = true } }
        // Old bones come out of the mine as soon as somebody else can go down.
        if !free.isEmpty { for j in held.keys.sorted() where Self.heavy.contains(j) { for id in held[j]! where r.has(id, tag: .elder) { held[j]!.removeAll { $0 == id }; r.souls[id]!.job = ""; r.renew(id); free.append(id) } } }
        for j in held.keys.sorted() { let keep = seats[j] ?? 0; if held[j]!.count > keep { held[j] = held[j]!.map { ($0, r.practice($0, j)) }.sorted { ($1.1, $0.0) < ($0.1, $1.0) }.map(\.0) }; for id in held[j]!.dropFirst(keep) { r.souls[id]!.job = ""; r.renew(id); free.append(id) }; seats[j] = max(0, keep - held[j]!.count) }
        for (j, _) in want { while seats[j, default: 0] > 0, !free.isEmpty { seats[j]! -= 1; let k = free.indices.max { (suits(free[$0], j, r), $1) < (suits(free[$1], j, r), $0) }!, id = free.remove(at: k); r.souls[id]!.job = j; r.renew(id) } }
        // A child keeps its chore while there is one, and goes back to playing when the shelves are full.
        var playing: [BodyID] = []
        for (id, isAble) in young { let j = r.souls[id]!.job; if isAble, chores[j, default: 0] > 0 { chores[j]! -= 1; continue }; if !j.isEmpty { r.souls[id]!.job = ""; r.renew(id) }; if isAble { playing.append(id) } }
        for j in chores.keys.sorted() { while chores[j]! > 0, !playing.isEmpty { chores[j]! -= 1; let id = playing.removeFirst(); r.souls[id]!.job = j; r.renew(id) } } }
    /// Muck is worth a pair of hands as long as a field can use it, or when it lies so deep that people fall ill.
    private func wantsMuckCarried(_ t: Town, _ folk: Int, _ r: Realm) -> Bool { let g = r.groups[t.id]!, muck = g.numbers["muck", default: 0], heap = g.goods[.manure, default: 0]
        return muck > 6 + Double(folk) * 0.5 || muck > 4 && heap < t.fields.count || muck + Double(heap) >= 2 && t.fields.contains { isHungry($0, t, r) } }
    /// A field on which something is growing that muck would still hurry along.
    func isHungry(_ i: Int, _ t: Town, _ r: Realm) -> Bool { let g = r.land[i]; return g.cover == .field && g.growth == .wheat && g.stage < 150 && !t.rich.contains(i) }
    private static let light: Set<String> = ["gatherer", "farmer", "cook", "shepherd"]
    private static let tradeIDs = Set(jobs.map(\.id))
    /// The urges of the trades themselves.
    static let trades = Set(jobs.filter { $0.id != "firefighter" }.map { "towns." + $0.id })
    private static let heavy: Set<String> = ["miner", "digger", "woodcutter", "builder", "hunter"]
    /// Those who are good at something get to do it: by gift, and even more by the years they did it before.
    private func suits(_ id: BodyID, _ j: String, _ r: Realm) -> Float { let gift = aptitude(id, j, r); if j == "firefighter" { return gift }; let years = Float(min(10, r.practice(id, j))), isFrail = Self.heavy.contains(j) && r.has(id, tag: .elder); return gift + years / 4 - (isFrail ? 3 : 0) }
    private func aptitude(_ id: BodyID, _ j: String, _ r: Realm) -> Float { let s = r.stats(id); switch j { case "miner", "builder", "digger", "woodcutter": return s[.damage] / 20 + s[.health] / 200; case "hunter": return s[.damage] / 15 + s[.pace]; case "cook", "smith", "healer", "herbalist": return s[.wits] / 10; case "carter": return s[.charm] / 10 + s[.stewardship] / 10; case "farmer": return s[.stewardship] / 10 - s[.warfare] / 20; case "firefighter": return r.souls[id]!.traits.contains("fireproof") ? 5 : s[.pace]; default: return 0 } }

    // MARK: Coming and going
    private func newcomers(_ t: Town, _ folk: [BodyID], _ food: Int, _ r: Realm) { let v = t.id, room = Int(r.groups[t.id]!.numbers["room"] ?? 0); guard r.isLaw("towns.migrants"), !t.isAlarmed, !t.hasFoes, folk.count < 120, food > folk.count, room > 0, !r.part(GiftsDomain.self).isShut(v, r), let kin = folk.first(where: { isThinker($0, r) }).flatMap({ r.souls[$0]?.species }) else { return }
        // Whoever lost a home comes before strangers from nowhere: the word goes out to those on the road.
        let map = charted(r), m = r.groups[v]!.middle, here = r.land.index(m).map { map.land[$0] }
        let guests = roadside(r).filter { id in guard let s = r.souls[id], r.isAlive(id), s[.village] == 0, asked[id] == nil || r.groups[asked[id]!]?.ended != nil, let i = r.place(id).flatMap(r.land.index), map.land[i] == here else { return false }; return welcomes(s, to: v, among: folk, r, id: id) }
            .map { ($0, simd_distance_squared(r.place($0)!, m)) }.sorted { ($0.1, $0.0) < ($1.1, $1.0) }.prefix(room)
        if !guests.isEmpty { for (id, _) in guests { asked[id] = v; r.cheer(id, 0.1, "They say there is a free bed in \(r.groups[v]!.name).") }; return }
        guard let from = r.dice.pick(t.edge.isEmpty ? t.zone.filter { r.land[$0].isFirm && !r.land[$0].isBuilt } : t.edge) else { return }
        let n = min(room, 1 + r.dice.below(3)); var last: BodyID?; for _ in 0..<n { guard let id = r.create(kin, at: r.land.middle(from)) else { continue }; r.join(id, .village, v); r.cheer(id, 0.15, "They made room at the fire."); last = id }
        if let last { r.record("\(n == 1 ? "A stranger" : "\(n) strangers") came to \(r.groups[v]!.name) and stayed.", at: r.land.middle(from), in: .places, of: .being(last), as: .first("strangers"), also: v) } }
    /// Grown people without a village who could live in one.
    private func roadside(_ r: Realm) -> [BodyID] { if r.time >= road.made, r.time - road.made < 5 { return road.ids }; road = (r.time, r.isLaw("towns.found") ? r.souls.keys.filter { id in let s = r.souls[id]!; return s[.village] == 0 && s.isGrown && r.isAlive(id) && r.has(id, tag: .person) && !s.hushed.contains("towns.found") && isThinker(id, r) && r.people.being(id)?.home == nil }.sorted() : []); return road.ids }
    /// Villages of one kingdom give homes to each other's homeless.
    private func lend(_ t: Town, _ r: Realm) { let k = r.groups[t.id]!.parent; guard k != 0, r.groups[t.id]!.numbers["homeless", default: 0] > 2, let to = order.first(where: { $0 != t.id && r.groups[$0]?.parent == k && r.groups[$0]!.numbers["room", default: 0] > 1 && !r.part(GiftsDomain.self).isShut($0, r) }) else { return }; let walk = charted(r); func label(_ v: Ref) -> Int32 { r.land.index(r.groups[v]!.middle).map { walk.land[$0] } ?? -1 }; guard label(t.id) == label(to) else { return }
        for id in people(t.id, r).filter({ r.souls[$0]!.home == 0 && r.souls[$0]!.office.isEmpty && r.souls[$0]!.isGrown && r.souls[$0]!.isCivicFree }).prefix(2) { r.join(id, .village, to) } }
}
