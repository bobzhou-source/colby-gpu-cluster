import Foundation
import simd

extension Realm {
    /// Don't retain a value copy of Land while editing its neighbours: the first
    /// write in each visit would have to detach the whole map and dirty list.
    @inline(__always) func editNeighbours(_ i: Int, _ visit: (Int) -> Void) {
        let w = land.width, x = i % w
        if x > 0 { visit(i - 1) }
        if x + 1 < w { visit(i + 1) }
        if i >= w { visit(i - w) }
        if i + w < land.tiles.count { visit(i + w) }
    }
}
// Whatever runs: water, fire, solder, etchant, and the ground that lives.
extension LandDomain {
    // MARK: Water
    /// Ten times a second. Water only moves: what leaves one tile arrives in another, to the drop.
    func flow(_ r: Realm) { guard !water.list.isEmpty else { return }; let all = water.take()
        for n in all { let i = Int(n), t = r.land[i]; guard t.water > 0, t.frost <= 128 else { continue }; var left = Int(t.water), moved = false; let floor = t.floor
            r.editNeighbours(i) { j in guard left > 0 else { return }; let u = r.land[j]; guard !u.cover.isWall, !u.isBuilt || u.soil.isSea, u.frost <= 128 || u.water == 0 else { return }
                let d = floor + left - u.surface; guard d > 1 else { return }; let some = min(left, d / 2, 255 - Int(u.water)); guard some > 0 else { return }
                left -= some; moved = true; let was = u.water; r.land.edit(j) { t in t.water += UInt8(some); if t.fire > 0, t.water > 20 { t.fire = 0 }; t.isTouched = true; if t.water >= 60, t.growth.isPlant, !t.soil.isSea { t.growth = .none; t.stage = 0 } }
                if u.cover == .solder, Int(was) + some > 30 { quench(j, r) }
                else if was < 60, Int(was) + some >= 60, !u.soil.isSea { tell(.flooded, j, r) }; water.add(j) }
            if moved { r.land.edit(i) { $0.water = UInt8(left) }; water.add(i); r.land.around(i) { j in if r.land[j].water > 0 { water.add(j) } } } } }
    /// One drop of rain, on whatever is there.
    func rain(_ i: Int, _ r: Realm) { let t = r.land[i]; if t.cover == .solder { cool(i, r); return }
        if t.isBuilt && t.fire == 0 && t.blood == 0 && t.char == 0 { return }
        if t.cover == .bath { r.part(RuinDomain.self).light(i, after: 0, r) }
        r.land.edit(i) { t in t.fire = UInt8(max(0, Int(t.fire) - 90)); t.char = UInt8(max(0, Int(t.char) - 16)); t.blood = UInt8(max(0, Int(t.blood) - 24)); t.taint = UInt8(max(0, Int(t.taint) - 4)); if t.heat > 0 { t.heat -= min(t.heat, 6) }
            // The sea is filled up to its brim; on land it stands in puddles and soaks away.
            if t.soil.isSea { let room = -t.surface; if room > 0 { t.water += UInt8(min(room, 8, 255 - Int(t.water))) } } else if !t.isBuilt, t.water < 24 { t.water += 6 }
            switch t.growth { case .wheat: t.stage = UInt8(min(200, Int(t.stage) + 8)); case .none, .stone, .copper, .silicon, .gold, .cobalt, .moonstone, .bones: break; default: if t.stage < 200 { t.stage = UInt8(min(200, Int(t.stage) + 6)) } }
            switch t.cover { case .tracks: t.water = max(t.water, 48); case .wallHedge: if t.depth < 90 { t.depth = min(90, t.depth + 2) }; case .etchant: if t.depth & 0x7F <= 1 { t.cover = .etched; t.depth = 0 } else { t.depth -= 1 }; case .saltsand: if t.depth < 10 { t.depth += 1 } else { t.cover = .none; t.depth = 0 }; default: break } }
        if t.isOpen, t.growth == .none, t.biome == .toadstool || t.biome == .mosswood, r.dice.roll() < 0.02, r.isLaw("land.fungi") { r.land.plant(i, .mushroom) }
        if t.cover == .wallHedge, t.depth >= 90, r.dice.roll() < 0.004 { var free: [Int] = []; r.land.around(i) { if r.land[$0].isOpen, r.land[$0].cover == .none { free.append($0) } }; if let j = r.dice.pick(free) { r.land.wall(j, .wallHedge); r.land.edit(j) { $0.depth = 20 } } } }

    // MARK: Fire
    /// How readily this tile burns now, 0...1.
    func tinder(_ t: Tile, _ r: Realm) -> Float { Self.fuel(t) }
    static func fuel(_ t: Tile) -> Float { guard t.water <= 20, t.frost <= 64, !t.soil.isSea || t.cover.burns > 0 else { return 0 }; if t.cover.isSealed { return t.cover.burns }
        return max(t.cover.burns, t.growth.burns * (t.biome.burnt == 0 ? 0.3 : 1), t.biome.burnt) * max(0, 1 - Float(t.char) / 170) }
    /// Sets light to it, if it will burn.
    @discardableResult public func ignite(_ i: Int, _ r: Realm) -> Bool { let t = r.land[i]; guard t.fire == 0, t.cover != .solder, tinder(t, r) > 0.02 else { return false }; r.land.edit(i) { $0.fire = 90; $0.isTouched = true }; fires.add(i); tell(.burnt, i, r); return true }
    /// Five times a second. It eats what there is and dies where nothing is left, at water, on stone and on its own ashes. A large one draws its own breath away and slows.
    func burn(_ r: Realm) { guard !fires.list.isEmpty else { return }; let all = fires.take(), haste = r.age.climate.fire * max(0.4, 1 - Float(all.count) / Float(r.land.tiles.count) * 12), spreads = !r.isLaw("ruin.mercy")
        if all.count > max(150, r.land.tiles.count / 40), r.years - (kept.told["great"] ?? -99) > 4 { kept.told["great"] = r.years; r.record("A great fire runs over the land.", 0xE88A3A, at: r.land.middle(Int(all[0])), in: .disasters) }
        for n in all { let i = Int(n), t = r.land[i]; guard t.fire > 0 else { continue }; if t.water > 20 || t.frost > 128 { r.land.edit(i) { $0.fire = 0 }; puff(i, r); continue }
            let fuel = tinder(t, r), eats = r.dice.roll() < 0.12
            r.land.edit(i) { t in t.fire = UInt8(fuel > 0.05 ? min(255, Int(t.fire) + Int(fuel * 45)) : max(0, Int(t.fire) - 34)); t.char = UInt8(min(255, Int(t.char) + 8)); if t.heat < 40 { t.heat = min(40, t.heat + 4) }; if t.frost > 0 { t.frost = 0 }
                if eats, t.growth.burns > 0 { t.growth = .none; t.stage = 0; t.strain = .none }
                if t.cover.isWall, t.cover.burns > 0 { if t.depth > 6 { t.depth -= 6 } else { t.cover = .none; t.depth = 0 } } else if eats, t.cover == .road || t.cover == .field || t.cover == .vines || t.cover == .tangle || t.cover == .slumber { t.cover = .none; t.depth = 0 } }
            if t.cover.isCharge { r.part(RuinDomain.self).light(i, after: 0, r) }
            if r.land[i].fire > 0 { fires.add(i) }
            guard spreads, r.land[i].fire > 40 else { continue }
            r.editNeighbours(i) { j in let u = r.land[j]; guard u.fire == 0 else { return }; if u.frost > 0, r.dice.roll() < 0.1 { r.land.edit(j) { $0.frost = UInt8(max(0, Int($0.frost) - 80)) } }; let p = tinder(u, r); if p > 0.02, r.dice.roll() < min(0.6, p * 0.17 * haste) * (u.cover == .wick ? 5 : 1) { ignite(j, r) } } } }

    // MARK: Solder and etchant
    /// Pours levels of something that runs. Etchant that comes a second time is marked: it leaves rust.
    public func pour(_ c: Cover, _ i: Int, _ levels: Int, _ r: Realm) { let t = r.land[i]; guard !t.isBuilt, !t.cover.isWall else { return }
        if t.water > 30, t.frost <= 128 { if c == .solder { quench(i, r) } else { r.land.edit(i) { $0.taint = UInt8(min(255, Int($0.taint) + 20 * levels)) } }; return }
        let was = t.cover == c ? Int(t.depth & 0x7F) : 0, second: UInt8 = c == .etchant && (t.cover == .etched || t.cover == .etchant && t.depth & 0x80 != 0) ? 0x80 : 0
        r.land.edit(i) { t in t.cover = c; t.depth = UInt8(min(4, was + levels)) | second; t.isTouched = true; if c == .solder { t.heat = 100; t.fire = 0; t.frost = 0; t.water = 0; t.char = 255; if t.biome != .emberfield { t.biome = .none }; if t.growth.isPlant { t.growth = .none; t.stage = 0 } } }; molten.add(i) }
    /// Solder meets water: steam, and new ground where the water was.
    func quench(_ i: Int, _ r: Realm) { puff(i, r); r.land.edit(i) { t in let gone = min(Int(t.water), 85); t.water -= UInt8(gone); t.rise = min(12, t.rise + 1); t.cover = .slag; t.depth = 1; t.heat = 30; Land.settle(&t, raised: true); t.isTouched = true }; water.add(i); r.land.around(i) { water.add($0) } }
    /// Rain, frost or coolant on solder: a level less, and slag in the end.
    public func cool(_ i: Int, _ r: Realm) { guard r.land[i].cover == .solder else { return }; puff(i, r); let d = r.land[i].depth; r.land.edit(i) { t in if d > 1 { t.depth = d - 1; t.heat = 70 } else { t.cover = .slag; t.depth = 1; t.heat = 30; if t.rise >= 0, t.rise < 4 { t.rise += 1; Land.settle(&t, raised: true) } } } }
    /// Three times a second.
    func creep(_ r: Realm) { guard !molten.list.isEmpty else { return }; let all = molten.take(), forever = r.isLaw("land.moltenforever")
        for n in all { let i = Int(n), t = r.land[i]
            if t.cover == .solder { if t.water > 30 { quench(i, r); continue }; if t.heat != 100 || t.depth == 0 { r.land.edit(i) { $0.heat = 100; $0.depth = max(1, $0.depth) } }; var d = max(1, Int(t.depth))
                r.editNeighbours(i) { j in guard d > 0 else { return }; let u = r.land[j]; if u.frost > 0 { r.land.edit(j) { $0.frost = 0 } }; if u.isBuilt { return }
                    if u.cover.isWall { if [.wallPlank, .wallHedge].contains(u.cover) { ignite(j, r) } else if u.cover == .wallIce { r.land.bare(j) }; return }
                    if u.water > 30 { if d > 1 || r.dice.roll() < 0.2 { quench(j, r); d -= 1 }; return }
                    if u.cover != .solder { ignite(j, r) }
                    let low = Int(u.rise) * 4 + (u.cover == .solder ? Int(u.depth) : 0); if d > 1, Int(t.rise) * 4 + d > low + 1, u.cover != .solder || u.depth < 4, r.dice.roll() < (d == 4 ? 0.9 : 0.35) { pour(.solder, j, 1, r); d -= 1 } }
                if d < max(1, Int(t.depth)) { r.land.edit(i) { if d > 0 { $0.depth = UInt8(d) } else { $0.cover = .slag; $0.depth = 1; $0.heat = 30 } } }
                if !forever, t.biome != .emberfield, d > 0, r.dice.roll() < 0.035 { cool(i, r) }
                if r.land[i].cover == .solder { molten.add(i) } }
            else if t.cover == .etchant { bite(i, t, r); if r.land[i].cover == .etchant { molten.add(i) } } } }
    /// Etchant strips what grows, then the country, gnaws at walls, runs downhill and is used up. Copper holds out longest.
    private func bite(_ i: Int, _ t: Tile, _ r: Realm) { guard r.dice.roll() < (t.biome == .copperleaf ? 0.08 : 0.25) else { return }; let second = t.depth & 0x80, d = t.depth & 0x7F
        if d > 1 { var low: [Int] = []; r.editNeighbours(i) { j in let u = r.land[j]; if u.cover.isWall { if u.cover != .wallLight, u.cover != .wallGlass { r.land.edit(j) { if $0.depth > 25 { $0.depth -= 25 } else { $0.cover = .none; $0.depth = 0 } } } } else if !u.isBuilt, u.rise < t.rise, u.cover != .solder, u.cover != .etchant || u.depth & 0x7F < d - 1 { low.append(j) } }
            if let j = r.dice.pick(low) { pour(.etchant, j, 1, r) }; r.land.edit(i) { $0.depth = (d - 1) | second }; return }
        r.land.edit(i) { t in t.growth = .none; t.stage = 0; if second != 0, t.soil.isFertile { t.biome = .rustland; t.cover = .none } else { t.biome = .none; t.cover = .etched }; t.depth = 0; t.isTouched = true } }

    // MARK: Living ground
    /// Twice a second, by the old rule: three neighbours wake a cell, two or three keep it. A cell that goes leaves the ground a step higher or lower. Whoever sits still too long goes too.
    func live(_ r: Realm) { guard !cells.list.isEmpty else { return }; let w = r.land.width, h = r.land.depth; var near: [Int: (up: Int, down: Int)] = [:]; let all = cells.take().map(Int.init).filter { r.land[$0].cover == .gliderUp || r.land[$0].cover == .gliderDown }
        for i in all { let up = r.land[i].cover == .gliderUp, x = i % w, y = i / w; for dy in -1...1 { for dx in -1...1 where dx != 0 || dy != 0 { let a = x + dx, b = y + dy; guard a >= 0, b >= 0, a < w, b < h else { continue }; if up { near[b * w + a, default: (0, 0)].up += 1 } else { near[b * w + a, default: (0, 0)].down += 1 } } } }
        let isIn = Set(all); var births: [(Int, Cover)] = [], ends: [Int] = []
        for i in all { let n = near[i] ?? (0, 0); if !(2...3).contains(n.up + n.down) || r.land[i].depth > 40 { ends.append(i) } else { r.land.edit(i) { $0.depth += 1 }; cells.add(i) } }
        for i in near.keys.sorted() where !isIn.contains(i) { let n = near[i]!; if n.up + n.down == 3, !r.land[i].isBuilt, !r.land[i].cover.isWall, r.land[i].cover != .solder { births.append((i, n.up >= n.down ? .gliderUp : .gliderDown)) } }
        for i in ends { let up = r.land[i].cover == .gliderUp; r.land.bare(i); if up ? r.land[i].rise < 5 : r.land[i].rise > -2 { r.land.lift(i, up ? 1 : -1) }; water.add(i); r.land.around(i) { water.add($0) } }
        for (i, c) in births { r.land.edit(i) { $0.cover = c; $0.depth = 0; $0.isTouched = true }; cells.add(i) } }

    // MARK: Vents
    /// Something that erupts. Nil where there is no room.
    @discardableResult public func found(_ kind: String, at p: SIMD2<Float>, _ r: Realm, isAwake: Bool = true) -> Ref? { guard let i = r.land.index(p), !r.land[i].isBuilt, !r.land[i].soil.isSea else { return nil }; let m = r.land.middle(i), n = r.ref()
        var s = Structure(id: n, kind: kind, low: m - 0.5, high: m + 0.5); s.isAwake = isAwake; s.numbers["next"] = r.time + 3; r.structures[n] = s
        for j in r.land.under(p, Brush(radius: 2)) where !r.land[j].isBuilt && !r.land[j].soil.isSea { r.land.edit(j) { t in t.growth = .none; t.isTouched = true; if kind == "ventsolder" { t.soil = .hills; t.rise = max(t.rise, 2); t.biome = .none } } }
        r.land.edit(i) { $0.isBuilt = true; $0.cover = .none; $0.growth = .none }; r.tell(Tiding(.built, at: m, word: kind, subject: .structure(n))); return n }
    func vents(_ r: Realm) { guard r.steps % 15 == 7 else { return }; for n in r.structures.keys.sorted() { guard let s = r.structures[n], s.kind.hasPrefix("vent") else { continue }; let p = s.middle
        if s.health <= 0 { r.structures[n] = nil; if let i = r.land.index(p) { r.land.edit(i) { $0.isBuilt = false; $0.isTouched = true } }; continue }
        guard s.isAwake, (s.numbers["next"] ?? 0) <= r.time else { continue }; let bursts = (s.numbers["burst"] ?? 0) + 1, rest: Double
        r.note("landmark." + s.kind)
        switch s.kind {
        case "ventsteam": rest = 1; for i in r.land.under(p, Brush(radius: 3, shape: .spray), salt: r.steps) { rain(i, r) }; if bursts == 1 { r.tell(Tiding(.sprouted, at: p, word: s.kind)) }
        case "ventetch": rest = 2.5; if let i = r.dice.pick(r.land.under(p, Brush(radius: 2)).filter { !r.land[$0].isBuilt }) { pour(.etchant, i, 2, r) }
        default: rest = 0.5; if let i = r.dice.pick(r.land.under(p, Brush(radius: 1)).filter { !r.land[$0].isBuilt }) { pour(.solder, i, 3, r) }
            if bursts == 1 { r.tell(Tiding(.disaster, at: p, word: s.kind)); r.record("The solder vent boils over.", 0xE88A3A, at: p, in: .disasters, of: .structure(n)) } }
        let isDone = bursts >= 8; r.structures[n]!.numbers["burst"] = isDone ? 0 : bursts; r.structures[n]!.numbers["next"] = r.time + (isDone ? s.kind == "ventsolder" ? 45 : 14 : rest) } }
    /// Lightning turns vents on and off like a switch; so do heat and cold, one way each.
    func flip(near p: SIMD2<Float>, _ d: Float, _ r: Realm, to on: Bool? = nil) { for n in r.structures.keys.sorted() { guard let s = r.structures[n], s.kind.hasPrefix("vent"), simd_distance(s.middle, p) <= d else { continue }; let next = on ?? !s.isAwake; if next != s.isAwake { r.heed(.structure(n)); r.structures[n]!.isAwake = next; r.structures[n]!.numbers["next"] = r.time; r.structures[n]!.numbers["burst"] = 0 } } }
}
extension Biome { @inline(__always) var burnt: Float { Self.burnts[Int(rawValue)] }
    private static let burnts = allCases.map(\.info.burns) }
