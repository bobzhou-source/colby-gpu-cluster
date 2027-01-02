import Foundation
import simd
import VoxelEngine
import WorldSim

/// What the part keeps in mind about one village, worked out anew from the land and the buildings every few seconds. Nothing of it is saved.
final class Town { let id: Ref; var beat: Int
    var zone: [Int] = [], fields: [Int] = [], tillable: [Int] = [], trees: [Int] = [], fruit: [Int] = [], herbs: [Int] = [], ores: [Int] = [], shore: [Int] = [], edge: [Int] = [], roads = Set<Int>(), flames: [Int] = [], flowers = 0
    /// Standing and unfinished buildings and ruins; boats apart. Fields with muck on them; tiles that still want a road.
    var builds: [Ref] = [], boats: [Ref] = [], rich = Set<Int>(), paths: [Int] = [], beds = 0, wantFields = 4, isAlarmed = false, hasFoes = false
    var surveyed = false
    /// How many people what came in this month feeds for a year; trades that cannot wait, and how many of those hands a missing roof keeps busy.
    var got: Float = 0, needed = Set<String>(), roofers = 0
    /// Sheaves brought in since the last feast; no site left for a house.
    var sheaves = 0, isFull = false
    /// Trees in the way of the next house; when the cry of fire last went up.
    var grove: [Int] = [], cried = -99.0
    /// The season it last noticed; ripe wheat waits to be cut; this year's harvest has been counted; what stands outside, in people fed for a year.
    var season: Season?, isReaping = false, isCounted = true, standing: Float = 0
    /// Grown people wait longer for supper; children who could eat now.
    var isSaving = false, kids = 0
    /// Tiles on which something for animals grows; how many animals there is room for; who was last out with them and when; when one was last slaughtered.
    var pasture = 0, pens = 0, drover: BodyID?, drove = -99.0, culled = -99.0
    init(_ id: Ref) { self.id = id; beat = Int(id % 5) } }
/// What somebody is at right now, for one urge.
struct Doing { var urge: UrgeID, began, seen: Double, tile = -1, thing: Ref = 0, body: BodyID?, phase = 0, until = 0.0
    /// How fast this pair of hands works: 1 is an average adult.
    var pace = 1.0
    /// The step it was last asked about.
    var step: UInt64 = 0
    init(urge: UrgeID, began: Double, seen: Double) { (self.urge, self.began, self.seen) = (urge, began, seen) } }
struct Load: Codable { var good: Good, count: Int, from: Ref = 0, isHarvest: Bool? = nil }

extension Tile {
    var isIced: Bool { frost > 127 }
    var isWoe: Bool { fire > 40 || cover == .solder || cover == .etchant || cover == .bitrot }
    var isFirm: Bool { !soil.isSea && !isBarred && water < 110 && !isWoe }
    var takesHouse: Bool { isFirm && !isBuilt && soil != .mountain && soil != .summit && water < 60 && fire == 0 && [.none, .road, .field, .slag, .saltsand].contains(cover) }
    var isFertile: Bool { isFirm && !isBuilt && soil == .soil && cover == .none && !isIced && [.none, .grass, .flower, .bush].contains(growth) }
    /// Would be a field without the tree on it.
    var isWooded: Bool { isFirm && !isBuilt && soil == .soil && cover == .none && !isIced && growth == .tree }
    var isOre: Bool { growth.rawValue >= Growth.stone.rawValue && growth != .bones } }

public final class TownsDomain: Domain {
    public static let name = "towns"
    var towns: [Ref: Town] = [:], order: [Ref] = [], all: [Ref] = []
    var occupants: [Ref: Set<BodyID>] = [:]
    var doing: [BodyID: Doing] = [:], loads: [BodyID: Load] = [:], inside: [BodyID: (thing: Ref, urge: UrgeID)] = [:], taken: [Int: BodyID] = [:]
    /// Work laid down for a talk, a meal or a worry, to be taken up again.
    var paused: [BodyID: Doing] = [:]
    /// Which village people without one came from, and which one has sent for them.
    var origin: [BodyID: Ref] = [:], asked: [BodyID: Ref] = [:]
    /// Buildings of villages that are no more, and who was last seen without a village.
    var wild: [Ref] = [], road: (made: Double, ids: [BodyID]) = (-99, [])
    var boats: [Ref: Boat] = [:], journeys: [Journey] = []
    /// How full of fish the sea is, by squares of eight tiles; missing: full.
    var shoals: [Int: Float] = [:]
    var shores: Shores?
    /// How much of its year the wheat on a tile has had, 1 being an ordinary one; when an animal was last milked, robbed of its eggs or shorn.
    var grown: [Int: Float] = [:], tended: [BodyID: Double] = [:]
    public init() {}

    public func begin(_ r: Realm) { rezone(r) }

    public func step(_ r: Realm) { listen(r); let s = Int(r.steps); if s % 60 == 1 { rezone(r) }; if s % 30 == 11 { tidy(r); travel(r) }
        // Towers loose an arrow every two seconds; roofs catch and spread
        // fire every second. Crops, stores and households keep calendar time.
        let interval = 30 / Int(Realm.framesPerTick)
        for (k, v) in order.enumerated() where (s + k * 7) % interval == 0 {
            guard let t = towns[v] else { continue }
            if (s + k * 7) % 30 == 0 { tick(t, r) }
            else if r.groups[v]?.ended == nil, r.members[v]?.contains(where: r.isAlive) == true { burn(t, r) }
        }
        for k in stride(from: s % 90, to: all.count, by: 90) { visit(all[k], r) }
        if s % 150 == 31 { weather(r) }
        sail(r); if s % 150 == 77 { for k in shoals.keys.sorted() { let x = shoals[k]! + 0.05; shoals[k] = x >= 1 ? nil : x } }
        // Roads and fields nobody owns any more go back to grass.
        for _ in 0..<(r.land.tiles.count / 2000 + 1) { let i = r.dice.below(r.land.tiles.count), t = r.land[i]; if t.cover == .road || t.cover == .field, !t.isBuilt, r.land.owner[i] == 0, r.dice.roll() < 0.1 { r.land.edit(i) { $0.cover = .none; $0.depth = 0 } } } }

    // MARK: Looking around
    func isMine(_ s: Structure) -> Bool { Blueprint.all[s.kind] != nil }
    /// Whose land is what: the owners may have been changed by anybody.
    func rezone(_ r: Realm, restoring: Bool = false) { order = r.groups.values.filter { $0.kind == .village && $0.ended == nil }.map(\.id).sorted(); for v in towns.keys where r.groups[v]?.ended != nil || r.groups[v] == nil { towns[v] = nil }
        for v in order { if towns[v] == nil { let t = Town(v); towns[v] = t; if !restoring, !r.land.owner.contains(v), r.members[v]?.isEmpty == false, let i = r.land.index(r.groups[v]!.middle) { grant(v, around: i, 6, r) } }; towns[v]!.zone.removeAll(keepingCapacity: true); towns[v]!.builds = []; towns[v]!.boats = [] }
        var last: Ref = 0, town: Town?; for i in r.land.owner.indices where r.land.owner[i] != 0 { let o = r.land.owner[i]; if o != last { last = o; town = towns[o] }; if let town { town.zone.append(i) } else if !restoring { r.land.owner[i] = 0 } }
        wild = []; all = r.structures.keys.sorted(); for s in all { let x = r.structures[s]!; if Blueprint.boats[x.kind] != nil { towns[x.group]?.boats.append(s); if boats[s] == nil { boats[s] = Boat(kind: x.kind) } } else if isMine(x) { if let t = towns[x.group] { t.builds.append(s) } else { wild.append(s) } } }
        for b in boats.keys where r.structures[b] == nil { boats[b] = nil }
        for v in order { let t = towns[v]!; if !t.surveyed { survey(t, r) } } }
    /// Land for a village: everything free in a square.
    func grant(_ v: Ref, around c: Int, _ reach: Int, _ r: Realm) { for i in r.land.under(r.land.middle(c), Brush(radius: reach, shape: .square)) where r.land.owner[i] == 0 && !r.land[i].soil.isSea { r.land.owner[i] = v; towns[v]?.zone.append(i) } }
    /// What there is to do and to find in and around the village.
    func survey(_ t: Town, _ r: Realm) { t.surveyed = true; guard let first = t.zone.first else { t.fields = []; t.tillable = []; t.edge = []; t.paths = []; t.roads = []; return }; let w = r.land.width, h = r.land.depth; var x0 = first % w, x1 = x0, y0 = first / w, y1 = y0; for i in t.zone { x0 = min(x0, i % w); x1 = max(x1, i % w); y0 = min(y0, i / w); y1 = max(y1, i / w) }
        (t.fields, t.tillable, t.trees, t.fruit, t.herbs, t.ores, t.shore, t.edge, t.roads, t.flowers) = ([], [], [], [], [], [], [], [], [], 0); t.pasture = 0
        let mill = r.structures[t.builds.first { r.structures[$0]?.kind == "mill" && works($0, r) } ?? 0]?.middle ?? r.groups[t.id]!.middle; var woods: [Int] = []
        for y in max(0, y0 - 12)...min(h - 1, y1 + 12) { for x in max(0, x0 - 12)...min(w - 1, x1 + 12) { let i = y * w + x, o = r.land.owner[i]; guard o == t.id || o == 0 else { continue }; let g = r.land[i]; guard g.isFirm else { continue }
            if g.soil == .soil, g.cover == .none, !g.isBuilt, [.none, .grass, .flower, .bush].contains(g.growth) { t.pasture += 1 }
            if !g.isBuilt { switch g.growth { case .tree: if g.stage >= 100 { t.trees.append(i) }; case .fruit, .mushroom: t.fruit.append(i); case .flower: t.flowers += 1; t.herbs.append(i); case .bush: t.herbs.append(i); case .stone, .copper, .silicon, .gold, .cobalt, .moonstone: t.ores.append(i); default: break } }
            var sea = false, open = false, built = false; r.land.around(i) { n in let m = r.land[n]; if m.soil.isSea && !m.isIced { sea = true }; if r.land.owner[n] == 0, !m.soil.isSea { open = true }; if m.isBuilt { built = true } }
            if sea, !g.isBuilt { t.shore.append(i) }; guard o == t.id else { continue }; if open { t.edge.append(i) }; if g.cover == .road { t.roads.insert(i) }; if g.cover == .field { t.fields.append(i) } else if !built { if g.isFertile { t.tillable.append(i) } else if g.isWooded { woods.append(i) } } } }
        // Near the mill, and where something will come up.
        let land = r.part(LandDomain.self); func away(_ i: Int) -> Float { simd_distance_squared(r.land.middle(i), mill) - 30 * land.yield(i, r) }; t.tillable = Array(t.tillable.map { ($0, away($0)) }.sorted { ($0.1, $0.0) < ($1.1, $1.0) }.prefix(80).map(\.0)); t.rich.formIntersection(t.fields)
        // Where open ground runs out, the nearest trees on their own land make room for bread.
        let missing = t.wantFields - t.fields.count - t.tillable.count; if missing > 0, !woods.isEmpty { t.tillable += woods.map { ($0, away($0)) }.sorted { ($0.1, $0.0) < ($1.1, $1.0) }.prefix(missing).map(\.0) } }
    /// Which water and which land hang together, so that nobody is sent where nobody can arrive.
    struct Shores { var made: Double, land: [Int32], sea: [Int32], sizes: [Int32: Int] }
    func charted(_ r: Realm) -> Shores { if let s = shores, r.time - s.made < 20 { return s }; let n = r.land.tiles.count; var s = Shores(made: r.time, land: .init(repeating: 0, count: n), sea: .init(repeating: 0, count: n), sizes: [:]), next: Int32 = 1, todo: [Int] = []
        for i in 0..<n where s.land[i] == 0 && s.sea[i] == 0 { let wet = r.land[i].soil.isSea; if !wet, r.land[i].isBarred { continue }; var size = 0; todo.append(i); if wet { s.sea[i] = next } else { s.land[i] = next }
            while let j = todo.popLast() { size += 1; r.land.around(j) { k in let g = r.land[k]; guard g.soil.isSea == wet, wet || !g.isBarred, s.land[k] == 0, s.sea[k] == 0 else { return }; if wet { s.sea[k] = next } else { s.land[k] = next }; todo.append(k) } }; s.sizes[next] = size; next += 1 }
        shores = s; return s }

    // MARK: Small questions
    /// Everybody living and out of doors near a point.
    func near(_ p: SIMD2<Float>, _ reach: Float, _ r: Realm) -> [BodyID] { var out: [BodyID] = []; r.people.near(p, reach) { if r.isAlive($0.id) { out.append($0.id) }; return true }; return out }
    func people(_ v: Ref, _ r: Realm) -> [BodyID] { (r.members[v] ?? []).filter(r.isAlive) }
    func food(_ v: Ref, _ r: Realm) -> Int { r.groups[v]?.goods.reduce(0) { $0 + ($1.key.isFood ? $1.value : 0) } ?? 0 }
    /// Finished, or lived in while it is being enlarged.
    func works(_ s: Ref, _ r: Realm) -> Bool { r.structures[s].map { $0.health > 0 && ($0.done >= 1 || $0.numbers["open"] == 1) } ?? false }
    func beds(_ s: Ref, _ r: Realm) -> Int { guard works(s, r), let x = r.structures[s], let b = Blueprint.all[x.kind] else { return 0 }; return b.tiers[min(x.done < 1 && x.tier > 0 ? x.tier - 1 : x.tier, b.tiers.count - 1)].beds }
    func find(_ kind: String, _ t: Town, near p: SIMD2<Float>, _ r: Realm) -> Ref? { nearest(t.builds.filter { r.structures[$0]?.kind == kind && works($0, r) }, p, r) }
    func nearest(_ s: [Ref], _ p: SIMD2<Float>, _ r: Realm) -> Ref? { var best: Ref?, d = Float.infinity; for x in s { if let y = r.structures[x] { let e = simd_distance_squared(y.middle, p); if e < d { d = e; best = x } } }; return best }
    func nearest(_ tiles: [Int], _ p: SIMD2<Float>, _ r: Realm, where ok: (Int) -> Bool = { _ in true }) -> Int? { var best: Int?, d = Float.infinity; for i in tiles where taken[i] == nil { let e = simd_distance_squared(r.land.middle(i), p); if e < d, ok(i) { d = e; best = i } }; return best }
    func covers(_ s: Structure, _ r: Realm) -> [Int] { guard let c = r.land.index(s.low + 0.5) else { return [] }; return plot(c, SIMD2(Int((s.high.x - s.low.x).rounded()), Int((s.high.y - s.low.y).rounded())), r) ?? [] }
    /// The tiles of a site from its low corner; nil: over the edge of the world.
    func plot(_ c: Int, _ size: SIMD2<Int>, _ r: Realm) -> [Int]? { let w = r.land.width, x = c % w, y = c / w; guard c >= 0, x + size.x <= w, y + size.y <= r.land.depth else { return nil }; var out: [Int] = []; for b in 0..<size.y { for a in 0..<size.x { out.append(c + b * w + a) } }; return out }
    /// In front of the door: the free side nearest to the village's middle.
    func door(_ s: Ref, _ r: Realm) -> SIMD2<Float> { guard let x = r.structures[s] else { return .zero }; let m = x.middle, h = (x.high - x.low) / 2 + 0.4, c = r.groups[x.group]?.middle ?? m; var best = m + SIMD2(0, h.y), d = Float.infinity
        for q in [m + SIMD2(0, h.y), m + SIMD2(h.x, 0), m - SIMD2(0, h.y), m - SIMD2(h.x, 0)] { guard let i = r.land.index(q), r.land[i].isFirm, !r.land[i].isBuilt else { continue }; let e = simd_distance_squared(q, c); if e < d - 0.01 { d = e; best = q } }; return best }
    func isBurnable(_ s: Structure) -> Bool { s.kind.hasSuffix("Boat") || s.tier < (Blueprint.all[s.kind]?.stoneFrom ?? 9) }
    func culture(_ v: Ref, _ r: Realm) -> Ref? { let official = r.part(StatesDomain.self).official(.culture, of: v, r); if official != 0 { return official }; return (r.groups[v]?.leader ?? r.members[v]?.first).flatMap { r.souls[$0]?[.culture] }.flatMap { r.groups[$0] == nil ? nil : $0 } }
    /// How these people like to build, set by the states part on their culture.
    func custom(_ v: Ref, _ k: String, _ r: Realm) -> Double? { culture(v, r).flatMap { r.groups[$0]!.numbers["build." + k] } }
    func earn(_ id: BodyID, _ n: Int, _ r: Realm) { r.souls[id]?.loot += n }
    func isThinker(_ id: BodyID, _ r: Realm) -> Bool { r.thinker?(id) ?? (r.souls[id].flatMap { Lore.species[$0.species]?.isSapient } ?? false) }

    // MARK: Founding
    /// How good a spot is for a village; nil: impossible.
    func worth(_ i: Int, for species: String, by id: BodyID? = nil, gap: Int = 9, _ r: Realm) -> Float? { let l = r.land; guard l[i].takesHouse else { return nil }; let p = l.middle(i); for j in stride(from: 0, to: 16, by: 1) { let a = Float(j) * .pi / 8; if let k = l.index(p + SIMD2(cos(a), sin(a)) * Float(gap)), l.owner[k] != 0 { return nil } }
        var good: Float = 0, room = 0; let home = Set(Lore.species[species]?.biomes ?? []); if let need = l[i].biome.info.adaptation, !home.contains(l[i].biome), id.flatMap({ r.souls[$0] })?.traits.contains(where: { $0 == need || $0 == l[i].biome.bornTrait }) != true { return nil }
        for k in l.under(p, Brush(radius: 7, shape: .square)) { let t = l[k]; if l.owner[k] != 0 { return nil }; if t.takesHouse { room += 1 }; if t.isFertile { good += 0.3 }; if home.contains(t.biome) { good += 0.3 }; switch t.growth { case .tree: good += 0.5; case .fruit, .mushroom: good += 1; default: if t.isOre { good += 0.6 } }; if t.soil.isSea { good += 0.25 }; if t.isWoe { good -= 3 } }
        return room < 60 ? nil : good }
    /// The one way a village begins: `founder` lights a fire at `p`. `mother`: the village the settlers came from.
    @discardableResult public func settle(_ founder: BodyID?, at p: SIMD2<Float>, mother: Ref = 0, _ r: Realm) -> Ref? { guard let c = r.land.index(p), r.land.owner[c] == 0, r.land[c].takesHouse, r.people.isFree(r.land.middle(c) - 0.5, r.land.middle(c) + 0.5) else { return nil }
        let species = founder.flatMap { r.souls[$0]?.species } ?? "human", crown = r.groups[mother]?.parent ?? 0
        let v = r.found(.village, r.christen(.village, by: founder), by: founder) { g in g.middle = r.land.middle(c); g.parent = crown; g.goods = [.wood: 14, .grain: 14, .stone: 4]; g.numbers = ["people": Double((Lore.species[species]?.kind ?? .civilian).rawValue), "founded by": Double(mother)] }
        towns[v] = Town(v); order.append(v); grant(v, around: c, 6, r)
        if r.hasSeasons { reserveSeed(v, for: towns[v]!.wantFields, r) }
        // Whatever fell to ruin here before belongs to them now.
        var old = false; for s in all { if let x = r.structures[s], isMine(x), r.groups[x.group]?.ended != nil || x.group == 0, let i = r.land.index(x.middle), r.land.owner[i] == v { r.heed(.structure(s)); r.structures[s]!.group = v; r.structures[s]!.numbers["of"] = nil; towns[v]!.builds.append(s); old = true } }
        raise("fire", c, v, done: 1, r); if let founder { r.join(founder, .village, v) }; survey(towns[v]!, r)
        let who = founder.flatMap { r.souls[$0]?.name }.flatMap { $0.isEmpty ? nil : $0 } ?? "Somebody"; r.record(old ? "\(who) founded the village of \(r.groups[v]!.name) among old ruins." : "\(who) lit the first fire in a new village, \(r.groups[v]!.name).", 0xF3CF55, at: p, in: .places, of: .group(v)); return v }

    // MARK: Building
    /// Puts up a building at its low corner, or only its first stones if `done` is 0. Nil: no room.
    @discardableResult func raise(_ kind: String, _ c: Int, _ v: Ref, tier: Int = 0, done: Float = 0, _ r: Realm) -> Ref? { guard let b = Blueprint.all[kind], let tiles = plot(c, b.size, r), tiles.allSatisfy({ r.land[$0].takesHouse }) else { return nil }; let low = r.land.middle(c) - 0.5, high = low + SIMD2(Float(b.size.x), Float(b.size.y)); guard r.people.isFree(low, high) else { return nil }
        var x = Structure(id: r.ref(), kind: kind, low: low, high: high); x.group = v; x.tier = min(tier, b.tiers.count - 1); x.done = done; x.numbers["people"] = r.groups[v]?.numbers["people"] ?? Double(BodyKind.civilian.rawValue); if b.place == .shore { x.numbers["sea"] = Double(water(beside: c, b.size, r)?.side ?? 0) }
        let level = Int8(clamping: tiles.reduce(0) { $0 + Int(r.land[$1].rise) } / tiles.count); for i in tiles { r.land.edit(i) { $0.isBuilt = true; $0.growth = .none; $0.stage = 0; $0.cover = .none; $0.depth = 0; $0.water = 0; $0.rise = level } }
        r.structures[x.id] = x; all.append(x.id); if let t = towns[v] { t.builds.append(x.id) } else { wild.append(x.id) }; if done >= 1 { finish(x.id, nil, r) }; return x.id }
    func finish(_ s: Ref, _ by: BodyID?, _ r: Realm) { guard var x = r.structures[s] else { return }; r.heed(.structure(s)); x.done = 1; x.numbers["open"] = nil; let town = r.groups[x.group]?.name ?? "nowhere"
        if x.kind == "statue" { x.numbers["design"] = Double(r.dice.below(12)); let hero = people(x.group, r).max { (r.souls[$0]!.renown, $1) < (r.souls[$1]!.renown, $0) }.flatMap { r.souls[$0]?.name } ?? ""; x.name = hero.isEmpty ? "Statue of the First One Here" : "Statue of \(hero)" }
        if x.kind == "house", !isBurnable(x), let g = r.groups[x.group], g.numbers["lesson.fire"] != nil, g.numbers["stone.house"] == nil { r.groups[x.group]!.numbers["stone.house"] = r.years; r.record("\(town) has its first house of stone. Nobody mentions the fire. Everybody knocks on the wall.", at: x.middle, in: .places, of: .group(x.group)) }
        r.structures[s] = x; r.tell(Tiding(.built, by, at: x.middle, word: x.kind, subject: .structure(s))); if x.kind == "house", x.tier > 0 { for id in x.residents { r.cheer(id, 0.12, "A bigger house. The neighbours have noticed.") } }
        if ["hall", "temple", "library", "statue", "dock", "mine"].contains(x.kind), x.group != 0 { r.record("\(town) has \(x.tier > 0 ? "a finer" : "a") \(x.name.isEmpty ? Lore.find(.building, x.kind)!.name.lowercased() : x.name).", at: x.middle, of: .group(x.group)) } }
    /// It fell: what is left is a ruin, until somebody clears it or builds on it.
    func fall(_ s: Ref, _ by: BodyID?, _ r: Realm) { guard var x = r.structures[s] else { return }; if boats[s] != nil { sink(s, r); return }; guard isMine(x), x.numbers["fell"] == nil else { return }
        for id in occupants[s]?.sorted() ?? [] { leave(id, r); r.harm(id, 25, .crush, by: by) }
        for id in x.residents where r.isAlive(id) { r.souls[id]!.home = 0; r.cheer(id, -0.3, "We lost the house.") }
        if x.done >= 1, x.kind == "store" || x.kind == "hall", r.members[x.group]?.contains(where: r.isAlive) == true { for g in Good.allCases { if let n = r.groups[x.group]!.goods[g] { r.groups[x.group]!.goods[g] = n * 3 / 4 } }; r.record("\(r.groups[x.group]!.name) lost its \(x.kind) and a quarter of its supplies.", 0xD1493F, at: x.middle, in: .disasters, of: .group(x.group)) }
        if x.fire > 0 { r.groups[x.group]?.numbers["lesson.fire"] = r.years }
        x.residents = []; x.health = 0; x.fire = 0; x.isAwake = false; x.numbers["open"] = nil; x.numbers["fell"] = r.years; r.structures[s] = x }
    /// Taken away without a trace.
    func clear(_ s: Ref, _ r: Realm) { guard let x = r.structures[s] else { return }; r.heed(.structure(s)); // Ghosts and impersonators can inherit a home without taking a bed.
        for (id, soul) in r.souls where soul.home == s { r.heed(.being(id)); r.souls[id]?.home = 0 }; if let b = boats[s] { for id in b.riders where r.isAlive(id) { r.heed(.being(id)); r.people.hide(id, false); r.souls[id]?.urge = "" }; for i in journeys.indices where journeys[i].boat == s { journeys[i].boat = 0 } }; for id in occupants[s]?.sorted() ?? [] { leave(id, r) }; for i in covers(x, r) where boats[s] == nil { r.land.edit(i) { $0.isBuilt = false } }; occupants[s] = nil; boats[s] = nil; r.structures[s] = nil; towns[x.group]?.builds.removeAll { $0 == s }; towns[x.group]?.boats.removeAll { $0 == s } }
    /// Which side of a site is open water, and which water.
    func water(beside c: Int, _ size: SIMD2<Int>, _ r: Realm) -> (side: Int, tile: Int)? { let w = r.land.width, x = c % w, y = c / w; for side in 0..<4 { var cells: [Int] = []; switch side { case 0: guard x + size.x < w else { continue }; cells = (0..<size.y).map { c + size.x + $0 * w }; case 1: guard y + size.y < r.land.depth else { continue }; cells = (0..<size.x).map { c + size.y * w + $0 }
        case 2: guard x > 0 else { continue }; cells = (0..<size.y).map { c - 1 + $0 * w }; default: guard y > 0 else { continue }; cells = (0..<size.x).map { c - w + $0 } }; if cells.allSatisfy({ $0 < r.land.tiles.count && r.land[$0].soil.isSea }) { return (side, cells[0]) } }; return nil }

    /// Does this tile suit the way these people lay out a town? The numbers are agreed with the states part.
    func fits(_ i: Int, _ v: Ref, _ r: Realm) -> Bool { let w = r.land.width, m = r.land.index(r.groups[v]!.middle) ?? i, dx = i % w - m % w, dy = i / w - m / w, people = Int(r.groups[v]!.numbers["people"] ?? 0), scale = Int(custom(v, "scale", r) ?? 1), far = simd_distance(r.land.middle(i), r.groups[v]!.middle)
        func at(_ a: Int, _ b: Int) -> Int { ((a % b) + b) % b }; func down(_ a: Int, _ b: Int) -> Int { Int((Float(a) / Float(b)).rounded(.down)) }; let p = 3 + scale * 3
        switch custom(v, "plan", r).flatMap({ $0 > 0 ? Int($0) : nil }) ?? [1, 5, 2, 0, 3, 11, 1, 4][people % 8] { case 18: return true; case 1: return at(dx, 4) == 0 && at(dy, 4) == 0; case 2: return Int(far) % 5 < 2; case 3: return at(dy, 4) == 0; case 4: return at(dx, 4) == 0 && at(dy, 4) == 0 && at(down(dx, 4) + down(dy, 4), 2) == 0
            case 5: return at(dx, p + 2) < p && at(dy, p + 2) < p; case 6: return abs(dx) < 4 || abs(dy) < 4; case 7: return at(dx, p) < 2 || at(dy, p) < 2; case 8: return at(dx + dy, 6) < 2; case 9: return at(abs(dx) + abs(dy), 6) < 2; case 10: return at(dy, 4) == 0 && at(dx + at(down(dy, 4), 2) * 2, 4) == 0
            case 11: return at(dy, 3) == 0 && at(dx + at(down(dy, 3), 2) * 2, 5) == 0; case 12: return Dice.hash(UInt64(bitPattern: Int64(down(dx, 3))), UInt64(bitPattern: Int64(down(dy, 3)))) % 2 == 0; case 13: return at(dx, 3) == 0 && at(dy + at(down(dx, 3), 2) * 2, 5) == 0; case 14: return at(dx, 4) == 0
            case 15: return Int(simd_distance(r.land.middle(i), r.land.origin + SIMD2(Float(w), Float(r.land.depth)) / 2)) % 6 < 2; case 16: return at(dx, 4) == 0 && at(dy + [0, 1, 2, 1][at(down(dx, 4), 4)], 4) == 0; case 17: return at(dx, 4) < 2 && at(dy, 4) < 2; default: return true } }
    /// Where the village would put it: the low corner.
    func spot(_ kind: String, _ t: Town, _ r: Realm) -> Int? { guard let b = Blueprint.all[kind] else { return nil }; let l = r.land, w = l.width, mid = r.groups[t.id]!.middle; var best: (Float, Int)?; let sea = b.place == .shore ? charted(r) : nil
        next: for c in t.zone { guard l[c].takesHouse, let tiles = plot(c, b.size, r) else { continue }; var n = Float(Dice.hash(UInt64(c), UInt64(t.id)) % 100) / 70
            for i in tiles { guard l.owner[i] == t.id, l[i].takesHouse else { continue next }; if l[i].cover == .field { n += l[i].growth == .wheat ? 6 : 2 }; if l[i].cover == .road { n += 3 }; if l[i].growth == .tree || l[i].growth == .fruit { n += 0.4 } }
            // A lane is left free all around.
            let x = c % w, y = c / w; for a in -1...b.size.x { for d in [-1, b.size.y] { let (p, q) = (x + a, y + d); if p >= 0, p < w, q >= 0, q < l.depth, l[q * w + p].isBuilt { continue next } } }; for d in 0..<b.size.y { for a in [-1, b.size.x] { let p = x + a; if p >= 0, p < w, l[(y + d) * w + p].isBuilt { continue next } } }
            let far = simd_distance(l.middle(c) - 0.5 + SIMD2(Float(b.size.x), Float(b.size.y)) / 2, mid)
            switch b.place { case .middle: n += far; case .home: n += far * 0.6 + (fits(c, t.id, r) ? 0 : 5); case .near: n += abs(far - 4.5); case .edge: n -= far; case .quiet: n -= far * 0.6
                case .shore: guard let s = water(beside: c, b.size, r), sea!.sizes[sea!.sea[s.tile], default: 0] >= 40 else { continue }; n += far * 0.3
                case .rock: n += far * 0.4; for i in l.under(l.middle(c), Brush(radius: 4)) { if l[i].isOre { n -= 1.5 }; if l[i].soil == .hills || l[i].soil == .mountain { n -= 0.2 } } }
            if let best, (n, c) >= best { continue }
            let low = l.middle(c) - 0.5
            if r.people.isFree(low, low + SIMD2(Float(b.size.x), Float(b.size.y))) { best = (n, c) } }
        return best?.1 }
    static func stands(_ t: Tile) -> Bool { !t.isBuilt && (t.growth == .tree || t.growth == .fruit) }
    /// No clearing left: the trees on and around the site near the fire that takes the fewest strokes of the axe.
    func grove(_ kind: String, _ t: Town, _ r: Realm) -> [Int] { guard let b = Blueprint.all[kind] else { return [] }; let l = r.land, w = l.width, mid = r.groups[t.id]!.middle; var best: (Float, [Int])?
        next: for c in t.zone { guard l[c].takesHouse, let tiles = plot(c, b.size, r) else { continue }; var low = Int8.max, high = Int8.min
            for i in tiles { guard l.owner[i] == t.id, l[i].takesHouse, !l[i].isOre else { continue next }; low = min(low, l[i].rise); high = max(high, l[i].rise) }
            guard Int(high) - Int(low) < 4 else { continue }; var trees: [Int] = []; let x = c % w, y = c / w
            for q in max(0, y - 1)...min(l.depth - 1, y + b.size.y) { for p in max(0, x - 1)...min(w - 1, x + b.size.x) { let i = q * w + p; if l[i].isBuilt { continue next }; if Self.stands(l[i]) { trees.append(i) } } }
            guard !trees.isEmpty else { continue }; let n = Float(trees.count) + simd_distance(l.middle(c), mid) * 0.6; if n < best?.0 ?? .infinity { best = (n, trees) } }
        return best?.1 ?? [] }

    // MARK: Keeping
    struct Kept: Codable { var boats: [Ref: Boat], journeys: [Journey], loads: [BodyID: Load], shoals: [Int: Float], origin: [BodyID: Ref]?, grown: [Int: Float]?, tended: [BodyID: Double]? }
    public func save(_ r: Realm) throws -> Data { try PropertyListEncoder.binary.encode(Kept(boats: boats, journeys: journeys, loads: loads, shoals: shoals, origin: origin, grown: grown, tended: tended)) }
    public func load(_ d: Data, _ r: Realm) throws { let k = try PropertyListDecoder().decode(Kept.self, from: d); func now(_ x: [BodyID]) -> [BodyID] { x.compactMap { r.reborn[$0] } }
        boats = k.boats.mapValues { var b = $0; b.riders = now(b.riders); return b }; journeys = k.journeys.map { var j = $0; j.people = now(j.people); return j }; loads = Dictionary(uniqueKeysWithValues: k.loads.compactMap { a, b in r.reborn[a].map { ($0, b) } }); shoals = k.shoals
        grown = k.grown ?? [:]; tended = Dictionary(uniqueKeysWithValues: (k.tended ?? [:]).compactMap { a, b in r.reborn[a].map { ($0, b) } })
        origin = Dictionary(uniqueKeysWithValues: (k.origin ?? [:]).compactMap { a, b in r.reborn[a].map { ($0, b) } }); (paused, asked) = ([:], [:]); road = (-99, [])
        occupants = [:]; (towns, doing, inside, taken, shores) = ([:], [:], [:], [:], nil); for b in boats.values { for id in b.riders { r.people.hide(id, true) } }; rezone(r, restoring: true) }
}
