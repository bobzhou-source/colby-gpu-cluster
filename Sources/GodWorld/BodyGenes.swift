import VoxelEngine
import WorldSim

/// The woven ribbon of a make: six cells to a row. Every world has its own colours, so no layout can be learned by heart.
/// Neighbours whose touching edges match shine and count double; whoever lies beside a spoiled piece counts half.
enum BodyGenes {
    struct Gene { let id: String, add: [Stat: Float], tier: Int }
    static let across = 6, bead = "bead", spoiler = "spoiler", jumper = "jumper", his = "twinhis", hers = "twinhers"
    private static func rungs(_ id: String, _ s: Stat, _ v: [Float], also: [Stat: Float] = [:]) -> [Gene] { v.enumerated().map { i, x in Gene(id: "\(id)\(i + 1)", add: also.merging([s: x]) { $1 }, tier: i) } }
    static let genes: [Gene] = rungs("health", .health, [5, 12, 22, 35, 50]) + rungs("puff", .puff, [8, 18, 30]) + rungs("damage", .damage, [1.5, 3, 5]) + rungs("armour", .armour, [2, 5, 9]) + rungs("pace", .pace, [0.04, 0.08, 0.14])
        + rungs("diplomacy", .diplomacy, [1, 2, 3.5]) + rungs("warfare", .warfare, [1, 2, 3.5]) + rungs("stewardship", .stewardship, [1, 2, 3.5]) + rungs("wits", .wits, [1, 2, 3.5], also: [.spark: 3]) + rungs("lifespan", .lifespan, [4, 9, 16, 26]) + rungs("fertility", .fertility, [0.1, 0.2, 0.35, 0.55])
        + [Gene(id: "litter", add: [.litter: 0.4], tier: 2), Gene(id: "haste", add: [.haste: 0.12], tier: 2), Gene(id: "bigger", add: [.size: 0.12, .mass: 0.2], tier: 2), Gene(id: "smaller", add: [.size: -0.12, .mass: -0.15, .stealth: 1], tier: 2), Gene(id: jumper, add: [.mutation: 0.02], tier: 2)]
    static let gene = Dictionary(uniqueKeysWithValues: genes.map { ($0.id, $0) })
    /// All that can lie in a cell by the god's hand; the bead is woven in for good.
    static let choices = genes.map(\.id) + [spoiler, his, hers]
    private static let place = Dictionary(uniqueKeysWithValues: (choices + [bead]).enumerated().map { ($0.1, $0.0) })

    static let all: [Entry] = { var p = Pen(); let g = "Genes"
        let lines: [(String, [String], [String])] = [("health", ["Sturdy", "Sturdier", "Hard to break", "Harder to break", "Built like a safe"], ["Survives a stubbed toe.", "Survives a stubbed everything.", "Bounces, a little.", "The stairs apologise.", "Doctors come to look, and leave impressed."]), ("puff", ["Puff", "More puff", "Endless puff"], ["Takes the stairs.", "Takes the stairs again, for fun.", "Is still running. Has always been running."]), ("damage", ["Firm hand", "Heavy hand", "Anvil hand"], ["Closes suitcases at the first try.", "Rings the bell at the fair.", "Has broken the bell at the fair."]), ("armour", ["Thick skin", "Thicker skin", "Rhinoceros on the mother's side"], ["Laughs at nettles.", "Laughs at needles.", "Laughs at hammers, quietly."]), ("pace", ["Brisk", "Swift", "Already gone"], ["Overtakes on pavements.", "Overtakes on roads.", "Overtakes its own echo."]),
            ("diplomacy", ["Good manners", "Silver tongue", "Could sell fog"], ["Holds doors.", "Holds doors, and grudges never.", "Sold some fog on Thursday."]), ("warfare", ["Elbows", "Tactics", "Has a map room"], ["Gets a seat on every tram.", "Knows where you will stand.", "And little flags to go with it."]), ("stewardship", ["Lists", "Lists of lists", "Finds the missing coin"], ["Writes things down.", "Writes down where they are written down.", "It was under the ledger since spring."]), ("wits", ["Quick on the uptake", "Quicker", "Answers before you ask"], ["Gets the joke.", "Makes the joke.", "You were about to ask how."]), ("lifespan", ["A few more years", "A good while", "A very good while", "Outlives the furniture"], ["Enough to finish the shed.", "Enough to see the shed fall down.", "Enough to be asked about the shed on camera.", "What shed?"]), ("fertility", ["One more child", "Two more children", "A full bench", "A school of its own"], ["The spare room was never for guests.", "The spare room has bunks.", "The bench is by the long wall.", "The bell rings at eight."])]
        for (id, names, jokes) in lines { for i in names.indices { p(.gene, "\(id)\(i + 1)", names[i], jokes[i], g, .init(rawValue: min(3, i))!, affects: ["gene.\(his)", "gene.\(hers)"], affectedBy: ["gene.\(spoiler)", "gene.\(bead)", "make.restless"]) } }
        for (id, name, line) in [("litter", "Comes in pairs", "Buys everything twice."), ("haste", "Quick fists", "The second blow lands first."), ("bigger", "Large", "Doors are a negotiation."), ("smaller", "Small", "Doors are a suggestion.")] { p(.gene, id, name, line, g, .epic, affects: ["gene.\(his)", "gene.\(hers)"], affectedBy: ["gene.\(spoiler)", "gene.\(bead)", "make.restless"]) }
        p(.gene, jumper, "Loose thread", "Fits everywhere, and changes its mind.", g, .legendary, affects: ["gene.\(his)", "gene.\(hers)", "make.restless"], affectedBy: ["gene.\(spoiler)", "make.pure"])
        p(.gene, spoiler, "Moth hole", "Nobody admits to the moth.", g, affects: choices.filter { $0 != spoiler }.map { "gene." + $0 } + ["gene.\(bead)"], affectedBy: ["make.restless", "make.pure"])
        p(.gene, his, "His twin", "Whatever the neighbours have, for him.", g, .epic, affects: ["make.pairs", "urge.body.court"], affectedBy: ["gene.\(bead)", "gene.\(jumper)"]); p(.gene, hers, "Her twin", "Whatever the neighbours have, for her.", g, .epic, affects: ["make.pairs", "urge.body.court"], affectedBy: ["gene.\(bead)", "gene.\(jumper)"])
        p(.gene, bead, "Glass bead", "Gets along with everybody, until the moth.", g, .rare, affects: ["gene.\(his)", "gene.\(hers)"], affectedBy: ["gene.\(spoiler)", "make.uplifted"])
        return p.all }()

    // MARK: The cloth
    /// Four colours; a gene's edges clockwise from the top, by the seed of the world.
    static let colours: [UInt32] = [0xF3CF55, 0x3E7BD1, 0x9BD45A, 0xD1493F]
    static func edge(_ g: String, _ side: Int, _ seed: UInt64) -> Int { Int(Dice.hash(seed, UInt64((place[g] ?? 0) * 4 + side)) >> 20 & 3) }
    private static func isWild(_ g: String) -> Bool { g == bead || g == jumper }
    /// Neighbours with the side they touch: 0 top, 1 right, 2 bottom, 3 left.
    @inline(__always) private static func beside(_ i: Int, _ n: Int, _ visit: (Int, Int) -> Void) { if i >= across { visit(i - across, 0) }; if i % across < across - 1, i + 1 < n { visit(i + 1, 1) }; if i + across < n { visit(i + across, 2) }; if i % across > 0 { visit(i - 1, 3) } }
    /// 1 shines, 0 plain, -1 spoiled.
    static func glow(_ c: [String], _ i: Int, _ seed: UInt64) -> Int { let g = c[i]; guard !g.isEmpty, g != spoiler else { return 0 }; var bad = false, touches = 0, off = 0
        beside(i, c.count) { j, side in let o = c[j]; guard !o.isEmpty else { return }; if o == spoiler { bad = true; return }
            if o == bead, g != bead { beside(j, c.count) { k, _ in if c[k] == spoiler { bad = true } } }
            touches += 1; if !isWild(g), !isWild(o), edge(g, side, seed) != edge(o, (side + 2) % 4, seed) { off += 1 } }
        return bad ? -1 : g == jumper ? 1 : g == bead ? 0 : touches > 0 && off == 0 ? 1 : 0 }
    static func worth(_ glow: Int) -> Float { glow > 0 ? 2 : glow < 0 ? 0.5 : 1 }
    static func sum(_ c: [String], _ seed: UInt64) -> (all: Stats, his: Stats, hers: Stats) { var a = Stats(), m = Stats(), f = Stats()
        for i in c.indices { let k = worth(glow(c, i, seed)); if let g = gene[c[i]] { for (s, v) in g.add { a[s] += v * k } }
            else if c[i] == his || c[i] == hers { beside(i, c.count) { j, _ in if let g = gene[c[j]] { let v = worth(glow(c, j, seed)) * k; for (s, x) in g.add { if c[i] == his { m[s] += x * v } else { f[s] += x * v } } } } } }
        return (a, m, f) }

    /// What a kind has by nature. Its `Entry` holds the outcome, so the make's numbers are the difference from these.
    static func natural(_ s: Species) -> [String] { let e = Lore.find(.species, s.id); func has(_ x: Stat, _ v: Float) -> Bool { (e?.add[x] ?? 0) >= v || (e?.times[x] ?? 1) >= 1.15 }
        var g = s.isSapient ? ["health3", "health2", "puff2", "damage2", "armour1", "pace2", "diplomacy2", "warfare2", "stewardship2", "wits2", "lifespan3", "fertility2"] : ["health2", "puff1", "damage1", "pace1", "lifespan2", "fertility2"]
        if has(.health, 40) { g.append("health4") }; if has(.damage, 6) { g.append("damage3") }; if has(.armour, 6) { g.append("armour3") }; if has(.pace, 0.15) { g.append("pace3") }; if has(.litter, 0.5) { g.append("litter") }; if has(.size, 0.4) { g.append("bigger") }; return g }
    static func weave(_ s: Species, _ dice: inout Dice, isScrambled: Bool = false) -> [String] { var own = natural(s); if isScrambled { for i in own.indices where dice.roll() < 0.8 { own[i] = any(&dice) } }
        let rows = max(2, (own.count * 4 / 3 + 3) / across + 1), n = rows * across; var c = [String](repeating: "?", count: n)
        for _ in 0..<max(1, n / 9) { c[dice.below(n)] = "" }; for _ in 0..<dice.below(4) { c[dice.below(n)] = bead }
        var open = c.indices.filter { c[$0] == "?" }; while open.count < own.count, let i = c.firstIndex(of: "") { c[i] = "?"; open.append(i) }
        for g in own { let k = dice.below(open.count); c[open.remove(at: k)] = g }
        for i in open { c[i] = dice.roll() < 0.12 ? spoiler : genes[dice.pick(genes.indices.filter { genes[$0].tier == 0 })!].id }; return c }
    /// Rarer ones come up less often.
    static func any(_ dice: inout Dice) -> String { if dice.roll() < 0.1 { return dice.pick([spoiler, his, hers])! }; let t = Float(dice.roll() * dice.roll()) * 5, all = genes.filter { Float($0.tier) <= t }; return dice.pick(all)!.id }
    static func reshuffled(_ c: [String], _ times: Int, _ dice: inout Dice) -> [String] { var c = c; let open = c.indices.filter { !c[$0].isEmpty && c[$0] != bead }; for _ in 0..<times { if let i = dice.pick(open) { if dice.roll() < 0.4, let j = dice.pick(open) { c.swapAt(i, j) } else { c[i] = any(&dice) } } }; return c }
}
