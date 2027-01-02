import Foundation
import simd

extension Tile {
    // Unmarked rising lights in old worlds may have come from creatures. Let those fade harmlessly.
    private static let hand: UInt8 = 0x80
    var isLight: Bool { cover == .gliderUp || cover == .gliderDown }
    var isHandLaid: Bool { cover == .gliderDown || (cover == .gliderUp && depth & Self.hand != 0) }
    var wildLight: Bool { cover == .gliderUp && !isHandLaid }
    var depthShown: UInt8 {
        get { isLight ? depth & ~Self.hand : depth }
        set { depth = isLight ? min(newValue, Self.hand - 1) | (isHandLaid ? Self.hand : 0) : newValue }
    }
    mutating func light(_ kind: Cover, age: UInt8 = 0, byHand: Bool) {
        cover = kind; depth = byHand ? Self.hand | age : age
        if byHand { isTouched = true }
    }
    var sunnyGround: Bool { !isBuilt && soil.isFertile && water < 6 && frost < 60 && fire == 0 && !growth.isOre && growth != .tree }
}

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
                left -= some; moved = true; let was = u.water; r.land.edit(j) { t in t.water += UInt8(some); if t.fire > 0, t.water > 20 { t.fire = 0 }; if t.hasPool { t.isTouched = true }; if t.water >= 60, t.growth.isPlant, !t.soil.isSea { t.growth = .none; t.stage = 0 } }
                if u.cover == .solder, Int(was) + some > 30 { quench(j, r) }
                else if was < 60, Int(was) + some >= 60, !u.soil.isSea { tell(.flooded, j, r) }; water.add(j) }
            if moved { r.land.edit(i) { $0.water = UInt8(left) }; water.add(i); r.land.around(i) { j in if r.land[j].water > 0 { water.add(j) } } } } }
    /// One drop of rain, on whatever is there.
    func rain(_ i: Int, _ r: Realm) { let t = r.land[i]; if t.cover == .solder { cool(i, r); return }
        if t.isBuilt && t.blood == 0 && t.char == 0 { return }
        if t.cover == .bath { r.part(RuinDomain.self).light(i, after: 0, r) }
        if t.blood > 0 { r.part(GoreDomain.self).wash(i, 24, r) }
        let limit: UInt8 = r.age == .greatRain ? 24 : Tile.poolDepth - 1
        // The puddle is gone in a minute. What soaked in lasts a year or two.
        moist[i] = UInt8(clamping: Int(moist[i]) + 20)
        // The fields of a village ripen with the year; to them rain is only damp ground.
        let isSown = r.land.owner[i] != 0 && r.land[i].cover == .field && r.hasSeasons
        r.land.edit(i) { t in
            if !t.isBuilt { t.fire -= min(t.fire, 90); if t.heat > -12 { t.heat = max(-12, t.heat - 6) } }
            t.char -= min(t.char, 16); t.taint -= min(t.taint, 4)
            // Showers damp the turf. Only the Great Rain, or runoff collecting
            // in a hollow, makes new standing water with a surface of its own.
            if t.soil.isSea { let room = -t.surface; if room > 0 { t.water += UInt8(min(room, 8, 255 - Int(t.water))) } }
            else if !t.isBuilt, t.water < limit { t.water = min(limit, t.water + 6) }
            switch t.growth { case .wheat where isSown: break; case .wheat: t.stage = UInt8(min(200, Int(t.stage) + 8)); case .none, .stone, .copper, .silicon, .gold, .cobalt, .moonstone, .bones: break; default: if t.stage < 200 { t.stage = UInt8(min(200, Int(t.stage) + 6)) } }
            switch t.cover { case .tracks: t.water = max(t.water, 48); case .wallHedge: if t.depth < 90 { t.depth = min(90, t.depth + 2) }; case .etchant: if t.depth & 0x7F <= 1 { t.cover = .etched; t.depth = 0 } else { t.depth -= 1 }; case .saltsand: if t.depth < 10 { t.depth += 1 } else { t.cover = .none; t.depth = 0 }; default: break } }
        if t.isOpen, t.growth == .none, t.biome == .toadstool || t.biome == .mosswood, r.dice.roll() < 0.02, r.isLaw("land.fungi") { r.land.plant(i, .mushroom) }
        if t.cover == .wallHedge, t.depth >= 90, r.dice.roll() < 0.004 { var free: [Int] = []; r.land.around(i) { if r.land[$0].isOpen, r.land[$0].cover == .none { free.append($0) } }; if let j = r.dice.pick(free) { r.land.wall(j, .wallHedge); r.land.edit(j) { $0.depth = 20 } } } }

    // MARK: Fire
    /// Moisture held by the fuel, separate from the water standing on it. Read the sky once per fire beat.
    private struct Air {
        let damp: Float, wind: SIMD2<Float>, pace: Float
        init(_ r: Realm) {
            let season: Float = if r.hasSeasons { switch r.season { case .summer: -8; case .winter: 12; default: 3 } } else { switch r.month { case 5...7: -8; case 11, 0, 1: 12; default: 3 } }
            let climate = r.age.climate, angle = r.part(SkyDomain.self).kept.wind
            damp = season + (r.hour >= 5 && r.hour < 10 ? 9 : 0) - climate.warmth
            pace = climate.fire
            wind = [cos(angle), sin(angle) * 0.6]
        }
    }

    /// Soot clouds blacken no deeper than this.
    static let soot: UInt8 = 70
    /// A fire has just been here: still warm, or black to the ground. Mere soot and old ash stop nobody.
    private static func isBurntOut(_ t: Tile) -> Bool { t.char > soot || t.char > 0 && t.heat > 5 }
    /// Whether a spark can act on this tile. Snow may consume it before the wood chars.
    public static func takesSpark(_ t: Tile) -> Bool { t.fire == 0 && fuel(t) > 0 }
    private static func fuel(_ t: Tile) -> Float {
        guard t.char < 160, t.cover != .road, t.water <= 20, !t.soil.isSea else { return 0 }
        if t.cover.isSealed { return t.cover.burns }
        guard t.soil.isFertile || t.isBuilt, !t.growth.isOre else { return 0 }
        // Only a dry grassland carries a continuous bed of litter. Elsewhere a clearing breaks the canopy.
        let litter = t.biome.info.tags.contains(.dry) ? t.biome.burnt : t.biome.burnt * 0.25
        return max(t.cover.burns, t.growth.burns * (t.biome.burnt == 0 ? 0.3 : 1), litter)
    }

    private func moisture(_ i: Int, _ t: Tile, _ air: Air) -> Float {
        if t.isBuilt || t.cover.isCharge { return 0 }
        let sap: Float = switch t.growth { case .tree, .fruit, .bush: 26; case .grass, .flower: 9; default: 0 }
        // A bank smoulders and goes out; cracked ground burns like paper. Even a marsh can dry up.
        let drink = Float(moist[i]), off = drink / Float(Self.usual) - 1, more = off > 0 ? 120 * off * off : 18 * off
        let ground: Float = (t.biome.info.tags.contains(.wet) ? 36 * min(1, drink / 96) : 0) + (t.biome.isDry ? max(0, more) : more)
        return max(0, air.damp + sap + ground - Float(t.heat) - t.biome.warmth)
    }

    func tinder(_ i: Int, _ t: Tile, _ r: Realm) -> Float {
        let wet = t.isBuilt ? 0 : Int(t.water) * 3 + Int(t.frost) * 5 / 8
        return Self.fuel(t) * max(0, 1 - (Float(wet) + moisture(i, t, Air(r))) / 90)
    }

    /// A spark can spend itself just thawing the wood. Don't announce a fire until it catches.
    @discardableResult public func ignite(_ i: Int, _ r: Realm) -> Bool {
        guard Self.takesSpark(r.land[i]) else { return false }
        return kindle(i, 90, r)
    }

    @discardableResult private func kindle(_ i: Int, _ strength: Int, _ r: Realm) -> Bool {
        guard strength > 0 else { return false }
        r.land.edit(i) { $0.fire = UInt8(strength); $0.isTouched = true }
        fires.add(i)
        return true
    }

    /// A layer takes 16 heat to melt and another 24 to boil away. Let the water run between beats.
    private func dry(_ i: Int, _ t: Tile, _ strength: Int, _ r: Realm) -> Int {
        if t.isBuilt { return strength }
        let drops = min(Int(t.water), strength / 3)
        if drops > 0 { r.land.edit(i) { $0.water -= UInt8(drops) } }
        guard drops == Int(t.water) else { return 0 }
        let left = strength - drops * 3
        if t.frost > 0, left > 0 {
            let snow = min(Int(t.frost), left * 4, 64)
            melt(i, snow, r)
            // A buried spark also loses heat to the snow above it. Loose powder
            // lets more air through than packed snow; a single layer is exposed.
            let buried = Int(t.frost) - snow
            let smothered = buried > 0 ? Int(Float(buried) * r.dice.roll() / 4) : 0
            return max(0, left - (snow + 3) / 4 - smothered)
        }
        return left
    }

    /// Falling precipitation cools the whole footprint, even between individual drops.
    private func falling(_ i: Int, _ r: Realm) -> Bool {
        guard !r.clouds.isEmpty else { return false }
        let p = r.land.middle(i)
        for c in r.clouds.values where c.kind == "raincloud" || c.kind == "snowcloud" || c.kind == "thundercloud" {
            if simd_distance_squared(p, SIMD2(c.at.x, c.at.y)) <= c.size * c.size { return true }
        }
        return false
    }

    func burn(_ r: Realm) { guard !fires.list.isEmpty else { return }; let all = fires.take(), air = Air(r), spreads = !r.isLaw("ruin.mercy")
        if all.count > max(150, r.land.tiles.count / 40), r.years - (kept.told["great"] ?? -99) > 4 { kept.told["great"] = r.years; r.record("A great fire runs over the land.", 0xE88A3A, at: r.land.middle(Int(all[0])), in: .disasters) }
        for n in all {
            let i = Int(n), t = r.land[i]
            guard t.fire > 0 else { continue }
            var heat = Int(t.fire)
            if !t.isBuilt, falling(i, r) { heat = max(0, heat - 60) }
            if t.water > 20 || t.soil.isSea { heat = 0 }
            if heat > 0, !t.isBuilt, t.frost > 0 || t.water > 0 {
                heat = dry(i, t, heat, r)
                if t.frost > 0, heat > 0 {
                    r.land.edit(i) { $0.fire = UInt8(heat) }; fires.add(i); continue
                }
            }
            let wood = Self.fuel(t), damp = moisture(i, t, air)
            if heat <= Int(damp) || wood == 0 {
                r.land.edit(i) { $0.fire = 0 }
                if t.water > 0 || t.frost > 0 { puff(i, r) }
                continue
            }
            if t.char <= Self.soot { tell(.burnt, i, r) }
            let eats = r.dice.roll() < 0.12
            let gain = wood * (1 - Float(t.char) / 160) * 42
            heat = min(255, max(0, heat + Int(gain - damp - 9)))
            r.land.edit(i) { t in
                t.char += 8; t.blood = 0
                if t.heat < 40 { t.heat = min(40, t.heat + 3) }
                if eats, t.growth.burns > 0 { t.growth = .none; t.stage = 0; t.strain = .none }
                if t.cover.isWall, t.cover.burns > 0 { if t.depth > 6 { t.depth -= 6 } else { t.cover = .none; t.depth = 0 } } else if eats, t.cover == .field || t.cover == .vines || t.cover == .tangle || t.cover == .slumber { t.cover = .none; t.depth = 0 } }
            if t.cover.isCharge { r.part(RuinDomain.self).light(i, after: 0, r) }
            if spreads, heat > 40 {
                let w = r.land.width
                func cast(_ j: Int, _ wind: Float, ember: Bool = false) {
                    let u = r.land[j]
                    guard u.fire == 0, !Self.isBurntOut(u), heat > 40 else { return }
                    let p = Self.fuel(u)
                    guard p > 0 else { return }
                    let readiness = max(0, 1 - (moisture(j, u, air) + Float(u.water) * 2 + Float(u.frost) / 2) / 100)
                    // Dry litter catches readily but a gap without standing stalks seldom carries a flame.
                    let contact: Float = u.cover == .wick ? 1 : u.cover == .none && u.growth == .none ? 0.025 : 0.17
                    let chance = p * readiness * air.pace * (1 + wind * 0.75) * contact
                    guard r.dice.roll() < chance else { return }
                    let spark = min(90, Int(Float(heat) * (ember ? 0.25 : 0.5 + wind * 0.2)))
                    let left = dry(j, u, spark, r)
                    heat -= spark - left
                    if r.land[j].frost == 0 { kindle(j, left, r) }
                }
                r.editNeighbours(i) { j in
                    let along = abs(j - i) == 1 ? air.wind.x : air.wind.y
                    cast(j, j > i ? along : -along)
                }
                if heat > 160, i % w + 2 < w, r.dice.roll() < 0.04 * air.wind.x {
                    let across = r.land[i + 1]
                    if across.soil.isFertile, across.cover == .none, across.water == 0, across.frost == 0, !Self.isBurntOut(across), !across.growth.isOre { cast(i + 2, air.wind.x, ember: true) }
                }
            }
            r.land.edit(i) { $0.fire = UInt8(heat) }
            if heat > 0 { fires.add(i) }
        }
    }

    // MARK: Solder and etchant
    /// Pours levels of something that runs. Etchant that comes a second time is marked: it leaves rust.
    public func pour(_ c: Cover, _ i: Int, _ levels: Int, _ r: Realm) { let t = r.land[i]; guard !t.isBuilt, !t.cover.isWall else { return }
        if t.water > 30, t.frost <= 128 { if c == .solder { quench(i, r) } else { r.land.edit(i) { $0.taint = UInt8(min(255, Int($0.taint) + 20 * levels)) } }; return }
        let was = t.cover == c ? Int(t.depth & 0x7F) : 0, second: UInt8 = c == .etchant && (t.cover == .etched || t.cover == .etchant && t.depth & 0x80 != 0) ? 0x80 : 0
        r.land.edit(i) { t in t.cover = c; t.depth = UInt8(min(4, was + levels)) | second; t.isTouched = true; if c == .solder { t.heat = 100; t.fire = 0; t.frost = 0; t.water = 0; t.char = 255; if t.biome != .emberfield { t.biome = .none }; if t.growth.isPlant { t.growth = .none; t.stage = 0 } } }; molten.add(i) }
    /// Solder meets water: steam, and new ground where the water was.
    func quench(_ i: Int, _ r: Realm) { puff(i, r); r.land.edit(i) { t in let gone = min(Int(t.water), 85); t.water -= UInt8(gone); if t.soil.isSea { t.rise += 1; Land.settle(&t, raised: true) }; t.cover = .slag; t.depth = 1; t.heat = 30; t.isTouched = true }; water.add(i); r.land.around(i) { water.add($0) } }
    /// Rain, frost or coolant on solder: a level less, and slag in the end.
    public func cool(_ i: Int, _ r: Realm) { guard r.land[i].cover == .solder else { return }; puff(i, r); let d = r.land[i].depth; r.land.edit(i) { t in if d > 1 { t.depth = d - 1; t.heat = 70 } else { t.cover = .slag; t.depth = 1; t.heat = 30 } } }
    /// Three times a calendar unit.
    func creep(_ r: Realm) { guard !molten.list.isEmpty else { return }; let all = molten.take(), forever = r.isLaw("land.moltenforever")
        for n in all { let i = Int(n), t = r.land[i]
            if t.cover == .solder { if t.water > 30 { quench(i, r); continue }; if t.heat != 100 || t.depth == 0 { r.land.edit(i) { $0.heat = 100; $0.depth = max(1, $0.depth) } }; var d = max(1, Int(t.depth))
                r.editNeighbours(i) { j in guard d > 0 else { return }; let u = r.land[j]; if u.isBuilt { return }
                    if u.frost > 0 { melt(j, min(64, Int(u.frost)), r); return }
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
    /// Three neighbours wake a cell, two or three keep it. Only a spell moves earth.
    func live(_ r: Realm) {
        guard !cells.list.isEmpty else { return }
        let w = r.land.width, h = r.land.depth, all = cells.take()
        // Daughters inherit the age of the pattern, not a fresh spell.
        let duration = UInt8(3 * Realm.month)
        struct Neighbours {
            var up = 0, down = 0, wild = 0
            var age: UInt8 = 0
            var count: Int { up + down + wild }
        }
        var near: [Int: Neighbours] = [:]
        for n in all {
            let i = Int(n), t = r.land[i], x = i % w, y = i / w
            guard t.isLight else { continue }
            if t.wildLight {
                guard !r.isNight, t.sunnyGround else { continue }
                if t.depthShown >= 4 {
                    var tended = false
                    r.people.near(r.land.middle(i), 6) { b in
                        tended = !b.isDead && r.souls[b.id]?.species == "gliderling"
                        return !tended
                    }
                    if !tended { continue }
                }
            }
            for dy in -1...1 { for dx in -1...1 where dx != 0 || dy != 0 {
                let a = x + dx, b = y + dy
                guard a >= 0, b >= 0, a < w, b < h else { continue }
                let j = b * w + a
                var group = near[j] ?? Neighbours()
                if t.wildLight { group.wild += 1 } else if t.cover == .gliderUp { group.up += 1 } else { group.down += 1 }
                group.age = max(group.age, t.depthShown); near[j] = group
            } }
        }
        for i in near.keys.sorted() {
            let n = near[i]!, t = r.land[i]
            guard n.count == 3, n.age < duration, t.cover == .none, !t.isBuilt else { continue }
            if n.wild > 0, !t.sunnyGround || r.land.owner[i] != 0 { continue }
            let kind: Cover = n.wild > 0 || n.up >= n.down ? .gliderUp : .gliderDown
            r.land.edit(i) { $0.light(kind, age: n.age + 1, byHand: n.wild == 0) }
            cells.add(i)
        }
        for k in all {
            let i = Int(k), t = r.land[i]
            guard t.isLight else { continue }
            if (2...3).contains(near[i]?.count ?? 0), t.depthShown < duration, !t.wildLight || (!r.isNight && t.sunnyGround) {
                r.land.edit(i) { $0.depthShown += 1 }; cells.add(i)
            } else if t.wildLight {
                r.land.edit(i) { $0.cover = .none; $0.depth = 0; $0.magic = UInt8(clamping: Int($0.magic) + 12) }
            } else {
                r.land.bare(i)
                let up = t.cover == .gliderUp
                if up ? t.rise < 5 : t.rise > -2 { r.land.lift(i, up ? 1 : -1) }
                water.add(i); r.land.around(i) { water.add($0) }
            }
        }
    }

    // MARK: Vents
    /// Something that erupts. Nil where there is no room.
    @discardableResult public func found(_ kind: String, at p: SIMD2<Float>, _ r: Realm, isAwake: Bool = true) -> Ref? { guard let i = r.land.index(p), !r.land[i].isBuilt, !r.land[i].soil.isSea else { return nil }; let m = r.land.middle(i), n = r.ref()
        var s = Structure(id: n, kind: kind, low: m - 0.5, high: m + 0.5); s.isAwake = isAwake; s.numbers["next"] = r.time + 3; s.numbers["deed"] = r.deed.map(Double.init); r.structures[n] = s
        for j in r.land.under(p, Brush(radius: 2)) where !r.land[j].isBuilt && !r.land[j].soil.isSea { r.land.edit(j) { t in t.growth = .none; t.isTouched = true; if kind == "ventsolder" { t.soil = .hills; t.rise = max(t.rise, 2); t.biome = .none } } }
        r.land.edit(i) { $0.isBuilt = true; $0.cover = .none; $0.growth = .none }; r.tell(Tiding(.built, at: m, word: kind, subject: .structure(n))); return n }
    func vents(_ r: Realm) { guard r.steps % 15 == 7 else { return }; for n in r.structures.keys.sorted() { guard let s = r.structures[n], s.kind.hasPrefix("vent") else { continue }; let p = s.middle
        if s.health <= 0 { r.structures[n] = nil; if let i = r.land.index(p) { r.land.edit(i) { $0.isBuilt = false; $0.isTouched = true } }; continue }
        guard s.isAwake, (s.numbers["next"] ?? 0) <= r.time else { continue }; let bursts = (s.numbers["burst"] ?? 0) + 1
        r.note("landmark." + s.kind)
        // A vent you dug or woke spits in your name.
        let rest = r.inYourName(s.numbers["deed"].map { Int($0) }) { () -> Double in switch s.kind {
        case "ventsteam": for i in r.land.under(p, Brush(radius: 3, shape: .spray), salt: r.steps) { rain(i, r) }; if bursts == 1 { r.tell(Tiding(.sprouted, at: p, word: s.kind)) }; return 1
        case "ventetch": if let i = r.dice.pick(r.land.under(p, Brush(radius: 2)).filter { !r.land[$0].isBuilt }) { pour(.etchant, i, 2, r) }; return 2.5
        default: if let i = r.dice.pick(r.land.under(p, Brush(radius: 1)).filter { !r.land[$0].isBuilt }) { pour(.solder, i, 3, r) }
            if bursts == 1 { r.tell(Tiding(.disaster, at: p, word: s.kind)); r.record("The solder vent boils over.", 0xE88A3A, at: p, in: .disasters, of: .structure(n)) }; return 0.5 } }
        let isDone = bursts >= 8; r.structures[n]!.numbers["burst"] = isDone ? 0 : bursts; r.structures[n]!.numbers["next"] = r.time + (isDone ? s.kind == "ventsolder" ? 45 : 14 : rest) } }
    /// Lightning turns vents on and off like a switch; so do heat and cold, one way each.
    func flip(near p: SIMD2<Float>, _ d: Float, _ r: Realm, to on: Bool? = nil) { for n in r.structures.keys.sorted() { guard let s = r.structures[n], s.kind.hasPrefix("vent"), simd_distance(s.middle, p) <= d else { continue }; let next = on ?? !s.isAwake; if next != s.isAwake { r.heed(.structure(n)); r.structures[n]!.isAwake = next; if next { r.structures[n]!.numbers["deed"] = r.deed.map(Double.init) }; r.structures[n]!.numbers["next"] = r.time; r.structures[n]!.numbers["burst"] = 0 } } }
}
extension Biome { @inline(__always) var burnt: Float { Self.burnts[Int(rawValue)] }
    private static let burnts = allCases.map(\.info.burns) }
