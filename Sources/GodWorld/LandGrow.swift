import Foundation
import simd
import VoxelEngine
import WorldSim

// Once a calendar unit every tile is looked at: warmth, damp, frost, plants, ores, and countries that creep over each other.
extension LandDomain {
    /// One complete sweep per calendar unit. Slow changes follow the year, not the display clock.
    private static let year = Float(Realm.year)
    /// The laws and the age, read once per step rather than once per tile.
    struct Rules { var climate: Climate, grass, over, dense, seeds, roots, ores, erosion, trees, treesFast, plants, plantsFast, fungi, fungiFast, noThaw, bites, weather, seasons: Bool, age: Age, season: Season, cold: Float
        init(_ r: Realm) { climate = r.age.climate; age = r.age
            seasons = r.hasSeasons; season = r.season; cold = r.winter
            grass = r.isLaw("land.grass"); over = r.isLaw("land.over"); dense = r.isLaw("land.dense"); seeds = r.isLaw("land.seeds")
            roots = r.isLaw("land.roots"); ores = r.isLaw("land.ores"); erosion = r.isLaw("land.erosion")
            trees = r.isLaw("land.trees"); treesFast = r.isLaw("land.treesfast"); plants = r.isLaw("land.plants"); plantsFast = r.isLaw("land.plantsfast")
            fungi = r.isLaw("land.fungi"); fungiFast = r.isLaw("land.fungifast"); noThaw = r.isLaw("land.frozenforever"); bites = r.isLaw("land.barkbite"); weather = r.isLaw("sky.weather") }
        /// How fast this kind may grow now; 0 not at all.
        func pace(_ g: Growth) -> Float { switch g { case .tree: trees ? treesFast ? 3 : 1 : 0; case .mushroom: fungi ? fungiFast ? 3 : 1 : 0; case .wheat: 0; default: g.isPlant && plants ? plantsFast ? 3 : 1 : 0 } }
        /// What the season makes of that, the less the warmer the country.
        func tempo(_ b: Biome) -> Float { seasons ? 1 + (season.growth - 1) * b.swing : 1 }
        func bears(_ b: Biome) -> Float { seasons ? 1 + (season.fruit - 1) * b.swing : 1 }
        func warmth(_ t: Tile) -> Float { Float(t.heat) - t.chill(climate.warmth, cold) } }

    func sweep(_ r: Realm) { let n = r.land.tiles.count, k = Int(r.steps % 30); let x = Rules(r)
        var i = k
        while i < n { let t = r.land[i]; count(t); tend(i, t, x, r)
            let leaf = x.seasons ? Self.leaf(i, r.land, r.years) : 0; if leaves[i] != leaf { leaves[i] = leaf; r.land.redraw(i) }
            i += 30 }
        if k == 0 { settleCounts(r); seasons(r) }
    }

    static func leaf(_ i: Int, _ land: Land, _ years: Double) -> UInt8 { land[i].biome.turns || land[i].strain.turns ? Season.leaf(i, width: land.width, year: years) : 0 }

    /// Water in the ground reaches about six steps inland and loses this much on each.
    static let seepage = 40
    @inline(__always) func wettest(beside i: Int, _ w: Int, _ n: Int) -> Int { let x = i % w; var m: UInt8 = 0
        if x > 0 { m = moist[i - 1] }; if x < w - 1 { m = max(m, moist[i + 1]) }; if i >= w { m = max(m, moist[i - w]) }; if i + w < n { m = max(m, moist[i + w]) }; return Int(m) }
    /// Banks stay damp; the rest lives on what falls and dries out, the sooner the warmer. Without weather nothing falls and nothing dries.
    private func drink(_ i: Int, _ t: Tile, _ w: Float, _ x: Rules, _ r: Realm) { if t.soil.isSea || t.water >= 60 { moist[i] = 255; return }
        let near = wettest(beside: i, r.land.width, moist.count) - Self.seepage; var m = Int(moist[i])
        if m < near { m = min(near, m + 12) } else if x.weather, w > -8 { let loss = Float(m) / Float(Self.usual) * max(0.25, 1 + w / 26); m -= Int(loss + r.dice.roll()) }
        moist[i] = UInt8(clamping: max(m, near)) }
    /// 0 dust ... 0.5 as usual ... 1 a bank.
    public func damp(_ i: Int) -> Float { Float(moist[i]) / 255 }
    /// How well wild plants drink here, 1 is usual. Those of the dry countries never needed much.
    private func lush(_ i: Int, _ b: Biome) -> Float { let x = 0.4 + 1.2 * damp(i); return b.isDry ? max(1, x) : x }
    /// How fast wheat ripens on this tile in this age, 1 is usual. A tended field bears drought better than a wild one.
    public func yield(_ i: Int, _ r: Realm) -> Float { r.land[i].frost < 100 ? r.age.climate.crops * (0.6 + 0.8 * damp(i)) : 0 }
    /// What the fields and the wild plants really did at the last look, 1 is usual. Without a field: what one on ordinary ground would give.
    func harvest(_ r: Realm) -> (bread: Float, wild: Float) { guard let s = kept.state, s.ground > 0 else { return (r.age.climate.crops, r.age.climate.growth) }; let n = Float(s.ground)
        return (s.fields > 0 ? s.bread / Float(s.fields) : r.age.climate.crops * (0.6 + 0.8 * Float(s.damp) / n / 255) * (1 - Float(s.white) / n), s.wild / n) }
    /// Somebody plants something by hand. False: nothing takes root here.
    @discardableResult public func sow(_ g: Growth, _ i: Int, _ r: Realm) -> Bool { let t = r.land[i]
        guard t.isOpen, t.soil.isFertile, t.growth == .none, t.cover == .none, t.char < 90, t.frost < 60, Rules(r).pace(g) > 0, rootsFit(g, i, r) else { return false }
        r.land.plant(i, g, stage: 10); return true }

    private func tend(_ i: Int, _ tile: Tile, _ x: Rules, _ r: Realm) { var t = tile
        // Somebody else dug or piled it up, or named another soil: height and soil agree again.
        if !agrees(t), !(r.plan.shape == .city && !t.isTouched && t.rise == 0) { r.land.edit(i) { t in if t.soil.isSea, t.rise > t.soil.rise { t.rise = t.soil.rise } else { Land.settle(&t, raised: t.rise < 0) }; t.isTouched = true }; t = r.land[i]; water.add(i); r.land.around(i) { water.add($0) } }
        if stood[i], t.growth == .none, t.char == 0, !t.isBuilt, x.bites { bite(back: i, r) }; stood[i] = t.growth == .tree && t.stage > 100
        if t.fire > 0 { fires.add(i) }; if t.cover == .solder || t.cover == .etchant { molten.add(i) } else if t.cover == .gliderUp || t.cover == .gliderDown { cells.add(i) }
        if t.biome == .emberfield, t.cover == .none, t.fire == 0, t.char == 0, !t.isBuilt, r.dice.roll() < 0.00015, !r.isLaw("ruin.mercy") {
            var neighbours = 0
            r.land.around(i) { if r.land[$0].biome == .emberfield { neighbours += 1 } }
            if neighbours >= 3 { ignite(i, r) }
        }
        if t.heat != 0 { warm(i, t, r); t = r.land[i] }
        // Winter adds its own snow. All else goes by the year as a whole.
        let w = Float(t.heat) - t.chill(x.climate.warmth, 0)
        if t.water > 0 { wet(i, t, w, r) }
        if laid[i] == 0 && x.cold == 0 || !winter(i, t, w, x, r) { frost(i, t, w, x, r) }; drink(i, t, w, x, r)
        if !t.soil.isSea { state.ground += 1; state.damp += Int(moist[i]); if Int(t.frost) - Int(laid[i]) > 60 { state.white += 1 } else { state.wild += x.climate.growth * lush(i, t.biome) }
            if t.cover == .field { state.fields += 1; state.bread += yield(i, r) } }
        if t.char > 0, t.fire == 0, r.dice.roll() < (t.water > 0 ? 24 : 12) / Self.year { r.land.edit(i) { $0.char -= min($0.char, 6) } }
        if t.magic > 0, r.dice.roll() < 0.2, t.biome != .lanternHollow { r.land.edit(i) { $0.magic -= min($0.magic, 5) } }
        if t.taint > 0 {
            // A sick patch can still spread disease. Below that threshold the
            // last purple flecks are just dirt; don't keep them for decades.
            if t.taint <= 60, t.frost < 8, t.cover != .bitrot, t.cover != .etched {
                let loss: UInt8 = t.hasPool || t.fire > 0 ? 4 : 1
                r.land.edit(i) { $0.taint -= min(loss, $0.taint) }
            } else if r.dice.roll() < (t.taint > 80 ? 0.2 : 0.05) { r.land.edit(i) { $0.taint -= 1 } }
        }
        if t.cover != .none { wear(i, t, w, r) }
        guard !t.isBuilt else { return }
        if t.soil == .sand || t.soil == .soil, x.erosion { erode(i, t, r) }
        guard t.isOpen, t.soil.isFertile else { if t.growth.isPlant, t.soil.isSea || t.water >= 60 { r.land.edit(i) { $0.growth = .none; $0.stage = 0 } }; return }
        if t.biome != .none { spread(i, t, x, r) }; grow(i, r.land[i], w, x, r) }

    @inline(__always) private func agrees(_ t: Tile) -> Bool { switch t.soil { case .deep: t.rise <= -3; case .ocean: t.rise == -2; case .shallows: t.rise == -1; case .hills: t.rise >= 2; case .mountain: t.rise >= 5; case .summit: t.rise >= 8; default: t.rise >= 0 } }

    /// The ladder of heat, which ends in solder. It cools by itself.
    private func warm(_ i: Int, _ t: Tile, _ r: Realm) { let h = Int(t.heat); let step = max(1, abs(h) / 14)
        if h > 48, t.fire == 0, r.dice.roll() < 0.4 { ignite(i, r) }
        if h > 70, t.cover != .solder, !t.isBuilt, !t.cover.isWall, r.dice.roll() < 0.35 { switch t.soil { case .soil: if t.water == 0 { r.land.edit(i) { t in t.soil = .sand; t.biome = .none; if t.growth.isPlant { t.growth = .none }; t.isTouched = true } }; case .sand, .hills: if h > 85 { pour(.solder, i, 2, r) }; case .mountain, .summit: if h > 94 { r.land.lift(i, -1); pour(.solder, i, 1, r) }; default: break } }
        if r.land[i].heat == t.heat { r.land.edit(i) { $0.heat = Int8(h > 0 ? h - step : h + step) } } }

    private func wet(_ i: Int, _ t: Tile, _ w: Float, _ r: Realm) { guard t.frost <= 128 else { return }; let s = t.surface; var runs = false; r.land.around(i) { j in
            guard !runs else { return }; let u = r.land[j]
            if u.water < 255, s - u.surface > 1, !u.cover.isWall, !u.isBuilt || u.soil.isSea, u.frost <= 128 || u.water == 0 { runs = true }
        }; if runs { water.add(i) }
        // Puddles soak away; what is really hot steams.
        if t.heat > 35 { r.land.edit(i) { $0.water -= min($0.water, 20) }; if r.dice.roll() < 0.1 { puff(i, r) } } else if !t.soil.isSea, r.dice.roll() < (w > 20 ? 0.8 : 0.35) { r.land.edit(i) { $0.water -= min($0.water, 4) } } }

    /// The colder, the sooner and the deeper. Open water keeps its shore mild; the sea freezes outward from the land, and the deep never does.
    private func frost(_ i: Int, _ t: Tile, _ w: Float, _ x: Rules, _ r: Realm) {
        if w < -20, t.frost < (w < -30 ? 192 : w < -25 ? 128 : 64), t.cover != .solder, t.fire == 0 { var beside = 0.06 as Float, open = false, held = false
            r.land.around(i) { let u = r.land[$0]; if u.frost > 100 { beside += 0.07 }; if u.rise < -1, u.frost == 0 { open = true } else { held = true } }
            if t.rise < -2, w > -75 || !held { return }
            if t.rise == -2 { guard held else { return }; beside *= 0.3 } else if open { beside *= 0.3 }
            if r.dice.roll() < beside * min(1, max(0.2, (-20 - w) / 25)) { r.land.edit(i) { $0.frost = UInt8(min(255, Int($0.frost) + 64)) } } }
        else if t.frost > 0, w > -8, !x.noThaw || t.heat > 20, r.dice.roll() < (w > 15 ? 0.4 : 0.15) { melt(i, min(64, Int(t.frost)), r) } }

    /// The snow of the calendar. It begins on the coldest ground, creeps from white tile to white tile, and goes again from its edges. False: none of its business.
    private func winter(_ i: Int, _ t: Tile, _ usual: Float, _ x: Rules, _ r: Realm) -> Bool {
        if t.frost < laid[i] { laid[i] = t.frost }
        // Where it freezes all year long, the age sees to it.
        guard usual >= -20 else { return false }
        var w = x.warmth(t), white = 0, open = 0
        let isSea = t.soil.isSea, isWater = t.water >= 60
        // Only shallow water freezes, and it is as cold as its shore.
        if isSea { guard laid[i] > 0 || t.rise == -1 && x.cold > 0.5 else { return false }
            w = 0; if x.cold > 0.5 { r.land.around(i) { let u = r.land[$0]; if !u.soil.isSea { w = min(w, x.warmth(u)) } else if laid[$0] > 128, x.cold > 0.9 { w = min(w, -21) } } } }
        else if w > -17, laid[i] == 0 { return false }
        r.land.around(i) { if r.land[$0].frost >= 48 { white += 1 } else { open += 1 } }
        if x.cold > 0, w < -20 { let full = isWater ? 192 : Self.cloak, room = full - Int(t.frost)
            guard room > 0, t.fire == 0, t.cover != .solder, r.dice.roll() < min(1, (-20 - w) / 6) * (0.02 + 0.09 * Float(white)) else { return true }
            let n = UInt8(min(room, isWater ? 64 : 48)); r.land.edit(i) { $0.frost += n }; laid[i] += n; return true }
        guard laid[i] > 0 else { return false }
        if w > -17, !x.noThaw || t.heat > 20, r.dice.roll() < (x.cold == 0 ? 0.3 : 0.04) + 0.06 * Float(open) {
            let n = min(laid[i], isWater ? 64 : 48); melt(i, Int(n), r, cools: false); laid[i] -= n }
        return true }
    /// As deep as winter lies on land: less than what makes plants rest and beasts go hungry.
    static let cloak = 96

    /// Snow on land runs off and soaks in; sea ice is already counted in the water below.
    func melt(_ i: Int, _ snow: Int, _ r: Realm, cools: Bool = true) {
        let ice = r.land[i].isIce
        r.land.edit(i) { t in
            t.frost -= UInt8(snow)
            if !t.soil.isSea, !t.isBuilt {
                // The thaw of every spring soaks in where it lies and leaves no puddles.
                let water = Int(t.water) + (snow + 7) / 8; t.water = cools ? UInt8(clamping: water) : max(t.water, UInt8(min(water, Int(Tile.poolDepth) - 1)))
                if cools, t.heat > -24 { t.heat = max(-24, t.heat - Int8((snow + 3) / 4)) }
            }
        }
        moist[i] = UInt8(clamping: Int(moist[i]) + snow / 4)
        if ice, !r.land[i].isIce { water.add(i); tell(.thawed, i, r) }
    }

    /// What covers do as time goes by.
    private func wear(_ i: Int, _ t: Tile, _ w: Float, _ r: Realm) { switch t.cover {
        case .slag: if r.dice.roll() < (t.water > 0 ? 0.25 : 0.1) / Self.year { r.land.edit(i) { t in t.cover = .none; t.depth = 0; if t.growth == .none, r.dice.roll() < 0.12 { t.growth = .copper; t.stage = 120 } } }
        case .etched: if r.dice.roll() < 0.5 / Self.year { r.land.bare(i) }
        case .saltsand: if r.land[i].growth.isPlant { r.land.edit(i) { $0.growth = .none; $0.stage = 0 } }
        case .wallIce: if w > 4, r.dice.roll() < 0.3 { r.land.edit(i) { t in if t.depth > 6 { t.depth -= 6 } else { t.cover = .none; t.depth = 0; t.water = UInt8(min(255, Int(t.water) + 40)) } } } else if w < -20, t.depth < 60 { r.land.edit(i) { $0.depth = min(60, $0.depth + 4) } }
        case .wallHedge: if t.depth < 90, r.dice.roll() < 0.05 { r.land.edit(i) { $0.depth += 1 } }
        case .road, .field: if r.land.owner[i] == 0, !t.isBuilt, t.isTouched, r.dice.roll() < (t.cover == .road ? 0.05 : 0.35) / Self.year { r.land.edit(i) { t in t.cover = .none; t.depth = 0; if t.growth == .wheat { t.growth = .none; t.stage = 0 } } }
        default: break } }

    /// The sea nibbles at bare shore; where it does not reach, sand turns to soil again.
    private func erode(_ i: Int, _ t: Tile, _ r: Realm) {
        guard t.rise == 0, t.cover == .none, t.growth != .tree, t.frost < 60 else { return }
        let exposure = r.dice.roll() * Self.year
        guard exposure < 0.1 else { return }
        var sea = 0, green = 0
        r.land.around(i) { let u = r.land[$0]; if u.soil.isSea, u.water > 40, !u.isIce { sea += 1 }; if u.biome != .none { green += 1 } }
        if t.soil == .soil, exposure < Float(sea) * (t.growth.isPlant ? 0.005 : 0.025) { r.land.shape(i, .sand) }
        if t.soil == .sand, sea == 0, green >= 2, exposure < Float(green) * (t.water > 0 ? 0.025 : 0.01) {
            r.land.edit(i) { $0.soil = .soil; $0.isTouched = true }
        }
    }

    /// How strongly a country pushes now: its own strength, the age's favour, and the less the more of the world it has already.
    func push(_ b: Biome, _ age: Age) -> Float { let x = Self.push[Int(b.rawValue)], share = Float(kept.counts[Int(b.rawValue)]) / Float(area); return x.strength * (x.age == age ? 2.2 : 1) * max(0.15, 1.25 - share * 3) }
    private static let push: [(strength: Float, age: Age?, stimulus: BiomeInfo.Stimulus?)] = Biome.allCases.map { ($0.info.strength, $0.info.age, $0.info.stimulus) }
    private func spread(_ i: Int, _ t: Tile, _ x: Rules, _ r: Realm) { let roll = r.dice.roll() * Self.year; guard roll < 1.2 else { return }; let w = r.land.width, way = r.dice.below(4), j = i + (way == 0 ? 1 : way == 1 ? -1 : way == 2 ? w : -w)
        guard j >= 0, j < r.land.tiles.count, way > 1 || j / w == i / w, t.char < 100 || t.biome == .emberfield else { return }; let u = r.land[j]; guard u.biome != t.biome, u.isOpen, u.soil.isFertile, u.cover == .none else { return }
        // Some only creep when they are given what they like.
        let mine = Self.push[Int(t.biome.rawValue)]; var eager: Float = mine.age == x.age ? 2 : 1
        switch mine.stimulus { case .water?: eager *= 0.4 + 1.2 * damp(j); case .fire?: eager *= t.char > 20 || u.char > 20 || t.fire > 0 ? 3 : 0.4; case .magic?: eager *= t.magic > 30 || u.magic > 30 ? 3 : 0.35; case .taint?: eager *= t.taint > 30 || u.taint > 30 ? 3 : 0.35; case .current?: eager *= t.heat > 20 || t.growth == .copper ? 3 : 0.7; case nil: break }
        eager *= max(0.2, x.climate.growth)
        if u.biome == .none { guard x.grass, u.char < 160, roll < 0.2 * eager else { return } } else {
            guard x.over, u.char < 160, !u.growth.isOre else { return }
            let a = push(t.biome, x.age), b = push(u.biome, x.age)
            let roots: Float = u.growth == .tree ? 0.1 : u.growth.isPlant ? 0.5 : 1
            guard a > b * 1.15, roll < 0.03 * eager * roots * min(3, a / b) else { return }
        }
        r.land.edit(j) { t2 in t2.biome = t.biome; t2.isTouched = true }; if u.biome != .none, t.biome == .carcosa { tell(.discovered, j, r, every: 120) } }

    /// A new root may wait for a passer-by. Do the same when a sapling
    /// thickens, but only on the two birthdays on which its figure changes.
    func rootsFit(_ g: Growth, _ i: Int, _ r: Realm, stage: UInt8 = 0, strain: Biome? = nil) -> Bool {
        var t = r.land[i]; guard !t.isBuilt, !t.isBarred else { return false }
        if let strain { t.strain = strain }
        guard let d = SpawnGround.root(g, t, i, stage) else { return true }
        guard Picture.furniture(t.cover, 0) == nil else { return false }
        let p = r.land.middle(i) + Picture.plantOffset(g, i), half = SIMD2(d.x, d.y)
        let top = Float(t.rise) * 0.25 + d.z, world = r.people as? CrowdWorld
        var free = true
        r.people.near(p, 4) { b in
            guard !b.isDead, b.place.z < top else { return true }
            let room = world?.bodyRoom(b) ?? BodyRoom(b.kind)
            let q = SIMD2(b.place.x, b.place.y)
            free = !all(simd_abs(q - p) .< half + room.radius)
            return free
        }
        return free
    }
    private func grow(_ i: Int, _ t: Tile, _ w: Float, _ x: Rules, _ r: Realm) { let g = t.growth, c = x.climate, wild = c.growth * lush(i, t.biome)
        // Cold ash feeds whatever comes up in it, until it is used up. Soot is no such thing.
        let fed = wild * (t.char > 0 && t.char < 90 && t.heat < 10 && t.taint < 30 ? 1 + Float(t.char) / 60 : 1)
        let tempo = x.tempo(t.biome)
        if g == .none { guard t.biome != .none, t.cover == .none, t.char < 90, t.fire == 0, t.frost < 100 || t.biome.isHardy else { return }; let roll = r.dice.roll() * Self.year
            // Thick growth supports more seedlings even before the canopy closes.
            let chance = 0.05 * fed * tempo * (x.dense ? 1.5 : 1)
            if x.seeds, roll < chance { sprout(i, r, x) } else if x.seeds, roll < chance + 0.5 * fed * tempo * t.biome.woods * x.pace(.tree) {
                // A gap in a wood is seeded by the trees around it, the sooner the more of them still stand.
                var parents = 0; r.land.around(i) { let u = r.land[$0]; if u.growth == .tree, u.stage >= 150 { parents += 1 } }
                if parents > r.dice.below(4), hasRoom(i, x, r), rootsFit(.tree, i, r) { r.land.plant(i, .tree) }
            } else if x.ores, roll > Self.year - 0.0036, ores(near: i, r) < 2 { if let o = pick(t.biome.info.ores, r), rootsFit(o, i, r) { r.land.plant(i, o) } }; return }
        if g == .bones { if r.dice.roll() < 0.12 / Self.year { r.land.edit(i) { $0.growth = .none; $0.stage = 0 } }; return }
        guard g.isPlant, t.fire == 0 else { return }; let home = t.strain == .none ? t.biome : t.strain, yearly = (g == .wheat && (t.cover != .field || r.land.owner[i] == 0) ? x.pace(.grass) : x.pace(g)) * fed, pace = g == .mushroom ? yearly : yearly * tempo
        // Under snow everything rests. What is soft dies back to the root, and that comes up with the thaw.
        if t.frost >= 100, !home.isHardy { if g != .tree, g != .wheat, t.stage > 10, home.warmth > -10, r.dice.roll() < 2 / Self.year { r.land.edit(i) { $0.stage = 10 } }; return }
        // A stranger in the wrong country, and drought.
        if g != .wheat, r.dice.roll() < (g == .tree ? 0.2 : 0.6) / Self.year { let isStrange = t.strain != .none && t.strain != t.biome && !x.roots && !(t.biome.info.guests.contains(t.strain)) && !t.strain.info.guests.contains(t.biome)
            let dries = w > 20 && moist[i] < 40 && !home.isDry && r.dice.roll() < 0.12
            if isStrange || dries { stood[i] = false; r.land.edit(i) { $0.growth = .none; $0.stage = 0; $0.strain = .none }; return } }
        if t.stage < Tile.ripe {
            if pace > 0, r.dice.roll() < (g == .tree ? 2 : 10) * pace / Self.year {
                let next = UInt8(min(200, Int(t.stage) + 20))
                if t.stage < 70 && next >= 70 || t.stage < 150 && next >= 150 {
                    guard rootsFit(g, i, r, stage: next) else { return }
                }
                r.land.edit(i) { $0.stage = next }; if t.stage >= 180 { tell(.sprouted, i, r, every: 20) }
            }
            return
        }
        // Full grown: fruit, seeds, and in the end room for others.
        if g == .bush, t.biome.fruits, yearly > 0, r.dice.roll() < 0.01 * yearly * x.bears(t.biome) { r.land.edit(i) { $0.growth = .fruit; $0.stage = 200 }; return }
        // What nobody has picked by winter falls.
        if g == .fruit, x.seasons, x.season == .winter, r.dice.roll() < 0.03 * t.biome.swing { r.land.edit(i) { $0.growth = .bush }; return }
        if g != .wheat, pace > 0, r.dice.roll() < (g == .tree ? 0.1 : 0.5) * pace / Self.year { let far = g == .tree ? 1 : 3, a = i % r.land.width + r.dice.below(far * 2 + 1) - far, b = i / r.land.width + r.dice.below(far * 2 + 1) - far; if a >= 0, b >= 0, a < r.land.width, b < r.land.depth { let j = b * r.land.width + a, u = r.land[j]
            if u.isOpen, u.soil.isFertile, u.growth == .none, u.cover == .none, u.char < 90, u.biome != .none, u.biome == home || x.roots || u.biome.info.guests.contains(home), hasRoom(j, x, r), rootsFit(g, j, r, strain: home) { r.land.plant(j, g == .fruit ? .bush : g, strain: home) } } }
        // What grows slowly in a hard age also ages slowly.
        if g != .wheat, r.dice.roll() < (g == .tree ? 0.4 : 5.4) * min(1, wild) / Self.year { if t.stage < 250 { r.land.edit(i) { $0.stage += 5 } } else { stood[i] = false; r.land.edit(i) { $0.growth = .none; $0.stage = 0; $0.strain = .none } } } }

    func pick(_ all: [(Growth, Float)], _ r: Realm) -> Growth? { var x = r.dice.roll() * all.reduce(0) { $0 + $1.1 }; return all.first { x -= $0.1; return x < 0 }?.0 ?? all.last?.0 }
    private func ores(near i: Int, _ r: Realm) -> Int { r.land.under(r.land.middle(i), Brush(radius: 4)).reduce(0) { $0 + (r.land[$1].growth.isOre ? 1 : 0) } }
    /// Each country is only so thick: the brake on all that grows.
    private func hasRoom(_ i: Int, _ x: Rules, _ r: Realm) -> Bool { let w = r.land.width, a = i % w, b = i / w; var n = 0, all = 0; for dy in -1...1 { for dx in -1...1 where a + dx >= 0 && b + dy >= 0 && a + dx < w && b + dy < r.land.depth { all += 1; if r.land[(b + dy) * w + a + dx].growth != .none { n += 1 } } }
        return Float(n) < Float(all) * r.land[i].biome.thick * (x.dense ? 1.5 : 1) }
    /// A felled tree may take it personally: whoever stands by is hit, and now and then the stump walks off.
    private func bite(back i: Int, _ r: Realm) { let p = r.land.middle(i); var near: BodyID?; r.people.near(p, 2) { b in if r.has(b.id, tag: .person) { near = b.id; return false }; return true }; guard let id = near else { return }
        r.harm(id, 12, .crush); r.afflict(id, "afraid", for: 8); r.cheer(id, -0.2, "It was the TREE. The tree hit me."); let walkers = Lore.species.values.filter { Lore.find(.species, $0.id)?.tags.all.filter { $0 == .plant || $0 == .wood }.count == 2 }.map(\.id).sorted()
        if r.dice.roll() < 0.3, let s = r.dice.pick(walkers), let w = r.create(s, at: p) { r.feel(w, for: id, -1) } }
    /// Around the houses of a village the country of its people's kind spreads.
    func homeland(_ r: Realm) { guard r.isLaw("land.home"), !r.structures.isEmpty, r.dice.roll() < 4 / (3 * Self.year) else { return }; guard let n = r.dice.pick(r.structures.keys.sorted()), let s = r.structures[n], s.group != 0, let g = r.groups[s.group], let who = g.leader ?? r.members[s.group]?.min(), let kind = r.souls[who]?.species, let home = r.dice.pick(Lore.species[kind]?.biomes ?? []) else { return }
        for _ in 0..<4 { guard let i = r.land.index(s.middle + SIMD2(r.dice.roll() - 0.5, r.dice.roll() - 0.5) * 11) else { continue }; let t = r.land[i]; if t.isOpen, t.soil.isFertile, t.cover == .none, t.growth != .tree, !t.growth.isOre, t.biome != home, home != .none { r.land.edit(i) { $0.biome = home; $0.isTouched = true } } } }
    /// Something of the country comes up here, if there is room and the laws allow its kind.
    func sprout(_ i: Int, _ r: Realm, _ rules: Rules? = nil) { let x = rules ?? Rules(r), t = r.land[i]; guard t.biome != .none, t.isOpen, let g = pick(t.biome.info.plants, r), hasRoom(i, x, r) else { return }
        // Tree seeds usually fall close to their parent. Only a few distant ones take root.
        if rules != nil, g == .tree, !x.treesFast, r.dice.roll() > 0.25 { return }
        guard g.isOre ? x.ores : g == .wheat || x.pace(g) > 0, rootsFit(g, i, r) else { return }; r.land.plant(i, g == .fruit ? .bush : g == .wheat ? .grass : g) }
}
extension Biome { @inline(__always) var thick: Float { Self.thicks[Int(rawValue)] }; private static let thicks = allCases.map(\.info.cover)
    @inline(__always) var isDry: Bool { Self.drylands[Int(rawValue)] }; private static let drylands = allCases.map { $0.info.tags.contains(.dry) }
    /// What grows here has never known anything but snow.
    @inline(__always) var isHardy: Bool { Self.hardy[Int(rawValue)] }; private static let hardy = allCases.map { $0.info.warmth < -20 }
    /// Which part of its plants are trees.
    @inline(__always) var woods: Float { Self.wooded[Int(rawValue)] }; private static let wooded = allCases.map { b in let all = b.info.plants.reduce(0) { $0 + $1.1 }; return all == 0 ? 0 : b.info.plants.reduce(0) { $0 + ($1.0 == .tree ? $1.1 : 0) } / all }
    var fruits: Bool { Self.fruity[Int(rawValue)] }; private static let fruity = allCases.map { b in b.info.plants.contains { $0.0 == .fruit } } }
