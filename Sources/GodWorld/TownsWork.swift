import Foundation
import simd
import VoxelEngine
import WorldSim

// What people of a village do with their day, each from first step to last.

extension TownsDomain {
    public func pursue(_ urge: UrgeID, _ id: BodyID, _ r: Realm) -> Pursuit { guard let s = r.souls[id], let p = r.place(id) else { return .failed }
        var d = doing[id] ?? Doing(urge: urge, began: r.time, seen: r.time); if d.urge != urge { release(id, &d); d = Doing(urge: urge, began: r.time, seen: r.time) }; d.seen = r.time
        let isLong = ["towns.sleep", "towns.nap", "towns.board", "towns.settle", "towns.miner", "towns.carter", "towns.found"].contains(urge); if !isLong, r.time - d.began > 75 { release(id, &d); doing[id] = nil; return .failed }
        let out: Pursuit = urge == "towns.found" ? home(id, s, p, &d, r) : urge == "towns.board" || urge == "towns.settle" ? march(id, p, r) : towns[s[.village]].map { act(urge, id, s, p, $0, &d, r) } ?? .failed
        if out == .going { doing[id] = d } else { release(id, &d); doing[id] = nil; leave(id, r) }; return out }
    private func release(_ id: BodyID, _ d: inout Doing) { if taken[d.tile] == id { taken[d.tile] = nil }; d.tile = -1 }
    private func take(_ i: Int, _ id: BodyID, _ d: inout Doing) { release(id, &d); d.tile = i; taken[i] = id; d.phase = 0 }
    /// Goes there; true once arrived.
    func walk(_ id: BodyID, _ to: SIMD2<Float>, within: Float = 0.9, run: Bool = false, _ r: Realm) -> Bool { guard let p = r.place(id) else { return false }; if simd_distance(p, to) <= within { r.people.order(id, .stay); return true }; let f = r.people.footing(near: to); if simd_distance(p, SIMD2(f?.x ?? to.x, f?.y ?? to.y)) < 0.45 { r.people.order(id, .stay); return true }; r.people.order(id, .go(f ?? SIMD3(to, 0), run: run)); return false }
    /// Works on the spot for a while; true when the time is up.
    private func busy(_ seconds: Double, _ d: inout Doing, _ r: Realm) -> Bool { if d.until == 0 { d.until = r.time + seconds; return false }; if r.time < d.until { return false }; d.until = 0; return true }
    private func carry(_ id: BodyID, _ g: Good, _ n: Int) { if let l = loads[id], l.good == g { loads[id]!.count += n } else { loads[id] = Load(good: g, count: n) } }
    /// Brings what is carried to the nearest store.
    private func bring(_ id: BodyID, _ t: Town, _ p: SIMD2<Float>, _ r: Realm) -> Pursuit { guard let l = loads[id] else { return .done }; guard let s = nearest(t.builds.filter { s in r.structures[s].map { ["store", "hall", "fire", "mill"].contains($0.kind) && $0.health > 0 && $0.done >= 1 } ?? false }, p, r) else { return .failed }
        guard walk(id, door(s, r), r) else { return .going }; stock(t.id, l.good, l.count, r); loads[id] = nil; earn(id, 1, r); r.tell(Tiding(.gave, id, at: p, amount: Float(l.count), word: l.good.rawValue, subject: .group(t.id))); return .done }

    // MARK: Without a village
    /// Somebody without a village looks for one of his kind near by, or lights a fire of his own.
    private func home(_ id: BodyID, _ s: Soul, _ p: SIMD2<Float>, _ d: inout Doing, _ r: Realm) -> Pursuit { guard s[.village] == 0, s.isGrown, isThinker(id, r), r.people.being(id)?.home == nil else { return .failed }
        if d.phase == 0 { let map = charted(r), here = r.land.index(p).map { map.land[$0] } ?? 0; func reach(_ q: SIMD2<Float>) -> Bool { r.land.index(q).map { map.land[$0] == here } ?? false }
            var best: Ref = 0, far: Float = 45; for v in order { guard let g = r.groups[v], g.ended == nil, reach(g.middle) else { continue }
                let distance = simd_distance(g.middle, p); guard distance - 10 < far else { continue }
                // A deserted village no longer runs its famine check. Corpses cannot refuse settlers.
                let folk = people(v, r)
                guard folk.isEmpty || g.numbers["famine"] == nil, folk.count < 12 || g.numbers["room", default: 0] > 0, welcomes(s, to: v, among: folk, r) else { continue }
                let e = distance - (folk.count < 10 ? 10 : 0); if e < far { far = e; best = v } }
            if best != 0 { d.thing = best; d.phase = 1 } else { var spot: (Float, Int)?; for _ in 0..<14 { let a = r.dice.roll() * 2 * .pi, q = p + SIMD2(cos(a), sin(a)) * r.dice.roll() * 22; if let i = r.land.index(q), reach(q), let w = worth(i, for: s.species, by: id, r) { let n = w - simd_distance(q, p) * 0.4; if n > spot?.0 ?? -.infinity { spot = (n, i) } } }; guard let spot else { return .failed }; d.tile = spot.1; d.phase = 2 } }
        if d.phase == 1 { guard let g = r.groups[d.thing], g.ended == nil else { return .failed }; guard walk(id, g.middle, within: 3, r) else { return r.time - d.began > 150 ? .failed : .going }; let was = people(d.thing, r).isEmpty; r.join(id, .village, d.thing); r.cheer(id, 0.2, "They made room at the fire."); if was { r.record("\(g.name) has people again. The first thing they did was light the fire.", at: g.middle, of: .group(g.id)) }; return .done }
        guard walk(id, r.land.middle(d.tile), within: 1.2, r) else { return r.time - d.began > 90 ? .failed : .going }; guard worth(d.tile, for: s.species, by: id, r) != nil, settle(id, at: r.land.middle(d.tile), r) != nil else { return .failed }; r.cheer(id, 0.3, "Here. This is the place."); return .done }

    // MARK: In a village
    private func act(_ urge: UrgeID, _ id: BodyID, _ s: Soul, _ p: SIMD2<Float>, _ t: Town, _ d: inout Doing, _ r: Realm) -> Pursuit { let v = t.id
        /// To a building of a kind, and in.
        func into(_ kind: String, _ seconds: Double, _ out: () -> Void = {}) -> Pursuit { if d.thing == 0 { guard let b = find(kind, t, near: p, r) else { return .failed }; d.thing = b }; guard works(d.thing, r), r.structures[d.thing]!.fire == 0 else { return .failed }; if d.phase == 0 { guard walk(id, door(d.thing, r), r) else { return .going }; enter(id, d.thing, urge, r); d.phase = 1 }; guard busy(seconds, &d, r) else { return .going }; out(); return .done }
        func beside(_ kind: String, _ seconds: Double, _ out: () -> Void) -> Pursuit { if d.thing == 0 { guard let b = find(kind, t, near: p, r) else { return .failed }; d.thing = b }; guard works(d.thing, r) else { return .failed }; guard walk(id, door(d.thing, r), within: 1.1, r) else { return .going }; guard busy(seconds, &d, r) else { return .going }; out(); return .done }
        /// To a tile of a list, some work there, again and again until the arms are full.
        func pick(_ list: [Int], _ seconds: Double, full: Int, where ok: @escaping (Int) -> Bool, _ get: (Int) -> Void) -> Pursuit { if d.phase == 9 || (loads[id]?.count ?? 0) >= full { release(id, &d); d.phase = 9; return bring(id, t, p, r) }
            if d.tile < 0 { guard let i = nearest(list, p, r, where: ok) else { if loads[id] == nil { return .failed }; d.phase = 9; return .going }; take(i, id, &d) }; guard ok(d.tile) else { release(id, &d); return .going }; guard walk(id, r.land.middle(d.tile), within: 1.05, r) else { if r.time - d.began > 60 { d.phase = 9 }; return .going }; guard busy(seconds, &d, r) else { return .going }; get(d.tile); release(id, &d)
            if let load = loads[id], load.good.isFood && food(v, r) == 0 || load.good == .wood && (r.groups[v]?.goods[.wood] ?? 0) < 3 { d.phase = 9 }
            return .going }
        switch urge {
        case "towns.eat": guard let g = meal(for: id, s, v, r) else { return .failed }; if d.thing == 0 { d.thing = nearest(t.builds.filter { s in works(s, r) && ["store", "hall", "fire", "bakery", "market"].contains(r.structures[s]!.kind) }, p, r) ?? 0 }; guard d.thing != 0 else { return .failed }; guard walk(id, door(d.thing, r), within: 1.2, r) else { return .going }; guard busy(1.5, &d, r) else { return .going }
            r.groups[v]!.goods[g]! -= 1; if s.loot > 0, s.isGrown, s.office.isEmpty, s.needs[Need.food.rawValue] > 0.15 { r.souls[id]!.loot -= 1; r.groups[v]!.money += 1 }; eat(id, g, p, r); return .done
        case "towns.sleep", "towns.nap": if d.thing == 0 { d.thing = s.home }; guard d.thing != 0, works(d.thing, r) else { return .failed }; if d.phase == 0 { guard walk(id, door(d.thing, r), r) else { return r.time - d.began > 60 ? .failed : .going }; enter(id, d.thing, urge, r); d.phase = 1; if r.thinker != nil { r.afflict(id, "asleep", for: 30) } }
            if r.thinker == nil { r.souls[id]!.needs[Need.sleep.rawValue] = min(1, s.needs[Need.sleep.rawValue] + 0.012) }; let isMorning = urge == "towns.nap" ? r.isNight : !r.isNight; return s.needs[Need.sleep.rawValue] >= 0.98 || isMorning && s.needs[Need.sleep.rawValue] > 0.5 ? .done : .going
        case "towns.mend": return find("infirmary", t, near: p, r) != nil ? into("infirmary", 12) : s.home != 0 && works(s.home, r) ? { d.thing = s.home; return into("house", 12) { r.mend(id, 10) } }() : .failed
        case "towns.warm": if d.thing == 0, s.home != 0, works(s.home, r) { d.thing = s.home }; return d.thing != 0 && r.structures[d.thing]?.kind != "fire" ? into("house", 9) : beside("fire", 9) {}
        case "towns.pray": return into("temple", 7) { r.souls[id]!.needs[Need.belief.rawValue] = 1; r.cheer(id, 0.08, "It is good to have told somebody.") }
        case "towns.study": return into("library", 10) { r.tell(Tiding(.learned, id, at: p)); r.souls[id]!.experience += 3 }
        case "towns.train": return beside("dummy", 6) { r.souls[id]!.experience += 2; if r.dice.roll() < 0.05 { r.batter(d.thing, 0.15, by: id) } }
        case "towns.sit": return beside("fire", 8 + Double(r.dice.below(6))) { r.souls[id]!.needs[Need.company.rawValue] = min(1, s.needs[Need.company.rawValue] + 0.3); if let o = near(p, 2.5, r).first(where: { $0 != id }) { r.feel(id, for: o, 0.05); r.tell(Tiding(.talked, id, by: o, at: p)) } }
        case "towns.drink": return beside("well", 3) { r.souls[id]!.puff = 1; r.souls[id]!.spark = min(1, s.spark + 0.3); r.cheer(id, 0.03, "Cold, and free.") }
        case "towns.shop": guard s.loot >= 5 else { return .failed }; return beside("market", 6) { let treats: [Good] = [.sweets, .tea, .coffee, .honey, .cloth, .fruit]; let g = r.groups[v]!.goods; guard let x = treats.first(where: { g[$0, default: 0] > 2 && $0.price <= s.loot }) else { return }; r.groups[v]!.goods[x]! -= 1; r.groups[v]!.money += x.price; r.souls[id]!.loot -= x.price; r.cheer(id, 0.12, "Bought myself something nice."); if x.isFood { eat(id, x, p, r) } }
        case "towns.stroll": if d.tile < 0 { let near = t.roads.isEmpty ? t.zone : t.roads.sorted(); guard let i = r.dice.pick(near), r.land[i].isFirm, !r.land[i].isBuilt else { return .failed }; d.tile = i }; guard walk(id, r.land.middle(d.tile), r) else { return .going }; return busy(2, &d, r) ? .done : .going
        case "towns.claim": if d.tile < 0 { guard t.zone.count < 170 + Int(Double(people(v, r).count) * 16 * (custom(v, "claims", r) ?? 1)) else { return .failed }; let m = r.groups[v]!.middle; guard let i = t.edge.filter({ !r.land[$0].isBuilt }).map({ ($0, simd_distance(r.land.middle($0), m) + r.dice.roll() * 3) }).min(by: { $0.1 < $1.1 })?.0 else { return .failed }; d.tile = i }
            guard walk(id, r.land.middle(d.tile), within: 1.2, r) else { return .going }; guard busy(2, &d, r) else { return .going }; let before = t.zone.count; grant(v, around: d.tile, 2, r); if t.zone.count > before { r.tell(Tiding(.claimed, id, at: p, amount: Float(t.zone.count - before), subject: .group(v))); r.souls[id]!.experience += 1 }; d.tile = -1; return .done
        case "towns.quench": return quench(id, p, t, &d, r)
        case "towns.builder": return hammer(id, p, t, &d, r)
        case "towns.farmer": return farm(id, s, p, t, &d, r)
        case "towns.woodcutter": return pick(t.trees, 3, full: 12) { i in let g = r.land[i]; return g.growth == .tree && g.stage >= 100 && !g.isBuilt } _: { i in carry(id, .wood, r.land[i].stage >= 200 ? 4 : 3); r.land.edit(i) { $0.stage = 0; if $0.biome == .none { $0.growth = .tree } else { $0.growth = .none } }; r.tell(Tiding(.harvested, id, at: r.land.middle(i), word: "tree")) }
        case "towns.gatherer": return pick(t.fruit, 2, full: 8) { i in [.fruit, .mushroom].contains(r.land[i].growth) } _: { i in let isMushroom = r.land[i].growth == .mushroom, g: Good = isMushroom ? .mushrooms : i % 2 == 0 ? .fruit : .berries; if let c = loads[id], c.good != g { stock(v, c.good, c.count, r); loads[id] = nil }; carry(id, g, 3); r.land.edit(i) { $0.growth = isMushroom ? .none : .bush; $0.stage = 0 }; r.tell(Tiding(.harvested, id, at: r.land.middle(i), word: g.rawValue)) }
        case "towns.herbalist": return pick(t.herbs, 2, full: 5) { i in [.flower, .bush, .grass].contains(r.land[i].growth) } _: { i in carry(id, r.land[i].biome == .clovehill ? .garlic : .herbs, 1); if r.land[i].growth != .bush { r.land.edit(i) { $0.growth = .grass; $0.stage = 0 } } }
        case "towns.digger": return pick(t.ores, 4, full: 6) { i in r.land[i].isOre } _: { i in let g: Good = switch r.land[i].growth { case .copper: .copper; case .silicon: .silicon; case .gold: .gold; case .cobalt: .cobalt; case .moonstone: .moonstone; default: .stone }; if let c = loads[id], c.good != g { stock(v, c.good, c.count, r); loads[id] = nil }; carry(id, g, g == .stone ? 3 : 1); r.land.edit(i) { if $0.stage > 24 { $0.stage -= 24 } else { $0.growth = .none; $0.stage = 0 } } }
        case "towns.miner": if d.phase == 9 { return bring(id, t, p, r) }; if loads[id] != nil, d.phase == 0 { d.phase = 9; return .going }; let out = into("mine", 18) { dig(id, t, p, r) }; if out == .done { leave(id, r); d.phase = 9; d.until = 0; return .going }; return out
        case "towns.fisher": return pick(t.shore, 6, full: 4) { i in r.land[i].isFirm && self.shoals[self.shoal(r.land.middle(i)), default: 1] > 0.1 } _: { i in let q = shoal(r.land.middle(i)); shoals[q] = max(0, shoals[q, default: 1] - 0.05); carry(id, .fish, 2); r.tell(Tiding(.harvested, id, at: r.land.middle(i), word: "fish")) }
        case "towns.hunter": return hunt(id, p, t, &d, r)
        case "towns.beekeeper": return loads[id] != nil ? bring(id, t, p, r) : beside("apiary", 5) { carry(id, .honey, min(4, 1 + t.flowers / 8)); d.thing = 0 } == .done ? .going : loads[id] == nil && find("apiary", t, near: p, r) == nil ? .failed : .going
        case "towns.cook": guard r.isLaw("body.hunger") else { return .failed }; let what = recipe(v, r); guard let what else { return .failed }; return beside(find("bakery", t, near: p, r) != nil ? "bakery" : "fire", 5) { for (g, n) in what.from { r.groups[v]!.goods[g, default: 0] -= n }; stock(v, what.to, find("bakery", t, near: p, r) != nil ? what.count + 1 : what.count, r); earn(id, 1, r); r.tell(Tiding(.made, id, at: p, word: what.to.rawValue)) }
        case "towns.smith": let g = r.groups[v]!.goods; let ways: [([Good: Int], Good)] = [([.copper: 2], .brass), ([.silicon: 2], .glass), ([.hide: 1], .cloth)]; let made: (from: [Good: Int], to: Good)? = ways.filter { a in a.0.allSatisfy { g[$0.key, default: 0] >= $0.value } }.min { g[$0.1, default: 0] < g[$1.1, default: 0] }.map { (from: $0.0, to: $0.1) }; guard let made, g[made.to, default: 0] < 24 else { return .failed }
            return beside("smithy", 6) { pay(v, made.from, r); stock(v, made.to, 1, r); earn(id, 2, r); r.tell(Tiding(.made, id, at: p, word: made.to.rawValue)) }
        case "towns.roadmaker": if d.tile < 0 { guard let i = nearest(roadsWanted(t, r), p, r) else { return .failed }; take(i, id, &d) }; guard walk(id, r.land.middle(d.tile), within: 1, r) else { return .going }; guard busy(1.5, &d, r) else { return .going }; let i = d.tile; if r.land[i].isFirm, !r.land[i].isBuilt, r.land[i].cover == .none { r.land.edit(i) { $0.cover = .road; $0.depth = 1; $0.growth = .none; $0.stage = 0 }; t.roads.insert(i) }; release(id, &d); return .done
        case "towns.cleaner": if loads[id] != nil { return bring(id, t, p, r) }; if d.thing == 0 { guard let x = nearest(t.builds.filter { r.structures[$0]?.health ?? 1 <= 0 }, p, r) else { return .failed }; d.thing = x }; guard let x = r.structures[d.thing], x.health <= 0 else { return .failed }; guard walk(id, door(x.id, r), within: 1.2, r) else { return .going }; guard busy(9, &d, r) else { return .going }
            // What can be raised again within a few years is left standing for the builders.
            if r.years - (x.numbers["fell"] ?? 0) < 3, x.kind == "house" || x.kind == "hall" || x.kind == "store" { return .done }; clear(x.id, r); carry(id, isBurnable(x) ? .wood : .stone, 3); return .going
        case "towns.mucker": if d.phase == 9 { return bring(id, t, p, r) }; guard r.groups[v]!.numbers["muck", default: 0] >= 2 else { return .failed }; return beside(s.home != 0 ? "house" : "fire", 4) { let n = min(4, Int(r.groups[v]!.numbers["muck"]!)); r.groups[v]!.numbers["muck"]! -= Double(n); carry(id, .manure, n); if let i = r.land.index(p) { for k in r.land.under(p, Brush(radius: 2)) + [i] { if r.land[k].taint > 0 { r.land.edit(k) { $0.taint = $0.taint > 60 ? $0.taint - 60 : 0 } } } } } == .done ? { d.phase = 9; return .going }() : .going
        case "towns.healer": guard let h = find("infirmary", t, near: p, r) else { return .failed }; if d.body == nil { d.body = occupants[h]?.min() ?? near(p, 14, r).first { $0 != id && r.souls[$0]?[.village] == v && ((r.people.being($0)?.health ?? 1) < 0.7 || r.souls[$0]!.statuses["sick"] != nil) } }; guard let o = d.body, r.isAlive(o), let q = inside[o] != nil ? door(h, r) : r.place(o) else { return .failed }
            guard walk(id, q, within: 1.2, r) else { return .going }; guard busy(3, &d, r) else { return .going }; let hasHerbs = r.groups[v]!.goods[.herbs, default: 0] > 0; if hasHerbs { r.groups[v]!.goods[.herbs]! -= 1; r.cure(o, "sick"); r.cure(o, "poisoned"); r.cure(o, "bleeding") }; r.mend(o, hasHerbs ? 35 : 12); r.feel(o, for: id, 0.15); r.tell(Tiding(.healed, o, by: id, at: q)); earn(id, 1, r); return .done
        case "towns.carter": return cart(id, p, t, &d, r)
        default: return .failed } }

    // MARK: Food
    /// The best the store has for him: a favourite, else what there is most of.
    func meal(for id: BodyID, _ s: Soul, _ v: Ref, _ r: Realm) -> Good? { let diet = r.diet(id); var best: (Float, Good)?; for g in Good.allCases { guard let n = r.groups[v]!.goods[g], n > 0, BodyFoods.suits(g, diet) else { continue }
            let x = Float(min(n, 40)) + (g == s.favouriteFood ? 60 : 0) + (g == .bread || g == .stew ? 25 : 0) - (g == .herbs || g == .garlic || g == .coffee || g == .tea || g == .sweets ? 30 : 0); if x > best?.0 ?? -.infinity { best = (x, g) } }; return best?.1 }
    /// One meal. The body part knows what each does to whom; without it, it only fills.
    func suits(_ g: Good, _ id: BodyID, _ r: Realm) -> Bool { g.isFood && BodyFoods.suits(g, r.diet(id)) }
    func eat(_ id: BodyID, _ g: Good, _ p: SIMD2<Float>, _ r: Realm) { if let feed = r.feeder { feed(id, g) } else { r.souls[id]!.needs[Need.food.rawValue] = min(1, r.souls[id]!.needs[Need.food.rawValue] + (g == .bread || g == .stew || g == .meat ? 0.7 : 0.5)); r.tell(Tiding(.ate, id, at: p, word: g.rawValue)) } }
    private func recipe(_ v: Ref, _ r: Realm) -> (from: [Good: Int], to: Good, count: Int)? { let g = r.groups[v]!.goods; let all: [(from: [Good: Int], to: Good, count: Int)] = [([.grain: 2], .bread, 3), ([.meat: 1, .mushrooms: 1], .stew, 3), ([.fish: 2], .stew, 3), ([.meat: 1, .grain: 1], .stew, 3), ([.honey: 1, .grain: 1], .sweets, 2), ([.fruit: 2, .honey: 1], .sweets, 3), ([.herbs: 1], .tea, 2), ([.berries: 2, .herbs: 1], .coffee, 2)]
        return all.filter { x in x.from.allSatisfy { g[$0.key, default: 0] >= $0.value + ($0.key == .grain ? 2 : 0) } && g[x.to, default: 0] < 40 }.min { g[$0.to, default: 0] * $0.to.price < g[$1.to, default: 0] * $1.to.price } }

    // MARK: Trades with more steps
    private func farm(_ id: BodyID, _ s: Soul, _ p: SIMD2<Float>, _ t: Town, _ d: inout Doing, _ r: Realm) -> Pursuit { let v = t.id; if d.phase == 9 || loads[id].map({ $0.count >= 16 || $0.good != .grain }) == true { release(id, &d); d.phase = 9; return bring(id, t, p, r) }
        func isRipe(_ i: Int) -> Bool { let g = r.land[i]; return g.cover == .field && g.growth == .wheat && g.stage >= 200 }; func isBare(_ i: Int) -> Bool { let g = r.land[i]; return g.cover == .field && g.growth != .wheat && g.isFirm && !g.isIced }
        if d.tile < 0 { guard let i = nearest(t.fields, p, r, where: isRipe) ?? nearest(t.fields, p, r, where: isBare) ?? (t.fields.count < t.wantFields ? t.tillable.first { taken[$0] == nil && r.land[$0].isFertile && r.land.owner[$0] == v } : nil) else { if loads[id] == nil { return .failed }; d.phase = 9; return .going }; take(i, id, &d) }
        guard walk(id, r.land.middle(d.tile), within: 0.8, r) else { return .going }; guard busy(1, &d, r) else { return .going }; let i = d.tile; if isRipe(i) { carry(id, .grain, s.traits.contains("greenheels") ? 6 : 4); if food(v, r) == 0 { d.phase = 9 }; r.tell(Tiding(.harvested, id, at: r.land.middle(i), word: "grain")) } else { guard r.land[i].isFirm, !r.land[i].isBuilt else { release(id, &d); return .going }; if r.land[i].cover != .field { t.fields.append(i); t.tillable.removeAll { $0 == i } } }
        t.rich.remove(i); if r.groups[v]!.goods[.manure, default: 0] > 0, r.dice.roll() < 0.5 { r.groups[v]!.goods[.manure]! -= 1; t.rich.insert(i) }; r.land.edit(i) { $0.cover = .field; $0.depth = 1; $0.char = 0; $0.growth = .wheat; $0.stage = 0 }; release(id, &d); return .going }
    /// The hammer: what stands half built first, then what has cracks.
    private func hammer(_ id: BodyID, _ p: SIMD2<Float>, _ t: Town, _ d: inout Doing, _ r: Realm) -> Pursuit { if d.thing == 0 { let open = t.builds.filter { r.structures[$0].map { $0.health > 0 && $0.fire == 0 && $0.done < 1 } ?? false }; guard let s = nearest(open, p, r) ?? nearest(t.builds.filter { r.structures[$0].map { $0.health > 0 && $0.fire == 0 && $0.health < 0.85 } ?? false }, p, r) else { return .failed }; d.thing = s }
        guard let x = r.structures[d.thing], x.health > 0, x.fire == 0, x.done < 1 || x.health < 1 else { return .done }; guard walk(id, door(d.thing, r), within: 1.3, r) else { return .going }
        // The mind asks about three times a second: a third of a second of work, better with skill, slower for the slow.
        let work = Blueprint.all[x.kind]!.tiers[min(x.tier, Blueprint.all[x.kind]!.tiers.count - 1)].work, skill = (1 + r.stats(id)[.wits] / 60) * (r.isMade(id, "quickbuilders") ? 1.6 : r.isMade(id, "slowbuilders") ? 0.6 : 1); if d.until > r.time { return .going }; d.until = r.time + 0.3
        if x.done < 1 { let now = x.done + (r.isLaw("towns.instant") ? 1 : 0.33 / work * skill); if now >= 1 { r.structures[x.id]!.health = 1; finish(x.id, id, r); earn(id, 3, r); r.souls[id]!.experience += 5; return .done }; r.structures[x.id]!.done = now } else { r.structures[x.id]!.health = min(1, x.health + 0.33 / work * 1.5); if x.health >= 0.99 { earn(id, 1, r); return .done } }; return .going }
    /// Down there it is mostly stone, and what the land above promises.
    private func dig(_ id: BodyID, _ t: Town, _ p: SIMD2<Float>, _ r: Realm) { let near = t.ores.map { r.land[$0].growth }, x = r.dice.roll(); let g: Good = x < 0.6 ? .stone : x < 0.76 ? .copper : x < 0.9 ? .silicon : x < 0.95 ? (near.contains(.cobalt) ? .cobalt : .stone) : x < 0.985 ? (near.contains(.gold) ? .gold : .copper) : .moonstone; carry(id, g, g == .stone ? 6 : g == .copper || g == .silicon ? 3 : 1); if g == .moonstone { r.tell(Tiding(.discovered, id, at: p, word: g.rawValue)) } }
    private func hunt(_ id: BodyID, _ p: SIMD2<Float>, _ t: Town, _ d: inout Doing, _ r: Realm) -> Pursuit { if loads[id] != nil { return bring(id, t, p, r) }
        if d.body == nil { guard simd_distance(p, r.groups[t.id]!.middle) < 45 else { return .failed }; d.body = near(p, 22, r).filter { o in r.has(o, tag: .beast) && r.souls[o]?[.village] ?? 0 == 0 && r.souls[o]?.isGrown == true && r.regard(id, o) < 0.3 && !r.souls[o]!.isFavourite }.min { simd_distance(r.place($0) ?? p, p) < simd_distance(r.place($1) ?? p, p) }; guard d.body != nil else { return .failed } }
        let prey = d.body!; guard r.isAlive(prey), let q = r.place(prey) else { return .done }; r.people.order(id, .attack(prey)); let isBow = r.stats(id)[.warfare] > 12; guard simd_distance(p, q) < (isBow ? 5 : 1.3) else { return r.time - d.began > 40 ? .failed : .going }; if d.until > r.time { return .going }; d.until = r.time + Realm.duration(0.9)
        if isBow, let a = r.people.footing(near: p), let b = r.people.footing(near: q) { r.people.shoot(.arrow, from: a + SIMD3(0, 0, 0.5), to: b + SIMD3(0, 0, 0.3), by: id, harm: 0) }; r.harm(prey, max(8, r.stats(id)[.damage]), .bite, by: id)
        // Life deposits the prey’s drops once, on the kill event.
        return r.isAlive(prey) ? .going : .done }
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
