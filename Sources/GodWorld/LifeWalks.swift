import simd
import VoxelEngine
import WorldSim

/// Those without a mind: they follow a rule across the tiles and clock off when the steps are used up.
struct Walk: Codable { var way = 0, left = 420, last = -1 }
extension LifeDomain {
    static let ways = [SIMD2<Int>(0, 1), SIMD2(1, 0), SIMD2(0, -1), SIMD2(-1, 0)]
    func ahead(_ i: Int, _ way: Int, _ l: Land) -> Int? { let w = Self.ways[(way % 4 + 4) % 4], x = i % l.width + w.x, y = i / l.width + w.y; return x >= 0 && y >= 0 && x < l.width && y < l.depth ? y * l.width + x : nil }
    func walk(_ r: Realm) { for id in walks.keys.sorted() { guard var w = walks[id], r.isAlive(id), let kind = r.souls[id]?.species, Self.walkers.contains(kind), let p = r.place(id), let i = r.land.index(p) else { walks[id] = nil; continue }; if r.driven.contains(id) || r.held.contains(id) || r.has(status: "ordered", id) || r.has(status: "follower", id) { continue }; w.left -= 1
            if w.left <= 0 { walks[id] = nil; r.erase(id); continue }
            if kind != "worm" && r.land[i].isBuilt { w.way += r.dice.roll() < 0.5 ? 1 : 3 } else { deed(kind, id, i, &w, r) }
            if let n = ahead(i, w.way, r.land), !(r.land[n].cover.isWall) { let q = r.land.middle(n), z = r.people.footing(near: q)?.z ?? r.people.being(id)?.place.z ?? 0; r.people.place(id, at: SIMD3(q, z)) } else { w.way += 2 }; walks[id] = w } }
    /// Turn, paint, step: a small table each.
    private func deed(_ kind: String, _ id: BodyID, _ i: Int, _ w: inout Walk, _ r: Realm) { let t = r.land[i]
        switch kind {
        // Sand becomes sea and sea becomes sand, turning one way on each.
        case "antBlue": if t.soil.isSea { w.way += 3; r.land.shape(i, .sand) } else { w.way += 1; r.land.shape(i, .shallows) }
        case "antGreen": let isGreen = t.biome == .meadow; w.way += isGreen ? 3 : 1; r.land.edit(i) { if $0.soil.isSea || $0.isBarred { $0.soil = .soil; $0.rise = 0 }; $0.biome = isGreen ? .mosswood : .meadow; if $0.growth == .none { $0.growth = isGreen ? .bush : .grass; $0.stage = 20; $0.strain = $0.biome } }
        case "antBlack": w.way += t.rise >= 6 ? 3 : 1; r.land.lift(i, t.rise >= 6 ? -3 : 2)
        case "antRed": let isSand = t.biome == .fanDunes; w.way += isSand ? 1 : 3; r.land.edit(i) { $0.biome = isSand ? .copperleaf : .fanDunes; if isSand { $0.heat = max(0, $0.heat) } else { $0.heat = max($0.heat, 15) } }
        // Ten tiles out, then a turn: threads of desert.
        case "sandSpider": if w.left % 10 == 0 { w.way += r.dice.roll() < 0.5 ? 1 : 3 }; if !t.soil.isSea { r.land.edit(i) { $0.biome = .fanDunes; $0.growth = .none; $0.stage = 0; $0.water = 0 } }
        // A bump that travels: up in front, down behind; whoever stands there is tossed.
        case "worm": if r.dice.roll() < 0.12 { w.way += r.dice.roll() < 0.5 ? 1 : 3 }; r.land.lift(i, 1); if w.last >= 0, w.last != i { r.land.lift(w.last, -1); if r.dice.roll() < 0.2 { r.land.edit(w.last) { if $0.isOpen, $0.growth == .none { $0.growth = .mushroom; $0.stage = 20 } } } }; w.last = i; toss(r.land.middle(i), 1.1, 4, by: id, r)
        case "handOfGod": if r.dice.roll() < 0.3 { w.way = r.dice.below(4) }; let b = r.dice.pick([Biome.meadow, .fanDunes, .toadstool, .blossom, .glasswood, .sweetworks, .emberfield, .luckyfield])!; for k in r.land.under(r.land.middle(i), Brush(radius: 2)) where !r.land[k].isBuilt { r.land.edit(k) { if $0.soil.isSea { $0.soil = .soil; $0.rise = 0 }; $0.biome = b; $0.growth = .none; $0.cover = .none; $0.rise = Int8(max(-2, min(8, Int($0.rise) + (w.left % 3) - 1))) } }; toss(r.land.middle(i), 2.4, 7, by: id, r, harm: 45)
        default: break } }
    func toss(_ p: SIMD2<Float>, _ reach: Float, _ up: Float, by id: BodyID, _ r: Realm, harm: Float = 0) { var all: [BodyID] = []; r.people.near(p, reach) { b in if b.id != id, !b.isDead, beasts[b.id] == nil, walks[b.id] == nil { all.append(b.id) }; return true }; for x in all { r.people.launch(x, SIMD3(r.dice.roll() * 2 - 1, r.dice.roll() * 2 - 1, up)); if harm > 0 { r.harm(x, harm, .crush, by: id) } } }

    // MARK: Reefs

    /// Coral creeps through warm shallows, shelters fish, and in the end becomes an island.
    func reefs(_ r: Realm) { guard r.steps % 10 == 4, !r.land.tiles.isEmpty else { return }; for _ in 0..<12 { let i = r.dice.below(r.land.tiles.count), t = r.land[i]
            if t.growth == .coral { if !(t.soil == .shallows || t.soil == .ocean) { r.land.edit(i) { $0.growth = .none; $0.stage = 0 }; continue }
                if t.taint > 60 || t.heat > 45 || t.heat < -30 || t.cover == .etchant { r.land.edit(i) { $0.stage = $0.stage > 60 ? $0.stage - 60 : 0; if $0.stage == 0 { $0.growth = .bones; $0.stage = 40 } }; continue }
                if t.stage < 240 { r.land.edit(i) { $0.stage = UInt8(min(240, Int($0.stage) + 30)) } } else if r.dice.roll() < 0.06 { r.land.edit(i) { $0.growth = .none; $0.stage = 0 }; r.land.shape(i, t.soil == .ocean ? .shallows : .sand); r.tell(Tiding(.discovered, at: r.land.middle(i), word: "island")) }
                if t.stage > 90 { var free: [Int] = []; r.land.around(i) { let n = r.land[$0]; if n.soil == .shallows || (n.soil == .ocean && t.soil == .shallows), n.growth == .none, n.cover == .none, !n.isBuilt { free.append($0) } }; if let n = r.dice.pick(free), r.dice.roll() < 0.5 { r.land.edit(n) { $0.growth = .coral; $0.stage = 10 } } }
            } else if t.soil == .shallows, t.growth == .none, t.cover == .none, !t.isBuilt, t.heat > -10, t.taint < 20, r.dice.roll() < 0.004 { r.land.edit(i) { $0.growth = .coral; $0.stage = 10 } } } }
}
