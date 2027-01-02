import Foundation
import simd
import VoxelEngine
import WorldSim

// What people of a village do with their day, each from first step to last.

extension TownsDomain {
    public func pursue(_ urge: UrgeID, _ id: BodyID, _ r: Realm) -> Pursuit { guard let s = r.souls[id], let p = r.place(id) else { return .failed }
        if urge == "towns.fieldwork" {
            guard let t = towns[s[.village]], r.hasSeasons, t.isReaping || s.job == "farmer" || loads[id]?.isHarvest == true || doing[id]?.urge == "towns.farmer" && (doing[id]?.tile ?? -1) >= 0 else { return .done }
            return pursue("towns.farmer", id, r)
        }
        // Called to work: the trade does the steps, but the call stands until the work is done, night falls or the eyes close. Courting can wait, food and fear cannot. Night owls sleep by day, so dusk does not send them home. The harvest does not wait for the morning either.
        if urge == "towns.needed" { let trade = "towns." + s.job; guard towns[s[.village]]?.needed.contains(s.job) == true, !r.isNight || s.traits.contains("nightowl") || s.job == "farmer" && towns[s[.village]]?.isReaping == true, s[.sleep] > 0.1, !s.hushed.contains(trade) else { return .failed }
            let out = pursue(trade, id, r); guard out == .going, r.souls[id]?.urge == urge else { return out }
            r.souls[id]!.task = Lore.urge[trade]?.name ?? ""
            // A chase keeps the quicker beat of a fight.
            if s.job == "hunter" { r.souls[id]!.urge = trade }; return out }
        let old = doing[id], isNew = old?.urge != urge; var d = Doing(urge: urge, began: r.time, seen: r.time)
        if let old, !isNew { d = old } else if let was = paused[id], was.urge == urge { d = was } else if Self.trades.contains(urge) { d.pace = Double(max(0.25, r.knack(id, String(urge.dropFirst(6))))) }
        // What was laid down for a while goes on where it stopped. Only missed turns count as laid down, not time: with long steps a whole second passes between two turns, and a meal would never end.
        if r.steps - d.step > 30 { let gap = r.time - d.seen; d.began += gap; if d.until > 0 { d.until += gap } }; d.seen = r.time; d.step = r.steps
        let isLong = ["towns.sleep", "towns.nap", "towns.board", "towns.settle", "towns.miner", "towns.carter", "towns.found"].contains(urge); if !isLong, r.time - d.began > 75 { return conclude(.failed) }
        let out: Pursuit = urge == "towns.found" ? home(id, s, p, &d, r) : urge == "towns.board" || urge == "towns.settle" ? march(id, p, r) : towns[s[.village]].map { act(urge, id, s, p, $0, &d, r) } ?? .failed
        return conclude(out)
        func conclude(_ out: Pursuit) -> Pursuit {
            guard out == .going else { release(id, &d); if paused[id]?.urge == urge { paused[id] = nil }
                // What could not even begin leaves the work in hand alone.
                if !isNew { doing[id] = nil }; if !isNew || old == nil || inside[id]?.urge == urge { leave(id, r) }; return out }
            if isNew { if let was = paused.removeValue(forKey: id), was.urge != urge, taken[was.tile] == id { taken[was.tile] = nil }
                if var old { if Self.trades.contains(old.urge) { if inside[id]?.urge == old.urge { old.phase = 0 }; paused[id] = old } else if taken[old.tile] == id { taken[old.tile] = nil } } }
            doing[id] = d; return out } }
    private func release(_ id: BodyID, _ d: inout Doing) { if taken[d.tile] == id { taken[d.tile] = nil }; d.tile = -1 }
    private func take(_ i: Int, _ id: BodyID, _ d: inout Doing) { release(id, &d); d.tile = i; taken[i] = id; d.phase = 0 }
    /// Goes there; true once arrived.
    func walk(_ id: BodyID, _ to: SIMD2<Float>, within: Float = 0.9, run: Bool = false, _ r: Realm) -> Bool { guard let p = r.place(id) else { return false }; if simd_distance(p, to) <= within { r.people.order(id, .stay); return true }; let f = r.people.footing(near: to); if simd_distance(p, SIMD2(f?.x ?? to.x, f?.y ?? to.y)) < 0.45 { r.people.order(id, .stay); return true }; r.people.order(id, .go(f ?? SIMD3(to, 0), run: run)); return false }
    /// Works on the spot for a while; true when the time is up.
    func busy(_ seconds: Double, _ d: inout Doing, _ r: Realm) -> Bool { if d.until == 0 { d.until = r.time + seconds / d.pace; return false }; if r.time < d.until { return false }; d.until = 0; return true }
    func carry(_ id: BodyID, _ g: Good, _ n: Int) { if let l = loads[id], l.good == g { loads[id]!.count += n } else { loads[id] = Load(good: g, count: n) } }
    /// Everybody's own place around the fire.
    private func circle(_ fire: Ref, _ id: BodyID, _ v: Ref, _ r: Realm) -> SIMD2<Float> { let turn = Float(Dice.hash(UInt64(id.index), UInt64(v)) % 64) / 32 * .pi; return (r.structures[fire]?.middle ?? .zero) + SIMD2(cos(turn), sin(turn)) * (1.5 + Float(id.index % 3) * 0.8) }
    /// Brings what is carried to the nearest store.
    func bring(_ id: BodyID, _ t: Town, _ p: SIMD2<Float>, _ r: Realm) -> Pursuit { guard let l = loads[id] else { return .done }; guard let s = nearest(t.builds.filter { s in r.structures[s].map { ["store", "hall", "fire", "mill"].contains($0.kind) && $0.health > 0 && $0.done >= 1 } ?? false }, p, r) else { return .failed }
        guard walk(id, door(s, r), within: 1.3, r) else { return .going }
        if l.isHarvest == true { deliver(l.count, t, r) }
        else { let got = t.got; stock(t.id, l.good, l.count, r); if r.hasSeasons, l.good == .grain { t.got = got } }
        loads[id] = nil; earn(id, 1, r); r.tell(Tiding(.gave, id, at: p, amount: Float(l.count), word: l.good.rawValue, subject: .group(t.id))); return .done }

    // MARK: Without a village
    /// Somebody without a village looks for one of his kind near by, or lights a fire of his own.
    private func home(_ id: BodyID, _ s: Soul, _ p: SIMD2<Float>, _ d: inout Doing, _ r: Realm) -> Pursuit { guard s[.village] == 0, s.isGrown, isThinker(id, r), r.people.being(id)?.home == nil else { return .failed }
        if d.phase == 0 { let map = charted(r), here = r.land.index(p).map { map.land[$0] } ?? 0; func reach(_ q: SIMD2<Float>) -> Bool { r.land.index(q).map { map.land[$0] == here } ?? false }
            var best: Ref = 0, far: Float = 45; if let v = asked[id] { if let g = r.groups[v], g.ended == nil, reach(g.middle) { best = v } else { asked[id] = nil } }
            if best == 0 { for v in order { guard let g = r.groups[v], g.ended == nil, reach(g.middle) else { continue }
                let distance = simd_distance(g.middle, p); guard distance - 10 < far else { continue }
                // A deserted village no longer runs its famine check. Corpses cannot refuse settlers.
                let folk = people(v, r)
                guard folk.isEmpty || g.numbers["famine"] == nil, folk.count < 12 || g.numbers["room", default: 0] > 0, !r.part(GiftsDomain.self).isShut(v, r), welcomes(s, to: v, among: folk, r, id: id) else { continue }
                let e = distance - (folk.count < 10 ? 10 : 0); if e < far { far = e; best = v } } }
            if best != 0 { d.thing = best; d.phase = 1 } else { var spot: (Float, Int)?; for _ in 0..<14 { let a = r.dice.roll() * 2 * .pi, q = p + SIMD2(cos(a), sin(a)) * r.dice.roll() * 22; if let i = r.land.index(q), reach(q), let w = worth(i, for: s.species, by: id, r) { let n = w - simd_distance(q, p) * 0.4; if n > spot?.0 ?? -.infinity { spot = (n, i) } } }; guard let spot else { return .failed }; d.tile = spot.1; d.phase = 2 } }
        if d.phase == 1 { guard let g = r.groups[d.thing], g.ended == nil else { return .failed }; guard walk(id, g.middle, within: 3, r) else { guard r.time - d.began > 150 else { return .going }; asked[id] = nil; return .failed }
            let folk = people(d.thing, r), was = folk.isEmpty
            let sponsor = reception(s, to: g.id, among: folk, r, id: id).sponsor
            r.join(id, .village, d.thing); asked[id] = nil
            if let sponsor {
                r.civicChoice(sponsor, .hospitality, in: g.id, supports: true)
                r.civicMemory(sponsor, "Someone once fed me on the road. I spoke up for \(s.called) today.", about: id, mood: 0.08, feeling: 0.1)
                r.civicMemory(id, "\(r.say(sponsor)) spoke for me and I found a home in \(g.name).", about: sponsor, mood: 0.2, feeling: 0.25)
            } else { r.cheer(id, 0.2, "They made room at the fire.") }
            if let v = origin.removeValue(forKey: id), v != g.id, let from = r.groups[v]?.name { r.remember(id, "Came from \(from) to \(g.name) with nothing, and they made room", about: nil, at: g.middle, weight: 0.8); if r.years - (g.numbers["arrived"] ?? -9) > 1 { r.groups[g.id]!.numbers["arrived"] = r.years; r.record("\(r.say(id)) of \(from) came to \(g.name) and stayed.", at: g.middle, in: .places, of: .being(id), as: .own, also: g.id) } }; if was { r.record("\(g.name) has people again. The first thing they did was light the fire.", at: g.middle, of: .group(g.id)) }; return .done }
        guard walk(id, r.land.middle(d.tile), within: 1.2, r) else { return r.time - d.began > 90 ? .failed : .going }; guard worth(d.tile, for: s.species, by: id, r) != nil, settle(id, at: r.land.middle(d.tile), r) != nil else { return .failed }; r.cheer(id, 0.3, "Here. This is the place."); return .done }

    // MARK: In a village
    private func act(_ urge: UrgeID, _ id: BodyID, _ s: Soul, _ p: SIMD2<Float>, _ t: Town, _ d: inout Doing, _ r: Realm) -> Pursuit { let v = t.id
        /// To a building of a kind, and in.
        func into(_ kind: String, _ seconds: Double, _ out: () -> Void = {}) -> Pursuit { if d.thing == 0 { guard let b = find(kind, t, near: p, r) else { return .failed }; d.thing = b }; guard works(d.thing, r), r.structures[d.thing]!.fire == 0 else { return .failed }; if d.phase == 0 { guard walk(id, door(d.thing, r), r) else { return .going }; enter(id, d.thing, urge, r); d.phase = 1 }; guard busy(seconds, &d, r) else { return .going }; out(); return .done }
        func beside(_ kind: String, _ seconds: Double, _ out: () -> Void) -> Pursuit { if d.thing == 0 { guard let b = find(kind, t, near: p, r) else { return .failed }; d.thing = b }; guard works(d.thing, r) else { return .failed }; guard walk(id, door(d.thing, r), within: 1.1, r) else { return .going }; guard busy(seconds, &d, r) else { return .going }; out(); return .done }
        /// To a tile of a list, some work there, again and again until the arms are full.
        func pick(_ list: [Int], _ seconds: Double, full: Int, where ok: @escaping (Int) -> Bool, _ get: (Int) -> Void) -> Pursuit { if d.phase == 9 || (loads[id]?.count ?? 0) >= full { release(id, &d); d.phase = 9; return bring(id, t, p, r) }
            if d.tile < 0 { guard let i = nearest(list, p, r, where: ok) else { if loads[id] == nil { return .failed }; d.phase = 9; return .going }; take(i, id, &d) }; guard ok(d.tile) else { release(id, &d); return .going }; guard walk(id, r.land.middle(d.tile), within: 1.05, r) else { if r.time - d.began > 60 { d.phase = 9 }; return .going }; guard busy(seconds, &d, r) else { return .going }; get(d.tile); release(id, &d)
            if let load = loads[id], load.good.isFood && food(v, r) == 0 || load.good == .wood && ((r.groups[v]?.goods[.wood] ?? 0) < 3 || t.needed.contains("woodcutter")) { d.phase = 9 }
            return .going }
        switch urge {
        case "towns.eat": guard d.thing != 0 || maySup(id, s, t, r), let g = meal(for: id, s, v, r) else { return .failed }; if d.thing == 0 { d.thing = nearest(t.builds.filter { s in works(s, r) && ["store", "hall", "fire", "bakery", "market"].contains(r.structures[s]!.kind) }, p, r) ?? 0 }; guard d.thing != 0 else { return .failed }; guard walk(id, door(d.thing, r), within: 1.2, r) else { return .going }; guard busy(1.5, &d, r) else { return .going }
            r.groups[v]!.goods[g]! -= 1; if s.loot > 0, s.isGrown, s.office.isEmpty, s.needs[Need.food.rawValue] > 0.15 { r.souls[id]!.loot -= 1; r.groups[v]!.money += 1 }; eat(id, g, p, r); return .done
        case "towns.sleep", "towns.nap": if d.thing == 0 { d.thing = works(s.home, r) ? s.home : find("fire", t, near: p, r) ?? 0 }; guard d.thing != 0, works(d.thing, r) else { return .failed }; if d.phase == 0 {
                // Without a roof they lie down around the fire, where it is warm and the others are.
                if r.structures[d.thing]!.kind == "fire" { guard walk(id, circle(d.thing, id, v, r), r) || r.time - d.began > 20 else { return .going }; r.people.order(id, .sleep) } else { guard walk(id, door(d.thing, r), r) else { return r.time - d.began > 60 ? .failed : .going }; enter(id, d.thing, urge, r) }
                d.phase = 1; if r.thinker != nil { r.afflict(id, "asleep", for: 30) } }
            if r.thinker == nil { r.souls[id]!.needs[Need.sleep.rawValue] = min(1, s.needs[Need.sleep.rawValue] + 0.012) }; let isMorning = urge == "towns.nap" ? r.isNight : !r.isNight; return s.needs[Need.sleep.rawValue] >= 0.98 || isMorning && s.needs[Need.sleep.rawValue] > 0.5 ? .done : .going
        case "towns.mend": return find("infirmary", t, near: p, r) != nil ? into("infirmary", 12) : s.home != 0 && works(s.home, r) ? { d.thing = s.home; return into("house", 12) { r.mend(id, 10) } }() : .failed
        case "towns.warm": if d.thing == 0, s.home != 0, works(s.home, r), r.structures[s.home]?.fire == 0 { d.thing = s.home }; return d.thing != 0 && r.structures[d.thing]?.kind != "fire" ? into("house", 9) : beside("fire", 9) {}
        case "towns.shelter": let sky = r.part(SkyDomain.self)
            if d.phase == 1 { return works(d.thing, r) && r.structures[d.thing]!.fire == 0 ? sky.isThundering(over: p, r) ? .going : .done : .failed }
            if d.thing == 0 { let roofs = t.builds.filter { b in works(b, r) && r.structures[b]!.fire == 0 && ["house", "hall", "store", "temple", "library"].contains(r.structures[b]!.kind) }
                guard let b = roofs.contains(s.home) ? s.home : nearest(roofs, p, r), simd_distance(door(b, r), p) < 30 else { return .failed }; d.thing = b }
            guard sky.isThundering(over: p, r) else { return .done }; guard works(d.thing, r), r.structures[d.thing]!.fire == 0 else { return .failed }
            guard walk(id, door(d.thing, r), run: true, r) else { return .going }; enter(id, d.thing, urge, r); d.phase = 1; return .going
        case "towns.pray": return into("temple", 7) { r.souls[id]!.needs[Need.belief.rawValue] = 1; r.cheer(id, 0.08, "It is good to have told somebody.") }
        case "towns.study": return into("library", 10) { r.tell(Tiding(.learned, id, at: p)); r.souls[id]!.experience += 3 }
        case "towns.train": return beside("dummy", 6) { r.souls[id]!.experience += 2; if r.dice.roll() < 0.05 { r.batter(d.thing, 0.15, by: id) } }
        case "towns.sit": return beside("fire", 8 + Double(r.dice.below(6))) { r.souls[id]!.needs[Need.company.rawValue] = min(1, s.needs[Need.company.rawValue] + 0.3); if let o = near(p, 2.5, r).first(where: { $0 != id }) { r.feel(id, for: o, 0.05); r.tell(Tiding(.talked, id, by: o, at: p)) } }
        case "towns.feast": if d.thing == 0 { guard let f = find("fire", t, near: p, r) else { return .failed }; d.thing = f }; guard r.structures[d.thing] != nil else { return .failed }
            guard walk(id, circle(d.thing, id, v, r), within: 0.9, r) || r.time - d.began > 20 else { return .going }; guard busy(9, &d, r) else { return .going }; r.souls[id]!.needs[Need.company.rawValue] = min(1, s.needs[Need.company.rawValue] + 0.4)
            if r.isLaw("body.hunger"), s.needs[Need.food.rawValue] < 0.95, let g = meal(for: id, s, v, r) { r.groups[v]!.goods[g]! -= 1; eat(id, g, p, r) }; if let o = near(p, 2.5, r).first(where: { $0 != id }) { r.feel(id, for: o, 0.06) }; return .done
        case "towns.drink": if d.thing == 0 { let gifts = r.part(GiftsDomain.self); guard let w = nearest(t.builds.filter { b in guard let x = r.structures[b], x.kind == "well", works(b, r) else { return false }; return r.land.index(x.middle).map { !gifts.isBad($0, for: v, r) } ?? true }, p, r) else { return .failed }; d.thing = w }; return beside("well", 3) { r.souls[id]!.puff = 1; r.souls[id]!.spark = min(1, s.spark + 0.3); r.cheer(id, 0.03, "Cold, and free.") }
        case "towns.shop": guard s.loot >= 5 else { return .failed }; return beside("market", 6) { let treats: [Good] = [.sweets, .tea, .coffee, .honey, .cloth, .fruit]; let g = r.groups[v]!.goods; guard let x = treats.first(where: { g[$0, default: 0] > 2 && $0.price <= s.loot }) else { return }; r.groups[v]!.goods[x]! -= 1; r.groups[v]!.money += x.price; r.souls[id]!.loot -= x.price; r.cheer(id, 0.12, "Bought myself something nice."); if x.isFood { eat(id, x, p, r) } }
        case "towns.stroll": if d.tile < 0 { let near = t.roads.isEmpty ? t.zone : t.roads.sorted(); guard let i = r.dice.pick(near), r.land[i].isFirm, !r.land[i].isBuilt else { return .failed }; d.tile = i }; guard walk(id, r.land.middle(d.tile), r) else { return .going }; return busy(2, &d, r) ? .done : .going
        case "towns.claim": if d.tile < 0 { guard t.zone.count < 170 + Int(Double(people(v, r).count) * 16 * (custom(v, "claims", r) ?? 1)) else { return .failed }; let m = r.groups[v]!.middle; guard let i = t.edge.filter({ !r.land[$0].isBuilt }).map({ ($0, simd_distance(r.land.middle($0), m) + r.dice.roll() * 3) }).min(by: { $0.1 < $1.1 })?.0 else { return .failed }; d.tile = i }
            guard walk(id, r.land.middle(d.tile), within: 1.2, r) else { return .going }; guard busy(2, &d, r) else { return .going }; let before = t.zone.count; grant(v, around: d.tile, 2, r); if t.zone.count > before { r.tell(Tiding(.claimed, id, at: p, amount: Float(t.zone.count - before), subject: .group(v))); r.souls[id]!.experience += 1 }; d.tile = -1; return .done
        case "towns.quench": return quench(id, p, t, &d, r)
        case "towns.builder":
            // Where the forest stands up to the fire, a house begins with an axe.
            if d.thing == 0, loads[id]?.good == .wood || !t.grove.isEmpty && !isOpen(t, r), find("fire", t, near: p, r) != nil { return pick(t.grove, 3, full: 12) { Self.stands(r.land[$0]) } _: { i in let isTree = r.land[i].growth == .tree; r.land.edit(i) { $0.growth = .none; $0.stage = 0 }; if isTree { carry(id, .wood, 3); r.tell(Tiding(.harvested, id, at: r.land.middle(i), word: "tree")) } } }
            return hammer(id, p, t, &d, r)
        case "towns.farmer": return farm(id, s, p, t, &d, r)
        case "towns.woodcutter": return pick(t.trees, 3, full: 12) { i in let g = r.land[i]; return g.growth == .tree && g.stage >= 100 && !g.isBuilt } _: { i in carry(id, .wood, r.land[i].stage >= 200 ? 4 : 3); // Where the woods have grown thin, a young tree goes into the hole.
            let isThin = t.trees.count < max(12, people(v, r).count) && r.land.owner[i] != v; r.land.edit(i) { $0.stage = 0; if $0.biome == .none || isThin { $0.growth = .tree } else { $0.growth = .none } }; r.tell(Tiding(.harvested, id, at: r.land.middle(i), word: "tree")) }
        case "towns.gatherer": return pick(t.fruit, 2, full: 8) { i in [.fruit, .mushroom].contains(r.land[i].growth) } _: { i in let isMushroom = r.land[i].growth == .mushroom, g: Good = isMushroom ? .mushrooms : i % 2 == 0 ? .fruit : .berries; if let c = loads[id], c.good != g { stock(v, c.good, c.count, r); loads[id] = nil }; carry(id, g, 3); r.land.edit(i) { $0.growth = isMushroom ? .none : .bush; $0.stage = 0 }; r.tell(Tiding(.harvested, id, at: r.land.middle(i), word: g.rawValue)) }
        case "towns.herbalist": return pick(t.herbs, 2, full: 5) { i in [.flower, .bush, .grass].contains(r.land[i].growth) } _: { i in carry(id, r.land[i].biome == .clovehill ? .garlic : .herbs, 1); if r.land[i].growth != .bush { r.land.edit(i) { $0.growth = .grass; $0.stage = 0 } } }
        case "towns.digger": return pick(t.ores, 4, full: 6) { i in r.land[i].isOre } _: { i in let g: Good = switch r.land[i].growth { case .copper: .copper; case .silicon: .silicon; case .gold: .gold; case .cobalt: .cobalt; case .moonstone: .moonstone; default: .stone }; if let c = loads[id], c.good != g { stock(v, c.good, c.count, r); loads[id] = nil }; carry(id, g, g == .stone ? 3 : 1); r.land.edit(i) { if $0.stage > 24 { $0.stage -= 24 } else { $0.growth = .none; $0.stage = 0 } } }
        case "towns.miner": if d.phase == 9 { return bring(id, t, p, r) }; if loads[id] != nil, d.phase == 0 { d.phase = 9; return .going }; let out = into("mine", 18) { dig(id, t, p, r) }; if out == .done { leave(id, r); d.phase = 9; d.until = 0; return .going }; return out
        case "towns.fisher": return pick(t.shore, 6, full: 4) { i in r.land[i].isFirm && self.hasFish(at: r.land.middle(i)) } _: { i in guard fish(at: r.land.middle(i), 0.05) else { return }; carry(id, .fish, 2); r.tell(Tiding(.harvested, id, at: r.land.middle(i), word: "fish")) }
        case "towns.hunter": return hunt(id, p, t, &d, r)
        case "towns.shepherd": return tend(id, p, t, &d, r)
        case "towns.beekeeper": return loads[id] != nil ? bring(id, t, p, r) : beside("apiary", 5) { carry(id, .honey, min(4, 1 + t.flowers / 8)); d.thing = 0 } == .done ? .going : loads[id] == nil && find("apiary", t, near: p, r) == nil ? .failed : .going
        case "towns.cook": guard r.isLaw("body.hunger") else { return .failed }; if d.phase > 0 || loads[id] != nil { return bake(id, t, p, &d, r) }; let what = recipe(v, r); guard let what else { return .failed }; if what.to == .bread, d.until == 0, find("mill", t, near: p, r) != nil { d.thing = 0; d.phase = 1; return bake(id, t, p, &d, r) }; return beside(find("bakery", t, near: p, r) != nil ? "bakery" : "fire", 5) { for (g, n) in what.from { r.groups[v]!.goods[g, default: 0] -= n }; t.got -= Self.feeds(what.from); stock(v, what.to, find("bakery", t, near: p, r) != nil ? what.count + 1 : what.count, r); earn(id, 1, r); r.tell(Tiding(.made, id, at: p, word: what.to.rawValue)) }
        case "towns.smith": let g = r.groups[v]!.goods; let ways: [([Good: Int], Good)] = [([.copper: 2], .brass), ([.silicon: 2], .glass), ([.hide: 1], .cloth)]; let made: (from: [Good: Int], to: Good)? = ways.filter { a in a.0.allSatisfy { g[$0.key, default: 0] >= $0.value } }.min { g[$0.1, default: 0] < g[$1.1, default: 0] }.map { (from: $0.0, to: $0.1) }; guard let made, g[made.to, default: 0] < 24 else { return .failed }
            return beside("smithy", 6) { pay(v, made.from, r); stock(v, made.to, 1, r); earn(id, 2, r); r.tell(Tiding(.made, id, at: p, word: made.to.rawValue)) }
        case "towns.roadmaker": if d.tile < 0 { guard let i = nearest(roadsWanted(t, r), p, r) else { return .failed }; take(i, id, &d) }; guard walk(id, r.land.middle(d.tile), within: 1, r) else { return .going }; guard busy(1.5, &d, r) else { return .going }; let i = d.tile; if r.land[i].isFirm, !r.land[i].isBuilt, r.land[i].cover == .none { r.land.edit(i) { $0.cover = .road; $0.depth = 1; $0.growth = .none; $0.stage = 0 }; t.roads.insert(i) }; release(id, &d); return .done
        case "towns.cleaner": if loads[id] != nil { return bring(id, t, p, r) }; if d.thing == 0, d.tile < 0 { if let i = treasure(t, near: p, r) { take(i, id, &d); d.phase = 1 } else if let x = nearest(rubble(t, r), p, r) { d.thing = x } else { return .failed } }
            if d.phase == 1 { let gifts = r.part(GiftsDomain.self); guard let found = gifts.lying[d.tile], !found.isEmpty else { return .failed }; guard walk(id, r.land.middle(d.tile), within: 1, r) else { return .going }; guard busy(2, &d, r) else { return .going }
                gifts.lying[d.tile] = nil; for k in found { gifts.lay(k, .group(v), r) }; r.cheer(id, 0.1, "Somebody left \(found.compactMap { r.items[$0]?.name }.first.map { "the \($0)" } ?? "this") lying about. Not any more."); earn(id, 1, r); return .done }
            guard let x = r.structures[d.thing], x.health <= 0 else { return .failed }; guard walk(id, door(x.id, r), within: 1.2, r) else { return .going }; guard busy(9, &d, r) else { return .going }
            // A big ruin of other people is carried home load by load.
            let from = x.group != 0 ? x.group : Ref(x.numbers["of"] ?? 0), trips = (x.numbers["carried"] ?? 0) + 1
            if x.group != v, let other = r.groups[from], r.groups[v]!.numbers["stones.\(from)"] == nil { r.groups[v]!.numbers["stones.\(from)"] = r.years; r.record("\(r.groups[v]!.name) is carrying \(other.name) home, one wall at a time.", at: x.middle, in: .places, of: .group(v)) }
            if x.group == v || trips >= 4 { clear(x.id, r) } else { r.heed(.structure(x.id)); r.structures[x.id]!.numbers["carried"] = trips }; carry(id, isBurnable(x) ? .wood : .stone, 3); return .going
        case "towns.mucker":
            // Straight from the doorstep onto whatever is growing. Only what no field wants goes on the heap.
            if d.phase == 9 { guard loads[id]?.good == .manure, let i = d.tile >= 0 && isHungry(d.tile, t, r) ? d.tile : nearest(t.fields, p, r, where: { self.isHungry($0, t, r) }) else { release(id, &d); return bring(id, t, p, r) }
                if d.tile != i { take(i, id, &d); d.phase = 9 }; guard walk(id, r.land.middle(i), within: 1, r) else { return .going }; guard busy(0.7, &d, r) else { return .going }
                t.rich.insert(i); release(id, &d); loads[id]!.count -= 1; if loads[id]!.count > 0 { return .going }; loads[id] = nil; earn(id, 1, r); return .done }
            let heap = r.groups[v]!.goods[.manure, default: 0], isLying = r.groups[v]!.numbers["muck", default: 0] >= 2; guard isLying || heap > 0 && t.fields.contains(where: { isHungry($0, t, r) }) else { return .failed }
            if !isLying { return beside(find("store", t, near: p, r) != nil ? "store" : "fire", 2) { let n = min(4, heap); r.groups[v]!.goods[.manure]! -= n; carry(id, .manure, n) } == .done ? { d.phase = 9; return .going }() : .going }
            return beside(s.home != 0 ? "house" : "fire", 4) { let n = min(4, Int(r.groups[v]!.numbers["muck"]!)); r.groups[v]!.numbers["muck"]! -= Double(n); carry(id, .manure, n); if let i = r.land.index(p) { for k in r.land.under(p, Brush(radius: 2)) + [i] { if r.land[k].taint > 0 { r.land.edit(k) { $0.taint = $0.taint > 60 ? $0.taint - 60 : 0 } } } } } == .done ? { d.phase = 9; return .going }() : .going
        case "towns.healer": guard let h = find("infirmary", t, near: p, r) else { return .failed }; func bedside(_ o: BodyID) -> SIMD2<Float>? { inside[o].map { door($0.thing, r) } ?? r.place(o) }; func far(_ o: BodyID) -> Float { bedside(o).map { simd_distance_squared($0, p) } ?? .infinity }
            // Whoever is about to go off before all others, and out there. Then those in the infirmary, then the sick in their own beds and the wounded on their feet, whoever is nearest.
            if d.body == nil { let hurt = near(p, 14, r).filter { r.souls[$0]?[.village] == v && (r.people.being($0)?.health ?? 1) < 0.7 }, calls = (r.part(GiftsDomain.self).patients(v, r) + hurt).filter { $0 != id && r.isAlive($0) }
                let urgent = calls.filter { r.has(status: "brimming", $0) }
                d.body = urgent.min { (far($0), $0) < (far($1), $1) } ?? occupants[h]?.filter { $0 != id }.min() ?? calls.min { (far($0), $0) < (far($1), $1) } }
            guard let o = d.body, r.isAlive(o), let q = bedside(o) else { return .failed }; guard walk(id, q, within: 1.2, r) else { return .going }; guard busy(3, &d, r) else { return .going }
            guard r.part(GiftsDomain.self).treat(o, by: id, from: v, r) else { return .failed }; earn(id, 1, r); return .done
        case "towns.carter": return cart(id, p, t, &d, r)
        default: return .failed } }

    // MARK: Food
    /// The best the store has for him: a favourite, else what there is most of.
    func meal(for id: BodyID, _ s: Soul, _ v: Ref, _ r: Realm) -> Good? { let diet = r.diet(id); var best: (Float, Good)?; for g in Good.allCases { guard let n = r.groups[v]!.goods[g], n > 0, BodyFoods.suits(g, diet) else { continue }
            let x = Float(min(n, 40)) + (g == s.favouriteFood ? 60 : 0) + (g == .bread || g == .stew ? 25 : 0) - (g == .herbs || g == .garlic || g == .coffee || g == .tea || g == .sweets ? 30 : 0); if x > best?.0 ?? -.infinity { best = (x, g) } }; return best?.1 }
    /// One meal. The body part knows what each does to whom; without it, it only fills.
    func suits(_ g: Good, _ id: BodyID, _ r: Realm) -> Bool { g.isFood && BodyFoods.suits(g, r.diet(id)) }
    func eat(_ id: BodyID, _ g: Good, _ p: SIMD2<Float>, _ r: Realm) { if let feed = r.feeder { feed(id, g) } else { r.souls[id]!.needs[Need.food.rawValue] = min(1, r.souls[id]!.needs[Need.food.rawValue] + (g == .bread || g == .stew || g == .meat ? 0.7 : 0.5)); r.tell(Tiding(.ate, id, at: p, word: g.rawValue)) } }
    /// Grain goes to the mill by the sack and comes back as flour: four loaves where a fire alone makes three, one more from a bakery. A stone mill grinds twice as much at a time.
    private func bake(_ id: BodyID, _ t: Town, _ p: SIMD2<Float>, _ d: inout Doing, _ r: Realm) -> Pursuit { let v = t.id
        if d.phase == 0 || d.phase != 1 && loads[id] == nil { guard loads[id]?.good == .grain else { return bring(id, t, p, r) }; d.phase = 2; d.thing = 0 }
        guard let mill = d.thing != 0 && d.phase == 2 ? d.thing : find("mill", t, near: p, r), d.phase == 3 || works(mill, r) else { return bring(id, t, p, r) }
        if d.phase == 1 { if d.thing == 0 { d.thing = nearest(t.builds.filter { s in works(s, r) && ["store", "hall", "fire"].contains(r.structures[s]!.kind) }, p, r) ?? 0 }; guard works(d.thing, r) else { return .failed }; guard walk(id, door(d.thing, r), within: 1.2, r) else { return .going }
            let sacks = min(6 * (1 + r.structures[mill]!.tier), (r.groups[v]!.goods[.grain] ?? 0) - 2) / 2 * 2; guard sacks >= 2 else { return .failed }; r.groups[v]!.goods[.grain]! -= sacks; carry(id, .grain, sacks); d.thing = mill; d.phase = 2; return .going }
        if d.phase == 2 { d.thing = mill; guard walk(id, door(mill, r), within: 1.1, r) else { return .going }; guard busy(4, &d, r) else { return .going }; r.structures[mill]!.numbers["ground", default: 0] += Double(loads[id]!.count); d.thing = find("bakery", t, near: p, r) ?? find("fire", t, near: p, r) ?? 0; d.phase = 3; return .going }
        guard works(d.thing, r), let kitchen = r.structures[d.thing] else { return bring(id, t, p, r) }; guard walk(id, door(d.thing, r), within: 1.1, r) else { return .going }; guard busy(5, &d, r) else { return .going }
        let grain = loads[id]!.count; loads[id] = nil; t.got -= Self.feeds(.grain, grain); stock(v, .bread, grain / 2 * (kitchen.kind == "bakery" ? 5 : 4), r); earn(id, max(1, grain / 6), r); r.tell(Tiding(.made, id, at: p, word: Good.bread.rawValue)); return .done }
    /// What the cook can make of what there is.
    func recipe(_ v: Ref, _ r: Realm) -> (from: [Good: Int], to: Good, count: Int)? { let g = r.groups[v]!.goods; let all: [(from: [Good: Int], to: Good, count: Int)] = [([.grain: 2], .bread, 3), ([.meat: 1, .mushrooms: 1], .stew, 3), ([.fish: 2], .stew, 3), ([.meat: 1, .grain: 1], .stew, 3), ([.honey: 1, .grain: 1], .sweets, 2), ([.fruit: 2, .honey: 1], .sweets, 3), ([.herbs: 1], .tea, 2), ([.berries: 2, .herbs: 1], .coffee, 2), ([.milk: 1, .grain: 1], .stew, 3), ([.milk: 1, .mushrooms: 1], .stew, 3), ([.eggs: 1, .grain: 1], .sweets, 2)]
        return all.filter { x in x.from.allSatisfy { g[$0.key, default: 0] >= $0.value + ($0.key == .grain ? 2 : 0) } && g[x.to, default: 0] < 40 }.min { g[$0.to, default: 0] * $0.to.price < g[$1.to, default: 0] * $1.to.price } }

    // MARK: Trades with more steps
    /// Whether seed is worth throwing in this age. The shelves hold two years of bread: what ripens later than that feeds nobody in time, and the grain is better eaten.
    func sows(_ r: Realm) -> Bool { let crops = r.age.climate.crops; return crops > 0 && Self.ripens / Double(crops) < 2.5 * Realm.year }
    /// A child follows a cutter and takes the sheaves home, not the scythe.
    private func carrySheaves(_ id: BodyID, _ p: SIMD2<Float>, _ t: Town, _ r: Realm) -> Pursuit {
        if loads[id] != nil { return bring(id, t, p, r) }
        var best: BodyID?, nearest = Float.infinity
        for o in r.members[t.id] ?? [] where r.souls[o]?.isGrown == true && loads[o]?.isHarvest == true {
            guard let q = r.place(o) else { continue }
            let distance = simd_distance_squared(p, q)
            if distance < nearest { best = o; nearest = distance }
        }
        if let o = best, let q = r.place(o) {
            if walk(id, q, within: 1.3, r) { let sheaves = loads.removeValue(forKey: o); loads[id] = sheaves }
            return .going
        }
        guard let i = self.nearest(t.fields, p, r, where: { r.land[$0].growth == .wheat && r.land[$0].isRipe }) ?? t.fields.first(where: { r.land[$0].growth == .wheat && r.land[$0].isRipe }) else { return .done }
        _ = walk(id, r.land.middle(i), within: 1.3, r)
        return .going
    }
    private func farm(_ id: BodyID, _ s: Soul, _ p: SIMD2<Float>, _ t: Town, _ d: inout Doing, _ r: Realm) -> Pursuit {
        let v = t.id
        if r.hasSeasons {
            guard canWorkFields(id, s, r) else { return .failed }
            if !s.isGrown, t.isReaping { return carrySheaves(id, p, t, r) }
        }
        if d.phase == 9 || loads[id].map({ $0.count >= 16 || $0.isHarvest != true }) == true {
            release(id, &d); d.phase = 9
            let out = bring(id, t, p, r)
            if out == .done, t.isReaping { d.phase = 0; return .going }
            return out
        }
        let crops = sowsNow(r) && (!r.hasSeasons || !t.isReaping && (r.groups[v]!.numbers["seed"] ?? 0) > 0)
        func isRipe(_ i: Int) -> Bool { let g = r.land[i]; return g.cover == .field && g.growth == .wheat && g.isRipe && r.land.owner[i] == v }
        func isBare(_ i: Int) -> Bool { let g = r.land[i]; return crops && g.cover == .field && g.growth != .wheat && g.isFirm && !g.isIced && !g.isBuilt && r.land.owner[i] == v }
        func mayClear(_ i: Int) -> Bool { crops && t.fields.count < t.wantFields && (r.land[i].isFertile || r.land[i].isWooded) && r.land.owner[i] == v }
        // Someone else may have gleaned the tile, or snow fallen, during the walk.
        if d.tile >= 0, taken[d.tile] != id || !(isRipe(d.tile) || isBare(d.tile) || mayClear(d.tile)) { release(id, &d); d.until = 0 }
        if d.tile < 0 {
            guard let i = nearest(t.fields, p, r, where: isRipe) ?? nearest(t.fields, p, r, where: isBare) ?? (crops ? t.tillable.first { taken[$0] == nil && mayClear($0) } : nil) else {
                return loads[id] == nil ? .failed : bring(id, t, p, r)
            }
            take(i, id, &d)
        }
        // The crowd stops short of an occupied destination at 1.3. Work from the edge instead of waiting for the middle to clear.
        guard walk(id, r.land.middle(d.tile), within: 1.3, r) else { return .going }
        let i = d.tile, isWood = r.land[i].isWooded
        guard busy(isWood ? 3 : 1, &d, r) else { return .going }
        let reaped = isRipe(i)
        if reaped {
            let whole = sheaves(i, r), sheaf = s.traits.contains("greenheels") ? whole * 3 / 2 : whole
            carry(id, .grain, sheaf); loads[id]!.isHarvest = true
            if food(v, r) == 0, !(nearest(t.fields, p, r, where: { $0 != i && isRipe($0) }).map { simd_distance(r.land.middle($0), p) < 5 } ?? false) { d.phase = 9 }
            r.tell(Tiding(.harvested, id, at: r.land.middle(i), word: "grain"))
        } else {
            if isWood { if loads[id] == nil { carry(id, .wood, 3) } else { stock(v, .wood, 3, r) }; r.tell(Tiding(.harvested, id, at: r.land.middle(i), word: "tree")) }
            if r.land[i].cover != .field { t.fields.append(i); t.tillable.removeAll { $0 == i } }
        }
        let sow = crops && (!reaped || !r.hasSeasons)
        if sow && r.hasSeasons { r.groups[v]!.numbers["seed"]! -= 1; r.note("fields.sown") }
        t.rich.remove(i)
        if sow, r.groups[v]!.goods[.manure, default: 0] > 0 { r.groups[v]!.goods[.manure]! -= 1; t.rich.insert(i) }
        r.land.edit(i) { $0.cover = .field; $0.depth = 1; $0.char = 0; $0.growth = sow ? .wheat : .none; $0.stage = 0 }
        grown[i] = sow && r.hasSeasons ? 0 : nil
        release(id, &d)
        return .going
    }
    /// Whoever is so hungry that they eat from the ripe field at home brings in the rest of it.
    func glean(_ i: Int, by id: BodyID, _ r: Realm) { guard r.land[i].cover == .field, let v = r.souls[id]?[.village], v != 0, r.land.owner[i] == v, let t = towns[v] else { return }
        deliver(max(1, sheaves(i, r) - 1), t, r); grown[i] = nil; r.tell(Tiding(.harvested, id, at: r.land.middle(i), word: "grain")) }
    /// The hammer: what stands half built first, then what has cracks.
    private func hammer(_ id: BodyID, _ p: SIMD2<Float>, _ t: Town, _ d: inout Doing, _ r: Realm) -> Pursuit { if d.thing == 0 { let begun = t.builds.compactMap { r.structures[$0] }.filter { $0.health > 0 && $0.fire == 0 && $0.done < 1 }, new = begun.filter { $0.numbers["open"] != 1 }, due = new.isEmpty ? begun : new, furthest = due.map(\.done).max() ?? 0
            // Whatever nobody can use yet comes before what is only being enlarged, and of those the one that is furthest along.
            guard let s = nearest(due.filter { $0.done == furthest }.map(\.id), p, r) ?? nearest(t.builds.filter { r.structures[$0].map { $0.health > 0 && $0.fire == 0 && $0.health < 0.85 } ?? false }, p, r) else { return .failed }; d.thing = s }
        guard let x = r.structures[d.thing], x.health > 0, x.fire == 0, x.done < 1 || x.health < 1 else { return .done }; guard walk(id, door(d.thing, r), within: 1.3, r) else { return .going }
        // As much work as time has passed since the last blow, better with skill, slower for the slow. Whoever was away for longer has not been hammering.
        let work = Blueprint.all[x.kind]!.tiers[min(x.tier, Blueprint.all[x.kind]!.tiers.count - 1)].work, skill = Float(d.pace) * (r.isMade(id, "quickbuilders") ? 1.6 : r.isMade(id, "slowbuilders") ? 0.6 : 1); if d.until > r.time { return .going }; let spent = d.until > 0 ? Float(min(1, r.time - d.until + 0.3)) * 1.1 : 0.33; d.until = r.time + 0.3
        if x.done < 1 { let now = x.done + (r.isLaw("towns.instant") ? 1 : spent / work * skill); if now >= 1 { r.structures[x.id]!.health = 1; finish(x.id, id, r); earn(id, 3, r); r.souls[id]!.experience += 5; return .done }; r.structures[x.id]!.done = now } else { r.structures[x.id]!.health = min(1, x.health + spent / work * 1.5 * Float(d.pace)); if x.health >= 0.99 { earn(id, 1, r); return .done } }; return .going }
    /// Down there it is mostly stone, and what the land above promises.
    private func dig(_ id: BodyID, _ t: Town, _ p: SIMD2<Float>, _ r: Realm) { let near = t.ores.map { r.land[$0].growth }, x = r.dice.roll(); let g: Good = x < 0.6 ? .stone : x < 0.76 ? .copper : x < 0.9 ? .silicon : x < 0.95 ? (near.contains(.cobalt) ? .cobalt : .stone) : x < 0.985 ? (near.contains(.gold) ? .gold : .copper) : .moonstone; carry(id, g, g == .stone ? 6 : g == .copper || g == .silicon ? 3 : 1); if g == .moonstone { r.tell(Tiding(.discovered, id, at: p, word: g.rawValue)) } }
    /// Takes `share` of the fish around there, if there are any left.
    func fish(at p: SIMD2<Float>, _ share: Float) -> Bool { guard hasFish(at: p) else { return false }; let q = shoal(p); shoals[q] = max(0, shoals[q, default: 1] - share); return true }
    func hasFish(at p: SIMD2<Float>) -> Bool { shoals[shoal(p), default: 1] > 0.1 }
    /// Ruins worth taking apart: what the village will not raise again, and when wood or stone runs short whatever stands empty near by.
    func rubble(_ t: Town, _ r: Realm) -> [Ref] { let v = t.id, n = people(v, r).count, g = r.groups[v]!.goods, m = r.groups[v]!.middle, isBedded = t.beds >= Int(r.groups[v]!.numbers["adults"] ?? 0) + 3
        var out = t.builds.filter { s in guard let x = r.structures[s], x.health <= 0, !x.isFavourite else { return false }; let down = r.years - (x.numbers["fell"] ?? 0); return x.kind == "house" ? down >= 3 && (isBedded || t.isFull) : down >= (count(x.kind, t, r) < 1 ? 10 : 3) && count(x.kind, t, r) >= wanted(x.kind, n, v, r) }
        if !wild.isEmpty, g[.wood, default: 0] < 40 || g[.stone, default: 0] < 40 { let map = charted(r), here = r.land.index(m).map { map.land[$0] }
            out += wild.filter { s in guard let x = r.structures[s], x.health <= 0, !x.isFavourite, x.numbers["of"] != nil || x.group != 0, simd_distance(x.middle, m) < 30, r.land.index(door(s, r)).map({ map.land[$0] }) == here else { return false }; return g[isBurnable(x) ? .wood : .stone, default: 0] < 40 } }
        return out }
    /// A tile on or near the village's land with gear lying on it that is still good for something.
    func treasure(_ t: Town, near p: SIMD2<Float>, _ r: Realm) -> Int? { let gifts = r.part(GiftsDomain.self); guard !gifts.lying.isEmpty else { return nil }; let m = r.groups[t.id]!.middle, map = charted(r), here = r.land.index(m).map { map.land[$0] }; var best: (Float, Int)?
        for (i, kept) in gifts.lying { let o = r.land.owner[i]; guard taken[i] == nil, map.land[i] == here, o == t.id || o == 0 && simd_distance(r.land.middle(i), m) < 25, kept.contains(where: { (r.items[$0]?.wear ?? 0) > 0.1 }) else { continue }
            let e = simd_distance_squared(r.land.middle(i), p); if let best, (e, i) >= best { continue }; best = (e, i) }
        return best?.1 }
    private func hunt(_ id: BodyID, _ p: SIMD2<Float>, _ t: Town, _ d: inout Doing, _ r: Realm) -> Pursuit { if loads[id] != nil { return bring(id, t, p, r) }; if d.phase == 1 || d.phase == 6 { return lead(id, t, &d, r) }
        // Supper that would win is left alone, however empty the store. A rhino is nine meals and no hunter.
        if d.body == nil { guard simd_distance(p, r.groups[t.id]!.middle) < 45 else { return .failed }; let mine = might(id, r), game = near(p, 22, r).filter { o in r.has(o, tag: .beast) && r.souls[o]?[.village] ?? 0 == 0 && r.souls[o]?.isGrown == true && r.regard(id, o) < 0.3 && !r.souls[o]!.isFavourite && !r.isKept(o) }.filter { mine > might($0, r) * 0.6 }.sorted { a, b in (simd_distance(r.place(a) ?? p, p), a) < (simd_distance(r.place(b) ?? p, p), b) }
            d.body = game.first { !isSpared($0, r) } ?? (t.needed.contains("hunter") ? game.first : nil)
            guard d.body != nil else { if r.groups[t.id]!.numbers["game"] != nil { r.groups[t.id]!.numbers["game"] = nil; r.cheer(id, -0.05, "No tracks but mine. We have eaten this place quiet.") }; return .failed }; r.groups[t.id]!.numbers["game"] = r.years
            // With a free place in the fold and something in the pot, a cow is worth more than one supper.
            if let x = d.body, penRoom(t.id, r) > 0, !t.needed.contains("hunter"), r.part(LifeDomain.self).canKeep(x, for: t.id, r) { d.phase = 1; return .going } }
        let prey = d.body!; func bag() { t.got += Self.feeds(Lore.species[r.souls[prey]?.species ?? ""]?.drops ?? [:]) }; guard r.isAlive(prey), let q = r.place(prey) else { bag(); return .done }; r.people.order(id, .attack(prey))
        // Whoever carries a bow shoots with that one, and waits for a clear line. A second arrow out of thin air would not.
        let hasBow = r.souls[id]?.items[.weapon].flatMap { r.items[$0] }.map { $0.wear > 0 && Things.handling[$0.kind]?.shot != nil } ?? false, isBow = r.stats(id)[.warfare] > 12
        guard simd_distance(p, q) < (hasBow ? 8 : isBow ? 5 : 1.3) else { return r.time - d.began > 40 ? .failed : .going }; if hasBow || d.until > r.time { return .going }; d.until = r.time + Realm.duration(0.9)
        let damage = max(8, r.stats(id)[.damage])
        if isBow { r.send(.arrow, by: id, at: prey, effect: .arrow(damage)) }
        else { r.harm(prey, damage, .bite, by: id) }
        // Life deposits the prey’s drops once, on the kill event.
        if r.isAlive(prey) { return .going }; bag(); return .done }
    /// The last of their kind and mothers with young are left alone, unless the store is empty.
    private func isSpared(_ o: BodyID, _ r: Realm) -> Bool { guard let s = r.souls[o], let q = r.place(o) else { return true }; return r.part(LifeDomain.self).isScarce(s.species) || near(q, 3, r).contains { r.souls[$0]?.species == s.species && r.souls[$0]?.isGrown == false } }
    /// Use a working wet building or a safe bank. A fisher's reservation doesn't block a bucket.
    func waterForFire(_ id: BodyID, at p: SIMD2<Float>, _ r: Realm) -> SIMD2<Float>? {
        guard let v = r.souls[id]?[.village], let t = towns[v] else { return nil }
        var source: SIMD2<Float>?, best = Float.infinity
        func consider(_ q: SIMD2<Float>) {
            let distance = simd_distance_squared(q, p)
            guard distance < best, let i = r.land.index(q), r.land[i].isFirm, r.land[i].fire == 0 else { return }
            source = q; best = distance
        }
        for s in t.builds {
            guard let x = r.structures[s], x.fire == 0, works(s, r), Lore.find(.building, x.kind)?.tags.contains(.wet) == true else { continue }
            consider(door(s, r))
        }
        for i in t.shore {
            var wet = false
            r.land.around(i) { if r.land[$0].soil.isSea && !r.land[$0].isIced { wet = true } }
            if wet { consider(r.land.middle(i)) }
        }
        return source
    }
    private func quench(_ id: BodyID, _ p: SIMD2<Float>, _ t: Town, _ d: inout Doing, _ r: Realm) -> Pursuit {
        guard t.isAlarmed, let soul = r.souls[id], soul.job == "firefighter", canFightFire(id, soul, r) else { return .done }
        t.flames.removeAll { r.land[$0].fire == 0 }
        let hot = (t.builds + t.boats).filter { r.structures[$0]?.fire ?? 0 > 0 }; guard !hot.isEmpty || !t.flames.isEmpty else { return .done }
        if d.phase == 0 {
            if let q = waterForFire(id, at: p, r) {
                if walk(id, q, within: 1.2, run: true, r) { d.phase = 1 }
                return .going
            }
            d.phase = 2
        }
        let s = nearest(hot, p, r), tile = s == nil ? t.flames.min { simd_distance_squared(r.land.middle($0), p) < simd_distance_squared(r.land.middle($1), p) } : nil, goal = s.map { r.structures[$0]!.middle } ?? r.land.middle(tile!), size = s.map { (r.structures[$0]!.high.x - r.structures[$0]!.low.x) / 2 } ?? 0
        if d.phase == 2 {
            let tooHot = s.map { r.structures[$0]!.fire > 0.5 } ?? (r.land[tile!].fire > 127)
            if tooHot {
                let away = p - goal, distance = simd_length(away)
                if distance < 5 + size {
                    let dir = distance > 0 ? away / distance : SIMD2<Float>(1, 0)
                    return walk(id, goal + dir * (6 + size), run: true, r) ? .done : .going
                }
                return .failed
            }
        }
        guard walk(id, goal, within: 2 + size, run: true, r) else { return .going }; guard busy(d.phase == 2 ? 1.2 : 0.4, &d, r) else { return .going }
        let wet = d.phase == 1; if let s { let fire = r.structures[s]!.fire; r.structures[s]!.fire = max(0, fire - (wet ? 0.4 : 0.16)); if r.structures[s]!.fire == 0 { r.souls[id]!.renown += 1; r.cheer(id, 0.1, "We saved it. Most of it.") } }
        let touched = s.map { covers(r.structures[$0]!, r) } ?? [tile!]
        for i in wet ? touched + r.land.under(goal, Brush(radius: 2)) : touched where wet || r.land[i].fire <= 127 { r.land.edit(i) { $0.fire = 0; $0.heat = min($0.heat, 10); if wet { $0.water = max($0.water, 30) } } }; t.flames.removeAll { r.land[$0].fire == 0 }; d.phase = 0; earn(id, 1, r); return .going }
    /// From each door to the fire, over free ground: the tiles that still lack a road.
    func roadsWanted(_ t: Town, _ r: Realm) -> [Int] { guard custom(t.id, "roads", r) ?? 1 > 0 || t.builds.contains(where: { r.structures[$0]?.kind == "hall" && r.structures[$0]!.tier > 0 }) else { return [] }; t.paths.removeAll { !r.land[$0].isFirm || r.land[$0].isBuilt || r.land[$0].cover != .none }; guard t.paths.isEmpty, let goal = r.land.index(r.groups[t.id]!.middle) else { return t.paths }
        // One flood from the fire over the village's own land, then each door walks back along it.
        let l = r.land; var from: [Int: Int] = [goal: goal], ring = [goal]; while !ring.isEmpty { var next: [Int] = []; for i in ring { l.around(i) { n in guard from[n] == nil, l.owner[n] == t.id, l[n].isFirm, !l[n].isBuilt || l.owner[n] == t.id && n == goal, l[n].cover != .field else { return }; from[n] = i; next.append(n) } }; ring = next }
        for s in t.builds { guard let x = r.structures[s], x.done >= 1, x.kind != "fire", x.kind != "dummy", var i = l.index(door(s, r)), from[i] != nil else { continue }; var path: [Int] = []; while i != goal, path.count < 200 { if l[i].cover == .none { path.append(i) }; i = from[i]! }; if !path.isEmpty { t.paths = path; return path } }; return [] }
    func shoal(_ p: SIMD2<Float>) -> Int { Int((p.x / 8).rounded(.down)) &* 4096 &+ Int((p.y / 8).rounded(.down)) }
}
