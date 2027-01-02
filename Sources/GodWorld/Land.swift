import Foundation
import simd
import VoxelEngine
import WorldSim

/// The ground and what grows, flows and burns on it. Quiet tiles cost nothing: whatever moves stands on a list, and once a calendar unit every tile is
/// looked at in turn, so that whatever other parts do to the ground is noticed too.
public final class LandDomain: Domain {
    public static let name = "land"
    /// Tiles where water moves, something burns, something molten or biting runs, and the cells of living ground.
    struct Moving { var list: [Int32] = [], isIn: [Bool] = []
        mutating func add(_ i: Int) { if !isIn[i] { isIn[i] = true; list.append(Int32(i)) } }
        /// Goes over all, keeps those for which `f` is true. What is added meanwhile waits for the next time.
        mutating func take() -> [Int32] { defer { list = [] }; for i in list { isIn[Int(i)] = false }; return list } }
    var water = Moving(), fires = Moving(), molten = Moving(), cells = Moving()
    struct Pass: Codable {
        var water, fires, molten, cells: [Int32]
        var tally: [Int], trees, burning, wetland: Int, state: State?
    }
    /// How the open land is doing: tiles, how damp, how many under snow, how fast it grows, and the same for the fields.
    struct State: Codable { var ground = 0, damp = 0, white = 0, fields = 0, wild: Float = 0, bread: Float = 0 }
    struct Kept: Codable { var pass: Pass?, stamp: Stamp?, told: [String: Double] = [:], counts: [Int] = .init(repeating: 0, count: Biome.allCases.count)
        /// How damp each tile is, see `damp`; the last whole pass; and whether the land lies white or dry, for the day that changes.
        var moist: Data?, state: State?, isWhite: Bool?, isDry: Bool?, laid: Data? }
    struct Stamp: Codable { var width, depth: Int, tiles: Data }
    var kept = Kept()
    /// Of the pass over the map now under way.
    var tally = [Int](repeating: 0, count: Biome.allCases.count), trees = 0, burning = 0, wetland = 0, state = State()
    /// 0 dust ... 255 a bank. What rain and the water near by leave in the ground, long after the puddles are gone.
    var moist: [UInt8] = []
    static let usual: UInt8 = 128
    /// How much of the snow on each tile winter laid there. Only that much goes again with winter; the rest is somebody else's.
    var laid: [UInt8] = []
    /// What its leaves and grass show now, see `Season.leaf`.
    var leaves: [UInt8] = []
    var area = 1
    /// Puffs of steam: where, since when.
    var puffs: [(at: SIMD2<Float>, since: Double)] = []
    /// A smear: the ground the finger carries along, by its place under the brush. And the height a levelling began with.
    var carried: [SIMD2<Int>: Tile] = [:], level = Tile()
    /// Where trees stood at the last look, for those that bite back.
    var stood: [Bool] = []
    public init() {}

    public func begin(_ r: Realm) { ready(r); Self.make(r.plan, &r.land)
        if r.plan.shape == .crater { let c = r.land.origin + SIMD2(Float(r.land.width), Float(r.land.depth)) / 2; found("ventsolder", at: c, r, isAwake: false) }
        for i in 0..<r.land.tiles.count { count(r.land[i]) }; settleCounts(r); seep(r) }
    private func ready(_ r: Realm) { let none = [Bool](repeating: false, count: r.land.tiles.count); for k in [\LandDomain.water, \.fires, \.molten, \.cells] { self[keyPath: k] = Moving(list: [], isIn: none) }; stood = none; moist = .init(repeating: Self.usual, count: none.count); laid = .init(repeating: 0, count: none.count); leaves = laid }
    /// The first look at a world: banks and shores are damp already.
    private func seep(_ r: Realm) { let w = r.land.width, n = moist.count; for i in 0..<n where r.land[i].soil.isSea { moist[i] = 255 }
        for _ in 0..<3 { for i in 0..<n { moist[i] = max(moist[i], UInt8(clamping: wettest(beside: i, w, n) - Self.seepage)) } } }

    public func step(_ r: Realm) { if water.isIn.count != r.land.tiles.count { ready(r) }
        let s = r.steps; physics(r); if s % 10 == 2 { creep(r) }; if s % 15 == 4 { live(r) }
        sweep(r); tread(r); vents(r); hear(r); if s % 10 == 5 { homeland(r) }
    }
    func physics(_ r: Realm) {
        if r.frames % 3 == 0 { flow(r) }; if r.frames % 6 == 2 { burn(r) }
        if !puffs.isEmpty { puffs.removeAll { r.seconds - $0.since > 1.2 } } }
    /// The desk consumes scene commands even when time is paused. Headless
    /// worlds only need the dirty tiles, not an accumulating patch history.
    func draw(_ r: Realm, whole: Bool = false) { if whole { picture.redraw() }; picture.draw(r, blood: { r.part(GoreDomain.self).colour(at: $0) }) }
    /// What the engine is shown of the ground.
    private let picture = Picture()
    func glow(_ r: Realm) -> (plumes: [Plume], lights: [Light]) { picture.glow(r) }

    /// Somebody whose kind lives in this country, or who was born to it.
    public static func isHome(_ s: Soul, _ b: Biome) -> Bool { b != .none && (Lore.species[s.species]?.biomes.contains(b) == true || s.traits.contains(b.bornTrait)) }
    /// Steep ground is a path to those who live among rocks.
    public static func climbs(_ s: Soul) -> Bool { isHome(s, .rustland) || isHome(s, .frostrack) }

    /// Once a unit for each: the element it stands in, the bare soil under it, the plant beside it. Biomes and covers are the engine's.
    private func tread(_ r: Realm) { let winter = r.winter; for id in r.rota[Int(r.steps % 30)] { guard r.isAlive(id), let b = r.people.being(id), !b.isIndoors, let i = r.land.index(SIMD2(b.place.x, b.place.y)), !r.has(id, tag: .flying) else { continue }
            let t = r.land[i]; if t == Tile(), r.age.climate.warmth == 0 { continue }; let w = r.warmth(t)
            func on(_ k: Entry.Kind, _ n: String) { guard r.isAlive(id), let e = Lore.find(k, n) else { return }; for x in e.rules where x.when == .always { r.follow(x, Moment(me: id, other: nil, at: SIMD2(b.place.x, b.place.y), key: e.key)) } }
            if t.fire > 40 { on(.ground, "fire") }
            if t.isSwum, !t.isBuilt { on(.ground, t.water > 150 ? "deepwater" : "water") } else if t.isIce { on(.ground, "ice") } else if t.frost > 60 { on(.ground, "snow") }
            if w > 16, let s = r.souls[id] { let isCold = r.has(id, tag: .cold)
                // Heat is no trouble at home, and a damp bank takes the edge off it.
                if isCold || !Self.isHome(s, t.biome) { if w > 38, moist[i] < 166 || t.heat > 20 { on(.ground, "scorching") } else if isCold { r.harm(id, 1.5, .burn) } }
                if w > 20, moist[i] < 64, !isCold, s[.sleep] > 0, !r.has(id, tag: .hot), !r.has(id, tag: .dry), !Self.isHome(s, t.biome), r.dice.roll() < 0.03 { r.souls[id]![.sleep] = max(0, s[.sleep] - 0.04); r.cheer(id, -0.02, "Far too hot to work.") }
            } else if w < -28 { on(.ground, "bitter") } else if w < -7, t.frost <= 60, winter * t.wintry > 6, let s = r.souls[id], r.has(id, tag: .person), !r.has(id, tag: .cold), !r.has(id, tag: .hot), !r.has(id, "frostproof"), t.biome.warmth > -5 || !Self.isHome(s, t.biome) {
                // A winter day without snow: unpleasant enough to look for a fire, never more than that.
                if s[.warmth] > 0.3 { r.souls[id]![.warmth] = max(0.3, s[.warmth] - 0.1) }; if r.dice.roll() < 0.01 { r.cheer(id, -0.01, "I can see what I am saying.") } }
            if t.char > 120 { on(.ground, "ash") }; if t.taint > 60 { on(.ground, "tainted") }; if t.magic > 50 { on(.ground, "magic") }
            switch t.soil { case .sand where !t.isBuilt && t.cover == .none: on(.ground, "sand"); case .mountain: if let s = r.souls[id], !Self.climbs(s) { on(.ground, "mountain") }; case .summit: on(.ground, "summit"); default: break }
            if t.growth != .none { on(.growth, "\(t.growth)"); nibble(id, i, t, r) }
            // What rules cannot say: a port leads to another port, and the clock fruit takes or gives a year.
            if t.biome == .portfield, r.dice.roll() < 0.03, !b.kind.isGiant { let n = r.land.tiles.count; for _ in 0..<40 { let j = r.dice.below(n); if j != i, r.land[j].biome == .portfield, let p = r.people.footing(near: r.land.middle(j)) { r.people.place(id, at: p); r.afflict(id, "stunned", for: 2); r.cheer(id, 0.05, "I was going THERE anyway."); r.note("biome.portfield"); break } } }
            if t.biome == .clockOrchard, r.dice.roll() < 0.004 { let back = r.dice.roll() < 0.5; r.souls[id]?.born += back ? 1 : -1; r.cheer(id, back ? 0.1 : -0.1, back ? "I feel a Tuesday younger." : "Where did that year go?"); r.note("biome.clockOrchard") } } }

    /// Whoever is hungry takes what it stands in, and then that is gone.
    private func nibble(_ id: BodyID, _ i: Int, _ t: Tile, _ r: Realm) { let some: UInt8 = 60
        switch t.growth { case .fruit, .mushroom: break; case .wheat, .bones: guard r.has(id, tag: .beast) else { return }; default: return }
        guard t.frost < 100, t.stage > some || t.growth == .bones, let s = r.souls[id], s[.food] < 0.35, r.dice.roll() < 0.2 else { return }
        let diet = r.diet(id), much = LifeDomain.worth(t, diet) / 2; guard much > 0 else { return }
        r.land.edit(i) { if $0.growth == .bones { $0.growth = .none; $0.stage = 0 } else { $0.stage -= some } }; r.note("growth.\(t.growth)")
        r.part(LifeDomain.self).ate(id, much, LifeDomain.good(t, diet), r)
        if t.growth == .mushroom { r.afflict(id, "confused", for: 5) } else if t.growth == .fruit { r.cheer(id, 0.03, "One for the basket, six for me.") }
        if t.cover == .field, r.land.owner[i] != 0, s[.village] != r.land.owner[i] { r.tell(Tiding(.stole, id, at: r.land.middle(i))) } }

    /// What others did that the ground answers to.
    private func hear(_ r: Realm) { for t in r.tidings { switch t.event {
        case .born: if let id = t.who, let p = t.at { mark(id, p, r) }
        case .founded: if case let .group(g)? = t.subject { bless(g, r) }
        case .died: // Some countries take the dead back quickly: a tree where somebody loved the wood, bones elsewhere.
            if let p = t.at, let i = r.land.index(p), r.land[i].isOpen, r.land[i].growth == .none, r.dice.roll() < 0.15 { let b = r.land[i].biome; if [.mosswood, .copperleaf, .luckyfield, .blossom].contains(b) { r.land.plant(i, b.info.plants[0].0, stage: 10) } }
        default: break } } }
    /// The country one is born in leaves its mark on one in three.
    private func mark(_ id: BodyID, _ p: SIMD2<Float>, _ r: Realm) { guard let i = r.land.index(p), r.land[i].biome != .none, let s = r.souls[id], !s.isEgg else { return }; let b = r.land[i].biome
        // A beast set down where its kind does not live is a stranger there, not the first of a line.
        if s.generation == 0, s.mother == nil, let k = Lore.species[s.species], !k.isSapient, k.birth != .made, k.birth != .none, !k.biomes.contains(b) { return }
        // The first of a line belong to the country altogether; children of others only sometimes.
        if s.generation == 0 && b.info.adaptation != nil || r.dice.roll() < 0.3 { r.gain(id, b.bornTrait) }; if r.dice.roll() < 0.06, let t = r.dice.pick(b.info.born), Lore.find(.trait, t) != nil { r.gain(id, t) } }
    /// Groups that begin somewhere take a custom of the country: its own, or one whose nature is like it.
    private func bless(_ g: Ref, _ r: Realm) { guard let x = r.groups[g], let k = x.kind.traits, let i = r.land.index(x.middle), r.land[i].biome != .none else { return }; let b = r.land[i].biome
        if k == .culture, r.dice.roll() < 0.6 { r.setTrait(g, b.customID, true) }
        let alike = (Self.alike[k]?[b] ?? []); if r.dice.roll() < 0.5, let e = r.dice.pick(alike) { r.setTrait(g, e, true) } }
    /// Customs by country: those that name it, or that share a tag with it.
    private static let alike: [Entry.Kind: [Biome: [String]]] = Dictionary(uniqueKeysWithValues: [Entry.Kind.clan, .culture, .religion, .language, .kingdom, .make].map { k in (k, Dictionary(uniqueKeysWithValues: Biome.real.map { b in (b, Lore.all(k).filter { !$0.id.hasPrefix("way.") && ($0.affectedBy.contains("biome.\(b)") || $0.tags.meets(b.info.tags)) }.map(\.id).sorted()) })) })

    /// Told once in a while, not per tile.
    func tell(_ e: Event, _ i: Int, _ r: Realm, every seconds: Double = 8) { let k = e.rawValue; guard r.time - (kept.told[k] ?? -99) > seconds else { return }; kept.told[k] = r.time; r.tell(Tiding(e, at: r.land.middle(i), subject: .tile(i))) }
    func puff(_ i: Int, _ r: Realm) { if puffs.count < 24 { puffs.append((r.land.middle(i), r.seconds)) } }
    func count(_ t: Tile) { tally[Int(t.biome.rawValue)] += 1; if t.growth == .tree { trees += 1 }; if t.fire > 0 { burning += 1 }; if t.isSwum { wetland += 1 } }
    private static let countKeys = Biome.real.map { "land.\($0)" }
    func settleCounts(_ r: Realm) { swap(&kept.counts, &tally); area = max(1, kept.counts.reduce(0, +)); r.counts["land.trees"] = trees; r.counts["land.fires"] = burning; r.counts["land.water"] = wetland
        for (k, b) in Biome.real.enumerated() { r.counts[Self.countKeys[k]] = kept.counts[Int(b.rawValue)] }
        for k in tally.indices { tally[k] = 0 }; trees = 0; burning = 0; wetland = 0 }
    /// The days on which the whole country turns white, green, dry or damp again.
    func seasons(_ r: Realm) { let s = state; state = State(); guard s.ground > 0 else { return }; kept.state = s; let white = Float(s.white) / Float(s.ground), damp = s.damp / s.ground
        switch kept.isWhite { case nil: kept.isWhite = white > 0.5
        case false? where white > 0.5: kept.isWhite = true; r.record("The land lies under snow. What is green waits below it.", 0xDCEBF5)
        case true? where white < 0.2: kept.isWhite = false; r.record("The snow is going. Everything that waited below it is coming up at once.", 0x9BD07A); for id in r.souls.keys.sorted() where r.has(id, tag: .person) { r.cheer(id, 0.15, "I can see the GROUND.") }
        default: break }
        switch kept.isDry { case nil: kept.isDry = damp < 45
        case false? where damp < 45: kept.isDry = true; r.record("The ground has cracked inland. Only along the water is it still green.", 0xD9A760)
        case true? where damp > 80: kept.isDry = false; r.record("The drought is over. Somebody has already complained about the mud.", 0x7FB7E6)
        default: break } }

    public func save(_ r: Realm) throws -> Data {
        var saved = kept
        saved.pass = Pass(water: water.list, fires: fires.list, molten: molten.list, cells: cells.list,
                          tally: tally, trees: trees, burning: burning, wetland: wetland, state: state)
        saved.moist = Data(moist); saved.laid = laid.contains { $0 > 0 } ? Data(laid) : nil
        return try JSONEncoder().encode(saved)
    }
    public func load(_ d: Data, _ r: Realm) throws { ready(r); kept = try JSONDecoder().decode(Kept.self, from: d); area = max(1, kept.counts.reduce(0, +)); state = kept.pass?.state ?? State()
        if let m = kept.moist, m.count == moist.count { moist = [UInt8](m) } else { seep(r) }; kept.moist = nil
        if let m = kept.laid, m.count == laid.count { laid = [UInt8](m) }; kept.laid = nil
        if r.hasSeasons { for i in leaves.indices { leaves[i] = Self.leaf(i, r.land, r.years) } }
        if let pass = kept.pass {
            kept.pass = nil
            (tally, trees, burning, wetland) = (pass.tally, pass.trees, pass.burning, pass.wetland)
            for i in pass.water { water.add(Int(i)) }; for i in pass.fires { fires.add(Int(i)) }
            for i in pass.molten { molten.add(Int(i)) }; for i in pass.cells { cells.add(Int(i)) }
        } else {
            // Older saves have no active lists. In particular a glider needs all its neighbours before its first tick.
            for i in r.land.tiles.indices { let t = r.land[i]
                if t.fire > 0 { fires.add(i) }; if t.cover == .solder || t.cover == .etchant { molten.add(i) }
                if t.cover == .gliderUp || t.cover == .gliderDown { cells.add(i) }
            }
        }
    }
}
extension BodyKind { var isGiant: Bool { switch self { case .golem, .kaiju, .saucer, .wyrm, .giantCrab, .kraken: true; default: false } } }
