import Foundation
import simd
import VoxelEngine
import WorldSim

// Animals in a village: the fold, the shepherd and what a herd gives. Whose an animal is and how it behaves is in LifeKept.swift.

extension TownsDomain {
    /// What a grown animal of a kind gives while it lives, and after how many calendar units again. Worked out from what the book says it is made of.
    static func gift(of species: String) -> (good: Good, count: Int, every: Double)? { guard let k = Lore.species[species], k.isLivestock else { return nil }
        if k.birth == .eggs { return (.eggs, 1, 20) }; if let n = k.drops[.cloth] { return (.wool, n, Realm.year) }; return k.drops[.hide] != nil ? (.milk, k.rank >= 4 ? 2 : 1, 15) : nil }
    /// How many animals one fold holds.
    static let stalls = 8

    /// In front of the village's fold, where its animals spend the night; nil: it has none.
    func fold(of v: Ref, _ r: Realm) -> SIMD2<Float>? { guard let t = towns[v], let m = r.groups[v]?.middle, let s = find("fold", t, near: m, r) else { return nil }; return door(s, r) }
    /// Who is out on the grass with the herd right now.
    func drover(of v: Ref, _ r: Realm) -> BodyID? { guard let t = towns[v], let id = t.drover, r.time - t.drove < 4, r.isAlive(id) else { return nil }; return id }
    /// How many more animals the village can pen and feed. Below zero: so many are too many. Nobody takes on new ones in a famine.
    func penRoom(_ v: Ref, _ r: Realm) -> Int { guard let t = towns[v] else { return 0 }; let room = t.pens - r.herd(of: v).count; return r.groups[v]?.numbers["famine"] == nil ? room : min(0, room) }
    /// Once a month: folds, and grass enough around them. A winter feeds fewer than a summer, so the herd is smaller before the snow.
    func countPens(_ t: Town, _ r: Realm) { let folds = t.builds.reduce(0) { r.structures[$1]?.kind == "fold" && works($1, r) ? $0 + 1 : $0 }, most = min(folds * Self.stalls, t.pasture / 4)
        t.pens = r.hasSeasons && (r.season == .autumn || r.season == .winter) ? most * 3 / 4 : most }
    /// Whether there is anything to build a fold for.
    func hasFlock(_ t: Town, _ r: Realm) -> Bool { !r.herd(of: t.id).isEmpty || stray(near: r.groups[t.id]!.middle, 30, t, r) != nil }
    /// The nearest wild animal these people could take home.
    func stray(near p: SIMD2<Float>, _ reach: Float, _ t: Town, _ r: Realm) -> BodyID? { let life = r.part(LifeDomain.self), m = r.groups[t.id]!.middle; var best: (Float, BodyID)?
        for id in near(p, reach, r) where Lore.species[r.souls[id]?.species ?? ""]?.isLivestock == true { guard let q = r.place(id), simd_distance(q, m) < 45, life.canKeep(id, for: t.id, r) else { continue }; let e = simd_distance_squared(q, p); if let best, (e, id) >= best { continue }; best = (e, id) }
        return best?.1 }
    /// What an animal has to give today.
    func due(_ id: BodyID, _ r: Realm) -> (good: Good, count: Int)? { guard let s = r.souls[id], s.isGrown, !s.isEgg, let g = Self.gift(of: s.species), g.good == .wool || s.sex == .female, r.time - (tended[id] ?? -1e9) >= g.every else { return nil }
        // Sheep keep their coat in the cold, and nobody gives milk or eggs on snow.
        if r.hasSeasons { let now = r.season; if g.good == .wool ? now == .autumn || now == .winter : now == .winter { return nil } }; return (g.good, g.count) }
    /// Which animal goes to the knife, if any: the oldest first, and only if there are more than grass and folds for, or nothing else is left to eat. A pair always stays, and somebody's own animal is spared as long as nobody starves.
    func culled(_ t: Town, _ flock: [BodyID], _ r: Realm) -> BodyID? { guard flock.count > 2, r.time - t.culled >= Realm.month else { return nil }
        let isStarving = r.groups[t.id]!.numbers["famine"] != nil; guard isStarving || flock.count > t.pens else { return nil }
        let able = flock.filter { let s = r.souls[$0]!; return s.isGrown && !s.isFavourite && (s.owner == nil || isStarving) }, older = able.sorted { a, b in let x = r.souls[a]!, y = r.souls[b]!; return (x.owner == nil ? 0 : 1, x.born, a) < (y.owner == nil ? 0 : 1, y.born, b) }
        return older.first { a in flock.contains { $0 != a && r.souls[$0]!.isGrown && r.souls[$0]!.sex == r.souls[a]!.sex && r.souls[$0]!.species == r.souls[a]!.species } } ?? (isStarving ? older.first : nil) }

    /// The shepherd's day: what is ripe to milk, to gather or to shear, a stray to bring home, then out on the grass until dusk. On winter evenings wool becomes cloth.
    func tend(_ id: BodyID, _ p: SIMD2<Float>, _ t: Town, _ d: inout Doing, _ r: Realm) -> Pursuit { let v = t.id, flock = r.herd(of: v)
        if d.phase == 1 || d.phase == 6 { return lead(id, t, &d, r) }
        if d.phase == 9 || (loads[id]?.count ?? 0) >= 6 { d.phase = 9; return bring(id, t, p, r) }
        if d.phase == 0 { d.until = 0; d.body = nil
            if let x = culled(t, flock, r) { d.body = x; d.phase = 3 }
            else if let x = flock.filter({ a in due(a, r).map { loads[id] == nil || loads[id]!.good == $0.good } ?? false }).compactMap({ a in r.place(a).map { (simd_distance_squared($0, p), a) } }).min(by: { $0 < $1 })?.1 { d.body = x; d.phase = 2 }
            else if loads[id] != nil { d.phase = 9; return .going }
            else if r.isNight || r.hasSeasons && r.season == .winter { guard spareWool(t, r) >= 2 else { return r.isNight || flock.isEmpty ? .failed : graze(id, p, t, &d, r) }; d.phase = 5 }
            else if penRoom(v, r) > 0, let x = stray(near: p, 24, t, r) { d.body = x; d.phase = 1; return .going }
            else { return flock.isEmpty ? .failed : graze(id, p, t, &d, r) } }
        switch d.phase {
        case 2: guard let x = d.body, r.souls[x]?.keeper == v, let g = due(x, r), let q = r.place(x) else { d.phase = 0; return .going }; guard walk(id, q, within: 1.4, r) else { return r.time - d.began > 50 ? .failed : .going }; guard busy(2, &d, r) else { return .going }
            tended[x] = r.time; carry(id, g.good, g.count); r.tell(Tiding(.harvested, id, at: q, word: g.good.rawValue)); d.phase = 0; return .going
        case 3: guard let x = d.body, r.souls[x]?.keeper == v, r.isAlive(x), let q = r.place(x) else { return .done }; guard walk(id, q, within: 1.4, r) else { return r.time - d.began > 50 ? .failed : .going }; guard busy(2, &d, r) else { return .going }; t.culled = r.time
            // People who eat no meat open the gate instead.
            guard Self.share(.meat, eaters(people(v, r), r)) > 0 else { r.part(LifeDomain.self).release(x, r); r.cheer(id, 0.02, "I opened the gate. It looked back once."); return .done }
            let drops = Lore.species[r.souls[x]!.species]?.drops ?? [:], body = r.people.being(x)?.health ?? 1; r.harm(x, max(50, body * r.stats(x)[.health] * 20), .bite, by: id)
            // Life deposits the drops once, on the kill event.
            if !r.isAlive(x) { t.got += Self.feeds(drops); r.cheer(id, -0.03, "It had a name. I try not to give them names."); earn(id, 1, r) }; return .done
        case 5: guard walk(id, t.builds.first { r.structures[$0]?.kind == "fire" }.map { door($0, r) } ?? r.groups[v]!.middle, within: 1.6, r) else { return .going }; guard busy(6, &d, r) else { return .going }; guard spareWool(t, r) >= 2 else { return .done }
            r.groups[v]!.goods[.wool]! -= 2; stock(v, .cloth, 1, r); earn(id, 1, r); r.tell(Tiding(.made, id, at: p, word: Good.cloth.rawValue)); return .done
        default: return graze(id, p, t, &d, r) } }
    /// Out to grass with the herd, each time to another place, so that what was eaten grows again. Home before dark.
    private func graze(_ id: BodyID, _ p: SIMD2<Float>, _ t: Town, _ d: inout Doing, _ r: Realm) -> Pursuit { guard !r.isNight, let home = fold(of: t.id, r) else { return .done }; t.drover = id; t.drove = r.time
        if d.phase != 4 { var found: Int?; for _ in 0..<16 where found == nil { let a = r.dice.roll() * 2 * .pi, far = 4 + r.dice.roll() * 12; if let i = r.land.index(home + SIMD2(cos(a), sin(a)) * far), r.land[i].growth == .grass, r.land[i].isFirm, r.land[i].cover == .none, r.land.owner[i] == 0 || r.land.owner[i] == t.id { found = i } }
            guard let found else { return .failed }; d.tile = found; d.phase = 4 }
        guard walk(id, r.land.middle(d.tile), within: 1.2, r) else { return .going }
        // Half a minute on one meadow, unless somebody wants to be milked.
        if r.herd(of: t.id).contains(where: { due($0, r) != nil }) { d.phase = 0; d.tile = -1; return .going }; return r.time - d.began > 30 ? .done : .going }
    /// Walks up to a wild animal, lets it smell the bread, and goes home with it.
    func lead(_ id: BodyID, _ t: Town, _ d: inout Doing, _ r: Realm) -> Pursuit { let v = t.id, life = r.part(LifeDomain.self); guard let home = fold(of: v, r) else { return .failed }
        if d.phase == 6 { return walk(id, home, within: 2, r) ? .done : .going }
        guard let x = d.body, penRoom(v, r) > 0, life.canKeep(x, for: v, r), let q = r.place(x) else { return .failed }
        guard walk(id, q, within: 1.6, r) else { return r.time - d.began > 40 ? .failed : .going }; guard busy(2, &d, r) else { return .going }
        let name = Lore.find(.species, r.souls[x]!.species)?.name.lowercased() ?? "animal", isFirst = r.herd(of: v).isEmpty; life.keep(x, by: v, id, r); guard r.souls[x]?.keeper == v else { return .failed }
        r.cheer(id, 0.08, "It came along. I had bread."); earn(id, 1, r); if isFirst { r.record("\(r.say(id)) brought a \(name) home to \(r.groups[v]!.name). Nobody had kept one before.", 0x6FBF73, at: q, in: .places, of: .group(v), as: .first("herd")) }
        d.phase = 6; return .going }
}
