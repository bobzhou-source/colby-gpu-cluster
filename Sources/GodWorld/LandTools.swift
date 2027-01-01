import Foundation
import simd
import VoxelEngine
import WorldSim

extension Tile {
    mutating func plantWithBrush(_ g: Growth, stage: UInt8) {
        plant(g, stage: stage)
        if g == .wheat { cover = .field }
    }
    var stamped: Tile {
        var copy = self; copy.isBuilt = false; copy.isTouched = true; return copy
    }
}

// What the god does to the ground, and what it reads there.
extension LandDomain {
    private static func block(_ a: String, _ b: String, _ c: String? = nil) -> [String] { let l = { (x: String) in String(repeating: x, count: 8) }; let t = c ?? "."; return [".." + String(repeating: t, count: 4) + "..", "." + String(repeating: t, count: 6) + ".", l(a), l(a), l(a), l(b), l(b), l(b)] }
    /// The palette letter nearest to a colour.
    private static func letter(_ c: UInt32) -> String { func d(_ x: UInt32) -> Int { [16, 8, 0].reduce(0) { let k = Int(x >> UInt32($1) & 255) - Int(c >> UInt32($1) & 255); return $0 + k * k } }; return String(Icon.palette.filter { $0.key != "." }.min { (d($0.value), $0.key) < (d($1.value), $1.key) }!.key) }
    private static let soils: [(Soil, String, String, [String])] = [(.deep, "Trench", "As deep as the board allows.", block("B", "k")), (.ocean, "Water", "Open sea, floor included.", block("b", "B")), (.shallows, "Shallows", "Ankle-deep and full of opinions.", block("c", "b")), (.sand, "Sand", "Dry, warm, everywhere afterwards.", block("s", "s")), (.soil, "Soil", "Plain earth, ready for anything.", block("n", "N")), (.hills, "Hills", "Something to look down from.", block("n", "n", "n")), (.mountain, "Mountain", "Stops armies and conversations.", block("g", "G", "g")), (.summit, "Summit", "Snow included.", block("g", "G", "w"))]
    private static let walls: [(Cover, [String])] = [(.wallStone, "g"), (.wallPlank, "n"), (.wallHedge, "e"), (.wallBrass, "y"), (.wallIce, "c"), (.wallGlass, "w"), (.wallLight, "y"), (.wallGrumbling, "P")].map { c, l in (c, (0..<8).map { $0 % 3 == 2 ? "kkkkkkkk" : $0 % 2 == 0 ? "\(l)\(l)\(l)k\(l)\(l)\(l)k" : "\(l)k\(l)\(l)\(l)k\(l)\(l)" }) }
    private static let plants: [(Growth, String)] = [(.tree, "Trees"), (.grass, "Grass"), (.bush, "Bushes"), (.fruit, "Fruit bushes"), (.flower, "Flowers"), (.mushroom, "Mushrooms"), (.wheat, "Wheat"), (.stone, "Boulders"), (.copper, "Copper vein"), (.silicon, "Silicon vein"), (.gold, "Gold vein"), (.cobalt, "Cobalt vein"), (.moonstone, "Moonstone"), (.bones, "Bones")]
    static let drawings: [(id: String, name: String, hint: String)] = [("moon", "Crescent", "For those who sleep badly."), ("dog", "Good dog", "Yes you are."), ("snail", "Snail shell", "Slowly inward."), ("arm", "Beckoning arm", "It would like a word."), ("maze", "Labyrinth", "The exit is a matter of belief."), ("chip", "Microchip", "Fourteen legs, no knees."), ("castle", "Battlements", "Teeth for the horizon."), ("gear", "Gear", "Turns only in spirit."), ("star", "Seven-point star", "Best not to stand in the middle."), ("heart", "Heart", "Visible from the moon, which was the idea."), ("eye", "Open eye", "It noticed you first."), ("wave", "Three waves", "The sea, for people inland."), ("key", "Lost key", "Found it."), ("fish", "Fish", "This big. Honestly.")]

    public static let powers: [Power] = { var p: [Power] = soils.map { Power("land.\($0.0)", .land, "Ground", $0.1, $0.2, .brush, icon: $0.3) }
        func add(_ id: String, _ tab: PowerTab, _ g: String, _ n: String, _ h: String, _ u: Power.Use = .brush, _ icon: [String] = []) { p.append(Power("land." + id, tab, g, n, h, u, icon: icon)) }
        add("raise", .land, "Shape", "Raise", "One step up.", .brush, block("n", "N", "l")); add("lower", .land, "Shape", "Dig", "One step down. Water will find it.", .brush, block("N", "k")); add("level", .land, "Shape", "Level", "Everything as high as where you began."); add("smear", .land, "Shape", "Smear", "Drags the ground along like wet paint."); add("stir", .land, "Shape", "Stir", "Swaps tiles until nobody recognises the street.")
        add("copy", .land, "Shape", "Copy land", "Takes the ground under the brush as a stamp.", .click); add("stamp", .land, "Shape", "Stamp land", "Prints it again, somewhere else.", .click)
        add("sponge", .land, "Tools", "Sponge", "Ash, blood, salt and whatever that was."); add("sickle", .land, "Tools", "Sickle", "Takes the plants, leaves the country."); add("axe", .land, "Tools", "Axe", "Only trees. The trees know."); add("pick", .land, "Tools", "Pickaxe", "Boulders, veins and walls of stone."); add("spade", .land, "Tools", "Spade", "Lifts the country off its soil like turf."); add("bucket", .land, "Tools", "Bucket", "Takes water, solder and etchant away. Where to, it does not say."); add("wreck", .land, "Tools", "Wrecking ball", "Walls, roads, fields and vents.")
        for (c, icon) in walls { let e = Lore.find(.cover, "\(c)")!; add("\(c)", .land, "Walls", e.name, e.line, .brush, icon) }; add("road", .land, "Walls", "Road", "People will use it at once and thank nobody.", .brush, ["kkkkkkkk", "gggggggg", "gggggggg", "ywywywyw", "gggggggg", "gggggggg", "gggggggg", "kkkkkkkk"])
        add("gliderUp", .land, "Living ground", "Rising lights", "Small lights that breed by strict rules and leave hills.", .click, ["........", "...l....", "....l...", "..lll...", "........", "nnnnnnnn", "nnnnnnnn", "NNNNNNNN"]); add("gliderDown", .land, "Living ground", "Sinking lights", "The same lights, but they leave holes.", .click, ["........", "...p....", "....p...", "..ppp...", "........", "nnn..nnn", "nnn..nnn", "NNNNNNNN"])
        for d in drawings { add("plot." + d.id, .land, "Plotter", d.name, d.hint, .click) }
        for b in Biome.real { let x = b.info, a = letter(x.colour), c = letter(x.second); add("seed.\(b)", .nature, "Countries", x.title, x.line, .brush, [".\(c)...\(c)..", "\(c)\(c)\(c).\(c)\(c)\(c).", ".\(c)...\(c)..", String(repeating: a, count: 8), String(repeating: a, count: 8), "\(a)\(c)\(a)\(a)\(a)\(c)\(a)\(a)", String(repeating: "n", count: 8), String(repeating: "N", count: 8)]) }
        for (g, n) in plants { let e = Lore.find(.growth, "\(g)")!; add("plant.\(g)", .nature, g.isPlant ? "Plants" : "Veins", n, e.line) }
        add("compost", .nature, "Plants", "Compost", "Whatever belongs here comes up, now."); add("treefeed", .nature, "Plants", "Tree feed", "Seedlings where the country has trees, and old ones overnight.")
        add("water", .nature, "Elements", "Pour water", "Runs downhill and stays in holes.", .brush, block("c", "b", "c")); add("coolant", .nature, "Elements", "Coolant", "Puts out fires, sets solder, chills tempers.", .brush, block("c", "e", "w")); add("fire", .nature, "Elements", "Fire", "Needs something dry. Finds it.", .brush, ["...o....", "..oo.o..", "..oyoo..", ".ooyyoo.", ".oyyyyo.", ".oywwyo.", "..owwo..", "NNNNNNNN"]); add("solder", .nature, "Elements", "Molten solder", "Runs, shines, sets. In that order.", .brush, block("o", "r", "y")); add("etchant", .nature, "Elements", "Etchant", "One bath takes the green, a second the rest.", .brush, block("l", "e", "y")); add("heat", .nature, "Elements", "Hot air", "Thaws, dries, lights, and in the end melts."); add("cold", .nature, "Elements", "Cold air", "Ice you can walk on, until it is not."); add("saltsand", .nature, "Elements", "Salt sand", "Nothing grows here for a while, and no nest creeps over it.")
        for k in ["ventsteam", "ventetch", "ventsolder"] { let e = Lore.find(.landmark, k)!; add(k, .nature, "Vents", e.name, e.line, .click) }
        return p }()

    public func wield(_ s: Stroke, _ r: Realm) -> String? { let id = String(s.power.dropFirst(5))
        if id.hasPrefix("plant."), let g = Self.plants.first(where: { "\($0.0)" == id.dropFirst(6) })?.0 {
            let (stage, places) = s.planting(g, on: SpawnGround(r), seed: r.plan.seed)
            for i in places { r.land.edit(i) { $0.plantWithBrush(g, stage: stage) } }
            return nil
        }
        let all = r.land.under(s.at, s.brush, salt: s.salt), free = all.filter { !r.land[$0].isBuilt }
        if id.hasPrefix("set.") { return set(String(id.dropFirst(4)), s, r) }
        if let x = Self.soils.first(where: { "\($0.0)" == id }) { for i in free { r.land.shape(i, x.0); r.land.edit(i) { t in if t.soil.isSea { t.water = UInt8(-t.floor); t.cover = .none; t.depth = 0 } else { t.water = 0 }; if t.soil == .summit { t.frost = 200 } }; wake(i, r) }; return nil }
        if let x = Self.walls.first(where: { "\($0.0)" == id }) { for i in free where !r.land[i].soil.isSea || x.0 == .wallIce || x.0 == .wallLight { r.land.wall(i, x.0) }; return nil }
        if id.hasPrefix("seed."), let b = Biome.real.first(where: { "\($0)" == id.dropFirst(5) }) { var n = 0; for i in free where r.land[i].soil.isFertile || r.land[i].soil == .sand { r.land.edit(i) { t in if t.soil == .sand { t.soil = .soil }; t.biome = b; t.isTouched = true; t.char = min(t.char, 60); if t.cover == .etched || t.cover == .slag { t.cover = .none } }; n += 1; if r.land[i].growth == .none, r.dice.roll() < 0.25 { sprout(i, r) } }; return n == 0 ? "\(b.info.title) wants soil to hold on to." : nil }
        if id.hasPrefix("plot.") { return plot(String(id.dropFirst(5)), s, r) }
        switch id {
        case "raise", "lower": for i in free { r.land.lift(i, id == "raise" ? 1 : -1); wake(i, r) }
        case "level": if s.isFirst, let i = r.land.index(s.at) { level = r.land[i] }; for i in free { let up = Int(level.rise) - Int(r.land[i].rise); if up != 0 { r.land.lift(i, up); wake(i, r) } }
        case "smear": smear(s, free, r)
        case "stir": for i in free { if let j = r.dice.pick(free) { let a = r.land[i], b = r.land[j]; r.land.edit(i) { $0 = b; $0.isTouched = true }; r.land.edit(j) { $0 = a; $0.isTouched = true }; wake(i, r) } }
        case "copy": let k = s.brush.radius, w = 2 * k + 1; guard let c = r.land.index(s.at) else { return nil }; let x = c % r.land.width, y = c / r.land.width; var t: [Tile] = []; for dy in -k...k { for dx in -k...k { let a = x + dx, b = y + dy; t.append(a >= 0 && b >= 0 && a < r.land.width && b < r.land.depth ? r.land[b * r.land.width + a] : Tile()) } }; kept.stamp = Stamp(width: w, depth: w, tiles: t.withUnsafeBytes { Data($0) }); return "Copied \(w) by \(w). Now stamp it."
        case "stamp": guard let m = kept.stamp, let c = r.land.index(s.at) else { return "Copy some land first." }; let t = m.tiles.withUnsafeBytes { Array($0.bindMemory(to: Tile.self)) }, x = c % r.land.width - m.width / 2, y = c / r.land.width - m.depth / 2
            for k in t.indices { let a = x + k % m.width, b = y + k / m.width; guard a >= 0, b >= 0, a < r.land.width, b < r.land.depth else { continue }; let i = b * r.land.width + a; if !r.land[i].isBuilt { r.land.edit(i) { $0 = t[k].stamped }; wake(i, r) } }
        case "sponge": for i in all { r.land.edit(i) { t in t.char = 0; t.taint = 0; t.blood = 0; t.magic = 0; if [.slag, .etched, .bitrot, .saltsand].contains(t.cover) { t.cover = .none; t.depth = 0 }; if t.growth == .bones { t.growth = .none } } }
        case "sickle": for i in free where r.land[i].growth.isPlant && r.land[i].growth != .tree { r.land.edit(i) { $0.growth = .none; $0.stage = 0 } }
        case "axe": for i in free where r.land[i].growth == .tree { r.land.edit(i) { $0.growth = .none; $0.stage = 0 } }
        case "pick": for i in free { if r.land[i].growth.isOre { r.land.edit(i) { $0.growth = .none; $0.stage = 0 } }; if [.wallStone, .wallBrass, .wallGrumbling, .slag].contains(r.land[i].cover) { r.land.edit(i) { $0.cover = .none; $0.depth = 0 } } }
        case "spade": for i in free { r.land.edit(i) { t in t.biome = .none; if t.growth.isPlant { t.growth = .none; t.stage = 0 } } }
        case "bucket": for i in all { r.land.edit(i) { t in t.water = 0; if t.cover == .solder || t.cover == .etchant { t.cover = .none; t.depth = 0; t.heat = min(t.heat, 20) } }; wake(i, r) }
        case "wreck": for i in free { let c = r.land[i].cover; if c.isWall || c == .road || c == .field { r.land.edit(i) { $0.cover = .none; $0.depth = 0 } } }; for n in r.structures.keys.sorted() { if let b = r.structures[n], b.kind.hasPrefix("vent"), simd_distance(b.middle, s.at) <= Float(s.brush.radius) + 1 { r.heed(.structure(n)); r.structures[n] = nil; if let i = r.land.index(b.middle) { r.land.edit(i) { $0.isBuilt = false; $0.isTouched = true } } } }
        case "road": for i in free where !r.land[i].soil.isSea { r.land.edit(i) { $0.cover = .road; $0.depth = 0; $0.isTouched = true; if $0.growth.isPlant { $0.growth = .none } } }
        case "gliderUp", "gliderDown": let c: Cover = id == "gliderUp" ? .gliderUp : .gliderDown
            for i in s.glider(r.land, seed: r.plan.seed) { r.land.edit(i) { $0.light(c, byHand: true) }; cells.add(i) }
        case "compost": for i in free where r.land[i].isOpen { if r.land[i].growth == .none { if r.dice.roll() < 0.4 { sprout(i, r) } } else if r.land[i].growth.isPlant { r.land.edit(i) { $0.stage = max($0.stage, 200) } }; r.land.edit(i) { $0.char -= min($0.char, 60) } }
        case "treefeed": for i in free where r.land[i].isOpen && r.land[i].soil.isFertile { if r.land[i].growth == .tree { r.land.edit(i) { $0.stage = max($0.stage, 200) } } else if r.land[i].growth == .none, r.land[i].biome != .none, r.dice.roll() < 0.12 { r.land.plant(i, .tree) } }
        case "water": for i in free where r.land[i].frost <= 128 { if r.land[i].cover == .solder { cool(i, r); continue }; r.land.edit(i) { t in t.water = UInt8(min(255, Int(t.water) + 60)); t.fire = 0; if t.cover == .etchant { t.cover = .etched; t.depth = 0 } }; wake(i, r) }
        case "coolant": for i in all { cool(i, r); r.land.edit(i) { t in t.fire = 0; t.heat = min(t.heat, 0); t.char -= min(t.char, 20); if !t.isBuilt, t.water < 24 { t.water = 24 } } }; for id in under(s, r) { r.cure(id, "burning"); r.cure(id, "angry"); r.afflict(id, "wet", for: 8) }
        case "fire":
            var n = 0
            for i in all where ignite(i, r) { n += 1 }
            for id in under(s, r) { r.afflict(id, "burning", for: 6); n += 1 }
            return n == 0 && s.isFirst ? "Nothing here wants to burn." : nil
        case "solder": for i in free { pour(.solder, i, 3, r) }
        case "etchant": for i in free { pour(.etchant, i, 2, r) }
        case "heat", "cold": let up = id == "heat" ? 14 : -14; for i in all { r.land.edit(i) { t in t.heat = Int8(max(-100, min(100, Int(t.heat) + up))); if up < 0 { t.fire = UInt8(max(0, Int(t.fire) - 80)); if t.cover != .solder, t.heat < -40 { t.frost = UInt8(min(255, Int(t.frost) + 64)) } } else if t.frost > 0, t.heat > 15 { t.frost -= min(t.frost, 64) } }; if up < 0 { cool(i, r) } else if r.land[i].cover == .solder { pour(.solder, i, 1, r) } else { wake(i, r) } }; flip(near: s.at, Float(s.brush.radius) + 1, r, to: up > 0)
        case "saltsand": for i in free where !r.land[i].soil.isSea && r.land[i].water < 40 { r.land.edit(i) { $0.cover = .saltsand; $0.depth = 0; $0.isTouched = true; if $0.growth.isPlant { $0.growth = .none } } }
        case "ventsteam", "ventetch", "ventsolder": guard let n = found(id, at: s.at, r) else { return "A vent needs free dry ground." }; r.structures[n]!.isGodmade = true
        default: return nil }
        return nil }
    private func under(_ s: Stroke, _ r: Realm) -> [BodyID] { if !s.chosen.isEmpty { return s.chosen.filter(r.isAlive) }; let tiles = Set(r.land.under(s.at, s.brush, salt: s.salt)); var a: [BodyID] = []; r.people.near(s.at, Float(s.brush.radius) * 1.5 + 1) { b in if !b.isIndoors, r.isAlive(b.id), let i = r.land.index(SIMD2(b.place.x, b.place.y)), tiles.contains(i) { a.append(b.id) }; return true }; return a.isEmpty ? s.beings.filter(r.isAlive) : a }
    private func wake(_ i: Int, _ r: Realm) { water.add(i); r.land.around(i) { water.add($0) } }

    /// The brush carries what lay under it one place further, and picks up what is there now.
    private func smear(_ s: Stroke, _ free: [Int], _ r: Realm) { guard let c = r.land.index(s.at) else { return }; let w = r.land.width, o = SIMD2(c % w, c / w); if s.isFirst { carried = [:] }; var next: [SIMD2<Int>: Tile] = [:]
        for i in free { let k = SIMD2(i % w, i / w) &- o; next[k] = r.land[i]; if let t = carried[k], r.dice.roll() < 0.8 { r.land.edit(i) { $0 = t; $0.isTouched = true }; wake(i, r) } }; carried = next }

    /// The plotter draws a relief: its lines rise two steps out of the ground, or stand as slag islands in water.
    private func plot(_ id: String, _ s: Stroke, _ r: Realm) -> String? { let k = max(9, s.brush.radius * 2); for i in r.land.under(s.at, Brush(radius: k, shape: .square)) where !r.land[i].isBuilt { let q = (r.land.middle(i) - s.at) / Float(k); if Self.isDrawn(id, q) { if r.land[i].soil.isSea { r.land.shape(i, .sand); r.land.edit(i) { $0.water = 0 } }; r.land.edit(i) { t in t.rise = min(12, max(t.rise, 0) + 2); Land.settle(&t, raised: true); t.isTouched = true }; wake(i, r) } }; return nil }
    /// Our own drawings, in -1...1 with y up.
    static func isDrawn(_ id: String, _ q: SIMD2<Float>) -> Bool { let x = q.x, y = q.y, d = simd_length(q), a = atan2(y, x); func disc(_ cx: Float, _ cy: Float, _ s: Float) -> Bool { simd_distance(q, [cx, cy]) < s }; func box(_ l: Float, _ b: Float, _ w: Float, _ h: Float) -> Bool { x >= l && x <= l + w && y >= b && y <= b + h }
        switch id {
        case "moon": return d < 0.9 && !disc(0.38, 0.12, 0.72)
        case "dog": return box(-0.6, -0.3, 1, 0.45) || disc(0.52, 0.32, 0.27) || box(0.6, 0.12, 0.35, 0.17) || box(0.34, 0.5, 0.12, 0.28) || box(0.58, 0.5, 0.12, 0.28) || box(-0.58, -0.62, 0.17, 0.4) || box(0.18, -0.62, 0.17, 0.4) || disc(-0.7, 0.12, 0.16)
        case "snail": let t = (d * 3.2 - a / (2 * .pi)); return d < 0.95 && t - t.rounded(.down) < 0.5
        case "arm": let c = sin((y + 0.9) * 3.1) * 0.32, w = 0.24 - (y + 1) * 0.07; return abs(x - c) < w || disc(c + w + 0.05, (y * 4).rounded() / 4, 0.09)
        case "maze": let ring = Int(d * 5), gap = [0.6, 2.9, -1.4, 1.7, -2.6][min(ring, 4)] as Float; return d < 1 && d * 5 - Float(ring) < 0.45 && ring > 0 && abs(a - gap) > 0.32 / max(0.3, d)
        case "chip": return box(-0.5, -0.6, 1, 1.2) && !disc(-0.28, 0.38, 0.12) || abs(x) < 0.85 && abs(y) < 0.6 && Int((y + 1) * 10) % 3 == 0
        case "castle": return box(-0.85, -0.7, 1.7, 0.8) && !box(-0.15, -0.7, 0.3, 0.45) || y > 0 && y < 0.35 && abs(x) < 0.85 && Int((x + 1) * 7) % 2 == 0 || box(-0.85, 0, 0.35, 0.75) || box(0.5, 0, 0.35, 0.75)
        case "gear": return d > 0.3 && d < (cos(a * 8) > 0 ? 0.95 : 0.7)
        case "star": let k = a / (2 * .pi) * 7, f = abs(k - k.rounded()) * 2; return d < 0.95 - f * 0.55 && d > 0.62 - f * 0.45
        case "heart": let h = SIMD2(x * 1.25, y * 1.2 + 0.15), l = simd_length_squared(h) - 0.6; return l * l * l - h.x * h.x * h.y * h.y * h.y < 0
        case "eye": let lid = 0.55 * (1 - x * x / 0.9); return abs(x) < 0.95 && abs(abs(y) - lid) < 0.11 || d < 0.27 && d > 0.1
        case "wave": return (0..<3).contains { k in abs(y - (Float(k) - 1) * 0.6 - sin(x * 7 + Float(k)) * 0.16) < 0.12 }
        case "key": return disc(-0.55, 0, 0.36) && !disc(-0.55, 0, 0.18) || box(-0.25, -0.08, 1.15, 0.17) || box(0.5, -0.38, 0.13, 0.32) || box(0.74, -0.3, 0.13, 0.24)
        case "fish": return (x * x / 0.42 + y * y / 0.16 < 1 && !disc(0.38, 0.1, 0.08)) || x < -0.5 && x > -0.95 && abs(y) < (-x - 0.45) * 0.9
        default: return false } }

    /// From the page of a tile, control by control.
    private func set(_ what: String, _ s: Stroke, _ r: Realm) -> String? { guard case let .tile(i)? = s.hit, r.land.tiles.indices.contains(i), !r.land[i].isBuilt else { return "Something is built there." }; let n = s.value?.number ?? 0, word: String? = switch s.value { case let .text(x)?: x; case let .list(x)?: x.first; case let .cell(_, x)?: x; default: nil }
        switch what { case "rise": r.land.lift(i, Int(max(-3, min(12, n))) - Int(r.land[i].rise)); case "water": r.land.edit(i) { $0.water = UInt8(max(0, min(1, n)) * 255) }; case "heat": r.land.edit(i) { $0.heat = Int8(max(-100, min(100, n))) }; case "magic": r.land.edit(i) { $0.magic = UInt8(max(0, min(1, n)) * 255) }
        case "biome": guard let b = Biome.allCases.first(where: { "\($0)" == word }) else { return nil }; guard r.land[i].soil.isFertile || b == .none else { return "Nothing takes root on this." }; r.land.edit(i) { $0.biome = b }
        case "growth": guard let g = Growth.allCases.first(where: { "\($0)" == word }) else { return nil }; r.land.plant(i, g, stage: g.isPlant ? 200 : Tile.fullOre)
        case "clean": r.land.edit(i) { t in t.taint = 0; t.char = 0; t.blood = 0; t.magic = 0 }; default: return nil }
        r.land.edit(i) { $0.isTouched = true }; wake(i, r); return nil }

    public func foretell(_ s: Stroke, _ r: Realm) -> String? { guard s.power.hasPrefix("land."), let i = r.land.index(s.at) else { return nil }; let t = r.land[i], id = s.power.dropFirst(5)
        if t.isBuilt, !["sponge", "coolant", "fire", "bucket", "heat", "cold"].contains(id) { return "Built ground stays as it is." }
        switch id {
        case "fire":
            let tiles = r.land.under(s.at, s.brush, salt: s.salt)
            guard let j = tiles.first(where: { Self.takesSpark(r.land[$0]) }) else { return under(s, r).isEmpty ? "will not burn" : "burns" }
            let k = tinder(r.land[j], r)
            return k == 0 ? nil : k > 0.6 ? "burns like paper" : "burns"
        case "solder": return t.water > 30 ? "turns to slag and new ground" : nil; case "stamp": return kept.stamp == nil ? "Copy some land first." : nil
        default: if id.hasPrefix("seed."), !t.soil.isFertile, t.soil != .sand { return "needs soil" }; if id.hasPrefix("plant."), !(t.isOpen && t.soil.isFertile) { return "needs open soil" }; if id.hasPrefix("vent"), t.soil.isSea { return "needs dry ground" }; return nil } }

    public func describe(_ s: Subject, _ r: Realm) -> [Page.Section] { switch s {
        case let .tile(i): guard r.land.tiles.indices.contains(i) else { return [] }; let t = r.land[i], w = r.warmth(t); func part(_ x: UInt8) -> Float { Float(x) / 255 }
            var ground: [Page.Line] = [.init("Ground", t.soil.title), .init("Height", "\(t.rise)", power: "land.set.rise", control: .number(Double(t.rise), -3...12)), .init("Country", t.biome == .none ? "Bare" : t.biome.info.title, colour: t.biome == .none ? nil : t.biome.info.colour, power: "land.set.biome", control: .choice(Biome.allCases.map { ("\($0)", $0 == .none ? "Bare" : $0.info.title) }, now: ["\(t.biome)"], many: false), why: t.soil.isFertile ? nil : "Nothing takes root on this."), .init("Warmth", "\(Int(14 + w / 3)) degrees", bar: max(0, min(1, (w + 100) / 200)), power: "land.set.heat", control: .number(Double(t.heat), -100...100)), .init(t.isIce ? "Ice" : "Water", bar: part(t.water), power: "land.set.water", control: .number(Double(part(t.water)), 0...1)), .init("Magic", bar: part(t.magic), power: "land.set.magic", control: .number(Double(part(t.magic)), 0...1))]
            if t.cover != .none { ground.append(.init(Lore.find(.cover, "\(t.cover)")?.name ?? "\(t.cover)", t.cover.strength > 0 ? "\(t.cover == .etchant ? t.depth & 0x7F : t.depth) of \(t.cover.strength)" : "")) }; for (n, x) in [("Fire", t.fire), ("Ash", t.char), ("Blood", t.blood), ("Filth", t.taint), ("Frost", t.frost)] where x > 0 { ground.append(.init(n, bar: part(x))) }
            if t.char > 0 || t.taint > 0 || t.blood > 0 { ground.append(.init("Clean it", power: "land.set.clean", control: .button)) }
            var out = [Page.Section("Ground", tab: "Ground", ground)]
            var grows: [Page.Line] = [.init("Here grows", Lore.find(.growth, "\(t.growth)")?.name ?? "Nothing", power: "land.set.growth", control: .choice(Growth.allCases.map { ("\($0)", Lore.find(.growth, "\($0)")?.name ?? "Nothing") }, now: ["\(t.growth)"], many: false))]
            if t.growth.isPlant { grows.append(.init(t.stage > 200 ? "Growing old" : t.isRipe ? "Full grown" : "Growing", bar: min(1, Float(t.stage) / 200))) } else if t.growth.isOre { grows.append(.init("Left", bar: Float(t.stage) / 240)) }
            for (g, n) in t.gives.sorted(by: { $0.key.rawValue < $1.key.rawValue }) { grows.append(.init("Gives", "\(n) \(g)")) }; if let l = Lore.find(.growth, "\(t.growth)")?.line { grows.append(.init(l)) }
            out.append(Page.Section("Plants and veins", tab: "Ground", grows)); if t.biome != .none { let x = t.biome.info; out.append(Page.Section("The country", tab: "Ground", [.init(x.line)] + (x.age.map { [Page.Line("Spreads best in", $0.title)] } ?? []) + [.init("Tiles", "\(kept.counts[Int(t.biome.rawValue)])")])) }; return out
        case let .structure(n): guard let v = r.structures[n], v.kind.hasPrefix("vent") else { return [] }; return [Page.Section("Vent", [.init("Now", v.isAwake ? (v.numbers["burst"] ?? 0) > 0 ? "Erupting" : "Gathering itself" : "Asleep"), .init(v.isAwake ? "Lightning or cold puts it to sleep." : "Lightning or heat wakes it.")])]
        case .world: return [Page.Section("Land", tab: "Land", [.init("Size", "\(r.land.width) by \(r.land.depth)"), .init("Trees", "\(r.counts["land.trees"] ?? 0)"), .init("Open water", "\(r.counts["land.water"] ?? 0)"), .init("Burning", "\(r.counts["land.fires"] ?? 0)")])]
        default: return [] } }
    public func list(_ l: Layer, _ r: Realm) -> [Page.Line] { guard l == .biomes else { return [] }; let all = max(1, kept.counts.reduce(0, +)); return Biome.real.map { ($0, kept.counts[Int($0.rawValue)]) }.filter { $0.1 > 0 }.sorted { ($1.1, $0.0.rawValue) < ($0.1, $1.0.rawValue) }.map { .init($0.info.title, "\($1)", bar: Float($1) / Float(all), colour: $0.info.colour) } }
    public func zones(_ l: Layer, _ r: Realm) -> [UInt32]? { switch l { case .biomes: return r.land.tiles.map { $0.biome == .none ? 0 : $0.biome.info.colour }
        case .warmth: return r.land.tiles.map { let w = max(-1, min(1, r.warmth($0) / 80)), k = UInt32(abs(w) * 200); return w > 0 ? 0xFF0000 | (230 - k) << 8 | (200 - k) : (230 - k) << 16 | (235 - k / 2) << 8 | 0xFF }
        default: return nil } }

    /// In daylight the flame lights itself, not the ground. Warm pools of light return at twilight.
    static func firelight(_ r: Realm) -> Float {
        if r.age == .blackout { return 1 }
        if r.age == .longNoon { return 0 }
        let h = Float(r.hour), t = min(1, max(0, max(7 - h, h - 19) * 0.5))
        return t * t * (3 - 2 * t) }

    /// The hottest fuel still standing in each patch feeds its own flame and smoke column.
    public func plumes(_ r: Realm) -> (plumes: [Plume], lights: [Light]) { var (out, lights) = glow(r); func high(_ p: SIMD2<Float>) -> Float { r.land.index(p).map { Float(r.land[$0].rise) * 0.25 } ?? 0 }
        var spots: [Int: (tile: Int, fuel: Float)] = [:]
        for n in fires.list { let i = Int(n), t = r.land[i]; guard t.fire > 0 else { continue }
            let k = (i / r.land.width / 4) * r.land.width + i % r.land.width / 4
            let fuel = Float(t.fire) / 255 * (0.2 + tinder(t, r)) * (t.growth == .tree ? 3 : 1)
            if let old = spots[k], old.fuel > fuel || old.fuel == fuel && old.tile < i { continue }
            spots[k] = (i, fuel) }
        for (_, v) in spots.sorted(by: { ($1.value.fuel, $0.key) < ($0.value.fuel, $1.key) }).prefix(40) {
            let p = r.land.middle(v.tile), t = r.land[v.tile], tree = t.growth == .tree, s = min(1, v.fuel), z = high(p)
            let tall: Float = tree ? 1.6 + 1.7 * s : 0.45 + 1.05 * s, wide: Float = tree ? 0.72 : 0.32 + s * 0.25
            let id = 0x4C41_0000_0000 | UInt64(v.tile)
            out.append(Plume(id: id, kind: .fire, base: SIMD3(p, z), reach: [0, 0, tall], radius: [wide, 0.2], strength: 0.58 + s * 0.42, rate: tree ? 0.8 : 1.3, style: .flow))
            out.append(Plume(id: id | 1 << 41, kind: .smoke, base: SIMD3(p, z + tall * 0.52), reach: [0.7, 0.1, 1.9 + s * 2.8], radius: [wide * 0.58, 0.64 + s * 0.72], strength: 0.32 + s * 0.48, rate: 0.6, style: .flow)) }
        for (n, f) in puffs.enumerated() { out.append(Plume(id: 0x4C42_0000_0000 | UInt64(n), kind: .steam, base: SIMD3(f.at, high(f.at)), reach: [0.2, 0, 1.6], radius: [0.3, 0.8], strength: Float(max(0, 1 - (r.seconds - f.since) / 1.2)), rate: 1, style: .flow)) }
        for n in r.structures.keys.sorted() { guard let v = r.structures[n], v.kind.hasPrefix("vent"), v.isAwake else { continue }; let isUp = (v.numbers["burst"] ?? 0) > 0, z = high(v.middle), base = SIMD3(v.middle, z + 0.3), id = 0x4C43_0000_0000 | UInt64(n); switch v.kind { case "ventsteam": out.append(Plume(id: id, kind: isUp ? .spray : .steam, base: base, reach: [0, 0, isUp ? 4 : 1.2], radius: [0.25, isUp ? 1.4 : 0.5], strength: isUp ? 0.9 : 0.4, rate: 1, style: .flow)); case "ventetch": out.append(Plume(id: id, kind: .spray, base: base, reach: [0, 0, isUp ? 1.6 : 0.5], radius: [0.2, 0.7], strength: isUp ? 0.8 : 0.3, rate: 0.8, color: 0xA9D13F, style: .flow)); default: out.append(Plume(id: id, kind: isUp ? .fire : .smoke, base: base, reach: [0.4, 0, isUp ? 2.4 : 3], radius: [0.35, isUp ? 0.9 : 1.3], strength: isUp ? 1 : 0.4, rate: 0.7, style: .flow)); if isUp { lights.append(Light(position: base + [0, 0, 1], color: 0xFF8026, radius: 7, intensity: 2)) } } }
        return (out, lights) }
}
